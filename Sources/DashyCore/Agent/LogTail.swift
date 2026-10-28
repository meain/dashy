import Foundation
import Observation

public struct LogLine: Identifiable, Sendable, Hashable {
    public enum Level: Sendable { case plain, warning, error }
    /// 1-based line number in the file, which keeps counting after old lines are dropped.
    public var id: Int
    public var text: String
    public var level: Level
}

/// Splits a growing byte stream into lines: strips terminal escapes, keeps the last `limit` lines, and
/// holds back an unfinished last line until its newline arrives.
public struct LogBuffer: Sendable {
    public private(set) var lines: [LogLine] = []
    /// Lines seen so far, including any dropped from the front.
    public private(set) var total = 0
    private var partial = ""
    private let limit: Int

    public init(limit: Int = 5000) { self.limit = limit }

    public mutating func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        var text = partial + chunk.replacingOccurrences(of: "\r\n", with: "\n")
        partial = ""
        if !text.hasSuffix("\n"), let cut = text.lastIndex(of: "\n") {
            partial = String(text[text.index(after: cut)...])
            text = String(text[...cut])
        } else if !text.hasSuffix("\n") {
            partial = text
            return
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            total += 1
            let line = Self.clean(String(raw))
            lines.append(LogLine(id: total, text: line, level: Self.level(of: line)))
        }
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    /// The line still being written, shown by the UI as the last row.
    public var unfinished: String? { partial.isEmpty ? nil : Self.clean(partial) }

    private static let escapes = try! NSRegularExpression(pattern: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]|\x{1B}\][^\x{07}]*\x{07}"#)
    private static let errorRegex = try! NSRegularExpression(pattern: #"\b(error|fatal|panic|exception|traceback)\b"#, options: .caseInsensitive)
    private static let warnRegex = try! NSRegularExpression(pattern: #"\bwarn(ing)?\b"#, options: .caseInsensitive)

    static func clean(_ s: String) -> String {
        // A carriage return redraws the line (progress bars): keep what was drawn last.
        let last = s.split(separator: "\r", omittingEmptySubsequences: true).last.map(String.init) ?? s
        return escapes.stringByReplacingMatches(in: last, range: NSRange(last.startIndex..., in: last), withTemplate: "")
    }

    /// A guess from the words in the line: Claude Code's output file has no levels or timestamps.
    static func level(of line: String) -> LogLine.Level {
        let r = NSRange(line.startIndex..., in: line)
        if errorRegex.firstMatch(in: line, range: r) != nil { return .error }
        if warnRegex.firstMatch(in: line, range: r) != nil { return .warning }
        return .plain
    }
}

/// Follows a background task's output file while it is on screen. Polls the file's size and reads what was
/// appended, so it also works for a file that doesn't exist yet and for one that is truncated.
@MainActor
@Observable
public final class LogTail {
    public private(set) var buffer = LogBuffer()
    /// The file isn't there (yet), or can't be read.
    public private(set) var missing = false
    public let path: String
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Only the end of a very long log is loaded.
    nonisolated static let initialTailBytes: UInt64 = 512 * 1024

    public init(path: String) { self.path = path }

    public func start() {
        guard task == nil else { return }
        let path = path
        task = Task { [weak self] in
            var offset: UInt64 = 0
            var first = true
            while !Task.isCancelled {
                let (from, isFirst) = (offset, first)
                let read = await Task.detached { Self.readNew(path: path, from: from, first: isFirst) }.value
                guard let self else { return }
                switch read {
                case .missing:
                    self.missing = true
                case .unchanged:
                    self.missing = false
                case .truncated:
                    self.buffer = LogBuffer()
                    offset = 0
                    first = false
                case .chunk(let text, let next):
                    self.missing = false
                    self.buffer.append(text)
                    offset = next
                    first = false
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }

    enum Read: Sendable { case missing, unchanged, truncated, chunk(String, UInt64) }

    nonisolated static func readNew(path: String, from offset: UInt64, first: Bool) -> Read {
        guard let handle = FileHandle(forReadingAtPath: path) else { return .missing }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return .missing }
        if size < offset { return .truncated }
        var start = offset
        var dropFirstLine = false
        if first, size > initialTailBytes { start = size - initialTailBytes; dropFirstLine = true }
        guard size > start else { return .unchanged }
        guard (try? handle.seek(toOffset: start)) != nil, var data = try? handle.readToEnd(), !data.isEmpty else { return .unchanged }
        // A read can end inside a multi-byte character: leave those bytes for the next poll.
        for cut in 0...min(3, data.count - 1) where String(data: data.dropLast(cut), encoding: .utf8) != nil {
            data = data.dropLast(cut)
            break
        }
        guard !data.isEmpty else { return .unchanged }
        var text = String(decoding: data, as: UTF8.self)
        if dropFirstLine, let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
        return .chunk(text, start + UInt64(data.count))
    }
}
