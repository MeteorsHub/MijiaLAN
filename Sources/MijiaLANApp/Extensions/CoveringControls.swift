import MijiaCore
import MijiaLAN
import SwiftUI

/// Position, open, stop and close for any motor that reports a 0–100 position.
struct CoveringControls: View {
    @ObservedObject var controller: DeviceController
    let snapshot: DeviceSnapshot
    private let position: DeviceCapability
    private let target: DeviceCapability
    private let motor: DeviceCapability
    @State private var error: String?

    /// Nil when the device is not such a motor.
    init?(controller: DeviceController, snapshot: DeviceSnapshot) {
        let service = "motor-controller"
        guard snapshot.schema.category == service,
              let position = snapshot.capability(service, "current-position"), position.readable,
              let target = snapshot.capability(service, "target-position"), target.writable, target.min == 0, target.max == 100,
              let motor = snapshot.capability(service, "motor-control"), motor.writable,
              ["open", "stop", "close"].allSatisfy({ Self.option($0, motor) != nil }) else { return nil }
        self.controller = controller; self.snapshot = snapshot
        self.position = position; self.target = target; self.motor = motor
    }

    private static func option(_ name: String, _ motor: DeviceCapability) -> Int? {
        motor.options.first { $0.description.lowercased() == name }?.value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ExtensionSlider(L10n.tr("位置", "Position"), unit: "%", controller: controller, snapshot: snapshot, capability: target, reading: position)
            HStack(spacing: 8) {
                button(L10n.tr("打开", "Open"), "open", "arrow.up")
                button(L10n.tr("停止", "Stop"), "stop", "stop.fill")
                button(L10n.tr("关闭", "Close"), "close", "arrow.down")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            CapabilityControls(controller: controller, snapshot: snapshot, excluding: [target.id, motor.id])
        }
    }

    private func button(_ title: String, _ name: String, _ symbol: String) -> some View {
        Button {
            guard let value = Self.option(name, motor) else { return }
            error = nil
            Task {
                do { try await controller.execute(did: snapshot.id, .set(motor.id, .number(Double(value)))) }
                catch { self.error = error.localizedDescription }
            }
        } label: { Label(title, systemImage: symbol).frame(maxWidth: .infinity) }
        .disabled(!snapshot.isOnline)
    }
}
