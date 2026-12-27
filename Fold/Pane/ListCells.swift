import AppKit
import FoldCore

/// Fond d'une ligne : sélection arrondie, continue entre lignes voisines.
final class FileRowView: NSTableRowView {
    var inset = Theme.listInset
    var isPaneActive = true { didSet { if isPaneActive != oldValue { needsDisplay = true } } }
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
            (view(atColumn: 0) as? NameCell)?.isHovered = isHovered
        }
    }

    override var isOpaque: Bool { false }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered, !isSelected, !isTargetForDropOperation { fill(Theme.hover, top: true, bottom: true) }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        fill(Theme.selection(isActive: isPaneActive && (window?.isKeyWindow ?? false)), top: !isPreviousRowSelected, bottom: !isNextRowSelected)
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: 1), xRadius: Theme.selectionRadius, yRadius: Theme.selectionRadius)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    override var isEmphasized: Bool { didSet { needsDisplay = true } }

    private func fill(_ color: NSColor, top: Bool, bottom: Bool) {
        // Les coins ne s'arrondissent qu'aux extrémités d'un groupe de lignes sélectionnées.
        var rect = bounds.insetBy(dx: inset, dy: 0)
        let radius = Theme.selectionRadius
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        if !top { rect.origin.y -= radius; rect.size.height += radius }
        if !bottom { rect.size.height += radius }
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Cellule du nom : flèche, icône, nom, repères.
final class NameCell: NSTableCellView {
    private let chevron = NSButton()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    // La plupart des lignes n'en ont pas besoin : créés à la première utilisation, pour que
    // défiler vite reste léger.
    private var place: NSTextField?
    private var gitLabel: NSTextField?
    private var dot: NSView?
    private var cloud: NSImageView?

    private var row: PaneModel.Row?
    private var thumbnail: ThumbnailStore.Token?
    var onToggle: (() -> Void)?
    var isHovered = false { didSet { updateChevron() } }
    /// En colonnes : pas de dépliage, marges réduites, flèche à droite des dossiers.
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            updateChevron()
            needsLayout = true
        }
    }

    static let indent: CGFloat = 18

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("name")
        chevron.isBordered = false
        chevron.imagePosition = .imageOnly
        chevron.image = .symbol("chevron.right", size: 9, weight: .bold, label: "Déplier")
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.target = self
        chevron.action = #selector(toggle)
        chevron.refusesFirstResponder = true
        chevron.wantsLayer = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.usesSingleLineMode = true
        label.allowsExpansionToolTips = true
        label.font = Theme.nameFont
        for view in [chevron, icon, label] { addSubview(view) }
        textField = label
        imageView = icon
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(_ row: PaneModel.Row, in model: PaneModel, isCut: Bool) {
        let item = row.item
        let isSameItem = self.row?.item.path == item.path
        self.row = row

        label.attributedStringValue = Self.title(item, highlights: model.highlights[item.path] ?? [])
        label.setAccessibilityLabel(item.displayName)
        updatePlace(item, model)
        updateMarks(item)
        chevron.isHidden = !item.isFolder || !model.query.isEmpty
        setChevron(open: row.isExpanded, animated: isSameItem)
        updateGit(model)

        // Coupé, masqué : l'élément est là, mais en retrait.
        let alpha: CGFloat = isCut ? 0.4 : (item.isHidden ? 0.55 : 1)
        icon.alphaValue = alpha
        label.alphaValue = alpha

        thumbnail?.cancel()
        thumbnail = nil
        let size = Theme.listIconSize
        if TypeCatalog.info(for: item).hasVisualPreview {
            if let image = ThumbnailStore.shared.cached(item, size: 32) {
                show(image, isPreview: true)
            } else {
                if !isSameItem { show(IconStore.shared.generic(for: item), isPreview: false) }
                thumbnail = ThumbnailStore.shared.request(item, size: 32) { [weak self] image in
                    guard self?.row?.item.path == item.path else { return }
                    self?.show(image, isPreview: true)
                }
            }
        } else {
            show(IconStore.shared.icon(for: item, size: size), isPreview: false)
            IconStore.shared.refine(item, size: size) { [weak self] image in
                guard self?.row?.item.path == item.path else { return }
                self?.show(image, isPreview: false)
            }
        }
        updateChevron()
        needsLayout = true
    }

    /// En recherche, le dossier où se trouve l'élément.
    private func updatePlace(_ item: FileItem, _ model: PaneModel) {
        var text = ""
        if model.scope != .here, !model.query.isEmpty {
            let folder = PathTools.parent(of: item.path)
            text = folder == model.path ? "" : String(folder.dropFirst(model.path == "/" ? 1 : model.path.count + 1))
        }
        guard !text.isEmpty || place != nil else { return }
        let field = place ?? {
            let field = NSTextField(labelWithString: "")
            field.font = .systemFont(ofSize: 11)
            field.textColor = .tertiaryLabelColor
            field.lineBreakMode = .byTruncatingHead
            field.cell?.usesSingleLineMode = true
            addSubview(field)
            place = field
            return field
        }()
        field.stringValue = text
    }

    /// Étiquette du Finder et fichier resté dans le cloud.
    private func updateMarks(_ item: FileItem) {
        if item.label != 0, dot == nil {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.cornerRadius = 4
            addSubview(view)
            dot = view
        }
        dot?.isHidden = item.label == 0
        dot?.layer?.backgroundColor = Theme.labelColors[Int(item.label)].cgColor
        if item.isCloudOnly, cloud == nil {
            let view = NSImageView(image: .symbol("icloud.and.arrow.down", size: 11, weight: .regular, label: "Dans le cloud"))
            view.contentTintColor = .tertiaryLabelColor
            addSubview(view)
            cloud = view
        }
        cloud?.isHidden = !item.isCloudOnly
    }

    func updateGit(_ model: PaneModel) {
        guard let item = row?.item, let state = model.git?.states[item.path] else {
            gitLabel?.isHidden = true
            return
        }
        let gitLabel = gitLabel ?? {
            let field = NSTextField(labelWithString: "")
            field.font = .monospacedSystemFont(ofSize: 10.5, weight: .semibold)
            field.alignment = .center
            field.cell?.usesSingleLineMode = true
            addSubview(field)
            self.gitLabel = field
            return field
        }()
        gitLabel.isHidden = false
        // Un dossier montre un point : la lettre n'a de sens que pour un fichier.
        gitLabel.stringValue = item.isFolder ? "•" : state.letter
        gitLabel.textColor = switch state {
        case .untracked, .added: .systemGreen
        case .modified, .renamed: .systemOrange
        case .deleted, .conflicted: .systemRed
        }
        gitLabel.toolTip = state.title
        needsLayout = true
    }

    private func show(_ image: NSImage, isPreview: Bool) {
        if icon.image !== image { icon.image = image }
        icon.layer?.cornerRadius = isPreview ? 2.5 : 0
        icon.layer?.masksToBounds = isPreview
        icon.layer?.borderWidth = isPreview ? 0.5 : 0
        if isPreview { effectiveAppearance.performAsCurrentDrawingAppearance { icon.layer?.borderColor = Theme.hairline.cgColor } }
        isPreviewShown = isPreview
        needsLayout = true
    }
    private var isPreviewShown = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { icon.layer?.borderColor = Theme.hairline.cgColor }
    }

    /// Le nom d'abord, l'extension en retrait, les lettres trouvées en évidence.
    static func title(_ item: FileItem, highlights: [NSRange], font: NSFont = Theme.nameFont, alignment: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        style.alignment = alignment
        let shown = item.displayName
        let text = NSMutableAttributedString(string: shown, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        if !item.isFolder, item.localizedName == nil {
            let ext = PathTools.fileExtension(of: shown)
            if !ext.isEmpty {
                let length = ext.utf16.count + 1
                text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: text.length - length, length: length))
            }
        }
        for range in highlights where range.location + range.length <= text.length {
            text.addAttributes([
                .font: NSFont.systemFont(ofSize: font.pointSize, weight: .bold), .foregroundColor: NSColor.controlAccentColor,
            ], range: range)
        }
        return text
    }

    private func updateChevron() {
        chevron.alphaValue = isCompact ? 0.8 : (isHovered || row?.isExpanded == true ? 1 : 0)
        chevron.isEnabled = !isCompact
    }

    private func setChevron(open: Bool, animated: Bool) {
        let angle: CGFloat = open ? 90 : 0
        guard chevron.frameCenterRotation != angle else { return }
        if animated {
            NSAnimationContext.fluid(0.18) { _ in chevron.animator().frameCenterRotation = angle }
        } else {
            chevron.frameCenterRotation = angle
        }
    }

    @objc private func toggle() { onToggle?() }

    override func layout() {
        super.layout()
        let height = bounds.height
        func centered(_ view: NSView, x: CGFloat, width: CGFloat, height viewHeight: CGFloat) {
            view.frame = NSRect(x: x, y: ((height - viewHeight) / 2).rounded(), width: max(0, width), height: viewHeight)
        }
        var x = isCompact ? 13 : Theme.listInset + 5 + CGFloat(row?.depth ?? 0) * Self.indent
        var right = bounds.width - (isCompact ? 12 : 8)
        let rotation = chevron.frameCenterRotation
        chevron.frameCenterRotation = 0
        if isCompact {
            if !chevron.isHidden { right -= 12 }
            centered(chevron, x: right, width: 12, height: 14)
        } else {
            centered(chevron, x: x, width: 14, height: 14)
            x += 16
        }
        chevron.frameCenterRotation = rotation
        // L'aperçu épouse les proportions de l'image, pour que son liseré tombe juste.
        let side = Theme.listIconSize
        let fitted = isPreviewShown ? (icon.image?.size ?? .zero).fitted(in: side) : NSSize(width: side, height: side)
        centered(icon, x: x + (side - fitted.width) / 2, width: fitted.width, height: fitted.height)
        x += side + 7

        if let gitLabel, !gitLabel.isHidden {
            right -= 16
            centered(gitLabel, x: right, width: 16, height: 14)
            right -= 4
        }
        let extras: CGFloat = (dot?.isHidden == false ? 14 : 0) + (cloud?.isHidden == false ? 20 : 0)
        let labelHeight = label.intrinsicContentSize.height
        let wanted = ceil(label.attributedStringValue.size().width) + 4
        let labelWidth = min(wanted, max(20, right - x - extras))
        centered(label, x: x - 2, width: labelWidth, height: labelHeight)
        x += labelWidth + 4
        if let dot, !dot.isHidden {
            centered(dot, x: x, width: 8, height: 8)
            x += 14
        }
        if let cloud, !cloud.isHidden {
            centered(cloud, x: x, width: 16, height: 14)
            x += 20
        }
        if let place {
            place.isHidden = place.stringValue.isEmpty || right - x < 40
            if !place.isHidden { centered(place, x: x + 4, width: right - x - 4, height: place.intrinsicContentSize.height) }
        }
    }

    /// Zone du nom, dans les coordonnées de `view`. Sert au renommage et au clic lent.
    func labelFrame(in view: NSView) -> NSRect { convert(label.frame, to: view) }
    func iconFrame(in view: NSView?) -> NSRect { convert(icon.frame, to: view) }
    var iconImage: NSImage? { icon.image }
    var isLabelHidden: Bool {
        get { label.isHidden }
        set { label.isHidden = newValue }
    }
}

/// Cellule de texte secondaire : date, type.
final class DetailCell: NSTableCellView, NSViewToolTipOwner {
    private let label = NSTextField(labelWithString: "")
    private var date: TimeInterval?
    private var tipBounds = NSRect.zero

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("detail")
        label.font = Theme.detailFont
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        addSubview(label)
        textField = label
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String) {
        date = nil
        label.stringValue = text
    }

    func show(date: TimeInterval) {
        self.date = date
        label.stringValue = Formatting.date(date)
    }

    /// Date exacte au survol, écrite seulement si on la demande.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        date.map(Formatting.fullDate) ?? label.stringValue
    }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 4, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 12, height: height)
        if tipBounds != bounds {
            tipBounds = bounds
            removeAllToolTips()
            addToolTip(bounds, owner: self, userData: nil)
        }
    }
}

/// Cellule de taille. Une fine barre situe l'élément par rapport au plus gros du dossier.
final class SizeCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let bar = CALayer()
    private var fraction: CGFloat = 0

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("size")
        wantsLayer = true
        layer?.addSublayer(bar)
        bar.cornerRadius = 1
        label.font = Theme.detailFont
        label.alignment = .right
        label.cell?.usesSingleLineMode = true
        addSubview(label)
        textField = label
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(_ text: String, isProvisional: Bool, fraction: CGFloat) {
        label.stringValue = text
        label.textColor = isProvisional ? .tertiaryLabelColor : .secondaryLabelColor
        self.fraction = fraction
        needsLayout = true
    }

    override func updateLayer() {}

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        let right = bounds.width - Theme.listInset - 8
        label.frame = NSRect(x: 0, y: ((bounds.height - height) / 2).rounded(), width: right, height: height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bar.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        }
        let full = max(0, right - 6)
        let width = fraction > 0 ? max(2, full * fraction) : 0
        bar.frame = CGRect(x: right - width, y: 3, width: width, height: 2)
        CATransaction.commit()
    }
}
