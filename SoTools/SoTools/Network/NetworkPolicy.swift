import AppKit
import Foundation

struct NetworkPolicy: Decodable {
    let version: Int
    let blockedSSIDs: [String]
    let targetProfile: String
    let targetAccount: String
    let heartbeatTimeoutMs: Double

    static func validSSID(_ name: String) -> Bool {
        (1...32).contains(name.utf8.count)
    }

    static var bundled: NetworkPolicy? {
        load(from: Bundle.main.bundleURL)
    }

    static func load(from app: URL) -> NetworkPolicy? {
        let url = app.appendingPathComponent("Contents/Resources/policy.json")
        guard let data = try? Data(contentsOf: url),
              let policy = try? JSONDecoder().decode(NetworkPolicy.self, from: data),
              policy.version == 1, !policy.blockedSSIDs.isEmpty,
              !policy.targetProfile.isEmpty, !policy.targetAccount.isEmpty,
              policy.blockedSSIDs.allSatisfy(validSSID),
              (2000...15000).contains(policy.heartbeatTimeoutMs) else { return nil }
        return policy
    }
}

/// Existing installs keep the same TCC identity, state channel and host registration.
enum NetworkChannel {
    static let appID = "com.local.chrome-wifi-guard"
    static let host = "com.local.chrome_wifi_guard"
    static let extensionID = "lphkbhcknlidbkacphibjmdpmleccilj"
    static let origin = "chrome-extension://\(extensionID)/"
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/So Tools", isDirectory: true)
    static let stateURL = support.appendingPathComponent("status.json")

    static var otherAppRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: appID)
            .contains { $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited && !$0.isTerminated }
    }

    static let refresh = Notification.Name(appID + ".refresh")
    static let showSettings = Notification.Name(appID + ".setup")
    static let rulesUpdated = Notification.Name(appID + ".rules")
    static let browserSession = Notification.Name(appID + ".browser-session")
}

struct NetworkSnapshot: Equatable {
    let verdict: String
    let reason: String
    let ssids: [String]

    static func unknown(_ reason: String) -> Self {
        Self(verdict: "unknown", reason: reason, ssids: [])
    }

    static func evaluate(_ names: [String?], blocked: [String]) -> Self {
        guard !blocked.isEmpty, blocked.allSatisfy(NetworkPolicy.validSSID) else { return .unknown("invalid_policy") }
        guard !names.isEmpty else { return .unknown("wifi_off") }
        let present = names.compactMap { $0 }.filter(NetworkPolicy.validSSID)
        let ssids = Array(Set(present)).sorted()
        if ssids.contains(where: blocked.contains) {
            return Self(verdict: "blocked", reason: "protected_network", ssids: ssids)
        }
        guard present.count == names.count else { return .unknown("ssid_unavailable") }
        return Self(verdict: "allow", reason: "other_network", ssids: ssids)
    }

    var dictionary: [String: Any] { ["verdict": verdict, "reason": reason, "ssids": ssids] }
    var networkName: String { ssids.isEmpty ? "未确认" : ssids.joined(separator: "、") }

    var description: String {
        switch reason {
        case "other_network": return "已确认当前 WiFi 可用"
        case "protected_network": return "已连接受限制的 WiFi"
        case "location_required": return "请允许 So Tools 读取 WiFi 名称"
        case "location_denied": return "请在系统设置中允许定位访问"
        case "location_disabled": return "系统定位服务已关闭"
        case "no_wifi": return "未找到 WiFi 接口"
        case "wifi_off": return "WiFi 已关闭"
        case "ssid_unavailable": return "暂时无法读取 WiFi 名称"
        case "sleeping": return "电脑正在休眠"
        case "invalid_policy": return "网络策略文件无效"
        case "other_app_running": return "另一版本正在检测 WiFi，请先退出该版本或安装更新"
        case "write_failed": return "无法保存 WiFi 状态"
        default: return "正在确认 WiFi 状态"
        }
    }
}

/// Only acknowledge a rule applied to this app instance and the current network.
enum BrowserRules: String {
    case waiting = "等待扩展确认"
    case allowed = "已允许网页联网"
    case blocked = "已阻止新请求"
    case failed = "规则更新失败"

    static func confirmation(_ info: [AnyHashable: Any]?, instance: String, revisions: ClosedRange<Int>) -> Self? {
        guard let info, info["helperInstance"] as? String == instance,
              let observed = info["revision"] as? Int, revisions.contains(observed),
              let verdict = info["verdict"] as? String, ["allow", "blocked", "unknown"].contains(verdict),
              let applied = info["applied"] as? Bool else { return nil }
        if !applied { return .failed }
        return verdict == "allow" ? .allowed : .blocked
    }
}

/// Shared by the menu app and native host. Network samples never overwrite user settings.
struct Protection: Codable, Equatable {
    enum Mode: String, Codable { case enabled, disabled, timed, session }
    let mode: Mode
    private(set) var untilMs: Int64?
    private(set) var session: String?

    static let enabled = Protection(mode: .enabled)
    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    static func setting(_ action: String, session: String?, now: Int64 = nowMs) -> Self? {
        switch action {
        case "enable": return .enabled
        case "disable": return Self(mode: .disabled)
        case "15m", "1h": return Self(mode: .timed, untilMs: now + (action == "15m" ? 900_000 : 3_600_000))
        case "session":
            guard let session, UUID(uuidString: session) != nil else { return nil }
            return Self(mode: .session, session: session)
        default: return nil
        }
    }

    private static func file(_ state: URL) -> URL {
        state.deletingLastPathComponent().appendingPathComponent("protection.json")
    }

    func save(at state: URL) throws {
        let url = Self.file(state)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load(at state: URL, session: String?, now: Int64 = nowMs) -> Self {
        guard let data = try? Data(contentsOf: file(state)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return .enabled }
        switch value.mode {
        case .timed:
            guard let end = value.untilMs, end > now, end <= now + 3_600_000 else { return .enabled }
        case .session:
            guard let session, UUID(uuidString: session) != nil, session == value.session else { return .enabled }
        case .enabled, .disabled: break
        }
        return value
    }
}
