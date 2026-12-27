import Foundation

/// Se souvient des dossiers visités pour les proposer d'abord : les plus fréquents
/// et les plus récents remontent, le reste s'efface avec le temps.
public struct VisitHistory: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var weight: Double
        public var last: TimeInterval
    }
    public private(set) var entries: [String: Entry] = [:]

    /// Une visite perd la moitié de son poids en dix jours.
    private static let halfLife: TimeInterval = 10 * 86400
    private static let capacity = 400

    public init() {}

    public mutating func record(_ path: String, at now: TimeInterval = Date().timeIntervalSince1970) {
        entries[path] = Entry(weight: score(path, at: now) + 1, last: now)
        if entries.count > Self.capacity {
            let weakest = entries.keys.sorted { score($0, at: now) < score($1, at: now) }.prefix(Self.capacity / 8)
            for path in weakest { entries[path] = nil }
        }
    }

    public mutating func forget(_ path: String) { entries[path] = nil }

    public func score(_ path: String, at now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        guard let entry = entries[path] else { return 0 }
        return entry.weight * pow(0.5, max(0, now - entry.last) / Self.halfLife)
    }

    /// Du plus au moins pertinent.
    public func ranked(at now: TimeInterval = Date().timeIntervalSince1970) -> [String] {
        entries.keys.map { ($0, score($0, at: now)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.0)
    }
}
