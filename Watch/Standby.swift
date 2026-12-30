import Observation
import UserNotifications
import WatchKit

/// Combien de temps rester à l'écoute, en minutes.
enum ListenLength: Int, CaseIterable, Identifiable {
    case ten = 10, half = 30, hour = 60, always = 0

    var id: Self { self }

    var title: String {
        switch self {
        case .ten: "10 min"
        case .half: "30 min"
        case .hour: "1 h"
        case .always: "En continu"
        }
    }

    var end: Date { self == .always ? .distantFuture : .now.addingTimeInterval(Double(rawValue) * 60) }
}

/// « Rester à l'écoute » : garde Talkie éveillé poignet baissé, pour que la voix sorte toute seule.
/// watchOS n'a pas PushToTalk. On passe par une session prolongée, limitée à une heure par Apple,
/// et qui ne peut démarrer qu'avec l'app à l'écran : « En continu » la renouvelle à chaque ouverture.
@MainActor
@Observable
final class Standby: NSObject {
    static let shared = Standby()

    /// Jusqu'à quand la personne veut écouter ; passé = non.
    private(set) var until = UserDefaults.standard.object(forKey: "standbyUntil") as? Date ?? .distantPast {
        didSet { UserDefaults.standard.set(until, forKey: "standbyUntil") }
    }
    /// Durée d'écoute après avoir touché la notification d'un proche.
    var conversationLength = (UserDefaults.standard.object(forKey: "conversation") as? Int)
        .flatMap(ListenLength.init) ?? .ten {
        didSet { UserDefaults.standard.set(conversationLength.rawValue, forKey: "conversation") }
    }
    /// La montre écoute vraiment, en ce moment.
    private(set) var isOn = false
    private(set) var journal = UserDefaults.standard.stringArray(forKey: "journal") ?? []

    @ObservationIgnored private var session: WKExtendedRuntimeSession?
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var isRenewing = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Ce que propose le rappel de fin ; `nil` pour une courte conversation.
    @ObservationIgnored private var repeats: ListenLength?
    @ObservationIgnored private var model: AppModel { Services.shared.model }

    var isAlways: Bool { until == .distantFuture }
    var isNeeded: Bool { until > .now }

    func listen(_ length: ListenLength) {
        listen(until: length.end, repeats: length == .hour || length == .always ? length : nil)
    }

    /// La personne vient de toucher la notification d'un proche. Ne raccourcit jamais une écoute en cours.
    func beginConversation() {
        guard conversationLength.end > until else { return resume() }
        listen(conversationLength)
    }

    func stop() {
        until = .distantPast
        repeats = nil
        timer?.cancel()
        session?.invalidate()
    }

    private func listen(until date: Date, repeats: ListenLength?) {
        until = date
        self.repeats = repeats
        resume()
    }

    private func resume() {
        // Sinon, l'app arrive à l'écran : `appBecameActive` prendra le relais.
        if WKApplication.shared().applicationState == .active { appBecameActive() }
    }

    func appBecameActive() {
        guard isNeeded, model.identity != nil else { return }
        if isAlways { repeats = .always }
        stopOnTime()
        guard let session else { return begin() }
        // Inutile de recommencer si la session en cours suffit, ni à chaque coup d'œil.
        guard until > startedAt.addingTimeInterval(3600), Date.now.timeIntervalSince(startedAt) > 60 else { return }
        if isAlways, Date.now.timeIntervalSince(startedAt) < 10 * 60 { return }
        isRenewing = true
        session.invalidate()
    }

    private func stopOnTime() {
        timer?.cancel()
        guard !isAlways else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            session?.invalidate()
        }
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

    private func started(_ id: ObjectIdentifier) {
        guard let session, ObjectIdentifier(session) == id else { return }
        isOn = true
        model.setStandby(true)
        note("à l'écoute")
    }

    private func ended(_ id: ObjectIdentifier, reason: WKExtendedRuntimeSessionInvalidationReason, error: String?) {
        guard let session, ObjectIdentifier(session) == id else { return }
        self.session = nil
        isOn = false
        note("fin (raison \(reason.rawValue))\(error.map { " : \($0)" } ?? "")")
        // `none` : on l'a arrêtée nous-mêmes, et la personne a pu relancer l'écoute entre-temps.
        let renew = isNeeded && (isRenewing || reason == .none)
        isRenewing = false
        if renew, WKApplication.shared().applicationState == .active { return begin() }
        model.setStandby(false)
        // Sinon la personne croirait encore entendre ses proches.
        if let repeats {
            notify("Talkie n'est plus à l'écoute", "Touche pour une heure de plus.", listen: repeats)
        }
    }

    private func notify(_ title: String, _ body: String, listen length: ListenLength? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let length { content.userInfo = ["listen": length.rawValue] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: title, content: content, trigger: nil))
    }
}

extension Standby: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ session: WKExtendedRuntimeSession) {
        let id = ObjectIdentifier(session)
        Task { @MainActor in started(id) }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ session: WKExtendedRuntimeSession) {}

    nonisolated func extendedRuntimeSession(_ session: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: Error?) {
        let id = ObjectIdentifier(session), message = error?.localizedDescription
        Task { @MainActor in ended(id, reason: reason, error: message) }
    }
}
