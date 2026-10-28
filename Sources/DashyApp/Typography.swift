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
    /// Code and terminals use the interface font instead of their own.
    var monoFollowsUI = false
    var effectiveMonoFamily: String? { monoFollowsUI ? uiFamily : monoFamily }
    var scale: Double = 1

    static let scaleRange: ClosedRange<Double> = 0.8...1.5

    func load(_ s: AppSettings) {
        uiFamily = s.uiFontFamily
        monoFamily = s.monoFontFamily
        monoFollowsUI = s.monoFollowsUIFont ?? false
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, s.fontScale ?? 1))
    }

    func bump(_ delta: Double) {
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, (scale + delta * 10).rounded() / 10))
    }

    /// Installed families for the Appearance pickers. Listing them takes the better part of a second with many
    /// fonts installed, so it's done once, off the main thread, at launch (`loadFamilies`).
    private(set) var uiFamilies: [String] = []
    /// Families with a fixed-pitch member.
    private(set) var monoFamilies: [String] = []
    @ObservationIgnored private var familiesTask: Task<Void, Never>?

    func loadFamilies() {
        guard familiesTask == nil else { return }
        familiesTask = Task {
            let (ui, mono) = await Task.detached(priority: .utility) { FontSettings.scanFamilies() }.value
            uiFamilies = ui
            monoFamilies = mono
        }
    }

    /// CoreText rather than NSFontManager: it's safe off the main thread and reads the monospace trait from
    /// the descriptors without instantiating every face.
    nonisolated static func scanFamilies() -> (ui: [String], mono: [String]) {
        let ui = (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).filter { !$0.hasPrefix(".") }
        let descriptors = CTFontCollectionCreateMatchingFontDescriptors(CTFontCollectionCreateFromAvailableFonts(nil))
            as? [CTFontDescriptor] ?? []
        var mono = Set<String>()
        for d in descriptors {
            guard let traits = CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any],
                  let sym = traits[kCTFontSymbolicTrait] as? UInt32,
                  sym & CTFontSymbolicTraits.traitMonoSpace.rawValue != 0,
                  let family = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String,
                  !family.hasPrefix(".")
            else { continue }
            mono.insert(family)
        }
        return (ui.sorted(), mono.sorted())
    }

    func nsMono(size: CGFloat) -> NSFont {
        let s = size * scale
        if let f = effectiveMonoFamily, let font = NSFontManager.shared.font(withFamily: f, traits: [], weight: 5, size: s) { return font }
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
            if let m = fs.effectiveMonoFamily { font = .custom(m, fixedSize: s) } else { font = .system(size: s, design: .monospaced) }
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
