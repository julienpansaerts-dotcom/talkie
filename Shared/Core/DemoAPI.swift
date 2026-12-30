import Foundation

/// Serveur factice : sert à essayer l'app sans serveur (argument `-demo`, ou serveur non configuré).
/// Les amis de démo répètent ce qu'on leur dit.
actor DemoAPI: TalkieAPI {
    private var me = Me(id: "demo-me", name: "Moi", emoji: "🦊", code: "DEMKTALK", available: true)
    private var myPublicKey = Data()
    private let friendPrivateKey = VoiceCrypto.newPrivateKey()
    private var friends: [Friend] = []
    private var inbox: [InboxMessage] = []
    private var voices: [String: [VoiceChunk]] = [:]
    private var seq = 0

    init() {
        let publicKey = (try? VoiceCrypto.publicKey(for: friendPrivateKey)) ?? Data()
        friends = [
            Friend(id: "demo-lea", name: "Léa", emoji: "🌸", publicKey: publicKey, status: .friend, available: true),
            Friend(id: "demo-max", name: "Max", emoji: "🚀", publicKey: publicKey, status: .friend, available: true),
            Friend(id: "demo-mamie", name: "Mamie", emoji: "🧶", publicKey: publicKey, status: .friend, available: false),
            Friend(id: "demo-zoe", name: "Zoé", emoji: "🐼", publicKey: publicKey, status: .incoming, available: false),
        ]
    }

    func register(name: String, emoji: String, publicKey: Data) -> Registration {
        me.name = name
        me.emoji = emoji
        myPublicKey = publicKey
        return Registration(id: me.id, code: me.code, token: "demo")
    }

    func state(token: String) -> TalkieState { TalkieState(me: me, friends: friends) }

    func update(name: String?, emoji: String?, available: Bool?, token: String) {
        me.name = name ?? me.name
        me.emoji = emoji ?? me.emoji
        me.available = available ?? me.available
    }

    func deleteAccount(token: String) {}
    func registerDevice(pushToken: String, topic: String, sandbox: Bool, voice: Bool, token: String) {}

    func invite(code: String, token: String) throws -> TalkieState { throw APIError(code: "unknown_code") }

    func accept(friendID: String, token: String) -> TalkieState {
        if let index = friends.firstIndex(where: { $0.id == friendID }) {
            friends[index].status = .friend
            friends[index].available = true
        }
        return state(token: token)
    }

    func remove(friendID: String, token: String) -> TalkieState {
        friends.removeAll { $0.id == friendID }
        return state(token: token)
    }

    func unregisterTalk(token: String) {}

    /// L'ami répète le message, une fois qu'il est complet.
    func send(_ chunk: VoiceChunk, message id: String, to: String, token: String) throws {
        let heard = VoiceCrypto.Context(id: id, from: me.id, to: to, index: chunk.index, last: chunk.last)
        let audio = try VoiceCrypto.open(chunk.audio, heard, myPrivateKey: friendPrivateKey, theirPublicKey: myPublicKey)
        let echoID = "echo-\(id)"
        let echo = VoiceCrypto.Context(id: echoID, from: to, to: me.id, index: chunk.index, last: chunk.last)
        voices[echoID, default: []].append(VoiceChunk(
            index: chunk.index,
            audio: try VoiceCrypto.seal(audio, echo, myPrivateKey: friendPrivateKey, theirPublicKey: myPublicKey),
            last: chunk.last
        ))
        guard chunk.last else { return }
        seq += 1
        inbox.append(InboxMessage(seq: seq, id: echoID, from: to, played: false, age: 0))
    }

    func messages(after: Int, wait: Int, token: String) async throws -> [InboxMessage] {
        try await Task.sleep(for: .milliseconds(500))
        return inbox.filter { $0.seq > after }
    }

    func chunks(message id: String, after: Int, wait: Int, token: String) -> [VoiceChunk] {
        voices[id, default: []].filter { $0.index > after }
    }

    func markPlayed(id: String, token: String) {}

    func deleteMessage(id: String, token: String) {
        inbox.removeAll { $0.id == id }
        voices[id] = nil
    }
}
