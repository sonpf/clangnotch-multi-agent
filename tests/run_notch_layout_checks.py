"""Compile the production sizing/state machine without launching app managers."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
# Compile the exact production enum, not a test reimplementation of its policy.
mode = view[view.index("enum NotchMode:"):view.index("struct ClangNotchContentView:")]
# Every Codex question view is keyed by its request, so picks and typed text never carry over to
# the next question shown in the same place (2026-11-17 review: the NEEDS YOU 카드 had no key).
for marker in ['NotchSection(title: "NEEDS YOU · Codex"', "if let request = codexInputRequest {",
               'NotchSection(title: requestIsAgy ? "NEEDS YOU · Gemini" : "NEEDS YOU · Claude"',
               "else if let request = claudeInputRequest {"]:
    start = view.index(marker)
    card = view[start:view.index("QuestionOptionsView", start) + 2000]
    after = card[card.index("QuestionOptionsView"):]
    assert ".id(request.id)" in after[:after.index("\n                    }") if marker.startswith("NotchSection") else 1400], marker

def block(signature):
    start = view.index("    " + signature)
    end = view.index("\n    }", start) + len("\n    }")
    return view[start:end]

# Keep the actual views, sizing and timers; agent state and navigation are stubbed.
questions = '''
// The 닫기 알약 lives with the other dropdown views; the header only needs its shape here.
struct DismissPill: View {
    @Binding var expanded: Bool
    var scale: CGFloat = 1
    let onCollapse: () -> Void
    let onClear: () -> Void
    var body: some View { EmptyView() }
}
@MainActor final class CodexQuestionLayoutFixture {
    let notchVM: NotchViewModel
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    var showQuestionNotice = false
    var questionExpanded = false
    var questionDismissOpen = false
    var askingSessionOrigin: (label: String, host: String?)? { nil }
    func clearQuestionNotice() {}
    var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }
    var showPermissionNotice = false
    var claudeQuestionAnswer: (([String: Any]) -> Void)? = nil
    func agyQuestionAnswer(for request: ClaudeInputRequest) -> (([Int: AgentAnswer]) -> Void)? { nil }  // agy notch questions (2026-11-21)
    var codexQuestionAnswer: (([Int: AgentAnswer]) -> Void)? = nil
    func codexSentNote(for request: CodexInputRequest) -> String? { nil }
    func codexSentBlocks(for request: CodexInputRequest) -> Bool { true }
    var askingSessionOpenTitle = "Go"
    let codexGlowColor = Color.blue
    var claudeQuestionIsAgy = false
    let geminiGlowColor = Color(red: 0.06, green: 0.84, blue: 0.63)
    init(notchVM: NotchViewModel) { self.notchVM = notchVM }
    func goToAskingSession() {}
    // The 다음 단계 드롭다운 has its own view; this fixture checks the plain question.
    func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View { EmptyView() }
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat { 0 }
    func resetClosedJellyReveal() {}
    // Nothing else holds the dropdown here, so restoring it means closing it.
    func restorePeek() { notchVM.close() }
    // Nothing waits behind a closed notch here (fifth review: see QuestionReviveFixture).
    func resumeClosedNotch() {}
    // The 닫기 알약's collapse (2026-11-27: it also marks the question put away; see QuestionReviveFixture).
    func putAwayQuestion() { dismissQuestionNotice() }
    // No permission request waits here (2026-11-27 second review: a queued one holds the question back).
    struct EmptyPermissionQueue { var queue: [Int] = [] }
    var permissionCenter = EmptyPermissionQueue()
'''
# The go button the 질문 드롭다운 shares with the 완료 드롭다운: the real one, for its height.
dropdowns = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()
button_start = dropdowns.index("struct DropdownButton: View {")
questions = dropdowns[button_start:dropdowns.index("\n}\n", button_start) + 3] + "\n" + questions
for signature in ["private var questionNoticeColor:",
                  "private var questionContent:", "private var plainQuestionContent:",
                  "private struct QuestionOptionsView:"]:
    questions += block(signature).replace("{ goToAskingSession() }", "{ self.goToAskingSession() }") + "\n"
# Verify agy question notice switches color, header wording, and sourceName to agy.
assert "claudeQuestionIsAgy ? geminiGlowColor : .orange" in block("private var questionNoticeColor:")
assert 'L("agy가 질문했습니다", "agy asked a question")' in block("private var questionHeader:")
assert 'sourceName: isAgy ? "agy" : "Claude"' in block("private var plainQuestionContent:")
if "private var questionHeader:" in view:
    header = block("private var questionHeader:")
    questions += (header.replace("goToAskingSession()", "self.goToAskingSession()")
                  .replace("dismissQuestionNotice()", "self.dismissQuestionNotice()")
                  .replace("putAwayQuestion()", "self.putAwayQuestion()")
                  .replace("clearQuestionNotice()", "self.clearQuestionNotice()")
                  .replace("$questionDismissOpen", ".constant(self.questionDismissOpen)")) + "\n"
for signature in ["private func triggerCodexInputNotice(", "private func triggerClaudeInputNotice(",
                  "private func showInputNotice(",
                  "private func dismissQuestionNotice("]:
    questions += block(signature).replace("private func", "func", 1) + "\n"
questions += "}\n"

# 2026-11-27 (형: 다른 세션 완료 알림이 꺼지면 선택지 질문도 사라짐): the same question fixture, now with the real
# notice hand-over (restorePeek, 완료 드롭다운, hover, the request handlers and QuestionRevival). Only the app's
# managers, sounds, haptics and the permission queue are stood in.
revive = questions[questions.index("@MainActor final class CodexQuestionLayoutFixture {"):]
revive = revive.replace("CodexQuestionLayoutFixture", "QuestionReviveFixture")
stub_restore = "    // Nothing else holds the dropdown here, so restoring it means closing it.\n    func restorePeek() { notchVM.close() }\n"
stub_put = "    // The 닫기 알약's collapse (2026-11-27: it also marks the question put away; see QuestionReviveFixture).\n    func putAwayQuestion() { dismissQuestionNotice() }\n"
stub_resume = "    // Nothing waits behind a closed notch here (fifth review: see QuestionReviveFixture).\n    func resumeClosedNotch() {}\n"
assert stub_resume in revive
revive = revive.replace(stub_resume, "")
stub_queue = "    // No permission request waits here (2026-11-27 second review: a queued one holds the question back).\n    struct EmptyPermissionQueue { var queue: [Int] = [] }\n    var permissionCenter = EmptyPermissionQueue()\n"
assert stub_restore in revive and stub_put in revive and stub_queue in revive
revive = revive.replace(stub_restore, "").replace(stub_put, "").replace(stub_queue, "")
revive = revive[:revive.rstrip().rindex("}")]
revive += '''
    enum NotchSounds {
        static func playAttention(for sessionId: String?) {}
        static func playDone(for sessionId: String?) {}
        static func isMuted(_ sessionId: String?) -> Bool { false }
    }
    enum TrackpadHaptics { static func tap(strength: Double) {} }
    final class ClaudeStub {
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionStates: [String: ClaudeCodeState] = [:]
    }
    final class CodexStub {
        var pendingInputRequests: [CodexInputRequest] = []
        var sessionStates: [String: CodexState] = [:]
        var sentInputRequests: [String: CodexQuestionRoute.Sent] = [:]
    }
    struct PermissionRequestItem: Equatable {
        enum Agent { case claude, codex, gemini }
        let id: String
        var sessionId: String? = nil
        var agent: Agent = .claude
    }
    struct PermissionStub { var queue: [PermissionRequestItem] = [] }
    struct SettingsStub {
        var foldSecondsDone = 1
        var doneHapticsEnabled = false
        var notchHapticStrength = 1.0
        var notchOpenDelay = 0.2
        var notchHapticsEnabled = false
    }
    let claudeCodeManager = ClaudeStub()
    let codexManager = CodexStub()
    var permissionCenter = PermissionStub()
    var settings = SettingsStub()
    var putAwayQuestionIDs: Set<String> = []
    var showSpeedNotice = false
    var tetherPlaceName: String?
    var doneNotice: DoneNotice?
    var pendingDoneNotice: DoneNotice?
    var doneNoticeTask: Task<Void, Never>?
    var doneFlashTask: Task<Void, Never>?
    var doneFlash: DoneFlash?
    var hoverTask: Task<Void, Never>?
    var isMenuTracking = false
    var hoverExitNotBefore = Date.distantPast
    var openedPanel = 0
    var frontmost = false
    var shownPermission: PermissionRequestItem?
    var speedPeekTask: Task<Void, Never>?
    var speedDismissTask: Task<Void, Never>?
    var tetherNoticeTask: Task<Void, Never>?
    func permissionDropdown(_ item: PermissionRequestItem) -> some View { EmptyView() }
    func doneDropdown(_ notice: DoneNotice) -> some View { EmptyView() }
    func isSessionAppFrontmost(_ source: DoneFlash.Source, _ sessionId: String) -> Bool { frontmost }
    func showDoneFlash(_ source: DoneFlash.Source, turn: CompletedTurn? = nil) {}
    func sessionLabel(_ source: DoneFlash.Source, _ sessionId: String) -> String { sessionId }
    func openSelectedMode() { openedPanel += 1; notchVM.open() }
    func updateInteractiveRegion() {}
    var focused: [String] = []
    func focusSession(_ source: DoneFlash.Source, _ sessionId: String) { focused.append(sessionId) }
'''
revive += "".join(line.strip().replace("private static", "    static", 1) + "\n" for line in view.splitlines()
                  if line.strip().startswith("private static let peekSettleTime"))
for signature in ["private struct DoneFlash:", "private struct DoneNotice:",
                  "private func recordDecision(", "private func decisionSource(",
                  "private var questionDecisionSource:", "private func permissionDecisionSource(",
                  "private var completionWaitReason:", "private func recordQuestionSelection(",
                  "private func claudeSessionId(",
                  "private func putAwayQuestion(", "private var claudeQuestionItems:", "private var codexQuestionItems:",
                  "private var revivableQuestion:", "private func reviveQuestion(", "private func reviveAfterClose(",
                  "private func reviveAfterFold(", "private func resumeClosedNotch(", "private func codexCandidates(",
                  "private var hasRestorableQuestionNotice:", "private func clearStaleCoveredQuestion(",
                  "private func openSessionFromPanel(", "private func putAwayQuestions(",
                  "private func handlePermissionQueue(",
                  "private func dismissSpeedNotice(", "private func dismissTetherNotice(",
                  "private func handleClaudeRequests(", "private func handleCodexRequests(",
                  "private func hasNoticeAfter(", "private func foldPeek(", "private func restorePeek(",
                  "private func handleCompletedTurn(", "private func showDoneNotice(",
                  "private func scheduleDoneNoticeDismiss(", "private func dismissDoneNotice(",
                  "private func handleHover("]:
    # A class needs the captured self spelled out where the view (a struct) didn't.
    text = block(signature).replace("private ", "", 1).replace("Task {", "Task { [self] in").replace("foldPeek {", "foldPeek { [self] in")
    if signature == "private func reviveQuestion(":
        text = "    @discardableResult\n" + text
    revive += text + "\n"
questions += revive + "}\n"
questions += '''
@MainActor final class NotchChromeFixture {
    struct State {
        var isLocked = false
        var activePlaceName: String?
        var sessionsNeedingPermission: [Int] = []
        var sessionsAwaitingInput: [Int] = []
        var closedNotchLowBattery: Int?
        var pendingInputRequests: [CodexInputRequest] = []
        var showSourceCodex = true
    }
    let notchVM = NotchViewModel()
    var anyAIActive = false
    var keyboardLockManager = State()
    var tetherMonitor = State()
    var claudeCodeManager = State()
    var codexManager = State()
    var batteryManager = State()
    var settings = State()
    var doneFlash: Int?
    struct NowPlaying { var isShowing = false; var nowPlaying: Int? = nil }   // nowPlaying: local addition
    var nowPlayingMonitor = NowPlaying()
'''
questions += block("private var baseNotchActive:").replace("private var", "var", 1) + "\n}\n"
questions += '''
enum ClosedLowBatteryBadge {
    static let wingIconWidth: CGFloat = 20
    static func width(showsIcon: Bool) -> CGFloat { showsIcon ? 40.5 : 29.5 }
}
enum ClosedMediaText { static func leftExtra(_ p: Int?) -> CGFloat { 0 }; static func rightExtra(_ p: Int?) -> CGFloat { 0 } }   // local addition
enum MediaWaveform {
    struct Style { let width: CGFloat; static let wing = Style(width: 17.8); static let mini = Style(width: 7.4) }
}
struct FixtureSession { let id: String; var isAgy = false }
@MainActor final class ClosedWingFixture {
    struct Claude {
        var state = ClaudeCodeState()
        var sessionStates: [String: ClaudeCodeState] = [:]
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var selectedSession: FixtureSession?
        var hasAnySessionActivity: Bool { state.isActive }
    }
    struct Codex {
        var state = CodexState()
        var sessionStates: [String: CodexState] = [:]
        var pendingInputRequests: [CodexInputRequest] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive }
    }
    struct Settings {
        var showSourceCodex = true
        var showSourceClaudeCode = true
        var showPermissionIndicator = true
        var nowPlayingMiniWhileWorking = true
    }
    struct Tether {
        var activePlaceName: String?
        var connectedLabel = ""
    }
    var claudeCodeManager = Claude()
    var codexManager = Codex()
    var settings = Settings()
    var keyboardLockManager = NotchChromeFixture.State()
    var batteryManager = NotchChromeFixture.State()
    var tetherMonitor = Tether()
    var nowPlayingMonitor = NotchChromeFixture.NowPlaying()
    let notchVM = NotchViewModel()
    var closedDisplayedLabel = ""
    struct DoneFlash { enum Source { case claude, codex }; let id = UUID(); let source: Source }
    var doneFlash: DoneFlash?
    var claudeHasRealActivity: Bool { claudeCodeManager.state.isActive }
    // Gemini kept apart from Claude (2026-11-26); the layout only needs "a Claude row works".
    var workingMix: AgentMix { AgentMix(workingIsAgy: claudeCodeManager.state.isActive ? [false] : [], codex: codexHasRealActivity) }
    var claudeWorkingAll: [(session: FixtureSession, state: ClaudeCodeState)] { claudeWorkingSorted }
    var claudeWorkingSorted: [(session: FixtureSession, state: ClaudeCodeState)] {
        claudeCodeManager.state.isActive ? [(session: FixtureSession(id: "fixture"), state: claudeCodeManager.state)] : []
    }
    var codexHasRealActivity: Bool { settings.showSourceCodex && codexManager.state.isActive }
    func extractCodexModelName(_ value: String) -> String? { nil }
    func extractModelName(_ value: String) -> String? { nil }
    func layout() -> (leftVisible: Bool, claudeOnRight: Bool, leftWidth: CGFloat, rightWidth: CGFloat, batteryWings: Bool) {
'''
# The wing caps, as the view has them.
questions = questions.replace("    func layout() -> (leftVisible", "".join(
    line.replace("private static", "static") + "\n" for line in view.splitlines()
    if "static let wingLabelCap" in line or "static let wingDetailCap" in line) + "    func layout() -> (leftVisible", 1)
# Run the exact closed-header decisions and width calculations, without its view rendering.
questions += block("private var closedHeader:").split("{", 1)[1].split("        if !hasAnyContent {")[0]
questions += '''
        return (hasLeftWing, showsSimultaneousClaudeWing, leftWingWidth, baseRightWingWidth, showsBatteryWings)
    }
}
'''
with tempfile.TemporaryDirectory(prefix="clangnotch-layout-checks-") as folder:
    temp = Path(folder)
    enum_file = temp / "NotchMode.swift"
    # NotchMotion uses NotchPalette.ink; take just the enum, not the rest of that view file.
    components = (root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift").read_text()
    start = components.index("enum NotchPalette {")
    palette = components[start:components.index("\n}\n", start) + 3]
    enum_file.write_text("import SwiftUI\nimport AppKit\nfunc L(_ korean: String, _ english: String) -> String { korean }\nfunc debugLog(_ message: @autoclosure () -> String) {}\n" + palette + mode + questions)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Models/NotchSizing.swift"),
        str(root / "ClangNotch/Core/NotchDecisionLog.swift"),
        str(root / "ClangNotch/Models/NotchViewModel.swift"),
        str(root / "ClangNotch/Models/CodexModels.swift"),
        str(root / "ClangNotch/Models/AgentInputModels.swift"),
        str(root / "ClangNotch/Models/ClaudeCodeModels.swift"),
        str(root / "ClangNotch/Views/Notch/NotchShape.swift"),
        str(root / "ClangNotch/Views/Notch/DoneCheckmarkView.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/ThinScrollers.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift"),
        str(root / "ClangNotch/Views/Notch/AgentMix.swift"),
        str(root / "ClangNotch/Views/Notch/ClaudeIconHat.swift"),
        str(root / "ClangNotch/Views/Notch/QuestionRevival.swift"),
        str(root / "ClangNotch/Window/NotchDetector.swift"),
        # The question footer asks CodexQuestionRoute which parts to draw (2026-11-16).
        str(root / "ClangNotch/Core/Codex/CodexQuestionRoute.swift"),
        str(root / "ClangNotch/Core/Codex/CodexTerminalInput.swift"),
        str(root / "ClangNotch/Core/Codex/CodexAppIPC.swift"),
        # The typed answer of a Codex question without options (2026-11-17).
        str(root / "ClangNotch/Views/Notch/NotchTextField.swift"),
        str(enum_file), str(root / "tests/NotchLayoutChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True, env=dict(os.environ, CLANGNOTCH_DECISION_LOG_DISABLE="1"))
