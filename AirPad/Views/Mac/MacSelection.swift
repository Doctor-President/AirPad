import SwiftUI
import UIKit

// Sweep 2c · 1.4 — selection on the Mac, as T ruled it (ruling 3; Ops design-refs/sweep-2c/selection-proof-table.md).
//
// A plain click opens the entry. Selecting is a MODE entered on purpose: the toolbar's Select button (`toolbar.select`,
// beside the view switch on Library, a Collection and Recents), ⌘- or ⇧-click on an entry, a box drag from empty space,
// ⌘A, View › Select Entries. `SelectionService` stays the ONLY selected set (UIKit's selection stays off in
// `MacEntryCollection`); the mode's gestures live in `MacEntryCollectionView.Coordinator`; this file holds what is
// shared by the toolbar, the menu bar, the collection view and the selection chrome:
//   · `MacSelection` — which places have a selection scope (Recents' is new: its user entries) and how the mode is
//     entered / left from a button or a command.
//   · `MacSelectionLifecycle` — on the toolbar (always mounted on the Mac): Esc leaves the mode (the AppKit key monitor,
//     moved here from CanvasChrome so Recents has it too), changing place leaves it, View › Select Entries enters it.
//   · `MacBatch` — the batch actions (Tag · Organize · Delete) for the right-click menu on several selected entries and
//     for Recents' bar; Delete… and New Tag… ask the chrome on screen (`MacBatchRequest`) for its confirmation / sheet.
//   · `MacSelLog` — the grader's log (`-MacSelLog YES`, DEBUG / PERFLOG builds only): one stderr line per change,
//     `MACSEL sel n=<k> mode=<0|1> via=<…> idx=<sorted indices, first 16>`, plus `open` / `cursor` / `menu` lines.
//     Indices and counts only, never entry text.
// Mac only. iPhone and iPad: none of this file.

#if targetEnvironment(macCatalyst)

@MainActor enum MacSelection {
    /// The places with a selection (and the Select button): the library, a collection, the Sample Library, Recents.
    static func placeSelectable(_ router: AppRouter) -> Bool {
        switch router.entryMode {
        case .canvas, .collectionCanvas, .sampleCanvas, .recents: return true
        case .dashboard, .quikCapture: return false
        }
    }

    /// The scope a selection made here belongs to: the view switch's scope, or on Recents its rows (the user's entries).
    /// Recents' is a `.nodeIDs` set (keyed like the Sample Library's, which is never on screen at the same time: changing
    /// place leaves the mode, `MacSelectionLifecycle`); its bar is the corpus-scope bar (Tag · Organize = add to a
    /// collection · Delete).
    static func scope(_ router: AppRouter, _ store: CorpusStore) -> CanvasScope? {
        if let s = macViewScope(router, store) { return s }
        if router.entryMode == .recents { return .nodeIDs(Set(store.userNodes.map(\.id))) }
        return nil
    }

    /// Enter the mode here (0 selected) and give the keys to the collection view on screen. False where there is none.
    @discardableResult
    static func enter(_ router: AppRouter, _ store: CorpusStore, _ selection: SelectionService, via: String) -> Bool {
        guard !store.isInDetailView, let s = scope(router, store) else { return false }
        if !selection.isActive {
            MacSelLog.mark(via)
            selection.enter(scope: s)
        }
        MacEntryCollectionView.Coordinator.current?.takeKeys()
        MapKeys.take()   // 2d · stage 4 · 4.2 — the new Map's view, when it is the one on screen
        return true
    }

    /// The Select / Done button.
    static func buttonPressed(_ router: AppRouter, _ store: CorpusStore, _ selection: SelectionService) {
        if selection.isActive {
            MacSelLog.mark("button")
            selection.exit()
        } else {
            enter(router, store, selection, via: "button")
        }
    }
}

// MARK: - The toolbar's Select button

/// Sweep 2c · 1.4 — "Select" (the mode off) / "Done" (on), beside the view switch; the same capsule as its segments.
struct MacSelectButton: View {
    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    @Environment(SelectionService.self) private var selection
    @Environment(\.appBodyFont) private var appFont
    @State private var hovering = false

    var body: some View {
        let on = selection.isActive
        Button {
            MacClickTrace.mark("select")
            MacSelection.buttonPressed(router, store, selection)
        } label: {
            Text(on ? "Done" : "Select")
                .font(appFont.font(size: 13, weight: on ? .semibold : .regular))
                .foregroundStyle(AppearancePalette.ink.opacity(on ? 0.95 : 0.75))
                .frame(minWidth: 36)   // Select / Done without a jump
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Capsule().fill(AppearancePalette.ink.opacity(on ? 0.14 : (hovering ? 0.09 : 0.06))).frame(height: 30))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; MacToolbarProbe.hovered("toolbar.select", $0) }
        .help(on ? "Done Selecting (Esc)" : "Select Entries")
        .accessibilityLabel(on ? "Done" : "Select")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("toolbar.select")
        .macToolbarProbe("toolbar.select")
    }
}

// MARK: - Lifecycle (on the toolbar, which every Mac place has)

struct MacSelectionLifecycle: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    @Environment(SelectionService.self) private var selection

    func body(content: Content) -> some View {
        content
            // Sweep 1 · N3 — Esc ends selection mode (the AppKit key monitor; a field being typed in keeps its Esc).
            // Moved here from CanvasChrome (1.4): Recents has no CanvasChrome and needs it too.
            .onChange(of: selection.isActive, initial: true) { _, on in
                MacSelLog.watch(selection)
                MacSelectionEscape.exit = on ? { [selection] in MacSelLog.mark("esc"); selection.exit() } : nil
                MacSelectionEscape.blocked = on ? { [router] in router.mapCardOpen } : nil
            }
            // Another place (the sidebar, Go › Today, Back to another place): the mode ends. Cards ↔ List ↔ Map is the
            // same place (the scope's selection is kept).
            .onChange(of: router.entryMode) { _, _ in
                guard selection.isActive else { return }
                MacSelLog.mark("place")
                selection.exit()
            }
            // View › Select Entries (D fix-up F4) — enters the mode, as the Select button (it was CanvasChrome's; Recents
            // has no CanvasChrome, so the one handler is here).
            .onAppCommand("MacSelection.select") { command in
                guard command == .selectEntries else { return }
                MacSelection.enter(router, store, selection, via: "menu")
            }
    }
}

// MARK: - Batch actions (the right-click menu on several selected, Recents' bar)

/// Delete… and New Tag… need the chrome on screen (its confirmation, its tag editor): asked through here.
@MainActor @Observable final class MacBatchRequest {
    static let shared = MacBatchRequest()
    private(set) var delete = 0
    private(set) var newTag = 0
    func askDelete() { delete += 1 }
    func askNewTag() { newTag += 1 }
}

@MainActor enum MacBatch {
    #if DEBUG
    /// Self-test: record an action's kind and the ids it would act on instead of changing the library.
    static var intercept: ((String, Set<String>) -> Void)?
    #endif

    private static func run(_ kind: String, _ selection: SelectionService, via: String, _ work: @escaping (Set<String>) async -> Void) {
        let ids = selection.selected
        guard !ids.isEmpty else { return }
        #if DEBUG
        if let intercept { intercept(kind, ids); return }
        #endif
        Task {
            await work(ids)
            MacSelLog.mark(via)
            selection.exit()   // C30 — each batch action ends the mode
        }
    }

    static func tag(_ name: String, store: CorpusStore, selection: SelectionService, via: String) {
        run("tag:\(name)", selection, via: via) { await store.addTag(name, toNodes: $0) }
    }
    static func addToCollection(_ id: String, store: CorpusStore, selection: SelectionService, via: String) {
        run("add:\(id)", selection, via: via) { await store.addNodes(ids: $0, toCollection: id) }
    }
    static func removeFromCollection(_ id: String, store: CorpusStore, selection: SelectionService, via: String) {
        run("remove:\(id)", selection, via: via) { await store.removeNodes(ids: $0, fromCollection: id) }
    }
    static func moveToCollection(from: String, to: String, store: CorpusStore, selection: SelectionService, via: String) {
        run("move:\(to)", selection, via: via) { await store.moveNodes(ids: $0, from: from, to: to) }
    }
    static func delete(store: CorpusStore, selection: SelectionService, via: String) {
        run("delete", selection, via: via) { await store.deleteNodes(ids: $0) }
    }

    /// The batch menu's items: the bar's actions (C30) — Tag (New Tag… and every tag), Organize (in a collection: Add to… /
    /// Remove from Current / Move to…; elsewhere: the collections), Delete… (the bar's confirmation). 2d · stage 4 · 4.3 —
    /// lifted textually from `MacEntryCollectionView.Coordinator.batchMenuItems` so the Map's right-click uses the same.
    static func menuItems(store: CorpusStore, selection: SelectionService, router: AppRouter) -> [MacMenuItem] {
        var tag = [MacMenuItem(title: "New Tag…", image: "plus") { MacBatchRequest.shared.askNewTag() }]
        tag += store.tags.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { name in
            MacMenuItem(title: name) { MacBatch.tag(name, store: store, selection: selection, via: "menu") }
        }
        let organize: [MacMenuItem]
        if case let .collection(current)? = macViewScope(router, store) {
            let others = MacBatch.collections(store, excluding: [current])
            organize = [
                MacMenuItem(title: "Add to…", image: "plus", children: others.map { c in
                    MacMenuItem(title: c.name) { MacBatch.addToCollection(c.id, store: store, selection: selection, via: "menu") }
                }),
                MacMenuItem(title: "Remove from Current", image: "minus") {
                    MacBatch.removeFromCollection(current, store: store, selection: selection, via: "menu")
                },
                MacMenuItem(title: "Move to…", image: "arrow.right", children: others.map { c in
                    MacMenuItem(title: c.name) { MacBatch.moveToCollection(from: current, to: c.id, store: store, selection: selection, via: "menu") }
                }),
            ]
        } else {
            organize = MacBatch.collections(store, excluding: []).map { c in
                MacMenuItem(title: c.name) { MacBatch.addToCollection(c.id, store: store, selection: selection, via: "menu") }
            }
        }
        return [
            MacMenuItem(title: "Tag", image: "tag", children: tag),
            MacMenuItem(title: "Organize", image: "folder", children: organize),
            MacMenuItem(title: "Delete…", image: "trash", destructive: true) { MacBatchRequest.shared.askDelete() },
        ]
    }

    /// The collections a batch can be filed into, as the bar's picker orders them (`CollectionPickerMenuContent`: the
    /// Journal and the user's collections, last used first, the sample's and `excluding` left out), each once.
    static func collections(_ store: CorpusStore, excluding: Set<String>) -> [NodeCollection] {
        let journal = NodeCollection(id: NodeCollection.journalID, name: "Journal")
        var seen = Set<String>()
        return ([journal] + store.collections)
            .filter { seen.insert($0.id).inserted && !excluding.contains($0.id) && !store.sampleCollectionIDs.contains($0.id) }
            .sorted { (store.collectionLastUsedAt[$0.id] ?? .distantPast) > (store.collectionLastUsedAt[$1.id] ?? .distantPast) }
    }
}

/// One item of a menu built for UIKit (kept as data so the self-test reads the titles and runs the actions).
struct MacMenuItem {
    var title: String
    var image: String? = nil
    var destructive = false
    var children: [MacMenuItem] = []
    var run: (() -> Void)? = nil

    @MainActor static func menu(_ title: String, _ items: [MacMenuItem]) -> UIMenu {
        UIMenu(title: title, children: items.map(\.element))
    }
    @MainActor var element: UIMenuElement {
        if run == nil {
            return UIMenu(title: title, image: image.flatMap { UIImage(systemName: $0) }, children: children.map(\.element))
        }
        let run = self.run
        return UIAction(title: title, image: image.flatMap { UIImage(systemName: $0) }, attributes: destructive ? .destructive : []) { _ in run?() }
    }
}

// MARK: - Recents' selection chrome (the canvases have CanvasChrome's)

/// Recents on the Mac: the same header ("Select items" / "N selected" · Done) and batch bar as the canvases (C30), over
/// the collection view, with the bar's confirmation and tag editor. The scope is Recents' (`MacSelection.scope`).
struct MacRecentsSelectionChrome: View {
    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    @Environment(SelectionService.self) private var selection
    @State private var batch = MacBatchRequest.shared
    @State private var confirmDelete = false
    @State private var newTag = false

    private var here: Bool { router.entryMode == .recents && !store.isInDetailView }

    var body: some View {
        ZStack {
            if selection.isActive && here {
                VStack {
                    SelectionHeader(count: selection.count) {
                        MacSelLog.mark("button")
                        selection.exit()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    Spacer()
                    if !selection.isEmpty {
                        BatchActionBar(
                            count: selection.count,
                            scope: .nodeIDs([]),   // not a collection: Organize = add to a collection
                            tags: store.tags,
                            collections: store.collections,
                            collectionLastUsedAt: store.collectionLastUsedAt,
                            onDelete: { confirmDelete = true },
                            onPickExistingTag: { MacBatch.tag($0, store: store, selection: selection, via: "bar") },
                            onAddNewTag: { newTag = true },
                            onAddToCollection: { MacBatch.addToCollection($0, store: store, selection: selection, via: "bar") },
                            onRemoveFromCurrentCollection: {},
                            onMoveToCollection: { _ in }
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selection.isActive)
        .onChange(of: batch.delete) { _, _ in if here && selection.isActive { confirmDelete = true } }
        .onChange(of: batch.newTag) { _, _ in if here && selection.isActive { newTag = true } }
        .appSheet(isPresented: $newTag) {
            TagEditorSheet(existing: nil) { name in MacBatch.tag(name, store: store, selection: selection, via: "bar") }
        }
        .confirmationDialog("Delete \(selection.count) \(selection.count == 1 ? "item" : "items")?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { MacBatch.delete(store: store, selection: selection, via: "bar") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }
}

// MARK: - The keys

/// 2d · stage 4 · 4.2 — a view takes the keys (arrows, Space, ↩, ⌘A), unless a text view is being typed in. Lifted
/// textually from `MacEntryCollectionView.Coordinator.takeKeys` (sweep 2c, block 2 fixes) so the Map's view takes them
/// by the same rules: a ONE-LINE field left holding the keys (the toolbar search after its Esc / Esc) gives them up on an
/// explicit act on the content (a click on it, a box drag, Select / Select Entries); a text view keeps them.
/// `fromField` false (the return from an entry, not a click): a field holding the keys keeps them.
@MainActor enum MacKeys {
    static func take(_ view: UIView, live: Bool, fromField: Bool = true) {
        guard live, !view.isFirstResponder else { return }
        FirstResponderProbe.current = nil
        UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
        if let input = FirstResponderProbe.current as? UITextInput {
            guard fromField, let field = input as? UITextField else { return }
            let resigned = field.resignFirstResponder()
            MacProofLog.note("1.4", "the view takes the keys from \(type(of: field)): resigned \(resigned)")
        }
        view.becomeFirstResponder()
    }
}

// MARK: - The grader's log

/// `-MacSelLog YES` (DEBUG / PERFLOG builds): one stderr line per selection change, read by scripts/mac/perf/2c-select.py.
///   MACSEL sel n=<k> mode=<0|1> via=<click|cmd|shift|band|cmdA|arrow|space|esc|menu|bar|button|ground|open|place> idx=<…> at=<ms>
///   MACSEL open idx=<i> via=<click|return|…> at=<ms>
///   MACSEL cursor idx=<i> cols=<c> extend=<0|1> at=<ms>
///   MACSEL menu kind=<batch|entry> n=<k> idx=<i> at=<ms>
/// `idx` = positions in the collection view on screen (its flat order), sorted, the first 16; on the new Map (Cards'
/// selection model, 2d · 4.2) its library slots; none on today's Map.
/// The selection lines come from one observer of `SelectionService` (so a change made anywhere is logged once);
/// `via` is what the code path that made it marked just before (`mark`), "bar" when nothing did (the chrome's buttons).
@MainActor enum MacSelLog {
    static let on: Bool = {
        #if DEBUG || PERFLOG
        return UserDefaults.standard.bool(forKey: "MacSelLog")
        #else
        return false
        #endif
    }()
    /// The collection view whose order the indices are in (the one on screen).
    static weak var source: MacEntryCollectionView.Coordinator?
    /// 2d · stage 4 · 4.2 — the Map (Cards' selection model on): `idx` = library slots, sorted, when its view is on screen.
    static weak var mapSource: MapController?
    private static var via: (String, CFTimeInterval)?
    private static var watching = false
    private static var last = ""
    #if DEBUG
    /// Self-test: the lines written (also when `on` is off), newest last.
    static var lines: [String] = []
    #endif

    static func mark(_ v: String) { via = (v, CACurrentMediaTime()) }

    static func watch(_ s: SelectionService) {
        #if DEBUG
        let want = true
        #else
        let want = on
        #endif
        guard want, !watching else { return }
        watching = true
        arm(s)
    }
    private static func arm(_ s: SelectionService) {
        withObservationTracking { _ = s.selected; _ = s.isActive } onChange: {
            Task { @MainActor in emit(s); arm(s) }
        }
    }
    /// The selection now, as a line (once per distinct state).
    static func emit(_ s: SelectionService) {
        let idx = (source?.collectionView?.window != nil ? source?.indices(of: s.selected) : nil)
            ?? (mapSource?.metalView?.window != nil ? mapSource?.selectionSlots(s.selected) : nil) ?? []
        let state = "n=\(s.count) mode=\(s.isActive ? 1 : 0) idx=\(idx.prefix(16).map(String.init).joined(separator: ","))"
        let v = via.flatMap { CACurrentMediaTime() - $0.1 < 1.0 ? $0.0 : nil } ?? "bar"
        via = nil
        guard state != last else { return }
        last = state
        write("sel n=\(s.count) mode=\(s.isActive ? 1 : 0) via=\(v) idx=\(idx.prefix(16).map(String.init).joined(separator: ","))")
    }
    static func write(_ body: @autoclosure () -> String) {
        #if DEBUG
        let line = body()
        lines.append(line)
        if lines.count > 400 { lines.removeFirst(100) }
        guard on else { return }
        #else
        guard on else { return }
        let line = body()
        #endif
        let s = "MACSEL \(line) at=\(Int(Date().timeIntervalSince1970 * 1000))\n"
        FileHandle.standardError.write(Data(s.utf8))
    }
}

#endif
