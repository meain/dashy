import AppKit
import DashyCore
import SwiftUI

// MARK: Defaults

struct DefaultsPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        let pid = store.settings.defaultProviderID
        let multi = store.settings.hasMultipleProviders
        SettingsScroll(page: .defaults, target: $target) {
            SettingsGroup("New agents start with") {
                if multi {
                    SettingMenu("defaultProvider", selection: Binding(get: { pid }, set: { store.settings.defaultProvider = $0.stored }),
                                options: store.settings.enabledProviders.map { ($0.id, $0.name) }, default: .claude)
                }
                ProviderDefaultMenus(provider: pid)
                SettingMenu("isolation", selection: Binding(get: { store.settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory },
                                                            set: { store.settings.defaultIsolation = $0 == .sameDirectory ? nil : $0.rawValue }),
                            options: Isolation.allCases.map { ($0, $0.label) }, default: .sameDirectory)
            }
            SettingsGroup("Quick agent") {
                if multi {
                    SettingMenu("quickProvider", selection: Binding(get: { store.settings.quickProviderID },
                                                                    set: { store.settings.quickAgentProvider = $0.stored; store.settings.quickAgentModel = nil }),
                                options: store.settings.enabledProviders.map { ($0.id, $0.name) }, default: .claude)
                }
                QuickModelMenu()
            }
            SettingsGroup("Behaviour") {
                SettingToggle("focusAll", isOn: Binding(get: { store.settings.focusAll == true }, set: { store.setFocusAll($0) }), default: false)
                SettingToggle("showEffort", isOn: Binding(get: { store.settings.showEffortInModelCapsule ?? true }, set: { store.settings.showEffortInModelCapsule = $0 ? nil : false }), default: true)
                SettingMenu("quickWait", selection: Binding(get: { store.settings.quickStartCountdown ?? 10 },
                                                            set: { store.settings.quickStartCountdown = $0 == 10 ? nil : $0 }),
                            options: [(0, "Starts at once")] + [3, 5, 10, 15, 30].map { ($0, "\($0) seconds") }, default: 10)
            }
        }
    }
}

// MARK: Environment

struct EnvironmentPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        SettingsScroll(page: .environment, target: $target) {
            SettingsGroup("Tools") {
                ToolPathRow(id: "adapter", override: Binding(get: { store.settings.adapterPath ?? "" }, set: { store.settings.adapterPath = $0.isEmpty ? nil : $0 }),
                            detected: ToolDiscovery.adapter(override: store.settings.adapterPath),
                            missing: "Not found. Run scripts/install-adapter.sh, or choose where it is.")
                ToolPathRow(id: "claude", override: Binding(get: { store.settings.claudePath ?? "" }, set: { store.settings.claudePath = $0.isEmpty ? nil : $0 }),
                            detected: ToolDiscovery.claude(override: store.settings.claudePath))
            }
            SettingsGroup("Project environment") {
                SettingToggle("direnv", isOn: Binding(get: { store.settings.direnvEnv != false }, set: { store.settings.direnvEnv = $0 ? nil : false }), default: true)
                if let off = store.settings.direnvOffRoots, !off.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Off for these projects").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(off, id: \.self) { root in
                            HStack {
                                Text(root).font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Use direnv again") {
                                    let rest = off.filter { $0 != root }
                                    store.settings.direnvOffRoots = rest.isEmpty ? nil : rest
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                }
                SettingToggle("dashyTools", isOn: Binding(get: { store.settings.dashyTools != false }, set: { store.settings.dashyTools = $0 ? nil : false }), default: true)
            }
            SettingsGroup("Folders") {
                SettingRow("workspaces", changed: store.settings.workspacesRoot != nil, onReset: { store.settings.workspacesRoot = nil }, stacked: true) {
                    FieldBox(prompt: "next to the repository",
                             text: Binding(get: { store.settings.workspacesRoot ?? "" }, set: { store.settings.workspacesRoot = $0.isEmpty ? nil : $0 }), mono: true)
                }
                ProjectRootsRow()
            }
        }
    }
}

// MARK: Context & cost

struct ContextPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        let on = store.settings.idleCompaction != false
        SettingsScroll(page: .context, target: $target) {
            SettingsGroup("Idle compaction") {
                SettingToggle("compact", isOn: Binding(get: { on }, set: { store.settings.idleCompaction = $0 ? nil : false }), default: true)
                SettingMenu("compactMin", selection: Binding(get: { store.settings.idleCompactionMinTokens ?? 300_000 },
                                                             set: { store.settings.idleCompactionMinTokens = $0 == 300_000 ? nil : $0 }),
                            options: [50_000, 100_000, 150_000, 200_000, 300_000, 500_000].map { ($0, CompactionText.tokens($0)) },
                            default: 300_000, enabled: on)
            }
            SettingsGroup("Cache", footer: "Applies to agents started or resumed after you change it.") {
                SettingToggle("hourCache", isOn: Binding(get: { store.settings.forceOneHourCache == true }, set: { store.settings.forceOneHourCache = $0 ? true : nil }), default: false)
            }
        }
    }
}

// MARK: Replies & AI

struct RepliesAIPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        SettingsScroll(page: .ai, target: $target) {
            SettingsGroup("On-device AI",
                          footer: Summarizer.isAvailable ? "Written by Apple's on-device model; nothing leaves your Mac."
                              : "Needs macOS 26 or later with Apple Intelligence turned on. Until then cards show the agent's reply as is.") {
                SettingToggle("aiSummaries", isOn: Binding(get: { store.settings.aiSummariesEnabled }, set: { store.settings.onDeviceSummaries = $0 }), default: true)
                SettingToggle("aiReplies", isOn: Binding(get: { store.settings.aiRepliesEnabled }, set: { store.settings.onDeviceReplies = $0 }), default: false)
                SettingToggle("aiNames", isOn: Binding(get: { store.settings.aiNamesEnabled }, set: { store.settings.onDeviceNames = $0 }), default: true)
                SettingToggle("aiForkNames", isOn: Binding(get: { store.settings.aiForkNamesEnabled }, set: { store.settings.onDeviceForkNames = $0 }), default: true)
            }
            SettingsGroup("Quick replies") {
                SettingToggle("quickReplies", isOn: Binding(get: { store.settings.quickRepliesEnabled }, set: { store.settings.quickRepliesShown = $0 ? nil : false }), default: true)
            }
            chipGroup(.working, "While working", footer: "Stop is always first while working.")
            chipGroup(.idle, "When finished or idle", footer: "Rows with an empty label or message are hidden.")
            HStack {
                Spacer()
                Button("Reset quick replies to defaults") { model.store.settings.resetQuickReplies() }
                    .controlSize(.small).disabled(store.settings.quickReplies == nil && store.settings.chipPrompts == nil)
            }
        }
    }

    private func chipGroup(_ when: QuickReplyChip.When, _ title: String, footer: String) -> some View {
        let chips = model.store.settings.quickReplyChips.filter { $0.when == when }
        return SettingsGroup(title, footer: footer) {
            ForEach(chips) { chip in
                HStack(spacing: 6) {
                    FieldBox(prompt: "Label", text: chipBinding(chip.id, \.label), width: 120)
                    FieldBox(prompt: "Message", text: chipBinding(chip.id, \.prompt))
                    IconButton("chevron.up", help: "Move up", size: .small) { moveChip(chip.id, by: -1) }
                        .disabled(chip.id == chips.first?.id)
                    IconButton("chevron.down", help: "Move down", size: .small) { moveChip(chip.id, by: 1) }
                        .disabled(chip.id == chips.last?.id)
                    IconButton("xmark", help: "Delete", size: .small) { model.store.settings.editQuickReplies { $0.removeAll { $0.id == chip.id } } }
                }
                .padding(.vertical, 8).padding(.horizontal, 12)
            }
            HStack {
                Button("Add reply") { model.store.settings.editQuickReplies { $0.append(QuickReplyChip(label: "", prompt: "", when: when)) } }
                    .controlSize(.small)
                Spacer()
            }
            .padding(.vertical, 8).padding(.horizontal, 12)
        }
    }

    private func chipBinding(_ id: String, _ key: WritableKeyPath<QuickReplyChip, String>) -> Binding<String> {
        Binding(get: { model.store.settings.quickReplyChips.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { v in model.store.settings.editQuickReplies { list in
                    if let i = list.firstIndex(where: { $0.id == id }) { list[i][keyPath: key] = v }
                } })
    }

    /// Swaps a chip with its neighbour in the same group.
    private func moveChip(_ id: String, by step: Int) {
        model.store.settings.editQuickReplies { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            var j = i + step
            while list.indices.contains(j), list[j].when != list[i].when { j += step }
            if list.indices.contains(j) { list.swapAt(i, j) }
        }
    }
}

// MARK: Per-provider defaults

/// The model, mode and effort menus for one provider's defaults. A menu the provider has no such option for is left out.
struct ProviderDefaultMenus: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    private func set(_ edit: (inout ProviderDefaults) -> Void) {
        var x = model.store.settings.defaults(for: provider)
        edit(&x)
        model.store.settings.setDefaults(x, for: provider)
    }

    var body: some View {
        let store = model.store
        let opts = AgentOptions.shared
        let d = store.settings.defaults(for: provider)
        let modelBinding = Binding(get: { d.model ?? "default" }, set: { (v: String) in set { $0.model = v == "default" ? nil : v } })
        if ModelPicker.isLong(opts.list(.model, for: provider).count) {
            SettingModelPicker(id: "model", provider: provider, selection: modelBinding, defaultValue: "default")
        } else {
            SettingMenu("model", selection: modelBinding,
                        options: opts.list(.model, for: provider).map { ($0.value, $0.name) }, default: "default")
        }
        if opts.has(.mode, for: provider) {
            // Claude's and OpenCode's default is "Accept edits"; another agent's is whatever it starts in.
            let unset = AppSettings.unsetMode(for: provider) ?? ""
            SettingMenu("mode", selection: Binding(get: { d.mode ?? unset }, set: { v in set { $0.mode = v == unset ? nil : v } }),
                        options: (unset.isEmpty ? [("", "Agent's own")] : []) + opts.list(.mode, for: provider).map { ($0.value, $0.name) }, default: unset)
        }
        if opts.has(.effort, for: provider) {
            SettingMenu("effort", selection: Binding(get: { d.effort ?? "default" }, set: { v in set { $0.effort = v == "default" ? nil : v } }),
                        options: opts.list(.effort, for: provider).map { ($0.value, $0.name) }, default: "default")
        }
    }
}

/// The quick agent's model: the models of the provider it runs on.
struct QuickModelMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let pid = store.settings.quickProviderID
        let unset = pid == .claude ? "haiku" : "default"
        let binding = Binding(get: { store.settings.quickAgentModel ?? unset },
                              set: { (v: String) in store.settings.quickAgentModel = v == unset ? nil : v })
        if ModelPicker.isLong(AgentOptions.shared.list(.model, for: pid).count) {
            SettingModelPicker(id: "quickModel", provider: pid, selection: binding, defaultValue: unset)
        } else {
            SettingMenu("quickModel", selection: binding,
                        options: AgentOptions.shared.list(.model, for: pid).map { ($0.value, $0.name) }, default: unset)
        }
    }
}
