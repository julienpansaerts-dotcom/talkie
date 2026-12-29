import CryptoKit
import Foundation

/// Chiffrement de bout en bout : le serveur ne transporte que des octets illisibles.
enum VoiceCrypto {
    static func newPrivateKey() -> Data {
        Curve25519.KeyAgreement.PrivateKey().rawRepresentation
    }

    static func publicKey(for privateKey: Data) throws -> Data {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
    }

    /// Ce qu'on ne peut ni modifier, ni déplacer, ni faire passer pour autre chose.
    struct Context {
        var id: String
        var from: String
        var to: String
        var index: Int
        var last: Bool

        fileprivate var data: Data { Data("\(id)|\(from)|\(to)|\(index)|\(last)".utf8) }
    }

    static func seal(_ audio: Data, _ context: Context, myPrivateKey: Data, theirPublicKey: Data) throws -> Data {
        let key = try sharedKey(myPrivateKey, theirPublicKey, context.from, context.to)
        return try ChaChaPoly.seal(audio, using: key, authenticating: context.data).combined
    }

    static func open(_ sealed: Data, _ context: Context, myPrivateKey: Data, theirPublicKey: Data) throws -> Data {
        let key = try sharedKey(myPrivateKey, theirPublicKey, context.from, context.to)
        return try ChaChaPoly.open(.init(combined: sealed), using: key, authenticating: context.data)
    }

    private static func sharedKey(_ mine: Data, _ theirs: Data, _ a: String, _ b: String) throws -> SymmetricKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: mine)
            .sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
            .hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: Data("talkie-voice-v1".utf8),
                sharedInfo: Data([a, b].sorted().joined(separator: "|").utf8),
                outputByteCount: 32
            )
    }
}
