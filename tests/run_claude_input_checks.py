"""Exercise extracted production question actions and held-hook delivery; no app or network."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[1]
view = (root / 'ClangNotch/Views/Notch/ClangNotchContentView.swift').read_text()
center = (root / 'ClangNotch/Core/Permission/PermissionRequestCenter.swift').read_text()
def block(source, marker):
    start = source.index(marker)
    brace = source.index('{', start)
    depth = 1
    end = brace + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]
methods = []
for marker in ['private var submits:', 'private var interactive:', 'private var answersOnTap:',
               'private func answer(at', 'private var canSend:', 'private func chooseOther(',
               'private func pick(', 'private func submit(']:
    code = block(view, marker).replace('private ', '')
    if marker.startswith('private func') and 'answer(at' not in marker:
        code = code.replace('func ', 'mutating func ', 1)
    methods.append(code)
fixture = '''import Foundation
func L(_ korean: String, _ english: String) -> String { korean }
enum NotchTextField { static func endTyping() {} }
enum DemoMode { static let isActive = false }
class DemoDriver { static let shared = DemoDriver(); func answer(sessionId: String) {} }
class HookReply { var sent: [Data] = []; func send(_ data: Data?) { if let data { sent.append(data) } } }
class ClaudeCodeManager { static let shared = ClaudeCodeManager(); func finishAgyQuestion(sessionId: String, requestId: String) {} }
struct QuestionActions {
var questions: [AgentInputQuestion]
var onSubmit: (([String: Any]) -> Void)? = nil
var onAnswer: (([Int: AgentAnswer]) -> Void)? = nil
var freeText = false
var allowsOther = true
var sentNote: String? = nil
var sentBlocks = true
var picks: [Int: Set<Int>] = [:]
var texts: [Int: String] = [:]
var other: Set<Int> = []
var submitted = false
''' + '\n'.join(methods) + '\n}\n'
fixture += 'class Center {\n' + block(center,'private struct HeldQuestion').replace('private ','') + '''
var heldQuestions: [String: HeldQuestion] = [:]
var answerableQuestionSessions: Set<String> = []
func stopWatchingIfIdle() {}
func hold(_ input: [String: Any], _ reply: HookReply, hookEvent: String = "PreToolUse") {
 heldQuestions["session"] = HeldQuestion(requestId: "request", hookEvent: hookEvent, input: input, reply: reply, timeout: Task {})
 answerableQuestionSessions.insert("session")
}
'''
for marker in ['func questionToken(', 'func answerQuestion(', 'private func dropQuestion(']:
    fixture += block(center,marker).replace('private ','') + '\n'
fixture += '}\n'
fixture += '''
@main struct Checks {
static func main() {
let opts: [[String: Any]] = [["label":"A","description":"first"],["label":"B","description":"second"]]
let input: [String: Any] = ["questions":[
 ["question":"선택", "options":opts],
 ["question":"직접", "options":opts],
 ["question":"복수", "options":opts,"multiSelect":true]], "metadata":["source":"fixture"]]
let questions = ClaudeInputRequest(id:"request",input:input).questions
let center = Center(); let reply = HookReply(); center.hold(input,reply)
precondition(center.questionToken(sessionId:"session",requestId:"old",questions:questions) == nil)
// Missing/blank IDs cannot let an old view acquire the replacement request's token.
for invalidID: String? in [nil, "", " ", "\\t\\n"] {
 center.heldQuestions["session"]!.requestId = invalidID
 for viewID in ["old-unrelated", "request", "", " ", "\\t\\n"] {
  precondition(center.questionToken(sessionId:"session",requestId:viewID,questions:questions) == nil)
 }
 precondition(reply.sent.isEmpty)
}
center.heldQuestions["session"]!.requestId = "request"
precondition(center.questionToken(sessionId:"session",requestId:"",questions:questions) == nil)
precondition(center.questionToken(sessionId:"session",requestId:" request ",questions:questions) == nil)
let token = center.questionToken(sessionId:"session",requestId:"request",questions:questions)!
var actions = QuestionActions(questions:questions,onSubmit: { answers in
 center.answerQuestion(sessionId:"session",token:token,answers:answers)
})
precondition(!actions.canSend)
actions.pick(0,in:0,multiSelect:false)
actions.pick(1,in:0,multiSelect:false) // select, then revise before Send
precondition(reply.sent.isEmpty && actions.picks[0] == [1])
actions.chooseOther(1); actions.texts[1] = "  "
actions.pick(0,in:2,multiSelect:true); actions.pick(1,in:2,multiSelect:true)
precondition(!actions.canSend)
actions.texts[1] = "  빠른 한글 abc123  "
precondition(actions.canSend)
actions.submit(); actions.submit()
precondition(reply.sent.count == 1 && actions.submitted)
let body = try! JSONSerialization.jsonObject(with:reply.sent[0]) as! [String:Any]
let specific = body["hookSpecificOutput"] as! [String:Any]
precondition(specific["hookEventName"] as? String == "PreToolUse")
precondition(specific["permissionDecision"] as? String == "allow" && specific["decision"] == nil)
let updated = specific["updatedInput"] as! [String:Any]
let answers = updated["answers"] as! [String:String]
precondition(answers == ["선택":"B", "직접":"빠른 한글 abc123", "복수":"A, B"])
precondition(NSDictionary(dictionary:updated["metadata"] as! [String:Any]) == NSDictionary(dictionary:input["metadata"] as! [String:Any]))
precondition(NSArray(array: updated["questions"] as! [Any]) == NSArray(array: input["questions"] as! [Any]))
center.answerQuestion(sessionId:"session",token:token,answers:answers)
precondition(reply.sent.count == 1)
let replacement = HookReply(); center.hold(input,replacement)
center.answerQuestion(sessionId:"session",token:token,answers:answers)
precondition(replacement.sent.isEmpty, "stale request cannot answer replacement")
let newToken = center.questionToken(sessionId:"session",requestId:"request",questions:questions)!
center.answerQuestion(sessionId:"session",token:newToken,answers:["선택":"B"])
precondition(replacement.sent.isEmpty, "incomplete payload remains pending")
center.answerQuestion(sessionId:"session",token:newToken,answers:answers)
precondition(replacement.sent.count == 1)
var fresh = QuestionActions(questions:questions,onSubmit:{ _ in })
precondition(!fresh.canSend && fresh.texts.isEmpty && fresh.other.isEmpty)
fresh.chooseOther(0); fresh.texts[0] = "직접"
fresh.pick(1,in:0,multiSelect:false)
precondition(ClaudeQuestionAnswers.value(fresh.answer(at:0),for:questions[0]) == "B")
fresh.chooseOther(0)
precondition(fresh.picks[0] == [] && ClaudeQuestionAnswers.value(fresh.answer(at:0),for:questions[0]) == "직접")
fresh.pick(0,in:2,multiSelect:true); fresh.pick(0,in:2,multiSelect:true)
precondition(fresh.picks[2] == [])
let textOnly = AgentInputQuestion(header:"Text",question:"글",options:[])
precondition(ClaudeQuestionAnswers.value(AgentAnswer(text:" 한글 "),for:textOnly) == "한글")
precondition(!ClaudeQuestionAnswers.supports([textOnly,textOnly]))
var duplicate = questions[0]
duplicate = AgentInputQuestion(header:"",question:"중복 선택지",options:[duplicate.options[0],duplicate.options[0]])
precondition(!ClaudeQuestionAnswers.supports([duplicate]))
precondition(ClaudeQuestionAnswers.value(AgentAnswer(options:[99]),for:questions[0]) == nil)
// Codex/next-step legacy action semantics remain single-tap; text on option is ignored.
var legacyCount = 0
var legacy = QuestionActions(questions:[questions[0]],onSubmit:{ _ in legacyCount += 1 },allowsOther:false)
legacy.pick(1,in:0,multiSelect:false)
precondition(legacyCount == 1 && legacy.answersOnTap)
precondition(AgentAnswer(options:[0],text:"ignored").value(for:questions[0]) == "A")
print("PASS: Claude mixed/free text/multi choice, edits, incomplete answers, original input, one-shot hook, stale replacement and legacy flow")
}
}
'''
# Both visible Claude cards retain per-request identity and enable Other; wrap-up is excluded.
assert 'allowsOther: !request.isWrapUp' in view
assert 'onSubmit: claudeInputRequest.flatMap(agyQuestionAnswer(for:)) == nil ? claudeQuestionAnswer : nil' in view and 'allowsOther: true, goTitle: askingSessionOpenTitle' in view  # agy questions answer through onAnswer (2026-11-21)
# agy 질문에도 직접 입력 허용
assert 'allowsOther: !isCodex && claudeInputRequest?.isWrapUp != true' in view
with tempfile.TemporaryDirectory(prefix='claude-input-checks-') as folder:
    source = Path(folder)/'Checks.swift'; source.write_text(fixture)
    binary = Path(folder)/'checks'
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library',
        str(root/'ClangNotch/Models/AgentInputModels.swift'),
        str(root/'ClangNotch/Models/ClaudeCodeModels.swift'),str(source),'-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
