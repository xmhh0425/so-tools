import SwiftUI

struct MenuBarView: View {
    static let width: CGFloat = 328
    let coordinator: AppCoordinator

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 23, height: 23)
                Text("So Tools").font(.headline)
                Spacer()
                Button { coordinator.open(.general) } label: {
                    Image(systemName: "gearshape").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("通用设置")
            }
            .padding(.horizontal, 8)
            Divider().padding(.horizontal, 8)
            MenuShortcut(title: "Claude Code", detail: coordinator.settings.summary,
                         icon: "terminal", tint: .orange) {
                coordinator.open(.config)
            }
            MenuShortcut(title: "Chrome · " + coordinator.network.snapshot.networkName,
                         detail: coordinator.network.rules.rawValue, icon: "wifi", tint: .blue) {
                coordinator.open(.network)
            }
            Divider().padding(.horizontal, 8)
            HStack {
                Button("打开管理中心") { coordinator.open(.overview) }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .padding(10)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MenuShortcut: View {
    let title: String
    let detail: String
    let icon: String
    let tint: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.medium)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(8)
            .contentShape(Rectangle())
            .background(hovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
