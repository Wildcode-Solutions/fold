import CoreServices
import Foundation

/// Recherches par l'index de macOS, bloquantes : à lancer hors du fil principal.
///
/// Toujours bornées dans le temps : un mot courant peut demander plusieurs secondes à un index
/// volumineux. Et jamais seules : l'index peut être désactivé, ou en cours de reconstruction.
public enum SpotlightSearch {
    /// Documents (PDF, Pages, Word, mails…) dont le contenu correspond.
    public static func contents(
        in root: String, text: String, limit: Int = 2000, within budget: Duration = .seconds(5),
        isCancelled: () -> Bool = { false }
    ) -> [String] {
        run(words(text).map { "kMDItemTextContent == \"\($0)*\"cdw" }, scopes: [root], limit: limit, within: budget, isCancelled) { _ in true }
    }

    /// Fichiers et dossiers dont le nom contient chaque mot.
    /// - Parameters:
    ///   - atWordStart: seulement en début de mot, bosses de casse comprises.
    ///   - keep: écarte un chemin sans qu'il compte dans la limite.
    public static func names(
        matching text: String, in scopes: [String], atWordStart: Bool, limit: Int = 1000, within budget: Duration = .milliseconds(700),
        isCancelled: () -> Bool = { false }, keep: (String) -> Bool = { _ in true }
    ) -> [String] {
        let conditions = words(text).map { atWordStart ? "kMDItemFSName == \"\($0)*\"cdw" : "kMDItemFSName == \"*\($0)*\"cd" }
        return run(conditions, scopes: scopes, limit: limit, within: budget, isCancelled, keep)
    }

    /// La requête est un petit langage : certains caractères y ont un sens et doivent partir.
    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { $0.filter { !"\"\\*'".contains($0) } }.filter { !$0.isEmpty }
    }

    private static func run(
        _ conditions: [String], scopes: [String], limit: Int, within budget: Duration, _ isCancelled: () -> Bool, _ keep: (String) -> Bool
    ) -> [String] {
        guard !conditions.isEmpty, let query = MDQueryCreate(nil, conditions.joined(separator: " && ") as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        let end = ContinuousClock.now + budget
        guard MDQueryExecute(query, 0) else { return [] }
        defer { MDQueryStop(query) }

        var paths: [String] = []
        var next = 0
        while true {
            let isComplete = MDQueryIsGatheringComplete(query)
            MDQueryDisableUpdates(query)
            let count = MDQueryGetResultCount(query)
            while next < count, paths.count < limit {
                // Retrouver un chemin prend quelques dizaines de microsecondes : sur vingt mille résultats, cela compte.
                if next % 200 == 199, ContinuousClock.now >= end || isCancelled() { return paths }
                if let pointer = MDQueryGetResultAtIndex(query, next) {
                    let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
                    if let path = MDItemCopyAttribute(item, kMDItemPath) as? String, keep(path) { paths.append(path) }
                }
                next += 1
            }
            MDQueryEnableUpdates(query)
            if isComplete || paths.count >= limit || ContinuousClock.now >= end || isCancelled() { return paths }
            // Les résultats arrivent par la boucle d'événements de ce fil.
            if CFRunLoopRunInMode(.defaultMode, 0.01, true) == .finished { usleep(2_000) }
        }
    }
}
