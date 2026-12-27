import AppKit
import FoldCore
import UniformTypeIdentifiers

/// Commandes appelées par les menus, les raccourcis et la palette.
extension PaneController {
    /// Où créer ou coller : dans le dossier affiché, ou à côté de la sélection en recherche.
    var targetFolder: String { model.path }

    private var selectedPaths: [String] { model.selectedItems.map(\.path) }

    // MARK: Naviguer

    @objc func goBack(_ sender: Any?) { model.go(by: -1) }
    @objc func goForward(_ sender: Any?) { model.go(by: 1) }
    @objc func goUp(_ sender: Any?) { model.openParent() }
    @objc func openRepresentedPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        open(path: path, inNewTab: NSEvent.modifierFlags.contains(.command))
    }
    @objc func goToHistory(_ sender: NSMenuItem) { model.go(by: sender.tag) }
    @objc func editPath(_ sender: Any?) { workspace?.showPalette(startingWith: PathTools.abbreviated(model.path) + (model.path == "/" ? "" : "/")) }

    // MARK: Ouvrir

    @objc func openSelection(_ sender: Any?) {
        let items = model.selectedItems
        if items.count == 1 { return open(items[0]) }
        // Plusieurs dossiers : chacun son onglet, le premier reste ici.
        for item in items where !item.isFolder { open(item) }
        for folder in items where folder.isFolder { open(path: folder.path, inNewTab: true) }
    }

    @objc func openInNewTab(_ sender: Any?) {
        for item in model.selectedItems where item.isFolder { open(path: item.path, inNewTab: true) }
    }

    @objc func openInOtherPane(_ sender: Any?) {
        guard let item = singleSelection, item.isFolder else { return }
        workspace?.openInOtherPane(item.path)
    }

    @objc func openWith(_ sender: NSMenuItem) {
        guard let application = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(model.selectedItems.map(\.url), withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func revealInFinder(_ sender: Any?) {
        let items = model.selectedItems
        NSWorkspace.shared.activateFileViewerSelecting(items.isEmpty ? [URL(filePath: model.path)] : items.map(\.url))
    }

    @objc func revealInFolder(_ sender: Any?) {
        guard let item = singleSelection else { return }
        open(path: PathTools.parent(of: item.path), select: [item.path])
    }

    @objc func openTerminal(_ sender: Any?) {
        let folder = singleSelection.flatMap { $0.isFolder ? $0.path : nil } ?? model.path
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(withBundleIdentifier: Preferences.shared.terminal)
            ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return NSSound.beep() }
        workspace.open([URL(filePath: folder, directoryHint: .isDirectory)], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Créer

    @objc func newFolder(_ sender: Any?) { createFolder(moving: []) }

    @objc func newFolderWithSelection(_ sender: Any?) { createFolder(moving: selectedPaths) }

    private func createFolder(moving: [String]) {
        OperationCenter.shared.perform(.createFolder(name: "dossier sans titre", in: targetFolder, moving: moving)) { [weak self] in
            self?.revealAndRename($0.results.first)
        }
    }

    @objc func newFile(_ sender: Any?) {
        OperationCenter.shared.perform(.createFile(name: "sans titre.txt", in: targetFolder, contents: Data())) { [weak self] in
            self?.revealAndRename($0.results.first)
        }
    }

    private func revealAndRename(_ path: String?) {
        guard let path else { return }
        model.reveal([path])
        Task {
            // La ligne apparaît après relecture du dossier : on attend qu'elle existe.
            for _ in 0..<40 {
                if model.indexes[path] != nil { break }
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard model.indexes[path] != nil else { return }
            content?.syncSelection(scrolling: true)
            content?.beginRenaming(path)
        }
    }

    // MARK: Modifier

    @objc func renameSelection(_ sender: Any?) {
        let items = model.selectedItems
        if items.count == 1 { return content?.beginRenaming(items[0].path) ?? () }
        guard items.count > 1 else { return }
        BatchRenameSheet.present(items, siblings: siblingNames(of: items), in: view.window) { [weak self] in self?.model.reveal($0) }
    }

    private func siblingNames(of items: [FileItem]) -> [String] {
        let folders = Set(items.map { PathTools.parent(of: $0.path) })
        return folders.flatMap { (try? DirectoryReader.read($0))?.map(\.name) ?? [] }
    }

    func rename(_ item: FileItem, to newName: String, then: (() -> Void)? = nil) {
        let disk = PathTools.diskName(fromDisplay: newName.trimmingCharacters(in: .newlines))
        // Un dossier traduit (« Téléchargements ») affiché tel quel n'a pas été renommé.
        guard disk != item.name, newName != PathTools.displayName(item.name) else {
            then?()
            return
        }
        let target = PathTools.join(PathTools.parent(of: item.path), disk)
        OperationCenter.shared.perform(.rename([RenamePair(from: item.path, to: target)])) { [weak self] receipt in
            if receipt.failures.isEmpty { self?.model.reveal([target]) }
            then?()
        }
    }

    @objc func duplicate(_ sender: Any?) {
        guard !model.selection.isEmpty else { return }
        OperationCenter.shared.perform(.duplicate(selectedPaths)) { [weak self] in self?.model.reveal($0.results) }
    }

    @objc func makeAlias(_ sender: Any?) {
        guard !model.selection.isEmpty else { return }
        OperationCenter.shared.perform(.makeAlias(selectedPaths, into: targetFolder)) { [weak self] in self?.model.reveal($0.results) }
    }

    @objc func compress(_ sender: Any?) {
        guard !model.selection.isEmpty else { return }
        OperationCenter.shared.perform(.compress(selectedPaths, into: targetFolder)) { [weak self] in self?.model.reveal($0.results) }
    }

    @objc func extract(_ sender: Any?) {
        let archives = model.selectedItems.filter(ArchiveSupport.canExtract).map(\.path)
        guard !archives.isEmpty else { return }
        OperationCenter.shared.perform(.extract(archives, into: targetFolder)) { [weak self] in self?.model.reveal($0.results) }
    }

    @objc func moveToTrash(_ sender: Any?) { trash(selectedPaths) }

    private func trash(_ paths: [String]) {
        guard !paths.isEmpty else { return NSSound.beep() }
        // La sélection glisse sur le voisin : on peut enchaîner au clavier.
        let next = neighbor(afterRemoving: Set(paths))
        OperationCenter.shared.perform(.trash(paths), in: view.window) { [weak self] receipt in
            guard let self else { return }
            let unsupported = receipt.failures.filter { $0.error == .trashUnavailable }.map(\.path)
            if !unsupported.isEmpty { self.confirmDeletion(unsupported, reason: "Ce disque n’a pas de corbeille.") }
            self.model.refresh()
            if let next { self.model.reveal([next]) }
        }
    }

    private func neighbor(afterRemoving paths: Set<String>) -> String? {
        let indexes = paths.compactMap { model.indexes[$0] }
        guard let last = indexes.max(), let first = indexes.min() else { return nil }
        let after = model.rows[(last + 1)...].first { !paths.contains($0.item.path) }
        return (after ?? model.rows[..<first].last)?.item.path
    }

    @objc func deletePermanently(_ sender: Any?) {
        guard !model.selection.isEmpty else { return NSSound.beep() }
        confirmDeletion(selectedPaths, reason: nil)
    }

    private func confirmDeletion(_ paths: [String], reason: String?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        let what = paths.count == 1 ? "« \(PathTools.displayName(PathTools.name(of: paths[0]))) »" : "ces \(paths.count) éléments"
        alert.messageText = "Supprimer définitivement \(what) ?"
        alert.informativeText = [reason, "Cette action ne peut pas être annulée."].compactMap { $0 }.joined(separator: " ")
        alert.alertStyle = .critical
        // « Annuler » en premier : c'est le choix par défaut, la touche Retour ne détruit rien.
        alert.addButton(withTitle: "Annuler")
        let delete = alert.addButton(withTitle: "Supprimer")
        delete.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            OperationCenter.shared.perform(.delete(paths)) { _ in self?.model.refresh() }
        }
    }

    // MARK: Presse-papiers

    @objc func copy(_ sender: Any?) { FileClipboard.shared.write(model.selectedItems, cutting: false) }
    @objc func cut(_ sender: Any?) { FileClipboard.shared.write(model.selectedItems, cutting: true) }

    @objc func copyPath(_ sender: Any?) {
        let paths = model.selection.isEmpty ? [model.path] : selectedPaths
        FileClipboard.shared.write(paths.joined(separator: "\n"))
        OperationCenter.shared.inform(paths.count == 1 ? "Chemin copié" : "\(paths.count) chemins copiés")
    }

    @objc func copyRepresentedText(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        FileClipboard.shared.write(text)
    }

    @objc func paste(_ sender: Any?) { paste(moving: false) }
    @objc func pasteMoving(_ sender: Any?) { paste(moving: true) }

    private func paste(moving: Bool) {
        let reveal: (OperationReceipt) -> Void = { [weak self] in self?.model.reveal($0.results) }
        let stamp = Date().formatted(.iso8601.year().month().day()) + " à " + Date().formatted(Date.FormatStyle(locale: Locale(identifier: "fr_FR")).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second()).replacingOccurrences(of: ":", with: ".")
        switch FileClipboard.shared.content {
        case .files(let paths, let isCut):
            if moving || isCut {
                OperationCenter.shared.perform(.move(paths, into: targetFolder)) { receipt in
                    if receipt.failures.isEmpty, !receipt.wasCancelled { FileClipboard.shared.forgetCut() }
                    reveal(receipt)
                }
            } else {
                OperationCenter.shared.perform(.copy(paths, into: targetFolder), then: reveal)
            }
        case .image(let data, let ext):
            OperationCenter.shared.perform(.createFile(name: "Image collée \(stamp).\(ext)", in: targetFolder, contents: data), then: reveal)
        case .text(let text):
            OperationCenter.shared.perform(.createFile(name: "Texte collé \(stamp).txt", in: targetFolder, contents: Data(text.utf8)), then: reveal)
        case .link(let url):
            let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
            OperationCenter.shared.perform(.createFile(name: (url.host() ?? "Lien") + ".webloc", in: targetFolder, contents: data ?? Data()), then: reveal)
        case nil:
            NSSound.beep()
        }
    }

    // MARK: Annuler

    @objc func undo(_ sender: Any?) {
        // Pendant la saisie d'un nom, ⌘Z concerne le texte, pas les fichiers.
        if let text = view.window?.firstResponder as? NSText { return text.undoManager?.undo() ?? () }
        OperationCenter.shared.undo { [weak self] in self?.model.reveal($0.results) }
    }

    @objc func redo(_ sender: Any?) {
        if let text = view.window?.firstResponder as? NSText { return text.undoManager?.redo() ?? () }
        OperationCenter.shared.redo { [weak self] in self?.model.reveal($0.results) }
    }

    // MARK: Sélection et recherche

    @objc func invertSelection(_ sender: Any?) {
        model.selection = Set(model.rows.map(\.item.path)).subtracting(model.selection)
        content?.syncSelection(scrolling: false)
        selectionDidChange()
    }

    @objc func find(_ sender: Any?) {
        becomeActive()
        if pill.isEditing {
            // ⌘F à répétition élargit la recherche : ici, sous-dossiers, contenu.
            let next = PaneModel.Scope(rawValue: (model.scope.rawValue + 1) % PaneModel.Scope.allCases.count) ?? .here
            model.setQuery(model.query, scope: next)
        } else {
            pill.isEditing = true
        }
    }

    // MARK: Présentation

    @objc func setGrid(_ sender: Any?) { model.setMode(.grid) }
    @objc func setList(_ sender: Any?) { model.setMode(.list) }
    @objc func setColumns(_ sender: Any?) { model.setMode(.columns) }
    @objc func useAsDefault(_ sender: Any?) {
        model.useSettingsAsDefault()
        OperationCenter.shared.inform("Présentation appliquée aux autres dossiers")
    }

    @objc func sortBy(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) else { return }
        model.setSort(key)
    }

    @objc func toggleHiddenFiles(_ sender: Any?) { Preferences.shared.showsHidden.toggle() }
    @objc func toggleFoldersFirst(_ sender: Any?) { Preferences.shared.foldersFirst.toggle() }

    @objc func zoomIn(_ sender: Any?) { (content as? GridViewController)?.zoom(by: 1.2) }
    @objc func zoomOut(_ sender: Any?) { (content as? GridViewController)?.zoom(by: 1 / 1.2) }

    // MARK: Double panneau

    @objc func copyToOtherPane(_ sender: Any?) {
        guard let target = workspace?.otherPane(than: self), !model.selection.isEmpty else { return }
        OperationCenter.shared.perform(.copy(selectedPaths, into: target.model.path)) { target.model.reveal($0.results) }
    }

    @objc func moveToOtherPane(_ sender: Any?) {
        guard let target = workspace?.otherPane(than: self), !model.selection.isEmpty else { return }
        OperationCenter.shared.perform(.move(selectedPaths, into: target.model.path)) { target.model.reveal($0.results) }
    }

    // MARK: Étiquettes

    @objc func toggleTag(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let items = model.selectedItems
        let isRemoving = items.allSatisfy { Tags.names(at: $0.url).contains(name) }
        for item in items {
            var tags = Tags.names(at: item.url)
            tags.removeAll { $0 == name }
            if !isRemoving { tags.append(name) }
            Tags.set(tags, at: item.url)
        }
        model.refresh()
    }

    // MARK: Étagère et favoris

    @objc func addToShelf(_ sender: Any?) { Shelf.shared.add(selectedPaths) }

    @objc func addToFavorites(_ sender: Any?) {
        let folders = model.selectedItems.filter(\.isFolder).map(\.path)
        Favorites.shared.add(folders.isEmpty ? [model.path] : folders)
    }

    // MARK: Glisser

    func dragWillBegin(_ session: NSDraggingSession) { Shelf.shared.dragDidBegin() }

    func dragDidEnd(_ session: NSDraggingSession, operation: NSDragOperation) {
        springLoad(nil)
        Shelf.shared.dragDidEnd()
        // Déposé sur la corbeille du Dock : à nous d'y mettre ce qui a été glissé, et rien
        // d'autre. On peut glisser un élément sans qu'il soit sélectionné.
        guard operation.contains(.delete) else { return }
        let urls = session.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let paths = urls.map(\.cleanPath).filter(PathTools.exists)
        if !paths.isEmpty { trash(paths) }
    }
}

/// Étiquettes du Finder.
enum Tags {
    static let standard: [(name: String, label: Int)] = [
        ("Rouge", 6), ("Orange", 7), ("Jaune", 5), ("Vert", 2), ("Bleu", 4), ("Violet", 3), ("Gris", 1),
    ]

    static func names(at url: URL) -> [String] {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    static func set(_ names: [String], at url: URL) {
        try? (url as NSURL).setResourceValue(names, forKey: .tagNamesKey)
    }
}

// MARK: - Menus actifs ou grisés

extension PaneController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // Une feuille est ouverte : AppKit fait remonter ses raccourcis jusqu'ici, et ⌘⌫ tapé
        // dans un champ viderait la sélection dans la corbeille.
        guard view.window?.attachedSheet == nil else { return false }
        let count = model.selection.count
        let isEditingText = view.window?.firstResponder is NSText
        switch item.action {
        case #selector(goBack): return model.canGoBack
        case #selector(goForward): return model.canGoForward
        case #selector(goUp): return model.path != "/"
        case #selector(openSelection), #selector(duplicate), #selector(makeAlias), #selector(compress),
             #selector(moveToTrash), #selector(deletePermanently), #selector(addToShelf), #selector(newFolderWithSelection):
            return count > 0 && !isEditingText
        case #selector(copy(_:)), #selector(cut(_:)): return count > 0
        case #selector(renameSelection):
            item.title = count > 1 ? "Renommer \(count) éléments…" : "Renommer"
            return count > 0
        case #selector(openInNewTab): return model.selectedItems.contains(where: \.isFolder)
        case #selector(openInOtherPane): return singleSelection?.isFolder == true
        case #selector(revealInFolder): return count == 1 && model.scope != .here
        case #selector(extract): return model.selectedItems.contains(where: ArchiveSupport.canExtract)
        case #selector(paste(_:)):
            item.title = FileClipboard.shared.pasteTitle
            return FileClipboard.shared.canPaste
        case #selector(pasteMoving): return FileClipboard.shared.hasFiles
        case #selector(undo(_:)):
            if isEditingText { return true }
            item.title = OperationCenter.shared.undoName.map { "Annuler \($0)" } ?? "Annuler"
            return OperationCenter.shared.undoName != nil
        case #selector(redo(_:)):
            if isEditingText { return true }
            item.title = OperationCenter.shared.redoName.map { "Rétablir \($0)" } ?? "Rétablir"
            return OperationCenter.shared.redoName != nil
        case #selector(setGrid): item.state = model.settings.mode == .grid ? .on : .off
        case #selector(setList): item.state = model.settings.mode == .list ? .on : .off
        case #selector(setColumns): item.state = model.settings.mode == .columns ? .on : .off
        case #selector(sortBy): item.state = (item.representedObject as? String) == model.settings.sort.key.rawValue ? .on : .off
        case #selector(toggleHiddenFiles): item.state = Preferences.shared.showsHidden ? .on : .off
        case #selector(toggleFoldersFirst): item.state = Preferences.shared.foldersFirst ? .on : .off
        case #selector(zoomIn), #selector(zoomOut): return model.settings.mode == .grid
        case #selector(copyToOtherPane), #selector(moveToOtherPane): return count > 0 && workspace?.otherPane(than: self) != nil
        default: break
        }
        return true
    }
}
