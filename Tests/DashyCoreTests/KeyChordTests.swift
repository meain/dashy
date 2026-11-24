import Testing
@testable import DashyCore

@Suite struct KeyChordTests {
    @Test func labelsUseMacOrder() {
        #expect(KeyChord(key: "j", flags: KeyChord.command | KeyChord.shift).label == "⇧⌘J")
        #expect(KeyChord(key: "\u{F702}", flags: KeyChord.command | KeyChord.option).label == "⌥⌘←")
        #expect(KeyChord(key: "`", flags: KeyChord.control).label == "⌃`")
    }

    @Test func bareKeysAreNotMenuShortcuts() {
        #expect(!KeyChord(key: "j", flags: KeyChord.shift).isUsableInMenu)
        #expect(KeyChord(key: "j", flags: KeyChord.control).isUsableInMenu)
    }

    @Test func conflictsListTheOthers() {
        let f = KeyChord(key: "f", flags: KeyChord.command)
        let g = KeyChord(key: "g", flags: KeyChord.command)
        let found = KeyConflicts.find([("chat", f), ("note", f), ("next", g), ("off", nil), ("off2", nil)])
        #expect(found == ["chat": ["note"], "note": ["chat"]])
    }
}
