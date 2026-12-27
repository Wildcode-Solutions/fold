import AppKit
import FoldCore

/// Présentation en liste, avec dossiers dépliables sur place.
final class ListViewController: NSViewController, FileView {
    enum Column: String, CaseIterable {
        case name, modified, created, added, size, kind

        var sortKey: SortKey {
            switch self {
            case .name: .name
            case .modified: .modified
            case .created: .created
            case .added: .added
            case .size: .size
            case .kind: .kind
            }
        }
        var width: CGFloat {
            switch self {
            case .name: 300
            case .size: 104
            case .kind: 150
            default: 146
            }
        }
        /// Largeur de panneau sous laquelle la colonne s'efface pour laisser respirer les noms.
        var minimumPaneWidth: CGFloat {
            switch self {
            case .name: 0
            case .size: 330
            case .modified: 430
            default: 640
            }
        }
    }

    private unowned let pane: PaneController
    private var model: PaneModel { pane.model }
    let table = FileTableView()
    private let scroll = NSScrollView()
    private var isSyncing = false
    private var renameField: RenameField?
    private var largestSize: Int64 = 0

    private static let columnsKey = "listColumns"
    private var chosenColumns: [Column] {
        get {
            (UserDefaults.standard.stringArray(forKey: Self.columnsKey) ?? ["name", "modified", "size"]).compactMap(Column.init)
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: Self.columnsKey) }
    }

    init(pane: PaneController) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        table.pane = pane
        table.style = .plain
        table.backgroundColor = Theme.background
        table.rowHeight = Theme.listRowHeight
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.registerForDraggedTypes(DropLogic.types)
        table.setDraggingSourceOperationMask([.copy, .move, .link, .generic, .delete], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular
        let header = ListHeaderView()
        header.menu = NSMenu()
        header.menu?.delegate = self
        table.headerView = header

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            let cell = ListHeaderCell(textCell: column.sortKey.title)
            cell.alignment = column == .size ? .right : .left
            tableColumn.headerCell = cell
            tableColumn.width = column.width
            tableColumn.minWidth = column == .name ? 120 : 70
            tableColumn.resizingMask = column == .name ? [] : .userResizingMask
            table.addTableColumn(tableColumn)
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.background
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Theme.bottomInset, right: 0)
        scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(columnDidResize), name: NSTableView.columnDidResizeNotification, object: table)
        view = scroll
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitColumns()
    }

    /// Le nom prend toute la place restante ; les colonnes secondaires s'effacent si le panneau est étroit.
    private func fitColumns() {
        let width = scroll.contentSize.width
        let visible = chosenColumns
        var used: CGFloat = 0
        for column in table.tableColumns {
            guard let kind = Column(rawValue: column.identifier.rawValue), kind != .name else { continue }
            let isHidden = !visible.contains(kind) || width < kind.minimumPaneWidth
            if column.isHidden != isHidden { column.isHidden = isHidden }
            if !isHidden { used += column.width }
        }
        let name = table.tableColumns[0]
        let wanted = max(120, width - used)
        if abs(name.width - wanted) > 0.5 { name.width = wanted }
    }

    @objc private func columnDidResize(_ note: Notification) {
        guard (note.userInfo?["NSTableColumn"] as? NSTableColumn)?.identifier.rawValue != Column.name.rawValue else { return }
        fitColumns()
    }

    @objc private func didScroll() {
        model.scroll = scroll.contentView.bounds.minY - scroll.topOffset
        pane.contentDidScroll(isScrolled: model.scroll > 1)
        table.updateHover()
    }

    // MARK: - FileView

    func apply(_ update: PaneModel.Update) {
        updateLargestSize()
        updateSortIndicator()
        switch update {
        case .replaced(let transition):
            endRenaming()
            isSyncing = true
            table.noteNumberOfRowsChanged()
            isSyncing = false
            // On va d'abord là où il faut, on remplit ensuite : les lignes ne sont préparées qu'une fois.
            if model.query.isEmpty { scroll.scroll(toOffset: model.restoredScroll) }
            syncSelection(scrolling: !model.query.isEmpty)
            reconfigureRows()
            if transition != .none { slideIn(scroll, from: transition) }
        case .changed(let removed, let inserted, let refreshed):
            isSyncing = true
            NSAnimationContext.fluid(0.22) { _ in
                table.beginUpdates()
                table.removeRows(at: removed, withAnimation: [.effectFade, .slideUp])
                table.insertRows(at: inserted, withAnimation: [.effectFade, .slideDown])
                table.endUpdates()
            }
            if !refreshed.isEmpty {
                table.reloadData(forRowIndexes: refreshed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
            isSyncing = false
            syncSelection(scrolling: false)
            positionRenameField()
        case .highlights: reconfigureRows()
        case .decorations:
            refreshVisibleCells()
        }
    }

    private func updateLargestSize() {
        guard model.settings.sort.key == .size else {
            largestSize = 0
            return
        }
        largestSize = model.rows.reduce(0) { max($0, bytes(of: $1.item) ?? 0) }
    }

    private func updateSortIndicator() {
        for column in table.tableColumns {
            let isSorted = Column(rawValue: column.identifier.rawValue)?.sortKey == model.settings.sort.key && model.scope == .here
            (column.headerCell as? ListHeaderCell)?.direction = isSorted ? (model.settings.sort.ascending ? .up : .down) : nil
        }
        table.headerView?.needsDisplay = true
    }

    /// Donne leur nouveau contenu aux lignes déjà à l'écran. Recréer les cellules, comme le fait
    /// `reloadData`, prendrait dix fois plus de temps.
    private func reconfigureRows() {
        table.enumerateAvailableRowViews { [self] rowView, index in
            guard model.rows.indices.contains(index) else { return }
            (rowView as? FileRowView)?.isPaneActive = pane.isActive
            for (position, column) in table.tableColumns.enumerated() where position < rowView.numberOfColumns {
                guard let kind = Column(rawValue: column.identifier.rawValue), let cell = rowView.view(atColumn: position) as? NSView else { continue }
                configure(cell, kind, index)
            }
        }
        table.updateHover()
    }

    private func refreshVisibleCells() {
        updateLargestSize()
        table.enumerateAvailableRowViews { [self] rowView, index in
            guard model.rows.indices.contains(index) else { return }
            for column in 0..<rowView.numberOfColumns {
                if let cell = rowView.view(atColumn: column) as? NameCell {
                    if model.query.isEmpty { cell.updateGit(model) } else { configure(cell, index) }
                } else if let cell = rowView.view(atColumn: column) as? SizeCell {
                    configure(cell, model.rows[index].item)
                }
            }
        }
    }

    func syncSelection(scrolling: Bool) {
        let wanted = IndexSet(model.selection.compactMap { model.indexes[$0] })
        if table.selectedRowIndexes != wanted {
            isSyncing = true
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            isSyncing = false
        }
        if scrolling, let first = wanted.first { table.scrollRowToVisible(first) }
    }

    func focus() { view.window?.makeFirstResponder(table) }

    func setActive(_ isActive: Bool) {
        table.enumerateAvailableRowViews { row, _ in (row as? FileRowView)?.isPaneActive = isActive }
    }

    func iconFrameOnScreen(of path: String) -> NSRect? {
        guard let cell = nameCell(path), let window = view.window else { return nil }
        return window.convertToScreen(cell.iconFrame(in: nil))
    }

    func iconImage(of path: String) -> NSImage? { nameCell(path)?.iconImage }

    private func nameCell(_ path: String) -> NameCell? {
        guard let index = model.indexes[path], index < table.numberOfRows else { return nil }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NameCell
    }

    /// Le contenu arrive du côté où l'on va : on sent si l'on entre ou si l'on sort.
    private func slideIn(_ view: NSView, from transition: PaneModel.Transition) { view.playNavigation(transition) }

    // MARK: - Renommer

    func beginRenaming(_ path: String) {
        endRenaming()
        guard let index = model.indexes[path] else { return }
        table.scrollRowToVisible(index)
        guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? NameCell else { return }
        let item = model.rows[index].item
        let field = RenameField(item: item) { [weak self] exit in self?.renameDidEnd(item, exit) }
        renameField = field
        table.addSubview(field)
        cell.isLabelHidden = true
        positionRenameField()
        field.start(selectingWholeName: item.isFolder)
    }

    private func positionRenameField() {
        guard let field = renameField, let cell = nameCell(field.path) else { return }
        let label = cell.labelFrame(in: table)
        let row = table.convert(cell.bounds, from: cell)
        field.frame = NSRect(x: label.minX - RenameField.inset, y: row.midY - 11, width: max(160, row.maxX - label.minX - 10), height: 22)
        cell.isLabelHidden = true
    }

    private func renameDidEnd(_ item: FileItem, _ exit: RenameField.Exit) {
        let hadFocus = view.window?.firstResponder === renameField?.currentEditor()
        endRenaming()
        if hadFocus { focus() }
        switch exit {
        case .cancel: break
        case .commit(let name): pane.rename(item, to: name)
        case .commitAndContinue(let name, let backward):
            // Tab enchaîne sur l'élément suivant, comme dans un tableur.
            let next = (model.indexes[item.path] ?? 0) + (backward ? -1 : 1)
            let neighbor = model.rows.indices.contains(next) ? model.rows[next].item.path : nil
            pane.rename(item, to: name) { [weak self] in
                guard let self, let neighbor, self.model.indexes[neighbor] != nil else { return }
                self.model.selection = [neighbor]
                self.syncSelection(scrolling: true)
                self.beginRenaming(neighbor)
            }
        }
    }

    private func endRenaming() {
        guard let field = renameField else { return }
        renameField = nil
        nameCell(field.path)?.isLabelHidden = false
        field.removeFromSuperview()
    }

    // MARK: - Souris

    @objc private func doubleClick() {
        guard table.clickedRow >= 0 else {
            if table.clickedColumn < 0 { model.openParent() }
            return
        }
        pane.open(model.rows[table.clickedRow].item, inNewTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
    }

    // MARK: - Cellules

    private func configure(_ cell: NameCell, _ index: Int) {
        let row = model.rows[index]
        cell.configure(row, in: model, isCut: FileClipboard.shared.isCut(row.item.path))
        cell.isLabelHidden = renameField?.path == row.item.path
        cell.onToggle = { [weak self] in self?.toggle(row.item.path) }
    }

    private func configure(_ cell: NSView, _ column: Column, _ index: Int) {
        let item = model.rows[index].item
        switch cell {
        case let cell as NameCell: configure(cell, index)
        case let cell as SizeCell: configure(cell, item)
        case let cell as DetailCell:
            switch column {
            case .created: cell.show(date: item.created)
            case .added: cell.show(date: item.added)
            case .kind: cell.show(TypeCatalog.info(for: item).description)
            default: cell.show(date: item.modified)
            }
        default: break
        }
    }

    private func configure(_ cell: SizeCell, _ item: FileItem) {
        let bytes = bytes(of: item)
        let isProvisional = item.isDirectory && FolderSizeStore.shared.isGrowing(item.path)
        let text: String = if let bytes { Formatting.size(bytes) } else if item.childCount >= 0 {
            item.childCount == 0 ? "vide" : Formatting.count(item.childCount, "élément", "élém.")
        } else { "—" }
        let share = largestSize > 0 ? CGFloat(Double(bytes ?? 0) / Double(largestSize)) : 0
        cell.configure(text, isProvisional: isProvisional || bytes == nil, fraction: share)
    }

    private func bytes(of item: FileItem) -> Int64? {
        guard item.isDirectory else { return item.size }
        guard Preferences.shared.showsFolderSizes else { return nil }
        return FolderSizeStore.shared.measure(item.path)?.bytes
    }

    func toggle(_ path: String) {
        if model.isExpanded(path) { model.collapse(path) } else { model.expand(path) }
    }
}

// MARK: - Données de la table

extension ListViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? FileRowView ?? FileRowView()
        view.identifier = id
        view.isPaneActive = pane.isActive
        view.isHovered = false
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue), model.rows.indices.contains(row) else { return nil }
        let kind = column == .name ? "name" : (column == .size ? "size" : "detail")
        let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier(kind), owner: nil)
            ?? (column == .name ? NameCell() : (column == .size ? SizeCell() : DetailCell()))
        configure(cell, column, row)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing else { return }
        model.selection = Set(table.selectedRowIndexes.compactMap { model.rows.indices.contains($0) ? model.rows[$0].item.path : nil })
        pane.selectionDidChange()
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let column = Column(rawValue: tableColumn.identifier.rawValue) else { return }
        model.setSort(column.sortKey)
        updateSortIndicator()
    }

    // MARK: Glisser-déposer

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        model.rows.indices.contains(row) ? model.rows[row].item.url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        pane.dragWillBegin(session)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        pane.dragDidEnd(session, operation: operation)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        // Au-dessus d'un dossier, on dépose dedans ; partout ailleurs, dans le dossier affiché.
        if model.rows.indices.contains(row), dropOperation == .on, model.rows[row].item.isFolder {
            let folder = model.rows[row].item.path
            let operation = DropLogic.operation(for: info, into: folder)
            if operation != [] {
                pane.springLoad(folder)
                return operation
            }
        }
        pane.springLoad(nil)
        guard model.scope == .here else { return [] }
        table.setDropRow(-1, dropOperation: .on)
        return DropLogic.operation(for: info, into: model.path)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        pane.springLoad(nil)
        let target = dropOperation == .on && model.rows.indices.contains(row) ? model.rows[row].item.path : model.path
        return DropLogic.perform(info, into: target) { [weak self] results in
            if target == self?.model.path { self?.model.reveal(results) }
        }
    }
}

// MARK: - Choix des colonnes

extension ListViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for column in Column.allCases where column != .name {
            let item = NSMenuItem(title: column.sortKey.title, action: #selector(toggleColumn), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = chosenColumns.contains(column) ? .on : .off
            menu.addItem(item)
        }
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let column = Column(rawValue: raw) else { return }
        var columns = chosenColumns
        if let index = columns.firstIndex(of: column) { columns.remove(at: index) } else { columns.append(column) }
        chosenColumns = columns
        fitColumns()
    }
}

// MARK: - En-tête discret

final class ListHeaderCell: NSTableHeaderCell {
    enum Direction { case up, down }
    var direction: Direction?

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let isSorted = direction != nil
        let text = NSAttributedString(string: stringValue, attributes: [
            .font: Theme.columnFont, .foregroundColor: isSorted ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
        ])
        let size = text.size()
        let isFirst = cellFrame.minX < 1
        let trailing = Theme.listInset + 8
        let arrowWidth: CGFloat = isSorted ? 13 : 0
        let x = alignment == .right
            ? cellFrame.maxX - trailing - size.width - 2
            : cellFrame.minX + (isFirst ? Theme.listInset + 23 : 6)
        text.draw(at: NSPoint(x: x, y: cellFrame.midY - size.height / 2))
        guard let direction else { return }
        let configuration = NSImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor]))
        guard let image = NSImage(systemSymbolName: direction == .up ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let arrowX = alignment == .right ? x - arrowWidth : x + size.width + 5
        image.draw(in: NSRect(x: arrowX, y: cellFrame.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) { draw(withFrame: cellFrame, in: controlView) }
}

final class ListHeaderView: NSTableHeaderView {
    override init(frame: NSRect) { super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 26)) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        guard let table = tableView else { return }
        for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
            column.headerCell.draw(withFrame: headerRect(ofColumn: index), in: self)
        }
    }
}

// MARK: - Table

final class FileTableView: NSTableView {
    weak var pane: PaneController?
    private var hoveredRow = -1
    private var renameTimer: Timer?

    override var isOpaque: Bool { true }

    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.becomeActive() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        renameTimer?.invalidate()
        pane?.becomeActive()
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        let wasOnlySelection = row >= 0 && selectedRowIndexes == IndexSet(integer: row)
            && window?.isKeyWindow == true && window?.firstResponder === self
        let origin = NSEvent.mouseLocation
        super.mouseDown(with: event)

        // Second clic, posé, sur le nom d'un élément déjà sélectionné : renommer, comme dans le Finder.
        guard wasOnlySelection, event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              NSEvent.mouseLocation.distance(to: origin) < 3,
              let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? NameCell, cell.labelFrame(in: self).contains(point)
        else { return }
        renameTimer = .scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.selectedRowIndexes == IndexSet(integer: row) else { return }
                self.pane?.renameSelection(nil)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        renameTimer?.invalidate()
        pane?.becomeActive()
        window?.makeFirstResponder(self)
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 {
            if !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            return pane?.contextMenu(onBackground: false)
        }
        deselectAll(nil)
        return pane?.contextMenu(onBackground: true)
    }

    // MARK: Survol

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["hover"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["hover": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHover(-1)
    }

    func updateHover() {
        guard let window, window.isKeyWindow, NSEvent.pressedMouseButtons == 0 else { return setHover(-1) }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHover(visibleRect.contains(point) ? row(at: point) : -1)
    }

    private func setHover(_ row: Int) {
        if row != hoveredRow, hoveredRow >= 0, hoveredRow < numberOfRows {
            (rowView(atRow: hoveredRow, makeIfNecessary: false) as? FileRowView)?.isHovered = false
        }
        hoveredRow = row
        if row >= 0, row < numberOfRows { (rowView(atRow: row, makeIfNecessary: false) as? FileRowView)?.isHovered = true }
    }
}

extension NSPoint {
    func distance(to other: NSPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

extension NSView {
    /// Le nouveau contenu glisse légèrement depuis le côté où l'on va.
    func playNavigation(_ transition: PaneModel.Transition) {
        guard transition != .none, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        guard let layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = transition == .forward ? 22 : -22
        slide.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.15
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = 0.2
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        layer.add(group, forKey: "navigation")
    }
}
