import AppKit
import FoldCore
import Quartz

/// Menus contextuels. Courts : ce qui sert tous les jours d'abord, le reste en sous-menu.
extension PaneController {
    func contextMenu(onBackground: Bool) -> NSMenu {
        let menu = NSMenu()
        if onBackground {
            menu.add("Nouveau dossier", #selector(newFolder), self, symbol: "folder.badge.plus")
            menu.add("Nouveau fichier", #selector(newFile), self, symbol: "doc.badge.plus")
            menu.add("Coller", #selector(paste(_:)), self, symbol: "doc.on.clipboard")
            menu.addItem(.separator())
            menu.add("Ouvrir dans le terminal", #selector(openTerminal), self, symbol: "terminal")
            menu.add("Copier le chemin", #selector(copyPath), self, symbol: "link")
            menu.add("Ajouter aux favoris", #selector(addToFavorites), self, symbol: "star")
            menu.addItem(.separator())
            menu.addSubmenu("Trier par", sortMenu(), symbol: "arrow.up.arrow.down")
            menu.add("Éléments masqués", #selector(toggleHiddenFiles), self, symbol: "eye")
            return menu
        }

        let items = model.selectedItems
        let hasFolder = items.contains(where: \.isFolder)
        menu.add("Ouvrir", #selector(openSelection), self, symbol: "arrow.up.right.square")
        if let first = items.first, !hasFolder { menu.addSubmenu("Ouvrir avec", openWithMenu(for: first), symbol: "app.dashed") }
        if hasFolder { menu.add("Ouvrir dans un nouvel onglet", #selector(openInNewTab), self, symbol: "plus.square.on.square") }
        if workspace?.isSplit == true, singleSelection?.isFolder == true {
            menu.add("Ouvrir dans l’autre panneau", #selector(openInOtherPane), self, symbol: "rectangle.split.2x1")
        }
        if model.scope != .here { menu.add("Montrer dans son dossier", #selector(revealInFolder), self, symbol: "folder") }
        menu.add("Coup d’œil", #selector(quickLook(_:)), self, symbol: "eye")
        menu.addItem(.separator())
        menu.add("Couper", #selector(cut(_:)), self, symbol: "scissors")
        menu.add("Copier", #selector(copy(_:)), self, symbol: "doc.on.doc")
        menu.add("Copier le chemin", #selector(copyPath), self, symbol: "link")
        menu.add("Mettre sur l’étagère", #selector(addToShelf), self, symbol: "tray.and.arrow.down")
        if workspace?.isSplit == true {
            menu.add("Copier vers l’autre panneau", #selector(copyToOtherPane), self, symbol: "arrow.right.doc.on.clipboard")
            menu.add("Déplacer vers l’autre panneau", #selector(moveToOtherPane), self, symbol: "arrow.right.square")
        }
        menu.addItem(.separator())
        menu.add("Renommer", #selector(renameSelection), self, symbol: "pencil")
        menu.add("Dupliquer", #selector(duplicate), self, symbol: "plus.square.on.square")
        if items.contains(where: ArchiveSupport.canExtract) { menu.add("Extraire ici", #selector(extract), self, symbol: "archivebox") }
        menu.add("Compresser", #selector(compress), self, symbol: "archivebox.fill")
        menu.addSubmenu("Étiquettes", tagMenu(items), symbol: "tag")

        let more = NSMenu()
        more.add("Nouveau dossier avec la sélection", #selector(newFolderWithSelection), self)
        more.add("Créer un alias", #selector(makeAlias), self)
        if hasFolder { more.add("Ajouter aux favoris", #selector(addToFavorites), self) }
        more.add("Ouvrir dans le terminal", #selector(openTerminal), self)
        more.add("Montrer dans le Finder", #selector(revealInFinder), self)
        menu.addSubmenu("Plus", more, symbol: "ellipsis")

        let share = NSSharingServicePicker(items: items.map(\.url)).standardShareMenuItem
        share.title = "Partager…"
        menu.addItem(share)
        menu.addItem(.separator())
        menu.add("Placer dans la corbeille", #selector(moveToTrash), self, symbol: "trash")
        return menu
    }

    /// Le bouton « Affichage » de l'en-tête.
    func displayMenu() -> NSMenu {
        let menu = NSMenu()
        menu.add("Grille", #selector(setGrid), self, symbol: "square.grid.2x2", key: "1")
        menu.add("Liste", #selector(setList), self, symbol: "list.bullet", key: "2")
        menu.add("Colonnes", #selector(setColumns), self, symbol: "rectangle.split.3x1", key: "3")
        menu.addItem(.separator())
        menu.addSubmenu("Trier par", sortMenu(), symbol: "arrow.up.arrow.down")
        menu.add("Dossiers en premier", #selector(toggleFoldersFirst), self)
        menu.add("Éléments masqués", #selector(toggleHiddenFiles), self)
        menu.addItem(.separator())
        let split = menu.add("Double panneau", #selector(MainWindowController.toggleSplit(_:)), nil, symbol: "rectangle.split.2x1", key: "p")
        split.target = nil
        menu.addItem(.separator())
        menu.add("Appliquer à tous les dossiers", #selector(useAsDefault), self)
        return menu
    }

    func sortMenu() -> NSMenu {
        let menu = NSMenu()
        for key in SortKey.allCases {
            let item = menu.add(key.title, #selector(sortBy), self)
            item.representedObject = key.rawValue
            if key == model.settings.sort.key { item.subtitle = model.settings.sort.ascending ? "Croissant" : "Décroissant" }
        }
        return menu
    }

    private func tagMenu(_ items: [FileItem]) -> NSMenu {
        let menu = NSMenu()
        let shared = items.map { Set(Tags.names(at: $0.url)) }.reduce(nil as Set<String>?) { $0?.intersection($1) ?? $1 } ?? []
        for tag in Tags.standard {
            let item = menu.add(tag.name, #selector(toggleTag), self)
            item.representedObject = tag.name
            item.state = shared.contains(tag.name) ? .on : .off
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [Theme.labelColors[tag.label]]))
        }
        return menu
    }

    private func openWithMenu(for item: FileItem) -> NSMenu {
        let menu = NSMenu()
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: item.url)
        var seen: Set<String> = []
        let applications = ([preferred].compactMap { $0 } + workspace.urlsForApplications(toOpen: item.url)).filter {
            // La même application peut exister en plusieurs exemplaires (copies, versions de travail).
            seen.insert(Bundle(url: $0)?.bundleIdentifier ?? $0.path).inserted
        }
        for (index, application) in applications.prefix(16).enumerated() {
            let name = FileManager.default.displayName(atPath: application.path).replacingOccurrences(of: ".app", with: "")
            let entry = menu.add(name, #selector(openWith), self)
            entry.representedObject = application
            let icon = workspace.icon(forFile: application.path)
            icon.size = NSSize(width: 16, height: 16)
            entry.image = icon
            if index == 0, preferred != nil {
                entry.subtitle = "Par défaut"
                if applications.count > 1 { menu.addItem(.separator()) }
            }
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "Aucune application", action: nil, keyEquivalent: "") }
        return menu
    }

    func historyMenu(backward: Bool) -> NSMenu? {
        let paths = backward ? model.backPaths : model.forwardPaths
        guard !paths.isEmpty else { return nil }
        let menu = NSMenu()
        for (index, path) in paths.prefix(15).enumerated() {
            let item = folderMenuItem(path)
            item.action = #selector(goToHistory)
            item.tag = backward ? -(index + 1) : index + 1
            menu.addItem(item)
        }
        return menu
    }

    func crumbMenu(for path: String) -> NSMenu {
        let menu = NSMenu()
        let tab = menu.add("Ouvrir dans un nouvel onglet", #selector(openCrumbInNewTab), self, symbol: "plus.square.on.square")
        tab.representedObject = path
        let copy = menu.add("Copier le chemin", #selector(copyRepresentedText), self, symbol: "link")
        copy.representedObject = path
        return menu
    }

    @objc private func openCrumbInNewTab(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        open(path: path, inNewTab: true)
    }

    func folderMenuItem(_ path: String) -> NSMenuItem {
        let item = NSMenuItem(title: LocalizedName.of(path), action: #selector(openRepresentedPath(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = path
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
        return item
    }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ target: AnyObject?, symbol: String? = nil, key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        addItem(item)
        return item
    }

    func addSubmenu(_ title: String, _ submenu: NSMenu, symbol: String? = nil) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        submenu.title = title
        item.submenu = submenu
        addItem(item)
    }
}

// MARK: - Coup d'œil

extension PaneController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    @objc func quickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if !model.selection.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // Ces trois méthodes viennent d'une vieille interface sans annotation, mais AppKit
    // les appelle toujours sur le fil principal.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = self
            QLPreviewPanel.shared().delegate = self
        }
    }
    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = nil
            QLPreviewPanel.shared().delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { model.selection.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let items = model.selectedItems
        return items.indices.contains(index) ? items[index].url as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Les flèches continuent de parcourir la liste pendant l'aperçu.
        guard event.type == .keyDown else { return false }
        switch event.specialKey {
        case .upArrow?, .downArrow?, .leftArrow?, .rightArrow?:
            guard model.selection.count <= 1 else { return false }
            content?.view.window?.firstResponder?.keyDown(with: event)
            return true
        default: return false
        }
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let path = item.previewItemURL?.cleanPath else { return .zero }
        return content?.iconFrameOnScreen(of: path) ?? .zero
    }

    func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        guard let path = item.previewItemURL?.cleanPath else { return nil }
        return content?.iconImage(of: path)
    }
}
