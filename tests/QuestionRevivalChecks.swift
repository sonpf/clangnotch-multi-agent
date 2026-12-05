import Foundation

// 2026-11-27: which question the 질문 드롭다운 shows and which one comes back after another notice.

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        print("FAIL: \(message)")
        exit(1)
    }
}

@main
struct QuestionRevivalChecks {
    static func main() {
        typealias Item = QuestionRevival.Item
        typealias Pick = QuestionRevival.Pick
        let question = Item(id: "q")
        let other = Item(id: "q2")
        let box = Item(id: "box", isWrapUp: true)

        // Another session's finish puts its next-step box ahead of the question: the question stays picked.
        check(QuestionRevival.claudePick([box, question], putAway: []) == question, "a box never buries a real question")
        check(QuestionRevival.claudePick([box], putAway: []) == box, "a box alone still shows")
        check(QuestionRevival.claudePick([question, other], putAway: ["q"]) == other, "a put-away question gives way")
        check(QuestionRevival.claudePick([question, box], putAway: ["q", "box"]) == nil, "nothing left to show")
        check(QuestionRevival.codexPick([Item(id: "c1"), Item(id: "c2")], putAway: ["c1"])?.id == "c2", "Codex skips put-away")
        // Over a Codex question on the dropdown: only a real Claude question that just arrived.
        check(QuestionRevival.claudeArrival([box, question], putAway: [], old: ["q"]) == nil,
              "a box and a Claude question already waiting leave the Codex question in place")
        check(QuestionRevival.claudeArrival([box, question, other], putAway: [], old: ["q"]) == other,
              "a Claude question that just arrived takes over")
        check(QuestionRevival.claudeArrival([Item(id: "b2", isWrapUp: true)], putAway: [], old: []) == nil, "a new box waits")
        check(QuestionRevival.claudeArrival([other], putAway: ["q2"], old: []) == nil, "a put-away one doesn't")

        // Over a real Claude question on the dropdown: only a Codex question that just arrived (second review).
        check(QuestionRevival.codexArrival([Item(id: "c1")], putAway: [], old: ["c1", "dying"]) == nil,
              "an older Codex question doesn't push the Claude question off when another session's goes away")
        check(QuestionRevival.codexArrival([Item(id: "c1"), Item(id: "c9")], putAway: [], old: ["c1"])?.id == "c9",
              "a Codex question that just arrived takes over")
        check(QuestionRevival.codexArrival([Item(id: "c9")], putAway: ["c9"], old: []) == nil, "a put-away one doesn't")

        // Revival: the one last shown first, then Claude's, then Codex's; never boxes or put-away ones.
        let codex = [Item(id: "c1")]
        check(QuestionRevival.revival(claude: [question], codex: codex, putAway: [], last: Pick(source: .codex, id: "c1"))
              == Pick(source: .codex, id: "c1"), "the last shown question comes back first")
        check(QuestionRevival.revival(claude: [box, question], codex: codex, putAway: [], last: Pick(source: .claude, id: "box"))
              == Pick(source: .claude, id: "q"), "a box on screen hands back to the real question")
        check(QuestionRevival.revival(claude: [box], codex: [], putAway: [], last: nil) == nil, "boxes don't revive")
        check(QuestionRevival.revival(claude: [question], codex: codex, putAway: ["q"], last: Pick(source: .claude, id: "q"))
              == Pick(source: .codex, id: "c1"), "a put-away question stays away; the next one comes")
        check(QuestionRevival.revival(claude: [question], codex: [], putAway: ["q"], last: nil) == nil, "put away: no revival")
        check(QuestionRevival.revival(claude: [], codex: [], putAway: [], last: Pick(source: .claude, id: "q")) == nil,
              "an answered or cancelled question (gone from the lists) never comes back")
        check(QuestionRevival.revival(claude: [other], codex: [], putAway: [], last: Pick(source: .claude, id: "q"))
              == Pick(source: .claude, id: "q2"), "the shown one gone: the next waiting question")

        check(QuestionRevival.pruned(["q", "gone", "c1"], claude: [question], codex: codex) == ["q", "c1"],
              "answered ids are forgotten")
        print("PASS: question revival decisions")
    }
}
