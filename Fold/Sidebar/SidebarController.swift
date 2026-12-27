import AppKit
import FoldCore

/// Barre latérale : favoris et emplacements. Elle ne prend jamais le clavier,
/// pour que les raccourcis restent au panneau.
final class SidebarController: NSViewController {
    private enum Row: Hashable {
        case title(String)
        case place(Place)

        var place: Place? { if case .place(let place) = self { place } else { nil } }
    }

    weak var host: MainWindowController?
    private let table = SidebarTable()
    private let scroll = NSScrollView()
    private var rows: [Row] = []
    private var locations: [Place] = []
    private var currentPath = ""
    private var observers: [NSObjectProtocol] = []
    private var springTask: Task<Void, Never>?
    private var springRow = -1

    private static let favoriteType = NSPasteboard.PasteboardType("fr.fold.favorite")

    override func loadView() {
        table.controller = self
        table.style = .plain
        table.backgroundColor = .clear
        table.headerView = nil
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.registerForDraggedTypes([Self.favoriteType] + DropLogic.types)
        table.setDraggingSourceOperationMask([.move, .copy, .delete], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .delete], forLocal: false)
        table.draggingDestinationFeedbackStyle = .regular
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("place")))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: Theme.headerHeight, left: 0, bottom: 12, right: 0)
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
        reloadLocations()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadLocations() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: .favoritesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        })
    }

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.sizeLastColumnToFit()
    }

    /// Un disque peut répondre lentement : jamais sur le fil principal.
    func reloadLocations() {
        Task {
            let fresh = await Disk.run { Place.locations() }
            guard fresh != locations else { return }
            locations = fresh
            rebuild()
        }
    }

    private func rebuild() {
        let next: [Row] = [.title("Favoris")] + Favorites.shared.paths.map { .place(.favorite($0)) }
            + [.title("Emplacements")] + locations.map { .place($0) }
        let difference = next.difference(from: rows)
        guard !difference.isEmpty else { return }
        let isFirst = rows.isEmpty
        rows = next
        if isFirst {
            table.reloadData()
        } else {
            NSAnimationContext.fluid(0.22) { _ in
                table.beginUpdates()
                for change in difference {
                    switch change {
                    case .remove(let offset, _, _): table.removeRows(at: IndexSet(integer: offset), withAnimation: [.effectFade, .slideUp])
                    case .insert(let offset, _, _): table.insertRows(at: IndexSet(integer: offset), withAnimation: [.effectFade, .slideDown])
                    }
                }
                table.endUpdates()
            }
        }
        showCurrent()
    }

    /// Met en évidence l'endroit affiché dans le panneau actif.
    func select(_ path: String) {
        guard path != currentPath else { return }
        currentPath = path
        showCurrent()
    }

    private func showCurrent() {
        let index = rows.firstIndex { $0.place?.path == currentPath }
        table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
        table.enumerateAvailableRowViews { [self] view, index in
            (view.view(atColumn: 0) as? PlaceCell)?.isCurrent = rows.indices.contains(index) && rows[index].place?.path == currentPath
        }
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow), let place = rows[table.clickedRow].place else { return }
        let isNewTab = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        host?.open(place.path, inNewTab: isNewTab)
        showCurrent()
    }

    // MARK: - Menu

    fileprivate func menu(at row: Int) -> NSMenu? {
        guard rows.indices.contains(row), let place = rows[row].place else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            menu.add(title, action, self, symbol: symbol).representedObject = place.path
        }
        add("Ouvrir dans un nouvel onglet", "plus.square.on.square", #selector(openInNewTab))
        add("Copier le chemin", "link", #selector(copyPath))
        if place.kind == .favorite {
            menu.addItem(.separator())
            add("Retirer des favoris", "star.slash", #selector(removeFavorite))
        }
        if place.isEjectable {
            menu.addItem(.separator())
            add("Éjecter", "eject", #selector(ejectItem))
        }
        return menu
    }

    @objc private func openInNewTab(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { host?.open(path, inNewTab: true) }
    }
    @objc private func copyPath(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { FileClipboard.shared.write(path) }
    }
    @objc private func removeFavorite(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { Favorites.shared.remove(path) }
    }
    @objc private func ejectItem(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { eject(path) }
    }

    fileprivate func eject(_ path: String) {
        let name = PathTools.displayName(PathTools.name(of: path))
        // Un panneau resté sur ce disque empêcherait l'éjection.
        host?.leaveVolume(path)
        Task {
            let problem = await Disk.run { () -> String? in
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: URL(filePath: path))
                    return nil
                } catch { return error.localizedDescription }
            }
            if let problem {
                OperationCenter.shared.inform(problem, isFailure: true)
            } else {
                OperationCenter.shared.inform("« \(name) » peut être débranché")
            }
            reloadLocations()
        }
    }
}

// MARK: - Table

extension SidebarController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .title: row == 0 ? 24 : 36
        case .place: 30
        }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SidebarRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .title(let title):
            return TitleCell(title)
        case .place(let place):
            let cell = PlaceCell()
            cell.configure(place, isCurrent: place.path == currentPath)
            cell.onEject = { [weak self] in self?.eject(place.path) }
            return cell
        }
    }

    // MARK: Glisser-déposer

    /// Indice dans les favoris si la ligne `row` marque un point d'insertion valable.
    private func favoriteIndex(for row: Int) -> Int? {
        let count = Favorites.shared.paths.count
        return (1...(count + 1)).contains(row) ? row - 1 : nil
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let place = rows[row].place, place.kind == .favorite else { return nil }
        let item = NSPasteboardItem()
        item.setString(place.path, forType: Self.favoriteType)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Lâché hors de la barre : le favori s'en va. Le dossier, lui, ne bouge pas.
        guard operation == [] || operation == .delete, let window = view.window, !window.convertToScreen(view.convert(view.bounds, to: nil)).contains(screenPoint),
              let path = session.draggingPasteboard.string(forType: Self.favoriteType) else { return }
        Favorites.shared.remove(path)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingPasteboard.types?.contains(Self.favoriteType) == true {
            guard dropOperation == .above, favoriteIndex(for: row) != nil else {
                // Au-dessus d'une ligne : on vise l'interstice le plus proche.
                guard let index = favoriteIndex(for: row + 1) else { return [] }
                table.setDropRow(index + 1, dropOperation: .above)
                return .move
            }
            return .move
        }
        if dropOperation == .on, rows.indices.contains(row), let place = rows[row].place {
            if place.kind == .trash {
                springLoad(-1)
                return DropLogic.paths(info).isEmpty ? [] : .delete
            }
            springLoad(row)
            return DropLogic.operation(for: info, into: place.path)
        }
        springLoad(-1)
        guard dropOperation == .above, favoriteIndex(for: row) != nil else { return [] }
        let folders = DropLogic.paths(info).filter { PathTools.isDirectory($0) }
        return folders.isEmpty ? [] : .link
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        springLoad(-1)
        if let path = info.draggingPasteboard.string(forType: Self.favoriteType), let index = favoriteIndex(for: row) {
            Favorites.shared.add([path], at: index)
            return true
        }
        if dropOperation == .on, let place = rows[row].place {
            if place.kind == .trash {
                OperationCenter.shared.perform(.trash(DropLogic.paths(info)))
                return true
            }
            return DropLogic.perform(info, into: place.path)
        }
        guard let index = favoriteIndex(for: row) else { return false }
        Favorites.shared.add(DropLogic.paths(info).filter { PathTools.isDirectory($0) }, at: index)
        return true
    }

    private func springLoad(_ row: Int) {
        guard row != springRow else { return }
        springRow = row
        springTask?.cancel()
        guard rows.indices.contains(row), let path = rows[row].place?.path else { return }
        springTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            host?.open(path, inNewTab: false)
        }
    }
}

private final class SidebarTable: NSTableView {
    weak var controller: SidebarController?
    override var acceptsFirstResponder: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.menu(at: row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class SidebarRowView: NSTableRowView {
    private var isHovered = false { didSet { needsDisplay = true } }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected, view(atColumn: 0) is PlaceCell else { return }
        fill(NSColor.labelColor.withAlphaComponent(0.05))
    }
    override func drawSelection(in dirtyRect: NSRect) {
        if isSelected { fill(NSColor.labelColor.withAlphaComponent(0.1)) }
    }
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) { fill(NSColor.controlAccentColor.withAlphaComponent(0.3)) }

    private func fill(_ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1), xRadius: 8, yRadius: 8).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}

private final class TitleCell: NSTableCellView {
    private let label: NSTextField

    init(_ title: String) {
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 18, y: 5, width: bounds.width - 36, height: 14)
    }
}

private final class PlaceCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let eject = IconButton(symbol: "eject.fill", label: "Éjecter", target: nil, action: nil)
    private let gauge = CapacityBar()
    private var place: Place?
    var onEject: (() -> Void)?
    var isCurrent = false { didSet { refreshColors() } }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        detail.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        detail.textColor = .tertiaryLabelColor
        detail.alignment = .right
        icon.imageAlignment = .alignCenter
        eject.image = .symbol("eject.fill", size: 10, weight: .medium, label: "Éjecter")
        eject.target = self
        eject.action = #selector(ejectClicked)
        for view in [icon, label, detail, gauge, eject] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(_ place: Place, isCurrent: Bool) {
        self.place = place
        icon.image = .symbol(place.symbol, size: 13.5, weight: .medium)
        label.stringValue = place.name
        label.setAccessibilityLabel(place.name)
        eject.isHidden = !place.isEjectable
        if let free = place.free, let capacity = place.capacity, capacity > 0 {
            detail.stringValue = Formatting.roughSize(free)
            gauge.used = 1 - CGFloat(free) / CGFloat(capacity)
            gauge.isHidden = false
            toolTip = "\(PathTools.abbreviated(place.path))\n\(Formatting.size(free)) libres sur \(Formatting.size(capacity))"
        } else {
            detail.stringValue = ""
            gauge.isHidden = true
            toolTip = PathTools.abbreviated(place.path)
        }
        self.isCurrent = isCurrent
    }

    private func refreshColors() {
        icon.contentTintColor = isCurrent ? .controlAccentColor : .secondaryLabelColor
        label.font = .systemFont(ofSize: 13, weight: isCurrent ? .medium : .regular)
    }

    override func layout() {
        super.layout()
        let middle = bounds.midY
        icon.frame = NSRect(x: 17, y: middle - 10, width: 20, height: 20)
        var right = bounds.width - 18
        if !eject.isHidden {
            right -= 20
            eject.frame = NSRect(x: right + 2, y: middle - 11, width: 22, height: 22)
            right -= 4
        }
        let detailWidth = detail.stringValue.isEmpty ? 0 : detail.fullWidth
        if detailWidth > 0 {
            right -= detailWidth
            detail.frame = NSRect(x: right, y: middle - 7, width: detailWidth, height: 14)
            gauge.frame = NSRect(x: right + 2, y: middle + 8, width: detailWidth - 4, height: 2)
            right -= 6
        }
        label.frame = NSRect(x: 43, y: middle - 8.5, width: max(0, right - 43), height: 17)
    }

    @objc private func ejectClicked() { onEject?() }
}

/// Fine jauge d'occupation d'un disque. Orange quand la place manque.
private final class CapacityBar: NSView {
    var used: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
        (used > 0.9 ? NSColor.systemOrange : NSColor.controlAccentColor).withAlphaComponent(0.7).setFill()
        var filled = bounds
        filled.size.width *= min(1, max(0, used))
        NSBezierPath(roundedRect: filled, xRadius: 1, yRadius: 1).fill()
    }
}
