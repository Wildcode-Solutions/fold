import AppKit
import FoldCore

/// Barre d'onglets. N'existe que s'il y a au moins deux onglets.
final class TabBarView: NSView {
    private unowned let workspace: WorkspaceController
    private var views: [UUID: TabView] = [:]
    private let add = IconButton(symbol: "plus", label: "Nouvel onglet (⌘T)", target: nil, action: #selector(MainWindowController.newTab(_:)))

    init(workspace: WorkspaceController) {
        self.workspace = workspace
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        addSubview(add)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
    }

    func reload(animated: Bool) {
        let alive = Set(workspace.tabs.map(\.id))
        for (id, view) in views where !alive.contains(id) {
            view.removeFromSuperview()
            views[id] = nil
        }
        for (index, tab) in workspace.tabs.enumerated() where views[tab.id] == nil {
            let view = TabView(tab: tab, workspace: workspace)
            view.frame = slot(index)
            view.alphaValue = animated ? 0 : 1
            views[tab.id] = view
            addSubview(view)
        }
        refreshTitles()
        if animated { NSAnimationContext.fluid(0.25) { _ in place(animated: true) } } else { place(animated: false) }
    }

    func refreshTitles() {
        for (index, tab) in workspace.tabs.enumerated() {
            views[tab.id]?.update(title: tab.title, isActive: index == workspace.activeTab)
        }
    }

    private var start: CGFloat { 12 + trafficLightInset() }

    private var tabWidth: CGFloat {
        let count = CGFloat(max(1, workspace.tabs.count))
        return min(230, max(60, (bounds.width - start - 48) / count - 4))
    }

    fileprivate func slot(_ index: Int) -> NSRect {
        NSRect(x: start + CGFloat(index) * (tabWidth + 4), y: 11, width: tabWidth, height: 30)
    }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    fileprivate func place(animated: Bool, except dragged: TabView? = nil) {
        for (index, tab) in workspace.tabs.enumerated() {
            guard let view = views[tab.id], view !== dragged else { continue }
            if animated {
                view.animator().frame = slot(index)
                view.animator().alphaValue = 1
            } else {
                view.frame = slot(index)
                view.alphaValue = 1
            }
        }
        let end = slot(workspace.tabs.count)
        add.frame = NSRect(x: end.minX, y: 12, width: 28, height: 28)
    }

    /// Emplacement le plus proche d'une position, pour réordonner en glissant.
    fileprivate func index(at x: CGFloat) -> Int {
        min(workspace.tabs.count - 1, max(0, Int((x - start) / (tabWidth + 4))))
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

private final class TabView: NSView {
    private let tab: Tab
    private unowned let workspace: WorkspaceController
    private let label = NSTextField(labelWithString: "")
    private let close = IconButton(symbol: "xmark", label: "Fermer l’onglet", target: nil, action: nil)
    private var isActive = false { didSet { if isActive != oldValue { refresh() } } }
    private var isHovered = false { didSet { refresh() } }
    private var isTargeted = false { didSet { if isTargeted != oldValue { refresh() } } }
    private var grab: CGFloat?
    private var isDragging = false
    private var springTask: Task<Void, Never>?

    init(tab: Tab, workspace: WorkspaceController) {
        self.tab = tab
        self.workspace = workspace
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.usesSingleLineMode = true
        close.image = .symbol("xmark", size: 8.5, weight: .bold, label: "Fermer l’onglet")
        close.target = self
        close.action = #selector(closeTab)
        addSubview(label)
        addSubview(close)
        registerForDraggedTypes(DropLogic.types)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var index: Int { workspace.tabs.firstIndex { $0 === tab } ?? 0 }

    func update(title: String, isActive: Bool) {
        label.stringValue = title
        toolTip = tab.panes.map { PathTools.abbreviated($0.model.path) }.joined(separator: "\n")
        setAccessibilityLabel(title)
        setAccessibilityValue(isActive ? 1 : 0)
        self.isActive = isActive
        refresh()
    }

    private func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = isTargeted ? .controlAccentColor.withAlphaComponent(0.3)
                : isActive ? .labelColor.withAlphaComponent(0.1)
                : isHovered ? .labelColor.withAlphaComponent(0.05) : .clear
            layer?.backgroundColor = color.cgColor
        }
        label.font = .systemFont(ofSize: 12, weight: isActive ? .semibold : .regular)
        label.textColor = isActive ? .labelColor : .secondaryLabelColor
        close.isHidden = !isHovered
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func layout() {
        super.layout()
        close.frame = NSRect(x: 5, y: (bounds.height - 20) / 2, width: 20, height: 20)
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 26, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 52), height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    @objc private func closeTab() { workspace.closeTab(at: index) }

    // MARK: Choisir, fermer, réordonner

    override func mouseDown(with event: NSEvent) {
        workspace.selectTab(index)
        grab = convert(event.locationInWindow, from: nil).x
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab, let bar = superview as? TabBarView else { return }
        let x = bar.convert(event.locationInWindow, from: nil).x - grab
        if !isDragging, abs(x - frame.minX) < 4 { return }
        isDragging = true
        layer?.zPosition = 1
        frame.origin.x = x
        let target = bar.index(at: frame.midX)
        if target != index {
            workspace.moveTab(from: index, to: target)
            NSAnimationContext.fluid(0.2) { _ in bar.place(animated: true, except: self) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        grab = nil
        guard isDragging, let bar = superview as? TabBarView else { return }
        isDragging = false
        layer?.zPosition = 0
        NSAnimationContext.fluid(0.2) { _ in animator().frame = bar.slot(index) }
    }

    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.add("Fermer l’onglet", #selector(closeTab), self)
        menu.add("Fermer les autres onglets", #selector(closeOthers), self)
        return menu
    }

    @objc private func closeOthers() { workspace.closeOtherTabs(than: index) }

    // MARK: Déposer sur un onglet

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        springTask?.cancel()
        springTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            workspace.selectTab(index)
        }
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = DropLogic.operation(for: sender, into: tab.active.model.path)
        isTargeted = operation != []
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        springTask?.cancel()
        isTargeted = false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        springTask?.cancel()
        isTargeted = false
        let pane = tab.active
        return DropLogic.perform(sender, into: pane.model.path) { pane.model.reveal($0) }
    }
}

extension NSView {
    /// Décalage à prévoir si les boutons de la fenêtre empiètent sur cette vue.
    func trafficLightInset() -> CGFloat {
        guard let window, !window.styleMask.contains(.fullScreen), let zoom = window.standardWindowButton(.zoomButton), let host = zoom.superview else { return 0 }
        let buttons = host.convert(zoom.frame, to: nil), mine = convert(bounds, to: nil)
        guard mine.minX < buttons.maxX, mine.maxY > buttons.minY, mine.minY < buttons.maxY else { return 0 }
        return buttons.maxX - mine.minX + 6
    }
}
