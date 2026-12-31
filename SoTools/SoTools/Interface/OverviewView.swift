import SwiftUI

struct OverviewView: View {
    let coordinator: AppCoordinator

    var body: some View {
        let settings = coordinator.settings
        Form {
            if coordinator.integration.canInstall {
                Section {
                    HStack {
                        Label("从发布目录运行，可安装或更新应用与扩展。", systemImage: "shippingbox")
                        Spacer()
                        Button("前往安装") { coordinator.selectedPage = .browser }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            Section("Claude Code") {
                NavigationRow(page: .config, detail: configSummary, tint: .orange) {
                    coordinator.selectedPage = .config
                }
                NavigationRow(page: .statusLine, detail: settings.statusLine.label, tint: .indigo) {
                    coordinator.selectedPage = .statusLine
                }
            }
            Section("Chrome") {
                NavigationRow(page: .network, detail: coordinator.network.snapshot.networkName, tint: .blue) {
                    coordinator.selectedPage = .network
                }
                NavigationRow(page: .browser, detail: coordinator.network.rules.rawValue, tint: .teal) {
                    coordinator.selectedPage = .browser
                }
            }
            if let message = settings.message {
                Section {
                    HStack {
                        Label(message, systemImage: "exclamationmark.triangle")
                        Spacer()
                        if settings.needsMigration && settings.canRepair {
                            Button("迁移旧配置") { settings.repair(installStatusLine: false) }
                        } else {
                            Button("查看配置") { coordinator.selectedPage = .config }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var configSummary: String {
        let settings = coordinator.settings
        if settings.conflict { return "外部修改待处理" }
        if settings.isDirty { return "有未保存的修改" }
        if settings.errorMessage != nil || settings.statusLine == .invalid { return "请检查配置" }
        if settings.needsMigration { return "有旧配置待迁移" }
        return FileManager.default.fileExists(atPath: settings.manager.settingsPath.path) ? "已同步" : "尚未创建"
    }
}

struct NavigationRow: View {
    let page: ManagementPage
    let detail: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: page.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8))
                Text(page.rawValue).fontWeight(.medium)
                Spacer()
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
