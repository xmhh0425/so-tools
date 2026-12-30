import Foundation

@main
struct SettingsManagerBehavior {
    static func main() throws {
        let fixture = try Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/settings-mixed.json"))
        let original = try decode(fixture)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        // The editor toggles preserve unrelated handlers, group metadata, and events.
        var draft = original
        SettingsManager.setNotificationHooks(in: &draft, enabled: true, port: 23456)
        expect(SettingsManager.notificationHooksPresent(in: draft), "enabled hooks should be healthy")
        assertOtherToolsPreserved(draft)
        let enabled = try encode(draft)
        SettingsManager.setNotificationHooks(in: &draft, enabled: true, port: 23456)
        expect(try encode(draft) == enabled, "enabling twice should be idempotent")
        SettingsManager.setNotificationHooks(in: &draft, enabled: false, port: 23456)
        expect(!SettingsManager.notificationHooksPresent(in: draft), "disabled hooks should be absent")
        assertOtherToolsPreserved(draft)
        expect(!handlers(draft, event: "Stop").contains(where: SettingsManager.isManagedNotificationHandler), "disable should remove only app handlers")

        // Desktop repair uses the same handler ownership and preserves HTTP encoding.
        let path = temporary.appendingPathComponent("settings.json")
        let manager = SettingsManager(settingsPath: path)
        try fixture.write(to: path)
        try manager.repairManaged()
        let repaired = try decode(Data(contentsOf: path))
        assertOtherToolsPreserved(repaired)
        expect(manager.checkHealth().isHealthy, "repair should restore all managed settings")
        expect(Set(manager.checkHealth().items.map(\.id)).count == 4, "health items need unique IDs for all four events")
        expect(handlers(repaired, event: "Stop").filter(SettingsManager.isManagedNotificationHandler).count == 1, "HTTP and command bridges should not duplicate notifications")
        expect(handlers(repaired, event: "Stop").contains { $0["timeout"] as? Int == 4 }, "existing HTTP options should survive repair")
        expect((repaired["statusLine"] as? [String: Any])?["padding"] as? Int == 2, "status line options should survive repair")
        expect((repaired["statusLine"] as? [String: Any])?["command"] as? String == "bash /custom/statusline.sh", "desktop repair should preserve a custom status line")
        expect(try Data(contentsOf: path.appendingPathExtension("bak")) == fixture, "backup should contain the complete original")
        expect(!(repaired["hooks"] as! [String: Any]).keys.contains("UserPromptExpansion"), "obsolete tracker hooks should be removed")
        expect(handlers(repaired, event: "PreToolUse").count == 1, "obsolete Skill hook should be removed without losing the other tool")
        try manager.repairManaged()
        expect(try encode(decode(Data(contentsOf: path))) == encode(repaired), "desktop repair should be idempotent")

        // Generic hook editing also preserves siblings and unrelated HTTP endpoints.
        try fixture.write(to: path)
        let config = HookConfig(event: "Stop", matcher: "", type: .command, target: "bash /new/notify/notify-cc-tools.sh")
        try manager.ensureHook(config)
        assertOtherToolsPreserved(try decode(Data(contentsOf: path)))
        try manager.uninstallHook(event: "Stop", targetContains: config.target)
        assertOtherToolsPreserved(try decode(Data(contentsOf: path)))

        // Invalid settings must never silently turn into an empty dictionary.
        for invalid in ["{broken", "[]", "{\"hooks\": []}"] {
            let data = Data(invalid.utf8)
            try data.write(to: path)
            do {
                try manager.repairManaged()
                preconditionFailure("invalid settings must reject repair")
            } catch {}
            expect(try Data(contentsOf: path) == data, "invalid settings must remain untouched")
            do {
                try manager.ensureHook(config)
                preconditionFailure("invalid settings must reject hook installation")
            } catch {}
            expect(try Data(contentsOf: path) == data, "invalid settings must remain untouched after hook installation")
        }

        // A fresh install can create its settings directory.
        let fresh = SettingsManager(settingsPath: temporary.appendingPathComponent("new/.claude/settings.json"))
        try fresh.repairManaged()
        expect(fresh.checkHealth().isHealthy, "first install should create its parent directory")

        // Quoted paths with spaces and apostrophes resolve back to the source repo.
        let repository = temporary.appendingPathComponent("a project's tools")
        try FileManager.default.createDirectory(at: repository.appendingPathComponent("statusline"), withIntermediateDirectories: true)
        try Data().write(to: repository.appendingPathComponent("statusline/statusline.sh"))
        let command = SettingsManager.scriptCommand(repository.appendingPathComponent("notify/notify-cc-tools.sh").path)
        let quoted = HookConfig(event: "Stop", matcher: "", type: .command, target: command)
        expect(SettingsManager.dedupIdentifier(from: command) == "notify-cc-tools.sh", "quoted script identity should be stable")
        expect(SettingsManager.resolveRepoBase(from: [quoted]) == repository.path, "repository discovery should handle quoted paths")

        // Prefer the new project directory while keeping existing installations working.
        let homeDirectory = temporary.appendingPathComponent("home")
        let preferred = homeDirectory.appendingPathComponent("AI/so-tools")
        expect(SettingsManager.resolveRepoBase(from: [], homeDirectory: homeDirectory) == preferred.path, "fresh installs should default to so-tools")
        for name in ["claude-tools", "so-cc-tools", "so-tools"] {
            let candidate = homeDirectory.appendingPathComponent("AI/\(name)")
            try FileManager.default.createDirectory(at: candidate.appendingPathComponent("statusline"), withIntermediateDirectories: true)
            try Data().write(to: candidate.appendingPathComponent("fix-settings.sh"))
            try Data().write(to: candidate.appendingPathComponent("statusline/statusline.sh"))
            expect(SettingsManager.resolveRepoBase(from: [], homeDirectory: homeDirectory) == candidate.path, "newer directory names should take priority")
            let target = SettingsManager.scriptCommand(candidate.appendingPathComponent("notify/notify-cc-tools.sh").path)
            let hook = HookConfig(event: "Stop", matcher: "", type: .command, target: target)
            expect(hook.isProjectHook, "new and legacy project paths should be recognized")
            expect(SettingsManager.resolveRepoBase(from: [hook], homeDirectory: homeDirectory) == candidate.path, "existing valid hook paths should remain usable")
        }
        expect(SettingsManager.resolveRepoBase(from: [quoted], homeDirectory: homeDirectory) == repository.path, "existing paths should take priority over default locations")

        // A third-party URL or an event's wrong endpoint cannot satisfy health.
        var wrong: [String: Any] = [:]
        SettingsManager.setNotificationHooks(in: &wrong, enabled: true, port: 18765)
        var hooks = wrong["hooks"] as! [String: Any]
        hooks["Stop"] = [["hooks": [["type": "http", "url": "https://example.invalid/hook/stop"]]]]
        wrong["hooks"] = hooks
        expect(!SettingsManager.notificationHooksPresent(in: wrong), "remote endpoints do not belong to this app")
        hooks["Stop"] = [["hooks": [["type": "http", "url": "http://127.0.0.1:18765/hook/notification"]]]]
        wrong["hooks"] = hooks
        expect(!SettingsManager.notificationHooksPresent(in: wrong), "endpoint must match its event")
        print("SettingsManager：混合 hook、幂等修复、备份、无效配置保护、路径解析检查通过")
    }

    private static func handlers(_ settings: [String: Any], event: String) -> [[String: Any]] {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return (hooks[event] as? [[String: Any]] ?? []).flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
    }

    private static func assertOtherToolsPreserved(_ settings: [String: Any]) {
        let hooks = settings["hooks"] as! [String: Any]
        expect(handlers(settings, event: "Stop").contains { $0["command"] as? String == "other-tool --stop" && $0["timeout"] as? Int == 12 }, "sibling command hook should be preserved")
        expect(handlers(settings, event: "Stop").contains { $0["url"] as? String == "https://example.invalid/hook/stop" }, "third-party HTTP hook should be preserved")
        expect((hooks["Stop"] as! [[String: Any]])[0]["custom"] as? String == "preserve-group", "group options should be preserved")
        expect(handlers(settings, event: "PreToolUse").contains { $0["command"] as? String == "other-tool --skill" }, "unrelated Skill hooks should be preserved")
        expect(handlers(settings, event: "SessionStart").count == 1, "unrelated events should be preserved")
        expect((settings["env"] as? [String: String])?["CUSTOM_SETTING"] == "preserve-me", "unrelated settings should be preserved")
    }

    private static func decode(_ data: Data) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    private static func encode(_ settings: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])
    }

    private static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
    }
}
