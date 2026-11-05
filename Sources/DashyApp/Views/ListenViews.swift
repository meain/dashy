import DashyCore
import SwiftUI

/// An agent message. While it is the one being read it also gets the sentence and word highlight; every other
/// message only watches which message is being read, so the per-word updates touch one view.
struct NarratedMarkdown: View {
    let entryId: String
    let text: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let n = model.narrator
        let active = n.messageId == entryId && n.state != .idle
        MarkdownText(text: text, speech: active ? model.speechHighlight(n.cursor) : nil, idPrefix: entryId)
    }
}

/// "Listen" in a message's hover row; "Stop" while that message is being read.
struct ListenButton: View {
    let agent: AgentSession
    let entry: TranscriptEntry
    var hovering: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let reading = model.narrator.isReading(entry.id)
        let shown = hovering || reading
        Button { model.listen(agent, entry: entry) } label: {
            Label(reading ? "Stop" : "Listen", systemImage: reading ? "stop.fill" : "speaker.wave.2")
        }
        .buttonStyle(.dashyBorderless)
        .controlSize(.small)
        .foregroundStyle(reading ? Color.accentColor : .secondary)
        .help("Read this message aloud")
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .onHover { if $0 { model.warmUpSpeech() } }
    }
}

/// The player docked above the composer while this agent's message is being read: pause, previous and next
/// sentence, where you are, the speed, stop.
struct ListenPill: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    private static let steps: [Double] = [0.75, 1, 1.25, 1.5, 2, 2.5]

    var body: some View {
        let n = model.narrator
        if n.ownerId == agent.id, n.state != .idle {
            HStack(spacing: 8) {
                Button { n.toggle() } label: {
                    Image(systemName: n.state == .playing ? "pause.fill" : "play.fill").frame(width: 24, height: 24)
                }
                .buttonStyle(.dashyBorderless)
                .foregroundStyle(.white)
                .background(Circle().fill(Color.accentColor))
                .disabled(n.state == .preparing)
                .help(n.state == .playing ? "Pause" : "Play")
                Button { n.skip(-1) } label: { Image(systemName: "backward.end.fill").frame(width: 22, height: 22) }
                    .buttonStyle(.dashyBorderless).disabled(n.state == .preparing).help("Previous sentence")
                Button { n.skip(1) } label: { Image(systemName: "forward.end.fill").frame(width: 22, height: 22) }
                    .buttonStyle(.dashyBorderless).disabled(n.state == .preparing).help("Next sentence")
                Text(caption(n))
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                ProgressBar(value: n.progress)
                    .frame(minWidth: 40, maxWidth: .infinity).frame(height: 3)
                Button { cycleSpeed() } label: {
                    Text(Self.speedLabel(n.speed)).font(Typo.mono(size: 11)).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Palette.subtle))
                }
                .buttonStyle(.dashyBorderless)
                .help("Reading speed (Settings → Voice)")
                Button { n.stop() } label: { Image(systemName: "stop.fill").frame(width: 22, height: 22) }
                    .buttonStyle(.dashyBorderless).help("Stop reading")
            }
            .controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Color.accentColor.opacity(0.07)))
            .overlay(Capsule().stroke(Color.accentColor.opacity(0.22), lineWidth: 1))
            .padding(.horizontal, 14).padding(.bottom, 6)
        }
    }

    private func caption(_ n: Narrator) -> String {
        n.state == .preparing ? "Preparing…" : "Sentence \(n.sentenceIndex + 1) of \(n.sentenceCount)"
    }

    static func speedLabel(_ v: Double) -> String {
        let s = String(format: "%.2f", v)
        return (s.hasSuffix("0") ? String(s.dropLast()) : s) + "×"
    }

    private func cycleSpeed() {
        let cur = model.narrator.speed
        let next = Self.steps.first { $0 > cur + 0.001 } ?? Self.steps[0]
        model.setSpeechSpeed(next)
    }
}

private struct ProgressBar: View {
    var value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.subtle)
                Capsule().fill(Color.accentColor).frame(width: max(0, g.size.width * value))
            }
        }
    }
}
