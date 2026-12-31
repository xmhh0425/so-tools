import SwiftUI
import AppKit

@Observable
final class AppCoordinator {
    let settings: SettingsStore
    let network = WiFiMonitor()
    let integration = IntegrationManager()
    var extensionIssue: String?
    var selectedPage: ManagementPage = .overview
    private let managementWindow = ManagementWindowController()
    @ObservationIgnored var dismissMenu: (() -> Void)?

    init(settings: SettingsStore = SettingsStore()) {
        self.settings = settings
    }

    func open(_ page: ManagementPage) {
        dismissMenu?()
        selectedPage = page
        managementWindow.show(coordinator: self)
    }
}

@main
enum Main {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if let mode = arguments.first, mode == "--native-host" || mode.hasPrefix("chrome-extension://") {
            guard mode == "--native-host" || mode == NetworkChannel.origin else { exit(2) }
            NativeBridge.start(arguments: CommandLine.arguments)
        }
        if let mode = arguments.first, ["--install", "--status", "--uninstall", "--repair-settings", "--migrate-settings"].contains(mode) {
            let interactive = mode == "--install" && arguments.contains("--interactive")
            do {
                let result = try runCommand(mode)
                if interactive { showResult("So Tools 安装完成", result) }
                else { print(result) }
            } catch {
                if interactive { showResult("安装未完成", error.localizedDescription) }
                else { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
                exit(1)
            }
            return
        }
        SoToolsApp.main()
    }

    private static func runCommand(_ mode: String) throws -> String {
        let integration = IntegrationManager()
        switch mode {
        case "--install":
            return try integration.install(settingsPath: SettingsManager.defaultPath, previousPort: SettingsManager.previousPort)
        case "--uninstall":
            try integration.uninstall()
            return "已停用登录启动项和本机消息注册。请在 Chrome 中停用或移除扩展。"
        case "--status":
            let data = try JSONSerialization.data(withJSONObject: integration.status(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        default:
            let manager = SettingsManager()
            let updated = try manager.repairManaged(installStatusLine: mode == "--repair-settings")
            return (updated ? "已更新配置 " : "配置已是最新 ") + manager.settingsPath.path
        }
    }

    private static func showResult(_ title: String, _ message: String) {
        NSApplication.shared.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

struct SoToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let coordinator = AppCoordinator()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(coordinator: coordinator)
        coordinator.network.onOpenSettings = { [weak self] in self?.coordinator.open(.network) }
        if coordinator.integration.isInstalledCopy {
            do { try coordinator.integration.syncExtension() }
            catch { coordinator.extensionIssue = error.localizedDescription }
        }
        coordinator.network.start()
        if CommandLine.arguments.contains("--setup") {
            coordinator.open(.network)
        } else if !CommandLine.arguments.contains("--background") {
            coordinator.open(coordinator.integration.canInstall ? .browser : .overview)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard coordinator.settings.isDirty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Claude Code 配置有未保存的修改"
        alert.informativeText = "退出将丢弃管理中心里的草稿。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "丢弃修改并退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.network.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator.open(coordinator.selectedPage)
        return true
    }
}
