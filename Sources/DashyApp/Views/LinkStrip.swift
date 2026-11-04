import SwiftUI

/// Something about a `dashy://` link worth a second look: a short pill, with the full reason on hover.
struct LinkNote: Hashable {
    var text: String
    var detail: String
}

/// The strip across the top of the quick agent panel and the New Agent sheet when a link filled them in. Quiet by
/// itself ("nothing has run yet"); only the notes, when there are any, are orange.
struct LinkStrip: View {
    let message: String
    var notes: [LinkNote] = []

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "link").font(Typo.ui(size: 11, weight: .semibold))
            Text(message).font(Typo.ui(size: 11.5))
            Spacer(minLength: 8)
            ForEach(notes, id: \.self) { n in
                Text(n.text)
                    .font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(Palette.need)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Palette.need.opacity(0.14), in: Capsule())
                    .help(n.detail)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.5))
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}
