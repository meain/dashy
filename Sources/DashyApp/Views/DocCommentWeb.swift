import AppKit
import DashyCore
import SwiftUI
import WebKit

/// Comments on selected text in a rendered document. The page gets a small script (its own content world, so it
/// works with page scripts off): it reports the selection, draws a "Comment" popover under it and highlights the
/// text of open comments with the CSS Highlight API.
enum DocCommentScript {
    static let source = #"""
    (function(){
      if (window.__dashyDoc) return; window.__dashyDoc = 1;
      function post(n, o) { try { window.webkit.messageHandlers[n].postMessage(o); } catch (e) {} }
      var pop = null, timer = null;
      var st = document.createElement('style');
      st.textContent = '::highlight(dashy-c){background:rgba(255,214,0,.4)}#dashy-pop{position:absolute;z-index:99999;background:#1d1d1f;color:#fff;font:13px -apple-system,sans-serif;border-radius:8px;padding:5px 10px;box-shadow:0 4px 14px rgba(0,0,0,.3);cursor:pointer;user-select:none;-webkit-user-select:none}';
      document.documentElement.appendChild(st);
      function info() {
        var s = getSelection(); if (!s || s.isCollapsed || !s.rangeCount) return null;
        var t = s.toString().trim(); if (!t) return null;
        var r = s.getRangeAt(0), root = document.body;
        var a = document.createRange(); a.selectNodeContents(root); a.setEnd(r.startContainer, r.startOffset);
        var z = document.createRange(); z.selectNodeContents(root); z.setStart(r.endContainer, r.endOffset);
        var b = r.getBoundingClientRect();
        return {text: t.slice(0, 2000), before: a.toString().slice(-40), after: z.toString().slice(0, 40), x: b.left + scrollX, y: b.bottom + scrollY};
      }
      function hide() { if (pop) { pop.remove(); pop = null; } }
      document.addEventListener('selectionchange', function () {
        clearTimeout(timer); hide();
        timer = setTimeout(function () {
          var i = info(); post('sel', i); if (!i) return;
          pop = document.createElement('div'); pop.id = 'dashy-pop'; pop.textContent = 'Comment  ⌘⌥M';
          pop.style.left = Math.max(4, i.x) + 'px'; pop.style.top = (i.y + 6) + 'px';
          pop.addEventListener('mousedown', function (e) { e.preventDefault(); });
          pop.addEventListener('click', function () { var j = info() || i; post('comment', j); hide(); });
          document.documentElement.appendChild(pop);
        }, 250);
      });
      window.__dashySetHL = function (list) {
        if (!window.CSS || !CSS.highlights) return;
        CSS.highlights.delete('dashy-c');
        if (!list || !list.length) return;
        var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {acceptNode: function (n) {
          var p = n.parentNode && n.parentNode.nodeName;
          return (p === 'SCRIPT' || p === 'STYLE') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT; }});
        var full = '', map = [], n;
        while ((n = w.nextNode())) {
          var t = n.nodeValue;
          for (var k = 0; k < t.length; k++) { if (!/\s/.test(t[k])) { full += t[k]; map.push([n, k]); } }
        }
        var h = new Highlight();
        list.forEach(function (q) {
          var key = q.replace(/\s+/g, ''); if (!key) return;
          var i = full.indexOf(key); if (i < 0) return;
          var a = map[i], b = map[i + key.length - 1];
          var r = document.createRange(); r.setStart(a[0], a[1]); r.setEnd(b[0], b[1] + 1); h.add(r);
        });
        CSS.highlights.set('dashy-c', h);
      };
    })();
    """#

    /// The colours for every fenced block of `markdown` the highlighter knows, keyed like `page(colored:)` expects.
    static func colorize(_ markdown: String) async -> [String: String] {
        var out: [String: String] = [:]
        for b in MarkdownHTML.codeBlocks(markdown) where b.code.utf8.count <= CodeHighlighter.sizeLimit {
            let key = b.info + "\u{0}" + b.code
            if out[key] != nil { continue }
            if let h = await CodeHighlighter.shared.html(b.code, info: b.info) { out[key] = h }
        }
        return out
    }

    /// A standalone page for markdown, so the same selection script works on it as on HTML.
    static func page(markdown: String, base: String, colored: [String: String] = [:]) -> String {
        let highlight: MarkdownHTML.Colorizer? = colored.isEmpty ? nil : { info, code in colored[info + "\u{0}" + code] }
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <base href="\(base)">
        <style>
        :root{color-scheme:light dark}
        body{font:15px/1.55 -apple-system,BlinkMacSystemFont,sans-serif;max-width:760px;margin:0 auto;padding:18px 20px 60px;overflow-wrap:anywhere}
        h1,h2,h3,h4{line-height:1.25;margin:1.2em 0 .4em}
        pre{white-space:pre-wrap;padding:8px 10px;border-radius:6px;background:rgba(127,127,127,.12);overflow:auto}
        code{font:13px Menlo,monospace;background:rgba(127,127,127,.12);padding:1px 4px;border-radius:3px}pre code{background:none;padding:0}
        table{border-collapse:collapse}td,th{border:1px solid rgba(127,127,127,.4);padding:4px 8px}
        blockquote{margin:0;padding-left:12px;border-left:3px solid rgba(127,127,127,.4);color:gray}
        img{max-width:100%}
        pre.hl span{color:var(--l)}
        @media (prefers-color-scheme: dark){pre.hl span{color:var(--d)}}
        </style></head><body>\(MarkdownHTML.html(markdown, web: true, localImages: true, highlight: highlight))</body></html>
        """
    }
}

/// Routes the page's messages to the view; a separate object so the web view doesn't retain the coordinator.
final class DocMessageProxy: NSObject, WKScriptMessageHandler {
    var onSelect: ((DocQuote?) -> Void)?
    var onComment: ((DocQuote) -> Void)?

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        let q = (m.body as? [String: Any]).flatMap { d -> DocQuote? in
            guard let t = d["text"] as? String, !t.isEmpty else { return nil }
            return DocQuote(text: t, before: d["before"] as? String ?? "", after: d["after"] as? String ?? "")
        }
        switch m.name {
        case "sel": onSelect?(q)
        case "comment": if let q { onComment?(q) }
        default: break
        }
    }
}
