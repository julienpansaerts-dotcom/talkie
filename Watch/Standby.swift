import Observation
import UserNotifications
import WatchKit

/// « Rester à l'écoute » : garde Talkie éveillé poignet baissé, pour que la voix sorte toute seule.
/// watchOS n'a pas PushToTalk. On passe par une session prolongée, limitée à une heure par Apple,
/// et qui ne peut démarrer qu'avec l'app à l'écran : on la renouvelle à chaque ouverture.
@MainActor
@Observable
final class Standby: NSObject {
    static let shared = Standby()

    /// L'interrupteur. Reste allumé quand la session se termine, pour repartir à la prochaine ouverture.
    private(set) var isWanted = UserDefaults.standard.bool(forKey: "standby") {
        didSet { UserDefaults.standard.set(isWanted, forKey: "standby") }
    }
    /// Fin de la session en cours ; `nil` si la montre ne reste pas à l'écoute.
    private(set) var end: Date?
    private(set) var journal = UserDefaults.standard.stringArray(forKey: "journal") ?? []

    @ObservationIgnored private var session: WKExtendedRuntimeSession?
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var isRenewing = false
    /// Notification touchée : on reste à l'écoute le temps de la conversation, sans rien activer avant.
    @ObservationIgnored private var conversationEnd = Date.distantPast
    @ObservationIgnored private var conversationTask: Task<Void, Never>?
    private static let conversationDuration: TimeInterval = 10 * 60

    private var isNeeded: Bool { isWanted || conversationEnd > .now }
    @ObservationIgnored private var model: AppModel { Services.shared.model }

    func set(_ wanted: Bool) {
        isWanted = wanted
        if wanted {
            appBecameActive()
        } else {
            conversationEnd = .distantPast
            session?.invalidate()
        }
    }

    /// La personne vient de toucher la notification d'un proche.
    func beginConversation() {
        conversationEnd = .now.addingTimeInterval(Self.conversationDuration)
        // Sinon, l'app arrive à l'écran : `appBecameActive` prendra le relais.
        if WKApplication.shared().applicationState == .active { appBecameActive() }
        conversationTask?.cancel()
        conversationTask = Task {
            try? await Task.sleep(for: .seconds(Self.conversationDuration))
            guard !Task.isCancelled, !isNeeded else { return }
            session?.invalidate()
        }
    }

    func appBecameActive() {
        guard isNeeded, model.identity != nil else { return }
        guard let session else { return begin() }
        // Inutile de recommencer à chaque coup d'œil.
        guard Date.now.timeIntervalSince(startedAt) > 10 * 60 else { return }
        isRenewing = true
        session.invalidate()
    }

    /// Message arrivé poignet baissé.
    func received(error: Error?) {
        note(error.map { "haut-parleur refusé : \($0.localizedDescription)" } ?? "message joué poignet baissé")
        if error != nil { notify("Un proche t'a parlé", "Ouvre Talkie pour l'écouter.") }
    }

    func note(_ event: String) {
        let time = Date.now.formatted(.dateTime.day().month().hour().minute().second())
        journal = Array((journal + ["\(time) · \(event)"]).suffix(40))
        UserDefaults.standard.set(journal, forKey: "journal")
    }

    private func begin() {
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        self.session = session
        startedAt = .now
        session.start()
    }

    private func started(until date: Date?) {
        end = date ?? startedAt.addingTimeInterval(3600)
        model.setStandby(true)
        note("à l'écoute")
    }

    private func ended(_ id: ObjectIdentifier, reason: WKExtendedRuntimeSessionInvalidationReason, error: String?) {
        guard let session, ObjectIdentifier(session) == id else { return }
        self.session = nil
        end = nil
        note("fin (raison \(reason.rawValue))\(error.map { " : \($0)" } ?? "")")
        let renew = isRenewing && isNeeded
        isRenewing = false
        if renew, WKApplication.shared().applicationState == .active { return begin() }
        model.setStandby(false)
        // Sinon la personne croirait encore entendre ses proches.
        if isWanted { notify("Talkie n'est plus à l'écoute", "Ouvre Talkie pour une heure de plus.") }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: title, content: content, trigger: nil))
    }
}

extension Standby: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ session: WKExtendedRuntimeSession) {
        let date = session.expirationDate
        Task { @MainActor in started(until: date) }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ session: WKExtendedRuntimeSession) {}

    nonisolated func extendedRuntimeSession(_ session: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: Error?) {
        let id = ObjectIdentifier(session), message = error?.localizedDescription
        Task { @MainActor in ended(id, reason: reason, error: message) }
    }
}
