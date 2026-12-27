import Foundation

/// Exécute une opération sur les fichiers. Bloquant : à lancer depuis une file dédiée.
///
/// Garanties :
/// - rien n'est jamais écrasé sans que `resolve` l'ait décidé ;
/// - une copie se prépare à l'écart puis apparaît d'un coup, complète, à sa place définitive ;
/// - ce qui est remplacé part à la corbeille ;
/// - un déplacement entre deux disques n'efface l'original qu'après vérification de la copie ;
/// - chaque effet est consigné dans le reçu, qui suffit à tout annuler.
public final class OperationRunner {
    public struct Environment: Sendable {
        /// Met un élément à la corbeille et rend son nouvel emplacement.
        public var trash: @Sendable (String) throws -> String

        public init(trash: @escaping @Sendable (String) throws -> String) { self.trash = trash }

        public static let live = Environment { path in
            var result: NSURL?
            try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: &result)
            guard let trashed = result?.path else { throw FileOperationError.trashUnavailable }
            return trashed
        }
    }

    private let operation: FileOperation
    private let control: OperationControl
    private let environment: Environment
    private let resolve: (FileConflict) -> ConflictResolution
    private let report: (OperationProgress) -> Void

    private var receipt = OperationReceipt()
    private var progress = OperationProgress()
    private var lastReport = DispatchTime(uptimeNanoseconds: 0)
    /// Réponses « appliquer à tous », gardées à part pour les dossiers et pour les fichiers.
    private var remembered: [Bool: ConflictChoice] = [:]
    private var conflictsLeft = 0
    private var stagingFolders: [dev_t: String] = [:]

    public init(
        _ operation: FileOperation,
        control: OperationControl = OperationControl(),
        environment: Environment = .live,
        resolve: @escaping (FileConflict) -> ConflictResolution = { _ in ConflictResolution(.keepBoth) },
        report: @escaping (OperationProgress) -> Void = { _ in }
    ) {
        self.operation = operation
        self.control = control
        self.environment = environment
        self.resolve = resolve
        self.report = report
    }

    public func run() -> OperationReceipt {
        defer { cleanStaging() }
        do {
            try perform()
        } catch .cancelled {
            receipt.wasCancelled = true
        } catch {
            fail(operation.sources.first ?? "", error)
        }
        return receipt
    }

    private func perform() throws(FileOperationError) {
        switch operation {
        case .copy(let sources, let directory): try transfer(sources, into: directory, moving: false)
        case .move(let sources, let directory): try transfer(sources, into: directory, moving: true)
        case .duplicate(let sources): try duplicate(sources)
        case .trash(let sources): try trash(sources)
        case .delete(let sources): try delete(sources)
        case .rename(let pairs): try rename(pairs)
        case .createFolder(let name, let directory, let moving): try createFolder(name, in: directory, moving: moving)
        case .createFile(let name, let directory, let contents): try createFile(name, in: directory, contents)
        case .makeAlias(let sources, let directory): try makeAliases(sources, into: directory)
        case .compress(let sources, let directory): try compress(sources, into: directory)
        case .extract(let archives, let directory): try extract(archives, into: directory)
        case .revert(let changes): try revert(changes)
        }
    }

    // MARK: - Copier et déplacer

    private func transfer(_ sources: [String], into directory: String, moving: Bool) throws(FileOperationError) {
        guard PathTools.isDirectory(directory) else { throw .notFound }
        let targetDevice = Self.volume(of: directory)

        var plan: [(source: String, target: String)] = []
        for source in Self.withoutNested(sources) {
            if !PathTools.exists(source) {
                fail(source, .notFound)
            } else if Self.contains(source, directory) {
                fail(source, .intoItself)
            } else {
                plan.append((source, PathTools.join(directory, PathTools.name(of: source))))
            }
        }

        // Sur le même disque, un déplacement ne copie rien : inutile de mesurer.
        let copied = plan.map(\.source).filter { !moving || PathTools.device(of: $0) != targetDevice }
        try measure(copied, for: directory)
        progress.totalItems += plan.count - copied.count
        conflictsLeft = plan.filter { PathTools.exists($0.target) && !Self.isDirectChild($0.source, of: directory) }.count
        begin()

        for (source, target) in plan {
            try checkpoint(PathTools.name(of: source))
            do {
                if let placed = try place(source, at: target, moving: moving) { receipt.results.append(placed) }
            } catch .cancelled {
                throw .cancelled
            } catch {
                fail(source, error)
            }
        }
    }

    /// Met `source` à `target` en réglant un éventuel conflit.
    /// Rend l'emplacement final, ou `nil` si l'élément a été ignoré.
    private func place(
        _ source: String, at wanted: String, moving: Bool, insideMerge: Bool = false
    ) throws(FileOperationError) -> String? {
        var target = wanted
        if Self.isDirectChild(source, of: PathTools.parent(of: target)) {
            // Déplacer sur place ne change rien ; copier sur place, c'est dupliquer.
            if moving {
                advance(items: 1)
                return source
            }
            target = freeDuplicate(of: source)
        }
        while true {
            if PathTools.exists(target) {
                switch try decide(source, target, insideMerge: insideMerge) {
                case .keepBoth:
                    target = freeNumbered(target)
                case .replace:
                    try replace(target, with: source, moving: moving)
                    return target
                case .merge:
                    try merge(source, into: target, moving: moving)
                    return target
                case .skip:
                    receipt.skipped.append(source)
                    return nil
                case .cancel:
                    throw .cancelled
                }
            }
            do {
                try install(source, at: target, moving: moving)
                return target
            } catch .alreadyExists {
                // Quelqu'un vient de créer ce nom : on repose la question.
                continue
            }
        }
    }

    /// Met en place un élément à un emplacement libre.
    private func install(_ source: String, at target: String, moving: Bool) throws(FileOperationError) {
        if moving {
            let code = Self.exclusiveRename(source, target)
            if code == 0 {
                receipt.changes.append(.moved(from: source, to: target))
                advance(items: 1)
                return
            }
            guard code == EXDEV else { throw Self.renameError(code) }
        }
        let staged = try stage(source, near: PathTools.parent(of: target), verified: moving)
        let code = Self.exclusiveRename(staged, target)
        guard code == 0 else { throw Self.renameError(code) }
        try finishTransfer(source, target, moving: moving)
    }

    /// Une copie est en place. Pour un déplacement, il reste à effacer l'original.
    private func finishTransfer(_ source: String, _ target: String, moving: Bool) throws(FileOperationError) {
        guard moving else {
            receipt.changes.append(.created(target))
            return
        }
        // Les données doivent être sur le disque de destination avant d'effacer la source.
        sync_volume_np(target, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        do {
            try Self.remove(source)
            receipt.changes.append(.moved(from: source, to: target))
        } catch {
            receipt.changes.append(.created(target))
            throw error
        }
    }

    /// Remplace `target`. L'ancien élément part à la corbeille, et revient si la suite échoue.
    private func replace(_ target: String, with source: String, moving: Bool) throws(FileOperationError) {
        let isPlainMove = moving && PathTools.device(of: source) == Self.volume(of: PathTools.parent(of: target))
        let incoming = isPlainMove ? source : try stage(source, near: PathTools.parent(of: target), verified: moving)

        let displaced: String
        var isInTrash = true
        do {
            displaced = try environment.trash(target)
        } catch {
            // Disque sans corbeille : on garde l'ancien à l'écart le temps de réussir.
            displaced = try stagingFolder(near: PathTools.parent(of: target)) + "/" + UUID().uuidString
            isInTrash = false
            let code = Self.exclusiveRename(target, displaced)
            guard code == 0 else { throw Self.renameError(code) }
        }

        let code = Self.exclusiveRename(incoming, target)
        guard code == 0 else {
            putBack(displaced, at: target)
            throw Self.renameError(code)
        }
        if isInTrash { receipt.changes.append(.trashed(original: target, trashed: displaced)) }
        if isPlainMove {
            receipt.changes.append(.moved(from: source, to: target))
            advance(items: 1)
        } else {
            try finishTransfer(source, target, moving: moving)
        }
    }

    /// Rend sa place à un élément écarté. Si elle vient d'être reprise, il revient sous un nom voisin :
    /// resté dans la zone de préparation, il disparaîtrait avec elle.
    private func putBack(_ displaced: String, at original: String) {
        var target = original
        for _ in 0..<100 {
            guard Self.exclusiveRename(displaced, target) == EEXIST else { return }
            target = freeNumbered(original)
        }
    }

    /// Verse le contenu d'un dossier dans un autre, en gardant ce qui n'existe que d'un côté.
    private func merge(_ source: String, into target: String, moving: Bool) throws(FileOperationError) {
        let children: [FileItem]
        do { children = try DirectoryReader.read(source) } catch {
            throw error == .permissionDenied ? .permissionDenied : .notFound
        }
        for child in Sorter.sort(children, by: SortOrder()) where child.name != ".DS_Store" {
            try checkpoint(child.name)
            do {
                _ = try place(child.path, at: PathTools.join(target, child.name), moving: moving, insideMerge: true)
            } catch .cancelled {
                throw .cancelled
            } catch {
                fail(child.path, error)
            }
        }
        guard moving else { return }
        if let rest = try? DirectoryReader.read(source), rest.allSatisfy({ $0.name == ".DS_Store" }) {
            unlink(PathTools.join(source, ".DS_Store"))
            if rmdir(source) == 0 { receipt.changes.append(.removedFolder(source)) }
        }
    }

    private func decide(_ source: String, _ target: String, insideMerge: Bool) throws(FileOperationError) -> ConflictChoice {
        let incoming = DirectoryReader.item(at: source), existing = DirectoryReader.item(at: target)
        guard let incoming, let existing else { return .keepBoth }
        let areFolders = incoming.isFolder && !incoming.isSymlink && existing.isFolder && !existing.isSymlink
        // La source est rangée dans l'élément visé : le remplacer la détruirait.
        let isSafe = !Self.contains(target, source)
        if insideMerge, areFolders, isSafe { return .merge }

        conflictsLeft = max(0, conflictsLeft - (insideMerge ? 0 : 1))
        let choice: ConflictChoice
        if let known = remembered[areFolders] {
            choice = known
        } else {
            let resolution = resolve(FileConflict(
                source: Self.side(incoming), existing: Self.side(existing),
                canReplace: isSafe, canMerge: areFolders && isSafe, remaining: conflictsLeft
            ))
            choice = resolution.choice
            if resolution.applyToAll, choice != .cancel { remembered[areFolders] = choice }
        }
        switch choice {
        case .replace where !isSafe: throw .intoItself
        case .merge where !areFolders || !isSafe: return .keepBoth
        default: return choice
        }
    }

    private static func side(_ item: FileItem) -> FileConflict.Side {
        FileConflict.Side(path: item.path, isDirectory: item.isDirectory, size: item.size, modified: item.modified)
    }

    // MARK: - Dupliquer, corbeille, suppression

    private func duplicate(_ sources: [String]) throws(FileOperationError) {
        let existing = Self.withoutNested(sources)
        if let first = existing.first { try measure(existing, for: PathTools.parent(of: first)) }
        begin()
        for source in existing {
            try checkpoint(PathTools.name(of: source))
            do throws(FileOperationError) {
                guard PathTools.exists(source) else { throw .notFound }
                let staged = try stage(source, near: PathTools.parent(of: source), verified: false)
                receipt.results.append(try settle(staged) { freeDuplicate(of: source) })
            } catch .cancelled {
                throw .cancelled
            } catch {
                fail(source, error)
            }
        }
    }

    private func trash(_ sources: [String]) throws(FileOperationError) {
        let items = Self.withoutNested(sources)
        progress.totalItems = items.count
        begin()
        for path in items {
            try checkpoint(PathTools.name(of: path))
            do {
                guard PathTools.exists(path) else { throw FileOperationError.notFound }
                receipt.changes.append(.trashed(original: path, trashed: try environment.trash(path)))
            } catch {
                fail(path, FileOperationError(error))
            }
            advance(items: 1)
        }
    }

    private func delete(_ sources: [String]) throws(FileOperationError) {
        let items = Self.withoutNested(sources)
        progress.totalItems = items.count
        begin()
        for path in items {
            try checkpoint(PathTools.name(of: path))
            do { try Self.remove(path) } catch { fail(path, error) }
            advance(items: 1)
        }
    }

    // MARK: - Renommer

    private func rename(_ pairs: [RenamePair]) throws(FileOperationError) {
        let active = pairs.filter { $0.from != $0.to }
        guard !active.isEmpty else {
            receipt.results = pairs.map(\.to)
            return
        }
        progress.totalItems = active.count
        begin()

        // On vérifie tout avant de toucher à quoi que ce soit : un lot passe en entier ou pas du tout.
        let sources = Set(active.map { Self.nameKey($0.from) })
        var targets: Set<String> = []
        for pair in active {
            guard PathTools.exists(pair.from) else { return fail(pair.from, .notFound) }
            guard targets.insert(Self.nameKey(pair.to)).inserted else { return fail(pair.from, .alreadyExists) }
            let isOccupied = PathTools.exists(pair.to) && !PathTools.isSameObject(pair.from, pair.to)
            guard !isOccupied || sources.contains(Self.nameKey(pair.to)) else { return fail(pair.from, .alreadyExists) }
        }

        // « a → b, b → a » : si un nom visé est encore porté par un élément du lot,
        // tout le monde passe d'abord par un nom provisoire.
        let needsDetour = active.contains {
            PathTools.exists($0.to) && !PathTools.isSameObject($0.from, $0.to)
        }
        var done: [(current: String, from: String)] = []
        func undoAll() {
            for step in done.reversed() { _ = Self.exclusiveRename(step.current, step.from) }
        }
        if needsDetour {
            var temporary: [String] = []
            for pair in active {
                let detour = PathTools.join(PathTools.parent(of: pair.from), ".fold-" + UUID().uuidString)
                let code = Self.exclusiveRename(pair.from, detour)
                guard code == 0 else {
                    undoAll()
                    return fail(pair.from, Self.renameError(code))
                }
                done.append((detour, pair.from))
                temporary.append(detour)
            }
            for (index, pair) in active.enumerated() {
                let code = Self.exclusiveRename(temporary[index], pair.to)
                guard code == 0 else {
                    undoAll()
                    return fail(pair.from, Self.renameError(code))
                }
                done.append((pair.to, temporary[index]))
                advance(items: 1)
            }
        } else {
            for pair in active {
                // Même objet : seule la casse change, et `RENAME_EXCL` croirait à un conflit.
                let isCaseChange = PathTools.isSameObject(pair.from, pair.to)
                let code = isCaseChange
                    ? (Foundation.rename(pair.from, pair.to) == 0 ? 0 : errno)
                    : Self.exclusiveRename(pair.from, pair.to)
                guard code == 0 else {
                    undoAll()
                    return fail(pair.from, Self.renameError(code))
                }
                done.append((pair.to, pair.from))
                advance(items: 1)
            }
        }
        receipt.changes.append(.renamed(active))
        receipt.results = pairs.map(\.to)
    }

    // MARK: - Créer

    private func createFolder(_ name: String, in directory: String, moving: [String]) throws(FileOperationError) {
        let path = try create(name, in: directory, isDirectory: true) { mkdir($0, 0o777) == 0 ? 0 : errno }
        if !moving.isEmpty { try transfer(moving, into: path, moving: true) }
        receipt.results = [path]
    }

    private func createFile(_ name: String, in directory: String, _ contents: Data) throws(FileOperationError) {
        let path = try create(name, in: directory, isDirectory: false) { path in
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
            guard fd >= 0 else { return errno }
            defer { close(fd) }
            let isWritten = contents.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0 { return false }
                    offset += count
                }
                return true
            }
            if isWritten { return 0 }
            let code = errno
            unlink(path)
            return code
        }
        receipt.results = [path]
    }

    private func create(
        _ name: String, in directory: String, isDirectory: Bool, _ make: (String) -> Int32
    ) throws(FileOperationError) -> String {
        if let problem = UniqueName.problem(with: name) { throw .invalidName(problem) }
        while true {
            let path = freeNumbered(PathTools.join(directory, name), isDirectory: isDirectory)
            let code = make(path)
            if code == EEXIST { continue }
            guard code == 0 else { throw FileOperationError(errno: code) }
            receipt.changes.append(.created(path))
            return path
        }
    }

    private func makeAliases(_ sources: [String], into directory: String) throws(FileOperationError) {
        progress.totalItems = sources.count
        begin()
        for source in sources {
            try checkpoint(PathTools.name(of: source))
            do {
                let data = try URL(filePath: source).bookmarkData(options: .suitableForBookmarkFile)
                let staged = try stagingFolder(near: directory) + "/" + UUID().uuidString
                try URL.writeBookmarkData(data, to: URL(filePath: staged))
                let name = PathTools.name(of: source) + " alias"
                receipt.results.append(try settle(staged) { freeNumbered(PathTools.join(directory, name)) })
            } catch {
                fail(source, FileOperationError(error))
            }
            advance(items: 1)
        }
    }

    // MARK: - Archives

    private func compress(_ sources: [String], into directory: String) throws(FileOperationError) {
        let items = sources.filter(PathTools.exists)
        guard let first = items.first else { throw .notFound }
        try measure(items, for: nil)
        begin()
        let name = items.count == 1
            ? (PathTools.isDirectory(first) ? PathTools.name(of: first) : PathTools.splitName(PathTools.name(of: first)).base)
            : "Archive"
        let staged = try stagingFolder(near: directory) + "/" + UUID().uuidString + ".zip"
        try Archiver(control: control) { [self] name in
            progress.currentName = name
            advance(items: 1)
        }.compress(items, to: staged)
        receipt.results = [try settle(staged) { freeNumbered(PathTools.join(directory, name + ".zip")) }]
    }

    private func extract(_ archives: [String], into directory: String) throws(FileOperationError) {
        begin()
        for archive in archives {
            try checkpoint(PathTools.name(of: archive))
            do throws(FileOperationError) {
                let folder = try stagingFolder(near: directory) + "/" + UUID().uuidString
                guard mkdir(folder, 0o700) == 0 else { throw FileOperationError(errno: errno) }
                try Archiver(control: control) { [self] name in
                    progress.currentName = name
                    send()
                }.extract(archive, into: folder)

                // Une archive à un seul élément se déballe tel quel ; sinon dans un dossier à son nom.
                let entries = try Archiver.meaningfulEntries(of: folder)
                if entries.count == 1, let only = entries.first {
                    let target = PathTools.join(directory, only.name)
                    receipt.results.append(try settle(only.path) { freeNumbered(target, isDirectory: only.isDirectory) })
                } else {
                    chmod(folder, 0o755)
                    let name = PathTools.splitName(PathTools.name(of: archive)).base
                    receipt.results.append(try settle(folder) { freeNumbered(PathTools.join(directory, name), isDirectory: true) })
                }
            } catch .cancelled {
                throw .cancelled
            } catch {
                fail(archive, error)
            }
        }
    }

    // MARK: - Annuler

    private func revert(_ changes: [FileChange]) throws(FileOperationError) {
        progress.totalItems = changes.count
        begin()
        for change in changes.reversed() {
            try checkpoint(PathTools.name(of: change.path))
            do {
                switch change {
                case .created(let path):
                    // Une copie annulée va à la corbeille : elle a pu être modifiée depuis.
                    guard PathTools.exists(path) else { throw FileOperationError.notFound }
                    receipt.changes.append(.trashed(original: path, trashed: try environment.trash(path)))
                case .moved(let from, let to):
                    try restore(to, to: from)
                    receipt.results.append(from)
                case .renamed(let pairs):
                    try rename(pairs.map { RenamePair(from: $0.to, to: $0.from) })
                case .trashed(let original, let trashed):
                    try restore(trashed, to: original)
                    // Refaire l'opération, ce sera remettre l'élément à la corbeille.
                    receipt.changes[receipt.changes.count - 1] = .created(original)
                    receipt.results.append(original)
                case .removedFolder(let path):
                    guard mkdir(path, 0o777) == 0 else { throw FileOperationError(errno: errno) }
                    receipt.changes.append(.created(path))
                }
            } catch {
                let known = FileOperationError(error)
                if known == .cancelled { throw .cancelled }
                fail(change.path, known)
            }
            advance(items: 1)
        }
    }

    private func restore(_ current: String, to original: String) throws(FileOperationError) {
        guard PathTools.exists(current) else { throw .notFound }
        guard PathTools.isDirectory(PathTools.parent(of: original)) else { throw .notFound }
        if PathTools.exists(original) { throw .alreadyExists }
        try install(current, at: original, moving: true)
    }

    // MARK: - Zone de préparation

    /// Copie `source` à l'écart, sur le volume de `directory`.
    private func stage(_ source: String, near directory: String, verified: Bool) throws(FileOperationError) -> String {
        let staged = try stagingFolder(near: directory) + "/" + UUID().uuidString
        do throws(FileOperationError) {
            try CopyEngine(control: control) { [self] bytes, items, name in
                progress.doneBytes += bytes
                if let name { progress.currentName = name }
                advance(items: items)
            }.copy(source, to: staged)
            if verified, !Self.isFaithful(staged, to: source) { throw .verificationFailed }
        } catch {
            try? Self.remove(staged)
            throw error
        }
        return staged
    }

    private func stagingFolder(near directory: String) throws(FileOperationError) -> String {
        let volume = Self.volume(of: directory)
        if let volume, let known = stagingFolders[volume] { return known }
        // Zone temporaire que macOS prévoit sur chaque volume et nettoie lui-même après un plantage.
        if let url = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: URL(filePath: directory), create: true
        ) {
            let path = url.path(percentEncoded: false)
            let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            if let volume, Self.volume(of: clean) == volume {
                stagingFolders[volume] = clean
                return clean
            }
            rmdir(clean)
        }
        let hidden = PathTools.join(directory, ".fold-" + UUID().uuidString)
        guard mkdir(hidden, 0o700) == 0 else { throw FileOperationError(errno: errno) }
        if let volume { stagingFolders[volume] = hidden }
        return hidden
    }

    private func cleanStaging() {
        for folder in stagingFolders.values { try? Self.remove(folder) }
        stagingFolders = [:]
    }

    /// Fait apparaître un élément préparé sous le premier nom libre.
    private func settle(_ staged: String, at freePath: () -> String) throws(FileOperationError) -> String {
        while true {
            let target = freePath()
            let code = Self.exclusiveRename(staged, target)
            if code == EEXIST { continue }
            guard code == 0 else { throw Self.renameError(code) }
            receipt.changes.append(.created(target))
            return target
        }
    }

    private func freeDuplicate(of source: String) -> String {
        let directory = PathTools.parent(of: source)
        let isDirectory = DirectoryReader.item(at: source)?.isDirectory ?? false
        let name = UniqueName.duplicate(of: PathTools.name(of: source), isDirectory: isDirectory) {
            PathTools.exists(PathTools.join(directory, $0))
        }
        return PathTools.join(directory, name)
    }

    private func freeNumbered(_ path: String, isDirectory: Bool? = nil) -> String {
        let directory = PathTools.parent(of: path)
        let name = UniqueName.numbered(
            PathTools.name(of: path), isDirectory: isDirectory ?? PathTools.isDirectory(path)
        ) { PathTools.exists(PathTools.join(directory, $0)) }
        return PathTools.join(directory, name)
    }

    // MARK: - Avancement

    /// Compte ce qu'il y a à copier et vérifie que la destination peut l'accueillir.
    private func measure(_ sources: [String], for directory: String?) throws(FileOperationError) {
        guard !sources.isEmpty else { return }
        report(progress)
        var needed: Int64 = 0
        let volume = directory.flatMap(Self.volume)
        let canClone = directory.flatMap {
            try? URL(filePath: $0).resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning
        } ?? false
        for source in sources {
            var bytes: Int64 = 0
            if let item = DirectoryReader.item(at: source) {
                if item.isDirectory, !item.isSymlink {
                    let measured = FolderSizer.measure(source, isCancelled: { [control] in control.isCancelled })
                    guard let measured else { throw .cancelled }
                    bytes = measured.bytes
                    progress.totalItems += max(1, measured.files)
                } else {
                    bytes = item.size
                    progress.totalItems += 1
                }
            }
            progress.totalBytes += bytes
            if !(canClone && PathTools.device(of: source) == volume) { needed += bytes }
        }
        if let directory, needed > 0, let available = Self.availableSpace(at: directory), needed > available {
            throw .insufficientSpace(needed: needed, available: available)
        }
    }

    private func begin() {
        progress.phase = .running
        report(progress)
    }

    private func checkpoint(_ name: String) throws(FileOperationError) {
        guard control.checkpoint() else { throw .cancelled }
        progress.currentName = name
        send()
    }

    private func advance(items: Int) {
        progress.doneItems += items
        send()
    }

    /// Pas plus de quinze rapports par seconde : au-delà, on ne ferait que ralentir la copie.
    private func send() {
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastReport.uptimeNanoseconds > 66_000_000 else { return }
        lastReport = now
        report(progress)
    }

    private func fail(_ path: String, _ error: FileOperationError) {
        receipt.failures.append(OperationFailure(path: path, error: error))
    }

    // MARK: - Primitives

    /// Renomme sans jamais écraser. Rend 0 ou un code d'erreur.
    static func exclusiveRename(_ from: String, _ to: String) -> Int32 {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
        let code = errno
        // Certains disques réseau ne connaissent pas `RENAME_EXCL`.
        guard code == ENOTSUP else { return code }
        if PathTools.exists(to) { return EEXIST }
        return Foundation.rename(from, to) == 0 ? 0 : errno
    }

    private static func renameError(_ code: Int32) -> FileOperationError {
        code == EINVAL ? .intoItself : FileOperationError(errno: code)
    }

    static func remove(_ path: String) throws(FileOperationError) {
        let flags = removefile_flags_t(REMOVEFILE_RECURSIVE) | removefile_flags_t(REMOVEFILE_ALLOW_LONG_PATHS)
        guard removefile(path, nil, flags) == 0 else { throw FileOperationError(errno: errno) }
    }

    /// Même nombre de fichiers et même volume de données des deux côtés.
    static func isFaithful(_ copy: String, to source: String) -> Bool {
        guard let a = DirectoryReader.item(at: source), let b = DirectoryReader.item(at: copy) else { return false }
        if !a.isDirectory || a.isSymlink { return a.size == b.size }
        guard let x = FolderSizer.measure(source), let y = FolderSizer.measure(copy) else { return false }
        return x.bytes == y.bytes && x.files == y.files && x.folders == y.folders && !x.isPartial && !y.isPartial
    }

    /// Le volume où atterrirait un élément créé dans ce dossier (liens suivis).
    private static func volume(of directory: String) -> dev_t? {
        var info = stat()
        return stat(directory, &info) == 0 ? info.st_dev : nil
    }

    private static func availableSpace(at directory: String) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? URL(filePath: directory).resourceValues(forKeys: keys) else { return nil }
        return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
    }

    /// `directory` est-il `container` ou quelque part dedans ? On compare les objets sur le disque
    /// en remontant, donc ni la casse ni les liens ne peuvent tromper le test.
    static func contains(_ container: String, _ path: String) -> Bool {
        var info = stat()
        guard lstat(container, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        var current = PathTools.canonical(path)
        while true {
            var candidate = stat()
            if lstat(current, &candidate) == 0, candidate.st_ino == info.st_ino, candidate.st_dev == info.st_dev { return true }
            if current == "/" { return false }
            current = PathTools.parent(of: current)
        }
    }

    private static func isDirectChild(_ path: String, of directory: String) -> Bool {
        var a = stat(), b = stat()
        return stat(PathTools.parent(of: path), &a) == 0 && stat(directory, &b) == 0
            && a.st_ino == b.st_ino && a.st_dev == b.st_dev
    }

    /// Retire les doublons et les éléments déjà contenus dans un dossier de la sélection.
    static func withoutNested(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        let unique = paths.filter { seen.insert($0).inserted }
        return unique.filter { path in
            var ancestor = PathTools.parent(of: path)
            while ancestor != "/" {
                if seen.contains(ancestor) { return false }
                ancestor = PathTools.parent(of: ancestor)
            }
            return true
        }
    }

    /// Deux noms égaux pour un disque qui ignore la casse et la forme des accents.
    private static func nameKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }
}
