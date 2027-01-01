# Matter 桥接进程

由 App 启动的 Node.js 子进程，用 [matter.js](https://github.com/project-chip/matter.js) 处理配对、安全会话、订阅和持久化。设备读写全部经匿名管道交给 App 的 `DeviceController`：子进程不接触米家 token、主机地址或设备清单，也不自行访问设备。

设计依据和各类设备的映射边界见 [技术说明](../docs/extensions/design-notes.md)。

## 使用

1. 用 `scripts/extensions/build.sh` 打包。`swift run MijiaLANApp` 不含 Matter 运行时。
2. App 中打开「设置 → 扩展」，启用 Matter 并选择要发布的设备。
3. 在 Aqara Home、Apple「家庭」等平台添加 Matter 设备，扫描页面上的二维码。第二个平台请从已配对的平台共享，获取新的配对码。

同一设备同时通过 HomeKit 和 Matter 加入 Apple「家庭」会出现重复配件。桥接使用开发用 Vendor ID `0xfff1`，没有 Matter 产品认证，平台可能提示未认证。

## 网络与存储

- Matter 使用 UDP 5540，mDNS 使用 UDP 5353；Mac 与控制器所在局域网需允许多播和 IPv6。
- 配对数据在 `~/Library/Application Support/MijiaLAN/Matter/`，包含密钥，不要上传或删除。排查离线时用「重新连接」，它会保留配对。
- 协议日志在 `~/Library/Application Support/MijiaLAN/Diagnostics/matter-events.jsonl`，上限约 16 MiB。设备只以本地编号出现，不记录名称、地址、密钥和配对码。

## 管道协议

每行一个 JSON。子进程发请求，App 应答：

```json
{"id":1,"method":"snapshot"}
{"id":1,"devices":[{"did":"123","name":"台灯","kind":"light","reachable":true,"on":false}]}
{"id":2,"method":"set","did":"123","on":true}
{"id":2,"devices":[{"did":"123","name":"台灯","kind":"light","reachable":true,"on":true}]}
```

没有可信读数时省略对应值，并把 `reachable` 设为 `false`。失败返回 `{"id":2,"error":"..."}`，对应的 Matter 命令随之失败。管道关闭时子进程退出。

## 测试

```sh
npm ci
npm test
```

测试启动真实的 matter.js 服务端和模拟控制器，设备、网络和存储都是模拟的，不占用 5540 端口。它们不能代替在真实平台上的验收。
