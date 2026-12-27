import AppKit
import FoldCore

/// Barre de menus. La palette (⌘K) la parcourt : toute commande ajoutée ici y devient cherchable.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        for menu in [application(), file(), edit(), display(), go(), window(), help()] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    private static func application() -> NSMenu {
        let menu = NSMenu(title: "Fold")
        menu.add("À propos de Fold", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), nil)
        menu.addItem(.separator())
        menu.add("Réglages…", #selector(AppDelegate.openSettings), nil, symbol: "gearshape", key: ",")
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        menu.addSubmenu("Services", services)
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        menu.add("Masquer Fold", #selector(NSApplication.hide(_:)), nil, key: "h")
        menu.add("Masquer les autres", #selector(NSApplication.hideOtherApplications(_:)), nil, key: "h", [.command, .option])
        menu.add("Tout afficher", #selector(NSApplication.unhideAllApplications(_:)), nil)
        menu.addItem(.separator())
        menu.add("Quitter Fold", #selector(NSApplication.terminate(_:)), nil, key: "q")
        return menu
    }

    private static let delete = "\u{8}"

    private static func file() -> NSMenu {
        let menu = NSMenu(title: "Fichier")
        menu.add("Nouvelle fenêtre", #selector(AppDelegate.newWindow), nil, symbol: "macwindow.badge.plus", key: "n")
        menu.add("Nouvel onglet", #selector(MainWindowController.newTab), nil, symbol: "plus.square.on.square", key: "t")
        menu.addItem(.separator())
        menu.add("Nouveau dossier", #selector(PaneController.newFolder), nil, symbol: "folder.badge.plus", key: "n", [.command, .shift])
        menu.add("Nouveau dossier avec la sélection", #selector(PaneController.newFolderWithSelection), nil, symbol: "folder.badge.gearshape", key: "n", [.command, .control])
        menu.add("Nouveau fichier", #selector(PaneController.newFile), nil, symbol: "doc.badge.plus", key: "n", [.command, .option])
        menu.addItem(.separator())
        menu.add("Ouvrir", #selector(PaneController.openSelection), nil, symbol: "arrow.up.right.square", key: "o")
        hidden(menu.add("Ouvrir", #selector(PaneController.openSelection), nil, key: arrow(.downArrow)))
        menu.add("Ouvrir dans un nouvel onglet", #selector(PaneController.openInNewTab), nil, symbol: "plus.square.on.square", key: "o", [.command, .option])
        menu.add("Ouvrir dans le terminal", #selector(PaneController.openTerminal), nil, symbol: "terminal", key: "t", [.command, .control])
        menu.add("Montrer dans le Finder", #selector(PaneController.revealInFinder), nil, symbol: "macwindow", key: "r", [.command, .option])
        menu.addItem(.separator())
        menu.add("Renommer", #selector(PaneController.renameSelection), nil, symbol: "pencil", key: "r", [.command, .shift])
        menu.add("Dupliquer", #selector(PaneController.duplicate), nil, symbol: "plus.square.on.square", key: "d")
        menu.add("Créer un alias", #selector(PaneController.makeAlias), nil, symbol: "arrowshape.turn.up.right", key: "a", [.command, .control])
        menu.add("Compresser", #selector(PaneController.compress), nil, symbol: "archivebox")
        menu.add("Extraire ici", #selector(PaneController.extract), nil, symbol: "shippingbox")
        menu.add("Mettre sur l’étagère", #selector(PaneController.addToShelf), nil, symbol: "tray.and.arrow.down", key: "s", [.command, .shift])
        menu.add("Ajouter aux favoris", #selector(PaneController.addToFavorites), nil, symbol: "star")
        menu.addItem(.separator())
        menu.add("Placer dans la corbeille", #selector(PaneController.moveToTrash), nil, symbol: "trash", key: delete)
        menu.add("Supprimer définitivement…", #selector(PaneController.deletePermanently), nil, symbol: "trash.slash", key: delete, [.command, .option])
        menu.addItem(.separator())
        menu.add("Fermer l’onglet", #selector(MainWindowController.closeTab), nil, symbol: "xmark", key: "w")
        menu.add("Fermer la fenêtre", #selector(NSWindow.performClose(_:)), nil, key: "w", [.command, .shift])
        menu.add("Rouvrir l’onglet fermé", #selector(MainWindowController.reopenTab), nil, symbol: "arrow.uturn.backward.square", key: "t", [.command, .shift])
        return menu
    }

    private static func edit() -> NSMenu {
        let menu = NSMenu(title: "Édition")
        menu.add("Annuler", #selector(PaneController.undo(_:)), nil, symbol: "arrow.uturn.backward", key: "z")
        menu.add("Rétablir", #selector(PaneController.redo(_:)), nil, symbol: "arrow.uturn.forward", key: "z", [.command, .shift])
        menu.addItem(.separator())
        menu.add("Couper", #selector(NSText.cut(_:)), nil, symbol: "scissors", key: "x")
        menu.add("Copier", #selector(NSText.copy(_:)), nil, symbol: "doc.on.doc", key: "c")
        menu.add("Copier le chemin", #selector(PaneController.copyPath), nil, symbol: "link", key: "c", [.command, .option])
        menu.add("Coller", #selector(NSText.paste(_:)), nil, symbol: "doc.on.clipboard", key: "v")
        menu.add("Déplacer ici", #selector(PaneController.pasteMoving), nil, symbol: "arrow.right.doc.on.clipboard", key: "v", [.command, .option])
        menu.addItem(.separator())
        menu.add("Tout sélectionner", #selector(NSText.selectAll(_:)), nil, symbol: "checkmark.circle", key: "a")
        menu.add("Inverser la sélection", #selector(PaneController.invertSelection), nil, symbol: "circle.lefthalf.filled", key: "a", [.command, .option])
        menu.addItem(.separator())
        menu.add("Rechercher", #selector(PaneController.find), nil, symbol: "magnifyingglass", key: "f")
        return menu
    }

    private static func display() -> NSMenu {
        let menu = NSMenu(title: "Présentation")
        menu.add("Grille", #selector(PaneController.setGrid), nil, symbol: "square.grid.2x2", key: "1")
        menu.add("Liste", #selector(PaneController.setList), nil, symbol: "list.bullet", key: "2")
        menu.add("Colonnes", #selector(PaneController.setColumns), nil, symbol: "rectangle.split.3x1", key: "3")
        menu.addItem(.separator())
        let sort = NSMenu()
        for key in SortKey.allCases { sort.add(key.title, #selector(PaneController.sortBy), nil).representedObject = key.rawValue }
        menu.addSubmenu("Trier par", sort, symbol: "arrow.up.arrow.down")
        menu.add("Dossiers en premier", #selector(PaneController.toggleFoldersFirst), nil)
        menu.add("Éléments masqués", #selector(PaneController.toggleHiddenFiles), nil, symbol: "eye", key: ".", [.command, .shift])
        menu.add("Appliquer à tous les dossiers", #selector(PaneController.useAsDefault), nil)
        menu.addItem(.separator())
        menu.add("Agrandir les icônes", #selector(PaneController.zoomIn), nil, symbol: "plus.magnifyingglass", key: "+")
        menu.add("Réduire les icônes", #selector(PaneController.zoomOut), nil, symbol: "minus.magnifyingglass", key: "-")
        menu.addItem(.separator())
        menu.add("Double panneau", #selector(MainWindowController.toggleSplit), nil, symbol: "rectangle.split.2x1", key: "p")
        menu.add("Copier vers l’autre panneau", #selector(PaneController.copyToOtherPane), nil, key: "c", [.command, .shift])
        menu.add("Déplacer vers l’autre panneau", #selector(PaneController.moveToOtherPane), nil, key: "v", [.command, .shift])
        menu.addItem(.separator())
        menu.add("Barre latérale", #selector(MainWindowController.toggleSidebar), nil, symbol: "sidebar.left", key: "s", [.command, .control])
        menu.add("Aperçu et infos", #selector(MainWindowController.toggleInspector), nil, symbol: "sidebar.right", key: "i")
        menu.add("Étagère", #selector(MainWindowController.toggleShelf), nil, symbol: "tray", key: "s")
        menu.addItem(.separator())
        menu.add("Coup d’œil", #selector(PaneController.quickLook(_:)), nil, symbol: "eye", key: "y")
        menu.add("Plein écran", #selector(NSWindow.toggleFullScreen(_:)), nil, symbol: "arrow.up.left.and.arrow.down.right", key: "f", [.command, .control])
        return menu
    }

    private static func go() -> NSMenu {
        let menu = NSMenu(title: "Aller")
        menu.add("Tout trouver, tout faire…", #selector(MainWindowController.openPalette), nil, symbol: "command", key: "k")
        menu.add("Aller au chemin…", #selector(MainWindowController.goToPath), nil, symbol: "arrow.turn.down.right", key: "l")
        hidden(menu.add("Aller au chemin…", #selector(MainWindowController.goToPath), nil, key: "g", [.command, .shift]))
        menu.addItem(.separator())
        menu.add("Précédent", #selector(PaneController.goBack), nil, symbol: "chevron.left", key: arrow(.leftArrow))
        hidden(menu.add("Précédent", #selector(PaneController.goBack), nil, key: "["))
        menu.add("Suivant", #selector(PaneController.goForward), nil, symbol: "chevron.right", key: arrow(.rightArrow))
        hidden(menu.add("Suivant", #selector(PaneController.goForward), nil, key: "]"))
        menu.add("Dossier parent", #selector(PaneController.goUp), nil, symbol: "arrow.up", key: arrow(.upArrow))
        menu.addItem(.separator())
        let home = PathTools.home
        let places: [(String, String, String, NSEvent.ModifierFlags)] = [
            ("Maison", home, "h", [.command, .shift]),
            ("Bureau", PathTools.join(home, "Desktop"), "d", [.command, .shift]),
            ("Documents", PathTools.join(home, "Documents"), "o", [.command, .shift]),
            ("Téléchargements", PathTools.join(home, "Downloads"), "l", [.command, .option]),
            ("Applications", "/Applications", "a", [.command, .shift]),
            ("iCloud Drive", PathTools.join(home, "Library/Mobile Documents/com~apple~CloudDocs"), "i", [.command, .shift]),
        ]
        for (title, path, key, modifiers) in places {
            menu.add(title, #selector(MainWindowController.goToPlace), nil, symbol: Place.symbol(for: path), key: key, modifiers).representedObject = path
        }
        menu.addItem(.separator())
        menu.add("Carte du disque", #selector(AppDelegate.showDiskMap), nil, symbol: "chart.pie", key: "u", [.command, .shift])
        menu.addItem(.separator())
        menu.add("Onglet suivant", #selector(MainWindowController.nextTab), nil, key: "\t", [.control])
        menu.add("Onglet précédent", #selector(MainWindowController.previousTab), nil, key: "\t", [.control, .shift])
        return menu
    }

    private static func window() -> NSMenu {
        let menu = NSMenu(title: "Fenêtre")
        menu.add("Placer dans le Dock", #selector(NSWindow.performMiniaturize(_:)), nil, key: "m")
        menu.add("Réduire/agrandir", #selector(NSWindow.performZoom(_:)), nil)
        menu.addItem(.separator())
        menu.add("Tout ramener au premier plan", #selector(NSApplication.arrangeInFront(_:)), nil)
        NSApp.windowsMenu = menu
        return menu
    }

    private static func help() -> NSMenu {
        let menu = NSMenu(title: "Aide")
        NSApp.helpMenu = menu
        return menu
    }

    private static func arrow(_ key: NSEvent.SpecialKey) -> String { String(Character(key.unicodeScalar)) }

    /// Second raccourci d'une commande : actif, mais absent du menu.
    private static func hidden(_ item: NSMenuItem) {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
    }
}
