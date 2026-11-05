import Foundation

public enum VimMode: Equatable, Sendable { case normal, insert, visual, visualLine }

/// One key as the editor sees it. Printable keys carry the character with Shift already applied.
public enum VimKey: Equatable, Sendable {
    case char(Character), ctrl(Character), escape, enter, backspace
}

/// A replacement the text view must apply, in order. Offsets are UTF-16, like `NSRange`.
public struct VimEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
}

public struct VimOutput: Equatable, Sendable {
    /// False: the key is not the engine's (typing in insert mode), so the text view should handle it.
    public var handled = false
    public var edits: [VimEdit] = []
    public var undo = false
    public var redo = false
    /// Text that was yanked or deleted, for the system clipboard.
    public var yanked: String?
}

/// Vim's normal, insert, visual and visual-line modes over a plain string, with no UI.
/// Owns its own copy of the text: it applies every edit itself and reports it, so the view applies the same edits.
/// Insert-mode typing is the view's job; the view tells the engine about it through `sync`.
/// Not implemented: ex commands, macros, marks, named registers, visual-block, counts on insert commands.
public final class VimEngine {
    public private(set) var mode: VimMode
    public private(set) var caret: Int
    public private(set) var anchor = 0
    /// Bumped on every change of the text, so a caller can tell when to recompute highlights.
    public private(set) var version = 0
    /// While typing a `/` or `?` pattern.
    public private(set) var searchPrompt: String?
    public private(set) var highlightsOn = false

    private var u: [UInt16]
    private var published = NSRange(location: 0, length: 0)
    private var goalCol: Int?
    private var pending: [VimKey] = []
    private var register = (text: "", linewise: false)
    private var lastFind: (char: UInt16, forward: Bool, till: Bool)?
    private var promptForward = true
    private var lastSearch: (pattern: String, forward: Bool)?
    private var lastChange: (keys: [VimKey], typed: String?)?
    private var dotPending: [VimKey]?
    private var insertStart = 0
    private var replaying = false
    private var out = VimOutput()

    public init(text: String = "", caret: Int = 0, mode: VimMode = .insert) {
        u = Array(text.utf16)
        self.caret = min(max(caret, 0), u.count)
        self.mode = mode
        if mode == .normal { clamp() }
        published = selection
    }

    public var text: String { String(decoding: u, as: UTF16.self) }

    /// What the text view should show selected: nothing for a caret, the inclusive range in visual mode.
    public var selection: NSRange {
        switch mode {
        case .insert, .normal:
            return NSRange(location: caret, length: 0)
        case .visual:
            let a = min(anchor, caret), b = min(max(anchor, caret) + 1, u.count)
            return NSRange(location: a, length: max(0, b - a))
        case .visualLine:
            let a = lineStart(min(anchor, caret)), b = lineEnd(max(anchor, caret))
            return NSRange(location: a, length: b - a)
        }
    }

    /// The command being typed (`2d`) or the search pattern (`/foo`), nil when there is none.
    public var status: String? {
        if let p = searchPrompt { return (promptForward ? "/" : "?") + p }
        if pending.isEmpty { return nil }
        return pending.map { k -> String in
            switch k {
            case .char(let c): return String(c)
            case .ctrl(let c): return "^" + String(c)
            default: return ""
            }
        }.joined()
    }

    /// Every match of the last search while highlighting is on.
    public var highlights: [NSRange] { highlightsOn ? matches() : [] }

    /// Text copied elsewhere (the system clipboard) becomes what `p` pastes. Ending in a newline it pastes as whole lines.
    public func setRegister(_ s: String) {
        register = (s, s.hasSuffix("\n"))
    }

    // MARK: Syncing with the view

    /// Tells the engine what the view holds now (typing in insert mode, a click, an arrow key, a reload from disk).
    public func sync(text: String, selection sel: NSRange) {
        let new = Array(text.utf16)
        if new != u { u = new; version += 1 }
        caret = min(caret, u.count)
        guard sel != published else { return }
        switch mode {
        case .insert:
            caret = sel.location
        case .normal:
            if sel.length > 0 {
                mode = .visual
                anchor = sel.location
                caret = sel.location + sel.length - 1
            } else {
                caret = sel.location
            }
        case .visual, .visualLine:
            if sel.length == 0 {
                mode = .normal
                caret = sel.location
            } else {
                mode = .visual
                anchor = sel.location
                caret = sel.location + sel.length - 1
            }
        }
        caret = min(max(caret, 0), u.count)
        goalCol = nil
        pending = []
        clampIfNeeded()
        published = selection
    }

    // MARK: Keys

    public func handle(_ key: VimKey) -> VimOutput {
        out = VimOutput()
        if mode == .insert {
            if key == .escape {
                exitInsert()
                out.handled = true
            }
        } else {
            out.handled = true
            if searchPrompt != nil { handlePrompt(key) } else { handleCommand(key) }
        }
        clampIfNeeded()
        published = selection
        return out
    }

    private func exitInsert() {
        let typed = caret >= insertStart && insertStart <= u.count ? String(decoding: u[insertStart..<min(caret, u.count)], as: UTF16.self) : ""
        if let d = dotPending, !replaying { lastChange = (d, typed) }
        dotPending = nil
        mode = .normal
        if caret > lineStart(caret) { caret = prevChar(caret) }
        goalCol = nil
    }

    private func enterInsert(at pos: Int) {
        mode = .insert
        caret = pos
        insertStart = pos
        goalCol = nil
    }

    private func handlePrompt(_ key: VimKey) {
        guard var p = searchPrompt else { return }
        switch key {
        case .char(let c):
            p.append(c)
            searchPrompt = p
        case .backspace:
            if p.isEmpty { searchPrompt = nil } else { p.removeLast(); searchPrompt = p }
        case .escape:
            searchPrompt = nil
        case .enter:
            searchPrompt = nil
            if !p.isEmpty { lastSearch = (p, promptForward) } else if let l = lastSearch { lastSearch = (l.pattern, promptForward) }
            guard lastSearch != nil else { return }
            highlightsOn = true
            if let pos = findMatch(from: caret, forward: promptForward, count: 1) { caret = pos }
        case .ctrl:
            break
        }
    }

    private func handleCommand(_ key: VimKey) {
        if key == .escape {
            let had = !pending.isEmpty
            pending = []
            if mode == .visual || mode == .visualLine { mode = .normal } else if !had { highlightsOn = false }
            return
        }
        switch key {
        case .enter: pending.append(.char("+"))
        case .backspace: pending.append(.char("h"))
        default: pending.append(key)
        }
        guard case .done(let cmd) = parse(pending) else { return }
        let keys = pending
        pending = []
        let isChange = execute(cmd)
        if isChange && !replaying {
            if mode == .insert { dotPending = keys } else { lastChange = (keys, nil) }
        }
    }

    // MARK: Parsing

    private struct Cmd { var count: Int?; var op: Character?; var seq: [VimKey] }
    private enum Parse { case need, done(Cmd) }

    private func parse(_ keys: [VimKey]) -> Parse {
        var i = 0
        func digits() -> Int? {
            var n: Int?
            while i < keys.count, case .char(let c) = keys[i], c.isASCII, let d = c.wholeNumberValue, d != 0 || n != nil {
                n = min((n ?? 0) * 10 + d, 100_000)
                i += 1
            }
            return n
        }
        let c1 = digits()
        guard i < keys.count else { return .need }
        var op: Character?
        var c2: Int?
        func total() -> Int? { c1 == nil && c2 == nil ? nil : (c1 ?? 1) * (c2 ?? 1) }
        if mode == .normal, case .char(let c) = keys[i], c == "d" || c == "c" || c == "y" {
            op = c
            i += 1
            c2 = digits()
            guard i < keys.count else { return .need }
            if case .char(let again) = keys[i], again == c { return .done(Cmd(count: total(), op: op, seq: [keys[i]])) }
        }
        var seq = [keys[i]]
        i += 1
        if case .char(let c) = seq[0] {
            let objects = op != nil || mode != .normal
            let needsArg = "gfFtT\"m'`zZ".contains(c) || (c == "r" && op == nil && mode == .normal) || ((c == "i" || c == "a") && objects)
            if needsArg {
                guard i < keys.count else { return .need }
                seq.append(keys[i])
            }
        }
        return .done(Cmd(count: total(), op: op, seq: seq))
    }

    // MARK: Executing

    /// Runs a parsed command. Returns whether it is a change `.` should repeat.
    @discardableResult
    private func execute(_ cmd: Cmd) -> Bool {
        let n = cmd.count ?? 1
        let seq = cmd.seq
        guard case .char(let c) = seq[0] else {
            if seq[0] == .ctrl("r") { out.redo = true }
            return false
        }
        if let op = cmd.op {
            goalCol = nil
            return applyOperator(op, seq: seq, count: cmd.count)
        }
        if mode != .normal { return executeVisual(c, seq: seq, count: cmd.count) }
        switch c {
        case "x": goalCol = nil; return applyOperator("d", seq: [.char("l")], count: cmd.count)
        case "X": goalCol = nil; return applyOperator("d", seq: [.char("h")], count: cmd.count)
        case "s": goalCol = nil; return applyOperator("c", seq: [.char("l")], count: cmd.count)
        case "S": goalCol = nil; return applyOperator("c", seq: [.char("c")], count: cmd.count)
        case "D": goalCol = nil; return applyOperator("d", seq: [.char("$")], count: cmd.count)
        case "C": goalCol = nil; return applyOperator("c", seq: [.char("$")], count: cmd.count)
        case "Y": goalCol = nil; return applyOperator("y", seq: [.char("y")], count: cmd.count)
        case "p": goalCol = nil; paste(after: true, count: n); return true
        case "P": goalCol = nil; paste(after: false, count: n); return true
        case "o":
            let le = lineEnd(caret)
            replace(le..<le, "\n")
            enterInsert(at: le + 1)
            return true
        case "O":
            let ls = lineStart(caret)
            replace(ls..<ls, "\n")
            enterInsert(at: ls)
            return true
        case "i": enterInsert(at: caret); return true
        case "a": enterInsert(at: caret < lineEnd(caret) ? nextChar(caret) : caret); return true
        case "A": enterInsert(at: lineEnd(caret)); return true
        case "I": enterInsert(at: indentEnd(lineStart(caret))); return true
        case "J": goalCol = nil; join(max(n, 2)); return true
        case "~": goalCol = nil; toggleCase(n); return true
        case "r":
            guard seq.count == 2, case .char(let ch) = seq[1] else { return false }
            let le = lineEnd(caret)
            guard caret + n <= le else { return false }
            replace(caret..<(caret + n), String(repeating: String(ch), count: n))
            caret += n - 1
            return true
        case "u": out.undo = true; return false
        case ".": repeatLast(); return false
        case "v": mode = .visual; anchor = caret; return false
        case "V": mode = .visualLine; anchor = caret; return false
        case "/", "?":
            searchPrompt = ""
            promptForward = c == "/"
            return false
        default:
            _ = moveCaret(seq, count: cmd.count)
            return false
        }
    }

    private func executeVisual(_ c: Character, seq: [VimKey], count: Int?) -> Bool {
        let linewise = mode == .visualLine
        func selectionRange() -> (s: Int, e: Int, linewise: Bool) {
            let a = min(anchor, caret), b = max(anchor, caret)
            if linewise { return (lineStart(a), lineEnd(b), true) }
            return (a, min(nextChar(b), u.count), false)
        }
        switch c {
        case "d", "x": operate("d", selectionRange()); mode = .normal; return false
        case "y": operate("y", selectionRange()); mode = .normal; return false
        case "c", "s": operate("c", selectionRange()); return false
        case "D", "X": var r = selectionRange(); r.linewise = true; r.s = lineStart(r.s); r.e = lineEnd(r.e - (r.e > r.s ? 1 : 0)); operate("d", r); mode = .normal; return false
        case "Y": var r = selectionRange(); r.linewise = true; r.s = lineStart(r.s); r.e = lineEnd(max(r.s, r.e - 1)); operate("y", r); mode = .normal; return false
        case "C", "S", "R": var r = selectionRange(); r.linewise = true; r.s = lineStart(r.s); r.e = lineEnd(max(r.s, r.e - 1)); operate("c", r); return false
        case "o": swap(&anchor, &caret); return false
        case "v": if mode == .visual { mode = .normal } else { mode = .visual }; return false
        case "V": if mode == .visualLine { mode = .normal } else { mode = .visualLine }; return false
        case "i", "a":
            guard let o = textObject(seq) else { return false }
            if o.linewise { mode = .visualLine } else { mode = .visual }
            anchor = o.s
            caret = max(o.s, o.e - 1)
            return false
        case "u", ".", "p", "P", "J", "r", "~": return false
        case "/", "?":
            searchPrompt = ""
            promptForward = c == "/"
            return false
        default:
            _ = moveCaret(seq, count: count)
            return false
        }
    }

    private func moveCaret(_ seq: [VimKey], count: Int?) -> Bool {
        let oldCol = caret - lineStart(caret)
        guard let m = motion(seq, count: count, forOp: false) else { return false }
        if m.vertical { goalCol = goalCol ?? oldCol } else { goalCol = nil }
        caret = m.pos
        return true
    }

    private func repeatLast() {
        guard let last = lastChange, !replaying else { return }
        replaying = true
        defer { replaying = false }
        for k in last.keys { handleCommand(k) }
        if let typed = last.typed, mode == .insert {
            if !typed.isEmpty {
                replace(caret..<caret, typed)
                caret += typed.utf16.count
            }
            exitInsert()
        }
    }

    // MARK: Operators

    private typealias Span = (s: Int, e: Int, linewise: Bool)

    private func applyOperator(_ op: Character, seq: [VimKey], count: Int?) -> Bool {
        let n = count ?? 1
        guard case .char(let first) = seq[0] else { return false }
        let span: Span
        if seq.count == 1, first == op {
            let s = lineStart(caret)
            var e = lineEnd(caret)
            var k = 1
            while k < n, e < u.count { e = lineEnd(e + 1); k += 1 }
            span = (s, e, true)
        } else if first == "i" || first == "a" {
            guard let o = textObject(seq) else { return false }
            span = o
        } else if op == "c", first == "w" || first == "W", caret < lineEnd(caret), cls(u[caret], big: first == "W") != 0 {
            // `cw` on a word changes to its end, not to the next word.
            let big = first == "W"
            var p = caret
            for k in 0..<n {
                if k > 0 {
                    p = wordForward(from: p, big: big)
                    if p >= u.count || u[p] == 10 { break }
                }
                let cl = cls(u[p], big: big)
                while p + 1 < u.count, u[p + 1] != 10, cls(u[p + 1], big: big) == cl { p += 1 }
            }
            span = (caret, min(p + 1, u.count), false)
        } else {
            guard let m = motion(seq, count: count, forOp: true) else { return false }
            var pos = m.pos
            if (first == "w" || first == "W"), m.kind == .exclusive, lineStart(pos) != lineStart(caret) {
                // The last word moved over ends the text, not the first word of the next line.
                var e = pos
                while e > caret, cls(u[e - 1], big: false) == 0 { e -= 1 }
                if lineStart(e) != lineStart(pos) { pos = e }
            }
            let a = min(caret, pos), b = max(caret, pos)
            switch m.kind {
            case .linewise:
                span = (lineStart(a), lineEnd(b), true)
            case .inclusive:
                span = (a, min(b + 1, u.count), false)
            case .exclusive:
                if b > a, b == lineStart(b), lineStart(a) != b {
                    // An exclusive motion ending in column 0 stops at the end of the line before it,
                    // or covers whole lines when it starts at the indent.
                    if a <= indentEnd(lineStart(a)) { span = (lineStart(a), lineEnd(b - 1), true) } else { span = (a, b - 1, false) }
                } else {
                    span = (a, b, false)
                }
            }
        }
        operate(op, span)
        return op != "y"
    }

    private func operate(_ op: Character, _ r: Span) {
        let s = r.s, e = max(r.s, r.e)
        let body = String(decoding: u[s..<e], as: UTF16.self) + (r.linewise ? "\n" : "")
        switch op {
        case "y":
            register = (body, r.linewise)
            out.yanked = body
            if r.linewise {
                if s < lineStart(caret) { caret = min(s + (caret - lineStart(caret)), lineEnd(s)) }
            } else {
                caret = s
            }
            mode = .normal
        default:
            // Nothing to delete (an empty buffer, or a motion that did not move) leaves the register alone.
            if op == "d", s == e, !r.linewise || u.isEmpty { mode = .normal; return }
            register = (body, r.linewise)
            out.yanked = body
            if r.linewise && op == "d" {
                var rs = s, re = min(e + 1, u.count)
                if e >= u.count && s > 0 { rs = s - 1; re = u.count }
                replace(rs..<re, "")
                var l = min(rs, u.count)
                if l == u.count, l > 0, u[l - 1] == 10 { l = lineStart(l - 1) }
                caret = firstNonBlank(lineStart(l))
            } else {
                replace(s..<e, "")
                caret = s
            }
            if op == "c" { enterInsert(at: caret) } else { mode = .normal }
        }
    }

    private func paste(after: Bool, count: Int) {
        guard !register.text.isEmpty else { return }
        let body = String(repeating: register.text, count: max(count, 1))
        if register.linewise {
            let ls = lineStart(caret), le = lineEnd(caret)
            if !after {
                replace(ls..<ls, body)
                caret = firstNonBlank(ls)
            } else if le < u.count {
                replace((le + 1)..<(le + 1), body)
                caret = firstNonBlank(le + 1)
            } else {
                replace(u.count..<u.count, "\n" + String(body.dropLast()))
                caret = firstNonBlank(le + 1)
            }
        } else {
            let at = after && caret < lineEnd(caret) ? nextChar(caret) : caret
            replace(at..<at, body)
            caret = body.contains("\n") ? at : max(at, at + body.utf16.count - 1)
        }
    }

    private func join(_ lines: Int) {
        for _ in 0..<(lines - 1) {
            let ls = lineStart(caret), le = lineEnd(caret)
            guard le < u.count else { break }
            var ws = le + 1
            while ws < u.count, u[ws] == 32 || u[ws] == 9 { ws += 1 }
            let nextEmpty = ws >= u.count || u[ws] == 10
            let endsBlank = le > ls && (u[le - 1] == 32 || u[le - 1] == 9)
            replace(le..<ws, nextEmpty || endsBlank || le == ls ? "" : " ")
            caret = le
        }
    }

    private func toggleCase(_ n: Int) {
        let le = lineEnd(caret)
        guard caret < le else { return }
        var end = caret
        for _ in 0..<n where end < le { end = nextChar(end) }
        let old = String(decoding: u[caret..<end], as: UTF16.self)
        let new = String(old.map { ch -> Character in
            let t = ch.isUppercase ? ch.lowercased() : ch.uppercased()
            return t.count == 1 ? Character(t) : ch
        })
        if new.utf16.count == old.utf16.count && new != old { replace(caret..<end, new) }
        caret = min(end, le)
    }

    private func replace(_ r: Range<Int>, _ s: String) {
        guard r.lowerBound >= 0, r.upperBound <= u.count else { return }
        if r.isEmpty && s.isEmpty { return }
        u.replaceSubrange(r, with: Array(s.utf16))
        version += 1
        out.edits.append(VimEdit(range: NSRange(location: r.lowerBound, length: r.count), replacement: s))
    }

    // MARK: Motions

    private struct Motion {
        enum Kind { case exclusive, inclusive, linewise }
        var pos: Int
        var kind: Kind
        var vertical = false
    }

    private func motion(_ seq: [VimKey], count: Int?, forOp: Bool) -> Motion? {
        guard case .char(let c) = seq[0] else { return nil }
        let n = count ?? 1
        let ls = lineStart(caret), le = lineEnd(caret)
        switch c {
        case "h":
            var p = caret
            for _ in 0..<n where p > lineStart(p) { p = prevChar(p) }
            return Motion(pos: p, kind: .exclusive)
        case "l", " ":
            let maxPos = forOp ? le : (le > ls ? prevChar(le) : ls)
            var p = caret
            for _ in 0..<n where p < maxPos { p = nextChar(p) }
            return Motion(pos: min(p, maxPos), kind: .exclusive)
        case "j", "k":
            var s = ls
            var moved = 0
            for _ in 0..<n {
                if c == "j" {
                    let e = lineEnd(s)
                    if e >= u.count { break }
                    s = e + 1
                } else {
                    if s == 0 { break }
                    s = lineStart(s - 1)
                }
                moved += 1
            }
            guard moved > 0 else { return nil }
            let e = lineEnd(s)
            let col = goalCol ?? (caret - ls)
            let maxPos = forOp ? e : (e > s ? prevChar(e) : s)
            return Motion(pos: min(s + col, maxPos), kind: .linewise, vertical: true)
        case "+", "-", "_":
            var s = ls
            var steps = c == "_" ? n - 1 : n
            while steps > 0 {
                if c == "-" {
                    if s == 0 { break }
                    s = lineStart(s - 1)
                } else {
                    let e = lineEnd(s)
                    if e >= u.count { break }
                    s = e + 1
                }
                steps -= 1
            }
            return Motion(pos: firstNonBlank(s), kind: .linewise)
        case "w", "W":
            var p = caret
            for _ in 0..<n { p = wordForward(from: p, big: c == "W") }
            return Motion(pos: p, kind: .exclusive)
        case "b", "B":
            var p = caret
            for _ in 0..<n { p = wordBackward(from: p, big: c == "B") }
            return Motion(pos: p, kind: .exclusive)
        case "e", "E":
            var p = caret
            for _ in 0..<n { p = wordEnd(from: p, big: c == "E") }
            return Motion(pos: p, kind: .inclusive)
        case "0": return Motion(pos: ls, kind: .exclusive)
        case "^": return Motion(pos: firstNonBlank(ls), kind: .exclusive)
        case "$":
            var s = ls
            for _ in 1..<max(n, 1) {
                let e = lineEnd(s)
                if e >= u.count { break }
                s = e + 1
            }
            let e = lineEnd(s)
            if forOp { return Motion(pos: e, kind: .exclusive) }
            return Motion(pos: e > s ? prevChar(e) : s, kind: .exclusive)
        case "g":
            guard seq.count == 2, case .char(let d) = seq[1], d == "g" else { return nil }
            return Motion(pos: firstNonBlank(lineStart(lineNumber(count ?? 1))), kind: .linewise)
        case "G":
            let target = count.map { lineNumber($0) } ?? lastLineStart()
            return Motion(pos: firstNonBlank(lineStart(target)), kind: .linewise)
        case "}":
            var s = ls
            for _ in 0..<n {
                while true { // skip empty lines, then the paragraph
                    if lineEnd(s) != s { break }
                    let e = lineEnd(s)
                    if e >= u.count { return Motion(pos: u.count, kind: .exclusive) }
                    s = e + 1
                }
                var found = false
                while true {
                    let e = lineEnd(s)
                    if e >= u.count { s = u.count; break }
                    s = e + 1
                    if lineEnd(s) == s { found = true; break }
                }
                if !found { return Motion(pos: u.count, kind: .exclusive) }
            }
            return Motion(pos: s, kind: .exclusive)
        case "{":
            var s = ls
            for _ in 0..<n {
                while s > 0, lineEnd(s) == s { s = lineStart(s - 1) }
                var found = false
                while s > 0 {
                    s = lineStart(s - 1)
                    if lineEnd(s) == s { found = true; break }
                }
                if !found { return Motion(pos: 0, kind: .exclusive) }
            }
            return Motion(pos: s, kind: .exclusive)
        case "f", "F", "t", "T":
            guard seq.count == 2, case .char(let ch) = seq[1], let unit = String(ch).utf16.first else { return nil }
            lastFind = (unit, c == "f" || c == "t", c == "t" || c == "T")
            return find(unit, forward: c == "f" || c == "t", till: c == "t" || c == "T", count: n, repeating: false)
        case ";", ",":
            guard let f = lastFind else { return nil }
            return find(f.char, forward: c == ";" ? f.forward : !f.forward, till: f.till, count: n, repeating: true)
        case "%":
            return matchBracket()
        case "n", "N":
            guard let l = lastSearch else { return nil }
            highlightsOn = true
            guard let p = findMatch(from: caret, forward: c == "n" ? l.forward : !l.forward, count: n) else { return nil }
            return Motion(pos: p, kind: .exclusive)
        case "*", "#":
            guard let (word, start) = wordUnderCaret() else { return nil }
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b"
            lastSearch = (pattern, c == "*")
            highlightsOn = true
            guard let p = findMatch(from: start, forward: c == "*", count: n) else { return nil }
            return Motion(pos: p, kind: .exclusive)
        default:
            return nil
        }
    }

    private func find(_ unit: UInt16, forward: Bool, till: Bool, count: Int, repeating: Bool) -> Motion? {
        let ls = lineStart(caret), le = lineEnd(caret)
        var p = caret
        // Repeating a till-motion starts one further so it does not stick to the character it stopped before.
        var skipAdjacent = repeating && till
        for _ in 0..<count {
            var i = forward ? p + 1 : p - 1
            if skipAdjacent { i += forward ? 1 : -1; skipAdjacent = false }
            var hit: Int?
            while i >= ls && i < le {
                if u[i] == unit { hit = i; break }
                i += forward ? 1 : -1
            }
            guard let h = hit else { return nil }
            p = h
        }
        if till { p += forward ? -1 : 1 }
        return Motion(pos: p, kind: forward ? .inclusive : .exclusive)
    }

    private func matchBracket() -> Motion? {
        let le = lineEnd(caret)
        let pairs: [(UInt16, UInt16)] = [(40, 41), (91, 93), (123, 125)]
        var i = caret
        while i < le {
            for (o, c) in pairs {
                if u[i] == o {
                    var d = 0, j = i
                    while j < u.count {
                        if u[j] == o { d += 1 } else if u[j] == c { d -= 1; if d == 0 { return Motion(pos: j, kind: .inclusive) } }
                        j += 1
                    }
                    return nil
                }
                if u[i] == c {
                    var d = 0, j = i
                    while j >= 0 {
                        if u[j] == c { d += 1 } else if u[j] == o { d -= 1; if d == 0 { return Motion(pos: j, kind: .inclusive) } }
                        j -= 1
                    }
                    return nil
                }
            }
            i += 1
        }
        return nil
    }

    private func wordForward(from start: Int, big: Bool) -> Int {
        let n = u.count
        var i = start
        if i >= n { return n }
        let c = cls(u[i], big: big)
        if c != 0 { while i < n, cls(u[i], big: big) == c { i += 1 } }
        while i < n, cls(u[i], big: big) == 0 {
            // An empty line counts as a word.
            if u[i] == 10, i > start, i == 0 || u[i - 1] == 10 { return i }
            i += 1
        }
        return i
    }

    private func wordBackward(from start: Int, big: Bool) -> Int {
        if start <= 0 { return 0 }
        var i = start - 1
        while i > 0, cls(u[i], big: big) == 0 {
            if u[i] == 10, u[i - 1] == 10 { return i }
            i -= 1
        }
        if cls(u[i], big: big) == 0 { return i }
        let c = cls(u[i], big: big)
        while i > 0, cls(u[i - 1], big: big) == c { i -= 1 }
        return i
    }

    private func wordEnd(from start: Int, big: Bool) -> Int {
        let n = u.count
        var i = start + 1
        while i < n, cls(u[i], big: big) == 0 { i += 1 }
        if i >= n { return max(n - 1, 0) }
        let c = cls(u[i], big: big)
        while i + 1 < n, cls(u[i + 1], big: big) == c { i += 1 }
        return i
    }

    private func wordUnderCaret() -> (String, Int)? {
        let ls = lineStart(caret), le = lineEnd(caret)
        var i = caret
        while i < le, cls(u[i], big: false) != 1 { i += 1 }
        guard i < le else { return nil }
        var s = i, e = i
        while s > ls, cls(u[s - 1], big: false) == 1 { s -= 1 }
        while e < le, cls(u[e], big: false) == 1 { e += 1 }
        return (String(decoding: u[s..<e], as: UTF16.self), s)
    }

    // MARK: Text objects

    private func textObject(_ seq: [VimKey]) -> Span? {
        guard seq.count == 2, case .char(let kind) = seq[0], case .char(let obj) = seq[1] else { return nil }
        let inner = kind == "i"
        switch obj {
        case "w", "W":
            return wordObject(inner: inner, big: obj == "W").map { ($0.0, $0.1, false) }
        case "p":
            return paragraphObject(inner: inner)
        case "\"", "'", "`":
            return quoteObject(String(obj).utf16.first!, inner: inner).map { ($0.0, $0.1, false) }
        case "(", ")", "b": return bracketObject(40, 41, inner: inner).map { ($0.0, $0.1, false) }
        case "[", "]": return bracketObject(91, 93, inner: inner).map { ($0.0, $0.1, false) }
        case "{", "}", "B": return bracketObject(123, 125, inner: inner).map { ($0.0, $0.1, false) }
        case "<", ">": return bracketObject(60, 62, inner: inner).map { ($0.0, $0.1, false) }
        default: return nil
        }
    }

    private func wordObject(inner: Bool, big: Bool) -> (Int, Int)? {
        let ls = lineStart(caret), le = lineEnd(caret)
        guard caret < le else { return nil }
        let c = cls(u[caret], big: big)
        var s = caret, e = caret + 1
        while s > ls, cls(u[s - 1], big: big) == c { s -= 1 }
        while e < le, cls(u[e], big: big) == c { e += 1 }
        if inner { return (s, e) }
        if c == 0 {
            var e2 = e
            if e2 < le {
                let c2 = cls(u[e2], big: big)
                while e2 < le, cls(u[e2], big: big) == c2 { e2 += 1 }
            }
            return (s, e2)
        }
        var e2 = e
        while e2 < le, cls(u[e2], big: big) == 0 { e2 += 1 }
        if e2 > e { return (s, e2) }
        var s2 = s
        while s2 > ls, cls(u[s2 - 1], big: big) == 0 { s2 -= 1 }
        return (s2, e)
    }

    private func isBlankLine(_ ls: Int) -> Bool {
        var i = ls
        let e = lineEnd(ls)
        while i < e { if u[i] != 32 && u[i] != 9 { return false }; i += 1 }
        return true
    }

    private func paragraphObject(inner: Bool) -> Span? {
        let cur = lineStart(caret)
        let kind = isBlankLine(cur)
        func extendBack(_ from: Int, _ k: Bool) -> Int {
            var first = from
            while first > 0 {
                let p = lineStart(first - 1)
                if isBlankLine(p) == k { first = p } else { break }
            }
            return first
        }
        func extendForward(_ from: Int, _ k: Bool) -> Int {
            var last = from
            while true {
                let e = lineEnd(last)
                if e >= u.count { break }
                if isBlankLine(e + 1) == k { last = e + 1 } else { break }
            }
            return last
        }
        var first = extendBack(cur, kind)
        var last = extendForward(cur, kind)
        if !inner {
            let e = lineEnd(last)
            if e < u.count {
                last = extendForward(e + 1, !kind)
            } else if !kind, first > 0 {
                first = extendBack(lineStart(first - 1), true)
            }
        }
        return (first, lineEnd(last), true)
    }

    private func quoteObject(_ q: UInt16, inner: Bool) -> (Int, Int)? {
        let ls = lineStart(caret), le = lineEnd(caret)
        var marks: [Int] = []
        var i = ls
        while i < le {
            if u[i] == 92 { i += 2; continue }
            if u[i] == q { marks.append(i) }
            i += 1
        }
        var pair: (Int, Int)?
        var k = 0
        while k + 1 < marks.count {
            if caret >= marks[k] && caret <= marks[k + 1] { pair = (marks[k], marks[k + 1]); break }
            if marks[k] > caret { pair = (marks[k], marks[k + 1]); break }
            k += 2
        }
        guard let (a, b) = pair else { return nil }
        if inner { return (a + 1, b) }
        var e = b + 1
        while e < le, u[e] == 32 || u[e] == 9 { e += 1 }
        if e > b + 1 { return (a, e) }
        var s = a
        while s > ls, u[s - 1] == 32 || u[s - 1] == 9 { s -= 1 }
        return (s, b + 1)
    }

    private func bracketObject(_ open: UInt16, _ close: UInt16, inner: Bool) -> (Int, Int)? {
        var start: Int?
        if caret < u.count, u[caret] == open {
            start = caret
        } else {
            var i = caret - 1
            var depth = 0
            while i >= 0 {
                if u[i] == close { depth += 1 } else if u[i] == open {
                    if depth == 0 { start = i; break }
                    depth -= 1
                }
                i -= 1
            }
        }
        guard let s = start else { return nil }
        var end: Int?
        var j = s + 1
        var d = 0
        while j < u.count {
            if u[j] == open { d += 1 } else if u[j] == close {
                if d == 0 { end = j; break }
                d -= 1
            }
            j += 1
        }
        guard let e = end else { return nil }
        if !inner { return (s, e + 1) }
        var a = s + 1, b = e
        if a < u.count, u[a] == 10 {
            a += 1
            if b > a, isBlankPrefix(upTo: b) { b = lineStart(b) }
        }
        return (a, max(a, b))
    }

    /// Whether only blanks sit between the start of the line and `i`.
    private func isBlankPrefix(upTo i: Int) -> Bool {
        var j = lineStart(i)
        while j < i { if u[j] != 32 && u[j] != 9 { return false }; j += 1 }
        return true
    }

    // MARK: Search

    private func regex(_ pattern: String) -> NSRegularExpression? {
        let opts: NSRegularExpression.Options = pattern.contains { $0.isUppercase } ? [] : [.caseInsensitive]
        return (try? NSRegularExpression(pattern: pattern, options: opts))
            ?? (try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: pattern), options: opts))
    }

    private func matches() -> [NSRange] {
        guard let l = lastSearch, let re = regex(l.pattern), !u.isEmpty else { return [] }
        let s = text
        return re.matches(in: s, range: NSRange(location: 0, length: u.count)).map(\.range).filter { $0.length > 0 }
    }

    private func findMatch(from pos: Int, forward: Bool, count: Int) -> Int? {
        let all = matches().map(\.location)
        guard !all.isEmpty else { return nil }
        var p = pos
        for _ in 0..<max(count, 1) {
            if forward { p = all.first { $0 > p } ?? all[0] } else { p = all.last { $0 < p } ?? all[all.count - 1] }
        }
        return p
    }

    // MARK: Text helpers

    private func lineStart(_ i: Int) -> Int {
        var j = min(max(i, 0), u.count)
        while j > 0, u[j - 1] != 10 { j -= 1 }
        return j
    }

    private func lineEnd(_ i: Int) -> Int {
        var j = min(max(i, 0), u.count)
        while j < u.count, u[j] != 10 { j += 1 }
        return j
    }

    /// First non-blank of the line at `ls`; the last character for a line of only blanks.
    private func firstNonBlank(_ ls: Int) -> Int {
        let e = lineEnd(ls)
        let j = indentEnd(ls)
        return j >= e ? max(ls, e > ls ? e - 1 : ls) : j
    }

    /// The index after the leading blanks of the line at `ls`.
    private func indentEnd(_ ls: Int) -> Int {
        let e = lineEnd(ls)
        var j = ls
        while j < e, u[j] == 32 || u[j] == 9 { j += 1 }
        return j
    }

    /// Start of the 1-based line `n`, or of the last line when there are fewer.
    private func lineNumber(_ n: Int) -> Int {
        var s = 0
        for _ in 1..<max(n, 1) {
            let e = lineEnd(s)
            if e >= u.count { break }
            if e + 1 >= u.count, u[e] == 10 { break }
            s = e + 1
        }
        return s
    }

    private func lastLineStart() -> Int {
        if u.last == 10 { return lineStart(u.count - 1) }
        return lineStart(u.count)
    }

    private func prevChar(_ i: Int) -> Int {
        guard i > 0 else { return 0 }
        if i >= 2, (0xDC00...0xDFFF).contains(u[i - 1]), (0xD800...0xDBFF).contains(u[i - 2]) { return i - 2 }
        return i - 1
    }

    private func nextChar(_ i: Int) -> Int {
        guard i < u.count else { return u.count }
        if i + 1 < u.count, (0xD800...0xDBFF).contains(u[i]), (0xDC00...0xDFFF).contains(u[i + 1]) { return i + 2 }
        return i + 1
    }

    /// 0 blank, 1 word, 2 punctuation. With `big` everything that is not blank is one class.
    private func cls(_ c: UInt16, big: Bool) -> Int {
        if c == 32 || c == 9 || c == 10 || c == 13 { return 0 }
        if big { return 1 }
        if c == 95 || (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c >= 128 { return 1 }
        return 2
    }

    /// Normal mode keeps the caret on a character, never after the last one of a line.
    private func clampIfNeeded() {
        guard mode != .insert else { return }
        caret = min(max(caret, 0), u.count)
        anchor = min(max(anchor, 0), u.count)
        clamp()
    }

    private func clamp() {
        let ls = lineStart(caret), le = lineEnd(caret)
        if caret >= le, le > ls { caret = prevChar(le) }
    }
}
