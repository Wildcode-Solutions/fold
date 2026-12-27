import Foundation
import Synchronization

/// Noms que macOS traduit à l'affichage : « Bureau » pour `Desktop`, « Calculette » pour `Calculator.app`.
public enum LocalizedName {
    private static let known = Mutex<[String: String]>([:])

    /// Les dossiers traduits sont tous dans ceux-ci. Ailleurs, on n'interroge pas le système : ce serait un appel par dossier.
    private static let translated: Set<String> = [
        "/", "/Users", "/Applications", "/System", "/System/Applications", "/Library", "/Volumes",
        PathTools.home, PathTools.join(PathTools.home, "Library"),
    ]

    static func translates(contentsOf directory: String) -> Bool { translated.contains(directory) }

    /// Nom affiché d'un chemin quelconque, gardé en mémoire.
    public static func of(_ path: String) -> String {
        if let name = known.withLock({ $0[path] }) { return name }
        let name = PathTools.displayName(FileManager.default.displayName(atPath: path))
        known.withLock { $0[path] = name }
        return name
    }

    /// Nom d'une application, sans son extension.
    static func ofApplication(_ path: String) -> String {
        let name = of(path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
