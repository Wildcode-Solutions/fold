import Foundation

/// Parcourt une arborescence avec plusieurs fils d'exécution qui se partagent une pile de dossiers.
/// Bloquant : à appeler depuis une file dédiée, jamais depuis le fil principal.
final class ParallelWalker: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: [String]
    private var busy = 0
    private var stopped = false
    private let threads: Int

    init(roots: [String], threads: Int = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))) {
        pending = roots.reversed()
        self.threads = threads
    }

    func stop() {
        condition.withLock {
            stopped = true
            condition.broadcast()
        }
    }

    /// `visit` traite un dossier et rend les sous-dossiers à parcourir.
    func run(_ visit: @escaping @Sendable (_ directory: String, _ buffer: UnsafeMutableRawBufferPointer) -> [String]) {
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            Self.withoutDownloads {
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 16)
                defer { buffer.deallocate() }
                while let directory = next() {
                    finish(adding: visit(directory, buffer))
                }
            }
        }
    }

    private func next() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if stopped { return nil }
            if let directory = pending.popLast() {
                busy += 1
                return directory
            }
            if busy == 0 {
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
    }

    private func finish(adding directories: [String]) {
        condition.lock()
        defer { condition.unlock() }
        pending.append(contentsOf: directories)
        busy -= 1
        if busy == 0 || directories.count > 1 { condition.broadcast() } else if !directories.isEmpty { condition.signal() }
    }

    /// Parcourir un dossier iCloud non téléchargé déclencherait son téléchargement.
    /// On l'interdit pour ce fil, puis on rétablit le réglage : les fils de GCD sont réutilisés.
    static func withoutDownloads(_ body: () -> Void) {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(previous, 0)) }
        body()
    }
}
