import AppKit
import DashyCore
import Foundation

/// Settings → Health's state: the latest probe results, turned into rows, plus what the buttons do. Probing never
/// shows a macOS dialog; only Allow and Check do.
@MainActor @Observable
final class HealthModel {
    private let store: AgentStore
    private(set) var snapshot: HealthSnapshot?
    private(set) var rows: [HealthRow] = []
    private(set) var refreshing = false
    /// Desktop, Documents, Downloads results from the last Check (kept across rechecks).
    private var folders: [String: PermissionState] = [:]
    /// The Automation row is expanded into its app list.
    var automationOpen = false
    /// A scene or test supplied the snapshot; no probing.
    private var fixture = false
    private var lastRefresh: Date?
    private var task: Task<Void, Never>?

    init(store: AgentStore) { self.store = store }

    /// A Needed row that is red: what the banner on Overview shows.
    var blocking: HealthRow? { Health.blockingProblem(rows) }

    func load(fixture s: HealthSnapshot) {
        fixture = true
        snapshot = s
        rows = Health.rows(s)
    }

    /// Probe again. `minInterval` skips it when the last probe is newer (the banner's checks on activation).
    func refresh(minInterval: TimeInterval = 0) {
        guard !fixture, !refreshing else { return }
        if minInterval > 0, let last = lastRefresh, Date().timeIntervalSince(last) < minInterval { return }
        refreshing = true
        let settings = store.settings
        let folders = self.folders
        // A provider is "needed" when it is the default or the quick agent's: a problem there stops agents from starting.
        let needed: Set<ProviderID> = [settings.defaultProviderID, settings.quickProviderID]
        let others = settings.enabledProviders.filter { $0.kind != .claude }.map { ($0, needed.contains($0.id)) }
        task = Task { [weak self] in
            let s = await SystemHealth.gather(roots: settings.projectRootPaths, adapterOverride: settings.adapterPath,
                                              claudeOverride: settings.claudePath,
                                              remoteOn: settings.remoteEnabled ?? false, folders: folders,
                                              providers: others, claudeNeeded: needed.contains(.claude))
            guard let self else { return }
            self.snapshot = s
            self.rows = Health.rows(s)
            self.lastRefresh = Date()
            self.refreshing = false
        }
    }

    func perform(_ action: HealthAction) {
        switch action {
        case .request(let p): allow(p)
        case .openPane(let p): openPane(p)
        case .signIn: openClaudeLogin()
        case .signInProvider(let id): openProviderLogin(id)
        case .checkFolders:
            Task { [weak self] in
                // Listing a guarded folder blocks while macOS shows its dialog, so not on the main actor.
                let result = await Task.detached { SystemHealth.checkFolders() }.value
                self?.folders = result
                self?.refresh()
            }
        case .chooseAutomation: automationOpen.toggle()
        }
    }

    private static let askedKey = "dashy.health.asked."

    /// Accessibility and Screen Recording show their dialog once; after that only System Settings can change them.
    private func allow(_ p: HealthPermission) {
        let key = Self.askedKey + p.rawValue
        let askedBefore = UserDefaults.standard.bool(forKey: key)
        if (p == .accessibility || p == .screenRecording), askedBefore { openPane(p); return }
        UserDefaults.standard.set(true, forKey: key)
        Task { [weak self] in
            await SystemHealth.request(p)
            self?.refresh()
        }
    }

    func openPane(_ p: HealthPermission) {
        if let url = URL(string: p.paneURL) { NSWorkspace.shared.open(url) }
    }

    /// Ask macOS for control of one app. It has to be running to be asked, so it is started in the background first.
    func allowAutomation(_ target: AutomationTarget) {
        if target.state == .denied { openPane(.automation); return }
        Task { [weak self] in
            if !target.running, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID) {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                cfg.hides = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                try? await Task.sleep(for: .seconds(2))
            }
            _ = await Task.detached { SystemHealth.automation(target.bundleID, ask: true) }.value
            self?.refresh()
        }
    }

    /// Terminal at `claude auth login`, through a `.command` file so no Apple Events permission is involved.
    private func openClaudeLogin() {
        let claude = snapshot?.claudePath ?? "claude"
        let path = NSTemporaryDirectory() + "dashy-claude-login.command"
        let quoted = "'" + claude.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/zsh -l\n\(quoted) auth login\necho\necho 'You can close this window.'\n"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Terminal at another provider's sign-in command (opencode: `opencode auth login`).
    private func openProviderLogin(_ id: ProviderID) {
        guard let p = snapshot?.providers.first(where: { $0.id == id }), p.kind == .opencode else { return }
        let path = NSTemporaryDirectory() + "dashy-\(id.rawValue)-login.command"
        let quoted = "'" + (p.path ?? "opencode").replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/zsh -l\n\(quoted) auth login\necho\necho 'You can close this window.'\n"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// The list as plain text, for pasting into an issue.
    func report() -> String {
        var lines = ["Dashy health"]
        for r in rows {
            let mark = switch r.state { case .ok: "ok"; case .problem: "PROBLEM"; case .off: "off"; case .unknown: "?" }
            lines.append("[\(mark)] \(r.title): \(r.detail)" + (r.chip.map { " (\($0))" } ?? ""))
        }
        return lines.joined(separator: "\n")
    }
}
