import AppKit
import CoreLocation
import CoreWLAN
import Observation
import os.log

/// Only the menu app owns CoreLocation. Chrome starts a separate, headless mode of the same executable.
@Observable
final class WiFiMonitor: NSObject, CLLocationManagerDelegate, CWEventDelegate {
    let policy = NetworkPolicy.bundled
    private(set) var snapshot = NetworkSnapshot.unknown("starting")
    private(set) var protection = Protection.enabled
    private(set) var browserSession: String?
    private(set) var protectionError: String?
    private(set) var rules = BrowserRules.waiting
    private(set) var additionalSSIDs = UserDefaults.standard.stringArray(forKey: "additionalBlockedSSIDs") ?? []
    var blockedSSIDs: [String] { (policy?.blockedSSIDs ?? []) + additionalSSIDs }
    @ObservationIgnored var onOpenSettings: (() -> Void)?

    private let location = CLLocationManager()
    private let wifi = CWWiFiClient.shared()
    private let instance = UUID().uuidString
    private let logger = Logger(subsystem: NetworkChannel.appID, category: "WiFi")
    private let queue = DispatchQueue(label: "so-tools.wifi", qos: .utility)
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var lastChange = 0
    @ObservationIgnored private var lastConfirmation: Date?
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start() {
        // A distribution copy used to install an update must not compete with the running app.
        guard !IntegrationManager().canInstall || !NetworkChannel.otherAppRunning else {
            snapshot = .unknown("other_app_running")
            return
        }
        do {
            try FileManager.default.createDirectory(at: NetworkChannel.support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: NetworkChannel.support.path)
        } catch {
            logger.error("Cannot prepare WiFi state directory: \(error)")
        }
        location.delegate = self
        wifi.delegate = self
        for event in [CWEventType.ssidDidChange, .linkDidChange, .powerDidChange] {
            do { try wifi.startMonitoringEvent(with: event) }
            catch { logger.error("Cannot watch WiFi event: \(error)") }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.sleeping = true
            self.generation += 1
            self.publish(.unknown("sleeping"))
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sleeping = false
            self?.refresh()
        })
        let messages = DistributedNotificationCenter.default()
        messages.addObserver(self, selector: #selector(handleMessage), name: NetworkChannel.refresh, object: NetworkChannel.appID)
        messages.addObserver(self, selector: #selector(handleMessage), name: NetworkChannel.showSettings, object: NetworkChannel.appID)
        messages.addObserver(self, selector: #selector(handleMessage), name: NetworkChannel.rulesUpdated, object: NetworkChannel.appID)
        messages.addObserver(self, selector: #selector(handleMessage), name: NetworkChannel.browserSession, object: NetworkChannel.appID)

        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        publish(.unknown("starting"))
        evaluate()
    }

    func stop() {
        guard let activeTimer = timer else { return }
        activeTimer.invalidate()
        timer = nil
        generation += 1
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        DistributedNotificationCenter.default().removeObserver(self)
        wifi.delegate = nil
        location.delegate = nil
        try? wifi.stopMonitoringAllEvents()
        publish(.unknown("helper_stopped"))
    }

    func requestPermission() {
        if location.authorizationStatus == .notDetermined && snapshot.reason != "location_disabled" {
            NSApp.activate()
            location.requestAlwaysAuthorization()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    func setProtection(_ action: String) {
        guard let setting = Protection.setting(action, session: browserSession) else { return }
        do {
            try setting.save(at: NetworkChannel.stateURL)
            protectionError = nil
            refresh()
        } catch {
            protectionError = "无法保存网络保护设置，请检查 So Tools 目录的写入权限。"
        }
    }

    private func readProtection() {
        let current = Protection.load(at: NetworkChannel.stateURL, session: browserSession)
        if current != protection {
            protection = current
            rules = .waiting
        }
    }

    func setBlocked(_ name: String, blocked: Bool) {
        guard NetworkPolicy.validSSID(name), let policy,
              !policy.blockedSSIDs.contains(name) else { return }
        var updated = Set(additionalSSIDs)
        if blocked { updated.insert(name) } else { updated.remove(name) }
        additionalSSIDs = updated.sorted()
        UserDefaults.standard.set(additionalSSIDs, forKey: "additionalBlockedSSIDs")
        refresh()
    }

    @objc private func handleMessage(_ message: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch message.name {
            case NetworkChannel.refresh: self.refresh()
            case NetworkChannel.showSettings: self.onOpenSettings?()
            case NetworkChannel.rulesUpdated: self.confirm(message.userInfo)
            case NetworkChannel.browserSession: self.updateBrowserSession(message.userInfo?["session"] as? String)
            default: break
            }
        }
    }

    private func updateBrowserSession(_ session: String?) {
        if let session, UUID(uuidString: session) == nil { return }
        guard browserSession != session else { return }
        browserSession = session
        readProtection()
        rules = .waiting
    }

    private func confirm(_ info: [AnyHashable: Any]?) {
        guard let confirmed = BrowserRules.confirmation(info, instance: instance, revisions: lastChange...revision) else { return }
        if let session = info?["session"] as? String, UUID(uuidString: session) != nil {
            browserSession = session
        }
        readProtection()
        guard info?["mode"] as? String == protection.mode.rawValue else { return }
        lastConfirmation = Date()
        rules = confirmed
    }

    private func tick() {
        let now = Date()
        let gap = now.timeIntervalSince(lastTick)
        lastTick = now
        if let date = lastConfirmation, now.timeIntervalSince(date) * 1000 > (policy?.heartbeatTimeoutMs ?? 8000) {
            rules = .waiting
            lastConfirmation = nil
        }
        if gap > 5 { refresh() } else { evaluate() }
    }

    func refresh() {
        if snapshot.reason == "other_app_running" {
            start()
            return
        }
        guard timer != nil, !sleeping else { return }
        generation += 1
        let current = generation
        publish(.unknown("network_changing"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.generation == current else { return }
            self.evaluate()
        }
    }

    private func evaluate() {
        guard !sleeping, timer != nil, !checking else { return }
        guard policy != nil else { publish(.unknown("invalid_policy")); return }
        let current = generation
        checking = true
        let started = ContinuousClock.now
        let authorization = location.authorizationStatus
        let blocked = blockedSSIDs
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.detect(authorization: authorization, blocked: blocked)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checking = false
                guard current == self.generation else { return }
                // Do not give an old or stalled sample a fresh timestamp.
                self.publish(started.duration(to: .now) < .seconds(2) ? result : .unknown("ssid_unavailable"))
            }
        }
    }

    private func detect(authorization: CLAuthorizationStatus, blocked: [String]) -> NetworkSnapshot {
        guard CLLocationManager.locationServicesEnabled() else { return .unknown("location_disabled") }
        switch authorization {
        case .notDetermined: return .unknown("location_required")
        case .denied, .restricted: return .unknown("location_denied")
        case .authorizedAlways, .authorizedWhenInUse: break
        @unknown default: return .unknown("location_denied")
        }
        let interfaces = wifi.interfaces() ?? []
        guard !interfaces.isEmpty else { return .unknown("no_wifi") }
        let names = interfaces.filter { $0.powerOn() }.map { $0.ssid() }
        return NetworkSnapshot.evaluate(names, blocked: blocked)
    }

    private func publish(_ state: NetworkSnapshot) {
        readProtection()
        revision += 1
        var output = state.dictionary
        output["protocolVersion"] = 1
        output["helperInstance"] = instance
        output["revision"] = revision
        output["updatedAtMs"] = Date().timeIntervalSince1970 * 1000
        output["uptimeMs"] = ProcessInfo.processInfo.systemUptime * 1000
        output["locationAuthorization"] = location.authorizationStatus.rawValue
        output["additionalBlockedSSIDs"] = additionalSSIDs
        var next = state
        do {
            let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
            try data.write(to: NetworkChannel.stateURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: NetworkChannel.stateURL.path)
        } catch {
            logger.error("Cannot write WiFi state: \(error)")
            next = .unknown("write_failed")
        }
        if snapshot != next {
            snapshot = next
            lastChange = revision
            lastConfirmation = nil
            rules = .waiting
        }
    }

    private func networkChanged() {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) { networkChanged() }
    func linkDidChangeForWiFiInterface(withName interfaceName: String) { networkChanged() }
    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) { networkChanged() }
    func clientConnectionInterrupted() { networkChanged() }
    func clientConnectionInvalidated() { networkChanged() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { networkChanged() }
}
