import Foundation

/// Remplissage d'un volume : ce qui est pris, ce qui reste utilisable.
public struct VolumeUsage: Sendable, Equatable {
    public let name: String
    public let total: Int64
    /// Place disponible pour un utilisateur, espace purgeable compris, comme dans le Finder.
    public let available: Int64

    public var used: Int64 { max(0, total - available) }
    /// Entre 0 et 1.
    public var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }

    public init(name: String, total: Int64, available: Int64) {
        self.name = name
        self.total = total
        self.available = available
    }

    /// Le volume qui contient `path`. Rend `nil` si macOS ne donne pas sa capacité.
    public static func of(_ path: String) -> VolumeUsage? {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeNameKey,
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let values = try? URL(filePath: path).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage,
              total > 0 else { return nil }
        let name = values.volumeLocalizedName ?? values.volumeName ?? PathTools.name(of: path)
        return VolumeUsage(name: name, total: Int64(total), available: available)
    }
}
