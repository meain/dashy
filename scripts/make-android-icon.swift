// Renders the Mac icon's symbol onto a transparent 432px layer for the Android adaptive icon foreground.
// Usage: swift scripts/make-android-icon.swift <out.png>
import AppKit

let px = 432
let s = CGFloat(px)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
// The visible circle is the middle 66/108 of the layer; keep the symbol inside it.
let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.36, weight: .regular).applying(.init(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    sym.draw(in: NSRect(x: (s - sym.size.width) / 2, y: (s - sym.size.height) / 2, width: sym.size.width, height: sym.size.height))
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
