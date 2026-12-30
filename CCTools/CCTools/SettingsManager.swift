import Foundation
import os.log

/// Unified representation of a hook entry, covering both HTTP and command types.
struct HookConfig: Identifiable {
    let event: String       // e.g. "Stop", "Notification", "PreToolUse"
    let matcher: String     // e.g. "" or "Skill" or ".*"
    let type: HookType      // .http or .command
    let target: String      // URL for HTTP, script path for command

    enum HookType: String {
        case http
        case command
    }

    var id: String { "\(event)-\(target)" }

    /// Whether this hook is managed by this project (for display grouping).
    var isProjectHook: Bool {
        target.contains("so-tools") || target.contains("so-cc-tools")
            || target.contains("claude-tools") || target.contains("CCTools")
    }

    /// Extract a short display name from the target (e.g. script filename).
    var shortTarget: String {
        if type == .http {
            return "CC Tools"
        }
        return SettingsManager.dedupIdentifier(from: target)
    }
}

/// Full representation of the statusLine configuration.
struct StatusLineConfig {
    var enabled: Bool
    var command: String
    var refreshInterval: Int
}

/// One unit of config this tool manages.
struct ManagedHookSpec: Identifiable {
    let event: String           // "Stop", "PreToolUse", ...
    let matcher: String         // "", "Skill", ".*"
    let path: String
    let displayName: String

    var id: String { event }
}

/// Health status of the managed configuration.
struct ConfigHealth {
    struct Item: Identifiable {
        let id: String
        let event: String
        let label: String
        let isPresent: Bool
        let encoding: String?   // "http", "command", or nil
    }
    let items: [Item]
    let statusLinePresent: Bool

    var isHealthy: Bool {
        items.allSatisfy(\.isPresent) && statusLinePresent
    }

    var missingCount: Int {
        items.filter { !$0.isPresent }.count + (statusLinePresent ? 0 : 1)
    }

    /// Stable signature for edge-triggered transition detection.
    var signature: String {
        items.map { "\($0.event):\($0.isPresent ? 1 : 0)" }.joined(separator: ",")
            + "|sl:\(statusLinePresent ? 1 : 0)"
    }
}

/// Manages the full ~/.claude/settings.json: hooks, statusLine, and all other fields.
/// Preserves unknown fields — only touches what it understands.
final class SettingsManager {
    private let logger = Logger(subsystem: "com.cc-tools", category: "SettingsManager")

    /// Canonical list of hooks managed by this tool. Single source of truth.
    static let managedSpecs: [ManagedHookSpec] = [
        ManagedHookSpec(event: "Stop", matcher: "", path: "/hook/stop", displayName: "Stop（任务完成）"),
        ManagedHookSpec(event: "Notification", matcher: "", path: "/hook/notification", displayName: "Notification（等待输入）"),
        ManagedHookSpec(event: "StopFailure", matcher: "", path: "/hook/stopfailure", displayName: "StopFailure（API 错误）"),
        ManagedHookSpec(event: "UserPromptSubmit", matcher: "", path: "/hook/userpromptsubmit", displayName: "UserPromptSubmit（开始新一轮）"),
    ]
    static let notificationScript = "notify-cc-tools.sh"

    /// Public path for SettingsWatcher access.
    let settingsPath: URL

    init(settingsPath: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
            .appendingPathComponent("settings.json")) {
        self.settingsPath = settingsPath
    }

    /// Weak reference to watcher for self-write suppression.
    weak var watcher: SettingsWatcher?

    // MARK: - Read

    func readAllHooks() -> [HookConfig] {
        guard let settings = readSettings(),
              let hooks = settings["hooks"] as? [String: Any] else {
            return []
        }

        var result: [HookConfig] = []
        for (event, groups) in hooks {
            guard let groupList = groups as? [[String: Any]] else { continue }
            for group in groupList {
                let matcher = group["matcher"] as? String ?? ""
                guard let handlers = group["hooks"] as? [[String: Any]] else { continue }
                for handler in handlers {
                    if let url = handler["url"] as? String, handler["type"] as? String == "http" {
                        result.append(HookConfig(event: event, matcher: matcher, type: .http, target: url))
                    } else if let command = handler["command"] as? String, handler["type"] as? String == "command" {
                        result.append(HookConfig(event: event, matcher: matcher, type: .command, target: command))
                    }
                }
            }
        }
        return result
    }

    func readStatusLine() -> StatusLineConfig? {
        guard let settings = readSettings(),
              let sl = settings["statusLine"] as? [String: Any] else {
            return nil
        }
        return StatusLineConfig(
            enabled: true,
            command: sl["command"] as? String ?? "",
            refreshInterval: sl["refreshInterval"] as? Int ?? 5
        )
    }

    func readFullSettings() -> [String: Any]? {
        return readSettings()
    }

    func isHookInstalled(event: String, type: HookConfig.HookType? = nil, targetContains: String? = nil) -> Bool {
        let hooks = readAllHooks()
        return hooks.contains { hook in
            hook.event == event
                && (type == nil || hook.type == type)
                && (targetContains == nil || hook.target.contains(targetContains!))
        }
    }

    // MARK: - Health Check

    /// Check health of all managed config items. Accepts BOTH http and command encodings.
    func checkHealth() -> ConfigHealth {
        let settings = readSettings() ?? [:]
        let slPresent = readStatusLine()?.command.isEmpty == false

        let items: [ConfigHealth.Item] = Self.managedSpecs.map { spec in
            let matching = Self.notificationHandler(in: settings, spec: spec)
            return ConfigHealth.Item(
                id: spec.id,
                event: spec.event,
                label: spec.displayName,
                isPresent: matching != nil,
                encoding: matching?["type"] as? String
            )
        }

        return ConfigHealth(items: items, statusLinePresent: slPresent)
    }

    // MARK: - Repair

    var defaultStatusLineCommand: String {
        Self.scriptCommand("\(Self.resolveRepoBase(from: readAllHooks()))/statusline/statusline.sh")
    }

    /// Native one-click fix: backup, resolve repo path, install missing hooks + statusLine.
    func repairManaged() throws {
        var settings = try loadSettings()
        try backupSettings()
        let existing = readAllHooks()
        let repoBase = Self.resolveRepoBase(from: existing)

        // statusLine
        let existingSL = readStatusLine()
        let slCommand = existingSL?.command.isEmpty == false
            ? existingSL!.command
            : Self.scriptCommand("\(repoBase)/statusline/statusline.sh")
        let slInterval = existingSL?.refreshInterval ?? 5
        var statusLine = settings["statusLine"] as? [String: Any] ?? [:]
        statusLine.merge(["type": "command", "command": slCommand, "refreshInterval": slInterval]) { _, new in new }
        settings["statusLine"] = statusLine

        // Preserve native HTTP hooks; otherwise normalize the command bridge.
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        let notifyTarget = Self.scriptCommand("\(repoBase)/notify/\(Self.notificationScript)")
        for spec in Self.managedSpecs {
            var groups = hooks[spec.event] as? [[String: Any]] ?? []
            if Self.notificationHandler(in: settings, spec: spec, type: .http) != nil {
                groups = Self.removingHandlers(from: groups) { handler in
                    handler["type"] as? String == "command" && Self.isManagedNotificationHandler(handler)
                }
            } else {
                groups = Self.removingHandlers(from: groups, matching: Self.isManagedNotificationHandler)
                groups.append(["matcher": spec.matcher, "hooks": [["type": "command", "command": notifyTarget]]])
            }
            hooks[spec.event] = groups
        }
        Self.removeLegacyHooks(from: &hooks)
        settings["hooks"] = hooks
        try writeSettings(settings)

        logger.info("repairManaged completed")
    }

    /// Resolve the repo base directory from existing hooks or candidate paths.
    static func resolveRepoBase(
        from hooks: [HookConfig],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        // Try to find from existing hook targets
        for hook in hooks {
            if hook.type == .command && Self.dedupIdentifier(from: hook.target) == notificationScript {
                let scriptURL = URL(fileURLWithPath: Self.scriptPath(from: hook.target))
                // Walk up from script to repo root (script is in statusline/ or notify/)
                let repo = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
                if FileManager.default.fileExists(atPath: repo.appendingPathComponent("statusline/statusline.sh").path) {
                    return repo.path
                }
            }
        }

        // Fallback: candidate paths
        let home = homeDirectory.path
        let candidates = [
            "\(home)/AI/so-tools",
            "\(home)/AI/so-cc-tools",
            "\(home)/AI/claude-tools",
        ]
        for candidate in candidates {
            if FileManager.default.fileExists(atPath: "\(candidate)/fix-settings.sh") {
                return candidate
            }
        }

        // Last resort
        return "\(home)/AI/so-tools"
    }

    // MARK: - Write

    static func notificationHooksPresent(in settings: [String: Any]) -> Bool {
        managedSpecs.allSatisfy { notificationHandler(in: settings, spec: $0) != nil }
    }

    /// Shared by the editor toggles and repair logic. Match only this app endpoints.
    static func isManagedNotificationHandler(_ handler: [String: Any]) -> Bool {
        if handler["type"] as? String == "command" {
            return dedupIdentifier(from: handler["command"] as? String ?? "") == notificationScript
        }
        guard handler["type"] as? String == "http",
              let target = handler["url"] as? String, let url = URLComponents(string: target),
              url.scheme == "http", ["127.0.0.1", "localhost", "[::1]", "::1"].contains(url.host),
              url.query == nil, url.fragment == nil else { return false }
        return managedSpecs.contains { $0.path == url.path }
    }

    private static func notificationHandler(in settings: [String: Any], spec: ManagedHookSpec, type: HookConfig.HookType? = nil) -> [String: Any]? {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        for group in hooks[spec.event] as? [[String: Any]] ?? [] {
            guard ["", ".*"].contains(group["matcher"] as? String ?? "") else { continue }
            for handler in group["hooks"] as? [[String: Any]] ?? [] where isManagedNotificationHandler(handler) {
                if let type, handler["type"] as? String != type.rawValue { continue }
                if handler["type"] as? String == "command"
                    || URLComponents(string: handler["url"] as? String ?? "")?.path == spec.path {
                    return handler
                }
            }
        }
        return nil
    }

    static func setNotificationHooks(in settings: inout [String: Any], enabled: Bool, port: Int) {
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for spec in managedSpecs {
            var groups = removingHandlers(from: hooks[spec.event] as? [[String: Any]] ?? [], matching: isManagedNotificationHandler)
            if enabled {
                groups.append(["matcher": spec.matcher, "hooks": [["type": "http", "url": "http://127.0.0.1:\(port)\(spec.path)"]]])
            }
            hooks[spec.event] = groups.isEmpty ? nil : groups
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
    }

    private static func removingHandlers(from groups: [[String: Any]], matching: ([String: Any]) -> Bool) -> [[String: Any]] {
        groups.compactMap { group in
            guard let handlers = group["hooks"] as? [[String: Any]] else { return group }
            let remaining = handlers.filter { !matching($0) }
            guard !remaining.isEmpty else { return nil }
            var result = group
            result["hooks"] = remaining
            return result
        }
    }

    private static func removeLegacyHooks(from hooks: inout [String: Any]) {
        for (event, script) in [("PreToolUse", "hook-pre-skill.sh"), ("UserPromptExpansion", "hook-skill-tracker.sh")] {
            guard let groups = hooks[event] as? [[String: Any]] else { continue }
            let remaining = removingHandlers(from: groups) { handler in
                handler["type"] as? String == "command"
                    && dedupIdentifier(from: handler["command"] as? String ?? "") == script
            }
            hooks[event] = remaining.isEmpty ? nil : remaining
        }
    }

    func ensureHook(_ config: HookConfig) throws {
        var settings = try loadSettings()
        var hooks = settings["hooks"] as? [String: Any] ?? [:]

        let hookEntry: [String: Any]
        switch config.type {
        case .http:
            hookEntry = ["type": "http", "url": config.target]
        case .command:
            hookEntry = ["type": "command", "command": config.target]
        }

        let hookGroup: [String: Any] = [
            "matcher": config.matcher,
            "hooks": [hookEntry]
        ]

        let dedupId = Self.dedupIdentifier(from: config.target)

        if var eventHooks = hooks[config.event] as? [[String: Any]] {
            eventHooks = Self.removingHandlers(from: eventHooks) { handler in
                let existing = (handler["url"] as? String) ?? (handler["command"] as? String) ?? ""
                return handler["type"] as? String == config.type.rawValue
                    && (config.type == .http ? existing == config.target : Self.dedupIdentifier(from: existing) == dedupId)
            }
            eventHooks.append(hookGroup)
            hooks[config.event] = eventHooks
        } else {
            hooks[config.event] = [hookGroup]
        }

        settings["hooks"] = hooks
        try writeSettings(settings)
        logger.info("Ensured hook: \(config.event) → \(config.target)")
    }

    func uninstallHook(event: String, targetContains: String) throws {
        var settings = try loadSettings()
        guard var hooks = settings["hooks"] as? [String: Any],
              var eventHooks = hooks[event] as? [[String: Any]] else {
            return
        }

        let dedupId = Self.dedupIdentifier(from: targetContains)

        eventHooks = Self.removingHandlers(from: eventHooks) { handler in
            let existing = (handler["url"] as? String) ?? (handler["command"] as? String) ?? ""
            return targetContains.hasPrefix("http://") || targetContains.hasPrefix("https://")
                ? existing == targetContains : Self.dedupIdentifier(from: existing) == dedupId
        }

        if eventHooks.isEmpty {
            hooks.removeValue(forKey: event)
        } else {
            hooks[event] = eventHooks
        }

        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }

        try writeSettings(settings)
        logger.info("Uninstalled hook: \(event) containing \(targetContains)")
    }

    func setStatusLine(_ config: StatusLineConfig?) throws {
        var settings = try loadSettings()

        if let config {
            settings["statusLine"] = [
                "type": "command",
                "command": config.command,
                "refreshInterval": config.refreshInterval
            ]
        } else {
            settings.removeValue(forKey: "statusLine")
        }

        try writeSettings(settings)
        logger.info("StatusLine \(config != nil ? "enabled" : "disabled")")
    }

    // MARK: - Backup

    func backupSettings() throws {
        let bakPath = settingsPath.appendingPathExtension("bak")
        let fm = FileManager.default
        if fm.fileExists(atPath: settingsPath.path) {
            if fm.fileExists(atPath: bakPath.path) {
                try fm.removeItem(at: bakPath)
            }
            try fm.copyItem(at: settingsPath, to: bakPath)
            logger.info("Backup created: \(bakPath.path)")
        }
    }

    // MARK: - Private

    private func readSettings() -> [String: Any]? {
        do {
            return try loadSettings()
        } catch {
            logger.error("Failed to read settings: \(error)")
            return nil
        }
    }

    private func loadSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsPath.path) else { return [:] }
        let data = try Data(contentsOf: settingsPath)
        guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              settings["hooks"] == nil || settings["hooks"] is NSNull || settings["hooks"] is [String: Any] else {
            throw NSError(domain: "CCTools.Settings", code: 1, userInfo: [NSLocalizedDescriptionKey: "设置必须是 JSON 对象，hooks 必须是对象，原文件未改动。"])
        }
        return settings
    }

    private func writeSettings(_ settings: [String: Any]) throws {
        watcher?.beginSelfWrite()
        defer { watcher?.endSelfWrite() }
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: settingsPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: settingsPath, options: .atomic)
    }

    static func dedupIdentifier(from target: String) -> String {
        URL(fileURLWithPath: scriptPath(from: target)).lastPathComponent
    }

    static func scriptCommand(_ path: String) -> String {
        "bash '\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func scriptPath(from target: String) -> String {
        var path = target.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["bash ", "/bin/bash "] where path.hasPrefix(prefix) {
            path = String(path.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if path.hasPrefix("'") && path.hasSuffix("'") {
            path = String(path.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        } else if path.hasPrefix("\"") && path.hasSuffix("\"") {
            path = String(path.dropFirst().dropLast())
        }
        return (path as NSString).expandingTildeInPath
    }
}
