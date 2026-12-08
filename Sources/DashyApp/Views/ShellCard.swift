import SwiftUI
import DashyCore

/// A `!command` the user ran: the command, how it ended and the whole output in a box that scrolls. The agent
/// gets a shorter version (see `BangShell`); nothing here says so, it reads as complete.
struct ShellCard: View {
    let run: ShellRun
    /// The output is waiting to go with the next message (⌘↩) instead of having been sent as a turn.
    var contextOnly = false
    /// A cancelled run's "Send output to agent".
    var onSend: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("$ \(run.command)").font(Typo.mono(size: 11.5)).foregroundStyle(Palette.need).lineLimit(1)
                Spacer(minLength: 8)
                Text(meta).font(Typo.ui(size: 10.5)).foregroundStyle(run.succeeded ? Color.secondary : Palette.error).lineLimit(1)
                if run.cancelled, let onSend {
                    Button("Send output to agent", action: onSend).buttonStyle(.dashy).controlSize(.small)
                        .help("The agent hasn't been told about this command; send it what it printed")
                }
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
        var parts = [run.cancelled ? "cancelled" : run.timedOut ? "timed out" : "exit \(run.exitCode)", Format.duration(run.seconds)]
        if run.totalLines > 0 { parts.append(run.totalLines == 1 ? "1 line" : "\(run.totalLines) lines") }
        if contextOnly { parts.append("added to context") }
        return parts.joined(separator: " · ")
    }
}

/// A `!command` that is still running: its output as it arrives (following the end unless you scroll up), the time
/// and line count so far, and Cancel (also esc and the composer's stop square).
struct LiveShellCard: View {
    let live: LiveShell
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("$ \(live.command)").font(Typo.mono(size: 11.5)).foregroundStyle(Palette.need).lineLimit(1)
                Spacer(minLength: 8)
                TimelineView(.periodic(from: live.started, by: 1)) { ctx in
                    Text(meta(at: ctx.date)).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Button(live.cancelRequested ? "Cancelling…" : "Cancel", action: onCancel)
                    .buttonStyle(.dashy).controlSize(.small).disabled(live.cancelRequested)
                    .help("Stop the command (esc)")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            if !live.output.isEmpty {
                Rectangle().fill(Palette.need.opacity(0.3)).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(live.output.hasSuffix("\n") ? String(live.output.dropLast()) : live.output)
                                .font(Typo.mono(size: 11))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .frame(maxHeight: 220)
                    // Follows the newest line; scrolling up by hand isn't tracked, so it keeps following while it runs.
                    .onChange(of: live.output) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.need.opacity(0.35)))
    }

    private func meta(at now: Date) -> String {
        var parts = [Format.duration(max(0, now.timeIntervalSince(live.started)))]
        if live.lines > 0 { parts.append(live.lines == 1 ? "1 line" : "\(live.lines) lines") }
        return parts.joined(separator: " · ")
    }
}
