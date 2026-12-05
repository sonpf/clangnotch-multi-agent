import Foundation

/// Typing a notch pick into a Codex terminal (2026-11-16). Fake registry, fake tab state and a
/// stand-in `cmux` script only: no real terminal, conversation or cmux socket is touched.
@main
struct CodexTerminalInputChecks {
    static func main() throws {
        let sid = "01a1df26-b309-7073-a500-9c8a6aac3884"
        let surface = "76E1264D-D5E3-4E74-8676-AF02C8673E3C", workspace = "E284D67D-7983-4556-99F3-06AA3349C7B9"
        let entry: [String: Any] = ["sessionId": sid, "surfaceId": surface, "workspaceId": workspace,
                                    "pid": 7268, "pidStartSeconds": 1794758806, "pidStartMicroseconds": 437694]
        let registry: [String: Any] = ["sessions": [sid: entry]]
        let ownTab: (String) -> [String: Any]? = { $0 == surface ? ["session_id": sid] : nil }
        let alive: (Int32, Int, Int) -> Bool = { $0 == 7268 && $1 == 1794758806 && $2 == 437694 }

        // 1. Target: only the exact tab and process this thread runs in.
        let ok = CodexTerminalInput.target(sessionId: sid, registry: registry, terminalState: ownTab, liveCodex: alive)
        precondition(ok == .success(.init(workspace: workspace, surface: surface, pid: 7268)), "\(ok)")
        precondition(CodexTerminalInput.target(sessionId: sid, registry: nil, terminalState: ownTab, liveCodex: alive) == .failure(.noTab))
        precondition(CodexTerminalInput.target(sessionId: "01a1e467-cd5d-7d43-902e-0648680da072", registry: registry,
                                               terminalState: ownTab, liveCodex: alive) == .failure(.noTab), "unregistered thread")
        precondition(CodexTerminalInput.target(sessionId: sid, registry: registry, terminalState: ownTab,
                                               liveCodex: { _, _, _ in false }) == .failure(.notRunning), "stale registry / reused pid")
        // A background child thread inherited the parent's tab: the tab shows the parent.
        precondition(CodexTerminalInput.target(sessionId: sid, registry: registry,
                                               terminalState: { _ in ["session_id": "01a1def6-20a7-7c40-b817-0455f9d20e7a"] },
                                               liveCodex: alive) == .failure(.otherThread))
        precondition(CodexTerminalInput.target(sessionId: sid, registry: registry, terminalState: { _ in nil },
                                               liveCodex: alive) == .failure(.otherThread), "unknown tab state")
        var wrongId = entry; wrongId["sessionId"] = "01a1def6-20a7-7c40-b817-0455f9d20e7a"
        precondition(CodexTerminalInput.target(sessionId: sid, registry: ["sessions": [sid: wrongId]], terminalState: ownTab,
                                               liveCodex: alive) == .failure(.noTab))

        // 2. Message: Codex's own reply block (as the app/queue path), option number in "answer",
        //    question id and index kept, backslashes and the question text kept as they are.
        let callId = "call_54a20bc2fabc455297ab2cc105b70560"
        let questions = ["형, 새 대화에서 만들까요?\n둘째 줄", "모델과 생각 깊이는?"]
        func items(_ text: String) throws -> [[String: Any]] {
            precondition(text.hasPrefix("<send_user_message_question_reply>\n") && text.hasSuffix("\n</send_user_message_question_reply>"), text)
            let body = text.dropFirst("<send_user_message_question_reply>\n".count).dropLast("\n</send_user_message_question_reply>".count)
            return try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [[String: Any]]
        }
        let single = CodexTerminalInput.message(callId: callId, questions: [questions[1]],
                                                answers: [(index: 0, option: 1, answer: "Astra xhigh로 해요.")])!
        // Same block the app/queue path builds (key order inside JSON objects may differ).
        let reference = CodexAppIPC.questionReply(callId: callId, answers: [(index: 0, question: questions[1], answer: "2. Astra xhigh로 해요.")])!
        let singleItems = try items(single), referenceItems = try items(reference)
        precondition(NSArray(array: singleItems).isEqual(to: referenceItems), "same reply as the app/queue path")
        precondition(!single.contains("노치 답"), "no extra prefix: the TUI shows it as its own reply")
        let both = CodexTerminalInput.message(callId: callId, questions: questions,
                                              answers: [(index: 0, option: 0, answer: "1. 새 대화에서 만들어 줘요. (Recommended)"),
                                                        (index: 1, option: 0, answer: "1. Astra high로 해요.")])!
        let parsed = try items(both)
        precondition(parsed.count == 2)
        for (i, item) in parsed.enumerated() {
            let id = try JSONSerialization.jsonObject(with: Data((item["questionItemId"] as! String).utf8)) as! [Any]
            precondition(id[0] as? String == "request_user_input_async" && id[1] as? String == callId && id[2] as? Int == i)
        }
        precondition(parsed[0]["answer"] as? String == "1. 새 대화에서 만들어 줘요. (Recommended)", "no double number")
        precondition(parsed[1]["answer"] as? String == "1. Astra high로 해요.")
        precondition(parsed[0]["question"] as? String == questions[0], "question text kept")
        // Backslashes in a label or question survive (paste reads no escapes).
        let slash = CodexTerminalInput.message(callId: callId, questions: ["C:\\temp\\n?"],
                                               answers: [(index: 0, option: 2, answer: "경로 a\\nb")])!
        let slashItem = try items(slash)[0]
        precondition(slashItem["answer"] as? String == "3. 경로 a\\nb" && slashItem["question"] as? String == "C:\\temp\\n?")
        precondition(CodexTerminalInput.message(callId: callId, questions: [""],
                                                answers: [(index: 0, option: 0, answer: String(repeating: "나", count: 30000))]) == nil, "size cap")

        // 3. Send: one cmux send with the exact tab, the line and Enter; never --force.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appendingPathComponent("argv")
        let clearState = "{\"surface_id\":\"\(surface)\",\"workspace_id\":\"\(workspace)\",\"terminal\":true,\"agent\":true,\"lifecycle\":\"running\",\"waiting_on_human\":false,\"blocks_typing\":false,\"state\":\"empty\"}"
        // A stand-in cmux: `rpc` answers the prompt state (clear unless given), `send` runs body.
        func fake(_ name: String, _ body: String, state: String? = nil, rpcExit: Int = 0) throws -> String {
            let url = folder.appendingPathComponent(name)
            let rpc = "if [ \"$1\" = rpc ]; then printf '%s' '\(state ?? clearState)'; exit \(rpcExit); fi\n"
            try "#!/bin/sh\n\(rpc)\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url.path
        }
        let target = CodexTerminalInput.Target(workspace: workspace, surface: surface, pid: 7268)
        let good = try fake("ok", "for a in \"$@\"; do printf '%s\\0' \"$a\"; done > '\(record.path)'; exit 0")
        precondition(CodexTerminalInput.send(both, to: target, cmux: good) == .sent)
        let argv = try Data(contentsOf: record).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        // Paste plus the agent's submit key in one request (typing + "\r" left it unsent, 2026-11-16).
        precondition(argv == ["paste", "--workspace", workspace, "--surface", surface, "--submit", "--", both], "argv: \(argv)")
        precondition(!argv.contains("--force"))
        // Exit 0 with cmux's warning: pasted but the submit key wasn't confirmed (real CLI text).
        let unsubmitted = try fake("unsubmitted", "echo 'warning: text was pasted but the submit key was not sent (unknown)' >&2; exit 0")
        precondition(CodexTerminalInput.send(both, to: target, cmux: unsubmitted) == .notSubmitted)
        // Real cmux messages (captured with the real CLI on a mock socket, 2026-11-16):
        // a draft refuses before send_text and says "nothing was sent" -> refused, may pick again.
        let draft = try fake("draft", "echo 'Error: send: the agent prompt in X holds text someone is typing, so nothing was sent. Retry when the prompt is clear, or pass --force to send anyway.' >&2; exit 1")
        precondition(CodexTerminalInput.send(both, to: target, cmux: draft) == .refused(CodexTerminalInput.Refusal.busy.text))
        let dialog = try fake("dialog", "echo 'Error: send: a permission dialog is open in X, so nothing was sent.' >&2; exit 1")
        precondition(CodexTerminalInput.send(both, to: target, cmux: dialog) == .refused(CodexTerminalInput.Refusal.busy.text))
        // The reply to send_text was lost: the keys may be in. Unknown, never refused (review P1).
        let dropped = try fake("dropped", "echo 'Error: Socket closed before reply' >&2; exit 1")
        precondition(CodexTerminalInput.send(both, to: target, cmux: dropped) == .unknown)
        let gone = try fake("gone", "echo 'Error: not_found: Surface not found' >&2; exit 1")
        precondition(CodexTerminalInput.send(both, to: target, cmux: gone) == .unknown, "not proven unsent")
        let garbled = try fake("garbled", "echo '???' >&2; exit 3")
        precondition(CodexTerminalInput.send(both, to: target, cmux: garbled) == .unknown)
        precondition(CodexTerminalInput.send(both, to: target, cmux: folder.appendingPathComponent("missing").path)
                     == .refused(CodexTerminalInput.Refusal.cmuxMissing.text))
        // Our own read of the prompt first: busy or unreadable refuses before any send.
        let sendRecord = folder.appendingPathComponent("sent")
        let busyState = clearState.replacingOccurrences(of: "\"blocks_typing\":false", with: "\"blocks_typing\":true")
        let busy = try fake("busy", "touch '\(sendRecord.path)'; exit 0", state: busyState)
        precondition(CodexTerminalInput.send(both, to: target, cmux: busy) == .refused(CodexTerminalInput.Refusal.busy.text))
        let rpcDown = try fake("rpcdown", "touch '\(sendRecord.path)'; exit 0", state: "", rpcExit: 1)
        precondition(CodexTerminalInput.send(both, to: target, cmux: rpcDown) == .refused(CodexTerminalInput.Refusal.stateUnknown.text))
        let otherTab = try fake("othertab", "touch '\(sendRecord.path)'; exit 0",
                                state: clearState.replacingOccurrences(of: surface, with: "00000000-0000-0000-0000-000000000000"))
        precondition(CodexTerminalInput.send(both, to: target, cmux: otherTab) == .refused(CodexTerminalInput.Refusal.stateUnknown.text))
        // Codex exited and a bare shell is left, an unknown lifecycle, another workspace, a dialog:
        // nothing is sent (2026-11-16 main review).
        let unsafe: [(String, String)] = [
            ("shell", clearState.replacingOccurrences(of: "\"agent\":true", with: "\"agent\":false")
                .replacingOccurrences(of: "\"lifecycle\":\"running\"", with: "\"lifecycle\":\"unknown\"")),
            ("lifecycle", clearState.replacingOccurrences(of: "\"lifecycle\":\"running\"", with: "\"lifecycle\":\"unknown\"")),
            ("noagent", clearState.replacingOccurrences(of: "\"agent\":true", with: "\"agent\":false")),
            ("workspace", clearState.replacingOccurrences(of: workspace, with: "11111111-1111-1111-1111-111111111111")),
            ("nolifecycle", clearState.replacingOccurrences(of: "\"lifecycle\":\"running\",", with: "")),
        ]
        for (name, state) in unsafe {
            let script = try fake(name, "touch '\(sendRecord.path)'; exit 0", state: state)
            precondition(CodexTerminalInput.send(both, to: target, cmux: script) == .refused(CodexTerminalInput.Refusal.stateUnknown.text), name)
        }
        let waiting = try fake("waiting", "touch '\(sendRecord.path)'; exit 0",
                               state: clearState.replacingOccurrences(of: "\"waiting_on_human\":false", with: "\"waiting_on_human\":true"))
        precondition(CodexTerminalInput.send(both, to: target, cmux: waiting) == .refused(CodexTerminalInput.Refusal.busy.text))
        let idle = try fake("idle", "exit 0", state: clearState.replacingOccurrences(of: "\"lifecycle\":\"running\"", with: "\"lifecycle\":\"idle\""))
        precondition(CodexTerminalInput.send(both, to: target, cmux: idle) == .sent, "idle Codex takes it")
        // Codex exited between the first check and typing: the re-check refuses.
        let late = try fake("late", "touch '\(sendRecord.path)'; exit 0")
        precondition(CodexTerminalInput.send(both, to: target, cmux: late, stillTarget: { false }) == .refused(CodexTerminalInput.Refusal.notRunning.text))
        precondition(!FileManager.default.fileExists(atPath: sendRecord.path), "no send after a busy or unreadable prompt")
        let rpcHang = try fake("rpchang", "touch '\(sendRecord.path)'; exit 0", state: "", rpcExit: 0)
        try "#!/bin/sh\nif [ \"$1\" = rpc ]; then exec sleep 30; fi\ntouch '\(sendRecord.path)'\n".write(toFile: rpcHang, atomically: true, encoding: .utf8)
        let hangStart = Date()
        precondition(CodexTerminalInput.send(both, to: target, cmux: rpcHang, timeout: 0.5) == .refused(CodexTerminalInput.Refusal.stateUnknown.text))
        precondition(Date().timeIntervalSince(hangStart) < 5 && !FileManager.default.fileExists(atPath: sendRecord.path), "hung state read times out, no send")
        let hang = try fake("hang", "exec sleep 30")
        let started = Date()
        precondition(CodexTerminalInput.send(both, to: target, cmux: hang, timeout: 0.5) == .unknown)
        precondition(Date().timeIntervalSince(started) < 5)

        // 4. The real process check: this process is not codex.
        precondition(!CodexTerminalInput.isLiveCodex(pid: getpid(), startSeconds: 0, startMicroseconds: 0))

        print("PASS: exact tab and process, background child and stale entries refused, Codex reply block with option numbers, ids, questions and backslashes kept, size cap, one cmux paste --submit without --force, pasted-but-not-submitted kept apart, prompt pre-check (busy/dialog/shell/unknown lifecycle/other tab or workspace refuse before send), re-check right before typing, only \"nothing was sent\" is refused, dropped reply/unknown errors stay unknown, missing/timeout")
    }
}
