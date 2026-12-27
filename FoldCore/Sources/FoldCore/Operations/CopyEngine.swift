import Foundation

/// Copie un élément avec toutes ses métadonnées, en suivant l'avancement.
///
/// Sur un même volume APFS, chaque fichier est cloné : la copie est instantanée et
/// n'occupe pas de place tant que rien n'est modifié.
struct CopyEngine {
    let control: OperationControl
    let onProgress: (_ bytes: Int64, _ items: Int, _ name: String?) -> Void

    func copy(_ source: String, to destination: String) throws(FileOperationError) {
        let context = Context(control: control, onProgress: onProgress)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(Self.callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())

        let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW_SRC | COPYFILE_DATA_SPARSE
        let result = withExtendedLifetime(context) { copyfile(source, destination, state, copyfile_flags_t(flags)) }
        let code = errno
        if control.isCancelled { throw .cancelled }
        if let failure = context.failure { throw failure }
        if result != 0 { throw FileOperationError(errno: code) }
    }

    private static let callback: copyfile_callback_t = { what, stage, state, source, _, context in
        Unmanaged<Context>.fromOpaque(context!).takeUnretainedValue().handle(what, stage, state, source)
    }

    private final class Context {
        let control: OperationControl
        let onProgress: (Int64, Int, String?) -> Void
        var failure: FileOperationError?
        private var fileSize: Int64 = 0
        private var counted: Int64 = 0

        init(control: OperationControl, onProgress: @escaping (Int64, Int, String?) -> Void) {
            self.control = control
            self.onProgress = onProgress
        }

        func handle(_ what: Int32, _ stage: Int32, _ state: copyfile_state_t?, _ source: UnsafePointer<CChar>?) -> Int32 {
            // `errno` porte la cause de l'erreur : à lire avant tout autre appel.
            let code = errno
            if stage == COPYFILE_ERR {
                if failure == nil { failure = FileOperationError(errno: code) }
                return COPYFILE_QUIT
            }
            guard control.checkpoint() else { return COPYFILE_QUIT }

            switch (what, stage) {
            case (COPYFILE_RECURSE_FILE, COPYFILE_START):
                counted = 0
                var info = stat()
                guard let source, lstat(source, &info) == 0 else { return COPYFILE_CONTINUE }
                let type = info.st_mode & S_IFMT
                let name = PathTools.name(of: String(cString: source))
                if type != S_IFREG, type != S_IFLNK {
                    failure = .containsSpecialFile(name)
                    return COPYFILE_QUIT
                }
                fileSize = Int64(info.st_size)
                onProgress(0, 0, name)
            case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                onProgress(Int64(copied) - counted, 0, nil)
                counted = Int64(copied)
            case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
                // Un fichier cloné ne signale aucun octet : on le compte en entier ici.
                onProgress(max(0, fileSize - counted), 1, nil)
            default:
                break
            }
            return COPYFILE_CONTINUE
        }
    }
}
