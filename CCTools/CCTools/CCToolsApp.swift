import SwiftUI
import AppKit

@Observable
final class AppCoordinator {
    let settings = SettingsStore()
    let managementWindow = ManagementWindowController(coordinator: nil)

    init() {
        managementWindow.setCoordinator(self)
    }
}

@main
enum Main {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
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
        CCToolsApp.main()
    }
}

struct CCToolsApp: App {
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
    }
}

final class StatusBarController: NSObject {
    private static let panelWidth: CGFloat = 328
    private let statusItem: NSStatusItem
    private let panel: NSPanel
    private var panelFocusAutoCloser: PanelFocusAutoCloser?

    init(coordinator: AppCoordinator) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        panel = StatusPanel(
            contentRect: NSRect(
                origin: .zero,
                size: NSSize(width: Self.panelWidth, height: 172)
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        super.init()

        if let button = statusItem.button {
            let image = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "wrench.and.screwdriver.fill", accessibilityDescription: "CC Tools")
            image?.isTemplate = true
            image?.size = NSSize(width: 18, height: 18)
            button.image = image
            button.imagePosition = .imageOnly
            button.toolTip = "CC Tools"
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let hostingView = NSHostingView(
            rootView: MenuBarView(
                coordinator: coordinator
            )
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                }
        )
        panel.contentView = hostingView
        panel.minSize = NSSize(width: Self.panelWidth, height: 172)
        panel.maxSize = NSSize(width: Self.panelWidth, height: 440)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panelFocusAutoCloser = PanelFocusAutoCloser(panel: panel) { [weak self] in
            self?.isPointerInsideStatusButton() ?? false
        }

        // Resize panel when SwiftUI content changes
        hostingView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: hostingView,
            queue: .main
        ) { [weak self] _ in
            self?.resizePanelToContent()
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if panel.isVisible {
            panel.close()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }

        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let panelSize = panel.frame.size
        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? buttonFrame

        var origin = NSPoint(
            x: buttonFrame.midX - panelSize.width / 2,
            y: buttonFrame.minY - panelSize.height - 8
        )
        origin.x = max(visibleFrame.minX + 8, min(origin.x, visibleFrame.maxX - panelSize.width - 8))
        if origin.y < visibleFrame.minY {
            origin.y = buttonFrame.maxY + 8
        }

        panel.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func isPointerInsideStatusButton() -> Bool {
        guard let button = statusItem.button, let buttonWindow = button.window else { return false }

        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        return buttonFrame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
    }

    /// Resize the panel to fit its SwiftUI content, pinned below the menu bar.
    private func resizePanelToContent() {
        guard let contentView = panel.contentView else { return }
        let fittingHeight = contentView.fittingSize.height
        let clampedHeight = max(panel.minSize.height, min(fittingHeight, panel.maxSize.height))
        let width = Self.panelWidth

        guard abs(panel.frame.height - clampedHeight) > 1 else { return }

        let topY = panel.frame.maxY
        panel.setFrame(
            NSRect(x: panel.frame.origin.x, y: topY - clampedHeight, width: width, height: clampedHeight),
            display: true,
            animate: false
        )
    }
}

private final class StatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
