import SwiftUI
import UserNotifications
import WatchConnectivity
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// Assemble l'app : serveur, micro, trousseau, notifications, lien iPhone ↔ montre.
@MainActor
final class Services: NSObject {
    static let shared = Services()

    let model: AppModel
    let isDemo: Bool
    private let keychain = IdentityKeychain()

    override private init() {
        let host = Bundle.main.object(forInfoDictionaryKey: "TalkieAPIHost") as? String ?? ""
        let url = host.isEmpty ? nil : URL(string: "https://\(host)/functions/v1/talkie")
        isDemo = url == nil || ProcessInfo.processInfo.arguments.contains("-demo")
        let api: any TalkieAPI = if let url, !isDemo { LiveAPI(baseURL: url) } else { DemoAPI() }
        model = AppModel(api: api, voice: VoiceEngine(), identity: isDemo ? nil : keychain.load())
        super.init()
        model.feedback = Haptics.play
        guard !isDemo else { return }
        model.onIdentityChange = { [weak self] identity in
            self?.keychain.save(identity)
            self?.shareWithWatch()
        }
    }

    func start() {
        guard !isDemo else {
            if ProcessInfo.processInfo.arguments.contains("-demo") {
                Task { _ = await model.signUp(name: "Moi", emoji: "🦊") }
            }
            return
        }
        UNUserNotificationCenter.current().delegate = self
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        if model.identity != nil { registerForPush() }
    }

    /// Demande micro et notifications, une fois le compte prêt.
    func requestPermissions() async {
        guard !isDemo else { return }
        _ = await VoiceEngine().requestPermission()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        registerForPush()
    }

    private func registerForPush() {
        #if os(watchOS)
        WKApplication.shared().registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func received(pushToken: Data, topic: String = Bundle.main.bundleIdentifier ?? "") {
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        #if os(iOS)
        let voice = AutoListen.shared.mode == .voice
        #else
        let voice = false
        #endif
        model.pushToken(pushToken.map { String(format: "%02x", $0) }.joined(), topic: topic, sandbox: sandbox, voice: voice)
    }

    // MARK: iPhone → montre

    func shareWithWatch() {
        #if os(iOS)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled else { return }
        // Données vides = compte supprimé : la montre l'oublie aussi.
        let data = model.identity.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        let home = HomePlace.saved.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        try? WCSession.default.updateApplicationContext(["identity": data, "home": home])
        #endif
    }

    private func adoptHome(_ data: Data?) {
        #if os(watchOS)
        guard let data else { return } // iPhone pas encore à jour
        HomePlace.saved = try? JSONDecoder().decode(HomePlace.self, from: data)
        Task { await HomeReminder.update() }
        #endif
    }

    private func adoptFromPhone(_ data: Data) {
        #if os(watchOS)
        let identity = try? JSONDecoder().decode(Identity.self, from: data)
        guard identity != nil || data.isEmpty, identity != model.identity else { return }
        keychain.save(identity)
        model.adopt(identity)
        if identity != nil { Task { await requestPermissions() } }
        #endif
    }
}

extension Services: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        let received = session.receivedApplicationContext["identity"] as? Data
        let home = session.receivedApplicationContext["home"] as? Data
        Task { @MainActor in
            if let received { adoptFromPhone(received) }
            adoptHome(home)
            if model.identity != nil { shareWithWatch() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context["identity"] as? Data else { return }
        let home = context["home"] as? Data
        Task { @MainActor in
            adoptFromPhone(data)
            adoptHome(home)
        }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    /// L'app vient d'être installée sur la montre.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            if model.identity != nil { shareWithWatch() }
        }
    }
    #endif
}

extension Services: UNUserNotificationCenterDelegate {
    /// App à l'écran : la voix arrive directement, pas besoin d'alerte.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // Un rappel de la montre elle-même (maison, fin d'écoute).
        if notification.request.content.userInfo["listen"] != nil { return [.banner, .sound] }
        await model.refresh()
        return []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        #if os(watchOS)
        if let minutes = response.notification.request.content.userInfo["listen"] as? Int {
            guard let length = ListenLength(rawValue: minutes),
                  response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            return await Standby.shared.listen(length)
        }
        #endif
        guard let friendID = response.notification.request.content.userInfo["from"] as? String else { return }
        await open(friendID)
    }

    private func open(_ friendID: String) async {
        #if os(watchOS)
        Standby.shared.beginConversation()
        #endif
        if model.friend(friendID) == nil { await model.refresh() }
        if model.friend(friendID)?.status == .friend { model.openFriendID = friendID }
    }
}

enum Haptics {
    @MainActor
    static func play(_ feedback: Feedback) {
        #if os(watchOS)
        let type: WKHapticType = switch feedback {
        case .startTalking: .start
        case .stopTalking: .stop
        case .incoming: .notification
        case .failure: .failure
        }
        WKInterfaceDevice.current().play(type)
        #else
        switch feedback {
        case .startTalking: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .stopTalking: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .incoming: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .failure: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        #endif
    }
}
