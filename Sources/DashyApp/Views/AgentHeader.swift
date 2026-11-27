import DashyCore
import SwiftUI

/// The top of an agent pane. Four slots, each with a fixed place: identity (dot, title, star, schedule), meters
/// (folder, plan, context, cost, overlaps: what you read), levers (the model and mode capsule: what you change) and
/// one ⋯ menu for the actions. Only the pane's width picks the layout, never the content, so the header
/// doesn't change shape when a warning appears: the same token turns amber in place.
///
///  - wide: one row.
///  - mid: identity and ⋯, then meters on the left and the capsule on the right.
///  - narrow: the same, with the capsule on its own row.
struct AgentHeader: View {
    let agent: AgentSession
    var context: AgentPane.Context = .overview
    var onTop: Binding<Bool>? = nil
    @Environment(AppModel.self) private var model
    @ViewState private var width: CGFloat = 560

    enum Layout { case wide, mid, narrow }

    /// Breakpoints are for the default text size; they grow with the user's font scale.
    static func layout(width: CGFloat, scale: Double) -> Layout {
        if width >= 880 * scale { return .wide }
        if width >= 520 * scale { return .mid }
        return .narrow
    }

    private var layout: Layout { Self.layout(width: width, scale: FontSettings.shared.scale) }

    var body: some View {
        let layout = layout
        VStack(alignment: .leading, spacing: 0) {
            // Measures the width the pane offers. The header's own width can't be used: tokens that don't fit make
            // it wider than the pane, which would keep the wide layout picked.
            Color.clear.frame(height: 0).frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            HStack(spacing: 8) {
                identity
                Spacer(minLength: 8)
                if layout == .wide {
                    HeaderMeters(agent: agent, compact: false).layoutPriority(1)
                    EngineCapsule(agent: agent).padding(.leading, 4).layoutPriority(1)
                }
                HeaderMoreMenu(agent: agent, context: context, onTop: onTop).layoutPriority(1)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, layout == .wide ? 8 : 4)
            if layout == .mid {
                HStack(spacing: 8) {
                    HeaderMeters(agent: agent, compact: true)
                    Spacer(minLength: 8)
                    EngineCapsule(agent: agent).layoutPriority(1)
                }
                .padding(.horizontal, 14).padding(.bottom, 8)
            } else if layout == .narrow {
                HeaderMeters(agent: agent, compact: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 6)
                if agent.hasEngineCapsule {
                    HStack(spacing: 0) { EngineCapsule(agent: agent); Spacer(minLength: 0) }
                        .padding(.horizontal, 14).padding(.bottom, 8)
                }
            }
        }
        .clipped()
    }

    private var identity: some View {
        HStack(spacing: 8) {
            StateDot(state: agent.state)
            Text(agent.title).font(Typo.ui(size: 13.5, weight: .semibold)).lineLimit(1)
            if agent.record.scheduleId != nil { ScheduleBadge(scheduleId: agent.record.scheduleId) }
            if !agent.isSubagent { BookmarkStar(id: agent.id, on: agent.record.isBookmarked, always: true) }
        }
    }
}

extension AgentSession {
    /// There is a model or a mode to show in the header's capsule.
    var hasEngineCapsule: Bool { modelOption != nil || modeOption != nil }

    /// "High" when the effort isn't the default, so a notable value stays visible with the option in the ⋯ menu.
    var notableEffortName: String? {
        guard let e = effortOption, let name = e.currentOptionName, !name.isEmpty,
              name.lowercased() != "default", e.currentString?.lowercased() != "default" else { return nil }
        return name
    }
}

// MARK: Meters

/// What you read: folder, plan, context, cost and overlaps, as plain tokens. Digits are fixed-width, so a
/// number changing never moves its neighbours, and a token that needs you turns amber instead of a new one appearing.
struct HeaderMeters: View {
    let agent: AgentSession
    /// Mid and narrow panes drop words, not tokens.
    var compact: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let overlaps = model.store.overlaps(for: agent)
        HStack(spacing: 6) {
            Image(systemName: "folder").font(Typo.ui(size: 10.5))
            Text(agent.record.isolation == .sameDirectory ? agent.record.projectName : agent.record.directoryName)
                .lineLimit(1).truncationMode(.middle)
            if agent.isReplaying {
                Text("· loading session…")
            }
            if !agent.isReplaying, !agent.plan.isEmpty {
                dot
                PlanButton(plan: agent.plan)
            }
            if let u = agent.usage {
                dot
                let hot = u.fraction >= 0.7
                Text(compact ? "\(Int(u.fraction * 100))%" : "\(Int(u.fraction * 100))% context")
                    .foregroundStyle(hot ? Palette.need : .secondary)
                    .fontWeight(hot ? .semibold : .regular)
                    .help("\(Int(u.fraction * 100))% of the context window used")
                    .fixedSize()
            }
            if agent.cost > 0 || agent.record.budget != nil {
                dot
                BudgetCostLabel(agent: agent).fixedSize()
            }
            if !overlaps.isEmpty {
                dot
                Label(compact ? "\(overlaps.count)" : "\(overlaps.count) overlap", systemImage: "exclamationmark.triangle.fill")
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.need)
                    .fixedSize()
                    .help(overlaps.prefix(4).map { "“\($0.otherTitle)” touched \($0.path)" }.joined(separator: "\n"))
            }
        }
        .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
    }

    private var dot: some View { Text("·").foregroundStyle(.tertiary) }
}

/// "plan 2/4" in the meters; click for the steps and their states.
struct PlanButton: View {
    let plan: [PlanEntry]
    @ViewState private var open = false

    var body: some View {
        let done = plan.filter { $0.status == .completed }.count
        Button { open.toggle() } label: {
            HStack(spacing: 3) {
                Text("plan \(done)/\(plan.count)")
                Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .semibold))
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the plan")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader("Plan", trailing: "\(done)/\(plan.count)")
                // A ScrollView has no height of its own, so it only wraps a list too long for the popover.
                if plan.count > 12 {
                    ScrollView { PlanSteps(plan: plan) }.frame(height: 360)
                } else {
                    PlanSteps(plan: plan)
                }
            }
            .padding(12)
            .frame(width: 320)
        }
    }
}

/// A thin line under the header that doubles as the context gauge: it fills with the context used and turns amber
/// from 70%, next to the number. Without usage it is a plain divider.
struct ContextGauge: View {
    let agent: AgentSession

    var body: some View {
        let f = agent.usage.map { max(0, min(1, $0.fraction)) }
        Rectangle().fill(Color.primary.opacity(0.1))
            .frame(height: f == nil ? 1 : 2)
            .overlay(alignment: .leading) {
                if let f {
                    GeometryReader { g in
                        Rectangle().fill(f >= 0.7 ? Palette.need : Color.secondary.opacity(0.45))
                            .frame(width: g.size.width * f)
                    }
                }
            }
    }
}

// MARK: Levers

/// What you change: the model and the mode, as one capsule with two segments that each open their own menu.
/// Effort is in the ⋯ menu; it shows on the model segment only when it isn't the default. Plan mode is tinted.
struct EngineCapsule: View {
    let agent: AgentSession

    var body: some View {
        let model = agent.modelOption
        let mode = agent.modeOption
        if model != nil || mode != nil {
            HStack(spacing: 0) {
                if let model {
                    segment(model, text: [model.currentOptionName ?? model.name, agent.notableEffortName].compactMap { $0 }.joined(separator: " · "),
                            plan: false)
                }
                if model != nil, mode != nil { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 12) }
                if let mode {
                    segment(mode, text: mode.currentOptionName ?? mode.name, plan: mode.currentString == "plan")
                }
            }
            .background(Palette.subtle, in: Capsule())
            .clipShape(Capsule())
            .fixedSize()
        }
    }

    private func segment(_ option: SessionConfigOption, text: String, plan: Bool) -> some View {
        Menu {
            ForEach(option.options) { o in
                Button {
                    Task { await agent.setOption(option, value: o.value) }
                } label: {
                    if o.value == option.currentString { Label(o.name, systemImage: "checkmark") } else { Text(o.name) }
                }
            }
        } label: {
            Text(text)
                .font(Typo.ui(size: 11.5, weight: plan ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(plan ? Color.accentColor : .secondary)
                .padding(.horizontal, 9).padding(.vertical, 2.5)
                .background(plan ? Palette.accentSoft : .clear)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(agent.status != .ready)
        .help(option.description ?? option.name)
    }
}

// MARK: Actions

/// Review, focus, terminal, pop-out, keep on top and the effort level. The icon is tinted while focus mode is
/// on, since the mode is no longer shown as a button of its own.
struct HeaderMoreMenu: View {
    let agent: AgentSession
    var context: AgentPane.Context
    var onTop: Binding<Bool>?
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Menu {
            if context != .review {
                Button("Review Changes  ⌘D") { model.toggleReview() }
            }
            Toggle("Focus Mode", isOn: Binding(get: { agent.record.isFocus }, set: { model.store.setFocus(agent.id, $0) }))
            Button("Terminal  ⌃`") { model.toggleTerminal(agent) }
            if let onTop {
                Toggle("Keep Window on Top", isOn: onTop)
            }
            if context != .window {
                Button("Pop Out Chat  ⌥⇧⌘↩") { openWindow(id: "chat", value: agent.id) }
            }
            if let effort = agent.effortOption {
                Divider()
                Menu("Effort: \(effort.currentOptionName ?? effort.name)") {
                    ForEach(effort.options) { o in
                        Button {
                            Task { await agent.setOption(effort, value: o.value) }
                        } label: {
                            if o.value == effort.currentString { Label(o.name, systemImage: "checkmark") } else { Text(o.name) }
                        }
                    }
                }
                .disabled(agent.status != .ready)
            }
        } label: {
            Icon("ellipsis", role: agent.record.isFocus ? .active : .muted)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(agent.record.isFocus ? "More (focus mode is on)" : "More")
    }
}
