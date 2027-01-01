import Foundation
import MijiaCore
import MijiaLAN

/// Semantic allowlist shared by the App and command-line bridge. Never serializes LocalDevice credentials.
public enum MatterDevicePlan {
    public struct Device: Encodable, Sendable {
        public var did: String
        public var name: String
        /// Stable physical device identity and its unsuffixed display name; logical function IDs remain unchanged.
        public var sourceID: String? = nil
        public var sourceName: String? = nil
        /// Human-readable function name, distinct from the physical device name and its identity.
        public var functionLabel: String? = nil
        /// Ephemeral local journal alias; no identifier or address. Not used for routing or identity.
        public var logAlias: Int? = nil
        /// Reviewed numeric cache inputs for diagnostic conversion tracing only.
        public var nativeValues: [String: Double]? = nil
        public var kind: String
        public var reachable: Bool
        public var on: Bool?
        public var attributes: [String: JSONValue]
    }
    public struct Entry: Sendable {
        public var device: Device
        public var sourceID: String
        public var bindings: [String: DeviceCapability]
    }
    public static func title(_ kind: String) -> String {
        switch kind {
        case "light": L10n.tr("灯光开关", "Light")
        case "outlet": L10n.tr("插座", "Outlet")
        case "dimmableLight": L10n.tr("调光灯", "Dimmable Light")
        case "extendedColorLight": L10n.tr("调光与 RGB 调色", "Brightness & RGB Color")
        case "colorTemperatureLight": L10n.tr("调光与色温", "Brightness & Color Temperature")
        case "fan": L10n.tr("风扇开关与风速", "Fan Power & Speed")
        case "airPurifier": L10n.tr("净化器开关与手动风速", "Purifier Power & Manual Speed")
        case "power": L10n.tr("电源开关（平台可能显示为插座）", "Power Switch (may appear as a plug)")
        case "thermostat": L10n.tr("加热开关与目标温度", "Heating Power & Target Temperature")
        case "windowCovering": L10n.tr("卷帘位置、全开、全关与停止", "Covering Position, Open, Close & Stop")
        case "temperature": L10n.tr("温度", "Temperature")
        case "humidity": L10n.tr("湿度", "Humidity")
        case "illuminance": L10n.tr("光照", "Illuminance")
        case "occupancy": L10n.tr("人体感应", "Occupancy")
        case "contact": L10n.tr("接触传感器", "Contact")
        case "waterShortage": L10n.tr("缺水状态", "Water Shortage")
        case "foodShortage": L10n.tr("缺粮状态", "Food Shortage")
        default: kind
        }
    }
    public static func entries(_ snapshots: [DeviceSnapshot], now: Date = Date(), cacheMaxAge: TimeInterval = 120) -> [Entry] {
        snapshots.sorted { $0.id < $1.id }.flatMap { s -> [Entry] in
            if s.schema.category == "motor-controller", let covering = windowCovering(s) { return [covering] }
            var result: [Entry] = []
            func add(_ suffix: String, _ kind: String, _ bindings: [String: DeviceCapability]) {
                var values: [String: JSONValue] = [:]
                var nativeValues: [String: Double] = [:]
                for (key, cap) in bindings {
                    if kind == "waterShortage" || kind == "foodShortage" {
                        guard let timestamp = s.readings[cap.id]?.updatedAt,
                              cacheMaxAge.isFinite, cacheMaxAge > 0,
                              (0...cacheMaxAge).contains(now.timeIntervalSince(timestamp)) else { continue }
                    }
                    guard let value = s.value(cap.id), (try? cap.validatedReading(value)) != nil else { continue }
                    if let n = value.doubleValue {
                        if n.isFinite, abs(n) <= 4_294_967_295 { nativeValues[key] = n }
                        switch key {
                        case "foodShortage":
                            // Reviewed uint8 enum, not an implicit numeric-to-Boolean conversion.
                            if case .number = value, n == 0 || n == 1 { values[key] = .bool(n == 1) }
                        case "level", "percent":
                            if let max = cap.max, max > 0 { values[key] = .number(n / max * 100) }
                        case "rgb":
                            if case .number = value, n.rounded() == n, (1...16_777_215).contains(n) { values[key] = .number(n) }
                        case "colorTemperature": if n > 0 { values[key] = .number((1_000_000 / n).rounded()) }
                        case "temperature", "targetTemperature":
                            if (-273.15...327.67).contains(n) { values[key] = .number((n * 100).rounded()) }
                        case "humidity":
                            if (0...100).contains(n) { values[key] = .number((n * 100).rounded()) }
                        case "illuminance": values[key] = .number(n <= 0 ? 0 : min(65534, (10000 * log10(n) + 1).rounded()))
                        default: values[key] = value
                        }
                    } else { values[key] = value }
                }
                if let cap = bindings["colorTemperature"], let min = cap.min, let max = cap.max, min > 0 {
                    values["colorTemperatureMin"] = .number((1_000_000 / max).rounded())
                    values["colorTemperatureMax"] = .number((1_000_000 / min).rounded())
                }
                if kind == "thermostat", let cap = bindings["targetTemperature"], let min = cap.min, let max = cap.max {
                    values["targetTemperatureMin"] = .number((min * 100).rounded())
                    values["targetTemperatureMax"] = .number((max * 100).rounded())
                    values["targetTemperatureStep"] = .number((cap.step * 100).rounded())
                }
                let valid = bindings.keys.allSatisfy { values[$0] != nil }
                let label: String
                switch kind {
                case "power": label = ["heater", "towel-rack", "water-heater", "radiator", "thermostat"].contains(bindings["on"]?.service ?? "")
                    ? L10n.tr("加热电源", "Heating Power") : L10n.tr("电源", "Power")
                case "light", "dimmableLight", "colorTemperatureLight", "extendedColorLight": label = L10n.tr("照明", "Lighting")
                case "thermostat": label = L10n.tr("加热温控", "Heating Control")
                case "fan": label = L10n.tr("风扇", "Fan")
                case "airPurifier": label = L10n.tr("空气净化", "Air Purification")
                default: label = title(kind)
                }
                let functionLabel = s.device.model == "yeelink.light.ceiling20" && ["light", "dimmableLight", "colorTemperatureLight", "extendedColorLight"].contains(kind)
                    ? (bindings["on"]?.siid == 200 ? L10n.tr("副灯", "Ambient Light") : L10n.tr("主灯", "Main Light")) : label
                result.append(Entry(device: Device(did: s.id + suffix, name: s.device.name + (suffix.isEmpty ? "" : " · " + title(kind)),
                    sourceID: s.id, sourceName: s.device.name, functionLabel: functionLabel, nativeValues: nativeValues.isEmpty ? nil : nativeValues,
                    kind: kind, reachable: s.isOnline && valid, on: values["on"]?.boolValue, attributes: values),
                    sourceID: s.id, bindings: bindings))
            }
            func writable(_ name: String, service: String? = nil, siid: Int? = nil) -> DeviceCapability? {
                s.capabilities.first { $0.kind == .property && $0.name == name && (service == nil || $0.service == service) && (siid == nil || $0.siid == siid) &&
                    $0.readable && $0.writable && !$0.prepared && ![.unsupported, .reading].contains($0.control) }
            }
            if ["light", "outlet"].contains(s.schema.category), let power = s.primaryPower,
               power.readable, power.writable, power.format == "bool", power.control == .toggle {
                var bindings = ["on": power]
                var kind = s.schema.category
                if kind == "light", let brightness = writable("brightness", service: power.service, siid: power.siid), brightness.isNumeric, brightness.max != nil {
                    bindings["level"] = brightness; kind = "dimmableLight"
                    if let temp = writable("color-temperature", service: power.service, siid: power.siid), temp.isNumeric, temp.min != nil, temp.max != nil {
                        bindings["colorTemperature"] = temp; kind = "colorTemperatureLight"
                    }
                }
                add("", kind, bindings)
            }
            if s.schema.category == "fan", let power = s.primaryPower, power.format == "bool", power.writable,
               let speed = writable("speed-level"), speed.max != nil {
                add("", "fan", ["on": power, "percent": speed])
            }
            if s.schema.category == "air-purifier", let power = s.primaryPower, power.format == "bool", power.writable,
               let speed = writable("favorite-level"), speed.max != nil,
               let mode = writable("mode", service: "air-purifier"),
               mode.options.contains(where: { $0.description.lowercased() == "favorite" }) {
                add("", "airPurifier", ["on": power, "percent": speed])
            }
            func celsius(_ capability: DeviceCapability) -> Bool {
                capability.unit.map { ["celsius", "°C", "℃"].contains($0) } ?? false
            }
            if result.isEmpty, let power = s.primaryPower, power.readable, power.writable,
               power.format == "bool", power.control == .toggle, !power.prepared {
                // Infer heating from the service semantics, not a manufacturer's model string.
                let thermal = ["heater", "towel-rack", "water-heater", "radiator", "thermostat"].contains(power.service)
                if thermal, let target = writable("target-temperature", service: power.service, siid: power.siid),
                   target.isNumeric, let min = target.min, let max = target.max, min >= -273.15, max <= 327.67, min < max,
                   target.step >= 0.01, [min, max, target.step].allSatisfy({ ($0 * 100).isFinite && abs($0 * 100 - ($0 * 100).rounded()) < 0.00001 }),
                   celsius(target),
                   let temperature = s.capabilities.first(where: { $0.kind == .property && $0.name == "temperature" && $0.siid == power.siid && $0.service == power.service && $0.readable && $0.isNumeric && celsius($0) }) {
                    add("", "thermostat", ["on": power, "temperature": temperature, "targetTemperature": target])
                } else {
                    // A genuine idempotent on/off property is distinct from start/feed actions or mode presets.
                    add("", "power", ["on": power])
                }
            }
            // Secondary lighting has its own service and power; never substitute it for the appliance's main power.
            for power in s.capabilities where power.kind == .property && ["light", "ambient-light"].contains(power.service) && power.name == "on" &&
                power.readable && power.writable && power.format == "bool" && power.control == .toggle && !power.prepared {
                guard !result.contains(where: { $0.bindings["on"]?.id == power.id }) else { continue }
                var bindings = ["on": power]
                var kind = "light"
                if let brightness = s.capabilities.first(where: { $0.siid == power.siid && $0.service == power.service && $0.name == "brightness" && $0.isNumeric && $0.control == .number && $0.readable && $0.writable && !$0.prepared && $0.max != nil }) {
                    bindings["level"] = brightness; kind = "dimmableLight"
                    if s.device.model == "yeelink.light.ceiling20", power.siid == 200 {
                        if let rgb = writable("color", service: power.service, siid: power.siid),
                           rgb.iid == 204, rgb.format == "uint32", rgb.unit == "rgb" {
                            bindings["rgb"] = rgb; kind = "extendedColorLight"
                        }
                    } else if let temp = writable("color-temperature", service: power.service, siid: power.siid), temp.isNumeric,
                              let minimum = temp.min, minimum > 0, temp.max != nil {
                        bindings["colorTemperature"] = temp; kind = "colorTemperatureLight"
                    }
                }
                add(":light:\(power.siid)", kind, bindings)
            }
            let sensors: [(String, String)] = [("temperature", "temperature"), ("relative-humidity", "humidity"),
                ("illumination", "illuminance"), ("illuminance", "illuminance"), ("motion-state", "occupancy"), ("contact-state", "contact")]
            // A measurement already carried by an appliance endpoint must not be exposed twice.
            // Compare property identities, not titles, values or service names; another sensor stays independent.
            let boundProperties = Set(result.flatMap { $0.bindings.values.map(\.id) })
            var added: Set<String> = []
            for (name, kind) in sensors {
                if let cap = s.capabilities.first(where: { $0.kind == .property && $0.name == name && $0.readable && !boundProperties.contains($0.id) &&
                    (kind == "occupancy" || kind == "contact" ? $0.format == "bool" : $0.isNumeric) &&
                    (kind != "temperature" || $0.unit == nil || celsius($0)) }), added.insert(kind).inserted {
                    add(":" + kind, kind, [kind: cap])
                }
            }
            // Model/address/semantic allowlist: these two read-only status meanings have field evidence.
            // Do not infer shortages from fault, status, mode, lock, vendor fields or feeder 2.31.
            if s.device.model == "xiaomi.pet_waterer.70m2",
               let cap = s.capabilities.first(where: { $0.kind == .property && $0.siid == 2 && $0.iid == 10 &&
                   $0.service == "pet-drinking-fountain" && $0.name == "water-shortage-status" && $0.format == "bool" && $0.readable && !$0.prepared }) {
                add(":waterShortage", "waterShortage", ["waterShortage": cap])
            }
            if s.device.model == "xiaomi.feeder.pi2001",
               let cap = s.capabilities.first(where: { $0.kind == .property && $0.siid == 2 && $0.iid == 6 &&
                   $0.service == "pet-feeder" && $0.name == "pet-food-left-level" && $0.format == "uint8" && $0.readable && !$0.prepared &&
                   Set($0.options.map(\.value)) == Set([0, 1]) }) {
                add(":foodShortage", "foodShortage", ["foodShortage": cap])
            }
            return result
        }
    }
    private static func windowCovering(_ snapshot: DeviceSnapshot) -> Entry? {
        let service = "motor-controller"
        guard let actual = snapshot.capability(service, "current-position"), actual.readable, actual.min == 0, actual.max == 100,
              let target = snapshot.capability(service, "target-position"), target.readable, target.writable,
              target.min == 0, target.max == 100, target.step == 1,
              let motor = snapshot.capability(service, "motor-control"), motor.writable,
              ["open", "close", "stop"].allSatisfy({ operation in
                  motor.options.contains { $0.description.lowercased() == operation }
              }) else { return nil }

        var attributes: [String: JSONValue] = [:]
        attributes["position"] = snapshot.value(actual.id).flatMap { try? actual.validatedReading($0) }
        attributes["targetPosition"] = snapshot.value(target.id).flatMap { try? target.validatedReading($0) }
        if let status = snapshot.capability(service, "status"),
           let code = snapshot.value(status.id)?.integer,
           let name = status.options.first(where: { $0.value == code })?.description.lowercased() {
            switch name {
            case "stopped": attributes["movement"] = .number(0)
            case "opening", "up": attributes["movement"] = .number(1)
            case "closing", "down": attributes["movement"] = .number(2)
            default: break
            }
        }
        return Entry(device: Device(did: snapshot.id, name: snapshot.device.name, sourceID: snapshot.id,
            sourceName: snapshot.device.name, functionLabel: L10n.tr("卷帘", "Covering"),
            kind: "windowCovering", reachable: snapshot.isOnline, attributes: attributes),
            sourceID: snapshot.id, bindings: ["position": target, "open": motor, "close": motor, "stop": motor])
    }

    public static func devices(_ snapshots: [DeviceSnapshot]) -> [Device] { entries(snapshots).map(\.device) }

    @MainActor public static func execute(controller: DeviceController, endpoint: String, property: String, value: JSONValue) async throws {
        guard let entry = entries(Array(controller.snapshots.values)).first(where: { $0.device.did == endpoint }),
              !["waterShortage", "foodShortage"].contains(entry.device.kind),
              let cap = entry.bindings[property], cap.writable else { throw DeviceControlError.unsupported("Matter attribute") }
        var raw = value
        if entry.device.kind == "windowCovering" {
            if property == "position" {
                guard case .number(let position) = value, let percent = Int(exactly: position), (0...100).contains(percent) else {
                    throw DeviceControlError.invalidValue(property)
                }
            } else {
                guard value == .bool(true), let option = cap.options.first(where: { $0.description.lowercased() == property }) else {
                    throw DeviceControlError.invalidValue(property)
                }
                raw = .number(Double(option.value))
            }
            try await controller.execute(did: entry.sourceID, .set(cap.id, raw))
            return
        }
        if property == "rgb" {
            guard case .number(let rgb) = value, rgb.rounded() == rgb, (1...16_777_215).contains(rgb) else {
                throw DeviceControlError.invalidValue(property)
            }
            try await controller.execute(did: entry.sourceID, .set(cap.id, value))
            return
        }
        if let n = value.doubleValue {
            var converted = n
            switch property {
            case "level", "percent":
                guard (0...100).contains(n), let max = cap.max else { throw DeviceControlError.invalidValue(property) }
                converted = n / 100 * max
            case "colorTemperature":
                guard n > 0 else { throw DeviceControlError.invalidValue(property) }
                converted = 1_000_000 / n
            case "targetTemperature":
                guard n.isFinite else { throw DeviceControlError.invalidValue(property) }
                converted = n / 100
            default: break
            }
            if property != "targetTemperature", let min = cap.min, let max = cap.max {
                converted = Swift.min(max, Swift.max(min, min + ((converted - min) / cap.step).rounded() * cap.step))
            }
            raw = .number(converted)
        }
        if entry.device.kind == "airPurifier", property == "percent",
           let snapshot = controller.snapshots[entry.sourceID],
           let mode = snapshot.capability("air-purifier", "mode"),
           let favorite = mode.options.first(where: { $0.description.lowercased() == "favorite" }) {
            try await controller.execute(did: entry.sourceID, .batch([.set(mode.id, .number(Double(favorite.value))), .set(cap.id, raw)]))
        } else {
            try await controller.execute(did: entry.sourceID, .set(cap.id, raw))
        }
    }

    public static func unmappedControls(_ snapshot: DeviceSnapshot, entries: [Entry]) -> [String] {
        let used = Set(entries.flatMap { $0.bindings.values.map(\.id) })
        return snapshot.controls.filter { $0.writable && !$0.prepared && !used.contains($0.id) }
            .map(\.displayTitle)
    }
}
