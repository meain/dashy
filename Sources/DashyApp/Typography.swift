import AppKit
import DashyCore
import Observation
import SwiftUI

/// App-wide font choices. Views read these through `Typo`, so changing a setting re-renders live.
@MainActor
@Observable
final class FontSettings {
    static let shared = FontSettings()

    var uiFamily: String?
    var monoFamily: String?
    var scale: Double = 1

    static let scaleRange: ClosedRange<Double> = 0.8...1.5

    func load(_ s: AppSettings) {
        uiFamily = s.uiFontFamily
        monoFamily = s.monoFontFamily
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, s.fontScale ?? 1))
    }

    func bump(_ delta: Double) {
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, (scale + delta * 10).rounded() / 10))
    }

    static var uiFamilies: [String] { NSFontManager.shared.availableFontFamilies }

    /// Families with a fixed-pitch member.
    static var monoFamilies: [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
        return families.sorted()
    }

    func nsMono(size: CGFloat) -> NSFont {
        let s = size * scale
        if let f = monoFamily, let font = NSFontManager.shared.font(withFamily: f, traits: [], weight: 5, size: s) { return font }
        return .monospacedSystemFont(ofSize: s, weight: .regular)
    }

    func nsUI(size: CGFloat) -> NSFont {
        let s = size * scale
        if let f = uiFamily, let font = NSFontManager.shared.font(withFamily: f, traits: [], weight: 5, size: s) { return font }
        return .systemFont(ofSize: s)
    }
}

/// Drop-in for `Font.system(size:weight:design:)` that honours the user's font settings.
@MainActor
enum Typo {
    static func ui(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        let fs = FontSettings.shared
        let s = size * fs.scale
        var font: Font
        if design == .monospaced {
            if let m = fs.monoFamily { font = .custom(m, fixedSize: s) } else { font = .system(size: s, design: .monospaced) }
        } else if let u = fs.uiFamily {
            font = .custom(u, fixedSize: s)
        } else {
            font = .system(size: s, design: design ?? .default)
        }
        if let weight { font = font.weight(weight) }
        return font
    }

    static func mono(size: CGFloat, weight: Font.Weight? = nil) -> Font { ui(size: size, weight: weight, design: .monospaced) }
}
