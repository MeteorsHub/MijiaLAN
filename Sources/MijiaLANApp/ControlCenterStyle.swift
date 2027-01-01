import AppKit
import MijiaCore
import MijiaLAN
import SwiftUI

extension Picker {
    @ViewBuilder
    func panelPickerStyle() -> some View {
        if #available(macOS 13, *) {
            pickerStyle(.segmented)
        } else {
            // Monterey's segmented control can fail during AppKit's first layout.
            pickerStyle(.menu)
        }
    }
}

enum ControlCenterSymbol {
    static let lamp = available("lamp.desk", fallback: "lightbulb")
    static let airConditioner = available("air.conditioner.horizontal", fallback: "snowflake")
    static let fan = available("fan", fallback: "fanblades")
    static let airPurifier = available("air.purifier", fallback: "wind")
    static let cooktop = available("cooktop", fallback: "flame")
    static let healthPot = available("mug", fallback: "cup.and.saucer")
    static let juicer = available("carrot", fallback: "leaf")
    static let airFryer = available("oven", fallback: "timer")
    static let gateway = available("wifi.router", fallback: available("dot.radiowaves.left.and.right", fallback: "network"))
    static let keychainUnavailable = available("key.slash",
        fallback: available("lock.trianglebadge.exclamationmark", fallback: "lock.fill"))

    private static func available(_ preferred: String, fallback: String) -> String {
        NSImage(systemSymbolName: preferred, accessibilityDescription: nil) == nil ? fallback : preferred
    }
}

/// Presentation only: shortening a title never renames a device or its Home accessory.
enum DevicePresentation {
    static func name(_ device: LocalDevice) -> String {
        var name = device.name
        if let room = device.roomName, name.hasPrefix(room + "-") { name.removeFirst(room.count + 1) }
        for prefix in ["米家智能", "米家"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            break
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? device.name : trimmed
    }

    /// Compact labels for known factory names only. User-given names are retained.
    static func tileName(_ device: LocalDevice) -> String {
        let title = name(device)
        let compact = title.filter { !$0.isWhitespace }
        let factoryNames: [String: (original: String, title: String)] = [
            "zhimi.airpurifier.rma1": ("空气净化器4Lite", L10n.tr("净化器 4 Lite", "Purifier 4 Lite")),
            "chunmi.health_pot.a1": ("多功能养生壶", L10n.tr("养生壶", "Health Kettle")),
            "careli.fryer.maf07c": ("空气炸锅5.5L可视版", L10n.tr("空气炸锅", "Air Fryer")),
            "chunmi.cooker.cmwy3": ("微压IH电饭煲3L", L10n.tr("电饭煲 3L", "Rice Cooker 3L")),
            "dmaker.fan.p28": ("直流变频循环扇落地式", L10n.tr("循环扇", "Circulation Fan"))
        ]
        guard let factory = factoryNames[device.model], compact == factory.original else { return title }
        return factory.title
    }

    static func symbol(_ snapshot: DeviceSnapshot?) -> String {
        switch snapshot?.schema.category {
        case "light": ControlCenterSymbol.lamp
        case "air-conditioner": ControlCenterSymbol.airConditioner
        case "fan": ControlCenterSymbol.fan
        case "air-purifier": ControlCenterSymbol.airPurifier
        case "outlet", "switch": "powerplug"
        case "cooker": ControlCenterSymbol.cooktop
        case "health-pot": ControlCenterSymbol.healthPot
        case "juicer": ControlCenterSymbol.juicer
        case "air-fryer": ControlCenterSymbol.airFryer
        case "gateway": ControlCenterSymbol.gateway
        default: "square.grid.2x2"
        }
    }

    static func summary(_ snapshot: DeviceSnapshot?) -> String {
        guard let s = snapshot else { return L10n.tr("等待设备信息", "Waiting for Device Information") }
        guard s.isOnline else { return ConnectionIssue(snapshot: s).title }
        if let summary = ExtensionHost.deviceSummary(s) { return summary }
        let on = s.primaryPower.flatMap { s.value($0.id)?.boolValue }
        if on == false {
            return L10n.tr("已关闭", "Off")
        }
        if on == true {
            switch s.schema.category {
            case "light":
                return s.value("light", "brightness")?.doubleValue.map { L10n.tr("亮度 \(number($0))%", "Brightness \(number($0))%") } ?? L10n.tr("已开启", "On")
            case "air-conditioner":
                let mode = s.capability("air-conditioner", "mode").map { $0.formatted(s.value($0.id)) } ?? L10n.tr("已开启", "On")
                return [mode, s.value("air-conditioner", "target-temperature")?.doubleValue.map { "\(number($0))°" }].compactMap { $0 }.joined(separator: " ")
            case "fan": return s.value("p:8:1")?.doubleValue.map { L10n.tr("风速 \(number($0)) 级", "Fan speed \(number($0))") } ?? L10n.tr("已开启", "On")
            default: return L10n.tr("已开启", "On")
            }
        }
        if let status = s.capability(s.schema.category, "status") { return status.formatted(s.value(status.id)) }
        if s.isPassiveGateway { return L10n.tr("无局域网控制项", "No LAN Controls") }
        if s.hasEmptyCapabilitySpec { return L10n.tr("无可控制项", "No Controls") }
        if s.hasNoUsableCapabilities { return L10n.tr("功能暂未适配", "Controls Not Adapted") }
        return L10n.tr("状态未知", "Unknown State")
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }
}

struct ConnectionIssue {
    let title: String
    let message: String
    let needsAttention: Bool

    init(title: String, message: String, needsAttention: Bool) {
        self.title = title
        self.message = message
        self.needsAttention = needsAttention
    }

    init(snapshot: DeviceSnapshot?) {
        if snapshot?.isUnsupportedBluetoothMesh == true {
            self.init(
                title: L10n.tr("蓝牙 Mesh", "Bluetooth Mesh"),
                message: L10n.tr(
                    "这是蓝牙 Mesh 设备，需通过蓝牙网关接入，当前局域网直连协议不支持。可从设备清单移除，或在设置中重新导入以自动跳过。",
                    "This is a Bluetooth Mesh device that connects through a gateway and is not supported over direct LAN miIO. Remove it from the list or re-import in Settings to skip it."
                ),
                needsAttention: true
            )
            return
        }
        guard let snapshot else {
            self.init(health: nil)
            return
        }
        if snapshot.health.state == .offline {
            if let issue = Self.specificOfflineIssue(lastError: snapshot.health.lastError) {
                self = issue
                return
            }
            if snapshot.health.lastSeen == nil, snapshot.device.cloudOnlineAtImport == false {
                self.init(
                    title: L10n.tr("云端离线", "Offline in Cloud"),
                    message: L10n.tr(
                        "导入时在米家云端即显示离线（可能已断电或未联网）。通电联网后可重试。",
                        "This device was already offline in Xiaomi Home when imported (powered off or disconnected). Power it on and retry."
                    ),
                    needsAttention: false
                )
                return
            }
        }
        self.init(health: snapshot.health)
    }

    private static func specificOfflineIssue(lastError: String?) -> ConnectionIssue? {
        guard let error = lastError else { return nil }
        if error.localizedCaseInsensitiveContains("Operation not permitted")
            || error.contains("本地网络")
            || error.localizedCaseInsensitiveContains("Local network access was denied") {
            return ConnectionIssue(
                title: L10n.tr("本地网络受限", "Local Network Blocked"),
                message: L10n.tr(
                    "请前往「系统设置 → 隐私与安全性 → 本地网络」允许 MijiaLAN，或检查防火墙设置。",
                    "Allow MijiaLAN in System Settings → Privacy & Security → Local Network, or check your firewall."
                ),
                needsAttention: true
            )
        }
        if error.contains("54321") || error.localizedCaseInsensitiveContains("refused LAN port") {
            return ConnectionIssue(
                title: L10n.tr("端口拒绝连接", "LAN Port Refused"),
                message: L10n.tr(
                    "该 IP 设备在线但未开放局域网控制端口（54321），可能不支持局域网直连或 IP 已变更。",
                    "A device is online at this IP but refused LAN port 54321. It may not support direct LAN control or the IP changed."
                ),
                needsAttention: false
            )
        }
        return nil
    }

    init(health: LANDeviceHealth?) {
        guard let health else {
            title = L10n.tr("缺少设备规格", "Device Specification Missing")
            message = L10n.tr("连接互联网后点「重试」，即可重新获取此型号的控制项。", "Connect to the internet and choose Retry to fetch the controls for this model.")
            needsAttention = true
            return
        }
        switch health.state {
        case .tokenRejected:
            needsAttention = true
            title = L10n.tr("需要重新导入", "Re-import Required")
            message = L10n.tr("设备有回应，但保存的访问凭据无法通过验证。可在设置中重新导入设备。", "The device responds, but its saved credentials could not be verified. Re-import it in Settings.")
        case .unsupported:
            needsAttention = true
            title = L10n.tr("接口待适配", "Not Supported Yet")
            message = L10n.tr("设备已连接，当前接口还不能通过局域网控制。", "The device is reachable, but this interface cannot be controlled over the LAN yet.")
        case .unknown:
            needsAttention = false
            title = L10n.tr("检测中", "Checking")
            message = L10n.tr("正在检查设备连接，状态会自动更新。", "Checking the connection. Status will update automatically.")
        default:
            if let issue = Self.specificOfflineIssue(lastError: health.lastError) {
                self = issue
            } else if health.lastError?.localizedCaseInsensitiveContains("No route to host") == true ||
                health.lastError?.contains("这个 IP 上没有设备") == true || health.lastError?.contains("No device at this IP") == true {
                needsAttention = false
                title = L10n.tr("无法连接", "Cannot Connect")
                message = L10n.tr("当前网络无法到达这台设备。请检查设备供电、Wi-Fi 和路由器连接。", "This device cannot be reached from the current network. Check its power, Wi-Fi, and router connection.")
            } else {
                needsAttention = false
                title = L10n.tr("无响应", "No Response")
                message = L10n.tr("设备没有回应，可能已离线或 IP 地址改变。可以重试，或重新扫描局域网。", "The device did not respond. It may be offline or have a new IP address. Retry or scan the LAN again.")
            }
        }
    }
}

struct ControlCenterPalette {
    let scheme: ColorScheme
    var panel: Color { scheme == .dark ? Color(red: 0.157, green: 0.157, blue: 0.173) : Color(red: 0.98, green: 0.98, blue: 0.988) }
    var tile: Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.065) }
    var subtle: Color { Color.primary.opacity(scheme == .dark ? 0.05 : 0.035) }
    var icon: Color { Color.primary.opacity(scheme == .dark ? 0.16 : 0.12) }
}

struct ControlCenterButtonStyle: ButtonStyle {
    var radius: CGFloat = 10
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect(cornerRadius: radius))
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.055 : 0), in: .rect(cornerRadius: radius))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

struct ControlCenterIconButton: View {
    let title: String
    let symbol: String
    var showsBadge = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 30, height: 30)
                .overlay(alignment: .topTrailing) {
                    if showsBadge {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: -5, y: 6)
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(ControlCenterButtonStyle(radius: 7))
        .accessibilityLabel(title).help(title)
    }
}

struct ControlCenterPower: View {
    let controller: DeviceController
    let snapshot: DeviceSnapshot
    @State private var working = false
    @State private var error: String?

    var body: some View {
        if let power = snapshot.primaryPower, power.writable, let actual = snapshot.value(power.id)?.boolValue {
            Toggle(L10n.tr("\(DevicePresentation.name(snapshot.device))电源", "\(DevicePresentation.name(snapshot.device)) power"), isOn: Binding(
                get: { actual },
                set: { value in
                    working = true
                    Task {
                        defer { working = false }
                        do { try await controller.execute(did: snapshot.id, .set(power.id, .bool(value))) }
                        catch { self.error = error.localizedDescription }
                    }
                }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(.blue)
                .disabled(working || !snapshot.isOnline || snapshot.value(power.id)?.boolValue == nil)
                .help(snapshot.value(power.id) == nil ? L10n.tr("电源状态未知", "Power state unknown") : L10n.tr("电源", "Power"))
                .alert(L10n.tr("控制未完成", "Control Unsuccessful"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button(L10n.tr("好", "OK"), role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
        } else if snapshot.primaryPower != nil {
            Text(L10n.tr("未知", "Unknown")).font(.system(size: 11)).foregroundStyle(.secondary).help(L10n.tr("尚未读到电源状态", "Power state is not available yet."))
        }
    }
}
