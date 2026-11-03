import DashyCore
import SwiftUI

/// ⌘⇧N: type a task, a helper picks the folder and settings, an agent starts. See `AppModel.commitQuickStart`.
struct QuickStartView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .contentShape(Rectangle())
                .onTapGesture { model.closeQuickStart(restoreFocus: true) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(.tertiary)
                    TextField("What should an agent do? e.g. review https://github.com/…/pull/42", text: Bindable(model).quickStartText)
                        .textFieldStyle(.plain).font(Typo.ui(size: 14))
                        .focused($focused)
                        .disabled(model.quickStartPhase == .picking)
                        .onKeyPress(.escape) { model.quickStartBack(); return .handled }
                        .onKeyPress(.return, phases: .down) { _ in model.commitQuickStart(); return .handled }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                status
            }
            .padding(8)
            .frame(width: 560)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
            .padding(.top, 84)
        }
        .task(id: model.quickStartFocusToken) { focused = true }
    }

    @ViewBuilder private var status: some View {
        switch model.quickStartPhase {
        case .idle:
            line("↩ pick a project and start · esc close", color: .secondary)
        case .picking:
            line("Picking a project and settings… · esc cancel", color: .secondary)
        case .started(let summary):
            line("Started in \(summary)", color: Palette.work)
        case .failed(let message):
            line(message, color: Palette.need)
        }
    }

    private func line(_ text: String, color: Color) -> some View {
        Text(text).font(Typo.ui(size: 11.5)).foregroundStyle(color).lineLimit(2)
            .padding(.horizontal, 10).padding(.bottom, 2)
    }
}
