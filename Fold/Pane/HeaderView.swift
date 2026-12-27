import AppKit
import FoldCore

/// Bouton d'icône sans bordure, qui ne se révèle qu'au survol.
final class IconButton: NSButton {
    private var isHovered = false { didSet { needsDisplay = true } }
    var isOn = false { didSet { refreshTint() } }
    /// Menu affiché au clic long ou au clic droit.
    var menuProvider: (() -> NSMenu?)?

    init(symbol: String, label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        image = .symbol(symbol, size: 14, weight: .medium, label: label)
        isBordered = false
        imagePosition = .imageOnly
        toolTip = label
        self.target = target
        self.action = action
        refusesFirstResponder = true
        setAccessibilityLabel(label)
        refreshTint()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool { didSet { refreshTint() } }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    func setSymbol(_ name: String, label: String) {
        image = .symbol(name, size: 14, weight: .medium, label: label)
        toolTip = label
        setAccessibilityLabel(label)
    }

    private func refreshTint() {
        contentTintColor = isOn ? .controlAccentColor : (isEnabled ? .secondaryLabelColor : .quaternaryLabelColor)
    }

    override func draw(_ dirtyRect: NSRect) {
        if (isHovered || isHighlighted) && isEnabled {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, let menu = menuProvider?() else { return super.rightMouseDown(with: event) }
        popUp(menu)
    }

    func popUp(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 6 : -6), in: self)
    }
}

/// En-tête d'un panneau : reculer, avancer, chemin, puis trois boutons. Rien d'autre.
final class HeaderView: NSView {
    private unowned let pane: PaneController
    let breadcrumb: BreadcrumbView
    private let back: IconButton
    private let forward: IconButton
    private let sidebar: IconButton
    private let search: IconButton
    private let display: IconButton
    private let inspector: IconButton
    private let branch = NSButton()
    private let line = NSBox()

    /// Affiche le bouton de barre latérale quand celle-ci est repliée.
    var showsSidebarButton = false { didSet { if oldValue != showsSidebarButton { needsLayout = true } } }
    var showsInspectorButton = true { didSet { if oldValue != showsInspectorButton { needsLayout = true } } }

    init(pane: PaneController) {
        self.pane = pane
        breadcrumb = BreadcrumbView(pane: pane)
        back = IconButton(symbol: "chevron.left", label: "Précédent", target: pane, action: #selector(PaneController.goBack))
        forward = IconButton(symbol: "chevron.right", label: "Suivant", target: pane, action: #selector(PaneController.goForward))
        sidebar = IconButton(symbol: "sidebar.left", label: "Afficher la barre latérale", target: nil, action: #selector(MainWindowController.toggleSidebar(_:)))
        search = IconButton(symbol: "magnifyingglass", label: "Rechercher (⌘F)", target: pane, action: #selector(PaneController.find(_:)))
        display = IconButton(symbol: "list.bullet", label: "Affichage", target: nil, action: nil)
        inspector = IconButton(symbol: "sidebar.right", label: "Aperçu et infos (⌘I)", target: nil, action: #selector(MainWindowController.toggleInspector(_:)))
        super.init(frame: .zero)

        back.menuProvider = { [weak pane] in pane?.historyMenu(backward: true) }
        forward.menuProvider = { [weak pane] in pane?.historyMenu(backward: false) }
        display.target = self
        display.action = #selector(showDisplayMenu)

        branch.isBordered = false
        branch.font = .systemFont(ofSize: 11.5, weight: .medium)
        branch.contentTintColor = .tertiaryLabelColor
        branch.image = .symbol("arrow.triangle.branch", size: 10, weight: .semibold)
        branch.imagePosition = .imageLeading
        branch.refusesFirstResponder = true
        branch.isHidden = true
        branch.target = self
        branch.action = #selector(showBranchMenu)

        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.hairline
        line.alphaValue = 0
        for view in [breadcrumb, back, forward, sidebar, search, display, inspector, branch, line] as [NSView] { addSubview(view) }
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    func refresh() {
        let model = pane.model
        back.isEnabled = model.canGoBack
        forward.isEnabled = model.canGoForward
        breadcrumb.path = model.path
        display.setSymbol(model.settings.mode.symbol, label: "Affichage")
        if let git = model.git, !git.branch.isEmpty {
            branch.isHidden = false
            var title = " " + git.branch
            if git.changeCount > 0 { title += "  •\(git.changeCount)" }
            branch.title = title
            var tip = "Branche « \(git.branch) »"
            if git.changeCount > 0 { tip += "\n" + Formatting.count(git.changeCount, "fichier modifié", "fichiers modifiés") }
            if git.ahead > 0 { tip += "\n\(Formatting.count(git.ahead, "commit", "commits")) à envoyer" }
            if git.behind > 0 { tip += "\n\(Formatting.count(git.behind, "commit", "commits")) à récupérer" }
            branch.toolTip = tip
        } else {
            branch.isHidden = true
        }
        needsLayout = true
    }

    /// Filet sous l'en-tête, visible seulement quand la liste a défilé dessous.
    func setScrolled(_ isScrolled: Bool) {
        let target: CGFloat = isScrolled ? 1 : 0
        guard line.alphaValue != target else { return }
        NSAnimationContext.fluid(0.15) { _ in line.animator().alphaValue = target }
    }

    override func layout() {
        super.layout()
        let middle = min(bounds.height, Theme.headerHeight) / 2
        func place(_ view: NSView, x: CGFloat, width: CGFloat = 28, height: CGFloat = 28) {
            view.frame = NSRect(x: x, y: (middle - height / 2).rounded(), width: width, height: height)
        }
        var left = 12 + trafficLightInset()
        sidebar.isHidden = !showsSidebarButton
        if showsSidebarButton {
            place(sidebar, x: left)
            left += 34
        }
        place(back, x: left)
        place(forward, x: left + 27)
        left += 64

        var right = bounds.width - 12
        inspector.isHidden = !showsInspectorButton
        if showsInspectorButton {
            right -= 28
            place(inspector, x: right)
            right -= 2
        }
        right -= 28
        place(display, x: right)
        right -= 30
        place(search, x: right)
        right -= 8

        let available = right - left
        let wantsBranch = !branch.isHidden
        let branchWidth = wantsBranch ? min(branch.intrinsicContentSize.width + 6, 180) : 0
        let hasRoom = wantsBranch && available - branchWidth > 160
        let trail = min(breadcrumb.wantedWidth, available - (hasRoom ? branchWidth + 10 : 0))
        breadcrumb.frame = NSRect(x: left, y: middle - 15, width: max(40, trail), height: 30)
        if wantsBranch {
            // Hors champ plutôt que masqué : `isHidden` dit s'il y a un dépôt.
            branch.frame = hasRoom ? NSRect(x: breadcrumb.frame.maxX + 8, y: middle - 11, width: branchWidth, height: 22) : .zero
        }
        line.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }

    override func mouseDown(with event: NSEvent) {
        pane.becomeActive()
        if event.clickCount == 2 {
            // Respecte le choix fait dans Réglages Système > Bureau et Dock.
            if UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") == "Minimize" {
                window?.performMiniaturize(nil)
            } else {
                window?.performZoom(nil)
            }
        } else {
            window?.performDrag(with: event)
        }
    }

    @objc private func showDisplayMenu() {
        pane.becomeActive()
        display.popUp(pane.displayMenu())
    }

    @objc private func showBranchMenu() {
        guard let git = pane.model.git else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: branch.toolTip ?? "", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let root = NSMenuItem(title: "Aller à la racine du dépôt", action: #selector(PaneController.openRepresentedPath(_:)), keyEquivalent: "")
        root.target = pane
        root.representedObject = git.root
        menu.addItem(root)
        let copy = NSMenuItem(title: "Copier le nom de la branche", action: #selector(PaneController.copyRepresentedText(_:)), keyEquivalent: "")
        copy.target = pane
        copy.representedObject = git.branch
        menu.addItem(copy)
        menu.popUp(positioning: nil, at: NSPoint(x: branch.frame.minX, y: branch.frame.maxY + 6), in: self)
    }
}
