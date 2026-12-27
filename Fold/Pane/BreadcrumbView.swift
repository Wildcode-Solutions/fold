import AppKit
import FoldCore

/// Fil d'Ariane. Chaque étape mène à un dossier, accepte un dépôt, et la flèche qui la suit
/// ouvre la liste de ses sous-dossiers pour sauter d'une branche à l'autre.
final class BreadcrumbView: NSView {
    private unowned let pane: PaneController
    private var crumbs: [Crumb] = []
    private var arrows: [CrumbArrow] = []
    private let overflow: Crumb

    var path: String = "" { didSet { if path != oldValue { rebuild() } } }

    init(pane: PaneController) {
        self.pane = pane
        overflow = Crumb(path: "", title: "…", symbol: nil, isCurrent: false)
        super.init(frame: .zero)
        overflow.onClick = { [weak self] _ in self?.showHidden() }
        overflow.isHidden = true
        addSubview(overflow)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    private static let arrowWidth: CGFloat = 13

    var wantedWidth: CGFloat {
        crumbs.reduce(0) { $0 + $1.wantedWidth } + CGFloat(max(0, crumbs.count - 1)) * Self.arrowWidth
    }

    private func rebuild() {
        (crumbs as [NSView] + arrows).forEach { $0.removeFromSuperview() }
        let steps = Self.steps(to: path)
        crumbs = steps.enumerated().map { index, step in
            let isCurrent = index == steps.count - 1
            let crumb = Crumb(path: step.path, title: step.title, symbol: step.symbol, isCurrent: isCurrent)
            crumb.onClick = { [weak self] event in
                guard let self else { return }
                self.pane.becomeActive()
                // Cliquer sur le dossier affiché : on y est déjà, on propose donc de taper un chemin.
                if isCurrent { self.pane.editPath(nil) } else { self.pane.open(path: step.path, inNewTab: event.modifierFlags.contains(.command)) }
            }
            crumb.onMenu = { [weak self] in self?.pane.crumbMenu(for: step.path) }
            crumb.onDrop = { [weak self] info in
                DropLogic.perform(info, into: step.path) { results in if isCurrent { self?.pane.model.reveal(results) } }
            }
            crumb.onSpring = { [weak self] isOver in self?.pane.springLoad(isOver && !isCurrent ? step.path : nil) }
            addSubview(crumb)
            return crumb
        }
        arrows = crumbs.dropLast().map { crumb in
            let arrow = CrumbArrow()
            arrow.onClick = { [weak self, weak arrow] in
                guard let self, let arrow else { return }
                self.showSiblings(in: crumb.path, from: arrow)
            }
            addSubview(arrow)
            return arrow
        }
        superview?.needsLayout = true
        needsLayout = true
    }

    private static func steps(to path: String) -> [(path: String, title: String, symbol: String?)] {
        var chain: [String] = []
        var current = path
        let cloud = PathTools.cloudRoot(of: path)
        // Le dossier personnel, la racine d'un disque et celle d'un espace en ligne servent de point de départ.
        while true {
            chain.insert(current, at: 0)
            if current == "/" || current == PathTools.home || current == cloud?.path || PathTools.parent(of: current) == "/Volumes" { break }
            current = PathTools.parent(of: current)
        }
        return chain.enumerated().map { index, step in
            let isLast = index == chain.count - 1
            if let cloud, step == cloud.path { return (step, cloud.name, Place.cloudSymbol(for: step)) }
            if step == PathTools.home { return (step, isLast ? "Maison" : "", "house") }
            if step == "/" { return (step, isLast || chain.count < 3 ? LocalizedName.of("/") : "", "internaldrive") }
            if PathTools.parent(of: step) == "/Volumes" { return (step, PathTools.displayName(PathTools.name(of: step)), "externaldrive") }
            return (step, LocalizedName.of(step), nil)
        }
    }

    override func layout() {
        super.layout()
        // Trop long : on replie d'abord les étapes du milieu, celles qu'on regarde le moins.
        var hidden: Range<Int>?
        if wantedWidth > bounds.width, crumbs.count > 2 {
            var end = 1
            var width = wantedWidth + overflow.wantedWidth + Self.arrowWidth
            while end < crumbs.count - 1, width > bounds.width {
                width -= crumbs[end].wantedWidth + Self.arrowWidth
                end += 1
            }
            hidden = 1..<end
        }
        overflow.isHidden = hidden == nil
        var x: CGFloat = 0
        for (index, crumb) in crumbs.enumerated() {
            let isFolded = hidden?.contains(index) ?? false
            crumb.isHidden = isFolded
            if index < arrows.count { arrows[index].isHidden = isFolded }
            if isFolded {
                if index == hidden?.lowerBound {
                    overflow.frame = NSRect(x: x, y: 0, width: overflow.wantedWidth, height: bounds.height)
                    x += overflow.wantedWidth
                    arrows[index].isHidden = false
                    arrows[index].frame = NSRect(x: x, y: 0, width: Self.arrowWidth, height: bounds.height)
                    x += Self.arrowWidth
                }
                continue
            }
            let isLast = index == crumbs.count - 1
            let width = isLast ? min(crumb.wantedWidth, max(30, bounds.width - x)) : crumb.wantedWidth
            crumb.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
            if index < arrows.count {
                arrows[index].frame = NSRect(x: x, y: 0, width: Self.arrowWidth, height: bounds.height)
                x += Self.arrowWidth
            }
        }
    }

    private func showHidden() {
        let menu = NSMenu()
        for crumb in crumbs where crumb.isHidden { menu.addItem(pane.folderMenuItem(crumb.path)) }
        menu.popUp(positioning: nil, at: NSPoint(x: overflow.frame.minX, y: bounds.maxY + 4), in: self)
    }

    private func showSiblings(in folder: String, from arrow: NSView) {
        pane.becomeActive()
        let menu = NSMenu()
        let folders = ((try? DirectoryReader.contents(of: folder)) ?? []).filter { $0.isFolder && (!$0.isHidden || Preferences.shared.showsHidden) }
        for item in Sorter.sort(folders, by: SortOrder()).prefix(400) {
            let entry = pane.folderMenuItem(item.path)
            entry.state = PathTools.isSameOrInside(path, item.path) ? .on : .off
            menu.addItem(entry)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "Aucun sous-dossier", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: arrow.frame.minX, y: bounds.maxY + 4), in: self)
    }
}

/// Une étape du chemin.
private final class Crumb: NSView {
    let path: String
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let isCurrent: Bool
    private var isHovered = false { didSet { needsDisplay = true } }
    private var isTargeted = false { didSet { needsDisplay = true } }
    var onClick: ((NSEvent) -> Void)?
    var onMenu: (() -> NSMenu?)?
    var onDrop: ((any NSDraggingInfo) -> Bool)?
    var onSpring: ((Bool) -> Void)?

    init(path: String, title: String, symbol: String?, isCurrent: Bool) {
        self.path = path
        self.isCurrent = isCurrent
        super.init(frame: .zero)
        label.stringValue = title
        label.font = .systemFont(ofSize: 13.5, weight: isCurrent ? .semibold : .regular)
        label.textColor = isCurrent ? .labelColor : .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.isHidden = title.isEmpty
        addSubview(label)
        if let symbol {
            icon.image = .symbol(symbol, size: 12.5, weight: isCurrent ? .semibold : .medium)
            icon.contentTintColor = isCurrent ? .labelColor : .secondaryLabelColor
            addSubview(icon)
        }
        if !path.isEmpty { registerForDraggedTypes(DropLogic.types) }
        toolTip = path.isEmpty ? nil : PathTools.abbreviated(path)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title.isEmpty ? PathTools.name(of: path) : title)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var wantedWidth: CGFloat {
        let text = label.isHidden ? 0 : label.fullWidth
        let image: CGFloat = icon.image == nil ? 0 : 17
        return text + image + (icon.image != nil && !label.isHidden ? 5 : 0) + 12
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 6
        if icon.image != nil {
            icon.frame = NSRect(x: x, y: bounds.midY - 9, width: 17, height: 18)
            x += 22
        }
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: x, y: (bounds.midY - height / 2).rounded(), width: max(0, bounds.width - x - 4), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered || isTargeted else { return }
        (isTargeted ? NSColor.controlAccentColor.withAlphaComponent(0.3) : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 7, yRadius: 7).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
    override func accessibilityPerformPress() -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        onClick?(event)
        return true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = DropLogic.operation(for: sender, into: path)
        isTargeted = operation != []
        onSpring?(isTargeted)
        return operation
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isTargeted = false
        onSpring?(false)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTargeted = false
        onSpring?(false)
        return onDrop?(sender) ?? false
    }
}

private final class CrumbArrow: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView(image: .symbol("chevron.right", size: 8, weight: .bold, label: "Dossiers voisins"))
    private var isHovered = false {
        didSet { icon.contentTintColor = isHovered ? .labelColor : .tertiaryLabelColor }
    }

    init() {
        super.init(frame: .zero)
        icon.contentTintColor = .tertiaryLabelColor
        addSubview(icon)
        toolTip = "Dossiers voisins"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() {
        super.layout()
        icon.frame = bounds
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
