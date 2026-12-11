import DashyCore
import SwiftUI

/// The top of an agent pane. Four slots, each with a fixed place: identity (dot, title, star, schedule), meters
/// (folder, plan, context, cost, overlaps: what you read), levers (the model and mode capsule: what you change) and
/// one ⋯ menu for the actions. A token that needs you turns amber in place instead of a new one appearing.
///
/// The layout follows what fits, not a width: everything goes on one row if the title keeps a useful width,
/// else the meters and the capsule share a second row, else the capsule gets a third. See `HeaderFlow`.
struct AgentHeader: View {
    let agent: AgentSession
    var context: AgentPane.Context = .overview
    var onTop: Binding<Bool>? = nil

    var body: some View {
        HeaderFlow {
            identity.headerSlot(.identity)
            HeaderMeters(agent: agent).headerSlot(.meters)
            if agent.hasEngineCapsule { EngineCapsule(agent: agent).headerSlot(.capsule) }
            HeaderMoreMenu(agent: agent, context: context, onTop: onTop).headerSlot(.actions)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
        .clipped()
    }

    private var identity: some View {
        HStack(spacing: 8) {
            StateDot(state: agent.state)
            Text(agent.title).font(Typo.ui(size: 13.5, weight: .semibold)).lineLimit(1)
            if agent.record.scheduleId != nil { ScheduleBadge(scheduleId: agent.record.scheduleId) }
            if !agent.isSubagent { BookmarkStar(id: agent.id, on: agent.record.isBookmarked, always: true) }
            if !agent.isSubagent, agent.record.plannedPrompt == nil { VersionsButton(agent: agent) }
        }
    }
}

enum HeaderSlot { case identity, meters, capsule, actions }

private struct HeaderSlotKey: LayoutValueKey { static let defaultValue: HeaderSlot = .identity }

extension View {
    func headerSlot(_ slot: HeaderSlot) -> some View { layoutValue(key: HeaderSlotKey.self, value: slot) }
}

/// Places the four slots by what fits:
///  - one row, when the title still fits (up to `titleMin` points of it) next to the meters, the capsule and ⋯;
///  - else identity and ⋯ on the first row, meters left and the capsule right on the second;
///  - else the capsule moves to a third row.
/// The meters shorten their own words when their row is tight (see `HeaderMeters`), and the folder name is the
/// one thing that truncates, never below `folderMin`.
struct HeaderFlow: Layout {
    var gap: CGFloat = 8
    var rowGap: CGFloat = 5
    var titleMin: CGFloat = 240
    var folderMin: CGFloat = 64

    struct Placement { var slot: HeaderSlot; var origin: CGPoint; var width: CGFloat; var height: CGFloat }

    /// The last arrangement and the width it was for. SwiftUI asks `sizeThatFits` and then `placeSubviews` (often
    /// several times) at the same width, and each arrangement measures every slot a few times over; this keeps the
    /// answer until SwiftUI rebuilds the cache (it does when the subviews or environment change).
    struct Cache {
        var width: CGFloat?
        var placements: [Placement] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func arranged(width: CGFloat, subviews: Subviews, cache: inout Cache) -> ([Placement], CGFloat) {
        if cache.width == width { return (cache.placements, cache.height) }
        let (placements, height) = arrange(width: width, subviews: subviews)
        cache = Cache(width: width, placements: placements, height: height)
        return (placements, height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 560
        let (_, height) = arranged(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let (placements, _) = arranged(width: bounds.width, subviews: subviews, cache: &cache)
        for p in placements {
            guard let v = subviews.first(where: { $0[HeaderSlotKey.self] == p.slot }) else { continue }
            v.place(at: CGPoint(x: bounds.minX + p.origin.x, y: bounds.minY + p.origin.y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: p.width, height: p.height))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> ([Placement], CGFloat) {
        func slot(_ s: HeaderSlot) -> LayoutSubview? { subviews.first { $0[HeaderSlotKey.self] == s } }
        guard let identity = slot(.identity), let actions = slot(.actions) else { return ([], 0) }
        let meters = slot(.meters)
        let capsule = slot(.capsule)
        func ideal(_ v: LayoutSubview?) -> CGSize { v?.sizeThatFits(.unspecified) ?? .zero }
        func height(_ v: LayoutSubview?, _ w: CGFloat) -> CGFloat { v?.sizeThatFits(ProposedViewSize(width: w, height: nil)).height ?? 0 }

        let aW = ideal(actions).width
        let cW = ideal(capsule).width
        let cGap = cW > 0 ? gap : 0
        let mFull = ideal(meters).width
        // The meters with their shortest words; a zero-width ask gives that, minus the folder name, which is why
        // `folderMin` is added back.
        let mZero = meters?.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width ?? 0
        let mMin = min(mFull, mZero + folderMin)
        // The title keeps its full width, or `titleMin` points if it is longer than that: a title that would be
        // cut moves the meters to their own row instead.
        let idMin = min(ideal(identity).width, identity.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width + titleMin)

        var out: [Placement] = []
        func add(_ v: LayoutSubview?, x: CGFloat, y: CGFloat, w: CGFloat, rowHeight: CGFloat) {
            guard let v else { return }
            let h = v.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            out.append(Placement(slot: v[HeaderSlotKey.self], origin: CGPoint(x: x, y: y + (rowHeight - h) / 2), width: w, height: h))
        }

        // One row: identity takes what the others leave.
        let oneRowFixed = mMin + cGap + cW + aW + 3 * gap
        if meters != nil, idMin + oneRowFixed <= width {
            let mW = min(mFull, width - idMin - cGap - cW - aW - 3 * gap)
            let idW = width - mW - cGap - cW - aW - 3 * gap
            let h = max(height(identity, idW), height(meters, mW), height(capsule, cW), height(actions, aW))
            var x: CGFloat = 0
            add(identity, x: 0, y: 0, w: idW, rowHeight: h); x += idW + gap
            add(meters, x: x, y: 0, w: mW, rowHeight: h); x += mW + gap
            add(capsule, x: x, y: 0, w: cW, rowHeight: h); x += cW + cGap
            add(actions, x: x, y: 0, w: aW, rowHeight: h)
            return (out, h)
        }

        // Identity and ⋯ on the first row.
        let idW = width - aW - gap
        let h1 = max(height(identity, idW), height(actions, aW))
        add(identity, x: 0, y: 0, w: idW, rowHeight: h1)
        add(actions, x: width - aW, y: 0, w: aW, rowHeight: h1)
        var y = h1
        guard let meters else { return (out, y) }
        y += rowGap

        if mMin + cGap + cW <= width {
            let mW = min(mFull, width - cW - cGap)
            let h2 = max(height(meters, mW), height(capsule, cW))
            add(meters, x: 0, y: y, w: mW, rowHeight: h2)
            add(capsule, x: width - cW, y: y, w: cW, rowHeight: h2)
            return (out, y + h2)
        }

        let h2 = height(meters, width)
        add(meters, x: 0, y: y, w: width, rowHeight: h2)
        y += h2
        if capsule != nil {
            y += rowGap
            let h3 = height(capsule, cW)
            add(capsule, x: 0, y: y, w: cW, rowHeight: h3)
            y += h3
        }
        return (out, y)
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
    @Environment(AppModel.self) private var model

    var body: some View {
        // Full words when the row has room, otherwise the short forms ("82%", "⚠ 1").
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
    }

    private func row(compact: Bool) -> some View {
        let overlaps = model.store.overlaps(for: agent)
        return HStack(spacing: 6) {
            Image(systemName: "folder").font(Typo.ui(size: 10.5))
            Text(agent.record.isolation == .sameDirectory ? agent.record.projectName : agent.record.directoryName)
                .lineLimit(1).truncationMode(.middle)
            if model.store.settings.hasMultipleProviders || agent.record.providerID != .claude {
                Text("· \(model.store.settings.provider(agent.record.providerID)?.name ?? agent.record.providerID.rawValue)").lineLimit(1)
            }
            if agent.isReplaying {
                Text("· loading session…")
            }
            if !agent.isReplaying, !agent.plan.isEmpty {
                dot
                PlanButton(plan: agent.plan)
            }
            if let u = agent.usage {
                dot
                ContextButton(agent: agent, usage: u, compact: compact)
            }
            if agent.totalCost > 0 || agent.record.budget != nil {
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
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let model = agent.modelOption
        let mode = agent.modeOption
        let effort = appModel.store.settings.showEffortInModelCapsule ?? true ? agent.effortOption : nil
        if model != nil || mode != nil {
            HStack(spacing: 0) {
                if let model {
                    segment(model, text: model.currentOptionName ?? model.name, plan: false)
                }
                if model != nil, let effort, let name = agent.notableEffortName {
                    Text("·").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
                    segment(effort, text: name, plan: false)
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
            Icon("ellipsis", role: .muted)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }
}
