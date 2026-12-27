import Foundation

/// Un élément du système de fichiers, lu en une seule passe avec ses métadonnées.
///
/// C'est une valeur immuable : quand quelque chose change sur le disque, on relit
/// le dossier et on compare l'ancienne liste avec la nouvelle.
public struct FileItem: Sendable, Hashable, Identifiable {
    public enum Kind: UInt8, Sendable, Hashable {
        case file
        /// Dossier dans lequel on peut entrer (y compris via un lien symbolique).
        case folder
        /// Dossier présenté comme un fichier : application, projet Xcode…
        case package
        /// Socket, tube nommé, périphérique.
        case special
    }

    public let path: String
    public let name: String
    public let kind: Kind
    public let isSymlink: Bool
    public let isAlias: Bool
    public let isHidden: Bool
    /// Le contenu est dans le cloud et n'est pas encore téléchargé.
    public let isCloudOnly: Bool
    public let isLocked: Bool
    public let hasCustomIcon: Bool
    /// Couleur d'étiquette du Finder, de 0 (aucune) à 7.
    public let label: UInt8
    /// Taille logique en octets. Vaut 0 pour un dossier.
    public let size: Int64
    /// Place réellement occupée sur le disque.
    public let diskSize: Int64
    /// Nombre d'éléments directs d'un dossier, ou -1 si inconnu.
    public let childCount: Int
    public let created: TimeInterval
    public let modified: TimeInterval
    public let added: TimeInterval
    public let inode: UInt64
    public let permissions: UInt16
    /// Nom traduit par macOS : « Calculette » pour `Calculator.app`. Absent pour presque tout.
    public let localizedName: String?

    /// Le nom à montrer, à trier et à filtrer. Celui du disque, `name`, sert à tout le reste.
    public var displayName: String { localizedName ?? PathTools.displayName(name) }
    public var isApplication: Bool { kind == .package && fileExtension == "app" }

    public var id: String { path }
    public var isFolder: Bool { kind == .folder }
    public var isDirectory: Bool { kind == .folder || kind == .package }
    public var url: URL { URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory) }

    /// Extension en minuscules, sans le point. Vide pour les dossiers.
    public var fileExtension: String {
        kind == .folder ? "" : PathTools.fileExtension(of: name).lowercased()
    }

    public init(
        path: String, name: String, kind: Kind, isSymlink: Bool = false, isAlias: Bool = false,
        isHidden: Bool = false, isCloudOnly: Bool = false, isLocked: Bool = false,
        hasCustomIcon: Bool = false, label: UInt8 = 0, size: Int64 = 0, diskSize: Int64 = 0,
        childCount: Int = -1, created: TimeInterval = 0, modified: TimeInterval = 0,
        added: TimeInterval = 0, inode: UInt64 = 0, permissions: UInt16 = 0, localizedName: String? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.isSymlink = isSymlink
        self.isAlias = isAlias
        self.isHidden = isHidden
        self.isCloudOnly = isCloudOnly
        self.isLocked = isLocked
        self.hasCustomIcon = hasCustomIcon
        self.label = label
        self.size = size
        self.diskSize = diskSize
        self.childCount = childCount
        self.created = created
        self.modified = modified
        self.added = added
        self.inode = inode
        self.permissions = permissions
        self.localizedName = localizedName
    }
}
