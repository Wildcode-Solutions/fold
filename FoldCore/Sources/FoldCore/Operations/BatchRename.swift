import Foundation
import ImageIO

/// Recette de renommage appliquée à une sélection.
public struct RenameRecipe: Sendable, Equatable, Codable {
    public enum LetterCase: String, CaseIterable, Sendable, Codable {
        case unchanged, lower, upper, title, sentence

        public var title: String {
            switch self {
            case .unchanged: "Inchangée"
            case .lower: "minuscules"
            case .upper: "MAJUSCULES"
            case .title: "Initiales En Capitales"
            case .sentence: "Première lettre"
            }
        }
    }

    public var find = ""
    public var replacement = ""
    public var usesRegex = false
    public var matchesCase = false
    /// Modèle du nom, sans l'extension. Voir `tokens`.
    public var template = "{nom}"
    public var numberStart = 1
    public var letterCase: LetterCase = .unchanged

    public init() {}

    public static let tokens: [(token: String, title: String)] = [
        ("{nom}", "Nom actuel"), ("{n}", "Numéro"), ("{nn}", "Numéro 01"), ("{nnn}", "Numéro 001"),
        ("{date}", "Date de modification"), ("{créé}", "Date de création"), ("{prise}", "Date de prise de vue"), ("{dossier}", "Dossier parent"),
    ]

    public var isIdentity: Bool { find.isEmpty && template == "{nom}" && letterCase == .unchanged }

    /// Message si l'expression régulière est invalide.
    public var regexProblem: String? {
        guard usesRegex, !find.isEmpty else { return nil }
        return (try? NSRegularExpression(pattern: find)) == nil ? "Expression régulière invalide" : nil
    }
}

public struct RenamePreview: Sendable, Identifiable, Equatable {
    public enum Status: Sendable, Equatable {
        case unchanged, ready
        case problem(String)
    }
    public let path: String
    public let oldName: String
    public let newName: String
    public let status: Status

    public var id: String { path }
    public var pair: RenamePair {
        RenamePair(from: path, to: PathTools.join(PathTools.parent(of: path), PathTools.diskName(fromDisplay: newName)))
    }
}

public enum BatchRenamer {
    /// - Parameter siblings: tous les noms présents dans le dossier, pour repérer les collisions.
    public static func preview(_ items: [FileItem], recipe: RenameRecipe, siblings: [String]) -> [RenamePreview] {
        let regex = recipe.find.isEmpty ? nil : try? NSRegularExpression(
            pattern: recipe.usesRegex ? recipe.find : NSRegularExpression.escapedPattern(for: recipe.find),
            options: recipe.matchesCase ? [] : [.caseInsensitive]
        )
        let replacement = recipe.usesRegex ? recipe.replacement : NSRegularExpression.escapedTemplate(for: recipe.replacement)

        let names = items.enumerated().map { index, item in
            newName(for: item, index: index, recipe: recipe, regex: regex, replacement: replacement)
        }
        var counts: [String: Int] = [:]
        for name in names { counts[key(name), default: 0] += 1 }
        let renamed = Set(items.map { key($0.name) })
        let others = Set(siblings.map(key)).subtracting(renamed)

        return zip(items, names).map { item, name in
            let shown = PathTools.displayName(item.name)
            let status: RenamePreview.Status = if let problem = UniqueName.problem(with: name) {
                .problem(problem)
            } else if counts[key(name)]! > 1 {
                .problem("Plusieurs éléments auraient ce nom")
            } else if others.contains(key(PathTools.diskName(fromDisplay: name))) {
                .problem("Ce nom est déjà pris")
            } else if name == shown {
                .unchanged
            } else {
                .ready
            }
            return RenamePreview(path: item.path, oldName: shown, newName: name, status: status)
        }
    }

    private static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    private static func newName(
        for item: FileItem, index: Int, recipe: RenameRecipe, regex: NSRegularExpression?, replacement: String
    ) -> String {
        let shown = PathTools.displayName(item.name)
        // Un dossier n'a pas d'extension à protéger.
        var (base, ext) = item.isFolder ? (shown, "") : PathTools.splitName(shown)
        if let regex {
            base = regex.stringByReplacingMatches(
                in: base, range: NSRange(base.startIndex..., in: base), withTemplate: replacement
            )
        }
        base = switch recipe.letterCase {
        case .unchanged: base
        case .lower: base.lowercased()
        case .upper: base.uppercased()
        case .title: base.capitalized
        case .sentence: base.prefix(1).uppercased() + base.dropFirst().lowercased()
        }

        let number = recipe.numberStart + index
        // `{nom}` en dernier : un fichier dont le nom contient « {n} » ne doit pas être réinterprété.
        var result = recipe.template
        func fill(_ token: String, _ value: () -> String) {
            if result.contains(token) { result = result.replacingOccurrences(of: token, with: value()) }
        }
        fill("{nnn}") { padded(number, 3) }
        fill("{nn}") { padded(number, 2) }
        fill("{n}") { String(number) }
        fill("{date}") { day(item.modified) }
        fill("{créé}") { day(item.created) }
        fill("{prise}") { captureDay(item.path) ?? day(item.created) }
        fill("{dossier}") { PathTools.displayName(PathTools.name(of: PathTools.parent(of: item.path))) }
        fill("{nom}") { base }
        result = result.trimmingCharacters(in: .whitespaces)
        return ext.isEmpty || result.isEmpty ? result : result + "." + ext
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let digits = String(abs(number))
        return (number < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    private static func day(_ time: TimeInterval) -> String {
        Date(timeIntervalSince1970: time).formatted(.iso8601.year().month().day().dateSeparator(.dash))
    }

    /// Date de prise de vue enregistrée par l'appareil photo, au format `2026-12-26`.
    private static func captureDay(_ path: String) -> String? {
        guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String, text.count >= 10 else { return nil }
        return text.prefix(10).replacingOccurrences(of: ":", with: "-")
    }
}
