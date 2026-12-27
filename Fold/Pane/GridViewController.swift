import AppKit
import FoldCore

/// Présentation en grille, pour les images et tout ce qui se reconnaît à l'œil.
final class GridViewController: NSViewController, FileView {
    private unowned let pane: PaneController
    private var model: PaneModel { pane.model }
    let collection = FileCollectionView()
    private let scroll = NSScrollView()
    private let layout = GridLayout()
    private var isSyncing = false
    private var renameField: RenameField?
    private var pinchStart: CGFloat = 0
    private static let cellID = NSUserInterfaceItemIdentifier("grid")

    init(pane: PaneController) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        layout.iconSize = model.settings.iconSize
        collection.pane = pane
        collection.collectionViewLayout = layout
        collection.register(GridItem.self, forItemWithIdentifier: Self.cellID)
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [Theme.background]
        collection.registerForDraggedTypes(DropLogic.types)
        collection.setDraggingSourceOperationMask([.copy, .move, .link, .generic, .delete], forLocal: false)
        collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        collection.addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(pinch)))
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.background
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Theme.bottomInset - 12, right: 0)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view = scroll
    }

    @objc private func didScroll() {
        model.scroll = scroll.contentView.bounds.minY - scroll.topOffset
        pane.contentDidScroll(isScrolled: model.scroll > 1)
    }

    // MARK: - Taille des vignettes

    /// Le point sous les doigts ne bouge pas pendant le pincement.
    @objc private func pinch(_ gesture: NSMagnificationGestureRecognizer) {
        if gesture.state == .began { pinchStart = layout.iconSize }
        resize(to: pinchStart * (1 + gesture.magnification), anchor: gesture.location(in: collection))
        if gesture.state == .ended { settleSize() }
    }

    func zoom(by factor: CGFloat) {
        resize(to: layout.iconSize * factor, anchor: NSPoint(x: collection.visibleRect.midX, y: collection.visibleRect.midY))
        settleSize()
    }

    private func resize(to size: CGFloat, anchor: NSPoint) {
        let size = min(256, max(48, size)).rounded()
        guard size != layout.iconSize else { return }
        let index = layout.nearestIndex(to: anchor)
        let offset = anchor.y - scroll.contentView.bounds.minY
        layout.iconSize = size
        layout.invalidateLayout()
        collection.layoutSubtreeIfNeeded()
        for item in collection.visibleItems() { (item as? GridItem)?.iconSize = size }
        if let index, let frame = layout.frame(at: index) {
            scroll.scroll(toOffset: max(0, frame.midY - offset))
        }
    }

    private func settleSize() {
        model.setIconSize(layout.iconSize)
        // Recharge les aperçus à la bonne définition, une fois le geste fini.
        for path in collection.indexPathsForVisibleItems() {
            if let item = collection.item(at: path) as? GridItem, model.rows.indices.contains(path.item) { configure(item, path.item) }
        }
    }

    // MARK: - FileView

    func apply(_ update: PaneModel.Update) {
        switch update {
        case .replaced(let transition):
            endRenaming()
            layout.iconSize = model.settings.iconSize
            isSyncing = true
            collection.reloadData()
            isSyncing = false
            collection.layoutSubtreeIfNeeded()
            syncSelection(scrolling: false)
            scroll.scroll(toOffset: model.restoredScroll)
            scroll.playNavigation(transition)
        case .changed(let removed, let inserted, let refreshed):
            endRenaming()
            isSyncing = true
            if !removed.isEmpty || !inserted.isEmpty {
                NSAnimationContext.fluid(0.28) { _ in
                    collection.animator().performBatchUpdates {
                        collection.deleteItems(at: Set(removed.map { IndexPath(item: $0, section: 0) }))
                        collection.insertItems(at: Set(inserted.map { IndexPath(item: $0, section: 0) }))
                    }
                }
            }
            for index in refreshed {
                if let item = collection.item(at: IndexPath(item: index, section: 0)) as? GridItem { configure(item, index) }
            }
            isSyncing = false
            syncSelection(scrolling: false)
        case .decorations, .highlights:
            for path in collection.indexPathsForVisibleItems() where model.rows.indices.contains(path.item) {
                if let item = collection.item(at: path) as? GridItem { configure(item, path.item) }
            }
        }
    }

    func syncSelection(scrolling: Bool) {
        let wanted = Set(model.selection.compactMap { model.indexes[$0] }.map { IndexPath(item: $0, section: 0) })
        if collection.selectionIndexPaths != wanted {
            isSyncing = true
            collection.selectionIndexPaths = wanted
            isSyncing = false
        }
        if scrolling, let first = wanted.min(), let frame = layout.frame(at: first.item) { collection.scrollToVisible(frame.insetBy(dx: 0, dy: -8)) }
    }

    func focus() { view.window?.makeFirstResponder(collection) }

    func setActive(_ isActive: Bool) {
        for item in collection.visibleItems() { (item as? GridItem)?.isPaneActive = isActive }
    }

    private func gridItem(_ path: String) -> GridItem? {
        model.indexes[path].flatMap { collection.item(at: IndexPath(item: $0, section: 0)) as? GridItem }
    }

    func iconFrameOnScreen(of path: String) -> NSRect? {
        guard let item = gridItem(path), let window = view.window else { return nil }
        return window.convertToScreen(item.imageFrameInWindow)
    }

    func iconImage(of path: String) -> NSImage? { gridItem(path)?.shownImage }

    private func configure(_ cell: GridItem, _ index: Int) {
        let item = model.rows[index].item
        cell.isPaneActive = pane.isActive
        cell.configure(item, size: layout.iconSize, model: model, isCut: FileClipboard.shared.isCut(item.path))
    }

    // MARK: - Renommer

    func beginRenaming(_ path: String) {
        endRenaming()
        syncSelection(scrolling: true)
        collection.layoutSubtreeIfNeeded()
        guard let index = model.indexes[path], let cell = gridItem(path) else { return }
        let item = model.rows[index].item
        let field = RenameField(item: item, alignment: .center) { [weak self] exit in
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
        collection.addSubview(field)
        let label = cell.labelFrame(in: collection)
        field.frame = NSRect(x: cell.view.frame.minX + 2, y: label.minY - 2, width: cell.view.frame.width - 4, height: 38)
        field.start(selectingWholeName: item.isFolder)
    }

    private func endRenaming() {
        renameField?.removeFromSuperview()
        renameField = nil
    }
}

extension GridViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { model.rows.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.cellID, for: indexPath)
        if let cell = item as? GridItem, model.rows.indices.contains(indexPath.item) { configure(cell, indexPath.item) }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { readSelection() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { readSelection() }

    private func readSelection() {
        guard !isSyncing else { return }
        model.selection = Set(collection.selectionIndexPaths.compactMap { model.rows.indices.contains($0.item) ? model.rows[$0.item].item.path : nil })
        pane.selectionDidChange()
    }

    // MARK: Glisser-déposer

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        model.rows.indices.contains(indexPath.item) ? model.rows[indexPath.item].item.url as NSURL : nil
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        pane.dragWillBegin(session)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        pane.dragDidEnd(session, operation: operation)
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: any NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let point = collection.convert(info.draggingLocation, from: nil)
        if let path = collection.indexPathForItem(at: point), model.rows.indices.contains(path.item), model.rows[path.item].item.isFolder {
            let folder = model.rows[path.item].item.path
            let operation = DropLogic.operation(for: info, into: folder)
            if operation != [] {
                proposedIndexPath.pointee = path as NSIndexPath
                dropOperation.pointee = .on
                pane.springLoad(folder)
                highlight(path.item)
                return operation
            }
        }
        pane.springLoad(nil)
        highlight(nil)
        guard model.scope == .here else { return [] }
        dropOperation.pointee = .before
        return DropLogic.operation(for: info, into: model.path)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        pane.springLoad(nil)
        highlight(nil)
        let target = dropOperation == .on && model.rows.indices.contains(indexPath.item) ? model.rows[indexPath.item].item.path : model.path
        return DropLogic.perform(info, into: target) { [weak self] results in
            if target == self?.model.path { self?.model.reveal(results) }
        }
    }

    private func highlight(_ index: Int?) {
        for path in collection.indexPathsForVisibleItems() {
            (collection.item(at: path) as? GridItem)?.isDropTarget = path.item == index
        }
    }
}

// MARK: - Disposition

/// Grille régulière calculée directement : la position d'une case est une simple division,
/// donc 50 000 éléments coûtent autant que 50.
final class GridLayout: NSCollectionViewLayout {
    var iconSize: CGFloat = 88
    private var columns = 1
    private var cell = NSSize.zero
    private var spacing: CGFloat = 0
    private let margin: CGFloat = 14
    private var count = 0

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        cell = NSSize(width: max(96, iconSize + 28), height: iconSize + 54)
        let width = max(1, collectionView.bounds.width - margin * 2)
        columns = max(1, Int(width / (cell.width + 4)))
        // Peu d'éléments : on les laisse groupés à gauche plutôt que de les disperser.
        spacing = count < columns ? 8 : max(0, (width - CGFloat(columns) * cell.width) / CGFloat(max(1, columns)))
    }

    override var collectionViewContentSize: NSSize {
        let rows = (count + columns - 1) / columns
        return NSSize(width: collectionView?.bounds.width ?? 0, height: margin * 2 + CGFloat(rows) * (cell.height + 6))
    }

    func frame(at index: Int) -> NSRect? {
        guard index >= 0, index < count else { return nil }
        let column = index % columns, row = index / columns
        return NSRect(x: margin + spacing / 2 + CGFloat(column) * (cell.width + spacing), y: margin / 2 + CGFloat(row) * (cell.height + 6), width: cell.width, height: cell.height)
    }

    func nearestIndex(to point: NSPoint) -> Int? {
        guard count > 0 else { return nil }
        let row = max(0, Int((point.y - margin / 2) / (cell.height + 6)))
        let column = min(columns - 1, max(0, Int((point.x - margin) / (cell.width + spacing))))
        return min(count - 1, row * columns + column)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0 else { return [] }
        let first = max(0, Int((rect.minY - margin) / (cell.height + 6)) - 1) * columns
        let last = min(count, (Int(rect.maxY / (cell.height + 6)) + 2) * columns)
        guard first < last else { return [] }
        return (first..<last).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let frame = frame(at: indexPath.item) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frame
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }
}

// MARK: - Case

final class GridItem: NSCollectionViewItem {
    private let plate = NSView()
    private let picture = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let gitDot = NSView()
    private let tagDot = NSView()
    private var item: FileItem?
    private var thumbnail: ThumbnailStore.Token?
    var iconSize: CGFloat = 88 { didSet { if iconSize != oldValue { view.needsLayout = true } } }
    var isPaneActive = true { didSet { refreshPlate() } }
    var isDropTarget = false { didSet { if isDropTarget != oldValue { refreshPlate() } } }
    override var isSelected: Bool { didSet { refreshPlate() } }

    override func loadView() {
        let root = GridItemView()
        root.onLayout = { [weak self] in self?.place() }
        root.onAppearance = { [weak self] in self?.refreshPlate() }
        view = root
        for subview in [plate, gitDot, tagDot] {
            subview.wantsLayer = true
        }
        plate.layer?.cornerRadius = 12
        plate.layer?.cornerCurve = .continuous
        gitDot.layer?.cornerRadius = 3.5
        tagDot.layer?.cornerRadius = 4
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.unregisterDraggedTypes()
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.isSelectable = false
        label.cell?.truncatesLastVisibleLine = true
        for subview in [plate, picture, label, gitDot, tagDot] as [NSView] { root.addSubview(subview) }
        imageView = picture
        textField = label
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnail?.cancel()
        thumbnail = nil
        item = nil
        isDropTarget = false
    }

    func configure(_ item: FileItem, size: CGFloat, model: PaneModel, isCut: Bool) {
        let isSame = self.item == item && iconSize == size
        self.item = item
        iconSize = size
        let title = NSMutableAttributedString(attributedString: NameCell.title(
            item, highlights: model.highlights[item.path] ?? [], font: .systemFont(ofSize: 12), alignment: .center
        ))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        style.lineBreakStrategy = []
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        label.attributedStringValue = title
        measuredWidth = -1
        label.toolTip = item.displayName
        view.alphaValue = isCut ? 0.4 : (item.isHidden ? 0.55 : 1)
        tagDot.isHidden = item.label == 0
        tagDot.layer?.backgroundColor = Theme.labelColors[Int(item.label)].cgColor
        let state = model.git?.states[item.path]
        gitDot.isHidden = state == nil
        gitDot.layer?.backgroundColor = (state == .untracked || state == .added ? NSColor.systemGreen : .systemOrange).cgColor
        gitDot.toolTip = state?.title
        view.needsLayout = true
        if isSame, picture.image != nil { return }

        thumbnail?.cancel()
        let pixels = size <= 96 ? CGFloat(96) : (size <= 160 ? 160 : 256)
        if TypeCatalog.info(for: item).hasVisualPreview, let known = ThumbnailStore.shared.cached(item, size: pixels) {
            show(known, isPreview: true)
            return
        }
        show(IconStore.shared.icon(for: item, size: pixels), isPreview: false)
        IconStore.shared.refine(item, size: pixels) { [weak self] image in
            if self?.item?.path == item.path { self?.show(image, isPreview: false) }
        }
        // En grille, un document aussi gagne à montrer sa première page.
        guard item.kind == .file, item.size > 0 else { return }
        thumbnail = ThumbnailStore.shared.request(item, size: pixels) { [weak self] image in
            if self?.item?.path == item.path { self?.show(image, isPreview: true) }
        }
    }

    private func show(_ image: NSImage, isPreview: Bool) {
        picture.image = image
        isPreviewShown = isPreview
        view.needsLayout = true
    }
    private var isPreviewShown = false
    private var measuredWidth: CGFloat = -1
    private var labelHeight: CGFloat = 16

    private func place() {
        let bounds = view.bounds
        let area = NSRect(x: (bounds.width - iconSize) / 2, y: 8, width: iconSize, height: iconSize)
        var frame = area
        if isPreviewShown {
            // La vignette épouse les proportions de l'image, pour que l'arrondi tombe juste.
            let fitted = (picture.image?.size ?? .zero).fitted(in: iconSize)
            frame = NSRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
        }
        picture.frame = frame
        picture.layer?.cornerRadius = isPreviewShown ? min(6, iconSize * 0.05) : 0
        picture.layer?.masksToBounds = isPreviewShown
        picture.layer?.borderWidth = isPreviewShown ? 0.5 : 0
        let labelY = area.maxY + 7
        let labelWidth = bounds.width - 10
        if measuredWidth != labelWidth {
            measuredWidth = labelWidth
            let size = label.attributedStringValue.boundingRect(with: NSSize(width: labelWidth - 4, height: 100), options: .usesLineFragmentOrigin)
            labelHeight = size.height > 20 ? 32 : 16
        }
        label.frame = NSRect(x: 5, y: labelY, width: labelWidth, height: labelHeight)
        plate.frame = NSRect(x: 1, y: 1, width: bounds.width - 2, height: label.frame.maxY + 6)
        tagDot.frame = NSRect(x: bounds.maxX - 17, y: 9, width: 8, height: 8)
        gitDot.frame = NSRect(x: 9, y: 9, width: 7, height: 7)
    }

    private func refreshPlate() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = isDropTarget
                ? .controlAccentColor.withAlphaComponent(0.3)
                : (isSelected ? Theme.selection(isActive: isPaneActive && (view.window?.isKeyWindow ?? true)) : .clear)
            plate.layer?.backgroundColor = color.cgColor
            plate.layer?.borderWidth = isDropTarget ? 1.5 : 0
            plate.layer?.borderColor = NSColor.controlAccentColor.cgColor
            picture.layer?.borderColor = Theme.hairline.cgColor
        }
    }

    var shownImage: NSImage? { picture.image }
    var imageFrameInWindow: NSRect { view.convert(picture.frame, to: nil) }
    func labelFrame(in other: NSView) -> NSRect { view.convert(label.frame, to: other) }
}

private final class GridItemView: NSView {
    var onLayout: (() -> Void)?
    var onAppearance: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }
}

final class FileCollectionView: NSCollectionView {
    weak var pane: PaneController?

    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.becomeActive() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        pane?.becomeActive()
        window?.makeFirstResponder(self)
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, let pane, let path, pane.model.rows.indices.contains(path.item) {
            pane.open(pane.model.rows[path.item].item, inNewTab: event.modifierFlags.contains(.command))
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pane else { return nil }
        pane.becomeActive()
        window?.makeFirstResponder(self)
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), pane.model.rows.indices.contains(path.item) else {
            pane.model.selection = []
            pane.content?.syncSelection(scrolling: false)
            return pane.contextMenu(onBackground: true)
        }
        let target = pane.model.rows[path.item].item.path
        if !pane.model.selection.contains(target) {
            pane.model.selection = [target]
            pane.content?.syncSelection(scrolling: false)
            pane.selectionDidChange()
        }
        return pane.contextMenu(onBackground: false)
    }
}
