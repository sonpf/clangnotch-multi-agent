import SwiftUI
import AppKit

func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed") {
    guard condition() else {
        print("FAIL: \(message)")
        exit(1)
    }
}

@main
struct NotchLayoutChecks {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let expected: [NotchMode: CGFloat] = [
            .ai: 600, .clipboard: 600,
            .volume: 600, .battery: 600, .speed: 600,
            .sidecar: 600, .keyboardLock: 600
        ]
        for (mode, width) in expected {
            check(mode.expandedSize == CGSize(width: width, height: 540))
        }
        check(NotchMode.order(from: "battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "battery,ai")) == Set(NotchMode.allCases))
        check(NotchMode.order(from: "folder,battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "folder,battery,ai")) == Set(NotchMode.allCases))

        // 아이콘 모자: subagents outrank a long turn, and the hard hat comes at two minutes.
        let hatNow = Date()
        var hatState = ClaudeCodeState()
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil, "An idle session wears no hat")
        hatState.turnStartTime = hatNow.addingTimeInterval(-119)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil && ClaudeIconHat.hardhatDue(hatState, now: hatNow) != nil,
              "Under two minutes: no hat yet, and a time to redraw at")
        hatState.turnStartTime = hatNow.addingTimeInterval(-120)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .hardhat && ClaudeIconHat.hardhatDue(hatState, now: hatNow) == nil,
              "Two minutes in: the hard hat")
        let helper = { (id: String) in ClaudeSubagent(id: id, description: "", agentType: "Explore", awaitedToolUseId: nil) }
        hatState.subagents = [helper("a")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .tophat, "Subagents outrank the long turn")
        hatState.subagents = [helper("a"), helper("b"), helper("c")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .wizard, "Three subagents are an orchestra")

        let surface = NotchShape(topCornerRadius: 19, bottomCornerRadius: 24)
            .path(in: CGRect(x: 0, y: 0, width: 420, height: 340))
        check(surface.contains(CGPoint(x: 210, y: 100)))
        check(!surface.contains(CGPoint(x: 5, y: 100)), "Transparent shoulders must pass clicks through")
        check(!surface.contains(CGPoint(x: 20, y: 339)), "Transparent bottom corners must pass through")

        let model = NotchViewModel()
        let closed = model.closedNotchSize
        model.open(size: NotchMode.ai.expandedSize)
        model.resizeOpen(to: NotchMode.keyboardLock.expandedSize)
        check(model.notchState == .open && model.notchSize.width == 600)
        model.peek(duration: nil, additionalHeight: 1000)
        check(model.notchState == .open, "A notification must not replace an open tab")
        model.close()

        model.peek(duration: nil, additionalHeight: 1000, width: openNotchSize.width)
        check(model.notchSize == CGSize(width: 600, height: 340), "Codex questions need the expanded tab width")
        model.close()
        model.peek(duration: nil)
        check(model.notchSize.width == 420, "Other dropdowns must keep their existing width")
        model.close()

        model.peek(duration: 0.04, additionalHeight: 70)
        model.peek(duration: nil, additionalHeight: 1000)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .peeking, "A replaced peek must cancel its old timer")
        check(model.notchSize == CGSize(width: 420, height: 340))
        model.resizeOpen(to: NotchMode.ai.expandedSize)
        check(model.notchSize.width == 420, "Selected tab width must not leak into a question")
        model.close()
        check(model.notchSize == closed)

        model.peek(duration: 0.04)
        model.open(size: NotchMode.sidecar.expandedSize)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .open && model.notchSize.width == 600)
        model.close()
        model.peek(duration: 0.04)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .closed && model.notchSize == closed)

        let questions = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        func request(_ text: String, options: [AgentInputOption] = []) -> CodexInputRequest {
            CodexInputRequest(id: "layout", questions: [AgentInputQuestion(header: "Question", question: text, options: options)])
        }
        let chrome = NotchChromeFixture()
        check(!chrome.baseNotchActive, "A closed idle notch must remain transparent")
        chrome.codexManager.pendingInputRequests = [request("답변 대기")]
        check(chrome.baseNotchActive, "A Codex question must keep the closed notch background visible without active work")
        chrome.settings.showSourceCodex = false
        check(!chrome.baseNotchActive, "A hidden Codex source must not keep the background visible")
        chrome.settings.showSourceCodex = true
        chrome.codexManager.pendingInputRequests.removeAll()
        check(!chrome.baseNotchActive, "Finishing the question must release the idle background")
        chrome.doneFlash = 1
        check(chrome.baseNotchActive, "A Done flash must draw the closed notch background after work ends")
        chrome.doneFlash = nil
        let wings = ClosedWingFixture()
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A lone question keeps the compact Answer wing and a short Waiting on the left")
        wings.claudeCodeManager.state.isThinking = true
        let waitingWithClaude = wings.layout()
        check(waitingWithClaude.leftVisible && waitingWithClaude.claudeOnRight, "A waiting Codex question must not hide Claude's normal right wing")
        check(waitingWithClaude.leftWidth == 58 && waitingWithClaude.rightWidth > 58, "Answer and Claude must each reserve their own content width")
        wings.settings.showSourceCodex = false
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight, "A hidden Codex source must leave Claude in its single-agent layout")
        wings.settings.showSourceCodex = true
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = true
        check(wings.layout().leftVisible && wings.layout().claudeOnRight, "The existing two-active-agent layout must stay intact")
        let claudeWait = ClaudeInputRequest(id: "claude-wait", input: ["questions": [["question": "Claude 답변 대기"]]])
        wings.claudeCodeManager.pendingInputRequests = [claudeWait]
        wings.claudeCodeManager.state.activeTools = [ClaudeToolExecution(id: "claude-wait", toolName: "AskUserQuestion", argument: nil, startTime: Date())]
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight && wings.layout().rightWidth == 58, "A Claude question must show Answer on the right while Codex keeps its left wing")
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth == 58 && wings.layout().rightWidth == 58 && !wings.layout().claudeOnRight, "Two waiting agents must each show a compact Answer instead of AskUserQuestion")
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = false
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A lone Claude question must keep its compact right Answer, not AskUserQuestion on the left")
        wings.doneFlash = .init(source: .claude)
        check(wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A waiting question must keep Answer over Done")
        wings.claudeCodeManager.pendingInputRequests.removeAll()
        wings.claudeCodeManager.state.activeTools.removeAll()
        let done = wings.layout()
        check(done.leftVisible && done.rightWidth == DoneCheckmarkView.size && done.leftWidth > 18, "Done takes the left wing and the check the right wing on an idle notch")
        wings.claudeCodeManager.state.isThinking = true
        wings.codexManager.state.isThinking = true
        check(!wings.layout().claudeOnRight && wings.layout().rightWidth == DoneCheckmarkView.size, "Done replaces the two-agent layout for its moment")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.doneFlash = nil
        wings.batteryManager.closedNotchLowBattery = 15
        check(wings.layout().leftVisible && wings.layout().batteryWings, "A low battery alone takes both wings: the device on the left")
        wings.nowPlayingMonitor.isShowing = true
        check(wings.layout().leftVisible && !wings.layout().batteryWings, "Music keeps both wings; the battery rides as the small badge")
        wings.nowPlayingMonitor.isShowing = false
        wings.claudeCodeManager.state.isThinking = true
        check(!wings.layout().batteryWings, "An agent at work keeps its wings; the battery rides as the small badge")
        wings.claudeCodeManager.state.isThinking = false
        wings.batteryManager.closedNotchLowBattery = nil
        check(!wings.layout().leftVisible && !wings.layout().batteryWings, "No low battery, no wings")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        let shortHeight = questions.notchVM.notchSize.height
        check(shortHeight < 170, "A short question must not leave a large empty band")
        let options = ["첫 번째", "두 번째", "세 번째"].map { AgentInputOption(label: $0, description: "") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: options))
        let choicesHeight = questions.notchVM.notchSize.height
        check(choicesHeight > shortHeight && choicesHeight < 230, "Compact options need their actual line heights")
        questions.triggerCodexInputNotice(request(String(repeating: "여러 줄로 표시해야 하는 긴 질문입니다. ", count: 5), options: options))
        check(questions.notchVM.notchSize.height > choicesHeight, "Wrapped question text must increase the dropdown height")
        let described = options.map { AgentInputOption(label: $0.label, description: "선택지에 대한 추가 설명입니다.") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: described))
        check(questions.notchVM.notchSize.height > choicesHeight, "Option descriptions must contribute their rendered height")
        questions.triggerCodexInputNotice(request("긴 내용", options: [AgentInputOption(label: "선택", description: String(repeating: "아주 긴 설명을 모두 읽을 수 있어야 합니다. ", count: 100))]))
        check(questions.notchVM.notchSize == CGSize(width: 600, height: maximumPeekHeight), "Long content must use the capped scroll viewport")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        check(questions.notchVM.notchSize.height == shortHeight, "A shorter replacement must shrink again")

        let claudeQuestion = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        claudeQuestion.triggerCodexInputNotice(request("이전 질문"))
        let claudeInput = ClaudeInputRequest(id: "claude", input: ["questions": [["header": "질문", "question": "선택지를 골라 주세요", "options": [["label": "선택", "description": "자세한 설명"]]]]])
        claudeQuestion.triggerClaudeInputNotice(claudeInput)
        check(claudeQuestion.notchVM.notchSize.width == 600)
        check(claudeQuestion.codexInputRequest == nil && claudeQuestion.claudeInputRequest == claudeInput, "Replacing a question must use the new source")
        try await Task.sleep(for: .seconds(13))
        check(claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .peeking, "An unanswered question must remain after 12 seconds")
        claudeQuestion.dismissQuestionNotice()
        check(!claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .closed)
        check(claudeQuestion.claudeInputRequest == claudeInput, "Manual collapse must keep the question pending")
        print("PASS: question layout, Claude waiting past 12s, source replacement and manual collapse")
        try await questionRevivalScenarios()
    }
}

// 2026-11-27 (형: "그 알림이 사라지면 선택지 고르는거가 다시 부활하도록"): the view's own hand-over functions.
@MainActor
func questionRevivalScenarios() async throws {
    func claudeQ(_ id: String) -> ClaudeInputRequest {
        ClaudeInputRequest(id: id, input: ["questions": [["header": "질문", "question": "골라 주세요 \(id)",
                                                           "options": [["label": "A", "description": ""],
                                                                       ["label": "B", "description": ""]]]]])
    }
    func box(_ id: String) -> ClaudeInputRequest {
        ClaudeInputRequest.wrapUp(id: id, input: ["ask": "다음 단계?", "actions": [["label": "계속", "message": "go"]]])!
    }
    func codexQ(_ id: String) -> CodexInputRequest {
        CodexInputRequest(id: id, questions: [AgentInputQuestion(header: "Q", question: "골라 \(id)",
                                                                 options: [AgentInputOption(label: "A", description: "")])])
    }
    func turn(_ session: String) -> CompletedTurn { CompletedTurn(sessionId: session, answer: "끝났어요", elapsed: 3) }
    func setClaude(_ f: QuestionReviveFixture, _ list: [ClaudeInputRequest]) {
        let old = f.claudeCodeManager.pendingInputRequests
        f.claudeCodeManager.pendingInputRequests = list
        f.handleClaudeRequests(old: old, requests: list)
    }
    func setCodex(_ f: QuestionReviveFixture, _ list: [CodexInputRequest]) {
        let old = f.codexManager.pendingInputRequests
        f.codexManager.pendingInputRequests = list
        f.handleCodexRequests(old: old, requests: list)
    }
    func showsClaude(_ f: QuestionReviveFixture, _ request: ClaudeInputRequest) -> Bool {
        f.showQuestionNotice && f.notchVM.notchState == .peeking && f.claudeInputRequest == request && f.codexInputRequest == nil
    }
    func showsCodex(_ f: QuestionReviveFixture, _ request: CodexInputRequest) -> Bool {
        f.showQuestionNotice && f.notchVM.notchState == .peeking && f.codexInputRequest == request && f.claudeInputRequest == nil
    }
    func fold() async throws { try await Task.sleep(for: .milliseconds(650)) }

    // 1. A finish while the question is up waits behind it; the question stays.
    var f = QuestionReviveFixture(notchVM: NotchViewModel())
    let q = claudeQ("q")
    setClaude(f, [q])
    check(showsClaude(f, q), "the question drops in")
    f.handleCompletedTurn(turn("other"), .claude)
    check(showsClaude(f, q) && f.doneNotice == nil && f.pendingDoneNotice != nil, "a finish waits behind the question")
    f.handleHover(false)
    check(showsClaude(f, q), "the pointer leaving keeps the question")

    // 2. The question was off the dropdown (the panel closed over it, a race): a 완료 드롭다운 comes and goes, the
    //    question comes back with its own request, answerable, for Claude, agy and Codex alike.
    for agy in [false, true] {
        f = QuestionReviveFixture(notchVM: NotchViewModel())
        f.claudeQuestionIsAgy = agy
        f.claudeCodeManager.pendingInputRequests = [q]
        f.claudeInputRequest = q
        f.handleCompletedTurn(turn("other"), .claude)
        check(f.doneNotice != nil && !f.showQuestionNotice && f.notchVM.notchState == .peeking, "the 완료 드롭다운 shows")
        f.dismissDoneNotice()   // its timer running out
        check(showsClaude(f, q) && f.doneNotice == nil, "the question comes back after the 완료 드롭다운 (agy: \(agy))")
        check(!f.questionDismissOpen && f.claudeQuestionAnswer == nil, "with the question's own buttons")
    }
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    let c = codexQ("c")
    f.codexManager.pendingInputRequests = [c]
    f.codexInputRequest = c
    f.handleCompletedTurn(turn("other"), .codex)
    f.handleHover(true)      // reading it holds it
    f.handleHover(false)     // leaving folds it 1.5 s later
    try await Task.sleep(for: .milliseconds(1800))
    check(showsCodex(f, c) && f.doneNotice == nil, "Codex: the question comes back once the 완료 드롭다운 folds after hover")

    // 3. A next-step box from another session's finish never buries the question; nor a Codex question.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    setClaude(f, [box("b"), q])
    check(showsClaude(f, q), "the question stays over another session's next-step box")
    setClaude(f, [box("b")])     // answered: the box shows next, as before
    check(f.claudeInputRequest?.id == "b" && f.showQuestionNotice, "the box follows once the question is answered")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c])
    setClaude(f, [box("b")])
    check(showsCodex(f, c), "a next-step box waits behind a Codex question")
    setCodex(f, [])
    check(f.claudeInputRequest?.id == "b" && f.showQuestionNotice, "...and shows once it is answered")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [box("b")])
    setClaude(f, [box("b"), q])
    check(showsClaude(f, q), "a real question takes the dropdown from a box")

    // 4. A 완료 드롭다운 already down when the question comes: its timer running out keeps the question.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.handleCompletedTurn(turn("other"), .claude)
    setClaude(f, [q])
    check(showsClaude(f, q), "the question takes the dropdown")
    f.handleHover(false)
    check(showsClaude(f, q), "the pointer leaving keeps it")
    f.dismissDoneNotice()
    check(showsClaude(f, q) && f.doneNotice == nil, "the 완료 드롭다운's end keeps the question")

    // 5. The question comes while the 완료 드롭다운 is folding.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.handleCompletedTurn(turn("other"), .claude)
    f.dismissDoneNotice()
    check(f.notchVM.notchState == .closed, "folding")
    setClaude(f, [q])
    try await fold()
    check(showsClaude(f, q) && f.doneNotice == nil, "a question that came during the fold stays")

    // 6. The panel opened over the question and closed again: the question drops back in.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    f.notchVM.open()
    f.notchVM.close()
    f.reviveAfterClose()
    check(showsClaude(f, q), "the question comes back after the panel")
    f.showPermissionNotice = true
    f.notchVM.close()
    f.reviveAfterClose()
    check(f.notchVM.notchState == .closed, "a permission request keeps its priority")

    // 7. Put away by the user, answered or cancelled: no revival.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    f.putAwayQuestion()          // 닫기
    try await fold()
    f.reviveAfterClose()
    check(!f.showQuestionNotice && f.notchVM.notchState == .closed && f.claudeInputRequest == q,
          "a put-away question stays in NEEDS YOU, off the dropdown")
    f.handleCompletedTurn(turn("other"), .claude)
    f.dismissDoneNotice()
    try await fold()
    f.reviveAfterClose()
    check(!f.showQuestionNotice && f.notchVM.notchState == .closed, "...also after a 완료 드롭다운")
    let q2 = claudeQ("q2")
    setClaude(f, [q, q2])
    check(showsClaude(f, q2), "a new question still drops in")
    setClaude(f, [q2])
    check(f.putAwayQuestionIDs.isEmpty, "answered ids are forgotten")
    setClaude(f, [])
    try await fold()
    f.reviveAfterClose()
    check(!f.showQuestionNotice && f.notchVM.notchState == .closed, "an answered question never comes back")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c])
    setCodex(f, [])
    f.handleCompletedTurn(turn("other"), .claude)
    f.dismissDoneNotice()
    try await fold()
    f.reviveAfterClose()
    check(!f.showQuestionNotice && f.notchVM.notchState == .closed, "a cancelled Codex question never comes back")
    print("PASS: question revival after 완료 드롭다운, next-step box, hover, fold race and panel; put away, answered and cancelled stay away")

    // 2026-11-27 review 1. A question that comes 0.04 s into the 권한 드롭다운's fold: the closed notch's 0.40 s
    //    check still sees the permission flag; the fold's own clean-up at 0.45 s brings the question in.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.permissionCenter.queue = [.init(id: "p1", sessionId: "s")]
    f.handlePermissionQueue(f.permissionCenter.queue)
    check(f.showPermissionNotice && f.notchVM.notchState == .peeking, "the 권한 드롭다운 shows")
    f.permissionCenter.queue = []
    f.handlePermissionQueue([])
    check(f.notchVM.notchState == .closed, "it folds")
    try await Task.sleep(for: .milliseconds(40))
    setClaude(f, [q])
    check(f.notchVM.notchState == .closed, "held back while the permission flag is still up")
    try await Task.sleep(for: .milliseconds(360))
    f.reviveAfterClose()           // the closed notch's 0.40 s check
    check(f.notchVM.notchState == .closed, "...still held at 0.40 s")
    try await Task.sleep(for: .milliseconds(200))
    check(showsClaude(f, q) && !f.showPermissionNotice, "the question is on the dropdown at 0.60 s")

    //    The 완료 드롭다운's fold: an unanswered question held back meanwhile comes in at its clean-up.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.handleCompletedTurn(turn("other"), .claude)
    f.dismissDoneNotice()
    f.codexManager.pendingInputRequests = [c]   // waiting, not on the dropdown
    f.codexInputRequest = c
    try await fold()
    check(showsCodex(f, c) && f.doneNotice == nil, "the 완료 드롭다운's clean-up brings the question in")

    // 2. The pointer leaves the 속도 드롭다운; 0.025 s later a Codex question drops in: the delayed close keeps it.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.showSpeedNotice = true
    f.notchVM.peek(duration: 90)
    f.handleHover(false)
    try await Task.sleep(for: .milliseconds(25))
    setCodex(f, [c])
    try await Task.sleep(for: .milliseconds(300))
    check(showsCodex(f, c), "the hover's delayed close leaves a question that came meanwhile")
    f.dismissSpeedNotice()
    check(showsCodex(f, c), "the speed notice ending keeps it")
    //    A question held behind a speed notice that ended on a closed notch comes back.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.codexManager.pendingInputRequests = [c]
    f.codexInputRequest = c
    f.showSpeedNotice = true
    f.dismissSpeedNotice()
    check(showsCodex(f, c), "the speed notice ending on a closed notch brings the question back")
    //    The same for the tether notice.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.claudeCodeManager.pendingInputRequests = [q]
    f.claudeInputRequest = q
    f.tetherPlaceName = "집"
    f.dismissTetherNotice()
    check(showsClaude(f, q), "the tether notice ending on a closed notch brings the question back")

    // 3. A Claude question already waiting, a Codex question on screen: another session's box doesn't swap them.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    setCodex(f, [c])
    check(showsCodex(f, c), "the Codex question that came last is on the dropdown")
    setClaude(f, [box("b"), q])
    check(showsCodex(f, c), "another session's next-step box leaves the Codex question in place")
    setCodex(f, [])
    check(showsClaude(f, q), "answered: the Claude question takes over")
    setCodex(f, [c])
    setClaude(f, [box("b"), q, q2])
    check(showsClaude(f, q2), "a Claude question that just arrived still takes the dropdown")
    print("PASS: question revival review 1: fold clean-ups at 0.45 s, hover's delayed close, speed/tether ends, Codex kept over a re-ordered Claude list")

    // 2026-11-27 second review 1. A Codex question whose answer the notch delivered stays down after the panel;
    //    refused, not submitted or unconfirmed sends still come back.
    let sends: [(CodexQuestionRoute.Sent, Bool)] = [(.delivered, false), (.refused("탭이 바뀜"), true),
                                                     (.notSubmitted, true), (.unconfirmed, true)]
    for (sent, revives) in sends {
        f = QuestionReviveFixture(notchVM: NotchViewModel())
        setCodex(f, [c])
        f.codexManager.sentInputRequests[c.id] = sent
        check(showsCodex(f, c), "the sent card stays on screen (\(sent))")
        f.notchVM.open()
        f.notchVM.close()
        f.reviveAfterClose()
        check(showsCodex(f, c) == revives, "after the panel: \(sent) \(revives ? "comes back" : "stays down")")
    }
    //    A delivered card on screen isn't pushed off by an older waiting Codex question either.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    let c0 = codexQ("c0")
    setCodex(f, [c])
    f.codexManager.sentInputRequests[c.id] = .delivered
    setCodex(f, [c0, c])
    check(showsCodex(f, c0), "a Codex question that just arrived still shows")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c0, c, codexQ("other-session")])
    f.triggerCodexInputNotice(c)                       // the user picked c's card (e.g. from NEEDS YOU)
    f.codexManager.sentInputRequests[c.id] = .delivered
    setCodex(f, [c0, c])                               // another session's question goes away
    check(showsCodex(f, c), "the 보냈어요 card stays until its transcript takes it off")
    setCodex(f, [c0])                                  // the transcript has the answer
    check(showsCodex(f, c0), "then the next waiting question follows")

    // 2. A real Claude question on screen, an older Codex question waiting, another Codex session's question going
    //    away: the Claude question stays; once it is answered the Codex question takes over.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    let dying = codexQ("dying")
    setCodex(f, [c, dying])
    setClaude(f, [q])
    check(showsClaude(f, q), "the Claude question that came last is on the dropdown")
    setCodex(f, [c])
    check(showsClaude(f, q), "another Codex session's question going away leaves the Claude question")
    setCodex(f, [c, codexQ("fresh")])
    check(f.codexInputRequest?.id == "fresh", "a Codex question that just arrived still takes the dropdown")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c, dying])
    setClaude(f, [q])
    setCodex(f, [c])
    setClaude(f, [])
    check(showsCodex(f, c), "answered: the Codex question takes over")

    // 3. A permission request came while the panel was open (queued, not shown); 0.045 s after the panel closes a
    //    Codex question comes: at 0.58 s the 권한 드롭다운 is on screen; once decided, the question follows.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.notchVM.open()
    f.permissionCenter.queue = [.init(id: "p1", sessionId: "s")]
    f.handlePermissionQueue(f.permissionCenter.queue)     // skipped while open
    check(!f.showPermissionNotice, "queued while the panel is open")
    f.notchVM.close()
    try await Task.sleep(for: .milliseconds(45))
    setCodex(f, [c])
    check(f.notchVM.notchState == .closed && f.showQuestionNotice, "the question waits behind the queued request")
    f.handleCompletedTurn(turn("other"), .claude)
    check(f.doneNotice == nil && f.pendingDoneNotice != nil, "so does a finish")
    f.tetherPlaceName = nil
    try await Task.sleep(for: .milliseconds(355))
    f.resumeClosedNotch()          // the closed notch's 0.40 s check
    try await Task.sleep(for: .milliseconds(180))
    check(f.showPermissionNotice && f.notchVM.notchState == .peeking && f.shownPermission?.id == "p1",
          "at 0.58 s the 권한 드롭다운 is on screen")
    f.permissionCenter.queue = []
    f.handlePermissionQueue([])
    check(showsCodex(f, c) && !f.showPermissionNotice, "decided: the question follows")
    //    restorePeek with a queued request goes to it first.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    f.permissionCenter.queue = [.init(id: "p2")]
    f.restorePeek()
    check(f.showPermissionNotice && f.shownPermission?.id == "p2", "restorePeek shows a queued request first")
    //    A 완료 드롭다운 ending on a closed notch hands over too.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    f.codexManager.pendingInputRequests = [c]
    f.codexInputRequest = c
    f.handleCompletedTurn(turn("other"), .claude)
    f.notchVM.close()
    f.dismissDoneNotice()
    check(showsCodex(f, c) && f.doneNotice == nil, "a 완료 드롭다운 ending on a closed notch brings the question back")
    print("PASS: question revival review 2: delivered Codex answers stay down, Claude kept over a re-ordered Codex list, queued permission first")

    // 2026-11-27 third review 1. A 권한 드롭다운 covers a delivered Codex card and ends: the card is not opened
    //    again; the flag is cleared and the notch folds, or another unanswered question takes over.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c])
    f.codexManager.sentInputRequests[c.id] = .delivered
    f.permissionCenter.queue = [.init(id: "p1")]
    f.handlePermissionQueue(f.permissionCenter.queue)
    check(f.showPermissionNotice && f.showQuestionNotice, "the 권한 드롭다운 covers the 보냈어요 card")
    f.permissionCenter.queue = []
    f.handlePermissionQueue([])
    try await fold()
    check(f.notchVM.notchState == .closed && !f.showQuestionNotice, "the delivered card is cleared, the notch folded")
    f.reviveAfterClose()
    check(f.notchVM.notchState == .closed, "...and it stays down")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    setCodex(f, [c])
    f.codexManager.sentInputRequests[c.id] = .delivered
    f.permissionCenter.queue = [.init(id: "p1")]
    f.handlePermissionQueue(f.permissionCenter.queue)
    f.permissionCenter.queue = []
    f.handlePermissionQueue([])
    check(showsClaude(f, q), "another unanswered question takes over from the delivered card")
    //    Not covered: the 보냈어요 card the user is looking at stays when a notice under it ends.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c])
    f.codexManager.sentInputRequests[c.id] = .delivered
    f.showSpeedNotice = true
    f.dismissSpeedNotice()
    check(showsCodex(f, c), "a speed notice ending under it leaves the 보냈어요 card")
    f.handleCompletedTurn(turn("other"), .claude)
    f.pendingDoneNotice = nil
    check(showsCodex(f, c), "so does a finish (it waits behind)")

    // 2. A delivered Codex request with two questions: put away, a partial answer arriving (same id) doesn't reopen
    //    it; on screen, the partial update re-fits the card that stays.
    let two = CodexInputRequest(id: "two", questions: [AgentInputQuestion(header: "Q1", question: "첫째", options: []),
                                                       AgentInputQuestion(header: "Q2", question: "둘째", options: [])])
    var partial = two
    partial.answeredQuestionIndices = [0]
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [two])
    f.codexManager.sentInputRequests[two.id] = .delivered
    f.putAwayQuestion()
    try await fold()
    setCodex(f, [partial])
    check(!f.showQuestionNotice && f.notchVM.notchState == .closed, "a put-away delivered card stays down on a partial update")
    f.reviveAfterClose()
    check(f.notchVM.notchState == .closed, "...also after a close")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [two])
    f.codexManager.sentInputRequests[two.id] = .delivered
    setCodex(f, [partial])
    check(showsCodex(f, partial), "on screen, the partial update keeps the 보냈어요 card, re-fitted")
    print("PASS: question revival review 3: covered delivered cards cleared or handed over, put-away delivered cards stay down")

    // 2026-11-27 fourth review. Going to a session from the 전체 패널 (NEEDS YOU 카드, 세션 화면, the permission
    //    card): that session's questions stay down once the notch closes; another session's comes back at 0.40 s.
    func panelFixture() -> QuestionReviveFixture {
        let f = QuestionReviveFixture(notchVM: NotchViewModel())
        var s1 = ClaudeCodeState(); s1.pendingInputRequests = [q]
        var s2 = ClaudeCodeState(); s2.pendingInputRequests = [q2]
        var cs = CodexState(); cs.pendingInputRequest = c
        f.claudeCodeManager.sessionStates = ["s1": s1, "s2": s2]
        f.codexManager.sessionStates = ["cs": cs]
        f.claudeCodeManager.pendingInputRequests = [q, q2]
        f.codexManager.pendingInputRequests = [c]
        f.notchVM.open()
        return f
    }
    let goes: [(String, (QuestionReviveFixture) -> Void, Set<String>)] = [
        ("NEEDS YOU · Claude/agy", { $0.openSessionFromPanel(.claude, "s1", requestId: "q") }, ["q"]),
        ("NEEDS YOU · Codex", { $0.openSessionFromPanel(.codex, "cs", requestId: "c") }, ["c"]),
        ("세션 화면 (Claude)", { $0.openSessionFromPanel(.claude, "s2") }, ["q2"]),
        ("세션 화면 (Codex)", { $0.openSessionFromPanel(.codex, "cs") }, ["c"]),
        ("권한 카드", { $0.openSessionFromPanel(.claude, "s1") }, ["q"]),
    ]
    for (name, go, away) in goes {
        let f = panelFixture()
        go(f)
        check(f.notchVM.notchState == .closed && f.focused.count == 1, "\(name): went to the session, panel closed")
        try await Task.sleep(for: .milliseconds(400))
        f.resumeClosedNotch()       // the closed notch's 0.40 s check
        let shown = f.codexInputRequest?.id ?? f.claudeInputRequest?.id
        check(f.showQuestionNotice && f.notchVM.notchState == .peeking, "\(name): another session's question comes back")
        check(shown.map { !away.contains($0) } == true, "\(name): not the one just gone to (\(shown ?? "-"))")
        check(away.isSubset(of: f.putAwayQuestionIDs), "\(name): put away")
    }
    //    Only that session: going to s1 and s2 and the Codex session leaves nothing to bring back.
    f = panelFixture()
    f.openSessionFromPanel(.claude, "s1", requestId: "q")
    f.putAwayQuestions(for: .claude, sessionId: "s2")
    f.putAwayQuestions(for: .codex, sessionId: "cs")
    f.resumeClosedNotch()
    check(f.notchVM.notchState == .closed && !f.showQuestionNotice, "all put away: nothing comes back")
    print("PASS: question revival review 4: going to a session from the 전체 패널 keeps its questions down, others come back")

    // 2026-11-27 fifth review. No question flag stays up on a closed notch with nothing to bring back, and a finish
    //    that waited behind one shows. 1: the last waiting Codex question, gone to from the 전체 패널.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    var csOnly = CodexState(); csOnly.pendingInputRequest = c
    f.codexManager.sessionStates = ["cs": csOnly]
    setCodex(f, [c])
    f.notchVM.open()
    f.openSessionFromPanel(.codex, "cs", requestId: "c")
    check(!f.showQuestionNotice, "the flag goes with the question gone to")
    try await Task.sleep(for: .milliseconds(400))
    f.resumeClosedNotch()
    check(f.notchVM.notchState == .closed && !f.showQuestionNotice, "closed, no flag after 0.40 s")
    f.handleCompletedTurn(turn("other"), .claude)
    check(f.doneNotice != nil && f.pendingDoneNotice == nil && f.notchVM.notchState == .peeking,
          "the next finish shows at once instead of waiting")
    // 2. A delivered card, or a next-step box, with the panel opened over it and closed again.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setCodex(f, [c])
    f.codexManager.sentInputRequests[c.id] = .delivered
    f.notchVM.open()
    f.notchVM.close()
    f.clearStaleCoveredQuestion()   // what the closed notch does at once
    check(!f.showQuestionNotice, "a delivered card's flag goes when the notch closes")
    f.resumeClosedNotch()
    f.handleCompletedTurn(turn("other"), .claude)
    check(f.doneNotice != nil && f.pendingDoneNotice == nil, "the next finish shows (delivered)")
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [box("b")])
    f.notchVM.open()
    f.notchVM.close()
    f.clearStaleCoveredQuestion()
    try await Task.sleep(for: .milliseconds(400))
    f.resumeClosedNotch()
    check(f.notchVM.notchState == .closed && !f.showQuestionNotice, "a next-step box doesn't come back, and leaves no flag")
    f.handleCompletedTurn(turn("other"), .claude)
    check(f.doneNotice != nil && f.pendingDoneNotice == nil, "the next finish shows (next-step box)")
    //    A real question still waiting keeps its flag through the closed notch's first look, then comes back.
    f = QuestionReviveFixture(notchVM: NotchViewModel())
    setClaude(f, [q])
    f.notchVM.open()
    f.notchVM.close()
    f.clearStaleCoveredQuestion()
    check(f.showQuestionNotice, "a question worth bringing back keeps its flag")
    f.handleCompletedTurn(turn("other"), .claude)
    check(f.pendingDoneNotice != nil && f.doneNotice == nil, "so a finish in the 0.40 s waits behind it")
    f.resumeClosedNotch()
    check(showsClaude(f, q), "and the question comes back")
    // 3. A finish that waited, on a closed notch: shown if under 60 s old, dropped if older.
    func waiting(_ age: TimeInterval) -> QuestionReviveFixture {
        let f = QuestionReviveFixture(notchVM: NotchViewModel())
        var notice = QuestionReviveFixture.DoneNotice(source: .claude, turn: turn("other"), projectName: "p")
        notice.at = Date().addingTimeInterval(-age)
        f.pendingDoneNotice = notice
        return f
    }
    f = waiting(5)
    f.resumeClosedNotch()
    check(f.doneNotice != nil && f.pendingDoneNotice == nil && f.notchVM.notchState == .peeking, "resumeClosedNotch: a recent finish shows")
    f = waiting(61)
    f.resumeClosedNotch()
    check(f.doneNotice == nil && f.pendingDoneNotice == nil && f.notchVM.notchState == .closed, "...an old one is dropped")
    f = waiting(5)
    f.claudeCodeManager.pendingInputRequests = []
    f.claudeInputRequest = q
    f.showQuestionNotice = true      // held behind a permission request that has since gone
    f.dismissQuestionNotice()
    check(f.doneNotice != nil && f.pendingDoneNotice == nil && !f.showQuestionNotice, "dismissQuestionNotice on a closed notch: the finish shows")
    f = waiting(61)
    f.showQuestionNotice = true
    f.dismissQuestionNotice()
    check(f.doneNotice == nil && f.pendingDoneNotice == nil && f.notchVM.notchState == .closed, "...an old one is dropped")
    print("PASS: question revival review 5: no question flag left on a closed notch, waiting finishes shown (under 60 s) or dropped")
}
