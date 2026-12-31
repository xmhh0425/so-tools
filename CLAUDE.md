# CLAUDE.md

## 项目概述

so-tools 包含 macOS 菜单栏应用、内置 Claude Code 状态栏脚本和 Chrome WiFi Guard。架构与入口见 [架构说明](docs/architecture.md)。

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

## 代码风格与工作流

- UI 使用中文，Swift 使用 @Observable，Bash 使用 set -euo pipefail，Git 提交信息使用中文。
- Claude Code 设置的读取、备份、原子替换、旧配置清理和修复统一在 SettingsManager 完成。按处理器保留同组第三方 Hook 和分组属性。测试使用临时设置文件。
- 状态栏从会话 transcript 读取 Skill 历史，支持 CC Switch 模型名称。编辑 JSON 使用 CodeTextEditor，关闭智能引号替换。
