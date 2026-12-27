import Foundation

/// Propose la suite d'un chemin en cours de saisie.
public enum PathCompletion {
    public static func looksLikePath(_ text: String) -> Bool {
        text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("./") || text.hasPrefix("../") || text.hasPrefix("file://")
    }

    /// Dossiers puis fichiers dont le nom commence par ce qui suit le dernier `/`, puis qui le contiennent.
    public static func suggestions(for text: String, relativeTo directory: String, limit: Int = 30) -> [FileItem] {
        let endsWithSlash = text.hasSuffix("/")
        let expanded = PathTools.expand(text, relativeTo: directory)
        let isWhole = endsWithSlash || text == "~" || text == "/"
        let folder = isWhole ? expanded : PathTools.parent(of: expanded)
        let typed = isWhole ? "" : PathTools.name(of: expanded)
        guard let items = try? DirectoryReader.read(folder) else { return [] }

        let matcher = FuzzyMatcher(typed)
        let wantsHidden = typed.hasPrefix(".")
        let scored = items.compactMap { item -> (item: FileItem, score: Int)? in
            if item.isHidden, !wantsHidden { return nil }
            guard !matcher.isEmpty else { return (item, 0) }
            guard let match = matcher.literal(item.name) else { return nil }
            let startsHere = match.ranges.first?.location == 0
            return (item, startsHere ? 2 : 1)
        }
        let sorted = Sorter.sort(scored.map(\.item), by: SortOrder())
        let scores = Dictionary(scored.map { ($0.item.path, $0.score) }, uniquingKeysWith: { a, _ in a })
        let first = sorted.filter { scores[$0.path] != 1 }, second = sorted.filter { scores[$0.path] == 1 }
        return Array((first + second).prefix(limit))
    }
}
