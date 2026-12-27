import AppKit
import FoldCore

/// Ce qu'un panneau attend d'une présentation (liste, grille ou colonnes).
protocol FileView: NSViewController {
    func apply(_ update: PaneModel.Update)
    /// Reporte la sélection du modèle dans la vue.
    func syncSelection(scrolling: Bool)
    func focus()
    func beginRenaming(_ path: String)
    /// Où se trouve l'icône d'un élément à l'écran, pour l'animation de Coup d'œil.
    func iconFrameOnScreen(of path: String) -> NSRect?
    func iconImage(of path: String) -> NSImage?
}

/// Champ de renommage posé par-dessus une liste ou une grille.
/// Il ne vit pas dans la cellule : une mise à jour de la liste ne l'interrompt donc pas.
final class RenameField: NSTextField, NSTextFieldDelegate {
    enum Exit { case commit(String), cancel, commitAndContinue(String, backward: Bool) }

    /// Marge entre le bord du champ et le texte.
    static let inset: CGFloat = 5

    let path: String
    private let original: String
    private let onExit: (Exit) -> Void
    private var isDone = false

    override class var cellClass: AnyClass? { get { CenteredCell.self } set {} }

    init(item: FileItem, alignment: NSTextAlignment = .left, onExit: @escaping (Exit) -> Void) {
        path = item.path
        original = PathTools.displayName(item.name)
        self.onExit = onExit
        super.init(frame: .zero)
        stringValue = original
        font = Theme.nameFont
        self.alignment = alignment
        isBordered = false
        isBezeled = false
        focusRingType = .none
        drawsBackground = true
        backgroundColor = Theme.background
        cell?.isScrollable = alignment == .left
        cell?.wraps = alignment != .left
        cell?.usesSingleLineMode = alignment == .left
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        delegate = self
        setAccessibilityLabel("Nouveau nom")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Prend le clavier et sélectionne le nom sans son extension.
    func start(selectingWholeName: Bool) {
        window?.makeFirstResponder(self)
        guard let editor = currentEditor() else { return }
        let base = selectingWholeName ? original : PathTools.splitName(original).base
        editor.selectedRange = NSRange(location: 0, length: base.utf16.count)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finish(.commit(stringValue))
        case #selector(NSResponder.cancelOperation(_:)): finish(.cancel)
        case #selector(NSResponder.insertTab(_:)): finish(.commitAndContinue(stringValue, backward: false))
        case #selector(NSResponder.insertBacktab(_:)): finish(.commitAndContinue(stringValue, backward: true))
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finish(.commit(stringValue)) }

    private func finish(_ exit: Exit) {
        guard !isDone else { return }
        if case .commit(let name) = exit, let problem = UniqueName.problem(with: name), name != original {
            // Entrée sur un nom impossible : on reste, avec l'explication.
            if window?.firstResponder === currentEditor() {
                shake()
                toolTip = problem
                return
            }
            isDone = true
            onExit(.cancel)
            return
        }
        isDone = true
        onExit(exit)
    }

    private func shake() {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, -6, 6, -4, 4, 0]
        animation.duration = 0.28
        layer?.add(animation, forKey: "shake")
        NSSound.beep()
    }
}

/// Centre le texte en hauteur : le nom ne bouge pas d'un pixel quand la saisie commence.
private final class CenteredCell: NSTextFieldCell {
    private var isPlacingEditor = false

    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
        let area = super.drawingRect(forBounds: bounds)
        guard !isPlacingEditor else { return area }
        guard usesSingleLineMode, let font else { return area.insetBy(dx: 2, dy: 1) }
        let height = ceil(font.ascender - font.descender + font.leading)
        return NSRect(x: area.minX + RenameField.inset, y: bounds.midY - (height / 2).rounded(), width: area.width - RenameField.inset * 2, height: height)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        let area = drawingRect(forBounds: frame)
        isPlacingEditor = true
        super.select(withFrame: area, in: view, editor: editor, delegate: delegate, start: start, length: length)
        isPlacingEditor = false
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        let area = drawingRect(forBounds: frame)
        isPlacingEditor = true
        super.edit(withFrame: area, in: view, editor: editor, delegate: delegate, event: event)
        isPlacingEditor = false
    }
}
