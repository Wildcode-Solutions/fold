import Foundation

/// Manipulation de chemins POSIX. Tout passe par des `String` : construire des `URL`
/// pour chaque élément d'un dossier de 50 000 fichiers coûterait trop cher.
public enum PathTools {
    public static let home: String = NSHomeDirectory()

    public static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    public static func parent(of path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")) else { return "/" }
        if slash == path.startIndex { return "/" }
        return String(path[..<slash])
    }

    public static func name(of path: String) -> String {
        if path == "/" { return "/" }
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")) else { return path }
        return String(path[path.utf8.index(after: slash)...])
    }

    /// Extension sans le point. `.bashrc` et `README` n'en ont pas.
    public static func fileExtension(of name: String) -> String {
        guard let dot = name.utf8.lastIndex(of: UInt8(ascii: ".")),
              dot != name.startIndex else { return "" }
        let ext = name[name.utf8.index(after: dot)...]
        // « Rapport v1. final » n'a pas d'extension : un espace la disqualifie.
        guard !ext.isEmpty, !ext.utf8.contains(UInt8(ascii: " ")) else { return "" }
        return String(ext)
    }

    /// Sépare « archive.tar.gz » en (« archive », « tar.gz »).
    public static func splitName(_ name: String) -> (base: String, ext: String) {
        let ext = fileExtension(of: name)
        guard !ext.isEmpty else { return (name, "") }
        let base = String(name.dropLast(ext.count + 1))
        if base.lowercased().hasSuffix(".tar"), base.count > 4 {
            return (String(base.dropLast(4)), String(base.suffix(3)) + "." + ext)
        }
        return (base, ext)
    }

    /// `true` si `path` est `ancestor` ou se trouve quelque part dedans.
    public static func isSameOrInside(_ path: String, _ ancestor: String) -> Bool {
        if path == ancestor || ancestor == "/" { return true }
        return path.hasPrefix(ancestor) && path.utf8.count > ancestor.utf8.count
            && path.utf8[path.utf8.index(path.utf8.startIndex, offsetBy: ancestor.utf8.count)] == UInt8(ascii: "/")
    }

    /// Le chemin exact tel que le disque le connaît : liens résolus et bonne casse.
    /// Rend le chemin d'origine si l'élément n'existe pas.
    public static func canonical(_ path: String) -> String {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return resolvedByRealpath(path) }
        defer { close(fd) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return resolvedByRealpath(path) }
        return stringFromCBuffer(buffer)
    }

    private static func resolvedByRealpath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func stringFromCBuffer(_ buffer: [CChar]) -> String {
        buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// Existe-t-il quelque chose à ce chemin ? Un lien cassé compte comme existant,
    /// contrairement à `FileManager.fileExists` : sinon on l'écraserait sans le voir.
    public static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    public static func device(of path: String) -> dev_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_dev : nil
    }

    /// Les deux chemins désignent-ils le même objet sur le disque ?
    public static func isSameObject(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return lstat(a, &x) == 0 && lstat(b, &y) == 0 && x.st_ino == y.st_ino && x.st_dev == y.st_dev
    }

    /// Remplace le dossier personnel par `~`, pour l'affichage.
    public static func abbreviated(_ path: String) -> String {
        if path == home { return "~" }
        return isSameOrInside(path, home) ? "~" + path.dropFirst(home.count) : path
    }

    /// Espace en ligne qui contient ce chemin. macOS les range au fond de la Bibliothèque, sous des noms
    /// qui ne disent rien : `~/Library/Mobile Documents/com~apple~CloudDocs` est iCloud Drive.
    public static func cloudRoot(of path: String) -> (path: String, name: String)? {
        let icloud = join(home, "Library/Mobile Documents/com~apple~CloudDocs")
        if isSameOrInside(path, icloud) { return (icloud, "iCloud Drive") }
        let storage = join(home, "Library/CloudStorage")
        guard path != storage, isSameOrInside(path, storage), let folder = path.dropFirst(storage.count).split(separator: "/").first else { return nil }
        // « GoogleDrive-prenom@exemple.fr » : le fournisseur suffit.
        return (join(storage, String(folder)), String(folder.split(separator: "-", maxSplits: 1).first ?? folder))
    }

    /// Chemin à lire, pas à recopier : `~/Téléchargements`, `iCloud Drive/Factures`.
    public static func readable(_ path: String) -> String {
        if let cloud = cloudRoot(of: path) { return cloud.name + path.dropFirst(cloud.path.count) }
        guard path != home, isSameOrInside(path, home) else { return abbreviated(path) }
        // Seuls les dossiers rangés directement dans la maison portent un nom traduit.
        let parts = path.dropFirst(home.count + 1).split(separator: "/", maxSplits: 1)
        return (["~", LocalizedName.of(join(home, String(parts[0])))] + parts.dropFirst().map(String.init)).joined(separator: "/")
    }

    /// Transforme ce que tape l'utilisateur (`~/x`, `file://…`, chemin relatif) en chemin absolu.
    public static func expand(_ input: String, relativeTo directory: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chemin collé depuis un terminal ou un message : on retire les guillemets.
        if text.count >= 2, let quote = text.first, quote == "\"" || quote == "'", text.last == quote {
            text = String(text.dropFirst().dropLast())
        }
        if text.hasPrefix("file://"), let url = URL(string: text) { text = url.path(percentEncoded: false) }
        if text == "~" || text.hasPrefix("~/") {
            text = home + text.dropFirst(1)
        } else if !text.hasPrefix("/") {
            text = join(directory, text)
        }
        return normalized(text)
    }

    /// Retire `.`, `..` et les barres en trop. `standardizingPath` ferait aussi disparaître
    /// `/private`, et un même dossier aurait alors deux chemins.
    private static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Le plus proche ancêtre qui existe encore.
    public static func nearestExisting(_ path: String) -> String {
        var current = path
        while current != "/" && !isDirectory(current) { current = parent(of: current) }
        return current
    }

    /// macOS stocke `/` sous la forme `:` dans les noms. On affiche comme le Finder.
    public static func displayName(_ name: String) -> String {
        name.utf8.contains(UInt8(ascii: ":")) ? name.replacingOccurrences(of: ":", with: "/") : name
    }

    public static func diskName(fromDisplay name: String) -> String {
        name.utf8.contains(UInt8(ascii: "/")) ? name.replacingOccurrences(of: "/", with: ":") : name
    }
}
