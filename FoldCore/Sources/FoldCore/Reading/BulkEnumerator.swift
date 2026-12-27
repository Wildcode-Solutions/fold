import Foundation

/// Lecture brute d'un dossier par `getattrlistbulk`.
///
/// Un seul appel système rend des centaines d'entrées avec leurs métadonnées, là où
/// `FileManager` interroge chaque fichier : environ 30 fois plus rapide sur 20 000 fichiers.
/// Le tampon rendu par le noyau a une disposition variable, décrite pour chaque entrée
/// par `returned` ; d'où la lecture attribut par attribut, dans l'ordre des bits.
struct RawEntry {
    var namePointer: UnsafePointer<CChar>
    var error: UInt32 = 0
    var device: Int32 = 0
    var type: UInt32 = 0
    var created: TimeInterval = 0
    var modified: TimeInterval = 0
    var added: TimeInterval = 0
    var finderFlags: UInt16 = 0
    var mode: UInt32 = 0
    var flags: UInt32 = 0
    var inode: UInt64 = 0
    var childCount: UInt32?
    var isMountPoint = false
    var linkCount: UInt32 = 1
    var size: Int64 = 0
    var diskSize: Int64 = 0

    var name: String { String(cString: namePointer) }
    var isDirectory: Bool { type == UInt32(VDIR.rawValue) }
    var isSymlink: Bool { type == UInt32(VLNK.rawValue) }
    var isRegular: Bool { type == UInt32(VREG.rawValue) }
    /// Dossier ou fichier dont le contenu n'est pas sur ce Mac (iCloud, Dropbox…).
    var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
}

struct BulkEnumerator {
    enum Detail { case full, sizes }

    /// `body` rend `false` pour arrêter la lecture.
    static func forEach(
        in path: String, detail: Detail, buffer: UnsafeMutableRawBufferPointer,
        _ body: (RawEntry) -> Bool
    ) throws(ReadError) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw ReadError(errno: errno) }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_TOTALSIZE)
            | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        if detail == .full {
            request.commonattr |= attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
                | attrgroup_t(ATTR_CMN_FNDRINFO) | attrgroup_t(ATTR_CMN_ACCESSMASK) | attrgroup_t(ATTR_CMN_ADDEDTIME)
            request.dirattr |= attrgroup_t(ATTR_DIR_ENTRYCOUNT)
        }

        while true {
            let count = getattrlistbulk(fd, &request, buffer.baseAddress!, buffer.count, 0)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw ReadError(errno: errno)
            }
            var cursor = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<count {
                let length = Int(cursor.loadUnaligned(as: UInt32.self))
                if let entry = parse(cursor + 4), entry.error == 0 {
                    if !body(entry) { return }
                }
                cursor += length
            }
        }
    }

    private static func parse(_ start: UnsafeRawPointer) -> RawEntry? {
        var p = start
        func take<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { p += MemoryLayout<T>.size }
            return p.loadUnaligned(as: type)
        }
        func takeTime() -> TimeInterval {
            let time = take(timespec.self)
            return TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9
        }

        let returned = take(attribute_set_t.self)
        let common = returned.commonattr
        func has(_ attribute: some BinaryInteger) -> Bool { common & attrgroup_t(truncatingIfNeeded: attribute) != 0 }

        var error: UInt32 = 0
        if has(ATTR_CMN_ERROR) { error = take(UInt32.self) }
        guard has(ATTR_CMN_NAME) else { return nil }
        let nameStart = p
        let reference = take(attrreference_t.self)
        var entry = RawEntry(
            namePointer: (nameStart + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        )
        entry.error = error
        if has(ATTR_CMN_DEVID) { entry.device = take(Int32.self) }
        if has(ATTR_CMN_OBJTYPE) { entry.type = take(UInt32.self) }
        if has(ATTR_CMN_CRTIME) { entry.created = takeTime() }
        if has(ATTR_CMN_MODTIME) { entry.modified = takeTime() }
        if has(ATTR_CMN_FNDRINFO) {
            // Les drapeaux du Finder sont à l'octet 8, en gros-boutiste.
            entry.finderFlags = UInt16(bigEndian: (p + 8).loadUnaligned(as: UInt16.self))
            p += 32
        }
        if has(ATTR_CMN_ACCESSMASK) { entry.mode = take(UInt32.self) }
        if has(ATTR_CMN_FLAGS) { entry.flags = take(UInt32.self) }
        if has(ATTR_CMN_FILEID) { entry.inode = take(UInt64.self) }
        if has(ATTR_CMN_ADDEDTIME) { entry.added = takeTime() }

        let directory = returned.dirattr
        if directory & attrgroup_t(ATTR_DIR_ENTRYCOUNT) != 0 { entry.childCount = take(UInt32.self) }
        if directory & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            entry.isMountPoint = take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
        }

        let file = returned.fileattr
        if file & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { entry.linkCount = take(UInt32.self) }
        if file & attrgroup_t(ATTR_FILE_TOTALSIZE) != 0 { entry.size = take(Int64.self) }
        if file & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { entry.diskSize = take(Int64.self) }
        return entry
    }
}

public enum ReadError: Error, Sendable, Equatable {
    case notFound
    case notADirectory
    /// macOS (ou les droits du dossier) refuse l'accès.
    case permissionDenied
    case system(Int32)

    init(errno code: Int32) {
        switch code {
        case ENOENT: self = .notFound
        case ENOTDIR: self = .notADirectory
        case EACCES, EPERM: self = .permissionDenied
        default: self = .system(code)
        }
    }

    public var message: String {
        switch self {
        case .notFound: "Ce dossier n’existe plus."
        case .notADirectory: "Ce n’est pas un dossier."
        case .permissionDenied: "Fold n’a pas l’autorisation de lire ce dossier."
        case .system(let code): String(cString: strerror(code))
        }
    }
}
