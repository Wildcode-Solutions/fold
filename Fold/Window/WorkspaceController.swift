import AppKit
import FoldCore

/// Un onglet : un ou deux panneaux.
final class Tab {
    let id = UUID()
    fileprivate(set) var panes: [PaneController]
    fileprivate(set) var activeIndex = 0
    var ratio: CGFloat = 0.5

    init(_ panes: [PaneController]) { self.panes = panes }

    var active: PaneController { panes[activeIndex] }
    var title: String {
        panes.map { LocalizedName.of($0.model.path) }.joined(separator: "  |  ")
    }
}

/// Ce qu'il faut retenir pour rouvrir un onglet.
struct SavedTab: Codable, Equatable {
    var paths: [String]
    var active: Int
    var ratio: Double
}

/// Zone centrale de la fenêtre : la barre d'onglets, quand il y en a plusieurs, et les panneaux.
final class WorkspaceController: NSViewController {
    private(set) var tabs: [Tab] = []
    private(set) var activeTab = 0
    weak var host: MainWindowController?

    private lazy var tabBar = TabBarView(workspace: self)
    private let container = PaneContainer()
    private var closed: [SavedTab] = []
    private var tabBarHeight: NSLayoutConstraint!

    var current: Tab { tabs[activeTab] }
    var activePane: PaneController { current.active }
    var isSplit: Bool { current.panes.count > 1 }

    init(tabs saved: [SavedTab], active: Int) {
        super.init(nibName: nil, bundle: nil)
        tabs = saved.filter { !$0.paths.isEmpty }.map(makeTab)
        if tabs.isEmpty { tabs = [makeTab(SavedTab(paths: [PathTools.home], active: 0, ratio: 0.5))] }
        activeTab = min(max(0, active), tabs.count - 1)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func makeTab(_ saved: SavedTab) -> Tab {
        let tab = Tab(saved.paths.prefix(2).map(makePane))
        tab.activeIndex = min(max(0, saved.active), tab.panes.count - 1)
        tab.ratio = saved.ratio
        return tab
    }

    private func makePane(_ path: String) -> PaneController {
        let pane = PaneController(path: path)
        pane.workspace = self
        return pane
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        for subview in [container, tabBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        container.onResize = { [weak self] in
            self?.current.ratio = $0
            self?.host?.sessionDidChange()
        }
        tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            tabBarHeight,
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateTabBar(animated: false)
        showCurrentTab()
        // Seul l'onglet visible est lu tout de suite ; les autres le seront quand on y viendra.
        loadPanes(of: current)
    }

    private func loadPanes(of tab: Tab) {
        for pane in tab.panes where !pane.isStarted { pane.start() }
    }

    // MARK: - Panneaux

    func activate(_ pane: PaneController) {
        guard let index = current.panes.firstIndex(where: { $0 === pane }) else { return }
        current.activeIndex = index
        refreshActivity()
        activeContentDidChange()
    }

    private func refreshActivity() {
        for (index, pane) in current.panes.enumerated() { pane.isActive = index == current.activeIndex }
    }

    func otherPane(than pane: PaneController) -> PaneController? { current.panes.first { $0 !== pane } }

    func focusOtherPane() -> Bool {
        guard let other = otherPane(than: activePane) else { return false }
        activate(other)
        other.focus()
        return true
    }

    func openInOtherPane(_ path: String) {
        if let other = otherPane(than: activePane) { other.open(path: path) } else { split(with: path) }
    }

    func toggleSplit() {
        if isSplit { unsplit() } else { split(with: activePane.model.path) }
    }

    private func split(with path: String) {
        let pane = makePane(path)
        current.panes.append(pane)
        current.activeIndex = current.panes.count - 1
        addChild(pane)
        pane.setHeaderHeight(headerHeight)
        container.show(current.panes.map(\.view), ratio: current.ratio, animated: true)
        pane.start()
        pane.focus()
        refreshActivity()
        structureDidChange()
    }

    /// Ferme le panneau inactif : celui où l'on travaille reste.
    private func unsplit() {
        guard isSplit else { return }
        let leaving = current.panes[1 - current.activeIndex]
        current.panes.removeAll { $0 === leaving }
        current.activeIndex = 0
        leaving.removeFromParent()
        container.show(current.panes.map(\.view), ratio: current.ratio, animated: true)
        refreshActivity()
        activePane.focus()
        structureDidChange()
    }

    // MARK: - Onglets

    /// Avec plusieurs onglets, leur barre occupe la ligne des boutons de la fenêtre.
    private var headerHeight: CGFloat { tabs.count > 1 ? 40 : Theme.headerHeight }

    func addTab(path: String, select: [String] = [], isActive: Bool = true) {
        let tab = makeTab(SavedTab(paths: [path], active: 0, ratio: 0.5))
        tab.active.initialSelection = select
        tabs.insert(tab, at: activeTab + 1)
        updateTabBar(animated: true)
        if isActive { selectTab(activeTab + 1) } else { structureDidChange() }
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        if index != activeTab {
            activeTab = index
            showCurrentTab()
        }
        loadPanes(of: current)
        activePane.focus()
        structureDidChange()
    }

    func selectTab(offset: Int) { selectTab((activeTab + offset + tabs.count) % tabs.count) }

    func closeTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        guard tabs.count > 1 else {
            view.window?.performClose(nil)
            return
        }
        let tab = tabs.remove(at: index)
        closed.append(saved(tab))
        let wasVisible = index == activeTab
        if index < activeTab || activeTab == tabs.count { activeTab -= 1 }
        updateTabBar(animated: true)
        if wasVisible {
            showCurrentTab()
            loadPanes(of: current)
            activePane.focus()
        }
        tab.panes.forEach { $0.removeFromParent() }
        structureDidChange()
    }

    func closeOtherTabs(than index: Int) {
        for other in tabs.indices.reversed() where other != index { closeTab(at: other) }
    }

    var canReopenTab: Bool { !closed.isEmpty }

    func reopenTab() {
        guard let last = closed.popLast() else { return NSSound.beep() }
        tabs.insert(makeTab(last), at: activeTab + 1)
        updateTabBar(animated: true)
        selectTab(activeTab + 1)
    }

    func moveTab(from: Int, to: Int) {
        guard from != to, tabs.indices.contains(from), tabs.indices.contains(to) else { return }
        let visible = current
        tabs.insert(tabs.remove(at: from), at: to)
        activeTab = tabs.firstIndex { $0 === visible } ?? 0
        host?.sessionDidChange()
    }

    private func showCurrentTab() {
        for tab in tabs where tab !== current { tab.panes.forEach { $0.removeFromParent() } }
        for pane in current.panes {
            if pane.parent == nil { addChild(pane) }
            pane.setHeaderHeight(headerHeight)
        }
        container.show(current.panes.map(\.view), ratio: current.ratio, animated: false)
        refreshActivity()
    }

    private func updateTabBar(animated: Bool) {
        let height: CGFloat = tabs.count > 1 ? 44 : 0
        tabBar.reload(animated: animated)
        for tab in tabs { tab.panes.forEach { $0.setHeaderHeight(headerHeight) } }
        guard tabBarHeight.constant != height else { return }
        if animated {
            NSAnimationContext.fluid(0.25) { _ in
                tabBarHeight.animator().constant = height
                view.layoutSubtreeIfNeeded()
            }
        } else {
            tabBarHeight.constant = height
        }
    }

    // MARK: - Changements

    private func structureDidChange() {
        tabBar.reload(animated: true)
        refreshHeaders()
        activeContentDidChange()
        host?.sessionDidChange()
    }

    func refreshHeaders() {
        let isSidebarHidden = host?.isSidebarCollapsed ?? false
        for (index, pane) in current.panes.enumerated() {
            pane.header.showsSidebarButton = isSidebarHidden && index == 0
            pane.header.showsInspectorButton = index == current.panes.count - 1
            pane.header.needsLayout = true
        }
        tabBar.needsLayout = true
    }

    private func activeContentDidChange() {
        host?.activePaneDidChange(activePane)
    }

    func locationDidChange(_ pane: PaneController) {
        tabBar.refreshTitles()
        host?.sessionDidChange()
        if pane === activePane { host?.activePaneDidChange(pane) }
    }

    func selectionDidChange(_ pane: PaneController) {
        if pane === activePane { host?.selectionDidChange(pane) }
    }

    func showPalette(startingWith text: String = "") { host?.showPalette(startingWith: text) }

    // MARK: - Session

    private func saved(_ tab: Tab) -> SavedTab {
        SavedTab(paths: tab.panes.map(\.model.path), active: tab.activeIndex, ratio: tab.ratio)
    }

    var savedTabs: [SavedTab] { tabs.map(saved) }
}

/// Place un ou deux panneaux côte à côte, avec un filet qu'on peut tirer.
final class PaneContainer: NSView {
    private var panes: [NSView] = []
    private let handle = SplitHandle()
    private var ratio: CGFloat = 0.5
    var onResize: ((CGFloat) -> Void)?

    private static let minimumWidth: CGFloat = 260

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        handle.isHidden = true
        handle.onDrag = { [weak self] x in
            guard let self, self.bounds.width > 0 else { return }
            self.setRatio(x / self.bounds.width)
        }
        handle.onReset = { [weak self] in
            guard let self else { return }
            NSAnimationContext.fluid(0.25) { _ in self.setRatio(0.5) }
        }
        addSubview(handle)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ views: [NSView], ratio: CGFloat, animated: Bool) {
        self.ratio = ratio
        let leaving = panes.filter { !views.contains($0) }
        let arriving = views.filter { $0.superview !== self }
        panes = views
        handle.isHidden = views.count < 2
        for view in arriving {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = []
            // Le nouveau panneau entre par la droite, à sa taille finale.
            if animated { view.frame = NSRect(x: bounds.width, y: 0, width: bounds.width * (1 - ratio), height: bounds.height) }
            addSubview(view, positioned: .below, relativeTo: handle)
        }
        guard animated, bounds.width > 0 else {
            leaving.forEach { $0.removeFromSuperview() }
            place()
            return
        }
        NSAnimationContext.fluid(0.28) { _ in
            place(animated: true)
            for view in leaving {
                let isLeft = view.frame.minX < 1
                view.animator().frame = view.frame.offsetBy(dx: isLeft ? -view.frame.width : view.frame.width, dy: 0)
            }
        } completion: {
            leaving.forEach { $0.removeFromSuperview() }
        }
    }

    private func setRatio(_ value: CGFloat) {
        let smallest = min(0.5, Self.minimumWidth / max(1, bounds.width))
        ratio = min(1 - smallest, max(smallest, value))
        place()
        onResize?(ratio)
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place(animated: Bool = false) {
        let split = panes.count > 1 ? (bounds.width * ratio).rounded() : bounds.width
        for (index, pane) in panes.enumerated() {
            let frame = index == 0
                ? NSRect(x: 0, y: 0, width: split, height: bounds.height)
                : NSRect(x: split + 1, y: 0, width: max(0, bounds.width - split - 1), height: bounds.height)
            if animated { pane.animator().frame = frame } else { pane.frame = frame }
        }
        handle.frame = NSRect(x: split - 3, y: 0, width: 7, height: bounds.height)
    }
}

private final class SplitHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onReset: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        Theme.hairline.setFill()
        NSRect(x: 3, y: 0, width: 1, height: bounds.height).fill()
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onReset?() } }
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag?(superview.convert(event.locationInWindow, from: nil).x)
    }
}
