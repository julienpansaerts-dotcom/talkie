import Foundation

/// Voix : 16 kHz mono, compressée 4 fois en IMA ADPCM (8 Ko par seconde).
/// Contrairement à l'AAC, chaque morceau se joue à la suite du précédent sans trou ni silence ajouté.
enum VoiceCodec {
    static let sampleRate = 16_000

    /// Garde le pas d'un morceau à l'autre, pour éviter un craquement à chaque raccord.
    struct Encoder {
        private var stepIndex = 0

        /// En-tête (nombre d'échantillons, premier échantillon, pas), puis 4 bits par échantillon.
        mutating func encode(_ samples: [Int16]) -> Data {
            guard let first = samples.first else { return Data() }
            var state = State(predictor: Int(first), stepIndex: stepIndex)
            let count = UInt32(samples.count), start = UInt16(bitPattern: first)
            var data = Data([UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count >> 16 & 0xFF),
                             UInt8(start & 0xFF), UInt8(start >> 8), UInt8(stepIndex)])
            data.reserveCapacity(6 + samples.count / 2 + 1)
            var low: UInt8?
            for sample in samples {
                let nibble = state.encode(Int(sample))
                if let half = low {
                    data.append(half | nibble << 4)
                    low = nil
                } else {
                    low = nibble
                }
            }
            if let low { data.append(low) }
            stepIndex = state.stepIndex
            return data
        }
    }

    static func decode(_ data: Data) -> [Int16] {
        let bytes = [UInt8](data)
        guard bytes.count > 6 else { return [] }
        let count = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16
        guard bytes[5] < 89, (count + 1) / 2 == bytes.count - 6 else { return [] }
        let start = Int16(bitPattern: UInt16(bytes[3]) | UInt16(bytes[4]) << 8)
        var state = State(predictor: Int(start), stepIndex: Int(bytes[5]))
        return (0..<count).map { index in
            let byte = bytes[6 + index / 2]
            return state.decode(index.isMultiple(of: 2) ? byte & 0xF : byte >> 4)
        }
    }

    private struct State {
        var predictor: Int
        var stepIndex: Int

        mutating func encode(_ sample: Int) -> UInt8 {
            let step = VoiceCodec.steps[stepIndex]
            var rest = abs(sample - predictor)
            var nibble: UInt8 = sample < predictor ? 8 : 0
            if rest >= step { nibble |= 4; rest -= step }
            if rest >= step >> 1 { nibble |= 2; rest -= step >> 1 }
            if rest >= step >> 2 { nibble |= 1 }
            _ = decode(nibble)
            return nibble
        }

        mutating func decode(_ nibble: UInt8) -> Int16 {
            let step = VoiceCodec.steps[stepIndex]
            var change = step >> 3
            if nibble & 4 != 0 { change += step }
            if nibble & 2 != 0 { change += step >> 1 }
            if nibble & 1 != 0 { change += step >> 2 }
            predictor = min(max(predictor + (nibble & 8 != 0 ? -change : change), -32768), 32767)
            stepIndex = min(max(stepIndex + VoiceCodec.indexChanges[Int(nibble & 7)], 0), 88)
            return Int16(predictor)
        }
    }

    private static let indexChanges = [-1, -1, -1, -1, 2, 4, 6, 8]
    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
        107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871,
        5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
        27086, 29794, 32767,
    ]
}
