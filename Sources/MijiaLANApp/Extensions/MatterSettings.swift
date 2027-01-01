import AppKit
import MijiaCore
import MijiaExtensions
import MijiaLAN
import SwiftUI

/// Publishes the app's cached device state over Matter. The protocol runs in a supervised Node child.
@MainActor
final class MatterExtension: AppExtension {
    let id = "matter"
    let bridge: MatterBridgeController
    private let context: ExtensionContext

    init(_ context: ExtensionContext) {
        self.context = context
        bridge = MatterBridgeController(defaults: context.defaults, ephemeral: context.ephemeral,
                                        journal: MatterJournal(file: context.ephemeral ? nil : MatterJournal.standardFile))
    }

    func start() { bridge.attach(context.controller) }
    func shutdown() { bridge.shutdown() }
    func settings() -> AnyView { AnyView(MatterSettings(bridge: bridge, controller: context.controller, devices: context.devices())) }
}

private struct MatterSettings: View {
    @Bindable var bridge: MatterBridgeController
    @ObservedObject var controller: DeviceController
    let devices: [LocalDevice]

    var body: some View {
        let plansByDevice = Dictionary(grouping: bridge.supported, by: \.sourceID)
        VStack(alignment: .leading, spacing: 16) {
            ExtensionSection(L10n.tr("Matter 桥接", "Matter Bridge")) {
                SettingsGroup {
                    ExtensionToggleRow(title: L10n.tr("启用 Matter 桥接", "Enable Matter Bridge"), symbol: "point.3.connected.trianglepath.dotted", isOn: $bridge.isEnabled, subtitle: bridge.status)
                    ExtensionToggleRow(title: L10n.tr("保持 Mac 唤醒", "Keep Mac Awake"), symbol: "moon", isOn: $bridge.keepsMacAwake)
                    if bridge.isEnabled { Button(L10n.tr("重新连接", "Reconnect")) { bridge.restart() }.padding(10) }
                }.disabled(bridge.isResetting)
            }
            MatterPairingResetSection(bridge: bridge)
            if bridge.isRunning {
                ExtensionSection(L10n.tr("添加到 Aqara 或其他 Matter 平台", "Add to Aqara or Another Matter Platform")) {
                    SettingsGroup {
                        VStack(spacing: 10) {
                            if !bridge.isPaired, let uri = bridge.setupURI, let image = QRCode.image(for: uri) {
                                Image(nsImage: image).interpolation(.none).resizable().frame(width: 132, height: 132)
                                    .padding(6).background(.white, in: .rect(cornerRadius: 8))
                            }
                            if !bridge.isPaired, let code = bridge.setupCode {
                                Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                            }
                            Text(bridge.isPaired ? L10n.tr("已配对。添加到另一个平台时，请在已配对平台中开启 Matter 共享并获取新的配对码。", "Paired. To add another platform, use Matter sharing in the paired platform to obtain a new code.") : L10n.tr("在 Aqara Home 中添加 Matter 设备，选择 M200 并扫描二维码。也可以使用 Apple「家庭」等 Matter 控制器。", "Add a Matter device in Aqara Home, select M200 and scan this code. Other Matter controllers such as Apple Home are also supported."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity).padding(14)
                    }
                }
            }
            ExtensionSection(L10n.tr("选择 Matter 设备", "Choose Matter Devices")) {
                if devices.isEmpty {
                    SettingsGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("暂无设备", "No Devices Yet")).font(.callout.weight(.medium))
                            Text(L10n.tr("请先返回设置导入米家设备，再选择要通过 Matter 桥接的设备。", "Return to Settings to import Mijia devices, then choose which devices to bridge through Matter."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                } else {
                    if plansByDevice.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("暂未发现可桥接的 Matter 设备", "No Matter Devices Available Yet"))
                                .font(.callout.weight(.medium))
                            Text(L10n.tr("设备清单中已有设备，请查看下方的支持情况。规格未加载时可到设备页面检查连接；未适配的能力需等待后续支持。", "Your device list is populated. Check each device below: if its specification is unavailable, check its connection on the device page; unmapped capabilities need a future update."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SettingsGroup {
                        ForEach(Array(devices.enumerated()), id: \.element.did) { index, device in
                            if index > 0 { Divider().padding(.horizontal, 12) }
                            MatterDeviceRow(bridge: bridge, snapshot: controller.snapshots[device.did], devices: devices, device: device,
                                plans: plansByDevice[device.did] ?? [])
                                .disabled(bridge.isResetting)
                        }
                    }
                }
                Text(L10n.tr("设备选择独立于 HomeKit。同一实体的功能组成一个桥接设备；平台呈现以实际导入为准。移除设备会影响目标平台中的场景和自动化。当前支持开关、调光、色温、风扇、空气净化器、受支持的卷帘、加热温控及多种传感器，含已适配型号的只读缺水、缺粮状态；按实际能力开放。通用电源可能显示为插座；模式、档位和目标湿度等未桥接能力会另行标注。新增端点的自动导入取决于目标平台。", "Device selection is independent of HomeKit. Functions of one physical device share a bridged identity; presentation depends on the controller. Removing a device affects scenes and automations. Supported mappings include power, brightness, color temperature, fans, air purifiers, supported coverings, heating thermostats and sensors, including read-only water/food shortage on reviewed models. Generic power may appear as a plug; unmapped controls such as modes, levels and target humidity are listed separately. Automatic import of added endpoints depends on the controller."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MatterPairingResetSection: View {
    @Bindable var bridge: MatterBridgeController
    @State private var confirming = false

    var body: some View {
        ExtensionSection(L10n.tr("Matter 配对管理", "Matter Pairing")) {
            Button(L10n.tr("重置 Matter 配对…", "Reset Matter Pairing…"), role: .destructive) { confirming = true }
                .disabled(bridge.isResetting)
            if bridge.isResetting {
                ProgressView(L10n.tr("正在重置配对，请稍候…", "Resetting pairing, please wait…")).controlSize(.small)
            }
            if let error = bridge.resetError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let message = bridge.resetMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let backup = bridge.resetBackupURL {
                Text(L10n.tr("本机配对备份：\(backup.path)", "Local pairing backup: \(backup.path)"))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(L10n.tr("重置 Matter 配对？", "Reset Matter Pairing?"), isPresented: $confirming) {
            Button(L10n.tr("重置配对", "Reset Pairing"), role: .destructive) {
                Task { await bridge.resetPairing() }
            }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("此操作会重置本桥接与所有 Matter 平台的连接，之后需重新添加桥接和设备。控制器中可能仍有旧条目，需要另行移除。旧 Matter 节点资料会保存在本机私有备份中。米家设备清单、其他设置、Matter 设备选择及 HomeKit 独立配对均保留。", "This resets this bridge's connections to all Matter platforms. You will need to add the bridge and devices again. Controllers may retain old entries that must be removed separately. Old Matter node data is kept in a private local backup. Mijia devices, other settings, Matter device selections and independent HomeKit pairing are retained."))
        }
    }
}

private struct MatterDeviceRow: View {
    let bridge: MatterBridgeController
    let snapshot: DeviceSnapshot?
    let devices: [LocalDevice]
    let device: LocalDevice
    let plans: [MatterDevicePlan.Entry]

    private var room: String { device.roomName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    private var needsIdentifier: Bool {
        devices.contains {
            $0.did != device.did && DevicePresentation.name($0) == DevicePresentation.name(device) &&
                ($0.roomName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == room
        }
    }
    private var context: String {
        [room, needsIdentifier ? L10n.tr("设备 ID：\(device.did)", "Device ID: \(device.did)") : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var unavailable: String {
        guard let snapshot else {
            return L10n.tr("设备规格尚未加载", "Device specification not loaded yet")
        }
        if ["pet-feeder", "pet-drinking-fountain"].contains(snapshot.schema.category), snapshot.primaryPower == nil {
            return L10n.tr("喂食或饮水能力暂未适配；规格未定义主电源，不能作为电源开关接入。", "Feeding or watering controls are not mapped yet. The specification has no main power switch to bridge.")
        }
        return L10n.tr("当前设备能力暂未适配 Matter", "This device's capabilities are not mapped to Matter yet")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(DevicePresentation.name(device)).font(.system(size: 13))
                if !context.isEmpty {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                }
                Text(plans.isEmpty ? unavailable
                     : plans.map { MatterDevicePlan.title($0.device.kind) }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if !plans.isEmpty, let snapshot {
                    let unmapped = MatterDevicePlan.unmappedControls(snapshot, entries: plans)
                    if !unmapped.isEmpty {
                        Text(L10n.tr("尚未桥接：", "Not bridged: ") + unmapped.prefix(3).joined(separator: "、") + (unmapped.count > 3 ? "…" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(L10n.tr("通过 Matter 桥接\(DevicePresentation.name(device))", "Bridge \(DevicePresentation.name(device)) through Matter"), isOn: Binding(
                get: { !plans.isEmpty && bridge.includes(device.did) },
                set: { bridge.include(device.did, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).fixedSize()
                .disabled(plans.isEmpty)
                .accessibilityLabel([DevicePresentation.name(device), context].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        .padding(12)
    }
}
