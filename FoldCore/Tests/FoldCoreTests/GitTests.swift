import Foundation
import Testing
@testable import FoldCore

@Suite("Git")
struct GitTests {
    let box = Sandbox()

    private func git(_ arguments: String...) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", box.root, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try! process.run()
        process.waitUntilExit()
    }

    @Test func lisLesEtats() throws {
        git("init", "-b", "principal")
        box.file("src/avec espace.txt", "1")
        box.file("intact.txt")
        box.file(".gitignore", ".corbeille\n")
        git("add", ".")
        git("commit", "-m", "x")
        box.file("src/avec espace.txt", "2")
        box.file("nouveau/x.txt")
        box.file("ajoute.txt")
        git("add", "ajoute.txt")

        let root = try #require(GitStatus.root(containing: box.path("src")))
        #expect(root == box.root)
        let status = try #require(GitStatus.load(root: root))
        #expect(status.branch == "principal")
        #expect(status.states[box.path("src/avec espace.txt")] == .modified)
        #expect(status.states[box.path("src")] == .modified)
        #expect(status.states[box.path("nouveau")] == .untracked)
        #expect(status.states[box.path("ajoute.txt")] == .added)
        #expect(status.states[box.path("intact.txt")] == nil)
        #expect(status.changeCount == 3)
    }

    /// Un dépôt téléchargé peut contenir une configuration piégée. La parcourir ne doit rien lancer.
    @Test func nExecuteJamaisLaConfigurationDuDepot() throws {
        git("init")
        box.file("a.txt", "1")
        box.file(".gitattributes", "*.txt filter=piege\n")
        git("add", ".")
        git("commit", "-m", "x")
        let trace = box.path("EXECUTE")
        git("config", "core.fsmonitor", "touch \(trace); false")
        git("config", "filter.piege.clean", "touch \(trace); cat")
        git("config", "filter.piege.required", "true")
        box.file("a.txt", "2")

        let status = try #require(GitStatus.load(root: box.root))
        #expect(status.states[box.path("a.txt")] == .modified)
        #expect(!PathTools.exists(trace))
    }
}
