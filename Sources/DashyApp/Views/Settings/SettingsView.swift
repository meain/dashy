import AppKit
import DashyCore
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, notifications, shortcuts
    case defaults, providers, environment, context, ai
    case links, voice, remote
    case health, debugging
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .notifications: "Notifications"
        case .shortcuts: "Shortcuts"
        case .defaults: "Defaults"
        case .providers: "Providers"
        case .environment: "Environment"
        case .context: "Context & cost"
        case .ai: "Replies & AI"
        case .links: "Links"
        case .voice: "Voice"
        case .remote: "Phone remote"
        case .health: "Health"
        case .debugging: "Debugging"
        }
    }

    /// One line under the page title.
    var subtitle: String {
        switch self {
        case .general: "Menu bar, power and notes."
        case .appearance: "Fonts, text size and how chats look."
        case .notifications: "When Dashy pings you."
        case .shortcuts: "Rebind any key."
        case .defaults: "What a new agent starts with."
        case .providers: "The agents Dashy can run, and what each starts with."
        case .environment: "The tools, folders and shell an agent sees."
        case .context: "Keep long conversations cheap."
        case .ai: "Summaries, names and quick-reply chips."
        case .links: "How links in chats are grouped and titled."
        case .voice: "Reading replies aloud."
        case .remote: "The Android app and web client."
        case .health: "What Dashy needs to run, and what you can switch on."
        case .debugging: "Freeze recording and reset."
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "textformat"
        case .notifications: "bell"
        case .shortcuts: "keyboard"
        case .defaults: "cpu"
        case .providers: "square.stack.3d.up"
        case .environment: "terminal"
        case .context: "gauge.with.dots.needle.33percent"
        case .ai: "sparkles"
        case .links: "link"
        case .voice: "speaker.wave.2"
        case .remote: "iphone"
        case .health: "checkmark.shield"
        case .debugging: "ladybug"
        }
    }

    /// Words the sidebar search matches besides the title and the settings' own text.
    var keywords: String {
        switch self {
        case .shortcuts: "keyboard keys keybindings hotkeys cheat sheet notes review chat conflicts"
        case .providers: "agent opencode claude acp custom command codex gemini provider"
        case .health: "doctor permissions calendar reminders contacts photos accessibility screen recording full disk access automation folders desktop documents downloads node adapter claude sign in login local network notifications apple intelligence"
        default: ""
        }
    }

    static let groups: [(title: String, pages: [SettingsPage])] = [
        ("Dashy", [.general, .appearance, .notifications, .shortcuts]),
        ("Agents", [.defaults, .providers, .environment, .context, .ai]),
        ("Integrations", [.links, .voice, .remote]),
        ("Maintenance", [.health, .debugging]),
    ]

    static func matching(_ query: String) -> [SettingsPage] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return allCases }
        return allCases.filter { p in
            ([p.title, p.keywords] + SettingsCatalog.all.filter { $0.page == p }.map { $0.title + " " + $0.help + " " + $0.keywords })
                .joined(separator: " ").lowercased().contains(q)
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var page: SettingsPage = SettingsPage(rawValue: UserDefaults.standard.string(forKey: "settingsPage") ?? "") ?? .general
    @ViewState private var query = ""
    @ViewState private var target: String?
    /// Snapshot scenes: start on a page, with a query typed, with every fold open.
    var startPage: SettingsPage?
    var startQuery = ""
    var openAll = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.line).frame(width: 1)
            content
        }
        .frame(minWidth: 760, idealWidth: 860, maxWidth: .infinity, minHeight: 520, idealHeight: 640, maxHeight: .infinity)
        .environment(\.settingOpenAll, openAll)
        .onAppear {
            if let startPage { page = startPage }
            if !startQuery.isEmpty { query = startQuery }
            takePageRequest()
        }
        .onChange(of: model.settingsPageRequest) { takePageRequest() }
        .onChange(of: page) { UserDefaults.standard.set(page.rawValue, forKey: "settingsPage") }
    }

    /// The command palette asks for a page by name.
    private func takePageRequest() {
        guard let p = model.settingsPageRequest else { return }
        page = p
        query = ""
        model.settingsPageRequest = nil
        // A page-level request from ⌘K can carry the setting to land on.
        if let id = model.settingsTargetRequest {
            model.settingsTargetRequest = nil
            target = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                target = id
            }
        }
    }

    private func go(_ p: SettingsPage) {
        page = p
        query = ""
        target = nil
    }

    private func jump(_ m: SettingMeta) {
        page = m.page
        query = ""
        target = m.id
    }

    // MARK: Sidebar

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var sidebar: some View {
        let hits = SettingsCatalog.matching(query)
        let pageHits = Set(SettingsPage.matching(query))
        let blocked = model.health.rows.filter { $0.tier == .needed && $0.state == .problem }.count
        return ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Icon("magnifyingglass", size: .small, role: .faint)
                    TextField("", text: $query, prompt: Text("Search settings"))
                        .textFieldStyle(.plain).font(Typo.ui(size: 12))
                        .onSubmit { if let m = hits.first { jump(m) } else if let p = SettingsPage.allCases.first(where: pageHits.contains) { go(p) } }
                    if searching {
                        IconButton("xmark.circle.fill", help: "Clear", size: .small, role: .faint) { query = "" }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .padding(.bottom, 4)
                ForEach(SettingsPage.groups, id: \.title) { group in
                    Text(group.title.uppercased()).font(Typo.ui(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                        .padding(.leading, 8).padding(.top, 10).padding(.bottom, 2)
                    ForEach(group.pages) { p in
                        row(p, count: searching ? hits.filter { $0.page == p }.count : 0,
                            dim: searching && !pageHits.contains(p), badge: p == .health && !searching ? blocked : 0)
                    }
                }
            }
            .padding(10)
        }
        .frame(width: 196)
    }

    private func row(_ p: SettingsPage, count: Int, dim: Bool, badge: Int) -> some View {
        let on = page == p && !searching
        return Button { go(p) } label: { HStack(spacing: 7) {
            Image(systemName: p.icon).font(Typo.ui(size: 11)).frame(width: 14)
            Text(p.title).font(Typo.ui(size: 12.5))
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)").font(Typo.ui(size: 10, weight: .semibold))
                    .padding(.horizontal, 5).background(Capsule().fill(on ? Color.white : Color.accentColor.opacity(0.14)))
                    .foregroundStyle(Color.accentColor)
            }
            if badge > 0 {
                Text("\(badge)").font(Typo.ui(size: 10, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).background(Capsule().fill(Palette.need))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .foregroundStyle(on ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : Color.clear))
        .opacity(dim ? 0.35 : 1)
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if searching {
            results
        } else {
            switch page {
            case .general: GeneralPage(target: $target)
            case .appearance: AppearancePage(target: $target)
            case .notifications: NotificationsPage(target: $target)
            case .shortcuts: ShortcutsPage()
            case .defaults: DefaultsPage(target: $target)
            case .providers: ProvidersPage(target: $target)
            case .environment: EnvironmentPage(target: $target)
            case .context: ContextPage(target: $target)
            case .ai: RepliesAIPage(target: $target)
            case .links: LinksPage(target: $target)
            case .voice: VoicePage(target: $target)
            case .remote: RemotePage(target: $target)
            case .health: HealthPage()
            case .debugging: DebuggingPage(target: $target)
            }
        }
    }

    private var results: some View {
        let hits = SettingsCatalog.matching(query)
        let pages = SettingsPage.matching(query).filter { p in !hits.contains { $0.page == p } }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hits.isEmpty && pages.isEmpty ? "Nothing matches" : "\(hits.count) result\(hits.count == 1 ? "" : "s")")
                        .font(Typo.ui(size: 20, weight: .semibold))
                    Text(hits.isEmpty && pages.isEmpty ? "Try a shorter word, or a setting's name." : "Click a result to jump to it.")
                        .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                }
                if !hits.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { i, m in
                            if i > 0 { Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1) }
                            Button { jump(m) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.title).font(Typo.ui(size: 13, weight: .medium))
                                    Text(LocalizedStringKey(m.help)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                                    Text("\(m.page.title) · \(m.group)").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 9).padding(.horizontal, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .card()
                }
                if !pages.isEmpty {
                    Text("Pages").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        ForEach(pages) { p in
                            Button { go(p) } label: {
                                HStack { Icon(p.icon, size: .regular); Text(p.title); Spacer(minLength: 0) }
                                    .padding(.vertical, 8).padding(.horizontal, 12).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .card()
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
