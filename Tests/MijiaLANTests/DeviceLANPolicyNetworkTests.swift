import Foundation
import MijiaCore
import Testing
@testable import MijiaLAN

struct DeviceLANPolicyNetworkTests {
    private let token = "00112233445566778899aabbccddeeff"
    private let model = "dooya.motor.dc1545"

    private func fixture() -> (FakeMiioNetwork, FakeMiioNetwork.Device, LocalDevice) {
        let network = FakeMiioNetwork()
        let device = LocalDevice(did: "123", name: "Curtain", model: model, host: "test", token: token)
        let fake = network.add(host: device.host, token: token, deviceID: 123, props: [
            "2.2": .number(1), "2.3": .number(27), "2.4": .number(29),
            "2.5": .bool(false), "2.9": .number(0), "2.10": .bool(false),
        ])
        fake.model = model
        return (network, fake, device)
    }

    @Test("The common client learns the model from info and rejects 2.5 on both read and write")
    func clientBoundary() async throws {
        let (network, fake, device) = fixture()
        let client = MiioClient(host: device.host, token: try #require(MiioToken.parse(token)), transport: network)
        #expect(try await client.info().model == model)
        #expect(client.policy == .legacy)
        let before = network.exchangeCount
        await #expect(throws: DeviceControlError.self) { try await client.readProperties(did: "123", [(2, 5)]) }
        await #expect(throws: DeviceControlError.self) { try await client.setProperties([MiotPropWrite(did: "123", siid: 2, piid: 5, value: .bool(true))]) }
        #expect(network.exchangeCount == before)
        let position = MiotPropKey(did: "123", siid: 2, piid: 3)
        #expect(try await client.getProperties(did: "123", [(2, 3)])[position] == .number(27))
        #expect(fake.receivedMethods == ["miIO.info", "get_properties"])
    }

    @Test("The LAN API uses the ordinary health threshold and excludes 2.5 before sending a mixed read or write")
    func healthAndFiltering() async throws {
        let (network, fake, device) = fixture()
        let config = LocalHomeConfig(devices: [device])
        let api = LANMiotAPI(config: { config }, transport: network)
        #expect(try await api.deviceList().first?.isOnline == true)
        let position = MiotPropKey(did: device.did, siid: 2, piid: 3)
        let reverse = MiotPropKey(did: device.did, siid: 2, piid: 5)
        #expect(try await api.getProps([position, reverse]) == [position: .number(27)])
        let count = network.exchangeCount
        await #expect(throws: DeviceControlError.self) {
            try await api.setProps([MiotPropWrite(did: device.did, siid: 2, piid: 4, value: .number(72)),
                                    MiotPropWrite(did: device.did, siid: 2, piid: 5, value: .bool(true))])
        }
        #expect(network.exchangeCount == count)
        fake.offline = true
        _ = try await api.getProps([position])
        #expect(await api.currentHealth()[device.did]?.state == .online)
        _ = try await api.getProps([position])
        #expect(await api.currentHealth()[device.did]?.state == .offline)
        fake.offline = false
        await api.retryDevice(did: device.did)
        #expect(await api.currentHealth()[device.did]?.state == .online)
        await api.shutdown()
    }

    @MainActor @Test("The bundled schema lets the common controller and shared Matter plan read and control a curtain")
    func controllerAndMatter() async throws {
        let (network, fake, device) = fixture()
        let config = LocalHomeConfig(devices: [device])
        let api = LANMiotAPI(config: { config }, transport: network)
        let controller = DeviceController(api: api, config: { config })
        defer { controller.shutdown() }
        await controller.refreshNow()
        let snapshot = try #require(controller.snapshots[device.did])
        #expect(snapshot.isOnline && snapshot.value("p:2:3") == .number(27))
        let entry = try #require(MatterDevicePlan.entries([snapshot]).first)
        #expect(entry.device.did == device.did && entry.device.kind == "windowCovering" && entry.device.reachable)
        try await MatterDevicePlan.execute(controller: controller, endpoint: device.did, property: "position", value: .number(64))
        for property in ["open", "close", "stop"] {
            try await MatterDevicePlan.execute(controller: controller, endpoint: device.did, property: property, value: .bool(true))
        }
        #expect(fake.receivedWrites.map { $0["piid"]?.integer } == [4, 1, 1, 1])
        #expect(fake.receivedWrites.map { $0["value"]?.integer } == [64, 2, 0, 1])
        let addresses = try fake.receivedPayloads.flatMap { payload in
            let request = try JSONDecoder().decode(JSONValue.self, from: payload.prefix { $0 != 0 })
            return request["params"]?.arrayValue ?? []
        }
        #expect(!addresses.contains { $0["siid"]?.integer == 2 && $0["piid"]?.integer == 5 })
    }
}
