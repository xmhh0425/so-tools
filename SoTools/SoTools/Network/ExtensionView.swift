import SwiftUI

struct ExtensionView: View {
    let coordinator: AppCoordinator
    private var integration: IntegrationManager { coordinator.integration }
    @State private var registered = false
    @State private var version: String?
    private var hasExtension: Bool { version != nil }
    @State private var loginConfigured = false
    @State private var copied = false
    @State private var confirmInstall = false
    @State private var issue: String?
    @State private var installing = false

    var body: some View {
        Form {
            if integration.canInstall {
                Section {
                    LabeledContent("安装位置") {
                        Text(integration.app.path).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    HStack {
                        Text(coordinator.settings.isDirty ? "请先保存配置草稿。" : "安装后，登录时将自动启动菜单栏应用。")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button(hasExtension ? "安装更新" : "安装 So Tools") { confirmInstall = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(coordinator.settings.isDirty || installing)
                            .confirmationDialog("安装 So Tools 和 Chrome 扩展？", isPresented: $confirmInstall) {
                                Button("安装并重新启动", action: install)
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("安装会退出旧版应用，更新扩展目录、登录启动项和本机消息注册，备份并迁移 Claude Code 旧配置。")
                            }
                    }
                } header: { Text("安装到个人应用程序目录") }
            }
            Section("Chrome 扩展") {
                LabeledContent("扩展名称", value: "So Tools")
                LabeledContent("已安装版本", value: version ?? "未安装")
                LabeledContent("目标 Chrome 资料", value: coordinator.network.policy?.targetProfile ?? "策略缺失")
                LabeledContent("登录启动项", value: loginConfigured ? "已配置" : "待配置")
                LabeledContent("本机消息通道", value: registered ? "已注册到安装版" : "待注册")
                LabeledContent("扩展回报", value: coordinator.network.rules.rawValue)
                HStack {
                    if integration.isInstalledCopy {
                        Button(hasExtension ? "修复扩展文件" : "安装扩展文件", action: repairExtension)
                    }
                    if !registered && integration.isInstalledCopy {
                        Button("修复本机消息注册", action: repairRegistration)
                    }
                    Spacer()
                    Button("重新检查", action: checkRegistration)
                }
                if let issue = issue ?? coordinator.extensionIssue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section {
                HStack {
                    Text(integration.installedExtension.path)
                        .textSelection(.enabled)
                        .font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([integration.installedExtension])
                    }
                    .disabled(!hasExtension)
                }
                HStack {
                    Text("chrome://extensions/").textSelection(.enabled)
                    Spacer()
                    Button(copied ? "已复制" : "复制管理页地址") {
                        let clipboard = NSPasteboard.general
                        clipboard.clearContents()
                        copied = clipboard.setString("chrome://extensions/", forType: .string)
                    }
                }
            } header: {
                Text("扩展安装目录")
            } footer: {
                Text("扩展随 So Tools 安装和更新。首次使用或从旧目录迁移时，在目标资料中开启开发者模式，选择“加载未打包的扩展程序”并选取上面的目录。后续更新点击“重新加载”。如需覆盖无痕窗口，请在扩展详情中开启无痕模式。")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: checkRegistration)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkRegistration()
        }
    }

    private func install() {
        let installer = Process()
        installer.executableURL = Bundle.main.executableURL
        installer.arguments = ["--install", "--interactive"]
        installer.terminationHandler = { _ in
            DispatchQueue.main.async { installing = false }
        }
        do {
            try installer.run()
            installing = true
        } catch { issue = error.localizedDescription }
    }

    private func repairExtension() {
        do {
            try integration.syncExtension(force: true)
            coordinator.extensionIssue = nil
            checkRegistration()
        } catch { issue = error.localizedDescription }
    }

    private func repairRegistration() {
        do {
            try integration.repairRegistration()
            checkRegistration()
        } catch { issue = error.localizedDescription }
    }

    private func checkRegistration() {
        registered = integration.isRegistered
        version = integration.installedVersion
        loginConfigured = integration.loginConfigured
        issue = nil
    }
}
