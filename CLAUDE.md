# CLAUDE.md

## 项目概述

so-tools — Claude Code 与本机工作流实用工具集，四个组件：
- `notify/` — 桌面通知脚本（OSC 777 / HTTP 桥接）
- `statusline/` — 多行彩色状态栏脚本
- `CCTools/` — macOS 菜单栏 app（SwiftUI），项目内称 "CC Tools"，承载通知、Hook 管理、设置编辑等功能
- `chrome-wifi-guard/` — 按 WiFi 控制指定 Chrome profile 新网页请求的独立组件，包含 AppKit 辅助程序、Native Messaging 桥接、Manifest V3 扩展、策略和测试

## 构建与运行

```bash
make help   # 统一入口及可选变量
make check  # 全项目语法、回归测试及应用构建
make build  # 构建两个应用，不安装

# CC Tools macOS app — Xcode 构建，零外部依赖，目标 macOS 14.0+
open CCTools/CCTools.xcodeproj
# ⌘R 运行

# Shell 脚本依赖：bash、jq
```

Chrome WiFi Guard 的构建与基本测试：

```bash
python3 chrome-wifi-guard/manage.py build
node --test chrome-wifi-guard/tests/guard.test.mjs
python3 -m unittest discover -s chrome-wifi-guard/tests -p 'test_native.py' -v
```

Chrome WiFi Guard 的源码和策略以本仓库 `chrome-wifi-guard/` 为准；`~/AI/chrome_extensions/laver-wifi-guard/` 为部署目录。更新按“改源码 → build → install → 目标 Chrome profile 重新加载扩展 → 核实”的顺序执行。部署与浏览器联动测试见组件 README。

无统一 linter 配置。

`make test-shell` / `make test-app` / `make test-wifi` 可分别验证组件；`make test-integration` 需要 Python Playwright、websockets 和测试浏览器，可通过 `BROWSER` 指定。测试配置放在临时目录，禁止让回归测试写入真实用户设置。构建产物分别位于根目录及 WiFi Guard 目录的 `.build/`，均不提交。

全项目模块关系与维护方式见 [架构说明](docs/architecture.md)。

## 架构要点

App 数据流：Claude Code → HTTP POST `localhost:18765` → `HTTPServer`（Network.framework，自实现 HTTP 解析）→ `AppCoordinator` 分发到浮窗通知 / 系统通知 / 历史记录。

Hook 事件类型：`Stop`（任务完成）、`Notification`（等待输入）、`StopFailure`（API 错误）。
另有 `UserPromptSubmit` 控制 hook，用于撤销挂起提醒和启动一轮结束的快速检测，本身不生成通知。四个受管理事件统一定义在 `SettingsManager.managedSpecs`。

菜单栏下拉面板是 `NSPanel`（速览模式），独立管理窗口是 `NSWindow`（管理模式），通过 `ManagementWindowController` 管理。

## 代码风格

- **所有 UI 字符串使用中文**（"任务完成"、"需要输入"、"设置"、"退出"等）
- Swift 使用 `@Observable` 宏（不用 Combine），日志用 `os.log.Logger`
- Bash 脚本统一 `set -euo pipefail`，从 stdin 读 JSON，用 `jq` 提取字段
- Git 提交信息使用中文

## 工作流

修改 `~/.claude/settings.json` 时，`hooks` 字段必须与现有配置合并，不能覆盖其他 hook。

- 桌面端通知 hook 定义集中在 `SettingsManager.managedSpecs`；`ConfigView` 使用其共享合并函数，不再自行维护事件列表和归属规则。
- 以 handler 为单位去重和删除，保留同组第三方 handler、matcher 和其他元数据。
- `fix-settings.sh` 与桌面修复兼容 HTTP / command 两种编码；使用 `tests/fixtures/settings-mixed.json` 共同验证。
- 状态栏直接读取 transcript，不再安装已删除的 `hook-pre-skill.sh` / `hook-skill-tracker.sh`。

## 常见坑

- `FloatingNotificationManager` 用全局鼠标追踪（60fps timer + event monitor）实现关闭按钮交互，修改浮窗行为时需注意此机制
- `HTTPServer` 是手写 HTTP 解析（`HTTPParser`），不是 URLSession — 改网络层时注意
- `HookPayload` 所有字段都是 optional，解码时用 lenient 方式处理
- 状态栏脚本通过 `ANTHROPIC_DEFAULT_*_MODEL_NAME` 环境变量支持 CC Switch 代理名称解析
- SwiftUI `TextEditor` 默认开启 smart quotes，会把 `"` 替换成弯引号导致 JSON 校验失败 — 编辑器用 `CodeTextEditor`（NSTextView 封装），已禁用所有智能替换
