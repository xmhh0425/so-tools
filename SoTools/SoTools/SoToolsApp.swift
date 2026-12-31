import SwiftUI
import AppKit

@Observable
final class AppCoordinator {
    let settings: SettingsStore
    let network = WiFiMonitor()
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
        if arguments.first == "--native-host" || arguments.first?.hasPrefix("chrome-extension://") == true {
            NativeBridge.start(arguments: CommandLine.arguments)
        }
        if let mode = arguments.first, ["--repair-settings", "--migrate-settings"].contains(mode) {
            do {
                let manager = SettingsManager()
                let updated = try manager.repairManaged(installStatusLine: mode == "--repair-settings")
                print(updated ? "已更新配置" : "配置已是最新", manager.settingsPath.path)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        SoToolsApp.main()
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
        coordinator.network.start()
        if CommandLine.arguments.contains("--setup") {
            coordinator.open(.network)
        } else if !CommandLine.arguments.contains("--background") {
            coordinator.open(.overview)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.network.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator.open(coordinator.selectedPage)
        return true
    }
}
