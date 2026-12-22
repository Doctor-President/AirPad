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

/// The dated price table every cost estimate comes from (outcome 3). ONE place: change the date when prices change.
/// Source: Anthropic's pricing page, read 2026-12-17 (per million tokens, input / output; Haiku's is the ≤100k-prompt
/// price). Prompt caching isn't used by AirPad, so cache prices aren't listed.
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

enum ClaudePrices {
    static let asOf = "2026-12-17"
    static let asOfDisplay = "17 Dec 2026"
    struct Price: Sendable { let input: Double; let output: Double }   // USD per million tokens
    static let table: [(prefix: String, price: Price)] = [
        ("claude-opus-5-5", Price(input: 4, output: 20)),
        ("claude-sonnet-5-5", Price(input: 2, output: 10)),
        ("claude-haiku-5-5", Price(input: 0.10, output: 0.50)),
        ("claude-fable-5-2", Price(input: 8, output: 40)),
    ]
    /// Step 5 — Anthropic's web search tool: $10 per 1,000 searches on top of tokens (platform.claude.com web search
    /// tool page, read 2026-12-22); a failed search isn't billed.
    static let searchFeeUSD = 0.01
    static func price(for model: String) -> Price? { table.first { model.hasPrefix($0.prefix) }?.price }

    /// Estimated USD for one answer's usage, or nil when the model has no price on file.
    static func estimate(_ u: AnthropicClient.Usage, model: String) -> Double? {
        guard let p = price(for: model) else { return nil }
        let input = Double(u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens)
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
    static func record(_ u: AnthropicClient.Usage, model: String, countsAnswer: Bool = true) {
        var m = all()
        var day = m[dayKey()] ?? Day()
        if countsAnswer { day.answers += 1 }   // walk-away: a repeated request adds tokens and cost, not an answer
        day.inputTokens += u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens
        day.outputTokens += u.outputTokens
        if let e = ClaudePrices.estimate(u, model: model) { day.dollars += e } else { day.unpriced += 1 }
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
}
