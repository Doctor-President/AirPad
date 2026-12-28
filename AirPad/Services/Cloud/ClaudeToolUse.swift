import Foundation

/// Librarian rebuild step 5 (design 1.3; T 12-19: "Claude decides when to search; you choose Anthropic's tool or your
/// Brave / Tavily key", default your key when one is configured, Anthropic's tool when none is).
///
/// Two runners behind the one Web search switch:
/// - **Your key** — a client tool: Claude asks for `web_search` / `fetch_url`, AirPad runs the search with the code the
///   Mac and server models already use (the provider, the rerank by meaning, the numbered packet) and hands the results
///   back as a `tool_result`; Claude cites them as [n].
/// - **Anthropic's search** — a server tool (`web_search_20250305`, at most `maxAnthropicSearches` a turn): Anthropic runs
///   the searches inside the one request and Claude's text comes back with citations, which AirPad turns into the same
///   [n] chips. About 1¢ a search plus the results' tokens.
///
/// The tool loop is the Messages API's own: every content block of a reply is kept as it came (text with citations,
/// tool_use, server_tool_use, web_search_tool_result, thinking with its signature) and echoed back unchanged on
/// `tool_use` / `pause_turn`. Each later request is the sealed one plus that tail, checked again by
/// `CloudBoundary.extend`.
enum ClaudeToolSet: Sendable, Equatable {
    case none
    case anthropicSearch(maxUses: Int)
    case clientSearch
    /// Chat remembers (Parts B–D) — a Claude chat's one tool list: the library tools always, the web tools when the chat
    /// began with a search key (`ClaudeChat.tools`).
    case chat(web: Bool)

    var isSearch: Bool { self != .none }

    /// The `tools` array for the Messages API (nil = none).
    var wire: [[String: Any]]? {
        switch self {
        case .none: return nil
        case .chat(let web): return ClaudeChat.tools(web: web)
        case .anthropicSearch(let n):
            return [["type": "web_search_20250305", "name": "web_search", "max_uses": n]]
        case .clientSearch:
            return [
                ["name": AgentTools.webSearch,
                 "description": "Search the web. Returns numbered results ([1], [2], …) with their titles, addresses, dates and text. Use it for current events, facts that may have changed, or anything you are unsure of.",
                 "input_schema": ["type": "object",
                                  "properties": ["query": ["type": "string", "description": "The search query."]],
                                  "required": ["query"]]],
                ["name": AgentTools.fetchURL,
                 "description": "Read the text of a web page, usually one of the search results. A long page comes in parts; the note after a part says where the next one starts.",
                 "input_schema": ["type": "object",
                                  "properties": ["url": ["type": "string", "description": "The page's full address."],
                                                 // Fix-up 2 (A5) — the next part of a long page, paid for only when the answer needs it.
                                                 "from": ["type": "integer", "description": "Where to start reading, in characters, for the next part of a long page (the note on a part gives it). Leave it out to read from the start."]],
                                  "required": ["url"]]],
            ]
        }
    }
}

enum ClaudeSearch {
    enum Runner: String, Sendable, CaseIterable {
        case ownKey, anthropic
        var settingsLabel: String { self == .ownKey ? "Your search key" : "Anthropic's search" }
    }
    /// Fix-up 1 (B2, T 12-22: "Let's have it default to brave or [Tavily] if they're already filled out.") — the default
    /// is the user's own key when one is saved, Anthropic's search only when none is. On T's phone, with a Brave key saved,
    /// the setting read "Anthropic's search": a choice saved by an earlier build overrode the default. The choice is kept
    /// under a new name, so one saved before this build is set aside once and the ruled default applies.
    static let runnerKey = "claudeSearchRunner.v2"
    static let maxAnthropicSearches = 3
    static let maxContinuations = 3      // `pause_turn` (Anthropic's own loop paused): asked to go on at most this often
    static let maxClientSteps = 5        // as the server models' loop

    /// T ruled 12-27 (option (a), "I guess so"): in this build a Claude chat searches the web only through AirPad with the
    /// user's own search key, so the Private check can read every search's words before they go (Anthropic runs its own
    /// search inside the request, before AirPad sees the words). "Anthropic's search" is not offered; with no key the app
    /// says so plainly. This SUSPENDS his 12-19 / 12-22 ruling that the user chooses who runs Claude's searches, and keeps
    /// the way back short: the runner, its tool wire, the loop's handling of server searches and their fee all stay. A
    /// later build sets this true and shows the choice again with an honest label (see built.md).
    static let anthropicOffered = false
    /// What Settings shows as chosen: the saved choice, or the default (your key when one is configured).
    static var chosen: Runner {
        guard anthropicOffered else { return .ownKey }
        if let s = UserDefaults.standard.string(forKey: runnerKey), let r = Runner(rawValue: s) { return r }
        return WebSearchBackend.hasKey ? .ownKey : .anthropic
    }
    /// This turn's runner: nil when web search is off, or when "Your search key" is chosen and no key is saved (then
    /// Claude is told plainly that it can't search, and a search question gets the "add a key" line).
    static var current: Runner? {
        guard WebSearchBackend.isEnabled else { return nil }
        let r = chosen
        if r == .ownKey && !WebSearchBackend.hasKey { return nil }
        return r
    }
    static func toolSet(_ r: Runner) -> ClaudeToolSet {
        r == .anthropic ? .anthropicSearch(maxUses: maxAnthropicSearches) : .clientSearch
    }
}

// MARK: - One reply, assembled from the stream

/// A finished reply: every content block as Anthropic sent it, the stop reason, what it cost.
struct ClaudeReply: @unchecked Sendable {
    var blocks: [[String: Any]] = []
    var stopReason: String?
    var usage = AnthropicClient.Usage()
    var model = ""
    /// `message_stop` arrived (a reply without it was cut short).
    var complete = false

    struct Search: Sendable { var query: String; var links: [ToolLink]; var error: String? }

    static let toolBlockTypes: Set<String> = ["tool_use", "server_tool_use", "web_search_tool_result"]

    /// The assistant turn to send back (exactly as received; an empty text block, which the API refuses, left out).
    /// Review #7 — whitespace-only text blocks are left out too, and a reply that ends in text (a paused turn going on)
    /// loses its trailing whitespace: the API refuses both.
    var echo: CloudTailTurn {
        var out = blocks.filter { !($0["type"] as? String == "text" && (($0["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        if var last = out.last, last["type"] as? String == "text", let t = last["text"] as? String {
            last["text"] = t.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            out[out.count - 1] = last
        }
        return CloudTailTurn(role: "assistant", blocks: out)
    }
    /// Claude's own tool calls (the user's-key runner).
    var toolUses: [(id: String, name: String, input: [String: Any])] {
        blocks.compactMap { b in
            guard b["type"] as? String == "tool_use", let id = b["id"] as? String, let name = b["name"] as? String else { return nil }
            return (id, name, (b["input"] as? [String: Any]) ?? [:])
        }
    }
    /// The searches Anthropic ran in this reply, with their results (or the error code it reported).
    var searches: [Search] {
        var queries: [String: String] = [:]
        for b in blocks where b["type"] as? String == "server_tool_use" {
            if let id = b["id"] as? String { queries[id] = ((b["input"] as? [String: Any])?["query"] as? String) ?? "" }
        }
        return blocks.compactMap { b in
            guard b["type"] as? String == "web_search_tool_result" else { return nil }
            let q = (b["tool_use_id"] as? String).flatMap { queries[$0] } ?? ""
            if let list = b["content"] as? [[String: Any]] {
                let links = list.compactMap { r -> ToolLink? in
                    guard let url = r["url"] as? String else { return nil }
                    return ToolLink(title: (r["title"] as? String) ?? url, url: url, snippet: nil)
                }
                return Search(query: q, links: links, error: nil)
            }
            let err = (b["content"] as? [String: Any])?["error_code"] as? String
            return Search(query: q, links: [], error: err ?? "unavailable")
        }
    }

    /// The answer: the text written after the last search (text before it is Claude saying what it will look up). Each
    /// cited stretch is followed by the [n] of its sources; `number` gives a source its number (url, title, cited text).
    func answer(number: (String, String, String) -> Int) -> String {
        let lastTool = blocks.lastIndex { Self.toolBlockTypes.contains(($0["type"] as? String) ?? "") } ?? -1
        var out = ""
        for b in blocks[(lastTool + 1)...] where b["type"] as? String == "text" {
            let t = (b["text"] as? String) ?? ""
            let cites = (b["citations"] as? [[String: Any]]) ?? []
            var marks: [Int] = []
            for c in cites {
                guard let url = c["url"] as? String else { continue }
                let n = number(url, (c["title"] as? String) ?? url, (c["cited_text"] as? String) ?? "")
                if !marks.contains(n) { marks.append(n) }
            }
            guard !marks.isEmpty else { out += t; continue }
            let body = t.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            out += body + " " + marks.map { "[\($0)]" }.joined() + String(t.dropFirst(body.count))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Builds a reply's blocks from the SSE events, as they stream. Generic: a block starts as `content_block_start` gave it
/// and each delta adds to it (text, tool input JSON, thinking, its signature, a citation), so a block type AirPad doesn't
/// know is still echoed back whole.
struct ClaudeBlockAssembler {
    private var byIndex: [Int: [String: Any]] = [:]
    private var json: [Int: String] = [:]
    private(set) var reply = ClaudeReply()
    let record: AnthropicClient.TurnRecord

    init(record: AnthropicClient.TurnRecord) { self.record = record }

    enum Event {
        case text(String)
        /// A tool block began (Claude is searching or reading a page): what was written so far is a preamble.
        case toolStarted(name: String, server: Bool)
        /// Anthropic's search results arrived.
        case searchResults
        case none
        case done
    }

    mutating func apply(_ ev: (name: String, data: String)) throws -> Event {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(ev.data.utf8))) as? [String: Any] else { return .none }
        let type = (obj["type"] as? String) ?? ev.name
        let i = obj["index"] as? Int ?? 0
        switch type {
        case "content_block_start":
            guard let b = obj["content_block"] as? [String: Any] else { return .none }
            byIndex[i] = b
            let t = (b["type"] as? String) ?? ""
            if t == "tool_use" || t == "server_tool_use" { return .toolStarted(name: (b["name"] as? String) ?? "", server: t == "server_tool_use") }
            if t == "web_search_tool_result" { return .searchResults }
            return .none
        case "content_block_delta":
            guard let d = obj["delta"] as? [String: Any], var b = byIndex[i] else { return .none }
            var out: Event = .none
            switch d["type"] as? String {
            case "text_delta":
                let t = (d["text"] as? String) ?? ""
                b["text"] = ((b["text"] as? String) ?? "") + t
                out = .text(t)
            case "input_json_delta": json[i, default: ""] += (d["partial_json"] as? String) ?? ""
            case "thinking_delta": b["thinking"] = ((b["thinking"] as? String) ?? "") + ((d["thinking"] as? String) ?? "")
            case "signature_delta": b["signature"] = d["signature"]
            case "citations_delta":
                if let c = d["citation"] { b["citations"] = ((b["citations"] as? [Any]) ?? []) + [c] }
            default: break
            }
            byIndex[i] = b
            return out
        case "content_block_stop":
            if let j = json.removeValue(forKey: i), var b = byIndex[i] {
                let trimmed = j.trimmingCharacters(in: .whitespacesAndNewlines)
                b["input"] = trimmed.isEmpty ? [String: Any]() : ((try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) ?? [String: Any]())
                byIndex[i] = b
            }
            return .none
        case "message_start":
            if let m = obj["message"] as? [String: Any] {
                if let model = m["model"] as? String { record.set(model: model) }
                if let u = m["usage"] as? [String: Any] { record.set(usage: AnthropicClient.merge(record.usage, u)) }
            }
            return .none
        case "message_delta":
            if let u = obj["usage"] as? [String: Any] { record.set(usage: AnthropicClient.merge(record.usage, u)) }
            if let d = obj["delta"] as? [String: Any], let r = d["stop_reason"] as? String { reply.stopReason = r }
            return .none
        case "message_stop":
            finish(complete: true)
            return .done
        case "error":
            let e = obj["error"] as? [String: Any]
            throw CloudError.api(type: (e?["type"] as? String) ?? "api_error", message: e?["message"] as? String, status: 200)
        default:
            return .none
        }
    }

    /// The blocks in order, with the usage and model the stream reported.
    mutating func finish(complete: Bool) {
        reply.blocks = byIndex.keys.sorted().compactMap { byIndex[$0] }
        reply.usage = record.usage
        reply.model = record.model
        reply.complete = complete
    }

    /// A whole SSE reply read at once (the walk-away copy).
    static func parse(_ data: Data) -> ClaudeReply? {
        var a = ClaudeBlockAssembler(record: AnthropicClient.TurnRecord())
        var parser = SSEParser()
        // Review #8 — split on "\n" only: JSON may carry U+2028 / U+2029 unescaped inside a string (a result's title).
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            guard let ev = parser.feed(String(line.hasSuffix("\r") ? line.dropLast() : line)) else { continue }
            guard (try? a.apply(ev)) != nil else { return nil }
        }
        if !a.reply.complete { a.finish(complete: false) }
        return a.reply
    }
}

extension AnthropicClient {
    /// The request for a sealed Claude request (and what "Show the last request" shows of it).
    static func messagesRequest(_ r: SealedCloudRequest, key: String, timeout: TimeInterval) throws -> (URLRequest, Data) {
        let bodyData = try JSONSerialization.data(withJSONObject: body(r), options: [.sortedKeys, .withoutEscapingSlashes])
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/messages"), timeoutInterval: timeout)
        req.httpMethod = "POST"
        headers(key: key).forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.httpBody = bodyData
        return (req, bodyData)
    }

    #if DEBUG
    /// Every search-turn request body sent this launch (the self-test reads the loop's later steps).
    @MainActor static var debugBodies: [String] = []
    /// s68 — every complete reply's usage this launch, as the stream reported it (the self-test sums a turn's requests).
    @MainActor static var debugReplyUsages: [Usage] = []
    #endif

    enum BlockEvent: @unchecked Sendable {
        case text(String)
        case toolStarted(name: String, server: Bool)
        case searchResults
        case reply(ClaudeReply)
    }

    /// Streams one step of a tool turn: the answer's text as it comes, the moment a tool starts, and the whole reply at
    /// the end (its blocks to echo back, its stop reason).
    static func streamBlocks(_ r: SealedCloudRequest, record: TurnRecord) -> AsyncThrowingStream<BlockEvent, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    guard let key = apiKey else { throw CloudError.noKey }
                    let (req, bodyData) = try messagesRequest(r, key: key, timeout: 180)
                    let sentURL = req.url?.absoluteString ?? ""
                    let shown = shownBody(bodyData, pictures: r.draft.pictures)
                    let pictureLines = pictureLines(r.draft.pictures)
                    await MainActor.run {
                        lastRequest = LastRequest(at: Date(), url: sentURL,
                                                  headers: headers(key: "…redacted").sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                                                  body: shown, pictures: pictureLines,
                                                  readEntries: r.draft.readEntries, sentBytes: bodyData.count)
                        #if DEBUG
                        debugBodies.append(String(decoding: bodyData, as: UTF8.self))
                        #endif
                    }
                    record.set(model: r.draft.model)
                    let (bytes, resp) = try await bytes(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var errData = Data()
                        for try await b in bytes { errData.append(b); if errData.count > 16_384 { break } }
                        throw CloudError.from(status: status, body: errData)
                    }
                    var parser = SSEParser()
                    var a = ClaudeBlockAssembler(record: record)
                    // Review #8 — lines split on "\n" only (`AsyncBytes.lines` also splits on U+2028 / U+2029 / U+0085,
                    // which can sit unescaped inside a JSON string and would cut a block's event in two).
                    var buf: [UInt8] = []
                    for try await byte in bytes {
                        guard byte == 0x0A else { buf.append(byte); continue }
                        if buf.last == 0x0D { buf.removeLast() }
                        let line = String(decoding: buf, as: UTF8.self)
                        buf.removeAll(keepingCapacity: true)
                        guard !line.isEmpty, let ev = parser.feed(line) else { continue }
                        switch try a.apply(ev) {
                        case .text(let t): continuation.yield(.text(t))
                        case .toolStarted(let n, let s): continuation.yield(.toolStarted(name: n, server: s))
                        case .searchResults: continuation.yield(.searchResults)
                        case .none: break
                        case .done:
                            #if DEBUG
                            let u = a.reply.usage
                            await MainActor.run { debugReplyUsages.append(u) }
                            #endif
                            continuation.yield(.reply(a.reply)); continuation.finish(); return
                        }
                    }
                    a.finish(complete: false)
                    continuation.yield(.reply(a.reply))   // cut short: the caller sees `complete == false`
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: CloudError.wrap(error))
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }
}

// MARK: - The loop between steps (shared by the turn on screen and the walk-away copy)

/// One Claude search turn between steps: the request so far, the sources found, the rows to show, what it cost.
struct ClaudeLoopState: @unchecked Sendable {
    var sealed: SealedCloudRequest
    let runner: ClaudeSearch.Runner
    let question: String
    var links: [ToolLink] = []
    var activities: [ChatSession.ToolActivity] = []
    var usage = AnthropicClient.Usage()
    var model = ""
    var clientSteps = 0
    var continuations = 0
    var searched = false
    /// Fix-up 1 (A5) — a page Claude asked AirPad to read (your key): the answer drew on the web even without a search.
    var fetched = false
    var rateLimited = false
    /// Every web address the answer may show (the results, the pages read, what the user typed).
    var allowed: [String] = []
    /// Chat remembers (Parts B, D) — a carrying chat's numbering: material in the chat is [1]…[numberBase]; whatever this
    /// turn finds (web results, entries Claude reads with its tools) is numbered after it, in the order found, so no
    /// number in the conversation is ever used twice.
    var numberBase = 0
    var found: [ChatSession.Message.Citation] = []
    /// Part D — the library tools' runner (nil: they answer that the library can't be read now).
    var library: ClaudeLibraryTools? = nil
    var libraryReads: [CloudReadEntry] = []
    var libraryCitations: [ChatSession.Message.Citation] { found.filter { $0.nodeID != nil } }
    /// The chat lists the web tools / web search is on now (a listed tool that's switched off answers that it's off).
    var webListed = false
    var webOn = false
    /// The step limit in a carrying chat: further calls were answered with an error once (no `tool_choice`).
    var refusedAfterLimit = false
    /// Part K (K2) — tool results the Private check left out of this answer (each replaced by a line saying so).
    var leftOut: [CloudBoundary.Hit] = []
    var carries: Bool { sealed.draft.carries }
    /// The number the next thing found gets.
    /// Review fix 10 — after the chat's material, everything found this turn, and every number the library search handed
    /// out (an entry listed by search_library keeps the number it was listed under).
    @MainActor var nextNumber: Int { max(numberBase, found.map(\.index).max() ?? 0, library?.highestNumber ?? 0) + 1 }

    /// The copy a walk-away continuation starts from: no cost or rows of its own yet (the steps on screen are counted and
    /// shown already).
    func handedOver(shown: Int) -> ClaudeLoopState { var c = self; c.usage = .init(); c.activities = []; return c }

    enum Next: @unchecked Sendable {
        case answer(String)          // the turn is over: the answer, with [n] markers
        case request(ClaudeLoopState) // send this state's request next
    }

    /// The next step after a finished reply. Anthropic's searches join the sources and the rows; Claude's own tool calls
    /// are run (`executor`); the tail grows and is checked by the boundary. `background` (the walk-away copy, woken by
    /// iOS for a few seconds): the results go without the rerank by meaning (no model work while away).
    @MainActor func advance(_ reply: ClaudeReply, executor: ToolExecutor?, background: Bool,
                            onStatus: ((String?) -> Void)? = nil) async throws -> (ClaudeLoopState, Next) {
        var s = self
        s.usage = s.usage.adding(reply.usage)
        if !reply.model.isEmpty { s.model = reply.model }
        for search in reply.searches {
            s.searched = s.searched || search.error == nil
            if search.error == "too_many_requests" { s.rateLimited = true }
            let fresh = search.links.filter { l in !s.links.contains { WebGrounding.normalize($0.url) == WebGrounding.normalize(l.url) } }
            s.links += fresh
            s.allowed += search.links.map(\.url)
            let label = search.error != nil ? "Couldn't search the web (\(search.error!.replacingOccurrences(of: "_", with: " ")))"
                : search.links.isEmpty ? "Searched the web — nothing relevant" : "Searched the web"
            s.activities.append(.init(icon: "magnifyingglass", label: label, detail: search.query, links: search.links, wordsBy: .model))
        }
        func numbered(_ r: ClaudeReply, into st: inout ClaudeLoopState) -> String {
            var local = st
            let text = r.answer { url, title, cited in
                if let i = local.links.firstIndex(where: { WebGrounding.normalize($0.url) == WebGrounding.normalize(url) }) {
                    if local.links[i].snippet == nil, !cited.isEmpty {
                        let l = local.links[i]
                        local.links[i] = ToolLink(title: l.title, url: l.url, snippet: cited, published: l.published)
                    }
                    return i + 1
                }
                local.links.append(ToolLink(title: title, url: url, snippet: cited.isEmpty ? nil : cited))
                local.allowed.append(url)
                return local.links.count
            }
            st = local
            return text
        }
        switch reply.stopReason {
        case "pause_turn":
            s.continuations += 1
            guard s.continuations <= ClaudeSearch.maxContinuations else { return (s, .answer(numbered(reply, into: &s))) }
            s.sealed = try await CloudBoundary.extend(s.sealed, tail: s.sealed.tail + [reply.echo])
            return (s, .request(s))
        case "tool_use":
            let calls = reply.toolUses
            if s.carries, s.sealed.noMoreTools, !calls.isEmpty {
                // Chat remembers — the step limit without `tool_choice` (changing it rewrites the chat's cache): further
                // calls are answered with an error once; asked again, the turn ends with what was written.
                guard !s.refusedAfterLimit else {
                    // Asked again after the error: the turn ends with whatever Claude wrote (its lead-in, if that's all).
                    let a = numbered(reply, into: &s)
                    let lead = reply.blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                        .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    return (s, .answer(a.isEmpty ? lead : a))
                }
                s.refusedAfterLimit = true
                let results: [[String: Any]] = calls.map { ["type": "tool_result", "tool_use_id": $0.id, "is_error": true,
                                                             "content": "No more look-ups for this question: answer now from what you have."] }
                s.sealed = try await CloudBoundary.extend(s.sealed, tail: s.sealed.tail + [reply.echo, CloudTailTurn(role: "user", blocks: results)])
                return (s, .request(s))
            }
            guard !calls.isEmpty, !s.sealed.noMoreTools else { return (s, .answer(numbered(reply, into: &s))) }
            s.clientSteps += 1
            var results: [[String: Any]] = []
            for c in calls {
                onStatus?(ChatSession.toolStatus(c.name, c.input))
                let r = await s.runClientTool(name: c.name, input: c.input, executor: executor, background: background)
                results.append(["type": "tool_result", "tool_use_id": c.id, "content": r.text] .merging(r.isError ? ["is_error": true] : [:]) { $1 })
            }
            onStatus?(nil)
            // Part K (K2) — a result holding a Private entry's mark is left out (replaced by a line saying so) before it joins
            // the request; the rest goes, and the answer says what was left out.
            s.leftOut += await Self.leaveOutPrivateResults(&results, ownWords: s.sealed.draft.ownWords)
            // The step limit: the last step's results end with "that was the last search"; a call after it is answered with
            // an error once (a carrying chat) or ends the turn with what was written. No `tool_choice` (it would rewrite the
            // chat's cache).
            let last = s.clientSteps >= ClaudeSearch.maxClientSteps
            if last { results.append(["type": "text", "text": "That was the last search for this question: answer now from the results above."]) }
            s.sealed = try await CloudBoundary.extend(s.sealed, tail: s.sealed.tail + [reply.echo, CloudTailTurn(role: "user", blocks: results)],
                                                      noMoreTools: last)
            return (s, .request(s))
        default:
            return (s, .answer(numbered(reply, into: &s)))
        }
    }

    /// Part K (K2) — what replaces a tool's result the Private check left out (what Claude is told).
    static let leftOutResultText = "This result was left out: it matched an entry the user marked Private, and AirPad doesn't send those. Answer without it."
    /// Part K (K2) — each tool result is checked on its own (the same rules as `extend`, with no exemption but the user's
    /// own typing); one holding a Private entry's mark is replaced by `leftOutResultText`.
    @MainActor static func leaveOutPrivateResults(_ results: inout [[String: Any]], ownWords: [String]) async -> [CloudBoundary.Hit] {
        var out: [CloudBoundary.Hit] = []
        var f: CloudBoundary.Fingerprints? = nil
        for i in results.indices {
            guard results[i]["type"] as? String == "tool_result", let text = results[i]["content"] as? String, !text.isEmpty else { continue }
            if f == nil { f = CloudBoundary.fingerprints(await CloudBoundary.privateEntries()) }
            guard let fp = f, fp.entryCount > 0 else { return out }
            guard let m = CloudBoundary.matchPrivate(in: [text], exempt: nil, ownWords: ownWords, fingerprints: fp) else { continue }
            CloudBoundary.noteMatched(m)
            results[i]["content"] = leftOutResultText
            results[i]["is_error"] = true
            let hit = CloudBoundary.Hit(rule: m.rule, place: .toolResult, entryID: m.entryID, entryTitle: fp.names[m.entryID], matched: m.matched)
            PrivateCheckLog.note(.leftOut, hit)
            out.append(hit)
        }
        return out
    }

    /// One of Claude's own tool calls, run by AirPad with the user's key: the provider's results, social and video hosts
    /// out, reranked by meaning against the query (not while away), numbered after the sources found so far.
    @MainActor mutating func runClientTool(name: String, input: [String: Any], executor: ToolExecutor?, background: Bool) async -> (text: String, isError: Bool) {
        // Part D — the library tools.
        if name == ClaudeChat.searchLibrary || name == ClaudeChat.readEntry {
            guard let library else { return ("The library can't be read for this question. Answer from what the conversation holds.", true) }
            let r = name == ClaudeChat.searchLibrary
                ? await library.searchLibrary(input: input, firstFree: nextNumber, background: background)
                : await library.readEntry(input: input, background: background)
            if let a = r.activity { activities.append(a) }
            for c in r.citations where !found.contains(where: { $0.nodeID == c.nodeID }) { found.append(c) }
            for e in r.reads where !libraryReads.contains(where: { $0.nodeID == e.nodeID }) { libraryReads.append(e) }
            return (r.text, r.isError)
        }
        // A web tool the chat lists while Web search is switched off (the list stays the same: the call says it's off).
        if carries, webListed, !webOn, name == AgentTools.webSearch || name == AgentTools.fetchURL {
            activities.append(.init(icon: "magnifyingglass", label: ClaudeLoopState.webOffRowLabel, detail: (input["query"] as? String) ?? (input["url"] as? String), links: []))
            return ("Web search is off in AirPad's settings. Tell them, and that they can turn it on in Settings › Web search.", true)
        }
        guard let executor else { return ("Web search isn't available right now.", true) }
        switch name {
        case AgentTools.webSearch:
            let q = (input["query"] as? String) ?? question
            var args = input
            args["count"] = AppleWebQuery.requestCount
            // Part A (F21) — the words are checked before they go; a search the check keeps back is listed, not sent.
            let result = await executor.execute(name: name, arguments: args, ownWords: sealed.draft.ownWords)
            if result.notSentPrivate {
                activities.append(.init(icon: "magnifyingglass", label: ToolResult.notSentRowLabel, detail: q, links: [], wordsBy: .model))
                return (result.textForModel, true)
            }
            if result.rateLimited { rateLimited = true }
            var links = WebGrounding.hostLinks(result.links)
            if !background, !links.isEmpty {
                links = await WebEvidence.hostEvidence(result, appSearch: false, fetchTop: false, executor: executor, wiki: nil,
                                                       query: q, budget: WebEvidence.claudeWebBudget, ownWords: sealed.draft.ownWords).links
            } else {
                links = Array(links.prefix(WebEvidence.claudeWebBudget.topK))
            }
            if !result.unavailable, !result.failed, !result.rateLimited { searched = true }
            let label = result.unavailable ? result.textForModel
                : links.isEmpty ? "Searched the web — nothing relevant" : "Searched the web"
            activities.append(.init(icon: "magnifyingglass", label: label, detail: q, links: links, wordsBy: .model))
            guard !links.isEmpty else {
                return (result.unavailable || result.failed || result.rateLimited ? result.textForModel : "The search found nothing for \"\(q)\".", result.failed)
            }
            let start = carries ? nextNumber - 1 : self.links.count
            let text = WebGrounding.packet(links, start: start, now: Date())
            if carries {
                for (i, l) in links.enumerated() {
                    found.append(.init(index: start + i + 1, url: l.url, title: l.title, snippet: l.snippet ?? ""))
                }
            }
            self.links += links
            allowed += links.map(\.url)
            return (text, false)
        case AgentTools.fetchURL:
            guard let url = input["url"] as? String else { return ("No address was given.", true) }
            // Review #6 — a page Claude found can't make it read the user's own network (a server, a router, a tailnet)
            // and hand that to Anthropic.
            guard Self.isPublicWebAddress(url) else {
                activities.append(.init(icon: "doc.text", label: "Didn't read a private address", detail: nil, links: []))
                return ("That address is on a private network; AirPad doesn't read it for a cloud model.", true)
            }
            let result = await executor.execute(name: name, arguments: input, ownWords: sealed.draft.ownWords)
            if result.notSentPrivate {
                activities.append(.init(icon: "doc.text", label: ToolResult.notReadRowLabel, detail: url, links: []))
                return (result.textForModel, true)
            }
            activities.append(.init(icon: "doc.text", label: result.pageCut?.userLabel ?? "Fetched a page", detail: url, links: []))
            guard !result.failed, !result.textForModel.hasPrefix("Couldn't fetch"), !result.textForModel.hasPrefix("Invalid URL") else {
                return (result.textForModel, true)
            }
            allowed.append(url)
            fetched = true
            // Fix-up 1 (A5, T's F9) — a page read joins the sources (numbered, in the sources row, "+ web" on the model line);
            // before, a turn that only fetched pages was labelled "From the model's general knowledge".
            if !links.contains(where: { WebGrounding.normalize($0.url) == WebGrounding.normalize(url) }) {
                let title = result.links.first?.title ?? URL(string: url)?.host ?? url
                links.append(ToolLink(title: title, url: url, snippet: nil))
            }
            var n = links.firstIndex { WebGrounding.normalize($0.url) == WebGrounding.normalize(url) }.map { $0 + 1 }
            if carries {
                if let f = found.first(where: { $0.url.map(WebGrounding.normalize) == WebGrounding.normalize(url) }) { n = f.index }
                else { let k = nextNumber; found.append(.init(index: k, url: url, title: result.links.first?.title ?? URL(string: url)?.host ?? url, snippet: "")); n = k }
            }
            let shownTitle = n.flatMap { k in found.first { $0.index == k }?.title ?? (k - 1 < links.count && k >= 1 ? links[k - 1].title : nil) }
            return (WebGrounding.fetchedPage(index: n, title: shownTitle, url: url,
                                             text: String(result.textForModel.prefix(12_000)))
                        + (result.pageCut?.modelNote(canAskMore: true) ?? ""), false)   // fix-up 2 (A5): Claude can ask for more
        default:
            return ("There is no tool called \(name).", true)
        }
    }

    /// The row under the answer for a search Claude asked for while Web search was off (draft, T's to reword).
    static let webOffRowLabel = "Didn't search: web search is off"

    /// An http(s) address on the public web: not loopback, a private or link-local range, the carrier-grade NAT range a
    /// tailnet uses, a `.local` / `.ts.net` / `.internal` / `.lan` / `.home` name, a bare single-label host, or an IPv6
    /// literal.
    static func isPublicWebAddress(_ s: String) -> Bool {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || !host.contains(".") || host.contains(":") { return false }
        for suffix in [".local", ".ts.net", ".internal", ".lan", ".home", ".localhost", ".home.arpa"] where host.hasSuffix(suffix) { return false }
        let p = host.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 {
            let a = p[0], b = p[1]
            if a == 10 || a == 127 || a == 0 || (a == 169 && b == 254) || (a == 192 && b == 168)
                || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b)) { return false }
        }
        return true
    }
}


// MARK: - Part D · Claude's library tools

/// Runs Claude's `search_library` and `read_entry` for one turn, inside the Private boundary (`CloudBoundary.building`):
/// a Private entry is invisible to both, and what they return is scanned again by `CloudBoundary.extend`.
@MainActor protocol ClaudeLibraryTools: AnyObject {
    /// Review fix 10 — each result is listed under its chat-wide number: the number the chat already gave it, or a new one
    /// from `firstFree` on (kept for the rest of the turn).
    func searchLibrary(input: [String: Any], firstFree: Int, background: Bool) async -> ClaudeLibraryResult
    /// Reads the entry listed under that chat-wide number (an entry the chat holds keeps its number).
    func readEntry(input: [String: Any], background: Bool) async -> ClaudeLibraryResult
    /// The highest new number the search handed out this turn (0: none).
    var highestNumber: Int { get }
}
struct ClaudeLibraryResult {
    var text: String
    var isError = false
    var citations: [ChatSession.Message.Citation] = []
    var reads: [CloudReadEntry] = []
    var activity: ChatSession.ToolActivity? = nil
}
