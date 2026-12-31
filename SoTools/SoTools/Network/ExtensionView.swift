import SwiftUI

struct ExtensionView: View {
    let network: WiFiMonitor
    @State private var registered = false
    @State private var hasExtension = false
    @State private var copied = false

    private var extensionFolder: URL {
        let installed = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("AI/chrome_extensions/laver-wifi-guard")
        let adjacent = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("extension")
        return FileManager.default.fileExists(atPath: adjacent.appendingPathComponent("manifest.json").path)
            ? adjacent : installed
    }

    var body: some View {
        Form {
            Section("连接状态") {
                LabeledContent("目标 Chrome 资料", value: network.policy?.targetProfile ?? "策略缺失")
                LabeledContent("本机消息通道", value: registered ? "已注册到此应用" : "待注册")
                LabeledContent("扩展回报", value: network.rules.rawValue)
                HStack {
                    if !registered {
                        Text("请先安装 So Tools，注册本机消息通道。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新检查") { checkRegistration() }
                }
            }
            Section {
                HStack {
                    Text(extensionFolder.path)
                        .textSelection(.enabled)
                        .font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([extensionFolder]) }
                        .disabled(!hasExtension)
                }
                HStack {
                    Text("chrome://extensions/").textSelection(.enabled)
                    Spacer()
                    Button(copied ? "已复制" : "复制管理页地址") {
                        let clipboard = NSPasteboard.general
                        clipboard.clearContents()
                        copied = clipboard.setString("chrome://extensions/", forType: .string)
                    }
                }
            } header: {
                Text("加载扩展")
            } footer: {
                Text("在目标资料中打开扩展管理页，开启开发者模式并加载上面的目录。已安装时点击重新加载。如需覆盖无痕窗口，请在扩展详情中开启无痕模式。")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: checkRegistration)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkRegistration()
        }
    }

    private func checkRegistration() {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts")
            .appendingPathComponent(NetworkChannel.host + ".json")
        let data = try? Data(contentsOf: url)
        let registration = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        registered = registration?["path"] as? String == Bundle.main.executablePath
            && registration?["name"] as? String == NetworkChannel.host
        hasExtension = FileManager.default.fileExists(atPath: extensionFolder.appendingPathComponent("manifest.json").path)
    }
}
