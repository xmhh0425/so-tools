import Foundation

@main
struct NetworkPolicyBehavior {
    static func main() {
        let blocked = ["ZYQ", "Office"]
        precondition(NetworkSnapshot.evaluate([], blocked: blocked) == .unknown("wifi_off"))
        precondition(NetworkSnapshot.evaluate([nil, "Home"], blocked: blocked) == .unknown("ssid_unavailable"))
        precondition(NetworkSnapshot.evaluate([""], blocked: blocked) == .unknown("ssid_unavailable"))
        precondition(NetworkSnapshot.evaluate(["Home"], blocked: []) == .unknown("invalid_policy"))
        precondition(NetworkSnapshot.evaluate([nil, "ZYQ"], blocked: blocked).verdict == "blocked")
        precondition(NetworkSnapshot.evaluate(["Home", "Office"], blocked: blocked).verdict == "blocked")
        let other = NetworkSnapshot.evaluate(["Home", "Guest", "Home"], blocked: blocked)
        precondition(other.verdict == "allow" && other.ssids == ["Guest", "Home"])
        precondition(NetworkPolicy.validSSID(String(repeating: "家", count: 10)))
        precondition(!NetworkPolicy.validSSID(String(repeating: "家", count: 11)))

        func confirmation(revision: Int = 9, app: String = "current", verdict: String = "allow",
                          applied: Bool = true) -> BrowserRules? {
            BrowserRules.confirmation([
                "revision": revision, "helperInstance": app, "verdict": verdict, "applied": applied
            ], instance: "current", revisions: 8...10)
        }
        precondition(confirmation() == .allowed)
        precondition(confirmation(verdict: "unknown") == .blocked)
        precondition(confirmation(verdict: "blocked") == .blocked)
        precondition(confirmation(applied: false) == .failed)
        precondition(confirmation(revision: 7) == nil && confirmation(revision: 11) == nil)
        precondition(confirmation(app: "previous") == nil && confirmation(verdict: "invalid") == nil)

        let session = "11111111-1111-1111-1111-111111111111"
        let now: Int64 = 1_000_000
        let timed = Protection.setting("15m", session: nil, now: now)
        precondition(timed?.mode == .timed && timed?.untilMs == now + 900_000)
        precondition(Protection.setting("1h", session: nil, now: now)?.untilMs == now + 3_600_000)
        precondition(Protection.setting("session", session: nil, now: now) == nil)
        precondition(Protection.setting("session", session: session, now: now)?.session == session)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = directory.appendingPathComponent("status.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try! timed!.save(at: state)
        precondition(Protection.load(at: state, session: nil, now: now).mode == .timed)
        precondition(Protection.load(at: state, session: nil, now: now + 900_000) == .enabled)
        let sessionProtection = Protection.setting("session", session: session, now: now)!
        try! sessionProtection.save(at: state)
        precondition(Protection.load(at: state, session: session, now: now) == sessionProtection)
        precondition(Protection.load(at: state, session: "22222222-2222-2222-2222-222222222222", now: now) == .enabled)

        print("NetworkPolicy：多接口判定、受限网络优先、名称校验和扩展执行回报检查通过")
    }
}
