# 项目架构与维护入口

so-tools 在同一仓库维护 Claude Code 通知、状态栏和 Chrome WiFi 请求控制。根目录 `Makefile` 统一构建与验证；组件保留独立的运行入口。

## 运行链路

```mermaid
flowchart LR
    CC[Claude Code] -->|command hook| Bridge[notify-cc-tools.sh]
    CC -->|HTTP hook| Server[CC Tools HTTPServer]
    Bridge -->|HTTP POST| Server
    Server --> Coordinator[AppCoordinator]
    Coordinator --> Floating[浮窗 / 系统通知]
    Coordinator --> History[HistoryStore]
    CC -->|状态栏 JSON| Status[statusline.sh]
    Transcript[会话 transcript] --> Status
    WiFi[CoreWLAN / CoreLocation] --> Helper[Chrome WiFi Guard.app]
    Helper --> State[本机 status.json]
    State --> Native[Native Messaging 桥接]
    Native --> Extension[Chrome MV3 扩展]
    Extension --> Rules[目标资料的新网页请求规则]
```

CC Tools 使用 SwiftUI、AppKit 和 Network.framework，目标 macOS 14+。`CCToolsApp.swift` 中的 `AppCoordinator` 组织通知、配置观察及管理窗口；`HTTPParser` / `HTTPServer` 接收三个通知端点和 `UserPromptSubmit` 控制端点。菜单栏面板与管理窗口分别由 `StatusBarController` 和 `ManagementWindowController` 管理。

Chrome WiFi Guard 使用独立 bundle ID、定位授权和登录启动项，目标 macOS 13+。其 `native/main.swift` 根据启动参数作为菜单栏应用或 Native Messaging 进程运行；桥接进程读取辅助程序状态，不自行请求定位授权。扩展只控制加载它的 Chrome 资料。部署及协议边界见 [组件 README](../chrome-wifi-guard/README.md)。

## Claude Code 配置

`~/.claude/settings.json` 是实际运行配置。`SettingsManager` 承担桌面端读写、修复与通知 hook 的归属判断；`ConfigView` 调用相同的判断和合并函数维护编辑草稿，点击保存后落盘。

通知事件与路径固定对应：

| 事件 | HTTP 路径 |
|---|---|
| `Stop` | `/hook/stop` |
| `Notification` | `/hook/notification` |
| `StopFailure` | `/hook/stopfailure` |
| `UserPromptSubmit` | `/hook/userpromptsubmit` |

`UserPromptSubmit` 用于取消挂起的提醒并启动新一轮检测，不直接生成通知。`StopNotificationDebouncer` 与 `TranscriptWatcher` 负责延迟确认、去重和快速检测。

桌面端的对应关系集中在 `SettingsManager.managedSpecs`。健康检查同时支持指向本机对应路径的 HTTP hook，以及 `notify-cc-tools.sh` command hook；远端同名 HTTP 路径不计入本项目。

`fix-settings.sh` 提供无需启动 GUI 的修复入口。它与桌面端遵守相同的合并约定：优先保留已有 HTTP 通知 hook，补齐缺失事件，移除失效 Skill 脚本引用。修改 hook 时以 handler 为单位，保留同组其他工具及分组元数据。双方使用 `tests/fixtures/settings-mixed.json` 验证这些约定。

状态栏直接解析 transcript 中的 Skill 调用。它不依赖 `PreToolUse` 或 `UserPromptExpansion` 追踪脚本，也不写共享日志。通知桥接读取 CC Tools 写出的端口文件，校验端口后将事件异步发往本机，并设置连接和总请求时限。

`SettingsWatcher` 跟踪配置文件的原子替换。应用自写入时抑制变更回调，同时重新观察替换后的文件，确保后续外部修改仍可触发检测。

## 源码、配置与产物

| 内容 | 来源 / 位置 |
|---|---|
| CC Tools 源码与资源 | `CCTools/CCTools/` |
| CC Tools 构建 | `.build/CCTools/` |
| Swift 行为测试程序 | `.build/tests/` |
| WiFi Guard 源码、策略、扩展公钥 | `chrome-wifi-guard/` |
| WiFi Guard 构建及联动测试报告 | `chrome-wifi-guard/.build/` |
| WiFi Guard 本机部署 | 由 `chrome-wifi-guard/manage.py install` 管理，具体位置见组件 README |

WiFi Guard 的 `policy.json` 和 `extension/public-key.txt` 随源码维护。构建把策略、固定扩展身份与默认阻断规则组装到产物中；修改源码后应重新构建，再显式安装。部署目录不作为开发副本。

## 验证方式

`make check` 汇总 Shell / JavaScript / Python / JSON / plist 语法检查、Shell 回归测试、Swift 行为测试、扩展规则测试、真实 Native Messaging 测试与两个应用的构建。Swift 测试延续独立可执行程序的方式，不依赖新增 Xcode 测试 target。

`make test-integration` 单独运行浏览器联动测试。它使用临时 Chrome 用户目录和回环测试服务，覆盖放行、阻断、状态过期及重启等行为；不会切换实际 WiFi。真实受限 WiFi、正式资料、休眠唤醒等现场验收范围仍以 WiFi Guard 组件文档为准。
