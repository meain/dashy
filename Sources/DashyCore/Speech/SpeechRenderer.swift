import AVFoundation
import Foundation

/// A sentence rendered to audio, with the time each word starts.
public struct RenderedSegment: @unchecked Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    /// Seconds from the start of the segment, one per `SpeechSegment.words` entry, non-decreasing.
    public var wordTimes: [Double]
    /// Seconds of speech, before the trailing pause.
    public var speechDuration: Double
    public var duration: Double { Double(samples.count) / sampleRate }
}

/// Collects one utterance's audio and word callbacks. The synthesizer calls both from its own queues, and the
/// callbacks interleave with the buffers, so a word is stamped with the audio written so far, which is when it
/// is spoken. Everything is behind one lock; nothing here touches the main actor.
final class UtteranceCapture: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate: Double = 0
    private var events: [(location: Int, frame: Int)] = []
    private var finished = false
    private var waiter: CheckedContinuation<Void, Never>?

    func buffer(_ b: AVAudioBuffer) {
        guard let pcm = b as? AVAudioPCMBuffer, pcm.frameLength > 0 else { finish(); return }
        let n = Int(pcm.frameLength)
        var chunk = [Float](repeating: 0, count: n)
        if let f = pcm.floatChannelData?[0] {
            for i in 0..<n { chunk[i] = f[i] }
        } else if let s = pcm.int16ChannelData?[0] {
            for i in 0..<n { chunk[i] = Float(s[i]) / 32768 }
        } else if let s = pcm.int32ChannelData?[0] {
            for i in 0..<n { chunk[i] = Float(s[i]) / 2147483648 }
        }
        lock.lock()
        rate = pcm.format.sampleRate
        samples.append(contentsOf: chunk)
        lock.unlock()
    }

    /// The utterance this capture belongs to. The synthesizer reports the previous sentence's finish late, after
    /// the next one has been handed over, so callbacks for any other utterance must be ignored.
    var utterance: AVSpeechUtterance?

    private func isMine(_ u: AVSpeechUtterance) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return utterance === u
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        guard isMine(u) else { return }
        lock.lock()
        events.append((r.location, samples.count))
        lock.unlock()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { if isMine(u) { finish() } }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { if isMine(u) { finish() } }

    func bind(_ u: AVSpeechUtterance) {
        lock.lock()
        utterance = u
        lock.unlock()
    }

    func finish() {
        lock.lock()
        finished = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished { lock.unlock(); c.resume(); return }
            waiter = c
            lock.unlock()
        }
    }

    func result() -> (samples: [Float], rate: Double, events: [(location: Int, frame: Int)]) {
        lock.lock()
        defer { lock.unlock() }
        return (samples, rate, events)
    }
}

/// Renders sentences to audio with `AVSpeechSynthesizer.write`. That is much faster than real time once the
/// voice is loaded (a minute of speech in well under a second), and it hands over the word timings, so
/// playback, speed, seeking and highlighting all work from our own timeline instead of the live callbacks.
@MainActor
public final class SpeechRenderer {
    /// The voice's normal pace. `rate` is not linear (0.55 is already 1.3×), so speed is applied at playback.
    static let normalRate: Float = 0.5

    private let synth = AVSpeechSynthesizer()

    public init() {}

    public nonisolated static func voice(_ id: String?) -> AVSpeechSynthesisVoice? {
        if let id, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
    }

    /// Renders one segment, or nil when the synthesizer produced no audio.
    public func render(_ segment: SpeechSegment, voice: String?) async -> RenderedSegment? {
        let cap = UtteranceCapture()
        synth.delegate = cap
        let u = AVSpeechUtterance(string: segment.spoken)
        u.voice = Self.voice(voice)
        u.rate = Self.normalRate
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0
        cap.bind(u)
        Self.write(synth, u, cap)
        // A voice that never answers must not hang the narration.
        let watchdog = Task { [cap] in
            try? await Task.sleep(for: .seconds(20))
            cap.finish()
        }
        await cap.wait()
        watchdog.cancel()
        synth.delegate = nil
        let r = cap.result()
        guard r.rate > 0, !r.samples.isEmpty else { return nil }
        return Self.build(segment, r.samples, r.rate, r.events)
    }

    /// Built outside the main actor so the audio callback is not isolated to it.
    private nonisolated static func write(_ synth: AVSpeechSynthesizer, _ u: AVSpeechUtterance, _ cap: UtteranceCapture) {
        synth.write(u) { buf in cap.buffer(buf) }
    }

    nonisolated static func build(_ seg: SpeechSegment, _ speech: [Float], _ rate: Double,
                                  _ events: [(location: Int, frame: Int)]) -> RenderedSegment {
        let speechDuration = Double(speech.count) / rate
        // First event inside each word's spoken range.
        var times = [Double?](repeating: nil, count: seg.words.count)
        for e in events {
            guard let i = seg.words.firstIndex(where: { $0.spoken.contains(e.location) }), times[i] == nil else { continue }
            times[i] = Double(e.frame) / rate
        }
        // Words the voice did not report get a time between their neighbours.
        var filled = [Double](repeating: 0, count: times.count)
        var i = 0
        while i < times.count {
            if let t = times[i] { filled[i] = t; i += 1; continue }
            var j = i
            while j < times.count, times[j] == nil { j += 1 }
            let lo = i > 0 ? filled[i - 1] : 0
            let hi = j < times.count ? times[j]! : speechDuration
            for k in i..<j { filled[k] = lo + (hi - lo) * Double(k - i + 1) / Double(j - i + 1) }
            i = j
        }
        for k in 1..<max(filled.count, 1) where filled[k] < filled[k - 1] { filled[k] = filled[k - 1] }
        let pad = [Float](repeating: 0, count: Int(seg.pauseAfter * rate))
        return RenderedSegment(samples: speech + pad, sampleRate: rate, wordTimes: filled, speechDuration: speechDuration)
    }
}
