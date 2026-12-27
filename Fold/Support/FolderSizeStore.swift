import FoldCore
import Foundation
import Synchronization

/// Calcule la taille des dossiers affichés, quelques-uns à la fois, et garde le résultat.
final class FolderSizeStore {
    static let shared = FolderSizeStore()

    private struct Known {
        var measure: FolderMeasure
        var date: Date
        /// Vrai tant que le calcul continue : la valeur affichée monte.
        var isGrowing: Bool
    }
    private var known: [String: Known] = [:]
    private var queue: [(path: String, owner: ObjectIdentifier)] = []
    private var running: [String: (flag: CancelFlag, owner: ObjectIdentifier)] = [:]
    private var observers: [ObjectIdentifier: (String) -> Void] = [:]

    private static let lanes = 3
    private static let freshness: TimeInterval = 45

    func observe(_ owner: AnyObject, _ action: @escaping (String) -> Void) { observers[ObjectIdentifier(owner)] = action }

    func measure(_ path: String) -> FolderMeasure? { known[path]?.measure }
    func isGrowing(_ path: String) -> Bool { known[path]?.isGrowing ?? false }

    func bytes(for items: [FileItem]) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for item in items where item.isDirectory { result[item.path] = known[item.path]?.measure.bytes }
        return result
    }

    /// Remplace les demandes en cours de `owner` par celles-ci.
    func request(_ items: [FileItem], for owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        let wanted = items.filter { $0.isDirectory && !$0.isSymlink && DiskAccess.canMeasure($0) }.map(\.path)
        let wantedSet = Set(wanted)
        queue.removeAll { $0.owner == id }
        for (path, task) in running where task.owner == id && !wantedSet.contains(path) { task.flag.raise() }
        let now = Date()
        for path in wanted where running[path] == nil {
            if let known = known[path], !known.isGrowing, now.timeIntervalSince(known.date) < Self.freshness { continue }
            queue.append((path, id))
        }
        advance()
    }

    func cancel(for owner: AnyObject) {
        request([], for: owner)
        observers[ObjectIdentifier(owner)] = nil
    }

    /// Le contenu a changé : la prochaine demande recalculera.
    func invalidate(_ path: String) {
        for key in known.keys where PathTools.isSameOrInside(path, key) { known[key]?.date = .distantPast }
    }

    private func advance() {
        while running.count < Self.lanes, !queue.isEmpty {
            let (path, owner) = queue.removeFirst()
            guard running[path] == nil else { continue }
            let flag = CancelFlag()
            running[path] = (flag, owner)
            Task {
                let result = await Disk.run(background: true) {
                    FolderSizer.measure(path, isCancelled: { flag.isRaised }) { partial in
                        Task { @MainActor in FolderSizeStore.shared.publish(partial, for: path, isGrowing: true, flag: flag) }
                    }
                }
                running[path] = nil
                if let result {
                    flag.raise()
                    known[path] = Known(measure: result, date: Date(), isGrowing: false)
                    observers.values.forEach { $0(path) }
                } else if known[path]?.isGrowing == true {
                    known[path] = nil
                }
                advance()
            }
        }
    }

    private func publish(_ measure: FolderMeasure, for path: String, isGrowing: Bool, flag: CancelFlag) {
        // Un rapport intermédiaire arrivé après la fin ne doit pas écraser le total.
        guard !flag.isRaised, (known[path]?.measure.bytes ?? 0) < measure.bytes else { return }
        known[path] = Known(measure: measure, date: Date(), isGrowing: isGrowing)
        observers.values.forEach { $0(path) }
    }
}

/// Drapeau d'arrêt partagé entre fils.
nonisolated final class CancelFlag: Sendable {
    private let raised = Atomic<Bool>(false)
    var isRaised: Bool { raised.load(ordering: .relaxed) }
    func raise() { raised.store(true, ordering: .relaxed) }
}

/// État Git des dépôts ouverts.
final class GitStore {
    static let shared = GitStore()

    private var known: [String: GitStatus] = [:]
    private var loading: Set<String> = []
    private var stale: Set<String> = []

    func status(for path: String) -> GitStatus? {
        guard Preferences.shared.showsGit, let root = GitStatus.root(containing: path) else { return nil }
        return known[root]
    }

    /// Recharge le dépôt qui contient `path`, puis prévient. Les demandes rapprochées sont regroupées.
    func refresh(_ path: String, completion: @escaping (GitStatus?) -> Void) {
        guard Preferences.shared.showsGit, let root = GitStatus.root(containing: path) else { return completion(nil) }
        guard loading.insert(root).inserted else {
            stale.insert(root)
            return
        }
        Task {
            var status: GitStatus?
            repeat {
                stale.remove(root)
                status = await Disk.run(background: true) { GitStatus.load(root: root) }
            } while stale.contains(root)
            loading.remove(root)
            known[root] = status
            completion(status)
        }
    }
}
