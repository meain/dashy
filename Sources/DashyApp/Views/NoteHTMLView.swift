import AppKit
import SwiftUI
import WebKit

/// An HTML note rendered in a web view for the preview mode. Scripts are off (a note may come from an agent),
/// links open in the browser, and anchors within the page still scroll.
struct NoteHTMLView: NSViewRepresentable {
    let text: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let url = action.request.url else {
                decisionHandler(.allow)
                return
            }
            // `#section` links stay in the page; everything else goes to the default browser.
            if url.fragment != nil, url.absoluteString.hasPrefix("about:blank#") {
                decisionHandler(.allow)
            } else {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences = prefs
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.loaded != text else { return }
        context.coordinator.loaded = text
        view.loadHTMLString(text, baseURL: nil)
    }
}
