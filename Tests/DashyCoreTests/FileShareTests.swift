import Foundation
import Testing
@testable import DashyCore

@Suite struct FileShareTests {
    private func tmp(_ name: String, _ text: String) -> String {
        let dir = NSTemporaryDirectory() + "fileshare-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let p = dir + "/" + name
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }

    private func body(_ r: (body: Data, type: String)?) -> String { r.map { String(decoding: $0.body, as: UTF8.self) } ?? "<nil>" }

    @Test func markdownIsRenderedWithMermaidAndReload() {
        let t = ShareTable()
        let p = tmp("a.md", "# Title\n\nSome **bold**.\n\n```mermaid\ngraph TD; A-->B\n```\n")
        t.set("tok", .init(path: p, expires: Date().addingTimeInterval(60)))
        let html = body(t.page("/f/tok"))
        #expect(html.contains("<h1>Title</h1>"))
        #expect(html.contains("<pre class=\"mermaid\">"))
        #expect(html.contains("/pele.js"))
        #expect(html.contains("/f/tok/v"))
        #expect(t.page("/f/tok")?.type == "text/html")
    }

    @Test func unknownExpiredAndStoppedTokensDoNotServeTheFile() {
        let t = ShareTable()
        let p = tmp("a.md", "secret")
        t.set("old", .init(path: p, expires: Date().addingTimeInterval(-1)))
        #expect(body(t.page("/f/nope")).contains("expired"))
        #expect(body(t.page("/f/old")).contains("expired"))
        #expect(!body(t.page("/f/old/raw")).contains("secret"))
        t.set("live", .init(path: p, expires: Date().addingTimeInterval(60)))
        #expect(body(t.page("/f/live/raw")) == "secret")
        t.remove("live")
        #expect(!body(t.page("/f/live/raw")).contains("secret"))
        #expect(t.page("/") == nil)
        #expect(t.page("/etc/passwd") == nil)
    }

    @Test func imagesAreRewrittenAndOnlyImagesAreServed() {
        let dir = NSTemporaryDirectory() + "fileshare-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let png = dir + "/pic.png"
        try? Data([0x89, 0x50]).write(to: URL(fileURLWithPath: png))
        let md = dir + "/doc.md"
        try? "![shot](pic.png)\n\n![remote](https://x.test/a.png)\n\n![nope](notes.txt)".write(toFile: md, atomically: true, encoding: .utf8)
        let t = ShareTable()
        t.set("tok", .init(path: md, expires: Date().addingTimeInterval(60)))
        let html = body(t.page("/f/tok"))
        let enc = FileShare.base64url(Data(png.utf8))
        #expect(html.contains("src=\"/f/tok/a/\(enc)\""))
        #expect(html.contains("https://x.test/a.png"))
        #expect(t.page("/f/tok/a/\(enc)")?.type == "image/png")
        // A non-image path is refused even with a valid token.
        let secret = FileShare.base64url(Data("/etc/hosts".utf8))
        #expect(t.page("/f/tok/a/\(secret)") == nil)
    }

    @Test func plainTextAndHTMLFiles() {
        let t = ShareTable()
        let txt = tmp("a.go", "if a < b {}")
        let html = tmp("a.html", "<h1>hi</h1><script>alert(1)</script>")
        t.set("t", .init(path: txt, expires: Date().addingTimeInterval(60)))
        t.set("h", .init(path: html, expires: Date().addingTimeInterval(60)))
        #expect(body(t.page("/f/t")).contains("if a &lt; b {}"))
        let h = body(t.page("/f/h"))
        #expect(h.hasPrefix("<meta http-equiv=\"Content-Security-Policy\""))
        #expect(h.contains("<h1>hi</h1>"))
    }

    @Test func tokensAreLongAndDistinct() {
        let a = FileShare.newToken(), b = FileShare.newToken()
        #expect(a != b)
        #expect(a.count >= 24)
        #expect(FileShare.decode(FileShare.base64url(Data("/a/b c.png".utf8))) == "/a/b c.png")
    }

    @Test func serverRoundTripOverHTTP() async throws {
        let t = ShareTable()
        let p = tmp("a.md", "# Over the wire")
        t.set("tok", .init(path: p, expires: Date().addingTimeInterval(60)))
        let port = FileShare.freePort()
        #expect(port != 0)
        let srv = RemoteServer(port: port, pages: { t.page($0) }, onChannel: { $0.close() })
        let err: String? = await withCheckedContinuation { c in srv.start { c.resume(returning: $0) } }
        #expect(err == nil)
        defer { srv.stop() }
        let (data, resp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/f/tok")!)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("Over the wire"))
        let (_, miss) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/nope")!)
        #expect((miss as? HTTPURLResponse)?.statusCode == 404)
    }
}
