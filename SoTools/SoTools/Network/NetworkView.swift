import SwiftUI

struct NetworkView: View {
    let network: WiFiMonitor
    @State private var name = ""

    var body: some View {
        let snapshot = network.snapshot
        Form {
            Section("网络保护") {
                Toggle("启用网络保护", isOn: Binding(
                    get: { network.protection.mode != .disabled },
                    set: { network.setProtection($0 ? "enable" : "disable") }
                )).toggleStyle(.switch)
                switch network.protection.mode {
                case .enabled:
                    Menu("临时暂停") {
                        Button("暂停 15 分钟") { network.setProtection("15m") }
                        Button("暂停 1 小时") { network.setProtection("1h") }
                        Button("暂停至 Chrome 重启") { network.setProtection("session") }
                            .disabled(network.browserSession == nil)
                    }.fixedSize()
                case .disabled:
                    Text("保护已关闭，允许网页联网").foregroundStyle(.secondary)
                case .timed, .session:
                    HStack {
                        if let end = network.protection.untilMs {
                            Text("已暂停，\(Date(timeIntervalSince1970: Double(end) / 1000), style: .time) 恢复")
                        } else {
                            Text("已暂停，Chrome 重启后恢复")
                        }
                        Spacer()
                        Button("立即恢复") { network.setProtection("enable") }
                    }
                }
                if let error = network.protectionError { Text(error).foregroundStyle(.red) }
            }
            Section("当前网络") {
                LabeledContent("WiFi 名称", value: snapshot.networkName)
                HStack {
                    Label(snapshot.description, systemImage: snapshot.verdict == "unknown" ? "wifi.exclamationmark" : "wifi")
                    Spacer()
                    if snapshot.reason.hasPrefix("location_") {
                        Button(snapshot.reason == "location_required" ? "允许读取 WiFi" : "打开定位设置") {
                            network.requestPermission()
                        }
                    }
                    Button("重新检测") { network.refresh() }
                }
                LabeledContent("Chrome 请求规则", value: network.rules.rawValue)
            }
            Section {
                ForEach(network.policy?.blockedSSIDs ?? [], id: \.self) { ssid in
                    LabeledContent(ssid, value: "内置策略")
                }
                ForEach(network.additionalSSIDs, id: \.self) { ssid in
                    HStack {
                        Text(ssid)
                        Spacer()
                        Button("移除") { network.setBlocked(ssid, blocked: false) }
                    }
                }
                HStack {
                    TextField("添加受限制的 WiFi 名称", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addNetwork)
                    Button("添加", action: addNetwork).disabled(!canAdd)
                }
            } header: {
                Text("受限制的 WiFi")
            } footer: {
                Text("保护生效时，连接列表中的任一网络，或无法确认 WiFi 名称时，扩展会阻止新网页请求。已建立的连接可能继续传输数据。")
            }
        }
        .formStyle(.grouped)
    }

    private var canAdd: Bool {
        NetworkPolicy.validSSID(name) && !network.blockedSSIDs.contains(name) && network.policy != nil
    }

    private func addNetwork() {
        guard canAdd else { return }
        network.setBlocked(name, blocked: true)
        name = ""
    }
}
