import AppKit
import SwiftUI

/// What the transcript table should scroll to. A new `token` is a new request.
struct TranscriptScroll: Equatable {
    enum Target: Equatable {
        case bottom(animated: Bool)
        case row(String, animated: Bool)
    }
    var token: Int
    var target: Target
}

/// The transcript's rows in an `NSTableView`, each row a SwiftUI view in a hosting view.
///
/// Why not a SwiftUI `ScrollView`: rows load images, files and diagrams after they are laid out and earlier
/// entries are added above the viewport, and SwiftUI offers no way to keep the content you are reading in
/// place while that happens. Here every height change goes through `Coordinator.heightChanged`, which moves the
/// scroll offset by the same amount whenever the row starts above the top edge, so nothing jumps. The table also
/// only builds the rows on screen, so the whole history is available without a window of "hidden entries".
struct TranscriptTable: NSViewRepresentable {
    /// Row ids in order.
    var ids: [String]
    /// The SwiftUI view for row `i`, without its width (the table gives every row the width of the pane).
    var rowView: (Int) -> AnyView
    var scroll: TranscriptScroll?
    /// The view is at the bottom (within 40 points) or not.
    var onAtBottom: (Bool) -> Void
    /// The user began or ended a scroll gesture.
    var onUserScroll: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.installWheelRouting()
        return context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let c = context.coordinator
        c.onAtBottom = onAtBottom
        c.onUserScroll = onUserScroll
        c.update(ids: ids, rowView: rowView)
        if let scroll { c.perform(scroll) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let scrollView = NSScrollView()
        let table = TranscriptNSTable()
        var onAtBottom: (Bool) -> Void = { _ in }
        var onUserScroll: (Bool) -> Void = { _ in }
        private var ids: [String] = []
        private var rowView: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
        /// Follow the end of the chat: true until the user scrolls away from the bottom.
        private var stick = true
        private var handledToken: Int?
        private var reportedBottom: Bool?
        private var width: CGFloat = 0
        /// Set while the code moves the scroll offset, so the move isn't taken for the user's.
        private var programmatic = false
        private var dirty = Set<String>()
        private var flushing = false
        /// Measured row heights by entry id. A row not measured yet counts as `estimate` until it comes into view.
        private var heights: [String: CGFloat] = [:]
        private var measuredTotal: CGFloat = 0
        private var measuredCount = 0
        private var measuring = false
        private let measurer = TranscriptCell()
        private var firstLayoutDone = false
        nonisolated(unsafe) private var wheelMonitor: Any?

        override init() {
            super.init()
            let column = NSTableColumn(identifier: .init("row"))
            column.resizingMask = .autoresizingMask
            column.minWidth = 10
            table.addTableColumn(column)
            table.headerView = nil
            table.intercellSpacing = NSSize(width: 0, height: 0)
            table.backgroundColor = .clear
            table.style = .plain
            table.selectionHighlightStyle = .none
            table.allowsEmptySelection = true
            table.usesAutomaticRowHeights = false
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self
            table.delegate = self
            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets()
            let clip = scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
            nc.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: clip)
            nc.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            nc.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        }

        // MARK: Nested scroll views

        /// Code blocks and tables are scroll views of their own (sideways). The one under the pointer takes every
        /// wheel event and, being SwiftUI's, keeps a vertical swipe instead of passing it on, so the chat stopped
        /// scrolling while the pointer sat over one. A vertical gesture over scroll views that can't scroll
        /// vertically goes to the chat.
        func installWheelRouting() {
            guard wheelMonitor == nil else { return }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, let win = self.scrollView.window, e.window === win else { return e }
                return self.route(e, at: e.locationInWindow) ? nil : e
            }
        }

        /// True when the event was handed to the chat's own scroll view.
        @discardableResult
        func route(_ event: NSEvent, at windowPoint: NSPoint) -> Bool {
            guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX), event.scrollingDeltaY != 0 || event.phase != [],
                  let parent = scrollView.superview else { return false }
            let local = scrollView.convert(windowPoint, from: nil)
            guard scrollView.bounds.contains(local), var view = scrollView.hitTest(parent.convert(windowPoint, from: nil)) else { return false }
            var inner = false
            while view !== scrollView {
                if let nested = view as? NSScrollView {
                    inner = true
                    // One that scrolls vertically keeps the gesture.
                    if (nested.documentView?.frame.height ?? 0) > nested.contentView.bounds.height + 1 { return false }
                }
                guard let up = view.superview else { return false }
                view = up
            }
            guard inner else { return false }
            scrollView.scrollWheel(with: event)
            return true
        }

        // MARK: Data

        func update(ids new: [String], rowView: @escaping (Int) -> AnyView) {
            self.rowView = rowView
            if new != ids {
                let anchor = stick ? nil : captureAnchor()
                let appended = new.count > ids.count && Array(new.prefix(ids.count)) == ids
                ids = new
                if appended, anchor != nil || stick {
                    // The usual case: entries added at the end. Keep the rows on screen as they are.
                    table.noteNumberOfRowsChanged()
                    refreshVisible()
                } else {
                    table.reloadData()
                }
                if let anchor { restore(anchor) } else if stick { scrollToEnd() }
            } else {
                refreshVisible()
            }
            if !firstLayoutDone, !ids.isEmpty {
                firstLayoutDone = true
                scrollToEnd()
            }
            ensureMeasured()
        }

        /// Hand the visible rows their new SwiftUI content (a streamed message, a tool call finishing). Rows that
        /// compare equal cost nothing.
        private func refreshVisible() {
            let visible = table.rows(in: table.visibleRect)
            for row in visible.location..<(visible.location + visible.length) where row < ids.count {
                (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptCell)?.set(content(row), width: currentWidth)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { ids.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = (tableView.makeView(withIdentifier: TranscriptCell.identifier, owner: nil) as? TranscriptCell) ?? TranscriptCell()
            cell.identifier = TranscriptCell.identifier
            let id = ids[row]
            cell.onResize = { [weak self] in self?.markDirty(id) }
            cell.set(content(row), width: currentWidth)
            return cell
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            row < ids.count ? (heights[ids[row]] ?? estimate) : estimate
        }

        private var estimate: CGFloat { measuredCount > 0 ? measuredTotal / CGFloat(measuredCount) : 90 }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { TranscriptRowView() }

        /// The row's view with an identity of its own: a recycled or reused hosting view would otherwise keep the state of
        /// the row it showed before (an image already loaded, a card opened), and the row would measure and draw wrongly.
        private func content(_ row: Int) -> AnyView { AnyView(rowView(row).id(ids[row])) }

        private var currentWidth: CGFloat {
            let w = scrollView.contentView.bounds.width
            return w > 0 ? w : 600
        }

        // MARK: Heights

        /// A hosted row changed size (an image arrived, a card opened, a message grew). Re-measure on the next
        /// turn of the run loop, all the rows that changed at once, and keep the view where it was.
        ///
        /// Also while a measuring pass runs: it ends by changing row heights, which lays out the other rows, and one that
        /// grows then (a streamed reply) reports it right there. Dropping that left the row at its old, too small height,
        /// its content squeezed to one line per paragraph with "…". Re-measuring a row whose height is already right is cheap.
        private func markDirty(_ id: String) {
            dirty.insert(id)
            guard !flushing else { return }
            flushing = true
            DispatchQueue.main.async { [weak self] in self?.flushDirty() }
        }

        private func flushDirty() {
            flushing = false
            let rows = dirty.compactMap { ids.firstIndex(of: $0) }
            dirty = []
            guard !rows.isEmpty else { return }
            // A row with a view is measured in it; one without (scrolled away since) in the detached cell.
            measure(rows, detached: true)
        }

        /// Measure the rows on screen that have no height yet, before they are drawn. A row measured at the top
        /// edge changes everything below it, so the check repeats until the visible rows are all known.
        private func ensureMeasured() {
            guard !measuring, !ids.isEmpty else { return }
            for _ in 0..<6 {
                let visible = table.rows(in: table.visibleRect)
                let missing = (visible.location..<min(ids.count, visible.location + visible.length)).filter { heights[ids[$0]] == nil }
                if missing.isEmpty { break }
                // Following the bottom (opening a chat, new messages): measure in a detached cell, which avoids building
                // a table row view per row (the main cost of switching agents). Scrolling up measures in the row's real
                // view, whose height is the one the user will see.
                measure(missing, detached: stick)
            }
        }

        /// Measure `rows` with their real views, then apply the new heights.
        private func measure(_ rows: [Int], detached: Bool = false) {
            guard !measuring else { return }
            measuring = true
            defer { measuring = false }
            // Rows are measured at the pane's real width: record it, or the frame notification that follows reads as a
            // resize (0 to that width) and throws every height away to measure it all again.
            if width == 0 { width = scrollView.contentView.bounds.width }
            var changed: [Int: CGFloat] = [:]
            for row in rows where row < ids.count {
                // Measured in the row's real view: a detached cell gave heights that later changed by a few dozen
                // points once the row was drawn, which moved the content.
                let cell: TranscriptCell
                if detached {
                    cell = (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptCell) ?? {
                        measurer.set(content(row), width: currentWidth)
                        return measurer
                    }()
                } else {
                    guard let c = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TranscriptCell else { continue }
                    cell = c
                }
                let h = max(1, ceil(cell.fittingHeight()))
                let old = heights[ids[row]]
                if old == nil { measuredTotal += h; measuredCount += 1 }
                if old == nil || abs(old! - h) > 0.5 { changed[row] = h }
            }
            applyHeights(changed)
        }

        /// Set the heights and compensate: a row that starts above the top edge grows or shrinks at its bottom, so
        /// everything on screen would move by the difference unless the offset moves with it.
        private func applyHeights(_ new: [Int: CGFloat]) {
            guard !new.isEmpty else { return }
            let clip = scrollView.contentView
            let top = clip.bounds.minY
            var shift: CGFloat = 0
            for (row, h) in new {
                let rect = table.rect(ofRow: row)
                if rect.minY < top { shift += h - rect.height }
                heights[ids[row]] = h
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                ctx.allowsImplicitAnimation = false
                table.noteHeightOfRows(withIndexesChanged: IndexSet(new.keys))
            }
            if stick {
                setOffset(.greatestFiniteMagnitude)
            } else if abs(shift) > 0.5 {
                setOffset(top + shift)
            }
        }

        // MARK: Anchors

        private struct Anchor { var id: String; var inset: CGFloat }

        /// The row at the top edge and how far into it the top edge is.
        private func captureAnchor() -> Anchor? {
            let clip = scrollView.contentView
            let row = table.row(at: NSPoint(x: 0, y: clip.bounds.minY + 1))
            guard row >= 0, row < ids.count else { return nil }
            return Anchor(id: ids[row], inset: clip.bounds.minY - table.rect(ofRow: row).minY)
        }

        private func restore(_ a: Anchor) {
            guard let row = ids.firstIndex(of: a.id) else { return }
            table.layoutSubtreeIfNeeded()
            setOffset(table.rect(ofRow: row).minY + a.inset)
        }

        private func setOffset(_ y: CGFloat) {
            let clip = scrollView.contentView
            let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
            programmatic = true
            clip.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
            scrollView.reflectScrolledClipView(clip)
            programmatic = false
            report()
        }

        func scrollToEnd() {
            guard !ids.isEmpty else { return }
            stick = true
            table.layoutSubtreeIfNeeded()
            setOffset(.greatestFiniteMagnitude)
            // The rows at the end are measured as they come into view, which moves the end; settle it.
            ensureMeasured()
            setOffset(.greatestFiniteMagnitude)
        }

        func perform(_ request: TranscriptScroll) {
            guard handledToken != request.token else { return }
            handledToken = request.token
            switch request.target {
            case .bottom:
                scrollToEnd()
            case .row(let id, _):
                guard let row = ids.firstIndex(of: id) else { return }
                stick = false
                table.layoutSubtreeIfNeeded()
                let rect = table.rect(ofRow: row)
                setOffset(rect.midY - scrollView.contentView.bounds.height / 2)
                // Rows around it get measured now; they sit above or below the target and compensate on their own.
            }
        }

        // MARK: Notifications

        @objc private func boundsChanged() {
            // The code that moves the offset measures what it reveals itself.
            guard !programmatic else { return }
            stick = isAtBottom
            ensureMeasured()
            report()
        }

        @objc private func clipResized() {
            let w = currentWidth
            guard abs(w - width) > 0.5 else { return }
            let anchor = stick ? nil : captureAnchor()
            width = w
            // Every row's content depends on the width: forget the heights, hand the visible rows the new width and
            // measure again.
            heights = [:]
            measuredTotal = 0
            measuredCount = 0
            table.reloadData()
            if let anchor { restore(anchor) } else if stick { scrollToEnd() }
            ensureMeasured()
        }

        @objc private func liveScrollStarted() { onUserScroll(true) }
        @objc private func liveScrollEnded() {
            onUserScroll(false)
            // Whatever drew at a stale height while scrolling gets measured once the rows are at rest.
            let v = table.rows(in: table.visibleRect)
            measure(Array(v.location..<min(ids.count, v.location + v.length)), detached: true)
        }

        private var isAtBottom: Bool {
            let clip = scrollView.contentView
            return (scrollView.documentView?.frame.height ?? 0) - clip.bounds.maxY < 40
        }

        private func report() {
            let now = isAtBottom
            guard reportedBottom != now else { return }
            reportedBottom = now
            DispatchQueue.main.async { [onAtBottom] in onAtBottom(now) }
        }
    }
}

/// An `NSTableView` that never takes keyboard focus, so a click on the chat doesn't steal it from the composer.
final class TranscriptNSTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }
}

/// No selection highlight, no separators, no background.
private final class TranscriptRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
}

/// A SwiftUI view whose size changes are reported, so the table can re-measure its row.
private final class ReportingHost: NSHostingView<AnyView> {
    var onResize: (() -> Void)?
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
    override var acceptsFirstResponder: Bool { false }
}

/// One row: a hosting view at the pane's width. The width is fixed in the SwiftUI content, so the row's ideal height
/// is its real height for that width.
final class TranscriptCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("transcript-cell")
    private let host = ReportingHost(rootView: AnyView(EmptyView()))
    var onResize: (() -> Void)? { didSet { host.onResize = onResize } }

    init() {
        super.init(frame: .zero)
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
        ])
        // The host keeps its ideal height instead of being squeezed to the row's: a row still at a stale height
        // then overflows (clipped below) rather than truncating its text to one line with "…".
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The height the content wants at the width it was given.
    func fittingHeight() -> CGFloat { host.fittingSize.height }

    func set(_ view: AnyView, width: CGFloat) {
        host.rootView = AnyView(view.frame(width: width > 0 ? width : nil, alignment: .leading))
    }
}
