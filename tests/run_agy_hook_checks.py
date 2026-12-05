"""agy (Antigravity CLI) hooks in the notch, 2026-11-21: the production question conversion compiled with the real
models (no app, no network), plus the routing and session rules checked in the source."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
manager = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
server = (root / 'ClangNotch/Core/Hooks/HookHTTPServer.swift').read_text()
receiver = (root / 'ClangNotch/Core/Hooks/HookReceiver.swift').read_text()


def block(source, marker):
    start = source.index(marker)
    brace = source.index('{', start)
    depth, end = 1, brace + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


# routing: /agy-hook is its own route, never held (agy cannot take an answer from outside)
assert 'if path.hasSuffix("/agy-hook") {\n            return .agyHook' in server
assert 'case .agyHook:' in receiver and 'handleAgyHook(json: json)' in receiver
agy_case = receiver[receiver.index('case .agyHook:'):receiver.index('case .agyQuestionHook:')]
assert 'request.reply' not in agy_case
# agy rows: no JSONL watcher, activity from hook time, dropped with the process, jump by agy's pid
assert 'where session.remoteHost == nil && !session.isAgy' in manager
assert 'session.remoteHost != nil || session.isAgy' in manager
assert 'session.isAgy && (session.pid <= 0 || kill(pid_t(session.pid), 0) != 0 && errno == ESRCH)' in manager
assert 'CmuxJump.commands(cli: Self.cmuxCLI, surface: surface, workspace: workspace)' in manager
assert 'Self.cmuxWorkspace(of: surface) ?? targetSession.agyWorkspaceId' in manager
assert 'if name.contains("ask_user_via_notch") { return }' in manager
assert 'if path.hasSuffix("/agy-question-hook") {' in server and 'route == .agyQuestionHook' in server
assert 'if targetSession.isAgy {' in manager and 'SessionAppResolver.terminal(pid: pid_t(targetSession.pid))' in manager
handler = block(manager, 'func handleAgyHook(json:')
assert 'json["lastUserInput"]' not in handler and 'hook["prompt"]' not in handler, 'no user text in the notch'
assert 'agyQuestionAnswer(for: request) == nil ? claudeQuestionAnswer(for: request) : nil' in (root / 'ClangNotch/Views/Notch/ClangNotchContentView.swift').read_text()
assert 'json["turnKey"]' in handler and 'json["failed"] as? Bool == true' in handler
for needle in ['case "PreInvocation":', 'mapped = "UserPromptSubmit"', 'name == "ask_question"',
               'reason == "NO_TOOL_CALL" || reason.isEmpty ? "Stop" : "Interrupted"', 'entrypoint: .terminal']:
    assert needle in handler, needle

convert = block(manager, 'static func agyQuestionInput(')
fixture = '''import Foundation
func L(_ korean: String, _ english: String) -> String { korean }
enum Conv {
''' + convert + '''
}
@main struct Checks {
static func main() {
    // agy's own shape: options are plain strings
    let args: [String: Any] = ["questions": [
        ["question": "어느 색으로 할까요?", "options": ["빨강", "파랑"]],
        ["question": "고를 것", "options": ["가", ["label": "나", "description": "설명"]], "multiSelect": true],
        ["options": ["질문 없음"]]]]
    let input = Conv.agyQuestionInput(args)
    let request = ClaudeInputRequest(id: "t1", input: input)
    precondition(request.questions.count == 2, "a question without text is dropped")
    precondition(request.questions[0].question == "어느 색으로 할까요?")
    precondition(request.questions[0].options.map(\\.label) == ["빨강", "파랑"])
    precondition(request.questions[1].options.map(\\.label) == ["가", "나"])
    precondition(request.questions[1].multiSelect == true && request.questions[0].multiSelect == false)
    precondition(Conv.agyQuestionInput(nil)["questions"] as? [Any] != nil)
    precondition(ClaudeInputRequest(id: "t2", input: Conv.agyQuestionInput(["x": 1])).questions.isEmpty)
    // the agy session marker
    let s = ClaudeSession(pid: 42, workspaceFolders: ["/w#c"], ideName: ClaudeSession.agyIDEName)
    precondition(s.isAgy && s.remoteHost == nil)
    precondition(!ClaudeSession(pid: 1, workspaceFolders: ["/w"], ideName: "SSH host", remoteHost: "host").isAgy)
    // cmux jump arguments (no real focus); answers checked below after parse
    let body = try! JSONSerialization.data(withJSONObject: ["conversationId": "c", "requestId": "r", "pid": 4242,
        "surfaceId": "70A834F2-1B19-46B8-9653-E50CC4529D5C", "workspaceId": "not-a-uuid",
        "questions": [["id": "a", "question": "Q", "options": ["x", "y"], "multiSelect": false]]])
    let parsed = AgyQuestionAnswers.parse(body)!
    precondition(parsed.surfaceId == "70A834F2-1B19-46B8-9653-E50CC4529D5C" && parsed.workspaceId == nil && parsed.ids == ["a"])
    for bad: [String: Any] in [["conversationId": "c", "requestId": "r", "pid": 1, "questions": [["id": "a", "question": "Q"]]],
                               ["conversationId": "c", "requestId": "r", "pid": 4242, "questions": [["id": "a", "question": "Q"], ["id": "a", "question": "Q2"]]],
                               ["conversationId": "c", "requestId": "r", "pid": 4242, "questions": [["id": "a", "question": "Q", "options": ["x", "x"]]]],
                               ["conversationId": "c", "requestId": " ", "pid": 4242, "questions": [["id": "a", "question": "Q"]]]] {
        precondition(AgyQuestionAnswers.parse(try! JSONSerialization.data(withJSONObject: bad)) == nil)
    }
    // single / multi / typed (Korean, with commas) / unanswered, from the card's own answers
    let multiBody = try! JSONSerialization.data(withJSONObject: ["conversationId": "c", "requestId": "m", "pid": 4242,
        "questions": [["id": "s", "question": "하나", "options": ["가", "나"]],
                      ["id": "m", "question": "여럿", "options": ["A", "B", "A, B"], "multiSelect": true]]])
    let multi = AgyQuestionAnswers.parse(multiBody)!
    func sent(_ a: [Int: AgentAnswer]) -> [Any]? {
        AgyQuestionAnswers.payload(multi, answers: a).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["answers"]
            .flatMap { ($0 as? [[String: Any]])?.map { $0["answer"]! } }
    }
    let picked = sent([0: AgentAnswer(options: [1]), 1: AgentAnswer(options: [2, 0])])!
    precondition(picked[0] as? String == "나" && picked[1] as? [String] == ["A", "A, B"])
    let typed = sent([0: AgentAnswer(text: " 직접, 한글 "), 1: AgentAnswer(text: "A, B")])!
    precondition(typed[0] as? String == "직접, 한글" && typed[1] as? String == "A, B", "typed text never becomes options")
    precondition(sent([0: AgentAnswer(options: [0, 1]), 1: AgentAnswer(options: [0])]) == nil, "two picks for a single question")
    precondition(sent([0: AgentAnswer(options: [0])]) == nil && sent([0: AgentAnswer(text: "  "), 1: AgentAnswer(options: [0])]) == nil)
    precondition(sent([0: AgentAnswer(options: [5]), 1: AgentAnswer(options: [0])]) == nil)
    let empty = try! JSONSerialization.jsonObject(with: AgyQuestionAnswers.empty(parsed)) as! [String: Any]
    precondition((empty["answers"] as! [Any]).isEmpty && empty["requestId"] as? String == "r")
    let cli = "/Applications/cmux.app/Contents/Resources/bin/cmux"
    let surface = "70A834F2-1B19-46B8-9653-E50CC4529D5C", ws = "5A7D174A-C5ED-4F76-8ADA-2AC4124E3DCD"
    precondition(CmuxJump.commands(cli: cli, surface: surface, workspace: ws) == [
        [cli, "select-workspace", "--workspace", ws], [cli, "focus-panel", "--panel", surface, "--workspace", ws]])
    precondition(CmuxJump.commands(cli: cli, surface: surface, workspace: nil) == [[cli, "focus-panel", "--panel", surface]])
    precondition(CmuxJump.commands(cli: cli, surface: "--help", workspace: ws).isEmpty, "never a non-UUID argument")
    print("PASS: agy answers (single, multi, typed text kept as text, unanswered, request checks, empty), cmux jump arguments; agy question conversion (string and labelled options, multi-select, empty), agy session marker, routing and session rules")
}
}
'''
with tempfile.TemporaryDirectory(prefix='agy-hook-checks-') as folder:
    source = Path(folder) / 'Checks.swift'
    source.write_text(fixture)
    binary = Path(folder) / 'checks'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root / 'ClangNotch/Models/AgentInputModels.swift'),
                    str(root / 'ClangNotch/Models/ClaudeCodeModels.swift'), str(source), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
