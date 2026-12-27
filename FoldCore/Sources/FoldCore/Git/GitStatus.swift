import Foundation

public enum GitState: UInt8, Sendable, Comparable {
    case untracked, renamed, added, modified, deleted, conflicted

    public static func < (a: GitState, b: GitState) -> Bool { a.rawValue < b.rawValue }

    public var letter: String {
        switch self {
        case .untracked: "N"
        case .renamed: "R"
        case .added: "A"
        case .modified: "M"
        case .deleted: "S"
        case .conflicted: "!"
        }
    }

    public var title: String {
        switch self {
        case .untracked: "Nouveau, pas encore suivi par Git"
        case .renamed: "Renommé"
        case .added: "Ajouté"
        case .modified: "Modifié"
        case .deleted: "Contient des suppressions"
        case .conflicted: "En conflit"
        }
    }
}

public struct GitStatus: Sendable, Equatable {
    public let root: String
    public let branch: String
    public let ahead: Int
    public let behind: Int
    /// Nombre de fichiers touchés dans tout le dépôt.
    public let changeCount: Int
    /// Chemin absolu → état. Un dossier porte l'état le plus notable de ce qu'il contient.
    public let states: [String: GitState]

    /// Le dépôt qui contient ce dossier, s'il y en a un.
    public static func root(containing directory: String) -> String? {
        var current = directory
        while true {
            if PathTools.exists(PathTools.join(current, ".git")) { return current }
            // Au-delà du dossier personnel, ce ne serait plus un projet.
            if current == "/" || current == PathTools.home { return nil }
            current = PathTools.parent(of: current)
        }
    }

    /// Bloquant : à appeler hors du fil principal.
    public static func load(root: String) -> GitStatus? {
        guard let git = executable else { return nil }
        guard let filters = localFilterOverrides(git, root) else { return nil }
        guard let output = run(git, ["-C", root] + safety + filters + [
            "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal", "--ignore-submodules=all", "--no-renames",
        ]) else { return nil }
        return parse(output, root: root)
    }

    // MARK: - Exécution sans risque

    /// Le vrai `git`, jamais le relais `/usr/bin/git` s'il devait proposer d'installer les outils.
    private static let executable: String? = [
        "/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ].first { access($0, X_OK) == 0 }

    /// Parcourir un dossier téléchargé ne doit jamais exécuter ce que son `.git/config` demande.
    /// On neutralise donc tout ce que `git status` pourrait lancer : moniteur de fichiers, crochets,
    /// téléchargements à la demande. Rien n'est écrit dans le dépôt (`--no-optional-locks`).
    private static let safety = [
        "--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
        "-c", "core.sshCommand=/usr/bin/false", "-c", "protocol.allow=never", "-c", "core.quotePath=false",
    ]

    /// Un dépôt peut aussi définir des filtres (`filter.x.clean`), des commandes que `status` exécute.
    /// On vide ceux du dépôt et on garde ceux de l'utilisateur, comme Git LFS.
    private static func localFilterOverrides(_ git: String, _ root: String) -> [String]? {
        guard let output = run(git, ["-C", root] + safety + ["config", "--null", "--show-scope", "--name-only", "--get-regexp", "^filter\\."],
                               acceptedCodes: [0, 1]) else { return nil }
        let fields = output.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var overrides: [String] = []
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            let scope = fields[index], key = fields[index + 1]
            guard scope == "local" || scope == "worktree" else { continue }
            overrides += ["-c", key.hasSuffix(".required") ? "\(key)=false" : "\(key)="]
        }
        return overrides
    }

    private static func run(_ git: String, _ arguments: [String], acceptedCodes: Set<Int32> = [0]) -> Data? {
        let process = Process()
        process.executableURL = URL(filePath: git)
        process.arguments = arguments
        process.environment = [
            "HOME": PathTools.home, "PATH": "/usr/bin:/bin", "LC_ALL": "C",
            "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ASKPASS": "/usr/bin/false",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Un dépôt gigantesque ou un disque réseau lent ne doit pas retenir un processus indéfiniment.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return process.terminationReason == .exit && acceptedCodes.contains(process.terminationStatus) ? data : nil
    }

    // MARK: - Lecture

    static func parse(_ output: Data, root: String) -> GitStatus {
        var branch = "", ahead = 0, behind = 0, count = 0
        var states: [String: GitState] = [:]
        var skipNext = false

        for field in output.split(separator: 0) {
            if skipNext {
                skipNext = false
                continue
            }
            let line = String(decoding: field, as: UTF8.self)
            let state: GitState
            let path: String
            switch line.first {
            case "#":
                let words = line.split(separator: " ")
                if line.hasPrefix("# branch.head "), words.count > 2 { branch = words[2...].joined(separator: " ") }
                if line.hasPrefix("# branch.ab "), words.count == 4 {
                    ahead = Int(words[2].dropFirst()) ?? 0
                    behind = Int(words[3].dropFirst()) ?? 0
                }
                continue
            case "?":
                state = .untracked
                path = String(line.dropFirst(2))
            case "1", "2", "u":
                // Le chemin suit un nombre fixe de champs et peut contenir des espaces.
                let leading = line.first == "1" ? 8 : (line.first == "2" ? 9 : 10)
                let parts = line.split(separator: " ", maxSplits: leading, omittingEmptySubsequences: false)
                guard parts.count == leading + 1 else { continue }
                path = String(parts[leading])
                state = line.first == "u" ? .conflicted : Self.state(code: parts[1])
                skipNext = line.first == "2"
            default:
                continue
            }
            count += 1
            let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
            var current = PathTools.join(root, clean)
            states[current] = max(states[current] ?? state, state)
            while current != root {
                current = PathTools.parent(of: current)
                if current == root { break }
                // Un dossier qui contient des nouveautés est « modifié », pas « nouveau ».
                let inherited: GitState = state == .conflicted ? .conflicted : .modified
                states[current] = max(states[current] ?? inherited, inherited)
            }
        }
        return GitStatus(root: root, branch: branch == "(detached)" ? "détachée" : branch,
                         ahead: ahead, behind: behind, changeCount: count, states: states)
    }

    private static func state(code: Substring) -> GitState {
        if code.contains("U") { return .conflicted }
        if code.contains("D") { return .deleted }
        if code.contains("M") || code.contains("T") { return .modified }
        if code.contains("A") { return .added }
        return .renamed
    }
}
