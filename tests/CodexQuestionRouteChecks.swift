import Foundation

/// The 질문 드롭다운's Codex answer routing (2026-11-15). Uses stand-in `codex` scripts only:
/// no real thread, queue or Codex socket is touched.
@main
struct CodexQuestionRouteChecks {
    static func main() throws {
        // 1. Each question kind goes its own way; a terminal thread's async question never goes to the app.
        precondition(CodexQuestionRoute.route(isAsync: true, isTerminalThread: true) == .terminal)
        precondition(CodexQuestionRoute.route(isAsync: true, isTerminalThread: false) == .app)
        precondition(CodexQuestionRoute.route(isAsync: false, isTerminalThread: true) == .daemon)
        precondition(CodexQuestionRoute.route(isAsync: false, isTerminalThread: false) == .daemon)

        // 2. Buttons only where the way in exists.
        func can(_ async: Bool, _ tui: Bool, queue: Bool = true, daemon: Bool = true) -> Bool {
            CodexQuestionRoute.canAnswer(isAsync: async, isTerminalThread: tui, terminalAvailable: queue, daemonAvailable: daemon)
        }
        precondition(can(true, false, queue: false, daemon: false), "app async: the app's socket")
        precondition(can(true, true) && !can(true, true, queue: false), "TUI async needs cmux")
        precondition(can(false, true) && !can(false, true, daemon: false), "TUI Plan mode needs the daemon socket")
        precondition(!can(false, false), "app Plan mode: no way in")

        // 2b. A mixed form (2026-11-17): typed text, four options, typed text. Answers stay with their
        // index even when two questions read the same; whitespace alone is no answer.
        let mixed = [AgentInputQuestion(header: "Question", question: "같은 질문", options: []),
                     AgentInputQuestion(header: "Question", question: "에어팟?", options: [
                        AgentInputOption(label: "계속 사용", description: ""),
                        AgentInputOption(label: "반품", description: ""),
                        AgentInputOption(label: "반품", description: ""),
                        AgentInputOption(label: "미정", description: "")]),
                     AgentInputQuestion(header: "Question", question: "같은 질문", options: [])]
        let full: [Int: AgentAnswer] = [0: AgentAnswer(text: "  eSIM 해결\n"), 1: AgentAnswer(options: [2]),
                                        2: AgentAnswer(text: "다른 답")]
        let picked = CodexQuestionRoute.picked(mixed, answers: full)
        precondition(picked.map(\.index) == [0, 1, 2] && picked.map(\.question) == ["같은 질문", "에어팟?", "같은 질문"])
        precondition(picked.map(\.answer) == ["eSIM 해결", "반품", "다른 답"], "trimmed text, picked label")
        precondition(picked.map(\.option) == [nil, 2, nil], "the picked option itself, not the first equal label")
        precondition(CodexQuestionRoute.picked(mixed, answers: [0: AgentAnswer(text: " \n\t"), 1: AgentAnswer(options: [0]),
                                                                2: AgentAnswer(text: "x")]).count == 2, "whitespace is unanswered")
        precondition(CodexQuestionRoute.picked(mixed, answers: [1: AgentAnswer(options: [0])]).count == 1, "unanswered left out")
        precondition(CodexQuestionRoute.picked(mixed, answers: [1: AgentAnswer(options: [9], text: "typed")]).isEmpty,
                     "an option question takes only its options")
        let multi = AgentInputQuestion(header: "Q", question: "q", options: [AgentInputOption(label: "a", description: ""),
                                                                            AgentInputOption(label: "b", description: "")],
                                       multiSelect: true)
        precondition(AgentAnswer(options: [1, 0]).value(for: multi) == "a, b" && AgentAnswer(options: [1, 0]).option(for: multi) == nil)
        // The reply block keeps each index and wording; the terminal numbers only the picked option.
        let block = CodexTerminalInput.message(callId: "call_x", questions: mixed.map(\.question),
                                               answers: picked.map { (index: $0.index, option: $0.option, answer: $0.answer) })!
        let body = block.split(separator: "\n")[1]
        let mixedItems = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [[String: String]]
        precondition(mixedItems.map { $0["answer"]! } == ["eSIM 해결", "3. 반품", "다른 답"], "the picked third option is numbered 3 (not the first equal label); typed text has no number")
        precondition(mixedItems.map { $0["questionItemId"]! } == (0...2).map { "[\"request_user_input_async\",\"call_x\",\($0)]" })

        // 3. A second tap while the first answer is out sends nothing; only `.refused` frees it.
        var inFlight = CodexQuestionRoute.InFlight()
        precondition(inFlight.begin("call_1") && !inFlight.begin("call_1"))
        inFlight.finish("call_1", .accepted)
        precondition(!inFlight.begin("call_1"), "accepted stays taken")
        precondition(inFlight.begin("call_2"))
        inFlight.finish("call_2", .unknown)
        precondition(!inFlight.begin("call_2"), "unknown may have been delivered: stays taken")
        precondition(inFlight.begin("call_3"))
        inFlight.finish("call_3", .refused)
        precondition(inFlight.begin("call_3"), "refused: nothing went out, may try again")

        // 3b. After a terminal send: typed in, refused with why (buttons stay), or unknown (stays taken).
        precondition(CodexQuestionRoute.sent(.sent) == .delivered && CodexQuestionRoute.Sent.delivered.blocksAnswer)
        precondition(CodexQuestionRoute.sent(.unknown) == .unconfirmed && CodexQuestionRoute.Sent.unconfirmed.blocksAnswer)
        precondition(CodexQuestionRoute.sent(.notSubmitted) == .notSubmitted && CodexQuestionRoute.Sent.notSubmitted.blocksAnswer
                     && CodexQuestionRoute.outcome(.notSubmitted) == .unknown, "in the prompt: never sent again from the notch")
        precondition(CodexQuestionRoute.sent(.refused("x")) == .refused("x") && !CodexQuestionRoute.Sent.refused("x").blocksAnswer)
        precondition(CodexQuestionRoute.outcome(.sent) == .accepted && CodexQuestionRoute.outcome(.unknown) == .unknown
                     && CodexQuestionRoute.outcome(.refused("x")) == .refused)

        // 3d. Footer at both places (2026-11-16 review): the sent line shows with the NEEDS YOU 카드's
        //     go button (onOpen) and with the 질문 드롭다운's go button (onGo); no Send once sent.
        let card = CodexQuestionRoute.footer(hasSubmit: true, hasSentNote: true, hasOpen: true, hasGo: false, answersOnTap: false)
        precondition(card.sentNote && card.openButton && !card.hint && !card.sendButton, "NEEDS YOU: \(card)")
        let dropdown = CodexQuestionRoute.footer(hasSubmit: true, hasSentNote: true, hasOpen: false, hasGo: true, answersOnTap: false)
        precondition(dropdown.sentNote && dropdown.goButton && !dropdown.hint && !dropdown.sendButton, "dropdown: \(dropdown)")
        let before = CodexQuestionRoute.footer(hasSubmit: true, hasSentNote: false, hasOpen: false, hasGo: true, answersOnTap: false)
        precondition(!before.sentNote && before.hint && before.sendButton, "before sending: \(before)")
        let refusedCard = CodexQuestionRoute.footer(hasSubmit: true, hasSentNote: true, hasOpen: false, hasGo: true,
                                                    answersOnTap: false, sentBlocks: false)
        precondition(refusedCard.sentNote && refusedCard.sendButton, "refused: note and Send again: \(refusedCard)")
        let single = CodexQuestionRoute.footer(hasSubmit: true, hasSentNote: false, hasOpen: true, hasGo: false, answersOnTap: true)
        precondition(!single.sendButton && single.openButton && !single.hint)

        // 3c. Two questions in one call (화실2, 2026-11-16): one reply carries both, indices 0 and 1.
        let two = CodexAppIPC.questionReply(callId: "call_54a2", answers: [(index: 0, question: "Q1", answer: "1. 새 대화"),
                                                                         (index: 1, question: "Q2", answer: "1. Astra high")])!
        let twoBody = two.components(separatedBy: "\n")[1]
        let twoItems = try JSONSerialization.jsonObject(with: Data(twoBody.utf8)) as! [[String: Any]]
        precondition(twoItems.count == 2)
        for (i, item) in twoItems.enumerated() {
            let id = try JSONSerialization.jsonObject(with: Data((item["questionItemId"] as! String).utf8)) as! [Any]
            precondition(id[1] as? String == "call_54a2" && id[2] as? Int == i)
        }

        // 4. The CLI: the standalone install first, PATH wrappers never.
        let home = "/Users/example"
        precondition(CodexQueueCLI.binary(home: home, isExecutable: { _ in true })
                     == home + "/.codex/packages/standalone/current/bin/codex")
        precondition(CodexQueueCLI.binary(home: home, isExecutable: { $0 == "/opt/homebrew/bin/codex" }) == "/opt/homebrew/bin/codex")
        precondition(CodexQueueCLI.binary(home: home, isExecutable: { $0.hasSuffix("/.local/bin/codex") }) == nil)

        // 5. `codex queue` gets exactly the thread and the reply, as separate arguments.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-route-checks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appendingPathComponent("argv")
        func fake(_ name: String, _ body: String) throws -> String {
            let url = folder.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url.path
        }
        let ok = try fake("ok", "for a in \"$@\"; do printf '%s\\0' \"$a\"; done > '\(record.path)'; exit 0")
        let thread = "01a1df6e-3896-7b13-9acc-30d1d1998979"
        let callId = "call_a70cef58f9014e5e862bbfe4adf0f651"
        let question = "형, 어느 쪽에서 나온 질문이었어요?"
        guard let text = CodexAppIPC.questionReply(callId: callId, answers: [(index: 0, question: question, answer: "1. Codex에서 나온 질문이에요.")]) else {
            preconditionFailure("questionReply")
        }
        precondition(CodexQueueCLI.queue(threadId: thread, text: text, binary: ok) == .accepted)
        let argv = try Data(contentsOf: record).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        precondition(argv == ["queue", "--thread", thread, "--message", text], "argv: \(argv)")

        // The reply is what CodexManager reads back to clear the question once it lands.
        let start = text.range(of: "<send_user_message_question_reply>\n")!, end = text.range(of: "\n</send_user_message_question_reply>")!
        let items = try JSONSerialization.jsonObject(with: Data(text[start.upperBound..<end.lowerBound].utf8)) as! [[String: Any]]
        let itemId = try JSONSerialization.jsonObject(with: Data((items[0]["questionItemId"] as! String).utf8)) as! [Any]
        precondition(itemId.count == 3 && itemId[0] as? String == "request_user_input_async"
                     && itemId[1] as? String == callId && itemId[2] as? Int == 0)
        precondition(items[0]["question"] as? String == question)

        // 6. Failures: nothing runs for a name instead of an id, a failed CLI is `.refused`,
        //    a CLI that hangs is `.unknown` (never retried).
        try FileManager.default.removeItem(at: record)
        precondition(CodexQueueCLI.queue(threadId: "*훅-만들기", text: text, binary: ok) == .refused)
        precondition(!FileManager.default.fileExists(atPath: record.path), "a session name must not reach the CLI")
        precondition(CodexQueueCLI.queue(threadId: thread, text: text, binary: nil) == .refused)
        let failing = try fake("fail", "exit 1"), hanging = try fake("hang", "exec sleep 30")
        precondition(CodexQueueCLI.queue(threadId: thread, text: text, binary: failing) == .refused)
        precondition(CodexQueueCLI.queue(threadId: thread, text: text, binary: folder.appendingPathComponent("missing").path) == .refused)
        let started = Date()
        precondition(CodexQueueCLI.queue(threadId: thread, text: text, binary: hanging, timeout: 0.5) == .unknown)
        precondition(Date().timeIntervalSince(started) < 5)

        print("PASS: route by question kind and thread owner, buttons only with a way in, one send per question, sent state after a terminal send, footer at both places, two-question reply, codex queue argv, reply format, failures")
    }
}
