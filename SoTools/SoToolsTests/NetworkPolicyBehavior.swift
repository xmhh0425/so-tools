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
        print("NetworkPolicy：多接口判定、受限网络优先、名称校验和扩展执行回报检查通过")
    }
}
