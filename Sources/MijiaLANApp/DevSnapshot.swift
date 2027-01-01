import AppKit
import MijiaSupport
import SwiftUI
import MijiaLAN
import MijiaCore

/// Development aid: `MIJIALAN_SNAPSHOT=<file.png>` renders the panel after `MIJIALAN_SNAPSHOT_DELAY` seconds
/// (default 6), writes it as PNG and, unless `MIJIALAN_SNAPSHOT_EXIT=0`, quits. `MIJIALAN_SNAPSHOT_HIDE=<did>` first
/// keeps that device out of Apple Home through the panel's own path, and `MIJIALAN_UI_EXPAND=<did>,…` expands those
/// devices' rows in Manage Home Devices. `MIJIALAN_SNAPSHOT_WINDOW=<seconds>` also shows
/// the expanded panel in a real window for that long and prints its window number, for `screencapture -l`:
/// `ImageRenderer` draws no AppKit controls.
@MainActor
enum DevSnapshot {
    private static let diagnosticWriter = DiagnosticFileWriter()
    static func scheduleIfRequested(model: AppModel, updater: AppUpdater? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let path = environment["MIJIALAN_DIAGNOSTICS_OUTPUT"] {
            Task { @MainActor in
                try? await MonotonicClock.sleep(for: .seconds(12))
                if let data = try? await DiagnosticReport.collect(model: model) {
                    diagnosticWriter.submit(data, to: URL(fileURLWithPath: path))
                }
            }
        }
        guard let path = environment["MIJIALAN_SNAPSHOT"] else { return }
        let delay = Double(environment["MIJIALAN_SNAPSHOT_DELAY"] ?? "") ?? 6
        let exits = environment["MIJIALAN_SNAPSHOT_EXIT"] != "0"
        let route: ControlCenterRoute = environment["MIJIALAN_UI_PAGE"].map {
            switch $0 {
            case "setup-guide": .setupGuide
            case "feedback": .feedback
            case "settings": .settings
            case "settings-homekit": .settingsHomeKit
            case "settings-devices": .settingsDevices
            case "settings-import": .settingsImport
            case "settings-manual": .settingsManualAdd
            case "settings-extensions": .settingsExtensions
            default: .device($0)
            }
        } ?? .home
        let session = PanelSession(route: route)
        for did in (environment["MIJIALAN_UI_EXPAND"] ?? "").split(separator: ",") {
            session.expansion(deviceID: String(did), section: SettingsHomeKitManagement.expansionSection).wrappedValue = true
        }
        if let theme = environment["MIJIALAN_UI_THEME"] {
            UserDefaults.standard.set(theme, forKey: "control_center_appearance")
        }
        Task { @MainActor in
            try? await MonotonicClock.sleep(for: .seconds(delay))
            if let did = environment["MIJIALAN_SNAPSHOT_HIDE"], let device = model.config.devices.first(where: { $0.did == did }) {
                print("BEFORE exposed=\(model.bridge.exposedDeviceCount)")
                model.setInHomeKit(device, false)
                try? await MonotonicClock.sleep(for: .seconds(1))
            }
            let content = PanelView(model: model, updater: updater, scrolls: false, session: session)
            if let bitmap = render(content) {
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            // The menu-bar window takes the scrolling panel's fitting size; it must not collapse.
            let hosting = NSHostingView(rootView: PanelView(model: model, updater: updater).background(PanelWindowSizing()))
            // Start oversized, like the reported production failure; the shared
            // sizing bridge must shrink both this host and the real MenuBarExtra.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: PanelView.maxHeight), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try? await MonotonicClock.sleep(for: .milliseconds(300))
            hosting.layoutSubtreeIfNeeded()
            print("PANEL fitting=\(Int(hosting.fittingSize.width))x\(Int(hosting.fittingSize.height))")
            print("HOST content=\(Int(hosting.bounds.width))x\(Int(hosting.bounds.height))")
            print("SNAPSHOT \(path) bridge=\(model.bridge.status) exposed=\(model.bridge.exposedDeviceCount)")
            if let seconds = Double(environment["MIJIALAN_SNAPSHOT_WINDOW"] ?? "") {
                let visible = NSWindow(contentRect: NSRect(x: 80, y: 80, width: PanelView.width, height: PanelView.maxHeight),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
                let shown = NSHostingView(rootView: PanelView(model: model, updater: updater,
                    reduceMotionOverride: environment["MIJIALAN_UI_REDUCE_MOTION"].map { $0 == "1" }, session: session)
                    .environment(\.appearsActive, true)
                    .background(PanelWindowSizing()))
                visible.title = L10n.tr("MijiaLAN · 原生预览", "MijiaLAN · Native Preview")
                visible.isReleasedWhenClosed = false
                visible.contentView = shown
                visible.makeKeyAndOrderFront(nil)
                NSApp.activateForUserAction()
                try? await MonotonicClock.sleep(for: .milliseconds(300))
                print("WINDOW \(visible.windowNumber)")
                if let path = environment["MIJIALAN_NATIVE_SNAPSHOT"],
                   let bitmap = shown.bitmapImageRepForCachingDisplay(in: shown.bounds) {
                    shown.cacheDisplay(in: shown.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                fflush(stdout)
                try? await MonotonicClock.sleep(for: .seconds(seconds))
            }
            if exits { exit(0) }
        }
    }

    private static func render(_ content: PanelView) -> NSBitmapImageRep? {
        if #available(macOS 13, *) {
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            return renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
        }

        let host = NSHostingView(rootView: content)
        let bounds = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }
}
