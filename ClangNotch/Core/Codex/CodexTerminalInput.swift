import CryptoKit
import Darwin
import Foundation

/// Pastes a picked answer into the terminal running a Codex (TUI) thread and presses its submit key, so
/// it reaches the turn running now as the user's own message (2026-11-16, user: "노치답을 번호로").
/// `codex queue` only delivers once that turn ends, which looked like 보내기 did nothing.
///
/// Safety: the target is the exact tab and process the thread runs in, and only while that tab
/// shows this thread; `cmux send` without `--force` refuses by itself when the prompt holds a
/// draft or a question or permission dialog is open (checked inside cmux at the moment it types).
enum CodexTerminalInput {
    struct Target: Equatable {
        let workspace: String
        let surface: String
        let pid: Int32
    }

    enum Result: Equatable {
        case sent
        /// Pasted, but cmux couldn't confirm the submit key: the line may sit in the prompt.
        case notSubmitted
        /// Nothing was typed; the reason is shown on the card.
        case refused(String)
        /// cmux didn't answer in time; it may have typed.
        case unknown
    }

    // MARK: Target

    static let registryPath = NSHomeDirectory() + "/.cmuxterm/codex-hook-sessions.json"
    static let terminalStateFolder = NSHomeDirectory() + "/.codex/lifecycle-state/terminals"

    /// The tab and process `sessionId` runs in, or why there is none to type into.
    /// `liveCodex(pid, startSeconds, startMicroseconds)` must confirm that exact process.
    static func target(sessionId: String,
                       registry: [String: Any]?,
                       terminalState: (String) -> [String: Any]?,
                       liveCodex: (Int32, Int, Int) -> Bool) -> Swift.Result<Target, Refusal> {
        guard let sessions = registry?["sessions"] as? [String: Any],
              let entry = (sessions[sessionId] ?? sessions.first { $0.key.lowercased() == sessionId.lowercased() }?.value)
                as? [String: Any],
              (entry["sessionId"] as? String)?.lowercased() == sessionId.lowercased(),
              let surface = entry["surfaceId"] as? String, !surface.isEmpty,
              let workspace = entry["workspaceId"] as? String, !workspace.isEmpty,
              let pid = (entry["pid"] as? NSNumber)?.int32Value, pid > 1 else {
            return .failure(.noTab)
        }
        guard let seconds = (entry["pidStartSeconds"] as? NSNumber)?.intValue,
              let micros = (entry["pidStartMicroseconds"] as? NSNumber)?.intValue,
              liveCodex(pid, seconds, micros) else {
            return .failure(.notRunning)
        }
        // The tab shows this thread, not another one started in the background from it
        // (lifecycle SessionStart keeps the tab's own thread here; 2026-11-16 비통 fix).
        guard (terminalState(surface)?["session_id"] as? String)?.lowercased() == sessionId.lowercased() else {
            return .failure(.otherThread)
        }
        return .success(Target(workspace: workspace, surface: surface, pid: pid))
    }

    enum Refusal: Error, Equatable {
        case noTab, notRunning, otherThread, tooLong, cmuxMissing, stateUnknown
        case busy
        case failed

        var text: String {
            switch self {
            case .noTab: return L("이 대화가 열린 터미널을 찾지 못했어요", "Couldn't find the terminal running this conversation")
            case .notRunning: return L("그 터미널의 Codex가 실행 중이 아니에요", "Codex isn't running in that terminal")
            case .otherThread: return L("그 터미널은 지금 다른 대화를 보여 주고 있어요", "That terminal shows another conversation now")
            case .tooLong: return L("답이 너무 길어 터미널로 보낼 수 없어요", "The answer is too long to type")
            case .cmuxMissing: return L("cmux를 찾지 못했어요", "cmux wasn't found")
            case .stateUnknown: return L("그 터미널 입력칸 상태를 확인하지 못했어요", "Couldn't read that terminal's prompt")
            case .busy: return L("입력칸에 쓰던 글이 있거나 질문·승인 창이 열려 있어요", "The prompt has a draft or a dialog is open")
            case .failed: return L("터미널로 보내지 못했어요", "Couldn't type it into the terminal")
            }
        }
    }

    static func loadRegistry(path: String = registryPath) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Lifecycle hook's state for a cmux tab, keyed like `session_start.py` does.
    static func loadTerminalState(surface: String, folder: String = terminalStateFolder) -> [String: Any]? {
        let key = sha256Hex(Data(surface.utf8)).prefix(20)
        guard let data = FileManager.default.contents(atPath: folder + "/" + key + ".json") else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The process with this pid is `codex` and started exactly when the registry says.
    static func isLiveCodex(pid: Int32, startSeconds: Int, startMicroseconds: Int) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        let start = info.kp_proc.p_un.__p_starttime
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return name == "codex" && Int(start.tv_sec) == startSeconds && Int(start.tv_usec) == startMicroseconds
    }

    // MARK: Message

    /// Codex's own reply block, the same text `CodexAppIPC.questionReply` builds for the app and the
    /// queue path used (the TUI shows it as "Re:" question and answer, not raw JSON): the tag, a
    /// newline, the JSON items, a newline, the closing tag. Each answer carries the picked option's
    /// number ("2. Astra xhigh로 해요.") and keeps its question id and index. Pasted as is: the paste
    /// path keeps newlines inside one paste and reads no escapes, so backslashes survive.
    static func message(callId: String, questions: [String],
                        answers: [(index: Int, option: Int?, answer: String)]) -> String? {
        let numbered = answers.map { item -> (index: Int, question: String, answer: String) in
            let number = item.option.map { n -> String in
                item.answer.hasPrefix("\(n + 1).") || item.answer.hasPrefix("\(n + 1))") ? "" : "\(n + 1). "
            } ?? ""
            let question = questions.indices.contains(item.index) ? questions[item.index] : ""
            return (index: item.index, question: question, answer: number + item.answer)
        }
        guard let text = CodexAppIPC.questionReply(callId: callId, answers: numbered),
              text.utf8.count <= 64 * 1024 else { return nil }
        return text
    }

    // MARK: Send

    static let cmuxPath = "/Applications/cmux.app/Contents/Resources/bin/cmux"

    /// `cmux paste --submit`: the line through the paste path, then the agent's own submit key, in one
    /// request. Typing text and "\r" with `cmux send` left the line unsent in Codex's prompt (2026-11-16,
    /// first real click). cmux reports `submitted: true` only when the key went; otherwise it warns
    /// "the submit key was not sent" with exit 0. Never retried: a second submit could answer twice.
    /// First our own read of the prompt state: cmux's guard sends anyway when it can't read that
    /// state (tried with the real CLI on a mock socket, 2026-11-16), so unreadable means refuse.
    /// `stillTarget` re-checks, right before typing, that the same Codex process still shows this
    /// conversation in that tab. There is no check inside the typing step itself: cmux can't be told
    /// the expected pid, so a Codex that exits in the last moment is a gap this narrows, not closes.
    static func send(_ text: String, to target: Target, cmux: String = cmuxPath, timeout: TimeInterval = 5,
                     stillTarget: () -> Bool = { true }) -> Result {
        guard FileManager.default.isExecutableFile(atPath: cmux) else { return .refused(Refusal.cmuxMissing.text) }
        switch promptState(target, cmux: cmux, timeout: timeout) {
        case .clear: break
        case .busy: return .refused(Refusal.busy.text)
        case .unreadable: return .refused(Refusal.stateUnknown.text)
        }
        guard stillTarget() else { return .refused(Refusal.notRunning.text) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cmux)
        process.arguments = ["paste", "--workspace", target.workspace, "--surface", target.surface, "--submit", "--", text]
        var environment = ProcessInfo.processInfo.environment
        environment["CMUX_QUIET"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .refused(Refusal.failed.text) }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return .unknown
        }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if process.terminationStatus == 0 {
            return detail.lowercased().contains("submit key was not sent") ? .notSubmitted : .sent
        }
        debugLog("[Codex] cmux paste failed: \(detail.prefix(160))")
        return failure(detail)
    }

    enum PromptState { case clear, busy, unreadable }

    /// `cmux rpc surface.input_state` for the tab (read only). Clear only for this tab and workspace,
    /// a terminal running an agent (not a bare shell after Codex exited), in a known lifecycle, not
    /// waiting on a dialog, with nothing typed.
    static func promptState(_ target: Target, cmux: String, timeout: TimeInterval) -> PromptState {
        guard let params = try? JSONSerialization.data(withJSONObject: ["surface_id": target.surface,
                                                                        "workspace_id": target.workspace]) else { return .unreadable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cmux)
        process.arguments = ["rpc", "surface.input_state", String(decoding: params, as: UTF8.self)]
        var environment = ProcessInfo.processInfo.environment
        environment["CMUX_QUIET"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .unreadable }
        // The state is a few hundred bytes, well within the pipe buffer: wait first so a hung cmux times out.
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return .unreadable
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0,
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (state["surface_id"] as? String)?.lowercased() == target.surface.lowercased(),
              (state["workspace_id"] as? String)?.lowercased() == target.workspace.lowercased(),
              state["terminal"] as? Bool == true,
              state["agent"] as? Bool == true,
              let lifecycle = state["lifecycle"] as? String, ["running", "idle"].contains(lifecycle),
              let waiting = state["waiting_on_human"] as? Bool,
              let blocks = state["blocks_typing"] as? Bool else { return .unreadable }
        return blocks || waiting ? .busy : .clear
    }

    /// Only cmux's own "nothing was sent" proves no keys went in: the user may pick again. Any other
    /// failure may come after `surface.send_text` (e.g. "Socket closed before reply", 2026-11-16 review)
    /// and stays unknown, so the question isn't answered twice.
    static func failure(_ detail: String) -> Result {
        let text = detail.lowercased()
        guard text.contains("nothing was sent") else { return .unknown }
        let busy = ["typing", "draft", "dialog", "question", "permission"]
        return .refused((busy.contains { text.contains($0) } ? Refusal.busy : Refusal.failed).text)
    }

    // MARK: Helpers

    private static func jsonString(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
