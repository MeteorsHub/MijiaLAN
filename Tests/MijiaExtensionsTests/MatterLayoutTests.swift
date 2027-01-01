import Foundation
import MijiaCore
import Testing
@testable import MijiaExtensions
@testable import MijiaLAN

/// One line per Matter endpoint: what controllers use to recognise a device and its functions.
enum MatterLayout {
    static func lines(model: String, schema: DeviceSchema) -> [String] {
        let device = LocalDevice(did: "DID", name: "NAME", model: model, host: "test", token: "", specType: schema.type)
        let snapshot = DeviceSnapshot(device: device, schema: schema,
            capabilities: DeviceCapabilityCatalog.capabilities(schema: schema, model: model), health: LANDeviceHealth(state: .online))
        return L10n.$overrideLanguage.withValue(.zhHans) {
            MatterDevicePlan.entries([snapshot]).map { entry in
                let d = entry.device
                let bindings = entry.bindings.map { "\($0.key)=\($0.value.id)" }.sorted().joined(separator: ",")
                return [model, d.did, d.kind, d.sourceID ?? "-", d.sourceName ?? "-", d.functionLabel ?? "-", bindings].joined(separator: " | ")
            }
        }
    }
}

struct MatterLayoutTests {
    /// Controllers key rooms, scenes and automations to these identities. If an upstream update changes a line,
    /// fix the mapping; edit the recorded layout only for an intended change.
    @Test("Device identities, types and bindings match the recorded layout")
    func recorded() throws {
        var lines: [String] = []
        for model in DeviceSchema.bundledModels.sorted() + ["dooya.motor.dc1545"] {
            lines += MatterLayout.lines(model: model, schema: try #require(DeviceSchema.load(model: model, specType: nil)))
        }
        for model in ["giot.heater.v13daf", "iot.tow_w.jd015", "xiaomi.derh.13l", "xiaomi.feeder.pi2001", "xiaomi.pet_waterer.70m2", "yeelink.light.ceiling20"] {
            let url = try #require(Bundle.module.url(forResource: model, withExtension: "json"))
            let raw = try JSONDecoder().decode(DeviceSchema.self, from: Data(contentsOf: url))
            lines += MatterLayout.lines(model: model, schema: try #require(DevicePatches.schema(raw, model: model)))
        }
        if let path = ProcessInfo.processInfo.environment["MATTER_LAYOUT_OUTPUT"] {
            try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        let url = try #require(Bundle.module.url(forResource: "matter-layout", withExtension: "txt"))
        let recorded = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        for model in DeviceSchema.bundledModels where !recorded.contains(where: { $0.hasPrefix(model + " | ") }) {
            // A model upstream added later has no recorded identity yet.
            lines.removeAll { $0.hasPrefix(model + " | ") }
        }
        #expect(lines == recorded)
    }
}
