import Foundation
import Testing
@testable import FoldCore

@Suite("Prévision météo")
struct WeatherTests {
    private let sample = """
    {"latitude":48.9,"longitude":2.4,"timezone":"Europe/Paris",
     "current":{"time":"2026-12-27T17:00","interval":900,"temperature_2m":7.4,"weather_code":61},
     "daily":{"time":["2026-12-27"],"temperature_2m_max":[9.8],"temperature_2m_min":[3.1]}}
    """

    @Test func lisLaMeteoDuJour() throws {
        let forecast = try Forecast.parse(Data(sample.utf8))
        #expect(forecast == Forecast(temperature: 7, minimum: 3, maximum: 10, code: 61))
        #expect(forecast.condition == "Pluie")
        #expect(forecast.symbol == "cloud.rain.fill")
    }

    @Test func reponseIncompleteEstRefusee() {
        let empty = Data("{\"current\":{\"temperature_2m\":1,\"weather_code\":0},\"daily\":{\"temperature_2m_max\":[],\"temperature_2m_min\":[]}}".utf8)
        #expect(throws: Forecast.ParseError.incomplete) { try Forecast.parse(empty) }
    }

    @Test func coordonneesArrondiesAuDixieme() throws {
        let url = try #require(Forecast.url(latitude: 48.8566, longitude: 2.3522))
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "latitude" }?.value == "48.9")
        #expect(query.first { $0.name == "longitude" }?.value == "2.4")
        #expect(url.host == "api.open-meteo.com")
    }

    @Test func chaqueCodeAUnLibelleEtUnSymbole() {
        for code in [0, 1, 3, 45, 51, 61, 71, 80, 85, 95] {
            #expect(!Forecast.label(for: code).isEmpty)
            #expect(!Forecast.symbol(for: code).isEmpty)
        }
        #expect(Forecast.label(for: 0) == "Dégagé")
        #expect(Forecast.symbol(for: 0) == "sun.max.fill")
    }
}
