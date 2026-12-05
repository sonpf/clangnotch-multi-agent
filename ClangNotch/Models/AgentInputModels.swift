import Foundation

struct AgentInputOption: Equatable {
    let label: String
    let description: String
}

struct AgentInputQuestion: Equatable {
    let header: String
    let question: String
    let options: [AgentInputOption]
    var multiSelect = false
}


/// A turn that just finished normally; the 완료 드롭다운 shows it and the Done wing opens its session.
struct CompletedTurn: Equatable {
    let id = UUID()
    let sessionId: String
    /// The final answer text as written; `headline` is what the dropdown shows.
    let answer: String
    let elapsed: TimeInterval?

    /// First line of the answer that has words in it, with Markdown markers stripped.
    var headline: String? {
        for line in answer.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*>-`_ \t"))
            if !text.isEmpty { return text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        }
        return nil
    }
}

/// What an editing tool changed, for the 세션 화면's diff: the removed and added lines,
/// taken from the tool's own input (no file is read), capped so history stays small.
struct ToolChange: Equatable {
    enum Kind { case removed, added }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    let file: String
    let lines: [Line]

    static let maxLines = 60
    private static let maxLineLength = 200

    /// Claude's Edit, MultiEdit and Write.
    static func claude(toolName: String, input: Any?) -> ToolChange? {
        guard let input = input as? [String: Any], let path = input["file_path"] as? String else { return nil }
        var lines: [Line] = []
        switch toolName {
        case "Edit":
            lines = edit(input["old_string"] as? String, input["new_string"] as? String)
        case "MultiEdit":
            for edit in input["edits"] as? [[String: Any]] ?? [] {
                lines += self.edit(edit["old_string"] as? String, edit["new_string"] as? String)
            }
        case "Write":
            lines = split(input["content"] as? String, .added)
        default:
            return nil
        }
        return make(file: path, lines: lines)
    }

    /// Codex's patch: `*** Update File:` headers and +/- lines. Newer Codex calls it from
    /// inside an `exec` script (`tools.apply_patch("*** Begin Patch\\n…")`), escaped as a
    /// string literal, so the patch is cut out and unescaped first.
    static func patch(_ text: String) -> ToolChange? {
        guard let start = text.range(of: "*** Begin Patch") else { return nil }
        var body = String(text[start.lowerBound...])
        if let end = body.range(of: "*** End Patch") { body = String(body[..<end.upperBound]) }
        if !body.contains("\n") {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        var file = ""
        var lines: [Line] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                if file.isEmpty { file = String(line.dropFirst(prefix.count)) }
            }
            if line.hasPrefix("+"), !line.hasPrefix("+++") {
                lines.append(Line(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                lines.append(Line(kind: .removed, text: String(line.dropFirst())))
            }
        }
        return make(file: file, lines: lines)
    }

    private static func edit(_ old: String?, _ new: String?) -> [Line] {
        split(old, .removed) + split(new, .added)
    }

    private static func split(_ text: String?, _ kind: Kind) -> [Line] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map {
            Line(kind: kind, text: String($0.prefix(maxLineLength)))
        }
    }

    private static func make(file: String, lines: [Line]) -> ToolChange? {
        guard !lines.isEmpty else { return nil }
        return ToolChange(file: file, lines: Array(lines.prefix(maxLines)))
    }
}

/// One question's answer from the notch, kept by the question's index so two questions with the
/// same wording never share an answer: the picked options, or typed text for a question without
/// options (Codex `request_user_input_async` may leave them out, 2026-11-17).
struct AgentAnswer: Equatable {
    var options: [Int] = []
    var text: String? = nil

    /// What goes back for `question`: the picked labels, or the typed text without the spaces and
    /// line breaks around it. Nil while unanswered; whitespace alone is no answer.
    func value(for question: AgentInputQuestion) -> String? {
        if question.options.isEmpty {
            let typed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? nil : typed
        }
        let labels = options.sorted().filter { question.options.indices.contains($0) }.map { question.options[$0].label }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    /// The one picked option, for the terminal's "N. " number; nil for typed text or several picks.
    func option(for question: AgentInputQuestion) -> Int? {
        guard !question.options.isEmpty, options.count == 1, let only = options.first,
              question.options.indices.contains(only) else { return nil }
        return only
    }
}

/// Claude's hook addresses answers by question text, not by index. Reject ambiguous requests
/// rather than silently merging answers. Keep the original questions in the hook payload.
enum ClaudeQuestionAnswers {
    static func supports(_ questions: [AgentInputQuestion]) -> Bool {
        !questions.isEmpty && Set(questions.map(\.question)).count == questions.count &&
        questions.allSatisfy { question in
            !question.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            Set(question.options.map(\.label)).count == question.options.count
        }
    }

    static func value(_ answer: AgentAnswer, for question: AgentInputQuestion) -> String? {
        if let text = answer.text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard question.multiSelect || answer.options.count <= 1,
              answer.options.allSatisfy({ question.options.indices.contains($0) }) else { return nil }
        return answer.value(for: question)
    }

    static func payload(input: [String: Any], questions: [AgentInputQuestion], answers: [String: Any], hookEvent: String = "PermissionRequest") -> Data? {
        guard supports(questions), Set(answers.keys) == Set(questions.map(\.question)) else { return nil }
        var normalized: [String: String] = [:]
        for question in questions {
            guard let text = answers[question.question] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            normalized[question.question] = text
        }
        var updated = input
        updated["answers"] = normalized
        let output: [String: Any]
        switch hookEvent {
        case "PreToolUse":
            output = ["hookEventName": hookEvent, "permissionDecision": "allow", "updatedInput": updated]
        case "PermissionRequest":
            output = ["hookEventName": hookEvent, "decision": ["behavior": "allow", "updatedInput": updated]]
        default: return nil
        }
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output])
    }
}
