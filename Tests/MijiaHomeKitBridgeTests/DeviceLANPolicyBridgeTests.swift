import Foundation
import HAPCore
import MijiaCore
import MijiaLAN
import Testing
@testable import MijiaHomeKitBridge

struct DeviceLANPolicyBridgeTests {
    @Test("The Dooya model uses the existing Window Covering service without exposing motor reverse")
    func standardCovering() throws {
        let model = "dooya.motor.dc1545"
        let schema = try #require(DeviceSchema.bundled(model: model))
        let snapshot = DeviceSnapshot(device: LocalDevice(did: "123", name: "Curtain", model: model,
            host: "192.0.2.1", token: "test-only"), schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: model),
            health: LANDeviceHealth(state: .online))
        var ids: [String: UInt64] = [:]
        let plan = CapabilityHomeKitMapper.plan(snapshot: snapshot, legacyDevice: nil, names: [:], identifiers: &ids)
        #expect(plan.services.contains { $0.type == .windowCovering })
        #expect(snapshot.capability("motor-controller", "motor-reverse") == nil)
    }
}
