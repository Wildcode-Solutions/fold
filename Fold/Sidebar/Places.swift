import AppKit
import FoldCore

/// Dossiers favoris, dans l'ordre choisi.
final class Favorites {
    static let shared = Favorites()
    private(set) var paths: [String]

    private init() {
        let home = PathTools.home
        paths = Storage.load("favoris")
            ?? [home] + ["Desktop", "Documents", "Downloads"].map { PathTools.join(home, $0) } + ["/Applications"]
    }

    func add(_ new: [String], at index: Int? = nil) {
        // Déposer un favori déjà présent le déplace.
        let position = index.map { target in target - paths[..<min(target, paths.count)].count(where: new.contains) } ?? paths.count
        paths.removeAll(where: new.contains)
        paths.insert(contentsOf: new, at: min(max(0, position), paths.count))
        save()
    }

    func remove(_ path: String) {
        paths.removeAll { $0 == path }
        save()
    }

    private func save() {
        Storage.save(paths, "favoris")
        NotificationCenter.default.post(name: .favoritesChanged, object: nil)
    }
}

/// Un endroit de la barre latérale.
struct Place: Hashable {
    enum Kind: Hashable { case favorite, cloud, disk(isEjectable: Bool), trash }
    let path: String
    let name: String
    let symbol: String
    let kind: Kind
    /// Place libre et capacité, pour les disques.
    var free: Int64?
    var capacity: Int64?

    var isEjectable: Bool { kind == .disk(isEjectable: true) }

    static func favorite(_ path: String) -> Place {
        Place(path: path, name: path == PathTools.home ? "Maison" : LocalizedName.of(path), symbol: symbol(for: path), kind: .favorite)
    }

    private static let symbols: [String: String] = {
        let home = PathTools.home
        return [
            home: "house", PathTools.join(home, "Desktop"): "menubar.dock.rectangle", PathTools.join(home, "Documents"): "doc",
            PathTools.join(home, "Downloads"): "arrow.down.circle", PathTools.join(home, "Pictures"): "photo",
            PathTools.join(home, "Movies"): "film", PathTools.join(home, "Music"): "music.note",
            PathTools.join(home, "Library"): "building.columns", "/Applications": "square.grid.2x2",
            PathTools.join(home, "Applications"): "square.grid.2x2",
        ]
    }()

    static func symbol(for path: String) -> String { symbols[path] ?? "folder" }

    /// iCloud Drive, Dropbox, Google Drive… Bloquant.
    nonisolated static func clouds() -> [Place] {
        let icloud = PathTools.join(PathTools.home, "Library/Mobile Documents/com~apple~CloudDocs")
        let others = ((try? DirectoryReader.read(PathTools.join(PathTools.home, "Library/CloudStorage"))) ?? []).filter { $0.isFolder && !$0.isHidden }
        return ((PathTools.exists(icloud) ? [icloud] : []) + others.map(\.path)).compactMap(PathTools.cloudRoot).map {
            Place(path: $0.path, name: $0.name, symbol: cloudSymbol(for: $0.path), kind: .cloud)
        }
    }

    nonisolated static func cloudSymbol(for root: String) -> String { root.hasSuffix("/com~apple~CloudDocs") ? "icloud" : "cloud" }

    /// Disques, espaces en ligne et corbeille. Interroge le système : à appeler hors du fil principal.
    nonisolated static func locations() -> [Place] {
        var places = clouds()
        let keys: [URLResourceKey] = [
            .volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey,
        ]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        for volume in volumes {
            guard let values = try? volume.resourceValues(forKeys: Set(keys)) else { continue }
            let isRoot = values.volumeIsRootFileSystem ?? false
            let isLocal = values.volumeIsLocal ?? true
            let isInternal = values.volumeIsInternal ?? false
            let path = volume.path(percentEncoded: false)
            // L'espace « important » compte ce que macOS peut libérer ; certains disques ne le donnent pas.
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            places.append(Place(
                path: path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path,
                name: values.volumeLocalizedName ?? volume.lastPathComponent,
                symbol: isRoot || isInternal ? "internaldrive" : (isLocal ? "externaldrive" : "network"),
                kind: .disk(isEjectable: !isRoot && (!isInternal || (values.volumeIsEjectable ?? false))),
                free: important > 0 ? important : values.volumeAvailableCapacity.map(Int64.init),
                capacity: values.volumeTotalCapacity.map(Int64.init)
            ))
        }
        places.append(Place(path: PathTools.join(PathTools.home, ".Trash"), name: "Corbeille", symbol: "trash", kind: .trash))
        return places
    }
}
