import AppKit
import FoldCore

/// Règles du glisser-déposer, les mêmes partout : liste, grille, chemin, barre latérale, onglets.
enum DropLogic {
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// Le contenu d'un glisser ne change pas en route : on ne le lit qu'une fois.
    private static var cached: (sequence: Int, paths: [String]) = (-1, [])

    static func paths(_ info: any NSDraggingInfo) -> [String] {
        if cached.sequence == info.draggingSequenceNumber { return cached.paths }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        cached = (info.draggingSequenceNumber, urls.map(\.cleanPath))
        return cached.paths
    }

    /// Déplacer sur un même disque, copier d'un disque à l'autre. ⌥ force la copie, ⌘ le déplacement,
    /// ⌥⌘ crée un alias : macOS restreint alors les choix proposés, il suffit de les respecter.
    static func operation(for info: any NSDraggingInfo, into directory: String) -> NSDragOperation {
        let offered = info.draggingSourceOperationMask
        let sources = paths(info)
        guard let first = sources.first else {
            return info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self]) ? .copy : []
        }
        if sources.contains(where: { PathTools.isSameOrInside(directory, $0) }) { return [] }
        if offered == .link { return .link }
        let isAlreadyHere = sources.allSatisfy { PathTools.parent(of: $0) == directory }
        if isAlreadyHere { return offered == .copy ? .copy : [] }

        let isSameDisk = PathTools.device(of: first) == PathTools.device(of: directory)
        if offered.contains(.move), isSameDisk || !offered.contains(.copy) { return .move }
        if offered.contains(.copy) { return .copy }
        if offered.contains(.generic) { return isSameDisk ? .move : .copy }
        return []
    }

    @discardableResult
    static func perform(_ info: any NSDraggingInfo, into directory: String, then: (([String]) -> Void)? = nil) -> Bool {
        let operation = operation(for: info, into: directory)
        let sources = paths(info)
        let finish = { (receipt: OperationReceipt) -> Void in then?(receipt.results) }
        guard !sources.isEmpty else { return receivePromises(info, into: directory, finish) }
        switch operation {
        case .move: OperationCenter.shared.perform(.move(sources, into: directory), in: info.draggingDestinationWindow, then: finish)
        case .copy: OperationCenter.shared.perform(.copy(sources, into: directory), in: info.draggingDestinationWindow, then: finish)
        case .link: OperationCenter.shared.perform(.makeAlias(sources, into: directory), in: info.draggingDestinationWindow, then: finish)
        default: return false
        }
        return true
    }

    /// Fichiers que l'app d'origine fabrique au moment du dépôt : pièce jointe de Mail, photo, image d'un site.
    private static func receivePromises(_ info: any NSDraggingInfo, into directory: String, _ finish: @escaping (OperationReceipt) -> Void) -> Bool {
        let receivers = info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        guard !receivers.isEmpty, let inbox = PromiseInbox(for: directory, window: info.draggingDestinationWindow, finish) else { return false }
        inbox.receive(receivers)
        return true
    }
}

/// Reçoit les fichiers promis à l'écart, puis les range : un fichier du même nom n'est jamais écrasé.
private final class PromiseInbox {
    private let folder: URL
    private let directory: String
    private weak var window: NSWindow?
    private let finish: (OperationReceipt) -> Void
    private let queue = OperationQueue()
    private var received: [String] = []
    private var flush: Task<Void, Never>?

    init?(for directory: String, window: NSWindow?, _ finish: @escaping (OperationReceipt) -> Void) {
        // Sur le même disque que la destination : ranger ne coûte alors rien.
        guard let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: URL(filePath: directory), create: true)
        else { return nil }
        self.folder = folder
        self.directory = directory
        self.window = window
        self.finish = finish
    }

    func receive(_ receivers: [NSFilePromiseReceiver]) {
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                let path = error == nil ? url.cleanPath : nil
                Task { @MainActor in self.add(path) }
            }
        }
    }

    /// Une app peut annoncer un nombre de fichiers et en livrer un autre. Plutôt que de compter,
    /// on range ce qui est arrivé dès que plus rien n'arrive.
    private func add(_ path: String?) {
        guard let path else { return OperationCenter.shared.inform("Le fichier n’a pas pu être récupéré", isFailure: true) }
        received.append(path)
        flush?.cancel()
        flush = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let batch = received
            received = []
            // Copier et non déplacer : annuler doit mener à la corbeille, pas à un dossier temporaire.
            OperationCenter.shared.perform(.copy(batch, into: directory), in: window) { [self] receipt in
                finish(receipt)
                for path in batch { unlink(path) }
                rmdir(folder.cleanPath)
            }
        }
    }
}
