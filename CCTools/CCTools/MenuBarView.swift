import SwiftUI

struct MenuBarView: View {
    let coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("CC Tools").font(.headline)
                Spacer()
                Text(Bundle.main.versionDisplay).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Label("Claude Code", systemImage: "terminal")
            Text(coordinator.settings.summary).foregroundStyle(.secondary)
            Divider()
            HStack {
                Button("打开管理中心") { coordinator.managementWindow.showWindow() }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 328)
    }
}
