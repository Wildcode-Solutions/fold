import AppKit
import FoldCore

/// Présentation en colonnes : le chemin parcouru, côte à côte.
///
/// La colonne active montre le dossier du modèle. À gauche, ses ancêtres ; à droite,
/// le contenu du dossier sélectionné, comme un aperçu de l'étape suivante.
final class ColumnsViewController: NSViewController, FileView {
    private unowned let pane: PaneController
    private var model: PaneModel { pane.model }
    private let scroll = NSScrollView()
    private let strip = ColumnStrip()
    private var lists: [ColumnList] = []
    private var watcher: DirectoryWatcher?
    private var previewTask: Task<Void, Never>?
    private var renameField: RenameField?
    /// Entrer au clavier dans un dossier sélectionne son premier élément.
    private var selectsFirst = false

    private static let widthKey = "columnWidth"
    private var width: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: ColumnsViewController.widthKey)
        return saved > 0 ? saved : 232
    }()

    init(pane: PaneController) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .automatic
        scroll.verticalScrollElasticity = .none
        scroll.backgroundColor = Theme.background
        scroll.automaticallyAdjustsContentInsets = false
        view = scroll
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        arrange()
    }

    private func arrange() {
        let height = scroll.contentSize.height
        for (index, list) in lists.enumerated() { list.frame = NSRect(x: CGFloat(index) * width, y: 0, width: width, height: height) }
        strip.frame = NSRect(x: 0, y: 0, width: max(scroll.contentSize.width, CGFloat(lists.count) * width), height: height)
    }

    private var activeList: ColumnList? { lists.first { $0.path == model.path } }

    // MARK: - FileView

    func apply(_ update: PaneModel.Update) {
        switch update {
        case .replaced:
            endRenaming()
            rebuildChain()
            if selectsFirst, model.state == .ready {
                selectsFirst = false
                if model.selection.isEmpty, let first = model.rows.first { model.selection = [first.item.path] }
            }
            activeList?.show(model.rows.map(\.item), model: model, animated: false)
            syncSelection(scrolling: true)
            updatePreview()
        case .changed:
            activeList?.show(model.rows.map(\.item), model: model, animated: true)
            syncSelection(scrolling: false)
            updatePreview()
        case .decorations, .highlights:
            lists.forEach { $0.refreshVisible(model: model) }
        }
    }

    /// Ancêtres jusqu'au dossier affiché. Les colonnes déjà là sont gardées : rien ne clignote.
    private func rebuildChain() {
        var chain: [String] = []
        var current = model.path
        while true {
            chain.insert(current, at: 0)
            if current == "/" || current == PathTools.home || PathTools.parent(of: current) == "/Volumes" { break }
            current = PathTools.parent(of: current)
        }
        // En recherche, les résultats ne sont dans aucune colonne : une seule liste suffit.
        if model.scope != .here { chain = [model.path] }
        setLists(chain)
        for index in chain.indices.dropLast() {
            lists[index].highlight([chain[index + 1]], isActive: false)
            load(lists[index])
        }
        watch()
    }

    private func setLists(_ paths: [String]) {
        var kept = Dictionary(lists.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        lists = paths.map { path in
            if let list = kept.removeValue(forKey: path) { return list }
            let list = ColumnList(path: path)
            list.owner = self
            strip.addSubview(list)
            return list
        }
        kept.values.forEach { $0.removeFromSuperview() }
        arrange()
    }

    private func load(_ list: ColumnList) {
        let path = list.path, order = model.settings.sort, hidden = Preferences.shared.showsHidden
        Task {
            let items = await Disk.run { () -> [FileItem] in
                let all = (try? DirectoryReader.contents(of: path)) ?? []
                return Sorter.sort(hidden ? all : all.filter { !$0.isHidden }, by: order)
            }
            guard list.superview != nil, list.path != model.path else { return }
            list.show(items, model: model, animated: false)
        }
    }

    private func watch() {
        let paths = lists.map(\.path).filter { $0 != model.path }
        watcher?.stop()
        watcher = paths.isEmpty ? nil : DirectoryWatcher(paths: paths) { [weak self] event in
            guard case .changed(let changed) = event else { return }
            Task { @MainActor in
                guard let self else { return }
                for list in self.lists where changed.contains(list.path) && list.path != self.model.path { self.load(list) }
            }
        }
    }

    /// Montre à droite le contenu du dossier sélectionné.
    private func updatePreview() {
        previewTask?.cancel()
        let folder = pane.singleSelection.flatMap { $0.isFolder && model.scope == .here ? $0.path : nil }
        let base = Array(lists.map(\.path).prefix { $0 != model.path }) + [model.path]
        let wanted = base + (folder.map { [$0] } ?? [])
        guard wanted != lists.map(\.path) else { return }
        previewTask = Task {
            // Parcourir vite au clavier ne doit pas lire chaque dossier au passage.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            setLists(wanted)
            if let last = lists.last, last.path == folder {
                last.highlight([], isActive: false)
                load(last)
            }
            watch()
            revealEnd()
        }
    }

    private func revealEnd() {
        let end = max(0, strip.frame.width - scroll.contentSize.width)
        guard abs(scroll.contentView.bounds.minX - end) > 1 else { return }
        NSAnimationContext.fluid(0.25) { _ in
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: end, y: 0))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func syncSelection(scrolling: Bool) {
        activeList?.highlight(model.selection, isActive: pane.isActive, scrolling: scrolling)
    }

    func focus() { if let table = activeList?.table { view.window?.makeFirstResponder(table) } }

    func iconFrameOnScreen(of path: String) -> NSRect? {
        guard let cell = activeList?.cell(for: path), let window = view.window else { return nil }
        return window.convertToScreen(cell.iconFrame(in: nil))
    }

    func iconImage(of path: String) -> NSImage? { activeList?.cell(for: path)?.iconImage }

    // MARK: - Clavier

    func handleArrow(right: Bool) -> Bool {
        if right {
            guard let item = pane.singleSelection, item.isFolder else { return true }
            selectsFirst = true
            model.open(item.path)
        } else if model.path != "/" {
            model.openParent()
        }
        return true
    }

    // MARK: - Renommer

    func beginRenaming(_ path: String) {
        endRenaming()
        guard let list = activeList, let cell = list.cell(for: path), let item = model.item(path) else { return }
        let field = RenameField(item: item) { [weak self] exit in
            guard let self else { return }
            let hadFocus = self.view.window?.firstResponder === self.renameField?.currentEditor()
            self.endRenaming()
            if hadFocus { self.focus() }
            switch exit {
            case .commit(let name), .commitAndContinue(let name, _): self.pane.rename(item, to: name)
            case .cancel: break
            }
        }
        renameField = field
        list.table.addSubview(field)
        let label = cell.labelFrame(in: list.table), row = list.table.convert(cell.bounds, from: cell)
        field.frame = NSRect(x: label.minX - RenameField.inset, y: row.midY - 11, width: max(80, row.maxX - label.minX - 4), height: 22)
        field.start(selectingWholeName: item.isFolder)
    }

    private func endRenaming() {
        renameField?.removeFromSuperview()
        renameField = nil
    }

    // MARK: - Appelé par les colonnes

    fileprivate func select(_ paths: Set<String>, in list: ColumnList) {
        pane.becomeActive()
        if list.path == model.path {
            model.selection = paths
            pane.selectionDidChange()
            updatePreview()
        } else {
            model.open(list.path, select: Array(paths))
            // Le clavier suit la colonne cliquée.
            view.window?.makeFirstResponder(list.table)
        }
    }

    fileprivate func open(_ item: FileItem) { pane.open(item, inNewTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true) }

    fileprivate func menu(for item: FileItem?, in list: ColumnList, at event: NSEvent) -> NSMenu? {
        pane.becomeActive()
        let wanted: Set<String> = item.map { [$0.path] } ?? []
        if list.path == model.path {
            if item == nil || !model.selection.contains(item!.path) { select(wanted, in: list) }
            syncSelection(scrolling: false)
            return pane.contextMenu(onBackground: item == nil)
        }
        // Autre colonne : elle doit d'abord devenir le dossier courant, sinon le menu
        // agirait sur l'ancienne sélection.
        model.open(list.path, select: Array(wanted))
        Task {
            for _ in 0..<40 where model.path != list.path || model.state != .ready || (item != nil && model.selection != wanted) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard model.path == list.path, item == nil || model.selection == wanted else { return }
            NSMenu.popUpContextMenu(pane.contextMenu(onBackground: item == nil), with: event, for: list.table)
        }
        return nil
    }

    fileprivate func resize(by delta: CGFloat) {
        width = min(480, max(150, width + delta))
        UserDefaults.standard.set(Double(width), forKey: Self.widthKey)
        arrange()
    }

    fileprivate var hostPane: PaneController { pane }
}

private final class ColumnStrip: NSView {
    override var isFlipped: Bool { true }
}

/// Une colonne : la liste d'un dossier.
private final class ColumnList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let path: String
    let table = ColumnTable()
    weak var owner: ColumnsViewController?
    private let scroll = NSScrollView()
    private let handle = ColumnHandle()
    private var items: [FileItem] = []
    private var highlighted: Set<String> = []
    private var isActive = false
    private var isSyncing = false

    init(path: String) {
        self.path = path
        super.init(frame: .zero)
        table.list = self
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = Theme.background
        table.rowHeight = Theme.listRowHeight - 2
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.registerForDraggedTypes(DropLogic.types)
        table.setDraggingSourceOperationMask([.copy, .move, .link, .generic, .delete], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.background
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: Theme.bottomInset, right: 0)
        handle.onDrag = { [weak self] in self?.owner?.resize(by: $0) }
        addSubview(scroll)
        addSubview(handle)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width - 1, height: bounds.height)
        table.sizeLastColumnToFit()
        handle.frame = NSRect(x: bounds.width - 4, y: 0, width: 7, height: bounds.height)
    }

    private weak var model: PaneModel?

    func show(_ items: [FileItem], model: PaneModel, animated: Bool) {
        self.model = model
        guard items != self.items || table.numberOfRows != items.count else { return refreshVisible(model: model) }
        let old = self.items
        self.items = items
        isSyncing = true
        if animated, !old.isEmpty, abs(old.count - items.count) < 60,
           let change = ListChange.between(old.map(\.path), items.map(\.path)), change.count < 60 {
            NSAnimationContext.fluid(0.22) { _ in
                table.beginUpdates()
                table.removeRows(at: change.removed, withAnimation: [.effectFade, .slideUp])
                table.insertRows(at: change.inserted, withAnimation: [.effectFade, .slideDown])
                table.endUpdates()
            }
        } else {
            table.noteNumberOfRowsChanged()
        }
        refreshVisible(model: model)
        isSyncing = false
        highlight(highlighted, isActive: isActive)
    }

    func refreshVisible(model: PaneModel) {
        table.enumerateAvailableRowViews { [self] rowView, index in
            guard items.indices.contains(index), let cell = rowView.view(atColumn: 0) as? NameCell else { return }
            configure(cell, items[index])
        }
    }

    func highlight(_ paths: Set<String>, isActive: Bool, scrolling: Bool = false) {
        highlighted = paths
        self.isActive = isActive
        let rows = IndexSet(items.indices.filter { paths.contains(items[$0].path) })
        if table.selectedRowIndexes != rows {
            isSyncing = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isSyncing = false
            if let first = rows.first { table.scrollRowToVisible(first) }
        } else if scrolling, let first = rows.first {
            table.scrollRowToVisible(first)
        }
        table.enumerateAvailableRowViews { view, _ in (view as? FileRowView)?.isPaneActive = isActive }
    }

    func cell(for path: String) -> NameCell? {
        guard let index = items.firstIndex(where: { $0.path == path }) else { return nil }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NameCell
    }

    func item(at row: Int) -> FileItem? { items.indices.contains(row) ? items[row] : nil }

    private func configure(_ cell: NameCell, _ item: FileItem) {
        guard let model else { return }
        cell.configure(PaneModel.Row(item: item, depth: 0, isExpanded: false), in: model, isCut: FileClipboard.shared.isCut(item.path))
        cell.isCompact = true
    }

    @objc private func doubleClick() {
        if let item = item(at: table.clickedRow) { owner?.open(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = FileRowView()
        view.isPaneActive = isActive
        view.inset = 6
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = item(at: row) else { return nil }
        let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("name"), owner: nil) as? NameCell ?? NameCell()
        configure(cell, item)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing else { return }
        owner?.select(Set(table.selectedRowIndexes.compactMap { item(at: $0)?.path }), in: self)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        item(at: row)?.url as NSURL?
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        owner?.hostPane.dragWillBegin(session)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        owner?.hostPane.dragDidEnd(session, operation: operation)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if dropOperation == .on, let item = item(at: row), item.isFolder {
            let operation = DropLogic.operation(for: info, into: item.path)
            if operation != [] {
                owner?.hostPane.springLoad(item.path)
                return operation
            }
        }
        owner?.hostPane.springLoad(nil)
        table.setDropRow(-1, dropOperation: .on)
        return DropLogic.operation(for: info, into: path)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        owner?.hostPane.springLoad(nil)
        let target = dropOperation == .on ? item(at: row)?.path ?? path : path
        return DropLogic.perform(info, into: target)
    }
}

private final class ColumnTable: NSTableView {
    weak var list: ColumnList?

    override func keyDown(with event: NSEvent) {
        if list?.owner?.hostPane.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { list?.owner?.hostPane.becomeActive() }
        return accepted
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let list else { return nil }
        window?.makeFirstResponder(self)
        return list.owner?.menu(for: list.item(at: row(at: convert(event.locationInWindow, from: nil))), in: list, at: event)
    }
}

/// Filet entre deux colonnes, qu'on peut tirer pour les élargir.
private final class ColumnHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        Theme.hairline.setFill()
        NSRect(x: 3, y: 0, width: 1, height: bounds.height).fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDragged(with event: NSEvent) { onDrag?(event.deltaX) }
    override func mouseDown(with event: NSEvent) {}
}
