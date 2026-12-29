import Foundation

/// Ce qui prouve qui je suis. Gardé dans le trousseau, partagé avec la montre.
struct Identity: Codable, Equatable, Sendable {
    var id: String
    var code: String
    var token: String
    var privateKey: Data
}

struct Me: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var emoji: String
    var code: String
    var available: Bool

    /// « ABCD-EFGH » : plus facile à dicter.
    static func format(code: String) -> String {
        code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code
    }
}

struct Friend: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case friend, invited, incoming
    }

    var id: String
    var name: String
    var emoji: String
    var publicKey: Data
    var status: Status
    var available: Bool
}

struct TalkieState: Codable, Equatable, Sendable {
    var me: Me
    var friends: [Friend]
}

/// Message reçu, ou en train d'être dit. La voix se télécharge à part, au fur et à mesure.
struct InboxMessage: Codable, Equatable, Identifiable, Sendable {
    var seq: Int
    var id: String
    var from: String
    /// Déjà joué tout seul par un iPhone verrouillé.
    var played: Bool
    /// Âge en secondes au moment de la réception, mesuré par le serveur.
    var age: Double
}

/// Un morceau de voix, chiffré.
struct VoiceChunk: Codable, Equatable, Sendable {
    var index: Int
    var audio: Data
    var last: Bool
}
