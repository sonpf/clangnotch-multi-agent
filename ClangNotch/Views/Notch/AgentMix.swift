import Foundation

/// Which agents are working, with Gemini (agy) kept apart from Claude. agy rows live in
/// ClaudeCodeManager as `ClaudeSession(isAgy: true)`, so every count, colour and label that reads
/// that manager has to split them out (2026-11-26: the 요약 줄 showed `✳ 4` for 1 Claude + 3 Gemini,
/// and Gemini alone lit everything Claude orange). Pure values only, so tests/AgentMixChecks.swift
/// can run them without the app.
struct AgentMix: Equatable {
    enum Agent: Equatable { case claude, gemini, codex }

    var claude = false
    var gemini = false
    var codex = false

    var any: Bool { claude || gemini || codex }

    /// From the working rows of ClaudeCodeManager (true = agy) plus whether Codex works.
    init(claude: Bool = false, gemini: Bool = false, codex: Bool = false) {
        self.claude = claude
        self.gemini = gemini
        self.codex = codex
    }

    init(workingIsAgy: [Bool], codex: Bool) {
        self.init(claude: workingIsAgy.contains(false), gemini: workingIsAgy.contains(true), codex: codex)
    }

    /// From the active `sessionStates` keys of ClaudeCodeManager: each is told agy or Claude by its
    /// own id (`ClaudeSession.isAgyId`), so a row not yet in `availableSessions` is never guessed.
    init(workingIds: [String], isAgyId: (String) -> Bool, codex: Bool) {
        self.init(workingIsAgy: workingIds.map(isAgyId), codex: codex)
    }

    /// The agents a glow shows, primary first: Codex, then Claude, then Gemini. One agent: its own
    /// colour; two: both (Codex+Gemini = blue+green, Claude+Gemini = orange+green, Claude+Codex =
    /// blue+orange as before); all three: all three in turn (2026-11-26 review: three at once is
    /// common, Gemini must not drop out).
    var glowAgents: [Agent] {
        var agents: [Agent] = []
        if codex { agents.append(.codex) }
        if claude { agents.append(.claude) }
        if gemini { agents.append(.gemini) }
        return agents
    }

    /// The menu bar's agents: the same as the glow, drawn Claude, Codex, Gemini in that order so
    /// Claude+Codex keeps its old orange→blue.
    var menuBarAgents: [Agent] {
        let shown = glowAgents
        return [Agent.claude, .codex, .gemini].filter(shown.contains)
    }

    /// Menu bar palette key: "claude", "gemini", "codex", "claude+codex", "claude+gemini",
    /// "codex+gemini", "claude+codex+gemini".
    var paletteKey: String {
        menuBarAgents.map { agent -> String in
            switch agent {
            case .claude: return "claude"
            case .gemini: return "gemini"
            case .codex: return "codex"
            }
        }.joined(separator: "+")
    }
}

/// Session counts per agent for the 요약 줄 and the menu bar header.
struct AgentSessionCounts: Equatable {
    var claude = 0
    var gemini = 0
    var codex = 0

    /// `claudeManagerIsAgy`: one entry per ClaudeCodeManager session, true for agy.
    init(claudeManagerIsAgy: [Bool], codex: Int) {
        claude = claudeManagerIsAgy.filter { !$0 }.count
        gemini = claudeManagerIsAgy.filter { $0 }.count
        self.codex = codex
    }

    init(claude: Int, gemini: Int, codex: Int) {
        self.claude = claude
        self.gemini = gemini
        self.codex = codex
    }

    /// "Claude 1 · Gemini 3 · Codex 1"; an agent with no session is left out, all zero is "Claude 0 · Codex 0".
    var summary: String {
        var parts: [String] = []
        if claude > 0 { parts.append("Claude \(claude)") }
        if gemini > 0 { parts.append("Gemini \(gemini)") }
        if codex > 0 { parts.append("Codex \(codex)") }
        return parts.isEmpty ? "Claude 0 · Codex 0" : parts.joined(separator: " · ")
    }
}

enum AgentModelPick {
    /// The model whose name the closed wing shows while Claude-side sessions think: a working real
    /// Claude session's model, never an idle one's. With only Gemini working nothing is shown
    /// (agy rows carry no model, and the selected Claude row's "Opus" would be a stranger's).
    /// With no row marked working (the grace period after a turn), the selected row decides, as
    /// before, unless it is an agy row.
    static func claudeThinkingModel(working: [(isAgy: Bool, model: String)],
                                    selectedIsAgy: Bool?, selectedModel: String) -> String? {
        if let real = working.first(where: { !$0.isAgy }) {
            return real.model.isEmpty ? nil : real.model
        }
        if !working.isEmpty { return nil }
        if selectedIsAgy == true || selectedModel.isEmpty { return nil }
        return selectedModel
    }

    /// Whether the selected row's finished tool may stand for the Claude-side wing: only when the
    /// selected row's own agent is among those working (an idle Claude row's last tool is not
    /// Gemini's, and the other way round). With no row marked working, as before.
    static func selectedToolBelongs(selectedIsAgy: Bool?, claudeWorking: Bool, geminiWorking: Bool) -> Bool {
        guard claudeWorking || geminiWorking, let selectedIsAgy else { return true }
        return selectedIsAgy ? geminiWorking : claudeWorking
    }
}
