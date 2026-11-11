import DashyCore
import SwiftUI

/// ⇧⌘P: every action in Dashy, plus notes to open and agents to go to. Type to narrow, ↩ runs the highlighted row.
struct PaletteView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let rows = model.paletteRows()
        let pick = model.palettePick(rows)
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.closePalette(restoreFocus: true) }
            VStack(alignment: .leading, spacing: 6) {
                field
                list(rows, pick: pick)
                hints(pick)
            }
            .padding(8)
            .frame(width: 580)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
            .padding(.top, 84)
        }
        .task(id: model.paletteFocusToken) {
            focused = true
            for delay in [30, 120] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                focused = true
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Text("⌘").font(Typo.ui(size: 13)).foregroundStyle(.tertiary)
            TextField("Type a command, note or agent…", text: Bindable(model).paletteQuery)
                .textFieldStyle(.plain).font(Typo.ui(size: 14))
                .focused($focused)
                .onChange(of: model.paletteQuery) { model.paletteCursor = nil; model.paletteConfirm = nil }
                .modifier(PaletteKeys())
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    @ViewBuilder private func list(_ rows: [PaletteItem], pick: PaletteItem?) -> some View {
        if rows.isEmpty {
            Text("Nothing matches").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                .padding(.horizontal, 10).padding(.vertical, 8)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, item in
                            if i == 0 || rows[i - 1].group != item.group { header(item.group) }
                            row(item, highlighted: item.id == pick?.id).id(item.id)
                        }
                    }
                }
                .frame(maxHeight: 400)
                .onChange(of: model.paletteCursor) { if let c = model.paletteCursor { proxy.scrollTo(c) } }
            }
        }
    }

    private func header(_ group: String) -> some View {
        Text(group.uppercased()).font(Typo.ui(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 1)
    }

    private func row(_ item: PaletteItem, highlighted: Bool) -> some View {
        let confirming = model.paletteConfirm == item.id
        return HStack(spacing: 8) {
            Text(item.title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
            if !item.detail.isEmpty {
                Text(item.detail).font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if confirming {
                Text("↩ again to confirm").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Palette.need)
            } else if !item.chord.isEmpty {
                Kbd(item.chord)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { model.paletteCursor = item.id; model.commitPalette() }
        .onHover { if $0, model.paletteCursor != item.id { model.paletteCursor = item.id; model.paletteConfirm = nil } }
    }

    private func hints(_ pick: PaletteItem?) -> some View {
        HStack(spacing: 14) {
            Text("↩ run").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            if !model.paletteQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("⌘↩ new note with this title").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            Text("esc close").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.bottom, 2)
    }
}

private struct PaletteKeys: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onKeyPress(.downArrow) { model.movePaletteCursor(1); return .handled }
            .onKeyPress(.upArrow) { model.movePaletteCursor(-1); return .handled }
            // ⌃N and ⌃P are cursor moves in a text field, so they have to be taken here.
            .onKeyPress(characters: CharacterSet(charactersIn: "np"), phases: .down) { press in
                guard press.modifiers == .control else { return .ignored }
                model.movePaletteCursor(press.characters == "n" ? 1 : -1)
                return .handled
            }
            .onKeyPress(.escape) { model.closePalette(restoreFocus: true); return .handled }
            .onKeyPress(.return, phases: .down) { press in
                model.commitPalette(newNote: press.modifiers.contains(.command))
                return .handled
            }
    }
}
