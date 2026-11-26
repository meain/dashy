import AVFoundation
import Foundation
import Testing
@testable import DashyCore

@Suite struct SpeechScriptTests {
    private func chars(_ s: String, _ r: Range<Int>) -> String {
        let a = s.index(s.startIndex, offsetBy: r.lowerBound), b = s.index(s.startIndex, offsetBy: r.upperBound)
        return String(s[a..<b])
    }

    @Test func splitsSentencesAndKeepsDisplayRanges() {
        let text = "The lock is released early. The test never waits."
        let segs = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])
        #expect(segs.count == 2)
        #expect(chars(text, segs[0].sentence) == "The lock is released early.")
        #expect(chars(text, segs[1].sentence) == "The test never waits.")
        #expect(chars(text, segs[1].words[1].display) == "test")
    }

    @Test func spokenRangesPointAtTheSpokenWord() {
        let text = "See refresh.go for details."
        let seg = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])[0]
        #expect(seg.spoken == "See refresh dot go for details.")
        let w = seg.words[1]
        #expect(chars(text, w.display) == "refresh.go")
        let ns = seg.spoken as NSString
        #expect(ns.substring(with: NSRange(location: w.spoken.lowerBound, length: w.spoken.count)) == "refresh dot go")
    }

    @Test func pathsUrlsAndHashesAreShortened() {
        #expect(SpeechScript.speakable("internal/auth/refresh.go,") == "refresh dot go,")
        #expect(SpeechScript.speakable("https://example.com/a/b") == "link")
        #expect(SpeechScript.speakable("a1b2c3d4e5f6") == "a hash")
        #expect(SpeechScript.speakable("snake_case_name") == "snake case name")
        #expect(SpeechScript.speakable("1.5") == "1.5")
        #expect(SpeechScript.speakable("•") == nil)
        #expect(SpeechScript.speakable("->") == "to")
    }

    @Test func bulletsAndLinesAreSeparateSentences() {
        let text = "Changes:\n• first thing\n• second thing"
        let segs = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])
        #expect(segs.count == 3)
        // The bullet itself is not read and not highlighted.
        #expect(chars(text, segs[1].sentence) == "first thing")
        #expect(segs[1].spoken == "first thing")
    }

    @Test func codeIsSkippedOrAnnounced() {
        let blocks = [SpeechBlock(kind: .text, text: "Before."), SpeechBlock(kind: .code, text: ""), SpeechBlock(kind: .text, text: "After.")]
        #expect(SpeechScript.segments(blocks).map(\.spoken) == ["Before.", "After."])
        let announced = SpeechScript.segments(blocks, codeMode: .announce)
        #expect(announced.map(\.spoken) == ["Before.", "Code block.", "After."])
        #expect(announced[1].sentence.isEmpty)
        #expect(announced.map(\.block) == [0, 1, 2])
    }

    @Test func headingsAndParagraphsPauseLonger() {
        let segs = SpeechScript.segments([SpeechBlock(kind: .heading, text: "Cause"), SpeechBlock(kind: .text, text: "One. Two.")])
        #expect(segs[0].pauseAfter > segs[1].pauseAfter)
        #expect(segs[2].pauseAfter > segs[1].pauseAfter)
    }

    @Test func emptyAndSymbolOnlyTextGivesNothing() {
        #expect(SpeechScript.segments([SpeechBlock(kind: .text, text: " \n • \n")]).isEmpty)
    }
}

@Suite struct SpeechRenderingTests {
    @Test func settingsDefaults() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"notifications":true}"#.utf8))
        #expect(s.speechSpeed == 1)
        #expect(s.speechCodeMode == .skip)
        #expect(s.speechFollows)
        var f = s
        f.speechRate = 9
        #expect(f.speechSpeed == 3)
    }

    @Test func wordTimesAreFilledAndIncreasing() {
        let text = "one two three four"
        let seg = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])[0]
        // The voice only reported the first and third word.
        let rate = 22050.0
        let r = SpeechRenderer.build(seg, [Float](repeating: 0.1, count: Int(rate * 2)), rate,
                                     [(location: 0, frame: 0), (location: 8, frame: Int(rate))])
        #expect(r.wordTimes.count == 4)
        #expect(r.wordTimes[0] == 0)
        #expect(r.wordTimes[2] == 1)
        #expect(r.wordTimes[1] > 0 && r.wordTimes[1] < 1)
        #expect(r.wordTimes[3] > 1 && r.wordTimes[3] <= 2)
        #expect(r.duration > r.speechDuration)
    }

    /// Renders with the real synthesizer when a voice is installed (every Mac has one).
    @Test @MainActor func realVoiceReportsEveryWordInOrder() async throws {
        guard SpeechRenderer.voice(nil) != nil else { return }
        let text = "The lock is released before the token is written."
        let seg = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])[0]
        let r = try #require(await SpeechRenderer().render(seg, voice: nil))
        #expect(r.speechDuration > 1.5 && r.speechDuration < 8)
        #expect(r.wordTimes.count == seg.words.count)
        #expect(zip(r.wordTimes, r.wordTimes.dropFirst()).allSatisfy { $0 <= $1 })
        // Not all stamped at the start: the callbacks are spread over the audio.
        #expect((r.wordTimes.last ?? 0) > r.speechDuration * 0.5)
    }
}

@Suite struct NarratorTests {
    /// Plays a short sentence for real: the cursor must walk through the words in order and end idle.
    @Test @MainActor func cursorWalksTheWordsThenStops() async throws {
        guard SpeechRenderer.voice(nil) != nil else { return }
        let text = "The lock is released before the token is written."
        let n = Narrator()
        n.speed = 2
        n.listen(messageId: "m1", ownerId: UUID(), blocks: [SpeechBlock(kind: .text, text: text)], voice: nil, codeMode: .skip)
        #expect(n.state == .preparing || n.state == .playing)
        var seen: [Int] = []
        let deadline = Date().addingTimeInterval(15)
        while n.state != .idle, Date() < deadline {
            if let w = n.cursor?.word, seen.last != w.lowerBound { seen.append(w.lowerBound) }
            try await Task.sleep(for: .milliseconds(20))
        }
        // No audio output (headless or sandboxed run): nothing to play to.
        if n.failure != nil, seen.isEmpty { return }
        #expect(n.state == .idle)
        #expect(n.messageId == nil)
        // Under a loaded test run a word can pass between two polls, so only require that the cursor moved
        // through several words, in order.
        #expect(seen.count >= 3)
        #expect(seen == seen.sorted())
    }

    /// Tests must never make noise: the narrator mutes itself under a test runner.
    @Test @MainActor func isSilentUnderTests() {
        #expect(Narrator().isSilent)
    }

    @Test @MainActor func stopResetsEverything() {
        let n = Narrator()
        n.listen(messageId: "m", ownerId: UUID(), blocks: [SpeechBlock(kind: .text, text: "Hello there.")], voice: nil, codeMode: .skip)
        n.stop()
        #expect(n.state == .idle && n.messageId == nil && n.cursor == nil && n.ownerId == nil)
    }

    @Test @MainActor func emptyMessageReportsNothingToRead() {
        let n = Narrator()
        n.listen(messageId: "m", ownerId: UUID(), blocks: [SpeechBlock(kind: .code, text: "")], voice: nil, codeMode: .skip)
        #expect(n.state == .idle)
        #expect(n.failure != nil)
    }
}

@Suite struct MultiSentenceTests {
    @Test @MainActor func everySentenceIsRenderedAndPlayed() async throws {
        guard SpeechRenderer.voice(nil) != nil else { return }
        let text = "The lock is released early. The test never waits. Moving the unlock fixes it."
        let segs = SpeechScript.segments([SpeechBlock(kind: .text, text: text)])
        #expect(segs.count == 3)
        let r = SpeechRenderer()
        var durations: [Double] = []
        for s in segs {
            let out = await r.render(s, voice: nil)
            durations.append(out?.speechDuration ?? -1)
        }
        #expect(durations.allSatisfy { $0 > 0.5 })

        let n = Narrator()
        n.speed = 3
        n.listen(messageId: "m", ownerId: UUID(), blocks: [SpeechBlock(kind: .text, text: text)], voice: nil, codeMode: .skip)
        var maxSentence = 0
        let deadline = Date().addingTimeInterval(20)
        while n.state != .idle, Date() < deadline {
            maxSentence = max(maxSentence, n.sentenceIndex)
            try await Task.sleep(for: .milliseconds(20))
        }
        if n.failure != nil, maxSentence == 0 { return }  // no audio output (headless run)
        #expect(maxSentence == 2)
    }
}
