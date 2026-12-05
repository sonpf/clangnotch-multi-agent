"""Real loopback HTTP server + production receiver and question branch; fake sessions/UI only."""
from pathlib import Path
import subprocess, tempfile, socket
root = Path(__file__).resolve().parents[1]
center = (root/'ClangNotch/Core/Permission/PermissionRequestCenter.swift').read_text()
receiver = (root/'ClangNotch/Core/Hooks/HookReceiver.swift').read_text()
def block(source,marker):
 start=source.index(marker); pos=source.index('{',start); depth=1; end=pos+1
 while depth:
  depth+=(source[end]=='{')-(source[end]=='}');end+=1
 return source[start:end]
receive=block(center,'func receive(_ body:')
# Keep the entire production question ingress. Generic tool approvals are outside this fixture.
receive=receive[:receive.index('        guard agent == .claude ?')]+'        reply.send(nil)\n    }'
fixture='''import Foundation
func L(_ korean: String, _ english: String) -> String { korean }
func debugLog(_ message: @autoclosure () -> String) {}
enum DemoMode { static let isActive = false }
class DemoDriver { static let shared = DemoDriver(); func answer(sessionId: String) {} }
struct PermissionRequestItem { enum Agent { case claude, codex } }
@MainActor class AppSettings { static let shared = AppSettings(); var showSourceClaudeCode = true }
@MainActor class UICoordinator { static let shared = UICoordinator(); var isVisible = true }
@MainActor class ClaudeCodeManager {
 static let shared = ClaudeCodeManager()
 struct State { var pendingInputRequests: [ClaudeInputRequest] = [] }
 var sessionStates: [String: State] = [:]
 func sessionId(forTranscript path: String) -> String? { path == "/fixture/claude.jsonl" ? "session" : nil }
 func remoteSessionId(conversation: String) -> String? { nil }
 func handleAgyHook(json: [String: Any]) {}  // /agy-hook (2026-11-21); this check covers the Claude routes
 // agy notch question (2026-11-21): the row is faked; a pid of 999999 plays a row owned by another agy process
 func holdAgyQuestion(_ request: AgyQuestionAnswers.Request) -> String? {
  if request.pid == 999999 { return nil }
  sessionStates["agy"] = .init(pendingInputRequests:[ClaudeInputRequest(id:request.requestId,input:request.input)])
  return "agy"
 }
 var finished: [String] = []
 func finishAgyQuestion(sessionId: String, requestId: String) {
  finished.append(requestId); sessionStates[sessionId]?.pendingInputRequests.removeAll { $0.id == requestId }
 }
}
@MainActor class PermissionRequestCenter {
 static let shared = PermissionRequestCenter()
 static let questionTool = "AskUserQuestion"
 static let passThroughTools: Set<String> = ["ExitPlanMode"]
 static let maxQueued = 6
 static let questionWaitLimit: TimeInterval = 590
 var queue: [Int] = []
 var answerableQuestionSessions: Set<String> = []
'''+block(center,'private struct HeldQuestion').replace('private ','')+'''
 var heldQuestions: [String: HeldQuestion] = [:]
 func watchTranscripts() {}
 func stopWatchingIfIdle() {}
 func receiveNextStep(_ body: Data, reply: HookReply) { reply.send(nil) }
'''
for marker in ['func receiveAgyQuestion(', 'func holdsAgyQuestion(', 'func answerAgyQuestion(', 'func receiveQuestion(', 'private func holdQuestion(', 'func questionToken(', 'func answerQuestion(', 'private func releaseQuestion(', 'private func dropQuestion(']:
 fixture+=block(center,marker).replace('private ','')+'\n'
fixture+=receive+'\n}\n'
fixture+='''@MainActor class Receiver {
 func handleClaudeHook(_ body: Data) {
  let json = try! JSONSerialization.jsonObject(with:body) as! [String:Any]
  guard json["hook_event_name"] as? String == "PreToolUse", json["tool_name"] as? String == "AskUserQuestion",
        let id = json["tool_use_id"] as? String else { return }
  ClaudeCodeManager.shared.sessionStates["session"] = .init(pendingInputRequests:[ClaudeInputRequest(id:id,input:json["tool_input"])])
 }
'''+block(receiver,'private func handle(').replace('private ','')+'\n}\n'
fixture+='''
@main struct Checks {
 @MainActor static func main() async throws {
  let server = HookHTTPServer(); let receiver = Receiver()
  server.onRequest = { request in Task { @MainActor in receiver.handle(request) } }
  try server.start(port: UInt16(CommandLine.arguments[1])!)
  defer { server.stop() }
  try await Task.sleep(for:.milliseconds(100))
  func post(_ path: String, _ json: [String:Any]) async throws -> Data {
   var req = URLRequest(url:URL(string:"http://127.0.0.1:"+CommandLine.arguments[1]+path)!)
   req.httpMethod="POST";req.timeoutInterval=5
   req.httpBody=try JSONSerialization.data(withJSONObject:json)
   req.setValue("application/json",forHTTPHeaderField:"Content-Type")
   return try await URLSession.shared.data(for:req).0
  }
  let input: [String:Any] = ["questions":[["question":"fixture question", "header":"Test", "options":[["label":"A"],["label":"B"]]]]]
  var event: [String:Any] = ["session_id":"fixture", "transcript_path":"/fixture/claude.jsonl", "hook_event_name":"PermissionRequest", "tool_name":"AskUserQuestion", "tool_input":input]
  // Real PermissionRequest shape: no tool_use_id. It returns to Claude, never binds by text.
  let legacy = try await post("/permission-hook",event)
  precondition(legacy.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  // New path rejects wrong event/name/missing/blank IDs before holding anything.
  for id: String? in [nil,""," "] {
   event["hook_event_name"]="PreToolUse";event["tool_use_id"]=id
   let rejected = try await post("/question-hook",event)
   precondition(rejected.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  }
  event["tool_use_id"]="first";event["hook_event_name"]="PostToolUse"
  let wrongEvent = try await post("/question-hook",event)
  precondition(wrongEvent.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  event["hook_event_name"]="PreToolUse";event["tool_name"]="Bash"
  let wrongTool = try await post("/question-hook",event)
  precondition(wrongTool.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  event["tool_name"]="AskUserQuestion"
  AppSettings.shared.showSourceClaudeCode = false
  let hiddenSource = try await post("/question-hook",event)
  precondition(hiddenSource.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  AppSettings.shared.showSourceClaudeCode = true
  UICoordinator.shared.isVisible = false
  let hiddenPanel = try await post("/question-hook",event)
  precondition(hiddenPanel.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  UICoordinator.shared.isVisible = true
  // Unsupported questions must fall back immediately, not hold a hook with no Send button.
  let rawQuestions = input["questions"] as! [[String:Any]]
  var duplicateOptions = rawQuestions[0]
  duplicateOptions["options"] = [["label":"A"],["label":"A"]]
  for badInput: [String:Any] in [["questions":[rawQuestions[0],rawQuestions[0]]],
                               ["questions":[duplicateOptions]], ["questions":[]]] {
   var unsupported = event; unsupported["tool_input"] = badInput
   let fallback = try await post("/question-hook",unsupported)
   precondition(fallback.isEmpty && PermissionRequestCenter.shared.heldQuestions.isEmpty)
  }
  // Exercise the exact command produced by the installer, not just URLSession.
  let configDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:configDir) }
  try ClaudeQuestionHooks.install(in:configDir,port:UInt16(CommandLine.arguments[1])!)
  let config = try JSONSerialization.jsonObject(with:Data(contentsOf:configDir.appendingPathComponent("settings.json"))) as! [String:Any]
  let groups = (config["hooks"] as! [String:Any])["PreToolUse"] as! [[String:Any]]
  let command = (groups[0]["hooks"] as! [[String:Any]])[0]["command"] as! String
  let payload = try JSONSerialization.data(withJSONObject:event)
  let pending = Task.detached { () throws -> Data in
   let process = Process(); process.executableURL=URL(fileURLWithPath:"/bin/sh");process.arguments=["-c",command]
   let inputPipe=Pipe();let outputPipe=Pipe()
   process.standardInput=inputPipe;process.standardOutput=outputPipe
   try process.run()
   inputPipe.fileHandleForWriting.write(payload);try inputPipe.fileHandleForWriting.close()
   let output=outputPipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
   precondition(process.terminationStatus == 0)
   return output
  }
  let center = PermissionRequestCenter.shared
  for _ in 0..<100 where center.heldQuestions["session"] == nil { try await Task.sleep(for:.milliseconds(10)) }
  let question = ClaudeCodeManager.shared.sessionStates["session"]!.pendingInputRequests[0]
  precondition(question.id == "first")
  let token = center.questionToken(sessionId:"session",requestId:question.id,questions:question.questions)!
  precondition(center.questionToken(sessionId:"session",requestId:"stale",questions:question.questions) == nil)
  center.answerQuestion(sessionId:"session",token:token,answers:["fixture question":"한글 fixture"])
  let body = try await pending.value
  let json = try JSONSerialization.jsonObject(with:body) as! [String:Any]
  let output = json["hookSpecificOutput"] as! [String:Any]
  precondition(output["hookEventName"] as? String == "PreToolUse" && output["permissionDecision"] as? String == "allow")
  let updated = output["updatedInput"] as! [String:Any]
  precondition((updated["answers"] as! [String:String])["fixture question"] == "한글 fixture")
  precondition(NSArray(array: updated["questions"] as! [Any]) == NSArray(array: input["questions"] as! [Any]))
  precondition(center.heldQuestions.isEmpty)
  // agy notch question over the real /agy-question-hook route
  let me = Int(ProcessInfo.processInfo.processIdentifier)
  func agyBody(_ pid: Int, _ request: String = "r1") -> [String:Any] {
   ["conversationId":"c1", "requestId":request, "pid":pid, "workspaceId":"5A7D174A-C5ED-4F76-8ADA-2AC4124E3DCD",
    "surfaceId":"70A834F2-1B19-46B8-9653-E50CC4529D5C", "questions":[
     ["id":"q1", "question":"색을 골라 주세요", "options":["빨강, 진한", "파랑"], "multiSelect":true],
     ["id":"q2", "question":"이름", "options":[] as [String], "multiSelect":false]]]
  }
  func answers(_ data: Data) -> [[String:Any]] { ((try? JSONSerialization.jsonObject(with:data)) as? [String:Any])?["answers"] as? [[String:Any]] ?? [["bad":true]] }
  let malformed = try await post("/agy-question-hook", ["requestId":"x"])
  precondition(answers(malformed).isEmpty, "malformed: empty answers at once")
  let otherData = try await post("/agy-question-hook", agyBody(999999))
  let other = try JSONSerialization.jsonObject(with: otherData) as! [String:Any]
  precondition((other["answers"] as! [Any]).isEmpty && other["requestId"] as? String == "r1", "another process's row: empty answers")
  precondition(center.heldQuestions["agy"] == nil)
  let agyPending = Task { try await post("/agy-question-hook", agyBody(me)) }
  for _ in 0..<100 where center.heldQuestions["agy"] == nil { try await Task.sleep(for:.milliseconds(10)) }
  let agyQuestion = ClaudeCodeManager.shared.sessionStates["agy"]!.pendingInputRequests[0]
  precondition(agyQuestion.questions.map(\.question) == ["색을 골라 주세요", "이름"] && agyQuestion.questions[0].multiSelect)
  let agyToken = center.questionToken(sessionId:"agy",requestId:"r1",questions:agyQuestion.questions)!
  precondition(center.holdsAgyQuestion(sessionId:"agy"))
  // the text path (Claude's) never answers an agy question: "A, B" there could have been typed or picked
  center.answerQuestion(sessionId:"agy",token:agyToken,answers:["색을 골라 주세요":"빨강, 진한, 파랑", "이름":"x"])
  precondition(center.heldQuestions["agy"] != nil)
  center.answerAgyQuestion(sessionId:"agy",token:agyToken,answers:[0: AgentAnswer(options:[0,1])])  // incomplete: nothing sent
  precondition(center.heldQuestions["agy"] != nil)
  center.answerAgyQuestion(sessionId:"agy",token:agyToken,answers:[0: AgentAnswer(options:[1,0]), 1: AgentAnswer(text:"  한글 이름 ")])
  let agyData = try await agyPending.value
  let agyAnswer = try JSONSerialization.jsonObject(with: agyData) as! [String:Any]
  precondition(agyAnswer["requestId"] as? String == "r1" && agyAnswer["conversationId"] as? String == "c1")
  let got = agyAnswer["answers"] as! [[String:Any]]
  precondition(got[0]["id"] as? String == "q1" && got[0]["answer"] as? [String] == ["빨강, 진한", "파랑"], "picked options: their labels as a list")
  precondition(got[1]["id"] as? String == "q2" && got[1]["answer"] as? String == "한글 이름")
  // a typed "A, B" in a multi-select question stays one text answer
  let typedPending = Task { try await post("/agy-question-hook", agyBody(me, "r3")) }
  for _ in 0..<100 where center.heldQuestions["agy"] == nil { try await Task.sleep(for:.milliseconds(10)) }
  let typedQuestion = ClaudeCodeManager.shared.sessionStates["agy"]!.pendingInputRequests[0]
  let typedToken = center.questionToken(sessionId:"agy",requestId:"r3",questions:typedQuestion.questions)!
  center.answerAgyQuestion(sessionId:"agy",token:typedToken,answers:[0: AgentAnswer(text:"빨강, 진한, 파랑"), 1: AgentAnswer(text:"이름")])
  let typedData = try await typedPending.value
  let typed = (try JSONSerialization.jsonObject(with: typedData) as! [String:Any])["answers"] as! [[String:Any]]
  precondition(typed[0]["answer"] as? String == "빨강, 진한, 파랑", "typed text is not split into options")
  precondition(center.heldQuestions["agy"] == nil && ClaudeCodeManager.shared.finished == ["r1", "r3"])
  // given back (time limit / answered in agy): empty answers for that request
  let agyGiveBack = Task { try await post("/agy-question-hook", agyBody(me, "r2")) }
  for _ in 0..<100 where center.heldQuestions["agy"] == nil { try await Task.sleep(for:.milliseconds(10)) }
  center.releaseQuestion("agy")
  let backData = try await agyGiveBack.value
  let back = try JSONSerialization.jsonObject(with: backData) as! [String:Any]
  precondition((back["answers"] as! [Any]).isEmpty && back["requestId"] as? String == "r2" && ClaudeCodeManager.shared.finished == ["r1", "r3", "r2"])
  print("PASS: installed shell command stdout and real HTTP question route, no-ID PermissionRequest fallback, malformed ingress rejection, same-event display/hold and PreToolUse response; agy question route: malformed and foreign-row fallback, held answer with multi-select labels and typed text kept apart (typed A, B stays text), text path refused, give-back")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='claude-question-http-') as folder:
 source=Path(folder)/'Checks.swift';source.write_text(fixture);binary=Path(folder)/'checks'
 subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library',
  str(root/'ClangNotch/Core/Hooks/HookHTTPServer.swift'),str(root/'ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift'),str(root/'ClangNotch/Models/ClaudeCodeModels.swift'),
  str(root/'ClangNotch/Models/AgentInputModels.swift'),str(source),'-o',str(binary)],check=True)
 with socket.socket() as sock:
  sock.bind(('127.0.0.1',0));port=sock.getsockname()[1]
 subprocess.run([str(binary),str(port)],check=True,timeout=20)
