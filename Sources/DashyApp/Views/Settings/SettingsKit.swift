import AppKit
import DashyCore
import SwiftUI

// The pieces every settings page is made of: a row that explains itself (one help sentence, a fold for the long
// background, a "Show me" picture, a dot and a reset when it differs from the default), a card that groups rows,
// and a scroll view the search can jump into.

// MARK: Flash (search jump)

private struct SettingFlashKey: EnvironmentKey { static let defaultValue: String? = nil }

private struct SettingOpenAllKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Snapshot scenes: every row starts with its "More" and "Show me" open.
    var settingOpenAll: Bool {
        get { self[SettingOpenAllKey.self] }
        set { self[SettingOpenAllKey.self] = newValue }
    }

    /// The id of the row the search just jumped to; it glows for a moment.
    var settingFlash: String? {
        get { self[SettingFlashKey.self] }
        set { self[SettingFlashKey.self] = newValue }
    }
}

// MARK: Switch

/// A plain on/off switch drawn in SwiftUI (no label; the row carries it).
struct DashySwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Palette.work : Color.primary.opacity(0.18))
                .frame(width: 34, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(Color.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                        .frame(width: 16, height: 16).padding(2)
                }
                .animation(.easeOut(duration: 0.12), value: configuration.isOn)
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Row

struct SettingRow<Control: View>: View {
    let meta: SettingMeta
    var changed = false
    var onReset: (() -> Void)?
    var enabled = true
    /// A mono line under the help (a detected path, a warning).
    var detail: String?
    var detailIsError = false
    /// Put the control under the text instead of beside it (wide editors).
    var stacked = false
    @ViewBuilder var control: () -> Control
    @ViewState private var moreOpen = false
    @ViewState private var visualOpen = false
    @Environment(\.settingFlash) private var flash
    @Environment(\.settingOpenAll) private var openAll

    init(_ id: String, changed: Bool = false, onReset: (() -> Void)? = nil, enabled: Bool = true,
         detail: String? = nil, detailIsError: Bool = false, stacked: Bool = false,
         @ViewBuilder control: @escaping () -> Control)
    {
        self.meta = SettingsCatalog.meta(id)
        self.changed = changed; self.onReset = onReset; self.enabled = enabled
        self.detail = detail; self.detailIsError = detailIsError; self.stacked = stacked
        self.control = control
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                labelColumn.frame(maxWidth: .infinity, alignment: .leading)
                if !stacked {
                    control().disabled(!enabled).layoutPriority(1)
                }
            }
            if stacked { control().disabled(!enabled) }
            if moreOpen, let more = meta.more {
                Text(LocalizedStringKey(more))
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
            }
            if visualOpen, let visual = meta.visual {
                SettingVisualView(visual: visual)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .opacity(enabled ? 1 : 0.55)
        .background(Color.yellow.opacity(flash == meta.id ? 0.28 : 0))
        .animation(.easeOut(duration: 0.5), value: flash)
        .id(meta.id)
        .onAppear { if openAll { moreOpen = true; visualOpen = true } }
    }

    private var labelColumn: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if changed { Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Changed from the default") }
                Text(meta.title).font(Typo.ui(size: 13, weight: .medium))
                if changed, let onReset {
                    Button { onReset() } label: {
                        Text("↺ reset").font(Typo.ui(size: 11)).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain).help("Back to the default")
                }
            }
            Text(LocalizedStringKey(meta.help))
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(Typo.mono(size: 10.5)).foregroundStyle(detailIsError ? Palette.error : Color.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            if meta.more != nil || meta.visual != nil {
                HStack(spacing: 8) {
                    if meta.more != nil {
                        Button { moreOpen.toggle() } label: {
                            Text(moreOpen ? "Less ▴" : "More ▾").font(Typo.ui(size: 11)).foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                    if meta.visual != nil {
                        Button { visualOpen.toggle() } label: {
                            HStack(spacing: 3) {
                                Icon(visualOpen ? "eye.slash" : "eye", size: .small, role: visualOpen ? .tint(.white) : .active)
                                Text(visualOpen ? "Hide" : "Show me").font(Typo.ui(size: 11))
                            }
                            .foregroundStyle(visualOpen ? Color.white : Color.accentColor)
                            .padding(.horizontal, 8).padding(.vertical, 1)
                            .background(Capsule().fill(visualOpen ? Color.accentColor : Color.accentColor.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

// MARK: Ready-made rows

struct SettingToggle: View {
    let id: String
    @Binding var isOn: Bool
    var defaultValue: Bool?
    var enabled = true
    var detail: String?

    init(_ id: String, isOn: Binding<Bool>, default defaultValue: Bool? = nil, enabled: Bool = true, detail: String? = nil) {
        self.id = id; self._isOn = isOn; self.defaultValue = defaultValue; self.enabled = enabled; self.detail = detail
    }

    var body: some View {
        SettingRow(id, changed: defaultValue.map { isOn != $0 } ?? false,
                   onReset: defaultValue.map { d in { isOn = d } }, enabled: enabled, detail: detail) {
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(DashySwitchStyle())
        }
    }
}

struct SettingMenu<T: Hashable>: View {
    let id: String
    @Binding var selection: T
    let options: [(T, String)]
    var defaultValue: T?
    var enabled = true
    var width: CGFloat = 170

    init(_ id: String, selection: Binding<T>, options: [(T, String)], default defaultValue: T? = nil,
         enabled: Bool = true, width: CGFloat = 170)
    {
        self.id = id; self._selection = selection; self.options = options
        self.defaultValue = defaultValue; self.enabled = enabled; self.width = width
    }

    var body: some View {
        SettingRow(id, changed: defaultValue.map { selection != $0 } ?? false,
                   onReset: defaultValue.map { d in { selection = d } }, enabled: enabled) {
            Picker("", selection: $selection) {
                ForEach(options.indices, id: \.self) { Text(options[$0].1).tag(options[$0].0) }
            }
            .labelsHidden().frame(width: width, alignment: .trailing)
        }
    }
}

/// A tool's status as a pill: found (with where), or missing, and a way to point at another copy.
struct ToolPathRow: View {
    let id: String
    @Binding var override: String
    let detected: String?
    var missing = "Not found. Install it, or choose where it is."
    var enabled = true

    var body: some View {
        SettingRow(id, changed: !override.isEmpty, onReset: { override = "" }, enabled: enabled,
                   detail: detected.map { "Using \(Format.tildify($0))" } ?? missing, detailIsError: detected == nil) {
            HStack(spacing: 8) {
                StatusPill(text: detected == nil ? "not found" : "found", ok: detected != nil)
                Button("Locate…") { choose() }.controlSize(.small)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.prompt = "Use"
        if panel.runModal() == .OK, let url = panel.url { override = url.path }
    }
}

struct StatusPill: View {
    let text: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: ok ? "checkmark" : "xmark").font(Typo.ui(size: 9, weight: .bold))
            Text(text).font(Typo.ui(size: 11))
        }
        .foregroundStyle(ok ? Palette.work : Palette.error)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Capsule().fill((ok ? Palette.work : Palette.error).opacity(0.12)))
    }
}

// MARK: Group and page

/// A titled card of rows with a hairline between them.
struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.footer = footer; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                Group(subviews: content()) { subviews in
                    ForEach(subviews.indices, id: \.self) { i in
                        if i > 0 { Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1) }
                        subviews[i]
                    }
                }
            }
            .card()
            if let footer {
                Text(LocalizedStringKey(footer)).font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }
}

/// A page: its title and one-line purpose, then the groups, in a scroll view the search can jump into.
struct SettingsScroll<Content: View>: View {
    let page: SettingsPage
    @Binding var target: String?
    @ViewBuilder var content: () -> Content
    @ViewState private var flash: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(page.title).font(Typo.ui(size: 20, weight: .semibold))
                        Text(page.subtitle).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    }
                    content()
                }
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.settingFlash, flash)
            }
            .task(id: target) {
                guard let id = target else { return }
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation { proxy.scrollTo(id, anchor: .center) }
                flash = id
                // Not tied to this task: a new target would cancel it and leave the glow on.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1400))
                    if flash == id { flash = nil }
                }
            }
        }
    }
}
