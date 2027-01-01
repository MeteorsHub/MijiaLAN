import Foundation
import MijiaCore

/// Every model-specific deviation from upstream. Compiled into the LAN layer, not registered at runtime, so a
/// missing registration can never let an excluded property reach a device.
public enum DevicePatches {
    static let blockedProperties: [String: Set<String>] = ["dooya.motor.dc1545": ["p:2:5"]]

    public static func allows(model: String, siid: Int, piid: Int) -> Bool {
        blockedProperties[model]?.contains(DeviceCapability.propertyID(siid, piid)) != true
    }

    /// Called once by `DeviceSchema.load`: controls, polling and every bridge derive from its result.
    static func schema(_ schema: DeviceSchema?, model: String) -> DeviceSchema? {
        guard var result = schema else { return nil }
        if blockedProperties[model] != nil {
            for index in result.services.indices {
                let siid = result.services[index].iid
                result.services[index].properties.removeAll { !allows(model: model, siid: siid, piid: $0.iid) }
                result.services[index].actions.removeAll { action in
                    (action.inputs + action.outputs).contains { !allows(model: model, siid: siid, piid: $0) }
                }
            }
        }
        if model == ceiling20, !result.services.contains(where: { $0.iid == 200 }),
           let ambient = try? JSONDecoder().decode(DeviceSchema.Service.self, from: Data(ambientLight.utf8)) {
            result.services.append(ambient)
        }
        return result
    }

    /// Listed in `LegacyMiioProfile.profiles`, so it replaces the imported table, which skips brightness and mode.
    static let ceiling20Profile = LegacyMiioProfile(
        properties: [
            .init(2, 1, "power", .onOff, setter: "set_power"),
            .init(2, 2, "bright", .number, setter: "set_bright"),
            .init(2, 3, "ct", .number, setter: "set_ct_abx", suffix: [.string("smooth"), .number(500)]),
            .init(2, 4, "active_mode", .values(["0": 1, "1": 2]), setter: "set_ps"),
            .init(200, 201, "bg_power", .onOff, setter: "bg_set_power"),
            .init(200, 202, "bg_bright", .number, setter: "bg_set_bright"),
            .init(200, 204, "bg_rgb", .number, setter: "bg_set_rgb"),
        ],
        source: .hassXiaomiMiot(base: "yeelink.light.ceiling10"),
        patch: LegacyPatch(
            names: { names in names.contains("bright") ? names + ["nl_br", "active_mode"].filter { !names.contains($0) } : names },
            normalize: { raw in
                guard raw["bright"] != nil else { return }
                // Day and moonlight are two modes of the main emitter.
                switch raw["active_mode"]?.doubleValue {
                case 0: break
                case 1: raw["bright"] = raw["nl_br"]
                default: raw["bright"] = nil
                }
            },
            call: { write in
                guard write.siid == 2, write.piid == 4, let mode = write.value.doubleValue, mode == 1 || mode == 2 else { return nil }
                return ("set_ps", [.string("nightlight"), .string(mode == 2 ? "on" : "off")])
            }))

    private static let ceiling20 = "yeelink.light.ceiling20"
    private static let ambientLight = #"""
    {"iid":200,"type":"urn:miot-spec-v2:service:ambient-light","description":"Ambient Light","properties":[
      {"iid":201,"type":"urn:miot-spec-v2:property:on","format":"bool","access":["read","write"]},
      {"iid":202,"type":"urn:miot-spec-v2:property:brightness","format":"uint8","access":["read","write"],"unit":"percentage","value-range":[1,100,1]},
      {"iid":204,"type":"urn:miot-spec-v2:property:color","format":"uint32","access":["read","write"],"unit":"rgb","value-range":[1,16777215,1]}
    ]}
    """#
}

/// The three places where one model's legacy dialect needs more than upstream's tables.
public struct LegacyPatch: Sendable {
    var names: @Sendable ([String]) -> [String]
    var normalize: @Sendable (inout [String: JSONValue]) -> Void
    var call: @Sendable (MiotPropWrite) -> (method: String, params: [JSONValue])?
}
