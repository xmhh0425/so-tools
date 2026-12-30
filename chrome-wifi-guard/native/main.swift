import AppKit
import CoreLocation
import CoreWLAN
import Darwin
import Foundation

let appID = "com.local.chrome-wifi-guard"
let refreshNotification = Notification.Name("com.local.chrome-wifi-guard.refresh")
let supportURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Chrome WiFi Guard", isDirectory: true)
let defaultStateURL = supportURL.appendingPathComponent("status.json")
let applicationURL = Bundle.main.bundleURL
let policyURL = Bundle.main.resourceURL!.appendingPathComponent("policy.json")
let policy = (try? JSONSerialization.jsonObject(with: Data(contentsOf: policyURL))) as? [String: Any] ?? [:]
let protectedSSIDs = policy["blockedSSIDs"] as? [String] ?? ["ZYQ"]
let timeoutMs = policy["heartbeatTimeoutMs"] as? Double ?? 8000
func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

func makeUnknown(_ reason: String) -> [String: Any] {
    ["verdict": "unknown", "reason": reason, "ssids": [String]()]
}

// The bridge never reads WiFi or requests location itself. The independently
// launched application owns that permission, avoiding Chrome's TCC attribution.
final class NativeBridge {
    private let stateURL: URL
    private let testing: Bool
    private let instance = UUID().uuidString
    private var sequence = 0
    private var lastLaunch: TimeInterval = 0

    init(stateURL: URL, testing: Bool) {
        self.stateURL = stateURL
        self.testing = testing
    }

    private func launchHelper(setup: Bool) {
        guard !testing else { return }
        if !setup && !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", applicationURL.path] + (setup ? ["--args", "--setup"] : [])
        process.standardOutput = FileHandle.standardError
        process.standardError = FileHandle.standardError
        try? process.run()
    }

    private func readState() -> [String: Any] {
        guard let data = try? Data(contentsOf: stateURL),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              state["protocolVersion"] as? Int == 1,
              let written = state["updatedAtMs"] as? Double,
              let uptime = state["uptimeMs"] as? Double,
              let verdict = state["verdict"] as? String,
              ["allow", "blocked", "unknown"].contains(verdict),
              let ssids = state["ssids"] as? [String],
              ssids.allSatisfy({ !$0.isEmpty }) else {
            return makeUnknown("helper_missing")
        }
        let wallAge = nowMs() - written
        let uptimeAge = ProcessInfo.processInfo.systemUptime * 1000 - uptime
        guard wallAge >= -1000, wallAge <= timeoutMs,
              uptimeAge >= 0, uptimeAge <= timeoutMs else {
            return makeUnknown("helper_stale")
        }
        var result = state
        result["helperAgeMs"] = max(0, wallAge)
        if ssids.contains(where: { protectedSSIDs.contains($0) }) {
            result["verdict"] = "blocked"
            result["reason"] = "protected_network"
        } else if verdict == "allow" && ssids.isEmpty {
            return makeUnknown("ssid_unavailable")
        }
        return result
    }

    private func send(_ payload: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var length = UInt32(body.count).littleEndian
        var message = withUnsafeBytes(of: &length) { Data($0) }
        message.append(body)
        do { try FileHandle.standardOutput.write(contentsOf: message) }
        catch { exit(0) }
    }

    private func readExactly(_ count: Int) -> Data? {
        var result = Data()
        while result.count < count {
            guard let chunk = try? FileHandle.standardInput.read(upToCount: count - result.count),
                  !chunk.isEmpty else { return nil }
            result.append(chunk)
        }
        return result
    }

    private func readCommands() {
        while let header = readExactly(4) {
            var length: UInt32 = 0
            for index in 0..<4 {
                let part = UInt32(header[index]) << UInt32(index * 8)
                length |= part
            }
            guard length > 0 && length <= 65536, let body = readExactly(Int(length)),
                  let value = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { exit(0) }
            if value["type"] as? String == "open_setup" {
                launchHelper(setup: true)
            } else if value["type"] as? String == "refresh" && !testing {
                DistributedNotificationCenter.default().postNotificationName(refreshNotification, object: appID, userInfo: nil, deliverImmediately: true)
            }
        }
        // Chrome closed the port: exit this bridge, leaving the menu application alone.
        exit(0)
    }

    func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.global(qos: .utility).async { self.readCommands() }
        while true {
            var state = readState()
            if ["helper_missing", "helper_stale"].contains(state["reason"] as? String ?? ""),
               Date().timeIntervalSince1970 - lastLaunch > 30 {
                launchHelper(setup: false)
                lastLaunch = Date().timeIntervalSince1970
            }
            sequence += 1
            state["protocolVersion"] = 1
            state["hostInstance"] = instance
            state["sequence"] = sequence
            state["sentAtMs"] = nowMs()
            send(state)
            Thread.sleep(forTimeInterval: 1)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, CLLocationManagerDelegate, CWEventDelegate {
    private let location = CLLocationManager()
    private let wifi = CWWiFiClient.shared()
    private let instance = UUID().uuidString
    private var revision = 0
    private var generation = 0
    private var sleeping = false
    private var lastTick = Date()
    private var statusItem: NSStatusItem!
    private var status: [String: Any] = makeUnknown("starting")
    private var window: NSWindow?
    private var detailLabel: NSTextField?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportURL.path)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "WiFi 停"
        statusItem.button?.toolTip = "Chrome WiFi Guard"
        location.delegate = self
        wifi.delegate = self
        for event in [CWEventType.ssidDidChange, .linkDidChange, .powerDidChange] {
            do { try wifi.startMonitoringEvent(with: event) }
            catch { NSLog("WiFi Guard monitor registration failed: %@", String(describing: error)) }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            self.sleeping = true
            self.generation += 1
            self.publish(makeUnknown("sleeping"))
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            self.sleeping = false
            self.networkChanged()
        })
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refreshRequested), name: refreshNotification, object: appID)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let gap = Date().timeIntervalSince(self.lastTick)
            self.lastTick = Date()
            if gap > 5 { self.networkChanged() } else { self.evaluate() }
        }
        publish(makeUnknown("starting"))
        evaluate()
        if CommandLine.arguments.contains("--setup") { showSetup() }
    }

    private func evaluate() {
        guard !sleeping else { publish(makeUnknown("sleeping")); return }
        guard CLLocationManager.locationServicesEnabled() else { publish(makeUnknown("location_disabled")); return }
        switch location.authorizationStatus {
        case .notDetermined: publish(makeUnknown("location_required")); return
        case .denied, .restricted: publish(makeUnknown("location_denied")); return
        case .authorizedAlways, .authorizedWhenInUse: break
        @unknown default: publish(makeUnknown("location_denied")); return
        }
        let interfaces = wifi.interfaces() ?? []
        let powered = interfaces.filter { $0.powerOn() }
        guard !interfaces.isEmpty else { publish(makeUnknown("no_wifi")); return }
        guard !powered.isEmpty else { publish(makeUnknown("wifi_off")); return }
        let names = powered.compactMap { $0.ssid() }.filter { !$0.isEmpty }
        let ssids = Array(Set(names)).sorted()
        if ssids.contains(where: { protectedSSIDs.contains($0) }) {
            publish(["verdict": "blocked", "reason": "protected_network", "ssids": ssids])
        } else if names.count != powered.count {
            publish(makeUnknown("ssid_unavailable"))
        } else {
            publish(["verdict": "allow", "reason": "other_network", "ssids": ssids])
        }
    }

    private func publish(_ state: [String: Any]) {
        var output = state
        revision += 1
        output["protocolVersion"] = 1
        output["helperInstance"] = instance
        output["revision"] = revision
        output["updatedAtMs"] = nowMs()
        output["uptimeMs"] = ProcessInfo.processInfo.systemUptime * 1000
        output["locationAuthorization"] = location.authorizationStatus.rawValue
        status = output
        do {
            let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
            try data.write(to: defaultStateURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: defaultStateURL.path)
        } catch { NSLog("WiFi Guard state write failed: %@", String(describing: error)) }
        updateMenu()
        detailLabel?.stringValue = summary()
    }

    private func summary() -> String {
        let names = (status["ssids"] as? [String] ?? []).joined(separator: "、")
        switch status["reason"] as? String {
        case "other_network": return "当前 WiFi：\(names)\n已确认是其他 WiFi，可允许目标 Chrome 资料联网。"
        case "protected_network": return "当前 WiFi：\(names)\n已连接受限制网络，目标 Chrome 资料应阻止新请求。"
        case "location_required": return "尚未允许读取 WiFi 名称。点击下方按钮，在 macOS 提示中允许定位访问。"
        case "location_denied": return "定位访问未开启。请在系统设置 → 隐私与安全性 → 定位服务中允许 Chrome WiFi Guard。"
        case "location_disabled": return "macOS 定位服务未开启。请先在系统设置中开启定位服务。"
        case "wifi_off": return "WiFi 已关闭，目标 Chrome 资料保持阻断。"
        case "ssid_unavailable": return "暂时无法读取 WiFi 名称，目标 Chrome 资料保持阻断。"
        case "sleeping": return "电脑正在休眠，目标 Chrome 资料保持阻断。"
        default: return "正在确认 WiFi 状态，目标 Chrome 资料保持阻断。"
        }
    }

    private func updateMenu() {
        let allowed = status["verdict"] as? String == "allow"
        statusItem.button?.title = allowed ? "WiFi 通" : "WiFi 停"
        let menu = NSMenu()
        let info = NSMenuItem(title: summary().replacingOccurrences(of: "\n", with: " "), action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(NSMenuItem.separator())
        for (title, selector) in [("WiFi 与权限设置…", #selector(showSetup)), ("重新检测", #selector(refreshRequested)), ("退出辅助程序", #selector(quit))] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        statusItem.menu = menu
    }

    private func networkChanged() {
        generation += 1
        let current = generation
        publish(makeUnknown("network_changing"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if self.generation == current { self.evaluate() }
        }
    }

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) { DispatchQueue.main.async { self.networkChanged() } }
    func linkDidChangeForWiFiInterface(withName interfaceName: String) { DispatchQueue.main.async { self.networkChanged() } }
    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) { DispatchQueue.main.async { self.networkChanged() } }
    func clientConnectionInterrupted() { DispatchQueue.main.async { self.networkChanged() } }
    func clientConnectionInvalidated() { DispatchQueue.main.async { self.networkChanged() } }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { DispatchQueue.main.async { self.networkChanged() } }

    @objc func refreshRequested() {
        if Thread.isMainThread { networkChanged() } else { DispatchQueue.main.async { self.networkChanged() } }
    }

    @objc func requestPermission() {
        if location.authorizationStatus == .notDetermined {
            NSApp.activate(ignoringOtherApps: true)
            location.requestAlwaysAuthorization()
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
        }
    }

    @objc func showSetup() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "Chrome WiFi Guard"
            panel.isReleasedWhenClosed = false
            let content = panel.contentView!
            let heading = NSTextField(labelWithString: "按 WiFi 管理 Laver 网页联网")
            heading.font = .systemFont(ofSize: 21, weight: .semibold)
            heading.frame = NSRect(x: 28, y: 263, width: 470, height: 30)
            content.addSubview(heading)
            let explanation = NSTextField(wrappingLabelWithString: "连接 ZYQ 时，扩展阻止 AI 资料的新网页请求；确认连接其他 WiFi 后恢复。辅助程序只在本机读取 WiFi 名称。")
            explanation.frame = NSRect(x: 28, y: 196, width: 464, height: 51)
            content.addSubview(explanation)
            let detail = NSTextField(wrappingLabelWithString: summary())
            detail.frame = NSRect(x: 28, y: 112, width: 464, height: 65)
            content.addSubview(detail)
            detailLabel = detail
            let button = NSButton(title: "允许读取 WiFi 名称…", target: self, action: #selector(requestPermission))
            button.bezelStyle = .rounded
            button.frame = NSRect(x: 24, y: 55, width: 210, height: 36)
            content.addSubview(button)
            let note = NSTextField(wrappingLabelWithString: "macOS 通过定位权限控制 WiFi 名称访问。网页已有连接及浏览器内部通信可能继续。")
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.frame = NSRect(x: 28, y: 10, width: 464, height: 34)
            content.addSubview(note)
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return true
    }

    @objc func quit() {
        publish(makeUnknown("helper_missing"))
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        publish(makeUnknown("helper_missing"))
    }
}

if CommandLine.arguments.contains("--native-host") || CommandLine.arguments.contains(where: { $0.hasPrefix("chrome-extension://") }) {
    let args = CommandLine.arguments
    var stateURL = defaultStateURL
    var testing = false
    if let index = args.firstIndex(of: "--test-state-file"), args.count > index + 1 {
        stateURL = URL(fileURLWithPath: args[index + 1])
        testing = true
    }
    NativeBridge(stateURL: stateURL, testing: testing).run()
} else {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}
