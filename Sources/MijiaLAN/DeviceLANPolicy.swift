public enum DeviceLANPolicy {
    /// Product capabilities exclude the getter implicated by repeated-read field trials.
    /// Explicit CLI attribute probes use their own whitelist and never this product catalog.
    public static func allowsCapability(model: String, kind: DeviceCapability.Kind, siid: Int, iid: Int, inputs: [Int] = [], outputs: [Int] = []) -> Bool {
        guard model == CurtainValidationSession.model, siid == 2 else { return true }
        return kind == .property ? iid != 5 : !inputs.contains(5) && !outputs.contains(5)
    }
}
