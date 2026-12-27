import Foundation
import Testing
@testable import FoldCore

@Suite("Lecture, tri et recherche")
struct ReadingTests {
    let box = Sandbox()

    @Test func litNomsTaillesEtTypes() throws {
        box.file("Été 🌿.txt", "12345")
        box.file(".cache", "x")
        box.folder("Dossier/un")
        box.folder("Outil.app")
        symlink(box.path("Dossier"), box.path("lien-dossier"))
        symlink("/nulle/part", box.path("lien-casse"))

        let items = Dictionary(uniqueKeysWithValues: try DirectoryReader.read(box.root).map { ($0.name, $0) })
        #expect(items["Été 🌿.txt"]?.size == 5)
        #expect(items["Été 🌿.txt"]?.kind == .file)
        #expect(items[".cache"]?.isHidden == true)
        #expect(items["Dossier"]?.kind == .folder)
        #expect(items["Dossier"]?.childCount == 1)
        #expect(items["Outil.app"]?.kind == .package)
        #expect(items["lien-dossier"]?.kind == .folder && items["lien-dossier"]?.isSymlink == true)
        #expect(items["lien-casse"]?.kind == .file)
    }

    @Test func lectureGroupeeEtUnitaireSAccordent() throws {
        box.file("a.txt", "bonjour")
        box.folder("d")
        for item in try DirectoryReader.read(box.root) where item.name != ".corbeille" {
            let single = try #require(DirectoryReader.item(at: item.path))
            #expect(single.kind == item.kind && single.size == item.size && single.inode == item.inode)
            #expect(abs(single.modified - item.modified) < 0.001)
            #expect(single.permissions == item.permissions)
        }
    }

    @Test func signaleLesDossiersInaccessibles() {
        #expect(throws: ReadError.notFound) { try DirectoryReader.read(box.path("absent")) }
        #expect(throws: ReadError.notADirectory) { try DirectoryReader.read(box.file("f.txt")) }
        let closed = box.folder("ferme")
        chmod(closed, 0o000)
        defer { chmod(closed, 0o755) }
        #expect(throws: ReadError.permissionDenied) { try DirectoryReader.read(closed) }
    }

    @Test func memeOrdreQueLeFinder() {
        let names = [
            "fichier 10", "fichier 2", "Fichier 1", "été", "Eté", "zèbre", "a", "B", "c", "_privé", "-tiret", "1", "01", "10", "9",
            "image (2).png", "image (10).png", "image.png", "Rapport v1.2", "Rapport v1.10", "привет", "Москва", "a b", "a_b", "a-b", "ab",
            "README.md", "readme.txt", "[brouillon]", "(copie)", "#notes", "~temp", "$prix", "100%", "émile", "Emile 2",
        ]
        let expected = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let actual = names.map { NaturalKey($0) }.sorted { NaturalKey.precedes($0, $1) }.map(\.original)
        #expect(actual == expected)
    }

    @Test func trieParTailleAvecLesDossiers() throws {
        box.file("petit.txt", "1")
        box.file("grand.txt", "123456789")
        box.folder("d1")
        box.folder("d2")
        // Une application se range parmi les fichiers, mais sa taille vient de son contenu.
        box.folder("Jeu.app")
        let items = try DirectoryReader.read(box.root).filter { !$0.isHidden }
        let sizes = [box.path("d1"): Int64(3), box.path("d2"): Int64(500), box.path("Jeu.app"): Int64(90)]
        func names(foldersFirst: Bool) -> [String] {
            Sorter.sort(items, by: SortOrder(key: .size, ascending: false, foldersFirst: foldersFirst), folderSizes: sizes).map(\.name)
        }
        #expect(names(foldersFirst: false) == ["d2", "Jeu.app", "grand.txt", "d1", "petit.txt"])
        #expect(names(foldersFirst: true) == ["d2", "d1", "Jeu.app", "grand.txt", "petit.txt"])
    }

    // MARK: Recherche

    @Test func rechercheSansAccentNiCasse() {
        #expect(FuzzyMatcher("ete").literal("L'Été.txt")?.ranges == [NSRange(location: 2, length: 3)])
        // Accents décomposés, comme HFS+ les écrivait.
        #expect(FuzzyMatcher("été").literal("e\u{301}te\u{301}.txt") != nil)
        #expect(FuzzyMatcher("rapport 2024").literal("2024 - Rapport.pdf") != nil)
        #expect(FuzzyMatcher("xyz").match("abc") == nil)
        #expect(FuzzyMatcher("rdme").literal("README.md") == nil)
    }

    @Test func rechercheFloueSuitLesInitiales() throws {
        let camel = try #require(FuzzyMatcher("mvc").fuzzy("MainViewController.swift"))
        #expect(camel.ranges == [NSRange(location: 0, length: 1), NSRange(location: 4, length: 1), NSRange(location: 8, length: 1)])
        #expect(FuzzyMatcher("rdme").fuzzy("README.md") != nil)
        let start = try #require(FuzzyMatcher("doc").match("Documents")), middle = try #require(FuzzyMatcher("doc").match("vieux-document"))
        #expect(start.score > middle.score)
    }

    @Test func leFiltreGardeLOrdreEtChoisitLeMeilleur() {
        let items = ["archive-photos", "Photos", "photoshop"].map { FileItem(path: "/" + $0, name: $0, kind: .folder) }
        let result = NameFilter.apply("photos", to: items)
        #expect(result.items.map(\.name) == ["archive-photos", "Photos", "photoshop"])
        #expect(result.best == "/Photos")
        #expect(NameFilter.apply("", to: items).items.count == 3)
    }

    @Test func rechercheRecursiveParNomEtContenu() {
        box.file("a/b/Facture mars.pdf", "x")
        box.file("a/facture-avril.txt", "Total à payer : 42 €")
        box.file("a/.cache/facture.tmp")
        box.file("App.app/Contents/facture.txt")
        final class Bag: @unchecked Sendable {
            let lock = NSLock()
            var names: [String] = []
            func add(_ hits: [RecursiveSearch.Hit]) { lock.withLock { names += hits.map(\.item.name) } }
        }
        let names = Bag(), contents = Bag()
        RecursiveSearch.names(in: box.root, query: "FACTURE", includeHidden: false, isCancelled: { false }, onBatch: names.add)
        #expect(names.names.sorted() == ["Facture mars.pdf", "facture-avril.txt"])
        RecursiveSearch.contents(in: box.root, text: "total À payer", includeHidden: false, isCancelled: { false }, onBatch: contents.add)
        #expect(contents.names.isEmpty) // l'accent majuscule n'est pas replié dans les octets
        RecursiveSearch.contents(in: box.root, text: "TOTAL à payer", includeHidden: false, isCancelled: { false }, onBatch: contents.add)
        #expect(contents.names == ["facture-avril.txt"])
    }

    @Test func trouveUnTexteACheval() {
        // Le mot tombe exactement sur la frontière de deux blocs lus.
        let text = String(repeating: "a", count: 256 * 1024 - 3) + "AIGUILLE" + String(repeating: "b", count: 1000)
        #expect(ByteNeedle("aiguille")!.occurs(inFile: box.file("long.txt", text)))
        #expect(!ByteNeedle("absent")!.occurs(inFile: box.path("long.txt")))
    }

    // MARK: Tailles et surveillance

    @Test func mesureUnDossierSansCompterDeuxFoisLesLiens() {
        box.file("d/a.bin", String(repeating: "x", count: 5000))
        box.file("d/sous/b.bin", String(repeating: "x", count: 3000))
        link(box.path("d/a.bin"), box.path("d/sous/meme.bin"))
        let measure = FolderSizer.measure(box.path("d"))
        #expect(measure?.bytes == 8000)
        #expect(measure?.files == 3)
        #expect(measure?.folders == 1)
        #expect(FolderSizer.measure(box.path("d"), isCancelled: { true }) == nil)
    }

    @Test func previentQuandLeDossierChange() async throws {
        let watched = box.folder("d")
        box.folder("d/sous")
        try await Task.sleep(for: .milliseconds(300))
        let (stream, continuation) = AsyncStream.makeStream(of: DirectoryWatcher.Event.self)
        let watcher = DirectoryWatcher(paths: [watched], latency: 0.02) { continuation.yield($0) }
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(200))
        box.file("d/nouveau.txt")
        let timeout = Task { try await Task.sleep(for: .seconds(5)); continuation.finish() }
        for await event in stream {
            guard case .changed(let paths) = event else { continue }
            #expect(paths == [watched])
            timeout.cancel()
            return
        }
        Issue.record("aucun événement reçu")
    }

    // MARK: Chemins

    @Test func cheminsEtExtensions() {
        #expect(PathTools.parent(of: "/a/b") == "/a" && PathTools.parent(of: "/a") == "/" && PathTools.parent(of: "/") == "/")
        #expect(PathTools.fileExtension(of: ".bashrc") == "" && PathTools.fileExtension(of: "a.tar.gz") == "gz")
        #expect(PathTools.fileExtension(of: "Rapport v1. final") == "")
        #expect(PathTools.isSameOrInside("/a/bc", "/a/b") == false && PathTools.isSameOrInside("/a/b/c", "/a/b"))
        #expect(PathTools.expand("~/x", relativeTo: "/") == PathTools.home + "/x")
        #expect(PathTools.expand("../c", relativeTo: "/a/b") == "/a/c")
        #expect(PathTools.expand("'/a b/c'", relativeTo: "/") == "/a b/c")
        #expect(PathTools.expand("file:///a%20b", relativeTo: "/") == "/a b")
        #expect(PathTools.expand("/a//b/./c/", relativeTo: "/") == "/a/b/c")
        #expect(PathTools.expand("/../..", relativeTo: "/a") == "/")
        #expect(PathTools.expand("", relativeTo: "/a/b") == "/a/b")
        // Un même dossier ne doit avoir qu'un chemin : `/private` reste.
        #expect(PathTools.expand("/private/tmp/x", relativeTo: "/") == "/private/tmp/x")
    }

    @Test func espacesEnLigne() {
        let icloud = PathTools.home + "/Library/Mobile Documents/com~apple~CloudDocs"
        let drive = PathTools.home + "/Library/CloudStorage/GoogleDrive-a@b.fr"
        #expect(PathTools.readable(icloud) == "iCloud Drive" && PathTools.readable(icloud + "/Factures") == "iCloud Drive/Factures")
        #expect(PathTools.readable(drive + "/Mon Drive/x") == "GoogleDrive/Mon Drive/x")
        #expect(PathTools.cloudRoot(of: drive + "/Mon Drive")?.path == drive)
        #expect(PathTools.cloudRoot(of: PathTools.home + "/Library/CloudStorage") == nil)
        #expect(PathTools.readable(PathTools.home + "/zz-fold/a/b") == "~/zz-fold/a/b" && PathTools.readable(PathTools.home) == "~")
        #expect(PathTools.readable("/usr/bin") == "/usr/bin")
    }

    /// macOS garde ses applications à part : les deux dossiers n'en font qu'un à l'écran.
    @Test func applicationsReunies() throws {
        let shown = try DirectoryReader.contents(of: "/Applications")
        let paths = Set(shown.map(\.path))
        #expect(paths.contains("/System/Applications/Calculator.app"))
        #expect(Set(shown.map(\.name)).count == shown.count)
        #expect(shown.first { $0.name == "Utilities" }?.path == "/Applications/Utilities")
        #expect(try DirectoryReader.contents(of: "/Applications/Utilities").contains { $0.name == "Terminal.app" })
        #expect(DirectoryReader.folder(showing: "/System/Applications/Calculator.app") == "/Applications")
        let calculator = try #require(shown.first { $0.name == "Calculator.app" })
        #expect(calculator.isApplication && calculator.localizedName != nil && !calculator.displayName.hasSuffix(".app"))
        // Le nom du disque reste un moyen de la trouver, quelle que soit la langue.
        #expect(NameFilter.apply("calculator", to: shown).items.contains(calculator))
    }

    @Test func leNomAfficheSertAuTriEtAuFiltre() {
        func app(_ name: String, _ shown: String?) -> FileItem { FileItem(path: "/x/" + name, name: name, kind: .package, localizedName: shown) }
        let items = [app("System Settings.app", "Réglages Système"), app("Safari.app", "Safari"), app("Calculator.app", "Calculette")]
        #expect(Sorter.sort(items, by: SortOrder()).map(\.displayName) == ["Calculette", "Réglages Système", "Safari"])
        let found = NameFilter.apply("calcule", to: items)
        #expect(found.items.map(\.name) == ["Calculator.app"] && found.highlights["/x/Calculator.app"] == [NSRange(location: 0, length: 7)])
        #expect(NameFilter.apply("calculator", to: items).highlights["/x/Calculator.app"] == [])
    }

    /// Référence : l'outil de macOS. Si l'index est désactivé, les deux ne trouvent rien.
    @Test(arguments: [true, false]) func spotlightTrouveLaMemeChoseQueMdfind(atWordStart: Bool) throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", "/System/Applications", atWordStart ? "kMDItemFSName == \"cal*\"cdw" : "kMDItemFSName == \"*al*\"cd"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        let found = SpotlightSearch.names(matching: atWordStart ? "cal" : "al", in: ["/System/Applications"], atWordStart: atWordStart, within: .seconds(5))
        #expect(Set(found) == Set(lines))
        // Ce qu'on écarte ne compte pas dans la limite.
        let kept = SpotlightSearch.names(matching: "cal", in: ["/System/Applications"], atWordStart: true, limit: 1, within: .seconds(5), keep: { $0.hasSuffix("Calendar.app") })
        #expect(kept == lines.filter { $0.hasSuffix("Calendar.app") } || !atWordStart)
    }

    /// L'index de macOS peut être lent ou absent : la recherche rend la main quoi qu'il arrive.
    @Test func spotlightRendToujoursLaMain() {
        let clock = ContinuousClock()
        let spent = clock.measure { _ = SpotlightSearch.names(matching: "e", in: ["/System/Applications"], atWordStart: false, within: .milliseconds(200)) }
        #expect(spent < .milliseconds(900))
        let cancelled = clock.measure { _ = SpotlightSearch.names(matching: "e", in: ["/System/Applications"], atWordStart: true, within: .seconds(20), isCancelled: { true }) }
        #expect(cancelled < .milliseconds(700))
        #expect(SpotlightSearch.names(matching: "\"*'", in: ["/"], atWordStart: true).isEmpty)
    }

    @Test func completeUnChemin() {
        box.folder("Documents")
        box.folder("Mes documents")
        box.file("doc.txt")
        let names = PathCompletion.suggestions(for: box.path("doc"), relativeTo: "/").map(\.name)
        #expect(names == ["Documents", "doc.txt", "Mes documents"])
    }

    @Test func lHistoriqueFavoriseLeRecentEtLeFrequent() {
        var history = VisitHistory()
        let now: TimeInterval = 1_000_000_000
        for _ in 0..<3 { history.record("/souvent", at: now) }
        history.record("/une-fois", at: now)
        for _ in 0..<4 { history.record("/il-y-a-longtemps", at: now - 60 * 86400) }
        #expect(history.ranked(at: now) == ["/souvent", "/une-fois", "/il-y-a-longtemps"])
    }

    // MARK: Renommage en lot

    @Test func recettesDeRenommage() {
        func names(_ inputs: [String], siblings: [String] = [], _ edit: (inout RenameRecipe) -> Void) -> [String] {
            var recipe = RenameRecipe()
            edit(&recipe)
            let items = inputs.map { FileItem(path: "/Vacances/" + $0, name: $0, kind: .file) }
            return BatchRenamer.preview(items, recipe: recipe, siblings: inputs + siblings).map(\.newName)
        }
        #expect(names(["IMG_1.JPG", "IMG_2.JPG"]) { $0.template = "{dossier} {nn}" } == ["Vacances 01.JPG", "Vacances 02.JPG"])
        #expect(names(["a.b.txt"]) { $0.find = "."; $0.replacement = "$1" } == ["a$1b.txt"])
        #expect(names(["2024-05 facture.pdf"]) { $0.find = #"(\d+)-(\d+)"#; $0.replacement = "$2-$1"; $0.usesRegex = true } == ["05-2024 facture.pdf"])
        #expect(names(["{n}.txt"]) { $0.template = "{nom}-{n}" } == ["{n}-1.txt"])
        #expect(names(["Été.txt"]) { $0.letterCase = .upper } == ["ÉTÉ.txt"])
    }

    @Test func lApercuSignaleLesCollisions() {
        var recipe = RenameRecipe()
        recipe.template = "fixe"
        let items = ["a.txt", "b.txt"].map { FileItem(path: "/" + $0, name: $0, kind: .file) }
        let clash = BatchRenamer.preview(items, recipe: recipe, siblings: ["a.txt", "b.txt"])
        #expect(clash.allSatisfy { if case .problem = $0.status { true } else { false } })
        let taken = BatchRenamer.preview([items[0]], recipe: recipe, siblings: ["a.txt", "b.txt", "FIXE.txt"])
        #expect(taken[0].status == .problem("Ce nom est déjà pris"))
    }
}
