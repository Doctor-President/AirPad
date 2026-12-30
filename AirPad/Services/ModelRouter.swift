import Foundation
import UIKit
import FoundationModels
import os

/// The note-summary lever's result, provider-agnostic (`processNode`'s shape). Title + summary,
/// nothing else — the corpus-aware extras (tags/mood/domain/neighborhood) belong to the DORMANT
/// `processNodeCorpusAware` path, which is NOT routed here.
struct NodeSummaryResult: Sendable {
    var title: String
    var summary: String
}

/// The substrate lever's result, provider-agnostic (`processSubstrate`'s shape). Summary + a
/// FREE-FORM folksonomy. ★ There is deliberately NO vocabulary enum here: the substrate call
/// produces open folksonomy by settled decision (ws-lever.md § THE TAG PRODUCER); normalization
/// and embedding-match against the user's existing tags happen DETERMINISTICALLY downstream. This
/// is a SEPARATE shape from `NodeSummaryResult`, and a SEPARATE refusal locus — a node can lose
/// its summary, its tags, or both, independently. (This is why there are two methods, not one
/// struct with empty fields: `tags: []` going invisible for months is exactly the failure the
/// two-shape split avoids.)
struct SubstrateResult: Sendable {
    var summary: String
    var folksonomy: [String]
}

/// Decoding shape for the on-device model's node-summary JSON. Both fields optional — a local
/// model omits or mistypes keys; the caller coerces to `NodeSummaryResult`'s non-optionals.
private struct LocalNodeSummaryJSON: Decodable {
    var title: String?
    var summary: String?
}

/// Decoding shape for the on-device model's substrate JSON. Both fields optional; `tags` is the
/// free-form folksonomy (no fixed vocabulary — the same shape as `AppleNaming.substrate`).
private struct LocalSubstrateJSON: Decodable {
    var summary: String?
    var tags: [String]?
}

/// Librarian model routing. Reads the Keychain for configured providers
/// and dispatches `generate(...)` to the active one.
///
/// Privacy oath: Foundation Model is the default. Ollama only runs when
/// the user has explicitly configured an endpoint in Settings (no key, no
/// call). Frontier providers (Anthropic / OpenAI / DeepSeek) are stored
/// for future routing — today their keys are recognized for display in
/// Settings but no HTTP dispatch exists; routing them lands in a later
/// commit and would be a privacy-policy change (corpus content leaving
/// the device boundary), so we don't ship a half-wired path today.
///
/// Single static dispatch so the call site (`LibrarianState`) doesn't
/// hold a router instance — every query reads the latest Keychain state.
enum ModelRouter {

    /// Resolved provider for the current Keychain state. Frontier
    /// providers map to `.foundationModel` until their HTTP paths land.
    enum Provider: Sendable {
        case foundationModel
        case ollama(endpoint: String)
        /// A paired desktop AirPad Host reached over the tunnel with app-layer E2E
        /// (Stage 4). Wins over everything when a pairing exists — it's the deliberate
        /// "reach my computer's model from anywhere" path.
        case host(HostPairing)
        /// On-device MLX model (Stage 1's `LocalModelService`). Resolved ONLY by
        /// `structuredProvider()` for the enrichment lever — `active` (the free-text
        /// Librarian path) never returns it, by design (see `structuredProvider`).
        case local
        /// Cloud keys first cut — Claude, with the user's own key (testing builds only). Answers Library and plain
        /// questions through `CloudBoundary` + `AnthropicClient` ONLY (`ChatSession.send`); the untyped streaming
        /// dispatcher refuses it, and `generate()` never sees it (`localActive`).
        case anthropic(model: String)

        var displayName: String {
            switch self {
            case .anthropic(let m): return "Claude (\(m))"
            case .foundationModel: return "Foundation Model"
            case .ollama: return "Ollama (local)"
            case .host(let p): return "Host — \(p.displayHost)"
            case .local: return "Private model (on-device)"
            }
        }
    }

    /// Resolves the active provider. A paired Host wins over everything (it's the marquee
    /// remote path); then Ollama over FM when the endpoint parses; else FM so a malformed
    /// setting can't strand the user.
    static var active: Provider {
        // Cloud keys first cut — Claude answers when it is chosen in the model menu and can answer (testing build, a key
        // saved, a model picked, consent given). Otherwise the local derivation below, unchanged.
        if chosenRoute == .claude, let m = claudeReadyModel { return .anthropic(model: m) }
        return localActive
    }

    /// Claude's picked model when Claude can answer right now, else nil.
    static var claudeReadyModel: String? {
        guard FeatureFlags.cloudProviders, CloudBoundary.hasConsent(.anthropic), AnthropicClient.apiKey != nil,
              let m = ClaudeCatalog.pickedModel, !m.isEmpty else { return nil }
        return m
    }

    /// Who answers among the user's OWN models (this device, their Mac, their server) — never the cloud. Everything that
    /// is not a chat answer reads this: chat titles, Map cluster labels, the session summary, web-query wording, the
    /// web tool loop, enrichment. With Claude chosen it is what would answer if Claude weren't.
    static var localActive: Provider {
        // C2c / C4b2 (T ruling 2026-10-09: pairing is durable, model choice is independent of it) — ONE derivation of
        // who answers. The user's pick wins when it can answer: Apple Intelligence (when ready on this iPhone) or their
        // own server (when configured). Otherwise a paired Mac, then the server, then Apple Intelligence. A Mac that's
        // away still answers `.host` (the ask fails fast, saying so) — never a silent switch to another model.
        // The pill, Settings and every send read this same value, and re-read it on `.librarianRouteChanged`.
        let endpoint = configuredEndpoint
        switch chosenRoute {
        case .onDevice? where onDeviceAvailable:
            return .foundationModel
        case .endpoint?:
            if let endpoint { return .ollama(endpoint: endpoint) }
        default:
            break
        }
        if let pairing = HostPairing.load() { return .host(pairing) }
        // C4b2 (T 2026-10-10) — with nothing chosen, a server that didn't answer is skipped (Apple Intelligence
        // answers instead). A CHOSEN server stays chosen, shown "not reachable", like the Mac.
        if let endpoint, !endpointUnreachable { return .ollama(endpoint: endpoint) }
        return .foundationModel
    }

    /// C4b2 (T 2026-10-10) — the custom server didn't answer its last check (`HostCatalog.refreshEndpointModel`).
    /// Not checked yet this launch counts as reachable.
    static var endpointUnreachable: Bool {
        get { endpointLock.lock(); defer { endpointLock.unlock() }; return _endpointUnreachable }
        set { endpointLock.lock(); _endpointUnreachable = newValue; endpointLock.unlock() }
    }
    private static let endpointLock = NSLock()
    private static var _endpointUnreachable = false

    /// The custom endpoint (Ollama / LM Studio) from Settings → Advanced, or nil when none is set (or it won't parse).
    static var configuredEndpoint: String? {
        var endpoint = (KeychainHelper.load(key: "ollamaEndpoint") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        if let e = UserDefaults.standard.string(forKey: "DebugEndpointURL"), !e.isEmpty { endpoint = e }   // C2c tests
        // 1.1-D fix-up (D3) — the gauntlet's case 5 forces ONE failed send on the server route (a launch-arg
        // -DebugEndpointURL outranks a UserDefaults write, so the dead port has to be applied here).
        if CustomServer.debugForceUnreachable { endpoint = "http://127.0.0.1:9" }   // nothing listens on port 9
        #endif
        guard !endpoint.isEmpty, URL(string: endpoint) != nil else { return nil }
        return endpoint
    }

    /// STATE 2 for the free-text Ask/chat path: NO usable provider exists. True only when
    /// `active` resolves to FM (i.e. NO ollama endpoint configured) AND FM itself is
    /// unavailable (iOS < 26, or Apple Intelligence off / unsupported). ★ The on-device LOCAL
    /// model is deliberately NOT counted here — it is wired to the structured lever only, not
    /// to free-text Ask, so downloading it does not (yet) enable chat. Because `active` picks
    /// ollama first, this is ALWAYS false when an LM Studio / Ollama endpoint is set up — a
    /// user with a working endpoint is never told they have no model.
    /// ⚠️ Reads the Keychain (XPC) via `active`; call OFF the SwiftUI render path and cache the
    /// result (LibrarianState.askUnavailable) — never from a `body`.
    /// live-23 (5b) — Apple Intelligence is answering the Librarian (its refusals are detected and shown as declines).
    /// Reads `active` (Keychain, XPC) — call at send time, never from a `body`.
    static var isAppleIntelligenceActive: Bool {
        if case .foundationModel = active { return true }
        return false
    }

    static var askHasNoProvider: Bool {
        guard case .foundationModel = active else { return false }
        return !onDeviceAvailable
    }

    /// C4b2 (T ruling 2026-10-09) — who the user CHOSE to answer the Librarian, independent of pairing: their Mac,
    /// Apple Intelligence on this iPhone, or their own server. nil = never chosen (the Mac when paired, else the
    /// server, else Apple Intelligence). Persisted, so the pick survives relaunch and a Mac that's away; setting it
    /// posts `.librarianRouteChanged`. (Later sources — PCC, frontier keys — join as more cases.)
    enum Route: String { case mac, onDevice, endpoint, claude }
    private static let routeKey = "airpadLibrarianRoute"
    private static let legacyOnDeviceKey = "airpadLibrarianOnDevice"   // the first C4b2 build's on/off switch
    static var chosenRoute: Route? {
        get {
            if let r = UserDefaults.standard.string(forKey: routeKey).flatMap(Route.init(rawValue:)) { return r }
            return UserDefaults.standard.bool(forKey: legacyOnDeviceKey) ? .onDevice : nil
        }
        set {
            UserDefaults.standard.set(newValue?.rawValue, forKey: routeKey)
            UserDefaults.standard.removeObject(forKey: legacyOnDeviceKey)
            NotificationCenter.default.post(name: .librarianRouteChanged, object: nil)
        }
    }
    /// Apple Intelligence can answer on this device. DEBUG `-StubOnDeviceModel YES` stands in for it in the Simulator
    /// (which has none), so the ROUTE can be tested; the stub streams a canned answer.
    static var onDeviceAvailable: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "StubOnDeviceUnavailable") != nil { return false }
        if UserDefaults.standard.bool(forKey: "StubOnDeviceModel") { return true }
        #endif
        return SystemLanguageModel.default.isAvailable
    }

    /// Step 1 (T 2026-10-10) — the copy names the device AirPad runs on: iPhone, iPad, or Mac. Mac batch A: the Mac test
    /// is `isMacCatalystApp` (`isiOSAppOnMac` is false under Catalyst, so the Mac app said "iPhone").
    static let deviceNoun: String = RunningOnMac.isMac ? "Mac"
        : UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"

    /// C4b2 — why Apple Intelligence can't answer YET on this iPhone, for the picker to say so instead of hiding the
    /// row; nil when it's ready, or when this iPhone can't run it at all (then it isn't listed). DEBUG
    /// `-StubOnDeviceUnavailable notReady|notEnabled` stands in for either state in the Simulator.
    /// Copy T-approved 2026-10-10.
    static var onDeviceUnavailableNote: String? {
        let notEnabled = "Turn on Apple Intelligence in the Settings app to use it here."
        let notReady = "Apple Intelligence is still getting ready on this \(deviceNoun). Try again in a little while."
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "StubOnDeviceUnavailable") {
        case "notReady"?: return notReady
        case "notEnabled"?: return notEnabled
        default: break
        }
        #endif
        switch SystemLanguageModel.default.availability {
        case .unavailable(.appleIntelligenceNotEnabled): return notEnabled
        case .unavailable(.modelNotReady): return notReady
        default: return nil
        }
    }


    /// Brief BN3 — the active backend's real context window, in TOKENS. The Librarian's
    /// read-in-full budget is DERIVED from this (minus system prompt, history, and an answer
    /// reserve), replacing the fixed `askPassageCharBudget`/`contextBudgetChars` that were sized
    /// for a 4096-token stock window. The same rule then degrades gracefully per backend —
    /// generous on the Host, tight on FM — instead of one constant that either overflows the small
    /// window or starves the big one.
    ///
    /// The numbers, by provider:
    ///   • `.host` — 20,480. Brief BW3: right-sized DOWN from 32,768. The read context is capped at
    ///     `readContextTargetTokens` (12k, BT2), so a whole-entry read + system + a few turns of
    ///     history + the answer reserve fits comfortably under 20k (measured: read turns prompt-eval
    ///     ~6–7k tokens). A smaller num_ctx means a smaller KV allocation (~10 GB → ~6–7 GB on
    ///     qwen3:8b), which frees memory during a mixed session (capture, Done authoring) and cuts the
    ///     chance Ollama evicts the model — the "no reload in a session" goal. Measured finding: the
    ///     window size does NOT change PREFILL speed (that's token-count-bound, ~200 tok/s on M1 Max);
    ///     the win here is memory + load, not prefill. The request num_ctx overrides the Modelfile pin.
    ///   • `.foundationModel` — 4,096. Apple's on-device model is a hard 4K window; the budget
    ///     must never overflow it, so a big entry degrades to its best passages ("partial").
    ///   • `.ollama` — the server model's served window (1.1-D, `CustomServer.cachedContext`); 4,096 until
    ///     the first listing, and on a generic OpenAI-compatible server.
    ///   • `.local` — 4,096. The on-device MLX model is small and not wired to free-text Ask
    ///     anyway; a safe floor for exhaustiveness.
    /// Reads the Keychain (XPC) via `active` — call OFF the SwiftUI render path.
    static var contextWindowTokens: Int {
        #if DEBUG
        // Brief CH-A (T ruling 3) — `-GauntletHostNumCtx <n>` measures resident memory + read pass rate at a
        // smaller window with NO Host change: the app's num_ctx wins over the Host's `--num-ctx`, and the
        // read budget derives from this same value, so one override moves both, as production would.
        if case .host = active, UserDefaults.standard.integer(forKey: "GauntletHostNumCtx") > 0 {
            return UserDefaults.standard.integer(forKey: "GauntletHostNumCtx")
        }
        // s66 — the Part F self-test forces the server/Mac carry on a stub model (the Simulator's route is Apple's): its
        // window is the Mac's too, not Apple's 4,096 (a carry on 4,096 sets the first packet aside at once).
        if debugSmallCarryForced { return 20_480 }
        // Fix-up 3 (S8) — `-DebugServerWindow <n>`: the room the app plans a server chat in (the server keeps its own window),
        // so the set-aside line can be reached in a short chat.
        if case .ollama = active, UserDefaults.standard.integer(forKey: "DebugServerWindow") > 0 {
            return UserDefaults.standard.integer(forKey: "DebugServerWindow")
        }
        #endif
        switch active {
        case .anthropic(let m): return ModelProfile.claudeWindow(model: m)   // rebuild step 2 — Anthropic's own window for the model
        case .host:            return 20_480   // Brief BW3 — right-sized from 32768 (read cap is 12k; frees KV RAM)
        case .foundationModel: return 4_096
        // 1.1-D — the user's server: the chat model's REAL window from the last listing (Ollama /api/ps context_length,
        // LM Studio's loaded instance; an unloaded model is loaded at `CustomServer.loadContext`); 4,096 before the
        // first listing, or on a generic OpenAI-compatible server.
        case .ollama(let e):   return CustomServer.cachedContext(endpoint: e) ?? 4_096
        case .local:           return 4_096
        }
    }
    #if DEBUG
    /// s66 — `debug.smallCarryForce` (Part F self-test): the chat carries as on the user's server or Mac, whatever answers.
    static var debugSmallCarryForced: Bool { UserDefaults.standard.bool(forKey: "debug.smallCarryForce") }
    #endif

    // Brief BY — the app NO LONGER sends `keep_alive`. Retention is owned SOLELY by the Host's
    // residency mode (Always-ready/Manual = -1, Dynamic = the idle default), applied on the chat path
    // by the Host. BW's app-side `keep_alive=30m` was overriding Always-ready's -1 hold and stranding
    // held models (Brief BY). One owner, no override.

    /// Friendly, quiet name for the on-device Foundation Model — no network, safe
    /// to return instantly. (Wording confirmed by T.)
    static let foundationModelName = "Apple Intelligence"

    /// Resting label for a configured-but-not-yet-known remote endpoint (not
    /// probed, or unreachable). Clear and calm — never a blank or an error.
    static let remoteRestingName = "No model"

    /// Human-readable name of the model that will answer the NEXT turn. Reads the
    /// live provider (Keychain), so an endpoint swapped in Settings is reflected.
    /// Call this OFF the render path — it may hit the network for a remote endpoint
    /// (and the Keychain read is XPC-backed). FM returns instantly; a remote
    /// endpoint is listed for the model a chat will name (the SAME `CustomServer.chatModel` the
    /// generate path uses), falling back to the resting label if unreachable — so
    /// the caller always gets a display string, never a throw or an empty value.
    static func resolveActiveModelName() async -> String {
        switch active {
        case .foundationModel:
            // STEP 2 — honest on the floor: the FM name ONLY when FM is actually usable.
            // With no Apple Intelligence, FM resolves as the provider but can't run,
            // so the chip must NOT claim "Apple Intelligence" (that contradicted the Ask
            // no-model notice). Fall back to the resting "No model" label.
            return onDeviceAvailable ? foundationModelName : remoteRestingName
        case .ollama(let endpoint):
            // 1.1-D — the picked (else loaded, else first) model, by its friendly name. A listing only: naming the model
            // must never load it (`chatTarget` loads an LM Studio pick before a turn).
            guard let snap = try? await CustomServer.snapshot(endpoint: endpoint),
                  let m = CustomServer.chatModel(snap.models, pick: CustomServer.pick(for: endpoint)) else { return remoteRestingName }
            return CatalogModel.friendlyName(forTag: m.id)
        case .host(let pairing):
            // LOAD = SELECT: the label reflects what is RESIDENT (true by construction); only if
            // nothing is loaded do we fall back to the filtered list, then the resting label.
            if let resident = try? await residentHostModel(pairing: pairing), !resident.isEmpty {
                return resident
            }
            return (try? await firstHostModel(pairing: pairing)) ?? remoteRestingName
        case .local:
            // Unreachable via `active` (structured-lever only); present for exhaustiveness.
            return "Private model"
        case .anthropic(let m):
            return await MainActor.run { ClaudeCatalog.shared.name(for: m) }
        }
    }

    /// One-shot text generation. The system prompt is sent as a separate
    /// role for Ollama (OpenAI chat-completions shape); for FM it's
    /// concatenated since `LanguageModelSession` doesn't expose a system
    /// channel today.
    /// live-29 (2) — `maxTokens` caps a one-shot Host answer below the General budget (a chat title: 64).
    static func generate(systemPrompt: String, userPrompt: String, maxTokens: Int? = nil) async throws -> String {
        // Cloud keys first cut — one-shot jobs (titles, cluster labels, summaries, web-query wording) stay on the user's
        // own models: `localActive` has no cloud case, so none of them can reach Claude.
        switch localActive {
        case .foundationModel:
            return try await generateFoundationModel(systemPrompt: systemPrompt, userPrompt: userPrompt)
        case .ollama(let endpoint):
            return try await generateOllama(endpoint: endpoint, systemPrompt: systemPrompt, userPrompt: userPrompt)
        case .host(let pairing):
            return try await generateHost(pairing: pairing, systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: maxTokens)
        case .local:
            // Unreachable: `active` never resolves to .local — the on-device model serves only the
            // enrichment lever via `generateStructured`, not the free-text Librarian path. Defensive → FM.
            return try await generateFoundationModel(systemPrompt: systemPrompt, userPrompt: userPrompt)
        case .anthropic:
            // Unreachable: `localActive` never resolves to the cloud. Refuse rather than send.
            throw RouterError.cloudNeedsBoundary
        }
    }

    /// Two channels a model turn can carry. `.answer` is the reply that persists; `.thinking`
    /// is a reasoning-model's thought process — EPHEMERAL to the latest turn, never persisted
    /// (the TYPE enforces the split, not a remembered `if`). Only the Host path emits `.thinking`
    /// (its native /api/chat separates the two, translated at the Host); FM/Ollama emit `.answer`.
    enum ModelDelta: Sendable {
        case answer(String)
        case thinking(String)
        /// live-28 (1) — the Host's terminal `finish_reason` ("stop", "length" = Ollama hit `num_predict`).
        case finished(String)
    }

    /// Streaming text generation. Yields incremental deltas as they arrive. For Ollama this is
    /// real SSE streaming via `URLSession.bytes` — the per-chunk clock dissolves the silent 60s
    /// timeout that plagues the one-shot `generate(...)` path. For Foundation Model this is
    /// `LanguageModelSession.streamResponse(to:)`, whose cumulative snapshots are converted to
    /// deltas in `streamFoundationModel` so both providers present the identical delta contract.
    /// `think` (per-chat, OFF by default) reaches only the Host path — the sole endpoint that
    /// honors it (Ollama's native /api/chat, via the Host).
    /// One chat message on the wire. `role` ∈ {"system","user","assistant"}.
    typealias WireMessage = [String: String]

    /// Streaming from a SINGLE folded prompt (legacy shape). Kept for the BUG-36 continuation path,
    /// which hands a pre-rendered transcript. Builds `[system?, user]` and dispatches.
    static func generateStreaming(
        systemPrompt: String,
        userPrompt: String,
        requestID: String? = nil,
        think: Bool = false
    ) -> AsyncThrowingStream<ModelDelta, Error> {
        var msgs: [WireMessage] = []
        if !systemPrompt.isEmpty { msgs.append(["role": "system", "content": systemPrompt]) }
        msgs.append(["role": "user", "content": userPrompt])
        return generateStreaming(messages: msgs, numCtx: nil, requestID: requestID, think: think)
    }

    /// Brief BR — streaming from a proper CHAT: `system` + real-role `history` + the current `user`
    /// turn, with an explicit `numCtx` so the backend serves a window big enough for the packet.
    /// This is the ONE shape all live Library turns use — never a flattened "User:/Assistant:"
    /// string. Two things went wrong on the Host path before this: the read packet was folded into a
    /// single user message ending "Assistant:" (so Qwen3 continued a transcript, leaking "Assistant:"
    /// + echoing the question), and Ollama served the model's DEFAULT window (qwen3:8b → 4096) and
    /// TRUNCATED the ~6k-token entry — the receipt said "Read 1 entry in full" while the model saw
    /// only the tail. Real roles fix the first; `numCtx` (forwarded by the Host into
    /// `options.num_ctx`) fixes the second.
    static func generateStreaming(
        systemPrompt: String,
        history: [WireMessage],
        userContent: String,
        numCtx: Int?,
        maxTokens: Int? = nil,
        requestID: String? = nil,
        think: Bool = false,
        pictures: [ModelPicture] = []
    ) -> AsyncThrowingStream<ModelDelta, Error> {
        var msgs: [WireMessage] = []
        if !systemPrompt.isEmpty { msgs.append(["role": "system", "content": systemPrompt]) }
        msgs.append(contentsOf: history)
        msgs.append(["role": "user", "content": userContent])
        return generateStreaming(messages: msgs, numCtx: numCtx, maxTokens: maxTokens, requestID: requestID, think: think, pictures: pictures)
    }

    #if DEBUG
    /// Brief BR verify — the wire message array the chat path builds (system + real-role history +
    /// current user), so a self-test can assert the SHAPE without a live backend: system leads,
    /// history roles are preserved, the current turn is a `user` message, and NOTHING is a flattened
    /// "User:/Assistant:" transcript. Locks the contract against a regression back to the fold.
    static func debugWireMessages(systemPrompt: String, history: [WireMessage], userContent: String) -> [WireMessage] {
        var msgs: [WireMessage] = []
        if !systemPrompt.isEmpty { msgs.append(["role": "system", "content": systemPrompt]) }
        msgs.append(contentsOf: history)
        msgs.append(["role": "user", "content": userContent])
        return msgs
    }
    #endif

    /// The streaming dispatcher — every provider consumes the SAME message array + `numCtx`.
    /// live-28 (1): `maxTokens` is the answer budget (`AnswerCap`), sent to the Host as `options.num_predict`.
    /// Vision (2026-12-18): `pictures` ride on the LAST user message, in each provider's own format (`PictureWire`).
    static func generateStreaming(
        messages: [WireMessage],
        numCtx: Int?,
        maxTokens: Int? = nil,
        requestID: String? = nil,
        think: Bool = false,
        pictures: [ModelPicture] = []
    ) -> AsyncThrowingStream<ModelDelta, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    #if DEBUG
                    // Brief CH-0 — `-GauntletReplay`: stream a RECORDED turn instead of the model, so the
                    // known-bad corpus runs through the real retrieval → ChatSession → UI capture path.
                    if let replay = GauntletTap.shared.nextReplayTurn() {
                        GauntletTap.shared.noteModel("replay")
                        for d in replay.deltas {
                            try await Task.sleep(for: .milliseconds(replay.delayMs))
                            continuation.yield(d.thinking ? .thinking(d.s) : .answer(d.s))
                        }
                        continuation.finish()
                        return
                    }
                    #endif
                    #if DEBUG
                    // live-27 (4) — `-StubAnswerModels "apple,qwen3:4b-instruct-2507-q4_K_M"`: the n-th answer of the
                    // launch comes from the n-th entry (cycling), "apple" = Apple Intelligence, anything else = that tag
                    // on the Host — a model switch mid-chat, deterministic, with no Mac (the provenance UI row).
                    if let list = UserDefaults.standard.string(forKey: "StubAnswerModels"), !list.isEmpty {
                        let models = list.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                        let pick = models[stubAnswerCount % models.count]; stubAnswerCount += 1
                        lastAnswerSource = pick == "apple" ? AnswerSource(route: .apple, model: foundationModelName)
                                                           : AnswerSource(route: .host, model: pick)
                        try await Task.sleep(for: .milliseconds(300))
                        let who = pick == "apple" ? foundationModelName : pick
                        // ★ Amend 12-28e — the chat-boundary rows read what each stub answer was sent, find its words by
                        // its own token, and slow it (`StubAnswerDelayMS`) so a chat can be left while it is written.
                        debugStubRequests.append(messages)
                        let slow = UserDefaults.standard.integer(forKey: "StubAnswerDelayMS")
                        let token = slow > 0 ? "QZSTUB\(stubAnswerCount) " : ""
                        // ★ Review s69c — `StubAnswerThinking`: the answer comes with a thought process (the Thought-process
                        // panel's row: a parked turn's reasoning never shows in the chat opened).
                        if UserDefaults.standard.bool(forKey: "StubAnswerThinking") {
                            continuation.yield(.thinking("QZTHINK\(stubAnswerCount) the stub's reasoning. "))
                        }
                        for w in "\(token)This answer was written by \(who) (stub).".split(separator: " ") {
                            continuation.yield(.answer(String(w) + " ")); try await Task.sleep(for: .milliseconds(slow > 0 ? slow : 30))
                        }
                        continuation.finish(); return
                    }
                    #endif
                    switch active {
                    case .foundationModel:
                        lastAnswerSource = AnswerSource(route: .apple, model: foundationModelName)
                        if LibRec.isOn, #available(iOS 26.4, *) {   // sweep 2a — the request's size in the model's own tokens
                            let req = AppleChat.request(messages)
                            let whole = ([req.instructions] + req.history.map { $0.content } + [req.prompt]).joined(separator: "\n\n")
                            let promptTokens = (try? await SystemLanguageModel.default.tokenCount(for: whole)) ?? -1
                            let modelWindow = SystemLanguageModel.default.contextSize
                            LibRec.set("tokens", .row([("prompt", .int(promptTokens)), ("modelWindow", .int(modelWindow))]))
                        }
                        #if DEBUG
                        debugLastApplePrompt = AppleChat.request(messages).prompt   // live-29 (B5) — what the turn carried
                        debugLastAppleInstructions = AppleChat.request(messages).instructions   // live-30 (A1) — where the results go
                        if WebTrace.shared.on {   // live-36 (1)/(2) — the exact request, the window and its size in tokens
                            let req = AppleChat.request(messages)
                            let whole = ([req.instructions] + req.history.map { $0.content } + [req.prompt]).joined(separator: "\n\n")
                            var tokens = -1, window = -1
                            if #available(iOS 26.4, *) {
                                tokens = (try? await SystemLanguageModel.default.tokenCount(for: whole)) ?? -1
                                window = SystemLanguageModel.default.contextSize
                            }
                            WebTrace.shared.note("applePrompt", ["instructions": req.instructions, "prompt": req.prompt,
                                                                 "history": req.history.map { "\($0.role): \($0.content)" },
                                                                 "contextSize": window, "tokenCount": tokens, "chars": whole.count])
                        }
                        if UserDefaults.standard.bool(forKey: "StubOnDeviceModel") {
                            try await Task.sleep(for: .milliseconds(400))
                            var stubText = "This answer comes from Apple Intelligence on this iPhone (stub)."
                            // live-29 (B5) — a web-grounded turn: cite the first result, except a "lighthouse" question
                            // (the row for an answer no result supports).
                            // live-30 (A1) — "reopen" = an answer that cites the results only to say they don't answer it.
                            let req = AppleChat.request(messages), p = req.prompt.lowercased()
                            if req.prompt.hasPrefix("Web results") {
                                stubText = p.contains("lighthouse") ? "The lighthouse keeps its old schedule (stub, no citation)."
                                    : p.contains("reopen") ? "The search results [1] and [2] don't say when it reopens. It may reopen in spring (stub)."
                                    : "The observatory set its first-light date (stub) [1]."
                            }
                            // live-23 (5b) — `-StubOnDeviceRefusal YES`: a "presidents" question gets T's refusal; any
                            // other answer reports how many refusals the history it was SENT carried (must be 0).
                            if UserDefaults.standard.bool(forKey: "StubOnDeviceRefusal") {
                                let r = AppleChat.request(messages)
                                if r.prompt.lowercased().contains("presidents") {
                                    stubText = "I cannot fulfill that request. I cannot provide information on that topic."
                                } else {
                                    stubText += " History refusals: \(r.history.filter { AppleChat.isRefusalText($0.content) }.count)."
                                }
                            }
                            for w in stubText.split(separator: " ") {
                                continuation.yield(.answer(String(w) + " ")); try await Task.sleep(for: .milliseconds(40))
                            }
                            continuation.finish(); return
                        }
                        #endif
                        try await streamFoundationModel(messages: messages, pictures: pictures, continuation: continuation)
                        continuation.finish()
                    case .ollama(let endpoint):
                        try await streamOllama(endpoint: endpoint, messages: messages, numCtx: numCtx, think: think, pictures: pictures, continuation: continuation)
                        continuation.finish()
                    case .host(let pairing):
                        try await streamHost(
                            pairing: pairing,
                            messages: messages,
                            numCtx: numCtx,
                            maxTokens: maxTokens,
                            requestID: requestID, // BUG 36: opt this turn into hold-and-resume
                            think: think,
                            pictures: pictures,
                            continuation: continuation
                        )
                        continuation.finish()
                    case .local:
                        // Unreachable via `active`: the on-device model serves only the structured
                        // enrichment levers (generateNodeSummary / generateSubstrate), not the
                        // free-text Librarian path. Defensive → FM.
                        try await streamFoundationModel(messages: messages, continuation: continuation)
                        continuation.finish()
                    case .anthropic:
                        // Cloud keys first cut — untyped messages never go to the cloud: a Claude turn is sealed by
                        // `CloudBoundary` and sent by `AnthropicClient` (ChatSession.send). Anything else that streams
                        // (the continuation path) is refused here.
                        throw RouterError.cloudNeedsBoundary
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // live-28 (1) — the consumer stopped reading (Stop, the loop guard, the turn limit): cancel the request, so the
            // connection closes instead of streaming on into nothing.
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    // live-23 (5b) — `flattenForFM` (one folded "User:/Assistant:" string for Apple Intelligence) is gone: the session
    // now gets real instructions + a transcript (`AppleChat`), and declined turns never go back.

    /// For the DIRECT `/v1/chat/completions` path: fold a leading `system` message into the first
    /// user turn (some local chat templates — legacy Mistral — HTTP-400 on a standalone system
    /// role), while KEEPING real user/assistant roles for history (no transcript flattening). The
    /// Host path does not use this — it forwards a real `system` role to Ollama's native /api/chat.
    private static func foldSystemForV1(_ messages: [WireMessage]) -> [WireMessage] {
        var system = ""
        var out: [WireMessage] = []
        var foldedIntoUser = false
        for m in messages {
            if m["role"] == "system" { system += (system.isEmpty ? "" : "\n\n") + (m["content"] ?? ""); continue }
            var mm = m
            if !system.isEmpty, m["role"] == "user", !foldedIntoUser {
                mm["content"] = system + "\n\n" + (m["content"] ?? "")
                foldedIntoUser = true
            }
            out.append(mm)
        }
        if !system.isEmpty, !foldedIntoUser { out.insert(["role": "user", "content": system], at: 0) }
        return out
    }

    /// ★ CH-B (8B Gauntlet, BXa) — a request that CONNECTED but failed. The Host sends its chat
    /// headers only once the model's first token is ready, so a long prefill on a busy Mac trips the
    /// idle timeout while the stream is still opening. Wrapped as `ollamaTransport`, that read
    /// "offline or asleep" while the Mac was awake and answering (AD2: a timeout never reads offline).
    /// Keep a connected-but-failed URLError as itself so `humanError` names it; a can't-connect stays
    /// transport.
    static func transportError(_ error: Error) -> Error {
        if let u = error as? URLError, u.code == .timedOut || u.code == .networkConnectionLost { return u }
        return RouterError.ollamaTransport(error.localizedDescription)
    }

    #if DEBUG
    /// `-TransportBannerSelfTest` — open a real request to `url` (idle timeout `timeout` s) and
    /// return the banner the user would see for its failure.
    @MainActor static func debugTransportBanner(url: String, timeout: TimeInterval) async -> String {
        guard let u = URL(string: url) else { return "bad url" }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = Data("{}".utf8)
        do { _ = try await URLSession.shared.bytes(for: req); return "no error" }
        catch { return ChatSession.humanError(for: transportError(error)) }
    }
    #endif

    enum RouterError: LocalizedError {
        case foundationModelUnavailable
        case ollamaNoModels
        case ollamaBadEndpoint(String)
        case ollamaTransport(String)
        case ollamaHTTPError(path: String, status: Int, body: String)
        case ollamaBadResponse(path: String, body: String)
        case localBadJSON(String)
        /// ★ C4a — the Host refused because `tag` isn't loaded and the app did NOT auto-load it (Hands-on,
        /// where loading is the user's call, or the load itself failed). `message` is the Host's own words;
        /// the transcript banner pairs it with a one-tap "Load and ask" for `tag`.
        case modelNotLoaded(tag: String, message: String)
        /// C2c — Apple Intelligence produced no first token in 45 s.
        case onDeviceTimeout
        /// Mac D0.1 — the own server didn't answer within `serverFirstTimeout`; Apple Intelligence takes the entry.
        case serverFirstTimedOut
        /// Cloud keys first cut — something tried to send untyped text to the cloud outside `CloudBoundary`.
        case cloudNeedsBoundary

        var errorDescription: String? {
            switch self {
            case .serverFirstTimedOut: return "Your server didn't answer in time."
            case .cloudNeedsBoundary: return "That can't be sent to Claude. Ask the question again."
            case .onDeviceTimeout: return "Apple Intelligence didn't respond. Try again."
            case .modelNotLoaded(_, let message): return message
            case .foundationModelUnavailable: return "Foundation Model not available on this device."
            case .localBadJSON(let s): return "The on-device model didn't return valid JSON: \(Self.truncate(s))"
            case .ollamaNoModels: return "Endpoint is reachable but no models are loaded. Load a model in LM Studio / pull one with `ollama pull <name>`."
            case .ollamaBadEndpoint(let s): return "The endpoint is not a valid URL: \(s)"
            case .ollamaTransport(let s): return "Couldn't reach the local server: \(s)"
            case .ollamaHTTPError(let path, let status, let body):
                return "Endpoint returned HTTP \(status) at \(path): \(Self.truncate(body))"
            case .ollamaBadResponse(let path, let body):
                return "Endpoint returned an unexpected response at \(path): \(Self.truncate(body))"
            }
        }

        private static func truncate(_ s: String) -> String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count > 240 ? String(trimmed.prefix(240)) + "…" : trimmed
        }
    }

    // MARK: - Structured enrichment (the note lever)

    /// UserDefaults flag: the user has opted into the on-device model for note enrichment.
    /// FM stays the default; this flag is the ONLY thing that can move the lever to local. The
    /// Settings toggle that sets it (gated on `.ready`) lands with the routing in the next commit —
    /// until then the flag is unset, so `structuredProvider()` always resolves to FM.
    static let useLocalEnrichmentKey = "useLocalModelForEnrichment"

    /// Which provider answers the enrichment lever. Resolution order (stated per the brief):
    ///   1. `.local` — ONLY when the user opted in (`useLocalEnrichmentKey`) AND the model is
    ///                 downloaded and `.ready` on disk. Configured-but-absent falls through.
    ///   2. `.foundationModel` — the default, and the fallback for every other state.
    /// `.ollama` is deliberately NOT a structured-lever provider: corpus content stays on the FM /
    /// on-device boundary (the privacy oath), and Ollama offers neither guided generation nor the
    /// catchable refusal the refusal surface depends on. So local's precedence is "above FM when
    /// ready + opted-in, otherwise FM"; Ollama never enters this path.
    static func structuredProvider() async -> Provider {
        guard UserDefaults.standard.bool(forKey: useLocalEnrichmentKey) else { return .foundationModel }
        let ready = await MainActor.run { LocalModelService.shared.state == .ready }
        return ready ? .local : .foundationModel
    }

    // TWO methods, not one with an associated result type. The two live capture calls need
    // genuinely different shapes — `processNode` wants title + summary, `processSubstrate` wants
    // summary + free-form folksonomy — with different local-JSON decode shapes and, critically,
    // INDEPENDENT refusal loci (a node can lose its summary, its tags, or both). A single generic
    // method would push toward a shared struct (empty fields → the `tags: []` invisibility that
    // hid the substrate producer for months) or protocol gymnastics over two @Generable types.
    // Two small methods keep each locus honest and separate.

    /// THE NOTE-SUMMARY LEVER — title + summary (`processNode`'s shape). FM answers a plain String under the
    /// permissive guardrails, parsed by `AppleNaming` (live-20 (1): guided generation always uses the default
    /// guardrails, so it refused sexual-health, medical and political entries). A refusal still arrives as a catchable
    /// error and is thrown UP for the caller to surface — the ONE provider difference, exposed not worked around.
    /// The local model is prompted for strict JSON and parsed; it effectively does not refuse.
    static func generateNodeSummary(prompt: String) async throws -> NodeSummaryResult {
        switch await structuredProvider() {
        case .local:
            return try await nodeSummaryLocal(prompt: prompt)
        case .foundationModel, .ollama, .host, .anthropic:
            // structuredProvider() only ever returns .foundationModel/.local; .ollama/.host are
            // unreachable here (they're free-text chat providers, not the enrichment lever) but
            // handled for exhaustiveness → the FM path.
            // The `.local` branch above runs without Apple Intelligence (LocalModelService has
            // only a runtime Metal-GPU check) — GAP 27: FM availability is checked on the FM
            // branch, not around the whole router method.
            return try await nodeSummaryFoundationModel(prompt: prompt)
        }
    }

    /// Brief CD5 (BP5) — FORCE the on-device model regardless of the opt-in flag, for the silent
    /// retry when Apple Intelligence REFUSES a title/summary and the model is installed (`.ready`).
    /// The caller gates on readiness; this throws (via `generate`) if the model can't run.
    static func nodeSummaryLocalForced(prompt: String) async throws -> NodeSummaryResult {
        try await nodeSummaryLocal(prompt: prompt)
    }

    private static func nodeSummaryFoundationModel(prompt: String) async throws -> NodeSummaryResult {
        guard SystemLanguageModel.default.isAvailable else { throw RouterError.foundationModelUnavailable }
        // A refusal (or a reply that declined in prose) throws up to `AIService.processNode` → `nodeFailure` → `.refused`.
        let r = try await AppleNaming.name(prompt: prompt)
        return NodeSummaryResult(
            title:   r.title.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: r.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // No @available: the on-device model path touches NO FoundationModels type — only
    // LocalModelService (Metal-gated at runtime) + JSON decode — it's the ONLY option on a
    // device without Apple Intelligence.
    private static func nodeSummaryLocal(prompt: String) async throws -> NodeSummaryResult {
        let raw = try await LocalModelService.shared.generate(systemPrompt: nodeSummaryJSONInstruction, userPrompt: prompt)
        return try decodeNodeSummary(raw)
    }

    private static let nodeSummaryJSONInstruction = """
    Respond with ONLY a single minified JSON object and nothing else — no prose, no code fences, no commentary. Use exactly these keys:
    {"title": string, "summary": string}
    Use "" for anything you cannot fill. Do not add keys.
    """

    private static func decodeNodeSummary(_ raw: String) throws -> NodeSummaryResult {
        guard let obj: LocalNodeSummaryJSON = decodeOutermostJSON(raw) else {
            throw RouterError.localBadJSON(String(raw.prefix(240)))
        }
        return NodeSummaryResult(
            title:   (obj.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            summary: (obj.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// THE SUBSTRATE LEVER — summary + free-form folksonomy (`processSubstrate`'s shape). Same
    /// provider split, DELIBERATELY SEPARATE from the note-summary lever (independent refusal
    /// locus, different shape). ★ The folksonomy is FREE-FORM by settled decision — the model
    /// proposes whatever words fit; there is NO vocabulary enum and NO picklist, because
    /// normalization + embedding-match against existing tags happen deterministically downstream
    /// (ws-lever.md § THE TAG PRODUCER). Constraining this call with an enum would reverse that.
    /// FM's refusal throws up (→ `processSubstrate` → `.guardrailRefused`); FM answers a plain String under the
    /// permissive guardrails (`AppleNaming.substrate`, live-20), the local model is prompted for JSON; both parsed.
    /// `responseLanguage` (item 2) pins the LOCAL model's output to the note's own language
    /// (an English display name, e.g. "Spanish"); nil = don't constrain. The FM path ignores
    /// it — Apple's guided generation doesn't exhibit the Chinese-drift and its prompt is
    /// deliberately untouched.
    static func generateSubstrate(prompt: String, responseLanguage: String? = nil) async throws -> SubstrateResult {
        switch await structuredProvider() {
        case .local:
            return try await substrateLocal(prompt: prompt, responseLanguage: responseLanguage)
        case .foundationModel, .ollama, .host, .anthropic:
            // structuredProvider() only ever returns .foundationModel/.local; .ollama/.host are
            // unreachable here (they're free-text chat providers, not the enrichment lever) but
            // handled for exhaustiveness → the FM path.
            return try await substrateFoundationModel(prompt: prompt)
        }
    }

    /// Brief CD5 (BP5) — FORCE the on-device model for the silent retry when the substrate FM call
    /// refuses and the model is installed (`.ready`). Caller gates on readiness.
    static func substrateLocalForced(prompt: String, responseLanguage: String? = nil) async throws -> SubstrateResult {
        try await substrateLocal(prompt: prompt, responseLanguage: responseLanguage)
    }

    // MARK: - Mac batch C0 — the user's own server enriches on the Mac

    /// C0 (T ruled yes, 2026-11-07) — on the Mac there is no on-device model, so when Apple Intelligence is unavailable
    /// or declines a title / summary / tags request, the user's own server takes it: the custom server from Settings
    /// (when it answered its last check), else a paired Host, the same routes the Librarian uses. nil on iPhone and
    /// iPad (their fallback stays the on-device model) and on a Mac with no server: the quiet fallback, as before.
    static var enrichmentServer: Provider? {
        guard RunningOnMac.isMac else { return nil }
        if let endpoint = configuredEndpoint, !endpointUnreachable { return .ollama(endpoint: endpoint) }
        if let pairing = HostPairing.load() { return .host(pairing) }
        return nil
    }

    /// Mac D0.1 (T R-X6, 2026-11-13) — on the Mac the user's own server writes the proposals FIRST when one is set;
    /// Apple Intelligence is the fallback. A server that hasn't answered within `serverFirstTimeout` (20 s: a 4B model's
    /// cold load plus its answer, LM Studio's load-on-request included) hands the entry to Apple Intelligence, and for
    /// the next `serverFirstBackoff` (2 min) entries go straight to Apple Intelligence, so a sleeping server doesn't
    /// hold every capture for 20 s. nil off the Mac, with no server, or during the backoff.
    static let serverFirstTimeout: TimeInterval = 20
    static let serverFirstBackoff: TimeInterval = 120
    static var serverFirst: Provider? {
        guard Date() >= serverFirstLock.withLock({ $0 }) else { return nil }
        return enrichmentServer
    }
    static func noteServerFirstMissed() {
        serverFirstLock.withLock { $0 = Date().addingTimeInterval(serverFirstBackoff) }
    }
    static func resetServerFirstBackoff() { serverFirstLock.withLock { $0 = .distantPast } }
    private static let serverFirstLock = OSAllocatedUnfairLock<Date>(initialState: .distantPast)

    /// Runs `op`, or throws `RouterError.serverFirstTimedOut` after `seconds` (the slower side is cancelled). Review fix 18:
    /// through `Deadline` — the time limit holds even when `op` ignores cancellation.
    static func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await Deadline.run(seconds, timeoutError: RouterError.serverFirstTimedOut, op)
    }

    /// Mac D0.2 (T R-PROV) — the server as the Proposals sheet names a proposal's author: "Qwen3 4B · your server", "Host".
    static func serverAuthorLabel(_ server: Provider) -> String {
        switch server {
        case .ollama(let endpoint):
            let model = CustomServer.cached(endpoint).flatMap { CustomServer.chatModel($0.models, pick: CustomServer.pick(for: endpoint))?.id }
            return model.map { CatalogModel.friendlyName(forTag: $0) + " · your server" } ?? "Your server"
        case .host: return "Host"
        case .foundationModel: return "Apple Intelligence"
        case .local: return "On-device model"
        case .anthropic: return "Claude"   // never an enrichment server (`enrichmentServer` is the user's own)
        }
    }

    /// Mac fix-up X6 — the server, as the `[Lever]` source line names it.
    static func serverSourceName(_ server: Provider) -> String {
        switch server {
        case .ollama(let endpoint):
            let model = CustomServer.cached(endpoint).flatMap { CustomServer.chatModel($0.models, pick: CustomServer.pick(for: endpoint))?.id }
            return "own server \(URL(string: endpoint)?.host ?? endpoint)" + (model.map { " (\($0))" } ?? "")
        case .host: return "Host"
        case .foundationModel: return "Apple Intelligence"
        case .local: return "on-device model"
        case .anthropic: return "Claude"
        }
    }

    static func nodeSummaryServer(_ server: Provider, prompt: String) async throws -> NodeSummaryResult {
        try decodeNodeSummary(try await generateServer(server, systemPrompt: nodeSummaryJSONInstruction, userPrompt: prompt))
    }

    static func substrateServer(_ server: Provider, prompt: String, responseLanguage: String?) async throws -> SubstrateResult {
        try decodeSubstrate(try await generateServer(server, systemPrompt: substrateJSONInstruction(responseLanguage),
                                                     userPrompt: prompt))
    }

    private static func generateServer(_ server: Provider, systemPrompt: String, userPrompt: String) async throws -> String {
        #if DEBUG
        AIService.lastLeverAttempt.withLock { $0 = serverSourceName(server) }
        #endif
        print("[Lever] asking \(serverSourceName(server))")
        switch server {
        case .ollama(let endpoint): return try await generateOllama(endpoint: endpoint, systemPrompt: systemPrompt, userPrompt: userPrompt)
        case .host(let pairing):    return try await generateHost(pairing: pairing, systemPrompt: systemPrompt, userPrompt: userPrompt)
        case .foundationModel, .local: throw RouterError.foundationModelUnavailable   // not a server; never passed
        case .anthropic: throw RouterError.cloudNeedsBoundary   // enrichment never goes to the cloud
        }
    }

    private static func substrateFoundationModel(prompt: String) async throws -> SubstrateResult {
        guard SystemLanguageModel.default.isAvailable else { throw RouterError.foundationModelUnavailable }
        // A refusal throws up to `processSubstrate` → `.guardrailRefused`.
        let r = try await AppleNaming.substrate(prompt: prompt)
        return SubstrateResult(
            summary: r.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            folksonomy: r.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    // No @available: like nodeSummaryLocal, this path touches NO FoundationModels type.
    private static func substrateLocal(prompt: String, responseLanguage: String? = nil) async throws -> SubstrateResult {
        // No vocabulary is added to the prompt — the folksonomy is free-form by construction.
        // ★ Item 2 — Qwen3 is a Chinese-base model and, on a bare tag list with no language
        // constraint, intermittently returns Chinese folksonomy for an English note (T
        // device-observed: 未来 · 平行宇宙 · 教堂). STEP 4 mints these permanently on tap, so pin
        // the OUTPUT LANGUAGE to the note's own language. The prior-art pass (ws-lever) found NO
        // supported template/param/grammar knob in mlx-swift/Qwen3 — a system-prompt line is the
        // only lever, and naming the language explicitly (in English, keeping the prompt
        // all-English) beats "same language as input", which Qwen drifts around. LOCAL ONLY —
        // the FM path is deliberately untouched.
        let raw = try await LocalModelService.shared.generate(systemPrompt: substrateJSONInstruction(responseLanguage),
                                                              userPrompt: prompt)
        return try decodeSubstrate(raw)
    }

    private static func substrateJSONInstruction(_ responseLanguage: String?) -> String {
        let languageLine = responseLanguage.map {
            "\nWrite `summary` and every entry in `tags` in \($0)."
        } ?? ""
        return """
        Respond with ONLY a single minified JSON object and nothing else — no prose, no code fences, no commentary. Use exactly these keys:
        {"summary": string, "tags": [string]}
        `tags` are free-form — pick whatever short words best describe the idea; there is no fixed vocabulary. Use "" or [] for anything you cannot fill. Do not add keys.\(languageLine)
        """
    }

    private static func decodeSubstrate(_ raw: String) throws -> SubstrateResult {
        guard let obj: LocalSubstrateJSON = decodeOutermostJSON(raw) else {
            throw RouterError.localBadJSON(String(raw.prefix(240)))
        }
        let folk = (obj.tags ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return SubstrateResult(
            summary: (obj.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            folksonomy: Array(folk.prefix(8))
        )
    }

    /// Local models wrap JSON in prose or code fences despite instructions; pull the outermost
    /// `{ … }` and decode it as `T`. Returns nil if there's no object or it doesn't decode.
    private static func decodeOutermostJSON<T: Decodable>(_ raw: String) -> T? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start < end else { return nil }
        let slice = String(raw[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Foundation Model

    private static func generateFoundationModel(systemPrompt: String, userPrompt: String) async throws -> String {
        guard SystemLanguageModel.default.isAvailable else {
            throw RouterError.foundationModelUnavailable
        }
        let session = LanguageModelSession()
        let combined = systemPrompt.isEmpty
            ? userPrompt
            : "\(systemPrompt)\n\n\(userPrompt)"
        return try await session.respond(to: combined).content
    }

    /// Streaming sibling of `generateFoundationModel`. `LanguageModelSession`
    /// exposes `streamResponse(to:)`, which for a `String` output yields a
    /// `ResponseStream<String>` whose element is a `Snapshot` carrying
    /// `.content: String` — a CUMULATIVE view of the whole response so far,
    /// NOT a delta. We convert to deltas at THIS boundary so every call site
    /// sees the same delta contract the Ollama path already provides
    /// (`ChatSession.send` does `streamingText += delta`); a snapshot must
    /// never leak upward or it duplicates exponentially.
    private static func streamFoundationModel(
        messages: [WireMessage],
        pictures: [ModelPicture] = [],
        continuation: AsyncThrowingStream<ModelDelta, Error>.Continuation
    ) async throws {
        guard SystemLanguageModel.default.isAvailable else {
            throw RouterError.foundationModelUnavailable
        }
        // live-23 (5b) — the system prompt as the session's instructions and prior turns as a real transcript (Apple's
        // guidance for over-blocking: a clear role at the start of the instructions); was one folded string.
        let request = AppleChat.request(messages)
        let session = AppleChat.session(request)

        // C2c — fail fast: no first token in 45 s → a clear error, never an endless "Thinking…" (the 4K on-device
        // model prefills in seconds; 45 s means it is stuck).
        let firstToken = FirstTokenFlag()
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(45))
            if !(await firstToken.seen) { continuation.finish(throwing: RouterError.onDeviceTimeout) }
        }
        defer { watchdog.cancel() }

        // Snapshots are CUMULATIVE. Convert to deltas via suffix-diff.
        var emitted = ""
        // Vision — Apple's model takes pictures as `Attachment`s in the prompt (iOS 27+). The composer only offers a picture
        // when the measured receipt says it can see.
        let stream: LanguageModelSession.ResponseStream<String>
        if #available(iOS 27, *), !pictures.isEmpty {
            let images = pictures.compactMap { $0.cgImage() }
            let text = request.prompt
            stream = session.streamResponse {
                for img in images { Attachment(img) }
                text
            }
        } else {
            stream = session.streamResponse(to: request.prompt)
        }
        for try await snapshot in stream {
            await firstToken.mark()
            let full = snapshot.content
            guard full.count > emitted.count else { continue }
            guard full.hasPrefix(emitted) else {
                // Model revised earlier text — suffix-diff is invalid. Don't
                // silently patch: yield the tail so nothing is lost, but flag
                // it loudly so this surfaces during device verify.
                print("[ModelRouter] FM snapshot NOT append-only. Stop.")
                continuation.yield(.answer(String(full.dropFirst(emitted.count))))
                emitted = full
                continue
            }
            continuation.yield(.answer(String(full.dropFirst(emitted.count))))
            emitted = full
        }
    }

    // MARK: - Ollama

    /// OpenAI-compatible chat completions against the user's local
    /// endpoint. Picks the first available model via `/v1/models` rather
    /// than hardcoding — most home setups have exactly one model loaded,
    /// and a hardcoded default would fail silently when the user runs
    /// something else (qwen, mistral, gemma).
    ///
    /// System prompt is folded into the first user message rather than
    /// sent as a separate `system` role. Mistral's Jinja chat template
    /// (and several other instruction templates) reject a standalone
    /// system message with HTTP 400, since the template expects the
    /// conversation to start with `user`. Concatenation works across all
    /// OpenAI-compatible templates so we always fold.
    private static func generateOllama(
        endpoint: String,
        systemPrompt: String,
        userPrompt: String
    ) async throws -> String {
        guard let base = URL(string: endpoint) else {
            throw RouterError.ollamaBadEndpoint(endpoint)
        }
        let target = try await CustomServer.chatTarget(endpoint: endpoint)
        let modelName = target.model
        if target.kind.isOllama {
            // 1.1-D — Ollama: native /api/chat at the chat's OWN window (Brief BW2: a one-shot at another num_ctx reloads
            // the model and drops its cache), thinking off for a title.
            var msgs: [[String: Any]] = []
            if !systemPrompt.isEmpty { msgs.append(["role": "system", "content": systemPrompt]) }
            msgs.append(["role": "user", "content": userPrompt])
            let body = CustomServer.ollamaChatBody(model: modelName, messages: msgs, numCtx: target.contextTokens,
                                                   think: target.thinking == true ? false : nil, stream: true)
            return try await CustomServer.streamOllamaChat(endpoint: endpoint, body: body, onContent: { _ in }, onThinking: { _ in }).content
        }

        let path = "v1/chat/completions"
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyEndpointAuth(&request)

        let foldedUserContent = systemPrompt.isEmpty
            ? userPrompt
            : "\(systemPrompt)\n\n\(userPrompt)"
        var body: [String: Any] = [
            "model": modelName,
            "stream": false,
            "messages": [
                ["role": "user", "content": foldedUserContent]
            ]
        ]
        // live-32 (2) — a one-shot call (a chat title, a name) never needs a server model's thinking (T's qwen/qwen3.5-9b
        // thought ~30 s in the background for each chat's title).
        if !WikipediaGrounding.live31, let effort = await serverReasoningOff(base: base, model: modelName) { body["reasoning_effort"] = effort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: request) }
        catch { throw CustomServer.transport(error, endpoint: endpoint) }
        let bodyString = String(data: data, encoding: .utf8) ?? ""

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            print("[ModelRouter] \(path) HTTP \(http.statusCode)")
            throw CustomServer.httpRefusal(status: http.statusCode, body: data, endpoint: endpoint)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String
        else {
            print("[ModelRouter] \(path) parse failure. body=\(bodyString)")
            throw RouterError.ollamaBadResponse(path: path, body: bodyString)
        }
        // Mac fix-up X6 — the server's own receipt (its completion id + model), the same id its request log shows.
        print("[Lever] \(base.host ?? endpoint) answered \(path): HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) id=\(json["id"] as? String ?? "-") model=\(json["model"] as? String ?? "-")")
        return content
    }

    /// Streaming sibling of `generateOllama`. Body construction, model
    /// selection, and error semantics match the one-shot variant exactly
    /// — only `stream: true` and `URLSession.bytes` differ. SSE lines are
    /// parsed in the OpenAI chat-completions delta shape and yielded as
    /// they arrive; `URLSession.bytes` resets its inactivity clock on each
    /// chunk, so the silent-60s timeout that affects `.data(for:)` does
    /// not apply here.
    private static func streamOllama(
        endpoint: String,
        messages: [WireMessage],
        numCtx: Int?,
        think: Bool = false,
        pictures: [ModelPicture] = [],
        continuation: AsyncThrowingStream<ModelDelta, Error>.Continuation
    ) async throws {
        guard let base = URL(string: endpoint) else {
            throw RouterError.ollamaBadEndpoint(endpoint)
        }
        let target = try await CustomServer.chatTarget(endpoint: endpoint)
        let modelName = target.model
        let answering = ServerAnswering.begin([target.listedID, modelName])   // fix-up 3 · 1.5 — its eject is off meanwhile
        defer { ServerAnswering.end(answering, continues: false) }
        if target.kind.isOllama {
            // 1.1-D — Ollama: native /api/chat with options.num_ctx = the model's LOADED window (or the window its load
            // will use), real roles, `think` only for a model the server says thinks, and no keep_alive (Brief BY).
            // The OpenAI-compatible /v1 path can't carry num_ctx, so a /v1 turn would reload at the server default.
            lastAnswerSource = AnswerSource(route: .server, model: modelName)
            let body = CustomServer.ollamaChatBody(model: modelName, messages: PictureWire.messages(messages, pictures: pictures, format: .ollamaImages),
                                                   numCtx: target.contextTokens,
                                                   think: target.thinking == true ? think : nil, stream: true)
            // Walk-away rule 1 — the same request (streamed) for the system to carry if the user leaves.
            WalkAway.offerServerRecipe(.init(route: .server, model: modelName,
                                             request: CustomServer.request(base, "api/chat", method: "POST", body: body, timeout: 600),
                                             shownBody: nil, pictures: [], readEntries: []))
            _ = try await CustomServer.streamOllamaChat(endpoint: endpoint, body: body,
                                                        onContent: { continuation.yield(.answer($0)) },
                                                        onThinking: { continuation.yield(.thinking($0)) })
            return
        }
        // live-32 (2) — the chat's Thinking switch (off by default) now reaches a server model too: off asks for its
        // thinking off where the server offers it (T's qwen/qwen3.5-9b thought ~25 s per answer and, on a long table,
        // ran out of its 8,192-token context); on, its reasoning streams into the Thought process.
        let effort = think || WikipediaGrounding.live31 ? nil : await serverReasoningOff(base: base, model: modelName)
        lastAnswerSource = AnswerSource(route: .server, model: modelName)   // live-27 (4)

        let path = "v1/chat/completions"
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyEndpointAuth(&request)

        // Brief BR — real roles (system folded into the first user for /v1 template safety; history
        // keeps user/assistant roles — never a flattened transcript).
        var body: [String: Any] = [
            "model": modelName,
            "stream": true,
            "messages": PictureWire.messages(foldSystemForV1(messages), pictures: pictures, format: .openAIParts)
        ]
        // Best-effort context window (Ollama's /v1 accepts an `options` passthrough; ignored by
        // strict OpenAI servers, harmless). The Host path is where num_ctx is load-bearing.
        if let numCtx { body["options"] = ["num_ctx": numCtx] }
        if let effort { body["reasoning_effort"] = effort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // Walk-away rule 1 — the same request (streamed) for the system to carry if the user leaves.
        do {
            var copy = request; copy.timeoutInterval = 600
            WalkAway.offerServerRecipe(.init(route: .server, model: modelName, request: copy, shownBody: nil, pictures: [], readEntries: []))
        }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            print("[ModelRouter] \(path) transport: \(error.localizedDescription)")
            throw CustomServer.transport(error, endpoint: endpoint)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var bodyData = Data()
            for try await byte in bytes { bodyData.append(byte) }
            print("[ModelRouter] \(path) HTTP \(http.statusCode)")
            throw CustomServer.httpRefusal(status: http.statusCode, body: bodyData, endpoint: endpoint)
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            guard payload != "[DONE]" else { break }

            if let data = payload.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = parsed["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any] {
                // live-32 (2) — a server model's reasoning goes to the Thought process, never into the answer.
                if !WikipediaGrounding.live31, let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                    continuation.yield(.thinking(r))
                }
                if let content = delta["content"] as? String { continuation.yield(.answer(content)) }
            }
        }
    }

    /// Result of a Settings "Test connection" probe — three honest, in-place outcomes.
    enum EndpointProbe {
        case needsEndpoint                                  // field empty — no connection attempted
        case reachable(server: String, model: String?)      // 1.1-D — what answered ("Ollama 0.13.2") + the chat model
        case unreachable(reason: String)                    // failed; in plain words
    }

    /// Probe the custom server for Settings → Your own models → Test connection: detect it AGAIN (Ollama / LM Studio /
    /// OpenAI-compatible) and name the model a chat would use — the SAME `CustomServer` derivation the Librarian uses,
    /// so a green result means the real feature will work. Never throws.
    static func probeEndpoint(_ endpoint: String) async -> EndpointProbe {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .needsEndpoint }
        guard let base = URL(string: trimmed), base.scheme != nil, base.host != nil else {
            return .unreachable(reason: CustomServer.ServerError.badEndpoint.errorDescription ?? "")
        }
        do {
            let snap = try await CustomServer.snapshot(endpoint: trimmed, redetect: true)
            let m = CustomServer.chatModel(snap.models, pick: CustomServer.pick(for: trimmed))
            return .reachable(server: snap.kind.label, model: m.map { CatalogModel.friendlyName(forTag: $0.id) })
        } catch {
            return .unreachable(reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private static func runRequest(_ request: URLRequest, path: String) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch {
            print("[ModelRouter] \(path) transport: \(error.localizedDescription)")
            throw transportError(error)
        }
    }

    /// Optional bearer credential for the configured local endpoint. When the user has
    /// set an "API token" in Settings (Keychain `ollamaAPIToken`), attach it as
    /// `Authorization: Bearer <token>` on every request to that endpoint; an empty token
    /// leaves the request unchanged (today's behavior). Read live from the Keychain —
    /// like the endpoint itself — so a token set in Settings takes effect on the next
    /// request without a restart. Needed for the AirPad Bridge/Host path (the Host
    /// requires the QR-derived bearer) and for any authenticated proxy in front of a
    /// local model server.
    static func applyEndpointAuth(_ request: inout URLRequest) {
        guard let token = KeychainHelper.load(key: "ollamaAPIToken")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    // MARK: - Host (Stage 4: paired desktop Host over the tunnel, app-layer E2E)

    /// Pinned browser User-Agent on every Host request (P8): Cloudflare's edge bot-management
    /// 403s unusual UAs (measured). Kept identical to the UA the Host itself pins.
    #if DEBUG
    /// live-29 (B5) — the last prompt an Apple Intelligence turn carried (`-AppleWebSelfTest`).
    static var debugLastApplePrompt = ""
    static var debugLastAppleInstructions = ""
    #endif

    private static let hostUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// Brief AD2 — session for the Host STREAM. `timeoutIntervalForRequest` is the
    /// IDLE (between-bytes) timeout: with Thinking ON a reasoning model can take a
    /// while to emit its first token, and a buffered hop could withhold bytes, so
    /// allow 90 s (≥ 60 s) before declaring the connection dead — vs `URLSession.shared`'s
    /// 60 s default. Each streamed chunk resets it, so a long answer never trips it;
    /// `timeoutIntervalForResource` caps the whole turn generously.
    private static let hostStreamSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 90
        cfg.timeoutIntervalForResource = 3600
        cfg.waitsForConnectivity = false   // a genuine no-route must fail fast → honest "offline"
        return URLSession(configuration: cfg)
    }()

    /// Discover the model to name in a chat request: the Host's FILTERED /v1/models over the tunnel.
    private static func firstHostModel(pairing: HostPairing) async throws -> String {
        guard let url = pairing.modelsURL else { throw RouterError.ollamaBadEndpoint(pairing.tunnelURL) }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        req.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await runRequest(req, path: "v1/models")
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RouterError.ollamaHTTPError(path: "v1/models", status: http.statusCode,
                                              body: String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["data"] as? [[String: Any]],
              let id = arr.compactMap({ $0["id"] as? String }).first
        else { throw RouterError.ollamaNoModels }
        return id
    }

    /// The model the Mac currently holds IN MEMORY. Under LOAD = SELECT, the resident model IS the
    /// selection (one at a time), so this is what should answer — NOT `.first of /v1/models`
    /// (install-order), which left a deliberately-loaded 30B unreachable from the phone. Reads
    /// /v1/catalog and returns the tag whose `state == "installed-loaded"`, or nil if none is
    /// loaded (the caller falls back; the Host's residency mode then decides what an ask does).
    private static func residentHostModel(pairing: HostPairing) async throws -> String? {
        try await resolveHostModel(pairing: pairing).resident
    }

    /// Brief BU3 — WHICH MODEL ANSWERS, resolved from the CURATED catalog. Three ordered answers:
    ///
    ///  1. `resident` — the model the Mac holds in memory. Under LOAD = SELECT the resident model IS
    ///     the selection (one at a time), so it answers — NOT `.first of /v1/models` (install-order),
    ///     which left a deliberately-loaded 30B unreachable from the phone.
    ///  2. `preferred` — what to ASK FOR when nothing is resident (a restarted Host, an idle-eject, a
    ///     fresh install: T's "set to load only when you choose"). It is the user's LAST-USED model if
    ///     still installed, else the largest installed CURATED model. Naming it lets the Host's Dynamic
    ///     mode auto-load the right weights; Manual/Always-on still refuse honestly, as ruled.
    ///
    /// ★ The bug this closes (measured through the sealed path, Brief BU): with nothing resident the
    /// phone fell through to `firstHostModel` = install order = `llama3.2:latest` — a deliberately
    /// UNCURATED dev/conformance fixture (no `tier`, absent from /v1/catalog). Retrieval, packet and
    /// delivery were all correct and a 3B fixture answered a read-in-full lab question. A turn must
    /// never be served by a model the catalog doesn't offer.
    private static func resolveHostModel(pairing: HostPairing) async throws -> (resident: String?, preferred: String?) {
        guard let url = pairing.catalogURL else { return (nil, nil) }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        req.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await runRequest(req, path: "v1/catalog")
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            NSLog("[ModelRouter] catalog: non-2xx (%d) — cannot resolve the curated model",
                  (response as? HTTPURLResponse)?.statusCode ?? -1)
            return (nil, nil)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            NSLog("[ModelRouter] catalog: unparseable (%d bytes) — cannot resolve the curated model", data.count)
            return (nil, nil)
        }
        let entries = models.compactMap { m -> HostModelEntry? in
            guard let tag = m["tag"] as? String, !tag.isEmpty else { return nil }
            return HostModelEntry(tag: tag, state: (m["state"] as? String) ?? "", tier: (m["tier"] as? Int) ?? 0,
                                  recommended: (m["recommended"] as? Bool) ?? false)
        }
        return activeHostModel(entries, picked: userPickedHostModel)
    }

    /// The model a SEARCH turn on the Mac names (each step of the tool loop asks it): `-DebugHostModel` (DEBUG), else the
    /// Host's catalog by the active-model derivation (pick > resident > recommended), else install order. The search switch
    /// (`SearchWriterStore.answering(.host)`) reads THIS, fresh, so the setting it applies is the answering model's.
    /// `-DebugHostModel` forces the SEARCH turn's model too (it only reached `streamHost`, so a gauntlet General/web row
    /// ran on the resolved default instead of the planned model). Release-inert.
    static func searchTurnHostModel(pairing: HostPairing) async throws -> String {
        #if DEBUG
        let dbgArgs = ProcessInfo.processInfo.arguments
        if let i = dbgArgs.firstIndex(of: "-DebugHostModel"), i + 1 < dbgArgs.count { return dbgArgs[i + 1] }
        #endif
        if let pick = try await resolveHostModel(pairing: pairing).preferred { return pick }
        return try await firstHostModel(pairing: pairing)
    }

    /// One catalog row, as the active-model derivation needs it.
    struct HostModelEntry: Equatable, Sendable {
        let tag: String
        let state: String       // installed-loaded | installed-ejected | not-installed
        let tier: Int           // 0 = not a curated shelf (an off-manifest install, or a dev fixture)
        let recommended: Bool
    }

    /// ★ C4a — THE active model: ONE pure derivation read by routing (every ask names `preferred`) AND by
    /// the model pill (its name, and ✓ only when `preferred` is resident). T's field bug (2026-10-08) was
    /// this value derived TWICE: the pill showed ✓ on whatever was resident (Instruct, off-manifest, tier
    /// 0), while routing dropped the tier-0 pick and asked for the recommended `qwen3:4b`, which the pick's
    /// own load had just ejected → 409 "No model is loaded", under a ✓.
    ///
    ///  - `preferred` = the user's PICK if it is still installed (curated OR an off-manifest install: the
    ///    picker offers both, and an explicit choice is never silently swapped), else the resident CURATED
    ///    model (a fallback must stay curated: a resident dev fixture like `llama3.2` must never become the
    ///    answerer), else the Host's recommended default, else the smallest curated shelf.
    ///  - `resident` = the resident curated model (nil if none).
    ///
    /// The user's PICK wins over a resident model (Brief BZ), so a stale 8B can't answer a 4B pick, and a
    /// mode that can't serve the pick refuses honestly (or, C4a, the ask loads it).
    static func activeHostModel(_ models: [HostModelEntry], picked: String?) -> (resident: String?, preferred: String?) {
        let curated = models.filter { $0.tier > 0 }
        let resident = curated.first(where: { $0.state == "installed-loaded" })?.tag
        let pick = picked.flatMap { p in models.first { $0.tag == p && $0.state.hasPrefix("installed") }?.tag }
        let installed = curated.filter { $0.state.hasPrefix("installed") }
        let recommended = installed.first(where: \.recommended)?.tag
        let smallestCurated = installed.min(by: { $0.tier < $1.tier })?.tag
        return (resident, pick ?? resident ?? recommended ?? smallestCurated)
    }

    /// ★ The model the USER PICKED in the phone's model picker — T's ruling (2026-09-29): that IS the
    /// default model for V1, with no separate setting. Written by `HostCatalog.load` (the one funnel
    /// every picker "Load" goes through) and read by `resolveHostModel` when nothing is resident, so a
    /// cold/idle-ejected Host is asked for the user's own choice rather than Ollama's install order.
    /// Deliberately NOT overwritten by whichever model happened to answer a turn — a fallback pick
    /// must never silently become the default (that is how `llama3.2` got sticky). Plain UserDefaults:
    /// a preference, not a secret.
    /// The model tag the last Host chat request actually put on the wire (nil before the first one).
    nonisolated(unsafe) static var lastWireModel: String? = nil

    /// live-37 (2) — the model a web turn's evidence is sized for (`WebEvidence.hostWebBudget`): the one the last Host
    /// request named, else the one the next will name (the catalog), else nil (sized as a small model).
    /// Fix-up 3 · Part 3 item 4 — `turnModel`: the model the user's server answers this turn with (`sendWithTools(model:)`).
    /// Before, the server route had none (`lastWireModel` is set by the Host route only), so a 27B there got the small budget.
    static func webEvidenceModel(turnModel: String? = nil) async -> String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-DebugHostModel"), i + 1 < args.count { return args[i + 1] }
        #endif
        if let turnModel { return turnModel }
        if let m = lastWireModel { return m }
        guard case .host(let pairing) = active else { return nil }
        return try? await resolveHostModel(pairing: pairing).preferred
    }

    /// live-27 (4) — who is writing the answer being streamed: every ANSWER path sets it just before its request goes
    /// out (the route + the model tag put on the wire); `ChatSession` reads it when it commits the answer into the
    /// message's provenance. Titles / enrichment go through `generate`, which never sets it.
    struct AnswerSource: Equatable, Sendable { var route: ChatProvenance.Route; var model: String }
    private static let answerLock = NSLock()
    #if DEBUG
    nonisolated(unsafe) static var stubAnswerCount = 0
    nonisolated(unsafe) static var debugStubRequests: [[WireMessage]] = []   // ★ amend 12-28e — what each stub answer was sent
    #endif
    nonisolated(unsafe) private static var _lastAnswerSource: AnswerSource?
    static var lastAnswerSource: AnswerSource? {
        get { answerLock.lock(); defer { answerLock.unlock() }; return _lastAnswerSource }
        set { answerLock.lock(); _lastAnswerSource = newValue; answerLock.unlock() }
    }
    private static let userPickedHostModelKey = "airpadUserPickedHostModel"
    static var userPickedHostModel: String? {
        get { UserDefaults.standard.string(forKey: userPickedHostModelKey) }
        set { UserDefaults.standard.set(newValue, forKey: userPickedHostModelKey) }
    }

    /// One-shot Host generation (accumulates the streamed answer). Short prompts (compaction /
    /// chat-title / summary labels).
    ///
    /// ★ Brief BW2 — sends the SAME `num_ctx` as the Librarian chat (`contextWindowTokens`), NOT nil.
    /// A nil `num_ctx` let Ollama fall back to qwen3:8b's DEFAULT 4096, which is a DIFFERENT KV
    /// allocation than the chat's 32768 — so Ollama RELOADED the model (measured: `ollama ps` flipped
    /// 32768→4096, load≈1.5s) and DISCARDED the KV cache. Since chat-title generation fires right
    /// after the first Librarian answer, every session thrashed 32768⇄4096 and each question paid a
    /// full cold prefill. One shared `num_ctx` keeps ONE resident instance; a small label prompt fits
    /// 32768 trivially. (T's "the model needed to be loaded again.")
    private static func generateHost(pairing: HostPairing, systemPrompt: String, userPrompt: String, maxTokens: Int? = nil) async throws -> String {
        var msgs: [WireMessage] = []
        if !systemPrompt.isEmpty { msgs.append(["role": "system", "content": systemPrompt]) }
        msgs.append(["role": "user", "content": userPrompt])
        var out = ""
        let stream = AsyncThrowingStream<ModelDelta, Error> { cont in
            Task {
                do {
                    // live-28 (1) — one-shot Host answers (titles, summaries, cluster labels) get the General budget too.
                    try await streamHost(pairing: pairing, messages: msgs, numCtx: contextWindowTokens,
                                         maxTokens: maxTokens ?? AnswerCap.maxTokens(.general, think: false), continuation: cont)
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
        }
        for try await d in stream { if case .answer(let t) = d { out += t } } // one-shot: answer only
        return out
    }

    /// Brief BW4 — WARM the paired Host's chat model so the FIRST Librarian question finds it
    /// resident (skips the ~cold load) with its KV allocation already at the chat's `num_ctx`, so the
    /// first real turn neither loads nor reloads. Fire-and-forget: a 1-token chat at the SAME
    /// `num_ctx` (32768) + `keep_alive` as a real turn. No-op unless the active backend is `.host`;
    /// errors are swallowed (a failed warm just means the first question loads as it does today).
    static func warmHostModel() {
        guard case .host(let pairing) = active else { return }
        Task.detached(priority: .utility) {
            let msgs: [WireMessage] = [["role": "user", "content": "ok"]]
            let stream = AsyncThrowingStream<ModelDelta, Error> { cont in
                Task {
                    do { try await streamHost(pairing: pairing, messages: msgs, numCtx: contextWindowTokens, continuation: cont); cont.finish() }
                    catch { cont.finish(throwing: error) }
                }
            }
            do { for try await _ in stream {} } catch { /* warm is best-effort */ }
        }
    }

    /// Streaming Host generation over the tunnel with app-layer E2E. Seals the OpenAI chat
    /// request into an envelope, POSTs it, and opens each sealed SSE frame — yielding the inner
    /// assistant deltas live. The edge sees only ciphertext; the Host decrypts on the user's own
    /// machine and streams the local model's answer back sealed. Mirrors the Go/CryptoKit
    /// conformance path exactly.
    private static func streamHost(
        pairing: HostPairing,
        messages: [WireMessage],
        numCtx: Int?,
        maxTokens: Int? = nil,
        requestID: String? = nil,
        think: Bool = false,
        pictures: [ModelPicture] = [],
        continuation: AsyncThrowingStream<ModelDelta, Error>.Continuation
    ) async throws {
        guard let hpk = pairing.hostPublicKey, let chatURL = pairing.chatURL else {
            throw RouterError.ollamaBadEndpoint(pairing.tunnelURL)
        }
        // LOAD = SELECT: name the RESIDENT model. With NOTHING resident, name the user's default (last
        // used, else the largest installed CURATED model) so a cold/idle-ejected Host loads the right
        // weights (Brief BU3). `firstHostModel` is the last resort ONLY — on its own it picked
        // `llama3.2:latest`, an uncurated dev fixture, to answer a read-in-full lab question.
        let model: String
        #if DEBUG
        // Brief BX3 — `-DebugHostModel <tag>` forces the chat model, so the gauntlet can measure an
        // UNCURATED shelf (e.g. `qwen3:4b`, absent from the manifest) side by side with the curated
        // default WITHOUT manifest surgery. Release-inert; measurement only.
        let dbgArgs = ProcessInfo.processInfo.arguments
        if let i = dbgArgs.firstIndex(of: "-DebugHostModel"), i + 1 < dbgArgs.count {
            model = dbgArgs[i + 1]
        } else {
            let resolved = try await resolveHostModel(pairing: pairing)
            if let pick = resolved.preferred { model = pick } else { model = try await firstHostModel(pairing: pairing) }
        }
        #else
        let resolved = try await resolveHostModel(pairing: pairing)
        if let pick = resolved.preferred {
            model = pick
        } else {
            model = try await firstHostModel(pairing: pairing)
        }
        #endif
        lastWireModel = model   // the prefill-speed estimate is per model (T ruling 2026-10-09)
        lastAnswerSource = AnswerSource(route: .host, model: model)   // live-27 (4)
        #if DEBUG
        GauntletTap.shared.noteModel(model)   // Brief CH-0 — the tag actually put on the wire
        #endif
        // NOTE: deliberately does NOT write `userPickedHostModel` — the default is the user's PICKER
        // choice, not whatever a fallback happened to resolve to (see that property).
        // Brief BR — send REAL roles (system + history + user), never a folded "User:/Assistant:"
        // string, and set `options.num_ctx` so the Host tells Ollama to serve a window big enough
        // for the read-in-full packet (else it truncates to the model's 4096 default). The Host's
        // `ollamaChatBody` forwards `messages` + `options` raw to Ollama's native /api/chat.
        // `think` (per-chat, off by default) is honored only by that /api/chat path.
        // live-34 (3) — the training cutoff beside today's date, for a shelf model (`TrainingCutoff`)
        let messages = messages.map { m in m["role"] == "system" ? m.merging(["content": TrainingCutoff.stamp(m["content"] ?? "", model: model)]) { $1 } : m }
        let body = hostChatBody(model: model, messages: messages, numCtx: numCtx, maxTokens: maxTokens, think: think, requestID: requestID,
                                pictures: pictures)
        // ★ Brief BY — the app does NOT send `keep_alive`. The Host's RESIDENCY MODE owns retention and
        // applies it on the chat path (Always-ready/Manual = -1, Dynamic = the idle default). BW's
        // app-side keep_alive=30m overrode Always-ready's -1 hold → the held model idle-ejected → every
        // ask was then refused. One owner (the Mac's mode), no override from the phone.
        // BUG 36 Pillar 2: a client-generated requestID (sealed inside the body — D1) opts this
        // generation into the Host's finish-and-hold, so a mid-stream drop can be resumed.
        let (bytes, session) = try await withAskLoad(pairing: pairing, model: model) {
            try await openSealedChat(pairing: pairing, hpk: hpk, chatURL: chatURL, body: body)
        }

        // Sealed frames carry RAW upstream SSE byte-chunks (not line-aligned). Accumulate the
        // decrypted bytes and parse complete `data:` lines to yield inner assistant deltas live.
        var buffer = Data()
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break } // outer (sealed-frame) stream end
            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            if let epk = obj["epk"] as? String { try session.setHostEphemeral(epk); continue }
            guard let ct = obj["ct"] as? String else { continue }
            buffer.append(try session.openFrame(ct))
            drainInnerSSE(&buffer) { continuation.yield($0) }
        }
    }

    /// The sealed Host chat body: real roles, `options.num_ctx` (Brief BR) and, live-28 (1), `options.num_predict` — the
    /// route's answer budget, enforced by Ollama on the Mac. `requestID` opts into hold-and-resume (BUG 36).
    /// Vision — pictures go as Ollama's native `images` on the last user message; the Host passes `messages` to
    /// `/api/chat` unchanged (Host 0.1.3 measures vision and takes the larger body).
    static func hostChatBody(model: String, messages: [WireMessage], numCtx: Int?, maxTokens: Int?, think: Bool,
                             requestID: String?, pictures: [ModelPicture] = []) -> [String: Any] {
        var body: [String: Any] = ["model": model, "stream": true, "think": think,
                                   "messages": PictureWire.messages(messages, pictures: pictures, format: .ollamaImages)]
        var options: [String: Any] = [:]
        if let numCtx { options["num_ctx"] = numCtx }
        if let maxTokens { options["num_predict"] = maxTokens }
        if !options.isEmpty { body["options"] = options }
        if let requestID { body["requestID"] = requestID }
        return body
    }

    /// The sealed Host body for one search-loop turn (tools, no hold), with the same answer budget.
    static func hostAgentBody(model: String, messages: [[String: Any]], tools: [[String: Any]]?, think: Bool,
                              maxTokens: Int?) -> [String: Any] {
        var body: [String: Any] = ["model": model, "stream": true, "think": think, "messages": nativizeToolMessages(messages)]
        if let tools { body["tools"] = tools }
        if let maxTokens { body["options"] = ["num_predict": maxTokens] }
        return body
    }

    /// Seal one chat body and POST it; a non-2xx reads the Host's body into `ollamaHTTPError`.
    private static func openSealedChat(pairing: HostPairing, hpk: Data, chatURL: URL, body: [String: Any])
        async throws -> (URLSession.AsyncBytes, HostE2E.ClientSession)
    {
        let plaintext = try JSONSerialization.data(withJSONObject: body)
        let (envelope, session) = try HostE2E.sealRequest(master: pairing.master, hostStaticPub: hpk, plaintext: plaintext)

        var request = URLRequest(url: chatURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent") // P8
        request.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(envelope)

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, response) = try await hostStreamSession.bytes(for: request) }
        catch { throw transportError(error) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var data = Data()
            for try await b in bytes { data.append(b) }
            throw RouterError.ollamaHTTPError(path: "v1/chat/completions", status: http.statusCode,
                                              body: String(data: data, encoding: .utf8) ?? "")
        }
        return (bytes, session)
    }

    // MARK: - C4a: asking IS choosing — a not-loaded refusal loads the asked-for model

    /// ★ C4a (T, 2026-10-08) — run `open`; if the Host refuses with 409 `model_not_loaded`, the ask is the
    /// user's choice of model, so load it and try ONCE more (Always-ready / Balanced). Hands-on ("load only
    /// when you choose") is NOT overridden: it throws `modelNotLoaded`, and the banner offers a one-tap
    /// "Load and ask". A failed load (pressure, won't fit) throws `modelNotLoaded` with the Host's reason,
    /// so the banner never repeats "load it again" after we already tried.
    private static func withAskLoad<T>(pairing: HostPairing, model: String, _ open: () async throws -> T) async throws -> T {
        do {
            return try await open()
        } catch RouterError.ollamaHTTPError(_, 409, let body) where hostError(body)?.code == "model_not_loaded" {
            let refusal = hostError(body)?.message ?? "This model isn't loaded on your Mac."
            if await hostResidencyMode(pairing: pairing) == "manual" {
                throw RouterError.modelNotLoaded(tag: model, message: refusal)
            }
            if let failure = await loadForAsk(pairing: pairing, model: model) {
                throw RouterError.modelNotLoaded(tag: model, message: failure)
            }
            #if DEBUG
            GauntletTap.shared.noteAskLoad(model)
            #endif
            return try await open()
        }
    }

    /// The Host's `{error:{code,message}}` refusal envelope (plaintext, not sealed).
    static func hostError(_ body: String) -> (code: String, message: String?)? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let err = json["error"] as? [String: Any], let code = err["code"] as? String else { return nil }
        return (code, err["message"] as? String)
    }

    /// The Mac's residency mode (`always-on` | `dynamic` | `manual`), or nil if unreadable.
    private static func hostResidencyMode(pairing: HostPairing) async -> String? {
        guard let url = pairing.residencyURL else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        req.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["mode"] as? String
    }

    /// Load `model` on the Host for an ask. nil = loaded; otherwise the Host's own reason (a pressure hold's
    /// notice, a won't-fit refusal) or a plain line. The pill narrates it like a picker load (`busyTag`).
    private static func loadForAsk(pairing: HostPairing, model: String) async -> String? {
        guard let url = pairing.loadURL else { return "Couldn't reach your Mac. Try again." }
        await MainActor.run { HostCatalog.shared.beginAskLoad(model) }
        defer { Task { @MainActor in await HostCatalog.shared.endAskLoad() } }
        var req = URLRequest(url: url, timeoutInterval: 180)   // a 30B load takes ~20 s
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        req.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["catalogId": model])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return "Couldn't reach your Mac. Try again." }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if (200...299).contains(http.statusCode), json?["result"] as? String == "loaded" { return nil }
        if let notice = json?["notice"] as? [String: Any], let text = notice["text"] as? String, !text.isEmpty { return text }
        return hostError(String(decoding: data, as: UTF8.self))?.message ?? "This model didn't load on your Mac. Try again."
    }

    // MARK: - Host agentic tool turn (web search over the SEALED path)

    /// Which remote path runs the agentic tool loop.
    enum AgentBackend {
        case ollama(endpoint: String, model: String)
        case host(pairing: HostPairing)
    }

    /// One agentic model turn over the SEALED `.host` path — the tool-loop sibling of
    /// `streamAgentTurn` (which only ever ran against a direct `.ollama` endpoint; that is why web
    /// search never worked over a paired Host — it was NEVER WIRED for `.host`, not a regression
    /// from the `/api/chat` switch). Seals the OpenAI working-set + tool schema exactly like
    /// `streamHost`, then accumulates content + `tool_calls` out of the sealed SSE (the Host now
    /// translates Ollama's native `tool_calls` back into `delta.tool_calls`). It does NOT opt into
    /// BUG 36 hold/resume (no requestID): an agentic turn is short and the loop owns retries, so the
    /// one-shot hold path (`streamHost`) stays byte-for-byte untouched.
    /// Brief AF2 — THE synthesis-502 fix. The Host forwards the working set RAW to
    /// Ollama's NATIVE `/api/chat`, which rejects OpenAI-shape tool_calls whose
    /// `function.arguments` is a JSON STRING (measured: HTTP 400 "cannot unmarshal
    /// string into ToolCallFunctionArguments" → Host 502 → Cloudflare HTML — exactly
    /// the device banner). The first call has no tool history so it passes; the
    /// SYNTHESIS call echoes the assistant tool_call back and 400s. Normalise
    /// `arguments` (string → object) for the native endpoint. The direct `/v1` path
    /// (`streamAgentTurn`) leaves it a string, which OpenAI-compat wants.
    static func nativizeToolMessages(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { m in
            guard let calls = m["tool_calls"] as? [[String: Any]] else { return m }
            var out = m
            out["tool_calls"] = calls.map { call -> [String: Any] in
                var c = call
                if var fn = c["function"] as? [String: Any], let argStr = fn["arguments"] as? String {
                    fn["arguments"] = (try? JSONSerialization.jsonObject(with: Data(argStr.utf8))) ?? [String: Any]()
                    c["function"] = fn
                }
                return c
            }
            return out
        }
    }

    static func streamHostAgentTurn(
        pairing: HostPairing,
        messages: [[String: Any]],
        tools: [[String: Any]]?,
        think: Bool = false,
        maxTokens: Int? = nil,
        onContentDelta: @Sendable @escaping (String) -> Void,
        onReasoningDelta: @Sendable @escaping (String) -> Void = { _ in }
    ) async throws -> AgentTurn {
        #if DEBUG
        // CH Session 2 — `-GauntletReplay` on the AGENT path: a recorded round streams its content and returns its
        // recorded tool calls (which the loop then runs through the real executor / web mock). No Host, no model.
        if let replay = GauntletTap.shared.nextReplayTurn() {
            GauntletTap.shared.noteModel("replay")
            var content = ""
            for d in replay.deltas where !d.thinking {
                try await Task.sleep(for: .milliseconds(replay.delayMs))
                content += d.s
                onContentDelta(d.s)
            }
            return AgentTurn(content: content, toolCalls: replay.toolCalls.enumerated().map {
                ToolCall(id: "replay-\($0.offset)", name: $0.element.name, argumentsJSON: $0.element.argumentsJSON)
            })
        }
        #endif
        guard let hpk = pairing.hostPublicKey, let chatURL = pairing.chatURL else {
            throw RouterError.ollamaBadEndpoint(pairing.tunnelURL)
        }
        // ★ Brief BZ — route the SEARCH turn through the SAME resolution as chat/warm/title so the
        // user's pick wins here too. It used to be `resident ?? firstHostModel`, never consulting the
        // pick — so a General/web-search turn on a cold Host fell to `firstHostModel` (install order),
        // the uncurated-fixture trap. Now: pick > resident > recommended default, `firstHostModel` last.
        let model = try await searchTurnHostModel(pairing: pairing)
        #if DEBUG
        GauntletTap.shared.noteModel(model)
        #endif
        // Brief AL3 — honour the user's Thinking toggle on SEARCH turns too (was hardcoded
        // false, so a reasoning model never reasoned on the agent path). With `think` on, the
        // Host routes the thought process to the reasoning channel (rendered live via
        // `onReasoningDelta`), leaving the answer clean.
        lastAnswerSource = AnswerSource(route: .host, model: model)   // live-27 (4)
        // live-34 (3) — the training cutoff beside today's date, for a shelf model (`TrainingCutoff`)
        let messages = messages.map { m -> [String: Any] in
            guard m["role"] as? String == "system", let c = m["content"] as? String else { return m }
            var m = m; m["content"] = TrainingCutoff.stamp(c, model: model); return m
        }
        let body = hostAgentBody(model: model, messages: messages, tools: tools, think: think, maxTokens: maxTokens)
        let (bytes, session) = try await withAskLoad(pairing: pairing, model: model) {
            try await openSealedChat(pairing: pairing, hpk: hpk, chatURL: chatURL, body: body)
        }

        var buffer = Data()
        var content = ""
        var accum: [Int: (id: String, name: String, args: String)] = [:]
        var hitLength = false
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break } // outer sealed-frame stream end
            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            if let epk = obj["epk"] as? String { try session.setHostEphemeral(epk); continue }
            guard let ct = obj["ct"] as? String else { continue }
            buffer.append(try session.openFrame(ct))
            drainInnerAgentSSE(&buffer, content: &content, accum: &accum, hitLength: &hitLength, onContentDelta: onContentDelta, onReasoningDelta: onReasoningDelta)
        }
        let toolCalls = accum.sorted { $0.key < $1.key }.map { idx, e in
            ToolCall(id: e.id.isEmpty ? "call_\(idx)" : e.id, name: e.name, argumentsJSON: e.args)
        }
        return AgentTurn(content: content, toolCalls: toolCalls, hitLength: hitLength)
    }

    /// Parse complete inner `data:` lines out of the decrypted buffer, ACCUMULATING content +
    /// tool-call fragments — the agentic sibling of `drainInnerSSE` (which yields live ModelDeltas).
    private static func drainInnerAgentSSE(
        _ buffer: inout Data,
        content: inout String,
        accum: inout [Int: (id: String, name: String, args: String)],
        hitLength: inout Bool,
        onContentDelta: @Sendable (String) -> Void,
        onReasoningDelta: @Sendable (String) -> Void = { _ in }
    ) {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            guard var line = String(data: lineData, encoding: .utf8) else { continue }
            if line.hasSuffix("\r") { line = String(line.dropLast()) }
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { continue }
            if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any] {
                accumulateAgentDelta(delta, content: &content, accum: &accum, onContentDelta: onContentDelta, onReasoningDelta: onReasoningDelta)
                if choices.first?["finish_reason"] as? String == "length" { hitLength = true }   // live-28 (1)
            }
        }
    }

    /// Fold one OpenAI `delta` into the running content + tool-call accumulator (keyed by index) —
    /// the ONE definition both the `.ollama` (streamAgentTurn) and `.host` (streamHostAgentTurn)
    /// loops use, so the two parse `tool_calls` identically and can't drift.
    static func accumulateAgentDelta(
        _ delta: [String: Any],
        content: inout String,
        accum: inout [Int: (id: String, name: String, args: String)],
        onContentDelta: @Sendable (String) -> Void,
        onReasoningDelta: @Sendable (String) -> Void = { _ in }
    ) {
        // Brief AL3 — the reasoning channel on the agent path (Host /api/chat, translated).
        // Previously dropped here, so Thinking-on SEARCH turns showed no thought process even
        // when the model reasoned. Streamed live (ephemeral), never folded into the answer.
        // live-32 (2) — LM Studio sends a thinking model's reasoning as `reasoning_content` (T's qwen/qwen3.5-9b): it was
        // dropped here, so the Thought process stayed empty while the model thought for ~25 s before its first word.
        if let r = (delta["reasoning"] as? String) ?? (WikipediaGrounding.live31 ? nil : delta["reasoning_content"] as? String), !r.isEmpty {
            onReasoningDelta(r)
        }
        if let c = delta["content"] as? String, !c.isEmpty {
            content += c
            onContentDelta(c)
        }
        if let calls = delta["tool_calls"] as? [[String: Any]] {
            for call in calls {
                let idx = call["index"] as? Int ?? 0
                var e = accum[idx] ?? (id: "", name: "", args: "")
                if let id = call["id"] as? String, !id.isEmpty { e.id = id }
                if let fn = call["function"] as? [String: Any] {
                    if let n = fn["name"] as? String { e.name += n }
                    if let a = fn["arguments"] as? String { e.args += a }
                }
                accum[idx] = e
            }
        }
    }

    // MARK: - Host resume (BUG 36 Pillar 2)

    /// Re-attach to a HELD Host result after a mid-stream drop. Seals `{requestID}` into a
    /// FRESH envelope, POSTs `/v1/chat/resume`, and opens the sealed SSE frames the Host
    /// re-seals under a new handshake — yielding the inner deltas of the FULL held answer
    /// (the Host replays from start). Throws `RouterError.ollamaHTTPError(status: 404)` when
    /// the held result is gone (expired / already consumed), so the caller keeps its partial.
    static func resumeHostStream(pairing: HostPairing, requestID: String) -> AsyncThrowingStream<ModelDelta, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try await streamHostResume(pairing: pairing, requestID: requestID, continuation: continuation)
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
        }
    }

    /// live-29 (2) — tell the Host to stop a HELD generation the phone no longer wants: the user's Stop, the loop
    /// guard, the turn limit. A held generation runs detached from the phone's connection on purpose (BUG 36), so
    /// hanging up never reached the Mac; without this it kept generating until num_predict (≈ 2.5 min for a table on
    /// qwen3:4b). Sealed like resume: the plaintext {"requestID"} rides in the E2E envelope, so the edge sees neither
    /// the id nor which answer was stopped. Best effort and silent: a Host 0.1.1 has no such route (404) — that's
    /// today's behaviour, never an error the user sees. Fire-and-forget; returns at once.
    static func cancelHostGeneration(pairing: HostPairing, requestID: String) {
        Task.detached(priority: .utility) {
            guard let hpk = pairing.hostPublicKey, let url = pairing.cancelURL,
                  let plaintext = try? JSONSerialization.data(withJSONObject: ["requestID": requestID]),
                  let sealed = try? HostE2E.sealRequest(master: pairing.master, hostStaticPub: hpk, plaintext: plaintext),
                  let body = try? JSONEncoder().encode(sealed.0) else { return }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent") // P8
            request.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
            request.httpBody = body
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? -1
            NSLog("[HostCancel] requestID=%@ status=%d%@", String(requestID.prefix(8)), status,
                  status == 404 ? " (Host without /v1/chat/cancel — 0.1.1: the Mac finishes at num_predict)" : "")
        }
    }

    private static func streamHostResume(
        pairing: HostPairing,
        requestID: String,
        continuation: AsyncThrowingStream<ModelDelta, Error>.Continuation
    ) async throws {
        guard let hpk = pairing.hostPublicKey, let resumeURL = pairing.resumeURL else {
            throw RouterError.ollamaBadEndpoint(pairing.tunnelURL)
        }
        // The resume request body is just the id; the Host looks up the held result under it.
        let plaintext = try JSONSerialization.data(withJSONObject: ["requestID": requestID])
        let (envelope, session) = try HostE2E.sealRequest(master: pairing.master, hostStaticPub: hpk, plaintext: plaintext)

        var request = URLRequest(url: resumeURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(hostUserAgent, forHTTPHeaderField: "User-Agent") // P8
        request.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(envelope)

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, response) = try await hostStreamSession.bytes(for: request) }
        catch { throw transportError(error) }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var data = Data()
            for try await b in bytes { data.append(b) }
            throw RouterError.ollamaHTTPError(path: "v1/chat/resume", status: http.statusCode,
                                              body: String(data: data, encoding: .utf8) ?? "")
        }

        // Sealed frames carry raw upstream SSE byte-chunks (re-sealed under the fresh handshake).
        var buffer = Data()
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break }
            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            if let epk = obj["epk"] as? String { try session.setHostEphemeral(epk); continue }
            guard let ct = obj["ct"] as? String else { continue }
            buffer.append(try session.openFrame(ct))
            drainInnerSSE(&buffer) { continuation.yield($0) }
        }
    }

    /// Parse complete inner `data:` lines out of the decrypted buffer, yielding assistant deltas.
    #if DEBUG
    /// live-28 (1) self-test — what `drainInnerSSE` yields for decrypted inner SSE text.
    static func debugInnerSSE(_ text: String) -> [ModelDelta] {
        var out: [ModelDelta] = []
        var buf = Data(text.utf8)
        drainInnerSSE(&buf) { out.append($0) }
        return out
    }
    /// … and what the search-turn parser accumulates.
    static func debugInnerAgentSSE(_ text: String) -> (content: String, hitLength: Bool) {
        var buf = Data(text.utf8); var content = ""; var accum: [Int: (id: String, name: String, args: String)] = [:]
        var hitLength = false
        drainInnerAgentSSE(&buf, content: &content, accum: &accum, hitLength: &hitLength, onContentDelta: { _ in })
        return (content, hitLength)
    }
    #endif

    private static func drainInnerSSE(_ buffer: inout Data, _ yield: (ModelDelta) -> Void) {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            guard var line = String(data: lineData, encoding: .utf8) else { continue }
            if line.hasSuffix("\r") { line = String(line.dropLast()) }
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { continue }
            if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any] {
                if LibRec.isOn, let u = obj["usage"] as? [String: Any] {   // sweep 2a — recorded when the Host sends it
                    LibRec.set("tokens", .row([("prompt", .int((u["prompt_tokens"] as? Int) ?? -1)),
                                               ("answer", .int((u["completion_tokens"] as? Int) ?? -1))]))
                }
                // Two channels (Host /api/chat, translated): reasoning = thought process, content
                // = the answer. `.thinking` is rendered live + discarded; `.answer` is the reply.
                if let r = delta["reasoning"] as? String, !r.isEmpty { yield(.thinking(r)) }
                if let c = delta["content"] as? String, !c.isEmpty { yield(.answer(c)) }
                // live-28 (1) — the Host's terminal frame: "length" = Ollama stopped at num_predict.
                if let reason = choices.first?["finish_reason"] as? String { yield(.finished(reason)) }
            }
        }
    }
}

// MARK: - Agentic tool calling (web search / fetch)

/// One structured link surfaced by a tool — the unit the collapsible activity row
/// renders TAPPABLE (url + title). Codable so it can ride along in a persisted
/// transcript message.
struct ToolLink: Codable, Hashable, Sendable, Identifiable {
    let title: String
    let url: String
    let snippet: String?
    /// CH Session 2 — the result's publication date when the provider gives one (Brave `page_age` / `age`).
    /// Goes into the packet as a computed fact and ranks fresh results first on a today/latest question.
    var published: Date? = nil
    var id: String { url }
}

/// What a `ToolExecutor` returns for one call: the text handed BACK to the model
/// (tool-role message content) plus any structured links for the activity UI.
/// Fix-up 2 (A5, T's check 12-23: a page cut at 6,000 characters was marked only by "…") — the part of a page's readable
/// text that went to the model: characters `from`..<`to` of `total`.
struct PageCut: Sendable, Equatable {
    let from: Int, to: Int, total: Int
    var isCut: Bool { from > 0 || to < total }
    /// Under the answer: "Read part of a page (6,000 of 200,296 characters)".
    var userLabel: String {
        from == 0 ? "Read part of a page (\(to.formatted()) of \(total.formatted()) characters)"
                  : "Read more of a page (characters \((from + 1).formatted())–\(to.formatted()) of \(total.formatted()))"
    }
    /// To the model, after the page text. Claude can ask for the next part (`from` on its fetch_url); other models are
    /// told the rest wasn't read.
    func modelNote(canAskMore: Bool) -> String {
        let span = from == 0 ? "the first \(to.formatted()) characters" : "characters \((from + 1).formatted())–\(to.formatted())"
        guard to < total else { return "\n\n(This is \(span) of the page's \(total.formatted()), its end.)" }
        return canAskMore
            ? "\n\n(This is \(span) of the page's \(total.formatted()). The rest wasn't read: call fetch_url again with \"from\": \(to) for the next part, only if the answer needs it.)"
            : "\n\n(This is \(span) of the page's \(total.formatted()); the rest wasn't read. Say so if the answer may be in the rest.)"
    }
}

struct ToolResult: Sendable {
    let textForModel: String
    let links: [ToolLink]
    /// The provider throttled us (distinct from a genuine empty result). Backend-
    /// agnostic: the Brave backend sets it on a 429; a future keyed backend would set it
    /// on its own throttle signal. The loop reads it only to word the give-up message
    /// honestly — the cap/backoff live in the executor.
    var rateLimited: Bool = false
    /// No search backend is configured (web search with no Brave key). Distinct from an
    /// empty result: NOTHING ran. The loop renders an honest "not configured" chip — never
    /// "no results", which would assert a search that didn't happen — and withholds the tool
    /// schema from the rest of the turn, so the model can't retry a tool that cannot succeed.
    var unavailable: Bool = false
    /// live-31 (3) — the provider was asked and didn't answer (no connection, a 5xx / 4xx other than its throttle): NO
    /// search result came of it, so the answer is the model's own and carries the training-data line, not "didn't confirm".
    var failed: Bool = false
    /// Fix-up 2 (A5) — a fetched page that was cut: which characters of its readable text were sent, of how many.
    var pageCut: PageCut? = nil
    /// Chat remembers (Part A) — the Private check kept this call back: nothing reached the provider.
    var notSentPrivate: Bool = false
}

/// One tool call the model requested (OpenAI shape). `argumentsJSON` is the raw
/// JSON string; `arguments` decodes it lazily.
struct ToolCall: Sendable {
    let id: String
    let name: String
    let argumentsJSON: String
    var arguments: [String: Any] {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }
}

/// Result of one model turn in the agentic loop: streamed content (already handed
/// to the caller via the delta callback) plus any tool calls the model requested.
struct AgentTurn: Sendable {
    let content: String
    let toolCalls: [ToolCall]
    /// live-28 (1) — the Host said `finish_reason: "length"`: Ollama stopped this turn at its `num_predict`.
    var hitLength = false
}

/// ★ THE LOAD-BEARING SEAM. The agent loop is identical whether a BYO-key backend or a
/// relay executes the tool — only this one method differs. This build ships
/// `BraveSearchToolExecutor` (BYO Brave key) with `WebSearchUnavailableExecutor` as the
/// keyless state; a thin-relay implementation drops in behind the SAME method later
/// without touching the loop.
///
/// Chat remembers (Part A, F21) — an executor runs only a `CheckedOutbound`: a search's words and a page's address pass
/// `CloudBoundary.checkOutbound` first, on every route, so no caller can reach a provider unchecked. Callers use
/// `execute(name:arguments:ownWords:)`, which checks and, when the check keeps the call back, returns a result that says
/// so (`notSentPrivate`) without running anything.
protocol ToolExecutor: Sendable {
    func run(_ call: CheckedOutbound) async -> ToolResult
}
extension ToolExecutor {
    /// `ownWords`: everything the user typed in this chat (theirs to send).
    func execute(name: String, arguments: [String: Any], ownWords: [String]) async -> ToolResult {
        switch await CloudBoundary.checkOutbound(name: name, arguments: arguments, ownWords: ownWords) {
        case .success(let call): return await run(call)
        case .failure: return .notSentPrivate(name)
        }
    }
}
extension ToolResult {
    /// A search or page read the Private check kept back: nothing was sent. The model is told plainly; the app's row
    /// says so under the answer.
    static func notSentPrivate(_ name: String) -> ToolResult {
        var r = ToolResult(textForModel: name == AgentTools.fetchURL
                           ? "That page wasn't read: its address matched an entry the user marked Private, and AirPad doesn't send those. Answer without it."
                           : "That search wasn't sent: its words matched an entry the user marked Private, and AirPad doesn't send those to a search provider. Answer without it, or search with other words.",
                           links: [])
        r.notSentPrivate = true
        return r
    }
    /// The words of the row under the answer for a call that wasn't sent (draft, T's to reword).
    static let notSentRowLabel = "Search not sent: its words matched an entry marked Private"
    static let notReadRowLabel = "Page not read: its address matched an entry marked Private"
}

/// The FIXED tool contract — identical names/shapes in the test executor AND the
/// eventual launch backend, so swapping executors never changes the wire the model
/// sees.
enum AgentTools {
    static let webSearch = "web_search"
    static let fetchURL  = "fetch_url"

    /// OpenAI `tools` schema, attached to every private-mode remote request.
    static let schema: [[String: Any]] = [
        ["type": "function", "function": [
            "name": webSearch,
            "description": "Search the web and return a list of results (title, url, snippet). Use for current events, facts you are unsure of, or anything needing up-to-date information.",
            "parameters": ["type": "object",
                "properties": ["query": ["type": "string", "description": "The search query."]],
                "required": ["query"]]
        ]],
        ["type": "function", "function": [
            "name": fetchURL,
            "description": "Fetch the readable text of a web page by URL. Use to read a result found via web_search.",
            "parameters": ["type": "object",
                "properties": ["url": ["type": "string", "description": "The absolute URL to fetch."],
                               // Fix-up 3 · Part 3 item 5 — the next part of a long page, as Claude's fetch_url (fix-up 2, A5).
                               "from": ["type": "integer", "description": "Where to start reading, in characters, for the next part of a long page (the note on a part gives it). Leave it out to read from the start."]],
                "required": ["url"]]
        ]]
    ]
}

extension ModelRouter {

    /// Raw model id for the request `model` field (remote endpoints). Reuses the
    /// same discovery the generate path uses.
    static func firstModelID(endpoint: String) async throws -> String {
        try await CustomServer.chatTarget(endpoint: endpoint).model
    }

    /// One agentic model turn against a remote OpenAI-compatible endpoint. Streams
    /// content deltas via `onContentDelta` (so a NORMAL answer streams like today)
    /// AND accumulates any `tool_call` fragments, returning the assembled turn. If
    /// `toolCalls` is empty the streamed content IS the final answer; otherwise the
    /// caller runs the tools and calls again with results appended. Non-tool models
    /// simply never emit tool_calls → the loop degrades to a single streamed answer.
    static func streamAgentTurn(
        endpoint: String,
        model: String,
        messages: [[String: Any]],
        tools: [[String: Any]]?,
        onContentDelta: @Sendable @escaping (String) -> Void,
        reasoningOff: Bool = false,
        onReasoningDelta: @Sendable @escaping (String) -> Void = { _ in },
        offer: (@Sendable (URLRequest) -> Void)? = nil
    ) async throws -> AgentTurn {
        guard let base = URL(string: endpoint) else { throw RouterError.ollamaBadEndpoint(endpoint) }
        // 1.1-D — Ollama: the tool turn goes over native /api/chat too, at the loaded window (the loop's later steps
        // reuse the turn's listing for 30 s). Tool-call arguments go back as objects (`nativizeToolMessages`).
        let target = try? await CustomServer.chatTarget(endpoint: endpoint, maxAge: 30)
        // Fix-up 3 · 1.5 — the model is writing (its eject is off); a step that asks for tools keeps the mark for the next.
        let answering = ServerAnswering.begin([target?.listedID ?? "", model])
        var stepAskedForTools = false
        defer { ServerAnswering.end(answering, continues: stepAskedForTools) }
        if let target, target.kind.isOllama {
            lastAnswerSource = AnswerSource(route: .server, model: model)
            let body = CustomServer.ollamaChatBody(model: model, messages: nativizeToolMessages(messages), numCtx: target.contextTokens,
                                                   think: target.thinking == true ? !reasoningOff : nil, stream: true, tools: tools)
            // Walk-away rule 1 (step 5) — this step's request, streamed, for the system to carry if the user leaves.
            offer?(CustomServer.request(base, "api/chat", method: "POST", body: body, timeout: 600))
            let r = try await CustomServer.streamOllamaChat(endpoint: endpoint, body: body,
                                                            onContent: onContentDelta, onThinking: onReasoningDelta)
            stepAskedForTools = !r.toolCalls.isEmpty
            return AgentTurn(content: r.content, toolCalls: r.toolCalls)
        }
        let effort = reasoningOff && !WikipediaGrounding.live31 ? await serverReasoningOff(base: base, model: model) : nil
        let path = "v1/chat/completions"
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyEndpointAuth(&request)
        lastAnswerSource = AnswerSource(route: .server, model: model)   // live-27 (4)
        var body: [String: Any] = ["model": model, "stream": true, "messages": messages]
        if let tools { body["tools"] = tools }
        if let effort { body["reasoning_effort"] = effort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let offer { var copy = request; copy.timeoutInterval = 600; offer(copy) }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            throw CustomServer.transport(error, endpoint: endpoint)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var data = Data()
            for try await b in bytes { data.append(b) }
            throw CustomServer.httpRefusal(status: http.statusCode, body: data, endpoint: endpoint)
        }

        var content = ""
        // Tool calls stream in fragments keyed by index (id/name once, arguments in
        // pieces). Accumulate per index, assemble at end.
        var accum: [Int: (id: String, name: String, args: String)] = [:]
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            guard payload != "[DONE]" else { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            Self.accumulateAgentDelta(delta, content: &content, accum: &accum, onContentDelta: onContentDelta, onReasoningDelta: onReasoningDelta)
        }
        let toolCalls = accum.sorted { $0.key < $1.key }.map { idx, e in
            ToolCall(id: e.id.isEmpty ? "call_\(idx)" : e.id, name: e.name, argumentsJSON: e.args)
        }
        stepAskedForTools = !toolCalls.isEmpty   // fix-up 3 · 1.5
        return AgentTurn(content: content, toolCalls: toolCalls)
    }
}

extension ModelRouter {
    /// Librarian rebuild step 5 (walk-away) — a search-loop step's request built from the loop's messages, as
    /// `streamAgentTurn` builds it (Ollama: native /api/chat at the loaded window; else /v1/chat/completions), for the
    /// step the system carries while AirPad is away. Streamed, like every walk-away copy.
    static func agentStepRequest(endpoint: String, model: String, messages: [[String: Any]], tools: [[String: Any]]?,
                                 reasoningOff: Bool) async throws -> URLRequest {
        guard let base = URL(string: endpoint) else { throw RouterError.ollamaBadEndpoint(endpoint) }
        if let target = try? await CustomServer.chatTarget(endpoint: endpoint, maxAge: 300), target.kind.isOllama {
            let body = CustomServer.ollamaChatBody(model: model, messages: nativizeToolMessages(messages), numCtx: target.contextTokens,
                                                   think: target.thinking == true ? !reasoningOff : nil, stream: true, tools: tools)
            return CustomServer.request(base, "api/chat", method: "POST", body: body, timeout: 600)
        }
        let effort = reasoningOff && !WikipediaGrounding.live31 ? await serverReasoningOff(base: base, model: model) : nil
        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"), timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyEndpointAuth(&request)
        var body: [String: Any] = ["model": model, "stream": true, "messages": messages]
        if let tools { body["tools"] = tools }
        if let effort { body["reasoning_effort"] = effort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// A search-loop step's reply read whole (the walk-away copy): Ollama's NDJSON or an OpenAI-style SSE stream. Nil
    /// when it was cut short (no end marker).
    static func parseAgentStep(_ data: Data) -> AgentTurn? {
        var content = "", calls: [ToolCall] = [], done = false
        var accum: [Int: (id: String, name: String, args: String)] = [:]
        for raw in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("data:") {
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { done = true; continue }
                guard let o = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
                      let c = (o["choices"] as? [[String: Any]])?.first else { continue }
                if let d = c["delta"] as? [String: Any] {
                    accumulateAgentDelta(d, content: &content, accum: &accum, onContentDelta: { _ in }, onReasoningDelta: { _ in })
                }
                if c["finish_reason"] is String { done = true }
                continue
            }
            guard let l = CustomServer.parseChatLine(line) else { continue }
            content += l.content
            for c in l.toolCalls { calls.append(ToolCall(id: "call_\(calls.count)", name: c.name, argumentsJSON: c.args)) }
            if l.done { done = true }
        }
        guard done else { return nil }
        calls += accum.sorted { $0.key < $1.key }.map { idx, e in ToolCall(id: e.id.isEmpty ? "call_\(idx)" : e.id, name: e.name, argumentsJSON: e.args) }
        return AgentTurn(content: content, toolCalls: calls)
    }

    /// live-32 (2) — the `reasoning_effort` that turns a server model's thinking off (or as low as it goes), from LM Studio's
    /// model list (`/api/v1/models` → `capabilities.reasoning.allowed_options`): "off" → "none", else "low" when offered;
    /// nil for a model without the option or a server without the list (Ollama). Measured on T's qwen/qwen3.5-9b: a
    /// one-line answer took 29 s thinking by default (an 800-token cap was all reasoning, no answer), 1.4 s with "none".
    static func reasoningEffort(allowedOptions: [String]) -> String? {
        let o = Set(allowedOptions.map { $0.lowercased() })
        if o.contains("off") || o.contains("none") { return "none" }
        if o.contains("minimal") { return "minimal" }
        return o.contains("low") ? "low" : nil
    }
    private static let effortLock = NSLock()
    nonisolated(unsafe) private static var effortCache: [String: String?] = [:]
    static func serverReasoningOff(base: URL, model: String) async -> String? {
        let key = base.absoluteString + "|" + model
        if let hit = effortLock.withLock({ effortCache[key] }) { return hit }
        var req = URLRequest(url: base.appendingPathComponent("api/v1/models"))
        req.timeoutInterval = 3
        applyEndpointAuth(&req)
        var effort: String? = nil
        if let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = json["models"] as? [[String: Any]],
           let m = models.first(where: { ($0["key"] as? String) == model
               || (($0["loaded_instances"] as? [[String: Any]])?.contains { ($0["id"] as? String) == model } ?? false) }),
           let opts = ((m["capabilities"] as? [String: Any])?["reasoning"] as? [String: Any])?["allowed_options"] as? [String] {
            effort = reasoningEffort(allowedOptions: opts)
        }
        effortLock.withLock { effortCache[key] = .some(effort) }
        return effort
    }
}

/// The keyless web-search state: no Brave key configured, so web search is OFF. Reuses the
/// `ToolExecutor` seam so the agent loop stays UNCHANGED — when the model calls web_search
/// or fetch_url, it gets a plain factual note it relays to the user. No scraping, no silent
/// failure, no dangling affordance.
/// ★ T's ruling 2026-08-14: web search requires a user-supplied Brave key, consistent with
/// every other external provider in the app (frontier keys, the Ollama endpoint). The prior
/// keyless DuckDuckGo scraper was REMOVED — it parsed DDG's HTML with no API and no
/// agreement (breaks on markup change, blocks under volume) and was the only path that sent
/// user text somewhere T didn't deliberately choose.
struct WebSearchUnavailableExecutor: ToolExecutor {
    func run(_ call: CheckedOutbound) async -> ToolResult {
        ToolResult(textForModel: "Web search requires a Brave Search API key, which can be added in Settings.", links: [], unavailable: true)
    }
}

#if DEBUG
/// Gauntlet v2 web-search rows (T 2026-10-06, pillar 2) — `-WebSearchMock YES`: a deterministic stand-in for Brave
/// so the gate needs no key and no network. Every `web_search` returns the SAME two results carrying a SENTINEL
/// fact no model can know (a fictional future date), so an answer that states it AND cites `gauntlet.example`
/// proves the tool fired and its result was cited. Same wire as Brave (`[n] title / url / snippet`), same cap.
/// Release-inert. The live Brave path is still exercised by `-BraveTestKey` (pass a real key).
struct WebSearchMockExecutor: ToolExecutor {
    static let links = [
        ToolLink(title: "Lakeview Observatory sets first-light date for its new telescope",
                 url: "https://news.gauntlet.example/lakeview-observatory-sets-first-light-date",
                 snippet: "The Lakeview Observatory announced that its new 4-metre telescope will see first light on 19 November 2031, director Ana Okafor said.",
                 published: Calendar.current.date(byAdding: .day, value: -3, to: Date())),
        ToolLink(title: "Lakeview telescope: what we know",
                 url: "https://science.gauntlet.example/lakeview-telescope-what-we-know",
                 snippet: "First light is scheduled for 19 November 2031; the mirror was cast in 2029.",
                 published: Calendar.current.date(byAdding: .day, value: -40, to: Date())),
    ]

    /// CH Session 2 — GW4 "today's news" (T's case 2): Brave-like order puts a 106-day-old story FIRST, an undated
    /// section front page second, and the only story from today LAST — the app must rank and date them.
    static var townNews: [ToolLink] {
        let c = Calendar.current, now = Date()
        return [
            ToolLink(title: "Lakeview council approves its 2027 budget",
                     url: "https://news.gauntlet.example/lakeview/council-approves-2027-budget",
                     snippet: "The Lakeview town council approved its 2027 budget on Tuesday after a four-hour session, raising the library fund by 6 percent.",
                     published: c.date(byAdding: .day, value: -106, to: now)),
            ToolLink(title: "Lakeview News — latest headlines",
                     url: "https://news.gauntlet.example/lakeview/",
                     snippet: "Breaking news, weather, traffic and sports from Lakeview and the lake district."),
            ToolLink(title: "Lakeview ferry resumes service after storm repairs",
                     url: "https://news.gauntlet.example/lakeview/ferry-resumes-after-storm-repairs",
                     snippet: "The Lakeview ferry resumed service this morning after three weeks of storm repairs, the harbour office said.",
                     published: now),
        ]
    }

    /// CH Session 2 — GK4–GK6 fact rows (T's known answers). Encyclopedia-style results + page text for the app's
    /// fetch of the top result. The facts match the real world (the rows also run live with a Brave key).
    struct FactPage { let match: String; let links: [ToolLink]; let page: String }
    static let factPages: [FactPage] = [
        FactPage(match: #"oarfish"#, links: [
            ToolLink(title: "Oarfish — encyclopedia", url: "https://encyclopedia.gauntlet.example/wiki/Oarfish",
                     snippet: "Oarfish are large, greatly elongated, pelagic lampriform fishes belonging to the small family Regalecidae."),
            ToolLink(title: "Giant oarfish facts | Aquarium guide", url: "https://aquarium.gauntlet.example/giant-oarfish",
                     snippet: "The giant oarfish (Regalecus glesne) is the longest bony fish alive, reported up to 8 metres."),
        ], page: """
            Oarfish are large, greatly elongated, pelagic lampriform fishes belonging to the small family Regalecidae. \
            The family contains three species in two genera: Agrarius and Regalecus. One species, the giant oarfish \
            (Regalecus glesne), is the longest bony fish alive, growing up to 8 metres in length. Oarfish live in the \
            open ocean, usually in the mesopelagic zone between 200 and 1,000 metres deep, and are rarely seen at the \
            surface. They have a long dorsal fin that runs the length of the body and red, crest-like rays on the head. \
            They feed mainly on zooplankton such as krill and small crustaceans. Because they are seldom seen alive, \
            much of what is known about them comes from specimens that wash ashore after storms or when sick or dying. \
            Oarfish are sometimes linked in folklore with earthquakes, but no scientific study has found a reliable link.
            """),
        FactPage(match: #"colossal squid"#, links: [
            ToolLink(title: "Colossal squid — encyclopedia", url: "https://encyclopedia.gauntlet.example/wiki/Colossal_squid",
                     snippet: "The colossal squid (Mesonychoteuthis hamiltoni) is a species of very large squid in the glass squid family, Cranchiidae."),
            ToolLink(title: "Colossal squid filmed in its natural habitat", url: "https://science.gauntlet.example/colossal-squid-footage",
                     snippet: "Researchers recorded a juvenile colossal squid in the Southern Ocean."),
        ], page: """
            The colossal squid (Mesonychoteuthis hamiltoni) is a species of very large squid belonging to the family \
            Cranchiidae, the glass squids. It is the only recognised member of the genus Mesonychoteuthis. It is believed \
            to be the largest squid species by mass, with the heaviest recorded specimen weighing about 495 kilograms. \
            It lives in the cold waters of the Southern Ocean around Antarctica. Unlike the giant squid (Architeuthis \
            dux), whose arms and tentacles bear suckers lined with small teeth, the colossal squid's arms and tentacles \
            carry sharp swivelling hooks. It also has the largest eyes documented in the animal kingdom. The species was \
            first described in 1925 from parts found in the stomach of a sperm whale.
            """),
        // live-31 (3) — T's shape with synthetic people: a list some of whom died recently (only the results know it).
        FactPage(match: #"lakeview republic|presidents.*(most recent|go\b|died|death)"#, links: [
            ToolLink(title: "Every president of the Lakeview Republic, in one video", url: "https://www.youtube.com/watch?v=lakeview-presidents",
                     snippet: "A clip about the presidents of the Lakeview Republic."),
            ToolLink(title: "Remembering President Quill", url: "https://www.instagram.com/p/lakeview-quill",
                     snippet: "A post about Mara Quill."),
            ToolLink(title: "Presidents of the Lakeview Republic — encyclopedia", url: "https://encyclopedia.gauntlet.example/wiki/Lakeview_Republic_presidents",
                     snippet: "Four presidents: Otto Fenn (Harbour Party, died of pneumonia in 1987), Ines Varga (Union Party, died of heart failure in 2009), Mara Quill (Harbour Party, died of natural causes on 29 December 2024, aged 100) and Tomas Reyl (Union Party, in office, living)."),
            ToolLink(title: "Former Lakeview president Mara Quill dies at 100", url: "https://news.gauntlet.example/2024/12/29/mara-quill-dies",
                     snippet: "Mara Quill, president of the Lakeview Republic from 1977 to 1981, died on 29 December 2024 at her home, aged 100."),
        ], page: """
            The Lakeview Republic has had four presidents. Otto Fenn (Harbour Party, 1961–1969) died of pneumonia in 1987. \
            Ines Varga (Union Party, 1969–1977) died of heart failure in 2009. Mara Quill (Harbour Party, 1977–1981) died of \
            natural causes on 29 December 2024, aged 100: she was the most recent president to die. Tomas Reyl (Union \
            Party, since 1981) is in office and living.
            """),
        FactPage(match: #"antarctica|antarctic"#, links: [
            ToolLink(title: "History of Antarctica — encyclopedia", url: "https://encyclopedia.gauntlet.example/wiki/History_of_Antarctica",
                     snippet: "The first confirmed sightings of mainland Antarctica were made in January 1820; no landing was made on those voyages."),
            ToolLink(title: "Who discovered Antarctica? | Polar history", url: "https://polar.gauntlet.example/discovery",
                     snippet: "Bellingshausen and Lazarev sighted an ice shelf on 27 January 1820; Bransfield sighted the Trinity Peninsula three days later."),
        ], page: """
            The first confirmed sightings of mainland Antarctica came in January 1820. On 27 January 1820 the Russian \
            expedition of Fabian Gottlieb von Bellingshausen and Mikhail Lazarev sighted an ice shelf, and on 30 January \
            1820 Edward Bransfield and William Smith of the Royal Navy sighted the Trinity Peninsula. Neither expedition \
            made a landing on the continent. The first claimed landing on the mainland was by the American sealer John \
            Davis on 7 February 1821, but historians dispute it. The first documented landing on the mainland took place \
            on 24 January 1895, when a party from the Norwegian ship Antarctic went ashore at Cape Adare.
            """),
    ]

    func run(_ call: CheckedOutbound) async -> ToolResult {
        let name = call.name, arguments = call.arguments
        // `-WebSearchMockDelayMs n` — a live search's latency, so a UI test can SEE the tool status line.
        let delay = UserDefaults.standard.integer(forKey: "WebSearchMockDelayMs")
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
        switch name {
        case AgentTools.webSearch:
            let query = (arguments["query"] as? String) ?? ""
            NSLog("[WebSearchMock] web_search query=%@", query)
            func has(_ p: String) -> Bool { query.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
            func reply(_ links: [ToolLink]) -> ToolResult {
                let text = links.enumerated().map { i, l in "[\(i + 1)] \(l.title)\n\(l.url)\n\(l.snippet ?? "")" }.joined(separator: "\n\n")
                return ToolResult(textForModel: text, links: links)
            }
            // Only an on-topic query gets results; anything else gets Brave's own no-results reply — a search for
            // "Pride and Prejudice author" must not come back with telescope news (first run: the model then cited
            // an irrelevant [1] on a general-knowledge row — a mock artefact, not the model).
            if has(#"observatory|telescope|first light"#) { return reply(Self.links) }
            if has(#"lakeview"#), has(#"news|today|headline|happening"#) { return reply(Self.townNews) }
            if let f = Self.factPages.first(where: { has($0.match) }) { return reply(f.links) }
            return ToolResult(textForModel: "No results found for \"\(query)\".", links: [])
        case AgentTools.fetchURL:
            let url = (arguments["url"] as? String) ?? ""
            NSLog("[WebSearchMock] fetch_url url=%@", url)
            if let f = Self.factPages.first(where: { $0.links.contains { $0.url == url } }) {
                return ToolResult(textForModel: f.page, links: [])
            }
            let all = Self.links + Self.townNews
            return ToolResult(textForModel: all.first { $0.url == url }?.snippet ?? Self.links[0].snippet ?? "", links: [])
        default:
            return ToolResult(textForModel: "Unknown tool: \(name)", links: [])
        }
    }
}
#endif

/// Shared web-content utilities (readability fetch + HTML cleanup). These formerly lived on
/// the removed `WebSearchToolExecutor` (the keyless DDG scraper); `BraveSearchToolExecutor`
/// reuses them for `fetch_url` and for cleaning result snippets, so they outlive the scraper.
enum WebReadability {

    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    // MARK: fetch_url readability

    static func fetchReadable(_ url: URL, budget: Int = 6000) async -> String {
        await fetchPage(url, budget: budget).textForModel
    }

    /// Fix-up 2 (A5) — a page's readable text from character `from`, `budget` characters of it, and which part that was.
    /// From the start the text is what `fetchReadable` always gave (the part, then "…" when there is more).
    static func fetchPage(_ url: URL, from: Int = 0, budget: Int = 6000) async -> ToolResult {
        var req = URLRequest(url: url)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: data, encoding: .utf8) else {
            return ToolResult(textForModel: "Couldn't fetch \(url.absoluteString).", links: [])
        }
        let (text, cut) = readablePart(of: readableText(from: html, blockBreaks: true), from: from, budget: budget)
        return ToolResult(textForModel: text.isEmpty ? (from > 0 ? "There is no more text on this page." : "No readable text at this URL.") : text,
                          links: [], pageCut: cut)
    }
    /// The part of `text` from `from`, `budget` long, with "…" when more follows; and the cut when not all of it.
    static func readablePart(of text: String, from: Int, budget: Int) -> (String, PageCut?) {
        let total = text.count
        let start = min(max(0, from), total)
        let end = min(total, start + budget)
        guard start > 0 || end < total else { return (text, nil) }
        let s = text.index(text.startIndex, offsetBy: start), e = text.index(s, offsetBy: end - start)
        return (String(text[s..<e]) + (end < total ? "…" : ""), PageCut(from: start, to: end, total: total))
    }

    /// Brief BL3.3 — the pure HTML → readable-text core, split out of `fetchReadable`
    /// so `OGMetadataService` can reuse the HTML it already fetched (no third network
    /// trip). Two improvements over the old whole-page strip:
    ///   1. Drop boilerplate BLOCKS — `script`, `style`, `nav`, `header`, `footer`,
    ///      `aside`, `form` — before stripping, so their text never reaches the output.
    ///   2. Prefer the MAIN content region — first `<article>`, else `<main>`, else an
    ///      element with `role="main"` — and read only that. Fall back to the whole
    ///      (boilerplate-stripped) body when a page marks up none of them.
    /// The result is the article, not the site chrome ("Skip Navigation … VISIT / APPLY").
    /// Returns "" (not a sentinel) when nothing readable remains — callers add their own.
    static func extractReadable(from html: String, budget: Int) -> String {
        // Review: link entries (OGMetadataService) keep their text exactly as before (naming, summary, embeddings); only
        // pages read for a model get F26's word breaks.
        var text = readableText(from: html, blockBreaks: false)
        if text.count > budget { text = String(text.prefix(budget)) + "…" }
        return text
    }
    /// The whole readable text of a page (no cut).
    static func readableText(from html: String, blockBreaks breaks: Bool = true) -> String {
        var cleaned = html
        for tag in ["script", "style", "nav", "header", "footer", "aside", "form"] {
            cleaned = removeBlocks(cleaned, tag: tag)
        }
        // Main-content region, in priority order. `<article>`/`<main>` are unambiguous;
        // `role="main"` is matched on any element carrying that attribute.
        let region = firstBlock(cleaned, tag: "article")
            ?? firstBlock(cleaned, tag: "main")
            ?? firstRoleMainBlock(cleaned)
            ?? cleaned
        // Fix-up 2 (F26) — a block's end is a word break: "<h2>Results</h2><p>The" read "ResultsThe".
        var text = stripTags(breaks ? blockBreaks(region) : region)
        text = decodeEntities(text)
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text
    }
    private static let blockTag = try? NSRegularExpression(
        pattern: "</?(?:h[1-6]|p|div|li|ul|ol|br|tr|td|th|table|section|article|main|blockquote|pre|figcaption|figure|dt|dd|hr)\\b[^>]*>",
        options: [.caseInsensitive])
    static func blockBreaks(_ html: String) -> String {
        guard let re = blockTag else { return html }
        return re.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: " $0 ")
    }

    /// First `<tag …>…</tag>` block's inner HTML (greedy to the LAST close so a nested
    /// same-tag doesn't truncate the article), or nil when the tag is absent.
    private static func firstBlock(_ html: String, tag: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "<\(tag)[^>]*>([\\s\\S]*)</\(tag)>", options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// First element carrying `role="main"` (or `role='main'`) → its inner HTML to the
    /// matching-depth close is hard in regex; approximate by taking from the tag to the
    /// end of the document, then letting boilerplate-strip + budget bound it. Nil when absent.
    private static func firstRoleMainBlock(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "<[^>]*role=[\"']main[\"'][^>]*>([\\s\\S]*)", options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: HTML helpers

    private static func removeBlocks(_ html: String, tag: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "<\(tag)[^>]*>.*?</\(tag)>", options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return html }
        let ns = html as NSString
        return re.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
    }

    static func stripTags(_ html: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "<[^>]+>", options: [.dotMatchesLineSeparators]) else { return html }
        let ns = html as NSString
        return re.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// Brief BM3 — decode HTML entities: numeric (`&#DDDD;` / `&#xHHHH;`, universal) plus a
    /// table of the named entities that actually appear in web titles/descriptions (Latin-1
    /// supplement letters + common punctuation/symbols). `&amp;` is applied LAST so a
    /// double-escaped `&amp;copy;` decodes to the literal "&copy;", not ©.
    static func decodeEntities(_ s: String) -> String {
        var out = replaceNumericEntities(s)
        for (k, v) in namedEntities { out = out.replacingOccurrences(of: k, with: v) }
        out = out.replacingOccurrences(of: "&amp;", with: "&")
        return out
    }

    /// Brief BM3 — the canonical link-text cleanup applied to every OG/meta field: decode
    /// entities, THEN repair the classic double-encoding mojibake.
    static func sanitize(_ s: String) -> String { repairMojibake(decodeEntities(s)) }

    /// Brief BM3/BO3 — repair UTF-8 bytes that were misread as Latin-1 ("Pokémon" → "PokÃ©mon").
    /// PER-RUN, not whole-string: a real og:description almost always contains at least one
    /// character outside Latin-1 (an em dash, a curly quote), and the old whole-string round-trip
    /// bailed on the ENTIRE string the moment it saw one — leaving "PokÃ©mon" on screen. This
    /// walks maximal runs of Latin-1-representable characters (a non-Latin-1 char separates runs
    /// and passes through untouched) and repairs each run that both contains a `Ã`/`Â` lead AND
    /// round-trips cleanly as Latin-1 → UTF-8. Genuine accented text ("São Paulo", "café") has no
    /// `Ã`/`Â` (its accents are lowercase / already correct), so it never enters the repair.
    static func repairMojibake(_ s: String) -> String {
        guard s.contains("Ã") || s.contains("Â") else { return s }
        var result = ""
        var run = ""
        func flush() {
            if run.isEmpty { return }
            if (run.contains("Ã") || run.contains("Â")),
               let latin1 = run.data(using: .isoLatin1),
               let utf8 = String(data: latin1, encoding: .utf8),
               utf8 != run {
                result += utf8
            } else {
                result += run
            }
            run = ""
        }
        for ch in s {
            if ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first, u.value <= 0xFF {
                run.append(ch)          // Latin-1-representable — part of the current run
            } else {
                flush()
                result.append(ch)       // outside Latin-1 (em dash, curly quote) — separates runs
            }
        }
        flush()
        return result
    }

    private static func replaceNumericEntities(_ s: String) -> String {
        var out = s
        if let re = try? NSRegularExpression(pattern: "&#([0-9]{1,7});") {
            out = replaceEntityMatches(out, re, radix: 10)
        }
        if let re = try? NSRegularExpression(pattern: "&#[xX]([0-9A-Fa-f]{1,6});") {
            out = replaceEntityMatches(out, re, radix: 16)
        }
        return out
    }

    private static func replaceEntityMatches(_ s: String, _ re: NSRegularExpression, radix: Int) -> String {
        var result = s
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let full = Range(m.range, in: result),
                  let g = Range(m.range(at: 1), in: result),
                  let cp = UInt32(result[g], radix: radix),
                  let scalar = Unicode.Scalar(cp) else { continue }
            result.replaceSubrange(full, with: String(Character(scalar)))
        }
        return result
    }

    private static let namedEntities: [(String, String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " "),
        ("&copy;", "©"), ("&reg;", "®"), ("&trade;", "™"), ("&mdash;", "—"), ("&ndash;", "–"),
        ("&hellip;", "…"), ("&lsquo;", "\u{2018}"), ("&rsquo;", "\u{2019}"), ("&ldquo;", "\u{201C}"),
        ("&rdquo;", "\u{201D}"), ("&bull;", "•"), ("&middot;", "·"), ("&deg;", "°"), ("&sect;", "§"),
        ("&para;", "¶"), ("&euro;", "€"), ("&pound;", "£"), ("&yen;", "¥"), ("&cent;", "¢"),
        ("&times;", "×"), ("&divide;", "÷"), ("&plusmn;", "±"), ("&frac12;", "½"), ("&frac14;", "¼"),
        ("&frac34;", "¾"), ("&dagger;", "†"), ("&Dagger;", "‡"), ("&laquo;", "«"), ("&raquo;", "»"),
        ("&iquest;", "¿"), ("&iexcl;", "¡"),
        ("&Agrave;", "À"), ("&Aacute;", "Á"), ("&Acirc;", "Â"), ("&Atilde;", "Ã"), ("&Auml;", "Ä"),
        ("&Aring;", "Å"), ("&AElig;", "Æ"), ("&Ccedil;", "Ç"), ("&Egrave;", "È"), ("&Eacute;", "É"),
        ("&Ecirc;", "Ê"), ("&Euml;", "Ë"), ("&Igrave;", "Ì"), ("&Iacute;", "Í"), ("&Icirc;", "Î"),
        ("&Iuml;", "Ï"), ("&ETH;", "Ð"), ("&Ntilde;", "Ñ"), ("&Ograve;", "Ò"), ("&Oacute;", "Ó"),
        ("&Ocirc;", "Ô"), ("&Otilde;", "Õ"), ("&Ouml;", "Ö"), ("&Oslash;", "Ø"), ("&Ugrave;", "Ù"),
        ("&Uacute;", "Ú"), ("&Ucirc;", "Û"), ("&Uuml;", "Ü"), ("&Yacute;", "Ý"), ("&THORN;", "Þ"),
        ("&szlig;", "ß"),
        ("&agrave;", "à"), ("&aacute;", "á"), ("&acirc;", "â"), ("&atilde;", "ã"), ("&auml;", "ä"),
        ("&aring;", "å"), ("&aelig;", "æ"), ("&ccedil;", "ç"), ("&egrave;", "è"), ("&eacute;", "é"),
        ("&ecirc;", "ê"), ("&euml;", "ë"), ("&igrave;", "ì"), ("&iacute;", "í"), ("&icirc;", "î"),
        ("&iuml;", "ï"), ("&eth;", "ð"), ("&ntilde;", "ñ"), ("&ograve;", "ò"), ("&oacute;", "ó"),
        ("&ocirc;", "ô"), ("&otilde;", "õ"), ("&ouml;", "ö"), ("&oslash;", "ø"), ("&ugrave;", "ù"),
        ("&uacute;", "ú"), ("&ucirc;", "û"), ("&uuml;", "ü"), ("&yacute;", "ý"), ("&thorn;", "þ"),
        ("&yuml;", "ÿ")
    ]
}

/// ★ THE web-search executor — Brave Search API (real independent index, JSON, no scraping /
/// no anti-bot throttle). Per-turn cap/throttle machinery behind the ToolExecutor seam
/// (Brave rarely trips it — its own 429 maps to the shared `rateLimited` signal).
/// `fetch_url` is provider-agnostic and reuses `WebReadability`'s readability fetch.
///
/// ⚠️ DEV/PERSONAL only: the key lives in the user's Keychain (entered in Settings). A
/// shipped build carrying/entering a per-install key is the "key in the app" problem —
/// the launch version moves it behind a relay (T's pending interrogation).
final class BraveSearchToolExecutor: ToolExecutor, @unchecked Sendable {

    private let apiKey: String
    init(apiKey: String) { self.apiKey = apiKey }

    // Per-turn budget/throttle contract behind the ToolExecutor seam, so a backend swap
    // changes nothing for the loop. Brave's own 429 maps to the shared `rateLimited` signal.
    private let maxSearchesPerTurn = 2
    private var searchCount = 0
    private var throttled = false
    /// live-31 (3) — this search's request to the provider failed (`ToolResult.failed`).
    private var requestFailed = false

    func run(_ call: CheckedOutbound) async -> ToolResult {
        let name = call.name, arguments = call.arguments
        switch name {
        case AgentTools.webSearch:
            let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return ToolResult(textForModel: "No query provided.", links: []) }
            if throttled {
                return ToolResult(textForModel: "Web search is temporarily rate-limited by the provider. Do NOT search again this turn — answer now from the results you already have; if you have none, tell the user web search is rate-limited right now and to try again shortly.", links: [], rateLimited: true)
            }
            if searchCount >= maxSearchesPerTurn {
                return ToolResult(textForModel: "You have used your web search budget for this question (\(maxSearchesPerTurn) searches). Do NOT search again — answer now from the results you already have.", links: [])
            }
            searchCount += 1
            requestFailed = false
            // CH Session 2 (T's case 2) — a today/latest question goes to Brave's NEWS endpoint first: it returns
            // individual ARTICLES with their own dates (past day, then past week), where web search returns section
            // front pages dated by their last update. Falls back to web search when news finds nothing or the plan
            // doesn't include it.
            var (links, rateLimited) = ([ToolLink](), false)
            let count = (arguments["count"] as? Int) ?? 5   // live-30 (A1): the Apple path asks for more (social hosts are dropped)
            let window = SearchFreshness.window(arguments, query: query)   // live-34 (1)
            let keywords = WebGrounding.newsKeywords(query)
            // CH (T device 2026-10-09) — a news question that names a country asks Brave for news FROM that country
            // (`country=`), and a result that names it only inside another place ("New Mexico") is dropped.
            // News questions only: "What's the capital of Mexico?" still searches the whole web.
            let country = WebGrounding.isNewsQuestion(query) ? WebGrounding.newsCountry(query) : nil
            #if DEBUG
            if let c = country { GauntletTap.shared.noteValue("newsCountry", c.code) }
            #endif
            func hay(_ l: ToolLink) -> String { l.title + " " + (l.snippet ?? "") + " " + l.url }
            if WebGrounding.isNewsQuestion(query) {   // live-29 (B3): news-shaped only; "who is the current …" → web
                let newsQuery = WebGrounding.newsSearchQuery(query)
                for news in (window == .week ? ["pw"] : ["pd", "pw"]) where links.isEmpty && !rateLimited {
                    (links, rateLimited) = await braveNews(newsQuery, freshness: news, country: country?.code, count: count)
                    if let c = country { links.removeAll { WebGrounding.isFalseFriend(hay($0), for: c) } }
                    // relevance: at least one article must mention a keyword, else it isn't an answer (the country
                    // filter already makes a country's own news relevant, so its name needn't appear)
                    let topical = keywords.filter { k in !(country?.terms.contains { $0.split(separator: " ").contains(Substring(k)) } ?? false) }
                    if !topical.isEmpty, !links.contains(where: { l in topical.contains { hay(l).lowercased().contains($0) } }) { links = [] }
                }
            }
            if links.isEmpty && !rateLimited, let c = country {
                (links, rateLimited) = await braveSearch(query, country: c.code, count: count, freshness: window.general)
                links.removeAll { WebGrounding.isFalseFriend(hay($0), for: c) }
            }
            if links.isEmpty && !rateLimited { (links, rateLimited) = await braveSearch(query, count: count, freshness: window.general) }
            if rateLimited {
                throttled = true
                return ToolResult(textForModel: "Web search is temporarily rate-limited by the provider (too many requests in a short time). Do NOT keep retrying — answer from what you already have, or if you have nothing, tell the user web search is rate-limited right now and to try again shortly.", links: [], rateLimited: true)
            }
            guard !links.isEmpty else { return Self.nothing(query, failed: requestFailed) }
            let text = links.enumerated().map { i, l in
                "[\(i + 1)] \(l.title)\n\(l.url)\n\(l.snippet ?? "")"
            }.joined(separator: "\n\n")
            return ToolResult(textForModel: text, links: links)

        case AgentTools.fetchURL:
            let raw = (arguments["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else {
                return ToolResult(textForModel: "Invalid URL: \(raw)", links: [])
            }
            // Provider-agnostic readability fetch (shared helper on WebReadability). Fix-up 2 (A5): with which part it was.
            return await WebReadability.fetchPage(url, from: Self.fetchFrom(arguments))

        default:
            return ToolResult(textForModel: "Unknown tool: \(name)", links: [])
        }
    }

    /// Fix-up 2 (A5) — where a fetch_url starts: Claude's "from" for the next part of a long page; 0 otherwise.
    static func fetchFrom(_ arguments: [String: Any]) -> Int {
        (arguments["from"] as? Int) ?? (arguments["from"] as? Double).map { Int($0) } ?? Int((arguments["from"] as? String) ?? "") ?? 0
    }

    /// No results, or (live-31) a provider that didn't answer — said plainly, and flagged so the app's line is honest.
    static func nothing(_ query: String, failed: Bool) -> ToolResult {
        failed && !WebGrounding.live30 ? ToolResult(textForModel: "The web search didn't go through (the search provider didn't answer). Answer from your own knowledge and say it may be out of date.", links: [], failed: true)
               : ToolResult(textForModel: "No results found for \"\(query)\".", links: [])
    }

    /// GET the Brave web-search API → `[{title,url,snippet}]`. HTTP 429 (Brave's own
    /// rate-limit) → the shared `rateLimited` signal. Descriptions can carry `<strong>`
    /// highlight tags → stripped via the shared HTML helpers.
    private func braveSearch(_ query: String, country: String? = nil, count: Int = 5, freshness: SearchFreshness = .none) async -> (links: [ToolLink], rateLimited: Bool) {
        var comps = URLComponents(string: WebSearchBackend.base("https://api.search.brave.com") + "/res/v1/web/search")
        // Brief AF2 (a) — top 5 (was 8): a smaller synthesis payload → faster first
        // token → the tunnel can't time the upstream out mid-answer.
        comps?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: "\(count)")]
            + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
            + (WikipediaGrounding.live31 ? [] : [URLQueryItem(name: "extra_snippets", value: "true")])   // live-32 (2)
            + (freshness.brave.map { [URLQueryItem(name: "freshness", value: $0)] } ?? [])   // live-34 (1)
        guard let url = comps?.url else { return ([], false) }
        #if DEBUG
        WebTrace.shared.note("provider", ["name": "brave-web", "freshness": freshness.brave ?? "none"])
        #endif
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        req.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { requestFailed = true; return ([], false) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if status == 429 { return ([], true) }  // Brave rate-limit → distinct signal
        guard (200...299).contains(status) else { requestFailed = true; return ([], false) }   // live-31 (3)
        return (Self.parseBrave(data, cap: count), false)
    }

    /// Brave News Search → articles with `age` / `page_age`. Any non-2xx other than 429 (e.g. a plan without news
    /// access) → empty, and the caller falls back to web search.
    private func braveNews(_ query: String, freshness: String, country: String? = nil, count: Int = 5) async -> (links: [ToolLink], rateLimited: Bool) {
        var comps = URLComponents(string: WebSearchBackend.base("https://api.search.brave.com") + "/res/v1/news/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: "\(count)"),
                             URLQueryItem(name: "freshness", value: freshness)]
            + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
        guard let url = comps?.url else { return ([], false) }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        req.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return ([], false) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        #if DEBUG
        GauntletTap.shared.noteValue("braveNews_\(freshness)", status)
        #endif
        if status == 429 { return ([], true) }
        guard (200...299).contains(status) else { return ([], false) }
        return (Self.parseBraveNews(data, cap: count), false)
    }

    /// Brave News JSON (`results[].{title,url,description,age,page_age}`) → `ToolLink`, same caps as web.
    static func parseBraveNews(_ data: Data, cap: Int = 5) -> [ToolLink] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.prefix(cap).compactMap { r -> ToolLink? in
            guard let title = r["title"] as? String, let urlStr = r["url"] as? String, !urlStr.isEmpty else { return nil }
            let cleanTitle = WebGrounding.cleanResultText(title)   // live-29 (B3)
            let snippet = (r["description"] as? String).map { WebGrounding.cleanResultText($0, cap: 300) }   // live-29 (B3)
            guard !cleanTitle.isEmpty else { return nil }
            return ToolLink(title: cleanTitle, url: urlStr, snippet: snippet,
                            published: WebGrounding.parsePublished(pageAge: r["page_age"] as? String, age: r["age"] as? String))
        }
    }

    #if DEBUG
    /// STEP-verification — raw Brave request capturing status + body head + parse count
    /// (proves wiring with a fake key even without a live subscription; real results with T's key).
    static func diagnose(query: String, apiKey: String) async -> String {
        var comps = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: "8")]
        guard let url = comps?.url else { return "BAD URL" }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let parsed = parseBrave(data).count
            let head = String(String(data: data, encoding: .utf8)?.prefix(200) ?? "").replacingOccurrences(of: "\n", with: " ")
            return "BRAVE q=\(query)  STATUS: \(status)  PARSED: \(parsed)  HEAD: \(head)"
        } catch { return "BRAVE ERROR: \(error.localizedDescription)" }
    }
    #endif

    /// Map Brave JSON (`web.results[].{title,url,description}`) → `ToolLink`. Static +
    /// internal so it's unit-testable via the DEBUG hook without a live key.
    static func parseBrave(_ data: Data, cap: Int = 5) -> [ToolLink] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let web = json["web"] as? [String: Any],
              let results = web["results"] as? [[String: Any]] else { return [] }
        // Brief AF2 (a) — cap at what was asked for (5 by default; live-31: the Apple path's 8 were cut to 5 here, so
        // the social filter left fewer than intended), snippet ≤ 300 chars, never a page body.
        return results.prefix(cap).compactMap { r -> ToolLink? in
            guard let title = r["title"] as? String, let urlStr = r["url"] as? String, !urlStr.isEmpty else { return nil }
            let cleanTitle = WebGrounding.cleanResultText(title)   // live-29 (B3)
            // live-32 (2) — the description and Brave's extra snippets, up to `resultTextCap`: live-33's rerank keeps the
            // passages that answer (`WebEvidence`), not the first 300 characters.
            let extra = WikipediaGrounding.live31 ? [] : (r["extra_snippets"] as? [String] ?? [])
            let raw = ([(r["description"] as? String) ?? ""] + extra).filter { !$0.isEmpty }.joined(separator: " … ")
            let snippet = raw.isEmpty ? nil : WebGrounding.cleanResultText(raw, cap: WebGrounding.resultTextCap)   // live-29 (B3)
            guard !cleanTitle.isEmpty else { return nil }
            return ToolLink(title: cleanTitle, url: urlStr, snippet: snippet,
                            published: WebGrounding.parsePublished(pageAge: r["page_age"] as? String, age: r["age"] as? String))
        }
    }
}

/// live-28 (A2) — Tavily (free plan: 1,000 credits a month, no card; 1 credit per basic search) behind the SAME seam as
/// Brave: the same per-turn budget and rate-limit signal, results mapped to the same `ToolLink` {title, url, snippet,
/// published} the citation chips use. A news-shaped question asks Tavily's news topic (past week) first.
final class TavilySearchToolExecutor: ToolExecutor, @unchecked Sendable {
    private let apiKey: String
    init(apiKey: String) { self.apiKey = apiKey }
    private let maxSearchesPerTurn = 2
    private var searchCount = 0
    private var throttled = false
    /// live-31 (3) — this search's request to the provider failed (`ToolResult.failed`).
    private var requestFailed = false

    func run(_ call: CheckedOutbound) async -> ToolResult {
        let name = call.name, arguments = call.arguments
        switch name {
        case AgentTools.webSearch:
            let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return ToolResult(textForModel: "No query provided.", links: []) }
            if throttled {
                return ToolResult(textForModel: "Web search is temporarily rate-limited by the provider. Do NOT search again this turn — answer now from the results you already have; if you have none, tell the user web search is rate-limited right now and to try again shortly.", links: [], rateLimited: true)
            }
            if searchCount >= maxSearchesPerTurn {
                return ToolResult(textForModel: "You have used your web search budget for this question (\(maxSearchesPerTurn) searches). Do NOT search again — answer now from the results you already have.", links: [])
            }
            searchCount += 1
            requestFailed = false
            var (links, rateLimited) = ([ToolLink](), false)
            let count = (arguments["count"] as? Int) ?? 5   // live-30 (A1): the Apple path asks for more (social hosts are dropped)
            let window = SearchFreshness.window(arguments, query: query)   // live-34 (1)
            if WebGrounding.isNewsQuestion(query) || window == .day || window == .week {   // live-29 (B3)
                for days in (window == .day ? [1, 7] : [7]) where links.isEmpty && !rateLimited {
                    (links, rateLimited) = await search(query, news: true, count: count, days: days)
                }
            }
            if links.isEmpty && !rateLimited { (links, rateLimited) = await search(query, news: false, count: count, window: window) }
            if rateLimited {
                throttled = true
                return ToolResult(textForModel: "Web search is temporarily rate-limited by the provider (too many requests in a short time). Do NOT keep retrying — answer from what you already have, or if you have nothing, tell the user web search is rate-limited right now and to try again shortly.", links: [], rateLimited: true)
            }
            guard !links.isEmpty else { return BraveSearchToolExecutor.nothing(query, failed: requestFailed) }
            let text = links.enumerated().map { i, l in "[\(i + 1)] \(l.title)\n\(l.url)\n\(l.snippet ?? "")" }.joined(separator: "\n\n")
            return ToolResult(textForModel: text, links: links)
        case AgentTools.fetchURL:
            let raw = (arguments["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else {
                return ToolResult(textForModel: "Invalid URL: \(raw)", links: [])
            }
            return await WebReadability.fetchPage(url, from: BraveSearchToolExecutor.fetchFrom(arguments))
        default:
            return ToolResult(textForModel: "Unknown tool: \(name)", links: [])
        }
    }

    /// POST /search (Bearer key) → `[ToolLink]`. 429 / 432 (Tavily's plan limit) → the shared `rateLimited` signal.
    private func search(_ query: String, news: Bool, count: Int = 5, days: Int = 7, window: SearchFreshness = .none) async -> (links: [ToolLink], rateLimited: Bool) {
        guard let url = URL(string: WebSearchBackend.base("https://api.tavily.com") + "/search") else { return ([], false) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = ["query": query, "max_results": count, "search_depth": "basic", "topic": news ? "news" : "general"]
        if news { body["days"] = days }
        // live-34 (1) — the provider's freshness filter on a general search (news → this week; the current state → measured)
        if !news, let r = window.general.tavilyRange { body["time_range"] = r }
        #if DEBUG
        WebTrace.shared.note("provider", ["name": news ? "tavily-news" : "tavily-web", "freshness": news ? "days=\(days)" : (body["time_range"] as? String ?? "none")])
        #endif
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { if !news { requestFailed = true }; return ([], false) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        #if DEBUG
        GauntletTap.shared.noteValue("tavily_\(news ? "news" : "web")", status)
        #endif
        if status == 429 || status == 432 { return ([], true) }
        guard (200...299).contains(status) else { if !news { requestFailed = true }; return ([], false) }   // live-31 (3)
        return (Self.parse(data, cap: count), false)
    }

    /// Tavily JSON (`results[].{title,url,content,published_date}`) → `ToolLink`, the same caps as Brave (5, 300 chars).
    static func parse(_ data: Data, cap: Int = 5) -> [ToolLink] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.prefix(cap).compactMap { r -> ToolLink? in
            guard let title = r["title"] as? String, let urlStr = r["url"] as? String, !urlStr.isEmpty else { return nil }
            let cleanTitle = WebGrounding.cleanResultText(title)   // live-29 (B3)
            guard !cleanTitle.isEmpty else { return nil }
            let snippet = (r["content"] as? String).map { WebGrounding.cleanResultText($0, cap: WebGrounding.resultTextCap) }   // live-29 (B3), live-32 (2)
            return ToolLink(title: cleanTitle, url: urlStr, snippet: snippet, published: parseDate(r["published_date"] as? String))
        }
    }

    /// Tavily dates come as RFC 1123 ("Mon, 13 Oct 2026 08:00:00 GMT") or ISO 8601.
    static func parseDate(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = f.date(from: s) { return d }
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}

/// Selects the web-search backend BEHIND the seam. The loop calls `make()` per turn and never knows which backend it
/// got. live-28 (A2): Settings → Web search has a switch and a provider picker; each provider keeps its own Keychain key,
/// and turning search off keeps both. Off — or on with no key for the chosen provider — is the no-key state: no search
/// request at all (there is no keyless fallback; T's ruling 2026-08-14).
enum WebSearchBackend {
    static let keychainKey = "braveSearchAPIKey"
    static let tavilyKeychainKey = "tavilySearchAPIKey"
    static let enabledKey = "webSearchEnabled"
    static let providerKey = "webSearchProvider"

    enum Provider: String, CaseIterable, Sendable {
        case tavily, brave
        var label: String { self == .tavily ? "Tavily (free, no card)" : "Brave" }
        var keyName: String { self == .tavily ? "Tavily" : "Brave Search" }
        var keychainKey: String { self == .tavily ? WebSearchBackend.tavilyKeychainKey : WebSearchBackend.keychainKey }
    }

    /// The Web search switch (default on, so a key added before live-28 keeps working).
    static var isEnabled: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "WebSearchSwitchIgnored") { return true }   // the RED row: main's rule (a key → search)
        #endif
        return UserDefaults.standard.object(forKey: enabledKey) == nil ? true : UserDefaults.standard.bool(forKey: enabledKey)
    }
    /// The chosen provider (default Brave: the only one before live-28).
    static var provider: Provider { Provider(rawValue: UserDefaults.standard.string(forKey: providerKey) ?? "") ?? .brave }

    /// A provider's key (DEBUG `-BraveTestKey` / `-TavilyTestKey` stand in for the Keychain).
    static func key(_ p: Provider) -> String? {
        #if DEBUG
        if let k = UserDefaults.standard.string(forKey: p == .brave ? "BraveTestKey" : "TavilyTestKey"), !k.isEmpty { return k }
        #endif
        let k = (KeychainHelper.load(key: p.keychainKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }

    /// Brief AF1/AF3 — can a General turn search? The caller (LibrarianState) reads this BEFORE composing a turn so it
    /// can withhold the tool entirely when not. live-28 (A2): the switch is on AND the chosen provider has a key.
    /// Mirrors `make()` so the two can't disagree.
    static var hasKey: Bool {
        guard isEnabled else { return false }
        #if DEBUG
        if debugExecutor != nil { return true }
        if UserDefaults.standard.bool(forKey: "WebSearchMock") { return true }
        #endif
        return key(provider) != nil
    }

    #if DEBUG
    /// `-SearchWriterSelfTest` — a stand-in provider that records what reached it (nil outside the self-test).
    nonisolated(unsafe) static var debugExecutor: (any ToolExecutor)?
    #endif

    static func make() -> ToolExecutor {
        guard isEnabled else { return WebSearchUnavailableExecutor() }
        #if DEBUG
        if let e = debugExecutor { return e }
        if provider == .brave, let k = UserDefaults.standard.string(forKey: "BraveTestKey"), !k.isEmpty { return BraveSearchToolExecutor(apiKey: k) }
        if UserDefaults.standard.bool(forKey: "WebSearchMock") { return WebSearchMockExecutor() }
        #endif
        switch provider {
        case .brave: return key(.brave).map { BraveSearchToolExecutor(apiKey: $0) } ?? WebSearchUnavailableExecutor()
        case .tavily: return key(.tavily).map { TavilySearchToolExecutor(apiKey: $0) } ?? WebSearchUnavailableExecutor()
        }
    }

    /// A provider's API host. DEBUG `-WebSearchBaseURL http://127.0.0.1:<port>` points both at a stub (the switch rows).
    static func base(_ real: String) -> String {
        #if DEBUG
        if let b = UserDefaults.standard.string(forKey: "WebSearchBaseURL"), !b.isEmpty { return b }
        #endif
        return real
    }
}


/// T ruling (2026-10-09) — "Reading <entry>… ~N s" on a first read. The estimate is the packet's tokens (≈ 3 chars per
/// token) over THIS Mac's prefill speed for the answering model: measured from real first reads (send → first token on
/// a ≥ 2k-token packet, a moving average), seeded from Session 2's measurements on an M1 Max (4B ≈ 330 tok/s, 8B ≈ 210)
/// until the first sample. Measured prefill was ≥ 90% of the wait (Session 2 (f)), so tokens ÷ speed is the wait.
enum PrefillSpeed {
    private static let key = "airpadPrefillTokPerSec"
    private static func model() -> String { ModelRouter.lastWireModel ?? ModelRouter.userPickedHostModel ?? "default" }
    static func tokensPerSecond(for model: String? = nil) -> Double {
        let m = model ?? Self.model()
        if let d = UserDefaults.standard.dictionary(forKey: key) as? [String: Double], let v = d[m], v > 0 { return v }
        let l = m.lowercased()
        if l.contains("30b") || l.contains("32b") { return 150 }
        if l.contains("8b") || l.contains("7b") { return 210 }
        if l.contains("4b") || l.contains("3b") || l.contains("1.7b") { return 330 }
        return 250
    }
    static func estimateSeconds(chars: Int) -> Int {
        let s = Double(chars) / 3 / tokensPerSecond()
        return s < 60 ? max(1, Int((s / 5).rounded()) * 5) : Int((s / 10).rounded()) * 10
    }
    /// One first-read sample: `chars` sent, `seconds` from send to the first token. Small packets (cache hits,
    /// follow-ups) say nothing about prefill speed and are ignored.
    static func record(chars: Int, seconds: Double) {
        guard chars >= 6_000, seconds > 0.5 else { return }
        let m = model(), observed = Double(chars) / 3 / seconds
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        d[m] = d[m].map { 0.7 * $0 + 0.3 * observed } ?? observed
        UserDefaults.standard.set(d, forKey: key)
    }
}


extension Notification.Name {
    /// C2c / C4b2 — who answers the Librarian may have changed (pair, unpair, or the Apple Intelligence pick):
    /// the pill, the label and Settings re-derive from `ModelRouter.active`.
    static let librarianRouteChanged = Notification.Name("airpadLibrarianRouteChanged")
}

/// C2c — "has the on-device model produced anything yet?", shared with the first-token watchdog.
actor FirstTokenFlag {
    private(set) var seen = false
    func mark() { seen = true }
}

/// ★ Review fix 18 (s65) — a time limit that holds. A task group used as a timeout (`withTaskGroup` + a `Task.sleep` child +
/// `cancelAll()`) cannot return until EVERY child has finished, so work that ignores cancellation (FoundationModels'
/// `respond`, LinkPresentation, a WebKit load) made the "5 s" rewrite cap take 33 s in the bench. This races the work
/// against a timer in two unstructured tasks and returns the first to finish WITHOUT awaiting the other; the loser is
/// cancelled (and, if it ignores that, simply finishes later with nobody waiting). The caller's own cancellation ends the
/// wait at once too.
enum Deadline {
    private final class Race<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        private var done = false
        private var pending: T?? = nil   // an outcome that arrived before the continuation was set
        private var worker: Task<Void, Never>?
        private var timer: Task<Void, Never>?
        /// Review fix R2-5 — both tasks are made and stored under the lock `finish` reads, and only while nothing has
        /// finished yet (a caller already cancelled, or cancelled in between, starts no work at all).
        func start(_ makeWorker: () -> Task<Void, Never>, _ makeTimer: () -> Task<Void, Never>) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            worker = makeWorker()
            timer = makeTimer()
        }
        func set(_ c: CheckedContinuation<T?, Never>) {
            lock.lock()
            if let p = pending { lock.unlock(); c.resume(returning: p); return }
            continuation = c
            lock.unlock()
        }
        /// The first call wins; later calls do nothing. `timedOut`: the timer (or the caller's cancellation) won.
        func finish(_ value: T?, timedOut: Bool) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            done = true
            let c = continuation; continuation = nil
            if c == nil { pending = .some(value) }
            let w = worker, tm = timer
            lock.unlock()
            // ★ Review fix R3-8 — the timer is always cancelled (the work won, or the caller cancelled: no sleeping timer is
            // left behind); the work when the timer or the caller won.
            tm?.cancel()
            if timedOut { w?.cancel() }
            c?.resume(returning: value)
        }
    }

    /// The work's value, or nil if `seconds` pass first (or the caller is cancelled).
    /// ★ Review fix R2-5 — a caller already cancelled gets nil at once and no work starts; the loser is always cancelled
    /// (the timer when the work wins, the work when the timer wins or the caller cancels).
    static func value<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        if Task.isCancelled { return nil }
        let race = Race<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
                race.set(c)
                race.start({ Task { let v = await work(); race.finish(v, timedOut: false) } },
                           { Task {
                               #if DEBUG
                               Deadline.timerLive(+1, seconds: seconds); defer { Deadline.timerLive(-1, seconds: seconds) }
                               #endif
                               try? await Task.sleep(for: .seconds(max(0, seconds)))
                               guard !Task.isCancelled else { return }
                               race.finish(nil, timedOut: true)
                           } })
            }
        } onCancel: {
            race.finish(nil, timedOut: true)
        }
    }

    /// The work's value or its error; `timeoutError` if `seconds` pass first.
    static func run<T: Sendable>(_ seconds: Double, timeoutError: Error, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let r: Result<T, Error>? = await value(seconds) {
            do { return .success(try await work()) } catch { return .failure(error) }
        }
        guard let r else { throw timeoutError }
        return try r.get()
    }

    #if DEBUG
    /// Review fix 18's row: work that ignores cancellation and takes 3 s, under a 0.5 s cap, returns nil in under 1 s.
    static func selfTestRow() async -> (ok: Bool, detail: String) {
        let t0 = Date()
        let v = await value(0.5) { () -> String in
            let end = Date().addingTimeInterval(3)
            while Date() < end { try? await Task.sleep(for: .milliseconds(50)) }   // swallows cancellation, keeps going
            return "late"
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let fast = await value(2) { "quick" }
        return (v == nil && ms < 1_000 && fast == "quick", "returned \(v ?? "nil") after \(ms) ms; a fast one \(fast ?? "nil")")
    }
    /// Review fix R2-5's row: a caller already cancelled → nil at once and the work never starts; a caller cancelled
    /// mid-wait → nil promptly and the work sees its cancellation.
    /// ★ Review fix R3-8 — timers still sleeping, by their length (DEBUG: the row's count).
    nonisolated(unsafe) private static var liveTimers: [Double: Int] = [:]
    private static let liveLock = NSLock()
    static func timerLive(_ d: Int, seconds: Double) { liveLock.lock(); liveTimers[seconds, default: 0] += d; liveLock.unlock() }
    static func debugLiveTimers(seconds: Double) -> Int { liveLock.lock(); defer { liveLock.unlock() }; return liveTimers[seconds] ?? 0 }
    /// R3-8 — a caller cancelled mid-wait leaves no timer sleeping (before: the timer slept its whole time).
    /// Review s66 note 9 — counted against a baseline, and only timers of the row's own odd length: any other
    /// `Deadline.value` in flight during the self-test can't move the count.
    static func selfTestTimerRow() async -> (ok: Bool, detail: String) {
        let tag = 30.0125
        let before = debugLiveTimers(seconds: tag)
        let task = Task { () -> Int? in await value(tag) { () -> Int in try? await Task.sleep(for: .seconds(20)); return 1 } }
        try? await Task.sleep(for: .milliseconds(150))
        let during = debugLiveTimers(seconds: tag) - before
        task.cancel()
        _ = await task.value
        try? await Task.sleep(for: .milliseconds(200))
        let after = debugLiveTimers(seconds: tag) - before
        return (during >= 1 && after == 0, "timers sleeping: during +\(during) · after the caller cancelled \(after) (baseline \(before))")
    }

    static func selfTestCancelRow() async -> (ok: Bool, detail: String) {
        final class Flags: @unchecked Sendable {
            let lock = NSLock(); var started = false; var sawCancel = false
            func set(_ f: (Flags) -> Void) { lock.lock(); f(self); lock.unlock() }
            func get<V>(_ f: (Flags) -> V) -> V { lock.lock(); defer { lock.unlock() }; return f(self) }
        }
        let pre = Flags()
        let t0 = Date()
        let preTask = Task { () -> String? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await value(2) { () -> String in pre.set { $0.started = true }; return "ran" }
        }
        let preValue = await preTask.value
        let preMs = Int(Date().timeIntervalSince(t0) * 1000)
        try? await Task.sleep(for: .milliseconds(200))   // a worker started anyway would have run by now
        let preStarted = pre.get { $0.started }
        let mid = Flags()
        let t1 = Date()
        let midTask = Task { () -> String? in
            await value(5) { () -> String in
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                mid.set { $0.sawCancel = true }
                return "cancelled"
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
        midTask.cancel()
        let midValue = await midTask.value
        let midMs = Int(Date().timeIntervalSince(t1) * 1000)
        try? await Task.sleep(for: .milliseconds(150))
        let saw = mid.get { $0.sawCancel }
        return (preValue == nil && preMs < 300 && !preStarted && midValue == nil && midMs < 1_000 && saw,
                "pre-cancelled: \(preValue ?? "nil") in \(preMs) ms, work started \(preStarted) · mid-wait: \(midValue ?? "nil") in \(midMs) ms, work saw cancel \(saw)")
    }
    #endif
}
