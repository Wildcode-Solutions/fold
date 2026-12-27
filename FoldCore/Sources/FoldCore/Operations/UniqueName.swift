import Foundation

/// Trouve un nom libre, à la manière du Finder en français.
public enum UniqueName {
    /// `photo.jpg` → `photo copie.jpg` → `photo copie 2.jpg`.
    public static func duplicate(of name: String, isDirectory: Bool, isTaken: (String) -> Bool) -> String {
        var (base, ext) = parts(name, isDirectory)
        // Dupliquer « x copie 3 » donne « x copie 4 », pas « x copie 3 copie ».
        if let range = base.range(of: #" copie( \d+)?$"#, options: .regularExpression) {
            base = String(base[..<range.lowerBound])
        }
        let first = assemble(base + " copie", ext)
        if !isTaken(first) { return first }
        return firstFree(from: 2, isTaken) { assemble("\(base) copie \($0)", ext) }
    }

    /// Le nom lui-même s'il est libre, sinon `photo 2.jpg`, `photo 3.jpg`…
    /// On n'incrémente jamais un nombre existant : « Facture 2024 » ne doit pas devenir « Facture 2025 ».
    public static func numbered(_ name: String, isDirectory: Bool, isTaken: (String) -> Bool) -> String {
        if !isTaken(name) { return name }
        let (base, ext) = parts(name, isDirectory)
        return firstFree(from: 2, isTaken) { assemble("\(base) \($0)", ext) }
    }

    private static func parts(_ name: String, _ isDirectory: Bool) -> (String, String) {
        // Un dossier « v1.2 » n'a pas d'extension ; « Projet.xcodeproj » en a une.
        if isDirectory, !TypeCatalog.directoryInfo(extension: PathTools.fileExtension(of: name).lowercased()).isPackage {
            return (name, "")
        }
        return PathTools.splitName(name)
    }

    private static func assemble(_ base: String, _ ext: String) -> String {
        // 255 octets au plus par nom : on raccourcit la base, jamais l'extension.
        let limit = 255 - (ext.isEmpty ? 0 : ext.utf8.count + 1)
        var text = base
        while text.utf8.count > limit, !text.isEmpty { text.removeLast() }
        return ext.isEmpty ? text : text + "." + ext
    }

    private static func firstFree(from start: Int, _ isTaken: (String) -> Bool, _ make: (Int) -> String) -> String {
        var number = start
        while isTaken(make(number)) { number += 1 }
        return make(number)
    }

    /// Vérifie un nom tapé par l'utilisateur. Rend `nil` s'il est utilisable.
    public static func problem(with name: String) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Le nom ne peut pas être vide." }
        if name == "." || name == ".." { return "Ce nom est réservé par le système." }
        if name.utf8.contains(0) || name.contains("\n") { return "Le nom contient un caractère interdit." }
        if name.utf8.count > 255 { return "Le nom est trop long." }
        return nil
    }
}
