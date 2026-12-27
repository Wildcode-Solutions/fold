import AppKit
import FoldCore
import Quartz
import SwiftUI

/// Un panneau : en-tête, fichiers, pastille. Une fenêtre en montre un ou deux par onglet.
final class PaneController: NSViewController {
    let model: PaneModel
    weak var workspace: WorkspaceController?

    private(set) lazy var header = HeaderView(pane: self)
    private(set) var content: (any FileView)?
    private let stage = NSView()
    private let message = MessageView()
    let pill = PillState()
    private lazy var pillHost = FloatingHostingView(rootView: PillView(state: pill), area: { [pill] in pill.frame })
    private var headerHeight: NSLayoutConstraint!

    private var lastTyped: TimeInterval = 0
    private var springTarget: String?
    private var springTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// Éléments à sélectionner au premier affichage.
    var initialSelection: [String] = []
    private(set) var isStarted = false

    /// Lit le dossier. Différé pour que les onglets en arrière-plan ne coûtent rien au lancement.
    func start() {
        isStarted = true
        model.open(model.path, select: initialSelection)
    }

    /// Panneau qui reçoit les commandes. Toujours vrai quand il n'y en a qu'un.
    var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            (content as? ListViewController)?.setActive(isActive)
            (content as? GridViewController)?.setActive(isActive)
            pill.showsOperations = isActive
            NSAnimationContext.fluid(0.15) { _ in header.animator().alphaValue = isActive ? 1 : 0.55 }
        }
    }

    init(path: String) {
        model = PaneModel(path: path)
        super.init(nibName: nil, bundle: nil)
        model.delegate = self
        pill.actions = self
        observers.append(NotificationCenter.default.addObserver(forName: .clipboardChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.content?.apply(.replaced(.none)) }
        })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func loadView() {
        let root = PaneRootView()
        root.wantsLayer = true
        view = root
        for subview in [stage, header, message, pillHost] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        stage.wantsLayer = true
        stage.layer?.masksToBounds = true
        message.isHidden = true
        message.onAction = { [weak self] in self?.messageAction() }
        headerHeight = header.heightAnchor.constraint(equalToConstant: Theme.headerHeight)
        let pillWidth = pillHost.widthAnchor.constraint(equalToConstant: 660)
        pillWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            headerHeight,
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stage.topAnchor.constraint(equalTo: header.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: stage.centerYAnchor, constant: -20),
            message.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, constant: -40),
            pillHost.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            pillHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            pillHost.heightAnchor.constraint(equalToConstant: 70),
            pillWidth,
            pillHost.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installContent()
        header.refresh()
    }

    /// Avec plusieurs onglets, l'en-tête passe sous la barre d'onglets et se resserre.
    func setHeaderHeight(_ height: CGFloat) {
        _ = view
        headerHeight.constant = height
        header.needsLayout = true
    }

    private func installContent() {
        let next: any FileView = switch model.settings.mode {
        case .list: ListViewController(pane: self)
        case .grid: GridViewController(pane: self)
        case .columns: ColumnsViewController(pane: self)
        }
        let hadFocus = content.map { isFocused($0.view) } ?? false
        if let old = content {
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        content = next
        addChild(next)
        next.view.frame = stage.bounds
        next.view.autoresizingMask = [.width, .height]
        stage.addSubview(next.view)
        next.apply(.replaced(.none))
        if hadFocus { next.focus() }
    }

    private func isFocused(_ container: NSView) -> Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: container) ?? false
    }

    // MARK: - Activité

    func becomeActive() { workspace?.activate(self) }

    func focus() { content?.focus() }

    func selectionDidChange() {
        workspace?.selectionDidChange(self)
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible, QLPreviewPanel.shared().dataSource === self {
            QLPreviewPanel.shared().reloadData()
        }
    }

    func contentDidScroll(isScrolled: Bool) { header.setScrolled(isScrolled) }

    /// La sélection pâlit quand la fenêtre n'a plus le clavier.
    func windowActivityDidChange() {
        (content as? GridViewController)?.setActive(isActive)
        (content as? ListViewController)?.table.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
        (content as? ColumnsViewController)?.syncSelection(scrolling: false)
    }

    // MARK: - Ouvrir

    func open(path: String, inNewTab: Bool = false, select: [String] = []) {
        if inNewTab {
            workspace?.addTab(path: path, select: select)
        } else {
            model.open(path, select: select)
        }
    }

    func open(_ item: FileItem, inNewTab: Bool = false) {
        if item.isFolder { return open(path: item.path, inNewTab: inNewTab) }
        if item.isAlias, let target = try? URL(resolvingAliasFileAt: item.url), PathTools.isDirectory(target.cleanPath) {
            return open(path: target.cleanPath, inNewTab: inNewTab)
        }
        NSWorkspace.shared.open(item.url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in OperationCenter.shared.inform(text, isFailure: true) }
        }
    }

    /// Ouvre un chemin quelconque : on entre dans un dossier, on montre un fichier.
    func openAny(_ path: String) {
        if PathTools.isDirectory(path), DirectoryReader.item(at: path)?.kind != .package {
            open(path: path)
        } else if PathTools.exists(path) {
            open(path: PathTools.parent(of: path), select: [path])
        } else {
            OperationCenter.shared.inform("« \(PathTools.abbreviated(path)) » n’existe pas", isFailure: true)
        }
    }

    /// Survoler longtemps un dossier avec un fichier en main l'ouvre.
    func springLoad(_ path: String?) {
        guard path != springTarget else { return }
        springTarget = path
        springTask?.cancel()
        guard let path else { return }
        springTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, springTarget == path else { return }
            springTarget = nil
            model.open(path)
        }
    }

    // MARK: - Clavier

    /// Rend `true` si la touche a été traitée.
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        let isPlain = modifiers.isEmpty
        switch event.specialKey {
        case .carriageReturn?, .enter?, .newline?:
            if !model.query.isEmpty || Preferences.shared.returnOpens { openSelection(nil) } else { renameSelection(nil) }
            return true
        case .tab?, .backTab?:
            return workspace?.focusOtherPane() ?? false
        case .rightArrow? where isPlain && model.settings.mode == .columns:
            return (content as? ColumnsViewController)?.handleArrow(right: true) ?? false
        case .leftArrow? where isPlain && model.settings.mode == .columns:
            return (content as? ColumnsViewController)?.handleArrow(right: false) ?? false
        case .rightArrow? where isPlain && model.settings.mode == .list:
            guard let item = singleSelection, item.isFolder else { return false }
            if model.isExpanded(item.path) { moveSelection(by: 1) } else { model.expand(item.path) }
            return true
        case .leftArrow? where isPlain && model.settings.mode == .list:
            guard let item = singleSelection else { return false }
            if model.isExpanded(item.path) { model.collapse(item.path) } else { selectEnclosingFolder(of: item) }
            return true
        case .f2? where isPlain:
            renameSelection(nil)
            return true
        case .delete?, .backspace?, .deleteCharacter?:
            guard !model.query.isEmpty else { return false }
            model.setQuery(String(model.query.dropLast()), scope: model.scope)
            return true
        default: break
        }
        guard let characters = event.characters, !characters.isEmpty else { return false }
        // Dans l'élan de la frappe, l'espace appartient au nom (« notes de réunion ») ;
        // après une pause, il ouvre l'aperçu.
        let isTyping = !model.query.isEmpty && event.timestamp - lastTyped < 0.45
        if characters == " ", !isTyping {
            quickLook(nil)
            return true
        }
        if characters == "\u{1B}" {
            escape()
            return true
        }
        // Taper filtre aussitôt. Les touches de fonction occupent la zone privée d'Unicode.
        guard let scalar = characters.unicodeScalars.first, scalar.value >= 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else { return false }
        lastTyped = event.timestamp
        model.setQuery(model.query + characters, scope: model.scope)
        return true
    }

    private func escape() {
        if pill.isEditing || !model.query.isEmpty { return closeSearch() }
        if FileClipboard.shared.hasCut { return FileClipboard.shared.forgetCut() }
        if OperationCenter.shared.notice != nil { return OperationCenter.shared.dismissNotice() }
        model.selection = []
        content?.syncSelection(scrolling: false)
        selectionDidChange()
    }

    var singleSelection: FileItem? { model.selection.count == 1 ? model.selection.first.flatMap(model.item) : nil }

    func moveSelection(by offset: Int) {
        guard !model.rows.isEmpty else { return }
        let current = model.selection.compactMap { model.indexes[$0] }.min()
        let next = min(model.rows.count - 1, max(0, (current ?? (offset > 0 ? -1 : model.rows.count)) + offset))
        model.selection = [model.rows[next].item.path]
        content?.syncSelection(scrolling: true)
        selectionDidChange()
    }

    private func selectEnclosingFolder(of item: FileItem) {
        let folder = PathTools.parent(of: item.path)
        guard model.indexes[folder] != nil else { return }
        model.selection = [folder]
        content?.syncSelection(scrolling: true)
        selectionDidChange()
    }

    // MARK: - États vides et erreurs

    private func updateMessage() {
        switch model.state {
        case .loading:
            message.show(symbol: nil, title: "Lecture en cours…", detail: nil, action: nil)
        case .failed(.permissionDenied):
            message.show(symbol: "lock", title: "Accès refusé",
                         detail: "macOS protège ce dossier. Donnez à Fold l’accès complet au disque pour l’ouvrir.", action: "Ouvrir les réglages")
        case .failed(let error):
            message.show(symbol: "questionmark.folder", title: error.message, detail: PathTools.abbreviated(model.path), action: "Revenir en arrière")
        case .ready where model.rows.isEmpty:
            if !model.query.isEmpty {
                if model.isSearching { return message.hide() }
                let canGoDeeper = model.scope == .here
                let title = model.scope == .contents ? "Aucun fichier ne contient « \(model.query) »" : "Rien pour « \(model.query) »"
                message.show(symbol: "magnifyingglass", title: title, detail: nil, action: canGoDeeper ? "Chercher dans les sous-dossiers" : nil)
            } else {
                let hidden = model.allNames.count
                message.show(symbol: nil, title: "Dossier vide",
                             detail: hidden > 0 && !Preferences.shared.showsHidden ? Formatting.count(hidden, "élément masqué", "éléments masqués") : nil, action: nil)
            }
        case .ready:
            message.hide()
        }
    }

    private func messageAction() {
        switch model.state {
        case .failed(.permissionDenied): DiskAccess.openSettings()
        case .failed: if model.canGoBack { model.go(by: -1) } else { model.open(PathTools.nearestExisting(model.path)) }
        case .ready where !model.query.isEmpty: model.setQuery(model.query, scope: .below)
        default: break
        }
    }

    private func updatePill() {
        let items = model.selectedItems
        pill.query = model.query
        pill.scope = model.scope
        pill.isSearching = model.isSearching
        pill.matches = model.query.isEmpty ? "" : (model.rows.isEmpty ? "" : "\(model.rows.count)")
        pill.summary = model.state == .ready ? Formatting.items(model.itemCount) : ""
        if items.isEmpty {
            pill.selection = ""
        } else {
            let sizes = items.map { $0.isDirectory ? FolderSizeStore.shared.measure($0.path)?.bytes : $0.size }
            let total = sizes.compactMap { $0 }.reduce(0, +)
            // Une somme partielle serait trompeuse : on l'affiche seulement si tout est connu.
            let size = sizes.contains(where: { $0 == nil }) ? "" : "  ·  \(Formatting.size(total))"
            pill.selection = items.count == 1
                ? "\(items[0].displayName)\(size)"
                : "\(items.count) sélectionnés\(size)"
        }
    }
}

// MARK: - Le modèle a changé

extension PaneController: PaneModelDelegate {
    func paneModel(_ model: PaneModel, didUpdate update: PaneModel.Update) {
        guard isViewLoaded else { return }
        if case .replaced = update, needsOtherContent { installContent() }
        content?.apply(update)
        updateMessage()
        updatePill()
    }

    func paneModelDidChangeLocation(_ model: PaneModel) {
        guard isViewLoaded else { return }
        header.refresh()
        if model.state == .ready, needsOtherContent, model.indexes.isEmpty == false || model.rows.isEmpty { installContent() }
        workspace?.locationDidChange(self)
    }

    func paneModelDidChangeStatus(_ model: PaneModel) {
        guard isViewLoaded else { return }
        updateMessage()
        updatePill()
        content?.syncSelection(scrolling: !model.query.isEmpty)
        workspace?.selectionDidChange(self)
    }

    private var needsOtherContent: Bool {
        switch model.settings.mode {
        case .list: !(content is ListViewController)
        case .grid: !(content is GridViewController)
        case .columns: !(content is ColumnsViewController)
        }
    }
}

// MARK: - Actions de la pastille

extension PaneController: PillActions {
    func pillDidChangeQuery(_ text: String) { model.setQuery(text, scope: model.scope) }
    func pillDidChangeScope(_ scope: PaneModel.Scope) { model.setQuery(model.query, scope: scope) }
    func pillMoveSelection(_ offset: Int) { moveSelection(by: offset) }
    func pillOpenSelection() { openSelection(nil) }
    func pillPreview() { quickLook(nil) }
    func pillClose() { closeSearch() }
    func pillUndo() {
        OperationCenter.shared.dismissNotice()
        undo(nil)
    }

    func closeSearch() {
        pill.isEditing = false
        model.setQuery("", scope: .here)
        content?.syncSelection(scrolling: true)
        focus()
    }
}

/// Racine d'un panneau : cliquer n'importe où dedans le rend actif.
private final class PaneRootView: NSView {
    init() {
        super.init(frame: .zero)
        // Sans cela, le fond peut déborder et recouvrir le panneau voisin.
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
    }
}

/// Message centré : dossier vide, accès refusé, aucun résultat.
private final class MessageView: NSStackView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    var onAction: (() -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 6
        icon.contentTintColor = .tertiaryLabelColor
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .tertiaryLabelColor
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 320
        button.target = self
        button.action = #selector(act)
        button.bezelStyle = .glass
        button.controlSize = .large
        for view in [icon, title, detail, button] { addArrangedSubview(view) }
        setCustomSpacing(12, after: icon)
        setCustomSpacing(16, after: detail)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    /// Les clics sur le texte vont au dossier dessous ; seul le bouton réagit.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === button ? hit : nil
    }

    func show(symbol: String?, title: String, detail: String?, action: String?) {
        icon.isHidden = symbol == nil
        if let symbol { icon.image = .symbol(symbol, size: 30, weight: .light) }
        self.title.stringValue = title
        self.detail.isHidden = detail == nil
        self.detail.stringValue = detail ?? ""
        button.isHidden = action == nil
        button.title = action ?? ""
        isHidden = false
    }

    func hide() { isHidden = true }

    @objc private func act() { onAction?() }
}

/// Vue SwiftUI flottante : elle ne capte les clics que sur la zone réellement dessinée.
final class FloatingHostingView<Content: View>: NSHostingView<Content> {
    private let area: () -> CGRect

    init(rootView: Content, area: @escaping () -> CGRect) {
        self.area = area
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @available(*, unavailable) required init(rootView: Content) { fatalError() }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return area().contains(local) ? super.hitTest(point) : nil
    }
}
