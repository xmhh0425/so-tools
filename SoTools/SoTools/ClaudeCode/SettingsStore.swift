import Foundation
import Observation

/// Keep a draft across page changes and window closes. Only a deliberate save replaces it.
@Observable
final class SettingsStore {
    let manager: SettingsManager
    private let watcher: SettingsWatcher
    private let defaults: UserDefaults
    private var baseline: Data?
    private(set) var statusLine: SettingsManager.StatusLine = .disabled
    private(set) var needsMigration = false
    private(set) var conflict = false
    private(set) var errorMessage: String?
    private var disabledLine: SettingsManager.Object?
    var draft = "{}"
    var autoFixOnDrift: Bool {
        didSet { defaults.set(autoFixOnDrift, forKey: "autoFixOnDrift") }
    }

    init(manager: SettingsManager = SettingsManager(), defaults: UserDefaults = .standard) {
        self.manager = manager
        self.defaults = defaults
        let previous = defaults.persistentDomain(forName: "com.cc-tools.app")
        self.autoFixOnDrift = defaults.object(forKey: "autoFixOnDrift") as? Bool
            ?? previous?["autoFixOnDrift"] as? Bool ?? false
        watcher = SettingsWatcher(fileURL: manager.settingsPath)
        manager.watcher = watcher
        watcher.onChange = { [weak self] in self?.externalChange() }
        watcher.start()
        reload()
    }

    var isDirty: Bool { draft != (baseline.map { String(decoding: $0, as: UTF8.self) } ?? "{}") }
    var parsedDraft: SettingsManager.Object? { try? SettingsManager.decode(Data(draft.utf8)) }
    var canRepair: Bool { !isDirty && !conflict }
    var message: String? {
        if conflict { return SettingsManager.Failure.changed.errorDescription }
        if parsedDraft == nil { return SettingsManager.Failure.invalid.errorDescription }
        if let errorMessage { return errorMessage }
        if needsMigration { return "检测到旧配置。迁移会备份文件、清理旧版 Hook 并更新状态栏路径。" }
        return nil
    }

    var summary: String {
        if conflict { return "配置有冲突" }
        if isDirty { return "有未保存的修改" }
        if errorMessage != nil || statusLine == .invalid || parsedDraft == nil { return "请检查配置" }
        if needsMigration { return "有旧配置待迁移" }
        return "状态栏 · " + statusLine.label
    }

    var draftLine: SettingsManager.Object? { parsedDraft?["statusLine"] as? SettingsManager.Object }

    func toggleStatusLine(_ enabled: Bool) {
        updateDraft { draft in
            if enabled {
                if let disabledLine { draft["statusLine"] = disabledLine }
                else { manager.enableStatusLine(in: &draft) }
            } else {
                disabledLine = draft.removeValue(forKey: "statusLine") as? SettingsManager.Object
            }
        }
    }

    func updateDraft(_ change: (inout SettingsManager.Object) -> Void) {
        guard var settings = parsedDraft else { return }
        change(&settings)
        do { draft = String(decoding: try SettingsManager.encode(settings), as: UTF8.self) }
        catch { errorMessage = error.localizedDescription }
    }

    func reload() {
        do { load(try manager.read()) }
        catch { errorMessage = error.localizedDescription }
    }

    func save() {
        guard !conflict else { return }
        do {
            let data = Data(draft.utf8)
            try manager.save(data, replacing: baseline)
            load(data)
        } catch SettingsManager.Failure.changed {
            conflict = true
        } catch { errorMessage = error.localizedDescription }
    }

    func repair(installStatusLine: Bool = true) {
        guard canRepair else { return }
        do {
            try manager.repairManaged(installStatusLine: installStatusLine)
            reload()
        } catch { errorMessage = error.localizedDescription }
    }

    private func load(_ data: Data?) {
        disabledLine = nil
        baseline = data
        draft = data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        conflict = false
        errorMessage = nil
        guard var settings = parsedDraft else {
            statusLine = .invalid
            needsMigration = false
            return
        }
        statusLine = manager.statusLine(in: settings)
        needsMigration = manager.removeRetiredHooks(from: &settings) || statusLine == .legacy
    }

    /// Only restore a previously managed status line lost during an external rewrite.
    /// A manual disable, a custom command, or a malformed file must never be overwritten.
    func externalChange() {
        do {
            let updated = try manager.read()
            if isDirty {
                conflict = updated != baseline
                return
            }
            let previous = baseline.flatMap { try? SettingsManager.decode($0) }
            let restore = autoFixOnDrift && (statusLine == .bundled || statusLine == .legacy)
            load(updated)
            if restore, statusLine == .disabled, let previousLine = previous?["statusLine"] {
                guard var settings = parsedDraft else { return }
                settings["statusLine"] = previousLine
                manager.enableStatusLine(in: &settings)
                try manager.save(SettingsManager.encode(settings), replacing: updated)
                reload()
            }
        } catch { errorMessage = error.localizedDescription }
    }
}
