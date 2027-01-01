# 扩展的技术说明

记录不容易从代码看出的协议事实和设计理由。

## 卷帘 `dooya.motor.dc1545`

- **不读写 `2.5`（电机反向）。** 在固件 1.1.3 上，反复读取这个属性最终会返回 `-4004`；不含它的同类读取长时间正常。触发次数不固定，固件内部原因未知，因此在规格、读取和写入三处都排除。
- 其余属性与普通设备共用轮询、超时和离线判定，没有专用驱动。
- MIoT 位置 0 为全关、100 为全开；Matter 用万分之一表示，0 为全开、10000 为全关。换算为 `(100 - 原生值) × 100`。
- 位置写入成功只表示目标已设置，实际位置由之后的轮询更新。位置未知时不补造数值。

## 吸顶灯 `yeelink.light.ceiling20`

公开规格只有主灯，且缺少亮度所需的依赖。这里按旧 miIO 协议补全，`200.*` 是项目内的逻辑地址，不会作为 MIoT 属性发给设备。

| 逻辑属性 | 读取名 | 写入方法 |
|---|---|---|
| 主灯 2.1 电源 | `power` | `set_power ["on"/"off"]` |
| 主灯 2.2 亮度 1–100 | `bright`、`nl_br`、`active_mode` | `set_bright [整数]` |
| 主灯 2.3 色温 | `ct` | `set_ct_abx [K,"smooth",500]` |
| 主灯 2.4 模式（1 日光，2 夜灯） | `active_mode`（0/1） | `set_ps ["nightlight","off"/"on"]` |
| 副灯 200.201 电源 | `bg_power` | `bg_set_power ["on"/"off"]` |
| 副灯 200.202 亮度 1–100 | `bg_bright` | `bg_set_bright [整数]` |
| 副灯 200.204 RGB | `bg_rgb` | `bg_set_rgb [整数]` |

- 日光模式的亮度取 `bright`，夜灯取 `nl_br`；模式未知时亮度视为不可用，避免把另一模式的旧值当成当前值。
- 副灯没有开放色温：`bg_set_ct_abx` 会改变彩色灯条的颜色，回读也不能说明它有真正的白光。Matter 发来的色温会换算成 RGB 白点。
- 依据：[Yeelight 协议文档](https://www.yeelight.com/download/Yeelight_Inter-Operation_Spec.pdf)，以及 [hass-xiaomi-miot](https://github.com/al-one/hass-xiaomi-miot/blob/75bc74f67275bde6a8742b6638039819e10eaea5/custom_components/xiaomi_miot/core/miio2miot_specs.py) 的 ceiling20 映射（Apache-2.0）。

## Matter 能力映射

按 MIoT 服务的语义、类型、权限和范围生成，不根据设备名称猜测。

| 来源 | Matter | 边界 |
|---|---|---|
| 灯 | 开关、亮度、色温；ceiling20 副灯另有调色 | 灯光场景不映射 |
| 插座、通用主电源 | On/Off Plug-in Unit | 需要可读写的布尔主电源；平台可能显示为插座 |
| 风扇、空气净化器 | 开关、手动风速 | 净化器需支持 Favorite 模式和档位，调风速会切到该模式 |
| 加热服务 | 恒温器，仅加热/关闭 | 当前和目标温度都须声明为摄氏度；目标值按设备步长严格检查，不取近似值 |
| 卷帘 | Window Covering：位置、开、关、停 | 不含反向、校准和厂商模式 |
| 温度、湿度、光照、人体、接触 | 对应传感器 | 需要规格提供对应语义 |
| `xiaomi.pet_waterer.70m2` 的 2.10 | 缺水，只读 Boolean State | `true` 表示短缺；缓存过期、缺失或类型不符时不可达 |
| `xiaomi.feeder.pi2001` 的 2.6 | 缺粮，只读 Boolean State | 同上；不从故障、模式或 2.31 推断 |

- 没有主电源的设备，不会拿童锁、模式或喂食动作代替电源开关。
- 恒温器已经使用的温度属性，不再单独发布成温度传感器。
- Matter 读取只使用 App 的共享缓存，不触发额外的设备通信。

## 设备身份与分组

- 单功能设备：身份和功能在同一端点。
- 多功能设备：一个 Bridged Node 父端点承载名称、UniqueID 和可达性，各功能是它的子端点（Matter Device Library §2.5 的 Separate Endpoints）。父子混用不合规，也会让控制器判断错在线状态。
- 端点 ID 和 UniqueID 来自设备标识的哈希，端点编号由 matter.js 保存。改名或调整顺序不会改变身份。
- 已经采用分组布局的设备，即使只剩一个功能也保留父端点。
- 布局变化时会提升 `ConfigurationVersion`，让控制器重新读取结构。控制器可能仍使用旧缓存，所以应尽量避免改变已发布的布局；`MatterLayoutTests` 负责发现这种变化。
- 先更新子功能，再把父端点设为可达，避免设备先显示在线、读数仍是旧值。

## 功能名称

子端点通过 Fixed Label 和 Descriptor TagList 提供「加热电源」「照明」等名称。Aqara Home 目前不显示它们，仍用「插座」「开关」等通用名称；没有找到可以强制改名的标准字段。标签保留给支持它们的平台。

## 配对重置

- 只移动 `Matter/mijialan/`，保留 `commissioning.json`、设备选择和 HomeKit 配对。旧数据移到 `Matter/PairingBackups/`。
- 必须等旧进程确认退出才移动数据。新进程启动失败或配对码无效时，自动恢复旧数据。
- 平台里的旧条目需要在平台中自行移除。

## 读懂协议日志

`matter-events.jsonl` 中，一次状态更新依次经过：

| 事件 | 含义 |
|---|---|
| `snapshot`、`attributeInput` | App 缓存到达，以及换算前后的数值 |
| `attributeCommitted` | matter.js 已提交属性 |
| `reportQueued`、`reportSent` | 报告已排队、已交给网络 |
| `transportAck`、`statusAck` | 控制器确认收到 |
| `protocolFailure`、`subscriptionClosed` | 超时、出错或订阅结束 |

`statusAck` 只说明控制器收到了数据，不代表平台界面已经刷新。`messageBoundary=true` 的行才是一条实际报文，其余是它的属性明细。
