import Foundation

/// Watch the nearest existing parent until settings.json is created. Re-bind after
/// atomic replacements and compare contents so our own writes never mask a later edit.
final class SettingsWatcher {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "so-tools.settings-watch")
    private var source: DispatchSourceFileSystemObject?
    private var debounceWork: DispatchWorkItem?
    private var lastContents: Data?
    private var active = false
    var onChange: (() -> Void)?

    init(fileURL: URL) { self.fileURL = fileURL }

    func start() {
        queue.sync {
            active = true
            establish()
            lastContents = try? Data(contentsOf: fileURL)
        }
    }

    func stop() {
        queue.sync {
            active = false
            debounceWork?.cancel()
            source?.cancel()
            source = nil
        }
    }

    func recordWrite(_ contents: Data) {
        queue.sync {
            guard active else { return }
            lastContents = contents
            establish()
            scheduleCheck()
        }
    }

    private func establish() {
        source?.cancel()
        source = nil
        var target = fileURL
        var descriptor = open(target.path, O_EVTONLY)
        while descriptor < 0 && target.path != "/" {
            target.deleteLastPathComponent()
            descriptor = open(target.path, O_EVTONLY)
        }
        guard descriptor >= 0 else { return }
        let watchingDirectory = target != fileURL
        let monitor = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .revoke],
            queue: queue
        )
        monitor.setEventHandler { [weak self] in
            guard let self, active, let flags = source?.data else { return }
            if watchingDirectory || !flags.intersection([.delete, .rename, .revoke]).isEmpty {
                establish()
            }
            scheduleCheck()
        }
        monitor.setCancelHandler { [descriptor] in close(descriptor) }
        source = monitor
        monitor.resume()
    }

    private func scheduleCheck() {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, active else { return }
            let latest = try? Data(contentsOf: fileURL)
            guard latest != lastContents else { return }
            lastContents = latest
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    deinit { source?.cancel() }
}
