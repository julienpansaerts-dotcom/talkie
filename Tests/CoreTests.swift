@testable import Talkie
import AVFAudio
import XCTest

final class CoreTests: XCTestCase {
    func testEncryptionRoundTripAndTampering() throws {
        let alice = VoiceCrypto.newPrivateKey(), bob = VoiceCrypto.newPrivateKey()
        let voice = Data("bonjour".utf8)
        let context = VoiceCrypto.Context(id: "m1", from: "a", to: "b", index: 0, last: false)
        let sealed = try VoiceCrypto.seal(voice, context, myPrivateKey: alice,
                                          theirPublicKey: VoiceCrypto.publicKey(for: bob))
        func open(_ context: VoiceCrypto.Context, key: Data) throws -> Data {
            try VoiceCrypto.open(sealed, context, myPrivateKey: key,
                                 theirPublicKey: VoiceCrypto.publicKey(for: alice))
        }
        XCTAssertEqual(try open(context, key: bob), voice)
        var moved = context
        moved.index = 1
        XCTAssertThrowsError(try open(moved, key: bob))
        XCTAssertThrowsError(try open(context, key: VoiceCrypto.newPrivateKey()))
    }

    func testCodecIsFaithfulAcrossChunks() {
        let voice = (0..<16_001).map { Int16(9000 * sin(Double($0) * 0.15)) }
        var encoder = VoiceCodec.Encoder()
        let first = encoder.encode(Array(voice[..<8001])), second = encoder.encode(Array(voice[8001...]))
        XCTAssertLessThan(first.count + second.count, voice.count * 2 / 3)
        let heard = VoiceCodec.decode(first) + VoiceCodec.decode(second)
        XCTAssertEqual(heard.count, voice.count)
        let worst = zip(voice, heard).dropFirst(200).map { abs(Int($0) - Int($1)) }.max() ?? .max
        XCTAssertLessThan(worst, 1500)
        XCTAssertEqual(VoiceCodec.decode(Data([1, 2, 3])), [])
        XCTAssertEqual(VoiceCodec.decode(Data(repeating: 255, count: 20)), [])
    }

    func testNotificationSoundIsAValidWav() throws {
        let wav = VoiceNote(samples: [0, 1, -2, 300], isCut: false).wav
        XCTAssertEqual(wav.count, 52)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        try wav.write(to: file)
        let audio = try AVAudioFile(forReading: file)
        XCTAssertEqual(audio.length, 4)
        XCTAssertEqual(audio.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(audio.fileFormat.channelCount, 1)
    }

    func testDecodesServerState() throws {
        let json = """
        {"me":{"id":"1","name":"Alice","emoji":"🦊","code":"ABCDEFGH","available":true},
         "friends":[{"id":"2","name":"Bob","emoji":"🐼","publicKey":"a2tr","status":"incoming","available":false}]}
        """
        let state = try JSONDecoder().decode(TalkieState.self, from: Data(json.utf8))
        XCTAssertEqual(state.friends.first?.status, .incoming)
        XCTAssertEqual(Me.format(code: state.me.code), "ABCD-EFGH")
    }

    @MainActor
    func testDemoFriendEchoes() async throws {
        let voice = SilentVoice()
        let model = AppModel(api: DemoAPI(), voice: voice, identity: nil)
        model.setActive(true)
        let signedUp = await model.signUp(name: "Moi", emoji: "🦊")
        XCTAssertTrue(signedUp)
        await model.refresh()
        model.pressBegan(try XCTUnwrap(model.friends.first))
        try await Task.sleep(for: .milliseconds(1000))
        model.pressEnded()
        for _ in 0..<50 where await voice.played.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        let played = await voice.played
        XCTAssertEqual(played, [16_000])
        model.setActive(false)
    }
}

private actor SilentVoice: VoiceDevice {
    /// Nombre d'échantillons joués à chaque lecture.
    private(set) var played: [Int] = []
    func requestPermission() -> Bool { true }
    func startRecording() -> AsyncStream<[Int16]> {
        AsyncStream { $0.yield([Int16](repeating: 0, count: 16_000)); $0.finish() }
    }
    func stopRecording() {}
    func play(_ voice: AsyncStream<[Int16]>, systemSession: Bool) async {
        var count = 0
        for await samples in voice { count += samples.count }
        played.append(count)
    }
    func stopPlaying() {}
}
