import AVFAudio
import Observation
import PushToTalk

/// Écoute automatique : la voix sort de l'iPhone toute seule, même verrouillé ou app fermée.
/// C'est le système PushToTalk d'Apple, qui n'existe que sur iPhone et iPad.
@MainActor
@Observable
final class AutoListen: NSObject {
    static let shared = AutoListen()

    private(set) var isOn = false
    @ObservationIgnored private var manager: PTChannelManager?
    @ObservationIgnored private var hasSpeaker = false
    @ObservationIgnored private var model: AppModel { Services.shared.model }

    nonisolated private static let channel = UUID(uuidString: "7A1C1E00-7A1C-4E1E-9A1C-0E7A1C1E0001")!
    nonisolated private static var descriptor: PTChannelDescriptor { PTChannelDescriptor(name: "Talkie", image: nil) }
    private static var topic: String { "\(Bundle.main.bundleIdentifier ?? "").voip-ptt" }

    /// Dès le lancement : c'est aussi ainsi que le système réveille l'app pour un message.
    func start() async {
        do {
            let manager = try await PTChannelManager.channelManager(delegate: self, restorationDelegate: self)
            self.manager = manager
            isOn = manager.activeChannelUUID != nil
        } catch {
            print("PushToTalk : \(error)")
        }
    }

    /// Apple exige que ce soit un geste de l'utilisateur, app ouverte.
    func set(_ on: Bool) {
        guard let manager else {
            model.notice = "L'écoute automatique n'est pas disponible sur cet iPhone."
            return
        }
        if on {
            manager.requestJoinChannel(channelUUID: Self.channel, descriptor: Self.descriptor)
        } else {
            manager.leaveChannel(channelUUID: Self.channel)
        }
    }

    private func joined() async {
        isOn = true
        // On répond avec le bouton de l'app, pas depuis l'écran verrouillé.
        try? await manager?.setTransmissionMode(.listenOnly, channelUUID: Self.channel)
    }

    private func left() async {
        isOn = false
        await model.forgetTalkToken(topic: Self.topic)
    }

    private func play(messageID: String, from friendID: String) async {
        await model.playFromPush(messageID: messageID, from: friendID) {
            for _ in 0..<50 where !hasSpeaker { try? await Task.sleep(for: .milliseconds(100)) }
            return hasSpeaker
        }
        try? await manager?.setActiveRemoteParticipant(nil, channelUUID: Self.channel)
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
        Task { @MainActor in await play(messageID: messageID, from: friendID) }
        return .activeRemoteParticipant(PTParticipant(name: name, image: nil))
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in hasSpeaker = true }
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
        Task { @MainActor in await left() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToJoinChannel channelUUID: UUID,
                                    error: any Error) {
        Task { @MainActor in
            isOn = false
            model.notice = "Impossible d'activer l'écoute automatique. Une autre app l'utilise peut-être déjà."
        }
    }

    // Jamais appelées en mode écoute seule.
    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didBeginTransmittingFrom source: PTChannelTransmitRequestSource) {}
    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didEndTransmittingFrom source: PTChannelTransmitRequestSource) {}
}
