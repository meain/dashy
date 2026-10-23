import AppKit
import DashyCore
import SwiftUI

/// Something attached to a message: an image goes to the agent inline, any other file as a path it can read.
struct Attachment: Identifiable {
    enum Payload {
        case image(base64: String, mimeType: String)
        case file(path: String)
    }

    let id = UUID()
    let name: String
    let payload: Payload
    var thumbnail: NSImage?

    /// Anthropic rejects images over 5 MB (base64), and anything past ~2000px is downscaled anyway.
    private static let maxPixels: CGFloat = 2000
    private static let maxBytes = 3_500_000

    static func from(url: URL) -> Attachment? {
        if let img = NSImage(contentsOf: url), url.isImage, let a = from(image: img, name: url.lastPathComponent) { return a }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Attachment(name: url.lastPathComponent, payload: .file(path: url.path), thumbnail: nil)
    }

    static func from(image: NSImage, name: String = "Pasted image") -> Attachment? {
        guard let rep = bitmap(image, maxPixels: maxPixels) else { return nil }
        var data = rep.representation(using: .png, properties: [:])
        var mime = "image/png"
        if let d = data, d.count > maxBytes {
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            mime = "image/jpeg"
        }
        guard let data else { return nil }
        return Attachment(name: name, payload: .image(base64: data.base64EncodedString(), mimeType: mime), thumbnail: image)
    }

    private static func bitmap(_ image: NSImage, maxPixels: CGFloat) -> NSBitmapImageRep? {
        guard let src = image.representations.first else { return nil }
        let w = CGFloat(src.pixelsWide > 0 ? src.pixelsWide : Int(image.size.width))
        let h = CGFloat(src.pixelsHigh > 0 ? src.pixelsHigh : Int(image.size.height))
        guard w > 0, h > 0 else { return nil }
        let scale = min(1, maxPixels / max(w, h))
        let size = NSSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The message to send: typed text plus one block per attachment, and the shorter text the transcript shows.
    static func compose(_ text: String, _ attachments: [Attachment]) -> (blocks: [ContentBlock], display: String) {
        var body = text
        var images: [ContentBlock] = []
        var notes: [String] = []
        for a in attachments {
            switch a.payload {
            case .image(let data, let mime):
                images.append(.image(data: data, mimeType: mime))
                notes.append("📎 \(a.name)")
            case .file(let path):
                body += (body.isEmpty ? "" : "\n\n") + "Attached file: \(path)"
                notes.append("📎 \(a.name)")
            }
        }
        let display = ([text].filter { !$0.isEmpty } + notes).joined(separator: "\n")
        return ((body.isEmpty ? [] : [ContentBlock.text(body)]) + images, display)
    }
}

private extension URL {
    var isImage: Bool {
        (try? resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) ?? false
    }
}

extension NSPasteboard {
    /// Cheap check for drag hover: would `attachments()` find anything?
    var hasAttachments: Bool {
        canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// File URLs and bitmap images on the pasteboard, as attachments. Empty for plain text.
    func attachments() -> [Attachment] {
        if let urls = readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.compactMap(Attachment.from(url:))
        }
        if canReadObject(forClasses: [NSImage.self], options: nil),
           let img = readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
           let a = Attachment.from(image: img) {
            return [a]
        }
        return []
    }
}

/// Chips for the attachments on a draft, each with a remove button.
struct AttachmentStrip: View {
    let attachments: [Attachment]
    let onRemove: (Attachment) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { a in
                    HStack(spacing: 6) {
                        if let t = a.thumbnail {
                            Image(nsImage: t).resizable().scaledToFill().frame(width: 28, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        } else {
                            Image(systemName: "doc").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        }
                        Text(a.name).font(Typo.ui(size: 11.5)).lineLimit(1)
                        Button { onRemove(a) } label: { Image(systemName: "xmark").font(Typo.ui(size: 9, weight: .semibold)) }
                            .buttonStyle(.dashyBorderless)
                            .help("Remove")
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
            }
        }
    }
}
