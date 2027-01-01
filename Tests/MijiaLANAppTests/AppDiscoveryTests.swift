import Foundation
import MijiaLAN
import Testing
@testable import MijiaLANApp

@MainActor
struct AppDiscoveryTests {
    @Test("Startup and periodic discovery update known addresses with a managed curtain configured")
    func mixedDeviceDiscovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = directory.appendingPathComponent("config.json")
        let token = "00112233445566778899aabbccddeeff"
        let config = LocalHomeConfig(devices: [
            LocalDevice(did: "4", name: "Curtain", model: CurtainValidationSession.model, host: "192.0.2.4",
                        token: token, specType: CurtainValidationSession.specification),
            LocalDevice(did: "7", name: "Lamp", model: "yeelink.light.lamp4", host: "192.0.2.7", token: token),
        ])
        try JSONEncoder().encode(config).write(to: seed)
        let transport = DiscoveryTestTransport()
        let model = AppModel(environment: ["MIJIALAN_EPHEMERAL": "1", "MIJIALAN_SEED_CONFIG": seed.path, "MIJIALAN_SNAPSHOT": ""],
                             transport: transport, rediscoveryInterval: .milliseconds(20))
        defer {
            model.devices.shutdown()
            model.matter.shutdown()
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while model.config.devices.first(where: { $0.did == "7" })?.host != "192.0.2.43", clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.config.devices.first(where: { $0.did == "7" })?.host == "192.0.2.43")
        #expect(model.lastRediscoveryAt != nil)
        #expect(await transport.rounds >= 2)
    }
}

private actor DiscoveryTestTransport: MiioTransport {
    private(set) var rounds = 0

    func exchange(_ packet: Data, host: String, port: UInt16, timeout: Duration) async throws -> Data {
        throw MiioError.hostUnreachable
    }

    func broadcast(_ packet: Data, port: UInt16, duration: Duration, rounds: Int) async throws -> [MiioDatagram] {
        guard packet == MiioPacket.hello else { throw MiioError.badResponse("Expected the discovery hello") }
        self.rounds += 1
        var reply = packet
        reply.replaceSubrange(8..<12, with: [0, 0, 0, 7])
        return [MiioDatagram(host: self.rounds == 1 ? "192.0.2.42" : "192.0.2.43", data: reply)]
    }
}
