import Foundation
import Testing
@testable import FoldCore

@Suite("Analyse complète du disque")
struct DiskScanTests {
    /// Un dossier avec un gros fichier, un dossier plus petit, un dossier vide, des fichiers minuscules
    /// et un lien symbolique (qui ne doit pas être suivi).
    private func populate(_ box: Sandbox) {
        box.file("petit.txt", "x")
        box.file("a/gros.bin", String(repeating: "g", count: 200_000))
        box.file("a/b/c.bin", String(repeating: "c", count: 300_000))
        box.folder("vide")
        for index in 0..<50 { box.file("a/petits/\(index).txt", String(repeating: "p", count: 1_000)) }
        symlink(box.path("a/b"), box.path("lien"))
    }

    @Test func additionneLesTaillesEtReunitLesPetitsFichiers() throws {
        let box = Sandbox()
        populate(box)
        let root = box.root
        let aPath = box.path("a")
        let scan = try #require(DiskScanner.scan(root))
        let a = try #require(scan.node(at: aPath))

        #expect(a.kind == .folder)
        #expect(a.bytes == 300_000 + 200_000 + 50_000)
        #expect(a.looseCount == 0)
        #expect(a.fileCount == 52)
        #expect(a.children.map(\.name) == ["b", "gros.bin", "petits"])

        let petits = try #require(scan.node(at: aPath + "/petits"))
        #expect(petits.looseCount == 50)
        #expect(petits.looseBytes == 50_000)
        #expect(petits.children.isEmpty)

        #expect(scan.tree.looseCount == 1 && scan.tree.looseBytes == 1)
        #expect(scan.tree.bytes == 1 + a.bytes)
    }

    @Test func gardeTousLesDossiersEtNeSuitPasLesLiens() throws {
        let box = Sandbox()
        populate(box)
        let root = box.root
        let bPath = box.path("a/b")
        let missingPath = box.path("a/absent")
        let scan = try #require(DiskScanner.scan(root))

        #expect(scan.tree.children.contains { $0.name == "vide" && $0.kind == .folder && $0.bytes == 0 })
        #expect(!scan.tree.children.contains { $0.name == "lien" })
        #expect(scan.node(at: bPath)?.fileCount == 1)
        #expect(scan.node(at: missingPath) == nil)
        #expect(scan.node(at: "/ailleurs") == nil)
    }

    @Test func dossierProtegeApparaitSansContenu() throws {
        let box = Sandbox()
        populate(box)
        let root = box.root
        let protected = box.path("a/b")
        let aPath = box.path("a")
        let skip: @Sendable (String) -> Bool = { $0 == protected }
        let scan = try #require(DiskScanner.scan(root, skips: skip))
        let b = try #require(scan.node(at: protected))

        #expect(b.kind == .skipped)
        #expect(b.bytes == 0 && b.children.isEmpty)
        #expect(scan.skippedCount == 1)
        #expect(scan.node(at: aPath)?.bytes == 250_000)
    }

    @Test func arretRendRien() {
        let box = Sandbox()
        populate(box)
        let root = box.root
        #expect(DiskScanner.scan(root, isCancelled: { true }) == nil)
    }

    @Test func fichierDeuxFoisLieNeCompteQuUneFois() throws {
        let box = Sandbox()
        box.file("original.bin", String(repeating: "h", count: 200_000))
        let original = box.path("original.bin")
        let other = box.path("autre-nom.bin")
        let root = box.root
        link(original, other)
        let scan = try #require(DiskScanner.scan(root))
        #expect(scan.tree.bytes == 200_000)
    }
}
