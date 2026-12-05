import Foundation

/// Which waiting question the 질문 드롭다운 shows, and which one comes back once nothing else holds
/// the notch (2026-11-27, 형: a 완료 알림 from another session folded the 선택지 질문 away for good;
/// "그 알림이 사라지면 선택지 고르는거가 다시 부활하도록"). Pure decisions over request ids, so they are
/// checked without the view (`tests/QuestionRevivalChecks.swift`).
enum QuestionRevival {
    /// A waiting request as the dropdown sees it.
    struct Item: Equatable {
        let id: String
        var isWrapUp = false
    }

    enum Source: Equatable { case claude, codex }

    struct Pick: Equatable {
        let source: Source
        let id: String
    }

    /// Claude's request for the dropdown: the first real question the user hasn't put away, else the first such
    /// next-step box. `pendingInputRequests` follows the session list, so another session's finish could put its
    /// next-step box ahead of the question on screen; a box never buries a real question.
    static func claudePick(_ requests: [Item], putAway: Set<String>) -> Item? {
        requests.first { !$0.isWrapUp && !putAway.contains($0.id) }
            ?? requests.first { $0.isWrapUp && !putAway.contains($0.id) }
    }

    static func codexPick(_ requests: [Item], putAway: Set<String>) -> Item? {
        requests.first { !putAway.contains($0.id) }
    }

    /// The Codex request that may take the dropdown from a real Claude question on it: only one that just arrived.
    /// A Codex question already waiting takes over once the Claude question is answered or put away; another
    /// Codex session's question going away only re-orders the list (2026-11-27 second review).
    static func codexArrival(_ requests: [Item], putAway: Set<String>, old: Set<String>) -> Item? {
        requests.first { !putAway.contains($0.id) && !old.contains($0.id) }
    }

    /// The Claude request that may take the dropdown from the Codex question on it: only a real question that just
    /// arrived. A box waits, and so does a Claude question that was already waiting (another session's box only
    /// re-ordered the list; 2026-11-27 review): it takes over once the Codex question is answered or put away.
    static func claudeArrival(_ requests: [Item], putAway: Set<String>, old: Set<String>) -> Item? {
        requests.first { !$0.isWrapUp && !putAway.contains($0.id) && !old.contains($0.id) }
    }

    /// The unanswered real question to bring back, or nil: the one last on the dropdown while it still waits,
    /// then Claude's (agy's included), then Codex's. Next-step boxes don't come back by themselves (they wait in
    /// the NEEDS YOU 카드), nor does anything the user put away (닫기, 이동) or that was answered or cancelled
    /// (it is no longer in the lists).
    static func revival(claude: [Item], codex: [Item], putAway: Set<String>, last: Pick?) -> Pick? {
        let claudeOpen = claude.filter { !$0.isWrapUp && !putAway.contains($0.id) }
        let codexOpen = codex.filter { !putAway.contains($0.id) }
        if let last {
            switch last.source {
            case .claude where claudeOpen.contains(where: { $0.id == last.id }): return last
            case .codex where codexOpen.contains(where: { $0.id == last.id }): return last
            default: break
            }
        }
        if let item = claudeOpen.first { return Pick(source: .claude, id: item.id) }
        if let item = codexOpen.first { return Pick(source: .codex, id: item.id) }
        return nil
    }

    /// Put-away ids that still wait; the rest (answered, cancelled, gone) are forgotten.
    static func pruned(_ putAway: Set<String>, claude: [Item], codex: [Item]) -> Set<String> {
        putAway.intersection(claude.map(\.id) + codex.map(\.id))
    }
}
