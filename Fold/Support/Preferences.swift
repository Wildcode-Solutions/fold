import AppKit
import FoldCore
import Observation

/// Foundation a aussi un `SortOrder` ; ici, c'est toujours le nôtre.
typealias SortOrder = FoldCore.SortOrder

enum ViewMode: String, Codable, CaseIterable, Sendable {
    case grid, list, columns

    var title: String {
        switch self {
        case .grid: "Grille"
        case .list: "Liste"
        case .columns: "Colonnes"
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        }
    }
}

extension Notification.Name {
    static let preferencesChanged = Notification.Name("fold.preferencesChanged")
    static let favoritesChanged = Notification.Name("fold.favoritesChanged")
}

/// Réglages globaux, enregistrés au fil de l'eau.
@Observable
final class Preferences {
    static let shared = Preferences()

    var showsHidden: Bool { didSet { save(showsHidden, "showsHidden") } }
    var foldersFirst: Bool { didSet { save(foldersFirst, "foldersFirst") } }
    /// Retour ouvre l'élément au lieu de le renommer.
    var returnOpens: Bool { didSet { save(returnOpens, "returnOpens") } }
    var showsFolderSizes: Bool { didSet { save(showsFolderSizes, "showsFolderSizes") } }
    var showsGit: Bool { didSet { save(showsGit, "showsGit") } }
    /// Identifiant de l'application de terminal à ouvrir.
    var terminal: String { didSet { save(terminal, "terminal") } }
    /// L'encoche devient une zone de survol : étagère, dossiers récents, espace disque.
    var showsNotch: Bool { didSet { save(showsNotch, "showsNotch") } }
    /// La météo dans l’encoche. Elle demande la position approximative, arrondie à une dizaine de kilomètres.
    var showsWeather: Bool { didSet { save(showsWeather, "showsWeather") } }

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            "foldersFirst": true, "showsFolderSizes": true, "showsGit": true, "terminal": "com.apple.Terminal",
            "showsWeather": true,
        ])
        showsHidden = defaults.bool(forKey: "showsHidden")
        foldersFirst = defaults.bool(forKey: "foldersFirst")
        returnOpens = defaults.bool(forKey: "returnOpens")
        showsFolderSizes = defaults.bool(forKey: "showsFolderSizes")
        showsGit = defaults.bool(forKey: "showsGit")
        terminal = defaults.string(forKey: "terminal") ?? "com.apple.Terminal"
        showsNotch = defaults.bool(forKey: "showsNotch")
        showsWeather = defaults.bool(forKey: "showsWeather")
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: .preferencesChanged, object: key)
    }
}

/// Présentation d'un dossier.
struct ViewSettings: Codable, Equatable {
    var mode: ViewMode = .list
    var sort = SortOrder()
    var iconSize: Double = 88
}

/// Chaque dossier garde la présentation qu'on lui a choisie. Tout est rangé ici,
/// dans un seul fichier : Fold n'écrit jamais de `.DS_Store` dans vos dossiers.
final class ViewSettingsStore {
    static let shared = ViewSettingsStore()

    private struct Stored: Codable {
        var fallback = ViewSettings()
        var folders: [String: ViewSettings] = [:]
    }
    private var stored: Stored

    private init() {
        stored = Storage.load("presentations") ?? Stored()
        if stored.folders.isEmpty {
            // Dans Téléchargements, c'est toujours le dernier arrivé qu'on cherche.
            var downloads = ViewSettings()
            downloads.sort = SortOrder(key: .added, ascending: false, foldersFirst: false)
            stored.folders[PathTools.join(PathTools.home, "Downloads")] = downloads
        }
    }

    func settings(for path: String) -> ViewSettings { stored.folders[path] ?? stored.fallback }

    func save(_ settings: ViewSettings, for path: String) {
        stored.folders[path] = settings == stored.fallback ? nil : settings
        Storage.save(stored, "presentations")
    }

    /// Cette présentation devient celle de tous les dossiers sans réglage propre.
    func useAsDefault(_ settings: ViewSettings, from path: String) {
        stored.fallback = settings
        stored.folders[path] = nil
        Storage.save(stored, "presentations")
    }
}

/// Petits fichiers JSON dans `~/Library/Application Support/Fold`.
enum Storage {
    static let folder: URL = {
        let base = ProcessInfo.processInfo.environment["FOLD_STORAGE"].map { URL(filePath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "Fold")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appending(path: name + ".json")) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save(_ value: some Encodable, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: folder.appending(path: name + ".json"), options: .atomic)
    }
}

/// Dossiers visités, pour la palette.
final class Visits {
    static let shared = Visits()
    private(set) var history: VisitHistory
    private var saveTask: Task<Void, Never>?

    private init() { history = Storage.load("visites") ?? VisitHistory() }

    func record(_ path: String) {
        history.record(path)
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { Storage.save(history, "visites") }
        }
    }

    func forget(_ path: String) { history.forget(path) }
}

/// macOS protège certains dossiers. Tant que l'accès complet au disque n'est pas accordé,
/// Fold évite d'y entrer de lui-même : mesurer un dossier ferait surgir une rafale de demandes.
enum DiskAccess {
    static private(set) var isComplete = check()

    static func refresh() { isComplete = check() }

    private static func check() -> Bool {
        let probe = PathTools.join(PathTools.home, "Library/Application Support/com.apple.TCC/TCC.db")
        let fd = open(probe, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    private static let guarded = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"]
        .map { PathTools.join(PathTools.home, $0) }

    /// Dossiers à ne pas entrer lors d'une analyse complète : vide dès que l'accès complet est accordé.
    static var protectedFolders: [String] { isComplete ? [] : guarded }

    static func canMeasure(_ item: FileItem) -> Bool {
        if isComplete { return true }
        if item.isSymlink || item.fileExtension.hasSuffix("library") { return false }
        return !guarded.contains { PathTools.isSameOrInside($0, item.path) }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
