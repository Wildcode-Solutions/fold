import AppKit
import FoldCore
import Observation

/// Une opération en cours, telle que la pastille l'affiche.
@Observable
final class RunningOperation: Identifiable {
    let id = UUID()
    let title: String
    let control = OperationControl()
    fileprivate(set) var progress = OperationProgress()
    /// N'apparaît qu'après un court délai : une copie instantanée ne doit pas clignoter.
    fileprivate(set) var isVisible = false
    fileprivate(set) var remaining: TimeInterval?
    private(set) var isPaused = false
    @ObservationIgnored private let start = Date()

    init(title: String) { self.title = title }

    func togglePause() {
        isPaused.toggle()
        if isPaused { control.pause() } else { control.resume() }
    }

    fileprivate func update(_ progress: OperationProgress) {
        self.progress = progress
        let elapsed = Date().timeIntervalSince(start)
        guard let fraction = progress.fraction, fraction > 0.03, elapsed > 1.5 else { return }
        let estimate = elapsed / fraction * (1 - fraction)
        // Lissé : une estimation qui saute d'une seconde à l'autre n'aide personne.
        remaining = remaining.map { $0 * 0.8 + estimate * 0.2 } ?? estimate
    }
}

/// Lance les opérations, retient comment les annuler, et prévient l'interface.
@Observable
final class OperationCenter {
    static let shared = OperationCenter()

    struct Notice: Identifiable, Equatable {
        enum Tone { case success, failure }
        let id = UUID()
        let text: String
        let detail: String?
        let tone: Tone
        let canUndo: Bool
    }

    private struct Record {
        let name: String
        let changes: [FileChange]
    }

    private(set) var running: [RunningOperation] = []
    private(set) var notice: Notice?
    private var undoStack: [Record] = []
    private var redoStack: [Record] = []
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// Remplacé pendant les essais, pour ne jamais toucher à la vraie corbeille.
    @ObservationIgnored var environment = OperationRunner.Environment.live

    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }
    var visible: [RunningOperation] { running.filter(\.isVisible) }

    // MARK: - Lancer

    /// - Parameters:
    ///   - window: où poser les questions. Par défaut, la fenêtre de Fold la plus en avant.
    ///   - then: appelé sur le fil principal avec les éléments obtenus.
    func perform(_ operation: FileOperation, in window: NSWindow? = nil, then: ((OperationReceipt) -> Void)? = nil) {
        let words = Wording(operation)
        run(operation, title: words.running, in: window) { [self] receipt in
            if receipt.isUndoable {
                undoStack.append(Record(name: words.name, changes: receipt.changes))
                if undoStack.count > 100 { undoStack.removeFirst() }
                redoStack = []
            }
            announce(receipt, words)
            then?(receipt)
        }
    }

    func undo(then: ((OperationReceipt) -> Void)? = nil) {
        guard let record = undoStack.popLast() else { return NSSound.beep() }
        run(.revert(record.changes), title: "Annulation") { [self] receipt in
            if receipt.isUndoable { redoStack.append(Record(name: record.name, changes: receipt.changes)) }
            announceReversal(receipt, "Annulé : \(record.name)")
            then?(receipt)
        }
    }

    func redo(then: ((OperationReceipt) -> Void)? = nil) {
        guard let record = redoStack.popLast() else { return NSSound.beep() }
        run(.revert(record.changes), title: "Rétablissement") { [self] receipt in
            if receipt.isUndoable { undoStack.append(Record(name: record.name, changes: receipt.changes)) }
            announceReversal(receipt, "Rétabli : \(record.name)")
            then?(receipt)
        }
    }

    /// Au moment de poser une question : la fenêtre d'origine a pu être fermée entre-temps, et
    /// un dépôt depuis une autre app n'active pas Fold.
    private static func ask(_ conflict: FileConflict, near origin: NSWindow?) async -> ConflictResolution {
        let window = [origin, NSApp.mainWindow].compactMap { $0 }.first { $0 is MainWindow && $0.isVisible }
            ?? NSApp.orderedWindows.first { $0 is MainWindow && $0.isVisible }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        return await ConflictPrompt.ask(conflict, in: window)
    }

    private func run(_ operation: FileOperation, title: String, in window: NSWindow? = nil, completion: @escaping (OperationReceipt) -> Void) {
        let task = RunningOperation(title: title)
        running.append(task)
        let window = window ?? NSApp.mainWindow
        let control = task.control
        let environment = environment
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            task.isVisible = true
        }
        Task {
            let receipt = await Disk.run {
                OperationRunner(operation, control: control, environment: environment, resolve: { conflict in
                    // Le moteur attend sur son propre fil pendant que l'utilisateur choisit.
                    let answer = Answer()
                    Task { @MainActor in answer.give(await Self.ask(conflict, near: window)) }
                    return answer.wait()
                }, report: { progress in
                    Task { @MainActor in task.update(progress) }
                }).run()
            }
            running.removeAll { $0.id == task.id }
            completion(receipt)
        }
    }

    private nonisolated final class Answer: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private var value = ConflictResolution(.cancel)
        func give(_ resolution: ConflictResolution) {
            value = resolution
            semaphore.signal()
        }
        func wait() -> ConflictResolution {
            semaphore.wait()
            return value
        }
    }

    // MARK: - Annoncer

    private func announce(_ receipt: OperationReceipt, _ words: Wording) {
        if !receipt.failures.isEmpty { return show(failures: receipt) }
        let count = receipt.changes.isEmpty ? 0 : max(receipt.results.count, words.isRemoval ? receipt.changes.count : 0)
        guard let text = words.done(count, first: receipt.results.first), !receipt.wasCancelled else { return }
        show(Notice(text: text, detail: nil, tone: .success, canUndo: receipt.isUndoable), for: 6)
    }

    private func announceReversal(_ receipt: OperationReceipt, _ text: String) {
        if !receipt.failures.isEmpty { return show(failures: receipt) }
        show(Notice(text: text, detail: nil, tone: .success, canUndo: false), for: 2.5)
    }

    private func show(failures receipt: OperationReceipt) {
        guard let first = receipt.failures.first else { return }
        let name = PathTools.displayName(PathTools.name(of: first.path))
        let text = receipt.failures.count == 1
            ? "« \(name) » : \(first.error.message)"
            : "\(receipt.failures.count) éléments n’ont pas pu être traités"
        let detail = receipt.failures.prefix(12).map { "\(PathTools.name(of: $0.path)) : \($0.error.message)" }.joined(separator: "\n")
        show(Notice(text: text, detail: detail, tone: .failure, canUndo: receipt.isUndoable), for: 12)
    }

    func inform(_ text: String, isFailure: Bool = false) {
        show(Notice(text: text, detail: nil, tone: isFailure ? .failure : .success, canUndo: false), for: isFailure ? 8 : 2.5)
    }

    private func show(_ notice: Notice, for duration: TimeInterval) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled { self.notice = nil }
        }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }
}

/// Les mots pour dire chaque opération, pendant et après.
private struct Wording {
    let running: String
    let name: String
    let isRemoval: Bool
    private let participle: (singular: String, plural: String)?

    init(_ operation: FileOperation) {
        let sources = operation.sources
        let what = sources.count == 1
            ? "« \(PathTools.displayName(PathTools.name(of: sources[0]))) »"
            : Formatting.count(sources.count, "élément", "éléments")
        var removal = false
        switch operation {
        case .copy: (running, name, participle) = ("Copie de \(what)", "la copie", ("copié", "copiés"))
        case .move: (running, name, participle) = ("Déplacement de \(what)", "le déplacement", ("déplacé", "déplacés"))
        case .duplicate: (running, name, participle) = ("Duplication de \(what)", "la duplication", nil)
        case .trash:
            (running, name, participle) = ("Mise à la corbeille", "la mise à la corbeille", ("mis à la corbeille", "mis à la corbeille"))
            removal = true
        case .delete: (running, name, participle) = ("Suppression de \(what)", "la suppression", nil)
        case .rename: (running, name, participle) = ("Renommage", "le renommage", sources.count > 1 ? ("renommé", "renommés") : nil)
        case .createFolder: (running, name, participle) = ("Nouveau dossier", "la création du dossier", nil)
        case .createFile: (running, name, participle) = ("Nouveau fichier", "la création du fichier", nil)
        case .makeAlias: (running, name, participle) = ("Création d’alias", "la création d’alias", nil)
        case .compress: (running, name, participle) = ("Compression de \(what)", "la compression", ("compressé", "compressés"))
        case .extract: (running, name, participle) = ("Extraction de \(what)", "l’extraction", ("extrait", "extraits"))
        case .revert: (running, name, participle) = ("Annulation", "l’annulation", nil)
        }
        isRemoval = removal
    }

    func done(_ count: Int, first: String?) -> String? {
        guard let participle, count > 0 else { return nil }
        if count == 1 {
            guard let first else { return "Élément \(participle.singular)" }
            return "« \(PathTools.displayName(PathTools.name(of: first))) » \(participle.singular)"
        }
        return "\(Formatting.count(count, "élément", "éléments")) \(participle.plural)"
    }
}
