import Foundation
import Observation

/// Scratch notes: one plain file per note in a folder of Dashy's own (not in any repo), named by a random id.
/// The first line is the title. Edits are saved shortly after typing; the folder is re-read on `reload()`
/// so a note edited in another editor shows up. If both sides changed, ours is written and the disk copy
/// is kept as a new note.
@MainActor
@Observable
public final class NoteStore {
    public struct Note: Identifiable, Equatable {
        public let id: String
        public var text: String
        public var modified: Date
        /// File extension without the dot; `md` for notes made here.
        public var ext: String

        public var title: String { NoteStore.title(of: text, ext: ext) }
        public var preview: String { NoteStore.preview(of: text) }
    }

    /// Newest edit first.
    public private(set) var notes: [Note] = []
    @ObservationIgnored public let directory: URL
    @ObservationIgnored private var diskStamp: [String: Date] = [:]
    @ObservationIgnored private var dirty: Set<String> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let saveDelay: Duration

    /// Notes kept as the first tabs, in the order they were pinned.
    public private(set) var pinned: [String] = []
    /// Notes opened as tabs, oldest first. Closing a tab keeps the note.
    public private(set) var tabs: [String] = []
    /// Notes whose tab was closed on purpose, so the minimized strip doesn't top itself up with them. Cleared when reopened.
    public private(set) var closed: [String] = []
    public static let maxTabs = 6
    /// The note that was open last, kept across launches so ⇧⌘J can go back to it. Nil if it is gone.
    public var lastOpened: String? { lastOpenedId.flatMap { id in notes.contains { $0.id == id } ? id : nil } }
    private var lastOpenedId: String?

    public init(directory: URL, saveDelay: Duration = .milliseconds(500)) {
        self.directory = directory
        self.saveDelay = saveDelay
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: metaURL), let meta = try? JSONDecoder().decode(Meta.self, from: data) {
            pinned = meta.pinned
            tabs = meta.tabs
            closed = meta.closed ?? []
            lastOpenedId = meta.last
        }
        reload()
    }

    // MARK: Tabs and pins

    private struct Meta: Codable { var pinned: [String]; var tabs: [String]; var closed: [String]?; var last: String? }
    private var metaURL: URL { directory.appendingPathComponent(".meta.json") }

    private func saveMeta() {
        if let data = try? JSONEncoder().encode(Meta(pinned: pinned, tabs: tabs, closed: closed, last: lastOpenedId)) { try? data.write(to: metaURL, options: .atomic) }
    }

    /// What the tab strip shows: pinned notes, then the other open ones.
    public var visibleTabs: [String] {
        let live = Set(notes.map(\.id))
        let pins = pinned.filter(live.contains)
        return pins + tabs.filter { live.contains($0) && !pins.contains($0) }
    }

    public func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    public func setPinned(_ id: String, _ on: Bool) {
        guard notes.contains(where: { $0.id == id }) else { return }
        if on { if !pinned.contains(id) { pinned.append(id) } } else { pinned.removeAll { $0 == id } }
        saveMeta()
    }

    /// Makes `id` a tab. Past `maxTabs` the oldest unpinned tab (never `id`) is closed.
    public func openTab(_ id: String) {
        guard notes.contains(where: { $0.id == id }) else { return }
        lastOpenedId = id
        if !tabs.contains(id) { tabs.append(id) }
        closed.removeAll { $0 == id }
        let live = Set(notes.map(\.id))
        tabs.removeAll { !live.contains($0) }
        while tabs.filter({ !pinned.contains($0) }).count > Self.maxTabs,
              let old = tabs.first(where: { $0 != id && !pinned.contains($0) }) {
            tabs.removeAll { $0 == old }
        }
        saveMeta()
    }

    /// Moves a tab just before another (or to the end of its group when `target` is nil). Pinned tabs and the
    /// others each keep to their own group, so a drop across the divide does nothing.
    public func moveTab(_ id: String, before target: String?) {
        guard id != target else { return }
        let isPinned = pinned.contains(id)
        if let target, pinned.contains(target) != isPinned { return }
        func move(_ list: inout [String]) {
            guard let from = list.firstIndex(of: id) else { return }
            list.remove(at: from)
            list.insert(id, at: target.flatMap { list.firstIndex(of: $0) } ?? list.count)
        }
        if isPinned { move(&pinned) } else { move(&tabs) }
        saveMeta()
    }

    /// One place left (-1) or right (1) among the visible tabs of its group.
    public func shiftTab(_ id: String, by step: Int) {
        let group = visibleTabs.filter { isPinned($0) == isPinned(id) }
        guard let i = group.firstIndex(of: id), group.indices.contains(i + step) else { return }
        // Moving right means landing before the tab after the neighbour.
        moveTab(id, before: step < 0 ? group[i - 1] : (i + 2 < group.count ? group[i + 2] : nil))
    }

    /// Closes the tab; a pinned note stays (unpin it first).
    public func closeTab(_ id: String) {
        guard !pinned.contains(id) else { return }
        tabs.removeAll { $0 == id }
        if !closed.contains(id) { closed.append(id) }
        saveMeta()
    }

    // MARK: Language

    /// A usable file extension (letters and digits, up to 12), lowercased and without a dot; nil if there is none.
    /// Any type is allowed, not only the ones in `NoteLanguage.all`.
    public nonisolated static func cleanExtension(_ ext: String) -> String? {
        let e = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !e.isEmpty, e.count <= 12, e.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return e
    }

    /// Changes the language, which is the file extension: the file is renamed.
    public func setExtension(_ id: String, _ ext: String) {
        guard let new = Self.cleanExtension(ext) else { return }
        guard let i = notes.firstIndex(where: { $0.id == id }), !new.isEmpty, notes[i].ext != new else { return }
        if dirty.contains(id) { save(id); dirty.remove(id) }
        let fm = FileManager.default
        let old = fileURL(notes[i])
        notes[i].ext = new
        let target = fileURL(notes[i])
        if fm.fileExists(atPath: old.path) {
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: old, to: target)
            diskStamp[id] = (try? target.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    // MARK: Search

    public struct Hit: Identifiable, Equatable {
        public let note: Note
        public let snippet: String
        public var id: String { note.id }
    }

    /// A query split into its words and its `lang:` filter.
    public struct Query: Equatable {
        public var words: [String]
        /// Extensions to keep; nil keeps every language (`lang:all`).
        public var types: Set<String>?
        /// No `lang:` in the query, so only markdown notes are kept.
        public var isDefault: Bool
        /// `state:archived` was given: only notes whose tab was closed are searched. Otherwise those are left out.
        public var archived = false
    }

    /// `lang:go` (an extension or a language name, repeatable) narrows to those languages, `lang:all` lifts the filter.
    /// Without any `lang:` word only markdown notes are searched.
    public nonisolated static func parse(_ query: String) -> Query {
        var words: [String] = []
        var types: Set<String> = []
        var all = false
        var archived = false
        for w in query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) {
            if w == "state:archived" { archived = true; continue }
            if w == "state:active" { archived = false; continue }
            guard w.hasPrefix("lang:") else { words.append(w); continue }
            let v = String(w.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if v.isEmpty { continue }
            if v == "all" || v == "*" { all = true } else { types.insert(typeKey(v)) }
        }
        if all { return Query(words: words, types: nil, isDefault: false, archived: archived) }
        if types.isEmpty { return Query(words: words, types: [NoteLanguage.markdown.ext], isDefault: true, archived: archived) }
        return Query(words: words, types: types, isDefault: false, archived: archived)
    }

    /// The extension a `lang:` value stands for: `markdown` and `md` are the same, an unknown value is its own extension.
    nonisolated static func typeKey(_ v: String) -> String {
        NoteLanguage.all.first { $0.ext == v || $0.name.lowercased() == v }?.ext ?? v
    }

    /// The `lang:` values that fit a partly typed one, with how many notes each has; `all` comes first.
    /// Only types in use are offered.
    public func typeCompletions(prefix: String) -> [(ext: String, name: String, count: Int)] {
        let p = prefix.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var counts: [String: Int] = [:]
        for n in notes { counts[NoteLanguage.forExt(n.ext).ext, default: 0] += 1 }
        var out = counts.map { (ext: $0.key, name: NoteLanguage.forExt($0.key).name, count: $0.value) }
            .filter { p.isEmpty || $0.ext.hasPrefix(p) || $0.name.lowercased().hasPrefix(p) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.ext < $1.ext }
        if p.isEmpty || "all".hasPrefix(p) { out.insert((ext: "all", name: "Every type", count: notes.count), at: 0) }
        return out
    }

    /// The `state:` values that fit a partly typed one, with how many notes each has. `active` is the default.
    public func stateCompletions(prefix: String) -> [(ext: String, name: String, count: Int)] {
        let p = prefix.lowercased()
        let archived = notes.filter { closed.contains($0.id) }.count
        return [(ext: "active", name: "Open notes (default)", count: notes.count - archived),
                (ext: "archived", name: "Closed notes", count: archived)]
            .filter { p.isEmpty || $0.ext.hasPrefix(p) }
    }

    /// Notes of the wanted types whose title or text contain every word of `query`: title matches first, then pinned, then newest.
    /// With no words: pinned notes, then the rest newest first. Closed (archived) notes are left out unless `state:archived` is given.
    /// See `parse` for the `lang:` filter.
    public func search(_ query: String) -> [Hit] {
        let q = Self.parse(query)
        let words = q.words
        func rank(_ n: Note) -> (Int, Int, Date) {
            let titleHit = !words.isEmpty && words.allSatisfy { n.title.lowercased().contains($0) }
            return (titleHit ? 0 : 1, pinned.contains(n.id) ? 0 : 1, n.modified)
        }
        let matches = notes.filter { n in
            if let types = q.types, !types.contains(NoteLanguage.forExt(n.ext).ext) { return false }
            if closed.contains(n.id) != q.archived { return false }
            let hay = n.text.lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        return matches.sorted { a, b in
            let (ra, rb) = (rank(a), rank(b))
            if ra.0 != rb.0 { return ra.0 < rb.0 }
            if ra.1 != rb.1 { return ra.1 < rb.1 }
            return ra.2 > rb.2
        }.map { Hit(note: $0, snippet: Self.snippet(of: $0, words: words)) }
    }

    nonisolated static func snippet(of n: Note, words: [String]) -> String {
        guard let first = words.first else { return n.preview }
        // The title is already shown, so the snippet comes from the lines after it.
        let body = n.preview
        guard let r = body.range(of: first, options: .caseInsensitive) else { return String(body.prefix(70)) }
        let lead = body.distance(from: body.startIndex, to: r.lowerBound)
        let start = body.index(r.lowerBound, offsetBy: -min(lead, 20))
        let end = body.index(r.upperBound, offsetBy: min(body.distance(from: r.upperBound, to: body.endIndex), 50))
        let piece = body[start..<end].split(whereSeparator: \.isNewline).joined(separator: " ")
        return (lead > 20 ? "…" : "") + piece
    }

    public func note(_ id: String?) -> Note? { id.flatMap { id in notes.first { $0.id == id } } }

    public var hasUnsaved: Bool { !dirty.isEmpty }

    // MARK: Reading

    /// Picks up files added, changed or removed outside. A note with unsaved typing is left alone.
    public func reload() {
        apply(Self.scan(directory: directory, known: diskStamp, have: Set(notes.map(\.id)), skip: dirty))
    }

    /// The same as `reload`, with the folder listing and file reads off the main thread. The notes poll runs
    /// this every two seconds while the drawer is open.
    public func reloadInBackground() async {
        let directory = directory, known = diskStamp, have = Set(notes.map(\.id)), skip = dirty
        let scan = await Task.detached(priority: .utility) { Self.scan(directory: directory, known: known, have: have, skip: skip) }.value
        apply(scan)
    }

    /// What a pass over the notes folder found. `known` is the disk stamps it started from.
    private struct Scan: Sendable {
        struct File: Sendable { let id: String; let mtime: Date; let ext: String; let text: String? }
        var files: [File]
        var known: [String: Date]
    }

    /// Lists the folder and reads the files that are new or changed since `known` (and not being typed in).
    private nonisolated static func scan(directory: URL, known: [String: Date], have: Set<String>, skip: Set<String>) -> Scan {
        let listed = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        var files: [Scan.File] = []
        for url in listed {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let id = url.deletingPathExtension().lastPathComponent
            let mtime = values?.contentModificationDate ?? .distantPast
            let wanted = !skip.contains(id) && (known[id] != mtime || !have.contains(id))
            files.append(.init(id: id, mtime: mtime, ext: url.pathExtension, text: wanted ? try? String(contentsOf: url, encoding: .utf8) : nil))
        }
        return Scan(files: files, known: known)
    }

    private func apply(_ scan: Scan) {
        var seen: Set<String> = []
        var next = notes
        for f in scan.files {
            seen.insert(f.id)
            if dirty.contains(f.id) { continue }
            // Written or read by us since the scan began: its text may be older than ours.
            guard diskStamp[f.id] == scan.known[f.id] else { continue }
            if let i = next.firstIndex(where: { $0.id == f.id }) {
                guard diskStamp[f.id] != f.mtime, let text = f.text else { continue }
                next[i].text = text
                next[i].modified = f.mtime
                diskStamp[f.id] = f.mtime
            } else if let text = f.text {
                next.append(Note(id: f.id, text: text, modified: f.mtime, ext: f.ext))
                diskStamp[f.id] = f.mtime
            }
        }
        // Gone from disk. Kept while unsaved or never written (a new, still empty note), or written after the scan began.
        next.removeAll { n in !seen.contains(n.id) && diskStamp[n.id] != nil && !dirty.contains(n.id) && diskStamp[n.id] == scan.known[n.id] }
        next.sort { $0.modified > $1.modified }
        if next != notes { notes = next }
    }

    // MARK: Writing

    /// A new, empty note. It is written once it has text.
    @discardableResult
    public func create(text: String = "", ext: String = "md") -> String {
        let id = Self.randomId()
        notes.insert(Note(id: id, text: text, modified: Date(), ext: Self.cleanExtension(ext) ?? "md"), at: 0)
        if !text.isEmpty { markDirty(id) }
        return id
    }

    /// The existing empty note if there is one, otherwise a new one.
    public func emptyOrNew() -> String {
        notes.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }?.id ?? create()
    }

    public func update(_ id: String, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        notes[i].text = text
        notes[i].modified = Date()
        markDirty(id)
    }

    private func markDirty(_ id: String) {
        dirty.insert(id)
        saveTask?.cancel()
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes every unsaved note now (drawer closed, app quitting).
    public func flush() {
        saveTask?.cancel()
        for id in dirty { save(id) }
        dirty.removeAll()
    }

    private func save(_ id: String) {
        guard let n = notes.first(where: { $0.id == id }) else { return }
        let url = fileURL(n)
        let fm = FileManager.default
        if n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Emptied out: nothing worth keeping.
            try? fm.removeItem(at: url)
            diskStamp[id] = nil
            return
        }
        // Changed behind our back since we last read or wrote it: keep that copy as a note of its own.
        if let known = diskStamp[id], let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           mtime != known, let theirs = try? String(contentsOf: url, encoding: .utf8), theirs != n.text {
            let copy = create(text: theirs)
            dirty.remove(copy)
            write(copy)
        }
        write(id)
    }

    private func write(_ id: String) {
        guard let n = notes.first(where: { $0.id == id }) else { return }
        let url = fileURL(n)
        do {
            try n.text.write(to: url, atomically: true, encoding: .utf8)
            diskStamp[id] = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        } catch {
            dirty.insert(id)   // try again on the next flush
        }
    }

    /// Drops notes that are still empty, except `keeping` and `alsoKeeping` (notes open in a window).
    /// Called when the drawer closes or another note is picked.
    public func pruneEmpty(keeping id: String? = nil, alsoKeeping also: Set<String> = []) {
        notes.removeAll { $0.id != id && !also.contains($0.id) && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && diskStamp[$0.id] == nil }
    }

    /// Moves the file to `.trash` (so a mistake can be undone by hand) and drops the note.
    public func delete(_ id: String) {
        guard let n = notes.first(where: { $0.id == id }) else { return }
        dirty.remove(id)
        let fm = FileManager.default
        let url = fileURL(n)
        if fm.fileExists(atPath: url.path) {
            let trash = directory.appendingPathComponent(".trash", isDirectory: true)
            try? fm.createDirectory(at: trash, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970)
            try? fm.moveItem(at: url, to: trash.appendingPathComponent("\(stamp)-\(url.lastPathComponent)"))
        }
        diskStamp[id] = nil
        notes.removeAll { $0.id == id }
        pinned.removeAll { $0 == id }
        tabs.removeAll { $0 == id }
        saveMeta()
    }

    private func fileURL(_ n: Note) -> URL {
        directory.appendingPathComponent(n.id).appendingPathExtension(n.ext.isEmpty ? "md" : n.ext)
    }

    // MARK: Text helpers

    nonisolated static func randomId() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<8).map { _ in alphabet.randomElement()! })
    }

    /// An HTML page's `<title>`, else its first `<h1>`, with tags stripped; nil when it has neither.
    public nonisolated static func htmlTitle(of text: String) -> String? {
        for tag in ["title", "h1"] {
            guard let open = text.range(of: "<\(tag)[^>]*>", options: [.regularExpression, .caseInsensitive]),
                  let close = text.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<text.endIndex) else { continue }
            let inner = text[open.upperBound..<close.lowerBound]
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !inner.isEmpty { return inner }
        }
        return nil
    }

    /// The first line with its markdown lead (`#`, `-`, `[ ]`, `>`) removed.
    nonisolated static func title(of text: String, ext: String = "md") -> String {
        // An HTML page is titled by its <title>, else its first <h1>, rather than by `<!doctype html>`.
        if ["html", "htm"].contains(ext.lowercased()), let t = htmlTitle(of: text) { return t }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while let c = line.first, "#>-*+ ".contains(c) { line.removeFirst() }
            for box in ["[ ]", "[x]", "[X]"] where line.hasPrefix(box) { line.removeFirst(3) }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line }
        }
        return "Untitled"
    }

    /// The text after the title line, flattened to one line.
    nonisolated static func preview(of text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.dropFirst().joined(separator: " ")
    }
}
