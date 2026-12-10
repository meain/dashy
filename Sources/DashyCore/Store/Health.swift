import Foundation

/// Settings → Health: what Dashy needs to run, whether it can work in the project roots, and which optional macOS
/// permissions the user has turned on for agents. This file is the pure part: a `HealthSnapshot` of probe results
/// goes in, a list of `HealthRow`s comes out. `SystemHealth` (HealthProbes.swift) fills the snapshot.

/// The permissions the Optional list offers.
public enum HealthPermission: String, CaseIterable, Sendable {
    case notifications, calendar, reminders, contacts, photos, accessibility, screenRecording, fullDiskAccess
    case automation, folders, appleIntelligence, localNetwork

    /// The System Settings pane that holds it.
    public var paneURL: String {
        switch self {
        case .notifications: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case .calendar: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        case .reminders: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"
        case .contacts: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts"
        case .photos: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"
        case .accessibility: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .fullDiskAccess: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .automation: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .folders: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
        case .appleIntelligence: "x-apple.systempreferences:com.apple.Siri-Settings.extension"
        case .localNetwork: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        }
    }
}

/// What macOS says about one permission.
public enum PermissionState: Sendable, Equatable {
    case allowed
    /// Never asked: a request shows the system dialog.
    case notAsked
    /// Refused (or not granted and not requestable): only System Settings can change it.
    case denied
    /// No way to tell.
    case unknown
    /// The feature itself isn't there (Apple Intelligence on an unsupported Mac); `reason` says why.
    case unavailable(reason: String)
}

/// Whether Dashy can use one project root.
public enum RootAccess: Sendable, Equatable {
    case ok, missing, cannotRead, cannotWrite
}

/// An app Dashy can ask to control (the Automation permission is per target app).
public struct AutomationTarget: Sendable, Equatable, Identifiable {
    public var name: String
    public var bundleID: String
    public var state: PermissionState
    public var running: Bool
    public var id: String { bundleID }
    public init(name: String, bundleID: String, state: PermissionState, running: Bool) {
        self.name = name; self.bundleID = bundleID; self.state = state; self.running = running
    }
}

/// One provider other than Claude, as Health sees it (Claude's own fields stay on the snapshot).
public struct ProviderHealth: Sendable, Equatable, Identifiable {
    public var id: ProviderID
    public var name: String
    public var kind: ProviderKind
    /// The default provider or the quick agent's: a problem here blocks starting agents.
    public var needed: Bool
    public var path: String?
    public var version: String?
    /// nil = couldn't tell.
    public var signedIn: Bool?

    public init(id: ProviderID, name: String, kind: ProviderKind, needed: Bool, path: String? = nil, version: String? = nil,
                signedIn: Bool? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.needed = needed
        self.path = path; self.version = version; self.signedIn = signedIn
    }
}

/// Everything the Health rows are built from. Plain values, so the row logic is testable without a Mac's state.
public struct HealthSnapshot: Sendable, Equatable {
    public var nodePath: String?
    public var adapterPath: String?
    public var adapterVersion: String?
    public var claudePath: String?
    /// nil = couldn't tell (old CLI, timeout).
    public var claudeSignedIn: Bool?
    public var hasJJ = false
    public var hasGit = false
    public var roots: [(path: String, access: RootAccess)] = []
    public var permissions: [HealthPermission: PermissionState] = [:]
    public var automation: [AutomationTarget] = []
    /// Desktop, Documents, Downloads by name; absent until the user pressed Check.
    public var folders: [String: PermissionState] = [:]
    /// Phone remote is running, so the Local Network row is shown.
    public var remoteOn = false
    /// The providers that are on, besides Claude.
    public var providers: [ProviderHealth] = []
    /// Claude is the default or quick-agent provider (or the only one): its rows can block. Otherwise they are "optional".
    public var claudeNeeded = true

    public init() {}

    public static func == (a: HealthSnapshot, b: HealthSnapshot) -> Bool {
        a.nodePath == b.nodePath && a.adapterPath == b.adapterPath && a.adapterVersion == b.adapterVersion
            && a.claudePath == b.claudePath && a.claudeSignedIn == b.claudeSignedIn && a.hasJJ == b.hasJJ
            && a.hasGit == b.hasGit && a.roots.map(\.path) == b.roots.map(\.path)
            && a.roots.map(\.access) == b.roots.map(\.access) && a.permissions == b.permissions
            && a.automation == b.automation && a.folders == b.folders && a.remoteOn == b.remoteOn
            && a.providers == b.providers && a.claudeNeeded == b.claudeNeeded
    }
}

/// What a row's button does. The app performs it (dialogs, System Settings, a terminal need AppKit).
public enum HealthAction: Sendable, Equatable {
    /// Show the system dialog for the permission.
    case request(HealthPermission)
    /// Open the permission's System Settings pane.
    case openPane(HealthPermission)
    /// Open a terminal at `claude auth login`.
    case signIn
    /// Open a terminal at another provider's sign-in command (`opencode auth login`).
    case signInProvider(ProviderID)
    /// List Desktop, Documents and Downloads (macOS asks the first time).
    case checkFolders
    /// Expand the Automation app list.
    case chooseAutomation
}

public struct HealthRow: Identifiable, Sendable, Equatable {
    public enum Tier: Sendable { case needed, root, optional, remote }
    public enum State: Sendable { case ok, problem, off, unknown }

    public var id: String
    public var tier: Tier
    public var title: String
    /// What it is used for, or what is wrong.
    public var detail: String
    public var state: State
    /// Small chip text ("Allowed", "Can't be checked").
    public var chip: String?
    public var action: HealthAction?
    public var actionLabel: String?
    /// Rows for the Optional list that are on.
    public var isOn: Bool { state == .ok }
}

public enum Health {
    /// Folders macOS guards with its own prompt.
    public static let protectedFolders = ["Desktop", "Documents", "Downloads"]

    public static func rows(_ s: HealthSnapshot) -> [HealthRow] {
        var out: [HealthRow] = []
        out += neededRows(s)
        out += rootRows(s)
        out += optionalRows(s)
        if s.remoteOn { out.append(localNetworkRow(s)) }
        return out
    }

    // MARK: Needed

    static func neededRows(_ s: HealthSnapshot) -> [HealthRow] {
        var out: [HealthRow] = []
        let nodeUse = "Runs the ACP adapter, which connects Dashy to Claude Code."
        out.append(HealthRow(
            id: "node", tier: .needed, title: "Node",
            detail: s.nodePath == nil ? "Not found on your login PATH. \(nodeUse) Install node and recheck." : nodeUse,
            state: s.nodePath == nil ? .problem : .ok))

        if s.adapterPath == nil {
            out.append(HealthRow(
                id: "adapter", tier: .needed, title: "ACP adapter",
                detail: "Not installed. Run scripts/install-adapter.sh from the Dashy repo, or set its path in Settings → Environment.",
                state: .problem))
        } else {
            let v = s.adapterVersion.map { " \($0)" } ?? ""
            out.append(HealthRow(id: "adapter", tier: .needed, title: "ACP adapter\(v)",
                                 detail: "Connects Dashy to Claude Code.", state: .ok))
        }

        if s.claudePath == nil {
            out.append(HealthRow(
                id: "claude", tier: .needed, title: "claude CLI",
                detail: "Not found on your login PATH. Agents are Claude Code sessions, so none can start. Install it or set its path in Settings → Environment.",
                state: .problem))
        } else if s.claudeSignedIn == false {
            out.append(HealthRow(
                id: "claude", tier: .needed, title: "claude CLI",
                detail: "Installed, but not signed in. Agents can't start until you sign in.",
                state: .problem, action: .signIn, actionLabel: "Open terminal"))
        } else if s.claudeSignedIn == nil {
            out.append(HealthRow(
                id: "claude", tier: .needed, title: "claude CLI",
                detail: "Installed. Couldn't tell whether you are signed in.", state: .unknown))
        } else {
            out.append(HealthRow(id: "claude", tier: .needed, title: "claude CLI",
                                 detail: "Installed and signed in.", state: .ok))
        }

        if !s.claudeNeeded {
            // Claude isn't the agent in use: a missing piece is worth knowing, not worth a red badge.
            for i in out.indices where out[i].state == .problem {
                out[i].state = .unknown
                out[i].detail = "Not needed by your default agent. " + out[i].detail
                out[i].action = nil
                out[i].actionLabel = nil
            }
        }
        out += s.providers.map(providerRow)

        let vcsName = s.hasJJ && s.hasGit ? "jj and git" : s.hasJJ ? "jj" : s.hasGit ? "git" : "jj or git"
        out.append(HealthRow(
            id: "vcs", tier: .needed, title: vcsName,
            detail: s.hasJJ || s.hasGit
                ? "Diffs, Review and workspaces. One of them is enough."
                : "Neither is installed. Diffs, Review and workspaces need one of them.",
            state: s.hasJJ || s.hasGit ? .ok : .problem))
        return out
    }

    static func providerRow(_ p: ProviderHealth) -> HealthRow {
        let id = "provider:\(p.id.rawValue)"
        let version = p.version.map { " \($0)" } ?? ""
        guard p.path != nil else {
            let what = p.kind == .opencode ? "Not found on your login PATH. Install it, or set its path in Settings → Providers."
                : "The command isn't found. Check it in Settings → Providers."
            return HealthRow(id: id, tier: .needed, title: p.name, detail: p.needed ? what : "Optional. " + what,
                             state: p.needed ? .problem : .unknown)
        }
        if p.signedIn == false {
            return HealthRow(id: id, tier: .needed, title: p.name + version,
                             detail: "Installed, but not signed in.", state: p.needed ? .problem : .unknown,
                             action: p.kind == .opencode ? .signInProvider(p.id) : nil,
                             actionLabel: p.kind == .opencode ? "Open terminal" : nil)
        }
        var detail = "Installed."
        if p.signedIn == true { detail = "Installed and signed in." }
        else if p.kind == .opencode { detail = "Installed. No saved sign-in found; free models work without one." }
        var row = HealthRow(id: id, tier: .needed, title: p.name + version, detail: detail, state: p.signedIn == true ? .ok : .unknown)
        if p.signedIn != true, p.kind == .opencode { row.action = .signInProvider(p.id); row.actionLabel = "Sign in" }
        if p.signedIn == nil, p.kind != .opencode { row.state = .ok }
        return row
    }

    // MARK: Project roots

    static func rootRows(_ s: HealthSnapshot) -> [HealthRow] {
        s.roots.map { root in
            let (state, detail): (HealthRow.State, String) = switch root.access {
            case .ok: (.ok, "Dashy can read and write here.")
            case .missing: (.unknown, "Missing, so the project picker skips it.")
            case .cannotRead: (.problem, "Dashy can't read this folder, so agents there can't work with files.")
            case .cannotWrite: (.problem, "Dashy can read this folder but not write to it, so agents there can't save changes.")
            }
            let guarded = state == .problem && isProtected(root.path)
            return HealthRow(id: "root:\(root.path)", tier: .root, title: tildify(root.path), detail: detail, state: state,
                             action: guarded ? .openPane(.folders) : nil, actionLabel: guarded ? "Allow…" : nil)
        }
    }

    /// Under Desktop, Documents or Downloads in the home folder.
    public static func isProtected(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        protectedFolders.contains { path == "\(home)/\($0)" || path.hasPrefix("\(home)/\($0)/") }
    }

    static func tildify(_ path: String, home: String = NSHomeDirectory()) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Optional

    static func optionalRows(_ s: HealthSnapshot) -> [HealthRow] {
        func perm(_ p: HealthPermission, _ title: String, _ use: String, unknownChip: String = "Can't tell") -> HealthRow {
            let st = s.permissions[p] ?? .unknown
            var row = HealthRow(id: p.rawValue, tier: .optional, title: title, detail: use, state: .off)
            switch st {
            case .allowed: row.state = .ok; row.chip = "Allowed"
            case .notAsked: row.action = .request(p); row.actionLabel = "Allow…"
            case .denied: row.action = .openPane(p); row.actionLabel = "Open Settings"
            case .unknown: row.state = .unknown; row.chip = unknownChip
            case .unavailable(let why): row.detail = "\(use) \(why)"; row.action = .openPane(p); row.actionLabel = "Open Settings"
            }
            return row
        }
        var out: [HealthRow] = []
        out.append(perm(.notifications, "Notifications", "Tells you when an agent needs you or has finished."))
        out.append(perm(.calendar, "Calendar", "Lets agents read your calendar. Without it, calendar lookups they run fail."))
        out.append(perm(.reminders, "Reminders", "Lets agents read and add reminders."))
        out.append(perm(.contacts, "Contacts", "Lets agents look up your contacts."))
        out.append(perm(.photos, "Photos", "Lets agents read your photo library."))
        out.append(perm(.accessibility, "Accessibility", "Lets agents press keys and click in other apps through scripts."))
        out.append(perm(.screenRecording, "Screen Recording", "Lets agents take screenshots of your screen to look at a UI."))
        out.append(perm(.fullDiskAccess, "Full Disk Access",
                        "Lets agents read protected data such as Mail and Safari, and any folder without asking."))
        out.append(automationRow(s))
        out.append(foldersRow(s))
        var ai = perm(.appleIntelligence, "Apple Intelligence", "On-device summaries and suggested replies.")
        if ai.state == .ok { ai.chip = "Available" }
        out.append(ai)
        return out
    }

    static func automationRow(_ s: HealthSnapshot) -> HealthRow {
        let allowed = s.automation.filter { $0.state == .allowed }.map(\.name)
        var row = HealthRow(id: "automation", tier: .optional, title: "Automation",
                            detail: "Lets agents control other apps, such as Finder or Mail. macOS asks once per app.",
                            state: allowed.isEmpty ? .off : .ok)
        row.chip = allowed.isEmpty ? nil : allowed.joined(separator: ", ")
        row.action = .chooseAutomation
        row.actionLabel = "Choose apps…"
        return row
    }

    static func foldersRow(_ s: HealthSnapshot) -> HealthRow {
        let known = protectedFolders.compactMap { name in s.folders[name].map { (name, $0) } }
        let denied = known.filter { $0.1 != .allowed }.map(\.0)
        var row = HealthRow(id: "folders", tier: .optional, title: "Desktop, Documents, Downloads",
                            detail: "Lets agents work in these folders.", state: .off)
        if known.count == protectedFolders.count, denied.isEmpty {
            row.state = .ok; row.chip = "Allowed"
        } else if !known.isEmpty {
            row.chip = denied.isEmpty ? nil : denied.joined(separator: ", ") + " not allowed"
            row.action = denied.isEmpty ? .checkFolders : .openPane(.folders)
            row.actionLabel = denied.isEmpty ? "Check…" : "Open Settings"
        } else {
            row.action = .checkFolders
            row.actionLabel = "Check…"
        }
        return row
    }

    // MARK: Phone remote

    static func localNetworkRow(_ s: HealthSnapshot) -> HealthRow {
        HealthRow(id: "localNetwork", tier: .remote, title: "Local Network",
                  detail: "Lets your phone find this Mac on the same Wi-Fi. macOS gives no way to check it from here.",
                  state: .unknown, chip: "Can't be checked", action: .openPane(.localNetwork), actionLabel: "Open Settings")
    }

    // MARK: Summaries

    /// A Needed row that is red: the only thing that raises the banner on Overview.
    public static func blockingProblem(_ rows: [HealthRow]) -> HealthRow? {
        rows.first { $0.tier == .needed && $0.state == .problem }
    }

    public static func problemCount(_ rows: [HealthRow]) -> Int {
        rows.filter { ($0.tier == .needed || $0.tier == .root) && $0.state == .problem }.count
    }

    /// "2 allowed · 9 off" for the Optional heading.
    public static func optionalSummary(_ rows: [HealthRow]) -> String {
        let optional = rows.filter { $0.tier == .optional }
        let on = optional.filter(\.isOn).count
        return "\(on) allowed · \(optional.count - on) off"
    }
}
