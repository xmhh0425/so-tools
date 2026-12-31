import AppKit
import SwiftUI

/// Retaining one hosting view preserves navigation, focus and edits between openings.
final class ManagementWindowController {
    private var window: NSWindow?

    func show(coordinator: AppCoordinator) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "So Tools"
            window.minSize = NSSize(width: 820, height: 540)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ManagementView(coordinator: coordinator))
            window.center()
            window.setFrameAutosaveName("SoToolsManagement")
            self.window = window
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
