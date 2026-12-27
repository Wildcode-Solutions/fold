import CoreGraphics

/// Disposition en mosaïque (« squarified treemap ») : chaque valeur devient un rectangle dont
/// l'aire est proportionnelle à sa valeur, et les formes restent le plus près possible du carré.
public enum Treemap {
    /// Rend un rectangle par valeur, dans le même ordre que `values`, à l'intérieur de `bounds`.
    /// Une valeur nulle, négative ou non finie rend un rectangle vide.
    public static func layout(_ values: [Double], in bounds: CGRect) -> [CGRect] {
        var rects = [CGRect](repeating: .zero, count: values.count)
        let weights = values.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        let total = weights.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return rects }

        // Du plus grand au plus petit : c'est l'ordre qui donne les formes les plus carrées.
        let order = weights.indices.filter { weights[$0] > 0 }.sorted { weights[$0] > weights[$1] }
        let scale = Double(bounds.width) * Double(bounds.height) / total
        let areas = weights.map { $0 * scale }

        var free = bounds
        var row: [Int] = []
        var next = 0
        while next < order.count {
            let candidate = order[next]
            let side = Double(min(free.width, free.height))
            if row.isEmpty || worst(row.map { areas[$0] } + [areas[candidate]], side: side) <= worst(row.map { areas[$0] }, side: side) {
                row.append(candidate)
                next += 1
            } else {
                free = place(row, areas: areas, in: free, into: &rects)
                row = []
                if free.isEmpty { break }
            }
        }
        if !row.isEmpty, !free.isEmpty { _ = place(row, areas: areas, in: free, into: &rects) }
        return rects
    }

    /// Le pire rapport largeur/hauteur d'une rangée de cette aire, le long d'un côté de `side`.
    private static func worst(_ areas: [Double], side: Double) -> Double {
        let sum = areas.reduce(0, +)
        guard let largest = areas.max(), let smallest = areas.min(), sum > 0, smallest > 0 else { return .infinity }
        let squaredSide = side * side
        return max(squaredSide * largest / (sum * sum), sum * sum / (squaredSide * smallest))
    }

    /// Pose une rangée le long du plus petit côté libre, et rend ce qui reste à remplir.
    private static func place(_ row: [Int], areas: [Double], in free: CGRect, into rects: inout [CGRect]) -> CGRect {
        let sum = row.reduce(0) { $0 + areas[$1] }
        if free.width >= free.height {
            // Colonne à gauche, pleine hauteur.
            let width = CGFloat(sum) / free.height
            var y = free.minY
            for index in row {
                let height = CGFloat(areas[index]) / width
                rects[index] = CGRect(x: free.minX, y: y, width: width, height: height)
                y += height
            }
            return CGRect(x: free.minX + width, y: free.minY, width: max(0, free.width - width), height: free.height)
        } else {
            // Bande en haut, pleine largeur.
            let height = CGFloat(sum) / free.width
            var x = free.minX
            for index in row {
                let width = CGFloat(areas[index]) / height
                rects[index] = CGRect(x: x, y: free.minY, width: width, height: height)
                x += width
            }
            return CGRect(x: free.minX, y: free.minY + height, width: free.width, height: max(0, free.height - height))
        }
    }
}
