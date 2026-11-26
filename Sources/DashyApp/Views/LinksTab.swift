import AppKit
import DashyCore
import SwiftUI

/// Links from the conversation: each once, newest mention first inside the groups the Settings rules make,
/// titled by the transcript, else by what `gh`, `jira` or the page itself said.
struct LinksTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    enum Mode: String, CaseIterable {
        case all = "All", turn = "This turn", needsTitle = "Needs title"
    }

    @ViewState private var mode: Mode = .all
    @ViewState private var query = ""
    @ViewState private var hovered: String?

    var body: some View {
        let store = model.store
        let items = visible(agent.linkItems)
        let byUrl = Dictionary(uniqueKeysWithValues: items.map { ($0.url, $0) })
        let groups = LinkClassifier.group(items.map(\.url), rules: store.settings.effectiveLinkRules)
        VStack(spacing: 0) {
            toolbar(items)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { g in
                        SectionHeader(g.name, trailing: "\(g.urls.count)")
                            .padding(.top, 12).padding(.bottom, 4)
                        Divider()
                        // Pinned links first, otherwise the newest mention first.
                        let urls = g.urls.filter { store.pinnedLinks.contains($0) } + g.urls.filter { !store.pinnedLinks.contains($0) }
                        ForEach(urls, id: \.self) { u in if let item = byUrl[u] { row(item) } }
                    }
                    if items.isEmpty {
                        Text(agent.linkItems.isEmpty ? "No links." : "No links match.")
                            .font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(.top, 14)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .onAppear { store.lookUpLinks(agent.linkItems) }
        .onChange(of: agent.linkItems) { _, items in store.lookUpLinks(items) }
    }

    // MARK: Filtering

    private func visible(_ all: [LinkItem]) -> [LinkItem] {
        let store = model.store
        let hide = store.settings.linkHideRegex.flatMap { $0.isEmpty ? nil : try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return all.filter { item in
            if store.hiddenLinks.contains(item.url) { return false }
            if let hide, hide.firstMatch(in: item.url, range: NSRange(item.url.startIndex..., in: item.url)) != nil { return false }
            switch mode {
            case .all: break
            case .turn: if agent.linkLatestTurn == 0 || item.lastTurn != agent.linkLatestTurn { return false }
            case .needsTitle: if shownTitle(item) != nil { return false }
            }
            return q.isEmpty || (shownTitle(item) ?? "").lowercased().contains(q) || item.url.lowercased().contains(q)
        }
    }

    /// The title to show and whether a lookup supplied it. `gh` and `jira` know the real title, so they beat the
    /// transcript's; a fetched page title only replaces a weak one ("#1410", "here").
    private func resolvedTitle(_ item: LinkItem) -> (title: String, looked: Bool)? {
        let meta = model.store.linkMeta[item.url]
        let found = meta.flatMap { $0.failed ? nil : $0.title }
        if let t = item.title {
            if let found, meta?.source != "web" || LinkLookup.isWeakTitle(t, url: item.url) { return (found, true) }
            return (t, false)
        }
        return found.map { ($0, true) }
    }

    private func shownTitle(_ item: LinkItem) -> String? { resolvedTitle(item)?.title }

    // MARK: Toolbar

    private func toolbar(_ items: [LinkItem]) -> some View {
        let store = model.store
        return HStack(spacing: 6) {
            ForEach(Mode.allCases, id: \.self) { m in chip(m) }
            TextField("Filter by title or URL", text: $query)
                .textFieldStyle(.plain).font(Typo.ui(size: 11.5))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.line))
            if !store.hiddenLinks.isEmpty {
                Button { store.hiddenLinks = [] } label: {
                    Text("\(store.hiddenLinks.count) hidden · Show").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
                .buttonStyle(.dashyBorderless)
            }
            Button { copy(items.map { markdown($0) }.map { "- \($0)" }.joined(separator: "\n")) } label: {
                Text("Copy all").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
            .buttonStyle(.dashyBorderless).disabled(items.isEmpty).help("Copy the links shown as a markdown list")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func chip(_ m: Mode) -> some View {
        let count = visibleCount(m)
        let on = mode == m
        return Text(count.map { "\(m.rawValue) \($0)" } ?? m.rawValue)
            .font(Typo.ui(size: 11)).foregroundStyle(on ? Color.accentColor : .secondary)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Palette.accentSoft : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor : Palette.line))
            .contentShape(Rectangle())
            .onTapGesture { mode = m }
    }

    /// How many links the other modes would show (the current mode shows its own count in the groups).
    private func visibleCount(_ m: Mode) -> Int? {
        guard m != .all else { return nil }
        let all = agent.linkItems.filter { !model.store.hiddenLinks.contains($0.url) }
        switch m {
        case .all: return nil
        case .turn: return agent.linkLatestTurn == 0 ? 0 : all.filter { $0.lastTurn == agent.linkLatestTurn }.count
        case .needsTitle: return all.filter { shownTitle($0) == nil }.count
        }
    }

    // MARK: Rows

    private func row(_ item: LinkItem) -> some View {
        let store = model.store
        let url = item.url
        let meta = store.linkMeta[url]
        let title = shownTitle(item)
        let loading = store.isLookingUp(url) && title == nil
        let fresh = agent.linkLatestTurn > 0 && item.lastTurn == agent.linkLatestTurn
        let state = stateIcon(url, meta: meta)
        let note = loading ? "fetching title…" : (meta?.failed == true && title == nil ? "title unavailable" : nil)
        return HStack(spacing: 9) {
            ZStack {
                if loading { ProgressView().controlSize(.mini) }
                else { Image(systemName: state.symbol).font(Typo.ui(size: 12)).foregroundStyle(state.color) }
            }
            .frame(width: 15)
            .help(state.help)
            VStack(alignment: .leading, spacing: 2) {
                // The title gets the whole width; the URL and the stats share the line below.
                if let title {
                    Text(title).font(Typo.ui(size: 12.5)).lineLimit(2)
                } else {
                    // No title yet: the short label guessed from the URL, plainer.
                    Text(LinkClassifier.label(url)).font(Typo.mono(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 10) {
                    Text(note ?? display(url))
                        .font(Typo.ui(size: 10.5)).foregroundStyle(note == "title unavailable" ? Palette.need : Color.secondary.opacity(0.7))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if store.pinnedLinks.contains(url) {
                        Image(systemName: "pin.fill").font(Typo.ui(size: 9)).foregroundStyle(.tertiary).help("Pinned")
                    }
                    HStack(spacing: 6) {
                        if item.count > 1 { Text("×\(item.count)").foregroundStyle(.secondary) }
                        Text(Format.ago(item.lastDate))
                    }
                    .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(1)
                    .help("Mentioned \(item.count) time\(item.count == 1 ? "" : "s") · last \(Format.agoPhrase(item.lastDate))")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .leading) {
            // Marks links that came up in the latest turn.
            if fresh { RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 2).padding(.vertical, 4).offset(x: -8) }
        }
        .overlay(alignment: .topTrailing) {
            // Floats over the row instead of taking width from the title.
            if hovered == url {
                Button { copy(url) } label: { Text("Copy").font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6) }
                    .buttonStyle(.dashyBorderless).help("Copy the link")
                    .background(Palette.card)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = url } else if hovered == url { hovered = nil }
        }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) { copy(url) } else if let u = URL(string: LinkLookup.openTarget(url)) { NSWorkspace.shared.open(u) }
        }
        .help(url)
        .contextMenu {
            Button("Open") { if let u = URL(string: LinkLookup.openTarget(url)) { NSWorkspace.shared.open(u) } }
            Button("Copy link") { copy(url) }
            Button("Copy as markdown") { copy(markdown(item)) }
            Divider()
            Button("Refetch title") { store.lookUpLinks([item], force: true) }
                .disabled(store.linkLookupConfig == nil)
            Button(store.pinnedLinks.contains(url) ? "Unpin" : "Pin to top of group") { store.togglePinnedLink(url) }
            Button("Hide") { store.hideLink(url) }
        }
    }

    /// The glyph in front of a link: its state when a lookup found one (shape by kind, color by state), else a plain link.
    private func stateIcon(_ url: String, meta: LinkMeta?) -> (symbol: String, color: Color, help: String) {
        let plain = (symbol: "link", color: Color.secondary.opacity(0.6), help: "")
        guard model.store.settings.showsLinkStatus, let meta, !meta.failed, let status = meta.status else { return plain }
        let help = "\(status) · via \(meta.source)"
        let state = status.lowercased()
        switch LinkLookup.kind(of: url, jiraSite: model.store.settings.jiraSite ?? "") {
        case .githubPull:
            switch state {
            case "merged": return ("arrow.triangle.merge", Palette.done, help)
            case "closed": return ("xmark.circle", Palette.error, help)
            default: return ("arrow.triangle.pull", Palette.work, help)
            }
        case .githubIssue:
            return state == "closed" ? ("checkmark.circle", Palette.done, help) : ("smallcircle.filled.circle", Palette.work, help)
        case .jira:
            switch state {
            case "done", "closed", "resolved": return ("checkmark.circle", Palette.done, help)
            case "to do", "backlog", "open", "new": return ("circle.dashed", Color.secondary, help)
            default: return ("circle.lefthalf.filled", Palette.need, help)
            }
        case .confluence, .teams, .web:
            return plain
        }
    }

    private func markdown(_ item: LinkItem) -> String {
        "[\(shownTitle(item) ?? LinkClassifier.label(item.url))](\(item.url))"
    }

    private func display(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
