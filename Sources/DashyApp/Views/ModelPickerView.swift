import DashyCore
import SwiftUI

/// The searchable model list for a provider with a long one (opencode): type to filter, ↑↓ and ↩ to pick,
/// a star keeps a model at the top. Starred models and the last picks are kept per provider in the settings.
struct ModelPickerView: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    let options: [AgentOption]
    let current: String
    let onPick: (String) -> Void
    /// Text the search starts with (the snapshot scene).
    var initialQuery = ""
    @ViewState private var query = ""
    @ViewState private var cursor: String?
    @FocusState private var focused: Bool

    private var settings: AppSettings { model.store.settings }
    private var sections: [ModelPicker.Section] {
        ModelPicker.sections(options, query: query, starred: settings.starredModels(for: provider),
                             recent: settings.recentModels(for: provider), current: current)
    }
    private var rows: [ModelPicker.Row] { sections.flatMap(\.rows) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Icon("magnifyingglass", size: .small, role: .faint)
                TextField("", text: $query, prompt: Text("Search \(options.count - 1) models"))
                    .textFieldStyle(.plain).font(Typo.ui(size: 13)).focused($focused)
                    .onSubmit { pickCursor() }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                if !query.isEmpty { IconButton("xmark.circle.fill", help: "Clear", size: .small, role: .faint) { query = "" } }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            SwiftUI.Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                        ForEach(sections) { s in
                            if !s.title.isEmpty {
                                Text(s.title.uppercased()).font(Typo.ui(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
                            }
                            ForEach(s.rows) { r in rowView(r).id(r.id) }
                        }
                        if rows.isEmpty {
                            Text("No model matches “\(query)”.").font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(14)
                        }
                    }
                }
                .onChange(of: cursor) { _, c in if let c { proxy.scrollTo(c) } }
            }
            SwiftUI.Divider()
            Text("↑↓ move · ↩ pick · ☆ star").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                .padding(.horizontal, 12).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 380, height: 420)
        .onAppear {
            focused = true
            if query.isEmpty { query = initialQuery }
            cursor = rows.first { $0.current }?.id ?? rows.first?.id
        }
        .onChange(of: query) { _, _ in cursor = rows.first?.id }
    }

    private func rowView(_ r: ModelPicker.Row) -> some View {
        let on = cursor == r.id
        return HStack(spacing: 8) {
            Button { model.store.settings.toggleStar(r.value, for: provider) } label: {
                Image(systemName: r.starred ? "star.fill" : "star").font(Typo.ui(size: 11)) // icon-ok: a star toggle coloured by its state
                    .foregroundStyle(r.starred ? Color.orange : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain).help(r.starred ? "Remove the star" : "Star it: it stays at the top")
            .opacity(r.value == "default" ? 0 : 1).disabled(r.value == "default")
            Button { pick(r.value) } label: {
                HStack(spacing: 6) {
                    Text(r.title).font(Typo.ui(size: 12.5, weight: r.current ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 6)
                    if r.value != "default", r.title != r.value {
                        Text(r.value).font(Typo.mono(size: 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                    }
                    if r.current { Image(systemName: "checkmark").font(Typo.ui(size: 10, weight: .bold)).foregroundStyle(Color.accentColor) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(on ? Color.accentColor.opacity(0.14) : .clear)
    }

    private func move(_ d: Int) {
        let r = rows
        guard !r.isEmpty else { return }
        let i = r.firstIndex { $0.id == cursor } ?? (d > 0 ? -1 : r.count)
        cursor = r[max(0, min(r.count - 1, i + d))].id
    }

    private func pickCursor() {
        if let r = rows.first(where: { $0.id == cursor }) ?? rows.first { pick(r.value) }
    }

    private func pick(_ value: String) {
        model.store.settings.noteRecentModel(value, for: provider)
        onPick(value)
    }
}

/// A Settings row's control for a long model list: the current model, opening the searchable picker.
struct SettingModelPicker: View {
    let id: String
    let provider: ProviderID
    @Binding var selection: String
    let defaultValue: String
    @ViewState private var open = false

    var body: some View {
        let options = AgentOptions.shared.list(.model, for: provider)
        SettingRow(id, changed: selection != defaultValue, onReset: { selection = defaultValue }) {
            Button { open = true } label: {
                HStack(spacing: 6) {
                    Text(options.first { $0.value == selection }?.name ?? selection).font(Typo.ui(size: 12)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(Typo.ui(size: 9))
                }
                .padding(.horizontal, 9).padding(.vertical, 4).frame(width: 220, alignment: .trailing)
                .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ModelPickerView(provider: provider, options: options, current: selection) { selection = $0; open = false }
            }
        }
    }
}
