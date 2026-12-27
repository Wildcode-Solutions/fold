import Foundation

/// Mise en forme des dates et des tailles. Les formateurs sont réutilisés : en créer un par
/// cellule se verrait au défilement.
enum Formatting {
    private static let calendar = Calendar.current
    private static let locale = Locale(identifier: "fr_FR")

    private static let time = Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    private static let dayAndTime = Date.FormatStyle(locale: locale).day().month(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    private static let fullDay = Date.FormatStyle(locale: locale).day().month(.abbreviated).year()
    private static let complete = Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide).year().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    private static let bytes = ByteCountFormatStyle(style: .file, allowedUnits: .all, spellsOutZero: false, locale: locale)

    /// « il y a 5 min », « Aujourd’hui 14:32 », « Hier 09:10 », « 23 déc. 20:13 », « 12 juin 2025 ».
    static func date(_ seconds: TimeInterval, now: Date = Date()) -> String {
        guard seconds > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: seconds)
        let age = now.timeIntervalSince(date)
        if age >= 0, age < 60 { return "À l’instant" }
        if age >= 0, age < 3600 { return "Il y a \(Int(age / 60)) min" }
        if calendar.isDate(date, inSameDayAs: now) { return "Aujourd’hui \(date.formatted(time))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Hier \(date.formatted(time))"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(dayAndTime) }
        return date.formatted(fullDay)
    }

    private static let compactDay = Date.FormatStyle(locale: locale).day().month(.abbreviated).year().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)

    /// « 26 déc. 2026 à 23:50 »
    static func exactDate(_ seconds: TimeInterval) -> String {
        seconds > 0 ? Date(timeIntervalSince1970: seconds).formatted(compactDay) : "—"
    }

    static func fullDate(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "—" }
        let text = Date(timeIntervalSince1970: seconds).formatted(complete)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func size(_ count: Int64) -> String {
        // L'espace fine d'origine colle l'unité au chiffre dans les colonnes.
        count.formatted(bytes).replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
    }

    /// Pour un coup d'œil : « 117 Go », « 8,4 Go », « 1,2 To ».
    static func roughSize(_ count: Int64) -> String {
        let units = ["ko", "Mo", "Go", "To", "Po"]
        var value = Double(max(0, count)) / 1000, unit = 0
        while value >= 999.5, unit < units.count - 1 { value /= 1000; unit += 1 }
        let digits = value < 9.95 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(digits)).locale(locale)) + "\u{00A0}" + units[unit]
    }

    static func count(_ number: Int, _ singular: String, _ plural: String) -> String {
        "\(number.formatted(.number.locale(locale))) \(number < 2 ? singular : plural)"
    }

    static func items(_ number: Int) -> String {
        number == 0 ? "Aucun élément" : count(number, "élément", "éléments")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds.rounded()))) s" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded())) min" }
        return "\(Int(seconds / 3600)) h \(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)) min"
    }
}
