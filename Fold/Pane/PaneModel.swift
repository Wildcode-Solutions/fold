import AppKit
import FoldCore

protocol PaneModelDelegate: AnyObject {
    func paneModel(_ model: PaneModel, didUpdate update: PaneModel.Update)
    /// Chemin, historique, présentation ou branche Git : l'en-tête doit se rafraîchir.
    func paneModelDidChangeLocation(_ model: PaneModel)
    /// Filtre, recherche, sélection, chargement : la pastille doit se rafraîchir.
    func paneModelDidChangeStatus(_ model: PaneModel)
}

/// Tout ce qu'un panneau sait : où il est, ce qu'il montre, ce qui est sélectionné.
/// Aucune vue ici ; les vues demandent et sont prévenues.
final class PaneModel {
    nonisolated struct Row: Hashable, Sendable {
        let item: FileItem
        let depth: Int
        let isExpanded: Bool
    }

    enum Transition { case none, forward, backward }

    enum Update {
        case replaced(Transition)
        case changed(removed: IndexSet, inserted: IndexSet, refreshed: IndexSet)
        /// Mêmes lignes, mais tailles de dossiers, état Git ou surlignage ont changé.
        case decorations
        /// Les lettres trouvées ont changé, dans des lignes restées en place.
        case highlights
    }

    enum State: Equatable {
        case loading, ready
        case failed(ReadError)
    }

    enum Scope: Int, CaseIterable {
        case here, below, contents

        var title: String {
            switch self {
            case .here: "Ici"
            case .below: "Sous-dossiers"
            case .contents: "Contenu"
            }
        }
    }

    private struct Visit {
        var path: String
        var selection: Set<String> = []
        var scroll: CGFloat = 0
    }

    weak var delegate: PaneModelDelegate?

    private(set) var path: String
    private(set) var state: State = .loading
    private(set) var rows: [Row] = []
    private(set) var indexes: [String: Int] = [:]
    private(set) var highlights: [String: [NSRange]] = [:]
    private(set) var settings: ViewSettings
    private(set) var git: GitStatus?
    private(set) var query = ""
    private(set) var scope: Scope = .here
    private(set) var isSearching = false
    /// Position de défilement à rétablir au prochain remplacement du contenu.
    private(set) var restoredScroll: CGFloat = 0

    var selection: Set<String> = [] {
        didSet { if selection != oldValue, !isUpdatingRows { delegate?.paneModelDidChangeStatus(self) } }
    }
    /// Vrai entre le choix d'une sélection et l'arrivée des lignes qui la contiennent : prévenir
    /// les vues à ce moment-là les ferait défiler vers une ancienne position.
    private var isUpdatingRows = false
    /// Position actuelle, tenue à jour par la vue pour que « Précédent » la retrouve.
    var scroll: CGFloat = 0

    /// Contenu brut du dossier et de ceux dépliés sur place.
    private var contents: [String: [FileItem]] = [:]
    private var expanded: Set<String> = []
    private var hits: [RecursiveSearch.Hit] = []

    private var history: [Visit] = []
    private var position = 0
    private var generation = 0
    /// Change à chaque nouvelle liste de lignes.
    private var rowsVersion = 0
    /// Écart déjà calculé à côté, à utiliser par le prochain `apply`.
    private var prepared: Difference?
    /// Dernière génération dont la lecture est terminée, réussie ou non.
    private var loadedGeneration = 0
    private var pendingSelection: Set<String> = []
    private var watcher: DirectoryWatcher?
    /// Descripteur du dossier : permet de le suivre si on le renomme ailleurs.
    private var handle: Int32 = -1
    private var searchFlag: CancelFlag?
    private var resortTask: Task<Void, Never>?
    private var gitTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(path: String) {
        self.path = path
        settings = ViewSettingsStore.shared.settings(for: path)
        settings.sort.foldersFirst = Self.foldersFirst(settings)
        FolderSizeStore.shared.observe(self) { [weak self] in self?.folderSizeDidChange($0) }
        observers.append(NotificationCenter.default.addObserver(
            forName: .preferencesChanged, object: nil, queue: .main
        ) { [weak self] note in
            let key = note.object as? String
            MainActor.assumeIsolated { self?.preferencesDidChange(key) }
        })
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        FolderSizeStore.shared.cancel(for: self)
        searchFlag?.raise()
        if handle >= 0 { close(handle) }
    }

    // MARK: - Naviguer

    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position + 1 < history.count }
    var backPaths: [String] { history[..<position].reversed().map(\.path) }
    var forwardPaths: [String] { position + 1 < history.count ? history[(position + 1)...].map(\.path) : [] }

    /// Ouvre un dossier. - Parameter select: éléments à sélectionner une fois le contenu affiché.
    func open(_ newPath: String, select: [String] = []) {
        if newPath == path, !history.isEmpty {
            if select.isEmpty { refresh() } else { reveal(select) }
            return
        }
        rememberVisit()
        let isDeeper = PathTools.isSameOrInside(newPath, path)
        if !history.isEmpty { history.removeSubrange((position + 1)...) }
        history.append(Visit(path: newPath, selection: Set(select)))
        position = history.count - 1
        load(transition: history.count == 1 ? .none : (isDeeper ? .forward : .backward))
    }

    func go(by offset: Int) {
        let target = position + offset
        guard history.indices.contains(target), offset != 0 else { return }
        rememberVisit()
        position = target
        load(transition: offset < 0 ? .backward : .forward)
    }

    func openParent() {
        guard path != "/" else { return }
        // Le dossier qu'on quitte reste sélectionné : on garde ses repères.
        open(PathTools.parent(of: path), select: [path])
    }

    private func rememberVisit() {
        guard history.indices.contains(position) else { return }
        history[position].selection = selection
        history[position].scroll = scroll
    }

    private func load(transition: Transition) {
        let visit = history[position]
        generation += 1
        let token = generation
        path = visit.path
        settings = ViewSettingsStore.shared.settings(for: path)
        settings.sort.foldersFirst = Self.foldersFirst(settings)
        expanded = []
        hits = []
        stopSearch()
        query = ""
        scope = .here
        highlights = [:]
        git = GitStore.shared.status(for: path)
        watcher?.stop()
        watcher = nil
        FolderSizeStore.shared.request([], for: self)
        delegate?.paneModelDidChangeLocation(self)

        // L'ancien contenu reste à l'écran jusqu'à ce que le nouveau soit prêt. S'il tarde
        // (disque réseau, demande d'autorisation), on vide et on montre l'attente.
        Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard token == generation, loadedGeneration != token else { return }
            state = .loading
            replaceRows(with: RowBuilder.Output(), transition: .none)
        }

        let target = path
        let request = builder(contents: [:])
        Task {
            let result = await Disk.run { () -> Result<([FileItem], RowBuilder.Output), ReadError> in
                do throws(ReadError) {
                    let items = try DirectoryReader.contents(of: target)
                    var request = request
                    request.contents = [target: items]
                    return .success((items, request.build()))
                } catch {
                    return .failure(error)
                }
            }
            guard token == generation else { return }
            loadedGeneration = token
            switch result {
            case .success(let (items, output)):
                contents = [target: items]
                state = .ready
                pendingSelection = []
                restoredScroll = visit.scroll
                isUpdatingRows = true
                selection = visit.selection.filter { output.indexes[$0] != nil }
                isUpdatingRows = false
                replaceRows(with: output, transition: transition)
                watch()
                refreshDecorations()
                Visits.shared.record(target)
            case .failure(let error):
                contents = [:]
                state = .failed(error)
                selection = []
                replaceRows(with: RowBuilder.Output(), transition: transition)
                Visits.shared.forget(target)
            }
            delegate?.paneModelDidChangeStatus(self)
        }
    }

    // MARK: - Rafraîchir

    /// Relit les dossiers affichés et n'anime que ce qui a changé.
    func refresh(_ directories: Set<String>? = nil) {
        guard case .ready = state else {
            if !history.isEmpty { load(transition: .none) }
            return
        }
        let targets = (directories ?? Set(contents.keys)).filter { contents[$0] != nil }
        guard !targets.isEmpty else { return }
        let token = generation
        Task {
            let fresh = await Disk.run {
                targets.map { path in (path, try? DirectoryReader.contents(of: path)) }
            }
            guard token == generation else { return }
            for (directory, items) in fresh {
                if let items {
                    contents[directory] = items
                } else if directory != path {
                    contents[directory] = nil
                    expanded.remove(directory)
                } else if !PathTools.isDirectory(path) {
                    followOrLeave()
                    return
                }
            }
            if scope == .here { rebuild() }
            refreshGit()
        }
    }

    /// Sélectionne ces éléments dès qu'ils apparaissent, puis les amène à l'écran.
    func reveal(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        pendingSelection = Set(paths)
        if !query.isEmpty { setQuery("", scope: .here) }
        refresh()
    }

    private func watch() {
        watcher?.stop()
        if handle >= 0 { close(handle) }
        handle = Foundation.open(path, O_EVTONLY | O_CLOEXEC)
        let paths = [path] + expanded
        watcher = DirectoryWatcher(paths: paths) { [weak self] event in
            Task { @MainActor in
                switch event {
                case .changed(let directories):
                    directories.forEach(FolderSizeStore.shared.invalidate)
                    self?.refresh(directories)
                case .rootMoved: self?.followOrLeave()
                }
            }
        }
    }

    /// Le dossier affiché a été renommé, déplacé ou supprimé ailleurs.
    private func followOrLeave() {
        guard !PathTools.isDirectory(path) else { return refresh() }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let isMoved = handle >= 0 && fcntl(handle, F_GETPATH, &buffer) == 0
        let moved = isMoved ? buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : ""
        let isUsable = !moved.isEmpty && moved != path && PathTools.isDirectory(moved) && !moved.contains("/.Trash")
        history[position].path = isUsable ? moved : PathTools.nearestExisting(path)
        load(transition: .none)
    }

    // MARK: - Déplier sur place

    func isExpanded(_ path: String) -> Bool { expanded.contains(path) }

    func expand(_ directory: String) {
        guard query.isEmpty, expanded.insert(directory).inserted else { return }
        let token = generation
        Task {
            let items = await Disk.run { try? DirectoryReader.contents(of: directory) }
            guard token == generation, expanded.contains(directory) else { return }
            guard let items else {
                expanded.remove(directory)
                NSSound.beep()
                return
            }
            contents[directory] = items
            rebuild()
            watch()
        }
    }

    func collapse(_ directory: String) {
        guard expanded.contains(directory) else { return }
        for path in expanded where PathTools.isSameOrInside(path, directory) {
            expanded.remove(path)
            contents[path] = nil
        }
        // Une sélection cachée serait dangereuse : une commande agirait sur l'invisible.
        let hidden = selection.filter { $0 != directory && PathTools.isSameOrInside($0, directory) }
        if !hidden.isEmpty { selection = selection.subtracting(hidden).union([directory]) }
        rebuild()
        watch()
    }

    // MARK: - Présentation

    func setMode(_ mode: ViewMode) {
        guard settings.mode != mode else { return }
        settings.mode = mode
        // Déplier sur place n'a de sens qu'en liste.
        if mode != .list, !expanded.isEmpty {
            contents = contents.filter { $0.key == path }
            expanded = []
            rebuild(isWholesale: true)
            watch()
        }
        saveSettings()
        refreshDecorations()
    }

    func setIconSize(_ size: Double) {
        settings.iconSize = min(256, max(48, size))
        ViewSettingsStore.shared.save(settings, for: path)
    }

    func setSort(_ key: SortKey) {
        if settings.sort.key == key {
            settings.sort.ascending.toggle()
        } else {
            settings.sort.key = key
            settings.sort.ascending = key.naturallyAscending
        }
        saveSettings()
        rebuild()
    }

    func setSort(_ order: SortOrder) {
        guard settings.sort != order else { return }
        settings.sort = order
        saveSettings()
        rebuild()
    }

    func useSettingsAsDefault() { ViewSettingsStore.shared.useAsDefault(settings, from: path) }

    private func saveSettings() {
        ViewSettingsStore.shared.save(settings, for: path)
        delegate?.paneModelDidChangeLocation(self)
    }

    /// Le réglage global l'emporte, sauf si le dossier a explicitement choisi de tout mélanger.
    private static func foldersFirst(_ settings: ViewSettings) -> Bool {
        Preferences.shared.foldersFirst && settings.sort.foldersFirst
    }

    private func preferencesDidChange(_ key: String?) {
        switch key {
        case "showsHidden", "foldersFirst":
            settings.sort.foldersFirst = Self.foldersFirst(ViewSettingsStore.shared.settings(for: path))
            if scope == .here { rebuild() } else { setQuery(query, scope: scope) }
        case "showsFolderSizes": refreshDecorations()
        case "showsGit":
            git = nil
            refreshGit()
            delegate?.paneModel(self, didUpdate: .decorations)
            delegate?.paneModelDidChangeLocation(self)
        default: break
        }
    }

    // MARK: - Filtrer et chercher

    func setQuery(_ text: String, scope newScope: Scope) {
        let wasRecursive = scope != .here && !query.isEmpty
        query = text
        scope = newScope
        stopSearch()
        delegate?.paneModelDidChangeStatus(self)
        guard newScope != .here, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            hits = []
            rebuild(preselectsBest: !text.isEmpty, isWholesale: wasRecursive)
            return
        }
        startSearch()
    }

    private func stopSearch() {
        searchFlag?.raise()
        searchFlag = nil
        isSearching = false
    }

    private func startSearch() {
        let flag = CancelFlag()
        searchFlag = flag
        isSearching = true
        hits = []
        let root = path, text = query.trimmingCharacters(in: .whitespaces), scope = scope, hidden = Preferences.shared.showsHidden
        let (stream, continuation) = AsyncStream.makeStream(of: [RecursiveSearch.Hit].self)
        Task {
            // Laisse finir de taper avant de parcourir le disque.
            try? await Task.sleep(for: .milliseconds(scope == .below ? 60 : 250))
            guard !flag.isRaised else { return continuation.finish() }
            let deliver: @Sendable ([RecursiveSearch.Hit]) -> Void = { continuation.yield($0) }
            if scope == .below {
                await Disk.run { RecursiveSearch.names(in: root, query: text, includeHidden: hidden, isCancelled: { flag.isRaised }, onBatch: deliver) }
            } else {
                // Les documents par l'index, les fichiers texte en les lisant : aucun n'attend l'autre.
                async let documents: Void = Disk.run {
                    let found = SpotlightSearch.contents(in: root, text: text, isCancelled: { flag.isRaised }).compactMap { DirectoryReader.item(at: $0) }
                    deliver(found.filter { hidden || !$0.isHidden }.map { RecursiveSearch.Hit(item: $0) })
                }
                async let texts: Void = Disk.run {
                    RecursiveSearch.contents(in: root, text: text, includeHidden: hidden, isCancelled: { flag.isRaised }, onBatch: deliver)
                }
                _ = await (documents, texts)
            }
            continuation.finish()
        }
        Task {
            var seen: Set<String> = []
            var lastShown = ContinuousClock.now
            for await batch in stream {
                guard !flag.isRaised else { return }
                hits += batch.filter { seen.insert($0.item.path).inserted }
                // Les résultats arrivent par centaines : on rafraîchit dix fois par seconde, pas plus.
                if ContinuousClock.now - lastShown > .milliseconds(100) {
                    lastShown = .now
                    showHits()
                }
            }
            guard !flag.isRaised else { return }
            isSearching = false
            showHits()
        }
    }

    private func showHits() {
        let sorted = hits.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.item.path.utf8.count != $1.item.path.utf8.count
                ? $0.item.path.utf8.count < $1.item.path.utf8.count : $0.item.path < $1.item.path
        }
        var output = RowBuilder.Output()
        output.rows = sorted.map { Row(item: $0.item, depth: 0, isExpanded: false) }
        output.highlights = Dictionary(sorted.map { ($0.item.path, $0.highlights) }, uniquingKeysWith: { a, _ in a })
        output.index()
        if selection.isEmpty || selection.isDisjoint(with: output.indexes.keys), let first = output.rows.first {
            isUpdatingRows = true
            selection = [first.item.path]
            isUpdatingRows = false
        }
        apply(output)
        delegate?.paneModelDidChangeStatus(self)
    }

    // MARK: - Construire les lignes

    private func builder(contents: [String: [FileItem]]) -> RowBuilder {
        RowBuilder(
            root: path, contents: contents, expanded: expanded, order: settings.sort,
            showsHidden: Preferences.shared.showsHidden, query: query,
            sizes: settings.sort.key == .size ? FolderSizeStore.shared.bytes(for: contents.values.flatMap { $0 }) : [:]
        )
    }

    /// Recalcule les lignes. Sur place tant que c'est imperceptible, à côté pour les très gros dossiers.
    private func rebuild(preselectsBest: Bool = false, isWholesale: Bool = false) {
        guard case .ready = state else { return }
        let request = builder(contents: contents)
        let finish = { [self] (output: RowBuilder.Output) in
            isUpdatingRows = true
            if preselectsBest, let best = output.best {
                selection = [best]
            } else {
                let kept = selection.filter { output.indexes[$0] != nil }
                let arrived = pendingSelection.filter { output.indexes[$0] != nil }
                if !arrived.isEmpty {
                    pendingSelection.subtract(arrived)
                    selection = arrived
                } else if kept != selection {
                    selection = kept
                }
            }
            isUpdatingRows = false
            if isWholesale { replaceRows(with: output, transition: .none) } else { apply(output) }
            refreshDecorations()
            delegate?.paneModelDidChangeStatus(self)
        }
        if (contents[path]?.count ?? 0) < 4000 {
            finish(request.build())
            return
        }
        let token = generation, text = query, version = rowsVersion, old = rows, oldIndexes = indexes
        Task {
            let (output, difference) = await Disk.run { () -> (RowBuilder.Output, Difference) in
                let output = request.build()
                return (output, Difference(from: old, oldIndexes, to: output))
            }
            guard token == generation, text == query else { return }
            // Comparé à des lignes qui ne sont plus celles affichées : à refaire.
            prepared = version == rowsVersion ? difference : nil
            finish(output)
            prepared = nil
        }
    }

    private func replaceRows(with output: RowBuilder.Output, transition: Transition) {
        rowsVersion += 1
        rows = output.rows
        indexes = output.indexes
        highlights = output.highlights
        delegate?.paneModel(self, didUpdate: .replaced(transition))
    }

    /// Compare avec ce qui est affiché pour n'animer que les différences.
    private func apply(_ output: RowBuilder.Output) {
        let difference = prepared ?? Difference(from: rows, indexes, to: output)
        let highlightsChanged = highlights != output.highlights
        rowsVersion += 1
        rows = output.rows
        indexes = output.indexes
        highlights = output.highlights

        if difference.isReordered || difference.removed.count + difference.inserted.count > 400 {
            restoredScroll = scroll
            delegate?.paneModel(self, didUpdate: .replaced(.none))
        } else if !difference.isEmpty {
            delegate?.paneModel(self, didUpdate: .changed(removed: difference.removed, inserted: difference.inserted, refreshed: difference.refreshed))
            if highlightsChanged { delegate?.paneModel(self, didUpdate: .highlights) }
        } else if highlightsChanged {
            delegate?.paneModel(self, didUpdate: .highlights)
        }
    }

    /// Écart entre les lignes affichées et les nouvelles.
    private nonisolated struct Difference: Sendable {
        var removed = IndexSet(), inserted = IndexSet(), refreshed = IndexSet()
        var isReordered = false
        var isEmpty: Bool { removed.isEmpty && inserted.isEmpty && refreshed.isEmpty }

        init(from old: [Row], _ oldIndexes: [String: Int], to output: RowBuilder.Output) {
            for (index, row) in old.enumerated() where output.indexes[row.item.path] == nil { removed.insert(index) }
            var last = -1
            for (index, row) in output.rows.enumerated() {
                guard let previous = oldIndexes[row.item.path] else {
                    inserted.insert(index)
                    continue
                }
                if previous < last {
                    isReordered = true
                    return
                }
                last = previous
                if old[previous] != row { refreshed.insert(index) }
            }
        }
    }

    // MARK: - Tailles et Git

    /// Demande les tailles manquantes et l'état Git du dossier affiché.
    private func refreshDecorations() {
        let wantsSizes = Preferences.shared.showsFolderSizes && (settings.mode == .list || settings.sort.key == .size)
        FolderSizeStore.shared.request(wantsSizes ? rows.prefix(600).map(\.item) : [], for: self)
        refreshGit()
    }

    private func refreshGit() {
        gitTask?.cancel()
        let token = generation
        gitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, token == generation else { return }
            GitStore.shared.refresh(path) { [weak self] status in
                guard let self, token == self.generation, self.git != status else { return }
                self.git = status
                self.delegate?.paneModel(self, didUpdate: .decorations)
                self.delegate?.paneModelDidChangeLocation(self)
            }
        }
    }

    private func folderSizeDidChange(_ changed: String) {
        guard indexes[changed] != nil else { return }
        delegate?.paneModel(self, didUpdate: .decorations)
        guard settings.sort.key == .size, resortTask == nil else { return }
        // Regroupe les arrivées : une liste qui se réordonne sans arrêt est illisible.
        resortTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            resortTask = nil
            if scope == .here { rebuild() }
        }
    }

    // MARK: - Raccourcis de lecture

    var selectedItems: [FileItem] {
        selection.compactMap { indexes[$0] }.sorted().map { rows[$0].item }
    }

    func item(_ path: String) -> FileItem? { indexes[path].map { rows[$0].item } }

    /// Nombre d'éléments visibles du dossier, hors dossiers dépliés.
    var itemCount: Int { rows.count { $0.depth == 0 } }

    /// Tous les noms présents, y compris masqués : pour vérifier les collisions.
    var allNames: [String] { contents[path]?.map(\.name) ?? [] }
}

/// Transforme des contenus de dossiers en lignes à afficher. Pur, utilisable depuis n'importe quel fil.
nonisolated struct RowBuilder: Sendable {
    struct Output: Sendable {
        var rows: [PaneModel.Row] = []
        var indexes: [String: Int] = [:]
        var highlights: [String: [NSRange]] = [:]
        var best: String?

        mutating func index() {
            indexes = Dictionary(minimumCapacity: rows.count)
            for (index, row) in rows.enumerated() { indexes[row.item.path] = index }
        }
    }

    let root: String
    var contents: [String: [FileItem]]
    let expanded: Set<String>
    let order: SortOrder
    let showsHidden: Bool
    let query: String
    let sizes: [String: Int64]

    func build() -> Output {
        var output = Output()
        if query.isEmpty {
            append(root, depth: 0, to: &output.rows)
        } else {
            let result = NameFilter.apply(query, to: sorted(root))
            output.rows = result.items.map { PaneModel.Row(item: $0, depth: 0, isExpanded: false) }
            output.highlights = result.highlights
            output.best = result.best
        }
        output.index()
        return output
    }

    private func append(_ directory: String, depth: Int, to rows: inout [PaneModel.Row]) {
        for item in sorted(directory) {
            let isOpen = expanded.contains(item.path) && contents[item.path] != nil
            rows.append(PaneModel.Row(item: item, depth: depth, isExpanded: isOpen))
            if isOpen { append(item.path, depth: depth + 1, to: &rows) }
        }
    }

    private func sorted(_ directory: String) -> [FileItem] {
        let items = contents[directory] ?? []
        return Sorter.sort(showsHidden ? items : items.filter { !$0.isHidden }, by: order, folderSizes: sizes)
    }
}
