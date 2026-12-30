import UserNotifications

/// Tourne même app fermée : remplace le son de la notification par la voix du proche.
/// Au moindre problème, la notification habituelle s'affiche avec le son habituel.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var original = UNNotificationContent()
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        deliver = contentHandler
        original = request.content
        work = Task {
            do {
                finish(with: try await voiceContent(for: request.content))
            } catch {
                AppGroup.note("voix non jouée : \(error.localizedDescription)")
                finish(with: request.content)
            }
        }
    }

    /// iOS accorde environ 30 secondes.
    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        AppGroup.note("voix non jouée : réseau trop lent")
        finish(with: original)
    }

    private func finish(with content: UNNotificationContent) {
        lock.lock()
        let deliver = deliver
        self.deliver = nil
        lock.unlock()
        deliver?(content)
    }

    private func voiceContent(for content: UNNotificationContent) async throws -> UNNotificationContent {
        guard let id = content.userInfo["messageId"] as? String, let from = content.userInfo["from"] as? String,
              let host = Bundle.main.object(forInfoDictionaryKey: "TalkieAPIHost") as? String,
              let url = URL(string: "https://\(host)/functions/v1/talkie"),
              let result = content.mutableCopy() as? UNMutableNotificationContent
        else { throw Failure(errorDescription: "notification incomplète") }
        guard let identity = IdentityKeychain().load() else { throw Failure(errorDescription: "compte illisible") }
        let api = LiveAPI(baseURL: url)
        let note = try await VoiceNote.fetch(id: id, from: from, identity: identity, api: api)
        let name = try AppGroup.save(sound: note.wav)
        result.sound = UNNotificationSound(named: UNNotificationSoundName(name))
        result.body = note.isCut ? "🎙️ Message vocal — touche pour écouter la suite" : "🎙️ Message vocal — touche pour réécouter"
        // Pas effacé : en silencieux, personne n'a rien entendu.
        if !note.isCut { try? await api.markPlayed(id: id, token: identity.token) }
        AppGroup.note("voix prête (\(note.samples.count / VoiceCodec.sampleRate) s)")
        return result
    }

    private struct Failure: LocalizedError { var errorDescription: String? }
}
