import AppKit
import FoldCore

/// La palette (⌘K) : un champ qui mène à tout dossier, tout fichier et toute commande.
/// Commencer par `/` ou `~` en fait une barre d'adresse avec complétion.
final class PaletteController: NSObject {
    private unowned let host: MainWindowController
    private var panel: PalettePanel?
    private let field = NSTextField()
    private let table = PaletteTable()
    private let scroll = NSScrollView()
    private let glass = NSGlassEffectView()
    private let body = FlippedView()
    private let line = NSBox()

    private enum Row { case title(String), entry(PaletteEntry) }
    private var rows: [Row] = []
    private var commands: [PaletteSource.Command] = []
    private var searchTask: Task<Void, Never>?
    private var searchFlag: CancelFlag?
    private var isClosing = false

    private static let width: CGFloat = 620
    private static let fieldHeight: CGFloat = 56
    private static let maximumList: CGFloat = 380

    init(host: MainWindowController) {
        self.host = host
        super.init()
    }

    // MARK: - Ouvrir, fermer

    func show(text: String) {
        guard let window = host.window else { return }
        if panel != nil {
            // ⌘K alors qu'elle est ouverte : on la referme.
            if text.isEmpty { close() } else { setText(text) }
            return
        }
        // Avant l'ouverture : les commandes se valident auprès du panneau de fichiers, pas de la palette.
        commands = PaletteSource.commands(for: host)

        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width + 60, height: Self.fieldHeight + Self.maximumList + 70),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.controller = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = window.appearance
        build(in: panel)
        self.panel = panel

        let frame = window.frame
        panel.setFrameOrigin(NSPoint(
            x: (frame.midX - panel.frame.width / 2).rounded(),
            y: (frame.maxY - max(60, frame.height * 0.14) - panel.frame.height + 30).rounded()
        ))
        window.addChildWindow(panel, ordered: .above)
        setText(text)
        #if DEBUG
        if DebugHarness.isRunning, !NSApp.isActive { panel.orderFront(nil) } else { panel.makeKeyAndOrderFront(nil) }
        #else
        panel.makeKeyAndOrderFront(nil)
        #endif
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: text.utf16.count, length: 0)
        appear()
        Task {
            await PaletteSource.loadApplications()
            if self.panel === panel, !field.stringValue.isEmpty { refresh() }
        }
    }

    func close() {
        guard let panel, !isClosing else { return }
        isClosing = true
        stopSearch()
        let parent = panel.parent
        NSAnimationContext.fluid(0.12) { _ in panel.animator().alphaValue = 0 } completion: { [weak self] in
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self?.panel = nil
            self?.isClosing = false
        }
        parent?.makeKey()
    }

    private func appear() {
        guard let panel, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        panel.alphaValue = 0
        NSAnimationContext.fluid(0.14) { _ in panel.animator().alphaValue = 1 }
        guard let layer = glass.layer else { return }
        let bounds = glass.bounds
        var start = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        start = CATransform3DScale(start, 0.97, 0.97, 1)
        start = CATransform3DTranslate(start, -bounds.midX, -bounds.midY, 0)
        let zoom = CABasicAnimation(keyPath: "transform")
        zoom.fromValue = start
        zoom.toValue = CATransform3DIdentity
        zoom.duration = 0.22
        zoom.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        layer.add(zoom, forKey: "zoom")
    }

    private func build(in panel: PalettePanel) {
        let root = FlippedView(frame: NSRect(origin: .zero, size: panel.frame.size))
        root.wantsLayer = true
        panel.contentView = root
        glass.cornerRadius = 24
        glass.contentView = body
        glass.wantsLayer = true
        glass.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 24
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            return shadow
        }()
        root.addSubview(glass)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 19, weight: .regular)
        field.placeholderString = "Un dossier, un fichier, une commande…"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        let glyph = NSImageView(image: .symbol("magnifyingglass", size: 17, weight: .medium))
        glyph.contentTintColor = .secondaryLabelColor
        glyph.frame = NSRect(x: 20, y: 18, width: 20, height: 20)
        field.frame = NSRect(x: 48, y: 16, width: Self.width - 68, height: 25)
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.hairline
        line.frame = NSRect(x: 0, y: Self.fieldHeight, width: Self.width, height: 1)

        table.controller = self
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        if table.tableColumns.isEmpty { table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))) }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 8, right: 0)
        for view in [glyph, field, line, scroll] as [NSView] { body.addSubview(view) }
        fit(animated: false)
    }

    // MARK: - Chercher

    private func setText(_ text: String) {
        field.stringValue = text
        refresh()
    }

    private func stopSearch() {
        searchTask?.cancel()
        searchFlag?.raise()
    }

    fileprivate func refresh() {
        stopSearch()
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        let model = host.workspace.activePane.model
        if PathCompletion.looksLikePath(text) {
            let folder = model.path
            searchTask = Task {
                let found = await Disk.run { PaletteSource.completions(text, relativeTo: folder) }
                guard !Task.isCancelled else { return }
                let sections = PaletteSource.section(path: text, exact: found.exact, items: found.items)
                display(sections.isEmpty ? [PaletteSection(title: "Rien à ce chemin", entries: [])] : sections)
            }
            return
        }
        let sections = text.isEmpty ? PaletteSource.start(currentPath: model.path) : PaletteSource.matches(text, model: model, commands: commands)
        display(sections)
        guard text.count >= 2 else { return }
        let known = Set(sections.flatMap(\.entries).compactMap(\.path))
        let flag = CancelFlag()
        searchFlag = flag
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            let items = await Disk.run { PaletteSource.everywhere(text, excluding: known, isCancelled: { flag.isRaised }) }
            guard !Task.isCancelled else { return }
            if items.isEmpty {
                if sections.isEmpty { display([PaletteSection(title: "Aucun résultat", entries: [])]) }
                return
            }
            display(sections + [PaletteSource.section(everywhere: items, query: text)], keepsSelection: true)
        }
    }

    private func display(_ sections: [PaletteSection], keepsSelection: Bool = false) {
        let selected = keepsSelection ? table.selectedRow : -1
        let offset = keepsSelection ? scroll.contentView.bounds.minY - scroll.topOffset : 0
        rows = sections.flatMap { section in [.title(section.title)] + section.entries.map { .entry($0) } }
        table.reloadData()
        fit(animated: true)
        select(selected >= 0 ? selected : rows.firstIndex(where: isEntry))
        scroll.scroll(toOffset: offset)
    }

    private func isEntry(_ row: Row) -> Bool { if case .entry = row { true } else { false } }

    /// La palette n'est jamais plus haute que ce qu'elle a à montrer.
    private func fit(animated: Bool) {
        let content = rows.indices.reduce(CGFloat(0)) { $0 + height(of: $1) }
        let list = rows.isEmpty ? 0 : min(Self.maximumList, content + 14)
        let frame = NSRect(x: 30, y: 30, width: Self.width, height: Self.fieldHeight + list)
        line.isHidden = rows.isEmpty
        scroll.frame = NSRect(x: 0, y: Self.fieldHeight + 1, width: Self.width, height: max(0, list - 1))
        table.sizeLastColumnToFit()
        if animated, panel?.isVisible == true, glass.frame.width > 0 {
            NSAnimationContext.fluid(0.16) { _ in glass.animator().frame = frame }
        } else {
            glass.frame = frame
        }
        body.frame = NSRect(origin: .zero, size: frame.size)
    }

    // MARK: - Choisir

    private func select(_ row: Int?) {
        guard let row, rows.indices.contains(row), isEntry(rows[row]) else { return table.deselectAll(nil) }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        // Remonter jusqu'au titre de la section quand on est sur sa première ligne.
        if row > 0, !isEntry(rows[row - 1]) { table.scrollRowToVisible(row - 1) }
        table.scrollRowToVisible(row)
    }

    private func move(_ offset: Int) {
        let choices = rows.indices.filter { isEntry(rows[$0]) }
        guard !choices.isEmpty else { return }
        let position = choices.firstIndex(of: table.selectedRow) ?? (offset > 0 ? -1 : 0)
        select(choices[(position + offset + choices.count) % choices.count])
    }

    private var selectedEntry: PaletteEntry? {
        guard rows.indices.contains(table.selectedRow), case .entry(let entry) = rows[table.selectedRow] else { return nil }
        return entry
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow), isEntry(rows[table.clickedRow]) else { return }
        select(table.clickedRow)
        run(NSApp.currentEvent?.modifierFlags ?? [])
    }

    fileprivate func run(_ modifiers: NSEvent.ModifierFlags) {
        guard let entry = selectedEntry else { return NSSound.beep() }
        let pane = host.workspace.activePane
        let isNewTab = modifiers.contains(.command)
        close()
        switch entry.action {
        case .folder(let path):
            if modifiers.contains(.option) {
                pane.open(path: DirectoryReader.folder(showing: path), select: [path])
            } else {
                pane.open(path: path, inNewTab: isNewTab)
            }
            host.workspace.activePane.focus()
        case .file(let path):
            // Un fichier se montre dans son dossier ; il ne s'ouvre pas par surprise.
            pane.open(path: DirectoryReader.folder(showing: path), inNewTab: isNewTab, select: [path])
            host.workspace.activePane.focus()
        case .application(let path):
            if modifiers.contains(.option) {
                pane.open(path: DirectoryReader.folder(showing: path), select: [path])
                host.workspace.activePane.focus()
            } else {
                NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: NSWorkspace.OpenConfiguration())
            }
        case .command(let item, let target):
            pane.focus()
            // Au tour suivant : la fenêtre a repris le clavier.
            DispatchQueue.main.async {
                if let action = item.action { NSApp.sendAction(action, to: target, from: item) }
            }
        }
    }

    private func complete() {
        guard let completion = selectedEntry?.completion else { return move(1) }
        setText(completion)
        field.currentEditor()?.selectedRange = NSRange(location: completion.utf16.count, length: 0)
    }
}

extension PaletteController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            run(NSApp.currentEvent?.modifierFlags ?? [])
        case #selector(NSResponder.cancelOperation(_:)): close()
        case #selector(NSResponder.insertTab(_:)): complete()
        case #selector(NSResponder.insertBacktab(_:)): move(-1)
        default: return false
        }
        return true
    }
}

extension PaletteController: NSTableViewDataSource, NSTableViewDelegate {
    fileprivate func height(of row: Int) -> CGFloat { isEntry(rows[row]) ? 34 : (row == 0 ? 24 : 30) }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: row) }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .title(let title): PaletteTitle(title)
        case .entry(let entry): PaletteCell(entry)
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class PalettePanel: NSPanel {
    weak var controller: PaletteController?
    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        // Cliquer ailleurs la referme.
        controller?.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.specialKey == .carriageReturn {
            controller?.run(event.modifierFlags)
            return true
        }
        if event.charactersIgnoringModifiers == "k", event.modifierFlags.contains(.command) {
            controller?.close()
            return true
        }
        return handleTextEditingKey(event) || super.performKeyEquivalent(with: event)
    }
}

private final class PaletteTable: NSTableView {
    weak var controller: PaletteController?
    override var acceptsFirstResponder: Bool { false }
}

private final class PaletteRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0.5), xRadius: 9, yRadius: 9).fill()
    }
}

private final class PaletteTitle: NSTableCellView {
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
        label.frame = NSRect(x: 20, y: 4, width: bounds.width - 40, height: 14)
    }
}

private final class PaletteCell: NSTableCellView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")

    init(_ entry: PaletteEntry) {
        super.init(frame: .zero)
        let text = NSMutableAttributedString(string: entry.title, attributes: [.font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: NSColor.labelColor])
        for range in entry.highlights where range.location + range.length <= text.length {
            text.addAttribute(.font, value: NSFont.systemFont(ofSize: 13.5, weight: .bold), range: range)
        }
        title.attributedStringValue = text
        title.lineBreakMode = .byTruncatingMiddle
        detail.stringValue = entry.detail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .tertiaryLabelColor
        detail.lineBreakMode = .byTruncatingHead
        shortcut.stringValue = entry.shortcut
        shortcut.font = .systemFont(ofSize: 12, weight: .medium)
        shortcut.textColor = .secondaryLabelColor
        icon.image = entry.icon ?? entry.path.map(Self.icon)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        for field in [title, detail, shortcut] { field.cell?.usesSingleLineMode = true }
        for view in [icon, title, detail, shortcut] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func icon(_ path: String) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }

    override func layout() {
        super.layout()
        let middle = bounds.midY
        icon.frame = NSRect(x: 20, y: middle - 10, width: 20, height: 20)
        var right = bounds.width - 22
        if !shortcut.stringValue.isEmpty {
            let width = shortcut.fullWidth
            right -= width
            shortcut.frame = NSRect(x: right, y: middle - 8, width: width, height: 16)
            right -= 12
        }
        let titleWidth = min(title.fullWidth, right - 50)
        title.frame = NSRect(x: 50, y: middle - 9, width: titleWidth, height: 18)
        let left = 50 + titleWidth + 8
        let detailWidth = min(detail.fullWidth, max(0, right - left))
        detail.isHidden = detail.stringValue.isEmpty || detailWidth < min(30, detail.fullWidth)
        detail.frame = NSRect(x: left, y: middle - 8, width: detailWidth, height: 16)
    }
}
