import Foundation
import Synchronization
import Testing
@testable import FoldCore

/// Mesures sur un vrai dossier, en lecture seule : `FOLD_BENCH=~/projets swift test -c release`.
@Suite("Mesures", .serialized, .enabled(if: ProcessInfo.processInfo.environment["FOLD_BENCH"] != nil))
struct Benchmarks {
    let folder = PathTools.expand(ProcessInfo.processInfo.environment["FOLD_BENCH"] ?? "/", relativeTo: "/")

    private func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = ContinuousClock.now
        let result = try body()
        print("⏱ \(label) : \(ContinuousClock.now - start)")
        return result
    }

    @Test func tailleComplete() {
        let measure = time("taille de \(folder)") { FolderSizer.measure(folder) }
        print("  \(measure!.files) fichiers, \(measure!.folders) dossiers, \(measure!.bytes.formatted(.byteCount(style: .file)))")
    }

    @Test func rechercheParNom() {
        let count = Atomic<Int>(0)
        time("recherche « config » partout") {
            RecursiveSearch.names(in: folder, query: "config", includeHidden: true, limit: 1_000_000, isCancelled: { false }) {
                count.add($0.count, ordering: .relaxed)
            }
        }
        print("  \(count.load(ordering: .relaxed)) résultats")
    }

    @Test func grosDossier() throws {
        let box = Sandbox()
        for i in 0..<50_000 { close(open(box.path("fichier \(i) \("abcdefgh".randomElement()!).txt"), O_CREAT | O_WRONLY, 0o644)) }
        let items = try time("lecture de 50 000 fichiers") { try DirectoryReader.read(box.root) }
        _ = time("tri par nom") { Sorter.sort(items, by: SortOrder()) }
        _ = time("tri par date") { Sorter.sort(items, by: SortOrder(key: .modified, ascending: false)) }
        _ = time("filtre « 999 »") { NameFilter.apply("999", to: items) }
    }
}
