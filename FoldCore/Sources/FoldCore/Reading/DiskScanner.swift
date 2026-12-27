import Foundation
import Synchronization

/// Un élément de l'analyse du disque. Un dossier garde ses sous-dossiers et ses gros fichiers ;
/// les petits fichiers sont réunis dans `looseBytes`, pour que chaque total reste exact.
public struct ScanNode: Sendable {
    public enum Kind: Sendable, Equatable {
        case folder
        case file
        /// Dossier protégé par macOS, laissé de côté faute d'accès complet au disque.
        case skipped
        /// Dossier qu'aucune lecture n'a pu ouvrir.
        case unreadable
    }

    public let name: String
    public let kind: Kind
    /// Taille logique totale, sous-dossiers compris.
    public let bytes: Int64
    /// Nombre de fichiers, sous-dossiers compris.
    public let fileCount: Int
    /// Sous-dossiers et fichiers d'au moins `DiskScanner.minimumFileBytes`, du plus gros au plus petit.
    public let children: [ScanNode]
    /// Fichiers plus petits, directement dans ce dossier : ils ne sont pas listés un à un.
    public let looseBytes: Int64
    public let looseCount: Int
    /// Au moins un sous-dossier n'a pas pu être lu entièrement.
    public let isPartial: Bool

    public var isFolder: Bool { kind != .file }
}

/// L'analyse d'un volume entier, à un instant donné.
public struct DiskScan: Sendable {
    public let root: String
    public let tree: ScanNode
    public let date: Date
    public let duration: TimeInterval
    /// Dossiers laissés de côté parce que macOS les protège.
    public let skippedCount: Int

    /// Le nœud à `path`, s'il fait partie de l'analyse. Tous les dossiers y figurent, les petits fichiers non.
    public func node(at path: String) -> ScanNode? {
        guard PathTools.isSameOrInside(path, root) else { return nil }
        var node = tree
        let relative = path == root ? "" : String(path.dropFirst(root == "/" ? 1 : root.count + 1))
        for part in relative.split(separator: "/") {
            guard let child = node.children.first(where: { $0.name == part }) else { return nil }
            node = child
        }
        return node
    }
}

/// Où en est une analyse en cours.
public struct ScanProgress: Sendable, Equatable {
    public var folders = 0
    public var files = 0
    public var bytes: Int64 = 0

    public init() {}
}

public enum DiskScanner {
    /// Les fichiers plus petits que ceci ne sont pas listés un à un : leur total reste dans leur dossier.
    public static let minimumFileBytes: Int64 = 128 * 1024

    /// Parcourt `root` en entier. Rend `nil` si l'analyse a été arrêtée : rien n'est gardé alors.
    /// - Parameters:
    ///   - skips: dossiers à ne pas entrer (protégés par macOS). Ils apparaissent, sans contenu.
    ///   - progress: appelé de temps en temps, depuis un fil de calcul.
    public static func scan(
        _ root: String,
        skips: @escaping @Sendable (String) -> Bool = { _ in false },
        isCancelled: @escaping @Sendable () -> Bool = { false },
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> DiskScan? {
        let started = Date()
        let records = Mutex<[String: Record]>([:])
        let seenLinks = Mutex<Set<UInt64>>([])
        let counter = Counter(report: progress)

        let walker = ParallelWalker(roots: [root])
        walker.run { directory, buffer in
            if isCancelled() {
                walker.stop()
                return []
            }
            var record = Record()
            if skips(directory) {
                record.state = .skipped
                records.withLock { $0[directory] = record }
                counter.add(folders: 1, files: 0, bytes: 0)
                return []
            }
            var entriesRead = 0
            do {
                try BulkEnumerator.forEach(in: directory, detail: .sizes, buffer: buffer) { entry in
                    entriesRead += 1
                    if entry.isDirectory {
                        // Un autre volume monté ici, ou un dossier iCloud pas encore téléchargé, ne fait pas partie du disque.
                        if !entry.isMountPoint, !entry.isDataless { record.folders.append(entry.name) }
                    } else if entry.isRegular {
                        // Un fichier accessible par plusieurs noms n'occupe sa place qu'une fois.
                        if entry.linkCount > 1, !seenLinks.withLock({ $0.insert(entry.inode).inserted }) { return true }
                        record.fileCount += 1
                        if entry.size >= minimumFileBytes {
                            record.files.append((entry.name, entry.size))
                        } else {
                            record.looseBytes += entry.size
                            record.looseCount += 1
                        }
                    }
                    return true
                }
            } catch {
                record.isPartial = true
                if entriesRead == 0 { record.state = .unreadable }
            }
            let subfolders = record.folders.map { PathTools.join(directory, $0) }
            let bytes = record.looseBytes + record.files.reduce(Int64(0)) { $0 + $1.size }
            records.withLock { $0[directory] = record }
            counter.add(folders: 1, files: record.fileCount, bytes: bytes)
            return subfolders
        }
        guard !isCancelled() else { return nil }

        let table = records.withLock { $0 }
        let tree = build(root, name: PathTools.name(of: root), table)
        let skipped = table.values.filter { $0.state == .skipped }.count
        return DiskScan(
            root: root, tree: tree, date: Date(),
            duration: Date().timeIntervalSince(started), skippedCount: skipped
        )
    }

    /// Ce qu'une lecture rapporte d'un dossier, avant d'être assemblé en arbre.
    private struct Record: Sendable {
        enum State: Sendable { case readable, skipped, unreadable }
        var state = State.readable
        var folders: [String] = []
        var files: [(name: String, size: Int64)] = []
        var looseBytes: Int64 = 0
        var looseCount = 0
        /// Fichiers directs, petits ou gros.
        var fileCount = 0
        var isPartial = false
    }

    private static func build(_ path: String, name: String, _ records: [String: Record]) -> ScanNode {
        guard let record = records[path], record.state == .readable else {
            let kind: ScanNode.Kind = records[path]?.state == .skipped ? .skipped : .unreadable
            return ScanNode(
                name: name, kind: kind, bytes: 0, fileCount: 0, children: [],
                looseBytes: 0, looseCount: 0, isPartial: records[path]?.isPartial ?? false
            )
        }
        var children: [ScanNode] = []
        children.reserveCapacity(record.folders.count + record.files.count)
        var bytes = record.looseBytes
        var count = record.fileCount
        var partial = record.isPartial
        for folder in record.folders {
            let child = build(PathTools.join(path, folder), name: folder, records)
            bytes += child.bytes
            count += child.fileCount
            partial = partial || child.isPartial
            children.append(child)
        }
        for file in record.files {
            bytes += file.size
            children.append(ScanNode(
                name: file.name, kind: .file, bytes: file.size, fileCount: 1, children: [],
                looseBytes: 0, looseCount: 0, isPartial: false
            ))
        }
        children.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
        return ScanNode(
            name: name, kind: .folder, bytes: bytes, fileCount: count, children: children,
            looseBytes: record.looseBytes, looseCount: record.looseCount, isPartial: partial
        )
    }

    /// Compteurs partagés par les fils, avec un rapport au plus toutes les 250 ms.
    private final class Counter: Sendable {
        private struct State {
            var progress = ScanProgress()
            var lastReport = DispatchTime.now()
        }
        private let state = Mutex(State())
        private let report: (@Sendable (ScanProgress) -> Void)?

        init(report: (@Sendable (ScanProgress) -> Void)?) {
            self.report = report
        }

        func add(folders: Int, files: Int, bytes: Int64) {
            let snapshot: ScanProgress? = state.withLock { state in
                state.progress.folders += folders
                state.progress.files += files
                state.progress.bytes += bytes
                let now = DispatchTime.now()
                guard report != nil, now.uptimeNanoseconds - state.lastReport.uptimeNanoseconds > 250_000_000 else { return nil }
                state.lastReport = now
                return state.progress
            }
            if let snapshot { report?(snapshot) }
        }
    }
}
