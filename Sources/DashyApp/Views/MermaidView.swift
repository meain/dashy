import AppKit
import DashyCore
import SwiftUI
import WebKit

/// Renders ```mermaid blocks to a picture with the mermaid.js that `make mermaid` installs (`scripts/install-mermaid.sh`).
/// One hidden web view does all the work, one diagram at a time, and the result is cached by source.
@MainActor
final class MermaidRenderer: NSObject, WKNavigationDelegate {
    static let shared = MermaidRenderer()

    static var dir: URL { DashyPaths.primaryAppSupport.appendingPathComponent("mermaid", isDirectory: true) }
    /// Checked once per launch: installing mermaid takes a restart, and blocks must not hit the disk on every redraw.
    static let isInstalled = FileManager.default.fileExists(atPath: dir.appendingPathComponent("mermaid.min.js").path)

    private static let width: CGFloat = 1200

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private var web: WKWebView?
    private var loading: CheckedContinuation<Void, Error>?
    private var cache: [String: NSImage] = [:]
    private var tail: Task<Void, Never>?

    func image(for code: String) async throws -> NSImage {
        if let hit = cache[code] { return hit }
        let previous = tail
        let job = Task { () -> Result<NSImage, Error> in
            await previous?.value
            if let hit = self.cache[code] { return .success(hit) }
            do {
                let img = try await self.render(code)
                if self.cache.count > 40 { self.cache.removeAll() }
                self.cache[code] = img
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
        let config = WKWebViewConfiguration()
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
            view.loadFileURL(Self.dir.appendingPathComponent("page.html"), allowingReadAccessTo: Self.dir)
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

    private func render(_ code: String) async throws -> NSImage {
        let view = try await page()
        view.setFrameSize(CGSize(width: Self.width, height: 800))
        let size: Any?
        do {
            size = try await view.callAsyncJavaScript("""
                const r = await mermaid.render('d' + Date.now(), code);
                document.body.innerHTML = r.svg;
                await new Promise(go => requestAnimationFrame(() => requestAnimationFrame(go)));
                const b = document.body.getBoundingClientRect();
                return [Math.ceil(b.width), Math.ceil(b.height)];
                """, arguments: ["code": code], contentWorld: .page)
        } catch {
            // Mermaid leaves its error bubble in the page; the message is what the author needs.
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            throw Failure(errorDescription: message)
        }
        guard let dims = size as? [Double], dims.count == 2, dims[0] > 0, dims[1] > 0 else {
            throw Failure(errorDescription: "Mermaid produced an empty diagram")
        }
        let rect = CGRect(x: 0, y: 0, width: dims[0], height: dims[1])
        view.setFrameSize(CGSize(width: Self.width, height: max(800, rect.height)))
        try? await Task.sleep(for: .milliseconds(80))
        let snap = WKSnapshotConfiguration()
        snap.rect = rect
        snap.snapshotWidth = NSNumber(value: rect.width * 2)
        let img = try await view.takeSnapshot(configuration: snap)
        img.size = rect.size
        return img
    }
}

/// A diagram, or the source with the reason when mermaid rejects it.
struct MermaidBlock: View {
    let code: String
    @ViewState private var image: NSImage?
    @ViewState private var error: String?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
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
