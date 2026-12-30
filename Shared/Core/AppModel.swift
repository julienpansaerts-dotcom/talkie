import Foundation
import Observation

/// Micro et haut-parleur. Un protocole, pour tester `AppModel` sans matériel.
protocol VoiceDevice: Sendable {
    func requestPermission() async -> Bool
    /// Les échantillons (16 kHz mono) au fur et à mesure, jusqu'à `stopRecording()`.
    func startRecording() async throws -> AsyncStream<[Int16]>
    func stopRecording() async
    /// Joue les échantillons dès qu'ils arrivent, et rend la main quand tout est joué ou interrompu.
    /// `systemSession` : c'est PushToTalk qui a ouvert le haut-parleur.
    func play(_ voice: AsyncStream<[Int16]>, systemSession: Bool) async throws
    func stopPlaying() async
}

enum Feedback: Sendable {
    case startTalking, stopTalking, incoming, failure
}

@MainActor
@Observable
final class AppModel {
    enum Activity: Equatable {
        case idle
        /// Le micro se prépare : il ne faut pas encore parler.
        case preparing(String)
        case recording(String, since: Date)
        case playing(String)

        var friendID: String? {
            switch self {
            case .idle: nil
            case .preparing(let id), .recording(let id, _), .playing(let id): id
            }
        }
    }

    /// Voix restée sur l'appareil faute de réseau.
    struct Unsent: Equatable {
        var to: String
        var samples: [Int16]
    }

    private struct PushRegistration: Equatable {
        var token: String
        var sandbox: Bool
        var voice: Bool
    }

    static let maxDuration: TimeInterval = 60
    /// Rien ne part avant : un appui accidentel ne dérange personne.
    static let minDuration: TimeInterval = 0.4
    /// Au-delà, un message ne se lance plus tout seul : il attend qu'on ouvre la conversation.
    static let autoplayAge: TimeInterval = 10 * 60

    private(set) var identity: Identity?
    private(set) var me: Me?
    private(set) var friends: [Friend] = []
    private(set) var hasLoaded = false
    private(set) var isOffline = false
    private(set) var activity: Activity = .idle
    private(set) var unsent: Unsent?
    private(set) var waiting: [InboxMessage] = []
    /// Dernier message écouté de chaque ami, pour pouvoir le réécouter.
    private(set) var lastHeard: [String: [Int16]] = [:]
    /// Texte d'erreur à montrer brièvement.
    var notice: String?
    /// Conversation affichée.
    var openFriendID: String? {
        didSet { playWaiting() }
    }

    /// Prévient la montre et le trousseau.
    @ObservationIgnored var onIdentityChange: (Identity?) -> Void = { _ in }
    @ObservationIgnored var feedback: (Feedback) -> Void = { _ in }
    /// Message reçu app hors écran : joué, ou refusé par le haut-parleur. Sert au diagnostic.
    @ObservationIgnored var onStandbyMessage: (_ error: Error?) -> Void = { _ in }
    /// Le serveur connaît (ou non) cet appareil. Sert au diagnostic.
    @ObservationIgnored var onPushRegistered: (_ topic: String, _ error: Error?) -> Void = { _, _ in }

    @ObservationIgnored private let api: any TalkieAPI
    @ObservationIgnored private let voice: any VoiceDevice
    @ObservationIgnored private var cursor = 0
    /// L'app écoute : elle est à l'écran, ou la montre reste à l'écoute poignet baissé.
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var isStandby = false
    /// Messages que le haut-parleur a refusés : on réessaie quand l'app revient à l'écran.
    @ObservationIgnored private var refused: Set<String> = []
    @ObservationIgnored private var isPressed = false
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var pushRegistrations: [String: PushRegistration] = [:]
    @ObservationIgnored private var registerTasks: [String: Task<Void, Never>] = [:]
    /// Messages déjà pris en charge par cet appareil.
    @ObservationIgnored private var handled: Set<String> = []

    init(api: any TalkieAPI, voice: any VoiceDevice, identity: Identity?) {
        self.api = api
        self.voice = voice
        self.identity = identity
    }

    // MARK: Compte

    func signUp(name: String, emoji: String) async -> Bool {
        await attempt {
            let privateKey = VoiceCrypto.newPrivateKey()
            let result = try await self.api.register(name: name, emoji: emoji,
                                                     publicKey: VoiceCrypto.publicKey(for: privateKey))
            let identity = Identity(id: result.id, code: result.code, token: result.token, privateKey: privateKey)
            self.adopt(identity)
            self.onIdentityChange(identity)
        }
    }

    /// Prend l'identité reçue de l'iPhone (ou `nil` : compte supprimé).
    func adopt(_ identity: Identity?) {
        guard identity != self.identity else { return }
        stopLoops()
        self.identity = identity
        me = nil
        friends = []
        waiting = []
        lastHeard = [:]
        unsent = nil
        openFriendID = nil
        hasLoaded = false
        cursor = 0
        startLoops()
        pushRegistrations.keys.forEach(registerPush)
    }

    func deleteAccount() async {
        guard let token = identity?.token else { return }
        let done = await attempt { try await self.api.deleteAccount(token: token) }
        if done { forget() }
    }

    private func forget() {
        adopt(nil)
        onIdentityChange(nil)
    }

    func update(name: String? = nil, emoji: String? = nil, available: Bool? = nil) async {
        guard let token = identity?.token, let before = me else { return }
        me?.name = name ?? before.name
        me?.emoji = emoji ?? before.emoji
        me?.available = available ?? before.available
        let done = await attempt {
            try await self.api.update(name: name, emoji: emoji, available: available, token: token)
        }
        if !done { me = before }
    }

    func pushToken(_ token: String, topic: String, sandbox: Bool, voice: Bool) {
        pushRegistrations[topic] = PushRegistration(token: token, sandbox: sandbox, voice: voice)
        registerPush(topic)
    }

    /// Demande (ou non) la voix elle-même comme son de notification.
    func setVoiceNotifications(_ voice: Bool, topic: String) {
        guard let push = pushRegistrations[topic], push.voice != voice else { return }
        pushRegistrations[topic]?.voice = voice
        registerPush(topic)
    }

    /// L'écoute automatique de l'iPhone vient d'être coupée.
    func forgetTalkToken(topic: String) async {
        pushRegistrations[topic] = nil
        guard let token = identity?.token else { return }
        try? await api.unregisterTalk(token: token)
    }

    private func registerPush(_ topic: String) {
        guard let push = pushRegistrations[topic], let token = identity?.token else { return }
        // L'un après l'autre : le dernier choix doit être le dernier reçu par le serveur.
        let previous = registerTasks[topic]
        previous?.cancel()
        registerTasks[topic] = Task {
            await previous?.value
            for delay in [0, 5, 30] {
                try? await Task.sleep(for: .seconds(delay))
                guard identity?.token == token, pushRegistrations[topic] == push else { return }
                do {
                    try await api.registerDevice(pushToken: push.token, topic: topic, sandbox: push.sandbox,
                                                 voice: push.voice, token: token)
                    onPushRegistered(topic, nil)
                    return
                } catch {
                    onPushRegistered(topic, error)
                }
            }
        }
    }

    // MARK: Amis

    func friend(_ id: String?) -> Friend? { friends.first { $0.id == id } }

    func waitingCount(from id: String) -> Int { waiting.count { $0.from == id } }

    func invite(code: String) async -> Bool {
        await changeFriends { try await self.api.invite(code: code, token: $0) }
    }

    func accept(_ friend: Friend) async {
        _ = await changeFriends { try await self.api.accept(friendID: friend.id, token: $0) }
    }

    func remove(_ friend: Friend) async {
        let done = await changeFriends { try await self.api.remove(friendID: friend.id, token: $0) }
        guard done else { return }
        waiting.removeAll { $0.from == friend.id }
        lastHeard[friend.id] = nil
        if openFriendID == friend.id { openFriendID = nil }
    }

    private func changeFriends(_ change: @escaping (String) async throws -> TalkieState) async -> Bool {
        guard let token = identity?.token else { return false }
        return await attempt { self.apply(try await change(token), for: token) }
    }

    private func attempt(_ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch {
            show(error)
            return false
        }
    }

    private func show(_ error: Error) {
        notice = (error as? APIError)?.localizedDescription ?? "Pas de connexion. Réessaie dans un instant."
        feedback(.failure)
    }

    func refresh() async {
        guard let token = identity?.token else { return }
        do {
            apply(try await api.state(token: token), for: token)
        } catch {
            handleBackgroundError(error, token: token)
        }
    }

    private func apply(_ state: TalkieState, for token: String) {
        guard identity?.token == token else { return }
        // Évite de redessiner l'écran quand rien n'a changé.
        if me != state.me { me = state.me }
        if friends != state.friends { friends = state.friends }
        hasLoaded = true
        if isOffline { isOffline = false }
    }

    private func handleBackgroundError(_ error: Error, token: String) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        guard identity?.token == token else { return }
        if (error as? APIError)?.code == "unauthorized" {
            forget() // compte supprimé depuis un autre appareil
        } else if !isOffline {
            isOffline = true
        }
    }

    // MARK: Réception

    /// L'app est à l'écran (ou non).
    func setActive(_ active: Bool) {
        let returns = active && !isOnScreen && isActive
        isOnScreen = active
        if active { refused = [] } else { pressEnded() }
        updateListening()
        if returns { Task { await refresh() } }
        playWaiting()
    }

    /// La montre reste (ou non) à l'écoute poignet baissé.
    func setStandby(_ standby: Bool) {
        isStandby = standby
        updateListening()
    }

    private func updateListening() {
        let active = isOnScreen || isStandby
        guard active != isActive else { return }
        isActive = active
        if active {
            startLoops()
            playWaiting()
        } else {
            stopLoops()
        }
    }

    private func startLoops() {
        guard isActive, loops.isEmpty, let token = identity?.token else { return }
        loops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    // Poignet baissé, personne ne regarde la liste : on ménage la batterie.
                    try? await Task.sleep(for: .seconds(self?.isOnScreen == false ? 60 : 10))
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard await self?.receive(token: token) == false else { continue }
                    try? await Task.sleep(for: .seconds(3))
                }
            },
        ]
    }

    private func stopLoops() {
        loops.forEach { $0.cancel() }
        loops = []
    }

    private func receive(token: String) async -> Bool {
        do {
            let messages = try await api.messages(after: cursor, wait: 20, token: token)
            guard identity?.token == token, !Task.isCancelled else { return true }
            for message in messages {
                cursor = max(cursor, message.seq)
                if !handled.contains(message.id), !waiting.contains(where: { $0.id == message.id }) {
                    waiting.append(message)
                }
            }
            if isOffline { isOffline = false }
            playWaiting()
            return true
        } catch {
            handleBackgroundError(error, token: token)
            return false
        }
    }

    private func playWaiting() {
        guard playTask == nil, isActive, activity == .idle, nextToPlay != nil else { return }
        playTask = Task {
            while isActive, activity == .idle, let message = nextToPlay {
                await play(message)
            }
            playTask = nil
        }
    }

    private var nextToPlay: InboxMessage? {
        waiting.first { !refused.contains($0.id) && (($0.age < Self.autoplayAge && !$0.played) || $0.from == openFriendID) }
    }

    private func play(_ message: InboxMessage) async {
        guard let token = identity?.token else { return }
        // Réserve le haut-parleur tout de suite, avant tout appel réseau.
        activity = .playing(message.from)
        waiting.removeAll { $0.id == message.id }
        guard handled.insert(message.id).inserted else {
            activity = .idle
            return
        }
        let wasOnScreen = isOnScreen
        var failure: Error?
        if friend(message.from) == nil { await refresh() }
        if let friend = friend(message.from) {
            if openFriendID == nil { openFriendID = friend.id } // pour répondre aussitôt
            if activity == .playing(friend.id) {
                feedback(.incoming)
                failure = await listen(to: message.id, from: friend, systemSession: false)
                if !wasOnScreen { onStandbyMessage(failure) }
            }
        }
        if activity == .playing(message.from) { activity = .idle }
        if failure != nil { // rien n'a été entendu : on garde le message
            handled.remove(message.id)
            refused.insert(message.id)
            waiting.append(message)
            return
        }
        Task { [api] in try? await api.deleteMessage(id: message.id, token: token) }
    }

    enum PushOutcome: String {
        case played = "message joué"
        case alreadyHandled = "message déjà joué"
        case busy = "app occupée"
        case noAccount = "compte ou ami introuvable"
        case noSpeaker = "haut-parleur refusé par le système"
    }

    /// Message annoncé par PushToTalk, app fermée ou iPhone verrouillé. `speaker` attend
    /// que le système ouvre le haut-parleur ; faux s'il ne l'a pas fait.
    func playFromPush(messageID: String, from friendID: String, speaker: () async -> Bool) async -> PushOutcome {
        // L'app a pu être figée en pleine lecture : on lui laisse le temps de finir.
        for _ in 0..<80 where activity != .idle { try? await Task.sleep(for: .milliseconds(100)) }
        guard !handled.contains(messageID) else { return .alreadyHandled }
        guard activity == .idle else { return .busy }
        guard let token = identity?.token else { return .noAccount }
        activity = .playing(friendID)
        defer { if activity == .playing(friendID) { backToIdle() } }
        if friend(friendID) == nil { await refresh() }
        guard let friend = friend(friendID) else { return .noAccount }
        guard await speaker() else { return .noSpeaker }
        guard handled.insert(messageID).inserted else { return .alreadyHandled }
        waiting.removeAll { $0.id == messageID }
        await listen(to: messageID, from: friend, systemSession: true)
        // Pas effacé : si personne n'était à côté de l'iPhone, on peut encore l'écouter sur la montre.
        try? await api.markPlayed(id: messageID, token: token)
        return .played
    }

    /// Télécharge et joue en même temps : on entend le début pendant que l'autre parle encore.
    /// Renvoie l'erreur du haut-parleur, s'il n'a pas pu s'ouvrir.
    @discardableResult
    private func listen(to id: String, from friend: Friend, systemSession: Bool) async -> Error? {
        let (stream, continuation) = AsyncStream.makeStream(of: [Int16].self)
        let download = Task {
            let complete = await receive(id, from: friend) { continuation.yield($0) }
            continuation.finish()
            return complete
        }
        do {
            try await voice.play(stream, systemSession: systemSession)
        } catch {
            download.cancel()
            notice = "Le haut-parleur n'est pas disponible."
            return error
        }
        // Interrompu pour répondre : inutile de télécharger la suite.
        if activity != .playing(friend.id) { download.cancel() }
        if await !download.value, lastHeard[friend.id] == nil { notice = "Message de \(friend.name) interrompu." }
        return nil
    }

    private func receive(_ id: String, from friend: Friend, yield: ([Int16]) -> Void) async -> Bool {
        guard let identity else { return false }
        var heard: [Int16] = []
        defer { if !heard.isEmpty { lastHeard[friend.id] = heard } }
        var index = -1
        var failures = 0
        while !Task.isCancelled, failures < 3 {
            do {
                // Dix secondes sans rien : l'autre a perdu le réseau.
                let chunks = try await api.chunks(message: id, after: index, wait: 10, token: identity.token)
                guard !chunks.isEmpty else { return false }
                failures = 0
                for chunk in chunks {
                    guard chunk.index == index + 1 else { break } // le trou sera redemandé
                    let context = VoiceCrypto.Context(id: id, from: friend.id, to: identity.id,
                                                      index: chunk.index, last: chunk.last)
                    guard let data = try? VoiceCrypto.open(chunk.audio, context, myPrivateKey: identity.privateKey,
                                                           theirPublicKey: friend.publicKey) else { return false }
                    let samples = VoiceCodec.decode(data)
                    heard += samples
                    yield(samples)
                    index = chunk.index
                    if chunk.last { return true }
                }
            } catch is APIError {
                return false
            } catch {
                failures += 1
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return false
    }

    func replay(_ friend: Friend) {
        guard activity == .idle, let samples = lastHeard[friend.id] else { return }
        activity = .playing(friend.id)
        Task {
            try? await voice.play(AsyncStream { $0.yield(samples); $0.finish() }, systemSession: false)
            if activity == .playing(friend.id) { backToIdle() }
        }
    }

    // MARK: Parler

    func pressBegan(_ friend: Friend) {
        guard !isPressed else { return }
        switch activity {
        case .preparing, .recording: return
        case .idle, .playing: break
        }
        guard friend.available else {
            notice = "\(friend.name) n'est pas disponible."
            return
        }
        isPressed = true
        activity = .preparing(friend.id) // coupe la lecture en cours
        Task { await startRecording(friend) }
    }

    func pressEnded() {
        isPressed = false
        guard case .recording = activity else { return }
        Task { await finishRecording() }
    }

    private func startRecording(_ friend: Friend) async {
        await voice.stopPlaying()
        guard await voice.requestPermission() else {
            notice = "Autorise le micro dans Réglages pour parler."
            return backToIdle()
        }
        guard isPressed else { return backToIdle() }
        let stream: AsyncStream<[Int16]>
        do {
            stream = try await voice.startRecording()
        } catch {
            notice = "Le micro n'est pas disponible."
            feedback(.failure)
            return backToIdle()
        }
        guard isPressed else {
            await voice.stopRecording()
            return backToIdle()
        }
        activity = .recording(friend.id, since: .now)
        feedback(.startTalking)
        limitTask = Task {
            try? await Task.sleep(for: .seconds(Self.maxDuration))
            if !Task.isCancelled { await finishRecording() }
        }
        Task { await transmit(stream, to: friend) }
    }

    private func backToIdle() {
        activity = .idle
        playWaiting()
    }

    private func finishRecording() async {
        guard case .recording(let friendID, _) = activity else { return }
        activity = .preparing(friendID) // empêche de reparler pendant l'arrêt du micro
        limitTask?.cancel()
        await voice.stopRecording()
        feedback(.stopTalking)
        backToIdle()
    }

    /// Ce que le micro a déjà donné.
    private final class Recording {
        var samples: [Int16] = []
        var isFinished = false
    }

    /// Envoie la voix pendant qu'on parle. Un morceau part dès que le précédent est arrivé :
    /// petits morceaux si le réseau est rapide, plus gros s'il est lent.
    private func transmit(_ stream: AsyncStream<[Int16]>, to friend: Friend) async {
        let recording = Recording()
        Task {
            for await samples in stream { recording.samples += samples }
            recording.isFinished = true
        }
        let minimum = Int(Self.minDuration * Double(VoiceCodec.sampleRate))
        while recording.samples.count < minimum {
            if recording.isFinished {
                notice = "Garde le bouton appuyé pour parler."
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        await send(recording, to: friend)
    }

    private func send(_ recording: Recording, to friend: Friend) async {
        guard let identity else { return }
        let id = UUID().uuidString.lowercased()
        let largest = 5 * VoiceCodec.sampleRate
        var encoder = VoiceCodec.Encoder()
        var sent = 0
        var index = 0
        while true {
            let ready = recording.samples.count - sent
            guard ready >= VoiceCodec.sampleRate / 5 || recording.isFinished else {
                try? await Task.sleep(for: .milliseconds(20))
                continue
            }
            let count = min(ready, largest)
            let last = recording.isFinished && count == ready
            // Un dernier morceau vide sert juste à dire « terminé ».
            let part = count > 0 ? Array(recording.samples[sent..<sent + count]) : [0]
            do {
                let context = VoiceCrypto.Context(id: id, from: identity.id, to: friend.id, index: index, last: last)
                let audio = try VoiceCrypto.seal(encoder.encode(part), context, myPrivateKey: identity.privateKey,
                                                 theirPublicKey: friend.publicKey)
                try await sendWithRetry(VoiceChunk(index: index, audio: audio, last: last), id, friend.id, identity.token)
            } catch {
                await interrupted(recording, friend, error)
                return
            }
            if last { return }
            sent += count
            index += 1
        }
    }

    private func sendWithRetry(_ chunk: VoiceChunk, _ id: String, _ to: String, _ token: String) async throws {
        var attempt = 0
        while true {
            do {
                return try await api.send(chunk, message: id, to: to, token: token)
            } catch {
                attempt += 1
                // Un refus clair du serveur ne changera pas en réessayant.
                if let refusal = error as? APIError, refusal.code != "server_error" { throw error }
                if attempt == 4 { throw error }
                try? await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }
    }

    private func interrupted(_ recording: Recording, _ friend: Friend, _ error: Error) async {
        // Déjà effacé côté serveur : l'autre a coupé pour répondre, ou s'est retiré.
        let refused = (error as? APIError).map { $0.code != "server_error" } ?? false
        if refused, activity.friendID == friend.id {
            isPressed = false
            await finishRecording() // inutile de parler dans le vide
        }
        if !refused {
            while !recording.isFinished { try? await Task.sleep(for: .milliseconds(100)) }
            unsent = Unsent(to: friend.id, samples: recording.samples)
        }
        if (error as? APIError)?.code != "gone" { show(error) }
    }

    func resend() {
        guard let unsent, let friend = friend(unsent.to) else { return }
        self.unsent = nil
        let recording = Recording()
        recording.samples = unsent.samples
        recording.isFinished = true
        Task { await send(recording, to: friend) }
    }
}
