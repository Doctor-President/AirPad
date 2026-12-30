import Foundation
import NaturalLanguage
import Observation
import FoundationModels
import os

/// App-level Librarian session state. Lives on `AppRouter.librarian` and
/// travels across canvas, list, and (future) detail-view mounts so a
/// session in flight survives navigation between surfaces.
///
/// Holds the morphing-surface mode, the in-flight query text, the last
/// response, and the classify → respond pipeline absorbed from the
/// deleted `CorpusQuerySheet` in commit 2. The pipeline is currently
/// single-mode (today's classify-then-retrieve-or-synthesize behavior);
/// the mode dropdown and per-mode pipelines land in subsequent commits.
@Observable
@MainActor
final class LibrarianState {
    /// Vision (2026-12-18) — the picture the user attached in the composer (its original bytes), sent with the next
    /// question (then cleared). Only offered while the active model can see (`VisionCapability`); cleared when the model
    /// changes to one that can't. `attachedPreview` is the chip's copy.
    var attachedSource: Data?
    var attachedPreview: ModelPicture?

    func attachPicture(_ data: Data) async {
        let preview = await Task.detached(priority: .userInitiated) {
            PictureKit.make(data: data, origin: .attached, nodeID: nil, label: "Attached picture", limits: .local)
        }.value
        guard let preview else { return }
        attachedSource = data
        attachedPreview = preview
    }
    func removeAttachedPicture() { attachedSource = nil; attachedPreview = nil }

    /// Librarian rebuild step 6 — the file the user attached through the plus (any model: Claude takes a PDF whole, the
    /// others its text). Sent with the next question, then cleared.
    var attachedDocument: ModelDocument?
    /// Set when a picked file couldn't be read (the composer shows it under the field).
    var attachNote: String?
    func attachDocument(_ url: URL) async {
        attachNote = nil
        if let d = await ModelDocument.make(url: url) { attachedDocument = d }
        else { attachNote = "AirPad can't read that kind of file. It takes PDF, text, Markdown, RTF and web pages." }
    }
    func removeAttachedDocument() { attachedDocument = nil; attachNote = nil }
    /// The characters of an attached file's text that go with a question (one derivation for the send and the chip).
    func documentRoom(cloud: Bool, query: String) -> Int { cloud ? 150_000 : max(2_000, askContextCharBudget() - query.count - 600) }
    /// Fix-up 2 (F24) — how many of the attached file's filled-in fields go with the question being typed, for the chip.
    func attachedFieldsThatGo(cloud: Bool) -> Int? {
        guard let d = attachedDocument, d.filledFields > 0 else { return nil }
        return d.fieldsThatFit(maxChars: documentRoom(cloud: cloud, query: inputText))
    }
    func takeAttachedDocument() -> ModelDocument? {
        defer { attachedDocument = nil; attachNote = nil }
        return attachedDocument
    }

    /// The attached picture, taken for this turn and sized for who answers (nil when none, or the model can't see).
    func takeAttachedPicture(cloud: Bool) async -> ModelPicture? {
        guard let data = attachedSource else { return nil }
        removeAttachedPicture()
        guard VisionCapability.shared.activeCanSee else { return nil }
        return await Task.detached(priority: .userInitiated) {
            PictureKit.make(data: data, origin: .attached, nodeID: nil, label: "Attached picture", limits: cloud ? .claude : .local)
        }.value
    }

    /// This turn's pictures: the attached one, then the pictures of the entries the packet read (entries read in full
    /// first), up to `PictureKit.maxPerTurn`. None when the active model can't see.
    /// Librarian rebuild step 1 (option (b)) — also how many pictures the entries READ IN FULL hold (`available`), so
    /// the user and the model are told "4 of 7"; nil when the read entries have none. A model that can't see is shown
    /// none and the count still comes back (the answer says the pictures weren't looked at).
    func turnPictures(attached: ModelPicture?, readFirst: [String], others: [String], store: CorpusStore, cloud: Bool) async
        -> (shown: [ModelPicture], available: Int?) {
        let available = await store.pictureCount(entries: readFirst)
        guard VisionCapability.shared.activeCanSee else { return ([], available) }
        var order: [String] = []
        for id in readFirst + others where !order.contains(id) { order.append(id) }
        let limits: PictureKit.Limits = cloud ? .claude : .local
        // Rebuild step 2 — the count comes from the model: every picture for Claude (up to Anthropic's 100 a request and a
        // byte budget), 4 + the attached one for local models.
        let profile = ModelProfile.active
        let room = min(profile.maxPicturesFromEntries, profile.maxPicturesPerTurn - (attached == nil ? 0 : 1))
        var fromEntries = await store.modelPictures(entries: order, limits: limits, max: room)
        if let cap = profile.maxPictureBytes {
            var total = attached?.bytes ?? 0
            fromEntries = fromEntries.filter { p in total += p.bytes; return total <= cap }
        }
        // A model that can see but got none (files not on this device yet) makes no claim either way.
        return ((attached.map { [$0] } ?? []) + fromEntries, fromEntries.isEmpty ? nil : available)
    }


    /// Librarian mode — which pipeline runs on send. For c3 this is
    /// purely state + visual (the dropdown changes the active icon);
    /// per-mode pipelines land in c4+ (Navigate first). Today every
    /// mode runs the same classify → respond pipeline.
    /// Sole surviving mode. Navigate / Research / Provoke were deleted (part
    /// 1 of the Librarian rebuild). The one-case enum is kept for now because
    /// `activeMode` and `LibrarianExchange.mode` still type against it — full
    /// removal rides with the chrome teardown in part 2.
    enum Mode: Sendable, CaseIterable {
        case ask

        var displayName: String { "Ask" }
    }


    /// Result of a mode pipeline. `retrieval` carries node IDs (resolved
    /// against the store at render time) so the list stays correct if a
    /// node was deleted between query and display. `ask` carries both
    /// the rendered text and the citation blocks used to build the
    /// prompt — the chip row reads from the same retrieval pass that
    /// produced the text so the two never disagree.
    enum QueryResponse: Sendable {
        case insight(String)
        case retrieval([String])
        case ask(text: String, citations: [BlockMatch], provider: String)
        case error(String)
    }

    /// One completed query+response pair. Errors are *not* appended —
    /// the transcript is meant to be a record of what the session
    /// produced, not what it tried and failed at. `citationNodeIDs`
    /// carries the source notes for Ask responses or the retrieved
    /// notes for Navigate / legacy-retrieval; empty for synthesis-only
    /// responses (Insight). Scope is captured per-exchange so a
    /// session that crossed scopes preserves which slice each turn
    /// drew from.
    struct LibrarianExchange: Identifiable, Sendable {
        let id: String
        let mode: Mode
        let scope: CanvasScope
        let query: String
        /// Synthesis text. Empty string for pure-retrieval responses
        /// where the "answer" is the node list itself.
        let responseText: String
        /// Cited or retrieved node IDs in rank order. Title resolution
        /// happens at transcript-build time so renamed nodes show
        /// their current title, not a frozen snapshot.
        let citationNodeIDs: [String]
        let timestamp: Date

        init(
            mode: Mode,
            scope: CanvasScope,
            query: String,
            responseText: String,
            citationNodeIDs: [String],
            timestamp: Date = Date()
        ) {
            self.id = UUID().uuidString
            self.mode = mode
            self.scope = scope
            self.query = query
            self.responseText = responseText
            self.citationNodeIDs = citationNodeIDs
            self.timestamp = timestamp
        }
    }

    /// Active mode — drives the mode-icon symbol in the expanded header
    /// and (in later commits) which pipeline runs on send. Defaults to
    /// `.ask`, matching the pre-c3 single-pipeline behavior.
    var activeMode: Mode = .ask

    /// Active scope — narrows retrieval to a slice of the corpus. Seeded
    /// from the host surface's scope at first mount (so a Librarian opened
    /// on a Collection canvas defaults to that collection). User can
    /// change it via the chip row above the input. Navigate + Ask honor
    /// this; Research / Provoke (still on the legacy pipeline) currently
    /// ignore it and will be brought in when each lands its own pipeline.
    /// ★ Review s69b — inside a turn started with `start` it is the scope the turn was asked in (`TurnScope`): a question
    /// that waited and runs after its chat was left reads its own chat's room, never the room opened meanwhile.
    var selectedScope: CanvasScope {
        get { TurnScope.current ?? shownScope }
        set { shownScope = newValue }
    }
    private var shownScope: CanvasScope = .corpus
    enum TurnScope { @TaskLocal static var current: CanvasScope? }

    /// Key of the host scope that last seeded `selectedScope`. The surface
    /// re-seeds on appear when the host scope changes, but leaves the
    /// user's explicit selection alone within the same host. Without this,
    /// every remount would clobber a manually-picked scope.
    var lastSeededHostKey: String? = nil

    /// User's in-flight query text, lifted into session state so the
    /// surface can be driven from outside (whisper inline-tap pre-load
    /// in a later commit) and so it survives surface remounts when the
    /// host view re-renders.
    var inputText: String = ""

    /// Instant-search query — independent of the mode pipeline's
    /// `inputText`. Drives the MATCHES section (and, in C2, RELATED)
    /// that takes over the transcript area while non-empty. Lives on
    /// state so a half-typed query survives surface remount.
    var searchText: String = ""

    /// Text-search matches in rank order. Stored as node IDs so a
    /// node renamed or deleted between query and render resolves
    /// against the live store (matches the `LibrarianExchange`
    /// pattern). Recomputed synchronously on every `searchText`
    /// change — text filter is O(nodes) and stays well under a
    /// frame for typical corpus sizes.
    /// One MATCHES result. `snippet` is set only for ENTRY-BODY hits (a pull
    /// quote built around the match); title/summary/tag hits leave it nil and
    /// the row shows the node summary. A node appears at most once (its highest
    /// tier).
    struct SearchMatch: Identifiable, Sendable {
        let id: String        // nodeID
        var snippet: String?
    }
    var searchMatches: [SearchMatch] = []

    /// Image (OCR) results — a SEPARATE section by INTENT: the user usually
    /// knows whether they're hunting typed text or something inside a picture.
    /// One row per matching gallery image; matched against
    /// `GalleryItem.analysis.recognizedText` with the same literal substring
    /// `contains` (substring is load-bearing — noisy OCR like "WARY PoPPINS"
    /// still has to be reachable via "poppins").
    struct SearchImageMatch: Identifiable, Sendable {
        let id: String          // GalleryItem.id, or "hero:<nodeID>" for a hero
        let nodeID: String
        let recognizedText: String
        let source: Source
        enum Source: Sendable {
            case gallery(entryID: String)   // the .imageVideo NodeItem.id (tile parentItem)
            case hero                        // renders from the node's coverImageRelativePath
        }
    }
    var searchImageMatches: [SearchImageMatch] = []

    /// Semantic-search results (RELATED): one row per entry, its best-ranked block's pull quote (live-27 (4e); was one
    /// row per block, so an entry could appear twice). Repopulated by `kickOffSemanticSearch`
    /// after a short debounce on each `searchText` change.
    struct SearchRelated: Identifiable, Sendable {
        let id: String        // blockID
        let nodeID: String
        let snippet: String
        let score: Float
    }
    var searchRelated: [SearchRelated] = []

    /// True from search kickoff until the semantic results land.
    /// Drives a subtle spinner next to the RELATED header so the user
    /// knows results are still arriving (typically resolves in
    /// 100-300ms after MATCHES).
    var searchSemanticInFlight: Bool = false

    /// In-flight debounce + embedding task. Cancelled on every new
    /// keystroke so only the latest query reaches `findRelevantBlocks`.
    /// `@ObservationIgnored` because the Observable macro otherwise
    /// emits init accessors that fight with the lazy-cancel pattern.
    @ObservationIgnored private var semanticSearchTask: Task<Void, Never>? = nil

    /// Last query response. Stays visible while the user types a new
    /// query; cleared at the start of the next `executeQuery` run.
    var response: QueryResponse? = nil

    /// True while a query is in flight against the language model.
    var isLoading: Bool = false

    /// True from streaming-request start until stream completion. Drives
    /// the shimmering "Thinking…" indicator and the per-token tail in
    /// `LibrarianSurface`. Distinct from `isLoading` because legacy
    /// non-streaming pipelines (Navigate, Research/Provoke classify) still
    /// set `isLoading` without ever entering streaming mode.
    var isStreaming: Bool = false

    /// Running buffer of streamed deltas for the in-flight Ask turn.
    /// Empty before the first token arrives and again after stream
    /// completion (text moves into `response` and `sessionHistory`).
    /// While non-empty during `isStreaming`, the surface renders the raw
    /// content with a blinking cursor.
    var streamingText: String = ""

    /// Snapshot of the user's query at the moment `executeQuery` fires.
    /// Lets the chat transcript render a pending bubble for the
    /// in-flight question while the model is still working — without
    /// it, the user's just-sent message would be invisible until the
    /// response lands and `appendExchange` adds the pair to history.
    /// Cleared when the pipeline completes (success, error, or
    /// retrieval no-match).
    var pendingQuery: String? = nil

    /// Completed exchanges in the current session. Appended in order
    /// by each pipeline on successful completion (errors are skipped).
    /// c6c: history is threaded back into Ask prompts so the model
    /// sees prior turns; compaction folds older turns into
    /// `compactedSummary` once `contextFillFraction` crosses the
    /// threshold, so this list represents the *uncompacted* tail.
    var sessionHistory: [LibrarianExchange] = []

    /// True whenever the user has an in-progress conversation worth
    /// preserving — uncompacted turns and/or a compacted summary
    /// from this session. Drives the session-aware posture rule: the
    /// surface refuses to collapse to the pill while a session is
    /// live, so a transcript can't be hidden behind the pill by an
    /// accidental tap or drag. (Gates on the same session-history signal
    /// the removed `endSessionFooter` used.)
    var hasActiveSession: Bool {
        !sessionHistory.isEmpty || compactedSummary != nil
    }

    /// Timestamp the current session began — set when the first
    /// exchange lands, cleared on `clearSession()`. Drives the session
    /// node's `createdAt` on save so the saved node anchors to when
    /// the user actually started, not when they tapped End.
    var sessionStartedAt: Date? = nil

    /// LLM-generated paragraph summarizing older session turns that
    /// were folded into a single block to keep prompt size in check.
    /// `nil` until the first compaction pass fires. Threaded into the
    /// next Ask prompt as an "Earlier in this session" preamble so the
    /// model retains the gist without paying the full token cost.
    var compactedSummary: String? = nil

    /// Number of original turns folded into `compactedSummary`. Surfaces
    /// to the model in the preamble ("compacted summary of N turns") so
    /// it knows roughly how much history is behind the summary, and is
    /// rendered into the save-transcript so the saved Node reflects the
    /// real session shape, not just the post-compaction tail.
    var compactedExchangeCount: Int = 0

    /// Node IDs cited or retrieved during the now-compacted turns.
    /// Preserved separately because `compactedSummary` is prose — we
    /// still want `provenance` on the saved Node to point at every
    /// referenced source across the full session.
    private var compactedCitationIDs: [String] = []

    /// Fill fraction that triggers a compaction pass before the next
    /// Ask turn fires. Picked to drain the ring well before the
    /// model's hard window (≈4096 tokens / 16k chars on a stock LM
    /// Studio Mistral), with enough margin that the post-compaction
    /// prompt still fits comfortably even if the summary runs long.
    static let compactionThreshold: Double = 0.85


    // MARK: - Instant search

    /// Recomputes `searchMatches` from the current `searchText` against
    /// node titles, summaries (substrate summary if present, else
    /// legacy summary), and tags. Empty query → empty matches.
    /// Match order: title hits before body hits, ties broken by the
    /// store's natural order (recency-favored). Case-insensitive
    /// substring; trims whitespace so trailing-space typing doesn't
    /// drop matches.
    /// ws-librarian-perf Part 1 — debounced wrapper around `updateSearchMatches`.
    /// The substring scan is O(nodes) on the main actor; running it on every
    /// keystroke was a typing-path cost. Empty query clears immediately (no
    /// lingering stale matches); otherwise debounce 120ms.
    private var searchMatchesTask: Task<Void, Never>?
    func scheduleSearchMatches(store: CorpusStore) {
        searchMatchesTask?.cancel()
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchMatches = []
            searchImageMatches = []
            return
        }
        searchMatchesTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            if Task.isCancelled { return }
            self?.updateSearchMatches(store: store)
        }
    }

    func updateSearchMatches(store: CorpusStore) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchMatches = []
            searchImageMatches = []
            return
        }
        let q = query.lowercased()
        // Three LITERAL tiers, in authorship order:
        //   1. TITLE       — user-authored AND navigational.
        //   2. ENTRY BODY  — what the USER actually wrote (notes, transcripts…).  ← NEW
        //   3. SUMMARY+TAGS — the summary is a MACHINE paraphrase of the node;
        //      ranking the paraphrase above the source inverts authorship. Today's
        //      order (summary before body) was never a considered ranking — entry
        //      bodies simply weren't searched, so the question never arose.
        // Stays literal: lowercased substring `contains`, NO scoring. MATCHES is
        // the instant half; RELATED is the strength-ranked one (two sections, two
        // jobs). A scored blend would also reorder on every keystroke — instability
        // on a surface the user watches change character by character.
        var titleHits: [SearchMatch] = []
        var bodyHits: [SearchMatch] = []
        var summaryTagHits: [SearchMatch] = []
        var imageHits: [SearchImageMatch] = []
        for node in store.hidingPrivate(store.nodes) {   // 1.1-C — private entries stay out of search unless shown
            if node.title.lowercased().contains(q) {
                titleHits.append(SearchMatch(id: node.id, snippet: nil))
            } else if let snippet = Self.bodyMatchSnippet(node: node, q: q, query: query) {
                bodyHits.append(SearchMatch(id: node.id, snippet: snippet))
            } else {
                let summary = (node.substrateSummary?.isEmpty == false ? node.substrateSummary! : node.summary)
                if summary.lowercased().contains(q) || node.tags.contains(where: { $0.lowercased().contains(q) }) {
                    summaryTagHits.append(SearchMatch(id: node.id, snippet: nil))
                }
            }
            // Images — scanned INDEPENDENTLY of the tier above (separate section
            // by intent). A node can be a title MATCH and also carry a picture
            // whose OCR matches, exactly as RELATED can co-occur with MATCHES.
            for item in node.items where item.type == .imageVideo {
                for media in item.mediaItems ?? [] {
                    if let text = media.analysis?.recognizedText,
                       text.lowercased().contains(q) {
                        imageHits.append(SearchImageMatch(
                            id: media.id, nodeID: node.id, recognizedText: text,
                            source: .gallery(entryID: item.id)
                        ))
                    }
                }
            }
            // Hero — ONLY a directly-picked hero (no gallery entry). DEDUPE: a
            // gallery-derived hero is already covered by its gallery item above,
            // so `directlyPickedHeroPath` returns nil for it → no second row.
            if node.directlyPickedHeroPath != nil,
               let text = node.heroAnalysis?.recognizedText,
               text.lowercased().contains(q) {
                imageHits.append(SearchImageMatch(
                    id: "hero:\(node.id)", nodeID: node.id, recognizedText: text, source: .hero
                ))
            }
        }
        searchMatches = titleHits + bodyHits + summaryTagHits
        searchImageMatches = imageHits
    }

    /// Scans a node's TEXTUAL entries for `q` and returns a pull quote built
    /// around the first match, else nil. Covers the entry types that carry text,
    /// read straight off the item model (NOT `AIService.extractContent`, which is
    /// the processNode path): `.text` content, `.audio`/`.video` transcript,
    /// `.link` title/preview, `.document` description. Reuses `pullQuote` —
    /// RELATED's snippet logic — so a hit inside a 900-word note shows the region
    /// around the term, not the summary.
    private static func bodyMatchSnippet(node: Node, q: String, query: String) -> String? {
        for item in node.countedItems {
            let text: String
            switch item.type {
            case .text:              text = item.content ?? ""
            case .audio, .video:     text = item.transcript ?? ""
            case .link:              text = [item.title, item.preview].compactMap { $0 }.joined(separator: " ")
            case .document:          text = item.description ?? ""
            case .image, .imageVideo, .rating, .field, .chats:
                text = ""   // no free text (image OCR is the separate section;
                            // .chats is a reference — no extraction in V1)
            }
            if !text.isEmpty, text.lowercased().contains(q) {
                return pullQuote(from: text, query: query)
            }
        }
        return nil
    }

    /// Kicks off the semantic RELATED pass for the current `searchText`.
    /// Cancels any in-flight task first so only the latest query
    /// reaches the embedder. Debounces ~150ms before embedding so a
    /// fast typist doesn't trigger N embedding calls per second; the
    /// total budget (debounce + embed + rank) targets the 100-300ms
    /// fast-follow window after MATCHES.
    ///
    /// One row per entry (live-27 (4e), `relatedRows`). No dedup against `searchMatches` —
    /// "this note's title matches" and "this passage is semantically
    /// related" are distinct signals worth showing separately.
    func kickOffSemanticSearch(store: CorpusStore) {
        semanticSearchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchRelated = []
            searchSemanticInFlight = false
            return
        }
        searchSemanticInFlight = true
        semanticSearchTask = Task { @MainActor [weak self, store] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            let matches = await store.findRelevantBlocks(query: query, topK: 10)
            if Task.isCancelled { return }
            guard let self else { return }
            self.searchRelated = Self.relatedRows(matches, node: { id in store.nodes.first(where: { $0.id == id }) }, query: query)
            self.searchSemanticInFlight = false
        }
    }

    /// RELATED rows from the block matches. live-27 (4e) — one row per entry, its best-ranked block: T's screenshots showed
    /// one entry twice with an identical snippet (two degenerate blocks of the same entry — bare bullets, < 20 chars — both
    /// fall back to its summary; distinct blocks of one entry were also listed separately by design). Pure (self-tested).
    static func relatedRows(_ matches: [BlockMatch], node: (String) -> Node?, query: String) -> [SearchRelated] {
        // One row per entry: its best-ranked block (the matches arrive best first; sorted again so it can't depend on that).
        var seen = Set<String>()
        let best = matches.sorted { $0.score > $1.score }.filter { seen.insert($0.nodeID).inserted }
        return best.map { match in
            // ws-related-scoring Change 2 — snippet floor + fallback (display
            // only; the match/ranking is unchanged). A degenerate matched
            // block (e.g. a bare "-" bullet, or a sub-20-char / punctuation-
            // only fragment) renders as a blank/dash body, so fall back to the
            // node's summary for the row text.
            let blockText = match.block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDegenerate = blockText.count < 20
                || !blockText.contains(where: { $0.isLetter || $0.isNumber })
            let snippet: String
            if isDegenerate,
               let node = node(match.nodeID) {
                let summary = (node.substrateSummary?.isEmpty == false ? node.substrateSummary! : node.summary)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                snippet = summary.isEmpty
                    ? Self.pullQuote(from: match.block.text, query: query)
                    : MarkdownPlain.label(summary)   // live-29 (B4)
            } else {
                snippet = Self.pullQuote(from: match.block.text, query: query)
            }
            return SearchRelated(
                id: match.block.blockID,
                nodeID: match.nodeID,
                snippet: snippet,
                score: match.score
            )
        }
    }

    /// Extracts a 1-2 sentence pull quote from `text` using
    /// `NLTokenizer(.sentence)`. Sentence with the most query-word
    /// hits wins; ties go to the earliest sentence so context order
    /// is preserved when nothing distinguishes them. Falls back to
    /// the first sentence when no overlap is found, and truncates at
    /// ~240 chars so row height stays bounded for very long sentences.
    /// A note's text without markup, and its sentences. Mac perf audit (2026-11-18, measured): search-as-you-type
    /// ran this for every matching entry on EVERY keystroke, on the main thread (81 % of 4.6 s of main-thread work
    /// over a seven-letter word; stalls to 626 ms on the Mac, 845 ms on the iPhone Simulator). The result depends
    /// only on the text, so it is kept per text: the first letter still pays once, the rest of the word doesn't.
    private static func plainSentences(_ text: String) -> (plain: String, sentences: [String], lowered: [String]) {
        quoteLock.lock()
        if let hit = quoteCache[text], !perfAB("nosearchcache") { quoteLock.unlock(); return hit }   // bench A/B
        quoteLock.unlock()
        let trimmed = MarkdownPlain.text(text).trimmingCharacters(in: .whitespacesAndNewlines)   // live-26 (3b): no markup
        var sentences: [String] = []
        if !trimmed.isEmpty {
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = trimmed
            tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
                let s = String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { sentences.append(s) }
                return true
            }
        }
        quoteLock.lock()
        if quoteCache.count > 1200 { quoteCache.removeAll(keepingCapacity: true) }
        let made = (plain: trimmed, sentences: sentences, lowered: sentences.map { $0.lowercased() })
        quoteCache[text] = made
        quoteLock.unlock()
        return made
    }
    private static var quoteCache: [String: (plain: String, sentences: [String], lowered: [String])] = [:]
    private static let quoteLock = NSLock()

    static func pullQuote(from text: String, query: String) -> String {
        let (trimmed, sentences, lowered) = plainSentences(text)
        guard !trimmed.isEmpty else { return "" }
        guard !sentences.isEmpty else { return Self.cap(trimmed) }

        let queryWords = query.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count > 2 }

        // The same choice as before (most query words; the earlier sentence on a tie), scored once per sentence
        // on its kept lowercased copy instead of lowercasing every sentence twice per comparison.
        guard !queryWords.isEmpty else { return Self.cap(sentences[0]) }
        var bestIdx = 0, best = -1
        for i in sentences.indices {
            let sc = queryWords.reduce(0) { acc, w in acc + (lowered[i].contains(w) ? 1 : 0) }
            if sc > best { best = sc; bestIdx = i }
        }
        return Self.cap(sentences[bestIdx])
    }

    private static func cap(_ s: String) -> String {
        if s.count <= 240 { return s }
        return String(s.prefix(240)) + "…"
    }

    // MARK: - Brief S — corpus-Ask retrieval (title context, follow-ups, pinning)

    /// One numbered retrieval candidate. `number` is the `[n]` the prompt and the
    /// citation chips use; it is assigned on FIRST appearance and then PRESERVED
    /// across turns (S2) so `[n]` means the same source turn to turn. `origin` feeds
    /// the S5 candidate log only.
    ///
    /// Brief AA — a candidate is EITHER a passage (block-level DEPTH) or a card
    /// (node-level BREADTH). ONE numbered list holds both, so `[n]` is continuous
    /// across the prompt's NOTES and PASSAGES sections and the S2 carry unions the
    /// two kinds.
    /// Brief BN3 — a whole entry READ IN FULL (the "find, then read" surface). `text` is the
    /// entire entry (every block joined in order — exactly the D_whole packet Brief BJ proved
    /// answers the lab question completely), OR — when the entry alone exceeds the model-derived
    /// budget — that entry's best passages, with `partial == true` so the prompt tells the model
    /// the read is partial. One per node; because the read unit is whole blocks, a partial read
    /// never truncates mid-row (the exact failure BJ traced to the ≤3/node fragment path).
    struct EntryRead: Sendable {
        let nodeID: String
        let title: String
        let text: String
        /// The entry's aggregate rank score (sum of its passage scores) — for ordering + the trace.
        let score: Float
        /// True → the whole entry didn't fit the budget; `text` is its best passages, prompt says so.
        let partial: Bool
    }

    struct NumberedCandidate: Sendable {
        enum Origin: String, Sendable { case carried, new, pinned }
        enum Payload: Sendable {
            case passage(BlockMatch)
            case card(CardMatch)
            /// Brief BN3 — a whole entry read in full (or its best passages, when `partial`).
            case entry(EntryRead)
        }
        let number: Int
        var payload: Payload
        var origin: Origin

        var nodeID: String {
            switch payload {
            case .passage(let m): return m.nodeID
            case .card(let c):    return c.nodeID
            case .entry(let e):   return e.nodeID
            }
        }
        var score: Float {
            switch payload {
            case .passage(let m): return m.score
            case .card(let c):    return c.score
            case .entry(let e):   return e.score
            }
        }
        var isCard: Bool { if case .card = payload { return true } else { return false } }
        /// Brief BN3 — a whole-entry read-in-full candidate (the READ mode's surface).
        var isEntryRead: Bool { if case .entry = payload { return true } else { return false } }
        /// Brief BN3 — the read entry didn't fully fit → `text` is its best passages, prompt marked partial.
        var isPartialRead: Bool { if case .entry(let e) = payload { return e.partial } else { return false } }
        /// Brief BN1 — the item's own text length (a passage's block text, a card's gist, a full
        /// entry's whole text), for the `-LibrarianTrace` packet dump.
        var charCount: Int {
            switch payload {
            case .passage(let m): return m.block.text.count
            case .card(let c):    return c.gist.count
            case .entry(let e):   return e.text.count
            }
        }

        /// Stable de-dup / carry identity: a passage's blockID, a card's node id
        /// (`card:`-prefixed), a full-entry read's node id (`full:`-prefixed) — so a card, a
        /// passage, and a full read of the same node never collide, and a follow-up that re-reads
        /// the same entry keeps its `[n]`.
        var identity: String {
            switch payload {
            case .passage(let m): return m.block.blockID
            case .card(let c):    return "card:\(c.nodeID)"
            case .entry(let e):   return "full:\(e.nodeID)"
            }
        }
    }

    /// Brief AA2 — whether this turn's retrieval looks like a LOOKUP (concentrated:
    /// a strong passage backed by a second passage from the same node) or a SURVEY
    /// (everything else). Set by result SHAPE, never by classifying the question
    /// (T's ruling: no question classifier). Drives the passage/card budget split.
    enum RetrievalShape: String, Sendable {
        case lookup, survey
        /// AA2 budgets. Lookup leans on passages (depth); survey leans on cards (breadth).
        var passageBudget: Int { self == .lookup ? 8 : 4 }
        /// Brief BU3 — a SURVEY sends ≤ 8 card one-liners (was 30). Measured on the real path: a
        /// "my thoughts on technology" turn shipped THIRTY-ONE card summaries, which buries the
        /// user's own entries in a wall of weak neighbours and (with the old ranking) let a saved
        /// Wikipedia article lead. A survey's job is to FIND, so a shortlist is the product; the
        /// entries that matter then get READ. `.lookup` keeps its wider net (12) — it feeds a read.
        var cardBudget: Int { self == .lookup ? 12 : 8 }
    }

    struct ShapeVerdict: Sendable {
        let shape: RetrievalShape
        let topPassage: Float
        let topNodeDup: Int
        let dupOwnNote: Bool
    }

    /// The full numbered candidate list handed to the model on the PREVIOUS
    /// corpus-Ask turn, kept so the next turn can carry it forward (S2). Keyed by
    /// `carriedChatID`: when the live chat's id changes (New / switch / reset) the
    /// carry is dropped — a fresh conversation starts numbering at 1.
    @ObservationIgnored private var carriedCandidates: [NumberedCandidate] = []
    /// F4 — set by the dated path when a "lately" window held nothing (the turn line and the scope note say so).
    @ObservationIgnored var turnLookedAcross: String? = nil
    @ObservationIgnored private var carriedChatID: UUID? = nil

    /// S5 — one record per corpus-mode turn (turn index, embedder query, each
    /// candidate). Subsystem/category per the brief; logs in DEBUG and Release.
    private static let candidateLog = Logger(subsystem: "com.doctorpresident.airpad", category: "librarian")

    /// AC2 — the last 10 S5 turn records (scope, empty, shape, per-candidate rows),
    /// kept IN MEMORY so Settings → "Copy Librarian log" can put them on the
    /// clipboard. RELEASE-visible (T diagnoses on TestFlight, where os_log isn't
    /// readable — [[testflight-print-dead-channel]]), so no `#if DEBUG`.
    private(set) static var recentCandidateLog: [String] = []
    private static let recentCandidateLogCap = 10

    /// Live Ask entry — retrieval-INFORMED, NO mode routing (Part 2). ALWAYS
    /// retrieves and hands the top passages to the model under ONE honest-framing
    /// prompt ("these came from your notes by similarity search and may not be
    /// relevant — use and cite any that help, otherwise answer normally"). The
    /// MODEL judges relevance; we never pre-select a "grounded" vs "open" answer
    /// from a score, so a general-knowledge question can no longer be refused for
    /// lack of a matching passage (BUG 7).
    ///
    /// `minRelevanceScore` is now a budget/inclusion control — don't spend a small
    /// local model's context on sub-bar passages — NOT a correctness switch (it
    /// still gates the RELATED surface). Every included passage is a *candidate*
    /// source; `ChatSession.send` keeps only the ones the answer actually cites
    /// inline, so a turn that ignores the passages can't show phantom sources.
    /// LibrarianState owns retrieval + prompt construction; the composed turn is
    /// handed to the dumb `ChatSession` streaming lane (which owns the transcript).
    func groundedSend(query rawQuery: String, store: CorpusStore, chat: ChatSession) async {
        // ★ Review s69 (finding 1) — a Librarian turn always runs bound to the chat it is asked in (`startTurn` binds it; a
        // caller that didn't is bound here).
        await chat.ensureBound("Ask") { await self.groundedSendBound(query: rawQuery, store: store, chat: chat) }
    }
    private func groundedSendBound(query rawQuery: String, store: CorpusStore, chat: ChatSession) async {
        // Librarian rebuild step 1 — the pill is saved with the chat: a chat that has a General / Library choice turns the
        // setting to it; a new chat takes the setting (the last choice) as its own.
        bindChat(chat)
        #if DEBUG
        // Walk-away probe — hold the turn's preparation (as a slow library read or search would) so the user can leave
        // before the request exists (rule 1's "first step" case).
        let prep = UserDefaults.standard.double(forKey: "WalkAwayProbePrepDelay")
        if prep > 0 { try? await Task.sleep(for: .seconds(prep)) }
        #endif
        // Cloud keys first cut (P1) — a turn Claude answers is built with private entries hidden from EVERY read path
        // (`CloudBoundary.building`, read by `CorpusStore.privateShowing`), whatever "Show private" says.
        if case .anthropic = ModelRouter.active {
            await CloudBoundary.$building.withValue(true) {
                await groundedSendTurn(query: rawQuery, store: store, chat: chat, cloud: true)
            }
        } else {
            await groundedSendTurn(query: rawQuery, store: store, chat: chat, cloud: false)
        }
    }

    private func groundedSendTurn(query rawQuery: String, store: CorpusStore, chat: ChatSession, cloud: Bool) async {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        ChatCopies.sweep(chat, store: store)   // Part E — copies the user took back, or now Private / deleted, are out first
        // ★ Fix-up 3 (item 2.1; T's ruling 12-29 ~23:29; notice fix) — nothing is left out before he has ANSWERED the notice: a
        // Claude question that would leave messages out because of a Private entry whose notice is unanswered is not sent.
        // The turn ends here (nothing read or sent; the one-answer slot is free again) and the question waits on the chat
        // (`ChatSession.holdForNotice`) beside the choice card over the composer: Keep going / Un-mark the entry send it as a
        // new Ask; Start a new chat, or leaving the chat, gives it back to the field. The test is the leave-out's own
        // (`ChatCopies.unansweredLeaveOut` → `ChatSession.claudePrivateTouch`), so a leave-out can't go unannounced.
        if cloud, !query.isEmpty {
            let unanswered = ChatCopies.unansweredLeaveOut(chat, store: store)
            if !unanswered.isEmpty {
                #if DEBUG
                // Self-tests that drive turns with no screen (CloudKeys' parts, the canary) answer "Keep going" by themselves.
                let auto = UserDefaults.standard.string(forKey: "PrivateNoticeAuto") == "keep"
                #else
                let auto = false
                #endif
                if auto {
                    for e in unanswered { ChatCopies.choose(chat, entry: e, remove: false) }
                } else if chat.inParkedTurn {
                    // R2-4 — a re-ask's exchange goes back into its own chat (and is cut as that chat is); R2-5 — ↻'s choice goes.
                    chat.restoreReaskRemoved()
                    ChatCopies.sweep(chat, store: store)
                    #if DEBUG
                    if !ChatSession.debugFx3Review2Old { _ = chat.takePendingWithoutLibrary() }
                    #else
                    _ = chat.takePendingWithoutLibrary()
                    #endif
                    return   // the chat was left before its question got here: nothing is sent, and no card in another chat
                } else {
                    chat.holdForNotice(query, entries: unanswered,
                                       resend: { [weak self, weak chat] q in
                                           guard let self, let chat else { return false }
                                           return self.startAsk(q, store: store, chat: chat)
                                       },
                                       giveBack: { [weak self] q in
                                           guard let self else { return }
                                           #if DEBUG
                                           if ChatSession.debugFx3ReviewOld { if self.inputText.isEmpty { self.inputText = q }; return }
                                           #endif
                                           // ★ Review fix (fx3 #4) — words already typed stay: the question goes after them, on a new line.
                                           let typed = self.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                                           if typed.isEmpty { self.inputText = q } else if typed != q.trimmingCharacters(in: .whitespacesAndNewlines) { self.inputText += "\n" + q }
                                       },
                                       sweep: { [weak chat] in   // R2-3 — a restored exchange is cut as the chat is
                                           guard let chat else { return }
                                           ChatCopies.sweep(chat, store: store)
                                       })
                    return
                }
            }
        }
        chat.clearReaskRemoved()   // review fix fx3 #3 — past the notice: a re-ask's old answer stays replaced
        let askWithoutLibrary = chat.takePendingWithoutLibrary()   // fix-up 1 (review #1) — a re-ask of "Ask without them"
        guard !query.isEmpty else { return }
        // ★ Brief BU1 — CLAIM the re-send entry points (Retry, ↻) for THIS pipeline. Without it they
        // fell through to `ChatSession.send(_ raw:)`, a plain chat: a retry of a failed Library turn
        // came back *"I can't review your lab test results directly…"* with no footer and no chips —
        // T's reported symptom, and nothing to do with retrieval. Re-installed every turn so it always
        // closes over the live store; `[weak chat]` so the session can't retain itself.
        installResendHandler(chat: chat, store: store)
        chat.thinkEnabled = thinkEnabled // Phase 2: the Librarian's per-session Thinking toggle → the Host
        pendingWebSearchOffer = nil      // Brief AI5 — any fresh send clears a stale web-search offer
        pendingReadInFullOffer = nil     // Brief BS3 — a fresh send clears a stale "Read … in full?" offer
        chat.prefillNotice = nil         // Brief BW5 — start clean; the corpus branch sets the "Reading…" line
        // Brief BT3 — record the routing MODE (corpusAware) for EVERY turn to the Release-visible
        // "Copy Librarian log" (device diagnosis on TestFlight, where os_log isn't readable). Three
        // builds argued turn 1 "is routed" while T saw no footer; this makes the first turn's actual
        // path unambiguous — a `[turn] corpusAware=false` line = the General path (no read/footer).
        let userTurnNo = chat.messages.filter { $0.role == .user }.count + 1
        Self.logTurnEntry(turnNo: userTurnNo, corpusAware: corpusAware, scope: selectedScope, query: query, store: store)
        // Sweep 2a — the Librarian recorder (testing builds, off unless switched on): one record per turn, closed on
        // every way out of this function.
        LibRec.begin()
        defer { LibRec.end() }
        recordTurnStart(query: query, turnNo: userTurnNo)

        // Sweep 2b · 1d (news route a) + 1e (decisions 2026-11-21) — a question about the Librarian itself ("Can you search
        // the web?", "What can you do?") is the APP's to answer, from real settings, in both modes: never searched, never
        // the model's guess, no model call.
        if LibrarianSelfQuestion.matches(query) {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "app-self", retry: false, store: store)
            chat.appendAppAnswer(userText: query, text: await selfAnswerText(), kind: "self")
            return
        }
        // Fix-up 2 (E, F23) — asked to save, add or change something in the library: the app says plainly it can't yet.
        if LibrarianActionRequest.matches(query) {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "app-cant-act", retry: false, store: store)
            chat.appendAppAnswer(userText: query, text: LibrarianActionRequest.answer, kind: "cant-act")
            return
        }
        // Vision — the picture attached in the composer goes with this question.
        let attached = await takeAttachedPicture(cloud: cloud)
        // Chat remembers (Parts B–D) — every Claude question is one kind of turn: the chat carried whole, the first pass
        // for what the question plainly needs, Claude's own tools for the rest. No modes (Part C).
        if cloud {
            await claudeChatTurn(query: query, store: store, chat: chat, attached: attached, askWithoutLibrary: askWithoutLibrary)
            return
        }
        // Librarian rebuild step 6 (open point 4) — a question with a file attached is about the file: no retrieval, no web
        // search. The file's text goes, cut to the model's room with a line saying so.
        if let document = takeAttachedDocument() {
            let model = document.turnText(maxChars: documentRoom(cloud: false, query: query)) + "\n\nQuestion: " + query
            let system = privateSystemPrompt + ModelDocument.systemLine + (attached.map { Self.pictureSystemLine([$0]) } ?? "")
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "file-text", retry: false, store: store)
            await chat.send(displayText: query, modelText: model, systemPrompt: system, citations: nil,
                            packetReads: [], pictures: attached.map { [$0] } ?? [], attachedFile: document.summary)
            return
        }

        // ★ Part C (T 11-20 "Library / General modes go. One Librarian; the two switches are permissions"; design note §6)
        // — a small model's question, in this order, with no new model call: the app's own answers and an attached file
        // (above); an attached picture; library off; plain words asking to search the web; the phone's search; then the
        // web or a plain answer. Never library material and web results in one request.
        // An attached picture is about the picture: the model looks at it and answers (no retrieval, no web search).
        if let attached {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "picture", retry: false, store: store)
            await chat.send(displayText: query, modelText: query,
                            systemPrompt: privateSystemPrompt + Self.pictureSystemLine([attached]),
                            citations: nil, pictures: [attached])
            return
        }
        let libOn = libraryOn(chat) && !askWithoutLibrary && !skipLibraryOnce
        let webInstead = skipLibraryOnce
        skipLibraryOnce = false
        if !libOn {
            // Library off: nothing new is read. A question that reaches for an entry the chat doesn't hold gets the app's
            // notice alone (a small model would invent the note) and no model call.
            // Plain words asking for the web (news, "search …") go to the web with the library off, whatever they name.
            let wantsWeb = Self.looksLikeSearchIntent(query) && WebSearchBackend.isEnabled
            if !webInstead, !askWithoutLibrary, !wantsWeb,
               await questionReachesLibrary(query: query, store: store, held: heldEntries(chat, store: store)) {
                Self.logGeneralTurn(query: query, scope: selectedScope, tool: "library-off-notice", retry: false, store: store)
                chat.appendLibraryNotice(userText: query, text: ChatSession.libraryOffNoticeText, note: ChatSession.libraryOffNoticeNote)
                return
            }
            await webOrPlainTurn(query: query, store: store, chat: chat)
            return
        }
        // Plain words asking to search the web, no entry named, web on: a web turn.
        if Self.looksLikeSearchIntent(query), WebSearchBackend.isEnabled,
           Self.pinnedNodeIDs(question: query, nodes: store.nodes(in: selectedScope)).isEmpty,
           Self.titleMatchedEntryIDs(question: query, nodes: store.nodes(in: selectedScope)).isEmpty,
           entryChosenForNext?.chatID != chat.id {
            await webOrPlainTurn(query: query, store: store, chat: chat)
            return
        }

        // The phone's search (Brief BN2 read-vs-survey), the numbered candidate list (BN3 read-in-full within a
        // model-derived budget; S2 carry, S3 pin), then the library turn with the read/skim receipt (BN5).
        let (candidates, empty, receipt) = await corpusCandidates(query: query, store: store, chat: chat)
        // Nothing matched and the question isn't about the user's own things: the web sorter decides, else a plain answer
        // ("No matching entries" only when the question was about their own things).
        if empty, lookupNothingFound == nil, !Self.looksLikeOwnershipQuestion(query) {
            await webOrPlainTurn(query: query, store: store, chat: chat)
            return
        }

        // live-29 (1b) — nothing in the room names what the question asks about: the app says so itself (and where the
        // entries are, if the Sample Library has them). No model call — an unrelated survey is what a model misreads.
        if let nothing = lookupNothingFound {
            lookupNothingFound = nil
            #if DEBUG
            GauntletTap.shared.notePlan(mode: "none", readNodeIDs: [], candidates: [], cardCount: 0, passageCount: 0,
                                        packetChars: 0, estTokens: 0, windowTokens: ModelRouter.contextWindowTokens,
                                        budgetChars: askContextCharBudget(), alwaysCite: [])
            #endif
            chat.appendLibraryNotice(userText: query, text: nothing)
            return
        }

        // ★ Brief BU1 — ONE plan for the grounded turn (READ, SURVEY, or EMPTY), built by the single
        // `makeTurnPlan` constructor. Every entry point reaches HERE (composer, the "Read it in full"
        // offer re-ask, and Retry/↻ via `resendHandler`), and hands the SAME plan's fields to the ONE
        // `chat.send` below — so the packet, the request, the chips, and the receipt cannot drift
        // apart (T's log: a 16,337-char read chosen, then a request sent without it).
        let window = ModelRouter.contextWindowTokens
        // Cache-friendly follow-ups: an entry already sent in full by a packet the history will replay is pointed
        // back to, and the turn keeps the previous turn's system prompt. Only right after a Library turn (a General
        // turn in between has its own prompt — the cached prefix is gone anyway).
        var plan = makeTurnPlan(query: query, candidates: candidates, empty: empty, receipt: receipt, store: store)
        var replayFrom: UUID? = nil
        let carry = Self.carriesChat
        if carry {
            // Part F (4.3) — every library packet the chat sent goes back whole (the set-aside rule keeps it in the room); an
            // entry already sent in full by one of them is pointed back to instead of sent again.
            let carried = chat.carriedPackets(reserveChars: plan.systemPrompt.count + 4_000, windowTokens: window)
            if !carried.isEmpty {
                let reuse = makeTurnPlan(query: query, candidates: candidates, empty: empty, receipt: receipt, store: store,
                                         previous: (carried, plan.systemPrompt))
                let sent = chat.carriedPackets(reserveChars: reuse.systemPrompt.count + reuse.modelText.count, windowTokens: window)
                if reuse.reusedEntries > 0, reuse.reusedHeaders.allSatisfy({ h in sent.contains { $0.contains(h) } }) { plan = reuse }
            }
        } else if let prev = chat.lastLibraryTurn() {
            let threadPackets = chat.replayedPackets(from: prev.threadStart, reserveChars: plan.systemPrompt.count + 4_000, windowTokens: window)
            let reuse = makeTurnPlan(query: query, candidates: candidates, empty: empty, receipt: receipt, store: store,
                                     previous: (threadPackets, prev.systemPrompt))
            // The reused text must really be in the history this request sends (same derivation as ChatSession.send).
            let sent = chat.replayedPackets(from: prev.threadStart, reserveChars: reuse.systemPrompt.count + reuse.modelText.count, windowTokens: window)
            if reuse.reusedEntries > 0, reuse.reusedHeaders.allSatisfy({ h in sent.contains { $0.contains(h) } }) {
                plan = reuse; replayFrom = prev.threadStart
            }
        }
        #if DEBUG
        // The gauntlet asserts the BU1 invariants against the very object that ships.
        debugLastTurn = plan
        // Brief CH-0 — Gauntlet v2 tap: the route + the packet's numbered entries for this turn.
        GauntletTap.shared.notePlan(mode: plan.mode, readNodeIDs: plan.readNodeIDs, candidates: plan.citations ?? [],
                                    cardCount: plan.cardCount, passageCount: plan.passageCount,
                                    packetChars: plan.packetChars, estTokens: plan.estTokens,
                                    windowTokens: plan.windowTokens, budgetChars: plan.budgetChars,
                                    alwaysCite: plan.alwaysCiteIndicesList)
        // Brief BN1 — `-LibrarianTrace` (Release-inert): dump the exact Ask packet, sourced from the plan.
        if ProcessInfo.processInfo.arguments.contains("-LibrarianTrace") { logTrace(plan: plan, candidates: candidates) }
        #endif
        // Brief BW5 — the "Reading <Title>…" / "Skimming your library…" line shown until the first token.
        if LibRec.isOn { Self.recordPacket(plan: plan, candidates: candidates) }
        chat.prefillNotice = plan.prefillNotice()
        if plan.mode == "read", plan.reusedEntries == 0 { chat.prefillSampleChars = plan.systemPrompt.count + plan.modelText.count }
        // live-29 (1b) — the absence guard: entries in this room name what was asked about, so an answer that still says
        // there are none is replaced by the list of what was found (best first, as routed).
        var absenceGuard: AbsenceGuard? = nil
        if let subject = lookupSubject, !lookupFoundIDs.isEmpty, let chips = plan.citations {
            var seen = Set<String>()
            let found = lookupFoundIDs.compactMap { id -> ChatSession.Message.Citation? in
                guard !seen.contains(id), let c = chips.first(where: { $0.nodeID == id }) else { return nil }
                seen.insert(id); return c
            }
            if !found.isEmpty { absenceGuard = AbsenceGuard(subject: subject, found: found) }
        }
        LibRec.set("absenceGuardArmed", .bool(absenceGuard != nil))
        // The entries this packet carries ("What it read"; the sidecar, and a later Claude turn's history).
        var seenRead = Set<String>()
        let packetReads: [CloudReadEntry] = candidates.compactMap { c in
            guard seenRead.insert(c.nodeID).inserted else { return nil }
            return CloudReadEntry(nodeID: c.nodeID, title: store.nodes.first { $0.id == c.nodeID }?.title ?? "")
        }
        // Vision — a model that can see also gets the pictures in the entries this packet read (and the attached one).
        let pictures = await turnPictures(attached: nil,
                                          readFirst: candidates.filter(\.isEntryRead).map(\.nodeID),
                                          others: candidates.map(\.nodeID), store: store, cloud: false)
        var turnContext = planContext(query: plan.displayText, candidates: candidates, store: store) ?? PlanContext()
        turnContext.fullReadIDs = Array(Set(candidates.filter(\.isEntryRead).map(\.nodeID)))
        await chat.send(displayText: plan.displayText, modelText: plan.modelText + Self.pictureNote(pictures.shown, available: pictures.available),
                        systemPrompt: plan.systemPrompt + Self.pictureSystemLine(pictures.shown), citations: plan.citations,
                        alwaysCiteIndices: plan.alwaysCiteIndices, readReceipt: plan.readReceipt, replayFrom: replayFrom,
                        absenceGuard: absenceGuard, packetReads: packetReads, pictures: pictures.shown,
                        picturesAvailable: pictures.available, scopeNote: turnScopeNote,
                        planContext: turnContext, carry: carry && plan.mode != "empty")
        // Brief AI5 — Library mode never searches, but when the EMPTY room meets a current-information
        // question the app OFFERS the web under the answer (App UI only — never model text/citation).
        // Set after the answer commits; the surface renders the offer bar, tapping it flips to General
        // + re-sends (AI4). Only the empty branch: a grounded read/survey answered from the notes.
        if empty, Self.looksLikeSearchIntent(query) { pendingWebSearchOffer = query }
        LibRec.set("offers", .row([("web", .bool(pendingWebSearchOffer != nil)), ("readInFull", .bool(pendingReadInFullOffer != nil))]))
        #if DEBUG
        // Brief CH-0 — `-GauntletSynthOffer YES`: BU2 case 4 must exercise the offer's RE-ASK even when
        // no offer fired (its firing is embedding-dependent and the Sim's CPU-BGE rarely clears it).
        // Same synthesis as the store gauntlet: the survey's LEADING OWN entry (never a saved article).
        if UserDefaults.standard.bool(forKey: "GauntletSynthOffer"), plan.mode == "survey", pendingReadInFullOffer == nil,
           let lead = plan.cardNodeIDs.compactMap({ id in store.nodes.first(where: { $0.id == id }) })
                .first(where: { $0.cardProvenance().kind != .savedLink }) {
            pendingReadInFullOffer = ReadInFullOffer(query: query, nodeID: lead.id, title: lead.title)
            NSLog("[GauntletTap] synthesized Read-in-full offer → '%@'", lead.title)
        }
        #endif
    }

    #if DEBUG
    /// `-SearchWriterSelfTest` — the web turn itself, on the scripted server model.
    func debugWebOrPlainTurn(query: String, store: CorpusStore, chat: ChatSession) async {
        await webOrPlainTurn(query: query, store: store, chat: chat)
    }
    #endif

    /// Part C — a small model's question that isn't a library turn: the web (the app's sorter decides when to search,
    /// with the user's key) or a plain answer from the model's own knowledge. Was the General path.
    private func webOrPlainTurn(query: String, store: CorpusStore, chat: ChatSession) async {
        // ★ Private mode. REMOTE endpoint → agentic web-search loop (the tool
        // schema is attached and the model may call web_search / fetch_url). FM
        // → plain chat with NO tools (different tool API, not the near-term
        // target — behaves exactly as before). A non-tool remote model simply
        // never calls a tool and answers normally, so this degrades silently.
        // The agentic web-search loop runs over a direct .ollama endpoint OR the sealed .host
        // pairing (previously .ollama-ONLY — which is why web search never worked over a paired
        // Host). FM has no tool API → plain chat.
        let toolCapable: Bool
        switch ModelRouter.active {
        case .ollama, .host: toolCapable = true
        default:
            #if DEBUG
            toolCapable = ChatSession.debugScriptedAgent != nil   // -SearchWriterSelfTest: the scripted server model
            #else
            toolCapable = false
            #endif
        }
        // N12 (T 2026-11-18) — no web search and a time-sensitive question (today's news): the app says so plainly, on
        // every route. Wikipedia never stands in for it (it read an album's article for "What are today's top stories?").
        if !WebSearchBackend.hasKey, WebGrounding.isTimeSensitive(query) {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "none-news", retry: false, store: store)
            chat.appendWebSearchKeyNotice(userText: query, news: true)
            return
        }
        guard toolCapable else {
            // live-29 (B5) — Apple Intelligence + web: the APP searches (`AppleWebGrounding`) — the same rule, switch and
            // "Web search is off" as the Host path; the on-device model only reads the numbered results.
            // live-30 (A1) — a real follow-up question to an answer that searched is searched again (not "thanks").
            let followUpRule = !AppleWebGrounding.live29 && AppleWebGrounding.lastAnswerSearched(chat) && AppleWebQuery.isFollowUpQuestion(query)
            if AppleWebGrounding.shouldSearch(query, searchIntent: Self.looksLikeSearchIntent(query)) || followUpRule {
                if WebSearchBackend.hasKey {
                    Self.logGeneralTurn(query: query, scope: selectedScope, tool: "app-apple-search", retry: false, store: store)
                    await appleWebSend(query: query, chat: chat)
                    return
                }
                // live-32 (2) — no search key: Wikipedia alone grounds a factual or current-state question (keyless);
                // the "add a key" notice only when Wikipedia has nothing for it.
                if WikipediaGrounding.isOn, await appleWebSend(query: query, chat: chat, webKey: false) {
                    Self.logGeneralTurn(query: query, scope: selectedScope, tool: "app-wikipedia", retry: false, store: store)
                    return
                }
                if Self.looksLikeSearchIntent(query) {
                    Self.logGeneralTurn(query: query, scope: selectedScope, tool: "none", retry: false, store: store)
                    chat.appendWebSearchKeyNotice(userText: query)
                    return
                }
            }
            // FM (no tool API) → plain private chat, exactly as before.
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "none", retry: false, store: store)
            await chat.send(displayText: query, modelText: query,
                            systemPrompt: privateSystemPrompt, citations: nil, generalKnowledge: true)
            return
        }

        // Brief AF1 + AF3 — the APP owns the no-key state, not the model. With NO
        // Brave key there is no working web tool, so we must NOT declare it or hint
        // at it (AF1: "declare nothing, say nothing about search"):
        //   • a search-intent message → the app answers in ONE line pointing at
        //     Settings, and NO model call is made (AF3);
        //   • any other message → a plain private chat with the tool-free prompt,
        //     so the model never advertises a capability it can't use.
        guard WebSearchBackend.hasKey else {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "none", retry: false, store: store)
            if WikipediaGrounding.isOn,
               WebGrounding.hostPrefetch(query, searchIntent: Self.looksLikeSearchIntent(query),
                                         lastAnswerSearched: AppleWebGrounding.lastAnswerSearched(chat)).prefetch != "none",
               await appleWebSend(query: query, chat: chat, webKey: false) {
                // live-32 (2) — no search key: Wikipedia alone grounds a factual or current-state question (keyless),
                // through the app-routed turn the Apple path uses (the passage in the turn, the search row, [n] chips);
                // the "add a key" notice only when Wikipedia has nothing for it.
            } else if Self.looksLikeSearchIntent(query) {
                chat.appendWebSearchKeyNotice(userText: query)
            } else if Self.carriesChat, chat.messages.contains(where: { $0.role == .user && $0.modelText != nil }) {
                // Part F (4.3; design §5) — a plain question in a chat that read entries: the chat goes with what it read,
                // behind the same opening (the library is not opened for it).
                await chat.send(displayText: query, modelText: query, systemPrompt: smallOpening, citations: nil,
                                generalKnowledge: true, carry: true)
            } else {
                await chat.send(displayText: query, modelText: query,
                                systemPrompt: hostPrivateSystemPrompt, citations: nil, generalKnowledge: true)
            }
            return
        }

        // The search switch (T 12-28) — the answering model's setting is "the model writes its own" (and the question is not
        // an explicit "Search the web for …"): AirPad runs no search before the model answers and none of the word rules
        // below apply (no app search, no nudge, no app-written query, no "can't search" pre-empt). The model gets the
        // same prompt and the web tools and decides; every search it makes goes through the Private check
        // (`ToolExecutor.execute`). "AirPad runs it" (the default up to 27B) continues below, unchanged.
        var searchProvider = ModelRouter.active
        #if DEBUG
        if ChatSession.debugScriptedAgent != nil { searchProvider = .ollama(endpoint: "http://127.0.0.1:9") }
        #endif
        // s68 review — the answering model is resolved ONCE, the way the request names it, and handed to both the switch and
        // the request (`sendWithTools(model:)`) and to the "can't search" check: the three can't name different models.
        let answering = await SearchWriterStore.shared.answering(searchProvider)
        // ★ Fix-up 3 · 1.10 — in a chat holding a Private entry the model is given no web tools, so "the model writes its
        // own" can't apply: the turn goes AirPad's way (his ask, or AirPad's rule), with only the words he typed.
        let privateInChat = !(await chat.localPrivateInFront()).isEmpty
        if !privateInChat, SearchWriterStore.shared.modelWritesSearch(query: query, answering: answering) {
            #if DEBUG
            WebTrace.shared.beginTurn(query)
            WebTrace.shared.note("plan", ["prefetch": "none", "writer": "model"])
            #endif
            let didRetry = await chat.sendWithTools(displayText: query, systemPrompt: toolChatSystemPrompt,
                                                    executor: WebSearchBackend.make(), forceWebSearch: false, prefetch: .none,
                                                    model: answering?.wireModel)
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "model-writes", retry: didRetry, store: store)
            return
        }

        // Key present → the agentic tool loop. It steers with the tool-aware prompt
        // (real date + "trust the live results, don't hedge") — NOT the plain private
        // prompt, which told the model to answer "from your own knowledge" (the bug).
        //
        // Brief AI4 — the APP decides when to search. A current-information question
        // (`looksLikeSearchIntent`) REQUIRES the web tool for THIS turn; every other
        // question leaves it merely declared (the model's judgment, as before).
        // `tool_choice` is verified INERT on this stack (curl'd on this Mac: Ollama
        // 0.13.2 ignores it on BOTH `/api/chat` and `/v1/chat/completions`, and the
        // Host decode-struct drops the field before it reaches Ollama), so "require"
        // is a NUDGE appended to the model turn — `sendWithTools(forceWebSearch:)`.
        // That call also runs the refusal guard (a no-tool "I can't access the web"
        // answer on an intent turn → ONE web retry), returning whether it fired.
        // live-27 (3) — a request about the current state of the world (who holds an office, who is living, the
        // latest, this year — make / list / table requests included) is searched too.
        // CH Session 2 (T 2026-10-08) — the APP searches before the model answers: a current-information
        // question is searched; a factual question is searched AND its top result read (page text, not just
        // snippets). Anything else stays the model's call (and is labelled general knowledge if it doesn't search).
        // live-31 (3) — the same rule as the Apple path (T: a presidents / causes-of-death list came back unsearched,
        // missing a president who died after the model's training): deaths and recent years count as current state,
        // a real follow-up to an answer that searched is searched again, and the query is the app's — the A1
        // standalone rewrite for a follow-up, the year rule — with the results handed over IN the turn.
        let plan = WebGrounding.hostPrefetch(query, searchIntent: Self.looksLikeSearchIntent(query),
                                             lastAnswerSearched: AppleWebGrounding.lastAnswerSearched(chat))
        let forceWeb = plan.prefetch == "search"
        // Sweep 2b · 1f — the question needs the web (the app would search it first), search is on, but the model
        // answering is measured not to use tools: one plain sentence, no model call. (A factual "search and read" turn
        // is not "needed": it falls back to the model's own answer as before.)
        if forceWeb, Self.answeringModelCantSearch(answering) {
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "none-cant-search", retry: false, store: store)
            chat.appendAppAnswer(userText: query, text: LibrarianSelfAnswer.cantSearchLine, kind: "cant-search")
            return
        }
        var prefetch = ChatSession.WebPrefetch(rawValue: plan.prefetch) ?? .none
        #if DEBUG
        if UserDefaults.standard.string(forKey: "GeneralPrefetch") == "off" { prefetch = .none }   // A/B latency
        #endif
        #if DEBUG
        WebTrace.shared.beginTurn(query)
        WebTrace.shared.note("plan", ["prefetch": plan.prefetch, "followUp": plan.followUp,
                                      "asksCurrentState": WebGrounding.asksCurrentState(query),
                                      "searchIntent": Self.looksLikeSearchIntent(query),
                                      "factual": WebGrounding.isFactualQuestion(query)])
        #endif
        // live-33 — every search the app runs is the rewrite's query (`WebEvidence.searchQuery`), Wikipedia the same.
        var appQuery: (query: String, wikiQuery: String)? = nil
        if prefetch != .none, !WebGrounding.live30 {
            let q = await WebEvidence.searchQuery(for: query, chat: chat)
            appQuery = (q.query, q.wikiQuery)
            #if DEBUG
            AppleWebGrounding.debugLastQuery = q.query
            AppleWebGrounding.debugLastHow = q.how
            NSLog("[HostWeb] query (%@%@): %@", q.how, plan.followUp ? ", follow-up" : "", q.query)
            WebTrace.shared.note("query", ["query": q.query, "wikiQuery": q.wikiQuery, "how": q.how, "rewriteMs": q.ms])
            #endif
        }
        let didRetry = await chat.sendWithTools(displayText: query,
                                                systemPrompt: toolChatSystemPrompt,
                                                executor: WebSearchBackend.make(),
                                                forceWebSearch: forceWeb,
                                                prefetch: prefetch,
                                                appQuery: appQuery?.query, wikiQuery: appQuery?.wikiQuery,
                                                model: answering?.wireModel)
        Self.logGeneralTurn(query: query, scope: selectedScope,
                            tool: prefetch != .none ? "app-\(prefetch.rawValue)" : (forceWeb ? "required" : "declared"),
                            retry: didRetry, store: store)
        return
    }

    // MARK: - Chat remembers (Parts B–D) — the Claude turn

    /// Part C — the chat's library switch (per chat, in the sidecar). A new chat starts with it on; only the user's tap
    /// changes it.
    func libraryOn(_ chat: ChatSession) -> Bool { ChatReading.shared.record(chat.id)?.libraryOn ?? true }
    /// Part C — what the chat holds: the entries its questions read whole (any route, the sidecar), newest first, minus
    /// what the user dropped and anything now hidden or deleted (a local model may read a Private entry; Claude's carry
    /// has its own Private rule). One derivation for every small-model route.
    func heldEntries(_ chat: ChatSession, store: CorpusStore) -> Set<String> {
        Set(ChatReading.shared.heldWhole(chat.id).filter { id in
            guard let n = store.nodes.first(where: { $0.id == id }) else { return false }
            return !store.isHidden(n)
        })
    }
    /// The chat's tool list: the web tools are listed when the chat began with a search key saved (the list then stays
    /// the same for the whole chat; a key added later shows from the next chat).
    func chatListsWeb(_ chat: ChatSession) -> Bool {
        if let sig = ChatReading.shared.record(chat.id)?.tools { return sig.contains("web") }
        let web = WebSearchBackend.hasKey
        if !chat.messages.isEmpty || true { ChatReading.shared.setTools(chat: chat.id, signature: ClaudeChat.signature(web: web)) }
        return web
    }
    var claudeOpening: (Bool) -> String { { [standingVoiceSuffix] web in ClaudeChat.opening(webTools: web, standingVoice: standingVoiceSuffix) } }

    private func claudeChatTurn(query: String, store: CorpusStore, chat: ChatSession, attached: ModelPicture?, askWithoutLibrary: Bool) async {
        let web = chatListsWeb(chat)
        var t = ChatSession.ClaudeTurn(displayText: query, opening: ClaudeChat.opening(webTools: web, standingVoice: standingVoiceSuffix), web: web)
        t.deletedIDs = ChatCopies.deleted   // review fix 13
        t.onDevice = Set(store.nodes.map(\.id))   // review fix R2-1
        let libOn = libraryOn(chat)
        t.facts.libraryOff = !libOn
        t.facts.webOff = web && !WebSearchBackend.isEnabled
        // T 12-27 (a) — no key, no web for Claude: the turn line says so when the question looks like it wants the web,
        // and the app's line follows the answer (wherever a search was wanted).
        let wantsWeb = Self.looksLikeSearchIntent(query) || WebGrounding.isTimeSensitive(query)
        t.facts.noWebKey = !web && WebSearchBackend.isEnabled && wantsWeb
        let runner = ClaudeLibraryRunner(store: store, state: self, chat: chat, on: libOn)
        t.library = runner
        t.heldTexts = await heldTextsIfNeeded(chat: chat, store: store)   // review s67 1
        let carry = await chat.claudeCarry(deletedIDs: t.deletedIDs, onDevice: t.onDevice, heldTexts: t.heldTexts)
        // Review fix 7 — what the chat holds can be cited by its chat-wide number (the chip opens that entry).
        t.heldCitations = carry.numbers.sorted { $0.value < $1.value }.compactMap { id, n in
            guard let node = store.nodes.first(where: { $0.id == id }), CloudBoundary.admit(node) else { return nil }
            return ChatSession.Message.Citation(index: n, nodeID: id, title: node.title, snippet: Self.heldSourceLine)   // s68
        }
        runner.held = carry.numbers
        t.facts.missingCarried = carry.missingBytes   // review fix 15
        if let attached { t.pictures = [attached] }
        // ★ s68 (T's check, step 9) — an entry he took out of this chat: Claude is told once, by title, in the first message
        // after (carried from then on), that the answers written while it was held stand.
        let takenOut = Self.takenOutNotes(chat: chat, carry: carry, store: store)
        t.facts.takenOut = takenOut.map { (n: $0.n, title: $0.title) }
        t.takenOutIDs = takenOut.map(\.id)
        // Part D + ruling 1 — entries Claude read with read_entry for the last answer go into this question's message
        // (the tool exchange itself isn't kept), so the chat holds them from here on.
        // ★ s68 — on EVERY Claude path (library off, a file attached, too): before, only the library-on path picked them up,
        // so a library-off or file question right after a read lost them from the chat for good while the bar still counted
        // them. Carrying them is not reading anything new (they were read for the last answer).
        var toolCarried: [NumberedCandidate] = []
        if !carry.pendingToolReads.isEmpty {
            await CloudBoundary.$building.withValue(true) {
                for r in carry.pendingToolReads {
                    guard let n = r.n, let node = store.nodes.first(where: { $0.id == r.id }), CloudBoundary.admit(node), !store.isHidden(node) else { continue }
                    let text = await store.readInFullText(nodeID: r.id)
                    guard !text.isEmpty else { continue }
                    toolCarried.append(NumberedCandidate(number: n, payload: .entry(EntryRead(nodeID: r.id, title: node.title, text: text, score: 1, partial: false)), origin: .carried))
                }
            }
        }
        t.carriedToolIDs = Set(toolCarried.map(\.nodeID))
        /// The block of entries read by tool for the last answer, ahead of whatever else the message carries.
        func toolCarriedBlock() -> String {
            toolCarried.isEmpty ? "" : "ENTRIES YOU READ WITH read_entry FOR THE LAST ANSWER (kept with the chat):\n"
                + toolCarried.map { Self.claudeReadBlock($0, store: store) }.joined(separator: "\n\n———\n\n")
        }
        /// The early paths (a file, library off): only the carried tool reads, recorded as the main path records them.
        func carryToolReadsOnly() {
            guard !toolCarried.isEmpty else { return }
            let now = Date().timeIntervalSince1970
            for c in toolCarried {
                t.reads.append(.init(id: c.nodeID, whole: true, n: c.number, at: now, mod: store.nodes.first { $0.id == c.nodeID }?.updatedAt.timeIntervalSince1970))
                t.packetReads.append(CloudReadEntry(nodeID: c.nodeID, title: store.nodes.first { $0.id == c.nodeID }?.title ?? ""))
            }
            t.citations += Self.heldChips(Self.citationChips(from: toolCarried, store: store))
            t.facts.entriesWhole += toolCarried.count
        }

        // Step 6 — a question with a file attached is about the file: no first pass. Claude takes a PDF whole.
        if let document = takeAttachedDocument() {
            let whole = document.claudeTakesWhole
            if whole { t.documents = [document]; t.material = document.formText }
            else { t.material = document.turnText(maxChars: documentRoom(cloud: true, query: query)) }
            if !toolCarried.isEmpty { t.material = toolCarriedBlock() + "\n\n" + t.material; carryToolReadsOnly() }   // s68
            t.files = [(document, whole)]
            t.attachedFile = document.summary
            t.facts.files = [document.name]
            t.facts.pictures = t.pictures
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: whole ? "claude-file-whole" : "claude-file-text", retry: false, store: store)
            await chat.sendClaudeChat(t)
            return
        }
        guard libOn, !askWithoutLibrary else {
            // Part C — library off: nothing new is read; the chat keeps what it holds. Claude is told in the turn line.
            t.facts.pictures = t.pictures
            t.facts.withoutLibrary = libOn && askWithoutLibrary   // review s66 fix 6
            if !toolCarried.isEmpty { t.material = toolCarriedBlock(); carryToolReadsOnly() }   // s68 — carried, nothing new read
            Self.logGeneralTurn(query: query, scope: selectedScope, tool: "claude-library-off", retry: false, store: store)
            let reached = libOn ? false : await questionReachesLibrary(query: query, store: store, held: carry.heldAny)
            await chat.sendClaudeChat(t)
            if reached, !runner.reachedWhileOff { chat.appendLibraryOffNotice() }
            return
        }

        // The first pass (Part D, narrowed by Part L): AirPad sends an entry by itself only on a clear match; Claude can
        // search for anything else. Part K — the plus's entry is the user's own pointing (a Private match in it stops and
        // asks, never left out).
        if let c = entryChosenForNext, c.chatID == chat.id { t.chosenEntry = c.id }
        var (candidates, receipt) = await claudeFirstPass(query: query, store: store, chat: chat)
        // ★ s68 (T's check, step 13) — what Private kept out of that pass, for the line under the answer (phone only).
        let privateShadow = await claudeFirstPassPrivateShadow(query: query, store: store, chosenEntry: t.chosenEntry != nil)
        runner.pendingUnsent = privateShadow.unsent
        // ★ Amend 12-28h (T: "Claude should be told") — an entry his question NAMES (its title typed whole or quoted: the
        // pin, the first pass's clear match by title) that is marked Private: Claude is told a count, in AirPad's words,
        // and how to answer. Nothing of the entry goes: the count is the shadow's only output into the request. An entry a
        // search would only have listed is not told (the line on screen is the whole of it).
        t.facts.privateNamed = privateShadow.named.count
        if !toolCarried.isEmpty { candidates = candidates.filter { !t.carriedToolIDs.contains($0.nodeID) } }
        // Ruling 1 — what the chat holds whole is not sent again, unless the entry changed since (then it is read again and
        // the newer copy is the one Claude trusts). Ruling 8 — a chat that holds something matching gets no fresh skim.
        var reread = 0
        candidates = candidates.filter { c in
            guard let mod = carry.heldWhole[c.nodeID] else { return true }
            let now = store.nodes.first { $0.id == c.nodeID }?.updatedAt.timeIntervalSince1970 ?? 0
            if c.isEntryRead, mod > 0, now > mod + 1 { reread += 1; return true }
            return false
        }
        let holdsMatching = !carry.heldAny.isEmpty && !Set(candidates.map(\.nodeID)).isDisjoint(with: carry.heldAny)
            || (candidates.isEmpty && !carry.heldAny.isEmpty)
        if holdsMatching { candidates = candidates.filter { $0.isEntryRead && !carry.heldAny.contains($0.nodeID) || reread > 0 && $0.isEntryRead } }
        // Ruling 2 — under the cost line, whole entries on every kind of question; one line each only for what doesn't fit.
        candidates = await wholeUnderLine(candidates, carriedTokens: CostEstimate.tokens(chars: carry.turns.reduce(0) { $0 + $1.content.count }), store: store)
        // Numbers after what the chat holds, so [n] means one entry for the whole chat.
        candidates = Self.renumbered(candidates, after: max(carry.maxNumber, ChatReading.shared.maxNumber(chat.id)))
        t.facts.rereadEntries = reread
        let newCandidates = candidates
        candidates = toolCarried + candidates
        if !candidates.isEmpty {
            // ★ s68 — "Read N in full" counts what was read for THIS answer: the tool reads carried from the last answer are
            // what the chat holds, not read again (before: "Read 6 entries in full" for six carried, none new).
            receipt = newCandidates.isEmpty ? nil : Self.receipt(for: newCandidates, store: store, partialModel: receipt?.partialModel)
            var context = toolCarriedBlock()
            if !newCandidates.isEmpty { context += (context.isEmpty ? "" : "\n\n") + buildAskContext(candidates: newCandidates, store: store) }
            let facts = computedFacts(query: query, candidates: candidates, store: store, allowance: 4_000)
            t.material = context + (facts.map { "\n\n" + $0 } ?? "")
            // s68 (step 5 item 3) — a carried tool read is held: its source row says so, not "read in full".
            t.citations = Self.heldChips(Self.citationChips(from: toolCarried, store: store)) + Self.citationChips(from: newCandidates, store: store)
            for c in t.citations { if let id = c.nodeID, runner.held[id] == nil { runner.held[id] = c.index } }   // fix 10
            // s68 (step 5 item 3) — only what was read for THIS answer is a source by rule; an entry the chat already held is a
            // source only when the answer cites it (before: the carried tool reads were listed as sources of an answer that
            // never used them).
            t.alwaysCiteIndices = Self.alwaysCiteNumbers(newCandidates)
            t.readReceipt = receipt
            let now = Date().timeIntervalSince1970
            var seen = Set<String>()
            for c in candidates where seen.insert(c.nodeID + (c.isEntryRead ? "|w" : "")).inserted {
                let mod = store.nodes.first { $0.id == c.nodeID }?.updatedAt.timeIntervalSince1970
                t.reads.append(.init(id: c.nodeID, whole: c.isEntryRead && !c.isPartialRead, n: c.number, at: now, mod: mod))
            }
            var seenRead = Set<String>()
            t.packetReads = candidates.compactMap { c in
                guard seenRead.insert(c.nodeID).inserted else { return nil }
                return CloudReadEntry(nodeID: c.nodeID, title: store.nodes.first { $0.id == c.nodeID }?.title ?? "")
            }
            t.facts.entriesWhole = Set(candidates.filter { $0.isEntryRead }.map(\.nodeID)).count
            t.facts.entriesLines = candidates.filter(\.isCard).count
            t.facts.passages = candidates.filter { !$0.isCard && !$0.isEntryRead }.count
            // Vision — the pictures in entries read in full, not already in the chat (ruling 5: whole reads only).
            var pics = await turnPictures(attached: attached, readFirst: candidates.filter(\.isEntryRead).map(\.nodeID),
                                          others: [], store: store, cloud: true)
            pics.shown = pics.shown.filter { $0.origin == .attached || !carry.heldPictures.contains(ChatSession.pictureKey(nodeID: $0.nodeID, label: $0.label)) }
            t.pictures = pics.shown
            t.picturesAvailable = pics.available
            t.facts.picturesNotShown = max(0, (pics.available ?? 0) - pics.shown.filter { $0.origin == .entry }.count)
            var ctx = planContext(query: query, candidates: candidates, store: store) ?? PlanContext()
            ctx.fullReadIDs = Array(Set(candidates.filter(\.isEntryRead).map(\.nodeID)))
            t.planContext = ctx
            t.scopeNote = turnScopeNote
            if let subject = lookupSubject, !lookupFoundIDs.isEmpty {
                let found = lookupFoundIDs.compactMap { id in t.citations.first { $0.nodeID == id } }
                if !found.isEmpty { t.absenceGuard = AbsenceGuard(subject: subject, found: found) }
            }
        }
        // F4 — an empty "lately": nothing in the named window, so the dated path looked across the library (it says so).
        if let across = turnLookedAcross { t.facts.lookedAcrossLibrary = across; turnLookedAcross = nil }
        t.facts.pictures = t.pictures
        Self.logGeneralTurn(query: query, scope: selectedScope, tool: t.material.isEmpty ? "claude-chat" : "claude-chat+library", retry: false, store: store)
        chat.prefillNotice = t.material.isEmpty ? nil : (t.readReceipt?.readTitles?.first.map { "Reading \($0)…" } ?? "Reading your library…")
        await chat.sendClaudeChat(t)
        if t.facts.noWebKey { chat.appendLineUnderClaude(Self.claudeNoKeyLine) }   // walk fix h
    }
    /// ★ s68 (T's check, step 5 item 3; DRAFT wording, T's) — the line under a source row for an entry the chat already held
    /// (read for an earlier answer), so a source says how this answer used it. An entry read for this answer says "read in
    /// full · …" (AirPad's read, or Claude's read_entry).
    static let heldSourceLine = "read earlier in this chat"
    static func heldChips(_ cs: [ChatSession.Message.Citation]) -> [ChatSession.Message.Citation] {
        cs.map { c in c.nodeID.map { ChatSession.Message.Citation(index: c.index, nodeID: $0, title: c.title, snippet: heldSourceLine) } ?? c }
    }
    /// ★ s68 (T's check, step 9) — entries he took out of this chat ("Take out" on What this chat holds) that no message the
    /// request carries has told Claude about yet: their chat-wide number and title. Never one now Private, hidden or deleted
    /// (the Private rules hold: its title never goes).
    static func takenOutNotes(chat: ChatSession, carry: ChatSession.ClaudeCarry, store: CorpusStore) -> [(id: String, n: Int?, title: String)] {
        guard let r = ChatReading.shared.record(chat.id) else { return [] }
        let dropped = (r.dropped ?? []).compactMap { $0.hasPrefix("entry:") ? String($0.dropFirst(6)) : nil }
        guard !dropped.isEmpty else { return [] }
        var number: [String: Int] = [:], order: [String] = []
        for q in r.questions {
            for read in q.reads + (q.toolReads ?? []) {
                if !order.contains(read.id) { order.append(read.id) }
                if let n = read.n, number[read.id] == nil { number[read.id] = n }
            }
        }
        let told = carry.turns.filter { $0.role == "user" }.map(\.content)
        var out: [(id: String, n: Int?, title: String)] = []
        for id in order where dropped.contains(id) && !ChatCopies.deleted.contains(id) {
            guard let node = store.nodes.first(where: { $0.id == id }), !node.isPrivate, CloudBoundary.admit(node), !store.isHidden(node) else { continue }
            let title = node.title.isEmpty ? "Untitled entry" : node.title
            let sentence = ClaudeChat.takenOutSentence(n: number[id], title: title)
            if told.contains(where: { $0.contains(sentence) }) { continue }
            out.append((id, number[id], title))
        }
        return out
    }
    /// Review s67 1 — when an entry the chat read is Private now (its exchanges are left out), the chat's other held entries
    /// as the library has them, to carry again as held material. Empty otherwise (nothing to read).
    func heldTextsIfNeeded(chat: ChatSession, store: CorpusStore) async -> [String: ChatSession.HeldText] {
        guard let r = ChatReading.shared.record(chat.id) else { return [:] }
        let reads = r.questions.flatMap { $0.reads + ($0.toolReads ?? []) }
        let byID = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard reads.contains(where: { byID[$0.id]?.isPrivate == true }) else { return [:] }
        var out: [String: ChatSession.HeldText] = [:]
        await CloudBoundary.$building.withValue(true) {
            for id in Set(reads.filter(\.whole).map(\.id)) {
                guard let node = byID[id], CloudBoundary.admit(node), !store.isHidden(node) else { continue }
                let text = await store.readInFullText(nodeID: id)
                if !text.isEmpty { out[id] = .init(title: node.title, text: text) }
            }
        }
        return out
    }

    /// Part L — the switch: on (the default), Claude's first pass sends only on a clear match; off, it sends as before
    /// Part L (any whole read, or ownership wording). A fix-up can turn it off with `librarian.claudeClearMatchOnly` = NO.
    nonisolated static let claudeClearMatchOnlyKey = "librarian.claudeClearMatchOnly"
    nonisolated static var claudeClearMatchOnly: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: claudeClearMatchOnlyKey) == nil ? true : d.bool(forKey: claudeClearMatchOnlyKey)
    }

    /// ★ Part L (T 12-27: "Yes") — on Claude, AirPad sends an entry by itself only on a clear match, for every message:
    /// the message names it (a pin, a title match, a subject lookup, the plus's entry), names a time (the dated path), or
    /// the chat already holds it (read(held), sent again only when it changed); or the message is about the user's own
    /// things (the ownership wording), and then the search's picks go as ruled (a leading entry whole, or the survey).
    /// "One entry plainly leads" (dominance), a range table and the loose survey never go by themselves. Small models
    /// keep today's sorter (they can't look for themselves). With the switch off: the rule before Part L.
    /// Review s66 fixes 1, 2, 8 — on Claude the "about his own things" test is `claudeAboutOwnThings` (narrower than the
    /// small models' `looksLikeOwnershipQuestion`: "my character…" is story talk), a time sends only with it ("What did I
    /// write last week?" yes, "…horror films lately" no), and an entry that leads and that the chat already holds goes on
    /// (the turn sends it again only when it changed, ruling 1).
    static func claudeFirstPassSends(mode: String, query: String, clearMatchOnly: Bool, anyWholeRead: Bool,
                                     leadIsHeld: Bool = false) -> Bool {
        guard clearMatchOnly else { return anyWholeRead || looksLikeOwnershipQuestion(query) }
        switch mode {
        // s66 (FirstPass G8): a title matched by shared words only ("Is cold brew less acidic…" ↔ "cold brew isn't cold
        // coffee") is a resemblance, not naming: on Claude it sends only with own-things wording. A title typed whole or
        // quoted is "read(pin)" and still sends.
        case "read(pin)", "read(subject)", "read(held)": return true
        case "read(dominance)" where leadIsHeld: return true
        default: return claudeAboutOwnThings(query)
        }
    }

    /// Review s66 closing fix 1 — the first pass sends only because the leading entry is one the chat holds (a message
    /// that isn't about his own things, on the clear-match rule): then only that held lead may go, never its neighbours.
    nonisolated static func claudeSendsHeldLeadOnly(mode: String, query: String, clearMatchOnly: Bool, leadIsHeld: Bool) -> Bool {
        clearMatchOnly && leadIsHeld && mode == "read(dominance)" && !claudeAboutOwnThings(query)
    }

    /// ★ Review s66 fix 1 (tightened by closing fix 2) — Claude only: is the message about the user's own things? Whole
    /// words, these shapes:
    ///   (a) "my" + a library word ("my notes / entries / library / journal / captures / saved / list…"), with at most one
    ///       word between, never a possessive ("my character's journal"). A word from a short list may always sit there
    ///       ("my own journal", "my recent notes", "my saved entries"); any other word only before a noun-only library word
    ///       ("my coffee entries", "my campaign journal"), or before notes / list / captures / saved when they then go on
    ///       with on / about / of / for / say… or end the clause ("my harbour notes say…", "Summarise my tide notes"), so
    ///       "My character notes every debt" and "My villain captures the prince" are verbs, not his things. The library
    ///       word must not be followed by a word that makes it a verb ("notes every", "captures the", "list goes");
    ///   (b) "my writing / drafts on|about…", or "<library word> / anything of mine";
    ///   (c) the user asking what they recorded — "did / have / had / was I write, save, note, add, capture, jot, log,
    ///       record, settle…" counts only when, within two words, it goes on with about / on / down / anything / something /
    ///       that / what ("Have I written anything on…"), when its sentence begins with what / when / where / which /
    ///       anything ("What did I add last week?"), or with "ever" ("Did I ever settle V60 vs Chemex?"); "Have I written
    ///       this villain too flat?" is talk about the draft;
    ///   (d) "what / anything / things I've written / saved…", "what have I got on…".
    /// "My character…", "For my campaign…", "I think…", "I feel…", "Do I write it in first person?" do not count. Wording
    /// alone can't tell every draft-talk sentence apart ("Given what I've written so far…" still counts, by (d)). Small
    /// models keep `looksLikeOwnershipQuestion` (their bars were measured with it).
    nonisolated static func claudeAboutOwnThings(_ query: String) -> Bool {
        let q = query.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let library = "notes?|entr(?:y|ies)|library|journals?|captures?|saved|lists?|archive|bookmarks|clippings"
        let middle = "own|old|older|recent|latest|earlier|past|last|saved"           // the one word allowed after "my"
        let verbAfter = "every|each|all|the|a|an|his|her|their|him|them|goes"       // "notes every…": a verb, not his notes
        let capture = "write|wrote|written|writing|save|saved|saving|note|noted|noting|add|added|adding|"
            + "capture|captured|jot|jotted|log|logged|record|recorded|settle|settled|put down"
        let didI = #"\b(?:did|have|had|was|were)\s+i\s+(?:ever\s+|already\s+|actually\s+|just\s+)?(?:\#(capture))\b"#
        let patterns = [
            #"\bmy\s+(?:(?:\#(middle))\s+)?(?:\#(library))\b(?!\s+(?:\#(verbAfter))\b)"#,                  // (a)
            #"\bmy\s+[a-z0-9-]+\s+(?:entr(?:y|ies)|library|journals?|archive|bookmarks|clippings)\b(?!\s+(?:\#(verbAfter))\b)"#,
            #"\bmy\s+[a-z0-9-]+\s+(?:notes?|lists?|captures?|saved)(?:\s+(?:on|about|of|from|for|in|say|says|said)\b|\s*(?:[.,;:!?]|$))"#,
            #"\bmy\s+(?:own\s+)?(?:writings?|drafts)\s+(?:on|about|of)\b"#,                                 // (b)
            #"\b(?:\#(library)|writings?|anything|something)\s+of\s+mine\b"#,
            didI + #"(?:\s+[a-z0-9'-]+){0,2}?\s+(?:about|on|down|anything|something|that|what)\b"#,         // (c)
            #"(?:^|[.!?]\s+)(?:what|when|where|which|anything)\b[^.!?]*?"# + didI,
            #"\b(?:did|have|had)\s+i\s+ever\s+(?:\#(capture))\b"#,
            #"\b(?:what|anything|something|everything|things|stuff)\s+(?:that\s+)?i(?:'ve|\s+have|\s+had)?\s+(?:ever\s+|already\s+)?(?:\#(capture))\b"#,   // (d)
            #"\bwhat\s+(?:have\s+i\s+got|do\s+i\s+have)\s+(?:on|about)\b"#,
        ]
        return patterns.contains { q.range(of: $0, options: .regularExpression) != nil }
    }

    /// ★ Fix-up 3 (2.5) — with the library off, does the message's wording reach for his own things? Claude's own-things
    /// test (`claudeAboutOwnThings`, measured on FirstPass's 30 messages) plus two shapes it leaves to Claude's tools ("Do I
    /// have notes / anything on…", "Did I save a recipe…"); never a message pointing back into the chat ("what I wrote
    /// above"). Talk about the conversation ("That is not what I said", "My point is…", "I think…") does not count.
    nonisolated static func reachesOwnThingsWhileOff(_ query: String) -> Bool {
        let q = query.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if q.range(of: #"\b(?:above|just now|in this chat|in my last message|a moment ago)\b"#, options: .regularExpression) != nil { return false }
        return claudeAboutOwnThings(q)
            || q.range(of: #"\bdo\s+i\s+have\s+(?:any(?:thing)?|something|notes?|entr(?:y|ies)|an?\s+(?:note|entry))\b"#, options: .regularExpression) != nil
            || q.range(of: #"\b(?:did|have)\s+i\s+(?:ever\s+)?(?:save|saved|keep|kept|capture|captured|add|added)\s+(?:a|an|the|any|some|my)\b"#, options: .regularExpression) != nil
    }

    /// ★ Fix-up 3 (2.5) — with the library off, a title found in the message names an entry when it is quoted, when it is
    /// written as a name (a title with capitals, as written: "Bolex H16", "Dolores"), or when the message speaks of an entry
    /// or his own things. A title of plain words that conversation also uses ("the last one", "what I should have said")
    /// does not: "No, the last one was this year" is pushback, not a reach for the entry.
    static func offTitleCounts(_ query: String, titles: [String]) -> Bool {
        let quoted = extractQuotedPhrases(query).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let q = query.replacingOccurrences(of: "\u{2019}", with: "'")
        for t in titles.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !t.isEmpty {
            if quoted.contains(t.lowercased()) { return true }
            if t.contains(where: \.isUppercase), q.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: t) + "(?![\\p{L}\\p{N}])",
                                                     options: .regularExpression) != nil { return true }
        }
        return reachesOwnThingsWhileOff(query)
            || query.lowercased().range(of: #"\b(?:entry|entries|note|notes|library|journal|saved)\b"#, options: .regularExpression) != nil
    }

    /// The first pass on Claude: the phone's search (`corpusCandidates`), what the boundary admits, then Part L's rule.
    /// Nothing sent → nothing the search set for the turn speaks for it (the "looked across" line, the read-in-full offer).
    func claudeFirstPass(query: String, store: CorpusStore, chat: ChatSession,
                         clearMatchOnly: Bool = LibrarianState.claudeClearMatchOnly,
                         clearPicksOnly: Bool = LibrarianState.claudeClearPicksOnly) async
        -> (candidates: [NumberedCandidate], receipt: ChatSession.Message.ReadReceipt?) {
        // ★ Review s67 2, 5 — a message about his own things that doesn't point back at the held set ("Check my library for
        // the note on tide tables": fix 17's mention test takes "the note" for a pointer) gets Part L's own search on
        // Claude: the sorter runs once without the held set for it (a parameter of this call). Small models keep the rule.
        var (candidates, _, receipt) = await corpusCandidates(query: query, store: store, chat: chat,
                                                              claudeOwnThingsSkipsHeld: clearMatchOnly && clearPicksOnly)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ClaudeFirstPassOff") { candidates = [] }   // self-test: Claude's tools alone
        #endif
        lookupNothingFound = nil   // Claude answers (it can search the library itself); the app's no-match line is for small models
        candidates = candidates.filter { c in CloudBoundary.admit(store.nodes.first { $0.id == c.nodeID }) }
        // Review s66 fix 8 — the entry that leads is one the chat holds whole (the turn re-sends it only if it changed).
        // Review s67 2 — what the chat still carries: an entry now Private is out of every request (review s67 1 carries the
        // other held entries of the exchanges it left out again, so they count).
        let held = Set(ChatReading.shared.heldWhole(chat.id).filter { id in store.nodes.first { $0.id == id }.map { !$0.isPrivate } ?? false })
        let leadIsHeld = candidates.first(where: \.isEntryRead).map { held.contains($0.nodeID) } ?? false
        let picks = clearMatchOnly && clearPicksOnly
        var rule = "ruled"
        if picks, !held.isEmpty, firstPassNamedIDs.isEmpty, !["read(subject)", "read(dated)"].contains(firstPassMode),
           Self.claudePointsBackToHeld(query) {
            // ★ Walk fix a (1) — a follow-up about what the chat holds ("Which of those did I write first?") sends nothing new:
            // those entries are in the chat already; one that changed since goes again (ruling 1, the turn's filter).
            candidates = candidates.filter { $0.isEntryRead && held.contains($0.nodeID) }
            rule = "heldFollowUp"
        } else if !Self.claudeFirstPassSends(mode: firstPassMode, query: query, clearMatchOnly: clearMatchOnly,
                                      anyWholeRead: candidates.contains(where: \.isEntryRead), leadIsHeld: leadIsHeld) {
            candidates = []
        } else if Self.claudeSendsHeldLeadOnly(mode: firstPassMode, query: query, clearMatchOnly: clearMatchOnly, leadIsHeld: leadIsHeld),
                  let lead = candidates.first(where: \.isEntryRead) {
            // Review s66 closing fix 1 — the send was granted only because the chat holds the lead: the lead alone goes (the
            // turn re-sends it only if it changed, ruling 1), never the dominance packet's neighbours (their passages and
            // summary lines would otherwise go, and `wholeUnderLine` could make them whole entries the chat then keeps).
            candidates = candidates.filter { $0.isEntryRead && $0.nodeID == lead.nodeID }
        } else if picks, !["read(dated)", "read(subject)", "read(held)"].contains(firstPassMode) {
            // ★ Walk fix a (2) — when the first pass sends (his own things, a pin or title), only CLEAR picks go: the named
            // entries, an entry whose best passage on this message's words reaches the named bar (0.70), or one whose title
            // shares a distinctive word with the message. The loose survey's other picks (summary lines, passages under the
            // bar, picks carried from an earlier message) stay home: Claude can look for them itself.
            let words = Self.claudeDistinctiveWords(query)
            var clear = Set<String>()
            for id in Set(candidates.map(\.nodeID)) {
                if firstPassNamedIDs.contains(id) || (firstPassTopPassage[id] ?? 0) >= Self.claudeClearPickBar { clear.insert(id); continue }
                if !words.isEmpty, let title = store.nodes.first(where: { $0.id == id })?.title,
                   !Self.claudeDistinctiveWords(title).isDisjoint(with: words) { clear.insert(id) }
            }
            candidates = candidates.filter { clear.contains($0.nodeID) }
            rule = "clearPicks"
        }
        if candidates.isEmpty, clearMatchOnly {
            turnLookedAcross = nil
            pendingReadInFullOffer = nil
            turnScopeNote = nil        // review s66 fix 7 — no "Read X because your words matched it" for an unsent entry
            carriedCandidates = []     // review s66 fix 3 — picks not sent never come back in a later survey
        }
        claudeFirstPassRule = rule
        LibRec.set("claudeFirstPass", .row([("mode", .label(firstPassMode.isEmpty ? "none" : firstPassMode)),
                                            ("clearMatchOnly", .bool(clearMatchOnly)), ("rule", .label(rule)),
                                            ("sent", .int(Set(candidates.map(\.nodeID)).count))]))
        return (candidates, receipt)
    }

    /// ★ s68 (T's check, step 13: "Interesting, it doesn't even seem to know it's missing") — the first pass again with the
    /// Private entries showing, on the phone only: the Private entries it would have sent for this message. The real pass
    /// never sees them (`CloudBoundary.building` hides them from every read path), so the check had nothing to leave out
    /// and the "Left out … marked Private" line never showed. This follows the real pass's steps and Claude's send rule
    /// (Part L) without touching any of its state: a title quoted or typed whole (read(pin), always sent); "what did I write
    /// about X" (the entries naming X, read(subject), always sent); a title matched by its words, a named time, or the
    /// search's clear picks (a passage at the clear bar, or a title sharing a distinctive word), each sent only with
    /// own-things wording. A follow-up about what the chat holds, the plus's entry, or the held set answering the message
    /// send nothing new, so nothing is compared. Entry ids only; nothing of it reaches the request (the turn is already
    /// built from the real pass) or anything a request later carries (`Question.unsent` is read by the line alone).
    ///
    /// ★ Amend 12-28h — `named`: the Private entries his message NAMES, the ones step 1 (the pin: a title typed whole as
    /// words, or quoted) finds. That is the first pass's clear match by title on Claude (read(pin) always sends); a title
    /// matched by shared words (read(title)) is a resemblance, not naming (FirstPass G8), and stays on the quiet side with
    /// the search's picks. `named` is a subset of `unsent`; only its count goes into the request (`TurnFacts.privateNamed`).
    struct PrivateShadow: Equatable { var unsent: [String] = []; var named: [String] = [] }
    func claudeFirstPassPrivateShadow(query: String, store: CorpusStore, chosenEntry: Bool,
                                      clearMatchOnly: Bool = LibrarianState.claudeClearMatchOnly) async -> PrivateShadow {
        #if DEBUG
        let d = UserDefaults.standard
        if d.bool(forKey: "PrivateUnsentShadowOff") || d.bool(forKey: "ClaudeFirstPassOff") { return .init() }
        #endif
        guard !chosenEntry, claudeFirstPassRule != "heldFollowUp", firstPassMode != "read(held)" else { return .init() }
        let priv = store.privateNodes(in: selectedScope)
        guard !priv.isEmpty else { return .init() }
        let privIDs = Set(priv.map(\.id))
        let room = store.nodes(in: selectedScope).filter { !privIDs.contains($0.id) } + priv
        func sends(_ mode: String) -> Bool {
            Self.claudeFirstPassSends(mode: mode, query: query, clearMatchOnly: clearMatchOnly, anyWholeRead: true)
        }
        // 1 · a title quoted or typed whole: what he named (amend 12-28h).
        let pinned = Self.pinnedNodeIDs(question: query, nodes: room)
        if !pinned.isEmpty {
            let unsent = pinned.filter(privIDs.contains)
            #if DEBUG
            if d.bool(forKey: "PrivateNamedOff") { return .init(unsent: unsent) }   // control: the code before amend 12-28h
            #endif
            // ★ Review s69 (finding 3) — named = the pin's entries whose WHOLE title his message holds (as words, or quoted
            // whole); the pin's looser steps (a quoted word that only starts a title, a one-word title of 8+ letters) still
            // pick what is read, but don't count as naming. = claudeNamedPrivate.
            let named = Set(Self.pinnedNodeIDs(question: query, nodes: room, strict: true))
            return .init(unsent: unsent, named: unsent.filter(named.contains))
        }
        return .init(unsent: await claudeFirstPassPrivateUnpinned(query: query, store: store, priv: priv, room: room, sends: sends))
    }

    /// ★ Amend 12-28h — "named": the Private entries the first pass's pin finds for his message (a title typed whole as
    /// words, or quoted), over the room with the Private entries showing. Ids only, on the phone.
    static func claudeNamedPrivate(question: String, room: [Node], privateIDs: Set<String>) -> [String] {
        let strict = Set(pinnedNodeIDs(question: question, nodes: room, strict: true))
        return pinnedNodeIDs(question: question, nodes: room).filter { privateIDs.contains($0) && strict.contains($0) }
    }

    /// The shadow's steps 2–5 (no pin fired): the Private entries the subject lookup, a title match, a named time or the
    /// search's clear picks would have sent. Listed for the line only; never named (amend 12-28h).
    private func claudeFirstPassPrivateUnpinned(query: String, store: CorpusStore, priv: [Node], room: [Node],
                                                sends: (String) -> Bool) async -> [String] {
        let privIDs = Set(priv.map(\.id))
        func privateOf(_ ids: [String]) -> [String] { ids.filter(privIDs.contains) }
        // 2 · "What did I write about X": the entries naming X go (≤ 6: read or listed); more → a survey over just them.
        var surveyOnly: Set<String>? = nil
        if Self.isSubjectLookupEnabled {
            if let subject = Self.writtenAboutSubject(query), let lookup = SubjectLookup(subject: subject) {
                let (strong, weak) = await Self.entriesNaming(lookup, nodes: room, store: store)
                let primary = strong.isEmpty ? weak : strong
                if !primary.isEmpty {
                    if primary.count <= 6 { return privateOf(primary + (strong.isEmpty ? [] : weak)) }
                    surveyOnly = Set(primary)
                } else if lookup.isName { return [] }
            } else if let members = Self.collectionSurveyMembers(query, store: store, roomNodes: room) {
                surveyOnly = members
            }
        }
        // 3 · a title matched by its words: the top read, up to four more as lines.
        if surveyOnly == nil {
            let titled = Self.titleMatchedEntryIDs(question: query, nodes: room)
            if !titled.isEmpty { return sends("read(title)") ? privateOf(Array(titled.prefix(5))) : [] }
        }
        // 4 · a named time: every entry dated in it ("lately" widens to 60 days under three).
        if surveyOnly == nil, !ComputedFacts.asksForAFact(query),
           let w = ComputedFacts.relativeWindow(question: query, today: Date(), calendar: .current) {
            let cal = Calendar.current
            func inWindow(_ start: Date) -> [Node] {
                let s0 = cal.startOfDay(for: start), e0 = cal.startOfDay(for: w.end)
                return room.filter { let d = cal.startOfDay(for: $0.createdAt); return d >= s0 && d <= e0 }
            }
            var dated = inWindow(w.start)
            if w.phrase == "lately" || w.phrase == "recently", dated.count < 3,
               let s60 = cal.date(byAdding: .day, value: -59, to: cal.startOfDay(for: w.end)) { dated = inWindow(s60) }
            if !dated.isEmpty { return sends("read(dated)") ? privateOf(dated.map(\.id)) : [] }
        }
        // 5 · the search: only clear picks go, and only with own-things wording.
        guard sends("survey") else { return [] }
        let inScope = priv.filter { surveyOnly?.contains($0.id) ?? true }
        guard !inScope.isEmpty, let qvec = await CardEmbeddingService.shared.embed(query), !qvec.isEmpty else { return [] }
        let shadow = await store.privateShadowMatches(vector: qvec, ids: inScope.map(\.id), topK: 12)
        var top: [String: Float] = [:]
        for m in shadow.passages { top[m.nodeID] = max(top[m.nodeID] ?? 0, m.score) }
        let card = Dictionary(shadow.cards.map { ($0.nodeID, $0.score) }, uniquingKeysWith: max)
        let words = Self.claudeDistinctiveWords(query)
        let realBest = firstPassTopPassage.values.max() ?? 0
        if Self.stopgapSendsNoMatch(bestPassage: max(realBest, top.values.max() ?? 0), query: query) { return [] }
        return inScope.compactMap { n in
            let p = top[n.id] ?? 0
            if p >= Self.claudeClearPickBar { return n.id }
            let found = p >= CorpusStore.minRelevanceScore || (card[n.id] ?? 0) >= CorpusStore.cardRelevanceFloor
            return found && !words.isEmpty && !Self.claudeDistinctiveWords(n.title).isDisjoint(with: words) ? n.id : nil
        }
    }

    /// Walk fix a — the switch for the clear-picks rule (on by default; `librarian.claudeClearPicksOnly` = NO turns it off and
    /// Claude's first pass sends the search's picks as it did at d09e7a36). Only read when `claudeClearMatchOnly` is on.
    nonisolated static let claudeClearPicksOnlyKey = "librarian.claudeClearPicksOnly"
    nonisolated static var claudeClearPicksOnly: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: claudeClearPicksOnlyKey) == nil ? true : d.bool(forKey: claudeClearPicksOnlyKey)
    }
    /// Walk fix a — a passage this strong is a clear pick on its own (the bar non-named passages already clear on a named turn).
    nonisolated static let claudeClearPickBar: Float = 0.70

    /// Walk fix a (1), narrowed by review s67 2 — does the message point back at what the chat holds? Only an explicit
    /// back-reference to the held set: "those", "these", "of them", "of those", "the first / second / third / last / other
    /// one", "both of", "either of", "which one". Not a bare "them" / "both" / "either", nor the working-set wording ("the
    /// note", "more about", "in full"…): "Check my library for the note on tide tables", "What do my notes say about both
    /// cameras?", "What did I write last week? Summarise them." ask for something new.
    nonisolated static func claudePointsBackToHeld(_ query: String) -> Bool {
        let q = query.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let patterns = [#"\b(?:those|these)\b"#, #"\bof\s+(?:them|those)\b"#,
                        #"\bthe\s+(?:first|second|third|last|other)\s+one\b"#,
                        #"\b(?:both|either)\s+of\b"#, #"\bwhich\s+one\b"#]
        return patterns.contains { q.range(of: $0, options: .regularExpression) != nil }
    }
    /// Review s67 2 — which rule decided Claude's last first pass ("ruled", "heldFollowUp", "clearPicks"): the self-test reads it.
    @ObservationIgnored private(set) var claudeFirstPassRule = ""

    /// Walk fix a (2) — the words of a message or a title that can name something: lowercased, a possessive "'s" dropped,
    /// 4+ letters, not a stop word, an everyday title word (`commonTitleWords`) or a word about the library itself (notes,
    /// library, entries…), lightly stemmed as the title match does. "What have I got on Brannoc's backstory?" → {brannoc,
    /// backstory}; "Which of those did I write first?" → {}.
    nonisolated static func claudeDistinctiveWords(_ s: String) -> Set<String> {
        let t = s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"'s\b"#, with: "", options: .regularExpression)
        var out = Set<String>()
        for w in t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        where w.count >= 4 && !claudeNonNamingWords.contains(w) && !commonTitleWords.contains(w) {
            let stem = stemToken(w)
            if !claudeNonNamingWords.contains(stem) && !commonTitleWords.contains(stem) { out.insert(stem) }
        }
        return out
    }
    private nonisolated static let claudeNonNamingWords: Set<String> = [
        // function and question words
        "about", "what", "whats", "which", "when", "where", "while", "with", "within", "without", "would", "could", "should",
        "this", "that", "these", "those", "them", "they", "their", "there", "here", "your", "yours", "mine", "from", "into",
        "onto", "have", "been", "were", "will", "than", "then", "such", "even", "both", "either", "neither", "other", "another",
        "does", "doing", "anything", "something", "everything", "nothing", "anyone", "someone", "else", "maybe", "actually",
        "please", "some", "every", "each", "same", "whether", "because", "since", "until", "through", "thing", "things",
        "second", "third", "fourth", "latest", "recent", "earlier", "later", "older", "newer", "previous", "ones",
        // asking verbs
        "check", "remind", "summarise", "summarize", "summary", "explain", "show", "give", "find", "tell", "says", "said",
        "think", "remember", "compare", "list", "read", "reading", "wrote", "write", "writing", "saved", "save", "added",
        // the library itself
        "note", "notes", "noted", "entry", "entries", "library", "journal", "journals", "capture", "captures", "captured",
        "archive", "bookmark", "bookmarks", "clipping", "clippings", "document", "documents", "page", "pages", "article",
        "articles", "file", "files", "folder", "collection"]

    /// T 12-27 (a) — under an answer that wanted the web when no search key is saved (draft wording, T's).
    static let claudeNoKeyLine = "Claude can't search the web until you add a search key in Settings › Web search."

    /// Ruling 2 — on Claude, entries go whole while the turn stays under the cost line: skimmed passages and one-line
    /// entries are read whole in rank order while the new reading's price fits under the line (with the carried chat at
    /// its cached price and a typical answer); what doesn't fit stays as one line, and the card says so.
    private func wholeUnderLine(_ candidates: [NumberedCandidate], carriedTokens: Int, store: CorpusStore) async -> [NumberedCandidate] {
        guard case .anthropic(let model) = ModelRouter.active, let p = ClaudePrices.price(for: model) else { return candidates }
        let perToken = p.input * ClaudePrices.cacheWriteFactor / 1_000_000
        let answer = Double(CostEstimate.typicalAnswer(library: true)) * p.output / 1_000_000
        let carried = Double(carriedTokens) * p.input * ClaudePrices.cacheReadFactor(model) / 1_000_000
        var roomTokens = Int(max(0, ClaudeHand.costLine - answer - carried) / perToken)
        var out: [NumberedCandidate] = []
        var whole = Set(candidates.filter { $0.isEntryRead && !$0.isPartialRead }.map(\.nodeID))
        for c in candidates where c.isEntryRead { roomTokens -= CostEstimate.tokens(chars: c.charCount); out.append(c) }   // fix-up 3 (item 6)
        for c in candidates where !c.isEntryRead {
            guard !whole.contains(c.nodeID) else { continue }
            let full = await store.readInFullText(nodeID: c.nodeID)
            let cost = CostEstimate.tokens(chars: full.count)
            if !full.isEmpty, cost <= roomTokens, let node = store.nodes.first(where: { $0.id == c.nodeID }) {
                roomTokens -= cost
                whole.insert(c.nodeID)
                out.append(NumberedCandidate(number: c.number, payload: .entry(EntryRead(nodeID: c.nodeID, title: node.title, text: full,
                                                                                         score: c.score, partial: false)), origin: c.origin))
            } else if c.isCard || !out.contains(where: { $0.nodeID == c.nodeID }) {
                out.append(c)
            }
        }
        return out
    }

    /// Material numbered after what the chat holds, in the order it was numbered.
    static func renumbered(_ cs: [NumberedCandidate], after base: Int) -> [NumberedCandidate] {
        let order = cs.map(\.number).sorted()
        var map: [Int: Int] = [:]
        for n in order where map[n] == nil { map[n] = base + map.count + 1 }
        return cs.map { NumberedCandidate(number: map[$0.number] ?? $0.number, payload: $0.payload, origin: $0.origin) }
    }

    /// Part C — did a question reach for the library while it is off? No model call: the phone's own search, by ruling
    /// 8's test (it names an entry, one clearly leads, or a time it names), or wording about the user's own things with a
    /// passage over the gentler bar. Nothing leaves the phone.
    /// ★ Fix-up 3 (2.5, T's check S2 items 4–5) — the test was `looksLikeOwnershipQuestion` (any "my ", "i think", "i said",
    /// "do i ", "am i "…), so pushback in a web chat ("That is not what I said", "In my opinion…", "I think you've lost the
    /// thread") read as reaching for his library; with a time in it ("…this year") the notice went with no search at all,
    /// and Regenerate sent it again. Now: a title named strictly (quoted, or standing whole as words; one word only as a
    /// name, as amend 12-28h's "named"), or `reachesOwnThingsWhileOff`'s wording.
    func questionReachesLibrary(query: String, store: CorpusStore, held: Set<String>) async -> Bool {
        let named = Self.pinnedNodeIDs(question: query, nodes: store.nodes(in: selectedScope), strict: true).filter { !held.contains($0) }
        let titles = named.compactMap { id in store.nodes.first { $0.id == id }?.title }
        if !titles.isEmpty, Self.offTitleCounts(query, titles: titles) { return true }
        guard Self.reachesOwnThingsWhileOff(query) else { return false }
        if ComputedFacts.relativeWindow(question: query, today: Date(), calendar: .current) != nil { return true }
        let qvec = await CardEmbeddingService.shared.embed(query) ?? []
        let top = await store.askMatches(query: query, scope: selectedScope, topK: 4, queryVector: qvec).map(\.score).max() ?? 0
        return top >= CorpusStore.minRelevanceScore
    }

    #if DEBUG
    /// Fix-up 3 (2.5) — the CONTROL: the test as it was at 42e912f9, for `-Fx3AppleSelfTest` part `offrule` only.
    func debugQuestionReachedLibraryBefore(query: String, store: CorpusStore, held: Set<String>) async -> Bool {
        if !Self.pinnedNodeIDs(question: query, nodes: store.nodes(in: selectedScope)).filter({ !held.contains($0) }).isEmpty { return true }
        if ComputedFacts.relativeWindow(question: query, today: Date(), calendar: .current) != nil, Self.looksLikeOwnershipQuestion(query) { return true }
        guard Self.looksLikeOwnershipQuestion(query) else { return false }
        let qvec = await CardEmbeddingService.shared.embed(query) ?? []
        let top = await store.askMatches(query: query, scope: selectedScope, topK: 4, queryVector: qvec).map(\.score).max() ?? 0
        return top >= CorpusStore.minRelevanceScore
    }
    #endif

    // MARK: - Sweep 2a — the Librarian recorder's rows (IDs, scores, counts; never text). No-ops unless it is on.

    private func recordTurnStart(query: String, turnNo: Int) {
        guard LibRec.isOn else { return }
        LibRec.question(query)
        LibRec.set("turn", .int(turnNo))
        LibRec.set("mode", .token(corpusAware ? "library" : "general"))
        let route: LibRecValue
        switch ModelRouter.active {
        case .foundationModel: route = .token("apple")
        case .ollama: route = .token("server")
        case .host: route = .token("host")
        case .local: route = .token("local")
        case .anthropic: route = .token("claude")
        }
        LibRec.set("route", route)
        LibRec.set("model", .label(activeModelLabel.replacingOccurrences(of: " ", with: "-")))
        LibRec.set("thinking", .bool(thinkEnabled))
        let scope: LibRecValue
        switch selectedScope {
        case .corpus: scope = .token("library")
        case .collection: scope = .token("collection")
        case .nodeIDs: scope = .token("sample")
        }
        LibRec.set("scope", scope)
        LibRec.set("webKey", .bool(WebSearchBackend.hasKey))
        LibRec.set("wikipedia", .bool(WikipediaGrounding.isOn))
        // The question's class, as the app's own rules see it (each is a phrase rule; none is a model call).
        LibRec.set("rules", .row([
            ("searchIntent", .bool(Self.looksLikeSearchIntent(query))),
            ("timeSensitive", .bool(WebGrounding.isTimeSensitive(query))),
            ("currentState", .bool(WebGrounding.asksCurrentState(query))),
            ("factual", .bool(WebGrounding.isFactualQuestion(query))),
            ("ownership", .bool(Self.looksLikeOwnershipQuestion(query))),
            ("followUp", .bool(Self.looksLikeWorkingSetFollowUp(query))),
            ("range", .bool(ComputedFacts.looksLikeRangeQuestion(query))),
            ("writtenAbout", .bool(Self.writtenAboutSubject(query) != nil)),
            ("namedTerms", .int(Self.namedTerms(query).count)),
        ]))
    }

    private static func recordRetrieval(passages: [BlockMatch], cards: [CardMatch],
                                        ranking: [(nodeID: String, aggregate: Float, top: Float, count: Int)],
                                        augmented: Bool, pinned: [String], titleMatched: [String], dominant: String?,
                                        narrowedTo: Int?, named: Bool, question: String, store: CorpusStore) {
        LibRec.set("retrievalAugmented", .bool(augmented))
        // Keyword evidence beside each score (measurement only — nothing reads it): how many of the question's content
        // words the candidate contains, and how many of those are RARE in this library (in ≤ 5 % of entries' titles and
        // summaries). The design sheet tests relevance bars against these.
        let qTokens = contentTokens(question)
        let (df, total) = lexicalDF(store)
        func isRare(_ t: String) -> Bool { df[t, default: 0] * 20 <= max(total, 20) }
        let qRare = qTokens.filter(isRare)
        LibRec.set("questionTokens", .int(qTokens.count))
        LibRec.set("questionRareTokens", .int(qRare.count))
        func hits(_ text: String) -> (all: Int, rare: Int) {
            let t = contentTokens(text)
            return (qTokens.intersection(t).count, qRare.intersection(t).count)
        }
        let titles = Dictionary(store.nodes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        LibRec.set("cutoffs", .row([
            ("passageFloor", .num(Double(CorpusStore.minRelevanceScore))), ("namedPassageBar", .num(0.70)),
            ("cardFloor", .num(Double(CorpusStore.cardRelevanceFloor))), ("dominanceTop", .num(0.70)),
            ("dominanceCount", .int(2)), ("offerAggregate", .num(1.3)), ("offerLead", .num(1.5)),
            ("perEntryPassages", .int(CorpusStore.maxBlocksPerNode)),
        ]))
        let bar = named ? Float(0.70) : CorpusStore.minRelevanceScore
        for m in passages {
            let h = hits(m.block.text), th = hits(titles[m.nodeID] ?? "")
            LibRec.add("passages", [("node", .id(m.nodeID)), ("block", .id(m.block.blockID)),
                                    ("score", .num(Double(m.score))), ("clearsBar", .bool(m.score >= bar)),
                                    ("lexHits", .int(h.all)), ("rareHits", .int(h.rare)), ("titleHits", .int(th.all))])
        }
        LibRec.set("cardsOverFloor", .int(cards.count))
        for c in cards.prefix(20) {
            let h = hits(c.gist + " " + (titles[c.nodeID] ?? ""))
            LibRec.add("cards", [("node", .id(c.nodeID)), ("score", .num(Double(c.score))),
                                 ("lexHits", .int(h.all)), ("rareHits", .int(h.rare))])
        }
        for r in ranking.prefix(8) {
            LibRec.add("ranking", [("node", .id(r.nodeID)), ("aggregate", .num(Double(r.aggregate))),
                                   ("top", .num(Double(r.top))), ("count", .int(r.count))])
        }
        LibRec.set("pinned", .list(pinned.map { .id($0) }))
        LibRec.set("titleMatched", .list(titleMatched.prefix(6).map { .id($0) }))
        if let dominant { LibRec.set("dominant", .id(dominant)) }
        if let narrowedTo { LibRec.set("narrowedTo", .int(narrowedTo)) }
    }

    /// Document frequency of each content word over the entries' titles and summaries (for the recorder's "rare word"
    /// column). Rebuilt when the entry count changes; only ever computed while the recorder is on.
    private static var lexicalDFCache: (count: Int, df: [String: Int]) = (0, [:])
    private static func lexicalDF(_ store: CorpusStore) -> (df: [String: Int], total: Int) {
        let nodes = store.nodes
        if lexicalDFCache.count == nodes.count, !lexicalDFCache.df.isEmpty { return (lexicalDFCache.df, nodes.count) }
        var df: [String: Int] = [:]
        for n in nodes { for t in contentTokens(n.title + " " + n.summary) { df[t, default: 0] += 1 } }
        lexicalDFCache = (nodes.count, df)
        return (df, nodes.count)
    }

    private static func recordPacket(plan: TurnPlan, candidates: [NumberedCandidate]) {
        LibRec.mark("retrievedMs")
        LibRec.set("planMode", .label(plan.mode))
        for c in candidates.sorted(by: { $0.number < $1.number }) {
            let kind: LibRecValue = c.isEntryRead ? (c.isPartialRead ? .token("read-partial") : .token("read")) : (c.isCard ? .token("card") : .token("passage"))
            LibRec.add("sent", [("n", .int(c.number)), ("node", .id(c.nodeID)), ("kind", kind),
                                ("chars", .int(c.charCount)), ("score", .num(Double(c.score))),
                                ("origin", .label(c.origin.rawValue))])
        }
        LibRec.set("packet", .row([
            ("chars", .int(plan.packetChars)), ("systemChars", .int(plan.systemPrompt.count)),
            ("estTokens", .int(plan.estTokens)), ("windowTokens", .int(plan.windowTokens)),
            ("budgetChars", .int(plan.budgetChars)), ("reusedEntries", .int(plan.reusedEntries)),
            ("computedFacts", .bool(plan.modelText.contains("COMPUTED FACTS"))),
            ("readInFull", .int(plan.readReceipt?.readInFull ?? 0)), ("skimmed", .int(plan.readReceipt?.skimmed ?? 0)),
            ("partial", .bool(plan.readReceipt?.partial ?? false)),
        ]))
        LibRec.set("alwaysCite", .list(plan.alwaysCiteIndicesList.map { .int($0) }))
    }

    // MARK: - Sweep 2b · 1e — "What can you do?", from real settings

    /// The answer to a question about the Librarian (`LibrarianSelfAnswer`): the model answering now, the web switch and
    /// key, and whether another brain exists on this device.
    func selfAnswerText() async -> String {
        let route = ModelRouter.active
        var apple = false, name = "", answering: Double?
        switch route {
        case .foundationModel:
            apple = true
            answering = BrainStrength.appleIntelligenceB
        case .host:
            let tag = await ModelRouter.resolveActiveModelName()   // the resident (else first) model's tag
            name = tag == ModelRouter.remoteRestingName ? tag : ChatProvenance.displayName(route: .host, model: tag)
            answering = tag == ModelRouter.remoteRestingName ? nil : BrainStrength.of(tag: tag, display: name)
        case .ollama, .local:
            name = await ModelRouter.resolveActiveModelName()       // already the friendly name
            answering = name == ModelRouter.remoteRestingName ? nil : BrainStrength.of(tag: HostCatalog.server.chosen?.tag ?? "", display: name)
        case .anthropic:
            name = await ModelRouter.resolveActiveModelName()       // "Claude Sonnet 5.5" (the list's own name)
            answering = nil                                          // no size to compare: never says a stronger brain exists
        }
        // Step 5 — Claude with Anthropic's search can search with no key of the user's.
        var web: LibrarianSelfAnswer.Web = !WebSearchBackend.isEnabled ? .off
            : WebSearchBackend.hasKey ? .on : .needsKey(WebSearchBackend.provider.keyName)
        if case .anthropic = route, ClaudeSearch.current != nil { web = .on }
        let available = Self.brainStrengths()
        let stronger = BrainStrength.strongerAvailable(answering: answering, available: available)
        MacProofLog.note("2.6", "stronger brain: answering \(answering.map { "\($0)" } ?? "unknown") · available \(available.map { $0.map { "\($0)" } ?? "?" }) → line \(stronger)")
        return LibrarianSelfAnswer.text(apple: apple, modelName: name, web: web, strongerExists: stronger)
    }

    /// Sweep 2b · 1f — the catalog row of the model answering this turn is measured not to use tools. s68 review: the
    /// model is the turn's one resolution (`SearchWriterStore.answering`, the one the request names), not a third
    /// derivation (it was the Host's resident row / the server's cached `chosen`).
    static func answeringModelCantSearch(_ a: SearchWriterStore.Answering?) -> Bool {
        guard let a else { return false }
        let rows = a.route == .mac ? HostCatalog.shared.models : HostCatalog.server.models
        return LibrarianSelfAnswer.cantSearch(rows.first { $0.tag == a.model })
    }

    /// Sweep 2c · 2.6 — the strength of every brain this device can use (`BrainStrength`; nil = size unknown): Apple
    /// Intelligence when it runs here, each installed model on the paired Mac, each installed model on the user's own
    /// server. Read from the catalogs the app already holds: nothing here asks a server. (Replaces 2b's
    /// `brainOptionCount`, a count with no order: the line showed whenever there were two brains.)
    static func brainStrengths() -> [Double?] {
        var out: [Double?] = ModelRouter.onDeviceAvailable ? [BrainStrength.appleIntelligenceB] : []
        if HostPairing.load() != nil { out += HostCatalog.shared.installed.map { BrainStrength.of(tag: $0.tag, display: $0.display) } }
        if ModelRouter.configuredEndpoint != nil { out += HostCatalog.server.installed.map { BrainStrength.of(tag: $0.tag, display: $0.display) } }
        return out
    }

    /// live-29 (B5) — one Apple Intelligence turn grounded in the active provider's top results (`AppleWebGrounding`).
    /// Nothing back (or throttled) → the plain turn; nothing back still counts as a search (never the training-data line).
    /// live-30 (A1) — a follow-up searches a standalone query; the results are labelled as the app's search (never "you
    /// provided"); the provider is asked for 8 so three remain without social hosts; the turn shows the search row.
    /// `webKey: false` (live-32) — no search key: Wikipedia only; nothing is sent (false) when it has no passage.
    @discardableResult
    private func appleWebSend(query: String, chat: ChatSession, webKey: Bool = true) async -> Bool {
        // live-33 — the pipeline (`WebEvidence`): the rewrite's query → the provider's results with their text + the
        // Wikipedia articles for the same query → the passages reranked by meaning on-device → those, numbered by source.
        let (sq, result, rr) = await WebEvidence.appleEvidence(question: query, chat: chat, webKey: webKey)
        let searchQuery = sq.query
        let links = rr.links
        // Review fix 1 — the Private check kept the words back (the search, or the keyless Wikipedia lookup): nothing went,
        // and the row says so, as for any kept-back search.
        let notSent = result.notSentPrivate && links.isEmpty
        if !webKey && links.isEmpty && !notSent { return false }
        let searched = notSent ? false : webKey ? !result.unavailable && !result.rateLimited : true
        let hasWiki = links.contains(where: WikipediaGrounding.isPassage)
        let label = notSent ? ToolResult.notSentRowLabel
            : links.isEmpty ? "Searched the web — nothing relevant"   // nothing came back, or nothing cleared the rerank
            : hasWiki ? (webKey ? "Searched the web and Wikipedia" : "Read Wikipedia") : "Searched the web"
        // the row shows the query and the sources the model saw
        let typedOnly = sq.how == WebEvidence.typedOnlyHow   // ★ 1.10 — the chat holds a Private entry: his words only
        let row = ChatSession.ToolActivity(icon: "magnifyingglass", label: label, detail: searchQuery, links: links, wordsBy: .app,
                                           asTyped: typedOnly ? true : nil)
        defer { if typedOnly { chat.noteWebWithheld() } }
        guard !links.isEmpty else {
            // Sweep 2b · 1d (news route e, decisions 2026-11-21) — a news / time-sensitive question whose search came back
            // with nothing usable: the app says so itself. No model call (9 of 12 such answers were news from memory), no
            // "+ web" caption; the "Searched the web — nothing relevant" row stays. Other questions keep the labelled
            // general answer below.
            if webKey, searched, WebGrounding.isTimeSensitive(question: query, query: searchQuery) {
                chat.appendSearchEmptyAnswer(userText: query, activity: AppleWebGrounding.live29 ? nil : row)
                return true
            }
            await chat.send(displayText: query, modelText: query, systemPrompt: privateSystemPrompt, citations: nil,
                            generalKnowledge: true, webResults: searched ? 0 : nil,
                            searchActivity: (searched || notSent) && !AppleWebGrounding.live29 ? row : nil)
            return true
        }
        let pk = AppleWebGrounding.packet(links: links)
        let turn = AppleWebGrounding.turn(question: query, query: searchQuery, results: pk.results, voice: Self.plainVoice + standingVoiceSuffix,
                                          topStories: WebGrounding.isTopStories(query))
        await chat.send(displayText: query, modelText: turn.modelText, systemPrompt: turn.systemPrompt,
                        citations: pk.citations, generalKnowledge: true, webResults: pk.citations.count,
                        searchActivity: AppleWebGrounding.live29 ? nil : row,
                        webPassages: EvidenceSupport.text(links))   // live-34 (2): the line is judged by these
        return true
    }

    /// ★ Review s69 (finding 1) — THE way the app starts a Librarian turn: the Ask bar, the Sample's tap-to-send, and the two
    /// offers all start here, through `ChatSession.startTurn` (bound to the chat on screen when tapped: if that chat is left
    /// while the turn runs it goes on in its own chat; Stop reaches it). ★ Review s69d — while a turn of another chat runs
    /// (or one of this chat's), nothing starts: the controls are off, and this refuses as the backstop (nothing taken from
    /// the composer, nothing shown or sent).
    @discardableResult func startAsk(_ question: String, store: CorpusStore, chat: ChatSession) -> Bool {
        guard start(chat, { await self.groundedSend(query: question, store: store, chat: chat); chat.endPendingQuestion(question) }) else { return false }
        chat.showPendingQuestion(question)   // sweep 1 · 1.2 — the question shows at once (a Library turn reads first)
        return true
    }
    /// ★ Review s69e — the Ask send's enabled state (the button, Return): the turn can start now in the chat it would start in.
    func askCanStart(chat: ChatSession, newChat: Bool) -> Bool {
        #if DEBUG
        if ChatSession.debugS69eOld { return !chat.isTurnBusy }   // the control: c56b07ab's guard
        #endif
        return chat.canStartTurnNow(newChat: newChat)
    }
    /// ★ Review s69e (finding 1) — the Ask bar's send and the Sample's tap-to-send (`typed`: the words are the composer's).
    /// Nothing happens unless the turn can start now (`ChatSession.canStartTurnNow`, for the chat it would start in):
    /// `open` (a new chat from the launcher, the view) runs only then, and the composer is cleared only once the turn has
    /// started — a refused send keeps the typed words and the chips, and never leaves an empty chat behind.
    @discardableResult func send(_ question: String, typed: Bool, store: CorpusStore, chat: ChatSession, newChat: Bool,
                                 open: () -> Void) -> Bool {
        guard !askUnavailable, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              askCanStart(chat: chat, newChat: newChat) else { return false }
        #if DEBUG
        if ChatSession.debugS69eOld {   // the control: c56b07ab's order (cleared, a new chat opened, then refused)
            if typed { inputText = "" }
            open()
            return startAsk(question, store: store, chat: chat)
        }
        #endif
        open()
        guard startAsk(question, store: store, chat: chat) else { return false }
        if typed { inputText = "" }
        return true
    }
    /// "Search the web instead" — taken only in the chat whose answer it is under.
    func startWebSearchOffer(store: CorpusStore, chat: ChatSession) {
        guard webSearchOffer(in: chat) != nil else { return }
        start(chat) { await self.acceptWebSearchOffer(store: store, chat: chat) }
    }
    /// "Read it in full" — taken only in the chat whose answer it is under.
    func startReadInFullOffer(store: CorpusStore, chat: ChatSession) {
        guard readInFullOffer(in: chat) != nil else { return }
        start(chat) { await self.acceptReadInFullOffer(store: store, chat: chat) }
    }
    @discardableResult private func start(_ chat: ChatSession, _ work: @escaping @MainActor () async -> Void) -> Bool {
        #if DEBUG
        if ChatSession.debugOldEntryPaths { Task { await work() }; return true }   // the control: the bare Task of ec82e054
        #endif
        let scope = selectedScope   // review s69b — the room the turn is asked in, kept for it
        return chat.startTurn { await TurnScope.$current.withValue(scope) { await work() } }
    }

    /// Brief AI5 — the user tapped "Search the web instead" under an empty Library
    /// answer. Clear the offer, flip to General (the AH4 chip morph animates on the
    /// surface off the `corpusAware` change), and re-send the SAME question — which now
    /// runs the AI4 General path: with a key the search is forced; without one the AF3
    /// no-key notice appears. Re-sending is exactly `groundedSend`, so nothing about the
    /// tool/nudge/refusal-guard logic is duplicated here.
    func acceptWebSearchOffer(store: CorpusStore, chat: ChatSession) async {
        await chat.ensureBound("Search the web instead") { await self.acceptWebSearchOfferBound(store: store, chat: chat) }
    }
    private func acceptWebSearchOfferBound(store: CorpusStore, chat: ChatSession) async {
        // ★ Review s69 (finding 1) — only the offer made in this chat (an offer from another chat never acts here).
        guard let query = webSearchOffer(in: chat) else { ChatBoundary.log("an offer from another chat was not taken here"); return }
        pendingWebSearchOffer = nil
        skipLibraryOnce = true   // Part C — this one question goes to the web; the chat's library switch doesn't move
        chat.showPendingQuestion(query)   // sweep 1 · 1.2
        await groundedSend(query: query, store: store, chat: chat)
        chat.endPendingQuestion(query)
    }

    /// Brief BS3 — the user tapped "Read *Title* in full?" under a survey answer. Force-read that
    /// entry for the re-asked turn (`forcedReadNodeID`, treated as a pin by `corpusCandidates`) and
    /// re-send the SAME question. Re-sending is exactly `groundedSend`, so routing/delivery/receipt
    /// all flow through the one path — this just changes which entry gets read in full.
    func acceptReadInFullOffer(store: CorpusStore, chat: ChatSession) async {
        await chat.ensureBound("Read it in full") { await self.acceptReadInFullOfferBound(store: store, chat: chat) }
    }
    private func acceptReadInFullOfferBound(store: CorpusStore, chat: ChatSession) async {
        // ★ Review s69 (finding 1) — only the offer made in this chat (it never re-asks in, or removes a turn of, another).
        guard let offer = readInFullOffer(in: chat) else { ChatBoundary.log("an offer from another chat was not taken here"); return }
        pendingReadInFullOffer = nil
        forcedReadNodeID = offer.nodeID
        // Brief BU1 — this is a RE-ASK of the SAME question, so it REPLACES that turn's answer
        // instead of asking it twice (measured: 1 user turn → 2 before this).
        chat.prepareForReask()
        chat.showPendingQuestion(offer.query)   // sweep 1 · 1.2 — the re-asked question stays on screen while it reads
        await groundedSend(query: offer.query, store: store, chat: chat)
        chat.endPendingQuestion(offer.query)
        chat.clearReaskRemoved()
    }

    /// ★ Brief BU1 — THE ONE CONSTRUCTOR. Given the routed candidates (or an empty room), assemble
    /// the entire grounded turn as a single immutable `TurnPlan`: the display bubble, the packet
    /// (`modelText`, with the always-changing question at the TAIL — BU4 prefix-caching), the system
    /// prompt, the citation chips, the always-cite set, and the read/skim receipt — all derived
    /// together, right here, and NOWHERE ELSE. `groundedSend` hands the plan's fields to ONE
    /// `chat.send`; the DEBUG record and the trace read the SAME plan. This is what makes "the
    /// receipt claims a read the request doesn't carry" impossible by construction.
    func makeTurnPlan(query: String, candidates: [NumberedCandidate], empty: Bool,
                      receipt: ChatSession.Message.ReadReceipt?, store: CorpusStore,
                      previous: (packets: [String], systemPrompt: String)? = nil) -> TurnPlan {
        let window = ModelRouter.contextWindowTokens
        let budget = askContextCharBudget()
        // EMPTY room (Brief AB3/BU3 case 8) — the bare question, NO candidates → no [n] instruction, no chips; a 0/0
        // receipt so the footer still reports "No matching entries" (BR3 — every Library turn reports what it read).
        // Sweep 2b · 1b (T 2026-11-21) — under the plain General prompt with nothing about notes in it, on every route
        // (the measured arm); the app writes the no-match line above the answer (1c), never the model.
        guard !empty else {
            let r = ChatSession.Message.ReadReceipt(readInFull: 0, skimmed: 0, partial: false)
            return TurnPlan(displayText: query, modelText: query, systemPrompt: privateSystemPrompt,
                            citations: nil, alwaysCiteIndices: [], readReceipt: r,
                            mode: "empty", readNodeIDs: [], candidateCount: 0, cardCount: 0,
                            passageCount: 0, cardNodeIDs: [], chipIndices: [],
                            windowTokens: window, budgetChars: budget, readTitle: nil)
        }
        // READ / SURVEY — the retrieved context, then the question LAST (BU4: no volatile text at the
        // top; the stable system-prompt + packet prefix is what Ollama can KV-cache across turns).
        // T ruling (2026-10-09) — CACHE-FRIENDLY FOLLOW-UPS. An entry the previous turn already sent IN FULL under the
        // same [n] header is not sent again: the history replays that packet byte-for-byte, so the model still has the
        // text and Ollama reuses the cached prefix. The turn then keeps the previous turn's system prompt too (any
        // change there would break the prefix at its first byte). The caller checks the history really carries it.
        let reusedCands = previous.map { prev in
            candidates.filter { c in c.isEntryRead && prev.packets.contains { $0.contains(Self.entryReadHeader(for: c, store: store) + "\n") } }
        } ?? []
        let reused = Set(reusedCands.map(\.nodeID))
        entriesSentAbove = reused
        defer { entriesSentAbove = [] }
        let context = buildAskContext(candidates: candidates, store: store)
        // Brief CI — COMPUTED FACTS (today, ages, ranges, scope) at the TAIL, just before the question:
        // it carries today + ages (volatile daily), so it stays out of BU4's cacheable prefix.
        let facts = computedFacts(query: query, candidates: candidates, store: store,
                                  allowance: Self.factsAllowance(budget: budget))
        let cardN = candidates.filter { $0.isCard }.count
        let thin = (!candidates.contains(where: { !$0.isCard }) && cardN > 0 && cardN < 3) ? cardN : 0
        // Part F — on the user's own server or Mac the turn says what it carries (the opening stays the same).
        let opening = Self.carriesChat ? smallOpening : nil
        let turnLine = opening == nil ? "" : Self.turnLine(hasReads: candidates.contains { $0.isEntryRead },
                                                           hasCards: candidates.contains { $0.isCard },
                                                           hasPassages: candidates.contains { !$0.isCard && !$0.isEntryRead },
                                                           thin: thin) + "\n\n"
        let modelText = """
        Some of your notes were retrieved for you — they may or may not be relevant to the question:

        \(context)
        \(facts.map { "\n" + $0 + "\n" } ?? "")
        \(turnLine)\(ordinalLine(candidates, store: store))\(Self.packetEnd)Question: \(query)
        """
        let chips = Self.citationChips(from: candidates, store: store)
        let alwaysCite = Self.alwaysCiteNumbers(candidates)
        let readTitle = candidates.first(where: { $0.isEntryRead })
            .flatMap { c in store.nodes.first(where: { $0.id == c.nodeID })?.title }
        var freshSystem = askSystemPrompt(hasReads: candidates.contains { $0.isEntryRead },
                                          hasCards: candidates.contains { $0.isCard },
                                          hasPassages: candidates.contains { !$0.isCard && !$0.isEntryRead },
                                          hasPartial: receipt?.partial == true,
                                          hasFacts: facts != nil)
        // Session 3 audit fix — a THIN survey (1–2 cards, no passages) used to be discarded as an empty room ("No entries
        // match" with two Mara notes right there). It is sent now, with this line so a stray card isn't cited under an
        // unrelated answer (measured: "Paris" under a reading-list entry's chip).
        if thin > 0 { freshSystem += "\n\n" + Self.thinSurveyLine(thin) }
        var plan = TurnPlan(
            displayText: query, modelText: modelText,
            systemPrompt: opening ?? (reused.isEmpty ? freshSystem : (previous?.systemPrompt ?? freshSystem)),
            citations: chips, alwaysCiteIndices: alwaysCite, readReceipt: receipt,
            mode: (receipt?.readInFull ?? 0) > 0 ? "read" : "survey",
            readNodeIDs: candidates.filter { $0.isEntryRead }.map { $0.nodeID },
            candidateCount: candidates.count,
            cardCount: candidates.filter { $0.isCard }.count,
            passageCount: candidates.filter { !$0.isCard && !$0.isEntryRead }.count,
            cardNodeIDs: candidates.filter { $0.isCard }.sorted { $0.number < $1.number }.map { $0.nodeID },
            chipIndices: (chips ?? []).map { $0.index }.sorted(),
            windowTokens: window, budgetChars: budget, readTitle: readTitle)
        plan.reusedEntries = reused.count
        plan.reusedHeaders = reusedCands.map { Self.entryReadHeader(for: $0, store: store) + "\n" }
        // T ruling (2026-10-09) — a FIRST read says how long it will take: tokens ÷ this Mac's measured prefill speed.
        if plan.mode == "read", reused.isEmpty {
            plan.estimateSeconds = PrefillSpeed.estimateSeconds(chars: plan.systemPrompt.count + plan.modelText.count)
        }
        return plan
    }

    #if DEBUG
    /// Brief BN1 — `-LibrarianTrace`: dump the exact Ask packet per Library turn (Release-inert), all
    /// sourced from the ONE `TurnPlan` so what the trace prints is what shipped. `overWindow=YES-BUG`
    /// would mean Ollama is about to front-truncate (system + entry dropped) — with the BT2 cap it
    /// must never fire; it is the "never silent" guard.
    private func logTrace(plan: TurnPlan, candidates: [NumberedCandidate]) {
        NSLog("[LibrarianTrace] mode=%@ provider=%@ window~tokens=%d budgetChars=%d candidates=%d packetChars=%d estTokens=%d readInFull=%d skimmed=%d partial=%@ overBudget=%@ overWindow=%@",
              plan.mode, "\(ModelRouter.active)", plan.windowTokens, plan.budgetChars, plan.candidateCount,
              plan.packetChars, plan.estTokens, plan.readReceipt?.readInFull ?? 0, plan.readReceipt?.skimmed ?? 0,
              (plan.readReceipt?.partial ?? false) ? "yes" : "no",
              plan.packetChars > plan.budgetChars ? "yes" : "no",
              plan.estTokens > plan.windowTokens ? "YES-BUG" : "no")
        for c in candidates.sorted(by: { $0.number < $1.number }) {
            let kind = c.isEntryRead ? (c.isPartialRead ? "READ(partial)" : "READ-IN-FULL") : (c.isCard ? "CARD" : "passage")
            NSLog("[LibrarianTrace]   [%d] node=%@ score=%.3f chars=%d %@ origin=%@",
                  c.number, c.nodeID, c.score, c.charCount, kind, c.origin.rawValue)
        }
    }
    #endif

    /// Brief BN2–BN5 — route the corpus-Ask turn (read vs survey), then assemble the numbered
    /// candidate list + the read/skim receipt. FIND, THEN READ (protocol north star): passages/cards
    /// FIND which entries are relevant; the answer comes from entries READ.
    ///
    /// A turn is a READ when ANY of:
    ///   1/2. An entry is PINNED — the question NAMES an entry (a quoted/verbatim title, `pinnedNodeIDs`).
    ///   3.   It's a WORKING-SET FOLLOW-UP (BN4) — a deixis question ("analyze that document") about an
    ///        entry already read this conversation → re-read the SAME entry, NO fresh similarity search.
    ///   4.   One entry DOMINATES the aggregate passage scores (`dominantReadEntry`).
    /// Otherwise it's a SURVEY (today's cards + ≤3/node passages).
    ///
    /// Mutates the carry state (S2 stable `[n]`) and the chat's working set (BN4). The caller builds
    /// the prompt + chips and sends with the receipt.
    private func corpusCandidates(query: String, store: CorpusStore, chat: ChatSession,
                                  claudeOwnThingsSkipsHeld: Bool = false) async -> (candidates: [NumberedCandidate], empty: Bool, receipt: ChatSession.Message.ReadReceipt?) {
        // BN3 — the char budget for everything retrieved, DERIVED from the active backend's window.
        // Brief CI §1.4 — minus the COMPUTED FACTS allowance, reserved BEFORE retrieval fills the packet, so
        // packet + facts can never exceed the plan's budget (I4 holds with the facts counted as packet).
        let fullBudget = askContextCharBudget()
        let budget = fullBudget - Self.factsAllowance(budget: fullBudget)
        turnScopeNote = nil
        turnRange = nil
        turnReadAll = nil
        turnOrdinal = nil
        firstPassMode = ""
        firstPassNamedIDs = []
        firstPassTopPassage = [:]

        // S2 — retrieval query = current question + the previous USER turn in this chat (first turn:
        // bare question), so a follow-up keeps its subject — S3: only when it IS a follow-up (`retrievalQuery`).
        let previousUserTurn = chat.messages.last { $0.role == .user }?.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let retrievalQuery = Self.retrievalQuery(question: query, previousUserTurn: previousUserTurn)

        // BS3 — a one-shot forced read (the "Read … in full?" survey-lead offer was tapped) acts
        // exactly like a pin for THIS turn, then clears. Otherwise BN2 trigger #1 — PIN: a quoted
        // title, or a title verbatim in the question (`pinnedNodeIDs`); detect against the CURRENT
        // question, not the augmented query.
        var forcedID = takeChosenEntry(chat) ?? forcedReadNodeID   // Part C — the plus's entry is read first, then held
        forcedReadNodeID = nil
        // ★ Fix-up 3 (2.8, T's check C1) — "And the second note?" on a small model: the entry the last answer cited second
        // is read whole, like a pin, instead of a fresh skim of the library on the question's words (it skimmed 22
        // entries, renumbered them, and the model took an unrelated one for "the second"). Claude holds the chat and
        // resolves it itself: unchanged.
        let onClaude: Bool = { if case .anthropic = ModelRouter.active { return true }; return false }()
        if forcedID == nil, !onClaude,
           let (id, word) = Self.ordinalPointer(query, previous: chat.messages.last { $0.role == .assistant }),
           store.nodes.contains(where: { $0.id == id && !store.isHidden($0) && CloudBoundary.admit($0) }) {
            forcedID = id
            turnOrdinal = (id, word)
            #if DEBUG
            debugOrdinalTarget = id
            #endif
        }
        let pinnedIDs: [String] = {
            if let forcedID, store.nodes.contains(where: { $0.id == forcedID && !store.isHidden($0) }) { return [forcedID] }
            return Self.pinnedNodeIDs(question: query, nodes: store.nodes(in: selectedScope))
        }()
        let pinning = !pinnedIDs.isEmpty
        // live-29 (1) — "What did I write / note / save about X?" (`LibrarianSubjectLookup.swift`): the entries in this
        // room that NAME X are found by their words (or X's initials), not left to the embedding — the best read in
        // full, the rest chips; many → a survey over just them; none, when X is a name → the app says so itself (no
        // model call, no unrelated survey to misread). "My <collection> entries…" surveys that collection (SL-S2).
        lookupSubject = nil; lookupFoundIDs = []; lookupNothingFound = nil
        var lookupRead: [String] = []
        var surveyOnly: Set<String>? = nil
        if !pinning, Self.isSubjectLookupEnabled {
            let roomNodes = store.nodes(in: selectedScope)
            if let subject = Self.writtenAboutSubject(query), let lookup = SubjectLookup(subject: subject) {
                let (strong, weak) = await Self.entriesNaming(lookup, nodes: roomNodes, store: store)
                let primary = strong.isEmpty ? weak : strong
                if !primary.isEmpty {
                    lookupSubject = subject
                    lookupFoundIDs = primary + (strong.isEmpty ? [] : weak)
                    if primary.count <= 6 { lookupRead = primary } else { surveyOnly = Set(primary) }
                } else if lookup.isName {
                    lookupNothingFound = Self.nothingFoundAnswer(subject: subject, roomName: lookupRoomName(store: store),
                                                                 sampleCount: await sampleEntriesNaming(lookup, store: store))
                    carriedCandidates = []; carriedChatID = chat.id
                    LibRec.set("decision", .token("none(subject)"))
                    NSLog("[LibrarianRouting] turn=%d mode=none(subject) subject=\"%@\" room=%@", chat.messages.filter { $0.role == .user }.count + 1,
                          subject, lookupRoomName(store: store))
                    firstPassMode = "none(subject)"; return ([], true, nil)
                }
            } else if let members = Self.collectionSurveyMembers(query, store: store, roomNodes: roomNodes) {
                surveyOnly = members
            }
        }
        let searchScope: CanvasScope = surveyOnly.map { .nodeIDs($0) } ?? selectedScope
        // BN2 trigger #2 — the question NAMES an entry by TITLE MATCH: looser than the strict
        // quoted/verbatim pin (punctuation-normalised, word-order-independent), so "what's in my
        // Annual Lab Tests?" names the "Annual – Lab Tests" entry even without quotes or the exact
        // en-dashed form. A pin wins when both fire (it's the more explicit signal).
        let titleMatchedIDs = (pinning || !lookupRead.isEmpty || surveyOnly != nil) ? []
            : Self.titleMatchedEntryIDs(question: query, nodes: store.nodes(in: selectedScope))
        // A NAMED entry (pin OR title match) is an explicit single/few-entry focus → READ it, drop
        // the tangential card survey, hold non-named passages to the higher 0.70 bar.
        let namedIDs = pinning ? pinnedIDs : titleMatchedIDs
        let named = !namedIDs.isEmpty
        firstPassNamedIDs = Set(namedIDs)

        let turnIndex = chat.messages.filter { $0.role == .user }.count + 1
        let carriedAll = (carriedChatID == chat.id) ? carriedCandidates : []

        // Brief BX — the WORKING-SET carry decision moved BELOW retrieval (was a deictic-only early
        // return here). It now CARRIES BY DEFAULT: a non-deictic follow-up like "which values are out
        // of range?" must keep the lab entry open, not fall to survey (T's glucose error). Retrieval
        // below tells carry ("the entry is still near / it's deictic") apart from switch (a different
        // entry named or dominates) and general (nothing near the set). See the carry block after
        // `dominant` is computed.

        // ── Normal routing ──────────────────────────────────────────────────────────────────────
        // AA1 — embed the retrieval query ONCE; the passage scan and the card scan share it (empty on
        // embed failure → both re-embed and also fail → no candidates → bare question, as before).
        let qvec = await CardEmbeddingService.shared.embed(retrievalQuery) ?? []

        // live-29 (1) — a subject lookup that found ≤ 6 entries naming X READS them: the best one (and a second if it
        // fits) in full, the others as passages / chips. No carry: the question named its own subject.
        if !lookupRead.isEmpty {
            LibRec.set("subjectFound", .int(lookupFoundIDs.count))
            let readTargets = Array(lookupRead.prefix(2))
            let readSet = Set(readTargets)
            let rest = lookupFoundIDs.filter { !readSet.contains($0) }
            let restPassages = rest.isEmpty ? [] : await store.blocksForNodes(query: query, nodeIDs: rest, topK: 12, queryVector: qvec)
            var restCards: [CardMatch] = []
            for id in rest.prefix(4) {
                guard let node = store.nodes.first(where: { $0.id == id }) else { continue }
                let gist = node.substrateSummary?.isEmpty == false ? node.substrateSummary! : node.summary
                restCards.append(CardMatch(nodeID: id, gist: gist.isEmpty ? node.title : gist, score: 0))
            }
            let (candidates, receipt) = await buildReadPacket(
                readTargets: readTargets, rankedPassages: restPassages, cards: restCards,
                carried: carriedAll.filter { !$0.isCard }, budget: budget, queryVector: qvec, store: store)
            carriedCandidates = candidates; carriedChatID = chat.id
            let empty = candidates.isEmpty
            Self.logRouting(turnIndex: turnIndex, query: retrievalQuery, mode: "read(subject)",
                            candidates: candidates, receipt: receipt, budget: budget,
                            scope: selectedScope, store: store)
            firstPassMode = "read(subject)"; return (candidates, empty, empty ? nil : receipt)
        }

        // ★ Librarian rebuild step 3 (design 1.5 + open points 1 and 6) — A TIME NAMED IN THE QUESTION CHOOSES THE ENTRIES.
        // "What was I thinking about in June?" read 1 of the 18 June entries by similarity (pilot §4: every model 0–1 of
        // 8 key points); every in-range entry's one-line summary lifted the same models to 2–5 of 8. So the window now
        // CHOOSES: every entry dated in it, then the ladder — all of them whole when they fit (Claude: under the cost
        // line; a local model: its read budget), else every one's title, date and one-line summary plus the most relevant
        // whole ones that fit. The model and the user are told which.
        if !named, surveyOnly == nil, !ComputedFacts.asksForAFact(query),
           let w = ComputedFacts.relativeWindow(question: query, today: Date(), calendar: .current) {
            if let dated = await datedPacket(window: w, query: query, store: store, budget: budget, queryVector: qvec) {
                carriedCandidates = dated.candidates; carriedChatID = chat.id
                Self.logRouting(turnIndex: turnIndex, query: query, mode: "read(dated)", candidates: dated.candidates,
                                receipt: dated.receipt, budget: budget, scope: selectedScope, store: store)
                LibRec.set("decision", .token("dated"))
                firstPassMode = "read(dated)"; return (dated.candidates, dated.candidates.isEmpty, dated.receipt)
            }
        }

        // Passages (DEPTH), diversified ≤3/node. These FIND the relevant entries; they are not the
        // answer surface. live-29 (1): `searchScope` narrows to the found entries / the named collection.
        let general = await store.askMatches(query: retrievalQuery, scope: searchScope, topK: 12, queryVector: qvec)

        // A NAMED entry (pin or title match) suppresses cards (AA); otherwise the room's cards
        // carry the survey/skim breadth.
        let cards: [CardMatch] = named
            ? []
            : await store.cardMatches(query: retrievalQuery, scope: searchScope, queryVector: qvec)

        // BN2 — rank ENTRIES by aggregate score, then decide READ vs SURVEY.
        let ranking = Self.entryRanking(passages: general)
        // Session 3 audit fix (T 2026-10-09) — WHICH entry to read (dominance, the range table, the read-in-full offer) is
        // decided on the CURRENT question alone. The prior-turn-augmented query re-read the previous entry: "What is
        // the capital of France?" after a Bolex read answered "Paris" under a Bolex chip + "Read in full" footer.
        // Retrieval breadth (passages, cards) still uses the augmented query, so a follow-up keeps its subject.
        let decisionRanking: [(nodeID: String, aggregate: Float, top: Float, count: Int)]
        // …except a deictic follow-up ("what insights can you derive from THIS?"): it IS about the previous turn.
        if retrievalQuery != query, !Self.looksLikeWorkingSetFollowUp(query) {
            let curVec = await CardEmbeddingService.shared.embed(query) ?? qvec
            decisionRanking = Self.entryRanking(passages: await store.askMatches(query: query, scope: selectedScope, topK: 12, queryVector: curVec))
        } else {
            decisionRanking = ranking
        }
        firstPassTopPassage = Dictionary(decisionRanking.map { ($0.nodeID, $0.top) }, uniquingKeysWith: max)
        // live-29 (1) — a survey of the found entries / a named collection is a survey: no single entry takes it over.
        let dominant = surveyOnly != nil ? nil : Self.dominantReadEntry(ranking: decisionRanking, store: store)   // nil → no single dominator
        if LibRec.isOn {
            Self.recordRetrieval(passages: general, cards: cards, ranking: decisionRanking, augmented: retrievalQuery != query,
                                 pinned: pinnedIDs, titleMatched: titleMatchedIDs, dominant: dominant,
                                 narrowedTo: surveyOnly?.count, named: named, question: query, store: store)
        }
        // ★ Part C (T 11-20 / 12-27; audit 4.5) — no entry state: nothing holds a follow-up to an entry, nothing lets go
        // with a note, nothing moves the pill. What the chat HOLDS (entries read whole earlier in this chat, on any route;
        // the sidecar) is read again for a question only when the phone's search puts a held entry first for it; then
        // they go together (a small model's room permitting). Replaces the pill's entry carry (F2, F3).
        let skipHeld = claudeOwnThingsSkipsHeld && Self.claudeAboutOwnThings(query) && !Self.claudePointsBackToHeld(query)
        let held = skipHeld ? [] : heldEntries(chat, store: store)   // review s67 2, 5 (Claude's first pass only)
        var heldTargets: [String] = []
        var heldTrigger = ""
        var rankOn = true
        #if DEBUG
        rankOn = !debugHeldRankOff   // R2-3's row: the mention test through the real turn
        #endif
        // s66 — an entry the chat doesn't hold that dominates the search on the follow-up's words (a word both share) doesn't
        // take the follow-up away from what the chat holds: the mention test still runs (fix 17); a dominant HELD entry is
        // read as before.
        // Review s66 closing finding 3 — this applies on EVERY route, small models included, on purpose: it is fix 17's
        // intent (a follow-up about what the chat holds reads the held entries again) and `corpusCandidates` is the one
        // sorter both routes share, so a Claude-only branch would split what "a follow-up" means between them. The cost
        // on a small model: when the mention test fires, the non-held dominant entry is not read that turn (`rankedPassages`
        // and `cards` are empty on the held path), so "And what did the plumber's quote say about it?" after the kitchen
        // budget reads the budget again. A gate run on the final build measures it; on Claude nothing new is sent either
        // way, and Claude can still look for the quote itself.
        let dominantHeld = dominant.map { held.contains($0) } ?? false
        if !named, !dominantHeld, surveyOnly == nil, !held.isEmpty {
            if rankOn, let top = decisionRanking.first, held.contains(top.nodeID), top.top >= CorpusStore.minRelevanceScore {
                heldTargets = Array(decisionRanking.map(\.nodeID).filter { held.contains($0) }.prefix(2))
                heldTrigger = "rank"
            } else {
                // ★ Review fix 17 (bench U1) — a follow-up ABOUT what the chat holds reads it again even when the phone's
                // search on its words alone doesn't rank it first ("And who is the cabinet supplier?" after the kitchen
                // budget): the old carry's mention test, derived from the sidecar's held set (newest first, ≤ 2) — every
                // name the question uses is in the held entries, and the question points back or uses one of their words.
                // A question naming something they don't mention ("…capital of France?") or none of whose words they use
                // (a general question) is not about them.
                let newest = Array(ChatReading.shared.heldWhole(chat.id).filter { held.contains($0) }.prefix(2))
                var text = ""
                for id in newest { text += await store.fullEntryText(nodeID: id) + "\n" + (store.nodes.first { $0.id == id }?.title ?? "") + "\n" }
                // ★ Review fix R2-3 — the test is `heldMention` (a real pointer, or its uncommon words mentioned there).
                if !newest.isEmpty, Self.heldMention(query, heldText: text) { heldTargets = newest; heldTrigger = "mention" }
            }
        }
        if !heldTargets.isEmpty {
            let targets = heldTargets
            LibRec.set("heldTrigger", .token(heldTrigger == "rank" ? "rank" : "mention"))
            #if DEBUG
            debugHeldTrigger = heldTrigger
            #endif
            let (candidates, receipt) = await buildReadPacket(
                readTargets: targets, rankedPassages: [], cards: [],
                carried: carriedAll, budget: budget, queryVector: qvec, store: store)
            carriedCandidates = candidates; carriedChatID = chat.id
            let empty = candidates.isEmpty
            LibRec.set("decision", .token("read(held)"))
            Self.logRouting(turnIndex: turnIndex, query: retrievalQuery, mode: "read(held)",
                            candidates: candidates, receipt: receipt, budget: budget,
                            scope: selectedScope, store: store)
            firstPassMode = "read(held)"; return (candidates, empty, empty ? nil : receipt)
        }
        // Brief CI §2.6 — a RANGE question reads its range TABLE. "Which of my lab values are out of range?"
        // shares one title token with "Annual – Lab Tests" (title match needs 2) and the terse table embeds
        // too weakly to dominate → it surveyed a "Result [n]" fragment (CI-0 P1a, 9/9). Narrowed (Companion):
        // explicit range phrasing, or a bare high/low/elevated/abnormal only WITH a measurement word; and the
        // range-bearing entry (≥3 parsed result rows) must be in the TOP-5 retrieved.
        let rangeTarget: String? = (named || dominant != nil || surveyOnly != nil || !Self.isRangeRoutingEnabled
                                    || !ComputedFacts.looksLikeRangeQuestion(query))
            ? nil : await Self.rangeBearingTarget(ranking: decisionRanking, cards: cards, store: store)

        if let rangeTarget { LibRec.set("rangeTarget", .id(rangeTarget)) }
        // Sweep 2b · 1a — THE STOPGAP BAR (T 2026-11-20). A question that names no entry (no pin, title match, subject
        // lookup, range target or open-entry follow-up — all of which returned or set their flag above) and whose best
        // passage scores under the bar found nothing that really matches: the no-match path (the app's line, the plain
        // prompt, nothing cited). Passages only — one-line summaries (cards) alone no longer count as a match.
        // `dominant` needs a 0.70 passage, so it never trips the bar.
        if !named, rangeTarget == nil, surveyOnly == nil {
            let top = decisionRanking.map(\.top).max() ?? 0
            LibRec.set("stopgapTop", .num(Double(top)))
            if Self.stopgapSendsNoMatch(bestPassage: top, query: query) {
                carriedCandidates = []; carriedChatID = chat.id
                Self.logRouting(turnIndex: turnIndex, query: retrievalQuery, mode: "empty(bar)", candidates: [],
                                receipt: .init(readInFull: 0, skimmed: 0, partial: false), budget: budget,
                                scope: selectedScope, store: store)
                LibRec.set("decision", .token("empty(bar)"))
                firstPassMode = "empty(bar)"; return ([], true, nil)
            }
        }
        if named || dominant != nil || rangeTarget != nil {
            // READ targets + BS1 AMBIGUITY. A pin reads all pinned entries; a title match that named
            // ONE entry reads it; a title match that named 2+ entries reads the TOP by aggregate
            // passage score and lists the rest as CHIPS (BS1 — the user still sees the alternatives
            // without learning to pin); dominance reads the single dominant entry.
            func agg(_ id: String) -> Float { ranking.first { $0.nodeID == id }?.aggregate ?? 0 }
            let readTargets: [String]
            var ambiguousChipIDs: [String] = []
            if pinning {
                readTargets = namedIDs
            } else if named {
                if titleMatchedIDs.count <= 1 {
                    readTargets = titleMatchedIDs
                } else {
                    // Session 3 audit fix — the TITLE score decides (IDF-weighted overlap, newest first on a tie);
                    // the aggregate passage score was arbitrary when neither had passages ("Lab Tests 2024" vs "2025").
                    let ranked = titleMatchedIDs
                    readTargets = [ranked[0]]
                    ambiguousChipIDs = Array(ranked.dropFirst().prefix(4))   // the other named entries → chips
                }
            } else if let dominant {
                readTargets = [dominant]
            } else {
                readTargets = [rangeTarget!]
            }
            let readSet = Set(readTargets)
            // Non-target passages become labelled skim passages; non-target cards become one-line
            // summaries. For a NAMED entry, non-named passages still clear the higher 0.70 bar (S3).
            let bar: Float = named ? 0.70 : CorpusStore.minRelevanceScore
            let skimPassages = general.filter { !readSet.contains($0.nodeID) && $0.score >= bar }
            var skimCards = named ? [] : cards.filter { !readSet.contains($0.nodeID) }
            // BS1 — the other title-matched entries become chips even though a NAMED turn suppresses
            // the survey: build a card per one (its gist = the node summary) so it's a tappable source.
            for id in ambiguousChipIDs where !readSet.contains(id) {
                if let node = store.nodes.first(where: { $0.id == id }) {
                    let gist = (node.substrateSummary?.isEmpty == false ? node.substrateSummary! : node.summary)
                    skimCards.append(CardMatch(nodeID: id, gist: gist, score: agg(id)))
                }
            }
            // A NAMED turn drops carried CARDS (AA); dominance keeps the full carry for stable [n].
            // Rebuild step 1 — naming an entry moves the pill to it: the entry read before is not carried along (bench FU9:
            // the old entry's whole text stayed in the packet and its price leaked into the new answer).
            let carried = named ? carriedAll.filter { !$0.isCard && !$0.isEntryRead } : carriedAll
            let (candidates, receipt) = await buildReadPacket(
                readTargets: readTargets, rankedPassages: skimPassages, cards: skimCards,
                carried: carried, budget: budget, queryVector: qvec, store: store)
            carriedCandidates = candidates; carriedChatID = chat.id
            let empty = candidates.isEmpty
            let mode = named ? (pinning ? "read(pin)" : "read(title)") : (dominant != nil ? "read(dominance)" : "read(range)")
            // Told before the answer (option (b)): an entry the user didn't name was read because the words matched it.
            if !named, let t = readTargets.first.flatMap({ id in store.nodes.first { $0.id == id }?.title }) {
                turnScopeNote = [turnScopeNote, Self.matchedReadNote(title: t)].compactMap { $0 }.joined(separator: " ")
            }
            Self.logRouting(turnIndex: turnIndex, query: retrievalQuery, mode: mode,
                            candidates: candidates, receipt: receipt, budget: budget,
                            scope: selectedScope, store: store)
            firstPassMode = mode; return (candidates, empty, empty ? nil : receipt)
        }

        // ── SURVEY (today's path) ─────────────────────────────────────────────────────────────────
        // AA2 — shape sets the passage/card budget split.
        let verdict = Self.retrievalShape(passages: general, pinning: false, store: store)
        var generalFiltered = general.filter { $0.score >= CorpusStore.minRelevanceScore }
        var orderedCards = cards
        // Brief BU3 — "MY …" QUESTIONS PUT THE USER'S OWN ENTRIES FIRST. Measured on the real path:
        // "How would you describe my thoughts on technology?" ranked a saved
        // psychology article above everything T wrote — its internal passage density is a document
        // artefact (a long encyclopedia page has many on-topic blocks), not evidence that it holds
        // the user's thinking. A possessive question is ABOUT the user, so a thing they AUTHORED
        // outranks a thing they merely SAVED. This is a stable partition (relative order kept inside
        // each group) applied BEFORE the budget prefix, so the shortlist can't be all saved articles.
        if Self.looksLikeOwnershipQuestion(query) {
            func isOwn(_ nodeID: String) -> Bool {
                guard let n = store.nodes.first(where: { $0.id == nodeID }) else { return false }
                return n.cardProvenance().kind != .savedLink
            }
            generalFiltered = generalFiltered.filter { isOwn($0.nodeID) } + generalFiltered.filter { !isOwn($0.nodeID) }
            orderedCards = orderedCards.filter { isOwn($0.nodeID) } + orderedCards.filter { !isOwn($0.nodeID) }
        }
        let newPassages = Array(generalFiltered.prefix(verdict.shape.passageBudget))
        let newCards = Array(orderedCards.prefix(verdict.shape.cardBudget))
        // Carry unions both kinds, but never a stale full-entry read into a survey (a survey is a new
        // topic — a prior read's `.entry` must not leak in as a source).
        let candidates = Self.assembleCandidates(
            carried: carriedAll.filter { !$0.isEntryRead }, pinned: [],
            newPassages: newPassages, newCards: newCards, budget: budget)

        carriedCandidates = candidates
        carriedChatID = chat.id

        // Brief AB3 — "empty" = nothing at all. Session 3 audit fix (T 2026-10-09): a survey with 1–2 cards and no
        // passages used to count as EMPTY too — the cards were discarded and the model told "No entries in this library
        // match" while two Mara notes sat right there. A thin survey is still a survey (the prompt already says the
        // entries may not all be relevant); only a truly empty room gets the empty prompt.
        let empty = candidates.isEmpty

        // Brief BS3 — a survey where ONE entry clearly leads offers "Read *Title* in full?" (so the
        // user need never learn to pin). Fires only when the lead is strong: top aggregate ≥ 1.3
        // (≈ two ~0.65 passages) AND ≥ 2 passages AND ≥ 1.5× the runner-up — set from the fixture
        // (survey tops run ~0.5–0.6, a genuine single-entry lookup sums higher). Not on every survey.
        // Brief BU3 — a SAVED ARTICLE never triggers the offer. The dominance READ already gates on
        // provenance (BN2c: `.note`/`.document`, never `.savedLink`), but the offer did NOT — so the
        // one path that could still hand a whole Wikipedia page to the model as "the answer" was the
        // friendly button under a survey. Measured: "my thoughts on technology" offered *a saved
        // psychology article*, and accepting it read that article in full (receipt: "Read *a saved
        // psychology article* in full"). Same rule, both paths: an entry the user SAVED is a locator, not
        // the authority on what the user thinks.
        if !empty, let lead = decisionRanking.first, lead.aggregate >= 1.3, lead.count >= 2,
           surveyOnly?.contains(lead.nodeID) ?? true,   // live-29 (1): a narrowed survey never offers an entry outside it
           (decisionRanking.count == 1 || lead.aggregate >= 1.5 * (decisionRanking[1].aggregate)),
           let node = store.nodes.first(where: { $0.id == lead.nodeID }),
           node.cardProvenance().kind != .savedLink {
            pendingReadInFullOffer = ReadInFullOffer(query: query, nodeID: lead.nodeID, title: node.title)
        }

        Self.logCandidates(turnIndex: turnIndex, query: retrievalQuery, candidates: candidates, shape: verdict, scope: selectedScope, empty: empty, store: store)
        LibRec.set("decision", .token(empty ? "empty" : "survey"))
        LibRec.set("shape", .label(verdict.shape.rawValue))
        LibRec.set("survey", .row([("passagesOverFloor", .int(generalFiltered.count)), ("passageBudget", .int(verdict.shape.passageBudget)),
                                   ("cardsOverFloor", .int(orderedCards.count)), ("cardBudget", .int(verdict.shape.cardBudget)),
                                   ("ownFirst", .bool(Self.looksLikeOwnershipQuestion(query))),
                                   ("readOffer", .bool(pendingReadInFullOffer != nil))]))
        let receipt: ChatSession.Message.ReadReceipt? = empty ? nil : Self.surveyReceipt(candidates: candidates)
        firstPassMode = empty ? "empty" : "survey"; return (candidates, empty, receipt)
    }

    // MARK: - Brief BN2/BN3 — entry ranking, the read/survey router, and the read-in-full packet

    /// Brief BN2 — rank ENTRIES (not fragments) by aggregate relevance. Aggregate = SUM of an
    /// entry's passage scores in the diversified ≤3/node list. SUM over MAX (reported in the CC
    /// report): the "find, then read" target is the entry that owns MULTIPLE strong passages — a lab
    /// panel is many rows; the Bolex note, several mentions — which sum rewards and max would tie
    /// against a one-passage tangential hit. The ≤3/node cap already bounds sum's length bias to
    /// three blocks, so a long article can't run away on raw fragment count. Best entry first.
    static func entryRanking(passages: [BlockMatch]) -> [(nodeID: String, aggregate: Float, top: Float, count: Int)] {
        var agg: [String: (sum: Float, top: Float, count: Int)] = [:]
        for m in passages {
            var e = agg[m.nodeID] ?? (0, 0, 0)
            e.sum += m.score
            e.top = max(e.top, m.score)
            e.count += 1
            agg[m.nodeID] = e
        }
        return agg.map { (nodeID: $0.key, aggregate: $0.value.sum, top: $0.value.top, count: $0.value.count) }
            .sorted { $0.aggregate > $1.aggregate }
    }

    /// Brief BN2 — the DOMINANCE test (read trigger #4). The top-ranked entry dominates → READ when:
    ///   (a) its top passage ≥ 0.70 — a genuinely strong hit, above the 0.60 inclusion floor;
    ///   (b) it contributes ≥ 2 passages — concentration, not a lone chunk; AND
    ///   (c) it's a possession the user READS — their own note (`.note`) or a document they added
    ///       (`.document`), NOT a saved web article (`.savedLink`).
    /// (c) is the fixture discriminator (reported): "what do my lab test results reveal?" is
    /// dominated by the Medical *document* → READ; "what are my thoughts on technology?" is dominated
    /// by the *a saved psychology article* saved article, whose internal passage density is a document
    /// artefact — a broad theme with many entries, not a single-entry target → stays SURVEY. (A named
    /// saved-article read, e.g. the Villanova link, still routes via a pin, not dominance.) Returns
    /// the dominant node id, or nil when no entry dominates.
    /// Brief CI §2.6 — the TOP-5 retrieved entries (entry ranking first, then card order, de-duplicated) in a
    /// TOTAL order (aggregate desc, node id asc — `entryRanking` alone has no tie-break); the first that is
    /// RANGE-BEARING (≥ 3 confidently-parsed result rows in its read text) is read in full.
    static func rangeBearingTarget(ranking: [(nodeID: String, aggregate: Float, top: Float, count: Int)],
                                   cards: [CardMatch], store: CorpusStore) async -> String? {
        var top: [String] = []
        let ordered = ranking.sorted { $0.aggregate != $1.aggregate ? $0.aggregate > $1.aggregate : $0.nodeID < $1.nodeID }
        for r in ordered where !top.contains(r.nodeID) { top.append(r.nodeID); if top.count == 5 { break } }
        if top.count < 5 { for c in cards where !top.contains(c.nodeID) { top.append(c.nodeID); if top.count == 5 { break } } }
        for id in top {
            if ComputedFacts.rangeRows(in: await store.fullEntryText(nodeID: id)).count >= 3 { return id }
        }
        return nil
    }

    /// DEBUG A/B switch for the gauntlet: `-CIRangeRoutingOff YES` disables the §2.6 trigger.
    static var isRangeRoutingEnabled: Bool {
        #if DEBUG
        return !UserDefaults.standard.bool(forKey: "CIRangeRoutingOff")
        #else
        return true
        #endif
    }

    static func dominantReadEntry(ranking: [(nodeID: String, aggregate: Float, top: Float, count: Int)], store: CorpusStore) -> String? {
        guard let leader = ranking.first else { return nil }
        guard leader.top >= 0.70, leader.count >= 2 else { return nil }
        guard let node = store.nodes.first(where: { $0.id == leader.nodeID }) else { return nil }
        let kind = node.cardProvenance().kind
        guard kind == .note || kind == .document else { return nil }
        return leader.nodeID
    }

    /// Brief BU3 — is this question ABOUT THE USER ("my thoughts on technology", "what do I think
    /// about…", "things I've written")? Then what they AUTHORED outranks what they merely SAVED (see
    /// the survey's own-first partition). Deliberately a phrase matcher, not a classifier (T's
    /// standing "no question classifier" ruling, same posture as `looksLikeWorkingSetFollowUp`).
    /// Possessives only — a bare "technology" question is a normal survey with no ownership claim.
    /// Sweep 2b · 1a — also picks the stopgap's gentler bar. Kept a SUBSTRING match on purpose (the bar was measured
    /// with it): "economy " / " minerals" also read as ownership — known, left for graded evidence.
    static func looksLikeOwnershipQuestion(_ query: String) -> Bool {
        let q = query.lowercased()
        let phrases = ["my ", " mine", "i think", "i thought", "i believe", "i wrote", "i've written",
                       "i have written", "i said", "i feel", "my own", "do i ", "did i ", "am i ",
                       "have i ", "about me", "of mine"]
        return phrases.contains(where: { q.contains($0) })
    }

    /// Sweep 2b · 1a — the stopgap relevance bar (T 2026-11-20): the best passage must reach 0.66, or 0.60 when the
    /// question is about the user's own things ("my…", "did I…") — a wrong "no close match" costs more there.
    static let stopgapBar: Float = 0.66
    static let stopgapOwnBar: Float = 0.60
    static func stopgapBar(for query: String) -> Float {
        var bar = stopgapBar, own = stopgapOwnBar
        #if DEBUG
        // A/B only (`-StopgapBar 0` turns the bar off; `-StopgapOwnBar x`). Release always uses the constants.
        if UserDefaults.standard.object(forKey: "StopgapBar") != nil { bar = Float(UserDefaults.standard.double(forKey: "StopgapBar")) }
        if UserDefaults.standard.object(forKey: "StopgapOwnBar") != nil { own = Float(UserDefaults.standard.double(forKey: "StopgapOwnBar")) }
        #endif
        return looksLikeOwnershipQuestion(query) || asksFirstPersonConditional(query) ? min(bar, own) : bar
    }
    /// Sweep 2b · 1d follow-up (gauntlet P6a) — a first-person conditional ("If I worked 12 hours a week, how much would
    /// I earn?") asks about the user's own situation too, so the stopgap uses the gentler bar. The stopgap's only:
    /// `looksLikeOwnershipQuestion` also drives BU3's own-first survey partition and stays as it is. No bare "if i " /
    /// "should i " (they catch general-knowledge questions: "What happens if I mix bleach and vinegar?").
    static func asksFirstPersonConditional(_ query: String) -> Bool {
        let q = query.lowercased().replacingOccurrences(of: "’", with: "'")
        return ["if i did", "if i do", "would i ", "could i ", "i'd earn", "will i "].contains(where: { q.contains($0) })
    }
    /// True when the turn takes the no-match path: nothing named, and the best passage under the bar.
    static func stopgapSendsNoMatch(bestPassage: Float, query: String) -> Bool {
        bestPassage < stopgapBar(for: query)
    }

    /// Brief BS2, kept by sweep 2b · 1b (T 2026-11-21) — an entry the app READ IN FULL for this question (named, subject
    /// lookup, dominance, range, open-entry carry) is always a source chip, even with no inline [n]. "No chip by rule"
    /// covers SURVEYED entries only (cards and passages): they become chips only when the answer cites or names them.
    static func alwaysCiteNumbers(_ candidates: [NumberedCandidate]) -> Set<Int> {
        Set(candidates.filter { $0.isEntryRead }.map { $0.number })
    }

    /// Brief BN4 — does this question read as a FOLLOW-UP about the open entry (the working set)
    /// rather than a fresh topic? A deliberately simple matcher — no classifier (T's standing "no
    /// question classifier" ruling; same posture as `looksLikeSearchIntent`): an explicit reference
    /// phrase ("that document", "tell me more", "analyze it", "go deeper"…), OR a SHORT question
    /// (≤ 6 words) leaning on a bare deictic ("it", "that", "this", "those"). A fresh, self-contained
    /// question introduces its own nouns → matches none of these → routes normally (new topic).
    /// The NAMES a question uses: capitalised words not at a sentence start ("Bolex", "Mara") and tokens mixing letters
    /// and digits ("H16"). Empty for most questions.
    static func namedTerms(_ q: String) -> [String] {
        let words = q.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        var out: [String] = []
        for (i, w) in words.enumerated() {
            let core = w.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).replacingOccurrences(of: "'s", with: "")
            guard core.count >= 2 else { continue }
            let atStart = i == 0 || (words[i - 1].last.map { ".!?".contains($0) } ?? false)
            let mixed = core.rangeOfCharacter(from: .letters) != nil && core.rangeOfCharacter(from: .decimalDigits) != nil
            if mixed || (!atStart && core.first?.isUppercase == true && core != "I") { out.append(core) }
        }
        return out
    }

    /// ★ S3 / BXe — the packet's closing line. Without it the question ran straight on from the last passage and the
    /// 4B read "Question: What is the capital of France?" as PART of a research note ("contains … a test question"),
    /// then re-answered the previous question from the history. Graders split the packet on this prefix.
    static let packetEndLine = "END OF NOTES. The question below is the newest message in this conversation — answer it, not an earlier one."
    private static var packetEnd: String {
        #if DEBUG
        // S3 A/B — `-GauntletNoPacketEnd YES` measures the packet WITHOUT the closing line (the pre-S3 shape).
        if UserDefaults.standard.bool(forKey: "GauntletNoPacketEnd") { return "" }
        #endif
        return packetEndLine + "\n\n"
    }

    /// S2 — the retrieval query: the current question + the previous USER turn, so a follow-up keeps its subject.
    /// ★ S3 / BXe — ONLY for a follow-up. A question that NAMES something the previous question didn't is a new
    /// subject: "What is the capital of France?" right after "What did I write about my Bolex H16?" retrieved the
    /// Bolex packet and the model answered the Bolex question (2/2 on T's corpus). Deixis ("…from this?") always folds;
    /// an un-named follow-up ("Which values are out of range?") still folds, so it keeps its subject.
    static func retrievalQuery(question: String, previousUserTurn: String?) -> String {
        guard let prev = previousUserTurn, !prev.isEmpty else { return question }
        if !looksLikeWorkingSetFollowUp(question) {
            let names = namedTerms(question)
            if !names.isEmpty, !names.allSatisfy({ ComputedFacts.mentions(prev, $0) }) { return question }
        }
        return "\(question)\n\(prev)"
    }

    /// ★ Fix-up 3 (2.8) — a short follow-up pointing at an item of the last answer by its place ("And the second note?",
    /// "the first one", "What about the last?"): the entry that answer cited in that place, in the order its citations
    /// first appear in its text. Nil for anything else ("the second half", "the Second World War", a long question, an
    /// answer with no inline citations).
    static func ordinalPointerTarget(_ query: String, previous: ChatSession.Message?) -> String? { ordinalPointer(query, previous: previous)?.id }
    static func ordinalPointer(_ query: String, previous: ChatSession.Message?) -> (id: String, word: String)? {
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard words.count <= 8, let prev = previous, let cites = prev.citations, !cites.isEmpty else { return nil }
        let places = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5, "last": -1]
        let pattern = #"\bthe\s+(first|1st|second|2nd|third|3rd|fourth|4th|fifth|5th|last)(?:\s+(?:one|note|entry|item|point|thing|link|article|of them|of those))?\s*(?:[?.!]|$)"#
        guard let m = q.range(of: pattern, options: .regularExpression) else { return nil }
        let word = q[m].split(separator: " ").dropFirst().first.map { String($0).trimmingCharacters(in: CharacterSet.letters.union(.decimalDigits).inverted) } ?? ""
        guard let place = places[word] else { return nil }
        // The cited numbers in the order they first appear in the answer.
        var order: [Int] = []
        let text = prev.text as NSString
        if let re = try? NSRegularExpression(pattern: #"\[(\d{1,3})\]"#) {
            for r in re.matches(in: prev.text, range: NSRange(location: 0, length: text.length)) {
                if let n = Int(text.substring(with: r.range(at: 1))), !order.contains(n), cites.contains(where: { $0.index == n }) { order.append(n) }
            }
        }
        // One entry can sit under two numbers: the places count entries, not numbers.
        var ids: [String] = []
        for n in order { if let id = cites.first(where: { $0.index == n })?.nodeID, !ids.contains(id) { ids.append(id) } }
        guard !ids.isEmpty else { return nil }
        if place == -1 { return ids.last.map { ($0, word) } }
        return place <= ids.count ? (ids[place - 1], word) : nil
    }

    /// ★ Fix-up 3 (2.8) — the packet says what "the second" points at (DRAFT model-facing wording, T's): the read entry's
    /// number in THIS packet, which isn't the number the last answer gave it (a small model's packet numbers afresh). Empty
    /// on every other turn, so no other request changes.
    func ordinalLine(_ candidates: [NumberedCandidate], store: CorpusStore) -> String {
        guard let o = turnOrdinal, let c = candidates.first(where: { $0.nodeID == o.id && $0.isEntryRead }) else { return "" }
        let title = store.nodes.first { $0.id == o.id }?.title ?? ""
        return "In the question, \u{201C}the \(o.word)\u{201D} is [\(c.number)] \u{201C}\(title)\u{201D}: the \(o.word) entry your last answer cited. Answer about that entry.\n\n"
    }

    nonisolated static func looksLikeWorkingSetFollowUp(_ query: String) -> Bool {
        let q = query.lowercased()
        let phrases = ["that document", "this document", "that entry", "this entry", "the entry",
                       "that article", "this article", "the article", "that note", "this note", "the note",
                       "that page", "this page", "tell me more", "more about", "more detail", "go deeper",
                       "dig deeper", "analyze it", "analyse it", "analyze that", "analyse that",
                       "expand on", "summarize it", "summarise it", "explain it", "explain that",
                       "what else", "read it", "read that", "in full"]
        if phrases.contains(where: { q.contains($0) }) { return true }
        // a question that ENDS on a bare pointer ("…can you derive from this?", "…say about it?") points at the open entry
        if let last = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last,
           ["it", "that", "this", "them", "those", "these"].contains(String(last)) { return true }
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.count <= 6 {
            let deictics: Set<String> = ["it", "that", "this", "them", "those", "these"]
            if words.contains(where: { deictics.contains($0) }) { return true }
        }
        return false
    }

    /// Brief BN3 — assemble the READ-mode packet. Fill order is the brief's: the TOP target's whole
    /// text → the second target's whole text if it fits → labelled passages for the next entries →
    /// one-line summaries for the rest, all within `budget`. An entry too big for the remaining
    /// budget degrades to its best passages ("partial", the model is told). Numbers continue from the
    /// carry (stable `[n]`); a re-read entry reuses its number. Never truncates mid-row — the read
    /// unit is whole blocks. Returns the candidates + the BN5 read/skim receipt.
    private func buildReadPacket(
        readTargets: [String],
        rankedPassages: [BlockMatch],
        cards: [CardMatch],
        carried: [NumberedCandidate],
        budget: Int,
        queryVector: [Float],
        store: CorpusStore,
        maxSkim: Int = 6
    ) async -> (candidates: [NumberedCandidate], receipt: ChatSession.Message.ReadReceipt) {
        var byIDNumber: [String: Int] = [:]
        for c in carried { byIDNumber[c.identity] = c.number }
        var maxNumber = carried.map(\.number).max() ?? 0
        func number(for identity: String) -> (n: Int, carried: Bool) {
            if let n = byIDNumber[identity] { return (n, true) }
            maxNumber += 1; return (maxNumber, false)
        }
        // Per-item overhead = the numbered header line ("[n] document — Title — read in full") +
        // the "\n\n———\n\n" / "\n\n---\n\n" separators `buildAskContext` inserts. `sectionReserve`
        // covers the once-per-turn framing (up to three "SECTION:\n" headers + the "Some of your
        // notes… END OF NOTES… Question:" wrapper) so the RENDERED packet never exceeds `budget` (BN3: never
        // overflow). Both are conservative — a slightly smaller packet is always safe.
        let overheadPerItem = 120
        // s65 — Part F moved the per-turn paragraph into the notes (`turnLine`, before END OF NOTES) on the server/Mac: it is
        // part of the rendered packet, so it is reserved too (gauntlet 9 at the forced 4K window: 5,397 > 5,124).
        let sectionReserve = 440 + (Self.carriesChat ? Self.turnLineReserve : 0)   // S3 — +120 for `packetEndLine`
        let ranking = Self.entryRanking(passages: rankedPassages)
        func aggregate(_ nodeID: String) -> Float { ranking.first { $0.nodeID == nodeID }?.aggregate ?? 1.0 }

        var out: [NumberedCandidate] = []
        var used = sectionReserve
        var partialAny = false
        let readSet = Set(readTargets)

        // 1/2. Read targets in full (top, then second if it fits, …).
        for nodeID in readTargets {
            guard let node = store.nodes.first(where: { $0.id == nodeID }) else { continue }
            let full = await store.readInFullText(nodeID: nodeID)   // Brief CI §4 — typed fields + block text
            let (num, wasCarried) = number(for: "full:\(nodeID)")
            let origin: NumberedCandidate.Origin = wasCarried ? .carried : .new
            let remaining = budget - used
            if !full.isEmpty && full.count + overheadPerItem <= remaining {
                let e = EntryRead(nodeID: nodeID, title: node.title, text: full, score: aggregate(nodeID), partial: false)
                out.append(NumberedCandidate(number: num, payload: .entry(e), origin: origin))
                used += full.count + overheadPerItem
            } else if out.isEmpty {
                // The FIRST target doesn't fit → its best passages (today's behaviour), marked partial.
                // Brief CI §4 — a PARTIAL read leads with the same typed-fields line (tiny, exact, high value).
                let fieldsLine = store.typedFieldsLine(nodeID: nodeID).map { $0 + "\n" } ?? ""
                let excerpts = await bestPassagesText(nodeID: nodeID, rankedPassages: rankedPassages,
                                                      queryVector: queryVector, budget: max(0, remaining - overheadPerItem - fieldsLine.count), store: store)
                let text = excerpts.isEmpty ? "" : fieldsLine + excerpts
                if !text.isEmpty {
                    let e = EntryRead(nodeID: nodeID, title: node.title, text: text, score: aggregate(nodeID), partial: true)
                    out.append(NumberedCandidate(number: num, payload: .entry(e), origin: origin))
                    used += text.count + overheadPerItem
                    partialAny = true
                }
            }
            // A LATER target that doesn't fit falls through to the skim sections below.
        }

        // BT2.3 — the skimmed context on a READ turn is ≤ ~6 items (a few labelled passages + a few
        // one-liners), not "everything that fits the window". The read entry is the answer surface;
        // skim is just breadth. Bounding the count keeps the packet small AND fast, on top of the
        // char budget. (SURVEY turns don't come through here — they assemble via `assembleCandidates`.)
        let maxSkimItems = maxSkim   // rebuild step 3 — the dated path lists every entry in range
        var skimCount = 0

        // 3. Labelled skim passages (≤3/node) from entries not read in full.
        var perNode: [String: Int] = [:]
        for m in rankedPassages where !readSet.contains(m.nodeID) {
            guard skimCount < maxSkimItems else { break }
            let cost = m.block.text.count + overheadPerItem
            guard used + cost <= budget else { break }
            let k = perNode[m.nodeID, default: 0]
            guard k < CorpusStore.maxBlocksPerNode else { continue }
            let (num, wasCarried) = number(for: m.block.blockID)
            out.append(NumberedCandidate(number: num, payload: .passage(m), origin: wasCarried ? .carried : .new))
            used += cost
            perNode[m.nodeID] = k + 1
            skimCount += 1
        }

        // 4. One-line summaries (cards) for the rest — not already read or shown as a passage.
        let shownNodes = Set(out.map { $0.nodeID })
        for card in cards where !readSet.contains(card.nodeID) && !shownNodes.contains(card.nodeID) {
            guard skimCount < maxSkimItems else { break }
            let cost = card.gist.count + overheadPerItem
            guard used + cost <= budget else { break }
            let (num, wasCarried) = number(for: "card:\(card.nodeID)")
            out.append(NumberedCandidate(number: num, payload: .card(card), origin: wasCarried ? .carried : .new))
            used += cost
            skimCount += 1
        }

        // BN5/BS3 receipt — entries read in full (with their TITLES, in packet order) vs distinct
        // entries merely skimmed. `partialModel` names the model for the BS3 "too long for {model}"
        // line (only when a read was partial).
        let readEntries = out.filter { $0.isEntryRead }
        let readNodes = Set(readEntries.map { $0.nodeID })
        let skimmedNodes = Set(out.filter { !$0.isEntryRead }.map { $0.nodeID }).subtracting(readNodes)
        let readTitles = readEntries.compactMap { c -> String? in
            if case .entry(let e) = c.payload { return e.title } else { return nil }
        }
        let receipt = ChatSession.Message.ReadReceipt(
            readInFull: readNodes.count, skimmed: skimmedNodes.count, partial: partialAny,
            readTitles: readTitles.isEmpty ? nil : readTitles,
            partialModel: partialAny ? activeModelLabel : nil)
        return (out, receipt)
    }

    /// Brief BN3 — the partial-read text for an entry too big for the budget: its best passages
    /// (today's fragment behaviour), as WHOLE blocks joined (never mid-row). Prefers the scored
    /// blocks already retrieved for this entry; else, with a query vector, fetches the entry's best
    /// blocks; else (a no-retrieval follow-up) falls back to the entry's HEAD blocks — always whole
    /// blocks, added until the budget is reached. Guarantees at least the first block (never empty).
    private func bestPassagesText(nodeID: String, rankedPassages: [BlockMatch], queryVector: [Float], budget: Int, store: CorpusStore) async -> String {
        var ranked: [String] = rankedPassages.filter { $0.nodeID == nodeID }.map { $0.block.text }
        if ranked.count < 3, !queryVector.isEmpty {
            let more = await store.blocksForNodes(query: "", nodeIDs: [nodeID], topK: 40, queryVector: queryVector)
            if !more.isEmpty { ranked = more.map { $0.block.text } }
        }
        return Self.readingOrderText(all: await store.entryBlockTexts(nodeID: nodeID), ranked: ranked, budget: budget)
    }

    /// Librarian rebuild step 2 (design open point 1, "long entries in reading order") — an entry too long for the budget
    /// is read IN ITS OWN ORDER: its opening parts first (about half the budget), then the later parts that best match
    /// the question, all shown in document order with the gaps marked, and a closing line saying where it stopped. Was:
    /// its best-scoring passages, out of order (the rules map's "27 of 60 chapters", read as a jumble). Whole blocks only;
    /// a block longer than the budget is cut at a line boundary (session 3: "Iron 50 10-150" → "Iron 50 10-15").
    nonisolated static func readingOrderText(all: [String], ranked: [String], budget: Int) -> String {
        func cutAtLine(_ t: String, _ n: Int) -> String {
            let head = String(t.prefix(n))
            guard head.count < t.count, let nl = head.lastIndex(of: "\n") else { return head }
            return String(head[..<nl])
        }
        let blocks = all.isEmpty ? ranked : all
        guard !blocks.isEmpty else { return "" }
        if blocks[0].count > max(budget, 200) { return cutAtLine(blocks[0], max(budget, 200)) }
        let closingReserve = 160
        let cap = max(200, budget - closingReserve)
        var chosen = Set<Int>()
        var used = 0
        // 1. The opening, in order, up to about half the budget.
        for (i, b) in blocks.enumerated() {
            let cost = b.count + 2
            if used + cost > cap / 2 && !chosen.isEmpty { break }
            if used + cost > cap { break }
            chosen.insert(i); used += cost
        }
        let opening = chosen.count
        // 2. The later parts that best match the question (in rank order), while they fit.
        if !all.isEmpty {
            var firstIndex: [String: Int] = [:]
            for (i, b) in all.enumerated() where firstIndex[b] == nil { firstIndex[b] = i }
            for t in ranked {
                guard let i = firstIndex[t], !chosen.contains(i) else { continue }
                let cost = t.count + 24
                if used + cost > cap { continue }
                chosen.insert(i); used += cost
            }
        }
        // 3. Rendered in document order, gaps marked.
        var out = ""
        var last = -1
        for i in chosen.sorted() {
            if last >= 0, i > last + 1 { out += "\n\n[… \(i - last - 1) part\(i - last - 1 == 1 ? "" : "s") not read …]" }
            out += (out.isEmpty ? "" : "\n\n") + blocks[i]
            last = i
        }
        if chosen.count < blocks.count {
            let later = chosen.count - opening
            out += "\n\n[Read in order: parts 1–\(opening) of \(blocks.count)"
                + (later > 0 ? ", and \(later) later part\(later == 1 ? "" : "s") that matched the question" : "")
                + ". The rest of this entry was not read.]"
        }
        return out
    }

    /// Brief BN5 — the survey turn's receipt: nothing read in full; every distinct entry in the
    /// packet was skimmed. Footer → "Skimmed N entries".
    static func surveyReceipt(candidates: [NumberedCandidate]) -> ChatSession.Message.ReadReceipt {
        ChatSession.Message.ReadReceipt(readInFull: 0, skimmed: Set(candidates.map { $0.nodeID }).count, partial: false)
    }

    #if DEBUG
    /// Brief S verify — headless retrieval probe. Runs the corpus retrieval +
    /// candidate assembly + S5 log for `query` WITHOUT invoking the model, then
    /// simulates the turn's commit (a user bubble) so a follow-up call exercises
    /// the S2 carry. Used by `-LibrarianRetrievalDiag`.
    func debugCorpusRetrieve(query: String, store: CorpusStore, chat: ChatSession) async {
        corpusAware = true
        _ = await corpusCandidates(query: query, store: store, chat: chat)
        chat.debugAppendUser(query)
    }

    /// Brief AC5 — the numbered candidate list (number → nodeID) for a single-turn
    /// query at `scope`, so `-PinResolveDiag` can map a transcript's `[n]` citations
    /// to the sample node the answer cited. No model, no carry (fresh chat).
    func debugNumberedCandidates(query: String, scope: CanvasScope, store: CorpusStore) async -> [(number: Int, nodeID: String)] {
        corpusAware = true
        selectedScope = scope
        let (candidates, _, _) = await corpusCandidates(query: query, store: store, chat: ChatSession())
        return candidates.map { ($0.number, $0.nodeID) }
    }

    /// Brief BN verify — build the EXACT Ask packet (system prompt + model text) + routing receipt
    /// for `query` WITHOUT sending, so `-LibrarianRoutingDiag` can confirm the route and dump the
    /// packet. Runs the full corpus router (BN2 route, BN3 read-in-full/budget, BN4 working set) and
    /// appends the user turn so a follow-up call exercises the working set + S2 carry.
    func debugBuildAskPacket(query: String, store: CorpusStore, chat: ChatSession) async
        -> (mode: String, nodeIDs: [String], model: String, receipt: ChatSession.Message.ReadReceipt?) {
        corpusAware = true
        let (candidates, empty, receipt) = await corpusCandidates(query: query, store: store, chat: chat)
        defer { chat.debugAppendUser(query) }   // so the NEXT call sees this as the previous user turn
        if empty { return ("empty", [], query, nil) }
        // BU1 — build via the ONE constructor, so this diag tests the SAME packet the real send ships
        // (it used to reproduce the "Some of your notes…" wrapper by hand — a drift surface).
        let plan = makeTurnPlan(query: query, candidates: candidates, empty: false, receipt: receipt, store: store)
        return (plan.mode, plan.readNodeIDs, plan.modelText, plan.readReceipt)
    }

    /// Brief BN3 verify — FORCE a read of specific node ids (bypassing the router), so the
    /// read-in-full packet, the model-derived budget, and the partial/receipt are testable
    /// DETERMINISTICALLY on the Simulator — whose CPU BGE scores too low to trigger dominance, and
    /// whose title-matching is the same code as device. `windowOverride` forces the backend window
    /// (4096 = FM's tight window). Returns the assembled context + the read receipt.
    func debugForceReadPacket(readTargets: [String], store: CorpusStore, windowOverride: Int? = nil) async
        -> (context: String, receipt: ChatSession.Message.ReadReceipt) {
        corpusAware = true
        let budget = askContextCharBudget(windowOverride: windowOverride)
        let (candidates, receipt) = await buildReadPacket(
            readTargets: readTargets, rankedPassages: [], cards: [],
            carried: [], budget: budget, queryVector: [], store: store)
        return (buildAskContext(candidates: candidates, store: store), receipt)
    }

    /// Brief AH2 verify — the carry-forward gate is keyed to the chat id, so the
    /// candidate list a NEW chat sees on its first turn is empty (a room change starts
    /// a new chat → candidates never cross rooms). Seed a carry for one chat id, then
    /// read it back for the same id (carries) and a different id (empty). No retrieval.
    func debugSeedCarry(count: Int, chatID: UUID) {
        carriedCandidates = (0..<count).map {
            NumberedCandidate(number: $0 + 1,
                              payload: .card(CardMatch(nodeID: "seed-\($0)", gist: "g", score: 0.9)),
                              origin: .carried)
        }
        carriedChatID = chatID
    }
    func debugCarriedCount(forChatID id: UUID) -> Int {
        (carriedChatID == id ? carriedCandidates : []).count
    }
    #endif

    // MARK: - Brief W1 — passage provenance (note vs collected source)

    /// The candidate's provenance kind + domain. A passage resolves from its block's
    /// item (W1); a card resolves at the whole-node granularity (AA3 `cardProvenance`).
    private static func provenance(for c: NumberedCandidate, store: CorpusStore) -> (kind: Node.BlockProvenance, domain: String?) {
        guard let node = store.nodes.first(where: { $0.id == c.nodeID }) else { return (.note, nil) }
        switch c.payload {
        case .passage(let m): return node.blockProvenance(forItemID: m.block.itemID)
        case .card:           return node.cardProvenance()
        case .entry:          return node.cardProvenance()   // BN3 — whole-entry read → whole-node provenance
        }
    }

    /// Prompt-header label — the user's own words are "your note"; collected sources
    /// are named so the model won't attribute them to the user.
    private static func provenanceLabel(_ kind: Node.BlockProvenance) -> String {
        switch kind {
        case .note:      return "your entry"
        case .savedLink: return "saved article"
        case .document:  return "document"
        case .imageText: return "image text"
        }
    }

    /// Chip secondary-line prefix — lowercase, no icon (the source list shows it too).
    private static func provenanceChipPrefix(_ kind: Node.BlockProvenance) -> String {
        switch kind {
        case .note:      return "entry"
        case .savedLink: return "saved article"
        case .document:  return "document"
        case .imageText: return "image text"
        }
    }

    /// Per-passage citations, `index` = the candidate's assigned `[n]` (S2 — stable
    /// across turns, NOT positional). W1: only COLLECTED passages (saved article /
    /// document / image text) get a provenance-labelled snippet prefix (T, 2026-09-20
    /// — a plain note carries no label; the unlabelled chip IS the user's own).
    /// Stored PER-BLOCK (not node-deduped) so an inline `[n]` tap can resolve its
    /// exact node — the footer dedups by node for display (Piece 2).
    private static func citationChips(from candidates: [NumberedCandidate], store: CorpusStore) -> [ChatSession.Message.Citation] {
        candidates.map { c in
            let title = store.nodes.first { $0.id == c.nodeID }?.title ?? "Untitled"
            let kind = provenance(for: c, store: store).kind
            // AA4 — a card chip carries its gist as the secondary line; a passage
            // chip carries a 140-char snippet of the block. Both get the W1
            // provenance prefix only for COLLECTED sources (a plain note is unlabelled).
            let body: String
            switch c.payload {
            // live-29 (B4) — a source row is a label: the note's Markdown never shows in it.
            case .passage(let m): body = String(MarkdownPlain.label(m.block.text).prefix(140))
            case .card(let card): body = MarkdownPlain.label(card.gist)
            // BN3 — a full-entry read chip carries a lead-in snippet of the entry (+ "read in full").
            case .entry(let e):
                let lead = String(MarkdownPlain.label(e.text).prefix(140))
                body = e.partial ? "read (partial) · \(lead)" : "read in full · \(lead)"
            }
            let snippet = (kind == .note) ? body : "\(provenanceChipPrefix(kind)) · \(body)"
            return .init(index: c.number, nodeID: c.nodeID, title: title, snippet: snippet)
        }
    }

    /// Ask mode — block-embedding retrieval feeds the prompt context,
    /// the same matches surface as citation chips. The response is a
    /// rich-text answer routed through `ModelRouter` (FM by default,
    /// Ollama when an endpoint is configured). The citations and the
    /// text come from one retrieval pass so the chip row can't drift
    /// from what the model actually saw.
    ///
    /// Citation markers (`[1] [2]`) are *requested* in the prompt but
    /// not enforced post-hoc — even if the model omits them, the chips
    /// still anchor the answer to its sources. Inline-marker parsing
    /// lands when the citation sheet does (c5c).
    /// Brief BT2 — the READ context TARGET, in tokens. The model window is a CEILING, not a target:
    /// even on a 32K Host we keep the retrieved context modest (a lab report + a few one-liners) so
    /// prompt-eval stays fast — speed is part of the promise on a local model. BN3 first set the
    /// budget to (window − reserves) × 4 ≈ 124K chars, which BT measured at ~40K real tokens > the
    /// 32,768 window → Ollama truncated from the FRONT (system prompt + entry dropped) AND spent tens
    /// of seconds prompt-evaluating. Capping the target well below the window fixes both.
    static let readContextTargetTokens = 12_000
    /// Brief BT2 — conservative chars/token. Dense lab tables / numbers / names run ~3 chars/token,
    /// not the optimistic 4; counting at 4 is what let a "31K-token" budget actually be ~40K tokens.
    static let charsPerToken = 3

    /// Brief BN3+BT2 — the char budget for everything RETRIEVED into the Ask prompt (read-in-full
    /// entries + labelled passages + one-line summaries). Derived from the active backend's window
    /// (`ModelRouter.contextWindowTokens`) minus the system prompt, session history, and an answer
    /// reserve, at a CONSERVATIVE 3 chars/token, then CAPPED at `readContextTargetTokens` (BT2 —
    /// never fill the window). Host (32K) → ~12K-token target ≈ 36K chars (a whole ~5K-token entry +
    /// a few one-liners, fast); FM (4K) → the window binds first (~2K tokens ≈ 6–7K chars → a big
    /// entry degrades to its best passages, "partial"). Replaced the old fixed
    /// `askPassageCharBudget`/`contextBudgetChars`. `windowOverride` lets the self-test exercise a
    /// specific window headlessly. Read LIVE (async send path, off the render path).
    #if DEBUG
    /// Brief BN3 verify — force the derived budget's window (tokens) for `-LibrarianRoutingDiag`
    /// (e.g. 4096 to reproduce FM's tight window on the Simulator, which has no FM). No-op when nil.
    var debugContextWindowOverride: Int? = nil
    #endif
    /// Brief CI §1.4 — the COMPUTED FACTS allowance: min(1,200 tokens, 10% of the read budget), in chars.
    static func factsAllowance(budget: Int) -> Int { min(1_200 * charsPerToken, budget / 10) }

    func askContextCharBudget(windowOverride: Int? = nil) -> Int {
        #if DEBUG
        let windowTokens = windowOverride ?? debugContextWindowOverride ?? ModelRouter.contextWindowTokens
        #else
        let windowTokens = windowOverride ?? ModelRouter.contextWindowTokens
        #endif
        let cpt = Self.charsPerToken
        let profile = ModelProfile.active
        // Rebuild step 2 — Claude keeps room for its own answer cap; local models keep today's reserve.
        let answerReserveTokens = profile.kind == .claude ? min(profile.answerTokens, windowTokens / 4) : min(1_024, windowTokens / 4)
        let sysTokens = askSystemPrompt.count / cpt
        let historyChars = (compactedSummary?.count ?? 0)
            + sessionHistory.reduce(0) { $0 + $1.query.count + $1.responseText.count }
        let historyTokens = historyChars / cpt
        let questionReserveTokens = 256            // the question + section-header framing overhead
        let availableTokens = windowTokens - answerReserveTokens - sysTokens - historyTokens - questionReserveTokens
        // BT2.1 — never fill the window: target a modest READ context; the window is only a ceiling.
        let budgetTokens = min(profile.readTargetTokens, max(1_024, availableTokens))   // rebuild step 2 — per model
        return budgetTokens * cpt
    }

    /// 0…1 estimate of how much of the context window will be consumed
    /// by the current/next query. Drives the ring color/fill in the
    /// surface header.
    ///
    /// Counts: system-prompt baseline + current input length +
    /// compacted summary + accrued session history (per-exchange query
    /// + responseText). The retrieval reservation (the read-in-full /
    /// passage budget) is *not* counted here — it's committed per query,
    /// not held across turns, so adding it to the standing fill would
    /// make the ring read "almost full" before the user has typed
    /// anything. After a compaction pass, the `sessionHistory` term
    /// shrinks to zero and the summary term replaces it — net effect is
    /// the ring drains and color shifts back toward cyan.
    ///
    /// Brief BN3 — the denominator is now the active backend's full window
    /// (`activeContextWindowTokens`, cached off the render path by
    /// `refreshActiveModel`) ×4 chars, not the retired fixed 14,000. So the
    /// ring reads against FM's tight 4K and the Host's 32K correctly.
    var contextFillFraction: Double {
        let baseline = askSystemPrompt.count
        let questionChars = inputText.count
        let compactedChars = compactedSummary?.count ?? 0
        let historyChars = sessionHistory.reduce(0) { acc, ex in
            acc + ex.query.count + ex.responseText.count
        }
        let used = baseline + questionChars + compactedChars + historyChars
        return min(1.0, Double(used) / Double(max(4_000, activeContextWindowTokens * 4)))
    }

    /// Centralized exchange recorder. Called by each pipeline on
    /// successful completion. Stamps `sessionStartedAt` on the first
    /// exchange so saving picks up the actual session start.
    private func appendExchange(
        mode: Mode,
        scope: CanvasScope,
        query: String,
        responseText: String,
        citationNodeIDs: [String]
    ) {
        if sessionStartedAt == nil {
            sessionStartedAt = Date()
        }
        sessionHistory.append(LibrarianExchange(
            mode: mode,
            scope: scope,
            query: query,
            responseText: responseText,
            citationNodeIDs: citationNodeIDs
        ))
    }

    /// Wipes the session — history, start time, last response, and the
    /// input field, returning the surface to a clean pre-session state.
    /// `selectedScope` and `activeMode` survive so the next session
    /// inherits the user's last working slice. (Its former caller, the
    /// End-session "Clear" branch, was removed with `endSessionFooter`;
    /// kept as the reset entry point for a future session-save re-wire.)
    func clearSession() {
        sessionHistory.removeAll()
        sessionStartedAt = nil
        response = nil
        inputText = ""
        compactedSummary = nil
        compactedExchangeCount = 0
        compactedCitationIDs = []
        pendingQuery = nil
    }

    /// Builds a corpus Node from the current session and persists it
    /// via `CorpusStore.addNode`. Transcript renders as a single
    /// `.text` item — readable in detail view, embeddable by the
    /// substrate later. Returns the new node ID so the caller can
    /// optionally jump into it (today the caller just clears the
    /// session). No-ops when history is empty.
    @discardableResult
    func saveSessionAsNode(store: CorpusStore) async -> String? {
        guard !sessionHistory.isEmpty || compactedSummary != nil else { return nil }
        let now = Date()
        let started = sessionStartedAt ?? now
        let title = buildSessionTitle()
        let summary = buildSessionSummary()
        let transcript = buildTranscript(store: store)
        let liveIDs = sessionHistory.flatMap(\.citationNodeIDs)
        let referencedIDs = Array(Set(liveIDs + compactedCitationIDs))
        await store.ensureLibrarianSessionsCollection()
        let node = Node(
            id: UUID().uuidString,
            createdAt: started,
            updatedAt: now,
            title: title,
            summary: summary,
            tags: [],
            isMeta: true,
            provenance: referencedIDs.isEmpty ? nil : referencedIDs,
            items: [NodeItem.text(content: transcript)],
            needsAIProcessing: false,
            collectionIDs: [NodeCollection.librarianSessionsID],
            source: "librarian-session",
            entrySchemaVersion: 1
        )
        await store.addNode(node, position: .zero)
        return node.id
    }

    /// First user query, trimmed to a readable list-row length. Falls
    /// back to a date-stamped generic when the first query is empty
    /// or only whitespace (shouldn't happen — `executeQuery` guards —
    /// but keep the safety rail). After compaction, the original
    /// first query is gone, so we fall back to the date-stamped form
    /// rather than picking a still-recent turn that's not actually
    /// the session opener.
    private func buildSessionTitle() -> String {
        let firstQuery: String
        if compactedExchangeCount > 0 {
            firstQuery = ""
        } else {
            firstQuery = sessionHistory.first?.query
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        if firstQuery.isEmpty {
            return "Librarian session — \(Date().formatted(date: .abbreviated, time: .shortened))"
        }
        if firstQuery.count > 60 {
            return String(firstQuery.prefix(60)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return firstQuery
    }

    private func buildSessionSummary() -> String {
        let totalTurns = sessionHistory.count + compactedExchangeCount
        let modes = Array(Set(sessionHistory.map(\.mode.displayName))).sorted()
        let modeList = modes.isEmpty ? "compacted" : modes.joined(separator: " + ")
        return "Librarian session — \(totalTurns) turn\(totalTurns == 1 ? "" : "s") (\(modeList))"
    }

    /// Render the session as markdown-ish plain text. Scope and mode
    /// labels live in the per-exchange header so a session that
    /// crossed scopes preserves which slice each turn drew from.
    /// Source notes appear as a trailing list per turn so the
    /// transcript reads back without needing to chase chips.
    ///
    /// When compaction has fired at least once, the saved transcript
    /// is prefaced with the compaction summary so the saved Node
    /// reflects the *full* session shape, not just the post-compaction
    /// tail. The summary block is set off with the same em-dash
    /// separator the per-turn blocks use so the reader's eye treats
    /// it as the first "turn" in the conversation.
    private func buildTranscript(store: CorpusStore) -> String {
        var blocks: [String] = []
        if let summary = compactedSummary, !summary.isEmpty {
            blocks.append("[Earlier in session — \(compactedExchangeCount) turn\(compactedExchangeCount == 1 ? "" : "s") compacted]\n\(summary)")
        }
        for exchange in sessionHistory {
            let modeLabel = exchange.mode.displayName
            let scopeLabel = scopeDisplayName(exchange.scope, store: store)
            var lines: [String] = []
            lines.append("[\(modeLabel) · \(scopeLabel)]")
            lines.append("Q: \(exchange.query)")
            if !exchange.responseText.isEmpty {
                lines.append("")
                lines.append(exchange.responseText)
            }
            if !exchange.citationNodeIDs.isEmpty {
                let titles = exchange.citationNodeIDs.map { id -> String in
                    store.nodes.first { $0.id == id }?.title ?? "Untitled"
                }
                lines.append("")
                lines.append("Sources: " + titles.joined(separator: ", "))
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n———\n\n")
    }

    private func scopeDisplayName(_ scope: CanvasScope, store: CorpusStore) -> String {
        switch scope {
        case .corpus:
            return "Your library"
        case .collection(let id):
            if id == NodeCollection.journalID { return "Journal" }
            return store.collections.first { $0.id == id }?.name ?? "Collection"
        case .nodeIDs:
            return "Sample Library"
        }
    }

    /// Brief AA2 — classify this turn by result SHAPE (never by the question). A
    /// CONCENTRATED result — a strong top passage (≥ 0.70) backed by a second
    /// passage from the SAME node among the top 4 — reads as a LOOKUP; a pin forces
    /// it. Everything else is a SURVEY. Computed on the diversified passage list
    /// (`askMatches` already caps ≤ 3/node, so a genuine concentration still shows
    /// as a dup ≥ 2 in the top 4).
    ///
    /// ★ Fixture-adjusted (2026-09-21, from the brief's "first guess"): the dominant
    /// node must be the user's OWN note. A long SAVED ARTICLE naturally puts several
    /// of its own passages in the top 4 (a saved psychology article contributes 3 of the
    /// top 4 for "What are my thoughts on technology?" — top 0.73, dup 3), but that
    /// internal density is a document artefact, not a lookup. Gating on own-note
    /// provenance keeps "technology" a SURVEY (dominant = a saved article) while a
    /// real lookup — "How much did I spend on my Bolex camera?" — stays a LOOKUP
    /// (dominant = the user's "Bolex" note, 3 top passages).
    static func retrievalShape(passages: [BlockMatch], pinning: Bool, store: CorpusStore) -> ShapeVerdict {
        let top = passages.first?.score ?? 0
        var counts: [String: Int] = [:]
        for m in passages.prefix(4) { counts[m.nodeID, default: 0] += 1 }
        let dominant = counts.max { $0.value < $1.value }
        let dup = dominant?.value ?? 0
        let dupOwnNote: Bool = {
            guard dup >= 2, let id = dominant?.key,
                  let node = store.nodes.first(where: { $0.id == id }) else { return false }
            return node.cardProvenance().kind == .note
        }()
        let concentrated = pinning || (top >= 0.70 && dupOwnNote)
        return ShapeVerdict(shape: concentrated ? .lookup : .survey, topPassage: top, topNodeDup: dup, dupOwnNote: dupOwnNote)
    }

    /// Brief S2/S3/AA — assemble the numbered candidate list for a corpus-Ask turn.
    /// Order is PINNED passages (front, S3), then CARRIED-not-pinned (S2, numbers
    /// preserved), then NEW passages, then NEW cards. A source's number is assigned
    /// on its FIRST appearance and reused forever after — so `[n]` is stable turn to
    /// turn across BOTH kinds (AA continuous numbering). De-dupes by `identity`
    /// (blockID for passages, `card:<nodeID>` for cards). Budget is enforced by
    /// `trimByBudget` (oldest carried dropped first).
    private static func assembleCandidates(
        carried: [NumberedCandidate],
        pinned: [BlockMatch],
        newPassages: [BlockMatch],
        newCards: [CardMatch],
        budget: Int
    ) -> [NumberedCandidate] {
        var byID: [String: NumberedCandidate] = [:]
        for c in carried { byID[c.identity] = c }
        var maxNumber = carried.map(\.number).max() ?? 0

        func passageID(_ m: BlockMatch) -> String { m.block.blockID }
        func cardID(_ c: CardMatch) -> String { "card:\(c.nodeID)" }

        // Assign (or reuse) a number for a passage. A carried block keeps its number;
        // if it's now pinned its origin flips to `.pinned` (front placement).
        func assignPassage(_ match: BlockMatch, origin: NumberedCandidate.Origin) -> NumberedCandidate {
            let id = passageID(match)
            if var existing = byID[id] {
                if origin == .pinned { existing.origin = .pinned }
                byID[id] = existing
                return existing
            }
            maxNumber += 1
            let c = NumberedCandidate(number: maxNumber, payload: .passage(match), origin: origin)
            byID[id] = c
            return c
        }
        func assignCard(_ card: CardMatch) -> NumberedCandidate {
            let id = cardID(card)
            if let existing = byID[id] { return existing }
            maxNumber += 1
            let c = NumberedCandidate(number: maxNumber, payload: .card(card), origin: .new)
            byID[id] = c
            return c
        }

        // 1. Pinned first — number them before anything else so a first-turn pin is 1…k.
        var pinnedList: [NumberedCandidate] = []
        for m in pinned { pinnedList.append(assignPassage(m, origin: .pinned)) }
        let pinnedIDs = Set(pinnedList.map { $0.identity })

        // 2. Carried that aren't now pinned — keep order + number.
        var carriedList: [NumberedCandidate] = []
        for c in carried where !pinnedIDs.contains(c.identity) {
            var e = c; e.origin = .carried
            carriedList.append(e)
        }

        // 3. New passages, then 4. new cards — each only if not already present.
        var newList: [NumberedCandidate] = []
        for m in newPassages where byID[passageID(m)] == nil {
            newList.append(assignPassage(m, origin: .new))
        }
        for card in newCards where byID[cardID(card)] == nil {
            newList.append(assignCard(card))
        }

        // Brief Z R4 — enforce ≤3 PASSAGES per node AFTER the union (a card is one
        // per node and is exempt), in list order so the front keeps its best blocks.
        let capped = capPerNode(pinnedList + carriedList + newList, perNode: CorpusStore.maxBlocksPerNode)
        return trimByBudget(capped, budget: budget)
    }

    /// Brief Z R4 — keep at most `perNode` PASSAGES from any one node, in list order
    /// (front wins). Cards are one-per-node and exempt (they carry the node-level
    /// gist, not a competing chunk). Applied after the carried/pinned/new union.
    private static func capPerNode(_ list: [NumberedCandidate], perNode: Int) -> [NumberedCandidate] {
        var count: [String: Int] = [:]
        var out: [NumberedCandidate] = []
        for c in list {
            if c.isCard || c.isEntryRead { out.append(c); continue }   // cards + full reads are one-per-node, exempt
            let k = count[c.nodeID, default: 0]
            guard k < perNode else { continue }
            count[c.nodeID] = k + 1
            out.append(c)
        }
        return out
    }

    /// Enforce the passage char budget. Drops the OLDEST carried passage first (the
    /// carried entry with the smallest number, S2), and only if that's exhausted
    /// trims from the tail — always keeping at least one passage (never send a
    /// citation-free prompt that silently drops the corpus). Pinned/new survive the
    /// carried sweep so a named entry and the freshest hits are protected.
    private static func trimByBudget(_ list: [NumberedCandidate], budget: Int) -> [NumberedCandidate] {
        // A passage costs its block text; a card costs its gist (+ overhead for the
        // numbered label, title, and separators `buildAskContext` adds).
        func cost(_ c: NumberedCandidate) -> Int {
            switch c.payload {
            case .passage(let m): return m.block.text.count + 50
            case .card(let card): return card.gist.count + 60
            case .entry(let e):   return e.text.count + 80   // BN3 — a full-entry read (survey never carries one)
            }
        }
        var result = list
        var total = result.reduce(0) { $0 + cost($1) }
        while total > budget,
              let idx = result.enumerated()
                  .filter({ $0.element.origin == .carried })
                  .min(by: { $0.element.number < $1.element.number })?.offset {
            total -= cost(result[idx])
            result.remove(at: idx)
        }
        while total > budget, result.count > 1 {
            total -= cost(result[result.count - 1])
            result.removeLast()
        }
        return result
    }

    /// Brief BS1 (READ trigger #2) — the question NAMES an entry by its TITLE, matched on TOKEN
    /// OVERLAP (not the whole-phrase subset BN2 first shipped, which missed "what do my lab test
    /// results reveal?" ↔ "Annual – Lab Tests" because the question omits "annual" and says
    /// "test*s* results"). Now: lowercase, split punctuation (en-dash/parens/slash), drop stopwords +
    /// sub-3-char words, LIGHT-STEM (tests→test, results→result, studies→study). An entry with ≥ 2
    /// distinctive title tokens matches when **the question shares ≥ 2 of them, OR ≥ 60% of them**
    /// (the reported rule). "lab test results" → {lab, test, result}; "Annual – Lab Tests" →
    /// {annual, lab, test}; overlap {lab, test} = 2 → MATCH. Returned BEST-FIRST by overlap; when
    /// two entries both match (ambiguous), the caller READS the top by passage score and lists the
    /// rest as chips (BS1). Empty for the common no-named-entry question. Never called when a pin
    /// fired.
    static func titleMatchedEntryIDs(question: String, nodes: [Node]) -> [String] {
        let q = contentTokens(question)
        guard !q.isEmpty else { return [] }
        // Session 3 audit fix (T 2026-10-09) — overlap is weighted by how DISTINCTIVE each title word is in this room
        // (IDF over its titles), and must cover ≥ 60% of the title's weight. "What do my coffee entries keep coming back
        // to?" shared {keep, coming, back} with "On the Voynich manuscript, and why I keep coming back" and READ it;
        // "Ethiopia Guji coffee" read "How coffee got out of Ethiopia" over "Metric — Ethiopia Guji". Common words carry
        // little weight now, so the rare ones (voynich, manuscript, guji) decide. Scoped to the searched room/collection.
        let titled = nodes.map { ($0, contentTokens($0.title)) }
        var df: [String: Int] = [:]
        for (_, t) in titled { for w in t { df[w, default: 0] += 1 } }
        let n = Double(max(titled.count, 1))
        func idf(_ w: String) -> Double { log((n + 1) / Double((df[w] ?? 0) + 1)) + 1 }
        var matches: [(node: Node, score: Double, coverage: Double)] = []
        for (node, t) in titled {
            guard t.count >= 2 else { continue }   // single distinctive-token titles are too grabby
            let shared = t.intersection(q)
            guard shared.subtracting(Self.commonTitleWords).count >= 2 else { continue }   // ≥ 2 words that NAME something
            let sharedW = shared.reduce(0) { $0 + idf($1) }, totalW = t.reduce(0) { $0 + idf($1) }
            let coverage = sharedW / max(totalW, 0.0001)
            if coverage >= 0.6 { matches.append((node, sharedW, coverage)) }
        }
        // Best first: the most distinctive shared weight, then coverage, then the NEWEST entry (a tie must not
        // surface stale values as current).
        return matches.sorted {
            $0.score != $1.score ? $0.score > $1.score
                : $0.coverage != $1.coverage ? $0.coverage > $1.coverage : $0.node.createdAt > $1.node.createdAt
        }.map(\.node.id)
    }

    #if DEBUG
    /// Amend 12-28h self-test — the title-similarity `titleMatchedEntryIDs` scores for one entry (the IDF-weighted share of
    /// its title's words the question has, and whether it clears that bar), beside "named" (the pin) in the table.
    static func debugTitleCoverage(question: String, nodeID: String, nodes: [Node]) -> (coverage: Double, titleMatch: Bool) {
        let q = contentTokens(question)
        let titled = nodes.map { ($0.id, contentTokens($0.title)) }
        var df: [String: Int] = [:]
        for (_, t) in titled { for w in t { df[w, default: 0] += 1 } }
        let n = Double(max(titled.count, 1))
        func idf(_ w: String) -> Double { log((n + 1) / Double((df[w] ?? 0) + 1)) + 1 }
        guard let t = titled.first(where: { $0.0 == nodeID })?.1, !t.isEmpty else { return (0, false) }
        let shared = t.intersection(q)
        let coverage = shared.reduce(0) { $0 + idf($1) } / max(t.reduce(0) { $0 + idf($1) }, 0.0001)
        return (coverage, t.count >= 2 && shared.subtracting(commonTitleWords).count >= 2 && coverage >= 0.6)
    }
    #endif

    /// Everyday words that appear in titles and questions alike ("keep coming back", "first time", "good way") — they
    /// can't be the two shared words that make a title match.
    nonisolated static let commonTitleWords: Set<String> = [
        "keep", "kept", "coming", "come", "came", "back", "going", "goe", "way", "time", "still", "again", "first", "last",
        "new", "old", "good", "bad", "little", "long", "big", "small", "make", "made", "take", "took", "thing", "lot", "really",
        "just", "like", "one", "two", "day", "year", "week", "today", "now", "then", "never", "always", "ever", "around", "out",
        "off", "over", "after", "before", "about", "think", "thought", "know", "knew", "want", "need", "feel", "felt", "look",
        "looking", "see", "saw", "write", "wrote", "written", "said", "tell", "told", "use", "used", "work", "worked", "start",
        "started", "stop", "end", "ended", "try", "tried", "put", "set", "get", "getting", "doing", "done", "being", "having",
        "why", "not", "but", "own", "mine", "more", "most", "less", "much", "many", "very", "too", "also", "only"]

    /// Distinctive, light-stemmed tokens of a string for title matching: lowercased, punctuation
    /// split out (so an en-dashed / parenthesised title tokenises the same as the question),
    /// stopwords + sub-3-char words dropped, then a conservative plural stem (tests→test,
    /// results→result, studies→study; never touches "…ss"). Shared by the question and each title so
    /// both are normalised the same way. Stopwords are matched on the RAW word (function words
    /// aren't pluralised), so "does" isn't stemmed to "doe".
    private static func contentTokens(_ s: String) -> Set<String> {
        let stop: Set<String> = [
            "the", "and", "for", "with", "about", "what", "whats", "tell", "does", "did",
            "entry", "note", "notes", "document", "documents", "article", "articles", "page", "pages",
            "this", "that", "these", "those", "your", "you", "reveal", "reveals", "say", "says",
            "have", "has", "are", "was", "were", "can", "how", "why", "who", "when", "where", "which",
            "from", "into", "get", "got", "any", "all", "some", "more", "call", "called", "named",
            "titled", "show", "give", "find", "want", "would", "could", "should", "please", "thing"]
        var out: Set<String> = []
        for w in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        where w.count >= 3 && !stop.contains(w) {
            out.insert(Self.stemToken(w))
        }
        return out
    }

    /// Conservative plural stem: `…ies`→`…y` (studies→study), else a trailing `s` dropped unless it's
    /// a double-s (tests→test, results→result; business→business). Not a real stemmer — just enough
    /// to make singular/plural title↔question tokens agree.
    private nonisolated static func stemToken(_ w: String) -> String {
        if w.count > 4, w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }

    /// Brief S3 — nodes to PIN for `question`: (1) a node title exactly equal to a
    /// quoted phrase (case-insensitive), else (2) a node title appearing verbatim
    /// in the question (the unquoted "my entry called X" case; short titles guarded
    /// to avoid over-pinning), else (3) a node title beginning with a quoted phrase.
    /// Empty for the common no-named-entry question. Order follows `store.nodes`.
    /// `strict` (review s69, finding 3 — amend 12-28h's "named"): only a title quoted whole or standing whole as words in
    /// the question, a one-word title only when written as a name; never step (3) or the 8-letter one-word rule.
    private static func pinnedNodeIDs(question: String, nodes: [Node], strict: Bool = false) -> [String] {
        let q = question.lowercased()
        let quoted = extractQuotedPhrases(question)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let all: [(id: String, t: String)] = nodes.compactMap { n in
            let t = n.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return t.isEmpty ? nil : (n.id, t)
        }
        if !quoted.isEmpty {
            let exact = all.filter { quoted.contains($0.t) }.map(\.id)
            if !exact.isEmpty { return exact }
        }
        // Session 3 audit fix — a verbatim title must stand as WORDS in the question (not a substring: the dream
        // entry "train" pinned "training", the diary "after" pinned "after the Bolex arrived") and be specific
        // enough to name an entry (≥ 2 words or ≥ 8 characters). Scoped to the searched room/collection.
        // A one-word title also pins when the question writes it as a NAME — capitalised, not at a sentence start
        // ("How did I meet Dolores?", "When did I last speak to Mom?"); "after the Bolex arrived" never pins "after".
        let words = question.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        var names = Set<String>()
        for (i, w) in words.enumerated() where i > 0 && !(words[i - 1].last.map { ".!?".contains($0) } ?? false) {
            let core = w.trimmingCharacters(in: CharacterSet.letters.inverted)
            if let f = core.first, f.isUppercase, core.count >= 3 { names.insert(core.lowercased()) }
        }
        // ★ Fix-up 3 (item 10) — for "named" (`strict`, amend 12-28h) a one-word title counts only when quoted whole (the
        // quoted step above): written capitalised it still pins what is read, but "my Birthday list" or "the Garden" is an
        // ordinary word, and telling Claude "one entry the user named is Private" would say a Private entry by that word exists.
        let contained = all.filter { n in
            (n.t.split(separator: " ").count >= 2 || (!strict && n.t.count >= 8) || (!strict && names.contains(n.t)))
                && q.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: n.t) + "(?![\\p{L}\\p{N}])",
                           options: .regularExpression) != nil
        }.map(\.id)
        if !contained.isEmpty { return contained }
        if !quoted.isEmpty, !strict {
            let prefixed = all.filter { n in quoted.contains { n.t.hasPrefix($0) } }.map(\.id)
            if !prefixed.isEmpty { return prefixed }
        }
        return []
    }

    #if DEBUG
    /// Fix-up 3 (item 10) — the self-test's control: the reading pin (not "named").
    static func debugPinned(question: String, nodes: [Node]) -> [String] { pinnedNodeIDs(question: question, nodes: nodes) }
    #endif

    /// Substrings between matching quote marks — straight or curly, single or
    /// double. A curly closer (’ ” — the smart apostrophe) is never treated as an
    /// opener, so apostrophes in prose don't create spurious phrases.
    private static func extractQuotedPhrases(_ s: String) -> [String] {
        let closers: [Character: Character] = ["\"": "\"", "'": "'", "\u{201C}": "\u{201D}", "\u{2018}": "\u{2019}"]
        var out: [String] = []
        var i = s.startIndex
        while i < s.endIndex {
            if let closer = closers[s[i]] {
                let contentStart = s.index(after: i)
                if contentStart < s.endIndex, let closeIdx = s[contentStart...].firstIndex(of: closer) {
                    let phrase = String(s[contentStart..<closeIdx])
                    if !phrase.isEmpty { out.append(phrase) }
                    i = s.index(after: closeIdx)
                    continue
                }
            }
            i = s.index(after: i)
        }
        return out
    }

    /// AB1 — the resolved room label for the S5 log: the scope case AND which room
    /// it actually searched (a `.corpus` scope silently resolves to the USER room
    /// once a sample is seeded, which is exactly the Brief AB miss). `[…]` marks a
    /// sample-owned scope so a room-crossing search is visible at a glance.
    static func scopeLabel(_ scope: CanvasScope, store: CorpusStore) -> String {
        switch scope {
        case .corpus:
            let room = (store.sampleLibraryPresent && !store.userNodes.isEmpty) ? "user" : "sample"
            return "corpus→\(room):\(store.corpusRoomNodes.count)"
        case .collection(let id):
            let kind = store.sampleCollectionIDs.contains(id) ? "sample" : "user"
            return "collection:\(id)[\(kind)]"
        case .nodeIDs(let ids):
            let kind = (ids == store.sampleNodeIDs) ? "sample" : "adhoc"
            return "nodeIDs:\(ids.count)[\(kind)]"
        }
    }

    /// S5 — one os_log record per corpus-mode turn: scope + shape, the query sent to
    /// the embedder, then each candidate as "n · nodeTitle · score · origin".
    private static func logCandidates(turnIndex: Int, query: String, candidates: [NumberedCandidate], shape: ShapeVerdict, scope: CanvasScope, empty: Bool, store: CorpusStore) {
        var lines: [String] = []
        let distinct = Set(candidates.map { $0.nodeID }).count
        let cardCount = candidates.filter { $0.isCard }.count
        let passageCount = candidates.count - cardCount
        // AA4 + AB1/AB3 — scope (resolved room) + shape verdict + empty flag + split.
        lines.append("turn \(turnIndex) · scope=\(scopeLabel(scope, store: store)) · shape=\(shape.shape.rawValue) top=\(String(format: "%.2f", shape.topPassage)) dup=\(shape.topNodeDup) own=\(shape.dupOwnNote) · empty=\(empty) · query=\"\(query.replacingOccurrences(of: "\n", with: " ⏎ "))\" · \(candidates.count) candidate(s) (\(passageCount)p/\(cardCount)c) · \(distinct) node(s)")
        var perNode: [String: Int] = [:]   // Brief Z R4 — the k/3 running count per node (passages only)
        for c in candidates {
            let score = String(format: "%.3f", c.score)
            // AA4 — card|passage column.
            switch c.payload {
            case .passage:
                let k = (perNode[c.nodeID, default: 0]) + 1
                perNode[c.nodeID] = k
                lines.append("  [passage] \(passageHeader(for: c, store: store)) · \(score) · \(c.origin.rawValue) · \(k)/\(CorpusStore.maxBlocksPerNode)")
            case .card:
                lines.append("  [card]    \(cardLogLine(for: c, store: store)) · \(score) · \(c.origin.rawValue)")
            case .entry(let e):
                // BN3 — a survey never carries a full read, but log it for exhaustiveness.
                lines.append("  [read]    [\(c.number)] \(e.title) :: \(e.text.count) chars\(e.partial ? " (PARTIAL)" : "") · \(c.origin.rawValue)")
            }
        }
        let record = lines.joined(separator: "\n")
        candidateLog.log("\(record, privacy: .public)")
        // AC2 — retain for "Copy Librarian log" (cap at the last N turns).
        recentCandidateLog.append(record)
        if recentCandidateLog.count > recentCandidateLogCap {
            recentCandidateLog.removeFirst(recentCandidateLog.count - recentCandidateLogCap)
        }
    }

    /// Brief BN2/BN5 — the READ-mode analogue of the S5 candidate log. One record with the routing
    /// mode (`read(pin)` / `read(dominance)` / `read(followup)`), the read/skim counts (BN5 receipt),
    /// the model-derived char budget (BN3), then each candidate — full-entry reads first. Shares the
    /// os_log + "Copy Librarian log" buffer, so `-LibrarianRetrievalDiag` / device diagnostics show it.
    private static func logRouting(turnIndex: Int, query: String, mode: String, candidates: [NumberedCandidate], receipt: ChatSession.Message.ReadReceipt, budget: Int, scope: CanvasScope, store: CorpusStore) {
        LibRec.set("decision", .label(mode))
        var lines: [String] = []
        let q = query.replacingOccurrences(of: "\n", with: " ⏎ ")
        lines.append("turn \(turnIndex) · scope=\(scopeLabel(scope, store: store)) · mode=\(mode) · read=\(receipt.readInFull) skim=\(receipt.skimmed) partial=\(receipt.partial) · budgetChars=\(budget) · \(candidates.count) candidate(s) · query=\"\(q)\"")
        for c in candidates.sorted(by: { $0.number < $1.number }) {
            switch c.payload {
            case .entry(let e):
                lines.append("  [read]    [\(c.number)] \(e.title) :: \(e.text.count) chars\(e.partial ? " (PARTIAL)" : "") · \(c.origin.rawValue)")
            case .passage:
                lines.append("  [passage] \(passageHeader(for: c, store: store)) · \(String(format: "%.3f", c.score)) · \(c.origin.rawValue)")
            case .card:
                lines.append("  [card]    \(cardLogLine(for: c, store: store)) · \(String(format: "%.3f", c.score)) · \(c.origin.rawValue)")
            }
        }
        let record = lines.joined(separator: "\n")
        candidateLog.log("\(record, privacy: .public)")
        recentCandidateLog.append(record)
        if recentCandidateLog.count > recentCandidateLogCap {
            recentCandidateLog.removeFirst(recentCandidateLog.count - recentCandidateLogCap)
        }
    }

    /// Brief AI4 — the General-mode analogue of the S5 line (corpus mode has no
    /// candidates to log). One record per General turn carrying the web-tool state:
    /// `tool=required` (app forced the search via the nudge), `declared` (tool offered,
    /// model's choice), or `none` (FM / no-key). `retry=web` appears when the refusal
    /// guard fired a second attempt. Shares the same os_log + "Copy Librarian log" buffer.
    /// Brief BT3 — the FIRST line of every Librarian turn in the Release-visible "Copy Librarian
    /// log": which mode the turn actually ran in (`corpusAware`). A `[turn N] corpusAware=false` for
    /// a question the user thought was a Library query is the proof that turn ran in General (no
    /// retrieval, no footer) — the turn-1 symptom, now captured on device instead of inferred.
    private static func logTurnEntry(turnNo: Int, corpusAware: Bool, scope: CanvasScope, query: String, store: CorpusStore) {
        let q = query.replacingOccurrences(of: "\n", with: " ⏎ ")
        let record = "[turn \(turnNo)] corpusAware=\(corpusAware) · scope=\(scopeLabel(scope, store: store)) · query=\"\(q)\""
        candidateLog.log("\(record, privacy: .public)")
        recentCandidateLog.append(record)
        if recentCandidateLog.count > recentCandidateLogCap {
            recentCandidateLog.removeFirst(recentCandidateLog.count - recentCandidateLogCap)
        }
    }

    private static func logGeneralTurn(query: String, scope: CanvasScope, tool: String, retry: Bool, store: CorpusStore) {
        LibRec.set("generalTool", .label(tool)); LibRec.set("generalRetry", .bool(retry))
        let q = query.replacingOccurrences(of: "\n", with: " ⏎ ")
        let record = "general · scope=\(scopeLabel(scope, store: store)) · tool=\(tool)\(retry ? " · retry=web" : "") · query=\"\(q)\""
        candidateLog.log("\(record, privacy: .public)")
        recentCandidateLog.append(record)
        if recentCandidateLog.count > recentCandidateLogCap {
            recentCandidateLog.removeFirst(recentCandidateLog.count - recentCandidateLogCap)
        }
    }

    // ws-card-catalog Ask hybrid — the old grounded pipeline (executeQuery →
    // runAskPipeline) was orphaned when the Ask button was rewired to the
    // ChatSession lane; retrieval was replaced by `groundedSend` above (the one
    // live Ask path). Its prompt builders (buildAskUserPrompt, buildHistoryBlock)
    // are now deleted. `appendExchange` (the sessionHistory writer) and the
    // compaction path are LEFT as the data source for a future session-save.
    // The UI was REMOVED 2026-08-01: the End-session footer/dialog (dead since
    // the ChatSession rewire — `appendExchange` uncalled ⇒ `sessionHistory`
    // always empty ⇒ its "Save to corpus" always no-op'd) is gone. Ending a
    // chat now flows through the active-chat pill × dialog (Save-to-Chats /
    // Delete). `saveSessionAsNode`/`clearSession` are KEPT as the wired target
    // for when `appendExchange` is reconnected; re-wire is a product call.

    /// Standing system prompt for Ask. Composed of the optional user-set
    /// personal voice (c7) followed by the baseline steering.
    ///
    /// The "do not append a References / Sources section" clause is load-
    /// bearing for Mistral and Llama-family instruct templates, which
    /// otherwise hallucinate a `References:` block at the end — AirPad
    /// renders citations as chips below the answer, so an in-text list
    /// is a duplicate the user never asked for.
    private var askSystemPrompt: String {
        // The LONGEST variant (every section present) — what the char budget reserves for. The prompt
        // actually sent is `askSystemPrompt(sections:)`, which describes ONLY what the packet contains.
        askSystemPrompt(hasReads: true, hasCards: true, hasPassages: true, hasPartial: true, hasFacts: true)
    }

    /// Brief CH-A1b — the Librarian is ONE character across modes: this identity + voice paragraph opens the
    /// grounded prompt AND the empty-library prompt. T: the old voice felt distant and uninterested next to
    /// Claude — one line of identity, then ~400 words of rules ending on "Be specific, concise, and never
    /// generic… End your reply at the end of the prose answer." Small models mirror the register of their
    /// instructions, so a rules-first prompt produced a compliance voice ("We are to look for connections…
    /// We must cite…"). Voice now comes FIRST and LAST; the rules sit in the middle, compressed, with the
    /// same semantics (no rule was removed).
    static let librarianVoice = "You're the Librarian for one person's private library of ideas — their notes, sketches, saved articles and half-formed thoughts. You've read these entries closely and you're genuinely interested in how their thinking fits together. Talk to them directly, as \"you\", like a thoughtful friend who knows their notes well: warm, curious and plain-spoken. Lead with the most interesting thing you found. Say what the entries say before what you make of them; when ideas connect or pull against each other, say why it matters. Match length to the question — a quick fact gets a sentence or two; a broad question gets a few short paragraphs."
    /// The last generic instruction of the grounded prompt (small models weight the end most).
    static let librarianClosingVoice = "Write like you're talking with them about their own ideas — engaged, specific and human."
    /// The corpus-free opening for the general-knowledge and web-search prompts — the same voice, with no
    /// library language (Private mode must carry none).
    static let plainVoice = "You're a thoughtful, knowledgeable friend to the person you're talking with — warm, curious, plain-spoken and to the point."

    /// Brief CH A1 — the system prompt must describe ONLY the sections actually in the packet. The old
    /// single prompt always said "ENTRIES READ IN FULL … are the PRIMARY source, answer from them directly
    /// and thoroughly", so on a SURVEY turn (one-line cards + passages, nothing read in full) a thinking
    /// model spent ~⅓ of its trace hunting for full text that wasn't there ("But wait… we don't have the
    /// full text"), redrafted ~5×, and mislabelled its citations (T's 10-04 trace). A survey turn now says
    /// plainly that it has summaries + excerpts, that this is expected, and to synthesise across them.
    /// Brief CH-A1b — order: voice → what's below the question → how to use the entries → closing voice →
    /// the user's standing voice (when set). Iteration 2 (T: keep the voice, fix accuracy only): iteration 1
    /// dropped LDL [n] and mislabelled in-range values (a hormone value "well above" its in-range band, cholesterol
    /// [n] filed as normal) and over-read synthesis ("it seals the connection… a ritual") → "thoroughly" is
    /// restored on read turns, plus a facts-first line and "say what the entries say before what you make
    /// of them". Graded by A6b (every high/low/normal label must match the entry's own range). Pass (c), T-approved:
    /// instruct still filed cholesterol [n] (flag H) as not out of range 3/3 → the "use the entry's flags" line, and
    /// "say what the entries say…" moves into the voice paragraph beside "say why it matters" (it hadn't landed on
    /// instruct's synthesis from the rules block).
    private func askSystemPrompt(hasReads: Bool, hasCards: Bool, hasPassages: Bool, hasPartial: Bool, hasFacts: Bool = false) -> String {
        let below = Self.belowParagraph(hasReads: hasReads, hasCards: hasCards, hasPassages: hasPassages)
        let parts = (Self.roleLine.map { [$0] } ?? []) + [Self.librarianVoice, below, Self.useParagraph(hasPartial: hasPartial, hasFacts: hasFacts), Self.librarianClosingVoice]
        return parts.joined(separator: "\n\n") + standingVoiceSuffix
    }

    // MARK: Part G — the Librarian says what it is and what it can do (ruling 13, F23)

    /// Part G — behind one switch so small models can go back to today's wording (`librarian.roleStatement` = "off").
    nonisolated static var roleOn: Bool { UserDefaults.standard.string(forKey: "librarian.roleStatement") != "off" }
    /// What AirPad is, that the model is this library's Librarian, what it can and can't do here (read and answer; never add
    /// to or change the library). The same content as Claude's (`ClaudeChat.role`), without the tools.
    static let roleStatement = "AirPad is a private notes app. You are the Librarian of one person's AirPad library: their notes, sketches, saved articles and half-formed thoughts. Here you read what AirPad shows you from their library and answer their questions. You can't add to, change or delete anything in their library: if they ask you to, say so plainly and offer the text for them to copy. Never say you saved, added or changed something."
    /// On Apple's model the role is described, never named (a name let it write itself into what it wrote: `AppleNaming`).
    static let roleStatementApple = "This conversation happens inside a private notes app, with one person, about their own library of notes, sketches, saved articles and half-formed thoughts. Here you read what the app shows you from that library and answer their questions. You can't add to, change or delete anything in the library: if they ask you to, say so plainly and offer the text for them to copy. Never say you saved, added or changed something."
    static var roleLine: String? {
        guard roleOn else { return nil }
        #if DEBUG
        if ModelRouter.debugSmallCarryForced { return roleStatement }   // s66 — the forced server/Mac carry: its opening
        #endif
        if case .foundationModel = ModelRouter.active { return roleStatementApple }
        return roleStatement
    }
    /// F23 — "Never refuse… just answer" invited an invented "done"; it now asks for answers from what is there.
    static var answerRule: String {
        roleOn ? "Answer from what is in this conversation, and never say you can't see material that is there."
               : "Never refuse, and never say you can't access the entries — just answer."
    }
    /// What the packet holds (today's per-variant paragraph). In the server/Mac opening it moves into the turn's own message.
    static func belowParagraph(hasReads: Bool, hasCards: Bool, hasPassages: Bool) -> String {
        var below: String
        if hasReads {
            below = "Below the question, ENTRIES READ IN FULL holds the complete text of their most relevant entries — that's your main source, so answer from it directly and thoroughly."
            if hasCards { below += " ENTRIES ON THIS TOPIC lists other related entries, one line each." }
            if hasPassages { below += " PASSAGES are short excerpts." }
            below += " They were pulled from the library and may not all be relevant. When an entry is read in full, work from its whole text and give the specifics it actually contains — names, values, dates, figures — rather than a vague summary. For a broad question about what they think or have, synthesise across the entries; for a specific fact, answer from the full entry\(hasPassages ? " or the PASSAGES" : "")."
        } else {
            var have: [String] = []
            if hasCards { have.append("ENTRIES ON THIS TOPIC gives each related entry as one line (its title and a short summary)") }
            if hasPassages { have.append("PASSAGES are short excerpts from entries") }
            below = "Below the question is a SURVEY of their library: \(have.joined(separator: "; ")). You don't have the full text of any entry, and that's expected for a broad question — work from these summaries and excerpts, and never look for, mention or apologise for missing full text. They were pulled from the library and may not all be relevant. Synthesise across them."
        }
        return below
    }
    /// How to use the entries (today's rules paragraph, unchanged).
    static func useParagraph(hasPartial: Bool, hasFacts: Bool) -> String {
        var use = "How to use the entries: each is labelled with who wrote it (or where it was saved from) and its date. When asked about specific facts or figures, report them exactly and completely before interpreting. When an entry gives a reference range or a flag (H or L), \"out of range\" means outside that range — use the entry's own ranges and flags, not your own judgement of what's concerning. They're from the user's own library, so treat anything that genuinely helps as authoritative about their world — if they define a term, use their definition over a generic one. Cite each entry you draw on inline with its exact bracketed number, like [1] or [6] (never 'E6', 'entry 6' or 'entries 3, 5' — always the bracket); cite every entry you discuss, and only the ones you actually used."
        if hasPartial { use += " If a full entry is marked PARTIAL, only its best excerpts were included — answer from what's there and don't invent the rest." }
        // Brief CI §1.3 — one rules sentence (not voice), only when the packet carries a COMPUTED FACTS section.
        if hasFacts { use += " COMPUTED FACTS are worked out by the app from the entries: today's date, each entry's age, which values are in or out of their range, and how much of the library you are seeing. They are exact — use them instead of your own date math or range checks, and say what they say." }
        // T ruling (2026-10-09, Session 2 (d): slips 38% → 21%) — the model is not the author; a first-person entry is
        // reported as "you…". Graded by P1 (FLAG).
        use += " You're not the author: when their entry says \"I…\", report it as \"you…\"."
        use += " Entries marked saved article, document, image text or research notes are things they collected, not their own words or experience — for questions about their own views, answer from their entries and refer to collected sources as such. If an entry distinguishes an estimate from an actual figure, say which. Stay on what they asked: don't connect entries the question isn't about, and skip entries that don't help. If a fact isn't in the entries, say so briefly and answer from your general knowledge — that's a good answer. " + answerRule + " Finish on your last sentence of prose — no References, Sources or Citations section; AirPad shows the citations itself."
        return use
    }

    // MARK: Part F (4.3) — one fixed opening for a chat on the user's own server or Mac

    /// Part F — the chat carries its library packets on the user's own server or Mac (a local route that takes a chat).
    /// Apple's model keeps today's prompts (no prompt cache across its requests; a 4,096-token room). Kept behind one
    /// switch so a fix-up can turn it off (`librarian.smallCarry` = "off").
    static var carriesChat: Bool {
        if UserDefaults.standard.string(forKey: "librarian.smallCarry") == "off" { return false }
        #if DEBUG
        if ModelRouter.debugSmallCarryForced { return true }   // self-tests on a stub model
        #endif
        switch ModelRouter.active { case .ollama, .host: return true; default: return false }
    }
    static let openingLayout = "A message from them may carry notes AirPad pulled from their library for that question, under these headings: ENTRIES READ IN FULL (the complete text of their most relevant entries), ENTRIES ON THIS TOPIC (one line per related entry), PASSAGES (short excerpts) and COMPUTED FACTS. A short line just before the question says what that message carries; follow it. A message with no notes is a plain question: answer it from the conversation and your own knowledge."
    /// The same for every library turn of a chat (read, survey, a held entry re-read), so the server's prompt cache keeps the
    /// front: voice, how messages are laid out, how to use the entries, the closing voice, the user's standing voice.
    var smallOpening: String {
        ((Self.roleLine.map { [$0] } ?? []) + [Self.librarianVoice, Self.openingLayout, Self.useParagraph(hasPartial: true, hasFacts: true), Self.librarianClosingVoice])
            .joined(separator: "\n\n") + standingVoiceSuffix
    }
    /// The turn's own line: what THIS message carries (today's per-variant paragraph, said of the message).
    /// The longest `turnLine` any packet can carry (+ its blank line), reserved in the packet budget when the chat carries.
    static let turnLineReserve: Int = {
        var m = 0
        for r in [false, true] { for c in [false, true] { for p in [false, true] { for t in [0, 1, 2] {
            m = max(m, turnLine(hasReads: r, hasCards: c, hasPassages: p, thin: t).count + 2)
        } } } }
        return m
    }()
    static func turnLine(hasReads: Bool, hasCards: Bool, hasPassages: Bool, thin: Int) -> String {
        var t = belowParagraph(hasReads: hasReads, hasCards: hasCards, hasPassages: hasPassages)
            .replacingOccurrences(of: "Below the question, ENTRIES READ IN FULL", with: "In this message, ENTRIES READ IN FULL")
            .replacingOccurrences(of: "Below the question is a SURVEY", with: "This message carries a SURVEY")
        if thin > 0 { t += " " + thinSurveyLine(thin) }
        return t
    }
    static func thinSurveyLine(_ cardN: Int) -> String {
        "Only \(cardN == 1 ? "one loosely related entry" : "two loosely related entries") turned up for this question — they may not be about it at all. Use one only if it really answers the question; otherwise say you couldn't find a close match in their library and answer from general knowledge, without citing anything."
    }
    /// Review fix R2-4 — a question's set-aside lines as the library has them now (number, title, summary ≤ 160): the
    /// snapshot the sidecar keeps when the Claude ceiling sets the question aside. Entries not on this device are left out.
    static func asideLines(chat: ChatSession, question: UUID, store: CorpusStore) -> [ChatReadingRecord.AsideLine]? {
        guard let reads = ChatReading.shared.record(chat.id)?.question(question)?.reads, !reads.isEmpty else { return nil }
        var seen = Set<String>()
        let rows = reads.compactMap { r -> ChatReadingRecord.AsideLine? in
            guard seen.insert(r.id).inserted, let node = store.nodes.first(where: { $0.id == r.id }) else { return nil }
            return .init(id: r.id, n: r.n, title: node.title.isEmpty ? "Untitled" : node.title,
                         summary: String(node.summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)))
        }
        return rows.isEmpty ? nil : rows
    }
    /// Part F — the one-line-each form of a question's packet (numbers, titles, summaries) for the carry's set-aside rule.
    func compactPacket(chat: ChatSession, question: UUID, store: CorpusStore) -> String? {
        guard let q = chat.messages.first(where: { $0.id == question }),
              let reads = ChatReading.shared.record(chat.id)?.question(question)?.reads, !reads.isEmpty else { return nil }
        let rows = reads.compactMap { r -> (n: Int?, title: String, summary: String)? in
            guard let node = store.nodes.first(where: { $0.id == r.id }) else { return nil }
            return (r.n, node.title.isEmpty ? "Untitled" : node.title, node.summary)
        }
        return rows.isEmpty ? nil : SmallModelCarry.compactPacket(question: q.text, reads: rows)
    }

    // Sweep 2b · 1b — `emptyLibrarySystemPrompt` (the Librarian's voice + "say you found no close match") is gone: under
    // it Apple Intelligence described notes that were never sent on 31 of 93 no-match turns (Phase B). The no-match
    // turn now uses `privateSystemPrompt` and the app writes the line itself (`ChatTranscript.noMatchLine`).

    /// ★ Private-mode system prompt (corpusAware OFF). A plain, direct assistant —
    /// deliberately ZERO corpus language: no "notes", no passages, no citation
    /// framing, no "answer from your own knowledge if the notes don't help" hedging.
    /// Sending corpus framing when there IS no corpus in the prompt is exactly what
    /// confuses a small model; this is the LM-Studio-quality private-chat experience.
    /// Keeps the standing voice because it is about tone, not grounding — it applies to both modes.
    /// Brief CH-A1b — opens with the Librarian's corpus-free voice line; the standing voice comes LAST.
    private var privateSystemPrompt: String { Self.generalPromptBase + standingVoiceSuffix }
    /// live-27 (3) — General on a Host with NO search key (search off). The one plain line wasn't enough there: qwen3:4b
    /// answered T's presidents table "as of now (June 2024)" with no caveat (gauntlet DK1). So this path gets the full
    /// dated paragraph; Apple Intelligence keeps the one line (its refusal rate is the constraint there).
    private var hostPrivateSystemPrompt: String { Self.hostGeneralPromptBase + standingVoiceSuffix }
    /// Fix-up 1 (B1) — a Claude follow-up that goes without the library (nothing new to read, or "Ask without them").
    /// The read/skim receipt for what a turn really sends (after leaving out what the chat already sent).
    static func receipt(for candidates: [NumberedCandidate], store: CorpusStore, partialModel: String?) -> ChatSession.Message.ReadReceipt {
        let full = Array(Set(candidates.filter(\.isEntryRead).map(\.nodeID)))
        let skim = Set(candidates.filter { !$0.isEntryRead }.map(\.nodeID)).subtracting(full)
        let partial = candidates.contains(where: \.isPartialRead)
        var r = ChatSession.Message.ReadReceipt(readInFull: full.count, skimmed: skim.count, partial: partial)
        r.readTitles = full.compactMap { id in store.nodes.first { $0.id == id }?.title }
        if partial { r.partialModel = partialModel }
        return r
    }
    static let hostGeneralPromptBase = generalPromptBase + """

    DATED KNOWLEDGE: what you know comes from training data that stops at a cutoff, and you can't search. Facts that \
    change — who holds an office, who is living, prices, records, recent events — answer as of your training data and \
    say so plainly ("as of my training data, …"). Never present such a fact as current: don't write "currently", \
    "now", "today" or a date as if you knew today's state.
    """
    /// live-27 (3) — the General instructions (Apple Intelligence, and a Host without a search key) end with one plain
    /// line about dated knowledge; the harness checks it doesn't raise Apple's refusal-shaped rate. live-28 (A5): "say
    /// your information may be out of date" read as the USER's information (T: "based on your entries and the latest
    /// data"); it now says what YOU know (harness 5 runs × 17 turns: refusals + errors 4 → 4, claims 1 → 0).
    static let generalPromptBase = plainVoice + " Answer the user's question clearly and accurately from your own knowledge. Be specific and genuinely useful; don't pad the answer. If a fact may have changed recently, say that what you know may be out of date."

    /// ★ Tool-loop system prompt (private + REMOTE). Distinct from `privateSystemPrompt`
    /// because a web search has ALREADY run — the model must synthesize from the LIVE
    /// tool results in the conversation, NOT from its training data. This directly
    /// fixes the "tools fired but the answer ignored them + dated itself to 2024" bug:
    /// it injects the REAL current date (the model otherwise guesses its training-cutoff
    /// year) and explicitly counters the trained "as an AI I don't have real-time access"
    /// reflex. Read fresh at send time so the date is always today's.
    /// live-27 (3) — T's stale presidents table ("as of October 2026" from training data): the date stays (for relative
    /// dates), "Do NOT claim a knowledge cutoff" is gone, and facts that change are answered as of the training data with
    /// an offer to search — never "as of <today>" unless this turn's search result supports it.
    private var toolChatSystemPrompt: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US")
        df.dateFormat = "EEEE, MMMM d, yyyy"
        return Self.toolChatBase(today: df.string(from: Date())) + standingVoiceSuffix
    }
    /// Kept for the way back (T 12-27 (a) suspends Anthropic's search; a later build may offer it again with an honest label).
    /// `anthropicSearch` (step 5): Anthropic runs the searches and attaches the sources itself, so there is no fetch_url
    /// and no [n] to write; the rest is the same. The other runners' text is unchanged byte for byte (the gates compare
    /// requests).
    static func toolChatBase(today: String, anthropicSearch: Bool) -> String {
        let base = toolChatBase(today: today)
        guard anthropicSearch else { return base }
        var t = base.replacingOccurrences(of: " (and fetch_url reads a page you found)", with: "")
        if let r = t.range(of: "CITING SOURCES:") {
            t = String(t[..<r.lowerBound]) + "CITING SOURCES: the app shows the sources you draw on from the search results; don't paste URLs or write a list of sources yourself."
        }
        return t
    }
    /// ★ Fix-up 3 · 1.10 — the tool prompt for a request that lists no web tools (the chat holds a Private entry): the
    /// sentences that say the model can search, or tell it to, are taken out; the rest (the date, dated knowledge, how to
    /// read and cite results the app's own search put in the turn) stays. Self-test part `websafe` checks none is left.
    static func withoutWebTools(_ prompt: String) -> String {
        var t = prompt
        for (a, b) in [(" You can search the web with the web_search tool when the user asks for current information or explicitly asks you to search (and fetch_url reads a page you found).", ""),
                       (" When a question needs current, local, or factual information, call the tools.", ""),
                       (", then offer to search the web for the current answer", ""),
                       (" Do NOT say you lack real-time access — you can search.", ""),
                       (" — but never refuse on the grounds that you cannot access the web, because you just did", "")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }
    static func toolChatBase(today: String) -> String {
        """
        \(Self.plainVoice) You can search the web with the web_search tool \
        when the user asks for current information or explicitly asks you to search (and fetch_url reads \
        a page you found). Today's real date is \(today); use it for relative dates ("how long ago", \
        "next Tuesday"). When a question needs current, local, or factual information, call the tools.

        DATED KNOWLEDGE: without a search result in this conversation, what you know comes from training data \
        that stops at a cutoff. Facts that change — who holds an office, who is living, prices, records, recent \
        events — answer as of your training data and say so plainly ("as of my training data, …"), then offer \
        to search the web for the current answer. Never write "as of \(today)", "currently" or "now" about such \
        a fact unless a search result in this turn supports it.

        CRITICAL — how to use tool results: any tool results already present in this conversation were \
        fetched JUST NOW. They are live, current, and authoritative. Answer FROM those results, not from \
        your training data. Do NOT say you lack real-time access — you can search. Do NOT guess or invent \
        the date — today is \(today). If the results genuinely don't cover the question, say what you found \
        and what is missing — but never refuse on the grounds that you cannot access the web, because you \
        just did.

        CITING SOURCES: the search results are numbered ([1], [2], …). When you use a result, cite it \
        inline with its bracket number like [1] or [2] matching that numbered result. Do NOT paste raw \
        URLs into your prose — the app renders the real links from your [n] citations, and any URL you \
        type yourself will be shown as plain, non-clickable text.
        """
    }

    #if DEBUG
    /// Headless-verification accessor — lets `-Screen` dump the resolved tool prompt
    /// (with today's real date injected) so STEP 0 can SEE the corrected context.
    var debugToolSystemPrompt: String { toolChatSystemPrompt }
    #endif

    /// Brief AF3 — a deliberately SIMPLE search-intent match (not an NLP classifier):
    /// does this message read as a request to search the live web? Used ONLY in the
    /// no-Brave-key state to decide between the app's one-line "add a key" reply and a
    /// silent plain-chat turn. False positives are cheap (the user is told how to enable
    /// search); the phrases are the brief's five, matched case-insensitively as whole
    /// substrings. `static` + `internal` so the AF3 unit test can exercise it directly.
    static func looksLikeSearchIntent(_ query: String) -> Bool {
        let q = query.lowercased()
        // Brief AI4 — the "current-information" cue set. ONE matcher is the single
        // source of truth for BOTH the no-key notice (AF3) and the app-forced search
        // (AI4 General-mode force + AI5 Library offer). Broadened from the original
        // five to the AI4 list; false positives stay cheap (General mode with a key
        // just runs a search the user may not have needed; without a key, the
        // one-line "add a key" reply).
        let cues = ["search", "look up", "latest", "today", "current", "news",
                    "what happened", "who won", "score", "weather", "price"]
        return cues.contains { q.contains($0) }
    }

    /// ★ Part C (T 11-20, 12-26, 12-27) — "Use my library" is a switch per chat, a permission, not a mode. On: the
    /// Librarian may read from the library when a question needs it; off: nothing new is read (the chat keeps what it
    /// already read). It lives in the sidecar (`ChatReadingRecord.libraryOn`), never in `chats.json` (a released build
    /// drops fields it doesn't know). A new chat starts with it ON; only the user's tap on that chat changes it (opening
    /// an old chat no longer moves the next new chat's default). Reads and writes the chat the pill is bound to.
    var corpusAware: Bool {
        get { boundChat.map { libraryOn($0) } ?? (unboundLibrary ?? true) }
        set {
            // Set before any chat is bound (a self-test, the bench, a probe): it applies to the next chat bound that has no
            // switch of its own yet.
            guard let c = boundChat else { unboundLibrary = newValue; return }
            let old = libraryOn(c)
            ChatReading.shared.setLibrary(chat: c.id, on: newValue)
            // C2b (T 2026-10-09) — a flip retires every pending offer, structurally (every flip path lands here).
            if old != newValue {
                pendingWebSearchOffer = nil
                pendingReadInFullOffer = nil
                forcedReadNodeID = nil
            }
        }
    }
    /// Librarian rebuild step 1 — the chat whose switch is showing (the Librarian's / the Chats view's). Weak: the chat
    /// owns its own state; this only lets a flip land on the chat it was made in.
    @ObservationIgnored weak var boundChat: ChatSession?
    /// Part C — "Search the web instead" under an answer: the re-asked question skips the library once.
    @ObservationIgnored var skipLibraryOnce = false
    /// Bind the switch to `chat`. Nothing else moves (Part C: no mode is copied either way).
    /// ★ BU1 + review fix 12 — Retry, ↻ and the walk-away pick-up re-send through THIS pipeline (on Claude: the Claude chat
    /// lane), never the plain lane. Installed when the Librarian surface binds or restores a chat (a restored chat after a
    /// relaunch has had no turn yet) and again on every turn, so it always closes over the live store.
    func installResendHandler(chat: ChatSession, store: CorpusStore) {
        chat.resendHandler = { [weak self, weak chat] text in
            guard let self, let chat else { return }
            chat.showPendingQuestion(text)   // sweep 1 · 1.2 — a retried question shows while it reads, too
            await self.groundedSend(query: text, store: store, chat: chat)
            chat.endPendingQuestion(text)
        }
        chat.carryCompact = { [weak self, weak chat] q in   // Part F — the set-aside form of a carried packet
            guard let self, let chat else { return nil }
            return self.compactPacket(chat: chat, question: q, store: store)
        }
        chat.asideSnapshot = { [weak chat] q in   // review fix R2-4 — the Claude ceiling's snapshot, taken once
            guard let chat else { return nil }
            return Self.asideLines(chat: chat, question: q, store: store)
        }
    }

    func bindChat(_ chat: ChatSession) {
        if boundChat !== chat { boundChat = chat }
        if let u = unboundLibrary {
            unboundLibrary = nil
            if ChatReading.shared.record(chat.id)?.libraryOn == nil { ChatReading.shared.setLibrary(chat: chat.id, on: u) }
        }
    }
    @ObservationIgnored private var unboundLibrary: Bool? = nil
    /// Part H fix (s66) — the launcher's pill speaks for the NEXT chat: the launcher's Ask always starts a new chat (ruling
    /// 1), so the pill there shows and flips this, not the last chat's switch (it showed the old chat's "off", a flip landed
    /// on the old chat, and the new chat still started on). A new chat takes it as it starts (`applyNextChatLibrary`).
    /// Review s66 closing fixes 4, 5 — it is the ONE thing the pill shows whenever the next Ask starts a chat (the launcher,
    /// with or without a chat; an empty chat in view), so emptying or deleting the live chat never changes what the pill
    /// shows. It goes back to on only when the pill moves to a chat that has messages (the chat it started got its first
    /// message, or he opened an existing chat: `resetNextChat`), never by itself, and only his tap turns it off.
    var nextChatLibraryOn = true
    /// Review s66 closing fix 6 — an entry handed in through the plus while the pill speaks for the next chat: the chat the
    /// next Ask starts takes it (`applyNextChatLibrary`); the old chat's switch is never touched.
    var entryChosenForNewChat: String?
    /// The chat the next Ask starts (or the empty chat it lands in) takes the switch the pill showed, and the plus's entry if
    /// one waits. The reset to on waits for the chat's first message (a failed send leaves the pill as he set it).
    func applyNextChatLibrary(to chat: ChatSession) {
        bindChat(chat)
        if corpusAware != nextChatLibraryOn { corpusAware = nextChatLibraryOn }   // the value the pill showed: his tap, or on
        if let id = entryChosenForNewChat { entryChosenForNext = (chat.id, id); entryChosenForNewChat = nil }
    }
    /// The pill moved to a chat that has messages: the next chat's switch goes back to on and a waiting plus entry is let go.
    func resetNextChat() {
        if !nextChatLibraryOn { nextChatLibraryOn = true }
        if entryChosenForNewChat != nil { entryChosenForNewChat = nil }
    }
    /// Librarian rebuild step 6 — "An entry from your library" (the plus): the next question reads that entry in full,
    /// whatever its words; it is then simply held by the chat like anything else it read (Part C: no entry state, nothing
    /// is held to it). Turns the chat's library on (the user just asked it to read from the library).
    var entryChosenForNext: (chatID: UUID, id: String)?
    /// `forNextChat` (closing fix 6): the pill speaks for the next chat, so the entry waits for it and the next chat's switch
    /// turns on (his pick asks to read from the library); the chat on screen (the old one) is not touched.
    func chooseEntry(_ id: String, chat: ChatSession, forNextChat: Bool = false) {
        if forNextChat {
            entryChosenForNewChat = id
            if !nextChatLibraryOn { nextChatLibraryOn = true }
            return
        }
        bindChat(chat)
        if !corpusAware { corpusAware = true }
        entryChosenForNext = (chat.id, id)
    }
    /// The chosen entry, if it was chosen for `chat` (taken once).
    func takeChosenEntry(_ chat: ChatSession) -> String? {
        defer { entryChosenForNext = nil }
        guard let c = entryChosenForNext, c.chatID == chat.id else { return nil }
        return c.id
    }

    /// Librarian rebuild step 1 (option (b)) — what this turn changed about what's in play, told before the answer:
    /// "No longer reading *X* …" (it let go) / "Read *X* because your words matched it" (an entry the user didn't name).
    /// Set by `corpusCandidates`; saved on the answer (`Message.scopeNote`).
    var turnScopeNote: String?
    /// Part L — which way `corpusCandidates` decided this turn ("read(pin)", "read(title)", "read(subject)", "read(dated)",
    /// "read(held)", "read(dominance)", "read(range)", "survey", "empty", "empty(bar)", "none(subject)"). Claude's first
    /// pass sends by it (`claudeFirstPass`).
    @ObservationIgnored private(set) var firstPassMode = ""
    /// Walk fix a — what this turn's search named (a pin, the plus's entry, a title match) and each entry's best passage on
    /// the current question's words. Recorded by `corpusCandidates` on every route; only Claude's first pass reads them.
    @ObservationIgnored private(set) var firstPassNamedIDs: Set<String> = []
    @ObservationIgnored private(set) var firstPassTopPassage: [String: Float] = [:]
    /// Librarian rebuild step 3 — the dated path's span for this turn (nil on every other path): what the facts line and
    /// the plan card say ("23 entries · June 2026").
    struct DatedRange: Equatable { let label: String; let start: Date; let end: Date; let total: Int; let whole: Int; let listed: Int; let widened: Bool }
    var turnRange: DatedRange?
    /// Librarian rebuild step 4 — on a local model, a dated question whose entries didn't all go whole: every in-range
    /// entry (date order) and their whole length, for "Read them all (about N min)" on the card. Nil otherwise.
    var turnReadAll: (ids: [String], totalChars: Int)?

    /// The question points back at what was just read: a pronoun for it, or a follow-up opener ("And …", "Also …").
    static func pointsBack(_ q: String) -> Bool {
        let w = q.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }
        let pointers: Set<String> = ["it", "its", "it's", "this", "that", "these", "those", "they", "them", "their", "there", "he", "she", "him", "her"]
        if w.contains(where: pointers.contains) { return true }
        return ["and", "also", "so", "then", "but"].contains(w.first ?? "")
    }

    /// ★ Review fix R2-3 — is the question ABOUT what the chat holds (`heldText`: the held entries' full text and titles)?
    /// Every name it uses must be mentioned there; then it points back with a real pointer (`looksLikeWorkingSetFollowUp`:
    /// "…from this?", "tell me more", a short question leaning on it / that / these — never a bare opener like "And …"),
    /// or among its UNCOMMON content words (4+ letters, not in `commonWords`) at least one is mentioned there and at least
    /// half of them are. Fix 17's test (any pointer or opener, or ANY content word) held almost every general question in
    /// a chat that holds entries: "how long should I boil an egg?" ("long"), "is there a pharmacy open?" ("there"),
    /// "And what's the weather?" (the opener).
    static func heldMention(_ query: String, heldText text: String) -> Bool {
        guard namedTerms(query).allSatisfy({ ComputedFacts.mentions(text, $0) }) else { return false }
        if looksLikeWorkingSetFollowUp(query) { return true }
        let words = uncommonWords(query)
        let hit = words.filter { ComputedFacts.mentions(text, $0) }.count
        return hit >= 1 && hit * 2 >= words.count
    }
    /// R2-3 — a question's content words that aren't among the most frequent English words (stemmed as `mentions` is).
    static func uncommonWords(_ q: String) -> [String] {
        contentWords(q).filter { !commonWords.contains($0) && !commonWords.contains(ComputedFacts.stem($0)) }
    }
    /// R2-3 — about 300 of the most frequent English words of four letters or more (and their stems): a question sharing
    /// one of these with an entry says nothing about the entry. Part K — shared (`CommonWords.frequent`) with the Private
    /// check's title rule.
    nonisolated static var commonWords: Set<String> { CommonWords.frequent }

    /// The question's meaningful words (4+ letters, not a question or filler word): what a follow-up on an open entry
    /// must share with it for the entry to stay open.
    static func contentWords(_ q: String) -> [String] {
        let stop = CommonWords.filler
        let words = q.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 4 && !stop.contains($0) }
        var out: [String] = []
        for w in words where !out.contains(w) { out.append(w) }
        return out
    }
    static func matchedReadNote(title: String) -> String {
        "Read *\(title.isEmpty ? "an entry" : title)* because your words matched it."
    }

    /// Phase 2 — per-session Thinking toggle, OFF by default. Ephemeral to the Librarian session
    /// (no persistent thread to store it on); the pill/sheet write it; `groundedSend` forwards it
    /// to the ChatSession, which sends `think` to the Host (the only path that honors it).
    var thinkEnabled: Bool = false

    /// Brief AI5 — a Library-mode turn that found NOTHING in the room AND read as a
    /// current-information question parks the user's query here; the surface renders an
    /// app-level "Search the web instead" offer under the answer (NOT model text, never
    /// a citation). Tapping flips to General and re-sends (AI4 applies). Set after the
    /// empty-library answer commits; cleared on the next send, an accept, or a manual
    /// mode flip. Observable so the surface shows/hides the offer bar.
    var pendingWebSearchOffer: String? {
        get { boundChat.flatMap { webSearchOffer(in: $0) } ?? (webOfferSlot?.chat == nil ? webOfferSlot?.query : nil) }
        set { webOfferSlot = newValue.map { (query: $0, chat: boundChat?.id) } }
    }
    /// ★ Review s69 (finding 1) — an offer belongs to the chat whose answer it is under: stamped with that chat when it is
    /// set (inside a turn, the turn's own chat, even one that was left), shown and taken only there. Kept for its chat (back
    /// in it, it shows again) until the next send, an accept, or a switch flip clears it. Nil chat: set before any chat
    /// was bound (a self-test, the gallery).
    private var webOfferSlot: (query: String, chat: UUID?)? = nil
    func webSearchOffer(in chat: ChatSession) -> String? {
        guard let s = webOfferSlot, s.chat == nil || s.chat == chat.id else { return nil }
        return s.query
    }

    /// Brief BS3 — a SURVEY turn where ONE entry clearly leads parks a "Read *Title* in full?" offer
    /// here; the surface renders it under the answer, and tapping re-asks the SAME question with that
    /// entry force-read (`acceptReadInFullOffer`) — so the user never has to learn that pinning is
    /// the trick. Set only when the lead is strong (see `surveyLeadOffer`); cleared on the next send
    /// or an accept. Never model text / never a citation.
    struct ReadInFullOffer: Equatable { let query: String; let nodeID: String; let title: String }
    var pendingReadInFullOffer: ReadInFullOffer? {
        get { boundChat.flatMap { readInFullOffer(in: $0) } ?? (readOfferSlot?.chat == nil ? readOfferSlot?.offer : nil) }
        set { readOfferSlot = newValue.map { (offer: $0, chat: boundChat?.id) } }
    }
    /// ★ Review s69 (finding 1) — as `webOfferSlot`: the chat the offer was made in.
    private var readOfferSlot: (offer: ReadInFullOffer, chat: UUID?)? = nil
    func readInFullOffer(in chat: ChatSession) -> ReadInFullOffer? {
        guard let s = readOfferSlot, s.chat == nil || s.chat == chat.id else { return nil }
        return s.offer
    }

    // Brief BS3 note — a "Use {larger model}" ACTION is deliberately NOT wired: `ModelRouter.active`
    // already selects Host (32K) over FM/Ollama (4K) whenever a Host is paired, so a PARTIAL read
    // only ever happens on a 4K provider with NO larger model reachable — i.e. the brief's "otherwise
    // no button" is the ONLY reachable state. The footer still explains the partial and names the
    // model (`ReadReceipt.partialModel`); there is simply nothing larger to offer.

    /// Brief BS3 — a one-turn forced read target set by `acceptReadInFullOffer`: `corpusCandidates`
    /// treats this node exactly like a pin (READ it in full) for the single re-asked turn, then it's
    /// cleared. Lets the survey-lead offer re-read an entry the router had only skimmed.
    @ObservationIgnored var forcedReadNodeID: String? = nil
    /// Fix-up 3 (2.8) — this turn's ordinal follow-up ("the second note"), resolved to the last answer's entry.
    @ObservationIgnored var turnOrdinal: (id: String, word: String)? = nil
    #if DEBUG
    /// Fix-up 3 (2.8) — the entry the last ordinal follow-up resolved to (`-Fx3AppleSelfTest` part `c1`).
    @ObservationIgnored var debugOrdinalTarget: String? = nil
    #endif

    /// live-29 (1) — this turn's subject lookup (`LibrarianSubjectLookup.swift`), set by `corpusCandidates` and read by
    /// `groundedSend`: the subject + the entries in the room that name it (→ the absence guard), or the app's own
    /// "nothing found" answer when none does.
    @ObservationIgnored var lookupSubject: String? = nil
    @ObservationIgnored var lookupFoundIDs: [String] = []
    @ObservationIgnored var lookupNothingFound: String? = nil

    /// ★ Brief BU1 — the TURN PLAN: the ONE immutable object every GROUNDED Library turn is built
    /// from. `makeTurnPlan` is the single constructor; `groundedSend` (reached by every send entry
    /// point — composer new/existing chat, the "Read it in full" offer re-ask, Retry, ↻, and voice,
    /// which just fills the composer) sends its fields in ONE `chat.send` call. The packet
    /// (`modelText`), the request, the citation chips, and the read/skim receipt are all FIELDS OF
    /// ONE VALUE, derived together in one place — so the drift BU1 exists to kill (a turn that logs
    /// a 16,337-char read, then sends a request without it) is UNREPRESENTABLE: there is no second
    /// place any of them is assembled. Non-DEBUG on purpose — it drives the send in Release too, so
    /// Release can't drift from what the gauntlet proves under DEBUG.
    ///
    /// (Private mode — `corpusAware == false`, the web-tool / plain-chat lane — is deliberately NOT a
    /// TurnPlan: it carries no retrieval packet or receipt, so it has nothing to drift, and it flows
    /// through `sendWithTools` / the no-key notice, a different sink. The plan governs the grounded
    /// read/survey/empty turn, which is exactly where the drift lived.)
    /// Entries whose full text the current plan points back to (set only while `makeTurnPlan` renders).
    @ObservationIgnored private var entriesSentAbove: Set<String> = []

    struct TurnPlan {
        // The WIRE — exactly what ChatSession.send receives, all derived in makeTurnPlan.
        let displayText: String
        let modelText: String
        let systemPrompt: String
        let citations: [ChatSession.Message.Citation]?
        let alwaysCiteIndices: Set<Int>
        let readReceipt: ChatSession.Message.ReadReceipt?
        // Routing facts — logging, the survey-offer target, and the DEBUG invariants.
        let mode: String            // read | survey | empty
        let readNodeIDs: [String]   // entries read IN FULL
        let candidateCount: Int
        let cardCount: Int          // survey shape is asserted PER KIND (≤ 8 cards / ≤ 4 passages),
        let passageCount: Int       // never as one total — 8 + 4 = 12 is CORRECT, not an overflow.
        let cardNodeIDs: [String]   // survey card entries, best-first (the gauntlet's offer target)
        let chipIndices: [Int]      // candidate numbers offered as sources
        let windowTokens: Int       // the active backend's window
        let budgetChars: Int        // the derived char budget for this turn
        let readTitle: String?      // Brief BW5 — the read entry's title (resolved in makeTurnPlan)
        var reusedEntries: Int = 0  // entries pointed back to (cache-friendly follow-up), not resent
        var reusedHeaders: [String] = []   // their "[n] Title · … — read in full\n" headers (verified against the history)
        var estimateSeconds: Int? = nil   // first read: estimated wait to the first token
        // Derived from the ONE modelText — the receipt/invariants read the SAME string that ships.
        var packetChars: Int { modelText.count }
        var estTokens: Int { modelText.count / LibrarianState.charsPerToken }   // conservative (3 chars/tok)
        var alwaysCiteIndicesList: [Int] { alwaysCiteIndices.sorted() }

        /// Brief BW5 — the human "prefill" line for this turn, shown in the answer slot until the
        /// first token streams: the read entry's title for a READ, a generic line for a survey, and
        /// nothing (→ the plain shimmer) for the empty room. Uses the pre-resolved `readTitle` so it
        /// needs no main-actor store access.
        func prefillNotice() -> String? {
            switch mode {
            case "read":
                // T ruling (2026-10-09): "Reading <entry>… ~N s" on a first read worth waiting for (≥ 5 s).
                if let s = estimateSeconds, s >= 5 { return "Reading \(readTitle ?? "your entry")… ~\(s) s" }
                return "Reading \(readTitle ?? "your entry")…"
            case "survey": return "Skimming your library…"
            default:       return nil
            }
        }
    }

    #if DEBUG
    /// Brief BU1 — the plan the ONE pipeline actually decided + sent for the last Library turn. The
    /// gauntlet asserts the BU1 invariants against it (request chars == packet chars by construction;
    /// estimated tokens < window; a READ turn carries its entry as a chip; a re-ask replaces its
    /// answer) — only checkable because the decision and the wire are the SAME object.
    @ObservationIgnored var debugLastTurn: TurnPlan? = nil
    /// Review fix 17 — what made the last question read what the chat holds ("rank" / "mention"; "" if nothing did).
    @ObservationIgnored var debugHeldTrigger = ""
    /// R2-3's row — skip the held "rank" rule so the mention test decides (the real turn, any library).
    @ObservationIgnored var debugHeldRankOff = false
    #endif

    /// Read-only indicator of the model that will answer the next Ask (the FM
    /// friendly name, or a remote endpoint's model id). STORED + observable so the
    /// surface updates when an async probe lands; refreshed via `refreshActiveModel()`
    /// — deliberately NOT read per render, because resolving the provider hits the
    /// Keychain (XPC) and a remote endpoint hits the network, neither of which
    /// belongs in `body`. Defaults to the FM name.
    private(set) var activeModelLabel: String = ModelRouter.foundationModelName
    @ObservationIgnored private var labelGeneration = 0

    /// STATE 2 for the Ask field — no free-text provider exists (no ollama endpoint AND FM
    /// unavailable; the local model is NOT wired to Ask). Cached from `ModelRouter.askHasNoProvider`
    /// in `refreshActiveModel` (OFF the render path — it does a Keychain/XPC read via `active`) so
    /// the input gate can read it from `body` without a per-frame XPC hit. When true, Ask is gated
    /// behind a connected model rather than sending into a guaranteed `foundationModelUnavailable`.
    private(set) var askUnavailable: Bool = false

    /// Brief BN3 — the active backend's context window (tokens), CACHED off the render path (same
    /// reason as `activeModelLabel`: `ModelRouter.contextWindowTokens` reads the Keychain via
    /// `active`). Drives ONLY the standing `contextFillFraction` ring, which may be read from a
    /// `body`; the per-turn budget (`askContextCharBudget`) reads the window LIVE in the async send
    /// path instead. Defaults to FM's 4K so the ring is sane before the first refresh.
    private(set) var activeContextWindowTokens: Int = 4_096

    /// Refresh the model indicator OFF the render path. Resolves the live provider
    /// (so an endpoint swapped in Settings is reflected on the next turn) and probes
    /// a remote endpoint's model id (best-effort → resting label). Cheap for FM (no
    /// network). Called on surface appear and when the Ask field focuses — mirroring
    /// the personal-voice hook's "read fresh right before it matters" cadence.
    func refreshActiveModel() async {
        #if DEBUG
        // `-MockModelName <id>` forces the label (headless verification of the
        // remote-endpoint state without a live server). No-op without the arg.
        if let mock = UserDefaults.standard.string(forKey: "MockModelName"), !mock.isEmpty {
            activeModelLabel = mock
            askUnavailable = false   // a mocked label implies a model is present
            return
        }
        // `-AskNoProvider YES` — force STATE 2 so the gate/notice can be exercised in the
        // Simulator (which can't reach it via FM availability alone). No-op without the arg.
        if UserDefaults.standard.bool(forKey: "AskNoProvider") {
            activeModelLabel = "No model"
            askUnavailable = true
            return
        }
        #endif
        // S3d (seen on T's phone) — a slow probe of a server picked a minute ago must not land over a newer label.
        labelGeneration += 1
        let generation = labelGeneration
        let label = await ModelRouter.resolveActiveModelName()
        guard generation == labelGeneration else { return }
        activeModelLabel = label
        askUnavailable = ModelRouter.askHasNoProvider
        activeContextWindowTokens = ModelRouter.contextWindowTokens   // Brief BN3 — cache for the ring
    }

    /// User-defined standing voice (c7) — read fresh on each prompt build
    /// so Settings edits take effect on the next Ask without re-creating
    /// the session. Returns "" when unset or whitespace-only.
    ///
    /// Brief CH-A1b — appended LAST (it was a prefix, then buried under ~400 words of rules; small models
    /// weight the last instructions most). It overrides the default voice, never the rules.
    private var standingVoiceSuffix: String {
        let raw = UserDefaults.standard.string(forKey: "librarianPersonalPrompt") ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "\n\nThe user has told you how they'd like you to sound — follow it: " + trimmed
    }

    /// Surface-visible flag for the personal-voice indicator. Pure UI hook —
    /// the prompt builder reads UserDefaults directly so changes in Settings
    /// land on the next Ask regardless of whether the surface re-evaluated.
    var hasPersonalVoice: Bool {
        let raw = UserDefaults.standard.string(forKey: "librarianPersonalPrompt") ?? ""
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Brief AA3 + BN3 — the ask context in up to THREE labelled sections, continuous numbering:
    /// `ENTRIES READ IN FULL` (BN3 — whole entries, the answer surface) → `ENTRIES ON THIS TOPIC`
    /// (cards, one line each — breadth) → `PASSAGES` (block excerpts — depth). Each section is
    /// omitted when empty. The read-in-full section leads because "find, then read": the whole
    /// entries are what the answer comes from; cards/passages are what FOUND the rest.
    /// Brief CI — the COMPUTED FACTS section for this packet (nil when it carries no fact). Pure given the
    /// packet, the node dates, the scope size and today; `-CIToday yyyy-MM-dd` (DEBUG) pins today for tests.
    private func computedFacts(query: String, candidates: [NumberedCandidate], store: CorpusStore, allowance: Int) -> String? {
        let cal = ComputedFacts.calendar()
        var today = Date()
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "CIToday") {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = cal.timeZone
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: s) { today = cal.date(byAdding: .hour, value: 12, to: d) ?? d }
        }
        #endif
        // CI-2 ruling 1 — what the model can SEE of each node (all its packet items joined) + its approximate length.
        var shown: [String: String] = [:]
        for c in candidates {
            var t = ""
            switch c.payload {
            case .entry(let e): t = e.text
            case .passage(let m): t = m.block.text
            case .card(let card): t = card.gist
            }
            shown[c.nodeID, default: (store.nodes.first { $0.id == c.nodeID }?.title ?? "")] += "\n" + t
        }
        let entries: [ComputedFacts.PacketEntry] = candidates.map { c in
            let node = store.nodes.first { $0.id == c.nodeID }
            var readText: String? = nil, partial = false
            if case .entry(let e) = c.payload { readText = e.text; partial = e.partial }
            var e = ComputedFacts.PacketEntry(number: c.number, nodeID: c.nodeID, title: node?.title ?? "Untitled",
                                              created: node?.createdAt, readText: readText)
            e.shownText = shown[c.nodeID] ?? ""
            e.words = node.map(Self.approximateWords)
            e.ownNote = node.map { $0.cardProvenance().kind == .note } ?? true   // audit: a saved/imported entry was "added", not "written"
            e.partial = partial
            return e
        }
        let noun: String = { if case .corpus = selectedScope { return "library" }; return "collection" }()
        return ComputedFacts.build(.init(today: today, calendar: cal, question: query, entries: entries,
                                         scopeTotal: store.nodes(in: selectedScope).count, scopeNoun: noun,
                                         allowanceChars: allowance,
                                         // Session 3: range lines on EVERY read entry with a measurement table — gating them to
                                         // explicit range questions made "what do my lab results reveal?" misreport ranges (A6b
                                         // 3 rows); the non-lab-table misfire is closed by the measurement-unit rule instead.
                                         rangeQuestion: true, rangeComplete: turnRange != nil))
    }

    /// CI-2 ruling 1 — an entry's approximate length in words (its text items + any document's extracted text), for
    /// "longest of the entries shown". Synchronous and deterministic; never shown as more than "about N words".
    static func approximateWords(_ node: Node) -> Int {
        var n = 0
        // Session 3 audit fix — EVERY text the entry carries (a 2,000-word voice memo was "about 0 words").
        func w(_ t: String?) -> Int { (t ?? "").split(whereSeparator: { $0.isWhitespace }).count }
        for item in node.countedItems {   // Arc B — a verbatim extracted copy counts once
            n += w(item.content) + w(item.transcript) + w(item.preview) + w(item.ogDescription)
            for d in item.documentItems ?? [] { n += w(d.extractedText) }
            for l in item.linkItems ?? [] { n += w(l.description) }
            for m in item.mediaItems ?? [] { n += w(m.analysis?.recognizedText) + w(m.caption) }
        }
        return n
    }

    private func buildAskContext(
        candidates: [NumberedCandidate],
        store: CorpusStore
    ) -> String {
        guard !candidates.isEmpty else { return "" }
        let reads = candidates.filter { $0.isEntryRead }
        let cards = candidates.filter { $0.isCard }
        let passages = candidates.filter { !$0.isCard && !$0.isEntryRead }
        var sections: [String] = []
        if !reads.isEmpty {
            let blocks = reads.compactMap { c -> String? in
                guard case .entry(let e) = c.payload else { return nil }
                if entriesSentAbove.contains(c.nodeID) {
                    return "\(Self.entryReadHeader(for: c, store: store)) — its full text is in the earlier message above, unchanged"
                }
                return "\(Self.entryReadHeader(for: c, store: store))\n\(Self.stripFootnotes(e.text))"
            }.joined(separator: "\n\n———\n\n")
            sections.append("ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n\(blocks)")
        }
        if !cards.isEmpty {
            let lines = cards.map { Self.cardContextLine(for: $0, store: store) }.joined(separator: "\n")
            sections.append("ENTRIES ON THIS TOPIC:\n\(lines)")
        }
        if !passages.isEmpty {
            let blocks = passages.compactMap { c -> String? in
                guard case .passage(let m) = c.payload else { return nil }
                return "\(Self.passageHeader(for: c, store: store))\n\(Self.stripFootnotes(m.block.text))"
            }.joined(separator: "\n\n---\n\n")
            sections.append("PASSAGES:\n\(blocks)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// Brief BU4 — ownership phrasing for a packet-item label. The model must never read a SAVED
    /// article as the user's OWN words: a note is "authored by you"; a saved link is "saved from
    /// <site>"; a document/image is something the user ADDED to their library. This is the
    /// "tell the model plainly whose words these are" half of BU4's grounding.
    /// Session 3 audit fix — a saved Wikipedia page carries its own "[3]" footnotes; quoted back, they parsed as OUR
    /// citation markers (a chip to packet [3]). Bracketed numbers are removed from packet text before the model sees it.
    static func stripFootnotes(_ t: String) -> String {
        t.replacingOccurrences(of: #"\[\d{1,3}\]"#, with: "", options: .regularExpression)
    }

    /// T ruling (2026-10-09) — an entry the user COMPILED rather than lived: tagged "Research" or titled "Deep Dive".
    /// Measured before (Session 2 (c)): the linguistics deep dive, labelled "authored by you", was read as T's own
    /// experience in 4 of 4 answers ("in [1], you describe how…").
    static func isResearchNote(_ node: Node?) -> Bool {
        guard let n = node else { return false }
        return n.tags.contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Research") == .orderedSame }
            || n.title.range(of: #"\bdeep[\s-]*dive\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func ownershipLabel(kind: Node.BlockProvenance, domain: String?, research: Bool = false) -> String {
        switch kind {
        case .note:      return research ? "research notes you compiled" : "authored by you"
        case .savedLink: return "saved from \(domain ?? "the web")"
        case .document:  return "a document you added"
        case .imageText: return "text from your image"
        }
    }

    /// Brief BU4 — the entry's own date (when the user created/saved it). STABLE per entry, so it is
    /// cache-safe at the top of the packet (unlike a per-turn "today is …" timestamp, which BU4 keeps
    /// out of the prefix). `yyyy-MM-dd`, POSIX-stable.
    private static let entryDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static func entryDate(for nodeID: String, store: CorpusStore) -> String {
        guard let node = store.nodes.first(where: { $0.id == nodeID }) else { return "undated" }
        return entryDateFormatter.string(from: node.createdAt)
    }

    /// Brief BN3 + BU4 — the header for a full-entry read: `[n] <Title> · <ownership> · <date>`
    /// (+ ` — read in full` / ` — PARTIAL: best excerpts of a long entry`). `[n]` is the citation
    /// handle the model cites back (see `askSystemPrompt`); ownership + date are BU4's grounding.
    private static func entryReadHeader(for c: NumberedCandidate, store: CorpusStore) -> String {
        guard case .entry(let e) = c.payload else { return "" }
        let (kind, domain) = provenance(for: c, store: store)
        let tail = e.partial ? " — PARTIAL: best excerpts of a long entry" : " — read in full"
        return "[\(c.number)] \(e.title) · \(ownershipLabel(kind: kind, domain: domain, research: isResearchNote(store.nodes.first { $0.id == c.nodeID }))) · \(entryDate(for: c.nodeID, store: store))\(tail)"
    }

    /// Brief W1 + BU4 — a passage's header: `[n] <Title> · <ownership> · <date>`.
    private static func passageHeader(for c: NumberedCandidate, store: CorpusStore) -> String {
        let title = store.nodes.first { $0.id == c.nodeID }?.title ?? "Untitled"
        let (kind, domain) = provenance(for: c, store: store)
        return "[\(c.number)] \(title) · \(ownershipLabel(kind: kind, domain: domain, research: isResearchNote(store.nodes.first { $0.id == c.nodeID }))) · \(entryDate(for: c.nodeID, store: store))"
    }

    /// Brief AA3 + BU4 — a card's ENTRIES-ON-THIS-TOPIC line:
    /// `[n] <Title> · <ownership> · <date> — <gist>`.
    private static func cardContextLine(for c: NumberedCandidate, store: CorpusStore) -> String {
        guard case .card(let card) = c.payload else { return "" }
        let title = store.nodes.first { $0.id == card.nodeID }?.title ?? "Untitled"
        let (kind, domain) = provenance(for: c, store: store)
        return "[\(c.number)] \(title) · \(ownershipLabel(kind: kind, domain: domain, research: isResearchNote(store.nodes.first { $0.id == c.nodeID }))) · \(entryDate(for: c.nodeID, store: store)) — \(card.gist)"
    }

    /// AA4 — compact card line for the S5 log (title only, gist omitted to keep the
    /// per-turn record short with up to 30 cards).
    private static func cardLogLine(for c: NumberedCandidate, store: CorpusStore) -> String {
        guard case .card(let card) = c.payload else { return "" }
        let title = store.nodes.first { $0.id == card.nodeID }?.title ?? "Untitled"
        let (kind, _) = provenance(for: c, store: store)
        let label = (kind == .note) ? "" : "\(provenanceLabel(kind)) — "
        return "[\(c.number)] \(label)\(title)"
    }

    /// Compaction pass — fires before an LLM call when the running
    /// fill estimate would push us into the danger zone for the
    /// model's context window. Feeds `sessionHistory` (plus any
    /// existing `compactedSummary`) to the same model the user is
    /// talking to, asks for a single dense paragraph, then folds the
    /// turns away. Net effect: `contextFillFraction` drops back into
    /// the cyan band and the next prompt fits.
    ///
    /// Failure is non-fatal — if the compaction call errors, history
    /// stays intact and the user's actual query proceeds with the
    /// uncompacted prompt. The user-visible Ask call may then itself
    /// fail with a window error, which is no worse than what would
    /// have happened without this commit. A log line surfaces the
    /// failure for diagnostic purposes.
    ///
    /// Runs only when at least two turns are pending — single-turn
    /// "compaction" would just paraphrase one exchange at no benefit.
    private func runCompactionIfNeeded() async {
        guard contextFillFraction >= Self.compactionThreshold else { return }
        guard sessionHistory.count >= 2 else { return }

        let toFold = sessionHistory
        let foldCount = toFold.count
        let priorSummary = compactedSummary

        let exchangesText = toFold.map { ex in
            "Q: \(ex.query)\nA: \(ex.responseText)"
        }.joined(separator: "\n---\n")

        let priorBlock: String
        if let priorSummary, !priorSummary.isEmpty {
            priorBlock = "Earlier conversation (already compacted once): \(priorSummary)\n\n"
        } else {
            priorBlock = ""
        }

        let compactionPrompt = """
        \(priorBlock)Conversation turns to summarize:

        \(exchangesText)

        Summarize the conversation above into a single dense paragraph (~120 words) that preserves the key themes, what the user concluded, and any unresolved threads. Write in third person ("the user asked…"). Be specific. Do not include a header or label — just the paragraph.
        """

        do {
            let summary = try await ModelRouter.generate(
                systemPrompt: compactionSystemPrompt,
                userPrompt: compactionPrompt
            )
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            compactedSummary = trimmed
            compactedExchangeCount += foldCount
            compactedCitationIDs.append(contentsOf: toFold.flatMap(\.citationNodeIDs))
            sessionHistory.removeAll()
            print("[Librarian] Compacted \(foldCount) turns into \(trimmed.count) chars; ring drains to \(String(format: "%.2f", contextFillFraction))")
        } catch {
            print("[Librarian] Compaction failed: \(error). Proceeding with full history.")
        }
    }

    /// System prompt for the compaction pass. Distinct from
    /// `askSystemPrompt` because the model is doing summarization,
    /// not reflection — different shape, different stopping criteria.
    private var compactionSystemPrompt: String {
        "You are a precise summarizer. Given a conversation between a user and an AI assistant that helps them think across their entries, produce a single dense paragraph capturing the substantive content: what was asked, what was found or concluded, and any threads still open. Specific, not generic. Output only the paragraph — no preface, no header, no trailing meta."
    }

}

#if DEBUG
/// `-SearchRelatedSelfTest` — live-27 (4e): the RELATED list never shows one entry twice. Synthetic: an entry whose two
/// matched blocks are bare bullets (both fall back to its summary — T's identical-snippet case), a block of another
/// entry between them, and a second, weaker block of that other entry.
enum SearchRelatedSelfTest {
    @MainActor static func run() -> String {
        var rows: [(String, Bool, String)] = []
        func row(_ n: String, _ ok: Bool, _ d: String = "") { rows.append((n, ok, d)) }
        func block(_ id: String, _ item: String, _ text: String) -> NodeBlock {
            NodeBlock(blockID: id, itemID: item, chunkIndex: 0, text: text, embedding: [], embeddingBasis: nil, sourceHash: "x",
                      embedderVersion: 1, charLocation: 0, charLength: text.count)
        }
        let t = Date(timeIntervalSince1970: 1_760_600_000)
        let a = Node(id: "rel-a", createdAt: t, updatedAt: t, title: "Tide tables", summary: "Low and high water for the week.", tags: [], items: [])
        let b = Node(id: "rel-b", createdAt: t, updatedAt: t, title: "Harbour wall", summary: "Notes from the west end.", tags: [], items: [])
        let matches = [BlockMatch(block: block("a1", "a-note", "-"), nodeID: "rel-a", score: 0.81),
                       BlockMatch(block: block("b1", "b-note", "The harbour wall at low tide shows every pool along the west end."), nodeID: "rel-b", score: 0.74),
                       BlockMatch(block: block("a2", "a-note", "- "), nodeID: "rel-a", score: 0.70),
                       BlockMatch(block: block("b2", "b-note", "Weed on the lower steps; the ladder is loose near the top rung."), nodeID: "rel-b", score: 0.52)]
        let out = LibrarianState.relatedRows(matches, node: { id in [a, b].first(where: { $0.id == id }) }, query: "harbour")
        row("one-row-per-entry", out.map(\.nodeID) == ["rel-a", "rel-b"], "\(out.map { "\($0.nodeID):\($0.id)" })")
        row("keeps-the-best-ranked-row", out.first?.id == "a1" && out.last?.id == "b1" && out.first?.score == 0.81)
        row("the-summary-fallback-still-applies", out.first?.snippet == "Low and high water for the week.")
        let fails = rows.filter { !$0.1 }
        return (fails.isEmpty ? "PASS — \(rows.count)/\(rows.count)" : "FAIL — \(rows.count - fails.count)/\(rows.count)")
            + rows.map { "\n\($0.1 ? "PASS" : "FAIL") \($0.0)\($0.2.isEmpty ? "" : " — \($0.2)")" }.joined()
    }
}
#endif

// MARK: - Librarian rebuild step 3: the dated path (a time named in the question chooses the entries) and the ladder

extension LibrarianState {
    /// Every entry dated in `window` (the room's, hidden and — on a Claude turn — Private ones left out), then the ladder.
    /// Nil when no entry falls in it (the usual path runs; its facts line says none of those shown do).
    fileprivate func datedPacket(window w0: ComputedFacts.Window, query: String, store: CorpusStore, budget: Int,
                                 queryVector qv: [Float]) async -> (candidates: [NumberedCandidate], receipt: ChatSession.Message.ReadReceipt)? {
        let cal = Calendar.current
        func inWindow(_ start: Date, _ end: Date) -> [Node] {
            let s = cal.startOfDay(for: start), e = cal.startOfDay(for: end)
            return store.nodes(in: selectedScope).filter { n in
                guard !store.isHidden(n) else { return false }
                let d = cal.startOfDay(for: n.createdAt)
                return d >= s && d <= e
            }.sorted { $0.createdAt < $1.createdAt }
        }
        var start = w0.start
        var entries = inWindow(w0.start, w0.end)
        var widened = false
        // T 12-21: "lately" = the last 30 days; fewer than 3 entries there widens it to 60, and the card says so.
        if (w0.phrase == "lately" || w0.phrase == "recently"), entries.count < 3,
           let s60 = cal.date(byAdding: .day, value: -59, to: cal.startOfDay(for: w0.end)) {
            start = s60; entries = inWindow(s60, w0.end); widened = true
        }
        guard !entries.isEmpty else {
            // F4 (row 6) — an empty "lately" says so, and the usual path looks across the library (draft wording, T's).
            if w0.phrase == "lately" || w0.phrase == "recently" {
                let line = "Nothing in the last 60 days, so I looked across your library."
                turnLookedAcross = line
                turnScopeNote = [turnScopeNote, line].compactMap { $0 }.joined(separator: " ")
            }
            return nil
        }
        let ids = entries.map(\.id)

        // What the ladder may spend: a local model its read budget; Claude the room under the cost line as well.
        let profile = ModelProfile.active
        var wholeBudget = budget
        // Fix-up 2 (F20) — a model with no price at all plans as the dearest model on the page, so the line still holds.
        if profile.kind == .claude, case .anthropic(let model) = ModelRouter.active {
            let price = ClaudePrices.price(for: model) ?? ClaudePrices.dearest
            let lineTokens = (ClaudeHand.costLine * 1_000_000 - Double(Self.typicalAnswerTokens) * price.output) / price.input - 2_000
            wholeBudget = min(budget, max(0, Int(lineTokens)) * Self.charsPerToken)
        }
        var full: [String: Int] = [:]
        for id in ids { full[id] = await store.readInFullText(nodeID: id).count + 120 }
        let totalWhole = full.values.reduce(0, +) + 440

        // Most relevant first, for the whole reads when not everything fits.
        let matches = await store.askMatches(query: query, scope: .nodeIDs(Set(ids)), topK: 40, queryVector: qv)
        let ranking = Self.entryRanking(passages: matches).map(\.nodeID)
        var order: [String] = ranking.filter { ids.contains($0) }
        for id in ids where !order.contains(id) { order.append(id) }

        var readTargets: [String] = []
        var cards: [CardMatch] = []
        if totalWhole <= wholeBudget {
            readTargets = ids   // rung 2: every in-range entry whole, in date order
        } else {
            // rung 3: every in-range entry's title, date and one-line summary, plus the most relevant whole that fit.
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "d MMM yyyy"
            for n in entries {
                let s = (n.substrateSummary?.isEmpty == false ? n.substrateSummary! : n.summary).trimmingCharacters(in: .whitespacesAndNewlines)
                cards.append(CardMatch(nodeID: n.id, gist: "\(df.string(from: n.createdAt)) · \(s.isEmpty ? "(no summary)" : String(s.prefix(220)))", score: 0))
            }
            var used = 440 + cards.reduce(0) { $0 + $1.gist.count + 120 }
            for id in order {
                guard let c = full[id], used + c <= wholeBudget else { continue }
                readTargets.append(id); used += c
                if readTargets.count >= 12 { break }
            }
            let readSet = Set(readTargets)
            cards = cards.filter { !readSet.contains($0.nodeID) }
            // Whole reads keep date order too, so the packet reads as a timeline.
            readTargets = ids.filter { readSet.contains($0) }
        }
        let (candidates, receipt) = await buildReadPacket(readTargets: readTargets, rankedPassages: [], cards: cards,
                                                          carried: [], budget: budget, queryVector: qv, store: store, maxSkim: .max)
        let whole = candidates.filter(\.isEntryRead).count
        let listed = Set(candidates.map(\.nodeID)).count
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "d MMM"
        let label = widened ? "the last 60 days (since \(df.string(from: start)); fewer than 3 entries in the last 30)"
            : (w0.phrase == "lately" || w0.phrase == "recently") ? "the last 30 days (since \(df.string(from: start)))" : w0.label
        turnRange = DatedRange(label: label, start: start, end: w0.end, total: entries.count, whole: whole, listed: listed, widened: widened)
        if profile.kind != .claude, whole < entries.count {
            turnReadAll = (ids, ids.reduce(0) { $0 + (full[$1] ?? 0) })
        }
        let summaries = listed - whole
        // Fix-up 1 (A8) — one colon at most: "13 entries from the last 30 days (since 23 Nov), all read in full."
        var note = "\(entries.count) \(entries.count == 1 ? "entry" : "entries") from \(label), "
        if summaries == 0 { note += whole == 1 ? "read in full." : "all read in full." }
        else { note += "\(whole) read in full, \(summaries) from \(summaries == 1 ? "its" : "their") one-line summar\(summaries == 1 ? "y" : "ies")." }
        if listed < entries.count { note += " \(entries.count - listed) didn't fit and weren't read." }
        turnScopeNote = note
        return (candidates, receipt)
    }

    /// A typical answer's length on the Library route (the cost estimate's output side; design open point 7).
    static var typicalAnswerTokens: Int { CostEstimate.typicalAnswer(library: true) }

    /// Librarian rebuild step 4 — what the card needs from this turn: the dated span, and on a local model whose dated
    /// question didn't fit, "Read them all (about N min)" (the pilot's way (d): every in-range entry read whole in rounds
    /// that fit the model, each round writing notes that bear on the question; the answer is written from the notes).
    func planContext(query: String, candidates: [NumberedCandidate], store: CorpusStore) -> PlanContext? {
        guard let range = turnRange else { return nil }
        var ctx = PlanContext(rangeLabel: range.label, rangeTotal: range.total, readAll: nil)
        if let ra = turnReadAll, Self.offersReadAll(ModelProfile.active.kind) {
            let cap = Self.readAllRoundChars(budget: askContextCharBudget())
            let rounds = max(1, Int((Double(ra.totalChars) / Double(cap)).rounded(.up)))
            let minutes = ReadAllPlan.minutes(totalChars: ra.totalChars, rounds: rounds, prefillTokensPerSecond: PrefillSpeed.tokensPerSecond())
            ctx.readAll = ReadAllPlan(entries: ra.ids.count, rounds: rounds, minutes: minutes) { [weak self] progress in
                guard let self else { throw CancellationError() }
                return try await self.readAllRounds(query: query, ids: ra.ids, label: range.label, candidates: candidates,
                                                    store: store, progress: progress)
            }
        }
        return ctx
    }

    /// Where "Read them all" is offered (s52, measured on cases-dates, the 217-entry synthetic library): the user's own
    /// server models — 4B 7/8 (= Send), 9B 7/8 (Send 6/8). Not Apple's on-device model: its ~4K window can't hold the
    /// summaries and the notes together (3/8 against Send's 7/8, three times as slow; the pilot's (d) 3.0 vs (b) 4.2).
    /// Not Claude (the ladder sends whole entries under the cost line instead). Raised with Companion as an amend request.
    static func offersReadAll(_ kind: ModelProfile.Kind) -> Bool { kind == .server || kind == .host || kind == .local }

    /// One round's text: the model's whole read budget, less room for the instructions and the notes it writes.
    static func readAllRoundChars(budget: Int) -> Int { max(2_000, budget - 1_500) }
    static let readAllInstructions = "You read a person's own notes to answer their question. Note only what bears on the question; never guess. End every note with the entry number it rests on, like [3]."

    /// Every in-range entry whole, in date order, cut into rounds that fit; notes per round; folded when they don't fit
    /// the answer's packet. Returns the turn's packet: the notes, the computed facts, the question last.
    fileprivate func readAllRounds(query: String, ids: [String], label: String, candidates: [NumberedCandidate], store: CorpusStore,
                                   progress: @escaping @MainActor (Int, Int) -> Void) async throws -> String {
        let budget = askContextCharBudget()
        let cap = Self.readAllRoundChars(budget: budget)
        var number: [String: Int] = [:]
        for c in candidates where number[c.nodeID] == nil { number[c.nodeID] = c.number }
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "d MMM yyyy"
        var pieces: [String] = []
        for id in ids {
            guard let n = store.nodes.first(where: { $0.id == id }) else { continue }
            let head = "\(number[id].map { "[\($0)] " } ?? "")\(n.title.isEmpty ? "Untitled entry" : n.title) (\(df.string(from: n.createdAt)))"
            var rest = Substring(await store.readInFullText(nodeID: id))
            var part = 0
            repeat {
                let chunk = rest.prefix(max(500, cap - head.count - 40))
                rest = rest.dropFirst(chunk.count)
                pieces.append(head + (part > 0 ? " (continued)" : "") + "\n" + chunk)
                part += 1
            } while !rest.isEmpty
        }
        var batches: [String] = []
        var cur = ""
        for p in pieces {
            if !cur.isEmpty, cur.count + p.count + 2 > cap { batches.append(cur); cur = "" }
            cur += p + "\n\n"
        }
        if !cur.isEmpty { batches.append(cur) }
        var notes: [String] = []
        for (i, b) in batches.enumerated() {
            try Task.checkCancellation()
            progress(i + 1, batches.count)
            let r = try await ModelRouter.generate(systemPrompt: Self.readAllInstructions,
                                                   userPrompt: "The question: \(query)\n\nEntries:\n\(b)\nNotes that bear on the question, one per line, each ending with its entry number:",
                                                   maxTokens: 600)
            notes.append(Self.stripThinking(r))
        }
        // The packet keeps what Send carries — every in-range entry's date, title and one-line summary (the ladder's
        // rung 3) — and the notes fill the room left (s52: notes alone, 3.1k tokens against Send's 7.8k, lost the
        // details: cases-dates 5/8 vs 7/8 on the 4B). Then fold the notes until they fit (two at a time; a few passes).
        var summaryLines: [String] = []
        for id in ids {
            guard let n = store.nodes.first(where: { $0.id == id }) else { continue }
            let sum = (n.substrateSummary?.isEmpty == false ? n.substrateSummary! : n.summary).trimmingCharacters(in: .whitespacesAndNewlines)
            summaryLines.append("\(number[id].map { "[\($0)] " } ?? "")\(n.title.isEmpty ? "Untitled entry" : n.title) (\(df.string(from: n.createdAt))): \(sum.isEmpty ? "(no summary)" : String(sum.prefix(220)))")
        }
        let factsRoom = Self.factsAllowance(budget: budget)
        var summaries = summaryLines.joined(separator: "\n")
        let summaryCap = (budget - factsRoom) / 2
        if summaries.count > summaryCap, let cut = summaries.prefix(summaryCap).lastIndex(of: "\n") { summaries = String(summaries[..<cut]) }
        let notesCap = max(1_000, budget - factsRoom - summaries.count - 900)
        var passes = 0
        while notes.joined(separator: "\n").count > notesCap, notes.count > 1, passes < 4 {
            try Task.checkCancellation()
            passes += 1
            var merged: [String] = []
            var i = 0
            while i < notes.count {
                if i + 1 < notes.count {
                    let r = try await ModelRouter.generate(systemPrompt: Self.readAllInstructions,
                                                           userPrompt: "The question: \(query)\n\nNotes:\n\(notes[i])\n\(notes[i + 1])\n\nCombine into one list of notes, keeping every entry number:",
                                                           maxTokens: 700)
                    merged.append(Self.stripThinking(r)); i += 2
                } else { merged.append(notes[i]); i += 1 }
            }
            notes = merged
        }
        var notesText = notes.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if notesText.count > notesCap, let cut = notesText.prefix(notesCap).lastIndex(of: "\n") { notesText = String(notesText[..<cut]) }
        let facts = computedFacts(query: query, candidates: candidates, store: store, allowance: factsRoom)
        return """
        Some of your notes were retrieved for you — they may or may not be relevant to the question:

        Every entry from \(label), with its date and one-line summary:
        \(summaries)

        Notes made by reading all \(ids.count) of them in full, in rounds. Each note ends with the number of the entry it rests on:
        \(notesText)
        \(facts.map { "\n" + $0 + "\n" } ?? "")
        \(Self.packetEnd)Question: \(query)
        """
    }

    /// A reasoning model's one-shot reply can carry its `<think>…</think>`; the notes keep only what follows.
    static func stripThinking(_ s: String) -> String {
        if let r = s.range(of: "</think>") { return String(s[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


// MARK: - Chat remembers, Part D · Claude's library tools

/// Runs Claude's `search_library` and `read_entry` for one turn. Both run inside `CloudBoundary.$building` and pass
/// `CloudBoundary.admit`, so a Private entry is invisible to them: not its text, title, summary, date, picture or the fact
/// that it exists, and no count of what was left out goes back. What they return joins the request only through
/// `CloudBoundary.extend`, which scans it like any material. With the library off for the chat, neither reads anything:
/// the call answers that access is off and the app's notice follows the answer.
@MainActor final class ClaudeLibraryRunner: ClaudeLibraryTools {
    let store: CorpusStore
    weak var state: LibrarianState?
    weak var chat: ChatSession?
    let on: Bool
    /// Review fix 10 — every entry listed this turn, by the chat-wide number it was listed under (never reset by a later
    /// search, so read_entry(n) always means the entry shown as n).
    private var listed: [Int: String] = [:]
    /// Entries given a chat-wide number this turn (listed or read twice → the same number).
    private var numbered: [String: Int] = [:]
    /// What the chat already holds (and this question's own material): entry → its chat-wide number. Set by the turn.
    var held: [String: Int] = [:]
    private(set) var highestNumber = 0
    /// Part C — set when a tool reached for the library while it was off (the app's notice follows the answer).
    private(set) var reachedWhileOff = false
    /// Part D — the card part-way through an answer (Part 0 item 4): asked before a read would take the turn over the
    /// line. Nil: no card (a harness, or the walk-away copy, which ends "waiting" instead).
    var askCard: ((_ title: String, _ cost: Double) async -> PlanCard.Choice)? = nil
    /// The turn's estimated cost so far (the request's estimate, then each read's added price).
    var spentUSD: Double = 0
    private(set) var stoppedAtCard = false
    #if DEBUG
    /// Every entry any search this turn could list (the self-test's check that a Private entry never is).
    var debugListedAll = Set<String>()
    /// Part E — every entry whose catalog card a search this turn scored (the check that a Private card never is).
    var debugCardScored = Set<String>()
    #endif

    // MARK: ★ s68 (T's check, step 13) — what Private kept out of the selection, for the line under the answer
    /// The chat this turn belongs to (kept as an id: the line is recorded on its question even if the session goes).
    private let chatID: UUID?
    /// The question this turn answers (set by `ChatSession.sendClaudeChat` once the message exists).
    private(set) var questionID: UUID? = nil
    /// Private entries the first pass would have sent (`LibrarianState.claudeFirstPassPrivateShadow`), recorded once the
    /// question exists.
    var pendingUnsent: [String] = []
    /// Every Private entry recorded for this turn's line (the first pass's and each search's).
    private(set) var unsent: [String] = []
    /// Called once the question's message exists: its id, and the first pass's Private entries go on its record.
    func begin(question: UUID) {
        questionID = question
        noteUnsent(pendingUnsent)
    }
    private func noteUnsent(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids where !unsent.contains(id) { unsent.append(id) }
        guard let chatID, let questionID else { return }
        ChatReading.shared.noteUnsentPrivate(chat: chatID, question: questionID, entries: ids)
    }
    /// ★ s68 (step 13) — the search again with the Private entries showing, on the phone only: which of them it would have
    /// listed in the ten (`passages` / `cards`: the real search's, over the entries the cloud may see). Returns ids only;
    /// nothing of it changes what Claude is sent or told. The words-only search away from the app is compared the same way.
    private func privateListedShadow(query q: String, scope: CanvasScope, background: Bool, qvec: [Float],
                                     passages: [BlockMatch], cards: [CardMatch], keep: (Node) -> Bool) async -> [String] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PrivateUnsentShadowOff") { return [] }   // self-test control: the code before s68 step 13
        #endif
        let priv = store.privateNodes(in: scope).filter(keep)
        guard !priv.isEmpty else { return [] }
        let privIDs = Set(priv.map(\.id))
        let ranked: [String]
        if background {
            let words = Set(CloudBoundary.words(q).filter { $0.count > 2 })
            ranked = (store.nodes(in: scope).filter { !store.isHidden($0) && CloudBoundary.admit($0) && keep($0) } + priv).map { n -> (String, Int) in
                (n.id, words.intersection(Set(CloudBoundary.words(n.title + " " + Self.gist(n)))).count)
            }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
        } else {
            let shadow = await store.privateShadowMatches(vector: qvec, ids: Array(privIDs))
            let pool = CorpusStore.diversifyByNode((passages + shadow.passages).sorted { $0.score > $1.score },
                                                   perNode: CorpusStore.maxBlocksPerNode, limit: 30)
            let byID = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            ranked = Self.merged(passages: pool, cards: cards + shadow.cards, bar: Self.bar).map(\.id)
                .filter { id in byID[id].map { privIDs.contains(id) || (CloudBoundary.admit($0) && !store.isHidden($0) && keep($0)) } ?? false }
        }
        return Array(ranked.prefix(10)).filter(privIDs.contains)
    }

    /// Part E — the card's text, as the result line shows it and the card was embedded from (`CorpusStore.gist(for:)`).
    static func gist(_ n: Node) -> String { n.substrateSummary?.isEmpty == false ? n.substrateSummary! : n.summary }

    /// Part E — the bars for one ranking over passages and cards. An entry's score is its best passage when that clears
    /// `passage`, or its card when that clears `card`, whichever is higher (a card score plus `cardOffset`, so the two
    /// scales sit together). `cardCap`: at most this many entries found by their card alone go into the ranking.
    struct Bar: Equatable { var passage: Float; var card: Float; var cardOffset: Float; var cardCap: Int }
    /// MEASURED, not guessed (s68, `-ClaudeSearchBarBench scripts/librarian/partE/cases.json` on the Sample Library, 22
    /// searches of the kind Claude writes, graded by `grade.py`): the right entries were in the ten for 14 of 22 searches
    /// with passages alone, 20 of 22 with cards at any bar from 0.45 to 0.57; above 0.57 the thinnest genuine card hit
    /// ("rising water dream" → its card at 0.576) drops out. 0.55 keeps that margin; plainly unrelated entries in the ten
    /// 45 → 43 (cards push loose passage matches out). Offset 0: the two scales already sit together (card hits 0.55–0.90,
    /// passages 0.54–0.83). Cap 3: never binds here at 0.55, but at 0.50 and below cards flood (unrelated 51 at cap 3, 58
    /// uncapped), and card cosines differ between libraries (AA1: anisotropic), so at most 3 of the ten come by card alone.
    static let bar = Bar(passage: CorpusStore.minRelevanceScore * 0.9, card: 0.55, cardOffset: 0, cardCap: 3)
    /// The bar before Part E (passages only): the bench's "before" column.
    static let passagesOnly = Bar(passage: CorpusStore.minRelevanceScore * 0.9, card: 2, cardOffset: 0, cardCap: 0)

    /// Part E — passages and cards merged into one ranking, best first. Each entry once; `card` says it got in by its card
    /// alone (no passage over the bar).
    static func merged(passages: [BlockMatch], cards: [CardMatch], bar: Bar) -> [(id: String, score: Float, card: Bool)] {
        var best: [String: (score: Float, card: Bool)] = [:]
        for m in passages where m.score >= bar.passage {
            if (best[m.nodeID]?.score ?? -1) < m.score { best[m.nodeID] = (m.score, false) }
        }
        for c in cards where c.score >= bar.card {
            let s = c.score + bar.cardOffset
            if let b = best[c.nodeID] { if s > b.score { best[c.nodeID] = (s, b.card) } }
            else { best[c.nodeID] = (s, true) }
        }
        var cardOnly = 0
        return best.sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }
            .compactMap { id, v in
                if v.card { guard cardOnly < bar.cardCap else { return nil }; cardOnly += 1 }
                return (id, v.score, v.card)
            }
    }

    init(store: CorpusStore, state: LibrarianState, chat: ChatSession, on: Bool) {
        self.store = store; self.state = state; self.chat = chat; self.on = on; self.chatID = chat.id
    }

    static let offText = "Library access is off for this chat. Tell them it's off and that they can turn it on with the library switch beside the question field; don't promise to look."
    static let searchedRow = "Searched your library"
    static let readRow = "Read an entry"
    static let offRow = "Didn't look in your library: access is off for this chat"

    func searchLibrary(input: [String: Any], firstFree: Int, background: Bool) async -> ClaudeLibraryResult {
        let q = ((input["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard on else {
            reachedWhileOff = true
            return .init(text: Self.offText, isError: true, activity: .init(icon: "books.vertical", label: Self.offRow, detail: q, links: []))
        }
        guard !q.isEmpty else { return .init(text: "Give a few words to search for.", isError: true) }
        let from = (input["from"] as? String).flatMap(Self.day), to = (input["to"] as? String).flatMap(Self.day)
        let scope = state?.selectedScope ?? .corpus
        var shadowIn: (qvec: [Float], passages: [BlockMatch], cards: [CardMatch]) = ([], [], [])   // s68 step 13
        let ids: [String] = await CloudBoundary.$building.withValue(true) {
            var out: [String] = []
            if background {
                // Away from the app: words only (no model work while iOS gives the copy a few seconds). Part E — the words
                // are the title and the catalog card's gist (the card's text: `substrateSummary ?? summary`); a Private
                // entry is filtered out before anything of it is read.
                let words = Set(CloudBoundary.words(q).filter { $0.count > 2 })
                let scored = store.nodes(in: scope).filter { !store.isHidden($0) && CloudBoundary.admit($0) }.map { n -> (String, Int) in
                    let w = Set(CloudBoundary.words(n.title + " " + Self.gist(n)))
                    return (n.id, words.intersection(w).count)
                }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
                out = scored.map(\.0)
                #if DEBUG
                debugCardScored.formUnion(store.nodes(in: scope).filter { !store.isHidden($0) && CloudBoundary.admit($0) }.map(\.id))
                #endif
            } else {
                // Part E — passages OR the catalog card: one ranking over both (`merged`).
                let qvec = await CardEmbeddingService.shared.embed(q) ?? []
                let passages = await store.askMatches(query: q, scope: scope, topK: 30, queryVector: qvec)
                let cards = await store.cloudCardMatches(vector: qvec, scope: scope)
                #if DEBUG
                debugCardScored.formUnion(cards.map(\.nodeID))
                #endif
                out = Self.merged(passages: passages, cards: cards, bar: Self.bar).map(\.id)
                shadowIn = (qvec, passages, cards)
            }
            return out.filter { id in
                guard let n = store.nodes.first(where: { $0.id == id }), CloudBoundary.admit(n), !store.isHidden(n) else { return false }
                let d = Calendar.current.startOfDay(for: n.createdAt)
                if let from, d < from { return false }
                if let to, d > to { return false }
                return true
            }
        }
        let top = Array(ids.prefix(10))
        #if DEBUG
        debugListedAll.formUnion(ids)
        #endif
        // ★ s68 (T's check, step 13) — a Private entry this search would have listed is recorded for the line under the
        // answer (on this phone). Claude's result below is built from `top` alone, as before.
        noteUnsent(await privateListedShadow(query: q, scope: scope, background: background, qvec: shadowIn.qvec,
                                             passages: shadowIn.passages, cards: shadowIn.cards, keep: { n in
            let d = Calendar.current.startOfDay(for: n.createdAt)
            if let from, d < from { return false }
            if let to, d > to { return false }
            return true
        }))
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US"); df.dateFormat = "d MMM yyyy"
        var lines: [String] = []
        var next = max(firstFree, highestNumber + 1)
        for id in top {
            guard let n = store.nodes.first(where: { $0.id == id }) else { continue }
            // Review fix 10 — the chat-wide number: the one the chat gave it, or the one this turn did, or a new one.
            let k: Int
            if let h = held[id] ?? numbered[id] { k = h } else { k = next; next += 1; highestNumber = max(highestNumber, k) }
            numbered[id] = k
            listed[k] = id
            let gist = Self.gist(n).prefix(200)
            lines.append("\(k). \(n.title.isEmpty ? "Untitled" : n.title) · \(df.string(from: n.createdAt))" + (gist.isEmpty ? "" : " · \(gist)")
                         + (held[id] != nil ? " · already in this chat" : ""))
        }
        let text = lines.isEmpty ? "No entries match \"\(q)\"." : "Entries matching \"\(q)\" (read one whole with read_entry and its number):\n" + lines.joined(separator: "\n")
        return .init(text: text, activity: .init(icon: "books.vertical", label: lines.isEmpty ? Self.searchedRow + " — nothing matched" : Self.searchedRow,
                                                 detail: q, links: []))
    }

    func readEntry(input: [String: Any], background: Bool) async -> ClaudeLibraryResult {
        guard on else {
            reachedWhileOff = true
            return .init(text: Self.offText, isError: true, activity: .init(icon: "doc.text", label: Self.offRow, detail: nil, links: []))
        }
        let k = (input["number"] as? Int) ?? Int((input["number"] as? String) ?? "") ?? -1
        // Review fix 10 — n is the chat-wide number the search listed it under (or one the chat already holds).
        guard let id = listed[k] ?? held.first(where: { $0.value == k })?.key else {
            return .init(text: "No entry has number \(k) in this chat's search results. Search first, then read by its number.", isError: true)
        }
        let read: (Node, String)? = await CloudBoundary.$building.withValue(true) {
            guard let n = store.nodes.first(where: { $0.id == id }), CloudBoundary.admit(n), !store.isHidden(n) else { return nil }
            return (n, await store.readInFullText(nodeID: id))
        }
        guard let (node, text) = read, !text.isEmpty else { return .init(text: "That entry can't be read.", isError: true) }
        // The card part-way through an answer: this read would take the turn over the line.
        if case .anthropic(let model) = ModelRouter.active, let p = ClaudePrices.price(for: model) {
            let cost = Double(text.count) / CostEstimate.charsPerToken * p.input * ClaudePrices.cacheWriteFactor / 1_000_000
            // Under "Always show me the card" too, a card part-way through an answer appears only over the line.
            if spentUSD + cost > ClaudeHand.costLine {
                if background || askCard == nil {
                    if background { return .init(text: "Not read for this question (it would go over the user's cost line). Answer with what you have.", isError: true) }
                } else if let ask = askCard {
                    switch await ask(node.title, cost) {
                    case .send: break
                    case .cancel:
                        stoppedAtCard = true
                        return .init(text: "The user stopped this answer.", isError: true)
                    default:
                        return .init(text: "Not read for this question. Answer with what you have.", isError: true)
                    }
                }
            }
            spentUSD += cost
        }
        let n = held[id] ?? numbered[id] ?? k
        numbered[id] = n
        let c = LibrarianState.NumberedCandidate(number: n, payload: .entry(.init(nodeID: id, title: node.title, text: text, score: 1, partial: false)), origin: .new)
        let block = LibrarianState.claudeReadBlock(c, store: store)
        // s68 (T's check, step 5 item 3) — read whole for this answer: its source row says "read in full", as AirPad's reads do.
        let chip = ChatSession.Message.Citation(index: n, nodeID: id, title: node.title,
                                                snippet: "read in full · " + String(MarkdownPlain.label(text).prefix(140)))
        return .init(text: "ENTRIES READ IN FULL:\n" + block, citations: [chip], reads: [CloudReadEntry(nodeID: id, title: node.title)],
                     activity: .init(icon: "doc.text", label: Self.readRow, detail: node.title, links: []))
    }

    static func day(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s).map { Calendar.current.startOfDay(for: $0) }
    }
}

extension LibrarianState {
    /// One entry read whole, as a Claude packet shows it (`[n] Title · ownership · date — read in full` + its text).
    static func claudeReadBlock(_ c: NumberedCandidate, store: CorpusStore) -> String {
        guard case .entry(let e) = c.payload else { return "" }
        return entryReadHeader(for: c, store: store) + "\n" + stripFootnotes(e.text)
    }
}
