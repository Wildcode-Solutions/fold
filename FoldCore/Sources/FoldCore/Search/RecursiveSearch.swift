import Foundation
import Synchronization

/// Recherche directe sur le disque, sans index : trouve aussi ce que Spotlight ignore
/// (dossiers exclus, fichiers cachés, disques externes non indexés).
public enum RecursiveSearch {
    public struct Hit: Sendable {
        public let item: FileItem
        public let score: Int
        public let highlights: [NSRange]

        public init(item: FileItem, score: Int = 0, highlights: [NSRange] = []) {
            self.item = item
            self.score = score
            self.highlights = highlights
        }
    }

    /// Cherche par nom. Bloquant ; les résultats arrivent par lots, depuis n'importe quel fil.
    public static func names(
        in root: String, query: String, includeHidden: Bool, limit: Int = 5000,
        isCancelled: @escaping @Sendable () -> Bool,
        onBatch: @escaping @Sendable ([Hit]) -> Void
    ) {
        let matcher = FuzzyMatcher(query)
        guard !matcher.isEmpty else { return }
        let prefilter = NamePrefilter(query)
        let found = Atomic<Int>(0)
        let walker = ParallelWalker(roots: [root])
        walker.run { directory, buffer in
            if isCancelled() || found.load(ordering: .relaxed) >= limit {
                walker.stop()
                return []
            }
            var hits: [Hit] = []
            let subfolders = scan(directory, buffer, includeHidden: includeHidden) { entry, path in
                guard prefilter.mayMatch(entry.namePointer), matcher.literal(entry.name) != nil,
                      let item = DirectoryReader.item(at: path), let match = matcher.literal(item) else { return }
                hits.append(Hit(item: item, score: match.score, highlights: match.ranges))
            }
            if !hits.isEmpty {
                found.add(hits.count, ordering: .relaxed)
                onBatch(hits)
            }
            return subfolders
        }
    }

    /// Cherche dans le contenu des fichiers texte. Les documents (PDF, Pages, Word…)
    /// passent par Spotlight, voir `SpotlightSearch`.
    public static func contents(
        in root: String, text: String, includeHidden: Bool, limit: Int = 2000,
        isCancelled: @escaping @Sendable () -> Bool,
        onBatch: @escaping @Sendable ([Hit]) -> Void
    ) {
        guard let needle = ByteNeedle(text) else { return }
        let found = Atomic<Int>(0)
        let walker = ParallelWalker(roots: [root])
        walker.run { directory, buffer in
            if isCancelled() || found.load(ordering: .relaxed) >= limit {
                walker.stop()
                return []
            }
            var candidates: [String] = []
            let subfolders = scan(directory, buffer, includeHidden: includeHidden) { entry, path in
                if entry.isRegular, !entry.isDataless, entry.size > 0, entry.size <= 16 * 1024 * 1024 { candidates.append(path) }
            }
            for path in candidates {
                if isCancelled() {
                    walker.stop()
                    return []
                }
                if needle.occurs(inFile: path), let item = DirectoryReader.item(at: path) {
                    found.add(1, ordering: .relaxed)
                    onBatch([Hit(item: item, score: 0, highlights: [])])
                }
            }
            return subfolders
        }
    }

    /// Parcourt un dossier, rend ses sous-dossiers. N'entre ni dans les applications
    /// et autres paquets, ni dans les volumes montés, ni dans ce qui est resté dans le cloud.
    private static func scan(
        _ directory: String, _ buffer: UnsafeMutableRawBufferPointer, includeHidden: Bool,
        _ visit: (RawEntry, String) -> Void
    ) -> [String] {
        var subfolders: [String] = []
        try? BulkEnumerator.forEach(in: directory, detail: .sizes, buffer: buffer) { entry in
            let hidden = entry.namePointer.pointee == CChar(UInt8(ascii: ".")) || entry.flags & UInt32(UF_HIDDEN) != 0
            if hidden, !includeHidden { return true }
            let name = entry.name
            let path = PathTools.join(directory, name)
            visit(entry, path)
            if entry.isDirectory, !entry.isMountPoint, !entry.isDataless {
                let ext = PathTools.fileExtension(of: name).lowercased()
                if ext.isEmpty || !TypeCatalog.directoryInfo(extension: ext).isPackage { subfolders.append(path) }
            }
            return true
        }
        return subfolders
    }
}

/// Premier tri sur les octets bruts du nom : évite de fabriquer une `String` par fichier.
/// Peut laisser passer trop de noms, n'en rejette jamais à tort.
struct NamePrefilter {
    private let word: [UInt8]?

    init(_ query: String) {
        let words = query.split(separator: " ")
        let longest = words.max { $0.utf8.count < $1.utf8.count }.map { Array($0.lowercased().utf8) }
        word = longest.flatMap { $0.allSatisfy { $0 < 0x80 } ? $0 : nil }
    }

    func mayMatch(_ name: UnsafePointer<CChar>) -> Bool {
        guard let word else { return true }
        var i = 0
        while true {
            let byte = UInt8(bitPattern: name[i])
            if byte == 0 { return false }
            // Accents : seul le comparateur complet sait trancher.
            if byte >= 0x80 { return true }
            if Self.lower(byte) == word[0] {
                var k = 1
                while k < word.count, Self.lower(UInt8(bitPattern: name[i + k])) == word[k] { k += 1 }
                if k == word.count { return true }
            }
            i += 1
        }
    }

    static func lower(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }
}

/// Recherche d'un texte dans un fichier, sans distinction de casse pour l'ASCII.
struct ByteNeedle: Sendable {
    private let bytes: [UInt8]

    init?(_ text: String) {
        bytes = text.trimmingCharacters(in: .whitespaces).utf8.map(NamePrefilter.lower)
        if bytes.isEmpty { return nil }
    }

    func occurs(inFile path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= bytes.count else { return false }
        let size = Int(info.st_size)

        // Lecture par blocs avec chevauchement plutôt que `mmap` : un fichier tronqué
        // pendant la lecture ferait planter l'app avec un accès mémoire invalide.
        let blockSize = 256 * 1024
        let overlap = bytes.count - 1
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: min(blockSize, size) + overlap, alignment: 16)
        defer { buffer.deallocate() }
        var kept = 0
        var isFirst = true
        while true {
            let count = Foundation.read(fd, buffer.baseAddress! + kept, buffer.count - kept)
            if count <= 0 { return false }
            let filled = UnsafeRawBufferPointer(rebasing: buffer[0..<(kept + count)])
            if isFirst {
                isFirst = false
                // Un octet nul au début : fichier binaire, on passe.
                if memchr(filled.baseAddress!, 0, min(filled.count, 4096)) != nil { return false }
            }
            if contains(filled) { return true }
            kept = min(overlap, filled.count)
            if kept > 0 { memmove(buffer.baseAddress!, filled.baseAddress! + filled.count - kept, kept) }
        }
    }

    private func contains(_ haystack: UnsafeRawBufferPointer) -> Bool {
        guard haystack.count >= bytes.count else { return false }
        let first = bytes[0]
        let upper = first >= 97 && first <= 122 ? first - 32 : first
        return bytes.withUnsafeBufferPointer { needle in
            var i = 0
            let end = haystack.count - needle.count
            while i <= end {
                let byte = haystack[i]
                if byte == first || byte == upper {
                    var k = 1
                    while k < needle.count, NamePrefilter.lower(haystack[i + k]) == needle[k] { k += 1 }
                    if k == needle.count { return true }
                }
                i += 1
            }
            return false
        }
    }
}
