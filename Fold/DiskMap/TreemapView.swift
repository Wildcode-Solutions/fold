import AppKit
import FoldCore

/// Les grandes familles de fichiers, pour la couleur des cases et la légende.
enum MapCategory: CaseIterable, Hashable {
    case folder, image, video, audio, pdf, document, code, archive, application, other

    init(_ item: FileItem) {
        if item.kind == .folder {
            self = .folder
            return
        }
        switch TypeCatalog.info(for: item).category {
        case .image: self = .image
        case .video: self = .video
        case .audio: self = .audio
        case .pdf: self = .pdf
        case .document: self = .document
        case .code: self = .code
        case .archive: self = .archive
        case .application: self = .application
        case .font, .model, .other: self = .other
        }
    }

    var title: String {
        switch self {
        case .folder: "Dossiers"
        case .image: "Images"
        case .video: "Vidéos"
        case .audio: "Audio"
        case .pdf: "PDF"
        case .document: "Documents"
        case .code: "Code"
        case .archive: "Archives"
        case .application: "Applications"
        case .other: "Autres"
        }
    }

    var color: NSColor {
        switch self {
        case .folder: .systemBlue
        case .image: .systemTeal
        case .video: .systemPurple
        case .audio: .systemPink
        case .pdf: .systemRed
        case .document: .systemOrange
        case .code: .systemGreen
        case .archive: .systemBrown
        case .application: .systemIndigo
        case .other: .systemGray
        }
    }
}

/// Une case de la carte : un élément, ou le reste regroupé.
struct MapEntry {
    enum Content {
        case item(FileItem)
        /// Les plus petits éléments, réunis pour que la carte reste lisible.
        case others(count: Int)
    }

    let content: Content
    /// Poids dans la mise en page : la taille en octets, ou une estimation tant qu'elle est inconnue.
    let weight: Double
    let title: String
    let detail: String
    let category: MapCategory
    /// Taille pas encore connue : la case est dessinée plus pâle.
    let isEstimate: Bool

    var item: FileItem? {
        if case .item(let item) = content { item } else { nil }
    }

    /// Stable d'un calcul à l'autre, même si les tailles bougent.
    var id: String {
        switch content {
        case .item(let item): item.path
        case .others: "…"
        }
    }
}

/// Carte en mosaïque : un rectangle par élément, de surface proportionnelle à sa taille.
/// Un clic sur un dossier y entre ; un double clic sur un fichier l'ouvre dans Fold.
final class TreemapView: NSView {
    var entries: [MapEntry] = [] {
        didSet {
            if let hoveredID, !entries.contains(where: { $0.id == hoveredID }) { self.hoveredID = nil; onHover?(nil) }
            if let selectedID, !entries.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            relayout()
        }
    }

    /// Texte affiché à la place de la carte quand il n'y a rien à montrer.
    var emptyMessage: String? {
        didSet { needsDisplay = true }
    }

    var onHover: ((MapEntry?) -> Void)?
    var onEnter: ((FileItem) -> Void)?
    var onOpen: ((FileItem) -> Void)?
    var onBack: (() -> Void)?
    var menuProvider: ((FileItem) -> NSMenu?)?

    private var tiles: [(index: Int, rect: CGRect)] = []
    private var hoveredID: String? { didSet { if hoveredID != oldValue { needsDisplay = true } } }
    private var selectedID: String? { didSet { if selectedID != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    private static let padding: CGFloat = 10
    private static let inset: CGFloat = 1
    private static let cornerRadius: CGFloat = 6
    /// En dessous de cette surface, une case n'est même pas dessinée.
    private static let minimumArea: CGFloat = 6

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    private func relayout() {
        let rects = Treemap.layout(entries.map(\.weight), in: bounds.insetBy(dx: Self.padding, dy: Self.padding))
        tiles = rects.indices.compactMap { index in
            let rect = rects[index]
            guard rect.width * rect.height >= Self.minimumArea else { return nil }
            return (index, rect)
        }
        needsDisplay = true
    }

    private func tile(at point: NSPoint) -> MapEntry? {
        guard let hit = tiles.last(where: { $0.rect.contains(point) }) else { return nil }
        return entries[hit.index]
    }

    // MARK: - Dessin

    override func draw(_ dirtyRect: NSRect) {
        guard !tiles.isEmpty else {
            drawEmptyMessage()
            return
        }
        for (index, rect) in tiles where rect.intersects(dirtyRect) {
            let entry = entries[index]
            drawTile(entry, in: rect.insetBy(dx: Self.inset, dy: Self.inset))
        }
    }

    private func drawTile(_ entry: MapEntry, in rect: NSRect) {
        let isHovered = entry.id == hoveredID
        let isSelected = entry.id == selectedID
        let shape = NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        let color = entry.category.color

        if entry.isEstimate {
            color.withAlphaComponent(isHovered ? 0.3 : 0.16).setFill()
            shape.fill()
            shape.lineWidth = 1
            shape.setLineDash([4, 3], count: 2, phase: 0)
            color.withAlphaComponent(0.55).setStroke()
            shape.stroke()
        } else {
            color.withAlphaComponent(isHovered ? 1 : 0.84).setFill()
            shape.fill()
        }

        if isSelected || isHovered {
            shape.lineWidth = isSelected ? 2.5 : 1.5
            NSColor.white.withAlphaComponent(isSelected ? 0.95 : 0.6).setStroke()
            shape.stroke()
        }

        drawLabel(entry, in: rect.insetBy(dx: 8, dy: 6), onColor: !entry.isEstimate)
    }

    private func drawLabel(_ entry: MapEntry, in rect: NSRect, onColor: Bool) {
        guard rect.width >= 52, rect.height >= 18 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let textColor: NSColor = onColor ? .white : .labelColor
        let title = NSAttributedString(string: entry.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: textColor,
            .paragraphStyle: style,
        ])
        title.draw(with: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 16), options: [.usesLineFragmentOrigin])

        guard rect.height >= 36, !entry.detail.isEmpty else { return }
        let detail = NSAttributedString(string: entry.detail, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: onColor ? NSColor.white.withAlphaComponent(0.85) : NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ])
        detail.draw(with: NSRect(x: rect.minX, y: rect.minY + 17, width: rect.width, height: 14), options: [.usesLineFragmentOrigin])
    }

    private func drawEmptyMessage() {
        guard let emptyMessage else { return }
        let text = NSAttributedString(string: emptyMessage, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    // MARK: - Souris

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let entry = tile(at: convert(event.locationInWindow, from: nil))
        guard entry?.id != hoveredID else { return }
        hoveredID = entry?.id
        onHover?(entry)
    }

    override func mouseExited(with event: NSEvent) {
        guard hoveredID != nil else { return }
        hoveredID = nil
        onHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let entry = tile(at: convert(event.locationInWindow, from: nil)) else {
            selectedID = nil
            return
        }
        selectedID = entry.id
        guard let item = entry.item else { return }
        if item.kind == .folder {
            // Un double clic ne doit entrer qu'une fois : le second clic tombe déjà dans le nouveau dossier.
            if event.clickCount == 1 { onEnter?(item) }
        } else if event.clickCount >= 2 {
            onOpen?(item)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let entry = tile(at: convert(event.locationInWindow, from: nil)), let item = entry.item else { return }
        selectedID = entry.id
        if let menu = menuProvider?(item) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    // MARK: - Clavier

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            // Retour, ou Entrée du pavé numérique : ouvrir l'élément sélectionné.
            if let item = entries.first(where: { $0.id == selectedID })?.item { onOpen?(item) }
        case 51, 117:
            // Supprimer : remonter.
            onBack?()
        default:
            super.keyDown(with: event)
        }
    }
}
