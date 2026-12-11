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
    /// The provider a new agent runs on (`ProviderID` raw value; nil = Claude). See Provider/ProviderConfig.swift.
    public var defaultProvider: String?
    /// Settings for opencode and custom agents. Claude keeps the original fields above.
    public var providerConfigs: [ProviderConfig]?
    /// The provider and model the ⌘K quick helper runs on (nil = Claude haiku).
    public var quickAgentProvider: String?
    public var quickAgentModel: String?
    /// Models the user starred and the ones last picked, per provider id (a long model list shows these first).
    public var starredModels: [String: [String]]?
    public var recentModels: [String: [String]]?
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
    public var showEffortInModelCapsule: Bool?
    /// Prevent idle sleep while any agent is working (nil = off).
    public var keepAwakeWhileWorking: Bool?
    /// With keep-awake on, also hold the display on, which keeps the screensaver off (nil = on).
    public var keepScreenOnWhileWorking: Bool?
    /// Global focus mode: every agent, including ones started later, is in focus mode (nil = off). Per-agent toggles still override it until it changes.
    public var focusAll: Bool?
    /// The chat rail (a tick per message on the chat's right edge) (nil = off).
    public var chatRail: Bool?
    public var showsChatRail: Bool { chatRail == true }
    /// Freeze watchdog: record what the main thread was doing when the UI stalls (nil = off).
    public var hangWatchdog: Bool?
    public var catchesFreezes: Bool { hangWatchdog ?? false }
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
    /// Bind the phone listener to 127.0.0.1 only, so only the iroh sidecar reaches it; LAN and Tailscale
    /// access stop working (nil = off, every interface).
    public var remoteIrohOnly: Bool?
    public var remoteLoopbackOnly: Bool { remoteIrohOnly ?? false }
    /// Folders the project picker (and the phone's project list) scans for repos, as typed (`~` allowed;
    /// nil = `~/dev`).
    public var projectRoots: [String]?
    /// `projectRoots` with `~` expanded, blanks and repeats dropped.
    public var projectRootPaths: [String] {
        var seen = Set<String>()
        return (projectRoots ?? [ProjectIndex.defaultRoot]).compactMap { raw in
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            let p = ((t as NSString).expandingTildeInPath as NSString).standardizingPath
            return seen.insert(p).inserted ? p : nil
        }
    }
    /// Sound for "needs you" notifications: nil = system default, "none" = silent,
    /// a name from /System/Library/Sounds, or an absolute path to an audio file.
    public var notificationSound: String?
    /// Also send the "Done" notification while Dashy is the frontmost app, for an agent you aren't looking at (nil = off).
    public var doneWhileFocused: Bool?
    public var notifiesDoneWhileFocused: Bool { doneWhileFocused ?? false }
    /// Your own wording for the card's quick-reply chips, keyed by `ChipPrompt` raw value (nil = defaults).
    public var chipPrompts: [String: String]?
    /// Your own quick-reply chips, in order (nil = the built-ins).
    public var quickReplies: [QuickReplyChip]?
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
    /// Use the on-device model to name forks: the versions of a card and cards made by forking (nil = on). Off keeps
    /// the name Claude gives a fork, the original name with "(fork)" after it.
    public var onDeviceForkNames: Bool?
    public var aiForkNamesEnabled: Bool { onDeviceForkNames ?? true }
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
    /// Ask for the 1-hour prompt cache for agents that would get the 5-minute one (API key or usage
    /// credits). It costs more per cache write, and gives idle compaction a window to work in (nil = off).
    public var forceOneHourCache: Bool?
    public var idleCompactionConfig: IdleCompaction.Config {
        IdleCompaction.Config(enabled: idleCompaction ?? true, minTokens: max(20_000, idleCompactionMinTokens ?? 300_000),
                              countdown: true)
    }
    /// The welcome card on the empty Overview was dismissed, or the tour was taken (nil = not yet; an install that
    /// already has agents, schedules or board entries counts as having seen it, see `AgentStore.settleWelcome`).
    public var welcomeDismissed: Bool?
    public var showsWelcome: Bool { !(welcomeDismissed ?? false) }
    public init() { notifications = true }
}

/// Everything dashy persists, as one JSON document.
///
/// Decoding is tolerant: one value this build can't read must not cost the rest. A bad element of a list is
/// skipped, a bad optional section is dropped, and each is noted in `skipped` so the user can be told.
public struct PersistedState: Codable, Sendable {
    /// The newest `version` this build reads and writes. A file with a higher one is never overwritten.
    /// 2: agents, schedules and settings can name a provider (nil = Claude). Version 1 files read as they are.
    public static let currentVersion = 2

    public var version = PersistedState.currentVersion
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
    /// What the last decode couldn't read, e.g. "2 of 14 agents". Not saved.
    public var skipped: [String] = []
    public init() {}

    enum CodingKeys: String, CodingKey {
        case version, agents, comments, reviewMarks, fileMarks, recentProjects, schedules, settings, linkMeta,
             pinnedLinks, hiddenLinks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? PersistedState.currentVersion
        var skipped: [String] = []
        /// A list read element by element. Nil when the key is missing.
        func list<T: Decodable>(_ key: CodingKeys, _ name: String) -> [T]? {
            guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
            guard let l = try? c.decode(LossyList<T>.self, forKey: key) else {
                skipped.append("all \(name)")
                return nil
            }
            if l.skipped > 0 { skipped.append("\(l.skipped) of \(l.skipped + l.elements.count) \(name)") }
            return l.elements
        }
        /// A value read whole. Nil when the key is missing or unreadable.
        func value<T: Decodable>(_ key: CodingKeys, _ name: String) -> T? {
            guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
            guard let v = try? c.decode(T.self, forKey: key) else {
                skipped.append(name)
                return nil
            }
            return v
        }
        agents = list(.agents, "agents") ?? []
        comments = list(.comments, "review comments") ?? []
        reviewMarks = list(.reviewMarks, "review marks") ?? []
        fileMarks = list(.fileMarks, "file marks")
        schedules = list(.schedules, "schedules")
        recentProjects = list(.recentProjects, "recent projects") ?? []
        pinnedLinks = list(.pinnedLinks, "pinned links")
        hiddenLinks = list(.hiddenLinks, "hidden links")
        settings = value(.settings, "the settings") ?? AppSettings()
        linkMeta = value(.linkMeta, "the link titles")
        self.skipped = skipped
    }
}

/// An array decoded one element at a time: an element that fails is counted and left out.
struct LossyList<T: Decodable>: Decodable {
    var elements: [T] = []
    var skipped = 0

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            let before = c.currentIndex
            if let e = try? c.decode(T.self) {
                elements.append(e)
                continue
            }
            skipped += 1
            // A failed decode leaves the container where it was: step over the element.
            if c.currentIndex == before { _ = try? c.decode(JSONValue.self) }
            if c.currentIndex == before { break }
        }
    }
}

public final class Persistence: @unchecked Sendable {
    public let url: URL
    private let queue = DispatchQueue(label: "dashy.persistence")
    private var pendingWrite: DispatchWorkItem?
    private let lock = NSLock()
    private var _loadProblem: String?
    private var _saveBlocked = false

    public init(url: URL = DashyPaths.appSupport.appendingPathComponent("state.json"), debounce: TimeInterval = 0.5,
                maxWait: TimeInterval = 3)
    {
        self.url = url
        self.debounce = debounce
        self.maxWait = maxWait
    }

    /// A copy of `state.json` as it was at the last load that read everything.
    public var backupURL: URL { url.appendingPathExtension("bak") }

    /// What went wrong in the last `load()`, with the path of the copy that was kept, for the user. Nil when it was clean.
    public var loadProblem: String? { lock.withLock { _loadProblem } }

    /// True when `save` does nothing, so a file this build can't fully read is not overwritten: it was
    /// written by a newer Dashy, or it was unreadable and no copy of it could be kept.
    public var saveBlocked: Bool { lock.withLock { _saveBlocked } }

    private static func decode(_ data: Data) throws -> PersistedState {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(PersistedState.self, from: data)
    }

    /// Copy the file aside under a name no later load overwrites. Nil when the copy failed.
    private func keepAside() -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        for n in 0..<50 {
            let copy = url.appendingPathExtension("corrupt-\(stamp)" + (n == 0 ? "" : "-\(n)"))
            if FileManager.default.fileExists(atPath: copy.path) { continue }
            return (try? FileManager.default.copyItem(at: url, to: copy)) != nil ? copy : nil
        }
        return nil
    }

    /// Read `state.json`. A missing file is an empty state. Anything else that isn't a clean read sets
    /// `loadProblem` (and may set `saveBlocked`):
    /// - parts of it can't be read: they are skipped, and the file is copied to `state.json.corrupt-<time>`;
    /// - none of it can be read: the last good backup (`state.json.bak`) is loaded instead, or an empty state
    ///   when there is none, and the file is copied aside the same way;
    /// - it was written by a newer Dashy: what this build understands is loaded, and nothing is saved.
    /// A clean read refreshes `state.json.bak`.
    public func load() -> PersistedState {
        lock.withLock { _loadProblem = nil; _saveBlocked = false }
        guard FileManager.default.fileExists(atPath: url.path) else { return PersistedState() }
        func problem(_ text: String, blockSaves: Bool = false) {
            lock.withLock { _loadProblem = text; if blockSaves { _saveBlocked = true } }
        }
        let state: PersistedState
        let data: Data
        do {
            data = try Data(contentsOf: url)
            state = try Self.decode(data)
        } catch {
            let kept = keepAside()
            let where_ = kept.map { "The unreadable file was kept at \($0.path)." }
                ?? "The unreadable file couldn't be copied aside, so nothing will be saved over it this session."
            let why = "Couldn't read \(url.path) (\(Self.describe(error)))."
            if let bak = try? Data(contentsOf: backupURL), let old = try? Self.decode(bak), old.skipped.isEmpty,
               old.version <= PersistedState.currentVersion
            {
                problem("\(why) Loaded the last good backup (\(backupURL.path)) instead; changes since then are missing. \(where_)",
                        blockSaves: kept == nil)
                return old
            }
            problem("\(why) Starting empty. \(where_)", blockSaves: kept == nil)
            return PersistedState()
        }
        if state.version > PersistedState.currentVersion {
            problem("\(url.path) was written by a newer Dashy (format \(state.version); this build reads \(PersistedState.currentVersion)). "
                + "It is left as it is: nothing you change in this session will be saved.", blockSaves: true)
            return state
        }
        if !state.skipped.isEmpty {
            let kept = keepAside()
            problem("Part of \(url.path) couldn't be read and was skipped: \(state.skipped.joined(separator: ", ")). "
                + (kept.map { "The file as it was is kept at \($0.path)." }
                    ?? "A copy of the file couldn't be kept, so nothing will be saved over it this session."),
                    blockSaves: kept == nil)
            return state
        }
        // Everything was read: this is the copy to fall back to.
        try? data.write(to: backupURL, options: .atomic)
        return state
    }

    /// The saved settings, read without any of `load()`'s side effects (no `.bak` refresh, no copy aside), for
    /// tools that only peek at the app's state, like `dashy-cli quickask`. Defaults when the file is missing or
    /// can't be read. `url` defaults to this instance's `state.json` (the debug one under `DASHY_DEBUG=1`).
    public static func readSettings(url: URL = DashyPaths.appSupport.appendingPathComponent("state.json")) -> AppSettings {
        guard let data = try? Data(contentsOf: url), let state = try? decode(data) else { return AppSettings() }
        return state.settings
    }

    private static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        switch e {
        case .dataCorrupted(let c), .keyNotFound(_, let c), .typeMismatch(_, let c), .valueNotFound(_, let c):
            let path = c.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? c.debugDescription : "\(path): \(c.debugDescription)"
        @unknown default: return "\(e)"
        }
    }

    /// Debounced atomic write. Encoding happens on the persistence queue with the write, so the caller
    /// (the main actor) only copies the state, and a save that gets superseded is never encoded.
    /// `pendingWrite` is only touched on `queue`. Does nothing while `saveBlocked`.
    /// A save waits this long for the next one before writing (trailing debounce)…
    public let debounce: TimeInterval
    /// …but no longer than this after the first save it is holding, so steady saves still reach the disk.
    public let maxWait: TimeInterval
    /// When the oldest save not yet written came in. Only touched on `queue`.
    private var firstPendingAt: DispatchTime?

    public func save(_ state: PersistedState, immediately: Bool = false) {
        guard !saveBlocked else { return }
        let url = self.url
        let write: @Sendable () -> Void = {
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            // Not pretty-printed: nothing reads the file by eye, and it is a good part smaller and faster.
            e.outputFormatting = [.sortedKeys]
            guard let data = try? e.encode(state) else { return }
            try? data.write(to: url, options: .atomic)
        }
        if immediately {
            queue.sync {
                pendingWrite?.cancel()
                pendingWrite = nil
                firstPendingAt = nil
                write()
            }
        } else {
            let (debounce, maxWait) = (self.debounce, self.maxWait)
            queue.async { [self] in
                pendingWrite?.cancel()
                let now = DispatchTime.now()
                let first = firstPendingAt ?? now
                firstPendingAt = first
                let work = DispatchWorkItem { [self] in
                    firstPendingAt = nil
                    write()
                }
                pendingWrite = work
                let deadline = min(now + debounce, first + maxWait)
                queue.asyncAfter(deadline: deadline, execute: work)
            }
        }
    }

    public func flush() {
        queue.sync {
            if let w = pendingWrite, !w.isCancelled { w.perform(); w.cancel() }
            pendingWrite = nil
            firstPendingAt = nil
        }
    }
}
