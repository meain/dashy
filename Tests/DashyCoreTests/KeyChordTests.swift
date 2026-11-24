import Testing
@testable import DashyCore

@Suite struct KeyChordTests {
    @Test func labelsUseMacOrder() {
        #expect(KeyChord(key: "j", flags: KeyChord.command | KeyChord.shift).label == "⇧⌘J")
        #expect(KeyChord(key: "\u{F702}", flags: KeyChord.command | KeyChord.option).label == "⌥⌘←")
        #expect(KeyChord(key: "`", flags: KeyChord.control).label == "⌃`")
    }

    @Test func bareKeysKeepTheirCase() {
        #expect(KeyChord(key: "J", flags: 0) != KeyChord(key: "j", flags: 0))
        #expect(KeyChord(key: "J", flags: 0).label == "J")
        #expect(KeyChord(key: "{", flags: 0).isUsableBare)
        #expect(KeyChord(key: " ", flags: 0).label == "Space")
        #expect(!KeyChord(key: "\u{F702}", flags: 0).isUsableBare)
        #expect(!KeyChord(key: "j", flags: KeyChord.command).isUsableBare)
    }

    @Test func bareKeysAreNotMenuShortcuts() {
        #expect(!KeyChord(key: "j", flags: KeyChord.shift).isUsableInMenu)
        #expect(KeyChord(key: "j", flags: KeyChord.control).isUsableInMenu)
    }

    @Test func conflictsListTheOthersInTheSameContext() {
        let f = KeyChord(key: "f", flags: KeyChord.command)
        let g = KeyChord(key: "g", flags: KeyChord.command)
        let found = KeyConflicts.find([("chat", "global", f), ("note", "global", f), ("next", "global", g),
                                       ("off", "global", nil), ("off2", "global", nil), ("other", "review", f)])
        #expect(found == ["chat": ["note"], "note": ["chat"]])
    }
}
