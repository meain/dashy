import DashyCore
import SwiftUI

struct LinksPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        let on = store.settings.linkLookupsEnabled
        SettingsScroll(page: .links, target: $target) {
            SettingsGroup("Groups") {
                SettingRow("linkGroups", changed: store.settings.linkRules != nil, onReset: { store.settings.linkRules = nil }, stacked: true) {
                    rules
                }
            }
            SettingsGroup("Title lookups") {
                SettingToggle("lookups", isOn: Binding(get: { on }, set: { store.settings.lookupLinks = $0 }), default: true)
                ToolPathRow(id: "gh", override: Binding(get: { store.settings.ghPath ?? "" }, set: { store.settings.ghPath = $0.isEmpty ? nil : $0 }),
                            detected: ToolDiscovery.gh(override: store.settings.ghPath), missing: "Not found. GitHub links fall back to their URL label.", enabled: on)
                ToolPathRow(id: "jira", override: Binding(get: { store.settings.jiraPath ?? "" }, set: { store.settings.jiraPath = $0.isEmpty ? nil : $0 }),
                            detected: ToolDiscovery.jira(override: store.settings.jiraPath), missing: "Not found. Jira links fall back to their ticket key.", enabled: on)
                ToolPathRow(id: "confluence", override: Binding(get: { store.settings.confluencePath ?? "" }, set: { store.settings.confluencePath = $0.isEmpty ? nil : $0 }),
                            detected: ToolDiscovery.confluence(override: store.settings.confluencePath), missing: "Not found. Confluence links fall back to fetching the page.", enabled: on)
                SettingRow("jiraSite", changed: store.settings.jiraSite != nil, onReset: { store.settings.jiraSite = nil }, enabled: on) {
                    FieldBox(prompt: "any host with /browse/KEY-123",
                             text: Binding(get: { store.settings.jiraSite ?? "" }, set: { store.settings.jiraSite = $0.isEmpty ? nil : $0 }), width: 230)
                }
                SettingToggle("webTitles", isOn: Binding(get: { store.settings.lookupWeb ?? true }, set: { store.settings.lookupWeb = $0 }), default: true, enabled: on)
                SettingToggle("linkStatus", isOn: Binding(get: { store.settings.showsLinkStatus }, set: { store.settings.linkStatusChips = $0 }), default: true, enabled: on)
                SettingRow("linkHide", changed: store.settings.linkHideRegex != nil, onReset: { store.settings.linkHideRegex = nil }) {
                    FieldBox(prompt: #"^https?://localhost"#,
                             text: Binding(get: { store.settings.linkHideRegex ?? "" }, set: { store.settings.linkHideRegex = $0.isEmpty ? nil : $0 }),
                             mono: true, width: 230)
                }
            }
        }
    }

    private var rules: some View {
        let list = model.store.settings.effectiveLinkRules
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(list) { rule in
                HStack(spacing: 6) {
                    FieldBox(prompt: "Name", text: ruleBinding(rule.id, \.name), width: 120)
                    FieldBox(prompt: "Regex", text: ruleBinding(rule.id, \.pattern), mono: true)
                        .foregroundStyle(rule.isValid ? Color.primary : Palette.error)
                    IconButton("arrow.up", help: "Move up", size: .small) { move(rule.id, by: -1) }.disabled(list.first?.id == rule.id)
                    IconButton("arrow.down", help: "Move down", size: .small) { move(rule.id, by: 1) }.disabled(list.last?.id == rule.id)
                    IconButton("minus.circle", help: "Remove rule", size: .small) { model.store.settings.linkRules = list.filter { $0.id != rule.id } }
                }
            }
            HStack {
                Button("Add rule") { model.store.settings.linkRules = list + [LinkRule(name: "New", pattern: #"^https?://example\.com/"#)] }
                    .controlSize(.small)
                Spacer()
            }
        }
    }

    private func ruleBinding(_ id: UUID, _ key: WritableKeyPath<LinkRule, String>) -> Binding<String> {
        Binding {
            model.store.settings.effectiveLinkRules.first { $0.id == id }?[keyPath: key] ?? ""
        } set: { value in
            var rules = model.store.settings.effectiveLinkRules
            guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
            rules[i][keyPath: key] = value
            model.store.settings.linkRules = rules
        }
    }

    private func move(_ id: UUID, by delta: Int) {
        var rules = model.store.settings.effectiveLinkRules
        guard let i = rules.firstIndex(where: { $0.id == id }), rules.indices.contains(i + delta) else { return }
        rules.swapAt(i, i + delta)
        model.store.settings.linkRules = rules
    }
}
