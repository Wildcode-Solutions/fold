import CoreServices
import Foundation

/// Prévient quand le contenu d'un des dossiers surveillés change.
public final class DirectoryWatcher: @unchecked Sendable {
    public enum Event: Sendable {
        /// Ces dossiers ont changé.
        case changed(Set<String>)
        /// Le dossier surveillé lui-même a été déplacé ou supprimé.
        case rootMoved
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "fold.watcher", qos: .userInitiated)
    /// Chemin réel → chemin tel que l'appelant le connaît (`/tmp` et `/private/tmp`).
    private let watched: [String: String]
    private let handler: @Sendable (Event) -> Void

    public init(paths: [String], latency: TimeInterval = 0.12, handler: @escaping @Sendable (Event) -> Void) {
        self.handler = handler
        watched = Dictionary(paths.map { (PathTools.canonical($0), $0) }, uniquingKeysWith: { first, _ in first })

        // Le flux garde une référence sur ce relais, pas sur `self` : pas de cycle.
        let relay = Unmanaged.passRetained(Relay(self))
        var context = FSEventStreamContext(
            version: 0, info: relay.toOpaque(), retain: nil,
            release: { Unmanaged<Relay>.fromOpaque($0!).release() }, copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(
            nil,
            { _, info, count, paths, flags, _ in
                let relay = Unmanaged<Relay>.fromOpaque(info!).takeUnretainedValue()
                let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                relay.owner?.receive(list, Array(UnsafeBufferPointer(start: flags, count: count)))
            },
            &context, Array(watched.keys) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency, FSEventStreamCreateFlags(flags)
        )
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit { stop() }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func receive(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        var changed: Set<String> = []
        for (path, flag) in zip(paths, flags) {
            if flag & UInt32(kFSEventStreamEventFlagRootChanged) != 0 {
                handler(.rootMoved)
                return
            }
            // Un événement concerne le dossier modifié ; on ignore ce qui se passe plus bas,
            // sauf si le noyau a perdu le détail et demande de tout relire.
            let mustRescan = flag & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0
            let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            if let known = watched[clean] {
                changed.insert(known)
            } else if mustRescan {
                for (real, known) in watched where PathTools.isSameOrInside(real, clean) { changed.insert(known) }
            }
        }
        if !changed.isEmpty { handler(.changed(changed)) }
    }

    private final class Relay {
        weak var owner: DirectoryWatcher?
        init(_ owner: DirectoryWatcher) { self.owner = owner }
    }
}
