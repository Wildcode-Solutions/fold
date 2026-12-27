import Foundation

public struct RenamePair: Sendable, Hashable, Codable {
    public let from: String
    public let to: String
    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// Ce que l'utilisateur demande.
public enum FileOperation: Sendable {
    case copy([String], into: String)
    case move([String], into: String)
    case duplicate([String])
    case trash([String])
    /// Définitif : l'interface doit avoir demandé confirmation.
    case delete([String])
    case rename([RenamePair])
    /// Crée un dossier (nom libre trouvé automatiquement) et y range éventuellement des éléments.
    case createFolder(name: String, in: String, moving: [String])
    case createFile(name: String, in: String, contents: Data)
    case makeAlias([String], into: String)
    case compress([String], into: String)
    case extract([String], into: String)
    /// Annule les effets d'une opération précédente.
    case revert([FileChange])

    public var sources: [String] {
        switch self {
        case .copy(let paths, _), .move(let paths, _), .duplicate(let paths), .trash(let paths), .delete(let paths),
             .makeAlias(let paths, _), .compress(let paths, _), .extract(let paths, _), .createFolder(_, _, let paths): paths
        case .rename(let pairs): pairs.map(\.from)
        case .createFile: []
        case .revert(let changes): changes.map(\.path)
        }
    }
}

/// Un effet élémentaire sur le disque. La liste des effets d'une opération suffit à l'annuler :
/// on les défait un par un, du dernier au premier.
public enum FileChange: Sendable, Hashable, Codable {
    case created(String)
    case moved(from: String, to: String)
    case renamed([RenamePair])
    case trashed(original: String, trashed: String)
    /// Dossier source vidé puis supprimé par une fusion.
    case removedFolder(String)

    public var path: String {
        switch self {
        case .created(let path), .removedFolder(let path): path
        case .moved(_, let to): to
        case .renamed(let pairs): pairs.first?.to ?? ""
        case .trashed(let original, _): original
        }
    }
}

public struct OperationFailure: Sendable, Equatable {
    public let path: String
    public let error: FileOperationError
    public init(path: String, error: FileOperationError) {
        self.path = path
        self.error = error
    }
}

/// Ce qui s'est réellement passé.
public struct OperationReceipt: Sendable {
    public var changes: [FileChange] = []
    public var failures: [OperationFailure] = []
    public var skipped: [String] = []
    /// Éléments à sélectionner une fois l'opération finie.
    public var results: [String] = []
    public var wasCancelled = false

    public init() {}
    public var isUndoable: Bool { !changes.isEmpty }
}

public struct OperationProgress: Sendable, Equatable {
    public enum Phase: Sendable { case preparing, running, finishing }
    public var phase: Phase = .preparing
    public var totalBytes: Int64 = 0
    public var doneBytes: Int64 = 0
    public var totalItems = 0
    public var doneItems = 0
    public var currentName = ""

    public init() {}

    /// `nil` tant que l'avancement n'est pas mesurable.
    public var fraction: Double? {
        guard phase != .preparing else { return nil }
        if totalBytes > 0 { return min(1, Double(doneBytes) / Double(totalBytes)) }
        if totalItems > 0 { return min(1, Double(doneItems) / Double(totalItems)) }
        return nil
    }
}

// MARK: - Conflits

public struct FileConflict: Sendable {
    public struct Side: Sendable {
        public let path: String
        public let isDirectory: Bool
        public let size: Int64
        public let modified: TimeInterval
    }
    public let source: Side
    public let existing: Side
    /// Faux si remplacer détruirait la source elle-même (elle est rangée dans l'élément visé).
    public let canReplace: Bool
    public let canMerge: Bool
    /// Nombre d'autres conflits à venir, pour proposer « appliquer à tous ».
    public let remaining: Int
}

public enum ConflictChoice: Sendable, Hashable {
    case keepBoth, replace, merge, skip, cancel
}

public struct ConflictResolution: Sendable {
    public var choice: ConflictChoice
    public var applyToAll: Bool
    public init(_ choice: ConflictChoice, applyToAll: Bool = false) {
        self.choice = choice
        self.applyToAll = applyToAll
    }
}

// MARK: - Erreurs

public enum FileOperationError: Error, Sendable, Equatable {
    case notFound
    case permissionDenied
    case alreadyExists
    case intoItself
    case insufficientSpace(needed: Int64, available: Int64)
    case readOnlyVolume
    case trashUnavailable
    case locked
    case invalidName(String)
    case cancelled
    /// La copie ne correspond pas à l'original : l'original est conservé.
    case verificationFailed
    case containsSpecialFile(String)
    case passwordProtected
    case toolFailed(String)
    case system(Int32)

    public init(errno code: Int32) {
        self = switch code {
        case ENOENT: .notFound
        case EACCES, EPERM: .permissionDenied
        case EEXIST, ENOTEMPTY: .alreadyExists
        case ENOSPC, EDQUOT: .insufficientSpace(needed: 0, available: 0)
        case EROFS: .readOnlyVolume
        case ENAMETOOLONG: .invalidName("Le nom est trop long.")
        case ECANCELED: .cancelled
        default: .system(code)
        }
    }

    init(_ error: any Error) {
        if let known = error as? FileOperationError {
            self = known
            return
        }
        let cocoa = error as NSError
        if let posix = cocoa.underlyingErrors.first(where: { ($0 as NSError).domain == NSPOSIXErrorDomain }) {
            self.init(errno: Int32((posix as NSError).code))
            return
        }
        if cocoa.domain == NSPOSIXErrorDomain {
            self.init(errno: Int32(cocoa.code))
            return
        }
        self = switch cocoa.code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: .notFound
        case NSFileWriteNoPermissionError, NSFileReadNoPermissionError: .permissionDenied
        case NSFileWriteFileExistsError: .alreadyExists
        case NSFileWriteOutOfSpaceError: .insufficientSpace(needed: 0, available: 0)
        case NSFileWriteVolumeReadOnlyError: .readOnlyVolume
        case NSFeatureUnsupportedError: .trashUnavailable
        default: .toolFailed(cocoa.localizedDescription)
        }
    }

    public var message: String {
        switch self {
        case .notFound: return "l’élément n’existe plus"
        case .permissionDenied: return "vous n’avez pas l’autorisation nécessaire"
        case .alreadyExists: return "un élément porte déjà ce nom"
        case .intoItself: return "un dossier ne peut pas être placé dans lui-même"
        case .insufficientSpace(let needed, let available):
            guard needed > 0 else { return "il n’y a plus assez d’espace sur le disque" }
            let style = ByteCountFormatStyle(style: .file)
            return "il faut \(needed.formatted(style)) et il reste \(available.formatted(style))"
        case .readOnlyVolume: return "ce disque est en lecture seule"
        case .trashUnavailable: return "ce disque n’a pas de corbeille"
        case .locked: return "l’élément est verrouillé"
        case .invalidName(let reason): return reason
        case .cancelled: return "opération annulée"
        case .verificationFailed: return "la copie est incomplète, l’original a été conservé"
        case .containsSpecialFile(let name): return "« \(name) » est un fichier système spécial qui ne se copie pas"
        case .passwordProtected: return "l’archive est protégée par un mot de passe"
        case .toolFailed(let text): return text
        case .system(let code): return String(cString: strerror(code))
        }
    }
}

// MARK: - Contrôle

/// Pause et annulation, consultées par le moteur entre deux blocs copiés.
public final class OperationControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool { condition.withLock { cancelled } }
    public var isPaused: Bool { condition.withLock { paused } }

    public func pause() { condition.withLock { paused = true } }
    public func resume() {
        condition.withLock {
            paused = false
            condition.broadcast()
        }
    }
    public func cancel() {
        condition.withLock {
            cancelled = true
            paused = false
            condition.broadcast()
        }
    }

    /// Attend la fin d'une éventuelle pause. Rend `false` si l'opération est annulée.
    func checkpoint() -> Bool {
        condition.withLock {
            while paused, !cancelled { condition.wait() }
            return !cancelled
        }
    }
}
