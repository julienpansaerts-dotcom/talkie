import AVFAudio
import Observation
import PushToTalk
import UIKit

/// Écoute automatique : la voix sort de l'iPhone toute seule, même verrouillé ou app fermée.
/// C'est le système PushToTalk d'Apple, qui n'existe que sur iPhone et iPad.
@MainActor
@Observable
final class AutoListen: NSObject {
    static let shared = AutoListen()

    private(set) var isOn = false
    /// Propose l'écoute automatique une fois, tant que la personne n'a pas choisi.
    var isOffering = false
    /// Les derniers événements, pour comprendre un message qui n'est pas sorti.
    private(set) var journal = UserDefaults.standard.stringArray(forKey: "journal") ?? []

    @ObservationIgnored private var manager: PTChannelManager?
    @ObservationIgnored private var hasSpeaker = false
    @ObservationIgnored private var queue: [Announcement] = []
    @ObservationIgnored private var isPlaying = false
    @ObservationIgnored private var model: AppModel { Services.shared.model }

    private struct Announcement {
        var messageID: String
        var friendID: String
        var name: String
    }

    /// Ce que la personne a choisi ; `nil` tant qu'on ne lui a pas demandé.
    private var choice: Bool? {
        get { UserDefaults.standard.object(forKey: "autoListen") as? Bool }
        set { UserDefaults.standard.set(newValue, forKey: "autoListen") }
    }

    nonisolated private static let channel = UUID(uuidString: "7A1C1E00-7A1C-4E1E-9A1C-0E7A1C1E0001")!
    nonisolated private static var descriptor: PTChannelDescriptor { PTChannelDescriptor(name: "Talkie", image: nil) }
    private static var topic: String { "\(Bundle.main.bundleIdentifier ?? "").voip-ptt" }

    /// Dès le lancement : c'est aussi ainsi que le système réveille l'app pour un message.
    func start() async {
        do { try VoiceEngine.prepareSession() } catch { note("réglage audio refusé : \(error.localizedDescription)") }
        model.onPushRegistered = { [weak self] topic, error in
            guard topic == Self.topic else { return }
            self?.note(error.map { "serveur pas prévenu : \($0.localizedDescription)" } ?? "serveur prévenu")
        }
        do {
            let manager = try await PTChannelManager.channelManager(delegate: self, restorationDelegate: self)
            self.manager = manager
            isOn = manager.activeChannelUUID != nil
            note("lancement, écoute \(isOn ? "active" : "inactive")")
            if UIApplication.shared.applicationState == .active { appBecameActive() }
        } catch {
            note("PushToTalk indisponible : \(error.localizedDescription)")
        }
    }

    /// Rétablit l'écoute si le système l'a coupée ; Apple ne le permet qu'app ouverte.
    func appBecameActive() {
        guard let manager, model.identity != nil else { return }
        isOn = manager.activeChannelUUID != nil
        guard !isOn else { return }
        switch choice {
        case true?: manager.requestJoinChannel(channelUUID: Self.channel, descriptor: Self.descriptor)
        case nil: isOffering = true
        case false?: break
        }
    }

    func set(_ on: Bool) {
        choice = on
        guard let manager else {
            if on { model.notice = "L'écoute automatique n'est pas disponible sur cet iPhone." }
            return
        }
        if on {
            manager.requestJoinChannel(channelUUID: Self.channel, descriptor: Self.descriptor)
        } else if manager.activeChannelUUID != nil {
            manager.leaveChannel(channelUUID: Self.channel)
        }
    }

    private func joined() async {
        isOn = true
        note("écoute activée")
        // On répond avec le bouton de l'app, pas depuis l'écran verrouillé.
        try? await manager?.setTransmissionMode(.listenOnly, channelUUID: Self.channel)
    }

    private func left(_ reason: PTChannelLeaveReason) async {
        isOn = false
        note("écoute coupée (raison \(reason.rawValue))")
        if reason == .userRequest { choice = false } // coupée depuis l'écran verrouillé
        await model.forgetTalkToken(topic: Self.topic)
    }

    /// Un message après l'autre : deux messages rapprochés ne doivent pas se couper.
    private func enqueue(_ announcement: Announcement) async {
        note("message annoncé")
        queue.append(announcement)
        guard !isPlaying else { return }
        isPlaying = true
        var isFirst = true
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if !isFirst {
                let participant = PTParticipant(name: next.name, image: nil)
                try? await manager?.setActiveRemoteParticipant(participant, channelUUID: Self.channel)
            }
            isFirst = false
            let outcome = await model.playFromPush(messageID: next.messageID, from: next.friendID) {
                for _ in 0..<100 where !hasSpeaker { try? await Task.sleep(for: .milliseconds(100)) }
                return hasSpeaker
            }
            note(outcome.rawValue)
            // Rend le haut-parleur ; un message arrivé pendant ce temps le redemandera.
            if queue.isEmpty { try? await manager?.setActiveRemoteParticipant(nil, channelUUID: Self.channel) }
        }
        isPlaying = false
    }

    private func note(_ event: String) {
        let time = Date.now.formatted(.dateTime.day().month().hour().minute().second())
        journal = Array((journal + ["\(time) · \(event)"]).suffix(40))
        UserDefaults.standard.set(journal, forKey: "journal")
    }
}

extension AutoListen: PTChannelManagerDelegate, PTChannelRestorationDelegate {
    nonisolated func channelDescriptor(restoredChannelUUID channelUUID: UUID) -> PTChannelDescriptor { Self.descriptor }

    nonisolated func channelManager(_ channelManager: PTChannelManager, receivedEphemeralPushToken pushToken: Data) {
        Task { @MainActor in Services.shared.received(pushToken: pushToken, topic: Self.topic) }
    }

    nonisolated func incomingPushResult(channelManager: PTChannelManager, channelUUID: UUID,
                                        pushPayload: [String: Any]) -> PTPushResult {
        // Apple impose d'annoncer quelqu'un à chaque réveil, ou de quitter le canal.
        let name = pushPayload["name"] as? String ?? "Talkie"
        let messageID = pushPayload["messageId"] as? String ?? "", friendID = pushPayload["from"] as? String ?? ""
        Task { @MainActor in
            await enqueue(Announcement(messageID: messageID, friendID: friendID, name: name))
        }
        return .activeRemoteParticipant(PTParticipant(name: name, image: nil))
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in
            hasSpeaker = true
            note("haut-parleur ouvert")
        }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor in hasSpeaker = false }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didJoinChannel channelUUID: UUID,
                                    reason: PTChannelJoinReason) {
        Task { @MainActor in await joined() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didLeaveChannel channelUUID: UUID,
                                    reason: PTChannelLeaveReason) {
        Task { @MainActor in await left(reason) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToJoinChannel channelUUID: UUID,
                                    error: any Error) {
        Task { @MainActor in
            isOn = false
            note("activation refusée : \(error.localizedDescription)")
            model.notice = "Impossible d'activer l'écoute automatique. Une autre app l'utilise peut-être déjà."
        }
    }

    // Jamais appelées en mode écoute seule.
    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didBeginTransmittingFrom source: PTChannelTransmitRequestSource) {}
    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didEndTransmittingFrom source: PTChannelTransmitRequestSource) {}
}
