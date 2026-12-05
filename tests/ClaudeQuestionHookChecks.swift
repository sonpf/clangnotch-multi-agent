import Foundation

@main
struct ClaudeQuestionHookChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"permissions":{"defaultMode":"auto","allow":["Read"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo custom"}]}],"Notification":[{"matcher":"permission_prompt","hooks":[{"type":"command","command":"echo notification"}]}]},"customSetting":"keep"}"#.utf8)
        try original.write(to: file)
        try ClaudeQuestionHooks.install(in: directory, port: 4318)
        let installed = try Data(contentsOf: file)
        let json = try JSONSerialization.jsonObject(with: installed) as! [String: Any]
        let originalJSON = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        precondition((json["permissions"] as! NSDictionary).isEqual(to: originalJSON["permissions"] as! [AnyHashable: Any]))
        precondition(json["customSetting"] as? String == "keep")
        let hooks = json["hooks"] as! [String: [[String: Any]]]
        precondition((hooks["Notification"]! as NSArray).isEqual(to: (originalJSON["hooks"] as! [String: Any])["Notification"] as! [Any]))
        precondition(hooks["PreToolUse"]?.first?["matcher"] as? String == "Bash")
        for event in ["PreToolUse", "PostToolUse", "PostToolUseFailure"] {
            let question = hooks[event]!.filter { $0["matcher"] as? String == "AskUserQuestion" }
            precondition(question.count == 1)
            let command = (question[0]["hooks"] as! [[String: Any]])[0]["command"] as! String
            precondition(command.contains("--data-binary @-"))
            if event == "PreToolUse" {
                precondition(command.contains("127.0.0.1:4318/question-hook") && command.contains("--max-time 600"))
                precondition(!command.contains("@- >/dev/null") && command.contains("@- 2>/dev/null"), "must return the answer to Claude")
                precondition((question[0]["hooks"] as! [[String: Any]])[0]["timeout"] as? Int == 605)
            } else {
                precondition(command.contains("127.0.0.1:4318/claude-hook") && command.contains("--max-time 1"))
            }
        }
        // Upgrade the installed one-second, output-discarding PreToolUse hook in place.
        var legacy = json
        var legacyHooks = hooks
        var pre = legacyHooks["PreToolUse"]!
        let questionIndex = pre.firstIndex { $0["matcher"] as? String == "AskUserQuestion" }!
        var handlers = pre[questionIndex]["hooks"] as! [[String: Any]]
        handlers[0]["command"] = "curl -s --max-time 1 http://127.0.0.1:4318/claude-hook --data-binary @- >/dev/null 2>&1 || true # ClangNotch AskUserQuestion"
        handlers[0].removeValue(forKey: "timeout")
        pre[questionIndex]["hooks"] = handlers
        legacyHooks["PreToolUse"] = pre
        let permission: [[String: Any]] = [["hooks": [["type":"command", "command":"permission-original", "timeout":600]]]]
        legacyHooks["PermissionRequest"] = permission
        legacy["hooks"] = legacyHooks
        try JSONSerialization.data(withJSONObject: legacy).write(to: file)
        try ClaudeQuestionHooks.install(in: directory, port: 4318)
        let migrated = try JSONSerialization.jsonObject(with: Data(contentsOf:file)) as! [String:Any]
        let migratedHooks = migrated["hooks"] as! [String:[[String:Any]]]
        precondition((migratedHooks["PreToolUse"]! as NSArray).isEqual(to: hooks["PreToolUse"]!))
        precondition((migratedHooks["PermissionRequest"]! as NSArray).isEqual(to: permission))
        // Restore the fixture baseline for the idempotency and port tests below.
        try installed.write(to: file)
        let backup = file.appendingPathExtension("clangnotch-question-bak")
        precondition((try? Data(contentsOf: backup)) == original)
        try ClaudeQuestionHooks.install(in: directory, port: 4318)
        precondition((try? Data(contentsOf: file)) == installed, "Repeated launches must not duplicate hooks or rewrite settings")
        try ClaudeQuestionHooks.install(in: directory, port: 4320)
        let moved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        for event in ["PreToolUse", "PostToolUse", "PostToolUseFailure"] {
            let groups = (moved["hooks"] as! [String: [[String: Any]]])[event]!
            let question = groups.filter { $0["matcher"] as? String == "AskUserQuestion" }
            precondition(question.count == 1)
            precondition(((question[0]["hooks"] as! [[String: Any]])[0]["command"] as! String).contains("127.0.0.1:4320/" + (event == "PreToolUse" ? "question-hook" : "claude-hook")))
        }
        precondition((try? Data(contentsOf: backup)) == original, "Keep the original settings backup")

        let linked = directory.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("actual-settings.json")
        try original.write(to: target)
        let link = linked.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        try ClaudeQuestionHooks.install(in: linked, port: 4318)
        precondition((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == target.path)
        precondition((try? Data(contentsOf: target)) != original)

        let malformed = Data("invalid settings".utf8)
        try malformed.write(to: file)
        do {
            try ClaudeQuestionHooks.install(in: directory, port: 4318)
            preconditionFailure("Invalid settings must not be replaced")
        } catch {
            precondition((try? Data(contentsOf: file)) == malformed)
        }
        print("PASS: question hook installation, settings preservation, idempotency, port update, backup and symlink")
    }
}
