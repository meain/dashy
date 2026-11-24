import Foundation

/// Dynamic JSON used for the parts of ACP that are open-ended (`_meta`, `rawInput`,
/// elicitation schemas) and as the wire representation inside `Connection`.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(exactly: d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int.self) {
            self = .int(i)
        } else if let d = try? c.decode(Double.self) {
            self = .double(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
    public init(nilLiteral: ()) { self = .null }
}

// MARK: - Conversion between JSONValue and Codable types

extension JSONValue {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return e
    }()

    static let decoder = JSONDecoder()

    /// Convert any Encodable into a JSONValue.
    public init<T: Encodable>(encoding value: T) throws {
        if let v = value as? JSONValue { self = v; return }
        self = try JSONValue.parse(try JSONValue.encoder.encode(value))
    }

    /// Decode this value into a Decodable type.
    public func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        let data = try JSONValue.encoder.encode(self)
        return try JSONValue.decoder.decode(T.self, from: data)
    }

    public func jsonData() throws -> Data {
        try JSONValue.encoder.encode(self)
    }

    /// Parse JSON text. Built from `JSONSerialization`, which is several times faster than going through
    /// `Codable` (one `try?` per type per node). Booleans stay `.bool`, whole numbers written without a
    /// fraction or exponent are `.int`, everything else numeric is `.double`.
    public static func parse(_ data: Data) throws -> JSONValue {
        let o = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(foundation: o)
    }

    /// Convert what `JSONSerialization` returns.
    init(foundation o: Any) {
        if let s = o as? NSString {
            // A bridged NSString is slow for everything Swift does with it later (hashing, comparing, `+=`,
            // `utf8.count`); one copy into native UTF-8 storage here keeps the rest fast.
            var str = s as String
            str.makeContiguousUTF8()
            self = .string(str)
        } else if let n = o as? NSNumber {
            self = JSONValue.number(n)
        } else if let d = o as? NSDictionary {
            var out = [String: JSONValue](minimumCapacity: d.count)
            d.enumerateKeysAndObjects { k, v, _ in
                if let key = k as? NSString {
                    var name = key as String
                    name.makeContiguousUTF8()
                    out[name] = JSONValue(foundation: v)
                }
            }
            self = .object(out)
        } else if let a = o as? NSArray {
            var out: [JSONValue] = []
            out.reserveCapacity(a.count)
            for v in a { out.append(JSONValue(foundation: v)) }
            self = .array(out)
        } else {
            self = .null
        }
    }

    nonisolated(unsafe) private static let maxInt = NSNumber(value: Int.max)
    nonisolated(unsafe) private static let minInt = NSNumber(value: Int.min)

    private static func number(_ n: NSNumber) -> JSONValue {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
        if n is NSDecimalNumber || CFNumberIsFloatType(n) { return .double(n.doubleValue) }
        // Integers that don't fit in Int come back as a wider type; keep their value as a double.
        if n.compare(maxInt) == .orderedDescending || n.compare(minInt) == .orderedAscending { return .double(n.doubleValue) }
        return .int(n.intValue)
    }

    /// Compact single-line JSON, mostly for logs and previews.
    public var compactString: String {
        (try? String(decoding: jsonData(), as: UTF8.self)) ?? "<invalid>"
    }

    /// Returns a copy with `value` set at `key` (only for objects).
    public func setting(_ key: String, _ value: JSONValue?) -> JSONValue {
        guard case .object(var o) = self else { return self }
        o[key] = value
        return .object(o)
    }
}
