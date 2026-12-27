import AppKit
import FoldCore

/// Les grandes familles de fichiers, pour la couleur des cases et la légende.
nonisolated enum MapCategory: CaseIterable, Hashable, Sendable {
    case folder, image, video, audio, pdf, document, code, archive, application, other

    init(_ item: FileItem) {
        self = item.kind == .folder ? .folder : MapCategory(TypeCatalog.info(for: item).category)
    }

    init(_ category: TypeInfo.Category) {
        switch category {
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

/// Une case de la carte : un élément, avec son poids et, pour un dossier analysé, la liste de ses enfants.
struct MapEntry {
    /// Chemin de l'élément ; `nil` pour le bloc des petits fichiers, qui ne s'ouvre pas.
    let path: String?
    /// Stable d'un calcul à l'autre, même si les tailles bougent.
    let id: String
    let title: String
    let detail: String
    /// Poids dans la mise en page : la taille en octets, ou une estimation tant qu'elle est inconnue.
    let weight: Double
    let category: MapCategory
    let isFolder: Bool
    /// Taille pas encore connue : la case est dessinée plus pâle.
    let isEstimate: Bool
    /// Les enfants d'un dossier. Calculés seulement quand la case est assez grande pour les montrer.
    let children: (() -> [MapEntry])?
}

/// Carte en mosaïque : un rectangle par élément, de surface proportionnelle à sa taille.
/// Dans une analyse complète, les dossiers contiennent leurs propres éléments, et ainsi de suite.
/// Un clic sur un dossier y entre ; un double clic sur un fichier l'ouvre dans Fold.
final class TreemapView: NSView {
    var entries: [MapEntry] = [] {
        didSet { relayout() }
    }

    /// Texte affiché à la place de la carte quand il n'y a rien à montrer.
    var emptyMessage: String? {
        didSet { needsDisplay = true }
    }

    var onHover: ((MapEntry?) -> Void)?
    var onEnter: ((MapEntry) -> Void)?
    var onOpen: ((MapEntry) -> Void)?
    var onBack: (() -> Void)?
    var menuProvider: ((MapEntry) -> NSMenu?)?
    /// Les éléments de premier niveau que la carte ne peut pas nommer : à lister à part.
    var onSmallEntries: (([MapEntry]) -> Void)?

    private struct Tile {
        let entry: MapEntry
        let rect: CGRect
        /// 0 pour les éléments du dossier affiché, 1 pour leurs enfants, et ainsi de suite.
        let depth: Int
        /// Vrai quand des enfants sont dessinés à l'intérieur : la case devient un cadre.
        let isContainer: Bool
    }

    /// Dans l'ordre de dessin : un dossier avant ses enfants, de sorte que le dernier qui contient un point est le plus profond.
    private var tiles: [Tile] = []
    private var hoveredID: String? { didSet { if hoveredID != oldValue { needsDisplay = true } } }
    private var selectedID: String? { didSet { if selectedID != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    private static let padding: CGFloat = 10
    private static let inset: CGFloat = 1
    private static let cornerRadius: CGFloat = 6
    /// En dessous de cette surface, une case n'est même pas dessinée.
    private static let minimumArea: CGFloat = 9
    /// Un dossier n'accueille ses enfants que s'il est assez grand pour les montrer.
    private static let nestWidth: CGFloat = 96
    private static let nestHeight: CGFloat = 72
    private static let headerHeight: CGFloat = 20
    /// La profondeur est surtout limitée par la taille : une case trop petite n'accueille pas ses enfants.
    private static let maximumDepth = 12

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
        tiles = []
        place(entries, in: bounds.insetBy(dx: Self.padding, dy: Self.padding), depth: 0)

        // Un élément de premier niveau sans nom lisible est listé à part : aucun ne disparaît sans être affiché.
        let named = Set(tiles.filter { $0.depth == 0 && Self.canShowName($0.rect) }.map(\.entry.id))
        onSmallEntries?(entries.filter { !named.contains($0.id) })

        if let hoveredID, !tiles.contains(where: { $0.entry.id == hoveredID }) {
            self.hoveredID = nil
            onHover?(nil)
        }
        if let selectedID, !tiles.contains(where: { $0.entry.id == selectedID }) {
            self.selectedID = nil
        }
        needsDisplay = true
    }

    /// Dispose `entries` dans `rect`, puis les enfants des dossiers assez grands dans leur propre case.
    private func place(_ entries: [MapEntry], in rect: CGRect, depth: Int) {
        guard !entries.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let cells = Treemap.layout(entries.map(\.weight), in: rect)
        for (index, entry) in entries.enumerated() {
            let cell = cells[index]
            guard cell.width * cell.height >= Self.minimumArea else { continue }
            let nests = depth < Self.maximumDepth && entry.isFolder && entry.children != nil
                && cell.width >= Self.nestWidth && cell.height >= Self.nestHeight
            tiles.append(Tile(entry: entry, rect: cell, depth: depth, isContainer: nests))
            guard nests, let children = entry.children else { continue }
            let inner = CGRect(
                x: cell.minX + 4, y: cell.minY + Self.headerHeight,
                width: cell.width - 8, height: cell.height - Self.headerHeight - 4
            )
            place(children(), in: inner, depth: depth + 1)
        }
    }

    /// Reprend les seuils de `drawLabel` : sous cette taille, la case n'affiche pas son nom.
    private static func canShowName(_ tile: CGRect) -> Bool {
        tile.width >= 70 && tile.height >= 32
    }

    private func entry(at point: NSPoint) -> MapEntry? {
        tiles.last(where: { $0.rect.contains(point) })?.entry
    }

    // MARK: - Dessin

    override func draw(_ dirtyRect: NSRect) {
        guard !tiles.isEmpty else {
            drawEmptyMessage()
            return
        }
        for tile in tiles where tile.rect.intersects(dirtyRect) {
            drawTile(tile)
        }
    }

    private func drawTile(_ tile: Tile) {
        let entry = tile.entry
        let rect = tile.rect.insetBy(dx: Self.inset, dy: Self.inset)
        let isHovered = entry.id == hoveredID
        let isSelected = entry.id == selectedID
        let shape = NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        let color = entry.category.color

        if tile.isContainer {
            // Un dossier qui contient d'autres cases : un cadre translucide, son nom dans l'en-tête.
            color.withAlphaComponent(isHovered ? 0.22 : 0.10).setFill()
            shape.fill()
            shape.lineWidth = 1
            color.withAlphaComponent(0.6).setStroke()
            shape.stroke()
            drawHeader(entry, in: rect)
        } else if entry.isEstimate {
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

        if !tile.isContainer {
            drawLabel(entry, in: rect.insetBy(dx: 8, dy: 6), onColor: !entry.isEstimate)
        }
    }

    private func drawHeader(_ entry: MapEntry, in rect: CGRect) {
        guard rect.width >= 60, rect.height >= 24 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: entry.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ])
        if rect.width >= 180, !entry.detail.isEmpty {
            text.append(NSAttributedString(string: "  " + entry.detail, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ]))
        }
        text.draw(with: NSRect(x: rect.minX + 6, y: rect.minY + 3, width: rect.width - 12, height: 16), options: [.usesLineFragmentOrigin])
    }

    private func drawLabel(_ entry: MapEntry, in rect: CGRect, onColor: Bool) {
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
        // Des éléments existent mais aucun n'a assez de place : la liste sous la carte les montre.
        let message = emptyMessage ?? (entries.isEmpty ? nil : "Aucun élément n’est assez grand pour la carte. La liste ci-dessous les montre tous.")
        guard let message else { return }
        let text = NSAttributedString(string: message, attributes: [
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
        let entry = entry(at: convert(event.locationInWindow, from: nil))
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
        guard let entry = entry(at: convert(event.locationInWindow, from: nil)) else {
            selectedID = nil
            return
        }
        selectedID = entry.id
        guard entry.path != nil else { return }
        if entry.isFolder {
            // Un double clic ne doit entrer qu'une fois : le second clic tombe déjà dans le nouveau dossier.
            if event.clickCount == 1 { onEnter?(entry) }
        } else if event.clickCount >= 2 {
            onOpen?(entry)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let entry = entry(at: convert(event.locationInWindow, from: nil)), entry.path != nil else { return }
        selectedID = entry.id
        if let menu = menuProvider?(entry) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    // MARK: - Clavier

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            // Retour, ou Entrée du pavé numérique : ouvrir l'élément sélectionné.
            if let entry = tiles.first(where: { $0.entry.id == selectedID })?.entry, entry.path != nil { onOpen?(entry) }
        case 51, 117:
            // Supprimer : remonter.
            onBack?()
        default:
            super.keyDown(with: event)
        }
    }
}
