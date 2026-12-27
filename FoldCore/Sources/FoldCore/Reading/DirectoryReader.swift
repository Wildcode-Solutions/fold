import Foundation

/// Lit le contenu direct d'un dossier.
public enum DirectoryReader {
    /// Taille du tampon : assez grand pour qu'un dossier courant tienne en un ou deux appels.
    static let bufferSize = 256 * 1024

    public static func read(_ directory: String) throws(ReadError) -> [FileItem] {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        let isTranslated = LocalizedName.translates(contentsOf: directory)
        var items: [FileItem] = []
        try BulkEnumerator.forEach(in: directory, detail: .full, buffer: buffer) { entry in
            items.append(makeItem(entry, in: directory, isTranslated: isTranslated))
            return true
        }
        return items
    }

    /// Ce qu'on montre en ouvrant un dossier. Les applications de macOS sont rangées à part, sur le volume
    /// du système : comme le Finder, on les réunit avec celles qui ont été installées.
    public static func contents(of directory: String) throws(ReadError) -> [FileItem] {
        let items = try read(directory)
        guard let twin = twin(of: directory), let others = try? read(twin) else { return items }
        let names = Set(items.map(\.name))
        return items + others.filter { !names.contains($0.name) }
    }

    private static let twins = [
        "/Applications": "/System/Applications",
        "/Applications/Utilities": "/System/Applications/Utilities",
    ]

    static func twin(of directory: String) -> String? { twins[directory] }

    /// Dossier dans lequel montrer un élément : celui où les deux moitiés sont réunies.
    public static func folder(showing path: String) -> String {
        let parent = PathTools.parent(of: path)
        return twins.first { $0.value == parent }?.key ?? parent
    }

    /// Lit un seul élément, pour un chemin tapé ou un fichier ouvert depuis l'extérieur.
    public static func item(at path: String) -> FileItem? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var finderInfo = [UInt8](repeating: 0, count: 32)
        let hasFinderInfo = getxattr(path, XATTR_FINDERINFO_NAME, &finderInfo, 32, 0, XATTR_NOFOLLOW) == 32
        let fileType = info.st_mode & S_IFMT
        return makeItem(
            path: path, name: PathTools.name(of: path),
            isDirectory: fileType == S_IFDIR, isSymlink: fileType == S_IFLNK, isRegular: fileType == S_IFREG,
            finderFlags: hasFinderInfo ? UInt16(finderInfo[8]) << 8 | UInt16(finderInfo[9]) : 0,
            flags: info.st_flags, childCount: nil,
            size: fileType == S_IFREG ? Int64(info.st_size) : 0,
            diskSize: fileType == S_IFREG ? Int64(info.st_blocks) * 512 : 0,
            created: info.st_birthtimespec.seconds, modified: info.st_mtimespec.seconds, added: 0,
            inode: info.st_ino, mode: UInt32(info.st_mode),
            isTranslated: LocalizedName.translates(contentsOf: PathTools.parent(of: path))
        )
    }

    private static func makeItem(_ entry: RawEntry, in directory: String, isTranslated: Bool) -> FileItem {
        let name = entry.name
        return makeItem(
            path: PathTools.join(directory, name), name: name,
            isDirectory: entry.isDirectory, isSymlink: entry.isSymlink, isRegular: entry.isRegular,
            finderFlags: entry.finderFlags, flags: entry.flags, childCount: entry.childCount.map(Int.init),
            size: entry.size, diskSize: entry.diskSize,
            created: entry.created, modified: entry.modified, added: entry.added,
            inode: entry.inode, mode: entry.mode, isTranslated: isTranslated
        )
    }

    private static func makeItem(
        path: String, name: String, isDirectory: Bool, isSymlink: Bool, isRegular: Bool,
        finderFlags: UInt16, flags: UInt32, childCount: Int?, size: Int64, diskSize: Int64,
        created: TimeInterval, modified: TimeInterval, added: TimeInterval, inode: UInt64, mode: UInt32,
        isTranslated: Bool
    ) -> FileItem {
        var kind: FileItem.Kind = isDirectory ? .folder : (isRegular ? .file : .special)
        var localizedName: String?
        if isSymlink {
            // Un lien se comporte comme sa cible ; un lien cassé reste un fichier.
            var target = stat()
            kind = stat(path, &target) == 0 && (target.st_mode & S_IFMT) == S_IFDIR ? .folder : .file
        }
        if kind == .folder {
            let ext = PathTools.fileExtension(of: name).lowercased()
            let hasBundleBit = finderFlags & 0x2000 != 0
            if hasBundleBit || (!ext.isEmpty && TypeCatalog.directoryInfo(extension: ext).isPackage) { kind = .package }
            if kind == .package, ext == "app" {
                localizedName = LocalizedName.ofApplication(path)
            } else if kind == .folder, isTranslated {
                let shown = LocalizedName.of(path)
                if shown != name { localizedName = shown }
            }
        }
        return FileItem(
            path: path, name: name, kind: kind,
            isSymlink: isSymlink,
            isAlias: finderFlags & 0x8000 != 0 && isRegular,
            isHidden: name.utf8.first == UInt8(ascii: ".") || flags & UInt32(UF_HIDDEN) != 0 || finderFlags & 0x4000 != 0,
            isCloudOnly: flags & UInt32(SF_DATALESS) != 0,
            isLocked: flags & UInt32(UF_IMMUTABLE) != 0,
            hasCustomIcon: finderFlags & 0x0400 != 0,
            label: UInt8((finderFlags & 0x000E) >> 1),
            size: size, diskSize: diskSize,
            childCount: childCount ?? -1,
            created: created, modified: modified, added: added > 0 ? added : created,
            inode: inode, permissions: UInt16(truncatingIfNeeded: mode & 0o7777), localizedName: localizedName
        )
    }
}

extension timespec {
    var seconds: TimeInterval { TimeInterval(tv_sec) + TimeInterval(tv_nsec) / 1e9 }
}
