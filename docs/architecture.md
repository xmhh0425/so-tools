# 项目架构与维护入口

So Tools 在菜单栏中管理 Claude Code 设置，状态栏脚本随应用打包，直接读取会话 transcript 中的 Skill 历史。

同一个 So Tools 可执行文件负责菜单栏、Native Messaging 和安装命令。菜单栏进程通过 CoreLocation 获取授权，通过 CoreWLAN 读取 WiFi。桥接进程读取状态并向扩展发送判定，扩展应用规则后回报结果。应用沿用旧网络组件的标识以兼容已有授权和注册。部署及协议边界见[扩展说明](../ChromeExtension/README.md)。

## Claude Code 配置

SettingsManager 为命令行和管理窗口提供同一套迁移、修复和原子写入逻辑。SettingsStore 持有草稿、磁盘快照和冲突状态。SettingsWatcher 通过文件事件重新绑定原子替换后的文件，并对比内容区分自写入和外部变更。

## 源码、配置与产物

| 内容 | 来源 / 位置 |
|---|---|
| So Tools 源码与资源 | `SoTools/SoTools/` |
| So Tools 构建 | `.build/SoTools/` |
| Swift 行为测试程序 | `.build/tests/` |
| Chrome 扩展、策略、扩展公钥 | `ChromeExtension/` |
| 发布包 | `.build/dist/So Tools.app` |
| 浏览器联动测试报告 | `.build/integration-results-*.json` |

构建脚本把扩展打包到应用的 `Contents/Resources/ChromeExtension/`，写入 SHA-256 清单后签名。安装版启动时校验并同步扩展，只比较清单内的文件，保留 Chrome 生成的缓存。安装器检查目标资料、签名和扩展清单，暂存应用、扩展、本机消息注册及登录项，替换失败时回滚。部署路径见扩展说明。

## 验证方式

`make check` 汇总 Shell / JavaScript / Python / JSON / plist 语法检查、Shell 回归测试、Swift 行为测试、扩展规则测试、真实 Native Messaging 测试与安装回滚测试及应用和扩展的构建。Swift 测试延续独立可执行程序的方式，不依赖新增 Xcode 测试 target。

`make test-integration` 单独运行浏览器联动测试。它使用临时 Chrome 用户目录和回环测试服务，覆盖放行、阻断、状态过期及重启等行为；不会切换实际 WiFi。真实受限 WiFi、正式资料、休眠唤醒等现场验收范围仍以 扩展文档为准。
