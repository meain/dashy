import Testing
@testable import DashyCore

@Suite struct HTMLScriptsTests {
    @Test func detectsScriptTags() {
        #expect(HTMLScripts.hasScripts("<html><SCRIPT src=x.js></SCRIPT></html>"))
        #expect(HTMLScripts.hasScripts("<script>alert(1)</script>"))
    }

    @Test func detectsInlineHandlersAndJavascriptURLs() {
        #expect(HTMLScripts.hasScripts(#"<button onclick="go()">x</button>"#))
        #expect(HTMLScripts.hasScripts(#"<a href="javascript:void(0)">x</a>"#))
    }

    @Test func plainPagesHaveNone() {
        #expect(!HTMLScripts.hasScripts("<html><body><p>Hello, one online</p><a href=\"#a\">a</a></body></html>"))
        #expect(!HTMLScripts.hasScripts("<style>.x{color:red}</style>"))
    }
}
