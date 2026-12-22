import Foundation
import Observation

/// Cloud keys first cut — Claude in the model menu: the models the user's key can use (listed by the API, never a
/// hard-coded list), the pick, and whether Claude can answer right now.
@MainActor @Observable
final class ClaudeCatalog {
    static let shared = ClaudeCatalog()

    enum State: Equatable { case noKey, loading, ready, failed(String) }
    private(set) var state: State = .noKey
    private(set) var models: [AnthropicClient.Model] = []

    nonisolated static let pickKey = "claudeModelPick"
    nonisolated static let modelsCacheKey = "claudeModelsCache"

    /// The Claude model picked in the menu (persisted). Nil until one is picked.
    nonisolated static var pickedModel: String? {
        get { UserDefaults.standard.string(forKey: pickKey) }
        set { UserDefaults.standard.set(newValue, forKey: pickKey) }
    }

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.modelsCacheKey),
           let cached = try? JSONDecoder().decode([AnthropicClient.Model].self, from: d) { models = cached }
    }

    /// Lists the models for the saved key (call when the menu opens, and after the key changes).
    func refresh() async {
        guard FeatureFlags.cloudProviders, let key = AnthropicClient.apiKey else { state = .noKey; models = []; return }
        if models.isEmpty { state = .loading }
        do {
            let list = try await AnthropicClient.listModels(key: key)
            models = list
            state = .ready
            if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: Self.modelsCacheKey) }
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func name(for id: String) -> String { models.first { $0.id == id }?.displayName ?? Self.fallbackName(id) }

    /// "claude-sonnet-5-5" → "Claude Sonnet 5.5" when the list hasn't named it.
    nonisolated static func fallbackName(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        guard parts.first == "claude", parts.count >= 2 else { return id }
        parts.removeFirst()
        let family = parts.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        let version = parts.dropFirst().filter { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return "Claude \(family)" + (version.isEmpty ? "" : " \(version)")
    }

    /// Claude chosen in the menu: every ask goes to it until another source is picked.
    func use(_ id: String) {
        Self.pickedModel = id
        ModelRouter.chosenRoute = .claude
        HostCatalog.shared.refreshRoute()
    }
}

/// Librarian rebuild (T 12-21, open points 2 and 3) — the hand's one setting and the cost line. "Only above my cost line"
/// shows the plan card only when a turn's estimate passes the line; "Always show me the card" shows it on every Claude turn.
/// The line starts at 5 cents a turn and is the user's to change.
enum ClaudeHand {
    enum Mode: String, CaseIterable, Sendable { case aboveLine, always }
    static let modeKey = "claudeHandMode"
    static let costLineKey = "claudeCostLine"
    static let defaultCostLine = 0.05
    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .aboveLine }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }
    static var costLine: Double {
        get { let v = UserDefaults.standard.double(forKey: costLineKey); return v > 0 ? v : defaultCostLine }
        set { UserDefaults.standard.set(max(0.01, newValue), forKey: costLineKey) }
    }
}

/// The dated price table every cost estimate comes from (outcome 3). ONE place: change the date when prices change.
enum ClaudePrices {
    /// Fix-up 1 (A4, T's F2) — every model on Anthropic's pricing page, read 2026-12-22
    /// (platform.claude.com/docs/en/about-claude/pricing): USD per million tokens, input / output. Matched by family and
    /// version, so a dated ID ("claude-opus-4-1-20250805") or an alias finds its price. A model not on the page (the
    /// Claude 3 models) has no price: its cost reads as unknown, never $0.00. Prompt caching isn't used by AirPad.
    static let asOf = "2026-12-22"
    static let asOfDisplay = "22 Dec 2026"
    struct Price: Sendable, Equatable { let input: Double; let output: Double }   // USD per million tokens
    struct Version: Hashable { let family: String; let major: Int; let minor: Int }
    static let table: [Version: Price] = {
        var t: [Version: Price] = [:]
        func add(_ f: String, _ v: (Int, Int), _ i: Double, _ o: Double) { t[Version(family: f, major: v.0, minor: v.1)] = Price(input: i, output: o) }
        add("fable", (5, 2), 8, 40);   add("fable", (5, 1), 10, 50);  add("fable", (5, 0), 10, 50)
        add("mythos", (5, 2), 8, 40);  add("mythos", (5, 1), 10, 50); add("mythos", (5, 0), 10, 50)
        add("opus", (5, 6), 4, 20);    add("opus", (5, 5), 4, 20);    add("opus", (5, 0), 5, 25)
        for m in [8, 7, 6, 5] { add("opus", (4, m), 5, 25) }
        add("opus", (4, 1), 15, 75);   add("opus", (4, 0), 15, 75)
        add("sonnet", (5, 6), 2, 10);  add("sonnet", (5, 5), 2, 10);  add("sonnet", (5, 0), 2, 10)
        add("sonnet", (4, 6), 3, 15);  add("sonnet", (4, 5), 3, 15);  add("sonnet", (4, 0), 3, 15)
        add("haiku", (5, 5), 0.10, 0.50); add("haiku", (4, 5), 1, 5)
        return t
    }()
    /// Haiku 5.5 is priced higher when the prompt is over 100,000 tokens ($0.50 / $2.50).
    static let haikuLongPromptTokens = 100_000
    static let haikuLong = Price(input: 0.50, output: 2.50)

    /// "claude-opus-4-1-20250805" → opus 4.1; "claude-sonnet-5" → sonnet 5.0; "claude-3-5-sonnet-…" → nil (not on the page).
    static func version(of model: String) -> Version? {
        let parts = model.lowercased().split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude" else { return nil }
        let family = parts[1]
        guard ["fable", "mythos", "opus", "sonnet", "haiku"].contains(family), let major = Int(parts[2]) else { return nil }
        var minor = 0
        if parts.count > 3, parts[3].count <= 2, let m = Int(parts[3]) { minor = m }   // an 8-digit date is not a version
        return Version(family: family, major: major, minor: minor)
    }
    static func price(for model: String, promptTokens: Int = 0) -> Price? {
        guard let v = version(of: model), let p = table[v] else { return nil }
        if v.family == "haiku", v.major == 5, promptTokens > haikuLongPromptTokens { return haikuLong }
        return p
    }
    /// Step 5 — Anthropic's web search tool: $10 per 1,000 searches on top of tokens (platform.claude.com web search
    /// tool page, read 2026-12-22); a failed search isn't billed.
    static let searchFeeUSD = 0.01

    /// Estimated USD for one answer's usage, or nil when the model has no price on file.
    static func estimate(_ u: AnthropicClient.Usage, model: String) -> Double? {
        let tokensIn = u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens
        guard let p = price(for: model, promptTokens: tokensIn) else { return nil }
        let input = Double(tokensIn)
        return (input * p.input + Double(u.outputTokens) * p.output) / 1_000_000 + Double(u.webSearches ?? 0) * searchFeeUSD
    }

    static func dollars(_ v: Double) -> String {
        if v == 0 { return "$0.00" }
        if v < 0.01 { return String(format: "$%.4f", v) }
        return String(format: "$%.2f", v)
    }
}

/// Running totals per day (the chat total is summed from the chat's own answers). Kept on this device only.
enum CloudSpend {
    struct Day: Codable, Equatable { var answers = 0; var inputTokens = 0; var outputTokens = 0; var dollars = 0.0; var unpriced = 0 }
    private static let key = "cloudSpendByDay"
    static func dayKey(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    static func all() -> [String: Day] {
        guard let d = UserDefaults.standard.data(forKey: key), let m = try? JSONDecoder().decode([String: Day].self, from: d) else { return [:] }
        return m
    }
    static func today() -> Day { all()[dayKey()] ?? Day() }
    /// Fix-up 1 (A4) — "$0.24 on 10 answers (estimates, prices of 22 Dec 2026)"; answers on a model with no price on file
    /// are named, never counted as $0.00: "$0.22 on 8 answers, and 2 more with no price on file".
    static func todayLine(_ d: Day) -> String {
        let priced = d.answers - min(d.unpriced, d.answers)
        var s = "\(ClaudePrices.dollars(d.dollars)) on \(priced) \(priced == 1 ? "answer" : "answers")"
        if d.unpriced > 0 { s += ", and \(d.unpriced) more with no price on file" }
        if d.unpriced > 0 && priced == 0 { s = "Cost unknown: \(d.unpriced) \(d.unpriced == 1 ? "answer" : "answers") with no price on file" }
        return s + " (estimates, prices of \(ClaudePrices.asOfDisplay))"
    }
    static func record(_ u: AnthropicClient.Usage, model: String, countsAnswer: Bool = true) {
        var m = all()
        var day = m[dayKey()] ?? Day()
        if countsAnswer { day.answers += 1 }   // walk-away: a repeated request adds tokens and cost, not an answer
        day.inputTokens += u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens
        day.outputTokens += u.outputTokens
        if let e = ClaudePrices.estimate(u, model: model) { day.dollars += e } else if countsAnswer { day.unpriced += 1 }   // review #8
        m[dayKey()] = day
        // Keep 60 days.
        if m.count > 60 { for k in m.keys.sorted().prefix(m.count - 60) { m.removeValue(forKey: k) } }
        if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: key) }
    }
}

/// What a cloud answer records about itself (saved with the chat): the model, the exact usage, the entries it read,
/// and how many earlier turns went with it.
struct CloudAnswerInfo: Codable, Hashable, Sendable {
    var provider: String = "anthropic"
    var model: String
    var usage: AnthropicClient.Usage
    var estimateUSD: Double?
    var priceTableDate: String
    var readEntries: [CloudReadEntry]
    var historyTurns: Int
    var droppedHistoryTurns: Int
    /// Fix-up 1 (B1) — which of `readEntries` went whole (the rest as their one-line summaries). Nil on answers saved
    /// before: read as all whole, so nothing they sent is sent again.
    var readInFull: [String]? = nil
}
