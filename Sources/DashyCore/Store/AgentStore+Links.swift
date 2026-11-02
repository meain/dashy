import Foundation

extension AgentStore {
    /// How long a looked-up state (or a failure) is trusted before the Links tab asks again.
    static let linkMetaTTL: TimeInterval = 600
    static let linkLookupsInFlight = 3

    /// What the lookups may use right now, nil when they're switched off.
    public var linkLookupConfig: LinkLookupConfig? {
        guard settings.linkLookupsEnabled else { return nil }
        return LinkLookupConfig(ghPath: ToolDiscovery.gh(override: settings.ghPath),
                                jiraPath: ToolDiscovery.jira(override: settings.jiraPath),
                                jiraSite: settings.jiraSite ?? "",
                                confluencePath: ToolDiscovery.confluence(override: settings.confluencePath),
                                web: settings.lookupWeb ?? true)
    }

    /// Queue lookups for the links that want one and don't have a fresh answer. `force` also retries fresh failures
    /// and refreshes fresh answers (the "Refetch title" action).
    public func lookUpLinks(_ items: [LinkItem], force: Bool = false) {
        guard let config = linkLookupConfig else { return }
        for item in items where !linkInflight.contains(item.url) && !linkQueue.contains(item.url) {
            let strongTitle = item.title.map { !LinkLookup.isWeakTitle($0, url: item.url) } ?? false
            guard LinkLookup.wantsLookup(item.url, hasTitle: strongTitle, config: config) else { continue }
            if !force, let meta = linkMeta[item.url] {
                let fresh = Date().timeIntervalSince(meta.fetchedAt) < Self.linkMetaTTL
                // A page title doesn't change; PR and ticket states do.
                if fresh || (meta.source == "web" && !meta.failed) { continue }
            }
            linkQueue.append(item.url)
        }
        pumpLinkLookups()
    }

    private func pumpLinkLookups() {
        guard let config = linkLookupConfig else { linkQueue = []; return }
        while linkInflight.count < Self.linkLookupsInFlight, !linkQueue.isEmpty {
            let url = linkQueue.removeFirst()
            linkInflight.insert(url)
            Task { [weak self] in
                let meta = await LinkLookup.fetch(url, config: config)
                guard let self else { return }
                self.linkInflight.remove(url)
                // A failed refresh keeps the older answer's title.
                var next = meta
                if meta.failed, let old = self.linkMeta[url], !old.failed { next.title = old.title; next.status = old.status; next.source = old.source }
                self.linkMeta[url] = next
                self.pruneLinkMeta()
                self.pumpLinkLookups()
            }
        }
    }

    private func pruneLinkMeta() {
        guard linkMeta.count > 500 else { return }
        for url in linkMeta.sorted(by: { $0.value.fetchedAt < $1.value.fetchedAt }).prefix(100).map(\.key) { linkMeta[url] = nil }
    }

    public func isLookingUp(_ url: String) -> Bool { linkInflight.contains(url) || linkQueue.contains(url) }

    public func togglePinnedLink(_ url: String) {
        if !pinnedLinks.insert(url).inserted { pinnedLinks.remove(url) }
    }

    public func hideLink(_ url: String) { hiddenLinks.insert(url) }
}
