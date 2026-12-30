# CC Tools（macOS 应用）

[so-tools](../) 的菜单栏应用，接收 Claude Code 通知，提供通知历史、配置编辑、配置健康检查和一键修复。使用 Foundation、SwiftUI、AppKit 和 Network.framework，无第三方运行依赖，要求 macOS 14.0+。

## 构建与运行

在仓库根目录执行：

```bash
make build-app
open .build/CCTools/Build/Products/Debug/CCTools.app
```

也可以打开 `CCTools/CCTools.xcodeproj`，在 Xcode 中运行。`make build-app CONFIGURATION=Release` 可构建 Release 版本。命令行构建产物供本机开发验证使用。

## 配置 Claude Code

点击菜单栏图标 →「管理」→「配置」，开启「通知 Hooks」和状态栏，检查编辑器内容后保存。开关只更新草稿，点击「保存」后才写入 `~/.claude/settings.json`。

GUI 通知开关使用原生 HTTP hook；命令行可通过根目录的修复脚本安装 command 通知桥接及状态栏：

```bash
bash fix-settings.sh
```

两种编码均受健康检查支持。修复优先保留已有 HTTP 通知配置，缺失事件才通过 command 桥接补齐，避免重复通知。合并仅修改受管理的 handler，同组其他工具、分组参数和未知字段均保留。损坏的设置文件会报告错误并保持原样。

| Claude Code 事件 | 默认 HTTP 地址 | 通知内容 |
|---|---|---|
| `Stop` | `http://127.0.0.1:18765/hook/stop` | 任务完成 |
| `Notification` | `http://127.0.0.1:18765/hook/notification` | 等待输入 |
| `StopFailure` | `http://127.0.0.1:18765/hook/stopfailure` | API 错误 |
| `UserPromptSubmit` | `http://127.0.0.1:18765/hook/userpromptsubmit` | 撤销挂起提醒、开始新一轮检测；不直接通知 |

`notify/notify-cc-tools.sh` 从 `~/.config/cc-tools/port` 读取应用发布的端口，缺失或无效时使用 `18765`。手动配置示例见 [根目录 README](../README.md)。

## 代码分工

| 源码 | 职责 |
|---|---|
| `CCToolsApp.swift` | 生命周期、`AppCoordinator`、菜单栏面板 |
| `HTTPParser.swift` / `HTTPServer.swift` | 解析 HTTP 请求并分发通知事件 |
| `FloatingNotification*` / `NotificationStack*` | 多屏浮窗、通知堆叠、关闭和超时 |
| `NotificationManager.swift` / `HistoryStore.swift` | 系统通知与历史持久化 |
| `StopNotificationDebouncer.swift` / `TranscriptWatcher.swift` | 延迟确认、去重及一轮结束的快速检测 |
| `SettingsManager.swift` | 设置读写、hook 定义、共享合并规则及修复 |
| `SettingsWatcher.swift` | 外部配置变更与原子替换监听 |
| `ConfigView.swift` / `CodeTextEditor.swift` | 配置草稿、开关和 JSON 编辑 |
| `Management*` / `NotificationHistoryView.swift` | 管理窗口和通知历史页面 |
| `MenuPanelLayout.swift` / `PanelFocusAutoCloser.swift` | 面板布局及失焦关闭 |

通知默认使用浮窗，自动消失时间为 60 秒，历史最多保存 20 条。各事件使用独立的持续时间设置。

## 验证

```bash
make test-app  # 面板布局、失焦关闭、设置合并与原子文件监听的 Swift 行为测试
make check     # 连同 Shell、WiFi Guard 一起检查并构建
```

Swift 行为测试位于 `CCToolsTests/`，编译为根目录 `.build/tests/` 下的独立程序。设置测试使用临时文件，并与 Shell 测试共享 `tests/fixtures/settings-mixed.json`。

## License

MIT
