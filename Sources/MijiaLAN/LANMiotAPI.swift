import Foundation
import MijiaSupport
import MijiaCore
import os

/// How a device looks from the LAN right now, for the panel.
public struct LANDeviceHealth: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case unknown
        case online
        case offline
        /// It answers, but nothing verifies with the stored token.
        case tokenRejected
        /// The token works, but the device only speaks the pre-MIoT dialect and there is no table for its model.
        case unsupported
    }

    public var state: State = .unknown
    public var lastError: String?
    public var lastSeen: Date?

    public init(state: State = .unknown, lastError: String? = nil, lastSeen: Date? = nil) {
        self.state = state
        self.lastError = lastError
        self.lastSeen = lastSeen
    }
}

/// Reads of one device since the app started talking to its current endpoint, for the diagnostics file: how many
/// failed tells loss on the network from a single command the device ignored.
public struct LANLinkStats: Equatable, Sendable {
    public static let sampleLimit = 50
    public var since: Date
    public var reads = 0
    public var failures = 0
    public var timeouts = 0
    public var lastFailure: String?
    public var lastFailureAt: Date?
    public var lastFailureEvidence: LANFailureEvidence?
    /// Round trips of the latest successful reads, in milliseconds, oldest first; retries included.
    public var recentMilliseconds: [Int] = []

    public init(since: Date) { self.since = since }

    public var medianMilliseconds: Int? { percentile(0.5) }
    public var p95Milliseconds: Int? { percentile(0.95) }
    private func percentile(_ q: Double) -> Int? {
        let sorted = recentMilliseconds.sorted()
        guard !sorted.isEmpty else { return nil }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]
    }
}

public struct LANDeviceDiagnostics: Equatable, Sendable {
    public var firmware: String?
    public var link: LANLinkStats?
    public var readMethod: String?
    public var lastProbe: LANProbeEvidence?
    public var exportProbe: LANProbeEvidence?
    public var endpoint: LANClientEvidence?
    public init(firmware: String? = nil, link: LANLinkStats? = nil, readMethod: String? = nil,
                lastProbe: LANProbeEvidence? = nil, exportProbe: LANProbeEvidence? = nil, endpoint: LANClientEvidence? = nil) {
        self.firmware = firmware
        self.link = link
        self.readMethod = readMethod
        self.lastProbe = lastProbe
        self.exportProbe = exportProbe
        self.endpoint = endpoint
    }
}

/// `MiCloudAPI` served entirely from the LAN, so `MiCloudProvider` (spec loading, synthesis, polling, command
/// mapping) runs unchanged without a Xiaomi account. The device list and rooms come from the stored config.
/// Pre-MIoT models go through their `LegacyMiioProfile` instead of `get_properties` / `set_properties`.
///
/// A device that stops answering is reported offline instead of failing the whole poll, and is probed with
/// authenticated probes on an independent, bounded exponential-backoff scheduler until it answers again.
public actor LANMiotAPI: MiCloudAPI {
    private let logger = Logger(subsystem: "com.mijialan.MijiaLAN", category: "LAN")
    let config: @Sendable () -> LocalHomeConfig
    public nonisolated let specs: DeviceSpecArchive
    private let transport: any MiioTransport
    private let port: UInt16
    private let probeTimeout: TimeSpan
    private let commandTimeout: TimeSpan
    private var clients: [String: (device: LocalDevice, client: MiioClient)] = [:]
    private var health: [String: LANDeviceHealth] = [:]
    private var legacyProfiles: [String: LegacyMiioProfile] = [:]
    private var consecutiveFailures: [String: Int] = [:]
    private var healthObserver: (@Sendable ([String: LANDeviceHealth]) -> Void)?
    private let clock: ProbeClock
    private let jitter: @Sendable () -> Double
    private var probes = ProbeScheduler()
    private var probeTasks: [UUID: Task<Void, Never>] = [:]
    private var probeTimer: Task<Void, Never>?
    private var timerDeadline: Date?
    private var timerGeneration = UUID()
    private var probeWaiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]
    private var healthContinuations: [UUID: AsyncStream<LANHealthUpdate>.Continuation] = [:]
    private var lastPublishedHealth: LANHealthUpdate?
    private var configuredDevices: [LocalDevice]?
    private var isShutdown = false
    /// Properties MijiaCore does not ask for but the app shows (a climate device's swing and power draw). They are
    /// read in the same request as the rest of their device, so they cost no extra round trip.
    private var companions: [String: [MiotPropKey]] = [:]
    private var latest: [MiotPropKey: JSONValue] = [:]

    /// Misses in a row before an online device is shown offline; one lost UDP packet is not an outage.
    static let failuresBeforeOffline = 2

    /// - Parameters:
    ///   - probeTimeout: per attempt for the `miIO.info` probe. Devices in Wi-Fi power save take up to ~2 s.
    ///   - commandTimeout: per attempt for reads and writes.
    public init(
        config: @escaping @Sendable () -> LocalHomeConfig,
        transport: any MiioTransport = UDPMiioTransport(),
        port: UInt16 = MiioPacket.port,
        probeTimeout: TimeSpan = .milliseconds(2500),
        commandTimeout: TimeSpan = .seconds(5),
        specs: DeviceSpecArchive = .standard
    ) {
        self.init(config: config, transport: transport, port: port, probeTimeout: probeTimeout,
                  commandTimeout: commandTimeout, specs: specs, clock: ProbeClock(), jitter: { Double.random(in: 0.9...1.1) })
    }

    init(config: @escaping @Sendable () -> LocalHomeConfig, transport: any MiioTransport,
         port: UInt16 = MiioPacket.port, probeTimeout: TimeSpan = .milliseconds(2500),
         commandTimeout: TimeSpan = .seconds(5), specs: DeviceSpecArchive = .standard, clock: ProbeClock, jitter: @escaping @Sendable () -> Double) {
        self.config = config
        self.specs = specs
        self.transport = transport
        self.port = port
        self.probeTimeout = probeTimeout
        self.commandTimeout = commandTimeout
        self.clock = clock
        self.jitter = jitter
    }

    public func observeHealth(_ observer: @escaping @Sendable ([String: LANDeviceHealth]) -> Void) {
        healthObserver = observer
        observer(health)
    }

    public func currentHealth() -> [String: LANDeviceHealth] { health }
    public func retryStates() -> [String: ProbeRetryState] { probes.retryStates }

    public func healthEvents() -> AsyncStream<LANHealthUpdate> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            healthContinuations[id] = continuation
            continuation.yield(LANHealthUpdate(health: health, retries: probes.retryStates))
            continuation.onTermination = { [weak self] _ in Task { await self?.removeHealthContinuation(id) } }
        }
    }

    private func removeHealthContinuation(_ id: UUID) { healthContinuations[id] = nil }

    /// Starts/reschedules probes without making online property reads wait for offline timeouts.
    public func startProbing() {
        guard !isShutdown else { return }
        synchronizeConfiguration()
        publishHealth()
    }

    /// An explicit UI retry probes this device immediately, independently of the background retry interval.
    public func retryDevice(did: String) async {
        guard !isShutdown else { return }
        synchronizeConfiguration()
        guard let device = config().devices.first(where: { $0.did == did }) else { return }
        let client = client(for: device)
        await client.resetPropertyReadBackoff()
        guard isCurrent(device, client: client) else { return }
        probes.enqueue(did, priority: .manual)
        publishHealth()
        await waitForProbe(did)
    }

    /// One opportunistic authenticated verification per known offline responder in this discovery round.
    public func retryDiscoveredDevices(_ dids: Set<String>) {
        guard !isShutdown else { return }
        synchronizeConfiguration()
        for did in dids where health[did]?.state != .online && health[did]?.state != .unsupported {
            probes.enqueue(did, priority: .discovery)
        }
        publishHealth()
    }

    public func setCompanions(_ keys: [MiotPropKey], for did: String) {
        companions[did] = keys.isEmpty ? nil : keys
    }

    /// The last value actually read from the device, companions included.
    public func latestValue(_ key: MiotPropKey) -> JSONValue? { latest[key] }

    // MARK: MiCloudAPI

    public func deviceList() async throws -> [MiDeviceRecord] {
        guard !isShutdown else { throw CancellationError() }
        synchronizeConfiguration()
        publishHealth()
        // Compatibility for MiCloudAPI callers. The capability controller uses startProbing instead.
        let pending = config().devices.map(\.did).filter { probes.hasPendingProbe($0) }
        await withTaskGroup(of: Void.self) { group in
            for did in pending { group.addTask { await self.waitForProbe(did) } }
        }
        return config().devices.map {
            MiDeviceRecord(did: $0.did, name: $0.name, model: $0.model,
                           isOnline: health[$0.did]?.state == .online, specType: $0.specType)
        }
    }

    public func homeRooms() async throws -> [MiRoom] {
        var order: [String] = []
        var dids: [String: [String]] = [:]
        for device in config().devices {
            let room = device.roomName ?? ""
            if dids[room] == nil { order.append(room) }
            dids[room, default: []].append(device.did)
        }
        // The empty room name puts devices in 全屋.
        return order.map { MiRoom(id: "room:\($0)", name: $0, dids: dids[$0] ?? []) }
    }

    /// Never throws for one device: the rest of the home still updates and the silent one is marked offline.
    public func getProps(_ keys: [MiotPropKey]) async throws -> [MiotPropKey: JSONValue] {
        let devices = Dictionary(config().devices.map { ($0.did, $0) }, uniquingKeysWith: { first, _ in first })
        let requested = Set(keys)
        let byDid = Dictionary(grouping: keys, by: \.did)
        var values: [MiotPropKey: JSONValue] = [:]
        await withTaskGroup(of: (LocalDevice, MiioClient, Result<[MiotPropKey: JSONValue], any Error>, TimeInterval).self) { group in
            for (did, keys) in byDid {
                guard let device = devices[did] else { continue }
                let client = client(for: device)
                let legacy = legacyProfile(for: device)
                let extra = (companions[did] ?? []).filter { !requested.contains($0) }
                let props = (keys + extra).filter { DevicePatches.allows(model: device.model, siid: $0.siid, piid: $0.piid) }.map { (siid: $0.siid, piid: $0.piid) }
                group.addTask {
                    let started = Date()
                    do {
                        let fresh = if let legacy {
                            try await client.getProperties(did: did, props, legacy: legacy)
                        } else {
                            try await client.getProperties(did: did, props)
                        }
                        return (device, client, .success(fresh), Date().timeIntervalSince(started))
                    } catch {
                        return (device, client, .failure(error), Date().timeIntervalSince(started))
                    }
                }
            }
            for await (device, client, outcome, seconds) in group {
                guard isCurrent(device, client: client) else { continue }
                let did = device.did
                switch outcome {
                case .success(let fresh):
                    noteRead(did, seconds: seconds, error: nil)
                    latest.merge(fresh) { _, new in new }
                    values.merge(fresh.filter { requested.contains($0.key) }) { _, new in new }
                    record(did, .online, error: nil)
                case .failure(let error):
                    let backingOff = await client.isBackingOffPropertyReads()
                    noteRead(did, seconds: seconds, error: error)
                    recordFailure(did, error, backingOffPropertyReads: backingOff)
                }
            }
        }
        publishHealth()
        return values
    }

    public func setProps(_ writes: [MiotPropWrite]) async throws {
        for (did, group) in Dictionary(grouping: writes, by: \.did) {
            let (device, client) = try client(forDid: did)
            guard group.allSatisfy({ DevicePatches.allows(model: device.model, siid: $0.siid, piid: $0.piid) }) else { throw DeviceControlError.unsupported(device.model) }
            do {
                if let legacy = legacyProfile(for: device) {
                    try await client.setProperties(group, legacy: legacy)
                } else {
                    try await client.setProperties(group)
                }
                guard isCurrent(device, client: client) else { throw CancellationError() }
                record(did, .online, error: nil)
            } catch {
                guard isCurrent(device, client: client) else { throw CancellationError() }
                if error as? MiioError != .unsupportedByLegacyDevice { recordFailure(did, error) }
                publishHealth()
                throw error
            }
        }
        publishHealth()
    }

    /// MijiaCore's mapper only sends actions without arguments; one with arguments needs `action(_:inputIDs:)`.
    public func action(_ call: MiotActionCall) async throws {
        try await action(call, inputIDs: [])
    }

    /// `inputIDs`: the action's input piids from the spec, paired with `call.inputs` on the wire.
    public func action(_ call: MiotActionCall, inputIDs: [Int]) async throws {
        let (device, client) = try client(forDid: call.did)
        let legacy = legacyProfile(for: device)
        // The caller's mistake, not the device's: rejected before anything counts against its health.
        guard legacy != nil || call.inputs.count == inputIDs.count else { throw DeviceControlError.argumentMismatch }
        do {
            if let legacy {
                try await client.action(call, legacy: legacy)
            } else {
                try await client.action(call, inputIDs: inputIDs)
            }
            guard isCurrent(device, client: client) else { throw CancellationError() }
            record(call.did, .online, error: nil)
        } catch {
            guard isCurrent(device, client: client) else { throw CancellationError() }
            if error as? MiioError != .unsupportedByLegacyDevice { recordFailure(call.did, error) }
            publishHealth()
            throw error
        }
        publishHealth()
    }

    /// Legacy tables resolved against each model's spec. A model whose spec is not cached yet is resolved again on
    /// the next request instead of keeping its unresolved reads.
    private func legacyProfile(for device: LocalDevice) -> LegacyMiioProfile? {
        if let profile = legacyProfiles[device.model] { return profile }
        guard let profile = LegacyMiioProfile.forModel(device.model) else { return nil }
        let schema = DeviceSchema.load(model: device.model, specType: device.specType, archive: specs)
        let resolved = profile.resolved(with: schema)
        if schema != nil { legacyProfiles[device.model] = resolved }
        return resolved
    }

    // MARK: Clients & Health

    public func readCapabilities(did: String, capabilities: [DeviceCapability]) async -> [String: DeviceReading] {
        var endpoint: (LocalDevice, MiioClient)?
        let started = Date()
        let readable = capabilities.filter(\.readable)
        guard !readable.isEmpty else { return [:] }
        do {
            let (device, client) = try client(forDid: did)
            endpoint = (device, client)
            let props = readable.filter { DevicePatches.allows(model: device.model, siid: $0.siid, piid: $0.iid) }.map { (siid: $0.siid, piid: $0.iid) }
            let readings: [MiotPropKey: DeviceReading]
            if let legacy = legacyProfile(for: device) {
                let values = try await client.getProperties(did: did, props, legacy: legacy)
                readings = Dictionary(uniqueKeysWithValues: props.map { p in
                    let key = MiotPropKey(did: did, siid: p.siid, piid: p.piid)
                    return (key, DeviceReading(value: values[key], updatedAt: Date(), code: values[key] == nil ? nil : 0,
                                              error: values[key] == nil ? L10n.tr("未返回有效读数", "No valid reading was returned.") : nil))
                })
            } else {
                readings = try await client.readProperties(did: did, props)
            }
            guard isCurrent(device, client: client) else { return [:] }
            noteRead(did, seconds: Date().timeIntervalSince(started), error: nil)
            for (key, reading) in readings where reading.isAvailable { latest[key] = reading.value }
            record(did, .online, error: nil)
            publishHealth()
            return Dictionary(uniqueKeysWithValues: readings.map { (DeviceCapability.propertyID($0.key.siid, $0.key.piid), $0.value) })
        } catch {
            if error is CancellationError { return [:] }
            if let (device, client) = endpoint, !isCurrent(device, client: client) { return [:] }
            let backingOff: Bool
            if let (_, client) = endpoint {
                noteRead(did, seconds: Date().timeIntervalSince(started), error: error)
                backingOff = await client.isBackingOffPropertyReads()
            } else {
                backingOff = false
            }
            recordFailure(did, error, backingOffPropertyReads: backingOff)
            publishHealth()
            let code = LANFailureEvidence(error).deviceCode
            return Dictionary(uniqueKeysWithValues: readable.map { ($0.id, DeviceReading(code: code, error: Self.describe(error))) })
        }
    }

    private func client(for device: LocalDevice) -> MiioClient {
        if let existing = clients[device.did], ProbeScheduler.sameEndpoint(existing.device, device) {
            return existing.client
        }
        if clients[device.did] != nil {
            // New IP or token (re-import): judge it afresh.
            health[device.did] = nil
            consecutiveFailures[device.did] = 0
        }
        // Another endpoint may be another unit: its link and firmware are measured anew.
        links[device.did] = nil; firmware[device.did] = nil; probeEvidence[device.did] = nil
        let client = MiioClient(host: device.host, token: MiioToken.parse(device.token) ?? Data(),
                                port: port, transport: transport, timeout: commandTimeout, retries: 1,
                                expectedDeviceID: UInt32(device.did))
        clients[device.did] = (device, client)
        return client
    }

    // MARK: Diagnostics

    private var links: [String: LANLinkStats] = [:]
    private var firmware: [String: String] = [:]
    private var probeEvidence: [String: LANProbeEvidence] = [:]

    private func noteRead(_ did: String, seconds: TimeInterval, error: (any Error)?) {
        if error is CancellationError || error as? MiioError == .propertyReadBackoff { return }
        var link = links[did] ?? LANLinkStats(since: Date())
        link.reads += 1
        if let error {
            link.failures += 1
            if case MiioError.timeout = error { link.timeouts += 1 }
            link.lastFailure = Self.describe(error)
            link.lastFailureAt = Date()
            link.lastFailureEvidence = LANFailureEvidence(error)
        } else {
            link.recentMilliseconds = Array((link.recentMilliseconds + [Int(seconds * 1000)]).suffix(LANLinkStats.sampleLimit))
        }
        links[did] = link
    }

    /// Export can sample offline endpoints once using the ordinary, serialized miIO.info read. This does not
    /// consume a scheduled retry, clear a backoff, or change the configured address.
    public func diagnostics(timeout: TimeSpan = .seconds(2), probeOffline: Bool = false) async -> [String: LANDeviceDiagnostics] {
        let devices = config().devices
        for device in devices where firmware[device.did] == nil && health[device.did]?.state == .online {
            let client = client(for: device)
            guard let info = try? await client.info(timeout: timeout, retryCount: 0), isCurrent(device, client: client) else { continue }
            firmware[device.did] = info.firmware
        }
        var exportProbes: [String: LANProbeEvidence] = [:]
        if probeOffline {
            let offline = devices.filter { health[$0.did]?.state != .online }
            let limit = 8
            for start in stride(from: 0, to: offline.count, by: limit) {
                await withTaskGroup(of: (LocalDevice, MiioClient, LANProbeEvidence).self) { group in
                    for device in offline[start..<min(start + limit, offline.count)] {
                        let client = client(for: device)
                        group.addTask {
                            let failure: LANFailureEvidence?
                            do {
                                _ = try await client.info(timeout: timeout, retryCount: 0)
                                failure = nil
                            } catch {
                                failure = LANFailureEvidence(error)
                            }
                            return (device, client, .init(at: Date(), trigger: "export", failure: failure))
                        }
                    }
                    for await (device, client, evidence) in group where isCurrent(device, client: client) {
                        exportProbes[device.did] = evidence
                    }
                }
            }
        }
        var result: [String: LANDeviceDiagnostics] = [:]
        for device in devices {
            let client = clients[device.did]?.client
            let endpoint = await client?.diagnosticEvidence()
            if let client, !isCurrent(device, client: client) { continue }
            result[device.did] = LANDeviceDiagnostics(firmware: firmware[device.did], link: links[device.did],
                readMethod: legacyProfile(for: device) == nil ? "get_properties" : "legacyMiio",
                lastProbe: probeEvidence[device.did], exportProbe: exportProbes[device.did], endpoint: endpoint)
        }
        return result
    }

    private func client(forDid did: String) throws -> (LocalDevice, MiioClient) {
        guard let device = config().devices.first(where: { $0.did == did }) else {
            throw MiioError.badResponse(L10n.tr("设备 \(did) 不在本地清单里", "Device \(did) is not in the local list."))
        }
        return (device, client(for: device))
    }

    private func record(_ did: String, _ state: LANDeviceHealth.State, error: (any Error)?) {
        record(did, state, message: error.map(Self.describe))
    }

    private func record(_ did: String, _ state: LANDeviceHealth.State, message: String?) {
        var entry = health[did] ?? LANDeviceHealth()
        if entry.state != state {
            logger.info("\(did, privacy: .private) → \(String(describing: state), privacy: .public)")
        }
        entry.state = state
        entry.lastError = message
        if state == .online {
            entry.lastSeen = clock.now()
            consecutiveFailures[did] = 0
            if let cancelled = probes.markOnline(did) { cancelProbe(cancelled, did: did) }
        } else if state == .offline || state == .tokenRejected {
            probes.markOffline(did, now: clock.now())
        }
        health[did] = entry
    }

    /// A failed read or write. An authenticated device error proves reachability even when the operation failed.
    private func recordFailure(_ did: String, _ error: any Error, backingOffPropertyReads: Bool = false) {
        guard !(error is CancellationError) else { return }
        let miio = error as? MiioError
        if miio == .propertyReadBackoff { return }
        if case .deviceError = miio {
            // A rejected property proves the transport works; it does not mean the entire device is offline.
            record(did, .online, error: error)
            return
        }
        if miio == .noEncryptedReply, backingOffPropertyReads {
            // The device answered hello and recently authenticated miIO.info, but silently dropped get_properties.
            // Keep it reachable while backing off property reads so ProbeScheduler does not loop miIO.info ↔ timeout.
            record(did, .online, error: error)
            return
        }
        if miio == .checksumMismatch {
            record(did, .tokenRejected, error: error)
            return
        }
        if miio == .hostUnreachable || miio == .portRefused || miio == .permissionDenied || miio == .unexpectedDevice {
            record(did, .offline, error: error)
            return
        }
        let failures = (consecutiveFailures[did] ?? 0) + 1
        consecutiveFailures[did] = failures
        guard failures >= Self.failuresBeforeOffline || health[did]?.state != .online else {
            health[did]?.lastError = Self.describe(error)
            return
        }
        // Silence is not evidence of a legacy dialect. Retry offline devices instead of permanently excluding them.
        record(did, .offline, error: error)
    }

    private func publishHealth() {
        guard !isShutdown else { return }
        runReadyProbes()
        let update = LANHealthUpdate(health: health, retries: probes.retryStates)
        guard !update.hasSameState(as: lastPublishedHealth) else { return }
        lastPublishedHealth = update
        healthObserver?(health)
        for continuation in healthContinuations.values { continuation.yield(update) }
    }

    private func synchronizeConfiguration() {
        let devices = config().devices
        guard devices != configuredDevices else { return }
        for old in configuredDevices ?? [] where !devices.contains(where: { ProbeScheduler.sameEndpoint($0, old) }) {
            resumeProbeWaiters(old.did)
        }
        configuredDevices = devices
        let known = Set(devices.map(\.did))
        for (did, existing) in clients where !devices.contains(where: { ProbeScheduler.sameEndpoint($0, existing.device) }) {
            clients[did] = nil; health[did] = nil; consecutiveFailures[did] = nil
            links[did] = nil; firmware[did] = nil; probeEvidence[did] = nil
            companions[did] = nil
        }
        health = health.filter { known.contains($0.key) }
        latest = latest.filter { known.contains($0.key.did) && clients[$0.key.did] != nil }
        for id in probes.configure(devices) { cancelProbe(id) }
    }

    private func isCurrent(_ device: LocalDevice, client: MiioClient) -> Bool {
        !isShutdown && clients[device.did]?.client === client && config().devices.contains { ProbeScheduler.sameEndpoint($0, device) }
    }

    private func runReadyProbes() {
        for job in probes.startReady(now: clock.now()) {
            let client = client(for: job.device)
            let timeout = probeTimeout
            probeTasks[job.id] = Task { [weak self] in
                let result: Result<MiioInfo, any Error>
                do { result = .success(try await client.info(timeout: timeout)) }
                catch { result = .failure(error) }
                guard !Task.isCancelled else { return }
                await self?.finishProbe(job, client: client, result: result)
            }
        }
        let deadline = probes.nextDeadline
        guard deadline != timerDeadline else { return }
        probeTimer?.cancel(); probeTimer = nil; timerDeadline = deadline
        timerGeneration = UUID()
        guard let deadline else { return }
        let generation = timerGeneration
        let clock = clock
        probeTimer = Task { [weak self] in
            do { try await clock.sleep(deadline) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.probeTimerFired(generation)
        }
    }

    private func probeTimerFired(_ generation: UUID) {
        guard generation == timerGeneration else { return }
        timerDeadline = nil; probeTimer = nil
        synchronizeConfiguration()
        publishHealth()
    }

    private func finishProbe(_ job: ProbeScheduler.Job, client: MiioClient, result: Result<MiioInfo, any Error>) {
        probeTasks[job.id] = nil
        guard !isShutdown else { return }
        guard isCurrent(job.device, client: client) else {
            synchronizeConfiguration(); publishHealth(); return
        }
        let succeeded: Bool
        switch result { case .success: succeeded = true; case .failure: succeeded = false }
        guard probes.complete(job, succeeded: succeeded, now: clock.now(), jitter: jitter()) else { return }
        let did = job.device.did
        let trigger = String(describing: job.priority)
        switch result {
        case .success(let info):
            probeEvidence[did] = .init(at: clock.now(), trigger: trigger, failure: nil)
            firmware[did] = info.firmware
            record(did, .online, error: nil)
        case .failure(let error):
            probeEvidence[did] = .init(at: clock.now(), trigger: trigger, failure: LANFailureEvidence(error))
            record(did, Self.isTokenProblem(error) ? .tokenRejected : .offline, error: error)
        }
        resumeProbeWaiters(job.device.did)
        publishHealth()
    }

    private func waitForProbe(_ did: String) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, probes.hasPendingProbe(did) else { continuation.resume(); return }
                probeWaiters[did, default: [:]][id] = continuation
            }
        } onCancel: { Task { await self.cancelProbeWaiter(did, id: id) } }
    }

    private func cancelProbeWaiter(_ did: String, id: UUID) {
        probeWaiters[did]?.removeValue(forKey: id)?.resume()
        if probeWaiters[did]?.isEmpty == true { probeWaiters[did] = nil }
    }

    private func resumeProbeWaiters(_ did: String) {
        for waiter in probeWaiters.removeValue(forKey: did)?.values ?? [:].values { waiter.resume() }
    }

    private func cancelProbe(_ id: UUID, did: String? = nil) {
        probeTasks.removeValue(forKey: id)?.cancel()
        if let did { resumeProbeWaiters(did) }
        // Endpoint replacement/removal resolves old callers as well as discarding the late result.
        for key in Array(probeWaiters.keys) where !probes.hasPendingProbe(key) { resumeProbeWaiters(key) }
    }

    public func shutdown() {
        isShutdown = true
        probeTimer?.cancel(); probeTimer = nil; timerDeadline = nil
        for task in probeTasks.values { task.cancel() }; probeTasks = [:]
        for did in Array(probeWaiters.keys) { resumeProbeWaiters(did) }
        for continuation in healthContinuations.values { continuation.finish() }; healthContinuations = [:]
        probes = ProbeScheduler()
        clients = [:]; latest = [:]; companions = [:]
    }

    /// Only for the `miIO.info` probe, which every miIO device answers.
    static func isTokenProblem(_ error: any Error) -> Bool {
        guard let error = error as? MiioError else { return false }
        return error == .checksumMismatch || error == .noEncryptedReply
    }

    static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

public struct LANHealthUpdate: Sendable {
    public var health: [String: LANDeviceHealth]
    public var retries: [String: ProbeRetryState]

    func hasSameState(as previous: LANHealthUpdate?) -> Bool {
        guard let previous, retries == previous.retries, health.count == previous.health.count else { return false }
        return health.allSatisfy { did, value in
            value.state == previous.health[did]?.state && value.lastError == previous.health[did]?.lastError
        }
    }
}
