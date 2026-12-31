# 项目架构与维护入口

So Tools 在菜单栏中管理 Claude Code 设置，状态栏脚本随应用打包，直接读取会话 transcript 中的 Skill 历史。

Chrome WiFi Guard 使用独立 bundle ID、定位授权和登录启动项，目标 macOS 13+。其 `native/main.swift` 根据启动参数作为菜单栏应用或 Native Messaging 进程运行；桥接进程读取辅助程序状态，不自行请求定位授权。扩展只控制加载它的 Chrome 资料。部署及协议边界见 [组件 README](../chrome-wifi-guard/README.md)。

## Claude Code 配置

SettingsManager 为命令行和管理窗口提供同一套迁移、修复和原子写入逻辑。SettingsStore 持有草稿、磁盘快照和冲突状态。SettingsWatcher 通过文件事件重新绑定原子替换后的文件，并对比内容区分自写入和外部变更。

## 源码、配置与产物

| 内容 | 来源 / 位置 |
|---|---|
| So Tools 源码与资源 | `SoTools/SoTools/` |
| So Tools 构建 | `.build/SoTools/` |
| Swift 行为测试程序 | `.build/tests/` |
| WiFi Guard 源码、策略、扩展公钥 | `chrome-wifi-guard/` |
| WiFi Guard 构建及联动测试报告 | `chrome-wifi-guard/.build/` |
| WiFi Guard 本机部署 | 由 `chrome-wifi-guard/manage.py install` 管理，具体位置见组件 README |

WiFi Guard 的 `policy.json` 和 `extension/public-key.txt` 随源码维护。构建把策略、固定扩展身份与默认阻断规则组装到产物中；修改源码后应重新构建，再显式安装。部署目录不作为开发副本。

## 验证方式

`make check` 汇总 Shell / JavaScript / Python / JSON / plist 语法检查、Shell 回归测试、Swift 行为测试、扩展规则测试、真实 Native Messaging 测试与两个应用的构建。Swift 测试延续独立可执行程序的方式，不依赖新增 Xcode 测试 target。

`make test-integration` 单独运行浏览器联动测试。它使用临时 Chrome 用户目录和回环测试服务，覆盖放行、阻断、状态过期及重启等行为；不会切换实际 WiFi。真实受限 WiFi、正式资料、休眠唤醒等现场验收范围仍以 WiFi Guard 组件文档为准。
