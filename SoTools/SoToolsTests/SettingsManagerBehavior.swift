import Foundation

@main
struct SettingsManagerBehavior {
    typealias Object = SettingsManager.Object

    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("settings.json")
        let script = directory.appendingPathComponent("a project's statusline.sh")
        try Data().write(to: script)
        let manager = SettingsManager(settingsPath: path, script: script, previousPort: 23456)
        let migrated = try manager.repairManaged(installStatusLine: false)
        precondition(!migrated && !FileManager.default.fileExists(atPath: path.path))
        try manager.repairManaged()
        let installed = try SettingsManager.decode(Data(contentsOf: path))
        precondition(manager.statusLine(in: installed) == .bundled && installed["hooks"] == nil)

        let fixture = try Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/settings-mixed.json"))
        try fixture.write(to: path)
        try manager.repairManaged()
        let data = try Data(contentsOf: path)
        let settings = try SettingsManager.decode(data)
        let original = try SettingsManager.decode(fixture)
        let hooks = settings["hooks"] as! Object
        precondition(manager.statusLine(in: settings) == .custom)
        for key in ["env", "statusLine"] {
            precondition((settings[key] as! NSDictionary).isEqual(original[key]))
        }
        let stop = hooks["Stop"] as! [Object]
        precondition(stop.count == 1 && stop[0]["custom"] as? String == "preserve-group")
        let handlers = stop[0]["hooks"] as! [Object]
        precondition(handlers.count == 2 && handlers[0]["timeout"] as? Int == 12)
        precondition(handlers[1]["url"] as? String == "https://example.invalid/hook/stop")
        let alerts = hooks["Notification"] as! [Object]
        precondition(alerts[0]["matcher"] as? String == "permission_prompt")
        precondition((alerts[0]["hooks"] as! [Object]).count == 1)
        precondition(hooks["UserPromptExpansion"] == nil && hooks["SessionStart"] != nil)
        let repeated = try manager.repairManaged()
        let backup = try Data(contentsOf: path.appendingPathExtension("bak"))
        precondition(!repeated && backup == fixture, "a no-op repair must not destroy the original backup")

        let others: [Object] = [
            ["type": "http", "url": "http://localhost:1234/hook/stop"],
            ["type": "http", "url": "http://127.0.0.1:18765/hook/notification"],
            ["type": "http", "url": "http://localhost:18765/hook/stop?custom=1"],
            ["type": "command", "command": "bash /other/notify-cc-tools.sh"],
            ["type": "command", "command": "echo /old/notify/notify-cc-tools.sh"],
            ["type": "command", "command": "bash /old/notify/notify-cc-tools.sh && another-tool"]
        ]
        let owned: [Object] = [
            ["type": "http", "url": "http://localhost:23456/hook/stop"],
            ["type": "http", "url": "http://[::1]:18765/hook/stop"],
            ["type": "command", "command": "bash '~/AI/so-cc-tools/notify/notify-osc.sh'"],
            ["type": "command", "command": "bash /old/notify/notify-claude-notify.sh"]
        ]
        var mixed: Object = ["hooks": ["Stop": [["hooks": others + owned], ["hooks": []]]]]
        manager.removeRetiredHooks(from: &mixed)
        let result = (mixed["hooks"] as! Object)["Stop"] as! [Object]
        precondition(result.count == 2 && (result[0]["hooks"] as! NSArray).isEqual(to: others))

        for name in ["so-tools", "so-cc-tools", "claude-tools"] {
            let old: Object = ["statusLine": ["command": "bash ~/AI/\(name)/statusline/statusline.sh", "padding": 3]]
            try SettingsManager.encode(old).write(to: path)
            try manager.repairManaged(installStatusLine: false)
            let upgraded = try SettingsManager.decode(Data(contentsOf: path))
            precondition(manager.statusLine(in: upgraded) == .bundled)
            precondition((upgraded["statusLine"] as! Object)["padding"] as? Int == 3)
        }
        do {
            try manager.save(Data("{}".utf8), replacing: data)
            preconditionFailure("stale drafts must not overwrite an external change")
        } catch SettingsManager.Failure.changed {}
        print("SettingsManager：安装、选择性迁移、备份、幂等修复和写入冲突检查通过")
    }
}
