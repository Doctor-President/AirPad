import Foundation

/// Which canvas presentation the chrome's view-mode selector is showing.
///
/// Extended in C1 of the Canvas Chrome arc from the original binary
/// graph/list pair into a 5-way set so the slide-out menu (C2/C3) can
/// surface multiple canvas modes. `.systemGraph` keeps the legacy raw
/// value `"graph"` so existing persisted `FilterState` rounds-trips
/// unchanged — no migration needed. `.userGraph`, `.grid`, `.timeline`
/// are stubs in C1 (no UI path exposes them yet); C2/C3 will mount the
/// "coming soon" treatment inside the canvas surface when the slide-out
/// menu makes them selectable.
enum ViewMode: String, Codable {
    case systemGraph = "graph"
    case list
    case userGraph = "user_graph"
    case grid
    case timeline
}

extension ViewMode {
    /// Display order in the C2 slide-out menu. Not enum declaration order
    /// because that would put `.list` between the two graph modes (raw
    /// value `"graph"` had to stay first to preserve persistence).
    static let menuOrder: [ViewMode] = [
        .systemGraph, .userGraph, .list, .grid, .timeline
    ]

    var displayName: String {
        switch self {
        case .systemGraph: return "System Graph"
        case .userGraph:   return "User Graph"
        case .list:        return "List"
        case .grid:        return "Card View"
        case .timeline:    return "Timeline"
        }
    }

    var icon: String {
        switch self {
        case .systemGraph: return "circle.hexagongrid.fill"
        case .userGraph:   return "point.3.connected.trianglepath.dotted"
        case .list:        return "list.bullet"
        case .grid:        return "square.grid.2x2"
        case .timeline:    return "calendar.day.timeline.left"
        }
    }

    /// `false` for not-yet-built modes — UI surfaces them dimmed with a
    /// "Coming soon" subtitle and a no-op tap. `.list` is the compact
    /// scanning surface (`NodeListView`); the full-card vertical scroll it
    /// used to name now lives inside Card View as the vertical-scroll
    /// presentation (see `VerticalScrollView`).
    var isAvailable: Bool {
        switch self {
        case .systemGraph, .list, .grid: return true
        case .userGraph, .timeline:      return false
        }
    }
}

enum SortOrder: String, Codable, CaseIterable {
    case recency, thematic, alphabetical

    /// Display order for sort UIs (bottom-row SortMenu, FilterPanel pills).
    /// `.thematic` is retired from the UI as of 2026-06 — the enum case is
    /// retained for Codable persistence safety (existing saved states
    /// decode without breaks), but the store normalizes any persisted
    /// `.thematic` back to `.recency` on read so this list is the full
    /// set of sorts a user can ever land on.
    static let menuOrder: [SortOrder] = [.recency, .alphabetical]

    var displayName: String {
        switch self {
        case .recency:      return "Recent"
        case .alphabetical: return "Alphabetical"
        case .thematic:     return "Thematic"
        }
    }

    var icon: String {
        switch self {
        case .recency:      return "clock"
        case .alphabetical: return "textformat.abc"
        case .thematic:     return "sparkles"
        }
    }
}

enum ItemTypeFilter: String, Codable, CaseIterable {
    case all, voice, photo, video, text, link, document

    var displayName: String {
        switch self {
        case .all:      return "All"
        case .voice:    return "Voice"
        case .photo:    return "Photo"
        case .video:    return "Video"
        case .text:     return "Text"
        case .link:     return "Link"
        case .document: return "Document"
        }
    }

    var icon: String {
        switch self {
        case .all:      return "square.grid.2x2"
        case .voice:    return "mic"
        case .photo:    return "photo"
        case .video:    return "video"
        case .text:     return "doc.text"
        case .link:     return "link"
        case .document: return "doc"
        }
    }
}

enum ThreadStatusFilter: String, Codable, CaseIterable {
    case all, threadsOnly, pulledOnly

    var displayName: String {
        switch self {
        case .all:         return "All"
        case .threadsOnly: return "Threads"
        case .pulledOnly:  return "Pulled"
        }
    }
}

/// #9 (launch list) — date-range filter over a node's `createdAt`. Distinct
/// from `SortOrder.recency`, which orders the whole set; this narrows it to a
/// calendar window ("same day / week / month as now"). Additive; `.all` is the
/// no-filter default so existing persisted `FilterState`s decode unchanged.
enum RecencyFilter: String, Codable, CaseIterable {
    case all, today, thisWeek, thisMonth

    var displayName: String {
        switch self {
        case .all:       return "Any Time"
        case .today:     return "Today"
        case .thisWeek:  return "This Week"
        case .thisMonth: return "This Month"
        }
    }

    var icon: String {
        switch self {
        case .all:       return "infinity"
        case .today:     return "sun.max"
        case .thisWeek:  return "calendar"
        case .thisMonth: return "calendar.badge.clock"
        }
    }
}

struct FilterState: Codable {
    var viewMode: ViewMode = .systemGraph
    var sortOrder: SortOrder = .recency
    var itemType: ItemTypeFilter = .all
    var tagName: String? = nil
    var threadStatus: ThreadStatusFilter = .all
    /// #9 (launch list) — date-range narrowing over `createdAt`. `.all` = off.
    var recency: RecencyFilter = .all
    /// #9 (launch list) — narrows to members of one collection. `nil` = off.
    /// Mirrors `tagName` exactly (single-select, nil-is-none); decode-tolerant
    /// via `decodeIfPresent` on the optional, so old states round-trip.
    var collectionID: String? = nil

    var activeFilterCount: Int {
        var n = 0
        if sortOrder != .recency        { n += 1 }
        if itemType != .all             { n += 1 }
        if tagName != nil               { n += 1 }
        if threadStatus != .all         { n += 1 }
        if recency != .all              { n += 1 }
        if collectionID != nil          { n += 1 }
        return n
    }

    fileprivate static let legacyUDKey = "com.airpad.filterState"

    /// Legacy single-global loader. Kept for the one-time migration path
    /// in `FilterStates.load`; new persistence runs through `FilterStates`
    /// (per-scope dict) — see A2 of the Canvas Chrome arc.
    static func load() -> FilterState {
        guard let data = UserDefaults.standard.data(forKey: legacyUDKey),
              let state = try? JSONDecoder().decode(FilterState.self, from: data)
        else { return FilterState() }
        return state
    }
}

// MARK: - Decode tolerance

extension FilterState {
    enum CodingKeys: String, CodingKey {
        case viewMode, sortOrder, itemType, tagName, threadStatus, recency, collectionID
    }

    /// Decode-tolerant initializer (matches the codebase norm — see `Node`).
    /// Swift's synthesized `Decodable` throws `.keyNotFound` for a missing
    /// non-optional key rather than using the property default, which would
    /// have wiped every scope's persisted `FilterState` the first time the new
    /// `recency` field was read from an older payload. `decodeIfPresent ??
    /// default` makes each field independently additive — old states keep their
    /// sort / view-mode / tag prefs, and the new fields default to "off".
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        viewMode     = try c.decodeIfPresent(ViewMode.self,           forKey: .viewMode)     ?? viewMode
        sortOrder    = try c.decodeIfPresent(SortOrder.self,          forKey: .sortOrder)    ?? sortOrder
        itemType     = try c.decodeIfPresent(ItemTypeFilter.self,     forKey: .itemType)     ?? itemType
        tagName      = try c.decodeIfPresent(String.self,             forKey: .tagName)
        threadStatus = try c.decodeIfPresent(ThreadStatusFilter.self, forKey: .threadStatus) ?? threadStatus
        recency      = try c.decodeIfPresent(RecencyFilter.self,      forKey: .recency)      ?? recency
        collectionID = try c.decodeIfPresent(String.self,            forKey: .collectionID)
    }
}

// MARK: - Per-scope persistence (Canvas Chrome arc, A2)

/// Storage for per-scope `FilterState`, keyed by `CanvasScope.key`. Each
/// canvas surface (corpus + every collection canvas) has its own persisted
/// view-mode / sort / filter state — confirmed during A2 scoping as a real
/// user preference. Persisted as a single JSON dict under one UserDefaults
/// key so save is O(1) regardless of how many collections exist.
enum FilterStates {
    fileprivate static let udKey = "com.airpad.filterStates"

    static func load() -> [String: FilterState] {
        if let data = QuietDefaults.store.data(forKey: udKey),
           let dict = try? JSONDecoder().decode([String: FilterState].self, from: data) {
            return normalize(dict)
        }
        // First launch after A2: migrate the legacy single-global value into
        // the corpus-scope slot so users keep their existing preferences. The
        // legacy key is left in UserDefaults — harmless and a safety net if
        // we ever need to roll back.
        let legacy = FilterState.load()
        return normalize([NodeCollection.corpusID: legacy])
    }

    /// Belt-and-suspenders to the `CorpusStore.filterState(for:)` normalizer:
    /// rewrite any persisted `.thematic` sort to `.recency` at load time so
    /// the next `save` round-trips the corrected value back to disk and the
    /// retired case stops appearing in storage entirely. `.thematic` is kept
    /// in the enum for Codable safety; only its surface area is retired.
    private static func normalize(_ dict: [String: FilterState]) -> [String: FilterState] {
        var out = dict
        for (key, state) in dict where state.sortOrder == .thematic {
            var s = state
            s.sortOrder = .recency
            out[key] = s
        }
        return out
    }

    static func save(_ states: [String: FilterState]) {
        if let data = try? JSONEncoder().encode(states) {
            QuietDefaults.store.set(data, forKey: udKey)   // sweep 2c · 1.3 speed: not the standard store (QuietDefaults)
        }
    }
}
