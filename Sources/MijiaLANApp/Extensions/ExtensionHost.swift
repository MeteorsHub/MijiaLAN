import AppKit
import MijiaCore
import MijiaLAN
import SwiftUI

/// What an extension may use. Devices, readings and commands all go through the app's one controller.
@MainActor
struct ExtensionContext {
    let controller: DeviceController
    let defaults: UserDefaults
    /// Previews and tests: nothing may reach the real storage.
    let ephemeral: Bool
    /// The imported device list, including devices whose specification is not loaded yet.
    let devices: @MainActor () -> [LocalDevice]
}

/// One self-contained feature. Adding a feature means adding a type here and listing it in `ExtensionHost`.
@MainActor
protocol AppExtension: AnyObject {
    var id: String { get }
    func start()
    func shutdown()
    /// The feature's sections on the Extensions settings page.
    func settings() -> AnyView
}

/// The only extension type upstream code knows.
@MainActor
final class ExtensionHost {
    let extensions: [any AppExtension]
    private var termination: (any NSObjectProtocol)?

    init(controller: DeviceController, defaults: UserDefaults, ephemeral: Bool, devices: @escaping @MainActor () -> [LocalDevice]) {
        let context = ExtensionContext(controller: controller, defaults: defaults, ephemeral: ephemeral, devices: devices)
        extensions = [MatterExtension(context)]
        for feature in extensions { feature.start() }
        termination = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    func shutdown() {
        if let termination { NotificationCenter.default.removeObserver(termination) }
        termination = nil
        for feature in extensions { feature.shutdown() }
    }

    /// Replaces upstream's controls for a model that needs its own; nil leaves upstream's.
    static func deviceControls(_ snapshot: DeviceSnapshot, controller: DeviceController) -> AnyView? {
        if snapshot.device.model == "yeelink.light.ceiling20" {
            return AnyView(Ceiling20LightControls(controller: controller, snapshot: snapshot).id(snapshot.id))
        }
        return CoveringControls(controller: controller, snapshot: snapshot).map { AnyView($0.id(snapshot.id)) }
    }

    /// Replaces the device card's status line; nil leaves upstream's. The device is online.
    nonisolated static func deviceSummary(_ s: DeviceSnapshot) -> String? {
        guard let position = s.capability(s.schema.category, "current-position"), position.readable,
              position.min == 0, position.max == 100 else { return nil }
        guard let reading = s.value(position.id), case .number(let value) = try? position.validatedReading(reading) else {
            return L10n.tr("等待读取位置", "Waiting for Position")
        }
        return "\(DevicePresentation.number(value))%"
    }
}
