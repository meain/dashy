import AppKit
import WebKit

/// Keeps a couple of finished web views per kind for reuse. Freeing a `WKWebView` makes WebKit ask RunningBoard
/// over synchronous XPC, which blocked the main thread for 4 s under load; a reused view is never freed.
@MainActor
final class WebViewPool {
    struct Entry {
        let view: WKWebView
        let proxy: DocMessageProxy
    }

    static let notes = WebViewPool()
    static let docs = WebViewPool()

    private var idle: [Entry] = []
    private let limit = 2

    /// An idle view, or a new one from `make`.
    func take(make: (DocMessageProxy) -> WKWebView) -> Entry {
        if let e = idle.popLast() { return e }
        let proxy = DocMessageProxy()
        return Entry(view: make(proxy), proxy: proxy)
    }

    /// Blanks the view and keeps it for the next `take`; beyond the limit it is dropped.
    func give(_ view: WKWebView, proxy: DocMessageProxy) {
        view.stopLoading()
        view.navigationDelegate = nil
        proxy.onSelect = nil
        proxy.onComment = nil
        guard idle.count < limit else { return }
        view.loadHTMLString("", baseURL: nil)
        idle.append(Entry(view: view, proxy: proxy))
    }
}
