import DashyCore
import SwiftUI

/// Read-only diff hunks (transcript). The review screen has its own commentable renderer.
struct DiffHunksView: View {
    /// Cut to `maxLines` once here, not on every render.
    private let budget: (hunks: [DiffHunk], hidden: Int)
    /// Every hunk, kept only when `expandable`.
    private let all: [DiffHunk]
    /// A pending edit isn't applied yet, so Review can't show the cut lines: offer "Show all" here
    /// instead of pointing at Review.
    private let expandable: Bool
    /// The file's path, for its language; without one only the word marks are drawn.
    private let path: String?
    /// Keys into `DiffCardColorCache` for the cut and the full hunks, hashed once here.
    private let budgetKey: Int
    private let allKey: Int
    @ViewState private var expanded = false
    @ViewState private var colors: (key: Int, value: DiffCardColors)?
    @Environment(\.colorScheme) private var scheme

    init(hunks: [DiffHunk], path: String? = nil, maxLines: Int = .max, expandable: Bool = false) {
        budget = Self.budgeted(hunks, maxLines: maxLines)
        self.expandable = expandable
        self.path = path
        all = expandable ? hunks : []
        budgetKey = Self.key(budget.hunks, path)
        allKey = expandable ? Self.key(hunks, path) : budgetKey
    }

    private static func key(_ hunks: [DiffHunk], _ path: String?) -> Int {
        var h = Hasher()
        h.combine(hunks)
        h.combine(path.map(CodeHighlighter.language(for:)) ?? nil)
        return h.finalize()
    }

    /// The colours for the hunks on screen (also the scheme), from the view or straight from the cache.
    private func shownColors(_ key: Int) -> DiffCardColors? {
        if let colors, colors.key == key { return colors.value }
        return DiffCardColorCache.shared.cached(key)
    }

    private var shownKey: Int {
        var h = Hasher()
        h.combine(expandable && expanded ? allKey : budgetKey)
        h.combine(scheme == .dark)
        return h.finalize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expandable, expanded {
                // The whole diff scrolls in a box of its own: the card it sits in doesn't scroll.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { rows(all) }
                }
                .frame(height: Self.expandedHeight(all))
                toggle("Show less")
            } else {
                rows(budget.hunks)
                if budget.hidden > 0 {
                    if expandable {
                        toggle("Show all (\(budget.hidden) more line\(budget.hidden == 1 ? "" : "s"))")
                    } else {
                        Text("\(budget.hidden) more lines — open the review (⌘D) to see everything")
                            .font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(6)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
        // Colours and word marks come in once worked out (off the main thread, cached), so the card shows plain
        // lines first and a streaming chat never waits on them.
        .task(id: shownKey) {
            let key = shownKey
            guard shownColors(key) == nil else { return }
            let hunks = expandable && expanded ? all : budget.hunks
            let c = await DiffCardColorCache.shared.colors(key, hunks: hunks, path: path, dark: scheme == .dark)
            if !Task.isCancelled { colors = (key, c) }
        }
    }

    @ViewBuilder private func rows(_ hunks: [DiffHunk]) -> some View {
        let c = shownColors(shownKey)
        ForEach(Array(hunks.enumerated()), id: \.offset) { i, h in
            Text(h.title).font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Palette.hunkBackground)
            let spans = c.flatMap { i < $0.spans.count ? $0.spans[i] : nil }
            let marks = c.flatMap { i < $0.changes.count ? $0.changes[i] : nil }
            ForEach(Array(h.lines.enumerated()), id: \.offset) { k, l in
                DiffLineRow(line: l, spans: spans.flatMap { k < $0.count ? $0[k] : nil }, changes: marks?[k])
            }
        }
    }

    private func toggle(_ title: String) -> some View {
        Button { expanded.toggle() } label: {
            Text(title).font(Typo.ui(size: 11)).padding(6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
    }

    /// An explicit height for the expanded box (a ScrollView has no size of its own), from a per-row estimate.
    private static func expandedHeight(_ hunks: [DiffHunk]) -> CGFloat {
        let lines = hunks.reduce(0) { $0 + $1.lines.count }
        return min(480, CGFloat(lines) * 15 + CGFloat(hunks.count) * 20)
    }

    private static func budgeted(_ hunks: [DiffHunk], maxLines: Int) -> (hunks: [DiffHunk], hidden: Int) {
        var left = maxLines
        var out: [DiffHunk] = []
        var hidden = 0
        for var h in hunks {
            if left <= 0 { hidden += h.lines.count; continue }
            if h.lines.count > left {
                hidden += h.lines.count - left
                h.lines = Array(h.lines.prefix(left))
            }
            left -= h.lines.count
            out.append(h)
        }
        return (out, hidden)
    }
}

struct DiffLineRow: View {
    let line: DiffLine
    var showNumbers = true
    /// The line's syntax colours, when they have been worked out.
    var spans: [CodeSpan]?
    /// Long lines wrap; when false each stays on one line (the caller scrolls).
    var wrap = true
    /// Review's find-in-diff query: its matches get a background, orange when this is the current hit.
    var find = ""
    var findCurrent = false
    /// The word-level changes of a paired removed/added line (`IntralineDiff`), drawn with a stronger tint.
    var changes: [Range<Int>]?

    /// The code, coloured per span, or plain until the highlighter has run.
    private var code: Text {
        let changes = (changes?.isEmpty ?? true) || line.kind == .context ? nil : changes
        guard let spans, !spans.isEmpty else {
            if let changes, !line.text.isEmpty {
                // The marks' offsets are into the untabbed text, which is what the highlighter's spans hold too.
                let base = CodeSpan.marking([CodeSpan(text: IntralineDiff.untab(line.text), rgb: nil)], query: find, current: findCurrent)
                return codeText(CodeSpan.markingChanges(base, changes, added: line.kind == .added), defaultColor: .primary)
            }
            if !find.isEmpty, !line.text.isEmpty {
                return codeText(CodeSpan.marking([CodeSpan(text: line.text, rgb: nil)], query: find, current: findCurrent), defaultColor: .primary)
            }
            return Text(line.text.isEmpty ? " " : line.text).foregroundColor(.primary)
        }
        var shown = find.isEmpty ? spans : CodeSpan.marking(spans, query: find, current: findCurrent)
        if let changes { shown = CodeSpan.markingChanges(shown, changes, added: line.kind == .added) }
        return codeText(shown, defaultColor: .primary)
    }

    var body: some View {
        HStack(spacing: 0) {
            if showNumbers {
                Text(line.oldLine.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
                Text(line.newLine.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
            }
            Text(sign).frame(width: 18)
            // Selectable text is heavier to lay out; only the code needs it, not the numbers and sign.
            code
                .lineLimit(wrap ? nil : 1)
                .fixedSize(horizontal: !wrap, vertical: false)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Typo.ui(size: 11.5, design: .monospaced))
        .foregroundStyle(.tertiary)
        .padding(.vertical, 0.5)
        .background(background)
    }

    private var sign: String {
        switch line.kind {
        case .added: return "+"
        case .removed: return "−"
        case .context: return ""
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: return Palette.addedBackground
        case .removed: return Palette.removedBackground
        case .context: return .clear
        }
    }
}

// MARK: - Word-level marks and colours

extension CodeSpan {
    /// Marks for the word-level changes of a diff line: 3 on an added line, 4 on a removed one.
    static let addedChangeMark = 3, removedChangeMark = 4

    /// `spans` with the UTF-16 stretches in `ranges` split out and marked as changed words. Find hits keep their
    /// own mark, so a match inside a changed word still shows as a match.
    static func markingChanges(_ spans: [CodeSpan], _ ranges: [Range<Int>], added: Bool) -> [CodeSpan] {
        guard !ranges.isEmpty else { return spans }
        let mark = added ? addedChangeMark : removedChangeMark
        var out: [CodeSpan] = []
        var pos = 0
        for s in spans {
            let ns = s.text as NSString
            let end = pos + ns.length
            guard s.mark == 0 else { out.append(s); pos = end; continue }
            var cut = pos
            for r in ranges where r.lowerBound < end && r.upperBound > pos {
                let a = max(r.lowerBound, pos), b = min(r.upperBound, end)
                if a > cut { out.append(CodeSpan(text: ns.substring(with: NSRange(location: cut - pos, length: a - cut)), rgb: s.rgb)) }
                out.append(CodeSpan(text: ns.substring(with: NSRange(location: a - pos, length: b - a)), rgb: s.rgb, mark: mark))
                cut = b
            }
            if cut < end { out.append(CodeSpan(text: ns.substring(with: NSRange(location: cut - pos, length: end - cut)), rgb: s.rgb)) }
            pos = end
        }
        return out
    }

    /// The background `codeText` gives a marked span: find hits (1, 2 the current one) and changed words (3, 4).
    static func background(forMark mark: Int) -> Color {
        switch mark {
        case 2: return Palette.findCurrent
        case addedChangeMark: return Palette.added.opacity(0.28)
        case removedChangeMark: return Palette.removed.opacity(0.26)
        default: return Palette.findHit
        }
    }
}

/// A hunk's colours: its old side (context and removed lines) and new side (context and added lines), one entry per line.
struct DiffHunkSpans: Sendable {
    var old: [[CodeSpan]]
    var new: [[CodeSpan]]
}

enum DiffColoring {
    /// Each hunk's two sides coloured on their own, so removed code isn't read as a continuation of the added code.
    /// Nil when the path's language isn't known.
    static func hunkSpans(_ hunks: [DiffHunk], path: String, dark: Bool) async -> [DiffHunkSpans]? {
        guard CodeHighlighter.language(for: path) != nil else { return nil }
        var out: [DiffHunkSpans] = []
        for h in hunks {
            let old = h.lines.filter { $0.kind != .added }.map(\.text).joined(separator: "\n")
            let new = h.lines.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n")
            out.append(DiffHunkSpans(old: await CodeHighlighter.shared.lines(old, path: path, dark: dark),
                                     new: await CodeHighlighter.shared.lines(new, path: path, dark: dark)))
        }
        return out
    }

    /// One entry per line of `h`: removed lines take the old side's colours, the others the new side's.
    static func lineSpans(_ h: DiffHunk, _ hc: DiffHunkSpans?) -> [[CodeSpan]?] {
        guard let hc else { return Array(repeating: nil, count: h.lines.count) }
        var oldIdx = 0, newIdx = 0
        return h.lines.map { l in
            var spans: [CodeSpan]?
            switch l.kind {
            case .removed:
                if oldIdx < hc.old.count { spans = hc.old[oldIdx] }
                oldIdx += 1
            case .added:
                if newIdx < hc.new.count { spans = hc.new[newIdx] }
                newIdx += 1
            case .context:
                if newIdx < hc.new.count { spans = hc.new[newIdx] }
                oldIdx += 1; newIdx += 1
            }
            return spans
        }
    }

    /// Word-level marks for every hunk, worked out off the main thread.
    static func wordMarks(_ hunks: [DiffHunk]) async -> [IntralineDiff.Marks] {
        await Task.detached(priority: .utility) { hunks.map { IntralineDiff.marks($0.lines) } }.value
    }
}

/// What a chat diff card draws on top of the plain lines: per hunk, per line colours and word marks.
struct DiffCardColors: Sendable {
    var spans: [[[CodeSpan]?]]
    var changes: [IntralineDiff.Marks]
}

/// Colours of the diffs in chat tool cards, worked out once per diff (and scheme) and kept for the most recent
/// ones, so a card scrolled back into view (or re-rendered while the chat streams) doesn't colour again.
@MainActor
final class DiffCardColorCache {
    static let shared = DiffCardColorCache()
    private var items: [Int: DiffCardColors] = [:]
    private var order: [Int] = []
    private let limit = 300

    func cached(_ key: Int) -> DiffCardColors? { items[key] }

    func colors(_ key: Int, hunks: [DiffHunk], path: String?, dark: Bool) async -> DiffCardColors {
        if let c = items[key] { return c }
        async let marks = DiffColoring.wordMarks(hunks)
        let hs = if let path { await DiffColoring.hunkSpans(hunks, path: path, dark: dark) } else { nil as [DiffHunkSpans]? }
        let spans = hunks.enumerated().map { i, h in DiffColoring.lineSpans(h, hs.flatMap { i < $0.count ? $0[i] : nil }) }
        let c = DiffCardColors(spans: spans, changes: await marks)
        items[key] = c
        order.append(key)
        if order.count > limit { items[order.removeFirst()] = nil }
        return c
    }
}
