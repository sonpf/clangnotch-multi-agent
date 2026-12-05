import SwiftUI
import Combine
import AppKit

enum NotchMode: String, CaseIterable, Identifiable {
    case ai, clipboard, volume, sidecar, keyboardLock, battery, speed

    var id: String { rawValue }

    var expandedSize: CGSize { openNotchSize }

    /// 탐색 메뉴와 설정에서 표시하는 이름.
    var label: String {
        switch self {
        case .ai:           return "Agents"
        case .clipboard:    return "Clipboard"
        case .volume:       return "Volume"
        case .sidecar:      return "Sidecar"
        case .keyboardLock: return "Keyboard"
        case .battery:      return "Battery"
        case .speed:        return "Speed"
        }
    }

    /// 저장은 rawValue 쉼표 나열. 저장값에 없는 케이스(나중에 추가된 탭)는 뒤에 붙인다.
    static func order(from stored: String) -> [NotchMode] {
        let saved = stored.split(separator: ",").compactMap { NotchMode(rawValue: String($0)) }
        return saved + allCases.filter { !saved.contains($0) }
    }

}

struct ClangNotchContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var notchVM = NotchViewModel()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var appearance = NotchAppearance.shared
    @StateObject private var claudeCodeManager = ClaudeCodeManager.shared
    @StateObject private var codexManager = CodexManager.shared
    // Not observed: only the tabs they are handed to read what these publish, and a copy
    // or a change in the sounding apps would otherwise redraw the whole notch.
    private let clipboardManager = ClipboardManager.shared
    private let audioMixer = AudioMixerManager.shared
    private let sidecarManager = SidecarManager.shared
    @StateObject private var keyboardLockManager = KeyboardLockManager.shared
    @StateObject private var batteryManager = BatteryManager.shared
    @StateObject private var tetherMonitor = TetherPlaceMonitor.shared
    @StateObject private var nowPlayingMonitor = NowPlayingMonitor.shared
    @StateObject private var speedTest = SpeedTestManager.shared
    /// Which closed wing the cursor rests on (`wingFade`).
    @ObservedObject private var ui = UICoordinator.shared
    @State private var expandedMode: NotchMode = .ai
    @State private var hoverTask: Task<Void, Never>?
    @State private var hoverExitNotBefore = Date.distantPast
    @State private var isMenuTracking = false
    @State private var showStartupGlow = false
    @State private var startupGlowTask: Task<Void, Never>?
    @State private var showQuestionNotice = false
    /// The 질문 드롭다운 grown with its 확대 버튼 (Claude questions only).
    @State private var questionExpanded = false
    /// The 닫기 알약 of the 질문 드롭다운 or 다음 단계 드롭다운 is open. Cleared as a dropdown
    /// comes in, not as one goes, so the one folding away keeps showing its capsule.
    @State private var questionDismissOpen = false
    @State private var codexInputRequest: CodexInputRequest?
    @State private var claudeInputRequest: ClaudeInputRequest?
    /// A Claude or Codex turn that just finished normally; the closed wings show Done for 3s.
    @State private var doneFlash: DoneFlash?
    @State private var doneFlashTask: Task<Void, Never>?
    /// Bumped when a working session reaches the hard hat (아이콘 모자), to redraw the wing.
    @State private var hatClock = 0
    @StateObject private var permissionCenter = PermissionRequestCenter.shared
    @State private var showPermissionNotice = false
    /// The request on screen, kept so the dropdown still shows it while folding away.
    @State private var shownPermission: PermissionRequestItem?
    /// The session the 세션 화면 shows, opened from a 세션 줄.
    @State private var sessionDetail: SessionDetailTarget?
    @State private var doneNotice: DoneNotice?
    @State private var doneNoticeTask: Task<Void, Never>?
    /// A finish that came while another dropdown held the notch; shown once that one goes.
    @State private var pendingDoneNotice: DoneNotice?
    /// Questions the user put away (닫기, 이동): they stay in the NEEDS YOU 카드 but don't drop back in by
    /// themselves. Every other unanswered question does, once nothing else holds the notch (2026-11-27).
    @State private var putAwayQuestionIDs: Set<String> = []
    @State private var showSpeedNotice = false
    @State private var speedPeekTask: Task<Void, Never>?
    @State private var speedDismissTask: Task<Void, Never>?
    @State private var tetherPlaceName: String?
    @State private var tetherNoticeTask: Task<Void, Never>?
    @State private var closedJellyScaleX: CGFloat = 1
    @State private var closedJellyScaleY: CGFloat = 1
    @State private var closedJellyContentOpacity: Double = 1
    @State private var showClosedJellyRipple = false
    @State private var closedJellyTask: Task<Void, Never>?
    @State private var showClosedJellyDismiss = false
    @State private var closedJellyDismissTask: Task<Void, Never>?
    @State private var closedDisplayedLabel = ""
    @State private var pendingClosedLabel: String?
    @State private var closedLabelTransitionTask: Task<Void, Never>?
    /// False while the surface resizes between states; the glow waits for it.
    @State private var isGlowSettled = true
    @State private var glowSettleTask: Task<Void, Never>?
    /// Whether the current resize started from the closed notch.
    @State private var glowExpandsFromClosed = false

    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)
    private var sizeAnimation: Animation {
        guard notchVM.notchState == .closed else { return reduceMotion ? animationSpring : notchOpenSpring }
        // A collapse keeps its own curve until it lands; after that the size only changes
        // for the wings, which must match `closedWingResizeAnimation` on the wing content.
        return notchVM.isSettlingClosed ? notchVM.closeAnimation : closedWingResizeAnimation
    }
    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86)
    }

    private var modeContentTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .blurFade(radius: 6).combined(with: .scale(scale: 0.985, anchor: .top))
    }

    private let startupGlowColor = Color(red: 0.55, green: 0.8, blue: 0.9)
    private let startupBrightColor = Color(red: 0.75, green: 0.9, blue: 1.0)
    private let errorGlowColor = Color(red: 0.9, green: 0.2, blue: 0.2)
    private let errorBrightColor = Color(red: 1.0, green: 0.3, blue: 0.3)
    private let claudeGlowColor = Color(red: 0.9, green: 0.4, blue: 0.1)
    private let claudeBrightColor = Color(red: 1.0, green: 0.55, blue: 0.2)
    // Raised to Claude-level luminance: the darker blue left the sweeping border
    // looking grainy and sluggish against the black notch.
    private let codexGlowColor = Color(red: 0.2, green: 0.5, blue: 1.0)
    private let codexBrightColor = Color(red: 0.5, green: 0.75, blue: 1.0)
    // The closed wing's GPT icon glow keeps the original Codex blue.
    private let codexIndicatorColor = Color(red: 0.1, green: 0.3, blue: 0.7)
    // Gemini / Antigravity CLI (agy) mint emerald glow (2026-11-21 user: #10D6A0 / #5CF2C6).
    private let geminiGlowColor = Color(red: 0.06, green: 0.84, blue: 0.63)
    private let geminiBrightColor = Color(red: 0.36, green: 0.95, blue: 0.78)
    // Apple Pay's confirmation blue (dark-mode system blue).
    private let doneBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    private struct DoneFlash: Equatable {
        enum Source { case claude, codex }
        let id = UUID()
        let source: Source
        /// The finished turn; tapping the Done wing goes to its session.
        var turn: CompletedTurn?
    }

    private struct DoneNotice: Equatable {
        let source: DoneFlash.Source
        let turn: CompletedTurn
        let projectName: String
        // `var` so a check can hand in an older time (60 s rule in `reviveAfterClose`); the app never sets it.
        var at = Date()
    }

    private var isExpanded: Bool {
        notchVM.notchState == .open || notchVM.notchState == .peeking
    }

    /// 설정 › 노치 › 노치 색, for the whole notch, closed wings included.
    private var theme: NotchTheme { appearance.theme(settings) }

    private var notchScheme: ColorScheme { theme.scheme }

    private var topCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.bottom : cornerRadiusInsets.closed.bottom
    }

    /// Determines if Claude Code has real activity (not just grace period)
    private var claudeHasRealActivity: Bool {
        claudeCodeManager.state.isActive
            || claudeCodeManager.sessionStates.values.contains { $0.isActive }
    }

    /// Determines if Codex has real activity (not just grace period)
    private var codexHasRealActivity: Bool {
        settings.showSourceCodex && (codexManager.state.isActive
            || codexManager.sessionStates.values.contains { $0.isActive })
    }

    private var hasSimultaneousClaudeCodexActivity: Bool {
        claudeHasRealActivity && codexHasRealActivity
    }

    /// Any AI source currently active.
    private var anyAIActive: Bool {
        claudeCodeManager.hasAnySessionActivity
            || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
    }

    /// Real work state used for the one-shot closed-notch entrance. Retained idle
    /// sessions do not retrigger it, and tool changes keep the current panel steady.
    private var hasLiveAgentActivity: Bool {
        claudeHasRealActivity || codexHasRealActivity
    }

    private var hasClipboard: Bool {
        settings.enableClipboardHistory
    }

    private var hasVolume: Bool { settings.enableAudioMixer }

    private var hasSidecar: Bool { settings.enableSidecar }

    private var hasBattery: Bool { settings.enableBattery }

    private var hasSpeedTest: Bool { settings.enableSpeedTest }

    /// 열린 헤더는 요약 줄과 헤더 버튼이 물리 노치 아래에 한 줄 더 들어가야 한다.
    private var headerHeight: CGFloat {
        notchVM.notchState == .open ? notchVM.closedNotchSize.height + openHeaderHeight : notchVM.closedNotchSize.height
    }

    /// 설정에서 지정한 순서대로, 지금 쓸 수 있는 탭만. 탭이 보이는지는 설정 › 기능의 스위치
    /// 하나로만 정한다(2026-11-12: 노치 › 탭의 체크박스와 둘이서 엇갈려 없앰).
    private var visibleModes: [NotchMode] {
        NotchMode.order(from: settings.notchModeOrder).filter(isAvailable)
    }

    /// 고른 탭이 숨겨지거나 사라졌으면 남은 첫 탭으로 넘어간다.
    private var activeMode: NotchMode {
        visibleModes.contains(expandedMode) ? expandedMode : (visibleModes.first ?? .ai)
    }

    private func isAvailable(_ mode: NotchMode) -> Bool {
        switch mode {
        case .ai:           return true
        case .clipboard:    return hasClipboard
        case .volume:       return hasVolume
        case .sidecar:      return hasSidecar
        case .keyboardLock: return hasKeyboardLock
        case .battery:      return hasBattery
        case .speed:        return hasSpeedTest
        }
    }

    /// Also true while actually locked, even if the setting was turned off mid-lock —
    /// the unlock control must never disappear while the keyboard is still blocked.
    private var hasKeyboardLock: Bool { settings.enableKeyboardLock || keyboardLockManager.isLocked }

    /// A collapse from the panel keeps the surface black until it lands on the physical notch,
    /// then drops it in one frame — it already sits under the camera housing, so no exit effect.
    private var notchBackground: Color {
        notchActive || notchVM.isSettlingClosed ? theme.surface ?? .black : .clear
    }

    /// Whether to draw the notch chrome at all. When fully idle (no AI, not
    /// expanded) the notch is invisible — no black bar under the physical notch.
    private var baseNotchActive: Bool {
        notchVM.notchState != .closed
            || anyAIActive
            || keyboardLockManager.isLocked
            || tetherMonitor.activePlaceName != nil
            || !claudeCodeManager.sessionsNeedingPermission.isEmpty
            || !claudeCodeManager.sessionsAwaitingInput.isEmpty
            || (settings.showSourceCodex && !codexManager.pendingInputRequests.isEmpty)
            || batteryManager.closedNotchLowBattery != nil
            || doneFlash != nil
            || nowPlayingMonitor.isShowing
    }

    private var notchActive: Bool {
        baseNotchActive || showClosedJellyDismiss
    }

    /// Activity-glow border condition (extracted to keep the body type-checkable).
    private var shouldShowActivityGlow: Bool {
        // Also traces the open panel's and the dropdown's outline while an agent works.
        guard doneFlash == nil else { return false }
        // A question or permission dropdown glows even though the asking session sits idle waiting.
        if notchVM.notchState == .peeking && (showQuestionNotice || showPermissionNotice) { return true }
        // The 완료 드롭다운 glows only for work still really going on: the finished session's
        // activity grace period lit it and then cut it off mid-dropdown.
        if notchVM.notchState == .peeking && doneNotice != nil {
            return claudeHasRealActivity || codexHasRealActivity
        }
        return claudeCodeManager.hasAnySessionActivity
            || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
    }

    /// Opening from closed, the tethering glow is the same closed-sweep view it already was,
    /// so it resizes with the surface and needs no hiding — the warning never blinks out.
    /// A startup or error glow drawn while closed means the tethering glow is new: hide it.
    private var tetherGlowGrowsWithSurface: Bool {
        glowExpandsFromClosed && notchVM.notchState != .closed
            && tetherMonitor.activePlaceName != nil
            && !showStartupGlow
    }

    /// Glow border overlay (extracted from the body modifier chain for type-check speed).
    @ViewBuilder
    private var glowOverlay: some View {
        ZStack {
            if showStartupGlow && notchVM.notchState == .closed {
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: startupGlowColor, brightColor: startupBrightColor, wingFade: wingFade)
            } else if tetherMonitor.activePlaceName != nil {
                // Tethering at a saved place: the glow sweeps red, agents working or not.
                // Opening from closed, it keeps the closed sweep until the surface settles.
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: errorGlowColor, brightColor: errorBrightColor,
                                tracesOutline: notchVM.notchState != .closed
                                    && (isGlowSettled || !glowExpandsFromClosed),
                                wingFade: wingFade)
            } else if shouldShowActivityGlow {
                let peekingNotice = (showQuestionNotice || showPermissionNotice) && notchVM.notchState == .peeking
                let showBothSources = hasSimultaneousClaudeCodexActivity && !peekingNotice
                let showClaudeAndAgy = !showBothSources && hasSimultaneousClaudeAgyActivity && !peekingNotice
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: showBothSources ? codexGlowColor : (showClaudeAndAgy ? geminiGlowColor : currentGlowColor),
                                brightColor: showBothSources ? codexBrightColor : (showClaudeAndAgy ? geminiBrightColor : currentBrightColor),
                                secondaryGlowColor: showBothSources ? (claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor) : (showClaudeAndAgy ? claudeGlowColor : nil),
                                secondaryBrightColor: showBothSources ? (claudeActiveIsAgyOnly ? geminiBrightColor : claudeBrightColor) : (showClaudeAndAgy ? claudeBrightColor : nil),
                                tracesOutline: notchVM.notchState != .closed,
                                wingFade: wingFade)
            }

            if showClosedJellyRipple && notchVM.notchState == .closed {
                ClosedNotchJellyRipple(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    // Music springing the wings out on a quiet notch ripples in the artwork's
                    // colour, not the agents' (it came out Claude orange, user 2026-11-12).
                    glowColor: !hasLiveAgentActivity && nowPlayingMonitor.isShowing
                        ? Color(nsColor: nowPlayingMonitor.nowPlaying?.accent ?? .white)
                        : currentBrightColor
                )
                // Past its edges too, where the ripple spreads.
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }

            if notchVM.notchState == .closed && !closedDisplayedLabel.isEmpty {
                ClosedNotchToolTransitionWipe(
                    trigger: closedDisplayedLabel,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    glowColor: hasSimultaneousClaudeCodexActivity ? codexBrightColor : currentBrightColor,
                    secondaryGlowColor: hasSimultaneousClaudeCodexActivity ? claudeBrightColor : nil
                )
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }
        }
    }

    /// Tint of the selected tab chip.
    private let chipAccent = NotchPalette.accent
    /// Keyboard-lock indicator — amber, the app's "something is held" tone.
    private let lockedTint = Color(red: 1.0, green: 0.78, blue: 0.3)

    /// Cursor enter(true)/exit(false) over the notch, from the coordinator's monitor.
    private var cursorHoverPublisher: AnyPublisher<Bool, Never> {
        let enter = NotificationCenter.default.publisher(for: .notchCursorEntered).map { _ in true }
        let exit = NotificationCenter.default.publisher(for: .notchCursorExited).map { _ in false }
        return enter.merge(with: exit).eraseToAnyPublisher()
    }

    private func isAgySession(_ sessionId: String) -> Bool {
        claudeCodeManager.availableSessions.first { $0.id == sessionId }?.isAgy == true
    }

    /// True when the active session(s) in ClaudeCodeManager are agy (Gemini CLI) only.
    private var claudeActiveIsAgyOnly: Bool {
        let active = claudeCodeManager.availableSessions.filter {
            claudeCodeManager.sessionStates[$0.id]?.isActive == true
        }
        return !active.isEmpty && active.allSatisfy(\.isAgy)
    }

    /// True when both a Claude session and an agy session are active simultaneously.
    private var hasSimultaneousClaudeAgyActivity: Bool {
        let active = claudeCodeManager.availableSessions.filter {
            claudeCodeManager.sessionStates[$0.id]?.isActive == true
        }
        return active.contains(where: \.isAgy) && active.contains(where: { !$0.isAgy })
    }

    /// Who works right now, Gemini apart from Claude (AgentMix.swift).
    private var workingMix: AgentMix {
        // Every active row, told agy or Claude by its own id (also before it is listed).
        let workingIds = claudeCodeManager.sessionStates.filter { $0.value.isActive }.map(\.key)
        return AgentMix(workingIds: settings.showSourceClaudeCode ? workingIds : [],
                        isAgyId: ClaudeSession.isAgyId, codex: codexHasRealActivity)
    }

    private func glowColors(_ agent: AgentMix.Agent) -> (glow: Color, bright: Color) {
        switch agent {
        case .claude: return (claudeGlowColor, claudeBrightColor)
        case .gemini: return (geminiGlowColor, geminiBrightColor)
        case .codex: return (codexGlowColor, codexBrightColor)
        }
    }

    private var claudeWaitingIsAgy: Bool {
        if let sid = claudeCodeManager.sessionsAwaitingInput.first?.id {
            return isAgySession(sid)
        }
        return false
    }

    /// Determines which glow color to use based on active source
    private var currentGlowColor: Color {
        if showPermissionNotice && notchVM.notchState == .peeking {
            return permissionCenter.queue.first.map { agentAccent($0.agent) } ?? claudeGlowColor
        }
        if showQuestionNotice && notchVM.notchState == .peeking {
            if codexInputRequest != nil { return codexGlowColor }
            return claudeWaitingIsAgy ? geminiGlowColor : claudeGlowColor
        }
        if claudeHasRealActivity {
            return claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor
        } else if codexHasRealActivity {
            return codexGlowColor
        } else if settings.showSourceCodex && codexManager.hasAnySessionActivity && !claudeCodeManager.hasAnySessionActivity {
            return codexGlowColor
        }
        return claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor
    }

    /// Determines which bright color to use based on active source
    private var currentBrightColor: Color {
        if showPermissionNotice && notchVM.notchState == .peeking {
            switch permissionCenter.queue.first?.agent {
            case .codex: return codexBrightColor
            case .gemini: return geminiBrightColor
            default: return claudeBrightColor
            }
        }
        if showQuestionNotice && notchVM.notchState == .peeking {
            if codexInputRequest != nil { return codexBrightColor }
            return claudeWaitingIsAgy ? geminiBrightColor : claudeBrightColor
        }
        if claudeHasRealActivity {
            return claudeActiveIsAgyOnly ? geminiBrightColor : claudeBrightColor
        } else if codexHasRealActivity {
            return codexBrightColor
        } else if settings.showSourceCodex && codexManager.hasAnySessionActivity && !claudeCodeManager.hasAnySessionActivity {
            return codexBrightColor
        }
        return claudeActiveIsAgyOnly ? geminiBrightColor : claudeBrightColor
    }

    /// Visible notch outline for the current state; the closed body is one header tall.
    private var notchSurfaceSize: CGSize {
        CGSize(width: notchVM.notchSize.width,
               height: isExpanded ? notchVM.notchSize.height : notchVM.closedNotchSize.height)
    }

    /// With no wings the closed surface is the bare notch, and `NotchShape` sets its sides
    /// `topCornerRadius` in from the frame — 4pt inside the camera housing, so the startup
    /// glow traced a line inside the notch. Widen the glow by both flares so its sides land
    /// just outside the housing. With wings the sides are out in the menu bar anyway.
    private var glowSurfaceWidth: CGFloat {
        guard notchVM.notchState == .closed,
              notchVM.notchSize.width <= notchVM.closedNotchSize.width + 0.5 else { return notchSurfaceSize.width }
        return notchVM.closedNotchSize.width + topCornerRadius * 2
    }

    private var notchVisual: some View {
        notchBody
            .padding(.horizontal, isExpanded ? expandedNotchInset : cornerRadiusInsets.closed.bottom)
            .padding(.bottom, isExpanded ? 12 : 0)
            // Keep one centred frame identity through closed, peek, and open states.
            // Conditional insertion here made the open header lay out from one side first.
            .frame(width: notchVM.notchSize.width,
                   height: isExpanded ? notchVM.notchSize.height : nil, alignment: .top)
            .overlay(alignment: .bottomTrailing) {
                if showsQuestionResizeHandle {
                    CornerResizeHandle(cornerRadius: cornerRadiusInsets.opened.bottom) { toggleQuestionExpanded() }
                        // In the surface's own corner: its sides sit the top corner radius in.
                        .padding(.trailing, cornerRadiusInsets.opened.top)
                        .help(questionExpanded ? L("작게", "Smaller") : L("크게", "Larger"))
                        .transition(.opacity)
                }
            }
            .contentShape(
                NotchShape(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius
                )
            )
            // The window is click-through except over the notch, so the coordinator's
            // cursor monitor drives hover (SwiftUI's own .onHover can't fire reliably).
            .onReceive(cursorHoverPublisher) { hovering in
                handleHover(hovering)
            }
            .onTapGesture {
                // Only open on tap. Don't close when tapping empty space while open —
                // a near-miss on a button shouldn't dismiss the notch (closing is
                // handled by the cursor leaving the notch region).
                if notchVM.notchState == .closed {
                    if let doneFlash, let turn = doneFlash.turn {
                        focusSession(doneFlash.source, turn.sessionId)
                        return
                    }
                    openSelectedMode()
                } else if notchVM.notchState == .peeking, doneNotice != nil,
                          !showPermissionNotice, !showQuestionNotice {
                    // Hovering holds the 완료 드롭다운 to read it; a click opens the notch,
                    // which used to wait until the dropdown had folded away by itself.
                    doneNoticeTask?.cancel()
                    doneNotice = nil
                    openSelectedMode()
                }
            }
            // The mask, glow and jelly scale sit on a fixed-width container, and only the
            // shapes inside them resize. With those effects on the resizing frame itself,
            // its content was drawn relative to the frame's moving left edge: opening slid
            // everything ~65pt sideways and the right side trailed in last.
            .frame(width: windowSize.width, alignment: .top)
            .background(alignment: .top) {
                // Both layers stay mounted so their frame animates in step with the mask.
                // Swapping views on close inserted the closed background at its final size
                // while the mask was still shrinking, and its square corners showed.
                ZStack {
                    notchBackground
                    // A chosen colour is flat everywhere; only the original dark look has
                    // the open notch's black-to-slate fade.
                    if theme.surface == nil {
                        LinearGradient(colors: [.black, NotchPalette.background], startPoint: .top, endPoint: .bottom)
                            .opacity(notchVM.notchState == .open ? 1 : 0)
                    }
                }
                .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            .mask(alignment: .top) {
                // The animation sits on the mask alone: on the whole notch it would also take over
                // a dropdown coming down while the cursor rests on a wing.
                WingFadeMask(fade: wingFade)
                    .animation(WingFade.animation, value: wingFade)
                    .clipShape(NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius))
                    .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            // With the surface it hangs from, so it takes the closed notch's jelly scale too.
            .overlay(alignment: .top) {
                if settings.wingOpenHint {
                    WingOpenHint(notchHeight: notchVM.closedNotchSize.height, shown: !wingFade.isSolid,
                                 surface: theme.surface ?? .black)
                }
            }
            .overlay(alignment: .top) {
                glowOverlay
                    .frame(width: glowSurfaceWidth, height: notchSurfaceSize.height)
                    // Switching state swaps the glow for a new view that appears at its
                    // final size, ahead of the still-resizing surface; fade it in after.
                    .opacity(isGlowSettled || tetherGlowGrowsWithSurface ? 1 : 0)
            }
            .modifier(IdleLandingFade(height: notchSurfaceSize.height,
                                      closedHeight: notchVM.closedNotchSize.height,
                                      isLanding: notchVM.isSettlingClosed && !baseNotchActive))
            .onChange(of: notchVM.notchState) { oldState, newState in
                // Dropdown <-> open panel keeps the same outline-tracing glow, which resizes
                // with the surface; hiding it there only blinked it out for half a second.
                guard (oldState == .closed) != (newState == .closed) else { return }
                glowSettleTask?.cancel()
                var hide = Transaction(animation: nil)
                hide.disablesAnimations = true
                withTransaction(hide) {
                    isGlowSettled = false
                    glowExpandsFromClosed = oldState == .closed
                }
                // A collapse lands when its own curve ends; waiting the open spring's 450ms
                // there left the closed notch without its glow for a moment.
                let wait = newState == .closed ? notchVM.closeDuration : 0.45
                glowSettleTask = Task {
                    // The open spring is still settling at 300ms; a glow drawn then rides the bounce.
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeIn(duration: 0.2)) { isGlowSettled = true }
                }
            }
            // Presentation-only deformation: layout and the panel's click-through
            // region stay fixed while the closed surface grows out from the camera.
            .scaleEffect(
                x: closedJellyScaleX,
                y: closedJellyScaleY,
                anchor: .top
            )
    }

    private var notchChangesA: some View {
        notchVisual
                .onChange(of: notchVM.notchState) { _, newState in
                    if newState != .closed {
                        resetClosedJellyReveal()
                    }
                    // Opening goes back to the tabs' size (a 세션 화면 left it wider).
                    if newState == .open {
                        notchVM.resizeOpen(to: activeMode.expandedSize)
                    }
                    updateInteractiveRegion()
                }
                .onChange(of: notchVM.notchSize) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.wingStepAside) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.showSourceCodex) { _, enabled in
                    codexManager.setTrackingEnabled(enabled)
                }
    }

    private var layoutChanges: some View {
        notchChangesA
            // The mixer looks up audio processes often only while its tab is on screen.
            .onChange(of: notchVM.notchState == .open && activeMode == .volume, initial: true) { _, visible in
                audioMixer.setTabVisible(visible)
            }
            .onChange(of: activeMode) { _, mode in
                hoverExitNotBefore = Date().addingTimeInterval(0.55)
                sessionDetail = nil
                notchVM.resizeOpen(to: mode.expandedSize)
            }
            .onChange(of: permissionCenter.queue) { _, queue in
                handlePermissionQueue(queue)
            }
            // Answer buttons and Send are taller than the read-only list: re-fit.
            .onChange(of: permissionCenter.answerableQuestionSessions) { _, _ in
                if showQuestionNotice, !showPermissionNotice, let request = claudeInputRequest {
                    triggerClaudeInputNotice(request)
                }
            }
            .onChange(of: notchVM.notchState) { _, state in
                // A request that came while the panel was open drops in once it closes.
                // Waits out the close animation, like the speed notice, so the two don't fight.
                if state == .closed { sessionDetail = nil }
                guard state == .closed else { return }
                // A delivered or put-away card's flag goes now; a question still worth bringing back keeps it for
                // the 0.4 s below, so a finish in between waits behind it (fifth review).
                clearStaleCoveredQuestion()
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard notchVM.notchState == .closed else { return }
                    // A permission request first; else, whatever closed the notch (a 완료 드롭다운 folding, the panel,
                    // a race), an unanswered question the user didn't put away comes back (2026-11-27).
                    resumeClosedNotch()
                }
            }
    }

    private var decoratedNotch: some View {
        VStack(spacing: 0) {
            layoutChanges
                .onChange(of: hasLiveAgentActivity) { wasActive, isActive in
                    if !wasActive && isActive {
                        cancelClosedJellyDismiss()
                        triggerClosedJellyReveal()
                    } else if !isActive {
                        resetClosedJellyReveal()
                    }
                }
                // Music starting on a quiet notch springs out like the agents' wings do,
                // instead of the surface popping up at full size.
                .onChange(of: nowPlayingMonitor.isShowing) { wasShowing, isShowing in
                    guard !wasShowing, isShowing, !hasLiveAgentActivity, tetherMonitor.activePlaceName == nil else { return }
                    cancelClosedJellyDismiss()
                    triggerClosedJellyReveal()
                }
                .onChange(of: claudeCodeManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceClaudeCode else { return }
                    handleCompletedTurn(turn, .claude)
                }
                .onChange(of: codexManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceCodex else { return }
                    handleCompletedTurn(turn, .codex)
                }
                .onChange(of: baseNotchActive) { wasActive, isActive in
                    // A collapse from the panel lands on the notch and clears there instead.
                    if wasActive && !isActive && !notchVM.isSettlingClosed {
                        triggerClosedJellyDismiss()
                    } else if isActive {
                        cancelClosedJellyDismiss()
                    }
                }
                .onChange(of: notchVM.isSettlingClosed) { _, settling in
                    // A collapse that landed on an idle notch skipped the dismiss above, so its
                    // wide layout would make the next entrance grow the black surface behind
                    // an already-full-size glow. Reset it now, while the surface is clear.
                    guard !settling else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !baseNotchActive, notchVM.notchState == .closed {
                            notchVM.resetClosedPresentationAfterDismiss()
                        }
                    }
                }
                .onChange(of: claudeCodeManager.pendingInputRequests, initial: true) { old, requests in
                    handleClaudeRequests(old: old, requests: requests)
                }
                .onChange(of: codexManager.pendingInputRequests, initial: true) { old, requests in
                    handleCodexRequests(old: old, requests: requests)
                }
                .onChange(of: notchVM.notchState) { _, newState in
                    handleSpeedNotchState(newState)
                    if newState != .peeking { dismissTetherNotice() }
                }
                .onChange(of: speedTest.phase) { _, newPhase in
                    handleSpeedPhase(newPhase)
                }
                .onChange(of: tetherMonitor.alert) { _, alert in
                    if let alert { triggerTetherNotice(alert.placeName) }
                }
                .shadow(
                    color: isExpanded ? .black.opacity(0.6) : .clear,
                    radius: 8
                )
                .animation(sizeAnimation, value: notchVM.notchState)
                .animation(sizeAnimation, value: notchVM.notchSize)
        }
    }

    var body: some View {
        decoratedNotch
        .padding(.bottom, isExpanded ? 8 : closedNotchGlowPadding)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .overlay(alignment: .top) {
            ClipboardOrbView(surfaceWidth: notchVM.notchSize.width, surfaceHeight: notchVM.closedNotchSize.height,
                             fromSurface: (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0 || baseNotchActive,
                             enabled: settings.clipboardOrb && settings.enableClipboardHistory
                                && notchVM.notchState == .closed && ui.isVisible,
                             direction: settings.clipboardOrbDirection,
                             style: settings.clipboardOrbStyle,
                             holdSeconds: settings.foldSecondsCopy)
        }
        .compositingGroup()
        .environment(\.colorScheme, notchScheme)
        .preferredColorScheme(notchScheme)
        // ⌘1–⌘7 pick the nth visible tab, but only while open: the tap that supplies them
        // is created on open and torn down on close, so nothing is intercepted otherwise.
        .onChange(of: notchVM.notchState) { _, state in
            NotchTabShortcuts.shared.setActive(state == .open)
            AirPodsDropdown.shared.notchState = state
            AirPodsDropdown.media.notchState = state
            // 배경 따라: catches a wallpaper changed since the last look.
            if state != .closed { appearance.refreshWallpaper() }
        }
        .onChange(of: settings.notchAppearance) { appearance.refreshWallpaper() }
        // The 조절창 moves under the open notch instead of covering it.
        .onChange(of: notchVM.notchState == .open ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            SystemControlOSD.shared.openNotchDepth = depth
        }
        // The 에어팟 드롭다운 stays up under a dropdown that comes down meanwhile.
        .onChange(of: notchVM.notchState == .peeking ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            AirPodsDropdown.shared.peekDepth = depth
            AirPodsDropdown.media.peekDepth = depth
        }
        .onChange(of: settings.notchWallpaperSource) { appearance.refreshWallpaper() }
        .onAppear { appearance.refreshWallpaper() }
        .onReceive(NotificationCenter.default.publisher(for: .notchOpenBattery)) { _ in
            guard visibleModes.contains(.battery) else { return }
            expandedMode = .battery
            openSelectedMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchSelectTab)) { note in
            guard notchVM.notchState == .open, let index = note.userInfo?["index"] as? Int,
                  visibleModes.indices.contains(index) else { return }
            withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[index] }
        }
        // Nag again while something keeps waiting: every N minutes, the attention sound for
        // the first waiting session that isn't muted. Next-step boxes don't count; they linger.
        .task(id: "\(waitingSessionIDs)-\(settings.attentionReminderMinutes)") {
            let minutes = settings.attentionReminderMinutes
            guard minutes > 0, !waitingSessionIDs.isEmpty else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                // Looking at the open notch already; no need to nag.
                if notchVM.notchState != .open,
                   let id = waitingSessionIDs.first(where: { !NotchSounds.isMuted($0) }) {
                    NotchSounds.playAttention(for: id)
                }
            }
        }
        // A context menu (세션 줄 right-click) draws outside the notch; leaving for it
        // mustn't close the notch under the menu. Re-check once the menu is gone.
        // Only while the notch is open: a Picker in the Settings window must not touch it.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard notchVM.notchState == .open else { return }
            isMenuTracking = true
            hoverTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard isMenuTracking else { return }
            isMenuTracking = false
            // The cursor monitor sat idle while the menu tracked; read the cursor fresh.
            UICoordinator.shared.refreshClickThrough()
            if !UICoordinator.shared.cursorOverNotch { handleHover(false) }
        }
        .onAppear {
            triggerStartupGlow()
            if hasLiveAgentActivity {
                triggerClosedJellyReveal()
            }
            updateInteractiveRegion()
            // Start Claude Usage quota tracking if enabled (warms the webview session;
            // surfaces the inline login if not authenticated yet).
            if settings.enableClaudeUsage {
                ClaudeUsageManager.shared.startRefreshing()
            }
            NowPlayingMonitor.shared.sync()
            // Restores the T world session and starts its keep-alive without waiting for a card.
            Task { await TWorldSession.shared.prepare() }
            if settings.enableAudioMixer { audioMixer.start() }
            // 배터리 부족 알림은 탭을 열지 않아도 울려야 하므로 기동 시부터 감시한다.
            if settings.enableBattery { batteryManager.startMonitoring() }
            tetherMonitor.start()
        }
        .onDisappear {
            NotchTabShortcuts.shared.setActive(false)
            startupGlowTask?.cancel()
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            tetherNoticeTask?.cancel()
            closedJellyTask?.cancel()
            closedJellyDismissTask?.cancel()
            closedLabelTransitionTask?.cancel()
            glowSettleTask?.cancel()
            doneFlashTask?.cancel()
            doneNoticeTask?.cancel()
        }
    }

    @ViewBuilder
    private var notchBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header - always visible
            notchHeader
                .frame(height: headerHeight)

            // Expanded content
            if notchVM.notchState == .open {
                expandedContent
                    .frame(height: max(0, notchVM.notchSize.height - headerHeight - 12))
                    .transition(reduceMotion ? .opacity : .blurFade(radius: 10))
            } else if notchVM.notchState == .peeking {
                peekContent
                    .frame(height: max(0, notchVM.notchSize.height - notchVM.closedNotchSize.height - 12))
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var notchHeader: some View {
        if notchVM.notchState == .closed {
            closedHeader
        } else if notchVM.notchState == .peeking {
            peekHeader
        } else {
            openHeader
        }
    }

    /// Widest a wing's tool name and its detail may get. Both wings take the wider one's width,
    /// so a long name comes back twice: 124 and 96 made a bar across the menu bar with a long
    /// command running (user, 2026-11-12). Longer text ends in "…".
    private static let wingLabelCap: CGFloat = 96
    private static let wingDetailCap: CGFloat = 72

    /// A closed wing's Claude icons. With 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기" on,
    /// each wears its session's hat (아이콘 모자).
    private func claudeWingIcons(count: Int, spreadsLeading: Bool, glowColor: Color) -> some View {
        let agents = claudeWingAgents
        let primary = agents.first ?? (claudeActiveIsAgyOnly ? .gemini : .claude)
        return ClosedAgentIconStack(agent: primary, count: count, agents: agents,
                                    hats: claudeActiveIsAgyOnly ? [] : claudeWingHats,
                                    spreadsLeading: spreadsLeading, glowColor: glowColor)
            // A turn that only thinks writes nothing for minutes, so nothing would redraw
            // the wing when it reaches the hard hat: sleep until then, once.
            .task(id: claudeHardhatDue) {
                guard let due = claudeHardhatDue else { return }
                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                if !Task.isCancelled { hatClock &+= 1 }
            }
    }

    /// The wing's icons: the working rows below, capped at what the stack draws.
    private var claudeWorkingSorted: [(session: ClaudeSession, state: ClaudeCodeState)] {
        Array(claudeWorkingAll.prefix(ClosedAgentIconStack.maxIcons))
    }

    /// Every working row, selected first, then by turn start. Choices that are not about drawing
    /// (the model name) read this, not the capped icon list (2026-11-26 review).
    private var claudeWorkingAll: [(session: ClaudeSession, state: ClaudeCodeState)] {
        let selected = claudeCodeManager.selectedSession?.id
        return claudeCodeManager.availableSessions
            .compactMap { session in claudeCodeManager.sessionStates[session.id].map { (session: session, state: $0) } }
            .filter { $0.state.isActive }
            .sorted { a, b in
                if (a.session.id == selected) != (b.session.id == selected) { return a.session.id == selected }
                let (x, y) = (a.state.turnStartTime ?? .distantPast, b.state.turnStartTime ?? .distantPast)
                return x != y ? x < y : a.session.id < b.session.id
            }
    }

    private var claudeWingAgents: [ClosedAgentIconStack.Agent] {
        claudeWorkingSorted.map { $0.session.isAgy ? .gemini : .claude }
    }

    /// The hat of every working Claude session, in the order the wing draws its icons. The
    /// front icon is the selected session while it works (the wing names its tool first);
    /// the others keep their places by turn start, so a hat doesn't hop between icons as
    /// sessions report in.
    private var claudeWingHats: [ClaudeIconHat?] {
        guard settings.experimentalClaudeIconHats else { return [] }
        _ = hatClock
        let now = Date()
        return claudeWorkingSorted.map { $0.session.isAgy ? nil : ClaudeIconHat.wearing($0.state, now: now) }
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return claudeCodeManager.sessionStates.values
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    @ViewBuilder
    private var closedHeader: some View {
        // Claude Code active tool (from JSONL parsing) - check all sessions
        let claudeActiveTool = claudeCodeManager.state.activeTools.first
            ?? claudeCodeManager.sessionStates.values.compactMap { $0.activeTools.first }.first
            // A session that only waits on its subagents shows what one of them is running.
            ?? claudeCodeManager.sessionStates.values.compactMap { $0.subagents.compactMap(\.tool).first }.first
        // Recent completed Claude tool (within last 5 seconds).
        // Only while the session is still active — once activity ends, notchActive goes
        // false (clear background), so drawing wings here would ghost over the desktop.
        let recentClaudeTool: ClaudeToolExecution? = {
            // Back to thinking: the model line beats a finished tool's time.
            guard claudeCodeManager.hasAnySessionActivity,
                  !claudeCodeManager.state.isThinking,
                  // The selected row's tool, so only while its own agent works: an idle Claude
                  // row's last tool must not label a Gemini turn (2026-11-26).
                  AgentModelPick.selectedToolBelongs(selectedIsAgy: claudeCodeManager.selectedSession?.isAgy,
                                                     claudeWorking: workingMix.claude,
                                                     geminiWorking: workingMix.gemini),
                  let recent = claudeCodeManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        let isClaudeActive = claudeCodeManager.hasAnySessionActivity

        // Codex active tool (from JSONL parsing)
        let codexActiveTool: CodexToolExecution? = settings.showSourceCodex
            ? (codexManager.state.activeTools.first
                ?? codexManager.sessionStates.values.compactMap { $0.activeTools.first }.first)
            : nil
        // Recent completed Codex tool (within last 5 seconds) — same activity gate as above.
        let recentCodexTool: CodexToolExecution? = {
            guard settings.showSourceCodex,
                  codexManager.hasAnySessionActivity,
                  !codexManager.state.isThinking,
                  let recent = codexManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        let isCodexActive = settings.showSourceCodex && codexManager.hasAnySessionActivity
        let isClaudeQuestionWait = settings.showSourceClaudeCode && !claudeCodeManager.pendingInputRequests.isEmpty
        let isCodexQuestionWait = settings.showSourceCodex && !codexManager.pendingInputRequests.isEmpty
        let isSimultaneousClaudeCodex = (claudeHasRealActivity || isClaudeQuestionWait)
            && (codexHasRealActivity || isCodexQuestionWait)

        let hasPermissionNeeded = settings.showPermissionIndicator
            && (!claudeCodeManager.sessionsNeedingPermission.isEmpty || !codexManager.pendingInputRequests.isEmpty)
        // A system-wide keyboard block has to stay visible without opening anything.
        let isKeyboardLocked = keyboardLockManager.isLocked

        // Determine what tool to show (prefer active Codex, then active Claude, then recent)
        let currentClaudeTool: ClaudeToolExecution? = claudeActiveTool ?? recentClaudeTool
        let currentCodexTool: CodexToolExecution? = codexActiveTool ?? recentCodexTool
        let isThinking = (isClaudeActive && currentClaudeTool == nil) || (isCodexActive && currentCodexTool == nil)

        // Get current tool name (prefer Codex if active, otherwise Claude)
        let currentToolName: String? = {
            if let codexTool = currentCodexTool, isCodexActive || codexActiveTool != nil {
                return codexTool.toolName
            }
            return currentClaudeTool?.displayName
        }()
        let hasCurrentTool = currentToolName != nil

        // A lone question waiting on an answer is announced by the right wing's
        // "Answer". Its tool name on the left would say nothing new and blow the bar up:
        // "AskUserQuestion" alone claims 120pt, and since both wings must claim the same
        // width to stay centred, that is 240pt of empty black bar. The left wing shows a
        // short "Waiting" with the 날개 알약 line stopped instead.
        let isQuestionWait = isClaudeQuestionWait || isCodexQuestionWait
        // Keep Codex on the left and working Claude on the right, as when both work.
        let showsCodexQuestionOnLeft = isCodexQuestionWait && isSimultaneousClaudeCodex
        let showsClaudeQuestionOnRight = isClaudeQuestionWait && isSimultaneousClaudeCodex
        let showsQuestionOnRight = showsClaudeQuestionOnRight || (isQuestionWait && !isSimultaneousClaudeCodex)
        let showsQuestionWaitOnLeft = isQuestionWait && !isSimultaneousClaudeCodex

        // A finished turn takes both wings for a moment, but never over something that
        // waits on the user (Locked, Answer, Needs OK).
        let showsDone = doneFlash != nil && !isKeyboardLocked && !isQuestionWait && !hasPermissionNeeded

        // When fully idle (no tool/thinking), the closed notch shows nothing.
        let showLeftWing = showsDone
            || ((hasCurrentTool || isThinking) && (!isQuestionWait || isSimultaneousClaudeCodex))
            || showsCodexQuestionOnLeft
            || showsQuestionWaitOnLeft

        let measuredTextWidth: (String, CGFloat, NSFont.Weight) -> CGFloat = { text, size, weight in
            ceil((text as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight)
            ]).width)
        }
        // Durations draw in the monospaced design, which is wider than the proportional font
        // above; a wing sized to the narrower font wrapped "1.1s" as "1." over "1s".
        let measuredMonoTextWidth: (String, CGFloat) -> CGFloat = { text, size in
            ceil((text as NSString).size(withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            ]).width)
        }

        // The closed panel follows the content instead of reserving a full tool row.
        // Long commands still stop at the previous compact cap and truncate there.
        // With Claude and Codex both running, each wing takes one agent: Codex on the
        // left (the glow sweep starts blue), Claude on the right.
        let sourceLabel = showsQuestionWaitOnLeft ? "Waiting"
            : isSimultaneousClaudeCodex
            ? (currentCodexTool?.toolName ?? "Thinking")
            : (currentToolName ?? "Thinking")
        let closedLabel = closedDisplayedLabel.isEmpty ? sourceLabel : closedDisplayedLabel
        let labelCapsuleWidth = min(Self.wingLabelCap, measuredTextWidth(closedLabel, 10, .medium) + 12)
        let showsClaudeIcon = (hasCurrentTool || isThinking) && isClaudeActive && !isCodexActive
        let showsCodexIcon = (hasCurrentTool || isThinking) && isCodexActive
        // Working sessions per agent, counted like the 요약 줄's "작업 중 N"; the wing icon
        // gets one zigzag copy behind it per extra session.
        let claudeWorkingCount = claudeCodeManager.availableSessions
            .filter { claudeCodeManager.sessionStates[$0.id]?.isActive == true }.count
        let codexWorkingCount = codexManager.availableSessions
            .filter { codexManager.sessionStates[$0.id]?.isActive == true }.count
        let leftIconWidth: CGFloat = showsCodexIcon ? ClosedAgentIconStack.width(for: codexWorkingCount)
            : showsClaudeIcon ? ClosedAgentIconStack.width(for: claudeWorkingCount)
            : 8
        let leftWingWidth: CGFloat = showsDone ? 12 + 6 + measuredTextWidth("Done", 10, .medium)
            : showsCodexQuestionOnLeft ? 58
            : showsQuestionWaitOnLeft ? 12 + 6 + labelCapsuleWidth
            : (showLeftWing ? leftIconWidth + 6 + labelCapsuleWidth : 0)
        let simultaneousClaudeLabel = currentClaudeTool?.displayName ?? "Thinking"
        let showsSimultaneousClaudeWing = isSimultaneousClaudeCodex && !isClaudeQuestionWait
            && (isCodexQuestionWait || !hasPermissionNeeded) && !showsDone

        let thinkingModelName: String? = {
            if isCodexActive {
                return extractCodexModelName(codexManager.state.model)
            }
            // A working real Claude row's model; none while only Gemini works (2026-11-26).
            let model = AgentModelPick.claudeThinkingModel(
                working: claudeWorkingAll.map { (isAgy: $0.session.isAgy, model: $0.state.model) },
                selectedIsAgy: claudeCodeManager.selectedSession?.isAgy,
                selectedModel: claudeCodeManager.state.model)
            return model.flatMap(extractModelName)
        }()

        // A locked keyboard owns the right wing — while input is blocked, nothing else
        // there is worth reading.
        // "Answer" plus its dot is all the right wing carries while a question waits,
        // so it claims only that much rather than a tool row's full 120.
        let agentRightWingWidth: CGFloat = {
            if isKeyboardLocked {
                return measuredTextWidth("Locked", 10, .semibold) + 18
            }
            if showsDone { return DoneCheckmarkView.size }
            if showsSimultaneousClaudeWing {
                return min(Self.wingLabelCap, measuredTextWidth(simultaneousClaudeLabel, 10, .medium) + 12) + 6
                    + ClosedAgentIconStack.width(for: claudeWorkingCount)
            }
            if showsQuestionOnRight || hasPermissionNeeded { return 58 }
            if let codexTool = currentCodexTool, isCodexActive || codexActiveTool != nil {
                if codexTool.isRunning {
                    guard let argument = codexTool.argument else { return 8 }
                    return 12 + min(Self.wingDetailCap, measuredTextWidth(String(argument.prefix(20)), 9, .regular))
                }
                return measuredMonoTextWidth(codexTool.formattedDuration, 9)
            }
            if let claudeTool = currentClaudeTool {
                if claudeTool.isRunning {
                    guard let description = claudeTool.description else { return 8 }
                    return 12 + min(Self.wingDetailCap, measuredTextWidth(String(description.prefix(20)), 9, .regular))
                }
                return measuredMonoTextWidth(claudeTool.formattedDuration, 9)
            }
            if isThinking {
                return 12 + (thinkingModelName.map { measuredTextWidth($0, 9, .medium) } ?? 0)
            }
            return 0
        }()
        // Tethering at a saved place: with the agents quiet it takes both wings ("테더링" and
        // "집 · 12분"); while they work it shrinks to a red hotspot icon at the right edge.
        let tetherPlace = tetherMonitor.activePlaceName
        let showsTetherWings = tetherPlace != nil && !showLeftWing && agentRightWingWidth == 0
        let tetherRightLabel = tetherPlace.map { "\($0) · \(tetherMonitor.connectedLabel)" } ?? ""
        let tetherLeftWidth = 14 + 6 + measuredTextWidth(L("테더링", "Tethering"), 10, .semibold)
        let baseRightWingWidth = showsTetherWings ? measuredTextWidth(tetherRightLabel, 10, .medium) : agentRightWingWidth
        let showsTetherIcon = tetherPlace != nil && !showsTetherWings
        let tetherIconWidth: CGFloat = showsTetherIcon ? 14 + (baseRightWingWidth > 0 ? 6 : 0) : 0

        // 지금 재생 표시: with the agents quiet and no tethering it takes both wings (the artwork
        // on the left, bars on the right, as in the Dynamic Island); otherwise it shrinks to a
        // few bars at the right edge, like the tethering icon.
        let showsMediaWings = nowPlayingMonitor.isShowing && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil
        let showsMediaMini = nowPlayingMonitor.isShowing && !showsMediaWings && settings.nowPlayingMiniWhileWorking
        let mediaArtSize: CGFloat = 20
        // Local addition (ClosedMediaText): title beside the artwork, artist beside the bars.
        let mediaTitleExtra = showsMediaWings ? ClosedMediaText.leftExtra(nowPlayingMonitor.nowPlaying) : 0
        let mediaArtistExtra = showsMediaWings ? ClosedMediaText.rightExtra(nowPlayingMonitor.nowPlaying) : 0
        let mediaWingWidth: CGFloat = showsMediaWings ? MediaWaveform.Style.wing.width : 0
        let mediaMiniWidth: CGFloat = showsMediaMini
            ? MediaWaveform.Style.mini.width + (baseRightWingWidth > 0 || showsTetherIcon ? 6 : 0) : 0

        // A low priority battery rides at the outer edge of the right wing and stays there
        // whatever else the wing is showing, until it recovers or is switched off. With nothing
        // else on the wings it takes both: the device on the left, its battery on the right.
        let lowBattery = batteryManager.closedNotchLowBattery
        let showsBatteryWings = lowBattery != nil && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil && !nowPlayingMonitor.isShowing
        let batteryBadgeWidth: CGFloat = lowBattery == nil ? 0
            : ClosedLowBatteryBadge.width(showsIcon: !showsBatteryWings)
                + (baseRightWingWidth > 0 || showsTetherIcon || showsMediaMini || showsMediaWings ? 6 : 0)
        let rightWingWidth = baseRightWingWidth + mediaArtistExtra + mediaWingWidth + tetherIconWidth + mediaMiniWidth + batteryBadgeWidth

        // Both wings have to claim the same width, otherwise this centred row slides
        // sideways by half the difference and the shorter side's content ends up under
        // the physical notch. The slots include each wing's 8pt edge padding.
        let hasLeftWing = showLeftWing || showsTetherWings || showsMediaWings || showsBatteryWings
        let leftContentWidth = showsTetherWings ? tetherLeftWidth : showsMediaWings ? mediaArtSize + mediaTitleExtra
            : showsBatteryWings ? ClosedLowBatteryBadge.wingIconWidth : leftWingWidth
        let leftSlot: CGFloat = hasLeftWing ? leftContentWidth + 8 : 0
        let rightSlot: CGFloat = rightWingWidth > 0 ? rightWingWidth + 8 : 0
        let wingWidth = max(leftSlot, rightSlot)

        // If nothing to show, just return the notch width
        let hasAnyContent = hasLeftWing || rightWingWidth > 0
        // Each wing occupies exactly `wingWidth`; the physical notch stays fixed between them.
        let totalWidth = notchVM.closedNotchSize.width + wingWidth * 2

        if !hasAnyContent {
            // Empty state - just the notch, no wings
            Spacer()
                .frame(width: notchVM.closedNotchSize.width)
                // The surface can stay drawn with nothing in it (the tethering glow), so give
                // back the width the wings last claimed instead of leaving an empty wide bar.
                .onAppear {
                    notchVM.updateClosedPresentationWidth(notchVM.closedNotchSize.width)
                    // Forget the last tool name so the next entrance sizes to its own label
                    // instead of the old one, then resizing and wiping again.
                    closedLabelTransitionTask?.cancel()
                    closedLabelTransitionTask = nil
                    pendingClosedLabel = nil
                    closedDisplayedLabel = ""
                }
        } else {
            HStack(spacing: 0) {
                // Left wing
                if hasLeftWing {
                    HStack(spacing: 6) {
                        if showsMediaWings, let playing = nowPlayingMonitor.nowPlaying {
                            MediaArtwork(playing: playing, size: mediaArtSize)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                            ClosedMediaTitle(playing: playing)   // local addition
                        } else if showsBatteryWings, let lowBattery {
                            Image(systemName: lowBattery.compactSymbol)
                                .font(.system(size: 15))
                                .foregroundColor(NotchPalette.ink.opacity(0.92))
                                .frame(width: ClosedLowBatteryBadge.wingIconWidth)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if showsTetherWings {
                            Image(systemName: "personalhotspot")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 14)
                            Text(L("테더링", "Tethering"))
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        } else if showsCodexQuestionOnLeft {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 8))
                                Text("Answer")
                                    .font(.system(size: 9, weight: .medium))
                            }
                            .foregroundColor(.blue)
                        } else if showsQuestionWaitOnLeft {
                            let waitColor = isCodexQuestionWait ? codexIndicatorColor : (claudeWaitingIsAgy ? geminiGlowColor : claudeGlowColor)
                            Group {
                                if isCodexQuestionWait {
                                    Image("ChatGPTIcon")
                                        .resizable()
                                        .foregroundColor(NotchPalette.ink)
                                } else if claudeWaitingIsAgy {
                                    GeminiSparkleIcon()
                                } else {
                                    Image("ClaudeIcon")
                                        .resizable()
                                }
                            }
                            .frame(width: 12, height: 12)
                            ClosedToolTransitionLabel(
                                label: closedLabel,
                                foregroundOpacity: 0.7,
                                glowColor: waitColor,
                                isPaused: true
                            )
                        } else if showsDone, let doneFlash {
                            if doneFlash.source == .claude {
                                if let sid = doneFlash.turn?.sessionId, isAgySession(sid) {
                                    GeminiSparkleIcon()
                                        .frame(width: 12, height: 12)
                                } else {
                                    Image("ClaudeIcon")
                                        .resizable()
                                        .frame(width: 12, height: 12)
                                        .overlay {
                                            if settings.experimentalClaudeIconHats { ClaudeIconHatView(hat: .crown) }
                                        }
                                }
                            } else {
                                Image("ChatGPTIcon")
                                    .resizable()
                                    .foregroundColor(NotchPalette.ink)
                                    .frame(width: 12, height: 12)
                            }
                            Text("Done")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(doneBlue)
                                .lineLimit(1)
                                .fixedSize()
                        } else if hasCurrentTool || isThinking {
                            // Source-specific indicator color
                            let indicatorColor = isCodexActive ? codexIndicatorColor : (claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor)
                            let isActive = isCodexActive || isClaudeActive
                            if showsClaudeIcon {
                                claudeWingIcons(count: claudeWorkingCount, spreadsLeading: true, glowColor: indicatorColor)
                                    .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
                            } else if showsCodexIcon {
                                ClosedAgentIconStack(agent: .codex, count: codexWorkingCount,
                                                     spreadsLeading: true, glowColor: indicatorColor)
                                    // Codex taking the left wing from Claude pops in there.
                                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                            } else {
                                Circle()
                                    .fill(indicatorColor)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: indicatorColor.opacity(isActive ? 0.6 : 0.3), radius: isActive ? 3 : 1)
                            }

                            if hasCurrentTool || isThinking {
                                // Single Text so content changes crossfade instead of popping.
                                ClosedToolTransitionLabel(
                                    label: closedLabel,
                                    foregroundOpacity: currentToolName != nil ? 0.85 : 0.7,
                                    glowColor: indicatorColor
                                )
                            }
                        }
                    }
                    // The activity label anchors to the outer-left edge of its wing;
                    // only the right-side stats hug the physical notch.
                    .foregroundColor(showsTetherWings ? errorBrightColor : nil)
                    .frame(width: leftContentWidth, alignment: .leading)
                    .padding(.leading, 8)
                }

                // Unused width belongs between the outer-aligned content and the
                // physical notch, not before the content.
                if leftSlot < wingWidth {
                    Spacer().frame(width: wingWidth - leftSlot)
                }

                Spacer().frame(width: notchVM.closedNotchSize.width)

                if rightSlot < wingWidth {
                    Spacer().frame(width: wingWidth - rightSlot)
                }

                // Right wing - tool info or status
                if baseRightWingWidth > 0 {
                    Group {
                        if isKeyboardLocked {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Locked")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundColor(lockedTint)
                        } else if showsDone, let doneFlash {
                            DoneCheckmarkView(color: doneBlue)
                                .id(doneFlash.id)
                        } else if showsQuestionOnRight {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 8))
                                Text("Answer")
                                    .font(.system(size: 9, weight: .medium))
                            }
                            .foregroundColor(showsClaudeQuestionOnRight || !isCodexQuestionWait
                                             ? (claudeWaitingIsAgy ? geminiGlowColor : .orange) : .blue)
                        } else if showsSimultaneousClaudeWing {
                            // Mirror of the left wing: label, then the dot at the outer edge.
                            HStack(spacing: 6) {
                                ClosedToolTransitionLabel(
                                    label: simultaneousClaudeLabel,
                                    foregroundOpacity: currentClaudeTool != nil ? 0.85 : 0.7,
                                    glowColor: claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor
                                )
                                claudeWingIcons(count: claudeWorkingCount, spreadsLeading: false,
                                                glowColor: claudeActiveIsAgyOnly ? geminiGlowColor : claudeGlowColor)
                                    // Same id as the left wing's Claude icon: when Codex joins,
                                    // Claude's icon glides across the notch instead of popping.
                                    .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
                            }
                        } else if let codexTool = currentCodexTool, isCodexActive || codexActiveTool != nil {
                            // Codex tool info
                            HStack(spacing: 4) {
                                if codexTool.isRunning {
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                    if let arg = codexTool.argument {
                                        Text(arg.prefix(20))
                                            .font(.system(size: 9))
                                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                                            .lineLimit(1)
                                    }
                                } else {
                                    Text(codexTool.formattedDuration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if let claudeTool = currentClaudeTool, !hasPermissionNeeded {
                            // Claude Code tool info
                            HStack(spacing: 4) {
                                if claudeTool.isRunning {
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                    if let desc = claudeTool.description {
                                        Text(desc.prefix(20))
                                            .font(.system(size: 9))
                                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                                            .lineLimit(1)
                                    }
                                } else {
                                    Text(claudeTool.formattedDuration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if isThinking {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .scaleEffect(0.3)
                                    .frame(width: 8, height: 8)
                                if let modelName = thinkingModelName {
                                    Text(modelName)
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                                }
                            }
                        } else if hasPermissionNeeded {
                            HStack(spacing: 4) {
                                NeedsOKDot()
                                Text("Needs OK")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundColor(.orange)
                            }
                        } else if showsTetherWings {
                            Text(tetherRightLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(NotchPalette.ink.opacity(0.75))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .frame(width: baseRightWingWidth, alignment: .trailing)
                    .padding(.trailing, lowBattery == nil && !showsTetherIcon && !showsMediaMini ? 8 : 6)
                }
                if showsMediaWings, mediaArtistExtra > 0, let playing = nowPlayingMonitor.nowPlaying {
                    ClosedMediaArtist(playing: playing)   // local addition
                        .transition(.opacity)
                }
                if showsMediaWings {
                    MediaWaveform(style: .wing, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: mediaWingWidth, height: MediaWaveform.Style.wing.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, lowBattery == nil ? 8 : 6)
                        .transition(.opacity)
                }
                if showsTetherIcon {
                    Image(systemName: "personalhotspot")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(errorBrightColor)
                        .frame(width: 14)
                        .padding(.trailing, lowBattery == nil && !showsMediaMini ? 8 : 6)
                }
                if showsMediaMini {
                    MediaWaveform(style: .mini, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: MediaWaveform.Style.mini.width, height: MediaWaveform.Style.mini.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, lowBattery == nil ? 8 : 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.5, anchor: .trailing)))
                }
                if let lowBattery {
                    ClosedLowBatteryBadge(device: lowBattery, showsIcon: !showsBatteryWings)
                        .frame(width: ClosedLowBatteryBadge.width(showsIcon: !showsBatteryWings), alignment: .trailing)
                        .padding(.trailing, 8)
                }
            }
            .frame(width: totalWidth)
            // Local addition (ClosedMediaText): a thin progress line along the bottom edge.
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if showsMediaWings, let playing = nowPlayingMonitor.nowPlaying {
                    ClosedMediaProgress(playing: playing)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 1.5)
                        .transition(.opacity)
                }
            }
            .onChange(of: totalWidth, initial: true) { _, width in
                notchVM.updateClosedPresentationWidth(
                    width + cornerRadiusInsets.closed.bottom * 2
                )
            }
            .onAppear {
                if closedDisplayedLabel.isEmpty {
                    closedDisplayedLabel = sourceLabel
                } else if closedDisplayedLabel != sourceLabel {
                    scheduleClosedLabelTransition(to: sourceLabel)
                }
            }
            .onChange(of: sourceLabel) { _, label in
                scheduleClosedLabelTransition(to: label)
            }
            .opacity(closedJellyContentOpacity)
            .animation(.easeInOut(duration: 0.18), value: closedDisplayedLabel)
            // Same curve as the surface, so the content moves with the black edge.
            .animation(closedWingResizeAnimation, value: totalWidth)
            // Codex joining or leaving moves Claude between the wings; animate it even if
            // the wings keep their width.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.72),
                       value: isSimultaneousClaudeCodex)
            // The bars coming and going often leave the width as it is (the wings match the
            // wider side, the tool name while an agent works), and only a width change was
            // animated: music stopping dropped them in one frame (user, 2026-11-13).
            .animation(.easeOut(duration: 0.28), value: showsMediaMini)
            .animation(.easeOut(duration: 0.28), value: showsMediaWings)
            .animation(.easeOut(duration: 0.28), value: showsBatteryWings)
        }
    }

    /// Let each wipe finish. Events arriving during it are coalesced to the newest
    /// label so rapid tool bursts stay current without making the effect invisible.
    private func scheduleClosedLabelTransition(to label: String) {
        if closedLabelTransitionTask != nil {
            pendingClosedLabel = label
            return
        }

        guard label != closedDisplayedLabel else { return }

        closedLabelTransitionTask = Task { @MainActor in
            var nextLabel = label

            while !Task.isCancelled {
                closedDisplayedLabel = nextLabel
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }

                guard let pending = pendingClosedLabel,
                      pending != closedDisplayedLabel else {
                    pendingClosedLabel = nil
                    break
                }

                pendingClosedLabel = nil
                nextLabel = pending
            }

            closedLabelTransitionTask = nil
        }
    }

    /// Extract model name from full model ID (e.g., "opus" from "claude-opus-4-5-20251101")
    private func extractModelName(_ modelId: String) -> String? {
        let parts = modelId.lowercased().split(separator: "-")
        // Look for known model names
        if parts.contains("opus") { return "Opus" }
        if parts.contains("sonnet") { return "Sonnet" }
        if parts.contains("haiku") { return "Haiku" }
        // Fallback: return second part if available (usually the model name)
        if parts.count > 1 {
            return String(parts[1]).capitalized
        }
        return nil
    }

    /// Extract model name from Codex model ID (e.g., "Sol" from "gpt-6.1-sol")
    private func extractCodexModelName(_ modelId: String) -> String? {
        let parts = modelId.lowercased().split(separator: "-")
        // The family name is the last all-letter part; the version number is dropped.
        if let name = parts.last(where: { $0 != "gpt" && $0.allSatisfy(\.isLetter) }) {
            return name.capitalized
        }
        // Fallback: first part
        if let first = parts.first {
            return String(first).uppercased()
        }
        return nil
    }

    private var openHeader: some View {
        VStack(spacing: 0) {
            // Keep all controls below the physical camera housing. Beside it, the 노치 띠 shows
            // what plays.
            ZStack {
                Color.clear
                if settings.enableNowPlaying {
                    NotchBandNowPlaying(housingWidth: notchVM.closedNotchSize.width) { playing in
                        notchVM.close()
                        Task { @MainActor in
                            // Once the notch is back in place, so the card doesn't drop through it.
                            try? await Task.sleep(for: .seconds(notchCloseDuration))
                            AirPodsDropdown.media.showMedia(nowPlayingMonitor.nowPlaying ?? playing)
                        }
                    }
                    // A little lower than the housing's middle, nearer the header under it
                    // (user, 2026-11-12: it floated too far above the settings buttons).
                    .offset(y: 5)
                }
            }
            .frame(height: notchVM.closedNotchSize.height)
            HStack(spacing: 10) {
                agentOverview
                // Takes the width left between the 요약 줄 and the buttons, and shrinks to fit it.
                HeaderStatusChips()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                // Apple's own mute look: the bell, struck through when the sounds are off.
                NotchControlButton(systemName: settings.notchSoundsEnabled ? "bell" : "bell.slash",
                                   tint: settings.notchSoundsEnabled ? nil : NotchPalette.ink.opacity(0.45)) {
                    settings.notchSoundsEnabled.toggle()
                }
                .help(settings.notchSoundsEnabled ? L("효과음 끄기", "Mute sounds") : L("효과음 켜기", "Turn sounds on"))
                NotchControlButton(systemName: "gearshape") { openSettings() }
                    .help(L("설정", "Settings"))
                NotchControlButton(systemName: "power", tint: NotchPalette.ink.opacity(0.5)) { confirmQuit() }
                    .help(L("ClangNotch 종료", "Quit ClangNotch"))
            }
            .frame(height: openHeaderHeight)
        }
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if visibleModes.count > 1 { modeSwitcher }
            selectedModeContent
                .id(activeMode)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(modeContentTransition)
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private var selectedModeContent: some View {
        if activeMode == .clipboard, settings.enableClipboardHistory {
            ClipboardHistoryView(manager: clipboardManager)
        } else if activeMode == .volume, hasVolume {
            AudioMixerView(manager: audioMixer)
        } else if activeMode == .sidecar, hasSidecar {
            SidecarView(manager: sidecarManager)
        } else if activeMode == .keyboardLock, hasKeyboardLock {
            ScrollView(.vertical) { KeyboardLockView(manager: keyboardLockManager) }
        } else if activeMode == .battery, hasBattery {
            BatteryView(manager: batteryManager)
        } else if activeMode == .speed, hasSpeedTest {
            ScrollView(.vertical) { SpeedTestView(manager: speedTest) }
        } else if let sessionDetail {
            SessionDetailView(
                target: sessionDetail, manager: claudeCodeManager, codexManager: codexManager,
                onBack: { showSessionDetail(nil) },
                openTitle: openTitle(sessionDetail.agent == .codex ? .codex : .claude, sessionDetail.sessionId),
                onOpenTerminal: {
                    // 확인 on an SSH host's session: back to the list.
                    if acknowledgesOnly(sessionDetail.agent == .codex ? .codex : .claude, sessionDetail.sessionId) {
                        showSessionDetail(nil)
                    } else {
                        openSessionFromPanel(sessionDetail.agent == .codex ? .codex : .claude, sessionDetail.sessionId)
                    }
                }
            )
            .transition(modeContentTransition)
        } else {
            aiExpandedContent
        }
    }

    /// Centred when the chips fit; scrolls sideways only when they don't.
    private var modeSwitcher: some View {
        ViewThatFits(in: .horizontal) {
            modeChips(matchID: "selectedChip-fit")
                .frame(maxWidth: .infinity)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    modeChips(matchID: "selectedChip-scroll")
                }
                .onAppear { proxy.scrollTo(activeMode, anchor: .center) }
                .onChange(of: activeMode) { _, mode in
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(mode, anchor: .center) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @Namespace private var chipNamespace
    /// Ties the left and right wings' Claude icons together so it moves between them.
    @Namespace private var wingIconNamespace

    /// Each `ViewThatFits` branch gets its own capsule id, in case both get measured at once.
    private func modeChips(matchID: String) -> some View {
        HStack(spacing: 4) {
            ForEach(visibleModes) { mode in
                NotchNavigationButton(mode: mode, selected: activeMode == mode,
                                      needsAttention: mode == .ai && attentionCount > 0,
                                      namespace: chipNamespace, matchID: matchID) {
                    withAnimation(modeSwitchAnimation) {
                        expandedMode = mode
                    }
                }
                .id(mode)
            }
        }
    }

    private var attentionCount: Int {
        (settings.showSourceClaudeCode ? claudeCodeManager.sessionsNeedingPermission.count : 0)
            + (settings.showSourceClaudeCode ? claudeCodeManager.sessionsAwaitingInput.count : 0)
            + (settings.showSourceCodex ? codexManager.pendingInputRequests.count : 0)
    }

    /// Sessions waiting on a permission or a real question (not a next-step box).
    private var waitingSessionIDs: [String] {
        var ids: [String] = []
        if settings.showSourceClaudeCode {
            if settings.showPermissionIndicator {
                ids += claudeCodeManager.sessionsNeedingPermission.map(\.id)
            }
            ids += claudeCodeManager.availableSessions
                .filter { claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true }
                .map(\.id)
        }
        if settings.showSourceCodex {
            ids += codexManager.sessionStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted()
        }
        return ids
    }

    private var overviewHasActivity: Bool {
        (settings.showSourceClaudeCode && claudeHasRealActivity)
            || codexHasRealActivity
    }

    /// 요약 줄, at the head of the open notch so it shows on every tab.
    private var agentOverview: some View {
        HStack(spacing: 12) {
            // How many sessions are working right now.
            let working = (settings.showSourceClaudeCode
                           ? claudeCodeManager.availableSessions.filter { claudeCodeManager.sessionStates[$0.id]?.isActive == true }.count : 0)
                + (settings.showSourceCodex
                   ? codexManager.availableSessions.filter { codexManager.sessionStates[$0.id]?.isActive == true }.count : 0)
            let glow = overviewGlow
            HStack(spacing: 6) {
                StatusDot(active: overviewHasActivity, color: glow.color, secondary: glow.secondary,
                          tertiary: glow.tertiary)
                Text(!overviewHasActivity ? L("대기 중", "Quiet")
                     : working > 0 ? L("작업 중 \(working)", "Working \(working)") : L("작업 중", "Working"))
                    // Glow first: its gradient sits closest to the text and wins while working.
                    // The grey only reaches the text when idle (a style set before the glow
                    // used to dim the glow colours too).
                    .modifier(glow)
                    .foregroundStyle(NotchPalette.ink.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(NotchPalette.ink.opacity(0.08)))
            // Sessions per agent, by logo; an agent with none is left out.
            // Gemini (agy) rows sit in ClaudeCodeManager but get their own logo and count.
            let counts = AgentSessionCounts(
                claudeManagerIsAgy: settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.map(\.isAgy) : [],
                codex: settings.showSourceCodex ? codexManager.availableSessions.count : 0)
            if counts.claude > 0 {
                let count = counts.claude
                overviewAgentCount(Image("ClaudeIcon").resizable(), count)
                    .help(L("Claude 세션 \(count)", "Claude sessions: \(count)"))
            }
            if counts.gemini > 0 {
                let count = counts.gemini
                overviewAgentCount(GeminiSparkleIcon(), count)
                    .help(L("Gemini 세션 \(count)", "Gemini sessions: \(count)"))
            }
            if counts.codex > 0 {
                let count = counts.codex
                overviewAgentCount(Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink), count)
                    .help(L("Codex 세션 \(count)", "Codex sessions: \(count)"))
            }
            if attentionCount > 0 {
                Label("\(attentionCount)", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.red.opacity(0.18)))
                    .modifier(Breathing(active: true))
                    .help(L("답변·승인 대기", "Waiting for your response"))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func overviewAgentCount(_ logo: some View, _ count: Int) -> some View {
        HStack(spacing: 4) {
            logo.frame(width: 12, height: 12)
            Text("\(count)")
        }
    }

    /// "작업 중" lit in the working agents' colours like the glow: Claude orange, Gemini green,
    /// Codex blue; two working → it alternates between them (AgentMix.glowAgents).
    private var overviewGlow: GlowSweepText {
        let agents = workingMix.glowAgents
        if agents.count >= 2 {
            let (first, second) = (glowColors(agents[0]), glowColors(agents[1]))
            let third = agents.count > 2 ? glowColors(agents[2]) : nil
            return GlowSweepText(active: true, color: first.glow, bright: first.bright,
                                 secondary: second.glow, secondaryBright: second.bright,
                                 tertiary: third?.glow, tertiaryBright: third?.bright)
        }
        // One agent, or none (a row still busy without being marked working): that agent's colour,
        // else the Claude side's own (Gemini when only agy rows are active).
        let only = agents.first ?? (claudeActiveIsAgyOnly ? .gemini : .claude)
        let colors = glowColors(only)
        return GlowSweepText(active: overviewHasActivity, color: colors.glow, bright: colors.bright)
    }

    private var usageOverview: some View {
        VStack(spacing: 12) {
            // The demo's Codex-only scene has no Claude card at all.
            if settings.showSourceClaudeCode && !(DemoMode.isActive && DemoMode.scene == .codex) {
                NotchSection {
                    if settings.enableClaudeUsage {
                        ClaudeUsageNotchSection()
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("Claude 사용량", "Claude usage"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(0.55))
                            Text(L("사용량 조회가 꺼져 있습니다. 설정에서 켜면 5시간·7일 사용량을 확인할 수 있습니다.", "Usage tracking is off. Turn it on in Settings to see 5-hour and 7-day usage."))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(L("사용량 설정 열기", "Open usage settings")) { openSettings() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(chipAccent)
                        }
                    }
                }
            }
            // The demo's Claude-only scenes have no Codex card at all (it read "no usage data yet").
            if settings.showSourceCodex && settings.showCodexUsage,
               !(DemoMode.isActive && (DemoMode.scene == .claude || DemoMode.scene == .ssh)) {
                NotchSection {
                    if codexManager.rateLimits.hasData {
                        CodexUsageNotchSection(rateLimits: codexManager.rateLimits)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("Codex 사용량", "Codex usage"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(0.55))
                            Text(L("아직 사용량 데이터가 없습니다. Codex 세션에서 한도 정보가 수신되면 표시됩니다.", "No usage data yet. It appears once a Codex session reports its limits."))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !DemoMode.isActive {
                GeminiUsageCardHost()
            }
        }
    }

    @ViewBuilder
    private var aiExpandedContent: some View {
        ScrollView(.vertical) {
            VStack(spacing: 12) {
                if settings.showSourceCodex, let request = codexManager.pendingInputRequests.first {
                    let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                    NotchSection(title: "NEEDS YOU · Codex", rail: codexGlowColor, onDismiss: { codexManager.dismissInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                            onAnswer: codexQuestionAnswer(for: request), freeText: request.isAsync,
                                            sentNote: codexSentNote(for: request),
                                            sentBlocks: codexSentBlocks(for: request),
                                            openTitle: sessionId.map { openTitle(.codex, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.codex, id) {
                                                    codexManager.dismissInputRequest(id: request.id)
                                                } else {
                                                    openSessionFromPanel(.codex, id, requestId: request.id)
                                                }
                                            } })
                            // A new question in this card starts empty: no picks or typed text
                            // carry over from the one before (2026-11-17 review).
                            .id(request.id)
                    }
                }
                if settings.showSourceClaudeCode && settings.showPermissionIndicator && !claudeCodeManager.sessionsNeedingPermission.isEmpty {
                    // An agy row's request is Gemini's, in Gemini's name and colour (2026-11-26).
                    let permissionIsAgy = claudeCodeManager.sessionsNeedingPermission.first?.isAgy == true
                    NotchSection(title: permissionIsAgy ? "NEEDS YOU · Gemini" : "NEEDS YOU · Claude",
                                 rail: permissionIsAgy ? geminiGlowColor : claudeGlowColor, onDismiss: {
                        if let session = claudeCodeManager.sessionsNeedingPermission.first {
                            claudeCodeManager.dismissPermission(sessionId: session.id)
                        }
                    }) {
                        let permissionSession = claudeCodeManager.sessionsNeedingPermission.first
                        Button {
                            if let permissionSession {
                                if acknowledgesOnly(.claude, permissionSession.id) {
                                    claudeCodeManager.dismissPermission(sessionId: permissionSession.id)
                                } else {
                                    openSessionFromPanel(.claude, permissionSession.id)
                                }
                            }
                        } label: {
                            Label(permissionSession.map { openTitle(.claude, $0.id) } ?? L("에디터에서 권한 확인", "Review permission in your editor"),
                                  systemImage: permissionSession.map { acknowledgesOnly(.claude, $0.id) } == true ? "checkmark" : "arrow.up.forward.app")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(permissionIsAgy ? geminiGlowColor : .orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    }
                }
                if settings.showSourceClaudeCode, let request = claudeCodeManager.pendingInputRequests.first {
                    let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                    // A question from an agy row is Gemini's, as in the question dropdown (2026-11-26).
                    let requestIsAgy = sessionId.map(isAgySession) ?? false
                    NotchSection(title: requestIsAgy ? "NEEDS YOU · Gemini" : "NEEDS YOU · Claude",
                                 rail: requestIsAgy ? geminiGlowColor : claudeGlowColor,
                                 onDismiss: { claudeCodeManager.dismissInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: requestIsAgy ? "agy" : "Claude",
                                            accentColor: requestIsAgy ? geminiGlowColor : .orange,
                                            // A question or next-step box the notch can answer: its options are
                                            // buttons here too, as in the dropdown.
                                            onSubmit: request.isWrapUp ? nextStepSubmit(for: request, sessionId: sessionId)
                                                : agyQuestionAnswer(for: request) == nil ? claudeQuestionAnswer(for: request) : nil,
                                            onAnswer: agyQuestionAnswer(for: request),
                                            allowsOther: !request.isWrapUp,
                                            openTitle: sessionId.map { openTitle(.claude, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.claude, id) {
                                                    acknowledgeClaude(request.id, sessionId: id)
                                                } else {
                                                    openSessionFromPanel(.claude, id, requestId: request.id)
                                                }
                                            } })
                            .id(request.id)
                    }
                }


                usageOverview

                // Show todo list if enabled and has items
                if settings.showSourceClaudeCode && settings.showTodoList && !claudeCodeManager.state.todos.isEmpty {
                    NotchSection(title: claudeCodeManager.selectedSession.map { "Current Tasks · \($0.displayName)" } ?? "Current Tasks") {
                        TodoListView(todos: claudeCodeManager.state.todos, maxItems: 4)
                    }
                }

                // The outer AI scroll view owns scrolling, so the session list renders all rows.
                NotchSection(title: "Sessions") {
                    ClaudeSessionListView(
                        manager: claudeCodeManager,
                        codexManager: codexManager,
                        onSelect: { showSessionDetail($0) }
                    )
                }

            }
            .padding(.horizontal, 1)
            .padding(.top, 1)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.visible)
    }

    @ViewBuilder
    private var peekHeader: some View {
        Group {
            if showPermissionNotice || showQuestionNotice {
                Color.clear
            } else if showSpeedNotice {
                SpeedPeekHeader(manager: speedTest)
            } else if let tetherPlaceName {
                TetherPeekHeader(placeName: tetherPlaceName)
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private var peekContent: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                permissionDropdown(item)
            } else if showQuestionNotice {
                questionContent
            } else if showSpeedNotice {
                SpeedPeekContent(manager: speedTest)
            } else if let tetherPlaceName {
                TetherPeekContent(placeName: tetherPlaceName)
            } else if let doneNotice {
                doneDropdown(doneNotice)
            }
        }
    }

    /// Set while the asking Claude session's hook waits on the notch, so picking an option
    /// answers the question from here.
    private var claudeQuestionAnswer: (([String: Any]) -> Void)? {
        claudeInputRequest.flatMap(claudeQuestionAnswer(for:))
    }

    /// The same for any Claude question: the 질문 드롭다운's and the NEEDS YOU 카드's, so a
    /// question still gets its answer after the notch was opened over the dropdown (user,
    /// 2026-11-12). The hook stays held while the notch is open.
    private func claudeQuestionAnswer(for request: ClaudeInputRequest) -> (([String: Any]) -> Void)? {
        // A next-step box's buttons send a message in the app; the notch can't press them.
        guard !request.isWrapUp, let sessionId = claudeSessionId(asking: request),
              permissionCenter.answerableQuestionSessions.contains(sessionId),
              let token = permissionCenter.questionToken(sessionId: sessionId, requestId: request.id, questions: request.questions) else { return nil }
        let center = permissionCenter
        return { answers in center.answerQuestion(sessionId: sessionId, token: token, answers: answers) }
    }

    /// An agy notch question (agy_notch_mcp.py) held for this card: answered with the card's own answers, so a typed
    /// "A, B" stays text and picked options stay options (2026-11-21).
    private func agyQuestionAnswer(for request: ClaudeInputRequest) -> (([Int: AgentAnswer]) -> Void)? {
        guard !request.isWrapUp, let sessionId = claudeSessionId(asking: request),
              permissionCenter.holdsAgyQuestion(sessionId: sessionId),
              let token = permissionCenter.questionToken(sessionId: sessionId, requestId: request.id, questions: request.questions) else { return nil }
        let center = permissionCenter
        return { answers in center.answerAgyQuestion(sessionId: sessionId, token: token, answers: answers) }
    }

    /// Set when the notch can answer the Codex question itself (`canAnswerFromNotch`); the
    /// rest are answered where they were asked.
    private var codexQuestionAnswer: (([Int: AgentAnswer]) -> Void)? {
        codexInputRequest.flatMap(codexQuestionAnswer(for:))
    }

    /// Set once the pick is queued for a terminal thread: it lands when that thread's turn ends.
    private func codexSentNote(for request: CodexInputRequest) -> String? {
        switch codexManager.sentInputRequests[request.id] {
        case .delivered?: return L("보냈어요 · Codex에 답을 제출했어요", "Sent · submitted to Codex")
        case .notSubmitted?: return L("입력칸에 넣었지만 제출은 확인하지 못했어요 · 그 터미널에서 Enter를 눌러 주세요", "In the prompt, submit unconfirmed · press Enter in that terminal")
        case .unconfirmed?: return L("전송 여부를 확인하지 못했어요 · Codex에서 확인해 주세요", "Couldn't confirm it was sent · check in Codex")
        case .refused(let why)?: return L("보내지 못했어요 · \(why)", "Not sent · \(why)")
        case nil: return nil
        }
    }

    /// Whether the card's options stop being buttons: not after a refusal, so the user can pick again.
    private func codexSentBlocks(for request: CodexInputRequest) -> Bool {
        codexManager.sentInputRequests[request.id]?.blocksAnswer ?? true
    }

    private func codexQuestionAnswer(for request: CodexInputRequest) -> (([Int: AgentAnswer]) -> Void)? {
        // 실험 기능: it rides Codex's internal sockets, which an update can change.
        // The demo shows it switched on without touching the saved setting.
        guard settings.experimentalCodexAppAnswers || DemoMode.isActive,
              let sessionId = codexManager.sessionStates.first(where: {
                  $0.value.pendingInputRequest?.id == request.id
              })?.key,
              codexManager.canAnswerFromNotch(request, sessionId: sessionId) else { return nil }
        let manager = codexManager
        return { answers in manager.answerInputRequest(request, sessionId: sessionId, answers: answers) }
    }

    private var claudeQuestionIsAgy: Bool {
        guard let request = claudeInputRequest,
              let sessionId = claudeSessionId(asking: request) else { return false }
        return isAgySession(sessionId)
    }

    private var questionNoticeColor: Color {
        if codexInputRequest != nil { return codexGlowColor }
        return claudeQuestionIsAgy ? geminiGlowColor : .orange
    }

    /// Type size in the 질문 드롭다운: larger once it is enlarged, so the extra room reads.
    private var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }

    private var questionHeader: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(questionNoticeColor)
                .frame(width: 12 * questionScale, height: 12 * questionScale)
                .shadow(color: questionNoticeColor.opacity(0.6), radius: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting for Your Answer")
                    .font(.system(size: 13 * questionScale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)

                // Who asked and where from, as the 다음 단계 드롭다운 and 완료 드롭다운 say it:
                // the session's name and folder, behind the SSH mark and host for a remote one.
                HStack(spacing: 4) {
                    Text(codexInputRequest != nil
                         ? L("Codex가 질문했습니다", "Codex asked a question")
                         : (claudeQuestionIsAgy ? L("agy가 질문했습니다", "agy asked a question") : L("Claude가 질문했습니다", "Claude asked a question")))
                    if let origin = askingSessionOrigin {
                        if let host = origin.host {
                            Text("·")
                            // `SessionAppDestination.ssh`'s mark.
                            Image(systemName: "network")
                                .font(.system(size: 10 * questionScale, weight: .semibold))
                            Text(host)
                        }
                        if !origin.label.isEmpty {
                            Text("·")
                            Text(origin.label)
                                .truncationMode(.middle)
                        }
                    }
                }
                .font(.system(size: 11 * questionScale))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .lineLimit(1)
            }

            Spacer()

            // The go button sits at the bottom, as in the 완료 드롭다운 (`QuestionOptionsView`).
            DismissPill(expanded: $questionDismissOpen, scale: questionScale,
                        onCollapse: { putAwayQuestion() }, onClear: { clearQuestionNotice() })
        }
    }

    /// Where the question in the 질문 드롭다운 comes from: the asking session's name and folder,
    /// and its SSH host when it runs on one.
    private var askingSessionOrigin: (label: String, host: String?)? {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (sessionLabel(.codex, session.id), session.remoteHost)
        }
        if let request = claudeInputRequest, let sessionId = claudeSessionId(asking: request) {
            return (sessionLabel(.claude, sessionId),
                    claudeCodeManager.availableSessions.first { $0.id == sessionId }?.remoteHost)
        }
        return nil
    }

    /// The session that holds a Claude question, by its request.
    private func claudeSessionId(asking request: ClaudeInputRequest) -> String? {
        claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
    }

    /// Set while the session's next-step hook waits on the notch (설정 › 실험 기능), so a
    /// button in the 다음 단계 드롭다운 answers the box from here.
    private func nextStepAnswer(for request: ClaudeInputRequest, sessionId: String?) -> ((AgentInputOption) -> Void)? {
        guard let sessionId, permissionCenter.answerableNextStepSessions.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { option in
            center.answerNextStep(sessionId: sessionId, requestId: request.id,
                                  label: option.label, message: option.description)
        }
    }

    /// The same answer from the NEEDS YOU 카드, whose options come back as `[question: label]`.
    private func nextStepSubmit(for request: ClaudeInputRequest, sessionId: String?) -> (([String: Any]) -> Void)? {
        guard let pick = nextStepAnswer(for: request, sessionId: sessionId),
              let question = request.questions.first else { return nil }
        return { answers in
            guard let label = answers[question.question] as? String,
                  let option = question.options.first(where: { $0.label == label }) else { return }
            pick(option)
        }
    }

    private func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View {
        let sessionId = claudeSessionId(asking: request)
        return WrapUpDropdownView(
            request: request,
            projectName: sessionId.map { sessionLabel(.claude, $0) } ?? "",
            accent: agentAccent(.claude),
            openTitle: askingSessionOpenTitle,
            onOpen: { goToAskingSession() },
            dismissOpen: $questionDismissOpen,
            // Collapses only, like the 질문 드롭다운; Answer and the NEEDS YOU 카드 stay.
            onDismiss: { putAwayQuestion() },
            onClear: { clearQuestionNotice() },
            onPick: nextStepAnswer(for: request, sessionId: sessionId)
        )
    }

    private var questionContent: some View {
        Group {
            if let request = claudeInputRequest, request.isWrapUp {
                wrapUpDropdown(request)
            } else {
                plainQuestionContent
            }
        }
    }

    private var plainQuestionContent: some View {
        VStack(spacing: 8) {
            questionHeader

            if let request = codexInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                        onAnswer: codexQuestionAnswer, freeText: request.isAsync,
                                        sentNote: codexSentNote(for: request),
                                        sentBlocks: codexSentBlocks(for: request),
                                        goTitle: askingSessionOpenTitle,
                                        onGo: { goToAskingSession() }, scale: questionScale)
                        .id(request.id)
                        .background(ThinScrollers())
                }
            } else if let request = claudeInputRequest {
                let isAgy = claudeQuestionIsAgy
                ScrollView(.vertical) {
                    QuestionOptionsView(questions: request.questions,
                                        sourceName: isAgy ? "agy" : "Claude",
                                        accentColor: isAgy ? geminiGlowColor : .orange,
                                        onSubmit: claudeInputRequest.flatMap(agyQuestionAnswer(for:)) == nil ? claudeQuestionAnswer : nil,
                                        onAnswer: claudeInputRequest.flatMap(agyQuestionAnswer(for:)),
                                        allowsOther: true, goTitle: askingSessionOpenTitle,
                                        onGo: { goToAskingSession() }, scale: questionScale)
                        .id(request.id)
                        .background(ThinScrollers())
                }
            }
        }
        .padding(.top, 10)
    }

    /// The 질문 드롭다운's 크기 손잡이, for Claude and Codex questions alike. The 다음 단계
    /// 드롭다운 has none.
    private var showsQuestionResizeHandle: Bool {
        notchVM.notchState == .peeking && showQuestionNotice && !showPermissionNotice
            && (codexInputRequest != nil || claudeInputRequest.map { !$0.isWrapUp } == true)
    }

    private func toggleQuestionExpanded() {
        questionExpanded.toggle()
        if questionExpanded {
            notchVM.resizePeek(to: expandedQuestionSize())
        } else if let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if let request = codexInputRequest {
            triggerCodexInputNotice(request)
        }
    }

    struct CodexUsageNotchSection: View {
        let rateLimits: CodexRateLimits
        @ObservedObject private var codexManager = CodexManager.shared
        @AppStorage("usagePaceEnabled") private var paceEnabled = true
        @AppStorage("showCodexPlan") private var showPlan = true

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("Codex 사용량", "Codex usage"))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                    // "plus", "pro"… as Codex reports it with the limits.
                    if showPlan, let plan = CodexRateLimits.planLabel(rateLimits.planType) {
                        PlanBadge(text: plan,
                                  tint: Color(red: 0.2, green: 0.5, blue: 1.0))
                    }
                    if rateLimits.limitReached {
                        // A window can sit well under 100% while a different one
                        // is what's actually blocking, so say so outright.
                        Text(L("한도 도달", "Limit reached"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.18), in: Capsule())
                    }
                    Spacer()
                    if codexManager.isRefreshingRateLimits {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                            Text(L("갱신 중", "Refreshing"))
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    } else if let nextRefreshAt = codexManager.nextRateLimitRefreshAt {
                        // A spent weekly window pauses polling for days; "138:54:03" reads as
                        // nonsense, so use the same day/hour wording as the Claude card.
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, nextRefreshAt.timeIntervalSince(context.date))
                            HStack(spacing: 3) {
                                Image(systemName: "timer")
                                Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon"))
                            }
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                        }
                    }
                    Button(action: codexManager.refresh) {
                        // One symbol name, as in the Claude card: a swap under the repeatForever
                        // below loops its replace transition forever, even in the closed popover.
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                            .rotationEffect(.degrees(codexManager.isRefreshingRateLimits ? 360 : 0))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                            .animation(
                                codexManager.isRefreshingRateLimits
                                    ? .linear(duration: 1).repeatForever(autoreverses: false)
                                    : .default,
                                value: codexManager.isRefreshingRateLimits
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(codexManager.isRefreshingRateLimits)
                }
                if let primary = rateLimits.primary {
                    rateLimitRow(primary)
                }
                if let secondary = rateLimits.secondary {
                    rateLimitRow(secondary)
                }
            }
        }

        private func rateLimitRow(_ window: CodexRateLimitWindow) -> some View {
            Self.rateLimitRow(window, paceEnabled: paceEnabled)
        }

        /// One 5h / 7d row; the Gemini card draws the same rows (2026-11-21).
        static func rateLimitRow(_ window: CodexRateLimitWindow, paceEnabled: Bool, labelOverride: String? = nil) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: window.windowMinutes >= 1_440 ? "calendar" : "clock")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text(labelOverride ?? windowLabel(window.windowMinutes))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(Int(window.usedPercent.rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(levelColor(window.usedPercent))
                        .contentTransition(.numericText(value: window.usedPercent))
                        .animation(.smooth, value: window.usedPercent)
                    if let resetsAt = window.resetsAt {
                        Text("• \(relativeResetText(resetsAt)) · \(resetsAt, format: .dateTime.hour().minute())")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                let length = TimeInterval(window.windowMinutes * 60)
                UsageBar(percent: window.usedPercent, color: levelColor(window.usedPercent),
                         projectedFraction: paceEnabled
                            ? UsagePace.projectedFraction(percent: window.usedPercent, resetsAt: window.resetsAt, window: length) : nil)
                if paceEnabled {
                    UsagePaceLine(percent: window.usedPercent, resetsAt: window.resetsAt, window: length)
                }
            }
        }

        private static func relativeResetText(_ date: Date) -> String {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.day, .hour, .minute]
            formatter.unitsStyle = .abbreviated
            formatter.maximumUnitCount = 2
            var calendar = Calendar.current
            calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
            formatter.calendar = calendar
            return formatter.string(from: max(0, date.timeIntervalSinceNow)) ?? L("0분", "0m")
        }

        private static func windowLabel(_ minutes: Int) -> String {
            if minutes % 1_440 == 0 { return L("\(minutes / 1_440)일", "\(minutes / 1_440)d") }
            if minutes % 60 == 0 { return L("\(minutes / 60)시간", "\(minutes / 60)h") }
            return L("\(minutes)분", "\(minutes)m")
        }

        private static func levelColor(_ percentage: Double) -> Color {
            if percentage >= 80 { return .red }
            if percentage >= 50 { return .orange }
            return .green
        }
    }

    /// Reads agy's `~/.claude/session-sync/state/gemini-limits.json` (written by agy statusline.py)
    /// so the Agents tab and menu bar show Gemini 5h/7d usage alongside Claude and Codex (2026-11-21).
    @MainActor
    final class GeminiUsageStore: ObservableObject {
        static let shared = GeminiUsageStore()

        struct Snapshot: Equatable {
            let checkedAt: Date
            /// The plan gemini-limits.json names; agy reports none, so the user's own plan (`userPlan`) instead.
            let plan: String?
            let primary: CodexRateLimitWindow?
            let secondary: CodexRateLimitWindow?
            let argon: CodexRateLimitWindow?

            var hasData: Bool { primary != nil || secondary != nil || argon != nil }
            var limitReached: Bool {
                (primary?.usedPercent ?? 0) >= 100 || (secondary?.usedPercent ?? 0) >= 100 || (argon?.usedPercent ?? 0) >= 100
            }
        }

        @Published private(set) var snapshot: Snapshot?
        /// agy writes no plan anywhere (searched 2026-11-21); the user named theirs: Google AI Ultra (2026-11-27 user, previously Pro).
        static let userPlan = "Ultra"
        private var timer: Timer?
        private let fileURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/session-sync/state/gemini-limits.json")

        private init() {
            reload()
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
        }

        func reload() {
            guard let data = try? Data(contentsOf: fileURL),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let checked = obj["checked_at"] as? Double else {
                snapshot = nil
                return
            }
            let checkedAt = Date(timeIntervalSince1970: checked)
            // Hide stale readings older than 24 hours.
            guard Date().timeIntervalSince(checkedAt) <= 86_400 else {
                snapshot = nil
                return
            }
            let limits = obj["limits"] as? [String: Any]
            let primary = parseWindow(limits?["primary"] as? [String: Any])
            let secondary = parseWindow(limits?["secondary"] as? [String: Any])
            let argon = parseWindow(limits?["argon"] as? [String: Any])
            let plan = (obj["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let next = Snapshot(checkedAt: checkedAt, plan: plan?.isEmpty == false ? plan : Self.userPlan,
                                primary: primary, secondary: secondary, argon: argon)
            if next != snapshot { snapshot = next }
        }

        private func parseWindow(_ dict: [String: Any]?) -> CodexRateLimitWindow? {
            guard let dict,
                  let used = dict["used_percent"] as? Double,
                  let mins = dict["window_minutes"] as? Int else { return nil }
            let reset = (dict["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            return CodexRateLimitWindow(usedPercent: used, windowMinutes: mins, resetsAt: reset)
        }
    }

    struct GeminiUsageCardHost: View {
        @ObservedObject private var store = GeminiUsageStore.shared

        var body: some View {
            if let snap = store.snapshot, snap.hasData {
                NotchSection {
                    GeminiUsageNotchSection(snapshot: snap, onRefresh: store.reload)
                }
                .onAppear { store.reload() }
            }
        }
    }

    struct GeminiUsageNotchSection: View {
        let snapshot: GeminiUsageStore.Snapshot
        let onRefresh: () -> Void
        @AppStorage("usagePaceEnabled") private var paceEnabled = true

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text(L("agy 사용량", "agy usage"))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                    if let plan = snapshot.plan {
                        PlanBadge(text: plan, tint: Color(red: 0.06, green: 0.84, blue: 0.63))
                    }
                    if snapshot.limitReached {
                        Text(L("한도 도달", "Limit reached"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.18), in: Capsule())
                    }
                    Spacer()
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let primary = snapshot.primary {
                    CodexUsageNotchSection.rateLimitRow(primary, paceEnabled: paceEnabled)
                }
                if let secondary = snapshot.secondary {
                    CodexUsageNotchSection.rateLimitRow(secondary, paceEnabled: paceEnabled)
                }
                if let argon = snapshot.argon {
                    CodexUsageNotchSection.rateLimitRow(argon, paceEnabled: paceEnabled, labelOverride: L("Argon 7일", "Argon 7d"))
                }
            }
        }
    }

    private struct QuestionOptionsView: View {
        let questions: [AgentInputQuestion]
        let sourceName: String
        let accentColor: Color
        /// Set while the agent's hook waits on the notch: options become buttons and the
        /// picks go back as `[question: label]` (a label list for multi-select).
        var onSubmit: (([String: Any]) -> Void)? = nil
        /// Codex's answers instead: each question's answer by its index, so questions worded alike
        /// keep their own, and typed text for a question without options.
        var onAnswer: (([Int: AgentAnswer]) -> Void)? = nil
        /// A question without options gets a text field (Codex's async questions may ask for text).
        var freeText = false
        /// Claude questions offer an explicit Other mode and always wait for Send.
        var allowsOther = false
        /// Set once the answer went out but hasn't reached the session yet: the options stop being
        /// buttons and the footer says where the answer is.
        var sentNote: String? = nil
        /// False after a refusal: the note says why and the options stay buttons.
        var sentBlocks: Bool = true
        /// NEEDS YOU 카드: the footer becomes a button that goes to the session's GUI or
        /// terminal (it looked like one before and did nothing). `openTitle` names where.
        var openTitle: String? = nil
        var onOpen: (() -> Void)? = nil
        /// 질문 드롭다운: the 완료 드롭다운's go button (터미널 열기 / GUI 열기) at the bottom right.
        var goTitle: String? = nil
        var onGo: (() -> Void)? = nil
        /// The enlarged 질문 드롭다운 draws everything this much bigger.
        var scale: CGFloat = 1
        @State private var picks: [Int: Set<Int>] = [:]
        @State private var texts: [Int: String] = [:]
        @State private var other: Set<Int> = []
        @State private var submitted = false

        private var submits: Bool { onSubmit != nil || onAnswer != nil }

        /// Options are buttons only while the answer can still be sent from here.
        private var interactive: Bool { submits && !submitted && !(sentNote != nil && sentBlocks) }

        /// One single-choice question needs no Send: the tap is the answer. Typed text always waits for 보내기.
        private var answersOnTap: Bool {
            !allowsOther && questions.count == 1 && questions.first?.multiSelect == false && questions.first?.options.isEmpty == false
        }

        private func answer(at index: Int) -> AgentAnswer {
            AgentAnswer(options: (picks[index] ?? []).sorted(), text: allowsOther ? (other.contains(index) || questions[index].options.isEmpty ? texts[index] ?? "" : nil) : (freeText ? texts[index] : nil))
        }

        private var canSend: Bool {
            !submitted && !questions.isEmpty && (!allowsOther || ClaudeQuestionAnswers.supports(questions)) &&
            questions.indices.allSatisfy { index in
                allowsOther ? ClaudeQuestionAnswers.value(answer(at: index), for: questions[index]) != nil
                    : answer(at: index).value(for: questions[index]) != nil
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10 * scale) {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    VStack(alignment: .leading, spacing: 5 * scale) {
                        Text(question.multiSelect ? L("\(question.header) · 복수 선택", "\(question.header) · multiple choice") : question.header)
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .foregroundColor(accentColor)
                        Text(question.question)
                            .font(.system(size: 11 * scale, weight: .medium))
                            .foregroundColor(NotchPalette.ink)
                        ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                            if interactive {
                                optionButton(option, picked: picks[index]?.contains(optionIndex) == true,
                                             multiSelect: question.multiSelect) {
                                    pick(optionIndex, in: index, multiSelect: question.multiSelect)
                                }
                                .popIn(.rise, delay: Double(min(optionIndex, 6)) * 0.035)
                            } else {
                                HStack(alignment: .top, spacing: 5) {
                                    Circle()
                                        .fill(NotchPalette.ink.opacity(0.5))
                                        .frame(width: 4, height: 4)
                                        .padding(.top, 5)
                                    optionText(option)
                                }
                            }
                        }
                        if allowsOther && interactive && !question.options.isEmpty {
                            optionButton(AgentInputOption(label: L("기타 직접 입력", "Other"), description: ""),
                                         picked: other.contains(index), multiSelect: false) {
                                chooseOther(index)
                            }
                        }
                        if interactive && ((question.options.isEmpty && (freeText || allowsOther)) || (allowsOther && other.contains(index))) {
                            NotchTextField(text: Binding(get: { texts[index] ?? "" }, set: { texts[index] = $0 }),
                                           placeholder: L("답을 입력해 주세요", "Type your answer"),
                                           fontSize: 11 * scale)
                                .frame(height: 18 * scale)
                                .padding(.horizontal, 8 * scale)
                                .padding(.vertical, 5 * scale)
                                .background(RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                                    .fill(NotchPalette.ink.opacity(0.07)))
                        }
                    }
                }

                if allowsOther && !ClaudeQuestionAnswers.supports(questions) {
                    Text(L("질문이나 선택지 이름이 겹쳐요. \(sourceName)에서 답해 주세요.", "Repeated question or option labels. Answer in \(sourceName)."))
                        .font(.system(size: 10 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                }
                if questions.isEmpty {
                    Text(L("질문 내용은 \(sourceName)에서 확인해 주세요.", "See \(sourceName) for the question."))
                        .font(.system(size: 11 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                }
                let footer = CodexQuestionRoute.footer(hasSubmit: submits, hasSentNote: sentNote != nil,
                                                       hasOpen: onOpen != nil, hasGo: onGo != nil, answersOnTap: answersOnTap,
                                                       sentBlocks: sentBlocks)
                if footer.sentNote, let sentNote {
                    Label(sentNote, systemImage: "paperplane.fill")
                        .font(.system(size: 10 * scale, weight: .medium))
                        .foregroundColor(accentColor.opacity(0.9))
                }
                HStack {
                    if let onOpen {
                        Button(action: onOpen) {
                            Label(openTitle ?? L("\(sourceName)에서 응답", "Answer in \(sourceName)"),
                                  systemImage: "arrow.up.right.square")
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundColor(accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(NotchPalette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if !footer.hint {
                        EmptyView()
                    } else if onGo != nil {
                        // The go button beside it does the going; this only says where to answer.
                        Text(!submits ? L("\(sourceName)에서 응답", "Answer in \(sourceName)")
                                             : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"))
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                    } else {
                        Label(!submits ? L("\(sourceName)에서 응답", "Answer in \(sourceName)")
                                              : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"),
                              systemImage: "arrow.up.right.square")
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundColor(accentColor.opacity(0.8))
                    }
                    Spacer(minLength: 0)
                    if footer.sendButton {
                        Button(action: submit) {
                            Text(L("보내기", "Send"))
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundColor(canSend ? .black : NotchPalette.ink.opacity(0.4))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(canSend ? accentColor : NotchPalette.ink.opacity(0.08)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                    }
                    if let onGo, let goTitle {
                        // Filled as in the 완료 드롭다운, unless 보내기 is the button to press.
                        DropdownButton(title: goTitle, tint: accentColor, filled: !interactive || answersOnTap,
                                       scale: scale, action: onGo)
                            .newHighlight(cornerRadius: 12 * scale, delay: 0.25)
                            .help(L("질문한 에이전트가 실행 중인 터미널이나 앱으로 이동", "Go to the terminal or app running the agent that asked"))
                            // Clear of the 크기 손잡이 in the corner.
                            .padding(.trailing, submits ? 18 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func optionText(_ option: AgentInputOption) -> some View {
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(option.label)
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                if !option.description.isEmpty {
                    Text(option.description)
                        .font(.system(size: 10 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                }
            }
        }

        private func optionButton(_ option: AgentInputOption, picked: Bool, multiSelect: Bool,
                                  action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(alignment: .top, spacing: 7 * scale) {
                    Image(systemName: multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                                  : (picked ? "largecircle.fill.circle" : "circle"))
                        .font(.system(size: 11 * scale))
                        .foregroundColor(picked ? accentColor : NotchPalette.ink.opacity(0.45))
                        .padding(.top, 1)
                    optionText(option)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8 * scale)
                .padding(.vertical, 6 * scale)
                .background(RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                    .fill(picked ? accentColor.opacity(0.16) : NotchPalette.ink.opacity(0.05)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        private func chooseOther(_ index: Int) {
            guard interactive else { return }
            picks[index] = []
            other.insert(index)
        }

        private func pick(_ option: Int, in question: Int, multiSelect: Bool) {
            if allowsOther { other.remove(question) }
            if multiSelect {
                picks[question, default: []].formSymmetricDifference([option])
            } else {
                picks[question] = [option]
            }
            if answersOnTap { submit() }
        }

        private func submit() {
            guard interactive && canSend else { return }
            NotchTextField.endTyping()
            if let onAnswer {
                onAnswer(Dictionary(uniqueKeysWithValues: questions.indices.map { ($0, answer(at: $0)) }))
                return
            }
            guard let onSubmit else { return }
            var answers: [String: Any] = [:]
            for (index, question) in questions.enumerated() {
                if allowsOther {
                    guard let value = ClaudeQuestionAnswers.value(answer(at: index), for: question) else { return }
                    answers[question.question] = value
                } else {
                    let labels = (picks[index] ?? []).sorted().map { question.options[$0].label }
                    answers[question.question] = question.multiSelect ? labels : labels.first
                }
            }
            if allowsOther { submitted = true }
            onSubmit(answers)
        }
    }


    private struct NotchSection<Content: View>: View {
        let title: String?
        var rail: Color? = nil
        var onDismiss: (() -> Void)? = nil
        let content: Content

        init(title: String? = nil, rail: Color? = nil,
             onDismiss: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
            self.title = title
            self.rail = rail
            self.onDismiss = onDismiss
            self.content = content()
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                if let title {
                    HStack(spacing: 0) {
                        // Small tracked label, the way cyclop/Sapphire head their cards.
                        Text(title)
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(NotchPalette.ink.opacity(0.4))
                            .lineLimit(1)
                        if let onDismiss {
                            Spacer(minLength: 0)
                            Button(action: onDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("닫기", "Dismiss"))
                            .padding(.vertical, -5)
                        }
                    }
                }

                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .notchCard(rail: rail)
        }
    }

    private struct NotchControlButton: View {
        let systemName: String
        var tint: Color? = nil
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            // Padding and circle live inside the label so the whole circle is clickable.
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tint ?? NotchPalette.ink.opacity(0.75))
                    .padding(6)
                    .background(Circle().fill(NotchPalette.ink.opacity(hovering ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(NotchPressButtonStyle())
            .onHover { hovering = $0 }
        }
    }

    private func handleHover(_ hovering: Bool) {
        hoverTask?.cancel()

        if hovering {
            if notchVM.notchState == .peeking && (showQuestionNotice || showPermissionNotice) {
                return
            }
            // Reading the 완료 드롭다운 holds it; it doesn't turn into the full panel.
            if notchVM.notchState == .peeking && doneNotice != nil {
                doneNoticeTask?.cancel()
                return
            }
            guard notchVM.notchState != .open else { return }

            hoverTask = Task {
                try? await Task.sleep(for: .seconds(settings.notchOpenDelay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard notchVM.notchState != .open,
                          !(notchVM.notchState == .peeking && (showQuestionNotice || showPermissionNotice || doneNotice != nil)) else { return }
                    if settings.notchHapticsEnabled {
                        TrackpadHaptics.tap(strength: settings.notchHapticStrength)
                    }
                    openSelectedMode()
                }
            }
        } else {
            // Question and permission reading stays compact until answered or explicitly dismissed.
            if notchVM.notchState == .peeking && (showQuestionNotice || showPermissionNotice) {
                return
            }
            if notchVM.notchState == .peeking && doneNotice != nil {
                scheduleDoneNoticeDismiss(after: 1.5)
                return
            }
            guard !isMenuTracking else { return }
            let delay = max(0.15, hoverExitNotBefore.timeIntervalSinceNow)
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    // .peeking too, not just .open: a peek whose own timer was cancelled
                    // (by an open() that has since gone away) has nothing else left to close
                    // it, and it would sit there as an expanded rectangle indefinitely.
                    // A question, permission request or 완료 드롭다운 that dropped in during the wait keeps the
                    // notch (2026-11-27 review); those fold on their own terms.
                    guard !(notchVM.notchState == .peeking
                            && (showQuestionNotice || showPermissionNotice || doneNotice != nil)) else { return }
                    if notchVM.notchState == .open || notchVM.notchState == .peeking {
                        dismissQuestionNotice()
                        notchVM.close()
                        updateInteractiveRegion()
                    }
                }
            }
        }
    }

    private func triggerClosedJellyReveal() {
        guard notchVM.notchState == .closed else { return }

        closedJellyTask?.cancel()
        showClosedJellyRipple = false

        if reduceMotion {
            closedJellyContentOpacity = 0
            withAnimation(.easeOut(duration: 0.2)) {
                closedJellyContentOpacity = 1
            }
            return
        }

        snapClosedJellyScale(x: 0.55, y: 0.78)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            closedJellyContentOpacity = 0
        }

        closedJellyTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }

            withAnimation(.spring(response: 0.62, dampingFraction: 0.58, blendDuration: 0)) {
                closedJellyScaleX = 1
                closedJellyScaleY = 1
            }

            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                closedJellyContentOpacity = 1
            }

            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = true

            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = false
        }
    }

    /// Puts the jelly scale somewhere at once. A write without an animation leaves the rest of a
    /// running one on top of the new value: the dismiss's 1 → 0.04, cut short by a Done, drew the
    /// closed notch at 1.93× and eased it down over the dismiss's remaining third of a second
    /// (seen in a screen recording, 2026-11-14). A zero-length animation replaces the running one.
    private func snapClosedJellyScale(x: CGFloat, y: CGFloat) {
        withAnimation(.linear(duration: 0)) {
            closedJellyScaleX = x
            closedJellyScaleY = y
        }
    }

    private func resetClosedJellyReveal() {
        closedJellyTask?.cancel()
        snapClosedJellyScale(x: 1, y: 1)
        closedJellyContentOpacity = 1
        showClosedJellyRipple = false
    }

    private func triggerClosedJellyDismiss() {
        guard notchVM.notchState == .closed else { return }

        closedJellyTask?.cancel()
        closedJellyDismissTask?.cancel()
        showClosedJellyRipple = false
        showClosedJellyDismiss = true

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.12)) {
                closedJellyContentOpacity = 0
            }
        } else {
            withAnimation(.timingCurve(0.42, 0, 1, 1, duration: 0.38)) {
                closedJellyScaleX = 0.04
                closedJellyScaleY = 0.04
            }
        }

        closedJellyDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 380))
            guard !Task.isCancelled else { return }

            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                showClosedJellyDismiss = false
                closedJellyScaleX = 1
                closedJellyScaleY = 1
                closedJellyContentOpacity = 1
                notchVM.resetClosedPresentationAfterDismiss()
            }
            closedJellyDismissTask = nil
        }
    }

    private func cancelClosedJellyDismiss() {
        guard showClosedJellyDismiss || closedJellyDismissTask != nil else { return }

        closedJellyDismissTask?.cancel()
        closedJellyDismissTask = nil
        snapClosedJellyScale(x: 1, y: 1)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showClosedJellyDismiss = false
            closedJellyContentOpacity = 1
        }
    }

    /// Only a closed notch shows it: the open panel already lists the session, and a
    /// dropdown covers the wings. A second finish within 3s replays it and restarts the clock.
    private func showDoneFlash(_ source: DoneFlash.Source, turn: CompletedTurn? = nil) {
        guard notchVM.notchState == .closed else { return }
        doneFlash = DoneFlash(source: source, turn: turn)
        // The turn's end can drop the surface a pass before doneFlash holds it up.
        cancelClosedJellyDismiss()
        doneFlashTask?.cancel()
        doneFlashTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { doneFlash = nil }
            }
        }
    }

    private func triggerCodexInputNotice(_ request: CodexInputRequest) {
        // A new question starts at the usual size.
        if request.id != codexInputRequest?.id { questionExpanded = false }
        // A dropdown that comes in, new or shown again, starts with the 닫기 알약 as a plain X.
        if request.id != codexInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        codexInputRequest = request
        claudeInputRequest = nil

        showInputNotice(questions: request.questions, sourceName: "Codex", accentColor: .blue)
    }

    private func triggerClaudeInputNotice(_ request: ClaudeInputRequest) {
        // A new question starts at the usual size.
        if request.id != claudeInputRequest?.id { questionExpanded = false }
        // ...and with the 닫기 알약 as a plain X, also when the same question is shown again.
        if request.id != claudeInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        claudeInputRequest = request
        codexInputRequest = nil

        if request.isWrapUp {
            showQuestionNotice = true
            guard !showPermissionNotice, permissionCenter.queue.isEmpty else { return }
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: wrapUpDropdown(request), width: permissionNotchWidth),
                         width: permissionNotchWidth)
            return
        }
        let isAgy = claudeQuestionIsAgy
        showInputNotice(questions: request.questions,
                        sourceName: isAgy ? "agy" : "Claude",
                        accentColor: isAgy ? geminiGlowColor : .orange)
    }

    private func showInputNotice(questions: [AgentInputQuestion], sourceName: String, accentColor: Color) {
        let isCodex = sourceName == "Codex"
        let agyAnswer = isCodex ? nil : claudeInputRequest.flatMap(agyQuestionAnswer(for:))
        let content = VStack(spacing: 8) {
            questionHeader
            QuestionOptionsView(questions: questions, sourceName: sourceName, accentColor: accentColor,
                                onSubmit: !isCodex && agyAnswer == nil ? claudeQuestionAnswer : nil,
                                onAnswer: isCodex ? codexQuestionAnswer : agyAnswer,
                                freeText: isCodex && codexInputRequest?.isAsync == true,
                                allowsOther: !isCodex && claudeInputRequest?.isWrapUp != true,
                                goTitle: askingSessionOpenTitle, onGo: {})
        }
        .padding(.top, 10)
        .frame(width: openNotchSize.width - expandedNotchInset * 2)
        .fixedSize(horizontal: false, vertical: true)
        let additionalHeight = ceil(NSHostingView(rootView: content).fittingSize.height) + 12
        showQuestionNotice = true
        // The 권한 드롭다운 has a deadline; the question shows once it's gone. A request waiting in the queue (it came
        // while the panel was open) counts too (2026-11-27 second review).
        guard !showPermissionNotice, permissionCenter.queue.isEmpty else { return }
        resetClosedJellyReveal()
        // A re-fit (answer buttons arriving) keeps a dropdown the user made bigger.
        if questionExpanded, notchVM.notchState == .peeking {
            notchVM.resizePeek(to: expandedQuestionSize())
            return
        }
        notchVM.peek(duration: nil, additionalHeight: additionalHeight, width: openNotchSize.width)
    }

    /// The 질문 드롭다운's go button reads like the session's: 터미널 열기 or GUI 열기.
    private var askingSessionOpenTitle: String {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return openTitle(.codex, session.id)
        }
        if let request = claudeInputRequest,
           let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
               claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
           }) {
            return openTitle(.claude, session.id)
        }
        return L("이동", "Go")
    }

    /// Brings the asking session's own app or terminal forward — the same destination as
    /// 터미널 열기 / GUI 열기 on its 세션 화면 — since the answer has to be typed there. Falls
    /// back to expanding the AI tab only when the asking session can't be identified.
    private func goToAskingSession() {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            if acknowledgesOnly(.codex, session.id) {
                codexManager.dismissInputRequest(id: request.id)
            } else {
                codexManager.focusApp(for: session)
            }
            putAwayQuestion()
        } else if let request = claudeInputRequest,
                  let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
                      claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
                  }) {
            if acknowledgesOnly(.claude, session.id) {
                acknowledgeClaude(request.id, sessionId: session.id)
            } else {
                claudeCodeManager.focusIDE(for: session)
            }
            putAwayQuestion()
        } else {
            expandedMode = .ai
            resetClosedJellyReveal()
            notchVM.open(size: NotchMode.ai.expandedSize)
        }
    }

    /// Mirrors `dismissSpeedNotice()`: dropping the notice also has to collapse the peek it
    /// opened, otherwise the notch is left expanded with nothing in it.
    private func dismissQuestionNotice() {
        showQuestionNotice = false
        questionExpanded = false
        if notchVM.notchState == .peeking {
            restorePeek()
        } else if notchVM.notchState == .closed {
            // Closed (it waited behind a queued permission request, or the notch closed under it): whatever waited
            // behind it shows now (fifth review).
            resumeClosedNotch()
        }
    }

    /// The 닫기 알약's 알림도 지우기: what the NEEDS YOU 카드's X does, then the dropdown folds.
    private func clearQuestionNotice() {
        if let request = codexInputRequest {
            codexManager.dismissInputRequest(id: request.id)
        } else if let request = claudeInputRequest {
            claudeCodeManager.dismissInputRequest(id: request.id)
        }
        dismissQuestionNotice()
    }

    // MARK: - 질문 드롭다운 부활 (2026-11-27)

    private func recordDecision(_ event: NotchDecisionLog.Event, _ decision: NotchDecisionLog.Decision,
                                source: NotchDecisionLog.Source? = nil, id: String? = nil,
                                reason: NotchDecisionLog.Reason? = nil) {
        let state: NotchDecisionLog.State
        switch notchVM.notchState {
        case .closed: state = .closed
        case .peeking: state = .peeking
        case .open: state = .open
        }
        var fields = [("state", state.rawValue), ("decision", decision.rawValue)]
        if let source { fields.append(("source", source.rawValue)) }
        if let id { fields.append(("id", id)) }
        if let reason { fields.append(("reason", reason.rawValue)) }
        NotchDecisionLog.shared.record(event.rawValue, fields: fields)
    }

    private func decisionSource(_ source: DoneFlash.Source, sessionId: String?) -> NotchDecisionLog.Source {
        if source == .codex { return .codex }
        return sessionId.map(ClaudeSession.isAgyId) == true ? .agy : .claude
    }

    private var questionDecisionSource: NotchDecisionLog.Source? {
        if codexInputRequest != nil { return .codex }
        if let request = claudeInputRequest {
            return decisionSource(.claude, sessionId: claudeSessionId(asking: request))
        }
        return nil
    }

    private func permissionDecisionSource(_ item: PermissionRequestItem) -> NotchDecisionLog.Source {
        switch item.agent {
        case .claude: return .claude
        case .codex: return .codex
        case .gemini: return .agy
        }
    }

    private var completionWaitReason: NotchDecisionLog.Reason? {
        if showPermissionNotice || !permissionCenter.queue.isEmpty { return .permission }
        if showQuestionNotice { return .question }
        if showSpeedNotice { return .speed }
        if tetherPlaceName != nil { return .tether }
        return nil
    }

    private func recordQuestionSelection(_ event: NotchDecisionLog.Event, source: NotchDecisionLog.Source,
                                         id: String, reason: NotchDecisionLog.Reason) {
        if showPermissionNotice || !permissionCenter.queue.isEmpty {
            recordDecision(event, .deferDisplay, source: source, id: id, reason: .permission)
        } else if notchVM.notchState == .open {
            recordDecision(event, .deferDisplay, source: source, id: id, reason: .panelOpen)
        } else {
            recordDecision(event, .show, source: source, id: id, reason: reason)
        }
    }

    /// 전체 패널 (NEEDS YOU 카드, 세션 화면) → the asking session: the answer happens there, so that session's
    /// waiting questions don't drop back into the notch once it closes; other sessions' still do (2026-11-27 fourth
    /// review).
    private func openSessionFromPanel(_ source: DoneFlash.Source, _ sessionId: String, requestId: String? = nil) {
        recordDecision(.openSessionFromPanel, .putAway, source: decisionSource(source, sessionId: sessionId),
                       id: requestId, reason: .panelNavigation)
        if let requestId { putAwayQuestionIDs.insert(requestId) }
        putAwayQuestions(for: source, sessionId: sessionId)
        // The flag must not outlive the question it pointed at (fifth review): a later finish would wait for nothing.
        clearStaleCoveredQuestion()
        focusSession(source, sessionId)
        notchVM.close()
    }

    private func putAwayQuestions(for source: DoneFlash.Source, sessionId: String) {
        switch source {
        case .claude:
            for request in claudeCodeManager.sessionStates[sessionId]?.pendingInputRequests ?? [] {
                putAwayQuestionIDs.insert(request.id)
            }
        case .codex:
            if let request = codexManager.sessionStates[sessionId]?.pendingInputRequest {
                putAwayQuestionIDs.insert(request.id)
            }
        }
    }

    /// 닫기 (collapse) and 이동: the user put the question away, so it doesn't drop back in by itself.
    private func putAwayQuestion() {
        if let id = codexInputRequest?.id ?? claudeInputRequest?.id {
            recordDecision(.putAwayQuestion, .putAway, source: questionDecisionSource, id: id, reason: .userClose)
            putAwayQuestionIDs.insert(id)
        }
        dismissQuestionNotice()
    }

    private var claudeQuestionItems: [QuestionRevival.Item] {
        claudeCodeManager.pendingInputRequests.map { QuestionRevival.Item(id: $0.id, isWrapUp: $0.isWrapUp) }
    }

    private var codexQuestionItems: [QuestionRevival.Item] {
        codexManager.pendingInputRequests.map { QuestionRevival.Item(id: $0.id) }
    }

    /// Codex requests that may drop in by themselves: not one whose answer the notch already delivered (it stays
    /// pending until the transcript shows the answer; 2026-11-27 second review). Refused, not submitted or
    /// unconfirmed sends still count.
    private func codexCandidates(_ items: [QuestionRevival.Item]) -> [QuestionRevival.Item] {
        items.filter { codexManager.sentInputRequests[$0.id] != .delivered }
    }

    /// The question flag points at one worth bringing back after a dropdown covered it: not put away, and for Codex
    /// not already delivered (2026-11-27 third review). A card the user is looking at is never judged by this.
    private var hasRestorableQuestionNotice: Bool {
        guard showQuestionNotice else { return false }
        if let request = codexInputRequest {
            return !putAwayQuestionIDs.contains(request.id) && codexManager.sentInputRequests[request.id] != .delivered
        }
        if let request = claudeInputRequest { return !putAwayQuestionIDs.contains(request.id) }
        return false
    }

    /// Only a 권한 드롭다운 covers the 질문 드롭다운 (`peekContent`). Once it is gone, a covered card that isn't worth
    /// bringing back (a delivered Codex answer, a put-away question) is cleared instead of opened again.
    private func clearStaleCoveredQuestion() {
        guard showQuestionNotice, !hasRestorableQuestionNotice else { return }
        if let request = codexInputRequest, codexManager.sentInputRequests[request.id] == .delivered {
            recordDecision(.codexRequests, .exclude, source: .codex, id: request.id, reason: .delivered)
        }
        showQuestionNotice = false
        questionExpanded = false
    }

    /// The unanswered question that should be on the dropdown but isn't, if any.
    private var revivableQuestion: QuestionRevival.Pick? {
        let last: QuestionRevival.Pick? = codexInputRequest.map { QuestionRevival.Pick(source: .codex, id: $0.id) }
            ?? claudeInputRequest.map { QuestionRevival.Pick(source: .claude, id: $0.id) }
        guard let pick = QuestionRevival.revival(claude: claudeQuestionItems, codex: codexCandidates(codexQuestionItems),
                                                 putAway: putAwayQuestionIDs, last: last) else { return nil }
        // Already on screen: nothing to bring back.
        if showQuestionNotice, notchVM.notchState == .peeking, pick == last { return nil }
        return pick
    }

    /// Shows the question again with its own request, so its answer buttons and typed text work as before.
    @discardableResult
    private func reviveQuestion() -> Bool {
        guard notchVM.notchState != .open, let pick = revivableQuestion else { return false }
        switch pick.source {
        case .claude:
            guard let request = claudeCodeManager.pendingInputRequests.first(where: { $0.id == pick.id }) else { return false }
            recordDecision(.reviveQuestion, .revive, source: decisionSource(.claude, sessionId: claudeSessionId(asking: request)),
                           id: request.id)
            triggerClaudeInputNotice(request)
        case .codex:
            guard let request = codexManager.pendingInputRequests.first(where: { $0.id == pick.id }) else { return false }
            recordDecision(.reviveQuestion, .revive, source: .codex, id: request.id)
            triggerCodexInputNotice(request)
        }
        return true
    }

    /// The notch has settled closed with nothing else on it: bring back a question still waiting.
    private func reviveAfterClose() {
        guard notchVM.notchState == .closed, !showPermissionNotice, permissionCenter.queue.isEmpty,
              !showSpeedNotice, tetherPlaceName == nil, doneNotice == nil else {
            if showQuestionNotice || pendingDoneNotice != nil || revivableQuestion != nil {
                let reason: NotchDecisionLog.Reason
                if notchVM.notchState != .closed { reason = .notClosed }
                else if showPermissionNotice || !permissionCenter.queue.isEmpty { reason = .permission }
                else if showSpeedNotice { reason = .speed }
                else if tetherPlaceName != nil { reason = .tether }
                else { reason = .done }
                recordDecision(.reviveAfterClose, .deferDisplay, reason: reason)
            }
            return
        }
        if reviveQuestion() {
            recordDecision(.reviveAfterClose, .revive, source: questionDecisionSource,
                           id: codexInputRequest?.id ?? claudeInputRequest?.id)
            return
        }
        // Nothing to bring back (answered, put away, delivered, a next-step box): no question flag may stay up on a
        // closed notch, or every later finish would wait behind it; a finish that did wait shows now (fifth review).
        if showQuestionNotice || questionExpanded {
            recordDecision(.reviveAfterClose, .clear, source: questionDecisionSource,
                           id: codexInputRequest?.id ?? claudeInputRequest?.id, reason: .noCandidate)
        }
        showQuestionNotice = false
        questionExpanded = false
        if let pending = pendingDoneNotice {
            pendingDoneNotice = nil
            let source = decisionSource(pending.source, sessionId: pending.turn.sessionId)
            if Date().timeIntervalSince(pending.at) < 60 {
                recordDecision(.pendingDone, .show, source: source, id: pending.turn.id.uuidString, reason: .fresh)
                showDoneNotice(pending)
            } else {
                recordDecision(.pendingDone, .discard, source: source, id: pending.turn.id.uuidString, reason: .expired)
            }
        }
    }

    /// A folded dropdown's content has just been cleared: a question that came meanwhile drops in (closed), or the
    /// dropdown that took over is re-fitted (peeking).
    private func reviveAfterFold() {
        if notchVM.notchState == .closed {
            resumeClosedNotch()
        } else if notchVM.notchState == .peeking {
            restorePeek()
        }
    }

    /// A closed notch with something still waiting: a permission request first (it has a deadline), else a question.
    private func resumeClosedNotch() {
        guard notchVM.notchState == .closed else { return }
        if !permissionCenter.queue.isEmpty {
            handlePermissionQueue(permissionCenter.queue)
        } else {
            reviveAfterClose()
        }
    }

    /// Claude's (and agy's) waiting requests changed. A real question outranks next-step boxes and stays on the
    /// dropdown when another session's finish adds one; the one on screen going away hands over to the next.
    private func handleClaudeRequests(old: [ClaudeInputRequest], requests: [ClaudeInputRequest]) {
        let items = requests.map { QuestionRevival.Item(id: $0.id, isWrapUp: $0.isWrapUp) }
        putAwayQuestionIDs = QuestionRevival.pruned(putAwayQuestionIDs, claude: items, codex: codexQuestionItems)
        // A Codex question on the dropdown gives way only to a Claude question that just arrived (2026-11-27 review).
        let codexShowing = showQuestionNotice && codexInputRequest != nil
        let pick = codexShowing
            ? QuestionRevival.claudeArrival(items, putAway: putAwayQuestionIDs, old: Set(old.map(\.id)))
            : QuestionRevival.claudePick(items, putAway: putAwayQuestionIDs)
        if let pick, let request = requests.first(where: { $0.id == pick.id }), request != claudeInputRequest {
            // `old == requests` is the launch pass: a question already waiting stays quiet.
            // A next-step box comes seconds before its turn's end, which plays the
            // done sound; chiming for the box too made every such turn ring twice.
            // Only a newly arrived question chimes, not one coming back after a box or a notice.
            if old != requests, !old.contains(where: { $0.id == request.id }), !request.isWrapUp {
                let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                NotchSounds.playAttention(for: sessionId)
            }
            recordQuestionSelection(.claudeRequests, source: decisionSource(.claude, sessionId: claudeSessionId(asking: request)),
                                    id: request.id, reason: request.isWrapUp ? .wrapUp : (codexShowing ? .claudeArrival : .candidate))
            triggerClaudeInputNotice(request)
        } else if let shown = claudeInputRequest, !requests.contains(where: { $0.id == shown.id }) {
            // The question on the dropdown was answered, cancelled or cleared.
            let source = decisionSource(.claude, sessionId: claudeSessionId(asking: shown))
            claudeInputRequest = nil
            if let pick, let request = requests.first(where: { $0.id == pick.id }) {
                recordQuestionSelection(.claudeRequests, source: decisionSource(.claude, sessionId: claudeSessionId(asking: request)),
                                        id: request.id, reason: .replacement)
                triggerClaudeInputNotice(request)
            } else if let next = QuestionRevival.codexPick(codexCandidates(codexQuestionItems), putAway: putAwayQuestionIDs),
                      let request = codexManager.pendingInputRequests.first(where: { $0.id == next.id }) {
                recordQuestionSelection(.claudeRequests, source: .codex, id: request.id, reason: .replacement)
                triggerCodexInputNotice(request)
            } else {
                recordDecision(.claudeRequests, .clear, source: source, id: shown.id, reason: .noCandidate)
                dismissQuestionNotice()
            }
        } else if old != requests, codexShowing, pick == nil, !items.isEmpty {
            recordDecision(.claudeRequests, .keep, source: .codex, id: codexInputRequest?.id, reason: .noClaudeArrival)
        } else if let shown = claudeInputRequest, !shown.isWrapUp,
                  requests.contains(where: { request in request.isWrapUp && !old.contains(where: { $0.id == request.id }) }) {
            recordDecision(.claudeRequests, .keep, source: questionDecisionSource, id: shown.id, reason: .wrapUp)
        }
    }

    private func handleCodexRequests(old: [CodexInputRequest], requests: [CodexInputRequest]) {
        let items = requests.map { QuestionRevival.Item(id: $0.id) }
        putAwayQuestionIDs = QuestionRevival.pruned(putAwayQuestionIDs, claude: claudeQuestionItems, codex: items)
        let candidates = codexCandidates(items)
        let oldIDs = Set(old.map(\.id))
        // A real Claude question on the dropdown gives way only to a Codex question that just arrived; so does a Codex
        // card already showing "보냈어요" while it waits for the transcript (2026-11-27 second review).
        let claudeShowing = showQuestionNotice && claudeInputRequest != nil && claudeInputRequest?.isWrapUp != true
        // Only the 보냈어요 card actually on the dropdown, not put away, keeps its place (third review).
        let onDropdown = showQuestionNotice && notchVM.notchState == .peeking && !showPermissionNotice
            && permissionCenter.queue.isEmpty
        let sentShowing = codexInputRequest.map { shown in
            onDropdown && !putAwayQuestionIDs.contains(shown.id)
                && codexManager.sentInputRequests[shown.id] == .delivered && requests.contains { $0.id == shown.id }
        } ?? false
        var pick = claudeShowing || sentShowing
            ? QuestionRevival.codexArrival(candidates, putAway: putAwayQuestionIDs, old: oldIDs)
            : QuestionRevival.codexPick(candidates, putAway: putAwayQuestionIDs)
        if pick == nil, sentShowing, let shown = codexInputRequest {
            // Keep the sent card, re-fitted when its request changed.
            recordDecision(.codexRequests, .keep, source: .codex, id: shown.id, reason: .delivered)
            pick = QuestionRevival.Item(id: shown.id)
        } else if let delivered = items.first(where: { codexManager.sentInputRequests[$0.id] == .delivered }) {
            recordDecision(.codexRequests, .exclude, source: .codex, id: delivered.id, reason: .delivered)
        }
        if let pick, let request = requests.first(where: { $0.id == pick.id }), request != codexInputRequest {
            if old != requests, !old.contains(where: { $0.id == request.id }) {
                let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                NotchSounds.playAttention(for: sessionId)
            }
            if !sentShowing || request.id != codexInputRequest?.id {
                recordQuestionSelection(.codexRequests, source: .codex, id: request.id,
                                        reason: (claudeShowing || sentShowing) ? .codexArrival : .candidate)
            }
            triggerCodexInputNotice(request)
        } else if let shown = codexInputRequest, !requests.contains(where: { $0.id == shown.id }) {
            codexInputRequest = nil
            if let pick, let request = requests.first(where: { $0.id == pick.id }) {
                recordQuestionSelection(.codexRequests, source: .codex, id: request.id, reason: .replacement)
                triggerCodexInputNotice(request)
            } else if let next = QuestionRevival.claudePick(claudeQuestionItems, putAway: putAwayQuestionIDs),
                      let request = claudeCodeManager.pendingInputRequests.first(where: { $0.id == next.id }) {
                recordQuestionSelection(.codexRequests, source: decisionSource(.claude, sessionId: claudeSessionId(asking: request)),
                                        id: request.id, reason: .replacement)
                triggerClaudeInputNotice(request)
            } else {
                recordDecision(.codexRequests, .clear, source: .codex, id: shown.id, reason: .noCandidate)
                dismissQuestionNotice()
            }
        } else if old != requests, claudeShowing, pick == nil, !items.isEmpty {
            recordDecision(.codexRequests, .keep, source: questionDecisionSource, id: claudeInputRequest?.id, reason: .noCodexArrival)
        }
    }

    /// 측정 중에 노치를 빠져나오면, 진행 상황을 닫힌 노치 아래 드롭다운으로 이어 보여준다.
    /// 펼친 상태에선 Speed 탭이 같은 내용을 이미 보여주므로 띄우지 않는다.
    private func handleSpeedNotchState(_ state: NotchState) {
        switch state {
        case .open:
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            showSpeedNotice = false
        case .closed:
            guard speedTest.isRunning else {
                showSpeedNotice = false
                return
            }
            guard !showSpeedNotice else { return }
            showSpeedNotice = true
            // 닫히는 애니메이션이 끝난 뒤에 내려와야 크기가 튀지 않는다.
            speedPeekTask?.cancel()
            speedPeekTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard showSpeedNotice, notchVM.notchState == .closed else { return }
                    // 측정이 끝나면 직접 접으므로, 여기 시간제한은 멈춘 측정용 안전장치다.
                    resetClosedJellyReveal()
                    notchVM.peek(duration: 90)
                }
            }
        case .peeking:
            break
        }
    }

    private func handleSpeedPhase(_ phase: SpeedTestPhase) {
        guard showSpeedNotice else { return }
        switch phase {
        case .finished, .failed:
            scheduleSpeedNoticeDismiss()
        case .idle:
            // 사용자가 취소했다 — 결과가 없으니 곧장 접는다.
            dismissSpeedNotice()
        case .ping, .download, .upload:
            break
        }
    }

    /// 결과를 읽을 시간(설정 › 노치 › 드롭다운 머무는 시간)을 주고 드롭다운을 접는다.
    private func scheduleSpeedNoticeDismiss() {
        speedDismissTask?.cancel()
        speedDismissTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsSpeed)))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissSpeedNotice() }
        }
    }

    private func dismissSpeedNotice() {
        speedPeekTask?.cancel()
        speedDismissTask?.cancel()
        showSpeedNotice = false
        if notchVM.notchState == .peeking {
            restorePeek()
        } else if notchVM.notchState == .closed {
            // A question that waited behind the speed notice comes back (2026-11-27 review).
            resumeClosedNotch()
        }
    }

    /// Only drops from a closed notch: an open panel or another notice already owns the
    /// space, and the monitor repeats the alert while tethering continues.
    private func triggerTetherNotice(_ placeName: String) {
        guard notchVM.notchState == .closed, !showQuestionNotice, !showSpeedNotice,
              !showPermissionNotice, permissionCenter.queue.isEmpty, doneNotice == nil else { return }
        tetherPlaceName = placeName
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: 64)
        tetherNoticeTask?.cancel()
        tetherNoticeTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsTether) + Self.peekSettleTime))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { dismissTetherNotice() }
            }
        }
    }

    private func dismissTetherNotice() {
        tetherNoticeTask?.cancel()
        let wasShowing = tetherPlaceName != nil
        tetherPlaceName = nil
        // A notice that dropped in on top owns the peek now; leave closing it to that notice.
        if wasShowing, notchVM.notchState == .peeking,
           !showQuestionNotice, !showSpeedNotice, !showPermissionNotice, doneNotice == nil {
            restorePeek()
        } else if wasShowing, notchVM.notchState == .closed {
            resumeClosedNotch()
        }
    }

    // MARK: - 권한 드롭다운 / 완료 드롭다운

    private func agentAccent(_ agent: PermissionRequestItem.Agent) -> Color {
        switch agent {
        case .codex: return codexGlowColor
        case .gemini: return geminiGlowColor
        case .claude: return claudeGlowColor
        }
    }

    private func permissionDropdown(_ item: PermissionRequestItem) -> some View {
        PermissionDropdownView(
            item: item, position: 1, total: permissionCenter.queue.count, accent: agentAccent(item.agent),
            inTerminal: item.sessionId.flatMap { sessionDestination(item.agent == .codex ? .codex : .claude, $0) }?.isTerminal ?? true
        ) { decision in
            permissionCenter.decide(item.id, decision)
            // "In terminal" also brings that terminal forward, where the prompt will be.
            if decision == .terminal, let sessionId = item.sessionId {
                focusSession(item.agent == .codex ? .codex : .claude, sessionId)
            }
        }
    }

    private func doneDropdown(_ notice: DoneNotice) -> some View {
        DoneDropdownView(
            agent: notice.source == .codex ? .codex : (isAgySession(notice.turn.sessionId) ? .gemini : .claude),
            projectName: notice.projectName, turn: notice.turn, accent: doneBlue,
            openTitle: openTitle(notice.source, notice.turn.sessionId)
        ) {
            // Fold first, then switch apps: doing both at once cut the fold off mid-way.
            dismissDoneNotice()
            // 확인 on an SSH host's session: folding is all there is.
            guard !acknowledgesOnly(notice.source, notice.turn.sessionId) else { return }
            Task {
                try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                await MainActor.run { focusSession(notice.source, notice.turn.sessionId) }
            }
        }
    }

    /// Height a dropdown needs below the closed notch at the given dropdown width.
    private func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat {
        let content = view
            .frame(width: width - expandedNotchInset * 2)
            .fixedSize(horizontal: false, vertical: true)
        return ceil(NSHostingView(rootView: content).fittingSize.height) + 12
    }

    /// Requests come and go on their own (answered, timed out, or answered in Claude's
    /// own prompt); the dropdown follows the oldest one still waiting.
    private func handlePermissionQueue(_ queue: [PermissionRequestItem]) {
        if let first = queue.first {
            guard notchVM.notchState != .open else {
                recordDecision(.permissionQueue, .deferDisplay, source: permissionDecisionSource(first),
                               id: String(describing: first.id), reason: .panelOpen)
                return
            }
            if first.id != shownPermission?.id || !showPermissionNotice || notchVM.notchState != .peeking {
                recordDecision(.permissionQueue, .show, source: permissionDecisionSource(first),
                               id: String(describing: first.id), reason: .permission)
            }
            if first.id != shownPermission?.id { NotchSounds.playAttention(for: first.sessionId) }
            showPermissionNotice = true
            shownPermission = first
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(first), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if showPermissionNotice {
            let source = shownPermission.map(permissionDecisionSource)
            let id = shownPermission.map { String(describing: $0.id) }
            if notchVM.notchState == .peeking, !hasNoticeAfter(permission: true) {
                recordDecision(.permissionQueue, .foldPeek, source: source, id: id, reason: .queueEmpty)
                foldPeek {
                    // A request that arrived meanwhile owns the dropdown now.
                    guard permissionCenter.queue.isEmpty else { return }
                    showPermissionNotice = false
                    shownPermission = nil
                    clearStaleCoveredQuestion()
                    // The closed notch's 0.4 s check ran while this fold still held the notch (2026-11-27 review):
                    // a question that came during the fold shows now.
                    reviveAfterFold()
                }
                return
            }
            showPermissionNotice = false
            shownPermission = nil
            clearStaleCoveredQuestion()
            if notchVM.notchState == .peeking {
                recordDecision(.permissionQueue, .restorePeek, source: source, id: id, reason: .queueEmpty)
                restorePeek()
            } else {
                recordDecision(.permissionQueue, .clear, source: source, id: id, reason: .queueEmpty)
            }
        }
    }

    /// Whether anything still wants the dropdown once the given notice is gone.
    private func hasNoticeAfter(permission: Bool = false, done: Bool = false) -> Bool {
        (!permission && (showPermissionNotice || !permissionCenter.queue.isEmpty))
            // The question under an ending 권한 드롭다운 counts only if it is worth bringing back (third review); any
            // other notice ending leaves a question that is on screen above it.
            || (permission ? hasRestorableQuestionNotice : showQuestionNotice) || showSpeedNotice
            || tetherPlaceName != nil || (!done && doneNotice != nil) || pendingDoneNotice != nil
            // An unanswered question waits behind it (2026-11-27): hand the dropdown over instead of folding.
            || revivableQuestion != nil
    }

    /// Folds the dropdown with its content still in it and clears that content once it's
    /// tucked away; clearing first left the dropdown empty for the whole close.
    private func foldPeek(then clear: @escaping () -> Void) {
        notchVM.fold()
        Task {
            try? await Task.sleep(for: .seconds(dropdownFoldDuration))
            await MainActor.run { clear() }
        }
    }

    /// Re-fits the dropdown to whichever notice still holds it, highest priority first,
    /// or closes it. Every notice that goes away comes through here, so none of them can
    /// close the notch out from under another (or leave it stuck open, empty).
    private func restorePeek() {
        // Any permission request waiting goes first, shown yet or not (2026-11-27 second review).
        if !permissionCenter.queue.isEmpty {
            handlePermissionQueue(permissionCenter.queue)
        } else if showQuestionNotice, let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if showQuestionNotice, let request = codexInputRequest {
            triggerCodexInputNotice(request)
        } else if reviveQuestion() {
            // An unanswered question that another notice (a 완료 드롭다운, a next-step box) covered comes back.
        } else if showSpeedNotice {
            notchVM.peek(duration: 90)
        } else if tetherPlaceName != nil {
            notchVM.peek(duration: nil, additionalHeight: 64)
        } else if let doneNotice {
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(doneNotice), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if let pending = pendingDoneNotice {
            pendingDoneNotice = nil
            let source = decisionSource(pending.source, sessionId: pending.turn.sessionId)
            if Date().timeIntervalSince(pending.at) < 60 {
                recordDecision(.pendingDone, .show, source: source, id: pending.turn.id.uuidString, reason: .fresh)
                showDoneNotice(pending)
            } else {
                recordDecision(.pendingDone, .discard, source: source, id: pending.turn.id.uuidString, reason: .expired)
                notchVM.fold()
            }
        } else if notchVM.notchState == .peeking {
            notchVM.fold()
        }
    }

    /// A finish drops the 완료 드롭다운, unless its own app is in front (the wing's Done is
    /// enough there) or another dropdown holds the notch (it waits its turn).
    private func handleCompletedTurn(_ turn: CompletedTurn, _ source: DoneFlash.Source) {
        let agent = decisionSource(source, sessionId: turn.sessionId)
        let id = turn.id.uuidString
        guard notchVM.notchState != .open else {
            recordDecision(.completedTurn, .skip, source: agent, id: id, reason: .panelOpen)
            return
        }
        NotchSounds.playDone(for: turn.sessionId)
        if settings.doneHapticsEnabled, !NotchSounds.isMuted(turn.sessionId) {
            TrackpadHaptics.tap(strength: settings.notchHapticStrength)
        }
        if isSessionAppFrontmost(source, turn.sessionId) {
            recordDecision(.completedTurn, .flash, source: agent, id: id, reason: .frontmost)
            showDoneFlash(source, turn: turn)
            return
        }
        let notice = DoneNotice(source: source, turn: turn, projectName: sessionLabel(source, turn.sessionId))
        if showPermissionNotice || !permissionCenter.queue.isEmpty || showQuestionNotice || showSpeedNotice
            || tetherPlaceName != nil {
            recordDecision(.completedTurn, .deferDisplay, source: agent, id: id, reason: completionWaitReason)
            pendingDoneNotice = notice
        } else {
            recordDecision(.completedTurn, .show, source: agent, id: id)
            showDoneNotice(notice)
        }
    }

    private func showDoneNotice(_ notice: DoneNotice) {
        doneFlashTask?.cancel()
        doneFlash = nil
        doneNotice = notice
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(notice), width: permissionNotchWidth),
                     width: permissionNotchWidth)
        // 설정 › 노치 › 드롭다운 머무는 시간, from when it is all the way down.
        scheduleDoneNoticeDismiss(after: Double(settings.foldSecondsDone) + Self.peekSettleTime)
    }

    /// How long a dropdown takes to come all the way down (`notchOpenSpring`); its time to stay
    /// is counted from there, as the AirPods card's is.
    private static let peekSettleTime: Double = 0.5

    private func scheduleDoneNoticeDismiss(after seconds: Double) {
        doneNoticeTask?.cancel()
        doneNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissDoneNotice() }
        }
    }

    private func dismissDoneNotice() {
        doneNoticeTask?.cancel()
        guard let notice = doneNotice else { return }
        let source = decisionSource(notice.source, sessionId: notice.turn.sessionId)
        let id = notice.turn.id.uuidString
        if notchVM.notchState == .peeking, !hasNoticeAfter(done: true) {
            recordDecision(.dismissDone, .foldPeek, source: source, id: id)
            foldPeek {
                guard doneNotice == notice else { return }
                doneNotice = nil
                if notchVM.notchState == .closed { clearStaleCoveredQuestion() }
                reviveAfterFold()
            }
            return
        }
        doneNotice = nil
        if notchVM.notchState == .peeking {
            recordDecision(.dismissDone, .restorePeek, source: source, id: id)
            restorePeek()
        } else {
            recordDecision(.dismissDone, .resumeClosed, source: source, id: id)
            // Already closed (the panel took over and closed, or a fold): what waited behind it comes in.
            resumeClosedNotch()
        }
    }

    /// "세션 이름 · 폴더", or just the folder while the session has no name.
    private func sessionLabel(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        let title: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.title
        case .codex: codexManager.threadNames[sessionId]
        }
        return [title, projectName(source, sessionId)].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func projectName(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        let cwd: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.cwd
        case .codex: codexManager.availableSessions.first { $0.id == sessionId }?.cwd
        }
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Where clicking the session in the list would go: its terminal, desktop app or editor.
    private func sessionDestination(_ source: DoneFlash.Source, _ sessionId: String) -> SessionAppDestination? {
        switch source {
        case .claude:
            guard let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return SessionAppDestination.claude(
                entrypoint: claudeCodeManager.sessionStates[sessionId]?.entrypoint ?? .unknown,
                ideName: session.ideName)
        case .codex:
            guard let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return codexManager.appDestination(for: session)
        }
    }

    private func sessionTerminal(_ source: DoneFlash.Source, _ sessionId: String) -> TerminalLocation? {
        switch source {
        case .claude:
            return claudeCodeManager.availableSessions.first { $0.id == sessionId }
                .flatMap { claudeCodeManager.terminalLocation(for: $0) }
        case .codex:
            return codexManager.sessionTerminals[sessionId]
        }
    }

    /// "터미널 열기" or "GUI 열기", by where the session runs; "확인" for one on an SSH host.
    private func openTitle(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        (sessionDestination(source, sessionId) ?? .terminal).openTitle
    }

    /// 확인 on an SSH host's question: the question goes, and so does the approval mark Claude
    /// Code raises alongside it (a `permission_prompt` notification), which otherwise stayed in
    /// the wing as Needs OK.
    private func acknowledgeClaude(_ requestId: String, sessionId: String) {
        claudeCodeManager.dismissInputRequest(id: requestId)
        claudeCodeManager.dismissPermission(sessionId: sessionId)
    }

    /// The session runs on an SSH host: its button has nowhere to go and only clears the notice.
    private func acknowledgesOnly(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        sessionDestination(source, sessionId)?.acknowledgesOnly == true
    }

    /// App-level: the session's terminal or editor is the frontmost app.
    private func isSessionAppFrontmost(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        // Demo sessions have no app of their own; whatever is in front isn't theirs.
        guard !DemoMode.isActive else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let destination = sessionDestination(source, sessionId) else { return false }
        if destination == .terminal, let terminal = sessionTerminal(source, sessionId)?.bundleIdentifier {
            return terminal == front
        }
        return destination.bundleIdentifiers.contains(front)
    }

    /// The same destination as clicking the session in the list.
    private func focusSession(_ source: DoneFlash.Source, _ sessionId: String) {
        switch source {
        case .claude:
            if let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) {
                claudeCodeManager.focusIDE(for: session)
            }
        case .codex:
            if let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) {
                codexManager.focusApp(for: session)
            }
        }
    }

    /// Opens (or, with nil, leaves) the 세션 화면, widening the notch for it.
    private func showSessionDetail(_ target: SessionDetailTarget?) {
        // The resize moves the edges under a cursor that may sit near one; don't let that
        // read as leaving the notch.
        hoverExitNotBefore = Date().addingTimeInterval(0.55)
        withAnimation(modeSwitchAnimation) { sessionDetail = target }
        notchVM.resizeOpen(to: target == nil ? activeMode.expandedSize : sessionDetailNotchSize)
    }

    private func openSelectedMode() {
        expandedMode = keyboardLockManager.isLocked ? .keyboardLock : activeMode
        resetClosedJellyReveal()
        notchVM.open(size: activeMode.expandedSize)
    }

    /// Visible outer bounds own interaction; transparent hosting space passes through.
    private func updateInteractiveRegion() {
        let hasWings = notchVM.notchState == .closed
            && notchVM.notchSize.width > notchVM.closedNotchSize.width + 1
        UICoordinator.shared.setInteractiveSize(
            notchVM.notchSize,
            shape: isExpanded ? NotchShape(topCornerRadius: topCornerRadius,
                                          bottomCornerRadius: bottomCornerRadius) : nil,
            wingsBeyond: hasWings && settings.wingStepAside ? notchVM.closedNotchSize.width : nil
        )
    }

    /// The 음파 막대 are an NSView, which the surface's SwiftUI mask doesn't reach: they take
    /// the faded wing's opacity directly. They sit past the ramp, where it is flat anyway.
    private var rightWingLayerOpacity: Double {
        1 - wingFade.right * (1 - WingFade.floor)
    }

    /// The closed wing under the cursor steps aside: surface, content and glow melt into the
    /// menu bar from the notch's edge outward, and clicks go through (`UICoordinator`).
    private var wingFade: WingFade {
        let wing = notchVM.notchState == .closed ? ui.hoveredWing : nil
        return WingFade(notchWidth: notchVM.closedNotchSize.width,
                        left: wing == .left ? 1 : 0, right: wing == .right ? 1 : 0,
                        hintWidth: settings.wingOpenHint ? WingOpenHint.tabWidth : 0)
    }

    private func triggerStartupGlow() {
        startupGlowTask?.cancel()
        showStartupGlow = true
        startupGlowTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) {
                    showStartupGlow = false
                }
            }
        }
    }

    private func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow")), to: NSApp.delegate, from: nil)
    }

    /// The power button sits right next to Settings, so a stray click must not quit outright.
    private func confirmQuit() {
        // The notch panel floats above alert level and its click-through poll pauses while
        // runModal spins, so collapse it and release the mouse before the alert appears.
        notchVM.close()
        updateInteractiveRegion()
        UICoordinator.shared.refreshClickThrough()
        let previousApp = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(notchCloseDuration))
            let alert = NSAlert()
            alert.messageText = L("ClangNotch를 종료할까요?", "Quit ClangNotch?")
            alert.addButton(withTitle: L("종료", "Quit"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                NSApp.terminate(nil)
            } else {
                previousApp?.activate(options: [])
            }
        }
    }

}

#Preview {
    ClangNotchContentView()
        .frame(width: 600, height: 300)
        .background(Color.gray.opacity(0.3))
}
