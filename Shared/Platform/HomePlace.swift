import CoreLocation

/// La maison. Reste sur l'iPhone et la montre : jamais envoyée au serveur.
struct HomePlace: Codable, Equatable {
    var latitude: Double
    var longitude: Double

    private static let key = "home"

    static var saved: HomePlace? {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }

    var region: CLCircularRegion {
        // Plus petit, l'arrivée serait souvent manquée.
        CLCircularRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                         radius: 150, identifier: Self.key)
    }
}
