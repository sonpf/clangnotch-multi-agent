import CryptoKit
import Foundation

/// The Claude plan as Claude Code last fetched it from the account (`oauthAccount` in
/// `~/.claude.json`, refreshed by Claude Code itself; `profileFetchedAt`). The credential blob's
/// `subscriptionType` is written at login and stays there: after Max → Pro on 2026-11-16 the blob
/// still said "max" / "default_claude_max_5x" while this said "claude_pro" (2026-11-17). Only the
/// plan fields are read; nothing else from the file is kept.
enum ClaudeAccountPlan {
    static var profileURL: URL {
        let base = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
        return (base ?? URL(fileURLWithPath: NSHomeDirectory())).appendingPathComponent(".claude.json")
    }

    /// One read of the profile. `account` is a short hash of the account and organization ids
    /// (never the ids themselves); `fetchedAt` is `oauthAccount.profileFetchedAt` (milliseconds
    /// since 1970, as Claude Code writes it, checked 2026-11-17). Either may be missing.
    struct Profile: Equatable {
        let plan: String
        let tier: String?
        let fetchedAt: Date?
        let account: String?
    }

    /// The profile last shown: which account it was and when Claude Code fetched it. Kept across
    /// launches so a missing file or an old copy never lets an older plan back in.
    struct Seen: Codable, Equatable {
        let account: String?
        let fetchedAt: Date?
    }

    /// Whether `profile` may replace what `seen` showed. Another known account always may (its
    /// own plan). Within one account, or when either account is unknown (nothing is guessed),
    /// only a profile fetched no earlier may; one without a time can't be shown to be newer.
    static func accepts(_ profile: Profile, after seen: Seen?) -> Bool {
        guard let seen else { return true }
        if let new = profile.account, let old = seen.account, new != old { return true }
        switch (profile.fetchedAt, seen.fetchedAt) {
        case let (new?, old?): return new >= old
        case (nil, _?): return false
        case (_, nil): return true
        }
    }

    /// `plan` as the rest of the app knows it ("pro", "max", …) and the account's rate-limit tier.
    /// Nil when the file, the account or its type is missing: the caller keeps what it has.
    static func parse(_ data: Data) -> Profile? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["oauthAccount"] as? [String: Any],
              let type = (account["organizationType"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(),
              !type.isEmpty else { return nil }
        // "claude_pro" → "pro", "claude_max" → "max"; any other type keeps its own words.
        let plan = type.hasPrefix("claude_") ? String(type.dropFirst("claude_".count)) : type
        guard !plan.isEmpty else { return nil }
        let tier = [account["organizationRateLimitTier"], account["userRateLimitTier"]]
            .compactMap { $0 as? String }.first { !$0.isEmpty }
        let fetchedAt = (account["profileFetchedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        let ids = [account["accountUuid"], account["organizationUuid"]].map { ($0 as? String) ?? "" }
        let identity = ids.allSatisfy(\.isEmpty) ? nil
            : SHA256.hash(data: Data(ids.joined(separator: "/").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return Profile(plan: plan, tier: tier, fetchedAt: fetchedAt, account: identity)
    }

    static func read(from url: URL = profileURL) -> Profile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    /// The badge text: "Max 20x", "Max 5x", "Max", "Pro", or an unknown plan's own words
    /// ("team" → "Team", "enterprise_plus" → "Enterprise Plus"), never a guessed other plan.
    static func label(plan: String?, tier: String?) -> String? {
        guard let plan = plan?.lowercased(), !plan.isEmpty else { return nil }
        let tier = tier?.lowercased() ?? ""
        if plan.hasPrefix("max") {
            if plan.contains("20x") || tier.contains("20x") { return "Max 20x" }
            if plan.contains("5x") || tier.contains("5x") { return "Max 5x" }
            return "Max"
        }
        return words(plan)
    }

    static func words(_ value: String) -> String {
        value.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
