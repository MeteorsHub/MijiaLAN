import Foundation
import MijiaCore

/// Complete MIoT schema, including action arguments and enum translations omitted by MijiaCore.
/// It is data, not a per-model device implementation. The same parser drives the panel and HomeKit.
public struct DeviceSchema: Codable, Equatable, Sendable {
    public var model: String?
    public var type: String
    public var description: String?
    public var services: [Service]

    public struct Option: Codable, Equatable, Sendable, Identifiable {
        public var value: Int
        public var description: String
        public var comment: String?
        public var id: Int { value }
        public var title: String { title(isMenuChoice: false) }
        func title(isMenuChoice: Bool) -> String {
            let cleanDescription = CapabilityNames.firstLine(description)
            let label = L10n.isEnglish
                ? (cleanDescription ?? String(value))
                : (CapabilityNames.firstLine(comment) ?? cleanDescription ?? String(value))
            return CapabilityNames.option(label, isMenuChoice: isMenuChoice)
        }
    }
    public struct Property: Codable, Equatable, Sendable {
        public var iid: Int
        public var type: String
        public var description: String?
        public var comment: String?
        public var format: String
        public var access: [String]
        public var gattAccess: [String]?
        public var unit: String?
        public var valueRange: [Double]?
        public var valueList: [Option]?
        enum CodingKeys: String, CodingKey {
            case iid, type, description, comment, format, access, unit
            case gattAccess = "gatt-access"
            case valueRange = "value-range", valueList = "value-list"
        }
        public var name: String { DeviceSchema.shortName(type) }
    }
    public struct Action: Codable, Equatable, Sendable {
        public var iid: Int
        public var type: String
        public var description: String?
        public var comment: String?
        public var inputs: [Int]
        public var outputs: [Int]
        enum CodingKeys: String, CodingKey {
            case iid, type, description, comment
            case inputs = "in", outputs = "out"
        }
        public var name: String { DeviceSchema.shortName(type) }
    }
    public struct Service: Codable, Equatable, Sendable {
        public var iid: Int
        public var type: String
        public var description: String?
        public var properties: [Property]
        public var actions: [Action]
        enum CodingKeys: String, CodingKey { case iid, type, description, properties, actions }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            iid = try c.decode(Int.self, forKey: .iid)
            type = try c.decode(String.self, forKey: .type)
            description = try c.decodeIfPresent(String.self, forKey: .description)
            properties = try c.decodeIfPresent([Property].self, forKey: .properties) ?? []
            actions = try c.decodeIfPresent([Action].self, forKey: .actions) ?? []
        }
        public var name: String { DeviceSchema.shortName(type) }
    }
    public var category: String { Self.shortName(type) }
    public var isCooking: Bool { ["cooker", "health-pot", "juicer", "air-fryer"].contains(category) }
    /// True when every readable property outside `device-information` declares non-empty Bluetooth GATT access
    /// (`gatt-access`), indicating a BLE / BLE Mesh device that relies on a gateway rather than direct LAN miIO.
    public var isBluetoothGattOnly: Bool {
        let readable = services
            .filter { $0.name != "device-information" }
            .flatMap(\.properties)
            .filter { $0.access.contains("read") }
        guard !readable.isEmpty else { return false }
        return readable.allSatisfy { !($0.gattAccess ?? []).isEmpty }
    }
    /// Zero-privacy classification of how the MIoT specification declares property transport access.
    public func diagnosticSpecAccess(model: String) -> String {
        if LegacyMiioProfile.forModel(model) != nil { return "legacyMiio" }
        if isBluetoothGattOnly { return "gattOnly" }
        let hasAnyGatt = services
            .filter { $0.name != "device-information" }
            .flatMap(\.properties)
            .contains { !($0.gattAccess ?? []).isEmpty }
        return hasAnyGatt ? "miotAndGatt" : "miot"
    }
    public static func shortName(_ urn: String) -> String {
        let pieces = urn.split(separator: ":")
        return pieces.count > 3 ? String(pieces[3]) : urn
    }
    public static func bundled(model: String) -> DeviceSchema? {
        guard let url = Bundle.module.url(forResource: model, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    /// Built-in models use their reviewed version. Other models use the archived public definition.
    public static func load(model: String, specType: String?, archive: DeviceSpecArchive = .standard) -> DeviceSchema? {
        if let schema = bundled(model: model) { return DevicePatches.schema(schema, model: model) }
        return DevicePatches.schema(specType.flatMap(archive.schema(for:)), model: model)
    }
    public static let bundledModels = [
        "dmaker.fan.p28", "zhimi.airpurifier.rma1", "yeelink.light.lamp4", "lumi.acpartner.mcn02",
        "chuangmi.plug.m3", "cuco.plug.v3", "careli.fryer.maf07c", "chunmi.cooker.cmwy3",
        "chunmi.health_pot.a1", "chunmi.juicer.a1",
    ]
    public var coreSpec: MiotDeviceSpec? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(MiotDeviceSpec.self, from: data)
    }
}

public struct DeviceCapability: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case property, action }
    public enum Control: String, Sendable { case toggle, number, choice, button, reading, unsupported }
    public var id: String
    public var model: String = ""
    public var specification: String = ""
    public var declaredAccess: [String] = []
    public var kind: Kind
    public var siid: Int
    public var iid: Int
    public var service: String
    public var name: String
    public var title: String
    public var format: String
    public var readable: Bool
    public var writable: Bool
    public var unit: String?
    public var range: [Double]?
    public var options: [DeviceSchema.Option]
    public var inputs: [Int]
    public var outputs: [Int]
    public var control: Control
    public var prepared: Bool
    public var limitation: String?
    public var lowFrequency: Bool
    /// Defined in the manufacturer's own namespace rather than the shared `urn:miot-spec-v2` one.
    public var vendorDefined: Bool = false
    public var min: Double? { range?.first }
    public var max: Double? { range.flatMap { $0.count >= 2 ? $0[1] : nil } }
    public var step: Double { range.flatMap { $0.count >= 3 ? $0[2] : nil } ?? 1 }
    public var isNumeric: Bool { format == "float" || format.hasPrefix("int") || format.hasPrefix("uint") }
    private var isNextMenu: Bool { prepared && ["mode", "cook-mode"].contains(name) }
    public var displayTitle: String {
        if isNextMenu { return L10n.tr("下次菜单", "Next Menu") }
        return prepared ? L10n.tr("下次\(title)", "Next \(title)") : title
    }
    public var displayUnit: String { CapabilityNames.unit(unit, name: name) }

    public static func propertyID(_ siid: Int, _ piid: Int) -> String { "p:\(siid):\(piid)" }
    public static func actionID(_ siid: Int, _ aiid: Int) -> String { "a:\(siid):\(aiid)" }

    /// Readings retain their precision until the destination (such as HAP) applies its advertised step.
    /// Command validation below remains strict: read normalization must never weaken device writes.
    public func validatedReading(_ value: JSONValue) throws -> JSONValue {
        switch validateReading(value) {
        case .success(let normalized): return normalized
        case .failure: throw DeviceControlError.invalidValue(title)
        }
    }

    /// Timers, wake-up / sleep-aid durations, brightness and fan speeds often report `0` on the wire while disabled
    /// or powered off even when the vendor spec declares a write range starting at `1` or `20` (e.g. `leishi` lights).
    private var allowsZeroWhenInactive: Bool {
        guard options.isEmpty else { return false }
        if ["kelvin", "celsius"].contains(unit) || name.contains("temperature") || name.hasSuffix("-ct") {
            return false
        }
        if ["minutes", "seconds", "hours", "days", "percentage"].contains(unit) {
            return true
        }
        let lower = name.lowercased()
        return ["time", "delay", "duration", "minute", "countdown", "bright", "speed", "level"].contains { lower.contains($0) }
    }

    func validateReading(_ value: JSONValue) -> Result<JSONValue, DeviceReading.ValidationFailure> {
        if format == "bool" {
            if case .bool = value { return .success(value) }
            if case .number(let n) = value {
                return n == 0 || n == 1 ? .success(.bool(n == 1)) : .failure(.invalidBoolean)
            }
            return .failure(.typeMismatch)
        }
        if isNumeric {
            guard case .number(let n) = value else { return .failure(.typeMismatch) }
            guard n.isFinite else { return .failure(.nonFiniteNumber) }
            if let min, n < min {
                if n == 0, min > 0, allowsZeroWhenInactive { return .success(value) }
                return .failure(.belowMinimum)
            }
            if let max, n > max { return .failure(.aboveMaximum) }
            // Specs often list fewer options than the firmware reports, such as a fan whose mode list holds only
            // Auto. An unlisted number is still what the device says: it matches none of the options.
            return .success(value)
        }
        guard format == "string" else { return .failure(.unsupportedFormat) }
        if case .string = value { return .success(value) }
        return .failure(.typeMismatch)
    }

    /// Whether `value` is one of the spec's options, or the property has no option list.
    public func lists(_ value: JSONValue) -> Bool {
        options.isEmpty || options.contains { Double($0.value) == value.doubleValue }
    }

    public func validated(_ value: JSONValue) throws -> JSONValue {
        if format == "bool" {
            guard case .bool = value else { throw DeviceControlError.invalidValue(title) }
            return value
        }
        if isNumeric {
            // Legacy miIO numeric strings are normalized by LegacyMiioProfile before this boundary.
            // A native MIoT numeric property must actually contain a JSON number.
            guard case .number(let n) = value, n.isFinite else { throw DeviceControlError.invalidValue(title) }
            if format != "float", n.rounded() != n { throw DeviceControlError.invalidValue(title) }
            if let min, n < min { throw DeviceControlError.invalidValue(title) }
            if let max, n > max { throw DeviceControlError.invalidValue(title) }
            if !options.isEmpty, !options.contains(where: { Double($0.value) == n }) { throw DeviceControlError.invalidValue(title) }
            if let min, step > 0, abs((n - min) / step - ((n - min) / step).rounded()) > 0.00001 {
                throw DeviceControlError.invalidValue(title)
            }
            return .number(n)
        }
        throw DeviceControlError.unsupported(limitation ?? title)
    }

    public func optionTitle(_ option: DeviceSchema.Option) -> String {
        option.title(isMenuChoice: isNextMenu)
    }

    public func formatted(_ value: JSONValue?) -> String {
        guard let value else { return L10n.tr("尚无读数", "No Reading") }
        if let n = value.doubleValue {
            if let option = options.first(where: { Double($0.value) == n }) { return optionTitle(option) }
            let text = n.rounded() == n ? String(format: "%.0f", n) : String(format: "%.1f", n)
            return text + displayUnit
        }
        if case .bool(let b) = value { return b ? L10n.tr("开", "On") : L10n.tr("关", "Off") }
        return value.stringValue ?? L10n.tr("尚无读数", "No Reading")
    }
}

public enum DeviceControlError: LocalizedError, Equatable, Sendable {
    case offline, unavailable(String), invalidValue(String), unsupported(String), missingInput(String)
    case notConfirmed, wrongDevice, busy
    /// An action timed out while reads still succeed.
    case unanswered
    /// An action's arguments do not pair with its spec inputs; nothing was sent.
    case argumentMismatch
    public var errorDescription: String? {
        switch self {
        case .unanswered: return L10n.tr("设备在线，但没有回应这条指令。已重新读取当前状态。", "The device is online but did not answer this command. Its current state was read again.")
        case .argumentMismatch: return L10n.tr("动作参数与设备规格不符，未发送指令", "The action's arguments do not match the device specification. No command was sent.")
        case .offline: return L10n.tr("设备离线，未执行操作", "The device is offline. No command was sent.")
        case .unavailable(let s): return L10n.tr("无法读取：\(s)", "Could not read: \(s)")
        case .invalidValue(let s): return L10n.tr("参数超出设备允许范围：\(s)", "Value outside the device's allowed range: \(s)")
        case .unsupported(let s): return L10n.tr("暂不支持：\(CapabilityNames.limitation(s))", "Not supported yet: \(CapabilityNames.limitation(s))")
        case .missingInput(let s): return L10n.tr("请先选择\(s)", "Select \(s) first.")
        case .notConfirmed: return L10n.tr("指令已发送，但尚未确认设备状态", "Command sent, but the device state has not been confirmed.")
        case .wrongDevice: return L10n.tr("设备身份与清单不符，未发送控制指令", "Device identity does not match the list. No control command was sent.")
        case .busy: return L10n.tr("设备正在执行操作", "The device is busy.")
        }
    }
}

public struct DeviceReading: Equatable, Sendable {
    public enum ValidationFailure: String, Encodable, Sendable, Error {
        case typeMismatch, invalidBoolean, nonFiniteNumber, belowMinimum, aboveMaximum, unsupportedFormat
    }

    public struct Validation: Equatable, Encodable, Sendable {
        public let at: Date
        public let reason: ValidationFailure
        public let expectedFormat: String
        public let actualType: String
        public let actualNumber: Double?
        public let minimum: Double?
        public let maximum: Double?

        init(at: Date, reason: ValidationFailure, capability: DeviceCapability, value: JSONValue) {
            self.at = at
            self.reason = reason
            expectedFormat = capability.format
            minimum = capability.min
            maximum = capability.max
            // Rejected strings and compound values may contain arbitrary device data.
            switch value {
            case .number(let number): (actualType, actualNumber) = ("number", number.isFinite ? number : nil)
            case .string: (actualType, actualNumber) = ("string", nil)
            case .bool: (actualType, actualNumber) = ("boolean", nil)
            case .null: (actualType, actualNumber) = ("null", nil)
            case .array: (actualType, actualNumber) = ("array", nil)
            case .object: (actualType, actualNumber) = ("object", nil)
            }
        }

        public var errorDescription: String {
            switch reason {
            case .typeMismatch:
                L10n.tr("设备返回的数据类型与规格不符（收到 \(actualType)，规格为 \(expectedFormat)）",
                        "The returned data type does not match the specification (received \(actualType), expected \(expectedFormat)).")
            case .invalidBoolean:
                L10n.tr("设备返回的开关状态值不符合规格",
                        "The returned boolean value does not match the device specification.")
            case .nonFiniteNumber:
                L10n.tr("设备返回的数值无效",
                        "The device returned a non-finite number.")
            case .belowMinimum:
                L10n.tr("设备返回的数值低于规格下限",
                        "The returned value is below the specification minimum.")
            case .aboveMaximum:
                L10n.tr("设备返回的数值高于规格上限",
                        "The returned value is above the specification maximum.")
            case .unsupportedFormat:
                L10n.tr("暂不支持此属性的数据格式（\(expectedFormat)）",
                        "Unsupported property data format (\(expectedFormat)).")
            }
        }
    }

    public var value: JSONValue?
    public var updatedAt: Date?
    public var code: Int?
    public var error: String?
    public internal(set) var validation: Validation?
    public init(value: JSONValue? = nil, updatedAt: Date? = nil, code: Int? = nil, error: String? = nil) {
        self.value = value; self.updatedAt = updatedAt; self.code = code; self.error = error
    }
    public var isAvailable: Bool { value != nil && error == nil && (code == nil || code == 0) }
}

public struct DeviceSnapshot: Equatable, Sendable, Identifiable {
    public var device: LocalDevice
    public var schema: DeviceSchema { didSet { coreSpec = schema.coreSpec } }
    public var capabilities: [DeviceCapability] {
        didSet { capabilitiesByID = Dictionary(capabilities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    public private(set) var coreSpec: MiotDeviceSpec?
    public private(set) var capabilitiesByID: [String: DeviceCapability]
    public var readings: [String: DeviceReading] = [:]
    public var prepared: [String: JSONValue] = [:]
    public var health = LANDeviceHealth()
    public var lastCommand: String?
    public var commandReceipt: DeviceCommandReceipt?
    /// The menu from a local start confirmed to be running. Cleared when that run ends or can no longer be tracked.
    var startedHealthPotMenu: Int?
    public init(device: LocalDevice, schema: DeviceSchema, capabilities: [DeviceCapability],
                readings: [String: DeviceReading] = [:], prepared: [String: JSONValue] = [:], health: LANDeviceHealth = LANDeviceHealth()) {
        self.device = device; self.schema = schema; self.capabilities = capabilities
        self.coreSpec = schema.coreSpec
        self.capabilitiesByID = Dictionary(capabilities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.readings = readings; self.prepared = prepared; self.health = health
    }
    public var id: String { device.did }
    public var isOnline: Bool { health.state == .online }
    /// True when a previously imported device has finished probing as unreachable (`offline`), has never answered
    /// over LAN miIO, was not verified via manual LAN handshake or explicit Wi-Fi `pid`, and has a purely GATT-backed spec.
    public var isUnsupportedBluetoothMesh: Bool {
        health.state == .offline
            && health.lastSeen == nil
            && device.addedVia != "manual"
            && ![0, 8].contains(device.cloudPid)
            && schema.isBluetoothGattOnly
    }
    public var controls: [DeviceCapability] { capabilities.filter { $0.control != .unsupported && $0.control != .reading } }
    /// True when the specification declares no properties or actions outside metadata services
    /// (`device-information`, etc.), such as a pure Bluetooth pass-through gateway (`cgllc.gateway.s1`).
    public var hasEmptyCapabilitySpec: Bool {
        capabilities.isEmpty
    }
    /// True when the device currently exposes neither controllable capabilities nor readable properties
    /// (either because the specification is empty or because none of its declared features are adapted yet).
    public var hasNoUsableCapabilities: Bool {
        controls.isEmpty && !capabilities.contains(where: \.readable)
    }
    /// True when a `gateway` device declares no properties or actions outside metadata services.
    public var isPassiveGateway: Bool {
        schema.category == "gateway" && capabilities.isEmpty
    }
    public var primaryPower: DeviceCapability? {
        capability(schema.category, "on") ?? (schema.category == "outlet" ? capability("switch", "on") : nil)
    }
    public func capability(_ service: String, _ name: String) -> DeviceCapability? {
        capabilities.first { $0.kind == .property && $0.service == service && $0.name == name }
    }
    public func value(_ id: String) -> JSONValue? {
        guard readings[id]?.isAvailable == true else { return nil }
        return readings[id]?.value
    }
    public func value(_ service: String, _ name: String) -> JSONValue? {
        capability(service, name).flatMap { value($0.id) }
    }
    public func controlValue(_ c: DeviceCapability) -> JSONValue? { c.prepared ? prepared[c.id] : value(c.id) }

    /// The kettle's reported state; nil for other models, and when the last read failed or is not one of its states.
    public var healthPotStatus: HealthPotStatus? {
        guard device.model == HealthPotStatus.model else { return nil }
        return value("health-pot", "status")?.integer.flatMap(HealthPotStatus.init(rawValue:))
    }

    /// The built-in menu ID starts at 1 (Boil Water is 5, Keep Warm is 6).
    /// Convert it to the zero-based index accepted by the start action.
    public var healthPotMenu: Int? {
        guard healthPotRecipeType == 0, let id = value("custom", "menu-id")?.integer, id > 0 else { return nil }
        return id - 1
    }

    var healthPotRecipeType: Int? {
        guard device.model == HealthPotStatus.model else { return nil }
        return value("custom", "recipe-type")?.integer
    }

    public var activeHealthPotMenu: Int? {
        guard healthPotStatus?.isActive == true, (healthPotRecipeType ?? 0) == 0 else { return nil }
        return healthPotMenu ?? startedHealthPotMenu
    }

    mutating func reconcileHealthPotMenu() {
        guard let startedHealthPotMenu else { return }
        if !isOnline || healthPotStatus.map({ !$0.isActive }) == true || (healthPotRecipeType ?? 0) != 0
            || healthPotMenu.map({ $0 != startedHealthPotMenu }) == true {
            self.startedHealthPotMenu = nil
        }
    }

    public func permitsHealthPotAction(_ action: DeviceCapability) -> Bool {
        guard device.model == HealthPotStatus.model, action.service == "health-pot" else { return true }
        let status = healthPotStatus
        switch action.name {
        case "start-cook":
            return status?.canStart == true
                && action.inputs.allSatisfy { prepared[DeviceCapability.propertyID(action.siid, $0)] != nil }
        case "cancel-cooking":
            return status?.isStopped != true && status != .updating
        default:
            return true
        }
    }

    /// Contact/read timestamps remain accurate without making a no-change poll a semantic update.
    func hasSameValues(as other: DeviceSnapshot?) -> Bool {
        guard let other, health.state == other.health.state, health.lastError == other.health.lastError,
              prepared == other.prepared, startedHealthPotMenu == other.startedHealthPotMenu,
              readings.count == other.readings.count else { return false }
        return readings.allSatisfy { id, reading in
            guard let previous = other.readings[id] else { return false }
            return reading.value == previous.value && reading.code == previous.code && reading.error == previous.error
        }
    }
}

/// States of the chunmi.health_pot.a1 health-pot service.
public enum HealthPotStatus: Int, Sendable {
    case idle = 1, running = 2, scheduled = 3, keepingWarm = 4
    case potOutIdle = 5, potOutRunning = 6, potOutScheduled = 7, potOutKeepingWarm = 8
    case fault = 9, updating = 10, finished = 11

    /// The only model whose status numbers these are.
    public static let model = "chunmi.health_pot.a1"

    /// Cooking, scheduled or keeping warm, with the pot on its base or lifted off.
    public var isActive: Bool {
        switch self {
        case .running, .scheduled, .keepingWarm, .potOutRunning, .potOutScheduled, .potOutKeepingWarm: true
        default: false
        }
    }

    public var isStopped: Bool { self == .idle || self == .potOutIdle || self == .finished }
    /// At rest on its base: the only states a start is accepted from.
    public var canStart: Bool { self == .idle || self == .finished }
}

public struct DeviceCommandReceipt: Equatable, Sendable {
    public var capabilityID: String
    public var requestedAt: Date
    public var acceptedAt: Date?
    public var confirmedAt: Date?
    public var checkingStateAfterFailure = false
    public var error: String?
    public init(capabilityID: String) { self.capabilityID = capabilityID; requestedAt = Date() }
}

/// One command as the diagnostics file shows it: what was asked, the request that went out, and how it ended.
public struct DeviceCommandRecord: Equatable, Sendable {
    public enum Source: String, Sendable { case mac, appleHome }
    public enum Outcome: String, Sendable {
        /// A next-menu setting held on the Mac; nothing is sent until the action runs.
        case prepared
        /// The device accepted it; its state was not read back, or does not report it.
        case accepted
        /// The device accepted it and its state then showed the result.
        case confirmed
        case failed
    }
    public var at: Date
    public var source: Source
    public var capabilityID: String
    /// The miIO method and params as sent, such as `action {"aiid":1,…,"in":[{"piid":3,"value":5}]}`. Nil when
    /// nothing was sent: a held next-menu setting, or a command refused before sending.
    public var request: String?
    public var outcome: Outcome = .failed
    public var error: String?
    /// The error's case, such as `unanswered` or `deviceError(code: -4004, …)`, independent of the language.
    public var errorCode: String?
    public var milliseconds = 0
    /// The device's status number before and after, where its category has one.
    public var statusBefore: Int?
    public var statusAfter: Int?
    /// Whether reads still succeeded afterwards: a failed command on a device that answers reads was ignored, not lost.
    public var onlineAfter = false

    public init(at: Date, source: Source, capabilityID: String, request: String?, statusBefore: Int? = nil) {
        self.at = at; self.source = source; self.capabilityID = capabilityID; self.request = request
        self.statusBefore = statusBefore
    }
}

/// Configuration by semantic service/property. Model-specific entries only express protocol differences.
public enum DeviceCapabilityCatalog {
    private static let excludedServices: Set<String> = [
        "device-information", "self-check", "air-condition-outlet-matching", "aqi",
    ]
    private static let actionNames: Set<String> = ["start-cook", "cancel-cooking", "pause", "resume-cook"]
    private static let preparedNames: Set<String> = [
        "mode", "cook-mode", "target-time", "target-temperature", "auto-keep-warm", "target-cooking-measure",
        "texture", "reservation-left-time", "cooking-weight", "turn-pot-config",
    ]
    private static let unverifiedNames: Set<String> = [
        "swing-updown-manual", "swing-lr-manual", "start-left", "start-right", "start-up", "start-down",
        "recipe-id", "recipe-name", "recipe-sync", "data-value", "enable-time-period",
    ]

    public static func capabilities(schema: DeviceSchema, model: String) -> [DeviceCapability] {
        let legacy = LegacyMiioProfile.forModel(model)
        var result: [DeviceCapability] = []
        var seen: Set<String> = []
        var specific: [String: String] = [:]
        var qualifiers: [Int: String] = [:]
        for service in schema.services where !excludedServices.contains(service.name) {
            if qualifiers[service.iid] == nil { qualifiers[service.iid] = CapabilityNames.service(service.name, description: service.description) }
            let argumentIDs = Set(service.actions.filter { actionNames.contains($0.name) }.flatMap(\.inputs))
            for p in service.properties {
                // A repeated schema entry addresses the same property. Keep its first definition consistently
                // with DeviceSnapshot.capabilitiesByID, rather than exposing duplicate controls or requests.
                guard seen.insert(DeviceCapability.propertyID(service.iid, p.iid)).inserted else { continue }
                let prepared = schema.isCooking && (argumentIDs.contains(p.iid) || (service.name == schema.category && preparedNames.contains(p.name)))
                var readable = p.access.contains("read")
                var writable = p.access.contains("write")
                var limitation: String?
                if let legacy {
                    let binding = legacy.property(siid: service.iid, piid: p.iid)
                    readable = readable && binding != nil
                    writable = writable && binding?.isWritable == true
                    if binding == nil { limitation = "规格存在，尚无经过确认的旧 miIO 映射" }
                }
                let numeric = p.format == "float" || p.format.hasPrefix("int") || p.format.hasPrefix("uint")
                let knownRange = (p.valueRange?.count ?? 0) >= 2 || !(p.valueList ?? []).isEmpty
                var control: DeviceCapability.Control = readable ? .reading : .unsupported
                if prepared || writable {
                    if p.format == "bool" { control = readable || prepared ? .toggle : .button }
                    else if !(p.valueList ?? []).isEmpty { control = .choice }
                    else if numeric && knownRange { control = .number }
                    else { limitation = "缺少可验证的参数定义，暂不写入" }
                }
                if unverifiedNames.contains(p.name) || (p.format == "string" && writable) {
                    limitation = "厂商参数或停止语义尚未确认，暂不写入"
                    writable = false; control = readable ? .reading : .unsupported
                }
                if !readable && !writable && !prepared { control = .unsupported }
                var options = p.valueList ?? []
                // An option's explanation goes unless it is what tells two options apart, as in 充电中 and 充电中(断点中).
                let short = options.map { CapabilityNames.comment($0.comment) }
                for i in options.indices where short[i] == nil || short.filter({ $0 == short[i] }).count == 1 { options[i].comment = short[i] }
                var unit = p.unit
                let description = CapabilityNames.firstLine(p.description)
                let comment = L10n.isEnglish ? p.description.flatMap(CapabilityNames.comment) : CapabilityNames.comment(p.comment)
                var title = CapabilityNames.property(service: service.name, name: p.name, fallback: comment ?? description ?? p.name)
                specific[DeviceCapability.propertyID(service.iid, p.iid)] = comment
                // A further power switch belongs to a part of the device, such as a bath heater's light.
                let main = service.name == schema.category || schema.category == "outlet" && service.name == "switch"
                if p.name == "on", !main, title == L10n.tr("电源", "Power"),
                   let part = comment.flatMap({ CapabilityNames.genericNames.contains($0.lowercased()) ? nil : $0 }) ?? qualifiers[service.iid] {
                    title = part
                }
                if model == "dmaker.fan.p28", service.iid == 3, p.iid == 1 { unit = "minutes" }
                if p.name.contains("swing-included-angle") { unit = "arcdegrees" }
                if model == "cuco.plug.v3" {
                    if service.iid == 2, p.iid == 2 {
                        // Meanings preserved in the reviewed raw specification's Chinese comment.
                        options = [L10n.tr("恢复断电前状态", "Restore Previous State"), L10n.tr("上电打开", "Turn On"), L10n.tr("上电关闭", "Stay Off")].enumerated().map { .init(value: $0.offset, description: $0.element) }
                        control = .choice
                    }
                    if service.iid == 11, p.iid == 1 { title = L10n.tr("累计电量（原始值 × 0.01 kWh）", "Energy Used (raw value × 0.01 kWh)") }
                    if service.iid == 8, p.iid == 3 { writable = false; control = .reading }
                    if service.iid == 5 {
                        writable = false; control = readable ? .reading : .unsupported
                        limitation = "复合循环计划尚未确认，暂不启用或修改"
                    }
                }
                if schema.isCooking, p.name == "current-keep-warm" {
                    // A current-state field is not a future cooking parameter.
                    writable = false; control = .reading
                }
                result.append(DeviceCapability(
                    id: DeviceCapability.propertyID(service.iid, p.iid), model: model, specification: schema.type, declaredAccess: p.access, kind: .property, siid: service.iid, iid: p.iid,
                    service: service.name, name: p.name, title: title, format: p.format, readable: readable,
                    writable: writable, unit: unit, range: p.valueRange, options: options, inputs: [], outputs: [],
                    control: control, prepared: prepared, limitation: limitation,
                    lowFrequency: ["filter", "power-consumption", "on-off-count"].contains(service.name),
                    vendorDefined: !p.type.hasPrefix("urn:miot-spec-v2:")
                ))
            }
            for a in service.actions {
                guard seen.insert(DeviceCapability.actionID(service.iid, a.iid)).inserted else { continue }
                let description = CapabilityNames.firstLine(a.description)
                let comment = L10n.isEnglish ? a.description.flatMap(CapabilityNames.comment) : CapabilityNames.comment(a.comment)
                specific[DeviceCapability.actionID(service.iid, a.iid)] = comment
                // A legacy device runs only the actions its profile maps to methods.
                let reachable = legacy.map { $0.action(siid: service.iid, aiid: a.iid) != nil } ?? true
                let supported = reachable && (actionNames.contains(a.name) && service.name == schema.category
                    || schema.category == "vacuum" && VacuumStatus.isSupported(a, service: service.name))
                result.append(DeviceCapability(
                    id: DeviceCapability.actionID(service.iid, a.iid), model: model, specification: schema.type, kind: .action, siid: service.iid, iid: a.iid,
                    service: service.name, name: a.name,
                    title: CapabilityNames.action(a.name, fallback: comment ?? description ?? a.name),
                    format: "action", readable: false, writable: supported, unit: nil, range: nil, options: [],
                    inputs: a.inputs, outputs: a.outputs, control: supported ? .button : .unsupported, prepared: false,
                    limitation: supported ? nil : reachable ? "维护操作或厂商复合参数，不作为日常控制" : "规格存在，尚无经过确认的旧 miIO 映射", lowFrequency: false,
                    vendorDefined: !a.type.hasPrefix("urn:miot-spec-v2:")
                ))
            }
        }
        distinguish(&result, specific: specific, qualifiers: qualifiers, reviewed: DeviceSchema.bundledModels.contains(model))
        return result
    }

    /// Home lists a device's controls side by side, as does the Mac panel, so no two may share a title. A repeated
    /// title takes its spec comment where that sets it apart ("速冷模式"), else its service's qualifier ("右键模式"),
    /// else a number. Reviewed models keep their curated names and only gain numbers.
    static func distinguish(_ caps: inout [DeviceCapability], specific: [String: String], qualifiers: [Int: String], reviewed: Bool) {
        func repeated() -> [[Int]] {
            Dictionary(grouping: caps.indices.filter { !caps[$0].title.isEmpty }) { caps[$0].title }.values
                .filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
        }
        for group in reviewed ? [] : repeated() {
            let title = caps[group[0]].title
            let names = group.map { specific[caps[$0].id].flatMap { $0 == title || CapabilityNames.genericNames.contains($0.lowercased()) ? nil : $0 } }
            for (i, index) in group.enumerated() where names[i] != nil && names.filter({ $0 == names[i] }).count == 1 {
                caps[index].title = names[i]!
            }
        }
        for group in reviewed ? [] : repeated() {
            let labels = group.map { qualifiers[caps[$0].siid] }
            // When every member has a qualifier all read alike ("左键模式", "右键模式"); otherwise the first, normally
            // the main service, keeps the plain title.
            let all = labels.allSatisfy { $0 != nil } && Set(labels).count > 1
            for (i, index) in group.enumerated() {
                guard let label = labels[i], all || i > 0 && label != labels[0] else { continue }
                caps[index].title = qualified(caps[index], label)
            }
        }
        for group in repeated() {
            for (n, index) in group.enumerated().dropFirst() { caps[index].title += " \(n + 1)" }
        }
    }

    /// "新风" and 左右摇头 make 新风左右摇头; a further power switch is the part itself, and a reset names what it resets.
    private static func qualified(_ c: DeviceCapability, _ label: String) -> String {
        if c.name == "on" && c.title == L10n.tr("电源", "Power") { return label }
        if c.title.hasPrefix(label) { return c.title }
        if L10n.isEnglish { return label + " " + c.title }
        return c.title.hasPrefix("重置") ? "重置" + label + c.title.dropFirst(2) : label + c.title
    }
}
