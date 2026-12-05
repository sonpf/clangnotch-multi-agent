import Foundation

/// 2026-11-26: Gemini (agy) rows live in ClaudeCodeManager; counts, colours, the menu bar and the
/// closed wing's model/tool must keep them apart from Claude. Pure values from AgentMix.swift.
@main
struct AgentMixChecks {
    static func main() {
        // Who works: rows of ClaudeCodeManager (true = agy) plus Codex.
        let geminiOnly = AgentMix(workingIsAgy: [true, true, true], codex: false)
        precondition(geminiOnly == AgentMix(gemini: true), "3 Gemini rows working: Gemini only, no Claude")
        precondition(geminiOnly.glowAgents == [.gemini], "Gemini alone glows Gemini")
        precondition(geminiOnly.paletteKey == "gemini", "Gemini alone: the menu bar's Gemini palette")

        let claudeOnly = AgentMix(workingIsAgy: [false], codex: false)
        precondition(claudeOnly.glowAgents == [.claude] && claudeOnly.paletteKey == "claude", "Claude alone stays Claude")

        let codexOnly = AgentMix(workingIsAgy: [], codex: true)
        precondition(codexOnly.glowAgents == [.codex] && codexOnly.paletteKey == "codex", "Codex alone stays Codex")

        let codexGemini = AgentMix(workingIsAgy: [true, true], codex: true)
        precondition(codexGemini.glowAgents == [.codex, .gemini], "Codex + Gemini: blue then green, no Claude orange")
        precondition(codexGemini.paletteKey == "codex+gemini", "Codex + Gemini palette")

        let claudeGemini = AgentMix(workingIsAgy: [true, false, true], codex: false)
        precondition(claudeGemini.glowAgents == [.claude, .gemini], "Claude + Gemini: orange and green")
        precondition(claudeGemini.paletteKey == "claude+gemini", "Claude + Gemini palette")

        let claudeCodex = AgentMix(workingIsAgy: [false], codex: true)
        precondition(claudeCodex.glowAgents == [.codex, .claude], "Claude + Codex: as before, blue then orange")
        precondition(claudeCodex.menuBarAgents == [.claude, .codex] && claudeCodex.paletteKey == "claude+codex",
                     "Claude + Codex keeps the menu bar's old orange→blue")

        // All three at once (common in the 협업 공간): Gemini keeps its colour (2026-11-26 review).
        let all = AgentMix(workingIsAgy: [false, true], codex: true)
        precondition(all.glowAgents == [.codex, .claude, .gemini], "All three: all three colours in the glow")
        precondition(all.menuBarAgents == [.claude, .codex, .gemini], "All three: Claude, Codex, Gemini on the menu bar")
        precondition(all.paletteKey == "claude+codex+gemini", "All three: the three-colour palette")

        // Told by each active row's own id: an agy row not yet in availableSessions is still Gemini.
        let agyId = ClaudeSession.agyIDEName + ":/Users/x/work#5ed6b09e-7750-4bd4-8c5b-225a59131de1"
        let claudeId = "claude-code:/Users/x/work"
        precondition(ClaudeSession.isAgyId(agyId) && !ClaudeSession.isAgyId(claudeId), "ids tell agy from Claude")
        precondition(ClaudeSession(pid: 1, workspaceFolders: ["/w#c"], ideName: ClaudeSession.agyIDEName).isAgy
                     == ClaudeSession.isAgyId(ClaudeSession(pid: 1, workspaceFolders: ["/w#c"],
                                                              ideName: ClaudeSession.agyIDEName).id),
                     "isAgyId agrees with isAgy for a real agy row id")
        precondition(!ClaudeSession.isAgyId(ClaudeSession(pid: 1, workspaceFolders: ["/w"], ideName: "VS Code").id),
                     "a Claude row id is not agy")
        let unlisted = AgentMix(workingIds: [agyId], isAgyId: ClaudeSession.isAgyId, codex: false)
        precondition(unlisted == AgentMix(gemini: true), "An unlisted active agy row is Gemini, never Claude")
        precondition(AgentMix(workingIds: [agyId, claudeId], isAgyId: ClaudeSession.isAgyId, codex: false)
                     == AgentMix(claude: true, gemini: true), "Mixed ids split")
        precondition(AgentMix(workingIds: [], isAgyId: ClaudeSession.isAgyId, codex: false) == AgentMix(),
                     "No active ids: nobody (a source switched off passes none)")

        let idle = AgentMix(workingIsAgy: [], codex: false)
        precondition(!idle.any && idle.glowAgents.isEmpty, "Nobody working")

        // The reported screen: 1 Claude + 3 Gemini + 1 Codex sessions was "✳ 4".
        let counts = AgentSessionCounts(claudeManagerIsAgy: [false, true, true, true], codex: 1)
        precondition(counts == AgentSessionCounts(claude: 1, gemini: 3, codex: 1), "Sessions split per agent: \(counts)")
        precondition(counts.summary == "Claude 1 · Gemini 3 · Codex 1", counts.summary)
        precondition(AgentSessionCounts(claudeManagerIsAgy: [true], codex: 0).summary == "Gemini 1", "Only Gemini")
        precondition(AgentSessionCounts(claudeManagerIsAgy: [false, false], codex: 2).summary == "Claude 2 · Codex 2",
                     "No Gemini: left out")
        precondition(AgentSessionCounts(claudeManagerIsAgy: [], codex: 0).summary == "Claude 0 · Codex 0", "None")

        // Closed wing's model name while thinking.
        typealias Row = (isAgy: Bool, model: String)
        precondition(AgentModelPick.claudeThinkingModel(working: [(true, "")], selectedIsAgy: false,
                                                        selectedModel: "claude-opus-5-5") == nil,
                     "Only Gemini working: the idle selected Claude row's Opus is not shown")
        precondition(AgentModelPick.claudeThinkingModel(working: [(true, ""), (false, "claude-sonnet-5-5")],
                                                        selectedIsAgy: false, selectedModel: "claude-opus-5-5")
                     == "claude-sonnet-5-5", "The working Claude row's model, not the selected idle one's")
        precondition(AgentModelPick.claudeThinkingModel(working: [Row](), selectedIsAgy: false,
                                                        selectedModel: "claude-opus-5-5") == "claude-opus-5-5",
                     "No row marked working (grace): the selected Claude row, as before")
        precondition(AgentModelPick.claudeThinkingModel(working: [Row](), selectedIsAgy: true, selectedModel: "x") == nil,
                     "Grace with an agy row selected: nothing")
        precondition(AgentModelPick.claudeThinkingModel(working: [(false, "")], selectedIsAgy: nil, selectedModel: "") == nil,
                     "A Claude row with no model yet: nothing")
        // More working rows than the wing draws (9): the model still comes from a real Claude row
        // past the cap; the view passes the uncapped list (2026-11-26 review).
        let many: [Row] = Array(repeating: (isAgy: true, model: ""), count: 12) + [(isAgy: false, model: "claude-opus-5-5")]
        precondition(AgentModelPick.claudeThinkingModel(working: many, selectedIsAgy: true, selectedModel: "")
                     == "claude-opus-5-5", "A Claude row past the icon cap still names the model")

        // The selected row's finished tool only labels its own agent's work.
        precondition(!AgentModelPick.selectedToolBelongs(selectedIsAgy: false, claudeWorking: false, geminiWorking: true),
                     "Idle Claude row selected, Gemini working: its tool is not shown")
        precondition(!AgentModelPick.selectedToolBelongs(selectedIsAgy: true, claudeWorking: true, geminiWorking: false),
                     "Idle agy row selected, Claude working: its tool is not shown")
        precondition(AgentModelPick.selectedToolBelongs(selectedIsAgy: false, claudeWorking: true, geminiWorking: true),
                     "Claude row selected while Claude works: shown")
        precondition(AgentModelPick.selectedToolBelongs(selectedIsAgy: true, claudeWorking: false, geminiWorking: true),
                     "agy row selected while Gemini works: shown")
        precondition(AgentModelPick.selectedToolBelongs(selectedIsAgy: false, claudeWorking: false, geminiWorking: false),
                     "Nothing marked working (grace): as before")
        precondition(AgentModelPick.selectedToolBelongs(selectedIsAgy: nil, claudeWorking: false, geminiWorking: true),
                     "No selection: as before")
        print("AgentMixChecks: ok")
    }
}
