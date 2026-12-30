import Foundation

/// Message vocal transformé en son de notification. Sert au module qui tourne app fermée.
struct VoiceNote: Equatable, Sendable {
    /// Apple remplace tout son de 30 secondes ou plus par le son habituel.
    static let maxDuration: TimeInterval = 29

    var samples: [Int16]
    /// Vrai s'il reste une suite à écouter dans l'app.
    var isCut: Bool

    /// Télécharge et déchiffre un message déjà complet sur le serveur.
    static func fetch(id: String, from friendID: String, identity: Identity, api: any TalkieAPI) async throws -> VoiceNote {
        let friends = try await api.state(token: identity.token).friends
        guard let friend = friends.first(where: { $0.id == friendID && $0.status == .friend }) else {
            throw APIError(code: "not_friends")
        }
        let limit = Int(maxDuration * Double(VoiceCodec.sampleRate))
        var samples: [Int16] = []
        var index = -1
        while true {
            let chunks = try await api.chunks(message: id, after: index, wait: 5, token: identity.token)
            guard chunks.first?.index == index + 1 else { throw APIError(code: "gone") }
            for chunk in chunks {
                guard chunk.index == index + 1 else { break } // le trou sera redemandé
                let context = VoiceCrypto.Context(id: id, from: friend.id, to: identity.id,
                                                  index: chunk.index, last: chunk.last)
                samples += VoiceCodec.decode(try VoiceCrypto.open(
                    chunk.audio, context, myPrivateKey: identity.privateKey, theirPublicKey: friend.publicKey
                ))
                index = chunk.index
                if samples.count > limit { return VoiceNote(samples: Array(samples[..<limit]), isCut: true) }
                if chunk.last { return VoiceNote(samples: samples, isCut: false) }
            }
        }
    }

    /// Fichier WAV : 16 bits, mono.
    var wav: Data {
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: text.utf8) }
        func append<Number: FixedWidthInteger>(_ number: Number) {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        let size = UInt32(samples.count * 2), rate = UInt32(VoiceCodec.sampleRate)
        append("RIFF"); append(36 + size); append("WAVE")
        append("fmt "); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        append("data"); append(size)
        samples.forEach { append($0) }
        return data
    }
}
