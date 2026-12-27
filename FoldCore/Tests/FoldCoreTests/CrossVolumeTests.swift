import Foundation
import Testing
@testable import FoldCore

/// Un déplacement entre disques est une copie suivie d'une suppression : le cas le plus risqué.
/// Demande un second volume : `FOLD_TEST_VOLUME=/Volumes/FoldTest swift test`.
@Suite("Entre deux disques", .enabled(if: ProcessInfo.processInfo.environment["FOLD_TEST_VOLUME"] != nil))
struct CrossVolumeTests {
    let here = Sandbox()
    let there = Sandbox(on: ProcessInfo.processInfo.environment["FOLD_TEST_VOLUME"])

    @Test func deplaceVerifieEtSAnnule() {
        here.file("d/a.txt", String(repeating: "abc", count: 100_000))
        here.file("d/sous/b.txt", "B")
        symlink("a.txt", here.path("d/lien"))
        let before = here.snapshot()

        let receipt = here.run(.move([here.path("d")], into: there.root))
        #expect(receipt.failures.isEmpty)
        #expect(!PathTools.exists(here.path("d")))
        #expect(there.content("d/sous/b.txt") == "B")

        let undone = here.run(.revert(receipt.changes))
        #expect(undone.failures.isEmpty)
        #expect(here.snapshot() == before)
        #expect(!PathTools.exists(there.path("d")))
    }

    @Test func manqueDePlaceEstDetecteAvantDeCopier() {
        // Fichier creux : annonce 10 Go sans les occuper.
        let huge = here.file("enorme.bin")
        truncate(huge, 10_000_000_000)
        let receipt = here.run(.copy([huge], into: there.root))
        if case .insufficientSpace(let needed, _)? = receipt.failures.first?.error {
            #expect(needed == 10_000_000_000)
        } else {
            Issue.record("le manque de place n'a pas été détecté : \(receipt.failures)")
        }
        #expect(!PathTools.exists(there.path("enorme.bin")))
    }

    @Test func unElementIllisibleEmpecheDEffacerLOriginal() {
        here.file("d/ok.txt", "ok")
        here.file("d/secret.txt", "secret")
        chmod(here.path("d/secret.txt"), 0o000)
        defer { chmod(here.path("d/secret.txt"), 0o644) }
        let receipt = here.run(.move([here.path("d")], into: there.root))
        #expect(receipt.failures.count == 1)
        #expect(PathTools.exists(here.path("d/ok.txt")) && PathTools.exists(here.path("d/secret.txt")))
        #expect(!PathTools.exists(there.path("d")))
    }

    @Test func remplacerEntreDeuxDisques() {
        let source = here.file("n.txt", "nouveau")
        there.file("n.txt", "ancien")
        let runner = OperationRunner(.move([source], into: there.root), environment: there.environment) { _ in
            ConflictResolution(.replace)
        }
        let receipt = runner.run()
        #expect(receipt.failures.isEmpty)
        #expect(there.content("n.txt") == "nouveau")
        there.run(.revert(receipt.changes))
        #expect(there.content("n.txt") == "ancien")
        #expect(here.content("n.txt") == "nouveau")
    }

    @Test func suitLAvancement() {
        let big = here.file("gros.bin", String(repeating: "0123456789", count: 3_000_000))
        var fractions: [Double] = []
        let receipt = OperationRunner(.copy([big], into: there.root), report: { progress in
            if let fraction = progress.fraction { fractions.append(fraction) }
        }).run()
        #expect(receipt.failures.isEmpty)
        #expect(fractions == fractions.sorted() && (fractions.last ?? 0) <= 1)
    }
}
