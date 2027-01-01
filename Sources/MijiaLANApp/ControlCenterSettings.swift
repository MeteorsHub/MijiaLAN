import AppKit
import MijiaCore
import MijiaHomeKitBridge
import MijiaLAN
import SwiftUI

struct ControlCenterSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var bridge: HomeKitBridgeController
    let updater: AppUpdater?
    @Binding var appearance: String
    let navigate: (ControlCenterRoute) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StartupAndWakeSettings(keepsMacAwake: $bridge.keepsMacAwake)

            Divider()

            SettingsSection(L10n.tr("Apple「家庭」", "Apple Home")) {
                SettingsGroup {
                    SettingsToggleRow(L10n.tr("启用家庭桥接", "Enable Home Bridge"), symbol: "house", isOn: $bridge.isEnabled,
                                      subtitle: HomeKitSettingsStatus(bridge: bridge).text,
                                      statusColor: HomeKitSettingsStatus(bridge: bridge).color)
                    SettingsDivider()
                    SettingsNavigationRow(L10n.tr("管理家庭设备", "Manage Home Devices"), symbol: "gearshape", value: L10n.tr("\(model.selectedHomeKitDeviceCount) 台", "\(model.selectedHomeKitDeviceCount) selected")) {
                        navigate(.settingsHomeKit)
                    }
                }
                HomeKitServiceLimitNotice(warnings: bridge.serviceLimitWarnings)
            }

            Divider()

            ExtensionSettingsEntry { navigate(.settingsExtensions) }

            Divider()

            SettingsSection(L10n.tr("设备接入", "Device Setup")) {
                SettingsGroup {
                    SettingsNavigationRow(L10n.tr("米家设备", "Mijia Devices"), symbol: "externaldrive", value: L10n.tr("已导入 \(model.config.devices.count) 台", "\(model.config.devices.count) imported")) {
                        navigate(.settingsDevices)
                    }
                    SettingsDivider()
                    ImportRegionPicker(region: $model.importRegion)
                    Button {
                        model.startCloudImport()
                        navigate(.settingsImport)
                    } label: {
                        Label(importButtonTitle, systemImage: model.canReuseRememberedLogin ? "arrow.clockwise" : "viewfinder")
                            .frame(maxWidth: .infinity).padding(.vertical, 3)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.regular)
                    .padding(.horizontal, 10).padding(.bottom, 9)
                    if let login = model.rememberedLogin {
                        SettingsDivider()
                        rememberedLoginRow(account: login.maskedAccount, region: login.region, expired: login.expired)
                    }
                    SettingsDivider()
                    SettingsNavigationRow(L10n.tr("手动添加设备", "Add Device Manually"), symbol: "plus.circle") { navigate(.settingsManualAdd) }
                    Text(L10n.tr("导入需要联网。日常控制走局域网。", "Importing requires internet access. Daily control stays on the LAN."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.bottom, 11)
                }
            }

            Divider()

            SettingsSection(L10n.tr("外观", "Appearance")) {
                SettingsGroup {
                    HStack(spacing: 10) {
                        SettingsSymbol("paintpalette")
                        Text(L10n.tr("外观", "Appearance"))
                        Spacer(minLength: 8)
                        Picker(L10n.tr("外观", "Appearance"), selection: $appearance) {
                            Text(L10n.tr("自动", "Auto")).tag("system")
                            Text(L10n.tr("浅色", "Light")).tag("light")
                            Text(L10n.tr("深色", "Dark")).tag("dark")
                        }
                        .panelPickerStyle().labelsHidden().frame(width: 166).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                }
            }

            Divider()

            SettingsGroup {
                SettingsNavigationRow(L10n.tr("引导教程", "Setup Guide"), symbol: "book") {
                    navigate(.setupGuide)
                }
            }

            Divider()

            if let updater {
                SoftwareUpdateSettings(updater: updater)
                Divider()
            }

            SettingsSection(L10n.tr("诊断", "Diagnostics")) {
                SettingsGroup { DiagnosticsExportRow(model: model) }
            }

            Divider()
            HStack {
                Label(L10n.tr("仅局域网控制", "LAN Control Only"), systemImage: "lock.fill").foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L10n.tr("退出 MijiaLAN", "Quit MijiaLAN")) { NSApp.terminate(nil) }.controlSize(.small)
            }
            .font(.system(size: 11))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 14)
    }

    private var importButtonTitle: String {
        if model.canReuseRememberedLogin { return L10n.tr("重新导入", "Re-import Devices") }
        return model.config.devices.isEmpty
            ? L10n.tr("扫码导入设备", "Scan to Import Devices")
            : L10n.tr("重新扫码导入", "Re-import with QR Code")
    }

    private func rememberedLoginRow(account: String, region: String, expired: Bool) -> some View {
        let regionName = ImportRegionPicker.regions.first { $0.0 == region }?.1 ?? region
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SettingsSymbol("person.crop.circle")
                VStack(alignment: .leading, spacing: 3) {
                    Text(expired ? L10n.tr("米家登录已过期", "Xiaomi Home Login Expired") : L10n.tr("已记住米家登录", "Xiaomi Home Login Remembered"))
                    Text("\(regionName) · \(account)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(L10n.tr("忘记米家登录", "Forget Login"), action: model.forgetRememberedLogin)
                    .controlSize(.small)
            }
            if let error = model.loginStorageError {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

private struct StartupAndWakeSettings: View {
    @Binding var keepsMacAwake: Bool
    @Environment(\.panelPresented) private var panelPresented
    @State private var status: LaunchAtLogin.Status?
    @State private var errorMessage: String?
    @State private var isUpdating = false
    @State private var queryGeneration = 0

    private let isEphemeral = ProcessInfo.processInfo.environment["MIJIALAN_EPHEMERAL"] == "1" ||
        ProcessInfo.processInfo.environment["MIJIALAN_UI_PREVIEW"] == "1"

    var body: some View {
        SettingsSection(L10n.tr("启动与唤醒", "Startup & Wake")) {
            SettingsGroup {
                SettingsToggleRow(L10n.tr("登录时启动", "Launch at Login"), symbol: "power",
                                  isOn: Binding(get: { registered == true }, set: setRegistered),
                                  subtitle: subtitle, statusColor: status == .requiresApproval ? .orange : nil)
                    .disabled(registered == nil || isUpdating)
                if status == .requiresApproval {
                    Button(L10n.tr("打开登录项设置…", "Open Login Items Settings…")) {
                        LaunchAtLogin.openSystemSettings()
                    }
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 10)
                }
                if let errorMessage {
                    Text(L10n.tr("无法更改登录项。\(errorMessage)", "Could not change the login item. \(errorMessage)"))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.bottom, 10)
                }
                SettingsDivider()
                SettingsToggleRow(L10n.tr("保持 Mac 唤醒", "Keep Mac Awake"), symbol: "moon", isOn: $keepsMacAwake,
                                  subtitle: L10n.tr("家庭桥接运行时生效", "While the Home bridge is running"))
            }
        }
        .onValueChange(of: panelPresented, initial: true) { presented in
            guard presented, !isEphemeral else { return }
            refreshStatusAsync()
        }
    }

    private var registered: Bool? { status?.registered }

    private var subtitle: String {
        if isEphemeral { return L10n.tr("预览模式下无法更改登录项。", "Login items can’t be changed in preview mode.") }
        if status == .requiresApproval {
            return L10n.tr("系统尚未允许自动启动。请在系统设置中允许 MijiaLAN。",
                           "macOS hasn’t allowed automatic launch. Allow MijiaLAN in System Settings.")
        }
        if registered == nil, status != nil {
            return L10n.tr("macOS 暂时无法读取登录项状态。", "macOS couldn’t read the login item status.")
        }
        return L10n.tr("登录 Mac 后在菜单栏启动 MijiaLAN。", "Start MijiaLAN in the menu bar when you log in.")
    }

    private func refreshStatusAsync() {
        queryGeneration += 1
        let token = queryGeneration
        errorMessage = nil
        Task {
            let latest = await LaunchAtLogin.statusAsync()
            guard token == queryGeneration else { return }
            status = latest
        }
    }

    private func setRegistered(_ requested: Bool) {
        guard !isEphemeral, !isUpdating else { return }
        guard let registered, registered != requested else { return }
        queryGeneration += 1
        let token = queryGeneration
        isUpdating = true
        errorMessage = nil

        Task {
            defer { if token == queryGeneration { isUpdating = false } }
            do {
                let updated = try await LaunchAtLogin.setEnabledAsync(requested)
                guard token == queryGeneration else { return }
                status = updated
            } catch {
                let fallback = await LaunchAtLogin.statusAsync()
                guard token == queryGeneration else { return }
                status = fallback
                if self.registered != requested {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct SoftwareUpdateSettings: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        SettingsSection(L10n.tr("软件更新", "Software Updates")) {
            SettingsGroup {
                HStack(spacing: 10) {
                    SettingsSymbol("arrow.triangle.2.circlepath")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MijiaLAN")
                        Text(version).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button(updater.availableVersion == nil ? L10n.tr("检查更新…", "Check for Updates…") : L10n.tr("查看更新…", "View Update…")) {
                        updater.checkForUpdates()
                    }
                    .controlSize(.small).disabled(!updater.canCheckForUpdates)
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                SettingsDivider()
                SettingsToggleRow(L10n.tr("自动检查更新", "Automatically Check for Updates"), symbol: "clock.arrow.circlepath",
                                  isOn: $updater.automaticallyChecksForUpdates)
                    .disabled(updater.startupError != nil)
                SettingsDivider()
                SettingsToggleRow(L10n.tr("退出时自动安装", "Install Automatically on Quit"), symbol: "arrow.down.circle",
                                  isOn: $updater.automaticallyDownloadsUpdates,
                                  subtitle: L10n.tr("提前下载，在退出 App 时安装", "Download ahead and install when the app quits"))
                    .disabled(!updater.automaticallyChecksForUpdates || updater.startupError != nil)
            }
            Text(updater.startupError ?? L10n.tr("安装更新需要重启 App，家庭桥接会短暂离线。设备与配对资料会保留。", "Installing an update restarts the app and briefly interrupts the Home bridge. Devices and pairing are preserved."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}

struct SettingsHomeKitManagement: View {
    /// The panel session's key for a device row that lists its services.
    static let expansionSection = "homekit"
    @ObservedObject var model: AppModel
    @ObservedObject var bridge: HomeKitBridgeController
    @State private var confirmingReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L10n.tr("家庭桥接", "Home Bridge")) {
                SettingsGroup {
                    SettingsToggleRow(L10n.tr("启用家庭桥接", "Enable Home Bridge"), symbol: "house", isOn: $bridge.isEnabled,
                                      subtitle: HomeKitSettingsStatus(bridge: bridge).text,
                                      statusColor: HomeKitSettingsStatus(bridge: bridge).color)
                }
                if case .failed(let message) = bridge.status {
                    Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if let message = bridge.pairingResetError {
                    Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if case .failed = bridge.status, bridge.isEnabled, !bridge.isResettingPairing, !bridge.isRefreshingSetupCode {
                    Button(L10n.tr("重试启动桥接", "Retry Starting Bridge"), action: bridge.retryStart)
                        .controlSize(.small)
                }
                if bridge.canResetPairing {
                    Button(L10n.tr("重置 HomeKit 配对…", "Reset HomeKit Pairing…"), role: .destructive) { confirmingReset = true }
                        .controlSize(.small)
                }
                HomeKitServiceLimitNotice(warnings: bridge.serviceLimitWarnings)
            }

            switch pairingSectionState {
            case .hidden:
                EmptyView()
            case .pairedEmpty:
                SettingsSection(L10n.tr("家庭中未显示配件", "No Accessories Shown in Home")) {
                    SettingsGroup {
                        VStack(spacing: 8) {
                            Label(L10n.tr("桥接已完成配对，当前为 0 个配件", "Bridge Paired · 0 Accessories"), systemImage: "info.circle")
                                .font(.callout.weight(.medium))
                            Text(L10n.tr("桥接已在 iPhone「家庭」中（可在「家庭设置 → 中枢与桥接」找到），因为目前没有暴露给「家庭」的设备，房间视图中不会显示配件。在下方开启或导入支持的设备后会自动出现。",
                                         "The bridge is already paired (find it under Home Settings → Home Hubs & Bridges), but nothing appears in Home rooms while 0 accessories are exposed. Enable or import supported devices below and they will appear automatically."))
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            if model.skippedBluetoothOrSubdeviceCount > 0 && model.supportedHomeKitDeviceCount == 0 {
                                Text(L10n.tr("未导入的蓝牙、蓝牙 Mesh 或网关子设备无法经由局域网或网关代理接入「家庭」。",
                                             "Skipped Bluetooth, Bluetooth Mesh, and gateway subdevices cannot be bridged over the LAN or proxied through a gateway."))
                                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity).padding(14)
                    }
                }
            case .unpairedNoAccessories(let reason):
                SettingsSection(L10n.tr("添加到「家庭」", "Add to Home")) {
                    SettingsGroup {
                        VStack(spacing: 8) {
                            Label(L10n.tr("暂时没有可加入「家庭」的设备", "No Devices Available to Add to Home"), systemImage: "exclamationmark.circle")
                                .font(.callout.weight(.medium)).foregroundStyle(.orange)
                            Text(emptyPairingHint(for: reason))
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            if reason == .noSupportedDevices && model.skippedBluetoothOrSubdeviceCount > 0 {
                                Text(L10n.tr("蓝牙、蓝牙 Mesh 和网关子设备不支持局域网直连，也无法通过网关代理接入「家庭」。",
                                             "Bluetooth, Bluetooth Mesh, and gateway subdevices do not support direct LAN control and cannot be proxied through a gateway."))
                                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity).padding(14)
                    }
                }
            case .pairing(let uri, let code):
                SettingsSection(L10n.tr("添加到「家庭」", "Add to Home")) {
                    SettingsGroup {
                        VStack(spacing: 10) {
                            HomePairingCode(uri: uri, code: code)
                            Text(L10n.tr("在 iPhone「家庭」中点 + → 添加配件。扫描二维码，或手动输入 8 位设置码。",
                                         "In Home on your iPhone, tap + → Add Accessory. Scan the QR code or enter the 8-digit setup code."))
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Text(L10n.tr("提示「未认证配件」时，选择「仍然添加」。", "If an uncertified accessory warning appears, choose Add Anyway."))
                                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(14)
                    }
                }
            }

            if pairingSectionState.showsPairingDiagnostics(hasExistingAttempt: bridge.setupAttempt != nil) {
                SettingsSection(L10n.tr("配对诊断", "Pairing Diagnostics")) {
                    Button(bridge.setupAttempt == nil
                        ? L10n.tr("开始记录配对尝试", "Mark a Pairing Attempt")
                        : L10n.tr("标记下一次尝试", "Mark Another Attempt"), action: bridge.beginSetupDiagnostics)
                        .controlSize(.small)
                        .disabled(model.diagnosticsExport == .collecting || bridge.isResettingPairing || bridge.isRefreshingSetupCode)
                    if bridge.setupAttempt != nil {
                        Text(L10n.tr("在 iPhone「家庭」里重试添加，选择看到的结果后导出。", "Retry adding the bridge in Home on your iPhone, then select the result and export."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker(L10n.tr("iPhone「家庭」结果", "Result in iPhone Home"), selection: Binding(
                            get: { bridge.setupAttempt?.homeResult },
                            set: { bridge.recordSetupResult($0) }
                        )) {
                            Text(L10n.tr("未记录", "Unrecorded")).tag(nil as HomeKitBridgeController.SetupAttempt.HomeResult?)
                            Text(L10n.tr("配件已加入另一个家", "Accessory Already in Another Home"))
                                .tag(Optional(HomeKitBridgeController.SetupAttempt.HomeResult.alreadyInAnotherHome))
                            Text(L10n.tr("其他错误", "Other Error")).tag(Optional(HomeKitBridgeController.SetupAttempt.HomeResult.otherError))
                            Text(L10n.tr("添加成功", "Added")).tag(Optional(HomeKitBridgeController.SetupAttempt.HomeResult.added))
                        }
                        .controlSize(.small)
                        .disabled(model.diagnosticsExport == .collecting)
                        Button(model.diagnosticsExport == .collecting
                            ? L10n.tr("正在收集诊断…", "Collecting Diagnostics…")
                            : L10n.tr("导出诊断", "Export Diagnostics"), action: model.exportDiagnostics)
                            .controlSize(.small)
                            .disabled(model.diagnosticsExport == .collecting)
                        if case .failed(let message) = model.diagnosticsExport {
                            Text(message).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }

            SettingsSection(L10n.tr("在「家庭」中显示 · \(model.selectedHomeKitDeviceCount) 台", "Shown in Home · \(model.selectedHomeKitDeviceCount)")) {
                if model.config.devices.isEmpty {
                    Text(L10n.tr("请先返回设置导入米家设备。", "Return to Settings to import your Mijia devices first."))
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    SettingsGroup {
                        ForEach(Array(model.config.devices.enumerated()), id: \.element.did) { index, device in
                            if index > 0 { SettingsDivider() }
                            SettingsHomeKitDeviceRow(model: model, device: device)
                        }
                    }
                    Text(L10n.tr("关闭已加入的设备，会同时移除它在「家庭」中的房间、场景和自动化。已原生接入 HomeKit 的设备可关闭，避免重复。", "Turning off an included device also removes its room, scenes, and automations from Home. Turn off devices already connected through native HomeKit to avoid duplicates."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(L10n.tr("点按设备可逐项选择显示在「家庭」中的控件和传感器。关闭某一项会移除用到它的场景和自动化；全部关闭等于不显示该设备。", "Click a device to choose which of its controls and sensors appear in Home. Turning one off removes it from scenes and automations; turning them all off removes the device."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSection(L10n.tr("连接说明", "Connection Details")) {
                Text(L10n.tr("Mac 和 iPhone 需要连接同一局域网。离家控制和自动化需要家居中枢（HomePod 或 Apple TV）。", "Your Mac and iPhone must be on the same local network. Remote access and automations require a home hub (HomePod or Apple TV)."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
        .alert(L10n.tr("重置 HomeKit 配对？", "Reset HomeKit Pairing?"), isPresented: $confirmingReset) {
            Button(L10n.tr("重置", "Reset"), role: .destructive) { bridge.resetPairing() }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("重置会生成新的桥身份和配对码。若 iPhone「家庭」仍显示旧桥，请移除旧桥后再扫描新码。旧桥配件的房间、场景和自动化需要重新设置。",
                         "Resetting generates a new bridge identity and pairing code. If the old bridge is still in Home, remove it before scanning the new code. Set up its accessories’ rooms, scenes, and automations again."))
        }
    }

    private var pairingSectionState: SettingsHomeKitPairingSectionState {
        SettingsHomeKitPairingSectionState(
            status: bridge.status,
            enabled: bridge.isEnabled,
            paired: bridge.isPaired,
            resetting: bridge.isResettingPairing,
            refreshingCode: bridge.isRefreshingSetupCode,
            exposedAccessoryCount: bridge.exposedDeviceCount,
            hasConfiguredDevices: !model.config.devices.isEmpty,
            supportedDeviceCount: model.supportedHomeKitDeviceCount,
            hasPendingSpecs: model.hasPendingDeviceSpecs,
            uri: bridge.setupURI,
            code: bridge.pairingCodeForDisplay
        )
    }

    private func emptyPairingHint(for reason: SettingsHomeKitPairingSectionState.EmptyReason) -> String {
        switch reason {
        case .noDevices:
            L10n.tr("请先返回设置导入米家设备，导入支持的设备后会在此显示配对码。",
                    "Return to Settings to import your Mijia devices first. The pairing code appears once supported devices are available.")
        case .waitingForSpecs:
            L10n.tr("正在读取设备规格，完成后会为支持加入「家庭」的设备显示配对码。",
                    "Waiting for device specifications to load. The pairing code will appear once supported devices are ready.")
        case .allDisabled:
            L10n.tr("下方列表中的设备目前都已关闭。开启至少一台支持加入「家庭」的设备后，这里会显示配对码。",
                    "All supported devices below are currently turned off. Turn on at least one device to display the pairing code.")
        case .noSupportedDevices:
            L10n.tr("当前已导入的设备暂时没有支持加入 Apple「家庭」的配件类型，因此暂不提供空桥配对码。",
                    "None of the currently imported devices map to Apple Home accessories, so no empty-bridge pairing code is shown.")
        }
    }
}

enum SettingsHomeKitPairingSectionState: Equatable {
    enum EmptyReason: Equatable {
        case noDevices
        case waitingForSpecs
        case allDisabled
        case noSupportedDevices
    }

    case hidden
    case pairedEmpty
    case unpairedNoAccessories(EmptyReason)
    case pairing(uri: String?, code: String)

    func showsPairingDiagnostics(hasExistingAttempt: Bool) -> Bool {
        switch self {
        case .unpairedNoAccessories:
            hasExistingAttempt
        case .hidden, .pairedEmpty, .pairing:
            true
        }
    }

    init(
        status: HomeKitBridgeController.Status,
        enabled: Bool,
        paired: Bool,
        resetting: Bool,
        refreshingCode: Bool,
        exposedAccessoryCount: Int,
        hasConfiguredDevices: Bool,
        supportedDeviceCount: Int,
        hasPendingSpecs: Bool,
        uri: String?,
        code: String?
    ) {
        guard enabled, !resetting, !refreshingCode, case .running = status else {
            self = .hidden
            return
        }
        if paired {
            self = exposedAccessoryCount == 0 ? .pairedEmpty : .hidden
            return
        }
        if exposedAccessoryCount == 0 {
            let reason: EmptyReason
            if !hasConfiguredDevices {
                reason = .noDevices
            } else if supportedDeviceCount > 0 {
                reason = .allDisabled
            } else if hasPendingSpecs {
                reason = .waitingForSpecs
            } else {
                reason = .noSupportedDevices
            }
            self = .unpairedNoAccessories(reason)
            return
        }
        if let code {
            self = .pairing(uri: uri, code: code)
        } else {
            self = .hidden
        }
    }
}

private struct HomeKitServiceLimitNotice: View {
    let warnings: [HomeKitBridgeController.ServiceLimitWarning]

    var body: some View {
        ForEach(warnings) { warning in
            Label {
                Text(L10n.tr("\(warning.deviceName)：家庭可显示的功能已达上限，另有 \(warning.omittedServiceCount) 项可在 Mac 中使用。",
                             "\(warning.deviceName): Home's feature limit was reached. \(warning.omittedServiceCount) additional features remain available on your Mac."))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A device's switch, and under it, once expanded, each service it publishes with a switch of its own.
private struct SettingsHomeKitDeviceRow: View {
    @ObservedObject var model: AppModel
    let device: LocalDevice
    @EnvironmentObject private var session: PanelSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var supported: Bool { model.homeKitSupports(device) }
    private var expanded: Binding<Bool> {
        session.expansion(deviceID: device.did, section: SettingsHomeKitManagement.expansionSection)
    }

    var body: some View {
        let services = supported ? model.homeKitServices(device) : []
        let included = supported && model.isInHomeKit(device)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if services.isEmpty {
                    summary(services)
                } else {
                    Button {
                        withAnimation(reduceMotion ? nil : PanelMotion.animation) { expanded.wrappedValue.toggle() }
                    } label: {
                        HStack(spacing: 10) {
                            summary(services)
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(DevicePresentation.name(device))
                    .accessibilityValue(expanded.wrappedValue ? L10n.tr("已展开", "Expanded") : L10n.tr("已收起", "Collapsed"))
                    .accessibilityHint(L10n.tr("显示要加入「家庭」的控件和传感器", "Shows the controls and sensors that go to Home"))
                }
                Toggle(L10n.tr("在「家庭」中显示\(DevicePresentation.name(device))", "Show \(DevicePresentation.name(device)) in Home"), isOn: Binding(
                    get: { included },
                    set: { model.setInHomeKit(device, $0) }
                ))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!supported)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            if expanded.wrappedValue, !services.isEmpty {
                VStack(spacing: 0) {
                    if device.model == "cuco.plug.v3" {
                        serviceRows(services.filter { $0.isPrimary || $0.kind != .switch }, included: included)
                        let advanced = services.filter { !$0.isPrimary && $0.kind == .switch }
                        if !advanced.isEmpty {
                            Divider().padding(.leading, 46).padding(.trailing, 12)
                            PanelDisclosure(L10n.tr("高级项目（\(advanced.count)）", "Advanced Controls (\(advanced.count))"),
                                            deviceID: device.did, section: "homekitAdvanced") {
                                VStack(spacing: 0) { serviceRows(advanced, included: included) }
                            }
                            .padding(.leading, 12).padding(.trailing, 12).padding(.vertical, 8)
                        }
                    } else {
                        serviceRows(services, included: included)
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
    }

    private func serviceRows(_ services: [CapabilityHomeKitService], included: Bool) -> some View {
        let deviceSymbol = DevicePresentation.symbol(model.devices.snapshots[device.did])
        return ForEach(services) { service in
            Divider().padding(.leading, 46).padding(.trailing, 12)
            SettingsHomeKitServiceRow(service: service, deviceSymbol: deviceSymbol, enabled: included, isOn: Binding(
                get: { model.isInHomeKit(device, service: service) },
                set: { model.setInHomeKit(device, service: service, $0) }
            ))
        }
    }

    private func summary(_ services: [CapabilityHomeKitService]) -> some View {
        HStack(spacing: 10) {
            SettingsSymbol(DevicePresentation.symbol(model.devices.snapshots[device.did]))
            VStack(alignment: .leading, spacing: 3) {
                Text(DevicePresentation.name(device)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if !supported {
                    let snapshot = model.devices.snapshots[device.did]
                    let unsupportedReason = if snapshot == nil {
                        L10n.tr("还没读到设备规格", "Device specifications are not available yet.")
                    } else if snapshot?.isPassiveGateway == true {
                        L10n.tr("纯网关无可用控制项，也无法代理蓝牙子设备", "Passive gateway; no controls and cannot proxy Bluetooth subdevices.")
                    } else if snapshot?.hasEmptyCapabilitySpec == true {
                        L10n.tr("此设备规格无可用控制项", "No usable controls in this device specification.")
                    } else if snapshot?.hasNoUsableCapabilities == true {
                        L10n.tr("当前版本暂未适配此设备的局域网控制项", "LAN controls for this device are not adapted yet.")
                    } else {
                        L10n.tr("「家庭」没有对应的配件类型", "No matching accessory type in Home.")
                    }
                    Text(unsupportedReason)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    let shown = services.filter { model.isInHomeKit(device, service: $0) }.count
                    let count = shown == services.count
                        ? L10n.tr("\(services.count) 项", services.count == 1 ? "1 item" : "\(services.count) items")
                        : L10n.tr("显示 \(shown)/\(services.count) 项", "\(shown) of \(services.count) shown")
                    Text([device.roomName ?? "", count].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
        }
    }
}

private struct SettingsHomeKitServiceRow: View {
    let service: CapabilityHomeKitService
    let deviceSymbol: String
    /// False while the whole device stays out of Home.
    let enabled: Bool
    @Binding var isOn: Bool

    private var hasNumberedHomeName: Bool {
        service.kind == .switch && service.name != service.defaultName
            && service.name.range(of: #"^(?:开关|Switch)\s+[0-9]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    var body: some View {
        let title = hasNumberedHomeName ? service.defaultName : service.name
        HStack(spacing: 8) {
            Image(systemName: service.isPrimary ? deviceSymbol : service.kind.symbol).font(.system(size: 13))
                .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12)).foregroundStyle(enabled ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let detail = if service.isPrimary {
                    L10n.tr("主控件 · \(service.kind.title)", "Main control · \(service.kind.title)")
                } else if hasNumberedHomeName {
                    L10n.tr("「家庭」名称 \(service.name)", "Home name \(service.name)")
                } else {
                    service.kind.title
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle(L10n.tr("在「家庭」中显示\(title)", "Show \(title) in Home"), isOn: $isOn)
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(!enabled)
        }
        .padding(.leading, 46).padding(.trailing, 12).padding(.vertical, 5)
    }
}

private extension CapabilityHomeKitService.Kind {
    /// The accessory type Apple Home files the service under.
    var title: String {
        switch self {
        case .outlet: L10n.tr("插座", "Outlet")
        case .light: L10n.tr("灯", "Light")
        case .fan: L10n.tr("风扇", "Fan")
        case .airPurifier: L10n.tr("空气净化器", "Air Purifier")
        case .climate: L10n.tr("冷暖控制", "Climate Control")
        case .humidifier: L10n.tr("加湿/除湿器", "Humidifier/Dehumidifier")
        case .windowCovering: L10n.tr("窗帘", "Window Covering")
        case .switch: L10n.tr("开关", "Switch")
        case .temperature: L10n.tr("温度传感器", "Temperature Sensor")
        case .humidity: L10n.tr("湿度传感器", "Humidity Sensor")
        case .airQuality: L10n.tr("空气质量传感器", "Air Quality Sensor")
        case .filter: L10n.tr("滤芯", "Filter")
        case .other: L10n.tr("其他", "Other")
        }
    }

    var symbol: String {
        switch self {
        case .outlet: "powerplug"
        case .light: "lightbulb"
        case .fan: ControlCenterSymbol.fan
        case .airPurifier: ControlCenterSymbol.airPurifier
        case .climate: "thermometer.medium"
        case .humidifier: "humidifier"
        case .windowCovering: "blinds.horizontal.closed"
        case .switch: "switch.2"
        case .temperature: "thermometer.medium"
        case .humidity: "humidity"
        case .airQuality: "aqi.medium"
        case .filter: "line.3.horizontal.decrease.circle"
        case .other: "square.grid.2x2"
        }
    }
}

struct SettingsDeviceManagement: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var devices: DeviceController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L10n.tr("已导入的设备 · \(model.config.devices.count) 台", "Imported Devices · \(model.config.devices.count)")) {
                Text(L10n.tr("这里包含已导入的在线和离线设备。列入清单不代表所有功能都已适配。", "This list includes imported online and offline devices. Listed devices may have features that are not supported yet."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.config.devices.isEmpty {
                    Text(L10n.tr("暂无设备，返回设置即可扫码或手动添加。", "No devices yet. Return to Settings to scan or add one manually."))
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    SettingsGroup {
                        ForEach(Array(model.config.devices.enumerated()), id: \.element.did) { index, device in
                            if index > 0 { SettingsDivider() }
                            HStack(spacing: 10) {
                                SettingsSymbol(DevicePresentation.symbol(model.devices.snapshots[device.did]))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(DevicePresentation.name(device)).font(.system(size: 13))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text([device.roomName, device.host].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer(minLength: 4)
                                Circle().fill(devices.snapshots[device.did]?.isOnline == true ? Color.green : Color.secondary)
                                    .frame(width: 6, height: 6)
                                    .accessibilityLabel(devices.snapshots[device.did]?.isOnline == true ? L10n.tr("在线", "Online") : L10n.tr("未连接", "Disconnected"))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10)
                        }
                    }
                }
            }
            if !model.config.skipped.isEmpty {
                SettingsSection(L10n.tr("未导入的设备 · \(model.config.skipped.count) 台", "Skipped Devices · \(model.config.skipped.count)")) {
                    SettingsGroup {
                        ForEach(Array(model.config.skipped.enumerated()), id: \.element.did) { index, device in
                            if index > 0 { SettingsDivider() }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).font(.system(size: 13))
                                Text(CapabilityNames.importReason(device.reason)).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                    }
                }
            }
            SettingsSection(L10n.tr("局域网扫描", "LAN Discovery")) {
                HStack {
                    Text(L10n.tr("找回设备的局域网 IP", "Find device IP addresses")).font(.callout)
                    Spacer()
                    Button(model.isRediscovering ? L10n.tr("正在扫描…", "Scanning…") : L10n.tr("重新扫描", "Scan Again")) { model.rediscoverNow() }
                        .controlSize(.small).disabled(model.isRediscovering)
                }
                if let note = model.lastRediscoveryNote {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(L10n.tr("扫描只更新已有设备的地址。添加新设备可以重新导入米家设备，或手动填写 IP 和 token。", "Scanning updates addresses for existing devices. To add a new device, re-import from Xiaomi Home or enter its IP and token manually."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
    }
}

struct DeviceImportCard: View {
    @ObservedObject var model: AppModel
    var showsRegionPicker = false
    var requiresQRCode = false
    let onCancel: () -> Void
    let onViewDevices: () -> Void
    @Environment(\.panelPresented) private var panelPresented

    var body: some View {
        SettingsGroup {
            if showsRegionPicker, canChooseRegion {
                ImportRegionPicker(region: $model.importRegion)
                SettingsDivider()
            }
            VStack(spacing: 14) {
                switch model.importState {
                case .loadingQR:
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在获取登录二维码…", "Getting login QR code…"))
                    cancelButton
                case .waitingForScan(let ticket, let expiresAt, let renewingLogin):
                    let image = QRCode.image(for: ticket.loginURL.absoluteString)
                    TimelineView(PanelTimelineSchedule(interval: 1, isActive: panelPresented)) { context in
                        let remaining = expiresAt.timeIntervalSince(context.date)
                        VStack(spacing: 12) {
                            if remaining > 0 {
                                Text(renewingLogin
                                     ? L10n.tr("米家登录已过期，用米家 App 扫码后继续导入", "Your sign-in expired. Scan with Xiaomi Home to continue importing.")
                                     : L10n.tr("用手机「米家」App 扫码并确认登录", "Scan with the Xiaomi Home app and confirm sign-in"))
                                    .font(.headline)
                                if let image {
                                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 168, height: 168)
                                        .padding(12).background(.white, in: .rect(cornerRadius: 8))
                                        .accessibilityLabel(L10n.tr("米家登录二维码", "Xiaomi Home sign-in QR code"))
                                }
                                let seconds = Int(ceil(remaining))
                                Text(L10n.tr("二维码剩余 \(seconds) 秒", "QR code expires in \(seconds) s"))
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            } else {
                                Text(L10n.tr("米家二维码已过期", "Xiaomi Home QR code expired"))
                            }
                            HStack(spacing: 8) {
                                cancelButton
                                if requiresQRCode || remaining <= 0 {
                                    importButton(L10n.tr("重新获取二维码", "Get a New QR Code"))
                                }
                            }
                        }
                    }
                case .fetching:
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在导入设备信息…", "Importing device information…"))
                    cancelButton
                case .selectingHome(let homes, let totalDevices):
                    Text(L10n.tr("检测到多个米家家庭", "Multiple Homes Found")).font(.headline)
                    Text(L10n.tr("请选择当前局域网所在的家庭，避免导入异地设备。", "Choose the household on this LAN to avoid importing remote devices."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        ForEach(homes) { home in
                            Button(L10n.tr("\(home.name)（\(home.deviceCount) 台）", "\(home.name) (\(home.deviceCount) devices)")) {
                                model.confirmImportHome(homeID: home.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                        }
                        Button(L10n.tr("导入全部家庭（共 \(totalDevices) 台）", "Import all homes (\(totalDevices) devices)")) {
                            model.confirmImportHome(homeID: nil)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                    cancelButton
                case .needsScan:
                    Label(L10n.tr("米家登录已过期", "Xiaomi Home Login Expired"), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    importButton(L10n.tr("重新扫码", "Scan Again"))
                case .failed(let message):
                    Label(L10n.tr("导入未完成", "Import Unsuccessful"), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    importButton(canReuseLogin ? L10n.tr("重试导入", "Retry Import") : L10n.tr("重新获取二维码", "Get a New QR Code"))
                case .completed(let importedCount, let summary):
                    importResult(summary, importedCount: importedCount)
                case .idle:
                    importButton(canReuseLogin ? L10n.tr("导入设备", "Import Devices") : L10n.tr("获取米家二维码", "Get Xiaomi Home QR Code"))
                }
            }
            .multilineTextAlignment(.center)
            .font(.callout).frame(maxWidth: .infinity).padding(18)
        }
    }

    private var canChooseRegion: Bool {
        switch model.importState {
        case .idle, .completed, .needsScan, .failed: true
        case .loadingQR, .waitingForScan, .fetching, .selectingHome: false
        }
    }

    private var canReuseLogin: Bool { !requiresQRCode && model.canReuseRememberedLogin }

    @ViewBuilder private func importResult(_ summary: String, importedCount: Int) -> some View {
        let empty = importedCount == 0
        Label(empty ? L10n.tr("未找到可导入的设备", "No Devices Found to Import") : L10n.tr("设备导入完成", "Devices Imported"),
              systemImage: empty ? "exclamationmark.circle" : "checkmark.circle")
            .foregroundStyle(empty ? .orange : .green)
        Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        RememberImportedLoginControl(model: model)
        if empty {
            Text(L10n.tr("请核对米家 App 的服务器地区后重试。", "Check the server region in Xiaomi Home and try again."))
                .font(.caption).foregroundStyle(.secondary)
            importButton(canReuseLogin ? L10n.tr("重试导入", "Retry Import") : L10n.tr("重新获取二维码", "Get a New QR Code"))
            Button(L10n.tr("查看导入详情", "View Import Details"), action: onViewDevices)
        } else {
            Button(L10n.tr("查看设备", "View Devices"), action: onViewDevices).buttonStyle(.borderedProminent)
        }
    }

    private func importButton(_ title: String) -> some View {
        Button(title) { model.startCloudImport(requiresQRCode: requiresQRCode) }.buttonStyle(.borderedProminent)
    }

    private var cancelButton: some View {
        Button(L10n.tr("取消导入", "Cancel Import"), action: onCancel).controlSize(.small)
    }
}

struct RememberImportedLoginControl: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.canRememberImportedLogin {
            VStack(spacing: 6) {
                Button(L10n.tr("记住米家登录", "Remember Xiaomi Home Login"), action: model.rememberImportedLogin)
                    .buttonStyle(.bordered)
                Text(model.rememberedLogin == nil
                     ? L10n.tr("将登录保存在此 Mac，下次可直接重新导入。", "Save this login on this Mac to re-import without scanning again.")
                     : L10n.tr("将替换此 Mac 上之前保存的米家登录。", "This replaces the Xiaomi Home login saved on this Mac."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error = model.loginStorageError {
                    Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if model.canReuseRememberedLogin {
            Text(L10n.tr("已记住米家登录", "Xiaomi Home login remembered")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ImportRegionPicker: View {
    @Binding var region: String

    var body: some View {
        HStack(spacing: 10) {
            SettingsSymbol("server.rack")
            Text(L10n.tr("米家服务器", "Xiaomi Home Region"))
            Spacer(minLength: 8)
            Picker(L10n.tr("米家服务器", "Xiaomi Home Region"), selection: $region) {
                ForEach(Self.regions, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().frame(width: 118).controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    static let regions: [(String, String)] = [
        ("cn", L10n.tr("中国大陆", "Mainland China")), ("de", L10n.tr("欧洲", "Europe")), ("us", L10n.tr("美国", "United States")), ("sg", L10n.tr("新加坡", "Singapore")), ("ru", L10n.tr("俄罗斯", "Russia")), ("i2", L10n.tr("印度", "India")),
    ]
}

struct SettingsManualDevice: View {
    @ObservedObject var model: AppModel
    @ObservedObject var draft: PanelManualDraft

    private var canAdd: Bool {
        !model.isAddingManually && !draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            MiioToken.isValid(draft.token.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("已有设备 token 时，可以直接连接，无需扫码登录。", "If you already have the device token, connect directly without scanning a login code."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SettingsGroup {
                VStack(alignment: .leading, spacing: 12) {
                    field(L10n.tr("局域网 IP", "Local IP Address")) { TextField(L10n.tr("例如 192.168.1.40", "e.g. 192.168.1.40"), text: $draft.host) }
                    field(L10n.tr("设备 token", "Device Token")) { SecureField(L10n.tr("32 位十六进制 token", "32-character hexadecimal token"), text: $draft.token) }
                    field(L10n.tr("设备名称（选填）", "Device Name (Optional)")) { TextField(L10n.tr("默认使用设备型号", "Defaults to the device model"), text: $draft.name) }
                    Button {
                        addDevice()
                    } label: {
                        Text(model.isAddingManually ? L10n.tr("正在连接…", "Connecting…") : L10n.tr("添加设备", "Add Device")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).disabled(!canAdd)
                }
                .textFieldStyle(.roundedBorder).controlSize(.regular).padding(14)
                .onSubmit { if canAdd { addDevice() } }
            }
            if draft.submitted, let error = model.manualAddError {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let confirmation = draft.confirmation {
                Label(confirmation, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.tr("设备和 Mac 需要在同一局域网。重新配网可能使旧 token 失效，可从米家重新导入。", "The device and Mac must be on the same LAN. Setting up the device again may invalidate its token; re-import it from Xiaomi Home if needed."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
        .onAppear {
            if draft.submitted, !model.isAddingManually, model.manualAddError == nil { draft.confirmation = model.lastManualAddSummary }
        }
        .onValueChange(of: model.isAddingManually) { working in
            if draft.submitted, !working, model.manualAddError == nil { draft.confirmation = model.lastManualAddSummary }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium))
            content().accessibilityLabel(title)
        }
    }

    private func addDevice() {
        draft.submitted = true
        draft.confirmation = nil
        model.addManually(host: draft.host.trimmingCharacters(in: .whitespacesAndNewlines),
                          token: draft.token.trimmingCharacters(in: .whitespacesAndNewlines), name: draft.name)
    }
}

@MainActor
struct HomeKitSettingsStatus {
    let bridge: HomeKitBridgeController

    var text: String {
        if bridge.isResettingPairing {
            return L10n.tr("正在重置家庭配对…", "Resetting Home pairing…")
        }
        if bridge.isRefreshingSetupCode {
            return L10n.tr("正在更新家庭配对码…", "Updating the Home pairing code…")
        }
        return switch bridge.status {
        case .stopped: L10n.tr("已关闭", "Off")
        case .waitingForDevices: L10n.tr("等待设备导入或连接", "Waiting for devices to be imported or connected")
        case .starting: L10n.tr("正在启动…", "Starting…")
        case .running:
            if bridge.isPaired {
                L10n.tr("桥接已配对 · \(bridge.exposedDeviceCount) 个配件", "Bridge paired · \(bridge.exposedDeviceCount) \(bridge.exposedDeviceCount == 1 ? "accessory" : "accessories")")
            } else if bridge.exposedDeviceCount == 0 {
                L10n.tr("尚未配对 · 暂无可桥接配件", "Not paired · No bridgeable accessories")
            } else {
                L10n.tr("尚未配对 · 请打开管理家庭设备", "Not paired · Open Manage Home Devices")
            }
        case .failed: L10n.tr("启动失败 · 请打开管理家庭设备", "Could not start · Open Manage Home Devices")
        }
    }

    var color: Color {
        if bridge.isResettingPairing || bridge.isRefreshingSetupCode { return .secondary }
        return switch bridge.status {
        case .running: .green
        case .failed: .orange
        default: .secondary
        }
    }
}

extension AppModel {
    var selectedHomeKitDeviceCount: Int {
        config.devices.filter { homeKitSupports($0) && isInHomeKit($0) }.count
    }

    var supportedHomeKitDeviceCount: Int {
        config.devices.filter { homeKitSupports($0) }.count
    }

    var hasPendingDeviceSpecs: Bool {
        config.devices.contains { devices.snapshots[$0.did] == nil }
    }

    var skippedBluetoothOrSubdeviceCount: Int {
        config.skipped.filter {
            ["bluetooth", "bluetoothMesh", "gatewaySubdevice"].contains(CloudTokenImport.diagnosticReasonCode(for: $0.reason))
        }.count
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 3)
            content
        }
    }
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ControlCenterPalette(scheme: scheme).subtle, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5) }
    }
}

private struct SettingsSymbol: View {
    let name: String
    init(_ name: String) { self.name = name }
    var body: some View {
        Image(systemName: name).font(.system(size: 18)).frame(width: 24).accessibilityHidden(true)
    }
}

private struct SettingsDivider: View {
    var body: some View { Divider().padding(.horizontal, 12) }
}

private struct SettingsToggleRow: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    var subtitle: String?
    var statusColor: Color?

    init(_ title: String, symbol: String, isOn: Binding<Bool>, subtitle: String? = nil, statusColor: Color? = nil) {
        self.title = title; self.symbol = symbol; self._isOn = isOn
        self.subtitle = subtitle; self.statusColor = statusColor
    }

    var body: some View {
        HStack(spacing: 10) {
            SettingsSymbol(symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    HStack(spacing: 5) {
                        if let statusColor { Circle().fill(statusColor).frame(width: 6, height: 6) }
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
    }
}

/// Sends or saves the diagnostic snapshot on explicit user click—never in the background.
private struct DiagnosticsExportRow: View {
    @ObservedObject var model: AppModel
    @Environment(\.panelPresented) private var panelPresented
    @State private var copiedCode: String?

    var body: some View {
        HStack(spacing: 10) {
            SettingsSymbol("stethoscope")
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.tr("诊断报告", "Diagnostic Report")).font(.system(size: 13))
                Text(L10n.tr("一键发送仅含设备型号与错误状态，不含设备名称、实时读数、token、IP 或配对信息；导出文件保存在本机。",
                             "Sending shares only device models and error codes—no device names, live readings, tokens, IPs or pairing keys. Export saves a local file."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                uploadStatusView
                savedFollowUpStatusView
                exportStatusView

                if model.diagnosticsUploadCooldownUntil != nil {
                    TimelineView(PanelTimelineSchedule(interval: 1, isActive: panelPresented)) { context in
                        actionButtons(cooldownRemaining: model.remainingDiagnosticsCooldownSeconds(at: context.date))
                    }
                    .padding(.top, 2)
                } else {
                    actionButtons(cooldownRemaining: 0)
                        .padding(.top, 2)
                }

                savedFollowUpActionsView

                HStack(spacing: 12) {
                    if case .exported(let url) = model.diagnosticsExport {
                        Button(L10n.tr("在访达中显示", "Show in Finder")) { DiagnosticReport.reveal(url) }
                    }
                    Button(L10n.tr("用邮件发送", "Send by Email")) { model.emailDiagnostics() }
                        .disabled(model.isBusyWithDiagnostics)
                }
                .buttonStyle(.link).font(.system(size: 11))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
    }

    @ViewBuilder
    private func actionButtons(cooldownRemaining: Int) -> some View {
        let onCooldown = cooldownRemaining > 0
        HStack(spacing: 8) {
            switch model.diagnosticsUpload {
            case .sending:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在读取并发送…", "Reading & sending…"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            case .sent(let receipt):
                Button(copiedCode == receipt.code ? L10n.tr("已复制", "Copied") : L10n.tr("复制诊断码", "Copy Code")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(receipt.code, forType: .string)
                    copiedCode = receipt.code
                }
                .buttonStyle(.borderedProminent).controlSize(.small)

                Button(onCooldown ? L10n.tr("重新发送 (\(cooldownRemaining)s)", "Send Again (\(cooldownRemaining)s)") : L10n.tr("重新发送", "Send Again")) {
                    copiedCode = nil
                    model.sendDiagnostics()
                }
                .monospacedDigit()
                .controlSize(.small)
                .disabled(model.isBusyWithDiagnostics || onCooldown)
            case .idle, .failed:
                Button(onCooldown ? L10n.tr("发送诊断 (\(cooldownRemaining)s)", "Send Report (\(cooldownRemaining)s)") : L10n.tr("发送诊断", "Send Report")) {
                    copiedCode = nil
                    model.sendDiagnostics()
                }
                .monospacedDigit()
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(model.isBusyWithDiagnostics || onCooldown)
            }

            if model.diagnosticsExport == .collecting {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在导出…", "Exporting…"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            } else {
                Button(L10n.tr("导出", "Export")) { model.exportDiagnostics() }
                    .controlSize(.small)
                    .disabled(model.isBusyWithDiagnostics)
            }
        }
    }

    @ViewBuilder
    private var uploadStatusView: some View {
        switch model.diagnosticsUpload {
        case .idle, .sending:
            EmptyView()
        case .sent(let receipt):
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                    HStack(spacing: 0) {
                        Text(L10n.tr("已发送 · 诊断码 ", "Sent · Code "))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(receipt.code)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .textSelection(.enabled)
                }
                if let parent = receipt.parentCode {
                    Text(L10n.tr("已关联上次诊断码 \(parent) 供更新前后对比。", "Linked to previous code \(parent) for before/after comparison."))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                } else {
                    Text(L10n.tr("反馈问题时请附上该诊断码。", "Include this code when reporting your issue."))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text(L10n.tr("发送失败：\(message)", "Could not send: \(message)"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var savedFollowUpStatusView: some View {
        if case .sent = model.diagnosticsUpload {
            EmptyView()
        } else if let record = model.savedDiagnosticRecord {
            let updated = model.hasUpdatedSinceSavedDiagnostic
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(updated ? Color.accentColor : Color.secondary)
                        .frame(width: 6, height: 6)
                    HStack(spacing: 4) {
                        Text(updated
                            ? L10n.tr("上次诊断（已更新，可复检）", "Previous report (updated)")
                            : L10n.tr("上次诊断", "Previous report"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(record.code)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if case .verified(let check) = model.diagnosticFollowUpActivity {
                    Text(check.summaryText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(check.verdict == .looksResolved ? .green : (check.verdict == .improved ? Color.accentColor : .secondary))
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .failed(let message) = model.diagnosticFollowUpActivity {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var savedFollowUpActionsView: some View {
        if let record = model.savedDiagnosticRecord {
            let onCooldown = model.remainingDiagnosticsCooldownSeconds() > 0
            HStack(spacing: 10) {
                if case .sent = model.diagnosticsUpload {
                    EmptyView()
                } else {
                    Button(copiedCode == record.code ? L10n.tr("已复制", "Copied") : L10n.tr("复制上次诊断码", "Copy Previous Code")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(record.code, forType: .string)
                        copiedCode = record.code
                    }
                }
                Button(L10n.tr("本地复检", "Local Check")) {
                    model.verifySavedDiagnosticFix()
                }
                .disabled(model.isBusyWithDiagnostics)

                if case .verified(let check) = model.diagnosticFollowUpActivity,
                   check.verdict == .looksResolved {
                    Button(L10n.tr("已解决 · 清除", "Resolved · Clear")) {
                        model.confirmSavedDiagnosticResolved()
                    }
                    .disabled(model.isBusyWithDiagnostics)
                } else {
                    Button(L10n.tr("关联此码重发", "Send Follow-up")) {
                        copiedCode = nil
                        model.sendDiagnostics(followUpParentCode: record.code)
                    }
                    .disabled(model.isBusyWithDiagnostics || onCooldown)

                    Button(L10n.tr("清除记录", "Clear")) {
                        model.dismissSavedDiagnosticRecord()
                    }
                    .disabled(model.isBusyWithDiagnostics)
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
        }
    }

    @ViewBuilder
    private var exportStatusView: some View {
        switch model.diagnosticsExport {
        case .idle, .collecting:
            EmptyView()
        case .exported(let url):
            Text(L10n.tr("已保存 \(url.lastPathComponent)", "Saved \(url.lastPathComponent)"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text(L10n.tr("导出失败：\(message)", "Could not export: \(message)"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsNavigationRow: View {
    let title: String
    let symbol: String
    var value: String?
    let action: () -> Void

    init(_ title: String, symbol: String, value: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.value = value; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SettingsSymbol(symbol)
                Text(title).font(.system(size: 13))
                Spacer(minLength: 4)
                if let value { Text(value).font(.system(size: 12)).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(SettingsNavigationButtonStyle())
    }
}

private struct SettingsNavigationButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.07 : hovering ? 0.025 : 0))
                    .padding(.horizontal, 6).padding(.vertical, 3)
            }
            .onHover { hovering = $0 }
    }
}
