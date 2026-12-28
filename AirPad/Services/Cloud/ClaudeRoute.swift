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
    /// Fix-up 1 (A4, T's F2) — every model on Anthropic's pricing page (platform.claude.com/docs/en/about-claude/pricing):
    /// USD per million tokens, input / output. Matched by family and version, so a dated ID ("claude-opus-4-1-20250805")
    /// or an alias finds its price. Fix-up 2 (B): read again 2026-12-26, unchanged from 12-22. A model newer than the page
    /// is priced as the nearest older model of its family and marked "≈" (T's ruling 15), unless the user entered its
    /// price in Manage models; a model with no family on the page (the Claude 3 models) has no price: its cost reads as
    /// unknown, never $0.00. Prompt caching isn't used by AirPad.
    static let asOf = "2026-12-26"
    static let asOfDisplay = "26 Dec 2026"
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
    /// Fix-up 2 (B, T's ruling 15) — the price an estimate uses, and how it was found: the user's own entry (Manage
    /// models), the page, or ≈ the nearest older model of the same family (`basis` names it).
    struct Quote: Sendable, Equatable {
        enum Source: Sendable, Equatable { case entered, page, nearestOlder }
        let price: Price
        let source: Source
        var basis: String? = nil
        var approx: Bool { source == .nearestOlder }
    }
    static func quote(for model: String, promptTokens: Int = 0) -> Quote? {
        if let p = entered(model) { return Quote(price: p, source: .entered) }
        guard let v = version(of: model) else {
            // An ID that names a family on the page but no version AirPad can read ("claude-sonnet-preview"): ≈ that
            // family's newest model. The Claude 3 naming ("claude-3-5-sonnet-…") is not on the page and stays unknown.
            let parts = model.lowercased().split(separator: "-").map(String.init)
            guard parts.count >= 2, parts[0] == "claude", Int(parts[1]) == nil,
                  let fam = parts.dropFirst().first(where: { ["fable", "mythos", "opus", "sonnet", "haiku"].contains($0) }),
                  let newest = table.keys.filter({ $0.family == fam }).max(by: { ($0.major, $0.minor) < ($1.major, $1.minor) }),
                  let p = table[newest] else { return nil }
            return Quote(price: p, source: .nearestOlder, basis: displayName(newest))
        }
        func long(_ w: Version, _ p: Price) -> Price {
            w.family == "haiku" && w.major == 5 && w.minor == 5 && promptTokens > haikuLongPromptTokens ? haikuLong : p
        }
        if let p = table[v] { return Quote(price: long(v, p), source: .page) }
        // The nearest older model of the family on the page (a newer one usually costs the same or less, but not always:
        // the user can enter the real price).
        let older = table.keys.filter { $0.family == v.family && ($0.major, $0.minor) < (v.major, v.minor) }
            .max { ($0.major, $0.minor) < ($1.major, $1.minor) }
        guard let o = older, let p = table[o] else { return nil }
        return Quote(price: long(o, p), source: .nearestOlder, basis: displayName(o))
    }
    static func price(for model: String, promptTokens: Int = 0) -> Price? { quote(for: model, promptTokens: promptTokens)?.price }
    /// Whether this model's estimates are ≈ (priced as an older model).
    static func isApprox(_ model: String) -> Bool { quote(for: model)?.approx ?? false }
    /// "≈" before a figure for a model priced as an older one; "" otherwise.
    static func mark(_ model: String) -> String { isApprox(model) ? "≈" : "" }
    /// F20 — a model with no price at all is planned as the dearest model on the page (never as free).
    static var dearest: Price { table.values.max { $0.output < $1.output } ?? Price(input: 15, output: 75) }
    static func displayName(_ v: Version) -> String {
        "Claude \(v.family.prefix(1).uppercased() + v.family.dropFirst()) \(v.major)" + (v.minor == 0 ? "" : ".\(v.minor)")
    }

    /// T's addition to ruling 15 — a price the user enters for one model (in and out per million tokens), in Manage
    /// models on that model's row. Kept on this device (UserDefaults), never in a library file; used without "≈"; can be
    /// cleared. Keyed by family and version, so a dated ID and its alias share it.
    static let enteredKey = "claudeEnteredPrices"
    static func enteredKeyFor(_ model: String) -> String {
        version(of: model).map { "\($0.family)-\($0.major)-\($0.minor)" } ?? model.lowercased()
    }
    static func entered(_ model: String) -> Price? {
        guard let d = UserDefaults.standard.dictionary(forKey: enteredKey) as? [String: [Double]],
              let v = d[enteredKeyFor(model)], v.count == 2, v[0] > 0, v[1] > 0 else { return nil }
        return Price(input: v[0], output: v[1])
    }
    static func setEntered(_ p: Price?, for model: String) {
        var d = (UserDefaults.standard.dictionary(forKey: enteredKey) as? [String: [Double]]) ?? [:]
        d[enteredKeyFor(model)] = p.map { [$0.input, $0.output] }
        UserDefaults.standard.set(d, forKey: enteredKey)
        NotificationCenter.default.post(name: enteredChanged, object: nil)
    }
    static let enteredChanged = Notification.Name("ClaudePrices.enteredChanged")
    /// Step 5 — Anthropic's web search tool: $10 per 1,000 searches on top of tokens (platform.claude.com web search
    /// tool page, read 2026-12-22); a failed search isn't billed.
    static let searchFeeUSD = 0.01

    /// Estimated USD for one answer's usage, or nil when the model has no price on file. Chat remembers (Part B) — tokens
    /// read from the cache are priced at the model's read rate and tokens written to it at 1.25× (Anthropic's pages, read
    /// 2026-12-27); before, both were priced as plain input.
    static func estimate(_ u: AnthropicClient.Usage, model: String) -> Double? {
        let tokensIn = u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens
        guard let p = price(for: model, promptTokens: tokensIn) else { return nil }
        // Review s67 3 — the reply's own figures are the truth (the local minimum table can be wrong for a model: an id it
        // can't parse defaults to 4,096); the minimum applies only to the plan card's estimate.
        let input = Double(u.inputTokens) + Double(u.cacheReadTokens) * cacheReadFactor(model) + Double(u.cacheWriteTokens) * cacheWriteFactor
        return (input * p.input + Double(u.outputTokens) * p.output) / 1_000_000 + Double(u.webSearches ?? 0) * searchFeeUSD
    }

    // MARK: - Prompt caching (chat remembers, Part B; Anthropic's prompt-caching and pricing pages, read 2026-12-27)

    /// A 5-minute cache write costs 1.25× the input price.
    static let cacheWriteFactor = 1.25
    /// How long a cached conversation lasts after its last use (refreshed free on every use).
    static let cacheLifetime: TimeInterval = 300
    /// A cache read: 0.025× on Fable and Mythos 5.2 and 5.1; 0.05× on Opus and Sonnet 5.6 and 5.5; 0.1× on every other model.
    static func cacheReadFactor(_ model: String) -> Double {
        guard let v = version(of: model) else { return 0.1 }
        if ["fable", "mythos"].contains(v.family), v.major == 5, [1, 2].contains(v.minor) { return 0.025 }
        if ["opus", "sonnet"].contains(v.family), v.major == 5, [5, 6].contains(v.minor) { return 0.05 }
        if ["fable", "mythos", "opus", "sonnet", "haiku"].contains(v.family), v.major > 5 || (v.major == 5 && v.minor > 6) { return 0.05 }   // ≈ newer
        return 0.1
    }
    /// The shortest prompt that can be cached (a shorter one is processed uncached, with no error): 512 on the 5.x models
    /// except Sonnet 5 (1,024); 1,024 on Opus 4.8 / 4.1 and Sonnet 4.6; 2,048 on Opus 4.7; 4,096 on Opus 4.6 / 4.5 and Haiku 4.5.
    static func minCacheable(_ model: String) -> Int {
        guard let v = version(of: model) else { return 4_096 }
        switch (v.family, v.major, v.minor) {
        case ("sonnet", 5, 0): return 1_024
        case (_, let M, _) where M >= 5: return 512
        case ("opus", 4, 8), ("opus", 4, 1), ("sonnet", 4, 6): return 1_024
        case ("opus", 4, 7): return 2_048
        default: return 4_096
        }
    }

    static func dollars(_ v: Double) -> String {
        if v == 0 { return "$0.00" }
        if v < 0.01 { return String(format: "$%.4f", v) }
        return String(format: "$%.2f", v)
    }
}

/// Running totals per day (the chat total is summed from the chat's own answers). Kept on this device only.
enum CloudSpend {
    struct Day: Codable, Equatable {
        var answers = 0; var inputTokens = 0; var outputTokens = 0; var dollars = 0.0; var unpriced = 0
        /// Fix-up 2 (B) — answers in `dollars` priced ≈ as an older model.
        var approx = 0
        init() {}
        init(from decoder: Decoder) throws {   // days saved before fix-up 2 have no `approx`
            let c = try decoder.container(keyedBy: CodingKeys.self)
            answers = try c.decodeIfPresent(Int.self, forKey: .answers) ?? 0
            inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
            outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
            dollars = try c.decodeIfPresent(Double.self, forKey: .dollars) ?? 0
            unpriced = try c.decodeIfPresent(Int.self, forKey: .unpriced) ?? 0
            approx = try c.decodeIfPresent(Int.self, forKey: .approx) ?? 0
        }
        static func + (a: Day, b: Day) -> Day {
            var d = Day()
            d.answers = a.answers + b.answers; d.inputTokens = a.inputTokens + b.inputTokens
            d.outputTokens = a.outputTokens + b.outputTokens; d.dollars = a.dollars + b.dollars
            d.unpriced = a.unpriced + b.unpriced; d.approx = a.approx + b.approx
            return d
        }
    }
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
    /// Fix-up 2 (A6) — yesterday's total, and the last 7 days' (today and the six before it), from the same 60 days.
    static func day(offset: Int, now: Date = Date()) -> Day {
        let cal = Calendar.current
        guard let d = cal.date(byAdding: .day, value: -offset, to: now) else { return Day() }
        return all()[dayKey(d)] ?? Day()
    }
    static func lastDays(_ n: Int, now: Date = Date()) -> Day { (0..<n).reduce(Day()) { $0 + day(offset: $1, now: now) } }
    /// Fix-up 1 (A4) — "$0.24 on 10 answers (estimates, prices of 22 Dec 2026)"; answers on a model with no price on file
    /// are named, never counted as $0.00: "$0.22 on 8 answers, and 2 more with no price on file".
    static func todayLine(_ d: Day) -> String { line(d) + " (estimates, prices of \(ClaudePrices.asOfDisplay))" }
    /// "$0.22 on 8 answers, and 2 more with no price on file"; "≈$0.30 on 9 answers, 3 at an estimated price" when some
    /// were priced as an older model (fix-up 2, B).
    static func line(_ d: Day) -> String {
        let priced = d.answers - min(d.unpriced, d.answers)
        var s = "\(d.approx > 0 ? "≈" : "")\(ClaudePrices.dollars(d.dollars)) on \(priced) \(priced == 1 ? "answer" : "answers")"
        if d.approx > 0 { s += ", \(min(d.approx, priced)) at an estimated price" }
        if d.unpriced > 0 { s += ", and \(d.unpriced) more with no price on file" }
        if d.unpriced > 0 && priced == 0 { s = "Cost unknown: \(d.unpriced) \(d.unpriced == 1 ? "answer" : "answers") with no price on file" }
        return s
    }
    static func record(_ u: AnthropicClient.Usage, model: String, countsAnswer: Bool = true) {
        var m = all()
        var day = m[dayKey()] ?? Day()
        if countsAnswer { day.answers += 1 }   // walk-away: a repeated request adds tokens and cost, not an answer
        day.inputTokens += u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens
        day.outputTokens += u.outputTokens
        if let e = ClaudePrices.estimate(u, model: model) {
            day.dollars += e
            if countsAnswer, ClaudePrices.isApprox(model) { day.approx += 1 }   // fix-up 2 (B): counted, marked ≈
        } else if countsAnswer { day.unpriced += 1 }   // review #8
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
    /// Fix-up 2 (B) — `estimateUSD` used the nearest older model's price (≈). Nil on answers saved before.
    var estimateApprox: Bool? = nil
    /// Walk fix d — entries the chat already held that this request carried (its earlier reading). Nil on answers saved before.
    var heldEntries: Int? = nil
}
