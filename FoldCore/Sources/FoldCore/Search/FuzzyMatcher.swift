import Foundation

/// Repli de casse et d'accents, unité UTF-16 par unité UTF-16.
///
/// Garder une correspondance 1 pour 1 avec le nom d'origine permet de surligner
/// les bonnes lettres sans recalcul.
enum Folding {
    /// Marque les accents combinants (« e » + « ´ »), que la comparaison doit sauter.
    static let ignored: UInt16 = 0

    private static let table: [UInt16] = (0..<0x2000).map { value -> UInt16 in
        let unit = UInt16(value)
        if (0x0300...0x036F).contains(value) { return ignored }
        guard value > 0, let scalar = Unicode.Scalar(unit) else { return unit }
        let folded = String(Character(scalar))
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).utf16
        return folded.count == 1 ? folded.first! : unit
    }

    static func fold(_ text: String) -> [UInt16] {
        text.utf16.map { Int($0) < table.count ? table[Int($0)] : $0 }
    }
}

public struct FuzzyMatch: Sendable, Equatable {
    public let score: Int
    /// Plages UTF-16 à surligner dans le nom.
    public let ranges: [NSRange]

    init(score: Int, positions: [Int]) {
        self.score = score
        var merged: [NSRange] = []
        for position in positions.sorted() {
            if let last = merged.last, last.location + last.length == position {
                merged[merged.count - 1].length += 1
            } else {
                merged.append(NSRange(location: position, length: 1))
            }
        }
        ranges = merged
    }
}

/// Compare une saisie à des noms, sans tenir compte de la casse ni des accents.
public struct FuzzyMatcher: Sendable {
    private let words: [[UInt16]]
    private let letters: [UInt16]

    public init(_ query: String) {
        let folded = Folding.fold(query.precomposedStringWithCanonicalMapping).filter { $0 != Folding.ignored }
        words = folded.split(whereSeparator: { $0 == 32 || $0 == 160 }).map(Array.init)
        letters = Array(words.joined().prefix(48))
    }

    public var isEmpty: Bool { letters.isEmpty }

    /// Chaque mot de la saisie apparaît tel quel dans le nom, dans n'importe quel ordre.
    public func literal(_ candidate: String) -> FuzzyMatch? {
        guard !words.isEmpty else { return FuzzyMatch(score: 0, positions: []) }
        let text = Folding.fold(candidate)
        let original = Array(candidate.utf16)
        var score = 0
        var positions: [Int] = []
        for word in words {
            guard let found = Self.bestOccurrence(of: word, in: text, original: original) else { return nil }
            score += found.score
            positions += found.positions
        }
        return FuzzyMatch(score: score - text.count / 4, positions: Array(Set(positions)))
    }

    /// Les lettres de la saisie apparaissent dans l'ordre, pas forcément à la suite.
    /// `rdme` trouve `README.md`, `mvc` trouve `MainViewController`.
    public func fuzzy(_ candidate: String) -> FuzzyMatch? {
        let n = letters.count
        guard n > 0 else { return FuzzyMatch(score: 0, positions: []) }
        let text = Folding.fold(candidate)
        let original = Array(candidate.utf16)
        let m = min(text.count, 512)
        guard m >= n, Self.isSubsequence(letters, of: text) else { return nil }

        // Programmation dynamique : `scores[i][j]` est le meilleur score où la lettre `i`
        // tombe sur la position `j`. Un trou coûte 3, puis 1 par caractère sauté.
        let impossible = Int.min / 2
        var scores = [Int](repeating: impossible, count: n * m)
        var origins = [Int](repeating: -1, count: n * m)
        for i in 0..<n {
            var running = impossible
            var runningOrigin = -1
            for j in i..<m {
                if i > 0, j >= 2 {
                    // Le meilleur point de départ pour un saut jusqu'à `j`.
                    let candidateStart = scores[(i - 1) * m + j - 2]
                    running = running == impossible ? impossible : running - 1
                    if candidateStart > impossible, candidateStart - 3 > running {
                        running = candidateStart - 3
                        runningOrigin = j - 2
                    }
                }
                guard text[j] == letters[i] else { continue }
                let value = 16 + Self.bonus(at: j, in: original)
                if i == 0 {
                    scores[j] = value + Self.bonus(at: j, in: original) - min(j, 12)
                    continue
                }
                let adjacent = j > 0 ? scores[(i - 1) * m + j - 1] : impossible
                if adjacent > impossible, adjacent + 6 >= running {
                    scores[i * m + j] = adjacent + 6 + value
                    origins[i * m + j] = j - 1
                } else if running > impossible {
                    scores[i * m + j] = running + value
                    origins[i * m + j] = runningOrigin
                }
            }
        }

        var best = impossible, end = -1
        for j in (n - 1)..<m where scores[(n - 1) * m + j] > best {
            best = scores[(n - 1) * m + j]
            end = j
        }
        guard end >= 0 else { return nil }
        var positions = [Int](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            positions[i] = end
            end = origins[i * m + end]
        }
        return FuzzyMatch(score: best - text.count / 4, positions: positions)
    }

    /// Correspondance littérale si possible, floue sinon.
    public func match(_ candidate: String) -> FuzzyMatch? {
        if let exact = literal(candidate) {
            return FuzzyMatch(score: exact.score + 1000, positions: exact.ranges.flatMap { Array($0.location..<$0.location + $0.length) })
        }
        return fuzzy(candidate)
    }

    // MARK: - Fichiers

    public func literal(_ item: FileItem) -> FuzzyMatch? { compare(item, literal) }
    public func fuzzy(_ item: FileItem) -> FuzzyMatch? { compare(item, fuzzy) }
    public func match(_ item: FileItem) -> FuzzyMatch? { compare(item, match) }

    /// Le nom affiché d'abord, puis celui du disque : « Calculator » trouve aussi la Calculette.
    /// Les lettres à surligner ne valent que pour le nom affiché.
    private func compare(_ item: FileItem, _ test: (String) -> FuzzyMatch?) -> FuzzyMatch? {
        if let found = test(item.displayName) { return found }
        guard item.localizedName != nil, let found = test(item.name) else { return nil }
        return FuzzyMatch(score: found.score, positions: [])
    }

    // MARK: - Détails

    private static func isSubsequence(_ needle: [UInt16], of text: [UInt16]) -> Bool {
        var i = 0
        for unit in text where unit == needle[i] {
            i += 1
            if i == needle.count { return true }
        }
        return false
    }

    private static func bestOccurrence(
        of word: [UInt16], in text: [UInt16], original: [UInt16]
    ) -> (score: Int, positions: [Int])? {
        var best: (score: Int, positions: [Int])?
        for start in text.indices where text[start] == word[0] {
            var positions: [Int] = []
            var i = start, k = 0
            while i < text.count, k < word.count {
                if text[i] == Folding.ignored {
                    i += 1
                } else if text[i] == word[k] {
                    positions.append(i)
                    i += 1
                    k += 1
                } else {
                    break
                }
            }
            guard k == word.count else { continue }
            var score = word.count * 20 + bonus(at: start, in: original) * 2
            if start == 0 { score += 20 }
            if i == text.count || !isAlphanumeric(original[i]) { score += 6 }
            if best == nil || score > best!.score { best = (score, positions) }
        }
        return best
    }

    /// Débuts de mot et bosses de casse comptent plus : c'est ce qu'on tape spontanément.
    private static func bonus(at index: Int, in original: [UInt16]) -> Int {
        guard index > 0 else { return 10 }
        let previous = original[index - 1], current = original[index]
        if !isAlphanumeric(previous) { return 8 }
        if isUppercase(current), !isUppercase(previous) { return 7 }
        if isDigit(current), !isDigit(previous) { return 4 }
        return 0
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 48 && unit <= 57 }
    private static func isUppercase(_ unit: UInt16) -> Bool { unit >= 65 && unit <= 90 }
    private static func isAlphanumeric(_ unit: UInt16) -> Bool {
        isDigit(unit) || isUppercase(unit) || (unit >= 97 && unit <= 122) || unit >= 0xC0
    }
}

/// Filtre instantané du dossier affiché.
public enum NameFilter {
    public struct Result: Sendable {
        public var items: [FileItem]
        public var highlights: [String: [NSRange]]
        /// Le résultat le plus probable, à présélectionner.
        public var best: String?
    }

    /// Garde l'ordre d'origine : la liste se resserre au lieu de se mélanger.
    /// Le flou ne sert que si aucune correspondance littérale n'existe, pour éviter le bruit.
    public static func apply(_ query: String, to items: [FileItem]) -> Result {
        let matcher = FuzzyMatcher(query)
        guard !matcher.isEmpty else { return Result(items: items, highlights: [:], best: nil) }
        let literal = collect(items) { matcher.literal($0) }
        return literal.items.isEmpty ? collect(items) { matcher.fuzzy($0) } : literal
    }

    private static func collect(_ items: [FileItem], _ match: (FileItem) -> FuzzyMatch?) -> Result {
        var result = Result(items: [], highlights: [:], best: nil)
        var bestScore = Int.min
        for item in items {
            guard let found = match(item) else { continue }
            result.items.append(item)
            result.highlights[item.path] = found.ranges
            if found.score > bestScore {
                bestScore = found.score
                result.best = item.path
            }
        }
        return result
    }
}
