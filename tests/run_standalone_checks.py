#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks need one or two names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`); those are stood in for here. No network, Keychain or iPad is touched: the T world
check answers its own requests and the Sidecar check runs without `--live`.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
L = "func L(_ korean: String, _ english: String) -> String { korean }\n"
DEMO = "enum DemoMode { static let isActive = false }\n"
LOG = "func debugLog(_ message: @autoclosure () -> String) {}\n"

checks = [
    ("NotchDecisionLogChecks", ["ClangNotch/Core/NotchDecisionLog.swift"], ""),
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift"], L),
    ("SidecarChecks", ["ClangNotch/Core/Sidecar/SidecarClient.swift",
                       "ClangNotch/Core/Sidecar/SidecarManager.swift"], L + DEMO),
    # Defines `debugLog` itself.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                          "ClangNotch/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Models/AgentInputModels.swift"], L),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    # Stand-in `codex` scripts only: no real thread, queue or Codex socket.
    ("CodexQuestionRouteChecks", ["ClangNotch/Core/Codex/CodexQuestionRoute.swift",
                                  "ClangNotch/Core/Codex/CodexTerminalInput.swift",
                                  "ClangNotch/Core/Codex/CodexAppIPC.swift",
                                  "ClangNotch/Models/AgentInputModels.swift"], L + LOG),
    # Fake registry, tab state and a stand-in cmux script only.
    # Fake profiles and plan values only: no credential, Keychain or network.
    ("PlanNameChecks", ["ClangNotch/Core/ClaudeCode/ClaudeAccountPlan.swift",
                        "ClangNotch/Models/CodexModels.swift",
                        "ClangNotch/Models/AgentInputModels.swift"], ""),
    # Real fields in a window never put on screen; key calls and app returns are counted only.
    ("NotchKeyboardChecks", ["ClangNotch/Views/Notch/NotchTextField.swift"], ""),
    ("CodexTerminalInputChecks", ["ClangNotch/Core/Codex/CodexTerminalInput.swift",
                                  "ClangNotch/Core/Codex/CodexAppIPC.swift"], L + LOG),
    # 2026-11-26: Gemini (agy) rows kept apart from Claude in counts, colours and the closed wing.
    # 2026-11-27: the 질문 드롭다운 comes back after a 완료 알림 or a next-step box went away.
    ("QuestionRevivalChecks", ["ClangNotch/Views/Notch/QuestionRevival.swift"], ""),
    ("AgentMixChecks", ["ClangNotch/Views/Notch/AgentMix.swift",
                        "ClangNotch/Models/ClaudeCodeModels.swift",
                        "ClangNotch/Models/AgentInputModels.swift"], L),
]

# The views must use the split values, not count/colour agy rows as Claude (2026-11-26 report:
# "● 작업 중 4  ✳ 4  🌀 1" for 1 Claude + 3 Gemini + 1 Codex).
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
menu = (root / "ClangNotch/Views/MenuBar/AgentMenuBarContentView.swift").read_text()
bar = (root / "ClangNotch/Window/MenuBarController.swift").read_text()

def body(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n    }\n", start)]

overview = body(view, "    private var agentOverview: some View {")
assert "claudeCodeManager.availableSessions.count" not in overview, "the 요약 줄 must not count agy rows as Claude"
assert "AgentSessionCounts(" in overview and "overviewAgentCount(GeminiSparkleIcon(), count)" in overview
assert 'L("Gemini 세션 \\(count)", "Gemini sessions: \\(count)")' in overview
glow = body(view, "    private var overviewGlow: GlowSweepText {")
assert "workingMix.glowAgents" in glow and "claudeHasRealActivity" not in glow, "overviewGlow reads AgentMix"
mix = body(view, "    private var workingMix: AgentMix {")
assert "filter { $0.value.isActive }" in mix and "codexHasRealActivity" in mix
# Closed wings: Gemini's question and the right wing next to Codex in Gemini's colour.
assert "? (claudeWaitingIsAgy ? geminiGlowColor : .orange) : .blue)" in view
wing = view[view.index("} else if showsSimultaneousClaudeWing {"):]
wing = wing[:wing.index("} else if let codexTool")]
assert wing.count("claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor") == 2, "both the label and the icons"
assert "glowColor: claudeGlowColor" not in wing
# The selected (maybe idle Claude) row's model and finished tool stay out of a Gemini turn.
assert "AgentModelPick.claudeThinkingModel(" in view and "extractModelName(claudeCodeManager.state.model)" not in view
assert "AgentModelPick.selectedToolBelongs(" in view
# NEEDS YOU cards name and colour an agy request as Gemini.
assert 'title: permissionIsAgy ? "NEEDS YOU · Gemini" : "NEEDS YOU · Claude"' in view
assert 'title: requestIsAgy ? "NEEDS YOU · Gemini" : "NEEDS YOU · Claude"' in view
assert 'sourceName: requestIsAgy ? "agy" : "Claude"' in view
# Menu bar: activity carries the split mix; header counts Gemini apart; every palette key has colours.
assert "case working(AgentMix, count: Int)" in menu and "AgentSessionCounts(" in menu and "claudeManagerIsAgy:" in menu
assert 'Text("Claude \\(claudeCodeManager.availableSessions.count)' not in menu
for key in ("claude+codex", "claude+gemini", "codex+gemini", "gemini", "codex"):
    assert 'case "%s":' % key in bar, key
# 2026-11-26 review: active rows told apart by id, sources switched off left out of the menu bar,
# three colours when all three work, and the model read past the icon cap.
assert "isAgyId: ClaudeSession.isAgyId" in mix and "availableSessions" not in mix
activity = body(menu, "    @MainActor static var current: MenuBarActivity {")
assert "unlisted" not in activity and "isAgyId: ClaudeSession.isAgyId" in activity
assert "showClaudeSide ? claudeManager.sessionsAwaitingInput.count : 0" in activity
assert "showCodex ? CodexManager.shared.pendingInputRequests.count : 0" in activity
assert "showClaudeSide ? claudeManager.sessionsNeedingPermission.count : 0" in activity
assert "showClaudeSide ? claudeManager.sessionStates" in activity and "showCodex ? CodexManager.shared.sessionStates" in activity
assert "settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.map(\\.isAgy) : []" in menu
assert "settings.showSourceCodex ? codexManager.availableSessions.count : 0" in menu
assert "agents.count >= 2" in glow and "tertiary: third?.glow" in glow
assert "tertiary: glow.tertiary" in overview
assert 'case "claude+codex+gemini": colors = Self.allThreeColors' in bar
motion = (root / "ClangNotch/Views/Notch/NotchMotion.swift").read_text()
assert "var tertiary: Color? = nil" in motion and "static func cycle(" in motion
assert "Array(claudeWorkingAll.prefix(ClosedAgentIconStack.maxIcons))" in view
assert "working: claudeWorkingAll.map" in view
# 2026-11-26 second review: switching a source in 설정 repaints a menu bar icon already up. The
# settings subscription in setup() must reach updateIconForCurrentState after the change lands
# (debounced, since objectWillChange fires before it), not only updateMenuBarVisibility, which
# repaints a newly made item only.
setup = body(bar, "    func setup() {")
settings_subs = [chunk for chunk in setup.split("AppSettings.shared.objectWillChange")[1:]]
assert any(".debounce(" in sub.split(".store(in:")[0] and "updateIconForCurrentState()" in sub.split(".store(in:")[0]
           for sub in settings_subs), "a settings change repaints the existing menu bar icon"
assert "updateMenuBarVisibility()" in settings_subs[0].split("}")[0], "the visibility switch still follows settings"
visibility = body(bar, "    private func updateMenuBarVisibility() {")
assert "if statusItem == nil {" in visibility  # why the separate repaint is needed
print("agent split wiring: ok")

# 2026-11-27 (형: 다른 세션 완료 알림이 꺼진 뒤 선택지 질문이 다시 떠야 함): the view routes every question change,
# every notice going away and every settled close through QuestionRevival.
on_claude = view[view.index(".onChange(of: claudeCodeManager.pendingInputRequests, initial: true)"):]
assert on_claude.split("}", 1)[0].strip().endswith("handleClaudeRequests(old: old, requests: requests)")
on_codex = view[view.index(".onChange(of: codexManager.pendingInputRequests, initial: true)"):]
assert on_codex.split("}", 1)[0].strip().endswith("handleCodexRequests(old: old, requests: requests)")
assert "QuestionRevival.claudePick(items, putAway: putAwayQuestionIDs)" in body(view, "    private func handleClaudeRequests(")
claude_handler = body(view, "    private func handleClaudeRequests(")
assert "let codexShowing = showQuestionNotice && codexInputRequest != nil" in claude_handler
assert "QuestionRevival.claudeArrival(items, putAway: putAwayQuestionIDs, old: Set(old.map(\\.id)))" in claude_handler
# 2026-11-27 review: the folds' own clean-up, the hover's delayed close and speed/tether ends re-check too.
assert body(view, "    private func handlePermissionQueue(").count("reviveAfterFold()") == 1
assert "reviveAfterFold()" in body(view, "    private func dismissDoneNotice(")
assert "resumeClosedNotch()" in body(view, "    private func dismissSpeedNotice(")
assert "resumeClosedNotch()" in body(view, "    private func dismissTetherNotice(")
hover = view[view.index("    private func handleHover("):view.index("    private func triggerClosedJellyReveal(")]
assert hover.index("guard !(notchVM.notchState == .peeking") < hover.index("dismissQuestionNotice()\n                        notchVM.close()")
restore = body(view, "    private func restorePeek() {")
assert restore.index("} else if reviveQuestion() {") < restore.index("} else if showSpeedNotice {") < restore.index("} else if let doneNotice {")
assert "|| revivableQuestion != nil" in body(view, "    private func hasNoticeAfter(")
closed = view[view.index("            .onChange(of: notchVM.notchState) { _, state in\n                // A request that came while the panel"):]
closed = closed[:closed.index("\n            }\n")]
assert "resumeClosedNotch()" in closed
resume = body(view, "    private func resumeClosedNotch(")
assert resume.index("handlePermissionQueue(permissionCenter.queue)") < resume.index("reviveAfterClose()")
# Only the user's own 닫기 / 이동 put a question away; the code paths that fold it don't.
assert view.count("onCollapse: { putAwayQuestion() }") == 1 and view.count("onDismiss: { putAwayQuestion() }") == 1
go = body(view, "    private func goToAskingSession() {")
assert go.count("putAwayQuestion()") == 2 and "dismissQuestionNotice()" not in go
# 닫기/이동 in the dropdown, and going to a session from the 전체 패널 (fourth review); nothing else.
assert view.count("putAwayQuestionIDs.insert(") == 4
# Second review: delivered Codex answers stay down, a Claude question on screen keeps it, the permission queue first.
assert 'codexManager.sentInputRequests[$0.id] != .delivered' in body(view, "    private func codexCandidates(")
assert "codex: codexCandidates(codexQuestionItems)" in body(view, "    private var revivableQuestion:")
codex_handler = body(view, "    private func handleCodexRequests(")
assert "QuestionRevival.codexArrival(candidates, putAway: putAwayQuestionIDs, old: oldIDs)" in codex_handler
assert "claudeInputRequest?.isWrapUp != true" in codex_handler
assert "guard !showPermissionNotice, permissionCenter.queue.isEmpty else { return }" in body(view, "    private func showInputNotice(")
assert body(view, "    private func restorePeek() {").split("\n")[2].strip() == "if !permissionCenter.queue.isEmpty {"
assert "(showPermissionNotice || !permissionCenter.queue.isEmpty)" in body(view, "    private func hasNoticeAfter(")
assert "!permissionCenter.queue.isEmpty" in body(view, "    private func handleCompletedTurn(")
assert "permissionCenter.queue.isEmpty" in body(view, "    private func triggerTetherNotice(")
assert "resumeClosedNotch()" in body(view, "    private func dismissDoneNotice(")
# Third review: covered delivered or put-away cards aren't reopened; only the 보냈어요 card on screen keeps its place.
restorable = body(view, "    private var hasRestorableQuestionNotice:")
assert "codexManager.sentInputRequests[request.id] != .delivered" in restorable and "putAwayQuestionIDs.contains" in restorable
assert "(permission ? hasRestorableQuestionNotice : showQuestionNotice)" in body(view, "    private func hasNoticeAfter(")
assert body(view, "    private func handlePermissionQueue(").count("clearStaleCoveredQuestion()") == 2
sent = body(view, "    private func handleCodexRequests(")
assert "let onDropdown = showQuestionNotice && notchVM.notchState == .peeking && !showPermissionNotice" in sent
assert "onDropdown && !putAwayQuestionIDs.contains(shown.id)" in sent
# Fourth review: every way from the 전체 패널 to a session puts that session's questions away.
assert view.count("openSessionFromPanel(") == 5   # the helper and its four callers
assert 'openSessionFromPanel(.codex, id, requestId: request.id)' in view
assert 'openSessionFromPanel(.claude, id, requestId: request.id)' in view
assert 'openSessionFromPanel(.claude, permissionSession.id)' in view
assert 'openSessionFromPanel(sessionDetail.agent == .codex ? .codex : .claude, sessionDetail.sessionId)' in view
helper = body(view, "    private func openSessionFromPanel(")
assert helper.index("putAwayQuestions(for: source, sessionId: sessionId)") < helper.index("focusSession(source, sessionId)")
# Fifth review: no question flag outlives its question on a closed notch; waiting finishes are re-checked.
assert "clearStaleCoveredQuestion()" in body(view, "    private func openSessionFromPanel(")
assert closed.index("clearStaleCoveredQuestion()") < closed.index("resumeClosedNotch()")
after_close = body(view, "    private func reviveAfterClose(")
assert after_close.index("if reviveQuestion() {") < after_close.index("showQuestionNotice = false")
assert after_close.index("Date().timeIntervalSince(pending.at) < 60 {") < after_close.index("showDoneNotice(pending)")
assert "} else if notchVM.notchState == .closed {" in body(view, "    private func dismissQuestionNotice(")
assert "resumeClosedNotch()" in body(view, "    private func dismissQuestionNotice(")
print("question revival wiring: ok")

# Diagnostics belong to transitions. Rendering and candidate queries stay side-effect free.
for signature, known in {
    "reviveAfterClose": (".reviveAfterClose, .revive", ".reviveAfterClose, .deferDisplay",
                         ".reviveAfterClose, .clear", ".pendingDone, .show", ".pendingDone, .discard"),
    "reviveQuestion": (".reviveQuestion, .revive",),
    "handleCompletedTurn": (".completedTurn, .show", ".completedTurn, .deferDisplay"),
    "dismissDoneNotice": (".dismissDone, .foldPeek", ".dismissDone, .restorePeek", ".dismissDone, .resumeClosed"),
    "handlePermissionQueue": (".permissionQueue, .show", ".permissionQueue, .foldPeek", ".permissionQueue, .restorePeek"),
    "putAwayQuestion": (".putAwayQuestion, .putAway",),
    "openSessionFromPanel": (".openSessionFromPanel, .putAway",),
    "handleClaudeRequests": (".claudeRequests", ".wrapUp", ".claudeArrival"),
    "handleCodexRequests": (".codexRequests, .exclude", ".codexRequests, .keep", ".codexArrival"),
}.items():
    branch = body(view, f"    private func {signature}(")
    assert all(code in branch for code in known), (signature, known)
for signature in ("    private func codexCandidates(", "    private var revivableQuestion:"):
    assert "recordDecision(" not in body(view, signature), signature
assert "recordDecision(" not in hover
assert "NotchDecisionLog.shared.record(event.rawValue, fields: fields)" in body(view, "    private func recordDecision(")
print("decision log transition wiring: ok")

with tempfile.TemporaryDirectory(prefix="clangnotch-standalone-checks-") as folder:
    for name, sources, stand_ins in checks:
        stub = Path(folder) / f"{name}StandIns.swift"
        stub.write_text("import Foundation\n" + stand_ins)
        binary = Path(folder) / name
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                        *[str(root / source) for source in sources],
                        str(root / "tests" / f"{name}.swift"), str(stub), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
