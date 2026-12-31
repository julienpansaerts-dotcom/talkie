import CoreLocation
import UserNotifications
import WatchKit

/// En arrivant à la maison, la montre propose de rester à l'écoute : un seul geste.
/// Elle ne peut pas le faire seule, Apple exige que Talkie soit à l'écran.
@MainActor
enum HomeReminder {
    private static let id = "maison"
    private static let manager = CLLocationManager()

    /// Sans effet si le rappel est déjà en place.
    static func update() async {
        let center = UNUserNotificationCenter.current()
        guard let place = HomePlace.saved else {
            return center.removePendingNotificationRequests(withIdentifiers: [id])
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            // L'app revient à l'écran après la réponse, et repasse ici.
            if WKApplication.shared().applicationState == .active { manager.requestWhenInUseAuthorization() }
            return
        case .authorizedAlways, .authorizedWhenInUse: break
        default: return
        }
        let region = place.region
        region.notifyOnEntry = true
        region.notifyOnExit = false
        let isPlanned = await center.pendingNotificationRequests().contains { request in
            guard request.identifier == id, let trigger = request.trigger as? UNLocationNotificationTrigger,
                  let planned = trigger.region as? CLCircularRegion else { return false }
            return planned.center.latitude == place.latitude && planned.center.longitude == place.longitude
        }
        guard !isPlanned else { return }
        let content = UNMutableNotificationContent()
        content.title = "Tu es à la maison"
        content.body = "Touche pour rester à l'écoute pendant 1 h."
        content.sound = .default
        content.userInfo = ["listen": ListenLength.hour.rawValue]
        do {
            try await center.add(UNNotificationRequest(
                identifier: id, content: content, trigger: UNLocationNotificationTrigger(region: region, repeats: true)))
            Standby.shared.note("rappel à la maison prêt")
        } catch {
            Standby.shared.note("rappel à la maison refusé : \(error.localizedDescription)")
        }
    }
}
