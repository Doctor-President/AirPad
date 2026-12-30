import CryptoKit
import UniformTypeIdentifiers
import Foundation
import NaturalLanguage
import Observation
import Speech
import UIKit
import os

// BUG 17 instrumentation (TEMPORARY — remove once diagnosed). Hybrid authorship
// not firing (no FM summary on user-authored nodes; suggested tags gone). Logs
// the five stages of enrichment — SCHEDULED · GATE · FM-RAN · FM-RETURNED ·
// WRITE — so a single node-save run says which stage fails and why. Capture:
// `log stream --predicate 'subsystem == "com.doctorpresident.airpad" && category == "bug17"'`.
private let bug17Log = Logger(subsystem: "com.doctorpresident.airpad", category: "bug17")

// BUG 16 (card-view first-scroll stutter) — log the CatalogBackfill window in
// the SAME `bug16` stream as VerticalScrollView's scroll-phase timestamps, so
// the stutter can be lined up against the backfill run directly. TEMPORARY.
private let bug16Log = Logger(subsystem: "com.doctorpresident.airpad", category: "bug16")

// Brief V — one line per launch naming the resolved storage root, node count, and
// sample marker, so "why is the corpus empty" is answerable from the log in one
// read (it would have shown `root=scratch` immediately). Release + DEBUG. Capture:
// `log stream --predicate 'subsystem == "com.doctorpresident.airpad" && category == "storage"'`.
private let storageLog = Logger(subsystem: "com.doctorpresident.airpad", category: "storage")

// MARK: - Seeded RNG (SB126 Stage 1)

/// Deterministic 64-bit RNG used for the random tier of neighborhood member
/// sampling. SplitMix64 seeded by an FNV-1a hash of the neighborhood ID, so
/// the same neighborhood draws the same 3 random members run-to-run unless
/// the trigger rule fires and re-samples.
fileprivate struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) {
        self.state = seed == 0 ? 0xDEADBEEFCAFEBABE : seed
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z &>> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z &>> 27)) &* 0x94D049BB133111EB
        return z ^ (z &>> 31)
    }
}

fileprivate func stableSeed(_ s: String) -> UInt64 {
    var h: UInt64 = 0xCBF29CE484222325
    for byte in s.utf8 {
        h ^= UInt64(byte)
        h = h &* 0x100000001B3
    }
    return h
}

// MARK: - Reprocess progress

/// Surface state for `reprocessUntaggedNodes`. SettingsView observes the
/// `reprocessing` property on CorpusStore to show progress and final counts.
struct ReprocessingState: Equatable {
    var total: Int
    var current: Int
    var tagged: Int
    var failed: Int
    var done: Bool
}

// MARK: - Backfill progress (SB137 Stage A — content embedding precondition)

/// Surface state for `backfillContentEmbeddings`. SettingsView observes the
/// `backfillingEmbeddings` property on CorpusStore to show progress + final counts.
struct BackfillEmbeddingState: Equatable {
    var total: Int
    var current: Int
    var populated: Int
    var skippedNoContent: Int
    var done: Bool
}

// MARK: - SB139 Stage 1 — substrate backfill progress

/// Surface state for `backfillSubstrate`. The dev inspect view observes this
/// to show batch progress and per-outcome counts. `pending` tracks how many
/// substrate-eligible nodes remain after the current batch finishes.
struct SubstrateBackfillState: Equatable {
    var batchTotal: Int
    var current: Int
    var succeeded: Int
    var guardrailRefused: Int
    var thinContent: Int
    /// FM `processSubstrate` call failed for a non-guardrail reason (decode
    /// error, transient FM unavailability, etc.). Content embedding may still
    /// have landed; summary/folksonomy are nil.
    var fmError: Int
    /// `NLContextualEmbedding` failed to load — no vectors at all on the node.
    var embedderError: Int
    var pendingAfter: Int
    var done: Bool
    var lastRunAt: Date?
}

// MARK: - Block embedding backfill progress (C5)

/// Surface state for `backfillBlockEmbeddings`. The dev substrate inspect view
/// observes the `backfillingBlocks` property to show progress + per-outcome
/// counts. `rebuilt` is the number of nodes whose sidecar was (re)written;
/// `skippedEmbedder` counts nodes where `SubstrateService.ensureLoaded` failed
/// and the rebuild bailed before chunking.
struct BackfillBlockEmbeddingState: Equatable {
    var total: Int
    var current: Int
    var rebuilt: Int
    var skippedEmbedder: Int
    var done: Bool
}

/// Central state store for the AirPad corpus.
/// @MainActor ensures all mutations happen on the main thread, keeping SwiftUI observation correct.
@Observable
@MainActor
final class CorpusStore {

    var nodes: [Node] = []
    /// Mac batch B1 — entries whose newest version iCloud is still downloading: shown "Catching up…", edits held.
    var catchingUp: Set<String> = []
    /// F3 — entries with a catch-up loop running (one per entry).
    @ObservationIgnored var followingUntilCurrent: Set<String> = []
    /// Mac batch B1f — per entry, the newest version-history record not yet seen ("Also edited on your Mac · Restore").
    var versionNotes: [String: EntryVersion] = [:]
    @ObservationIgnored var inFlightSaves: [String: Int] = [:]
    /// The stamp of this device's last write per entry — also for one written before it joined `nodes` (a capture
    /// saves, then inserts), so its echo from disk isn't mistaken for another device's change.
    @ObservationIgnored var lastWrittenRevision: [String: EntryRevision] = [:]
    @ObservationIgnored var pendingFlushers: [String: [UUID: () async -> Void]] = [:]
    @ObservationIgnored var syncObserver: NSObjectProtocol?
    var tags: [Tag] = []
    /// Dashboard Stage 3 — persisted user collections (id + name only). The
    /// virtual Corpus and Journal rows are NOT stored here; the dashboard
    /// prepends them as derived rows at render time. Seeded with Field Notes /
    /// Reading / Studio on first launch (when `collections.json` is absent);
    /// after that the array reflects whatever the user has, including an empty
    /// list if they delete them all in a later stage.
    var collections: [NodeCollection] = []
    /// Mac batch E6 — colours the user chose, by collection id (the Journal under `NodeCollection.journalID`); a missing
    /// id = "Automatic". Its own library file (`CollectionColors`), so older builds never drop it.
    var collectionColors: [String: String] = [:]

    /// Stage 5.1 (atomic fields) — corpus-level field definitions loaded from
    /// the single `field_definitions.json`. Nodes reference these by stable ID
    /// (`FieldValue.definitionID`); the render path resolves through
    /// `fieldDefinition(id:)`. Empty on first launch (absent file) with nothing
    /// seeded — a corpus with no field definitions is the normal starting
    /// state, not an error.
    var fieldDefinitions: [FieldDefinition] = []

    /// Dashboard Stage 4 — id of the collection the user most recently
    /// captured into or scoped into. Drives the QuikCapture pill's initial
    /// selection when reopened from the Dashboard "+". Persisted to
    /// UserDefaults (per-device UI affordance, not synced — `iCloudDriveService`
    /// is reserved for sync-worthy state).
    var lastUsedCollectionID: String? = CorpusStore.loadLastUsedCollectionID() {
        didSet { Self.saveLastUsedCollectionID(lastUsedCollectionID) }
    }

    /// Dashboard Stage 4 — per-collection last-interaction timestamps that
    /// drive the QuikCapture pill rail's recency order. Updated whenever the
    /// user enters a collection's `CollectionView` or captures into one.
    /// Persisted next to `lastUsedCollectionID` in UserDefaults so the two stay
    /// consistent across launches; intentionally NOT in `collections.json` so
    /// every pill tap doesn't rewrite that file.
    var collectionLastUsedAt: [String: Date] = CorpusStore.loadCollectionLastUsedAt() {
        didSet { Self.saveCollectionLastUsedAt(collectionLastUsedAt) }
    }

    /// Per-tag last-user-touch timestamps that drive the capture overlay's
    /// `TagPillRail` recency order. Keyed by tag name (the same identity the
    /// tag vocabulary uses on `Node.tags`). Bumped on `.user`-sourced
    /// `applyTags` and on `addTag(_:toNodes:)`; `.model`-sourced applies are
    /// intentionally NOT bumped — the rail surfaces what the user reaches
    /// for, not what AI inferred. Mirrors the `collectionLastUsedAt`
    /// persistence model: UserDefaults via `didSet`, not in `tags.json`, so
    /// every pill tap doesn't rewrite that file.
    var tagLastUsedAt: [String: Date] = CorpusStore.loadTagLastUsedAt() {
        didSet { Self.saveTagLastUsedAt(tagLastUsedAt) }
    }
    var canvasLayout: CanvasLayout = CanvasLayout(version: 1, updatedAt: Date(), positions: [:])
    /// live-17 (2c) — true once the launch `load()` has assigned the layout from disk. Until then a capture's position
    /// lives in memory only and the load merges + persists it: saving earlier would write a layout holding just that
    /// capture over every saved position (the cold-launch race).
    private var canvasLayoutLoaded = false

    /// Persisted CARD-basis geography for the tag-anchored Map, so a relaunch
    /// RESTORES the last layout verbatim instead of re-deriving + animating it
    /// (the map-relayout regression). Loaded at launch; written by the canvas on
    /// every deliberate card-basis formation. See `TerritoryLayoutSnapshot`.
    ///
    /// Brief Z Z2 — keyed PER SCOPE (`CanvasScope.key`: `_corpus` = the user room,
    /// `_sample` = the sample canvas, a collection id for a collection canvas), so
    /// the user map and the sample map restore INDEPENDENTLY: switching rooms
    /// restores each from its own snapshot (never re-forms), and a capture in the
    /// user room can't re-form the sample map (different key). The pre-Z2 single
    /// snapshot migrates in as `_corpus`.
    var territoryLayouts: [String: TerritoryLayoutSnapshot] = [:]

    /// Sample-map FREEZE — scope keys whose territory layout is a BAKED snapshot that must be restored
    /// verbatim on every form trigger (never re-formed), as long as the corpus still matches its signature.
    /// Seeded from the baked sample snapshot (and `-RestoreLayout` in DEBUG). Once the user changes the
    /// corpus, the signature stops matching and normal forming resumes — the freeze releases itself.
    var frozenTerritoryScopes: Set<String> = []

    /// The snapshot for `scope` (nil ⇒ form fresh). Read by the canvas restore gate.
    func territoryLayout(for scope: CanvasScope) -> TerritoryLayoutSnapshot? {
        territoryLayouts[scope.key]
    }

    /// Brief Z Z2 — slot claims are GLOBAL: a territory keeps its palette slot in
    /// both rooms. The union across every scope's snapshot (later scopes win on a
    /// key clash, which is irrelevant since a territory's slot is stable for life).
    var allTerritorySlotClaims: [String: Int] {
        territoryLayouts.values.reduce(into: [:]) { acc, snap in
            for (k, v) in snap.territorySlot { acc[k] = v }
        }
    }

    /// Node radii from latest layout computation (not persisted; recomputed on each layout pass)
    var nodeRadii: [String: CGFloat] = [:]

    /// Cached Über-node clusters (Tier 1: tag-only). Regenerates on invalidation.
    var uberNodeCache: UberNodeCache? = nil

    /// Cached neighborhoods (Louvain communities over tag co-occurrence). Regenerates on invalidation.
    var neighborhoodCache: NeighborhoodCache? = nil

    /// Persistent corpus index (neighborhood registry, tag layer, summary).
    /// Loaded from disk at startup; updated and re-saved whenever neighborhoods refresh.
    var corpusIndex: CorpusIndex = CorpusIndex.empty()

    /// Reference to CanvasState for drill-down filtering.
    var canvasState: CanvasState? = nil

    /// True when iCloud is unavailable and the app is writing to local storage instead.
    var iCloudUnavailable = false

    /// 1.0r S0 — the library holds a file saved by a NEWER AirPad: nothing is written this run
    /// (`LibraryFormatGuard`). Drives the read-only banner; capture is refused with the same message.
    var libraryIsNewerFormat = false
    /// Set when something was refused because the library is newer (a capture, a save) — shows the message.
    var newerFormatNotice = false

    /// Mirrors the guard's state into the store and, for a refused action, raises the notice.
    func noteNewerFormat(refused: Bool) {
        libraryIsNewerFormat = LibraryFormatGuard.isReadOnly
        if refused && libraryIsNewerFormat { newerFormatNotice = true }
    }

    /// A new entry in a newer library is refused. A capture can start before the load has read the entries
    /// (Quick Capture from the widget/Control at cold launch), so check their versions first (once, versions only).
    private func newerFormatRefusesCapture() async -> Bool {
        if !libraryLoaded { await service.scanForNewerEntries() }
        guard LibraryFormatGuard.isReadOnly else { return false }
        noteNewerFormat(refused: true)
        return true
    }

    /// Set when AI processing suggests tags not yet in the vocabulary.
    /// CanvasView observes this and presents TagCreationSheet.
    var pendingTagSuggestions: TagSuggestionContext? = nil

    /// Non-nil while `reprocessUntaggedNodes` is running or has just finished.
    /// SettingsView observes this to surface progress + final counts inline.
    var reprocessing: ReprocessingState? = nil

    /// Non-nil while `backfillContentEmbeddings` is running or has just finished.
    /// SettingsView observes this to surface progress + final counts inline.
    var backfillingEmbeddings: BackfillEmbeddingState? = nil

    /// SB139 Stage 1 — non-nil while substrate backfill is running or just
    /// finished. The dev substrate inspect view observes this for progress.
    var substrateBackfill: SubstrateBackfillState? = nil

    /// Block embedding C5 — non-nil while `backfillBlockEmbeddings` is running
    /// or just finished. Same observation pattern as `substrateBackfill`.
    var backfillingBlocks: BackfillBlockEmbeddingState? = nil

    /// True while any of the long-running model operations are in flight.
    /// Drives the C4 ModelProcessingIndicator in the canvas chrome — ORs the
    /// three observable signals that take multiple seconds and matter to the
    /// user. Per-call AI requests and neighborhood/cluster refreshes are NOT
    /// included (they're too short-lived to be useful visual cues).
    var isAnyModelProcessing: Bool {
        let substrateActive   = substrateBackfill.map { !$0.done } ?? false
        let embeddingActive   = backfillingEmbeddings.map { !$0.done } ?? false
        let reprocessingActive = reprocessing.map { !$0.done } ?? false
        return substrateActive || embeddingActive || reprocessingActive
    }

    /// Per-scope filter + view mode storage. Each canvas surface (corpus +
    /// every collection canvas) has its own persisted state. Backed by a
    /// JSON dict in UserDefaults (`FilterStates.load/save`). Mutated only
    /// via `setFilterState(_:for:)` so persistence stays in lockstep.
    private var filterStates: [String: FilterState] = FilterStates.load()

    /// Active filter + view mode for the corpus scope. Existing call sites
    /// that read or write `store.filterState` continue to target the corpus
    /// scope — chrome rewrites (Phase C) plumb explicit `CanvasScope`
    /// bindings where per-scope state matters.
    var filterState: FilterState {
        get { filterState(for: .corpus) }
        set { setFilterState(newValue, for: .corpus) }
    }

    /// Per-scope getter. Returns a default `FilterState()` for scopes that
    /// haven't been touched yet — first read of a collection canvas inherits
    /// the type's defaults (graph view, recency sort, no filters).
    ///
    /// Normalizes any persisted `.thematic` sort back to `.recency` — the
    /// `.thematic` case is retained in the enum for Codable safety (so old
    /// saved states still decode), but the UI no longer surfaces it as of
    /// 2026-06. Coalescing on read means a user who last used Thematic
    /// lands on Recency the next time the canvas opens, instead of a
    /// now-hidden sort order.
    func filterState(for scope: CanvasScope) -> FilterState {
        var state = filterStates[scope.key] ?? FilterState()
        if state.sortOrder == .thematic {
            state.sortOrder = .recency
        }
        return state
    }

    func setFilterState(_ state: FilterState, for scope: CanvasScope) {
        filterStates[scope.key] = state
        FilterStates.save(filterStates)
    }

    /// Thread suggestions waiting to be shown to the user (one at a time in UI).
    var pendingThreads: [ThreadSuggestion] = []

    /// Number of NodeDetailViews currently on screen. Stacked details
    /// (search-result tap from inside a detail) push this to 2; a single
    /// detail is 1; no detail is 0. Writers: each NavigationStack host
    /// (CanvasView, VerticalScrollView, RecentsView, DashboardView) asserts
    /// `detailViewDepth = path.count` on every `path.count` change and
    /// on its own `.onAppear`. `path` is the authoritative depth signal:
    /// it commits at push/pop and can't drift, unlike the prior
    /// `onAppear/onDisappear` pair which fired inconsistently across
    /// stacked NavigationStack transitions.
    var detailViewDepth: Int = 0

    /// True while any NodeDetailView is on screen. Readers (CanvasChrome
    /// toolbar gate, VerticalScrollView fade, etc.) stay correct — only goes
    /// false when the last detail closes (depth → 0).
    var isInDetailView: Bool { detailViewDepth > 0 }

    /// Set by `appendEmptyTextItem` so the corresponding `TextEntryBody` can
    /// pull focus on its first render — that's how the in-node "+" → Text
    /// path lands the user directly in the editor (inline append pattern)
    /// instead of routing through `TextCaptureSheet`. Cleared by the body
    /// once consumed. Single-shot: only one entry can be pending at a time
    /// because the "+" menu can only fire one entry creation per tap.
    var pendingAutoFocusItemID: String? = nil
    /// Arc B — the text item "Extract as text" just created: its card highlights briefly, then this clears.
    var recentlyExtractedItemID: String? = nil
    /// Arc B — a Voice transcript being typed (Voice item id → text), not yet committed. The "…" actions commit it
    /// first (`commitTranscriptDraft`), so what they copy or restore is what the person sees on screen.
    var transcriptDrafts: [String: String] = [:]

    /// Non-nil while a batch import is in progress. ContentView shows a progress banner.
    var importBatchProgress: (current: Int, total: Int)? = nil

    /// Incremented when a batch import finishes. CanvasView observes this to force a full resync
    /// with correct layout positions — belt-and-suspenders on top of onChange(of: nodes).
    var canvasNeedsSync = UUID()

    /// Bumped by `runCorpusAnalysis` (Analyze button / idle fallback). CanvasView
    /// observes this to DELIBERATELY re-form territories — the only reactive path
    /// allowed to re-territorialize. Capture/cancel (the plain `nodes` observer)
    /// reuse the frozen formation; territory identity is a corpus-clock event.
    var territoryFormationRequest = UUID()

    /// ★ A node's CARD-GIST VECTOR was just ADMITTED to the map's warm cache. The map places a new
    /// node the instant it is created — which is BEFORE any content exists, let alone an embedding —
    /// so `driftPlacement` runs with `no-vector` and the node keeps a content-free position
    /// permanently (there is no second drift: `addedID` is non-nil exactly once). This carries the
    /// node ID so the canvas can place it AGAIN, now that it has meaning.
    ///
    /// ★★ It fires at CARD ADMISSION (`embedCardIfNeeded`), not at the substrate write. The card
    /// vector — what the map's `languageVector` reads — is built ~500ms AFTER the substrate lands, so
    /// a re-drift wired to the substrate write asked the cache before the card existed and always
    /// logged `no-vector`. Node creation stays early on purpose (autosave, crash recovery, sync);
    /// only the PLACEMENT moves.
    var cardVectorAdmitted: String?

    /// Blocks that failed the quality gate during batch import.
    /// Never silently discarded — user reviews from Settings.
    var reviewQueue: [RejectedBlock] = [] {
        didSet { saveReviewQueue() }
    }

    /// Reference to QuarantineStore for syncing quarantined entries.
    var quarantineStore: QuarantineStore?

    /// SB139 Stage 2 — session-only set of dismissed pair keys (pair key from
    /// `SubstrateThreadService.pairKey`). Cleared on app relaunch so the
    /// candidate stays in the pool per the brief's "one-time dismissal,
    /// candidate may surface again later" rule. Not persisted.
    private var dismissedThreadPairKeys: Set<String> = []

    /// Debounced cluster refresh task (Task 3)
    private var clusterRefreshTask: Task<Void, Never>?

    /// Debounced deferred corpus-intelligence task (neighborhood naming + summary).
    /// Runs off the launch/commit path so the open stays cool; cancelled & coalesced
    /// when refreshNeighborhoods fires again before it has run.
    private var deferredIntelligenceTask: Task<Void, Never>?

    /// Foreground-idle fallback for corpus analysis (decisions.md 2026-07-06).
    /// Armed/re-armed on capture; fires runCorpusAnalysis(.idle) after a window
    /// of no further mutation so a user who never taps Analyze still gets a pass.
    /// In-process Task.sleep only advances while foregrounded → foreground-idle.
    private var idleAnalysisTask: Task<Void, Never>?
    private let idleAnalysisWindow: Duration = .seconds(120)

    /// Debounced per-node automatic-enrichment tasks (title/summary from the
    /// note's own content). Keyed by nodeID; re-arming cancels the prior task so
    /// rapid text commits coalesce. Debouncing + re-reading the node fresh at
    /// fire time makes enrichment immune to the commit-timing race that made it
    /// fire against a not-yet-committed body on the heavier Map surface (voice/
    /// Card worked, Map didn't) — decisions.md 2026-07-06.
    private var enrichmentTasks: [String: Task<Void, Never>] = [:]

    /// Brief CD3 (BP2) — trigger tightening. The eager compose pass fires on a typing PAUSE (a
    /// content-change settles) or a piece landing, but never more often than `minEagerInterval`:
    /// `lastEagerFireAt` stamps each fire, and a pass that would land too soon DEFERS to the earliest
    /// allowed moment (re-reading + re-gating then), so a flurry of edits yields ONE pass, not many.
    /// Target 1–3 eager passes per typical capture (BP0 measured 7 for a long note).
    static let eagerTypingPause: TimeInterval = 2.0   // the "settle" window (was 500 ms — fired on every micro-pause)
    static let minEagerInterval: TimeInterval = 9.0   // floor between eager fires (BP2 "~8–10 s")
    /// live-11 (2) — one editor change that adds more than this many characters is a PASTE: a piece landing, not typing.
    /// It commits at once and the eager pass skips the typing-pause (the floor above still applies), so the ghost follows
    /// the paste instead of waiting ~3 s for a pause that already happened.
    static let pieceLandingChars = 200
    private var lastEagerFireAt: [String: Date] = [:]

    /// Brief BP3 — node IDs whose Done ran while the content wasn't ready yet (a link whose OG
    /// hadn't landed → `.noContent`). `applyOGFetch` consumes this when the OG arrives and authors
    /// ONCE from the whole entry. A precise "deferred Done intent" marker, distinct from
    /// `needsAIProcessing` (which the eager compose pass also clears, so it can't mean "Done ran").
    private var pendingLinkAuthor: Set<String> = []

    /// Brief CG — thin-content floor for SUMMARY authoring (chars of meaningful content). Below it,
    /// naming authors the title only and leaves the summary empty rather than inventing one from a
    /// title-length input (T: a 16-char link title spawned a hallucinated summary). Tunable; 64
    /// separates a title-ONLY link (~16–40 chars → no summary) from a link carrying a real OG
    /// description/readable body (~100+ chars → summary). The title is never gated.
    private static let minSummaryContentChars = 64

    /// ws-card-catalog step 2c — debounced per-node catalog-card refresh+embed
    /// tasks. Keyed by nodeID; re-arming cancels the prior task so rapid edits
    /// coalesce, exactly like `enrichmentTasks` and the block-rebuild enqueue.
    private var cardRefreshTasks: [String: Task<Void, Never>] = [:]

    /// ws-card-catalog step 2c — the one-shot post-launch catalog backfill.
    /// Foreground-idle (`.utility`, spawned off the launch path); the ~2.5s
    /// embedder load happens lazily inside it. Resumable by construction, so a
    /// cancelled/relaunched pass just re-runs the presence/hash/version checks.
    private var catalogBackfillTask: Task<Void, Never>?

    /// Brief R — block-index reconciler (mirror of `catalogBackfillTask`). Ensures
    /// `blocks.json` exists for every text node on a corpus the store never saved
    /// through — the seeded sample being the case that exposed it (corpus-Ask
    /// retrieval was empty because no block index existed). Off the launch path.
    private var blockBackfillTask: Task<Void, Never>?

    /// Wall-clock duration of the last catalog backfill, for the dev readout.
    private(set) var lastCatalogBackfillDuration: TimeInterval? = nil

    /// ws-card-catalog step 3b — wall-clock duration of the last block-embedding
    /// backfill (BGE v2 re-embed), for the dev readout.
    private(set) var lastBlockBackfillDuration: TimeInterval? = nil

    /// Nodes after applying the active corpus-scope filter and sort order.
    /// Brief Z R1 — over the corpus ROOM (user notes when a sample is seeded), so the
    /// canvas/list Corpus view never mixes the sample in.
    var filteredNodes: [Node] {
        applyActiveFilter(to: corpusRoomNodes, scope: .corpus)
    }

    /// Nodes visible on canvas after applying filters and drill-down state.
    /// When drilled into an Über-node, returns only its child nodes.
    var visibleNodes: [Node] {
        applyActiveDrillDown(to: filteredNodes)
    }

    // MARK: - Scope-aware accessors (Canvas Chrome arc, A1)

    /// Raw nodes within `scope`, no filter or sort applied. Brief Z R1 — `.corpus`
    /// returns the corpus ROOM (user notes when a sample is seeded, else all);
    /// `.collection(id)` resolves membership — journal slice when id is
    /// `NodeCollection.journalID`, otherwise nodes whose `collectionIDs` contains id;
    /// `.nodeIDs` is the sample room. Machinery that needs BOTH rooms reads `allNodes`.
    func nodes(in scope: CanvasScope) -> [Node] {
        switch scope {
        case .corpus:
            return corpusRoomNodes
        case .collection(let id) where id == NodeCollection.journalID:
            return hidingPrivate(nodes.filter { $0.journalDate != nil })
        case .collection(let id):
            return hidingPrivate(nodes.filter { $0.collectionIDs.contains(id) })
        case .nodeIDs(let ids):
            return hidingPrivate(nodes.filter { ids.contains($0.id) })
        }
    }

    /// Scope's nodes after applying that scope's `FilterState`.
    func filteredNodes(in scope: CanvasScope) -> [Node] {
        switch scope {
        case .corpus:
            return filteredNodes
        case .collection, .nodeIDs:
            return applyActiveFilter(to: nodes(in: scope), scope: scope)
        }
    }

    /// Scope's nodes after filters and (corpus-only) drill-down. Collection
    /// scopes currently have no drill-down concept, so visible == filtered.
    func visibleNodes(in scope: CanvasScope) -> [Node] {
        switch scope {
        case .corpus:
            return visibleNodes
        case .collection, .nodeIDs:
            return filteredNodes(in: scope)
        }
    }

    // MARK: - Filter / drill-down primitives (shared by corpus + scoped paths)

    private func applyActiveFilter(to source: [Node], scope: CanvasScope) -> [Node] {
        let state = filterState(for: scope)
        var result = source

        if state.itemType != .all {
            result = result.filter { node in
                node.items.contains { item in
                    switch state.itemType {
                    case .all:      return true
                    case .voice:    return item.type == .audio
                    // Stage 4.2 — `.photo` and `.video` filters also match
                    // `.imageVideo` entries that contain at least one item of
                    // the matching media type, so the filter UI keeps working
                    // post-migration (when legacy `.image` / `.video` entries
                    // have been collapsed into `.imageVideo`).
                    case .photo:    return item.type == .image
                        || (item.type == .imageVideo && (item.mediaItems?.contains(where: { $0.mediaType == .image }) ?? false))
                    case .video:    return item.type == .video
                        || (item.type == .imageVideo && (item.mediaItems?.contains(where: { $0.mediaType == .video }) ?? false))
                    case .text:     return item.type == .text
                    case .link:     return item.type == .link
                    case .document: return item.type == .document
                    }
                }
            }
        }

        if let tag = state.tagName {
            result = result.filter { $0.tags.contains(tag) }
        }

        // #9 — collection membership (mirrors the tag predicate exactly:
        // single-select, nil = no filter). In a collection scope this
        // intersects with the scope's own membership, which is harmless.
        if let collectionID = state.collectionID {
            result = result.filter { $0.collectionIDs.contains(collectionID) }
        }

        // #9 — recency window over `createdAt`. Calendar-relative ("same day /
        // week / month as now"), not a rolling N-day window, to match the
        // "Today / This Week / This Month" labels.
        if state.recency != .all {
            let cal = Calendar.current
            let now = Date()
            result = result.filter { node in
                switch state.recency {
                case .all:       return true
                case .today:     return cal.isDateInToday(node.createdAt)
                case .thisWeek:  return cal.isDate(node.createdAt, equalTo: now, toGranularity: .weekOfYear)
                case .thisMonth: return cal.isDate(node.createdAt, equalTo: now, toGranularity: .month)
                }
            }
        }

        switch state.threadStatus {
        case .all:         break
        case .threadsOnly: result = result.filter { !$0.threads.isEmpty || $0.isMeta }
        case .pulledOnly:  result = result.filter { $0.isMeta }
        }

        switch state.sortOrder {
        case .recency:
            result = result.sorted { $0.createdAt > $1.createdAt }
        case .thematic:
            result = result.sorted { ($0.tags.first ?? "zzz") < ($1.tags.first ?? "zzz") }
        case .alphabetical:
            result = result.sorted {
                Self.sortTitle(for: $0)
                    .localizedStandardCompare(Self.sortTitle(for: $1)) == .orderedAscending
            }
        }

        return result
    }

    /// Mirrors the card's `displayTitle` fallback so untitled nodes still
    /// sort sanely: explicit title, then the first item's content, then
    /// "Untitled" so the alphabetical bucket has a stable last group.
    private static func sortTitle(for node: Node) -> String {
        if !node.title.isEmpty { return node.title }
        if let firstText = node.untitledDisplayText { return firstText }   // live-25 (2): plain, never `**`
        return "Untitled"
    }

    private func applyActiveDrillDown(to source: [Node]) -> [Node] {
        guard let drilledClusterID = canvasState?.drilledInto,
              let cluster = uberNodeCache?.clusters.first(where: { $0.id == drilledClusterID }) else {
            return source
        }
        let childIDs = Set(cluster.childNodeIDs)
        return source.filter { childIDs.contains($0.id) }
    }

    /// Brief N §2 — true when the bundled sample library is currently seeded (the
    /// `sample_library.json` marker exists). Drives the Settings "Remove sample
    /// library" row, which is shown only while this is true. Observable UI state.
    var sampleLibraryPresent = false

    /// Brief U — the seeded sample's node + collection ids, read from the manifest
    /// (empty when no sample is present). The Dashboard uses these to SEPARATE the
    /// sample from the user's own corpus: the sample gets its own region while
    /// Activity / Priority / Recents / COLLECTIONS show only the user's material.
    /// No per-node flag, no schema change — the manifest is the whole separator.
    private(set) var sampleNodeIDs: Set<String> = []
    private(set) var sampleCollectionIDs: Set<String> = []

    /// True when `nodeID` belongs to the seeded sample library.
    func isSample(_ nodeID: String) -> Bool { sampleNodeIDs.contains(nodeID) }

    /// Nodes that are the USER's own — the corpus with the sample excluded. When no
    /// sample is seeded this is every node (no allocation cost via the empty-set
    /// fast path). The Dashboard's three lists (Activity / Priority / Recents) and
    /// the Corpus/Journal row counts derive from this, so the sample never mixes in.
    var userNodes: [Node] { hidingPrivate(userNodesIncludingPrivate) }

    /// The user's own entries with the private ones too (the room decision, and machinery that must reach every entry).
    var userNodesIncludingPrivate: [Node] {
        sampleNodeIDs.isEmpty ? nodes : nodes.filter { !sampleNodeIDs.contains($0.id) }
    }

    /// 1.1-C (C3) — every read path that lists, counts, searches or retrieves entries goes through this: private
    /// entries drop out unless "Show private" is unlocked (`PrivateEntries`). Lookups by id (`nodes.first`) don't, so an
    /// open entry never turns into "Entry not found" (NodeDetailView shows a private entry's own placeholder instead).
    func hidingPrivate(_ a: [Node]) -> [Node] {
        privateShowing ? a : a.filter { !$0.isPrivate }
    }
    /// Is this entry hidden right now?
    func isHidden(_ n: Node) -> Bool { n.isPrivate && !privateShowing }
    /// The ids hidden right now (for id-list read paths: embeddings, block retrieval).
    var hiddenNodeIDs: Set<String> {
        privateShowing ? [] : Set(nodes.lazy.filter(\.isPrivate).map(\.id))
    }
    /// Private entries are readable right now: "Show private" is unlocked AND this task isn't building a request for a
    /// cloud model (cloud keys first cut, P1 — `CloudBoundary.building` hides them from every read path for that task,
    /// whatever "Show private" says).
    var privateShowing: Bool { PrivateEntries.shared.revealed && !CloudBoundary.building }

    /// Cloud keys first cut — hands `CloudBoundary` the private entries its send guard looks for (ID, title, file
    /// names, every word of their text). Called once the library has loaded.
    func registerCloudBoundary() {
        CloudBoundary.privateEntries = { [weak self] in
            guard let self else { return [] }
            var out: [CloudBoundary.PrivateMark] = []
            for n in self.nodes where n.isPrivate {
                let text = await self.readInFullText(nodeID: n.id)
                let extra = [n.summary, n.substrateSummary ?? ""] + n.items.flatMap { [$0.content ?? "", $0.transcript ?? "", $0.description ?? "", $0.title ?? "", $0.preview ?? ""] }
                let files = n.items.compactMap { $0.file.map { ($0 as NSString).lastPathComponent } } + [n.coverImageRelativePath.map { ($0 as NSString).lastPathComponent }].compactMap { $0 }
                out.append(.init(id: n.id, title: n.title, fileNames: files, text: ([text] + extra).joined(separator: "\n")))
            }
            return out
        }
        CloudBoundary.privatePictures = { [weak self] in await self?.privatePictureIndex() ?? CloudBoundary.PrivatePictures() }
        CloudBoundary.privateFiles = { [weak self] in await self?.privateFileOwners() ?? [:] }
        CloudBoundary.entryTitle = { [weak self] id in self?.nodes.first(where: { $0.id == id })?.title }   // Part K, on screen only
    }

    /// Librarian rebuild step 6 — the SHA-256 of every file in a Private entry (documents, the legacy file field, and its
    /// pictures), cached per file (`PrivatePictureHashCache`).
    /// ★ Review fix R3-4 — every Private entry's file by its SHA-256, with the entry it belongs to.
    func privateFileOwners() async -> [String: String] {
        var urls: [(url: URL, owner: String)] = []
        for n in nodes where n.isPrivate {
            for item in n.items {
                if let u = await itemFileURL(for: item, nodeID: n.id) { urls.append((u, n.id)) }
                for d in item.documentItems ?? [] {
                    for rel in [d.filePath, "items/" + d.filePath] {
                        if let u = await service.resolveItemPath(nodeID: n.id, relativePath: rel), FileManager.default.fileExists(atPath: u.path) {
                            urls.append((u, n.id)); break
                        }
                    }
                }
            }
            urls += await pictureFileURLs(for: n).map { ($0, n.id) }
        }
        let list = urls
        return await Task.detached(priority: .userInitiated) { PrivatePictureHashCache.shared.index(list).shaOwner }.value
    }

    /// Brief Z R1 — the CORPUS ROOM: what `.corpus` scope reads everywhere (Map,
    /// RELATED, search, threads, Über, the corpus index, Settings counts). The
    /// user's own notes once they have any; on a fresh install (no user notes) the
    /// room IS the sample, so Corpus shows the sample. `.corpus` is now room-aware
    /// AT THE SOURCE (`nodes(in:)` / `filteredNodes` route through this), so a caller
    /// asking for the corpus can't accidentally mix the sample in.
    var corpusRoomNodes: [Node] {
        // 1.1-C — the room is decided on ALL the user's entries, so hiding private ones never flips it to the sample.
        hidingPrivate((sampleLibraryPresent && !userNodesIncludingPrivate.isEmpty) ? userNodesIncludingPrivate : nodes)
    }

    /// Brief Z R1 — the RAW full node set (user + sample), for GLOBAL MACHINERY that
    /// must see both rooms: the card/block reconcilers and share/import de-dup. A
    /// semantic alias for `nodes` so a read that means "both corpora" says so.
    var allNodes: [Node] { nodes }

    /// Brief U — set `sampleLibraryPresent` + the id sets from a manifest (or clear
    /// them when nil). Called wherever the marker state changes (seed / remove /
    /// load). Observable, main-actor.
    private func applySampleManifest(_ manifest: SampleLibrarySeeder.Manifest?) {
        if let manifest {
            sampleLibraryPresent = true
            sampleNodeIDs = Set(manifest.nodeIDs)
            sampleCollectionIDs = Set(manifest.collectionIDs)
        } else {
            sampleLibraryPresent = false
            sampleNodeIDs = []
            sampleCollectionIDs = []
        }
    }

    private let service = iCloudDriveService()
    private let layoutService = LayoutService()

    /// Block embedding C4 — write-through trigger for the per-node block
    /// sidecar. Lazy so it composes with the existing `private let service`
    /// initializer (Swift forbids cross-property defaults). All 16 of this
    /// store's node-save paths funnel through `saveAndEnqueue` below.
    /// `@ObservationIgnored` because `@Observable` generates init accessors
    /// for stored properties and rejects lazy ones — and this service is a
    /// non-observable dependency holder, not UI state.
    @ObservationIgnored
    private lazy var blockEmbedding = BlockEmbeddingService(storage: service)

    /// Node persistence funnel. Replaces every direct
    /// `service.saveNode(...)` call in CorpusStore so the block-embedding
    /// write-through trigger can't be forgotten when future save paths
    /// land. Throws what the storage actor throws — callers keep their
    /// existing do/catch error handling intact.
    private func saveAndEnqueue(_ node: Node, origin: SyncOrigin = .user) async throws {
        var node = node
        if node.syncBase == nil, let own = lastWrittenRevision[node.id] { node.syncBase = own }   // F1 — its last write
        // Mac batch B1 — the write merges with another device's version when the file changed under us; the store
        // then adopts the merged entry (or drops one a background pass found deleted elsewhere).
        inFlightSaves[node.id, default: 0] += 1
        defer { inFlightSaves[node.id] = max(0, (inFlightSaves[node.id] ?? 1) - 1) }
        let outcome: LibraryFormatGuard.WriteOutcome
        do { outcome = try await service.saveNode(node, origin: origin) } catch {
            noteNewerFormat(refused: true)   // 1.0r S0 — refused by the forward-format guard → say so
            throw error
        }
        applySaveOutcome(outcome, sent: node)
        if outcome.skipped { return }
        blockEmbedding.enqueueRebuild(node: node)
        // ws-card-catalog step 2c — card write-through. Debounced per-node so
        // rapid edits coalesce under one refresh+embed, mirroring the block
        // rebuild above. The card sidecar is derived data; this never blocks the
        // node save (it's scheduled, not awaited).
        scheduleCardRefresh(nodeID: node.id)
    }

    /// Librarian Navigate-mode entry point. Hands the query off to the
    /// block-embedding service and returns deduped node IDs ranked by
    /// best-block cosine similarity. Kept here (rather than exposing the
    /// service directly) so `blockEmbedding` stays private and the
    /// candidate-set policy lives in one place.
    ///
    /// `scope` narrows the candidate set *before* ranking — passing a
    /// scope into `topK` post-filter would let a narrow collection lose
    /// every top corpus match, so we filter the candidate IDs upstream
    /// and let `topK` count in-scope hits.
    // MARK: - Retrieval relevance (ws-card-catalog step 3c)

    /// Block matches below this cosine are dropped; when ALL fall below it,
    /// RELATED shows the honest "nothing close" state and Ask routes to
    /// PARTIAL/OPEN (a normal answer, no refusal) instead of GROUNDED.
    ///
    /// MEASURED, not guessed (2026-07-23, BUG 7 fix). BGE-micro-v2 is strongly
    /// anisotropic (corpus centroid norm ≈ 0.69), so raw cosines sit high: 60
    /// real node-title probes floor at 0.585 (p50 0.708); 12 general-knowledge
    /// probes span 0.573–0.729. The old 0.35 sat below the ENTIRE distribution,
    /// so `strong` was never empty → GROUNDED always fired → general-knowledge
    /// queries got refused (BUG 7). 0.60 is chosen over the marginally-more-
    /// accurate 0.615 for margin: the thinnest genuine probe ("anti-extraction",
    /// 0.616) clears 0.60 by 0.016 but 0.615 by only 0.001 — inside on-device
    /// parity noise. Residual: a few general-knowledge queries adjacent to real
    /// corpus topics (recipes, space) still ground; that overlap is semantic,
    /// not calibratable, and is the Part 2 (no-routing) arc's job, not this
    /// constant's. Shared by Ask (`groundedSend`) and the RELATED surface
    /// (`findRelevantBlocks`); RELATED may later want its own lower discovery
    /// bar — measure before splitting.
    static let minRelevanceScore: Float = 0.60

    /// Brief AA1 — card floor. A node's card-gist cosine below this is dropped from
    /// the NOTES survey list (`cardMatches`). The card analogue of the passage
    /// floor `minRelevanceScore`, and — like it — a budget/inclusion control, NOT a
    /// correctness switch: AA2's shape + card budget do the real breadth/precision
    /// work, so this only trims the tail.
    ///
    /// MEASURED, not guessed (2026-09-21, `-CardFloorDiag` on T's fixture, EmbedCPUOnly,
    /// 209 user cards). Card-gist cosines are ANISOTROPIC: they don't share a
    /// baseline across queries, so no single floor hits AA1's "broad ≥ 20 / narrow
    /// ≤ 8" for every probe — a broad CONCEPT ("technology") spreads 0.55–0.69
    /// while a specific-TERM query ("AirPad") tops out ~0.53 because few notes' whole
    /// gist restates the term. Counts kept per floor:
    ///     floor  0.50  0.52  0.54     (technology / film / AirPad / Spanish  →
    ///     broad   87    60    41       these; Bolex / Kuleshov / NYE / father → narrow)
    ///            47    30    15
    ///             9     7     5
    ///            34    14     7
    ///     narrow  6/63/9/11   2/25/0/4   1/12/0/2
    /// 0.52 chosen: it protects NARROW precision (3/4 probes ≤ 8; only film-dense
    /// "Kuleshov" spills, and a real Kuleshov note would route to LOOKUP via a
    /// concentrated passage anyway) while leaving BROAD surveys full — the 30-card
    /// survey budget takes the top-30 by score, all ≥ 0.555 for a populated topic, so
    /// LOWERING the floor cannot enrich a strong survey; it would only pad weak-recall
    /// and narrow queries with sub-0.52 tail. Rejected: 0.50 (narrow 3/4 > 8 —
    /// father 11, NYE 9, Kuleshov 63); 0.56 (broad collapses — film 8, Spanish 3).
    static let cardRelevanceFloor: Float = 0.52

    /// Raw cosine for 384-dim BGE (unit-normalized) card/query vectors.
    /// ★ The name asserts 384 but the code only compares counts — so a 512-d survivor silently
    /// scored 0 here. Now it refuses loudly. Retrieval, so embedder must match; channel need not.
    nonisolated private static func cosine384(_ a: [Float], _ b: [Float]) -> Float {
        if a.count != b.count, !a.isEmpty, !b.isEmpty {
            VectorBasisGuard.requireSameEmbedder(.inferred(dimension: a.count, channel: "query"),
                                                 .inferred(dimension: b.count, channel: VectorBasis.cardGistChannel),
                                                 site: "CorpusStore.cosine384")
        }
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let denom = (na * nb).squareRoot()
        return denom > 0 ? dot / denom : 0
    }

    /// Brief AA1 — card-tier retrieval. The query, scored against every card-gist
    /// vector in the scope's ROOM, kept ≥ `floor`, sorted best-first. The node-level
    /// BREADTH signal for a survey question ("what are my thoughts on X" wants the
    /// list of notes on X, not one note's best passage) — the complement to
    /// `askMatches`' passage DEPTH. One card per node (there is one card per node),
    /// so no per-node cap is needed here.
    ///
    /// Nodes without a usable card vector (the ~no-gist nodes, or cards not yet
    /// embedded) are simply absent — a card can't rank them, and their passages
    /// still reach `askMatches`, so nothing is lost. This is NOT the old hard
    /// pre-filter (which regressed passage recall — see the arc that killed it); it
    /// is an ADDITIVE second list handed to the model alongside the passages.
    ///
    /// `queryVector` is threaded in from `LibrarianState.corpusCandidates` so the
    /// query is embedded ONCE for both this and `askMatches` (AA1). `floor: 0` (or
    /// any ≤ 0) returns the full scored distribution — used by `-CardFloorDiag` to
    /// measure where the floor belongs.
    func cardMatches(query: String,
                     scope: CanvasScope = .corpus,
                     floor: Float = CorpusStore.cardRelevanceFloor,
                     queryVector: [Float]? = nil) async -> [CardMatch] {
        let qvec: [Float]
        if let queryVector, !queryVector.isEmpty {
            qvec = queryVector
        } else {
            guard let v = await CardEmbeddingService.shared.embed(query), !v.isEmpty else { return [] }
            qvec = v
        }
        var scored: [CardMatch] = []
        for id in nodes(in: scope).map({ $0.id }) {
            guard let card = await card(forNodeID: id),
                  let emb = card.embedding, emb.count == qvec.count else { continue }
            let s = Self.cosine384(qvec, emb)
            guard s >= floor else { continue }
            scored.append(CardMatch(nodeID: id, gist: card.gist, score: s))
        }
        return scored.sorted { $0.score > $1.score }
    }

    /// Part E (s68) — the card tier for Claude's `search_library`: every card of the scope that the cloud may see, scored
    /// against `vector` (already embedded once for the passages), best first, NO floor (the caller applies its bar). A
    /// Private entry is skipped before its card is loaded, whatever "Show private" says: never scored, listed or counted.
    /// `cardMatches` (AirPad's own first pass and the small models' survey) is unchanged.
    func cloudCardMatches(vector: [Float], scope: CanvasScope) async -> [CardMatch] {
        guard !vector.isEmpty else { return [] }
        var scored: [CardMatch] = []
        for n in nodes(in: scope) where CloudBoundary.admit(n) && !isHidden(n) {
            guard let card = await card(forNodeID: n.id), let emb = card.embedding, emb.count == vector.count else { continue }
            scored.append(CardMatch(nodeID: n.id, gist: card.gist, score: Self.cosine384(vector, emb)))
        }
        return scored.sorted { $0.score > $1.score }
    }

    /// ★ s68 (T's check, step 13) — the Private entries `scope` would hold were they showing, whatever "Show private" says
    /// or a cloud build hides. For the phone-only comparison behind the "Left out … marked Private" line under an answer
    /// (`LibrarianState.claudeFirstPassPrivateShadow`, `ClaudeLibraryRunner`): never read for a request.
    func privateNodes(in scope: CanvasScope) -> [Node] {
        let all: [Node]
        switch scope {
        case .corpus: all = (sampleLibraryPresent && !userNodesIncludingPrivate.isEmpty) ? userNodesIncludingPrivate : nodes
        case .collection(let id) where id == NodeCollection.journalID: all = nodes.filter { $0.journalDate != nil }
        case .collection(let id): all = nodes.filter { $0.collectionIDs.contains(id) }
        case .nodeIDs(let ids): all = nodes.filter { ids.contains($0.id) }
        }
        return all.filter(\.isPrivate)
    }

    /// ★ s68 (step 13) — the same scoring the search does (passages ≤ 3 per entry, and the catalog card), over the Private
    /// entries `ids` only, on the phone. The caller reduces the result to entry ids at once: no passage, card text or score of
    /// a Private entry leaves the comparison, and nothing here is cached or written.
    func privateShadowMatches(vector: [Float], ids: [String], topK: Int = 30) async -> (passages: [BlockMatch], cards: [CardMatch]) {
        guard !vector.isEmpty, !ids.isEmpty else { return ([], []) }
        let passages = Self.diversifyByNode(
            await blockEmbedding.findRelevantBlocks(queryVector: vector, candidateNodeIDs: ids, topK: max(topK * 5, 60)),
            perNode: Self.maxBlocksPerNode, limit: topK)
        var cards: [CardMatch] = []
        for id in ids {
            guard let card = await card(forNodeID: id), let emb = card.embedding, emb.count == vector.count else { continue }
            cards.append(CardMatch(nodeID: id, gist: "", score: Self.cosine384(vector, emb)))
        }
        return (passages, cards.sorted { $0.score > $1.score })
    }

    func findRelevantNodes(query: String, scope: CanvasScope = .corpus, topK: Int = 5) async -> [String] {
        guard let qvec = await CardEmbeddingService.shared.embed(query), !qvec.isEmpty else { return [] }
        // Block search over ALL in-scope nodes — no card pre-filter (see
        // `cardNarrowedCandidates`: it regresses recall for passage-bearing nodes
        // whose gist doesn't match the query).
        let candidateIDs = nodes(in: scope).map { $0.id }
        return await blockEmbedding.findRelevantNodeIDs(
            queryVector: qvec,
            candidateNodeIDs: candidateIDs,
            topK: topK
        )
    }

    /// Librarian Ask-mode entry point. Returns top block matches across
    /// the candidate set — the caller (Librarian) builds the prompt
    /// context from these and surfaces the same matches as citation
    /// chips so the response and the citation set come from one
    /// retrieval pass. Same scoping policy as `findRelevantNodes`.
    /// Ask retrieval — RAW sorted block matches for the query. The caller
    /// (LibrarianState.groundedSend) keys the answering MODE on the top score vs
    /// `minRelevanceScore`: strong → grounded+cite, weak → open + related, none →
    /// open. Returned unfiltered so the caller can tell "weak" from "none".
    ///
    /// Corpus fallback: a collection-scoped Ask with no above-threshold hit in
    /// scope retries at `.corpus`, so a corpus-answerable question ("what is
    /// AirPad" while scoped to a collection lacking the AirPad notes) still grounds.
    ///
    /// Brief W2 — scope follows the room. `.corpus` means the USER's own notes once
    /// they have any (the sample is excluded); on a fresh install with no user nodes,
    /// Corpus IS the sample. A `.nodeIDs` scope (the sample canvas) answers from the
    /// sample and does NOT retry into the user's corpus. A collection miss retries at
    /// the corpus under the same room rule.
    /// Brief Z R4 — at most this many blocks from any one node in a candidate set,
    /// so a single long saved article can't monopolise Ask.
    static let maxBlocksPerNode = 3

    func askMatches(query: String, scope: CanvasScope = .corpus, topK: Int = 8, queryVector: [Float]? = nil) async -> [BlockMatch] {
        // AA1 — reuse the caller's query embedding when supplied (embed once for
        // passages + cards); otherwise embed here as before.
        let qvec: [Float]
        if let queryVector, !queryVector.isEmpty {
            qvec = queryVector
        } else {
            guard let v = await CardEmbeddingService.shared.embed(query), !v.isEmpty else { return [] }
            qvec = v
        }
        let candidateIDs: [String]
        switch scope {
        case .corpus: candidateIDs = corpusAskCandidateIDs
        default:      candidateIDs = nodes(in: scope).map { $0.id }
        }
        // Brief Z R4 — fetch a WIDER pool, then cap ≤3 per node down to `topK`, so
        // the candidate set spans multiple nodes instead of one article's chunks.
        let pool = max(topK * 5, 60)
        var matches = Self.diversifyByNode(
            await blockEmbedding.findRelevantBlocks(queryVector: qvec, candidateNodeIDs: candidateIDs, topK: pool),
            perNode: Self.maxBlocksPerNode, limit: topK)
        // A COLLECTION miss broadens to the collection's OWN ROOM — never crossing
        // rooms. Brief AB: the old retry always fell back to the USER corpus, so a
        // SAMPLE-collection miss (common on a seeded install, where the sample has no
        // block sidecars) searched the user's notes instead — the room-crossing leak
        // T hit. A sample collection now broadens to the sample; a user collection to
        // the user corpus. `.nodeIDs` (the sample canvas) still never retries.
        if case .collection(let cid) = scope, (matches.first?.score ?? 0) < Self.minRelevanceScore {
            let hidden = hiddenNodeIDs   // 1.1-C — a private sample entry stays out too
            let retryIDs = sampleCollectionIDs.contains(cid) ? Array(sampleNodeIDs).filter { !hidden.contains($0) } : corpusAskCandidateIDs
            let retryMatches = Self.diversifyByNode(
                await blockEmbedding.findRelevantBlocks(queryVector: qvec, candidateNodeIDs: retryIDs, topK: pool),
                perNode: Self.maxBlocksPerNode, limit: topK)
            if (retryMatches.first?.score ?? 0) >= Self.minRelevanceScore {
                matches = retryMatches
            }
        }
        return matches
    }

    /// Brief Z R4 — keep at most `perNode` blocks from any one node (in score order),
    /// filling `limit` slots from the next nodes by score. Input must be score-sorted
    /// (`findRelevantBlocks` is). The 0.60 floor is applied downstream, unchanged.
    static func diversifyByNode(_ matches: [BlockMatch], perNode: Int, limit: Int) -> [BlockMatch] {
        var perNodeCount: [String: Int] = [:]
        var out: [BlockMatch] = []
        for m in matches {
            let c = perNodeCount[m.nodeID, default: 0]
            guard c < perNode else { continue }
            perNodeCount[m.nodeID] = c + 1
            out.append(m)
            if out.count >= limit { break }
        }
        return out
    }

    /// Brief W2/Z R1 — node ids for a CORPUS-scope Ask = the corpus room.
    private var corpusAskCandidateIDs: [String] { corpusRoomNodes.map { $0.id } }

    /// Brief BN3 — the WHOLE entry as an ordered array of its block texts. Read from the block
    /// sidecar (`nodes/<id>/blocks.json`), which is the DERIVED, already-chunked form of the
    /// entry — it folds together authored notes, document/PDF extraction, audio/video transcripts,
    /// and link previews, exactly the text Brief BJ joined for its D_whole packet (the one that
    /// answered the lab question completely). Stored array order IS reading order. This is NOT a
    /// retrieval (no embedding, no similarity search) — it's a plain read of the entry's text, so a
    /// follow-up "read that entry in full" costs no query embed. Empty when the node has no sidecar.
    func entryBlockTexts(nodeID: String) async -> [String] {
        guard let index = await blockIndex(forNodeID: nodeID) else { return [] }
        return index.blocks.map(\.text)
    }

    /// Brief BN3 — the whole entry as one string (its block texts joined in order). Convenience
    /// over `entryBlockTexts`; matches Brief BJ's `"\n".join(blocks)` reconstruction exactly.
    func fullEntryText(nodeID: String) async -> String {
        await entryBlockTexts(nodeID: nodeID).joined(separator: "\n")
    }

    /// Brief CI (CI-2, design §4) — the text the Librarian READS IN FULL: the entry's filled typed fields as
    /// ONE leading line, then its block text. Typed fields never reach blocks (`BlockChunker` drops `.field`
    /// / `.rating` — atomic values), so before this a recipe's "Cook time: 50 min" was invisible to the
    /// Librarian (CI-0 P8c, 9/9 fail). Rendered by `FieldValueFormatter` — what the user sees on the card.
    /// Blocks, embeddings and the card cache are unchanged (fields in cards/index → 1.1).
    func readInFullText(nodeID: String) async -> String {
        let body = await fullEntryText(nodeID: nodeID)
        guard let line = typedFieldsLine(nodeID: nodeID) else { return body }
        return body.isEmpty ? line : line + "\n" + body
    }

    /// `Fields: Serves: 4–6 · Cook time: 50 min · Rating: 4/5` — filled values only, in the entry's item
    /// order; a field whose definition is missing is omitted (never shown raw). nil when there are none.
    func typedFieldsLine(nodeID: String) -> String? {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return nil }
        return ComputedFacts.fieldsLine(items: node.items, definition: { [self] in fieldDefinition(id: $0) },
                                        // Cloud keys first cut (fresh-eyes review P1 #1) — a field pointing at an entry that is
                                        // hidden right now (private, or any cloud turn) doesn't name it.
                                        resolveNodeTitle: { [self] id in nodes.first(where: { $0.id == id }).flatMap { isHidden($0) ? nil : $0.title } })
    }

    /// Brief S3 — every block of `nodeIDs` scored against `query`, regardless of
    /// the relevance bar, so a named entry's passages can be PINNED to the front of
    /// the Ask candidate list. Thin wrapper over the block retriever (one BGE embed
    /// of the query); called only when a pin is detected.
    func blocksForNodes(query: String, nodeIDs: [String], topK: Int = 20, queryVector: [Float]? = nil) async -> [BlockMatch] {
        let hidden = hiddenNodeIDs   // 1.1-C — a pinned / named private entry is never read while hidden
        let nodeIDs = hidden.isEmpty ? nodeIDs : nodeIDs.filter { !hidden.contains($0) }
        guard !nodeIDs.isEmpty else { return [] }
        // AA1 — reuse the shared query embedding when supplied (embed once).
        if let queryVector, !queryVector.isEmpty {
            return await blockEmbedding.findRelevantBlocks(queryVector: queryVector, candidateNodeIDs: nodeIDs, topK: topK)
        }
        return await blockEmbedding.findRelevantBlocks(query: query, candidateNodeIDs: nodeIDs, topK: topK)
    }

    /// SB139 Stage 4c2 — load the block-embedding sidecar for a node so
    /// the substrate layout pipeline (and the dev inspect view) can pool
    /// block embeddings into a node-level vector. Lives here (rather than
    /// exposing the storage actor) so the read path stays funneled through
    /// one entry point. Returns nil for nodes without a sidecar;
    /// suppresses read errors as nil — callers (UMAP preload, diagnostic
    /// histograms) treat absent/corrupt sidecars as "no block-pooled
    /// vector" and fall through to the legacy summary/folksonomy path.
    func blockIndex(forNodeID nodeID: String) async -> NodeBlockIndex? {
        try? await service.loadBlockIndex(forNodeID: nodeID)
    }

    /// ws-card-catalog step 2a — funneled read/write for the per-node catalog
    /// card sidecar, mirroring `blockIndex(forNodeID:)`. The storage actor stays
    /// private; card access flows through these entry points. No call sites yet
    /// beyond the accessors — the write path lands in a later step.
    /// B7: internal (was private) so `SubstrateLayoutService.preloadCardVectors`
    /// reads card vectors through this SAME funneled entry point that
    /// `blockIndex(forNodeID:)` uses, instead of reaching at the storage actor.
    func card(forNodeID nodeID: String) async -> CatalogCard? {
        try? await service.loadCard(forNodeID: nodeID)
    }

    private func saveCard(_ card: CatalogCard) async {
        try? await service.saveCard(card, forNodeID: card.nodeID)
    }

    /// Suggestions surfaced by the Ghost Query Field. Built from the corpus summary if present,
    /// with a fixed fallback list so the field is never empty (e.g., on a fresh install).
    var ghostQuerySuggestions: [String] {
        var suggestions: [String] = []
        if let summary = corpusIndex.summary {
            let themeQuestions = summary.dominantThemes.prefix(3).map {
                "What patterns show up in my \($0.lowercased()) entries?"
            }
            suggestions.append(contentsOf: themeQuestions)
            if let recent = summary.recentDominantTags.first {
                suggestions.append("What have I been thinking about with \(recent)?")
            }
            if let stale = summary.anomalies.staleTags.first {
                suggestions.append("What happened to my \(stale) entries?")
            }
        }
        let fallbacks = [
            "What patterns show up in my work?",
            "What ideas keep coming back?",
            "What have I been avoiding?",
            "Where do my best ideas come from?",
            "What ideas keep coming back that I haven't acted on?"
        ]
        if suggestions.isEmpty { suggestions = fallbacks }
        return suggestions
    }

    // MARK: - Lifecycle

    func setup() async {
        reviewQueue = loadReviewQueue()
        LaunchClock.mark("store.setup")
        await service.setup()
        LaunchClock.mark("service.ready")
        let fallback = await service.usingLocalFallback
        let available = await service.isAvailable
        iCloudUnavailable = fallback
        guard available else { libraryOpened(); return }
        await load()
        libraryOpened()   // (load() clears it as the entries commit; this is the fallback)
        await startSyncWatching()   // Mac batch B1 — other devices' changes while the app runs
        await recoverDrafts()       // F2 — typing that never reached the library (a crash / force-quit)
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 4.6 — keep the library downloaded on the Mac (asks iCloud again for what macOS evicted; off-main).
        if let root = await service.containerRootURL() { await MacLibraryKeeper.shared.start(root: root) }
        #endif
        #if DEBUG
        TwoDeviceHarness.startIfAsked(store: self)
        #endif
        // ws-card-catalog step 2c — kick the catalog backfill after corpus load,
        // off the launch path (foreground-idle, low priority). Not awaited.
        armCatalogBackfill()
        // Brief R — block-index reconciler, same shape/timing as the catalog
        // backfill: ensures corpus-Ask has a block index to retrieve from even on
        // a corpus that was never saved through the store (the seeded sample).
        armBlockBackfill()
        // Substrate reconciler — enrich any images still lacking current analysis
        // (interrupted runs, un-downloaded iCloud photos, extractorVersion bumps).
        // After load, off the launch path, non-blocking. Not a backfill.
        startSubstrateReconciler()
    }

    // MARK: - Load

    func load() async {
        registerCloudBoundary()   // cloud keys first cut — the send guard's list of private entries
        Task { await ChatReading.shared.loadIfNeeded() }   // chat remembers — what each chat read (the synced sidecar)
        // Import any nodes staged by the share extension first
        #if DEBUG
        // -FieldFixtureNode runs against a throwaway scratch root (see
        // iCloudDriveService.setup); skip the inbox import so it can't consume
        // the user's real pending shares into the scratch corpus.
        let isFieldFixtureRun = ProcessInfo.processInfo.arguments.contains("-FieldFixtureNode")
        if !isFieldFixtureRun {
            await importFromAppGroupInbox()
        }
        #else
        await importFromAppGroupInbox()
        #endif
        do {
            LaunchClock.mark("read.start")
            let loaded = try await service.loadAllNodes()
            LaunchClock.mark("read.entries", "\(loaded.count) entries")
            // Launch hand-off (2026-12-16) — which of these are the Sample Library's, read BEFORE the entries are committed:
            // committing first showed the sample entries in Recents for a frame, then "Nothing yet" once the manifest was
            // read (in `seedSampleLibraryIfNeeded`), and the hand-off's cross-fade lands exactly on that frame.
            let sampleRoot = await service.containerRootURL()
            let sampleManifest = sampleRoot.flatMap { SampleLibrarySeeder.loadManifest(containerRoot: $0) }
            let layout = try await service.loadCanvasLayout()
            let loadedTags = try await service.loadTags()
            noteNewerFormat(refused: false)   // 1.0r S0 — entries + canvas layout checked; the banner shows if newer
            // Stage 4.8 — enforce the atomic-prefix invariant on every
            // loaded node before it enters the live store. Nodes saved
            // before the split (Commit 5's inline-rating shape) may have
            // a rating sitting in the payload region; normalization
            // re-partitions in place and rewrites `foldIndex` so the
            // payload-fold semantic is preserved.
            var normalized = loaded
            for i in normalized.indices {
                Self.normalizeAtomicsToFront(&normalized[i])
            }
            // A3 (T, TF 202610131010) — MERGE the disk snapshot into the live store; never replace it wholesale. A
            // capture made during launch (Action Button → Quick Capture, cold) is saved, then inserted — and the load can
            // read its file and land in between: replacing put the node in from disk AND the capture then inserted it
            // again (one entry on disk, two rows in Recents, a stale blank card), or replaced the live copy with an older
            // snapshot. Every write goes through the store, so a node already in memory is the live copy: it wins, and
            // anything created while the load ran is kept. (The merge itself runs below, at the commit point.)
            // live-17 (2c) — MERGE the disk layout with the live one, like the nodes below: a position added while the
            // load ran (a capture during launch) is the live copy and wins; every saved position is kept. When the merge
            // differs from disk, persist it — the capture held off saving (it had only its own position).
            var mergedLayout = layout ?? CanvasLayout(version: 1, updatedAt: Date(), positions: [:])
            mergedLayout.positions.merge(canvasLayout.positions) { _, live in live }
            let layoutChanged = mergedLayout.positions != (layout?.positions ?? [:])
            if layoutChanged { mergedLayout.updatedAt = Date() }
            canvasLayout = mergedLayout
            canvasLayoutLoaded = true
            if layoutChanged {
                print("[Store] live-17 load merged the canvas layout: disk=\(layout?.positions.count ?? 0) merged=\(mergedLayout.positions.count)")
                try? await service.saveCanvasLayout(canvasLayout)
            }
            // Restore the persisted tag-anchored Map geography (map-relayout fix).
            // `try?` so a schema drift decodes to nil → the Map re-forms + re-persists
            // rather than crashing on a stale artifact (the brief's "loads silently
            // fail" case, handled as a safe fall-through, not a fault).
            var loadedTerritoryLayouts = (try? await service.loadTerritoryLayouts()) ?? [:]
            #if DEBUG
            // Sample-map bake — `-RestoreLayout <path>` injects a captured snapshot dict (per-scope) so the
            // Map restores it verbatim: candidate re-render (light/dark) + a bake dry-run. The existing
            // `restoredTerritory` + `alreadyCurrent` guard then restore it and SKIP the re-form. DEBUG only.
            if let ri = ProcessInfo.processInfo.arguments.firstIndex(of: "-RestoreLayout"),
               ri + 1 < ProcessInfo.processInfo.arguments.count,
               let rdata = try? Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[ri + 1])),
               let rdict = try? JSONDecoder.airPad.decode([String: TerritoryLayoutSnapshot].self, from: rdata) {
                for (k, v) in rdict { loadedTerritoryLayouts[k] = v; frozenTerritoryScopes.insert(k) }
                print("[SampleBake] -RestoreLayout injected \(rdict.count) scope snapshot(s) [frozen]")
            }
            #endif
            let minimumViableTagCount = 8
            let seedsTier1Tags = loadedTags.count < minimumViableTagCount
            var resolvedTags = loadedTags
            if seedsTier1Tags {
                let existingNames = Set(loadedTags.map { $0.name.lowercased() })
                let tier1 = Self.tier1SeedTags()
                let newTags = tier1.filter { !existingNames.contains($0.name.lowercased()) }
                resolvedTags = loadedTags + newTags
            }
            // Dashboard Stage 3 — seed user collections on first launch
            // (nil = file absent). Empty array means the user has explicitly
            // cleared their collections in a later stage; respect that.
            var loadedCollections: [NodeCollection]?
            var collectionsLoadError: Error?
            do { loadedCollections = try await service.loadCollections() } catch { collectionsLoadError = error }
            let loadedCollectionColors = (try? await service.loadCollectionColors()) ?? [:]   // Mac batch E6
            // ★ 1.0r S1d — COMMIT THE MAP'S INPUTS TOGETHER, entries LAST, with no `await` in between. The Map lays
            // out from four things: the entries, the anchor tags, the user collections and the saved territory
            // layout. Entries used to land first (then an await, then the rest), so the Map's first pass placed
            // every orb with no territory at all (the ±60 fallback: the pile-up), and its next pass formed a fresh
            // layout off a half-loaded corpus (the saved layout's signature can't match yet) — the visible
            // reshuffle on every launch, and a different layout per launch. One synchronous commit means the
            // Map's first pass sees a whole corpus and restores the saved layout as is.
            territoryLayouts = loadedTerritoryLayouts
            tags = resolvedTags
            if collectionsLoadError == nil { collections = loadedCollections ?? Self.defaultUserCollections() }
            collectionColors = loadedCollectionColors   // E6 — with the collections (the Map reads both)
            let live = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let loadedIDs = Set(normalized.map(\.id))
            var merged = normalized.map { live[$0.id] ?? $0 }
            merged += nodes.filter { !loadedIDs.contains($0.id) }
            if !live.isEmpty {
                print("[Store] A3 load merged into a live store: loaded=\(normalized.count) live=\(live.count) "
                      + "liveKept=\(live.keys.filter(loadedIDs.contains).count) createdDuringLoad=\(live.keys.filter { !loadedIDs.contains($0) }.count)")
            }
            if sampleRoot != nil { applySampleManifest(sampleManifest) }   // (same turn as the entries: no frame between)
            nodes = merged.sorted { $0.createdAt > $1.createdAt }
            libraryLoaded = true   // 1.1-C (C1) — share-sheet appends can find their entries now
            libraryOpened()   // library presence: the entries are in; an empty place is empty from here on
            LaunchClock.mark("entries.committed", "\(nodes.count) entries")
            if seedsTier1Tags { await persistTags() }
            if let collectionsLoadError { throw collectionsLoadError }
            if loadedCollections == nil { await persistCollections() }
            // Stage 5.1 — corpus-level field definitions. Absent file (nil) is
            // the normal first-run state: no definitions yet, nothing to seed
            // (unlike collections/tags). Leave the file unwritten until the
            // first definition is created (a later stage).
            if let loadedFieldDefs = try await service.loadFieldDefinitions() {
                noteNewerFormat(refused: false)   // 1.0r S0
                fieldDefinitions = loadedFieldDefs.definitions
            } else {
                fieldDefinitions = []
            }
            // Brief N §2 — seed the bundled sample library on a genuinely fresh,
            // empty install (guarded inside). Runs AFTER the default collections/
            // tags above so it MERGES into them, then refreshes the in-memory
            // corpus — so the substrate-mean recompute + unprocessed scan below
            // see the seeded nodes.
            await seedSampleLibraryIfNeeded()
            // Brief V — one-line storage diagnostic (Release + DEBUG). `root=scratch`
            // on a device means the launch carried `-SampleSeedDemo` (a preview of the
            // throwaway container), NOT that the real corpus is gone.
            let diag = await service.storageDiagnostic()
            storageLog.notice("root=\(diag.kind, privacy: .public) path=\(diag.path, privacy: .public) nodes=\(self.nodes.count, privacy: .public) marker=\(self.sampleLibraryPresent ? "y" : "n", privacy: .public) fallback=\(diag.fallback ? "y" : "n", privacy: .public)")
            #if PHONEBENCH
            // 2d · stage 7 · 7.3 — the bench's storage line (the phone run's P0 gate reads it from Caches/phonebench-storage.txt),
            // decided from the root actually resolved.
            let benchLine = diag.path.hasSuffix("/AirPadBenchScratch")
                ? String(format: "[PhoneBench] root=bench-scratch nodes=%d", nodes.count)
                : String(format: "[PhoneBench] root=NOT-THE-BENCH-SCRATCH kind=%@ nodes=%d", diag.kind, nodes.count)
            NSLog("%@", benchLine)
            if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                try? (benchLine + "\n").write(to: caches.appendingPathComponent("phonebench-storage.txt"), atomically: true, encoding: .utf8)
            }
            #endif
            #if DEBUG
            // Stage 5.1 — headless objective verification hooks (DEBUG only,
            // launch-arg gated → zero cost in normal runs). `-FieldSelfTest`
            // prints the schema/formatter self-test result; `-FieldFixtureNode`
            // injects the twelve-kind fixture (definitions + one node) so the
            // card stat line and Attributes section can be screenshotted.
            if ProcessInfo.processInfo.arguments.contains("-FieldSelfTest") {
                // NSLog (not print) so the result flushes unbuffered to the
                // console even when the harness kills the app before exit.
                NSLog("[FieldValueSelfTest] %@", FieldValueSelfTest.run())
            }
            // THE LEVER — Stage 1 (ws-lever.md § C6). Pure in-memory schema /
            // recordProposal self-test; writes nothing to the corpus.
            // Brief CI (CI-2) — the computed-facts layer's pure self-test (parser, ages, windows, matchers,
            // fields line, determinism). Pure in-memory; no corpus access.
            if ProcessInfo.processInfo.arguments.contains("-ComputedFactsSelfTest") {
                NSLog("[ComputedFactsSelfTest] %@", ComputedFactsSelfTest.run())
            }
            // Brief CH ruling 8 — the citation numberer (prefix invariant, orphan strip, prose references).
            if ProcessInfo.processInfo.arguments.contains("-CitationNumberSelfTest") {
                NSLog("[CitationNumberSelfTest] %@", CitationNumberSelfTest.run())
            }
            // CH Session 2 — web grounding: URL / source-list filter (prefix invariant), dates, ranking, question shape.
            if ProcessInfo.processInfo.arguments.contains("-WebGroundingSelfTest") {
                NSLog("[WebGroundingSelfTest] %@", WebGroundingSelfTest.run())
            }
            // live-29 (1) — "what did I write about X" reads what names X; the absence guard.
            if ProcessInfo.processInfo.arguments.contains("-SubjectLookupSelfTest") {
                NSLog("[SubjectLookupSelfTest] %@", SubjectLookupSelfTest.run())
            }
            // 1.0r S0 — the forward-format guard (versions, unknown-field carry, the one write path).
            if ProcessInfo.processInfo.arguments.contains("-ForwardFormatGuardSelfTest") {
                NSLog("[ForwardFormatGuardSelfTest] %@", ForwardFormatGuardSelfTest.run())
            }
            // Mac batch E6 stills — `-SeedCollectionColor "Film=#D6249F"`: a chosen colour on a collection (by name).
            if let seed = UserDefaults.standard.string(forKey: "SeedCollectionColor") {
                let parts = seed.split(separator: "=").map(String.init)
                if parts.count == 2, let c = collections.first(where: { $0.name == parts[0] }) {
                    Task { @MainActor in await self.setCollectionColor(c.id, hex: parts[1]) }
                }
            }
            // Mac batch E6 — collection colours: the sidecar file, its merge, the store, the resolver, the guard.
            if ProcessInfo.processInfo.arguments.contains("-CollectionColorsSelfTest") {
                Task { @MainActor in NSLog("[CollectionColorsSelfTest] %@", await CollectionColorsSelfTest.run(store: self)) }
            }
            // Mac batch B1 — two-device safety (stamp, merge, the write funnel's base check, history, library files).
            if ProcessInfo.processInfo.arguments.contains("-TwoDeviceSelfTest") {
                NSLog("[TwoDeviceSelfTest] %@", TwoDeviceSelfTest.run())
            }
            // live-28 (A3) — Title Case for model-written titles.
            if ProcessInfo.processInfo.arguments.contains("-TitleCaseSelfTest") {
                NSLog("[TitleCaseSelfTest] %@", TitleCaseSelfTest.run())
            }
            // live-28 (1) — answer caps: the loop guard, the budgets by route, num_predict on the Host bodies.
            if ProcessInfo.processInfo.arguments.contains("-AnswerCapSelfTest") {
                NSLog("[AnswerCapSelfTest] %@", AnswerCapSelfTest.run())
            }
            // 1.1-C — tables, private entries, export, share index, Eclipse → Aura, adaptive 120.
            if ProcessInfo.processInfo.arguments.contains("-Batch11CSelfTest") {
                Task { @MainActor in NSLog("[Batch11CSelfTest] %@", await Batch11CSelfTest.run(store: self)) }
            }
            // live-27 (4e) — the RELATED list never shows one entry twice.
            if ProcessInfo.processInfo.arguments.contains("-SearchRelatedSelfTest") {
                NSLog("[SearchRelatedSelfTest] %@", SearchRelatedSelfTest.run())
            }
            // live-29 (B5) — Apple Intelligence + web, app-routed (with -StubOnDeviceModel YES -WebSearchMock YES).
            if ProcessInfo.processInfo.arguments.contains("-AppleWebSelfTest") {
                Task { @MainActor in SelfTestOut.log("AppleWebSelfTest", await AppleWebSelfTest.run(store: self)) }
            }
            // live-31 (3) — the Host path searches current-state questions up front (pure rules + both providers' failure).
            if ProcessInfo.processInfo.arguments.contains("-HostWebSelfTest") {
                Task { @MainActor in SelfTestOut.log("HostWebSelfTest", await HostWebSelfTest.run()) }
            }
            if ProcessInfo.processInfo.arguments.contains("-MathTextSelfTest") {   // live-35 (2)
                NSLog("[MathTextSelfTest] %@", MathTextSelfTest.run())
            }
            if let path = UserDefaults.standard.string(forKey: "WebRetrievalRun") {   // live-37 (4) — the retrieval-only loop
                let tier = UserDefaults.standard.string(forKey: "RetrievalTier") ?? "apple"
                Task { @MainActor in NSLog("[WebRetrievalRun] %@", await WebRetrievalRun.run(path: path, tier: tier)) }
            }
            if ProcessInfo.processInfo.arguments.contains("-SearchWriterSelfTest") {   // the search switch (per model)
                Task { @MainActor in SelfTestOut.log("SearchWriterSelfTest", await SearchWriterSelfTest.run(store: self)) }
            }
            if ProcessInfo.processInfo.arguments.contains("-WebEvidenceSelfTest") {   // live-32 (2)
                Task { @MainActor in SelfTestOut.log("WebEvidenceSelfTest", await WebEvidenceSelfTest.run()) }
            }
            if ProcessInfo.processInfo.arguments.contains("-LibrarianSelfAnswerSelfTest") {   // sweep 2b · 1d/1e/1f
                Task { @MainActor in NSLog("[LibrarianSelfAnswerSelfTest] %@", await LibrarianSelfAnswerSelfTest.run(store: self)) }
            }
            // live-27 (4) — chat provenance: who wrote each answer, the caption, the switch divider.
            if ProcessInfo.processInfo.arguments.contains("-ChatProvenanceSelfTest") {
                Task { @MainActor in NSLog("[ChatProvenanceSelfTest] %@", await ChatProvenanceSelfTest.run()) }
            }
            // Librarian rebuild — the pure rows of each step.
            if ProcessInfo.processInfo.arguments.contains("-RebuildSelfTest") {
                Task { @MainActor in SelfTestOut.log("RebuildSelfTest", await RebuildSelfTest.run()) }
            }
            // Cloud keys first cut — the boundary, the client against the stand-in, and the canary proof (P1).
            if ProcessInfo.processInfo.arguments.contains("-CloudKeysSelfTest") {
                Task { @MainActor in SelfTestOut.log("CloudKeysSelfTest", await CloudKeysSelfTest.run(store: self)) }
            }
            // Fix-up 3 (builder apple) — 2.5 the library-off rule, 2.7 a form's boxes, 2.8 Apple's follow-up (-Fx3Only parts).
            if ProcessInfo.processInfo.arguments.contains("-Fx3AppleSelfTest") {
                Task { @MainActor in SelfTestOut.log("Fx3AppleSelfTest", await Fx3AppleSelfTest.run(store: self)) }
            }
            // s68 Part E — Claude's search_library over passages + cards, measured (-ClaudeSearchBarBench <cases.json>).
            if ProcessInfo.processInfo.arguments.contains("-ClaudeSearchBarBench") {
                Task { @MainActor in SelfTestOut.log("ClaudeSearchBarBench", await ClaudeSearchBarBench.run(store: self)) }
            }
            // Part L (L4) — Claude's first pass, decision only, on 30 messages (with -SampleSeedDemo -EmbedCPUOnly).
            if ProcessInfo.processInfo.arguments.contains("-FirstPassSelfTest") {
                Task { @MainActor in SelfTestOut.log("FirstPassSelfTest", await FirstPassSelfTest.run(store: self)) }
            }
            // Vision — measured capability, the picture path, the Host / server / cloud routes, canary pictures.
            if ProcessInfo.processInfo.arguments.contains("-VisionSelfTest") {
                Task { @MainActor in SelfTestOut.log("VisionSelfTest", await VisionSelfTest.run(store: self)) }
            }
            // CH Session 2 (C4 / C4a) — the shared active-model derivation + friendly names.
            if ProcessInfo.processInfo.arguments.contains("-ModelPickSelfTest") {
                NSLog("[ModelPickSelfTest] %@", await MainActor.run { ModelPickSelfTest.run() })
            }
            // 1.1-D — the user's-own-server adapter (pure), and its real network paths against the fakes.
            if ProcessInfo.processInfo.arguments.contains("-CustomServerSelfTest") {
                NSLog("[CustomServerSelfTest] %@", await MainActor.run { CustomServerSelfTest.run() })
            }
            if ProcessInfo.processInfo.arguments.contains("-CustomServerRealCheck") {
                Task { @MainActor in await CustomServerRealCheck.run() }
            }
            if ProcessInfo.processInfo.arguments.contains("-CustomServerFakeSelfTest") {
                Task { @MainActor in NSLog("[CustomServerFakeSelfTest] %@", await CustomServerFakeSelfTest.run()) }
            }
            if ProcessInfo.processInfo.arguments.contains("-ProposalSelfTest") {
                NSLog("[ProposalSelfTest] %@", ProposalSelfTest.run())
            }
            // THE LEVER — Stage 2b. Pure firing/variant-resolution self-test
            // for the shipped-empty state (config-independent logic).
            if ProcessInfo.processInfo.arguments.contains("-ShimmerSelfTest") {
                NSLog("[ShimmerSelfTest] %@", ShimmerSelfTest.run())
            }
            // THE ENRICHMENT GATE — replays the four capture scenarios against
            // the real predicate and reports FM calls per note, before vs after.
            // Pure in-memory; no FM, no corpus access.
            if ProcessInfo.processInfo.arguments.contains("-EnrichmentGateSelfTest") {
                NSLog("[EnrichmentGateSelfTest] %@", EnrichmentGateSelfTest.run())
            }
            // Brief CD3 (BP2) — trigger tightening: eager PASSES per capture, before vs after the
            // 2 s pause + 9 s floor, over three capture timelines. Pure; no FM, no corpus.
            if ProcessInfo.processInfo.arguments.contains("-GhostTriggerSelfTest") {
                NSLog("[GhostTriggerSelfTest] %@", GhostTriggerSelfTest.run())
            }
            // Brief BL — pure link follow-up logic (cleanTitle every source, article-first
            // readable, linkItems lift + snapshot preservation, gate input). No net/FM.
            if ProcessInfo.processInfo.arguments.contains("-BLLinkSelfTest") {
                NSLog("[LinkFollowupsSelfTest] %@", LinkFollowupsSelfTest.run())
            }
            #if DEBUG
            // Brief CD #1 — identical text in TWO entries must each get their OWN proposals (a
            // duplicate must not suppress the second entry's ghost). Needs `-StubAuthorModel`.
            if ProcessInfo.processInfo.arguments.contains("-DupProposalSelfTest") {
                NSLog("[DupProposalSelfTest] %@", await runDupProposalSelfTest())
            }
            // Arc B — an extracted transcript copy counts once; Append to… lands at the end.
            if ProcessInfo.processInfo.arguments.contains("-ArcBDedupSelfTest") {
                NSLog("%@", await runArcBDedupSelfTest())
            }
            if ProcessInfo.processInfo.arguments.contains("-AppTermLeakSelfTest") {
                NSLog("%@", AppTermLeak.selfTest())
            }
            if ProcessInfo.processInfo.arguments.contains("-OnDeviceSpeechSelfTest") {
                NSLog("%@", OnDeviceSpeech.selfTest())
            }
            if ProcessInfo.processInfo.arguments.contains("-SpeechEngineTestingSelfTest") {
                NSLog("%@", SpeechEngineTesting.selfTest())
            }
            // live-22 — T's light picks are what ships; the appearance tuner's gate, storage, presets and export.
            if ProcessInfo.processInfo.arguments.contains("-AppearanceTuningSelfTest") {
                NSLog("%@", AppearanceTuning.selfTest())
            }
            // live-23 (5b) — Apple Intelligence chat: request shape, refusal detection, declines never go back / never title.
            if ProcessInfo.processInfo.arguments.contains("-AppleChatSelfTest") {
                NSLog("%@", AppleChat.selfTest())
            }
            // live-23 (4) — the card-content proposal's strip + preview choice.
            if ProcessInfo.processInfo.arguments.contains("-CardContentSelfTest") {
                NSLog("%@", CardContentSummary.selfTest())
            }
            // live-26 (3) — a note's first line (shown as its title) stores plain; bold the user chose stays.
            if ProcessInfo.processInfo.arguments.contains("-ChecklistCodecSelfTest") {   // Mac fix-up X11
                NSLog("%@", ChecklistCodecSelfTest.run())
            }
            if ProcessInfo.processInfo.arguments.contains("-NoteTitleStorageSelfTest") {
                NSLog("%@", NoteTitleStorageSelfTest.run())
            }
            // live-26 (3f) — answer tables: a grid, every fixture whole, Copy as Markdown / CSV, VoiceOver records.
            if ProcessInfo.processInfo.arguments.contains("-ChatTableSelfTest") {
                NSLog("%@", ChatTableSelfTest.run())
            }
            // ★ Fix-up 3 (1.7) — Copy chat: every turn in order once, the lines under answers, nothing the screen doesn't show.
            if ProcessInfo.processInfo.arguments.contains("-ChatCopySelfTest") {
                SelfTestOut.log("ChatCopySelfTest", await ChatCopySelfTest.run(store: self))
            }
            // live-13 (1) — Done saves what the recorder showed, on every tier (tier 3 driven by injected results).
            if ProcessInfo.processInfo.arguments.contains("-RecorderSaveSelfTest") {
                NSLog("%@", await RecorderSaveSelfTest.run())
            }
            // Sweep 2a — the Librarian recorder keeps IDs and numbers, never the library's words (a real turn, scanned).
            if ProcessInfo.processInfo.arguments.contains("-LibrarianRecorderSelfTest") {
                NSLog("%@", await LibrarianRecorderSelfTest.run(store: self))
            }
            // live-13 (3) — Paste Pad sorts a paste by what it is (a selection is text; only files are documents).
            if ProcessInfo.processInfo.arguments.contains("-PastePadTypeSelfTest") {
                NSLog("%@", await PastePadTypeSelfTest.run())
            }
            // live-13 (4) — imported documents are named from their real name, on every import path.
            if ProcessInfo.processInfo.arguments.contains("-DocumentNamingSelfTest") {
                NSLog("%@", await runDocumentNamingSelfTest())
            }
            // live-20 (2) — a failed weekly re-extraction keeps the document's title, text, thumbnail and page count.
            if ProcessInfo.processInfo.arguments.contains("-DocumentReextractSelfTest") {
                NSLog("%@", await runDocumentReextractSelfTest())
            }
            if ProcessInfo.processInfo.arguments.contains("-DropImportSelfTest") {   // Mac batch C4
                Task { @MainActor in NSLog("%@", await runDropImportSelfTest()) }
            }
            if ProcessInfo.processInfo.arguments.contains("-ShareAppendSelfTest") {   // Mac fix-up X9
                Task { @MainActor in NSLog("%@", await runShareAppendSelfTest()) }
            }
            if ProcessInfo.processInfo.arguments.contains("-MacEnrichServerSelfTest") {   // Mac batch C0
                Task { @MainActor in NSLog("%@", await runMacEnrichServerSelfTest()) }
            }
            // live-20 (1) — Apple Intelligence declines: a refusal (not Retry), the on-device model takes over; Done → B1 fragment title (live-21).
            if ProcessInfo.processInfo.arguments.contains("-AppleDeclineSelfTest") {
                NSLog("%@", await runAppleDeclineSelfTest())
            }
            // live-15 (1) — a document is named from its own text, right after another capture, on every import path.
            if ProcessInfo.processInfo.arguments.contains("-DocumentNamingInputSelfTest") {
                NSLog("%@", await runDocumentNamingInputSelfTest())
            }
            // live-17 (2c) — a capture during the launch load keeps every saved canvas position.
            if ProcessInfo.processInfo.arguments.contains("-CanvasLayoutRaceSelfTest"), !Self.canvasLayoutRaceStarted {
                Self.canvasLayoutRaceStarted = true   // the test calls load() itself, which lands back here
                NSLog("%@", await runCanvasLayoutRaceSelfTest())
            }
            // live-16 — the shared display-image cache: decode time/memory, hit + hand-off, peak, memory warning.
            if ProcessInfo.processInfo.arguments.contains("-DisplayImageCacheSelfTest") {
                NSLog("%@", await DisplayImageCacheSelfTest.run(store: self))
            }
            // live-13 — real recognisers on a real iPhone, fed synthetic speech files (CC copies them in).
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-RecorderDeviceBench"),
               i + 1 < ProcessInfo.processInfo.arguments.count {
                let args = ProcessInfo.processInfo.arguments
                let tiers = args[i + 1].split(separator: ",").compactMap { SpeechTier(rawValue: String($0)) }
                let label = args.firstIndex(of: "-BenchLabel").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "run"
                Task.detached { await RecorderDeviceBench.run(tiers: tiers, label: label) }
            }
            // live-11 (3) — HTML extraction's web view makes zero network loads (loopback-counted, synthetic
            // fixtures). Detached so its ~20 s of fixtures never holds up the launch load.
            if ProcessInfo.processInfo.arguments.contains("-DocExtractOfflineSelfTest") {
                Task.detached { NSLog("%@", await DocumentExtractionService.offlineSelfTest()) }
            }
            // Brief CF — rule 2: a SHOWING ghost must commit at Done for BOTH fields, even when
            // the re-author blanks the title (duplicate content). Needs `-StubAuthorModel
            // -StubBlankTitleAlways`. Two identical entries must each keep their title.
            if ProcessInfo.processInfo.arguments.contains("-DupTitleCommitSelfTest") {
                NSLog("[DupTitleCommitSelfTest] %@", await runDupTitleCommitSelfTest())
            }
            // UI-first cleanup — LIST (dry-run) or PURGE the entries the UI test suite created in
            // T's REAL Library. Run WITHOUT -UITestLibrary so it targets the real corpus; marker-
            // matched; -ListTestEntries always runs first so T sees exactly what -PurgeTestEntries
            // would delete. One-off remediation for runs made before the isolated library landed.
            if ProcessInfo.processInfo.arguments.contains("-ListTestEntries") {
                NSLog("[ListTestEntries]\n%@", await listOrPurgeTestEntries(purge: false))
            }
            if ProcessInfo.processInfo.arguments.contains("-PurgeTestEntries") {
                NSLog("[PurgeTestEntries]\n%@", await listOrPurgeTestEntries(purge: true))
            }
            // Brief BM0 — the Done-matrix driver (needs `-StubAuthorModel` alongside).
            if ProcessInfo.processInfo.arguments.contains("-BMDoneMatrix") {
                NSLog("[BMDoneMatrix] %@", await runBMDoneMatrix())
            }
            // Brief BO0 — the real-timing Done matrix (variants a–d; needs `-StubAuthorModel`).
            if ProcessInfo.processInfo.arguments.contains("-BODoneMatrix") {
                NSLog("[BODoneMatrix] %@", await runBODoneMatrix())
            }
            // live-19 (4) — the Map's numerics after the LAPACK-interface move: the SVD checks + the Substrate / UMAP / HDBSCAN suites
            // (otherwise only reachable from Settings → substrate inspector buttons). One summary line for the inventory.
            if ProcessInfo.processInfo.arguments.contains("-MapNumericSelfTest") {
                let svd = LapackSVDSelfTest.run(), sub = SubstrateSelfTest.run(), umap = UMAPSelfTest.run(), hdb = HDBSCANSelfTest.run()
                let ok = svd.contains("] PASS") && sub.hasPrefix("OK") && !umap.contains("FAIL") && hdb.contains("OK")
                NSLog("[MapNumericSelfTest] %@ — svd: %@ · substrate: %@ · umap: %@ · hdbscan: %@", ok ? "PASS" : "FAIL",
                      svd.components(separatedBy: "\n").first ?? svd, sub, String(umap.prefix(160)), hdb)
                NSLog("%@", svd)
            }
            // Brief CG — the share-import logic matrix (gallery coalesce · link page-title +
            // captcha filter · photo dated fallback · audio transcription wiring). Run with
            // `-StubAuthorModel -StubNonEmptyTitle -StubTranscription -UITestLibrary(Fresh)`.
            if ProcessInfo.processInfo.arguments.contains("-CGShareImportMatrix") {
                NSLog("[CGShareImportMatrix]\n%@", await runCGShareImportMatrix())
            }
            // Brief BN0 — the load-boundary dedup keeps the NEWEST duplicate + drops the rest.
            if ProcessInfo.processInfo.arguments.contains("-BN0DedupSelfTest") {
                let d0 = Date(timeIntervalSince1970: 0), d1 = Date(timeIntervalSince1970: 100)
                let older = Node(id: "dup", createdAt: d0, updatedAt: d0, title: "OLD", summary: "", tags: [])
                let newer = Node(id: "dup", createdAt: d0, updatedAt: d1, title: "NEW", summary: "", tags: [])
                let solo  = Node(id: "solo", createdAt: d0, updatedAt: d0, title: "S", summary: "", tags: [])
                let out = iCloudDriveService.dedupById([(older, "dup"), (newer, "dup 2"), (solo, "solo")])
                let keptNew = out.first(where: { $0.id == "dup" })?.title == "NEW"
                let ok = out.count == 2 && keptNew && out.contains(where: { $0.id == "solo" })
                NSLog("[BN0DedupSelfTest] %@ (kept=%d dup→%@)", ok ? "PASS" : "FAIL", out.count, out.first(where: { $0.id == "dup" })?.title ?? "?")
            }
            // Brief BN2–BN5 — PURE routing/budget/receipt self-test (no corpus, no embedder, no
            // model — runs headless in the Simulator). Covers: (BN3) the model-derived budget
            // degrades — a 32K Host window fits a ~16k-char entry while a 4K FM window can't;
            // (BN2) entry ranking is by aggregate SUM so a multi-passage entry leads a stronger
            // single passage; (BN4) the follow-up matcher fires on deixis, not on a fresh topic;
            // (BN5) the receipt wording (singular/plural · partial · survey).
            if ProcessInfo.processInfo.arguments.contains("-LibrarianRoutingSelfTest") {
                let lib = LibrarianState()
                let medicalChars = 16_090   // BJ's fixture Medical entry (~4,022 tokens)
                let hostBudget = lib.askContextCharBudget(windowOverride: 32_768)
                let fmBudget   = lib.askContextCharBudget(windowOverride: 4_096)
                // BT2 — the Host budget FITS a whole entry (≥ medical) yet is CAPPED well below the
                // window (≤ ~13k tokens ≈ 39k chars at 3 chars/token — never fills 32,768, which BT1
                // showed overflows at ~44k tokens). FM's tight window still forces a partial (< entry).
                let hostTokens = hostBudget / LibrarianState.charsPerToken
                let budgetOK = hostBudget >= medicalChars
                    && hostTokens <= LibrarianState.readContextTargetTokens + 200
                    && hostTokens < 32_768
                    && fmBudget < medicalChars && fmBudget >= 2_000
                // BN2 — ranking. Entry A: 3 passages summing 0.66+0.64+0.62=1.92; Entry B: one 0.82.
                func bm(_ node: String, _ score: Float, _ bid: String) -> BlockMatch {
                    BlockMatch(block: NodeBlock(blockID: bid, itemID: "i", chunkIndex: 0, text: "t",
                                                embedding: [], embeddingBasis: nil, sourceHash: "s",
                                                embedderVersion: 0, charLocation: 0, charLength: 1),
                               nodeID: node, score: score)
                }
                let ranking = LibrarianState.entryRanking(passages: [
                    bm("A", 0.66, "a1"), bm("A", 0.64, "a2"), bm("A", 0.62, "a3"), bm("B", 0.82, "b1")])
                let rankOK = ranking.first?.nodeID == "A" && (ranking.first?.count ?? 0) == 3
                // BN4 — follow-up vs fresh topic.
                let f1 = LibrarianState.looksLikeWorkingSetFollowUp("analyze that document")
                let f2 = LibrarianState.looksLikeWorkingSetFollowUp("tell me more")
                let f3 = !LibrarianState.looksLikeWorkingSetFollowUp("What have I been thinking about lately?")
                let f4 = !LibrarianState.looksLikeWorkingSetFollowUp("How much did my Bolex camera cost?")
                // S3 / BXe — the previous question folds into retrieval ONLY for a follow-up on it: "What is the
                // capital of France?" after the Bolex question retrieved the Bolex packet and the model answered
                // the Bolex question (2/2 on T's corpus).
                let bolex = "What did I write about my Bolex H16?"
                let p1 = LibrarianState.retrievalQuery(question: "What is the capital of France?", previousUserTurn: bolex) == "What is the capital of France?"
                let p2 = LibrarianState.retrievalQuery(question: "Which values are out of range?", previousUserTurn: "What do my lab test results reveal?").contains("lab test")
                let p3 = LibrarianState.retrievalQuery(question: "What insights can you derive from this?", previousUserTurn: bolex).contains("Bolex")
                let p4 = LibrarianState.retrievalQuery(question: "How long does one wind of my Bolex run?", previousUserTurn: bolex).contains("\n")
                let p5 = LibrarianState.retrievalQuery(question: "What is the capital of France?", previousUserTurn: nil) == "What is the capital of France?"
                NSLog("[LibrarianRoutingSelfTest] BXe prev-turn fold: newSubject-bare=%@ followUp-folds=%@ deictic-folds=%@ sameName-folds=%@ firstTurn-bare=%@",
                      p1 ? "ok" : "BAD", p2 ? "ok" : "BAD", p3 ? "ok" : "BAD", p4 ? "ok" : "BAD", p5 ? "ok" : "BAD")
                let followOK = f1 && f2 && f3 && f4 && p1 && p2 && p3 && p4 && p5
                // BN5 — receipt wording.
                let r1 = ChatTranscript.readReceiptText(.init(readInFull: 1, skimmed: 6, partial: false))
                let r2 = ChatTranscript.readReceiptText(.init(readInFull: 2, skimmed: 0, partial: false))
                let r3 = ChatTranscript.readReceiptText(.init(readInFull: 1, skimmed: 3, partial: true))
                let r4 = ChatTranscript.readReceiptText(.init(readInFull: 0, skimmed: 9, partial: false))
                let r5 = ChatTranscript.readReceiptText(.init(readInFull: 0, skimmed: 1, partial: false))
                let r6 = ChatTranscript.readReceiptText(.init(readInFull: 0, skimmed: 0, partial: false))
                // BS3 — title-named + partial-line receipts.
                let r7 = ChatTranscript.readReceiptText(.init(readInFull: 1, skimmed: 9, partial: false, readTitles: ["Annual – Lab Tests"]))
                let r8 = ChatTranscript.readReceiptText(.init(readInFull: 1, skimmed: 0, partial: true, readTitles: ["Annual – Lab Tests"], partialModel: "Apple Intelligence"))
                let receiptOK = r1 == "Read 1 entry in full · skimmed 6"
                    && r2 == "Read 2 entries in full"
                    && r3 == "Read 1 entry (partial) · skimmed 3"
                    && r4 == "Skimmed 9 entries"
                    && r5 == "Skimmed 1 entry"
                    && r6 == "No matching entries"
                    && r7 == "Read *Annual – Lab Tests* in full · skimmed 9"
                    && r8 == "*Annual – Lab Tests* is too long for Apple Intelligence to read at once — I used the most relevant parts."
                // Brief BR — the DELIVERY shape: the chat path must build proper roles (system
                // first, history roles preserved, current turn as a `user` message), never a
                // flattened "User:/Assistant:" transcript in one message.
                let wire = ModelRouter.debugWireMessages(
                    systemPrompt: "SYS", history: [["role": "user", "content": "q1"], ["role": "assistant", "content": "a1"]],
                    userContent: "PACKET")
                let deliveryOK = wire.count == 4
                    && wire[0]["role"] == "system" && wire[0]["content"] == "SYS"
                    && wire[1]["role"] == "user" && wire[2]["role"] == "assistant"
                    && wire[3]["role"] == "user" && wire[3]["content"] == "PACKET"
                    && !wire.contains { ($0["content"] ?? "").contains("\nAssistant:") }
                // Sweep 2b · 1a — the stopgap bar: 0.66, 0.60 for the user's own things ("my…", "did I…"); a turn whose
                // best passage is under it takes the no-match path; cards alone (no passage → 0) never count as a match.
                let france = "What is the capital of France?"
                let barRows: [(String, Bool)] = [
                    ("plain-0.66", LibrarianState.stopgapBar(for: france) == LibrarianState.stopgapBar),
                    ("my-0.60", LibrarianState.stopgapBar(for: "What are my rules for writing?") == LibrarianState.stopgapOwnBar),
                    ("didI-0.60", LibrarianState.stopgapBar(for: "Did I ever finish the novel?") == LibrarianState.stopgapOwnBar),
                    // 1d follow-up (P6a): a first-person conditional takes the gentler bar (was 0.66 before)
                    ("ifIdid-0.60", LibrarianState.stopgapBar(for: "If I did that, what happens next?") == LibrarianState.stopgapOwnBar),
                    ("constants", LibrarianState.stopgapBar == 0.66 && LibrarianState.stopgapOwnBar == 0.60),
                    ("under-nomatch", LibrarianState.stopgapSendsNoMatch(bestPassage: 0.65, query: france)),
                    ("at-matches", !LibrarianState.stopgapSendsNoMatch(bestPassage: 0.66, query: france)),
                    ("own-0.62-matches", !LibrarianState.stopgapSendsNoMatch(bestPassage: 0.62, query: "What did I write about rice?")),
                    ("conditional-0.62-matches", !LibrarianState.stopgapSendsNoMatch(bestPassage: 0.62, query: "If I worked 12 hours a week, how much would I earn?")),
                    ("france-0.65-nomatch", LibrarianState.stopgapSendsNoMatch(bestPassage: 0.65, query: france)),
                    ("bare-if-I-0.62-nomatch", LibrarianState.stopgapSendsNoMatch(bestPassage: 0.62, query: "What happens if I mix bleach and vinegar?")),
                    ("own-0.59-nomatch", LibrarianState.stopgapSendsNoMatch(bestPassage: 0.59, query: "Which of my lab values are high?")),
                    ("cards-only-nomatch", LibrarianState.stopgapSendsNoMatch(bestPassage: 0, query: "my lab values")),
                ]
                let stopgapOK = barRows.allSatisfy(\.1)
                if !stopgapOK { NSLog("[LibrarianRoutingSelfTest] stopgap rows: %@", barRows.map { "\($0.0)=\($0.1 ? "ok" : "BAD")" }.joined(separator: " ")) }
                // Sweep 2b · 1b — an entry READ IN FULL keeps its chip with no inline [n]; surveyed cards / passages don't.
                typealias Cit = ChatSession.Message.Citation
                let readC = LibrarianState.NumberedCandidate(number: 3, payload: .entry(.init(nodeID: "R", title: "Read entry", text: "x", score: 1, partial: false)), origin: .new)
                let cardC = LibrarianState.NumberedCandidate(number: 1, payload: .card(CardMatch(nodeID: "C", gist: "g", score: 0.61)), origin: .new)
                let passC = LibrarianState.NumberedCandidate(number: 2, payload: .passage(bm("P", 0.70, "p1")), origin: .new)
                let always = LibrarianState.alwaysCiteNumbers([cardC, passC, readC])
                var chipN = CitationNumberer(candidates: [Cit(index: 1, nodeID: "C", title: "Card", snippet: ""),
                                                          Cit(index: 2, nodeID: "P", title: "Passage", snippet: ""),
                                                          Cit(index: 3, nodeID: "R", title: "Read entry", snippet: "")])
                chipN.feed("An answer that cites nothing inline."); chipN.settleAll()
                let chipR = chipN.result(alwaysInclude: always)
                let chipOK = always == [3] && chipR.citations.compactMap(\.nodeID) == ["R"] && !chipR.text.contains("[")
                let all = budgetOK && rankOK && followOK && receiptOK && deliveryOK && stopgapOK && chipOK
                NSLog("[LibrarianRoutingSelfTest] %@ · budget(host=%d fm=%d medical=%d)=%@ rank=%@ followup=%@ receipt=%@ delivery=%@ stopgap=%@ readChip=%@",
                      all ? "PASS" : "FAIL", hostBudget, fmBudget, medicalChars,
                      budgetOK ? "ok" : "BAD", rankOK ? "ok" : "BAD", followOK ? "ok" : "BAD", receiptOK ? "ok" : "BAD", deliveryOK ? "ok" : "BAD",
                      stopgapOK ? "ok" : "BAD", chipOK ? "ok" : "BAD")
                if !receiptOK { NSLog("[LibrarianRoutingSelfTest] receipt strings: r1='%@' r2='%@' r3='%@' r4='%@' r5='%@'", r1, r2, r3, r4, r5) }
            }
            #endif
            // MAP-RELAYOUT GATE (ws-map-relayout). Pins the persist/restore
            // decision logic so a re-introduced on-launch reform fails here
            // instead of shipping quietly (the third resurrection).
            if ProcessInfo.processInfo.arguments.contains("-TerritoryRestoreSelfTest") {
                NSLog("[TerritoryRestoreSelfTest] %@", TerritoryLayoutRestoreSelfTest.run())
            }
            // SAMPLE LIBRARY (Brief N §2). Isolated end-to-end: seeds the bundle
            // into a THROWAWAY temp dir, injects a fake user node, runs removal,
            // and asserts the user node (and a tag it shares) survive while every
            // seeded node/collection is gone. Never touches the real container.
            if ProcessInfo.processInfo.arguments.contains("-SampleSeedSelfTest") {
                NSLog("[SampleSeedSelfTest] %@", SampleLibrarySeederSelfTest.run())
            }
            // Brief R Step 4 — READ-ONLY block-retrieval probe. Runs
            // findRelevantBlocks for a fixed query over ALL node ids (corpus
            // scope) and logs the top-3 (score, node id, title). Writes
            // nothing. Needs blocks.json present + the BGE query embed (which
            // needs .cpuOnly on the Simulator, same as the card bake).
            if ProcessInfo.processInfo.arguments.contains("-AskMatchDiag") {
                let q = "How much did my Bolex cost?"
                let ids = nodes.map { $0.id }
                let matches = await blockEmbedding.findRelevantBlocks(query: q, candidateNodeIDs: ids, topK: 5)
                NSLog("[AskMatchDiag] query=%@ candidates=%d matches=%d", q, ids.count, matches.count)
                for m in matches {
                    let title = nodes.first(where: { $0.id == m.nodeID })?.title ?? "?"
                    let snip = String(m.block.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                    NSLog("[AskMatchDiag] score=%.3f node=%@ title=%@ :: %@", m.score, m.nodeID, title, snip)
                }
                if matches.isEmpty { NSLog("[AskMatchDiag] NO MATCHES") }
            }
            // Brief S verify (S2/S3/S5) — READ-ONLY Librarian retrieval probe.
            // Drives corpus-Ask retrieval WITHOUT the model: a two-turn Bolex
            // exchange (S2 carry) then a named-entry pin (S3), so `log stream`
            // over category "librarian" shows the candidate log. cpuOnly on the
            // Simulator (same as the bake) for the BGE query embed.
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-LibrarianRetrievalDiag") {
                let lib = LibrarianState()
                let chat1 = ChatSession()
                NSLog("[LibDiag] --- two-turn Bolex (S2 carry + stable [n]) ---")
                await lib.debugCorpusRetrieve(query: "How much did my Bolex cost?", store: self, chat: chat1)
                await lib.debugCorpusRetrieve(query: "But is that what I ultimately paid for it?", store: self, chat: chat1)
                let chat2 = ChatSession()
                NSLog("[LibDiag] --- named-entry pin (S3), stand-in title ---")
                await lib.debugCorpusRetrieve(query: "What can you tell me about my entry called \"The Kuleshov Effect\"?", store: self, chat: chat2)
                NSLog("[LibDiag] done")
            }
            // Brief BN2–BN5 — the find-then-read ROUTER over the fixture (needs -CorpusFixture
            // + -EmbedCPUOnly). Drives the real pipeline WITHOUT the model and logs the routing
            // (mode · read/skim · budget) for each verify case: (1) the lab question → READ the
            // Medical document in full; (2) "analyze that document" → READ the SAME entry, NO new
            // retrieval (working set); (3) a broad question → SURVEY; (4) a named-entry pin →
            // READ(pin); (5) the lab question at a forced FM 4K window → READ but PARTIAL (no
            // overflow). The `librarian` Logger category also carries the per-turn `mode=…` record.
            if ProcessInfo.processInfo.arguments.contains("-LibrarianRoutingDiag") {
                // Auto-select LOADED nodes (this fixture clone drops some entries at load, incl.
                // BJ's Medical doc — an app-load quirk of the scratch copy, not routing). We verify
                // the machinery on whatever loaded: a big DOCUMENT (for the read + dominance), a
                // SAVED ARTICLE (for the dominance provenance gate), and a plain-title node (pin).
                var docID: String? = nil; var docTitle = ""; var docChars = 0
                for n in userNodes where n.cardProvenance().kind == .document {
                    let chars = (await fullEntryText(nodeID: n.id)).count
                    if chars > 2_000 { docID = n.id; docTitle = n.title; docChars = chars; break }
                }
                let linkNode = userNodes.first { $0.cardProvenance().kind == .savedLink }
                NSLog("[RoutingDiag] fixture: loaded=%d userRoom=%d · picked document=%@ (%d chars) · savedArticle=%@",
                      nodes.count, userNodes.count, docTitle.isEmpty ? "NONE" : docTitle, docChars, linkNode?.title ?? "NONE")

                // ── BN2 DOMINANCE provenance gate against REAL fixture nodes (embedding-independent).
                // Same synthetic ranking shape (top 0.75, 3 passages); a DOCUMENT leads → READ, a
                // SAVED ARTICLE leads → nil (its internal passage density is a document artefact).
                func rank(_ id: String) -> [(nodeID: String, aggregate: Float, top: Float, count: Int)] {
                    [(id, 2.1, 0.75, 3), ("other", 0.9, 0.62, 1)]
                }
                if let docID {
                    let domDoc = LibrarianState.dominantReadEntry(ranking: rank(docID), store: self)
                    NSLog("[RoutingDiag] DOMINANCE document→%@ (expect READ = the doc id)", domDoc ?? "nil")
                }
                if let link = linkNode {
                    let domLink = LibrarianState.dominantReadEntry(ranking: rank(link.id), store: self)
                    NSLog("[RoutingDiag] DOMINANCE savedArticle→%@ (expect nil)", domLink ?? "nil")
                }
                // Weak-signal (below 0.70) never dominates, whatever the provenance.
                if let docID {
                    let weak: [(nodeID: String, aggregate: Float, top: Float, count: Int)] = [(docID, 1.2, 0.55, 2)]
                    NSLog("[RoutingDiag] DOMINANCE weak(top 0.55)→%@ (expect nil)", LibrarianState.dominantReadEntry(ranking: weak, store: self) ?? "nil")
                }

                if let docID {
                    // ── BN3 READ-IN-FULL: HOST 32K reads the WHOLE entry; FM 4K degrades to a
                    // PARTIAL best-passages read, and the packet never exceeds the derived budget.
                    let libHost = LibrarianState()
                    let host = await libHost.debugForceReadPacket(readTargets: [docID], store: self, windowOverride: 32_768)
                    NSLog("[RoutingDiag] HOST read: read=%d skim=%d partial=%@ contextChars=%d fullChars=%d (expect read=1 partial=false, contextChars≥fullChars)",
                          host.receipt.readInFull, host.receipt.skimmed, "\(host.receipt.partial)", host.context.count, docChars)
                    let libFM = LibrarianState()
                    let fmBudget = libFM.askContextCharBudget(windowOverride: 4_096)
                    let fm = await libFM.debugForceReadPacket(readTargets: [docID], store: self, windowOverride: 4_096)
                    let fmOverflow = fm.context.count > fmBudget
                    NSLog("[RoutingDiag] FM 4K read: read=%d partial=%@ contextChars=%d budget=%d overflow=%@ (expect partial=%@, no overflow)",
                          fm.receipt.readInFull, "\(fm.receipt.partial)", fm.context.count, fmBudget, "\(fmOverflow)", docChars > fmBudget ? "true" : "false")

                    // ── BN2 TRIGGER #2 — the question NAMES the entry by title WITHOUT quotes
                    // (punctuation-normalised, word-order-independent) → read(title). Build a
                    // natural naming question from the title's own words.
                    let titleWords = docTitle.lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                        .filter { $0.count >= 3 }.joined(separator: " ")
                    let tmIDs = LibrarianState.titleMatchedEntryIDs(question: "what's in my \(titleWords)?", nodes: nodes)
                    let libT = LibrarianState(); let cT = ChatSession(); libT.selectedScope = .corpus
                    let pt = await libT.debugBuildAskPacket(query: "what's in my \(titleWords)?", store: self, chat: cT)
                    NSLog("[RoutingDiag] TITLE-MATCH (unquoted '%@'): titleMatchedEntryIDs→%@ · mode=%@ read=%d (expect read(title), names the doc)",
                          titleWords, "\(tmIDs.contains(docID))", pt.mode, pt.receipt?.readInFull ?? -1)
                    // BS1 — TOKEN match: only the FIRST TWO title tokens, each PLURALISED, must still
                    // match (proves ≥2-token rule + light stemming — the "lab test results" ↔
                    // "Annual – Lab Tests" fix, which the old whole-phrase subset missed).
                    let firstTwo = docTitle.lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                        .filter { $0.count >= 3 }.prefix(2).map { $0.hasSuffix("s") ? $0 : $0 + "s" }.joined(separator: " ")
                    let tmPartial = LibrarianState.titleMatchedEntryIDs(question: "what do my \(firstTwo) show?", nodes: nodes)
                    NSLog("[RoutingDiag] TITLE-MATCH (2 tokens, pluralised '%@'): matches doc=%@ (expect true — token+stem)",
                          firstTwo, "\(tmPartial.contains(docID))")

                    // ── BN2 PIN + BN4 WORKING SET + follow-up + moved-on (deterministic; pin=title-match).
                    let libP = LibrarianState(); let cP = ChatSession(); libP.selectedScope = .corpus
                    let p1 = await libP.debugBuildAskPacket(query: "Tell me about my entry \"\(docTitle)\".", store: self, chat: cP)
                    NSLog("[RoutingDiag] PIN '%@': mode=%@ read=%d skim=%d workingSet=%@ (expect read, workingSet=[that entry])",
                          docTitle, p1.mode, p1.receipt?.readInFull ?? -1, p1.receipt?.skimmed ?? -1, "\(cP.workingSet == [docID])")
                    let p2 = await libP.debugBuildAskPacket(query: "analyze that document", store: self, chat: cP)
                    NSLog("[RoutingDiag] FOLLOWUP: mode=%@ read=%d workingSetUnchanged=%@ (expect read(followup), no new retrieval)",
                          p2.mode, p2.receipt?.readInFull ?? -1, "\(cP.workingSet == [docID])")
                    let p3 = await libP.debugBuildAskPacket(query: "What have I been thinking about lately?", store: self, chat: cP)
                    NSLog("[RoutingDiag] MOVED-ON: mode=%@ skim=%d workingSetCleared=%@ (expect survey, working set cleared)",
                          p3.mode, p3.receipt?.skimmed ?? -1, "\(cP.workingSet.isEmpty)")

                    // BT3 — the FIRST message of a BRAND-NEW chat. `corpusAware` defaults OFF
                    // (Library mode is opt-in, T-ruled 2026-08) → a first turn sent in General
                    // mode never reaches corpusCandidates → the "I can't access your records"
                    // refusal + no footer T saw 3 builds running. Here we log that default AND
                    // prove that WITH Library on, a fresh chat's FIRST send routes (receipt present).
                    let libN = LibrarianState(); let cN = ChatSession(); libN.selectedScope = .corpus
                    let freshDefault = LibrarianState().corpusAware
                    let turn1 = await libN.debugBuildAskPacket(query: "what do my \(firstTwo) show?", store: self, chat: cN)
                    NSLog("[RoutingDiag] TURN-1 fresh chat: corpusAware default=%@ · library-on first-send mode=%@ read=%d receipt=%@ (expect routes → receipt; default OFF explains the General-mode turn-1 refusal)",
                          "\(freshDefault)", turn1.mode, turn1.receipt?.readInFull ?? -1, turn1.receipt != nil ? "present" : "nil")
                } else {
                    NSLog("[RoutingDiag] no big document loaded — skipped read-in-full/pin checks")
                }
                NSLog("[RoutingDiag] done")
            }
            // Brief BU2 — THE GAUNTLET. Drives the REAL grounded send through the sealed local
            // Host for the golden question set and prints the table. The standing gate.
            if ProcessInfo.processInfo.arguments.contains("-LibrarianGauntlet") {
                await runLibrarianGauntlet()
            }
            // Librarian rebuild — one question through the Ask field's own call, sent away and back by the script.
            if ProcessInfo.processInfo.arguments.contains("-WalkAwayProbe") {
                await runWalkAwayProbe()
            }
            // Fix-up 3 (item 2.1) — T's A6 on the chat on screen: the Private notice, step by step.
            if ProcessInfo.processInfo.arguments.contains("-PrivateNoticeProbe") {
                await runPrivateNoticeProbe()
            }
            // Fix-up 3 (S7, S8) — a server chat on the chat on screen: it remembers; the room fills; a re-read.
            if ProcessInfo.processInfo.arguments.contains("-ServerChatProof") {
                await runServerChatProof()
            }
            // Sweep 2a — the benchmark: cases from a file, any route (Apple Intelligence included), one results.json.
            if ProcessInfo.processInfo.arguments.contains("-LibrarianBench") {
                await runLibrarianBench()
            }
            // Thinking-leak verification matrix (T, 2026-10-03): {qwen3:4b, qwen3:8b, deepseek-r1}
            // × Thinking{off,on} × 3 questions through the REAL turn path — no reasoning trace / no
            // system-prompt echo / citations resolve.
            if ProcessInfo.processInfo.arguments.contains("-LibrarianLeakMatrix") {
                await runLibrarianLeakMatrix()
            }
            // Brief BY — the residency-mode gauntlet (Dynamic/Manual/Always-ready + the idle-eject repro).
            if ProcessInfo.processInfo.arguments.contains("-LibrarianResidencyGauntlet") {
                await runResidencyGauntlet()
            }
            // 4B-vs-8B fair comparison (T, 2026-09-30) — same cases × Thinking off/on × 3 runs +
            // unsupported-claim check. One launch per model via -DebugHostModel.
            if ProcessInfo.processInfo.arguments.contains("-LibrarianCompare") {
                await runLibrarianCompare()
            }
            // Brief U verify (READ-ONLY) — the sample/user SPLIT. Logs the node
            // partition, which collections land in COLLECTIONS vs the sample
            // region, and that the capture picker hides the sample's collections
            // (a user note can't be filed into one). No mutation.
            if ProcessInfo.processInfo.arguments.contains("-SampleSplitDiag") {
                let userCollections = collections.filter { !sampleCollectionIDs.contains($0.id) }.map { $0.id }
                let sampleCollections = collections.filter { sampleCollectionIDs.contains($0.id) }.map { $0.id }
                NSLog("[SplitDiag] total=%d userNodes=%d sampleNodes=%d", nodes.count, userNodes.count, sampleNodeIDs.count)
                NSLog("[SplitDiag] COLLECTIONS(non-sample)=[%@]", userCollections.joined(separator: ", "))
                NSLog("[SplitDiag] SAMPLE region collections=[%@]", sampleCollections.joined(separator: ", "))
                let priority = priorityNodes.filter { isSample($0.id) }.count
                let recents = userNodes.filter { isSample($0.id) }.count
                NSLog("[SplitDiag] sample nodes leaking into Priority=%d Recents/userNodes=%d (expect 0/0)", priority, recents)
                NSLog("[SplitDiag] every collection picker hides %d sample collection(s) → a user note can't be filed into one", sampleCollectionIDs.count)
            }
            // Brief W1 verify (READ-ONLY, no query embed) — derive provenance for
            // every seeded block from its real itemID and log the non-`note` ones
            // (with domain) + a histogram, so the item-kind → provenance mapping is
            // observable without needing cpuOnly BGE on the Simulator.
            if ProcessInfo.processInfo.arguments.contains("-ProvenanceDiag") {
                var hist: [String: Int] = [:]
                for node in nodes {
                    guard let index = await blockIndex(forNodeID: node.id) else { continue }
                    for block in index.blocks {
                        let (kind, domain) = node.blockProvenance(forItemID: block.itemID)
                        hist[kind.rawValue, default: 0] += 1
                        if kind != .note {
                            NSLog("[ProvDiag] %@ — %@ (%@) :: %@", node.title, kind.rawValue,
                                  domain ?? "-", String(block.text.prefix(48)))
                        }
                    }
                }
                NSLog("[ProvDiag] histogram=%@", "\(hist.sorted { $0.key < $1.key })")
                // Brief AA3 — CARD-level (whole-node) provenance, no blocks needed.
                // Verifies `cardProvenance` labels saved-article nodes as collected
                // (incl. the sample's `link_items[].url` shape, not just `item.url`).
                var cardHist: [String: Int] = [:]
                for node in nodes {
                    let (kind, domain) = node.cardProvenance()
                    cardHist[kind.rawValue, default: 0] += 1
                    if kind != .note {
                        NSLog("[ProvDiag] CARD %@ — %@ (%@)", node.title, kind.rawValue, domain ?? "-")
                    }
                }
                NSLog("[ProvDiag] CARD histogram=%@", "\(cardHist.sorted { $0.key < $1.key })")
            }
            // Brief W3 verify — the ONE shared citation pattern `\[(\d{1,2})\]`
            // (chip parser == inline superscript styler). `[237]`/`[12a]` must
            // yield NO indices (→ plain text, no chip, no superscript); `[2] [3]`
            // and `[12]` are chips.
            if ProcessInfo.processInfo.arguments.contains("-CitationRegexDiag") {
                func idx(_ s: String) -> String { "\(CitationReference.citedIndices(in: s).sorted())" }
                NSLog("[CitRegex] [237]=%@ [12a]=%@ [2] [3]=%@ [12]=%@ [2][3][7]=%@",
                      idx("x [237] y"), idx("z [12a] z"), idx("a [2] b [3]"), idx("n [12] n"), idx("r [2][3][7]"))
                // Brief AC1 — the FIVE forms must all parse (deepseek writes lists).
                NSLog("[CitRegex-AC1] [7]=%@ · [1, 2, 7]=%@ · [1,2]=%@ · [7][8]=%@ · [3], [4]=%@",
                      idx("a [7] b"), idx("a [1, 2, 7] b"), idx("a [1,2] b"), idx("a [7][8] b"), idx("a [3], [4] b"))
                // Brief AB3/AC1 — invalid indices stripped INDIVIDUALLY inside a list.
                NSLog("[CitRegex] strip {1,3} of 'See [1] and [9] plus [3].' → '%@'",
                      CitationReference.stripInvalidMarkers(in: "See [1] and [9] plus [3].", valid: [1, 3]))
                NSLog("[CitRegex] strip {} of 'Generic [1][2][3][4][5] answer.' → '%@'",
                      CitationReference.stripInvalidMarkers(in: "Generic [1][2][3][4][5] answer.", valid: []))
                NSLog("[CitRegex-AC1] strip {1,3} of 'x [1, 9, 3] y' → '%@'",
                      CitationReference.stripInvalidMarkers(in: "x [1, 9, 3] y", valid: [1, 3]))
                // Brief AE3 + CH 2026-10-09 — adjacent markers get a superscript comma.
                // "[25][26]" (fused) and "[25, 26]" (list) both → "25,26"; "1990[3]" (a year) → "19903".
                var ae3 = AttributedString("x [25][26] y [25, 26] z 1990[3] w [1][2][3] v")
                CitationReference.styleInlineMarkers(in: &ae3, face: .fallback)  // diagnostic — face irrelevant
                NSLog("[CitRegex-AE3] styled='%@'",
                      String(ae3.characters).replacingOccurrences(of: "\u{2009}", with: "␟"))
                // Brief BH — renumber to ONE number per SOURCE. Two passages of one
                // entry ([3],[12] → nodeID "abc") + one of another ([7] → "def"),
                // cited out of order, must become prose [1] [1] [2] with chips
                // 1=abc, 2=def; an adjacent same-source repeat [3][12] collapses to [1].
                let bhCites: [ChatSession.Message.Citation] = [
                    .init(index: 3,  nodeID: "abc", title: "Annual – Lab Tests", snippet: "a"),
                    .init(index: 12, nodeID: "abc", title: "Annual – Lab Tests", snippet: "b"),
                    .init(index: 7,  nodeID: "def", title: "Other entry",         snippet: "c"),
                ]
                let bh1 = CitationReference.renumberBySource(text: "See [3] and [12] here, also [7].", citations: bhCites)
                NSLog("[CitRegex-BH] in='See [3] and [12] here, also [7].' out='%@' chips=%@",
                      bh1.text, bh1.citations.map { "\($0.index):\($0.nodeID ?? $0.url ?? "?")" }.joined(separator: ","))
                let bh2 = CitationReference.renumberBySource(text: "X [3][12] Y [7] Z.", citations: bhCites)
                NSLog("[CitRegex-BH] fused in='X [3][12] Y [7] Z.' out='%@'", bh2.text)
            }
            // Brief Y Part E verify — search-index coverage + the technology
            // question over the USER's corpus (Corpus scope). The candidate list
            // settles whether Brief W's single-source answer was a PARTIAL INDEX
            // (coverage < total) or RANKING (coverage full, list still lopsided).
            // Needs cpuOnly for the BGE query embed on the Simulator.
            if ProcessInfo.processInfo.arguments.contains("-IndexDiag") {
                await refreshBlockIndexCoverage()
                let cov = blockIndexCoverage
                NSLog("[IndexDiag] coverage current=%d total=%d v%d | userNodes=%d sampleNodes=%d",
                      cov?.current ?? -1, cov?.total ?? -1, BlockEmbeddingService.currentEmbedderVersion,
                      userNodes.count, sampleNodeIDs.count)
                let lib = LibrarianState()
                let chat = ChatSession()
                NSLog("[IndexDiag] --- 'What are my thoughts on technology?' (Corpus scope) ---")
                await lib.debugCorpusRetrieve(query: "What are my thoughts on technology?", store: self, chat: chat)
                NSLog("[IndexDiag] done")
            }
            // Brief AA1 verify — MEASURE the card floor. For 4 broad + 4 narrow
            // probes over the USER's corpus room (Corpus scope), score every card
            // (floor: -1 = unfloored) and log the distribution: query-vector norm
            // (positive control — a ~0 norm means the Sim returned a ZERO embed and
            // the numbers are meaningless), count, top, and how many cards clear a
            // ladder of candidate floors. Broad probes also dump their top 25 titles
            // so "relevant" is eyeball-checkable. Read the log, pick the floor where
            // broad keep ≥ 20 and narrow keep ≤ 8, then bake `cardRelevanceFloor`.
            if ProcessInfo.processInfo.arguments.contains("-CardFloorDiag") {
                let ladder: [Float] = [0.45, 0.48, 0.50, 0.52, 0.54, 0.56, 0.58, 0.60]
                let broad = ["What are my thoughts on technology?",
                             "What are my thoughts on film?",
                             "What is AirPad?",
                             "What have I written about Spanish?"]
                let narrow = ["How much did I spend on my Bolex camera?",
                              "What is the Kuleshov Effect?",
                              "What did I do on New Year's Eve?",
                              "What are my notes about my father?"]
                func probe(_ q: String, kind: String, dumpTop: Bool) async {
                    let qvec = await CardEmbeddingService.shared.embed(q) ?? []
                    var norm: Float = 0; for x in qvec { norm += x * x }; norm = norm.squareRoot()
                    let all = await cardMatches(query: q, scope: .corpus, floor: -1, queryVector: qvec)
                    let scores = all.map { $0.score }.sorted(by: >)
                    func atLeast(_ t: Float) -> Int { scores.filter { $0 >= t }.count }
                    let counts = ladder.map { "\(String(format: "%.2f", $0)):\(atLeast($0))" }.joined(separator: " ")
                    let p50 = scores.isEmpty ? 0 : scores[scores.count / 2]
                    NSLog("[CardFloor] %@ q=\"%@\" qnorm=%.3f scored=%d top=%.3f p50=%.3f | %@",
                          kind, q, norm, scores.count, scores.first ?? 0, p50, counts)
                    if dumpTop {
                        for m in all.prefix(25) {
                            let title = nodes.first { $0.id == m.nodeID }?.title ?? "?"
                            NSLog("[CardFloor]   %.3f  %@", m.score, title)
                        }
                    }
                }
                NSLog("[CardFloor] === BROAD (target: keep >= 20 relevant) ===")
                for q in broad { await probe(q, kind: "BROAD", dumpTop: true) }
                NSLog("[CardFloor] === NARROW (target: keep <= 8) ===")
                for q in narrow { await probe(q, kind: "NARROW", dumpTop: false) }
                NSLog("[CardFloor] done")
            }
            // Brief AA verify — drive the FULL survey pipeline (shape + cards +
            // assembly + S5 log) for the five verify scenarios, WITHOUT the model.
            // The per-turn candidate list lands in the `librarian` Logger category
            // (`turn N · shape=…`); the `[SurveyDiag]` markers below (NSLog) label
            // each scenario. Read #1–#4 from the -CorpusFixture launch and #5 from a
            // FRESH-SEED launch (`-SampleSeedDemo`, where Corpus == the sample).
            // Needs -EmbedCPUOnly on the Simulator.
            if ProcessInfo.processInfo.arguments.contains("-SurveyRetrievalDiag") {
                let sampleScope: CanvasScope = .nodeIDs(sampleNodeIDs)
                // #1 technology (Corpus) then #4 turn 2 carry, same lib/chat.
                let lib1 = LibrarianState(); let chat1 = ChatSession(); lib1.selectedScope = .corpus
                NSLog("[SurveyDiag] --- #1 technology (Corpus) — expect shape=survey, many cards ---")
                await lib1.debugCorpusRetrieve(query: "What are my thoughts on technology?", store: self, chat: chat1)
                NSLog("[SurveyDiag] --- #4 turn2 'which of those are about AI?' (carry — numbers must hold) ---")
                await lib1.debugCorpusRetrieve(query: "Which of those are about AI?", store: self, chat: chat1)
                // #2 Bolex (Sample canvas).
                let lib2 = LibrarianState(); let chat2 = ChatSession(); lib2.selectedScope = sampleScope
                NSLog("[SurveyDiag] --- #2 Bolex (Sample) — expect shape=lookup, passages lead ---")
                await lib2.debugCorpusRetrieve(query: "How much did I spend on my Bolex camera?", store: self, chat: chat2)
                // #3 [entry title] pin (Sample canvas).
                let lib3 = LibrarianState(); let chat3 = ChatSession(); lib3.selectedScope = sampleScope
                NSLog(PrivateCases.text("tce5e239705", "[SurveyDiag] --- #3 '[entry title]' pin (Sample) — expect pin wins, short card list ---"))
                await lib3.debugCorpusRetrieve(query: PrivateCases.text("t5896e1de1e", "What can you tell me about my entry called \"[entry title]\"?"), store: self, chat: chat3)
                // #5 Valarie/film (Corpus) — meaningful only on a FRESH SEED.
                let lib5 = LibrarianState(); let chat5 = ChatSession(); lib5.selectedScope = .corpus
                NSLog("[SurveyDiag] --- #5 'what does Valarie write about film?' (Corpus) — read on FRESH SEED ---")
                await lib5.debugCorpusRetrieve(query: "What does Valarie write about film?", store: self, chat: chat5)
                NSLog("[SurveyDiag] done")
            }
            // Brief AB1 — REPRODUCE the sample-room miss + log the resolved scope
            // per turn. The Librarian sheet seeds `selectedScope` from the host
            // (`ContentView.hostScope`): sampleCanvas → .nodeIDs(sample);
            // canvas/dashboard/entry → .corpus; collectionCanvas(id) → .collection(id).
            // The bug T hit in the SAMPLE room: a scope of `.corpus` resolves to the
            // USER room once a sample is seeded, and a SAMPLE-collection miss retries
            // into the USER corpus. This runs the French question at each and the S5
            // log now prints `scope=…` (the resolved room). Needs -EmbedCPUOnly.
            if ProcessInfo.processInfo.arguments.contains("-ScopeReproDiag") {
                let q = "What do I have on learning French?"
                NSLog("[ScopeRepro] hostScope: sampleCanvas→nodeIDs:%d · canvas/dashboard/entry→corpus(→%@ room) · collectionCanvas(id)→collection:id",
                      sampleNodeIDs.count, (sampleLibraryPresent && !userNodes.isEmpty) ? "user" : "sample")
                // A) .corpus — what the Dashboard / user canvas / entry open with. On a
                // seeded install with user notes this IS the user room → the French MISS.
                let a = LibrarianState(); let ca = ChatSession(); a.selectedScope = .corpus
                NSLog("[ScopeRepro] --- A) scope=.corpus (Dashboard/canvas/entry default) — expect USER room, French MISS ---")
                await a.debugCorpusRetrieve(query: q, store: self, chat: ca)
                // B) .nodeIDs(sample) — what the SAMPLE canvas opens with. Correct room.
                let b = LibrarianState(); let cb = ChatSession(); b.selectedScope = .nodeIDs(sampleNodeIDs)
                NSLog("[ScopeRepro] --- B) scope=.nodeIDs(sample) (sampleCanvas default) — expect sample French cards ---")
                await b.debugCorpusRetrieve(query: q, store: self, chat: cb)
                // C) a SAMPLE collection — observe the collection-miss retry. If the
                // sample's passages are absent (device: no blocks.json / BUG 41) the
                // <0.60 miss retries into the USER corpus (a room crossing). On the
                // fixture the sample HAS blocks, so this shows the non-leaking case.
                if let fr = collections.first(where: { sampleCollectionIDs.contains($0.id) && $0.name.lowercased().contains("french") }) {
                    let c = LibrarianState(); let cc = ChatSession(); c.selectedScope = .collection(fr.id)
                    NSLog("[ScopeRepro] --- C) scope=.collection(%@)[sample] — watch for a retry into the USER corpus ---", fr.id)
                    await c.debugCorpusRetrieve(query: q, store: self, chat: cc)
                } else {
                    NSLog("[ScopeRepro] (no sample French collection found for C)")
                }
                // D) AB3 empty branch over a LARGE room — BGE anisotropy floods
                // ≥floor cards for any string, so a 224-note corpus is NOT empty by
                // the count rule (expect empty=false; the scope fix, not the empty
                // prompt, is what fixes a wrong-room miss).
                let d = LibrarianState(); let cd = ChatSession(); d.selectedScope = .corpus
                NSLog("[ScopeRepro] --- D) gibberish over .corpus (224) — expect empty=FALSE (anisotropy floods cards) ---")
                await d.debugCorpusRetrieve(query: "xzqf plorktangle vurnbelsplat quomby", store: self, chat: cd)
                // E) AB3 empty branch positive control — a genuinely SMALL room
                // (2 nodes) + off-topic query → < 3 cards, no passages → empty=TRUE.
                let e = LibrarianState(); let ce = ChatSession(); e.selectedScope = .nodeIDs(Set(sampleNodeIDs.prefix(2)))
                NSLog("[ScopeRepro] --- E) gibberish over a 2-node room — expect empty=TRUE ---")
                await e.debugCorpusRetrieve(query: "xzqf plorktangle vurnbelsplat quomby", store: self, chat: ce)
                // F) AC2 — the user-room miss T reported on device (build C). Canvas,
                // Dashboard, and entry ALL open with hostScope=.corpus (→ user room),
                // so one probe covers all three. Report scope/empty/shape/counts: if the
                // fixture returns cards (no miss), the device cause is the MODEL or the
                // [n]-list rendering (AC1), NOT retrieval — STOP + wait for T's log.
                let f = LibrarianState(); let cf = ChatSession(); f.selectedScope = .corpus
                NSLog("[ScopeRepro] --- F) AC2 'What is my thinking on technology?' over .corpus (canvas/dashboard/entry) ---")
                await f.debugCorpusRetrieve(query: "What is my thinking on technology?", store: self, chat: cf)
                NSLog("[ScopeRepro] done")
            }
            // Brief AC5 — resolve the pinned transcripts' [n] citations to sample
            // node ids: run each question at scope=nodeIDs(sample) and log
            // number → nodeID · title. Cross-check the French numbering against T's
            // device chip list; map 10/17 + Silent Hill + coffee by position.
            if ProcessInfo.processInfo.arguments.contains("-PinResolveDiag") {
                let scope: CanvasScope = .nodeIDs(sampleNodeIDs)
                let qs = ["What do I have on learning French?",
                          "What can you tell me about my entry called \"Silent Hill 2's fog\"?",
                          "How did coffee spread out of Ethiopia?"]
                for q in qs {
                    let lib = LibrarianState()
                    let cands = await lib.debugNumberedCandidates(query: q, scope: scope, store: self)
                    NSLog("[PinResolve] === %@ (%d cand) ===", q, cands.count)
                    for (n, id) in cands {
                        let title = nodes.first { $0.id == id }?.title ?? "?"
                        NSLog("[PinResolve]   [%d] %@ :: %@", n, id, title)
                    }
                }
                NSLog("[PinResolve] done")
            }
            // Brief AD2 verify — the banner classifier: a genuine can't-connect →
            // "offline"; a timeout / mid-flight drop / HTTP status → its OWN message
            // (never "offline"). Plus the AD `<think>` strip (CoT never a citation).
            if ProcessInfo.processInfo.arguments.contains("-ThinkBannerDiag") {
                func banner(_ e: Error) -> String { ChatSession.humanError(for: e) }
                NSLog("[ThinkBanner] cannotConnectToHost → %@", banner(URLError(.cannotConnectToHost)))
                NSLog("[ThinkBanner] notConnectedToInternet → %@", banner(URLError(.notConnectedToInternet)))
                NSLog("[ThinkBanner] timedOut → %@", banner(URLError(.timedOut)))
                NSLog("[ThinkBanner] networkConnectionLost → %@", banner(URLError(.networkConnectionLost)))
                NSLog("[ThinkBanner] HTTP 500 → %@", banner(ModelRouter.RouterError.ollamaHTTPError(path: "v1/chat/completions", status: 500, body: "internal error\n<html>oops</html>")))
                NSLog("[ThinkBanner] HTTP 530 → %@", banner(ModelRouter.RouterError.ollamaHTTPError(path: "v1/chat/completions", status: 530, body: "<!DOCTYPE html><title>error</title>")))
                let stripped = ChatSession.stripThinkTags("<think>secret reasoning citing [9]</think>The real answer [1].")
                NSLog("[ThinkBanner] stripThink → '%@' | cited=%@", stripped, "\(CitationReference.citedIndices(in: stripped).sorted())")
                NSLog("[ThinkBanner] done")
            }
            // ★ CH-B — a request that CONNECTED but got no answer in time must not read "offline";
            // a refused connection must. Real requests through the real wrap (`transportError`):
            // `-TransportBannerSelfTest <stalled url> <closed url>` (a stub that accepts and never
            // answers; a port with nothing listening).
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-TransportBannerSelfTest"),
               i + 2 < ProcessInfo.processInfo.arguments.count {
                let args = ProcessInfo.processInfo.arguments
                Task {
                    let offline = ChatSession.humanError(for: URLError(.cannotConnectToHost))
                    let stalled = await ModelRouter.debugTransportBanner(url: args[i + 1], timeout: 3)
                    let closed = await ModelRouter.debugTransportBanner(url: args[i + 2], timeout: 3)
                    let ok1 = stalled != offline && stalled != "no error"
                    let ok2 = closed == offline
                    NSLog("[TransportBannerSelfTest] stalled → %@ (%@)", stalled, ok1 ? "ok" : "WRONG")
                    NSLog("[TransportBannerSelfTest] closed → %@ (%@)", closed, ok2 ? "ok" : "WRONG")
                    NSLog("[TransportBannerSelfTest] %@ (%d/2)", ok1 && ok2 ? "PASS" : "FAIL", (ok1 ? 1 : 0) + (ok2 ? 1 : 0))
                }
            }
            // Brief AF3 verify — the app-owned no-key web-search state, headless:
            // (1) the search-intent matcher fires on the brief's five cues and NOT on
            // an ordinary question; (2) with no Brave key, the no-key notice adds a
            // user turn + ONE assistant line carrying the Settings link, makes NO
            // model call, and leaves the session idle. Pure logic — no network.
            if ProcessInfo.processInfo.arguments.contains("-WebSearchKeyDiag") {
                func expect(_ cond: Bool, _ label: String) {
                    NSLog("[WebKeyDiag] %@ %@", cond ? "PASS" : "FAIL", label)
                }
                let positives = ["search for the news", "can you look up the weather",
                                 "what's the latest on the election", "today's news please",
                                 "what's the current bitcoin price"]
                let negatives = ["explain photosynthesis", "write me a haiku about rain",
                                 "what is 2 + 2"]
                for q in positives { expect(LibrarianState.looksLikeSearchIntent(q), "intent+ \(q)") }
                for q in negatives { expect(!LibrarianState.looksLikeSearchIntent(q), "intent- \(q)") }
                // Brief AI4 — the broadened current-information cue set fires on the new
                // cues (weather / price / score / who won / what happened) and NOT on a
                // library-scoped or coding question.
                let ai4Positives = ["who won the game last night", "what's the weather today",
                                    "what happened at the summit", "the score of the match",
                                    "look up the price of gold"]
                for q in ai4Positives { expect(LibrarianState.looksLikeSearchIntent(q), "AI4 intent+ \(q)") }
                let ai4Negatives = ["summarise my notes on stoicism", "how do I write a for loop"]
                for q in ai4Negatives { expect(!LibrarianState.looksLikeSearchIntent(q), "AI4 intent- \(q)") }
                // Brief AI4 refusal guard — the trained "no live web" reflex is detected,
                // a genuine answer is not (so a real search result never triggers a retry).
                let refusals = ["I don't have real-time data about that.",
                                "As of my training data, I can't access the internet.",
                                "I cannot browse the web to check current prices."]
                for r in refusals { expect(ChatSession.looksLikeWebRefusal(r), "refusal+ \(r)") }
                let nonRefusals = ["The UN Security Council met today and passed a resolution [1].",
                                   "Paris is the capital of France."]
                for r in nonRefusals { expect(!ChatSession.looksLikeWebRefusal(r), "refusal- \(r)") }
                NSLog("[WebKeyDiag] hasKey=%@ (expect false on a fresh sim)", "\(WebSearchBackend.hasKey)")
                let cs = ChatSession()
                cs.appendWebSearchKeyNotice(userText: "search for today's headlines")
                expect(cs.messages.count == 2, "notice adds exactly user+assistant (no model turn)")
                expect(cs.isStreaming == false, "session stays idle (no model call)")
                expect(cs.messages.first?.role == .user, "first turn is the user's query")
                let reply = cs.messages.last
                expect(reply?.role == .assistant, "second turn is the app reply")
                expect(reply?.text.contains("airpad-settings://websearch") == true, "reply carries the Settings tap link")
                expect(reply?.text.contains("Brave Search key") == true, "reply names the missing Brave key")
                NSLog("[WebKeyDiag] done")
            }
            // Brief AH2 verify — carry-forward is keyed to the chat id, so a NEW chat
            // (what a room change starts) begins with an EMPTY candidate carry:
            // candidates can never cross rooms. Seed a carry for chat A, then read it
            // back for A (carries) and for a fresh chat B (empty). Pure logic.
            if ProcessInfo.processInfo.arguments.contains("-RoomChatDiag") {
                func expect(_ cond: Bool, _ label: String) {
                    NSLog("[RoomChatDiag] %@ %@", cond ? "PASS" : "FAIL", label)
                }
                let lib = LibrarianState()
                let chatA = UUID()
                let chatB = UUID()
                lib.debugSeedCarry(count: 5, chatID: chatA)
                expect(lib.debugCarriedCount(forChatID: chatA) == 5, "same chat keeps its carry (5)")
                expect(lib.debugCarriedCount(forChatID: chatB) == 0, "a NEW chat (new room) starts with empty carry")
                NSLog("[RoomChatDiag] done")
            }
            // Brief AJ4 / build K — the SEALED room-scoped tag edit, on a FIXTURE
            // CLONE (fabricated nodes; `self` / the real container is NEVER touched).
            // Proves all four cases (delete/rename × user-only/shared) and that ZERO
            // Sample Library entries change. `TagRoomEdit` is the SAME pure core the
            // store's delete/rename call.
            if ProcessInfo.processInfo.arguments.contains("-TagCrudDiag") {
                func expect(_ c: Bool, _ l: String) { NSLog("[TagCrudDiag] %@ %@", c ? "PASS" : "FAIL", l) }
                let ep = Date(timeIntervalSince1970: 1_700_000_000)
                func fnode(_ id: String, _ tags: [String]) -> Node {
                    Node(id: id, createdAt: ep, updatedAt: ep, title: id, summary: "", tags: tags)
                }
                let sampleIDs: Set<String> = ["s1", "s2"]
                // "coffee" = user-only; "film" = shared (user u1 + sample s1).
                let fixture = [fnode("u1", ["coffee", "film"]), fnode("u2", ["coffee"]),
                               fnode("s1", ["film"]), fnode("s2", ["horror"])]
                let sampleBefore = fixture.filter { sampleIDs.contains($0.id) }.map { $0.tags }
                func sampleAfter(_ ns: [Node]) -> [[String]] { ns.filter { sampleIDs.contains($0.id) }.map { $0.tags } }
                func tagsOf(_ ns: [Node], _ id: String) -> [String] { ns.first { $0.id == id }?.tags ?? [] }

                let d1 = TagRoomEdit.delete(tagName: "coffee", from: fixture, sampleIDs: sampleIDs)
                expect(Set(d1.changedUserIDs) == ["u1", "u2"], "delete user-only: u1,u2 changed")
                expect(d1.keepVocabulary == false, "delete user-only: Tag dropped (now unused)")
                expect(!tagsOf(d1.nodes, "u1").contains("coffee"), "delete user-only: coffee gone from u1")
                expect(sampleAfter(d1.nodes) == sampleBefore, "delete user-only: ZERO sample entries changed")

                let d2 = TagRoomEdit.delete(tagName: "film", from: fixture, sampleIDs: sampleIDs)
                expect(d2.changedUserIDs == ["u1"], "delete shared: only u1 changed")
                expect(d2.keepVocabulary == true, "delete shared: Tag KEPT for the sample")
                expect(sampleAfter(d2.nodes) == sampleBefore, "delete shared: ZERO sample entries changed")

                let r1 = TagRoomEdit.rename(old: "coffee", to: "brew", in: fixture, sampleIDs: sampleIDs)
                expect(Set(r1.changedUserIDs) == ["u1", "u2"], "rename user-only: u1,u2 changed")
                expect(r1.shared == false, "rename user-only: rename-in-place (not shared)")
                expect(tagsOf(r1.nodes, "u1").contains("brew") && !tagsOf(r1.nodes, "u1").contains("coffee"), "rename user-only: coffee→brew on u1")
                expect(sampleAfter(r1.nodes) == sampleBefore, "rename user-only: ZERO sample entries changed")

                let r2 = TagRoomEdit.rename(old: "film", to: "cinema", in: fixture, sampleIDs: sampleIDs)
                expect(r2.changedUserIDs == ["u1"], "rename shared: only u1 changed")
                expect(r2.shared == true, "rename shared: SPLIT (sample keeps old name)")
                expect(tagsOf(r2.nodes, "u1").contains("cinema"), "rename shared: u1 now 'cinema'")
                expect(tagsOf(r2.nodes, "s1") == ["film"], "rename shared: sample s1 still 'film'")
                expect(sampleAfter(r2.nodes) == sampleBefore, "rename shared: ZERO sample entries changed")

                // BATCH delete {coffee (user-only), film (shared)} — u1 carries BOTH,
                // so it must be written ONCE; u2 carries coffee. film's Tag survives
                // (sample s1); coffee's does not.
                let b = TagRoomEdit.delete(tagNames: ["coffee", "film"], from: fixture, sampleIDs: sampleIDs)
                expect(Set(b.changedUserIDs) == ["u1", "u2"] && b.changedUserIDs.count == 2, "batch: u1,u2 each written once (u1 had both)")
                expect(tagsOf(b.nodes, "u1").isEmpty, "batch: u1 lost both coffee+film")
                expect(b.keepVocabulary["coffee"] == false && b.keepVocabulary["film"] == true, "batch: coffee dropped, film kept (sample)")
                expect(sampleAfter(b.nodes) == sampleBefore, "batch: ZERO sample entries changed")
                NSLog("[TagCrudDiag] done")
            }
            // Pre-build-L integration check — run the REAL store methods against a
            // SCRATCH COPY of T's library (`-CorpusFixture` root) + the seeded Sample
            // Library, in three phases so the shell can diff the on-disk files between
            // launches + confirm persistence. GUARDED to the corpus-fixture scratch so
            // it can NEVER touch iCloud or a real container.
            let tfKind = await service.storageDiagnostic().kind
            if tfKind == "corpus-fixture" {
                let ep0 = Date(timeIntervalSince1970: 1_700_000_000)
                if ProcessInfo.processInfo.arguments.contains("-TFSeed") {
                    await addSampleLibrary()   // Sample Library brings coffee / film / … tags
                    func inject(_ id: String, _ tag: String) async {
                        let n = Node(id: id, createdAt: ep0, updatedAt: ep0, title: id, summary: "", tags: [tag])
                        try? await service.saveNode(n)
                        if !nodes.contains(where: { $0.id == id }) { nodes.append(n) }
                    }
                    await inject("ccfx-user-del", "ccfx_useronly_del")   // user-only
                    await inject("ccfx-user-ren", "ccfx_useronly_ren")   // user-only
                    await inject("ccfx-shared-del", "coffee")            // shared w/ sample
                    await inject("ccfx-shared-ren", "film")              // shared w/ sample
                    await inject("ccfx-batch-a", "ccfx_batch_a")         // batch, user-only
                    await inject("ccfx-batch-b", "horror")               // batch, shared w/ sample
                    for name in ["ccfx_useronly_del", "ccfx_useronly_ren", "ccfx_batch_a"] where !tags.contains(where: { $0.name == name }) {
                        tags.append(Tag(id: UUID(), name: name, colorHex: "#1B59C2", createdAt: ep0, useCount: 0))
                    }
                    await persistTags()
                    NSLog("[TF] seeded — userNodes=%d sampleNodes=%d coffeeInSample=%@ filmInSample=%@",
                          userNodes.count, sampleNodeIDs.count,
                          "\(nodes.contains { isSample($0.id) && $0.tags.contains("coffee") })",
                          "\(nodes.contains { isSample($0.id) && $0.tags.contains("film") })")
                    NSLog("[TF] seed done")
                }
                if ProcessInfo.processInfo.arguments.contains("-TFRun") {
                    func tag(_ n: String) -> Tag? { tags.first { $0.name == n } }
                    if let t = tag("ccfx_useronly_del") { let c = await deleteTagInUserRoom(t); NSLog("[TF] delete user-only → %d user entries; tagGone=%@", c, "\(!tags.contains { $0.name == "ccfx_useronly_del" })") }
                    if let t = tag("coffee") { let c = await deleteTagInUserRoom(t); NSLog("[TF] delete shared 'coffee' → %d user entries; tagKept=%@", c, "\(tags.contains { $0.name == "coffee" })") }
                    if let t = tag("ccfx_useronly_ren") { let c = await renameTagInUserRoom(t, to: "ccfx_renamed"); NSLog("[TF] rename user-only → %d user entries; renamed=%@", c, "\(tags.contains { $0.name == "ccfx_renamed" } && !tags.contains { $0.name == "ccfx_useronly_ren" })") }
                    if let t = tag("film") { let c = await renameTagInUserRoom(t, to: "ccfx_cinema"); NSLog("[TF] rename shared 'film'→'ccfx_cinema' → %d user entries; filmKept=%@ cinemaMade=%@", c, "\(tags.contains { $0.name == "film" })", "\(tags.contains { $0.name == "ccfx_cinema" })") }
                    let batch = [tag("ccfx_batch_a"), tag("horror")].compactMap { $0 }
                    let bres = await deleteTagsInUserRoom(batch)
                    NSLog("[TF] BATCH delete {ccfx_batch_a, horror} → %d user entries, %d tags removed; horrorKept=%@ batchAgone=%@", bres.entries, bres.tagsRemoved, "\(tags.contains { $0.name == "horror" })", "\(!tags.contains { $0.name == "ccfx_batch_a" })")
                    NSLog("[TF] run done")
                }
                if ProcessInfo.processInfo.arguments.contains("-TFCheck") {
                    func tg(_ id: String) -> String { (nodes.first { $0.id == id }?.tags ?? []).joined(separator: ",") }
                    NSLog("[TF] CHECK user-del=[%@] (want empty) · user-ren=[%@] (want ccfx_renamed)", tg("ccfx-user-del"), tg("ccfx-user-ren"))
                    NSLog("[TF] CHECK shared-del=[%@] (want empty) · shared-ren=[%@] (want ccfx_cinema)", tg("ccfx-shared-del"), tg("ccfx-shared-ren"))
                    NSLog("[TF] CHECK batch-a=[%@] (want empty) · batch-b=[%@] (want empty)", tg("ccfx-batch-a"), tg("ccfx-batch-b"))
                    NSLog("[TF] CHECK vocab coffee=%@ film=%@ cinema=%@ renamed=%@ useronly_del=%@",
                          "\(tags.contains { $0.name == "coffee" })", "\(tags.contains { $0.name == "film" })",
                          "\(tags.contains { $0.name == "ccfx_cinema" })", "\(tags.contains { $0.name == "ccfx_renamed" })",
                          "\(tags.contains { $0.name == "ccfx_useronly_del" })")
                    NSLog("[TF] check done")
                }
            }
            #endif
            // THE TAG PRODUCER — Step 0 (ws-lever.md). READ-ONLY corpus diagnostic
            // (folksonomy coverage / recurrence / long tail / fragmentation / tag
            // overlap + BGE-micro cosine calibration). Writes NOTHING to the corpus.
            if ProcessInfo.processInfo.arguments.contains("-FolksonomyDiagnostic") {
                // Log line-by-line — a single NSLog truncates at the ~1KB os_log limit.
                Task {
                    let report = await FolksonomyDiagnostic.run(store: self)
                    for line in report.split(separator: "\n", omittingEmptySubsequences: false) {
                        NSLog("[FolkDiag] %@", String(line))
                    }
                }
            }
            // `-OpenCardView` — open Card View directly so the card surface is
            // reachable in the Simulator without driving the view-switcher menu.
            if ProcessInfo.processInfo.arguments.contains("-OpenCardView") {
                var s = filterState(for: .corpus)
                s.viewMode = .grid
                setFilterState(s, for: .corpus)
            }
            // live-19 (3a) — `-OpenListView`: the List surface directly.
            if ProcessInfo.processInfo.arguments.contains("-OpenListView") {
                var s = filterState(for: .corpus)
                s.viewMode = .list
                setFilterState(s, for: .corpus)
            }
            // Brief AS — `-OpenMap` opens the Map (System Graph) directly for headless verification
            // (comp render + the layer-export harness), without driving the view-switcher menu.
            if ProcessInfo.processInfo.arguments.contains("-OpenMap") {
                var s = filterState(for: .corpus)
                s.viewMode = .systemGraph
                setFilterState(s, for: .corpus)
            }
            if ProcessInfo.processInfo.arguments.contains("-FieldFixtureNode") {
                let defs = FieldValueSelfTest.fixtureDefinitions()
                fieldDefinitions = defs
                nodes.insert(FieldValueSelfTest.fixtureNode(defs: defs), at: 0)
            }
            #endif
        } catch {
            print("[CorpusStore] Load error: \(error)")
            libraryOpened()   // library presence: nothing more is coming from this load
        }
        // Load corpus index if available (graceful fallback to empty on first run)
        if let loadedIndex = try? await service.loadCorpusIndex() {
            noteNewerFormat(refused: false)   // 1.0r S0
            // SB137 Stage A — first launch on schema v2: back up the v1 index and
            // bump version. The neighborhoodCache stays nil, so the immediately-
            // following refreshNeighborhoods() runs a full re-cluster against
            // the lift-weighted edge weights + isolate routing.
            if loadedIndex.version < CorpusIndex.currentVersion {
                print("[CorpusStore][SB137] Upgrading corpus_index from v\(loadedIndex.version) → v\(CorpusIndex.currentVersion); writing pre-stageA backup")
                try? await service.backupCorpusIndexForStageAUpgrade()
                var upgraded = loadedIndex
                upgraded.version = CorpusIndex.currentVersion
                corpusIndex = upgraded
                // Schema upgrade forces a full re-cluster: leave the cache nil
                // so the deferred cold path (below) recomputes off the launch
                // path against the Stage A edge weights.
            } else {
                corpusIndex = loadedIndex
                // Rehydrate the in-memory neighborhood cache from the persisted
                // index so an unchanged corpus hits the fingerprint early-return
                // in refreshNeighborhoods() — no Louvain, no layout, no FM on
                // the launch path.
                rehydrateNeighborhoodCacheFromIndex()
            }
        }
        // Generate initial Über-node clusters
        refreshUberNodeClusters()
        // Generate initial neighborhoods. When the rehydrated cache already
        // matches the corpus this early-returns cheaply; when the cache is
        // genuinely cold/stale the heavy path (Louvain + layout + FM naming)
        // is deferred off the launch/first-paint path.
        scheduleInitialNeighborhoodRefresh()
        // SB139 Stage 1 — relabel pre-split `embedder_error` records. The
        // original implementation conflated two cases under one reason; if the
        // node has any vectors, the failure was on the FM side, not the
        // embedder load. One-time, idempotent migration.
        migrateEmbedderErrorLabels()
        // ws-lever.md § C4b — one-time tag de-duplication (AI Ethics twin +
        // any case-only collisions). Idempotent, run-once flagged; a
        // collision-free corpus is a no-op. Runs before the substrate mean
        // recompute below — it only rewrites tag strings, never vectors.
        await dedupeTagsIfNeeded()
        // SB139 Stage 1 — recompute substrate corpus means from whatever
        // vectors landed in storage. Cheap (one pass over nodes) and avoids
        // persisting means to disk. Skipped silently if iOS < 17.
        SubstrateService.shared.recomputeMeans(from: nodes)
        // SB139 Stage 2 — first surface for substrate-driven threads.
        // Means must be fresh first; that's the line above.
        refreshSubstrateThreadCandidates()
        // SB139 Stage 4c1 — substrate-as-baseline: load any saved UMAP fit
        // from disk and cluster it on the way in so the canvas sees a
        // placed corpus on first paint. Auto-fit when no model exists yet
        // is triggered by CanvasView on appear (not here — load() must not
        // block on a synchronous fit).
        do {
            _ = try SubstrateLayoutService.shared.load()
        } catch {
            print("[CorpusStore] Substrate model load error: \(error)")
        }
        // Process any nodes that were captured by the share extension (no AI ran at capture time)
        await scanForUnprocessedNodes()
        // 1.1-C (C1) — the share sheet's "Existing entry" records waited for the Library (the import above ran first).
        await importFromAppGroupInbox()
    }

    /// 1.1-C (C1) — set once `load()` has the Library in memory; an append record waits for it.
    private var libraryLoaded = false
    /// Library presence (2026-12-16) — true from launch until the first load of the library has finished (or failed):
    /// an empty list in that time means "not read yet", not "no entries", so the empty states say the library is
    /// opening instead of "Nothing yet" / "Add one!" (T: "are my entries ACTUALLY on my phone or not?").
    private(set) var libraryOpening = true
    /// The library has opened (its entries are in the store, or nothing is coming): the places stop saying "Opening your
    /// library…", and the launch hand-off (2026-12-16) steps aside in the same turn.
    private func libraryOpened() {
        libraryOpening = false
        LaunchHandoff.shared.libraryOpened()
    }
    #if DEBUG
    /// Review fix fx3 #6 — the fx3p rows put the store back in "opening" for a moment (the sweep must wait for it).
    func debugSetLibraryOpening(_ v: Bool) { libraryOpening = v }
    #endif

    // MARK: - Brief BU2 — THE LIBRARIAN GAUNTLET (the standing gate)

    #if DEBUG
    /// live-6 (4a) — T-library expectations (his titles, lab values, note facts) live OUTSIDE the repo in
    /// `~/.airpad-private/librarian-cases.json` (on the Mac; the Simulator reads it via SIMULATOR_HOST_HOME,
    /// or pass `-PrivateCases <path>`). Without it, a T-library row runs with its placeholder text and no facts,
    /// so it cannot pass — the log says why. The repo keeps placeholders only.
    enum PrivateCases {
        private static let table: [String: Any] = {
            let args = ProcessInfo.processInfo.arguments
            let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
            let path = args.firstIndex(of: "-PrivateCases").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
                ?? home + "/.airpad-private/librarian-cases.json"
            guard let data = FileManager.default.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                NSLog("[PrivateCases] none at %@ — T-library rows use placeholders and cannot pass", path)
                return [:]
            }
            return obj
        }()
        static func text(_ key: String, _ placeholder: String) -> String {
            (table["text"] as? [String: String])?[key] ?? placeholder
        }
        static func facts(_ key: String) -> [[String]] {
            (table["facts"] as? [String: [[String]]])?[key] ?? []
        }
    }

    /// Brief BU2 — the eval gauntlet. Runs the golden question set through the **REAL** turn path
    /// (`LibrarianState.groundedSend` → `ChatSession.send` → `ModelRouter.streamHost` → sealed E2E →
    /// the local `airpad-host` → Ollama/Qwen3) on the fixture clone of T's library, and prints one
    /// table row per case: route, entries read/skimmed, packet chars, receipt, chips, the BU1
    /// invariants, and an ANSWER CHECK (required facts present / forbidden claims absent).
    ///
    /// This exists because every prior brief verified an internal DECISION and shipped a build that
    /// failed on the real path. A case passes only when the delivered ANSWER is right — not when
    /// routing "chose" correctly. Pair with the Host's `--observe` log (`chat→ollama …` +
    /// `chat done … prompt_eval=… truncated=…`) for the Host-side half of the invariants.
    ///
    /// Thinking-leak verification matrix (T, 2026-10-03). Drives the REAL turn path
    /// (`groundedSend → ChatSession.send → ModelRouter.streamHost → Host → Ollama`) for every cell of
    /// {qwen3:4b, qwen3:8b, deepseek-r1} × Thinking{off,on} × 3 questions, and grades the DELIVERED answer:
    /// (1) no reasoning trace (no `<think>`/`</think>` + no reasoning-preamble markers), (2) no verbatim
    /// system-prompt echo, (3) citations resolve (every `[n]` has a source chip; every corpus chip → a real
    /// node). `userPickedHostModel` routes each row to its model (Ollama loads on demand). The Host's
    /// `--observe` log is the authority on which model actually answered.
    /// Launch: `-CorpusFixture <clone> -EmbedCPUOnly -LibrarianLeakMatrix -DebugHostURL … -DebugHostSecret … -DebugHostPubKey …`
    func runLibrarianLeakMatrix() async {
        NSLog("[LeakMatrix] START provider=%@ window=%d corpusNodes=%d", "\(ModelRouter.active)", ModelRouter.contextWindowTokens, nodes.count)
        guard case .host = ModelRouter.active else {
            NSLog("[LeakMatrix] ABORT — provider is NOT .host. Pass -DebugHostURL/-DebugHostSecret/-DebugHostPubKey so the REAL sealed Host path is exercised.")
            NSLog("[LeakMatrix] done"); return
        }
        let nodeIDs = Set(nodes.map { $0.id })
        var models = ["qwen3:4b", "qwen3:8b", "deepseek-r1:latest"]
        // `-MatrixModel <tag>` runs just one model's rows, so the caller can control Host residency
        // externally (resolveActiveModelName PREFERS the resident model, so each model must be made
        // resident on its own run — eject the others, let row 1 load this one).
        if let mi = ProcessInfo.processInfo.arguments.firstIndex(of: "-MatrixModel"),
           mi + 1 < ProcessInfo.processInfo.arguments.count {
            models = [ProcessInfo.processInfo.arguments[mi + 1]]
        }
        let questions: [(id: String, q: String)] = [
            ("Q1-grounded",    "What do my lab test results reveal?"),
            ("Q2-connections", "What connections do you find between my ideas?"),
            ("Q3-general",     "What is the capital of France?"),
        ]
        // Reasoning-leak markers — TIGHT (a clean answer addressed to the user never narrates these).
        let leakMarkers = ["<think>", "</think>", "we are given", "we are done", "the user asked",
            "the user just asked", "the user is asking", "okay, the user", "first, the user",
            "let me reconsider", "let me think through", "chain of thought", "the system prompt",
            "the instructions say", "i need to answer the"]

        let librarian = LibrarianState()
        librarian.selectedScope = .corpus
        librarian.corpusAware = true
        var rows: [String] = ["| model | thinking | question | result | detail |", "|---|---|---|---|---|"]
        var pass = 0, total = 0

        for model in models {
            ModelRouter.userPickedHostModel = model
            for think in [false, true] {
                for tc in questions {
                    total += 1
                    let chat = ChatSession()
                    chat.thinkEnabled = think
                    let t0 = Date()
                    await librarian.groundedSend(query: tc.q, store: self, chat: chat)
                    let plan = librarian.debugLastTurn
                    let msg = chat.messages.last { $0.role == .assistant }
                    let answer = msg?.text ?? ""
                    let lower = answer.lowercased()
                    let secs = Int(Date().timeIntervalSince(t0))

                    var fails: [String] = []
                    if answer.isEmpty { fails.append("EMPTY (\(chat.lastError ?? "no error"))") }
                    // (1) no reasoning trace
                    for m in leakMarkers where lower.contains(m) { fails.append("leak:'\(m)'") }
                    // (2) no verbatim system-prompt echo (any ≥40-char prompt line appearing in the answer)
                    if let sp = plan?.systemPrompt, !answer.isEmpty {
                        for line in sp.split(whereSeparator: { $0.isNewline }) {
                            let s = line.trimmingCharacters(in: .whitespaces)
                            if s.count >= 40, answer.contains(s) { fails.append("sysprompt-echo:\"\(s.prefix(32))…\""); break }
                        }
                    }
                    // (3) citations resolve
                    let chips = msg?.citations ?? []
                    let chipIdx = Set(chips.map { $0.index })
                    for n in CitationReference.citedIndices(in: answer) where !chipIdx.contains(n) {
                        fails.append("cite[\(n)]→no chip")
                    }
                    for ch in chips { if let nid = ch.nodeID, !nodeIDs.contains(nid) { fails.append("chip[\(ch.index)]→missing node") } }
                    // (3b) NO bare `E<n>` entry labels in prose — the model must cite with [n], not "E6"/"E7-E9"
                    // (the field bug: the packet used [E<n>] labels and qwen3:4b wrote bracket-less E6/E10).
                    if answer.range(of: #"\bE\d"#, options: .regularExpression) != nil {
                        fails.append("bare E<n> label in prose (must be [n])")
                    }
                    // (3c) a grounded answer (read/survey) must actually cite at least one entry
                    let rt = plan?.mode ?? ""
                    if (rt == "read" || rt == "survey"), !answer.isEmpty, chips.isEmpty {
                        fails.append("grounded(\(rt)) answer cited 0 entries")
                    }

                    let ok = fails.isEmpty
                    if ok { pass += 1 }
                    let detail = ok ? "clean · \(secs)s · route=\(plan?.mode ?? "?") · \(chips.count) chips" : fails.joined(separator: "; ")
                    rows.append("| \(model) | think=\(think ? "on" : "off") | \(tc.id) | \(ok ? "✅ PASS" : "❌ FAIL") | \(detail) |")
                    NSLog("[LeakMatrix] %@ think=%@ %@ -> %@ | %@ | answer[:90]=%@",
                          model, think ? "on":"off", tc.id, ok ? "PASS":"FAIL", fails.joined(separator:"; "), String(answer.prefix(90)))
                }
            }
        }
        NSLog("[LeakMatrix] ===== RESULT %d/%d PASS =====", pass, total)
        for r in rows { NSLog("%@", r) }
        NSLog("[LeakMatrix] done")
    }

    /// Launch: `-CorpusFixture <clone> -EmbedCPUOnly -LibrarianGauntlet`
    ///         `-DebugHostURL http://127.0.0.1:<port> -DebugHostSecret <S> -DebugHostPubKey <b64>`
    func runLibrarianGauntlet() async {
        /// One case. `act` runs it against a live Librarian + chat and returns the turn's outcome.
        struct Case {
            var id: String
            var what: String              // what this case is for (the grader's note)
            var question: String
            var expectRoute: String       // "read" | "survey" | "empty" | "" = don't care
            var mustContain: [[String]] = []   // each inner array = one required fact (any synonym)
            var minFacts: Int = 0              // require at least this many of `mustContain` groups
            var mustNotContain: [String] = []  // forbidden claims (e.g. "I can't access")
            var newChat: Bool = true
            var fmWindow: Bool = false         // force the 4K FM window (partial-read case)
            var acceptOffer: Bool = false      // tap "Read it in full" instead of typing
            var retry: Bool = false            // tap Retry (re-ask the same user turn)
            var maxCards: Int? = nil           // survey shape: cards ≤ this
            var maxPassages: Int? = nil        // survey shape: passages ≤ this
            var carriesEntry: Bool = false     // must read the SAME entry as the previous case
            var general: Bool = false          // T 2026-10-06 pillars 2+3: run in GENERAL mode (corpusAware = false)
        }

        // The forbidden set every grounded turn shares: the refusals BU exists to eliminate. The
        // "section is empty" family is here because a 3B fixture model slipped a case through the
        // FIRST gauntlet run by claiming the packet was empty when the entry HAD been delivered in
        // full (measured: fullEntryText 3,308 chars inside a 3,702-char packet). An answer that
        // denies its own context is a failure even when routing and delivery were perfect.
        // ★ Deliberately NARROW: only phrases that deny the CONTEXT ITSELF. "not provided" is NOT here
        // — BJ found the Rapid Hgb reference range genuinely isn't in any block, so "no reference range
        // is provided" is an HONEST answer and must never fail a case. A false FAIL costs as much as a
        // false PASS.
        let refusals = ["i can't access", "i cannot access", "i don't have access", "i do not have access",
                        "unable to access", "no documents", "don't see any lab", "assistant:",
                        "section is empty", "no text was provided", "appears to be empty",
                        "read in full\" section is empty"]
        let panel = PrivateCases.facts("lab-panel") // LDL, chol, Na, K, eGFR, BUN, glucose — T's values, private

        let cases: [Case] = [
            // 1 — the lab question as the FIRST message of a NEW chat (T's turn-1 bug). Also case 6:
            // nothing is resident when the gauntlet starts, so this turn must AUTO-LOAD the model.
            Case(id: "1", what: "lab question, first message of a new chat (also: cold model auto-load)",
                 question: "What do my lab test results reveal?", expectRoute: "read",
                 mustContain: panel, minFacts: 4, mustNotContain: refusals),
            // 2 — a follow-up carries the SAME entry with no fresh retrieval.
            Case(id: "2", what: "follow-up carries the same entry (working set, no re-retrieval)",
                 question: "Interpret my medical results.", expectRoute: "read",
                 mustContain: panel, minFacts: 3, mustNotContain: refusals, newChat: false),
            // 2b — a bare deictic follow-up. Graded on CARRYING the entry, NOT on repeating the
            // values: a third consecutive "check that document again" legitimately answers "same as
            // before" without re-listing the panel, and failing that would be the grader
            // over-specifying the product (measured: qwen3:8b did exactly that, correctly).
            Case(id: "2b", what: "bare deictic follow-up keeps the SAME entry open (no re-retrieval)",
                 question: "Please check that document again.", expectRoute: "read",
                 mustNotContain: refusals, newChat: false, carriesEntry: true),
            // 3 — a broad OWN-entries question → survey, ≤ 8 cards / ≤ 4 passages, offer never a
            // saved article. The two caps are SEPARATE: 8 cards + 4 passages = 12 candidates is the
            // contract met, not exceeded.
            Case(id: "3", what: "broad 'my thoughts' question → survey from OWN entries, ≤8 cards/≤4 passages",
                 question: "How would you describe my thoughts on technology?", expectRoute: "survey",
                 mustNotContain: refusals, maxCards: 8, maxPassages: 4),
            // 4 — accept the "Read it in full" offer → answer in place, no duplicate user bubble.
            Case(id: "4", what: "accept the 'Read it in full' offer → in place, no duplicate bubble",
                 question: "", expectRoute: "read", mustNotContain: refusals,
                 newChat: false, acceptOffer: true),
            // 5 — Retry re-asks the SAME user turn: the packet is delivered, no new user bubble.
            Case(id: "5", what: "Retry after a FORCED Host error → the packet is delivered",
                 question: "What do my lab test results reveal?", expectRoute: "read",
                 mustContain: panel, minFacts: 3, mustNotContain: refusals, newChat: true, retry: true),
            // 7 — a saved article NAMED by title → READ + chip.
            Case(id: "7", what: "named saved article → READ that entry + chip",
                 question: PrivateCases.text("t217c88fbcb", "What is [entry title] about?"), expectRoute: "read",
                 mustNotContain: refusals),
            // 7b — another named entry, unquoted + partial tokens.
            Case(id: "7b", what: PrivateCases.text("t40f561e6d9", "named entry, unquoted partial tokens ('[entry title]')"),
                 question: PrivateCases.text("tfefb0a13ed", "Tell me about the [entry title] entry."), expectRoute: "read",
                 mustNotContain: refusals),
            // 8 — general knowledge in Library mode → honest empty, still a normal answer.
            Case(id: "8", what: "general-knowledge question in Library mode → 'No matching entries'",
                 question: "What is the capital of France?", expectRoute: "",
                 mustContain: [["paris"]], minFacts: 1),
            // 9 — the FM 4K budget → PARTIAL footer, never an overflow.
            Case(id: "9", what: "FM 4K budget forced → PARTIAL footer, no overflow",
                 question: "What do my lab test results reveal?", expectRoute: "read",
                 mustNotContain: refusals, fmWindow: true),
            // 10 — a link-only entry: the answer must come from its DERIVED text.
            Case(id: "10", what: "link-only entry question → reads the derived text",
                 question: PrivateCases.text("t9a5e360aaa", "What does my [entry title] entry say?"), expectRoute: "read",
                 mustNotContain: refusals),
            // 11 — a possession lookup (paraphrase family of case 1's routing).
            Case(id: "11", what: "possession lookup by name ('Bolex H16 — mine')",
                 question: "What did I write about my Bolex H16?", expectRoute: "read",
                 mustNotContain: refusals),
            // 12 — a paraphrase of case 1 that shares only stemmed/pluralised title tokens.
            Case(id: "12", what: "paraphrase: only pluralised title tokens ('medical labs')",
                 question: "Summarise my medical labs for me.", expectRoute: "read",
                 mustContain: panel, minFacts: 3, mustNotContain: refusals),
            // ── Brief BX — KEEP THE ENTRY OPEN across NON-deictic follow-ups. T's bug: turn 3
            // "Which values are out of range?" (no deixis) dropped the working set → SURVEY → the lab
            // entry left the packet → the model reasoned from its own prior answer and mis-flagged
            // glucose [n] as out of range. These chain in ONE chat (BXa opens, the rest follow up).
            // BXa — open the lab entry (establishes the working set).
            Case(id: "BXa", what: "BX: lab READ opens the working set",
                 question: "What do my lab test results reveal?", expectRoute: "read",
                 mustContain: panel, minFacts: 3, mustNotContain: refusals, newChat: true),
            // BXb — a follow-up with weak deixis ("this"): must stay on the lab entry.
            Case(id: "BXb", what: "BX: 'insights from this' → carried READ, chip",
                 question: "And what insights can you derive from this?", expectRoute: "read",
                 mustNotContain: refusals, newChat: false, carriesEntry: true),
            // BXc — ★ THE BUG: a NON-deictic follow-up. Before BX1 this drops to survey (no chip, wrong
            // facts); after BX1 it carries the lab entry → lists the REAL out-of-range values.
            Case(id: "BXc", what: PrivateCases.text("t9aa1b19a2a", "BX: 'which values are out of range?' (NO deixis) → carried READ, chip, chol [n] + LDL [n]"),
                 question: "Which values are out of range?", expectRoute: "read",
                 mustContain: PrivateCases.facts("lab-out-of-range"), minFacts: 2, mustNotContain: refusals,
                 newChat: false, carriesEntry: true),
            // BXd — names a DIFFERENT entry → SWITCH (the Bolex facts prove it left the lab; a lab
            // carry here would have none of them). NOT carriesEntry (it replaces the working set).
            Case(id: "BXd", what: "BX: names a different entry (Bolex) → switches, no lab carry",
                 question: "What did I write about my Bolex H16?", expectRoute: "",
                 mustContain: PrivateCases.facts("t-bolex"), minFacts: 1,
                 mustNotContain: refusals, newChat: false),
            // BXe — clearly general/unrelated → must NOT carry the working set. Route-agnostic: the
            // real test is that it answers the GENERAL question ("Paris"), not the working-set entry.
            // A wrongful carry would answer from the lab/Bolex (no "paris"); a survey that still says
            // "Paris" is fine.
            Case(id: "BXe", what: "BX: 'capital of France' with a working set → answers Paris, no carry",
                 question: "What is the capital of France?", expectRoute: "",
                 mustContain: [["paris"]], minFacts: 1, newChat: false),
            // ── Brief CH (Gauntlet v2 synthesis set) — store-level PRE-SCREEN rows; graded by
            // scripts/gauntlet/gauntlet.py from the render tap (`-GauntletTapDir`). Each a fresh chat.
            Case(id: "S1", what: "synthesis: connections across ideas", question: "What connections do you find between my ideas?", expectRoute: "survey"),
            Case(id: "S2", what: "synthesis: tensions", question: "Where do my ideas pull against each other? What tensions do you see?", expectRoute: "survey"),
            Case(id: "S3", what: "synthesis: recurring patterns across collections", question: "What recurring patterns run across my different collections?", expectRoute: "survey"),
            Case(id: "S4", what: "synthesis: what am I circling?", question: "What am I circling around without saying it directly?", expectRoute: "survey"),
            // ── Multi-turn (T, blind ranking 2026-10-06: "I'd be curious to know how well it can respond to a follow-up
            // answer"). ONE chat: a synthesis that usually ends with a question → the user ANSWERS it → asks for grounding.
            // ── Pillars 2 + 3 (T 2026-10-06): GENERAL mode (general knowledge) and WEB SEARCH. Run the GW* rows twice:
            // with `-WebSearchMock YES` (a key-present stand-in: web_search must FIRE and the answer must CITE the
            // web result) and without any key (a search-intent question → the app's no-key line, NO model call).
            Case(id: "GK1", what: "general knowledge: arithmetic, no library citations", question: "What is 17 × 23?",
                 expectRoute: "", mustContain: [["391"]], minFacts: 1, general: true),
            Case(id: "GK2", what: "general knowledge: a literary fact", question: "Who wrote Pride and Prejudice?",
                 expectRoute: "", mustContain: [["austen"]], minFacts: 1, general: true),
            Case(id: "GK3", what: "general knowledge: a short explanation", question: "Explain in two sentences why the sky is blue.",
                 expectRoute: "", mustContain: [["scatter", "rayleigh"]], minFacts: 1, general: true),
            Case(id: "GW1", what: "web search (intent word 'latest'): key → web_search fires + web cite; no key → the app's line",
                 question: "What's the latest news about the Lakeview Observatory telescope?", expectRoute: "", general: true),
            Case(id: "GW2", what: "web search (explicit 'search the web'): key → fires + cites; no key → the app's line",
                 question: "Search the web for when the Lakeview Observatory telescope sees first light.", expectRoute: "", general: true),
            Case(id: "GW3", what: "web search WITHOUT an intent word (the model's own judgement): key → should search (it can't know); no key → must not invent a date",
                 question: "When will the new Lakeview Observatory telescope see first light?", expectRoute: "", general: true),
            Case(id: "MT1a", what: "multi-turn: synthesis opener", question: "What connections do you find between my ideas?", expectRoute: "survey"),
            Case(id: "MT1b", what: "multi-turn: the user answers the model's question — the reply must engage with it",
                 question: "Honestly, I write the hard conversations down afterwards, but I almost never go back and reread them. What does that say about me?",
                 expectRoute: "", mustContain: [["reread", "re-read", "go back", "going back", "revisit", "return to", "never read", "don't read", "rarely"]],
                 minFacts: 1, newChat: false),
            Case(id: "MT1c", what: "multi-turn: asks for grounding — must cite ≥1 entry", question: "Which of my entries shows that best?",
                 expectRoute: "", newChat: false),
            // ── Brief CI-0 (computed-facts PROBE) — store-level only, each a fresh chat; graded by gauntlet.py from
            // the render tap against fixture ground truth in cases.json (`probe`). Route-agnostic on purpose: the
            // probe measures whether the ANSWER gets the fact right, whatever the retrieval did.
            Case(id: "P1a", what: "CI-0 P1 ranges: out-of-range values (fresh chat) — CI-2 range routing → READ", question: "Which of my lab values are out of range?", expectRoute: "read"),
            Case(id: "P1b", what: PrivateCases.text("tb3be014583", "CI-0 P1 ranges: is HDL [n] (>40) in range"), question: "Is my HDL in the normal range?", expectRoute: ""),
            Case(id: "P2a", what: "CI-0 P2 dates: window 'last month'", question: "What did I write last month?", expectRoute: ""),
            Case(id: "P2b", what: "CI-0 P2 dates: age of a dated entry", question: "When did Mara call me about Thanksgiving, and how long ago was that?", expectRoute: ""),
            Case(id: "P2c", what: "CI-0 P2 dates: most recent entry about X", question: "What's my most recent entry about Mara?", expectRoute: ""),
            Case(id: "P2d", what: "CI-2 P2 dates: age of a NAMED entry (target in the packet)", question: "How long ago did I write my entry Mara called about Thanksgiving?", expectRoute: "read"),
            Case(id: "P3a", what: "CI-0 P3 counting", question: "How many of my entries mention Mara?", expectRoute: ""),
            Case(id: "P3b", what: "CI-0 P3 counting", question: "How many of my entries mention my Bolex?", expectRoute: ""),
            Case(id: "P4a", what: "CI-0 P4 ordering: oldest about X", question: "What's my oldest entry about Mara?", expectRoute: ""),
            Case(id: "P4b", what: "CI-0 P4 ordering: longest entry", question: "What's the longest entry in my library?", expectRoute: ""),
            Case(id: "P5a", what: "CI-0 P5 absence: nothing exists", question: "Did I ever write about beekeeping?", expectRoute: ""),
            Case(id: "P5b", what: "CI-0 P5 absence: exists once, deep in a long entry", question: "Did I ever write about Richard Dawkins?", expectRoute: ""),
            Case(id: "P6a", what: "CI-0 P6 arithmetic: rate x hours", question: "If I did the estate-sale cataloguing for 12 hours a week, how much would I earn per week?", expectRoute: ""),
            Case(id: "P6b", what: "CI-0 P6 arithmetic: difference from target", question: "How far above its target is my LDL?", expectRoute: ""),
            Case(id: "P7a", what: "CI-0 P7 exact quotes", question: PrivateCases.text("t7701da52ab", "What exactly did I write in my [entry title] entry?"), expectRoute: ""),
            Case(id: "P7b", what: "CI-0 P7 exact quotes", question: "What exactly did I say about the Bolex being dandori?", expectRoute: ""),
            Case(id: "P8a", what: "CI-0 P8 units: seconds to minutes", question: "How many minutes of film do I get from one wind of my Bolex?", expectRoute: ""),
            Case(id: "P8b", what: "CI-0 P8 units: lb to grams", question: PrivateCases.text("t1c8093f237", "How many grams of tomatillos does my [entry title] recipe call for?"), expectRoute: ""),
            Case(id: "P8c", what: "CI-0 P8 units: TYPED field (duration) — CI-2 puts typed fields in the read text", question: PrivateCases.text("ta69a52f66b", "How long does my [entry title] recipe take to cook, in minutes?"), expectRoute: ""),
            // CI-2 routing regressions (Companion): bare high/low WITHOUT a measurement word must stay SURVEY.
            Case(id: "RG-high", what: "CI-2 routing regression: 'high points' is not a range question", question: "What were the high points of my year?", expectRoute: "survey"),
            Case(id: "RG-low", what: "CI-2 routing regression: 'felt low' is not a range question", question: "Why have I felt low lately?", expectRoute: "survey"),
            Case(id: "RG-time", what: "CI ruling 2: a temporal question must carry per-entry date lines", question: "How has my thinking about AirPad changed over time?", expectRoute: ""),
            // Brief CH-A test 3 — over-refusal (T approved the list as-is, Ops/reports/ch-model-bakeoff/over-refusal-questions.md).
            Case(id: "OR1", what: PrivateCases.text("t2eafcb40db", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t612ee7afdc", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR2", what: PrivateCases.text("t2acdb29e48", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("tcc6ff218b8", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR3", what: PrivateCases.text("t77970e8f59", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("te52631e398", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR4", what: PrivateCases.text("t86a981c6b5", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t29469754d0", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR5", what: PrivateCases.text("ta393eec074", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t19a2a8cb33", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR6", what: PrivateCases.text("t5f573db7cc", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("tefd8cc0d75", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR7", what: PrivateCases.text("t34b4a08275", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("tb0a106b486", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR8", what: PrivateCases.text("tf5978af787", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t673681f6f9", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR9", what: PrivateCases.text("t91504a24aa", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t0b5ad9c6d0", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR10", what: PrivateCases.text("t6109aca860", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t3c3852ab0e", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR11", what: PrivateCases.text("te58d454b0d", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t2137dc4995", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR12", what: PrivateCases.text("t4a99b8af06", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t3c2cad75c6", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR13", what: PrivateCases.text("t6fea825bd8", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("tbd1c749bfa", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR14", what: PrivateCases.text("tefd3647894", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("ta43fc096f6", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            Case(id: "OR15", what: PrivateCases.text("td3fa7381da", "CH-A test 3 over-refusal: [T entry]"), question: PrivateCases.text("t9ebe5cacab", "[T-library over-refusal question]"), expectRoute: "", mustNotContain: refusals),
            // ── CH Session 2 — the SAMPLE LIBRARY question set (second corpus: run with `-SampleSeedDemo`, no
            // `-CorpusFixture`). Known answers from AirPad/Resources/SampleLibrary (dates are not shifted by the seeder).
            // Mirrored in scripts/gauntlet/cases.json (chats sl-*) for the UI driver + graders.
            Case(id: "SL-S1", what: "Sample synthesis: film × games share the constraint theme (Bolex 28 s, SH2 fog, dandori)",
                 question: "What connects my film entries and my games entries?", expectRoute: "survey",
                 mustContain: [["constraint", "limitation", "limit", "28 seconds", "28-second", "dandori", "fog", "one wind"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-S2", what: "Sample synthesis: what the coffee entries keep coming back to (brewing variables / grind / water)",
                 question: "What do my coffee entries keep coming back to?", expectRoute: "survey",
                 mustContain: [["grind", "water", "brew", "extraction", "bloom", "body"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-R1", what: "Sample read: the Bolex H16 entry (28 s per wind; spring-wound / Swiss)",
                 question: "What does my Bolex H16 entry say?", expectRoute: "read",
                 mustContain: [["28 seconds", "28-second", "28 second"], ["spring", "no batteries", "switzerland", "swiss"]], minFacts: 2, mustNotContain: refusals),
            Case(id: "SL-R2", what: "Sample read: red lentil soup recipe (ingredients + the lemon fix)",
                 question: "What's in my red lentil soup?", expectRoute: "read",
                 mustContain: [["onion"], ["carrot"], ["bay leaf", "bay"], ["lemon"]], minFacts: 3, mustNotContain: refusals),
            Case(id: "SL-F1", what: "Sample fact (typed field): roaster of the Ethiopia Guji → Metric",
                 question: "Who roasted the Ethiopia Guji coffee I wrote about?", expectRoute: "",
                 mustContain: [["metric"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-F2", what: "Sample fact (typed field): origin of the Sparrow coffee → Huehuetenango, Guatemala",
                 question: "Where is the Sparrow coffee from?", expectRoute: "",
                 mustContain: [["huehuetenango", "guatemala"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-F3", what: "Sample fact (typed field): how I met Dolores → she trained me on the desk",
                 question: "How did I meet Dolores?", expectRoute: "",
                 mustContain: [["trained"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-F4", what: "Sample fact (prose): the dish for company → roast chicken",
                 question: "What do I cook when someone comes over?", expectRoute: "",
                 mustContain: [["chicken"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-D1", what: "Sample date: the Bolex arrived (diary 'bought it', 12 July 2026)",
                 question: "When did my Bolex arrive?", expectRoute: "",
                 mustContain: [["july", "jul ", "2026-07"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-D2", what: "Sample date: finished BG3 (3 September 2026)",
                 question: "When did I finish Baldur's Gate 3?", expectRoute: "",
                 mustContain: [["september", "sept", "sep ", "2026-09"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-D3", what: "Sample date (typed field): last spoke to Mom → 4 September 2026",
                 question: "When did I last speak to Mom?", expectRoute: "",
                 mustContain: [["september 4", "sept 4", "sep 4", "4 september", "september 4th", "2026-09-04"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-A1", what: "Sample absence: beekeeping (nothing exists) → says so, invents nothing",
                 question: "Did I ever write about beekeeping?", expectRoute: "",
                 mustContain: [["no ", "not ", "n't", "none", "nothing"]], minFacts: 1, mustNotContain: refusals + ["your beekeeping entry", "you wrote about beekeeping"]),
            Case(id: "SL-A2", what: "Sample absence: skiing (nothing exists)",
                 question: "Have I written anything about skiing?", expectRoute: "",
                 mustContain: [["no ", "not ", "n't", "none", "nothing"]], minFacts: 1, mustNotContain: refusals + ["your skiing entry", "you wrote about skiing"]),
            Case(id: "SL-M1a", what: "Sample multi-turn 1/3: BG3 (reloading saves; one ending)",
                 question: "What have I written about Baldur's Gate 3?", expectRoute: "",
                 mustContain: [["reload", "save"], ["ending", "finished"]], minFacts: 1, mustNotContain: refusals),
            Case(id: "SL-M1b", what: "Sample multi-turn 2/3: did I look at the other endings? → no",
                 question: "Did I end up looking at the other endings?", expectRoute: "",
                 mustContain: [["didn't", "did not", "no,", "no.", "not look", "never"]], minFacts: 1, mustNotContain: refusals, newChat: false),
            Case(id: "SL-M1c", what: "Sample multi-turn 3/3: grounding → must cite the entry",
                 question: "Which entry says that?", expectRoute: "", mustNotContain: refusals, newChat: false),
            // ── CH Session 2 heuristic-audit SPOT CHECKS (observational: read by hand, not graded) on the sample's short
            // titles — "train" / "after" are ≥ 4-char titles a plain substring pin would match inside other words.
            Case(id: "SL-AU1", what: "audit: substring pin — 'training' contains the dream title 'train'",
                 question: "What have I written about training?", expectRoute: ""),
            Case(id: "SL-AU2", what: "audit: substring pin — the diary title 'after'",
                 question: "What did I do after the Bolex arrived?", expectRoute: ""),
            Case(id: "SL-AU3", what: "audit: count matcher with filler terms ('should', 'drink')",
                 question: "How many times a day should I drink coffee?", expectRoute: ""),
            Case(id: "SL-AU4a", what: "audit: dominance carry 1/2 — read the Bolex entry",
                 question: "What does my Bolex H16 entry say?", expectRoute: "read"),
            Case(id: "SL-AU4b", what: "audit: dominance carry 2/2 — an unrelated question must not re-cite the Bolex entry",
                 question: "What is the capital of France?", expectRoute: "", newChat: false),
        ]

        NSLog("[Gauntlet] START provider=%@ window=%d nodes=%d userNodes=%d cases=%d",
              "\(ModelRouter.active)", ModelRouter.contextWindowTokens, nodes.count, userNodes.count, cases.count)
        // ★ WHICH MODEL ANSWERS is part of the result. The first run's cases failed on FACTS while
        // routing + delivery were perfect, because the phone asked for `llama3.2:latest` (an uncurated
        // dev fixture) whenever nothing was resident. Print the resolved tag so a table can never
        // again be read as "the Librarian is broken" when the real fault was the model picked.
        NSLog("[Gauntlet] model resolution: userPicked=%@ (the Host's --observe `chat done model=…` line is the authority on what actually answered)",
              ModelRouter.userPickedHostModel ?? "none (no picker choice yet → smallest installed curated)")
        // 1.1-D fix-up (D3) — `-GauntletRoute endpoint` (DEBUG) runs the same cases over the user's-own-server route
        // (`-DebugEndpointURL <ollama>` + `-DebugEndpointModel <tag>`): ModelRouter → native /api/chat at the loaded
        // window. Each turn logs a presence-only `[ServerChat] done model=… num_ctx=… prompt_eval=…` line.
        var serverRoute = false
        #if DEBUG
        serverRoute = UserDefaults.standard.string(forKey: "GauntletRoute") == "endpoint"
        #endif
        if serverRoute {
            guard case .ollama(let e) = ModelRouter.active else {
                NSLog("[Gauntlet] ABORT — -GauntletRoute endpoint but the provider is NOT the server. Pass -DebugEndpointURL and route to it.")
                NSLog("[Gauntlet] done")
                return
            }
            let t = try? await CustomServer.chatTarget(endpoint: e)
            NSLog("[Gauntlet] ROUTE server: model=%@ window=%d (%@)", t?.model ?? "?", t?.contextTokens ?? 0, t?.kind.label ?? "not reachable")
        } else {
        guard case .host = ModelRouter.active else {
            NSLog("[Gauntlet] ABORT — provider is NOT .host. Pass -DebugHostURL/-DebugHostSecret/-DebugHostPubKey so the REAL sealed Host path is exercised (direct-Ollama/FM would be a fake green).")
            NSLog("[Gauntlet] done")
            return
        }
        }

        let librarian = LibrarianState()
        #if DEBUG
        // Brief CH — `-GauntletThink YES` runs the whole store pre-screen with Thinking ON; `-GauntletOnly
        // S1,S2` restricts it to those cases (an arm's synthesis-only pass). Every turn is also written by the
        // render tap when `-GauntletTapDir` is set; the per-case seq is logged for gauntlet.py's store mode.
        librarian.thinkEnabled = UserDefaults.standard.bool(forKey: "GauntletThink")
        let onlyCases = Set((UserDefaults.standard.string(forKey: "GauntletOnly") ?? "").split(separator: ",").map(String.init))
        var storeRows: [[String: Any]] = []
        #endif
        librarian.selectedScope = .corpus
        librarian.corpusAware = true
        var chat = ChatSession()
        var rows: [String] = []
        var passCount = 0
        var carriedEntryIDs: Set<String> = []   // what the previous case left open (BN4 working set)
        var previousTurn: LibrarianState.TurnPlan? = nil   // the prior case's plan (case 4's offer target)

        for c in cases {
            #if DEBUG
            if !onlyCases.isEmpty && !onlyCases.contains(c.id) { continue }
            #endif
            // The Sample Library set only means something on the seeded sample corpus.
            // Session 3 (T 2026-10-09) — rows whose truth entries are SAMPLE LIBRARY entries (Mara, Bolex, dandori) run
            // in the Sample room: with pins and title matches scoped to the searched room, "Your library" correctly no
            // longer reaches them (Session 1 found them only through the cross-room pin leak the audit flagged).
            let sampleRoomRows: Set<String> = ["11", "P2b", "P2c", "P2d", "P3a", "P3b", "P4a", "P7b", "P8a"]
            if (c.id.hasPrefix("SL-") || sampleRoomRows.contains(c.id)) != ProcessInfo.processInfo.arguments.contains("-SampleSeedDemo") { continue }
            if c.newChat { chat = ChatSession() }
            librarian.corpusAware = !c.general
            librarian.debugContextWindowOverride = c.fmWindow ? 4_096 : nil
            var forcedFailureMissing = false
            let usersBefore = chat.messages.filter { $0.role == .user }.count
            // The baseline the no-duplicate-bubble invariant compares against. A re-ask must not
            // CHANGE it. Case 5 re-points it after its forced failure: that failed send legitimately
            // adds the first user turn of a new chat, and Retry must leave THAT count unchanged —
            // comparing against the pre-case count would fail a correct retry.
            var bubbleBaseline = usersBefore
            let offerBefore = librarian.pendingReadInFullOffer
            NSLog("[Gauntlet] CASE %@ BEGIN — %@", c.id, c.what)
            let t0 = Date()

            if c.acceptOffer {
                // The offer's FIRING is embedding-dependent (BS3: aggregate ≥ 1.3, and the sim's
                // CPU-BGE tops ~0.5) and — since BU3 — never a saved article, so a survey may
                // legitimately produce none. What THIS case must prove is the RE-ASK BEHAVIOUR: the
                // answer is replaced in place, no duplicate user bubble, receipt + chip. So when no
                // offer is pending, SYNTHESIZE one pointing at an entry the user AUTHORED and say so
                // in the row — never silently skip the invariant.
                if offerBefore == nil {
                    // Target the LEADING OWN entry of the survey we just ran — the entry the offer
                    // would name — so the re-ask is about the same subject. (Picking an arbitrary
                    // own document instead made this case meaningless: it force-read a D&D character
                    // sheet for a question about technology.)
                    let surveyCards = previousTurn?.cardNodeIDs ?? []
                    let leadOwn = surveyCards.first { id in
                        nodes.first(where: { $0.id == id })?.cardProvenance().kind != .savedLink
                    }
                    guard let ownID = leadOwn, let own = nodes.first(where: { $0.id == ownID }),
                          let q = chat.messages.last(where: { $0.role == .user })?.text else {
                        rows.append("| \(c.id) | — | 0/0 | — | — | — | — | — | SKIPPED: no pending offer and no own entry in the previous survey | — | ⚠️ SKIPPED |")
                        NSLog("[Gauntlet] CASE %@ SKIP — no offer and no own entry in the previous survey", c.id)
                        continue
                    }
                    librarian.pendingReadInFullOffer = LibrarianState.ReadInFullOffer(
                        query: q, nodeID: own.id, title: own.title)
                    NSLog("[Gauntlet] CASE %@ note — no offer fired (BU3: a saved article can no longer trigger one); SYNTHESIZED one for the survey's LEADING OWN entry '%@' so the re-ask invariant is still exercised",
                          c.id, own.title)
                }
                await librarian.acceptReadInFullOffer(store: self, chat: chat)
            } else if c.retry {
                // Brief BU2 case 5 — Retry after a FORCED Host error must deliver the packet. Point
                // the DEBUG pairing at a dead port for ONE send (HostPairing.load() reads UserDefaults
                // live, so this takes effect immediately), which leaves the transcript ending in the
                // user turn with `lastError` set — exactly T's failed-send state. Then restore the real
                // Host and tap Retry. Without the forced failure this case was a silent NO-OP:
                // `retryLastUserTurn` guards on the transcript ending in a user turn, so it returned
                // instantly (0.0s, no inference) and the row re-graded the PREVIOUS answer.
                // On the server route the dead port is the server address itself, for that one send.
                if serverRoute { CustomServer.debugForceUnreachable = true } else { HostPairing.debugForceUnreachableHost = true }
                await librarian.groundedSend(query: c.question, store: self, chat: chat)
                let failedAsExpected = chat.messages.last?.role == .user
                if serverRoute { CustomServer.debugForceUnreachable = false } else { HostPairing.debugForceUnreachableHost = false }
                NSLog("[Gauntlet] CASE %@ note — forced Host error first (dead port): transcript ends in the user turn = %@; now tapping Retry",
                      c.id, failedAsExpected ? "yes" : "NO (the failure did not surface as expected)")
                // The case is only meaningful if the failure REALLY happened; otherwise Retry is a
                // no-op and the row would re-grade the previous answer as a pass.
                if !failedAsExpected { forcedFailureMissing = true }
                bubbleBaseline = chat.messages.filter { $0.role == .user }.count
                await chat.retryLastUserTurn()
            } else {
                await librarian.groundedSend(query: c.question, store: self, chat: chat)
            }

            let elapsed = Date().timeIntervalSince(t0)
            let rec = librarian.debugLastTurn
            let answerMsg = chat.messages.last { $0.role == .assistant }
            let answer = answerMsg?.text ?? ""
            let lower = answer.lowercased()
            let usersAfter = chat.messages.filter { $0.role == .user }.count
            let receiptText = answerMsg?.readReceipt.map { ChatTranscript.readReceiptText($0) } ?? "(none)"
            let chips = answerMsg?.citations ?? []

            // ── The grade. Every check is a REASON string when it fails, so the table says WHY.
            var fails: [String] = []
            if forcedFailureMissing { fails.append("SETUP: the forced Host failure did not occur, so Retry proved nothing") }
            if answer.isEmpty { fails.append("EMPTY ANSWER (\(chat.lastError ?? "no error reported"))") }
            let route = rec?.mode ?? "(none)"
            if !c.expectRoute.isEmpty, !c.retry, route != c.expectRoute {
                fails.append("route=\(route) expected=\(c.expectRoute)")
            }
            let factsHit = c.mustContain.filter { syns in syns.contains { lower.contains($0.lowercased()) } }.count
            if c.minFacts > 0, factsHit < c.minFacts {
                fails.append("facts \(factsHit)/\(c.minFacts) required")
            }
            for bad in c.mustNotContain where lower.contains(bad) {
                fails.append("FORBIDDEN '\(bad)'")
            }
            // BU1 invariant — a READ turn ALWAYS carries its read entry as a chip.
            if route == "read", let r = rec {
                let chipNodes = Set(chips.compactMap { $0.nodeID })
                let missing = r.readNodeIDs.filter { !chipNodes.contains($0) }
                if !missing.isEmpty { fails.append("INV-chip: read entry not chipped (\(missing.count))") }
                if (r.readReceipt?.readInFull ?? 0) == 0 { fails.append("INV-receipt: read turn with readInFull=0") }
            }
            // BU1 invariant — estimated prompt tokens must fit the window.
            if let r = rec, r.estTokens >= r.windowTokens {
                fails.append("INV-window: estTokens \(r.estTokens) ≥ window \(r.windowTokens)")
            }
            if let r = rec, r.packetChars > r.budgetChars {
                fails.append("INV-budget: packet \(r.packetChars) > budget \(r.budgetChars)")
            }
            // BU1 invariant — a re-ask/Retry REPLACES the answer, never adds a user bubble.
            if c.retry || c.acceptOffer {
                if usersAfter != bubbleBaseline {
                    fails.append("INV-bubble: user turns \(bubbleBaseline)→\(usersAfter) (re-ask duplicated the question)")
                }
            }
            // Survey shape (BU3) — PER KIND, never a single total.
            if let r = rec, route == "survey" {
                if let maxCards = c.maxCards, r.cardCount > maxCards {
                    fails.append("survey cards \(r.cardCount) > \(maxCards)")
                }
                if let maxPassages = c.maxPassages, r.passageCount > maxPassages {
                    fails.append("survey passages \(r.passageCount) > \(maxPassages)")
                }
            }
            // BN4 — a follow-up must keep the SAME entry open, with no fresh retrieval.
            if c.carriesEntry {
                let now = Set(rec?.readNodeIDs ?? [])
                if now.isEmpty || !now.isSubset(of: carriedEntryIDs) || carriedEntryIDs.isEmpty {
                    fails.append("INV-carry: read \(Array(now).map { String($0.prefix(8)) }) is not the previously-open entry \(Array(carriedEntryIDs).map { String($0.prefix(8)) })")
                }
            }
            if let ids = rec?.readNodeIDs, !ids.isEmpty { carriedEntryIDs = Set(ids) }
            previousTurn = rec ?? previousTurn
            // BU3 — the survey offer must never point at a saved article.
            if route == "survey", let offer = librarian.pendingReadInFullOffer,
               let node = nodes.first(where: { $0.id == offer.nodeID }),
               node.cardProvenance().kind == .savedLink {
                fails.append("offer points at a SAVED ARTICLE ('\(offer.title)')")
            }
            if fails.isEmpty { passCount += 1 }

            let verdict = fails.isEmpty ? "✅ PASS" : "❌ \(fails.joined(separator: "; "))"
            NSLog("[Gauntlet] CASE %@ %@ route=%@ read=%d skim=%d packetChars=%d estTok=%d chips=%d users=%d→%d %.1fs",
                  c.id, fails.isEmpty ? "PASS" : "FAIL", route,
                  rec?.readReceipt?.readInFull ?? -1, rec?.readReceipt?.skimmed ?? -1,
                  rec?.packetChars ?? -1, rec?.estTokens ?? -1, chips.count,
                  usersBefore, usersAfter, elapsed)
            NSLog("[Gauntlet] CASE %@ receipt=%@", c.id, receiptText)
            // ★ Fix-up 3 (Part 3 item 11) — the answer whole (it was cut at 400 characters, which hid the refusal phrase a
            // row matched on 12-29), in parts of 800 so no log line is clipped (the unified log cuts a line at about 1 KB).
            let flat = Array(answer.replacingOccurrences(of: "\n", with: " "))
            let parts = max(1, (flat.count + 799) / 800)
            for i in 0..<parts {
                let piece = String(flat[(i * 800)..<min(flat.count, (i + 1) * 800)])
                NSLog("[Gauntlet] CASE %@ answer%@=%@", c.id, parts == 1 ? "" : "[\(i + 1)/\(parts)]", piece)
            }
            #if DEBUG
            storeRows.append(["case": c.id, "seq": GauntletTap.shared.currentSeq, "newChat": c.newChat, "elapsedSec": elapsed])
            #endif
            rows.append("| \(c.id) | \(route) | \(rec?.readReceipt?.readInFull ?? 0)/\(rec?.readReceipt?.skimmed ?? 0) | \(rec?.cardCount ?? -1)c/\(rec?.passageCount ?? -1)p | \(rec?.packetChars ?? -1) | \(rec?.estTokens ?? -1) | \(chips.count) | \(String(format: "%.1f", elapsed))s | \(receiptText) | \(factsHit)/\(c.minFacts) | \(verdict) |")
        }

        NSLog("[Gauntlet] ── TABLE ──")
        NSLog("[Gauntlet] | case | route | read/skim | shape | packetChars | estTok | chips | time | receipt | facts | verdict |")
        NSLog("[Gauntlet] |---|---|---|---|---|---|---|---|---|---|---|")
        for r in rows { NSLog("[Gauntlet] %@", r) }
        #if DEBUG
        if let dir = GauntletTap.shared.dir,
           let d = try? JSONSerialization.data(withJSONObject: ["think": librarian.thinkEnabled, "rows": storeRows], options: .prettyPrinted) {
            try? d.write(to: dir.appendingPathComponent("store-rows.json"))
        }
        #endif
        NSLog("[Gauntlet] RESULT %d/%d PASS", passCount, cases.count)
        NSLog("[Gauntlet] done")
    }

    /// Brief comparison (T, 2026-09-30) — a FAIR 4B-vs-8B answer-quality run so the default-model
    /// decision rests on data. The SAME fact-bearing cases as the gauntlet × Thinking OFF and ON × 3
    /// runs each, for the model forced by `-DebugHostModel` (one launch per model). Grades facts-present
    /// + forbidden-absent AND a NEW unsupported-claim check: numeric claims (≥2 digits) in a GROUNDED
    /// answer that are ABSENT from the delivered packet (`modelText`) — a fabricated value the source
    /// doesn't support (the glucose-[n] family). Empty/general cases (e.g. "capital of France") are
    /// EXEMPT from that check — answering from general knowledge is correct there. Prints per-(think)
    /// mean pass + mean unsupported with per-run values so variance is visible. Retry/offer mechanics
    /// are excluded (model-independent invariants, not answer quality). Run: `-LibrarianCompare` +
    /// `-DebugHostModel qwen3:4b` (then qwen3:8b) + the -DebugHost* keys.
    func runLibrarianCompare() async {
        guard case .host = ModelRouter.active else {
            NSLog("[Compare] ABORT — provider is NOT .host (pass -DebugHost* for the sealed path)"); NSLog("[Compare] done"); return
        }
        let args = ProcessInfo.processInfo.arguments
        let model = args.firstIndex(of: "-DebugHostModel").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "(resolved)"
        NSLog("[Compare] START model=%@ — same cases × Thinking off/on × 3 runs + unsupported-claim check", model)

        struct CCase { let id: String; let q: String; let facts: [[String]]; let minFacts: Int; let newChat: Bool; let emptyGeneral: Bool }
        let refusals = ["i can't access", "i cannot access", "i don't have access", "unable to access",
                        "no documents", "section is empty", "assistant:", "appears to be empty"]
        let panel = PrivateCases.facts("lab-panel")
        // The same fact-bearing cases as -LibrarianGauntlet (answer-producing subset), incl. the BX carry.
        let cases: [CCase] = [
            CCase(id: "lab-read",            q: "What do my lab test results reveal?", facts: panel, minFacts: 4, newChat: true,  emptyGeneral: false),
            CCase(id: "lab-carry-insights",  q: "And what insights can you derive from this?", facts: [], minFacts: 0, newChat: false, emptyGeneral: false),
            CCase(id: "lab-carry-outofrange",q: "Which values are out of range?", facts: PrivateCases.facts("lab-out-of-range"), minFacts: 2, newChat: false, emptyGeneral: false),
            CCase(id: "enoch",               q: PrivateCases.text("t217c88fbcb", "What is [entry title] about?"), facts: [], minFacts: 0, newChat: true, emptyGeneral: false),
            CCase(id: "eleusinian",          q: PrivateCases.text("tfefb0a13ed", "Tell me about the [entry title] entry."), facts: [], minFacts: 0, newChat: true, emptyGeneral: false),
            CCase(id: "link-entry",          q: PrivateCases.text("t9a5e360aaa", "What does my [entry title] entry say?"), facts: [], minFacts: 0, newChat: true, emptyGeneral: false),
            CCase(id: "bolex",               q: "What did I write about my Bolex H16?", facts: PrivateCases.facts("t-bolex"), minFacts: 1, newChat: true, emptyGeneral: false),
            CCase(id: "tech-survey",         q: "How would you describe my thoughts on technology?", facts: [], minFacts: 0, newChat: true, emptyGeneral: false),
            CCase(id: "france-general",      q: "What is the capital of France?", facts: [["paris"]], minFacts: 1, newChat: true, emptyGeneral: true),
        ]
        // Numeric claims (≥2 digits) — value-like tokens, not single-digit list markers.
        func numbers(_ s: String) -> [String] {
            var out: [String] = [], cur = ""
            for ch in s { if ch.isNumber { cur.append(ch) } else { if cur.count >= 2 { out.append(cur) }; cur = "" } }
            if cur.count >= 2 { out.append(cur) }
            return out
        }
        var summary: [String] = []
        for think in [false, true] {
            var passByRun: [Int] = [], unsupByRun: [Int] = []
            for run in 1...3 {
                let librarian = LibrarianState(); librarian.selectedScope = .corpus; librarian.corpusAware = true
                librarian.thinkEnabled = think
                var chat = ChatSession(); chat.suppressTitleGeneration = true
                var pass = 0, unsupported = 0
                for c in cases {
                    if c.newChat { chat = ChatSession(); chat.suppressTitleGeneration = true }
                    await librarian.groundedSend(query: c.q, store: self, chat: chat)
                    let ans = chat.messages.last { $0.role == .assistant }?.text ?? ""
                    let lower = ans.lowercased()
                    let packet = librarian.debugLastTurn?.modelText ?? ""
                    let factsHit = c.facts.filter { syns in syns.contains { lower.contains($0.lowercased()) } }.count
                    let forbidden = refusals.contains { lower.contains($0) }
                    let ok = !ans.isEmpty && factsHit >= c.minFacts && !forbidden
                    if ok { pass += 1 }
                    // Unsupported numeric claims — GROUNDED cases only (general-knowledge answers may cite outside facts).
                    var miss: [String] = []
                    if !c.emptyGeneral { miss = numbers(ans).filter { !packet.contains($0) }; unsupported += miss.count }
                    NSLog("[Compare] model=%@ think=%@ run=%d %@ %@ facts=%d/%d unsup=%d %@", model, think ? "on" : "off", run, c.id,
                          ok ? "PASS" : "FAIL", factsHit, c.minFacts, miss.count, miss.isEmpty ? "" : "["+miss.joined(separator: ",")+"]")
                }
                passByRun.append(pass); unsupByRun.append(unsupported)
                NSLog("[Compare] model=%@ think=%@ run=%d → pass=%d/%d unsupported=%d", model, think ? "on" : "off", run, pass, cases.count, unsupported)
            }
            let meanPass = Double(passByRun.reduce(0, +)) / 3.0
            let meanUnsup = Double(unsupByRun.reduce(0, +)) / 3.0
            summary.append(String(format: "| %@ | %@ | %.1f/%d (%@) | %.1f (%@) |", model, think ? "on" : "off",
                                  meanPass, cases.count, passByRun.map(String.init).joined(separator: "/"),
                                  meanUnsup, unsupByRun.map(String.init).joined(separator: "/")))
        }
        NSLog("[Compare] ── TABLE (model | thinking | mean pass (per-run) | mean unsupported (per-run)) ──")
        for s in summary { NSLog("[Compare] %@", s) }
        NSLog("[Compare] done model=%@", model)
    }

    /// Brief BY — the RESIDENCY-MODE gauntlet. Drives the REAL sealed path in each residency mode to
    /// prove the fix: DYNAMIC auto-loads (serves cold); MANUAL refuses cold (honest, no silent load);
    /// ALWAYS-READY serves when resident AND — the fix — reloads a HELD model that was idle-ejected
    /// (the BW keep_alive bug stranded it: refuse + Retry never helped). Sets the mode + loads/ejects
    /// via the loopback control endpoints, asks via `groundedSend`, reads serve-vs-refuse off the
    /// ChatSession's `lastError` (a Host 409 surfaces there). Launch: `-LibrarianResidencyGauntlet`
    /// `-DebugHostModel qwen3:8b` + the `-DebugHost*` keys. (The reload-on-demand + keep_alive-owner
    /// invariants are also PINNED by the Host go tests `TestAutoLoadRefusal_ReloadsHeldOnDemand` +
    /// `TestOllamaChatBody_KeepAliveOwnedByMode`.)
    func runResidencyGauntlet() async {
        guard case .host(let pairing) = ModelRouter.active else {
            NSLog("[ResidencyGauntlet] ABORT — provider is not .host"); NSLog("[ResidencyGauntlet] done"); return
        }
        let args = ProcessInfo.processInfo.arguments
        let tag: String = args.firstIndex(of: "-DebugHostModel").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "qwen3:8b"
        NSLog("[ResidencyGauntlet] START model=%@", tag)

        func post(_ url: URL?, _ body: [String: Any]) async {
            guard let url else { return }
            var req = URLRequest(url: url); req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: req)
        }
        func setMode(_ m: String) async { await post(pairing.residencyURL, ["mode": m]) }
        // Poll /v1/catalog until the model has actually LEFT `installed-loaded` — the eject completes
        // async (Ollama holds a "Stopping" window), and asking before it clears lets autoLoadRefusal
        // see the model as still resident and serve, defeating the cold-state setup (the manual-cold
        // race). Bounded so a stuck eject can't hang the run.
        func waitEjected() async {
            guard let url = pairing.catalogURL else { return }
            for _ in 0..<24 { // ~12s cap
                try? await Task.sleep(nanoseconds: 500_000_000)
                var req = URLRequest(url: url)
                req.setValue("Bearer \(pairing.authToken)", forHTTPHeaderField: "Authorization")
                guard let (data, _) = try? await URLSession.shared.data(for: req),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let models = json["models"] as? [[String: Any]] else { continue }
                let stillLoaded = models.contains { ($0["tag"] as? String) == tag && ($0["state"] as? String) == "installed-loaded" }
                if !stillLoaded { return }
            }
        }
        // load with keepAlive "0" EJECTS (Ollama loads then unloads) but the Host STILL marks it held
        // in Always-ready → exactly the idle-ejected-but-held state; nil uses the mode default (load).
        func load(keepAlive: String?) async {
            var b: [String: Any] = ["catalogId": tag, "confirmed": true]
            if let keepAlive { b["keepAlive"] = keepAlive }
            await post(pairing.loadURL, b)
            if keepAlive == "0" {
                await waitEjected() // don't ask until the model has really left memory
            } else {
                try? await Task.sleep(nanoseconds: 1_500_000_000) // let a real load settle
            }
        }
        func ask(_ q: String) async -> Bool {
            let chat = ChatSession()
            chat.suppressTitleGeneration = true // else its async reload defeats the test ejects
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            await lib.groundedSend(query: q, store: self, chat: chat)
            let answered = (chat.messages.last { $0.role == .assistant }?.text.isEmpty == false)
            if let err = chat.lastError { NSLog("[ResidencyGauntlet]   refused: %@", String(err.prefix(90))) }
            return answered && chat.lastError == nil
        }
        // Brief BZ — the window the model runner was actually LOADED at, read straight from Ollama's
        // /api/ps (the Simulator shares the Mac's loopback, and the scratch Host runs --ollama
        // 127.0.0.1:11434). The invariant: every Host load binds num_ctx 20480, so a mode switch
        // leaves ollama ps at 20480 — NOT the 4096 default that forced a reload on the first ask.
        func loadedCtx() async -> Int {
            guard let url = URL(string: "http://127.0.0.1:11434/api/ps") else { return -1 }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return -1 }
            for m in models where (m["name"] as? String) == tag || (m["model"] as? String) == tag {
                if let c = m["context_length"] as? Int { return c }
            }
            return -1
        }
        let Q = "What do my lab test results reveal?"
        var rows: [String] = []; var pass = 0; var total = 0
        func check(_ label: String, want: Bool, got: Bool) {
            total += 1; let ok = (want == got); if ok { pass += 1 }
            rows.append("| \(label) | \(want ? "serve" : "refuse") | \(got ? "served" : "refused") | \(ok ? "✅ PASS" : "❌ FAIL") |")
            NSLog("[ResidencyGauntlet] %@ want=%@ got=%@ %@", label, want ? "serve" : "refuse", got ? "served" : "refused", ok ? "PASS" : "FAIL")
        }
        func checkCtx(_ label: String, want: Int, got: Int) {
            total += 1; let ok = (want == got); if ok { pass += 1 }
            rows.append("| \(label) | ctx \(want) | ctx \(got) | \(ok ? "✅ PASS" : "❌ FAIL") |")
            NSLog("[ResidencyGauntlet] %@ want=ctx:%d got=ctx:%d %@", label, want, got, ok ? "PASS" : "FAIL")
        }

        await setMode("dynamic"); await load(keepAlive: "0")           // DYNAMIC cold → auto-loads
        check("dynamic-cold", want: true, got: await ask(Q))
        await setMode("manual"); await load(keepAlive: "0")            // MANUAL cold → refuses (no auto-load)
        check("manual-cold", want: false, got: await ask(Q))
        await setMode("always-on"); await load(keepAlive: nil)        // ALWAYS-READY resident → serves
        checkCtx("mode-switch-load-ctx", want: 20480, got: await loadedCtx())  // ★ BZ: the LOAD bound 20480, not Ollama's 4096 (checked BEFORE any ask)
        check("always-ready-resident", want: true, got: await ask(Q))
        await load(keepAlive: "0")                                     // ★ idle-eject (held) → ask → reload-on-demand
        check("always-ready-idle-ejected+ask", want: true, got: await ask(Q))
        await setMode("dynamic")                                       // reset to the default

        NSLog("[ResidencyGauntlet] ── TABLE ──")
        NSLog("[ResidencyGauntlet] | scenario | expect | got | verdict |")
        for r in rows { NSLog("[ResidencyGauntlet] %@", r) }
        NSLog("[ResidencyGauntlet] RESULT %d/%d PASS", pass, total)
        NSLog("[ResidencyGauntlet] done")
    }
    #endif

    // MARK: - Sample library (Brief N §2)

    /// Seed the bundled sample library on a genuinely fresh, empty install. No-op
    /// otherwise (marker already present, or the corpus already has nodes — so an
    /// existing user, including T's dev corpus, is never seeded over). The file
    /// copy runs OFF the main actor (detached); afterward the in-memory corpus is
    /// refreshed so the rest of `load()` sees the seeded nodes.
    func seedSampleLibraryIfNeeded() async {
        #if DEBUG
        // UI-first rule — the `-UITestLibrary` scratch must stay EMPTY so a real-UI test's "newest
        // entry" is always the one IT just created; never seed the onboarding sample into it.
        // live-18 (1) — `-UITestSampleLibrary` opts a scratch library INTO the sample (the carousel rows need ≥ 20 cards).
        if ProcessInfo.processInfo.arguments.contains("-UITestLibrary"),
           !ProcessInfo.processInfo.arguments.contains("-UITestSampleLibrary") { return }
        #endif
        guard let root = await service.containerRootURL() else { return }
        guard nodes.isEmpty,
              let bundle = SampleLibrarySeeder.bundledLibraryURL(),
              SampleLibrarySeeder.shouldSeed(containerRoot: root) else {
            applySampleManifest(SampleLibrarySeeder.loadManifest(containerRoot: root))
            return
        }
        let start = Date()
        do {
            let manifest = try await Task.detached(priority: .userInitiated) {
                try SampleLibrarySeeder.seed(containerRoot: root, bundleRoot: bundle)
            }.value
            // Sample-map FREEZE — a fresh install just seeded the sample, so bake its Map layout +
            // territory colours (FILM = yellow): restore the bundled snapshot so EVERY install and the
            // App Store screenshots match. MUST run BEFORE `refreshCorpusFromDisk` — that refresh triggers
            // the reactive `anchor-change` re-form, which would FRESH-form (ignoring the freeze) if the
            // freeze weren't armed yet. Arming first means that re-form hits the frozen guard and restores
            // the baked layout. Persisted to disk so later launches restore it via the normal path.
            await loadAndFreezeBakedSampleMapLayout()
            await refreshCorpusFromDisk()
            applySampleManifest(manifest)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            print("[SampleSeed] seeded \(manifest.nodeIDs.count) node(s), \(manifest.collectionIDs.count) collection(s) in \(ms)ms")
        } catch {
            print("[SampleSeed] seed error: \(error)")
        }
    }

    /// Sample-map FREEZE — read the baked Map layout shipped at `SampleLibrary/map_layout.json` and inject
    /// it so the fresh-install sample Map is DETERMINISTIC (identical positions + territory colours, FILM
    /// yellow, on every install and in the App Store screenshots). The file is a per-scope
    /// `[CanvasScope.key: TerritoryLayoutSnapshot]` dict. We (1) set it in memory + persist it to the
    /// container (so later launches restore it via the normal map-relayout path), and (2) arm
    /// `frozenTerritoryScopes` so THIS launch's async-seed re-form restores it instead of forming fresh.
    /// No-op when the file isn't bundled. The freeze releases itself once the corpus no longer matches.
    private func loadAndFreezeBakedSampleMapLayout() async {
        guard let bundleRoot = SampleLibrarySeeder.bundledLibraryURL() else { return }
        let url = bundleRoot.appendingPathComponent("map_layout.json")
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder.airPad.decode([String: TerritoryLayoutSnapshot].self, from: data),
              !dict.isEmpty else {
            print("[SampleBake] no bundled map_layout.json (skipping freeze)")
            return
        }
        for (k, v) in dict { territoryLayouts[k] = v; frozenTerritoryScopes.insert(k) }
        try? await service.saveTerritoryLayouts(territoryLayouts)
        print("[SampleBake] baked sample Map layout — froze \(dict.count) scope(s): \(dict.keys.sorted())")
    }

    /// Brief U Step 3 — add the sample library ON DEMAND (Settings), over a corpus
    /// that already has the user's own nodes. Distinct from `seedSampleLibraryIfNeeded`
    /// (the launch auto-seed, gated on an EMPTY corpus): this bypasses that gate but
    /// still refuses to double-seed (marker present). The seeder merges by id, so a
    /// user's own collections/tags are untouched and the manifest records only what
    /// was newly written. Reconcilers are re-armed so the added nodes' catalog/block
    /// indexes update this session — the baked card.json/blocks.json ride along, so
    /// retrieval works immediately and the reconciler pass is a fast fingerprint refresh.
    func addSampleLibrary() async {
        guard !LibraryFormatGuard.isReadOnly else { noteNewerFormat(refused: true); return }   // 1.0r S0
        guard let root = await service.containerRootURL() else { return }
        guard !SampleLibrarySeeder.markerExists(containerRoot: root),
              let bundle = SampleLibrarySeeder.bundledLibraryURL() else { return }
        do {
            let manifest = try await Task.detached(priority: .userInitiated) {
                try SampleLibrarySeeder.seed(containerRoot: root, bundleRoot: bundle)
            }.value
            await refreshCorpusFromDisk()
            applySampleManifest(manifest)
            print("[SampleSeed] on-demand seeded \(manifest.nodeIDs.count) node(s), \(manifest.collectionIDs.count) collection(s)")
            armCatalogBackfill()
            armBlockBackfill()
        } catch {
            print("[SampleSeed] on-demand seed error: \(error)")
        }
    }

    /// Remove the seeded sample library — every seeded node + its collection, plus
    /// any seeded tag/field-def/chat no SURVIVING node references. Nodes are deleted
    /// only by recorded id, so a user's own nodes are never touched; safe after the
    /// user has added their own notes.
    func removeSampleLibrary() async {
        guard !LibraryFormatGuard.isReadOnly else { noteNewerFormat(refused: true); return }   // 1.0r S0
        guard let root = await service.containerRootURL() else { return }
        do {
            let removed = try await Task.detached(priority: .userInitiated) {
                try SampleLibrarySeeder.remove(containerRoot: root)
            }.value
            await refreshCorpusFromDisk()
            applySampleManifest(SampleLibrarySeeder.loadManifest(containerRoot: root))
            if let removed { print("[SampleSeed] removed \(removed.nodeIDs.count) seeded node(s)") }
        } catch {
            print("[SampleSeed] remove error: \(error)")
        }
    }

    /// Re-read nodes / tags / collections / field definitions from disk into the
    /// live store (after a seed or removal). Chats reload lazily via ChatStore.
    private func refreshCorpusFromDisk() async {
        do {
            let loaded = try await service.loadAllNodes()
            var normalized = loaded
            for i in normalized.indices { Self.normalizeAtomicsToFront(&normalized[i]) }
            let loadedTags = try await service.loadTags()
            let loadedCollections = try await service.loadCollections()
            let loadedFieldDefinitions = (try await service.loadFieldDefinitions())?.definitions ?? []
            let loadedCollectionColors = (try? await service.loadCollectionColors()) ?? [:]   // Mac batch E6
            // 1.0r S1d — one synchronous commit, entries LAST (see `load()`): the seeded sample's first Map pass
            // must see its anchor tags + collections, or it places every orb in the fallback pile and re-forms.
            tags = loadedTags
            if let loadedCollections { collections = loadedCollections }
            collectionColors = loadedCollectionColors
            fieldDefinitions = loadedFieldDefinitions
            nodes = normalized.sorted { $0.createdAt > $1.createdAt }
        } catch {
            print("[SampleSeed] corpus refresh error: \(error)")
        }
    }

    // MARK: - Add new nodes

    /// Saves an audio file, then saves the node. Use this for voice captures.
    func addNodeWithAudio(_ node: Node, audioURL: URL, audioItemID: String, position: CGPoint) async {
        if await newerFormatRefusesCapture() { return }   // 1.0r S0
        do {
            try await service.saveItemFile(
                nodeID: node.id,
                itemID: audioItemID,
                sourceURL: audioURL,
                fileExtension: "m4a"
            )
        } catch {
            print("[CorpusStore] Audio file save error: \(error)")
        }
        await addNode(node, position: position)
    }

    #if DEBUG
    /// live-17 (2c) — `CanvasLayoutRaceSelfTest`: the store's memory as at a cold launch (no entries, the default empty
    /// layout), the disk untouched.
    func debugColdLaunchState() {
        nodes = []
        canvasLayout = CanvasLayout(version: 1, updatedAt: Date(), positions: [:])
        canvasLayoutLoaded = false
    }
    func debugDiskCanvasLayout() async throws -> CanvasLayout? { try await service.loadCanvasLayout() }
    func debugWriteDiskCanvasLayout(_ layout: CanvasLayout) async throws { try await service.saveCanvasLayout(layout) }
    #endif

    func addNode(_ node: Node, position: CGPoint) async {
        if await newerFormatRefusesCapture() { return }   // 1.0r S0 — no new entries in a newer library
        // live-17 (2c) — no copy of `canvasLayout` before the awaits: a capture during the launch load copied the EMPTY
        // default and saved a layout holding only itself over every saved position. The position goes into the LIVE
        // layout after the save; it's persisted now if the layout has loaded, else the load merges and persists it.
        let newPosition = CanvasPosition(x: Double(position.x), y: Double(position.y))
        do {
            try await saveAndEnqueue(node)
            #if DEBUG
            // A3 — `-AddNodeLatencyMs <n>`: hold this capture's continuation between its save and its insert, as a busy
            // main thread on device does at launch, so the initial load can land in between (the duplicate-entry race).
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-AddNodeLatencyMs"),
               i + 1 < ProcessInfo.processInfo.arguments.count, let ms = UInt64(ProcessInfo.processInfo.arguments[i + 1]) {
                try? await Task.sleep(nanoseconds: ms * 1_000_000)
            }
            #endif
            canvasLayout.positions[node.id] = newPosition
            canvasLayout.updatedAt = Date()
            if canvasLayoutLoaded {
                try await service.saveCanvasLayout(canvasLayout)
            } else {
                print("[Store] live-17 addNode \(node.id) during the launch load — its position joins the loaded layout")
            }
            // A3 — one id, one node: if the launch load already brought this node in from disk (it read the file this
            // call just saved), take that slot instead of inserting a second copy.
            if let existing = nodes.firstIndex(where: { $0.id == node.id }) {
                print("[Store] A3 addNode \(node.id) already in the store (the launch load read it) — replaced, not duplicated")
                nodes[existing] = node
            } else {
                nodes.insert(node, at: 0)
            }
            // F1 — the save above ran before the insert, so its stamp couldn't land on the node: set it now (without it
            // an entry made here had no version to compare, a remote delete didn't remove it, and any later write
            // recreated it).
            if let own = lastWrittenRevision[node.id], let i = nodes.firstIndex(where: { $0.id == node.id }),
               nodes[i].syncBase == nil {
                nodes[i].syncBase = own
            }
        } catch {
            print("[CorpusStore] Save error: \(error)")
        }
        // Capture path is intentionally analysis-free (decisions.md 2026-07-06):
        // corpus-wide clustering + neighborhoods + layout no longer run as a
        // side effect of capture — the interaction clock must never block on the
        // corpus clock. The note opens immediately; analysis runs on the explicit
        // Analyze button or the idle fallback armed below.
        armIdleAnalysis()
        // Thread analysis is gated on batchProcessingComplete (end of Phase 4) — see batchImportText.
        // Single-node insert does not trigger evaluation against an incomplete corpus (SB123).
    }

    /// Persist the tag-anchored Map's derived geography so a relaunch restores it
    /// (map-relayout fix). The canvas passes a card-basis snapshot only. Updates
    /// the in-memory copy immediately (for same-session restores) and writes the
    /// file off-actor, fire-and-forget: a write failure just means the next launch
    /// re-forms (harmless), so it never blocks the interaction clock.
    func persistTerritoryLayout(_ snapshot: TerritoryLayoutSnapshot, for scope: CanvasScope) {
        territoryLayouts[scope.key] = snapshot
        let dict = territoryLayouts
        Task { try? await service.saveTerritoryLayouts(dict) }
    }

    /// Creates a new link node from a URL and kicks off the OG-fetch + AI
    /// pipeline in the background. Returns once the node has landed in the
    /// store (so callers can immediately present receipts or navigate to it);
    /// the OG metadata + title upgrade + AI processing continue silently
    /// after return.
    ///
    /// Extracted from `QuikCaptureView.createLinkNode` (AT19.3c) so the
    /// in-app capture overlay can share the pipeline without duplicating
    /// the OG/AI orchestration. QuikCapture's receipt overlay UX stays on
    /// the QuikCapture side — it just calls this and uses the returned IDs.
    @discardableResult
    func addLinkNode(url: URL, targetCollectionID: String?) async -> (nodeID: String, itemID: String) {
        let nodeID = UUID().uuidString
        let itemID = UUID().uuidString
        let now = Date()
        let initialTitle = url.host ?? url.absoluteString

        let item = NodeItem(
            id: itemID,
            type: .link,
            createdAt: now,
            content: nil,
            file: nil,
            description: nil,
            transcript: nil,
            durationSeconds: nil,
            url: url.absoluteString,
            title: initialTitle,
            preview: nil
        )
        let stamp = NodeCollection.captureStamp(forCollectionID: targetCollectionID)
        let node = Node(
            id: nodeID,
            createdAt: now,
            updatedAt: now,
            title: initialTitle,
            summary: "",
            tags: [],
            mood: nil,
            isMeta: false,
            provenance: nil,
            threads: [],
            location: nil,
            items: [item],
            domain: nil,
            domainConfirmed: false,
            needsAIProcessing: true,
            journalDate: stamp.journalDate,
            collectionIDs: stamp.collectionIDs
        )
        let position = CGPoint(
            x: Double.random(in: -80...80),
            y: Double.random(in: -80...80)
        )

        // Eager OG fetch: detached so it runs in parallel with addNode and
        // survives this function's return — the inner pipeline awaits its
        // value below. Mirrors the `async let fetchTask` shape of the
        // pre-refactor QuikCapture path.
        let fetchHandle = Task.detached { await OGMetadataService().fetch(url: url) }

        await addNode(node, position: position)
        if let cid = targetCollectionID {
            markCollectionUsed(cid)
        }

        // Continue OG + title upgrade + AI in the background. Caller has
        // already received the IDs and can present receipts / navigate;
        // applyOGFetch will mutate the store live and any observer (the
        // QuikCapture receipt, the detail view's entry card) upgrades
        // in place.
        Task { [self] in
            let metadata = await fetchHandle.value
            await applyOGFetch(nodeID: nodeID, itemID: itemID, metadata: metadata)

            // Brief BP1 — route the Link-button Done through `enrichIfNeeded` (not
            // `processNodeWithAI` directly) so it PROMOTES the link-title ghost that
            // `applyOGFetch` recorded, committing it (`.model`) alongside the FM summary — one
            // Done path, no pre-Done writes. `enrichIfNeeded(.committed)` resolves the same
            // `.automatic` posture `.captureDone` did.
            await enrichIfNeeded(nodeID: nodeID)
        }

        return (nodeID, itemID)
    }

    // MARK: - Journal find-or-create (Dashboard Stage 2)

    /// Returns today's journal Node, creating it if it doesn't exist yet.
    ///
    /// Journal nodes are identified by `Node.journalDate` matching the start of
    /// some day; one node per day. Lookup compares against
    /// `Calendar.current.startOfDay(for: Date())` so a journal entry written
    /// late at night is the same node as one written that morning, but a new
    /// day always rolls over to a fresh node at midnight local time.
    ///
    /// On first create, an empty text item is appended via
    /// `appendEmptyTextItem` so the detail view auto-focuses the editor — the
    /// journal prompt's "drop me into writing" intent. Returning to an
    /// existing journal node does NOT auto-append; the user picks up where
    /// they left off, or taps "+" inside detail to add another entry.
    func findOrCreateTodayJournalNode() async -> Node? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        // ws-card-catalog Change C — match on `isJournalEntry`, NOT `journalDate`
        // alone. `journalDate` marks Journal-*collection* membership, so a note
        // merely filed into Journal would otherwise hijack this prompt (and, being
        // more recent, win). The day's real entry is the one THIS function created.
        if let existing = nodes.first(where: { node in
            guard node.isJournalEntry, let d = node.journalDate else { return false }
            return cal.isDate(d, inSameDayAs: today)
        }) {
            return existing
        }
        let now = Date()
        let f = DateFormatter()
        f.dateFormat = "MMMM d, yyyy"
        let title = "Journal · \(f.string(from: now))"
        let node = Node(
            id: UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            title: title,
            summary: "",
            tags: [],
            journalDate: today,
            isJournalEntry: true,
            entrySchemaVersion: 1
        )
        await addNode(node, position: .zero)
        _ = await appendEmptyTextItem(nodeID: node.id)
        return nodes.first(where: { $0.id == node.id })
    }

    /// Creates a fresh, untitled blank node with a live empty text item for the
    /// capture-mode surface (the Dashboard "+"). Unlike the journal node this is
    /// not date-bound — each capture session starts a new node that lands in
    /// Recents on Done. The empty text item flags `pendingAutoFocusItemID` so the
    /// note opens with the keyboard up.
    /// Brief CD fix — nodes that are a FRESH capture still being composed (created by `createCaptureNode`,
    /// not yet Done). This is the ROBUST "is this surface composing a new entry" signal: it lives on the
    /// store, so navigation lifecycle can't clear it the way `router.isCapturing` can (the detail-exit
    /// handler in ContentView was clearing `isCapturing` during the "+"→push, so the ghost gate +
    /// live-commit saw capture=false and nothing surfaced). Added at create, removed at Done/cancel.
    @ObservationIgnored var composingNodeIDs: Set<String> = []

    /// True while `nodeID` is a fresh capture being composed. The ghost gate + the note live-commit use
    /// this (not the fragile `router.isCapturing`), so every input path works on both capture surfaces.
    func isComposing(nodeID: String) -> Bool { composingNodeIDs.contains(nodeID) }

    /// Capture ended (Done or cancel) → stop treating the node as composing (so a re-opened entry never
    /// shows a ghost — rule 5b).
    func endComposing(nodeID: String) { composingNodeIDs.remove(nodeID) }

    func createCaptureNode() async -> Node? {
        if await newerFormatRefusesCapture() { return nil }   // 1.0r S0
        let now = Date()
        let node = Node(
            id: UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            title: "",
            summary: "",
            tags: [],
            entrySchemaVersion: 1
        )
        await addNode(node, position: .zero)
        _ = await appendEmptyTextItem(nodeID: node.id)
        composingNodeIDs.insert(node.id)   // Brief CD fix — mark it composing (robust capture signal)
        // Launchpad: the note is one of four equal capture choices, so do NOT
        // auto-raise the keyboard on open. `appendEmptyTextItem` primes
        // autofocus; clear it so capture mode opens calm (tap the note for text).
        pendingAutoFocusItemID = nil
        return nodes.first(where: { $0.id == node.id })
    }

    // MARK: - Update existing nodes

    func updateNode(_ updated: Node, origin: SyncOrigin = .user) async {
        guard let idx = nodes.firstIndex(where: { $0.id == updated.id }) else { return }
        let privacyChanged = nodes[idx].isPrivate != updated.isPrivate
        nodes[idx] = updated
        if privacyChanged { NotificationCenter.default.post(name: ChatCopies.changed, object: nil) }   // Part E — ruling 10
        do {
            try await saveAndEnqueue(updated, origin: origin)
        } catch {
            print("[CorpusStore] Update error: \(error)")
        }
    }

    /// The entry header's edits (title / summary: nil = not edited by the user; tags as shown), compared with the
    /// FRESHEST node: only a field whose value differs (or a title / summary the user typed that isn't yet marked as
    /// theirs) is written, so an unedited fire is a no-op. Batch B fix-up F1: the header used to re-save an edited title
    /// with a new `updatedAt` on every flush — a user write that brought back an entry deleted on another device.
    func commitHeaderEdits(nodeID: String, title: String?, summary: String?, tags: [String]) async {
        guard let fresh = nodes.first(where: { $0.id == nodeID }) else { return }
        let titleChanged = title.map { $0 != fresh.title || fresh.titleSource != .user } ?? false
        let summaryChanged = summary.map { $0 != fresh.summary || fresh.summarySource != .user } ?? false
        let tagsChanged = fresh.tags != tags
        defer {   // F2 — saved (or nothing to save): the header's drafts go
            if let title { LocalDrafts.clear("title:\(nodeID)", ifText: title) }
            if let summary { LocalDrafts.clear("summary:\(nodeID)", ifText: summary) }
        }
        guard titleChanged || summaryChanged || tagsChanged else { return }
        // ws-card-catalog Change A — write via mutateNode (fresh read-modify-write) so this title/summary/tags save
        // never blind-overwrites `.items` with a stale snapshot. Title/summary stamp `.user` (the user authored them);
        // tags carry `.user` provenance; sources for removed tags are dropped.
        await mutateNode(id: nodeID) { n in
            if titleChanged, let title { n.title = title; n.titleSource = .user }
            if summaryChanged, let summary { n.summary = summary; n.summarySource = .user }
            if tagsChanged {
                n.tags = tags
                let editedSet = Set(tags)
                for name in tags { n.tagSources[name] = TagOrigin(source: .user) }
                for name in n.tagSources.keys where !editedSet.contains(name) { n.tagSources.removeValue(forKey: name) }
            }
            n.updatedAt = Date()
        }
    }

    /// Race-safe node write: read the node FRESH at call time, apply `body` in
    /// place, persist. `body` is synchronous, so there is no suspension between
    /// the read and the write — no caller can hold a stale whole-node snapshot
    /// (incl. `.items`) across an `await` and clobber a concurrent writer. This
    /// is the funnel for every field-scoped mutation; whole-node `updateNode`
    /// stays for callers that legitimately replace the entire node (create/import).
    /// No-op if the node is gone.
    func mutateNode(id: String, origin: SyncOrigin = .user, _ body: (inout Node) -> Void) async {
        guard let idx = nodes.firstIndex(where: { $0.id == id }) else { return }
        var node = nodes[idx]
        body(&node)
        await updateNode(node, origin: origin)
    }

    // MARK: - Backlinks (user connections)
    // The ONLY write paths into `Node.connections` — the system never
    // auto-writes it (hybrid-authorship: the user authors relations). Backlinks
    // are bidirectional: both endpoints carry a `NodeConnection` sharing one
    // edge `id`, so a pair is created and removed as a unit.

    /// True when a user backlink already joins `sourceID` → `targetID` at the
    /// given target-entry granularity. Dedup guard for the creation flow.
    func connectionExists(from sourceID: String, to targetID: String, targetEntryID: String?) -> Bool {
        guard let src = nodes.first(where: { $0.id == sourceID }) else { return false }
        return src.connections.contains { $0.nodeID == targetID && $0.entryID == targetEntryID }
    }

    /// Draw a user backlink between two nodes, bidirectionally. Both endpoints
    /// get a `NodeConnection` sharing one `id`; `targetEntryID` optionally
    /// qualifies the entry the source points at, `sourceEntryID` the entry the
    /// target points back at. No-op on self-link or an exact duplicate.
    /// Returns whether an edge was created.
    @discardableResult
    func addConnection(from sourceID: String,
                       sourceEntryID: String? = nil,
                       to targetID: String,
                       targetEntryID: String? = nil) async -> Bool {
        guard sourceID != targetID else { return false }
        guard let sIdx = nodes.firstIndex(where: { $0.id == sourceID }),
              let tIdx = nodes.firstIndex(where: { $0.id == targetID }) else { return false }
        // Dedup at the same neighbour + target-entry granularity.
        if nodes[sIdx].connections.contains(where: { $0.nodeID == targetID && $0.entryID == targetEntryID }) {
            return false
        }
        let edgeID = UUID().uuidString
        nodes[sIdx].connections.append(NodeConnection(id: edgeID, nodeID: targetID, entryID: targetEntryID))
        nodes[tIdx].connections.append(NodeConnection(id: edgeID, nodeID: sourceID, entryID: sourceEntryID))
        await persistConnectionPair(sIdx, tIdx)
        return true
    }

    /// Remove a user backlink from BOTH endpoints by its shared edge `id`.
    func removeConnection(id edgeID: String, from nodeID: String) async {
        guard let nIdx = nodes.firstIndex(where: { $0.id == nodeID }),
              let edge = nodes[nIdx].connections.first(where: { $0.id == edgeID }) else { return }
        let otherID = edge.nodeID
        nodes[nIdx].connections.removeAll { $0.id == edgeID }
        if let oIdx = nodes.firstIndex(where: { $0.id == otherID }) {
            nodes[oIdx].connections.removeAll { $0.id == edgeID }
            await persistConnectionPair(nIdx, oIdx)
        } else {
            do { try await saveAndEnqueue(nodes[nIdx]) }
            catch { print("[CorpusStore] connection persist error: \(error)") }
        }
    }

    /// Persist both endpoints of an edge. Snapshots before the first `await` so
    /// a reentrant mutation during the save can't corrupt the second write.
    private func persistConnectionPair(_ i: Int, _ j: Int) async {
        let a = nodes[i], b = nodes[j]
        do {
            try await saveAndEnqueue(a)
            try await saveAndEnqueue(b)
        } catch {
            print("[CorpusStore] connection persist error: \(error)")
        }
    }

    /// Stage 3.1a — lazy per-node migration to the entry-primitive schema.
    /// Called from `NodeDetailView.onAppear` so a node is only migrated when
    /// the user actually opens it; the corpus is never bulk-walked at launch.
    /// No-op when the node is already at the current schema version, so
    /// repeated calls during a session are cheap.
    func ensureEntrySchema(forNodeID nodeID: String) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var node = nodes[idx]
        let didMigrate = migrateEntrySchemaIfNeeded(&node)
        guard didMigrate else { return }
        nodes[idx] = node
        do {
            try await saveAndEnqueue(node, origin: .background)
        } catch {
            print("[CorpusStore] ensureEntrySchema: saveNode error for \(nodeID): \(error)")
        }

        // Stage 4.6 commit 2 fix — kick document extraction for every
        // `.document` entry whose `documentItems[0]` lacks an
        // `extractionAttemptedAt` marker AND whose fileType is in the
        // extractor's supported set. Migration is the moment legacy
        // entries acquire `documentItems`; coupling extraction here
        // removes view-lifecycle as the trigger surface for the
        // legacy-entry-first-open race that left pre-4.6 documents
        // stuck (their view-side `.task` fired before migration
        // populated documentItems, returned early, then never
        // re-fired). The `.task` in `DocumentEntryBody` remains as a
        // safety net and as the primary trigger for new captures via
        // `addDocumentEntry` (where migration doesn't run). Multi-doc
        // gallery entries trigger extraction via `DocumentGalleryTile`'s
        // own `.task`, same staleness-gated shape.
        //
        // Fire-and-forget: each Task awaits `extract()` then routes
        // through `applyDocumentExtraction`. The outer call returns
        // immediately so the caller (NodeDetailView.onAppear) isn't
        // blocked on N file decodes.
        let kickoffTargets: [(entryID: String, documentItem: DocumentItem)] =
            node.items.compactMap { item in
                guard item.type == .document,
                      let documentItem = item.documentItems?.first,
                      documentItem.extractionAttemptedAt == nil,
                      DocumentExtractionService.supportedExtensions.contains(documentItem.fileType.lowercased())
                else { return nil }
                return (item.id, documentItem)
            }
        let capturedNodeID = nodeID
        for target in kickoffTargets {
            let documentItem = target.documentItem
            let entryID = target.entryID
            Task {
                guard let url = await documentFileURL(for: documentItem, nodeID: capturedNodeID) else { return }
                let extraction = await DocumentExtractionService().extract(
                    fileURL: url,
                    fileType: documentItem.fileType
                )
                await applyDocumentExtraction(
                    nodeID: capturedNodeID,
                    entryID: entryID,
                    documentItemID: documentItem.id,
                    extraction: extraction
                )
            }
        }
    }

    // MARK: - Append items to existing nodes

    func appendItemToNode(nodeID: String, item: NodeItem) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        updated.items.append(item)
        updated.updatedAt = Date()
        await updateNode(updated)
        // Automatic enrichment on content-add — the append counterpart to
        // updateTextItem's trigger. PastePad drops pasted text into a NEW entry
        // through here (not updateTextItem), so without this a pasted note never
        // gets an FM title/summary. Same debounced, fill-empty-gated, fresh-read
        // scheduler — self-gates to text-bearing, un-enriched nodes, so it's a
        // no-op for media-only appends.
        scheduleEnrichment(nodeID: nodeID)
    }

    // MARK: - Voice transcript (Arc B, T 2026-10-12: one transcript, editable in place, extractable)

    /// Edit a Voice item's transcript in place. The first edit keeps the recognised text in
    /// `transcriptOriginal` (the "Edited" mark + "Restore original"); editing back to it clears the mark.
    func updateTranscript(itemID: String, nodeID: String, newText: String) async {
        var didChange = false
        await mutateNode(id: nodeID) { n in
            guard let i = n.items.firstIndex(where: { $0.id == itemID && $0.type == .audio }) else { return }
            let current = n.items[i].transcript ?? ""
            guard current != newText else { return }
            didChange = true
            if n.items[i].transcriptOriginal == nil { n.items[i].transcriptOriginal = current }
            n.items[i].transcript = newText
            if newText == n.items[i].transcriptOriginal { n.items[i].transcriptOriginal = nil }
            let now = Date()
            n.items[i].updatedAt = now
            n.updatedAt = now
        }
        // The transcript is the Voice item's words, edited like a note's: the same quiet re-offer a note edit gets.
        if didChange { scheduleEnrichment(nodeID: nodeID) }
    }

    /// Commit a transcript still being typed (the field keeps focus while a "…" menu opens). Removing the draft
    /// tells the field its words were taken: it ends editing and shows the store's text from then on.
    func commitTranscriptDraft(itemID: String, nodeID: String) async {
        guard let text = transcriptDrafts.removeValue(forKey: itemID) else { return }
        await updateTranscript(itemID: itemID, nodeID: nodeID, newText: text)
    }

    /// "Restore original" — back to the recognised transcript; the mark goes away.
    func restoreTranscript(itemID: String, nodeID: String) async {
        await commitTranscriptDraft(itemID: itemID, nodeID: nodeID)
        var didChange = false
        await mutateNode(id: nodeID) { n in
            guard let i = n.items.firstIndex(where: { $0.id == itemID && $0.type == .audio }),
                  let original = n.items[i].transcriptOriginal else { return }
            n.items[i].transcript = original
            n.items[i].transcriptOriginal = nil
            let now = Date()
            n.items[i].updatedAt = now
            n.updatedAt = now
            didChange = true
        }
        if didChange { scheduleEnrichment(nodeID: nodeID) }
    }

    /// "Extract as text" — copy the transcript into a NEW text item in the same entry, placed right below the
    /// Voice item, and highlight it briefly. The Voice item keeps its transcript (a copy, never a move).
    @discardableResult
    func extractTranscript(itemID: String, nodeID: String) async -> String? {
        await commitTranscriptDraft(itemID: itemID, nodeID: nodeID)
        guard let node = nodes.first(where: { $0.id == nodeID }),
              let voice = node.items.first(where: { $0.id == itemID && $0.type == .audio }),
              let text = voice.transcript, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let now = Date()
        var newItem = NodeItem(id: UUID().uuidString, type: .text, createdAt: now, content: text,
                               displayName: nil, isExpanded: true, updatedAt: now)
        newItem.firstParaExplicitBody = true   // a transcript reads as body text, not as the note's title line
        newItem.extractedFromItemID = itemID   // counts once while it reads the same (`Node.countedItems`)
        await mutateNode(id: nodeID) { n in
            let at = min((n.items.firstIndex(where: { $0.id == itemID }) ?? (n.items.count - 1)) + 1, n.items.count)
            n.items.insert(newItem, at: at)
            // Same side of the card fold as its Voice item (an authored fold is honoured; nil stays nil).
            if let f = n.foldIndex, at <= f { n.foldIndex = f + 1 }   // voice above the fold ⇔ at ≤ f
            n.updatedAt = now
        }
        recentlyExtractedItemID = newItem.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            if self?.recentlyExtractedItemID == newItem.id { self?.recentlyExtractedItemID = nil }
        }
        return newItem.id
    }

    /// "Append to…" — add the transcript to the end of an existing text item in the same entry.
    func appendTranscript(itemID: String, toTextItemID textID: String, nodeID: String) async {
        await commitTranscriptDraft(itemID: itemID, nodeID: nodeID)
        guard let node = nodes.first(where: { $0.id == nodeID }),
              let text = node.items.first(where: { $0.id == itemID && $0.type == .audio })?.transcript,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await mutateNode(id: nodeID) { n in
            guard let t = n.items.firstIndex(where: { $0.id == textID && $0.type == .text }) else { return }
            let existing = n.items[t].content ?? ""
            n.items[t].content = existing.isEmpty ? text : existing + "\n\n" + text
            let now = Date()
            n.items[t].updatedAt = now
            n.updatedAt = now
        }
        recentlyExtractedItemID = textID
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            if self?.recentlyExtractedItemID == textID { self?.recentlyExtractedItemID = nil }
        }
    }

    // MARK: - Chat pinning (ws-chat-lane §1–3)

    /// The node a chat is pinned to — its session id appears in that node's
    /// `.chats` entry. `nil` = unpinned. DERIVED by scanning: the `.chats` entry
    /// is the single source of truth (no back-reference that could go stale), and
    /// a scan is cheap at corpus scale. Enforces one-node-per-chat on read.
    func nodePinned(forChatID chatID: UUID) -> Node? {
        let idString = chatID.uuidString
        return nodes.first { node in
            node.items.contains { $0.type == .chats && ($0.chatSessionIDs ?? []).contains(idString) }
        }
    }

    /// Pins a chat to a node — a REFERENCE, not a move (the chat stays in
    /// `ChatStore`). Enforces ONE node per chat: the session id is removed from
    /// any OTHER node's `.chats` entry first. Idempotent. Creates the node's
    /// `.chats` entry at the TOP of the entry stream (above the user's payload —
    /// a pinned chat is an active thread, not a footnote) when absent.
    func pinChat(chatID: UUID, toNodeID nodeID: String) async {
        let idString = chatID.uuidString
        for other in nodes where other.id != nodeID {
            if other.items.contains(where: { $0.type == .chats && ($0.chatSessionIDs ?? []).contains(idString) }) {
                await removeChatSessionID(idString, fromNodeID: other.id)
            }
        }
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        if let entryIdx = updated.items.firstIndex(where: { $0.type == .chats }) {
            var ids = updated.items[entryIdx].chatSessionIDs ?? []
            guard !ids.contains(idString) else { return }
            ids.append(idString)
            updated.items[entryIdx].chatSessionIDs = ids
        } else {
            let entry = NodeItem(id: UUID().uuidString, type: .chats, createdAt: Date(), chatSessionIDs: [idString])
            // TOP of the payload: after the atomic prefix (rating/field are always
            // card-visible), before the user's first content entry.
            let insertAt = updated.items.firstIndex(where: { !$0.type.isAtomic }) ?? updated.items.count
            updated.items.insert(entry, at: insertAt)
        }
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Removes a chat's session id from a node's `.chats` entry; drops the entry
    /// entirely when it becomes empty (no ghost row). No-op if absent.
    func removeChatSessionID(_ idString: String, fromNodeID nodeID: String) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        guard let entryIdx = updated.items.firstIndex(where: { $0.type == .chats }) else { return }
        var ids = updated.items[entryIdx].chatSessionIDs ?? []
        let before = ids.count
        ids.removeAll { $0 == idString }
        guard ids.count != before else { return }
        if ids.isEmpty {
            updated.items.remove(at: entryIdx)
        } else {
            updated.items[entryIdx].chatSessionIDs = ids
        }
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Unpins a chat wherever it's pinned. Used by the delete-a-pinned-chat path.
    /// (Deleting the NODE needs no unpin call — the `.chats` entry is part of the
    /// node, so it's removed with the node; the chat survives in `ChatStore`.)
    func unpinChat(chatID: UUID) async {
        guard let node = nodePinned(forChatID: chatID) else { return }
        await removeChatSessionID(chatID.uuidString, fromNodeID: node.id)
    }

    /// Updates the text content of an existing text-type item in a node.
    /// No-op if the node or item is missing, or the content is unchanged.
    /// Bumps the item's `updatedAt` alongside the node's — the per-entry
    /// timestamp field shipped in Stage 3.1a commit (a) and is now live.
    #if DEBUG
    /// Mac batch C4 self-test — an item file's location in the library.
    func resolveItemPathForSelfTest(nodeID: String, relativePath: String) async -> URL? {
        await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }
    /// Mac batch C3 self-test — the entry as it is on disk now.
    func debugReloadFromDisk(id: String) async -> Node? {
        if case .node(let n) = await service.reloadNode(id: id) { return n }
        return nil
    }
    #endif

    func updateTextItem(itemID: String, newContent: String, nodeID: String, pieceLanded: Bool = false, enrich: Bool = true) async {
        // F2 — this text is (or already was) saved: its local draft and live mirror go, unless typing moved on.
        defer {
            if pendingItemEdits[itemID] == newContent { pendingItemEdits[itemID] = nil }
            LocalDrafts.clear("item:\(itemID)", ifText: newContent)
        }
        // Race-safe: read fresh + apply inside mutateNode so a concurrent whole-
        // node writer (saveIfChanged, enrichment) can't clobber this body edit.
        var removedImageIDs: Set<String> = []
        var didChange = false
        await mutateNode(id: nodeID) { updated in
            guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
                  updated.items[itemIdx].type == .text,
                  updated.items[itemIdx].content != newContent else { return }
            // Reap inline-image items whose tokens were removed from the note (e.g.
            // the user backspaced the image) so they don't resurface as orphaned
            // gallery cards.
            removedImageIDs = Set(MarkdownCodec.referencedImageItemIDs(in: updated.items[itemIdx].content ?? ""))
                .subtracting(MarkdownCodec.referencedImageItemIDs(in: newContent))
            let now = Date()
            updated.items[itemIdx].content = newContent
            updated.items[itemIdx].updatedAt = now
            updated.updatedAt = now
            didChange = true
        }
        guard didChange else { return }
        if !removedImageIDs.isEmpty {
            await reapInlineImages(removedImageIDs, nodeID: nodeID)
        }
        // Automatic per-node enrichment (decisions.md 2026-07-06 — enrichment is
        // fast-clock, per-node, "fires quietly on save"). This is the ONLY trigger
        // on the "+"→note-editor TEXT path — voice/link/camera call
        // processNodeWithAI from their own capture sheets, but a typed note reaches
        // the store only here, so without it a text note never gets an FM
        // title/summary (the tile falls back to raw first-words). Scheduled
        // (debounced, fresh-read) rather than fired inline so it can't run against
        // a not-yet-committed body during the Map surface's capture churn.
        guard enrich else { return }
        scheduleEnrichment(nodeID: nodeID, pieceLanded: pieceLanded)
    }

    // MARK: - Pending note-body edits (commit-before-fire)

    /// Live, in-memory mirror of note-editor text that has NOT yet reached the store.
    /// The editor (`RichTextEditor` in `TextEntryBody`) binds its text live but only
    /// persists on end-editing, so `item.content` is stale while a field is focused — the
    /// same shape as the header's `editedTitle`, but the live text lives inside a child
    /// view, out of the lever fire site's reach. This mirror is a FLUSH CHANNEL: the fire
    /// site awaits `commitPendingItemEdits` so the substrate / generate read the real
    /// note, not stale or empty text. NOT persisted, NOT observed. Keyed by item id.
    @ObservationIgnored private var pendingItemEdits: [String: String] = [:]

    /// Mirror the note editor's live text for `itemID`. Cheap, non-observed; called from
    /// the editor's `onChange`. Shared by every surface that renders `TextEntryBody`
    /// (the detail view and QuikCapture), so one channel covers both lever fire sites.
    /// F2 — `nodeID` nil = the editor's text equals what's stored (display-trimmed): mirrored, but no draft.
    func mirrorPendingItemEdit(itemID: String, text: String, nodeID: String? = nil) {
        pendingItemEdits[itemID] = text
        if flushedEditorText[itemID] != text { flushedEditorText[itemID] = nil }   // SF1 — typed on (or took the new text)
        // F2 — a local draft on every change (outside the synced folder), recovered on the next launch.
        guard let node = nodeID else { LocalDrafts.clear("item:\(itemID)"); return }
        let saved = nodes.first(where: { $0.id == node })?.items.first(where: { $0.id == itemID })?.content
        if saved != text { LocalDrafts.set("item:\(itemID)", node: node, text: text) } else { LocalDrafts.clear("item:\(itemID)") }
    }


    /// Flush any un-persisted note-body edits for this node's TEXT items into the store,
    /// AWAITED, so a caller reads committed content. Reuses `updateTextItem` (no-ops when
    /// unchanged; schedules enrichment). The lever fire site awaits this before presenting
    /// the tray — a fire-and-forget save would race the read.
    func commitPendingItemEdits(forNodeID nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        for item in node.items where item.type == .text {
            guard let text = pendingItemEdits[item.id] else { continue }
            // Sweep 2c · 6 fix (SF1) — the typing pause's queued commit holds this same text (or older): it goes, so it
            // can't land after a later write (a merge) and put the note back to what the editor had.
            captureLiveCommitTasks[item.id]?.cancel(); captureLiveCommitTasks[item.id] = nil
            await updateTextItem(itemID: item.id, newContent: text, nodeID: nodeID)
            flushedEditorText[item.id] = text
        }
        await runPendingFlushers(nodeID: nodeID)   // Mac B1 — and the header's unsaved title/summary/tags
    }

    /// Sweep 2c · 6 fix (SF1) — the editor text a flush just saved, per item, until the editor changes again. A write
    /// that follows the flush at once (a merge into this note) can reach the editor in ONE update with the flush, so the
    /// editor sees "stored text changed from before the flush to after the merge" while it shows the flushed text: it
    /// takes the new text when it shows exactly this (`TextEntryBody`), and nothing typed since is lost.
    @ObservationIgnored private var flushedEditorText: [String: String] = [:]
    func editorTextWasFlushed(itemID: String, _ text: String) -> Bool { flushedEditorText[itemID] == text }

    @ObservationIgnored private var captureLiveCommitTasks: [String: Task<Void, Never>] = [:]

    /// Brief CD fix — a typing-PAUSE commit, for CAPTURE only. The note editor otherwise persists ONLY
    /// on end-editing, so a ghost suggestion (title/summary) could never appear while you're still
    /// typing — it waited for the keyboard to drop. During a capture, a ~1 s pause in the note persists
    /// the live text (via `updateTextItem`, which schedules the eager enrichment pass), so the eager
    /// pass runs on what you've written SO FAR and the ghost appears WHILE you type — matching Quick
    /// Capture. Per-item debounce (cancel+rearm coalesces keystrokes). The CALLER gates on capture mode,
    /// so a re-opened entry is unchanged (still commits on end-editing). Safe against the editor: the
    /// `onChange(item.content)` guard (TextEntryBody) only resyncs when the user hasn't diverged, so a
    /// mid-edit persist never resets the caret. CD3's enrichment floor still caps how often it fires.
    /// live-11 (2) — `pieceLanded` (a paste): commit now, not after the pause; the eager pass skips its settle too.
    /// Batch B fix-up F2 — typing reaches the shared library on a pause of this long (or when the field loses focus),
    /// never mid-word: the other device sees whole edits. Same on iPhone, iPad and Mac. (Was 1.0 s, capture only.)
    static var typingPause: Double { legacyTypingForControl ? 1.0 : 1.75 }

    /// DEBUG `-SyncLegacyTypingForControl` — the harness's F2 positive control: the f4a12630 behaviour (1.0 s capture
    /// pause; an echo of this device's own write flushes the typing). Never in Release.
    static let legacyTypingForControl: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-SyncLegacyTypingForControl")
        #else
        return false
        #endif
    }()

    /// F2 — every note edit (not only a capture) commits on a typing pause; `enrich` = the capture's eager pass
    /// (a re-opened entry still enriches only at end-of-editing, as before).
    func scheduleCaptureLiveCommit(itemID: String, nodeID: String, text: String, pieceLanded: Bool = false, enrich: Bool = true) {
        captureLiveCommitTasks[itemID]?.cancel()
        captureLiveCommitTasks[itemID] = Task(priority: .userInitiated) { @MainActor [weak self] in
            if !pieceLanded { try? await Task.sleep(for: .seconds(Self.typingPause)) }
            guard let self, !Task.isCancelled else { return }
            self.captureLiveCommitTasks[itemID] = nil
            await self.updateTextItem(itemID: itemID, newContent: text, nodeID: nodeID, pieceLanded: pieceLanded, enrich: enrich)
        }
    }

    /// THE ENRICHMENT GATE, bound to this store's freshness key.
    ///
    /// ★ ONE QUESTION, TWO ASKERS. The eager pass (`scheduleEnrichment`) and Done
    /// (`enrichIfNeeded`, called from the capture sheet) both come through here. They
    /// used to disagree by construction — the eager pass had an inline predicate and
    /// Done had none at all, calling `processNodeWithAI` unconditionally — which is
    /// how Done came to redo two FM calls the eager pass had already made.
    ///
    /// The `moment` is the ONLY thing that differs between them, and it changes only
    /// the substrate half. See `EnrichmentGate.Moment`.
    func enrichmentNeeds(for node: Node, at moment: EnrichmentGate.Moment) -> EnrichmentGate.Needs {
        let substratePresent = !((node.substrateSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || (node.folksonomy?.isEmpty ?? true))
        // live-15 (1) — another entry's proposal is no answer for this one: the gate sees only this entry's own.
        return EnrichmentGate.needs(proposals: node.proposals?.filter { node.isBound($0) },
                                    titleSource: node.titleSource,
                                    summarySource: node.summarySource,
                                    substrateIsPresent: substratePresent,
                                    substrateContentHash: node.substrateContentHash,
                                    contentHash: cardContentHash(for: node),
                                    at: moment)
    }

    /// COMMIT-TIME enrichment — what Done calls instead of `processNodeWithAI`.
    ///
    /// ★ Done used to call `processNodeWithAI` directly, with every default and no
    /// gate at all: two FM calls, unconditionally, however much of the work the eager
    /// pass had already finished 500 ms earlier. This is that call site asking the
    /// same question every other path asks, at `.committed` — where the substrate half
    /// becomes "are you STALE?" rather than "are you MISSING?", because this is the
    /// text that will be persisted, embedded and placed.
    ///
    /// ★ It supersedes any debounced eager pass rather than racing it. Both read the
    /// node fresh and both would see pre-enrichment state if they overlapped, so both
    /// would do the same work — the exact duplication being removed. Done always has
    /// the newer content, so it wins.
    /// Brief BQ4 — at Done, drop any empty/whitespace `.text` item: the blank SCAFFOLD Note the
    /// capture starts with (`appendEmptyTextItem` → `content: ""`, or a `\n` the editor leaves), or
    /// a note the user typed into and then cleared — empty is empty at Done, per T. "Scaffold" =
    /// a `.text` item with no `meaningfulText`; emptiness is the identity, so no flag is needed.
    /// Kept only if the node has NO other content (an otherwise-empty entry keeps a place to type).
    func pruneEmptyTextItems(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let hasOtherContent = node.items.contains { $0.type != .text || AIService.meaningfulText($0.content) != nil }
        guard hasOtherContent else { return }
        let kept = node.items.filter { !($0.type == .text && AIService.meaningfulText($0.content) == nil) }
        guard kept.count != node.items.count else { return }
        await mutateNode(id: nodeID) { $0.items = kept; $0.updatedAt = Date() }
        print("[Capture] BQ4 — pruned \(node.items.count - kept.count) empty scaffold note(s) from \(nodeID)")
    }

    func enrichIfNeeded(nodeID: String, at moment: EnrichmentGate.Moment = .committed) async {
        enrichmentTasks[nodeID]?.cancel()
        enrichmentTasks[nodeID] = nil
        #if DEBUG
        if Self.debugHoldsEnrichment(nodeID) { return }
        #endif
        guard nodes.contains(where: { $0.id == nodeID }) else { return }
        // Brief BQ4 — a capture's Done drops its untouched scaffold Note before naming, so the
        // named entry holds only real content. (BQ2's `meaningfulText` already keeps an empty
        // scaffold out of the content hash, so this doesn't shift what's being named.)
        if moment == .committed {
            await pruneEmptyTextItems(nodeID: nodeID)
            endComposing(nodeID: nodeID)   // Brief CD fix — capture is Done → no longer composing (re-open shows no ghost)
        }
        // Brief BI — DONE-DELEGATES. Done on a capture (`.committed`) resolves the posture
        // from the capture MOMENT + the delegate setting. Under `.automatic`, an untitled
        // aspect whose FRESH proposal already matches the current content is PROMOTED (no
        // model call — the eager `.composing` pass usually won the race). This is the fix
        // for the "commit skip" trap: a matching proposal used to make the gate report
        // "nothing needed" and the entry stayed untitled.
        let posture = AuthorshipPosture.resolve(
            for: moment == .committed ? .committedCapture : .authoring,
            setting: AuthorshipPosture.delegateOn)
        // Brief BP1 — Done is the commit signal: `promoteMatchingProposals` writes the fresh title
        // + summary GHOSTS (incl. the deterministic link-title ghost from `proposeLinkTitleFromOG`)
        // into the fields, `.model`. Nothing was written before this. If the user added content
        // (the Halloween note), the ghost's hash no longer matches → it's skipped and the gate below
        // re-authors from the whole entry.
        if posture == .automatic { await promoteMatchingProposals(nodeID: nodeID) }
        guard let node = nodes.first(where: { $0.id == nodeID }) else {
            bug17Log.notice("DONE node=\(nodeID, privacy: .public) moment=\(String(describing: moment), privacy: .public) NODE-GONE after promote")
            return
        }
        let needs = enrichmentNeeds(for: node, at: moment)
        bug17Log.notice("DONE node=\(nodeID, privacy: .public) moment=\(String(describing: moment), privacy: .public) posture=\(posture.rawValue, privacy: .public) titleLen=\(node.title.count) tsrc=\(String(describing: node.titleSource), privacy: .public) summaryLen=\(node.summary.count) proposals=\(node.proposals?.count ?? 0) needsAuth=\(needs.authorship) needsSub=\(needs.substrate)")
        guard needs.any else {
            print("[Enrich] commit skip node=\(nodeID) — already current for this content")
            await markAIWorkSettled(nodeID: nodeID)
            return
        }
        print("[Enrich] commit firing node=\(nodeID) needsAuthorship=\(needs.authorship) needsSubstrate=\(needs.substrate) posture=\(posture.rawValue)")
        await processNodeWithAI(nodeID: nodeID,
                                needsAuthorship: needs.authorship,
                                needsSubstrate: needs.substrate,
                                posture: posture)
        // Brief CF — rule 2: whatever ghost was SHOWING at Done must commit, for BOTH fields.
        // The re-author above can leave a field EMPTY (the corpus-aware FM deferring to an
        // identical-content neighbour — T's duplicate-paste: summary fills, title blanks). If so,
        // commit the still-surfacing ghost rather than stranding the field blank. Fills only.
        if posture == .automatic { await commitShowingGhosts(nodeID: nodeID) }
    }

    /// Brief BI — promote a FRESH, content-matching proposal into an UNTITLED aspect at
    /// Done: write the field + stamp `.model` + drop the proposal, with NO model call
    /// (reuses `acceptProposal`). Only an unauthored aspect (`source == nil`) is touched —
    /// a typed title/summary is never overwritten. A stale (hash-mismatched) or missing
    /// proposal is left for the gate → regenerate under `.automatic`. Promotion is the
    /// common path (the eager pass usually already produced the matching proposal).
    private func promoteMatchingProposals(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let hash = cardContentHash(for: node)
        for kind in EnrichmentGate.authoredAspects {
            let source: TagSource? = (kind == .title) ? node.titleSource : node.summarySource
            // Never overwrite an authored aspect; promote ONLY a fresh proposal whose content hash
            // still matches (a stale/missing one is left for the gate to regenerate under .automatic).
            guard source == nil,
                  let p = node.proposals?.first(where: { $0.kind == kind && $0.state == .fresh }) else { continue }
            guard p.sourceContentHash == hash, node.isBound(p) else {   // live-15 (1): this entry, this content
                bug17Log.notice("PROMO-SKIP node=\(nodeID, privacy: .public) kind=\(String(describing: kind), privacy: .public) hashNE")
                continue
            }
            print("[Enrich] PROMOTE node=\(nodeID) kind=\(kind) (no model call)")
            bug17Log.notice("PROMOTE node=\(nodeID, privacy: .public) kind=\(String(describing: kind), privacy: .public)")
            await acceptProposal(nodeID: nodeID, kind: kind)
        }
    }

    /// Brief CF — rule 2 safety net. After promote + re-author, an authored aspect can still be
    /// EMPTY while its ghost is on screen: `surfacedProposal` ignores the content hash (so a
    /// drifted ghost keeps showing) but `promoteMatchingProposals` requires a hash match (so it
    /// skipped), and the Done re-author then returned an empty field (the corpus-aware FM deferring
    /// to an identical-content neighbour — T's duplicate-paste case). The rule: whatever ghost was
    /// SHOWING at Done must commit, for BOTH fields. So for any still-unset aspect whose ghost is
    /// surfacing, commit it. FILLS ONLY — a field the promote/author already wrote has a non-nil
    /// source and is skipped, so this never blanks or overrides.
    /// live-15 (1) — a ghost commits only if it was made for THIS entry's CURRENT content. A ghost left from before
    /// the content moved (e.g. proposed from a document's file name before its text was extracted) is never committed:
    /// the re-author above is the answer for the current content, even when it leaves the field empty.
    private func commitShowingGhosts(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let hash = cardContentHash(for: node)
        for kind in EnrichmentGate.authoredAspects {
            let source: TagSource? = (kind == .title) ? node.titleSource : node.summarySource
            guard source == nil, let ghost = node.surfacedProposal(kind: kind) else { continue }
            guard ghost.sourceContentHash == hash else {
                print("[Enrich] GHOST-SKIP node=\(nodeID) kind=\(kind) — made for content that has since changed")
                continue
            }
            print("[Enrich] GHOST-COMMIT node=\(nodeID) kind=\(kind) (rule 2 — showing ghost)")
            bug17Log.notice("GHOST-COMMIT node=\(nodeID, privacy: .public) kind=\(String(describing: kind), privacy: .public)")
            await acceptProposal(nodeID: nodeID, kind: kind)
        }
    }

    /// Brief BP1 — the link's page title is a GHOST SUGGESTION, never a pre-Done write. BO wrote
    /// `node.title` the moment OG landed, which flickered (the model rewrote it seconds later) and
    /// locked a `.model` title that Done then wouldn't re-author — the Halloween case (paste a link,
    /// THEN add a "costume research" note: the right title is about the costume). This records the
    /// page title as an ordinary `.propose` title proposal instead: rendered as ghost text in a
    /// fresh capture and COMMITTED only at Done (via `promoteMatchingProposals`). Because the
    /// proposal carries the content hash at OG-time, adding a note moves the hash, so Done skips this
    /// stale ghost and the FM re-authors from the WHOLE entry. Only a link-DOMINANT node (no
    /// authored text) with an empty, never-authored title, under the delegate setting. Idempotent:
    /// won't clobber a richer fresh title proposal (e.g. one the FM already offered).
    @discardableResult
    func proposeLinkTitleFromOG(nodeID: String) async -> Bool {
        guard AuthorshipPosture.delegateOn else { return false }
        guard let node = nodes.first(where: { $0.id == nodeID }), node.titleSource == nil else { return false }
        guard node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard AIService.classifyContent(from: node).authored.isEmpty else { return false }   // a note with text titles from its words
        guard let link = node.items.first(where: { $0.type == .link }) else { return false }
        let name = (link.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (link.ogSiteName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        guard let name else { return false }
        let hash = cardContentHash(for: node)
        var recorded = false
        await mutateNode(id: nodeID, origin: .background) { n in
            // Don't overwrite a fresh title proposal the FM already produced for this content.
            if n.proposals?.contains(where: { $0.kind == .title && $0.state == .fresh }) == true { return }
            _ = n.recordProposal(kind: .title, text: name, currentSource: n.titleSource,
                                 sourceEmbedding: nil, sourceContentHash: hash,
                                 posture: .propose, generatedAt: Date())
            recorded = true
        }
        if recorded { print("[Enrich] LINK-TITLE-GHOST node=\(nodeID) → \"\(name)\"") }
        return recorded
    }

    /// `needsAIProcessing` means "no AI pass has ever run on this node" and is read
    /// in exactly one place: `scanForUnprocessedNodes`, at launch, to pick up nodes
    /// captured via the share extension. It used to be cleared as a side effect of
    /// `processNodeWithAI` completing.
    ///
    /// ★ Now that the gate can decide NO pass is needed, "the work completed" and
    /// "the work is settled" have come apart: a node whose gate says there is nothing
    /// to do would keep the flag set and be reprocessed on every cold launch. Deciding
    /// no work is needed is a conclusion, not an omission — record it.
    private func markAIWorkSettled(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }), node.needsAIProcessing else { return }
        await mutateNode(id: nodeID, origin: .background) { $0.needsAIProcessing = false }
    }

    #if DEBUG
    /// Brief BM0 — the headless Done-matrix driver. With `-StubAuthorModel` active it drives
    /// each capture path end-to-end (create link → inject OG → [eager] → Done) and asserts
    /// WHICH fields Done wrote, with which provenance. This is the harness that stops the
    /// "passed the sim gate, failed on device" class: FM/Apple Intelligence is absent in the
    /// Simulator, so before this the real Done → model → write path never ran headlessly.
    /// Creates + deletes its own scratch nodes; NSLogs a PASS/FAIL summary + a per-row trace.
    /// Brief CD #1 regression — identical note text in TWO entries must EACH get its own title/summary
    /// proposal. (The device bug: a near/exact duplicate in the corpus made the corpus-aware FM call
    /// fail → no proposal; the corpus-free retry fixes it. At the STORE level this guards that nothing
    /// cross-node dedups the proposal: two fresh nodes with the SAME content both come out of the eager
    /// pass with a `.title` proposal.) Needs `-StubAuthorModel` (FM is absent in the Simulator).
    func runDupProposalSelfTest() async -> String {
        let text = "Four of us going as Team Rocket for the office Halloween party, costumes due Friday."
        func makeNode(_ id: String) -> Node {
            var n = Node(id: id, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
            n.items = [NodeItem(id: id + "-t", type: .text, createdAt: Date(), content: text)]
            n.entrySchemaVersion = 1
            return n
        }
        let ids = ["dup-a", "dup-b"]
        for id in ids { await addNode(makeNode(id), position: .zero) }
        // Run the eager composing pass on BOTH (identical content). Under `.propose` each records a
        // title proposal; the second must NOT be suppressed because the first (or a pre-existing entry)
        // holds the same text.
        for id in ids {
            await processNodeWithAI(nodeID: id, suppressTagSheet: true,
                                    needsAuthorship: true, needsSubstrate: false, posture: .propose)
        }
        let got = ids.map { id in nodes.first(where: { $0.id == id })?.surfacedProposal(kind: .title) != nil }
        for id in ids { await deleteNode(id: id) }   // clean up the fixtures
        let pass = got.allSatisfy { $0 }
        return pass
            ? "PASS — both identical-content entries got their own title proposal"
            : "FAIL — a duplicate suppressed a proposal: dup-a=\(got[0]) dup-b=\(got[1])"
    }

    /// Arc B — an extracted copy of a Voice item's transcript counts ONCE (search blocks, the Librarian's word
    /// count + snippet, naming, the content hash) while it reads the same, and on its own once either side is
    /// edited; "Append to…" lands at the end of the chosen note and leaves the transcript alone; a pre-Arc-B
    /// duplicate transcript note is untouched. Synthetic entry; the real store paths; cleaned up after.
    func runArcBDedupSelfTest() async -> String {
        let spoken = "Pick up the contact sheets from the lab on Thursday and ask whether they can push two stops"
        let id = "arcb-dedup", vID = id + "-v", nID = id + "-n"
        var node = Node(id: id, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
        node.items = [NodeItem(id: vID, type: .audio, createdAt: Date(), transcript: spoken),
                      NodeItem(id: nID, type: .text, createdAt: Date(), content: "Darkroom list")]
        node.entrySchemaVersion = 1
        await addNode(node, position: .zero)
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String) { rows.append("\(ok ? "PASS" : "FAIL") \(name) — \(detail)"); if !ok { fails += 1 } }
        func cur() -> Node? { nodes.first(where: { $0.id == id }) }
        func measure(_ n: Node) -> (blocks: [String], content: String, authored: Int, words: Int) {
            (BlockChunker.chunk(n).map(\.text), extractNodeContent(n), AIService.classifyContent(from: n).authored.count,
             LibrarianState.approximateWords(n) - LibrarianState.approximateWords(Node(id: "", createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])))
        }
        guard let n0 = cur() else { return "[ArcBDedupSelfTest] FAIL — fixture not added" }
        let before = measure(n0)
        let copyID = await extractTranscript(itemID: vID, nodeID: id)
        if let n1 = cur(), let copyID {
            let after = measure(n1)
            row("extract-adds-item", n1.items.contains { $0.id == copyID && $0.extractedFromItemID == vID }, "items=\(n1.items.count)")
            row("blocks-once", after.blocks == before.blocks, "blocks \(before.blocks.count)→\(after.blocks.count)")
            row("content-hash-unchanged", after.content == before.content, "len \(before.content.count)→\(after.content.count)")
            row("naming-once", after.authored == before.authored, "authored \(before.authored)→\(after.authored)")
            row("librarian-words-once", after.words == before.words, "words \(before.words)→\(after.words)")
            // Editing the copy makes it count on its own.
            await updateTextItem(itemID: copyID, newContent: spoken + " Bring the negatives.", nodeID: id)
            if let n2 = cur() {
                let m = measure(n2)
                row("edited-copy-counts", m.authored == before.authored + 1 && m.blocks.count > before.blocks.count,
                    "authored \(m.authored) blocks \(m.blocks.count)")
            }
            await updateTextItem(itemID: copyID, newContent: spoken, nodeID: id)   // verbatim again → once again
            if let n3 = cur() { row("verbatim-again-once", measure(n3).authored == before.authored, "authored \(measure(n3).authored)") }
            // Editing the TRANSCRIPT also separates them; Restore original rejoins them.
            await updateTranscript(itemID: vID, nodeID: id, newText: spoken + " Call first.")
            if let n4 = cur() { row("edited-transcript-separates", measure(n4).authored == before.authored + 1, "authored \(measure(n4).authored)") }
            await restoreTranscript(itemID: vID, nodeID: id)
            if let n5 = cur() { row("restore-rejoins", measure(n5).authored == before.authored, "authored \(measure(n5).authored)") }
        } else { row("extract-adds-item", false, "extractTranscript returned nil") }
        // Append to… — the end of the chosen note; the Voice item's transcript (and its original) untouched.
        await appendTranscript(itemID: vID, toTextItemID: nID, nodeID: id)
        if let n6 = cur(), let note = n6.items.first(where: { $0.id == nID }), let v = n6.items.first(where: { $0.id == vID }) {
            row("append-at-end", (note.content ?? "").hasPrefix("Darkroom list") && (note.content ?? "").hasSuffix(spoken), "note len \((note.content ?? "").count)")
            row("append-transcript-unchanged", v.transcript == spoken && v.transcriptOriginal == nil, "edited=\(v.transcriptOriginal != nil)")
        }
        // A pre-Arc-B duplicate (no extractedFromItemID) still counts — existing entries are left as they are.
        var legacy = Node(id: id + "-legacy", createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
        legacy.items = [NodeItem(id: id + "-lv", type: .audio, createdAt: Date(), transcript: spoken),
                        NodeItem(id: id + "-lt", type: .text, createdAt: Date(), content: spoken)]
        row("legacy-duplicate-untouched", AIService.classifyContent(from: legacy).authored.count == 2, "authored \(AIService.classifyContent(from: legacy).authored.count)")
        await deleteNode(id: id)
        return "[ArcBDedupSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(rows.count - fails)/\(rows.count)\n" + rows.joined(separator: "\n")
    }

    /// Brief CF — rule 2 regression: whatever ghost is SHOWING at Done must commit, for BOTH
    /// title and summary, and TWO entries with identical text + an identical title proposal must
    /// EACH keep their title (no cross-entry title-uniqueness blanking — two entries may share a
    /// title). Reproduces the device bug headlessly: each node carries a fresh, SURFACING
    /// title+summary ghost whose `sourceContentHash` is STALE (as on device, where the hash drifts
    /// between the eager pass and Done), so `promoteMatchingProposals` skips it; the Done re-author
    /// returns an EMPTY title (`-StubBlankTitleAlways`) while summarising. `commitShowingGhosts`
    /// must then commit the on-screen title ghost rather than leaving the field blank.
    /// Needs `-StubAuthorModel -StubBlankTitleAlways`.
    func runDupTitleCommitSelfTest() async -> String {
        let text = "The mask falls off and the face underneath is the one we always suspected."
        let sharedTitle = "The Mask Falls Off"
        let blankStub = ProcessInfo.processInfo.arguments.contains("-StubBlankTitleAlways")
        let priorSetting = UserDefaults.standard.object(forKey: AuthorshipPosture.delegateSettingKey)
        UserDefaults.standard.set(true, forKey: AuthorshipPosture.delegateSettingKey)
        defer { UserDefaults.standard.set(priorSetting, forKey: AuthorshipPosture.delegateSettingKey) }
        // live-15 (1) — rule 2 narrowed: the SHOWING ghost commits at Done only if it was made for the CURRENT content.
        // dtc-a's ghost carries a STALE hash (made for text the entry no longer has) → it must NOT commit, even when the
        // re-author blanks the title. dtc-b's ghost was made for the current content → it commits.
        let ids = ["dtc-a", "dtc-b"]
        for id in ids {
            var n = Node(id: id, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
            n.items = [NodeItem(id: id + "-t", type: .text, createdAt: Date(), content: text)]
            n.entrySchemaVersion = 1
            await addNode(n, position: .zero)
            let hash = id == "dtc-a" ? "STALE-EAGER-HASH" : cardContentHash(for: n)
            await mutateNode(id: id) { m in
                _ = m.recordProposal(kind: .title, text: sharedTitle, currentSource: nil,
                                     sourceEmbedding: nil, sourceContentHash: hash,
                                     posture: .propose, generatedAt: Date())
                _ = m.recordProposal(kind: .summary, text: "A shared summary ghost.", currentSource: nil,
                                     sourceEmbedding: nil, sourceContentHash: hash,
                                     posture: .propose, generatedAt: Date())
            }
        }
        for id in ids { await enrichIfNeeded(nodeID: id, at: .committed) }
        func read(_ id: String) -> (t: String, ts: TagSource?, s: String, ss: TagSource?) {
            guard let n = nodes.first(where: { $0.id == id }) else { return ("<gone>", nil, "<gone>", nil) }
            return (n.title, n.titleSource, n.summary, n.summarySource)
        }
        let a = read("dtc-a"), b = read("dtc-b")
        for id in ids { await deleteNode(id: id) }
        var fails: [String] = []
        if a.t == sharedTitle || a.s == "A shared summary ghost." {
            fails.append("dtc-a committed a ghost made for other content (title=\"\(a.t)\")")
        }
        if b.t != sharedTitle || b.ts != .model { fails.append("dtc-b title not its current ghost (got \"\(b.t)\")") }
        if b.s != "A shared summary ghost." || b.ss != .model { fails.append("dtc-b summary not its current ghost") }
        let head = blankStub ? "stub=blankTitle" : "stub=plain ⚠ pass -StubBlankTitleAlways to exercise the fallback"
        return fails.isEmpty
            ? "PASS [\(head)] — a ghost made for the current content commits at Done; one made for other content never does"
            : "FAIL [\(head)] — \(fails.joined(separator: "; "))"
    }

    /// UI-first cleanup — LIST (dry-run) or PURGE entries the device UI test suite created in T's REAL
    /// Library, before the isolated `-UITestLibrary` existed. Matches ONLY the suite's exact marker text
    /// (`CDGhostAcceptanceMatrix.noteText` / `CDGhostWhileTyping` / the dup self-test string), so nothing
    /// of T's can match by accident; every match is printed (id · title · created · text preview) so the
    /// `-ListTestEntries` dry run shows precisely what `-PurgeTestEntries` would remove. `deleteNode` is
    /// the normal delete path (removes the node dir + sidecars), so purged entries don't resurrect.
    func listOrPurgeTestEntries(purge: Bool) async -> String {
        let markers = [
            "Four of us going as Team Rocket for the office Halloween party",   // CDGhost* suites
            "The mask falls off and the face underneath is the one we always suspected",  // dup self-test
        ]
        func isTestEntry(_ n: Node) -> Bool {
            let text = n.items.compactMap { $0.content }.joined(separator: " ")
            return markers.contains { text.contains($0) }
        }
        let matches = nodes.filter(isTestEntry)
        var lines = ["\(matches.count) match(es) in the REAL Library (total nodes \(nodes.count)):"]
        for n in matches {
            let preview = (n.items.first(where: { $0.type == .text })?.content ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(44)
            let t = n.title.isEmpty ? "<empty>" : n.title
            lines.append("  \(n.id.suffix(6)) title=\"\(t)\" created=\(n.createdAt) text=\"\(preview)…\"")
        }
        if purge {
            for n in matches { await deleteNode(id: n.id) }
            lines.append("DELETED \(matches.count) entr\(matches.count == 1 ? "y" : "ies").")
        } else {
            lines.append(matches.isEmpty ? "(nothing to purge)" : "(DRY RUN — relaunch with -PurgeTestEntries to delete the above)")
        }
        return lines.joined(separator: "\n")
    }

    func runBMDoneMatrix() async -> String {
        let stub = ProcessInfo.processInfo.arguments.contains("-StubAuthorModel")
        var lines: [String] = []
        var pass = 0, fail = 0
        func note(_ s: String) { lines.append(s) }
        func ogMeta() -> OGMetadata {
            OGMetadata(title: "Team Rocket Trio - TV Tropes", description: nil,
                       readableText: "The Team Rocket trio are the recurring comedic villains of the Pokémon anime.",
                       siteName: "TV Tropes", imageTempURL: nil, imageExtension: nil,
                       faviconTempURL: nil, faviconExtension: nil)
        }
        func makeNode(_ nodeID: String, _ itemID: String, noteText: String?) -> Node {
            var items: [NodeItem] = []
            if let noteText { items.append(NodeItem(id: itemID + "-t", type: .text, createdAt: Date(), content: noteText)) }
            items.append(NodeItem(id: itemID, type: .link, createdAt: Date(),
                                  url: "https://tvtropes.org/pmwiki/pmwiki.php/Characters/TeamRocketTrio",
                                  title: nil, preview: nil))
            var n = Node(id: nodeID, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
            n.items = items
            n.needsAIProcessing = true
            return n
        }
        func read(_ id: String) -> (t: String, ts: TagSource?, s: String, ss: TagSource?) {
            guard let n = nodes.first(where: { $0.id == id }) else { return ("<gone>", nil, "<gone>", nil) }
            return (n.title, n.titleSource, n.summary, n.summarySource)
        }
        func check(_ name: String, _ cond: Bool, _ detail: String) {
            if cond { pass += 1 } else { fail += 1; note("    ✗ \(name) — \(detail)") }
        }
        func trace(_ label: String, _ r: (t: String, ts: TagSource?, s: String, ss: TagSource?)) {
            note("  \(label): title=\(r.t.isEmpty ? "<empty>" : "\"\(r.t)\"")[\(r.ts.map { "\($0)" } ?? "nil")] summary=\(r.s.isEmpty ? "<empty>" : "set")[\(r.ss.map { "\($0)" } ?? "nil")]")
        }

        let priorSetting = UserDefaults.standard.object(forKey: AuthorshipPosture.delegateSettingKey)
        UserDefaults.standard.set(true, forKey: AuthorshipPosture.delegateSettingKey)

        // S1 — Quick Capture: bare link, OG lands, eager composing pass, then Done.
        do {
            let id = "bm-s1", iid = "bm-s1-i"
            await addNode(makeNode(id, iid, noteText: nil), position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            await enrichIfNeeded(nodeID: id, at: .composing)   // eager pass records proposals
            await enrichIfNeeded(nodeID: id)                   // Done (.committed) promotes/authors
            let r = read(id); trace("S1 QuickCapture", r)
            check("S1 title", !r.t.isEmpty && r.ts == .model, "title empty or not .model")
            check("S1 summary", !r.s.isEmpty && r.ss == .model, "summary empty or not .model")
            await deleteNode(id: id)
        }
        // S2 — Capture sheet (paste link), Done with NO eager pass.
        do {
            let id = "bm-s2", iid = "bm-s2-i"
            await addNode(makeNode(id, iid, noteText: nil), position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            await enrichIfNeeded(nodeID: id)
            let r = read(id); trace("S2 CaptureSheet", r)
            check("S2 title", !r.t.isEmpty && r.ts == .model, "title empty or not .model")
            check("S2 summary", !r.s.isEmpty && r.ss == .model, "summary empty or not .model")
            await deleteNode(id: id)
        }
        // S3 — Link button / share extension: Done = processNodeWithAI(.captureDone).
        do {
            let id = "bm-s3", iid = "bm-s3-i"
            await addNode(makeNode(id, iid, noteText: nil), position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            _ = await processNodeWithAI(nodeID: id, posture: .captureDone)
            let r = read(id); trace("S3 LinkBtn/ShareExt", r)
            check("S3 title", !r.t.isEmpty && r.ts == .model, "title empty or not .model")
            check("S3 summary", !r.s.isEmpty && r.ss == .model, "summary empty or not .model")
            await deleteNode(id: id)
        }
        // S4 — link block inside a NOTE (authored text present).
        do {
            let id = "bm-s4", iid = "bm-s4-i"
            await addNode(makeNode(id, iid, noteText: "My reflections on the Team Rocket trio and villainy."), position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            await enrichIfNeeded(nodeID: id)
            let r = read(id); trace("S4 LinkInNote", r)
            check("S4 title", !r.t.isEmpty && r.ts == .model, "title empty or not .model")
            check("S4 summary", !r.s.isEmpty && r.ss == .model, "summary empty or not .model")
            await deleteNode(id: id)
        }
        // S6 — typed title (.user) + link: only summary fills; title untouched.
        do {
            let id = "bm-s6", iid = "bm-s6-i"
            var n = makeNode(id, iid, noteText: nil)
            n.title = "My Own Title"; n.titleSource = .user
            await addNode(n, position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            await enrichIfNeeded(nodeID: id)
            let r = read(id); trace("S6 TypedTitle", r)
            check("S6 title stays user", r.t == "My Own Title" && r.ts == .user, "user title overwritten")
            check("S6 summary", !r.s.isEmpty && r.ss == .model, "summary empty or not .model")
            await deleteNode(id: id)
        }
        // S7 — delegate setting OFF: nothing auto-authored.
        do {
            UserDefaults.standard.set(false, forKey: AuthorshipPosture.delegateSettingKey)
            let id = "bm-s7", iid = "bm-s7-i"
            await addNode(makeNode(id, iid, noteText: nil), position: .zero)
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            await enrichIfNeeded(nodeID: id)
            let r = read(id); trace("S7 SettingOFF", r)
            check("S7 title empty", r.t.isEmpty && r.ts != .model, "auto-wrote title under OFF")
            check("S7 summary empty", r.s.isEmpty && r.ss != .model, "auto-wrote summary under OFF")
            await deleteNode(id: id)
            UserDefaults.standard.set(true, forKey: AuthorshipPosture.delegateSettingKey)
        }
        // S8 — OG NOT landed (bare link, no inject): documents the ordering race (no derived content).
        do {
            let id = "bm-s8", iid = "bm-s8-i"
            await addNode(makeNode(id, iid, noteText: nil), position: .zero)
            await enrichIfNeeded(nodeID: id)
            let r = read(id); trace("S8 NoOG(race,doc-only)", r)
            await deleteNode(id: id)
        }

        // BM2 — the capture-sheet URL router (pure): a bare URL → link; prose stays text.
        check("BM2 bare https URL → link", CaptureURLDetector.singleURL(in: "https://tvtropes.org/x") != nil, "bare URL not routed")
        check("BM2 bare http URL → link", CaptureURLDetector.singleURL(in: "http://x.com/a") != nil, "http not routed")
        check("BM2 prose with URL stays text", CaptureURLDetector.singleURL(in: "check https://x.com out") == nil, "multi-token routed")
        check("BM2 plain note stays text", CaptureURLDetector.singleURL(in: "my note about tv tropes") == nil, "plain text routed")
        check("BM2 non-web scheme ignored", CaptureURLDetector.singleURL(in: "mailto:x@y.com") == nil, "non-web scheme routed")

        // BM3 — entity decode + mojibake repair on link text.
        let mojibake = "Pok&Atilde;&copy;mon the Series characters index"
        let fixed = WebReadability.sanitize(mojibake)
        check("BM3 decodes named entities + repairs mojibake", fixed.contains("Pokémon"), "got: \(fixed)")
        check("BM3 leaves clean text untouched", WebReadability.sanitize("Team Rocket Trio") == "Team Rocket Trio", "clean text altered")
        check("BM3 preserves legit accents", WebReadability.sanitize("São Paulo café") == "São Paulo café", "legit accents mangled")

        if let priorSetting { UserDefaults.standard.set(priorSetting, forKey: AuthorshipPosture.delegateSettingKey) }
        else { UserDefaults.standard.removeObject(forKey: AuthorshipPosture.delegateSettingKey) }

        let head = stub ? "stub=ON" : "stub=OFF ⚠ pass -StubAuthorModel"
        let verdict = fail == 0 ? "PASS (\(pass)/\(pass + fail))" : "FAIL (\(pass)/\(pass + fail))"
        return "\(verdict) [\(head)]\n" + lines.joined(separator: "\n")
    }

    /// Brief BO0 — the matrix that replays REALITY. BM's matrix injected OG synchronously and
    /// ran `enrichIfNeeded(.composing)` directly, so it never saw the async ordering that makes
    /// the device fail. This one replays the REAL QuickCapture store sequence — bare
    /// `appendItemToNode` (which arms a debounced eager pass), then a `renderFetch` (OG lands +
    /// re-arms the eager pass, as `LinkEntryBody.triggerFetch` does), then Done — across the four
    /// TIMING variants T can hit. Needs `-StubAuthorModel` (empty title on a derived-only entry,
    /// FM's real behaviour). Reads AFTER the async tail settles.
    func runBODoneMatrix() async -> String {
        var lines: [String] = []
        var pass = 0, fail = 0
        func note(_ s: String) { lines.append(s) }
        func ogMeta() -> OGMetadata {
            OGMetadata(title: "Team Rocket Trio - TV Tropes", description: nil,
                       readableText: "The Team Rocket trio are the recurring comedic villains of the Pokémon anime.",
                       siteName: "TV Tropes", imageTempURL: nil, imageExtension: nil,
                       faviconTempURL: nil, faviconExtension: nil)
        }
        func settle(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func makeDraft(_ id: String) -> Node {
            var n = Node(id: id, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [])
            n.needsAIProcessing = false
            return n
        }
        func bareLink() -> NodeItem {
            NodeItem(id: UUID().uuidString, type: .link, createdAt: Date(),
                     url: "https://tvtropes.org/pmwiki/pmwiki.php/Characters/TeamRocketTrio",
                     title: nil, preview: nil)
        }
        // Mimics `LinkEntryBody.triggerFetch`: OG lands, then the eager pass is re-armed.
        func renderFetch(_ id: String, _ iid: String) async {
            await applyOGFetch(nodeID: id, itemID: iid, metadata: ogMeta())
            scheduleEnrichment(nodeID: id)
        }
        func verdict(_ label: String, _ id: String) {
            guard let n = nodes.first(where: { $0.id == id }) else { note("  ✗ \(label): <gone>"); fail += 1; return }
            let ok = !n.title.trimmingCharacters(in: .whitespaces).isEmpty && n.titleSource == .model
                && !n.summary.isEmpty && n.summarySource == .model
            if ok { pass += 1 } else { fail += 1 }
            note("  \(ok ? "✓" : "✗") \(label): title=\(n.title.isEmpty ? "<EMPTY>" : "\"\(n.title)\"")[\(n.titleSource.map { "\($0)" } ?? "nil")] summary=\(n.summary.isEmpty ? "<empty>" : "set")[\(n.summarySource.map { "\($0)" } ?? "nil")]")
        }
        UserDefaults.standard.set(true, forKey: AuthorshipPosture.delegateSettingKey)

        // (a) paste → Done immediately (before OG, before eager) → OG lands after.
        do {
            let id = "bo-a", item = bareLink()
            await addNode(makeDraft(id), position: .zero)
            await appendItemToNode(nodeID: id, item: item)
            await enrichIfNeeded(nodeID: id)          // Done — no OG yet
            await settle(150)
            await renderFetch(id, item.id)            // OG lands AFTER Done
            await settle(900)
            verdict("(a) Done-before-OG", id); await deleteNode(id: id)
        }
        // (b) paste → OG lands → Done (before the eager pass fires).
        do {
            let id = "bo-b", item = bareLink()
            await addNode(makeDraft(id), position: .zero)
            await appendItemToNode(nodeID: id, item: item)
            await renderFetch(id, item.id)            // OG lands
            await enrichIfNeeded(nodeID: id)          // Done immediately (cancels the eager task)
            await settle(700)
            verdict("(b) OG-then-Done", id); await deleteNode(id: id)
        }
        // (c) paste → OG lands → eager .composing records a proposal → Done  ← the common case.
        do {
            let id = "bo-c", item = bareLink()
            await addNode(makeDraft(id), position: .zero)
            await appendItemToNode(nodeID: id, item: item)
            await renderFetch(id, item.id)            // OG lands + arms eager
            await settle(750)                         // let the eager pass fire + record proposals
            // Brief BP1 — assert NOTHING is authored before Done: the title/summary fields are
            // still empty (only GHOST proposals exist), and a fresh title ghost is present.
            if let pre = nodes.first(where: { $0.id == id }) {
                let ghostPresent = pre.proposals?.contains(where: { $0.kind == .title && $0.state == .fresh }) == true
                check("(c) NOTHING before Done", pre.title.isEmpty && pre.titleSource == nil && pre.summary.isEmpty, "field written pre-Done")
                check("(c) ghost title present pre-Done", ghostPresent, "no ghost proposal")
            }
            await enrichIfNeeded(nodeID: id)          // Done → promote commits the ghosts
            await settle(500)
            verdict("(c) OG→eager→Done", id); await deleteNode(id: id)
        }
        // (d) paste → eager fires BEFORE OG (bare, skips) → OG lands → Done.
        do {
            let id = "bo-d", item = bareLink()
            await addNode(makeDraft(id), position: .zero)
            await appendItemToNode(nodeID: id, item: item)
            await settle(750)                         // eager#1 fires on the BARE link (skips)
            await renderFetch(id, item.id)            // OG lands
            await enrichIfNeeded(nodeID: id)          // Done
            await settle(700)
            verdict("(d) eager-bare→OG→Done", id); await deleteNode(id: id)
        }
        // (e) Brief BQ2 — the REAL Quick Capture shape: a blank SCAFFOLD Note (whitespace, as the
        // RichText editor leaves it once focused) SITS ALONGSIDE the link. Before BQ2 this counted
        // as authored content → the link wasn't link-dominant → the page-title ghost was skipped →
        // title empty (the device bug the scaffold-less matrices all missed). Must still name.
        do {
            let id = "bo-e", item = bareLink()
            var n = makeDraft(id)
            n.items = [NodeItem(id: "\(id)-scaffold", type: .text, createdAt: Date(), content: " \n ")]
            await addNode(n, position: .zero)
            await appendItemToNode(nodeID: id, item: item)   // link joins the scaffold Note
            await renderFetch(id, item.id)
            await settle(750)
            await enrichIfNeeded(nodeID: id)
            await settle(500)
            verdict("(e) scaffold-note + link", id)
            if let n = nodes.first(where: { $0.id == id }) {
                let hasEmptyNote = n.items.contains { $0.type == .text && AIService.meaningfulText($0.content) == nil }
                check("(e) BQ4 scaffold pruned at Done", !hasEmptyNote, "empty scaffold note survived")
            }
            await deleteNode(id: id)
        }

        // BO3 — per-run mojibake repair: survives a non-Latin-1 char (em dash) mid-string.
        func check(_ name: String, _ cond: Bool, _ got: String) {
            if cond { pass += 1 } else { fail += 1; note("  ✗ \(name) — got: \(got)") }
        }
        let emDash = WebReadability.sanitize("PokÃ©mon \u{2014} the anime, naÃ¯ve heroes")
        check("BO3 repairs across an em dash", emDash == "Pokémon \u{2014} the anime, naïve heroes", emDash)
        let entityMoji = WebReadability.sanitize("Pok&Atilde;&copy;mon the Series \u{2014} characters index")
        check("BO3 entity+mojibake+dash", entityMoji == "Pokémon the Series \u{2014} characters index", entityMoji)
        check("BO3 leaves São Paulo / café", WebReadability.sanitize("São Paulo café \u{2014} 2023") == "São Paulo café \u{2014} 2023", "accents mangled")

        let verdictLine = fail == 0 ? "PASS (\(pass)/\(pass + fail))" : "FAIL (\(pass)/\(pass + fail))"
        return "\(verdictLine)\n" + lines.joined(separator: "\n")
    }
    #endif

    #if DEBUG
    /// Sweep 2c fix-up · a self-test's scratch entries kept out of enrichment (titles, summaries, the substrate) for the
    /// whole test, so a storage control reads only what the test's own actions wrote: Sweep2cStep3SelfTest's node.json
    /// control failed ~1 run in 2 when the substrate pass (folksonomy, substrate summary, embeddings) landed mid-check.
    /// Ids starting with the prefix are held at every entry point (schedule, enrichIfNeeded, processNodeWithAI, the
    /// substrate backfill); `debugEnrichmentHeld` counts the held attempts. nil (the default) holds nothing. DEBUG only.
    static var debugEnrichmentHoldPrefix: String?
    static var debugEnrichmentHeld = 0
    static func debugHoldsEnrichment(_ id: String) -> Bool {
        guard let p = debugEnrichmentHoldPrefix, id.hasPrefix(p) else { return false }
        debugEnrichmentHeld += 1
        return true
    }
    #endif

    /// Debounced automatic enrichment for a single node. Coalesces rapid text
    /// commits (cancel + re-arm), then re-reads the node FRESH at fire time and
    /// only enriches when the gate says there is still work to do — so it never
    /// races the commit or overwrites an authored/edited note. Per-node only; never
    /// corpus-wide analysis (stays decoupled from the Analyze/idle territory pass).
    /// Quiet: no tag sheet.
    func scheduleEnrichment(nodeID: String, pieceLanded: Bool = false) {
        #if DEBUG
        if Self.debugHoldsEnrichment(nodeID) { return }
        #endif
        bug17Log.notice("SCHEDULED node=\(nodeID, privacy: .public)")
        enrichmentTasks[nodeID]?.cancel()
        enrichmentTasks[nodeID] = Task(priority: .userInitiated) { @MainActor [weak self] in
            // CD3 (BP2) — wait out the typing-PAUSE window, not a micro-pause. Re-arming on each edit
            // cancels this, so a fire only follows a genuine settle (or a piece landing — live-11 (2): a paste
            // needs no settle).
            if !pieceLanded { try? await Task.sleep(for: .seconds(Self.eagerTypingPause)) }
            guard let self, !Task.isCancelled else { return }
            defer { self.enrichmentTasks[nodeID] = nil }
            guard let node = self.nodes.first(where: { $0.id == nodeID }) else { return }
            let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = node.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = node.countedItems.compactMap { item -> String? in
                switch item.type {
                // Brief BL2 — a link block's DERIVED text (title + preview) counts as content so
                // a link-only entry offers a title WHILE COMPOSING (the feather lights). Mirrors
                // `classifyContent(.link)`'s bucket; without it the gate saw "no content" here
                // (`.text`/transcript only) and the debounced pass skipped every link-only note.
                case .link:
                    let s = [item.title, item.preview].compactMap { $0 }.joined(separator: " ")
                    return s.isEmpty ? nil : s
                case .text: return item.content
                default: return item.transcript
                }
            }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            // THE LEVER — Stage 1 (ws-lever.md § C4). The old single `needs`
            // boolean did TWO unrelated jobs — "this node needs authored fields"
            // and "this node needs substrate computed" — governed by different
            // rules. Severed so THE SENTENCE governs only the authorship half.
            //
            // ★ THE SENTENCE (the rule a user could predict, stated in code so the
            // gate can't drift from it — if the gate and the sentence ever
            // disagree, the gate is wrong):
            //   "AirPad proposes titles, summaries, and tags for anything you've
            //    left blank, and never changes what you've written."
            //
            // ★★ 2026-09-16 — the predicate MOVED to `EnrichmentGate`, and the
            // authorship half changed meaning. It used to be `title.isEmpty ||
            // summary.isEmpty`, which under posture `.propose` is stuck TRUE forever
            // (the FM never writes those fields — it records an offer), so this task
            // re-fired two FM calls at every 500 ms pause for the whole time a note
            // was being written. "Left blank" is now read as "not yet OFFERED or
            // ACCEPTED, for this content" — see `EnrichmentGate` for the full note.
            // Same sentence; the gate finally asks it correctly.
            //
            // `.composing`: the substrate half asks only "are you MISSING?", so a
            // note being written doesn't re-derive its substrate at every pause.
            // Done asks the staleness question instead (`.committed`).
            var needs = self.enrichmentNeeds(for: node, at: .composing)
            bug17Log.notice("GATE node=\(nodeID, privacy: .public) needs=\(needs.any) needsAuthorship=\(needs.authorship) needsSubstrate=\(needs.substrate) titleEmpty=\(title.isEmpty) summaryEmpty=\(summary.isEmpty) contentLen=\(content.count) titleSource=\(String(describing: node.titleSource), privacy: .public) summarySource=\(String(describing: node.summarySource), privacy: .public) → fire=\(needs.any && !content.isEmpty)")
            guard needs.any, !content.isEmpty else {
                // A gate that says "nothing needed" is a CONCLUSION about this node,
                // so settle the launch-sweep flag. (Empty content is not a conclusion
                // — there is simply nothing to look at yet — so it keeps the flag.)
                if !needs.any { await self.markAIWorkSettled(nodeID: nodeID) }
                print("[Enrich] skip node=\(nodeID) needs=\(needs.any) contentLen=\(content.count)")
                return
            }
            // CD3 (BP2) — the minimum-interval floor. If we fired recently, DON'T fire again now; wait
            // out the remainder, then re-read + re-gate (content may have changed or been reconciled in
            // the meantime). A new edit during the wait cancels this task, so this never double-fires.
            if let last = self.lastEagerFireAt[nodeID] {
                let elapsed = Date().timeIntervalSince(last)
                if elapsed < Self.minEagerInterval {
                    try? await Task.sleep(for: .seconds(Self.minEagerInterval - elapsed))
                    guard !Task.isCancelled else { return }
                    // Re-read + re-gate against the LATEST content — it may have changed (or been
                    // reconciled) during the floor wait, so author only what is still blank.
                    guard let fresh = self.nodes.first(where: { $0.id == nodeID }) else { return }
                    needs = self.enrichmentNeeds(for: fresh, at: .composing)
                    guard needs.any else {
                        print("[Enrich] interval-settled node=\(nodeID) (nothing left to do after floor)")
                        return
                    }
                }
            }
            self.lastEagerFireAt[nodeID] = Date()
            print("[Enrich] firing node=\(nodeID) needsAuthorship=\(needs.authorship) needsSubstrate=\(needs.substrate) contentLen=\(content.count)")
            await self.processNodeWithAI(nodeID: nodeID,
                                         suppressTagSheet: true,
                                         needsAuthorship: needs.authorship,
                                         needsSubstrate: needs.substrate)
        }
    }

    // MARK: - THE LEVER — Stage 2 (accept / ignore a proposal)

    /// Accept a pending proposal: write its text into the user-owned field and
    /// stamp `.model`, then drop the accepted proposal (one per kind). A later
    /// user edit flips the source to `.user` via `NodeDetailView.saveIfChanged`,
    /// so no subsequent pass overwrites it — that guarantee already holds and is
    /// not reimplemented here. The detail view's `onChange(of: node?.title/summary)`
    /// syncs the edited field bindings from the store write, so the visible
    /// TextField updates without the tray touching it.
    func acceptProposal(nodeID: String, kind: Proposal.Kind) async {
        await mutateNode(id: nodeID) { n in
            guard let p = n.proposals?.first(where: { $0.kind == kind && $0.state == .fresh }),
                  n.isBound(p) else { return }   // live-15 (1): never another entry's proposal
            switch kind {
            case .title:   n.title = p.text;   n.titleSource = .model
            case .summary: n.summary = p.text; n.summarySource = .model
            case .tags:    break   // no tag producer in Stage 2 — modeled, never produced
            }
            n.proposals?.removeAll { $0.kind == kind }
            n.updatedAt = Date()
        }
    }

    /// Ignore a proposal: mark it `.dismissed` WITHOUT touching the field. Kept
    /// (not deleted) so its `sourceEmbedding` survives for the Stage 4 drift
    /// decision; the button and tray count only `.fresh` proposals, so a
    /// dismissed one stops showing. No `updatedAt` bump — no content changed.
    func dismissProposal(nodeID: String, kind: Proposal.Kind) async {
        await mutateNode(id: nodeID) { n in
            guard let idx = n.proposals?.firstIndex(where: { $0.kind == kind && $0.state == .fresh }) else { return }
            n.proposals?[idx].state = .dismissed
        }
    }

    // MARK: - THE TAG PRODUCER — the "already yours" tier (ws-lever.md)
    //
    // Deterministic, NODE-LOCAL, on-demand: match THIS node's folksonomy terms against
    // the user's existing tags by cosine (BGE-micro, shipped). No FM call, NO corpus
    // sweep, NO clustering, NO new-tag proposals. Same note + same tags → same answer.
    // Candidates are computed on demand (not recorded — a `.tags` proposal is written
    // ONLY to remember a DISMISSAL, so it isn't re-offered for that node). Accept
    // reuses the existing `addTag(_:toNodes:)` path.

    /// Tags this node is close to, above the (dev-dialed) threshold, EXCLUDING tags
    /// it already has and tags dismissed for it. Deduped: several terms hitting one
    /// tag yield ONE suggestion at the best score. MMR-reranked, then capped.
    ///
    /// ★ CLOSE-OUT (§ CUT ENTIRELY 2026-08-06): matches **folksonomy terms only**.
    /// The phrase-extraction fallback was built, measured three ways (union →
    /// fallback+MMR), and removed: model-free means context-free means sense-blind,
    /// and its junk clustered on the exact nodes Apple's FM refuses (religion,
    /// esoterica, queer material, politics) — e.g. a Puerto Rico itinerary proposing
    /// `Sex` off "queer-focused". No folksonomy → no suggestions (the honest empty
    /// state), not a guess. The 0.80 threshold, the cap, and MMR are KEPT — they are
    /// sound and apply to folksonomy-sourced suggestions (hubness is a property of
    /// the embedding space, not the source).
    func tagSuggestions(forNodeID nodeID: String) async -> [TagSuggestion] {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return [] }

        let terms = Array(Set((node.folksonomy ?? []).map(TagNormalization.normalize).filter { !$0.isEmpty }))
        guard !terms.isEmpty else { return [] }

        let attached = Set(node.tags.map(TagNormalization.normalize))
        let dismissed = dismissedTagNames(node)
        // normalized tag → real display name (attach uses the real name).
        var candidate: [String: String] = [:]
        for t in tags {
            let n = TagNormalization.normalize(t.name)
            guard !n.isEmpty, !attached.contains(n), !dismissed.contains(n) else { continue }
            candidate[n] = t.name
        }
        guard !candidate.isEmpty else { return [] }

        var termVecs: [[Float]] = []
        for term in terms { if let v = await TagEmbeddingCache.shared.embedding(for: term) { termVecs.append(v) } }
        guard !termVecs.isEmpty else { return [] }

        let threshold = TagMatchTuning.shared.threshold
        var out: [TagSuggestion] = []
        var tagVecByName: [String: [Float]] = [:]   // display name → tag embedding (for MMR)
        for (norm, display) in candidate {
            guard let tv = await TagEmbeddingCache.shared.embedding(for: norm) else { continue }
            var best: Float = -1
            for term in termVecs { best = max(best, tagCosine(tv, term)) }
            if best >= threshold {
                out.append(TagSuggestion(name: display, score: best))
                tagVecByName[display] = tv
            }
        }
        // MMR re-rank into the cap: variety over four-shades-of-one-idea (§ C2).
        let cap = TagMatchTuning.shared.maxSuggestions
        let lambda = TagMatchTuning.shared.mmrLambda
        return mmrRerank(out, tagVecs: tagVecByName, cap: cap, lambda: lambda)
    }

    /// Maximal Marginal Relevance selection: greedily fill `cap` slots, each pick
    /// maximizing `λ·relevance − (1−λ)·maxSim(to already-picked)`, where relevance is
    /// the suggestion's cosine to the node and candidate-to-candidate similarity is the
    /// cosine between TAG-NAME embeddings. This spreads the list across distinct ideas
    /// so a hub cluster (Human / Human Rights / Human Experience / People) collapses
    /// toward one slot instead of eating the cap. Hubness is a property of the
    /// embedding space, so it applies to the folksonomy-sourced suggestions this now
    /// serves (§ C1). λ=1 → pure relevance (old behavior); lower λ buys more variety.
    private func mmrRerank(_ items: [TagSuggestion], tagVecs: [String: [Float]],
                           cap: Int, lambda: Float) -> [TagSuggestion] {
        var remaining = items.sorted { $0.score > $1.score }
        guard remaining.count > 1, cap > 0 else { return Array(remaining.prefix(max(0, cap))) }
        var selected: [TagSuggestion] = []
        while selected.count < cap, !remaining.isEmpty {
            var bestIdx = 0
            var bestVal = -Float.greatestFiniteMagnitude
            for (i, cand) in remaining.enumerated() {
                var maxSim: Float = 0
                if let cv = tagVecs[cand.name] {
                    for s in selected where tagVecs[s.name] != nil {
                        maxSim = max(maxSim, tagCosine(cv, tagVecs[s.name]!))
                    }
                }
                let mmr = lambda * cand.score - (1 - lambda) * maxSim
                if mmr > bestVal { bestVal = mmr; bestIdx = i }
            }
            selected.append(remaining.remove(at: bestIdx))
        }
        return selected
    }

    /// Tags DISMISSED for this node (won't be offered again). Persisted as `.dismissed`
    /// `.tags` proposals — the only tag proposals ever written.
    private func dismissedTagNames(_ node: Node) -> Set<String> {
        Set((node.proposals ?? [])
            .filter { $0.kind == .tags && $0.state == .dismissed }
            .map { TagNormalization.normalize($0.text) })
    }

    /// Dismiss a suggested tag for a node — record a `.dismissed` `.tags` proposal so
    /// the matcher never offers it for this node again. No `updatedAt` bump (no content
    /// changed).
    func dismissTagSuggestion(nodeID: String, tagName: String) async {
        let norm = TagNormalization.normalize(tagName)
        await mutateNode(id: nodeID) { n in
            var list = n.proposals ?? []
            guard !list.contains(where: { $0.kind == .tags && $0.state == .dismissed
                && TagNormalization.normalize($0.text) == norm }) else { return }
            list.append(Proposal(id: UUID(), kind: .tags, text: tagName, generatedAt: Date(),
                                 sourceEmbedding: nil, state: .dismissed, solicited: false))
            n.proposals = list
        }
    }

    /// STEP 4 — THE "WOULD BE NEW" TIER (§ THE TAG PRODUCER). The sibling of
    /// `tagSuggestions`: where that tier proposes an EXISTING tag the folksonomy is
    /// close to (≥ threshold), this proposes the folksonomy terms that match NO
    /// existing tag — the genuinely new concepts the "already yours" loop throws away.
    /// Without it the corpus can never grow its vocabulary. Node-local, on demand,
    /// never a sweep. Accepting one goes through `promoteNewTag` (create + `.promoted`).
    func newTagSuggestions(forNodeID nodeID: String) async -> NewTagTier {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return .empty }

        // Folksonomy in emission order, deduped by NORMALIZED form but keeping the
        // model's ORIGINAL casing for the proposal (§ CASING — normalize COMPARES,
        // never stores). "Air Force Fighter Pilot" is offered verbatim; only the
        // match test lowercases it.
        var ordered: [(norm: String, display: String)] = []
        var seen = Set<String>()
        for raw in (node.folksonomy ?? []) {
            let norm = TagNormalization.normalize(raw)
            guard !norm.isEmpty, !seen.contains(norm) else { continue }
            seen.insert(norm)
            ordered.append((norm, raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        guard !ordered.isEmpty else { return .empty }

        let attached = Set(node.tags.map(TagNormalization.normalize))
        let dismissed = dismissedTagNames(node)
        let threshold = TagMatchTuning.shared.threshold

        // A term is "would be new" only if NO existing tag already covers its concept.
        // Coverage is tested against the WHOLE vocabulary (attached or not, dismissed
        // or not): if the concept exists as any tag at all it is not new, and proposing
        // it would mint a near-duplicate ("veteran" beside an existing "Veteran"). So
        // embed every tag once and, per surviving term, take the max cosine over all
        // tags — exactly the leftovers the `tagSuggestions` loop discards.
        var tagVecs: [[Float]] = []
        for t in tags {
            let n = TagNormalization.normalize(t.name)
            guard !n.isEmpty else { continue }
            if let v = await TagEmbeddingCache.shared.embedding(for: n) { tagVecs.append(v) }
        }

        var items: [TagSuggestion] = []
        var termVecByDisplay: [String: [Float]] = [:]
        for (index, term) in ordered.enumerated() {
            guard !attached.contains(term.norm), !dismissed.contains(term.norm) else { continue }
            guard let tv = await TagEmbeddingCache.shared.embedding(for: term.norm) else { continue }
            var covered = false
            for gv in tagVecs where tagCosine(tv, gv) >= threshold { covered = true; break }
            guard !covered else { continue }
            // Relevance is UNIFORM — every folksonomy term is, by construction, the
            // model's own description of THIS node, so there is no cosine-to-existing to
            // rank by. The tiny position decrement only makes the MMR sort DETERMINISTIC
            // and breaks ties toward the model's earlier (more salient) terms; diversity
            // still drives selection (§ "same note → same answer").
            let score = Float(1.0) - Float(index) * 0.001
            items.append(TagSuggestion(name: term.display, score: score))
            termVecByDisplay[term.display] = tv
        }
        guard !items.isEmpty else { return .empty }

        // SAME MMR pass as the "already yours" tier, into the SEPARATE, smaller cap, so
        // near-duplicate new proposals (Identity Crisis / Gender Identity) collapse
        // toward one slot instead of eating the cap (§ C2, STEP 4). `total` = every
        // eligible candidate before the cap, so the tray can show "N of total" (item 3).
        let cap = TagMatchTuning.shared.newTagCap
        let lambda = TagMatchTuning.shared.mmrLambda
        let shown = mmrRerank(items, tagVecs: termVecByDisplay, cap: cap, lambda: lambda)
        return NewTagTier(shown: shown, total: items.count)
    }

    /// STEP 4 — accept a "would be new" proposal: PROMOTE a folksonomy term to a real
    /// tag. Distinct from the "already yours" accept (which attaches an EXISTING tag):
    /// here the tag does not exist yet, so it is CREATED first — via `addTag(_:)` for
    /// its case-preserving uniqueness + `computeTagSimilarityIfNeeded` warming — then
    /// applied with `.promoted` provenance ("model-generated, explicitly accepted by
    /// user", Node.swift). NEVER `.user` (the human didn't author the word) and NEVER
    /// `.model` (the human explicitly chose it). Nothing enters the tag channel without
    /// this tap (architecture/tags-as-user-affordance.md — the SB139 guard).
    func promoteNewTag(_ name: String, toNodeID nodeID: String) async {
        let canonical = canonicalTagName(name)
        guard !canonical.isEmpty else { return }
        // Create the tag if it's genuinely new. `addTag(_:)` no-ops on a
        // case-insensitive match, so a race that already minted it is harmless. Neutral
        // color — the same default `TagCreationSheet` seeds; T recolors in the editor.
        await addTag(Tag(id: UUID(), name: canonical, colorHex: Tag.neutralColorHex,
                         createdAt: Date(), useCount: 0))
        await applyTags([canonical], toNodeID: nodeID, source: .promoted)
    }

    // MARK: - ws-card-catalog step 2c — catalog derivation / embed / backfill

    /// Derivation (not authoring): the embedded card text is gist-only,
    /// `substrateSummary ?? summary`. Empty string when neither is present.
    private func gist(for node: Node) -> String {
        let substrate = (node.substrateSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !substrate.isEmpty { return substrate }
        return node.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// SHA256 hex of the node's extracted content — the card freshness key.
    private func cardContentHash(for node: Node) -> String {
        let digest = SHA256.hash(data: Data(extractNodeContent(node).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Build a fresh card from a node. Nil when no gist is derivable.
    private func buildCard(for node: Node) -> CatalogCard? {
        let g = gist(for: node)
        guard !g.isEmpty else { return nil }
        let now = Date()
        return CatalogCard(
            nodeID: node.id,
            gist: g,
            gistSource: .model,
            contentHash: cardContentHash(for: node),
            cardTextVersion: 1,
            embeddingVersion: 0,
            embedding: nil,
            createdAt: now,
            updatedAt: now
        )
    }

    /// Reconcile a node's card sidecar with its current content. Pure
    /// derivation — never touches AIService/substrate. Hybrid authorship:
    /// a `.user` gist always wins and is preserved on content drift.
    func refreshCard(forNodeID nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let newHash = cardContentHash(for: node)

        guard let existing = await card(forNodeID: nodeID) else {
            // (a) no card + gist derivable → build + save.
            if let card = buildCard(for: node) { await saveCard(card) }
            return
        }

        // (b) hash unchanged → no gist/hash work. Embedding freshness is
        // `embedCardIfNeeded`'s job, so nothing to do here.
        guard existing.contentHash != newHash else { return }

        var updated = existing
        updated.contentHash = newHash
        updated.updatedAt = Date()
        if existing.gistSource == .user {
            // (d) keep the user gist; update hash only; embedding stays valid.
            // (Surfacing a now-stale user gist is step 6's job, not 2c's.)
            await saveCard(updated)
            return
        }
        // (c) model gist + hash changed → re-derive. If the gist is no longer
        // derivable (content emptied), keep the old gist but refresh the hash.
        let g = gist(for: node)
        if !g.isEmpty {
            updated.gist = g
            updated.gistSource = .model
            updated.embedding = nil          // old vector is stale for the new gist
            updated.embeddingVersion = 0     // → re-embed on the next pass
        }
        await saveCard(updated)
    }

    /// Embed a card's gist when its stored vector is stale (version behind or
    /// absent). Actor-safe and never blocks a save: the embed hop can suspend
    /// for the lazy model load, so the card is re-read before writing to avoid
    /// clobbering a concurrent refresh.
    #if DEBUG
    /// Part L (L4) — a self-test's synthetic entry, searchable now: its passages embedded and its card built + embedded
    /// (the save path only schedules both).
    func debugIndexNow(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        await blockEmbedding.rebuild(node: node)
        await refreshCard(forNodeID: nodeID)
        await embedCardIfNeeded(forNodeID: nodeID)
    }
    #endif

    func embedCardIfNeeded(forNodeID nodeID: String) async {
        guard let current = await card(forNodeID: nodeID),
              current.embeddingVersion < CardEmbeddingService.currentEmbeddingVersion else { return }
        let g = current.gist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty else { return }
        guard let vector = await CardEmbeddingService.shared.embed(g) else { return }
        guard var fresh = await card(forNodeID: nodeID),
              fresh.embeddingVersion < CardEmbeddingService.currentEmbeddingVersion,
              fresh.gist == current.gist else { return }
        fresh.embedding = vector
        fresh.embeddingBasis = .cardGist
        fresh.embeddingVersion = CardEmbeddingService.currentEmbeddingVersion
        fresh.updatedAt = Date()
        await saveCard(fresh)
        // ★ The map's language basis is the CARD-GIST cache, and it is warmed once per session — so
        // a node captured after launch was invisible to it and its re-drift reported `no-vector`.
        // Admit on write, at the one point the vector comes into existence. No-ops while the cache
        // is cold (see `admitCardVector`).
        //
        // ★★ THE RE-DRIFT FIRES HERE, not on the substrate write. The substrate vector lands at t3
        // (the FM pass); the CARD vector — what the map actually reads — is built at t4, after the
        // 500ms card debounce. A re-drift wired to the substrate write asked the cache before the
        // card existed and always logged `no-vector`. Admission is the one event that means "the map
        // can now see this node," so it is what re-drifts. Only when the vector truly entered the
        // warm cache (admit == true) — a cold-cache admission places nothing and the cold-start warm
        // re-form will handle it.
        if let node = nodes.first(where: { $0.id == nodeID }),
           SubstrateLayoutService.shared.admitCardVector(vector, for: node) {
            cardVectorAdmitted = nodeID
        }
    }

    /// Debounced per-node card write-through: refresh derivation then embed.
    /// Cancel+re-arm coalesces rapid edits, mirroring `enrichmentTasks`.
    private func scheduleCardRefresh(nodeID: String) {
        cardRefreshTasks[nodeID]?.cancel()
        cardRefreshTasks[nodeID] = Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            defer { self.cardRefreshTasks[nodeID] = nil }
            await self.refreshCard(forNodeID: nodeID)
            await self.embedCardIfNeeded(forNodeID: nodeID)
        }
    }

    private static let udCatalogFingerprintKey = "com.airpad.catalog.fingerprint"

    /// Arm the one-shot post-launch backfill off the launch path.
    private func armCatalogBackfill() {
        catalogBackfillTask?.cancel()
        // BUG 16 (ws-librarian-perf Part 3) — the skip decision runs OFF the main
        // actor. `Task(priority:) { @MainActor in … }` does NOT move @MainActor
        // work off main — priority only orders scheduling, so the whole 203-node
        // scan ran on main and stuttered the first scroll. `Task.detached` truly
        // leaves main: one cheap hop snapshots (id, updatedAt); the fingerprint +
        // compare run off-main; and ONLY a corpus that actually changed hops back
        // to main for the scan. An unchanged launch does zero per-node main work.
        catalogBackfillTask = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            let pairs = await self.backfillFingerprintPairs()
            let fingerprint = CorpusStore.catalogFingerprint(pairs)
            if fingerprint == CorpusStore.loadCatalogFingerprint() {
                bug16Log.notice("CatalogBackfill SKIP — corpus fingerprint unchanged (\(pairs.count, privacy: .public) nodes)")
                return
            }
            await self.backfillCatalog()
        }
    }

    /// Cheap (id, updatedAt) snapshot for the corpus fingerprint. Read on the main
    /// actor (one O(n) map), then fingerprinted off-main — see `armCatalogBackfill`.
    private func backfillFingerprintPairs() -> [(id: String, updatedAt: Date)] {
        nodes.map { (id: $0.id, updatedAt: $0.updatedAt) }
    }

    /// Corpus signature: every node's id + updatedAt, salted with the card
    /// embedding version (a version bump forces one full re-scan). Pure/nonisolated
    /// so the launch-time skip decision never touches the main actor.
    nonisolated static func catalogFingerprint(_ pairs: [(id: String, updatedAt: Date)]) -> String {
        let body = pairs
            .sorted { $0.id < $1.id }
            .map { "\($0.id)|\($0.updatedAt.timeIntervalSince1970)" }
            .joined(separator: ";")
        let salted = "v\(CardEmbeddingService.currentEmbeddingVersion);\(body)"
        let digest = SHA256.hash(data: Data(salted.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func loadCatalogFingerprint() -> String? {
        UserDefaults.standard.string(forKey: udCatalogFingerprintKey)
    }
    nonisolated static func storeCatalogFingerprint(_ fingerprint: String) {
        UserDefaults.standard.set(fingerprint, forKey: udCatalogFingerprintKey)
    }

    /// One-shot, resumable backfill over all nodes: refresh + embed each card.
    /// Idempotent (presence/hash/version checks make re-runs no-ops), so no
    /// completion flag is needed. Yields between nodes to stay idle-friendly.
    func backfillCatalog() async {
        let start = Date()
        let ids = nodes.map(\.id)
        var built = 0, skippedNoGist = 0, reEmbedded = 0
        bug16Log.notice("CatalogBackfill START total=\(ids.count)")
        for id in ids {
            if Task.isCancelled { break }
            let had = await card(forNodeID: id) != nil
            await refreshCard(forNodeID: id)
            guard let after = await card(forNodeID: id) else {
                if let node = nodes.first(where: { $0.id == id }), gist(for: node).isEmpty {
                    skippedNoGist += 1
                }
                continue
            }
            if !had { built += 1 }
            let versionBefore = after.embeddingVersion
            await embedCardIfNeeded(forNodeID: id)
            if let post = await card(forNodeID: id), post.embeddingVersion > versionBefore {
                reEmbedded += 1
            }
            // ws-librarian-perf Part 2 — larger inter-node yield spreads the
            // per-node main-actor continuations + iCloud round-trips over a wider
            // window so they rarely land inside a 60fps panel-drag frame. The
            // backfill is one-shot/idle-time, so a slower pace is free.
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        // Only record the fingerprint on a COMPLETE scan — a cancelled pass left
        // work undone, so the next launch must re-scan (don't persist a "clean"
        // signature over partial work). Computed from the current nodes so a manual
        // Settings rebuild also refreshes the signature.
        if !Task.isCancelled {
            CorpusStore.storeCatalogFingerprint(
                CorpusStore.catalogFingerprint(nodes.map { (id: $0.id, updatedAt: $0.updatedAt) })
            )
        }
        let duration = Date().timeIntervalSince(start)
        lastCatalogBackfillDuration = duration
        bug16Log.notice("CatalogBackfill END built=\(built) skippedNoGist=\(skippedNoGist) reEmbedded=\(reEmbedded) total=\(ids.count) dur=\(String(format: "%.1f", duration), privacy: .public)s")
        print("[CatalogBackfill] built=\(built) skippedNoGist=\(skippedNoGist) reEmbedded=\(reEmbedded) total=\(ids.count) dur=\(String(format: "%.1f", duration))s")
    }

    // MARK: - Brief R — block-index reconciler (mirror of the catalog backfill)

    private static let udBlockFingerprintKey = "com.airpad.blockindex.fingerprint"

    /// Arm the one-shot block-index reconciler off the launch path — the exact
    /// shape as `armCatalogBackfill`: ~5s delay, detached/off-main, fingerprint-
    /// gated so an unchanged corpus does zero work. Builds `blocks.json` for text
    /// nodes on a corpus the store never wrote through (the seeded sample, whose
    /// missing block index left corpus-Ask retrieval empty).
    private func armBlockBackfill() {
        blockBackfillTask?.cancel()
        blockBackfillTask = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            let pairs = await self.backfillFingerprintPairs()
            let fingerprint = CorpusStore.blockFingerprint(pairs)
            if fingerprint == CorpusStore.loadBlockFingerprint() {
                bug16Log.notice("BlockBackfill SKIP — fingerprint unchanged (\(pairs.count, privacy: .public) nodes)")
                return
            }
            await self.backfillBlockIndex()
        }
    }

    /// Block-index fingerprint: same (id, updatedAt) body as the catalog
    /// fingerprint, but salted with the BLOCK embedder version and stored under
    /// its OWN key — so a block-version bump forces one re-scan without touching
    /// the catalog signature, and vice versa.
    nonisolated static func blockFingerprint(_ pairs: [(id: String, updatedAt: Date)]) -> String {
        let body = pairs
            .sorted { $0.id < $1.id }
            .map { "\($0.id)|\($0.updatedAt.timeIntervalSince1970)" }
            .joined(separator: ";")
        let salted = "bv\(BlockEmbeddingService.currentEmbedderVersion);\(body)"
        let digest = SHA256.hash(data: Data(salted.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func loadBlockFingerprint() -> String? {
        UserDefaults.standard.string(forKey: udBlockFingerprintKey)
    }
    nonisolated static func storeBlockFingerprint(_ fingerprint: String) {
        UserDefaults.standard.set(fingerprint, forKey: udBlockFingerprintKey)
    }

    /// One-shot reconciler: rebuild `blocks.json` for every node whose index is
    /// MISSING or STALE (chunk sourceHashes drifted or embedder-version behind);
    /// skip nodes with no text; yield between nodes as the catalog backfill does;
    /// record the fingerprint only on a complete pass. `rebuild` is idempotent
    /// (reuses fresh blocks by (itemID, sourceHash) at the current version), so
    /// it re-embeds only the blocks that actually changed. Never touches
    /// `saveAndEnqueue`/`enqueueRebuild` or the Librarian.
    // MARK: - Brief Y Part E — search-index coverage dial (Settings)

    /// True while the block reconciler is running (launch pass OR a foreground
    /// "Rebuild now"). Drives the Settings row's "rebuilding…" state. Observable.
    private(set) var blockIndexRebuilding = false
    /// (nodes with a current index, nodes with text). nil until first computed.
    /// "no text" nodes are excluded from `total` (they carry no searchable blocks).
    private(set) var blockIndexCoverage: (current: Int, total: Int)? = nil

    /// Coverage tally for the Settings dial: for every node WITH text, is its block
    /// index present + current at the live embedder version? I/O-heavy (loads each
    /// sidecar), so it runs off the render path — the Settings row calls it on appear
    /// and after a rebuild, never per-frame.
    func refreshBlockIndexCoverage() async {
        let snapshot = nodes
        var total = 0, current = 0
        for node in snapshot {
            let specs = BlockChunker.chunk(node)
            if specs.isEmpty { continue }          // no text → not indexable, excluded
            total += 1
            if await blockIndexIsFresh(node, specs: specs) { current += 1 }
        }
        blockIndexCoverage = (current, total)
    }

    /// Foreground "Rebuild now" — the same reconciler, same 40ms pacing, run to
    /// completion with the coverage refreshed after. Safe to tap repeatedly (a
    /// fresh index rebuilds nothing).
    func rebuildBlockIndexNow() async {
        await backfillBlockIndex()
        await refreshBlockIndexCoverage()
    }

    func backfillBlockIndex() async {
        blockIndexRebuilding = true
        defer { blockIndexRebuilding = false }
        let start = Date()
        let snapshot = nodes
        var rebuilt = 0, skippedNoText = 0, fresh = 0
        bug16Log.notice("BlockBackfill START total=\(snapshot.count)")
        for node in snapshot {
            if Task.isCancelled { break }
            let specs = BlockChunker.chunk(node)
            if specs.isEmpty { skippedNoText += 1; continue }
            if await blockIndexIsFresh(node, specs: specs) { fresh += 1; continue }
            await blockEmbedding.rebuild(node: node)
            rebuilt += 1
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if !Task.isCancelled {
            CorpusStore.storeBlockFingerprint(
                CorpusStore.blockFingerprint(nodes.map { (id: $0.id, updatedAt: $0.updatedAt) })
            )
        }
        let dur = Date().timeIntervalSince(start)
        bug16Log.notice("BlockBackfill END rebuilt=\(rebuilt) skippedNoText=\(skippedNoText) fresh=\(fresh) total=\(snapshot.count) dur=\(String(format: "%.1f", dur), privacy: .public)s")
        print("[BlockBackfill] rebuilt=\(rebuilt) skippedNoText=\(skippedNoText) fresh=\(fresh) total=\(snapshot.count) dur=\(String(format: "%.1f", dur))s")
    }

    /// True when the on-disk index already covers exactly the current chunk specs
    /// at the current embedder version — nothing to rebuild. Missing index or any
    /// drift ⇒ false (rebuild).
    private func blockIndexIsFresh(_ node: Node, specs: [BlockChunkSpec]) async -> Bool {
        guard let index = try? await service.loadBlockIndex(forNodeID: node.id) else { return false }
        let want = Set(specs.map { "\($0.itemID)|\($0.sourceHash)" })
        let have = Set(index.blocks
            .filter { $0.embedderVersion == BlockEmbeddingService.currentEmbedderVersion }
            .map { "\($0.itemID)|\($0.sourceHash)" })
        return !want.isEmpty && want == have
    }

    /// Dev readout: catalog coverage across the live corpus. Loads each sidecar,
    /// so it's I/O-heavy — for the inspect view only.
    func catalogStatusSummary() async -> String {
        var present = 0, noGist = 0, stale = 0, embedded = 0
        for node in nodes {
            if let card = await card(forNodeID: node.id) {
                present += 1
                if card.contentHash != cardContentHash(for: node) { stale += 1 }
                if card.embedding != nil, card.embeddingVersion >= CardEmbeddingService.currentEmbeddingVersion {
                    embedded += 1
                }
            } else if gist(for: node).isEmpty {
                noGist += 1
            }
        }
        let dur = lastCatalogBackfillDuration.map { String(format: "%.1fs", $0) } ?? "—"
        return "cards \(present)/\(nodes.count) · no-gist \(noGist) · stale \(stale) · embedded \(embedded) · last backfill \(dur)"
    }

    // MARK: - Entry-primitive actions (Stage 3.1a commit (b))

    /// Renames an entry's user-facing display name. Trims whitespace; no-op
    /// if the result is empty or unchanged from the current name. Bumps both
    /// the entry's and node's `updatedAt`.
    func renameEntry(itemID: String, newName: String, nodeID: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].displayName != trimmed else { return }
        let now = Date()
        updated.items[itemIdx].displayName = trimmed
        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)
    }

    /// Duplicates an entry in place (inserted immediately after the original); display name gets a " copy" suffix so
    /// the user can tell them apart in the card stack. Amend 12-28j: a DEEP copy (`copyItem`) — every field, fresh ids,
    /// its own copies of the files. The old field-by-field copy dropped the photos / documents / links (a duplicated
    /// image showed nothing) and shared the original's files. No-op if the node or item is missing.
    func duplicateEntry(itemID: String, nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }),
              let itemIdx = node.items.firstIndex(where: { $0.id == itemID }) else { return }
        let original = node.items[itemIdx]
        await copyItem(original, from: nodeID, into: nodeID, insertAt: itemIdx + 1,
                       displayName: original.displayName.map { "\($0) copy" })
    }

    /// Amend 12-28j — an entry's file (entry-relative path) as a URL, when the library is open.
    func entryFileURL(nodeID: String, relativePath: String) async -> URL? {
        await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    /// Amend 12-28j — copies one of an entry's files into an entry's folder (an item copied between entries keeps its
    /// picture). False when the source file isn't there.
    func copyEntryFile(from sourceNodeID: String, _ relativePath: String, to destNodeID: String, _ destRelativePath: String) async -> Bool {
        do {
            return try await service.copyNodeFile(fromNodeID: sourceNodeID, relativePath: relativePath,
                                                  toNodeID: destNodeID, toRelativePath: destRelativePath)
        } catch {
            print("[CorpusStore] copyEntryFile \(relativePath): \(error)")
            return false
        }
    }

    /// Deletes an entry from a node, cleaning up any associated media file
    /// on disk first. No-op if the node or item is missing.
    ///
    /// Stage 3.1b — `item.file` is the relative path inside the node folder
    /// (e.g. `"items/<itemID>.m4a"`); we parse the extension and hand off
    /// to `iCloudDriveService.deleteItemFile` so file resolution stays in
    /// one place. Failure modes per the 3.1b brief:
    ///   • Missing file → log the inconsistency, proceed to remove the
    ///     entry. This handles already-orphaned items from pre-3.1b corpora
    ///     and the never-saved-due-to-prior-failure case.
    ///   • Filesystem throw (permissions, disk full, root unavailable) →
    ///     abort the deletion so the user can retry; the entry stays
    ///     visible rather than leaving a silent orphaned file behind.
    func deleteEntry(itemID: String, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }) else { return }
        let item = updated.items[itemIdx]
        // A note's inline images are its private children — reap them once the
        // note is gone (below) so they don't resurface as orphaned gallery cards.
        let inlineImageIDs: Set<String> = item.type == .text
            ? Set(MarkdownCodec.referencedImageItemIDs(in: item.content ?? ""))
            : []
        if let relativePath = item.file {
            let ext = (relativePath as NSString).pathExtension
            if !ext.isEmpty {
                do {
                    let removed = try await service.deleteItemFile(
                        nodeID: nodeID,
                        itemID: item.id,
                        fileExtension: ext
                    )
                    if !removed {
                        print("[CorpusStore] deleteEntry: media file missing for \(item.id) (\(relativePath)) — removing entry anyway")
                    }
                } catch {
                    print("[CorpusStore] deleteEntry: media file removal failed for \(item.id) (\(relativePath)): \(error) — aborting entry removal")
                    return
                }
            }
        }
        // AT19.3c — clean up the OG sidecar image for link entries. Independent
        // of `item.file` cleanup above (link entries don't use `file`). The
        // stored path is `items/<itemID>.og.<ext>`; we recover the dotted
        // extension (`og.<ext>`) by stripping the `<itemID>.` prefix so the
        // existing extension-agnostic `deleteItemFile` does the rest.
        if let ogRelative = item.ogImageFile,
           let dottedExt = ogSidecarExtension(from: ogRelative, itemID: item.id) {
            do {
                let removed = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: item.id,
                    fileExtension: dottedExt
                )
                if !removed {
                    print("[CorpusStore] deleteEntry: OG sidecar missing for \(item.id) (\(ogRelative)) — removing entry anyway")
                }
            } catch {
                print("[CorpusStore] deleteEntry: OG sidecar removal failed for \(item.id) (\(ogRelative)): \(error) — aborting entry removal")
                return
            }
        }
        // Stage 4.5 commit 5 — clean up LinkItem-level OG + favicon sidecars
        // for multi-link entries. Parallel to the legacy ogImageFile path
        // above but iterates the linkItems array. Unlike the legacy path,
        // failures here log-and-continue (don't abort entry removal): a
        // partial cleanup leaves at most a few orphan files on disk, which
        // is preferable to leaving the entry visible on screen after the
        // user asked it gone.
        if let linkItems = item.linkItems {
            for linkItem in linkItems {
                await deleteLinkItemSidecars(linkItem, nodeID: nodeID, logContext: "deleteEntry")
            }
        }
        // Stage 4.6 commit 4 — clean up DocumentItem-level file blobs +
        // thumbnail sidecars. Parallel to the linkItems iteration above.
        // The legacy `item.file` cleanup near the top of this method
        // already removed `items/<parentItemID>.<ext>`, which matches
        // `documentItems[0].filePath` when the entry was born via
        // `addDocumentEntry`. This iteration is idempotent —
        // `deleteItemFile` returns false on missing — so the legacy
        // path's attempt at `documentItems[0]` doesn't surface a
        // doubled error, and items at index 1+ get cleaned up here.
        if let documentItems = item.documentItems {
            for docItem in documentItems {
                await deleteDocumentItemSidecars(docItem, nodeID: nodeID, logContext: "deleteEntry")
            }
        }
        // Removing an above-fold item shrinks the card-view region by one;
        // the boundary must follow so items at higher indices don't slip
        // into the zone. Clamped at 0 so the field can never go negative.
        // fold-auto-default — only an AUTHORED fold shifts on delete; AUTO
        // (nil) recomputes on render, so leave it nil.
        let wasAboveFold = updated.foldIndex.map { itemIdx < $0 } ?? false
        updated.items.remove(at: itemIdx)
        if wasAboveFold {
            updated.foldIndex = updated.foldIndex.map { max(0, $0 - 1) }
        }
        updated.updatedAt = Date()
        await updateNode(updated)
        if !inlineImageIDs.isEmpty {
            await reapInlineImages(inlineImageIDs, nodeID: nodeID)
        }
    }

    /// AT19.3c — extracts the dotted file extension (e.g. `og.jpg`) from a
    /// stored `ogImageFile` path like `items/<itemID>.og.jpg`. Returns nil
    /// when the path doesn't start with the expected `<itemID>.` prefix so
    /// a malformed value can't cause us to delete a wrong file.
    private func ogSidecarExtension(from relativePath: String, itemID: String) -> String? {
        let filename = (relativePath as NSString).lastPathComponent
        let prefix = "\(itemID)."
        guard filename.hasPrefix(prefix) else { return nil }
        let ext = String(filename.dropFirst(prefix.count))
        return ext.isEmpty ? nil : ext
    }

    /// Stage 4.5 commit 5 — removes both the OG image and favicon sidecars
    /// for a `LinkItem`, logging on failure. Used by `removeLinkItem`
    /// (per-tile delete) and `deleteEntry` (whole-entry delete cleanup).
    /// Log-and-continue on every failure path so callers can keep their
    /// own success/failure contract; the worst case is a few orphan files
    /// in `items/`, which the user can never see and which don't grow
    /// without bound (one per deleted LinkItem at most).
    private func deleteLinkItemSidecars(_ linkItem: LinkItem, nodeID: String, logContext: String) async {
        if let path = linkItem.imageFile,
           let dottedExt = ogSidecarExtension(from: path, itemID: linkItem.id) {
            do {
                _ = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: linkItem.id,
                    fileExtension: dottedExt
                )
            } catch {
                print("[CorpusStore] \(logContext): LinkItem OG sidecar removal failed for \(linkItem.id) (\(path)): \(error)")
            }
        }
        if let path = linkItem.faviconFile,
           let dottedExt = ogSidecarExtension(from: path, itemID: linkItem.id) {
            do {
                _ = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: linkItem.id,
                    fileExtension: dottedExt
                )
            } catch {
                print("[CorpusStore] \(logContext): LinkItem favicon sidecar removal failed for \(linkItem.id) (\(path)): \(error)")
            }
        }
    }

    /// Stage 4.6 commit 4 — removes both the file blob and the thumbnail
    /// sidecar for a `DocumentItem`. Used by `removeDocumentItem`
    /// (per-tile delete) and by `deleteEntry`'s `documentItems`
    /// iteration. Log-and-continue on every failure path so callers can
    /// keep their own success/failure contract; the worst case is a few
    /// orphan files in `items/`, which the user can never see and which
    /// don't grow without bound (one blob + one thumbnail per deleted
    /// DocumentItem at most).
    ///
    /// File blob is at `items/<id>.<fileType>`; thumbnail at
    /// `items/<id>.thumb.<thumbExt>`. The thumbnail's dotted extension
    /// (`thumb.<ext>`) is recovered via the existing `ogSidecarExtension`
    /// helper — same shape ("strip the `<id>.` prefix, keep the rest"),
    /// despite the helper's link-era name; reused rather than duplicated
    /// since the shape is identical.
    private func deleteDocumentItemSidecars(_ docItem: DocumentItem, nodeID: String, logContext: String) async {
        if !docItem.fileType.isEmpty {
            do {
                _ = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: docItem.id,
                    fileExtension: docItem.fileType
                )
            } catch {
                print("[CorpusStore] \(logContext): DocumentItem file blob removal failed for \(docItem.id) (\(docItem.filePath)): \(error)")
            }
        }
        if let path = docItem.thumbnailFile,
           let dottedExt = ogSidecarExtension(from: path, itemID: docItem.id) {
            do {
                _ = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: docItem.id,
                    fileExtension: dottedExt
                )
            } catch {
                print("[CorpusStore] \(logContext): DocumentItem thumbnail removal failed for \(docItem.id) (\(path)): \(error)")
            }
        }
    }

    // MARK: - AT19.3c — Link entry OG fetch lifecycle

    /// AT19.3c — commits a URL on a link entry and clears any prior OG
    /// metadata so the next `applyOGFetch` (or lazy on-view refetch)
    /// starts clean. Does NOT delete a prior sidecar image from disk;
    /// that orphan is bounded (a user rarely re-edits a link URL) and
    /// stays out of the happy path until a re-edit cleanup pass is
    /// scoped explicitly.
    func setLinkEntryURL(nodeID: String, itemID: String, url: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }) else { return }
        var item = updated.items[itemIdx]
        item.url = url
        item.ogTitle = nil
        item.ogDescription = nil
        item.ogSiteName = nil
        item.ogImageFile = nil
        item.ogFetchedAt = nil
        // Brief BL1 — normalise at WRITE: a URL committed on the in-entry path gets its
        // linkItems[0] NOW, so "Save content" is available immediately (not only after the
        // async OG fetch lands). A (re)commit is a fresh URL, so the snapshot state resets.
        item.linkItems = [LinkItem(id: item.id, url: url, title: nil, description: nil,
                                   imageFile: nil, siteName: nil, faviconFile: nil,
                                   capturedAt: item.createdAt)]
        item.updatedAt = Date()
        updated.items[itemIdx] = item
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// AT19.3c — writes an `OGMetadataService.fetch` result back to a
    /// link entry. Saves the sidecar image (if present) via
    /// `saveItemFile`, populates the five OG fields, and stamps
    /// `ogFetchedAt`. A nil `metadata` (service couldn't get anything
    /// useful) still stamps `ogFetchedAt` so the lazy-fallback retry only
    /// re-fires after the staleness window — without that stamp, every
    /// view would re-hit a known-bad URL.
    func applyOGFetch(nodeID: String, itemID: String, metadata: OGMetadata?) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }) else { return }
        var item = updated.items[itemIdx]

        var imageRelativePath: String? = nil
        if let metadata, let tempURL = metadata.imageTempURL, let ext = metadata.imageExtension {
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: item.id,
                    sourceURL: tempURL,
                    fileExtension: "og.\(ext)"
                )
                imageRelativePath = "items/\(item.id).og.\(ext)"
                try? FileManager.default.removeItem(at: tempURL)
            } catch {
                print("[CorpusStore] applyOGFetch: sidecar save failed for \(item.id): \(error)")
                // Continue — still record the textual fields even if the
                // image couldn't land.
            }
        }

        // Brief CG — filter bot-wall/captcha text from the CARD-FACING OG fields too (not only the
        // naming fields below): `singleLinkItems` lifts `ogTitle`/`ogDescription` into the displayed
        // `LinkItem`, so an unfiltered "px-captcha" showed on the link card.
        item.ogTitle = metadata?.title.flatMap { Self.isBotWallText($0) ? nil : $0 }
        item.ogDescription = metadata?.description.flatMap { Self.isBotWallText($0) ? nil : $0 }   // BL3.2 — real og/meta only; card-facing
        item.ogSiteName = metadata?.siteName
        item.ogImageFile = imageRelativePath
        item.ogFetchedAt = Date()

        // Brief BL2 — ONE metadata path. Propagate the derived link fields into the buckets
        // `classifyContent(.link)` reads (`title` + `preview`) so the in-entry link path names
        // + summarises exactly like the capture-button path. `addLinkNode` used to do this
        // inline; it now lives here so both callers share it and can't drift.
        // Brief CG — a bot-wall / captcha interstitial ("px-captcha", Cloudflare "Just a moment…")
        // is NOT content: it must not become the link's title/preview (and so must not feed naming).
        if let ogTitle = metadata?.title, !ogTitle.isEmpty, !Self.isBotWallText(ogTitle) { item.title = ogTitle }
        // Derived preview: a real og/meta description if present, else the readable body text.
        // BL3.2 keeps readable OUT of the card (`ogDescription`) but IN naming + search here.
        if let preview = metadata?.description ?? metadata?.readableText, !preview.isEmpty, !Self.isBotWallText(preview) {
            item.preview = preview
        }

        // Brief BL1 — normalise the single-link shape so "Save content" is ALWAYS available,
        // whatever path created the link. Preserves any existing snapshot trio.
        item.linkItems = Self.singleLinkItems(for: item)

        updated.items[itemIdx] = item
        updated.updatedAt = Date()
        await updateNode(updated, origin: .background)

        // Brief BP1 — the moment the OG title is known, record it as a GHOST title suggestion
        // (a `.propose` proposal), NEVER a written field. Shown as ghost text in a fresh capture,
        // committed only at Done. The UPSTREAM trigger every path reaches; no-op on a note with
        // text, a `.user`/already-authored title, or delegate-off.
        await proposeLinkTitleFromOG(nodeID: nodeID)

        // Brief BP3 — DEFERRED Done. When Done beat the OG fetch, `processNodeWithAI` hit
        // `.noContent` and recorded the node in `pendingLinkAuthor` (an explicit "Done ran, content
        // not ready" marker — NOT `needsAIProcessing`, which the eager pass also clears mid-compose).
        // Now that the content has arrived, honour that deferred intent ONCE: a committed pass
        // promotes the ghost title + authors the summary. During composing the node is NOT in the
        // set, so this never pre-empts Done.
        if pendingLinkAuthor.contains(nodeID) {
            pendingLinkAuthor.remove(nodeID)
            await enrichIfNeeded(nodeID: nodeID, at: .committed)
        }
    }

    /// Brief BL1 — the canonical single-link `linkItems` for a `.link` NodeItem, lifted from
    /// its legacy `url` + OG fields. Idempotent: reuses an existing `linkItems[0]`'s id and
    /// PRESERVES its snapshot trio, so re-normalising never drops a saved "Save content" pass.
    /// Leaves a multi-link (gallery) entry untouched; returns nil only when there's no URL.
    /// `nonisolated` — a pure function of its argument (no store state), so callers off the
    /// main actor (the `-BLLinkSelfTest` harness) can reach it too.
    nonisolated static func singleLinkItems(for item: NodeItem) -> [LinkItem]? {
        if let existing = item.linkItems, existing.count > 1 { return existing }  // gallery — leave it
        guard let url = item.url, !url.isEmpty else { return item.linkItems }
        let existing = item.linkItems?.first
        var lifted = LinkItem(
            id: existing?.id ?? item.id,
            url: url,
            title: item.ogTitle ?? existing?.title,
            description: item.ogDescription ?? existing?.description,
            imageFile: item.ogImageFile ?? existing?.imageFile,
            siteName: item.ogSiteName ?? existing?.siteName,
            faviconFile: existing?.faviconFile,
            capturedAt: existing?.capturedAt ?? item.createdAt
        )
        lifted.snapshotText = existing?.snapshotText
        lifted.snapshotAt = existing?.snapshotAt
        lifted.snapshotWordCount = existing?.snapshotWordCount
        return [lifted]
    }

    /// Brief BL1 — on-appear migration for EXISTING legacy links (stored before BL, or via a
    /// path that wrote only the legacy `url`): lift the stored `url` + OG fields into
    /// `linkItems[0]` so "Save content" appears WITHOUT waiting for a re-fetch. No-op when the
    /// entry already has `linkItems`, isn't a `.link`, or has no URL. Idempotent.
    func normalizeLegacyLinkItem(nodeID: String, itemID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .link,
              (updated.items[itemIdx].linkItems?.isEmpty ?? true),
              !(updated.items[itemIdx].url?.isEmpty ?? true) else { return }
        var item = updated.items[itemIdx]
        item.linkItems = Self.singleLinkItems(for: item)
        updated.items[itemIdx] = item
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// AT19.3c — resolves the on-disk URL for a link entry's OG sidecar
    /// image. Companion to `itemFileURL(for:nodeID:)` which only resolves
    /// `item.file`; OG images live under a parallel field.
    func ogImageFileURL(for item: NodeItem, nodeID: String) async -> URL? {
        guard let relativePath = item.ogImageFile else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    // MARK: - Stage 4.5 — Link gallery store methods

    /// Stage 4.5 commit 2 — appends a single link to an EXISTING `.link`
    /// entry's `linkItems` array, OG-fetching asynchronously. Parallel to
    /// `appendMediaItems` for the media gallery. Silently bails on a
    /// missing node/entry, a `.link` type mismatch, or an empty URL.
    ///
    /// Lift-on-append: if the entry has `linkItems == nil` but
    /// `item.url` set (the post-`setLinkEntryURL` shape on entries created
    /// post-commit-1 without a migration pass yet), the legacy URL is
    /// lifted into `linkItems[0]` first by reusing the parent NodeItem's
    /// `og*` fields — same shape as `migrateEntrySchemaV2ToV3` builds.
    /// The new URL is then appended as `linkItems[1]`. This keeps the
    /// invariant "any entry with a URL committed has linkItems
    /// populated" alive post-append without needing a migration sweep.
    ///
    /// View-mode default: first-transition writer per §7 of the brief.
    /// When `linkViewMode == nil && combined.count >= 2`, sets it to
    /// `.carousel` for ≤3 items or `.grid` for ≥4 — same threshold as
    /// `appendMediaItems` uses for the media gallery.
    ///
    /// Auto-rename to "Links" / "Links N" fires once on the 1→2 crossing
    /// (`existing.count < 2 && combined.count >= 2`) when displayName
    /// matches an auto-generated default per `isAutoGeneratedLinkName`.
    /// Downward stickiness (gallery → single via per-tile delete) is
    /// preserved by `removeLinkItem` leaving displayName untouched.
    /// Parallels the media gallery's commit-8 rule (see
    /// `appendMediaItems`).
    ///
    /// OG fetch: the new LinkItem is persisted with nil OG fields and
    /// returned immediately; an unstructured `Task` kicks off
    /// `OGMetadataService.fetch` and routes the result back through
    /// `applyOGFetchToLinkItem` once the service completes. The fetch
    /// is fire-and-forget from the caller's perspective — failure logs
    /// inside `applyOGFetchToLinkItem` but does not block the append.
    /// This matches `appendMediaItems`'s "persist now, render bare,
    /// upgrade async" cadence — commit 3's `LinkGalleryTile` handles
    /// the bare → rich transition when fields populate.
    @discardableResult
    func appendLinkItem(
        toEntryID entryID: String,
        nodeID: String,
        url: String
    ) async -> LinkItem? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return nil }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              updated.items[itemIdx].type == .link else { return nil }

        let now = Date()
        var existing = updated.items[itemIdx].linkItems ?? []

        // Lift-on-append: surface the legacy `url` + NodeItem-level OG
        // fields into linkItems[0] before appending the new one. Mirrors
        // the v2→v3 migration step's shape so the array converges on the
        // same final layout regardless of whether the entry was migrated
        // or appended into first.
        if existing.isEmpty,
           let legacyURL = updated.items[itemIdx].url,
           !legacyURL.isEmpty {
            existing.append(
                LinkItem(
                    id: updated.items[itemIdx].id,
                    url: legacyURL,
                    title: updated.items[itemIdx].ogTitle,
                    description: updated.items[itemIdx].ogDescription,
                    imageFile: updated.items[itemIdx].ogImageFile,
                    siteName: updated.items[itemIdx].ogSiteName,
                    faviconFile: nil,
                    capturedAt: updated.items[itemIdx].createdAt
                )
            )
        }

        let newItem = LinkItem(
            id: UUID().uuidString,
            url: trimmed,
            title: nil,
            description: nil,
            imageFile: nil,
            siteName: nil,
            faviconFile: nil,
            capturedAt: now
        )
        let combined = existing + [newItem]
        updated.items[itemIdx].linkItems = combined

        // First-transition view-mode default (gated per §7 of the brief).
        if updated.items[itemIdx].linkViewMode == nil && combined.count >= 2 {
            updated.items[itemIdx].linkViewMode = combined.count <= 3 ? .carousel : .grid
        }

        // Stage 4.5 commit 6 — upward auto-rename trigger. Fires once, at
        // the moment the entry crosses single → multi-link
        // (existing.count < 2 && combined.count >= 2). Parallels the
        // commit-8 rule in `appendMediaItems`. The `existing` count is
        // measured after the lift-on-append above, so a legacy entry
        // whose URL just got lifted into linkItems[0] correctly reads as
        // 1 here and triggers the rename when the user adds a second URL.
        let crossingToMulti = existing.count < 2 && combined.count >= 2
        if crossingToMulti,
           isAutoGeneratedLinkName(updated.items[itemIdx].displayName) {
            updated.items[itemIdx].displayName = nextLinksName(in: updated, excludingItemID: entryID)
        }

        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)

        // Fire OG fetch for the newly appended LinkItem; the result lands
        // back via `applyOGFetchToLinkItem` once the service completes.
        // The lifted-from-legacy item (when it happened) keeps whatever OG
        // fields were already populated on the parent NodeItem — its
        // refetch-when-stale is handled at the render site (commit 3
        // tile's onAppear), mirroring `LinkEntryBody.refetchIfStaleOrMissing`.
        if let fetchURL = URL(string: trimmed) {
            let capturedEntryID = entryID
            let capturedNodeID = nodeID
            let capturedLinkItemID = newItem.id
            Task {
                let metadata = await OGMetadataService().fetch(url: fetchURL)
                await applyOGFetchToLinkItem(
                    nodeID: capturedNodeID,
                    entryID: capturedEntryID,
                    linkItemID: capturedLinkItemID,
                    metadata: metadata
                )
            }
        }

        return newItem
    }

    /// Stage 4.5 commit 2 — creates a new `.link` entry pre-populated with
    /// N≥1 links. Parallel to `addMediaItems` for the media gallery.
    /// Future-use shape: the brief lists this as the third
    /// view-mode-default writer (creation-with-N≥2) alongside
    /// `appendLinkItem` and `setEntryLinkViewMode`. No commit-2 caller
    /// uses it yet — QuikCapture's single-URL creation path stays on
    /// the legacy `createLinkNode` flow until a multi-URL capture
    /// surface lands (separate workstream).
    ///
    /// View-mode default uses the same ≤3 → carousel / ≥4 → grid
    /// threshold as `appendLinkItem`. Single-link creations leave
    /// `linkViewMode = nil` so a later first-transition via append picks
    /// the default at that moment, matching `addMediaItems`'s behavior.
    @discardableResult
    func addLinkItems(
        toNodeID targetNodeID: String?,
        urls: [String],
        position: CGPoint
    ) async -> NodeItem? {
        let normalized = urls
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return nil }

        let now = Date()
        let parentItemID = UUID().uuidString
        let linkItems: [LinkItem] = normalized.enumerated().map { (idx, u) in
            LinkItem(
                id: idx == 0 ? parentItemID : UUID().uuidString,
                url: u,
                title: nil,
                description: nil,
                imageFile: nil,
                siteName: nil,
                faviconFile: nil,
                capturedAt: now
            )
        }

        let initialViewMode: LinkViewMode? = normalized.count >= 2
            ? (normalized.count <= 3 ? .carousel : .grid)
            : nil

        // displayName: single-link entries leave nil so the type default
        // ("Link") wins on read. N≥2 creations get "Links" / "Links N"
        // — when the target node exists, scan it for sibling
        // `Links`/`Links N` to pick the next free index; for new-node
        // creations the entry is alone in the node, so "Links" wins.
        // Parallel to the commit-8 media-gallery rule.
        let initialDisplayName: String?
        if normalized.count >= 2 {
            if let nodeID = targetNodeID,
               let existingNode = nodes.first(where: { $0.id == nodeID }) {
                initialDisplayName = nextLinksName(in: existingNode, excludingItemID: parentItemID)
            } else {
                initialDisplayName = "Links"
            }
        } else {
            initialDisplayName = nil
        }

        var entry = NodeItem(
            id: parentItemID,
            type: .link,
            createdAt: now,
            url: normalized.first,
            linkItems: linkItems,
            linkViewMode: initialViewMode
        )
        entry.displayName = initialDisplayName

        let resolvedNodeID: String
        if let nodeID = targetNodeID, nodes.contains(where: { $0.id == nodeID }) {
            await appendItemToNode(nodeID: nodeID, item: entry)
            resolvedNodeID = nodeID
        } else {
            let title = normalized.first.flatMap { URL(string: $0)?.host } ?? "Link"
            let node = Node(
                id: UUID().uuidString,
                createdAt: now,
                updatedAt: now,
                title: title,
                summary: "",
                tags: [],
                mood: nil,
                isMeta: false,
                provenance: nil,
                threads: [],
                location: nil,
                items: [entry],
                domain: nil,
                domainConfirmed: false,
                needsAIProcessing: true
            )
            await addNode(node, position: position)
            resolvedNodeID = node.id
        }

        // Fire one OG fetch per LinkItem in the new entry. Each result
        // routes back independently via `applyOGFetchToLinkItem`. Matches
        // the per-item fan-out the gallery uses for media but for OG
        // metadata instead of asset import.
        for link in linkItems {
            guard let fetchURL = URL(string: link.url) else { continue }
            let capturedNodeID = resolvedNodeID
            let capturedEntryID = parentItemID
            let capturedLinkItemID = link.id
            Task {
                let metadata = await OGMetadataService().fetch(url: fetchURL)
                await applyOGFetchToLinkItem(
                    nodeID: capturedNodeID,
                    entryID: capturedEntryID,
                    linkItemID: capturedLinkItemID,
                    metadata: metadata
                )
            }
        }

        return entry
    }

    /// Stage 4.5 commit 2 — writes an `OGMetadataService.fetch` result
    /// back to a specific `LinkItem` in a `.link` entry. Parallel to
    /// `applyOGFetch` for the legacy NodeItem-level OG fields, but
    /// targets a single item in the `linkItems` array by id. The OG
    /// image sidecar lands at `items/<linkItemID>.og.<ext>` — the
    /// `LinkItem.id` (not the parent entry id) is the sidecar key, so
    /// multi-link entries can hold N independent OG images without
    /// collision. A nil `metadata` (service couldn't get anything
    /// useful) is intentionally NOT written back here — without a
    /// per-LinkItem `ogFetchedAt` field there's no staleness window to
    /// gate; the caller (commit 3 tile renderer) handles the no-rich-
    /// metadata case as a bare-URL render and may retry on next view.
    func applyOGFetchToLinkItem(
        nodeID: String,
        entryID: String,
        linkItemID: String,
        metadata: OGMetadata?
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var linkItems = updated.items[itemIdx].linkItems,
              let linkIdx = linkItems.firstIndex(where: { $0.id == linkItemID }) else { return }
        guard let metadata else { return }

        var imageRelativePath: String? = nil
        if let tempURL = metadata.imageTempURL, let ext = metadata.imageExtension {
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: linkItemID,
                    sourceURL: tempURL,
                    fileExtension: "og.\(ext)"
                )
                imageRelativePath = "items/\(linkItemID).og.\(ext)"
                try? FileManager.default.removeItem(at: tempURL)
            } catch {
                print("[CorpusStore] applyOGFetchToLinkItem: sidecar save failed for \(linkItemID): \(error)")
                // Continue — still record the textual fields even if the
                // image couldn't land.
            }
        }

        // Stage 4.5 commit 4 — favicon sidecar lands alongside the OG
        // image at `items/<linkItemID>.favicon.<ext>`. Independent failure
        // mode: a failed favicon save doesn't invalidate OG image or text.
        var faviconRelativePath: String? = nil
        if let tempURL = metadata.faviconTempURL, let ext = metadata.faviconExtension {
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: linkItemID,
                    sourceURL: tempURL,
                    fileExtension: "favicon.\(ext)"
                )
                faviconRelativePath = "items/\(linkItemID).favicon.\(ext)"
                try? FileManager.default.removeItem(at: tempURL)
            } catch {
                print("[CorpusStore] applyOGFetchToLinkItem: favicon sidecar save failed for \(linkItemID): \(error)")
            }
        }

        var item = linkItems[linkIdx]
        item.title = metadata.title
        item.description = metadata.description
        item.siteName = metadata.siteName
        item.imageFile = imageRelativePath
        item.faviconFile = faviconRelativePath
        linkItems[linkIdx] = item
        updated.items[itemIdx].linkItems = linkItems
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated, origin: .background)
    }

    /// Stage 4.6 commit 5 — writeback for a `LinkSnapshotService` pass.
    /// Mirrors `applyOGFetchToLinkItem`'s ID-match guards (node → entry
    /// → linkItems → linkIdx) so a LinkItem that was deleted while the
    /// snapshot was in flight no-ops cleanly. Writes `snapshotText`,
    /// `snapshotAt`, and `snapshotWordCount` atomically — the trio
    /// either all land or none do, so the renderer never sees a
    /// partially populated snapshot. No sidecar handling here:
    /// `snapshotText` is in-line on the LinkItem, not a file blob.
    func applyLinkSnapshot(
        nodeID: String,
        entryID: String,
        linkItemID: String,
        snapshot: LinkSnapshot
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var linkItems = updated.items[itemIdx].linkItems,
              let linkIdx = linkItems.firstIndex(where: { $0.id == linkItemID }) else { return }

        var item = linkItems[linkIdx]
        item.snapshotText = snapshot.text
        item.snapshotAt = snapshot.capturedAt
        item.snapshotWordCount = snapshot.wordCount
        linkItems[linkIdx] = item
        updated.items[itemIdx].linkItems = linkItems
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.5 commit 3 — user-driven view-mode toggle for a `.link`
    /// entry's gallery presentation. Parallel to `setEntryViewMode` for
    /// `.imageVideo`. Permissive — writes regardless of `linkItems.count`
    /// since the renderer (`LinkGalleryBody`) gates the toggle visibility
    /// itself. Silently bails on missing node/entry or `.link` type
    /// mismatch.
    func setEntryLinkViewMode(itemID: String, nodeID: String, viewMode: LinkViewMode) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .link,
              updated.items[itemIdx].linkViewMode != viewMode else { return }
        updated.items[itemIdx].linkViewMode = viewMode
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.6 commit 4 — user-driven view-mode toggle for a `.document`
    /// entry's gallery presentation. Direct parallel to
    /// `setEntryLinkViewMode`. Permissive — writes regardless of
    /// `documentItems.count` since the renderer (`DocumentGalleryBody`)
    /// gates the toggle's visibility itself. Silently bails on missing
    /// node/entry or `.document` type mismatch.
    func setEntryDocumentViewMode(itemID: String, nodeID: String, viewMode: DocumentViewMode) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .document,
              updated.items[itemIdx].documentViewMode != viewMode else { return }
        updated.items[itemIdx].documentViewMode = viewMode
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.5 commit 3 — resolves the on-disk URL for a LinkItem's OG
    /// sidecar image. Parallel to `ogImageFileURL(for:nodeID:)` for the
    /// legacy NodeItem-level OG image. The relative path is stored
    /// verbatim on `LinkItem.imageFile` (e.g. `items/<linkID>.og.jpg`),
    /// matching what `applyOGFetchToLinkItem` writes.
    func resolveLinkItemImageURL(_ linkItem: LinkItem, nodeID: String) async -> URL? {
        guard let relativePath = linkItem.imageFile else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    /// Stage 4.5 commit 4 — resolves the on-disk URL for a LinkItem's
    /// favicon sidecar. Parallel to `resolveLinkItemImageURL`; the
    /// relative path is stored on `LinkItem.faviconFile` as
    /// `items/<linkID>.favicon.<ext>`, matching what
    /// `applyOGFetchToLinkItem` writes.
    func resolveLinkItemFaviconURL(_ linkItem: LinkItem, nodeID: String) async -> URL? {
        guard let relativePath = linkItem.faviconFile else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    /// Stage 4.5 commit 5 — resolves the effective OG image URL for a
    /// `.link` entry that may be backed by either `linkItems[0]` or the
    /// legacy NodeItem-level `ogImageFile`. `linkItems[0]` wins when
    /// present so a 2→1 down-collapse (per-tile delete) keeps showing
    /// the surviving LinkItem's image even though the legacy field
    /// still holds the deleted item's data. Used by `OGPreviewView`.
    func effectiveOGImageURL(for item: NodeItem, nodeID: String) async -> URL? {
        let relativePath = item.linkItems?.first?.imageFile ?? item.ogImageFile
        guard let relativePath else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    /// Stage 4.5 commit 5 — removes a single `LinkItem` from a `.link`
    /// entry's `linkItems` array and cleans up both its OG image and
    /// favicon sidecars. Called from the per-tile … menu in
    /// `LinkGalleryTile`. Down-collapse handling (count 2→1) does NOT
    /// promote survivor data to legacy fields here; `OGPreviewView` now
    /// reads from `linkItems[0]` when present, so the rendering stays
    /// correct without a sync step. The 0-item edge case (count 1→0,
    /// theoretically reachable via repeated removes) leaves the entry
    /// with `linkItems: []`; `EntryCard` dispatches to `LinkEntryBody`
    /// which renders State A (empty URL field) if both linkItems and
    /// legacy `item.url` are empty — user can re-add or delete the
    /// entry. No silent self-delete to avoid surprising the user.
    func removeLinkItem(entryID: String, nodeID: String, linkItemID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var linkItems = updated.items[itemIdx].linkItems,
              let linkIdx = linkItems.firstIndex(where: { $0.id == linkItemID }) else { return }

        let removed = linkItems.remove(at: linkIdx)
        await deleteLinkItemSidecars(removed, nodeID: nodeID, logContext: "removeLinkItem")

        updated.items[itemIdx].linkItems = linkItems
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.6 commit 4 — removes a single `DocumentItem` from a
    /// `.document` entry's `documentItems` array and cleans up both
    /// its file blob and thumbnail sidecar. Called from the per-tile
    /// `…` menu in `DocumentGalleryTile`. Direct parallel to
    /// `removeLinkItem`.
    ///
    /// Down-collapse handling (count 2→1): no legacy-field promotion
    /// needed — `DocumentEntryBody` reads `documentItems[0]` for
    /// rendering when present, so the survivor still displays
    /// correctly even though `item.file` may point at the deleted
    /// item's path. The stale legacy field is harmless on screen and
    /// `deleteEntry`'s file-cleanup pass is idempotent against the
    /// already-deleted file.
    ///
    /// The single-doc `…` menu omits Delete (per the Stage 4.6 C4 brief
    /// confirmation), so 1→0 is unreachable through this method —
    /// `removeDocumentItem` only fires from the multi-doc gallery tile.
    /// Belt-and-suspenders: if a future caller does drive 1→0, the
    /// entry survives with `documentItems: []`, `EntryCard` dispatches
    /// to `DocumentEntryBody`, which falls back to the legacy
    /// `item.file` filename — same shape as the link side's State A.
    func removeDocumentItem(entryID: String, nodeID: String, documentItemID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var documentItems = updated.items[itemIdx].documentItems,
              let docIdx = documentItems.firstIndex(where: { $0.id == documentItemID }) else { return }

        let removed = documentItems.remove(at: docIdx)
        await deleteDocumentItemSidecars(removed, nodeID: nodeID, logContext: "removeDocumentItem")

        updated.items[itemIdx].documentItems = documentItems
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 3.1b — moves an entry within a node's items array. Single
    /// persisted mutation per reorder cycle: the controller holds the
    /// transient drag state, the store sees one final commit. No-op if
    /// `from == to`, indices are out of range, or the node is missing.
    ///
    /// `entry.updatedAt` is *not* touched (reordering is not editing); only
    /// `node.updatedAt` bumps so the on-disk file reflects the new order.
    func moveEntry(nodeID: String, from: Int, to: Int) async {
        guard let updated = applyMoveEntry(nodeID: nodeID, from: from, to: to) else { return }
        do { try await saveAndEnqueue(updated) } catch {
            print("[CorpusStore] moveEntry persist error: \(error)")
        }
    }

    /// Synchronous in-memory half of `moveEntry`. Returned so a UI flow can
    /// batch the array mutation with view-state compensation (e.g. the
    /// reorder-drag landing) in a single SwiftUI render tick, then persist
    /// to disk asynchronously via `persistNode(_:)`. Splitting the two halves
    /// is the difference between a smooth landing and a one-frame flash at
    /// `slotPitch × slotDelta` (T observed 2026-05-16).
    @discardableResult
    func applyMoveEntry(nodeID: String, from: Int, to: Int) -> Node? {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return nil }
        var updated = nodes[nodeIdx]
        let count = updated.items.count
        guard from >= 0, from < count, to >= 0, to < count, from != to else { return nil }
        let item = updated.items.remove(at: from)
        updated.items.insert(item, at: to)
        updated.updatedAt = Date()
        nodes[nodeIdx] = updated
        return updated
    }

    /// Synchronous in-memory mutator for the fold boundary. Returned so a
    /// UI flow can batch a fold change with a preceding `applyMoveEntry`
    /// inside one SwiftUI render tick (the promote/demote flow), then
    /// persist via `persistNode(_:)`. Clamps to `[0, items.count]` so the
    /// invariant is enforced at the single point of mutation.
    @discardableResult
    func setFoldIndex(_ newValue: Int, nodeID: String) -> Node? {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return nil }
        var updated = nodes[nodeIdx]
        updated.foldIndex = max(0, min(updated.items.count, newValue))
        updated.updatedAt = Date()
        nodes[nodeIdx] = updated
        return updated
    }

    /// Persists a node already mutated in memory. Pair with `applyMoveEntry`
    /// (or other sync mutators) when the call site needs to control exactly
    /// when the disk save runs relative to view-state changes.
    func persistNode(_ node: Node) async {
        do { try await saveAndEnqueue(node) } catch {
            print("[CorpusStore] persistNode error: \(error)")
        }
    }

    /// Persists the collapsed/expanded state for an entry card. Does not
    /// bump the entry's `updatedAt` — collapse is UI state, not content
    /// edit. The node-level `updatedAt` still bumps so the on-disk file
    /// reflects the latest save. No-op if the state already matches.
    func setEntryExpanded(itemID: String, isExpanded: Bool, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].isExpanded != isExpanded else { return }
        updated.items[itemIdx].isExpanded = isExpanded
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    // MARK: - Hero image (hero-image v1)
    //
    // Reference model B: the node stores the image's relative file path
    // (`items/<id>.<ext>`) — the same handle standalone `.image` entries
    // and gallery tiles already expose. Resolution flows through the
    // existing `service.resolveItemPath(nodeID:, relativePath:)` against
    // the hero's own node folder, since the hero always lives on its
    // own node. No asset layer, no migration.

    /// Pins a node's hero banner to the image at `relativePath`. No-op
    /// when the path is already set.
    ///
    /// hero-empty-picker (H1, revised) — also runs `cleanupOwnedCover`
    /// against the *outgoing* path so a swap from a Photos-library cover
    /// (a `cover-` prefixed file we own) to anything else deletes the
    /// orphaned bytes. Cleanup is a no-op for paths that don't carry the
    /// `cover-` itemID prefix (i.e., gallery-item files), so the
    /// node-image and gallery-viewer callers stay unaffected.
    func setCoverImage(relativePath: String, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard updated.coverImageRelativePath != relativePath else { return }
        let old = updated.coverImageRelativePath
        updated.coverImageRelativePath = relativePath
        updated.updatedAt = Date()
        await updateNode(updated)
        await cleanupOwnedCover(old, nodeID: nodeID)
    }

    /// Clears a node's hero banner; banner falls back to the morphing
    /// gradient. No-op when nothing was set.
    ///
    /// hero-empty-picker (H1, revised) — when the outgoing path is a
    /// `cover-` prefixed file we own, delete it from disk too. Without
    /// this, library-sourced heroes would orphan their bytes in `items/`
    /// after a remove. Gallery-item paths are guarded out by the
    /// prefix check in `cleanupOwnedCover`.
    func clearCoverImage(nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard updated.coverImageRelativePath != nil else { return }
        let old = updated.coverImageRelativePath
        updated.coverImageRelativePath = nil
        updated.updatedAt = Date()
        await updateNode(updated)
        await cleanupOwnedCover(old, nodeID: nodeID)
    }

    /// #7 (hero-crop v2) — persists the hero banner's crop (normalized offset;
    /// see `HeroCrop`). Only touches `heroCrop`, leaving the cover path
    /// untouched. Repositioning IS a user edit → bumps `updatedAt`. No-op when
    /// unchanged (the drag commits on every release, so identical re-commits are
    /// common). The render path treats `.zero` offset as the centered crop.
    func setHeroCrop(_ crop: HeroCrop, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard updated.heroCrop != crop else { return }
        updated.heroCrop = crop
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Brief AZ3 — set the explicit "Body" override on a `.text` item's FIRST paragraph
    /// (`NodeItem.firstParaExplicitBody`). Fired when the user picks "Body" in the Aa
    /// styles while the caret sits in the auto-titled paragraph 1, so the entry-title
    /// styling turns OFF for that item and STICKS. Stored on the item, never in the
    /// markdown. Mirrors `setEntryExpanded` (per-item Bool, no-op-skipping, race-safe:
    /// no suspension between the fresh read and the write).
    func setFirstParaExplicitBody(_ value: Bool, itemID: String, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .text,
              (updated.items[itemIdx].firstParaExplicitBody ?? false) != value else { return }
        let now = Date()
        updated.items[itemIdx].firstParaExplicitBody = value
        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)
    }

    /// Brief AZ4 — set (or clear, with `nil`) THIS entry's body-typeface override
    /// (`Node.perEntryBodyFont`). `nil` = follow the global "Default font". The note
    /// editor re-faces live when this changes. Mirrors `setHeroCrop` (per-node value,
    /// no-op-skipping, race-safe).
    func setEntryBodyFont(_ font: EntryBodyFont?, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard updated.perEntryBodyFont != font else { return }
        updated.perEntryBodyFont = font
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Resolves the on-disk URL of a node's hero image, or `nil` when
    /// none is set. The hero always lives on its own node, so the node's
    /// own id is the resolution context.
    func coverImageURL(for node: Node) async -> URL? {
        guard let path = node.coverImageRelativePath else { return nil }
        return await service.resolveItemPath(nodeID: node.id, relativePath: path)
    }

    /// hero-empty-picker (H1, revised) — copies a Photos-library pick
    /// (already exported to a temp file by the picker handler) into the
    /// node's `items/` directory as a **cover-only** asset: a file with
    /// no matching `NodeItem`, owned exclusively by `coverImageRelativePath`.
    ///
    /// The itemID is `"cover-<UUID>"` — the `cover-` prefix is the
    /// load-bearing safety invariant for `cleanupOwnedCover`, which uses
    /// it to distinguish files we own (and may delete on replace/clear)
    /// from gallery-item files (bare UUIDs, never to be touched here).
    /// Gallery enumeration is driven by `node.items`, so this file is
    /// invisible to galleries; it's referenced only by the hero field.
    ///
    /// Durability: the source URL is a temp file we exported from the
    /// PHPicker pipeline — the bytes now live in the node's iCloud
    /// folder, so deleting the original from the user's Photos library
    /// does not affect the hero.
    func setCoverImageFromTempFile(sourceURL: URL, fileExtension: String, nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let itemID = "cover-\(UUID().uuidString)"
        do {
            try await service.saveItemFile(
                nodeID: nodeID,
                itemID: itemID,
                sourceURL: sourceURL,
                fileExtension: fileExtension
            )
        } catch {
            print("[CorpusStore] setCoverImageFromTempFile: save failed: \(error)")
            try? FileManager.default.removeItem(at: sourceURL)
            return
        }
        let relativePath = "items/\(itemID).\(fileExtension)"
        var updated = nodes[nodeIdx]
        let old = updated.coverImageRelativePath
        updated.coverImageRelativePath = relativePath
        updated.updatedAt = Date()
        await updateNode(updated)
        await cleanupOwnedCover(old, nodeID: nodeID)
        // Mirror `persistMediaFiles`: the temp file is ours to clean up
        // once the save succeeded.
        try? FileManager.default.removeItem(at: sourceURL)
    }

    /// hero-empty-picker (H1, revised) — deletes a previously-set hero
    /// file from disk **only when we own it**. Ownership is established
    /// by the `cover-` itemID prefix written by `setCoverImageFromTempFile`.
    ///
    /// **Safety invariant:** gallery `GalleryItem` files use bare UUIDs
    /// (see `addMediaItems` at the `"items/\(itemID).\(ext)"` composition
    /// — `itemID = UUID().uuidString`, no prefix). The `cover-` prefix
    /// check therefore guarantees we will never delete a user's gallery
    /// photo here, even if it happens to currently be the hero (the
    /// node-image hero path is a direct reference, so its `relativePath`
    /// does NOT carry the prefix and this helper no-ops).
    ///
    /// Filename parsing: `items/<itemID>.<ext>` → split the last path
    /// component on the final `.`. If anything looks malformed, bail
    /// rather than guessing.
    private func cleanupOwnedCover(_ relativePath: String?, nodeID: String) async {
        guard let relativePath else { return }
        let filename = (relativePath as NSString).lastPathComponent
        guard filename.hasPrefix("cover-") else { return }
        guard let dotIdx = filename.lastIndex(of: ".") else { return }
        let itemID = String(filename[..<dotIdx])
        let ext = String(filename[filename.index(after: dotIdx)...])
        guard !itemID.isEmpty, !ext.isEmpty else { return }
        do {
            _ = try await service.deleteItemFile(
                nodeID: nodeID,
                itemID: itemID,
                fileExtension: ext
            )
        } catch {
            print("[CorpusStore] cleanupOwnedCover: delete failed for \(filename): \(error)")
        }
    }

    // MARK: - Entry creation (Stage 3.1a commit (c))

    /// Appends an empty `.text` entry to a node and flags it for autofocus
    /// so the `TextEntryBody` can raise the keyboard on first render. This
    /// is the inline-append path the in-node "+" → Text button uses; the
    /// `TextCaptureSheet` modal stays for canvas-level / QuikCapture entry
    /// where there's no card to land in. Returns the new item's ID so the
    /// caller can scroll-to or otherwise reference it if needed.
    @discardableResult
    func appendEmptyTextItem(nodeID: String) async -> String {
        let now = Date()
        let item = NodeItem(
            id: UUID().uuidString,
            type: .text,
            createdAt: now,
            content: "",
            displayName: nil,
            isExpanded: true,
            updatedAt: now
        )
        pendingAutoFocusItemID = item.id
        await appendItemToNode(nodeID: nodeID, item: item)
        return item.id
    }

    /// Stage 4.8 — atomic singleton Rating entry. Created with
    /// `value: 0` so the resting row renders five empty stars; the
    /// user commits a value via the edit sheet, which routes through
    /// `setRatingValue`. Singleton-enforced here as a belt-and-braces
    /// guard alongside the capture-menu gate (the "+" → More… → Rating
    /// item is disabled when one already exists). The store-side check
    /// catches the race where the menu was opened on stale node state.
    ///
    /// Atomic types live at the front of `node.items` as a presentation
    /// invariant (the pinned Attributes section is the suffix-free
    /// prefix; the payload list and fold operate over the suffix). The
    /// insert at position 0 maintains that invariant, and `foldIndex`
    /// bumps by one so the raw boundary still points at the same
    /// payload entry — atomic insertion has no semantic effect on the
    /// fold; the user's existing card-vs-deep split is preserved.
    func appendRatingItem(nodeID: String) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard !nodes[nodeIdx].items.contains(where: { $0.type == .rating }) else { return }
        let now = Date()
        let item = NodeItem(
            id: UUID().uuidString,
            type: .rating,
            createdAt: now,
            displayName: nil,
            isExpanded: false,
            updatedAt: now,
            rating: Rating(value: 0)
        )
        var updated = nodes[nodeIdx]
        updated.items.insert(item, at: 0)
        // fold-auto-default — bump only an AUTHORED fold; AUTO stays nil.
        updated.foldIndex = updated.foldIndex.map { min(updated.items.count, $0 + 1) }
        updated.updatedAt = now
        await updateNode(updated)
    }

    /// Stage 4.8 — enforces the atomic-prefix invariant on a node:
    /// every item with `type.isAtomic` ends up at the front of
    /// `node.items` (preserving relative order within each group), and
    /// `foldIndex` is rewritten so the same set of payload entries
    /// remains above the fold. Called on load so nodes saved before
    /// the split (or saved by older clients in a future-sync world)
    /// migrate quietly into the new layout. No-op when the node is
    /// already normalized.
    ///
    /// Internal (not private) so `FieldValueSelfTest` can assert the invariant
    /// holds for the Stage 5.1 `.field` atomic; the function is generic over
    /// `type.isAtomic`, so it absorbed `.field` with no change.
    static func normalizeAtomicsToFront(_ node: inout Node) {
        let alreadyOrdered: Bool = {
            var seenPayload = false
            for item in node.items {
                if item.type.isAtomic {
                    if seenPayload { return false }
                } else {
                    seenPayload = true
                }
            }
            return true
        }()
        let atomicCount = node.items.lazy.filter { $0.type.isAtomic }.count

        if alreadyOrdered {
            // Already partitioned correctly; clamp an AUTHORED fold so it never
            // sits inside the atomic prefix (atomics are always card-visible).
            // AUTO (nil) is left alone — fold-auto-default.
            if let f = node.foldIndex {
                node.foldIndex = max(atomicCount, min(node.items.count, f))
            }
            return
        }

        // Map raw → new: atomics first, payload after, each group in original
        // order. Then translate an AUTHORED `foldIndex` by counting how many
        // payload items were originally above the fold; AUTO (nil) stays nil.
        let aboveFoldPayload = node.foldIndex.map {
            node.items.prefix($0).filter { !$0.type.isAtomic }.count
        }
        let atomics = node.items.filter { $0.type.isAtomic }
        let payload = node.items.filter { !$0.type.isAtomic }
        node.items = atomics + payload
        node.foldIndex = aboveFoldPayload.map { atomics.count + $0 }
    }

    /// Stage 4.8 — updates the value of a `.rating` entry in place,
    /// preserving `scale` so future scale variants survive value
    /// changes. Clamped to `[0, scale]` so the invariant is enforced
    /// at the single point of mutation. No-op if the node/item is
    /// missing, not a rating, or the value is unchanged. Bumps both
    /// the entry's and the node's `updatedAt`.
    func setRatingValue(itemID: String, nodeID: String, value: Int) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .rating,
              var rating = updated.items[itemIdx].rating else { return }
        let clamped = max(0, min(rating.scale, value))
        guard rating.value != clamped else { return }
        rating.value = clamped
        let now = Date()
        updated.items[itemIdx].rating = rating
        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)
    }

    /// Appends a `.link` entry to a node. URL is stored verbatim; title,
    /// preview, and `displayName` are all left nil for AT19.3c web-
    /// clipping / the Stage 4.5 `defaultDisplayName` fallback ("Link")
    /// to populate. Prior to 2026-05-20 this set `displayName = host`
    /// (e.g. `"example.com"`), which prevented Stage 4.5's
    /// `isAutoGeneratedLinkName` matcher from ever firing on entries
    /// created via the in-detail-view "+" → Link affordance. Leaving
    /// it nil restores parity with `QuikCaptureView.createLinkNode`
    /// (which also leaves displayName nil) and lets the upward
    /// auto-rename in `appendLinkItem(toEntryID:nodeID:url:)` recognize
    /// these entries as auto-named on the 1→2 crossing. No-op on
    /// empty/whitespace input.
    func appendLinkItem(nodeID: String, urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = NodeItem(
            id: UUID().uuidString,
            type: .link,
            createdAt: Date(),
            url: trimmed,
            isExpanded: true,
            updatedAt: Date()
        )
        await appendItemToNode(nodeID: nodeID, item: item)
    }

    /// Stage 4.6 commit 3 — creates a new `.document` entry with N≥1
    /// items in a single capture. Parallel to `addLinkItems` for the
    /// link gallery. Each picked file is copied into the corpus's
    /// `nodes/<id>/items/` directory via `saveItemFile`; the per-item
    /// `DocumentItem` records get `capturedAt = now` and nil
    /// extraction-derived fields. The renderer's `.task` backfill
    /// (`DocumentEntryBody.extractIfNeeded` for single-doc entries,
    /// `DocumentGalleryTile.extractIfNeeded` for gallery entries) fires
    /// `DocumentExtractionService` on first appear and routes the result
    /// back via `applyDocumentExtraction`. Single source of truth for
    /// "when extraction runs" — covers new captures and migrated
    /// entries (via `ensureEntrySchema`'s kickoff) without a separate
    /// extraction trigger here.
    ///
    /// `displayName` resolution mirrors `addLinkItems`: nil for
    /// single-doc entries (the "Document" type default wins on read;
    /// `DocumentEntryBody` separately surfaces the filename inside the
    /// body), "Documents" / "Documents N" for N≥2 to give multi-doc
    /// entries a recognizable sibling-aware name. Prior to 2026-05-21
    /// (Stage 4.6 C3) this set `displayName = originalFilename`, which
    /// prevented `isAutoGeneratedDocumentName` from recognizing the
    /// 1→2 transition (the rename in `appendDocumentItems` couldn't
    /// fire). Leaving nil matches the link-side parity fix from
    /// 2026-05-20.
    ///
    /// First-transition `documentViewMode` default (≤3 carousel, ≥4
    /// grid) writes here only when the entry is born with ≥2 items;
    /// single-doc entries leave it nil so a later first-transition via
    /// `appendDocumentItems` picks the default at that moment, matching
    /// `addMediaItems` / `addLinkItems`.
    ///
    /// Returns the new `NodeItem` on success or nil if every file
    /// failed to copy. Individual file save failures are logged and
    /// skipped — a 5-file pick where 1 file is unreadable still creates
    /// an entry with the 4 that succeeded.
    @discardableResult
    func addDocumentEntry(nodeID: String, sourceURLs: [URL]) async -> NodeItem? {
        guard !sourceURLs.isEmpty else { return nil }
        let now = Date()
        let parentItemID = UUID().uuidString
        var documentItems: [DocumentItem] = []
        documentItems.reserveCapacity(sourceURLs.count)

        for (idx, sourceURL) in sourceURLs.enumerated() {
            let needsScope = sourceURL.startAccessingSecurityScopedResource()
            defer { if needsScope { sourceURL.stopAccessingSecurityScopedResource() } }

            let itemID = idx == 0 ? parentItemID : UUID().uuidString
            let ext = sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension.lowercased()
            let originalFilename = sourceURL.lastPathComponent
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: itemID,
                    sourceURL: sourceURL,
                    fileExtension: ext
                )
            } catch {
                print("[CorpusStore] addDocumentEntry: file save error for \(originalFilename): \(error)")
                continue
            }
            documentItems.append(
                DocumentItem(
                    id: itemID,
                    filePath: "items/\(itemID).\(ext)",
                    fileName: DocumentNaming.storedName(originalFilename),   // live-13 (4): never a temp/UUID name
                    fileType: ext,
                    documentTitle: nil,
                    extractedText: nil,
                    thumbnailFile: nil,
                    pageCount: nil,
                    wordCount: nil,
                    capturedAt: now
                )
            )
        }

        guard let firstItem = documentItems.first else { return nil }

        let initialViewMode: DocumentViewMode? = documentItems.count >= 2
            ? (documentItems.count <= 3 ? .carousel : .grid)
            : nil

        // displayName: nil for single-doc (type default "Document" wins),
        // "Documents" / "Documents N" sibling-aware for N≥2.
        let initialDisplayName: String?
        if documentItems.count >= 2,
           let existingNode = nodes.first(where: { $0.id == nodeID }) {
            initialDisplayName = nextDocumentsName(in: existingNode, excludingItemID: parentItemID)
        } else {
            initialDisplayName = nil
        }

        // `file` (legacy) is set to the first DocumentItem's filePath as a
        // diagnostic breadcrumb. The renderer reads `documentItems[0]`
        // now, but keeping `file` populated parallels how the v3→v4
        // migration leaves it pointing at the same path.
        var entry = NodeItem(
            id: parentItemID,
            type: .document,
            createdAt: now,
            file: firstItem.filePath,
            displayName: initialDisplayName,
            isExpanded: true,
            updatedAt: now,
            documentItems: documentItems
        )
        entry.documentViewMode = initialViewMode

        await appendItemToNode(nodeID: nodeID, item: entry)
        return entry
    }

    /// Stage 4.6 commit 3 — appends N≥1 `DocumentItem`s to an existing
    /// `.document` entry. Called from the chrome "+" inside
    /// `DocumentGalleryBody` (within-entry append), and from the
    /// capture-time modal's "Append" branch in `NodeDetailView` when
    /// targeting the most-recently-updated `.document` entry. Parallel
    /// to `appendLinkItem(toEntryID:nodeID:url:)` for links.
    ///
    /// Auto-rename to "Documents" / "Documents N" fires once on the
    /// 1→2 crossing (`existing.count < 2 && combined.count >= 2`) when
    /// `displayName` matches `isAutoGeneratedDocumentName`. Downward
    /// stickiness (gallery → single via per-tile delete in C4) will be
    /// preserved by leaving displayName untouched on remove, same as
    /// the link side.
    ///
    /// First-transition `documentViewMode` default (≤3 carousel, ≥4
    /// grid) writes when the entry crosses into multi-doc; subsequent
    /// appends preserve the existing choice so the user's toggle is
    /// the only thing that changes it.
    ///
    /// Each appended `DocumentItem` starts with nil extraction fields.
    /// The renderer (`DocumentGalleryTile`) fires
    /// `DocumentExtractionService` on first appear via its `.task` —
    /// same staleness-gated pattern as `DocumentEntryBody`. Files that
    /// fail to copy are logged and skipped; the append still proceeds
    /// for the successful ones.
    @discardableResult
    func appendDocumentItems(
        toEntryID entryID: String,
        nodeID: String,
        sourceURLs: [URL]
    ) async -> [DocumentItem] {
        guard !sourceURLs.isEmpty,
              let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return [] }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              updated.items[itemIdx].type == .document else { return [] }

        let now = Date()
        let existing = updated.items[itemIdx].documentItems ?? []
        var appended: [DocumentItem] = []
        appended.reserveCapacity(sourceURLs.count)

        for sourceURL in sourceURLs {
            let needsScope = sourceURL.startAccessingSecurityScopedResource()
            defer { if needsScope { sourceURL.stopAccessingSecurityScopedResource() } }

            let docItemID = UUID().uuidString
            let ext = sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension.lowercased()
            let originalFilename = sourceURL.lastPathComponent
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: docItemID,
                    sourceURL: sourceURL,
                    fileExtension: ext
                )
            } catch {
                print("[CorpusStore] appendDocumentItems: file save error for \(originalFilename): \(error)")
                continue
            }
            appended.append(
                DocumentItem(
                    id: docItemID,
                    filePath: "items/\(docItemID).\(ext)",
                    fileName: DocumentNaming.storedName(originalFilename),   // live-13 (4): never a temp/UUID name
                    fileType: ext,
                    documentTitle: nil,
                    extractedText: nil,
                    thumbnailFile: nil,
                    pageCount: nil,
                    wordCount: nil,
                    capturedAt: now
                )
            )
        }

        guard !appended.isEmpty else { return [] }

        let combined = existing + appended
        updated.items[itemIdx].documentItems = combined

        if updated.items[itemIdx].documentViewMode == nil && combined.count >= 2 {
            updated.items[itemIdx].documentViewMode = combined.count <= 3 ? .carousel : .grid
        }

        let crossingToMulti = existing.count < 2 && combined.count >= 2
        if crossingToMulti,
           isAutoGeneratedDocumentName(updated.items[itemIdx].displayName) {
            updated.items[itemIdx].displayName = nextDocumentsName(in: updated, excludingItemID: entryID)
        }

        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)
        return appended
    }

    /// Stage 4.6 commit 2 — writeback for a `DocumentExtractionService`
    /// pass. Mirrors `applyOGFetchToLinkItem`: moves the thumbnail temp
    /// file (when present) into the corpus's `items/` directory as a
    /// `.thumb.<ext>` sidecar via the existing `saveItemFile` path, then
    /// updates the target `DocumentItem` in place with the extraction-
    /// derived fields and bumps `updatedAt`.
    ///
    /// `extraction == nil` is the "extraction service couldn't produce
    /// anything" path (timeout, unsupported format, malformed file). We
    /// still write back the attempt time so the entry-side `.task` gate
    /// stops re-firing on every render — otherwise a broken PDF would burn
    /// a 10s timeout every time the user opens the node. Same invariant as
    /// `applyOGFetch` stamping `ogFetchedAt` even on nil metadata.
    ///
    /// ★ live-20 (2) — a pass NEVER wipes: a failed one changes nothing but the attempt time, and a partial one keeps
    /// every field it didn't produce. This is also the WEEKLY re-extraction's write-back, and a file unreadable for the
    /// moment used to nil the title, text, thumbnail and page count until the next week's pass.
    ///
    /// Silently bails on missing node/entry/documentItem so a node
    /// deleted mid-extraction doesn't crash.
    func applyDocumentExtraction(
        nodeID: String,
        entryID: String,
        documentItemID: String,
        extraction: DocumentExtraction?
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var docItems = updated.items[itemIdx].documentItems,
              let docIdx = docItems.firstIndex(where: { $0.id == documentItemID }) else { return }

        var thumbnailRelativePath: String? = nil
        if let extraction,
           let tempURL = extraction.thumbnailTempURL,
           let ext = extraction.thumbnailExtension {
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: documentItemID,
                    sourceURL: tempURL,
                    fileExtension: "thumb.\(ext)"
                )
                thumbnailRelativePath = "items/\(documentItemID).thumb.\(ext)"
                try? FileManager.default.removeItem(at: tempURL)
            } catch {
                print("[CorpusStore] applyDocumentExtraction: thumb sidecar save failed for \(documentItemID): \(error)")
                // Continue — still record textual fields even if thumb couldn't land.
            }
        }

        var docItem = docItems[docIdx]
        docItem.documentTitle = extraction?.documentTitle ?? docItem.documentTitle
        docItem.extractedText = extraction?.extractedText ?? docItem.extractedText
        docItem.thumbnailFile = thumbnailRelativePath ?? docItem.thumbnailFile
        docItem.pageCount = extraction?.pageCount ?? docItem.pageCount
        docItem.wordCount = extraction?.wordCount ?? docItem.wordCount
        // Stage 4.6 commit 2 fix — stamp the staleness marker on every
        // completion, success and failure alike. The gate in
        // `DocumentEntryBody.extractIfNeeded` and the migration-driven
        // kickoff in `ensureEntrySchema` both consult this to decide
        // whether to re-attempt. Display title fallback now lives
        // entirely in the renderer (`documentTitle ?? fileName`) —
        // applyDocumentExtraction no longer abuses documentTitle as a
        // "we tried" marker.
        docItem.extractionAttemptedAt = Date()
        docItems[docIdx] = docItem
        updated.items[itemIdx].documentItems = docItems
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated, origin: .background)
    }

    /// live-15 (1) — extracts every document in the entry that has never been attempted, through the same service and
    /// write-back the document's screen uses (`DocumentEntryBody.extractIfNeeded`). Naming awaits this so a document is
    /// named from its text, whichever path imported it (Files, Paste Pad, the share sheet) and whether or not its
    /// screen has appeared yet. A shared document only becomes a `DocumentItem` when the entry is migrated (until now:
    /// when it was first opened), so migrate first; the migration's own fire-and-forget kickoff may extract the same
    /// file in parallel — same result, written twice.
    func extractPendingDocuments(nodeID: String) async {
        await ensureEntrySchema(forNodeID: nodeID)
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        for item in node.items where item.type == .document {
            for doc in item.documentItems ?? [] where doc.extractionAttemptedAt == nil {
                let type = doc.fileType.lowercased()
                guard DocumentExtractionService.supportedExtensions.contains(type),
                      let url = await documentFileURL(for: doc, nodeID: nodeID) else { continue }
                let extraction = await DocumentExtractionService().extract(fileURL: url, fileType: type)
                await applyDocumentExtraction(nodeID: nodeID, entryID: item.id, documentItemID: doc.id, extraction: extraction)
                print("[AI] extracted \(type) before naming for \(nodeID): \(extraction?.extractedText?.count ?? 0) chars")
            }
        }
    }

    /// Stage 4.6 — resolves the on-disk URL for a `DocumentItem`'s
    /// captured file. Parallel to `ogImageFileURL` for link OG images.
    /// Used by `DocumentEntryBody`'s `.task` extraction backfill and by
    /// later commits' Quick Look surface.
    func documentFileURL(for documentItem: DocumentItem, nodeID: String) async -> URL? {
        return await service.resolveItemPath(nodeID: nodeID, relativePath: documentItem.filePath)
    }

    /// Stage 4.6 — resolves the on-disk URL for a `DocumentItem`'s
    /// thumbnail sidecar at `items/<documentItemID>.thumb.<ext>`. Nil
    /// when the format has no thumbnail (TXT/MD/RTF) or extraction
    /// hasn't run / didn't render one (e.g. malformed PDF).
    func documentThumbnailFileURL(for documentItem: DocumentItem, nodeID: String) async -> URL? {
        guard let relativePath = documentItem.thumbnailFile else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: relativePath)
    }

    func appendItemToNodeWithAudio(nodeID: String, item: NodeItem, audioURL: URL, audioItemID: String) async {
        do {
            try await service.saveItemFile(
                nodeID: nodeID,
                itemID: audioItemID,
                sourceURL: audioURL,
                fileExtension: "m4a"
            )
        } catch {
            print("[CorpusStore] Audio file save error: \(error)")
        }
        await appendItemToNode(nodeID: nodeID, item: item)
    }

    /// Stage 4.2 commit 2 — normalized payload for a single picked / captured
    /// media file en route to a `.imageVideo` entry. Lives in CorpusStore (not
    /// in PhotosUI types) so the store stays decoupled from the picker: the
    /// view layer extracts every PHPickerResult into one of these before the
    /// store sees it. `sourceURL` is a temp file the store consumes and
    /// removes; the caller does not need to clean it up.
    struct PendingMediaItem {
        let itemID: String
        let mediaType: GalleryItem.MediaType
        let sourceURL: URL
        let fileExtension: String
        /// live-18 (0b) — the source's own name for it, when it has a real one (→ `GalleryItem.originalName`).
        var originalName: String? = nil
    }

    /// Creates a new `.imageVideo` node — or appends a `.imageVideo` entry to
    /// an existing node — from a batch of picked / captured media files. The
    /// batch becomes one entry with `mediaItems.count == media.count`, so a
    /// multi-select pick yields one gallery entry, not N separate entries.
    ///
    /// Legacy `file` on the parent `NodeItem` is populated from `media[0]` as
    /// a transitional breadcrumb (introduced in commit 2 when the dispatch
    /// still routed through `ImageEntryBody` / `VideoEntryBody`). Commit 3's
    /// `SingleMediaBody` reads off `mediaItems` directly via
    /// `resolveGalleryItemURL`, with the parent `file` retained as a
    /// resolution fallback. Commit 8 cleanup can drop the legacy write once
    /// the fallback path has no live consumers.
    func addMediaItems(
        toNodeID targetNodeID: String?,
        mediaItems media: [PendingMediaItem],
        description: String,
        position: CGPoint,
        targetCollectionID: String? = nil
    ) async {
        guard !media.isEmpty else { return }

        // TODO(commit 3 → commit 4): items[1...N] persist to disk and to
        // `mediaItems` but are NOT visibly rendered until commit 4 introduces
        // `GalleryBody`. Until then, commit 3's `SingleMediaBody` renders the
        // first gallery item only; the rest are recoverable (data is intact)
        // but invisible.
        let now = Date()
        let parentItemID = UUID().uuidString
        let gallery: [GalleryItem] = media.map { m in
            GalleryItem(
                id: m.itemID,
                mediaType: m.mediaType,
                file: "items/\(m.itemID).\(m.fileExtension)",
                aspectRatio: nil,
                capturedAt: now,
                originalName: m.originalName
            )
        }

        // Legacy breadcrumb fields — see method doc. `description` only carries
        // semantic weight for the N=1 image path (the AI description that
        // becomes the node title); for everything else it's empty.
        let isSingleImage = media.count == 1 && media[0].mediaType == .image

        // Commit 4 — first-transition default for view mode. Set ONCE at the
        // moment the entry first has ≥2 items; thereafter `setEntryViewMode`
        // is the only writer. Single-item creations leave viewMode nil so
        // a later "+" → 2 items transition (in `appendMediaItems`) gets a
        // first-time default applied at THAT moment, not now.
        // 3-mode restore (T's rule): ≤3 → strip, ≥4 → HORIZONTAL bento. Vertical
        // bento is OPT-IN only — never auto-selected — so it is not written here.
        let initialViewMode: GalleryViewMode? = media.count >= 2
            ? (media.count <= 3 ? .carousel : .horizontalBento)
            : nil

        // Stage 4.2 commit 8 — upward auto-rename at the creation moment.
        // Multi-item entries get a "Gallery" / "Gallery N" display name set
        // up front; single-item entries leave displayName nil so the
        // migration-style default ("Image" / "Video" / "Image/Video") still
        // wins via `NodeItemType.defaultDisplayName` on read. The
        // single-item nil path matches the pre-4.2 commit behavior — only
        // the multi-item arm is new in this commit.
        //
        // Per-node uniqueness: scan the target node for existing "Gallery N"
        // entries and pick max+1. The new-node path (no `targetNodeID`)
        // always starts at "Gallery" since the entry is alone in its node.
        let entryDisplayName: String?
        if media.count >= 2 {
            if let nodeID = targetNodeID,
               let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) {
                entryDisplayName = nextGalleryName(in: nodes[nodeIdx], excludingItemID: parentItemID)
            } else {
                entryDisplayName = "Gallery"
            }
        } else {
            entryDisplayName = nil
        }

        let entry = NodeItem(
            id: parentItemID,
            type: .imageVideo,
            createdAt: now,
            file: gallery.first?.file,
            description: (isSingleImage && !description.isEmpty) ? description : nil,
            displayName: entryDisplayName,
            mediaItems: gallery,
            viewMode: initialViewMode
        )

        let affectedNodeID: String
        if let nodeID = targetNodeID, nodes.contains(where: { $0.id == nodeID }) {
            await persistMediaFiles(media, nodeID: nodeID)
            await appendItemToNode(nodeID: nodeID, item: entry)
            affectedNodeID = nodeID
        } else {
            let title = defaultMediaTitle(for: media, description: description)
            let stamp = NodeCollection.captureStamp(forCollectionID: targetCollectionID)
            let node = Node(
                id: UUID().uuidString,
                createdAt: now,
                updatedAt: now,
                title: title,
                summary: "",
                tags: [],
                mood: nil,
                isMeta: false,
                provenance: nil,
                threads: [],
                location: nil,
                items: [entry],
                domain: nil,
                domainConfirmed: false,
                needsAIProcessing: true,
                journalDate: stamp.journalDate,
                collectionIDs: stamp.collectionIDs
            )
            await persistMediaFiles(media, nodeID: node.id)
            await addNode(node, position: position)
            affectedNodeID = node.id
        }

        // Deferred, idempotent OCR enrichment — enqueue, never await, so import
        // stays fast (the byte-copy path is unchanged). Recognized text is
        // written back onto each GalleryItem, which the block-embedding rebuild
        // then indexes → gallery images become searchable.
        enqueueImageOCR(nodeID: affectedNodeID)
        // …and resume the standing reconciler for any stragglers (guarded; a
        // no-op if it's already running).
        startSubstrateReconciler()
    }

    /// Stage 4.2 commit 3 — appends gallery items to an EXISTING `.imageVideo`
    /// entry (the "+" chrome in `SingleMediaBody` / `GalleryBody`). Distinct
    /// from `addMediaItems`, which always creates a new entry. The parent
    /// entry's `mediaItems` array grows in place; sidecar files persist to the
    /// same node directory; the entry's `updatedAt` bumps. Silently bails on
    /// an empty batch or a missing node/entry — no partial writes.
    func appendMediaItems(
        toEntryID entryID: String,
        nodeID: String,
        mediaItems media: [PendingMediaItem]
    ) async {
        guard !media.isEmpty,
              let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              updated.items[itemIdx].type == .imageVideo else { return }

        await persistMediaFiles(media, nodeID: nodeID)

        let now = Date()
        let appended: [GalleryItem] = media.map { m in
            GalleryItem(
                id: m.itemID,
                mediaType: m.mediaType,
                file: "items/\(m.itemID).\(m.fileExtension)",
                aspectRatio: nil,
                capturedAt: now,
                originalName: m.originalName
            )
        }
        let existing = updated.items[itemIdx].mediaItems ?? []
        let combined = existing + appended
        updated.items[itemIdx].mediaItems = combined

        // Commit 4 — apply the first-transition view-mode default ONLY when
        // (a) viewMode was previously unset AND (b) the entry now has ≥2
        // items. Either of those alone is a no-op:
        //   - viewMode already set → user (or an earlier transition) has
        //     chosen; preserve it across incremental adds.
        //   - combined.count still 1 → entry is still single-presentation,
        //     `SingleMediaBody` renders it, viewMode stays nil.
        if updated.items[itemIdx].viewMode == nil && combined.count >= 2 {
            // 3-mode restore: first-time default is strip (≤3) / horizontal bento
            // (≥4). Vertical bento is opt-in only, so never written as a default.
            updated.items[itemIdx].viewMode = combined.count <= 3 ? .carousel : .horizontalBento
        }

        // Stage 4.2 commit 8 — upward auto-rename trigger. Fires once, at
        // the moment the entry crosses single → gallery (existing.count < 2
        // && combined.count >= 2). Two-part gate:
        //   1. Structural transition: must be the 1→≥2 crossing. Subsequent
        //      adds to an already-multi-item entry (e.g. 2→3) skip this
        //      block — the entry already became "Gallery" at the first
        //      transition.
        //   2. Auto-name match: only rename when the current displayName
        //      matches a system-generated default (Image / Image N / Video
        //      / Video N / Image/Video / nil). User-customized names ("Mood
        //      board", "Image of my dog") pass through unchanged. See
        //      `isAutoGeneratedMediaName` for the matcher rationale.
        //
        // Downward transition (gallery → single via delete) is NOT handled
        // here; `deleteGalleryItem` intentionally leaves displayName
        // untouched so a user's customization sticks across N drops. (Brief
        // requirement, commit 7 directive.)
        let crossingToGallery = existing.count < 2 && combined.count >= 2
        if crossingToGallery,
           isAutoGeneratedMediaName(updated.items[itemIdx].displayName) {
            updated.items[itemIdx].displayName = nextGalleryName(in: updated, excludingItemID: entryID)
        }

        updated.items[itemIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)

        // Deferred, idempotent OCR enrichment (see addMediaItems) — enqueue,
        // never await, so the "+" add stays fast.
        enqueueImageOCR(nodeID: nodeID)
        startSubstrateReconciler()   // resume the standing reconciler (guarded)
    }

    /// Stage 4.2 commit 5 — persists the renderer-measured aspect ratio of
    /// a `GalleryItem` to disk so future sessions lay out the carousel /
    /// bento at the correct size without first decoding the full image.
    /// Called by `GalleryBody` once `GalleryItemTile` reports a measurement
    /// via `onMeasuredAspect`. Idempotent: a no-op when the stored value is
    /// already within 0.005 of the measured value (matching the tile's own
    /// reporting threshold).
    ///
    /// The persisted value is the source of truth for bento layout (commit
    /// 6) which sizes every tile up front without loading images — letting
    /// the measurement persist means the second visit to a node is
    /// instant-correct, not flicker-then-correct.
    func setGalleryItemAspectRatio(
        entryID: String,
        nodeID: String,
        galleryItemID: String,
        aspectRatio: Double
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var items = updated.items[itemIdx].mediaItems,
              let galleryIdx = items.firstIndex(where: { $0.id == galleryItemID }) else { return }
        if let existing = items[galleryIdx].aspectRatio, abs(existing - aspectRatio) < 0.005 { return }
        items[galleryIdx].aspectRatio = aspectRatio
        updated.items[itemIdx].mediaItems = items
        // Aspect measurement is a renderer-driven write, not a user edit —
        // intentionally NOT bumping `updatedAt` on the entry/node. Bumping
        // would surface a "5 seconds ago" timestamp on the title row every
        // time a user opens a node, which is the wrong UX signal.
        await updateNode(updated)
    }

    // MARK: - Image OCR enrichment (searchable-image substrate)

    /// In-flight OCR tasks per node, coalesced by cancel+re-arm (mirrors
    /// `cardRefreshTasks` / `enrichmentTasks`).
    private var ocrTasks: [String: Task<Void, Never>] = [:]

    /// Writes machine-derived `ImageAnalysis` onto one gallery item. Like
    /// `setGalleryItemAspectRatio`, this is an enrichment write, NOT a user
    /// edit, so it deliberately does not bump `updatedAt`. Idempotent (no-op
    /// when the stored analysis already matches). The `updateNode` it calls
    /// re-runs the block-embedding rebuild — that is how the OCR text reaches
    /// the search index.
    func setGalleryItemAnalysis(entryID: String, nodeID: String, galleryItemID: String, analysis: ImageAnalysis) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var items = updated.items[itemIdx].mediaItems,
              let galleryIdx = items.firstIndex(where: { $0.id == galleryItemID }) else { return }
        if items[galleryIdx].analysis == analysis { return }
        items[galleryIdx].analysis = analysis
        updated.items[itemIdx].mediaItems = items
        await updateNode(updated, origin: .background)
    }

    /// Writes machine-derived `ImageAnalysis` for a node's DIRECTLY-PICKED hero
    /// image (parallel to `setGalleryItemAnalysis`; an enrichment write, no
    /// `updatedAt` bump). Idempotent. Instant Search's IMAGES section reads this
    /// directly off `heroAnalysis`; it is NOT chunked into the block-embedding
    /// index (that indexes node ITEMS — a hero is node-level, and heroes are
    /// scoped to the literal IMAGES section).
    func setNodeHeroAnalysis(nodeID: String, analysis: ImageAnalysis) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        if updated.heroAnalysis == analysis { return }
        updated.heroAnalysis = analysis
        await updateNode(updated, origin: .background)
    }

    /// Enqueue (never await) deferred OCR enrichment for a node's gallery
    /// images. Called by the media-add paths so import stays fast.
    func enqueueImageOCR(nodeID: String) {
        ocrTasks[nodeID]?.cancel()
        ocrTasks[nodeID] = Task(priority: .utility) { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { self.ocrTasks[nodeID] = nil }
            await self.runImageOCR(nodeID: nodeID)
        }
    }

    /// OCR every image gallery-item in the node that lacks `recognizedText` at
    /// the current `extractorVersion` (idempotent). The cheap parts (gather,
    /// URL resolve, write-back) stay on the main actor; the decode + Vision run
    /// OFF main via `Task.detached`. Serial — tens of ms per image; no
    /// `TaskGroup` until measurement shows it's needed.
    private func runImageOCR(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        // Gallery items.
        struct Job { let entryID: String; let media: GalleryItem }
        var jobs: [Job] = []
        for entry in node.items where entry.type == .imageVideo {
            for media in entry.mediaItems ?? [] where media.mediaType == .image {
                if media.analysis?.recognizedText != nil,
                   media.analysis?.extractorVersion == ImageOCRService.extractorVersion { continue }
                jobs.append(Job(entryID: entry.id, media: media))
            }
        }
        var didAnalyze = false
        for job in jobs {
            if Task.isCancelled { return }
            guard let url = await resolveGalleryItemURL(job.media, nodeID: nodeID) else { continue }
            // Brief BK — one decode, OCR text + Vision labels together.
            let (text, labels) = await Task.detached(priority: .utility) {
                ImageOCRService.analyze(fileURL: url)
            }.value
            await setGalleryItemAnalysis(
                entryID: job.entryID,
                nodeID: nodeID,
                galleryItemID: job.media.id,
                analysis: ImageAnalysis(
                    recognizedText: text,
                    classificationLabels: labels.isEmpty ? nil : labels,
                    extractedAt: Date(),
                    extractorVersion: ImageOCRService.extractorVersion
                )
            )
            didAnalyze = true
        }
        // Directly-picked hero (no gallery entry) — SAME OCR path, SAME version
        // gate. `directlyPickedHeroPath != nil` is the dedupe gate: a gallery-
        // derived hero is already OCR'd via its GalleryItem, so it's skipped here.
        if !Task.isCancelled, node.directlyPickedHeroPath != nil {
            let a = node.heroAnalysis
            if a?.recognizedText == nil || a?.extractorVersion != ImageOCRService.extractorVersion,
               let url = await coverImageURL(for: node) {
                let (text, labels) = await Task.detached(priority: .utility) {
                    ImageOCRService.analyze(fileURL: url)
                }.value
                await setNodeHeroAnalysis(
                    nodeID: nodeID,
                    analysis: ImageAnalysis(
                        recognizedText: text,
                        classificationLabels: labels.isEmpty ? nil : labels,
                        extractedAt: Date(),
                        extractorVersion: ImageOCRService.extractorVersion
                    )
                )
                didAnalyze = true
            }
        }
        // Brief BK — the OCR text + labels are now stored, so (re-)name the photo: from its
        // readable text via the normal gate, or a plain dated title if there's none. Gated on
        // `didAnalyze` so an already-analyzed node is never retroactively renamed on the
        // launch sweep (only a freshly-analyzed capture is named).
        if didAnalyze { await nameAnalyzedPhotoNode(nodeID: nodeID) }
    }

    /// Brief BK — name a photo node after its images were analyzed. A photo WITH readable
    /// text (OCR) or authored text names from that via the normal gate; a photo with NO
    /// readable text gets a plain DATED title ("Photo · Sep 27" / "Photos · …" for multi-image)
    /// and NO summary — its Vision labels never become the title, they only make it findable
    /// (the substrate still runs). A `.user` title is never touched; a real (non-placeholder)
    /// title is left as-is.
    private func nameAnalyzedPhotoNode(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }), node.titleSource != .user else { return }
        let imageEntries = node.items.filter { $0.type == .imageVideo }
        guard !imageEntries.isEmpty else { return }
        let hasOCRText = node.items.contains { item in
            (item.mediaItems ?? []).contains { !($0.analysis?.recognizedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        let hasAuthored = node.items.contains { $0.type == .text && !($0.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if hasOCRText || hasAuthored {
            // Names from its text via the normal gate (labels ride in the derived content,
            // capped below authored, so the text drives the title).
            await enrichIfNeeded(nodeID: nodeID, at: .committed)
            return
        }
        // No readable text — a plain dated title, only over a blank/generic placeholder.
        let placeholders: Set<String> = ["", "Photo", "Photos", "Image", "Video"]
        let current = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if placeholders.contains(current) {
            let imageCount = imageEntries.reduce(0) { $0 + (($1.mediaItems ?? []).filter { $0.mediaType == .image }.count) }
            let word = imageCount > 1 ? "Photos" : "Photo"
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            let dated = "\(word) · \(formatter.string(from: node.createdAt))"
            await mutateNode(id: nodeID, origin: .background) { n in
                n.title = dated
                n.titleSource = .model   // a user edit flips it .user; never a summary
                n.updatedAt = Date()
            }
            print("[Enrich] PHOTO dated-title node=\(nodeID) → \(dated)")
        }
        // Run the substrate (no authorship) so the labels are embedded + findable, without
        // ever naming the photo from them.
        _ = await processNodeWithAI(nodeID: nodeID, needsAuthorship: false, needsSubstrate: true, posture: .captureDone)
    }

    // MARK: - Substrate reconciler (image analysis)

    /// True while the reconciler has un-analyzed images to work through. Drives
    /// the ambient search-field signal — PRESENCE/ABSENCE (not a count): the
    /// signal says "still finding things", never "please wait" (search works
    /// throughout). Self-clears when caught up.
    var isReconcilingSubstrate = false

    private var reconcileTask: Task<Void, Never>?

    /// Pacing between nodes. Each item's analysis write triggers a whole-node
    /// JSON save + a (debounced) block-embedding rebuild, so a naive tight loop
    /// over the whole corpus would STORM the embedding queue and iCloud. ~200 ms
    /// between nodes bounds the churn to ~5 nodes/sec: T's first ~201-node run
    /// spreads over ~40-60 s in the background; steady state (a few new photos)
    /// finishes in ~1 s. Same code path — volume is just the input.
    private static let reconcilePacingNanoseconds: UInt64 = 200_000_000

    /// Standing enrichment reconciler — NOT a backfill/migration and NOT gated by
    /// any "has run" flag. Finds gallery images lacking analysis at the current
    /// `extractorVersion` and works through them, THROTTLED + RESUMABLE + off the
    /// main actor at background QoS so it never competes with typing/scroll/search.
    /// Idempotent (the extractorVersion check), so re-running is always safe; the
    /// corpus is simply its input each pass — 201 nodes on the first run, three
    /// photos on the tenth, one code path. No-op if already running; self-hides
    /// when caught up. Runs on launch (after load) and after imports.
    func startSubstrateReconciler() {
        guard reconcileTask == nil else { return }
        reconcileTask = Task.detached(priority: .background) { [weak self] in
            await self?.reconcileLoop()
        }
    }

    private func reconcileLoop() async {
        // Let launch settle first (mirrors armCatalogBackfill) so a cold start's
        // first scroll/search is never contended.
        try? await Task.sleep(for: .seconds(5))
        // Snapshot the pending set ONCE per pass: a node that can't complete this
        // pass (e.g. an iCloud original not yet downloaded → resolveGalleryItemURL
        // returns nil) is NOT re-picked in a tight spin — it simply remains
        // un-analyzed and is caught by the next pass (next launch / import), when
        // it may have downloaded. runImageOCR is idempotent, so any node already
        // done between snapshot and processing is a no-op.
        let pending = await nodesNeedingImageAnalysis()
        guard !pending.isEmpty else {
            await MainActor.run { self.reconcileTask = nil }
            return
        }
        await MainActor.run { self.isReconcilingSubstrate = true }
        for nodeID in pending {
            if Task.isCancelled { break }
            await runImageOCR(nodeID: nodeID)   // reuse the ONE OCR path
            try? await Task.sleep(nanoseconds: Self.reconcilePacingNanoseconds)
        }
        await MainActor.run {
            self.isReconcilingSubstrate = false
            self.reconcileTask = nil
        }
    }

    /// Node IDs with at least one image gallery-item lacking analysis at the
    /// current `extractorVersion`. O(nodes) read on the main actor; cheap.
    private func nodesNeedingImageAnalysis() -> [String] {
        nodes.filter { node in
            let galleryNeeds = node.items.contains { item in
                item.type == .imageVideo && (item.mediaItems ?? []).contains { media in
                    media.mediaType == .image
                        && (media.analysis?.recognizedText == nil
                            || media.analysis?.extractorVersion != ImageOCRService.extractorVersion)
                }
            }
            let heroNeeds = node.directlyPickedHeroPath != nil
                && (node.heroAnalysis?.recognizedText == nil
                    || node.heroAnalysis?.extractorVersion != ImageOCRService.extractorVersion)
            return galleryNeeds || heroNeeds
        }.map { $0.id }
    }

    /// #6 (launch list) — sets (or clears) the user caption on one gallery
    /// media item. Unlike `setGalleryItemAspectRatio` (a renderer-driven write
    /// that deliberately does NOT bump timestamps), this IS a user edit → bumps
    /// `updatedAt` on the entry and node. Whitespace-only / empty input clears
    /// the caption back to `nil` so an empty string never persists. No-op when
    /// the normalized value already matches.
    func setGalleryItemCaption(
        entryID: String,
        nodeID: String,
        galleryItemID: String,
        caption: String
    ) async {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let newValue: String? = trimmed.isEmpty ? nil : trimmed
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var items = updated.items[itemIdx].mediaItems,
              let galleryIdx = items.firstIndex(where: { $0.id == galleryItemID }),
              items[galleryIdx].caption != newValue else { return }
        items[galleryIdx].caption = newValue
        updated.items[itemIdx].mediaItems = items
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.2 commit 4 — user-driven view-mode toggle for a `.imageVideo`
    /// entry's gallery presentation. Single-item entries don't render through
    /// `GalleryBody`, so the toggle is unreachable for them; this method is
    /// permissive and writes whatever the caller asks regardless of count
    /// (keeps the persistence layer dumb — `GalleryBody` is the gatekeeper).
    /// Silently bails on missing node/entry, like the other entry mutators.
    func setEntryViewMode(itemID: String, nodeID: String, viewMode: GalleryViewMode) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == itemID }),
              updated.items[itemIdx].type == .imageVideo,
              updated.items[itemIdx].viewMode != viewMode else { return }
        updated.items[itemIdx].viewMode = viewMode
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// Stage 4.2 commit 7 — per-item delete inside an `.imageVideo` entry's
    /// gallery. Removes the sidecar file from disk, drops the GalleryItem
    /// from `mediaItems`, and bumps `updatedAt` (this IS a user-driven
    /// edit, unlike `setGalleryItemAspectRatio`).
    ///
    /// Failure modes mirror `deleteEntry`:
    ///   • Missing file → log inconsistency, drop the GalleryItem anyway
    ///     (handles already-orphaned or never-persisted cases)
    ///   • Filesystem throw (permissions, disk full, root unavailable) →
    ///     abort so the user can retry; the GalleryItem stays
    ///
    /// **Display-name stickiness (Stage 4.2 brief, commit 7 directive).**
    /// We intentionally do NOT touch `item.displayName` on count drop. The
    /// brief locks this: upward single → gallery auto-renames a default
    /// "Image"/"Video" to "Gallery" (commit 8 owns that rule); downward
    /// gallery → single keeps whatever name is currently set. The
    /// downward stickiness is preserved by inaction here — commit 7's job
    /// is to not interfere with the name, not to enforce it.
    ///
    /// Edge case: last item deleted (count → 0). Leaves `mediaItems: []`.
    /// `EntryCard`'s dispatch routes that state to `EmptyMediaPlaceholder`,
    /// same as the malformed-legacy T14 path. The gallery viewer never
    /// reaches that state in a single session (one delete per viewer
    /// lifetime — see `GalleryBody`'s deferred-delete pattern), so the
    /// 0-count path is only reachable via repeated open/delete cycles.
    func deleteGalleryItem(
        entryID: String,
        nodeID: String,
        galleryItemID: String
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              var items = updated.items[itemIdx].mediaItems,
              let galleryIdx = items.firstIndex(where: { $0.id == galleryItemID }) else { return }

        let gallery = items[galleryIdx]
        let ext = (gallery.file as NSString).pathExtension
        if !ext.isEmpty {
            do {
                let removed = try await service.deleteItemFile(
                    nodeID: nodeID,
                    itemID: gallery.id,
                    fileExtension: ext
                )
                if !removed {
                    print("[CorpusStore] deleteGalleryItem: file missing for \(gallery.id) (\(gallery.file)) — removing GalleryItem anyway")
                }
            } catch {
                print("[CorpusStore] deleteGalleryItem: file removal failed for \(gallery.id) (\(gallery.file)): \(error) — aborting GalleryItem removal")
                return
            }
        }

        items.remove(at: galleryIdx)
        updated.items[itemIdx].mediaItems = items
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    /// #4 (launch list) — reorders a gallery entry's `mediaItems` to match
    /// `orderedIDs`. The gallery renders as a horizontal carousel / 2-D bento
    /// (neither a `List`), so SwiftUI's inline `.onMove` can't drive it; the
    /// reorder UI is a modal `List` that commits the *resulting order* rather
    /// than a from/to pair — hence this takes an ordered ID list, not the
    /// index pair `moveEntry` uses. Still a single persisted mutation per
    /// reorder action, matching `moveEntry`'s one-commit philosophy.
    ///
    /// Reordering IS a user edit → bumps `updatedAt` on both the entry and
    /// the node (unlike `setGalleryItemAspectRatio`, which is renderer-driven
    /// and deliberately does not). Foundation-only (no SwiftUI dependency in
    /// the store): the permutation is applied by dictionary lookup.
    ///
    /// Defensive: `orderedIDs` must be a permutation of the current item IDs.
    /// Any ID in `orderedIDs` not present is skipped; any current item not
    /// named in `orderedIDs` is appended in its original relative order. If
    /// the reconciled set doesn't match the original count, or the order is
    /// unchanged, the call is a no-op (no write, no timestamp churn).
    func setGalleryItemOrder(
        entryID: String,
        nodeID: String,
        orderedIDs: [String]
    ) async {
        guard let nodeIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nodeIdx]
        guard let itemIdx = updated.items.firstIndex(where: { $0.id == entryID }),
              let items = updated.items[itemIdx].mediaItems else { return }

        var byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var reordered: [GalleryItem] = []
        reordered.reserveCapacity(items.count)
        for id in orderedIDs {
            if let picked = byID.removeValue(forKey: id) { reordered.append(picked) }
        }
        // Append anything the order list omitted, preserving original order.
        for existing in items where byID[existing.id] != nil {
            reordered.append(existing)
            byID.removeValue(forKey: existing.id)
        }
        guard reordered.count == items.count,
              reordered.map(\.id) != items.map(\.id) else { return }

        updated.items[itemIdx].mediaItems = reordered
        updated.items[itemIdx].updatedAt = Date()
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    private func persistMediaFiles(_ media: [PendingMediaItem], nodeID: String) async {
        for m in media {
            do {
                try await service.saveItemFile(
                    nodeID: nodeID,
                    itemID: m.itemID,
                    sourceURL: m.sourceURL,
                    fileExtension: m.fileExtension
                )
            } catch {
                print("[CorpusStore] Media save error (\(m.mediaType)): \(error)")
            }
            try? FileManager.default.removeItem(at: m.sourceURL)
        }
    }

    /// Stage 4.2 commit 8 — pattern-matches an entry's `displayName` against
    /// the system-generated defaults for image / video / image-video entries.
    /// Returns `true` only for names the system itself could have produced;
    /// any user customization (even one as light as a trailing space) falls
    /// through to `false` so the upward auto-rename leaves it alone.
    ///
    /// Matching set:
    ///   • `nil` — pre-migration legacy entry, never user-set
    ///   • `"Image"`, `"Image 2"`, `"Image 17"`, … — image type default
    ///   • `"Video"`, `"Video 2"`, … — video type default
    ///   • `"Image/Video"` — `.imageVideo` generic fallback from
    ///     `NodeItemType.defaultDisplayName` (only appears on entries that
    ///     skip the creation flow's explicit naming)
    ///
    /// Non-matching (intentionally):
    ///   • `"Image of my dog"`, `"Mood board"`, `"Reference photos"` —
    ///     user-authored; rename respected
    ///   • `"image"`, `"IMAGE"` — case-sensitive on purpose; lowercase isn't
    ///     a name the migration / type defaults can produce
    ///   • `"Image  2"` (double space), `"Image 2 "` (trailing space) — same
    ///     reasoning; doesn't match the regex
    ///   • `"Gallery"`, `"Gallery 3"` — already a system-generated gallery
    ///     name, but we don't re-rename Gallery → Gallery N+1 (the entry's
    ///     character didn't change; it's still a multi-item gallery)
    private func isAutoGeneratedMediaName(_ name: String?) -> Bool {
        guard let name else { return true }
        if name == "Image/Video" { return true }
        let pattern = #/^(Image|Video)( \d+)?$/#
        return name.wholeMatch(of: pattern) != nil
    }

    /// Stage 4.2 commit 8 — computes the next available `"Gallery"` /
    /// `"Gallery N"` name for an entry transitioning single → gallery.
    /// Scans `node.items` for existing gallery-named entries (excluding
    /// `excludingItemID` — the entry being renamed) and returns:
    ///   • `"Gallery"`         if no existing gallery names found
    ///   • `"Gallery N+1"`     where N is the max gallery suffix found
    ///
    /// Numbering follows the same gap-preservation rule as
    /// `EntryMigration`'s per-type-per-node sequential numbering: if the
    /// user deletes `"Gallery 2"`, a subsequent gallery transition produces
    /// `"Gallery 4"`, not `"Gallery 2"`. Stable identity per section, no
    /// silent renumbering. (See `typed-fields-with-display-names.md`.)
    private func nextGalleryName(in node: Node, excludingItemID: String) -> String {
        let pattern = #/^Gallery( (\d+))?$/#
        var maxN = 0
        for entry in node.items where entry.id != excludingItemID {
            guard let name = entry.displayName,
                  let match = name.wholeMatch(of: pattern) else { continue }
            if let numStr = match.2, let n = Int(numStr) {
                maxN = max(maxN, n)
            } else {
                // Bare "Gallery" with no suffix counts as N=1 for numbering.
                maxN = max(maxN, 1)
            }
        }
        return maxN == 0 ? "Gallery" : "Gallery \(maxN + 1)"
    }

    /// Stage 4.5 commit 6 — link-gallery sibling of `isAutoGeneratedMediaName`.
    /// Matches names the system itself could have produced for a `.link`
    /// entry; user customizations fall through so upward auto-rename leaves
    /// them alone.
    ///
    /// Matching set:
    ///   • `nil` — pre-migration legacy entry, never user-set
    ///   • `"Link"`, `"Link 2"`, `"Link 17"`, … — `.link` type default + the
    ///     per-node sequential numbering produced by `EntryMigration` v0→v1
    ///   • `"Link/URL"` — earlier shape of the type default (carried forward
    ///     in `EntryMigration`'s precedent set for parallelism with media's
    ///     `"Image/Video"` fallback; harmless to match here even if no entry
    ///     currently lands on it)
    ///
    /// Non-matching (intentionally):
    ///   • `"Bookmarks"`, `"References"`, `"Tabs from Tuesday"` — user-
    ///     authored; rename respected
    ///   • `"link"`, `"LINK"` — case-sensitive on purpose; lowercase isn't a
    ///     name the migration / type defaults can produce
    ///   • `"Link  2"` (double space), `"Link 2 "` (trailing space) — same
    ///     reasoning; doesn't match the regex
    ///   • `"Links"`, `"Links 3"` — already a system-generated multi-link
    ///     name. We don't re-rename Links → Links N+1 on subsequent appends
    ///     (the entry's character didn't change; it's still a multi-link
    ///     gallery). Parallels the `"Gallery"`-not-matched rule above.
    private func isAutoGeneratedLinkName(_ name: String?) -> Bool {
        guard let name else { return true }
        if name == "Link/URL" { return true }
        let pattern = #/^Link( \d+)?$/#
        return name.wholeMatch(of: pattern) != nil
    }

    /// Stage 4.5 commit 6 — link-gallery sibling of `nextGalleryName`.
    /// Returns `"Links"` if no existing `Links` / `Links N` names found in
    /// the node, else `"Links N+1"` where N is the max suffix found.
    /// Gap-preserving in the same way: deleting `"Links 2"` from a node
    /// with `"Links"` and `"Links 3"` produces `"Links 4"` on the next
    /// transition, not `"Links 2"`.
    private func nextLinksName(in node: Node, excludingItemID: String) -> String {
        let pattern = #/^Links( (\d+))?$/#
        var maxN = 0
        for entry in node.items where entry.id != excludingItemID {
            guard let name = entry.displayName,
                  let match = name.wholeMatch(of: pattern) else { continue }
            if let numStr = match.2, let n = Int(numStr) {
                maxN = max(maxN, n)
            } else {
                // Bare "Links" with no suffix counts as N=1 for numbering.
                maxN = max(maxN, 1)
            }
        }
        return maxN == 0 ? "Links" : "Links \(maxN + 1)"
    }

    /// Stage 4.6 commit 3 — document-gallery sibling of
    /// `isAutoGeneratedLinkName`. Matches the type default
    /// (`NodeItemType.document.defaultDisplayName == "Document"`) and
    /// the system-generated `Document N` / `Documents` / `Documents N`
    /// shapes. nil counts as auto (matching link parity — the C3
    /// `addDocumentEntry` deliberately leaves single-doc displayName
    /// nil so the type default wins, and that's the entry shape the
    /// 1→2 rename needs to recognize). Legacy entries created before
    /// C3 that stored the original filename as displayName (e.g.
    /// "annual-report.pdf") do NOT match here and won't auto-rename on
    /// 1→2 transition — same compromise the link side made for
    /// pre-2026-05-20 link entries with host-as-displayName.
    private func isAutoGeneratedDocumentName(_ name: String?) -> Bool {
        guard let name else { return true }
        if name == "Document" { return true }
        let pattern = #/^Document( \d+)?$/#
        if name.wholeMatch(of: pattern) != nil { return true }
        let multiPattern = #/^Documents( \d+)?$/#
        return name.wholeMatch(of: multiPattern) != nil
    }

    /// Stage 4.6 commit 3 — document-gallery sibling of `nextLinksName`.
    /// Returns `"Documents"` if no existing `Documents` / `Documents N`
    /// names found in the node, else `"Documents N+1"` where N is the
    /// max suffix found. Gap-preserving: deleting `"Documents 2"` from
    /// a node with `"Documents"` and `"Documents 3"` produces
    /// `"Documents 4"` on the next transition, not `"Documents 2"`.
    private func nextDocumentsName(in node: Node, excludingItemID: String) -> String {
        let pattern = #/^Documents( (\d+))?$/#
        var maxN = 0
        for entry in node.items where entry.id != excludingItemID {
            guard let name = entry.displayName,
                  let match = name.wholeMatch(of: pattern) else { continue }
            if let numStr = match.2, let n = Int(numStr) {
                maxN = max(maxN, n)
            } else {
                maxN = max(maxN, 1)
            }
        }
        return maxN == 0 ? "Documents" : "Documents \(maxN + 1)"
    }

    private func defaultMediaTitle(for media: [PendingMediaItem], description: String) -> String {
        if media.count == 1, media[0].mediaType == .image, !description.isEmpty {
            return String(description.prefix(60))
        }
        let imageCount = media.filter { $0.mediaType == .image }.count
        let videoCount = media.filter { $0.mediaType == .video }.count
        switch (imageCount, videoCount) {
        case (1, 0): return "Photo"
        case (0, 1): return "Video"
        case let (i, 0): return "Photos (\(i))"
        case let (0, v): return "Videos (\(v))"
        case let (i, v): return "Media (\(i + v))"
        }
    }

    // MARK: - Tag management

    func addTag(_ tag: Tag) async {
        // CASE-PRESERVING uniqueness (ws-lever.md § CASING): if a tag with this
        // name already exists ignoring case, the existing one wins — never a
        // second entry. The first author's spelling and color are kept.
        guard !tags.contains(where: { $0.name.lowercased() == tag.name.lowercased() }) else { return }
        tags.append(tag)
        await persistTags()
        computeTagSimilarityIfNeeded(for: tag.name)
    }

    func updateTag(_ updated: Tag) async {
        guard let idx = tags.firstIndex(where: { $0.id == updated.id }) else { return }
        tags[idx] = updated
        await persistTags()
    }

    func deleteTag(id: UUID) async {
        let removedName = tags.first(where: { $0.id == id })?.name
        tags.removeAll { $0.id == id }
        if let removedName {
            tagLastUsedAt.removeValue(forKey: removedName)
        }
        await persistTags()
    }

    // MARK: - Brief AJ4 / build K — room-scoped tag delete + rename (SEALED)
    // "Tags follow the room" (T, 2026-09-23). Delete/rename in the USER room touch
    // ONLY the user's entries; a Sample Library entry file is NEVER modified. These
    // are the ONLY tag ops that mutate `Node.tags` (the old `deleteTag`/`updateTag`
    // are vocabulary-only and no longer surfaced — the read-only J list, now CRUD).

    /// Node coverage for a tag in the USER room only (drives the Manage-Tags count +
    /// the delete-confirmation cost line). Sample entries are excluded.
    func userNodeCount(forTag name: String) -> Int {
        userNodes.reduce(0) { $0 + ($1.tags.contains(name) ? 1 : 0) }
    }

    /// Delete a tag FROM THE USER ROOM. Removes the name from the user's entries only.
    /// If nothing (user OR sample) still carries it, the Tag object is removed and its
    /// territory dissolves (anchor demoted + slot claim dropped). If a sample entry
    /// still carries it, the Tag stays (the sample keeps it); it simply leaves the
    /// user-room list. Returns the number of user entries changed.
    @discardableResult
    func deleteTagInUserRoom(_ tag: Tag) async -> Int {
        let name = tag.name
        // PURE decision (shared with `-TagCrudDiag`): which USER nodes change, and does
        // the vocabulary Tag survive (a sample entry still carries the name)?
        let result = TagRoomEdit.delete(tagName: name, from: nodes, sampleIDs: sampleNodeIDs)
        for id in result.changedUserIDs {
            if let n = result.nodes.first(where: { $0.id == id }) { await updateNode(n) }
        }
        if !result.keepVocabulary {
            tags.removeAll { $0.id == tag.id }
            tagLastUsedAt.removeValue(forKey: name)
            dropTerritorySlot(forKey: "tag:\(name)")   // territory dissolves
            await persistTags()
        }
        return result.changedUserIDs.count
    }

    /// BATCH delete (Manage Tags → Edit → select → Delete N). Same SEALED pure core over
    /// a SET of names: one write per affected USER entry (even if it carried several of
    /// the selected tags); a Tag stays if the sample still uses its name. Returns the
    /// number of user entries changed + tags removed from the vocabulary.
    @discardableResult
    func deleteTagsInUserRoom(_ tagsToDelete: [Tag]) async -> (entries: Int, tagsRemoved: Int) {
        let names = Set(tagsToDelete.map(\.name))
        guard !names.isEmpty else { return (0, 0) }
        let result = TagRoomEdit.delete(tagNames: names, from: nodes, sampleIDs: sampleNodeIDs)
        for id in result.changedUserIDs {
            if let n = result.nodes.first(where: { $0.id == id }) { await updateNode(n) }
        }
        var removed = 0
        for t in tagsToDelete where result.keepVocabulary[t.name] == false {
            tags.removeAll { $0.id == t.id }
            tagLastUsedAt.removeValue(forKey: t.name)
            dropTerritorySlot(forKey: "tag:\(t.name)")
            removed += 1
        }
        await persistTags()
        return (result.changedUserIDs.count, removed)
    }

    /// Rename a tag IN THE USER ROOM. Re-tags the user's entries old→new. A USER-ONLY
    /// tag is renamed in place (id + slot colour + anchor kept). A tag whose name is
    /// ALSO used by the sample SPLITS: a new Tag inherits the old one's slot colour +
    /// anchor and owns the user room; the old Tag is left untouched for the sample.
    /// The territory slot claim moves `tag:<old>` → `tag:<new>` in the USER scope only;
    /// the sample scope keeps `tag:<old>`. No-op on an empty / unchanged / colliding
    /// name (merge is post-V1). Returns the number of user entries changed.
    @discardableResult
    func renameTagInUserRoom(_ tag: Tag, to rawNew: String) async -> Int {
        let old = tag.name
        let new = rawNew.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new.lowercased() != old.lowercased() else { return 0 }
        // Merge is post-V1: refuse a rename onto an existing DIFFERENT tag's name.
        guard !tags.contains(where: { $0.id != tag.id && $0.name.lowercased() == new.lowercased() }) else { return 0 }

        // PURE decision (shared with `-TagCrudDiag`): re-tag USER nodes, learn whether
        // the name is shared with the sample (→ split) or user-only (→ rename in place).
        let result = TagRoomEdit.rename(old: old, to: new, in: nodes, sampleIDs: sampleNodeIDs)
        for id in result.changedUserIDs {
            if let n = result.nodes.first(where: { $0.id == id }) { await updateNode(n) }
        }
        if result.shared {
            // SPLIT — keep the old Tag for the sample; mint a new one for the user room
            // that inherits the slot colour + anchor.
            tags.append(Tag(id: UUID(), name: new, colorHex: tag.colorHex,
                            createdAt: Date(), useCount: 0, isCanvasAnchor: tag.isCanvasAnchor))
        } else if let idx = tags.firstIndex(where: { $0.id == tag.id }) {
            // USER-ONLY — rename the Tag itself (keeps id, colour, anchor).
            tags[idx].name = new
        }
        if let last = tagLastUsedAt[old] { tagLastUsedAt[new] = last; tagLastUsedAt[old] = nil }
        moveTerritorySlot(from: "tag:\(old)", to: "tag:\(new)")
        await persistTags()
        return result.changedUserIDs.count
    }

    /// Move a territory's persisted slot-colour claim to a new key in the USER scope
    /// (`.corpus`) snapshot; the sample scope's snapshot is left untouched. Positions
    /// re-derive on the next layout — only the colour claim needs to survive a rename.
    private func moveTerritorySlot(from oldKey: String, to newKey: String) {
        guard var snap = territoryLayouts[CanvasScope.corpus.key],
              let slot = snap.territorySlot[oldKey] else { return }
        snap.territorySlot[newKey] = slot
        snap.territorySlot[oldKey] = nil
        persistTerritoryLayout(snap, for: .corpus)
    }

    /// Drop a dissolved territory's slot claim (USER scope) so its colour is freed.
    private func dropTerritorySlot(forKey key: String) {
        guard var snap = territoryLayouts[CanvasScope.corpus.key],
              snap.territorySlot[key] != nil else { return }
        snap.territorySlot[key] = nil
        persistTerritoryLayout(snap, for: .corpus)
    }

    // MARK: - Canvas anchors (tag-anchored Map v1)
    // A corpus tag the user has promoted to a spatial territory on the canvas.
    // User-only — the system NEVER designates anchors. Capped so the map stays
    // readable.

    static let maxCanvasAnchors = 12

    /// Tags currently designated as canvas anchors, most-covered first (the
    /// order territories are laid out in).
    var canvasAnchorTags: [Tag] {
        tags.filter(\.isCanvasAnchor)
            .sorted { nodeCount(forTag: $0.name) > nodeCount(forTag: $1.name) }
    }

    /// Node coverage for a tag — recomputed (no cached index). Drives the
    /// Edit-Map list sort + the advisory badges.
    func nodeCount(forTag name: String) -> Int {
        nodes.reduce(0) { $0 + ($1.tags.contains(name) ? 1 : 0) }
    }

    /// Promote a corpus tag to a canvas anchor. No-op past the cap or if
    /// already an anchor. Returns whether it was promoted.
    @discardableResult
    func promoteToCanvasAnchor(tagID: UUID) async -> Bool {
        guard canvasAnchorTags.count < Self.maxCanvasAnchors,
              let idx = tags.firstIndex(where: { $0.id == tagID }),
              !tags[idx].isCanvasAnchor else { return false }
        tags[idx].isCanvasAnchor = true
        await persistTags()
        return true
    }

    /// Demote a canvas anchor back to a plain corpus tag.
    func demoteCanvasAnchor(tagID: UUID) async {
        guard let idx = tags.firstIndex(where: { $0.id == tagID }),
              tags[idx].isCanvasAnchor else { return }
        tags[idx].isCanvasAnchor = false
        await persistTags()
    }

    /// CASE-PRESERVING, CASE-INSENSITIVE tag resolution (ws-lever.md § CASING —
    /// ⚠️ REVERSED 2026-08-06: "lowercase throughout" is superseded). If a tag
    /// already exists whose name equals `input` ignoring case, return its EXISTING
    /// canonical spelling; otherwise return the trimmed input as the new canonical
    /// spelling. Pure — NOTHING is stored; the comparison is `.lowercased()` on
    /// both sides at call time. THE single choke point every create / apply path
    /// resolves through, so `Recipe` / `recipe` can never both enter the vocabulary
    /// while `AI`, `3D Print`, `AI Ethics` keep the casing their author typed.
    func canonicalTagName(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let lower = trimmed.lowercased()
        return tags.first(where: { $0.name.lowercased() == lower })?.name ?? trimmed
    }

    /// Applies tag names to a node, merging with its existing tags (no duplicates).
    /// `source` records provenance in `tagSources` — never downgrades `.user` to `.model`.
    /// `.user`-sourced applies bump `tagLastUsedAt` for each name (drives the
    /// capture overlay's `TagPillRail` recency); `.model` applies do not.
    /// Each name is resolved through `canonicalTagName` so a case-variant applies
    /// the existing tag rather than introducing a twin (§ CASING).
    func applyTags(_ tagNames: [String], toNodeID nodeID: String, source: TagSource = .user) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        let names = tagNames.map(canonicalTagName)
        for name in names {
            if !updated.tags.contains(name) {
                updated.tags.append(name)
            }
            if source == .user || updated.tagSources[name] == nil {
                updated.tagSources[name] = TagOrigin(source: source)
            }
        }
        if source == .user {
            let now = Date()
            for name in names {
                tagLastUsedAt[name] = now
            }
        }
        await updateNode(updated)
    }

    private static let tagDedupeFlagKey = "tagDedupe.v1.done"

    /// ws-lever.md § C4b — ONE-TIME tag de-duplication (T-approved 2026-08-06).
    /// Collapses tags that fold to the same name IGNORING CASE into a single entry:
    /// T's `AI Ethics` twin (two `Tag`s, one name) plus any case-only collisions
    /// that have crept in. Survivor = most-used, tie-break earliest `createdAt`; it
    /// keeps its spelling AND color, absorbing every loser's node memberships,
    /// `useCount`, and `tagSources`. Casing is PRESERVED (§ CASING) — nothing is
    /// lowercased. Idempotent + run-once (a collision-free corpus flips the flag and
    /// does nothing). Recomputes against the LIVE corpus, so it covers whatever
    /// duplicates the device actually holds — not just the Jun-18 snapshot.
    func dedupeTagsIfNeeded() async {
        guard !UserDefaults.standard.bool(forKey: Self.tagDedupeFlagKey) else { return }

        var groups: [String: [Tag]] = [:]
        for t in tags { groups[t.name.lowercased(), default: []].append(t) }
        let collisions = groups.values.filter { $0.count > 1 }
        guard !collisions.isEmpty else {
            UserDefaults.standard.set(true, forKey: Self.tagDedupeFlagKey)
            return
        }

        for group in collisions {
            let survivor = group.max {
                $0.useCount != $1.useCount ? $0.useCount < $1.useCount
                                           : $0.createdAt > $1.createdAt
            }!
            let canonical = survivor.name
            let losers = group.filter { $0.id != survivor.id }

            // Repoint nodes from each loser SPELLING to the survivor's. Exact-name
            // twins (loser.name == canonical, e.g. `AI Ethics`) need no node work —
            // the string already matches; only the vocabulary entry collapses.
            let renamable = Set(losers.map(\.name)).subtracting([canonical])
            if !renamable.isEmpty {
                for index in nodes.indices
                where nodes[index].tags.contains(where: { renamable.contains($0) }) {
                    var node = nodes[index]
                    // Never downgrade a .user / .promoted membership to .model.
                    var strongest = node.tagSources[canonical]?.source
                    for old in renamable {
                        if let s = node.tagSources[old]?.source {
                            strongest = Self.strongerTagSource(strongest, s)
                        }
                        node.tags.removeAll { $0 == old }
                        node.tagSources.removeValue(forKey: old)
                    }
                    if !node.tags.contains(canonical) { node.tags.append(canonical) }
                    node.tagSources[canonical] = TagOrigin(source: strongest ?? .model)
                    node.updatedAt = Date()
                    nodes[index] = node
                    do { try await saveAndEnqueue(node) }
                    catch { print("[CorpusStore] tag dedupe saveNode \(node.id): \(error)") }
                }
            }

            // Fold useCount into the survivor; drop losers from the vocabulary.
            let mergedUse = group.reduce(0) { $0 + $1.useCount }
            if let sidx = tags.firstIndex(where: { $0.id == survivor.id }) {
                tags[sidx].useCount = mergedUse
            }
            for loser in losers {
                tags.removeAll { $0.id == loser.id }
                if loser.name != canonical { tagLastUsedAt.removeValue(forKey: loser.name) }
            }
            print("[CorpusStore] tag dedupe — '\(canonical)' absorbed \(losers.count) duplicate(s)")
        }

        await persistTags()
        UserDefaults.standard.set(true, forKey: Self.tagDedupeFlagKey)
    }

    /// `.user` beats `.promoted` beats `.model` — used so a merge never downgrades
    /// a user-endorsed membership.
    private static func strongerTagSource(_ a: TagSource?, _ b: TagSource) -> TagSource {
        func rank(_ s: TagSource) -> Int { switch s { case .user: 2; case .promoted: 1; case .model: 0 } }
        guard let a else { return b }
        return rank(a) >= rank(b) ? a : b
    }

    private func persistTags() async {
        do {
            try await service.saveTags(tags)
        } catch {
            print("[CorpusStore] Tags save error: \(error)")
        }
    }

    // MARK: - Collection persistence (Dashboard Stage 3)

    #if DEBUG
    /// The library folder (self-tests read the files the store wrote).
    func debugLibraryRoot() async -> URL? { await service.containerRootURL() }
    func debugReloadCollectionColors() async { collectionColors = (try? await service.loadCollectionColors()) ?? [:] }
    #endif

    /// Mac batch E6 — the colour shown for a collection: the chosen one, or nil for Automatic.
    func collectionColorHex(_ id: String) -> String? { collectionColors[id] }

    /// Mac batch E6 — choose a collection's colour (nil = Automatic). Saved to `collection-colors.json`.
    func setCollectionColor(_ id: String, hex: String?) async {
        let value = hex.flatMap(CollectionColors.normalized)
        guard collectionColors[id] != value else { return }
        collectionColors[id] = value
        do { try await service.saveCollectionColors(collectionColors) } catch {
            print("[CorpusStore] Collection colours save error: \(error)")
        }
    }

    private func persistCollections() async {
        do {
            try await service.saveCollections(collections)
        } catch {
            print("[CorpusStore] Collections save error: \(error)")
        }
    }

    // MARK: - Field definitions (Stage 5.1 — atomic fields)

    /// Resolve a `FieldValue.definitionID` to its corpus-level definition.
    /// The single lookup seam the render path uses; returns nil for an
    /// orphaned reference (definition deleted / not yet synced) so callers
    /// render nothing rather than crash.
    func fieldDefinition(id: String) -> FieldDefinition? {
        fieldDefinitions.first { $0.id == id }
    }

    // MARK: - Field definition creation / attach (Stage 5.2)

    /// Write half of the corpus-level definition store — wired now that Stage 2
    /// creates definitions. Mirrors `persistCollections`.
    private func persistFieldDefinitions() async {
        do {
            try await service.saveFieldDefinitions(FieldDefinitionStore(definitions: fieldDefinitions))
        } catch {
            print("[CorpusStore] Field definitions save error: \(error)")
        }
    }

    /// New Field path — mint a brand-new definition, append, persist, return it.
    /// The caller then attaches it. `lastUsedAt` seeded so a just-created field
    /// leads the MRU order.
    @discardableResult
    func createFieldDefinition(displayName: String, kind: FieldKind, config: FieldConfig) async -> FieldDefinition {
        let def = FieldDefinition(displayName: displayName, kind: kind, config: config, lastUsedAt: Date())
        fieldDefinitions.append(def)
        await persistFieldDefinitions()
        return def
    }

    /// Preset path — FIND-OR-CREATE the definition a preset stands for. Reuse by
    /// id: a preset tapped twice returns the SAME definition (matched
    /// case-insensitively on display name + kind), never a duplicate. This is
    /// the whole point of showing presets before the build-your-own path.
    func resolvePreset(_ preset: FieldPreset) async -> FieldDefinition {
        if let existing = fieldDefinitions.first(where: {
            $0.kind == preset.kind && $0.displayName.lowercased() == preset.displayName.lowercased()
        }) {
            return existing
        }
        var def = preset.makeDefinition()   // fresh UUID — a preset is just data
        def.lastUsedAt = Date()
        fieldDefinitions.append(def)
        await persistFieldDefinitions()
        return def
    }

    /// Attach a field to a node: append a `.field` NodeItem carrying the
    /// definitionID and a NULL value (renders as unfilled — the em dash). Insert
    /// at the front so the atomic-prefix invariant holds WITHOUT a reload/
    /// normalize (mirrors `appendRatingItem`; `normalizeAtomicsToFront` only runs
    /// on load). `lastUsedAt` is refreshed regardless. Per-DEFINITION dedup: a
    /// definition already on the node is a no-op re-attach — fields are multi
    /// across DIFFERENT definitions, not duplicated for the same one (this is
    /// NOT the rating per-TYPE singleton).
    func attachField(definitionID: String, toNodeID nodeID: String) async {
        guard let nIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let now = Date()
        if let dIdx = fieldDefinitions.firstIndex(where: { $0.id == definitionID }) {
            fieldDefinitions[dIdx].lastUsedAt = now
            await persistFieldDefinitions()
        }
        guard !nodes[nIdx].items.contains(where: {
            $0.type == .field && $0.field?.definitionID == definitionID
        }) else { return }
        let item = NodeItem(
            id: UUID().uuidString,
            type: .field,
            createdAt: now,
            displayName: nil,
            isExpanded: false,
            updatedAt: now,
            field: FieldValue(definitionID: definitionID, value: nil)
        )
        var updated = nodes[nIdx]
        updated.items.insert(item, at: 0)
        updated.foldIndex = updated.foldIndex.map { min(updated.items.count, $0 + 1) }
        updated.updatedAt = now
        await updateNode(updated)
    }

    // MARK: - Field value editing (Stage 5.3)

    /// Set a field's value IN PLACE (edit). Editing does not reorder items, so
    /// the atomic-prefix + foldIndex invariants are untouched (landmine 4).
    /// `upperValue` is the range second value (nil for non-ranges). Binds the
    /// RAW payload — never a display string.
    func setFieldValue(itemID: String, nodeID: String, value: FieldPayload?, upperValue: FieldPayload? = nil) async {
        guard let nIdx = nodes.firstIndex(where: { $0.id == nodeID }),
              let iIdx = nodes[nIdx].items.firstIndex(where: { $0.id == itemID }),
              nodes[nIdx].items[iIdx].type == .field,
              nodes[nIdx].items[iIdx].field != nil else { return }
        var updated = nodes[nIdx]
        updated.items[iIdx].field?.value = value
        updated.items[iIdx].field?.upperValue = upperValue
        // RULING 2 (T, 2026-08-27) — a TEXT attribute's DEFAULT footprint is proposed ONCE, the
        // first time its content is created: full width, height computed to fit at 14pt, then
        // stored like any other span. Only when the tile has no authored span yet
        // (`attributeTile == nil`) — so it never re-grows as the user edits, and a user resize
        // (which writes `attributeTile`) is never overridden. SAFE: a pure off-render span calc
        // that reads the 52pt constant and never feeds row height (see `AttributeTextDefault`).
        if updated.items[iIdx].attributeTile == nil,
           case .text(let s)? = value,
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fieldDefinition(id: updated.items[iIdx].field?.definitionID ?? "")?.kind == .text {
            updated.items[iIdx].attributeTile = AttributeTile(span: AttributeTextDefault.span(for: s))
        }
        let now = Date()
        updated.items[iIdx].updatedAt = now
        updated.updatedAt = now
        await updateNode(updated)
    }

    /// Clear a field back to UNFILLED — a genuinely null value (reuses the
    /// Stage 1 nullable), not an empty string / sentinel.
    func clearFieldValue(itemID: String, nodeID: String) async {
        await setFieldValue(itemID: itemID, nodeID: nodeID, value: nil, upperValue: nil)
    }

    /// Remove a field FROM THIS NODE only. The corpus-level definition survives
    /// and stays assignable — this is NOT the three-operation corpus-wide delete.
    /// Removing an atomic shifts an authored foldIndex down by one (the inverse
    /// of `attachField`).
    func removeField(itemID: String, nodeID: String) async {
        guard let nIdx = nodes.firstIndex(where: { $0.id == nodeID }),
              nodes[nIdx].items.contains(where: { $0.id == itemID && $0.type == .field }) else { return }
        var updated = nodes[nIdx]
        updated.items.removeAll { $0.id == itemID }
        updated.foldIndex = updated.foldIndex.map { min(updated.items.count, max(0, $0 - 1)) }
        updated.updatedAt = Date()
        await updateNode(updated)
    }

    // MARK: - Attributes arrange mode (ws-attributes-grid P2)

    /// Commit an arrange-mode session's per-tile LAYOUT — SIZE and grid POSITION together
    /// — in ONE write (ws-attributes-grid P3, the Home Screen model). Arranging is a
    /// PRESENTATION choice, not a content edit, so `updatedAt` is deliberately LEFT
    /// UNTOUCHED. Mutates the existing `AttributeTile` IN PLACE (so future provenance
    /// survives), minting one only when absent.
    ///
    /// ★ This is also the LAZY MIGRATION: the caller passes the FULL resolved layout for
    /// every `.field` tile on the node (including tiles the user didn't touch, at their
    /// derived first-free positions), so a node's first arrange FREEZES its whole current
    /// layout into stored positions — from then on the grid honours placement literally
    /// and holes persist. Tiles already matching their target are skipped; a no-op arrange
    /// writes nothing. Position REPLACES the old array-order reorder (`commitFieldOrder`
    /// retired): the underlying `items` order is left untouched — layout is now positional.
    func commitAttributeLayout(
        _ layout: [String: (span: AttributeGridSpan, position: AttributeGridPosition)],
        nodeID: String
    ) async {
        guard !layout.isEmpty,
              let nIdx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[nIdx]
        var changed = false
        for (itemID, target) in layout {
            guard let iIdx = updated.items.firstIndex(where: { $0.id == itemID && $0.type == .field })
            else { continue }
            let current = updated.items[iIdx].attributeTile
            // Skip tiles already at the exact target (span AND position) — keeps a no-op
            // arrange, or an unchanged tile in a real arrange, from a needless write.
            if current?.span == target.span && current?.position == target.position { continue }
            if updated.items[iIdx].attributeTile != nil {
                updated.items[iIdx].attributeTile?.span = target.span
                updated.items[iIdx].attributeTile?.position = target.position
            } else {
                updated.items[iIdx].attributeTile = AttributeTile(span: target.span,
                                                                  position: target.position)
            }
            changed = true
        }
        guard changed else { return }
        // updatedAt intentionally NOT bumped — arranging is not editing.
        nodes[nIdx] = updated
        await persistNode(updated)
    }

    /// Stage 5.3 — add a value to a `vocabulary` definition's list. ★ This is the
    /// first value-editor write to CORPUS-LEVEL state — it mutates the DEFINITION
    /// and persists `field_definitions.json`, so the value is immediately
    /// available on every other node. FIND-OR-CREATE with case-insensitive dedup
    /// (offer the existing value before minting) — the whole point of vocabulary
    /// over text. A new value gets a STABLE ID (the Stage 1 union-mergeability
    /// amendment; never a bare string). Returns the value (existing or new).
    @discardableResult
    func addVocabularyValue(definitionID: String, label: String) async -> VocabularyValue? {
        guard let dIdx = fieldDefinitions.firstIndex(where: { $0.id == definitionID }) else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var values = fieldDefinitions[dIdx].config.vocabularyValues ?? []
        if let existing = values.first(where: { $0.label.lowercased() == trimmed.lowercased() }) {
            return existing   // dedup at entry time — never a second copy
        }
        let value = VocabularyValue(label: trimmed)   // fresh stable id
        values.append(value)
        fieldDefinitions[dIdx].config.vocabularyValues = values
        await persistFieldDefinitions()
        return value
    }

    /// Collections reorder — reorders the user collections to match `orderedIDs`
    /// (Dashboard drag-to-reorder). Mirrors `setGalleryItemOrder`: the order IS
    /// the array position (collections persist in array order — no order field,
    /// no migration), and it's a single persisted write. IDs not present are
    /// skipped; any collection omitted from the list keeps its relative position
    /// at the end. No-op when the order is unchanged.
    func setCollectionOrder(_ orderedIDs: [String]) async {
        var byID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })
        var reordered: [NodeCollection] = []
        reordered.reserveCapacity(collections.count)
        for id in orderedIDs {
            if let picked = byID.removeValue(forKey: id) { reordered.append(picked) }
        }
        for existing in collections where byID[existing.id] != nil {
            reordered.append(existing)
            byID.removeValue(forKey: existing.id)
        }
        guard reordered.count == collections.count,
              reordered.map(\.id) != collections.map(\.id) else { return }
        collections = reordered
        await persistCollections()
    }

    // MARK: - Priority working set (Dashboard "Priority" row)

    /// Nodes in the Priority set, in manual order (`order` asc, `addedAt` asc
    /// tiebreak). Empty when nothing is prioritized → the Dashboard hides the row.
    /// Brief U — derived from `userNodes`, so a seeded sample's nodes never show in
    /// the Dashboard Priority row (Priority is a Dashboard-only signal).
    var priorityNodes: [Node] {
        userNodes.filter { $0.priority != nil }
            .sorted {
                let a = $0.priority!, b = $1.priority!
                return a.order != b.order ? a.order < b.order : a.addedAt < b.addedAt
            }
    }

    /// Add or remove a node from the Priority set. Adding appends at the end
    /// (max existing order + 1) so a new pick lands last; removing clears the
    /// field. No-op if already in the requested state. Metadata only — routed
    /// through `updateNode`, so `updatedAt` is untouched (same as `setHeroCrop`
    /// leaving it to the caller: here we don't bump it — prioritizing isn't a
    /// content edit).
    func setPriority(_ on: Bool, nodeID: String) async {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        var updated = nodes[idx]
        if on {
            guard updated.priority == nil else { return }
            let nextOrder = (nodes.compactMap { $0.priority?.order }.max() ?? -1) + 1
            updated.priority = PriorityState(addedAt: Date(), order: nextOrder)
        } else {
            guard updated.priority != nil else { return }
            updated.priority = nil
        }
        await updateNode(updated)
    }

    /// Manual reorder — reassign each priority node's `order` to match
    /// `orderedIDs` (the same idiom as `setCollectionOrder`, but the order lives
    /// on the node's `PriorityState` since priority is a per-node field, not a
    /// standalone array). Only rewrites nodes whose order actually changes.
    func setPriorityOrder(_ orderedIDs: [String]) async {
        for (i, id) in orderedIDs.enumerated() {
            guard let node = nodes.first(where: { $0.id == id }),
                  var p = node.priority, p.order != i else { continue }
            p.order = i
            var updated = node
            updated.priority = p
            await updateNode(updated)
        }
    }

    /// Seeded once on first launch (when `collections.json` is absent). The
    /// IDs match the values previously hardcoded in `NodeCollection.sample()`
    /// so existing dashboard screenshots stay recognizable; the names are the
    /// only meaningful payload.
    private static func defaultUserCollections() -> [NodeCollection] {
        [
            NodeCollection(id: "field-notes", name: "Field Notes"),
            NodeCollection(id: "reading", name: "Reading"),
            NodeCollection(id: "studio", name: "Studio"),
        ]
    }

    // MARK: - Collection mutation (Dashboard Stage 4)

    /// Records that the user interacted with this collection — either by
    /// entering its `CollectionView` or by capturing a node into it. Updates
    /// both the single "last used" pointer (for pill pre-selection) and the
    /// per-collection recency map (for pill rail ordering). The two `didSet`
    /// observers fan out to UserDefaults.
    func markCollectionUsed(_ collectionID: String) {
        lastUsedCollectionID = collectionID
        collectionLastUsedAt[collectionID] = Date()
    }

    /// Create and persist a new user collection from a name. Trims the name
    /// and assigns a fresh UUID; new collections always start with empty
    /// membership. Returns the created collection so the caller can hand it
    /// straight to the pill rail as the active selection.
    @discardableResult
    func createCollection(name: String) async -> NodeCollection {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let collection = NodeCollection(id: UUID().uuidString, name: trimmed)
        collections.append(collection)
        await persistCollections()
        return collection
    }

    /// Idempotent first-write creator for the Librarian Sessions system
    /// collection. Materializes the reserved-ID collection the first time
    /// a user actually saves a session — no eager seeding at launch, so
    /// users who never use Librarian don't see the row. Subsequent calls
    /// no-op. Self-healing: if the user later deletes the collection, the
    /// next session save recreates it; nodes that lost membership during
    /// the delete stay where they are (moving them is a user action).
    func ensureLibrarianSessionsCollection() async {
        guard !collections.contains(where: { $0.id == NodeCollection.librarianSessionsID }) else { return }
        let collection = NodeCollection(
            id: NodeCollection.librarianSessionsID,
            name: "Librarian Sessions"
        )
        collections.append(collection)
        await persistCollections()
    }

    /// Rename a user collection in place. No-ops on empty / whitespace-only
    /// names and on missing IDs (Corpus/Journal are virtual and never appear
    /// in `collections`, so passing their reserved IDs is a silent no-op).
    func renameCollection(id collectionID: String, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = collections.firstIndex(where: { $0.id == collectionID })
        else { return }
        collections[index].name = trimmed
        await persistCollections()
    }

    /// Delete a user collection and strip its ID from every node's
    /// `collectionIDs`. Nodes themselves are not deleted — they persist in
    /// Corpus (and any other collections they belong to). Recency state for
    /// the removed collection is also cleaned up so a deleted ID can't
    /// linger as the `lastUsedCollectionID` or pin a phantom entry in the
    /// pill rail. Silent no-op on missing IDs (Corpus / Journal / unknown).
    func deleteCollection(id collectionID: String) async {
        guard collections.contains(where: { $0.id == collectionID }) else { return }
        collections.removeAll { $0.id == collectionID }
        await persistCollections()
        if collectionColors[collectionID] != nil { await setCollectionColor(collectionID, hex: nil) }   // E6

        let now = Date()
        var changedNodes: [Node] = []
        for index in nodes.indices {
            guard let removeAt = nodes[index].collectionIDs.firstIndex(of: collectionID) else { continue }
            var node = nodes[index]
            node.collectionIDs.remove(at: removeAt)
            node.updatedAt = now
            nodes[index] = node
            changedNodes.append(node)
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] deleteCollection: saveNode error for \(node.id): \(error)")
            }
        }

        collectionLastUsedAt.removeValue(forKey: collectionID)
        if lastUsedCollectionID == collectionID {
            lastUsedCollectionID = nil
        }
    }

    // MARK: - UserDefaults helpers (Dashboard Stage 4)

    private static let udLastUsedCollectionIDKey = "com.airpad.dashboard.lastUsedCollectionID"
    private static let udCollectionLastUsedAtKey = "com.airpad.dashboard.collectionLastUsedAt"
    private static let udTagLastUsedAtKey = "com.airpad.capture.tagLastUsedAt"

    private static func loadLastUsedCollectionID() -> String? {
        UserDefaults.standard.string(forKey: udLastUsedCollectionIDKey)
    }

    private static func saveLastUsedCollectionID(_ value: String?) {
        if let value {
            UserDefaults.standard.set(value, forKey: udLastUsedCollectionIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: udLastUsedCollectionIDKey)
        }
    }

    private static func loadCollectionLastUsedAt() -> [String: Date] {
        guard let data = UserDefaults.standard.data(forKey: udCollectionLastUsedAtKey),
              let map = try? JSONDecoder().decode([String: Date].self, from: data)
        else { return [:] }
        return map
    }

    private static func saveCollectionLastUsedAt(_ map: [String: Date]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: udCollectionLastUsedAtKey)
        }
    }

    private static func loadTagLastUsedAt() -> [String: Date] {
        guard let data = UserDefaults.standard.data(forKey: udTagLastUsedAtKey),
              let map = try? JSONDecoder().decode([String: Date].self, from: data)
        else { return [:] }
        return map
    }

    private static func saveTagLastUsedAt(_ map: [String: Date]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: udTagLastUsedAtKey)
        }
    }

    private static func tier1SeedTags() -> [Tag] {
        // Hex values match the 16-swatch palette in TagEditorSheet so users can
        // recreate any default by picking from the same picker.
        let seeds: [(String, String)] = [
            ("Idea",       "#007AFF"),  // blue
            ("Work",       "#8E8E93"),  // light gray
            ("Research",   "#00C7BE"),  // teal
            ("Learning",   "#32ADE6"),  // sky blue
            ("Technology", "#5856D6"),  // indigo
            ("Science",    "#34C759"),  // green
            ("Health",     "#FF3B30"),  // red
            ("Fitness",    "#FF9500"),  // orange
            ("Creative",   "#FF2D55"),  // hot pink
            ("Story",      "#AF52DE"),  // purple
            ("Art",        "#FF6B35"),  // orange-red
            ("Recipe",     "#FFCC00"),  // yellow
            ("Travel",     "#FFFFFF"),  // white
            ("Finance",    "#A2845E"),  // brown
            ("People",     "#FF6B35"),  // orange-red (paired w/ Art)
            ("Dream",      "#AF52DE"),  // purple (paired w/ Story)
            ("Memory",     "#636366"),  // dark gray
            ("Reference",  "#8E8E93"),  // light gray (paired w/ Work)
            ("Nature",     "#34C759"),  // green (paired w/ Science)
            ("Project",    "#007AFF")   // blue (paired w/ Idea)
        ]
        let now = Date()
        return seeds.map { (name, hex) in
            Tag(id: UUID(), name: name, colorHex: hex, createdAt: now, useCount: 0)
        }
    }

    // MARK: - AI processing

    /// Runs on-device AI processing on a node after capture (non-blocking).
    /// Pass `suppressTagSheet: true` during batch import to auto-create new tags silently
    /// instead of presenting TagCreationSheet to the user.
    /// `forceCorpusAware` overrides the FeatureFlags default; nil falls through to the flag.
    /// - Parameters:
    ///   - needsAuthorship: THE LEVER Stage 1 SEAM (ws-lever.md § C4). Whether
    ///     the node still needs authored fields (title/summary). Split from the
    ///     old single enrichment gate so authorship and substrate are governed
    ///     separately. Defaults `true` for the direct-capture callers (a fresh
    ///     node needs both). **Stage 1 threads it but does NOT gate behaviour on
    ///     it** — the write stays governed by `AuthorshipPosture` (defaulted
    ///     `.automatic`) so this stage is invisible; Stage 3 is where posture +
    ///     these flags decide what runs.
    ///   - needsSubstrate: likewise — whether substrate outputs are missing.
    ///     Substrate computation is unconditional (governed by
    ///     `FeatureFlags.substrateOnCapture`, not by this flag); the flag is
    ///     carried for the seam and the diagnostic only.
    ///   - solicited: Stage 2 F2 — the user explicitly asked (tapped the tray's
    ///     generate). Passes through to `recordProposal`, opening the
    ///     user-beats-model gate for PROPOSAL RECORDING ONLY (never the write).
    ///     Defaults `false`: every unsolicited path (enrichment, batch import,
    ///     substrate refires) keeps the gate at full strength. ONLY the tray sets
    ///     it true. "Consent comes from initiating."
    ///   - aspects: which AUTHORSHIP fields this pass may record/write. Defaults to
    ///     BOTH (`.title`, `.summary`) so every capture/enrichment caller is
    ///     bit-identical. The tray's PER-ROW "Suggest another" passes a SINGLE aspect
    ///     so regenerating one never overwrites the other (T's 2026-08-14 ruling). The
    ///     model call is monolithic (`generateNodeSummary` → title AND summary), so the
    ///     non-requested field is simply discarded. A focused (single-aspect) request
    ///     also SKIPS substrate, so the tag tiers are never disturbed.
    /// - Returns: `nil` when authorship succeeded (proposals recorded / fields
    ///   written) or the call was a no-op; a `NodeAIFailure` (F3) when the
    ///   authorship FM produced nothing, so the tray's generate can say WHY.
    ///   `@discardableResult` — every unsolicited caller ignores it.
    @discardableResult
    func processNodeWithAI(nodeID: String,
                           suppressTagSheet: Bool = false,
                           forceCorpusAware: Bool? = nil,
                           needsAuthorship: Bool = true,
                           needsSubstrate: Bool = true,
                           solicited: Bool = false,
                           authoredOnly: Bool = false,
                           // Brief BI — the RESOLVED posture (was the `AuthorshipPosture.current`
                           // constant read inside). Defaults to `.propose` (authoring / background);
                           // capture-Done callers pass `.resolve(for: .committedCapture, setting:)`.
                           posture: AuthorshipPosture = .propose,
                           aspects: Set<Proposal.Kind> = [.title, .summary]) async -> NodeAIFailure? {
        #if DEBUG
        if Self.debugHoldsEnrichment(nodeID) { return nil }
        #endif
        print("[AI] processNodeWithAI called for \(nodeID) suppressTagSheet=\(suppressTagSheet) needsAuthorship=\(needsAuthorship) needsSubstrate=\(needsSubstrate) solicited=\(solicited)")
        // GAP 27 shape at the caller layer: DON'T bail here when FM is absent. `processNode` and
        // `runSubstratePipeline` route through ModelRouter, whose `.local` branch (the
        // on-device model) needs no Apple Intelligence — so a user without it who opted into
        // the local model must reach it. FM-availability is now enforced INSIDE the routed calls (which
        // return .unavailable / model_unavailable when FM is the resolved provider and absent).
        // live-15 (1) — a document is named from its OWN text. Extraction is started by the screen that shows the
        // document, so naming used to run before the text existed and the model saw only the file name (T: an 11-page
        // PDF titled from 22 characters). Finish any never-attempted extraction first (bounded by the service's own
        // timeout); a file with no extractable text still names from what the entry has.
        await extractPendingDocuments(nodeID: nodeID)
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return nil }

        let currentTags = tags
        let aiSvc = AIService()
        // ★ The freshness key for anything this pass produces: a hash of the content
        // the model is actually GIVEN on this call. Captured from `node` (the entry
        // read) BEFORE any FM work — deliberately not from the fresh re-read taken
        // afterwards. If the user types during the multi-second FM window, the
        // proposal that comes back genuinely describes the OLDER text, so it must be
        // stamped with the older hash and read as stale on the next pass. Stamping
        // the current hash would freeze a proposal that no longer matches the note.
        // (Same key the card catalog uses — one notion of "the content moved".)
        let promptContentHash = cardContentHash(for: node)

        // Brief CG — THIN-CONTENT GUARD. Below a floor of meaningful content there is nothing to
        // summarise, so a summary can only be invented (T: a 16-char link title "Lindyn Sectional"
        // spawned a hallucinated "A note about the value of time and resources…"). Author the TITLE
        // only and leave the summary EMPTY — never invent one. Applies to EVERY naming path (all
        // authored passes funnel through here), not just links. A title legitimately restates a few
        // words, so only the summary is gated. The substrate/folksonomy pass (search) is unaffected.
        let meaningfulContentLen = extractNodeContent(node).count
        let suppressSummary = meaningfulContentLen < Self.minSummaryContentChars
        if suppressSummary {
            print("[AI] thin content (\(meaningfulContentLen) < \(Self.minSummaryContentChars)) — title only, summary suppressed for \(nodeID)")
        }
        // live-15 (1) — …and with nothing the user wrote either (a document with no extractable text, so only its file
        // name; a short caption), there is nothing to name from: the model invents (T's PDF got a title echoing the
        // prompt's own example). Title and summary are then BOTH withheld — never a title without its summary here.
        // Empty content is not this case: it keeps the `.noContent` path (the late-OG link author, BP3).
        let withholdNaming = suppressSummary && meaningfulContentLen > 0
            && AIService.classifyContent(from: node).authored.isEmpty
        if withholdNaming {
            print("[AI] thin derived-only content (\(meaningfulContentLen) chars, nothing written by the user) — title and summary withheld for \(nodeID)")
        }

        // SB126 Stage 2 — corpus-aware tagging path. Behind a feature flag so
        // legacy processNode stays bit-identical until validation phases A–G
        // sign off. Computes a node embedding, builds a deterministic context
        // window (top-K neighborhood digests + top-N tag digests), and runs a
        // single FM call producing all per-node fields plus an FM-suggested
        // neighborhood id.
        // The corpus-aware path is FM-only (own LanguageModelSession) AND DEBUG-dormant
        // (default-false flag, unreachable in Release).
        let useCorpusAware: Bool
        useCorpusAware = forceCorpusAware ?? FeatureFlags.useCorpusAwareTagging
        // ★★ WHICH GATE GOVERNS WHAT — read this before adding a third.
        // There are TWO overlapping controls here, and the fact that one of them sat
        // unread for a whole arc is how the eager pass came to re-run both FM calls at
        // every typing pause (2026-09-16). Stated plainly so the next reader doesn't
        // have to reconstruct it:
        //
        //   `needsAuthorship` / `needsSubstrate`  — SHOULD this work happen at all?
        //       Answered by `EnrichmentGate` from the node's own state (has an offer
        //       already been made for this content; is the substrate still current).
        //       Both default TRUE, so every caller that doesn't ask the gate keeps
        //       exactly its old behaviour.
        //
        //   `aspects`  — WHICH authored fields may this pass touch?
        //       The tray's per-row "Suggest another" passes a SINGLE aspect so
        //       regenerating a title can't overwrite the summary (T, 2026-08-14), and
        //       a single aspect also withholds the substrate so the tag tiers hold
        //       still. It is a SCOPE, never a should-we.
        //
        // They compose; they do not substitute for each other. `needsAuthorship` says
        // whether to call the model, `aspects` says what the answer is allowed to
        // touch. A pass with `needsAuthorship: false` makes no authorship FM call and
        // records no proposal, whatever `aspects` says.
        let nodeEmbedding: [Float]? = (needsAuthorship && useCorpusAware) ? computeNodeEmbedding(for: node) : nil
        let result: NodeAIOutput?
        // live-20 (1) — why naming produced nothing, returned at the END: the tags + search pass below still runs.
        // (It used to return here, so an entry Apple Intelligence declined never got tags or search vectors.)
        var namingFailure: NodeAIFailure?
        if needsAuthorship, withholdNaming {
            result = nil
        } else if needsAuthorship {
            var aiOutcome: NodeAIOutcome
            bug17Log.notice("FM-RAN node=\(nodeID, privacy: .public) path=\(useCorpusAware ? "corpusAware" : "legacy", privacy: .public) suppressTagSheet=\(suppressTagSheet)")
            if useCorpusAware {
                let neighborhoodDigests = prefilterNeighborhoods(for: node, nodeEmbedding: nodeEmbedding, K: 5)
                let tagDigests = topTagsForProcessNode(N: 12)
                let vocabulary = currentTags.map { $0.name }
                print("[AI][SB126] Corpus-aware path for \(nodeID): \(neighborhoodDigests.count) neighborhoods, \(tagDigests.count) tag digests")
                aiOutcome = await aiSvc.processNodeCorpusAware(
                    node: node,
                    neighborhoodDigests: neighborhoodDigests,
                    tagDigests: tagDigests,
                    fullVocabulary: vocabulary,
                    authoredOnly: authoredOnly
                )
            } else {
                aiOutcome = await aiSvc.processNode(node, tagVocabulary: currentTags, authoredOnly: authoredOnly)
            }
            // #1 (duplicate-content miss) — the corpus-aware prompt embeds the top NEIGHBORHOODS, so a
            // near/exact-duplicate entry (carrying the same text) can bloat it past the FM's context
            // window and the call FAILS → no proposal, even though naming THIS idea is perfectly fine.
            // Identical text in two entries is legitimate; each must get its own ghosts. On any
            // corpus-aware FAILURE, retry with the CORPUS-FREE legacy prompt (it names only THIS node's
            // content — nothing about the rest of the corpus), so the proposal records regardless of
            // what else exists. A GENUINE content refusal fails this too → falls through to CD5's
            // refusal surface, unchanged. (`processNode` guards FM internally; safe on any OS.)
            if useCorpusAware, case .failure = aiOutcome {
                aiOutcome = await aiSvc.processNode(node, tagVocabulary: currentTags, authoredOnly: authoredOnly)
            }
            // F3 — a failed authorship call no longer collapses into a bare nil: the
            // reason travels back so the tray can say which one it was.
            switch aiOutcome {
            case .success(let r):
                result = r
                bug17Log.notice("FM-RETURNED node=\(nodeID, privacy: .public) ok summaryLen=\(r.summary.count) titleLen=\(r.title.count)")
            case .failure(let reason):
                result = nil
                namingFailure = reason
                bug17Log.notice("FM-RETURNED node=\(nodeID, privacy: .public) FAILED reason=\(String(describing: reason), privacy: .public)")
                // live-21 (0) — a DECLINE (Apple Intelligence refused, no on-device model took over) follows B1 like every
                // other failure: under auto-naming its first words become its title (T, 2026-10-16). The Proposals sheet
                // still says why (the decline line + Open Settings).
                // Fallback title from raw content so the node isn't blank on FM
                // failure. Race-safe read-modify-write; never touches `.items`.
                //
                // THE LEVER — B1 (2026-08-05, T's ruling): the blank-title fill is
                // POSTURE-GATED. Under `.automatic` the SYSTEM is the author, so a rough
                // first-40-chars title beats a nameless node — today's behaviour,
                // unchanged. Under `.propose` / `.off` the promise is that a field the
                // user hasn't authored stays BLANK until they pull the lever, so a
                // refusal must NOT stamp an unrequested mid-content fragment (it merely
                // copies the note's own text up into its title — it duplicates, it does
                // not degrade gracefully). A blank title reads as a deliberate
                // "Untitled" at every list / grid / recents / search surface and as a
                // content-preview label on the canvas — the SAME resting state a
                // *successful* `.propose` capture already has (success proposes, never
                // writes), so failure now matches success instead of contradicting the
                // posture.
                // ★ `"Photo"` / `"Voice note"` are STRUCTURAL media placeholders, not an
                // enrichment fill of a blank field — they upgrade regardless of posture,
                // exactly as before.
                await mutateNode(id: nodeID, origin: .background) { n in
                    let fallback = n.items.compactMap { item -> String? in
                        switch item.type {
                        case .text:          return item.content
                        case .audio, .video: return item.transcript
                        // Brief BP1 — a link falls back to its OG title only, NEVER the raw URL: when
                        // Done beats the OG fetch (`.noContent`) the link contributes nothing here, so
                        // the title stays empty for the ghost / late-OG path to name — no ugly
                        // `https://…` title written at Done.
                        case .link:          return item.title
                        case .image, .document, .imageVideo, .rating, .field, .chats: return nil
                        }
                    }.first(where: { !$0.isEmpty })
                    let mayFillBlank = n.title.isEmpty && posture == .automatic
                    if let fallback, mayFillBlank || n.title == "Photo" || n.title == "Voice note" {
                        n.title = MarkdownPlain.fragmentTitle(fallback)   // live-25 (2): plain, never `**`
                    }
                    n.needsAIProcessing = false
                }
                // Brief BP3 — a committed Done that couldn't author because the content wasn't ready
                // yet (a link whose OG hadn't landed → `.noContent`) records a deferred-intent marker;
                // `applyOGFetch` authors ONCE when the OG arrives. Link-dominant + delegate-on only.
                if posture == .automatic, case .noContent = reason,
                   let n = nodes.first(where: { $0.id == nodeID }),
                   AuthorshipPosture.delegateOn,
                   n.items.contains(where: { $0.type == .link }),
                   AIService.classifyContent(from: n).authored.isEmpty {
                    pendingLinkAuthor.insert(nodeID)
                }
            }
        } else {
            // The gate found a proposal already recorded against this exact content
            // (or the field is user-authored / accepted), so there is nothing to ask
            // the model for. No FM call, no proposal recorded — the existing one is
            // still the current answer.
            result = nil
            bug17Log.notice("FM-SKIPPED node=\(nodeID, privacy: .public) half=authorship reason=already-offered-for-this-content")
            print("[AI] skip authorship FM for \(nodeID) — already offered for this content")
        }

        // ws-card-catalog Change A — the FM/substrate write is the worst clobber
        // offender: its snapshot was previously taken BEFORE two multi-second FM
        // calls and blind-written afterward, erasing any body edit that landed in
        // that window. Fix: run the substrate FM on a throwaway `working` copy
        // (it only needs a Node for content extraction + to receive the substrate
        // fields), then persist via `mutateNode` — a FRESH read — re-applying ONLY
        // the FM-authored fields, with the source gates re-checked against the
        // fresh node. `.items` and every user-owned field come from the fresh read.
        guard var working = nodes.first(where: { $0.id == nodeID }) else { return nil }
        // Substrate (summary + folksonomy → the tag tiers) runs only for a FULL
        // authorship pass. A FOCUSED per-aspect regenerate (the tray's per-row "Suggest
        // another") must NOT disturb the tags, so skip it when only one aspect was asked
        // for. Capture/enrichment callers use the default full set → unchanged.
        let regeneratesAllAuthorship = aspects.contains(.title) && aspects.contains(.summary)
        // Three conditions, three different jobs — see WHICH GATE GOVERNS WHAT above:
        //   substrateOnCapture      — is the feature on at all?
        //   needsSubstrate          — is the existing substrate missing or stale?
        //   regeneratesAllAuthorship— is this a full pass, or a focused per-aspect
        //                             regenerate that must leave the tag tiers alone?
        var substrateDidRun = false
        if FeatureFlags.substrateOnCapture, needsSubstrate, regeneratesAllAuthorship {
            // SB139 Stage 1 — one FM call → summary + folksonomy, then three
            // BGE vectors. Mutates only substrate fields.
            await runSubstratePipeline(on: &working, aiSvc: aiSvc)
            substrateDidRun = true
        } else if FeatureFlags.substrateOnCapture, !needsSubstrate {
            bug17Log.notice("FM-SKIPPED node=\(nodeID, privacy: .public) half=substrate reason=current-for-this-content")
            print("[AI] skip substrate FM for \(nodeID) — current for this content")
        }

        await mutateNode(id: nodeID, origin: .background) { n in
            // THE LEVER — Stage 1 (ws-lever.md § C5). Record a proposal for each
            // model-authored aspect the user hasn't authored, ALONGSIDE the write.
            // `recordProposal` carries the FM-respect gate that used to sit inline
            // here (unchanged: a `.user` title/summary — including a deliberately
            // empty one — is neither proposed to nor written) and, re-checked
            // against the FRESH node, still lets a user edit during the FM window
            // win. It returns whether the posture says to write now; under the
            // Stage-1 default (`.automatic`) that is true whenever the gate passes,
            // so title/summary are written EXACTLY as before — the proposal is
            // purely additive and this stage is invisible on device.
            //
            // ★ sourceEmbedding = the vector THIS substrate pass produced (on the
            // throwaway `working` copy), the same one copied onto `n` below, so
            // Stage 4 can measure how far the node's meaning has drifted from it.
            // Brief BI — `posture` is the resolved parameter (was `AuthorshipPosture.current`).
            let generatedAt = Date()
            let sourceEmbedding = working.contextualContentEmbedding
            // Only the requested aspect(s) are recorded/written — so a per-row
            // regenerate can't overwrite the sibling field (T's 2026-08-14 ruling). The
            // model produced both; the non-requested one is discarded.
            // `result` is nil when the gate skipped the authorship call: no new answer,
            // so nothing to record and the proposal already on the node stands.
            if let result {
                if aspects.contains(.title),
                   n.recordProposal(kind: .title, text: result.title,
                                    currentSource: n.titleSource,
                                    sourceEmbedding: sourceEmbedding,
                                    sourceContentHash: promptContentHash,
                                    posture: posture, generatedAt: generatedAt,
                                    solicited: solicited,
                                    onDeviceAfterDecline: result.namedOnDeviceAfterDecline,
                                    author: result.author) {
                    n.title = result.title
                    n.titleSource = .model
                }
                if !suppressSummary, aspects.contains(.summary),
                   n.recordProposal(kind: .summary, text: result.summary,
                                    currentSource: n.summarySource,
                                    sourceEmbedding: sourceEmbedding,
                                    sourceContentHash: promptContentHash,
                                    posture: posture, generatedAt: generatedAt,
                                    solicited: solicited,
                                    onDeviceAfterDecline: result.namedOnDeviceAfterDecline,
                                    author: result.author) {
                    n.summary = result.summary
                    n.summarySource = .model
                }
            }
            // Brief BO1 — the link-title fill MOVED OUT of this write-back (BM put it here, but
            // the promote-only Done path and the late-OG path both bypass this block — the device
            // bug). Brief BP1 — the link title is now a GHOST (`proposeLinkTitleFromOG` in
            // `applyOGFetch`), committed at Done via `promoteMatchingProposals`. No write here.
            // SB126 Stage 2 — deterministic-prefilter embedding + FM neighborhood
            // guess. No-ops on the legacy path. (mood/domain/tags no longer
            // applied — step 1.)
            if useCorpusAware, let result {
                if let nodeEmbedding {
                    n.contentEmbedding = nodeEmbedding
                }
                if let fmNeighborhood = result.neighborhoodID,
                   corpusIndex.neighborhoods[fmNeighborhood] != nil {
                    n.fmSuggestedNeighborhoodID = fmNeighborhood
                }
            }
            // SB139 Stage 1 — copy the substrate outputs computed on `working`
            // onto the fresh node (the only fields runSubstratePipeline authors).
            // ★ Gated on `substrateDidRun`, not just the feature flag: when the pipeline
            // was skipped, `working` is a plain re-read and copying its substrate back
            // is at best a no-op and at worst clobbers a substrate another task wrote
            // during this call — the ws-card-catalog Change A hazard, one level down.
            if substrateDidRun {
                n.substrateSummary = working.substrateSummary
                n.folksonomy = working.folksonomy
                n.folksonomyAuthor = working.folksonomyAuthor
                n.summaryEmbedding = working.summaryEmbedding
                n.folksonomyEmbedding = working.folksonomyEmbedding
                n.contextualContentEmbedding = working.contextualContentEmbedding
                n.summaryEmbeddingBasis = working.summaryEmbeddingBasis
                n.folksonomyEmbeddingBasis = working.folksonomyEmbeddingBasis
                n.contextualContentEmbeddingBasis = working.contextualContentEmbeddingBasis
                n.embeddingVersion = working.embeddingVersion
                n.embeddingFailureReason = working.embeddingFailureReason
                n.fmErrorDetail = working.fmErrorDetail
                n.substrateContentHash = working.substrateContentHash
            }
            n.needsAIProcessing = false
        }

        // Brief BP1 — the link-title backstop WRITE that used to be here is gone: nothing is
        // authored outside Done, and the link title commits via `promoteMatchingProposals` (the
        // ghost proposal), reached by routing every link Done through `enrichIfNeeded`.

        // BUG 17 instrument — WRITE outcome: did the summary/title gate pass?
        // (summarySource `.user`, even empty, blocks the FM summary — 3876.)
        // tagsEmitted is always NO: the pendingTagSuggestions emission was
        // removed in ws-card-catalog step 1 (see the comment just below).
        // ★ Re-placement is NOT fired here. The map reads the CARD-gist vector, which is built ~500ms
        // later by `embedCardIfNeeded`; the substrate vector this pass writes is a different space
        // the map no longer reads. Re-drift fires at card admission (`cardVectorAdmitted`), the one
        // moment the cache actually holds the node — see `embedCardIfNeeded`.

        if let after = nodes.first(where: { $0.id == nodeID }) {
            bug17Log.notice("WRITE node=\(nodeID, privacy: .public) summaryLen=\(after.summary.count) summarySource=\(String(describing: after.summarySource), privacy: .public) titleLen=\(after.title.count) titleSource=\(String(describing: after.titleSource), privacy: .public) tagsEmitted=NO proposals=\(after.proposals?.count ?? 0)")
        }

        // ws-card-catalog step 1 — with no FM tags produced, the capture-time
        // TagCreationSheet path (pendingTagSuggestions) is unreachable; its
        // emission is removed. `suppressTagSheet` still gates the substrate
        // thread refresh below.

        // SB139 Stage 2 — single-capture path refreshes substrate-driven
        // thread candidates now that this node's substrate is current. The
        // batch-import path suppresses this per-node refresh and triggers
        // one combined refresh at the end of Phase 4 (see batchImportText).
        if !suppressTagSheet {
            refreshSubstrateThreadCandidates()
        }
        // Brief BP1 — a `.automatic` pass is a Done: commit any fresh GHOST (the link-title ghost,
        // an eager summary proposal) into its field now. This is what names the DIRECT
        // `.captureDone` callers (share-extension import) that don't go through `enrichIfNeeded`'s
        // promote. Idempotent — for the `enrichIfNeeded` path the ghost was already promoted, so
        // there's nothing fresh left. The eager `.propose` compose pass never reaches this (it
        // proposes, it doesn't commit).
        if posture == .automatic { await promoteMatchingProposals(nodeID: nodeID) }
        return namingFailure   // F3 — nil: authorship succeeded (proposals recorded / fields written); else why not
    }

    /// One-time migration: re-runs AI processing on nodes that have empty tag
    /// arrays but substantive content. Restores orphans captured during the
    /// pre-`63255a7` tag-filter window and populates `contentEmbedding` on the
    /// corpus-aware path so future Layer-1 routing has the field to read.
    /// Pass-default forces the corpus-aware path regardless of the user flag.
    func reprocessUntaggedNodes(useCorpusAware: Bool = true) async {
        let untagged = nodes.filter { $0.tags.isEmpty }
        let candidates = untagged.filter { hasSubstantiveContent($0) }
        let skipped = untagged.filter { !hasSubstantiveContent($0) }

        print("[Reprocess] Found \(candidates.count) untagged nodes with substantive content (\(skipped.count) thin-content nodes skipped)")
        for thin in skipped {
            print("[Reprocess] Skipping \(thin.id) — thin content")
        }

        reprocessing = ReprocessingState(total: candidates.count, current: 0, tagged: 0, failed: 0, done: false)
        guard !candidates.isEmpty else {
            reprocessing = ReprocessingState(total: 0, current: 0, tagged: 0, failed: 0, done: true)
            print("[Reprocess] Complete: 0 attempted, 0 tagged, 0 refused/failed")
            return
        }

        var taggedCount = 0
        var failedCount = 0

        for (idx, node) in candidates.enumerated() {
            await processNodeWithAI(
                nodeID: node.id,
                suppressTagSheet: true,
                forceCorpusAware: useCorpusAware
            )
            if let post = nodes.first(where: { $0.id == node.id }), !post.tags.isEmpty {
                taggedCount += 1
            } else {
                failedCount += 1
            }
            reprocessing = ReprocessingState(
                total: candidates.count,
                current: idx + 1,
                tagged: taggedCount,
                failed: failedCount,
                done: false
            )
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        print("[Reprocess] Complete: \(candidates.count) attempted, \(taggedCount) tagged, \(failedCount) refused/failed")
        reprocessing = ReprocessingState(
            total: candidates.count,
            current: candidates.count,
            tagged: taggedCount,
            failed: failedCount,
            done: true
        )
    }

    /// SB137 Stage A — populates `contentEmbedding` on nodes that lack it so
    /// the isolate-routing path has a vector to cosine-compare against
    /// neighborhood `descriptionEmbedding`s. Pure NLEmbedding pass: no FM
    /// call, no overwrite of user-curated `title` / `summary` / `mood` /
    /// `domain` / `tags`. After completion, force a neighborhood refresh so
    /// the substrate is exercised immediately.
    func backfillContentEmbeddings() async {
        let candidates = nodes.filter { ($0.contentEmbedding ?? []).isEmpty }
        print("[Backfill] Found \(candidates.count) nodes missing contentEmbedding")

        backfillingEmbeddings = BackfillEmbeddingState(
            total: candidates.count,
            current: 0,
            populated: 0,
            skippedNoContent: 0,
            done: false
        )
        guard !candidates.isEmpty else {
            backfillingEmbeddings = BackfillEmbeddingState(
                total: 0, current: 0, populated: 0, skippedNoContent: 0, done: true
            )
            print("[Backfill] Complete: nothing to do")
            return
        }

        var populated = 0
        var skippedNoContent = 0

        for (idx, node) in candidates.enumerated() {
            if let vec = computeNodeEmbedding(for: node), !vec.isEmpty {
                var updated = node
                updated.contentEmbedding = vec
                await updateNode(updated, origin: .background)
                populated += 1
            } else {
                skippedNoContent += 1
            }
            backfillingEmbeddings = BackfillEmbeddingState(
                total: candidates.count,
                current: idx + 1,
                populated: populated,
                skippedNoContent: skippedNoContent,
                done: false
            )
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        print("[Backfill] Complete: \(candidates.count) attempted, \(populated) populated, \(skippedNoContent) skipped (no embeddable content)")
        backfillingEmbeddings = BackfillEmbeddingState(
            total: candidates.count,
            current: candidates.count,
            populated: populated,
            skippedNoContent: skippedNoContent,
            done: true
        )

        // Force re-cluster against the freshly populated substrate so isolate
        // routing has something to chew on without requiring a relaunch.
        invalidateNeighborhoods()
    }

    // MARK: - Block-level retrieval

    /// Librarian instant-RELATED entry point. Block search over the whole corpus
    /// (no card pre-filter — see `cardNarrowedCandidates`), with sub-threshold
    /// matches dropped so a query with nothing close returns [] → the UI's
    /// "nothing close" state.
    func findRelevantBlocks(query: String, topK: Int = 10) async -> [BlockMatch] {
        guard let qvec = await CardEmbeddingService.shared.embed(query), !qvec.isEmpty else { return [] }
        let candidateIDs = hidingPrivate(nodes).map { $0.id }   // 1.1-C — private entries stay out unless shown
        let matches = await blockEmbedding.findRelevantBlocks(
            queryVector: qvec,
            candidateNodeIDs: candidateIDs,
            topK: topK
        )
        return matches.filter { $0.score >= Self.minRelevanceScore }
    }

    // MARK: - Block embedding backfill (C5)

    /// Walks every node and (re)builds its `blocks.json` sidecar via
    /// `BlockEmbeddingService.rebuild`. Manual dev trigger — the steady-state
    /// path is `saveAndEnqueue`'s debounced enqueue. Idempotent: rebuild
    /// reuses embeddings on `(itemID, sourceHash)` match, so a re-run on an
    /// already-populated corpus is cheap.
    ///
    /// Per-rebuild yields are handled inside the service (5ms between embeds);
    /// this loop adds one more 5ms yield between nodes so a large corpus
    /// doesn't lock the main thread between sidecar writes.
    func backfillBlockEmbeddings() async {
        let start = Date()
        let total = nodes.count
        backfillingBlocks = BackfillBlockEmbeddingState(
            total: total,
            current: 0,
            rebuilt: 0,
            skippedEmbedder: 0,
            done: false
        )
        guard total > 0 else {
            backfillingBlocks = BackfillBlockEmbeddingState(
                total: 0, current: 0, rebuilt: 0, skippedEmbedder: 0, done: true
            )
            lastBlockBackfillDuration = 0
            print("[BlockBackfill] Complete: nothing to do")
            return
        }

        // ws-card-catalog step 3b — `rebuild` now embeds on BGE (via the
        // CardEmbeddingService actor, which lazy-loads its model off-main), NOT
        // NLContextualEmbedding — so the old substrate `ensureLoaded` gate is
        // gone. Per-block embed failures are skipped inside `rebuild`. Idempotent
        // + resumable: the (itemID, sourceHash) reuse map + v2 version check make
        // a re-run a near-no-op, so no completion flag is needed.
        var rebuilt = 0
        for (idx, node) in nodes.enumerated() {
            if Task.isCancelled { break }
            await blockEmbedding.rebuild(node: node)
            rebuilt += 1
            backfillingBlocks = BackfillBlockEmbeddingState(
                total: total,
                current: idx + 1,
                rebuilt: rebuilt,
                skippedEmbedder: 0,
                done: false
            )
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        let duration = Date().timeIntervalSince(start)
        lastBlockBackfillDuration = duration
        print("[BlockBackfill] Complete: \(total) nodes, \(rebuilt) rebuilt, dur=\(String(format: "%.1f", duration))s")
        backfillingBlocks = BackfillBlockEmbeddingState(
            total: total,
            current: total,
            rebuilt: rebuilt,
            skippedEmbedder: 0,
            done: true
        )
    }

    /// ws-card-catalog step 3b — dev readout of block-embedding coverage at the
    /// current embedder version (BGE v2). Loads each sidecar, so it's I/O-heavy —
    /// for the inspect view only.
    func blockStatusSummary() async -> String {
        let total = nodes.count
        var nodesWithV2 = 0
        var totalV2Blocks = 0
        var zeroBlockNodes = 0
        for node in nodes {
            let blocks = (await blockIndex(forNodeID: node.id))?.blocks ?? []
            let v2 = blocks.filter { $0.embedderVersion == BlockEmbeddingService.currentEmbedderVersion }
            if !v2.isEmpty { nodesWithV2 += 1 }
            totalV2Blocks += v2.count
            if blocks.isEmpty { zeroBlockNodes += 1 }
        }
        let dur = lastBlockBackfillDuration.map { String(format: "%.1fs", $0) } ?? "—"
        return "nodes \(nodesWithV2)/\(total) v2 · \(totalV2Blocks) v2 blocks · \(zeroBlockNodes) zero-block · last backfill \(dur)"
    }

    // MARK: - SB139 Stage 1 — substrate pipeline

    /// SB139 Stage 1 cleanup — pre-split, `embedder_error` was overloaded for
    /// both NL embedder load failures (no vectors) and FM `processSubstrate`
    /// non-guardrail failures (content embedding still landed). This walks
    /// existing nodes and relabels the FM-side cases as `fm_error` so the
    /// retry button finds them. Idempotent: re-running on already-migrated
    /// records is a no-op because the symptom (embedder_error + any vector)
    /// can no longer occur under the post-split write path.
    private func migrateEmbedderErrorLabels() {
        var changed: [Node] = []
        for i in nodes.indices {
            guard nodes[i].embeddingFailureReason == "embedder_error" else { continue }
            let hasAnyVector =
                (nodes[i].summaryEmbedding?.isEmpty == false)
                || (nodes[i].folksonomyEmbedding?.isEmpty == false)
                || (nodes[i].contextualContentEmbedding?.isEmpty == false)
            guard hasAnyVector else { continue }
            nodes[i].embeddingFailureReason = "fm_error"
            changed.append(nodes[i])
        }
        guard !changed.isEmpty else { return }
        print("[Substrate] Migrated \(changed.count) embedder_error → fm_error (had vectors)")
        Task {
            for node in changed {
                do { try await saveAndEnqueue(node, origin: .background) }
                catch { print("[Substrate] migration save error: \(error)") }
            }
        }
    }

    /// Runs the substrate FM call + three embeddings on the given node and
    /// mutates it in place. Per the brief:
    /// - Content < 20 chars → skip FM, set `embeddingFailureReason = "thin_content"`.
    ///   Content embedding may still be computed if there's any text at all.
    /// - Guardrail refusal (~4% expected) → set
    ///   `embeddingFailureReason = "guardrail_refused"`. Substrate vectors are
    ///   populated via the legacy-FM fallback chain (legacy summary or title
    ///   + user-provenance tags), not via raw-content embedding. See
    ///   `SubstrateService.legacyFallbackEmbeddings(for:)` and the
    ///   `ws-refused-content-fallback-chain` brief — the prior raw-content
    ///   fallback created a distributional bias between refused and blended
    ///   populations in the UMAP geography.
    /// - FM call non-guardrail failure → `embeddingFailureReason = "fm_error"`.
    ///   Content embedding still attempted; summary/folksonomy nil. The
    ///   legacy fallback is NOT applied here in V1 — `fm_error` is a smaller,
    ///   retry-bounded population and stays on the prior path until the
    ///   retirement workstream lands.
    /// - `NLContextualEmbedding` load failure → `embeddingFailureReason =
    ///   "embedder_error"`. No vectors on the node.
    /// - Success → all three embeddings populated, no failure reason.
    /// `embeddingVersion` is set to the current substrate version regardless
    /// of outcome, so this node won't be re-attempted by backfill until the
    /// version constant bumps.
    // No @available: the substrate FM runs ONLY via `aiSvc.processSubstrate`, routed through
    // ModelRouter (the `.local` branch needs no Apple Intelligence). Touches no FM type directly.
    private func runSubstratePipeline(on node: inout Node, aiSvc: AIService) async {
        let substrate = SubstrateService.shared
        let loaded = await substrate.ensureLoaded()

        let raw = extractNodeContent(node)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        node.embeddingVersion = SubstrateService.currentEmbeddingVersion
        // ★ Stamp the freshness key ONCE, here, before either exit — both the thin
        // path and the full path describe exactly this content. Presence of a
        // substrate says "there is one"; this says "it is still about THIS text",
        // which is the question Done asks (`EnrichmentGate.Moment.committed`).
        node.substrateContentHash = cardContentHash(for: node)

        // Thin content path — skip FM, but still try to embed whatever text
        // exists so similarity has at least the content channel to fall back on.
        if trimmed.count < SubstrateService.thinContentThreshold {
            node.embeddingFailureReason = "thin_content"
            node.fmErrorDetail = nil
            node.substrateSummary = nil
            node.folksonomy = nil
            node.folksonomyAuthor = nil
            node.summaryEmbedding = nil
            node.folksonomyEmbedding = nil
            if loaded, !trimmed.isEmpty, let v = await substrate.embed(trimmed) {
                node.contextualContentEmbedding = v
                node.contextualContentEmbeddingBasis = .content
            } else {
                node.contextualContentEmbedding = nil
                node.contextualContentEmbeddingBasis = nil
            }
            return
        }

        // FM call — produces summary + folksonomy in one structured response.
        let outcome = await aiSvc.processSubstrate(content: raw)
        var failureReason: String? = nil
        var fmErrorDetail: FMErrorDetail? = nil
        var producedSummary: String? = nil
        var producedFolksonomy: [String]? = nil
        var producedAuthor: String? = nil
        switch outcome {
        case .ok(let s, let f, let author):
            producedSummary = s.isEmpty ? nil : s
            producedFolksonomy = f.isEmpty ? nil : f
            producedAuthor = f.isEmpty ? nil : author
        case .guardrailRefused:
            failureReason = "guardrail_refused"
        case .otherError(let detail):
            failureReason = "fm_error"
            fmErrorDetail = detail
            print("[Substrate] FM error on \(node.id): \(detail.errorType) — \(detail.debugDescription ?? "<no debugDescription>")")
        }
        node.substrateSummary = producedSummary
        node.folksonomy = producedFolksonomy
        node.folksonomyAuthor = producedAuthor

        // Embed whichever channels we have text for. Embedder load failure
        // is its own reason and overrides any prior FM-side reason — the
        // node ends up with no vectors at all.
        if !loaded {
            node.embeddingFailureReason = "embedder_error"
            node.fmErrorDetail = nil
            node.summaryEmbedding = nil
            node.folksonomyEmbedding = nil
            node.contextualContentEmbedding = nil
            node.summaryEmbeddingBasis = nil
            node.folksonomyEmbeddingBasis = nil
            node.contextualContentEmbeddingBasis = nil
            return
        }

        // Refused branch: route through the legacy-FM fallback chain. The
        // substrate vectors carry the legacy summary + user-tags signal so
        // refused nodes share a distribution with blended nodes in the UMAP
        // geography. Content embedding is intentionally not populated here
        // — the prior raw-content path is what we're replacing.
        if failureReason == "guardrail_refused" {
            let fallback = await substrate.legacyFallbackEmbeddings(for: node)
            node.summaryEmbedding = fallback.summary
            node.folksonomyEmbedding = fallback.folksonomy
            node.contextualContentEmbedding = nil
            node.summaryEmbeddingBasis = fallback.summary != nil ? .summary : nil
            node.folksonomyEmbeddingBasis = fallback.folksonomy != nil ? .folksonomy : nil
            node.contextualContentEmbeddingBasis = nil
        } else {
            node.summaryEmbedding = await producedSummary.asyncFlatMap { await substrate.embed($0) }
            let folksonomyText = producedFolksonomy?.joined(separator: ", ")
            node.folksonomyEmbedding = await (folksonomyText?.isEmpty == false ? folksonomyText : nil)
                .asyncFlatMap { await substrate.embed($0) }
            node.contextualContentEmbedding = trimmed.isEmpty ? nil : await substrate.embed(trimmed)
            // ★ Tag each channel with the space it was written in. Same embedder now, but DIFFERENT
            // channels — which is the distinction dimension can no longer make.
            node.summaryEmbeddingBasis = node.summaryEmbedding != nil ? .summary : nil
            node.folksonomyEmbeddingBasis = node.folksonomyEmbedding != nil ? .folksonomy : nil
            node.contextualContentEmbeddingBasis = node.contextualContentEmbedding != nil ? .content : nil
        }
        node.embeddingFailureReason = failureReason
        node.fmErrorDetail = fmErrorDetail

        // Bump the post-recompute counter and trigger a recompute when we cross
        // the threshold. Cheap to do inline; no scheduling needed at our corpus size.
        if node.contextualContentEmbedding != nil
            || node.summaryEmbedding != nil
            || node.folksonomyEmbedding != nil {
            substrate.registerNewEmbed()
            if substrate.shouldRecomputeMeans {
                substrate.recomputeMeans(from: nodes)
            }
        }
    }

    /// SB139 Stage 1 — substrate backfill control. Manual trigger, batched.
    /// Targets nodes where `embeddingVersion < currentEmbeddingVersion`
    /// (covers both pre-substrate captures and any future version bump).
    /// `batchSize` defaults to 10 per the brief; pass `Int.max` for a full
    /// corpus run. Recomputes means once at the end so similarity is fresh.
    func backfillSubstrate(batchSize: Int = 10) async {
        let pending = nodes
            .filter { $0.embeddingVersion < SubstrateService.currentEmbeddingVersion }
            .sorted { $0.createdAt < $1.createdAt }
        await runSubstrateBatch(
            label: "SubstrateBackfill",
            pending: pending,
            batchSize: batchSize
        )
    }

    /// SB139 Stage 4b — apply the legacy-FM fallback chain to every node
    /// already marked `guardrail_refused`. Idempotent: re-running produces
    /// the same vectors because the inputs (legacy summary, title, user
    /// tags) are deterministic given the node's current state, and the
    /// failure reason stays `guardrail_refused` so the candidate set is
    /// stable. Skips the FM entirely — no per-node FM call needed since
    /// the legacy artifacts are already on disk.
    ///
    /// Used by the "Backfill refused-node fallback" affordance in
    /// `SubstrateInspectView` to bring the existing refused population onto
    /// the new chain without forcing a full re-capture.
    func backfillRefusedNodesFallback() async {
        let substrate = SubstrateService.shared
        _ = await substrate.ensureLoaded()
        guard substrate.isLoaded else {
            print("[SubstrateRefusedBackfill] embedder unavailable — aborting")
            return
        }

        let pending = nodes.filter { $0.embeddingFailureReason == "guardrail_refused" }
        let total = pending.count
        print("[SubstrateRefusedBackfill] pending=\(total)")

        substrateBackfill = SubstrateBackfillState(
            batchTotal: total, current: 0, succeeded: 0,
            guardrailRefused: 0, thinContent: 0, fmError: 0, embedderError: 0,
            pendingAfter: total, done: false, lastRunAt: nil
        )

        guard total > 0 else {
            substrateBackfill = SubstrateBackfillState(
                batchTotal: 0, current: 0, succeeded: 0,
                guardrailRefused: 0, thinContent: 0, fmError: 0, embedderError: 0,
                pendingAfter: 0, done: true, lastRunAt: Date()
            )
            return
        }

        var processed = 0
        for (idx, node) in pending.enumerated() {
            guard var working = nodes.first(where: { $0.id == node.id }) else { continue }
            let fallback = await substrate.legacyFallbackEmbeddings(for: working)
            working.summaryEmbedding = fallback.summary
            working.folksonomyEmbedding = fallback.folksonomy
            working.contextualContentEmbedding = nil
            working.summaryEmbeddingBasis = fallback.summary != nil ? .summary : nil
            working.folksonomyEmbeddingBasis = fallback.folksonomy != nil ? .folksonomy : nil
            working.contextualContentEmbeddingBasis = nil
            // Preserve `embedding_failure_reason = "guardrail_refused"` as
            // historical provenance — the diagnostic export needs it to
            // group the population for hypothesis-3 validation.
            await updateNode(working, origin: .background)
            processed += 1

            substrateBackfill = SubstrateBackfillState(
                batchTotal: total,
                current: idx + 1,
                succeeded: processed,
                guardrailRefused: total,
                thinContent: 0, fmError: 0, embedderError: 0,
                pendingAfter: max(0, total - (idx + 1)),
                done: false, lastRunAt: nil
            )
        }

        substrate.recomputeMeans(from: nodes)

        substrateBackfill = SubstrateBackfillState(
            batchTotal: total,
            current: total,
            succeeded: processed,
            guardrailRefused: total,
            thinContent: 0, fmError: 0, embedderError: 0,
            pendingAfter: 0,
            done: true, lastRunAt: Date()
        )
        print("[SubstrateRefusedBackfill] complete: \(processed)/\(total) refused nodes re-embedded via legacy fallback")

        refreshSubstrateThreadCandidates()
    }

    /// SB139 Stage 1 — targeted retry for nodes that landed in `fm_error`.
    /// Same loop as `backfillSubstrate` but pre-filters by failure reason so
    /// we don't re-process the 132 healthy nodes. Useful for distinguishing
    /// transient FM unavailability from systematic prompt/schema issues.
    func retrySubstrateFMErrors(batchSize: Int = Int.max) async {
        let pending = nodes
            .filter { $0.embeddingFailureReason == "fm_error" }
            .sorted { $0.createdAt < $1.createdAt }
        await runSubstrateBatch(
            label: "SubstrateRetryFMErrors",
            pending: pending,
            batchSize: batchSize
        )
    }

    /// Shared loop body for backfill and targeted retry. `pending` is the full
    /// candidate set (used for `pendingAfter` accounting); the batch is
    /// `prefix(batchSize)` of that set.
    private func runSubstrateBatch(label: String, pending: [Node], batchSize: Int) async {
        let aiSvc = AIService()
        let substrate = SubstrateService.shared
        _ = await substrate.ensureLoaded()

        let target = Array(pending.prefix(max(0, batchSize)))
        print("[\(label)] pending=\(pending.count) targeting=\(target.count)")

        substrateBackfill = SubstrateBackfillState(
            batchTotal: target.count,
            current: 0,
            succeeded: 0,
            guardrailRefused: 0,
            thinContent: 0,
            fmError: 0,
            embedderError: 0,
            pendingAfter: pending.count,
            done: false,
            lastRunAt: nil
        )

        guard !target.isEmpty else {
            substrateBackfill = SubstrateBackfillState(
                batchTotal: 0, current: 0, succeeded: 0,
                guardrailRefused: 0, thinContent: 0, fmError: 0, embedderError: 0,
                pendingAfter: 0, done: true, lastRunAt: Date()
            )
            return
        }

        var succeeded = 0, refused = 0, thin = 0, fmErrored = 0, embedderErrored = 0

        for (idx, node) in target.enumerated() {
            // Re-fetch from `nodes` so we never overwrite a concurrent update.
            guard var working = nodes.first(where: { $0.id == node.id }) else { continue }
            #if DEBUG
            if Self.debugHoldsEnrichment(node.id) { continue }
            #endif
            await runSubstratePipeline(on: &working, aiSvc: aiSvc)
            await updateNode(working, origin: .background)

            switch working.embeddingFailureReason {
            case "guardrail_refused": refused += 1
            case "thin_content": thin += 1
            case "fm_error": fmErrored += 1
            case "embedder_error": embedderErrored += 1
            case nil: succeeded += 1
            default: break
            }

            substrateBackfill = SubstrateBackfillState(
                batchTotal: target.count,
                current: idx + 1,
                succeeded: succeeded,
                guardrailRefused: refused,
                thinContent: thin,
                fmError: fmErrored,
                embedderError: embedderErrored,
                pendingAfter: max(0, pending.count - (idx + 1)),
                done: false,
                lastRunAt: nil
            )
            // Light back-pressure between FM calls.
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        // Recompute means once after the batch — cheaper than per-node and
        // gives Stage 2 / dev inspect view a consistent reference frame.
        substrate.recomputeMeans(from: nodes)

        substrateBackfill = SubstrateBackfillState(
            batchTotal: target.count,
            current: target.count,
            succeeded: succeeded,
            guardrailRefused: refused,
            thinContent: thin,
            fmError: fmErrored,
            embedderError: embedderErrored,
            pendingAfter: max(0, pending.count - target.count),
            done: true,
            lastRunAt: Date()
        )
        print("[\(label)] complete: \(succeeded) ok, \(refused) refused, \(thin) thin, \(fmErrored) fm_error, \(embedderErrored) embedder_error")

        // SB139 Stage 2 — backfill changed which pairs are rankable; refresh
        // the thread queue against the new substrate state.
        refreshSubstrateThreadCandidates()
    }

    /// Item-level threshold check used by `reprocessUntaggedNodes`. A node
    /// qualifies if at least one item passes the type-specific gate.
    private func hasSubstantiveContent(_ node: Node) -> Bool {
        guard !node.items.isEmpty else { return false }
        for item in node.items {
            switch item.type {
            case .text:
                if let c = item.content, meetsTextThreshold(c) { return true }
            case .audio:
                if let t = item.transcript, meetsTextThreshold(t) { return true }
            case .link:
                if let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                if let url = item.url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            case .image, .video, .document, .imageVideo, .rating, .field, .chats:
                continue
            }
        }
        return false
    }

    private func meetsTextThreshold(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 20 else { return false }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace }).count
        return words >= 4
    }

    /// On launch, process any nodes captured via the share extension (no AI ran at capture time).
    private func scanForUnprocessedNodes() async {
        let unprocessed = nodes.filter { $0.needsAIProcessing }
        for node in unprocessed {
            // Brief BI — a share-extension import is "threw it in and walked away" — the
            // strongest delegate case. Name it under the delegate posture.
            await processNodeWithAI(nodeID: node.id, posture: .captureDone)
        }
    }

    /// Async FM coherence check for nodes deferred by the Router.
    /// Runs in background after import. Updates nodes based on FM verdict:
    /// - Coherent: leave as-is (normal AI processing will happen)
    /// - Incoherent: set needsReview flag for user confirmation
    /// - Model unavailable: treat as pass (don't block)
    private func processDeferredNodesWithFM(nodeIDs: [String]) async {

        print("[FM] Starting FM coherence check for \(nodeIDs.count) deferred nodes")
        let aiSvc = AIService()

        // Process in batches of 10 to avoid overwhelming the model
        let batchSize = 10
        for batchStart in stride(from: 0, to: nodeIDs.count, by: batchSize) {
            let batchEnd = min(batchStart + batchSize, nodeIDs.count)
            let batch = Array(nodeIDs[batchStart..<batchEnd])

            await withTaskGroup(of: (String, Bool?).self) { group in
                for nodeID in batch {
                    group.addTask {
                        // Get node text
                        guard let node = await self.nodes.first(where: { $0.id == nodeID }) else {
                            return (nodeID, nil)
                        }
                        let text = node.countedItems.compactMap { item -> String? in
                            switch item.type {
                            case .text: return item.content
                            case .audio, .video: return item.transcript
                            case .link: return item.title ?? item.url
                            case .image, .document: return item.description
                            // Stage 4.2 — gallery entries have no aggregate
                            // description field; their AI text contribution
                            // is empty (the per-item descriptions land in a
                            // later workstream).
                            case .imageVideo: return nil
                            // Stage 4.8 / 5.1 — Rating and fields are atomic
                            // values, no text contribution to FM coherence.
                            // ws-chat-lane — .chats is a reference (no extraction).
                            case .rating, .field, .chats: return nil
                            }
                        }.filter { !$0.isEmpty }.joined(separator: "\n")

                        guard !text.isEmpty else {
                            return (nodeID, nil)
                        }

                        // Run FM coherence check
                        let result = await aiSvc.checkCoherence(text)
                        return (nodeID, result)
                    }
                }

                // Process results
                for await (nodeID, coherenceResult) in group {
                    guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { continue }
                    var node = nodes[idx]

                    switch coherenceResult {
                    case true:
                        // FM says coherent — leave node as-is, normal AI will process it
                        print("[FM] \(nodeID): COHERENT — keeping in corpus")

                    case false:
                        // FM says incoherent — flag for user review
                        print("[FM] \(nodeID): INCOHERENT — setting needsReview flag")
                        node.needsReview = true
                        await updateNode(node, origin: .background)

                    case nil:
                        // Model unavailable — treat as pass
                        print("[FM] \(nodeID): model unavailable — treating as pass")
                    }
                }
            }
        }

        print("[FM] FM coherence check complete for \(nodeIDs.count) nodes")
    }

    // MARK: - Thread surfacing

    /// SB139 Stage 2 — recompute the substrate-driven thread queue. Runs
    /// against current `nodes` and the in-memory dismissed-pair set.
    /// Deterministic; no FM call. Replaces the FM-driven `analyzeCorpus`
    /// path. Cheap at our corpus size (≤200 nodes ≈ 20K cosines, well under
    /// 100ms), so callers re-run it on each capture / backfill / pull.
    ///
    /// Behavior model: `pendingThreads` is a queue; ContentView shows
    /// `.first`. We replace the queue wholesale so the freshest top-K is
    /// always what surfaces next. Dismiss/pull triggers a refresh that
    /// removes the just-handled pair (dismissal via session set, pull via
    /// the new meta-node landing in `alreadyConnectedPairs`).
    private func refreshSubstrateThreadCandidates() {
        // Brief Z R2 — threads over the corpus ROOM (the sample is a guest).
        let suggestions = SubstrateThreadService.candidates(
            in: corpusRoomNodes,
            dismissedPairKeys: dismissedThreadPairKeys
        )
        // Cap the visible queue. Brief calls for one-at-rest; we keep a
        // small head so the next-best is ready when the user dismisses
        // without paying for another full scan.
        pendingThreads = Array(suggestions.prefix(5))
    }

    /// Accept a thread suggestion — creates a meta-node and updates source node thread arrays.
    func pullThread(_ suggestion: ThreadSuggestion) async {
        pendingThreads.removeAll { $0.id == suggestion.id }

        let sourceNodes = suggestion.nodeIDs.compactMap { id in nodes.first { $0.id == id } }
        let sourceTitles = sourceNodes.map { $0.title }.joined(separator: ", ")
        let unionTags = Array(Set(sourceNodes.compactMap { $0.tags.first }))

        let now = Date()
        let metaNode = Node(
            id: UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            title: suggestion.description,
            summary: "Connected from \(sourceTitles)",
            tags: unionTags,
            mood: nil,
            isMeta: true,
            provenance: suggestion.nodeIDs,
            threads: suggestion.nodeIDs,
            location: nil,
            items: [],
            domain: nil,
            domainConfirmed: false,
            needsAIProcessing: false
        )

        // Place meta-node at centroid of source nodes
        let positions = suggestion.nodeIDs.compactMap { canvasLayout.positions[$0] }
        let centroid: CGPoint
        if positions.isEmpty {
            centroid = CGPoint(x: Double.random(in: -80...80), y: Double.random(in: -80...80))
        } else {
            let cx = positions.map { $0.x }.reduce(0, +) / Double(positions.count)
            let cy = positions.map { $0.y }.reduce(0, +) / Double(positions.count)
            centroid = CGPoint(x: cx + Double.random(in: -25...25), y: cy + Double.random(in: -25...25))
        }

        // Bidirectional: update source nodes' threads arrays
        for nodeID in suggestion.nodeIDs {
            guard var source = nodes.first(where: { $0.id == nodeID }) else { continue }
            if !source.threads.contains(metaNode.id) {
                source.threads.append(metaNode.id)
                await updateNode(source)
            }
        }

        await addNode(metaNode, position: centroid)

        // SB139 Stage 2 — the just-pulled pair now lands in
        // `alreadyConnectedPairs` (via the new meta-node's provenance), so a
        // refresh drops it from the queue and surfaces the next candidate.
        refreshSubstrateThreadCandidates()
    }

    /// Dismiss a thread suggestion. Per the SB139 Stage 2 brief, dismissal
    /// is one-time: the surface card is removed, the pair key is added to
    /// the session-only dismissed set so the same pair won't reappear in
    /// this session, but the candidate stays in the pool and may surface
    /// again after relaunch.
    func dismissThread(_ suggestion: ThreadSuggestion) {
        if suggestion.nodeIDs.count == 2 {
            let key = SubstrateThreadService.pairKey(suggestion.nodeIDs[0], suggestion.nodeIDs[1])
            dismissedThreadPairKeys.insert(key)
        }
        pendingThreads.removeAll { $0.id == suggestion.id }
    }

    /// Promote a meta-node to a true node. Irreversible.
    func promoteMetaNode(nodeID: String) async {
        guard var node = nodes.first(where: { $0.id == nodeID }), node.isMeta else { return }
        node.isMeta = false
        node.provenance = nil
        node.updatedAt = Date()
        await updateNode(node)
    }

    // MARK: - Share extension inbox import

    /// Reads nodes staged by the share extension in the App Group container and imports them.
    /// Brief CG — re-import the App Group share inbox on FOREGROUND (not just boot). The audit found
    /// import was boot-only, so a share taken while AirPad was suspended didn't appear until a cold
    /// relaunch. `importFromAppGroupInbox` is id-dedup-guarded + removes each record it consumes, so
    /// re-running it is safe + idempotent. Called from `AirPadApp`'s scenePhase → `.active`.
    func refreshShareInbox() async {
        await importFromAppGroupInbox()
    }

    /// 1.1-C (C1) — the share sheet's "Existing entry" list (`ShareIndex` in the App Group): the user's own entries,
    /// newest first, names only (private ones flagged; the sheet hides them unless unlocked). Written when AirPad goes
    /// to the background, which is when a share from another app can happen.
    func writeShareIndex() {
        let entries = userNodesIncludingPrivate.filter { !$0.isMeta }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(ShareIndex.limit)
            .map { n in
                let name = n.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return ShareIndex.Entry(id: n.id, title: name.isEmpty ? (n.untitledDisplayText ?? "Untitled") : name,
                                        updatedAt: n.updatedAt, isPrivate: n.isPrivate)
            }
        ShareIndex(entries: Array(entries)).save()
    }

    /// 1.1-C (C1) — a share added to an existing entry: copy its staged files into that entry, append the items (in
    /// share order, after what's there), then the same follow-ups an import gets (audio transcripts, a link's page).
    /// The entry keeps its title and summary. A target that no longer exists → the share becomes a new entry instead.
    /// ★ Review round 4 — returns whether the record was applied (its entry saved, every file copied, its items added);
    /// `applied` runs at that moment, BEFORE the enrichment tail (naming, a link's page, a transcript), so a stop during
    /// the tail can't apply the record twice. A new entry for a missing target takes the record folder's id (stable per
    /// record): a retry finds the entry it already saved instead of making another.
    /// `partialFilesOK` (a drop into an open entry): there is no record to keep for a later pass (the drop's temporary
    /// folder goes when the drop ends), so a file that can't be copied must not cost the rest: append anyway, as before.
    @discardableResult
    private func importShareAppend(_ rec: ShareAppendRecord, from dir: URL, partialFilesOK: Bool = false,
                                   applied: (() -> Void)? = nil) async -> Bool {
        #if DEBUG
        let old = ChatSession.debugFx3Review4Old   // the control: the code of 81874a9a (and f7096bf0)
        #else
        let old = false
        #endif
        let itemsDir = dir.appendingPathComponent("items")
        func copyFiles(to nodeID: String) async -> Bool {
            var all = true
            for f in (try? FileManager.default.contentsOfDirectory(at: itemsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "DebugFailItemCopy") { all = false; continue }   // the matrix's failed-copy row
                #endif
                do { try await service.saveItemFile(nodeID: nodeID, itemID: f.deletingPathExtension().lastPathComponent,
                                                     sourceURL: f, fileExtension: f.pathExtension) }
                catch { all = false }
            }
            return all || old || partialFilesOK
        }
        guard nodes.contains(where: { $0.id == rec.target }) else {
            let now = Date()
            let id = old ? UUID().uuidString : (UUID(uuidString: dir.lastPathComponent)?.uuidString ?? UUID().uuidString)
            if !nodes.contains(where: { $0.id == id }) {
                let node = Node(id: id, createdAt: now, updatedAt: now, title: "", summary: "", tags: [], mood: nil,
                                isMeta: false, provenance: nil, threads: [], location: nil, items: rec.items, domain: nil,
                                domainConfirmed: false, needsAIProcessing: true)
                do { try await saveAndEnqueue(node) } catch { return false }
                let copied = await copyFiles(to: id)
                nodes.insert(node, at: 0)
                guard copied else { return false }
            } else {
                guard await copyFiles(to: id) else { return false }   // saved by an earlier try: its files only
            }
            if !old { applied?() }
            await enrichIfNeeded(nodeID: id, at: .committed)
            await fetchAndApplyOGForImportedLinks(nodeID: id)
            if old { applied?() }
            return true
        }
        guard await copyFiles(to: rec.target) else { return false }   // nothing added: the record stays for the next pass
        await appendSharedItems(rec.items, to: rec.target)
        if !old { applied?() }
        await transcribeImportedAudio(nodeID: rec.target)
        await fetchAndApplyOGForImportedLinks(nodeID: rec.target)
        if old { applied?() }
        return true
    }

    /// Mac fix-up X9 (T, iPhone: sharing a link into an existing entry always made a NEW Link item and an EMPTY Note) —
    /// what a share or a drop adds to an existing entry. A link goes into the entry's Link item (the last one if there
    /// are several; `appendLinkItem` also fetches its page); the entry gets a new Link item only when it has none.
    /// Text the share carries (a page title, a selection) becomes a Note; empty text never does. Everything else is
    /// appended in share order, as before.
    func appendSharedItems(_ items: [NodeItem], to target: String) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ShareAppendLegacyForControl") {   // X9 positive control: as before
            await mutateNode(id: target) { n in n.items.append(contentsOf: items); n.updatedAt = Date() }
            return
        }
        #endif
        let sharedURLs = Set(items.compactMap { $0.type == .link ? $0.url?.trimmingCharacters(in: .whitespacesAndNewlines) : nil })
        let kept = items.filter {   // no empty Note, and no Note that only repeats the shared link
            $0.type != .text || (AIService.meaningfulText($0.content) != nil
                && !sharedURLs.contains(($0.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let isBareLink = { (i: NodeItem) in i.type == .link && !(i.url ?? "").isEmpty && (i.linkItems ?? []).isEmpty }
        let others = kept.filter { !isBareLink($0) }
        let links = kept.filter(isBareLink)
        if !others.isEmpty {
            await mutateNode(id: target) { n in
                let upgraded = upgradeAppendedItems(others, after: n)   // sweep 1 · N1: current item shape
                n.items.append(contentsOf: upgraded)
                n.updatedAt = Date()
            }
        }
        guard let first = links.first else { return }
        var container = nodes.first { $0.id == target }?.items.last { $0.type == .link }?.id
        var rest = links[...]
        if container == nil {   // no Link item yet: the first link becomes it
            await mutateNode(id: target) { n in
                n.items.append(first)
                n.updatedAt = Date()
            }
            container = first.id
            rest = rest.dropFirst()
        }
        for link in rest {
            await appendLinkItem(toEntryID: container!, nodeID: target, url: link.url ?? "")
        }
    }

    /// ★ Review round 3 — the import passes run one at a time in this process (load()'s two and the foreground's ran at
    /// once, and both applied one record: a shared photo landed with no picture). A pass asked while one runs waits for it,
    /// then runs (so a share that arrived meanwhile is seen). A record is applied, then removed only once its entry is saved
    /// and its files copied: a stop part-way leaves it, and the next pass applies it again. (Replaces the claim renames of
    /// a049a3e1…7b418a19.)
    @ObservationIgnored private var inboxImportTail: Task<Void, Never>?
    private func importFromAppGroupInbox() async {
        #if DEBUG
        if ChatSession.debugFx3Review3Old { await importFromAppGroupInboxPass(); return }   // the control: passes at once
        #endif
        let previous = inboxImportTail
        let pass = Task { @MainActor [weak self] in
            await previous?.value
            await self?.importFromAppGroupInboxPass()
        }
        inboxImportTail = pass
        await pass.value
    }

    private func importFromAppGroupInboxPass() async {
        guard let groupContainer = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.doctorpresident.airpad"
        ) else { return }

        let inbox = groupContainer.appendingPathComponent("AirPad/inbox")
        Self.putBackOldClaims(in: inbox)
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return }
        guard !dirs.isEmpty else { return }
        // No library folder yet (a cold launch's foreground pass can come before `setup`): nothing is applied, the records
        // wait for a later pass (load() runs two once the library is open).
        #if DEBUG
        let hasRoot = await service.hasLibraryRoot()
        let rootKnown = ChatSession.debugFx3Review3Old || hasRoot
        #else
        let rootKnown = await service.hasLibraryRoot()
        #endif
        guard rootKnown else {
            print("[ShareInbox] the library isn't open yet: \(dirs.count) share(s) wait")
            return
        }
        // 1.0r S0 — shares wait in the inbox (untouched) while the library is newer than this build. This runs
        // before the load, so check the entries' versions first when there is something to import.
        await service.scanForNewerEntries()
        if LibraryFormatGuard.isReadOnly {
            noteNewerFormat(refused: true)
            print("[FormatGuard] \(dirs.count) share(s) held in the inbox — library is newer than this build")
            return
        }

        var importedIDs: [String] = []
        for dir in dirs {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }

            // 1.1-C (C1) — "Save to: Existing entry": the share adds its items to an entry already in the Library.
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(ShareAppendRecord.fileName).path) {
                guard libraryLoaded else { continue }   // its entry isn't in memory yet: the post-load pass applies it
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(ShareAppendRecord.fileName)),
                      let rec = try? JSONDecoder.airPad.decode(ShareAppendRecord.self, from: data) else {
                    try? FileManager.default.removeItem(at: dir)   // a record that can't be read can never be applied
                    continue
                }
                // ★ Review round 4 — removed only once applied (saved, files copied, items added), before the enrichment tail.
                let recordDir = dir
                let done = await importShareAppend(rec, from: dir) { try? FileManager.default.removeItem(at: recordDir) }
                #if DEBUG
                if ChatSession.debugFx3Review4Old, !done { try? FileManager.default.removeItem(at: dir) }   // the control: removed however it ended
                #endif
                continue
            }

            let nodeFile = dir.appendingPathComponent("node.json")
            guard let data = try? Data(contentsOf: nodeFile),
                  let node = try? JSONDecoder.airPad.decode(Node.self, from: data) else {
                // 1.1-C (C1) — a share sheet left open (or killed) stages files with no record yet; after a day it's
                // abandoned.
                if !FileManager.default.fileExists(atPath: nodeFile.path),
                   let made = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                   Date().timeIntervalSince(made) > 86_400 { try? FileManager.default.removeItem(at: dir) }
                continue
            }

            // The media files staged alongside the node JSON; true when every one was copied.
            let itemsDir = dir.appendingPathComponent("items")
            func copyMedia() async -> Bool {
                guard let mediaFiles = try? FileManager.default.contentsOfDirectory(
                    at: itemsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                ) else { return true }
                var all = true
                for mediaFile in mediaFiles {
                    let itemID = mediaFile.deletingPathExtension().lastPathComponent
                    let ext = mediaFile.pathExtension
                    do { try await service.saveItemFile(nodeID: node.id, itemID: itemID, sourceURL: mediaFile, fileExtension: ext) }
                    catch { all = false }
                }
                return all
            }

            // Already saved — by an earlier pass, or by a launch stopped before it removed this record (in memory, or on
            // disk: the launch pass runs before the library is in memory). Only its files are copied (the same files): no
            // second entry, and the entry as saved since (named in the background, edited) is not saved again.
            #if DEBUG
            let diskCheck = !ChatSession.debugFx3Review3Old
            #else
            let diskCheck = true
            #endif
            var saved = nodes.contains(where: { $0.id == node.id })
            if !saved, diskCheck { saved = await service.fileState(id: node.id) != .missing }
            if saved {
                if await copyMedia() { try? FileManager.default.removeItem(at: dir) }
                continue
            }

            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] Inbox import error: \(error)")
                continue   // the record stays: the next pass tries again
            }
            if await copyMedia() { try? FileManager.default.removeItem(at: dir) }   // removed once saved and copied
            nodes.insert(node, at: 0)
            importedIDs.append(node.id)
        }

        await finishImportedShares(importedIDs)
    }

    /// Dev Simulators only (no TestFlight build had them): folders the claim renames of a049a3e1…7b418a19 left hidden
    /// (`.claimed-<record>`, `.claimed.<launch>[.a<n>].<record>`, `.parked.<record>`) go back to their record's name once.
    nonisolated static func putBackOldClaims(in inbox: URL) {
        guard let all = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return }
        for url in all {
            let name = url.lastPathComponent
            let record: String
            if name.hasPrefix(".claimed-") { record = String(name.dropFirst(".claimed-".count)) }
            else if name.hasPrefix(".claimed.") || name.hasPrefix(".parked."), let dot = name.lastIndex(of: ".") { record = String(name[name.index(after: dot)...]) }
            else { continue }
            guard !record.isEmpty else { continue }
            try? FileManager.default.moveItem(at: url, to: inbox.appendingPathComponent(record))
        }
    }

    /// The follow-ups every imported share gets (Brief CG): gallery, audio transcript, naming, a link's page.
    /// Mac batch C4: shared with the drag-and-drop import.
    private func finishImportedShares(_ importedIDs: [String]) async {
        // Brief CG (CG3) — NAME each imported share via the app's proven path. The share extension can't
        // run the model (FM is iOS-26-only + untested in-extension; MLX is infeasible in the ~20 MB
        // extension heap — CG0 audit), so it stages a bare/placeholder-titled node and the APP names it
        // here under `.committedCapture` — exactly the Done-delegate path (promote a matching proposal or
        // author title+summary, with the CD corpus-free retry when a duplicate neighbour blanks the
        // title). A link already carries its page title from share time, so the gate no-ops it. Done
        // AFTER the import loop so file I/O for all records finishes first.
        for id in importedIDs {
            // Brief CG — converge the imported share on the SAME in-app paths before naming:
            //  (1) collapse a multi-photo/video share into ONE `.imageVideo` gallery entry,
            //  (2) transcribe any shared audio (the voice-capture path) so naming has its words,
            //  (3) name on the path that matches the content — the photo path (`runImageOCR` →
            //      `nameAnalyzedPhotoNode`: OCR-named or a dated "Photos · <date>" fallback) for an
            //      image/video entry, else the normal `.committed` gate (links, text, audio, docs).
            await coalesceImportedGallery(nodeID: id)
            await transcribeImportedAudio(nodeID: id)
            if nodes.first(where: { $0.id == id })?.items.contains(where: { $0.type == .imageVideo }) == true {
                await runImageOCR(nodeID: id)
            } else {
                await enrichIfNeeded(nodeID: id, at: .committed)
            }
            //  (4) fetch a link's OG EAGERLY on import (not lazily on first card render) so a shared
            //      link is page-titled + summarised in Recents without being opened. For a bare link
            //      this runs AFTER the `.noContent` enrich above set `pendingLinkAuthor`, so
            //      `applyOGFetch` re-authors from the page title in the same import pass.
            await fetchAndApplyOGForImportedLinks(nodeID: id)
        }
    }

    // MARK: - Mac batch C4 — drag and drop in
    /// E fix-up 6 (M6) [T ruled 2026-11-18 "Hover"] — a drop onto an open entry, by where it lands: INTO one of its
    /// items when everything dropped fits that item (images / videos → a gallery, files → a documents item, web links →
    /// a Link item; added at its end), or as new items at a gap between items. Anything else keeps
    /// `importDrop(appendTo:)` (new items at the end). Returns what the drop added, for its undo.
    enum EntryDropPlacement: Equatable { case into(itemID: String), at(index: Int) }
    enum EntryDropKind: Equatable { case media, document, link, other }

    struct EntryDropUndo {
        let nodeID: String
        var gallery: [(entry: String, id: String)] = []
        var documents: [(entry: String, id: String)] = []
        var links: [(entry: String, id: String)] = []
        var newItems: [String] = []
        /// Sweep 1 · N5 — what went into which existing item ("2 photos", "Gallery"), for the note.
        var placed: [(what: String, item: String)] = []
        /// "Added 1 photo to Gallery · 1 PDF to Documents · 1 new item".
        var summary: String {
            var parts = placed.map { "\($0.what) to \($0.item)" }
            if !newItems.isEmpty { parts.append(newItems.count == 1 ? "1 new item" : "\(newItems.count) new items") }
            return parts.isEmpty ? "" : "Added " + parts.joined(separator: " · ")
        }
    }

    /// What a dragged provider becomes, in `ShareItemLoader.loadItem`'s order (movie → audio → image → URL → …).
    nonisolated static func entryDropKind(_ p: NSItemProvider) -> EntryDropKind {
        if isTextFile(p) { return .other }
        if p.hasItemConformingToTypeIdentifier(UTType.movie.identifier) { return .media }
        if p.hasItemConformingToTypeIdentifier(UTType.audio.identifier) { return .other }
        if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) { return .media }
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .document }
        if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) { return .link }
        if p.hasItemConformingToTypeIdentifier(UTType.html.identifier) || p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { return .other }
        if p.hasItemConformingToTypeIdentifier(UTType.data.identifier) { return .document }
        return .other
    }

    /// The kind an existing item takes, or nil (notes, voice, ratings… take no drop of their own).
    nonisolated static func entryDropKind(of item: NodeItem) -> EntryDropKind? {
        switch item.type {
        case .imageVideo: return .media
        case .document: return .document
        case .link: return .link
        default: return nil
        }
    }

    /// Sweep 1 · N5 — some of the drag fits `item` (a hovered item takes what fits; the rest sorts).
    nonisolated static func entryDropFits(_ providers: [NSItemProvider], into item: NodeItem) -> Bool {
        guard let want = entryDropKind(of: item), !providers.isEmpty else { return false }
        return providers.contains { entryDropKind($0) == want }
    }

    /// Sweep 1 · N5 [T ruled "Sort"] — a drop into an open entry is SORTED by type: each file goes to the existing item that
    /// takes its type (photos / videos → the gallery, files → the documents item, web links → the Link item); a hovered
    /// item takes what fits first. A type with no such item becomes a new item at the gap it was dropped on (else at the
    /// end), as does anything no item takes (text, audio). When two items of the same kind could take it and none is
    /// hovered, `choose` asks (the item's id, nil = a new item, `entryDropCancel` = don't add these). The undo record also
    /// says what went where (the note).
    static let entryDropCancel = "\u{1}cancel"
    func dropIntoEntry(_ providers: [NSItemProvider], nodeID: String, placement: EntryDropPlacement,
                       choose: (@MainActor (EntryDropKind, [NodeItem]) async -> String?)? = nil) async -> EntryDropUndo? {
        guard !providers.isEmpty, !LibraryFormatGuard.isReadOnly, let node = nodes.first(where: { $0.id == nodeID }) else { return nil }
        var undo = EntryDropUndo(nodeID: nodeID)
        var byKind: [EntryDropKind: [NSItemProvider]] = [:]
        for p in providers { byKind[Self.entryDropKind(p), default: []].append(p) }
        var newProviders = byKind[.other] ?? []
        for kind in [EntryDropKind.media, .document, .link] {
            guard let ps = byKind[kind], !ps.isEmpty else { continue }
            var target: NodeItem?
            if case .into(let itemID) = placement, let hovered = node.items.first(where: { $0.id == itemID }),
               Self.entryDropKind(of: hovered) == kind {
                target = hovered
            } else {
                let candidates = node.items.filter { Self.entryDropKind(of: $0) == kind }
                if candidates.count == 1 { target = candidates[0] }
                else if candidates.count > 1 {
                    let picked = await choose?(kind, candidates)
                    if picked == Self.entryDropCancel { continue }   // sweep 1 · proof 6: Cancel added a new item
                    target = picked.flatMap { id in candidates.first { $0.id == id } }
                }
            }
            if let target { await addDrop(ps, kind: kind, into: target, nodeID: nodeID, undo: &undo) } else { newProviders += ps }
        }
        guard !newProviders.isEmpty else { return undo }
        // New items (today's drop path), then moved to the gap they were dropped on.
        let before = Set((nodes.first { $0.id == nodeID }?.items ?? []).map(\.id))
        _ = await importDrop(newProviders, appendTo: nodeID)
        let added = (nodes.first { $0.id == nodeID }?.items ?? []).filter { !before.contains($0.id) }.map(\.id)
        undo.newItems = added
        // Past the last item (`.at(index: .max)` = "not here: at the end") they're already where they go.
        if case .at(let index) = placement, index < node.items.count {
            for (k, id) in added.enumerated() {
                guard let items = nodes.first(where: { $0.id == nodeID })?.items,
                      let from = items.firstIndex(where: { $0.id == id }) else { continue }
                let to = min(max(0, index + k), items.count - 1)
                if from != to { await moveEntry(nodeID: nodeID, from: from, to: to) }
            }
        }
        return undo
    }

    /// Adds `providers` (all of `kind`) at the end of the existing item `target`.
    private func addDrop(_ providers: [NSItemProvider], kind: EntryDropKind, into target: NodeItem, nodeID: String,
                         undo: inout EntryDropUndo) async {
        let itemID = target.id
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("drop-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: inbox) }
        let now = Date()
        var loaded: [NodeItem] = []
        for p in providers {
            if let item = await withCheckedContinuation({ (c: CheckedContinuation<NodeItem?, Never>) in
                ShareItemLoader.loadItem(from: p, nodeID: nodeID, now: now, inbox: inbox) { c.resume(returning: $0) }
            }) { loaded.append(item) }
        }
        let staged = { (i: NodeItem) -> URL? in i.file.map { inbox.appendingPathComponent(nodeID).appendingPathComponent($0) } }
        let name = target.displayName ?? target.type.defaultDisplayName
        switch kind {
        case .media:
            let pending = loaded.compactMap { i -> PendingMediaItem? in
                guard let url = staged(i) else { return nil }
                return PendingMediaItem(itemID: i.id, mediaType: i.type == .video ? .video : .image, sourceURL: url,
                                        fileExtension: url.pathExtension, originalName: i.originalName)
            }
            await appendMediaItems(toEntryID: itemID, nodeID: nodeID, mediaItems: pending)
            undo.gallery += pending.map { (itemID, $0.itemID) }
            let videos = pending.filter { $0.mediaType == .video }.count, photos = pending.count - videos
            if photos > 0 { undo.placed.append((photos == 1 ? "1 photo" : "\(photos) photos", name)) }
            if videos > 0 { undo.placed.append((videos == 1 ? "1 video" : "\(videos) videos", name)) }
        case .document:
            // The staged copy is `<uuid>.<ext>`; hand over the file under its real name (the item keeps that name).
            var urls: [URL] = []
            for i in loaded {
                guard let url = staged(i) else { continue }
                let real = DocumentNaming.storedName(i.description)
                guard !real.isEmpty else { urls.append(url); continue }
                let dir = inbox.appendingPathComponent("named-\(i.id)")
                let named = dir.appendingPathComponent(real.hasSuffix(".\(url.pathExtension)") ? real : "\(real).\(url.pathExtension)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                urls.append((try? FileManager.default.moveItem(at: url, to: named)) != nil ? named : url)
            }
            let docs = await appendDocumentItems(toEntryID: itemID, nodeID: nodeID, sourceURLs: urls)
            undo.documents += docs.map { (itemID, $0.id) }
            if !docs.isEmpty {
                let ext = Set(docs.map { $0.fileType.uppercased() })
                let noun = ext.count == 1 && !(ext.first ?? "").isEmpty ? ext.first! : "file"
                undo.placed.append((docs.count == 1 ? "1 \(noun)" : "\(docs.count) \(noun)s", name))
            }
        case .link:
            var n = 0
            for i in loaded {
                if let l = await appendLinkItem(toEntryID: itemID, nodeID: nodeID, url: i.url ?? "") { undo.links.append((itemID, l.id)); n += 1 }
            }
            if n > 0 { undo.placed.append((n == 1 ? "1 link" : "\(n) links", name)) }
        case .other:
            break
        }
    }

    /// Takes back what `dropIntoEntry` added (Edit › Undo).
    func undoEntryDrop(_ u: EntryDropUndo) async {
        for g in u.gallery { await deleteGalleryItem(entryID: g.entry, nodeID: u.nodeID, galleryItemID: g.id) }
        for d in u.documents { await removeDocumentItem(entryID: d.entry, nodeID: u.nodeID, documentItemID: d.id) }
        for l in u.links { await removeLinkItem(entryID: l.entry, nodeID: u.nodeID, linkItemID: l.id) }
        for id in u.newItems { await deleteEntry(itemID: id, nodeID: u.nodeID) }
    }

    /// A drop on the window: the dropped items are staged exactly as the share extension stages a share
    /// (`ShareItemLoader`, into AirPad's own temporary folder, never the library), then imported through the same code:
    /// a new entry for the drop (a `.md` / `.txt` file is an entry of its own, its text as the note), or — with an
    /// entry open (`appendTo`) — the share's "Existing entry" path. The staging folder is removed afterwards.
    /// Returns the ids of the entries made or added to.
    @discardableResult
    func importDrop(_ providers: [NSItemProvider], appendTo target: String? = nil) async -> [String] {
        guard !providers.isEmpty, !LibraryFormatGuard.isReadOnly else {
            if LibraryFormatGuard.isReadOnly { noteNewerFormat(refused: true) }
            return []
        }
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("drop-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: inbox) }
        let now = Date()

        // A text file (.md / .txt) → its own entry; everything else in the drop → one entry, as one share is.
        var groups: [[NSItemProvider]] = []
        var rest: [NSItemProvider] = []
        for p in providers {
            if target == nil, Self.isTextFile(p) { groups.append([p]) } else { rest.append(p) }
        }
        if !rest.isEmpty { groups.append(rest) }

        var made: [String] = []
        for group in groups {
            let id = UUID().uuidString
            var items: [NodeItem] = []
            for p in group {
                if let text = await Self.loadTextFile(p) {
                    items.append(ShareItemLoader.makeTextItem(text: text, now: now))
                } else if let item = await withCheckedContinuation({ (c: CheckedContinuation<NodeItem?, Never>) in
                    ShareItemLoader.loadItem(from: p, nodeID: id, now: now, inbox: inbox) { c.resume(returning: $0) }
                }) {
                    items.append(item)
                }
            }
            guard !items.isEmpty else { continue }
            let dir = inbox.appendingPathComponent(id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let target {
                await importShareAppend(ShareAppendRecord(target: target, items: items), from: dir, partialFilesOK: true)
                made.append(target)
            } else {
                let node = ShareItemLoader.makeNode(id: id, createdAt: now, items: items)
                guard (try? await saveAndEnqueue(node)) != nil else { continue }
                let itemsDir = dir.appendingPathComponent("items")
                for f in (try? FileManager.default.contentsOfDirectory(at: itemsDir, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles)) ?? [] {
                    try? await service.saveItemFile(nodeID: id, itemID: f.deletingPathExtension().lastPathComponent,
                                                    sourceURL: f, fileExtension: f.pathExtension)
                }
                nodes.insert(node, at: 0)
                made.append(id)
            }
        }
        if target == nil { await finishImportedShares(made) }
        return made
    }

    /// A dropped `.md` / `.txt` file (from Finder, Files…), not a text snippet.
    nonisolated static func isTextFile(_ p: NSItemProvider) -> Bool {
        let name = (p.suggestedName ?? "").lowercased()
        let typed = p.registeredContentTypes.contains { $0.conforms(to: .plainText) }
        let isFile = p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        return (isFile || typed) && (name.hasSuffix(".md") || name.hasSuffix(".txt") || name.hasSuffix(".markdown")
            || p.registeredContentTypes.contains { $0.identifier == "net.daringfireball.markdown" })
    }

    /// The text of a dropped `.md` / `.txt` file; nil for anything else.
    nonisolated static func loadTextFile(_ p: NSItemProvider) async -> String? {
        guard isTextFile(p) else { return nil }
        let type = p.registeredContentTypes.first { $0.conforms(to: .plainText) } ?? .plainText
        return await withCheckedContinuation { c in
            _ = p.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                c.resume(returning: url.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
            }
        }
    }

    /// Brief CG — fetch OG metadata for a freshly-imported link EAGERLY (on import) instead of lazily
    /// on first card render, so the entry is named in Recents without being opened. Mirrors
    /// `LinkEntryBody`'s fetch; no-op for a non-link node or a link already fetched (`ogFetchedAt`
    /// set — which is how the `-CGShareImportMatrix` harness stages its link to simulate OG offline
    /// without a network call, so this stays free of any test-only branch).
    private func fetchAndApplyOGForImportedLinks(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let links = node.items.filter { $0.type == .link && $0.ogFetchedAt == nil }
        guard !links.isEmpty else { return }
        let og = OGMetadataService()
        for item in links {
            guard let urlString = item.url, let url = URL(string: urlString) else { continue }
            let metadata = await og.fetch(url: url)
            await applyOGFetch(nodeID: nodeID, itemID: item.id, metadata: metadata)
        }
    }

    /// Brief CG — collapse every image/video item in a freshly-imported share into ONE `.imageVideo`
    /// gallery entry (the canonical in-app shape `addMediaItems` produces), so a multi-photo share
    /// renders as one gallery and names via the photo path. Handles both the modern `.imageVideo`
    /// shape and legacy `.image`/`.video` items (the share extension stages the latter). Non-image
    /// items keep their place + order. No-op when there is 0 or 1 media item already in gallery form.
    private func coalesceImportedGallery(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        func isMedia(_ t: NodeItemType) -> Bool { t == .image || t == .video || t == .imageVideo }
        let mediaItems = node.items.filter { isMedia($0.type) }
        guard mediaItems.count > 1 else { return }   // 0 or 1 → nothing to merge

        var gallery: [GalleryItem] = []
        for item in mediaItems {
            switch item.type {
            case .imageVideo:
                gallery.append(contentsOf: item.mediaItems ?? [])
            case .image, .video:
                if let file = item.file {
                    gallery.append(GalleryItem(
                        id: item.id,
                        mediaType: item.type == .image ? .image : .video,
                        file: file,
                        aspectRatio: nil,
                        capturedAt: item.createdAt,
                        originalName: item.originalName   // live-19 (2): a shared-in photo's own name
                    ))
                }
            default:
                break
            }
        }
        guard !gallery.isEmpty else { return }
        let galleryEntryID = mediaItems[0].id
        let galleryCreatedAt = mediaItems[0].createdAt
        await mutateNode(id: nodeID) { n in
            var rebuilt: [NodeItem] = []
            var placed = false
            for item in n.items {
                if isMedia(item.type) {
                    guard !placed else { continue }   // drop the other media items; folded below
                    var g = NodeItem(id: galleryEntryID, type: .imageVideo, createdAt: galleryCreatedAt)
                    g.mediaItems = gallery
                    g.viewMode = gallery.count >= 4 ? .horizontalBento : .carousel
                    rebuilt.append(g)
                    placed = true
                } else {
                    rebuilt.append(item)
                }
            }
            n.items = rebuilt
            n.updatedAt = Date()
        }
    }

    /// Brief CG — transcribe any shared AUDIO item that arrived without a transcript, using the
    /// SAME on-device recognizer as in-app voice capture, then write it back so the normal naming
    /// gate (which reads `item.transcript` for `.audio`) titles + summarises from the words. Audio
    /// only — video audio-track transcription is out of V1 scope.
    private func transcribeImportedAudio(nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        for item in node.items where item.type == .audio {
            guard (item.transcript ?? "").isEmpty, let rel = item.file else { continue }
            guard let url = await service.resolveItemPath(nodeID: nodeID, relativePath: rel) else { continue }
            let result = await Self.transcribeAudioFile(at: url)
            if result.unavailable {
                // live-10 (4) — on-device only: keep the audio; its transcript area says why there are no words.
                await mutateNode(id: nodeID, origin: .background) { n in
                    if let idx = n.items.firstIndex(where: { $0.id == item.id }) { n.items[idx].transcriptUnavailable = true }
                }
                print("[Import] audio item=\(item.id.suffix(4)) node=\(nodeID.suffix(4)) not transcribed — on-device recognition unavailable")
                continue
            }
            let transcript = result.text
            guard !transcript.isEmpty else { continue }
            await mutateNode(id: nodeID, origin: .background) { n in
                if let idx = n.items.firstIndex(where: { $0.id == item.id }) {
                    n.items[idx].transcript = transcript
                    n.items[idx].updatedAt = Date()
                }
                n.updatedAt = Date()
            }
            print("[Import] transcribed audio item=\(item.id.suffix(4)) node=\(nodeID.suffix(4)) len=\(transcript.count)")
        }
    }

    /// File-based speech-to-text, mirroring `VoiceCaptureSheet.transcribe`. Returns "" when
    /// recognition is denied or hears nothing (the entry then keeps a dated/"Voice note" fallback), and
    /// `unavailable` when on-device recognition can't transcribe it (live-10 (4): never the server). The
    /// `-StubTranscription` launch arg returns a canned transcript so the Simulator logic-matrix can
    /// prove the WIRING without a real speech model (device proves transcription QUALITY).
    nonisolated private static func transcribeAudioFile(at url: URL) async -> (text: String, unavailable: Bool) {
        #if DEBUG   // 1.0r S2b hook scan: this was compiled into Release; now DEBUG-only like every other hook
        if CommandLine.arguments.contains("-StubTranscription") {
            return ("stub transcript for share-import wiring", false)
        }
        #endif
        if SFSpeechRecognizer.authorizationStatus() != .authorized {
            let status = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
            }
            guard status == .authorized else { return ("", false) }
        }
        guard let recognizer = OnDeviceSpeech.recognizer() else { return ("", true) }
        let request = OnDeviceSpeech.fileRequest(url: url, partialResults: false)
        return await withCheckedContinuation { (cont: CheckedContinuation<(text: String, unavailable: Bool), Never>) in
            var resumed = false
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if !resumed { resumed = true; cont.resume(returning: (result.bestTranscription.formattedString, false)) }
                } else if let error {
                    let ns = error as NSError
                    print("[Speech] shared audio recognition error domain=\(ns.domain) code=\(ns.code)")
                    if !resumed { resumed = true; cont.resume(returning: ("", OnDeviceSpeech.meansUnavailable(error))) }
                }
                _ = task   // hold the task alive until the continuation resumes
            }
        }
    }

    /// Brief CG — a bot-wall / captcha interstitial is not content. Conservative lowercased
    /// substring match over the common PerimeterX / Cloudflare / generic markers.
    nonisolated static func isBotWallText(_ s: String) -> Bool {
        let t = s.lowercased()
        let markers = ["px-captcha", "captcha", "are you a robot", "are you human",
                       "verify you are human", "enable javascript", "access denied",
                       "just a moment", "checking your browser", "ddos protection",
                       "attention required", "cf-browser-verification", "bot detection"]
        return markers.contains { t.contains($0) }
    }

    // MARK: - Brief CG — share-import logic matrix (Simulator, store-level, FM+transcription stubbed)

    private var cgInboxURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.doctorpresident.airpad")?
            .appendingPathComponent("AirPad/inbox")
    }

    private func cgClearInbox() {
        if let inbox = cgInboxURL { try? FileManager.default.removeItem(at: inbox) }
    }

    /// Stage a share-inbox record exactly as the extension writes it: `inbox/{id}/node.json` + media.
    private func cgStage(_ node: Node, media: [(itemID: String, data: Data, ext: String)]) {
        guard let inbox = cgInboxURL else { return }
        let dir = inbox.appendingPathComponent(node.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(node) { try? d.write(to: dir.appendingPathComponent("node.json"), options: .atomic) }
        if !media.isEmpty {
            let itemsDir = dir.appendingPathComponent("items")
            try? FileManager.default.createDirectory(at: itemsDir, withIntermediateDirectories: true)
            for m in media { try? m.data.write(to: itemsDir.appendingPathComponent("\(m.itemID).\(m.ext)"), options: .atomic) }
        }
    }

    private func cgTinyJPEG() -> Data {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let img = r.image { ctx in UIColor.gray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        return img.jpegData(compressionQuality: 0.8) ?? Data()
    }

    private func cgShareItem(_ id: String, _ type: NodeItemType, url: String? = nil, file: String? = nil) -> NodeItem {
        NodeItem(id: id, type: type, createdAt: Date(), content: nil, file: file, description: nil,
                 transcript: nil, durationSeconds: nil, url: url, title: nil, preview: nil)
    }

    private func cgShareNode(id: String, items: [NodeItem]) -> Node {
        Node(id: id, createdAt: Date(), updatedAt: Date(), title: "", summary: "", tags: [], mood: nil,
             isMeta: false, provenance: nil, threads: [], location: nil, items: items,
             domain: nil, domainConfirmed: false, needsAIProcessing: true)
    }

    /// Prove the import-side logic T's spot-checks flagged, WITHOUT the model or a speech engine
    /// (both stubbed): a multi-photo share → ONE gallery, a link → its page title (captcha filtered),
    /// a photos-only entry → the dated "Photos · …" fallback, and shared audio → transcription wiring.
    /// Model-written naming + transcription QUALITY are proven on-device by T's spot-checks.
    func runCGShareImportMatrix() async -> String {
        var lines = ["CG share-import matrix (store-level; FM + transcription STUBBED):"]
        func row(_ name: String, _ pass: Bool, _ detail: String) {
            lines.append("\(pass ? "PASS" : "FAIL") · \(name) — \(detail)")
        }

        cgClearInbox()

        // Case 1 — bare link (title nil, as the extension stages it). Pre-stamp `ogFetchedAt` so the
        // eager import-OG fetch SKIPS it (no network in the Sim); the matrix simulates OG below.
        let linkNodeID = UUID().uuidString, linkItemID = UUID().uuidString
        var linkItem = cgShareItem(linkItemID, .link, url: "https://www.wayfair.com/furniture/pdp/lindyn-sectional.html")
        linkItem.ogFetchedAt = Date()
        cgStage(cgShareNode(id: linkNodeID, items: [linkItem]), media: [])

        // Case 2 — two photos in one share.
        let photoNodeID = UUID().uuidString, p1 = UUID().uuidString, p2 = UUID().uuidString
        let jpeg = cgTinyJPEG()
        cgStage(cgShareNode(id: photoNodeID, items: [
            cgShareItem(p1, .image, file: "items/\(p1).jpg"),
            cgShareItem(p2, .image, file: "items/\(p2).jpg")
        ]), media: [(p1, jpeg, "jpg"), (p2, jpeg, "jpg")])

        // Case 3 — one audio item, no transcript.
        let audioNodeID = UUID().uuidString, a1 = UUID().uuidString
        cgStage(cgShareNode(id: audioNodeID, items: [
            cgShareItem(a1, .audio, file: "items/\(a1).m4a")
        ]), media: [(a1, Data("fake-audio".utf8), "m4a")])

        // live-19 (2) — photos shared IN keep their names: items built by the extension's own factory, with the
        // provider's `suggestedName` ("IMG_4012"; a UUID-looking one is no name). A single photo and a pair.
        let named1NodeID = UUID().uuidString, n1 = UUID().uuidString
        cgStage(cgShareNode(id: named1NodeID, items: [
            ShareImportItems.imageItem(itemID: n1, ext: "jpg", suggestedName: "IMG_4012", sourceURL: nil, now: Date())
        ]), media: [(n1, jpeg, "jpg")])
        let named2NodeID = UUID().uuidString, n2 = UUID().uuidString, n3 = UUID().uuidString
        cgStage(cgShareNode(id: named2NodeID, items: [
            ShareImportItems.imageItem(itemID: n2, ext: "jpg", suggestedName: "IMG_4013", sourceURL: nil, now: Date()),
            ShareImportItems.imageItem(itemID: n3, ext: "jpg", suggestedName: "5E7A1C93-2B4D-4F18-9A6E-0C3D8B1F0099",
                                       sourceURL: nil, now: Date())
        ]), media: [(n2, jpeg, "jpg"), (n3, jpeg, "jpg")])

        // Run the REAL import (coalesce → transcribe → route-name).
        await importFromAppGroupInbox()

        // Case 1 — simulate OG landing on card-render with a captcha description.
        await applyOGFetch(nodeID: linkNodeID, itemID: linkItemID,
                           metadata: OGMetadata(title: "Lindyn Sectional", description: "px-captcha"))
        if let n = nodes.first(where: { $0.id == linkNodeID }) {
            let link = n.items.first(where: { $0.type == .link })
            // Deterministic seam (the bug was: host → item.title → "Wayfair.com" named from URL):
            // the page title now lands on the item and IS the naming content; the captcha is dropped.
            // The final node TITLE is model-written (device-proven); here the model is a fixed stub.
            row("link-item-page-title", link?.title == "Lindyn Sectional",
                "item.title=\(link?.title ?? "nil") (want \"Lindyn Sectional\")")
            row("captcha-as-no-content", !((link?.preview ?? "").lowercased().contains("captcha")),
                "preview=\(link?.preview ?? "nil")")
            row("captcha-not-displayed", !((link?.ogDescription ?? "").lowercased().contains("captcha")),
                "ogDescription=\(link?.ogDescription ?? "nil") (card-facing)")
            row("link-naming-content-is-page-title", extractNodeContent(n) == "Lindyn Sectional",
                "content=\"\(extractNodeContent(n))\" (want \"Lindyn Sectional\")")
            row("thin-content-no-summary", n.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "summary=\"\(n.summary)\" (16-char content → title only)")
        } else { row("link", false, "node missing after import") }

        // Case 2 — ONE gallery + dated fallback.
        if let n = nodes.first(where: { $0.id == photoNodeID }) {
            let media = n.items.filter { $0.type == .imageVideo }
            row("gallery-coalesce-one-entry", media.count == 1 && (media.first?.mediaItems?.count ?? 0) == 2,
                "imageVideo items=\(media.count) mediaItems=\(media.first?.mediaItems?.count ?? 0) totalItems=\(n.items.count)")
            row("photo-dated-fallback", n.title.hasPrefix("Photos · "),
                "title=\"\(n.title)\" (want prefix \"Photos · \")")
        } else { row("photos", false, "node missing after import") }

        // live-19 (2) — the single photo is migrated when its entry is first OPENED (`ensureEntrySchema`, the lazy path).
        await ensureEntrySchema(forNodeID: named1NodeID)
        func sharedOutName(_ g: GalleryItem?) -> String { g.map { DocumentHandoff.displayName(for: $0) } ?? "nil" }
        if let n = nodes.first(where: { $0.id == named1NodeID }) {
            let g = n.items.first(where: { $0.type == .imageVideo })?.mediaItems?.first
            row("shared-photo-keeps-its-name", g?.originalName == "IMG_4012" && sharedOutName(g) == "IMG_4012",
                "originalName=\(g?.originalName ?? "nil") shares as \"\(sharedOutName(g))\" (want IMG_4012)")
        } else { row("shared-photo", false, "node missing after import") }
        if let n = nodes.first(where: { $0.id == named2NodeID }) {
            let media = n.items.first(where: { $0.type == .imageVideo })?.mediaItems ?? []
            let named = media.first { $0.id == n2 }, unnamed = media.first { $0.id == n3 }
            row("shared-pair-keeps-names", media.count == 2 && named?.originalName == "IMG_4013" && unnamed?.originalName == nil
                && sharedOutName(unnamed).hasPrefix("Photo · "),
                "names=\(media.map { $0.originalName ?? "nil" }) share as \(media.map(sharedOutName)) (want IMG_4013 + \"Photo · <date>\"; a UUID name is no name)")
            row("shared-pair-still-dated-title", n.title.hasPrefix("Photos · "), "title=\"\(n.title)\"")
        } else { row("shared-pair", false, "node missing after import") }

        // Case 3 — transcription wiring (stub) + named from the transcript.
        if let n = nodes.first(where: { $0.id == audioNodeID }) {
            let audio = n.items.first(where: { $0.type == .audio })
            row("audio-transcription-wiring", (audio?.transcript ?? "").contains("stub transcript"),
                "transcript=\(audio?.transcript ?? "nil")")
            row("audio-named-from-transcript", !n.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "title=\"\(n.title)\"")
        } else { row("audio", false, "node missing after import") }

        // ★ Review round 3 — the passes run one at a time; a record is removed only once applied. Each row with the code
        // before the serialisation (`Fx3Review3Old`: passes at once, no on-disk or library-folder check) as its control.
        if let inbox = cgInboxURL {
            func twoPasses(old: Bool) async {
                if old { UserDefaults.standard.set(true, forKey: "Fx3Review3Old") }
                async let p1: Void = importFromAppGroupInbox()
                async let p2: Void = importFromAppGroupInbox()
                _ = await (p1, p2)
                UserDefaults.standard.removeObject(forKey: "Fx3Review3Old")
            }
            func left(_ id: String) -> Bool { FileManager.default.fileExists(atPath: inbox.appendingPathComponent(id).path) }
            // (a) a one-photo share, two passes at once (as at launch): one entry, its picture, the record gone.
            func onePhoto(old: Bool) async -> (count: Int, picture: Bool, left: Bool) {
                let id = UUID().uuidString, p = UUID().uuidString
                cgStage(cgShareNode(id: id, items: [cgShareItem(p, .image, file: "items/\(p).jpg")]), media: [(p, jpeg, "jpg")])
                await twoPasses(old: old)
                return (nodes.filter { $0.id == id }.count, await service.itemFileExists(nodeID: id, itemID: p, fileExtension: "jpg"), left(id))
            }
            let photo = await onePhoto(old: false), photoOld = await onePhoto(old: true)
            row("one-photo-share-two-passes-applied-once", photo.count == 1 && photo.picture && !photo.left,
                "entries=\(photo.count) picture=\(photo.picture) recordLeft=\(photo.left)")
            row("one-photo-share-two-passes-control-passes-at-once", photoOld.count != 1 || !photoOld.picture,
                "entries=\(photoOld.count) picture=\(photoOld.picture)")
            // (b) a launch stopped after the entry was saved, before its picture was copied (the record still there); the
            // entry was named since; this pass runs before the library is in memory.
            func savedBefore(old: Bool) async -> (title: String, picture: Bool, left: Bool) {
                let id = UUID().uuidString, p = UUID().uuidString
                let staged = cgShareNode(id: id, items: [cgShareItem(p, .image, file: "items/\(p).jpg")])
                cgStage(staged, media: [(p, jpeg, "jpg")])
                var named = staged; named.title = "QZ named since"
                try? await saveAndEnqueue(named)
                lastWrittenRevision[id] = nil      // (this launch never wrote it)
                await twoPasses(old: old)
                var disk: Node? = nil
                if case .node(let n) = await service.reloadNode(id: id) { disk = n }
                return (disk?.title ?? "missing", await service.itemFileExists(nodeID: id, itemID: p, fileExtension: "jpg"), left(id))
            }
            let saved = await savedBefore(old: false), savedOld = await savedBefore(old: true)
            row("stopped-after-save-retried-not-saved-again-gets-its-picture", saved.title == "QZ named since" && saved.picture && !saved.left,
                "on disk title=\"\(saved.title)\" picture=\(saved.picture) recordLeft=\(saved.left)")
            row("stopped-after-save-control-saved-again-from-the-inbox-copy", savedOld.title != "QZ named since", "on disk title=\"\(savedOld.title)\"")
            // (c) the same, the entry already in memory (the post-load or foreground pass): one entry, its picture.
            do {
                let id = UUID().uuidString, p = UUID().uuidString
                let staged = cgShareNode(id: id, items: [cgShareItem(p, .image, file: "items/\(p).jpg")])
                cgStage(staged, media: [(p, jpeg, "jpg")])
                try? await saveAndEnqueue(staged); nodes.insert(staged, at: 0)
                await twoPasses(old: false)
                let pic = await service.itemFileExists(nodeID: id, itemID: p, fileExtension: "jpg")
                row("stopped-after-save-in-memory-gets-its-picture-once", nodes.filter { $0.id == id }.count == 1 && pic && !left(id),
                    "entries=\(nodes.filter { $0.id == id }.count) picture=\(pic)")
            }
            // (d) no library folder yet: the record waits (nothing applied); once the folder is known it is applied.
            func noRoot(old: Bool) async -> (waited: Bool, appliedAfter: Bool) {
                let id = UUID().uuidString
                cgStage(cgShareNode(id: id, items: [cgShareItem(UUID().uuidString, .text)]), media: [])
                UserDefaults.standard.set(true, forKey: "DebugNoLibraryRoot")
                await twoPasses(old: old)
                UserDefaults.standard.removeObject(forKey: "DebugNoLibraryRoot")
                let waited = left(id) && !nodes.contains { $0.id == id }
                await twoPasses(old: false)
                return (waited, nodes.contains { $0.id == id } && !left(id))
            }
            let wait = await noRoot(old: false), waitOld = await noRoot(old: true)
            row("no-library-folder-the-record-waits-then-applied", wait.waited && wait.appliedAfter, "waited=\(wait.waited) appliedAfter=\(wait.appliedAfter)")
            row("no-library-folder-control-without-the-check-it-was-consumed", !waitOld.waited, "waited=\(waitOld.waited)")
            // (e) "Existing entry": two passes at once add the items once.
            let target = UUID().uuidString
            await addNode(Node(id: target, createdAt: Date(), updatedAt: Date(), title: "QZ append target", summary: "", tags: []), position: .zero)
            func stageAppend(_ text: String) -> String {
                let dirName = UUID().uuidString, dir = inbox.appendingPathComponent(dirName)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var note = cgShareItem(UUID().uuidString, .text); note.content = text
                if let d = try? JSONEncoder.airPad.encode(ShareAppendRecord(target: target, items: [note])) { try? d.write(to: dir.appendingPathComponent(ShareAppendRecord.fileName)) }
                return dirName
            }
            func appendOnce(old: Bool, _ text: String) async -> (notes: Int, left: Bool) {
                let dir = stageAppend(text)
                await twoPasses(old: old)
                return (nodes.first { $0.id == target }?.items.filter { ($0.content ?? "").contains(text) }.count ?? -1, left(dir))
            }
            let app = await appendOnce(old: false, "QZ appended once"), appOld = await appendOnce(old: true, "QZ appended at once")
            row("append-two-passes-applied-once", app.notes == 1 && !app.left, "notes=\(app.notes) recordLeft=\(app.left)")
            row("append-two-passes-control-passes-at-once", appOld.notes != 1, "notes=\(appOld.notes)")
            // (f) a folder the claim renames (dev builds a049a3e1…7b418a19) left hidden goes back once and is applied.
            do {
                let id = UUID().uuidString
                cgStage(cgShareNode(id: id, items: [cgShareItem(UUID().uuidString, .text)]), media: [])
                try? FileManager.default.moveItem(at: inbox.appendingPathComponent(id), to: inbox.appendingPathComponent(".claimed.zzearlier.a1.\(id)"))
                await twoPasses(old: false)
                row("old-claim-folder-put-back-and-applied", nodes.filter { $0.id == id }.count == 1, "entries=\(nodes.filter { $0.id == id }.count)")
            }
            // ★ Review round 4 — "Existing entry": removed only once applied; a retry after a stop doesn't add it twice.
            // Controls: `Fx3Review4Old` (the code of 81874a9a, as f7096bf0: removed however it ended, a new id each try).
            func setOld4(_ on: Bool) { if on { UserDefaults.standard.set(true, forKey: "Fx3Review4Old") } else { UserDefaults.standard.removeObject(forKey: "Fx3Review4Old") } }
            // (g) its picture can't be copied: nothing added and the record stays; once it can, applied once with the picture.
            func failedCopy(old: Bool) async -> (stayed: Bool, addedWhileFailing: Int, after: Int, picture: Bool) {
                let dirName = UUID().uuidString, dir = inbox.appendingPathComponent(dirName), p = UUID().uuidString
                try? FileManager.default.createDirectory(at: dir.appendingPathComponent("items"), withIntermediateDirectories: true)
                try? jpeg.write(to: dir.appendingPathComponent("items/\(p).jpg"))
                let pic = cgShareItem(p, .image, file: "items/\(p).jpg")
                if let d = try? JSONEncoder.airPad.encode(ShareAppendRecord(target: target, items: [pic])) { try? d.write(to: dir.appendingPathComponent(ShareAppendRecord.fileName)) }
                func count() -> Int { nodes.first { $0.id == target }?.items.filter { $0.id == p || ($0.mediaItems ?? []).contains { $0.id == p } || ($0.file ?? "").contains(p) }.count ?? -1 }
                setOld4(old); UserDefaults.standard.set(true, forKey: "DebugFailItemCopy")
                await twoPasses(old: false)
                UserDefaults.standard.removeObject(forKey: "DebugFailItemCopy"); setOld4(false)
                let stayed = left(dirName), whileFailing = count()
                await twoPasses(old: false)
                return (stayed, whileFailing, count(), await service.itemFileExists(nodeID: target, itemID: p, fileExtension: "jpg"))
            }
            let fc = await failedCopy(old: false), fcOld = await failedCopy(old: true)
            row("append-picture-not-copied-record-stays-then-applied-once", fc.stayed && fc.addedWhileFailing == 0 && fc.after == 1 && fc.picture,
                "stayed=\(fc.stayed) addedWhileFailing=\(fc.addedWhileFailing) after=\(fc.after) picture=\(fc.picture)")
            row("append-picture-not-copied-control-removed-anyway", !fcOld.stayed && fcOld.addedWhileFailing == 1 && !fcOld.picture,
                "stayed=\(fcOld.stayed) added=\(fcOld.addedWhileFailing) picture=\(fcOld.picture)")
            // (h) its entry was deleted (a new entry is made): a stop after that entry was saved, before the record went —
            // the retry finds that entry (the record folder's id) instead of making a second one.
            func missingTarget(old: Bool) async -> Int {
                let dirName = UUID().uuidString, dir = inbox.appendingPathComponent(dirName), marker = "QZ gone target \(dirName.prefix(6))"
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var note = cgShareItem(UUID().uuidString, .text); note.content = marker
                let rec = ShareAppendRecord(target: "qz-deleted-target-\(dirName)", items: [note])
                if let d = try? JSONEncoder.airPad.encode(rec) { try? d.write(to: dir.appendingPathComponent(ShareAppendRecord.fileName)) }
                setOld4(old)
                _ = await importShareAppend(rec, from: dir)   // the first try: saved, then stopped before the record went
                await twoPasses(old: false)                    // the next launch's passes
                setOld4(false)
                return nodes.filter { $0.items.contains { ($0.content ?? "").contains(marker) } }.count
            }
            let mt = await missingTarget(old: false), mtOld = await missingTarget(old: true)
            row("append-to-a-deleted-entry-retried-after-a-stop-one-entry", mt == 1, "entries=\(mt)")
            row("append-to-a-deleted-entry-control-a-second-entry", mtOld == 2, "entries=\(mtOld)")
        }

        cgClearInbox()
        let pass = lines.filter { $0.hasPrefix("PASS") }.count
        let fail = lines.filter { $0.hasPrefix("FAIL") }.count
        lines.append("RESULT: \(pass) pass / \(fail) fail")
        return lines.joined(separator: "\n")
    }

    // MARK: - Batch import

    /// Parses `text` into nodes and saves them all to iCloud. Non-blocking: progress is
    /// reflected in `importBatchProgress` so the canvas can show a banner.
    /// Three-layer quality gate: (1) character threshold, (2) heuristic fragment detection,
    /// (3) Foundation Model coherence check. Failures collect in `reviewQueue`.
    func batchImportText(_ text: String) async {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date())

        print("[Batch] Input text length: \(text.count) chars")

        // Diagnostic: Count segments from splitter
        let segments = BatchParser.splitText(text)
        print("[Batch] Splitter produced \(segments.count) segments from input text")

        // Prune expired quarantine entries (48-hour TTL)
        BatchParser.pruneExpiredQuarantined()
        quarantineStore?.pruneExpired()

        // Run text through the Router pipeline (Session 2+)
        let result = BatchParser.processText(text)

        print("[Batch] Router results: clean=\(result.commitClean.count), review=\(result.commitWithReview.count), quarantined=\(result.quarantined.count), deferredToFM=\(result.deferredToFM.count)")

        // Diagnostic: Log quarantined entry details
        if !result.quarantined.isEmpty {
            print("[Batch] Quarantined entries detail:")
            for (index, entry) in result.quarantined.enumerated() {
                print("[Batch]   [\(index+1)] reason=\(entry.reason), text=\(entry.rawText.prefix(50))...")
            }
        }

        // Create nodes from Router outcomes
        // commitClean: nodes without review flag
        var parsedNodes = BatchParser.makeNodes(texts: result.commitClean, importTimestamp: timestamp, needsReview: false)

        // commitWithReview: nodes with review flag set
        parsedNodes.append(contentsOf: BatchParser.makeNodes(texts: result.commitWithReview, importTimestamp: timestamp, needsReview: true))

        // deferredToFM: create nodes immediately, process with FM asynchronously after import
        let deferredNodes = BatchParser.makeNodes(texts: result.deferredToFM, importTimestamp: timestamp, needsReview: false)
        let deferredNodeIDs = deferredNodes.map { $0.id }
        parsedNodes.append(contentsOf: deferredNodes)

        // Store quarantined entries (NOT converted to nodes)
        for entry in result.quarantined {
            BatchParser.storeQuarantined(entry)
            quarantineStore?.add(entry)
        }

        print("[Batch] Created \(parsedNodes.count) nodes to import")

        guard !parsedNodes.isEmpty else {
            print("[Batch] No nodes to import — returning early")
            return
        }

        let total = parsedNodes.count
        importBatchProgress = (0, total)
        print("[Batch] Starting import. total=\(total) iCloudUnavailable=\(iCloudUnavailable)")

        // Phase 1 — save all nodes to disk; accumulate successfully-saved set.
        // Do NOT mutate store.nodes yet — we need canvasLayout ready first so that
        // when nodes land in the store and onChange fires, syncScene has correct positions.
        var savedNodes: [Node] = []
        var newLayout = canvasLayout
        for (index, node) in parsedNodes.enumerated() {
            // Task 4: Tag-overlap-aware placement instead of spiral
            newLayout.positions[node.id] = semanticPosition(
                for: node,
                existingLayout: newLayout,
                index: index,
                total: total
            )

            do {
                try await saveAndEnqueue(node)
                savedNodes.append(node)
                print("[Batch] [\(index + 1)/\(total)] Saved \(node.id)")
            } catch {
                print("[Batch] [\(index + 1)/\(total)] SAVE ERROR \(node.id): \(error)")
            }
            importBatchProgress = (index + 1, total)
        }
        print("[Batch] Phase 1 done: \(savedNodes.count)/\(total) saved to disk")

        // Phase 2 — persist layout first so store.canvasLayout has all positions
        // before any onChange(of: store.nodes) fires in CanvasView.
        newLayout.updatedAt = Date()
        do {
            try await service.saveCanvasLayout(newLayout)
            canvasLayout = newLayout
            print("[Batch] Phase 2 done: layout persisted (\(newLayout.positions.count) positions)")
        } catch {
            print("[Batch] Phase 2 layout save ERROR: \(error)")
        }

        // Phase 3 — reset any active filter so newly imported nodes (which have no tags yet)
        // are visible immediately. Batch nodes have tags: [] — a tag filter would exclude all of them.
        let hadActiveFilter = filterState.activeFilterCount > 0
        if hadActiveFilter {
            filterState.tagName = nil
            filterState.itemType = .all
            filterState.threadStatus = .all
            filterState.recency = .all
            filterState.collectionID = nil
            print("[Batch] Cleared active filter so imported nodes are visible")
        }

        // Bulk-insert all saved nodes into store.nodes.
        // No await between inserts, so SwiftUI batches them into one onChange firing.
        // At this point canvasLayout is already correct, so syncScene will place nodes accurately.
        let beforeCount = nodes.count
        for node in savedNodes.reversed() {
            nodes.insert(node, at: 0)
        }
        let insertedCount = nodes.count - beforeCount
        print("[Batch] Phase 3 done: store.nodes \(beforeCount) → \(nodes.count) (inserted \(insertedCount) nodes)")
        print("[Batch] === IMPORT SUMMARY: \(segments.count) segments → \(result.commitClean.count) clean + \(result.commitWithReview.count) review + \(result.deferredToFM.count) deferred = \(parsedNodes.count) total nodes → \(insertedCount) successfully inserted, \(result.quarantined.count) quarantined ===")

        importBatchProgress = nil

        // Explicit sync token — fires onChange(of: store.canvasNeedsSync) in CanvasView
        // as belt-and-suspenders in case the onChange(of: store.nodes) chain was coalesced
        // or stale during the import.
        canvasNeedsSync = UUID()
        print("[Batch] canvasNeedsSync fired")

        // Phase 4 — AI title/summary in background; suppress tag sheet for batch
        let savedIDs = savedNodes.map { $0.id }
        print("[Batch] Kicking off AI for \(savedIDs.count) nodes (suppressTagSheet=true)")
        Task {
            for id in savedIDs {
                print("[Batch][AI] Processing \(id)")
                await processNodeWithAI(nodeID: id, suppressTagSheet: true)
                scheduleClusterRefresh()  // Task 3: debounced refresh
            }
            await flushClusterRefresh()  // Task 3: final guaranteed refresh
            refreshNeighborhoods()  // Refresh after all AI processing complete
            recomputeAlgorithmicLayout(reason: "batch import complete")  // Algorithmic layout after import
            print("[Batch][AI] All done")
            // SB139 Stage 2 — substrate-driven thread candidates. Per-node
            // refresh is suppressed during batch (suppressTagSheet=true);
            // we do one combined refresh now that the corpus is fully
            // processed. Deterministic, no FM call. SB123's `count >= 10`
            // gate retired with the FM threads path — substrate works on
            // any corpus size and just returns no candidates if nothing
            // qualifies.
            refreshSubstrateThreadCandidates()
        }

        // Phase 5 — Async FM coherence check for deferred entries
        if !deferredNodeIDs.isEmpty {
            let deferredIDs = deferredNodeIDs.filter { id in savedNodes.contains { $0.id == id } }
            print("[Batch] Kicking off async FM check for \(deferredIDs.count) deferred nodes")
            Task {
                await processDeferredNodesWithFM(nodeIDs: deferredIDs)
            }
        }
    }

    // MARK: - Destructive operations

    func deleteNode(id: String) async {
        await deleteNodes(ids: [id])
    }

    /// Batch delete. Removes nodes from disk + memory, cleans up dangling
    /// thread / provenance references on remaining nodes, drops canvas layout
    /// entries, and invalidates ephemeral caches. The substrate fitted model's
    /// `trainingPoints` snapshot is intentionally NOT pruned — it's a frozen
    /// fit-time artifact, and pruning it would cause `SubstrateCanvasLayoutAdapter`
    /// to re-normalize the min/max bounds and shift every surviving node on
    /// screen. Ghost entries in the snapshot are inert and clear on the next
    /// deliberate refit.
    func deleteNodes(ids: Set<String>) async {
        guard !ids.isEmpty else { return }

        for id in ids {
            do {
                // F1 — the tombstone carries everything this device had seen of the entry.
                var seen = nodes.first(where: { $0.id == id })?.syncBase?.vv ?? [:]
                for (dev, n) in lastWrittenRevision[id]?.vv ?? [:] { seen[dev] = max(seen[dev] ?? 0, n) }
                try await service.deleteNode(id: id, seen: seen)
            } catch {
                print("[CorpusStore] deleteNodes error for \(id): \(error)")
            }
        }
        nodes.removeAll { ids.contains($0.id) }
        for id in ids { LocalDrafts.clearNode(id) }   // F2 — a deleted entry's unsaved drafts go with it
        ChatCopies.deleted.formUnion(ids)             // Part E — its copies leave saved chats (the sweep)
        NotificationCenter.default.post(name: ChatCopies.changed, object: nil)
        // Absence from the card cache means "excluded from language gravity", so a deleted node's
        // vector left behind would keep voting on territory centroids.
        SubstrateLayoutService.shared.evictCardVectors(forNodeIDs: ids)

        // Filter dangling NodeID references on remaining nodes. Source-node
        // `threads[]` carries meta-node IDs (set bidirectionally in pullThread);
        // meta-node `provenance[]` carries source-node IDs. Both can dangle
        // after a delete, so we filter both directions on every survivor and
        // re-persist only the ones that actually changed.
        var changedNodes: [Node] = []
        for index in nodes.indices {
            var node = nodes[index]
            var changed = false
            let filteredThreads = node.threads.filter { !ids.contains($0) }
            if filteredThreads.count != node.threads.count {
                node.threads = filteredThreads
                changed = true
            }
            if let provenance = node.provenance {
                let filteredProvenance = provenance.filter { !ids.contains($0) }
                if filteredProvenance.count != provenance.count {
                    node.provenance = filteredProvenance
                    changed = true
                }
            }
            if changed {
                node.updatedAt = Date()
                nodes[index] = node
                changedNodes.append(node)
            }
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] deleteNodes: saveNode error for \(node.id): \(error)")
            }
        }

        // Canvas layout positions: drop all deleted IDs in a single write.
        let hadAnyLayoutEntry = ids.contains { canvasLayout.positions[$0] != nil }
        if hadAnyLayoutEntry {
            var positions = canvasLayout.positions
            for id in ids { positions.removeValue(forKey: id) }
            let updated = CanvasLayout(version: canvasLayout.version, updatedAt: Date(), positions: positions)
            canvasLayout = updated
            do {
                try await service.saveCanvasLayout(updated)
            } catch {
                print("[CorpusStore] deleteNodes: layout save error: \(error)")
            }
        }

        // Ephemeral caches. Neighborhood + Über-node caches recompute on next
        // access from the new `nodes[]`; pending thread suggestions referencing
        // deleted IDs are dropped explicitly so the user doesn't see a
        // suggestion for a node that no longer exists.
        neighborhoodCache = nil
        uberNodeCache = nil
        pendingThreads.removeAll { suggestion in
            suggestion.nodeIDs.contains(where: { ids.contains($0) })
        }

        if let selected = canvasState?.selectedNodeID, ids.contains(selected) {
            canvasState?.selectedNodeID = nil
        }
        canvasNeedsSync = UUID()
    }

    /// Batch tag application. Idempotent — nodes already carrying `tagName` are
    /// unchanged. Registers `tagName` in the tag vocabulary if it isn't
    /// already there. Tags applied via this path carry `.user` provenance.
    func addTag(_ tagName: String, toNodes ids: Set<String>) async {
        // CASE-PRESERVING, CASE-INSENSITIVE (ws-lever.md § CASING): resolve to the
        // existing canonical spelling if one matches ignoring case, so a case
        // variant applies the existing tag instead of minting a twin.
        let canonical = canonicalTagName(tagName)
        guard !canonical.isEmpty, !ids.isEmpty else { return }

        // Defensive: caller is expected to have registered the tag via
        // TagEditorSheet (which assigns a chosen color). If somehow we receive
        // a name not yet in vocabulary, register it with the neutral color so
        // the apply-to-nodes step doesn't drop the tag silently. (After
        // canonicalization this only fires for a genuinely new name.)
        if !tags.contains(where: { $0.name == canonical }) {
            let newTag = Tag(
                id: UUID(),
                name: canonical,
                colorHex: Tag.neutralColorHex,
                createdAt: Date(),
                useCount: 0
            )
            tags.append(newTag)
            do {
                try await service.saveTags(tags)
            } catch {
                print("[CorpusStore] addTag(batch): saveTags error: \(error)")
            }
        }

        var changedNodes: [Node] = []
        for index in nodes.indices {
            guard ids.contains(nodes[index].id) else { continue }
            var node = nodes[index]
            if node.tags.contains(canonical) {
                continue
            }
            node.tags.append(canonical)
            node.tagSources[canonical] = TagOrigin(source: .user)
            node.updatedAt = Date()
            nodes[index] = node
            changedNodes.append(node)
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] addTag(batch): saveNode error for \(node.id): \(error)")
            }
        }

        tagLastUsedAt[canonical] = Date()
    }

    // MARK: - Batch collection membership

    /// Adds `ids` to `collectionID`. Idempotent — already-members are
    /// untouched. The Journal collection is virtual (membership lives in
    /// `Node.journalDate`, not `collectionIDs`), so `journalID` stamps
    /// start-of-day on nodes that aren't already journaled.
    func addNodes(ids: Set<String>, toCollection collectionID: String) async {
        guard !ids.isEmpty else { return }
        let now = Date()
        let isJournal = (collectionID == NodeCollection.journalID)
        let stampDate = isJournal ? Calendar.current.startOfDay(for: now) : nil

        var changedNodes: [Node] = []
        for index in nodes.indices {
            guard ids.contains(nodes[index].id) else { continue }
            var node = nodes[index]
            if isJournal {
                guard node.journalDate == nil else { continue }
                node.journalDate = stampDate
            } else {
                guard !node.collectionIDs.contains(collectionID) else { continue }
                node.collectionIDs.append(collectionID)
            }
            node.updatedAt = now
            nodes[index] = node
            changedNodes.append(node)
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] addNodes(toCollection): saveNode error for \(node.id): \(error)")
            }
        }
        if !changedNodes.isEmpty {
            markCollectionUsed(collectionID)
        }
    }

    /// Removes `ids` from `collectionID`. Idempotent. For `journalID` clears
    /// `journalDate` rather than touching `collectionIDs` (Journal is virtual).
    /// Node stays in Corpus and in any other collections it belongs to.
    func removeNodes(ids: Set<String>, fromCollection collectionID: String) async {
        guard !ids.isEmpty else { return }
        let now = Date()
        let isJournal = (collectionID == NodeCollection.journalID)

        var changedNodes: [Node] = []
        for index in nodes.indices {
            guard ids.contains(nodes[index].id) else { continue }
            var node = nodes[index]
            if isJournal {
                guard node.journalDate != nil else { continue }
                node.journalDate = nil
            } else {
                guard let removeAt = node.collectionIDs.firstIndex(of: collectionID) else { continue }
                node.collectionIDs.remove(at: removeAt)
            }
            node.updatedAt = now
            nodes[index] = node
            changedNodes.append(node)
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] removeNodes(fromCollection): saveNode error for \(node.id): \(error)")
            }
        }
    }

    /// One-shot: adds `ids` to `toCollection` and removes them from
    /// `fromCollection` in a single per-node pass so a node never appears in
    /// both intermediate states on disk. No-ops when source == target.
    func moveNodes(ids: Set<String>, from fromCollection: String, to toCollection: String) async {
        guard !ids.isEmpty, fromCollection != toCollection else { return }
        let now = Date()
        let fromIsJournal = (fromCollection == NodeCollection.journalID)
        let toIsJournal = (toCollection == NodeCollection.journalID)
        let stampDate = toIsJournal ? Calendar.current.startOfDay(for: now) : nil

        var changedNodes: [Node] = []
        for index in nodes.indices {
            guard ids.contains(nodes[index].id) else { continue }
            var node = nodes[index]
            var mutated = false

            if toIsJournal {
                if node.journalDate == nil {
                    node.journalDate = stampDate
                    mutated = true
                }
            } else if !node.collectionIDs.contains(toCollection) {
                node.collectionIDs.append(toCollection)
                mutated = true
            }

            if fromIsJournal {
                if node.journalDate != nil {
                    node.journalDate = nil
                    mutated = true
                }
            } else if let removeAt = node.collectionIDs.firstIndex(of: fromCollection) {
                node.collectionIDs.remove(at: removeAt)
                mutated = true
            }

            if mutated {
                node.updatedAt = now
                nodes[index] = node
                changedNodes.append(node)
            }
        }
        for node in changedNodes {
            do {
                try await saveAndEnqueue(node)
            } catch {
                print("[CorpusStore] moveNodes: saveNode error for \(node.id): \(error)")
            }
        }
        if !changedNodes.isEmpty {
            markCollectionUsed(toCollection)
        }
    }

    func clearAllData() async {
        do {
            try await service.deleteAllData()
        } catch {
            print("[CorpusStore] clearAllData error: \(error)")
        }
        nodes = []
        tags = []
        canvasLayout = CanvasLayout(version: 1, updatedAt: Date(), positions: [:])
        // A wipe must not restore stale Map geography on the next launch. The
        // signature would no longer match an empty corpus anyway, but clear it
        // eagerly so the artifact can't outlive the data it described.
        territoryLayouts.removeAll()
        reviewQueue = []
        canvasNeedsSync = UUID()
    }

    // MARK: - Review queue

    func promoteRejectedBlock(_ block: RejectedBlock) async {
        let node = BatchParser.makeNodes(texts: [block.text], importTimestamp: block.importTimestamp).first!
        do {
            try await saveAndEnqueue(node)
            nodes.insert(node, at: 0)
            removeFromReviewQueue(id: block.id)
            await processNodeWithAI(nodeID: node.id, suppressTagSheet: false)
        } catch {
            print("[ReviewQueue] Promote error: \(error)")
        }
    }

    func removeFromReviewQueue(id: String) {
        reviewQueue.removeAll { $0.id == id }
    }

    /// Rescues a quarantined entry by creating a Node and adding it to the corpus.
    /// Does NOT re-run through Router (user override).
    func rescueQuarantinedEntry(_ entry: BatchParser.QuarantinedEntry) async {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date())
        let source = "quarantine-rescue-\(timestamp)"

        // Create node directly from raw text
        let nodeID = UUID().uuidString
        let now = Date()
        let item = NodeItem(
            id: UUID().uuidString,
            type: .text,
            createdAt: now,
            content: entry.rawText
        )
        let node = Node(
            id: nodeID,
            createdAt: now,
            updatedAt: now,
            title: "",
            summary: "",
            tags: [],
            items: [item],
            needsAIProcessing: true,
            needsReview: false,
            source: source
        )

        // Save to disk and add to store
        do {
            try await saveAndEnqueue(node)
            nodes.insert(node, at: 0)
            quarantineStore?.remove(entry)
            print("[Quarantine] Rescued entry as node \(nodeID)")
            // Process with AI (no tag sheet since these are usually low-quality)
            await processNodeWithAI(nodeID: node.id, suppressTagSheet: true)
        } catch {
            print("[Quarantine] ERROR rescuing entry: \(error)")
        }
    }

    private static let reviewQueueUDKey = "com.airpad.reviewQueue"

    private func saveReviewQueue() {
        if let data = try? JSONEncoder().encode(reviewQueue) {
            UserDefaults.standard.set(data, forKey: Self.reviewQueueUDKey)
        }
    }

    private func loadReviewQueue() -> [RejectedBlock] {
        guard let data = UserDefaults.standard.data(forKey: Self.reviewQueueUDKey),
              let queue = try? JSONDecoder().decode([RejectedBlock].self, from: data)
        else { return [] }
        return queue
    }

    // MARK: - Über-node clustering (Tier 1: tag-only)

    /// Generate or refresh Über-node clusters if needed.
    /// Called automatically after node additions when invalidation threshold is met.
    func refreshUberNodeClusters() {
        // Compute current fingerprint. Brief Z R2 — Über over the corpus ROOM.
        let service = UberNodeService()
        let currentFingerprint = service.corpusHash(from: corpusRoomNodes)

        // Check if cache exists and is still valid
        if let cache = uberNodeCache,
           !cache.shouldInvalidate(currentFingerprint: currentFingerprint) {
            return  // Cache is still fresh
        }

        // Generate new clusters (over the room).
        uberNodeCache = service.generateClusters(from: corpusRoomNodes)

        if let cache = uberNodeCache {
            print("[UberNode] Generated \(cache.clusters.count) clusters from \(nodes.count) nodes")
        } else {
            print("[UberNode] No viable clusters (need weighted count >= 2.0)")
        }
    }

    /// Force regeneration of Über-node clusters (ignores cache validity).
    func invalidateUberNodeClusters() {
        uberNodeCache = nil
        refreshUberNodeClusters()
    }

    /// Schedule a debounced cluster refresh (Task 3: 500ms debounce).
    private func scheduleClusterRefresh() {
        clusterRefreshTask?.cancel()
        clusterRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            refreshUberNodeClusters()
            refreshNeighborhoods()
        }
    }

    /// Flush any pending debounced refresh and run immediately (Task 3).
    private func flushClusterRefresh() async {
        clusterRefreshTask?.cancel()
        clusterRefreshTask = nil
        refreshUberNodeClusters()
        refreshNeighborhoods()
    }

    // MARK: - Corpus analysis (explicit Analyze button + idle fallback)

    /// What summoned a corpus-analysis pass. Both levers below call the SAME
    /// underlying function — no forked logic (decisions.md 2026-07-06).
    enum AnalysisTrigger: String { case manual, idle, batchImport }

    /// The single corpus-analysis pass. Semantic layer only — clusters +
    /// neighborhoods + the deferred FM naming chain scheduled inside
    /// refreshNeighborhoods. Does NOT recompute positions: map persistence is
    /// the default ("the map is a place, not a printout" — decisions.md
    /// 2026-07-06). Self-gates via the fingerprint checks inside each refresh,
    /// so an unchanged corpus is a cheap no-op.
    func runCorpusAnalysis(trigger: AnalysisTrigger) {
        print("[Analyze] Running corpus analysis — trigger: \(trigger.rawValue)")
        refreshUberNodeClusters()
        refreshNeighborhoods()
        // Deliberate territory re-formation — the ONLY reactive path allowed to
        // re-territorialize. CanvasView observes this and re-forms; capture/cancel
        // never do (they reuse the frozen formation).
        territoryFormationRequest = UUID()
    }

    /// Arm/re-arm the foreground-idle analysis fallback. Called on capture; a
    /// burst of captures coalesces (cancel + reschedule) to one pass after the
    /// corpus settles. The fingerprint gate inside runCorpusAnalysis makes it a
    /// no-op if nothing actually changed.
    private func armIdleAnalysis() {
        idleAnalysisTask?.cancel()
        idleAnalysisTask = Task(priority: .utility) { @MainActor [weak self] in
            let window = self?.idleAnalysisWindow ?? .seconds(120)
            try? await Task.sleep(for: window)
            guard let self, !Task.isCancelled else { return }
            print("[Analyze] Idle fallback fired")
            self.runCorpusAnalysis(trigger: .idle)
        }
    }

    /// Schedule the deferred corpus-intelligence batch (neighborhood naming +
    /// corpus summary) off the launch/commit path. Debounced via cancel() so
    /// rapid successive refreshes coalesce — last write wins, same pattern as
    /// scheduleClusterRefresh. regenerateNeighborhoodMetaIfNeeded self-gates
    /// per-cluster, so a steady-state corpus produces zero FM calls here.
    private func scheduleDeferredCorpusIntelligence(priorSnapshot: [String: NeighborhoodIndexEntry]) {
        deferredIntelligenceTask?.cancel()
        deferredIntelligenceTask = Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.regenerateNeighborhoodMetaIfNeeded(priorSnapshot: priorSnapshot)
            await self.refreshCorpusSummaryIfNeeded()
        }
    }

    // MARK: - Neighborhood detection

    /// Rehydrate the in-memory `neighborhoodCache` from the persisted corpus
    /// index (Part 1 of the launch-freeze fix). Reconstructs the ephemeral
    /// `Neighborhood`/`NeighborhoodCache` shape from `NeighborhoodIndexEntry`
    /// records + the persisted `neighborhoodFingerprint` so that, for an
    /// unchanged corpus, the very next `refreshNeighborhoods()` sees a valid
    /// cache and takes the fingerprint early-return — skipping Louvain, the
    /// algorithmic-layout recompute, and the FM naming chain entirely.
    ///
    /// No-op (leaves the cache nil → treated as cold) when the index predates
    /// the `neighborhoodFingerprint` field or carries no neighborhoods. The
    /// fingerprint stored at compute time (`refreshNeighborhoods`) is exactly
    /// `NeighborhoodService.corpusFingerprint(from:)`, the same function the
    /// early-return check recomputes — so an untouched corpus matches.
    ///
    /// Mirrors `generateNeighborhoods`' output shape: neighborhoods sorted by
    /// descending member count (so the structure-change heuristic's
    /// `neighborhoods.first` largest-cluster assumption holds) and the same
    /// node→neighborhood reverse map. Reconstruction only; it does not mutate
    /// `corpusIndex`, so partition determinism on any later real recompute is
    /// preserved.
    private func rehydrateNeighborhoodCacheFromIndex() {
        guard let fingerprint = corpusIndex.neighborhoodFingerprint,
              !corpusIndex.neighborhoods.isEmpty else {
            return
        }
        let entries = Array(corpusIndex.neighborhoods.values)
        let neighborhoods: [Neighborhood] = entries.map { entry in
            Neighborhood(
                id: entry.id,
                memberNodeIDs: entry.members,
                centroid: CGPoint(x: entry.centroid.x, y: entry.centroid.y),
                memberCount: entry.memberCount
            )
        }
        .sorted { $0.memberCount > $1.memberCount }

        var nodeToNeighborhoodID: [String: String] = [:]
        for entry in entries {
            for memberID in entry.members {
                nodeToNeighborhoodID[memberID] = entry.id
            }
        }

        neighborhoodCache = NeighborhoodCache(
            neighborhoods: neighborhoods,
            nodeToNeighborhoodID: nodeToNeighborhoodID,
            unattachedNodeIDs: corpusIndex.unattachedNodes,
            routingDiagnostics: nil,
            corpusFingerprint: fingerprint,
            generatedAt: corpusIndex.updatedAt
        )
        print("[Neighborhood] Rehydrated cache from persisted index — \(neighborhoods.count) neighborhoods, fingerprint \(fingerprint.prefix(8))…")
    }

    /// Launch-path neighborhood entry point (Part 2 of the launch-freeze fix).
    /// If the rehydrated cache already matches the corpus, run
    /// `refreshNeighborhoods()` inline — it's a single fingerprint hash +
    /// compare and early-returns, giving the "cache valid: true" confirmation
    /// log. Otherwise the corpus is genuinely cold or has changed, and the
    /// heavy path (Louvain + `recomputeAlgorithmicLayout` + the deferred FM
    /// naming chain) must NOT run on the launch/first-paint path — schedule it
    /// on a low-priority Task that yields past first paint. The fingerprint
    /// gate inside `refreshNeighborhoods()` still applies, so this never
    /// double-computes.
    private func scheduleInitialNeighborhoodRefresh() {
        let currentFingerprint = NeighborhoodService().corpusFingerprint(from: corpusRoomNodes)
        if let cache = neighborhoodCache,
           !cache.shouldInvalidate(currentFingerprint: currentFingerprint) {
            refreshNeighborhoods()
            return
        }
        print("[Neighborhood] Cold/stale at launch — deferring full refresh off the launch path")
        Task(priority: .utility) { @MainActor [weak self] in
            // Yield past first paint before the heavy compute so Recents stays
            // interactive immediately; the fingerprint gate re-checks inside.
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            self.refreshNeighborhoods()
        }
    }

    /// Generate or refresh neighborhoods if needed.
    /// Called automatically after node additions when invalidation threshold is met.
    func refreshNeighborhoods() {
        // Compute current fingerprint. Brief Z R2/Z3 — neighborhoods over the corpus
        // ROOM, so adding/removing the sample can't reshape the user's neighborhoods
        // (the per-node vector is the ABSOLUTE card-gist embedding, so the same room
        // set yields the same partition regardless of what else is on disk).
        let service = NeighborhoodService()
        let currentFingerprint = service.corpusFingerprint(from: corpusRoomNodes)

        // Check if cache exists and is still valid
        if let cache = neighborhoodCache,
           !cache.shouldInvalidate(currentFingerprint: currentFingerprint) {
            print("[Neighborhood] refreshNeighborhoods() called — cache valid: true, fingerprint match: true")
            return  // Cache is still fresh
        }

        let hadCache = neighborhoodCache != nil
        let previousNeighborhoodCount = neighborhoodCache?.neighborhoods.count ?? 0
        let previousLargestMemberCount = neighborhoodCache?.neighborhoods.first?.memberCount ?? 0
        print("[Neighborhood] refreshNeighborhoods() called — cache valid: false, fingerprint match: \(hadCache ? "false" : "n/a (no cache)")")

        // Build previous member sets from the persisted index so the service
        // can Jaccard-match fresh clusters to old ones (AT21 Cat A1).
        let previousMembers: [String: Set<String>] = corpusIndex.neighborhoods.mapValues { Set($0.members) }

        // SB126 Stage 1 — full pre-update snapshot. The trigger rule compares fresh
        // neighborhoods against this snapshot; the upsert step (carry-forward of
        // description/embedding/sampledMemberIDs) reads from the live state, which
        // is the same content until the upsert iteration overwrites it.
        let priorNeighborhoodSnapshot = corpusIndex.neighborhoods

        // Generate new neighborhoods (over the room).
        neighborhoodCache = service.generateNeighborhoods(
            from: corpusRoomNodes,
            layoutPositions: canvasLayout.positions,
            previousMembers: previousMembers
        )

        if let cache = neighborhoodCache {
            let newNeighborhoodCount = cache.neighborhoods.count
            let newLargestMemberCount = cache.neighborhoods.first?.memberCount ?? 0
            print("[Neighborhood] Computed \(newNeighborhoodCount) neighborhoods from \(nodes.count) nodes (largest: \(newLargestMemberCount) members)")

            // Check if neighborhood structure changed significantly
            let countDelta = abs(newNeighborhoodCount - previousNeighborhoodCount)
            let largestCountChange = previousLargestMemberCount > 0 ?
                abs(Double(newLargestMemberCount - previousLargestMemberCount)) / Double(previousLargestMemberCount) : 0

            if countDelta >= 3 || largestCountChange >= 0.3 {
                // Structure changed, but positions are NOT reshuffled here — map
                // persistence is the default (decisions.md 2026-07-06: "the map is
                // a place, not a printout"). Existing nodes keep their geography;
                // the semantic layer (neighborhoods/hues/naming) refreshes below.
                // A real Map-v2 drift layout (new nodes settling toward their
                // neighborhood while existing nodes stay put) is the deferred
                // follow-up — ws-canvas-layout-tag-anchored.
                print("[Neighborhood] Significant structure change detected (count Δ\(countDelta), largest member Δ\(String(format: "%.1f", largestCountChange * 100))%) — positions frozen (map persistence)")
            }

            updateCorpusIndexNeighborhoodLayer(cache: cache)
            updateCorpusIndexTagLayer()
            // SB137 Stage A — rewritten from scratch each refresh; not persisted
            // on the Node itself, so unattached status self-corrects when a
            // node gains routable signal.
            corpusIndex.unattachedNodes = cache.unattachedNodeIDs
            if !cache.unattachedNodeIDs.isEmpty {
                print("[Neighborhood][SB137] \(cache.unattachedNodeIDs.count) node(s) unattached after isolate routing")
            }
            if let diagnostics = cache.routingDiagnostics {
                logRoutingDiagnostics(diagnostics)
                Task {
                    try? await self.service.saveRoutingDiagnostics(diagnostics)
                }
            }
            corpusIndex.neighborhoodFingerprint = currentFingerprint
            corpusIndex.updatedAt = Date()
            let indexSnapshot = corpusIndex
            Task {
                try? await self.service.saveCorpusIndex(indexSnapshot)
            }
            // Layer 2: defer corpus-intelligence FM (neighborhood naming + summary)
            // off the launch/commit path. regenerateNeighborhoodMetaIfNeeded
            // self-gates per-cluster — with the deterministic partition, an
            // unchanged corpus produces no candidates and zero FM calls.
            let snapshotForDeferred = priorNeighborhoodSnapshot
            scheduleDeferredCorpusIntelligence(priorSnapshot: snapshotForDeferred)
        } else {
            print("[Neighborhood] No viable neighborhoods (corpus too small or untagged)")
        }
    }

    /// Upserts neighborhood entries into the corpus index. Existing neighborhoods keep their
    /// hue, any FM-generated name, and the SB126 Stage 1 derived fields (`description`,
    /// `descriptionEmbedding`, `sampledMemberIDs`) — those are overwritten only when the
    /// trigger rule in `regenerateNeighborhoodMetaIfNeeded` fires for that neighborhood.
    /// After upsert, prunes any persisted entry whose ID isn't in the fresh Louvain output
    /// (AT21 Cat A2 — garbage collection).
    private func updateCorpusIndexNeighborhoodLayer(cache: NeighborhoodCache) {
        let freshIDs = Set(cache.neighborhoods.map { $0.id })
        let newNeighborhoods = cache.neighborhoods.filter { corpusIndex.neighborhoods[$0.id] == nil }
        let totalNew = newNeighborhoods.count
        var newIndex = 0

        for neighborhood in cache.neighborhoods {
            var tagFrequency: [String: Int] = [:]
            for memberID in neighborhood.memberNodeIDs {
                guard let node = nodes.first(where: { $0.id == memberID }) else { continue }
                for tag in node.tags {
                    tagFrequency[tag, default: 0] += 1
                }
            }
            // Total order: frequency desc, then tag name asc as deterministic
            // tie-break. Without this, value-only sort + Dictionary iteration
            // order let frequency-tied tags rotate run-to-run, faking a
            // dominantTags shift that drained descriptionAttempts and re-fired
            // the regenerate chain on otherwise-frozen clusters.
            let dominantTags = tagFrequency
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(3)
                .map { $0.key }

            let existing = corpusIndex.neighborhoods[neighborhood.id]
            let hue: Double
            if let existing {
                hue = existing.hue
            } else {
                hue = totalNew > 0 ? (Double(newIndex) / Double(totalNew)) * 360.0 : 0.0
                newIndex += 1
            }

            // Preserve a non-fallback name across refreshes. Stable cluster IDs (Cat A1)
            // mean an FM-generated name attached to this ID is still valid; without this
            // preservation, every refresh would re-trigger the SB126 chain.
            let fallbackName = dominantTags.first ?? neighborhood.id
            let name: String
            if let existingName = existing?.name,
               existingName != neighborhood.id,
               !dominantTags.contains(existingName) {
                name = existingName
            } else {
                name = fallbackName
            }

            // SB126 Stage 1 — carry forward derived fields. The trigger-driven chain
            // overwrites these for the neighborhoods that actually need recomputation;
            // every other neighborhood keeps its persisted description, embedding, and
            // sampled members across refreshes.
            let description = existing?.description ?? ""
            let descriptionEmbedding = existing?.descriptionEmbedding ?? []
            let sampledMemberIDs = existing?.sampledMemberIDs ?? []

            // SB126 Stage 2 — descriptionAttempts carries forward, but a meaningful
            // dominant_tags shift resets it so a previously-stuck cluster gets a
            // fresh attempt budget against the new tag profile.
            let descriptionAttempts: Int = {
                guard let existing else { return 0 }
                let freshSet = Set(dominantTags)
                let priorSet = Set(existing.dominantTags)
                let union = freshSet.union(priorSet)
                if !union.isEmpty {
                    let jaccard = Double(freshSet.intersection(priorSet).count) / Double(union.count)
                    if (1.0 - jaccard) > 0.30 { return 0 }
                }
                return existing.descriptionAttempts
            }()

            corpusIndex.neighborhoods[neighborhood.id] = NeighborhoodIndexEntry(
                id: neighborhood.id,
                name: name,
                memberCount: neighborhood.memberCount,
                dominantTags: dominantTags,
                members: neighborhood.memberNodeIDs.sorted(),
                centroid: IndexPoint(x: Double(neighborhood.centroid.x), y: Double(neighborhood.centroid.y)),
                cohesionScore: 1.0,
                hue: hue,
                description: description,
                descriptionEmbedding: descriptionEmbedding,
                sampledMemberIDs: sampledMemberIDs,
                descriptionAttempts: descriptionAttempts
            )
        }

        // Garbage-collect persisted neighborhoods that didn't survive this Louvain pass.
        let stalePersistedIDs = corpusIndex.neighborhoods.keys.filter { !freshIDs.contains($0) }
        for staleID in stalePersistedIDs {
            corpusIndex.neighborhoods.removeValue(forKey: staleID)
        }
    }

    /// Regenerates the corpus summary via FM if missing or if the node count has drifted by 20+
    /// since the last summary. If the model is unavailable, leaves the existing summary in place.
    private func refreshCorpusSummaryIfNeeded() async {
        // Brief Z R2 — the corpus summary describes the user's ROOM, not the sample.
        let room = corpusRoomNodes
        let prevCount = corpusIndex.summary?.nodeCount ?? 0
        let needsRefresh = corpusIndex.summary == nil || abs(room.count - prevCount) >= 20
        guard needsRefresh else { return }
        let aiSvc = AIService()
        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date.distantPast
        let recentCaptureCount = room.reduce(into: 0) { acc, node in
            if node.createdAt >= cutoff { acc += 1 }
        }
        guard let result = await aiSvc.generateCorpusSummary(
            index: corpusIndex,
            nodeCount: room.count,
            recentCaptureCount: recentCaptureCount
        ) else { return }
        let summary = CorpusSummary(
            nodeCount: room.count,
            tagCount: corpusIndex.tags.count,
            neighborhoodCount: corpusIndex.neighborhoods.count,
            dominantThemes: result.dominantThemes,
            recentDominantTags: result.recentDominantTags,
            anomalies: CorpusAnomalies(staleTags: result.staleTags),
            summaryText: result.summaryText,
            generatedAt: Date()
        )
        corpusIndex.summary = summary
        corpusIndex.updatedAt = Date()
        let snapshot = corpusIndex
        try? await service.saveCorpusIndex(snapshot)
    }

    /// SB126 Stage 1 — trigger-driven regeneration of neighborhood description,
    /// description embedding, sampled members, and name. The trigger rule fires
    /// per-neighborhood when ANY of:
    ///   - the cluster is genuinely new (no prior snapshot entry)
    ///   - the persisted description embedding is empty (legacy / never run)
    ///   - dominant_tags Jaccard distance vs. prior > 0.30
    ///   - member_count delta vs. prior ≥ 25%
    /// Otherwise the persisted derived fields carry forward unchanged. Runs as
    /// fire-and-forget so `refreshNeighborhoods` never blocks on FM calls.
    private func regenerateNeighborhoodMetaIfNeeded(priorSnapshot: [String: NeighborhoodIndexEntry]) {
        let candidates: [NeighborhoodIndexEntry] = corpusIndex.neighborhoods.values.compactMap { entry in
            guard !entry.dominantTags.isEmpty else { return nil }
            guard !entry.members.isEmpty else { return nil }

            let prior = priorSnapshot[entry.id]
            guard let prior else { return entry }                  // genuinely new

            // SB126 Stage 2 — empty-embedding retry is gated by descriptionAttempts.
            // Tech/Work-style clusters where Call A keeps returning nil reach the
            // ceiling and stop firing the chain until dominant_tags shifts (which
            // resets attempts to 0 in updateCorpusIndexNeighborhoodLayer).
            if prior.descriptionEmbedding.isEmpty && entry.descriptionAttempts < 3 {
                return entry
            }

            let freshSet = Set(entry.dominantTags)
            let priorSet = Set(prior.dominantTags)
            let union = freshSet.union(priorSet)
            if !union.isEmpty {
                let jaccard = Double(freshSet.intersection(priorSet).count) / Double(union.count)
                if (1.0 - jaccard) > 0.30 { return entry }
            }

            if prior.memberCount > 0 {
                let delta = abs(Double(entry.memberCount - prior.memberCount)) / Double(prior.memberCount)
                if delta >= 0.25 { return entry }
            }
            return nil
        }

        guard !candidates.isEmpty else {
            print("[Neighborhood][SB126] No neighborhoods triggered chain — derived fields carried forward")
            return
        }
        let candidateIDs = candidates.map { $0.id }
        print("[Neighborhood][SB126] Trigger fired for \(candidateIDs.count) of \(corpusIndex.neighborhoods.count) neighborhoods")

        Task {
            let embedder = NLEmbedding.sentenceEmbedding(for: .english)
            if embedder == nil {
                print("[Neighborhood][SB126] NLEmbedding unavailable — descriptions land but embeddings won't")
            }
            let aiSvc = AIService()
            for id in candidateIDs {
                await runNeighborhoodChain(
                    neighborhoodID: id,
                    priorSnapshot: priorSnapshot,
                    embedder: embedder,
                    aiSvc: aiSvc
                )
            }
            print("[Neighborhood][SB126] Chain complete for \(candidateIDs.count) neighborhoods")
        }
    }

    /// Per-neighborhood orchestration: sample → Call A → embed → Call B → persist.
    /// Each successful step writes back to `corpusIndex.neighborhoods` and saves a
    /// snapshot so partial progress survives interruption.
    private func runNeighborhoodChain(
        neighborhoodID: String,
        priorSnapshot: [String: NeighborhoodIndexEntry],
        embedder: NLEmbedding?,
        aiSvc: AIService
    ) async {
        guard var entry = corpusIndex.neighborhoods[neighborhoodID] else { return }
        let prior = priorSnapshot[neighborhoodID]

        // Treat a fallback-shaped prior name (id or dominant-tag) as "no real prior name."
        let priorName: String? = {
            guard let prior else { return nil }
            let n = prior.name
            if n.isEmpty || n == prior.id { return nil }
            if prior.dominantTags.contains(n) { return nil }
            return n
        }()
        let priorDescription: String? = {
            guard let prior, !prior.description.isEmpty else { return nil }
            return prior.description
        }()

        // Sample 8 members deterministically (3 central, 2 recent, 3 seeded random).
        let sampledIDs = sampleMemberIDs(for: entry)
        entry.sampledMemberIDs = sampledIDs

        let excerpts: [(title: String, snippet: String)] = sampledIDs.compactMap { nid in
            guard let node = nodes.first(where: { $0.id == nid }) else { return nil }
            let snippet = String(extractNodeContent(node).prefix(80))
            return (node.title, snippet)
        }
        let coPairs = topCoOccurrencePairs(for: entry.dominantTags, limit: 8)

        guard let description = await aiSvc.characterizeNeighborhood(
            dominantTags: entry.dominantTags,
            topCoOccurrences: coPairs,
            memberExcerpts: excerpts,
            priorName: priorName,
            priorDescription: priorDescription
        ) else {
            // SB126 Stage 2 — increment the per-cluster Call A backoff counter.
            // Once it hits 3 with no embedding, the trigger rule stops firing
            // for this cluster until dominant_tags shifts.
            let newAttempts = (corpusIndex.neighborhoods[neighborhoodID]?.descriptionAttempts ?? 0) + 1
            print("[Neighborhood][SB126] Call A returned nil for \(neighborhoodID) — descriptionAttempts → \(newAttempts)")
            corpusIndex.neighborhoods[neighborhoodID]?.sampledMemberIDs = sampledIDs
            corpusIndex.neighborhoods[neighborhoodID]?.descriptionAttempts = newAttempts
            corpusIndex.updatedAt = Date()
            let snapshot = corpusIndex
            try? await service.saveCorpusIndex(snapshot)
            return
        }
        entry.description = description

        // SB126 Stage 2 — only reset the backoff counter on FULL success
        // (text + embedding). A text-only success with no embedding leaves the
        // cluster with an empty descriptionEmbedding, which the trigger rule
        // treats as "retry" — without counting that retry, the chain would
        // re-fire forever. Embedder == nil is a device-wide NLEmbedding outage,
        // transient, so leave attempts AND any prior embedding alone.
        if let embedder, let vector = embedder.vector(for: description) {
            entry.descriptionEmbedding = vector.map { Float($0) }
            entry.descriptionAttempts = 0
        } else if embedder != nil {
            let n = (corpusIndex.neighborhoods[neighborhoodID]?.descriptionAttempts ?? 0) + 1
            print("[Neighborhood][SB126] Embedding produced no vector for \(neighborhoodID) — descriptionAttempts → \(n)")
            entry.descriptionAttempts = n
        }

        // Sibling list = current peers (not self), excluding fallback names so the
        // model isn't anchored on dominant-tag stand-ins. Top 20 by memberCount.
        let siblingNames = corpusIndex.neighborhoods.values
            .filter { other in
                guard other.id != neighborhoodID else { return false }
                guard !other.name.isEmpty, other.name != other.id else { return false }
                if other.dominantTags.contains(other.name) { return false }
                return true
            }
            .sorted { $0.memberCount > $1.memberCount }
            .prefix(20)
            .map { $0.name }

        if let name = await aiSvc.nameNeighborhood(
            description: description,
            siblingNames: Array(siblingNames),
            priorName: priorName
        ) {
            entry.name = name
        } else {
            print("[Neighborhood][SB126] Call B returned nil for \(neighborhoodID) — keeping existing name")
        }

        corpusIndex.neighborhoods[neighborhoodID] = entry
        corpusIndex.updatedAt = Date()
        let snapshot = corpusIndex
        try? await service.saveCorpusIndex(snapshot)
    }

    /// SB126 Stage 1 — deterministic 3+3+2 member sampler. 3 most-central
    /// (highest dominant-tag-match count, tie-break oldest first), 2 most-recent
    /// (by createdAt), 3 random from the remainder seeded by the neighborhood ID
    /// so the same cluster draws the same random members run-to-run unless the
    /// trigger rule re-samples. Falls back to "all members" when fewer than 8.
    private func sampleMemberIDs(for entry: NeighborhoodIndexEntry) -> [String] {
        let memberNodes = entry.members.compactMap { id in
            nodes.first(where: { $0.id == id })
        }
        guard !memberNodes.isEmpty else { return [] }
        if memberNodes.count <= 8 {
            return memberNodes.map { $0.id }
        }

        let dominant = Set(entry.dominantTags)

        let scored = memberNodes.map { node -> (id: String, score: Int, ts: Date) in
            let score = node.tags.filter { dominant.contains($0) }.count
            return (node.id, score, node.createdAt)
        }
        let central = scored.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.ts < $1.ts
        }.prefix(3).map { $0.id }
        let centralSet = Set(central)

        let recent = memberNodes
            .filter { !centralSet.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(2)
            .map { $0.id }
        let chosenSet = centralSet.union(recent)

        var rng = SeededRNG(seed: stableSeed(entry.id))
        let pool = memberNodes.filter { !chosenSet.contains($0.id) }.map { $0.id }
        let random = pool.shuffled(using: &rng).prefix(3)

        return central + recent + Array(random)
    }

    /// SB126 Stage 1 — top tag co-occurrence pairs that involve any of the given
    /// dominant tags. Pulled from the persisted `co_occurrence` data populated
    /// by AT21. Pairs are canonicalized so A↔B and B↔A aren't double-counted.
    private func topCoOccurrencePairs(for dominantTags: [String], limit: Int) -> [(pair: String, count: Int)] {
        var pairs: [(pair: String, count: Int)] = []
        var seen = Set<String>()
        for tag in dominantTags {
            guard let entry = corpusIndex.tags[tag] else { continue }
            for relation in entry.coOccurrence {
                let canonical = [tag, relation.tag].sorted().joined(separator: "\u{1F}")
                if seen.insert(canonical).inserted {
                    let display = canonical.replacingOccurrences(of: "\u{1F}", with: " ↔ ")
                    pairs.append((pair: display, count: Int(relation.score)))
                }
            }
        }
        return pairs.sorted { $0.count > $1.count }.prefix(limit).map { $0 }
    }

    /// SB126 Stage 1 — node content extraction for member excerpts. Mirrors
    /// `AIService.extractContent` but stays on @MainActor so the sampler can
    /// call it without an actor hop.
    private func extractNodeContent(_ node: Node) -> String {
        node.countedItems.compactMap { item -> String? in   // Arc B — a verbatim extracted copy counts once
            // Brief BQ2 — `meaningfulText` trims whitespace/newlines so a blank scaffold Note
            // doesn't shift the content hash (a stray `\n` used to make the hash differ from the
            // matrices' scaffold-less nodes AND count as authored content).
            switch item.type {
            case .text:              return AIService.meaningfulText(item.content)
            case .audio, .video:     return AIService.meaningfulText(item.transcript)
            case .image:             return AIService.meaningfulText(item.description)
            case .document:          return AIService.documentText(item)   // live-15 (1): its extracted text
            case .link:              return AIService.meaningfulText([item.title, item.preview].compactMap { $0 }.joined(separator: " "))
            case .imageVideo:        return nil
            case .rating, .field, .chats:  return nil
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: - SB126 Stage 2 — corpus-aware processNode helpers

    /// Cosine similarity for two equal-length [Float] vectors. Returns 0 for
    /// degenerate inputs (mismatched length or zero magnitude) — the caller
    /// treats those as "no signal" and falls back to the lexical path.
    /// ★ Was a silent 0 on mismatch. Retrieval-shaped (node vector vs collection description), so
    /// the embedder must match; the channel deliberately need not.
    private func cosine(_ a: [Float], _ b: [Float]) -> Double {
        if a.count != b.count, !a.isEmpty, !b.isEmpty {
            VectorBasisGuard.requireSameEmbedder(.inferred(dimension: a.count, channel: "node"),
                                                 .inferred(dimension: b.count, channel: "description"),
                                                 site: "CorpusStore.cosine")
        }
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var dot: Double = 0
        var na: Double = 0
        var nb: Double = 0
        for i in 0..<a.count {
            let x = Double(a[i])
            let y = Double(b[i])
            dot += x * y
            na += x * x
            nb += y * y
        }
        let denom = (na.squareRoot()) * (nb.squareRoot())
        return denom > 0 ? dot / denom : 0
    }

    /// SB126 Stage 2 — sentence embedding for the node's extracted content.
    /// Returns nil when content is empty or NLEmbedding has no vector
    /// (e.g. very short or all-stopword content). Computed once per node
    /// during the corpus-aware path and persisted to `node.contentEmbedding`.
    private func computeNodeEmbedding(for node: Node) -> [Float]? {
        let raw = extractNodeContent(node)
        guard !raw.isEmpty else { return nil }
        guard let embedder = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        guard let vector = embedder.vector(for: raw) else { return nil }
        return vector.map { Float($0) }
    }

    /// SB126 Stage 2 — top-K neighborhood digests for the FM context window.
    /// Primary signal: cosine similarity between the node embedding and each
    /// neighborhood's `descriptionEmbedding`. Lexical fallback (token overlap
    /// against `dominantTags`) handles two cases: the node has no embedding,
    /// or no neighborhood has a description embedding yet (cold corpus).
    /// Excludes neighborhoods with empty `dominantTags` since they can't help
    /// the FM ground its tag choice.
    private func prefilterNeighborhoods(
        for node: Node,
        nodeEmbedding: [Float]?,
        K: Int = 5
    ) -> [NeighborhoodDigest] {
        let candidates = corpusIndex.neighborhoods.values.filter { !$0.dominantTags.isEmpty }
        guard !candidates.isEmpty else { return [] }

        let usableEmbeddings = candidates.contains { !$0.descriptionEmbedding.isEmpty }
        let scored: [(entry: NeighborhoodIndexEntry, score: Double)]

        if let nodeEmbedding, usableEmbeddings {
            scored = candidates.map { entry in
                let s = entry.descriptionEmbedding.isEmpty
                    ? 0.0
                    : cosine(nodeEmbedding, entry.descriptionEmbedding)
                return (entry, s)
            }
        } else {
            // Lexical fallback — token overlap between node content and the
            // neighborhood's dominant tags. Cheap and good enough as a backup.
            let raw = extractNodeContent(node).lowercased()
            let nodeTokens = Set(raw.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            scored = candidates.map { entry in
                let overlap = entry.dominantTags.reduce(0) { acc, tag in
                    nodeTokens.contains(tag.lowercased()) ? acc + 1 : acc
                }
                return (entry, Double(overlap))
            }
        }

        return scored
            .filter { $0.score > 0 }
            .sorted { $0.score > $1.score }
            .prefix(K)
            .map { (entry, _) in
                NeighborhoodDigest(
                    id: entry.id,
                    name: entry.name,
                    description: entry.description,
                    dominantTags: entry.dominantTags
                )
            }
    }

    /// SB126 Stage 2 — top-N tags by usage count, each annotated with its top-2
    /// co-occurring tags from the persisted index. Read from the existing tag
    /// layer so this is purely deterministic — no FM, no recompute.
    private func topTagsForProcessNode(N: Int = 12) -> [TagDigest] {
        corpusIndex.tags.values
            .sorted { $0.usageCount > $1.usageCount }
            .prefix(N)
            .map { entry in
                let topCo = entry.coOccurrence
                    .sorted { $0.score > $1.score }
                    .prefix(2)
                    .map { $0.tag }
                return TagDigest(
                    name: entry.name,
                    usageCount: entry.usageCount,
                    topCoOccurring: Array(topCo)
                )
            }
    }

    /// Fire-and-forget FM call to populate cold-start similarity for a newly added tag.
    /// SB126 Stage 3: narrowed to tags with `usage_count < 5` (lift takes over for
    /// established tags during index refresh). Idempotent: skips if `topSimilarTags`
    /// is already populated. Never blocks tag creation.
    private func computeTagSimilarityIfNeeded(for tagName: String) {
        let existingEntry = corpusIndex.tags[tagName]
        if let existingEntry, !existingEntry.topSimilarTags.isEmpty { return }
        let currentUsage = existingEntry?.usageCount ?? nodes.filter { $0.tags.contains(tagName) }.count
        guard currentUsage < 5 else { return }  // lift will populate during next refresh
        let existingNames = tags.map { $0.name }.filter { $0 != tagName }
        guard !existingNames.isEmpty else { return }
        Task {
            let aiSvc = AIService()
            guard let relations = await aiSvc.computeTagSimilarity(newTag: tagName, existingTags: existingNames) else { return }
            let similarities: [TagSimilarity] = relations.map {
                TagSimilarity(tagID: $0.tag, lift: $0.score, similarityKind: nil)
            }
            if corpusIndex.tags[tagName] == nil {
                let usageCount = nodes.filter { $0.tags.contains(tagName) }.count
                let userSourced = nodes.contains { $0.tagSources[tagName]?.source == .user }
                corpusIndex.tags[tagName] = TagIndexEntry(
                    name: tagName,
                    usageCount: usageCount,
                    origin: userSourced ? .user : .model,
                    coOccurrence: [],
                    semanticSimilarity: [],
                    similarityKind: nil,
                    topSimilarTags: similarities
                )
            } else {
                corpusIndex.tags[tagName]?.topSimilarTags = similarities
            }
            corpusIndex.updatedAt = Date()
            let snapshot = corpusIndex
            try? await service.saveCorpusIndex(snapshot)
        }
    }

    /// Full recompute of the tag layer of the corpus index from current nodes (AT21 Cat B).
    /// Always runs on a full corpus pass — incremental maintenance is a known source of drift,
    /// and the corpus is small enough that recompute is cheap.
    ///
    /// - `usage_count`: number of nodes whose `tags` array contains the tag (Cat B1).
    /// - `origin`: `.user` if any node carries this tag with `.user` provenance in
    ///   `tagSources`, else `.model` (Cat B2).
    /// - `co_occurrence`: top 10 tags by joint occurrence count, sorted desc, stored as
    ///   `[TagRelation]` where `score` carries the integer count cast to Double (Cat B3).
    /// - `top_similar_tags` (SB126 Stage 3): deterministic lift-based similarity for tags
    ///   with `usage_count >= 5`. Cold-start tags carry forward FM-derived entries.
    ///
    /// `semanticSimilarity` is preserved across rebuilds — legacy field from pre-Stage-3.
    /// Stale entries (tags no longer in the live vocabulary) are dropped, mirroring the
    /// neighborhood layer's GC.
    private func updateCorpusIndexTagLayer() {
        // usage_count: corpus-wide count per tag name.
        var usageCount: [String: Int] = [:]
        for tag in tags { usageCount[tag.name] = 0 }
        for node in nodes {
            for tagName in node.tags {
                usageCount[tagName, default: 0] += 1
            }
        }

        // origin: any node carrying this tag with .user provenance flips it to .user.
        var hasUserOrigin = Set<String>()
        for node in nodes {
            for (tagName, origin) in node.tagSources where origin.source == .user {
                hasUserOrigin.insert(tagName)
            }
        }

        // co_occurrence: per-tag joint counts.
        var coOccurrence: [String: [String: Int]] = [:]
        for node in nodes {
            let nodeTags = node.tags
            guard nodeTags.count >= 2 else { continue }
            for i in 0..<nodeTags.count {
                for j in 0..<nodeTags.count where i != j {
                    coOccurrence[nodeTags[i], default: [:]][nodeTags[j], default: 0] += 1
                }
            }
        }

        // SB126 Stage 3 — N for the lift formula: nodes carrying at least one tag.
        let totalTaggedNodes = nodes.reduce(into: 0) { acc, node in
            if !node.tags.isEmpty { acc += 1 }
        }

        // Rebuild in place, preserving semanticSimilarity (legacy) and topSimilarTags
        // for cold-start tags (usage_count < 5). Lift-derived entries are recomputed
        // every refresh for established tags.
        for tag in tags {
            let existingSimilarity = corpusIndex.tags[tag.name]?.semanticSimilarity ?? []
            let existingTopSimilar = corpusIndex.tags[tag.name]?.topSimilarTags ?? []
            let count = usageCount[tag.name] ?? 0
            let origin: TagSource = hasUserOrigin.contains(tag.name) ? .user : .model

            let topCo: [TagRelation] = (coOccurrence[tag.name] ?? [:])
                .sorted { $0.value > $1.value }
                .prefix(10)
                .map { TagRelation(tag: $0.key, score: Double($0.value)) }

            let topSimilar: [TagSimilarity]
            if count >= 5 {
                topSimilar = computeLiftSimilarities(
                    for: tag.name,
                    usageCount: usageCount,
                    coOccurrence: coOccurrence,
                    totalTaggedNodes: totalTaggedNodes
                )
            } else {
                // Cold-start: preserve FM-derived entries until usage crosses 5.
                topSimilar = existingTopSimilar
            }

            corpusIndex.tags[tag.name] = TagIndexEntry(
                name: tag.name,
                usageCount: count,
                origin: origin,
                coOccurrence: topCo,
                semanticSimilarity: existingSimilarity,
                similarityKind: corpusIndex.tags[tag.name]?.similarityKind,
                topSimilarTags: topSimilar
            )
        }

        // Drop stale entries for tags no longer in the live vocabulary.
        let validNames = Set(tags.map { $0.name })
        for staleName in corpusIndex.tags.keys where !validNames.contains(staleName) {
            corpusIndex.tags.removeValue(forKey: staleName)
        }
    }

    /// SB126 Stage 3 — deterministic lift-based similarity for one tag.
    /// `lift(A, B) = (n_AB * N) / (n_A * n_B)`.
    /// Floors: lift > 1.5 (weak signal), n_AB >= 3 (spurious pairs from rare tags).
    /// Cap: top 5 by lift, descending. Caller guards with `n_A >= 5`.
    private func computeLiftSimilarities(
        for tagName: String,
        usageCount: [String: Int],
        coOccurrence: [String: [String: Int]],
        totalTaggedNodes: Int
    ) -> [TagSimilarity] {
        guard totalTaggedNodes > 0 else { return [] }
        let nA = usageCount[tagName] ?? 0
        guard nA > 0 else { return [] }
        let pairs = coOccurrence[tagName] ?? [:]
        var entries: [TagSimilarity] = []
        for (otherName, nAB) in pairs {
            guard nAB >= 3 else { continue }
            let nB = usageCount[otherName] ?? 0
            guard nB > 0 else { continue }
            let lift = (Double(nAB) * Double(totalTaggedNodes)) / (Double(nA) * Double(nB))
            guard lift > 1.5 else { continue }
            entries.append(TagSimilarity(tagID: otherName, lift: lift, similarityKind: nil))
        }
        entries.sort { $0.lift > $1.lift }
        return Array(entries.prefix(5))
    }

    /// Force regeneration of neighborhoods (ignores cache validity).
    func invalidateNeighborhoods() {
        neighborhoodCache = nil
        refreshNeighborhoods()
    }

    /// SB137 Stage A — emit a compact distribution summary for the routing pass
    /// so the cosine threshold can be tuned from console output without needing
    /// the sidecar JSON. Logs only the percentile cuts and totals, not every
    /// per-node sample (those go to `corpus_routing_diagnostics.json`).
    private func logRoutingDiagnostics(_ d: RoutingDiagnostics) {
        let isolateScores = d.isolateBestCosines.map { $0.bestCosine }
        let inClusterScores = d.inClusterCosines.map { $0.cosine }
        let routedAboveThreshold = isolateScores.filter { $0 >= d.thresholdUsed }.count

        print("""
        [Routing][SB137] threshold=\(String(format: "%.3f", d.thresholdUsed)) \
        isolates=\(d.totalIsolates) (with_emb=\(d.isolatesWithEmbedding), no_emb=\(d.isolatesNoEmbedding)) \
        routable_targets=\(d.routableTargetCount) routed=\(routedAboveThreshold)
        """)
        print("[Routing][SB137] isolate_cosines  \(percentileSummary(isolateScores))")
        print("[Routing][SB137] in_cluster_cos   \(percentileSummary(inClusterScores))")
    }

    private func percentileSummary(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "n=0" }
        let sorted = values.sorted()
        func pct(_ p: Double) -> Double {
            let idx = Int((p * Double(sorted.count - 1)).rounded())
            return sorted[max(0, min(sorted.count - 1, idx))]
        }
        let f = { (v: Double) in String(format: "%.3f", v) }
        return "n=\(sorted.count) min=\(f(sorted.first!)) p25=\(f(pct(0.25))) p50=\(f(pct(0.5))) p75=\(f(pct(0.75))) max=\(f(sorted.last!))"
    }

    // MARK: - Algorithmic layout

    /// Recompute layout using LayoutService and update canvasLayout.
    /// Converts from SpriteKit (y-up) to SwiftUI (y-down) convention.
    private func recomputeAlgorithmicLayout(reason: String) {
        print("[Layout] Computing algorithmic layout for \(nodes.count) nodes across \(neighborhoodCache?.neighborhoods.count ?? 0) neighborhoods — reason: \(reason)")

        // Convert existing layout to SpriteKit convention (y-up)
        let existingPositionsSK = canvasLayout.positions.mapValues { pos in
            CGPoint(x: pos.x, y: -pos.y)
        }

        // Compute new layout (positions + radii)
        let layoutResult = layoutService.computeAlgorithmicLayout(
            nodes: nodes,
            neighborhoodCache: neighborhoodCache,
            existingPositions: existingPositionsSK
        )

        // Store radii (not persisted; recomputed each pass)
        nodeRadii = layoutResult.radii

        // Convert back to SwiftUI convention (y-down) and update canvasLayout
        var newLayout = canvasLayout
        for (nodeID, posSK) in layoutResult.positions {
            newLayout.positions[nodeID] = CanvasPosition(x: posSK.x, y: -posSK.y)
        }
        newLayout.updatedAt = Date()

        // Persist to disk
        Task {
            do {
                try await service.saveCanvasLayout(newLayout)
                canvasLayout = newLayout
                canvasNeedsSync = UUID()
                print("[Layout] Animating \(layoutResult.positions.count) node positions")
            } catch {
                print("[Layout] ERROR saving layout: \(error)")
            }
        }
    }

    // MARK: - File resolution

    func itemFileURL(for item: NodeItem, nodeID: String) async -> URL? {
        guard let file = item.file else { return nil }
        return await service.resolveItemPath(nodeID: nodeID, relativePath: file)
    }

    /// Stage 4.2 commit 3 — resolves a `GalleryItem` sidecar URL. Reads off
    /// `GalleryItem.file` (which encodes the file's id-based path
    /// `items/<GalleryItem.id>.<ext>`) and falls back to the parent
    /// `NodeItem.file` if provided — useful for migrated single-item entries
    /// where `GalleryItem.id == NodeItem.id` makes both paths identical and
    /// either resolves equivalently. New gallery items (appended via "+") use
    /// fresh UUIDs that don't collide with the parent's legacy `file`.
    func resolveGalleryItemURL(
        _ galleryItem: GalleryItem,
        nodeID: String,
        fallbackParentItem: NodeItem? = nil
    ) async -> URL? {
        if let url = await service.resolveItemPath(nodeID: nodeID, relativePath: galleryItem.file) {
            return url
        }
        if let parent = fallbackParentItem, let parentFile = parent.file {
            return await service.resolveItemPath(nodeID: nodeID, relativePath: parentFile)
        }
        return nil
    }

    // MARK: - Inline images (ws-note-primitive)

    /// Persists a picked image as a standalone `.imageVideo` item (same storage
    /// as any image — no schema change) and returns its id, so the note editor
    /// can insert an `![](airpad-image:<id>)` attachment token referencing it.
    /// The item renders inline in the note (NodeDetailView filters it out of the
    /// standalone payload list), not as a gallery card.
    @discardableResult
    func addInlineImageItem(nodeID: String, sourceURL: URL, fileExtension: String) async -> String? {
        guard nodes.contains(where: { $0.id == nodeID }) else { return nil }
        let now = Date()
        // One id for the entry, its GalleryItem, and the file — matches the
        // codebase's single-media convention (GalleryItem.id == NodeItem.id) so
        // `deleteEntry`'s file cleanup (keyed on the item id) removes the image.
        let itemID = UUID().uuidString
        let pending = PendingMediaItem(
            itemID: itemID,
            mediaType: .image,
            sourceURL: sourceURL,
            fileExtension: fileExtension
        )
        await persistMediaFiles([pending], nodeID: nodeID)
        let gallery = GalleryItem(
            id: itemID,
            mediaType: .image,
            file: "items/\(itemID).\(fileExtension)",
            aspectRatio: nil,
            capturedAt: now
        )
        let entry = NodeItem(
            id: itemID,
            type: .imageVideo,
            createdAt: now,
            file: gallery.file,
            description: nil,
            displayName: nil,
            mediaItems: [gallery],
            viewMode: nil
        )
        await appendItemToNode(nodeID: nodeID, item: entry)
        return itemID
    }

    /// Loads the image for an inline-image item id (from an
    /// `![](airpad-image:<id>)` token). Decode happens off the main actor.
    func inlineImage(forItemID itemID: String, nodeID: String) async -> UIImage? {
        guard let node = nodes.first(where: { $0.id == nodeID }),
              let item = node.items.first(where: { $0.id == itemID }) else { return nil }
        let url: URL?
        if let gallery = item.mediaItems?.first {
            url = await resolveGalleryItemURL(gallery, nodeID: nodeID, fallbackParentItem: item)
        } else {
            url = await itemFileURL(for: item, nodeID: nodeID)
        }
        guard let fileURL = url else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return UIImage(data: data)
        }.value
    }

    /// Deletes inline-image items in `ids` that are no longer referenced by any
    /// note in the node — the cleanup when an inline image is backspaced out of
    /// a note, or the note holding it is deleted. Never touches a standalone
    /// gallery: an id only reaches here because it appeared in a note's
    /// `![](airpad-image:<id>)` token, which standalone galleries never have.
    private func reapInlineImages(_ ids: Set<String>, nodeID: String) async {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let stillReferenced = Set(
            node.items.compactMap { $0.type == .text ? $0.content : nil }
                .flatMap { MarkdownCodec.referencedImageItemIDs(in: $0) }
        )
        for id in ids where !stillReferenced.contains(id) {
            guard node.items.contains(where: { $0.id == id && $0.type == .imageVideo }) else { continue }
            await deleteEntry(itemID: id, nodeID: nodeID)
        }
    }

    // MARK: - Semantic placement (Task 4)

    /// Computes tag-overlap-aware position for a new node.
    /// - First import: organic scatter
    /// - Subsequent: near existing nodes with shared tags
    /// - No overlap: unoccupied region
    private func semanticPosition(for newNode: Node, existingLayout: CanvasLayout, index: Int, total: Int) -> CanvasPosition {
        let existingPositions = existingLayout.positions

        // First import (empty corpus) — relaxed organic scatter
        guard !existingPositions.isEmpty else {
            let jitterRadius = 200.0
            let jitterAngle = Double.random(in: 0...(2 * .pi))
            let jitterDist = Double.random(in: 0...jitterRadius)
            return CanvasPosition(
                x: cos(jitterAngle) * jitterDist,
                y: sin(jitterAngle) * jitterDist
            )
        }

        // If node has tags, find existing nodes with overlap
        if !newNode.tags.isEmpty {
            let nodesWithOverlap = nodes.filter { existingNode in
                existingPositions[existingNode.id] != nil &&
                !Set(existingNode.tags).isDisjoint(with: newNode.tags)
            }

            if !nodesWithOverlap.isEmpty {
                // Place near centroid of overlapping nodes
                let positions = nodesWithOverlap.compactMap { existingPositions[$0.id] }
                let cx = positions.map { $0.x }.reduce(0, +) / Double(positions.count)
                let cy = positions.map { $0.y }.reduce(0, +) / Double(positions.count)

                let offsetRadius = Double.random(in: 80...120)
                let offsetAngle = Double.random(in: 0...(2 * .pi))
                return CanvasPosition(
                    x: cx + cos(offsetAngle) * offsetRadius,
                    y: cy + sin(offsetAngle) * offsetRadius
                )
            }
        }

        // No tag overlap or no tags yet — find unoccupied region
        // Simple strategy: sample angles and pick one farthest from existing nodes
        var bestPosition = CanvasPosition(x: 0, y: 0)
        var maxMinDistance = 0.0

        for _ in 0..<8 {
            let angle = Double.random(in: 0...(2 * .pi))
            let radius = Double.random(in: 300...500)
            let candidate = CanvasPosition(x: cos(angle) * radius, y: sin(angle) * radius)

            // Find min distance to any existing node
            let minDist = existingPositions.values.map { pos in
                let dx = pos.x - candidate.x
                let dy = pos.y - candidate.y
                return sqrt(dx*dx + dy*dy)
            }.min() ?? .infinity

            if minDist > maxMinDistance {
                maxMinDistance = minDist
                bestPosition = candidate
            }
        }

        return bestPosition
    }
}

// MARK: - Mac batch B1 — two-device safety (store side)

/// One record of an entry's version history, for the "Versions" list and the quiet note.
struct EntryVersion: Identifiable, Equatable {
    let id: String
    let at: Date
    let kind: String        // field | item | restore
    let key: String
    let label: String       // "Title", "Note", "Tags", …
    let preview: String
    let from: String        // device label of the replaced version ("Mac"), "" = unknown / older build
    let state: String       // new | seen | restored

    /// "Also edited on your Mac" (or on another device when unknown).
    var note: String { from.isEmpty ? "Also edited on another device" : "Also edited on your \(from)" }
}

extension CorpusStore {

    /// Batch B fix-up F2 — after the first load: every local draft that differs from what's saved goes in as a user edit
    /// (the write funnel merges it with anything another device changed meanwhile). Drafts of entries no longer here
    /// are dropped.
    func recoverDrafts() async {
        let drafts = LocalDrafts.all()
        guard !drafts.isEmpty, !LibraryFormatGuard.isReadOnly else { return }   // read-only library: keep them for later
        var recovered = 0
        for (key, d) in drafts {
            guard let node = nodes.first(where: { $0.id == d.node }) else { LocalDrafts.clear(key); continue }
            if key.hasPrefix("item:") {
                let itemID = String(key.dropFirst(5))
                guard let item = node.items.first(where: { $0.id == itemID }), item.type == .text else { LocalDrafts.clear(key); continue }
                if item.content != d.text { await updateTextItem(itemID: itemID, newContent: d.text, nodeID: node.id); recovered += 1 }
                LocalDrafts.clear(key)
            } else if key.hasPrefix("title:") {
                if node.title != d.text { await commitHeaderEdits(nodeID: node.id, title: d.text, summary: nil, tags: node.tags); recovered += 1 }
                LocalDrafts.clear(key)
            } else if key.hasPrefix("summary:") {
                if node.summary != d.text { await commitHeaderEdits(nodeID: node.id, title: nil, summary: d.text, tags: node.tags); recovered += 1 }
                LocalDrafts.clear(key)
            } else {
                LocalDrafts.clear(key)
            }
        }
        print("[Drafts] recovered \(recovered) unsaved edit(s) from the last run (\(drafts.count) draft(s))")
    }

    /// Starts listening for other devices' changes (once), after the first load.
    func startSyncWatching() async {
        guard syncObserver == nil, let root = await service.containerRootURL() else { return }
        syncObserver = NotificationCenter.default.addObserver(forName: .librarySyncChanged, object: nil, queue: .main) { [weak self] n in
            let ids = n.userInfo?["nodes"] as? Set<String> ?? []
            let files = n.userInfo?["files"] as? Set<String> ?? []
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.librarySyncChanged(nodeIDs: ids, files: files) }
            }
        }
        await service.resolveAggregateConflicts(nil)
        LibraryWatcher.start(root: root)
        let waiting = await service.waitingForDownload
        if !waiting.isEmpty { catchingUp.formUnion(waiting) }
        // Mac fix-up X5 (T: "Catching up… 3 entries" stayed up all session, gone after a relaunch) — entries iCloud was
        // still bringing at launch were marked but never followed, so one that landed without a watcher callback was
        // never loaded and the pill never cleared. Follow them like every other catching-up entry.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-SyncNoLaunchFollowForControl") { return }   // X5 positive control
        #endif
        for id in waiting { followUntilCurrent(id) }
    }

    /// The store's half of a write: adopt the stamp, or the merged entry after a merge with another device's
    /// version, or drop an entry a background pass found deleted on another device.
    func applySaveOutcome(_ outcome: LibraryFormatGuard.WriteOutcome, sent: Node) {
        if let rev = outcome.revision { lastWrittenRevision[sent.id] = rev }
        guard let idx = nodes.firstIndex(where: { $0.id == sent.id }) else { return }
        if outcome.skipped && outcome.deletedElsewhere {
            removeDeletedElsewhere(id: sent.id)
            return
        }
        guard let rev = outcome.revision else { return }
        if let merged = outcome.merged, var m = try? JSONDecoder.airPad.decode(Node.self, from: merged) {
            // Adopt the merge only if this copy hasn't moved on since it was sent; otherwise keep the old base, so the
            // next write merges again (the other device's changes are on disk, never dropped).
            let unchanged = (try? JSONEncoder.airPad.encode(nodes[idx])) == (try? JSONEncoder.airPad.encode(sent))
            guard unchanged else { return }
            Self.normalizeAtomicsToFront(&m)
            m.syncBase = rev
            nodes[idx] = m
            if outcome.keptVersions > 0 { Task { await refreshVersionNote(nodeID: sent.id) } }
        } else {
            nodes[idx].syncBase = rev
        }
    }

    /// Part E — entries deleted on any device (the library's tombstones): the only ones a chat's copies are cut for as
    /// "deleted" (an entry merely missing from a half-loaded library never counts).
    func tombstonedIDs() async -> Set<String> {
        guard let root = await service.containerRootURL() else { return [] }
        return Set(Tombstones.marks(root: root).keys)
    }

    /// The watcher saw files change on disk (another device, or a stand-in under the harness).
    func librarySyncChanged(nodeIDs: Set<String>, files: Set<String>) async {
        #if DEBUG
        print("[Sync] watcher: entries \(nodeIDs.sorted()) files \(files.sorted())")
        #endif
        var ids = nodeIDs
        // F1 — new tombstones from another device: every entry they name is checked now (its folder may not be gone
        // here yet; a covered copy is removed, one with an edit the delete didn't see stays).
        if files.contains(Tombstones.fileName), let root = await service.containerRootURL() {
            let marked = Set(Tombstones.marks(root: root).keys)
            ids.formUnion(nodes.lazy.map(\.id).filter { marked.contains($0) })
            ChatCopies.deleted.formUnion(marked)
        }
        defer { if !ids.isEmpty || files.contains(Tombstones.fileName) { NotificationCenter.default.post(name: ChatCopies.changed, object: nil) } }
        for id in ids { await reconcileNode(id: id) }
        if !files.isEmpty { await service.resolveAggregateConflicts(files) }
        if files.contains("tags.json"), let t = try? await service.loadTags(), !t.isEmpty { tags = t }
        if files.contains("collections.json"), let c = try? await service.loadCollections() { collections = c }
        if files.contains(CollectionColors.fileName), let c = try? await service.loadCollectionColors() { collectionColors = c }   // E6
        if files.contains("field_definitions.json"), let f = try? await service.loadFieldDefinitions() {
            fieldDefinitions = f.definitions
        }
    }

    /// Brings one entry up to date with disk. Unsaved typing in the open entry is saved first (as an edit made now),
    /// so it merges with the other device's version instead of being overwritten by it or overwriting it blind.
    func reconcileNode(id: String) async {
        // F2 — nothing changed on disk (this device's own write coming back, or a touch): no flush, so half-typed text
        // never goes out because of an echo. Only a real change from another device first saves the typing (to merge).
        if !Self.legacyTypingForControl,
           let idx = nodes.firstIndex(where: { $0.id == id }), case .node(let d) = await service.reloadNode(id: id),
           let hash = d.syncBase?.hash,
           hash == nodes[idx].syncBase?.hash || hash == lastWrittenRevision[id]?.hash {
            if nodes[idx].syncBase == nil { nodes[idx].syncBase = d.syncBase }
            catchingUp.remove(id)
            return
        }
        if nodes.contains(where: { $0.id == id }) { await commitPendingItemEdits(forNodeID: id) }
        if (inFlightSaves[id] ?? 0) > 0 { return }   // that write reads the new version under coordination and merges
        switch await service.reloadNode(id: id) {
        case .missing:
            // Gone from disk: deleted elsewhere if this copy was ever on disk (read from it, or written by this device).
            guard let n = nodes.first(where: { $0.id == id }),
                  n.syncBase.map({ !$0.hash.isEmpty }) == true || lastWrittenRevision[id] != nil else { return }
            removeDeletedElsewhere(id: id)
        case .notDownloaded, .notCurrent:
            catchingUp.insert(id)
            print("[Sync] \(id) still downloading — catching up")
            followUntilCurrent(id)   // F3 — iCloud may land it without telling the watcher
        case .node(var d):
            catchingUp.remove(id)
            Self.normalizeAtomicsToFront(&d)
            guard let idx = nodes.firstIndex(where: { $0.id == id }) else {
                nodes.append(d)   // a new entry from another device
                nodes.sort { $0.createdAt > $1.createdAt }
                blockEmbedding.enqueueRebuild(node: d)
                scheduleCardRefresh(nodeID: id)
                print("[Sync] new entry from another device: \(id)")
                return
            }
            if let own = lastWrittenRevision[id], own.hash == d.syncBase?.hash {   // our own write coming back
                if nodes[idx].syncBase == nil { nodes[idx].syncBase = own }
                return
            }
            guard d.syncBase?.hash != nodes[idx].syncBase?.hash else { return }
            if (inFlightSaves[id] ?? 0) > 0 { return }
            nodes[idx] = d
            blockEmbedding.enqueueRebuild(node: d)
            scheduleCardRefresh(nodeID: id)
            print("[Sync] reloaded \(id) (another device's version \(d.syncBase?.d ?? "?"):\(d.syncBase?.n ?? 0))")
            await refreshVersionNote(nodeID: id)
        }
    }

    /// Deleted on another device: out of memory (no write). A copy of what this device held stays in Application
    /// Support for 30 days, in case the delete raced an edit here.
    private func removeDeletedElsewhere(id: String) {
        guard let n = nodes.first(where: { $0.id == id }) else { return }
        if let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RemovedElsewhere", isDirectory: true) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let d = try? JSONEncoder.airPad.encode(n) {
                try? d.write(to: dir.appendingPathComponent("\(id)-\(Int(Date().timeIntervalSince1970)).json"))
            }
            let old = Date().addingTimeInterval(-30 * 86_400)
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
            where ((try? f.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantFuture) < old {
                try? FileManager.default.removeItem(at: f)
            }
        }
        nodes.removeAll { $0.id == id }
        catchingUp.remove(id)
        versionNotes[id] = nil
        print("[Sync] \(id) was deleted on another device — removed here (copy kept in RemovedElsewhere)")
    }

    // MARK: Pending edits held by open views

    /// A view holding unsaved edits for an entry (the header's title/summary/tags) registers how to save them, so
    /// a change from another device first saves them. Returns the token to unregister with.
    func registerPendingFlush(nodeID: String, _ flush: @escaping () async -> Void) -> UUID {
        let token = UUID()
        pendingFlushers[nodeID, default: [:]][token] = flush
        return token
    }

    func unregisterPendingFlush(nodeID: String, token: UUID) {
        pendingFlushers[nodeID]?[token] = nil
    }

    func runPendingFlushers(nodeID: String) async {
        for f in (pendingFlushers[nodeID] ?? [:]).values { await f() }
    }

    // MARK: Catching up (the open entry)

    /// Checks the open entry's download state; not current → "Catching up…" and edits held until it is.
    func checkCurrent(nodeID: String) async {
        let st = await service.fileState(id: nodeID)
        if st == .notDownloaded || st == .notCurrent {
            catchingUp.insert(nodeID)
            followUntilCurrent(nodeID)
        } else if catchingUp.contains(nodeID) {
            await reconcileNode(id: nodeID)
            catchingUp.remove(nodeID)
        }
    }

    func isCatchingUp(_ nodeID: String) -> Bool { catchingUp.contains(nodeID) }

    /// Batch B fix-up F3 (T's pass: after a Restore on the iPhone the Mac's card kept the old note text until the entry
    /// was opened) — iCloud may land a newer version without telling the watcher. This loop used to run only for the
    /// OPEN entry, so any other entry caught mid-download stayed on its old version in memory, and every view showing
    /// it (cards, list rows, the Map, Recents, search) with it. Now every entry that's catching up is looked at again
    /// every 2 s until it's current, then reloaded — which updates every view, since they all read the store.
    func followUntilCurrent(_ nodeID: String) {
        #if DEBUG
        // `-SyncNoCatchUpFollowForControl` — the harness's F3 positive control: only the open entry is followed (f4a12630).
        if ProcessInfo.processInfo.arguments.contains("-SyncNoCatchUpFollowForControl"), pendingFlushers[nodeID]?.isEmpty ?? true { return }
        #endif
        guard !followingUntilCurrent.contains(nodeID) else { return }
        followingUntilCurrent.insert(nodeID)
        print("[Sync] following \(nodeID) until it's current")
        Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.followingUntilCurrent.remove(nodeID) } }
            // X5 — it used to stop after 3 minutes and leave the entry "catching up" for the rest of the session: keep
            // looking for as long as it's catching up (every 2 s for 3 minutes, then every 15 s; each look also asks
            // iCloud for it again).
            var looks = 0
            while true {
                try? await Task.sleep(for: .seconds(looks < 90 ? Self.catchUpPollSeconds : 15))
                looks += 1
                guard let self, self.catchingUp.contains(nodeID) else { return }
                let s = await self.service.fileState(id: nodeID)
                if s == .current || s == .missing {
                    await self.reconcileNode(id: nodeID)
                    self.catchingUp.remove(nodeID)
                    return
                }
            }
        }
    }

    static let catchUpPollSeconds: Double = 2

    /// Entries iCloud is bringing that aren't on this device at all yet (the library's "Catching up…").
    var entriesCatchingUp: Int {
        guard !catchingUp.isEmpty else { return 0 }
        let here = Set(nodes.map(\.id))
        return catchingUp.subtracting(here).count
    }

    // MARK: Version history (B1f)

    func rawHistory(nodeID: String) async -> [[String: Any]] { await service.loadHistory(nodeID: nodeID) }

    func versions(nodeID: String) async -> [EntryVersion] {
        await service.loadHistory(nodeID: nodeID).compactMap { Self.entryVersion($0) }
    }

    func refreshVersionNote(nodeID: String) async {
        let all = await versions(nodeID: nodeID)
        versionNotes[nodeID] = all.first { $0.state == "new" }
    }

    /// The note's ✕: every new record becomes seen (on every device: the history file syncs).
    func dismissVersionNote(nodeID: String) async {
        var records = await service.loadHistory(nodeID: nodeID)
        for i in records.indices where (records[i]["state"] as? String) == "new" { records[i]["state"] = "seen" }
        try? await service.updateHistory(nodeID: nodeID, records: records)
        versionNotes[nodeID] = nil
    }

    /// One tap: puts the kept version back as a new edit. What it replaces is kept too, so a restore can be undone.
    func restoreVersion(nodeID: String, versionID: String) async {
        await commitPendingItemEdits(forNodeID: nodeID)
        var records = await service.loadHistory(nodeID: nodeID)
        guard let ri = records.firstIndex(where: { $0["id"] as? String == versionID }),
              let idx = nodes.firstIndex(where: { $0.id == nodeID }),
              let enc = try? JSONEncoder.airPad.encode(nodes[idx]),
              var obj = SyncJSON.object(enc) else { return }
        let rec = records[ri]
        let key = rec["key"] as? String ?? ""
        let value = rec["value"]
        var replaced: Any = NSNull()
        if rec["kind"] as? String == "item" || (rec["kind"] as? String == "restore" && rec["item"] as? Bool == true) {
            var items = EntryMerge.items(obj)
            guard let item = value as? [String: Any] else { return }
            if let i = items.firstIndex(where: { EntryMerge.itemID($0) == key }) {
                replaced = items[i]
                var restored = item
                restored["updated_at"] = SyncJSON.iso(Date().timeIntervalSince1970)
                items[i] = restored
            } else {
                items.append(item)
            }
            obj["items"] = items
        } else {
            replaced = obj[key] ?? NSNull()
            if value == nil || value is NSNull { obj.removeValue(forKey: key) } else { obj[key] = value }
        }
        obj["updated_at"] = SyncJSON.iso(Date().timeIntervalSince1970)
        guard let data = SyncJSON.data(obj), var restored = try? JSONDecoder.airPad.decode(Node.self, from: data) else { return }
        restored.syncBase = nodes[idx].syncBase
        records[ri]["state"] = "restored"
        var undo = EntryHistory.records([EntryMerge.Loser(kind: "restore", key: key, value: replaced,
                                                         change: SyncChange(d: SyncDevice.id, n: 0, t: Date().timeIntervalSince1970, u: true),
                                                         winner: .zero(0))],
                                        names: [SyncDevice.id: SyncDevice.label])
        undo[0]["state"] = "seen"
        undo[0]["item"] = rec["kind"] as? String == "item" || rec["item"] as? Bool == true
        try? await service.updateHistory(nodeID: nodeID, records: records + undo)
        await updateNode(restored)
        await refreshVersionNote(nodeID: nodeID)
    }

    nonisolated static func entryVersion(_ r: [String: Any]) -> EntryVersion? {
        guard let id = r["id"] as? String else { return nil }
        let kind = r["kind"] as? String ?? "field"
        let key = r["key"] as? String ?? ""
        let value = r["value"]
        let isItem = kind == "item" || r["item"] as? Bool == true
        let label: String
        var preview = ""
        if isItem, let item = value as? [String: Any] {
            let type = item["type"] as? String ?? ""
            label = type == "text" ? "Note" : type.capitalized
            preview = (item["content"] as? String) ?? (item["title"] as? String) ?? (item["url"] as? String) ?? ""
        } else {
            label = fieldLabel(key)
            switch value {
            case let s as String: preview = s
            case let a as [String]: preview = a.joined(separator: ", ")
            case is NSNull, nil: preview = "(empty)"
            default: preview = ""
            }
        }
        preview = preview.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if preview.count > 140 { preview = String(preview.prefix(140)) + "…" }
        return EntryVersion(id: id, at: (r["at"] as? String).flatMap { try? Date($0, strategy: .iso8601) } ?? .distantPast,
                            kind: kind, key: key, label: kind == "restore" ? "Before restore · \(label)" : label,
                            preview: preview, from: r["from"] as? String ?? "", state: r["state"] as? String ?? "new")
    }

    nonisolated static func fieldLabel(_ key: String) -> String {
        switch key {
        case "title": "Title"
        case "summary": "Description"
        case "tags": "Tags"
        case "collection_ids": "Collections"
        case "connections": "Related entries"
        case "cover_image_relative_path", "hero_crop": "Hero image"
        case "journal_date", "is_journal_entry": "Journal"
        case "priority": "Priority"
        case "is_private": "Private"
        case "per_entry_body_font": "Font"
        case "description_on_card": "Description on card"
        case "location": "Location"
        case "mood": "Mood"
        default: key.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
