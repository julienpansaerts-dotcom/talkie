import AVFoundation

/// Micro et haut-parleur en direct, communs à l'iPhone et à la montre.
actor VoiceEngine: VoiceDevice {
    private struct Capture {
        let engine: AVAudioEngine
        let continuation: AsyncStream<[Int16]>.Continuation
    }

    private final class Playback {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let pending = Counter()
    }

    private var capture: Capture?
    private var playback: Playback?

    struct Unavailable: Error {}

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// À appeler dès le lancement : PushToTalk n'ouvre le haut-parleur d'une app réveillée
    /// en arrière-plan que si elle est déjà en mode « lecture et enregistrement ».
    nonisolated static func prepareSession() throws {
        let session = AVAudioSession.sharedInstance()
        #if os(iOS)
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        #else
        try session.setCategory(.playAndRecord, mode: .default)
        #endif
    }

    // MARK: Micro

    func startRecording() throws -> AsyncStream<[Int16]> {
        try Self.prepareSession()
        try AVAudioSession.sharedInstance().setActive(true)

        let engine = AVAudioEngine()
        let hardware = engine.inputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let wanted = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(VoiceCodec.sampleRate),
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: hardware, to: wanted) else {
            endSession()
            throw Unavailable()
        }
        let (stream, continuation) = AsyncStream.makeStream(of: [Int16].self)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardware,
                                    block: Self.tap(converter, wanted, continuation))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            continuation.finish()
            endSession()
            throw error
        }
        capture = Capture(engine: engine, continuation: continuation)
        return stream
    }

    func stopRecording() {
        guard let capture else { return }
        self.capture = nil
        capture.engine.inputNode.removeTap(onBus: 0)
        capture.engine.stop()
        capture.continuation.finish()
        endSession()
    }

    /// Fabriqué hors de l'acteur : le système l'appelle depuis son fil audio.
    private nonisolated static func tap(_ converter: AVAudioConverter, _ format: AVAudioFormat,
                                        _ continuation: AsyncStream<[Int16]>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var isGiven = false
            converter.convert(to: output, error: nil) { _, status in
                status.pointee = isGiven ? .noDataNow : .haveData
                defer { isGiven = true }
                return isGiven ? nil : buffer
            }
            guard output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
            continuation.yield(Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength))))
        }
    }

    // MARK: Haut-parleur

    func play(_ voice: AsyncStream<[Int16]>, systemSession: Bool) async throws {
        stopPlaying()
        if !systemSession {
            #if os(iOS)
            try Self.prepareSession() // ne jamais quitter ce mode, voir plus haut
            #else
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            #endif
            try AVAudioSession.sharedInstance().setActive(true)
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(VoiceCodec.sampleRate), channels: 1) else {
            throw Unavailable()
        }
        let playback = Playback()
        playback.engine.attach(playback.node)
        playback.engine.connect(playback.node, to: playback.engine.mainMixerNode, format: format)
        try playback.engine.start()
        self.playback = playback

        // Un peu d'avance, pour qu'un réseau irrégulier ne hache pas la voix.
        var ahead = 0
        for await samples in voice {
            guard self.playback === playback else { return }
            Self.schedule(samples, format, playback)
            ahead += samples.count
            if !playback.node.isPlaying, ahead >= VoiceCodec.sampleRate * 2 / 5 { playback.node.play() }
        }
        guard self.playback === playback else { return }
        if ahead > 0, !playback.node.isPlaying { playback.node.play() }
        // Le moteur s'arrête aussi quand un appel arrive.
        while self.playback === playback, playback.engine.isRunning, playback.pending.value > 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard self.playback === playback else { return }
        self.playback = nil
        playback.node.stop()
        playback.engine.stop()
        if !systemSession { endSession() }
    }

    func stopPlaying() {
        guard let playback else { return }
        self.playback = nil
        playback.node.stop()
        playback.engine.stop()
    }

    private nonisolated static func schedule(_ samples: [Int16], _ format: AVAudioFormat, _ playback: Playback) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = buffer.floatChannelData?[0] else { return }
        for (index, sample) in samples.enumerated() { output[index] = Float(sample) / 32768 }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let pending = playback.pending
        pending.add(1)
        playback.node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in pending.add(-1) }
    }

    /// Rend la main à la musique qui jouait avant.
    private func endSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Partagé avec le fil audio du système.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add(_ change: Int) { lock.withLock { count += change } }
}
