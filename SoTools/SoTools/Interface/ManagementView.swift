import SwiftUI

enum ManagementPage: String, Identifiable {
    case overview = "概览"
    case config = "配置文件"
    case statusLine = "终端状态栏"
    case network = "网络策略"
    case browser = "扩展安装与管理"
    case general = "通用设置"

    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .config: return "doc.text"
        case .statusLine: return "terminal"
        case .network: return "wifi"
        case .browser: return "puzzlepiece.extension"
        case .general: return "gearshape"
        }
    }
}

struct ManagementView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        NavigationSplitView {
            List(selection: $coordinator.selectedPage) {
                sidebar(.overview)
                Section("Claude Code") {
                    sidebar(.config)
                    sidebar(.statusLine)
                }
                Section("Chrome") {
                    sidebar(.network)
                    sidebar(.browser)
                }
                Section { sidebar(.general) }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 156, ideal: 186, max: 260)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Image(nsImage: Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
                        .flatMap { NSImage(contentsOf: $0) } ?? NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("So Tools").fontWeight(.medium)
                        Text(Bundle.main.versionDisplay).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(16)
            }
        } detail: {
            Group {
                switch coordinator.selectedPage {
                case .overview:
                    OverviewView(coordinator: coordinator)
                case .config:
                    ConfigView(settings: coordinator.settings)
                case .statusLine:
                    StatusLineView(settings: coordinator.settings)
                case .network:
                    NetworkView(network: coordinator.network)
                case .browser:
                    ExtensionView(coordinator: coordinator)
                case .general:
                    GeneralSettings(coordinator: coordinator)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(coordinator.selectedPage.rawValue)
        }
    }

    private func sidebar(_ page: ManagementPage) -> some View {
        Label(page.rawValue, systemImage: page.icon).tag(page)
    }
}

private struct GeneralSettings: View {
    let coordinator: AppCoordinator

    var body: some View {
        @Bindable var settings = coordinator.settings
        Form {
            Section("Claude Code") {
                Toggle("自动恢复内置状态栏", isOn: $settings.autoFixOnDrift)
                Text("其他工具覆盖配置时，恢复原来的状态栏选项和刷新间隔。")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            Section("关于") {
                LabeledContent("So Tools", value: Bundle.main.versionDisplay)
                LabeledContent("许可协议", value: "MIT")
            }
        }
        .formStyle(.grouped)
    }
}
