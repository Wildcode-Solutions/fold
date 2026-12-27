import Foundation
import Synchronization
import UniformTypeIdentifiers

/// Ce qu'on sait d'une extension. Calculé une fois par extension puis gardé en mémoire :
/// interroger Launch Services pour chaque fichier serait le premier frein à la fluidité.
public struct TypeInfo: Sendable {
    public enum Category: Sendable, Hashable {
        case image, video, audio, pdf, document, code, archive, application, font, model, other
    }
    public let type: UTType
    public let description: String
    public let isPackage: Bool
    public let category: Category

    /// L'aperçu du contenu est plus parlant que l'icône générique.
    public var hasVisualPreview: Bool {
        switch category {
        case .image, .video, .pdf, .model, .font: true
        default: false
        }
    }
}

public enum TypeCatalog {
    private static let files = Mutex<[String: TypeInfo]>([:])
    private static let directories = Mutex<[String: TypeInfo]>([:])

    public static func info(for item: FileItem) -> TypeInfo {
        switch item.kind {
        case .folder: folder
        case .package: directoryInfo(extension: item.fileExtension)
        case .file, .special: fileInfo(extension: item.fileExtension)
        }
    }

    public static let folder = TypeInfo(type: .folder, description: "Dossier", isPackage: false, category: .other)

    public static func fileInfo(extension ext: String) -> TypeInfo {
        if let known = files.withLock({ $0[ext] }) { return known }
        let info = make(ext, isDirectory: false)
        files.withLock { $0[ext] = info }
        return info
    }

    public static func directoryInfo(extension ext: String) -> TypeInfo {
        if let known = directories.withLock({ $0[ext] }) { return known }
        let info = make(ext, isDirectory: true)
        directories.withLock { $0[ext] = info }
        return info
    }

    private static func make(_ ext: String, isDirectory: Bool) -> TypeInfo {
        guard !ext.isEmpty else {
            return TypeInfo(type: isDirectory ? .folder : .data,
                            description: isDirectory ? "Dossier" : "Document",
                            isPackage: false, category: .other)
        }
        let type = UTType(filenameExtension: ext, conformingTo: isDirectory ? .directory : .data)
            ?? (isDirectory ? .folder : .data)
        let fallback = isDirectory ? "Dossier" : "Document \(ext.uppercased())"
        let description = type.isDynamic ? fallback : (type.localizedDescription ?? fallback)
        return TypeInfo(
            type: type,
            description: description.prefix(1).uppercased() + description.dropFirst(),
            isPackage: isDirectory && (type.conforms(to: .package) || type.conforms(to: .application)),
            category: category(of: type, ext: ext)
        )
    }

    private static let codeExtensions: Set<String> = [
        "js", "jsx", "ts", "tsx", "mjs", "cjs", "vue", "svelte", "astro", "css", "scss", "less", "json", "jsonc",
        "yml", "yaml", "toml", "rs", "go", "kt", "dart", "lua", "zig", "sql", "graphql", "prisma", "env", "lock",
    ]

    private static func category(of type: UTType, ext: String) -> TypeInfo.Category {
        // `.ts` est officiellement une vidéo MPEG ; dans un dossier de projet c'est du TypeScript.
        if codeExtensions.contains(ext) { return .code }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .audiovisualContent) { return .video }
        if type.conforms(to: .application) { return .application }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .font) { return .font }
        if type.conforms(to: .threeDContent) { return .model }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return .code }
        if type.conforms(to: .text) || type.conforms(to: .compositeContent)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) { return .document }
        return .other
    }
}
