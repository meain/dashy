import CryptoKit
import DashyCore
import SwiftUI

/// A tag's colour: the hue comes from the leading hex digits of the text's SHA-256, so the same tag
/// is the same colour everywhere. Saturation and brightness are fixed to keep every tag readable.
enum TagColor {
    static func hex(_ tag: String) -> String {
        SHA256.hash(data: Data(tag.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func color(_ tag: String) -> Color {
        let hue = Double(UInt32(hex(tag).prefix(6), radix: 16) ?? 0) / Double(0xFFFFFF)
        return Color(hue: hue, saturation: 0.62, brightness: 0.72)
    }
}

struct TagChip: View {
    let tag: String

    var body: some View {
        let c = TagColor.color(tag)
        Text(tag)
            .font(Typo.ui(size: 11, weight: .medium))
            .foregroundStyle(c)
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(c.opacity(0.14), in: Capsule())
    }
}

/// Sets or clears the tag of one agent.
struct TagSheet: View {
    let agentId: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tag").font(Typo.ui(size: 14, weight: .semibold))
            FieldBox(prompt: "e.g. review, billing, spike", text: $text)
                .onSubmit(save)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { TagChip(tag: text.trimmingCharacters(in: .whitespaces)) }
            HStack {
                Button("Remove") { text = ""; save() }.buttonStyle(.dashy)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashy).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.dashyProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { text = model.store.agent(agentId)?.record.tag ?? "" }
    }

    private func save() {
        model.store.setTag(agentId, text)
        dismiss()
    }
}
