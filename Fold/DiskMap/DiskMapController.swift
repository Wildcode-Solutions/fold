import AppKit
import FoldCore

/// La carte du disque : chaque élément occupe une surface proportionnelle à sa taille.
/// Un clic entre dans un dossier, Supprimer remonte, Retour ouvre l'élément dans Fold.
@MainActor
final class DiskMapController: NSWindowController, NSWindowDelegate {
    static let shared = DiskMapController()

    /// Le dossier affiché, et ceux qu'on a quittés pour y arriver.
    private(set) var root = PathTools.home
    private var trail: [String] = []
    private var items: [FileItem] = []
    private var itemPaths: Set<String> = []
    private var hoveredID: String?
    /// Chaque chargement a son numéro : une lecture lente ne remplace pas une plus récente.
    private var loadID = 0

    private let backButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let volumeLabel = NSTextField(labelWithString: "")
    private let capacity = CapacityBar()
    private let statusLabel = NSTextField(labelWithString: "")
    private let legendLabel = NSTextField(labelWithString: "")
    private let map = TreemapView()

    /// Au-delà de ce nombre de cases, les plus petits éléments sont réunis en une seule.
    private static let maximumCases = 250

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Carte du disque"
        window.minSize = NSSize(width: 620, height: 440)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildInterface(in: window)
        FolderSizeStore.shared.observe(self) { [weak self] path in self?.sizeDidChange(path) }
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

    /// Entre dans un dossier de la carte.
    func enter(_ item: FileItem) { go(to: item.path) }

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
        hoveredID = nil
        map.entries = []
        map.emptyMessage = "Lecture du dossier…"
        backButton.isEnabled = !trail.isEmpty
        // Les mesures du dossier quitté s'arrêtent ; celles de la nouvelle vue commenceront après la lecture.
        FolderSizeStore.shared.request([], for: self)
        refreshHeader()
        statusLabel.stringValue = ""
        legendLabel.stringValue = ""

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

    // MARK: - Mise en forme

    private func refreshMap() {
        map.entries = makeEntries()
        refreshLegend()
        refreshStatus()
    }

    private func makeEntries() -> [MapEntry] {
        let store = FolderSizeStore.shared
        // Tant qu'un dossier n'est pas mesuré, il reçoit une part modeste, plus pâle, en attendant.
        let known = items.compactMap { $0.isDirectory && !$0.isSymlink ? store.measure($0.path)?.bytes : nil }
        let average = known.isEmpty ? 0 : Double(known.reduce(0, +)) / Double(known.count)
        let estimate = max(1, average / 2)

        var entries: [MapEntry] = []
        for item in items where !item.isSymlink {
            if item.isDirectory {
                if let measure = store.measure(item.path) {
                    let growing = store.isGrowing(item.path) ? "…" : ""
                    entries.append(MapEntry(
                        content: .item(item), weight: Double(measure.bytes), title: item.displayName,
                        detail: Formatting.roughSize(measure.bytes) + growing, category: MapCategory(item), isEstimate: false
                    ))
                } else {
                    entries.append(MapEntry(
                        content: .item(item), weight: estimate, title: item.displayName,
                        detail: DiskAccess.canMeasure(item) ? "Calcul…" : "Non mesuré",
                        category: MapCategory(item), isEstimate: true
                    ))
                }
            } else if item.size > 0 {
                entries.append(MapEntry(
                    content: .item(item), weight: Double(item.size), title: item.displayName,
                    detail: Formatting.roughSize(item.size), category: MapCategory(item), isEstimate: false
                ))
            }
        }
        entries.sort { $0.weight > $1.weight }
        guard entries.count > Self.maximumCases else { return entries }

        let rest = entries[Self.maximumCases...]
        let restWeight = rest.reduce(0) { $0 + $1.weight }
        let others = MapEntry(
            content: .others(count: rest.count), weight: restWeight, title: "Autres",
            detail: "\(Formatting.count(rest.count, "élément", "éléments")) · \(Formatting.roughSize(Int64(restWeight)))",
            category: .other, isEstimate: false
        )
        return Array(entries.prefix(Self.maximumCases)) + [others]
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
        var totals: [MapCategory: Double] = [:]
        for entry in map.entries where !entry.isEstimate { totals[entry.category, default: 0] += entry.weight }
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

    /// Ce qu'on lit en bas : l'élément survolé, ou le total du dossier.
    private func refreshStatus() {
        let entries = map.entries
        let measuredTotal = entries.reduce(0) { $0 + ($1.isEstimate ? 0 : $1.weight) }

        if let hoveredID, let entry = entries.first(where: { $0.id == hoveredID }) {
            if entry.isEstimate {
                statusLabel.stringValue = "\(entry.title) · \(entry.detail)"
            } else {
                let share = measuredTotal > 0 ? Int((entry.weight / measuredTotal * 100).rounded()) : 0
                let part = share < 1 ? "moins de 1 %" : "\(share) %"
                statusLabel.stringValue = "\(entry.title) · \(entry.detail) · \(part) du dossier"
            }
            return
        }

        let store = FolderSizeStore.shared
        let pending = items.filter { $0.isDirectory && !$0.isSymlink && DiskAccess.canMeasure($0) && store.measure($0.path) == nil }.count
        var text = items.isEmpty ? "Dossier vide" : "\(Formatting.roughSize(Int64(measuredTotal))) · \(Formatting.items(items.count))"
        if pending > 0 { text += " · calcul de \(Formatting.count(pending, "dossier", "dossiers"))…" }
        statusLabel.stringValue = text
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
        let header = NSStackView(views: [backButton, titles, spacer, startup, openButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10

        volumeLabel.font = .systemFont(ofSize: 12)
        volumeLabel.textColor = .secondaryLabelColor
        volumeLabel.lineBreakMode = .byTruncatingTail

        let card = NSBox()
        card.boxType = .custom
        card.fillColor = .controlBackgroundColor
        card.borderWidth = 0
        card.cornerRadius = 14
        card.contentViewMargins = .zero
        card.contentView = map
        map.onHover = { [weak self] entry in
            self?.hoveredID = entry?.id
            self?.refreshStatus()
        }
        map.onEnter = { [weak self] item in self?.enter(item) }
        map.onOpen = { [weak self] item in self?.openInFold(item.path) }
        map.onBack = { [weak self] in self?.back(nil) }
        map.menuProvider = { [weak self] item in self?.contextMenu(for: item) }

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        legendLabel.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [statusLabel, legendLabel])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4

        let views: [NSView] = [header, volumeLabel, capacity, card, footer]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let inset: CGFloat = 18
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

            footer.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    // MARK: - Menu contextuel

    private func contextMenu(for item: FileItem) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(actionItem("Ouvrir dans Fold", #selector(contextOpen(_:)), item.path))
        menu.addItem(actionItem("Afficher dans le Finder", #selector(contextReveal(_:)), item.path))
        menu.addItem(.separator())
        menu.addItem(actionItem("Mettre sur l’étagère", #selector(contextShelf(_:)), item.path))
        menu.addItem(actionItem("Copier le chemin", #selector(contextCopyPath(_:)), item.path))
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
