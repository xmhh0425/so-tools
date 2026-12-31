import CryptoKit
import Foundation

struct InstallationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// Both the management window and CLI inspect exactly the paths used by the installer.
struct IntegrationManager {
    typealias Object = [String: Any]

    let home: URL
    let package: URL
    let services: InstallationServices

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         package: URL = Bundle.main.bundleURL,
         services: InstallationServices = MacInstallationServices()) {
        self.home = home
        self.package = package
        self.services = services
    }

    var app: URL { home.appendingPathComponent("Applications/So Tools.app") }
    var legacyApp: URL { home.appendingPathComponent("Applications/Chrome WiFi Guard.app") }
    var executable: URL { app.appendingPathComponent("Contents/MacOS/SoTools") }
    var installedExtension: URL { support.appendingPathComponent("Extension") }
    var packagedExtension: URL { package.appendingPathComponent("Contents/Resources/ChromeExtension") }
    var chrome: URL { home.appendingPathComponent("Library/Application Support/Google/Chrome") }
    var support: URL { home.appendingPathComponent("Library/Application Support/So Tools") }
    var host: URL { chrome.appendingPathComponent("NativeMessagingHosts/\(NetworkChannel.host).json") }
    var agent: URL { home.appendingPathComponent("Library/LaunchAgents/\(NetworkChannel.appID).plist") }
    var isInstalledCopy: Bool { package.standardizedFileURL.path == app.standardizedFileURL.path }

    var installedVersion: String? {
        guard isOwnedExtension(installedExtension) else { return nil }
        return (try? json(installedExtension.appendingPathComponent("manifest.json")))?["version"] as? String
    }

    var canInstall: Bool {
        !isInstalledCopy && exists(package.appendingPathComponent("Contents/Resources/extension-files.json"))
            && exists(packagedExtension.appendingPathComponent("manifest.json"))
    }

    var loginConfigured: Bool {
        (try? plist(agent) as NSDictionary)?.isEqual(to: launchAgent) ?? false
    }

    var registration: Object {
        ["name": NetworkChannel.host, "description": "So Tools WiFi state", "type": "stdio",
         "path": executable.path, "allowed_origins": [NetworkChannel.origin]]
    }

    var launchAgent: Object {
        ["Label": NetworkChannel.appID, "RunAtLoad": true,
         "ProgramArguments": ["/usr/bin/open", "-g", app.path, "--args", "--background"]]
    }

    var isRegistered: Bool {
        guard let value = try? json(host) else { return false }
        return value["name"] as? String == NetworkChannel.host && value["type"] as? String == "stdio"
            && value["path"] as? String == executable.path
            && value["allowed_origins"] as? [String] == [NetworkChannel.origin]
            && FileManager.default.isExecutableFile(atPath: executable.path)
    }

    func targetMatches(_ policy: NetworkPolicy) -> Bool {
        guard let state = try? json(chrome.appendingPathComponent("Local State")),
              let profile = state["profile"] as? Object, let cache = profile["info_cache"] as? Object,
              let target = cache[policy.targetProfile] as? Object else { return false }
        return target["user_name"] as? String == policy.targetAccount
    }

    func isOwnedExtension(_ directory: URL) -> Bool {
        guard let manifest = try? json(directory.appendingPathComponent("manifest.json")),
              let key = manifest["key"] as? String, let bytes = Data(base64Encoded: key) else { return false }
        // Chrome encodes the first 16 SHA-256 bytes as pairs of letters a...p.
        let letters = Array("abcdefghijklmnop")
        let identifier = SHA256.hash(data: bytes).prefix(16).flatMap { byte in
            [letters[Int(byte >> 4)], letters[Int(byte & 15)]]
        }
        return String(identifier) == NetworkChannel.extensionID
    }

    func status() -> Object {
        let policy = NetworkPolicy.load(from: package)
        var result: Object = [
            "app_exists": FileManager.default.isExecutableFile(atPath: executable.path),
            "legacy_app_exists": exists(legacyApp),
            "native_host_exists": exists(host), "native_host_matches": isRegistered,
            "extension_exists": isOwnedExtension(installedExtension),
            "extension_version": installedVersion ?? "",
            "extension_directory": installedExtension.path, "extension_id": NetworkChannel.extensionID,
            "target_profile": policy?.targetProfile ?? "", "target_matches": policy.map(targetMatches) ?? false,
            "login_agent_matches": loginConfigured, "login_agent_loaded": services.isLoaded
        ]
        if let state = try? json(support.appendingPathComponent("status.json")),
           let updated = state["updatedAtMs"] as? Double {
            result["last_wifi_sample"] = ["verdict": state["verdict"] as? String ?? "unknown",
                                          "reason": state["reason"] as? String ?? "unknown",
                                          "age_ms": (Date().timeIntervalSince1970 * 1000 - updated).rounded()]
        }
        return result
    }

    func repairRegistration() throws {
        try withLock {
            guard isInstalledCopy, isOwnedExtension(installedExtension),
                  let policy = NetworkPolicy.load(from: app), targetMatches(policy) else {
                throw InstallationError("请检查目标 Chrome 资料及已安装的 So Tools 和扩展目录。")
            }
            try checkRegistrationOwner()
            try FileManager.default.createDirectory(at: host.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: registration, options: .prettyPrinted).write(to: host, options: .atomic)
        }
    }

    func checkRegistrationOwner() throws {
        if exists(host) {
            guard try json(host)["name"] as? String == NetworkChannel.host else {
                throw InstallationError("本机消息注册文件由其他程序使用。")
            }
        }
        if exists(agent) {
            guard try plist(agent)["Label"] as? String == NetworkChannel.appID else {
                throw InstallationError("登录启动项由其他程序使用。")
            }
        }
    }

    /// Serialize upgrades, registration changes and uninstalls across different copies of the app.
    func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = support.appendingPathComponent(".installation.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw InstallationError("已有安装任务正在运行，请稍后重试。")
        }
        return try body()
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func json(_ url: URL) throws -> Object {
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object else {
            throw InstallationError("文件格式有误：\(url.path)")
        }
        return object
    }

    func plist(_ url: URL) throws -> Object {
        let data = try Data(contentsOf: url)
        guard let object = try PropertyListSerialization.propertyList(from: data, format: nil) as? Object else {
            throw InstallationError("文件格式有误：\(url.path)")
        }
        return object
    }
}
