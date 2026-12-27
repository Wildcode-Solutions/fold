import Foundation
import Synchronization

public struct FolderMeasure: Sendable, Equatable, Codable {
    /// Somme des tailles logiques, comparable à la taille affichée pour un fichier.
    public var bytes: Int64 = 0
    /// Place réellement occupée sur le disque.
    public var diskBytes: Int64 = 0
    public var files = 0
    public var folders = 0
    /// Au moins un sous-dossier n'a pas pu être lu.
    public var isPartial = false

    public init() {}
}

public enum FolderSizer {
    /// Mesure un dossier en entier. Rend `nil` si le calcul a été interrompu.
    /// - Parameter progress: appelé de temps en temps, depuis n'importe quel fil.
    public static func measure(
        _ path: String,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        progress: (@Sendable (FolderMeasure) -> Void)? = nil
    ) -> FolderMeasure? {
        let totals = Totals()
        let walker = ParallelWalker(roots: [path] + (DirectoryReader.twin(of: path).map { [$0] } ?? []))
        walker.run { directory, buffer in
            if isCancelled() {
                walker.stop()
                return []
            }
            var local = FolderMeasure()
            var subfolders: [String] = []
            var hardLinks: [(inode: UInt64, size: Int64, disk: Int64)] = []
            do {
                try BulkEnumerator.forEach(in: directory, detail: .sizes, buffer: buffer) { entry in
                    if entry.isDirectory {
                        local.folders += 1
                        // Un autre volume monté ici ne fait pas partie du dossier.
                        if !entry.isMountPoint, !entry.isDataless { subfolders.append(PathTools.join(directory, entry.name)) }
                    } else {
                        local.files += 1
                        if entry.linkCount > 1 {
                            hardLinks.append((entry.inode, entry.size, entry.diskSize))
                        } else {
                            local.bytes += entry.size
                            local.diskBytes += entry.diskSize
                        }
                    }
                    return true
                }
            } catch {
                local.isPartial = true
            }
            totals.add(local, hardLinks: hardLinks, progress: progress)
            return subfolders
        }
        return isCancelled() ? nil : totals.value
    }

    private final class Totals: Sendable {
        private struct State {
            var measure = FolderMeasure()
            var seenLinks: Set<UInt64> = []
            var lastReport = DispatchTime.now()
        }
        private let state = Mutex(State())

        var value: FolderMeasure { state.withLock { $0.measure } }

        func add(
            _ local: FolderMeasure, hardLinks: [(inode: UInt64, size: Int64, disk: Int64)],
            progress: (@Sendable (FolderMeasure) -> Void)?
        ) {
            let report: FolderMeasure? = state.withLock { state in
                state.measure.bytes += local.bytes
                state.measure.diskBytes += local.diskBytes
                state.measure.files += local.files
                state.measure.folders += local.folders
                state.measure.isPartial = state.measure.isPartial || local.isPartial
                // Un fichier accessible par plusieurs noms n'occupe sa place qu'une fois.
                for link in hardLinks where state.seenLinks.insert(link.inode).inserted {
                    state.measure.bytes += link.size
                    state.measure.diskBytes += link.disk
                }
                let now = DispatchTime.now()
                guard progress != nil, now.uptimeNanoseconds - state.lastReport.uptimeNanoseconds > 120_000_000 else { return nil }
                state.lastReport = now
                return state.measure
            }
            if let report { progress?(report) }
        }
    }
}
