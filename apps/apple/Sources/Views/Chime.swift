import AVFoundation

/// Couchjet's own connect and disconnect sounds: two soft bell tones a fifth apart, about 0.6 s,
/// rising on the way in and falling on the way out. Made here at first use, no asset, nothing
/// borrowed. Plays on its own player, away from the game's audio path.
@MainActor
enum Chime {
    private static var player: AVAudioPlayer?
    // E5 and B5, the second a beat after the first.
    private static let rising = render(first: 659.25, then: 987.77)
    private static let falling = render(first: 987.77, then: 659.25)

    enum Moment { case connect, disconnect }

    /// `volume` is the game volume; the chime sits well under it.
    static func play(_ moment: Moment, volume: Double) {
        let sound = moment == .connect ? rising : falling
        guard volume > 0, let player = try? AVAudioPlayer(data: sound) else { return }
        player.volume = Float(min(1, volume) * 0.35)
        player.play()
        self.player = player   // kept until the next chime, so it isn't cut off
    }

    /// 16-bit mono WAV.
    private static func render(first: Double, then second: Double) -> Data {
        let rate = 44_100
        let count = rate * 7 / 10
        // Start (s), pitch (Hz), level.
        let notes: [(start: Double, pitch: Double, level: Double)] = [(0, first, 0.55), (0.09, second, 0.45)]
        var samples = [Int16](repeating: 0, count: count)
        for i in samples.indices {
            let t = Double(i) / Double(rate)
            var value = 0.0
            for note in notes where t >= note.start {
                let u = t - note.start
                let envelope = min(1, u / 0.006) * exp(-u * 6.5)   // soft 6 ms attack, bell decay
                let w = 2 * Double.pi * note.pitch * u
                value += note.level * envelope * (sin(w) + 0.18 * sin(2 * w) + 0.06 * sin(3.01 * w))
            }
            let fade = min(1, Double(count - i) / Double(rate / 50))   // last 20 ms, so it ends without a click
            samples[i] = Int16(max(-1, min(1, value * 0.6 * fade)) * Double(Int16.max))
        }

        var data = Data()
        func append(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(count * 2)
        append("RIFF"); append(36 + bytes); append("WAVE")
        append("fmt "); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        append("data"); append(bytes)
        for sample in samples { append(sample) }
        return data
    }
}
