import AVFoundation
import Foundation
import Observation

/// Reads one agent message aloud at a time. It renders the sentences (`SpeechRenderer`), plays them through
/// an `AVAudioEngine` with a time-pitch unit (any speed, same pitch, changeable while playing) and works out
/// the sentence and word being spoken from the playhead, so pause, resume and sentence skipping never drift.
@MainActor
@Observable
public final class Narrator {
    public enum State: Sendable { case idle, preparing, playing, paused }

    public private(set) var state: State = .idle
    /// The transcript entry being read and the agent it belongs to.
    public private(set) var messageId: String?
    public private(set) var ownerId: UUID?
    /// What to highlight right now. Changes with every word, so only the message being read should observe it.
    public private(set) var cursor: SpeechCursor?
    public private(set) var sentenceIndex = 0
    public private(set) var sentenceCount = 0
    /// 0...1 through the message.
    public private(set) var progress: Double = 0
    /// "messageId#block": the transcript scrolls here while following along. Changes once per block.
    public private(set) var followTarget: String?
    public private(set) var failure: String?

    /// 0.5...3. Takes effect at once, also while playing.
    public var speed: Double = 1 {
        didSet { timePitch?.rate = Float(Self.clamp(speed)) }
    }
    /// Plays at zero volume; timing and highlighting still run. On by default under a test runner, so tests never
    /// make noise. `DASHY_SILENT_SPEECH=1` forces it elsewhere.
    public var isSilent: Bool = Narrator.runningUnderTests

    static var runningUnderTests: Bool {
        let p = ProcessInfo.processInfo
        if p.environment["DASHY_SILENT_SPEECH"] == "1" { return true }
        let names = [p.processName] + CommandLine.arguments.prefix(1) + [Bundle.main.bundlePath]
        return names.contains { $0.contains("xctest") || $0.contains("PackageTests") || $0.contains("swiftpm-testing-helper") }
    }

    public static let speedRange = 0.5...3.0
    static func clamp(_ v: Double) -> Double { min(max(v, speedRange.lowerBound), speedRange.upperBound) }

    @ObservationIgnored private let renderer = SpeechRenderer()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    @ObservationIgnored private var timePitch: AVAudioUnitTimePitch?
    @ObservationIgnored private var format: AVAudioFormat?

    @ObservationIgnored private var segments: [SpeechSegment] = []
    @ObservationIgnored private var rendered: [RenderedSegment] = []
    @ObservationIgnored private var buffers: [AVAudioPCMBuffer] = []
    /// Start of each rendered segment on the timeline, in seconds at 1×.
    @ObservationIgnored private var starts: [Double] = []
    @ObservationIgnored private var renderingDone = false
    @ObservationIgnored private var scheduledCount = 0
    /// Timeline position the player's own clock counts from (it restarts at 0 after `stop`).
    @ObservationIgnored private var baseTime: Double = 0
    /// Bumped on every start and seek; late callbacks from older playback are ignored.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    public init() {}

    public var isActive: Bool { state != .idle }

    public func isReading(_ id: String) -> Bool { messageId == id && state != .idle }

    // MARK: Control

    /// Start reading a message, replacing whatever was being read.
    public func listen(messageId: String, ownerId: UUID, blocks: [SpeechBlock], voice: String?, codeMode: SpeechCodeMode) {
        stop()
        let segs = SpeechScript.segments(blocks, codeMode: codeMode)
        guard !segs.isEmpty else {
            failure = "Nothing to read in this message."
            return
        }
        generation += 1
        let gen = generation
        failure = nil
        self.messageId = messageId
        self.ownerId = ownerId
        segments = segs
        sentenceCount = segs.count
        sentenceIndex = 0
        progress = 0
        state = .preparing
        renderTask = Task { [weak self] in
            guard let self else { return }
            for (i, seg) in segs.enumerated() {
                if Task.isCancelled || gen != self.generation { return }
                let r = await self.renderer.render(seg, voice: voice)
                if Task.isCancelled || gen != self.generation { return }
                guard let r else {
                    if i == 0 { self.fail("The voice produced no audio.") ; return }
                    continue
                }
                self.append(r, index: i, last: i == segs.count - 1)
            }
            if gen == self.generation { self.finishRendering() }
        }
    }

    public func toggle() {
        switch state {
        case .playing: pause()
        case .paused: resume()
        default: break
        }
    }

    public func pause() {
        guard state == .playing else { return }
        player?.pause()
        tickTask?.cancel()
        state = .paused
    }

    public func resume() {
        guard state == .paused else { return }
        player?.play()
        state = .playing
        startTicking()
    }

    public func stop() {
        generation += 1
        epoch += 1
        renderTask?.cancel()
        renderTask = nil
        tickTask?.cancel()
        tickTask = nil
        player?.stop()
        engine?.stop()
        player = nil; engine = nil; timePitch = nil; format = nil
        segments = []; rendered = []; buffers = []; starts = []; renderedSegmentIndex = []
        renderingDone = false; scheduledCount = 0; baseTime = 0; started = false
        state = .idle
        messageId = nil
        ownerId = nil
        cursor = nil
        followTarget = nil
        sentenceIndex = 0; sentenceCount = 0; progress = 0
    }

    /// Jump to the next (+1) or previous (-1) sentence. "Previous" restarts the current one when it has played a while.
    public func skip(_ delta: Int) {
        guard started, !rendered.isEmpty else { return }
        let pos = position()
        var k = segmentIndex(at: pos)
        if delta < 0, pos - starts[k] <= 1.5 { k -= 1 } else if delta > 0 { k += 1 }
        k = min(max(k, 0), rendered.count - 1)
        seek(toSegment: k)
    }

    /// Pre-load the voice so the first Listen starts at once instead of after about a second.
    public func warmUp(voice: String?) {
        guard state == .idle else { return }
        Task { [renderer] in
            let seg = SpeechSegment(block: 0, sentence: 0..<0, spoken: "Ready.", words: [], pauseAfter: 0)
            _ = await renderer.render(seg, voice: voice)
        }
    }

    /// Shows a reading state without audio, for snapshots of the highlight and the player.
    public func poseForSnapshot(messageId: String, ownerId: UUID, cursor: SpeechCursor?, sentence: Int, of count: Int, progress: Double) {
        self.messageId = messageId
        self.ownerId = ownerId
        self.cursor = cursor
        self.sentenceIndex = sentence
        self.sentenceCount = count
        self.progress = progress
        state = .playing
    }

    // MARK: Rendering to playing

    private func fail(_ message: String) {
        stop()
        failure = message
    }

    private func append(_ r: RenderedSegment, index: Int, last: Bool) {
        if format == nil {
            guard let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: r.sampleRate, channels: 1, interleaved: false) else {
                fail("The voice's audio format is not supported.")
                return
            }
            format = f
        }
        guard let format, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(r.samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(r.samples.count)
        r.samples.withUnsafeBufferPointer { src in
            if let dst = buf.floatChannelData?[0], let base = src.baseAddress { dst.update(from: base, count: src.count) }
        }
        // Segments the voice failed on were skipped, so the rendered list can be shorter than `segments`.
        // Keep the mapping explicit: `renderedIndex[i]` is the segment each rendered entry belongs to.
        starts.append(rendered.last.map { starts.last! + $0.duration } ?? 0)
        rendered.append(r)
        renderedSegmentIndex.append(index)
        buffers.append(buf)
        if started {
            scheduleNew()
        } else if rendered.count >= 2 || last {
            startPlayback()
        }
    }

    @ObservationIgnored private var renderedSegmentIndex: [Int] = []

    private func finishRendering() {
        renderingDone = true
        if !started, !rendered.isEmpty { startPlayback() }
    }

    private func startPlayback() {
        guard !started, let format else { return }
        let e = AVAudioEngine()
        let p = AVAudioPlayerNode()
        let t = AVAudioUnitTimePitch()
        t.rate = Float(Self.clamp(speed))
        t.pitch = 0
        e.mainMixerNode.outputVolume = isSilent ? 0 : 1
        e.attach(p)
        e.attach(t)
        e.connect(p, to: t, format: format)
        e.connect(t, to: e.mainMixerNode, format: format)
        do { try e.start() } catch {
            fail("Couldn't start audio: \(error.localizedDescription)")
            return
        }
        engine = e; player = p; timePitch = t
        started = true
        baseTime = 0
        epoch += 1
        scheduledCount = 0
        scheduleNew()
        p.play()
        state = .playing
        startTicking()
    }

    /// Queue every rendered buffer that is not queued yet.
    private func scheduleNew() {
        guard let player else { return }
        let ep = epoch
        while scheduledCount < buffers.count {
            let i = scheduledCount
            scheduledCount += 1
            player.scheduleBuffer(buffers[i], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.bufferPlayed(index: i, epoch: ep) }
            }
        }
    }

    private func bufferPlayed(index: Int, epoch ep: Int) {
        guard ep == epoch, state == .playing || state == .paused else { return }
        if renderingDone, index == buffers.count - 1 { stop() }
    }

    private func seek(toSegment k: Int) {
        guard let player else { return }
        epoch += 1
        player.stop()
        baseTime = starts[k]
        scheduledCount = k
        scheduleNew()
        if state != .paused { player.play() }
        update()
    }

    // MARK: Playhead

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// Seconds into the whole message, at 1× (the player counts source frames, so speed does not matter).
    private func position() -> Double {
        guard let player, let last = player.lastRenderTime, let pt = player.playerTime(forNodeTime: last) else { return baseTime }
        return baseTime + Double(max(0, pt.sampleTime)) / pt.sampleRate
    }

    private func segmentIndex(at t: Double) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func update() {
        guard started, !rendered.isEmpty, state == .playing || state == .paused else { return }
        let pos = position()
        let k = segmentIndex(at: pos)
        let r = rendered[k]
        let seg = segments[renderedSegmentIndex[k]]
        let local = pos - starts[k]
        var word: Range<Int>?
        if !seg.sentence.isEmpty, !seg.words.isEmpty {
            var w = 0
            for (i, t) in r.wordTimes.enumerated() where t <= local { w = i }
            if local >= 0 { word = seg.words[w].display }
        }
        let next = seg.sentence.isEmpty ? nil : SpeechCursor(block: seg.block, sentence: seg.sentence, word: word)
        if cursor != next { cursor = next }
        if sentenceIndex != renderedSegmentIndex[k] { sentenceIndex = renderedSegmentIndex[k] }
        let total = (starts.last ?? 0) + (rendered.last?.duration ?? 0)
        if total > 0 { progress = min(1, pos / total) }
        if let messageId {
            let target = "\(messageId)#\(seg.block)"
            if followTarget != target { followTarget = target }
        }
    }
}
