import SwiftUI
import DashyCore

/// A `!command` the user ran: the command, how it ended and the whole output in a box that scrolls. The agent
/// gets a shorter version (see `BangShell`); nothing here says so, it reads as complete.
struct ShellCard: View {
    let run: ShellRun
    /// The output is waiting to go with the next message (⌘↩) instead of having been sent as a turn.
    var contextOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("$ \(run.command)").font(Typo.mono(size: 11.5)).foregroundStyle(Palette.need).lineLimit(1)
                Spacer(minLength: 8)
                Text(meta).font(Typo.ui(size: 10.5)).foregroundStyle(run.succeeded ? Color.secondary : Palette.error).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            if !run.output.isEmpty {
                Rectangle().fill(Palette.need.opacity(0.3)).frame(height: 1)
                ScrollView(.vertical) {
                    Text(run.output)
                        .font(Typo.mono(size: 11))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .frame(maxHeight: 220)
            }
        }
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.need.opacity(0.35)))
    }

    private var meta: String {
        var parts = [run.timedOut ? "timed out" : "exit \(run.exitCode)", Format.duration(run.seconds)]
        if run.totalLines > 0 { parts.append(run.totalLines == 1 ? "1 line" : "\(run.totalLines) lines") }
        if contextOnly { parts.append("added to context") }
        return parts.joined(separator: " · ")
    }
}
