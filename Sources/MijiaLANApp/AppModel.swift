import AppKit
import Foundation
import MijiaSupport
import MijiaCore
import MijiaHomeKitBridge
import MijiaLAN
import Combine
import Network
import os

/// Owns the app's Keychain item, the device config, the LAN API and the HomeKit bridge.
/// Xiaomi account sessions are used for device import and saved only on request.
@MainActor
final class AppModel: ObservableObject {
    nonisolated static let keychainService = "com.mijialan.MijiaLAN"
    nonisolated static let configAccount = "home_config_v1"
    nonisolated static let bridgeAccount = "homekit_bridge_v1"
    nonisolated static let rememberedSessionAccount = "mijia_session_v1"
    /// DHCP leases move devices around; a broadcast hello finds them again by device ID.
    static let rediscoveryInterval: TimeSpan = .seconds(300)

    enum ImportState: Equatable {
        case idle
        case loadingQR
        case waitingForScan(QRLoginTicket, expiresAt: Date, renewingLogin: Bool)
        case fetching
        case selectingHome(homes: [CloudImportHome], totalDevices: Int)
        case completed(importedCount: Int, summary: String)
        case needsScan
        case failed(String)
    }

    @Published private(set) var config: LocalHomeConfig
    enum ConfigurationError: LocalizedError, Equatable {
        case unavailable, invalidData, writeFailed

        var errorDescription: String? {
            switch self {
            case .unavailable: L10n.tr("无法读取钥匙串，请解锁后重试。", "Could not read Keychain. Unlock it and try again.")
            case .invalidData: L10n.tr("无法读取已有设备清单，原始数据已保留。", "The saved device list could not be decoded. Your original data has been preserved.")
            case .writeFailed: L10n.tr("无法将设备资料保存到钥匙串。", "Could not save the devices to Keychain.")
            }
        }
    }
    @Published private(set) var configurationError: ConfigurationError?
    /// Climate devices' power draw in watts, which MijiaCore does not carry.
    var powerWatts: [String: Double] { devices.snapshots.compactMapValues { s in
        s.capabilities.first { $0.name == "electric-power" }.flatMap { s.value($0.id)?.doubleValue }
    } }
    let devices: DeviceController
    @Published private(set) var importState: ImportState = .idle
    @Published private(set) var lastManualAddSummary: String?
    @Published var importRegion: String = "cn"
    @Published private(set) var loginStorageError: String?
    @Published private var rememberedSession: MiSession?
    @Published private var sessionToRemember: MiSession?
    private var pendingImport: (result: CloudImportResult, scannedSession: MiSession?)?
    @Published private var rememberedSessionExpired = false
    var canRememberImportedLogin: Bool { sessionToRemember != nil }
    var canReuseRememberedLogin: Bool { reusableSession != nil }
    var rememberedLogin: (maskedAccount: String, region: String, expired: Bool)? {
        rememberedSession.map { ($0.maskedUserId, $0.region, rememberedSessionExpired) }
    }
    @Published private(set) var manualAddError: String?
    @Published private(set) var isAddingManually = false
    @Published private(set) var isRediscovering = false
    @Published private(set) var lastRediscoveryNote: String?
    @Published private(set) var lastRediscoveryAt: Date?
    struct RediscoveryEvidence: Encodable, Sendable {
        var at: Date
        var outcome: String
        var respondingDevices: Int? = nil
        var matchingDeviceIDs: [String]? = nil
        var addressChangedDeviceIDs: [String]? = nil
        var addressChangesSaved: Bool? = nil
        var failure: LANFailureEvidence? = nil

        static func completed(_ found: [MiioDiscoveredDevice], devices: [LocalDevice]) -> Self {
            let hosts = Dictionary(devices.map { ($0.did, $0.host) }, uniquingKeysWith: { first, _ in first })
            let matches = found.filter { hosts[$0.did] != nil }
            let changed = matches.filter { hosts[$0.did] != $0.host }
            return .init(at: Date(), outcome: "completed", respondingDevices: found.count,
                         matchingDeviceIDs: matches.map(\.did).sorted(), addressChangedDeviceIDs: changed.map(\.did).sorted())
        }
    }
    private(set) var rediscoveryEvidence: RediscoveryEvidence?
    @Published private(set) var retryingDeviceIDs: Set<String> = []

    enum DiagnosticsExport: Equatable {
        case idle
        case collecting
        case exported(URL)
        case failed(String)
    }
    @Published private(set) var diagnosticsExport: DiagnosticsExport = .idle

    enum DiagnosticsUpload: Equatable {
        case idle
        case sending
        case sent(DiagnosticReport.UploadReceipt)
        case failed(String)
    }

    enum DiagnosticFollowUpActivity: Equatable {
        case idle
        case verifyingLocalFix
        case verified(DiagnosticReport.LocalVerification)
        case confirmedResolved(code: String)
        case failed(String)
    }

    nonisolated static let diagnosticsUploadCooldownSeconds: TimeInterval = 60
    @Published private(set) var diagnosticsUpload: DiagnosticsUpload = .idle
    @Published private(set) var feedbackUpload: DiagnosticsUpload = .idle
    @Published private(set) var diagnosticsUploadCooldownUntil: Date?
    @Published private(set) var savedDiagnosticRecord: DiagnosticReport.SavedRecord?
    @Published private(set) var diagnosticFollowUpActivity: DiagnosticFollowUpActivity = .idle
    var appVersionOverride: (version: String, build: String)?

    let store: HomeStore
    let bridge: HomeKitBridgeController
    let extensions: ExtensionHost
    let setupGuideProgress: SetupGuideProgress
    let opensSetupGuideOnLaunch: Bool
    private let appDefaults: UserDefaults
    private let vault: SecretVault
    private let cloudTransport: (any MiHTTPTransport)?
    private let lanTransport: any MiioTransport
    private let specTransport: (any MiHTTPTransport)?
    private let configBox: ConfigBox
    private let api: LANMiotAPI
    private var importTask: Task<Void, Never>?
    private var rediscoveryTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryMonitor: NetworkRecoveryMonitor?
    private var diagnosticsCooldownTask: Task<Void, Never>?
    private var specRecovery: Task<Void, Never>?
    private var bridgeAttached = false
    private var homeKitSelectionObservation: AnyCancellable?
    private var homeKitSupport: (revision: UInt64, devices: [String: Bool]) = (0, [:])
    private var homeKitLegacyDevices: (revision: UInt64, devices: [String: SmartDevice]) = (0, [:])
    private var homeKitServiceLists: (revision: UInt64, names: Int, devices: [String: [CapabilityHomeKitService]]) = (0, 0, [:])
    let usesPreviewDevices: Bool
    private let logger = Logger(subsystem: "com.mijialan.MijiaLAN", category: "App")

    /// `MIJIALAN_EPHEMERAL=1` (development): secrets in memory and separate defaults, so a test run never touches
    /// the Keychain item or the real pairing. `MIJIALAN_SEED_CONFIG=<file>` then supplies the device config as JSON.
    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        secretStorage: SecretVault.Storage? = nil,
        cloudTransport: (any MiHTTPTransport)? = nil,
        specs: DeviceSpecArchive = .standard,
        specTransport: (any MiHTTPTransport)? = nil,
        ephemeralDefaultsSuite: String = "com.mijialan.MijiaLAN.dev",
        diagnosticsDefaults: UserDefaults? = nil,
        appVersionOverride: (version: String, build: String)? = nil
    ) {
        #if DEBUG
        let preview = environment["MIJIALAN_UI_PREVIEW"] == "1"
        #else
        let preview = false
        #endif
        usesPreviewDevices = preview
        let ephemeral = preview || environment["MIJIALAN_EPHEMERAL"] == "1"
        let vault = SecretVault(storage: secretStorage ?? (ephemeral ? .memory() : .keychain(service: Self.keychainService, account: "secrets")))
        if ephemeral, let seed = environment["MIJIALAN_SEED_CONFIG"], let data = FileManager.default.contents(atPath: seed) {
            vault.set(data, for: Self.configAccount)
        }
        #if DEBUG
        if preview, secretStorage == nil, let seed = ControlCenterPreview.config.encoded() { vault.set(seed, for: Self.configAccount) }
        #endif
        let defaultsSuite = ephemeral ? ephemeralDefaultsSuite : "com.mijialan.MijiaLAN.home"
        if ephemeral { UserDefaults.standard.removePersistentDomain(forName: defaultsSuite) }
        let bridgeDefaults = ephemeral ? (UserDefaults(suiteName: defaultsSuite) ?? .standard) : .standard
        let resolvedDiagnosticsDefaults = diagnosticsDefaults ?? bridgeDefaults
        self.appDefaults = resolvedDiagnosticsDefaults
        self.appVersionOverride = appVersionOverride
        if !preview {
            self.savedDiagnosticRecord = DiagnosticReport.loadSavedRecord(from: resolvedDiagnosticsDefaults)
        }
        self.vault = vault
        self.cloudTransport = cloudTransport
        self.specTransport = specTransport
        var loaded = LocalHomeConfig()
        let savedConfiguration = vault.lookup(Self.configAccount)
        do { loaded = try Self.readConfiguration(savedConfiguration) }
        catch { configurationError = error }
        config = loaded
        let setupGuide = SetupGuideProgress(defaults: bridgeDefaults)
        setupGuideProgress = setupGuide
        opensSetupGuideOnLaunch = !preview && environment["MIJIALAN_SNAPSHOT"] == nil
            && setupGuide.shouldOpen(configuration: savedConfiguration)
        let box = ConfigBox(loaded)
        configBox = box
        #if DEBUG
        self.lanTransport = preview ? ControlCenterPreviewTransport() as any MiioTransport : UDPMiioTransport()
        #else
        self.lanTransport = UDPMiioTransport()
        #endif
        let api = LANMiotAPI(config: { box.value }, transport: self.lanTransport, specs: specs)
        self.api = api
        let controller = DeviceController(api: api, config: { box.value })
        devices = controller
        extensions = ExtensionHost(controller: controller, defaults: bridgeDefaults, ephemeral: ephemeral) { box.value.devices }
        let provider = CapabilityHomeProvider(controller: controller)
        store = HomeStore(provider: provider, defaultsSuiteName: defaultsSuite)
        bridge = HomeKitBridgeController(vault: HomeKitBridgeVault(
            load: { vault.lookup(AppModel.bridgeAccount) },
            save: { vault.set($0, for: AppModel.bridgeAccount) }
        ), defaults: bridgeDefaults, loopbackOnly: preview)
        if savedConfiguration != .unavailable { loadRememberedLogin() }

        // The Home selection helpers also depend on state owned by these three objects.
        homeKitSelectionObservation = Publishers.CombineLatest4(
            devices.$structureRevision, store.$hiddenDeviceIds.removeDuplicates(),
            bridge.$excludedServices, bridge.$serviceNamesRevision
        )
        .dropFirst()
        .sink { [weak self] _ in self?.objectWillChange.send() }

        if preview || (ephemeral && environment["MIJIALAN_SNAPSHOT"] != nil) { bridge.isEnabled = false }
        recoverMissingSpecs()
        attachBridgeIfNeeded()
        if !preview {
            startRediscoveryLoop()
            if !ephemeral && environment["MIJIALAN_SNAPSHOT"] == nil {
                startRecoveryMonitoring()
            }
        }
    }

    func shutdown() {
        importTask?.cancel(); importTask = nil
        rediscoveryTask?.cancel(); rediscoveryTask = nil
        recoveryTask?.cancel(); recoveryTask = nil
        diagnosticsCooldownTask?.cancel(); diagnosticsCooldownTask = nil
        specRecovery?.cancel(); specRecovery = nil
        recoveryMonitor = nil
    }

    // MARK: Devices

    func smartDevice(for device: LocalDevice) -> SmartDevice? {
        store.devices.first { $0.id == device.did }
    }

    func togglePower(_ device: LocalDevice) {
        guard let snapshot = devices.snapshots[device.did],
              let power = snapshot.primaryPower, let on = snapshot.value(power.id)?.boolValue else { return }
        Task { try? await devices.execute(did: device.did, .set(power.id, .bool(!on))) }
    }

    func retryDevices(_ ids: [String]) {
        let pending = Set(ids).subtracting(retryingDeviceIDs)
        retryingDeviceIDs.formUnion(pending)
        for did in pending {
            let recovery = devices.snapshots[did] == nil ? recoverMissingSpecs() : nil
            Task {
                await recovery?.value
                await devices.retry(did: did)
                retryingDeviceIDs.remove(did)
            }
        }
    }

    /// A device kept out of Apple Home (say, one that is HomeKit-native already) is hidden in the store, which the
    /// bridge leaves out. The choice is per device ID, so it survives a re-import.
    func isInHomeKit(_ device: LocalDevice) -> Bool { !store.hiddenDeviceIds.contains(device.did) }

    func setInHomeKit(_ device: LocalDevice, _ included: Bool) {
        if included {
            // A device that left Home with its last service comes back whole.
            if homeKitServices(device).allSatisfy({ !isInHomeKit(device, service: $0) }) { bridge.setExcludedServices([], for: device.did) }
            store.unhideDevice(device.did)
        } else {
            store.hideDevice(device.did)
        }
    }

    /// What the device can publish to Apple Home, service by service and under the names Home shows, the main service
    /// first. Excluded services are listed too.
    func homeKitServices(_ device: LocalDevice) -> [CapabilityHomeKitService] {
        guard let snapshot = devices.snapshots[device.did] else { return [] }
        // Called for every row on every render, like `homeKitSupports`; renaming a service in Home changes the names.
        let revision = devices.structureRevision, names = bridge.serviceNamesRevision
        if homeKitServiceLists.revision != revision || homeKitServiceLists.names != names { homeKitServiceLists = (revision, names, [:]) }
        if let known = homeKitServiceLists.devices[device.did] { return known }
        if homeKitLegacyDevices.revision != revision {
            let mapped = Dictionary(devices.synthesizedHome().devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            homeKitLegacyDevices = (revision, mapped)
        }
        let legacy = homeKitLegacyDevices.devices[device.did]
        let services = bridge.homeServices(for: snapshot, legacyDevice: legacy)
        homeKitServiceLists.devices[device.did] = services
        return services
    }

    func isInHomeKit(_ device: LocalDevice, service: CapabilityHomeKitService) -> Bool {
        bridge.excludedServices[device.did]?.contains(service.key) != true
    }

    /// Leaves one service out of Apple Home, or brings it back. An accessory needs a service, so leaving out the last
    /// one keeps the whole device out instead.
    func setInHomeKit(_ device: LocalDevice, service: CapabilityHomeKitService, _ included: Bool) {
        var excluded = bridge.excludedServices[device.did] ?? []
        if included { excluded.remove(service.key) } else { excluded.insert(service.key) }
        bridge.setExcludedServices(excluded, for: device.did)
        if !included, homeKitServices(device).allSatisfy({ excluded.contains($0.key) }) { store.hideDevice(device.did) }
    }

    /// Whether Apple Home gets an accessory for this device at all. Having controls is not enough: the bridge leaves
    /// out a device none of whose controls maps to a Home service, such as a bed with only vendor-defined motors.
    func homeKitSupports(_ device: LocalDevice) -> Bool {
        guard let snapshot = devices.snapshots[device.did] else { return false }
        // Called for every row on every render; the answer only changes with the device's spec.
        let revision = devices.structureRevision
        if homeKitSupport.revision != revision { homeKitSupport = (revision, [:]) }
        if let known = homeKitSupport.devices[device.did] { return known }
        let supported = CapabilityHomeKitMapper.mapsToHome(snapshot)
        homeKitSupport.devices[device.did] = supported
        return supported
    }

    /// Pre-warms HomeKit support flags off the navigation critical path so opening Settings never stalls on first render.
    func warmHomeKitCaches() {
        for device in config.devices {
            _ = homeKitSupports(device)
        }
    }

    func remove(_ device: LocalDevice) {
        try? updateConfiguration { $0.remove(did: device.did) }
    }

    // MARK: Cloud Import

    private var reusableSession: MiSession? {
        guard !rememberedSessionExpired, rememberedSession?.region == importRegion else { return nil }
        return rememberedSession
    }

    private func loadRememberedLogin() {
        if case .value(let data) = vault.lookup(Self.rememberedSessionAccount),
           let session = try? JSONDecoder().decode(MiSession.self, from: data) {
            rememberedSession = session
            importRegion = session.region
        }
    }

    @discardableResult
    func startCloudImport(requiresQRCode: Bool = false) -> Task<Void, Never> {
        cancelImport()
        loginStorageError = nil
        let savedSession = requiresQRCode ? nil : reusableSession
        let region = importRegion
        importState = savedSession == nil ? .loadingQR : .fetching
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { importTask = nil } }
            do {
                try Task.checkCancellation()
                let transport = cloudTransport ?? URLSessionMiTransport()
                if let savedSession {
                    do {
                        let result = try await CloudTokenImport.fetch(session: savedSession, transport: transport, tryOtherRegions: false)
                        try handleFetchedImport(result, scannedSession: nil)
                        return
                    } catch MiCloudError.sessionExpired {
                        try Task.checkCancellation()
                        forgetRememberedLogin()
                        rememberedSessionExpired = rememberedSession != nil
                        importState = .loadingQR
                    }
                }
                let login = MiAccountLogin(transport: transport, redirectlessTransport: cloudTransport, region: region)
                let ticket = try await login.start()
                try Task.checkCancellation()
                importState = .waitingForScan(ticket, expiresAt: Date().addingTimeInterval(ticket.timeout), renewingLogin: savedSession != nil)
                let session = try await login.waitForScan(ticket)
                try Task.checkCancellation()
                importState = .fetching
                let result = try await CloudTokenImport.fetch(session: session, transport: transport, tryOtherRegions: savedSession == nil)
                try handleFetchedImport(result, scannedSession: session)
            } catch MiCloudError.sessionExpired {
                guard !Task.isCancelled else { return }
                // A newly scanned session was also rejected. Let the user retry.
                importState = .needsScan
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                importState = .failed(Self.describe(error))
            }
        }
        importTask = task
        return task
    }

    func cancelImport() {
        importTask?.cancel()
        importTask = nil
        sessionToRemember = nil
        pendingImport = nil
        importState = .idle
    }

    func confirmImportHome(homeID: String?) {
        guard let pending = pendingImport else { return }
        pendingImport = nil
        do {
            try finishImport(pending.result.filtered(homeID: homeID), scannedSession: pending.scannedSession, selectedHomeID: homeID)
        } catch {
            importState = .failed(Self.describe(error))
        }
    }

    func rememberImportedLogin() {
        guard let sessionToRemember else { return }
        guard let data = try? JSONEncoder().encode(sessionToRemember),
              vault.set(data, for: Self.rememberedSessionAccount) else {
            loginStorageError = L10n.tr("无法将米家登录保存到钥匙串。", "Could not save the Xiaomi Home login to Keychain.")
            return
        }
        rememberedSession = sessionToRemember
        rememberedSessionExpired = false
        importRegion = sessionToRemember.region
        self.sessionToRemember = nil
        loginStorageError = nil
    }

    func forgetRememberedLogin() {
        guard rememberedSession != nil else { return }
        guard vault.set(nil, for: Self.rememberedSessionAccount) else {
            loginStorageError = L10n.tr("无法从钥匙串移除米家登录。", "Could not remove the Xiaomi Home login from Keychain.")
            return
        }
        rememberedSession = nil
        rememberedSessionExpired = false
        loginStorageError = nil
    }

    private func handleFetchedImport(_ result: CloudImportResult, scannedSession: MiSession?) throws {
        try Task.checkCancellation()
        if result.homes.count > 1 {
            pendingImport = (result: result, scannedSession: scannedSession)
            importState = .selectingHome(homes: result.homes, totalDevices: result.devices.count)
            return
        }
        try finishImport(result, scannedSession: scannedSession)
    }

    private func finishImport(_ result: CloudImportResult, scannedSession: MiSession?, selectedHomeID: String? = nil) throws {
        try Task.checkCancellation()
        try updateConfiguration { next in
            next.merge(result.devices)
            // Previously imported BLE / BLE Mesh / IR / virtual entries can never work over LAN miIO;
            // remove them when a fresh cloud import explicitly classifies them as unsupported, while
            // keeping Wi-Fi devices that only lacked a LAN IP or token during this fetch.
            let unsupported = Set(result.skipped.filter { CloudTokenImport.isUnsupportedLANReason($0.reason) }.map(\.did))
            if !unsupported.isEmpty {
                next.devices.removeAll { unsupported.contains($0.did) }
            }
            if selectedHomeID != nil {
                let otherHomeIDs = Set(result.skipped.filter { $0.reason == "属于其他米家家庭，本次未导入" }.map(\.did))
                if !otherHomeIDs.isEmpty {
                    next.devices.removeAll { otherHomeIDs.contains($0.did) && $0.addedVia != "manual" }
                }
            }
            let imported = Set(next.devices.map(\.did))
            next.skipped = result.skipped.filter { !imported.contains($0.did) }
            next.importedAt = Date()
        }
        if var scannedSession {
            scannedSession.region = result.region
            sessionToRemember = scannedSession
        }
        let summary = L10n.tr("导入 \(result.devices.count) 台可走局域网的设备", "Imported LAN devices: \(result.devices.count)") +
            (result.skipped.isEmpty ? "" : L10n.tr("，\(result.skipped.count) 台不能（见下方）", "; skipped: \(result.skipped.count) (see device details)")) +
            (result.region == "cn" ? "" : L10n.tr("（服务器：\(result.region)）", " (server: \(result.region))"))
        importState = .completed(importedCount: result.devices.count, summary: summary)
        logger.info("Imported \(result.devices.count, privacy: .public) devices, skipped \(result.skipped.count, privacy: .public)")
    }

    // MARK: Manual Add

    @discardableResult
    func addManually(host: String, token: String, name: String) -> Task<Void, Never>? {
        guard !isAddingManually else { return nil }
        isAddingManually = true
        manualAddError = nil
        lastManualAddSummary = nil
        return Task {
            defer { isAddingManually = false }
            do {
                let device = try await ManualDeviceProbe.probe(
                    host: host, token: token, name: name, transport: lanTransport
                )
                try updateConfiguration { $0.merge([device]) }
                lastManualAddSummary = L10n.tr("已添加 \(device.name)（\(device.model)）", "Added \(device.name) (\(device.model)).")
            } catch {
                manualAddError = Self.describe(error)
            }
        }
    }

    // MARK: Diagnostics

    var currentAppVersionPair: (version: String, build: String) {
        if let appVersionOverride { return appVersionOverride }
        let info = Bundle.main.infoDictionary
        return (
            info?["CFBundleShortVersionString"] as? String ?? "",
            info?["CFBundleVersion"] as? String ?? ""
        )
    }

    var formattedCurrentAppVersion: String {
        let current = currentAppVersionPair
        switch (current.version.isEmpty, current.build.isEmpty) {
        case (false, false): return "\(current.version) (\(current.build))"
        case (false, true): return current.version
        case (true, false): return current.build
        case (true, true): return "—"
        }
    }

    var hasUpdatedSinceSavedDiagnostic: Bool {
        guard let record = savedDiagnosticRecord else { return false }
        let current = currentAppVersionPair
        guard !(current.version.isEmpty && current.build.isEmpty),
              !(record.appVersion.isEmpty && record.appBuild.isEmpty) else {
            return false
        }
        return DiagnosticReport.compareVersions(
            current: current,
            recorded: (record.appVersion, record.appBuild)
        ) == .orderedDescending
    }

    var isBusyWithDiagnostics: Bool {
        if case .verifyingLocalFix = diagnosticFollowUpActivity {
            return true
        }
        return diagnosticsExport == .collecting || diagnosticsUpload == .sending || feedbackUpload == .sending
    }

    func remainingDiagnosticsCooldownSeconds(at now: Date = Date()) -> Int {
        guard let until = diagnosticsUploadCooldownUntil else { return 0 }
        return max(0, Int(ceil(until.timeIntervalSince(now))))
    }

    private func makeFollowUpContext(
        parentCode rawParentCode: String?,
        outcome: DiagnosticReport.FollowUpOutcome = .stillReproducing
    ) throws -> DiagnosticReport.FollowUpContext? {
        guard let trimmed = rawParentCode?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        guard let normalized = DiagnosticReport.normalizeReportCode(trimmed) else {
            throw DiagnosticReport.UploadError.invalidParentCode
        }
        if let record = savedDiagnosticRecord, record.code == normalized {
            var resolvedList: [String] = []
            if case .verified(let check) = diagnosticFollowUpActivity {
                resolvedList = check.resolvedFindings
            }
            return DiagnosticReport.FollowUpContext(
                parentCode: normalized,
                outcome: outcome,
                previousAppVersion: record.appVersion.isEmpty ? nil : record.appVersion,
                previousFindings: record.baseline.findingCodes,
                resolvedFindings: resolvedList
            )
        }
        return DiagnosticReport.FollowUpContext(
            parentCode: normalized,
            outcome: outcome
        )
    }

    private func persistUploadedDiagnostic(
        receipt: DiagnosticReport.UploadReceipt,
        baseline: DiagnosticReport.BaselineSnapshot,
        category: DiagnosticReport.FeedbackCategory?
    ) {
        let ver = currentAppVersionPair
        let record = DiagnosticReport.SavedRecord(
            code: receipt.code,
            submittedAt: Date(),
            expiresAt: receipt.expiresAt,
            appVersion: ver.version,
            appBuild: ver.build,
            categoryRawValue: category?.rawValue,
            baseline: baseline
        )
        savedDiagnosticRecord = record
        diagnosticFollowUpActivity = .idle
        if !usesPreviewDevices {
            DiagnosticReport.saveRecord(record, to: appDefaults)
        }
    }

    /// Runs a purely local live LAN & Bonjour diagnostic sample and diffs it against the stored baseline—zero HTTP calls.
    func verifySavedDiagnosticFix() {
        guard let record = savedDiagnosticRecord, !isBusyWithDiagnostics else { return }
        diagnosticFollowUpActivity = .verifyingLocalFix
        Task { [weak self] in
            guard let self else { return }
            let sampled = await DiagnosticReport.sampleLiveTelemetry(model: self, category: record.category)
            let verification = DiagnosticReport.evaluateLocalFix(
                against: record.baseline,
                category: record.category,
                current: sampled.baseline
            )
            self.diagnosticFollowUpActivity = .verified(verification)
        }
    }

    /// Marks the saved report as resolved locally and clears the stored baseline—zero HTTP calls.
    func confirmSavedDiagnosticResolved() {
        guard let record = savedDiagnosticRecord, !isBusyWithDiagnostics else { return }
        let clearedCode = record.code
        savedDiagnosticRecord = nil
        if !usesPreviewDevices {
            DiagnosticReport.saveRecord(nil, to: appDefaults)
        }
        diagnosticFollowUpActivity = .confirmedResolved(code: clearedCode)
    }

    func dismissSavedDiagnosticRecord() {
        savedDiagnosticRecord = nil
        diagnosticFollowUpActivity = .idle
        if !usesPreviewDevices {
            DiagnosticReport.saveRecord(nil, to: appDefaults)
        }
    }

    /// Sends the zero-privacy report to our diagnostics Worker only when the user explicitly clicks the button,
    /// capped at once per 60 seconds matching the Worker edge rate limit.
    func sendDiagnostics(
        followUpParentCode: String? = nil,
        followUpOutcome: DiagnosticReport.FollowUpOutcome = .stillReproducing,
        endpoint: URL? = nil,
        session: URLSession? = nil
    ) {
        guard !isBusyWithDiagnostics, remainingDiagnosticsCooldownSeconds() == 0 else { return }
        let followUp: DiagnosticReport.FollowUpContext?
        do {
            followUp = try makeFollowUpContext(parentCode: followUpParentCode, outcome: followUpOutcome)
        } catch {
            diagnosticsUpload = .failed(Self.describe(error))
            return
        }
        diagnosticsUpload = .sending
        Task { [weak self] in
            guard let self else { return }
            do {
                let (receipt, baseline) = try await DiagnosticReport.uploadCapturingBaseline(
                    model: self, followUp: followUp, endpoint: endpoint, session: session
                )
                self.persistUploadedDiagnostic(receipt: receipt, baseline: baseline, category: nil)
                self.diagnosticsUpload = .sent(receipt)
                self.armDiagnosticsCooldown(seconds: Self.diagnosticsUploadCooldownSeconds)
            } catch let error as DiagnosticReport.UploadError {
                if case .rateLimited(let retryAfter) = error {
                    self.armDiagnosticsCooldown(seconds: TimeInterval(retryAfter ?? Int(Self.diagnosticsUploadCooldownSeconds)))
                }
                self.diagnosticsUpload = .failed(Self.describe(error))
            } catch {
                self.diagnosticsUpload = .failed(Self.describe(error))
            }
        }
    }

    /// Sends a user-described issue together with the zero-privacy diagnostic snapshot, sharing the same
    /// 60-second rate-limit cooldown as the Settings diagnostic button.
    func sendIssueFeedback(
        _ feedback: DiagnosticReport.Feedback,
        followUpParentCode: String? = nil,
        followUpOutcome: DiagnosticReport.FollowUpOutcome = .stillReproducing,
        endpoint: URL? = nil,
        session: URLSession? = nil
    ) {
        guard !isBusyWithDiagnostics, remainingDiagnosticsCooldownSeconds() == 0 else { return }
        let followUp: DiagnosticReport.FollowUpContext?
        do {
            followUp = try makeFollowUpContext(parentCode: followUpParentCode, outcome: followUpOutcome)
        } catch {
            feedbackUpload = .failed(Self.describe(error))
            return
        }
        var effectiveFeedback = feedback
        if effectiveFeedback.category == nil,
           let parentCode = followUp?.parentCode,
           let saved = savedDiagnosticRecord,
           saved.code == parentCode {
            effectiveFeedback.category = saved.category
        }
        guard !effectiveFeedback.isEmpty || followUp != nil else { return }
        feedbackUpload = .sending
        Task { [weak self] in
            guard let self else { return }
            do {
                let (receipt, baseline) = try await DiagnosticReport.uploadCapturingBaseline(
                    model: self,
                    feedback: effectiveFeedback.isEmpty ? nil : effectiveFeedback,
                    followUp: followUp,
                    endpoint: endpoint,
                    session: session
                )
                self.persistUploadedDiagnostic(
                    receipt: receipt,
                    baseline: baseline,
                    category: effectiveFeedback.category
                )
                self.feedbackUpload = .sent(receipt)
                self.armDiagnosticsCooldown(seconds: Self.diagnosticsUploadCooldownSeconds)
            } catch let error as DiagnosticReport.UploadError {
                if case .rateLimited(let retryAfter) = error {
                    self.armDiagnosticsCooldown(seconds: TimeInterval(retryAfter ?? Int(Self.diagnosticsUploadCooldownSeconds)))
                }
                self.feedbackUpload = .failed(Self.describe(error))
            } catch {
                self.feedbackUpload = .failed(Self.describe(error))
            }
        }
    }

    func clearFeedbackUploadReceipt() {
        if case .sent = feedbackUpload {
            feedbackUpload = .idle
        }
    }

    private func armDiagnosticsCooldown(seconds: TimeInterval, from now: Date = Date()) {
        let clamped = max(1, min(seconds, 3600))
        diagnosticsUploadCooldownUntil = now.addingTimeInterval(clamped)
        diagnosticsCooldownTask?.cancel()
        diagnosticsCooldownTask = Task { [weak self] in
            try? await MonotonicClock.sleep(for: .milliseconds(Int(clamped * 1000) + 50))
            guard !Task.isCancelled, let self else { return }
            if let current = self.diagnosticsUploadCooldownUntil, current <= Date() {
                self.diagnosticsUploadCooldownUntil = nil
            }
        }
    }

    /// Owned here rather than by the settings view: Finder or Mail taking focus closes the menu-bar panel.
    func exportDiagnostics() {
        export { DiagnosticReport.reveal($0) }
    }

    /// Opens a mail draft with the report attached, exporting one first if there is none yet.
    func emailDiagnostics() {
        if case .exported(let url) = diagnosticsExport { DiagnosticReport.email(url); return }
        export { DiagnosticReport.email($0) }
    }

    private func export(then deliver: @escaping @MainActor (URL) -> Void) {
        guard !isBusyWithDiagnostics else { return }
        diagnosticsExport = .collecting
        Task {
            do {
                let url = try await DiagnosticReport.export(model: self)
                diagnosticsExport = .exported(url)
                deliver(url)
            } catch {
                diagnosticsExport = .failed(Self.describe(error))
            }
        }
    }

    // MARK: Rediscovery

    func rediscoverNow() {
        Task { await rediscover() }
    }

    /// A report samples broadcasts without applying newly discovered addresses.
    func diagnosticDiscovery() async -> RediscoveryEvidence {
        if usesPreviewDevices { return .init(at: Date(), outcome: "preview") }
        do {
            let found = try await MiioDiscovery.discover(transport: lanTransport)
            return .completed(found, devices: config.devices)
        } catch {
            return .init(at: Date(), outcome: "failed", failure: LANFailureEvidence(error))
        }
    }

    private func startRediscoveryLoop() {
        rediscoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.rediscover()
                try? await MonotonicClock.sleep(for: Self.rediscoveryInterval)
                guard !Task.isCancelled, let self else { return }
                self.recoverMissingSpecs()
            }
        }
    }

    private func startRecoveryMonitoring() {
        recoveryMonitor = NetworkRecoveryMonitor { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.scheduleNetworkRecovery(reason: reason)
            }
        }
    }

    private func scheduleNetworkRecovery(reason: String) {
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            do { try await MonotonicClock.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.logger.info("Rediscovering LAN and refreshing probes after \(reason, privacy: .public)")
            await self.rediscover()
            await self.devices.refreshNow()
            self.recoverMissingSpecs()
        }
    }

    private func rediscover() async {
        if usesPreviewDevices {
            lastRediscoveryAt = Date()
            rediscoveryEvidence = .init(at: Date(), outcome: "preview")
            lastRediscoveryNote = L10n.tr("预览环境使用模拟设备", "The preview uses simulated devices.")
            return
        }
        guard !isRediscovering else { return }
        isRediscovering = true
        defer { isRediscovering = false }
        do {
            let found = try await MiioDiscovery.discover(transport: lanTransport)
            lastRediscoveryAt = Date()
            var evidence = RediscoveryEvidence.completed(found, devices: config.devices)
            let matches = Set(evidence.matchingDeviceIDs ?? [])
            let unknown = found.count - matches.count
            lastRediscoveryNote = found.isEmpty
                ? L10n.tr("局域网广播暂时没有设备回应（路由器的设备隔离也会拦住广播）", "No devices responded to the LAN broadcast. Router client isolation can also block discovery.")
                : L10n.tr("局域网里找到 \(found.count) 台 miIO 设备", "miIO devices found on the LAN: \(found.count)") + (unknown > 0 ? L10n.tr("，其中 \(unknown) 台还没有 token", "; without a token: \(unknown)") : "")
            var changesSaved: Bool?
            if evidence.addressChangedDeviceIDs?.isEmpty == false {
                logger.info("Device IPs changed; saving")
                do {
                    try updateConfiguration { $0.updateHosts(from: found) }
                    changesSaved = true
                } catch {
                    changesSaved = false
                    lastRediscoveryNote = Self.describe(error)
                }
            }
            evidence.addressChangesSaved = changesSaved
            rediscoveryEvidence = evidence
            await api.retryDiscoveredDevices(matches)
        } catch {
            lastRediscoveryAt = Date()
            rediscoveryEvidence = .init(at: Date(), outcome: "failed", failure: LANFailureEvidence(error))
            lastRediscoveryNote = Self.describe(error)
        }
    }

    // MARK: Specifications

    private var missingSpecRequests: Set<DeviceSpecArchive.Request> {
        Set(config.devices.lazy.filter { self.devices.snapshots[$0.did] == nil }.map(DeviceSpecArchive.Request.init))
    }

    @discardableResult
    private func recoverMissingSpecs() -> Task<Void, Never>? {
        if let specRecovery { return specRecovery }
        guard !missingSpecRequests.isEmpty else { return nil }
        let task = Task { await restoreSpecs() }
        specRecovery = task
        return task
    }

    private func restoreSpecs() async {
        let archive = api.specs
        let source = MiotSpecStore(transport: specTransport ?? URLSessionMiTransport(timeout: 15), cacheDirectory: archive.cacheDirectory)
        var attempted: Set<DeviceSpecArchive.Request> = []
        while !Task.isCancelled {
            let requests = missingSpecRequests.subtracting(attempted)
            guard !requests.isEmpty else { break }
            attempted.formUnion(requests)
            let resolved = await archive.resolve(requests, using: source)
            guard !missingSpecRequests.isDisjoint(with: resolved.keys) else { continue }
            // An import, removal or DHCP update may have completed during the download.
            // Only update the type of a device that still needs the same specification.
            if config.devices.contains(where: { device in
                resolved[.init(device)].map { $0 != device.specType } == true
            }) {
                do {
                    try updateConfiguration { next in
                        for index in next.devices.indices {
                            if let type = resolved[.init(next.devices[index])] { next.devices[index].specType = type }
                        }
                    }
                    continue
                } catch {
                    // A device with an already saved type can still use its restored file.
                }
            }
            devices.reconcileConfiguration(force: true)
            store.refreshNow()
        }
        specRecovery = nil
        attachBridgeIfNeeded()
    }

    // MARK: Persistence

    private static func readConfiguration(_ lookup: CredentialVault.Lookup) throws(ConfigurationError) -> LocalHomeConfig {
        switch lookup {
        case .missing: return LocalHomeConfig()
        case .unavailable: throw .unavailable
        case .value(let data):
            guard let saved = LocalHomeConfig.decode(data) else { throw .invalidData }
            return saved
        }
    }

    func retryLoadingConfiguration() {
        do { adopt(try Self.readConfiguration(vault.lookup(Self.configAccount))) }
        catch { configurationError = error }
    }

    /// A newly unlocked Keychain may contain devices that were never loaded into this process.
    private func updateConfiguration(_ change: (inout LocalHomeConfig) -> Void) throws(ConfigurationError) {
        do throws(ConfigurationError) {
            var next = try Self.readConfiguration(vault.lookup(Self.configAccount))
            change(&next)
            guard let data = next.encoded(), vault.set(data, for: Self.configAccount) else { throw .writeFailed }
            adopt(next)
        } catch {
            configurationError = error
            logger.error("Could not update the saved device configuration")
            throw error
        }
    }

    private func adopt(_ next: LocalHomeConfig) {
        if configurationError != nil && rememberedSession == nil { loadRememberedLogin() }
        configurationError = nil
        config = next
        configBox.value = next
        devices.reconcileConfiguration()
        store.refreshNow()
        recoverMissingSpecs()
        attachBridgeIfNeeded()
    }

    /// The bridge waits for the first imported device, so a fresh install does not advertise an empty bridge.
    private func attachBridgeIfNeeded() {
        guard !bridgeAttached, !config.devices.isEmpty else { return }
        if specRecovery != nil && (devices.snapshots.isEmpty || config.devices.contains(where: {
            devices.snapshots[$0.did] == nil && bridge.hasReservedAccessory(for: $0.did)
        })) { return }
        bridgeAttached = true
        bridge.attach(to: store, capabilities: devices)
    }

    static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// The config as the LAN API's actor reads it, off the main actor.
final class ConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: LocalHomeConfig

    init(_ config: LocalHomeConfig) { self.config = config }

    var value: LocalHomeConfig {
        get { lock.withLock { config } }
        set { lock.withLock { config = newValue } }
    }
}

/// Watches macOS wake events and LAN path changes off the main actor, releasing both cleanly on teardown.
private final class NetworkRecoveryMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "MijiaLAN.networkMonitor", qos: .utility)
    private var wakeObserver: (any NSObjectProtocol)?
    private var lastSignature: (status: NWPath.Status, interfaces: [String], gateways: [String])?

    init(onRecovery: @escaping @Sendable (String) -> Void) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { _ in
            onRecovery("wake")
        }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let signature = (
                status: path.status,
                interfaces: path.availableInterfaces.map(\.name).sorted(),
                gateways: path.gateways.map { String(describing: $0) }.sorted()
            )
            let shouldRecover = self.lock.withLock { () -> Bool in
                defer { self.lastSignature = signature }
                guard let previous = self.lastSignature else { return false }
                guard signature.status == .satisfied else { return false }
                return previous.status != .satisfied
                    || previous.interfaces != signature.interfaces
                    || previous.gateways != signature.gateways
            }
            if shouldRecover { onRecovery("network") }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }
}
