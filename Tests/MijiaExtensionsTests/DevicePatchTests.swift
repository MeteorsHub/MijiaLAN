import Foundation
import MijiaCore
import MijiaSupport
import Testing
@testable import MijiaExtensions
@testable import MijiaLAN

/// Fails when an upstream update drops or bypasses one of the hooks in `Sources/MijiaLAN`.
struct DevicePatchTests {
    private static let curtain = "dooya.motor.dc1545", ceiling = "yeelink.light.ceiling20"
    private static let token = String(repeating: "0", count: 32)

    private func fixture(_ name: String) throws -> DeviceSchema {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(DeviceSchema.self, from: Data(contentsOf: url))
    }

    @Test("A curtain specification that declares 2.5 loses it, while every other control survives")
    func curtainSchema() throws {
        var raw = try #require(DeviceSchema.bundled(model: Self.curtain))
        let index = try #require(raw.services.firstIndex { $0.iid == 2 })
        if !raw.services[index].properties.contains(where: { $0.iid == 5 }) {
            var extra = raw.services[index].properties[0]; extra.iid = 5
            raw.services[index].properties.append(extra)
        }
        let before = DeviceCapabilityCatalog.capabilities(schema: raw, model: Self.curtain)
        #expect(before.contains { $0.id == "p:2:5" })
        let patched = try #require(DevicePatches.schema(raw, model: Self.curtain))
        let after = DeviceCapabilityCatalog.capabilities(schema: patched, model: Self.curtain)
        #expect(after.map(\.id) == before.map(\.id).filter { $0 != "p:2:5" })
        #expect(DevicePatches.schema(raw, model: "other.motor.model") == raw)
        #expect(DeviceSchema.load(model: Self.curtain, specType: nil).map { schema in
            !DeviceCapabilityCatalog.capabilities(schema: schema, model: Self.curtain).contains { $0.id == "p:2:5" }
        } == true)
    }

    @Test("Even explicit requests for 2.5 never reach the network, by any LAN entry point")
    @MainActor func curtainWire() async throws {
        let network = PatchNetwork(model: Self.curtain)
        let config = LocalHomeConfig(devices: [LocalDevice(did: "123", name: "Curtain", model: Self.curtain, host: "192.0.2.1", token: Self.token)])
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let blocked = MiotPropKey(did: "123", siid: 2, piid: 5), position = MiotPropKey(did: "123", siid: 2, piid: 3)
        _ = try await api.getProps([blocked, position])
        _ = try await api.getProps([blocked])
        let schema = try #require(DeviceSchema.bundled(model: Self.curtain))
        var capability = try #require(DeviceCapabilityCatalog.capabilities(schema: schema, model: Self.curtain).first { $0.iid == 3 && $0.kind == .property })
        let allowed = capability
        capability.iid = 5; capability.id = "p:2:5"
        _ = await api.readCapabilities(did: "123", capabilities: [capability, allowed])
        await #expect(throws: DeviceControlError.self) {
            try await api.setProps([MiotPropWrite(did: "123", siid: 2, piid: 5, value: .bool(true))])
        }
        let controller = DeviceController(api: api, config: { config })
        await controller.refreshNow()
        let snapshot = try #require(controller.snapshots["123"])
        #expect(snapshot.isOnline && snapshot.value("p:2:3") == .number(1))
        #expect(MatterDevicePlan.devices([snapshot]).first?.attributes["position"] == .number(1))
        let addresses = await network.addresses
        #expect(addresses.contains("2.3"))
        #expect(!addresses.contains("2.5"))
        controller.shutdown(); await api.shutdown()
    }

    @Test("Ceiling20 publishes its ambient emitter and reads the active mode's brightness")
    func ceiling() throws {
        let original = try fixture(Self.ceiling)
        let schema = try #require(DevicePatches.schema(original, model: Self.ceiling))
        #expect(schema.services.first { $0.iid == 200 }?.properties.map(\.iid) == [201, 202, 204])
        #expect(DevicePatches.schema(schema, model: Self.ceiling) == schema)
        let profile = try #require(LegacyMiioProfile.forModel(Self.ceiling)), patch = try #require(profile.patch)
        for (siid, piid) in [(2, 1), (2, 2), (2, 3), (2, 4), (200, 201), (200, 202), (200, 204)] {
            #expect(profile.property(siid: siid, piid: piid)?.isWritable == true)
        }
        #expect(profile.property(siid: 200, piid: 203) == nil)
        for (mode, expected) in [(JSONValue.string("0"), JSONValue.string("71")), (.number(1), .string("5"))] {
            var raw: [String: JSONValue] = ["bright": .string("71"), "nl_br": .string("5"), "active_mode": mode]
            patch.normalize(&raw)
            #expect(raw["bright"] == expected)
        }
        var unknown: [String: JSONValue] = ["bright": .string("71"), "nl_br": .string("5")]
        patch.normalize(&unknown)
        #expect(unknown["bright"] == nil)
        #expect(LegacyMiioProfile.forModel("yeelink.light.lamp4")?.patch == nil)
    }

    @Test("Ceiling20 requests its mode with brightness, and switches mode with the night-light command")
    func ceilingWire() async throws {
        let network = PatchNetwork(model: Self.ceiling)
        let config = LocalHomeConfig(devices: [LocalDevice(did: "123", name: "Ceiling", model: Self.ceiling, host: "192.0.2.1", token: Self.token)])
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let brightness = MiotPropKey(did: "123", siid: 2, piid: 2)
        #expect(try await api.getProps([brightness]) == [brightness: .number(5)])
        try await api.setProps([MiotPropWrite(did: "123", siid: 2, piid: 4, value: .number(2))])
        try await api.setProps([MiotPropWrite(did: "123", siid: 200, piid: 204, value: .number(255))])
        let calls = await network.legacyCalls
        #expect(calls.contains(#"get_prop["bright","nl_br","active_mode"]"#))
        #expect(calls.contains(#"set_ps["nightlight","on"]"#))
        #expect(calls.contains("bg_set_rgb[255]"))
        await api.shutdown()
    }
}

private actor PatchNetwork: MiioTransport {
    let model: String
    private(set) var addresses: Set<String> = []
    private(set) var legacyCalls: [String] = []
    init(model: String) { self.model = model }

    func exchange(_ packet: Data, host: String, port: UInt16, timeout: TimeSpan) async throws -> Data {
        if packet == MiioPacket.hello {
            return Data([0x21, 0x31, 0, 32, 0, 0, 0, 0, 0, 0, 0, 123, 0, 0, 0x13, 0x88] + [UInt8](repeating: 255, count: 16))
        }
        let token = Data(repeating: 0, count: 16)
        let (_, payload) = try MiioPacket.decode(packet, token: token)
        guard case .object(let request) = try JSONDecoder().decode(JSONValue.self, from: payload.prefix { $0 != 0 }) else { throw MiioError.malformedPacket }
        let method = request["method"]?.stringValue ?? "", params = request["params"]?.arrayValue ?? []
        let result: JSONValue
        switch method {
        case "miIO.info": result = .object(["model": .string(model)])
        case "get_properties", "set_properties":
            result = .array(params.map { row in
                guard case .object(var fields) = row else { return .null }
                addresses.insert("\(fields["siid"]?.integer ?? 0).\(fields["piid"]?.integer ?? 0)")
                fields["code"] = .number(0); fields["value"] = .number(1)
                return .object(fields)
            })
        default:
            legacyCalls.append(method + JSONValue.array(params).compactJSONString)
            let values: [String: JSONValue] = ["bright": .string("71"), "nl_br": .string("5"), "active_mode": .string("1")]
            result = method == "get_prop" ? .array(params.map { values[$0.stringValue ?? ""] ?? .string("") }) : .array([.string("ok")])
        }
        let reply = JSONValue.object(["id": request["id"] ?? .number(0), "result": result])
        return try MiioPacket.encode(Data(reply.compactJSONString.utf8) + [0], token: token, deviceID: 123, stamp: 5000)
    }
    func broadcast(_ packet: Data, port: UInt16, duration: TimeSpan, rounds: Int) async throws -> [MiioDatagram] { [] }
}
