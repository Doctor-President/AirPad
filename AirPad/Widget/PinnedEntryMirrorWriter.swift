import Foundation
import Observation
import os
import WidgetKit

// MARK: - ws-1.0-widget — the app keeps the Pinned Entry widget's copy current (app target only)

/// Hangs off ONE place: `CorpusStore.nodes`. Every way an entry changes while AirPad runs (an edit, a tick, a delete,
/// a merge that arrived by iCloud sync, the Sample Library being added or removed) lands in that array, so the writer
/// observes it (Observation, no change to the store's write paths), waits for the changes to settle, rebuilds the copy
/// and, only when its bytes differ from the file on disk, writes it and reloads the widget's timelines.
///
/// Freshness, stated plainly: an edit made in the app reaches the widget about a second after the store holds it (a
/// note's text is held when editing ends). A change that arrives by sync reaches it the next time AirPad runs and
/// loads it. The widget itself never reads the library.
///
/// widget fix-up 2 — with the Face ID lock on, the copy holds the entries some widget is set to "Show while AirPad is
/// locked" and no others. Which widgets those are comes from the system (`PinnedEntryConfigurations`), read when AirPad
/// becomes active, after an unlock, and when the lock is turned on. An entry is ADDED only while AirPad is unlocked
/// (Face ID passed in this run); while it is locked the copy can only shrink (`PinnedEntryMirror.allowedIDs`).
///
/// widget fix-up 3 — this writer is the copy's ONLY writer (the widget extension only reads it), so a write is a plain
/// atomic file write: no coordination, nothing to merge with.
@MainActor
final class PinnedEntryMirrorWriter {
    static let shared = PinnedEntryMirrorWriter()

    /// How long the store must be quiet before the copy is rebuilt (an edit burst, a load, a backfill).
    var settle: Duration = .milliseconds(800)

    private weak var store: CorpusStore?
    private var pending: Task<Void, Never>?
    private var inFlight: Task<Void, Never>?
    private var lastWritten: Data?
    private var state = BuildState()
    private let fileURL: URL?
    private let reload: () -> Void
    /// widget fix-up 2 — the entry ids some placed widget is set to show while locked, as last read. Nil = not known:
    /// not read since the lock was turned on or AirPad last went to the background, or the last read failed. While nil
    /// the locked copy only shrinks (`lockedAllowed`); nothing is added until a fresh read answers.
    private(set) var configuredShow: Set<String>?
    private var configurationRead = 0          // a read started before the lock turned on / AirPad left is dropped
    private var lastEnabled: Bool?
    private var lastLocked: Bool?
    private let readConfigurations: () async -> PinnedEntryConfigurations.Read?
    private let lockState: @MainActor () -> LockState
    /// widget fix-up 2 (review) — bumped by every write; a build that finishes after a newer write started (`flush`)
    /// doesn't land.
    private let generations = WriteGeneration()
    /// Whether the last build is what the file holds (written, or identical). False after a build was dropped; then the
    /// next pass can't skip on "nothing changed since the last build".
    private var lastLanded = false

    /// What the writer needs of the Face ID lock (injected so the unit tests can drive it).
    struct LockState {
        var enabled: Bool
        var isLocked: Bool
        var coverShown: Bool
        var method: AppLock.Method
        /// Face ID passed in this run and AirPad is in front: the only time an entry may be added to the locked copy.
        var unlocked: Bool { !isLocked && !coverShown }
        @MainActor static var app: LockState {
            let l = AppLock.shared
            return LockState(enabled: l.enabled, isLocked: l.isLocked, coverShown: l.coverShown, method: l.method)
        }
    }

    init(fileURL: URL? = PinnedEntryMirrorFile.url,
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: PinnedEntryMirrorFile.widgetKind) },
         readConfigurations: @escaping () async -> PinnedEntryConfigurations.Read? = { await PinnedEntryConfigurations.systemRead() },
         lockState: @escaping @MainActor () -> LockState = { LockState.app }) {
        self.fileURL = fileURL
        self.reload = reload
        self.readConfigurations = readConfigurations
        self.lockState = lockState
    }

    /// Called once the store has run `setup()`. Safe to call again.
    func start(store: CorpusStore) {
        let first = self.store == nil
        self.store = store
        if lastWritten == nil { lastWritten = PinnedEntryMirrorFile.readData(at: fileURL) }
        if first {
            lastEnabled = AppLock.shared.enabled
            lastLocked = AppLock.shared.isLocked
            observe()
        }
        schedule(after: .zero)
        refreshConfigurations()
    }

    /// widget fix-up 2 — read which entries the placed widgets are set to show while locked, then rebuild the copy.
    /// Called when AirPad becomes active, after a successful unlock and when the lock is turned on. Only matters with
    /// the lock on. widget fix-up 3: one read is enough (any "show" counts, so iOS's old-and-new listing of a just-edited
    /// widget never needs waiting out); a read overtaken by a newer one, by the lock turning on or off, or by AirPad
    /// leaving is dropped; a read that fails forgets the last answer (removal only until one answers).
    func refreshConfigurations() {
        guard lockState().enabled else { return }
        configurationRead += 1
        let read = configurationRead
        Task { @MainActor [weak self] in
            guard let self else { return }
            let r = await self.readConfigurations()
            PinnedEntryConfigurations.debugLog("app read #\(read) (current #\(self.configurationRead)): "
                + (r.map { "\($0.show.count) shown" } ?? "nil") + " unlocked=\(self.lockState().unlocked)")
            guard read == self.configurationRead, self.lockState().enabled else { return }
            self.configuredShow = r?.show
            self.schedule(after: .zero)
        }
    }

    /// widget fix-up 2 (review) — AirPad went to the background: the widgets' choices may change on the Home Screen
    /// meanwhile, so what was read no longer counts (and a read in flight is dropped). Until the read on return answers,
    /// the locked copy only shrinks.
    func sceneDidEnterBackground() {
        configuredShow = nil
        configurationRead += 1
    }

    /// The lock setting or the lock screen changed (Observation).
    private func lockStateChanged() {
        let lock = AppLock.shared
        if lock.enabled != lastEnabled {
            lastEnabled = lock.enabled
            // Turned on: what was read before no longer counts. The empty locked copy is written at once; the allowed
            // entries follow the read (turning the lock on needs Face ID, so AirPad is unlocked then).
            configuredShow = nil
            configurationRead += 1
            if lock.enabled { refreshConfigurations() }
        }
        if lock.isLocked != lastLocked {
            lastLocked = lock.isLocked
            if !lock.isLocked { refreshConfigurations() }   // Face ID passed: the switches flipped since can now add
        }
    }

    /// Write now, on this thread (AirPad is leaving the foreground: a pending rebuild must not be lost to suspension,
    /// and a moment of main-thread work there is invisible).
    func flush() {
        pending?.cancel()
        pending = nil
        guard let input = currentInput() else { return }
        // `write` takes a newer generation, so a build still in flight (older input) can't land after this one.
        write(nodes: input.nodes, locked: input.locked, font: input.font, unlock: input.unlock, allowed: input.allowed)
    }

    private func observe() {
        guard let store else { return }
        withObservationTracking {
            _ = store.nodes
            _ = store.libraryLoaded
            _ = AppLock.shared.enabled
            _ = AppLock.shared.method   // widget fix-up 1 — the locked tile's glyph
            _ = AppLock.shared.isLocked // widget fix-up 2 — an unlock lets the chosen entries in
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.lockStateChanged()
                // The Face ID lock turning on empties the copy at once (no settle: a kill right after must not leave
                // entry text on disk).
                self?.schedule(after: AppLock.shared.enabled ? .zero : (self?.settle ?? .zero))
                self?.observe()   // Observation fires once per registration: register again
            }
        }
    }

    private func schedule(after delay: Duration) {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.inFlight?.value          // one rebuild at a time, newest input last
            guard !Task.isCancelled else { return }
            let run = Task { @MainActor in await self.writeInBackground() }
            self.inFlight = run
            await run.value
        }
    }

    struct Input {
        var nodes: [Node]
        var locked: Bool
        var font: String
        var unlock: String?
        /// Locked only: the entry ids the copy may hold (`lockedAllowed`: adding only once Face ID has passed).
        var allowed: Set<String> = []
    }

    /// What the copy is built from right now. Nil = nothing to write yet: entries are never written before the library
    /// is in memory (an empty store during launch must not read to the widget as "nothing in your library").
    private func currentInput() -> Input? {
        guard let store else { return nil }
        let font = UserDefaults.standard.string(forKey: EntryBodyFont.defaultStorageKey) ?? EntryBodyFont.fallback.rawValue
        let lock = lockState()
        guard lock.enabled else {
            guard store.libraryLoaded else { return nil }
            return Input(nodes: store.nodes, locked: false, font: font, unlock: nil)
        }
        // What the locked copy holds now (this writer's own last write, or a previous run's).
        let disk = PinnedEntryMirrorFile.read(at: fileURL)
        guard let allowed = Self.lockedAllowed(disk: disk, configuredShow: configuredShow,
                                               libraryLoaded: store.libraryLoaded, unlocked: lock.unlocked) else { return nil }
        return Input(nodes: allowed.isEmpty ? [] : store.nodes, locked: true, font: font,
                     unlock: Self.unlockKind(lock.method), allowed: allowed)
    }

    /// widget fix-up 2 — with the lock on, which entries the locked copy is written with now; nil = leave the copy on
    /// disk as it is. A copy that isn't locked yet (the lock just turned on) is replaced at once by the empty locked
    /// copy. An already-locked copy waits until the library is in memory. While the widgets' choices aren't known
    /// (`configuredShow` nil: not read since AirPad came back, or the read failed) it keeps what it holds, so edits and
    /// deletions still reach it and nothing is added; once known it takes `allowedIDs` (only shrinking unless AirPad is
    /// unlocked). Pure (unit-tested).
    nonisolated static func lockedAllowed(disk: PinnedEntryMirror?, configuredShow: Set<String>?, libraryLoaded: Bool,
                                          unlocked: Bool) -> Set<String>? {
        guard let disk, disk.locked else { return [] }
        guard libraryLoaded else { return nil }
        let current = Set(disk.entries.map(\.id))
        guard let show = configuredShow else { return current }
        return PinnedEntryMirror.allowedIDs(current: current, configuredShow: show, unlocked: unlocked)
    }

    /// widget fix-up 1 — the lock's cached method (`AppLock.method`, read from LocalAuthentication at launch and on
    /// every return to the foreground) as the copy's `unlock`. The widget doesn't ask LocalAuthentication itself: the
    /// app already knows, and the extension then needs nothing new.
    nonisolated static func unlockKind(_ method: AppLock.Method) -> String? {
        switch method {
        case .faceID:            return "faceID"
        case .touchID:           return "touchID"
        case .opticID:           return "opticID"
        case .passcode, .none:   return nil
        }
    }

    /// The normal path: snapshot on the main thread, build + encode + write off it, reload back on it.
    private func writeInBackground() async {
        guard let input = currentInput() else { return }
        let prior = state, previous = lastWritten, landed = lastLanded, url = fileURL
        let gens = generations
        let generation = gens.next()
        let result = await Task.detached(priority: .utility) { () -> (BuildState, Commit) in
            let built = Self.makeMirror(nodes: input.nodes, locked: input.locked, font: input.font, unlock: input.unlock,
                                        allowed: input.allowed, prior: prior)
            let c = Self.commit(built.mirror, changed: built.state.changed, previous: previous, previousLanded: landed,
                                url: url, generation: generation, generations: gens)
            return (built.state, c)
        }.value
        state = result.0
        lastLanded = result.1.landed
        if let data = result.1.written { lastWritten = data; reload() }
    }

    /// What a commit did: the bytes written (nil = none), and whether the file now holds exactly this build.
    struct Commit: Equatable { var written: Data?; var landed: Bool }

    /// The one place the app writes the copy (widget fix-up 3: the only writer). Under the generation lock, so "is this
    /// still the newest write?" and the write itself can't be split:
    /// - a build overtaken by a newer write (`flush`) doesn't land;
    /// - nothing changed since a build that landed: nothing to do (the common pass);
    /// - bytes identical to the last written aren't rewritten;
    /// - otherwise one atomic write.
    nonisolated static func commit(_ mirror: PinnedEntryMirror, changed: Bool, previous: Data?, previousLanded: Bool,
                                   url: URL?, generation: Int, generations: WriteGeneration) -> Commit {
        generations.ifCurrent(generation) { () -> Commit in
            if !changed, previousLanded { return Commit(written: nil, landed: true) }
            guard let data = PinnedEntryMirrorFile.encode(mirror) else { return Commit(written: nil, landed: false) }
            if data == previous { return Commit(written: nil, landed: true) }
            return PinnedEntryMirrorFile.write(data, to: url) ? Commit(written: data, landed: true)
                                                             : Commit(written: nil, landed: false)
        } ?? Commit(written: nil, landed: false)
    }

    /// The write on the calling thread (unit-tested; `flush`): build, then commit; reload on a write.
    @discardableResult
    func write(nodes: [Node], locked: Bool, font: String, unlock: String? = nil, allowed: Set<String> = []) -> Bool {
        if lastWritten == nil { lastWritten = PinnedEntryMirrorFile.readData(at: fileURL) }
        let generation = generations.next()
        let mirror = build(nodes: nodes, locked: locked, font: font, unlock: unlock, allowed: allowed)
        let c = Self.commit(mirror, changed: lastBuildChanged, previous: lastWritten, previousLanded: lastLanded,
                            url: fileURL, generation: generation, generations: generations)
        lastLanded = c.landed
        guard let data = c.written else { return false }
        lastWritten = data
        reload()
        return true
    }

    /// Which write is the newest (read and bumped from any thread). `ifCurrent` holds the lock across its body, so a
    /// newer write can't start between the check and the write. An unfair lock, which donates priority: `flush()` on
    /// the main thread waiting behind a utility-priority write raises that write instead of waiting on it (review).
    final class WriteGeneration: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: 0)
        func next() -> Int { lock.withLock { $0 += 1; return $0 } }
        func isCurrent(_ g: Int) -> Bool { lock.withLock { $0 == g } }
        /// Runs `body` only if `g` is still the newest generation, holding the lock; nil otherwise.
        func ifCurrent<T>(_ g: Int, _ body: () -> T) -> T? {
            lock.withLockUnchecked { $0 == g ? body() : nil }
        }
    }

    // MARK: - Building the copy (pure; runs off the main thread)

    /// What one build leaves for the next: the per-entry cache, the shape of the copy, and whether it changed.
    struct BuildState {
        var cache: [String: (fingerprint: Int, entry: PinnedEntryMirror.Entry)] = [:]
        var shape: (locked: Bool, font: String, ids: Set<String>, unlock: String?)?
        /// False when the build produced exactly the copy before it (every entry from the cache, none gone, same lock
        /// and font), so there is nothing to encode or write.
        var changed = true
    }

    var lastBuildChanged: Bool { state.changed }

    func build(nodes: [Node], locked: Bool, font: String, unlock: String? = nil,
               allowed: Set<String> = []) -> PinnedEntryMirror {
        let built = Self.makeMirror(nodes: nodes, locked: locked, font: font, unlock: unlock, allowed: allowed,
                                    prior: state)
        state = built.state
        return built.mirror
    }

    /// `locked`: the copy holds only the entries in `allowed` (widget fix-up 2; empty = none). Private entries never.
    nonisolated static func makeMirror(nodes: [Node], locked: Bool, font: String, unlock: String? = nil,
                                       allowed: Set<String> = [],
                                       prior: BuildState) -> (mirror: PinnedEntryMirror, state: BuildState) {
        var m = PinnedEntryMirror()
        m.font = font
        m.locked = locked
        m.unlock = locked ? unlock : nil   // only the locked copy says how AirPad unlocks
        var next = BuildState()
        var misses = 0
        var entries: [PinnedEntryMirror.Entry] = []
        entries.reserveCapacity(locked ? allowed.count : nodes.count)
        next.cache.reserveCapacity(locked ? allowed.count : nodes.count)
        for node in nodes where !node.isPrivate && (!locked || allowed.contains(node.id)) {
            let fp = fingerprint(node)
            if let hit = prior.cache[node.id], hit.fingerprint == fp {
                entries.append(hit.entry)
                next.cache[node.id] = hit
            } else {
                let e = entry(for: node)
                next.cache[node.id] = (fp, e)
                entries.append(e)
                misses += 1
            }
        }
        let ids = Set(next.cache.keys)
        next.changed = misses > 0
            || prior.shape.map { $0.locked != locked || $0.font != font || $0.ids != ids || $0.unlock != m.unlock } ?? true
        next.shape = (locked, font, ids, m.unlock)
        m.entries = entries.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        return (m, next)
    }

    /// Everything `entry(for:)` reads. In-process only (String hashing is seeded per launch), never stored.
    nonisolated static func fingerprint(_ node: Node) -> Int {
        var h = Hasher()
        h.combine(node.title)
        h.combine(node.summary)
        h.combine(node.updatedAt)
        for item in node.items where item.type == .text { h.combine(item.content) }
        return h.finalize()
    }

    /// One entry's title and first lines, as plain text. Read-only display data: the library is never changed.
    nonisolated static func entry(for node: Node) -> PinnedEntryMirror.Entry {
        var lines: [PinnedEntryMirror.Line] = []
        var more = 0
        for item in node.items where item.type == .text {
            guard let content = item.content, !content.isEmpty else { continue }
            for raw in TableConverter.flattenForPreview(content).components(separatedBy: "\n") {
                if lines.count < PinnedEntryMirror.maxLines + 1 {   // +1: a derived title may use one
                    if let line = line(raw) { lines.append(line) }
                } else if !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                    more += 1   // counted, not parsed (a rare rule or table separator counts too)
                }
            }
        }
        var title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            // An untitled entry shows its first line as the title (as its card does), not twice.
            if let first = lines.first, first.kind != .check {
                title = first.text
                lines.removeFirst()
            } else {
                title = "Untitled"
            }
        } else {
            title = MarkdownPlain.label(title)
        }
        if lines.isEmpty {
            let summary = MarkdownPlain.label(node.summary)
            if !summary.isEmpty { lines = [.init(kind: .text, text: clip(summary))] }
        }
        if lines.count > PinnedEntryMirror.maxLines {
            more += lines.count - PinnedEntryMirror.maxLines
            lines = Array(lines.prefix(PinnedEntryMirror.maxLines))
        }
        return .init(id: node.id,
                     title: String(title.prefix(PinnedEntryMirror.maxTitleLength)),
                     updatedAt: node.updatedAt,
                     lines: lines,
                     more: more)
    }

    /// One stored line → a display row: a checklist row keeps its ticked state; headings and list items keep their
    /// kind; Markdown syntax goes (`MarkdownPlain`); blank lines and rules are dropped.
    nonisolated static func line(_ raw: String) -> PinnedEntryMirror.Line? {
        if let cb = MarkdownPlain.checkbox(raw) {
            let t = MarkdownPlain.inline(cb.text).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : .init(kind: .check, done: cb.done, text: clip(t))
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let text = MarkdownPlain.inline(MarkdownPlain.block(raw)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let kind: PinnedEntryMirror.Line.Kind
        if trimmed.range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) != nil {
            kind = .heading
        } else if trimmed.range(of: #"^(?:[-*+•]|\d{1,3}[.)])\s+"#, options: .regularExpression) != nil {
            kind = .bullet
        } else {
            kind = .text
        }
        return .init(kind: kind, text: clip(text))
    }

    nonisolated private static func clip(_ s: String) -> String { String(s.prefix(PinnedEntryMirror.maxLineLength)) }
}

// MARK: - Opening an entry from the widget

/// The widget's tap: `airpad://entry/<id>`. Handled warm (`onOpenURL` / `SceneDelegate`) and cold (latched until the
/// library is in memory, then consumed). widget fix-up 3: an outside open, not a citation (`AppRouter.externalEntryToOpen`):
/// the surface arrives on the entry (no push slide; landing + entry; nothing if it is already on top), and with the Face
/// ID lock on the cover stays up until the entry is in place. A private entry that is hidden, or an id no longer in the
/// library, just opens AirPad.
@MainActor
enum WidgetEntryLink {
    static let host = "entry"
    private(set) static var pendingID: String?
    /// Set once the store has run `setup()` (AirPadApp).
    static weak var store: CorpusStore?
    private static var lastOpened: (id: String, at: Date)?
    /// The cover is held for at most this long (the library may be slow to load, or never hold the entry).
    static let coverHoldCap: TimeInterval = 5
    /// After the entry is opened, the cover lifts this much later: the surface's path change has been drawn by then.
    static let coverReleaseDelay: TimeInterval = 0.35
    private static var holdToken = 0

    static func url(for id: String) -> URL? { PinnedEntryMirrorFile.entryURL(for: id) }

    static func entryID(from url: URL) -> String? {
        guard url.scheme == "airpad", url.host == host else { return nil }
        let id = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        return id.isEmpty ? nil : id
    }

    /// A widget URL arrived. Opens now if the library is loaded, otherwise waits for `consumePending`.
    static func handle(_ url: URL) -> Bool {
        guard let id = entryID(from: url) else { return false }
        pendingID = id
        holdCover()
        consumePending()
        return true
    }

    /// Called when a URL arrives and once the store has loaded.
    static func consumePending() {
        guard let id = pendingID, let router = AppRouter.shared, let store,
              store.libraryLoaded else { return }
        pendingID = nil
        defer { releaseCover(after: coverReleaseDelay) }
        // `onOpenURL` and the scene delegate can both deliver the same tap: open it once.
        if let last = lastOpened, last.id == id, Date().timeIntervalSince(last.at) < 1.5 { return }
        guard let node = store.nodes.first(where: { $0.id == id }), !store.isHidden(node) else { return }
        lastOpened = (id, Date())
        if router.entryMode == .quikCapture { router.entryMode = .recents }
        #if DEBUG
        NSLog("[WidgetNav] open from outside %@ at %.3f", String(id.prefix(8)), ProcessInfo.processInfo.systemUptime)
        #endif
        router.externalEntryToOpen = id
    }

    /// widget fix-up 3 — with the lock on, keep AirPad's cover up while the tap is pending, so the landing screen never
    /// shows first. Capped (`coverHoldCap`), so a library that never loads can't keep the app covered.
    private static func holdCover() {
        let lock = AppLock.shared
        guard lock.enabled else { return }
        holdToken += 1
        let token = holdToken
        lock.holdingForLink = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(coverHoldCap))
            if token == holdToken, lock.holdingForLink {
                lock.holdingForLink = false
                #if DEBUG
                NSLog("[WidgetNav] cover hold capped at %.0f s", coverHoldCap)
                #endif
            }
        }
    }

    private static func releaseCover(after delay: TimeInterval) {
        let lock = AppLock.shared
        guard lock.holdingForLink else { return }
        let token = holdToken
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard token == holdToken else { return }   // a newer tap holds it now
            lock.holdingForLink = false
            #if DEBUG
            NSLog("[WidgetNav] cover hold released at %.3f", ProcessInfo.processInfo.systemUptime)
            #endif
        }
    }
}
