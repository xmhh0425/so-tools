# Laver WiFi Guard

连接 WiFi `ZYQ` 时，阻止 Chrome `AI / Profile 1`（`laver.russia@gmail.com`）的新网页请求；确认连接其他 WiFi 后恢复。保留现有页面与登录状态。

本组件由 so-tools 维护，本目录是源码与配置的唯一来源。`~/AI/chrome_extensions/laver-wifi-guard` 是部署目录，避免直接在那里修改业务代码。该功能依赖 declarativeNetRequest 和 Native Messaging，不能用普通 content script 或 Tampermonkey 脚本等价替代。

## 工作方式

- Manifest V3 扩展默认启用静态阻断规则。辅助程序确认是其他 WiFi 后，增加本次浏览器会话中的临时放行规则。
- Swift 菜单栏应用使用 CoreWLAN 读取实际 SSID，通过 CoreLocation 处理 macOS 定位授权。
- 菜单栏应用约每 2 秒复核并原子更新本机状态文件，同时监听 SSID、链路、电源和休眠唤醒事件。
- Native Messaging 桥接进程每秒读取状态并发送给 Chrome；状态超过 8 秒未更新即视为未知。
- 扩展接收消息后串行更新规则，校验 SSID 和消息顺序；消息通道中断、状态未知或响应过期时撤销临时放行。
- 允许状态不跨浏览器重启保存。隐身窗口需在扩展详情单独开启；首次部署已为目标资料开启该选项。
- 状态通信全部在本机进行，不依赖远程服务器或系统代理。

## 部署位置

| 内容 | 本机位置 |
|---|---|
| 菜单栏应用、消息桥接程序 | `~/Applications/Chrome WiFi Guard.app` |
| 已加载的扩展 | `~/AI/chrome_extensions/laver-wifi-guard/` |
| WiFi 状态 | `~/Library/Application Support/Chrome WiFi Guard/status.json` |
| 部署策略副本 | `~/Library/Application Support/Chrome WiFi Guard/policy.json` |
| Native Messaging 注册 | `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.local.chrome_wifi_guard.json` |
| 登录启动项 | `~/Library/LaunchAgents/com.local.chrome-wifi-guard.plist` |

扩展 ID：`lphkbhcknlidbkacphibjmdpmleccilj`。应用 bundle ID：`com.local.chrome-wifi-guard`。

启动项通过 `open -g` 启动菜单栏应用后正常退出，因此 `launchctl print` 中该启动项的 `state = not running` 和 `last exit code = 0` 不代表应用没有运行。以实际进程、状态文件更新时间和扩展弹窗为准。Chrome 的消息桥接进程也会在应用未运行时尝试启动它。

## 构建与安装

在本仓库根目录执行：

```bash
make build-wifi
python3 chrome-wifi-guard/manage.py install
python3 chrome-wifi-guard/manage.py status
```

本组件已接入全项目 `make build` / `make check`。也可继续使用独立构建命令 `python3 chrome-wifi-guard/manage.py build`。

构建需要 macOS 的 Swift / Xcode 工具链，运行无需 Python 或 Node。安装脚本会核对 `Profile 1` 是否仍为策略中的账号，再部署应用、扩展、消息注册及用户启动项。它不会修改 Chrome Preferences / Secure Preferences，也不会自动向其他 profile 加载扩展。

首次安装还需：

1. 打开 Chrome WiFi Guard，在其设置窗口允许读取 WiFi 名称。macOS 使用定位权限管理该能力。
2. 在 `AI` 资料的 `chrome://extensions/` 开启开发者模式，加载 `~/AI/chrome_extensions/laver-wifi-guard/`。
3. 在该扩展的详情中开启无痕模式运行选项；核对工具栏弹窗显示实际 SSID 和联网状态。

本机当前已完成以上步骤。以后调整 `policy.json` 或代码后，按“修改本目录 → build → install → 在目标资料的扩展详情重新加载 → 核实弹窗和请求行为”的顺序更新。

`extension/public-key.txt` 用于保持扩展 ID 稳定，不要在常规更新时重新生成。应用使用本机 ad hoc 签名和固定标识；系统升级或重新签名后仍应核对定位授权是否有效。

## 运行与排查

点击 Chrome 工具栏中的 Laver WiFi Guard：

- “允许网页联网”：规则已放行，并已确认是其他 WiFi。
- “已阻止新请求”：当前为 `ZYQ`，或者 WiFi 尚未确认；具体原因在下一行显示。
- “需要检查”：规则更新发生错误，不能按普通联网状态判断。

点击“重新检测”会先撤销临时放行再复核状态。点击“辅助程序设置”可打开权限窗口。菜单栏的“WiFi 通 / WiFi 停”反映辅助程序检测结果；Chrome 扩展弹窗才反映目标资料已应用的请求规则。

读不到 SSID、定位权限失效、没有 WiFi、只接有线网络时，默认阻断。若同时存在有线网络和 `ZYQ` WiFi，仍应阻断。

退出辅助程序后，消息桥接会读取其写入的未知状态；异常退出或挂死则在状态过期后阻断。扩展执行环境本身若挂死，已有 session allow 无法保证立即撤销。禁用或移除扩展也会解除其控制。

停用自动启动和本机消息注册：

```bash
python3 chrome-wifi-guard/manage.py uninstall
```

此命令保留应用、扩展文件和状态文件。**只停用辅助程序会让仍启用的扩展保持阻断**；要恢复该资料的普通联网行为，应在 Chrome 扩展详情停用或移除 Laver WiFi Guard。

## 已验证范围与限制

2026-12-30：

- 5 项 JavaScript 测试通过，覆盖无效状态、受限 SSID 优先、并发更新和规则失败处理。
- 8 项真实 Native Messaging 程序测试通过，覆盖状态过期、空 SSID、无效数据、受限 SSID 和关闭通道。
- 隔离的 Chrome 159.0.8154.113 中，新导航、fetch、网页 Service Worker fetch、新 WebSocket、恢复联网、状态过期和权限丢失后的阻断，以及其他 profile 不受影响，均验证通过。被测阻断请求未到达本机测试服务。
- Chrome for Testing 148.0.7778.167 中，以上检查以及浏览器重启后不继承临时放行，均验证通过。Chrome 159 测试使用的 CDP 加载器是临时加载，不用于宣称已验证正式安装的重启持久性。
- 本机菜单栏应用已获定位授权，实际读取 `Xiaomi 15`；正式目标 profile 的扩展弹窗显示同一 SSID、允许联网和已允许无痕运行。磁盘注册信息显示仅目标 profile 安装本扩展。

仍需在实际连接 `ZYQ` 时做一次现场切换验收。未重启用户当前的 Chrome，也未切换用户的 WiFi 或强制休眠；正式资料的重启、唤醒和无痕窗口内实际阻断仍需另测。

已经实验证明：**已有 WebSocket 在安装阻断规则后仍可收发消息**。已有下载、其他长连接、WebRTC、DNS / 预连接及 Chrome 内部通信不作完整覆盖承诺。切网发现和规则更新也有处理延迟。因此本功能是网页新请求控制，不是系统防火墙或零网络包保证。

## 运行验证

生产运行无第三方库依赖。浏览器联动测试使用本机已安装的 Python Playwright 和 websockets；测试通过临时用户目录和回环服务执行，不登录用户账号，不修改正式 profile。

```bash
make test-wifi
make test-integration
# 或使用原有组件入口：
node --test chrome-wifi-guard/tests/guard.test.mjs
python3 -m unittest discover -s chrome-wifi-guard/tests -p 'test_native.py' -v
python3 chrome-wifi-guard/tests/integration.py
python3 chrome-wifi-guard/tests/integration.py --browser '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
```

测试浏览器的默认路径位于 `tests/integration.py`，本机版本变更时可传 `--browser`。结果写入被忽略的 `.build/integration-results-<版本>.json`。当前 Chrome 中无需启用 unsafe extension debugging；该参数仅用于隔离测试浏览器。

设计依据、原型结果和已知边界见 [可行性分析](docs/feasibility.md)。
