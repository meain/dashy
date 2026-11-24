import Foundation

/// One choice in a model, mode or effort picker: the value sent to the adapter and the label shown.
public struct AgentOption: Hashable, Sendable {
    public let value: String
    public let name: String
    public init(_ value: String, _ name: String) { self.value = value; self.name = name }
}

/// The single list of models, modes and efforts behind the New Agent sheet, the quick agent, `dashy://new`
/// links, the phone and the CLI (help and validation). It starts from the built-in values, in their picker
/// order, and is topped up with any model or effort the adapter reports for a session (`absorb`), so a new
/// model shows up before anyone edits a list. What was seen is cached in `agent-options.json` next to
/// `state.json`, so it is known at the next launch before any agent has started.
///
/// Modes are never topped up: a mode is a permission level, and the stronger ones the adapter offers
/// (bypassPermissions, dontAsk) stay out of links, the phone and the sheet on purpose.
public final class AgentOptions: @unchecked Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case model, mode, effort
    }

    public static let builtInModes = [AgentOption("default", "Manual"), AgentOption("acceptEdits", "Accept edits"),
                                      AgentOption("plan", "Plan"), AgentOption("auto", "Auto")]
    public static let builtInModels = [AgentOption("default", "Default"), AgentOption("opus", "Opus"),
                                       AgentOption("sonnet", "Sonnet"), AgentOption("haiku", "Haiku")]
    public static let builtInEfforts = ["default", "low", "medium", "high", "xhigh", "max"].map { AgentOption($0, $0) }

    /// At most this many extra values per kind are kept, newest last; older extras fall off.
    static let maxExtras = 24

    /// The app's list. Tests make their own with `init(file:)`.
    public static let shared = AgentOptions(file: AgentOptions.defaultFile)

    static var defaultFile: URL? {
        // Unit tests run fixture sessions through `absorb`; they must not write to the user's data folder.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.arguments.contains(where: { $0.hasSuffix("xctest") || $0.contains("swiftpm-testing-helper") }) {
            return nil
        }
        return DashyPaths.appSupport.appendingPathComponent("agent-options.json")
    }

    private let lock = NSLock()
    private let file: URL?
    private var extraModels: [AgentOption] = []
    private var extraEfforts: [AgentOption] = []

    public init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let json = try? JSONValue.parse(data) {
            extraModels = Self.decode(json["models"])
            extraEfforts = Self.decode(json["efforts"])
        }
    }

    // MARK: Reading

    public var models: [AgentOption] { lock.withLock { Self.builtInModels + extraModels } }
    public var modes: [AgentOption] { Self.builtInModes }
    public var efforts: [AgentOption] { lock.withLock { Self.builtInEfforts + extraEfforts } }

    public func list(_ kind: Kind) -> [AgentOption] {
        switch kind {
        case .model: models
        case .mode: modes
        case .effort: efforts
        }
    }

    /// The values of one kind, in picker order ("default" first).
    public func values(_ kind: Kind) -> [String] { list(kind).map(\.value) }

    public func allows(_ kind: Kind, _ value: String) -> Bool { list(kind).contains { $0.value == value } }

    /// The label for a value, or the value itself when it isn't in the list.
    public func name(_ kind: Kind, _ value: String) -> String { list(kind).first { $0.value == value }?.name ?? value }

    // MARK: Top-up

    /// Add the models and efforts a session's config options list that aren't known yet. The built-in values
    /// and their labels never change; a new value keeps the adapter's label for a model and its value for an
    /// effort (efforts show as the raw value everywhere). Returns true when something was added.
    @discardableResult
    public func absorb(_ options: [SessionConfigOption]) -> Bool {
        var newModels: [AgentOption] = [], newEfforts: [AgentOption] = []
        for o in options {
            if o.category == "model" || o.id == "model" {
                newModels += o.options.compactMap { Self.clean($0.value).map { AgentOption($0, Self.label($0, o)) } }
            } else if o.category == "thought_level" || o.id == "effort" {
                newEfforts += o.options.compactMap { Self.clean($0.value).map { AgentOption($0, $0) } }
            }
        }
        let changed: Bool = lock.withLock {
            let m = Self.merge(newModels, into: extraModels, builtIn: Self.builtInModels)
            let e = Self.merge(newEfforts, into: extraEfforts, builtIn: Self.builtInEfforts)
            guard m != extraModels || e != extraEfforts else { return false }
            extraModels = m
            extraEfforts = e
            return true
        }
        if changed { write() }
        return changed
    }

    private static func label(_ value: String, _ o: SessionConfigOption) -> String {
        let n = o.options.first { $0.value == value }?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? value : String(n.prefix(60))
    }

    /// A value worth keeping: not blank, short, one line.
    private static func clean(_ v: String) -> String? {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 100, !t.contains("\n") else { return nil }
        return t
    }

    static func merge(_ seen: [AgentOption], into extras: [AgentOption], builtIn: [AgentOption]) -> [AgentOption] {
        var out = extras
        for o in seen where !builtIn.contains(where: { $0.value == o.value }) && !out.contains(where: { $0.value == o.value }) {
            out.append(o)
        }
        return Array(out.suffix(maxExtras))
    }

    private static func decode(_ v: JSONValue?) -> [AgentOption] {
        Array((v?.arrayValue ?? []).compactMap { e -> AgentOption? in
            guard let value = e["value"]?.stringValue.flatMap(clean) else { return nil }
            return AgentOption(value, e["name"]?.stringValue ?? value)
        }.prefix(maxExtras))
    }

    private func write() {
        guard let file else { return }
        let (m, e) = lock.withLock { (extraModels, extraEfforts) }
        func enc(_ l: [AgentOption]) -> JSONValue { .array(l.map { ["value": .string($0.value), "name": .string($0.name)] }) }
        let json: JSONValue = ["models": enc(m), "efforts": enc(e)]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(json.compactString.utf8).write(to: file, options: .atomic)
    }
}
