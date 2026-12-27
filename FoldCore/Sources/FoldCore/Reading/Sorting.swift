import Foundation

public enum SortKey: String, Codable, CaseIterable, Sendable {
    case name, modified, created, added, size, kind

    public var title: String {
        switch self {
        case .name: "Nom"
        case .modified: "Modifié"
        case .created: "Créé"
        case .added: "Ajouté"
        case .size: "Taille"
        case .kind: "Type"
        }
    }

    /// Le sens le plus utile au premier clic : récent d'abord, gros d'abord, A d'abord.
    public var naturallyAscending: Bool { self == .name || self == .kind }
}

public struct SortOrder: Codable, Hashable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }
}

/// Clé de tri « naturelle » : `fichier 2` avant `fichier 10`, sans tenir compte de la casse
/// ni des accents. On la calcule une fois par nom, puis comparer revient à un `memcmp`,
/// sept fois plus rapide que `localizedStandardCompare` pour le même ordre.
public struct NaturalKey: Sendable {
    let bytes: ContiguousArray<UInt8>
    let original: String

    public init(_ name: String) {
        original = name
        var text = name
        if !name.utf8.allSatisfy({ $0 < 0x80 }) {
            text = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        }
        var output = ContiguousArray<UInt8>()
        output.reserveCapacity(text.utf8.count + 8)
        text.withUTF8 { source in
            var i = 0
            while i < source.count {
                let byte = source[i]
                guard byte >= 48, byte <= 57 else {
                    output.append(Self.rank[Int(byte)])
                    i += 1
                    continue
                }
                // Une suite de chiffres se compare d'abord par longueur, donc par valeur.
                var start = i
                while start < source.count, source[start] == 48 { start += 1 }
                var end = start
                while end < source.count, source[end] >= 48, source[end] <= 57 { end += 1 }
                output.append(Self.digitMarker)
                output.append(UInt8(min(end - start, 255)))
                output.append(contentsOf: source[start..<end])
                i = end
            }
        }
        bytes = output
    }

    private static let digitMarker: UInt8 = 48

    /// Ordre de la ponctuation tel que le Finder l'applique, puis chiffres, puis lettres.
    private static let rank: [UInt8] = {
        var table = (0...255).map { UInt8($0) }
        let punctuation = Array(" _-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~$".utf8)
        for (index, byte) in punctuation.enumerated() { table[Int(byte)] = UInt8(index + 1) }
        for upper in 65...90 { table[upper] = UInt8(upper + 32) }
        return table
    }()

    public static func precedes(_ a: NaturalKey, _ b: NaturalKey) -> Bool { compare(a, b) < 0 }

    static func compare(_ a: NaturalKey, _ b: NaturalKey) -> Int {
        let result = a.bytes.withUnsafeBufferPointer { x in
            b.bytes.withUnsafeBufferPointer { y in
                let common = min(x.count, y.count)
                let order = common == 0 ? 0 : Int(memcmp(x.baseAddress!, y.baseAddress!, common))
                return order != 0 ? order : x.count - y.count
            }
        }
        // Même clé : seuls la casse ou les accents diffèrent, on laisse le système trancher.
        return result != 0 ? result : a.original.localizedStandardCompare(b.original).rawValue
    }
}

public enum Sorter {
    /// - Parameter folderSizes: tailles déjà calculées, pour ranger les dossiers par taille.
    public static func sort(_ items: [FileItem], by order: SortOrder, folderSizes: [String: Int64] = [:]) -> [FileItem] {
        struct Row {
            let item: FileItem
            let key: NaturalKey
            let number: Double
            let text: String
            let isFolder: Bool
        }
        let rows = items.map { item in
            let number: Double = switch order.key {
            case .modified: item.modified
            case .created: item.created
            case .added: item.added
            // Une application est un dossier, même si elle se range parmi les fichiers.
            case .size: item.isDirectory ? Double(folderSizes[item.path] ?? -1) : Double(item.size)
            case .name, .kind: 0
            }
            return Row(item: item, key: NaturalKey(item.displayName), number: number,
                       text: order.key == .kind ? TypeCatalog.info(for: item).description : "",
                       isFolder: item.isFolder)
        }
        return rows.sorted { a, b in
            if order.foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
            switch order.key {
            case .name:
                let result = NaturalKey.compare(a.key, b.key)
                return order.ascending ? result < 0 : result > 0
            case .kind:
                if a.text != b.text {
                    let ascending = a.text.localizedStandardCompare(b.text) == .orderedAscending
                    return ascending == order.ascending
                }
            case .modified, .created, .added, .size:
                if a.number != b.number { return (a.number < b.number) == order.ascending }
            }
            // À égalité, toujours par nom croissant : l'ordre reste stable et lisible.
            return NaturalKey.precedes(a.key, b.key)
        }.map(\.item)
    }
}
