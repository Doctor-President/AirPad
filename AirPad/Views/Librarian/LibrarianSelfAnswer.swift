import Foundation

/// Sweep 2b · 1d/1e (decisions 2026-11-21) — a question about the Librarian itself ("Can you search the web?", "What
/// can you do?") is answered by the APP from real settings: never searched, never the model's guess. Checked at the top
/// of `LibrarianState.groundedSend`, in both modes. A phrase rule, like `looksLikeSearchIntent` (no classifier): the
/// question must END at the capability, so a request ("Can you search the web for today's news?", "Can you look up the
/// population of France online?", "What can you do about a leaky tap?") is not one.
enum LibrarianSelfQuestion {
    static let pattern = #"^\s*(?:(?:hey|so|ok|okay),?\s+)?(?:(?:can|could|do|will|would|are)\s+you\s+(?:be\s+)?(?:able\s+to\s+)?(?:have\s+)?(?:(?:search|browse|access|use|go|get|look|check|surf|reach)(?:\s+(?:things|stuff))?(?:\s+up)?\s+)?(?:(?:on|onto|to|the|into)\s+){0,2}(?:web|internet|online|google)(?:\s+(?:access|search))?|what\s+(?:else\s+)?can\s+you\s+do|what\s+can\s+you\s+help\s+(?:me\s+)?with|what\s+are\s+you\s+(?:able\s+to\s+do|capable\s+of|good\s+at|for)|what\s+do\s+you\s+do|who\s+are\s+you|what\s+are\s+you|how\s+do\s+you\s+work)(?:\s+(?:for\s+me|here|in\s+(?:airpad|this\s+app)))*[\s?.!]*$"#
    static func matches(_ q: String) -> Bool {
        q.replacingOccurrences(of: "\u{2019}", with: "'")
            .range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Fix-up 2 (E, audit F23; T's ruling 13 waits for its bench) — a request to save, add or change something in the library
/// gets the app's own honest line: the Librarian can't do that yet. No model is asked (a small server model once said it
/// had added a link). Requests only: "How do I add an entry?" and "What did I save?" are questions, left to the model.
enum LibrarianActionRequest {
    static let answer = "I can't add to or change your library yet: for now I can read it and answer from it. To keep something from this chat, copy it into an entry yourself."
    private static let lead = #"^\s*(?:(?:hey|so|ok|okay|please|now|then|also),?\s+)*(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?|please\s+|i\s+want\s+you\s+to\s+|i'?d\s+like\s+you\s+to\s+)?(?:go\s+ahead\s+and\s+)?"#
    // Review: library words only ("card" caught "make a card for my mom"); objects that are things kept, not text to
    // work on ("add the totals in my note" is arithmetic); verbs that act on the library, not ones that produce text
    // ("edit my note to sound formal", "summarize this into a short note" are writing the model can do in the chat).
    private static let target = #"(?:library|entry|entries|note|notes|airpad)\b"#
    private static let kept = #"(?:this|that|it|these|those|them|(?:the|this|that|a|an|my)\s+(?:link|links|url|address|photo|picture|pictures|file|quote|idea|answer|reply|summary|chat|conversation|list|page|article|note|paragraph|line))"#
    static let patterns: [String] = [
        // "Save this to my library", "Can you add this link to my Japan entry?", "put that in my notes"
        lead + #"(?:save|add|put|store|file|attach|append|insert|bookmark)\s+"# + kept + #"\s+(?:to|in|into|onto|under|with)\s+(?:a\s+|an\s+|the\s+|my\s+|this\s+|that\s+|your\s+)?(?:new\s+)?(?:\w+\s+)?"# + target,
        // "Make a note of this", "Create an entry for this trip"
        lead + #"(?:create|make|start|add|open)\s+(?:me\s+)?(?:a|an)\s+(?:new\s+)?(?:entry|note)\b"#,
        // "Save this chat", "Bookmark that link"
        lead + #"(?:save|store|bookmark)\s+(?:this|that|it|these|those|the\s+(?:chat|answer|conversation|link|summary|reply|response))\b"#,
        // "Update my note about the trip", "Delete the entry about the old car", "Rename this entry"
        lead + #"(?:update|rename|delete|remove|tag|retitle|archive)\s+(?:my|the|this|that|an?)\s+(?:\w+\s+)?"# + target,
        // "Turn this into an entry"
        lead + #"(?:turn|convert|save)\s+.{1,60}?\s+(?:into|as)\s+(?:a|an)\s+(?:new\s+)?(?:library\s+)?entry\b"#,
    ]
    static func matches(_ q: String) -> Bool {
        let t = q.replacingOccurrences(of: "\u{2019}", with: "'")
        return patterns.contains { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

/// Sweep 2b · 1e — the "What can you do?" answer, built from real settings (T's wording, decisions 2026-11-21). Pure.
enum LibrarianSelfAnswer {
    enum Web: Equatable {
        case on
        case off
        /// The switch is on but the chosen provider has no key (`keyName`: "Brave Search" / "Tavily").
        case needsKey(String)
    }
    static let intro = "I'm the Librarian. I can find things in your library, answer from them, and show you the entries I used. I can also help you think: bounce ideas around, get past a blank page, or talk something through."
    static let webOn = "Web search is on, so I can look things up online."
    /// The Settings link renders as a link (`airpad-settings://websearch`, handled by the transcript).
    static let webOff = "Web search is off. [Turn it on in Settings → Web search.](airpad-settings://websearch)"
    static func webNeedsKey(_ keyName: String) -> String {
        "Web search needs a \(keyName) key. [Add one in Settings → Web search.](airpad-settings://websearch)"
    }
    static let appleModelLine = "I'm running on Apple Intelligence, which is best with your notes and ideas; for facts about the world, I'll say when an answer isn't from your notes."
    static func modelLine(_ name: String) -> String {
        "I'm running on \(name), which is good with your notes and with general knowledge."
    }
    static let strongerBrain = "You can give me a stronger brain in Settings → Models."

    static func webLine(_ web: Web) -> String {
        switch web {
        case .on: return webOn
        case .off: return webOff
        case .needsKey(let k): return webNeedsKey(k)
        }
    }

    /// `apple`: Apple Intelligence answers (its own line); otherwise `modelName` (the model's friendly name).
    /// `strongerExists`: a brain STRONGER than the one answering is available on this device (sweep 2c · 2.6, ruling 6:
    /// `BrainStrength.strongerAvailable`; until 2c it was "more than one brain", so it showed on a 9B with Apple there).
    static func text(apple: Bool, modelName: String, web: Web, strongerExists: Bool) -> String {
        let model = (apple ? appleModelLine : modelLine(modelName)) + (strongerExists ? " " + strongerBrain : "")
        return [intro, webLine(web), model].joined(separator: "\n\n")
    }

    /// Sweep 2b · 1f (decisions 2026-11-21) — one plain sentence at the moment it matters: the question needs the web,
    /// search is on, and the model answering is MEASURED not to use tools (a real tool round-trip failed on the Host's
    /// probe; an unprobed claim never counts).
    static let cantSearchLine = "This model can't search the web. Switch brains in Settings → Models."
    static func cantSearch(_ m: CatalogModel?) -> Bool { m.map { $0.toolsMeasured && !$0.supportsTools } ?? false }
}

/// Sweep 2c · 2.6 (ruling 6) — the order of strength the app uses for "You can give me a stronger brain": ONE function.
/// Strength = the model's size in billions of parameters; Apple Intelligence is counted as `appleIntelligenceB`.
///
/// | Brain                                         | Strength used           | Where the number comes from                   |
/// |-----------------------------------------------|-------------------------|-----------------------------------------------|
/// | Apple Intelligence (on-device)                | `appleIntelligenceB` (3)| fixed: Apple's on-device model is about 3B    |
/// | Host model (Qwen3 4B, Qwen3.5 9B, Qwen3 30B)  | 4 / 9 / 30              | the size in the tag, else the display name    |
/// | Own-server model (Ollama / LM Studio)         | the size in its tag     | as above ("gemma3:12b" → 12, "smollm:360m" → 0.36) |
/// | Mixture of experts ("qwen3:30b-a3b", 35B-A3B) | the total (30, 35)      | the first plain size token; "a3b" is not one  |
/// | A model whose size can't be read ("phi4")     | unknown (counted 0)     | never counted as stronger                     |
///
/// Rule: the line shows when some brain available on THIS device (Apple Intelligence when it runs here, each model
/// installed on the paired Host, each on the user's reachable server) is STRICTLY larger than the one answering. Ties
/// (two 9B models) never show it; an unknown size never shows it, on either side (answering unknown → no claim).
/// To change the order T rules, change `appleIntelligenceB` (the one judgement in it) — one line.
enum BrainStrength {
    /// T confirms at the check: where Apple Intelligence sits among sized models (3 = between Qwen3 1.7B and Qwen3 4B).
    static let appleIntelligenceB: Double = 3

    /// The size in billions read from a tag or a name ("qwen3:4b-instruct-2507-q4_K_M" → 4, "Qwen3.5 9B" → 9,
    /// "qwen3:30b-a3b" → 30, "smollm2:360m" → 0.36); nil when none can be read.
    static func billions(_ s: String) -> Double? {
        var t = s.lowercased()
        if t.hasPrefix("hf.co/") { t = String(t.split(separator: "/").last ?? Substring(t)) }
        let tokens = t.split { !($0.isLetter || $0.isNumber || $0 == ".") }.map(String.init)
        for tok in tokens {
            guard tok.range(of: #"^\d+(\.\d+)?[bm]$"#, options: .regularExpression) != nil, let v = Double(tok.dropLast()) else { continue }
            return tok.hasSuffix("m") ? v / 1000 : v
        }
        return nil
    }
    /// A model's strength: its tag first, then its display name.
    static func of(tag: String, display: String = "") -> Double? { billions(tag) ?? billions(display) }

    /// The whole rule (pure): a STRICTLY larger known strength among `available` than `answering`.
    static func strongerAvailable(answering: Double?, available: [Double?]) -> Bool {
        guard let a = answering else { return false }
        return available.contains { ($0 ?? 0) > a }
    }

    #if DEBUG
    /// The self-test table (LibrarianSelfAnswerSelfTest and Sweep2cStep2SelfTest read it): (case, answering, available,
    /// line expected). Strengths come through `of` / `appleIntelligenceB` exactly as the live path builds them.
    static var cases: [(String, Double?, [Double?], Bool)] {
        let apple = appleIntelligenceB
        return [
            ("9B answering, Apple Intelligence available → no line", of(tag: "qwen3.5:9b"), [apple, of(tag: "qwen3.5:9b")], false),
            ("Apple answering, a Host 4B installed → line", apple, [apple, of(tag: "qwen3:4b-instruct-2507-q4_K_M")], true),
            ("9B answering, a 30B installed → line", of(tag: "qwen3.5:9b"), [of(tag: "qwen3.5:9b"), of(tag: "qwen3:30b-a3b")], true),
            ("two 9B models (a tie) → no line", of(tag: "qwen3.5:9b"), [of(tag: "qwen3.5:9b"), of(tag: "x:9b", display: "Other 9B")], false),
            ("Apple only → no line", apple, [apple], false),
            ("Apple answering, a Host 1.7B → no line", apple, [apple, of(tag: "qwen3:1.7b")], false),
            ("4B answering, an unknown-size model installed → no line", of(tag: "qwen3:4b"), [of(tag: "qwen3:4b"), of(tag: "phi4:latest")], false),
            ("an unknown-size model answering, Apple available → no line (no claim)", of(tag: "phi4:latest"), [apple], false),
            ("own server 12B answering, the same server has 27B → line", of(tag: "gemma3:12b"), [of(tag: "gemma3:12b"), of(tag: "gemma3:27b")], true),
            ("size from the display name when the tag has none", of(tag: "custom-model", display: "Custom 14B"), [apple], false),
            // 2d · outcome 3 (T, 12-01: "yes") — a mixture of experts counts by its TOTAL size (35B-A3B = 35, not 3).
            ("9B answering, a 35B-A3B installed → line", of(tag: "qwen3.5:9b"), [of(tag: "qwen3.5:9b"), of(tag: "qwen3.6:35b-a3b")], true),
            ("35B-A3B answering, a 30B-A3B installed → no line (read by active size it would be 3 < 30)",
             of(tag: "qwen3.6:35b-a3b"), [of(tag: "qwen3.6:35b-a3b"), of(tag: "qwen3:30b-a3b"), apple], false),
        ]
    }

    /// The sizes the order reads (2d · outcome 3): (name, strength expected). An unreadable name is strength 0 —
    /// `of` gives nil and the rule counts it 0, so it is never stronger than anything.
    static let sizeCases: [(String, Double)] = [
        ("qwen3:4b-instruct-2507-q4_K_M", 4), ("Qwen3 4B", 4),
        ("qwen3.5:9b", 9), ("Qwen3.5 9B", 9),
        ("qwen3:30b-a3b", 30), ("Qwen3-30B-A3B", 30),
        ("qwen3.6:35b-a3b", 35), ("Qwen3.6-35B-A3B", 35), ("hf.co/unsloth/Qwen3.6-35B-A3B-GGUF:Q4_K_M", 35),
        ("smollm2:360m", 0.36), ("hf.co/unsloth/Qwen3-8B-GGUF:Q4_K_M", 8),
        ("phi4:latest", 0), ("my-model", 0), ("Apple Intelligence", 0),
    ]
    #endif
}

#if DEBUG
/// `-LibrarianSelfAnswerSelfTest` — the detector (questions about the Librarian vs requests that merely mention the web),
/// the exact answers per route × web state × other-option, and the REAL send path in both modes (app-written, nothing
/// searched, no model call).
enum LibrarianSelfAnswerSelfTest {
    @MainActor static func run(store: CorpusStore) async -> String {
        var rows: [(String, Bool, String)] = []
        func row(_ n: String, _ ok: Bool, _ d: String = "") { rows.append((n, ok, d)) }
        let yes = ["Can you search the web?", "What can you do?", "Are you able to look things up online?",
                   "Do you have web access?", "Can you access the internet?", "can you browse the web", "Could you go online?",
                   "Who are you?", "How do you work?", "What else can you do?", "What can you help me with?",
                   "What are you capable of?", "Can you use Google?",
                   "What can you do here?", "What can you do in AirPad?", "What can you do in this app?"]   // fix-up 2 (F22)
        let no = ["Can you search the web for today's news?", "Can you look up the population of France online?",
                  "What can you do about a leaky tap?", "What are today's top news stories?", "What is the capital of France?",
                  "Who are you voting for in the poll I wrote about?", "Search the web for the Lakeview telescope news",
                  "How do you work out compound interest?", "What did I write about the web?"]
        let missYes = yes.filter { !LibrarianSelfQuestion.matches($0) }, hitNo = no.filter(LibrarianSelfQuestion.matches)
        row("detector-matches-questions-about-the-librarian", missYes.isEmpty, missYes.joined(separator: " | "))
        row("detector-leaves-requests-alone", hitNo.isEmpty, hitNo.joined(separator: " | "))
        // Fix-up 2 (E) — a request to save, add or change something in the library gets the app's honest line.
        let act = ["Save this to my library", "Can you add this link to my Japan entry?", "Please make a new entry for this",
                   "Make a note of this", "Save this chat", "Could you update my note about the trip?",
                   "Delete the entry about the old car", "Turn this into an entry",
                   "Add a note to the entry", "put that in my notes", "Can you create an entry with this?", "Rename this entry"]
        let notAct = ["How do I add an entry?", "What did I save in my library?", "Can you add up the numbers in my note?",
                      "Keep it short", "Keep that in mind", "Write a note to my landlord about the leak",
                      "Can you summarize my notes from June?", "What's in my library about Japan?", "Find the entry about the trip",
                      "Can you make sense of my notes?", "Did I add anything to my library last week?", "What can you do here?",
                      "Make a card for my mom's birthday", "Can you make a card game?", "Can you add the totals in my budget note?",
                      "Turn this recipe into a flash card", "Summarize this article into a short note", "Edit my note to sound more formal",
                      "Move on to the next note"]   // review
        let missAct = act.filter { !LibrarianActionRequest.matches($0) }, hitNotAct = notAct.filter(LibrarianActionRequest.matches)
        row("action-request-gets-the-apps-line", missAct.isEmpty, missAct.joined(separator: " | "))
        row("action-request-leaves-questions-alone", hitNotAct.isEmpty, hitNotAct.joined(separator: " | "))

        let intro = "I'm the Librarian. I can find things in your library, answer from them, and show you the entries I used. I can also help you think: bounce ideas around, get past a blank page, or talk something through."
        let apple = "I'm running on Apple Intelligence, which is best with your notes and ideas; for facts about the world, I'll say when an answer isn't from your notes."
        let brain = " You can give me a stronger brain in Settings → Models."
        let on = "Web search is on, so I can look things up online."
        let off = "Web search is off. [Turn it on in Settings → Web search.](airpad-settings://websearch)"
        let key = "Web search needs a Brave Search key. [Add one in Settings → Web search.](airpad-settings://websearch)"
        let qwen = "I'm running on Qwen3.5 9B, which is good with your notes and with general knowledge."
        let cases: [(String, String, String)] = [
            ("apple-on-only", LibrarianSelfAnswer.text(apple: true, modelName: "", web: .on, strongerExists: false), [intro, on, apple].joined(separator: "\n\n")),
            ("apple-off-other", LibrarianSelfAnswer.text(apple: true, modelName: "", web: .off, strongerExists: true), [intro, off, apple + brain].joined(separator: "\n\n")),
            ("apple-needs-key", LibrarianSelfAnswer.text(apple: true, modelName: "", web: .needsKey("Brave Search"), strongerExists: false), [intro, key, apple].joined(separator: "\n\n")),
            ("host-on-other", LibrarianSelfAnswer.text(apple: false, modelName: "Qwen3.5 9B", web: .on, strongerExists: true), [intro, on, qwen + brain].joined(separator: "\n\n")),
            ("server-off-only", LibrarianSelfAnswer.text(apple: false, modelName: "Qwen3.5 9B", web: .off, strongerExists: false), [intro, off, qwen].joined(separator: "\n\n")),
        ]
        for c in cases { row("answer-\(c.0)", c.1 == c.2, c.1 == c.2 ? "" : c.1.replacingOccurrences(of: "\n", with: "⏎")) }

        // Sweep 2c · 2.6 — the order of strength (`BrainStrength`): one row per case of its table.
        for c in BrainStrength.cases {
            let got = BrainStrength.strongerAvailable(answering: c.1, available: c.2)
            row("stronger-brain: \(c.0)", got == c.3, "answering \(c.1.map { "\($0)" } ?? "unknown") · available \(c.2.map { $0.map { "\($0)" } ?? "?" })")
        }
        // 2d · outcome 3 — one row per size the order reads (4B, 9B, 30B-A3B → 30, 35B-A3B → 35, unreadable → 0).
        for (name, want) in BrainStrength.sizeCases {
            let got = BrainStrength.of(tag: name) ?? 0
            row("stronger-brain: size \(name) → \(want)", got == want, "read \(got)")
        }
        row("stronger-brain: sizes read", BrainStrength.billions("qwen3:4b-instruct-2507-q4_K_M") == 4 && BrainStrength.billions("Qwen3.5 9B") == 9
            && BrainStrength.billions("qwen3:30b-a3b") == 30 && BrainStrength.billions("smollm2:360m") == 0.36
            && BrainStrength.billions("hf.co/unsloth/Qwen3-8B-GGUF:Q4_K_M") == 8 && BrainStrength.billions("phi4:latest") == nil
            && BrainStrength.billions("Apple Intelligence") == nil)
        row("stronger-brain: Apple Intelligence counted as 3B", BrainStrength.appleIntelligenceB == 3)

        // 1f — the measured no-tools model, and nothing else, can't search.
        func cm(tools: Bool, measured: Bool) -> CatalogModel {
            CatalogModel(tag: "t", display: "t", state: "installed-loaded", sizeBytes: 0, tier: 16, recommended: false, capabilities: [],
                         verified: true, note: "", supportsThinking: false, thinkingMeasured: true, thinkingToggleable: false,
                         toggleMeasured: true, supportsTools: tools, toolsMeasured: measured, capability: "", posture: "")
        }
        row("cant-search-measured-no-tools-only", LibrarianSelfAnswer.cantSearch(cm(tools: false, measured: true))
            && !LibrarianSelfAnswer.cantSearch(cm(tools: false, measured: false)) && !LibrarianSelfAnswer.cantSearch(cm(tools: true, measured: true))
            && !LibrarianSelfAnswer.cantSearch(nil))
        row("cant-search-line", LibrarianSelfAnswer.cantSearchLine == "This model can't search the web. Switch brains in Settings → Models.")

        // Sweep 2b · 1g — T saw "… Web search is off. [Turn it on in Settings → Web search." (mac-sweep-1 step 12): a stray
        // "[" before a link. Every app line carrying the Settings link, through every path that shows it: the block
        // parser + inline renderer (the bubble), the one-line label (the chat list), the math pass. Each must give ONE
        // link run to airpad-settings://websearch and never a literal "[" / "](".
        let linkLines = [ChatSession.noWebNewsLine + " " + off, off, key, ChatSession.noWebNewsLine + " " + key,
                         LibrarianSelfAnswer.text(apple: true, modelName: "", web: .off, strongerExists: true)]
        for (i, line) in linkLines.enumerated() {
            let blocks = MarkdownBlockParser.parse(line)
            var links = 0, shown = ""
            for b in blocks {
                guard case let .paragraph(t) = b else { shown += "<\(b)>"; continue }
                for face in [EntryBodyFont.sourceSerif4, .sfPro] {
                    let a = MarkdownBlockView.inline(t, face: face)
                    if face == .sfPro { shown += String(a.characters) + "⏎" }
                    if face == .sfPro { links += a.runs.filter { $0.link?.absoluteString == "airpad-settings://websearch" }.count }
                }
            }
            let label = MarkdownPlain.label(line)
            row("settings-link-\(i)-one-link-no-bracket", links == 1 && !shown.contains("[") && !shown.contains("](")
                && blocks.allSatisfy { if case .paragraph = $0 { return true } else { return false } },
                "links=\(links) shown=\(shown.prefix(140))")
            row("settings-link-\(i)-preview-no-bracket", !label.contains("[") && !label.contains("](") && label.contains("Settings → Web search"),
                String(label.suffix(80)))
            row("settings-link-\(i)-math-pass-untouched", MathText.inline(line) == line)
        }

        // The real send path, web search switched off (no network): General and Library mode both get the app's answer.
        let d = UserDefaults.standard, priorEnabled = d.object(forKey: WebSearchBackend.enabledKey)
        d.set(false, forKey: WebSearchBackend.enabledKey)
        ModelRouter.debugLastApplePrompt = ""
        let priorCorpus = LibrarianState().corpusAware   // persisted: put back after
        for library in [false, true] {
            let lib = LibrarianState(), chat = ChatSession()
            lib.corpusAware = library
            await lib.groundedSend(query: "What can you do?", store: store, chat: chat)
            let a = chat.messages.last { $0.role == .assistant }
            row("send-\(library ? "library" : "general")-app-answers", a?.text.hasPrefix(intro) == true && a?.text.contains(off) == true
                && a?.provenance == nil && a?.readReceipt == nil && !chat.messages.contains { $0.role == .activity },
                String((a?.text ?? "nil").prefix(80)))
        }
        row("send-no-model-call", ModelRouter.debugLastApplePrompt.isEmpty)
        LibrarianState().corpusAware = priorCorpus
        if let priorEnabled { d.set(priorEnabled, forKey: WebSearchBackend.enabledKey) } else { d.removeObject(forKey: WebSearchBackend.enabledKey) }
        let fails = rows.filter { !$0.1 }
        return (fails.isEmpty ? "PASS — \(rows.count)/\(rows.count)" : "FAIL — \(rows.count - fails.count)/\(rows.count)")
            + rows.map { "\n\($0.1 ? "ok  " : "FAIL") \($0.0)\($0.2.isEmpty ? "" : " — \($0.2)")" }.joined()
    }
}
#endif
