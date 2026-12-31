# CLAUDE.md

## 项目概述

so-tools 包含 macOS 菜单栏应用、内置 Claude Code 状态栏脚本和 Chrome 网络策略扩展。架构与入口见 [架构说明](docs/architecture.md)。

## 构建与运行

```bash
make help   # 统一入口及可选变量
make check  # 全项目语法、回归测试及应用构建
make build  # 构建应用和扩展，不安装

# So Tools macOS app — Xcode 构建，零外部依赖，目标 macOS 14.0+
open SoTools/SoTools.xcodeproj
# ⌘R 运行

# Shell 脚本依赖：bash、jq
```

Chrome 网络策略扩展 的构建与基本测试：

```bash
python3 ChromeExtension/manage.py build
node --test ChromeExtension/tests/guard.test.mjs
python3 -m unittest discover -s ChromeExtension/tests -p 'test_native.py' -v
```

Chrome 网络策略扩展 的源码和策略以本仓库 `ChromeExtension/` 为准；`~/Library/Application Support/So Tools/Extension/` 为部署目录。更新按“改源码 → build → install → 目标 Chrome profile 重新加载扩展 → 核实”的顺序执行。部署与浏览器联动测试见组件 README。

无统一 linter 配置。

`make test-shell` / `make test-app` / `make test-wifi` 可分别验证组件；`make test-integration` 需要 Python Playwright、websockets 和测试浏览器，可通过 `BROWSER` 指定。测试配置放在临时目录，禁止让回归测试写入真实用户设置。构建产物和测试报告位于根目录的 `.build/`，均不提交。

全项目模块关系与维护方式见 [架构说明](docs/architecture.md)。

## 代码风格与工作流

- UI 使用中文，Swift 使用 @Observable，Bash 使用 set -euo pipefail，Git 提交信息使用中文。
- Claude Code 设置的读取、备份、原子替换、旧配置清理和修复统一在 SettingsManager 完成。按处理器保留同组第三方 Hook 和分组属性。测试使用临时设置文件。
- 状态栏从会话 transcript 读取 Skill 历史，支持 CC Switch 模型名称。编辑 JSON 使用 CodeTextEditor，关闭智能引号替换。
