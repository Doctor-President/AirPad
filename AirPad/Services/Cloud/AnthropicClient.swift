import Foundation

/// Cloud keys first cut — Claude over Anthropic's Messages API, with the user's own key (testing builds only:
/// `FeatureFlags.cloudProviders`). Sends ONLY a `SealedCloudRequest` (see `CloudBoundary`). The key is read from the
/// Keychain (`anthropicAPIKey`, the Settings field) at send time and goes in a header to Anthropic, nowhere else: it is
/// never logged, and "Show the last request" shows it redacted.
///
/// API as documented on 2026-12-17 (platform.claude.com): `GET /v1/models` (paged; per model `id`, `display_name`,
/// `max_input_tokens`, `capabilities.image_input.supported`), `POST /v1/messages` with `stream: true` (SSE:
/// `message_start` → `content_block_*` → `message_delta` (cumulative usage) → `message_stop`; an `error` event can
/// arrive after a 200).
enum AnthropicClient {
    static let keychainKey = "anthropicAPIKey"
    /// Vision amend (c) — an organization-scoped key must name a workspace on every request (`anthropic-workspace-id`,
    /// "wrkspc_…"; Anthropic's API-keys docs, read 2026-12-18). Optional: a workspace-scoped key needs none.
    static let workspaceKeychainKey = "anthropicWorkspaceID"
    static var workspaceID: String? {
        #if DEBUG
        if let w = debugWorkspaceOverride { return w.isEmpty ? nil : w }
        #endif
        guard FeatureFlags.cloudProviders else { return nil }
        let w = (KeychainHelper.load(key: workspaceKeychainKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return w.isEmpty ? nil : w
    }
    static let apiVersion = "2026-10-21"   // the docs' current version (read 2026-12-18); we send no temperature / top_p / document blocks

    /// api.anthropic.com. DEBUG `-DebugAnthropicBaseURL http://127.0.0.1:8790` points at the local stand-in
    /// (`scripts/cloud/standin.py`); Release can't be pointed anywhere else.
    #if DEBUG
    /// Self-test overrides (a launch argument outranks `UserDefaults.set`, so a test row can't change those).
    nonisolated(unsafe) static var debugBaseOverride: String?
    nonisolated(unsafe) static var debugKeyOverride: String?
    nonisolated(unsafe) static var debugWorkspaceOverride: String?
    #endif

    static var baseURL: URL {
        #if DEBUG
        if let s = debugBaseOverride, let u = URL(string: s) { return u }
        if let s = UserDefaults.standard.string(forKey: "DebugAnthropicBaseURL"), let u = URL(string: s) { return u }
        #endif
        return URL(string: "https://api.anthropic.com")!
    }

    /// The saved key (nil when none). DEBUG `-DebugAnthropicKey` stands in for the Keychain in tests (stand-in keys only).
    static var apiKey: String? {
        #if DEBUG
        if let k = debugKeyOverride { return k }
        if let k = UserDefaults.standard.string(forKey: "DebugAnthropicKey"), !k.isEmpty { return k }
        #endif
        guard FeatureFlags.cloudProviders else { return nil }
        let k = (KeychainHelper.load(key: keychainKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }

    // MARK: - Models

    struct Model: Codable, Hashable, Sendable, Identifiable {
        let id: String
        let displayName: String
        let maxInputTokens: Int?
        let imageInput: Bool?
    }

    static func listModels(key: String, workspace: String? = workspaceID) async throws -> [Model] {
        var out: [Model] = []
        var after: String? = nil
        for _ in 0..<5 {   // paged; a handful of pages is every model there is
            var comps = URLComponents(url: baseURL.appendingPathComponent("v1/models"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "limit", value: "100")] + (after.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
            var req = URLRequest(url: comps.url!, timeoutInterval: 20)
            headers(key: key, workspace: workspace).forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
            let (data, resp) = try await data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw CloudError.from(status: status, body: data) }
            let page = try parseModels(data)
            out += page.models
            guard page.hasMore, let last = page.lastID else { break }
            after = last
        }
        return out
    }

    static func parseModels(_ data: Data) throws -> (models: [Model], hasMore: Bool, lastID: String?) {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = obj["data"] as? [[String: Any]] else {
            throw CloudError.badResponse
        }
        let models: [Model] = arr.compactMap { m in
            guard let id = m["id"] as? String else { return nil }
            if (m["lifecycle"] as? String) == "retired" { return nil }   // a retired model can't answer: not offered
            let caps = m["capabilities"] as? [String: Any]
            let image = (caps?["image_input"] as? [String: Any])?["supported"] as? Bool
            return Model(id: id, displayName: (m["display_name"] as? String) ?? id,
                         maxInputTokens: m["max_input_tokens"] as? Int, imageInput: image)
        }
        return (models, obj["has_more"] as? Bool ?? false, obj["last_id"] as? String)
    }

    // MARK: - Messages (streaming)

    /// What one cloud answer cost, as the API reported it (exact token counts).
    struct Usage: Codable, Hashable, Sendable {
        var inputTokens = 0
        var outputTokens = 0
        var cacheReadTokens = 0
        var cacheWriteTokens = 0
        /// Step 5 — searches Anthropic's web search tool ran for this answer (`usage.server_tool_use.web_search_requests`),
        /// billed per search on top of tokens. Optional: answers saved before step 5 decode nil.
        var webSearches: Int? = nil

        /// A search turn's requests, added up (each request reports its own counts).
        func adding(_ o: Usage) -> Usage {
            var u = self
            u.inputTokens += o.inputTokens; u.outputTokens += o.outputTokens
            u.cacheReadTokens += o.cacheReadTokens; u.cacheWriteTokens += o.cacheWriteTokens
            if o.webSearches != nil || u.webSearches != nil { u.webSearches = (u.webSearches ?? 0) + (o.webSearches ?? 0) }
            return u
        }
    }

    /// The last request that left the device, for "Show the last request" (testing builds): the exact body, the
    /// headers with the key redacted, and what it carried.
    struct LastRequest: Sendable {
        let at: Date
        let url: String
        let headers: [(String, String)]
        let body: String
        let pictures: [String]   // vision: one line per picture ("label · 1568×1176 · 312 KB · ~2,352 tokens")
        let readEntries: [CloudReadEntry]
        /// The bytes that actually left (the shown body replaces each picture's base64 with its size).
        var sentBytes: Int = 0
    }
    @MainActor static var lastRequest: LastRequest?

    /// A box the stream fills in as it goes: the usage the API reported and the model that answered.
    final class TurnRecord: @unchecked Sendable {
        private let lock = NSLock()
        private var _usage = Usage()
        private var _model = ""
        var usage: Usage { lock.withLock { _usage } }
        var model: String { lock.withLock { _model } }
        func set(usage: Usage) { lock.withLock { _usage = usage } }
        func set(model: String) { lock.withLock { _model = model } }
    }

    static func body(_ r: SealedCloudRequest) -> [String: Any] {
        if r.draft.carries { return carryingBody(r) }
        var b: [String: Any] = [
            "model": r.draft.model,
            "max_tokens": r.draft.maxTokens,
            "stream": true,
            "messages": PictureWire.messages(r.draft.messages.map { ["role": $0.role, "content": $0.content] },
                                             pictures: r.draft.pictures, format: .anthropicBlocks),
        ]
        if !r.draft.system.isEmpty { b["system"] = r.draft.system }
        // Step 6 — attached PDFs: document blocks before the question's text on the last user message (Anthropic's PDF
        // guide: documents first).
        if !r.draft.documents.isEmpty, var msgs = b["messages"] as? [[String: Any]], let i = msgs.lastIndex(where: { $0["role"] as? String == "user" }) {
            var content: [[String: Any]] = (msgs[i]["content"] as? [[String: Any]]) ?? [["type": "text", "text": (msgs[i]["content"] as? String) ?? ""]]
            content.insert(contentsOf: r.draft.documents.map(documentBlock), at: 0)
            msgs[i]["content"] = content
            b["messages"] = msgs
        }
        // Step 5 — the search loop: the tool Claude may use, and the loop's later messages (Claude's blocks echoed back
        // exactly, then the tool results), after the sealed messages.
        // Review fix 16 — no `tool_choice` anywhere: the step limit is the "last search" line, then an error result (the
        // loop, `ClaudeLoopState.advance`); every Claude request today is a carrying one, where it would rewrite the cache.
        if let tools = r.draft.tools.wire { b["tools"] = tools }
        if !r.tail.isEmpty, var msgs = b["messages"] as? [[String: Any]] {
            for t in r.tail { msgs.append(["role": t.role, "content": t.blocks]) }
            b["messages"] = msgs
        }
        return b
    }

    static func documentBlock(_ d: ModelDocument) -> [String: Any] {
        ["type": "document", "title": d.name, "source": ["type": "base64", "media_type": "application/pdf", "data": d.base64]]
    }
    static func imageBlock(_ p: ModelPicture) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": p.mediaType, "data": p.base64]]
    }
    static let ephemeral: [String: Any] = ["type": "ephemeral"]

    /// Chat remembers (Part B) — a request that carries the chat: every message as content blocks (files, then pictures,
    /// then the text: Anthropic's order), each carried message with ITS OWN pictures and files, so the front of the request
    /// is byte for byte the last one's. The cache marks (Anthropic's multi-turn pattern, read 12-27): the end of the system
    /// prompt (tools and opening), the end of the last carried message (so a turn that adds many blocks still finds the
    /// conversation within the 20-block lookback), a fourth half-way through a new message of more than 15 blocks, and the
    /// automatic top-level mark, which lands on the last block and moves forward each request (the search loop's steps
    /// read each other's front). No `tool_choice`: changing it rewrites the messages' cache (the step limit is kept by
    /// answering further calls with an error instead).
    static func carryingBody(_ r: SealedCloudRequest) -> [String: Any] {
        let turns = r.draft.messages
        let lastUser = turns.lastIndex { $0.role == "user" }
        var msgs: [[String: Any]] = []
        var marks = 1   // the system prompt's
        for (i, t) in turns.enumerated() {
            var docs = t.documents, pics = t.pictures
            if i == lastUser { docs += r.draft.documents; pics += r.draft.pictures }
            var blocks: [[String: Any]] = docs.map(documentBlock) + pics.map(imageBlock) + [["type": "text", "text": t.content]]
            if let lastUser, i == lastUser - 1, marks < 3 {   // the last carried message
                blocks[blocks.count - 1]["cache_control"] = ephemeral; marks += 1
            }
            if i == lastUser, blocks.count > 15, marks < 3 {
                blocks[blocks.count / 2]["cache_control"] = ephemeral; marks += 1
            }
            msgs.append(["role": t.role, "content": blocks])
        }
        for t in r.tail { msgs.append(["role": t.role, "content": t.blocks]) }
        var b: [String: Any] = [
            "model": r.draft.model,
            "max_tokens": r.draft.maxTokens,
            "stream": true,
            "messages": msgs,
            "cache_control": ephemeral,   // automatic: the last block (a fourth mark at most)
        ]
        b["system"] = [["type": "text", "text": r.draft.system, "cache_control": ephemeral]]
        if let tools = r.draft.tools.wire { b["tools"] = tools }
        return b
    }

    /// "Show the last request": the exact body, with each picture's base64 replaced by what it is (the bytes are counted
    /// in its line under Pictures).
    static func shownBody(_ body: Data, pictures: [ModelPicture], documents: [ModelDocument] = []) -> String {
        var s = String(decoding: body, as: UTF8.self)
        for (i, d) in documents.enumerated() {
            for form in [d.base64, d.base64.replacingOccurrences(of: "/", with: "\\/")] {
                s = s.replacingOccurrences(of: form, with: "<file \(i + 1): \(d.summary)>")
            }
        }
        for (i, p) in pictures.enumerated() {
            // JSON may write base64's "/" as "\/": both forms are replaced.
            for form in [p.base64, p.base64.replacingOccurrences(of: "/", with: "\\/")] {
                s = s.replacingOccurrences(of: form, with: "<picture \(i + 1): \(p.summary)>")
            }
        }
        return s
    }
    static func pictureLines(_ pictures: [ModelPicture], documents: [ModelDocument] = []) -> [String] {
        pictures.map { "\($0.label) · \($0.summary) · ~\($0.claudeTokens.formatted()) tokens" }
            + documents.map { "File · \($0.summary)" }
    }

    static func headers(key: String, workspace: String? = workspaceID) -> [String: String] {
        var h = ["authorization": "Bearer \(key)", "anthropic-version": apiVersion, "content-type": "application/json", "accept": "text/event-stream"]
        if let workspace, !workspace.isEmpty { h["anthropic-workspace-id"] = workspace }
        return h
    }

    /// Vision amend (c) — what a key check found (Settings › Claude (testing), as the key is typed).
    enum KeyCheck: Equatable {
        case accepted(models: Int)
        case refused(String)        // Anthropic said no: the key, its workspace, or the account (words say which)
        case couldNotCheck(String)  // offline, busy, a timeout: says nothing about the key
    }
    /// The model list for a typed key (and workspace): the same call the model menu makes. It sends the key only,
    /// nothing from the library.
    static func checkKey(_ key: String, workspace: String?) async -> KeyCheck {
        do {
            let models = try await listModels(key: key, workspace: workspace)
            return .accepted(models: models.count)
        } catch {
            let e = CloudError.wrap(error)
            let words = (e as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if let ce = e as? CloudError, ce.couldNotCheck { return .couldNotCheck(ce.couldNotCheckWords) }
            return .refused(words)
        }
    }

    /// Streams the answer as `ModelRouter.ModelDelta`s (answer text; a `finished` with the stop reason). Usage lands in
    /// `record` as the API reports it.
    static func stream(_ r: SealedCloudRequest, record: TurnRecord) -> AsyncThrowingStream<ModelRouter.ModelDelta, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    guard let key = apiKey else { throw CloudError.noKey }
                    let bodyData = try JSONSerialization.data(withJSONObject: body(r), options: [.sortedKeys, .withoutEscapingSlashes])
                    var req = URLRequest(url: baseURL.appendingPathComponent("v1/messages"), timeoutInterval: 120)
                    req.httpMethod = "POST"
                    headers(key: key).forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
                    req.httpBody = bodyData
                    let sentURL = req.url?.absoluteString ?? ""
                    let shown = shownBody(bodyData, pictures: r.draft.pictures, documents: r.draft.documents)
                    let pictureLines = pictureLines(r.draft.pictures, documents: r.draft.documents)
                    await MainActor.run {
                        lastRequest = LastRequest(at: Date(), url: sentURL,
                                                  headers: headers(key: "…redacted").sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                                                  body: shown, pictures: pictureLines,
                                                  readEntries: r.draft.readEntries, sentBytes: bodyData.count)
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
                    for try await line in bytes.lines {
                        guard let ev = parser.feed(line) else { continue }
                        switch try handle(event: ev, record: record) {
                        case .text(let t): continuation.yield(.answer(t))
                        case .stop(let reason): continuation.yield(.finished(reason == "max_tokens" ? "length" : reason))
                        case .none: break
                        case .done: continuation.finish(); return
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: CloudError.wrap(error))
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    enum EventResult { case text(String), stop(String), none, done }

    /// One SSE event → what it means for the answer.
    static func handle(event: (name: String, data: String), record: TurnRecord) throws -> EventResult {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(event.data.utf8))) as? [String: Any] else { return .none }
        let type = (obj["type"] as? String) ?? event.name
        switch type {
        case "message_start":
            if let m = obj["message"] as? [String: Any] {
                if let model = m["model"] as? String { record.set(model: model) }
                if let u = m["usage"] as? [String: Any] { record.set(usage: merge(record.usage, u)) }
            }
            return .none
        case "content_block_delta":
            if let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String { return .text(t) }
            return .none
        case "message_delta":
            if let u = obj["usage"] as? [String: Any] { record.set(usage: merge(record.usage, u)) }
            if let d = obj["delta"] as? [String: Any], let reason = d["stop_reason"] as? String { return .stop(reason) }
            return .none
        case "message_stop":
            return .done
        case "error":
            let e = obj["error"] as? [String: Any]
            throw CloudError.api(type: (e?["type"] as? String) ?? "api_error", message: e?["message"] as? String, status: 200)
        default:
            return .none   // ping, content_block_start/stop, thinking deltas
        }
    }

    /// `message_delta` usage is CUMULATIVE: a field present replaces the earlier value.
    static func merge(_ u: Usage, _ j: [String: Any]) -> Usage {
        var u = u
        if let v = j["input_tokens"] as? Int { u.inputTokens = v }
        if let v = j["output_tokens"] as? Int { u.outputTokens = v }
        if let v = j["cache_read_input_tokens"] as? Int { u.cacheReadTokens = v }
        if let v = j["cache_creation_input_tokens"] as? Int { u.cacheWriteTokens = v }
        if let st = j["server_tool_use"] as? [String: Any], let v = st["web_search_requests"] as? Int { u.webSearches = v }
        return u
    }

    // MARK: - Transport (a seam for the self-tests)

    static func data(for req: URLRequest) async throws -> (Data, URLResponse) { try await URLSession.shared.data(for: req) }
    static func bytes(for req: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) { try await URLSession.shared.bytes(for: req) }
}

/// Server-sent events: `event:` / `data:` lines, an event per blank line.
struct SSEParser {
    private var name = ""
    private var data = ""
    /// `URLSession.AsyncBytes.lines` drops the blank separator lines, so an event is emitted on its `data:` line (the
    /// Messages API sends one `data:` line per event).
    mutating func feed(_ line: String) -> (name: String, data: String)? {
        if line.hasPrefix("event:") { name = line.dropFirst(6).trimmingCharacters(in: .whitespaces); return nil }
        if line.hasPrefix("data:") {
            data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            defer { name = ""; data = "" }
            return (name, data)
        }
        return nil
    }
}

/// Cloud failures, in plain words.
enum CloudError: LocalizedError, Equatable {
    case noKey
    case offline
    case badResponse
    case api(type: String, message: String?, status: Int)
    case transport(String)

    static func from(status: Int, body: Data) -> CloudError {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let e = obj?["error"] as? [String: Any]
        return .api(type: (e?["type"] as? String) ?? "http_\(status)", message: e?["message"] as? String, status: status)
    }

    static func wrap(_ error: Error) -> Error {
        if error is CloudError || error is CloudBoundaryError || error is CancellationError { return error }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed:
                // Fix-up 2 (D, oddity i) — which of these it was ("offline" right after a return, in T's log): -1005 is a
                // pooled connection that went stale while suspended; -1009 really no network.
                WalkAway.log("Claude request: read as offline (URL error \(u.code.rawValue))")
                return CloudError.offline
            case .cancelled: return CancellationError()
            default: return CloudError.transport(u.localizedDescription)
            }
        }
        return CloudError.transport(error.localizedDescription)
    }

    /// Vision amend (c) — the key (or its workspace) is the problem: the fix is in Settings › Claude (testing).
    var isKeyProblem: Bool {
        switch self {
        case .noKey: return true
        case .api(let type, let message, let status):
            let m = (message ?? "").lowercased()
            return status == 401 || status == 403 || type == "authentication_error" || type == "permission_error"
                || m.contains("anthropic-workspace-id") || m.contains("valid workspace id") || (status == 404 && m.contains("workspace"))
        default: return false
        }
    }
    /// AirPad couldn't reach a verdict (offline, busy, a timeout): never a statement about the key.
    var couldNotCheck: Bool {
        switch self {
        case .offline, .transport, .badResponse: return true
        case .api(let type, _, let status):
            return status == 429 || status >= 500 || type == "overloaded_error" || type == "api_error" || type == "rate_limit_error"
        case .noKey: return false
        }
    }
    var couldNotCheckWords: String {
        switch self {
        case .offline: return "AirPad couldn't check the key: you're offline. Your key may be fine; check again when you're connected."
        default: return "AirPad couldn't check the key just now (Anthropic didn't answer in time or is busy). Your key may be fine; tap Check to try again."
        }
    }

    var errorDescription: String? {
        switch self {
        case .noKey: return "Claude needs your Anthropic API key. Add it in Settings › Claude (testing)."
        case .offline: return "You're offline, so Claude can't answer. Connect and try again."
        case .badResponse: return "Anthropic sent an answer AirPad couldn't read. Try again."
        case .transport(let s): return "Couldn't reach Anthropic: \(s)"
        case .api(let type, let message, let status):
            let m = (message ?? "").lowercased()
            // Vision amend (c) — an organization-scoped key without (or with a wrong) workspace (Anthropic's documented
            // 400 / 404 words).
            if m.contains("anthropic-workspace-id") && (m.contains("not scoped") || m.contains("must include")) {
                return "This key belongs to your whole Anthropic organization, so Claude also needs a workspace. Paste the workspace's ID (it starts wrkspc_) under the key in Settings › Claude (testing), or make a key for one workspace in the Anthropic Console."
            }
            if m.contains("valid workspace id") {
                return "That workspace ID isn't one Anthropic knows the shape of. It starts wrkspc_: copy it from the Anthropic Console into Settings › Claude (testing)."
            }
            if status == 404 && m.contains("workspace") && m.contains("not found") {
                return "This key can't use that workspace. Check the workspace ID in Settings › Claude (testing)."
            }
            switch (type, status) {
            case ("authentication_error", _), (_, 401):
                return "Anthropic didn't accept this API key. Check it in Settings › Claude (testing)."
            case ("billing_error", _), (_, 402):
                return "Your Anthropic account is out of credit. Add credit in the Anthropic Console, then try again."
            case ("permission_error", _), (_, 403):
                return "This API key isn't allowed to use that model. Pick another Claude model in the model menu."
            case ("not_found_error", _), (_, 404):
                return "That Claude model isn't available any more. Pick another in the model menu."
            case ("request_too_large", _), (_, 413):
                return "This question carries too much for Claude. Ask about fewer entries at once."
            case _ where m.contains("spend limit") || type == "enforced_spend_limit_reached":
                return "Your Anthropic spend limit is reached. Raise it in the Anthropic Console, or wait for it to reset."
            case ("rate_limit_error", _), (_, 429):
                return "Anthropic is limiting requests right now. Try again in a minute."
            case ("overloaded_error", _), (_, 529), (_, 500), (_, 502), (_, 503), (_, 504), ("api_error", _):
                return "Anthropic is busy right now. Try again shortly."
            default:
                return "Anthropic couldn't answer (\(status == 200 ? type : "HTTP \(status)")). Try again."
            }
        }
    }
}
