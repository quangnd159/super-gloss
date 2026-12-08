import AppKit
import CoreServices

/// Says when anything changes under the dictionary folders (a dictionary dropped in,
/// replaced or removed, a folder renamed, its disk mounted or ejected), once the changes
/// have paused, so the library can follow without a restart.
@MainActor
final class FolderWatcher {
    /// How long the folders must stay quiet before `onChange` runs: a folder of
    /// dictionaries copied in arrives as one change, not one per file.
    private static let quiet: Duration = .milliseconds(750)

    private let onChange: () -> Void
    private var paths: [String] = []
    private var stream: FSEventStreamRef?
    private var pending: Task<Void, Never>?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        // A stream follows the disk it started on: start over when disks come and go.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.start()
                    self.changed()
                }
            }
        }
    }

    /// Watches `paths` from now on (and nothing else). The same paths again change nothing.
    func watch(_ paths: [String]) {
        guard paths != self.paths else { return }
        self.paths = paths
        start()
    }

    private func start() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        guard !paths.isEmpty else { return }
        // The model owns its watcher for the life of the app, so the stream can hold it unretained.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.changed() }
        }
        // WatchRoot: also hear about the folders themselves being renamed, moved or deleted.
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func changed() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.quiet)
            guard !Task.isCancelled else { return }
            self?.onChange()
        }
    }
}
