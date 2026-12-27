import Foundation

/// La météo du moment et les températures du jour, telles que les publie Open-Meteo.
public struct Forecast: Sendable, Equatable {
    /// Température actuelle, en degrés Celsius.
    public let temperature: Int
    public let minimum: Int
    public let maximum: Int
    /// Code météo WMO, tel que le renvoie Open-Meteo.
    public let code: Int

    public var condition: String { Forecast.label(for: code) }
    public var symbol: String { Forecast.symbol(for: code) }

    public init(temperature: Int, minimum: Int, maximum: Int, code: Int) {
        self.temperature = temperature
        self.minimum = minimum
        self.maximum = maximum
        self.code = code
    }

    public enum ParseError: Error, Equatable {
        case incomplete
    }

    /// Adresse de la prévision. Les coordonnées sont arrondies au dixième de degré, soit une dizaine de
    /// kilomètres : la position transmise n'est jamais plus précise que nécessaire.
    public static func url(latitude: Double, longitude: Double) -> URL? {
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        parts?.queryItems = [
            URLQueryItem(name: "latitude", value: rounded(latitude)),
            URLQueryItem(name: "longitude", value: rounded(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1"),
        ]
        return parts?.url
    }

    public static func parse(_ data: Data) throws -> Forecast {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard let minimum = response.daily.minimum.first, let maximum = response.daily.maximum.first else {
            throw ParseError.incomplete
        }
        return Forecast(
            temperature: Int(response.current.temperature.rounded()),
            minimum: Int(minimum.rounded()),
            maximum: Int(maximum.rounded()),
            code: response.current.weatherCode
        )
    }

    private static func rounded(_ value: Double) -> String {
        String(format: "%.1f", (value * 10).rounded() / 10)
    }

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature: Double
            let weatherCode: Int

            enum CodingKeys: String, CodingKey {
                case temperature = "temperature_2m"
                case weatherCode = "weather_code"
            }
        }

        struct Daily: Decodable {
            let maximum: [Double]
            let minimum: [Double]

            enum CodingKeys: String, CodingKey {
                case maximum = "temperature_2m_max"
                case minimum = "temperature_2m_min"
            }
        }

        let current: Current
        let daily: Daily
    }

    // MARK: - Codes WMO

    public static func label(for code: Int) -> String {
        switch code {
        case 0: "Dégagé"
        case 1, 2: "Éclaircies"
        case 3: "Couvert"
        case 45, 48: "Brouillard"
        case 51, 53, 55, 56, 57: "Bruine"
        case 61, 63, 65, 66, 67: "Pluie"
        case 71, 73, 75, 77: "Neige"
        case 80, 81, 82: "Averses"
        case 85, 86: "Averses de neige"
        case 95, 96, 99: "Orage"
        default: "Temps variable"
        }
    }

    public static func symbol(for code: Int) -> String {
        switch code {
        case 0: "sun.max.fill"
        case 1, 2: "cloud.sun.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51, 53, 55, 56, 57: "cloud.drizzle.fill"
        case 61, 63, 65, 66, 67: "cloud.rain.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 80, 81, 82: "cloud.heavyrain.fill"
        case 95, 96, 99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }
}
