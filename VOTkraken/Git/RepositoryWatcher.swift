import CoreServices
import Foundation

/// Reports file changes under some folders, ignoring git's own noise.
final class RepositoryWatcher: @unchecked Sendable {
    /// Owned by the stream, so a callback in flight never outlives it.
    private final class Handler {
        let onChange: @Sendable (Set<String>) -> Void
        init(_ onChange: @escaping @Sendable (Set<String>) -> Void) { self.onChange = onChange }
    }

    private let queue = DispatchQueue(label: "VOTkraken.watcher")
    private var stream: FSEventStreamRef?

    init(paths: [String], onChange: @escaping @Sendable (Set<String>) -> Void) {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Handler(onChange)).toOpaque(), retain: nil,
            release: { info in info.map { Unmanaged<Handler>.fromOpaque($0).release() } }, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let relevant = Set(changed.filter(RepositoryWatcher.isRelevant))
            if !relevant.isEmpty { handler.onChange(relevant) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
                                     FSEventStreamCreateFlags(flags))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// The locks are git's only inside its own folder: `Cargo.lock` is one more file.
    static func isRelevant(_ path: String) -> Bool {
        !(path.hasSuffix(".lock") && path.contains(".git/")) && !path.contains(".git/objects/")
    }
}
