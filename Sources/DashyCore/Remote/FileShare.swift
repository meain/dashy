import Foundation
import Observation
import Security

// Share a file from the popup with a phone or tablet on the same network: a QR code opens a rendered page.
// A second, tiny HTTP server (the same `RemoteServer` the phone remote uses, so the same private-network gate)
// runs only while a share is live. Each share is one file behind a random token and expires on its own.

/// One live share.
public struct FileShareLink: Equatable, Identifiable, Sendable {
    public var id: String { token }
    public let token: String
    public let path: String
    public let expires: Date
    /// What the QR encodes: this Mac's LAN address (the Tailscale one when that is all there is).
    public let url: String
    /// What "Copy link" copies: the Tailscale address when there is one, so it also works away from home.
    public let copyURL: String
}

/// The part the server thread reads: tokens to files, behind a lock.
final class ShareTable: @unchecked Sendable {
    struct Entry { var path: String; var expires: Date }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    var peleScript: @Sendable () -> String? = { nil }

    func set(_ token: String, _ e: Entry) { lock.withLock { entries[token] = e } }
    func remove(_ token: String) { lock.withLock { _ = entries.removeValue(forKey: token) } }
    func live(now: Date = Date()) -> [String: Entry] { lock.withLock { entries.filter { $0.value.expires > now } } }
    func entry(_ token: String, now: Date = Date()) -> Entry? {
        lock.withLock { entries[token].flatMap { $0.expires > now ? $0 : nil } }
    }

    /// Every URL the server answers: `/f/<token>` (the page), `/f/<token>/v` (a version string for live reload),
    /// `/f/<token>/raw` (the bytes), `/f/<token>/a/<base64url path>` (an image the page refers to) and `/pele.js`.
    func page(_ path: String) -> (body: Data, type: String)? {
        if path == "/pele.js" { return peleScript().map { (Data($0.utf8), "application/javascript") } }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, parts[0] == "f" else { return nil }
        guard let e = entry(parts[1]) else { return Self.gone }
        let file = e.path
        let sub = parts.dropFirst(2).first
        switch sub {
        case nil: return FileShare.render(path: file, token: parts[1])
        case "v": return (Data(FileShare.version(of: file).utf8), "text/plain")
        case "raw":
            guard let d = FileShare.read(file) else { return Self.gone }
            return (d, FileShare.mime(file))
        case "a":
            guard parts.count >= 4, let p = FileShare.decode(parts[3]), FileShare.isImage(p), let d = FileShare.read(p) else { return nil }
            return (d, FileShare.mime(p))
        default: return nil
        }
    }

    static let gone: (body: Data, type: String)? = (Data(FileShare.shell(title: "Link expired", body: "<p>This link has expired or was stopped. Share the file again from Dashy.</p>", token: nil).utf8), "text/html")
}

@MainActor
@Observable
public final class FileShare {
    public private(set) var links: [FileShareLink] = []
    public private(set) var error: String?
    /// Link lifetime.
    public static let lifetime: TimeInterval = 30 * 60

    private let table = ShareTable()
    private var server: RemoteServer?
    private var port: UInt16 = 0
    private var sweeper: Task<Void, Never>?

    public init(peleScript: @escaping @Sendable () -> String? = { nil }) {
        table.peleScript = peleScript
    }

    /// The live link for `path`, started if there is none. Nil with `error` set when the server can't start.
    @discardableResult
    public func share(path: String) async -> FileShareLink? {
        prune()
        if let existing = links.first(where: { $0.path == path }) { return existing }
        guard FileManager.default.isReadableFile(atPath: path) else { error = "Can't read \(path)"; return nil }
        if server == nil {
            let p = Self.freePort()
            guard p != 0 else { error = "No free port"; return nil }
            let srv = RemoteServer(port: p, pages: { [table] path in table.page(path) }, onChannel: { $0.close() })
            let err: String? = await withCheckedContinuation { c in srv.start { c.resume(returning: $0) } }
            if let err { error = "Sharing is off: \(err)"; return nil }
            server = srv
            port = p
        }
        let addrs = RemoteHost.localAddresses()
        guard let lan = addrs.first(where: { !$0.tailscale }) ?? addrs.first else {
            error = "No network address to share on"
            stopServerIfIdle()
            return nil
        }
        let ts = addrs.first(where: \.tailscale)
        let token = Self.newToken()
        let expires = Date().addingTimeInterval(Self.lifetime)
        table.set(token, .init(path: path, expires: expires))
        let link = FileShareLink(token: token, path: path, expires: expires,
                                 url: "http://\(lan.ip):\(port)/f/\(token)", copyURL: "http://\((ts ?? lan).ip):\(port)/f/\(token)")
        links.append(link)
        error = nil
        scheduleSweep()
        return link
    }

    public func stop(_ token: String) {
        table.remove(token)
        links.removeAll { $0.token == token }
        stopServerIfIdle()
    }

    public func link(for path: String) -> FileShareLink? { links.first { $0.path == path && $0.expires > Date() } }

    private func prune() {
        let now = Date()
        for l in links where l.expires <= now { table.remove(l.token) }
        links.removeAll { $0.expires <= now }
        stopServerIfIdle()
    }

    private func stopServerIfIdle() {
        guard links.isEmpty else { return }
        server?.stop()
        server = nil
        sweeper?.cancel()
        sweeper = nil
    }

    private func scheduleSweep() {
        guard sweeper == nil else { return }
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self else { return }
                self.prune()
                if self.links.isEmpty { return }
            }
        }
    }

    // MARK: Helpers

    nonisolated static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 18)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64url(Data(bytes))
    }

    nonisolated static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func decode(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// A port nothing listens on right now (bind to 0 and ask what we got).
    nonisolated static func freePort() -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { return 0 }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return got == 0 ? UInt16(bigEndian: out.sin_port) : 0
    }

    // MARK: Rendering

    nonisolated static let maxBytes = 25 << 20

    nonisolated static func read(_ path: String) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: maxBytes)
    }

    nonisolated static func version(of path: String) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        let t = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(t)-\(a?[.size] as? Int ?? 0)"
    }

    nonisolated static func ext(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }

    nonisolated static func isImage(_ path: String) -> Bool { ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic"].contains(ext(path)) }

    nonisolated static func mime(_ path: String) -> String {
        switch ext(path) {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        case "html", "htm": return "text/html"
        default: return "text/plain"
        }
    }

    /// The page for a file: markdown rendered, HTML as is (scripts off), images and PDFs as the file, anything else as text.
    nonisolated static func render(path: String, token: String) -> (body: Data, type: String)? {
        guard let data = read(path) else { return gone(token) }
        let name = (path as NSString).lastPathComponent
        switch ext(path) {
        case "md", "markdown", "mdx":
            let text = String(decoding: data, as: UTF8.self)
            let body = MarkdownHTML.html(rewriteImages(text, token: token, dir: (path as NSString).deletingLastPathComponent), web: true)
            return (Data(shell(title: name, body: "<article>\(body)</article>", token: token, mermaid: text.contains("```mermaid")).utf8), "text/html")
        case "html", "htm":
            // The page is somebody's HTML: no JavaScript, as in the Mac popup's default.
            let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"script-src 'none'\">"
            return (Data((csp + String(decoding: data, as: UTF8.self)).utf8), "text/html")
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "pdf":
            return (data, mime(path))
        default:
            let text = String(decoding: data, as: UTF8.self)
            return (Data(shell(title: name, body: "<pre class=\"plain\">\(MarkdownHTML.escape(text))</pre>", token: token).utf8), "text/html")
        }
    }

    nonisolated static func gone(_ token: String) -> (body: Data, type: String)? {
        (Data(shell(title: "File gone", body: "<p>The file is no longer on the Mac.</p>", token: nil).utf8), "text/html")
    }

    /// A line that is only `![alt](local path)` points at this share's image route; remote images stay as they are.
    nonisolated static func rewriteImages(_ md: String, token: String, dir: String) -> String {
        md.components(separatedBy: "\n").map { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "]("), mid.lowerBound > t.startIndex else { return line }
            let alt = String(t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound])
            var src = String(t[mid.upperBound..<t.index(before: t.endIndex)])
            if src.hasPrefix("http://") || src.hasPrefix("https://") { return line }
            if src.hasPrefix("file://") { src = String(src.dropFirst(7)) }
            src = (src as NSString).expandingTildeInPath
            if !src.hasPrefix("/") { src = (dir as NSString).appendingPathComponent(src) }
            src = (src as NSString).standardizingPath
            guard isImage(src) else { return line }
            return "![\(alt)](/f/\(token)/a/\(base64url(Data(src.utf8))))"
        }.joined(separator: "\n")
    }

    /// The page chrome: readable on a phone, light, with live reload when the file changes on the Mac.
    nonisolated static func shell(title: String, body: String, token: String?, mermaid: Bool = false) -> String {
        let reload = token.map { """
            <script>
            (function(){var v=null;function poll(){fetch('/f/\($0)/v',{cache:'no-store'}).then(function(r){return r.ok?r.text():null}).then(function(t){
              if(t===null)return; if(v===null)v=t; else if(v!==t)location.reload();}).catch(function(){});}
            setInterval(poll,2000);poll();})();
            </script>
            """ } ?? ""
        let pele = mermaid ? """
            <script src="/pele.js"></script>
            <script>
            document.querySelectorAll('pre.mermaid').forEach(function(el){
              try{var r=pele.render(el.textContent,{links:false,images:false});var d=document.createElement('div');d.className='dia';d.innerHTML=r.svg;el.replaceWith(d);}
              catch(e){el.className='err';el.title=String(e);}
            });
            </script>
            """ : ""
        return """
            <!doctype html><html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(MarkdownHTML.escape(title))</title>
            <style>
            :root{color-scheme:light}
            body{margin:0;background:#fff;color:#1d1d1f;font:16px/1.55 -apple-system,Roboto,'Segoe UI',sans-serif}
            header{position:sticky;top:0;background:#fafafb;border-bottom:1px solid #e3e3e6;padding:10px 16px;font-weight:600;font-size:14px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
            article,pre.plain,body>p{max-width:820px;margin:0 auto;padding:16px}
            pre.plain{white-space:pre-wrap;word-break:break-word;font:13px/1.5 ui-monospace,Menlo,monospace}
            img{max-width:100%;height:auto}
            pre{overflow-x:auto}
            table{border-collapse:collapse;display:block;overflow-x:auto}
            blockquote{margin:0 0 0 4px}
            .dia{overflow-x:auto;margin:12px 0}.dia svg{max-width:100%;height:auto}
            pre.mermaid,pre.err{background:#f4f4f6;padding:8px 10px;border-radius:6px;font-size:13px}
            </style></head><body>
            <header>\(MarkdownHTML.escape(title))</header>
            \(body)
            \(pele)
            \(reload)
            </body></html>
            """
    }
}
