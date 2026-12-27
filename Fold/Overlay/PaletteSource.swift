import AppKit
import FoldCore

/// Une ligne de la palette.
struct PaletteEntry {
    enum Action {
        case folder(String)
        case file(String)
        case application(String)
        case command(NSMenuItem, AnyObject)
    }
    let action: Action
    let title: String
    var highlights: [NSRange] = []
    var detail = ""
    var shortcut = ""
    /// Symbole d'une commande. L'icône d'un fichier n'est cherchée que si la ligne s'affiche.
    var icon: NSImage?
    /// Ce que Tab écrit dans le champ.
    var completion: String?

    var path: String? {
        switch action {
        case .folder(let path), .file(let path), .application(let path): path
        case .command: nil
        }
    }
}

struct PaletteSection {
    let title: String
    var entries: [PaletteEntry]
    var score = 0
}

/// Trouve quoi proposer. Les sources immédiates répondent dans la foulée de la frappe ;
/// l'index de macOS complète ensuite.
enum PaletteSource {
    /// Rien n'est tapé : les endroits où l'on va le plus.
    static func start(currentPath: String) -> [PaletteSection] {
        let recent = Visits.shared.history.ranked().filter { $0 != currentPath }.prefix(8).map { folder($0) }
        return recent.isEmpty ? [] : [PaletteSection(title: "Récents", entries: Array(recent))]
    }

    /// Toute correspondance littérale dépasse ce score, aucune correspondance floue ne l'atteint.
    private static let literalScore = 900

    static func matches(_ query: String, model: PaneModel, commands: [Command]) -> [PaletteSection] {
        let matcher = FuzzyMatcher(query)
        guard !matcher.isEmpty else { return start(currentPath: model.path) }

        // Dossiers connus : visités, favoris. Une visite fréquente départage les noms proches.
        var folders: [(entry: PaletteEntry, score: Int)] = []
        let history = Visits.shared.history
        for path in Set(history.entries.keys).union(Favorites.shared.paths) where path != model.path {
            let name = displayName(path)
            guard let match = matcher.match(name) else { continue }
            var entry = folder(path)
            entry.highlights = match.ranges
            folders.append((entry, match.score + min(40, Int(history.score(path) * 6))))
        }
        var actions: [(entry: PaletteEntry, score: Int)] = []
        for command in commands {
            guard let match = matcher.literal(command.title) ?? matcher.literal(command.title + " " + command.menu) else { continue }
            var entry = command.entry
            entry.highlights = match.ranges.filter { $0.location + $0.length <= command.title.utf16.count }
            actions.append((entry, match.score + 1000))
        }
        var here: [(entry: PaletteEntry, score: Int)] = []
        for row in model.rows.prefix(5000) {
            guard let match = matcher.literal(row.item) else { continue }
            var entry = PaletteEntry(action: action(for: row.item), title: row.item.displayName)
            entry.highlights = match.ranges
            here.append((entry, match.score + 990))
        }

        var launchable: [(entry: PaletteEntry, score: Int)] = []
        for item in applications {
            guard let match = matcher.match(item) else { continue }
            var entry = PaletteEntry(action: .application(item.path), title: item.displayName)
            entry.highlights = match.ranges
            launchable.append((entry, match.score - 5))
        }

        // Une correspondance floue ne sert que si rien ne correspond vraiment, où que ce soit.
        let hasLiteral = [folders, actions, here, launchable].contains { $0.contains { $0.score >= literalScore } }
        func section(_ title: String, _ found: [(entry: PaletteEntry, score: Int)], _ limit: Int) -> PaletteSection? {
            let sorted = found.filter { !hasLiteral || $0.score >= literalScore }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.entry.title.count < $1.entry.title.count }
            guard let best = sorted.first else { return nil }
            return PaletteSection(title: title, entries: sorted.prefix(limit).map(\.entry), score: best.score)
        }
        let inFolder = section("Dans ce dossier", here, 5)
        // Dans le dossier Applications, inutile de les proposer deux fois.
        let shown = Set(inFolder?.entries.compactMap(\.path) ?? [])
        launchable.removeAll { shown.contains($0.entry.path ?? "") }
        return [section("Dossiers", folders, 5), section("Applications", launchable, 4), section("Commandes", actions, 5), inFolder]
            .compactMap { $0 }.sorted { $0.score > $1.score }
    }

    /// Partout sur le Mac, par l'index de macOS. Bloquant.
    nonisolated static func everywhere(_ query: String, excluding known: Set<String>, isCancelled: () -> Bool) -> [FileItem] {
        let matcher = FuzzyMatcher(query)
        // Dépendances et produits de compilation : personne ne les cherche par leur nom.
        let noise: Set<Substring> = [
            "node_modules", "site-packages", "Pods", "DerivedData", "PackageCache", "build", "dist", "target", "vendor", "__pycache__",
        ]
        var candidates: [String: Int] = [:]
        func collect(_ paths: [String], bonus: Int) {
            for path in paths where candidates[path] == nil && !known.contains(path) {
                guard let match = matcher.literal(PathTools.name(of: path)) else { continue }
                // À nom égal, le moins enfoui d'abord.
                candidates[path] = match.score + bonus - PathTools.readable(path).utf8.count / 6
            }
        }
        func isHandmade(_ path: String) -> Bool {
            !PathTools.parent(of: path).split(separator: "/").contains { noise.contains($0) || $0.hasPrefix(".") || isMachineName($0) }
        }
        // Là où l'on range soi-même : la maison sans sa Bibliothèque, et les espaces en ligne.
        let own = ((try? DirectoryReader.read(PathTools.home)) ?? []).filter { !$0.isHidden && $0.name != "Library" }.map(\.path)
        let scopes = own + Place.clouds().map(\.path)
        collect(own, bonus: 40)
        collect(SpotlightSearch.names(matching: query, in: scopes, atWordStart: true, isCancelled: isCancelled, keep: isHandmade), bonus: 40)
        // Au milieu d'un mot, trois lettres se trouvent partout : il en faut un peu plus.
        if candidates.count < 12, query.filter({ !$0.isWhitespace }).count >= 4, !isCancelled() {
            collect(SpotlightSearch.names(matching: query, in: scopes, atWordStart: false, isCancelled: isCancelled, keep: isHandmade), bonus: 0)
        }

        var found: [(item: FileItem, score: Int)] = []
        for (path, score) in candidates.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(40) {
            guard let item = DirectoryReader.item(at: path) else { continue }
            found.append((item, score + (item.isFolder ? 25 : 0)))
        }
        found.sort { $0.score > $1.score }
        return found.prefix(12).map(\.item)
    }

    /// Empreinte ou identifiant, comme `153c5fbd4a4aa2399f…` : un dossier de cache, pas un dossier rangé à la main.
    private nonisolated static func isMachineName(_ name: Substring) -> Bool {
        name.utf8.count >= 20 && name.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    static func section(everywhere items: [FileItem], query: String) -> PaletteSection {
        let matcher = FuzzyMatcher(query)
        return PaletteSection(title: "Sur ce Mac", entries: items.map { item in
            var entry = PaletteEntry(action: action(for: item), title: item.displayName)
            entry.highlights = matcher.literal(item)?.ranges ?? []
            entry.detail = PathTools.readable(PathTools.parent(of: item.path))
            return entry
        })
    }

    /// Saisie d'un chemin. Bloquant : lit le dossier en cours de frappe.
    nonisolated static func completions(_ text: String, relativeTo folder: String) -> (exact: FileItem?, items: [FileItem]) {
        let typed = PathTools.expand(text, relativeTo: folder)
        let exact = typed == "/" ? nil : DirectoryReader.item(at: typed)
        return (exact, PathCompletion.suggestions(for: text, relativeTo: folder, limit: 40).filter { $0.path != exact?.path })
    }

    static func section(path text: String, exact: FileItem?, items: [FileItem]) -> [PaletteSection] {
        let typed = PathTools.name(of: text)
        let matcher = FuzzyMatcher(text.hasSuffix("/") ? "" : typed)
        func entry(_ item: FileItem) -> PaletteEntry {
            var entry = PaletteEntry(action: item.isFolder ? .folder(item.path) : .file(item.path), title: PathTools.displayName(item.name))
            entry.highlights = matcher.isEmpty ? [] : matcher.literal(item.name)?.ranges ?? []
            entry.completion = PathTools.abbreviated(item.path) + (item.isFolder ? "/" : "")
            return entry
        }
        var sections: [PaletteSection] = []
        if let exact {
            var first = entry(exact)
            first.highlights = []
            first.detail = PathTools.readable(PathTools.parent(of: exact.path))
            sections.append(PaletteSection(title: exact.isFolder ? "Ouvrir" : "Montrer", entries: [first]))
        }
        if !items.isEmpty { sections.append(PaletteSection(title: "Suite possible", entries: items.map(entry))) }
        return sections
    }

    // MARK: - Applications

    /// Lues sur le disque plutôt que demandées à l'index : elles répondent dès la première lettre.
    private static var applications: [FileItem] = []

    static func loadApplications() async {
        applications = await Disk.run {
            func contents(_ folder: String) -> [FileItem] { ((try? DirectoryReader.contents(of: folder)) ?? []).filter { !$0.isHidden } }
            let top = contents("/Applications") + contents(PathTools.join(PathTools.home, "Applications"))
            // Un niveau de plus : Utilitaires, et les éditeurs qui rangent leurs applications dans un dossier.
            return (top + top.filter(\.isFolder).flatMap { contents($0.path) }).filter(\.isApplication)
        }
    }

    // MARK: - Mise en forme

    private static func action(for item: FileItem) -> PaletteEntry.Action {
        item.isFolder ? .folder(item.path) : (item.isApplication ? .application(item.path) : .file(item.path))
    }

    private static func displayName(_ path: String) -> String {
        if path == PathTools.home { return "Maison" }
        if let cloud = PathTools.cloudRoot(of: path), cloud.path == path { return cloud.name }
        return LocalizedName.of(path)
    }

    private static func folder(_ path: String) -> PaletteEntry {
        var entry = PaletteEntry(action: .folder(path), title: displayName(path))
        // La racine d'un espace en ligne se suffit à elle-même.
        let isRoot = path == PathTools.home || PathTools.cloudRoot(of: path)?.path == path
        entry.detail = isRoot ? "" : PathTools.readable(PathTools.parent(of: path))
        return entry
    }

    // MARK: - Commandes

    struct Command {
        let item: NSMenuItem
        let target: AnyObject
        let title: String
        let menu: String

        var entry: PaletteEntry {
            var entry = PaletteEntry(action: .command(item, target), title: title)
            entry.detail = menu
            entry.shortcut = Shortcut.text(for: item)
            entry.icon = item.image ?? NSImage(systemSymbolName: "command", accessibilityDescription: nil)
            return entry
        }
    }

    /// Toutes les commandes utilisables maintenant, lues dans la barre de menus. Chacune garde
    /// son destinataire : la palette prend le clavier, on ne peut plus s'y fier ensuite.
    static func commands(for host: MainWindowController) -> [Command] {
        guard let main = NSApp.mainMenu else { return [] }
        let skipped: Set<Selector> = [#selector(MainWindowController.openPalette), #selector(MainWindowController.goToPlace)]
        var candidates: [NSObject] = [host.workspace.activePane]
        if let focused = host.window?.firstResponder { candidates.append(focused) }
        candidates.append(host)
        if let window = host.window { candidates.append(window) }
        if let delegate = NSApp.delegate as? NSObject { candidates.append(delegate) }
        candidates.append(NSApp)
        var commands: [Command] = []
        func collect(_ menu: NSMenu, path: String) {
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let submenu = item.submenu {
                    if submenu !== NSApp.servicesMenu { collect(submenu, path: item.title) }
                    continue
                }
                guard let action = item.action, !skipped.contains(action),
                      let target = item.target ?? candidates.first(where: { $0.responds(to: action) }),
                      (target as? any NSMenuItemValidation)?.validateMenuItem(item) ?? true else { continue }
                commands.append(Command(item: item, target: target, title: item.title, menu: path))
            }
        }
        // Le menu Fenêtre appartient au système ; le premier n'apporte que les réglages.
        for item in main.items { if let submenu = item.submenu, submenu !== NSApp.windowsMenu, submenu !== NSApp.helpMenu { collect(submenu, path: submenu.title) } }
        return commands
    }
}

/// Écrit un raccourci comme macOS : ⇧⌘N.
enum Shortcut {
    static func text(for item: NSMenuItem) -> String {
        guard let key = item.keyEquivalent.unicodeScalars.first else { return "" }
        var text = ""
        let modifiers = item.keyEquivalentModifierMask
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let special: [UInt32: String] = [
            8: "⌫", 9: "⇥", 13: "↩", 27: "⎋", 32: "Espace", 0x7F: "⌫",
            0xF700: "↑", 0xF701: "↓", 0xF702: "←", 0xF703: "→",
        ]
        return text + (special[key.value] ?? item.keyEquivalent.uppercased())
    }
}
