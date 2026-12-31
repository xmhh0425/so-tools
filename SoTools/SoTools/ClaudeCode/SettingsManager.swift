import Foundation

/// The editor, installer and command-line repair share a single settings writer.
final class SettingsManager {
    typealias Object = [String: Any]

    enum StatusLine: Equatable {
        case disabled, bundled, legacy, custom, invalid

        var label: String {
            switch self {
            case .disabled: return "未启用"
            case .bundled: return "已启用"
            case .legacy: return "需要迁移"
            case .custom: return "自定义命令"
            case .invalid: return "配置异常"
            }
        }
    }

    enum Failure: LocalizedError {
        case invalid, changed, missingScript

        var errorDescription: String? {
            switch self {
            case .invalid: return "请检查 JSON 格式。设置、hooks 和 statusLine 应为对象。"
            case .changed: return "文件已被外部修改。请先复制需要保留的修改，再重新加载。"
            case .missingScript: return "找不到内置状态栏脚本，请检查应用是否完整。"
            }
        }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static var defaultPath: URL {
        if let path = ProcessInfo.processInfo.environment["CC_TOOLS_SETTINGS_PATH"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return home.appendingPathComponent(".claude/settings.json")
    }

    static var previousPort: Int? {
        let override = ProcessInfo.processInfo.environment["CC_TOOLS_PORT_FILE"]
        let path = override.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".config/cc-tools/port")
        if let text = try? String(contentsOf: path, encoding: .utf8),
           let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           (1...65535).contains(port) { return port }
        guard override == nil,
              let port = UserDefaults.standard.persistentDomain(forName: "com.cc-tools.app")?["port"] as? Int,
              (1...65535).contains(port) else { return nil }
        return port
    }

    let settingsPath: URL
    private let script: URL
    private let previousPort: Int?
    weak var watcher: SettingsWatcher?

    init(settingsPath: URL = SettingsManager.defaultPath,
         script: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/statusline.sh"),
         previousPort: Int? = SettingsManager.previousPort) {
        self.settingsPath = settingsPath.resolvingSymlinksInPath()
        self.script = script
        self.previousPort = previousPort
    }

    var defaultStatusLineCommand: String {
        "bash '\(script.path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    static func decode(_ data: Data) throws -> Object {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw Failure.invalid
        }
        for key in ["hooks", "statusLine"] {
            if let field = object[key], !(field is NSNull || field is Object) {
                throw Failure.invalid
            }
        }
        return object
    }

    static func encode(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func read() throws -> Data? {
        do { return try Data(contentsOf: settingsPath) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func statusLine(in settings: Object) -> StatusLine {
        guard let line = settings["statusLine"] as? Object else { return .disabled }
        guard let command = line["command"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .invalid }
        guard let path = Self.scriptPath(command) else { return .custom }
        if path == script.path { return .bundled }
        if path.hasSuffix("/So Tools.app/Contents/Resources/statusline.sh") { return .legacy }
        let suffix = "/statusline/statusline.sh"
        if path.hasSuffix(suffix) {
            let root = String(path.dropLast(suffix.count))
            if ["so-tools", "so-cc-tools", "claude-tools"].contains((root as NSString).lastPathComponent)
                || hasLegacyScript(in: settings, root: root) {
                return .legacy
            }
        }
        return .custom
    }

    func enableStatusLine(in settings: inout Object) {
        var line = settings["statusLine"] as? Object ?? [:]
        line["type"] = "command"
        line["command"] = defaultStatusLineCommand
        if line["refreshInterval"] as? Int == nil { line["refreshInterval"] = 5 }
        settings["statusLine"] = line
    }

    /// Migration leaves an intentionally absent status line off. Explicit repair can enable it.
    @discardableResult
    func repairManaged(installStatusLine: Bool = true) throws -> Bool {
        let before = try read()
        if before == nil && !installStatusLine { return false }
        var settings = try before.map(Self.decode) ?? [:]
        let original = try Self.encode(settings)
        let state = statusLine(in: settings)
        if state == .legacy || (installStatusLine && state != .custom) {
            guard FileManager.default.isReadableFile(atPath: script.path) else { throw Failure.missingScript }
            enableStatusLine(in: &settings)
        }
        removeRetiredHooks(from: &settings)
        let updated = try Self.encode(settings)
        guard updated != original else { return false }
        try save(updated, replacing: before)
        return true
    }

    /// Reject stale editor drafts and concurrent repairs before replacing the file.
    func save(_ data: Data, replacing original: Data?) throws {
        _ = try Self.decode(data)
        let directory = settingsPath.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard try read() == original else { throw Failure.changed }
        guard data != original else { return }
        if let original {
            try Self.replace(original, at: settingsPath.appendingPathExtension("bak"))
        }
        guard try read() == original else { throw Failure.changed }
        try Self.replace(data, at: settingsPath)
        watcher?.recordWrite(data)
    }

    private static func replace(_ data: Data, at destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".so-tools-\(UUID().uuidString)")
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: temporary) }
        guard fileManager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // MARK: - Upgrade from CC Tools

    private static let endpoints = [
        "Stop": "/hook/stop", "Notification": "/hook/notification",
        "StopFailure": "/hook/stopfailure", "UserPromptSubmit": "/hook/userpromptsubmit"
    ]
    private static let trackers = [
        "PreToolUse": "/statusline/hook-pre-skill.sh",
        "UserPromptExpansion": "/statusline/hook-skill-tracker.sh"
    ]
    private static let bridges = ["notify-cc-tools.sh", "notify-claude-notify.sh", "notify-osc.sh"]

    private func hasLegacyScript(in settings: Object, root: String) -> Bool {
        guard let hooks = settings["hooks"] as? Object else { return false }
        for event in Self.endpoints.keys {
            for group in hooks[event] as? [Object] ?? [] {
                for handler in group["hooks"] as? [Object] ?? [] {
                    guard let command = handler["command"] as? String, let path = Self.scriptPath(command) else { continue }
                    if Self.bridges.contains(where: { path == root + "/notify/" + $0 }) { return true }
                }
            }
        }
        return false
    }

    /// Preserve nonstandard groups, siblings, matchers and metadata, including pre-existing empty groups.
    @discardableResult
    func removeRetiredHooks(from settings: inout Object) -> Bool {
        guard var hooks = settings["hooks"] as? Object else { return false }
        var changed = false
        for event in Array(Self.endpoints.keys) + Self.trackers.keys {
            guard let groups = hooks[event] as? [Any], !groups.isEmpty else { continue }
            let kept = groups.compactMap { item -> Any? in
                guard var group = item as? Object, let entries = group["hooks"] as? [Any] else { return item }
                let remaining = entries.filter { entry in
                    guard let handler = entry as? Object else { return true }
                    return !isRetired(handler, event: event)
                }
                guard remaining.count != entries.count else { return item }
                changed = true
                guard !remaining.isEmpty else { return nil }
                group["hooks"] = remaining
                return group
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        if changed { settings["hooks"] = hooks.isEmpty ? nil : hooks }
        return changed
    }

    private func isRetired(_ handler: Object, event: String) -> Bool {
        if handler["type"] as? String == "command",
           let command = handler["command"] as? String, let path = Self.scriptPath(command) {
            if let tracker = Self.trackers[event] { return path.hasSuffix(tracker) }
            return Self.bridges.contains { path.hasSuffix("/notify/" + $0) }
        }
        guard handler["type"] as? String == "http", let endpoint = Self.endpoints[event],
              let address = handler["url"] as? String, let url = URLComponents(string: address),
              url.scheme == "http", ["127.0.0.1", "localhost", "[::1]", "::1"].contains(url.host),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let port = url.port, port == 18765 || port == previousPort else { return false }
        return url.path == endpoint
    }

    /// Only recognize a complete standalone script invocation, never an arbitrary shell pipeline.
    private static func scriptPath(_ command: String) -> String? {
        var path = command.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["bash ", "/bin/bash ", "sh ", "/bin/sh "] where path.hasPrefix(prefix) {
            path = String(path.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if path.hasPrefix("'") && path.hasSuffix("'") {
            let body = String(path.dropFirst().dropLast())
            guard !body.replacingOccurrences(of: "'\\''", with: "").contains("'") else { return nil }
            path = body.replacingOccurrences(of: "'\\''", with: "'")
        } else if path.hasPrefix("\"") && path.hasSuffix("\"") {
            path = String(path.dropFirst().dropLast())
            guard !path.contains("\"") else { return nil }
        } else if path.rangeOfCharacter(from: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\";&|<>"))) != nil {
            return nil
        }
        guard ["/", "~/", "./", "$HOME/", "${HOME}/"].contains(where: path.hasPrefix) else { return nil }
        return path
    }
}
