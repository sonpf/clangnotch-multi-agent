import Foundation

/// Plan badges (2026-11-17): fake account profiles and Codex `plan_type` values only; no
/// credential, Keychain or network is read.
@main
struct PlanNameChecks {
    static func main() {
        func profile(_ account: [String: Any]?) -> Data {
            try! JSONSerialization.data(withJSONObject: account.map { ["oauthAccount": $0, "other": "x"] } ?? ["other": "x"])
        }
        func claude(_ account: [String: Any]?) -> String? {
            guard let read = ClaudeAccountPlan.parse(profile(account)) else { return nil }
            return ClaudeAccountPlan.label(plan: read.plan, tier: read.tier)
        }
        // The account's current type, not the login-time blob; its tier goes with it.
        precondition(claude(["organizationType": "claude_pro", "organizationRateLimitTier": "default_claude_ai"]) == "Pro")
        precondition(claude(["organizationType": "claude_max", "organizationRateLimitTier": "default_claude_max_20x"]) == "Max 20x")
        precondition(claude(["organizationType": "claude_max", "userRateLimitTier": "default_claude_max_5x"]) == "Max 5x")
        precondition(claude(["organizationType": "claude_max"]) == "Max")
        precondition(ClaudeAccountPlan.parse(profile(["organizationType": "claude_pro", "organizationRateLimitTier": "default_claude_ai"]))!.plan == "pro")
        // Unknown types keep their own words; nothing is guessed as Pro or Max.
        precondition(claude(["organizationType": "claude_team"]) == "Team")
        precondition(claude(["organizationType": "claude_enterprise_plus"]) == "Enterprise Plus")
        precondition(claude(["organizationType": "something_new"]) == "Something New")
        // Missing or empty: no profile plan, so the blob's stays in use.
        precondition(ClaudeAccountPlan.parse(profile(nil)) == nil)
        precondition(ClaudeAccountPlan.parse(profile(["organizationType": ""])) == nil)
        precondition(ClaudeAccountPlan.parse(profile(["organizationType": "claude_"])) == nil)
        precondition(ClaudeAccountPlan.parse(profile(["billingType": "stripe_subscription"])) == nil)
        precondition(ClaudeAccountPlan.parse(Data("not json".utf8)) == nil)
        precondition(ClaudeAccountPlan.read(from: URL(fileURLWithPath: "/nonexistent/.claude.json")) == nil)
        // The blob's own values, as before.
        precondition(ClaudeAccountPlan.label(plan: "max", tier: "default_claude_max_5x") == "Max 5x")
        precondition(ClaudeAccountPlan.label(plan: "pro", tier: nil) == "Pro")
        precondition(ClaudeAccountPlan.label(plan: "", tier: "x") == nil && ClaudeAccountPlan.label(plan: nil, tier: nil) == nil)

        // Profile time and account (2026-11-17 review): profileFetchedAt in milliseconds; the
        // account only as a short hash of its ids.
        let ids: [String: Any] = ["organizationType": "claude_pro", "profileFetchedAt": 1_794_839_240_839,
                                  "accountUuid": "acct-1", "organizationUuid": "org-1"]
        let p1 = ClaudeAccountPlan.parse(profile(ids))!
        precondition(p1.fetchedAt == Date(timeIntervalSince1970: 1_794_839_240.839))
        precondition(p1.account!.count == 16 && !p1.account!.contains("acct") && !p1.account!.contains("org"))
        var other = ids; other["accountUuid"] = "acct-2"
        precondition(ClaudeAccountPlan.parse(profile(other))!.account != p1.account)
        precondition(ClaudeAccountPlan.parse(profile(["organizationType": "claude_pro"]))!.account == nil)
        func make(_ account: String?, _ seconds: Double?) -> ClaudeAccountPlan.Profile {
            .init(plan: "max", tier: nil, fetchedAt: seconds.map { Date(timeIntervalSince1970: $0) }, account: account)
        }
        let seen = ClaudeAccountPlan.Seen(account: "a", fetchedAt: Date(timeIntervalSince1970: 200))
        precondition(ClaudeAccountPlan.accepts(make("a", 100), after: nil), "nothing shown yet")
        precondition(!ClaudeAccountPlan.accepts(make("a", 100), after: seen), "older profile of the same account")
        precondition(ClaudeAccountPlan.accepts(make("a", 200), after: seen) && ClaudeAccountPlan.accepts(make("a", 300), after: seen))
        precondition(ClaudeAccountPlan.accepts(make("b", 100), after: seen), "another account shows its own plan")
        precondition(!ClaudeAccountPlan.accepts(make(nil, 100), after: seen), "unknown account: only by time")
        precondition(ClaudeAccountPlan.accepts(make(nil, 300), after: seen))
        precondition(!ClaudeAccountPlan.accepts(make("a", nil), after: seen), "no time: can't be shown newer")
        precondition(ClaudeAccountPlan.accepts(make("a", nil), after: .init(account: "a", fetchedAt: nil)))

        // Codex: its own plan names as words.
        let codex: [(String?, String?)] = [("prolite", "Pro Lite"), ("pro", "Pro"), ("plus", "Plus"), ("promax", "Pro Max"),
                                           ("free", "Free"), ("go", "Go"), ("team", "Team"), ("edu_plus", "Edu Plus"),
                                           ("self_serve_business_prolite", "Self Serve Business Prolite"),
                                           ("brand_new", "Brand New"), ("", nil), (nil, nil), ("  ", nil)]
        for (raw, label) in codex { precondition(CodexRateLimits.planLabel(raw) == label, "\(String(describing: raw))") }

        // Codex: an older session file read later doesn't bring the old plan back; an empty report keeps it.
        let t0 = Date(timeIntervalSince1970: 1_000), t1 = t0.addingTimeInterval(60)
        var shown = CodexRateLimits.newerPlan(shown: nil, shownAt: .distantPast, incoming: "prolite", at: t1)
        precondition(shown.plan == "prolite" && shown.at == t1)
        shown = CodexRateLimits.newerPlan(shown: shown.plan, shownAt: shown.at, incoming: "plus", at: t0)
        precondition(shown.plan == "prolite" && shown.at == t1, "older plus stays out")
        shown = CodexRateLimits.newerPlan(shown: shown.plan, shownAt: shown.at, incoming: nil, at: t1.addingTimeInterval(5))
        precondition(shown.plan == "prolite", "no plan in the report keeps the shown one")
        shown = CodexRateLimits.newerPlan(shown: shown.plan, shownAt: shown.at, incoming: "", at: t1.addingTimeInterval(5))
        precondition(shown.plan == "prolite")
        for blank in ["   ", "\t", "\n", " \t\r\n "] {
            let kept = CodexRateLimits.newerPlan(shown: "prolite", shownAt: t1, incoming: blank, at: t1.addingTimeInterval(5))
            precondition(kept.plan == "prolite" && kept.at == t1, "blank plan keeps the name and its time")
        }
        let trimmed = CodexRateLimits.newerPlan(shown: "plus", shownAt: t0, incoming: " prolite\n", at: t1)
        precondition(trimmed.plan == "prolite" && trimmed.at == t1)
        shown = CodexRateLimits.newerPlan(shown: shown.plan, shownAt: shown.at, incoming: "pro", at: t1.addingTimeInterval(10))
        precondition(shown.plan == "pro", "a newer change shows")

        print("PASS: plan badges: account profile over the login blob, tiers, unknown plans in their own words, Codex plan names, older reports never bring an old plan back")
    }
}
