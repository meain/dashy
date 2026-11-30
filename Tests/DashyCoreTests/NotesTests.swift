import Foundation
import Testing
@testable import DashyCore

private func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-notes-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func spans(_ text: String, _ kind: MDKind) -> [String] {
    MarkdownStyle.runs(text).filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.range) }
}

@Suite(.serialized) @MainActor struct NoteStoreTests {
    @Test func savesAndReloadsFromDisk() {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create()
        store.update(id, text: "# Retry design\n- backoff?")
        store.flush()
        let again = NoteStore(directory: dir)
        #expect(again.notes.count == 1)
        #expect(again.notes[0].id == id && again.notes[0].title == "Retry design" && again.notes[0].preview == "- backoff?")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).md").path))
    }

    @Test func remembersTheLastOpenedNoteAcrossLaunches() {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let a = store.create(text: "a")
        let b = store.create(text: "b")
        store.openTab(a)
        store.openTab(b)
        store.openTab(a)
        store.flush()
        #expect(NoteStore(directory: dir).lastOpened == a)
        store.delete(a)
        #expect(store.lastOpened == nil)
        #expect(NoteStore(directory: dir).lastOpened == nil)
    }

    @Test func emptyNotesAreNeverWrittenAndArePruned() {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create()
        store.flush()
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == true)
        store.pruneEmpty()
        #expect(store.note(id) == nil)
        // Cleared after being saved: the file goes too.
        let kept = store.create(text: "x")
        store.flush()
        store.update(kept, text: "  \n")
        store.flush()
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == true)
    }

    @Test func emptyOrNewReusesTheEmptyNote() {
        let store = NoteStore(directory: tempDir())
        let a = store.emptyOrNew()
        #expect(store.emptyOrNew() == a)
        store.update(a, text: "hello")
        #expect(store.emptyOrNew() != a)
    }

    @Test func externalEditsAreRead() throws {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create(text: "one")
        store.flush()
        let url = dir.appendingPathComponent("\(id).md")
        try "two".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        store.reload()
        #expect(store.note(id)?.text == "two")
        // A file dropped in by hand becomes a note.
        try "dropped".write(to: dir.appendingPathComponent("zzz.txt"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.note("zzz")?.ext == "txt")
        try FileManager.default.removeItem(at: url)
        store.reload()
        #expect(store.note(id) == nil)
    }

    @Test func theBackgroundReloadFindsTheSameChanges() async throws {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create(text: "one")
        let typing = store.create(text: "typed")
        store.flush()
        let url = dir.appendingPathComponent("\(id).md")
        try "two".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        try "dropped".write(to: dir.appendingPathComponent("zzz.txt"), atomically: true, encoding: .utf8)
        store.update(typing, text: "typed, more")   // unsaved while the scan runs
        await store.reloadInBackground()
        #expect(store.note(id)?.text == "two")
        #expect(store.note("zzz")?.ext == "txt")
        #expect(store.note(typing)?.text == "typed, more")
        try FileManager.default.removeItem(at: url)
        await store.reloadInBackground()
        #expect(store.note(id) == nil)
    }

    @Test func unsavedTypingSurvivesAReloadAndABackgroundEditKeepsADiskCopy() throws {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create(text: "mine")
        store.flush()
        let url = dir.appendingPathComponent("\(id).md")
        try "theirs".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        store.update(id, text: "mine, edited")
        store.reload()
        #expect(store.note(id)?.text == "mine, edited")
        store.flush()
        #expect(try String(contentsOf: url, encoding: .utf8) == "mine, edited")
        #expect(store.notes.contains { $0.id != id && $0.text == "theirs" })
    }

    @Test func deleteMovesTheFileToTrash() {
        let dir = tempDir()
        let store = NoteStore(directory: dir)
        let id = store.create(text: "bye")
        store.flush()
        store.delete(id)
        #expect(store.notes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).md").path))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".trash").path))?.count == 1)
        store.reload()
        #expect(store.notes.isEmpty)
    }

    @Test func titleSkipsMarkdownLead() {
        #expect(NoteStore.title(of: "\n## Plan\nbody") == "Plan")
        #expect(NoteStore.title(of: "- [ ] write test") == "write test")
        #expect(NoteStore.title(of: "  \n") == "Untitled")
    }
}

@Suite struct MarkdownStyleTests {
    @Test func headings() {
        let t = "# Title\nplain\n### Three"
        #expect(spans(t, .heading(1)) == ["Title"])
        #expect(spans(t, .heading(3)) == ["Three"])
        #expect(spans(t, .markup) == ["# ", "### "])
    }

    @Test func inlineSpans() {
        let t = "a **bold** and *it* and _it2_ and `code` and [site](http://x.y)"
        #expect(spans(t, .bold) == ["bold"])
        #expect(spans(t, .italic) == ["it", "it2"])
        #expect(spans(t, .code) == ["`code`"])
        #expect(spans(t, .link) == ["site"])
    }

    @Test func markupInsideCodeIsLeftAlone() {
        let t = "`a **b** c`"
        #expect(spans(t, .bold).isEmpty)
    }

    @Test func tasksAndBullets() {
        let t = "- [ ] open\n- [x] shut\n* plain\n1. first"
        #expect(spans(t, .checkbox(done: false)) == ["[ ]"])
        #expect(spans(t, .checkbox(done: true)) == ["[x]"])
        #expect(spans(t, .done) == ["shut"])
        #expect(spans(t, .bullet) == ["-", "-", "*", "1."])
    }

    @Test func fencesSwallowEverything() {
        let t = "```go\n# not a heading\n- [ ] nor a task\n```\n# real"
        #expect(spans(t, .heading(1)) == ["real"])
        #expect(spans(t, .fence).count == 4)
        #expect(spans(t, .checkbox(done: false)).isEmpty)
    }

    @Test func quotes() {
        #expect(spans("> said **who**", .quote) == ["said **who**"])
        #expect(spans("> said **who**", .bold) == ["who"])
    }

    @Test func togglesCheckboxesOnlyOnTheBox() {
        let t = "- [ ] a\n- [x] b"
        #expect(MarkdownStyle.toggledCheckbox(t, at: 3) == "- [x] a\n- [x] b")
        #expect(MarkdownStyle.toggledCheckbox(t, at: 11) == "- [ ] a\n- [ ] b")
        #expect(MarkdownStyle.toggledCheckbox(t, at: 6) == nil)
    }
}

@Suite(.serialized) @MainActor struct NoteToolsTests {
    private func handler() -> (ControlHandler, NoteStore) {
        let store = AgentStore(persistence: nil)
        let notes = NoteStore(directory: tempDir())
        store.notes = notes
        return (ControlHandler(store: store), notes)
    }

    @Test func createListReadEditDelete() async throws {
        let (h, notes) = handler()
        let made = try await h.handle("note.add", ["text": "# Plan\n- one"])
        let id = try #require(made["id"]?.stringValue)
        #expect(made["title"]?.stringValue == "Plan")
        #expect(notes.note(id)?.text == "# Plan\n- one")
        #expect(notes.visibleTabs.contains(id))

        let list = try await h.handle("note.ls", [:])
        #expect(list.arrayValue?.count == 1 && list.arrayValue?[0]["preview"]?.stringValue == "- one")
        #expect(try await h.handle("note.ls", ["query": "zzz"]).arrayValue?.isEmpty == true)
        #expect(try await h.handle("note.read", ["id": .string(String(id.prefix(3)))])["text"]?.stringValue == "# Plan\n- one")

        _ = try await h.handle("note.edit", ["id": .string(id), "append": "- two"])
        #expect(notes.note(id)?.text == "# Plan\n- one\n- two")
        _ = try await h.handle("note.edit", ["id": .string(id), "find": "one", "replace": "1"])
        #expect(notes.note(id)?.text == "# Plan\n- 1\n- two")
        _ = try await h.handle("note.edit", ["id": .string(id), "text": "fresh"])
        #expect(notes.note(id)?.text == "fresh")
        // It is on disk, not just in memory.
        #expect(NoteStore(directory: notes.directory).note(id)?.text == "fresh")

        _ = try await h.handle("note.rm", ["id": .string(id)])
        #expect(notes.notes.isEmpty)
    }

    @Test func anyFileTypeCanBeCreatedReadAndChanged() async throws {
        let (h, notes) = handler()
        let page = "<!doctype html><html><head><title>Report</title></head><body><h1>Hi</h1></body></html>"
        let made = try await h.handle("note.add", ["text": .string(page), "language": "html"])
        let id = try #require(made["id"]?.stringValue)
        #expect(made["language"]?.stringValue == "html" && made["title"]?.stringValue == "Report")
        #expect(notes.note(id)?.ext == "html")
        #expect(FileManager.default.fileExists(atPath: notes.directory.appendingPathComponent("\(id).html").path))
        #expect(try await h.handle("note.read", ["id": .string(id)])["language"]?.stringValue == "html")
        #expect(try await h.handle("note.ls", [:]).arrayValue?[0]["language"]?.stringValue == "html")
        _ = try await h.handle("note.add", ["text": "plain"])
        let onlyHTML = try await h.handle("note.ls", ["language": ".HTML"]).arrayValue
        #expect(onlyHTML?.count == 1 && onlyHTML?[0]["id"]?.stringValue == id)
        #expect(try await h.handle("note.ls", ["language": "md", "query": "report"]).arrayValue?.isEmpty == true)

        // Unlisted types work too, and the file is renamed when the type changes.
        let toml = try #require(try await h.handle("note.add", ["text": "a = 1", "language": ".Zig"])["id"]?.stringValue)
        #expect(notes.note(toml)?.ext == "zig")
        _ = try await h.handle("note.edit", ["id": .string(toml), "language": "json"])
        #expect(notes.note(toml)?.ext == "json" && notes.note(toml)?.text == "a = 1")
        #expect(FileManager.default.fileExists(atPath: notes.directory.appendingPathComponent("\(toml).json").path))

        await #expect(throws: ControlError.self) { try await h.handle("note.add", ["text": "x", "language": "../etc"]) }
        #expect(NoteStore.title(of: "<html><h1> A <b>big</b>\n title</h1></html>", ext: "html") == "A big title")
    }

    @Test func badInputIsRefusedWithAMessage() async throws {
        let (h, _) = handler()
        let id = try #require(try await h.handle("note.add", ["text": "a a"])["id"]?.stringValue)
        await #expect(throws: ControlError.self) { try await h.handle("note.add", ["text": "  "]) }
        await #expect(throws: ControlError.self) { try await h.handle("note.read", ["id": "nope"]) }
        await #expect(throws: ControlError.self) { try await h.handle("note.edit", ["id": .string(id), "find": "a", "replace": "b"]) }   // twice
        await #expect(throws: ControlError.self) { try await h.handle("note.edit", ["id": .string(id)]) }
    }

    @Test func noNotesStoreMeansAnError() async {
        let h = ControlHandler(store: AgentStore(persistence: nil))
        await #expect(throws: ControlError.self) { try await h.handle("note.ls", [:]) }
    }
}

@Suite(.serialized) @MainActor struct NoteTabsTests {
    @Test func pinsAndTabsSurviveARestart() {
        let dir = tempDir()
        let s = NoteStore(directory: dir)
        let a = s.create(text: "alpha"), b = s.create(text: "beta"), c = s.create(text: "gamma")
        s.flush()
        s.openTab(a); s.openTab(b); s.openTab(c)
        s.setPinned(c, true)
        #expect(s.visibleTabs == [c, a, b])
        let again = NoteStore(directory: dir)
        #expect(again.visibleTabs == [c, a, b] && again.isPinned(c))
        // Pinned notes can't be closed; others can, and the note stays.
        again.closeTab(c); again.closeTab(a)
        #expect(again.visibleTabs == [c, b] && again.note(a) != nil)
    }

    @Test func tabsCanBeReorderedWithinTheirGroup() {
        let dir = tempDir()
        let s = NoteStore(directory: dir)
        let a = s.create(text: "a"), b = s.create(text: "b"), c = s.create(text: "c"), p = s.create(text: "p")
        for id in [a, b, c, p] { s.openTab(id) }
        s.setPinned(p, true)
        s.moveTab(c, before: a)
        #expect(s.visibleTabs == [p, c, a, b])
        s.moveTab(c, before: nil)
        #expect(s.visibleTabs == [p, a, b, c])
        s.shiftTab(a, by: 1)
        #expect(s.visibleTabs == [p, b, a, c])
        s.shiftTab(a, by: -1)
        #expect(s.visibleTabs == [p, a, b, c])
        // Across the pinned divide nothing moves, and the order survives a restart.
        s.moveTab(c, before: p)
        #expect(s.visibleTabs == [p, a, b, c])
        s.moveTab(c, before: a)
        s.flush()
        #expect(NoteStore(directory: dir).visibleTabs == [p, c, a, b])
    }

    @Test func oldestUnpinnedTabIsDroppedPastTheLimit() {
        let s = NoteStore(directory: tempDir())
        let ids = (0..<(NoteStore.maxTabs + 2)).map { s.create(text: "n\($0)") }
        for id in ids { s.openTab(id) }
        #expect(s.tabs.count == NoteStore.maxTabs)
        #expect(s.tabs.last == ids.last && !s.tabs.contains(ids[0]))
    }

    @Test func deletedNotesLeaveTheStrip() {
        let s = NoteStore(directory: tempDir())
        let a = s.create(text: "a")
        s.openTab(a); s.setPinned(a, true)
        s.delete(a)
        #expect(s.visibleTabs.isEmpty && s.pinned.isEmpty && s.tabs.isEmpty)
    }

    @Test func changingLanguageRenamesTheFile() {
        let dir = tempDir()
        let s = NoteStore(directory: dir)
        let id = s.create(text: "package main")
        s.flush()
        s.setExtension(id, ".GO")
        #expect(s.note(id)?.ext == "go")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).go").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).md").path))
        #expect(NoteStore(directory: dir).note(id)?.ext == "go")
        // Unsaved text goes to the new name too, with no leftover.
        s.update(id, text: "package main // x")
        s.setExtension(id, "txt")
        #expect((try? String(contentsOf: dir.appendingPathComponent("\(id).txt"), encoding: .utf8)) == "package main // x")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).go").path))
        #expect(NoteLanguage.forExt("py").name == "Python" && NoteLanguage.forExt("zig").name == "zig")
    }

    @Test func searchSkipsClosedNotesUnlessStateArchived() {
        let s = NoteStore(directory: tempDir())
        let open = s.create(text: "Open one\nplan")
        let gone = s.create(text: "Closed one\nplan")
        s.openTab(gone)
        s.closeTab(gone)
        #expect(s.search("plan").map(\.id) == [open])
        #expect(s.search("plan state:archived").map(\.id) == [gone])
        #expect(s.search("state:archived lang:all").map(\.id) == [gone])
        #expect(s.search("plan state:active").map(\.id) == [open])
        #expect(s.stateCompletions(prefix: "ar").map(\.ext) == ["archived"])
        #expect(s.stateCompletions(prefix: "").map(\.count) == [1, 1])
        s.openTab(gone)
        #expect(Set(s.search("plan").map(\.id)) == [open, gone])
    }

    @Test func searchMatchesTitleAndBodyWithSnippets() {
        let s = NoteStore(directory: tempDir())
        let body = s.create(text: "Release notes\nadded exponential backoff to the net package")
        let title = s.create(text: "Backoff design\n- cap at 30s")
        let other = s.create(text: "Groceries\nmilk")
        _ = other
        let hits = s.search("backoff")
        #expect(hits.map(\.id) == [title, body])
        #expect(hits[1].snippet.lowercased().contains("backoff"))
        #expect(s.search("backoff cap").map(\.id) == [title])
        #expect(s.search("zzz").isEmpty)
        s.setPinned(other, true)
        #expect(s.search("").first?.id == other)
    }

    @Test func searchFiltersByTypeAndDefaultsToMarkdown() {
        let s = NoteStore(directory: tempDir())
        let md = s.create(text: "Deploy notes\nrun it")
        let sh = s.create(text: "deploy.sh\nkubectl apply", ext: "sh")
        let sql = s.create(text: "deploys\nselect 1", ext: "sql")
        #expect(s.search("deploy").map(\.id) == [md])
        #expect(s.search("deploy lang:sh").map(\.id) == [sh])
        #expect(s.search("lang:shell deploy").map(\.id) == [sh])
        #expect(Set(s.search("deploy lang:sh lang:sql").map(\.id)) == [sh, sql])
        #expect(Set(s.search("deploy lang:all").map(\.id)) == [md, sh, sql])
        #expect(s.search("lang:markdown deploy").map(\.id) == [md])
        #expect(NoteStore.parse("deploy").isDefault)
        #expect(!NoteStore.parse("deploy lang:sh").isDefault)
        let c = s.typeCompletions(prefix: "s")
        #expect(Set(c.map(\.ext)) == ["sh", "sql"])
        #expect(s.typeCompletions(prefix: "").first?.ext == "all")
    }
}

@Suite(.serialized) @MainActor struct NotePruneTests {
    @Test func emptyNotesInAWindowSurvivePruning() {
        let s = NoteStore(directory: tempDir())
        let open = s.create(), windowed = s.create(), other = s.create()
        s.pruneEmpty(keeping: open, alsoKeeping: [windowed])
        #expect(s.note(open) != nil && s.note(windowed) != nil && s.note(other) == nil)
    }
}
