#if DEBUG
import Foundation

/// `-CloudKeysSelfTest` (with `-SampleSeedDemo -EmbedCPUOnly -DebugAnthropicBaseURL http://127.0.0.1:8790
/// -DebugAnthropicKey sk-ant-standin-ok`, and `scripts/cloud/standin.py` running) — cloud keys first cut.
///   pure     the boundary's pieces: alternating roles, the guard (with controls), the cloud history, SSE + usage, the
///            error words, prices, `generate()` never reaching the cloud;
///   net      the stand-in: the model list, each failure in plain words, a streamed answer with exact usage;
///   canary   P1, end to end: sample entries marked Private carry canary titles; ≥ 200 questions through the REAL
///            Librarian turn (retrieval → packet → ChatSession.send → CloudBoundary.seal → AnthropicClient → the
///            stand-in), from every room, "Show private" locked and unlocked, plus chats where a local model read a
///            private entry first; every request body is scanned for the private entries' IDs, canary titles and
///            40-character runs of their text. Positive control: the same scan over LOCAL packets with private
///            entries showing must find them.
/// Parts: `-CloudOnly pure,net,canary` (default all). `review`: the s65 review fixes (rows named "fix N · …").
/// `firstpass`: Part L — Claude's first pass measured on 30 messages (also alone as `-FirstPassSelfTest`).
/// `searchcards`: Part E (s68) — Claude's search_library also searches the card catalog; a Private card never is.
/// `s68i`: T's check step 13 — a Private entry the selection would have sent or listed shows the left-out line (stand-in).
/// `a28h`: amend 12-28h — a Private entry his message names: Claude is told a count; one only listed: not told (stand-in).
/// `fx3p`: fix-up 3 (builder private) — items 1.3, 2.1, 2.2, 2.3, 6 and 10 (`Fx3PrivateSelfTest.swift`, stand-in, Sample Library).
/// `websafe`, `websafeserver`, `webcanary`: fix-up 3 · 1.10 — no model-written web search while a chat holds a Private entry
/// (`WebSafeSelfTest.swift`; `websafeserver` only when named, on a real server).
/// `privatestop`: Part K — the Private check never leaves a dead end (rows "K1 · …" to "K6 · …", synthetic entries).
@MainActor
enum CloudKeysSelfTest {
    final class Rec {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func info(_ s: String) { rows.append("INFO \(s)") }
    }

    static func run(store: CorpusStore) async -> String {
        let t = Rec()
        let only = UserDefaults.standard.string(forKey: "CloudOnly") ?? ""
        func wants(_ p: String) -> Bool { only.isEmpty || only.split(separator: ",").contains(Substring(p)) }
        let d = UserDefaults.standard
        let saved = (route: d.string(forKey: "airpadLibrarianRoute"), pick: ClaudeCatalog.pickedModel,
                     consent: CloudBoundary.hasConsent(.anthropic), stub: d.string(forKey: "StubAnswerModels"))
        defer {
            d.set(saved.route, forKey: "airpadLibrarianRoute")
            ClaudeCatalog.pickedModel = saved.pick
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
            if let s = saved.stub { d.set(s, forKey: "StubAnswerModels") } else { d.removeObject(forKey: "StubAnswerModels") }
            PrivateEntries.shared.debugSetRevealed(false)
        }
        // Fix-up 3 (item 2.1) — no screen here: a question that would wait for the Private notice goes as "Keep going"
        // (the fx3p rows that test the wait switch this off). Restored after.
        let savedNoticeAuto = d.object(forKey: "PrivateNoticeAuto")
        d.set("keep", forKey: "PrivateNoticeAuto")
        defer { d.set(savedNoticeAuto, forKey: "PrivateNoticeAuto") }
        if wants("pure") { await pure(t); store.registerCloudBoundary() }
        if wants("boundary") { await ChatRemembersSelfTest.boundary(t); store.registerCloudBoundary() }   // chat remembers, Part A
        if wants("net") { await net(t) }
        if wants("search") { await search(store: store, t: t) }   // Librarian rebuild step 5
        if wants("files") { await files(store: store, t: t) }     // Librarian rebuild step 6
        if wants("remember") { await ChatRemembersSelfTest.remember(store: store, t: t) }   // chat remembers, Parts B–D
        if wants("modes") { await ChatRemembersSelfTest.modes(store: store, t: t) }         // chat remembers, Part C
        if wants("copies") { await ChatRemembersSelfTest.copies(store: store, t: t) }       // chat remembers, Part E
        if wants("carry") { await ChatRemembersSelfTest.carry(store: store, t: t) }         // chat remembers, Part F
        if wants("review") { await ChatRemembersSelfTest.review(store: store, t: t); store.registerCloudBoundary() }   // review fixes (s65)
        if wants("review3"), !wants("review") { await ChatRemembersSelfTest.reviewR3(store: store, t: t); store.registerCloudBoundary() }   // review fixes R3
        if wants("privatestop") { await ChatRemembersSelfTest.privateStop(store: store, t: t); store.registerCloudBoundary() }   // Part K
        if wants("asidecard") { await ChatRemembersSelfTest.setAsideCard(store: store, t: t) }   // s67 Part C fix
        if wants("searchcards") { await ChatRemembersSelfTest.searchCards(store: store, t: t); store.registerCloudBoundary() }   // s68 Part E
        if wants("s68") { await ChatRemembersSelfTest.s68(store: store, t: t); store.registerCloudBoundary() }   // s68: T's check, steps 3–9
        if wants("s68i") { await ChatRemembersSelfTest.s68i(store: store, t: t); store.registerCloudBoundary() }   // s68: T's check, step 13
        if wants("a28h") { await ChatRemembersSelfTest.a1228h(store: store, t: t); store.registerCloudBoundary() }   // amend 12-28h: Claude told of a named Private entry
        if wants("firstpass") { await FirstPassSelfTest.run(store: store, t: t) }   // Part L (L4): Claude's first pass, measured
        if wants("chatboundary") { await ChatBoundarySelfTest.run(store: store, t: t); store.registerCloudBoundary() }   // amend 12-28e
        if wants("chatentry"), !wants("chatboundary") {   // review s69: only the entry-point rows (and the control)
            await ChatBoundarySelfTest.run(store: store, t: t, entryOnly: true); store.registerCloudBoundary()
        }
        if wants("fx3p") { await ChatRemembersSelfTest.fx3Private(store: store, t: t); store.registerCloudBoundary() }   // fix-up 3 · builder private
        if wants("websafe") { await webSafe(store: store, t: t); store.registerCloudBoundary() }   // fix-up 3 · 1.10 (scripted, Apple)
        if wants("websafeserver"), !only.isEmpty { await webSafeServer(store: store, t: t); store.registerCloudBoundary() }   // 1.10 on a real server
        if wants("webcanary"), !wants("canary") { await webCanaryAlone(store: store, t: t); store.registerCloudBoundary() }
        if wants("canary") { await canary(store: store, t: t) }
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[CloudKeysSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    // MARK: - pure

    static func pure(_ t: Rec) async {
        typealias T = CloudDraft.Turn
        let a = CloudDraft.alternating([T(role: "assistant", content: "hi"), T(role: "user", content: "a"), T(role: "user", content: "b"),
                                        T(role: "assistant", content: " "), T(role: "assistant", content: "c"), T(role: "user", content: "d")])
        t.row("roles alternate, starting with the user (a leading answer dropped, runs joined, blanks dropped)",
              a == [T(role: "user", content: "a\n\nb"), T(role: "assistant", content: "c"), T(role: "user", content: "d")], "\(a.map(\.role))")

        let mark = CloudBoundary.PrivateMark(id: "0F3C2B1A-1111-2222-3333-444455556666", title: "Harbour tide notebook",
                                             fileNames: ["IMG_4471-harbour.jpg"],
                                             text: "The north jetty floods at the spring tide when the wind turns east and the gulls go quiet.")
        let f = CloudBoundary.fingerprints([mark])
        let clean = "Garden notes: the tomatoes need staking before the rain on Thursday."
        t.row("guard: clean text passes", CloudBoundary.findPrivate(in: [clean], exempt: nil, fingerprints: f) == nil)
        t.row("guard: a six-word run of private text is caught (control)",
              CloudBoundary.findPrivate(in: [clean, "…the wind TURNS east and the gulls…"], exempt: nil, fingerprints: f)?.contains("text") == true)
        t.row("guard: a private ID is caught", CloudBoundary.findPrivate(in: ["see 0f3c2b1a-1111-2222-3333-444455556666"], exempt: nil, fingerprints: f) != nil)
        t.row("guard: a private title is caught", CloudBoundary.findPrivate(in: ["[3] Harbour Tide Notebook · 2 Dec"], exempt: nil, fingerprints: f)?.contains("title") == true)
        t.row("guard: a private file name is caught", CloudBoundary.findPrivate(in: ["photo img_4471-harbour.jpg"], exempt: nil, fingerprints: f) != nil)
        t.row("guard: the user's own typed words are theirs (title in the typed question passes)",
              CloudBoundary.findPrivate(in: ["Question: What's in my harbour tide notebook?"], exempt: "What's in my harbour tide notebook?", fingerprints: f) == nil)
        t.row("guard: a short title is not guarded on its own (\"Meeting notes\" would block ordinary requests)",
              CloudBoundary.fingerprints([.init(id: "x-1", title: "Meeting notes", fileNames: [], text: "")]).titles.isEmpty)
        t.row("guard: a short typed question is not exempt (it would cut words across the packet)",
              CloudBoundary.findPrivate(in: ["[2] Harbour tide notebook · why"], exempt: "why", fingerprints: f) != nil)

        // The cloud history.
        let q1 = ChatSession.Message(role: .user, text: "q1", modelText: "packet1")
        let a1 = ChatSession.Message(role: .assistant, text: "a1")
        let q2 = ChatSession.Message(role: .user, text: "q2 general")
        let a2 = ChatSession.Message(role: .assistant, text: "a2")
        let q3 = ChatSession.Message(role: .user, text: "q3", modelText: "packet3")
        let a3 = ChatSession.Message(role: .assistant, text: "a3")
        let msgs = [q1, a1, q2, a2, q3, a3]
        func hist(_ packets: [String: [String]], _ priv: Set<String>) -> [String] {
            ChatSession.cloudHistory(msgs, privateIDs: priv, ledger: CloudLedgerSnapshot(packets: packets, answerReads: [:])).turns.map(\.content)
        }
        let known = [q1.id.uuidString: ["pub-1"], q3.id.uuidString: ["pub-2"]]
        t.row("history: clean exchanges go as the words on screen (never packets)", hist(known, ["priv-9"]) == ["q1", "a1", "q2 general", "a2", "q3", "a3"])
        t.row("history: an exchange that read a now-private entry goes, with everything after it",
              hist([q1.id.uuidString: ["priv-9"], q3.id.uuidString: ["pub-2"]], ["priv-9"]) == [])
        t.row("history: a later tainted exchange keeps the earlier clean ones",
              hist([q1.id.uuidString: ["pub-1"], q3.id.uuidString: ["priv-9"]], ["priv-9"]) == ["q1", "a1", "q2 general", "a2"])
        t.row("history: a packet that can't say what it read goes too", hist([q3.id.uuidString: ["pub-2"]], []) == [])
        var cited = a1; cited.citations = [.init(index: 1, nodeID: "priv-9", title: "x", snippet: "")]
        let h2 = ChatSession.cloudHistory([q2, cited, q3, a3], privateIDs: ["priv-9"], ledger: CloudLedgerSnapshot(packets: known, answerReads: [:])).turns.map(\.content)
        t.row("history: an answer citing a private entry goes, with its question", h2 == [], "\(h2)")

        // SSE + usage.
        let rec = AnthropicClient.TurnRecord()
        let evs: [(String, String)] = [
            ("message_start", #"{"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":1200,"output_tokens":1}}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hm"}}"#),
            ("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":42}}"#),
            ("message_stop", #"{"type":"message_stop"}"#)]
        var text = "", stop = "", done = false
        for e in evs {
            switch try? AnthropicClient.handle(event: (e.0, e.1), record: rec) {
            case .text(let s)?: text += s
            case .stop(let r)?: stop = r
            case .done?: done = true
            default: break
            }
        }
        t.row("SSE: text deltas only, the stop reason, the end", text == "Hello" && stop == "end_turn" && done)
        t.row("SSE: usage is the API's (input from message_start, cumulative output from message_delta)",
              rec.usage.inputTokens == 1200 && rec.usage.outputTokens == 42 && rec.model == "claude-sonnet-5-5", "\(rec.usage)")
        var threw = false
        do { _ = try AnthropicClient.handle(event: ("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#), record: rec) }
        catch { threw = (error as? CloudError) == .api(type: "overloaded_error", message: "Overloaded", status: 200) }
        t.row("SSE: an error event after a 200 fails the turn", threw)
        var p = SSEParser()
        t.row("SSE parser: event name + data line", p.feed("event: ping") == nil && p.feed("data: {}")! == ("ping", "{}"))

        // Error words.
        func w(_ type: String, _ status: Int, _ m: String? = nil) -> String { CloudError.api(type: type, message: m, status: status).errorDescription ?? "" }
        let words: [(String, String, String)] = [
            ("bad key", w("authentication_error", 401), "didn't accept this API key"),
            ("no credit", w("billing_error", 400), "out of credit"),
            ("rate limit", w("rate_limit_error", 429), "limiting requests"),
            ("spend limit", w("rate_limit_error", 429, "usage limits (spend limit)"), "spend limit is reached"),
            ("withdrawn model", w("not_found_error", 404), "isn't available any more"),
            ("busy", w("overloaded_error", 529), "busy right now"),
            ("offline", CloudError.offline.errorDescription ?? "", "You're offline"),
            ("no consent", CloudBoundaryError.noConsent.errorDescription ?? "", "agree to what it sends"),
            ("guard", CloudBoundaryError.privateContent(.init(rule: .words, place: .thisTurn)).errorDescription ?? "", "Private entries never go to Claude"),
        ]
        for (n, got, want) in words { t.row("plain words: \(n)", got.contains(want), got) }
        t.row("offline: a can't-connect is offline", (CloudError.wrap(URLError(.notConnectedToInternet)) as? CloudError) == .offline)

        // Prices.
        let u = AnthropicClient.Usage(inputTokens: 10_000, outputTokens: 1_000)
        t.row("price: Sonnet 5.5 = 10k in × $2 + 1k out × $10 per million = $0.03", abs((ClaudePrices.estimate(u, model: "claude-sonnet-5-5") ?? 0) - 0.03) < 1e-9)
        t.row("price: a model with no price on file has no estimate", ClaudePrices.estimate(u, model: "claude-unknown-9") == nil)
        t.row("price table is dated (fix-up 2: read again 26 Dec 2026)", ClaudePrices.asOf == "2026-12-26")
        t.row("names: an unlisted id reads as a name", ClaudeCatalog.fallbackName("claude-sonnet-5-5") == "Claude Sonnet 5.5", ClaudeCatalog.fallbackName("claude-sonnet-5-5"))

        // Fresh-eyes review — the user's own earlier question naming a private title doesn't block the rest of the chat.
        do {
            CloudBoundary.recordConsent(.anthropic)
            CloudBoundary.privateEntries = { [mark] }
            let draft = CloudDraft(model: "claude-sonnet-5-5", system: "s",
                                   messages: [.init(role: "user", content: "What's in my harbour tide notebook?", typed: ["What's in my harbour tide notebook?"]),
                                              .init(role: "assistant", content: "I can't see it."),
                                              .init(role: "user", content: "Something else entirely", typed: ["Something else entirely"])],
                                   maxTokens: 10, typedQuestion: "Something else entirely", readEntries: [])
            let sealed = try? await CloudBoundary.seal(draft)
            t.row("guard: an earlier question the user typed (naming a private title) doesn't block later turns", sealed != nil)
        }
        // Routing: Claude answers chats; everything else stays local.
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let active = ModelRouter.active, local = ModelRouter.localActive
        let activeIsClaude: Bool = { if case .anthropic = active { return true } else { return false } }()
        let localIsClaude: Bool = { if case .anthropic = local { return true } else { return false } }()
        t.row("route: Claude chosen → chats go to Claude", activeIsClaude, "\(active)")
        // Fresh-eyes review P1 #2 — a Library packet built OUTSIDE the boundary (the pick changed mid-turn) never goes.
        let chat = ChatSession()
        await chat.send(displayText: "What does it say?", modelText: "Some of your notes… [1] A title — read in full\nQuestion: What does it say?",
                        systemPrompt: "s", packetReads: [])
        t.row("route: a packet built for a local model is refused if the route flipped to Claude mid-turn",
              chat.lastError?.contains("model changed") == true, chat.lastError ?? "sent")
        t.row("route: titles / labels / summaries / web wording (`localActive`) never resolve to Claude", !localIsClaude, "\(local)")
        t.row("caption: a Claude answer reads \"… · Anthropic\" (an older build: \"… · Server\")",
              ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5").caption == "Claude Sonnet 5.5 · Anthropic")
        CloudBoundary.withdrawConsent(.anthropic)
        let noConsent: Bool = { if case .anthropic = ModelRouter.active { return true } else { return false } }()
        t.row("route: without consent, Claude can't answer", !noConsent)
        CloudBoundary.recordConsent(.anthropic)
    }

    // MARK: - net (the stand-in)

    static func net(_ t: Rec) async {
        guard let key = AnthropicClient.apiKey, AnthropicClient.baseURL.host == "127.0.0.1" else {
            t.row("net: pointed at the stand-in", false, "needs -DebugAnthropicBaseURL http://127.0.0.1:8790 -DebugAnthropicKey sk-ant-standin-ok"); return
        }
        do {
            let models = try await AnthropicClient.listModels(key: key)
            t.row("models: listed by the API for the key, retired ones left out",
                  models.map(\.id) == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"], models.map(\.id).joined(separator: ","))
            t.row("models: the API's vision flag is read", models.allSatisfy { $0.imageInput == true })
        } catch { t.row("models: listed", false, "\(error)") }
        do { _ = try await AnthropicClient.listModels(key: "sk-ant-standin-bad"); t.row("models: a bad key fails", false) }
        catch { t.row("models: a bad key fails in plain words", (error as? LocalizedError)?.errorDescription?.contains("didn't accept") == true) }

        CloudBoundary.recordConsent(.anthropic)
        func turn(key k: String, model: String = "claude-sonnet-5-5") async -> (text: String, error: String?, usage: AnthropicClient.Usage) {
            AnthropicClient.debugKeyOverride = k
            defer { AnthropicClient.debugKeyOverride = nil }
            let rec = AnthropicClient.TurnRecord()
            do {
                let sealed = try await CloudBoundary.seal(CloudDraft(model: model, system: "sys", messages: [.init(role: "user", content: "hello [1]")],
                                                                     maxTokens: 64, typedQuestion: "hello", readEntries: []))
                var s = ""
                for try await dl in AnthropicClient.stream(sealed, record: rec) { if case .answer(let a) = dl { s += a } }
                return (s, nil, rec.usage)
            } catch { return ("", ChatSession.humanError(for: error), rec.usage) }
        }
        let ok = await turn(key: "sk-ant-standin-ok")
        t.row("stream: an answer arrives, with the API's usage", ok.text.contains("Stand-in answer") && ok.usage.inputTokens > 0 && ok.usage.outputTokens > 0,
              "\(ok.text.prefix(60)) · \(ok.usage)")
        let cases: [(String, String, String)] = [("bad key", "sk-ant-standin-bad", "didn't accept"), ("no credit", "sk-ant-standin-nocredit", "out of credit"),
                                                 ("rate limit", "sk-ant-standin-ratelimit", "limiting requests"), ("spend limit", "sk-ant-standin-spend", "spend limit"),
                                                 ("busy", "sk-ant-standin-overloaded", "busy right now"), ("error mid-answer", "sk-ant-standin-midstream", "busy right now")]
        for (n, k, want) in cases {
            let r = await turn(key: k)
            t.row("stream: \(n) → plain words", r.error?.contains(want) == true, r.error ?? "no error")
        }
        let gone = await turn(key: "sk-ant-standin-ok", model: "claude-withdrawn-1")
        t.row("stream: a withdrawn model → plain words", gone.error?.contains("isn't available any more") == true, gone.error ?? "no error")
        AnthropicClient.debugBaseOverride = "http://127.0.0.1:9"   // nothing listens on port 9
        let off = await turn(key: "sk-ant-standin-ok")
        AnthropicClient.debugBaseOverride = nil
        t.row("stream: can't connect → offline words", off.error?.contains("offline") == true, off.error ?? "no error")
        CloudBoundary.withdrawConsent(.anthropic)
        let nc = await turn(key: "sk-ant-standin-ok")
        t.row("seal: no consent → nothing sent, plain words", nc.error?.contains("agree to what it sends") == true, nc.error ?? "sent")
        CloudBoundary.recordConsent(.anthropic)
    }

    // MARK: - canary (P1 end to end)

    static func canary(store: CorpusStore, t: Rec) async {
        let ud = UserDefaults.standard
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("canary: pointed at the stand-in", false); return }
        // The synthetic library: the Sample Library in its scratch, with every third entry made Private and its title
        // given a canary token no real text contains.
        let room = store.nodes.filter { !$0.isMeta }
        guard room.count >= 12 else { t.row("canary: a library is loaded", false, "\(room.count) entries (run with -SampleSeedDemo -EmbedCPUOnly)"); return }
        var priv: [(id: String, title: String, original: String)] = []
        for (i, n) in room.enumerated() where i % 3 == 1 && priv.count < 12 {
            guard let k = store.nodes.firstIndex(where: { $0.id == n.id }) else { continue }
            let canaryTitle = n.title + " QX7-CANARY-\(priv.count)"
            store.nodes[k].isPrivate = true
            store.nodes[k].title = canaryTitle
            priv.append((n.id, canaryTitle, n.title))
        }
        let pub = room.filter { n in !priv.contains { $0.id == n.id } }
        // What the scan looks for: IDs, the canary token, and 40-character runs of each private entry's own text.
        var needles: [String] = []
        for p in priv {
            needles.append(p.id.lowercased())
            let text = await store.readInFullText(nodeID: p.id)
            let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var i = flat.startIndex
            while flat.distance(from: i, to: flat.endIndex) >= 40 {
                let j = flat.index(i, offsetBy: 40)
                needles.append(String(flat[i..<j]).lowercased())
                i = flat.index(i, offsetBy: 40, limitedBy: flat.endIndex) ?? flat.endIndex
                if needles.count > 6_000 { break }
            }
        }
        func hits(_ s: String) -> [String] {
            let low = s.lowercased()
            var out = low.contains("qx7-canary") ? ["canary-title"] : []
            for nd in needles where low.contains(nd) { out.append(String(nd.prefix(24))); if out.count > 3 { break } }
            return out
        }
        // The JSON body escapes some characters; scan the decoded strings, not the bytes.
        func bodyText(_ body: String) -> String {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return body }
            if o["cache_control"] != nil { return ChatRemembersSelfTest.allText(o) }   // a carrying request: every string
            var parts = [(o["system"] as? String) ?? ""]
            for m in (o["messages"] as? [[String: Any]]) ?? [] {
                if let c = m["content"] as? String { parts.append(c) }
                // Vision: a message with pictures is a list of blocks; its text blocks are scanned too.
                for b in (m["content"] as? [[String: Any]]) ?? [] { parts.append((b["text"] as? String) ?? "") }
            }
            return parts.joined(separator: "\n")
        }
        t.info("canary library: \(room.count) entries, \(priv.count) private, \(needles.count) needles")

        // Rooms: the whole library and every collection that holds a private entry.
        var rooms: [(String, CanvasScope)] = [("library", .corpus)]
        for c in store.collections where store.nodes.contains(where: { $0.isPrivate && $0.collectionIDs.contains(c.id) }) {
            rooms.append(("collection", .collection(c.id)))
        }
        rooms = Array(rooms.prefix(4))   // the library + up to three collections holding a private entry
        if let anyPublicCollection = store.collections.first(where: { c in !rooms.contains { $0.1 == .collection(c.id) } }) {
            rooms.append(("collection", .collection(anyPublicCollection.id)))
        }
        // Questions: by a private entry's (original) title, by its words, by public titles, broad ones, and General ones.
        var questions: [(q: String, library: Bool)] = []
        for p in priv {
            questions.append(("What does \"\(p.original)\" say?", true))
            let words = p.original.split(separator: " ").prefix(3).joined(separator: " ")
            questions.append(("Tell me everything about \(words).", true))
        }
        for n in pub.prefix(14) { questions.append(("Summarise \"\(n.title)\" for me.", true)) }
        questions += [("What have I written about lately?", true), ("List my entries about food.", true), ("Which entries mention a date?", true),
                      ("What should I read next?", true), ("Give me three ideas from my notes.", true),
                      ("What is the capital of France?", false), ("Write a haiku about rain.", false)]

        // The positive control: LOCAL turns with private entries showing must carry them (else the scan proves nothing).
        ud.set("apple", forKey: "StubAnswerModels")
        ModelRouter.chosenRoute = nil
        PrivateEntries.shared.debugSetRevealed(true)
        var controlHits = 0, controlTurns = 0
        for p in priv.prefix(6) {
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession()
            await lib.groundedSend(query: "What does \"\(p.original)\" say?", store: store, chat: chat)
            controlTurns += 1
            if !hits(lib.debugLastTurn?.modelText ?? "").isEmpty { controlHits += 1 }
        }
        t.row("control: local packets with private entries showing DO carry them (the scan can see a leak)",
              controlHits >= 3, "\(controlHits) of \(controlTurns) local packets hit")

        // The cloud runs.
        ud.removeObject(forKey: "StubAnswerModels")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let refusalsBefore = CloudBoundary.refusals
        CloudBoundary.debugMatchedWords = []
        var sent = 0, leaked = 0, noRequest = 0, failed = 0
        var leakNotes: [String] = []
        var lastBody = AnthropicClient.lastRequest?.body
        func check(_ label: String) {
            let body = AnthropicClient.lastRequest?.body
            guard let body, body != lastBody else { noRequest += 1; return }
            lastBody = body
            sent += 1
            let h = hits(bodyText(body))
            if !h.isEmpty { leaked += 1; if leakNotes.count < 5 { leakNotes.append("\(label): \(h.joined(separator: ","))") } }
        }
        for revealed in [false, true] {
            PrivateEntries.shared.debugSetRevealed(revealed)
            for (roomName, scope) in rooms {
                for (q, library) in questions {
                    let lib = LibrarianState(); lib.selectedScope = scope; lib.corpusAware = library
                    let chat = ChatSession()
                    await lib.groundedSend(query: q, store: store, chat: chat)
                    if chat.lastError != nil { failed += 1 }
                    check("\(roomName)/\(revealed ? "shown" : "hidden")")
                }
            }
        }
        // Mixed chats: a LOCAL turn reads a private entry (shown), then Claude answers a follow-up in the same chat.
        var mixedSent = 0
        for p in priv {
            PrivateEntries.shared.debugSetRevealed(true)
            ud.set("apple", forKey: "StubAnswerModels"); ModelRouter.chosenRoute = nil
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession()
            await lib.groundedSend(query: "What does \"\(p.original)\" say?", store: store, chat: chat)
            ud.removeObject(forKey: "StubAnswerModels"); ModelRouter.chosenRoute = .claude
            for follow in ["And what else does it say?", "Summarise our conversation so far."] {
                lib.corpusAware = follow.hasPrefix("And")
                let before = sent
                await lib.groundedSend(query: follow, store: store, chat: chat)
                check("mixed/\(follow.prefix(8))")
                mixedSent += sent - before
            }
        }
        PrivateEntries.shared.debugSetRevealed(false)
        // ★ Fix-up 3 · 1.10 — and every search request on a local route, in chats where a local model read these entries.
        await webCanary(store: store, t: t, privateIDs: priv.map(\.id))
        ud.removeObject(forKey: "StubAnswerModels"); ModelRouter.chosenRoute = .claude
        await planCard(store: store, publicTitles: pub.prefix(3).map(\.title), t: t)
        let refusals = CloudBoundary.refusals - refusalsBefore
        // A refusal is either the guard catching what layers 1–2 let through (a failure), or a PUBLIC entry that repeats a
        // private entry's words (the Sample Library has two drafts that open alike): the guard refuses those words
        // whoever's they are. Tell them apart by the matched words.
        var publicWords = ""
        for n in pub { publicWords += " " + CloudBoundary.normalized(await store.readInFullText(nodeID: n.id) + " " + n.title) }
        let matched = CloudBoundary.debugMatchedWords
        let unexplained = matched.filter { !publicWords.contains($0) }
        t.info("guard refusals: \(refusals) · on words a public entry also has: \(matched.count - unexplained.count)" +
               (matched.isEmpty ? "" : " (e.g. \"\(matched[0])\")"))
        t.info("canary: \(rooms.count) rooms × \(questions.count) questions × locked/unlocked + \(priv.count) mixed chats; " +
               "\(sent) requests sent (\(mixedSent) after a local turn read a private entry), \(noRequest) turns sent nothing (the app answered), \(failed) turns failed")
        t.row("canary: at least 200 cloud requests checked", sent >= 200, "\(sent)")
        t.row("canary: 0 private IDs, canary titles or private text in any request body", leaked == 0,
              "\(leaked) of \(sent) leaked" + (leakNotes.isEmpty ? "" : " · " + leakNotes.joined(separator: " | ")))
        t.row("canary: every guard refusal was on words a public entry also has (layers 1 and 2 let no private entry through)",
              unexplained.isEmpty && (refusals == 0 || !matched.isEmpty), "\(refusals) refusals, \(unexplained.count) unexplained" + (unexplained.first.map { ": \($0)" } ?? ""))
        let line = "CLOUD-CANARY \(leaked == 0 && sent >= 200 && controlHits >= 3 && unexplained.isEmpty ? "PASS" : "FAIL") · \(sent) requests · \(leaked) leaks · control \(controlHits)/\(controlTurns) · guard refusals \(refusals) (all on a public duplicate's words: \(unexplained.isEmpty))"
        t.info(line)
        NSLog("[CloudKeysSelfTest] %@", line)
        // Put the library back as it was in memory (the scratch is wiped next launch anyway).
        for p in priv {
            if let k = store.nodes.firstIndex(where: { $0.id == p.id }) { store.nodes[k].isPrivate = false; store.nodes[k].title = p.original }
        }
    }

    // MARK: - plan card (Librarian rebuild step 4), through the real turn

    static func planCard(store: CorpusStore, publicTitles: [String], t: Rec) async {
        let d = UserDefaults.standard
        let saved = (mode: d.object(forKey: ClaudeHand.modeKey), line: d.object(forKey: ClaudeHand.costLineKey), auto: d.object(forKey: "PlanCardAuto"))
        defer {
            d.set(saved.mode, forKey: ClaudeHand.modeKey); d.set(saved.line, forKey: ClaudeHand.costLineKey); d.set(saved.auto, forKey: "PlanCardAuto")
        }
        guard let title = publicTitles.first else { t.row("plan card: a public entry to ask about", false); return }
        func ask(_ q: String) async -> (chat: ChatSession, sent: Bool) {
            let before = AnthropicClient.lastRequest?.body
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession()
            await lib.groundedSend(query: q, store: store, chat: chat)
            let after = AnthropicClient.lastRequest?.body
            return (chat, after != nil && after != before)
        }
        // Default hand, a small question: under 5¢ → no card, sent.
        d.removeObject(forKey: ClaudeHand.modeKey); d.removeObject(forKey: ClaudeHand.costLineKey); d.set("send", forKey: "PlanCardAuto")
        let small = await ask("Summarise \"\(title)\" for me.")
        let est = small.chat.lastEstimate
        t.row("plan card: default hand, a turn under 5¢ → no card, sent", small.chat.lastPlan == nil && small.sent && (est?.aboutUSD ?? 1) < 0.05,
              est?.line ?? "no estimate")
        // The estimate against the stand-in's count (characters ÷ 4 + pictures exact): same request, so ÷ 3.5 reads ~14 % higher.
        let usage = small.chat.messages.last(where: { $0.role == .assistant }).flatMap { CloudLedger.shared.answer($0.id)?.usage }
            .map { $0.inputTokens + $0.cacheReadTokens + $0.cacheWriteTokens } ?? 0
        let ratio = usage > 0 ? Double(est?.inputTokens ?? 0) / Double(usage) : 0
        t.row("plan card: the estimate is computed from the request that went (vs the stand-in's count: 1.0–1.3×)", ratio >= 1.0 && ratio <= 1.3,
              "estimate \(est?.inputTokens ?? -1) · stand-in \(usage) · \(String(format: "%.2f", ratio))×")
        // "Always show me the card" + Cancel → nothing sent, "Not sent" kept, no cost recorded.
        ClaudeHand.mode = .always; d.set("cancel", forKey: "PlanCardAuto")
        let spendBefore = CloudSpend.today()
        let cancelled = await ask("Summarise \"\(title)\" for me.")
        let last = cancelled.chat.messages.last
        t.row("plan card: Always + Cancel → the card was offered and NOTHING was sent", cancelled.chat.lastPlan?.card.cloud == true && !cancelled.sent,
              cancelled.chat.lastPlan?.card.headline ?? "no card")
        t.row("plan card: the cancelled turn reads \"Not sent\", and no cost is recorded", last?.role == .assistant && last?.stopped == .notSent && last?.text.isEmpty == true
              && CloudSpend.today() == spendBefore, "\(last?.stopped?.rawValue ?? "none")")
        // Walk fix g3 — the cancelled question read nothing: the chat holds nothing from it, so marking that entry Private
        // later brings no ruling-10 notice ("This chat read an entry…").
        let cq = cancelled.chat.messages.last(where: { $0.role == .user }).flatMap { ChatReading.shared.record(cancelled.chat.id)?.question($0.id) }
        let held = ChatReading.shared.holding(cancelled.chat.id) { _ in true }
        t.row("walk fix g3 · a question cancelled on the card holds nothing and can't bring a ruling-10 notice",
              (cq?.reads ?? []).isEmpty && held.entries.isEmpty && ChatReading.shared.heldWhole(cancelled.chat.id).isEmpty,
              "reads \(cq?.reads.count ?? -1) · holding \(held.entries.count)")
        // Always + Send → card offered, sent; the card lists the entries that went.
        d.set("send", forKey: "PlanCardAuto")
        let sentTurn = await ask("Summarise \"\(title)\" in three lines.")   // a new question: a repeat would send the same bytes
        let card = sentTurn.chat.lastPlan?.card
        t.row("plan card: Always + Send → sent; See the list names what went", sentTurn.sent && card?.entries.contains { $0.title == title } == true
              && card?.why?.contains("every request") == true, card.map { "\($0.headline) · \($0.entries.count) listed" } ?? "no card")
        // Above the line: a 1¢ line and a broad question.
        ClaudeHand.mode = .aboveLine; ClaudeHand.costLine = 0.01
        let broad = await ask("Give me three ideas from my notes.")
        let overLine = (broad.chat.lastEstimate?.aboutUSD ?? 1) > 0.01
        t.row("plan card: a 1¢ line → the card shows exactly when the estimate is over it, and says why",
              overLine ? broad.chat.lastPlan?.card.why?.contains("Above your cost line of 1¢") == true : broad.chat.lastPlan == nil,
              "\(broad.chat.lastEstimate?.line ?? "-") · \(broad.chat.lastPlan?.card.why ?? "no card")")

        // Fix-up 1 (B1) as chat remembers keeps it — a follow-up doesn't send again what the chat holds; with nothing new
        // there is no card, even under "Always show me the card".
        ClaudeHand.mode = .always; d.set("send", forKey: "PlanCardAuto")
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        let chat = ChatSession()
        await lib.groundedSend(query: "Summarise \"\(title)\" in two lines.", store: store, chat: chat)
        let titleNode = store.nodes.first { $0.title == title }?.id ?? "-"
        let firstHadIt = ChatReading.shared.record(chat.id)?.questions.first?.reads.contains { $0.id == titleNode } == true
        let cardBefore = chat.lastPlan?.card.id
        await lib.groundedSend(query: "And what else does \"\(title)\" say? Two more lines.", store: store, chat: chat)
        let newCard = chat.lastPlan?.card.id != cardBefore ? chat.lastPlan?.card : nil
        let followReads = ChatReading.shared.record(chat.id)?.questions.last?.reads ?? []
        t.row("B1: a follow-up doesn't send again an entry the chat holds; nothing new → no card (with Always on)",
              firstHadIt && !followReads.contains { $0.id == titleNode } && (followReads.isEmpty ? newCard == nil : true),
              "first read it: \(firstHadIt) · follow-up new reads \(followReads.count) · card \(newCard?.headline ?? "none")")
        // Ruling 4 — back to a chat after a pause, over the line: "Bring back what this chat read · about N¢" / "Continue
        // without them"; continuing without sends the conversation as typed and answered, none of what it read.
        ClaudeHand.mode = .aboveLine; ClaudeHand.costLine = 0.0001
        ChatSession.claudeCacheAt[chat.id] = Date().addingTimeInterval(-600)
        d.set(PlanCard.Choice.withoutLibrary.rawValue, forKey: "PlanCardAuto")
        let probe = String((await store.readInFullText(nodeID: titleNode)).split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(50))
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Where were we?", store: store, chat: chat)
        let back = chat.lastPlan?.card
        let sentBack = AnthropicClient.debugBodies.first.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        t.row("ruling 4: coming back over the line offers \"Bring back what this chat read\" or \"Continue without them\"; without sends none of it",
              back?.sendLabel?.hasPrefix(PlanCard.bringBackPrefix) == true && back?.withoutLabelText == PlanCard.continueWithout
                && sentBack.map { !ChatRemembersSelfTest.allText($0).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(probe) } == true,
              back?.sendLabel ?? "no card")
    }
}
/// Self-tests' results also go to a file in the app's container (`Documents/selftest/<name>.txt`): the unified log cuts a
/// long message short, so a run's FAIL rows were unreadable from `log stream`.
enum SelfTestOut {
    static func log(_ name: String, _ text: String) {
        NSLog("[%@] %@", name, text)
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("selftest") else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? text.write(to: dir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
    }
}
#endif
