import MijiaCore
import MijiaLAN
import SwiftUI

/// Both emitters share the normal controller and cache; each has its own power and brightness.
struct Ceiling20LightControls: View {
    @ObservedObject var controller: DeviceController
    let snapshot: DeviceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach([2, 200], id: \.self) { siid in
                if snapshot.capabilities.contains(where: { $0.siid == siid && $0.name == "on" }) { channel(siid) }
            }
        }
    }

    @ViewBuilder private func channel(_ siid: Int) -> some View {
        let capabilities = snapshot.capabilities.filter { $0.siid == siid }
        let power = capabilities.first { $0.name == "on" }
        let brightness = capabilities.first { $0.name == "brightness" && $0.control == .number }
        let color = capabilities.first { siid == 200 && $0.iid == 204 && $0.unit == "rgb" && $0.writable }
        let temperature = capabilities.first { siid == 2 && $0.name == "color-temperature" && $0.control == .number }
        // The page header already switches the main light.
        let own = Set([brightness?.id, temperature?.id, color?.id, snapshot.primaryPower?.id].compactMap { $0 })
        VStack(alignment: .leading, spacing: 10) {
            Text(siid == 2 ? L10n.tr("主灯", "Main Light") : L10n.tr("副灯", "Ambient Light")).font(.callout.weight(.semibold))
            if let brightness {
                ExtensionSlider(L10n.tr("亮度", "Brightness"), unit: "%", controller: controller, snapshot: snapshot,
                                capability: brightness, power: power)
            }
            if let temperature {
                ExtensionSlider(L10n.tr("色温", "Color Temperature"), unit: " K", controller: controller, snapshot: snapshot, capability: temperature)
            }
            CapabilityControls(controller: controller, snapshot: snapshot,
                               excluding: Set(snapshot.controls.filter { $0.siid != siid || own.contains($0.id) }.map(\.id)))
            if let color { AmbientColorPalette(controller: controller, snapshot: snapshot, capability: color) }
            if siid == 2 {
                Text(L10n.tr("日光和夜灯是主灯的两种模式；副灯独立控制。", "Day and moonlight are modes of the main light; the ambient light is independent."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
