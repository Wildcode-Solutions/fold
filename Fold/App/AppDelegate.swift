import AppKit
import FoldCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [MainWindowController] = []
    private var saveTask: Task<Void, Never>?
    private lazy var settings = SettingsWindow()
    private static let sessionName = "fenetres"

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotchController.shared.start()
        #if DEBUG
        if DebugHarness.start(openWindow: { self.openWindow($0) }) { return }
        #endif
        // Un dossier ouvert depuis une autre app a déjà sa fenêtre.
        guard windows.isEmpty else { return }
        let saved: [SavedWindow] = Storage.load(Self.sessionName) ?? []
        if saved.isEmpty { openWindow(.folder(PathTools.home)) } else { saved.map(revived).forEach { openWindow($0) } }
    }

    /// Un dossier supprimé depuis la dernière fois est remplacé par son plus proche parent.
    private func revived(_ saved: SavedWindow) -> SavedWindow {
        var window = saved
        for index in window.tabs.indices { window.tabs[index].paths = window.tabs[index].paths.map(PathTools.nearestExisting) }
        return window
    }

    @discardableResult
    func openWindow(_ saved: SavedWindow) -> MainWindowController {
        let controller = MainWindowController(saved)
        if saved.frame == nil, let front = windows.last?.window, let window = controller.window {
            // En cascade, sans recouvrir exactement la précédente.
            window.setFrame(front.frame.offsetBy(dx: 26, dy: -26), display: false)
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self else { return }
            // La dernière fenêtre fermée est aussi celle qu'on retrouvera.
            if self.windows.count > 1 { self.windows.removeAll { $0 === controller } } else { self.saveNow(); self.windows = [] }
            self.saveSession()
        }
        controller.onSessionChange = { [weak self] in self?.saveSession() }
        windows.append(controller)
        controller.showWindow(nil)
        return controller
    }

    private var frontWindow: MainWindowController? {
        (NSApp.mainWindow?.windowController ?? NSApp.keyWindow?.windowController) as? MainWindowController ?? windows.last
    }

    // MARK: - Ouvertures venues d'ailleurs

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL { openInFold(url.cleanPath) }
    }

    /// Montre un dossier, ou un fichier dans son dossier, dans la fenêtre de devant.
    func openInFold(_ path: String) {
        let isFolder = PathTools.isDirectory(path) && DirectoryReader.item(at: path)?.kind != .package
        let folder = isFolder ? path : PathTools.parent(of: path)
        if let front = frontWindow {
            front.workspace.addTab(path: folder, select: isFolder ? [] : [path])
            front.window?.makeKeyAndOrderFront(nil)
        } else {
            openWindow(.folder(folder))
        }
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, windows.isEmpty { newWindow(nil) }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // L'autorisation a pu être donnée pendant l'absence.
        let hadAccess = DiskAccess.isComplete
        DiskAccess.refresh()
        guard hadAccess != DiskAccess.isComplete else { return }
        for pane in windows.flatMap(\.workspace.tabs).flatMap(\.panes) where pane.isStarted { pane.model.refresh() }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.add("Nouvelle fenêtre", #selector(newWindow), self)
        return menu
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Commandes

    @objc func newWindow(_ sender: Any?) {
        let path = frontWindow?.workspace.activePane.model.path ?? PathTools.home
        openWindow(.folder(path))
    }

    @objc func openSettings(_ sender: Any?) { settings.show() }

    @objc func showDiskMap(_ sender: Any?) {
        DiskMapController.shared.show(root: frontWindow?.workspace.activePane.model.path ?? PathTools.home)
    }

    // MARK: - Quitter

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = OperationCenter.shared.running
        guard !running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = running.count == 1 ? "« \(running[0].title) » est en cours" : "\(running.count) opérations sont en cours"
        alert.informativeText = "Quitter les interrompt. Ce qui est déjà copié reste en place."
        alert.addButton(withTitle: "Continuer")
        alert.addButton(withTitle: "Interrompre et quitter")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        running.forEach { $0.control.cancel() }
        Task {
            // Laisse chaque opération effacer proprement ce qu'elle avait entamé.
            for _ in 0..<100 where !OperationCenter.shared.running.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { if !windows.isEmpty { saveNow() } }

    private func saveSession() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, !windows.isEmpty { saveNow() }
        }
    }

    private func saveNow() { Storage.save(windows.map(\.saved), Self.sessionName) }
}
