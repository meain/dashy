import DashyCore
import SwiftUI

/// Settings › Providers: turn an agent on, point Dashy at its program, set what it starts with, add a custom ACP agent.
struct ProvidersPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?
    @ViewState private var newName = ""
    @ViewState private var newCommand = ""

    var body: some View {
        let store = model.store
        SettingsScroll(page: .providers, target: $target) {
            SettingsGroup("Agents") {
                ForEach(store.settings.allProviders, id: \.id) { p in
                    ProviderCard(provider: p)
                }
            }
            SettingsGroup("Add an agent") {
                SettingRow("customProvider", stacked: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        field("Name", $newName)
                        field("Command and arguments, e.g. gemini --experimental-acp", $newCommand)
                        Button("Add") { add() }.controlSize(.small).disabled(!canAdd)
                    }
                }
            }
        }
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(prompt))
            .textFieldStyle(.plain).font(Typo.mono(size: 11.5))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }

    private var words: [String] { newCommand.split(separator: " ").map(String.init) }
    private var canAdd: Bool { !newName.trimmingCharacters(in: .whitespaces).isEmpty && !words.isEmpty }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        var id = "custom-" + name.lowercased().filter { $0.isLetter || $0.isNumber }
        if id == "custom-" { id += "agent" }
        let store = model.store
        while store.settings.providerConfig(ProviderID(id)) != nil { id += "x" }
        var list = store.settings.providerConfigs ?? []
        list.append(ProviderConfig(id: ProviderID(id), kind: .custom, name: name, command: words[0],
                                   arguments: Array(words.dropFirst()), enabled: true))
        store.settings.providerConfigs = list
        newName = ""; newCommand = ""
    }
}

/// One provider: on/off, its program, and its defaults.
private struct ProviderCard: View {
    @Environment(AppModel.self) private var model
    let provider: Provider

    var body: some View {
        let store = model.store
        let id = provider.id
        let on = store.settings.isEnabled(id)
        let found = id == .claude ? true : resolved != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(provider.name).font(Typo.ui(size: 13, weight: .semibold))
                StatusPill(text: id == .claude ? "always on" : on ? (found ? "on" : "not found") : "off", ok: id == .claude || (on && found))
                Spacer()
                if id != .claude {
                    Toggle("", isOn: Binding(get: { on }, set: { v in store.settings.updateConfig(id) { $0.enabled = v ? true : nil } }))
                        .toggleStyle(DashySwitchStyle()).labelsHidden()
                }
            }
            if id != .claude {
                Text(provider.kind == .custom ? commandLine : (resolved.map { "Using \(Format.tildify($0))" } ?? "OpenCode is not installed."))
                    .font(Typo.mono(size: 10.5)).foregroundStyle(found ? Color.secondary : Palette.error)
                    .lineLimit(2).truncationMode(.middle)
            }
            if on {
                ProviderDefaultMenus(provider: id)
                if provider.kind == .custom {
                    Button("Remove") {
                        store.settings.providerConfigs?.removeAll { $0.id == id }
                    }.controlSize(.small)
                }
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
    }

    private var resolved: String? {
        switch provider.kind {
        case .opencode: ToolDiscovery.opencode(override: provider.command)
        default: provider.command
        }
    }

    private var commandLine: String { ([provider.command ?? ""] + provider.arguments).joined(separator: " ") }
}
