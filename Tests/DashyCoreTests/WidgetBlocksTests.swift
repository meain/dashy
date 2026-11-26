import Foundation
import Testing
@testable import DashyCore

@MainActor
private func makeStore() -> (AgentStore, AgentSession, ControlHandler, JSONValue) {
    let store = AgentStore(persistence: nil)
    let s = AgentSession(record: AgentRecord(title: "One", cwd: "/tmp", projectPath: "/tmp"))
    store.load(fixtures: [s])
    return (store, s, ControlHandler(store: store), ["agent": .string(s.id.uuidString)])
}

@Suite(.serialized) @MainActor struct WidgetBlocksTests {
    @Test func newBlockTypesParse() throws {
        let blocks: [JSONValue] = [
            ["type": "stats", "items": [["text": "Firing", "value": 2, "tone": "error"], ["label": "EARN", "value": "1"]]],
            ["type": "steps", "items": [["text": "dev", "state": "done"], ["text": "prod", "state": "held", "note": "needs OK"]]],
            ["type": "callout", "text": "Promote?", "tone": "warn", "buttons": [["label": "Go", "action": "promote", "primary": true]]],
            ["type": "kv", "items": [["key": "Env", "value": "dev"]]],
            ["type": "compare", "columns": ["Test", "Before", "After"], "rows": [["A", "fail", "pass"]]],
            ["type": "chips", "items": ["prod", "eu"]],
            ["type": "log", "lines": ["a", "b"], "max": 99],
            ["type": "metric", "label": "e2e", "value": "4", "since": "2026-11-06T12:20:00+05:30", "trend": [3, 3, 4]],
        ]
        let parsed = try blocks.map(WidgetBlock.parse)
        #expect(parsed[0].items?[0].value == "2" && parsed[0].items?[1].text == "EARN")
        #expect(parsed[1].items?[1].state == "held")
        #expect(parsed[2].buttons?.first?.primary == true)
        #expect(parsed[3].items?.first?.text == "Env")
        #expect(parsed[6].max == 50)
        #expect(parsed[7].trend == [3, 3, 4] && parsed[7].since != nil)
    }

    @Test func invalidNewInputIsRefused() {
        let bad: [JSONValue] = [
            ["type": "kv", "items": [["text": "Env"]]],
            ["type": "compare", "columns": ["Test"]],
            ["type": "log", "lines": []],
            ["type": "metric", "value": "1", "since": "yesterday"],
            ["type": "metric", "value": "1", "trend": ["x"]],
            ["type": "buttons", "buttons": [["label": "x", "action": "a", "copy": "b"]]],
            ["type": "buttons", "buttons": [["label": "x", "open": "file:///etc/passwd"]]],
            ["type": "buttons", "buttons": [["label": "x", "action": "a", "markdown": true]]],
            ["type": "stats", "items": [["text": "a", "tone": "purple"]]],
        ]
        for b in bad { #expect(throws: ControlError.self) { _ = try WidgetBlock.parse(b) } }
    }

    @Test func buttonsDoOneThing() throws {
        let b = try WidgetBlock.parse(["type": "buttons", "buttons": [
            ["label": "Open", "open": "https://example.com"], ["label": "Copy", "copy": "kubectl get pods"],
            ["label": "Delete", "action": "delete it", "confirm": true],
        ]])
        #expect(b.buttons?.map(\.open) == ["https://example.com", nil, nil])
        #expect(b.buttons?[1].copy == "kubectl get pods")
        #expect(b.buttons?[2].confirm == true)
    }

    @Test func markdownFlagMarksACopyButton() throws {
        let b = try WidgetBlock.parse(["type": "buttons", "buttons": [
            ["label": "Rich", "copy": "**hi**", "markdown": true], ["label": "Plain", "copy": "**hi**"],
        ]])
        #expect(b.buttons?.map(\.markdown) == [true, nil])
    }

    @Test func patchByIdInsertRemoveAndRows() async throws {
        let (_, s, h, me) = makeStore()
        let blocks: JSONValue = [
            ["type": "progress", "id": "p", "value": 0.2],
            ["type": "table", "id": "t", "columns": ["Step", "State"], "rows": [["dev", "run"]]],
            ["type": "log", "id": "l", "lines": ["one"]],
        ]
        _ = try await h.handle("widget.set", me.setting("id", "w").setting("blocks", blocks))
        func patch(_ edits: JSONValue) async throws { _ = try await h.handle("widget.patch", me.setting("id", "w").setting("blocks", edits)) }
        func w() -> AgentWidget { s.record.widgets![0] }

        try await patch([["id": "p", "block": ["type": "progress", "value": 0.8]]])
        #expect(w().blocks[0].fraction == 0.8 && w().blocks[0].id == "p")   // the id survives a replace without one

        try await patch([["id": "t", "add_rows": [["prod", "held"]]], ["id": "t", "update_row": ["match": "dev", "row": ["dev", "done"]]]])
        #expect(w().blocks[1].rows == [["dev", "done"], ["prod", "held"]])
        try await patch([["id": "t", "update_row": ["match": "qa", "row": ["qa", "todo"]]]])
        #expect(w().blocks[1].rows?.count == 3)

        try await patch([["id": "l", "add_lines": ["two", "three"]]])
        #expect(w().blocks[2].lines == ["one", "two", "three"])

        try await patch([["index": 0, "insert": true, "block": ["type": "markdown", "text": "top"]]])
        #expect(w().blocks.count == 4 && w().blocks[0].type == "markdown")
        try await patch([["id": "l", "remove": true]])
        #expect(w().blocks.count == 3)

        await #expect(throws: ControlError.self) { try await patch([["id": "nope", "remove": true]]) }
        await #expect(throws: ControlError.self) { try await patch([["id": "p", "add_rows": [["x"]]]]) }
        await #expect(throws: ControlError.self) { try await patch([["index": 0, "insert": true, "block": ["type": "markdown", "text": "x", "id": "p"]]]) }
        // A failed patch leaves the widget as it was.
        #expect(w().blocks.count == 3)
    }

    @Test func logKeepsTheTail() throws {
        var w = try AgentWidget.parse(id: "w", title: nil, blocks: [["type": "log", "lines": ["0"]]])
        var edit = WidgetEdit()
        edit.index = 0
        edit.addLines = (1...(WidgetLimits.logLines + 20)).map(String.init)
        try w.apply(edit)
        #expect(w.blocks[0].lines?.count == WidgetLimits.logLines)
        #expect(w.blocks[0].lines?.last == String(WidgetLimits.logLines + 20))
    }

    @Test func lintFlagsWideTablesAndLongCells() async throws {
        let (_, _, h, me) = makeStore()
        let r = try await h.handle("widget.set", me.setting("id", "w").setting("blocks", [
            ["type": "table", "columns": ["a", "b", "c", "d"], "rows": [["short", "a cell that is far too long", "x", "y"]]],
            ["type": "markdown", "text": "ok"], ["type": "markdown", "text": "ok"], ["type": "markdown", "text": "ok"], ["type": "markdown", "text": "ok"],
        ]))
        let warnings = r["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(warnings.count == 3)
        #expect(warnings.contains { $0.contains("5 blocks") } && warnings.contains { $0.contains("4 columns") } && warnings.contains { $0.contains("over 16") })
        let quiet = try await h.handle("widget.set", me.setting("id", "q").setting("blocks", [["type": "metric", "label": "x", "value": "1"]]))
        #expect(quiet["warnings"] == nil)
    }

    @Test func summaryPinOrderAndOpen() async throws {
        let (store, s, h, me) = makeStore()
        func set(_ id: String, _ extra: [String: JSONValue] = [:]) async throws {
            var args = me.setting("id", .string(id)).setting("blocks", [["type": "progress", "label": "Run", "value": 0.5]])
            for (k, v) in extra { args = args.setting(k, v) }
            _ = try await h.handle("widget.set", args)
        }
        try await set("a"); try await set("b"); try await set("c", ["pin": true, "summary": ["text": "3 of 4", "tone": "warn"]])
        #expect(s.record.orderedWidgets.map(\.id) == ["c", "b", "a"])          // pinned first, new ones in front
        #expect(s.record.widgets?.first { $0.id == "c" }?.effectiveSummary?.text == "3 of 4")
        #expect(s.record.widgets?.first { $0.id == "a" }?.effectiveSummary?.text == "Run 50%")   // derived

        // A patch doesn't move a card; the newest change is open by default, the user's choice wins.
        _ = try await h.handle("widget.patch", me.setting("id", "a").setting("title", "A"))
        #expect(s.record.orderedWidgets.map(\.id) == ["c", "b", "a"])
        let a = try #require(s.record.widgets?.first { $0.id == "a" }), b = try #require(s.record.widgets?.first { $0.id == "b" })
        #expect(s.record.isWidgetOpen(a) && !s.record.isWidgetOpen(b))
        store.setWidgetView(s, id: "b", open: true)
        #expect(s.record.isWidgetOpen(try #require(s.record.widgets?.first { $0.id == "b" })))
        // Setting it again keeps the choice and the pin.
        try await set("b")
        #expect(s.record.widgets?.first { $0.id == "b" }?.open == true)
        try await set("c")
        #expect(s.record.widgets?.first { $0.id == "c" }?.isPinned == true)
        _ = try await h.handle("widget.patch", me.setting("id", "c").setting("pin", false).setting("summary", ""))
        #expect(s.record.widgets?.first { $0.id == "c" }?.isPinned == false && s.record.widgets?.first { $0.id == "c" }?.summary == nil)
    }

    @Test func expiredWidgetsAreHiddenAndDropped() async throws {
        let (store, s, h, me) = makeStore()
        _ = try await h.handle("widget.set", me.setting("id", "old").setting("ttl_minutes", 5).setting("blocks", [["type": "markdown", "text": "x"]]))
        #expect(s.record.liveWidgets.count == 1)
        s.record.widgets?[0].expiresAt = Date().addingTimeInterval(-1)
        #expect(s.record.liveWidgets.isEmpty)
        let listed = try await h.handle("widget.ls", me)
        #expect(listed.arrayValue?.isEmpty == true)
        _ = try await h.handle("widget.set", me.setting("id", "new").setting("blocks", [["type": "markdown", "text": "y"]]))
        #expect(s.record.widgets?.map(\.id) == ["new"])
        _ = store
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("widget.set", me.setting("id", "w").setting("ttl_minutes", 99_999).setting("blocks", [["type": "markdown", "text": "x"]]))
        }
    }

    @Test func tickingAChecklistTellsOnlyWhenAsked() async throws {
        let (store, s, h, me) = makeStore()
        _ = try await h.handle("widget.set", me.setting("id", "w").setting("blocks", [
            ["type": "checklist", "items": ["a", "b"]], ["type": "checklist", "notify": true, "items": ["c"]],
        ]))
        let first = try #require(store.toggleWidgetItem(s, widget: "w", block: 0, item: 1))
        #expect(first.text == "b" && first.done && !first.notify)
        let second = try #require(store.toggleWidgetItem(s, widget: "w", block: 1, item: 0))
        #expect(second.notify)
        #expect(store.toggleWidgetItem(s, widget: "w", block: 1, item: 0)?.done == false)
        #expect(store.toggleWidgetItem(s, widget: "w", block: 0, item: 9) == nil)
        let listed = try await h.handle("widget.ls", me)
        #expect(listed[0]?["checklists"]?[0]?["open"]?.arrayValue?.count == 1)
    }

    @Test func highlightPrefersACalloutThenAPinnedSummary() async throws {
        let (_, s, h, me) = makeStore()
        _ = try await h.handle("widget.set", me.setting("id", "a").setting("title", "Rollout").setting("pin", true)
            .setting("blocks", [["type": "progress", "label": "Regions", "value": 0.5]]))
        #expect(s.record.widgetHighlight?.text == "Rollout: Regions 50%" && s.record.widgetHighlight?.callout == false)
        _ = try await h.handle("widget.set", me.setting("id", "b").setting("blocks", [["type": "callout", "text": "Promote to prod?"]]))
        #expect(s.record.widgetHighlight?.text == "Promote to prod?" && s.record.widgetHighlight?.callout == true)
    }

    @Test func stateWordsAndAges() {
        #expect(WidgetState.classify("Done") == .done && WidgetState.classify(" failed ") == .failed && WidgetState.classify("held") == .held)
        #expect(WidgetState.classify("3/5 pods") == nil)
        let now = Date()
        #expect(WidgetTime.age(from: now.addingTimeInterval(-192 * 60), now: now) == "3h 12m")
        #expect(WidgetTime.age(from: now.addingTimeInterval(-14 * 60), now: now) == "14m")
    }

    @Test func oldStoredWidgetsStillDecode() throws {
        let json = #"{"id":"w","title":"T","updatedAt":0,"blocks":[{"type":"buttons","buttons":[{"label":"Retry","action":"go"}]}]}"#
        let w = try JSONDecoder().decode(AgentWidget.self, from: Data(json.utf8))
        #expect(w.blocks[0].buttons?.first?.action == "go" && w.pin == nil && w.open == nil)
    }

    @Test func checklistItemKeepsUrlAndNote() throws {
        let b = try WidgetBlock.parse(["type": "checklist", "items": [["text": "PR 12", "url": "https://x.dev/12", "note": "needs review", "done": false]]])
        #expect(b.items?[0].url == "https://x.dev/12" && b.items?[0].note == "needs review" && b.items?[0].done == false)
    }

    @Test func markdownCheckboxesSplitAndToggle() async throws {
        let md = "Intro [link](https://x.dev)\n- [ ] one\n- [x] two\n- plain\nend"
        let seg = WidgetMarkdown.segments(md)
        #expect(seg == [.text("Intro [link](https://x.dev)"), .check(line: 1, done: false, text: "one"),
                        .check(line: 2, done: true, text: "two"), .text("- plain\nend")])
        #expect(WidgetMarkdown.toggling(md, line: 3) == nil && WidgetMarkdown.toggling(md, line: 9) == nil)
        let t = try #require(WidgetMarkdown.toggling(md, line: 1))
        #expect(t.text == "Intro [link](https://x.dev)\n- [x] one\n- [x] two\n- plain\nend" && t.label == "one" && t.done)

        let (store, s, h, me) = makeStore()
        _ = try await h.handle("widget.set", me.setting("id", "w").setting("blocks", [["type": "markdown", "text": .string(md)]]))
        #expect(store.toggleWidgetLine(s, widget: "w", block: 0, line: 2)?.done == false)
        #expect(s.record.widgets?[0].blocks[0].text?.contains("- [ ] two") == true)
        let ls = try await h.handle("widget.ls", me)
        let c = try #require(ls.arrayValue?.first?["checklists"]?.arrayValue?.first)
        #expect(c["done"]?.intValue == 0 && c["total"]?.intValue == 2)
    }
}
