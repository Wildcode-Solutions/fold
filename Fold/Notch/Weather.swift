import AppKit
import CoreLocation
import FoldCore
import Foundation
import Observation

/// Ce que la colonne météo de l'encoche montre.
enum WeatherState: Equatable {
    case idle
    /// La position est demandée, ou la prévision est en cours de chargement.
    case loading
    case loaded(Forecast)
    /// L'autorisation de localisation a été refusée.
    case denied
    case unavailable(String)
}

/// La météo de l'encoche : la position approximative, puis la prévision du jour, gardée une demi-heure.
@MainActor
@Observable
final class WeatherModel {
    private(set) var state: WeatherState = .idle
    private var fetchedAt: Date?
    /// Vrai entre la demande de position et sa réponse : seul ce cas réagit à une nouvelle autorisation.
    private var awaitingLocation = false
    private let finder = LocationFinder()

    init() {
        finder.onAuthorization = { [weak self] status in self?.authorizationChanged(status) }
        finder.onLocation = { [weak self] latitude, longitude in self?.locationFound(latitude, longitude) }
        finder.onFailure = { [weak self] in self?.locationFailed() }
    }

    /// Recharge la météo si elle a plus de trente minutes, ou si elle n'a pas pu être lue. Sans effet si elle est désactivée.
    func refreshIfNeeded() {
        guard Preferences.shared.showsWeather else {
            state = .idle
            return
        }
        if case .loaded = state, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 30 * 60 { return }
        if state == .loading { return }
        locate()
    }

    #if DEBUG
    /// Pour le harnais de test : affiche une prévision sans passer par la localisation.
    func showSample(_ forecast: Forecast) {
        state = .loaded(forecast)
        fetchedAt = Date()
    }
    #endif

    static func openLocationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
    }

    private func locate() {
        switch finder.status {
        case .denied, .restricted:
            state = .denied
        case .notDetermined:
            state = .loading
            awaitingLocation = true
            finder.requestAuthorization()
        default:
            state = .loading
            awaitingLocation = true
            finder.requestLocation()
        }
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        guard awaitingLocation else { return }
        switch status {
        case .denied, .restricted:
            awaitingLocation = false
            state = .denied
        case .notDetermined:
            break
        default:
            finder.requestLocation()
        }
    }

    private func locationFound(_ latitude: Double, _ longitude: Double) {
        awaitingLocation = false
        state = .loading
        Task { await fetch(latitude: latitude, longitude: longitude) }
    }

    private func locationFailed() {
        awaitingLocation = false
        state = .unavailable("Position introuvable")
    }

    private func fetch(latitude: Double, longitude: Double) async {
        guard let url = Forecast.url(latitude: latitude, longitude: longitude) else {
            state = .unavailable("Météo indisponible")
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            state = .loaded(try Forecast.parse(data))
            fetchedAt = Date()
        } catch {
            state = .unavailable("Météo indisponible")
        }
    }
}

/// Position approximative, via Core Location. Les rappels reviennent sur le fil principal, sans l'objet `CLLocation`.
@MainActor
final class LocationFinder: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onAuthorization: ((CLAuthorizationStatus) -> Void)?
    var onLocation: ((Double, Double) -> Void)?
    var onFailure: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        // Une dizaine de kilomètres suffisent pour la météo.
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }

    func requestAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    func requestLocation() {
        manager.requestLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.onAuthorization?(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        Task { @MainActor in self.onLocation?(latitude, longitude) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.onFailure?() }
    }
}
