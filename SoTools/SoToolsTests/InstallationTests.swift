import Foundation

private final class TestServices: InstallationServices {
    var isLoaded = false
    var failNextLoad = false
    var quits = 0

    func quitApplications(includingLegacyEditor: Bool) { quits += 1 }
    func unload() { isLoaded = false }
    func load(_ agent: URL) throws {
        precondition(FileManager.default.fileExists(atPath: agent.path))
        if failNextLoad {
            failNextLoad = false
            throw InstallationError("模拟启动项加载失败")
        }
        isLoaded = true
    }
}

@main
struct InstallationTests {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let dist = root.appendingPathComponent("test release")
        try files.copyItem(at: URL(fileURLWithPath: ".build/dist"), to: dist)
        let home = root.appendingPathComponent("temporary user")
        let services = TestServices()
        let manager = IntegrationManager(home: home, package: dist.appendingPathComponent("So Tools.app"), services: services)
        let installed = IntegrationManager(home: home, package: manager.app, services: services)
        guard let policy = NetworkPolicy.load(from: manager.package) else { fatalError("缺少打包策略") }
        let settings = home.appendingPathComponent(".claude/settings.json")
        let localState = manager.chrome.appendingPathComponent("Local State")
        let host = manager.host
        let agent = manager.agent

        func write(_ data: Data, at url: URL) throws {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func install() throws { _ = try manager.install(settingsPath: settings, previousPort: nil) }
        func expectFailure(_ part: String, _ body: () throws -> Void) {
            do {
                try body()
                preconditionFailure("应拒绝安装：\(part)")
            } catch {
                precondition(error.localizedDescription.contains(part), error.localizedDescription)
            }
        }
        func assertContents(_ url: URL, _ expected: Data) throws {
            let actual = try Data(contentsOf: url)
            precondition(actual == expected, "意外修改了 \(url.lastPathComponent)")
        }

        precondition(manager.canInstall && !installed.canInstall)
        try write(Data("{}".utf8), at: localState)
        expectFailure("目标 Chrome 资料", install)
        precondition(services.quits == 0 && !manager.exists(manager.app))
        let profile = ["profile": ["info_cache": [policy.targetProfile: ["user_name": policy.targetAccount]]]]
        let chromeData = try JSONSerialization.data(withJSONObject: profile)
        try write(chromeData, at: localState)
        let background = manager.packagedExtension.appendingPathComponent("background.js")
        let original = try Data(contentsOf: background)
        try write(Data("changed".utf8), at: background)
        expectFailure("签名验证", install)
        precondition(services.quits == 0 && !manager.exists(host))
        try write(original, at: background)
        let foreign = try JSONSerialization.data(withJSONObject: ["name": "other"])
        try write(foreign, at: host)
        expectFailure("其他程序", install)
        expectFailure("其他程序", manager.uninstall)
        try assertContents(host, foreign)
        try files.removeItem(at: host)

        // Simulate a new installation with no Claude settings or pre-existing launch service.
        try install()
        precondition(installed.isRegistered && installed.loginConfigured && services.isLoaded)
        precondition(!manager.exists(settings) && manager.isOwnedExtension(manager.installedExtension))
        let browserPolicy = try manager.json(manager.installedExtension.appendingPathComponent("policy.json"))
        precondition(browserPolicy["targetAccount"] == nil && browserPolicy["targetProfile"] == nil)
        try manager.uninstall()
        precondition(!manager.exists(host) && !manager.exists(agent) && !services.isLoaded)
        try manager.uninstall()
        try files.removeItem(at: manager.app)

        // Recreate an old deployment and force failure after all destination swaps.
        let legacyInfo = manager.legacyApp.appendingPathComponent("Contents/Info.plist")
        let legacy = ["CFBundleIdentifier": NetworkChannel.appID, "CFBundleExecutable": "ChromeWiFiGuard"]
        let legacyData = try PropertyListSerialization.data(fromPropertyList: legacy, format: .xml, options: 0)
        try write(legacyData, at: legacyInfo)
        let oldHost = try JSONSerialization.data(withJSONObject: ["name": NetworkChannel.host, "path": "old"])
        try write(oldHost, at: host)
        let oldAgent = try PropertyListSerialization.data(fromPropertyList: ["Label": NetworkChannel.appID], format: .xml, options: 0)
        try write(oldAgent, at: agent)
        let oldFile = manager.installedExtension.appendingPathComponent("background.js")
        try write(Data("old".utf8), at: oldFile)
        let priorSettings = Data(#"{"statusLine":{"command":"bash ~/AI/so-tools/statusline/statusline.sh"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash ~/AI/so-tools/notify/notify-cc-tools.sh"},{"type":"command","command":"keep"}]}]}}"#.utf8)
        try write(priorSettings, at: settings)
        services.isLoaded = true
        services.failNextLoad = true
        expectFailure("模拟启动项", install)
        precondition(services.isLoaded && !manager.exists(manager.app))
        try assertContents(host, oldHost)
        try assertContents(agent, oldAgent)
        try assertContents(legacyInfo, legacyData)
        try assertContents(oldFile, Data("old".utf8))
        try assertContents(settings, priorSettings)

        try install()
        precondition(!manager.exists(manager.legacyApp) && installed.isRegistered && installed.loginConfigured)
        let manifest = try manager.json(host)
        precondition(manifest["allowed_origins"] as? [String] == [NetworkChannel.origin])
        precondition(manifest["path"] as? String == manager.executable.path)
        try assertContents(oldFile, original)
        let migrated = try String(contentsOf: settings, encoding: .utf8)
        precondition(migrated.contains(manager.app.path) && migrated.contains("keep") && !migrated.contains("notify-cc-tools"))
        try install()
        try assertContents(settings, Data(migrated.utf8))
        try assertContents(settings.appendingPathExtension("bak"), priorSettings)
        try assertContents(localState, chromeData)
        try files.removeItem(at: dist)
        try files.removeItem(at: installed.installedExtension)
        try installed.syncExtension()
        try assertContents(oldFile, original)
        try write(Data("modified".utf8), at: oldFile)
        try installed.syncExtension()
        try assertContents(oldFile, original)
        let cache = installed.installedExtension.appendingPathComponent("_metadata/cache")
        try write(original, at: cache)
        try installed.syncExtension()
        try assertContents(cache, original)
        try installed.syncExtension(force: true)
        precondition(!installed.exists(cache) && installed.installedVersion != nil)
        try write(oldHost, at: host)
        precondition(!installed.isRegistered)
        try installed.repairRegistration()
        precondition(installed.isRegistered && installed.status()["target_matches"] as? Bool == true)
        let artifacts = files.enumerator(atPath: home.path)?.allObjects as? [String] ?? []
        precondition(!artifacts.contains(where: { $0.contains(".so-tools-") }))
        try installed.uninstall()
        precondition(!services.isLoaded && !installed.isRegistered && !installed.loginConfigured)
        precondition(installed.exists(installed.executable) && installed.isOwnedExtension(installed.installedExtension))
        try assertContents(settings, Data(migrated.utf8))
        print("Installation：安装、目标校验、版本配对、失败回滚、重复升级、配置迁移、独立修复和停用检查通过")
    }
}
