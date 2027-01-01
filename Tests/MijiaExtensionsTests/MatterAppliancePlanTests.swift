import Foundation
import MijiaCore
import Testing
@testable import MijiaExtensions
@testable import MijiaLAN

struct MatterAppliancePlanTests {
    private func snapshot(_ fixture: String, model: String) throws -> DeviceSnapshot {
        let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "json"))
        let schema = try JSONDecoder().decode(DeviceSchema.self, from: Data(contentsOf: url))
        let device = LocalDevice(did: "123", name: "Fixture", model: model, host: "test", token: "00112233445566778899aabbccddeeff", specType: schema.type)
        return DeviceSnapshot(device: device, schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: model), health: LANDeviceHealth(state: .online))
    }

    @Test("A different model with the same heating capabilities gets a thermostat with Celsius limits and strict availability")
    func genericHeating() throws {
        var s = try snapshot("iot.tow_w.jd015", model: "test.generic.heater")
        s.readings["p:2:1"] = DeviceReading(value: .bool(true))
        s.readings["p:2:5"] = DeviceReading(value: .number(65))
        s.readings["p:2:6"] = DeviceReading(value: .number(59))
        let entry = try #require(MatterDevicePlan.entries([s]).first)
        #expect(MatterDevicePlan.entries([s]).map { $0.device.kind } == ["thermostat"])
        #expect(entry.device.kind == "thermostat" && entry.device.reachable)
        #expect(entry.device.attributes["targetTemperature"] == .number(6500))
        #expect(entry.device.attributes["temperature"] == .number(5900))
        #expect(entry.device.attributes["targetTemperatureMin"] == .number(4000))
        #expect(entry.device.attributes["targetTemperatureMax"] == .number(6500))
        #expect(entry.device.attributes["targetTemperatureStep"] == .number(500))
        s.readings["p:2:5"] = DeviceReading(code: -4004, error: "rejected")
        #expect(MatterDevicePlan.entries([s]).first?.device.reachable == false)
        s.readings["p:2:5"] = DeviceReading(value: .bool(true)) // A code-zero type conflict remains unavailable.
        #expect(MatterDevicePlan.entries([s]).first?.device.reachable == false)
    }

    @Test("A thermostat suppresses only its exact bound measurement; a second sensor remains independent even with the same title and value")
    func distinctThermostatSensor() throws {
        var s = try snapshot("iot.tow_w.jd015", model: "test.generic.multisensor-heater")
        var schema = s.schema
        let serviceIndex = try #require(schema.services.firstIndex { $0.iid == 2 })
        var extra = schema.services[serviceIndex]
        extra.iid = 20
        extra.properties = extra.properties.filter { $0.iid == 6 }
        // Leave this sensor before the thermostat's source in one ordering, and after it in the other.
        for first in [false, true] {
            schema = s.schema
            if first { schema.services.insert(extra, at: 0) } else { schema.services.append(extra) }
            var measured = DeviceSnapshot(device: s.device, schema: schema,
                capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: s.device.model), health: s.health)
            for (key, value) in [("p:2:1", JSONValue.bool(true)), ("p:2:5", .number(65)), ("p:2:6", .number(59)), ("p:20:6", .number(59))] {
                measured.readings[key] = DeviceReading(value: value)
            }
            let entries = MatterDevicePlan.entries([measured])
            #expect(entries.map { $0.device.kind } == ["thermostat", "temperature"])
            #expect(entries.first?.bindings["temperature"]?.id == "p:2:6")
            #expect(entries.last?.bindings["temperature"]?.id == "p:20:6")
            #expect(entries.last?.device.did == "123:temperature")
            #expect(entries.allSatisfy { $0.device.reachable })
        }
        // An unavailable thermostat must not cause the same property to reappear as a fallback endpoint.
        s.readings["p:2:6"] = DeviceReading(value: .number(59))
        #expect(!MatterDevicePlan.entries([s]).contains { $0.device.kind == "temperature" })
    }

    @Test("Two different temperature PIIDs in the same service are not deduplicated by service or display name")
    func distinctSensorInSameService() throws {
        let original = try snapshot("iot.tow_w.jd015", model: "test.generic.same-service-sensors")
        var schema = original.schema
        let index = try #require(schema.services.firstIndex { $0.iid == 2 })
        var extra = try #require(schema.services[index].properties.first { $0.iid == 6 })
        extra.iid = 26
        schema.services[index].properties.append(extra)
        let measured = DeviceSnapshot(device: original.device, schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: original.device.model))
        let entries = MatterDevicePlan.entries([measured])
        #expect(entries.first?.bindings["temperature"]?.id == "p:2:6")
        #expect(entries.last?.bindings["temperature"]?.id == "p:2:26")
        #expect(entries.map { $0.device.kind } == ["thermostat", "temperature"])
    }

    @Test("Heating never combines one service instance's power with another instance's target or sensor", arguments: ["target-temperature", "temperature"])
    func separateHeatingInstances(moved: String) throws {
        let original = try snapshot("iot.tow_w.jd015", model: "test.multichannel.heater")
        var schema = original.schema
        let serviceIndex = schema.services.firstIndex { $0.iid == 2 }
        let index = try #require(serviceIndex)
        var other = schema.services[index]
        other.iid = 20
        other.properties = other.properties.filter { $0.name == moved }
        schema.services[index].properties.removeAll { $0.name == moved }
        schema.services.append(other)
        let s = DeviceSnapshot(device: original.device, schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: original.device.model))
        let entries = MatterDevicePlan.entries([s])
        #expect(entries.first?.device.kind == "power")
        #expect(entries.first?.bindings["on"]?.id == "p:2:1")
        #expect(!entries.contains { $0.device.kind == "thermostat" })
    }

    @Test("Unknown or Fahrenheit units cannot create an ambiguous thermostat or remove real appliance power", arguments: ["missing", "fahrenheit"])
    func temperatureUnits(unit: String) throws {
        let original = try snapshot("iot.tow_w.jd015", model: "test.unit.heater")
        var schema = original.schema
        for si in schema.services.indices {
            for pi in schema.services[si].properties.indices {
                if ["target-temperature", "temperature"].contains(schema.services[si].properties[pi].name) {
                    schema.services[si].properties[pi].unit = unit == "missing" ? nil : unit
                }
            }
        }
        let s = DeviceSnapshot(device: original.device, schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: original.device.model))
        let entries = MatterDevicePlan.entries([s])
        #expect(entries.first?.device.kind == "power")
        #expect(!entries.contains { $0.device.kind == "thermostat" })
        if unit == "fahrenheit" { #expect(!entries.contains { $0.device.kind == "temperature" }) }
    }

    @Test("Dehumidifier power and measurements are independent; unsupported humidity control is reported")
    func dehumidifier() throws {
        var s = try snapshot("xiaomi.derh.13l.v1", model: "test.generic.dehumidifier")
        s.readings["p:2:1"] = DeviceReading(value: .bool(false))
        s.readings["p:3:1"] = DeviceReading(value: .number(45))
        s.readings["p:3:2"] = DeviceReading(value: .number(22.1))
        let entries = MatterDevicePlan.entries([s])
        #expect(entries.map { $0.device.kind } == ["power", "temperature", "humidity"])
        #expect(entries.allSatisfy { $0.sourceID == "123" && $0.device.sourceID == "123" && $0.device.sourceName == "Fixture" })
        #expect(entries.map { $0.device.functionLabel } == [L10n.tr("电源", "Power"), L10n.tr("温度", "Temperature"), L10n.tr("湿度", "Humidity")])
        #expect(entries.allSatisfy { $0.device.reachable })
        #expect(entries.first?.bindings["on"]?.id == "p:2:1")
        #expect(entries.first { $0.device.kind == "temperature" }?.device.attributes["temperature"] == .number(2210))
        let humidity = try #require(s.capabilitiesByID["p:2:5"])
        #expect(MatterDevicePlan.unmappedControls(s, entries: entries).contains(humidity.displayTitle))
    }

    @Test("Independent heater and light services remain independent on every model, without fabricating temperature")
    func separateLightAndHeat() throws {
        var s = try snapshot("giot.heater.v13daf", model: "test.generic.fireplace")
        s.readings["p:2:1"] = DeviceReading(value: .bool(false))
        s.readings["p:3:1"] = DeviceReading(value: .bool(true))
        let entries = MatterDevicePlan.entries([s])
        #expect(entries.map { $0.device.kind } == ["power", "light"])
        #expect(entries.map { $0.device.did } == ["123", "123:light:3"])
        #expect(entries.map { $0.device.functionLabel } == [L10n.tr("加热电源", "Heating Power"), L10n.tr("照明", "Lighting")])
        #expect(entries.allSatisfy { $0.device.sourceID == s.id && $0.device.sourceName == s.device.name })
        #expect(entries.first?.bindings["on"]?.id == "p:2:1")
        #expect(entries.last?.bindings["on"]?.id == "p:3:1")
        #expect(entries.first?.device.on == false && entries.last?.device.on == true)
    }

    @Test("Mode, lock, fault and feed properties never substitute for a main power switch", arguments: ["xiaomi.pet_waterer.70m2", "xiaomi.feeder.pi2001"])
    func noInventedPower(model: String) throws {
        var s = try snapshot(model, model: model)
        for c in s.capabilities { s.readings[c.id] = DeviceReading(value: c.format == "bool" ? .bool(true) : .number(1)) }
        let entries = MatterDevicePlan.entries([s])
        #expect(!entries.isEmpty)
        #expect(entries.allSatisfy { ["waterShortage", "foodShortage"].contains($0.device.kind) && $0.device.on == nil })
        #expect(!entries.contains { $0.bindings["on"] != nil })
    }

    @Test("A covering keeps its Matter identity and uses the shared cache and device health")
    func genericCovering() throws {
        var s = try snapshot("dooya.motor.dc1545", model: "dooya.motor.dc1545")
        s.readings["p:2:2"] = DeviceReading(value: .number(2))
        s.readings["p:2:3"] = DeviceReading(value: .number(29))
        s.readings["p:2:4"] = DeviceReading(value: .number(34))
        let entry = try #require(MatterDevicePlan.entries([s]).first)
        #expect(entry.device.kind == "windowCovering" && entry.device.reachable)
        #expect(entry.device.did == s.id && entry.device.sourceID == s.id)
        #expect(entry.device.attributes["position"] == .number(29) && entry.device.attributes["targetPosition"] == .number(34))
        #expect(entry.device.attributes["movement"] == .number(1))
        #expect(entry.bindings["position"]?.id == "p:2:4")
        #expect(entry.bindings["open"]?.id == "p:2:1" && entry.bindings["stop"]?.id == "p:2:1")
        s.readings["p:2:3"] = DeviceReading(error: "timeout")
        let missing = try #require(MatterDevicePlan.entries([s]).first)
        #expect(missing.device.reachable && missing.device.attributes["position"] == nil)
        s.health.state = .offline
        #expect(MatterDevicePlan.entries([s]).first?.device.reachable == false)
        let data = try JSONEncoder().encode(entry.device)
        #expect(!String(decoding: data, as: UTF8.self).contains(s.device.token))
    }

    @MainActor @Test("Thermostat writes preserve exact Celsius steps and confirm through the existing controller")
    func thermostatWrite() async throws {
        var s = try snapshot("iot.tow_w.jd015", model: "test.generic.heater")
        s.schema.type += ":matter-test-\(UUID().uuidString)"
        s.device.specType = s.schema.type
        let folder = TestSpecs.cacheDirectory.appendingPathComponent("instances")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(s.schema.type.replacingOccurrences(of: ":", with: "_") + ".json")
        try JSONEncoder().encode(s.schema).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let network = FakeMiioNetwork()
        let fake = network.add(host: s.device.host, token: s.device.token, deviceID: 123,
            props: ["2.1": .bool(true), "2.2": .number(0), "2.3": .number(3), "2.4": .number(0), "2.5": .number(65), "2.6": .number(59)])
        fake.model = s.device.model
        let config = LocalHomeConfig(devices: [s.device])
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let controller = DeviceController(api: api, config: { config })
        defer { controller.shutdown() }
        await controller.refreshNow()
        try await MatterDevicePlan.execute(controller: controller, endpoint: "123", property: "targetTemperature", value: .number(6000))
        #expect(controller.snapshots["123"]?.value("p:2:5") == .number(60))
        #expect(controller.snapshots["123"]?.commandReceipt?.confirmedAt != nil)
        let count = fake.receivedWrites.count
        await #expect(throws: DeviceControlError.self) {
            try await MatterDevicePlan.execute(controller: controller, endpoint: "123", property: "targetTemperature", value: .number(6100))
        }
        #expect(fake.receivedWrites.count == count)
    }

    @MainActor @Test("Grouped logical routes retain separate heater and illumination property addresses")
    func groupedWriteRouting() async throws {
        var s = try snapshot("giot.heater.v13daf", model: "test.generic.grouped-heater")
        s.schema.type += ":group-test-\(UUID().uuidString)"
        s.device.specType = s.schema.type
        let folder = TestSpecs.cacheDirectory.appendingPathComponent("instances")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(s.schema.type.replacingOccurrences(of: ":", with: "_") + ".json")
        try JSONEncoder().encode(s.schema).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let network = FakeMiioNetwork()
        let fake = network.add(host: s.device.host, token: s.device.token, deviceID: 123,
            props: ["2.1": .bool(false), "2.2": .number(0), "2.3": .number(8), "3.1": .bool(true), "3.2": .number(4)])
        fake.model = s.device.model
        let config = LocalHomeConfig(devices: [s.device])
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let controller = DeviceController(api: api, config: { config })
        defer { controller.shutdown() }
        await controller.refreshNow()
        try await MatterDevicePlan.execute(controller: controller, endpoint: "123", property: "on", value: .bool(true))
        #expect(controller.snapshots["123"]?.value("p:3:1") == .bool(true))
        try await MatterDevicePlan.execute(controller: controller, endpoint: "123:light:3", property: "on", value: .bool(false))
        #expect(controller.snapshots["123"]?.value("p:2:1") == .bool(true))
        #expect(controller.snapshots["123"]?.value("p:3:1") == .bool(false))
        #expect(fake.receivedWrites.count == 2)
        let addresses = fake.receivedWrites.compactMap { row -> String? in
            guard case .object(let fields) = row, let siid = fields["siid"]?.intValue, let piid = fields["piid"]?.intValue else { return nil }
            return "\(siid).\(piid)"
        }
        #expect(addresses == ["2.1", "3.1"])
        let entries = MatterDevicePlan.entries(Array(controller.snapshots.values))
        #expect(entries.allSatisfy { $0.device.sourceID == "123" })
    }
}
