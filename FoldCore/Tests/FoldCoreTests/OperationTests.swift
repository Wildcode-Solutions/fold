import Foundation
import Testing
@testable import FoldCore

@Suite("Opérations sur les fichiers")
struct OperationTests {
    let box = Sandbox()

    // MARK: Copier

    @Test func copieUnFichierAvecSesMetadonnees() {
        let source = box.file("a/note.txt", "bonjour")
        box.folder("b")
        setxattr(source, "fr.fold.test", "v", 1, 0, 0)
        var times = [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)]
        utimes(source, &times)

        let receipt = box.run(.copy([source], into: box.path("b")))

        #expect(receipt.failures.isEmpty)
        #expect(receipt.results == [box.path("b/note.txt")])
        #expect(box.content("b/note.txt") == "bonjour")
        #expect(box.content("a/note.txt") == "bonjour")
        #expect(DirectoryReader.item(at: box.path("b/note.txt"))?.modified == 1_000_000_000)
        #expect(getxattr(box.path("b/note.txt"), "fr.fold.test", nil, 0, 0, 0) == 1)
    }

    @Test func copieUnDossierEntier() {
        box.file("src/un.txt", "1")
        box.file("src/sous/deux.txt", "2")
        box.file("src/.cache", "3")
        symlink("un.txt", box.path("src/lien"))
        box.folder("src/vide")
        box.folder("dest")

        box.run(.copy([box.path("src")], into: box.path("dest")))

        #expect(box.content("dest/src/sous/deux.txt") == "2")
        #expect(box.content("dest/src/.cache") == "3")
        #expect(PathTools.isDirectory(box.path("dest/src/vide")))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: box.path("dest/src/lien"))) == "un.txt")
    }

    @Test func copierDansLeMemeDossierDuplique() {
        let source = box.file("photo.jpg")
        #expect(box.run(.copy([source], into: box.root)).results == [box.path("photo copie.jpg")])
        #expect(box.run(.copy([source], into: box.root)).results == [box.path("photo copie 2.jpg")])
    }

    @Test func neLaisseAucunTraceTemporaire() {
        box.file("src/a.txt")
        box.folder("dest")
        box.run(.copy([box.path("src")], into: box.path("dest")))
        #expect(!box.snapshot().contains { $0.contains(".fold-") })
    }

    // MARK: Conflits

    @Test func garderLesDeux() {
        let source = box.file("a/n.txt", "nouveau")
        box.file("b/n.txt", "ancien")
        let receipt = box.run(.copy([source], into: box.path("b"))) { _ in ConflictResolution(.keepBoth) }
        #expect(receipt.results == [box.path("b/n 2.txt")])
        #expect(box.content("b/n.txt") == "ancien")
        #expect(box.content("b/n 2.txt") == "nouveau")
    }

    @Test(arguments: [true, false]) func remplacerMetLAncienALaCorbeilleEtSAnnule(moving: Bool) {
        let source = box.file("a/n.txt", "nouveau")
        box.file("b/n.txt", "ancien")
        let before = box.snapshot()

        let operation: FileOperation = moving ? .move([source], into: box.path("b")) : .copy([source], into: box.path("b"))
        let receipt = box.run(operation) { _ in ConflictResolution(.replace) }
        #expect(box.content("b/n.txt") == "nouveau")
        #expect(PathTools.exists(source) == !moving)
        #expect(receipt.changes.contains { if case .trashed = $0 { true } else { false } })

        let undone = box.run(.revert(receipt.changes))
        #expect(undone.failures.isEmpty)
        #expect(box.snapshot() == before)

        // Et rétablir ramène à l'état d'après.
        box.run(.revert(undone.changes))
        #expect(box.content("b/n.txt") == "nouveau")
        #expect(PathTools.exists(source) == !moving)
    }

    /// Clé USB ou disque réseau sans corbeille.
    @Test(arguments: [true, false]) func remplacerSansCorbeille(sourceDisparait: Bool) {
        let source = box.file("a/n.txt", "nouveau")
        box.file("b/n.txt", "ancien")
        let environment = OperationRunner.Environment { _ in
            if sourceDisparait { unlink(source) }
            throw FileOperationError.trashUnavailable
        }
        let receipt = OperationRunner(
            .move([source], into: box.path("b")), control: OperationControl(), environment: environment, resolve: { _ in ConflictResolution(.replace) }
        ).run()
        // Si la suite échoue, l'ancien fichier reprend sa place.
        #expect(box.snapshot().filter { $0.hasPrefix("b/") } == ["b/", "b/n.txt = " + (sourceDisparait ? "ancien" : "nouveau")])
        #expect(receipt.failures.count == (sourceDisparait ? 1 : 0))
    }

    @Test func ignorerNeToucheARien() {
        let source = box.file("a/n.txt", "nouveau")
        box.file("b/n.txt", "ancien")
        let before = box.snapshot()
        let receipt = box.run(.move([source], into: box.path("b"))) { _ in ConflictResolution(.skip) }
        #expect(receipt.skipped == [source])
        #expect(box.snapshot() == before)
    }

    @Test func appliquerATousNeDemandeQuUneFois() {
        for name in ["1", "2", "3"] {
            box.file("a/\(name).txt", "nouveau")
            box.file("b/\(name).txt", "ancien")
        }
        var questions: [Int] = []
        let sources = ["1", "2", "3"].map { box.path("a/\($0).txt") }
        box.run(.copy(sources, into: box.path("b"))) { conflict in
            questions.append(conflict.remaining)
            return ConflictResolution(.replace, applyToAll: true)
        }
        #expect(questions == [2])
        #expect(box.content("b/3.txt") == "nouveau")
    }

    @Test func fusionnerGardeLesDeuxCotesEtSAnnule() {
        box.file("a/Projet/commun.txt", "A")
        box.file("a/Projet/seulA.txt", "A")
        box.file("a/Projet/sous/x.txt", "A")
        box.file("b/Projet/commun.txt", "B")
        box.file("b/Projet/seulB.txt", "B")
        box.file("b/Projet/sous/y.txt", "B")
        let before = box.snapshot()

        let receipt = box.run(.move([box.path("a/Projet")], into: box.path("b"))) { conflict in
            ConflictResolution(conflict.canMerge ? .merge : .keepBoth)
        }
        #expect(box.content("b/Projet/seulA.txt") == "A")
        #expect(box.content("b/Projet/seulB.txt") == "B")
        #expect(box.content("b/Projet/sous/x.txt") == "A")
        #expect(box.content("b/Projet/sous/y.txt") == "B")
        #expect(box.content("b/Projet/commun.txt") == "B")
        #expect(box.content("b/Projet/commun 2.txt") == "A")
        #expect(!PathTools.exists(box.path("a/Projet")))

        let undone = box.run(.revert(receipt.changes))
        #expect(undone.failures.isEmpty)
        #expect(box.snapshot() == before)
    }

    @Test func unLienCasseCompteCommeUnConflit() {
        let source = box.file("a/n.txt", "nouveau")
        box.folder("b")
        symlink("/nulle/part", box.path("b/n.txt"))
        var asked = false
        box.run(.copy([source], into: box.path("b"))) { _ in
            asked = true
            return ConflictResolution(.skip)
        }
        #expect(asked)
    }

    // MARK: Garde-fous

    @Test func refuseDeMettreUnDossierDansLuiMeme() {
        box.file("d/sous/x.txt")
        let before = box.snapshot()
        for operation in [FileOperation.move([box.path("d")], into: box.path("d/sous")), .copy([box.path("d")], into: box.path("d")),
                          .move([box.path("d")], into: box.path("d"))] {
            #expect(box.run(operation).failures.first?.error == .intoItself)
        }
        #expect(box.snapshot() == before)
    }

    /// Déplacer `d/d` à côté de `d` et répondre « Remplacer » détruirait la source avec sa cible.
    @Test func refuseDeRemplacerLeDossierQuiContientLaSource() {
        box.file("d/d/precieux.txt", "unique")
        let before = box.snapshot()
        var canReplace = true, canMerge = true
        let receipt = box.run(.move([box.path("d/d")], into: box.root)) { conflict in
            canReplace = conflict.canReplace
            canMerge = conflict.canMerge
            return ConflictResolution(.replace)
        }
        #expect(!canReplace && !canMerge)
        #expect(receipt.failures.first?.error == .intoItself)
        #expect(box.snapshot() == before)
    }

    @Test func deplacerSurPlaceNeFaitRien() {
        let source = box.file("a.txt")
        let receipt = box.run(.move([source], into: box.root))
        #expect(receipt.changes.isEmpty && receipt.failures.isEmpty)
        #expect(receipt.results == [source])
    }

    @Test func unElementDejaDansUnDossierSelectionneNEstPasTraiteDeuxFois() {
        box.file("d/x.txt")
        box.folder("dest")
        let receipt = box.run(.move([box.path("d"), box.path("d/x.txt")], into: box.path("dest")))
        #expect(receipt.failures.isEmpty)
        #expect(receipt.results == [box.path("dest/d")])
    }

    @Test func annulerEnCoursNeLaisseRienALaDestination() {
        box.file("src/a.txt")
        box.file("src/b.txt")
        box.folder("dest")
        let control = OperationControl()
        control.cancel()
        let receipt = box.run(.copy([box.path("src")], into: box.path("dest")), control: control)
        #expect(receipt.wasCancelled)
        #expect(box.snapshot().filter { $0.hasPrefix("dest/") } == ["dest/"])
    }

    @Test func unEchecNEmpechePasLesAutres() {
        let good = box.file("a/bon.txt")
        box.folder("b")
        let receipt = box.run(.copy([box.path("a/fantome.txt"), good], into: box.path("b")))
        #expect(receipt.failures == [OperationFailure(path: box.path("a/fantome.txt"), error: .notFound)])
        #expect(box.content("b/bon.txt") == "x")
    }

    @Test func unDossierIllisibleNeProduitPasUneCopiePartielle() {
        box.file("src/ok.txt")
        box.file("src/secret/x.txt")
        chmod(box.path("src/secret"), 0o000)
        defer { chmod(box.path("src/secret"), 0o755) }
        box.folder("dest")
        let receipt = box.run(.copy([box.path("src")], into: box.path("dest")))
        #expect(receipt.failures.count == 1)
        #expect(!PathTools.exists(box.path("dest/src")))
    }

    // MARK: Renommer

    @Test func renommeEtAnnule() {
        let a = box.file("a.txt", "A")
        let receipt = box.run(.rename([RenamePair(from: a, to: box.path("b.txt"))]))
        #expect(box.content("b.txt") == "A")
        box.run(.revert(receipt.changes))
        #expect(box.content("a.txt") == "A")
    }

    @Test func changeSeulementLaCasse() {
        let a = box.file("photo.JPG", "A")
        let receipt = box.run(.rename([RenamePair(from: a, to: box.path("Photo.jpg"))]))
        #expect(receipt.failures.isEmpty)
        #expect((try? DirectoryReader.read(box.root))?.map(\.name).contains("Photo.jpg") == true)
    }

    @Test func echangeEtDecaleDesNoms() {
        box.file("1.txt", "un")
        box.file("2.txt", "deux")
        box.file("3.txt", "trois")
        let pairs = [("1", "2"), ("2", "3"), ("3", "1")].map {
            RenamePair(from: box.path($0.0 + ".txt"), to: box.path($0.1 + ".txt"))
        }
        let before = box.snapshot()
        let receipt = box.run(.rename(pairs))
        #expect(receipt.failures.isEmpty)
        #expect(box.content("2.txt") == "un")
        #expect(box.content("3.txt") == "deux")
        #expect(box.content("1.txt") == "trois")
        box.run(.revert(receipt.changes))
        #expect(box.snapshot() == before)
    }

    @Test func unLotEnConflitNeChangeRien() {
        box.file("a.txt", "A")
        box.file("b.txt", "B")
        box.file("pris.txt", "P")
        let before = box.snapshot()
        let receipt = box.run(.rename([
            RenamePair(from: box.path("a.txt"), to: box.path("libre.txt")),
            RenamePair(from: box.path("b.txt"), to: box.path("pris.txt")),
        ]))
        #expect(receipt.failures.first?.error == .alreadyExists)
        #expect(box.snapshot() == before)
        let twice = box.run(.rename([
            RenamePair(from: box.path("a.txt"), to: box.path("meme.txt")),
            RenamePair(from: box.path("b.txt"), to: box.path("MEME.txt")),
        ]))
        #expect(twice.failures.first?.error == .alreadyExists)
        #expect(box.snapshot() == before)
    }

    // MARK: Créer, dupliquer, corbeille

    @Test func nouveauDossierAvecLaSelection() {
        let a = box.file("a.txt"), b = box.file("b.txt")
        let before = box.snapshot()
        let receipt = box.run(.createFolder(name: "dossier sans titre", in: box.root, moving: [a, b]))
        #expect(receipt.results == [box.path("dossier sans titre")])
        #expect(box.content("dossier sans titre/a.txt") == "x")
        box.run(.revert(receipt.changes))
        #expect(box.snapshot() == before)
    }

    @Test func lesNomsDejaPrisSontNumerotes() {
        for expected in ["note.txt", "note 2.txt", "note 3.txt"] {
            #expect(box.run(.createFile(name: "note.txt", in: box.root, contents: Data())).results == [box.path(expected)])
        }
        #expect(box.run(.createFile(name: "  ", in: box.root, contents: Data())).failures.count == 1)
    }

    @Test func corbeillePuisAnnulerPuisRetablir() {
        let a = box.file("a.txt", "A")
        let receipt = box.run(.trash([a]))
        #expect(!PathTools.exists(a))
        let undone = box.run(.revert(receipt.changes))
        #expect(box.content("a.txt") == "A")
        box.run(.revert(undone.changes))
        #expect(!PathTools.exists(a))
    }

    @Test func annulerNEcrasePasUnNouvelElement() {
        let a = box.file("a.txt", "ancien")
        let receipt = box.run(.trash([a]))
        box.file("a.txt", "recréé entre-temps")
        let undone = box.run(.revert(receipt.changes))
        #expect(undone.failures.first?.error == .alreadyExists)
        #expect(box.content("a.txt") == "recréé entre-temps")
    }

    @Test func nomsDeCopie() {
        func duplicate(_ name: String, _ taken: Set<String> = [], isDirectory: Bool = false) -> String {
            UniqueName.duplicate(of: name, isDirectory: isDirectory) { taken.contains($0) }
        }
        #expect(duplicate("a.txt") == "a copie.txt")
        #expect(duplicate("a copie.txt", ["a copie.txt"]) == "a copie 2.txt")
        #expect(duplicate("a copie 2.txt", ["a copie.txt", "a copie 2.txt"]) == "a copie 3.txt")
        #expect(duplicate("archive.tar.gz") == "archive copie.tar.gz")
        #expect(duplicate("v1.2", isDirectory: true) == "v1.2 copie")
        #expect(duplicate(".env") == ".env copie")
        #expect(UniqueName.numbered("Facture 2024.pdf", isDirectory: false) { $0 == "Facture 2024.pdf" } == "Facture 2024 2.pdf")
        let long = String(repeating: "é", count: 120) + ".txt"
        #expect(duplicate(long).utf8.count <= 255 && duplicate(long).hasSuffix(".txt"))
    }

    // MARK: Archives

    @Test func compresseEtExtraitDesNomsPieges() {
        for name in ["@piege.txt", "-rf.txt", "Été/déjà vu.txt", "avec espace.txt"] { box.file("src/" + name, name) }
        box.file("src/.DS_Store")
        let sources = ["@piege.txt", "-rf.txt", "Été", "avec espace.txt"].map { box.path("src/" + $0) }
        box.folder("out")

        let zipped = box.run(.compress(sources, into: box.path("out")))
        #expect(zipped.failures.isEmpty)
        #expect(zipped.results == [box.path("out/Archive.zip")])

        setxattr(box.path("out/Archive.zip"), "com.apple.quarantine", "0081;test", 9, 0, 0)
        let extracted = box.run(.extract([box.path("out/Archive.zip")], into: box.path("out")))
        #expect(extracted.failures.isEmpty)
        #expect(extracted.results == [box.path("out/Archive")])
        #expect(box.content("out/Archive/@piege.txt") == "@piege.txt")
        #expect(box.content("out/Archive/-rf.txt") == "-rf.txt")
        #expect(box.content("out/Archive/Été/déjà vu.txt") == "Été/déjà vu.txt")
        #expect(!PathTools.exists(box.path("out/Archive/.DS_Store")))
        // La marque « téléchargé » doit suivre les fichiers extraits.
        #expect(getxattr(box.path("out/Archive/-rf.txt"), "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func uneArchiveAUnSeulElementSeDeballeTelQuel() {
        box.file("Projet/a.txt")
        let zipped = box.run(.compress([box.path("Projet")], into: box.root))
        #expect(zipped.results == [box.path("Projet.zip")])
        #expect(box.run(.extract([box.path("Projet.zip")], into: box.root)).results == [box.path("Projet 2")])
        #expect(box.content("Projet 2/a.txt") == "x")
    }

    @Test func uneFausseArchiveEchoueProprement() {
        let fake = box.file("faux.zip", "ceci n'est pas une archive")
        let before = box.snapshot()
        #expect(box.run(.extract([fake], into: box.root)).failures.count == 1)
        #expect(box.snapshot() == before)
    }
}
