import SwiftUI

struct ConfigView: View {
    @Bindable var settings: SettingsStore
    @State private var savedLine: SettingsManager.Object?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusLineControls
            HStack {
                Text("配置文件").font(.headline)
                Spacer()
                Text(settings.manager.settingsPath.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            CodeTextEditor(text: $settings.draft, lineHighlights: lineHighlights)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                .frame(minHeight: 160, maxHeight: .infinity)
            HStack {
                Text(settings.isDirty ? "有未保存的修改" : "已与磁盘同步")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新加载") {
                    savedLine = nil
                    settings.reload()
                }
                Button("保存") {
                    settings.save()
                    savedLine = nil
                }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!settings.isDirty || settings.parsedDraft == nil || settings.conflict)
            }
        }
        .padding(24)
    }

    private var message: String? {
        if settings.conflict { return SettingsManager.Failure.changed.errorDescription }
        if settings.parsedDraft == nil { return SettingsManager.Failure.invalid.errorDescription }
        if let error = settings.errorMessage { return error }
        if settings.needsMigration { return "检测到旧配置。迁移会备份文件、清理旧版 Hook 并更新状态栏路径。" }
        return nil
    }

    private var statusLineControls: some View {
        let line = settings.parsedDraft?["statusLine"] as? SettingsManager.Object
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Toggle("终端状态栏", isOn: Binding(get: { line != nil }, set: { enabled in
                    settings.updateDraft { draft in
                        if enabled {
                            if let savedLine { draft["statusLine"] = savedLine }
                            else { settings.manager.enableStatusLine(in: &draft) }
                        } else {
                            savedLine = line
                            draft.removeValue(forKey: "statusLine")
                        }
                    }
                }))
                .toggleStyle(.switch)
                .disabled(settings.parsedDraft == nil)
                if let line {
                    let interval = line["refreshInterval"] as? Int ?? 5
                    Stepper("每 \(interval) 秒刷新", value: Binding(get: { interval }, set: { seconds in
                        settings.updateDraft { draft in
                            var updated = line
                            updated["refreshInterval"] = seconds
                            draft["statusLine"] = updated
                        }
                    }), in: 1...30)
                    .fixedSize()
                }
                Spacer()
                if settings.needsMigration {
                    Button("迁移旧配置") { settings.repair(installStatusLine: false) }
                        .disabled(!settings.canRepair)
                }
                Button("修复状态栏") { settings.repair() }
                    .disabled(!settings.canRepair || settings.statusLine == .custom)
            }
            Toggle("外部工具覆盖配置时，自动恢复内置状态栏", isOn: $settings.autoFixOnDrift)
                .font(.callout)
        }
    }

    private var lineHighlights: [Int: Color] {
        guard settings.parsedDraft?["statusLine"] is SettingsManager.Object else { return [:] }
        let lines = settings.draft.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\"statusLine\"") }) else { return [:] }
        var result: [Int: Color] = [:]
        for index in start..<lines.count {
            result[index + 1] = .green.opacity(0.07)
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "}" || trimmed.hasSuffix("},") || trimmed.hasSuffix("}") { break }
        }
        return result
    }
}
