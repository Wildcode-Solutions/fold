import Foundation

/// Ce qui sépare deux listes sans doublon : lignes parties, lignes arrivées.
///
/// L'algorithme de Swift (`difference(from:)`) coûte près d'une seconde sur 20 000 noms sans
/// rapport. Ici le temps est proportionnel au nombre de lignes, quel que soit l'écart.
nonisolated struct ListChange: Sendable {
    var removed = IndexSet()
    var inserted = IndexSet()

    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }
    var count: Int { removed.count + inserted.count }

    /// - Returns: `nil` si des éléments communs ont changé d'ordre : mieux vaut alors tout redessiner.
    static func between<Element: Hashable>(_ old: [Element], _ new: [Element]) -> ListChange? {
        let positions = Dictionary(old.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var change = ListChange()
        var kept = IndexSet()
        var last = -1
        for (index, element) in new.enumerated() {
            guard let previous = positions[element] else {
                change.inserted.insert(index)
                continue
            }
            guard previous > last else { return nil }
            last = previous
            kept.insert(previous)
        }
        change.removed = IndexSet(old.indices).subtracting(kept)
        return change
    }
}
