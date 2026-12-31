import SwiftUI

struct StatusLineView: View {
    let settings: SettingsStore

    var body: some View {
        let line = settings.draftLine
        Form {
            Section {
                Toggle("启用终端状态栏", isOn: Binding(get: { line != nil }, set: settings.toggleStatusLine))
                    .disabled(settings.parsedDraft == nil)
                if let line {
                    let interval = line["refreshInterval"] as? Int ?? 5
                    LabeledContent("刷新间隔") {
                        Stepper("\(interval) 秒", value: Binding(get: { interval }, set: { seconds in
                            settings.updateDraft { draft in
                                var updated = line
                                updated["refreshInterval"] = seconds
                                draft["statusLine"] = updated
                            }
                        }), in: 1...30)
                        .fixedSize()
                    }
                }
            } footer: {
                Text("内置状态栏在 Claude Code 中显示模型、上下文用量、会话时长和 Skill 调用历史。")
            }
            Section("状态栏命令") {
                if let command = line?["command"] as? String, !command.isEmpty {
                    Text(command)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let draft = settings.parsedDraft, settings.manager.statusLine(in: draft) == .custom {
                    LabeledContent("正在使用自定义命令") {
                        Button("改用内置命令") { settings.updateDraft(settings.manager.enableStatusLine) }
                    }
                } else {
                    LabeledContent(settings.statusLine == .disabled ? "安装内置命令并保存配置" : "检查并修复内置命令") {
                        Button(settings.statusLine == .disabled ? "一键安装" : "修复状态栏") { settings.repair() }
                            .disabled(!settings.canRepair || settings.parsedDraft == nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { SaveBar(settings: settings) }
    }
}
