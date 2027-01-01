import Foundation
import MijiaCore
import MijiaLAN
import Testing
@testable import mijia_lan

struct MatterRPCTests {
    private func snapshot(_ model: String) throws -> DeviceSnapshot {
        let schema = try #require(DeviceSchema.bundled(model: model))
        let device = LocalDevice(did: "123", name: "Matter test", model: model,
                                 host: "192.0.2.1", token: "private-token")
        return DeviceSnapshot(device: device, schema: schema,
                              capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: model))
    }

    @Test("Reviewed device families expose standard or genuine power-only primary endpoints", arguments: DeviceSchema.bundledModels)
    func supportedModels(_ model: String) throws {
        let s = try snapshot(model)
        let expected = ["light", "outlet", "fan", "air-purifier", "air-conditioner", "motor-controller"].contains(s.schema.category)
        #expect(MatterRPC.devices([s]).contains { $0.did == "123" } == expected)
        #expect(MatterRPC.devices([s]).allSatisfy { !$0.did.isEmpty })
    }

    @Test("The AC companion exports its genuine power only, without claiming climate modes or setpoints")
    func powerOnlyClimate() throws {
        let s = try snapshot("lumi.acpartner.mcn02")
        let candidate = MatterDevicePlan.entries([s]).first { $0.device.did == s.id }
        let entry = try #require(candidate)
        #expect(entry.device.kind == "power")
        #expect(Set(entry.bindings.keys) == ["on"])
        #expect(entry.bindings["on"]?.id == "p:2:1")
        #expect(!entry.device.reachable)
        #expect(MatterDevicePlan.unmappedControls(s, entries: [entry]).contains { !$0.isEmpty })
    }

    @Test("RPC projection contains no LAN credentials; missing readings are unreachable")
    func privateProjection() throws {
        let s = try snapshot("yeelink.light.lamp4")
        let devices = MatterRPC.devices([s])
        let d = try #require(devices.first)
        #expect(!d.reachable)
        #expect(d.on == nil)
        let data = try JSONEncoder().encode(MatterRPC.Reply(id: 7, devices: devices))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encoded = try #require((json["devices"] as? [[String: Any]])?.first)
        #expect(Set(encoded.keys) == ["did", "name", "sourceID", "sourceName", "functionLabel", "kind", "reachable", "attributes"])
        #expect(encoded["functionLabel"] as? String == L10n.tr("照明", "Lighting"))
        #expect(encoded["sourceID"] as? String == s.id)
        #expect(encoded["sourceName"] as? String == s.device.name)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-token"))
        #expect(!String(decoding: data, as: UTF8.self).contains("192.0.2.1"))
    }
}

@MainActor struct MatterPollingScopeTests {
    @Test("Standalone Matter polling excludes unexported devices before any probing starts")
    func boundedScope() {
        let config = LocalHomeConfig(devices: [
            LocalDevice(did: "1", name: "Light", model: "yeelink.light.lamp4", host: "192.0.2.1", token: "test-only"),
            LocalDevice(did: "2", name: "Curtain", model: CurtainValidationSession.model, host: "192.0.2.2", token: "test-only", specType: CurtainValidationSession.specification),
            LocalDevice(did: "3", name: "Unknown", model: "unknown.test", host: "192.0.2.3", token: "test-only")])
        let bounded = MatterRPC.pollingConfiguration(config)
        #expect(bounded.devices.map(\.did) == ["1", "2"])
        #expect(bounded.devices[0] == config.devices[0])
        #expect(config.devices.count == 3)
    }
}
