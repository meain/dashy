import Foundation
import Testing
@testable import DashyCore

/// Drives the engine like the text view does: keys go in, and insert-mode typing is fed back through `sync`.
private final class Driver {
    let e: VimEngine
    var yanked: String?
    var undone = 0
    var redone = 0
    init(_ text: String, caret: Int = 0, mode: VimMode = .normal) { e = VimEngine(text: text, caret: caret, mode: mode) }

    /// `<Esc>`, `<CR>`, `<BS>` and `<C-x>` are special; every other character is one key.
    @discardableResult
    func keys(_ s: String) -> Driver {
        var chars = Array(s)
        while !chars.isEmpty {
            let c = chars.removeFirst()
            if c == "<", let close = chars.firstIndex(of: ">") {
                let name = String(chars[0..<close])
                var key: VimKey?
                if name == "Esc" { key = .escape } else if name == "CR" { key = .enter } else if name == "BS" { key = .backspace }
                else if name.hasPrefix("C-"), let x = name.last { key = .ctrl(x) }
                if let key { chars.removeSubrange(0...close); send(key); continue }
            }
            send(.char(c))
        }
        return self
    }

    private func send(_ k: VimKey) {
        let out = e.handle(k)
        if out.yanked != nil { yanked = out.yanked }
        if out.undo { undone += 1 }
        if out.redo { redone += 1 }
    }

    /// What the user types in insert mode.
    @discardableResult
    func type(_ s: String) -> Driver {
        let ns = e.text as NSString
        e.sync(text: ns.replacingCharacters(in: NSRange(location: e.caret, length: 0), with: s), selection: NSRange(location: e.caret + s.utf16.count, length: 0))
        return self
    }

    var text: String { e.text }
    var caret: Int { e.caret }
}

@Suite struct VimMotionTests {
    @Test func charAndLineMotions() {
        let d = Driver("abc\ndef\nghi")
        d.keys("l")
        #expect(d.caret == 1)
        d.keys("j")
        #expect(d.caret == 5)
        d.keys("$")
        #expect(d.caret == 6)
        d.keys("k")
        #expect(d.caret == 2) // $ then k lands on the last char of the shorter line
        d.keys("0")
        #expect(d.caret == 0)
        d.keys("G")
        #expect(d.caret == 8)
        d.keys("gg")
        #expect(d.caret == 0)
    }

    @Test func goalColumnSurvivesAShortLine() {
        let d = Driver("abcdef\nx\nabcdef", caret: 4)
        d.keys("jj")
        #expect(d.caret == 13) // column 4 of the third line, not 0 from the short middle one
    }

    @Test func wordMotions() {
        let d = Driver("foo.bar  baz\nqux")
        d.keys("w")
        #expect(d.caret == 3) // the dot
        d.keys("w")
        #expect(d.caret == 4)
        d.keys("w")
        #expect(d.caret == 9)
        d.keys("w")
        #expect(d.caret == 13) // next line
        d.keys("b")
        #expect(d.caret == 9)
        d.keys("0e")
        #expect(d.caret == 2)
        d.keys("W")
        #expect(d.caret == 9)
        d.keys("B")
        #expect(d.caret == 0)
    }

    @Test func findCharacter() {
        let d = Driver("a,b,c,d")
        d.keys("f,")
        #expect(d.caret == 1)
        d.keys(";")
        #expect(d.caret == 3)
        d.keys(",")
        #expect(d.caret == 1)
        d.keys("t,")
        #expect(d.caret == 2) // stops before the comma at 3
        d.keys("$F,")
        #expect(d.caret == 5)
    }

    @Test func percentJumpsBetweenBrackets() {
        let d = Driver("f(a, [b], c)")
        d.keys("%")
        #expect(d.caret == 11)
        d.keys("%")
        #expect(d.caret == 1)
    }

    @Test func paragraphs() {
        let d = Driver("a\nb\n\nc\nd\n\ne")
        d.keys("}")
        #expect(d.caret == 4)
        d.keys("}")
        #expect(d.caret == 9)
        d.keys("{")
        #expect(d.caret == 4)
        d.keys("{")
        #expect(d.caret == 0)
    }

    @Test func countsMultiplyMotions() {
        let d = Driver("a b c d e")
        d.keys("3w")
        #expect(d.caret == 6)
        d.keys("2h")
        #expect(d.caret == 4)
    }

    @Test func normalCaretNeverSitsAfterTheLastCharacter() {
        let d = Driver("abc")
        d.keys("llll$")
        #expect(d.caret == 2)
        d.keys("a")
        #expect(d.caret == 3 && d.e.mode == .insert)
    }
}

@Suite struct VimOperatorTests {
    @Test func deleteWord() {
        let d = Driver("foo bar baz")
        d.keys("dw")
        #expect(d.text == "bar baz" && d.yanked == "foo ")
        d.keys("wdw")
        #expect(d.text == "bar ")
    }

    @Test func dwDoesNotJoinTheNextLine() {
        let d = Driver("foo bar\nbaz", caret: 4)
        d.keys("dw")
        #expect(d.text == "foo \nbaz")
    }

    @Test func deleteLinesAndCounts() {
        let d = Driver("a\nb\nc\nd")
        d.keys("dd")
        #expect(d.text == "b\nc\nd" && d.yanked == "a\n")
        d.keys("2dd")
        #expect(d.text == "d")
        d.keys("dd")
        #expect(d.text == "")
    }

    @Test func deleteLastLineMovesUp() {
        let d = Driver("a\nb\nc", caret: 4)
        d.keys("dd")
        #expect(d.text == "a\nb")
        #expect(d.caret == 2)
    }

    @Test func deleteToEndAndStart() {
        let d = Driver("hello world", caret: 6)
        d.keys("D")
        #expect(d.text == "hello ")
        d.keys("d0")
        #expect(d.text == " ")
    }

    @Test func changeWordActsLikeChangeToEnd() {
        let d = Driver("foo bar")
        d.keys("cw")
        #expect(d.e.mode == .insert && d.text == " bar")
        d.type("xyz").keys("<Esc>")
        #expect(d.text == "xyz bar" && d.e.mode == .normal && d.caret == 2)
    }

    @Test func changeInnerWordAndQuotes() {
        let d = Driver("say \"hello there\" now", caret: 7)
        d.keys("ci\"")
        #expect(d.text == "say \"\" now")
        d.type("bye").keys("<Esc>")
        #expect(d.text == "say \"bye\" now")
        let w = Driver("foo bar baz", caret: 4)
        w.keys("daw")
        #expect(w.text == "foo baz")
        let last = Driver("foo bar", caret: 5)
        last.keys("daw")
        #expect(last.text == "foo")
    }

    @Test func insideBrackets() {
        let d = Driver("f(a, (b), c)", caret: 2)
        d.keys("di(")
        #expect(d.text == "f()")
        let e = Driver("x = {\n  a\n  b\n}", caret: 9)
        e.keys("di{")
        #expect(e.text == "x = {\n}")
    }

    @Test func yankAndPaste() {
        let d = Driver("one two")
        d.keys("yw")
        #expect(d.yanked == "one ")
        d.keys("$p")
        #expect(d.text == "one twoone ")
        let l = Driver("a\nb")
        l.keys("yyjp")
        #expect(l.text == "a\nb\na")
        l.keys("P")
        #expect(l.text == "a\nb\na\na")
    }

    @Test func pastesWhatWasCopiedElsewhere() {
        let d = Driver("ab")
        d.e.setRegister("xy")
        d.keys("p")
        #expect(d.text == "axyb")
        let l = Driver("a\nb")
        l.e.setRegister("line\n")
        l.keys("p")
        #expect(l.text == "a\nline\nb")
    }

    @Test func linewisePasteAbove() {
        let d = Driver("a\nb", caret: 2)
        d.keys("yyP")
        #expect(d.text == "a\nb\nb")
        #expect(d.caret == 2)
    }

    @Test func xAndRAndTilde() {
        let d = Driver("hello")
        d.keys("x")
        #expect(d.text == "ello")
        d.keys("3x")
        #expect(d.text == "o")
        let r = Driver("abc")
        r.keys("rx")
        #expect(r.text == "xbc")
        r.keys("~")
        #expect(r.text == "Xbc" && r.caret == 1)
    }

    @Test func joinLines() {
        let d = Driver("a\n  b\nc")
        d.keys("J")
        #expect(d.text == "a b\nc")
        d.keys("J")
        #expect(d.text == "a b c")
    }

    @Test func openLines() {
        let d = Driver("a\nc")
        d.keys("o")
        d.type("b").keys("<Esc>")
        #expect(d.text == "a\nb\nc")
        d.keys("O")
        #expect(d.e.mode == .insert)
        d.type("y").keys("<Esc>")
        #expect(d.text == "a\ny\nb\nc")
    }

    @Test func appendAndInsert() {
        let d = Driver("ab")
        d.keys("A")
        d.type("c").keys("<Esc>")
        #expect(d.text == "abc" && d.caret == 2)
        d.keys("I")
        d.type("_").keys("<Esc>")
        #expect(d.text == "_abc")
    }

    @Test func undoAndRedoAreRequested() {
        let d = Driver("a")
        d.keys("u<C-r>")
        #expect(d.undone == 1 && d.redone == 1)
    }
}

@Suite struct VimVisualTests {
    @Test func visualDeleteAndYank() {
        let d = Driver("hello world")
        d.keys("vlld")
        #expect(d.text == "lo world" && d.yanked == "hel")
        d.keys("vey")
        #expect(d.text == "lo world" && d.yanked == "lo" && d.e.mode == .normal)
    }

    @Test func visualSelectionIsInclusive() {
        let d = Driver("hello")
        d.keys("vll")
        #expect(d.e.mode == .visual && d.e.selection == NSRange(location: 0, length: 3))
        d.keys("o")
        #expect(d.e.selection == NSRange(location: 0, length: 3))
        d.keys("<Esc>")
        #expect(d.e.mode == .normal)
    }

    @Test func visualLine() {
        let d = Driver("a\nb\nc")
        d.keys("Vjd")
        #expect(d.text == "c" && d.yanked == "a\nb\n")
        let e = Driver("a\nb\nc")
        e.keys("Vj")
        #expect(e.e.selection == NSRange(location: 0, length: 3))
    }

    @Test func visualTextObject() {
        let d = Driver("foo bar baz", caret: 5)
        d.keys("viwd")
        #expect(d.text == "foo  baz")
    }

    @Test func visualChangeEntersInsert() {
        let d = Driver("abc")
        d.keys("vlc")
        #expect(d.e.mode == .insert && d.text == "c")
    }

    @Test func mouseSelectionBecomesVisual() {
        let d = Driver("hello world")
        d.e.sync(text: "hello world", selection: NSRange(location: 2, length: 4))
        #expect(d.e.mode == .visual)
        d.keys("d")
        #expect(d.text == "heworld")
    }
}

@Suite struct VimSearchTests {
    @Test func searchForwardAndRepeat() {
        let d = Driver("foo bar foo baz foo")
        d.keys("/foo<CR>")
        #expect(d.caret == 8)
        d.keys("n")
        #expect(d.caret == 16)
        d.keys("n")
        #expect(d.caret == 0) // wraps
        d.keys("N")
        #expect(d.caret == 16)
    }

    @Test func backwardSearch() {
        let d = Driver("foo bar foo", caret: 10)
        d.keys("?foo<CR>")
        #expect(d.caret == 8)
        d.keys("n")
        #expect(d.caret == 0)
    }

    @Test func smartCase() {
        let d = Driver("Foo foo FOO")
        d.keys("/foo<CR>")
        #expect(d.caret == 4)
        let e = Driver("foo Foo foo")
        e.keys("/Foo<CR>")
        #expect(e.caret == 4)
        e.keys("n")
        #expect(e.caret == 4)
    }

    @Test func starSearchesTheWordUnderTheCaret() {
        let d = Driver("cat concat cat")
        d.keys("*")
        #expect(d.caret == 11) // not "concat"
        d.keys("#")
        #expect(d.caret == 0)
    }

    @Test func promptShowsInStatusAndEscCancels() {
        let d = Driver("abc")
        d.keys("/ab")
        #expect(d.e.status == "/ab")
        d.keys("<Esc>")
        #expect(d.e.status == nil && d.caret == 0)
        d.keys("/b<BS><BS>")
        #expect(d.e.status == nil)
    }

    @Test func highlightsFollowTheLastSearchUntilEsc() {
        let d = Driver("ab ab")
        #expect(d.e.highlights.isEmpty)
        d.keys("/ab<CR>")
        #expect(d.e.highlights == [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)])
        d.keys("<Esc>")
        #expect(d.e.highlights.isEmpty)
    }

    @Test func invalidRegexFallsBackToLiteral() {
        let d = Driver("a(b a(b")
        d.keys("/(b<CR>")
        #expect(d.caret == 1)
        d.keys("n")
        #expect(d.caret == 5)
    }

    @Test func operatorWithSearchMotionIsCancelled() {
        let d = Driver("foo bar")
        d.keys("d/")
        #expect(d.text == "foo bar")
    }
}

@Suite struct VimDotTests {
    @Test func repeatsADelete() {
        let d = Driver("a b c d")
        d.keys("dw.")
        #expect(d.text == "c d")
    }

    @Test func repeatsAChangeWithItsTypedText() {
        let d = Driver("foo bar baz")
        d.keys("cw")
        d.type("X").keys("<Esc>")
        #expect(d.text == "X bar baz")
        d.keys("w.")
        #expect(d.text == "X X baz")
    }

    @Test func repeatsAppend() {
        let d = Driver("a\nb")
        d.keys("A")
        d.type(";").keys("<Esc>j.")
        #expect(d.text == "a;\nb;")
    }

    @Test func dotDoesNotRepeatMotionsOrYanks() {
        let d = Driver("a b c")
        d.keys("xwyw.")
        #expect(d.text == "  c") // `.` still repeats the x, not the yank or the motion
    }
}

@Suite struct VimSyncTests {
    @Test func insertTypingMovesTheCaret() {
        let d = Driver("", mode: .insert)
        d.type("hi")
        #expect(d.caret == 2)
        d.keys("<Esc>")
        #expect(d.e.mode == .normal && d.caret == 1)
    }

    @Test func insertKeysAreLeftToTheView() {
        let e = VimEngine(text: "", mode: .insert)
        #expect(e.handle(.char("x")).handled == false)
        #expect(e.handle(.escape).handled == true)
    }

    @Test func clickingOnLineEndClampsInNormalMode() {
        let d = Driver("abc\ndef")
        d.e.sync(text: "abc\ndef", selection: NSRange(location: 3, length: 0))
        #expect(d.caret == 2)
        #expect(d.e.selection == NSRange(location: 2, length: 0))
    }

    @Test func editsAreReportedForTheView() {
        let e = VimEngine(text: "foo bar", mode: .normal)
        #expect(e.handle(.char("x")).edits == [VimEdit(range: NSRange(location: 0, length: 1), replacement: "")])
        _ = e.handle(.char("d"))
        let out = e.handle(.char("w"))
        #expect(out.edits == [VimEdit(range: NSRange(location: 0, length: 3), replacement: "")])
        #expect(e.text == "bar")
    }

    @Test func emptyTextIsSafe() {
        let d = Driver("")
        d.keys("xdwddpPJ~rxwbe$0jkG{}%nN*#.u")
        #expect(d.text == "")
    }
}
