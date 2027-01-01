# 扩展：在上游之上加自己的功能

主体是上游 [iPocket-APP/MijiaLAN](https://github.com/iPocket-APP/MijiaLAN)，我们只维护扩展。两边各自更新，互相接触的地方只有下面列出的几十行。

## 我们的代码在哪

| 位置 | 内容 |
| --- | --- |
| `Sources/MijiaLAN/Extensions/` | 设备补丁：卷帘 `dooya.motor.dc1545` 排除 `2.5`，吸顶灯 `yeelink.light.ceiling20` 的主副灯、RGB 与日光/夜灯 |
| `Sources/MijiaLAN/Resources/Specs/dooya.motor.dc1545.json` | 核对过的卷帘规格（公开规格把“停止”写作 Pause，Matter 映射依赖这份） |
| `Sources/MijiaExtensions/` | Matter：设备映射、子进程管理、配对重置、协议日志 |
| `Sources/MijiaLANApp/Extensions/` | 扩展入口 `ExtensionHost`、设置页、卷帘和吸顶灯控件 |
| `MatterBridge/` | Matter 协议进程（Node.js） |
| `scripts/extensions/` | 打包、上游改动检查 |
| `Tests/MijiaExtensionsTests/` | 扩展测试，含 `2.5` 拦截和 Matter 设备身份对照 |

## 对上游文件的改动

`scripts/extensions/upstream_changes.txt` 列出允许改的文件和每个文件的行数上限，`scripts/extensions/check_upstream.sh` 负责检查，超出即失败。

| 上游文件 | 接入点 |
| --- | --- |
| `DeviceCapabilities.swift` | `DeviceSchema.load` 的结果先经过 `DevicePatches.schema`；控件、轮询、HomeKit 和 Matter 都由它派生 |
| `LANMiotAPI.swift` | 两个读取入口和一个写入入口在发包前再拦一次被排除的属性 |
| `LegacyMiio.swift` | 吸顶灯登记在上游的型号表中；`LegacyPatch` 补充附加读取名、读数修正和写入命令 |
| `AppModel.swift` | 创建 `ExtensionHost` |
| `PanelSession.swift`、`PanelView.swift`、`ControlCenterSettings.swift`、`DevSnapshot.swift` | 扩展页的路由、标题、内容和入口 |
| `ControlCenterDetail.swift`、`ControlCenterStyle.swift` | 个别型号换用我们的控件；卷帘卡片显示位置 |
| `Package.swift` | `MijiaExtensions` 及其测试目标；最低系统 macOS 15 |
| `build_app.sh` | 最低系统版本可由环境变量覆盖 |

HomeKit、轮询间隔、发现、离线判定全部使用上游实现，不做改动。

## 更新上游

```bash
git fetch upstream
git switch -c upstream-update
git merge upstream/main
scripts/extensions/check_upstream.sh
swift test --disable-keychain
npm --prefix MatterBridge test
```

- 不要再挑着搬上游的提交，始终合并整个版本。合并记录就是下次比较的起点。
- 若 `DevicePatchTests` 失败，说明上游改动绕开了卷帘或吸顶灯补丁，**修好前不要连接真实设备**。
- 若 `MatterLayoutTests` 失败，说明某台设备的 Matter 身份变了，平台中的房间、场景和自动化可能失效。应修正映射，不要直接改对照文件。

`upstream` 远端设为不拉取标签，避免和自己的标签混在一起：`git config remote.upstream.tagOpt --no-tags`。

## 增加新功能

1. 在 `Sources/MijiaExtensions/` 写逻辑，只依赖 `DeviceController` 等公开接口。
2. 在 `Sources/MijiaLANApp/Extensions/` 写一个实现 `AppExtension` 的类型（启动、停止、设置区块），加入 `ExtensionHost.extensions`。

不需要再改上游文件。个别型号的协议差异放进 `DevicePatches`，不要写进上游代码。

## 打包

```bash
scripts/extensions/build.sh            # build/extensions/MijiaLAN.app，用于替换正式版
scripts/extensions/build.sh --trial    # build/extensions/MijiaLAN Trial.app，独立标识，凭据与配对只在内存或临时目录
```

脚本先运行上游的 `build_app.sh`，再加入 Matter 运行时，并去掉上游的自动更新源和诊断上传地址。

### 签名

脚本默认使用本机的 Apple Development 证书，没有时退回临时签名并给出提示。

- 证书在 Xcode → 设置 → Accounts → Manage Certificates 里创建，免费 Apple ID 即可，一年到期后在同处续建。同一团队的编号不变，更新后不会再要求钥匙串授权。
- 自制证书没有用：钥匙串对没有团队编号的 App 按每次构建的哈希授权。
- 证书显示无效时，通常是缺少苹果的 WWDR G3 中间证书。
- 签名里带有 Apple ID 邮箱。要发给别人的包用 `MIJIALAN_SIGN_IDENTITY=- scripts/extensions/build.sh` 构建。

上游的 GitHub 工作流需要上游自己的构建机和发布密钥，在本仓库应停用，只用 `extensions.yml`。其中 Swift 测试暂时只能手动运行：GitHub 还没有 Xcode 27 的机器，旧编译器编译不过。推送前请在自己的 Mac 上跑 Swift 测试。

协议事实、设备映射和 Matter 结构的设计理由见 [技术说明](design-notes.md)。

第三方许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
