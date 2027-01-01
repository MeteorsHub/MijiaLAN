import MijiaCore
import MijiaLAN
import Testing
@testable import MijiaLANApp

@MainActor
struct DeviceLANPolicyPresentationTests {
    @Test("A curtain shows its measured position instead of motor status or target, unless offline")
    func connectivityAndReadings() throws {
        let schema = try #require(DeviceSchema.bundled(model: "dooya.motor.dc1545"))
        var snapshot = DeviceSnapshot(device: LocalDevice(did: "test", name: "Curtain", model: "dooya.motor.dc1545",
            host: "192.0.2.1", token: "test-only"), schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: "dooya.motor.dc1545"),
            health: LANDeviceHealth(state: .online))
        snapshot.readings["p:2:2"] = DeviceReading(value: .number(1))
        snapshot.readings["p:2:4"] = DeviceReading(value: .number(85))
        #expect(snapshot.isOnline)
        let waiting = L10n.tr("等待读取位置", "Waiting for Position")
        #expect(DevicePresentation.summary(snapshot) == waiting)
        snapshot.readings["p:2:3"] = DeviceReading(value: .number(255))
        #expect(DevicePresentation.summary(snapshot) == waiting)
        for position in [0, 42, 100] {
            snapshot.readings["p:2:3"] = DeviceReading(value: .number(Double(position)))
            #expect(DevicePresentation.summary(snapshot) == "\(position)%")
        }
        snapshot.readings["p:2:2"] = DeviceReading(value: .number(0))
        #expect(DevicePresentation.summary(snapshot) == "100%")
        snapshot.health.state = .offline
        #expect(!snapshot.isOnline)
        #expect(DevicePresentation.summary(snapshot) == ConnectionIssue(health: snapshot.health).title)
    }
}
