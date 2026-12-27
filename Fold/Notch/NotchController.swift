import AppKit
import FoldCore
import Observation
import SwiftUI

/// L'encoche devient une zone de survol. Passez le pointeur dessus : l'étagère, les dossiers
/// récents et l'espace disque apparaissent. On peut aussi y déposer des fichiers pour l'étagère.
/// Désactivé par défaut ; ne fait rien sur un écran sans encoche.
@MainActor
final class NotchController {
    static let shared = NotchController()

    /// Largeur de la zone ouverte, centrée sous l'encoche : plus large quand la météo a sa colonne.
    private static var openWidth: CGFloat { Preferences.shared.showsWeather ? 720 : 560 }
    /// Hauteur du contenu, sous l'encoche, marge du haut comprise.
    private static let contentHeight: CGFloat = 170
    /// Un passage rapide du pointeur ne doit pas ouvrir la zone.
    private static let openDelay: Duration = .milliseconds(120)
    /// Le temps de revenir dans la zone, sans qu'elle se referme.
    private static let closeDelay: Duration = .milliseconds(350)

    /// L'écran qui a une encoche, s'il y en a un.
    static var notchedScreen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }
    }

    private let model = NotchModel()
    private var panel: NotchPanel?
    private var pending: Task<Void, Never>?
    private var isPointerInside = false
    private var isDropping = false
    private var isOpen = false
    private var observing = false

    func start() {
        if !observing {
            observing = true
            let center = NotificationCenter.default
            center.addObserver(forName: .preferencesChanged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.apply() }
            }
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.apply() }
            }
        }
        apply()
    }

    /// Met la zone en place selon le réglage et l'écran disponible.
    private func apply() {
        guard Preferences.shared.showsNotch, let screen = Self.notchedScreen else {
            hide()
            return
        }
        let panel = self.panel ?? makePanel()
        model.notchHeight = Self.closedFrame(on: screen).height
        panel.setFrame(isOpen ? Self.openFrame(on: screen) : Self.closedFrame(on: screen), display: true)
        panel.orderFrontRegardless()
    }

    private func hide() {
        pending?.cancel()
        isOpen = false
        model.isOpen = false
        panel?.orderOut(nil)
    }

    // MARK: - Géométrie

    /// Exactement l'encoche : la zone fermée ne se voit pas, elle est noire comme elle.
    static func closedFrame(on screen: NSScreen) -> NSRect {
        let left = screen.auxiliaryTopLeftArea?.width ?? 0
        let right = screen.auxiliaryTopRightArea?.width ?? 0
        let height = screen.safeAreaInsets.top
        return NSRect(
            x: screen.frame.minX + left, y: screen.frame.maxY - height,
            width: screen.frame.width - left - right, height: height
        )
    }

    static func openFrame(on screen: NSScreen) -> NSRect {
        let closed = closedFrame(on: screen)
        let height = closed.height + contentHeight
        return NSRect(x: closed.midX - openWidth / 2, y: screen.frame.maxY - height, width: openWidth, height: height)
    }

    // MARK: - Ouverture

    private func makePanel() -> NotchPanel {
        let panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Au-dessus de la barre des menus, pour pouvoir recouvrir l'encoche.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let hosting = NSHostingView(rootView: NotchView(model: model))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.unregisterDraggedTypes()

        let surface = NotchSurfaceView(content: hosting)
        surface.autoresizingMask = [.width, .height]
        surface.onPointer = { [weak self] inside in self?.pointerChanged(inside) }
        surface.onDrag = { [weak self] inside in self?.dropTargetChanged(inside) }
        surface.onDrop = { [weak self] urls in self?.receiveDrop(urls) ?? false }
        panel.contentView = surface

        self.panel = panel
        return panel
    }

    private func pointerChanged(_ inside: Bool) {
        isPointerInside = inside
        if inside {
            schedule(after: Self.openDelay) { [weak self] in self?.setOpen(true) }
        } else {
            scheduleClose()
        }
    }

    private func dropTargetChanged(_ inside: Bool) {
        isDropping = inside
        model.isDropTargeted = inside
        if inside {
            pending?.cancel()
            setOpen(true)
        } else {
            scheduleClose()
        }
    }

    private func receiveDrop(_ urls: [URL]) -> Bool {
        let paths = urls.filter(\.isFileURL).map(\.cleanPath)
        guard !paths.isEmpty else { return false }
        Shelf.shared.add(paths)
        isDropping = false
        model.isDropTargeted = false
        scheduleClose()
        return true
    }

    private func scheduleClose() {
        schedule(after: Self.closeDelay) { [weak self] in
            guard let self, !self.isPointerInside, !self.isDropping else { return }
            self.setOpen(false)
        }
    }

    private func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func setOpen(_ open: Bool) {
        guard let panel, let screen = panel.screen ?? Self.notchedScreen, open != isOpen else { return }
        isOpen = open
        if open { model.refresh() }
        model.isOpen = open
        let frame = open ? Self.openFrame(on: screen) : Self.closedFrame(on: screen)
        NSAnimationContext.fluid(0.28) { _ in
            panel.animator().setFrame(frame, display: true)
        }
    }

    // MARK: - Actions venues de la zone

    static func open(_ path: String) {
        (NSApp.delegate as? AppDelegate)?.openInFold(path)
    }

    static func showDiskMap() {
        (NSApp.delegate as? AppDelegate)?.showDiskMap(nil)
    }

    static func newWindow() {
        (NSApp.delegate as? AppDelegate)?.newWindow(nil)
    }

    #if DEBUG
    /// Pour le harnais de test : la colonne météo affiche une prévision d'exemple.
    static func showSampleWeather(_ forecast: Forecast) {
        shared.model.weather.showSample(forecast)
    }
    #endif
}

/// La fenêtre de l'encoche. Elle ne prend jamais le clavier, et peut recouvrir la barre des menus.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Surface de la zone : suit le pointeur, et accepte les fichiers glissés dessus.
final class NotchSurfaceView: NSView {
    var onPointer: ((Bool) -> Void)?
    var onDrag: ((Bool) -> Void)?
    var onDrop: (([URL]) -> Bool)?
    private var trackingArea: NSTrackingArea?

    init(content: NSView) {
        super.init(frame: .zero)
        content.frame = bounds
        addSubview(content)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDrag?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func draggingExited(_ sender: NSDraggingInfo?) { onDrag?(false) }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return onDrop?(urls) ?? false
    }
}

/// Ce que montre la zone ouverte. Les colonnes lisent directement l'étagère, qui est observable.
@MainActor
@Observable
final class NotchModel {
    var isOpen = false
    var isDropTargeted = false
    var notchHeight: CGFloat = 38
    var recents: [String] = []
    var volume: VolumeUsage?
    let weather = WeatherModel()

    /// Relu à chaque ouverture : les dossiers récents, l'espace disque et la météo sont toujours à jour.
    func refresh() {
        Shelf.shared.prune()
        recents = Array(Visits.shared.history.ranked().lazy.filter { PathTools.isDirectory($0) }.prefix(4))
        volume = VolumeUsage.of("/")
        weather.refreshIfNeeded()
    }
}
