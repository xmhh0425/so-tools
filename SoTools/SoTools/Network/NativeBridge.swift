import AppKit
import Darwin
import Foundation

// The bridge never reads WiFi or requests location itself. The independently
// launched application owns that permission, avoiding Chrome's TCC attribution.
final class NativeBridge {
    private let policy = NetworkPolicy.bundled
    private let stateURL: URL
    private let testing: Bool
    private let instance = UUID().uuidString
    private let heartbeat = DispatchSource.makeTimerSource(queue: .main)
    private var browserSession: String?
    private var sequence = 0
    private var lastLaunch: TimeInterval = 0

    init(stateURL: URL, testing: Bool) {
        self.stateURL = stateURL
        self.testing = testing
    }

    private func launchApp(setup: Bool) {
        guard !testing else { return }
        if NetworkChannel.otherAppRunning {
            if setup { post(NetworkChannel.showSettings) }
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", Bundle.main.bundlePath, "--args", setup ? "--setup" : "--background"]
        process.standardOutput = FileHandle.standardError
        process.standardError = FileHandle.standardError
        try? process.run()
    }

    private func readState() -> [String: Any] {
        guard let policy else { return NetworkSnapshot.unknown("invalid_policy").dictionary }
        guard let data = try? Data(contentsOf: stateURL),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              state["protocolVersion"] as? Int == 1,
              let written = state["updatedAtMs"] as? Double,
              let uptime = state["uptimeMs"] as? Double,
              let verdict = state["verdict"] as? String,
              ["allow", "blocked", "unknown"].contains(verdict),
              let ssids = state["ssids"] as? [String],
              ssids.allSatisfy(NetworkPolicy.validSSID) else {
            return NetworkSnapshot.unknown("helper_missing").dictionary
        }
        // A deliberate quit should persist until the next login or explicit app launch.
        if verdict == "unknown", state["reason"] as? String == "helper_stopped" {
            return NetworkSnapshot.unknown("helper_stopped").dictionary
        }
        let timeoutMs = policy.heartbeatTimeoutMs
        let wallAge = Date().timeIntervalSince1970 * 1000 - written
        let uptimeAge = ProcessInfo.processInfo.systemUptime * 1000 - uptime
        guard wallAge >= -1000, wallAge <= timeoutMs,
              uptimeAge >= 0, uptimeAge <= timeoutMs else {
            return NetworkSnapshot.unknown("helper_stale").dictionary
        }
        // Older versions have no extra policy. A malformed list must never grant access.
        guard let extra = (state["additionalBlockedSSIDs"] ?? []) as? [String],
              extra.allSatisfy(NetworkPolicy.validSSID) else {
            return NetworkSnapshot.unknown("invalid_policy").dictionary
        }
        let blocked = policy.blockedSSIDs + extra
        var result: [String: Any] = [
            "verdict": verdict, "ssids": ssids, "blockedSSIDs": blocked,
            "reason": state["reason"] as? String ?? "invalid_message", "helperAgeMs": max(0, wallAge)
        ]
        if let instance = state["helperInstance"] as? String, let revision = state["revision"] as? Int {
            result["helperInstance"] = instance
            result["revision"] = revision
        }
        if ssids.contains(where: blocked.contains) {
            result["verdict"] = "blocked"
            result["reason"] = "protected_network"
        } else if verdict == "allow" && ssids.isEmpty {
            return NetworkSnapshot.unknown("ssid_unavailable").dictionary
        }
        return result
    }

    private func send(_ payload: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var length = UInt32(body.count).littleEndian
        var message = withUnsafeBytes(of: &length) { Data($0) }
        message.append(body)
        do { try FileHandle.standardOutput.write(contentsOf: message) }
        catch { exit(0) }
    }

    private func readExactly(_ count: Int) -> Data? {
        var result = Data()
        while result.count < count {
            guard let chunk = try? FileHandle.standardInput.read(upToCount: count - result.count),
                  !chunk.isEmpty else { return nil }
            result.append(chunk)
        }
        return result
    }

    private func post(_ name: Notification.Name, info: [String: Any]? = nil) {
        guard !testing else { return }
        DistributedNotificationCenter.default().postNotificationName(
            name, object: NetworkChannel.appID, userInfo: info, deliverImmediately: true
        )
    }

    private func readCommands() {
        while let header = readExactly(4) {
            var length: UInt32 = 0
            for index in 0..<4 {
                let part = UInt32(header[index]) << UInt32(index * 8)
                length |= part
            }
            guard length > 0 && length <= 65536, let body = readExactly(Int(length)),
                  let value = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { exit(0) }
            switch value["type"] as? String {
            case "open_setup":
                DispatchQueue.main.async { self.launchApp(setup: true) }
            case "refresh":
                DispatchQueue.main.async {
                    self.launchApp(setup: false)
                    self.post(NetworkChannel.refresh)
                }
            case "browser_session":
                guard let session = value["session"] as? String, UUID(uuidString: session) != nil else { continue }
                DispatchQueue.main.async {
                    self.browserSession = session
                    self.post(NetworkChannel.browserSession, info: ["session": session])
                    self.sendStatus()
                }
            case "protection":
                guard let action = value["action"] as? String, let id = value["requestId"] as? String else { continue }
                DispatchQueue.main.async {
                    var saved = false
                    if let setting = Protection.setting(action, session: self.browserSession) {
                        do {
                            try setting.save(at: self.stateURL)
                            saved = true
                            self.post(NetworkChannel.refresh)
                        } catch { saved = false }
                    }
                    self.sendStatus(reply: ["requestId": id, "ok": saved])
                }
            case "rules_applied":
                guard let instance = value["helperInstance"] as? String,
                      let revision = value["revision"] as? Int,
                      let verdict = value["verdict"] as? String,
                      let applied = value["applied"] as? Bool else { continue }
                post(NetworkChannel.rulesUpdated, info: [
                    "helperInstance": instance, "revision": revision, "verdict": verdict, "applied": applied,
                    "session": value["session"] as? String ?? "",
                    "mode": value["mode"] as? String ?? "enabled"
                ])
            default: continue
            }
        }
        // Chrome closed the port: exit this bridge, leaving the menu application alone.
        post(NetworkChannel.browserSession)
        exit(0)
    }

    static func start(arguments: [String]) -> Never {
        if let index = arguments.firstIndex(of: "--test-state-file") {
            guard arguments.indices.contains(index + 1) else { exit(2) }
            NativeBridge(stateURL: URL(fileURLWithPath: arguments[index + 1]), testing: true).run()
        }
        NativeBridge(stateURL: NetworkChannel.stateURL, testing: false).run()
    }

    private func sendStatus(reply: [String: Any]? = nil) {
        var state = readState()
        let now = Date().timeIntervalSince1970
        if ["helper_missing", "helper_stale"].contains(state["reason"] as? String ?? ""),
           now - lastLaunch > 30 {
            launchApp(setup: false)
            lastLaunch = now
        }
        sequence += 1
        state["protocolVersion"] = 1
        state["hostInstance"] = instance
        state["sequence"] = sequence
        state["sentAtMs"] = now * 1000
        let protection = Protection.load(at: stateURL, session: browserSession)
        state["mode"] = protection.mode.rawValue
        state["untilMs"] = protection.untilMs
        state["session"] = protection.session
        state["reply"] = reply
        send(state)
    }

    private func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.global(qos: .utility).async { self.readCommands() }
        heartbeat.setEventHandler { [weak self] in self?.sendStatus() }
        heartbeat.schedule(deadline: .now(), repeating: .seconds(1))
        heartbeat.resume()
        dispatchMain()
    }
}
