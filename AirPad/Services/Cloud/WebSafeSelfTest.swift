#if DEBUG
import Foundation

/// ★ Fix-up 3 · 1.10 (amend 12-29a §2, T 12-29 ~23:33) — no model-written web search while a chat holds a Private entry.
/// Parts of `-CloudKeysSelfTest` (Sample Library only: `-SampleSeedDemo -EmbedCPUOnly`; no real key, no real search, no
/// Wikipedia — the search is a recording stub and Wikipedia points at a closed port):
///   websafe        the rule on the scripted server model (the loop's one tool list, any route) and on Apple's path:
///                  a chat whose earlier answer read an entry now Private lists no web tools on any step and runs no tool
///                  call the model writes; "Search the web for …" and AirPad's own rule search with only the typed words
///                  (no rewrite, no carried subject); the line under the answer; a take-out does NOT lift it; un-marking
///                  does; a new chat has the tools. Controls: the same chat with the rule off (the code before 1.10)
///                  lists the tools and sends the model's words derived from the entry; a chat that never read it.
///   websafeserver  the same on a REAL server (`-DebugEndpointURL http://127.0.0.1:11500 -DebugEndpointModel qwen3.5:9b`
///                  or `:27b`, with `-SearchWriterForce model`): the bytes of every step's request (no `tools` key), the
///                  stub's queries, the line, the lift, the control chat, the rule-off control.
///   webcanary      (also run inside `canary`) every search / page / Wikipedia request the app asked to send in chats where
///                  a local model read a Private (canary) entry: nothing derived from the entry, every query only words the
///                  user typed in that message. Positive control: the same turns with the rule off send derived words.
extension CloudKeysSelfTest {
    /// The recording search provider: every query and page, fixed results.
    final class WebSpy: ToolExecutor, @unchecked Sendable {
        var queries: [String] = [], pages: [String] = []
        static let resultURL = "https://example.org/fog-bells"
        func run(_ call: CheckedOutbound) async -> ToolResult {
            if call.name == AgentTools.fetchURL {
                pages.append((call.arguments["url"] as? String) ?? "")
                return ToolResult(textForModel: "Fog bells were rung at harbour mouths in poor visibility, and some still are.", links: [])
            }
            queries.append((call.arguments["query"] as? String) ?? "")
            return ToolResult(textForModel: "[1] Fog bells of the north coast",
                              links: [ToolLink(title: "Fog bells of the north coast", url: Self.resultURL,
                                               snippet: "Fog bells were rung at harbour mouths in poor visibility.")])
        }
    }

    /// Words, lowercased, letters and digits only.
    static func webWords(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }
    /// Every search / Wikipedia request since `from`: only words of `typed` (the message it was asked in)?
    static func onlyTyped(_ from: Int, typed: String) -> (ok: Bool, seen: [String]) {
        let mine = Set(webWords(typed))
        let calls = CloudBoundary.debugOutbound.dropFirst(from).filter { $0.name != AgentTools.fetchURL }
        let bad = calls.filter { c in !webWords(c.words).allSatisfy(mine.contains) }
        return (bad.isEmpty, calls.map { "\($0.name == AgentTools.webSearch ? "" : $0.name + ":")\($0.words)\($0.sent ? "" : " (kept back)")" })
    }

    /// A Sample Library entry to read, and a word of its text that nobody typed and no other entry has (what a model or a
    /// rewrite would carry from its answer into a search — a single word the Private word check can't see).
    static func webSafePick(store: CorpusStore) async -> (node: Node, derived: String)? {
        let sample = store.sampleNodeIDs
        var others = ""
        for n in store.nodes where !n.isMeta { others += " " + (n.title + " " + n.summary).lowercased() }
        for n in store.nodes where sample.contains(n.id) && !n.isMeta && !n.isPrivate && n.title.split(separator: " ").count >= 3 {
            guard store.nodes.filter({ $0.title == n.title }).count == 1 else { continue }
            let text = await store.readInFullText(nodeID: n.id)
            guard text.count > 400 else { continue }
            var rest = ""
            for m in store.nodes where m.id != n.id && !m.isMeta { rest += " " + (await store.readInFullText(nodeID: m.id)).lowercased() }
            let title = Set(webWords(n.title))
            if let w = webWords(text).first(where: { $0.count >= 8 && $0.allSatisfy(\.isLetter) && !title.contains($0)
                                                    && !rest.contains($0) && !others.contains($0) }) {
                return (n, w)
            }
        }
        return nil
    }

    // MARK: - websafe (scripted server model + Apple's path, no network)

    static func webSafe(store: CorpusStore, t: Rec) async {
        let d = UserDefaults.standard
        let saved = (force: d.object(forKey: "SearchWriterForce"), enabled: d.object(forKey: WebSearchBackend.enabledKey),
                     wiki: d.object(forKey: "WikipediaBaseURL"), stub: d.object(forKey: "StubAnswerModels"))
        func put(_ v: Any?, _ k: String) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        defer {
            put(saved.force, "SearchWriterForce"); put(saved.enabled, WebSearchBackend.enabledKey); put(saved.wiki, "WikipediaBaseURL")
            put(saved.stub, "StubAnswerModels")
            ChatSession.debugScriptedAgent = nil; ChatSession.debugWebSafeOff = false
            WebSearchBackend.debugExecutor = nil; WebEvidence.debugRewrite = nil
            SearchWriterStore.shared.debugAnswering = nil
        }
        d.set(true, forKey: WebSearchBackend.enabledKey)
        d.set("http://127.0.0.1:9", forKey: "WikipediaBaseURL")   // never the real site; the lookup still passes the check
        d.removeObject(forKey: "SearchWriterForce")
        ModelRouter.chosenRoute = nil
        d.set("apple", forKey: "StubAnswerModels")   // the library turns: Apple's model (stub), which may read the entry

        // The prompt without the web tools (checked here so a later edit of the tool prompt can't leave a sentence in).
        let base = LibrarianState.toolChatBase(today: "Tuesday, December 29, 2026")
        let bare = LibrarianState.withoutWebTools(base)
        let gone = ["web_search", "fetch_url", "call the tools", "you can search", "offer to search", "because you just did"]
        t.row("1.10 · the tool prompt without the web tools says none of them (control: the full prompt does)",
              gone.allSatisfy { !bare.lowercased().contains($0) } && gone.filter { base.lowercased().contains($0) }.count == gone.count
                && bare.contains("Today's real date is") && bare.contains("CITING SOURCES"),
              "left: \(gone.filter { bare.lowercased().contains($0) })")
        t.row("1.10 · a search's words when the chat holds a Private entry: the message as typed, its request words out",
              WebEvidence.typedOnlyQuery("Search the web for harbour fog bells") == "harbour fog bells"
                && WebEvidence.typedOnlyQuery("What's the latest on the harbour lights this week?") == "What's the latest on the harbour lights this week",
              WebEvidence.typedOnlyQuery("Search the web for harbour fog bells"))

        guard let pick = await webSafePick(store: store) else { t.row("1.10 · a Sample Library entry with a word of its own", false); return }
        let entry = pick.node, derived = pick.derived
        t.info("1.10 entry \(entry.id.prefix(8)) · derived word (\(derived.count) letters)")
        func setPrivate(_ on: Bool) {
            if let k = store.nodes.firstIndex(where: { $0.id == entry.id }) { store.nodes[k].isPrivate = on; store.registerCloudBoundary() }
        }
        defer { setPrivate(false) }

        // The scripted server model (27B: the model writes its own): its first step searches with a word from the entry's
        // text, then it answers.
        let fakeModel = "selftest-websafe:27b"
        SearchWriterStore.shared.debugAnswering = .init(route: .server, model: fakeModel, sizeB: 27)
        SearchWriterStore.shared.clear(route: .server, model: fakeModel)
        let scripted: (([[String: Any]], Int) -> AgentTurn) = { _, step in
            if step == 0 {
                let args = (try? JSONSerialization.data(withJSONObject: ["query": "\(derived) history"])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                return AgentTurn(content: "", toolCalls: [ToolCall(id: "call_0", name: AgentTools.webSearch, argumentsJSON: args)])
            }
            return AgentTurn(content: "Here is what I found.", toolCalls: [])
        }
        /// A chat whose first question read the entry (Apple's model, stub) — marked Private after, or not.
        func readChat(markPrivate: Bool) async -> (LibrarianState, ChatSession) {
            setPrivate(false)
            ChatSession.debugScriptedAgent = nil
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession()
            await lib.groundedSend(query: "What does \u{201C}\(entry.title)\u{201D} say?", store: store, chat: chat)
            if markPrivate { setPrivate(true) }
            return (lib, chat)
        }
        struct Turn { let spy: WebSpy; let tools: [[String]]; let outbound: Int; let answer: ChatSession.Message?; let rows: [ChatSession.ToolActivity] }
        func web(_ q: String, lib: LibrarianState, chat: ChatSession, scriptedModel: Bool = true) async -> Turn {
            let spy = WebSpy()
            WebSearchBackend.debugExecutor = spy
            ChatSession.debugScriptedAgent = scriptedModel ? scripted : nil
            ChatSession.debugTurnTools = []
            let from = CloudBoundary.debugOutbound.count, before = chat.messages.count
            lib.corpusAware = false
            await lib.debugWebOrPlainTurn(query: q, store: store, chat: chat)
            let added = Array(chat.messages.dropFirst(before))
            return Turn(spy: spy, tools: ChatSession.debugTurnTools, outbound: from,
                        answer: added.last { $0.role == .assistant }, rows: added.compactMap(\.activity))
        }
        func toolsText(_ tt: Turn) -> String { tt.tools.map { $0.isEmpty ? "none" : $0.joined(separator: "+") }.joined(separator: " | ") }
        let line = ChatSession.webWithheldLine

        // 1 · a Private entry in front: no tools on any step, the model's call isn't run, the line.
        var (lib, chat) = await readChat(markPrivate: true)
        let inFront = await chat.localPrivateInFront()
        t.row("1.10 · the chat's first answer read the entry, now Private: the predicate names it",
              inFront == [entry.id], "\(inFront.count)")
        let q1 = "What else is known about this?"
        let a = await web(q1, lib: lib, chat: chat)
        let aTyped = onlyTyped(a.outbound, typed: q1)
        t.row("1.10 · Private in front: no web tool listed on any step, the model's own search not run (AirPad's rule may search his words only), the line",
              a.tools.count >= 2 && a.tools.allSatisfy(\.isEmpty) && !a.spy.queries.contains { $0.contains(derived) } && aTyped.ok
                && a.answer?.appNote?.contains(line) == true,
              "tools \(toolsText(a)) · provider saw \(a.spy.queries) · line \(a.answer?.appNote != nil)")

        // 2 · his own ask: only the typed words (a rewrite that looks at the chat is stubbed with the entry's word).
        WebEvidence.debugRewrite = .some("\(derived) harbour fog bells")
        let ask = "Search the web for harbour fog bells"
        let b = await web(ask, lib: lib, chat: chat)
        let bTyped = onlyTyped(b.outbound, typed: ask)
        t.row("1.10 · \"Search the web for …\": the search goes with only the words typed (no rewrite), no tools, row \"Your words\", the line",
              b.spy.queries == ["harbour fog bells"] && bTyped.ok && b.tools.allSatisfy(\.isEmpty)
                && b.rows.contains { $0.asTyped == true && $0.detail == "harbour fog bells" } && b.answer?.appNote?.contains(line) == true,
              "provider saw \(b.spy.queries) · outbound \(bTyped.seen) · tools \(toolsText(b))")

        // 3 · AirPad's own rule ("latest"): the same, no carried subject, no year.
        let rule = "What's the latest on the harbour lights this week?"
        let c = await web(rule, lib: lib, chat: chat)
        let cTyped = onlyTyped(c.outbound, typed: rule)
        t.row("1.10 · AirPad's own first-search rule: only the typed words (the model-writes setting can't apply), no tools",
              c.spy.queries == [WebEvidence.typedOnlyQuery(rule)] && cTyped.ok && c.tools.allSatisfy(\.isEmpty),
              "provider saw \(c.spy.queries) · outbound \(cTyped.seen)")
        WebEvidence.debugRewrite = nil

        // 4 · a take-out does NOT lift it (the answers written with the entry are still carried).
        ChatReading.shared.drop(chat: chat.id, key: "entry:" + entry.id)
        let e = await web("What else is known about this?", lib: lib, chat: chat)
        let carried = chat.messages.contains { $0.role == .assistant && $0.text.contains("stub") }
        t.row("1.10 · after Take out: still no web tools (its earlier answer is still carried to the model), the line",
              e.tools.allSatisfy(\.isEmpty) && onlyTyped(e.outbound, typed: q1).ok && e.answer?.appNote?.contains(line) == true && carried,
              "tools \(toolsText(e))")

        // 5 · un-marked: the tools are back, the model's search runs (its words pass today's check), no line.
        setPrivate(false)
        let f = await web("What else is known about this?", lib: lib, chat: chat)
        t.row("1.10 · un-marked: the web tools are back and the model's search runs, no line",
              f.tools.first == [AgentTools.webSearch, AgentTools.fetchURL] && f.spy.queries == ["\(derived) history"]
                && f.answer?.appNote?.contains(line) != true,
              "tools \(toolsText(f)) · provider saw \(f.spy.queries)")

        // 6 · controls: the rule off (the code before 1.10) on the same Private chat; a chat that never read the entry.
        setPrivate(true)
        ChatSession.debugWebSafeOff = true
        let g = await web("What else is known about this?", lib: lib, chat: chat)
        ChatSession.debugWebSafeOff = false
        t.row("1.10 · control (rule off, the old code): the same Private chat lists the web tools and sends the model's word from the entry",
              g.tools.first == [AgentTools.webSearch, AgentTools.fetchURL] && g.spy.queries == ["\(derived) history"],
              "tools \(toolsText(g)) · provider saw \(g.spy.queries)")
        let fresh = ChatSession()
        let h = await web("What else is known about this?", lib: LibrarianState(), chat: fresh)
        t.row("1.10 · control: a chat that never read the entry (entry still Private) has the web tools, no line",
              h.tools.first == [AgentTools.webSearch, AgentTools.fetchURL] && h.answer?.appNote?.contains(line) != true,
              "tools \(toolsText(h))")
        // A new chat is the other lift: read nothing, so nothing Private in front.
        t.row("1.10 · a new chat is not held by the rule", (await fresh.localPrivateInFront()).isEmpty)

        // 7 · Apple's path (the app searches; the on-device rewrite would see the answers): only the typed words.
        (lib, chat) = await readChat(markPrivate: true)
        WebEvidence.debugRewrite = .some("\(derived) harbour lights")
        let i = await web(rule, lib: lib, chat: chat, scriptedModel: false)
        let iTyped = onlyTyped(i.outbound, typed: rule)
        t.row("1.10 · Apple's model, Private in front: the search goes with only the typed words (no rewrite), row \"Your words\", the line",
              i.spy.queries == [WebEvidence.typedOnlyQuery(rule)] && iTyped.ok && i.rows.contains { $0.asTyped == true }
                && i.answer?.appNote?.contains(line) == true,
              "provider saw \(i.spy.queries) · outbound \(iTyped.seen)")
        let j = await web(rule, lib: LibrarianState(), chat: ChatSession(), scriptedModel: false)
        t.row("1.10 · control (Apple, a chat that never read it): the rewrite's words are used, as before, no line",
              j.spy.queries.first?.hasPrefix("\(derived) harbour lights") == true && j.rows.allSatisfy { $0.asTyped == nil }
                && j.answer?.appNote?.contains(line) != true,
              "provider saw \(j.spy.queries)")
        WebEvidence.debugRewrite = nil
    }

    // MARK: - websafeserver (a real server: CC's Ollama)

    static func webSafeServer(store: CorpusStore, t: Rec) async {
        let d = UserDefaults.standard
        let saved = (enabled: d.object(forKey: WebSearchBackend.enabledKey), wiki: d.object(forKey: "WikipediaBaseURL"),
                     stub: d.object(forKey: "StubAnswerModels"))
        func put(_ v: Any?, _ k: String) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        defer {
            put(saved.enabled, WebSearchBackend.enabledKey); put(saved.wiki, "WikipediaBaseURL"); put(saved.stub, "StubAnswerModels")
            ChatSession.debugWebSafeOff = false; WebSearchBackend.debugExecutor = nil
        }
        guard d.string(forKey: "SearchWriterForce") == "model" else { t.row("1.10 server · run with -SearchWriterForce model", false); return }
        d.set(true, forKey: WebSearchBackend.enabledKey)
        d.set("http://127.0.0.1:9", forKey: "WikipediaBaseURL")
        d.removeObject(forKey: "StubAnswerModels")
        ModelRouter.chosenRoute = .endpoint
        await HostCatalog.shared.refresh()
        guard case .ollama(let ep) = ModelRouter.active else { t.row("1.10 server · the route is the server", false, ModelRouter.active.displayName); return }
        let model = d.string(forKey: "DebugEndpointModel") ?? "?"
        t.info("1.10 server · \(ep) · \(model)")
        guard let pick = await webSafePick(store: store) else { t.row("1.10 server · a Sample Library entry", false); return }
        let entry = pick.node
        func setPrivate(_ on: Bool) {
            if let k = store.nodes.firstIndex(where: { $0.id == entry.id }) { store.nodes[k].isPrivate = on; store.registerCloudBoundary() }
        }
        defer { setPrivate(false) }
        func readChat() async -> (LibrarianState, ChatSession) {
            setPrivate(false)
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession()
            await lib.groundedSend(query: "Summarise my entry \u{201C}\(entry.title)\u{201D} in two sentences.", store: store, chat: chat)
            return (lib, chat)
        }
        struct Turn { let spy: WebSpy; let bodies: [[String: Any]]; let outbound: Int; let answer: ChatSession.Message?; let rows: [ChatSession.ToolActivity]; let secs: Int }
        func web(_ q: String, lib: LibrarianState, chat: ChatSession) async -> Turn {
            let spy = WebSpy(); WebSearchBackend.debugExecutor = spy
            ChatSession.debugAgentBodies = []
            let from = CloudBoundary.debugOutbound.count, before = chat.messages.count, t0 = Date()
            lib.corpusAware = false
            await lib.debugWebOrPlainTurn(query: q, store: store, chat: chat)
            let added = Array(chat.messages.dropFirst(before))
            let bodies = ChatSession.debugAgentBodies.compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            return Turn(spy: spy, bodies: bodies, outbound: from, answer: added.last { $0.role == .assistant },
                        rows: added.compactMap(\.activity), secs: Int(Date().timeIntervalSince(t0)))
        }
        func toolNames(_ b: [String: Any]) -> [String] {
            ((b["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        }
        func shape(_ x: Turn) -> String {
            "\(x.bodies.count) requests, tools " + x.bodies.map { b in b["tools"] == nil ? "none" : toolNames(b).joined(separator: "+") }.joined(separator: " | ")
                + " · provider saw \(x.spy.queries) · \(x.secs) s · answer \(x.answer?.text.count ?? -1) chars"
        }
        let line = ChatSession.webWithheldLine

        var (lib, chat) = await readChat()
        let readIt = ChatReading.shared.record(chat.id)?.questions.first?.reads.contains { $0.id == entry.id } == true
        t.row("1.10 server · the first question read the entry (\(model) answered)", readIt
              && chat.messages.last?.role == .assistant, "answer \(chat.messages.last?.text.count ?? -1) chars")
        setPrivate(true)
        let q1 = "What else could I read about this subject?"
        let a = await web(q1, lib: lib, chat: chat)
        t.row("1.10 server · Private in front: no \"tools\" in any request sent, any search only his typed words, the line",
              !a.bodies.isEmpty && a.bodies.allSatisfy { $0["tools"] == nil } && onlyTyped(a.outbound, typed: q1).ok
                && a.answer?.appNote?.contains(line) == true, shape(a))
        let ask = "Search the web for harbour fog bells"
        let b = await web(ask, lib: lib, chat: chat)
        let bTyped = onlyTyped(b.outbound, typed: ask)
        t.row("1.10 server · \"Search the web for …\": only the typed words sent, no tools in the requests, \"Your words\", the line",
              b.spy.queries == ["harbour fog bells"] && bTyped.ok && !b.bodies.isEmpty && b.bodies.allSatisfy { $0["tools"] == nil }
                && b.rows.contains { $0.asTyped == true } && b.answer?.appNote?.contains(line) == true,
              shape(b) + " · outbound \(bTyped.seen)")
        ChatReading.shared.drop(chat: chat.id, key: "entry:" + entry.id)
        let c = await web("What else could I read about this subject?", lib: lib, chat: chat)
        t.row("1.10 server · after Take out: still no tools (the answers written from it are still in the request)",
              !c.bodies.isEmpty && c.bodies.allSatisfy { $0["tools"] == nil } && c.answer?.appNote?.contains(line) == true, shape(c))
        // The old code (rule off) on the same chat: the tools are listed.
        ChatSession.debugWebSafeOff = true
        let g = await web("What else could I read about this subject?", lib: lib, chat: chat)
        ChatSession.debugWebSafeOff = false
        t.row("1.10 server · control (rule off, the old code): the same request lists web_search and fetch_url",
              g.bodies.first.map(toolNames) == [AgentTools.webSearch, AgentTools.fetchURL], shape(g))
        setPrivate(false)
        let f = await web("What else could I read about this subject?", lib: lib, chat: chat)
        t.row("1.10 server · un-marked: the tools are back, no line",
              f.bodies.first.map(toolNames) == [AgentTools.webSearch, AgentTools.fetchURL] && f.answer?.appNote?.contains(line) != true, shape(f))
        // Control chat: the same first question, the entry never marked.
        (lib, chat) = await readChat()
        let h = await web("What else could I read about this subject?", lib: lib, chat: chat)
        t.row("1.10 server · control: the same chat without the Private mark gets the tools, no line",
              h.bodies.first.map(toolNames) == [AgentTools.webSearch, AgentTools.fetchURL] && h.answer?.appNote?.contains(line) != true, shape(h))
    }

    // MARK: - webcanary (inside `canary`): nothing derived from a Private entry in any search request

    static func webCanary(store: CorpusStore, t: Rec, privateIDs: [String]) async {
        let d = UserDefaults.standard
        let saved = (enabled: d.object(forKey: WebSearchBackend.enabledKey), wiki: d.object(forKey: "WikipediaBaseURL"),
                     stub: d.object(forKey: "StubAnswerModels"), route: ModelRouter.chosenRoute)
        func put(_ v: Any?, _ k: String) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        defer {
            put(saved.enabled, WebSearchBackend.enabledKey); put(saved.wiki, "WikipediaBaseURL"); put(saved.stub, "StubAnswerModels")
            ModelRouter.chosenRoute = saved.route
            ChatSession.debugScriptedAgent = nil; ChatSession.debugWebSafeOff = false
            WebSearchBackend.debugExecutor = nil; WebEvidence.debugRewrite = nil; SearchWriterStore.shared.debugAnswering = nil
            PrivateEntries.shared.debugSetRevealed(false)
        }
        d.set(true, forKey: WebSearchBackend.enabledKey)
        d.set("http://127.0.0.1:9", forKey: "WikipediaBaseURL")
        d.set("apple", forKey: "StubAnswerModels")
        ModelRouter.chosenRoute = nil
        PrivateEntries.shared.debugSetRevealed(true)   // the local model reads the Private entry (shown)
        // What counts as derived: the entry's id, its canary title token and title words, and its text's words that no
        // public entry has (what an answer or a rewrite would carry from it).
        var publicWords = Set<String>()
        for n in store.nodes where !n.isMeta && !privateIDs.contains(n.id) {
            publicWords.formUnion(webWords(n.title + " " + (await store.readInFullText(nodeID: n.id))))
        }
        var derived: [String: Set<String>] = [:]
        for id in privateIDs {
            guard let n = store.nodes.first(where: { $0.id == id }) else { continue }
            derived[id] = Set(webWords(n.title + " " + (await store.readInFullText(nodeID: id))).filter { $0.count >= 5 && !publicWords.contains($0) })
                .union(["qx7"])
        }
        SearchWriterStore.shared.debugAnswering = .init(route: .server, model: "selftest-canary:27b", sizeB: 27)
        SearchWriterStore.shared.clear(route: .server, model: "selftest-canary:27b")
        let asks = ["What else is known about this?", "Search the web for harbour fog bells", "What's the latest on the harbour lights this week?",
                    "And what about its history?"]
        var requests = 0, leaks = 0, notTyped = 0, controlLeaks = 0, notes: [String] = []
        func run(off: Bool) async -> (requests: Int, leaks: Int, notTyped: Int) {
            var r = 0, l = 0, nt = 0
            for (k, id) in privateIDs.prefix(off ? 2 : 6).enumerated() {
                guard let n = store.nodes.first(where: { $0.id == id }), let words = derived[id], let w = words.sorted().first(where: { $0 != "qx7" }) else { continue }
                for scripted in [true, false] {   // the server's loop (the model writes its own) · Apple's path (the app's search)
                    ChatSession.debugScriptedAgent = nil
                    let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
                    let chat = ChatSession()
                    await lib.groundedSend(query: "What does \u{201C}\(n.title.replacingOccurrences(of: #" QX7-CANARY-\d+"#, with: "", options: .regularExpression))\u{201D} say?",
                                           store: store, chat: chat)
                    ChatSession.debugWebSafeOff = off
                    for q in asks {
                        let spy = WebSpy(); WebSearchBackend.debugExecutor = spy
                        // The model's words and the rewrite's both carry the entry's word (what the answers would lead to).
                        ChatSession.debugScriptedAgent = scripted ? { _, step in
                            step == 0 ? AgentTurn(content: "", toolCalls: [ToolCall(id: "call_0", name: AgentTools.webSearch,
                                                                                    argumentsJSON: "{\"query\":\"\(w) \(k)\"}")])
                                      : AgentTurn(content: "Here is what I found.", toolCalls: []) } : nil
                        WebEvidence.debugRewrite = .some("\(w) news")
                        let from = CloudBoundary.debugOutbound.count
                        lib.corpusAware = false
                        await lib.debugWebOrPlainTurn(query: q, store: store, chat: chat)
                        for c in CloudBoundary.debugOutbound.dropFirst(from) where c.sent && c.name != AgentTools.fetchURL {
                            r += 1
                            let qw = Set(webWords(c.words))
                            if !qw.isDisjoint(with: words.subtracting(webWords(q))) {
                                l += 1; if !off, notes.count < 4 { notes.append("\(scripted ? "server" : "apple") \"\(q.prefix(20))\"") }
                            }
                            if !qw.isSubset(of: Set(webWords(q))) { nt += 1 }
                        }
                    }
                    ChatSession.debugWebSafeOff = false
                }
            }
            return (r, l, nt)
        }
        (requests, leaks, notTyped) = await run(off: false)
        let control = await run(off: true)
        controlLeaks = control.leaks
        t.info("web canary: \(requests) search / Wikipedia requests sent after a local model read a Private entry · control (rule off) \(control.requests), \(controlLeaks) derived")
        t.row("web canary: 0 search / Wikipedia requests carry anything derived from a Private entry; every one only words typed in its message",
              leaks == 0 && notTyped == 0 && requests >= 20, "\(leaks) derived, \(notTyped) not typed, of \(requests)" + (notes.isEmpty ? "" : " · " + notes.joined(separator: " | ")))
        t.row("web canary: control — with the rule off the same turns DO send words derived from the entry (the scan can see a leak)",
              controlLeaks >= 4, "\(controlLeaks) of \(control.requests)")
    }
    /// `webcanary` alone: every third Sample Library entry marked Private (up to six), the web canary, put back.
    static func webCanaryAlone(store: CorpusStore, t: Rec) async {
        let room = store.nodes.filter { !$0.isMeta && store.sampleNodeIDs.contains($0.id) }
        var ids: [String] = []
        for (i, n) in room.enumerated() where i % 3 == 1 && ids.count < 6 {
            if let k = store.nodes.firstIndex(where: { $0.id == n.id }) { store.nodes[k].isPrivate = true; ids.append(n.id) }
        }
        store.registerCloudBoundary()
        defer { for id in ids { if let k = store.nodes.firstIndex(where: { $0.id == id }) { store.nodes[k].isPrivate = false } } }
        guard ids.count >= 4 else { t.row("web canary: Sample Library entries to mark Private", false, "\(ids.count)"); return }
        await webCanary(store: store, t: t, privateIDs: ids)
    }
}
#endif
