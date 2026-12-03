import DashyCore
import SwiftUI

/// The empty Overview on a fresh install: one primary action, a guide agent that shows Dashy by using it.
/// "Not now" hides it for good; the palette's "Take the tour" starts the guide any time.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack").font(Typo.ui(size: 40)).foregroundStyle(.tertiary)
            Text("Welcome to Dashy").font(Typo.ui(size: 22, weight: .bold))
            Text("Run many Claude Code agents, and only look at the ones that need you.")
                .font(Typo.ui(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            card.padding(.top, 6)
            Button("Not now") { model.store.dismissWelcome() }.buttonStyle(.dashyBorderless).foregroundStyle(.secondary)
            Text("You can bring the tour back from the command palette (\(Shortcut.palette.label)).")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 30)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Take a 5-minute tour").font(Typo.ui(size: 14, weight: .semibold))
            Text("A guide agent shows each feature by doing it, in a scratch folder of its own. It never touches your repos, and costs a few tens of cents.")
                .font(Typo.ui(size: 12.5)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Take the tour") { model.startTour() }.buttonStyle(.dashyProminent)
                Button("New Agent… \(Shortcut.newAgent.label)") { model.showNewAgent = true }.buttonStyle(.dashy)
                Button("Quick Agent…") { model.openQuickStart() }.buttonStyle(.dashy)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
    }
}
