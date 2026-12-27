import AppKit
import FoldCore
import SwiftUI

/// La carte du disque : chaque élément occupe une surface proportionnelle à sa taille.
/// Après une analyse complète, les dossiers contiennent leurs propres éléments.
/// Un clic entre dans un dossier, Supprimer remonte, Retour ouvre l'élément dans Fold.
@MainActor
final class DiskMapController: NSWindowController, NSWindowDelegate {
    static let shared = DiskMapController()

    /// Le dossier affiché, et ceux qu'on a quittés pour y arriver.
    private(set) var root = PathTools.home
    private var trail: [String] = []
    /// Éléments lus directement dans le dossier, hors analyse complète.
    private var items: [FileItem] = []
    private var itemPaths: Set<String> = []
    /// Le dossier affiché dans l'analyse complète, quand elle le couvre.
    private var analysed: (node: ScanNode, path: String)?
    /// Date de l'analyse affichée : quand une nouvelle arrive, la carte se recharge.
    private var shownScanDate: Date?
    private var hoveredEntry: MapEntry?
    /// Chaque chargement a son numéro : une lecture lente ne remplace pas une plus récente.
    private var loadID = 0
    private var legendID = 0

    private let backButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let volumeLabel = NSTextField(labelWithString: "")
    private let capacity = CapacityBar()
    private let statusLabel = NSTextField(labelWithString: "")
    private let legendLabel = NSTextField(labelWithString: "")
    private let scanButton = NSButton()
    private let accessButton = NSButton()
    private let map = TreemapView()
    /// Les éléments trop petits pour leur nom sur la carte, listés sous elle.
    private var smallEntries: [MapEntry] = []
    private let smallHost: NSHostingView<SmallEntriesView> = {
        let host = NSHostingView(rootView: SmallEntriesView(entries: []) { _ in })
        // La taille de la liste ne doit pas imposer celle de la fenêtre : elle se plie à la largeur disponible.
        host.sizingOptions = []
        return host
    }()
    private var smallHeight: NSLayoutConstraint?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Carte du disque"
        // Assez large pour que l'en-tête garde ses boutons.
        window.minSize = NSSize(width: 700, height: 560)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildInterface(in: window)
        FolderSizeStore.shared.observe(self) { [weak self] path in self?.sizeDidChange(path) }
        DiskScanStore.shared.observe(self) { [weak self] in self?.scanDidChange() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Fermée, la carte n'a plus besoin des tailles qu'elle attendait : on arrête de les calculer.
    func windowWillClose(_ notification: Notification) {
        FolderSizeStore.shared.request([], for: self)
    }

    // MARK: - Ouverture et navigation

    /// Ouvre la carte à partir de `path`.
    func show(root path: String) {
        trail = []
        setRoot(path)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(map)
        NSApp.activate()
    }

    func go(to path: String) {
        guard path != root else { return }
        trail.append(root)
        setRoot(path)
    }

    @objc func back(_ sender: Any?) {
        guard let previous = trail.popLast() else { return }
        setRoot(previous)
    }

    @objc private func goToStartupDisk(_ sender: Any?) { go(to: "/") }

    @objc private func openRoot(_ sender: Any?) { openInFold(root) }

    @objc private func toggleScan(_ sender: Any?) {
        let store = DiskScanStore.shared
        if store.isRunning { store.cancel() } else { store.start() }
    }

    @objc private func openAccessSettings(_ sender: Any?) { DiskAccess.openSettings() }

    private func openInFold(_ path: String) {
        (NSApp.delegate as? AppDelegate)?.openInFold(path)
    }

    private func setRoot(_ path: String) {
        root = path
        reload()
    }

    // MARK: - Chargement

    private func reload() {
        loadID &+= 1
        let id = loadID
        let path = root
        items = []
        itemPaths = []
        analysed = nil
        hoveredEntry = nil
        map.entries = []
        map.emptyMessage = "Lecture du dossier…"
        backButton.isEnabled = !trail.isEmpty
        // Les mesures du dossier quitté s'arrêtent ; celles de la nouvelle vue commenceront après la lecture.
        FolderSizeStore.shared.request([], for: self)
        refreshHeader()
        statusLabel.stringValue = ""
        legendLabel.stringValue = ""
        _ = invalidateLegend()

        // Le dossier est couvert par l'analyse complète : on le montre tel qu'elle l'a lu, sans relire le disque.
        if let scan = DiskScanStore.shared.scan, let node = scan.node(at: path) {
            shownScanDate = scan.date
            analysed = (node, path)
            refreshMap()
            return
        }

        Task {
            let listed = await Disk.run { try? DirectoryReader.contents(of: path) }
            guard id == loadID else { return }
            guard let listed else {
                map.emptyMessage = "Ce dossier ne peut pas être lu."
                return
            }
            items = listed.filter { Preferences.shared.showsHidden || !$0.isHidden }
            itemPaths = Set(items.map(\.path))
            map.emptyMessage = items.isEmpty ? "Dossier vide" : nil
            FolderSizeStore.shared.request(items, for: self)
            refreshMap()
        }
    }

    /// Une taille de dossier vient d'être mesurée ou mise à jour : on redessine si elle nous concerne.
    private func sizeDidChange(_ path: String) {
        guard itemPaths.contains(path) else { return }
        refreshMap()
    }

    /// L'analyse avance, ou se termine : on met à jour le bouton, le statut, et la carte si elle a changé.
    private func scanDidChange() {
        updateScanControls()
        guard window?.isVisible == true else { return }
        if let scan = DiskScanStore.shared.scan, scan.date != shownScanDate {
            reload()
        } else {
            refreshStatus()
        }
    }

    // MARK: - Mise en forme

    private func refreshMap() {
        if let analysed {
            map.entries = Self.entries(for: analysed.node, at: analysed.path)
            map.emptyMessage = analysed.node.children.isEmpty && analysed.node.looseCount == 0 ? emptyText(for: analysed.node) : nil
            refreshScanLegend(analysed.node)
        } else {
            map.entries = makeEntries()
            refreshLegend()
        }
        refreshStatus()
    }

    /// Une case par élément du dossier : rien n'est réuni ni caché. Ceux qui pèsent zéro
    /// (dossiers et fichiers vides, liens) n'ont pas de surface : la carte les liste sous elle.
    private func makeEntries() -> [MapEntry] {
        let store = FolderSizeStore.shared
        // Tant qu'un dossier n'est pas mesuré, il reçoit une part modeste, plus pâle, en attendant.
        let known = items.compactMap { $0.isDirectory && !$0.isSymlink ? store.measure($0.path)?.bytes : nil }
        let average = known.isEmpty ? 0 : Double(known.reduce(0, +)) / Double(known.count)
        let estimate = max(1, average / 2)

        let entries: [MapEntry] = items.map { item in
            let category = MapCategory(item)
            if item.isSymlink {
                return MapEntry(
                    path: item.path, id: item.path, title: item.displayName, detail: "Lien", weight: 0,
                    category: category, isFolder: item.kind == .folder, isEstimate: false, children: nil
                )
            }
            if item.isDirectory {
                if let measure = store.measure(item.path) {
                    let growing = store.isGrowing(item.path) ? "…" : ""
                    return MapEntry(
                        path: item.path, id: item.path, title: item.displayName,
                        detail: Formatting.roughSize(measure.bytes) + growing, weight: Double(measure.bytes),
                        category: category, isFolder: item.kind == .folder, isEstimate: false, children: nil
                    )
                }
                return MapEntry(
                    path: item.path, id: item.path, title: item.displayName,
                    detail: DiskAccess.canMeasure(item) ? "Calcul…" : "Non mesuré", weight: estimate,
                    category: category, isFolder: item.kind == .folder, isEstimate: true, children: nil
                )
            }
            return MapEntry(
                path: item.path, id: item.path, title: item.displayName, detail: Formatting.roughSize(item.size),
                weight: Double(max(0, item.size)), category: category, isFolder: false, isEstimate: false, children: nil
            )
        }
        return entries.sorted { $0.weight > $1.weight }
    }

    // MARK: - Analyse complète

    /// Les cases des enfants d'un dossier analysé, avec un bloc pour les petits fichiers qu'il contient.
    static func entries(for node: ScanNode, at path: String) -> [MapEntry] {
        // Un dossier pas encore lisible reçoit une part modeste, comme dans la lecture directe.
        let known = node.children.filter { $0.kind == .folder }.map { Double($0.bytes) }
        let average = known.isEmpty ? 0 : known.reduce(0, +) / Double(known.count)
        let estimate = max(1, average / 2)

        var result = node.children.map { entry(for: $0, in: path, estimate: estimate) }
        if node.looseCount > 0 {
            result.append(MapEntry(
                path: nil, id: path + "#petits", title: "Petits fichiers",
                detail: Formatting.count(node.looseCount, "fichier", "fichiers") + " · " + Formatting.roughSize(node.looseBytes),
                weight: Double(node.looseBytes), category: .other, isFolder: false, isEstimate: false, children: nil
            ))
        }
        return result.sorted { $0.weight > $1.weight }
    }

    private static func entry(for child: ScanNode, in parent: String, estimate: Double) -> MapEntry {
        let path = PathTools.join(parent, child.name)
        let title = PathTools.displayName(child.name)
        switch child.kind {
        case .file:
            let category = MapCategory(TypeCatalog.fileInfo(extension: PathTools.fileExtension(of: child.name).lowercased()).category)
            return MapEntry(
                path: path, id: path, title: title, detail: Formatting.roughSize(child.bytes), weight: Double(child.bytes),
                category: category, isFolder: false, isEstimate: false, children: nil
            )
        case .folder:
            let node = child
            return MapEntry(
                path: path, id: path, title: title,
                detail: Formatting.roughSize(child.bytes) + (child.isPartial ? " · partiel" : ""),
                weight: Double(child.bytes), category: .folder, isFolder: true, isEstimate: false,
                children: { DiskMapController.entries(for: node, at: path) }
            )
        case .skipped, .unreadable:
            return MapEntry(
                path: path, id: path, title: title, detail: child.kind == .skipped ? "Protégé" : "Illisible",
                weight: estimate, category: .folder, isFolder: true, isEstimate: true, children: nil
            )
        }
    }

    /// Les octets par famille de fichiers, dans tout le sous-arbre. Calculé hors du fil principal.
    nonisolated static func categoryTotals(_ node: ScanNode) -> [MapCategory: Double] {
        var totals: [MapCategory: Double] = [:]
        func visit(_ node: ScanNode) {
            totals[.other, default: 0] += Double(node.looseBytes)
            for child in node.children {
                switch child.kind {
                case .file:
                    let category = MapCategory(TypeCatalog.fileInfo(extension: PathTools.fileExtension(of: child.name).lowercased()).category)
                    totals[category, default: 0] += Double(child.bytes)
                case .folder: visit(child)
                case .skipped, .unreadable: break
                }
            }
        }
        visit(node)
        return totals
    }

    private func emptyText(for node: ScanNode) -> String {
        switch node.kind {
        case .skipped: "Dossier protégé par macOS : il n’a pas été analysé."
        case .unreadable: "Ce dossier n’a pas pu être lu."
        default: "Dossier vide"
        }
    }

    private func refreshScanLegend(_ node: ScanNode) {
        let id = invalidateLegend()
        Task {
            let totals = await Disk.run { Self.categoryTotals(node) }
            guard id == legendID else { return }
            setLegend(totals)
        }
    }

    /// Une demande de légende plus récente rend les anciennes sans effet.
    private func invalidateLegend() -> Int {
        legendID &+= 1
        return legendID
    }

    /// La carte signale les éléments qu'elle ne peut pas nommer ; on les liste sous elle.
    private func updateSmallEntries(_ entries: [MapEntry]) {
        // Les tailles bougent pendant le calcul : on compare aussi le texte affiché, pas seulement les noms.
        guard entries.map({ "\($0.id)|\($0.detail)" }) != smallEntries.map({ "\($0.id)|\($0.detail)" }) else { return }
        smallEntries = entries
        let chips = entries.map {
            SmallEntry(id: $0.id, title: $0.title, detail: $0.detail, color: $0.category.color, path: $0.path, isFolder: $0.isFolder)
        }
        smallHost.rootView = SmallEntriesView(entries: chips) { [weak self] entry in self?.activate(entry) }
        smallHost.isHidden = chips.isEmpty
        smallHeight?.constant = chips.isEmpty ? 0 : 130
    }

    private func activate(_ entry: SmallEntry) {
        guard let path = entry.path else { return }
        if entry.isFolder { go(to: path) } else { openInFold(path) }
    }

    private func refreshHeader() {
        let usage = VolumeUsage.of(root)
        titleLabel.stringValue = root == "/" ? (usage?.name ?? "Disque de démarrage") : LocalizedName.of(root)
        pathLabel.stringValue = PathTools.abbreviated(root)
        if let usage {
            volumeLabel.stringValue = "\(usage.name) · \(Formatting.roughSize(usage.used)) utilisés sur "
                + "\(Formatting.roughSize(usage.total)) · \(Formatting.roughSize(usage.available)) disponibles"
            capacity.fraction = usage.fraction
        } else {
            volumeLabel.stringValue = ""
            capacity.fraction = 0
        }
    }

    private func refreshLegend() {
        _ = invalidateLegend()
        var totals: [MapCategory: Double] = [:]
        for entry in map.entries where !entry.isEstimate { totals[entry.category, default: 0] += entry.weight }
        setLegend(totals)
    }

    private func setLegend(_ totals: [MapCategory: Double]) {
        let text = NSMutableAttributedString()
        let ordered = MapCategory.allCases.filter { totals[$0, default: 0] > 0 }.sorted { totals[$0]! > totals[$1]! }
        for category in ordered {
            if text.length > 0 { text.append(NSAttributedString(string: "     ")) }
            text.append(NSAttributedString(string: "● ", attributes: [
                .foregroundColor: category.color, .font: NSFont.systemFont(ofSize: 11),
            ]))
            let label = "\(category.title) \(Formatting.roughSize(Int64(totals[category]!)))"
            text.append(NSAttributedString(string: label, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11),
            ]))
        }
        legendLabel.attributedStringValue = text
    }

    /// Ce qu'on lit en bas : l'élément survolé, la progression de l'analyse, ou le total du dossier.
    private func refreshStatus() {
        let entries = map.entries
        let measuredTotal = entries.reduce(0) { $0 + ($1.isEstimate ? 0 : $1.weight) }

        if let hovered = hoveredEntry {
            if hovered.isEstimate {
                statusLabel.stringValue = "\(hovered.title) · \(hovered.detail)"
            } else {
                let share = measuredTotal > 0 ? Int((hovered.weight / measuredTotal * 100).rounded()) : 0
                let part = share < 1 ? "moins de 1 %" : "\(share) %"
                statusLabel.stringValue = "\(hovered.title) · \(hovered.detail) · \(part) du dossier"
            }
            return
        }

        let store = DiskScanStore.shared
        if store.isRunning {
            let progress = store.progress
            let count = progress.files + progress.folders
            statusLabel.stringValue = "Analyse en cours · \(Formatting.items(count)) · \(Formatting.roughSize(progress.bytes))"
            return
        }

        if let analysed {
            var text = entries.isEmpty ? "Dossier vide" : "\(Formatting.roughSize(analysed.node.bytes)) · \(Formatting.items(entries.count))"
            if analysed.node.isPartial { text += " · certains dossiers n’ont pas pu être lus" }
            if let scan = store.scan, scan.skippedCount > 0, !DiskAccess.isComplete {
                text += " · " + Formatting.count(scan.skippedCount, "dossier protégé non analysé", "dossiers protégés non analysés")
            }
            statusLabel.stringValue = text
            return
        }

        let pending = items.filter { $0.isDirectory && !$0.isSymlink && DiskAccess.canMeasure($0) && FolderSizeStore.shared.measure($0.path) == nil }.count
        var text = items.isEmpty ? "Dossier vide" : "\(Formatting.roughSize(Int64(measuredTotal))) · \(Formatting.items(items.count))"
        if pending > 0 { text += " · calcul de \(Formatting.count(pending, "dossier", "dossiers"))…" }
        statusLabel.stringValue = text
    }

    /// Le bouton d'analyse suit son état ; le bouton d'accès n'apparaît que si macOS masque des dossiers.
    private func updateScanControls() {
        let store = DiskScanStore.shared
        if store.isRunning {
            scanButton.title = "Arrêter l’analyse"
            scanButton.image = .symbol("stop.circle", label: nil)
        } else if store.scan != nil {
            scanButton.title = "Relancer l’analyse"
            scanButton.image = .symbol("arrow.clockwise", label: nil)
        } else {
            scanButton.title = "Analyser le disque"
            scanButton.image = .symbol("magnifyingglass", label: nil)
        }
        accessButton.isHidden = (store.scan?.skippedCount ?? 0) == 0 || DiskAccess.isComplete
    }

    // MARK: - Fenêtre

    private func buildInterface(in window: NSWindow) {
        let content = NSView()
        window.contentView = content

        backButton.image = .symbol("chevron.left", label: "Dossier précédent")
        backButton.bezelStyle = .glass
        backButton.target = self
        backButton.action = #selector(back(_:))
        backButton.toolTip = "Dossier précédent (touche Supprimer)"
        backButton.isEnabled = false

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingHead
        let titles = NSStackView(views: [titleLabel, pathLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1

        scanButton.target = self
        scanButton.action = #selector(toggleScan(_:))
        scanButton.bezelStyle = .glass
        scanButton.imagePosition = .imageLeading
        scanButton.toolTip = "Parcourt tout le disque de démarrage et montre chaque dossier sur la carte"

        accessButton.title = "Accorder l’accès au disque…"
        accessButton.image = .symbol("lock.open", label: nil)
        accessButton.target = self
        accessButton.action = #selector(openAccessSettings(_:))
        accessButton.bezelStyle = .glass
        accessButton.imagePosition = .imageLeading
        accessButton.toolTip = "Certains dossiers protégés par macOS n’ont pas été analysés"

        let startup = NSButton(title: "Disque de démarrage", target: self, action: #selector(goToStartupDisk(_:)))
        startup.image = .symbol("internaldrive", label: nil)
        startup.imagePosition = .imageLeading
        startup.bezelStyle = .glass
        let openButton = NSButton(title: "Ouvrir dans Fold", target: self, action: #selector(openRoot(_:)))
        openButton.image = .symbol("arrow.up.forward.app", label: nil)
        openButton.imagePosition = .imageLeading
        openButton.bezelStyle = .glass

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let header = NSStackView(views: [backButton, titles, spacer, scanButton, startup, openButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10

        volumeLabel.font = .systemFont(ofSize: 12)
        volumeLabel.textColor = .secondaryLabelColor
        volumeLabel.lineBreakMode = .byTruncatingTail
        // Les libellés longs se tronquent au lieu d'élargir la fenêtre au-delà de la taille choisie.
        for label in [titleLabel, pathLabel, volumeLabel, statusLabel, legendLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.maximumNumberOfLines = 1
        }

        let card = NSBox()
        card.boxType = .custom
        card.fillColor = .controlBackgroundColor
        card.borderWidth = 0
        card.cornerRadius = 14
        card.contentViewMargins = .zero
        card.contentView = map
        map.onHover = { [weak self] entry in
            self?.hoveredEntry = entry
            self?.refreshStatus()
        }
        map.onEnter = { [weak self] entry in
            if let path = entry.path { self?.go(to: path) }
        }
        map.onOpen = { [weak self] entry in
            if let path = entry.path { self?.openInFold(path) }
        }
        map.onBack = { [weak self] in self?.back(nil) }
        map.menuProvider = { [weak self] entry in
            guard let path = entry.path else { return nil }
            return self?.contextMenu(for: path)
        }
        // Appelé pendant la mise en page de la carte : on met la liste à jour au tour suivant.
        map.onSmallEntries = { [weak self] entries in
            DispatchQueue.main.async { self?.updateSmallEntries(entries) }
        }
        smallHost.isHidden = true

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        legendLabel.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [statusLabel, legendLabel])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4
        footer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // Le bouton d'accès, rare, passe au bout de la ligne du bas : l'en-tête garde la place de ses boutons.
        let bottom = NSStackView(views: [footer, accessButton])
        bottom.orientation = .horizontal
        bottom.alignment = .bottom
        bottom.spacing = 12

        let views: [NSView] = [header, volumeLabel, capacity, card, smallHost, bottom]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let inset: CGFloat = 18
        let smallHeightConstraint = smallHost.heightAnchor.constraint(equalToConstant: 0)
        smallHeight = smallHeightConstraint
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),

            volumeLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            volumeLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            volumeLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),

            capacity.topAnchor.constraint(equalTo: volumeLabel.bottomAnchor, constant: 6),
            capacity.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            capacity.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            capacity.heightAnchor.constraint(equalToConstant: 8),

            card.topAnchor.constraint(equalTo: capacity.bottomAnchor, constant: 14),
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),

            smallHost.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 10),
            smallHost.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            smallHost.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            smallHeightConstraint,

            bottom.topAnchor.constraint(equalTo: smallHost.bottomAnchor, constant: 10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        updateScanControls()
    }

    // MARK: - Menu contextuel

    private func contextMenu(for path: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(actionItem("Ouvrir dans Fold", #selector(contextOpen(_:)), path))
        menu.addItem(actionItem("Afficher dans le Finder", #selector(contextReveal(_:)), path))
        menu.addItem(.separator())
        menu.addItem(actionItem("Mettre sur l’étagère", #selector(contextShelf(_:)), path))
        menu.addItem(actionItem("Copier le chemin", #selector(contextCopyPath(_:)), path))
        return menu
    }

    private func actionItem(_ title: String, _ action: Selector, _ path: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = path
        return item
    }

    @objc private func contextOpen(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        openInFold(path)
    }

    @objc private func contextReveal(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    @objc private func contextShelf(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        Shelf.shared.add([path])
    }

    @objc private func contextCopyPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}

/// Barre fine : la part utilisée d'un volume. Elle passe à l'orange, puis au rouge, en se remplissant.
private final class CapacityBar: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill(with: NSColor.quaternaryLabelColor)
        guard fraction > 0 else { return }
        var used = bounds
        used.size.width = max(8, bounds.width * CGFloat(fraction))
        let color: NSColor = fraction > 0.92 ? .systemRed : fraction > 0.8 ? .systemOrange : .controlAccentColor
        NSBezierPath(roundedRect: used, xRadius: 4, yRadius: 4).fill(with: color)
    }
}

private extension NSBezierPath {
    func fill(with color: NSColor) {
        color.setFill()
        fill()
    }
}
