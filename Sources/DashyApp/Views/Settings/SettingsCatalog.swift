import Foundation

/// A picture that explains a setting better than a sentence does (drawn by `SettingVisualView`).
enum SettingVisual: String {
    case chatRail, focusMode, isolation, quickAgent, compaction, workspaces, projectRoots
    case linkGroups, linkStatus, iroh, quickReplies, keepAwake
}

/// Everything a row says about itself. The row views and the search both read this, so a setting's wording lives in
/// one place and a row can't be missing from the search.
struct SettingMeta: Identifiable {
    let id: String
    let page: SettingsPage
    let group: String
    let title: String
    /// One plain sentence: what changes when you flip it.
    let help: String
    /// Longer background, behind "More".
    var more: String?
    var visual: SettingVisual?
    /// Extra words the search matches.
    var keywords = ""
}

enum SettingsCatalog {
    static func meta(_ id: String) -> SettingMeta {
        guard let m = byId[id] else { preconditionFailure("Unknown setting id \(id)") }
        return m
    }

    private static let byId: [String: SettingMeta] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func matching(_ query: String) -> [SettingMeta] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return all.filter { m in
            let hay = [m.title, m.help, m.more ?? "", m.group, m.page.title, m.keywords].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    static let all: [SettingMeta] = general + appearance + notifications + defaults + providers + environment + context + ai + links + voice + remote + debugging

    // MARK: General

    static let general: [SettingMeta] = [
        SettingMeta(id: "hotkey", page: .general, group: "Menu bar", title: "Global shortcut",
                    help: "Opens the menu bar popover from any app, to find an agent and message it.",
                    keywords: "menu bar hotkey key"),
        SettingMeta(id: "awake", page: .general, group: "Power", title: "Keep the Mac awake while agents work",
                    help: "Stops idle sleep while an agent is working or has background tasks.",
                    more: "Closing the lid still sleeps the Mac, and Dashy can't wake a sleeping Mac for a schedule.",
                    visual: .keepAwake, keywords: "sleep power caffeinate"),
        SettingMeta(id: "screen", page: .general, group: "Power", title: "Also keep the screen on",
                    help: "No display sleep and no screensaver. Turn it off to let the screen sleep while the Mac stays awake.",
                    more: "The screensaver only starts when the display would idle, so holding the display on keeps it off.",
                    keywords: "display screensaver"),
        SettingMeta(id: "vim", page: .general, group: "Notes", title: "Vim keys in the notes editor",
                    help: "Normal, insert and visual modes, text objects, search and dot repeat.",
                    more: "The caret is a line in insert mode and a block otherwise; a new note starts in insert mode.",
                    keywords: "notes editor"),
    ]

    // MARK: Appearance

    static let appearance: [SettingMeta] = [
        SettingMeta(id: "uiFont", page: .appearance, group: "Fonts", title: "Interface font",
                    help: "Used for everything except code and terminals.", keywords: "typeface family"),
        SettingMeta(id: "codeFont", page: .appearance, group: "Fonts", title: "Code and terminal font",
                    help: "Used in code blocks, diffs, terminals and notes.", keywords: "mono monospace typeface"),
        SettingMeta(id: "monoFollows", page: .appearance, group: "Fonts", title: "Use the interface font for code too",
                    help: "One font everywhere, including code and terminals."),
        SettingMeta(id: "uiWeight", page: .appearance, group: "Fonts", title: "Interface weight",
                    help: "How heavy the interface text is. Bold markup still sits on top of it.", keywords: "light medium semibold"),
        SettingMeta(id: "codeWeight", page: .appearance, group: "Fonts", title: "Code and terminal weight",
                    help: "How heavy code and terminal text is."),
        SettingMeta(id: "scale", page: .appearance, group: "Fonts", title: "Text size",
                    help: "Scales all text. ⌘+, ⌘− and ⌘0 change it from anywhere.", keywords: "zoom scale size"),
        SettingMeta(id: "chatRail", page: .appearance, group: "Chat", title: "Chat rail",
                    help: "A tick per message on the chat's right edge, to jump around long chats.",
                    visual: .chatRail, keywords: "minimap ticks scroll"),
    ]

    // MARK: Notifications

    static let notifications: [SettingMeta] = [
        SettingMeta(id: "notify", page: .notifications, group: "Alerts", title: "Notify when an agent needs me or finishes",
                    help: "Also covers schedule problems and agent notify calls. Nothing fires for the chat you are looking at.",
                    keywords: "alert banner"),
        SettingMeta(id: "doneFocused", page: .notifications, group: "Alerts", title: "Also notify while Dashy is focused",
                    help: "Done notifications are normally held back while Dashy is the frontmost app."),
        SettingMeta(id: "sound", page: .notifications, group: "Alerts", title: "Sound",
                    help: "A system sound or a file of your own; Silent mutes it.", keywords: "audio ping glass"),
    ]

    // MARK: Agent defaults

    static let defaults: [SettingMeta] = [
        SettingMeta(id: "model", page: .defaults, group: "New agents start with", title: "Model",
                    help: "Used when you don't pick one in the New agent sheet.", keywords: "opus sonnet haiku"),
        SettingMeta(id: "mode", page: .defaults, group: "New agents start with", title: "Mode",
                    help: "How much an agent may do before it asks you.",
                    more: "Accept edits lets it edit files and asks for commands; Plan asks you to approve a plan first; Manual asks for every change; Bypass permissions asks for nothing.",
                    keywords: "permissions accept edits plan"),
        SettingMeta(id: "effort", page: .defaults, group: "New agents start with", title: "Effort",
                    help: "How hard the model thinks. Higher is slower and costs more.", keywords: "thinking reasoning"),
        SettingMeta(id: "isolation", page: .defaults, group: "New agents start with", title: "Isolation",
                    help: "Run in the project folder, or in a fresh jj workspace or git worktree so agents don't collide.",
                    visual: .isolation, keywords: "workspace worktree jj git folder"),
        SettingMeta(id: "focusAll", page: .defaults, group: "Behaviour", title: "Focus mode for every agent",
                    help: "Folds tool calls into one “Worked 14s” line. A single agent can still override it.",
                    visual: .focusMode, keywords: "fold tool calls"),
        SettingMeta(id: "showEffort", page: .defaults, group: "Behaviour", title: "Show effort in the model capsule",
                    help: "A segment after the model name that shows the effort level and opens a menu to change it.",
                    keywords: "effort model capsule header"),
        SettingMeta(id: "quickWait", page: .defaults, group: "Behaviour", title: "Quick agent waits",
                    help: "The countdown on a ⌘K placeholder card before the agent starts. Editing a chip pauses it.",
                    visual: .quickAgent, keywords: "countdown timer cmd k"),
    ]

    // MARK: Providers

    static let providers: [SettingMeta] = [
        SettingMeta(id: "defaultProvider", page: .defaults, group: "New agents start with", title: "Agent",
                    help: "Which agent a new agent runs on, unless you pick another in the New agent sheet.",
                    more: "Claude Code is always on. Turn on OpenCode or add your own ACP agent on the Providers page; this menu appears once more than one is on.",
                    keywords: "provider claude opencode default agent"),
        SettingMeta(id: "quickProvider", page: .defaults, group: "Quick agent", title: "Quick agent runs on",
                    help: "The agent that reads your ⌘K text and picks the folder, model and the rest.",
                    more: "It runs read-only with permissions refused. Claude's helper is also capped at 25 cents; another agent has no hard cap, only a time limit.",
                    keywords: "provider helper cmd k"),
        SettingMeta(id: "quickModel", page: .defaults, group: "Quick agent", title: "Quick agent model",
                    help: "A small, quick model is enough: it only reads your text and fills in the sheet.",
                    keywords: "haiku helper cheap"),
        SettingMeta(id: "providers", page: .providers, group: "Agents", title: "Providers",
                    help: "Turn an agent on, point Dashy at its program, and set what it starts with.",
                    more: "Each agent keeps its own models, modes and sessions. A chat stays on the agent it started on. Dashy never stores an agent's credentials; sign in with the agent's own tool.",
                    keywords: "opencode claude acp agent add custom command"),
        SettingMeta(id: "customProvider", page: .providers, group: "Add an agent", title: "Add another ACP agent",
                    help: "Any agent that speaks the Agent Client Protocol over stdio: give it a name and its command.",
                    keywords: "custom acp command codex gemini"),
    ]

    // MARK: Environment

    static let environment: [SettingMeta] = [
        SettingMeta(id: "adapter", page: .environment, group: "Tools", title: "ACP adapter",
                    help: "Runs one Claude Code session per agent. Dashy finds it itself; set a path only for a custom build.",
                    keywords: "claude-agent-acp path"),
        SettingMeta(id: "claude", page: .environment, group: "Tools", title: "Claude CLI",
                    help: "Must be installed and signed in. Dashy finds it itself.", keywords: "path claude code"),
        SettingMeta(id: "direnv", page: .environment, group: "Project environment", title: "Start agents in the project's direnv environment",
                    help: "Agents see the same tools as your shell (nix flakes, use nix, .envrc).",
                    more: "Runs `direnv export json` in the agent's folder and gives the result to the agent's commands. Dashy's own git and jj calls use it too once an agent in that project has loaded it. A blocked .envrc needs your `direnv allow`, which the agent card offers.",
                    keywords: "nix flake envrc"),
        SettingMeta(id: "dashyTools", page: .environment, group: "Project environment", title: "Give agents the dashy tools",
                    help: "Status line, widgets, notifications and notes, through an MCP server named dashy.",
                    more: "It is passed when an agent starts or resumes, so running agents get it the next time they are resumed.",
                    keywords: "mcp"),
        SettingMeta(id: "workspaces", page: .environment, group: "Folders", title: "Workspaces folder",
                    help: "Where new jj workspaces and git worktrees go. Empty puts them next to the repo.",
                    visual: .workspaces, keywords: "worktree jj git folder path"),
        SettingMeta(id: "roots", page: .environment, group: "Folders", title: "Project roots",
                    help: "Folders scanned for repos, two levels deep. They feed the project picker and the phone's list.",
                    visual: .projectRoots, keywords: "projects scan picker dev"),
    ]

    // MARK: Context & cost

    static let context: [SettingMeta] = [
        SettingMeta(id: "compact", page: .context, group: "Idle compaction", title: "Compact idle agents",
                    help: "Summarise a quiet agent just before its prompt cache expires, so the next message is cheap. Undo any time.",
                    more: "The cache lasts an hour after the last request; Dashy compacts at 54 minutes. Every compaction can be undone from the card or the chat, which brings the full history back in a new session. Files are never touched. Agents on an API key or usage credits get the 5-minute cache and are skipped unless the setting below is on.",
                    visual: .compaction, keywords: "cache tokens summary cost"),
        SettingMeta(id: "compactMin", page: .context, group: "Idle compaction", title: "Only when the context is above",
                    help: "Small conversations aren't worth compacting."),
        SettingMeta(id: "hourCache", page: .context, group: "Cache", title: "Ask for the 1-hour cache",
                    help: "Only matters for agents on an API key or usage credits. It costs more per cache write.",
                    keywords: "prompt cache ttl"),
    ]

    // MARK: Replies & AI

    static let ai: [SettingMeta] = [
        SettingMeta(id: "aiSummaries", page: .ai, group: "On-device AI", title: "One-line summaries on cards",
                    help: "Written by Apple's on-device model; nothing leaves your Mac.", keywords: "apple intelligence"),
        SettingMeta(id: "aiReplies", page: .ai, group: "On-device AI", title: "Suggested quick reply chips",
                    help: "The model proposes a next step as a chip on a finished agent."),
        SettingMeta(id: "aiNames", page: .ai, group: "On-device AI", title: "Workspace names",
                    help: "A short name for a new workspace, from your first message."),
        SettingMeta(id: "aiForkNames", page: .ai, group: "On-device AI", title: "Fork names",
                    help: "A fork gets a short name after its first reply. Off keeps “original (fork)”."),
        SettingMeta(id: "quickReplies", page: .ai, group: "Quick replies", title: "Show quick replies on cards",
                    help: "Chips that slide up on a hovered card. Edit them below.", visual: .quickReplies, keywords: "chips prompts"),
    ]

    // MARK: Links

    static let links: [SettingMeta] = [
        SettingMeta(id: "linkGroups", page: .links, group: "Groups", title: "Link groups",
                    help: "A link goes under the first rule whose regex matches. Order is the groups' order; the rest go under Other.",
                    visual: .linkGroups, keywords: "rules regex"),
        SettingMeta(id: "lookups", page: .links, group: "Title lookups", title: "Look up titles and status",
                    help: "Uses your own gh, jira and confluence logins; only the link is passed to them.",
                    keywords: "title status"),
        SettingMeta(id: "gh", page: .links, group: "Title lookups", title: "GitHub CLI",
                    help: "GitHub links fall back to their URL label when it is missing.", keywords: "gh path"),
        SettingMeta(id: "jira", page: .links, group: "Title lookups", title: "Jira CLI",
                    help: "Jira links fall back to the ticket key when it is missing.", keywords: "path"),
        SettingMeta(id: "confluence", page: .links, group: "Title lookups", title: "Confluence CLI",
                    help: "Confluence links fall back to fetching the page when it is missing.", keywords: "path"),
        SettingMeta(id: "jiraSite", page: .links, group: "Title lookups", title: "Jira site",
                    help: "Leave empty to match any host with /browse/KEY-123.", keywords: "atlassian host"),
        SettingMeta(id: "webTitles", page: .links, group: "Title lookups", title: "Fetch titles of other pages",
                    help: "Other pages are fetched over HTTP. Turn it off to keep links from being visited.", keywords: "web http"),
        SettingMeta(id: "linkStatus", page: .links, group: "Title lookups", title: "Show status next to PRs and tickets",
                    help: "A small chip such as merged or In Progress.", visual: .linkStatus, keywords: "chips"),
        SettingMeta(id: "linkHide", page: .links, group: "Title lookups", title: "Hide links matching",
                    help: "A regex; matching links are left out of the list.", keywords: "regex localhost"),
    ]

    // MARK: Voice

    static let voice: [SettingMeta] = [
        SettingMeta(id: "voiceList", page: .voice, group: "Voice", title: "Voice",
                    help: "Which voice reads replies aloud. Enhanced and Premium ones are a free download in System Settings.",
                    keywords: "speech tts samantha listen"),
        SettingMeta(id: "voiceSpeed", page: .voice, group: "Speed", title: "Speed",
                    help: "0.5× to 3×. It changes while a message is read, so tune it by ear.", keywords: "tts rate"),
        SettingMeta(id: "voiceHighlight", page: .voice, group: "While reading", title: "Highlight",
                    help: "What is marked in the chat as it is read."),
        SettingMeta(id: "voiceFollow", page: .voice, group: "While reading", title: "Scroll the chat along",
                    help: "The chat follows the voice until you scroll by hand."),
        SettingMeta(id: "voiceCode", page: .voice, group: "While reading", title: "Code blocks and tables",
                    help: "Skipped, or announced as “code block” or “table”."),
    ]

    // MARK: Phone remote

    static let remote: [SettingMeta] = [
        SettingMeta(id: "remoteOn", page: .remote, group: "Phone", title: "Let paired phones connect",
                    help: "Off closes the listener. Paired phones stay paired.", keywords: "android web client server"),
        SettingMeta(id: "remotePort", page: .remote, group: "Phone", title: "Port",
                    help: "The port phones connect to on your network (1024 to 65535)."),
        SettingMeta(id: "iroh", page: .remote, group: "Phone", title: "Also reach it from anywhere (iroh)",
                    help: "End-to-end encrypted over public relays. No setup and no port forwarding.", keywords: "relay away"),
        SettingMeta(id: "irohOnly", page: .remote, group: "Phone", title: "iroh only",
                    help: "Listen on this Mac alone so nothing travels unencrypted. LAN and Tailscale access stop working.",
                    visual: .iroh, keywords: "loopback 127.0.0.1 tailscale"),
        SettingMeta(id: "shell", page: .remote, group: "Paired phones", title: "Shell commands (per phone)",
                    help: "Lets that phone run !commands on your Mac, as you. Off unless you turn it on here.",
                    keywords: "bang audit"),
    ]

    // MARK: Debugging

    static let debugging: [SettingMeta] = [
        SettingMeta(id: "watchdog", page: .debugging, group: "Freeze watchdog", title: "Catch freezes",
                    help: "Records the main thread's call stack whenever the window stalls for over 0.75 s.",
                    more: "A tiny check runs four times a second; nothing is sent anywhere. Recordings go to ~/Library/Logs/dashy/hangs/.",
                    keywords: "hang stall slow"),
        SettingMeta(id: "dataFolder", page: .debugging, group: "Data", title: "Open data folder",
                    help: "state.json, notes and schedules live here.", keywords: "application support state"),
        SettingMeta(id: "resetAll", page: .debugging, group: "Data", title: "Reset all settings",
                    help: "Puts every setting back to its default, except the phone remote. Agents, notes and schedules are kept.", keywords: "defaults factory"),
    ]
}
