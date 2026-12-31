# So Tools Chrome 扩展

在目标 Chrome 资料中，连接内置受限 WiFi `ZYQ` 或用户添加的受限网络时阻止新网页请求。确认连接其他 WiFi 后恢复。

本组件由 so-tools 维护，本目录是源码与配置的唯一来源。`~/Library/Application Support/So Tools/Extension` 是部署目录，避免直接在那里修改业务代码。该功能依赖 declarativeNetRequest 和 Native Messaging，不能用普通 content script 或 Tampermonkey 脚本等价替代。

## 工作方式

- Manifest V3 扩展默认启用静态阻断规则。So Tools 确认是其他 WiFi 后，增加本次浏览器会话中的临时放行规则。
- Swift 菜单栏应用使用 CoreWLAN 读取实际 SSID，通过 CoreLocation 处理 macOS 定位授权。
- 菜单栏应用约每 2 秒复核并原子更新本机状态文件，同时监听 SSID、链路、电源和休眠唤醒事件。
- Native Messaging 桥接进程每秒读取状态并发送给 Chrome；状态超过 8 秒未更新即视为未知。
- 扩展接收消息后串行更新规则，校验 SSID 和消息顺序；消息通道中断、状态未知或响应过期时撤销临时放行。
- 网络保护总开关和临时暂停状态保存在 So Tools 的共享状态目录中。可在 App 或扩展弹窗中关闭保护、暂停 15 分钟、暂停 1 小时，或暂停至 Chrome 重启，两个入口会同步显示。
- 暂停到期或 Chrome 重启后，保护自动恢复。暂停期间扩展允许当前资料的新网页请求，App 仍持续读取 WiFi 状态。
- 允许状态不跨浏览器重启保存。隐身窗口需在扩展详情单独开启。
- 状态通信全部在本机进行，不依赖远程服务器或系统代理。

## 部署位置

| 内容 | 本机位置 |
|---|---|
| 菜单栏应用、消息桥接程序 | `~/Applications/So Tools.app` |
| 扩展部署目录 | `~/Library/Application Support/So Tools/Extension/` |
| WiFi 状态 | `~/Library/Application Support/So Tools/status.json` |
| 部署策略副本 | `~/Applications/So Tools.app/Contents/Resources/policy.json` |
| Native Messaging 注册 | `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.local.chrome_wifi_guard.json` |
| 登录启动项 | `~/Library/LaunchAgents/com.local.chrome-wifi-guard.plist` |

扩展 ID：`lphkbhcknlidbkacphibjmdpmleccilj`。应用 bundle ID：`com.local.chrome-wifi-guard`。

启动项通过 `open -g` 启动菜单栏应用后正常退出，因此 `launchctl print` 中该启动项的 `state = not running` 和 `last exit code = 0` 不代表应用没有运行。以实际进程、状态文件更新时间和扩展弹窗为准。Chrome 的消息桥接进程也会在应用未运行时尝试启动它。

## 构建与安装

在仓库根目录执行 `make install`，按[安装说明](../README.md)在指定 Chrome 资料中加载或重新加载扩展。用 `make status` 检查应用和本机注册，再从扩展弹窗核实已应用的规则及无痕权限。

`extension/public-key.txt` 用于保持扩展 ID 稳定，不要在常规更新时重新生成。应用使用本机 ad hoc 签名和固定标识；系统升级或重新签名后仍应核对定位授权是否有效。

## 运行与排查

点击 Chrome 工具栏中的 So Tools：

- “允许网页联网”：规则已放行，并已确认是其他 WiFi。
- “已阻止新请求”：当前为受限网络，或者 WiFi 尚未确认；具体原因在下一行显示。
- “需要检查”：规则更新发生错误，不能按普通联网状态判断。

点击“重新检测”可复核状态，点击“打开网络设置”可查看定位授权和受限网络。菜单栏展示扩展最近确认的规则。

读不到 SSID、定位权限失效、没有 WiFi、只接有线网络时，默认阻断。若同时存在有线网络和 `ZYQ` WiFi，仍应阻断。

退出 So Tools 后，消息桥接会读取其写入的未知状态；异常退出或挂死则在状态过期后阻断。扩展执行环境本身若挂死，已有 session allow 无法保证立即撤销。禁用或移除扩展也会解除其控制。

停用时先在 Chrome 移除或停用扩展，再执行 `make uninstall` 取消自动启动和本机消息注册。命令保留应用、扩展文件和状态文件。

## 验证范围与限制

隔离测试覆盖新导航、fetch、网页 Service Worker、新 WebSocket、恢复联网、状态过期、权限丢失和其他资料隔离。实际切换 WiFi、休眠唤醒和无痕窗口需要在目标环境另行验证。

已经实验证明：**已有 WebSocket 在安装阻断规则后仍可收发消息**。已有下载、其他长连接、WebRTC、DNS / 预连接及 Chrome 内部通信不作完整覆盖承诺。切网发现和规则更新也有处理延迟。因此本功能是网页新请求控制，不是系统防火墙或零网络包保证。

## 运行验证

生产运行无第三方库依赖。浏览器联动测试使用本机已安装的 Python Playwright 和 websockets；测试通过临时用户目录和回环服务执行，不登录用户账号，不修改正式 profile。

```bash
make test-wifi
make test-integration
# 或使用原有组件入口：
node --test ChromeExtension/tests/guard.test.mjs
python3 -m unittest discover -s ChromeExtension/tests -p 'test_native.py' -v
python3 ChromeExtension/tests/integration.py
python3 ChromeExtension/tests/integration.py --browser '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
```

测试浏览器的默认路径位于 `tests/integration.py`，本机版本变更时可传 `--browser`。结果写入仓库根目录下被忽略的 `.build/integration-results-<版本>.json`。当前 Chrome 中无需启用 unsafe extension debugging；该参数仅用于隔离测试浏览器。

设计依据、原型结果和已知边界见 [可行性分析](docs/feasibility.md)。
