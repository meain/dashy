import DashyCore
import SwiftUI

/// The third section of the review rail, under the commits and files: every comment on the commits in scope
/// (resolved ones too), in file order and then by line. Click one to scroll the diff to its thread.
struct RailCommentList: View {
    @Bindable var state: ReviewState

    var body: some View {
        let all = state.scopeComments
        let open = all.filter(\.isOpen).count
        let shown = state.commentsOpenOnly ? all.filter(\.isOpen) : all
        VStack(alignment: .leading, spacing: 0) {
            if !state.commentsCollapsed { RowResizeHandle(height: $state.commentsHeight, range: 80...520) } else { Divider() }
            HStack(spacing: 6) {
                Button { state.commentsCollapsed.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .bold))
                            .rotationEffect(.degrees(state.commentsCollapsed ? -90 : 0)).frame(width: 10)
                        Text("Comments").font(Typo.ui(size: 10, weight: .semibold)).textCase(.uppercase)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                if !all.isEmpty {
                    filterPill("All \(all.count)", on: !state.commentsOpenOnly) { state.commentsOpenOnly = false }
                    filterPill("Open \(open)", on: state.commentsOpenOnly) { state.commentsOpenOnly = true }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            if !state.commentsCollapsed {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { c in RailCommentRow(state: state, comment: c) }
                        if shown.isEmpty {
                            Text(all.isEmpty ? "No comments on these commits" : "Nothing open")
                                .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
                .frame(height: state.commentsHeight)
            }
        }
    }

    private func filterPill(_ text: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Pill(text: text, style: on ? .accent : .plain).fixedSize().contentShape(Rectangle()).onTapGesture(perform: action)
    }
}

private struct RailCommentRow: View {
    @Bindable var state: ReviewState
    let comment: ReviewComment

    var body: some View {
        let c = comment
        let selected = state.focusedComment == c.id
        let agent = c.author != nil
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                statusMark
                // Your own comments are the common case, so only the agent's carry a name.
                if agent { Text("Claude").font(Typo.ui(size: 10.5, weight: .medium)).foregroundStyle(Palette.done).fixedSize() }
                Text("\((c.anchor.path as NSString).lastPathComponent):\(c.anchor.startLine)")
                    .font(Typo.ui(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if c.state == .draft { Pill(text: "draft").fixedSize() }
                else if c.hint == .outdated && c.isOpen { Pill(text: "outdated", style: .need).fixedSize() }
                if !c.replies.isEmpty {
                    Label("\(c.replies.count)", systemImage: "arrowshape.turn.up.left").labelStyle(.titleAndIcon)
                        .font(Typo.ui(size: 10)).foregroundStyle(.tertiary).fixedSize()
                }
                Text(Format.ago(c.createdAt)).font(Typo.ui(size: 10)).foregroundStyle(.tertiary).fixedSize()
            }
            Text(c.body).font(Typo.ui(size: 11.5)).lineLimit(2)
                .foregroundStyle(c.state == .resolved ? .tertiary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { state.revealComment(c) }
        .help("\(c.anchor.path):\(c.anchor.lineLabel)")
    }

    @ViewBuilder private var statusMark: some View {
        switch comment.state {
        case .resolved: Image(systemName: "checkmark.circle.fill").font(Typo.ui(size: 10)).foregroundStyle(Palette.work.opacity(0.75))
        case .draft: Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(.horizontal, 1.5)
        case .sent: Circle().fill(Palette.need).frame(width: 7, height: 7).padding(.horizontal, 1.5)
        }
    }
}
