import DashyCore
import SwiftUI

/// The "Show me" pictures: small drawings for settings a sentence doesn't explain.
struct SettingVisualView: View {
    let visual: SettingVisual

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch visual {
            case .chatRail: chatRail
            case .focusMode: focusMode
            case .isolation: isolation
            case .quickAgent: quickAgent
            case .compaction: compaction
            case .cardCountdown: cardCountdown
            case .workspaces: workspaces
            case .projectRoots: projectRoots
            case .linkGroups: linkGroups
            case .linkStatus: linkStatus
            case .iroh: iroh
            case .quickReplies: quickReplies
            case .keepAwake: keepAwake
            }
        }
    }

    // MARK: Building blocks

    private func panel<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(Typo.ui(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
            content()
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.line))
    }

    private func caption(_ s: String) -> some View {
        Text(LocalizedStringKey(s)).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
    }

    private func line(_ w: CGFloat, user: Bool = false) -> some View {
        HStack(spacing: 0) {
            if user { Spacer(minLength: 0) }
            Capsule().fill(user ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.12)).frame(width: w, height: 6)
            if !user { Spacer(minLength: 0) }
        }
    }

    private func tool(_ s: String) -> some View {
        Text(s).font(Typo.mono(size: 10)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
    }

    private func mono(_ s: String) -> some View {
        Text(s).font(Typo.mono(size: 11)).foregroundStyle(.primary).fixedSize(horizontal: true, vertical: false)
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Capsule().fill(Palette.card)).overlay(Capsule().stroke(Palette.line))
    }

    // MARK: Pictures

    private var chatRail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) { MiniChat(rail: true); Text("On").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 3) { MiniChat(rail: false); Text("Off").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary) }
            }
            caption("Blue ticks are your prompts, red an error, grey a reply. Click one to jump there.")
        }
    }

    private var focusMode: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                panel("Normal") {
                    line(110); tool("Read Ambient.swift"); tool("Edit Ambient.swift"); tool("Bash make test"); tool("Read README.md"); line(70)
                }
                panel("Focus mode") {
                    line(110)
                    Text("Worked 14s · 4 steps · 1 file edited ▸").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                    line(70)
                }
            }
            caption("Same conversation, tool calls folded into one line. Permission prompts still show.")
        }
    }

    private var isolation: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                panel("Same folder") {
                    mono("~/dev/acme/api")
                    mono("  ├ agent A ✎")
                    HStack(spacing: 4) { mono("  └ agent B ✎"); Text("← edits collide").font(Typo.ui(size: 10.5)).foregroundStyle(Palette.error) }
                }
                panel("Workspace or worktree") {
                    HStack(spacing: 4) { mono("~/dev/acme/api"); Text("← agent A").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary) }
                    HStack(spacing: 4) { mono("~/dev/acme/api-fix"); Text("← agent B").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary) }
                    Text("separate checkouts, one repo").font(Typo.ui(size: 10.5)).foregroundStyle(Color.accentColor)
                }
            }
            caption("Use a workspace when two agents touch the same repo at once.")
        }
    }

    private var quickAgent: some View {
        VStack(alignment: .leading, spacing: 6) {
            panel("⌘K → “review PR 482”") {
                Text("acme/api · opus · plan").font(Typo.ui(size: 12, weight: .medium))
                HStack(spacing: 4) { chip("folder ▾"); chip("model ▾"); chip("mode ▾"); chip("isolation ▾") }
                line(160)
                HStack(spacing: 4) {
                    Text("Starting in").foregroundStyle(.secondary)
                    Text("10 s").foregroundStyle(Palette.need).fontWeight(.semibold)
                    Text("· Start now · Cancel").foregroundStyle(.secondary)
                }.font(Typo.ui(size: 11))
            }
            .frame(maxWidth: 330)
            caption("This countdown. Changing a chip pauses it; “Starts at once” skips the card.")
        }
    }

    private var compaction: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Color.primary.opacity(0.1)).frame(height: 7).offset(y: 22)
                    Capsule().fill(Color.accentColor.opacity(0.3)).frame(width: w * 0.9, height: 7).offset(y: 22)
                    mark("last request", x: 0, w: w, color: .secondary)
                    mark("54 min · compact", x: 0.75, w: w, color: Palette.work)
                    mark("60 min · cache gone", x: 1, w: w, color: Palette.error)
                }
            }
            .frame(height: 56)
            HStack(alignment: .top, spacing: 10) {
                panel("Without") { Text("Next message rewrites **152K** tokens of history at full price.").font(Typo.ui(size: 11)) }
                panel("With") { Text("Next message reads a **13K** summary. Undo brings the full history back.").font(Typo.ui(size: 11)) }
            }
        }
    }

    private func mark(_ label: String, x: CGFloat, w: CGFloat, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label).font(Typo.ui(size: 10)).foregroundStyle(.secondary).fixedSize()
            Rectangle().fill(color).frame(width: 2, height: 22)
        }
        .position(x: min(max(w * x, 40), w - 50), y: 18)
    }

    private var cardCountdown: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                panel("In the last ten minutes") {
                    Text("api-fix").font(Typo.ui(size: 12, weight: .medium))
                    Text("idle · compacts in 2m").font(Typo.ui(size: 11)).foregroundStyle(Palette.need)
                    Capsule().fill(Palette.need).frame(width: 70, height: 3)
                }
                panel("After it ran") {
                    Text("api-fix").font(Typo.ui(size: 12, weight: .medium))
                    Text("idle · compacted · Undo").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
            }
            caption("Left: the countdown. Right: once it has run.")
        }
    }

    private var workspaces: some View {
        panel("A workspace named “fix” for ~/dev/acme/api") {
            HStack(spacing: 6) { Text("Folder set to").foregroundStyle(.secondary); mono("~/worksapces") }.font(Typo.ui(size: 11))
            mono("  → ~/worksapces/acme/api-fix")
            Text("Folder empty").font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
            mono("  → ~/dev/acme/api-fix   (next to the repo)")
        }
    }

    private var projectRoots: some View {
        VStack(alignment: .leading, spacing: 6) {
            panel("Root ~/dev, two levels deep") {
                HStack { mono("~/dev/acme/api"); Text("✓ listed").foregroundStyle(Palette.work).font(Typo.ui(size: 10.5)) }
                HStack { mono("~/dev/acme/web"); Text("✓ listed").foregroundStyle(Palette.work).font(Typo.ui(size: 10.5)) }
                HStack { mono("~/dev/acme/api/vendor/x"); Text("✗ too deep").foregroundStyle(.secondary).font(Typo.ui(size: 10.5)) }
            }
            caption("These feed the New agent project picker and the phone's project list.")
        }
    }

    private var linkGroups: some View {
        panel("Rules, top to bottom; the first match wins") {
            mono("1  Jira           ^https?://[^/]+/browse/")
            mono("2  Pull requests  ^https://github.com/.*/pull/")
            mono("3  Docs           ^https?://[^/]+/wiki/")
            HStack(spacing: 4) { mono("github.com/acme/api/pull/7"); Text("→ Pull requests").foregroundStyle(Color.accentColor).font(Typo.ui(size: 10.5)) }.padding(.top, 3)
            HStack(spacing: 4) { mono("example.com/x"); Text("→ Other").foregroundStyle(.secondary).font(Typo.ui(size: 10.5)) }
        }
    }

    private var linkStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            panel("In a chat") {
                HStack(spacing: 6) { Text("#482 Fix token refresh").font(Typo.ui(size: 11.5)); StatusPill(text: "merged", ok: true) }
                HStack(spacing: 6) { Text("DP-1291 Rotate keys").font(Typo.ui(size: 11.5)); chip("In Progress") }
            }
            .frame(maxWidth: 320)
            caption("The small chips beside PR and ticket links.")
        }
    }

    private var iroh: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                panel("iroh only: off") {
                    mono("phone ─ LAN or Tailscale ─▶ Mac")
                    mono("phone ─ iroh relay (E2E) ─▶ Mac")
                }
                panel("iroh only: on") {
                    mono("phone ─ iroh relay (E2E) ─▶ Mac")
                    Text("The Mac listens on 127.0.0.1 only: nothing unencrypted leaves it.").font(Typo.ui(size: 10.5)).foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private var quickReplies: some View {
        VStack(alignment: .leading, spacing: 6) {
            panel("api-fix · finished") { HStack(spacing: 4) { chip("Commit"); chip("Run tests"); chip("Explain") } }
                .frame(maxWidth: 300)
            caption("The chips that slide up when you hover a card. One set for “working”, one for “finished or idle”.")
        }
    }

    private var keepAwake: some View {
        panel("What it does") {
            mono("agent working ─▶ Mac stays awake")
            mono("lid closed    ─▶ still sleeps")
            mono("asleep        ─▶ schedules can't wake it")
        }
    }
}
