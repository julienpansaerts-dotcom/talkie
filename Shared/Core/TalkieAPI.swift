import Foundation

protocol TalkieAPI: Sendable {
    func register(name: String, emoji: String, publicKey: Data) async throws -> Registration
    func state(token: String) async throws -> TalkieState
    func update(name: String?, emoji: String?, available: Bool?, token: String) async throws
    func deleteAccount(token: String) async throws
    /// `voice` : l'appareil veut la voix elle-même comme son de notification.
    func registerDevice(pushToken: String, topic: String, sandbox: Bool, voice: Bool, token: String) async throws
    func invite(code: String, token: String) async throws -> TalkieState
    func accept(friendID: String, token: String) async throws -> TalkieState
    func remove(friendID: String, token: String) async throws -> TalkieState
    /// Arrête l'écoute automatique de l'iPhone.
    func unregisterTalk(token: String) async throws
    /// Le premier morceau (index 0) crée le message.
    func send(_ chunk: VoiceChunk, message id: String, to: String, token: String) async throws
    /// Attend jusqu'à `wait` secondes qu'un message arrive.
    func messages(after: Int, wait: Int, token: String) async throws -> [InboxMessage]
    /// Les morceaux qui suivent `after` ; attend jusqu'à `wait` secondes qu'il y en ait.
    func chunks(message id: String, after: Int, wait: Int, token: String) async throws -> [VoiceChunk]
    func markPlayed(id: String, token: String) async throws
    func deleteMessage(id: String, token: String) async throws
}

struct Registration: Codable, Equatable, Sendable {
    var id: String
    var code: String
    var token: String
}

struct APIError: LocalizedError, Equatable {
    var code: String

    var errorDescription: String? {
        switch code {
        case "unknown_code": "Aucun compte ne correspond à ce code."
        case "own_code": "C'est ton propre code 🙂"
        case "unavailable": "Cette personne n'est pas disponible."
        case "not_friends": "Vous n'êtes pas (ou plus) connectés."
        case "too_many_pending": "Trop de messages en attente d'écoute."
        case "audio_too_long": "Message trop long."
        case "too_many_friends": "Tu as atteint le nombre maximal d'amis."
        case "too_many_signups": "Trop d'inscriptions aujourd'hui, réessaie demain."
        case "invalid_name": "Ce prénom n'est pas valide."
        case "gone": "Ce message n'existe plus."
        case "no_invitation": "Cette invitation n'existe plus."
        default: "Le serveur a eu un problème, réessaie."
        }
    }
}

struct LiveAPI: TalkieAPI {
    let baseURL: URL
    var session: URLSession = .shared

    private struct Empty: Codable {}
    private struct Failure: Codable { var error: String }
    private struct Inbox: Codable { var messages: [InboxMessage] }
    private struct Chunks: Codable { var chunks: [VoiceChunk] }

    func register(name: String, emoji: String, publicKey: Data) async throws -> Registration {
        struct Body: Encodable { var name, emoji: String; var publicKey: Data }
        return try await call("POST", "register", token: nil,
                              body: Body(name: name, emoji: emoji, publicKey: publicKey))
    }

    func state(token: String) async throws -> TalkieState {
        try await call("GET", "state", token: token)
    }

    func update(name: String?, emoji: String?, available: Bool?, token: String) async throws {
        struct Body: Encodable { var name, emoji: String?; var available: Bool? }
        let _: Empty = try await call("PATCH", "me", token: token,
                                      body: Body(name: name, emoji: emoji, available: available))
    }

    func deleteAccount(token: String) async throws {
        let _: Empty = try await call("DELETE", "me", token: token)
    }

    func registerDevice(pushToken: String, topic: String, sandbox: Bool, voice: Bool, token: String) async throws {
        struct Body: Encodable { var token, topic: String; var sandbox, voice: Bool }
        let _: Empty = try await call("POST", "devices", token: token,
                                      body: Body(token: pushToken, topic: topic, sandbox: sandbox, voice: voice))
    }

    func invite(code: String, token: String) async throws -> TalkieState {
        try await call("POST", "friends", token: token, body: ["code": code])
    }

    func accept(friendID: String, token: String) async throws -> TalkieState {
        try await call("POST", "friends/\(friendID)", token: token, body: Empty())
    }

    func remove(friendID: String, token: String) async throws -> TalkieState {
        try await call("DELETE", "friends/\(friendID)", token: token)
    }

    func unregisterTalk(token: String) async throws {
        let _: Empty = try await call("DELETE", "devices/talk", token: token)
    }

    func send(_ chunk: VoiceChunk, message id: String, to: String, token: String) async throws {
        struct Body: Encodable { var id, to: String; var index: Int; var audio: Data; var last: Bool }
        let body = Body(id: id, to: to, index: chunk.index, audio: chunk.audio, last: chunk.last)
        let _: Empty = try await call("POST", "messages", token: token, body: body, timeout: 8)
    }

    func messages(after: Int, wait: Int, token: String) async throws -> [InboxMessage] {
        let inbox: Inbox = try await poll("messages", after, wait, token)
        return inbox.messages
    }

    func chunks(message id: String, after: Int, wait: Int, token: String) async throws -> [VoiceChunk] {
        let result: Chunks = try await poll("messages/\(id)", after, wait, token)
        return result.chunks
    }

    private func poll<Output: Decodable>(_ path: String, _ after: Int, _ wait: Int, _ token: String) async throws -> Output {
        let query = [URLQueryItem(name: "after", value: "\(after)"), URLQueryItem(name: "wait", value: "\(wait)")]
        return try await call("GET", path, token: token, query: query, timeout: Double(wait) + 15)
    }

    func markPlayed(id: String, token: String) async throws {
        let _: Empty = try await call("PATCH", "messages/\(id)", token: token, body: Empty())
    }

    func deleteMessage(id: String, token: String) async throws {
        let _: Empty = try await call("DELETE", "messages/\(id)", token: token)
    }

    private func call<Output: Decodable>(
        _ method: String, _ path: String, token: String?, query: [URLQueryItem] = [],
        body: (any Encodable)? = nil, timeout: TimeInterval = 15
    ) async throws -> Output {
        var url = baseURL.appendingPathComponent(path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        if let token { request.setValue(token, forHTTPHeaderField: "x-talkie-token") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw APIError(code: failure?.error ?? "server_error")
        }
        return try JSONDecoder().decode(Output.self, from: data)
    }
}
