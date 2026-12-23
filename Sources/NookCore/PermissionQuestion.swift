import Foundation

/// One multiple-choice question of an `AskUserQuestion` tool call.
public struct PermissionQuestion: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let label: String
        public let description: String?

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public let question: String
    /// Short label, e.g. "Framework".
    public let header: String?
    public let options: [Option]
    public let multiSelect: Bool

    public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }

    /// The tool input's questions. Empty unless every one of them can be answered from a list
    /// (Claude Code needs an answer to all).
    static func decode(_ input: [String: Any]) -> [PermissionQuestion] {
        guard let list = input["questions"] as? [[String: Any]], !list.isEmpty else { return [] }
        var questions: [PermissionQuestion] = []
        for item in list {
            guard let text = item["question"] as? String, !text.isEmpty,
                  let rawOptions = item["options"] as? [[String: Any]]
            else { return [] }
            let options = rawOptions.compactMap { option -> Option? in
                guard let label = option["label"] as? String, !label.isEmpty else { return nil }
                return Option(label: label, description: nonEmpty(option["description"]))
            }
            guard !options.isEmpty else { return [] }
            questions.append(PermissionQuestion(question: text, header: nonEmpty(item["header"]), options: options,
                                                multiSelect: (item["multiSelect"] as? Bool) ?? false))
        }
        return questions
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// The answer Claude Code expects for the picked options: their labels in list order, joined with commas.
    public func answer(picked: Set<Int>) -> String {
        options.indices.filter { picked.contains($0) }.map { options[$0].label }.joined(separator: ", ")
    }
}
