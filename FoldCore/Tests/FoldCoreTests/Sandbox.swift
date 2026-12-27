import Foundation
@testable import FoldCore

/// Dossier jetable avec sa propre corbeille : les tests ne touchent jamais à celle de l'utilisateur.
final class Sandbox: Sendable {
    let root: String
    let bin: String

    init(on volume: String? = nil) {
        let base = volume ?? PathTools.canonical(NSTemporaryDirectory())
        root = PathTools.join(base, "fold-tests-" + UUID().uuidString)
        bin = PathTools.join(root, ".corbeille")
        mkdir(root, 0o755)
        mkdir(bin, 0o755)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    func path(_ relative: String) -> String { PathTools.join(root, relative) }

    @discardableResult
    func file(_ relative: String, _ content: String = "x") -> String {
        let full = path(relative)
        try! FileManager.default.createDirectory(atPath: PathTools.parent(of: full), withIntermediateDirectories: true)
        try! Data(content.utf8).write(to: URL(filePath: full))
        return full
    }

    @discardableResult
    func folder(_ relative: String) -> String {
        let full = path(relative)
        try! FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    func content(_ relative: String) -> String? {
        FileManager.default.contents(atPath: path(relative)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Tous les chemins relatifs, triés, sans la corbeille. Sert de photographie avant/après.
    func snapshot() -> [String] {
        let walker = FileManager.default.enumerator(atPath: root)!
        return walker.compactMap { $0 as? String }.filter { !$0.hasPrefix(".corbeille") }.sorted().map { relative in
            var info = stat()
            lstat(path(relative), &info)
            return (info.st_mode & S_IFMT) == S_IFDIR ? relative + "/" : relative + " = " + (content(relative) ?? "lien")
        }
    }

    var environment: OperationRunner.Environment {
        OperationRunner.Environment { [bin] path in
            let target = PathTools.join(bin, UUID().uuidString + "-" + PathTools.name(of: path))
            let code = OperationRunner.exclusiveRename(path, target)
            guard code == 0 else { throw FileOperationError(errno: code) }
            return target
        }
    }

    @discardableResult
    func run(
        _ operation: FileOperation, control: OperationControl = OperationControl(),
        resolve: @escaping (FileConflict) -> ConflictResolution = { conflict in
            fatalError("conflit inattendu : \(conflict)")
        }
    ) -> OperationReceipt {
        OperationRunner(operation, control: control, environment: environment, resolve: resolve).run()
    }
}
