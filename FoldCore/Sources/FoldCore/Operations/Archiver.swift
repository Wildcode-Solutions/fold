import Foundation

/// Compression et extraction avec les outils livrés avec macOS.
struct Archiver {
    let control: OperationControl
    let onEntry: (String) -> Void

    static let extractable: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "7z", "rar", "cpio", "iso", "jar", "cbz", "cbr", "xar",
    ]

    /// Un zip propre : ni `__MACOSX`, ni `.DS_Store`, noms accentués lisibles sous Windows.
    /// Les applications gardent toutes leurs métadonnées, sinon leur signature casserait.
    func compress(_ sources: [String], to archive: String) throws(FileOperationError) {
        let hasPackage = sources.contains { DirectoryReader.item(at: $0)?.kind == .package }
        if hasPackage, sources.count == 1 {
            try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", "-V", sources[0], archive])
            return
        }
        var arguments = [
            "--format", "zip", "--options", "zip:hdrcharset=UTF-8", "--no-mac-metadata", "--no-xattrs", "--no-acls",
            "--no-fflags", "--exclude", ".DS_Store", "-v", "-cf", archive,
        ]
        // Les noms passent par l'entrée standard, séparés par des octets nuls : un fichier
        // nommé « -rf » ou « @x » ne peut pas être pris pour une option.
        let parent = PathTools.parent(of: sources[0])
        if sources.allSatisfy({ PathTools.parent(of: $0) == parent }) {
            arguments += ["-C", parent, "--null", "-T", "-"]
            try run("/usr/bin/bsdtar", arguments, input: Data(sources.map(PathTools.name).joined(separator: "\0").utf8) + [0])
        } else {
            for source in sources {
                let name = PathTools.name(of: source)
                arguments += ["-C", PathTools.parent(of: source), name.hasPrefix("-") || name.hasPrefix("@") ? "./" + name : name]
            }
            try run("/usr/bin/bsdtar", arguments)
        }
    }

    func extract(_ archive: String, into folder: String) throws(FileOperationError) {
        // La fausse phrase secrète évite que l'outil attende une saisie qui ne viendra pas.
        try run("/usr/bin/bsdtar", ["--passphrase", "-", "-v", "-xf", archive, "-C", folder])
        try? OperationRunner.remove(PathTools.join(folder, "__MACOSX"))
        propagateQuarantine(from: archive, to: folder)
    }

    static func meaningfulEntries(of folder: String) throws(FileOperationError) -> [FileItem] {
        do {
            return try DirectoryReader.read(folder).filter { $0.name != ".DS_Store" && $0.name != "__MACOSX" }
        } catch {
            throw .toolFailed(error.message)
        }
    }

    /// Un fichier sorti d'une archive téléchargée reste un fichier téléchargé : sans cette marque,
    /// une application extraite échapperait aux vérifications de Gatekeeper.
    private func propagateQuarantine(from archive: String, to folder: String) {
        let name = "com.apple.quarantine"
        let length = getxattr(archive, name, nil, 0, 0, 0)
        guard length > 0 else { return }
        var value = [UInt8](repeating: 0, count: length)
        guard getxattr(archive, name, &value, length, 0, 0) == length else { return }
        guard let walker = FileManager.default.enumerator(atPath: folder) else { return }
        for case let relative as String in walker {
            setxattr(PathTools.join(folder, relative), name, value, length, 0, XATTR_NOFOLLOW)
        }
    }

    private func run(_ tool: String, _ arguments: [String], input: Data? = nil) throws(FileOperationError) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.environment = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        do { try process.run() } catch { throw .toolFailed(error.localizedDescription) }

        if let input {
            // Écrit à part : l'outil peut commencer à parler avant d'avoir tout lu.
            let writer = stdin.fileHandleForWriting
            DispatchQueue.global().async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }

        var pending = Data()
        var problems: [String] = []
        while true {
            let chunk = errors.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            if control.isCancelled { process.terminate() }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...newline)
                if line.hasPrefix("a ") || line.hasPrefix("x ") {
                    onEntry(PathTools.name(of: String(line.dropFirst(2))))
                } else if line.hasPrefix("copying file ") {
                    onEntry(PathTools.name(of: line.replacingOccurrences(of: " ...", with: "")))
                } else if tool.hasSuffix("bsdtar") {
                    problems.append(line)
                }
            }
        }
        process.waitUntilExit()
        if control.isCancelled { throw .cancelled }
        guard process.terminationStatus != 0 else { return }
        let text = problems.joined(separator: "\n")
        if text.localizedCaseInsensitiveContains("passphrase") { throw .passwordProtected }
        if text.localizedCaseInsensitiveContains("unrecognized archive format") {
            throw .toolFailed("ce format d’archive n’est pas reconnu")
        }
        throw .toolFailed(problems.first ?? "l’outil d’archivage a échoué (code \(process.terminationStatus))")
    }
}

public enum ArchiveSupport {
    public static func canExtract(_ item: FileItem) -> Bool {
        item.kind == .file && Archiver.extractable.contains(item.fileExtension)
    }
}
