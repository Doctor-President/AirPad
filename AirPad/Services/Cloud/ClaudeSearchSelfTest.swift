#if DEBUG
import Foundation

/// `-CloudKeysSelfTest` part `search` (Librarian rebuild step 5): Claude's web search, both runners, against the stand-in
/// (`scripts/cloud/standin.py`, which checks echoed blocks as the API does). Pure rows first (the block assembler, the
/// boundary's tail check, the estimate, the prompt, the follow-up carry), then whole turns through the real Librarian
/// path (General → `ChatSession.sendClaudeSearch` → `CloudBoundary.seal/extend` → `AnthropicClient.streamBlocks`).
extension CloudKeysSelfTest {
    static func search(store: CorpusStore, t: Rec) async {
        let ud = UserDefaults.standard
        let savedRunner = ud.string(forKey: ClaudeSearch.runnerKey)
        defer {
            if let savedRunner { ud.set(savedRunner, forKey: ClaudeSearch.runnerKey) } else { ud.removeObject(forKey: ClaudeSearch.runnerKey) }
            ud.removeObject(forKey: "WebSearchMock")
        }

        // MARK: pure — the assembler
        let evs: [(String, String)] = [
            ("message_start", #"{"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":900,"output_tokens":1}}}"#),
            ("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"SIG-1"}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
            ("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"I'll look."}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":1}"#),
            ("content_block_start", #"{"type":"content_block_start","index":2,"content_block":{"type":"server_tool_use","id":"srv_1","name":"web_search","input":{}}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"query\": \"tide "}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"tables\"}"}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":2}"#),
            ("content_block_start", #"{"type":"content_block_start","index":3,"content_block":{"type":"web_search_tool_result","tool_use_id":"srv_1","content":[{"type":"web_search_result","url":"https://a.example/1","title":"A1","encrypted_content":"E1"},{"type":"web_search_result","url":"https://b.example/2","title":"B2","encrypted_content":"E2"}]}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":3}"#),
            ("content_block_start", #"{"type":"content_block_start","index":4,"content_block":{"type":"text","text":""}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":4,"delta":{"type":"text_delta","text":"High tide is at 6"}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":4,"delta":{"type":"citations_delta","citation":{"type":"web_search_result_location","url":"https://b.example/2","title":"B2","cited_text":"high water 06:12","encrypted_index":"I2"}}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":4}"#),
            ("content_block_start", #"{"type":"content_block_start","index":5,"content_block":{"type":"text","text":""}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":5}"#),
            ("content_block_start", #"{"type":"content_block_start","index":6,"content_block":{"type":"text","text":""}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":6,"delta":{"type":"text_delta","text":" in the morning."}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":6}"#),
            ("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":55,"server_tool_use":{"web_search_requests":1}}}"#),
            ("message_stop", #"{"type":"message_stop"}"#),
        ]
        var a = ClaudeBlockAssembler(record: AnthropicClient.TurnRecord())
        var shown = ""
        for e in evs { if case .text(let s)? = try? a.apply(e) { shown += s } }
        let reply = a.reply
        t.row("search · assembler: every block kept in order (thinking, text, server_tool_use, results, text…)",
              reply.blocks.compactMap { $0["type"] as? String } == ["thinking", "text", "server_tool_use", "web_search_tool_result", "text", "text", "text"] && reply.complete,
              "\(reply.blocks.compactMap { $0["type"] as? String })")
        t.row("search · assembler: the signature and the query's JSON pieces are put together",
              reply.blocks[0]["signature"] as? String == "SIG-1" && reply.searches.first?.query == "tide tables")
        t.row("search · assembler: the results, the stop reason and the search count",
              reply.searches.first?.links.map(\.url) == ["https://a.example/1", "https://b.example/2"] && reply.stopReason == "end_turn" && reply.usage.webSearches == 1,
              "\(reply.usage)")
        var numbered: [String] = []
        let answer = reply.answer { url, _, _ in numbered.append(url); return 2 }
        t.row("search · answer: the preamble before the search goes; a cited stretch gets its [n]",
              answer == "High tide is at 6 [2] in the morning." && numbered == ["https://b.example/2"], answer)
        let echo = reply.echo.blocks
        t.row("search · echo: sent back unchanged, but an empty text block (the API refuses one) left out",
              echo.count == 6 && echo[0]["signature"] as? String == "SIG-1" && (echo[3]["content"] as? [[String: Any]])?.first?["encrypted_content"] as? String == "E1")

        // MARK: pure — tools, boundary, cost, prompt, carry
        let anthropic = ClaudeToolSet.anthropicSearch(maxUses: 3).wire?.first
        t.row("search · tools: Anthropic's search is web_search_20250305 with max_uses 3",
              anthropic?["type"] as? String == "web_search_20250305" && anthropic?["max_uses"] as? Int == 3)
        let client = ClaudeToolSet.clientSearch.wire ?? []
        t.row("search · tools: the user's key = web_search + fetch_url as custom tools with input_schema",
              client.compactMap { $0["name"] as? String } == ["web_search", "fetch_url"] && client.allSatisfy { $0["input_schema"] != nil && $0["type"] == nil })

        CloudBoundary.recordConsent(.anthropic)
        let mark = CloudBoundary.PrivateMark(id: "9A1B-step5", title: "Harbour tide notebook", fileNames: [],
                                             text: "The north jetty floods at the spring tide when the wind turns east.")
        let savedEntries = CloudBoundary.privateEntries
        CloudBoundary.privateEntries = { [mark] }
        let base = try? await CloudBoundary.seal(CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: [.init(role: "user", content: "tides?")],
                                                             maxTokens: 50, typedQuestion: "tides?", readEntries: []))
        if let base {
            let clean = CloudTailTurn(role: "user", blocks: [["type": "tool_result", "tool_use_id": "x", "content": "[1] Tide tables — high water 06:12"]])
            let ok = try? await CloudBoundary.extend(base, tail: [clean])
            t.row("search · boundary: a clean step passes `extend` (the tail rides after the sealed messages)",
                  ok?.tail.count == 1 && ((AnthropicClient.body(ok!)["messages"] as? [[String: Any]])?.count == 2))
            let leak = CloudTailTurn(role: "user", blocks: [["type": "tool_result", "tool_use_id": "x",
                                                            "content": "a page quoting: the wind turns east the north jetty floods at the spring tide"]])
            var refused = false
            do { _ = try await CloudBoundary.extend(base, tail: [leak]) } catch { refused = error is CloudBoundaryError }
            t.row("search · boundary: a step carrying six words of a Private entry is refused (control)", refused)
            let opaque = CloudTailTurn(role: "assistant", blocks: [["type": "web_search_tool_result", "tool_use_id": "s",
                                                                   "content": [["type": "web_search_result", "url": "u", "title": "t",
                                                                                "encrypted_content": "the north jetty floods at the spring tide when"]]]])
            t.row("search · boundary: Anthropic's opaque fields aren't read as words", (try? await CloudBoundary.extend(base, tail: [opaque])) != nil)
        } else { t.row("search · boundary: sealed a base request", false) }
        CloudBoundary.privateEntries = savedEntries

        let e0 = CostEstimate.of(system: "s", messages: [String(repeating: "x", count: 3_500)], pictures: [], model: "claude-sonnet-5-5",
                                 typicalAnswer: 400, maxTokens: 8_192)
        let eA = e0.withSearch(.anthropic, likely: true), eK = e0.withSearch(.ownKey, likely: true), eN = e0.withSearch(.anthropic, likely: false)
        t.row("search · cost: Anthropic's search adds ~1¢ + its results to \"about\" when a search is likely; none when not",
              (eA.aboutUSD ?? 0) - (e0.aboutUSD ?? 0) > 0.0175 && (eA.aboutUSD ?? 0) - (e0.aboutUSD ?? 0) < 0.02 && eN.aboutUSD == e0.aboutUSD,
              String(format: "%.4f → %.4f", e0.aboutUSD ?? 0, eA.aboutUSD ?? 0))
        t.row("search · cost: \"up to\" counts the most the turn allows (3 searches)", (eA.upToUSD ?? 0) - (e0.upToUSD ?? 0) > 0.03 && eA.searchesMax == 3)
        t.row("search · cost: the user's key counts the extra request and the packet, no fee", (eK.aboutUSD ?? 0) > (e0.aboutUSD ?? 0) && (eK.aboutUSD ?? 0) < (eA.aboutUSD ?? 0))
        t.row("search · cost: a search is billed at 1¢ on the answer's cost",
              abs((ClaudePrices.estimate(.init(inputTokens: 0, outputTokens: 0, webSearches: 2), model: "claude-sonnet-5-5") ?? 0) - 0.02) < 1e-9)

        let today = "Monday, December 21, 2026"
        let pA = LibrarianState.toolChatBase(today: today, anthropicSearch: true), pK = LibrarianState.toolChatBase(today: today, anthropicSearch: false)
        t.row("search · prompt: your key's prompt is the server models' own, byte for byte", pK == LibrarianState.toolChatBase(today: today))
        t.row("search · prompt: Anthropic's search has no fetch_url and no [n] instructions; neither says it can't search",
              !pA.contains("fetch_url") && !pA.contains("[1] or [2]") && pA.contains("web_search tool") && !pA.contains("can't search") && !pK.contains("can't search"))

        var ans = ChatSession.Message(role: .assistant, text: "It is 42 [1].")
        ans.webSources = ChatSession.carriedSources([ToolLink(title: "Other", url: "https://o.example", snippet: "o"),
                                                     ToolLink(title: "Cited", url: "https://c.example", snippet: "c")],
                                                    cited: [.init(index: 1, url: "https://c.example", title: "Cited", snippet: "c")])
        let q = ChatSession.Message(role: .user, text: "what is it?")
        let plan = ChatSession.historyPlan([q, ans], replayFrom: nil, reserveChars: 0, windowTokens: 4_096).turns
        t.row("search · follow-up: the last answer's results go with it, cited first, numbered as cited",
              plan.last?.content.contains("(The web results behind this answer:\n[1] Cited — https://c.example") == true, plan.last?.content ?? "")
        let older = ChatSession.historyPlan([q, ans, q, ChatSession.Message(role: .assistant, text: "plain")], replayFrom: nil, reserveChars: 0, windowTokens: 4_096).turns
        t.row("search · follow-up: only the answer just before the question carries them", !older.contains { $0.content.contains("web results behind") })

        var libAnswer = ChatSession.Message(role: .assistant, text: "Your harbour notes say the jetty floods.")
        libAnswer.readReceipt = .init(readInFull: 1, skimmed: 0, partial: false)
        let turnsSeen = AppleWebGrounding.priorTurns([ChatSession.Message(role: .user, text: "Summarise my tide notes", modelText: "packet"), libAnswer,
                                                      ChatSession.Message(role: .user, text: "What is a neap tide?"),
                                                      ChatSession.Message(role: .assistant, text: "A neap tide is…")])
        t.row("search · query words: a Library turn never feeds a General search query (a General one still does)",
              turnsSeen.map(\.question) == ["What is a neap tide?"], "\(turnsSeen.map(\.question))")

        // MARK: net — whole turns through the Librarian, against the stand-in
        guard AnthropicClient.apiKey != nil, AnthropicClient.baseURL.host == "127.0.0.1" else {
            t.row("search · net: pointed at the stand-in", false); return
        }
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        CloudBoundary.recordConsent(.anthropic)
        func general(_ question: String, chat given: ChatSession? = nil) async -> (chat: ChatSession, bodies: [[String: Any]]) {
            let chat = given ?? ChatSession()
            AnthropicClient.debugBodies = []
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = false
            await lib.groundedSend(query: question, store: store, chat: chat)
            let bodies = AnthropicClient.debugBodies.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
            return (chat, bodies)
        }
        func lastAnswer(_ c: ChatSession) -> ChatSession.Message? { c.messages.last { $0.role == .assistant } }

        // Anthropic's search (no key of the user's: the default).
        ud.removeObject(forKey: ClaudeSearch.runnerKey)
        ud.set(false, forKey: "WebSearchMock")
        t.row("search · setting: with no search key the default is Anthropic's search", ClaudeSearch.current == .anthropic, "\(String(describing: ClaudeSearch.current))")
        let r1 = await general("What is the latest news today?")
        let a1 = lastAnswer(r1.chat)
        let tools1 = (r1.bodies.first?["tools"] as? [[String: Any]])?.first?["type"] as? String
        t.row("search · Anthropic: one request with the search tool; the answer, a chip on the cited result, the search row",
              r1.bodies.count == 1 && tools1 == "web_search_20250305" && a1?.text.contains("Stand-in found") == true
                && a1?.citations?.first?.url == "https://example.org/standin/1-1"
                && r1.chat.messages.contains { $0.role == .activity && $0.activity?.label == "Searched the web" },
              "\(r1.bodies.count) req · \(a1?.text.prefix(70) ?? "none") · \(a1?.citations?.compactMap(\.url) ?? [])")
        t.row("search · Anthropic: the answer says it came from the web (no training-data line)",
              a1?.provenance?.web == true && a1?.generalKnowledge == nil && a1?.webSources?.isEmpty == false)
        if let id = a1?.id, let info = CloudLedger.shared.answer(id) {
            t.row("search · Anthropic: the search is on the answer's cost (1 search)", info.usage.webSearches == 1, "\(info.usage)")
        } else { t.row("search · Anthropic: the answer's cost was recorded", false) }

        let r2 = await general("Pause: what is the latest price of tea?")
        let last2 = (r2.bodies.last?["messages"] as? [[String: Any]])?.last
        let tail2 = (last2?["content"] as? [[String: Any]])?.compactMap { $0["type"] as? String } ?? []
        t.row("search · pause_turn: the paused reply goes back unchanged (thinking, server_tool_use, results) and the answer follows",
              r2.bodies.count == 2 && last2?["role"] as? String == "assistant" && tail2.contains("thinking") && tail2.contains("web_search_tool_result")
                && lastAnswer(r2.chat)?.text.contains("Stand-in found") == true,
              "\(r2.bodies.count) req · last turn \(tail2)")

        let r3 = await general("Write a haiku about rain.")
        t.row("search · no search when Claude doesn't ask: one request, no search row, the plain answer",
              r3.bodies.count == 1 && !r3.chat.messages.contains { $0.role == .activity } && lastAnswer(r3.chat)?.text.contains("Stand-in answer") == true,
              lastAnswer(r3.chat)?.text.prefix(60).description ?? "none")

        // The follow-up sees the last answer's results.
        let r4 = await general("And what about the second one?", chat: r1.chat)
        let firstMsgs = (r4.bodies.first?["messages"] as? [[String: Any]]) ?? []
        let carried = firstMsgs.contains { ($0["content"] as? String)?.contains("The web results behind this answer") == true }
        t.row("search · follow-up: the next question's request carries the last search's results", carried)

        // The user's key (WebSearchMock stands in for Brave), chosen in Settings.
        ud.set(true, forKey: "WebSearchMock")
        ud.set(ClaudeSearch.Runner.ownKey.rawValue, forKey: ClaudeSearch.runnerKey)
        let r5 = await general("Who is the current director of the Lakeview Observatory?")
        let last5 = (r5.bodies.last?["messages"] as? [[String: Any]])?.last
        let result5 = (last5?["content"] as? [[String: Any]])?.first { $0["type"] as? String == "tool_result" }
        let a5 = lastAnswer(r5.chat)
        t.row("search · your key: Claude asks, AirPad searches, the numbered results go back as a tool_result",
              r5.bodies.count == 2 && (result5?["content"] as? String)?.contains("[1]") == true
                && ((r5.bodies.first?["tools"] as? [[String: Any]])?.first?["name"] as? String) == "web_search",
              "\(r5.bodies.count) req · \((result5?["content"] as? String)?.prefix(80) ?? "no tool_result")")
        t.row("search · your key: the answer cites [1] with its chip and the search row",
              a5?.citations?.first?.url?.contains("gauntlet.example") == true && r5.chat.messages.contains { $0.role == .activity },
              "\(a5?.text.prefix(80) ?? "none") · \(a5?.citations?.compactMap(\.url) ?? [])")
        t.row("search · your key: Anthropic's fee isn't counted", (a5.flatMap { CloudLedger.shared.answer($0.id) }?.usage.webSearches ?? 0) == 0)
        ud.set(ClaudeSearch.Runner.ownKey.rawValue, forKey: ClaudeSearch.runnerKey)
        ud.set(false, forKey: "WebSearchMock")
        t.row("search · setting: \"Your search key\" with no key saved → Claude can't search (not a silent switch to the fee)", ClaudeSearch.current == nil)
        ud.removeObject(forKey: ClaudeSearch.runnerKey)
    }
}
#endif
