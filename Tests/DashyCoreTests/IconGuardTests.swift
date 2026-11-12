import Foundation
import Testing

/// Icon buttons go through `IconButton` / `Icon` (Icon.swift) so sizes and greys stay the same everywhere.
/// This reads the app sources and fails on a bare `Image(systemName:)` used as a Button label.
/// A deliberate exception gets `// icon-ok: <reason>` on the same line.
@Test func noBareSymbolInButtonLabels() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/DashyApp")
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Icon.swift" } ?? []
    #expect(!files.isEmpty, "found no sources under \(root.path)")

    var offenders: [String] = []
    for file in files {
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where line.contains("Image(systemName:") {
            if line.contains("icon-ok") { continue }
            let prev = i > 0 ? lines[i - 1].trimmingCharacters(in: .whitespaces) : ""
            let inLabel = line.contains("label:") || line.contains("Button")
                || ((prev.hasSuffix("label: {") || prev.hasSuffix("Button {")) && (prev.contains("Button") || prev.hasSuffix("label: {")))
            guard inLabel else { continue }
            // A label that also has text (or a key hint) is a text button with a glyph, not an icon button.
            let around = lines[i...min(i + 2, lines.count - 1)].joined(separator: " ")
            if around.contains("Text(") || around.contains("Kbd(") { continue }
            offenders.append("\(file.path.replacingOccurrences(of: root.path + "/", with: "")):\(i + 1)")
        }
    }
    #expect(offenders.isEmpty, "Bare Image(systemName:) in a Button label. Use IconButton(symbol, help:) or Icon(symbol), or add // icon-ok: <reason>:\n\(offenders.joined(separator: "\n"))")
}
