import AppKit
import CryptoKit
import DashyCore
import SwiftUI
import WebKit

/// Renders ```mermaid blocks to a vector picture (a PDF of the SVG, so it stays sharp at any zoom) with pele, the
/// mermaid-to-SVG library vendored in `Vendor/pele` and bundled into the app (`scripts/bundle.sh`).
/// One hidden web view does all the work, one diagram at a time, and the result is cached by source.
@MainActor
final class MermaidRenderer: NSObject, WKNavigationDelegate {
    static let shared = MermaidRenderer()

    /// Part of the disk cache key: bump it when `Vendor/pele` is upgraded so old diagrams are drawn again.
    static let engine = "pele-1.13.0"

    /// The bundled script: `Contents/Resources/pele.js` in the app, else `Vendor/pele` found above the executable
    /// (`.build/debug/dashy` for snapshots and `make dev`). Read once per launch so blocks never hit the disk on a redraw.
    nonisolated static let script: String? = {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "pele", withExtension: "js") { candidates.append(bundled) }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Vendor/pele/pele.global.js"))
            dir.deleteLastPathComponent()
        }
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        return nil
    }()
    static let isInstalled = script != nil

    private static let width: CGFloat = 1200

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private var web: WKWebView?
    private var loading: CheckedContinuation<Void, Error>?
    private var cache: [String: NSImage] = [:]
    private var tail: Task<Void, Never>?

    /// Loads the page and pele ahead of the first diagram, which is most of the wait.
    func warmUp() {
        guard Self.isInstalled else { return }
        Task { _ = try? await page() }
    }

    private static var diskDir: URL { DashyPaths.primaryAppSupport.appendingPathComponent("diagrams", isDirectory: true) }

    /// Finished diagrams are kept as PDFs named by the hash of the engine version and source, and the size in points,
    /// so a diagram that was drawn once shows at once after a restart too.
    private func diskKey(_ code: String) -> String {
        SHA256.hash(data: Data((Self.engine + "\n" + code).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func fromDisk(_ code: String) -> NSImage? {
        let key = diskKey(code)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.diskDir.path)) ?? []
        guard let name = names.first(where: { $0.hasPrefix(key + "-") && $0.hasSuffix(".pdf") }) else { return nil }
        let dims = name.dropFirst(key.count + 1).dropLast(4).split(separator: "x").compactMap { Double($0) }
        guard dims.count == 2, let img = NSImage(contentsOf: Self.diskDir.appendingPathComponent(name)) else { return nil }
        img.size = NSSize(width: dims[0], height: dims[1])
        return img
    }

    private func toDisk(_ pdf: Data, size: CGSize, _ code: String) {
        try? FileManager.default.createDirectory(at: Self.diskDir, withIntermediateDirectories: true)
        let name = "\(diskKey(code))-\(Int(size.width))x\(Int(size.height)).pdf"
        try? pdf.write(to: Self.diskDir.appendingPathComponent(name))
    }

    func image(for code: String) async throws -> NSImage {
        if let hit = cache[code] { return hit }
        if let disk = fromDisk(code) { cache[code] = disk; return disk }
        let previous = tail
        let job = Task { () -> Result<NSImage, Error> in
            await previous?.value
            if let hit = self.cache[code] { return .success(hit) }
            do {
                let (img, pdf) = try await self.render(code)
                if self.cache.count > 40 { self.cache.removeAll() }
                self.cache[code] = img
                self.toDisk(pdf, size: img.size, code)
                return .success(img)
            } catch {
                return .failure(error)
            }
        }
        tail = Task { _ = await job.value }
        return try await job.value.get()
    }

    private func page() async throws -> WKWebView {
        if let web { return web }
        guard let script = Self.script else { throw Failure(errorDescription: "The diagram renderer is missing from the app") }
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: Self.width, height: 800), configuration: config)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        // A web view only paints inside a window, so park a transparent one far off screen.
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: Self.width, height: 800),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = view
        window.orderBack(nil)
        web = view
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loading = c
            view.loadHTMLString("""
                <!doctype html><html><head><meta charset="utf-8">
                <style>html,body{margin:0;background:#fff}body{display:inline-block;padding:12px}</style>
                </head><body></body></html>
                """, baseURL: nil)
        }
        return view
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loading?.resume(); loading = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loading?.resume(throwing: error); loading = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loading?.resume(throwing: error); loading = nil }
    }

    private func render(_ code: String) async throws -> (NSImage, Data) {
        let view = try await page()
        view.setFrameSize(CGSize(width: Self.width, height: 800))
        let size: Any?
        do {
            size = try await view.callAsyncJavaScript("""
                const r = pele.render(code, {
                    fontFamily: "-apple-system, 'Helvetica Neue', Helvetica, sans-serif",
                    fontFamilyMono: "ui-monospace, Menlo, monospace",
                    links: false, images: false });
                document.body.innerHTML = r.svg;
                document.body.firstElementChild.style.maxWidth = 'none';
                const b = document.body.getBoundingClientRect();
                return [Math.ceil(b.width), Math.ceil(b.height)];
                """, arguments: ["code": code], contentWorld: .page)
        } catch {
            // Pele throws a PeleError whose message names the line and what it expected.
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            throw Failure(errorDescription: message)
        }
        guard let dims = size as? [Double], dims.count == 2, dims[0] > 0, dims[1] > 0 else {
            throw Failure(errorDescription: "The diagram came out empty")
        }
        let rect = CGRect(x: 0, y: 0, width: dims[0], height: dims[1])
        view.setFrameSize(CGSize(width: Self.width, height: max(800, rect.height)))
        let pdfConfig = WKPDFConfiguration()
        pdfConfig.rect = rect
        let pdf = try await view.pdf(configuration: pdfConfig)
        guard let img = NSImage(data: pdf) else { throw Failure(errorDescription: "Couldn't draw the diagram") }
        img.size = rect.size
        return (img, pdf)
    }
}

/// A diagram, or the source with the reason when mermaid rejects it.
struct MermaidBlock: View {
    let code: String
    @ViewState private var image: NSImage?
    @ViewState private var error: String?
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.viewerAgent) private var agent

    /// Opens the viewer among the thread's pictures when drawn in a thread, alone otherwise.
    private func open() {
        guard let model else { return }
        let id = ViewerItem.diagramId(code)
        if let agent, agent.viewerItems().contains(where: { $0.id == id }) {
            model.openImage(id, in: agent)
        } else {
            model.imageViewer = ImageViewerState(items: [.diagram(code)], index: 0)
        }
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .openableImage(copy: code, open)
            } else if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mermaid: \(error)").font(Typo.ui(size: 12)).foregroundStyle(Palette.error)
                    CodeBlockView(code: code)
                }
            } else {
                Text("Rendering diagram…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: code) {
            image = nil; error = nil
            do { image = try await MermaidRenderer.shared.image(for: code) } catch { self.error = error.localizedDescription }
        }
    }
}
