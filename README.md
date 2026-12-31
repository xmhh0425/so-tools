# So Tools

一个 macOS 菜单栏应用和一个 Chrome 扩展，统一管理 Claude Code 配置、终端状态栏和按 WiFi 生效的网页请求规则。

| 入口 | 功能 |
|---|---|
| 概览和菜单栏 | 查看配置状态、当前 WiFi 和扩展最近确认的规则 |
| Claude Code → 配置文件 | 编辑 JSON，检测外部修改，按需迁移旧配置 |
| Claude Code → 终端状态栏 | 启用内置脚本，设置刷新间隔，显示模型、上下文、会话时长和 Skill 历史 |
| Chrome → 网络策略 | 授予定位权限，查看 WiFi 名称，管理额外受限制的网络 |
| Chrome → 扩展安装与管理 | 安装或升级，检查本机消息注册，定位扩展文件夹 |
| 通用设置 | 控制内置状态栏的自动恢复，查看应用版本 |

## 构建和安装

运行需要 macOS 14+，浏览器功能需要 Chrome 120+，终端状态栏使用 Bash 和 jq。源码构建需要 Xcode、Make 和 Python 3。在仓库根目录执行以下命令即可生成发布包。

```bash
make build
```

分发时只需复制 `.build/dist/So Tools.app`。Chrome 扩展和校验清单随应用一起签名。默认使用 Release 配置和本机 ad hoc 签名。

**从源码安装或更新**，在仓库根目录执行 `make install`。**使用已构建的发布包**，打开 `So Tools.app`，在「扩展安装与管理」中选择「安装 So Tools」或「安装更新」。也可直接在发布目录执行下面的命令。

```bash
"./So Tools.app/Contents/MacOS/SoTools" --install
```

安装前保存旧应用里的编辑内容。安装器核对策略指定的 Chrome 资料及账号、应用签名、扩展 ID 和配套文件，退出正在运行的旧版应用，部署到 `~/Applications/So Tools.app` 和 `~/Library/Application Support/So Tools/Extension/`，注册本机消息和一个登录启动项。安装后应用和扩展都从部署目录运行，可以移动源码仓库和发布包。

1. 打开安装版 So Tools，在「网络策略」中核对定位权限。macOS 通过该权限控制 WiFi 名称读取。
2. 在策略指定的 Chrome 资料（默认 `Profile 1`）打开 `chrome://extensions/`，开启开发者模式。首次安装或从旧路径迁移时，选择「加载未打包的扩展程序」，按 ⇧⌘G 输入上面的扩展部署目录。以后更新应用后点击「重新加载」。需要覆盖无痕窗口时，在扩展详情中允许无痕模式。
3. 安装版每次启动会校验扩展文件并同步更新。也可在「扩展安装与管理」点击「修复扩展文件」，然后在 Chrome 重新加载。对照菜单栏和扩展弹窗，核实 WiFi 名称与规则状态。可用 `make status` 检查部署位置、登录启动项、目标资料和本机消息注册。

内置受限制网络为 `ZYQ`。任一 WiFi 接口命中限制，或 WiFi 名称、权限、状态时效无法确认时，扩展阻止当前资料的新网页请求。已建立的 WebSocket 仍可继续通信。详见 [扩展说明](ChromeExtension/README.md)。

## 从 CC Tools 升级

旧版通知、浮窗、历史记录界面、HTTP 服务和 OSC 适配脚本已移除。安装器自动迁移 `~/.claude/settings.json` 中可识别的旧处理器和状态栏路径。也可以在概览或配置文件页面点「迁移旧配置」。迁移按处理器清理，保留同一分组的第三方 Hook、分组属性、自定义状态栏和其他设置。已关闭的状态栏维持关闭。

修改前备份为相邻的 `settings.json.bak`。遇到 JSON 格式错误，先在「配置文件」内更正并保存，再迁移。重复迁移相同内容会跳过写入。首次使用可在「终端状态栏」中点「一键安装」。命令行入口如下。

```bash
"$HOME/Applications/So Tools.app/Contents/MacOS/SoTools" --migrate-settings
"$HOME/Applications/So Tools.app/Contents/MacOS/SoTools" --repair-settings
```

`--repair-settings` 同时补齐缺失的内置状态栏。仓库中的 `bash fix-settings.sh` 转调用同一实现。内置状态栏直接从会话记录读取 Skill 历史。自定义命令可在管理中心显式切换为内置命令。

## 停用

先在 Chrome 中停用或移除扩展，再运行 `make uninstall` 或安装版可执行文件的 `--uninstall`。该操作退出应用并移除登录项和本机消息注册，保留应用、扩展文件及用户配置。仅退出应用时，仍启用的扩展会阻止新请求。删除安装版应用前，可在「终端状态栏」中关闭内置命令并保存。

## 开发与验证

```bash
make help              # 命令和覆盖变量
make check             # 语法、构建、配置、Swift、安装和扩展回归测试
make test-shell        # 配置迁移、兼容入口和打包后的状态栏
make test-app          # 配置监听、冲突处理、面板行为和 WiFi 判定
make test-install      # 临时安装、升级、失败回滚、修复与停用
make test-wifi         # 扩展规则与实际应用的 Native Messaging 模式
make test-integration  # 临时 Chrome 用户目录和本地回环服务
```

`make check` 使用 Node.js 运行扩展单元测试。浏览器联动测试额外需要 Python Playwright、websockets 和 Chrome for Testing，可用 `BROWSER='/path/to/browser'` 指定浏览器。`CONFIGURATION=Debug` 可切换构建配置，`PYTHON` 和 `NODE` 可指定解释器。详情见 [架构说明](docs/architecture.md) 和 [应用说明](SoTools/README.md)。

## License

MIT
