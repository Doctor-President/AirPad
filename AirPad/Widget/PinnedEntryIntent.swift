import AppIntents
import WidgetKit

// MARK: - ws-1.0-widget — the Pinned Entry widget's configuration (compiled into the app AND the widget extension)

/// Shared so the app can read each placed widget's own choices (`WidgetCenter.currentConfigurations()` +
/// `widgetConfigurationIntent(of:)`): which entry it shows, and whether it may show it while AirPad is locked.

struct PinnedEntryIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Pinned Entry"
    static let description = IntentDescription("Choose the entry this widget shows.")

    @Parameter(title: "Entry")
    var entry: PinnedEntryEntity?

    /// widget fix-up 2 (T, 11-27: "the locked widget is a per-widget choice") — with AirPad's Face ID lock on, this
    /// widget shows its entry instead of the "AirPad is locked" tile. Off by default, so a widget placed before this
    /// build stays hidden. It only takes effect after AirPad has been unlocked with Face ID (`PinnedEntryMirrorWriter`
    /// adds an entry to the locked copy only then). With the lock off it does nothing.
    @Parameter(title: "Show while AirPad is locked", default: false)
    var showWhenLocked: Bool

    init() {}
    init(entry: PinnedEntryEntity?, showWhenLocked: Bool = false) {
        self.entry = entry
        self.showWhenLocked = showWhenLocked
    }
}

struct PinnedEntryEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Entry"
    static let defaultQuery = PinnedEntryQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

/// The picker: suggestions = the most recently changed entries; search = title and first line. Reads the saved copy
/// only, so with the lock on it lists only the entries already in the locked copy (entries some widget is set to show),
/// never another title. A saved choice whose entry is gone still resolves (so the widget can say it is gone instead of
/// silently falling back to "choose an entry"), under a neutral name.
struct PinnedEntryQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PinnedEntryEntity] {
        let byID = Dictionary((PinnedEntryMirrorFile.read()?.entries ?? []).map { ($0.id, $0.title) },
                              uniquingKeysWith: { a, _ in a })
        return identifiers.map { PinnedEntryEntity(id: $0, title: byID[$0] ?? "Unavailable entry") }
    }

    func entities(matching string: String) async throws -> [PinnedEntryEntity] {
        (PinnedEntryMirrorFile.read()?.search(string) ?? []).map { PinnedEntryEntity(id: $0.id, title: $0.title) }
    }

    func suggestedEntities() async throws -> [PinnedEntryEntity] {
        (PinnedEntryMirrorFile.read()?.suggestions() ?? []).map { PinnedEntryEntity(id: $0.id, title: $0.title) }
    }
}

// MARK: - Reading the placed widgets' choices (the app only)

/// widget fix-up 3 — the app's one use of iOS's list of placed widgets: an upper bound on which entries the LOCKED copy
/// may hold ("some widget is set to show it"). What a widget draws never depends on this list: each widget decides
/// from its own configuration, handed to its timeline provider when it draws (`PinnedEntryMirror.display`). The widget
/// extension doesn't read this list.
enum PinnedEntryConfigurations {
    /// One read of the placed widgets' choices.
    struct Read: Equatable {
        /// Entry ids that at least one placed widget has set to show while AirPad is locked. iOS may list a just-edited
        /// widget twice for about 30 s (old and new value): a "show" in either counts, so a show is never held back,
        /// and a stale "show" only keeps one entry in the copy until a later read.
        var show: Set<String>
    }

    /// The system's answer: every placed widget of this kind, reduced. Nil = the system didn't answer (an error):
    /// the caller then adds nothing.
    static func systemRead() async -> Read? {
        let infos: [WidgetInfo]
        do { infos = try await WidgetCenter.shared.currentConfigurations() } catch {
            debugLog("currentConfigurations error: \(error)")
            return nil
        }
        var configs: [(entryID: String?, show: Bool)] = [], seen: [String] = []
        for info in infos {
            guard info.kind == PinnedEntryMirrorFile.widgetKind,
                  let intent = info.widgetConfigurationIntent(of: PinnedEntryIntent.self) else { continue }
            configs.append((intent.entry?.id, intent.showWhenLocked))
            seen.append("\(info.family):\(intent.entry?.id.prefix(8) ?? "nil"):\(intent.showWhenLocked)")
        }
        debugLog("read \(infos.count) widgets: \(seen)")
        return reduce(configs)
    }

    /// DEBUG builds only: `[PinnedEntryConfig] <process> …` in the console (ids are clipped; never a title).
    static func debugLog(_ s: String) {
        #if DEBUG
        NSLog("[PinnedEntryConfig] %@ %@", ProcessInfo.processInfo.processName, s)
        #endif
    }

    /// Pure: the entries any widget is set to show. No subtraction: one widget's "hidden" never holds back another
    /// widget's "show" (T, 11-27: "each pinned widget has its own choice"). A widget with no entry chosen counts for
    /// nothing.
    static func reduce(_ configs: [(entryID: String?, show: Bool)]) -> Read {
        Read(show: Set(configs.compactMap { $0.show ? $0.entryID : nil }))
    }
}
