import MijiaCore
import MijiaLAN
import SwiftUI

/// Writes once, when the drag ends. With `power`, dragging also turns that part on, like upstream's light slider.
struct ExtensionSlider: View {
    let title: String
    let unit: String
    let snapshot: DeviceSnapshot
    let capability: DeviceCapability
    /// The reading to show when it differs from the property being written.
    let reading: DeviceCapability
    @StateObject private var writer: ContinuousValueWriter
    @State private var draft: Double?
    @Environment(\.panelPresented) private var panelPresented

    init(_ title: String, unit: String, controller: DeviceController, snapshot: DeviceSnapshot, capability: DeviceCapability,
         reading: DeviceCapability? = nil, power: DeviceCapability? = nil) {
        self.title = title; self.unit = unit; self.snapshot = snapshot; self.capability = capability
        self.reading = reading ?? capability
        let did = snapshot.id
        _writer = StateObject(wrappedValue: ContinuousValueWriter { value in
            var commands: [CapabilityCommand] = [.set(capability.id, .number(value))]
            if let power, controller.snapshots[did]?.value(power.id)?.boolValue != true {
                commands.insert(.set(power.id, .bool(true)), at: 0)
            }
            try await controller.execute(did: did, .batch(commands))
        })
    }

    private var range: ClosedRange<Double> { (capability.min ?? 0)...(capability.max ?? 100) }
    private var value: Double? { draft ?? writer.pendingValue ?? snapshot.value(reading.id)?.doubleValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value ?? range.lowerBound)) }, set: { draft = $0.rounded() }),
                       in: range) { editing in
                    guard !editing, let value = draft else { return }
                    writer.submit(value); draft = nil
                }
                .accessibilityLabel(title)
                Text(value.map { DevicePresentation.number($0) + unit } ?? "—").monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            if let error = writer.error { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.caption).controlSize(.small).disabled(!snapshot.isOnline)
        .onDisappear { writer.cancelPending() }
        .onChange(of: panelPresented) { if !panelPresented { writer.cancelPending(); draft = nil } }
    }
}
