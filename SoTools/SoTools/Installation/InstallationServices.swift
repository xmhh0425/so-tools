import AppKit

/// Only the real installer interacts with the login session. Tests use an isolated implementation.
protocol InstallationServices {
    var isLoaded: Bool { get }
    func quitApplications(includingLegacyEditor: Bool) throws
    func unload() throws
    func load(_ agent: URL) throws
}

struct MacInstallationServices: InstallationServices {
    private let domain = "gui/\(getuid())"
    private var service: String { "\(domain)/\(NetworkChannel.appID)" }

    private func launchctl(_ arguments: [String], quiet: Bool = false) throws -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        if quiet { task.standardError = FileHandle.nullDevice }
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    var isLoaded: Bool { (try? launchctl(["print", service], quiet: true)) == true }

    func unload() throws {
        guard try launchctl(["bootout", service]) else {
            throw InstallationError("无法停用原来的登录启动项，请稍后重试。")
        }
    }

    func load(_ agent: URL) throws {
        guard try launchctl(["bootstrap", domain, agent.path]) else {
            throw InstallationError("无法加载登录启动项，请检查系统的登录项设置。")
        }
    }

    func quitApplications(includingLegacyEditor: Bool) throws {
        // An older CC Tools process could restore the retired hooks during migration.
        var identifiers = [NetworkChannel.appID]
        if includingLegacyEditor { identifiers.append("com.cc-tools.app") }
        let applications = identifiers.flatMap { identifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        }.filter { $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited }
        for application in applications where !application.isTerminated {
            _ = application.terminate()
        }
        let deadline = Date(timeIntervalSinceNow: 10)
        while applications.contains(where: { !$0.isTerminated }) {
            guard Date() < deadline else {
                throw InstallationError("请保存修改并退出正在运行的 So Tools、CC Tools 或 Chrome WiFi Guard，再重试。")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
    }
}
