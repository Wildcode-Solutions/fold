import AppKit
import FoldCore
import Observation

/// L'étagère : on y pose des fichiers le temps de rejoindre leur destination.
/// Elle ne contient que des références ; rien ne bouge tant qu'on ne les dépose pas.
@Observable
final class Shelf {
    static let shared = Shelf()
    private static let storageName = "etagere"

    private(set) var paths: [String]
    var isOpen: Bool
    /// Un glisser est en cours : l'étagère se montre pour qu'on puisse y poser quelque chose.
    private(set) var isDragging = false

    private init() {
        let kept = (Storage.load(Self.storageName) ?? [String]()).filter(PathTools.exists)
        paths = kept
        isOpen = !kept.isEmpty
    }

    var isVisible: Bool { isOpen || isDragging }

    func add(_ new: [String]) {
        let fresh = new.filter { !paths.contains($0) }
        paths += fresh
        isOpen = true
        save()
    }

    func remove(_ gone: Set<String>) {
        paths.removeAll(where: gone.contains)
        if paths.isEmpty { isOpen = false }
        save()
    }

    func clear() { remove(Set(paths)) }

    /// Oublie ce qui a été déplacé ou supprimé entre-temps.
    func prune() {
        let alive = paths.filter(PathTools.exists)
        if alive.count != paths.count { remove(Set(paths).subtracting(alive)) }
    }

    func dragDidBegin() { isDragging = true }
    func dragDidEnd() { isDragging = false }

    private func save() { Storage.save(paths, Self.storageName) }
}

/// Carte flottante de l'étagère, en bas à droite de la fenêtre.
final class ShelfController: NSObject {
    private unowned let host: MainWindowController
    private let card = ShelfCard()
    private var trailing: NSLayoutConstraint?
    private var height: NSLayoutConstraint?
    private var isShown = false

    private static let width: CGFloat = 236

    init(host: MainWindowController) {
        self.host = host
        super.init()
        let container = host.workspace.view
        card.controller = self
        card.translatesAutoresizingMaskIntoConstraints = false
        card.isHidden = true
        container.addSubview(card)
        let trailing = card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: Self.width)
        let height = card.heightAnchor.constraint(equalToConstant: 100)
        NSLayoutConstraint.activate([
            trailing, height,
            card.widthAnchor.constraint(equalToConstant: Self.width),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        self.trailing = trailing
        self.height = height
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = (Shelf.shared.isVisible, Shelf.shared.paths)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.observe()
            }
        }
        update()
    }

    private func update() {
        let shelf = Shelf.shared
        card.show(shelf.paths)
        let isVisible = shelf.isVisible
        let wanted = card.wantedHeight
        if isVisible, !isShown {
            height?.constant = wanted
            card.isHidden = false
            card.superview?.layoutSubtreeIfNeeded()
        }
        guard isVisible != isShown || height?.constant != wanted else { return }
        isShown = isVisible
        NSAnimationContext.fluid(0.28) { _ in
            trailing?.animator().constant = isVisible ? -14 : Self.width + 20
            height?.animator().constant = wanted
            card.superview?.layoutSubtreeIfNeeded()
        } completion: { [weak self] in
            guard let self, !self.isShown else { return }
            self.card.isHidden = true
        }
    }

    // MARK: - Actions

    fileprivate func place(moving: Bool) {
        Shelf.shared.prune()
        let paths = Shelf.shared.paths
        guard !paths.isEmpty else { return }
        let pane = host.workspace.activePane
        let folder = pane.model.path
        OperationCenter.shared.perform(moving ? .move(paths, into: folder) : .copy(paths, into: folder)) { receipt in
            pane.model.reveal(receipt.results)
            guard receipt.failures.isEmpty, !receipt.wasCancelled else { return Shelf.shared.prune() }
            Shelf.shared.clear()
        }
    }

    fileprivate func reveal(_ path: String) {
        host.workspace.activePane.open(path: PathTools.parent(of: path), select: [path])
        host.workspace.activePane.focus()
    }
}

private final class ShelfCard: NSView, NSDraggingSource, NSTableViewDataSource, NSTableViewDelegate {
    weak var controller: ShelfController?
    private let glass = NSGlassEffectView()
    private let body = FlippedView()
    private let title = NSTextField(labelWithString: "Étagère")
    private let hint = NSTextField(wrappingLabelWithString: "Posez ici, reprenez ailleurs.")
    private let close = IconButton(symbol: "xmark", label: "Vider et fermer", target: nil, action: nil)
    private let copy = NSButton(title: "Copier ici", target: nil, action: nil)
    private let move = NSButton(title: "Déplacer ici", target: nil, action: nil)
    private let table = ShelfTable()
    private let scroll = NSScrollView()
    private var paths: [String] = []
    private var isTargeted = false { didSet { if isTargeted != oldValue { refreshTint() } } }

    /// Sans la corbeille : l'étagère ne tient que des références, on ne jette rien depuis elle.
    private static let outside: NSDragOperation = [.copy, .move, .link, .generic]
    private static let inside: NSDragOperation = [.copy, .move, .link]
    private static let rowHeight: CGFloat = 28
    private static let maximumRows = 6

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        glass.cornerRadius = 20
        glass.contentView = body
        addSubview(glass)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        close.image = .symbol("xmark", size: 10, weight: .bold, label: "Vider et fermer")
        close.target = self
        close.action = #selector(closeShelf)
        for (button, action) in [(copy, #selector(copyHere)), (move, #selector(moveHere))] {
            button.target = self
            button.action = action
            button.bezelStyle = .glass
            button.controlSize = .regular
            button.refusesFirstResponder = true
        }
        table.card = self
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.setDraggingSourceOperationMask(Self.outside, forLocal: false)
        table.setDraggingSourceOperationMask(Self.inside, forLocal: true)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        for view in [title, close, hint, scroll, copy, move] as [NSView] { body.addSubview(view) }
        registerForDraggedTypes(DropLogic.types)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {}

    // MARK: Emporter toute la pile par son titre

    private var handle: NSRect { NSRect(x: 0, y: 0, width: bounds.width - 40, height: 36) }

    override func resetCursorRects() { if !paths.isEmpty { addCursorRect(handle, cursor: .openHand) } }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !paths.isEmpty, handle.contains(point) else { return }
        let items = paths.map { path in
            let item = NSDraggingItem(pasteboardWriter: URL(filePath: path) as NSURL)
            item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: path))
            return item
        }
        beginDraggingSession(with: items, event: event, source: self).draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? Self.outside : Self.inside
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { didDeliver(session, operation) }

    /// Livré quelque part : ces éléments n'ont plus à rester sur l'étagère.
    private func didDeliver(_ session: NSDraggingSession, _ operation: NSDragOperation) {
        guard operation != [] else { return }
        let urls = session.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        Shelf.shared.remove(Set(urls.map(\.cleanPath)))
    }

    var wantedHeight: CGFloat {
        paths.isEmpty ? 104 : 38 + CGFloat(min(paths.count, Self.maximumRows)) * Self.rowHeight + 50
    }

    func show(_ paths: [String]) {
        guard paths != self.paths else { return }
        self.paths = paths
        title.stringValue = paths.isEmpty ? "Étagère" : "Étagère  ·  \(paths.count)"
        title.toolTip = paths.isEmpty ? nil : "Glisser le titre emporte toute la pile"
        table.reloadData()
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    private func refreshTint() { glass.tintColor = isTargeted ? .controlAccentColor.withAlphaComponent(0.35) : nil }

    override func layout() {
        super.layout()
        glass.frame = bounds
        body.frame = bounds
        title.frame = NSRect(x: 16, y: 11, width: bounds.width - 60, height: 16)
        close.frame = NSRect(x: bounds.width - 36, y: 7, width: 24, height: 24)
        let isEmpty = paths.isEmpty
        hint.isHidden = !isEmpty
        scroll.isHidden = isEmpty
        copy.isHidden = isEmpty
        move.isHidden = isEmpty
        hint.frame = NSRect(x: 16, y: 46, width: bounds.width - 32, height: 36)
        scroll.frame = NSRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 86))
        table.sizeLastColumnToFit()
        let half = (bounds.width - 36) / 2
        copy.frame = NSRect(x: 14, y: bounds.height - 41, width: half, height: 28)
        move.frame = NSRect(x: 22 + half, y: bounds.height - 41, width: half, height: 28)
    }

    @objc private func closeShelf() {
        Shelf.shared.clear()
        Shelf.shared.isOpen = false
    }
    @objc private func copyHere() { controller?.place(moving: false) }
    @objc private func moveHere() { controller?.place(moving: true) }
    @objc private func doubleClick() { if paths.indices.contains(table.clickedRow) { controller?.reveal(paths[table.clickedRow]) } }

    fileprivate func menu(at row: Int) -> NSMenu? {
        guard paths.indices.contains(row) else { return nil }
        let menu = NSMenu()
        for (title, action) in [("Montrer dans son dossier", #selector(revealItem)), ("Retirer de l’étagère", #selector(removeItem))] {
            menu.add(title, action, self).representedObject = paths[row]
        }
        return menu
    }
    @objc private func revealItem(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { controller?.reveal(path) } }
    @objc private func removeItem(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { Shelf.shared.remove([path]) } }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = FileRowView()
        view.inset = 8
        return view
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let icon = NSImageView(frame: NSRect(x: 16, y: 5, width: 18, height: 18))
        icon.image = NSWorkspace.shared.icon(forFile: paths[row])
        if let item = DirectoryReader.item(at: paths[row]), TypeCatalog.info(for: item).hasVisualPreview {
            icon.wantsLayer = true
            icon.layer?.cornerRadius = 3
            icon.layer?.masksToBounds = true
            if let known = ThumbnailStore.shared.cached(item, size: 32) {
                icon.image = known
            } else {
                _ = ThumbnailStore.shared.request(item, size: 32) { [weak icon] in icon?.image = $0 }
            }
        }
        let label = NSTextField(labelWithString: PathTools.displayName(PathTools.name(of: paths[row])))
        label.font = .systemFont(ofSize: 12.5)
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 40, y: 6, width: tableView.bounds.width - 54, height: 16)
        label.autoresizingMask = .width
        cell.toolTip = PathTools.abbreviated(paths[row])
        cell.addSubview(icon)
        cell.addSubview(label)
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? { URL(filePath: paths[row]) as NSURL }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        didDeliver(session, operation)
    }

    // MARK: Déposer

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        // Une pile reprise d'ici et reposée ici n'a pas bougé.
        isTargeted = !DropLogic.paths(sender).isEmpty && (sender.draggingSource as? NSView).map { $0.isDescendant(of: self) } != true
        guard isTargeted else { return [] }
        let offered = sender.draggingSourceOperationMask
        return offered.contains(.link) ? .link : (offered.contains(.copy) ? .copy : .generic)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTargeted = false }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTargeted = false
        Shelf.shared.add(DropLogic.paths(sender))
        return true
    }
}

private final class ShelfTable: NSTableView {
    weak var card: ShelfCard?
    override var acceptsFirstResponder: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { card?.menu(at: row(at: convert(event.locationInWindow, from: nil))) }
}
