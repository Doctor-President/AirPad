import Foundation
import Observation

// MARK: - The search switch (per model): who makes the first web search

/// The search switch (T, 12-28) — on a web turn to one of the user's own tool-capable models (his server, `.ollama`; his
/// Mac, `.host`), who makes the first web search:
///   • `.model` — the model writes its own: AirPad runs no search before the model answers and applies none of its word
///     rules (no app search, no "use the web tool" nudge, no app-written query, no "can't search" pre-empt); the model
///     has the web tools and the chat and decides. An explicit "Search the web for …" (`ExplicitSearch`) still goes
///     the app's way, as today.
///   • `.app` — AirPad runs it: today's path, unchanged.
/// A DEVICE setting (UserDefaults, keyed by route + model id; nothing in any library file). Only an explicit choice is
/// stored; the default is computed each time from the model's size (`SearchWriterRule.defaultWriter`), never written,
/// so a default can never overwrite a choice.
enum SearchWriter: String, CaseIterable, Sendable {
    case model, app

    /// The two options as the Manage models row shows them (DRAFT wording, T's to art-direct).
    var optionLabel: String { self == .model ? "The model writes its own" : "AirPad runs it" }
    /// The row's label (DRAFT).
    static let rowLabel = "First web search"

    /// Where the model runs (part of the stored key).
    enum Route: String, Sendable { case server, mac }
}

/// Who wrote a web search's words, persisted with the search row (`ChatSession.ToolActivity.wordsBy`; an optional field, so
/// chats saved before it decode with none and show nothing).
enum SearchWordsBy: String, Codable, Hashable, Sendable {
    case app, model
    /// Shown beside the search's words under the answer (DRAFT wording).
    var label: String { self == .app ? "Words by AirPad" : "Words by the model" }
}

/// The pure rules: a model's size in billions of parameters and the default that follows from it.
///
/// Size, in order: the size the server reports (Ollama `/api/tags` `details.parameter_size`, e.g. "27.8B"; LM Studio's
/// `params_string` where it gives one — read from the listing AirPad already fetches, no new request), else the model
/// name (its tag, then its display name).
///
/// From a name:
///   • a plain size token: "27b", "1.7b", "360m" (→ 0.36);
///   • mixture of experts, `NxMb` ("mixtral:8x7b"): N × M (56). `XbAyb` ("qwen3:30b-a3b", "qwen3:235b-a22b"): the total X;
///     the `a…b` (active) token is not a size. CC's call, consistent with T's ruling for `BrainStrength` (2d · outcome 3:
///     35B-A3B counts as 35): what decides whether a model can be trusted to word its own search is mostly its total
///     capacity (knowledge, instruction following); the active size sets speed. Fix-up 3 · 1.8: the size stays the total,
///     but the DEFAULT for any mixture of experts is now AirPad's (`isMixture`, T's ruling), so the total no longer decides it.
///   • an expert count `NNe` ("llama4:17b-scout-16e"): the size beside it is the active one and the total can't be
///     read → unknown (s68 review);
///   • a Hugging Face path ("hf.co/owner/Repo-8B-GGUF") is read from its last part only, as `BrainStrength` does;
///   • no size token, or two different sizes ("foo-7b-13b") → unknown.
/// A reported size wins over the name. Tag before display name: a tag that is contradictory is unknown (the display name
/// is not consulted), a tag with no size falls back to the display name.
///
/// Default: the model writes its own at 27B and up; AirPad runs it at 9B and under, between those, and when the size
/// can't be read. The size is compared in whole billions (rounded to nearest): a server's "26.9B" for a "27b" model is a
/// 27B model, "9.4B" a 9B one.
/// Fix-up 3 · 1.8 (T 12-29 ~23:07, "A") — a mixture of experts (`isMixture`) defaults to AirPad runs it whatever its total:
/// his 35B-in-all, ~3B-active model did not search on a question about a living public figure with the model writing its
/// own, and went "Much better" with AirPad running it. The size reading below is unchanged (it still counts the total).
enum SearchWriterRule {
    static let modelWritesFromB: Double = 27
    static let appRunsUpToB: Double = 9

    static func defaultWriter(sizeB: Double?, moe: Bool = false) -> SearchWriter {
        if moe { return .app }                      // 1.8 — a mixture of experts: AirPad runs it
        guard let b = sizeB else { return .app }   // unknown → AirPad runs it
        let n = b.rounded()
        if n >= modelWritesFromB { return .model }
        return .app   // ≤ 9B, and between 9B and 27B
    }

    /// The model's size in billions (nil = unknown). `reported`: the server's own figure, when it gives one.
    static func sizeB(reported: String?, tag: String, display: String = "") -> Double? {
        if let r = reported, let v = reportedSize(r) { return v }
        switch nameSize(tag) {
        case .size(let v): return v
        case .contradictory: return nil
        case .none: break
        }
        if case .size(let v) = nameSize(display) { return v }
        return nil
    }

    /// "27.8B" → 27.8, "8.0B" → 8, "360M" → 0.36, "1.2T" → 1200; anything else → nil.
    static func reportedSize(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard let m = t.range(of: #"^\d+(\.\d+)?\s*[kmbt]$"#, options: .regularExpression), m == t.startIndex..<t.endIndex,
              let unit = t.last, let v = Double(t.dropLast().trimmingCharacters(in: .whitespaces)) else { return nil }
        switch unit {
        case "k": return v / 1_000_000
        case "m": return v / 1_000
        case "b": return v
        default: return v * 1_000
        }
    }

    enum NameSize: Equatable { case none, size(Double), contradictory }

    /// The size a model name gives (see the type's notes).
    static func nameSize(_ name: String) -> NameSize {
        var t = name.lowercased()
        // As `BrainStrength.billions`: a Hugging Face path's owner and repo folders are not the model's name.
        if t.hasPrefix("hf.co/") { t = String(t.split(separator: "/").last ?? Substring(t)) }
        let tokens = t.split { !($0.isLetter || $0.isNumber || $0 == ".") }.map(String.init)
        // s68 review — `NNe` (an expert count: "llama4:17b-scout-16e", "Llama-4-Scout-17B-16E") marks the plain size
        // beside it as the ACTIVE size (Scout: 17B active, 109B total), and the total can't be read from the name
        // (17 × 16 isn't it), so the name gives no size: unknown. A size the server reports still wins.
        if tokens.contains(where: { $0.range(of: #"^\d+e$"#, options: .regularExpression) != nil }) { return .none }
        var found: [Double] = []
        for tok in tokens {
            if let v = plain(tok) { found.append(v); continue }
            if let r = tok.range(of: #"^\d+x\d+(\.\d+)?[bm]$"#, options: .regularExpression), r == tok.startIndex..<tok.endIndex {
                let parts = tok.split(separator: "x")
                if parts.count == 2, let n = Double(parts[0]), let m = plain(String(parts[1])) { found.append(n * m) }
            }
            // "a3b" (active experts), "e4b" (effective), versions ("qwen3.5"), quantisations: not a size.
        }
        guard let first = found.first else { return .none }
        return found.allSatisfy({ abs($0 - first) < 0.0001 }) ? .size(first) : .contradictory
    }

    /// 1.8 — whether a model is a mixture of experts: the server says so (`reported`: Ollama `/api/show` an expert count
    /// above one or an architecture named "…moe…"; LM Studio its architecture), else its tag or display name shows it:
    /// an active size beside the total (`35b-a3b`, `30B-A3B`, a bare `a3b`), an `NxM` size (`8x7b`), an expert count
    /// (`16e`, `128e`) or the word `moe`. Either one is enough. A name that shows none, on a server that says nothing, reads
    /// as dense (so a mixture whose name hides it, as `gpt-oss:120b`, goes by its size).
    static func isMixture(reported: Bool?, tag: String, display: String = "") -> Bool {
        if reported == true { return true }
        return nameShowsMixture(tag) || nameShowsMixture(display)
    }
    static func nameShowsMixture(_ name: String) -> Bool {
        var t = name.lowercased()
        if t.hasPrefix("hf.co/") { t = String(t.split(separator: "/").last ?? Substring(t)) }
        let tokens = t.split { !($0.isLetter || $0.isNumber || $0 == ".") }.map(String.init)
        return tokens.contains { tok in
            tok == "moe"
                || tok.range(of: #"^a\d+(\.\d+)?b$"#, options: .regularExpression) != nil      // active size: a3b, a22b
                || tok.range(of: #"^\d+x\d+(\.\d+)?[bm]$"#, options: .regularExpression) != nil  // 8x7b
                || tok.range(of: #"^\d+e$"#, options: .regularExpression) != nil                 // 16e, 128e
        }
    }

    private static func plain(_ tok: String) -> Double? {
        guard let r = tok.range(of: #"^\d+(\.\d+)?[bm]$"#, options: .regularExpression), r == tok.startIndex..<tok.endIndex,
              let v = Double(tok.dropLast()) else { return nil }
        return tok.hasSuffix("m") ? v / 1000 : v
    }
}

/// The stored choices (device only) and the effective setting for a model.
@MainActor @Observable
final class SearchWriterStore {
    static let shared = SearchWriterStore()
    /// `[ "<route>|<model id>": "model" | "app" ]` — only choices the user made.
    static let storageKey = "airpadSearchWriter"

    private(set) var choices: [String: String]
    private init() { choices = (UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: String]) ?? [:] }

    static func key(_ route: SearchWriter.Route, _ model: String) -> String { route.rawValue + "|" + model }

    func chosen(route: SearchWriter.Route, model: String) -> SearchWriter? {
        choices[Self.key(route, model)].flatMap(SearchWriter.init(rawValue:))
    }
    /// The user's tap: stored as his choice (even when it equals today's default, so a later default can't move it).
    func choose(_ w: SearchWriter, route: SearchWriter.Route, model: String) {
        choices[Self.key(route, model)] = w.rawValue
        UserDefaults.standard.set(choices, forKey: Self.storageKey)
    }
    /// Forget the choice (the default applies again). Self-tests only today.
    func clear(route: SearchWriter.Route, model: String) {
        choices[Self.key(route, model)] = nil
        UserDefaults.standard.set(choices, forKey: Self.storageKey)
    }

    /// The setting in force: DEBUG `-SearchWriterForce model|app` (tests), else his choice, else the default by size (a
    /// mixture of experts: AirPad runs it, 1.8).
    func effective(route: SearchWriter.Route, model: String, sizeB: Double?, moe: Bool = false) -> SearchWriter {
        #if DEBUG
        if let f = UserDefaults.standard.string(forKey: "SearchWriterForce").flatMap(SearchWriter.init(rawValue:)) { return f }
        #endif
        return chosen(route: route, model: model) ?? SearchWriterRule.defaultWriter(sizeB: sizeB, moe: moe)
    }

    /// One catalog row's setting (Manage models).
    func effective(_ m: CatalogModel, route: SearchWriter.Route) -> SearchWriter {
        effective(route: route, model: m.tag, sizeB: SearchWriterRule.sizeB(reported: m.parameterSize, tag: m.tag, display: m.display),
                  moe: SearchWriterRule.isMixture(reported: m.mixtureOfExperts, tag: m.tag, display: m.display))
    }

    /// The model a web turn on `provider` will name, resolved the way the request names it (s68 review): the server's
    /// FRESH listing through `CustomServer.chatTarget` (the call `sendWithTools` made itself before; the turn now hands it
    /// `wireModel`, so the switch and the request can't disagree), the Mac's `ModelRouter.searchTurnHostModel` (the call
    /// each search step makes). It was the server's last cached listing and the Mac's cached catalog: with no pick,
    /// `chatModel` prefers whichever model is LOADED, and Ollama unloads after its keep-alive, so the cache could name a
    /// 27B while a 9B answered, or the reverse.
    /// The stored key has no endpoint: the same model id on two servers shares one setting (left as is).
    struct Answering: Equatable {
        let route: SearchWriter.Route; let model: String; let sizeB: Double?
        /// 1.8 — the model is a mixture of experts (its name or the server says so).
        var moe: Bool = false
        /// The id the request puts on the wire (server: LM Studio's loaded instance, else `model`); nil on the Mac, where
        /// each step resolves it by the same function.
        var wireModel: String? = nil
    }
    #if DEBUG
    /// `-SearchWriterSelfTest` — the model a scripted turn answers with.
    var debugAnswering: Answering?
    #endif
    func answering(_ provider: ModelRouter.Provider) async -> Answering? {
        #if DEBUG
        if let d = debugAnswering { return d }
        #endif
        switch provider {
        case .ollama(let endpoint):
            // `DebugEndpointModel` (DEBUG) is applied inside `chatTarget`, as for the request.
            guard let t = try? await CustomServer.chatTarget(endpoint: endpoint) else { return nil }
            let id = t.listedID.isEmpty ? t.model : t.listedID
            let row = HostCatalog.server.models.first { $0.tag == id }
            return Answering(route: .server, model: id,
                             sizeB: SearchWriterRule.sizeB(reported: t.parameterSize ?? row?.parameterSize, tag: id, display: row?.display ?? ""),
                             moe: SearchWriterRule.isMixture(reported: t.mixtureOfExperts ?? row?.mixtureOfExperts, tag: id, display: row?.display ?? ""),
                             wireModel: t.model)
        case .host(let pairing):
            guard let tag = try? await ModelRouter.searchTurnHostModel(pairing: pairing) else { return nil }
            let row = HostCatalog.shared.models.first { $0.tag == tag }
            return Answering(route: .mac, model: tag, sizeB: SearchWriterRule.sizeB(reported: row?.parameterSize, tag: tag, display: row?.display ?? ""),
                             moe: SearchWriterRule.isMixture(reported: row?.mixtureOfExperts, tag: tag, display: row?.display ?? ""))
        default:
            return nil
        }
    }

    /// Whether THIS web turn is the model's to search: the answering model's setting is "the model writes its own" and the
    /// question is not an explicit search request. Unknown model → AirPad runs it (the default for an unknown size).
    func modelWritesSearch(query: String, answering a: Answering?) -> Bool {
        guard let a else { return false }
        return effective(route: a.route, model: a.model, sizeB: a.sizeB, moe: a.moe) == .model && !ExplicitSearch.matches(query)
    }
    func modelWritesSearch(query: String, provider: ModelRouter.Provider) async -> Bool {
        modelWritesSearch(query: query, answering: await answering(provider))
    }
}

/// An explicit request to search ("Search the web for …", "search for …", "look up …"): with "the model writes its own"
/// it still goes the app's way (today's forced search). There was no narrower detector than `looksLikeSearchIntent`
/// (which fires on any "latest", "today", "price" …), so this is the narrowest rule: the message STARTS with the command
/// (after "hey/ok/so/please" or "can/could/would/will you"), and something follows it. "Can you search the web?" (a
/// question about the Librarian; `LibrarianSelfQuestion` answers it first) and "Search my notes for …" are not it.
/// Known false positive: "Look up at the sky and …" (cheap: the app searches, as today).
enum ExplicitSearch {
    static let pattern = #"^\s*(?:(?:hey|ok|okay|so|now|then|also|and|please),?\s+)*(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?)?(?:please\s+)?(?:search\s+(?:the\s+)?(?:web|internet|net|online)(?:\s+for)?|search\s+for|look\s+up|do\s+an?\s+(?:web\s+|online\s+)?search\s+(?:for|on|about)|web\s+search(?:\s+for)?)\s*[:,\-]?\s+\S"#
    static func matches(_ q: String) -> Bool {
        q.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

#if DEBUG
/// `-SearchWriterSelfTest` (run with `-WebSearchMock YES`): the size table, the defaults, a choice that sticks, the
/// explicit-search rule, and the REAL web turn (`LibrarianState.webOrPlainTurn` → `ChatSession.sendWithTools`) on a
/// scripted tool-calling server model (no network): with "the model writes its own", nothing is searched before the model
/// answers, the model's words go through the Private check (a Private title is not sent; clean words are), and the
/// search row says who wrote the words.
@MainActor
enum SearchWriterSelfTest {
    /// (name, reported, expected size in B — nil = unknown, expected default)
    static let sizeTable: [(String, String?, Double?, SearchWriter)] = [
        ("qwen3.5:27b", nil, 27, .model),
        ("qwen3.5:27b", "27.8B", 27.8, .model),
        ("qwen3.5:27b", "26.9B", 26.9, .model),          // whole billions: a 27B model
        ("gemma3-27b-it", nil, 27, .model),
        ("gemma3:27b-it-qat", nil, 27, .model),
        ("qwen3:32b", nil, 32, .model),
        ("llama3.3:70b", nil, 70, .model),
        ("gpt-oss:120b", nil, 120, .model),
        ("llama3.1:8b", nil, 8, .app),
        ("llama3.1:8b-instruct-q4_K_M", nil, 8, .app),
        ("qwen3:1.7b", nil, 1.7, .app),
        ("qwen3.5:9b", nil, 9, .app),
        ("qwen3.5:9b", "9.4B", 9.4, .app),
        ("smollm2:360m", nil, 0.36, .app),
        ("hf.co/unsloth/Qwen3-8B-GGUF:Q4_K_M", nil, 8, .app),
        ("gemma3:12b", nil, 12, .app),                   // between → AirPad runs it
        ("gpt-oss:20b", nil, 20, .app),
        ("mistral-small:24b", nil, 24, .app),
        // mixture of experts — the size is still the total; fix-up 3 · 1.8 (T 12-29 ~23:07): AirPad runs the first
        // search for every one of them (s68 had counted the total, 27B and up writing their own)
        ("qwen3:30b-a3b", nil, 30, .app),
        ("qwen3:30b-a3b", "30.5B", 30.5, .app),
        ("qwen3.5:35b-a3b", nil, 35, .app),              // CC's 35B-A3B; T's usual model is the same shape
        ("qwen3:235b-a22b", nil, 235, .app),
        ("Qwen3.6-35B-A3B", nil, 35, .app),
        ("Qwen3-Coder-30B-A3B-Instruct", nil, 30, .app),
        ("mixtral:8x7b", nil, 56, .app),
        ("mixtral:8x7b", "46.7B", 46.7, .app),           // the server's own figure wins the size; still a mixture
        ("mixtral 8x22b", nil, 176, .app),
        ("phi3.5-moe:42b", nil, 42, .app),               // the word "moe"
        // s68 review — an expert count: the name's size is the active one, so unknown; the server's figure wins.
        ("llama4:17b-scout-16e", nil, nil, .app),
        ("Llama-4-Scout-17B-16E", nil, nil, .app),
        ("llama4:17b-scout-16e", "108.6B", 108.6, .app), // was the model's (108.6B); 1.8: an expert count → AirPad
        ("llama4:400b-maverick-128e", nil, nil, .app),     // an expert count: the name's size is unknown (s68)
        // 1.8 — dense rows either side stay as they were (controls): 27B and up the model's, 9B and under AirPad's
        ("qwen3.5:27b-q4_K_M", nil, 27, .model),
        ("deepseek-r1:70b", nil, 70, .model),
        ("gpt-oss:120b", "116.8B", 116.8, .model),       // a mixture whose name hides it, server silent: by its size
        ("qwen3.5:9b", "9.7B", 9.7, .app),
        ("hf.co/lab-70b/Qwen3-8B-GGUF:Q4_K_M", nil, 8, .app),   // the owner folder is not the model
        // unknown → AirPad runs it
        ("phi4:latest", nil, nil, .app),
        ("my-model", nil, nil, .app),
        ("gemma3n:e4b", nil, nil, .app),
        ("foo-7b-13b", nil, nil, .app),                  // contradictory
        ("phi4:latest", "14.7B", 14.7, .app),
        ("phi4:latest", "nonsense", nil, .app),
    ]

    static func run(store: CorpusStore) async -> String {
        var rows: [(String, Bool, String)] = []
        func row(_ n: String, _ ok: Bool, _ d: String = "") { rows.append((n, ok, d)) }

        // 1. Size and default (pure).
        var bad: [String] = []
        for (name, reported, want, writer) in sizeTable {
            let got = SearchWriterRule.sizeB(reported: reported, tag: name)
            let moe = SearchWriterRule.isMixture(reported: nil, tag: name)
            let same = (got == nil && want == nil) || (got != nil && want != nil && abs(got! - want!) < 0.001)
            if !same || SearchWriterRule.defaultWriter(sizeB: got, moe: moe) != writer {
                bad.append("\(name) [\(reported ?? "-")] → \(got.map { "\($0)" } ?? "nil") \(SearchWriterRule.defaultWriter(sizeB: got, moe: moe))")
            }
        }
        row("size-table-\(sizeTable.count)-rows", bad.isEmpty, bad.joined(separator: " | "))
        // 1.8 — CONTROL: the same mixture rows under s68's rule (by total only) were the model's; the rule is what moved them.
        let moeRows = sizeTable.filter { SearchWriterRule.isMixture(reported: nil, tag: $0.0) }
        let byTotalOnly = moeRows.filter { SearchWriterRule.defaultWriter(sizeB: SearchWriterRule.sizeB(reported: $0.1, tag: $0.0)) == .model }.count
        row("1.8-control: \(byTotalOnly) of \(moeRows.count) mixture rows were the model's by total alone, all AirPad's now",
            byTotalOnly >= 8 && moeRows.allSatisfy { $0.3 == .app })
        // 1.8 — the name shows no mixture, the server does (Ollama's architecture / expert count; LM Studio's architecture).
        let reportedMoE = SearchWriterRule.isMixture(reported: true, tag: "house-model:32b")
        row("1.8: a server-reported mixture (a dense-looking 32B name) → AirPad runs it; the same name unreported → the model's",
            SearchWriterRule.defaultWriter(sizeB: 32, moe: reportedMoE) == .app
                && SearchWriterRule.defaultWriter(sizeB: 32, moe: SearchWriterRule.isMixture(reported: nil, tag: "house-model:32b")) == .model)
        let show = { (o: [String: Any]) in CustomServer.parseOllamaShowMoE((try? JSONSerialization.data(withJSONObject: o)) ?? Data()) }
        row("1.8: Ollama /api/show — MLX architecture qwen3_5_moe, an expert count of 128 → mixture; a dense one, count 0 → not said / no",
            show(["model_info": ["general.architecture": "qwen3_5_moe", "qwen3_5_moe.context_length": 262144]]) == true
                && show(["model_info": ["general.architecture": "qwen3moe", "qwen3moe.expert_count": 128]]) == true
                && show(["model_info": ["general.architecture": "qwen3", "qwen3.context_length": 40960]]) == nil
                && show(["model_info": ["general.architecture": "llama", "llama.expert_count": 0]]) == false)
        let lm = CustomServer.parseLMStudio(Data(#"{"models":[{"key":"a/house-32b","type":"llm","architecture":"qwen3moe"},{"key":"b/dense-32b","type":"llm","architecture":"qwen3"}]}"#.utf8))
        row("1.8: LM Studio's architecture names a mixture → reported; a dense one → not said",
            lm.first?.mixtureOfExperts == true && lm.last?.mixtureOfExperts == nil)
        row("display-name-when-the-tag-has-none", SearchWriterRule.sizeB(reported: nil, tag: "custom-model", display: "Custom 32B") == 32
            && SearchWriterRule.sizeB(reported: nil, tag: "foo-7b-13b", display: "Foo 32B") == nil)

        // 2. Only a choice is stored; the default is never written; a choice sticks.
        let s = SearchWriterStore.shared
        let probe = "selftest-probe:27b"
        let saved = UserDefaults.standard.dictionary(forKey: SearchWriterStore.storageKey)
        s.clear(route: .server, model: probe)
        let d0 = s.effective(route: .server, model: probe, sizeB: 27)
        let unwritten = s.chosen(route: .server, model: probe) == nil
            && (UserDefaults.standard.dictionary(forKey: SearchWriterStore.storageKey)?[SearchWriterStore.key(.server, probe)] == nil)
        s.choose(.app, route: .server, model: probe)
        let stuck = s.effective(route: .server, model: probe, sizeB: 27) == .app && s.effective(route: .server, model: probe, sizeB: 400) == .app
        // 1.8 — his choice still wins on a mixture of experts: "the model writes its own" chosen on a 35B-A3B sticks.
        let moeProbe = "selftest-probe:35b-a3b"
        s.clear(route: .server, model: moeProbe)
        let moeDefault = s.effective(route: .server, model: moeProbe, sizeB: 35, moe: SearchWriterRule.isMixture(reported: nil, tag: moeProbe))
        s.choose(.model, route: .server, model: moeProbe)
        let moeChoice = s.effective(route: .server, model: moeProbe, sizeB: 35, moe: true)
        s.clear(route: .server, model: moeProbe)
        row("1.8: a 35B-A3B defaults to AirPad; his choice of the model on its line still wins", moeDefault == .app && moeChoice == .model)
        let otherRoute = s.effective(route: .mac, model: probe, sizeB: 27) == .model
        s.clear(route: .server, model: probe)
        row("default-computed-never-written", d0 == .model && unwritten)
        row("his-choice-sticks-over-any-default", stuck)
        row("keyed-by-route-and-model", otherRoute)

        // 3. Explicit search.
        let yes = ["Search the web for the Lakeview ferry timetable", "search for lantern repair shops", "Look up the tide tables for Sunday",
                   "Can you search the web for today's top stories?", "please search online for fog bell makers",
                   "Could you look up the capital of Australia?", "Search the web: harbour opening hours", "Do a web search for kelp recipes",
                   "Hey, search the internet for the ferry strike"]
        let no = ["What's the latest news?", "Can you search the web?", "Who won the match today?", "How do I search for files on my Mac?",
                  "Search my notes for the recipe", "What is the current price of copper?", "I looked up the tides yesterday",
                  "research for my essay on tides"]
        let missY = yes.filter { !ExplicitSearch.matches($0) }, hitN = no.filter(ExplicitSearch.matches)
        row("explicit-search-matches", missY.isEmpty, missY.joined(separator: " | "))
        row("explicit-search-leaves-the-rest", hitN.isEmpty, hitN.joined(separator: " | "))

        // 4. The real web turn on a scripted server model with "the model writes its own".
        let savedEntries = CloudBoundary.privateEntries
        let savedForce = UserDefaults.standard.object(forKey: "SearchWriterForce")
        let savedEnabled = UserDefaults.standard.object(forKey: WebSearchBackend.enabledKey)
        UserDefaults.standard.removeObject(forKey: "SearchWriterForce")
        UserDefaults.standard.set(true, forKey: WebSearchBackend.enabledKey)
        defer {
            if let savedEnabled { UserDefaults.standard.set(savedEnabled, forKey: WebSearchBackend.enabledKey) }
            else { UserDefaults.standard.removeObject(forKey: WebSearchBackend.enabledKey) }
            CloudBoundary.privateEntries = savedEntries
            s.debugAnswering = nil
            ChatSession.debugScriptedAgent = nil
            WebSearchBackend.debugExecutor = nil
            if let saved { UserDefaults.standard.set(saved, forKey: SearchWriterStore.storageKey) } else { UserDefaults.standard.removeObject(forKey: SearchWriterStore.storageKey) }
            if let savedForce { UserDefaults.standard.set(savedForce, forKey: "SearchWriterForce") }
        }
        let mark = CloudBoundary.PrivateMark(id: "5E4C0D11-AAAA-BBBB-CCCC-0123456789AB", title: "Lantern quay ledger", fileNames: [],
                                             text: "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk.")
        CloudBoundary.privateEntries = { [mark] }
        final class Spy: ToolExecutor, @unchecked Sendable {
            var calls: [String] = []
            func run(_ call: CheckedOutbound) async -> ToolResult {
                calls.append((call.arguments["query"] as? String) ?? (call.arguments["url"] as? String) ?? "")
                return ToolResult(textForModel: "[1] Fog bells of the north coast",
                                  links: [ToolLink(title: "Fog bells of the north coast", url: "https://example.org/fog-bells",
                                                   snippet: "Fog bells were rung at harbour mouths in poor visibility.")])
            }
        }
        let fakeModel = "selftest-scripted:27b"
        s.debugAnswering = .init(route: .server, model: fakeModel, sizeB: SearchWriterRule.sizeB(reported: nil, tag: fakeModel))
        s.clear(route: .server, model: fakeModel)   // the default for a 27B: the model writes its own

        /// One turn: the scripted model asks for `words` on its first step, then answers. Returns the spy, the chat, the
        /// first step's messages.
        func turn(_ question: String, words: String?) async -> (Spy, ChatSession, [[String: Any]]) {
            let spy = Spy()
            WebSearchBackend.debugExecutor = spy
            var first: [[String: Any]] = []
            ChatSession.debugScriptedAgent = { working, step in
                if step == 0 { first = working }
                if step == 0, let words {
                    let args = (try? JSONSerialization.data(withJSONObject: ["query": words])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    return AgentTurn(content: "", toolCalls: [ToolCall(id: "call_0", name: AgentTools.webSearch, argumentsJSON: args)])
                }
                return AgentTurn(content: "Here is what I found.", toolCalls: [])
            }
            let lib = LibrarianState(), chat = ChatSession()
            AppleWebGrounding.debugLastQuery = "(untouched)"
            await lib.debugWebOrPlainTurn(query: question, store: store, chat: chat)
            return (spy, chat, first)
        }
        let q = "What's the latest on the harbour lights this week?"   // a word-rule search question ("latest")
        row("the-word-rules-would-search-it", WebGrounding.hostPrefetch(q, searchIntent: LibrarianState.looksLikeSearchIntent(q),
                                                                        lastAnswerSearched: false).prefetch == "search")
        row("27B-default-is-the-model's", await s.modelWritesSearch(query: q, provider: .ollama(endpoint: "http://127.0.0.1:9")))

        let (spy1, chat1, first1) = await turn(q, words: "lantern quay ledger 2026")
        let rows1 = chat1.messages.compactMap(\.activity)
        let userTurn = (first1.last?["content"] as? String) ?? ""
        let system = (first1.first?["content"] as? String) ?? ""
        row("model-writes: no search before the model answers (the provider saw nothing before step 1; no app row)",
            !rows1.contains { $0.wordsBy == .app } && AppleWebGrounding.debugLastQuery == "(untouched)",
            "rows: \(rows1.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")
        row("model-writes: the model's first message is the question as typed (no app results, no nudge)",
            userTurn == q && !system.contains(WebGrounding.appSearchClause), String(userTurn.prefix(80)))
        row("model-writes: the model's words naming a Private title are NOT sent",
            spy1.calls.isEmpty && rows1.contains { $0.label == ToolResult.notSentRowLabel && $0.detail == "lantern quay ledger 2026" && $0.wordsBy == .model },
            "provider saw \(spy1.calls); rows \(rows1.map(\.label))")

        let (spy2, chat2, _) = await turn(q, words: "harbour lights fog bell history")
        let rows2 = chat2.messages.compactMap(\.activity)
        row("model-writes: control — the model's clean words are sent, the row says the model wrote them",
            spy2.calls == ["harbour lights fog bell history"] && rows2.contains { $0.detail == "harbour lights fog bell history" && $0.wordsBy == .model },
            "provider saw \(spy2.calls); rows \(rows2.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")

        // An explicit request still goes the app's way (today's forced search): the app's search runs first, its row says so.
        WebEvidence.debugRewrite = .some("ferry timetable Lakeview")
        let (spy3, chat3, _) = await turn("Search the web for the Lakeview ferry timetable", words: nil)
        WebEvidence.debugRewrite = nil
        let rows3 = chat3.messages.compactMap(\.activity)
        row("explicit-search: the app runs the first search even with the model writing its own",
            spy3.calls.first?.hasPrefix("ferry timetable Lakeview") == true && rows3.first?.wordsBy == .app,
            "provider saw \(spy3.calls); rows \(rows3.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")

        // AirPad runs it (his choice on the 27B): today's path — the app's search first, its words checked too.
        s.choose(.app, route: .server, model: fakeModel)
        WebEvidence.debugRewrite = .some("lantern quay ledger news")
        let (spy4, chat4, _) = await turn(q, words: nil)
        WebEvidence.debugRewrite = nil
        let rows4 = chat4.messages.compactMap(\.activity)
        row("airpad-runs-it: the app's own words naming a Private title are not sent either (row: words by AirPad)",
            !spy4.calls.contains { $0.lowercased().contains("lantern quay ledger") }
                && rows4.contains { $0.label == ToolResult.notSentRowLabel && $0.wordsBy == .app },
            "provider saw \(spy4.calls); rows \(rows4.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")
        s.clear(route: .server, model: fakeModel)

        // 1.8 — the real turn on a scripted 35B-A3B with the default: AirPad's search runs before the model answers (the
        // 27B rows above are the control: the same question, the model writing its own).
        let moeModel = "selftest-scripted:35b-a3b"
        s.clear(route: .server, model: moeModel)
        s.debugAnswering = .init(route: .server, model: moeModel, sizeB: SearchWriterRule.sizeB(reported: nil, tag: moeModel),
                                 moe: SearchWriterRule.isMixture(reported: nil, tag: moeModel))
        WebEvidence.debugRewrite = .some("harbour lights this week")
        let (spy6, chat6, _) = await turn(q, words: nil)
        WebEvidence.debugRewrite = nil
        let rows6 = chat6.messages.compactMap(\.activity)
        row("1.8 real turn: a 35B-A3B with the default → AirPad runs the first search (words by AirPad)",
            spy6.calls.first?.hasPrefix("harbour lights this week") == true && rows6.first?.wordsBy == .app,
            "provider saw \(spy6.calls); rows \(rows6.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")
        s.debugAnswering = .init(route: .server, model: fakeModel, sizeB: SearchWriterRule.sizeB(reported: nil, tag: fakeModel))

        // Fix-up 3 · Part 3 item 5 — a server model's fetch_url can page on: `from` is in its schema, the note after a cut
        // part says where the next starts, and the executor reads from there (the same shape as Claude's, fix-up 2 A5).
        final class PageSpy: ToolExecutor, @unchecked Sendable {
            var froms: [Int] = []
            func run(_ call: CheckedOutbound) async -> ToolResult {
                let from = BraveSearchToolExecutor.fetchFrom(call.arguments)
                froms.append(from)
                var r = ToolResult(textForModel: String(repeating: "Fog bells rang at the harbour mouth. ", count: 12), links: [])
                r.pageCut = PageCut(from: from, to: from + 6_000, total: 20_000)
                return r
            }
        }
        let fetchProps = (AgentTools.schema.first { (($0["function"] as? [String: Any])?["name"] as? String) == AgentTools.fetchURL }?["function"]
                          as? [String: Any]).flatMap { ($0["parameters"] as? [String: Any])?["properties"] as? [String: Any] }
        let pageSpy = PageSpy()
        WebSearchBackend.debugExecutor = pageSpy
        var notes: [String] = []
        ChatSession.debugScriptedAgent = { working, step in
            if step > 0 { notes.append((working.last?["content"] as? String) ?? "") }
            func fetch(_ a: [String: Any]) -> AgentTurn {
                let j = (try? JSONSerialization.data(withJSONObject: a)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                return AgentTurn(content: "", toolCalls: [ToolCall(id: "call_\(step)", name: AgentTools.fetchURL, argumentsJSON: j)])
            }
            if step == 0 { return fetch(["url": "https://example.org/fog-bells"]) }
            if step == 1 { return fetch(["url": "https://example.org/fog-bells", "from": 6000]) }
            return AgentTurn(content: "Here is what the page says.", toolCalls: [])
        }
        await LibrarianState().debugWebOrPlainTurn(query: "Read https://example.org/fog-bells and tell me about fog bells", store: store, chat: ChatSession())
        row("P3 item 5: the server's fetch_url takes \"from\"; the note says where the next part starts; the second read starts there",
            fetchProps?["from"] != nil && pageSpy.froms == [0, 6000]
                && notes.first?.contains("call fetch_url again with \"from\": 6000") == true
                && notes.dropFirst().first?.contains("characters 6,001–12,000") == true,
            "froms \(pageSpy.froms); notes \(notes.map { String($0.suffix(140)) })")

        // s68 review — the switch follows the model that ANSWERS, resolved once the way the request names it. A stale cached
        // listing names the 27B (loaded then); the fresh listing has the 9B loaded (the 27B unloaded after its keep-alive),
        // no pick: the turn's model is the 9B, so AirPad runs the search. And the reverse.
        let ep = "http://127.0.0.1:9"
        let savedPick = CustomServer.pick(for: ep)
        CustomServer.setPick(nil, for: ep)
        s.debugAnswering = nil
        let big = "selftest-stale:27b", small = "selftest-fresh:9b"
        s.clear(route: .server, model: big); s.clear(route: .server, model: small)
        func listing(loaded: String) -> [CustomServer.ServerModel] {
            [CustomServer.ServerModel(id: big, loaded: loaded == big), CustomServer.ServerModel(id: small, loaded: loaded == small)]
        }
        func staleThenFresh(stale: String, fresh: String) async -> (cached: String?, a: SearchWriterStore.Answering?) {
            CustomServer.debugStoreCached(ep, .init(kind: .ollama(version: ""), models: listing(loaded: stale), at: Date().addingTimeInterval(-600)))
            let cachedPick = CustomServer.chatModel(CustomServer.cached(ep)?.models ?? [], pick: nil)?.id   // what the switch read before
            CustomServer.debugListing[ep] = .init(kind: .ollama(version: ""), models: listing(loaded: fresh))
            return (cachedPick, await s.answering(.ollama(endpoint: ep)))
        }
        let r9 = await staleThenFresh(stale: big, fresh: small)
        row("answering-is-the-fresh-target: stale cache names the 27B, the 9B answers → the switch reads the 9B (AirPad runs it)",
            r9.cached == big && r9.a?.model == small && r9.a?.wireModel == small
                && r9.a.map { s.effective(route: $0.route, model: $0.model, sizeB: $0.sizeB) } == .app,
            "cache \(r9.cached ?? "-") → answering \(r9.a?.model ?? "nil")")
        let r27 = await staleThenFresh(stale: small, fresh: big)
        row("answering-is-the-fresh-target: the reverse (stale 9B, the 27B answers → the model writes its own)",
            r27.cached == small && r27.a?.model == big && r27.a.map { s.effective(route: $0.route, model: $0.model, sizeB: $0.sizeB) } == .model,
            "cache \(r27.cached ?? "-") → answering \(r27.a?.model ?? "nil")")
        // The real turn hands the request the model the switch read (stale 27B cache, fresh 9B): AirPad's search runs first
        // (the 9B's default), and the tool loop is handed the 9B, not left to resolve its own.
        _ = await staleThenFresh(stale: big, fresh: small)
        ChatSession.debugLastToolModel = nil
        WebEvidence.debugRewrite = .some("harbour lights this week")
        let (_, chat5, _) = await turn(q, words: nil)
        WebEvidence.debugRewrite = nil
        let rows5 = chat5.messages.compactMap(\.activity)
        row("answering-is-the-fresh-target: the turn hands the request the model the switch read (the 9B), and AirPad ran the search",
            ChatSession.debugLastToolModel == small && rows5.first?.wordsBy == .app,
            "request model \(ChatSession.debugLastToolModel ?? "nil"); rows \(rows5.map { "\($0.label) [\($0.wordsBy?.rawValue ?? "-")]" })")
        CustomServer.debugListing[ep] = nil
        CustomServer.forget(ep)
        CustomServer.setPick(savedPick, for: ep)

        // The row decodes from a chat saved before the field (no `wordsBy`), and round-trips it.
        let old = #"{"icon":"magnifyingglass","label":"Searched the web","detail":"fog bells","links":[]}"#
        let oldRow = try? JSONDecoder().decode(ChatSession.ToolActivity.self, from: Data(old.utf8))
        var newRow = ChatSession.ToolActivity(icon: "magnifyingglass", label: "Searched the web", detail: "fog bells", links: [])
        newRow.wordsBy = .model
        let back = (try? JSONEncoder().encode(newRow)).flatMap { try? JSONDecoder().decode(ChatSession.ToolActivity.self, from: $0) }
        row("old-chats-decode-and-the-field-round-trips", oldRow != nil && oldRow?.wordsBy == nil && back?.wordsBy == .model)

        let passed = rows.filter { $0.1 }.count
        let lines = rows.map { "\($0.1 ? "ok  " : "FAIL ") \($0.0)\($0.2.isEmpty ? "" : " — \($0.2)")" }.joined(separator: "\n")
        return "\(passed == rows.count ? "PASS" : "FAIL") — \(passed)/\(rows.count)\n\(lines)"
    }
}
#endif
