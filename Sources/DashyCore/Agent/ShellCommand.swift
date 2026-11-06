import Foundation

/// Helpers for showing Bash commands in tool cards.
public enum ShellCommand {
    /// Splits the command into statements at top-level `;`, `&&`, `||` and newlines (not inside quotes
    /// or `$(...)`), keeping pipes inside a statement. Used for the expanded view.
    public static func statements(_ command: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var depth = 0
        let chars = Array(command)
        var i = 0
        func flush() {
            let t = cur.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { out.append(t) }
            cur = ""
        }
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                cur.append(c)
                if c == "\\", q == "\"", i + 1 < chars.count { i += 1; cur.append(chars[i]) } else if c == q { quote = nil }
            } else if c == "\\", i + 1 < chars.count {
                cur.append(c); i += 1; cur.append(chars[i])
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c; cur.append(c)
            } else if c == "$", i + 1 < chars.count, chars[i + 1] == "(" {
                depth += 1; cur.append("$("); i += 1
            } else if c == "(" {
                depth += 1; cur.append(c)
            } else if c == ")" {
                depth = max(0, depth - 1); cur.append(c)
            } else if depth == 0, c == "\n" || c == ";" {
                flush()
            } else if depth == 0, (c == "&" || c == "|"), i + 1 < chars.count, chars[i + 1] == c {
                flush(); i += 1
            } else {
                cur.append(c)
            }
            i += 1
        }
        flush()
        return out
    }
}
