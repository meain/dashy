import DashyCore
import SwiftUI

/// A request the agent is blocked on. `compact` is the Overview-card variant.
struct RequestCard: View {
    let agent: AgentSession
    let request: PendingRequest
    var compact: Bool
    /// Only the frontmost card gets bare-key shortcuts.
    var primary = true

    var body: some View {
        Group {
            switch request.kind {
            case .permission(let r):
                PermissionCard(agent: agent, request: request, permission: r, compact: compact, primary: primary)
            case .question(let f):
                QuestionCard(agent: agent, request: request, form: f, compact: compact, primary: primary)
            case .form(let f):
                FormCard(agent: agent, request: request, form: f, compact: compact)
            case .url(let message, let url):
                URLCard(agent: agent, request: request, message: message, url: url, compact: compact)
            }
        }
    }
}

// MARK: - Permission

struct PermissionCard: View {
    let agent: AgentSession
    let request: PendingRequest
    let permission: RequestPermissionRequest
    let compact: Bool
    let primary: Bool
    @ViewState private var moreOpen = false
    @Environment(AppModel.self) private var model

    private var tool: ToolCallFields { permission.toolCall }
    private var existing: ToolCallState? { agent.tools[tool.toolCallId] }
    private var command: String? { tool.rawInput?["command"]?.stringValue ?? existing?.command }
    private var planText: String? { tool.rawInput?["plan"]?.stringValue ?? existing?.rawInput?["plan"]?.stringValue }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 8) {
                if !compact { StateDot(state: .needsYou) }
                Text(question).font(Typo.ui(size: compact ? 12 : 13, weight: .semibold))
                if agent.isSubagent { Pill(text: agent.subagentName ?? "subagent") }
                Spacer()
            }
            preview
            buttons
        }
        .padding(compact ? 9 : 13)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: compact ? 8 : 10))
        .overlay(RoundedRectangle(cornerRadius: compact ? 8 : 10).strokeBorder(compact ? .clear : Palette.need, lineWidth: 1.5))
    }

    private var question: String {
        if request.isPlanApproval { return compact ? "Exit plan mode and start implementing?" : "Plan ready — exit plan mode and start implementing?" }
        if command != nil { return compact ? "Run command" : "Allow the agent to run this command?" }
        // OpenCode's request for a folder outside the project: the title is just the folder.
        if let dir = tool.rawInput?["parentDir"]?.stringValue { return compact ? "Access \(dir)" : "Allow the agent to access \(dir)?" }
        let title = tool.title ?? existing?.title ?? "this action"
        return compact ? title : "Allow \(title)?"
    }

    @ViewBuilder private var preview: some View {
        if request.isPlanApproval, let plan = planText {
            if compact {
                // Strip only leading markdown markers (#, -, *), so inline **bold** survives.
                let flat = plan.split(separator: "\n")
                    .map { $0.replacingOccurrences(of: #"^\s*(#+|[-*]|\d+\.)\s+"#, with: "", options: .regularExpression) }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && $0.lowercased() != "plan" }
                    .joined(separator: " · ")
                Text(MarkdownText.monoCode(MarkdownText.inline(flat), size: 12)).font(Typo.ui(size: 12)).lineLimit(3)
            } else {
                let lines = plan.split(separator: "\n", omittingEmptySubsequences: false).count
                ScrollView { MarkdownText(text: plan).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                    .frame(height: min(280, CGFloat(lines) * 21 + 24))
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
            }
        } else if let command {
            if compact {
                Text(command)
                    .font(Typo.ui(size: 12, design: .monospaced))
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Highlighted, with "Show full command", so a long command can be read in full before approving.
                CommandBlock(command: command, clampLines: 8, background: Palette.card)
            }
        } else if !compact, let diffs = cachedDiffs, !diffs.isEmpty {
            ForEach(Array(diffs.enumerated()), id: \.offset) { _, d in
                VStack(alignment: .leading, spacing: 4) {
                    Text(Format.relative(d.path, to: agent.record.cwd)).font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                    // Not applied yet, so Review can't show the rest: the card expands in place instead.
                    DiffHunksView(hunks: d.hunks, path: d.path, maxLines: 30, expandable: true).background(Palette.card)
                }
            }
        } else if let p = (tool.locations ?? existing?.locations)?.first?.path {
            Text(Format.relative(p, to: agent.record.cwd)).font(Typo.ui(size: 12, design: .monospaced))
        }
    }

    /// Prefer the diffs the tool call already computed; fall back to the request's own content, diffed
    /// once per request (Myers over the full texts used to run again on every redraw of the card).
    private var cachedDiffs: [FileDiff]? {
        if let e = existing, !e.fileDiffs.isEmpty { return e.fileDiffs }
        guard let content = tool.content else { return nil }
        if let d = Self.requestDiffs[request.id] { return d }
        let d = content.compactMap(diffOf)
        if Self.requestDiffs.count > 64 { Self.requestDiffs.removeAll() }
        Self.requestDiffs[request.id] = d
        return d
    }

    /// A request's content never changes, so its diffs are kept by request id.
    @MainActor private static var requestDiffs: [PendingRequest.ID: [FileDiff]] = [:]

    private func diffOf(_ c: ToolCallContent) -> FileDiff? {
        if case .diff(let p, let o, let n) = c { return FileDiff.fromTexts(path: p, old: o, new: n, context: 2) }
        return nil
    }

    /// On a plan card Approve sends `PendingRequest.approveOption`, the same one ↩ on the grid and a
    /// notification's Allow send. Other permissions show every option, so nothing is singled out.
    private var approve: PermissionOption? {
        request.isPlanApproval ? request.approveOption : nil
    }

    /// On a plan card (Overview and chat) only Approve and Reject show; the other allow options sit behind "More".
    private var folded: [PermissionOption] {
        guard let approve else { return [] }
        return ordered.filter { $0.id != approve.id && ($0.kind == .allowOnce || $0.kind == .allowAlways) }
    }

    private var visible: [PermissionOption] {
        ordered.filter { o in !folded.contains { $0.id == o.id } }
    }

    private func isApprove(_ o: PermissionOption) -> Bool {
        approve.map { $0.id == o.id } ?? (o.kind == .allowOnce)
    }

    /// The kind that decides an option's shortcut: Approve always gets the allow-once one.
    private func shortcutKind(_ o: PermissionOption) -> PermissionOption.Kind {
        isApprove(o) ? .allowOnce : o.kind
    }

    /// The adapter's full option names when they fit; in a narrow pane short labels (Allow / Always / Deny),
    /// then without the "Next waiting agent" hint, rather than truncated "Allow…" / "Alway…".
    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            buttonRow(short: false, nextHint: true)
            buttonRow(short: true, nextHint: true)
            buttonRow(short: true, nextHint: false)
        }
    }

    private func buttonRow(short: Bool, nextHint: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(visible) { o in
                let text = short ? shortLabel(o) : label(o)
                Button { choose(o) } label: {
                    HStack(spacing: 5) {
                        Text(text)
                        if primary && !compact, let k = keyHint(o) { Kbd(k) }
                    }
                }
                .modifier(PermissionShortcut(kind: shortcutKind(o), enabled: primary && !compact && hasShortcut(o)))
                .buttonStyle(DashyButtonStyle(isApprove(o) ? .prominent : .standard))
                .controlSize(compact ? .small : .regular)
                .help(o.name)
            }
            if !folded.isEmpty || openablePlan != nil { moreButton }
            Spacer(minLength: 0)
            if !compact && nextHint {
                Text("Next waiting agent").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                Kbd("⌘J")
            }
        }
    }

    /// The narrow-pane label: plan cards keep Approve / Reject, other permissions use the kind's short word.
    private func shortLabel(_ o: PermissionOption) -> String {
        if request.isPlanApproval { return label(o) }
        switch o.kind {
        case .allowOnce: return "Allow"
        case .allowAlways: return "Always"
        case .rejectOnce: return "Deny"
        case .rejectAlways: return "Never"
        }
    }

    private var openablePlan: String? { request.isPlanApproval ? planText : nil }

    private var moreButton: some View {
        Button { moreOpen = true } label: { Text("More ▾") }
            .buttonStyle(.dashy)
            .controlSize(.small)
            .popover(isPresented: $moreOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    if let plan = openablePlan {
                        Button { moreOpen = false; model.openPlanInBrowser(plan, agent: agent) } label: {
                            Text("Open plan in browser").font(Typo.ui(size: 12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        .buttonStyle(.dashyBorderless)
                    }
                    ForEach(folded) { o in
                        Button { moreOpen = false; choose(o) } label: {
                            Text(shortName(o)).font(Typo.ui(size: 12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        .buttonStyle(.dashyBorderless)
                    }
                }
                .padding(6)
                .frame(width: 250)
            }
    }

    /// The adapter's option name without the "Yes, and" lead-in and any "(72% used)" note, capitalised.
    private func shortName(_ o: PermissionOption) -> String {
        let short = o.name
            .replacingOccurrences(of: #"^Yes,\s*(and\s+)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\([^)]*used[^)]*\)"#, with: "", options: .regularExpression)
        return short.prefix(1).uppercased() + short.dropFirst()
    }

    private var ordered: [PermissionOption] {
        let rank: [PermissionOption.Kind: Int] = [.allowOnce: 0, .allowAlways: 1, .rejectOnce: 2, .rejectAlways: 3]
        return permission.options.sorted { (rank[$0.kind] ?? 9) < (rank[$1.kind] ?? 9) }
    }

    private func label(_ o: PermissionOption) -> String {
        if request.isPlanApproval {
            if isApprove(o) { return "Approve" }
            return o.kind == .rejectOnce ? "Reject" : shortName(o)
        }
        if compact {
            switch o.kind {
            case .allowOnce: return "Allow"
            case .allowAlways: return "Always"
            case .rejectOnce: return "Deny"
            case .rejectAlways: return "Never"
            }
        }
        return o.name
    }

    /// ⌥⌘↩ belongs to the first always-option only; the others are click-only.
    private func hasShortcut(_ o: PermissionOption) -> Bool {
        shortcutKind(o) != .allowAlways || o.optionId == ordered.first { $0.kind == .allowAlways }?.optionId
    }

    private func keyHint(_ o: PermissionOption) -> String? {
        guard hasShortcut(o) else { return nil }
        switch shortcutKind(o) {
        // Modified so typing in the composer can never trigger them.
        case .allowOnce: return "⇧⌘↩"
        case .allowAlways: return "⌥⌘↩"
        case .rejectOnce: return "⇧⌘⌫"
        case .rejectAlways: return nil
        }
    }

    private func choose(_ o: PermissionOption) {
        agent.answerPermission(request.id, optionId: o.optionId)
    }
}

struct PermissionShortcut: ViewModifier {
    let kind: PermissionOption.Kind
    let enabled: Bool
    func body(content: Content) -> some View {
        if !enabled {
            content
        } else {
            switch kind {
            case .allowOnce: content.keyboardShortcut(.return, modifiers: [.command, .shift])
            case .allowAlways: content.keyboardShortcut(.return, modifiers: [.command, .option])
            case .rejectOnce: content.keyboardShortcut(.delete, modifiers: [.command, .shift])
            case .rejectAlways: content
            }
        }
    }
}

// MARK: - AskUserQuestion

struct QuestionCard: View {
    let agent: AgentSession
    let request: PendingRequest
    let form: QuestionForm
    let compact: Bool
    let primary: Bool
    /// Answers, the typed "Other" text and the question shown live in `QuestionDrafts`, not in view state:
    /// the pane is rebuilt per agent, so view state would be lost on every agent switch.
    private var drafts: QuestionDrafts { .shared }
    private var answers: QuestionAnswers {
        get { drafts.draft(request.id).answers }
        nonmutating set { drafts.update(request.id, owner: agent.id) { $0.answers = newValue } }
    }
    private var index: Int {
        get { drafts.draft(request.id).index }
        nonmutating set { drafts.update(request.id, owner: agent.id) { $0.index = newValue } }
    }
    @ViewState private var focusedOption: String?
    @FocusState private var otherFocused: Bool
    @Environment(AppModel.self) private var model

    private var q: Question { form.questions[min(index, form.questions.count - 1)] }
    private var isLast: Bool { index >= form.questions.count - 1 }

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    // Overview card: answer a single single-select question with number keys.
    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(form.questions.first?.question ?? form.message).font(Typo.ui(size: 12, weight: .semibold)).lineLimit(2)
            if form.questions.count == 1, let q1 = form.questions.first, !q1.multiSelect {
                FlowRow {
                    ForEach(Array(q1.options.enumerated()), id: \.offset) { i, o in
                        Button {
                            var a = QuestionAnswers()
                            a.select(q1, o.label)
                            drafts.clear(request.id)
                            agent.answerQuestion(request.id, form: form, answers: a)
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(i + 1)").font(Typo.ui(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                                Text(o.label)
                            }
                        }
                        .buttonStyle(.dashy).controlSize(.small)
                    }
                }
            } else {
                Text("\(form.questions.count) question\(form.questions.count == 1 ? "" : "s") — open to answer")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private var fullBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                StateDot(state: .needsYou)
                Text(form.questions.count == 1 ? "The agent has a question" : "The agent has \(form.questions.count) questions")
                    .font(Typo.ui(size: 13, weight: .semibold))
                if agent.isSubagent { Pill(text: agent.subagentName ?? "subagent") }
                Spacer()
                if form.questions.count > 1 {
                    ForEach(Array(form.questions.enumerated()), id: \.offset) { i, qq in
                        Button { index = i } label: {
                            Text(qq.header ?? "Q\(i + 1)")
                                .font(Typo.ui(size: 11.5, weight: i == index ? .semibold : .regular))
                                .padding(.horizontal, 9).padding(.vertical, 2)
                                .foregroundStyle(i == index ? Color.white : (answers.isAnswered(qq) ? Palette.work : .secondary))
                                .background(i == index ? Palette.need : Palette.card, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Palette.needBackground)

            if hasPreview {
                // Side by side when there's room (full window), stacked in Overview's narrower pane.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        options.frame(minWidth: 340, maxWidth: .infinity, alignment: .topLeading)
                        // A border, not a Divider: a vertical Divider is height-flexible and would stretch the card.
                        previewPane.frame(minWidth: 300, maxWidth: .infinity)
                            .overlay(alignment: .leading) { Rectangle().fill(Palette.line).frame(width: 1) }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        options.frame(maxWidth: .infinity, alignment: .topLeading)
                        previewPane.frame(maxWidth: .infinity)
                            .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                    }
                }
            } else {
                options.frame(maxWidth: .infinity, alignment: .topLeading)
            }

            Divider()
            HStack(spacing: 8) {
                Text(q.multiSelect ? "1–\(q.options.count) toggle" : "1–\(q.options.count) pick")
                    .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button { drafts.clear(request.id); agent.declineElicitation(request.id) } label: {
                    HStack(spacing: 4) { Text("Skip"); if primary { Kbd("⌥⌘⌫") } }
                }
                .modifier(OptionalShortcut(key: .delete, modifiers: [.command, .option], enabled: primary))
                Button("Cancel turn") { agent.cancel() }
                if isLast {
                    Button { submit() } label: {
                        HStack(spacing: 4) { Text("Submit"); if primary { Kbd("⇧⌘↩") } }
                    }
                    .buttonStyle(.dashyProminent)
                    .modifier(OptionalShortcut(key: .return, modifiers: [.command, .shift], enabled: primary))
                    .disabled(!form.questions.contains { answers.isAnswered($0) })
                } else {
                    Button { index += 1 } label: {
                        HStack(spacing: 4) { Text("Next"); if primary { Kbd("⇧⌘↩") } }
                    }
                    .buttonStyle(.dashyProminent)
                    .modifier(OptionalShortcut(key: .return, modifiers: [.command, .shift], enabled: primary))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.need, lineWidth: 1.5))
        .onChange(of: index) { _, _ in focusedOption = q.options.first?.label }
        .onAppear { drafts.prune(agent); focusedOption = q.options.first?.label; registerKeys() }
        // Gone because the request was answered or cancelled (any route), or only because another agent
        // was selected: the draft is dropped in the first case and kept in the second.
        .onDisappear { KeyRouter.shared.clearDigits(owner: keyOwner); drafts.prune(agent) }
    }

    private var hasPreview: Bool { q.options.contains { $0.preview != nil } }

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(q.question).font(Typo.ui(size: 14, weight: .semibold)).padding(.bottom, 2)
            ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in
                let on = answers.isSelected(q, o.label)
                Button { pick(i) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Text("\(i + 1)")
                            .font(Typo.ui(size: 11, weight: .semibold, design: .monospaced))
                            .frame(width: 20, height: 18)
                            .foregroundStyle(on ? Color.white : .secondary)
                            .background(on ? Color.accentColor : Palette.subtle, in: RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o.label).font(Typo.ui(size: 13))
                            if let d = o.description { Text(d).font(Typo.ui(size: 12)).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        if q.multiSelect { Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Color.accentColor : .secondary) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .background(on ? Color.accentColor.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor : Palette.line))
                }
                .buttonStyle(.plain)
                .onHover { if $0 { focusedOption = o.label } }
            }
            FieldBox(prompt: q.multiSelect ? "Other — add your own answer…" : "Other — type your own answer or add a note…",
                     text: Binding(get: { answers.custom[q.key] ?? "" }, set: { answers.custom[q.key] = $0 }))
                .focused($otherFocused)
                .onSubmit {
                    if !isLast { index += 1 } else if form.questions.contains(where: { answers.isAnswered($0) }) { submit() }
                }
        }
        .padding(14)
    }

    private var previewPane: some View {
        let o = q.options.first { $0.label == focusedOption } ?? q.options.first
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Preview · \(o?.label ?? "")")
            ScrollView {
                Text(o?.preview ?? "No preview for this option")
                    .font(Typo.ui(size: 11.5, design: .monospaced))
                    .foregroundStyle(o?.preview == nil ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 80, maxHeight: 220)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
        }
        .padding(14)
        .background(Palette.subtle.opacity(0.3))
    }

    private func submit() {
        let a = answers
        drafts.clear(request.id)
        agent.answerQuestion(request.id, form: form, answers: a)
    }

    /// Pick option `i` of the current question (click or number key).
    private func pick(_ i: Int) {
        guard q.options.indices.contains(i) else { return }
        let o = q.options[i]
        answers.select(q, o.label)
        focusedOption = o.label
        if !q.multiSelect && form.questions.count == 1 && (answers.custom[q.key] ?? "").isEmpty {
            // Single question, single select: picking is answering.
            submit()
        } else if !q.multiSelect && !isLast {
            index += 1
        }
    }

    private var keyOwner: UUID { UUID(uuidString: request.id) ?? agent.id }

    private func registerKeys() {
        guard primary, !compact else { return }
        KeyRouter.shared.setDigits(owner: keyOwner) { n in pick(n - 1) }
    }
}

/// Half-filled AskUserQuestion cards, by request id. Kept outside the view so an answer in progress
/// survives switching to another agent and back. An entry goes when its request is answered or cancelled.
@MainActor @Observable final class QuestionDrafts {
    static let shared = QuestionDrafts()

    struct Draft {
        var answers = QuestionAnswers()
        var index = 0
        /// The session the request belongs to, so `prune` can drop its finished ones.
        var owner: UUID?
    }

    private var drafts: [PendingRequest.ID: Draft] = [:]

    func draft(_ id: PendingRequest.ID) -> Draft { drafts[id] ?? Draft() }

    func update(_ id: PendingRequest.ID, owner: UUID, _ change: (inout Draft) -> Void) {
        var d = drafts[id] ?? Draft()
        d.owner = owner
        change(&d)
        drafts[id] = d
    }

    func clear(_ id: PendingRequest.ID) {
        if drafts[id] != nil { drafts[id] = nil }
    }

    /// Drop this session's drafts whose request is no longer pending (answered here, from a notification
    /// or the CLI, or cancelled with the turn).
    func prune(_ agent: AgentSession) {
        let live = Set(agent.pending.map(\.id))
        let dead = drafts.filter { $0.value.owner == agent.id && !live.contains($0.key) }.map(\.key)
        for id in dead { drafts[id] = nil }
    }
}

struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.keyboardShortcut(key, modifiers: modifiers) } else { content }
    }
}

/// Wrapping horizontal layout for option chips. Items in a row are centred vertically.
/// A `FlowSeparator` is drawn only between two items on the same row, never at a row's start or end.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    /// The ideal size of each item, measured once per layout pass instead of in both sizing and placing.
    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0[FlowSeparator.Key.self] ? FlowSeparator.size : $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let width = proposal.width ?? 400
        let frames = arrange(width: width, sizes: cache, subviews: subviews)
        return CGSize(width: width, height: frames.compactMap { $0?.maxY }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        for (s, f) in zip(subviews, arrange(width: bounds.width, sizes: cache, subviews: subviews)) {
            // A hidden separator gets a zero proposal; it takes whatever it's offered, so it vanishes.
            let f = f ?? .zero
            s.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }

    private func arrange(width: CGFloat, sizes: [CGSize], subviews: Subviews) -> [CGRect?] {
        var frames = [CGRect?](repeating: nil, count: subviews.count)
        var row: [Int] = [], x: CGFloat = 0, y: CGFloat = 0
        func endRow() {
            let h = row.map { sizes[$0].height }.max() ?? 0
            for i in row { frames[i] = CGRect(x: frames[i]!.minX, y: y + (h - sizes[i].height) / 2, width: sizes[i].width, height: sizes[i].height) }
            if !row.isEmpty { y += h + spacing }
            row = []; x = 0
        }
        for i in subviews.indices {
            let sz = sizes[i]
            if subviews[i][FlowSeparator.Key.self] {
                // Only between two items: skip it at a row start, at the end, or when the next item wraps.
                guard x > 0, i + 1 < subviews.count,
                      x + sz.width + FlowSeparator.margin * 2 + spacing + sizes[i + 1].width <= width else { continue }
                frames[i] = CGRect(origin: CGPoint(x: x + FlowSeparator.margin, y: 0), size: sz)
                row.append(i)
                x += sz.width + FlowSeparator.margin * 2 + spacing
                continue
            }
            if x + sz.width > width, x > 0 { endRow() }
            frames[i] = CGRect(origin: CGPoint(x: x, y: 0), size: sz)
            row.append(i)
            x += sz.width + spacing
        }
        endRow()
        return frames
    }
}

/// A thin vertical rule for `FlowRow`. A `Divider` can't be used there: outside an HStack it draws horizontally.
struct FlowSeparator: View {
    nonisolated static let size = CGSize(width: 1, height: 14)
    nonisolated static let margin: CGFloat = 4

    var body: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).layoutValue(key: Key.self, value: true)
    }

    enum Key: LayoutValueKey { static let defaultValue = false }
}

// MARK: - Generic form

struct FormCard: View {
    let agent: AgentSession
    let request: PendingRequest
    let form: GenericForm
    let compact: Bool
    @ViewState private var values: [String: JSONValue] = [:]
    @ViewState private var numberText: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StateDot(state: .needsYou)
                Text(form.message.isEmpty ? "Input requested" : form.message).font(Typo.ui(size: 13, weight: .semibold))
            }
            if compact {
                Text("\(form.fields.count) field\(form.fields.count == 1 ? "" : "s") — open to answer").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            } else {
                ForEach(form.fields) { f in field(f) }
                HStack {
                    Spacer()
                    Button("Decline") { agent.declineElicitation(request.id) }
                    Button("Cancel") { agent.cancelElicitation(request.id) }
                    Button("Submit") { agent.answerForm(request.id, content: values) }
                        .buttonStyle(.dashyProminent)
                        .disabled(form.fields.contains { $0.required && values[$0.key] == nil })
                }
            }
        }
        .padding(13)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.need, lineWidth: compact ? 0 : 1.5))
        .onAppear {
            for f in form.fields {
                if let d = f.defaultValue, values[f.key] == nil { values[f.key] = d }
                // A toggle always shows a value, so it always has one.
                if case .boolean = f.kind, values[f.key] == nil { values[f.key] = .bool(false) }
            }
        }
    }

    @ViewBuilder private func field(_ f: FormField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(f.title + (f.required ? " *" : "")).font(Typo.ui(size: 12, weight: .medium))
            if let d = f.description { Text(d).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary) }
            switch f.kind {
            case .text:
                FieldBox(prompt: "", text: Binding(get: { values[f.key]?.stringValue ?? "" },
                                                   set: { values[f.key] = $0.isEmpty ? nil : .string($0) }))
            case .number(let integer):
                // Keep the raw text so partial input like "-" or "1." survives; only the parsed value is sent.
                FieldBox(prompt: "", text: Binding(get: { numberText[f.key] ?? values[f.key]?.doubleValue.map { integer ? String(Int($0)) : String($0) } ?? "" },
                                                   set: { s in
                                                       numberText[f.key] = s
                                                       if integer, let i = Int(s) { values[f.key] = .int(i) }
                                                       else if !integer, let d = Double(s) { values[f.key] = .double(d) }
                                                       else { values[f.key] = nil }
                                                   }), width: 160)
            case .boolean:
                Toggle(f.title, isOn: Binding(get: { values[f.key]?.boolValue ?? false }, set: { values[f.key] = .bool($0) }))
                    .labelsHidden()
            case .choice(let opts):
                Picker("", selection: Binding(get: { values[f.key]?.stringValue ?? "" }, set: { values[f.key] = $0.isEmpty ? nil : .string($0) })) {
                    Text("—").tag("")
                    ForEach(opts) { Text($0.label).tag($0.label) }
                }
                .labelsHidden().frame(maxWidth: 280)
            case .multiChoice(let opts):
                ForEach(opts) { o in
                    let cur = values[f.key]?.arrayValue?.compactMap(\.stringValue) ?? []
                    Toggle(o.label, isOn: Binding(get: { cur.contains(o.label) }, set: { on in
                        var n = cur.filter { $0 != o.label }
                        if on { n.append(o.label) }
                        values[f.key] = .array(n.map { .string($0) })
                    }))
                }
            }
        }
    }
}

struct URLCard: View {
    let agent: AgentSession
    let request: PendingRequest
    let message: String
    let url: String
    var compact = false

    var body: some View {
        Group {
            if compact {
                // The Overview card is narrow: buttons go under the text.
                VStack(alignment: .leading, spacing: 6) {
                    text
                    HStack(spacing: 8) { buttons }.controlSize(.small)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    StateDot(state: .needsYou).padding(.top, 4)
                    text
                    Spacer(minLength: 8)
                    buttons
                }
            }
        }
        .padding(compact ? 9 : 13)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: compact ? 8 : 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(compact ? .clear : Palette.need, lineWidth: 1.5))
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(message.isEmpty ? "Open a link to continue" : message)
                .font(Typo.ui(size: compact ? 12 : 13, weight: .semibold))
            // The link is shown, so you know where Open goes before clicking it.
            Text(url)
                .font(Typo.ui(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(compact ? 1 : 2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(url)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Open") { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
            .help(URL(string: url)?.host.map { "Open \($0) in the browser" } ?? url)
        Button("Done") { agent.answerForm(request.id, content: [:]) }.buttonStyle(.dashyProminent)
        Button("Cancel") { agent.cancelElicitation(request.id) }
    }
}
