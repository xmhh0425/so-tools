import CryptoKit
import Foundation

extension IntegrationManager {
    /// Stage and validate all four destinations before stopping any running version.
    func install(settingsPath: URL, previousPort: Int?) throws -> String {
        guard canInstall, let policy = NetworkPolicy.load(from: package) else {
            throw InstallationError("请从包含内置 Chrome 扩展的 So Tools.app 发布包执行安装。")
        }
        guard targetMatches(policy) else {
            throw InstallationError("目标 Chrome 资料 \(policy.targetProfile) 与内置策略不匹配，请先核对资料与账号。")
        }
        return try withLock {
            try checkRegistrationOwner()
            try checkApp(app, executable: "SoTools")
            try checkApp(legacyApp, executable: "ChromeWiFiGuard")
            let application = try StagedItem(app) { staged in
                try FileManager.default.copyItem(at: package, to: staged)
                try checkApp(staged, executable: "SoTools")
                try verifySignature(staged)
            }
            let browser = try stageExtension(from: application.temporary)
            let registration = try StagedItem(host) { staged in
                try JSONSerialization.data(withJSONObject: self.registration, options: .prettyPrinted).write(to: staged)
            }
            let login = try StagedItem(agent) { staged in
                try PropertyListSerialization.data(fromPropertyList: launchAgent, format: .xml, options: 0).write(to: staged)
            }
            var changes = [application, browser, registration, login]
            if exists(legacyApp) { changes.append(try StagedItem(legacyApp)) }
            try apply(changes, startAtLogin: true)

            // A configuration error is recoverable in the editor. The already installed pair is usable.
            let settings = SettingsManager(settingsPath: settingsPath,
                                           script: app.appendingPathComponent("Contents/Resources/statusline.sh"),
                                           previousPort: previousPort)
            var message = "已安装 \(app.path)\n扩展目录：\(installedExtension.path)"
            do {
                if try settings.repairManaged(installStatusLine: false) {
                    message += "\n已备份并迁移旧版 Claude Code 配置。"
                }
            } catch {
                message += "\nClaude Code 配置迁移未完成，请在管理中心检查：\(error.localizedDescription)"
            }
            return message + "\n请在 \(policy.targetProfile) 的 chrome://extensions/ 加载新目录。若已从新目录加载，请点击重新加载，在 So Tools 的网络策略中核对定位权限。"
        }
    }

    func uninstall() throws {
        try withLock {
            try checkRegistrationOwner()
            let changes = try [host, agent].filter(exists).map { try StagedItem($0) }
            if !changes.isEmpty { try apply(changes, startAtLogin: false) }
        }
    }

    private func checkApp(_ url: URL, executable: String) throws {
        guard exists(url) else { return }
        let info = try plist(url.appendingPathComponent("Contents/Info.plist"))
        guard info["CFBundleIdentifier"] as? String == NetworkChannel.appID,
              info["CFBundleExecutable"] as? String == executable else {
            throw InstallationError("位置已被其他应用占用：\(url.path)")
        }
    }

    private func verifySignature(_ staged: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = ["--verify", "--strict", staged.path]
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw InstallationError("So Tools 签名验证失败。") }
    }

    // Chrome keeps generated rules in _metadata. Only compare files shipped with the app.
    func syncExtension(force: Bool = false) throws {
        guard isInstalledCopy, let policy = NetworkPolicy.load(from: package), targetMatches(policy) else {
            throw InstallationError("请在安装版中核对 Chrome 目标资料。")
        }
        try withLock {
            if !force && extensionMatchesBundle() { return }
            try verifySignature(package)
            let item = try stageExtension(from: package)
            try item.apply()
            item.commit()
        }
    }

    private func extensionMatchesBundle() -> Bool {
        let index = package.appendingPathComponent("Contents/Resources/extension-files.json")
        guard let data = try? Data(contentsOf: index),
              let files = try? JSONDecoder().decode([String: String].self, from: data),
              files["manifest.json"] != nil else { return false }
        return files.allSatisfy { name, expected in
            guard let file = try? Data(contentsOf: installedExtension.appendingPathComponent(name)) else { return false }
            return Data(SHA256.hash(data: file)).base64EncodedString() == expected
        }
    }

    private func stageExtension(from signedApp: URL) throws -> StagedItem {
        if exists(installedExtension), !isOwnedExtension(installedExtension) {
            throw InstallationError("扩展目录已有其他内容：\(installedExtension.path)")
        }
        return try StagedItem(installedExtension) { staged in
            try copyExtension(to: staged, signedApp: signedApp)
        }
    }

    /// The signed file list binds the extension to this app release and excludes Chrome's generated caches.
    private func copyExtension(to directory: URL, signedApp: URL) throws {
        let packagedExtension = signedApp.appendingPathComponent("Contents/Resources/ChromeExtension")
        let index = signedApp.appendingPathComponent("Contents/Resources/extension-files.json")
        let files = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: index))
        for (name, expected) in files {
            let source = packagedExtension.appendingPathComponent(name).standardizedFileURL
            guard !name.hasPrefix("/"), !name.split(separator: "/").contains(".."),
                  source.path.hasPrefix(packagedExtension.standardizedFileURL.path + "/") else {
                throw InstallationError("扩展文件路径无效。")
            }
            let data = try Data(contentsOf: source)
            guard Data(SHA256.hash(data: data)).base64EncodedString() == expected else {
                throw InstallationError("扩展文件与应用版本不匹配：\(name)")
            }
            let destination = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination)
        }
        guard isOwnedExtension(directory) else { throw InstallationError("扩展 ID 与本机消息注册不匹配。") }
    }

    private func apply(_ changes: [StagedItem], startAtLogin: Bool) throws {
        let wasLoaded = services.isLoaded
        if wasLoaded && !exists(agent) {
            throw InstallationError("已加载的登录启动项缺少对应文件，请先检查登录项。")
        }
        try services.quitApplications(includingLegacyEditor: startAtLogin)
        if wasLoaded { try services.unload() }
        do {
            for change in changes { try change.apply() }
            if startAtLogin { try services.load(agent) }
        } catch {
            let cause = error.localizedDescription
            var problems: [String] = []
            for change in changes.reversed() {
                do { try change.undo() }
                catch { problems.append(change.temporary.path) }
            }
            if wasLoaded {
                do { try services.load(agent) }
                catch { problems.append(agent.path) }
            }
            guard problems.isEmpty else {
                throw InstallationError("\(cause) 部分文件需要手动恢复：\(problems.joined(separator: "、"))")
            }
            throw error
        }
        changes.forEach { $0.commit() }
    }
}

/// Co-locate each staged item with its destination so updates and rollback use atomic renames.
private final class StagedItem {
    let temporary: URL
    private let destination: URL
    private let removal: Bool
    private let replacing: Bool
    private var applied = false

    init(_ destination: URL, prepare: ((URL) throws -> Void)? = nil) throws {
        self.destination = destination
        let parent = destination.deletingLastPathComponent()
        temporary = parent.appendingPathComponent(".so-tools-\(UUID().uuidString)-\(destination.lastPathComponent)")
        removal = prepare == nil
        replacing = FileManager.default.fileExists(atPath: destination.path)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try prepare?(temporary)
    }

    func apply() throws {
        if removal { try move(destination, temporary) }
        else { try move(temporary, destination, swap: replacing) }
        applied = true
    }

    func undo() throws {
        guard applied else { return }
        if removal { try move(temporary, destination) }
        else { try move(destination, temporary, swap: replacing) }
        applied = false
    }

    func commit() {
        applied = false
    }

    private func move(_ source: URL, _ target: URL, swap: Bool = false) throws {
        let flag = swap ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(source.path, target.path, UInt32(flag)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    deinit {
        // Preserve the previous copy if a rollback could not be completed.
        if !applied { try? FileManager.default.removeItem(at: temporary) }
    }
}
