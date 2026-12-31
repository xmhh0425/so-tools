import SwiftUI

struct ConfigView: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(settings.manager.settingsPath.path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                if settings.needsMigration {
                    Button("迁移旧配置") { settings.repair(installStatusLine: false) }
                        .disabled(!settings.canRepair)
                }
            }
            CodeTextEditor(text: $settings.draft, lineHighlights: lineHighlights)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                .frame(minHeight: 160, maxHeight: .infinity)
        }
        .padding(20)
        .safeAreaInset(edge: .bottom, spacing: 0) { SaveBar(settings: settings) }
    }

    private var lineHighlights: [Int: Color] {
        guard settings.draftLine != nil else { return [:] }
        let lines = settings.draft.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\"statusLine\"") }) else { return [:] }
        var result: [Int: Color] = [:]
        for index in start..<lines.count {
            result[index + 1] = .green.opacity(0.07)
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix("},") || trimmed.hasSuffix("}") { break }
        }
        return result
    }
}

struct SaveBar: View {
    let settings: SettingsStore
    @State private var confirmReload = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = settings.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Text(settings.isDirty ? "有未保存的修改" : "已与磁盘同步")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新加载") {
                    if settings.isDirty { confirmReload = true }
                    else { settings.reload() }
                }
                .confirmationDialog("放弃当前草稿并重新加载？", isPresented: $confirmReload) {
                    Button("放弃修改", role: .destructive) { settings.reload() }
                    Button("取消", role: .cancel) {}
                }
                Button("保存") { settings.save() }
                    .keyboardShortcut("s")
                    .buttonStyle(.borderedProminent)
                    .disabled(!settings.isDirty || settings.parsedDraft == nil || settings.conflict)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
