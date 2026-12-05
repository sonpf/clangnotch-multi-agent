import Foundation

/// Routes selected notch dropdown answers back to Codex terminal or app sessions.
///
/// A terminal (TUI) thread can ask `request_user_input_async` too, and the Codex app's IPC
/// socket doesn't hold those threads: `thread-follower-start-turn` for one waits 10 s and ends in
/// `no-client-found`, so the pick never arrived. The reply is the thread's next user message.
/// `codex queue` delivered it only after the running turn (2026-11-16), so a terminal thread now
/// gets it typed into its own prompt (`CodexTerminalInput`), which reaches the running turn.
enum CodexQuestionRoute: Equatable {
    /// A Codex app thread's async question: the app's IPC socket (`CodexAppIPC`).
    case app
    /// A terminal thread's async question: typed into its terminal (`CodexTerminalInput`).
    case terminal
    /// A terminal thread's `request_user_input` (Plan mode): the shared daemon (`CodexDaemonIPC`).
    case daemon

    static func route(isAsync: Bool, isTerminalThread: Bool) -> CodexQuestionRoute {
        guard isAsync else { return .daemon }
        return isTerminalThread ? .terminal : .app
    }

    /// Whether the notch offers the options as buttons. Each way in must be there, or a tap
    /// would look sent and go nowhere; without one the dropdown says to answer in Codex.
    static func canAnswer(isAsync: Bool, isTerminalThread: Bool,
                          terminalAvailable: Bool, daemonAvailable: Bool) -> Bool {
        switch route(isAsync: isAsync, isTerminalThread: isTerminalThread) {
        case .app: return true
        case .terminal: return terminalAvailable
        // The app's own Plan mode questions have no way in.
        case .daemon: return isTerminalThread && daemonAvailable
        }
    }

    /// What the card shows after a pick for a terminal thread: typed in, refused (with why, the
    /// options stay buttons), or not known. The card goes once the reply is in the transcript.
    enum Sent: Equatable {
        case delivered
        /// In the prompt, submit not confirmed: the user may need to press Enter there.
        case notSubmitted
        case unconfirmed
        case refused(String)

        /// Whether the options stop being buttons: only a refusal lets the user pick again.
        var blocksAnswer: Bool {
            if case .refused = self { return false }
            return true
        }
    }

    static func sent(_ result: CodexTerminalInput.Result) -> Sent {
        switch result {
        case .sent: return .delivered
        case .notSubmitted: return .notSubmitted
        case .unknown: return .unconfirmed
        case .refused(let why): return .refused(why)
        }
    }

    /// The InFlight outcome for a terminal send: a refusal frees the question, an unknown keeps it.
    static func outcome(_ result: CodexTerminalInput.Result) -> CodexAppIPC.Outcome {
        switch result {
        case .sent: return .accepted
        // The line is in the prompt: never send it again from the notch.
        case .notSubmitted, .unknown: return .unknown
        case .refused: return .refused
        }
    }

    /// Which parts of the question view's footer are drawn. The sent line is its own row, so the
    /// NEEDS YOU 카드's go-to-session button (`onOpen`) can't hide it (2026-11-16 review).
    struct Footer: Equatable {
        var sentNote: Bool
        var openButton: Bool
        /// "다른 답은 …에서" / "…에서 응답"
        var hint: Bool
        var sendButton: Bool
        var goButton: Bool
    }

    static func footer(hasSubmit: Bool, hasSentNote: Bool, hasOpen: Bool, hasGo: Bool, answersOnTap: Bool,
                       sentBlocks: Bool = true) -> Footer {
        let interactive = hasSubmit && !(hasSentNote && sentBlocks)
        return Footer(sentNote: hasSentNote, openButton: hasOpen, hint: !hasOpen && !hasSentNote,
                      sendButton: interactive && !answersOnTap, goButton: hasGo)
    }

    /// Questions whose answer is on its way, so a second tap can't send it twice. Only a
    /// `.refused` send (nothing went out) frees the question for another try; `.unknown` may
    /// have been delivered and stays taken.
    struct InFlight {
        private(set) var ids: Set<String> = []

        /// False when this question's answer is already on its way.
        mutating func begin(_ id: String) -> Bool {
            ids.insert(id).inserted
        }

        mutating func finish(_ id: String, _ outcome: CodexAppIPC.Outcome) {
            if case .refused = outcome { ids.remove(id) }
        }
    }
}

/// `codex queue --thread <id> --message <text>`: the CLI's documented way to queue a user
/// message for an existing session; the terminal holding the thread picks it up. A thread id
/// no session has fails at once (exit 1, "no rollout found") without queueing anything.
enum CodexQueueCLI {
    /// The native CLI. The standalone install first: `codex` on PATH can be a wrapper or a
    /// terminal shim that starts a TUI instead.
    static func binary(home: String = NSHomeDirectory(),
                       isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        [home + "/.codex/packages/standalone/current/bin/codex",
         "/opt/homebrew/bin/codex",
         "/usr/local/bin/codex"].first(where: isExecutable)
    }

    /// Queues `text` as the thread's next user message. Blocks; call off the main thread.
    static func queue(threadId: String, text: String, binary: String? = binary(),
                      timeout: TimeInterval = 10) -> CodexAppIPC.Outcome {
        // Only an exact id: `--thread` also takes a session name, which could match another thread.
        guard let binary, UUID(uuidString: threadId) != nil else { return .refused }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["queue", "--thread", threadId, "--message", text]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .refused }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            // It may have queued already; never send this answer again.
            process.terminate()
            return .unknown
        }
        return process.terminationStatus == 0 ? .accepted : .refused
    }

}

extension CodexQuestionRoute {
    /// Each answered question in order, by index (two questions worded alike stay apart): its text,
    /// the one picked option for the terminal's number, and the answer that goes back. An unanswered
    /// or whitespace-only question is left out, so the caller sends only when every one is there.
    static func picked(_ questions: [AgentInputQuestion], answers: [Int: AgentAnswer])
        -> [(index: Int, question: String, option: Int?, answer: String)] {
        questions.enumerated().compactMap { index, question in
            guard let answer = answers[index], let value = answer.value(for: question) else { return nil }
            return (index: index, question: question.question, option: answer.option(for: question), answer: value)
        }
    }
}
