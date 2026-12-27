import AppKit
import FoldCore

extension Notification.Name {
    static let clipboardChanged = Notification.Name("fold.clipboardChanged")
}

/// Couper, copier, coller des fichiers. Compatible avec le Finder et les autres apps :
/// un élément coupé ici puis collé ailleurs y est simplement copié, rien ne se perd.
final class FileClipboard {
    static let shared = FileClipboard()

    enum Content {
        case files([String], isCut: Bool)
        case image(Data, extension: String)
        case text(String)
        case link(URL)
    }

    private var cut: Set<String> = []
    private var cutCount = -1
    /// Remplacé par un presse-papiers à part pendant les essais.
    var pasteboard = NSPasteboard.general

    /// Vrai tant que rien d'autre n'a été copié depuis.
    func isCut(_ path: String) -> Bool { cutCount == pasteboard.changeCount && cut.contains(path) }
    var hasCut: Bool { cutCount == pasteboard.changeCount && !cut.isEmpty }

    func write(_ items: [FileItem], cutting: Bool) {
        guard !items.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { $0.url as NSURL })
        cut = cutting ? Set(items.map(\.path)) : []
        cutCount = cutting ? pasteboard.changeCount : -1
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }

    func write(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        forgetCut()
    }

    func forgetCut() {
        guard !cut.isEmpty else { return }
        cut = []
        cutCount = -1
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }

    var content: Content? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return .files(urls.map(\.cleanPath), isCut: hasCut) }
        if let png = pasteboard.data(forType: .png) { return .image(png, extension: "png") }
        if let tiff = pasteboard.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return .image(png, extension: "png")
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return nil }
        if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), !text.contains("\n") { return .link(url) }
        return .text(text)
    }

    /// Ce que « Coller » ferait, pour le titre du menu.
    var pasteTitle: String {
        let types = pasteboard.types ?? []
        if types.contains(.fileURL) { return hasCut ? "Déplacer ici" : "Coller" }
        if types.contains(.png) || types.contains(.tiff) { return "Coller l’image comme fichier" }
        if types.contains(.string) { return "Coller le texte comme fichier" }
        return "Coller"
    }

    var hasFiles: Bool { pasteboard.types?.contains(.fileURL) == true }
    var canPaste: Bool { !(pasteboard.types ?? []).isDisjoint(with: [.fileURL, .png, .tiff, .string]) }
}

extension Array where Element: Hashable {
    fileprivate func isDisjoint(with other: Set<Element>) -> Bool { !contains(where: other.contains) }
}

extension URL {
    /// Chemin sans barre finale ni caractères codés.
    nonisolated var cleanPath: String {
        let path = path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
