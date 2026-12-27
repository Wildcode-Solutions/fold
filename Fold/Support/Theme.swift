import AppKit

/// Mesures et couleurs partagées. Peu de valeurs, réutilisées partout : c'est ce qui rend
/// l'ensemble calme.
enum Theme {
    /// Hauteur de l'en-tête, alignée sur les boutons de la fenêtre.
    static let headerHeight: CGFloat = 52
    static let listRowHeight: CGFloat = 28
    static let listIconSize: CGFloat = 18
    /// Marge entre le bord du panneau et la sélection.
    static let listInset: CGFloat = 10
    static let selectionRadius: CGFloat = 7
    /// Place laissée sous la liste pour la pastille flottante.
    static let bottomInset: CGFloat = 60

    static let background = NSColor.textBackgroundColor
    static let nameFont = NSFont.systemFont(ofSize: 13)
    static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let columnFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    static func selection(isActive: Bool) -> NSColor {
        isActive ? NSColor.controlAccentColor.withAlphaComponent(0.26) : NSColor.labelColor.withAlphaComponent(0.09)
    }

    static let hover = NSColor.labelColor.withAlphaComponent(0.05)
    static let hairline = NSColor.separatorColor

    /// Couleurs d'étiquette du Finder, dans l'ordre de leur numéro.
    static let labelColors: [NSColor] = [
        .clear, .systemGray, .systemGreen, .systemPurple, .systemBlue, .systemYellow, .systemRed, .systemOrange,
    ]
}

extension NSAnimationContext {
    /// Animation courte, supprimée si l'utilisateur a demandé moins de mouvement.
    static func fluid(_ duration: TimeInterval = 0.2, _ changes: (NSAnimationContext) -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            context.allowsImplicitAnimation = true
            changes(context)
        }, completionHandler: completion.map { action in { @Sendable in MainActor.assumeIsolated(action) } })
    }
}

extension NSTextField {
    /// Largeur nécessaire pour ne rien tronquer. `intrinsicContentSize` tombe parfois un point trop court.
    var fullWidth: CGFloat { ceil(attributedStringValue.size().width) + 5 }
}

extension NSScrollView {
    /// Position du contenu quand on est tout en haut. Négative si un en-tête flotte au-dessus.
    var topOffset: CGFloat { -contentView.contentInsets.top }

    /// Défile jusqu'à `offset` (compté depuis le haut du contenu), sans dépasser la fin.
    func scroll(toOffset offset: CGFloat) {
        let content = documentView?.frame.height ?? 0
        let bottom = max(topOffset, content - contentView.bounds.height + contentView.contentInsets.bottom)
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: min(bottom, topOffset + offset)))
        reflectScrolledClipView(contentView)
    }
}

extension NSImage {
    static func symbol(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .medium, label: String? = nil) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(configuration) ?? NSImage()
    }
}

/// Files d'attente pour les accès disque : jamais sur le fil principal, jamais dans le
/// groupe de fils de Swift Concurrency, qu'un disque réseau lent pourrait bloquer en entier.
nonisolated enum Disk {
    private static let fast = DispatchQueue(label: "fold.disk", qos: .userInitiated, attributes: .concurrent)
    private static let slow = DispatchQueue(label: "fold.disk.background", qos: .utility, attributes: .concurrent)

    static func run<T: Sendable>(background: Bool = false, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            (background ? slow : fast).async { continuation.resume(returning: work()) }
        }
    }
}

extension NSSize {
    /// Plus grande taille aux mêmes proportions qui tient dans un carré.
    func fitted(in side: CGFloat) -> NSSize {
        guard width > 0, height > 0 else { return NSSize(width: side, height: side) }
        let scale = side / max(width, height)
        return NSSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }
}
