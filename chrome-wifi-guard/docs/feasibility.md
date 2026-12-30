# Chrome 指定 profile 按 WiFi 限制联网：可行性分析

日期：2026-12-30。状态：第一版已实现并部署到目标资料；实际 `ZYQ` 切换仍待现场验收。本文主体保留分析阶段的依据，实施结果见下文。

源码、策略、测试和本文已于 2026-12-30 从 ai-fleet 迁入 so-tools 的 `chrome-wifi-guard/` 组件。

## 实施结果（2026-12-30）

源码、构建安装工具和验证说明见 [组件维护说明](../README.md)。第一版采用保留页面、控制新请求的模式，没有实现会丢失页面状态的自动暂停页。

本机菜单栏辅助程序已获定位授权，可持续读到实际 SSID `Xiaomi 15`。正式扩展已通过 Chrome 原生界面加载到 `AI / Profile 1`，ID 为 `lphkbhcknlidbkacphibjmdpmleccilj`，无痕运行选项已开启。扩展弹窗实际显示当前 WiFi `Xiaomi 15`、允许网页联网、受限制 WiFi `ZYQ`。磁盘注册信息核实其余四个 profile 未安装本扩展。

5 项 JavaScript 测试和 8 项真实 Native Messaging 程序测试通过。隔离的 Chrome 159 中，新请求阻断、恢复、权限丢失、状态过期和独立 profile 不受影响均验证通过；Chrome for Testing 148 还验证了重启后 session allow 清空。Chrome 159 的 CDP 临时测试加载不会跨会话保留扩展，因此没有把这一加载方式当作正式安装的重启验收。

未重启用户当前 Chrome、切换 WiFi 或强制休眠。实际连接 `ZYQ`、正式资料重启 / 唤醒及无痕窗口内阻断仍需另测。已有 WebSocket 继续通信的已知限制保持不变。

## 目标与结论

目标是在本机连接 WiFi `ZYQ` 时限制 Chrome 的 `AI / Profile 1`，账号为 `laver.russia@gmail.com`；连接其他 WiFi 时恢复。保留现有 Chrome 和 profile。

结论：定制扩展配合本机 WiFi 辅助程序，可以实现指定 profile 内普通网页请求的自动拦截。核心请求规则已通过临时实验验证。它不能保证该 profile 对应的全部网络活动在切换 WiFi 的瞬间立即停止。

需要明确区分两个目标：

- 网页联网限制：新导航、资源请求、网页 fetch/XHR、网页 Service Worker 的 fetch、新连接握手等。可作为本方案的实施与验收范围。
- 全部网络流量隔离：包括已建立连接、正在进行的请求、浏览器内部通信、其他协议以及切换瞬间。扩展无法提供完整保证。

原始要求中的“任何网络请求都不发送”，仍然超出本方案可以保证的范围，不能因为增加增强措施就宣称已经达成。

## 本机现场核对

- macOS：26.3，构建 25D125。
- 现有 Google Chrome：159.0.8154.113。
- 目标 profile：`Profile 1`，显示名称 `AI`，账号 `laver.russia@gmail.com`。
- 当前 profile 的 Preferences / Secure Preferences 中未发现已保存的 proxy 设置；这不等于排除了所有运行时控制来源。
- 本机系统代理查询未显示 HTTP / HTTPS / SOCKS 代理项；扩展设计不依赖修改系统代理。
- 目标 profile 中已有本地加载的 Manifest V3 扩展“MiMo Credits → 人民币”；其 manifest 没有请求拦截、代理或 Native Messaging 权限，未发现直接权限冲突。
- Xcode、Swift、CoreWLAN 和 CoreLocation SDK 可用。

WiFi 的命令行输出存在隐私隐藏：`networksetup` 返回未关联网络，而 `ipconfig getsummary en0` 同时显示接口为 WiFi、链路有效、SSID 为隐藏值。因此不能用前一条命令的输出判断本机未连接 WiFi，更不能据此放行。

另用 Swift 做了不申请新权限的临时探测：

```text
location_authorization_raw:0
location_services_enabled:true
wifi_interface:en0 power:true ssid:nil
monitor_registration:2:ok
monitor_registration:5:ok
monitor_registration:1:ok
```

这些结果证明未授权的探测程序当前拿不到 SSID，并且 SSID / 链路 / 电源事件的注册 API 可调用。尚未证明授权后真实 SSID 的读取、实际切网回调以及由 Chrome 启动时的授权归属。

本机 CoreWLAN SDK 的 `CWInterface.h` 明确要求开启定位服务并授权调用应用，才能获得 SSID。实现不能假设普通 shell 脚本或裸命令行程序可以稳定读取名称。

## 推荐结构

扩展只在目标 profile 加载。本机小应用读取 WiFi 状态，通过 Native Messaging 与扩展交换状态；如授权归属需要，可由同一套应用中的消息桥接进程转交状态。

Chrome 扩展负责安装请求规则、展示状态和处理可选的页面暂停。本机应用负责定位授权、WiFi 检测、切网通知、唤醒后的复核以及消息通道健康状态。

状态通信可全部在本机完成。Native Messaging 使用进程标准输入 / 输出，无需为状态通信开 HTTP 服务，也无需远程服务器。

Native Messaging 使用长连接；Chrome 官方说明此连接可保持扩展 Service Worker 运行。这有助于及时接收状态，不构成对崩溃、挂死和休眠的实时保证。

读取 SSID 的程序需要稳定的应用身份和授权流程。扩展需要固定 ID，Native Messaging 的 allowed_origins 只允许该扩展 ID。升级后需要验证通信和授权是否仍有效。

## 请求规则设计

采用 Manifest V3 的 declarativeNetRequest。普通 MV3 扩展不能依赖已被限制的 webRequestBlocking，逐个请求暂停并同步等待本机 WiFi 查询。

建议采用以下结构：

1. 扩展包自带、默认启用的静态阻断规则。
2. 辅助程序确认 WiFi 为已知的非 `ZYQ` 网络后，添加本次浏览器会话中的高优先级 allow 规则。
3. 检测到 `ZYQ` 或未知状态时，移除本扩展的临时 allow 规则。
4. allow 使用 session rules，不使用跨浏览器重启持久化的 dynamic rules，避免重启后继承上次的放行。

Chrome 官方说明 session rules 在浏览器关闭及扩展更新时清空；临时实验验证了正常关闭再启动后的清空行为。

必须明确指定需要拦截的 resourceTypes，包括 main_frame。官方文档说明不指定资源类型时，默认范围不包含 main_frame，容易出现子资源被拦而页面主请求仍然放行的实现错误。

规则应覆盖主框架、子框架、脚本、样式、图片、字体、媒体、fetch/XHR、ping、WebSocket、WebTransport 等受支持类型，不按 tabId 限定主拦截规则，以免遗漏不依附具体标签页的网页后台请求。

阻断前置于请求发送，不能依靠响应头到达后的判断。允许规则只取消本扩展自己的阻断效果，不能承诺解除其他扩展施加的限制。

核心 block / allow 规则使用 declarativeNetRequest 权限即可；原型未申请全站页面读取权限。正式版另外需要 nativeMessaging；保存本机设置可使用 storage。页面暂停和隐私设置增强功能再按实际需要增加权限。

## 状态与异常处理

| 状态 | 推荐行为 |
|---|---|
| 确认当前 WiFi 为 ZYQ | 移除临时放行，保持阻断 |
| 确认当前 WiFi 为其他名称 | 添加本次会话放行 |
| 刚启动、检测中、定位未授权 | 阻断并展示具体原因 |
| SSID 为 nil、辅助程序断开、消息超时 | 尝试移除放行，保持或恢复阻断 |
| 休眠唤醒、链路变化 | 尽快进入检测中并重新判断 |

判断依据是实际 WiFi 接口的 SSID，不是公网 IP、默认路由或 VPN 出口。按照原始语义，即使同时接有线网络，只要连接了 `ZYQ` 也应阻断。

没有 WiFi 而使用有线网络时，默认按未知状态阻断；是否允许此场景应作为显式设置确定，不能把未知自动视为安全。

检测以事件驱动为主，以低频复核补充。状态更新使用递增版本和串行处理，避免旧的“允许”结果在新的“阻断”结果之后完成并错误覆盖。界面应在规则更新成功后再显示已阻断。

“默认阻断”有边界：session allow 没有自动到期时间。如果扩展执行环境异常挂死，已经安装的放行规则可能继续有效；程序无法保证立即执行撤销。Native Messaging 断开后的撤销也依赖扩展成功处理事件。因此不能宣称所有故障都立即转为断网。

## 临时实验结果

实验使用本机已有的 Google Chrome for Testing 148.0.7778.167，在全新临时用户数据目录中加载最小 MV3 扩展。测试端点全部为本机回环 HTTP / WebSocket 服务，没有登录任何用户账号。测试浏览器已退出，未安装到现有 Chrome。

这个版本与现有 Chrome 159 不同；以下是核心机制实验结果，不是目标版本或实际 WiFi 切换的最终验收。

| 实验 | 实际结果 |
|---|---|
| 扩展加载完成、无临时放行时访问网页 | ERR_BLOCKED_BY_CLIENT |
| 添加 session allow 后发起 HTTP 请求 | 返回 200 |
| 移除 allow 后在已打开网页发起 fetch | 请求失败，测试服务未收到对应请求 |
| 同状态下由网页 Service Worker 发起 fetch | 请求失败，测试服务未收到对应请求 |
| 同状态下新建 WebSocket | 握手失败 |
| 同状态下打开新网页 | ERR_BLOCKED_BY_CLIENT |
| 阻断前已建立的 WebSocket 再发送消息 | 服务器仍然收到，客户端也收到回声 |
| 重新添加 allow 后发起 HTTP 请求 | 返回 200 |
| 正常关闭前的 session rules 数量 | 1 |
| 同一临时用户目录再次启动后的数量 | 0 |
| 再次启动后访问网页 | ERR_BLOCKED_BY_CLIENT |

HTTP 服务实际收到的路径只有 /app、/favicon.ico、/probe/allowed、/sw.js、/probe/reallowed。所有被测阻断路径均未到达 HTTP 服务。WebSocket 服务实际收到 before-block 和 after-block 两条消息。

尚未验证 TLS、HTTP/2、HTTP/3、真实网站、实际网络切换、目标 Chrome 159 的会话恢复时序、Chrome 崩溃恢复、休眠唤醒、权限变化、隐身模式和后台长时间运行。

## 使用模式与增强措施

可提供两个明确的模式：

- 保留页面：只阻止规则生效后的新请求。页面状态保留，但已有长连接可能继续通信。
- 暂停页面：阻断时记录网页 URL，把联网标签切换到扩展自带的本地暂停页，以卸载原页面并减少继续通信；恢复后由用户选择重新打开。

暂停模式不是冻结浏览器进程，也不能保留完整页面内存。未提交表单、编辑内容、滚动位置和进行中的任务可能丢失，恢复 URL 不等于恢复现场。浏览器内部页面不应无差别替换。

页面卸载不等于终止所有下载、Service Worker 活动和浏览器内部通信。这个增强模式尚未做原型验证，不能承诺已经解决全部长连接问题。

还可按需限制网络预测与 WebRTC 非代理 UDP，但这些也是收紧范围的措施。Chrome 官方明确说明，关闭 networkPredictionEnabled 不影响网页主动发起的 preconnect 和 DNS prefetch，不能以此证明没有额外网络包。

隐身窗口默认不运行普通扩展，需要显式启用并另测。扩展被停用、删除或没有加载的 profile 不受此规则控制。

Chrome 内部同步和其他受保护通信不作为完整覆盖承诺。页面显示缓存或离线内容不代表发出了网络请求，验收必须观察请求是否实际到达服务端。

## 建议实施顺序与验收

1. 先完成本机小应用的定位授权、真实 SSID 读取，以及切网 / 唤醒后的回调验证。尤其验证由 Chrome 触发或桥接时仍能正确读取，先解决当前最大的未验证依赖。
2. 在目标 Chrome 159 的临时 profile 中安装扩展原型，重复请求拦截实验，补测启动恢复页面、长连接、权限丢失和状态异常。
3. 根据是否接受页面状态丢失，确定是否启用暂停模式；对增强功能单独验收。
4. 再只在 AI / Profile 1 中加载；核实其他四个 profile 仍正常，目标账号登录态与页面功能符合预期。

最终验收包括：ZYQ 下请求确实没有到达被测服务；其他 WiFi 可恢复；未知状态不错误放行；辅助程序退出后显示并处理异常；重启和唤醒后重新识别；隐身模式符合所选策略；不把已知无法覆盖的流量算作已保护。实际切换延迟需要测量后报告，不预先承诺数值。

安装可以通过开发者模式加载本地扩展，不要求先上架 Chrome Web Store。常规使用不需要重装 Chrome、迁移账号或更改其他 profile 的网络设置。

## 依据

- [Chrome declarativeNetRequest](https://developer.chrome.com/docs/extensions/reference/api/declarativeNetRequest)：规则权限、静态 / 会话规则、优先级、资源类型和网页 Service Worker 行为。
- [Chrome Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)：本机通信、进程生命周期和允许的扩展 ID。
- [Chrome 扩展 Service Worker 生命周期](https://developer.chrome.com/docs/extensions/develop/concepts/service-workers/lifecycle)：Native Messaging 长连接的保活行为及其边界。
- [Chrome webRequest](https://developer.chrome.com/docs/extensions/reference/api/webRequest)：普通 MV3 的 blocking 限制、受保护请求和连接建立后流量的限制。
- [Chrome privacy](https://developer.chrome.com/docs/extensions/reference/api/privacy)：网络预测、网页 preconnect / DNS prefetch 和 WebRTC 策略的能力边界。
- [Chrome 扩展固定 ID](https://developer.chrome.com/docs/extensions/reference/manifest/key)。
- [Chrome 加载本地扩展](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world)。
- 本机 macOS SDK CoreWLAN / CoreLocation 头文件，以及上述 Swift 探测和隔离浏览器实验的现场输出。
