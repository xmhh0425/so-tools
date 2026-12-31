import Foundation

@main
struct SettingsWatcherBehavior {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: path)
        var changes = 0
        let watcher = SettingsWatcher(fileURL: path)
        watcher.onChange = { changes += 1 }
        watcher.start()
        defer { watcher.stop() }
        pump(for: 0.2)

        try Data("{\"external\":1}".utf8).write(to: path, options: .atomic)
        waitUntil("external atomic writes should be observed") { changes == 1 }

        let saved = Data("{\"self\":true}".utf8)
        try saved.write(to: path, options: .atomic)
        watcher.recordWrite(saved)
        pump(for: 0.8)
        precondition(changes == 1, "the app's own writes should not report external drift")

        try Data("{\"external\":2}".utf8).write(to: path, options: .atomic)
        waitUntil("watching must survive the app's atomic file replacement") { changes == 2 }
        try FileManager.default.removeItem(at: path)
        waitUntil("deletions should be observed") { changes == 3 }
        try Data("{}".utf8).write(to: path, options: .atomic)
        waitUntil("re-created settings should be observed") { changes == 4 }
        watcher.stop()

        let script = directory.appendingPathComponent("statusline.sh")
        try Data().write(to: script)
        let manager = SettingsManager(settingsPath: path, script: script, previousPort: nil)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(manager: manager, defaults: defaults)
        store.repair()
        store.autoFixOnDrift = true
        store.updateDraft { settings in
            var line = settings["statusLine"] as! SettingsManager.Object
            line["refreshInterval"] = 13
            settings["statusLine"] = line
        }
        store.save()
        try Data(#"{"theme":"dark"}"#.utf8).write(to: path, options: .atomic)
        waitUntil("a prompt external rewrite should restore only the status line") {
            store.parsedDraft?["theme"] as? String == "dark" && store.statusLine == .bundled
        }
        precondition((store.parsedDraft?["statusLine"] as? SettingsManager.Object)?["refreshInterval"] as? Int == 13)
        precondition(store.parsedDraft?["hooks"] == nil)
        store.updateDraft { $0.removeValue(forKey: "statusLine") }
        store.save()
        try Data(#"{"theme":"light"}"#.utf8).write(to: path, options: .atomic)
        waitUntil("explicit disable should survive further writes") { store.parsedDraft?["theme"] as? String == "light" }
        precondition(store.statusLine == .disabled)
        store.draft = "{}"
        try Data(#"{"theme":"external"}"#.utf8).write(to: path, options: .atomic)
        waitUntil("external edits must not replace a draft") { store.conflict }
        store.save()
        let external = try Data(contentsOf: path)
        precondition(store.draft == "{}" && external == Data(#"{"theme":"external"}"#.utf8))
        print("SettingsWatcher：原子替换、重建、自动修复、手动停用与草稿冲突检查通过")
    }

    private static func pump(for duration: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(duration))
    }

    private static func waitUntil(_ message: String, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline { pump(for: 0.02) }
        precondition(condition(), message)
    }
}
