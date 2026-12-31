# so-tools

Claude Code 与本机工作流实用工具集。

[So Tools](SoTools/) 管理 Claude Code 配置、内置状态栏和外部配置变更。Chrome WiFi Guard 按当前 WiFi 限制指定 Chrome 资料的新网页请求。

### [状态栏](statusline/) (statusline)

多行彩色状态栏，显示模型信息、上下文用量、Skill 调用历史。

```
Model: Sonnet 4.6 [high] | Context: ████████░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░ 21% Session: 52m
Latest: C:chrome-connect
Skills: C:deep-research > U:brainstorming > C:chrome-connect
```

### [Chrome WiFi Guard](chrome-wifi-guard/)

按 WiFi 自动控制指定 Chrome profile 的网页新请求。包含 Swift 菜单栏辅助程序、Native Messaging 桥接和 Manifest V3 扩展；连接 `ZYQ` 或无法确认网络状态时阻断，确认其他 WiFi 后恢复。

源码、策略、构建安装和独立测试均在 `chrome-wifi-guard/`。安装及使用见 [组件说明](chrome-wifi-guard/README.md)，设计边界见 [可行性分析](chrome-wifi-guard/docs/feasibility.md)。

## 安装

```bash
git clone https://github.com/xmhh0425/so-tools.git ~/AI/so-tools
cd ~/AI/so-tools
make build
```

So Tools 构建产物位于 `.build/SoTools/Build/Products/Debug/So Tools.app`，Chrome WiFi Guard 的构建产物位于 `chrome-wifi-guard/.build/`。`make build` 只构建；WiFi Guard 的安装、定位授权和扩展加载见 [组件说明](chrome-wifi-guard/README.md)。

通过菜单栏 → 打开管理中心 → 迁移旧配置，清理旧版 CC Tools 事件处理器并迁移原有状态栏。若还需启用状态栏，运行 `bash fix-settings.sh`。

桌面端和命令行都使用同一份 Swift 实现。迁移会识别原有本机 HTTP 端点、通知和旧 Skill 脚本，按处理器保留第三方 Hook、分组属性和其他配置。已启用的自定义状态栏命令优先。写入前备份到同目录的 `settings.json.bak`，重复执行时已有配置无变化就跳过写入。可用 `CC_TOOLS_SETTINGS_PATH` 指向临时设置文件。

## 开发与验证

在仓库根目录运行：

```bash
make help              # 查看全部入口
make check             # 语法检查、全部本地测试和两个应用的构建
make test-shell        # 配置迁移、修复和状态栏
make test-app          # So Tools Swift 行为测试
make test-wifi         # 扩展规则和真实 Native Messaging 程序
make test-integration  # 独立运行：隔离 Chrome 资料中的网页请求测试
```

`make check` 不安装应用、不修改真实 Claude Code 配置，也不操作当前 Chrome 资料。浏览器联动测试额外需要 Python Playwright、websockets 和 Chrome for Testing；可用 `make test-integration BROWSER='/path/to/browser'` 指定浏览器。`CONFIGURATION=Release` 可切换 So Tools 构建配置，`PYTHON` 和 `NODE` 可指定解释器。

## 依赖

- bash、jq（必需）
- [SoTools](SoTools/) macOS app（推荐，需要 macOS 14.0+）
- Chrome WiFi Guard：macOS 13.0+、Chrome；构建需要 Swift / Xcode 工具链和 Python 3，测试额外使用 Node、Python Playwright 与 websockets

## License

MIT
