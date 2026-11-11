import Foundation

public struct AppSettings: Codable, Sendable, Hashable {
    public var adapterPath: String?
    public var claudePath: String?
    /// Where new jj workspaces / git worktrees go. Empty → next to the repo.
    public var workspacesRoot: String?
    public var defaultModel: String?
    public var defaultMode: String?
    /// `Isolation` raw value (nil = same directory).
    public var defaultIsolation: String?
    /// Effort level (nil = adapter default).
    public var defaultEffort: String?
    /// Seconds a ⇧⌘N quick start waits, once the helper has picked, before the agent starts (nil = 10, 0 = at once).
    public var quickStartCountdown: Int?
    public var notifications: Bool
    /// UI font family (nil = system font).
    public var uiFontFamily: String?
    /// Monospace font family for code, diffs and terminals (nil = SF Mono).
    public var monoFontFamily: String?
    /// Code and terminals use the interface font (nil = off).
    public var monoFollowsUIFont: Bool?
    /// Base weight of the interface and of code fonts: light, regular, medium or semibold (nil = regular).
    public var uiFontWeight: String?
    public var monoFontWeight: String?
    /// Multiplier applied to every text size (1 = default).
    public var fontScale: Double?
    /// Global hotkey that opens the menu bar message popover (Carbon key code and modifier mask; nil = default).
    public var hotKeyCode: UInt32?
    public var hotKeyModifiers: UInt32?
    /// Overview sort (`AgentStore.Sort` raw value; nil = manual).
    public var overviewSort: String?
    /// Prevent idle sleep while any agent is working (nil = off).
    public var keepAwakeWhileWorking: Bool?
    /// With keep-awake on, also hold the display on, which keeps the screensaver off (nil = on).
    public var keepScreenOnWhileWorking: Bool?
    /// Vim keys in the notes editor (nil = on).
    public var vimNotes: Bool?
    /// Give agents the `dashy` MCP tools (status, widgets, notifications) when they start or resume (nil = on).
    public var dashyTools: Bool?
    /// Start agents with the project's direnv environment, so their commands see the same tools as your
    /// shell (nil = on).
    public var direnvEnv: Bool?
    /// Project folders (the `.envrc` directories) where direnv is skipped even when it's on.
    public var direnvOffRoots: [String]?
    public func direnvEnabled(forCwd cwd: String) -> Bool {
        guard direnvEnv != false else { return false }
        guard let root = ProjectEnv.envrcRoot(for: cwd) else { return true }
        return !(direnvOffRoots ?? []).contains(root)
    }
    /// Phone remote control: nil = off. Port defaults to `RemoteHost.defaultPort`.
    public var remoteEnabled: Bool?
    public var remotePort: Int?
    /// Also reach the phone remote over iroh, away from the local network (nil = on whenever the remote is).
    public var remoteIroh: Bool?
    public var irohEnabled: Bool { remoteIroh ?? true }
    /// Sound for "needs you" notifications: nil = system default, "none" = silent,
    /// a name from /System/Library/Sounds, or an absolute path to an audio file.
    public var notificationSound: String?
    /// Your own wording for the card's quick-reply chips, keyed by `ChipPrompt` raw value (nil = defaults).
    public var chipPrompts: [String: String]?
    /// How links in the conversation are grouped, in group order (nil = the built-ins).
    public var linkRules: [LinkRule]?
    public var effectiveLinkRules: [LinkRule] { linkRules ?? LinkRule.builtIns }
    /// Look up titles and status for links through `gh`, `jira`, `confluence` and the web (nil = on).
    public var lookupLinks: Bool?
    public var linkLookupsEnabled: Bool { lookupLinks ?? true }
    /// Path overrides for the GitHub, Jira and Confluence CLIs (nil = find them on PATH).
    public var ghPath: String?
    public var jiraPath: String?
    public var confluencePath: String?
    /// Host of the Jira site; only its `/browse/KEY-1` links go to the Jira CLI (empty = any host).
    public var jiraSite: String?
    /// Fetch titles of other pages over HTTP (nil = on).
    public var lookupWeb: Bool?
    /// Show Open / Merged / Done chips next to PRs and tickets (nil = on).
    public var linkStatusChips: Bool?
    public var showsLinkStatus: Bool { linkStatusChips ?? true }
    /// Links matching this regex stay out of the Links tab (nil = show everything).
    public var linkHideRegex: String?
    /// Old all-in-one switch; still honored for summaries and workspace names until they're set on their own.
    public var onDeviceAI: Bool?
    /// Use Apple's on-device model for the one-line card summaries (nil = on when available).
    public var onDeviceSummaries: Bool?
    public var aiSummariesEnabled: Bool { onDeviceSummaries ?? onDeviceAI ?? true }
    /// Use the on-device model to name workspaces (nil = on when available).
    public var onDeviceNames: Bool?
    public var aiNamesEnabled: Bool { onDeviceNames ?? onDeviceAI ?? true }
    /// Show the quick-reply chips above the card composer at all (nil = on).
    public var quickRepliesShown: Bool?
    public var quickRepliesEnabled: Bool { quickRepliesShown ?? true }
    /// Use the on-device model to suggest the quick-reply pills on cards (nil = off).
    public var onDeviceReplies: Bool?
    public var aiRepliesEnabled: Bool { onDeviceReplies ?? false }
    /// Read-aloud voice (an AVSpeechSynthesisVoice identifier; nil = the system voice for your language).
    public var speechVoice: String?
    /// Read-aloud speed, 0.5 to 3 (nil = 1).
    public var speechRate: Double?
    public var speechSpeed: Double { min(max(speechRate ?? 1, 0.5), 3) }
    /// What is highlighted while reading: "off", "sentence" or "word" (nil = word).
    public var speechHighlight: String?
    /// Scroll the chat along with the voice (nil = on).
    public var speechFollow: Bool?
    public var speechFollows: Bool { speechFollow ?? true }
    /// Code blocks and tables while reading: "skip" or "announce" (nil = skip).
    public var speechCode: String?
    public var speechCodeMode: SpeechCodeMode { speechCode.flatMap(SpeechCodeMode.init(rawValue:)) ?? .skip }
    /// Compact idle agents just before their 1-hour prompt cache expires (nil = on).
    public var idleCompaction: Bool?
    /// Context size, in tokens, an idle agent must have reached to be compacted (nil = 100,000).
    public var idleCompactionMinTokens: Int?
    /// Show a countdown on the card in the last ten minutes before it happens (nil = on).
    public var idleCompactionCountdown: Bool?
    /// Ask for the 1-hour prompt cache for agents that would get the 5-minute one (API key or usage
    /// credits). It costs more per cache write, and gives idle compaction a window to work in (nil = off).
    public var forceOneHourCache: Bool?
    public var idleCompactionConfig: IdleCompaction.Config {
        IdleCompaction.Config(enabled: idleCompaction ?? true, minTokens: max(20_000, idleCompactionMinTokens ?? 100_000),
                              countdown: idleCompactionCountdown ?? true)
    }
    public init() { notifications = true }
}

/// Everything dashy persists, as one JSON document.
public struct PersistedState: Codable, Sendable {
    public var version = 1
    public var agents: [AgentRecord] = []
    public var comments: [ReviewComment] = []
    public var reviewMarks: [ReviewMark] = []
    public var fileMarks: [FileMark]?
    public var recentProjects: [String] = []
    public var schedules: [Schedule]?
    public var settings = AppSettings()
    /// Titles and states looked up for links, by URL.
    public var linkMeta: [String: LinkMeta]?
    /// Links the user pinned to the top of their group or hid, by URL.
    public var pinnedLinks: [String]?
    public var hiddenLinks: [String]?
    /// Message board entries posted by background agents.
    public var board: [BoardEntry]?
    public init() {}
}

public final class Persistence: @unchecked Sendable {
    public let url: URL
    private let queue = DispatchQueue(label: "dashy.persistence")
    private var pendingWrite: DispatchWorkItem?

    public init(url: URL = DashyPaths.appSupport.appendingPathComponent("state.json")) {
        self.url = url
    }

    public func load() -> PersistedState {
        guard let data = try? Data(contentsOf: url) else { return PersistedState() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        do { return try d.decode(PersistedState.self, from: data) } catch {
            // Keep the unreadable file around instead of overwriting it.
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))"))
            return PersistedState()
        }
    }

    /// Debounced atomic write. Encoding happens on the persistence queue with the write, so the caller
    /// (the main actor) only copies the state, and a save that gets superseded is never encoded.
    /// `pendingWrite` is only touched on `queue`.
    public func save(_ state: PersistedState, immediately: Bool = false) {
        let url = self.url
        let write: @Sendable () -> Void = {
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? e.encode(state) else { return }
            try? data.write(to: url, options: .atomic)
        }
        if immediately {
            queue.sync {
                pendingWrite?.cancel()
                pendingWrite = nil
                write()
            }
        } else {
            queue.async { [self] in
                pendingWrite?.cancel()
                let work = DispatchWorkItem(block: write)
                pendingWrite = work
                queue.asyncAfter(deadline: .now() + 0.5, execute: work)
            }
        }
    }

    public func flush() {
        queue.sync { if let w = pendingWrite, !w.isCancelled { w.perform(); w.cancel() } }
    }
}
