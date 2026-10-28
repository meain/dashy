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
        let looked = resolvedTitle(item)?.looked ?? false
        let loading = store.isLookingUp(url) && title == nil
        let fresh = agent.linkLatestTurn > 0 && item.lastTurn == agent.linkLatestTurn
        return HStack(spacing: 8) {
            ZStack {
                if loading { ProgressView().controlSize(.mini) }
                else if fresh { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                else { Image(systemName: store.pinnedLinks.contains(url) ? "pin.fill" : "link").font(Typo.ui(size: 11)).foregroundStyle(.tertiary) }
            }
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(title).font(Typo.ui(size: 12.5)).lineLimit(2)
                } else {
                    // No title yet: the short label guessed from the URL, plainer.
                    Text(LinkClassifier.label(url)).font(Typo.mono(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                // The title gets the full width; what's only context sits on a second line.
                HStack(spacing: 6) {
                    if store.settings.showsLinkStatus, let status = meta?.status, meta?.failed == false {
                        Pill(text: status, style: Self.statusStyle(status))
                    }
                    if looked, let source = meta?.source { Pill(text: source, style: .mono) }
                    Text(Format.ago(item.lastDate) + (item.count > 1 ? " · ×\(item.count)" : ""))
                        .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(1)
                    Text(display(url) + (loading ? " · fetching title…" : (meta?.failed == true && title == nil ? " · title unavailable" : "")))
                        .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            if NSEvent.modifierFlags.contains(.command) { copy(url) } else if let u = URL(string: url) { NSWorkspace.shared.open(u) }
        }
        .help(url)
        .contextMenu {
            Button("Open") { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
            Button("Copy link") { copy(url) }
            Button("Copy as markdown") { copy(markdown(item)) }
            Divider()
            Button("Refetch title") { store.lookUpLinks([item], force: true) }
                .disabled(store.linkLookupConfig == nil)
            Button(store.pinnedLinks.contains(url) ? "Unpin" : "Pin to top of group") { store.togglePinnedLink(url) }
            Button("Hide") { store.hideLink(url) }
        }
    }

    private static func statusStyle(_ status: String) -> Pill.Style {
        switch status.lowercased() {
        case "merged", "done", "closed", "resolved": .done
        case "in progress", "in review": .need
        case "open": .accent
        default: .plain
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
