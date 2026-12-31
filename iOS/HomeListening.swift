import CoreLocation
import Observation
import UIKit

/// À la maison, la voix sort dans la notification ; ailleurs, notification simple.
/// « En direct » n'est jamais modifié : Apple ne permet de l'activer qu'app ouverte.
@MainActor
@Observable
final class HomeListening: NSObject {
    static let shared = HomeListening()

    private(set) var place = HomePlace.saved
    private(set) var isLocating = false
    private(set) var problem: String?

    @ObservationIgnored private let manager = CLLocationManager()
    /// Dernière position connue : un choix fait à la main tient jusqu'au prochain passage de la porte.
    @ObservationIgnored private var isInside = UserDefaults.standard.object(forKey: "isHome") as? Bool {
        didSet { UserDefaults.standard.set(isInside, forKey: "isHome") }
    }

    /// Dès le lancement : iOS relance l'app fermée quand on arrive ou qu'on part.
    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// La personne est chez elle et vient de toucher le bouton.
    func setHere() {
        problem = nil
        isLocating = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization() // la suite dans `authorizationChanged`
        } else {
            locate()
        }
    }

    func forget() {
        if let place { manager.stopMonitoring(for: place.region) }
        problem = nil
        isLocating = false
        isInside = nil
        save(nil)
    }

    private func locate() {
        guard isLocating else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard manager.accuracyAuthorization == .fullAccuracy else {
                return fail("Active « Position exacte » pour Talkie dans les réglages de l'iPhone.")
            }
            manager.requestLocation()
        case .notDetermined: break
        default: fail("Autorise la position pour Talkie dans les réglages de l'iPhone.")
        }
    }

    private func fail(_ message: String) {
        isLocating = false
        problem = message
    }

    private func located(_ coordinate: CLLocationCoordinate2D) {
        guard isLocating else { return }
        isLocating = false
        if let place { manager.stopMonitoring(for: place.region) }
        isInside = nil
        let place = HomePlace(latitude: coordinate.latitude, longitude: coordinate.longitude)
        save(place)
        manager.startMonitoring(for: place.region)
        AutoListen.shared.note("maison enregistrée")
        crossed(inside: true)
        // Sans « Toujours », iOS ne prévient pas l'app quand elle est fermée.
        if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        checkAccess()
    }

    private func save(_ place: HomePlace?) {
        self.place = place
        HomePlace.saved = place
        Services.shared.shareWithWatch()
    }

    private func checkAccess() {
        guard place != nil, !isLocating else { return }
        problem = manager.authorizationStatus == .authorizedAlways ? nil
            : "Choisis « Toujours » pour la position de Talkie dans les réglages, sinon l'iPhone ne verra pas ton arrivée."
    }

    private func authorizationChanged() {
        locate()
        checkAccess()
    }

    private func crossed(inside: Bool) {
        guard place != nil, inside != isInside else { return }
        isInside = inside
        let listen = AutoListen.shared
        listen.note(inside ? "arrivée à la maison" : "départ de la maison")
        guard listen.mode != .live else { return }
        // Le temps de prévenir le serveur, si iOS vient de réveiller l'app.
        let task = UIApplication.shared.beginBackgroundTask()
        listen.set(inside ? .voice : .simple)
        Task {
            try? await Task.sleep(for: .seconds(15))
            UIApplication.shared.endBackgroundTask(task)
        }
    }
}

extension HomeListening: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in authorizationChanged() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in located(coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if isLocating { fail("Position introuvable. Réessaie près d'une fenêtre.") }
        }
    }

    /// Appelée à chaque arrivée et à chaque départ.
    nonisolated func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState,
                                     for region: CLRegion) {
        guard state != .unknown else { return }
        Task { @MainActor in crossed(inside: state == .inside) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?,
                                     withError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in AutoListen.shared.note("surveillance de la maison refusée : \(message)") }
    }
}
