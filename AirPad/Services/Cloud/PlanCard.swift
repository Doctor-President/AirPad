import Foundation

/// Librarian rebuild step 4 (design 1.5 (4); T 12-21, open points 1, 2, 3, 7) — what a turn will cost, worked out on
/// this device before anything is sent. Text: characters ÷ 3.5 (Anthropic's tokenizer isn't on the phone, and asking
/// Anthropic to count would send the text before the user said yes). Pictures: exact (`ModelPicture.claudeTokens`, the
/// API's own formula). The answer: a typical length for the route, so the figure is a range ("about 2¢, up to 4¢").
/// The exact counts come afterwards on the cost line (`CloudAnswerFooter.costLine`).
struct CostEstimate: Equatable, Sendable {
    var textChars: Int
    var textTokens: Int
    var pictureTokens: Int
    var pictures: Int
    var answerTypical: Int
    var answerHigh: Int
    var model: String
    var aboutUSD: Double?
    var upToUSD: Double?
    var inputTokens: Int { textTokens + pictureTokens }

    static let charsPerToken = 3.5
    /// ★ Fix-up 3 (Part 3 item 6) — the one estimate of a Claude text's tokens: the card, the ~150k ceiling on what a chat
    /// carries and the cost line's whole-entry room all count with it (the ceiling and the room counted characters ÷ 4).
    static func tokens(chars: Int) -> Int { Int((Double(chars) / charsPerToken).rounded(.up)) }
    /// Text runs within about ±15 % for English prose; code, tables and other languages run higher.
    static let textError = 0.15
    /// Each message's framing (role, separators), small but counted.
    static let perMessageTokens = 6
    /// A typical answer (design open point 7 set 600 Library / 400 General). Fix-up 1 (A6, T's F10): Claude's answers on
    /// T's check ran 811–1,473 tokens out (four answers, mean ~1,130), and an output token costs five input tokens, so
    /// three answers of three cost more than "about". Claude's typical answer is now 1,100 either way; "up to" is twice that.
    static func typicalAnswer(library: Bool) -> Int { 1_100 }
    static let highAnswerFactor = 2

    static func of(system: String, messages: [String], pictures: [ModelPicture], model: String,
                   typicalAnswer: Int, maxTokens: Int) -> CostEstimate {
        let chars = system.count + messages.reduce(0) { $0 + $1.count }
        let text = tokens(chars: chars) + perMessageTokens * (messages.count + 1)
        let pics = pictures.reduce(0) { $0 + $1.claudeTokens }
        let high = max(typicalAnswer, min(maxTokens, typicalAnswer * highAnswerFactor))
        var e = CostEstimate(textChars: chars, textTokens: text, pictureTokens: pics, pictures: pictures.count,
                             answerTypical: typicalAnswer, answerHigh: high, model: model)
        if let p = ClaudePrices.price(for: model, promptTokens: text + pics) {
            e.aboutUSD = (Double(text + pics) * p.input + Double(typicalAnswer) * p.output) / 1_000_000
            e.upToUSD = ((Double(text) * (1 + textError)).rounded(.up) * p.input + Double(pics) * p.input + Double(high) * p.output) / 1_000_000
        }
        return e
    }

    /// From the sealed request itself: what will really go (system, history, this turn, pictures, attached PDFs).
    static func of(_ sealed: SealedCloudRequest, typicalAnswer: Int) -> CostEstimate {
        of(system: sealed.draft.system + (sealed.draft.carries ? toolsText(sealed.draft.tools) : ""),
           messages: sealed.draft.messages.map(\.content), pictures: sealed.draft.allPictures,
           model: sealed.draft.model, typicalAnswer: typicalAnswer, maxTokens: sealed.draft.maxTokens)
            .withDocuments(sealed.draft.allDocuments)
    }
    /// The tool list as the request sends it (counted as input).
    static func toolsText(_ t: ClaudeToolSet) -> String {
        guard let w = t.wire, let d = try? JSONSerialization.data(withJSONObject: w, options: [.sortedKeys]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    /// Chat remembers — the carried front of a request (tools, opening, every message but the last), in tokens.
    static func carriedTokens(_ sealed: SealedCloudRequest) -> Int {
        let msgs = sealed.draft.messages.dropLast()
        let chars = sealed.draft.system.count + toolsText(sealed.draft.tools).count + msgs.reduce(0) { $0 + $1.content.count }
        let pics = msgs.flatMap(\.pictures).reduce(0) { $0 + $1.claudeTokens }
        let pages = msgs.flatMap(\.documents).reduce(0) { $0 + max(1, $1.pageCount ?? 1) }
        return Int((Double(chars) / charsPerToken).rounded(.up)) + perMessageTokens * msgs.count + pics + pages * ModelDocument.tokensPerPageTypical
    }

    /// Step 6 — attached PDFs: ~3,000 tokens a page ("about"), up to ~4,500 ("up to"), as Anthropic's PDF guide gives it.
    var documentPages: Int?
    func withDocuments(_ docs: [ModelDocument]) -> CostEstimate {
        guard !docs.isEmpty else { return self }
        var e = self
        let pages = docs.reduce(0) { $0 + max(1, $1.pageCount ?? 1) }
        e.documentPages = pages
        e.textTokens += pages * ModelDocument.tokensPerPageTypical
        guard let p = ClaudePrices.price(for: model), let a = aboutUSD, let u = upToUSD else { return e }
        e.aboutUSD = a + Double(pages * ModelDocument.tokensPerPageTypical) * p.input / 1_000_000
        e.upToUSD = u + Double(pages * ModelDocument.tokensPerPageHigh) * p.input / 1_000_000
        return e
    }

    /// Step 5 — how many searches the estimate counts ("about": one when the question looks like one Claude would search,
    /// else none; "up to": the most the turn allows). Nil on a turn without the search tool.
    var searchesTypical: Int?
    var searchesMax: Int?
    /// Anthropic's search: about 7,000 tokens of results a search (they count as input; fix-up 1: T's 8-result search
    /// came to 10,095 tokens in with the question) plus 1¢. The user's key: the ~3,000-token packet AirPad hands back,
    /// and one more request a step (each sends the turn so far again).
    static let anthropicResultTokens = 7_000
    /// Fix-up 1 (A6) — "up to" counts two searches: the most T's check saw in a turn (the turn may allow more; a third is
    /// rare, and counting every allowed one made the range useless: "about 1¢, up to 11¢").
    static let searchesUpTo = 2
    static let ownKeyResultTokens = WebEvidence.claudeTokens
    static let toolCallTokens = 60

    func withSearch(_ runner: ClaudeSearch.Runner, likely: Bool) -> CostEstimate {
        var e = self
        // Fix-up 1 (A6) — a turn with the search tool counts one search in "about" (on T's check Claude searched or fetched
        // on every web question, `likely` or not) and two in "up to".
        _ = likely
        let typical = 1
        let most = Self.searchesUpTo
        e.searchesTypical = typical
        e.searchesMax = most
        guard let p = ClaudePrices.price(for: model), let a = aboutUSD, let u = upToUSD else { return e }
        func extra(_ n: Int, inflate: Double) -> Double {
            guard n > 0 else { return 0 }
            switch runner {
            case .anthropic:
                return Double(n * Self.anthropicResultTokens) * inflate * p.input / 1_000_000 + Double(n) * ClaudePrices.searchFeeUSD
            case .ownKey:
                // n steps: each resends the input so far, which grows by a packet a step.
                let resent = Double(n) * Double(inputTokens) * inflate + Double(Self.ownKeyResultTokens * n * (n + 1) / 2)
                return (resent * p.input + Double(n * Self.toolCallTokens) * p.output) / 1_000_000
            }
        }
        e.aboutUSD = a + extra(typical, inflate: 1)
        e.upToUSD = u + extra(most, inflate: 1 + Self.textError)
        return e
    }

    // MARK: - Chat remembers (Part B) — the estimate knows the cache

    /// Tokens of the request that are the chat carried from before (tools, opening, earlier messages), and whether they
    /// would be read from the cache: the chat's last request was under 5 minutes ago and the front is long enough to be
    /// cached on this model. A chat too short to cache is never shown or priced as cached.
    var carriedTokens = 0
    var cachedTokens = 0       // of `carriedTokens`, read from the cache
    var cacheWarm = false

    /// Reprices the input knowing the cache: the carried front at the read price when warm (else written, at 1.25×), the
    /// new part written at 1.25× (the automatic mark writes it for the next question). Under the model's minimum nothing
    /// is cached: plain input throughout.
    func withCache(carriedTokens carried: Int, warm: Bool) -> CostEstimate {
        var e = self
        e.carriedTokens = min(carried, inputTokens)
        guard let p = ClaudePrices.price(for: model, promptTokens: inputTokens), let a = aboutUSD, let u = upToUSD else { return e }
        guard inputTokens >= ClaudePrices.minCacheable(model) else { return e }
        let read = ClaudePrices.cacheReadFactor(model), write = ClaudePrices.cacheWriteFactor
        e.cacheWarm = warm && e.carriedTokens >= ClaudePrices.minCacheable(model)
        e.cachedTokens = e.cacheWarm ? e.carriedTokens : 0
        let fresh = Double(inputTokens - e.cachedTokens)
        // The plain-input figure in `aboutUSD` / `upToUSD` is replaced by the cached one.
        let plain = Double(inputTokens) * p.input / 1_000_000
        let cached = (Double(e.cachedTokens) * read + fresh * write) * p.input / 1_000_000
        e.aboutUSD = a - plain + cached
        e.upToUSD = u - plain * (1 + Self.textError) + cached * (1 + Self.textError)
        return e
    }
    /// "6,500 cached · 1,120 new" (nil when nothing is cached). Walk fix c — was "… from this chat (cached) …".
    var cacheLine: String? {
        guard cachedTokens > 0, inputTokens >= ClaudePrices.minCacheable(model) else { return nil }
        let nf = NumberFormatter(); nf.numberStyle = .decimal
        func n(_ v: Int) -> String { nf.string(from: NSNumber(value: v)) ?? "\(v)" }
        return "\(n(cachedTokens)) cached · \(n(max(0, inputTokens - cachedTokens))) new"
    }

    /// "less than 1¢", "3¢", "$1.20".
    static func money(_ usd: Double) -> String {
        if usd < 0.005 { return "less than 1¢" }
        if usd < 0.995 { return "\(max(1, Int((usd * 100).rounded())))¢" }
        return String(format: "$%.2f", usd)
    }

    /// "about 2¢, up to 4¢" (nil when the model has no price on file).
    var line: String? {
        guard let a = aboutUSD, let u = upToUSD else { return nil }
        // Fix-up 2 (B) — a model priced as an older one: "about ≈2¢, up to ≈4¢".
        let x = ClaudePrices.mark(model)
        let am = x + Self.money(a), um = x + Self.money(u)
        return am == um ? "about \(am)" : "about \(am), up to \(um)"
    }
}

/// The plan card: one card before a turn is sent (design 1.5 (4)). On Claude it shows according to the hand's setting
/// (`ClaudeHand`): every turn ("Always show me the card") or only when the estimate's "about" figure is over the cost line
/// (the default). On a local model it shows only when a dated question's entries didn't all fit, to offer
/// "Read them all (about N min)" (T 12-21, open point 1: offered, never the default).
struct PlanCard: Identifiable, Equatable {
    enum Choice: String, Sendable { case send, readAll, cancel, withoutLibrary }
    let id = UUID()
    var cloud: Bool
    var modelName: String
    /// "23 entries · June · about 3¢, up to 5¢"
    var headline: String
    /// Why the card is showing ("Above your cost line of 5¢").
    var why: String?
    /// What the turn reads, as the scope note says it ("23 entries from June 2026: 5 read in full, 18 from …").
    var scope: String?
    var estimate: CostEstimate?
    /// "See the list": the entries whose words go with this turn, and the pictures.
    var entries: [CloudReadEntry]
    var pictures: Int
    /// Local models only: "Read them all (about N min)".
    var readAllMinutes: Int?
    /// Fix-up 1 (B1, T 12-22 "Yes, agreed") — Claude: "Ask without them": the question goes with the chat so far and
    /// nothing new from the library.
    var offersWithout = false
    static let withoutLabel = "Ask without them"
    /// Chat remembers (Parts B, D) — the card's own words for its buttons when they differ from Send / Ask without them /
    /// Cancel: coming back to a chat after a pause ("Bring back what this chat read · about N¢" / "Continue without
    /// them"), and the card part-way through an answer ("Read them" / "Answer with what it has" / "Stop"). Drafts, T's.
    var sendLabel: String? = nil
    var withoutLabelText: String? = nil
    var cancelLabel: String? = nil
    static let bringBackPrefix = "Bring back what this chat read"
    static let continueWithout = "Continue without them"

    static func == (a: PlanCard, b: PlanCard) -> Bool { a.id == b.id }

    /// Claude: whether the hand's setting shows the card for this estimate. A model with no price on file always shows
    /// it (the cost can't be compared with the line).
    static func showsForClaude(_ e: CostEstimate, mode: ClaudeHand.Mode = ClaudeHand.mode, line: Double = ClaudeHand.costLine) -> Bool {
        if mode == .always { return true }
        guard let about = e.aboutUSD else { return true }
        return about > line
    }

    static func why(_ e: CostEstimate, mode: ClaudeHand.Mode = ClaudeHand.mode, line: Double = ClaudeHand.costLine) -> String {
        if mode == .always { return "You asked to see the card before every request." }
        if e.aboutUSD == nil { return "No price on file for \(e.model), so the cost can't be checked against your line." }
        let searching = (e.searchesTypical ?? 0) > 0 ? " (counting one web search)" : ""
        // Fix-up 2 (B) — say whose price the ≈ figure is.
        let approx = ClaudePrices.quote(for: e.model).flatMap { $0.approx ? $0.basis : nil }
            .map { " ≈: no price on file for this model yet, so it's priced as \($0); you can enter its price in Manage models." } ?? ""
        return "Above your cost line of \(CostEstimate.money(line)) a turn\(searching).\(approx)"
    }

    /// "23 entries · June · about 3¢, up to 5¢" / "4 entries · 2 pictures · about 1¢" / "This chat · less than 1¢".
    static func headline(entries: Int, range: String?, rangeTotal: Int?, pictures: Int, cost: String?, filePages: Int? = nil) -> String {
        var parts: [String] = []
        let n = rangeTotal ?? entries
        if n > 0 { parts.append("\(n) \(n == 1 ? "entry" : "entries")") }
        if let range { parts.append(range) }
        if pictures > 0 { parts.append("\(pictures) \(pictures == 1 ? "picture" : "pictures")") }
        if let filePages { parts.append("a file of \(filePages) \(filePages == 1 ? "page" : "pages")") }
        if parts.isEmpty { parts.append("Your question and this chat") }
        if let cost { parts.append(cost) }
        return parts.joined(separator: " · ")
    }

    /// Harness runs answer the card themselves (`-PlanCardAuto send|cancel|readAll`; the bench, the gauntlet and the
    /// cloud self-tests send), so a gate measures the same request it always did. Nil = a person answers.
    static var autoChoice: Choice? {
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "PlanCardAuto"), let c = Choice(rawValue: s) { return c }
        let a = ProcessInfo.processInfo.arguments
        if a.contains("-LibrarianBench") || a.contains("-LibrarianGauntlet") || a.contains("-CloudKeysSelfTest") || a.contains("-VisionSelfTest") { return .send }
        #endif
        return nil
    }
}

/// What the Librarian hands `ChatSession.send` for the card: the dated span (if any) and, on a local model whose
/// dated question didn't fit, the way to read every entry in rounds.
struct PlanContext {
    var rangeLabel: String?
    var rangeTotal: Int?
    var readAll: ReadAllPlan?
    /// Fix-up 1 (B1) — the entries this turn reads whole (kept with a Claude answer, so a follow-up doesn't send them again).
    var fullReadIDs: [String] = []
}

/// "Read them all (about N min)" (design open point 1, the pilot's way (d)): every in-range entry read whole, in rounds
/// that fit the model, each round writing notes that bear on the question; the answer is then written from the notes.
struct ReadAllPlan {
    var entries: Int
    var rounds: Int
    var minutes: Int
    /// Runs the rounds; `progress(round, of)` before each. Returns the turn's new packet (the notes, then the question).
    var run: @MainActor (_ progress: @escaping @MainActor (Int, Int) -> Void) async throws -> String

    /// The wait, from this device's measured prefill speed: each round's text, plus ~600 tokens of notes written at
    /// about a sixth of the prefill rate, plus the answer. Rounded up to whole minutes.
    static func minutes(totalChars: Int, rounds: Int, prefillTokensPerSecond tps: Double) -> Int {
        let decode = max(8, tps / 6)
        let seconds = Double(totalChars) / 3 / tps + Double(rounds + 1) * 600 / decode
        return max(1, Int((seconds / 60).rounded(.up)))
    }
}
