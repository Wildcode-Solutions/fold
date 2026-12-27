import AppKit
import FoldCore

/// État d'une fenêtre, enregistré pour la rouvrir telle quelle.
struct SavedWindow: Codable, Equatable {
    var tabs: [SavedTab]
    var active = 0
    var showsSidebar = true
    var showsInspector = false
    var frame: String?

    static func folder(_ path: String) -> SavedWindow {
        SavedWindow(tabs: [SavedTab(paths: [path], active: 0, ratio: 0.5)])
    }
}

final class MainWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleTextEditingKey(event) || super.performKeyEquivalent(with: event)
    }

    #if DEBUG
    /// Le banc d'essai tourne en arrière-plan : on y dessine la fenêtre comme si elle était active.
    override var isKeyWindow: Bool { (DebugHarness.isRunning && !NSApp.isActive) || super.isKeyWindow }
    #endif
}

extension NSWindow {
    /// Pendant la saisie d'un texte, ⌘← ou ⌘⌫ concernent ce texte. Sans cela le menu les
    /// prendrait, et effacer un mot enverrait des fichiers à la corbeille.
    func handleTextEditingKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let editor = firstResponder as? NSTextView, editor.isEditable,
              event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) else { return false }
        switch event.specialKey {
        case .leftArrow?, .rightArrow?, .upArrow?, .downArrow?, .delete?, .backspace?, .deleteForward?:
            editor.keyDown(with: event)
            return true
        default: return false
        }
    }
}

/// Une fenêtre : barre latérale, espace de travail, inspecteur.
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let workspace: WorkspaceController
    private let split = NSSplitViewController()
    private let sidebar = SidebarController()
    private let inspector = InspectorController()
    private let sidebarItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    private lazy var palette = PaletteController(host: self)
    private lazy var shelf = ShelfController(host: self)
    private var observations: [NSKeyValueObservation] = []
    var onClose: (() -> Void)?
    var onSessionChange: (() -> Void)?

    init(_ saved: SavedWindow) {
        workspace = WorkspaceController(tabs: saved.tabs, active: saved.active)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true
        )
        super.init(window: window)

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // Une barre d'outils vide centre les boutons de la fenêtre sur la ligne de l'en-tête.
        let toolbar = NSToolbar()
        toolbar.allowsDisplayModeCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.backgroundColor = Theme.background
        window.isReleasedWhenClosed = false
        // Sinon AppKit recalcule l'ordre de tabulation à chaque ligne qui apparaît en défilant.
        window.autorecalculatesKeyViewLoop = false
        window.delegate = self

        sidebarItem.minimumThickness = 172
        sidebarItem.maximumThickness = 320
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = !saved.showsSidebar
        let center = NSSplitViewItem(viewController: workspace)
        center.minimumThickness = 340
        center.titlebarSeparatorStyle = .none
        inspectorItem.minimumThickness = 248
        inspectorItem.maximumThickness = 420
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = !saved.showsInspector
        for item in [sidebarItem, center, inspectorItem] { split.addSplitViewItem(item) }
        split.splitView.autosaveName = "FoldSplit"

        workspace.host = self
        sidebar.host = self
        window.contentViewController = split
        window.contentMinSize = NSSize(width: 520, height: 340)
        window.setContentSize(NSSize(width: 1080, height: 680))
        if let frame = saved.frame { window.setFrame(from: frame) } else { window.center() }

        observations.append(sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.workspace.refreshHeaders()
                self?.sessionDidChange()
            }
        })
        observations.append(inspectorItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refreshInspector()
                self?.sessionDidChange()
            }
        })
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames FoldSplit") == nil {
            window.layoutIfNeeded()
            split.splitView.setPosition(214, ofDividerAt: 0)
        }
        workspace.refreshHeaders()
        activePaneDidChange(workspace.activePane)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var isSidebarCollapsed: Bool { sidebarItem.isCollapsed }

    /// Les commandes de fichiers visent toujours le panneau actif, même si le clavier est ailleurs.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        let pane = workspace.activePane
        return pane.responds(to: action) ? pane : super.supplementalTarget(forAction: action, sender: sender)
    }

    // MARK: - Le panneau actif a changé

    func activePaneDidChange(_ pane: PaneController) {
        let path = pane.model.path
        window?.title = LocalizedName.of(path)
        sidebar.select(path)
        refreshInspector()
    }

    func selectionDidChange(_ pane: PaneController) { refreshInspector() }

    private func refreshInspector() {
        guard !inspectorItem.isCollapsed else { return }
        let model = workspace.activePane.model
        inspector.show(model.selectedItems, folder: model.path)
    }

    func open(_ path: String, inNewTab: Bool) {
        workspace.activePane.open(path: path, inNewTab: inNewTab)
        if !inNewTab { workspace.activePane.focus() }
    }

    /// Avant d'éjecter un disque, aucun panneau ne doit plus y être.
    func leaveVolume(_ volume: String) {
        for pane in workspace.tabs.flatMap(\.panes) where PathTools.isSameOrInside(pane.model.path, volume) {
            pane.model.open(PathTools.home)
        }
    }

    func showPalette(startingWith text: String = "") { palette.show(text: text) }

    // MARK: - Commandes

    @objc func newTab(_ sender: Any?) { workspace.addTab(path: workspace.activePane.model.path) }
    @objc func closeTab(_ sender: Any?) { workspace.closeTab(at: workspace.activeTab) }
    @objc func reopenTab(_ sender: Any?) { workspace.reopenTab() }
    @objc func nextTab(_ sender: Any?) { workspace.selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { workspace.selectTab(offset: -1) }
    @objc func toggleSplit(_ sender: Any?) { workspace.toggleSplit() }
    @objc func toggleSidebar(_ sender: Any?) { split.toggleSidebar(sender) }
    @objc func toggleInspector(_ sender: Any?) { split.toggleInspector(sender) }
    @objc func openPalette(_ sender: Any?) { showPalette() }
    @objc func goToPath(_ sender: Any?) { workspace.activePane.editPath(sender) }
    @objc func toggleShelf(_ sender: Any?) { Shelf.shared.isOpen.toggle() }
    @objc func goToPlace(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { open(path, inNewTab: false) }
    }

    // MARK: - Fenêtre

    func sessionDidChange() { onSessionChange?() }

    var saved: SavedWindow {
        SavedWindow(
            tabs: workspace.savedTabs, active: workspace.activeTab, showsSidebar: !sidebarItem.isCollapsed,
            showsInspector: !inspectorItem.isCollapsed, frame: window?.frameDescriptor
        )
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        _ = shelf
        workspace.activePane.focus()
    }

    func windowDidMove(_ notification: Notification) { sessionDidChange() }
    func windowDidEndLiveResize(_ notification: Notification) { sessionDidChange() }
    /// Une question en attente bloque une opération : la fenêtre ne peut pas partir sans réponse.
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.attachedSheet == nil }
    func windowWillClose(_ notification: Notification) {
        palette.close()
        onClose?()
    }
    func windowDidBecomeKey(_ notification: Notification) { redrawSelections() }
    func windowDidResignKey(_ notification: Notification) { redrawSelections() }

    private func redrawSelections() {
        for pane in workspace.current.panes { pane.windowActivityDidChange() }
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideToolbar, .autoHideMenuBar, .autoHideDock]
    }
    func windowDidEnterFullScreen(_ notification: Notification) { workspace.refreshHeaders() }
    func windowDidExitFullScreen(_ notification: Notification) { workspace.refreshHeaders() }
}

extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard window?.attachedSheet == nil else { return false }
        switch item.action {
        case #selector(reopenTab): return workspace.canReopenTab
        case #selector(nextTab), #selector(previousTab): return workspace.tabs.count > 1
        case #selector(toggleSplit): item.state = workspace.isSplit ? .on : .off
        case #selector(toggleSidebar): item.state = sidebarItem.isCollapsed ? .off : .on
        case #selector(toggleInspector): item.state = inspectorItem.isCollapsed ? .off : .on
        case #selector(toggleShelf): item.state = Shelf.shared.isOpen ? .on : .off
        default: break
        }
        return true
    }
}
