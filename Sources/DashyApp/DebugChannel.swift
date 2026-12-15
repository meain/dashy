import AppKit
import DashyCore
import WebKit

/// The in-app debug channel behind `dashy-cli debug ...`: screenshots and synthetic input for the Dashy Debug
/// instance, done from inside the process, so neither Screen Recording nor Accessibility is needed (both are
/// reset on every rebuild of an unsigned debug app). `ControlService.attach(debug:)` only accepts it in a debug
/// instance; the primary never runs this code.
///
/// Coordinates are points from the window's top-left, the same as in a screenshot (the frame view, so the
/// custom title bar is included). Events are real `NSEvent`s sent through `NSApp.sendEvent`, so SwiftUI hit
/// testing, text fields, the main menu's key equivalents and `KeyRouter`'s monitor all see them.
@MainActor
enum DebugChannel {
    static func handle(model: AppModel, cmd: String, args: JSONValue) async throws -> JSONValue {
        switch cmd {
        case "debug.windows":
            return .array(NSApp.windows.filter { isReal($0) }.map { w in
                let size = frameView(w)?.bounds.size ?? .zero
                return ["name": .string(name(of: w)), "title": .string(w.title), "key": .bool(w.isKeyWindow),
                        "visible": .bool(w.isVisible), "width": .int(Int(size.width)), "height": .int(Int(size.height))]
            })
        case "debug.resize":
            let w = try window(args, model: model)
            let width = args["width"]?.doubleValue ?? w.frame.width, height = args["height"]?.doubleValue ?? w.frame.height
            var f = w.frame
            f.origin.y += f.height - height
            f.size = NSSize(width: width, height: height)
            w.setFrame(f, display: true)
            let size = frameView(w)?.bounds.size ?? .zero
            return ["width": .int(Int(size.width)), "height": .int(Int(size.height))]
        case "debug.shot":
            let w = try window(args, model: model)
            guard let out = args["out"]?.stringValue, !out.isEmpty else { throw ControlError("Missing \"out\"") }
            let (png, px) = try render(w)
            try png.write(to: URL(fileURLWithPath: out))
            return ["path": .string(out), "width": .int(Int(px.width)), "height": .int(Int(px.height)), "title": .string(w.title)]
        case "debug.click":
            let w = try window(args, model: model)
            guard let x = args["x"]?.doubleValue, let y = args["y"]?.doubleValue else { throw ControlError("Missing \"x\" or \"y\"") }
            let hit = try await click(w, x: x, y: y)
            return ["title": .string(w.title), "hit": .string(hit)]
        case "debug.type":
            let w = try window(args, model: model)
            guard let text = args["text"]?.stringValue else { throw ControlError("Missing \"text\"") }
            prepare(w)
            let target = describe(w.firstResponder)
            // The debug app usually isn't the active one, and then AppKit doesn't run key events through the text
            // input system, so typed characters vanish. A text view gets the text inserted directly (the same call
            // the input system makes); newlines and anything else still go as key events.
            for ch in text {
                if ch != "\n", ch != "\t", let tv = w.firstResponder as? NSTextView {
                    tv.insertText(String(ch), replacementRange: tv.selectedRange())
                } else {
                    send(key: Key(char: ch), to: w)
                }
                await settle(0.01)
            }
            await settle(0.15)
            return ["chars": .int(text.count), "target": .string(target)]
        case "debug.text":
            // What the focused text field holds: proves typing landed (a shot can't show a field the app didn't redraw).
            let w = try window(args, model: model)
            let r = w.firstResponder
            return ["target": .string(describe(r)), "text": .string((r as? NSTextView)?.string ?? "")]
        case "debug.web":
            // Runs JavaScript in the window's first web view, in the world the Files tab's comment script lives in (so a
            // test can select text there: synthetic clicks and keys don't reach a web view in a background app).
            let w = try window(args, model: model)
            guard let js = args["js"]?.stringValue, !js.isEmpty else { throw ControlError("Missing \"js\"") }
            guard let root = w.contentView, let web = firstWebView(in: root) else { throw ControlError("No web view in this window") }
            let result: String = try await withCheckedThrowingContinuation { c in
                web.evaluateJavaScript(js, in: nil, in: .defaultClient) { r in
                    switch r { case .success(let v): c.resume(returning: "\(v)"); case .failure(let e): c.resume(throwing: e) }
                }
            }
            await settle(0.6)
            return ["result": .string(result)]
        case "debug.btw":
            // Opens the /btw card over an agent and asks (the same call the composer's /btw makes), so a test can
            // reach the card without typing. Without a question it only opens the card.
            let a = try agent(args, model: model)
            model.store.selectedId = a.id
            model.askSideQuestion(a, args["question"]?.stringValue ?? "")
            return ["agent": .string(a.title), "open": .bool(model.sideChats[a.id] != nil)]
        case "debug.sidechat":
            // The open side chat's state: the mode its fork runs in against the agent's own, a pending approval, tool rows.
            let a = try agent(args, model: model)
            guard let c = model.sideChats[a.id] else { return ["open": .bool(false), "agentMode": .string(a.currentModeId ?? "")] }
            // `answer` is "allow" or "deny": picks the pending ask's allow-once / reject-once option, like the card's buttons.
            if let want = args["answer"]?.stringValue, let r = c.pendingAsk {
                let kind: PermissionOption.Kind = want == "allow" ? .allowOnce : .rejectOnce
                guard let o = r.options.first(where: { $0.kind == kind }) else { throw ControlError("The ask has no \(want) option") }
                c.answerAsk(optionId: o.optionId)
            }
            var ask: JSONValue = .null
            if let r = c.pendingAsk {
                ask = ["tool": .string(r.toolCall.title ?? ""), "command": .string(r.toolCall.rawInput?["command"]?.stringValue ?? ""),
                       "options": .array(r.options.map { .string($0.name) })]
            }
            return ["open": .bool(true), "agentMode": .string(a.currentModeId ?? ""), "forkMode": .string(c.forkMode ?? ""),
                    "forking": .bool(c.isForking), "answering": .bool(c.isAnswering), "pendingAsk": ask,
                    "turns": .array(c.turns.map { t in
                        ["question": .string(t.question), "answer": .string(t.answer), "error": t.error.map { .string($0) } ?? .null,
                         "tools": .array(t.tools.map { .string("\($0.title) \($0.subject)") })]
                    })]
        case "debug.ax":
            // The window's accessibility elements (role, label, help), to find what `debug press` can reach.
            let w = try window(args, model: model)
            guard let root = w.contentView else { throw ControlError("The window has no content view") }
            var rows: [JSONValue] = []
            collect(root as AXNode, depth: 0, into: &rows, limit: 400)
            return .array(rows)
        case "debug.press":
            // Presses the accessibility button under a point (X Y as in a shot): synthetic clicks don't trigger
            // SwiftUI buttons while the app is in the background, but an accessibility press does.
            let w = try window(args, model: model)
            guard let x = args["x"]?.doubleValue, let y = args["y"]?.doubleValue, let root = w.contentView,
                  let frame = frameView(w) else { throw ControlError("Missing \"x\" or \"y\"") }
            let screen = w.convertPoint(toScreen: NSPoint(x: x, y: frame.bounds.height - y))
            guard let hit = findButton(root as AXNode, at: screen, depth: 0) else { throw ControlError("No accessibility button at (\(x), \(y))") }
            let ok = hit.accessibilityPerformPress()
            await settle(0.4)
            return ["pressed": .bool(ok), "label": .string(texts(hit).joined(separator: " | "))]
        case "debug.select":
            // Shows an agent in the pane (a click on its card needs the filter and scroll state to line up).
            let a = try agent(args, model: model)
            model.store.selectedId = a.id
            model.composerFocusToken += 1
            await settle(0.3)
            return ["agent": .string(a.title)]
        case "debug.mods":
            // Pretends ⌥ and/or ⌘ is held (a real flagsChanged can't be synthesized into a background app), so the
            // composer's clock and bolt icons can be looked at. No flags clears both.
            let held = Set((args["keys"]?.stringValue ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            HeldModifiers.shared.option = held.contains("option") || held.contains("alt")
            HeldModifiers.shared.command = held.contains("command") || held.contains("cmd")
            await settle(0.3)
            return ["option": .bool(HeldModifiers.shared.option), "command": .bool(HeldModifiers.shared.command)]
        case "debug.composer":
            // What the agent's composer holds without looking at pixels: the draft, attachments and whether a turn runs.
            let a = try agent(args, model: model)
            return ["agent": .string(a.title), "draft": .string(model.drafts[a.id] ?? ""), "working": .bool(a.isWorking),
                    "attachments": .int(model.attachments[a.id]?.count ?? 0), "queuedAfterFree": .bool(a.record.afterFree != nil)]
        case "debug.filepopup":
            // Opens the file viewer popup on a file of the agent's repository (what a path link in the chat does).
            let a = try agent(args, model: model)
            guard let path = args["path"]?.stringValue, !path.isEmpty else { throw ControlError("Missing \"path\"") }
            model.store.selectedId = a.id
            model.openFilePopup(agent: a, absolutePath: path)
            await settle(1.0)
            return ["open": .bool(model.filePopupState != nil), "file": .string(model.filePopupState?.selectedRepoFile ?? "")]
        case "debug.fill":
            // Appends N fixture turns (prompt plus a reply of varying height: short, lists, code, long prose) to an
            // agent, so a long transcript can be scrolled without paying for a real conversation.
            let a = try agent(args, model: model)
            let n = max(1, args["count"]?.intValue ?? 100)
            let start = a.entries.count
            // `stream` adds only replies, to the current turn, like a working agent: the turn number doesn't change, so
            // the chat doesn't jump to the bottom the way it does when a message is sent.
            let stream = args["stream"]?.boolValue == true
            for i in 0..<n {
                if stream { a.appendFixtureReply(updates: fillReply(i)) }
                else { a.appendFixtureTurn(prompt: "Question \(start + i): how does part \(i) work?", updates: fillReply(i)) }
            }
            model.store.selectedId = a.id
            await settle(0.5)
            return ["agent": .string(a.title), "entries": .int(a.entries.count)]
        case "debug.scroll":
            // Scrolls the transcript like a user: `by` moves the offset by `dy` points in `steps` steps (`delay`
            // seconds apart, so the app lays out and loads earlier entries in between); `to` goes to an offset, `edge`
            // to "top" or "bottom". Returns the offset, content height and viewport after every step, which is
            // how a jump shows up: an offset that moves by far more than the step.
            let w = try window(args, model: model)
            guard let sv = chatScrollView(in: w) else { throw ControlError("No transcript scroll view in this window (select an agent first)") }
            let clip = sv.contentView
            func metrics() -> JSONValue {
                let doc = sv.documentView?.frame.height ?? 0
                return ["offset": .double(Double(clip.bounds.origin.y)), "height": .double(Double(doc)), "viewport": .double(Double(clip.bounds.height))]
            }
            func go(_ y: CGFloat) {
                let maxY = max(0, (sv.documentView?.frame.height ?? 0) - clip.bounds.height)
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, y), maxY)))
                sv.reflectScrolledClipView(clip)
            }
            var trace: [JSONValue] = [metrics()]
            let delay = args["delay"]?.doubleValue ?? 0.1
            if let edge = args["edge"]?.stringValue {
                go(edge == "top" ? 0 : .greatestFiniteMagnitude)
                await settle(max(delay, 0.5))
                trace.append(metrics())
            } else if let y = args["to"]?.doubleValue {
                go(CGFloat(y))
                await settle(max(delay, 0.5))
                trace.append(metrics())
            } else {
                let dy = args["dy"]?.doubleValue ?? -100
                for _ in 0..<max(1, args["steps"]?.intValue ?? 1) {
                    go(clip.bounds.origin.y + CGFloat(dy))
                    await settle(delay)
                    trace.append(metrics())
                }
            }
            return .array(trace)
        case "debug.wheelover":
            // A vertical wheel event with the pointer over the first nested scroll view on screen (a code block or
            // table scrolls sideways on its own): the chat must still scroll. Reports whether the event was routed
            // to the chat and how far the offset moved.
            let w = try window(args, model: model)
            guard let sv = chatScrollView(in: w), let table = sv.documentView as? NSTableView,
                  let coordinator = table.delegate as? TranscriptTable.Coordinator else { throw ControlError("No transcript table in this window") }
            var inner: NSScrollView?
            func walk(_ v: NSView) {
                if inner != nil { return }
                if let s = v as? NSScrollView, s !== sv, s.window != nil {
                    let r = s.convert(s.bounds, to: sv.contentView)
                    if sv.contentView.bounds.contains(CGPoint(x: r.midX, y: r.midY)) { inner = s; return }
                }
                v.subviews.forEach(walk)
            }
            walk(table)
            guard let target = inner else { throw ControlError("No nested scroll view on screen; scroll to a code block first") }
            let center = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let dy = args["dy"]?.doubleValue ?? 60
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(dy), wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { throw ControlError("Could not build the event") }
            let before = sv.contentView.bounds.origin.y
            let routed = coordinator.route(event, at: center)
            await settle(0.3)
            return ["routed": .bool(routed), "before": .double(Double(before)), "after": .double(Double(sv.contentView.bounds.origin.y)),
                    "innerHeight": .double(Double(target.documentView?.frame.height ?? 0)),
                    "innerViewport": .double(Double(target.contentView.bounds.height))]
        case "debug.flick":
            // A trackpad gesture: `frames` scroll-wheel events (phase began/changed/ended) of `dy` points each at 60 Hz,
            // then momentum events that decay, delivered to the transcript's scroll view as real `NSEvent`s with
            // continuous-scroll phases. Positive dy scrolls up (towards older messages), like a swipe down.
            // Returns the offset and height every frame, so a jump shows as an offset that moves by far more than dy.
            let w = try window(args, model: model)
            guard let sv = chatScrollView(in: w) else { throw ControlError("No transcript scroll view in this window (select an agent first)") }
            let dy = args["dy"]?.doubleValue ?? 20
            let frames = max(1, args["frames"]?.intValue ?? 20)
            let momentum = max(0, args["momentum"]?.intValue ?? 40)
            var trace: [JSONValue] = []
            // Frame by frame, the row that was at the top edge in the previous sample, by its distance from the top edge.
            // With the content anchored it moves by exactly the scroll delta, however rows above it get measured or
            // load; rows far below the viewport may change height unseen, so they are not tracked.
            let tbl = sv.documentView as? NSTableView
            var tracked = tbl.map { $0.row(at: NSPoint(x: 0, y: sv.contentView.bounds.minY + 1)) } ?? -1
            func dist(_ row: Int) -> Double { tbl.map { Double($0.rect(ofRow: row).minY - sv.contentView.bounds.minY) } ?? 0 }
            var lastDist = tracked >= 0 ? dist(tracked) : 0
            func sample(_ phase: String) {
                var step = 0.0, d = 0.0
                if let tbl, tracked >= 0 {
                    d = dist(tracked)
                    step = d - lastDist
                    tracked = tbl.row(at: NSPoint(x: 0, y: sv.contentView.bounds.minY + 1))
                    lastDist = tracked >= 0 ? dist(tracked) : 0
                }
                trace.append(["phase": .string(phase), "offset": .double(Double(sv.contentView.bounds.origin.y)),
                              "height": .double(Double(sv.documentView?.frame.height ?? 0)), "ref": .double(d), "refstep": .double(step)])
            }
            func wheel(_ delta: Double, scroll: Int64, momentum m: Int64) {
                // A stock NSScrollView ignores a synthetic wheel event, so the drag phase moves the clip view by the
                // delta itself, the way the real event would (not flagged as programmatic by the app).
                guard scroll == 1 || scroll == 2, delta != 0 else { return }
                let clip = sv.contentView
                let maxY = max(0, (sv.documentView?.frame.height ?? 0) - clip.bounds.height)
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, clip.bounds.origin.y - CGFloat(delta)), maxY)))
                sv.reflectScrolledClipView(clip)
            }
            sample("start")
            for i in 0..<frames {
                wheel(dy, scroll: i == 0 ? 1 : 2, momentum: 0)
                await settle(1.0 / 60)
                sample("drag")
            }
            wheel(0, scroll: 4, momentum: 0)
            var v = dy
            for i in 0..<momentum {
                v *= 0.94
                wheel(v, scroll: 0, momentum: i == 0 ? 1 : 2)
                await settle(1.0 / 60)
                sample("momentum")
            }
            wheel(0, scroll: 0, momentum: 3)
            await settle(0.6)
            sample("end")
            return .array(trace)
        case "debug.key":
            let w = try window(args, model: model)
            guard let spec = args["key"]?.stringValue else { throw ControlError("Missing \"key\"") }
            let key = try Key(spec: spec)
            prepare(w)
            send(key: key, to: w)
            await settle(0.3)
            return ["title": .string(w.title), "target": .string(describe(w.firstResponder))]
        default:
            throw ControlError("Unknown debug command \"\(cmd)\"")
        }
    }

    /// The transcript's scroll view: the one with the tallest content in the window (the chat, not the composer or a card).
    private static func chatScrollView(in w: NSWindow) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, let d = s.documentView, d.frame.height > (best?.documentView?.frame.height ?? 0), s.bounds.width > 300 { best = s }
            v.subviews.forEach(walk)
        }
        if let root = w.contentView { walk(root) }
        return best
    }

    /// A reply for `debug fill`: cycles through short text, a list, a code block and long prose so rows differ in height.
    static func fillReply(_ i: Int) -> [SessionUpdate] {
        let long = (0..<(4 + i % 5)).map { "Paragraph \($0) about part \(i): the handler reads the request, checks the token, and hands it on to the next stage of the pipeline." }.joined(separator: "\n\n")
        let body: String
        // Every seventh reply embeds an image that loads after the row is laid out (it grows from a one-line placeholder),
        // when /tmp/debug-fill.png exists: the late height change a real transcript has with images and file previews.
        if i % 7 == 3, FileManager.default.fileExists(atPath: "/tmp/debug-fill.png") {
            return [Fixtures.text("agent_message_chunk", "Screenshot for part \(i):\n\n![shot](/tmp/debug-fill.png)\n\nDone.")]
        }
        switch i % 4 {
        case 0: body = "Short answer for part \(i)."
        case 1: body = "Steps:\n\n" + (1...(3 + i % 4)).map { "- step \($0) of part \(i)" }.joined(separator: "\n")
        case 2: body = "Here is the code:\n\n```swift\n" + (0..<(5 + i % 12)).map { "let value\($0) = compute(part: \(i), index: \($0))" }.joined(separator: "\n") + "\nlet wide = [" + (0..<40).map { "\"item\($0)\"" }.joined(separator: ", ") + "]\n```\n\nThat is all."
        default: body = long
        }
        var out: [SessionUpdate] = []
        if i % 3 == 0 { out.append(Fixtures.text("agent_thought_chunk", "Thinking about part \(i): " + String(repeating: "weighing the options. ", count: 4 + i % 9))) }
        if i % 5 == 1 {
            let log = (0..<(8 + i % 30)).map { "line \($0) of output for part \(i)" }.joined(separator: "\n")
            out.append(Fixtures.tool("fill-\(i)", "Run tests for part \(i)", kind: .execute, command: "go test ./part\(i)/...", toolName: "Bash", output: log, exit: 0))
        }
        out.append(Fixtures.text("agent_message_chunk", body))
        return out
    }

    private typealias AXNode = NSObject & NSAccessibilityProtocol

    private static func texts(_ e: AXNode) -> [String] {
        [e.accessibilityLabel(), e.accessibilityHelp(), e.accessibilityTitle(), (e as? NSControl)?.stringValue].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func children(_ e: AXNode) -> [AXNode] {
        var out: [AXNode] = []
        if let kids = e.accessibilityChildren() { out += kids.compactMap { $0 as? AXNode } }
        if let v = e as? NSView { out += v.subviews.map { $0 as AXNode } }
        return out
    }

    private static func collect(_ e: AXNode, depth: Int, into rows: inout [JSONValue], limit: Int) {
        guard rows.count < limit, depth < 40 else { return }
        let t = texts(e)
        if !t.isEmpty || e.accessibilityRole() == .button {
            let f = e.accessibilityFrame()
            rows.append(["role": .string(e.accessibilityRole()?.rawValue ?? ""), "text": .string(t.joined(separator: " | ")), "depth": .int(depth), "frame": .string("\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")])
        }
        for c in children(e) { collect(c, depth: depth + 1, into: &rows, limit: limit) }
    }

    /// The smallest accessibility button whose frame (screen coordinates) holds the point.
    private static func findButton(_ e: AXNode, at p: NSPoint, depth: Int) -> AXNode? {
        guard depth < 40 else { return nil }
        for c in children(e) { if let h = findButton(c, at: p, depth: depth + 1) { return h } }
        if e.accessibilityRole() == .button, e.accessibilityFrame().contains(p) { return e }
        return nil
    }

    private static func agent(_ args: JSONValue, model: AppModel) throws -> AgentSession {
        guard let ref = args["agent"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing agent") }
        let roots = model.store.agents.filter { !$0.isSubagent }
        let lower = ref.lowercased()
        if let a = roots.first(where: { $0.id.uuidString.lowercased().hasPrefix(lower) && lower.count >= 4 }) ?? roots.first(where: { $0.title.lowercased() == lower })
            ?? roots.first(where: { $0.title.lowercased().contains(lower) }) { return a }
        throw ControlError("No agent matches \"\(ref)\"")
    }

    /// Elements in the accessibility tree that are buttons whose label (or title) contains `label`.
    // MARK: Windows

    private static func isReal(_ w: NSWindow) -> Bool {
        w.isVisible && frameView(w) != nil && !(w is OffscreenWindow) && w.frame.width > 40
    }

    private static func frameView(_ w: NSWindow) -> NSView? { w.contentView?.superview ?? w.contentView }

    /// A short name for `--window`: the SwiftUI scene id ("main", "chat", "settings", ...), the menu bar picker as "menubar",
    /// an open popover as "popover".
    private static func name(of w: NSWindow) -> String {
        if w is NSPanel, w.level == .popUpMenu { return "menubar" }
        // An open SwiftUI popover is a borderless window of AppKit's own (`_NSPopoverWindow`).
        if String(describing: type(of: w)).contains("Popover") { return "popover" }
        let id = w.identifier?.rawValue.lowercased() ?? ""
        if id.contains("main") || (id.isEmpty && w.title == "Dashy") { return "main" }
        for known in ["chat", "terminal", "note", "widget", "board", "settings"] where id.contains(known) { return known }
        return id.isEmpty ? (w.title.isEmpty ? "untitled" : w.title.lowercased()) : id
    }

    private static func window(_ args: JSONValue, model: AppModel) throws -> NSWindow {
        let want = (args["window"]?.stringValue ?? "main").lowercased()
        let all = NSApp.windows.filter { isReal($0) }
        func find(_ n: String) -> NSWindow? { all.first { name(of: $0) == n } ?? all.first { name(of: $0).contains(n) || $0.title.lowercased().contains(n) } }
        switch want {
        case "quick":
            // The quick-agent panel is an overlay of the main window (⌘K with no match), not a window of its own.
            guard model.quickStartOpen, let w = find("main") else {
                throw ControlError("The quick-agent panel isn't open. Open it first, e.g. `dashy-cli debug key cmd+k`, then type something that matches no agent.")
            }
            return w
        case "sheet":
            // A sheet of the main window (the file popup, the New Agent sheet).
            guard let w = all.first(where: { $0.sheetParent != nil }) else { throw ControlError("No sheet is open.") }
            return w
        case "review":
            guard model.reviewOpen, let w = find("main") else {
                throw ControlError("Review isn't open in the main window. Open one from an agent card first (the agent's Review button, or its palette entry).")
            }
            return w
        default:
            guard let w = find(want) else {
                let open = all.map { name(of: $0) }.joined(separator: ", ")
                throw ControlError("No open window matches \"\(want)\" (open: \(open.isEmpty ? "none" : open)). Try `dashy-cli debug windows`.")
            }
            return w
        }
    }

    // MARK: Screenshot

    private static func render(_ w: NSWindow) throws -> (Data, NSSize) {
        guard let view = frameView(w) else { throw ControlError("The window has no content view") }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ControlError("Couldn't allocate a bitmap for the window") }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw ControlError("PNG encoding failed") }
        return (png, NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
    }

    // MARK: Input

    private static func firstWebView(in v: NSView) -> WKWebView? {
        if let w = v as? WKWebView { return w }
        for s in v.subviews { if let w = firstWebView(in: s) { return w } }
        return nil
    }

    private static func settle(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Make the window key without activating the app or raising it above the user's windows.
    private static func prepare(_ w: NSWindow) {
        if !w.isKeyWindow { w.makeKey() }
    }

    private static func describe(_ r: NSResponder?) -> String {
        guard let r else { return "none" }
        // SwiftUI's generic names run to hundreds of characters; the type before the first "<" is what matters.
        return String(String(describing: type(of: r)).prefix { $0 != "<" })
    }

    private static var eventNumber = 1000

    private static func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ w: NSWindow, clicks: Int) -> NSEvent? {
        eventNumber += 1
        return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, eventNumber: eventNumber, clickCount: clicks,
                                  pressure: type == .leftMouseUp ? 0 : 1)
    }

    private static func click(_ w: NSWindow, x: Double, y: Double) async throws -> String {
        guard let frame = frameView(w) else { throw ControlError("The window has no content view") }
        guard x >= 0, y >= 0, x <= frame.bounds.width, y <= frame.bounds.height else {
            throw ControlError("(\(x), \(y)) is outside the window (\(Int(frame.bounds.width))x\(Int(frame.bounds.height)) points)")
        }
        // Window base coordinates have the origin at the bottom-left.
        let p = NSPoint(x: x, y: frame.bounds.height - y)
        let hit = frame.hitTest(frame.convert(p, from: nil)).map { describe($0) } ?? "nothing"
        prepare(w)
        guard let down = mouse(.leftMouseDown, p, w, clicks: 1), let up = mouse(.leftMouseUp, p, w, clicks: 1) else {
            throw ControlError("Couldn't create the mouse events")
        }
        // SwiftUI buttons only react once the pointer has been seen over them: move there first, then press.
        // A few moves in, so hover-aware buttons (IconButton's onHover) see the pointer arrive before the press.
        for d in [-24.0, -12.0, -4.0, 0.0] {
            if let move = mouse(.mouseMoved, NSPoint(x: p.x + d, y: p.y + d / 2), w, clicks: 0) {
                w.sendEvent(move)
                NSApp.sendEvent(move)
            }
            await settle(0.05)
        }
        await settle(0.15)
        NSApp.sendEvent(down)
        await settle(0.15)
        NSApp.sendEvent(up)
        await settle(0.3)
        return hit
    }

    struct Key {
        var code: UInt16 = 0
        var chars = ""
        var plain = ""
        var flags: NSEvent.ModifierFlags = []

        /// One character of typed text.
        init(char: Character) {
            let s = String(char)
            chars = s
            plain = s.lowercased()
            if s != plain { flags.insert(.shift) }
            switch char {
            case "\n": code = 36; chars = "\r"; plain = "\r"
            case "\t": code = 48
            default: code = Self.codes[plain] ?? 0
            }
        }

        /// "cmd+shift+p", "escape", "return", "ctrl+c", "alt+left".
        init(spec: String) throws {
            var parts = spec.lowercased().components(separatedBy: "+")
            // "cmd++" is the plus key.
            if parts.count > 1, parts.last == "" { parts.removeLast(); parts[parts.count - 1] = "+" }
            guard let key = parts.last, !key.isEmpty else { throw ControlError("Empty key") }
            for m in parts.dropLast() {
                switch m {
                case "cmd", "command", "meta", "super": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "ctrl", "control": flags.insert(.control)
                case "alt", "opt", "option": flags.insert(.option)
                default: throw ControlError("Unknown modifier \"\(m)\" in \"\(spec)\" (cmd, shift, ctrl, alt)")
                }
            }
            if let s = Self.named[key] {
                code = s.code
                chars = s.chars
                plain = s.chars
                if s.arrow { flags.formUnion([.function, .numericPad]) }
            } else if key.count == 1 {
                code = Self.codes[key] ?? 0
                plain = key
                // ⇧ shows in the characters of a letter; ⌘ and ⌃ keep it lower case, as AppKit reports them.
                let shifted = flags.contains(.shift) && key.first!.isLetter
                chars = shifted && !flags.contains(.command) && !flags.contains(.control) ? key.uppercased() : key
            } else {
                throw ControlError("Unknown key \"\(key)\" in \"\(spec)\". Use a single character or one of: \(Self.named.keys.sorted().joined(separator: ", "))")
            }
        }

        static let named: [String: (code: UInt16, chars: String, arrow: Bool)] = [
            "return": (36, "\r", false), "enter": (36, "\r", false), "tab": (48, "\t", false), "space": (49, " ", false),
            "delete": (51, "\u{7f}", false), "backspace": (51, "\u{7f}", false), "escape": (53, "\u{1b}", false), "esc": (53, "\u{1b}", false),
            "left": (123, "\u{F702}", true), "right": (124, "\u{F703}", true), "down": (125, "\u{F701}", true), "up": (126, "\u{F700}", true),
        ]

        /// US ANSI virtual key codes.
        static let codes: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
            "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
            "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
            "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
        ]
    }

    private static func send(key: Key, to w: NSWindow) {
        KeyRouter.debugTarget = w
        defer { KeyRouter.debugTarget = nil }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: key.flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           characters: key.chars, charactersIgnoringModifiers: key.plain, isARepeat: false, keyCode: key.code)
            else { continue }
            NSApp.sendEvent(e)
        }
    }
}
