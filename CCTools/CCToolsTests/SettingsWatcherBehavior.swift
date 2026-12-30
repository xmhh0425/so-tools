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

        watcher.beginSelfWrite()
        try Data("{\"self\":true}".utf8).write(to: path, options: .atomic)
        watcher.endSelfWrite()
        pump(for: 0.8)
        precondition(changes == 1, "the app's own writes should not report external drift")

        try Data("{\"external\":2}".utf8).write(to: path, options: .atomic)
        waitUntil("watching must survive the app's atomic file replacement") { changes == 2 }
        print("SettingsWatcher：原子替换、自写入抑制和后续外部修改检查通过")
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
