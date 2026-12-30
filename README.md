# so-tools

Claude Code 与本机工作流实用工具集。

## 项目结构

| 目录 / 入口 | 职责 |
|---|---|
| `CCTools/` | macOS 通知、历史记录、Claude Code 配置编辑与修复 |
| `notify/` | Claude Code 事件到 CC Tools HTTP / 终端 OSC 777 的适配 |
| `statusline/` | 模型、上下文和会话 Skill 历史显示 |
| `chrome-wifi-guard/` | WiFi 状态辅助程序、Native Messaging 桥接与 Chrome 扩展 |
| `fix-settings.sh` | 合并修复 Claude Code 的通知 hook 和状态栏 |
| `Makefile` | 全项目构建、语法检查与测试入口 |
| `tests/` | Shell 入口回归测试及桌面端共用的配置样例 |

模块关系、配置归属和维护方式见 [架构说明](docs/architecture.md)。

## 工具

### [通知](CCTools/) (notify + CCTools)

Claude Code 任务完成、等待输入、API 错误时发送桌面通知。

`notify/notify-cc-tools.sh` 作为 hook 适配层，将事件通过 HTTP 转发到 [CCTools](CCTools/) 菜单栏 app，由 app 显示浮窗通知并记录通知历史。另有 `notify/notify-osc.sh` 通过 OSC 777 终端转义序列通知，适用于 Warp/Ghostty 等终端。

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

CC Tools 构建产物位于 `.build/CCTools/Build/Products/Debug/CCTools.app`，Chrome WiFi Guard 的构建产物位于 `chrome-wifi-guard/.build/`。`make build` 只构建；WiFi Guard 的安装、定位授权和扩展加载见 [组件说明](chrome-wifi-guard/README.md)。

启动 CC Tools 并安装 Claude Code 配置：

```bash
open .build/CCTools/Build/Products/Debug/CCTools.app
bash fix-settings.sh
```

也可以通过菜单栏「管理 → 配置」编辑并保存；打开「通知 Hooks」时使用原生 HTTP hook。命令行修复兼容已有 HTTP hook，缺失时安装通知桥接脚本。两种方式共用同一组事件和本机 HTTP 接口。

需要手动配置时，在 `~/.claude/settings.json` 中合并以下内容：

```json
{
  "statusLine": {
    "type": "command",
    "command": "bash ~/AI/so-tools/statusline/statusline.sh",
    "refreshInterval": 5
  },
  "hooks": {
    "Stop": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/AI/so-tools/notify/notify-cc-tools.sh"
          }
        ]
      }
    ],
    "Notification": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/AI/so-tools/notify/notify-cc-tools.sh"
          }
        ]
      }
    ],
    "StopFailure": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/AI/so-tools/notify/notify-cc-tools.sh"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/AI/so-tools/notify/notify-cc-tools.sh"
          }
        ]
      }
    ]
  }
}
```

> `hooks` 字段需与现有配置合并，不能覆盖。

`UserPromptSubmit` 在用户提交新输入时撤销挂起提醒并启动一轮结束的快速检测，本身不发送通知。

## 配置被覆盖时的一键修复

CC Switch 等代理切换工具会重写 `~/.claude/settings.json`，丢弃它不认识的 `statusLine` / `hooks` 字段，导致状态栏和通知失效。此时运行：

```bash
~/AI/so-tools/fix-settings.sh
```

脚本读取当前配置、合并回 `statusLine` 与 `hooks`（通知走 `notify-cc-tools.sh` → CCTools app），再原子写回。特性：

- **幂等**：可重复执行，保留已有 HTTP 通知 hook，避免再叠加 command 通知
- **非破坏**：只处理本项目的 handler，保留同组其他工具、分组参数和其他事件；已有文件写前生成 `.bak` 备份
- **自定位**：从脚本自身位置推导仓库路径
- **清理旧配置**：移除已废弃的 `hook-pre-skill.sh` / `hook-skill-tracker.sh` 引用；Skill 历史直接读取会话 transcript

脚本拒绝覆盖无效 JSON 或非对象配置，并在配置所在目录创建临时文件再原子替换。可用 `CC_TOOLS_SETTINGS_PATH` 指定其他配置文件；通知桥接可用 `CC_TOOLS_PORT_FILE` 指定端口文件，默认读取 `~/.config/cc-tools/port`，端口无效时回退到 `18765`。

修复后若当前会话未立即生效，重开一个会话即可。

## 从旧名称迁移

项目已从 `so-cc-tools` 更名为 `so-tools`。已有工作副本可更新远端地址：

```bash
git remote set-url origin https://github.com/xmhh0425/so-tools.git
```

桌面端优先使用现有通知 hook 指向的有效仓库；没有现有路径时，依次查找 `~/AI/so-tools`、`~/AI/so-cc-tools` 和 `~/AI/claude-tools`。因此旧目录可继续使用。移动工作副本后，从新目录运行 `bash fix-settings.sh`，将状态栏与 command 通知 hook 更新到实际位置。

## 开发与验证

在仓库根目录运行：

```bash
make help              # 查看全部入口
make check             # 语法检查、全部本地测试和两个应用的构建
make test-shell        # 配置修复、通知桥接、OSC、状态栏
make test-app          # CC Tools Swift 行为测试
make test-wifi         # 扩展规则和真实 Native Messaging 程序
make test-integration  # 独立运行：隔离 Chrome 资料中的网页请求测试
```

`make check` 不安装应用、不修改真实 Claude Code 配置，也不操作当前 Chrome 资料。浏览器联动测试额外需要 Python Playwright、websockets 和 Chrome for Testing；可用 `make test-integration BROWSER='/path/to/browser'` 指定浏览器。`CONFIGURATION=Release` 可切换 CC Tools 构建配置，`PYTHON` 和 `NODE` 可指定解释器。

## 依赖

- bash、jq（必需）
- [CCTools](CCTools/) macOS app（推荐，需要 macOS 14.0+）
- Warp/Ghostty 等终端（仅 `notify-osc.sh` 需要 OSC 777 支持）
- Chrome WiFi Guard：macOS 13.0+、Chrome；构建需要 Swift / Xcode 工具链和 Python 3，测试额外使用 Node、Python Playwright 与 websockets

## License

MIT
