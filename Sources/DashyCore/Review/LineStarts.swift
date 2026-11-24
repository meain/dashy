import Foundation

/// Where each line of a text starts, in UTF-16 offsets (NSString / NSTextView offsets), so a line number is a
/// binary search instead of a count of newlines from the top. Rebuild it when the text changes.
public struct LineStarts: Sendable, Equatable {
    /// Offset of the first character of each line; always starts with 0.
    public private(set) var starts: [Int] = [0]
    /// The length of the text it was built from.
    public private(set) var length = 0

    public init() {}

    public init(_ s: NSString) {
        length = s.length
        var out = [0]
        let chunk = 8192
        var buf = [unichar](repeating: 0, count: chunk)
        var i = 0
        while i < length {
            let n = Swift.min(chunk, length - i)
            buf.withUnsafeMutableBufferPointer { p in
                s.getCharacters(p.baseAddress!, range: NSRange(location: i, length: n))
                for j in 0..<n where p[j] == 10 { out.append(i + j + 1) }
            }
            i += n
        }
        starts = out
    }

    public init(_ s: String) { self.init(s as NSString) }

    /// Number of lines (a final newline starts an empty last line).
    public var count: Int { starts.count }

    /// 1-based line number of a character offset (offsets past the end count as the last line).
    public func line(at offset: Int) -> Int {
        // The last start that is <= offset.
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo + 1
    }
}
