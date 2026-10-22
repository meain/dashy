import Foundation

// claude-agent-acp turns Claude's AskUserQuestion tool into a form elicitation:
//   question_<n>         string with `oneOf` (single select) or array with `items.anyOf` (multi select)
//   question_<n>_custom  free-text "Other" answer / note
// Options carry `title`, `description`, and an optional preview in
// `_meta["_claude/askUserQuestionOption"].preview`. For a single question the
// question text is the request `message`; otherwise it's the field description.

public struct QuestionOption: Sendable, Hashable, Identifiable {
    public var label: String
    public var description: String?
    public var preview: String?
    public var id: String { label }
}

public struct Question: Sendable, Hashable, Identifiable {
    public var index: Int
    public var key: String
    public var header: String?
    public var question: String
    public var multiSelect: Bool
    public var options: [QuestionOption]
    public var id: String { key }
    public var customKey: String { "\(key)_custom" }
}

public struct QuestionAnswers: Sendable, Hashable {
    public var selections: [String: [String]] = [:]
    public var custom: [String: String] = [:]

    public init() {}

    public mutating func select(_ q: Question, _ label: String) {
        if q.multiSelect {
            var cur = selections[q.key] ?? []
            if let i = cur.firstIndex(of: label) { cur.remove(at: i) } else { cur.append(label) }
            selections[q.key] = cur
        } else {
            selections[q.key] = [label]
        }
    }

    public func isSelected(_ q: Question, _ label: String) -> Bool {
        selections[q.key]?.contains(label) ?? false
    }

    public func isAnswered(_ q: Question) -> Bool {
        !(selections[q.key] ?? []).isEmpty || !(custom[q.key] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }
}

public struct QuestionForm: Sendable, Hashable {
    public var message: String
    public var questions: [Question]

    static let previewKey = "_claude/askUserQuestionOption"

    /// Returns nil when the elicitation isn't shaped like AskUserQuestion.
    public init?(request: ElicitationRequest) {
        guard request.mode == "form", let props = request.requestedSchema?["properties"]?.objectValue else { return nil }
        var qs: [Question] = []
        for (key, schema) in props {
            guard key.hasPrefix("question_"), !key.hasSuffix("_custom"),
                  let idx = Int(key.dropFirst("question_".count)) else { continue }
            let multi = schema["type"]?.stringValue == "array"
            let rawOptions = multi ? schema["items"]?["anyOf"]?.arrayValue : schema["oneOf"]?.arrayValue
            let options: [QuestionOption] = (rawOptions ?? []).compactMap { o in
                guard let label = o["const"]?.stringValue ?? o["title"]?.stringValue else { return nil }
                return QuestionOption(label: label, description: o["description"]?.stringValue,
                                      preview: o["_meta"]?[QuestionForm.previewKey]?["preview"]?.stringValue)
            }
            guard !options.isEmpty else { continue }
            qs.append(Question(index: idx, key: key, header: schema["title"]?.stringValue,
                               question: schema["description"]?.stringValue ?? request.message,
                               multiSelect: multi, options: options))
        }
        guard !qs.isEmpty else { return nil }
        message = request.message
        questions = qs.sorted { $0.index < $1.index }
    }

    public init(message: String, questions: [Question]) {
        self.message = message
        self.questions = questions
    }

    /// Build the `accept` content the adapter folds back into the tool's answers.
    public func content(for answers: QuestionAnswers) -> [String: JSONValue] {
        var c: [String: JSONValue] = [:]
        for q in questions {
            let picks = answers.selections[q.key] ?? []
            if q.multiSelect {
                if !picks.isEmpty { c[q.key] = .array(picks.map { .string($0) }) }
            } else if let p = picks.first {
                c[q.key] = .string(p)
            }
            let custom = (answers.custom[q.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { c[q.customKey] = .string(custom) }
        }
        return c
    }
}

// MARK: - Generic forms (MCP elicitations and anything not shaped like a question)

public struct FormField: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case text
        case number(integer: Bool)
        case boolean
        case choice([QuestionOption])
        case multiChoice([QuestionOption])
    }

    public var key: String
    public var title: String
    public var description: String?
    public var kind: Kind
    public var required: Bool
    public var defaultValue: JSONValue?
    public var id: String { key }
}

public struct GenericForm: Sendable, Hashable {
    public var message: String
    public var fields: [FormField]

    public init(request: ElicitationRequest) {
        message = request.message
        let schema = request.requestedSchema
        let required = Set(schema?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        var fields: [FormField] = []
        for (key, s) in (schema?["properties"]?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            func opts(_ arr: [JSONValue]?) -> [QuestionOption] {
                (arr ?? []).compactMap { o in
                    if let str = o.stringValue { return QuestionOption(label: str) }
                    guard let l = o["const"]?.stringValue ?? o["title"]?.stringValue else { return nil }
                    return QuestionOption(label: l, description: o["description"]?.stringValue)
                }
            }
            let kind: FormField.Kind
            switch s["type"]?.stringValue {
            case "boolean": kind = .boolean
            case "number": kind = .number(integer: false)
            case "integer": kind = .number(integer: true)
            case "array": kind = .multiChoice(opts(s["items"]?["anyOf"]?.arrayValue ?? s["items"]?["enum"]?.arrayValue))
            default:
                if let one = s["oneOf"]?.arrayValue ?? s["enum"]?.arrayValue { kind = .choice(opts(one)) } else { kind = .text }
            }
            fields.append(FormField(key: key, title: s["title"]?.stringValue ?? key, description: s["description"]?.stringValue,
                                    kind: kind, required: required.contains(key), defaultValue: s["default"]))
        }
        self.fields = fields
    }
}

extension QuestionOption {
    public init(label: String) {
        self.label = label
        description = nil
        preview = nil
    }
}
