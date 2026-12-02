import SwiftUI
import UIKit

// Sweep 2c · 1.3 — ONE collection view for the Mac's Cards, List and Recents (Ops design-refs/sweep-2c/rebuild-plan.md).
//
// Stage 1 (this file + MacEntryCollectionCells.swift): the shared component and Cards on it. Stage 2: the List (`.list`)
// and Recents (`.recents`) on the same view — one flat section on one panel, and one section per time bucket with its
// eyebrow header and frosted pane; both panels are section background decorations fitted to their rows.
//
//   · A `UIViewRepresentable` around a `UICollectionView` subclass, a diffable data source keyed by node id.
//   · Cards: today's column rule (parity C4–C6), 5:7 cells, the SAME SwiftUI card in each cell (`NodeGridTile`, 1.1's
//     still pictures), scale-then-settle on a width change (the 2b spike's arm B: the card a cell has is scaled while
//     the width moves and laid out again once it has been still for 150 ms).
//   · Selection truth is `SelectionService` (shared with the Map, the selection header and the batch bar). UIKit's own
//     selection is OFF (`allowsSelection = false`), so there is never a second selected set. 1.4 (T's ruling 3, the
//     proof table in Ops design-refs/sweep-2c/selection-proof-table.md): a plain click opens; selecting is a mode,
//     entered by the toolbar's Select button / View › Select Entries (MacSelection.swift), ⌘- or ⇧-click, a box drag
//     from empty space (`UIBandSelectionInteraction`) or ⌘A. In it: click / ⌘-click toggle, ⇧-click adds the range from
//     the anchor the Finder's way (keeping ⌘-clicked ones), a click on empty space clears, arrows move a keyboard cursor
//     (Cards ← → one card, ↑ ↓ one row; List / Recents ↑ ↓), ⇧-arrow extends, Space toggles, ↩ opens (leaving the
//     mode), Esc leaves (`MacSelectionEscape`), right-click on one of several selected → the batch menu "N entries".
//     Every gesture is one method here (`click(at:modifiers:)`, `moveCursor` / `spaceKey` / `returnKey`, `bandBegan /
//     bandSelecting / bandEnded`, `selectAll`, `batchMenuItems`), which the real events and the self-test
//     (MacSelectionSelfTest) both call.
//   · Hover: one `UIHoverGestureRecognizer` → the cell under the pointer draws the 5 % wash (a view in the cell, not
//     SwiftUI state); the pointer must move > 0.5 pt to re-pick; scrolling under a still pointer clears it.
//   · Right-click: `contextMenuConfigurationForItemsAt` (UIKit names the item under the pointer, also after a scroll);
//     the items are `EntryContextMenu.items`' as UIKit actions, through `router.requestEntryAction`. Nothing on a gap.
//   · Scroll-to: `.onFocusRequest` → the card centred; the A–Z rail (a SwiftUI overlay) → the item at the top.
//
// Mac only, compiled into EVERY Mac build (it ships). The flag `MacCollectionViews` (new | old) exists only in builds
// with DEBUG or DEVSWITCHES; an App Store build always runs the new view. iPhone and iPad: none of this file.

#if targetEnvironment(macCatalyst)

/// `MacCollectionViews` = new (default) | old (today's SwiftUI Cards / List / Recents). Launch arg `-MacCollectionViews old`;
/// Settings › About › Version ×5 › Mac feel (testing). No switch in an App Store build: always new.
enum MacCollectionViews {
    static let key = "MacCollectionViews"
    static var useNew: Bool {
        #if DEBUG || DEVSWITCHES
        return UserDefaults.standard.string(forKey: key) != "old"
        #else
        return true
        #endif
    }
}

/// What the collection view shows.
enum MacEntryCollectionMode: Equatable {
    /// Today's Cards: as many columns as keep the cards nearest `targetWidth`; `railLane` = the 30 pt the A–Z rail keeps
    /// (0 without a rail).
    case cards(targetWidth: Double, railLane: CGFloat)
    /// The List: one flat section of today's rows on one rounded panel (parity L4–L9), the panel a section background
    /// decoration. The 150 pt collection column shows while the view is ≥ 660 + 32 pt wide (L8): the coordinator decides
    /// from its own width.
    case list
    /// Recents: one section per time bucket (`MacEntryCollection.buckets`), the eyebrow a header supplementary view (R6),
    /// the frosted pane a section background decoration (R7). `byCreated`: the rows' timestamps follow Date Created (R5).
    case recents(byCreated: Bool)

    var isCards: Bool { if case .cards = self { return true }; return false }
    var isList: Bool { self == .list }
    var isRecents: Bool { if case .recents = self { return true }; return false }

    var accessibilityIdentifier: String {
        switch self {
        case .cards: return "cardsCollection"
        case .list: return "listCollectionView"   // "listCollection" is the rows' collection column (L8)
        case .recents: return "recentsCollection"
        }
    }
}

/// Recents: one time bucket (its eyebrow and its entries' ids, newest first).
struct MacEntryBucket: Equatable {
    let label: String
    let ids: [String]
}

/// Lets the SwiftUI overlays (the rail, the focus request) reach the coordinator.
@MainActor final class MacEntryCollectionHandle {
    weak var coordinator: MacEntryCollectionView.Coordinator?
}

/// The SwiftUI face: the collection view, the focus request and (Cards) the A–Z rail over it.
struct MacEntryCollection: View {
    let mode: MacEntryCollectionMode
    let nodes: [Node]
    /// Recents only: the time buckets, in order (their ids together = `nodes`).
    var buckets: [MacEntryBucket] = []
    /// List only: the header (count + sort), the section's header view, so it scrolls with the rows (L1, L5).
    var listHeader: AnyView? = nil
    var scrubberMode: ScrubMode? = nil
    var spacing: CGFloat = 10
    var topInset: CGFloat = 6
    var bottomInset: CGFloat = 24
    let appFont: EntryBodyFont
    var onGridWidth: (CGFloat) -> Void = { _ in }
    /// 2d · outcome 3 — called on every scroll step (Recents: its ground drifts while the list scrolls, `LavaSettle`).
    var onScroll: (() -> Void)? = nil
    var onOpen: (Node) -> Void

    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(SelectionService.self) private var selection
    /// Sweep 2c · 1.3 speed — false while Recents is kept built but hidden (MacKeptPlaces).
    @Environment(\.macPlaceActivity) private var placeActivity
    private var placeActive: Bool { placeActivity.active }
    @State private var handle = MacEntryCollectionHandle()

    var body: some View {
        let _ = Perf.body(Self.self)
        MacEntryCollectionView(
            mode: mode, nodes: nodes, buckets: buckets, listHeader: listHeader, spacing: spacing, topInset: topInset, bottomInset: bottomInset, appFont: appFont,
            store: store, router: router, selection: selection, handle: handle, placeActive: placeActive,
            onGridWidth: onGridWidth, onScroll: onScroll, onOpen: onOpen
        )
        // Parity C23 / L15 — a focus request (Librarian row, Done after +) scrolls the card / row to the centre, animated.
        // Recents: none (R12).
        .onFocusRequest { id in
            guard !mode.isRecents else { return }
            handle.coordinator?.scrollToCentre(id, animated: true)
        }
        .overlay {
            // Parity C25 — the A–Z / time rail: stop the momentum at scrub start, then put the item at the top.
            if let scrubberMode {
                AlphabetScrubber(
                    mode: scrubberMode,
                    scrollTo: { id in handle.coordinator?.scrollToTop(id) },
                    onScrubBegin: { handle.coordinator?.stopMomentum() }
                )
            }
        }
    }
}

struct MacEntryCollectionView: UIViewRepresentable {
    let mode: MacEntryCollectionMode
    let nodes: [Node]
    let buckets: [MacEntryBucket]
    let listHeader: AnyView?
    let spacing: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let appFont: EntryBodyFont
    let store: CorpusStore
    let router: AppRouter
    let selection: SelectionService
    let handle: MacEntryCollectionHandle
    var placeActive = true
    var onGridWidth: (CGFloat) -> Void
    var onScroll: (() -> Void)?
    var onOpen: (Node) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MacEntryUICollectionView {
        let c = context.coordinator
        c.apply(self)
        c.measureRows(nodes)
        c.measureListHeader()
        let cv = MacEntryUICollectionView(frame: .zero, collectionViewLayout: c.makeLayout())
        c.attach(cv)
        handle.coordinator = c
        Perf.mark("entry collection make \(mode.accessibilityIdentifier)")
        return cv
    }

    func updateUIView(_ cv: MacEntryUICollectionView, context: Context) {
        handle.coordinator = context.coordinator
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ cv: MacEntryUICollectionView, coordinator: Coordinator) {
        coordinator.settleWork?.cancel()
        // 1.3 speed — Cards gone (a switch to the List, Recents, another place): its idle face work stops with it.
        if coordinator.mode.isCards { coordinator.cancelWarm(); MacCardFaces.shared.dropWarm() }
        MacCardCacheRelease.cards(coordinator, showing: false)   // 6 fix (SF3) — its caches go a while later
        // 1.4 — gone (a switch to the Map, another place): no longer the view on screen.
        if Coordinator.current === coordinator { Coordinator.current = nil }
        if MacSelLog.source === coordinator { MacSelLog.source = nil }
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        weak var collectionView: MacEntryUICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>?
        private(set) var mode: MacEntryCollectionMode = .cards(targetWidth: NodeGridView.macCardWidthDefault, railLane: 0)
        private(set) var nodes: [Node] = []
        private var byID: [String: Node] = [:]
        /// Recents: the buckets the sections are made of.
        private(set) var buckets: [MacEntryBucket] = []
        private var spacing: CGFloat = 10
        private var topInset: CGFloat = 6
        private var bottomInset: CGFloat = 24
        private(set) var appFont: EntryBodyFont = .sourceSerif4
        private(set) var store: CorpusStore?
        private(set) var router: AppRouter?
        private(set) var selection: SelectionService?
        private var onGridWidth: ((CGFloat) -> Void)?
        private var onScroll: (() -> Void)?
        private var onOpen: ((Node) -> Void)?
        /// True while the width is changing: cells scale the card they have (scale, then settle).
        private(set) var scaling = false
        var settleWork: DispatchWorkItem?
        /// Cards: the column count of the last layout pass.
        private(set) var columns = 1
        private var lastWidth: CGFloat = 0
        /// The item under the pointer (its cell draws the wash), and where the pointer last was, in window points.
        private(set) var hoveredID: String?
        private var pointerInWindow: CGPoint?
        /// Sweep 2c · 1.5 — the one card whose field runs (MacHoverAlive): the hovered card, in Cards, without a photo,
        /// the place showing, the switch on, nothing blocking. nil = every card a still.
        private(set) var aliveID: String?
        private var observingAlive = false
        /// The press that's landing began while the content was moving: it stops the momentum and opens nothing (C18).
        private var pressStoppedScroll = false
        /// List: the 150 pt collection column is shown (L8: the view's width − 32 ≥ 660).
        private(set) var listCollectionColumn = false
        /// List: the keyboard cursor's row (L12; an index, as today: not cleared on a click, a sort or an open).
        private(set) var keyIndex: Int?
        /// 2c follow-ups (item 5, walk W4) — whether the cursor's mark is drawn. The mode ending hides it (a card kept a
        /// dark ring after Esc); the index stays (L12), and the next arrow key or click in the mode shows it again there.
        private(set) var cursorShown = true
        /// Row and header heights, measured once per font from today's SwiftUI rows (they're one line each).
        private(set) var listRowHeight: CGFloat = 54
        private(set) var recentsRowHeight: CGFloat = 62.5
        private(set) var recentsHeaderHeight: CGFloat = 15
        private var measuredFont: EntryBodyFont?
        /// List: the header (count + sort) as the section's header view, its height (measured per font, + the panel's
        /// 6 pt top padding) and the view showing it.
        private(set) var listHeader: AnyView?
        private(set) var listHeaderHeight: CGFloat = 44
        private var headerFont: EntryBodyFont?
        weak var listHeaderView: MacListHeaderView?
        /// C12 (1.3 fix-up 7) — the place is showing: in a window, no entry open, the window's scene active. Driven here
        /// (scene notifications + an observation of `store.isInDetailView`) and pushed to the card cells.
        private(set) var placeShowing = false
        /// 1.4 — the collection view on screen (the Select button gives it the keys; the log reads its order).
        static weak var current: Coordinator?
        /// 1.4 — the items in the order they're shown (Recents: bucket by bucket), and each id's position in it.
        private(set) var order: [String] = []
        private var orderIndex: [String: Int] = [:]
        /// 1.4 — the Finder's anchor: the last item clicked, ⌘-clicked, toggled or moved to; a ⇧-click / ⇧-arrow selects
        /// `rangeBase` ∪ the run from it (so the ⌘-clicked ones stay).
        private(set) var anchorID: String?
        private var rangeBase: Set<String> = []
        /// 1.4 — the selection a box drag started from (with ⌘ / ⇧ held: the current one; otherwise none).
        private var bandBase: Set<String> = []
        private(set) var bandActive = false
        /// 1.4 — the modifier keys of the press landing (read from its event as it arrives; the tap's own flags too).
        private var pressModifiers: UIKeyModifierFlags = []
        /// 1.4 — the collection view had the keys when an entry opened over it: it takes them back on return.
        private var keysBeforeOpen = false
        private var sceneActive = false
        private var observingPlace = false
        /// Sweep 2c · 1.3 speed — the place is the one shown (false: Recents kept built but hidden, MacKeptPlaces). While
        /// false the view is not `current`, takes no keys and shows no hover; going hidden it scrolls back to the top.
        private(set) var placeActive = true

        func apply(_ v: MacEntryCollectionView) {
            mode = v.mode; spacing = v.spacing; topInset = v.topInset; bottomInset = v.bottomInset
            appFont = v.appFont; store = v.store; router = v.router; selection = v.selection
            onGridWidth = v.onGridWidth; onScroll = v.onScroll; onOpen = v.onOpen
            listHeader = v.mode.isList ? v.listHeader : nil
            placeActive = v.placeActive
        }

        // MARK: Layout

        func makeLayout() -> UICollectionViewCompositionalLayout {
            let layout = MacEntryLayout { [weak self] index, env in
                guard let self else { return nil }
                return self.section(index, width: env.container.effectiveContentSize.width)
            }
            layout.register(MacListPanelView.self, forDecorationViewOfKind: MacListPanelView.kind)
            layout.register(MacRecentsPaneView.self, forDecorationViewOfKind: MacRecentsPaneView.kind)
            return layout
        }

        private func section(_ index: Int, width w: CGFloat) -> NSCollectionLayoutSection {
            switch mode {
            case let .cards(targetWidth, railLane):
                return cardsSection(width: w, targetWidth: targetWidth, railLane: railLane)
            case .list:
                return listSection(width: w)
            case .recents:
                return recentsSection(index, width: w)
            }
        }

        /// Parity L5 — one panel: rows full width inside it (each row keeps today's 10 pt inner side padding), 16 pt side
        /// padding, 6 pt panel padding top and bottom, 24 pt under the panel. The panel is the section background
        /// (`MacEntryLayout` fits it to the rows ± 6 pt). L1 (1.3 fix-up 2) — the header (count + sort) is the section's
        /// header, over the panel as today (18 pt over its text, 10 pt under it), so it scrolls with the rows and the
        /// panel's lift (radius 26, y 11: ~15 pt above the panel) is drawn inside the content, not clipped at y 0.
        private func listSection(width w: CGFloat) -> NSCollectionLayoutSection {
            let h = listRowHeight
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(h)))
            let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(h)), subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsetsReference = .none
            section.supplementaryContentInsetsReference = .none
            let withHeader = listHeader != nil
            section.contentInsets = NSDirectionalEdgeInsets(top: withHeader ? 0 : 6, leading: 16, bottom: 6 + 24, trailing: 16)
            if withHeader {
                // The header view is that much taller than the header: the panel's 6 pt top padding sits under it.
                section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .absolute(max(1, w - 32)), heightDimension: .absolute(listHeaderHeight + 6)),
                    elementKind: MacListHeaderView.kind, alignment: .top, absoluteOffset: .zero)]
            }
            let panel = NSCollectionLayoutDecorationItem.background(elementKind: MacListPanelView.kind)
            panel.zIndex = -1
            section.decorationItems = [panel]
            return section
        }

        /// Parity R6 / R7 — per bucket: the eyebrow (4 pt in from the pane's edge, 10 pt above it), then the pane of rows
        /// with a 0.5 pt hairline under every row but the last; 24 pt between buckets, 20 pt sides, 4 pt over the first,
        /// 120 pt under the last. The rows are one custom group so a hairline is part of the row above it.
        private func recentsSection(_ index: Int, width w: CGFloat) -> NSCollectionLayoutSection {
            let n = index < buckets.count ? buckets[index].ids.count : 0
            let last = index == buckets.count - 1
            let rh = recentsRowHeight, hair: CGFloat = 0.5
            let rowsW = max(1, w - 40)
            let groupH = max(1, CGFloat(n) * rh + CGFloat(max(n - 1, 0)) * hair)
            let group = NSCollectionLayoutGroup.custom(layoutSize: .init(widthDimension: .absolute(rowsW), heightDimension: .absolute(groupH))) { _ in
                (0..<n).map { k in
                    NSCollectionLayoutGroupCustomItem(frame: CGRect(x: 0, y: CGFloat(k) * (rh + hair), width: rowsW, height: k == n - 1 ? rh : rh + hair))
                }
            }
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsetsReference = .none
            section.supplementaryContentInsetsReference = .none
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: last ? 120 : 24, trailing: 20)
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .absolute(rowsW), heightDimension: .absolute(recentsHeaderHeight + 10 + (index == 0 ? 4 : 0))),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top,
                absoluteOffset: .zero)   // the section's 20 pt sides already place it (measured: an x offset doubled them)
            section.boundarySupplementaryItems = [header]
            let pane = NSCollectionLayoutDecorationItem.background(elementKind: MacRecentsPaneView.kind)
            pane.zIndex = -1
            section.decorationItems = [pane]
            return section
        }

        /// The rows' heights from today's SwiftUI rows at the current font (each row is one line of title + one line, so
        /// one measurement per font serves every row).
        func measureRows(_ sample: [Node]) {
            guard measuredFont != appFont, let store, let router, let selection else { return }
            guard let node = sample.first(where: { !$0.title.isEmpty }) ?? sample.first else { return }
            measuredFont = appFont
            func height<V: View>(_ v: V) -> CGFloat {
                let hc = UIHostingController(rootView: v.environment(store).environment(router).environment(selection)
                    .environment(\.appBodyFont, appFont))
                return hc.sizeThatFits(in: CGSize(width: 700, height: CGFloat.greatestFiniteMagnitude)).height
            }
            switch mode {
            case .cards: break
            case .list:
                let h = height(MacListRow(node: node, showCollection: false, keyboardFocused: false, hover: Self.noHover,
                                          appFont: appFont, selectionMark: true) {})
                if h > 1 { listRowHeight = h }
            case .recents:
                let h = height(RecentNodeRow(node: node, timestamp: node.updatedAt, ink: AppearancePalette.ink, appFont: appFont)
                    .padding(.horizontal, 18).padding(.vertical, 14))
                if h > 1 { recentsRowHeight = h }
                let e = height(RecentsView.eyebrow("Today", appFont: appFont))
                if e > 1 { recentsHeaderHeight = e }
            }
        }

        /// The List header's height at the current font (one line; the count and the sort label never wrap).
        func measureListHeader() {
            guard let listHeader, headerFont != appFont else { return }
            headerFont = appFont
            let hc = UIHostingController(rootView: listHeader.environment(\.appBodyFont, appFont))
            let h = hc.sizeThatFits(in: CGSize(width: 700, height: CGFloat.greatestFiniteMagnitude)).height
            if h > 1 { listHeaderHeight = h }
        }

        /// The List rows' hover tracker stays idle in the cells (the collection view draws the wash).
        static let noHover = MacListHover()

        /// Parity C4 / C5 — NodeGridView.gridContent's rule: as many columns as keep the cards nearest the chosen width;
        /// the cells fill the rest; 5:7; spacing 10; insets 10 / 10 + rail lane, top 6, bottom 24.
        private func cardsSection(width w: CGFloat, targetWidth: Double, railLane: CGFloat) -> NSCollectionLayoutSection {
            let cols = max(1, Int(((w - spacing - railLane) / (CGFloat(targetWidth) + spacing)).rounded()))
            columns = cols
            let cellW = max(1, (w - spacing * 2 - spacing * CGFloat(cols - 1) - railLane) / CGFloat(cols))
            let cellH = cellW * 7.0 / 5.0
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(cellW), heightDimension: .absolute(cellH)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cellH)),
                repeatingSubitem: item, count: cols)
            group.interItemSpacing = .fixed(spacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsetsReference = .none
            section.contentInsets = NSDirectionalEdgeInsets(top: topInset, leading: spacing, bottom: bottomInset, trailing: spacing + railLane)
            return section
        }

        // MARK: Setup

        func attach(_ cv: MacEntryUICollectionView) {
            collectionView = cv
            cv.coordinator = self
            cv.backgroundColor = .clear
            cv.contentInsetAdjustmentBehavior = .never
            cv.accessibilityIdentifier = mode.accessibilityIdentifier
            cv.delegate = self
            // One selected set: SelectionService's. UIKit's selection and focus stay off.
            cv.allowsSelection = false
            cv.allowsFocus = false
            // TODO(sweep 2c · 3.1) — drag a card out as a named file. Parity C39 / S3: nothing lifts today.
            cv.dragInteractionEnabled = false

            let cards = UICollectionView.CellRegistration<MacEntryCardCell, String> { [weak self] cell, _, id in
                guard let self, let node = self.byID[id] else { return }
                cell.coordinator = self
                cell.show(node)
                cell.setCursor(self.isCursor(id))
                cell.setPlaceShowing(self.placeShowing)
                cell.setAlive(self.aliveID == id)
                cell.setHover(self.hoveredID == id || PointerHover<RoundedRectangle>.forced, animated: false)
                let d = self.decor(id)
                cell.setDecor(selecting: d.selecting, picked: d.picked, glow: d.glow, animated: false)
            }
            #if DEBUG || PERFLOG
            // Sweep 2c · 1.2 floor bench — `-MacCardsEmpty cells`: bare cells (no SwiftUI, no shadow), two flat colours.
            if MacCardsFloor.empty == "cells" {
                let bare = UICollectionView.CellRegistration<MacCardsBareCell, String> { cell, ip, _ in cell.show(index: ip.item) }
                dataSource = UICollectionViewDiffableDataSource(collectionView: cv) { cv, ip, id in
                    cv.dequeueConfiguredReusableCell(using: bare, for: ip, item: id)
                }
                Perf.mark("cards floor empty cells make (entry collection)")
            }
            MacCardsFloor.target = cv   // `-MacCardsAutoScroll` drives this scroll view
            #endif
            let rows = UICollectionView.CellRegistration<MacEntryListCell, String> { [weak self] cell, ip, id in
                guard let self, let node = self.byID[id] else { return }
                cell.coordinator = self
                cell.show(node, showCollection: self.listCollectionColumn)
                cell.setCursor(self.isCursor(id))
                cell.setHover(self.hoveredID == id || PointerHover<RoundedRectangle>.forced, animated: false)
            }
            let recents = UICollectionView.CellRegistration<MacEntryRecentsCell, String> { [weak self] cell, _, id in
                guard let self, let node = self.byID[id] else { return }
                cell.coordinator = self
                if case let .recents(byCreated) = self.mode { cell.show(node, byCreated: byCreated) }
                cell.setCursor(self.isCursor(id))
                cell.setHover(self.hoveredID == id || PointerHover<RoundedRectangle>.forced, animated: false)
            }
            if dataSource == nil {
                dataSource = UICollectionViewDiffableDataSource(collectionView: cv) { [weak self] cv, ip, id in
                    switch self?.mode {
                    case .list?: return cv.dequeueConfiguredReusableCell(using: rows, for: ip, item: id)
                    case .recents?: return cv.dequeueConfiguredReusableCell(using: recents, for: ip, item: id)
                    default: return cv.dequeueConfiguredReusableCell(using: cards, for: ip, item: id)
                    }
                }
            }
            // Recents' eyebrows.
            let header = UICollectionView.SupplementaryRegistration<MacRecentsHeaderView>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, ip in
                guard let self else { return }
                view.show(ip.section < self.buckets.count ? self.buckets[ip.section].label : "", appFont: self.appFont,
                          topPad: ip.section == 0 ? 4 : 0)
            }
            // The List's header (count + sort).
            let listHead = UICollectionView.SupplementaryRegistration<MacListHeaderView>(elementKind: MacListHeaderView.kind) { [weak self] view, _, _ in
                guard let self, let h = self.listHeader else { return }
                view.show(h, appFont: self.appFont)
                self.listHeaderView = view
            }
            dataSource?.supplementaryViewProvider = { cv, kind, ip in
                if kind == MacListHeaderView.kind { return cv.dequeueConfiguredReusableSupplementary(using: listHead, for: ip) }
                return cv.dequeueConfiguredReusableSupplementary(using: header, for: ip)
            }

            // The click: observes the press, never takes the touch from anyone (the window's focus-glow observer, the
            // scroll view's own stop-on-press).
            let tap = UITapGestureRecognizer(target: self, action: #selector(clicked(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            cv.addGestureRecognizer(tap)
            // The hover: one recogniser for the whole view (parity C19).
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
            hover.delegate = self
            cv.addGestureRecognizer(hover)
            // 1.4 — the box drag: begins only off an item (a press on an item is a click); UIKit draws the band.
            let band = UIBandSelectionInteraction { [weak self] i in self?.bandChanged(i) }
            band.shouldBeginHandler = { [weak self] _, p in self?.bandMayBegin(at: p) ?? false }
            cv.addInteraction(band)

            cv.onWidth = { [weak self] w in self?.widthChanged(w) }
            for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(sceneActivity(_:)), name: name, object: nil)
            }
            observePlace()
            observeMode()
            observeDecor()
            MacCardFaces.shared.listen(self)
            cv.updateKeyboardScrolling()
            applySnapshot()
            scheduleWarm(after: 0.6)
        }

        /// 1.4 — the mode ending (Esc, Done, a batch action, an open, another place) forgets the anchor: the next ⇧-click
        /// starts afresh (the Finder's "no anchor yet").
        private var observingMode = false
        private func observeMode() {
            guard let selection, !observingMode else { return }
            observingMode = true
            withObservationTracking { _ = selection.isActive } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.observingMode = false
                    if !(self.selection?.isActive ?? false) {
                        self.anchorID = nil; self.rangeBase = []; self.bandBase = []
                        self.showCursor(false)
                    }
                    self.collectionView?.updateKeyboardScrolling()
                    self.observeMode()
                }
            }
        }

        // MARK: Place showing (C12)

        @objc private func sceneActivity(_ n: Notification) {
            guard let scene = n.object as? UIScene, scene === collectionView?.window?.windowScene else { return }
            sceneActive = n.name == UIScene.didActivateNotification
            refreshPlace()
        }

        /// `store.isInDetailView`, observed (re-armed after each change; read on the next runloop, after the change).
        private func observePlace() {
            guard let store, !observingPlace else { return }
            observingPlace = true
            withObservationTracking { _ = store.isInDetailView } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.observingPlace = false
                    self?.refreshPlace()
                    self?.observePlace()
                }
            }
        }

        /// The view joined / left a window, or the scene's activity or the open entry changed: recompute and push.
        func windowChanged() {
            sceneActive = collectionView?.window?.windowScene?.activationState == .foregroundActive
            refreshPlace()
        }

        func refreshPlace() {
            guard let cv = collectionView else { return }
            let open = store?.isInDetailView ?? false
            let showing = cv.window != nil && sceneActive && !open && placeActive
            if cv.accessibilityElementsHidden == placeActive { cv.accessibilityElementsHidden = !placeActive }
            if !placeActive {   // 1.3 speed — kept but hidden (MacKeptPlaces): not the view on screen
                if cv.isFirstResponder { cv.resignFirstResponder() }
                if Self.current === self { Self.current = nil }
                if MacSelLog.source === self { MacSelLog.source = nil }
                pointerInWindow = nil
                setHover(nil)
            }
            // Keys (1.3 fix-up 6): an entry opened over the view takes them away (and gets them back on return, 1.4).
            if open, cv.isFirstResponder { keysBeforeOpen = true; cv.resignFirstResponder() }
            // 1.4 (C30, row 22) — an entry opened by any path (the menu's Open, the Librarian…) over the view on screen
            // ends the mode. (Not `cv.window`: a pushed entry takes the view out of the window before this runs.)
            if open, Self.current === self, let selection, selection.isActive { MacSelLog.mark("open"); selection.exit() }
            if cv.window != nil, !open, placeActive {
                Self.current = self
                MacSelLog.source = self
                if keysBeforeOpen { keysBeforeOpen = false; DispatchQueue.main.async { [weak self] in self?.takeKeys(fromField: false) } }
            }
            // Sweep 2c · 6 fix (SF3) — Cards showing (in the window, no entry over it, its place shown; the app's activity
            // aside): the card caches stay; otherwise they are let go a while later.
            MacCardCacheRelease.cards(self, showing: mode.isCards && cv.window != nil && !open && placeActive)
            guard showing != placeShowing else { return }
            placeShowing = showing
            Perf.mark("entry collection place \(showing ? "showing" : "hidden")")
            for case let cell as MacEntryCardCell in cv.subviews { cell.setPlaceShowing(showing) }
            refreshAlive()
        }

        func update(_ v: MacEntryCollectionView) {
            let oldMode = mode, oldFont = appFont, oldBuckets = buckets, wasActive = placeActive
            apply(v)
            guard let cv = collectionView else { return }
            if placeActive != wasActive {   // 1.3 speed — shown / hidden (MacKeptPlaces)
                Perf.mark("entry collection kept \(placeActive ? "shown" : "hidden")")
                if !placeActive { cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false) }
                refreshPlace()
            }
            let fontChanged = appFont != oldFont
            if fontChanged { measureRows(v.nodes); measureListHeader() }
            if let h = listHeader { listHeaderView?.show(h, appFont: appFont) }   // the count, the sort label
            if mode.isCards != oldMode.isCards { refreshPlace() }   // 6 fix (SF3) — Cards ↔ List in the same view
            if mode != oldMode || fontChanged {
                if mode.isCards { widthChanged(cv.bounds.width, force: true) }
                cv.collectionViewLayout.invalidateLayout()
                cv.updateKeyboardScrolling()
            }
            // Recents: a new sort re-buckets and re-times every row (R5).
            nodesChanged(v.nodes, buckets: v.buckets, bucketsChanged: v.buckets != oldBuckets,
                         reconfigureAll: fontChanged || mode != oldMode)
            refreshAlive()   // 1.5 — a mode or entry change (a photo added) can end the live card
        }

        /// Parity C14 — a card / row is configured again only when a field it draws changed (`reconfigureItems`); an order
        /// or membership change applies a new snapshot without animation (C27).
        private func nodesChanged(_ given: [Node], buckets givenBuckets: [MacEntryBucket], bucketsChanged: Bool, reconfigureAll: Bool) {
            let (new, newBuckets) = uniqued(given, givenBuckets)
            let ids = new.map(\.id)
            let oldIDs = nodes.map(\.id)
            var changed: [String] = []
            for n in new { if let o = byID[n.id], !sameItem(o, n) { changed.append(n.id) } }
            nodes = new
            buckets = newBuckets
            byID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            if measuredFont == nil { measureRows(new) }   // the first entries arrived after the view was made
            if ids != oldIDs || (mode.isRecents && bucketsChanged) {
                applySnapshot()
                if mode.isRecents { refreshHeaders() }
                scheduleWarm()
            }
            for id in changed { MacCardFaces.shared.invalidate(id) }   // 1.3 speed: an edit makes the card's face stale
            if reconfigureAll { changed = ids }   // a live Font switch repaints every card / row
            if !changed.isEmpty, var snap = dataSource?.snapshot() {
                snap.reconfigureItems(changed.filter { snap.indexOfItem($0) != nil })
                dataSource?.apply(snap, animatingDifferences: false)
            }
        }

        /// Risk 1 (1.3 fix-up 1) — a duplicated id would raise in the diffable data source (today's `ForEach` only warned):
        /// keep the first of each id, as `byID` does; a Perf mark counts the dropped ones (the A3 check still sees them).
        private func uniqued(_ given: [Node], _ givenBuckets: [MacEntryBucket]) -> ([Node], [MacEntryBucket]) {
            var seen = Set<String>(minimumCapacity: given.count)
            let nodes = given.filter { seen.insert($0.id).inserted }
            var dropped = given.count - nodes.count
            var buckets = givenBuckets
            if mode.isRecents {
                var seenB = Set<String>(minimumCapacity: given.count)
                buckets = givenBuckets.map { MacEntryBucket(label: $0.label, ids: $0.ids.filter { seenB.insert($0).inserted }) }
                dropped = max(dropped, givenBuckets.reduce(0) { $0 + $1.ids.count } - buckets.reduce(0) { $0 + $1.ids.count })
            }
            if dropped > 0 {
                Perf.mark("entry collection duplicate ids dropped \(dropped)")
                #if DEBUG
                lastDuplicatesDropped = dropped
                #endif
            }
            return (nodes, buckets)
        }
        #if DEBUG
        private(set) var lastDuplicatesDropped = 0
        /// Self-test: feed nodes (and buckets) as an update would.
        func debugFeed(_ nodes: [Node], buckets: [MacEntryBucket]) {
            nodesChanged(nodes, buckets: buckets, bucketsChanged: true, reconfigureAll: false)
        }
        #endif

        private func applySnapshot() {
            byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            if mode.isRecents {
                // One section per non-empty bucket (R6).
                let live = buckets.filter { !$0.ids.isEmpty }
                buckets = live
                snap.appendSections(Array(live.indices))
                for (i, b) in live.enumerated() { snap.appendItems(b.ids, toSection: i) }
            } else {
                snap.appendSections([0])
                snap.appendItems(nodes.map(\.id))
            }
            dataSource?.apply(snap, animatingDifferences: false)
            order = snap.itemIdentifiers
            orderIndex = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            MacSelLog.write("items n=\(order.count) view=\(mode.isCards ? "cards" : mode.isList ? "list" : "recents")")
            if let k = keyIndex, k >= order.count { setKeyIndex(order.isEmpty ? nil : order.count - 1) }
        }

        /// 1.4 — the positions (in `order`) of `ids`, sorted (the log's `idx`).
        func indices(of ids: Set<String>) -> [Int] { ids.compactMap { orderIndex[$0] }.sorted() }
        func position(of id: String) -> Int? { orderIndex[id] }

        /// Recents: the eyebrows on screen take their section's label (sections are numbered, so a new bucketing reuses them).
        private func refreshHeaders() {
            guard let cv = collectionView else { return }
            let kind = UICollectionView.elementKindSectionHeader
            for ip in cv.indexPathsForVisibleSupplementaryElements(ofKind: kind) where ip.section < buckets.count {
                (cv.supplementaryView(forElementKind: kind, at: ip) as? MacRecentsHeaderView)?
                    .show(buckets[ip.section].label, appFont: appFont, topPad: ip.section == 0 ? 4 : 0)
            }
        }

        /// What a cell draws: the card's fields (today's `NodeTileView ==`); a List row adds its collection, journal day and
        /// the private flag; a Recents row its created date. Font, size and selection are handled apart.
        private func sameItem(_ l: Node, _ r: Node) -> Bool {
            let card = l.title == r.title && l.summary == r.summary && l.tags == r.tags && l.items == r.items &&
                l.coverImageRelativePath == r.coverImageRelativePath && l.descriptionOnCard == r.descriptionOnCard &&
                l.updatedAt == r.updatedAt
            switch mode {
            case .cards: return card
            case .list: return card && l.collectionIDs == r.collectionIDs && l.journalDate == r.journalDate && l.isPrivate == r.isPrivate
            case .recents: return l.title == r.title && l.tags == r.tags && l.updatedAt == r.updatedAt && l.createdAt == r.createdAt
                && l.isPrivate == r.isPrivate
            }
        }

        func node(at ip: IndexPath) -> Node? {
            guard let id = dataSource?.itemIdentifier(for: ip) else { return nil }
            return byID[id]
        }
        func indexPath(for id: String) -> IndexPath? { dataSource?.indexPath(for: id) }

        // MARK: Width changes — scale, then settle

        private func widthChanged(_ w: CGFloat, force: Bool = false) {
            if w != lastWidth { onGridWidth?(w) }   // C9 — ⌘+ / ⌘− need the live width
            let had = lastWidth
            lastWidth = w
            switch mode {
            case .cards: break
            case .list:
                // L8 — the collection column at ≥ 660 pt of content (the rows simply lay out again at the new width: the
                // hosting views are kept; only crossing the threshold reconfigures the rows on screen).
                let column = w - 32 >= NodeListView.macCollectionColumnMinWidth
                if column != listCollectionColumn {
                    listCollectionColumn = column
                    // Every row cell the view holds, prepared-not-shown ones too (1.3 fix-up 8); `willDisplay` checks again.
                    for case let cell as MacEntryListCell in collectionView?.subviews ?? [] { cell.setShowCollection(column) }
                }
                return
            case .recents:
                return
            }
            guard had > 0 || force else { return }
            scaling = true
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.settle() }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }

        private func settle() {
            guard scaling, let cv = collectionView else { return }
            scaling = false
            Perf.mark("entry collection settle")
            Perf.interval("entryCollection.settle") {
                // Every card cell the view holds — prepared-not-shown ones too (1.3 fix-up 8): one laid out while scaling
                // would keep its transform. `willDisplay` lays a cell out again as well.
                for case let cell as MacEntryCardCell in cv.subviews { cell.setNeedsLayout(); cell.layoutIfNeeded() }
                cv.layoutIfNeeded()
            }
            // C20 — the wash lands on the card now under a still pointer.
            if let p = pointerInWindow, let window = cv.window { pickHover(at: cv.convert(p, from: window)) }
            scheduleWarm()
        }

        // MARK: Selection (1.4) — every gesture lands in one of these; `SelectionService` holds the set.

        private var selecting: Bool { selection?.isActive ?? false }

        /// The mode on here, if it isn't (⌘ / ⇧-click, a box drag, ⌘A, ⇧-arrow enter it).
        @discardableResult
        private func enterMode(via: String) -> Bool {
            guard let selection else { return false }
            if selection.isActive { return true }
            guard let router, let store, let scope = MacSelection.scope(router, store) else { return false }
            MacSelLog.mark(via)
            selection.enter(scope: scope)
            return true
        }

        /// Replace the selected set (the mode is on), marking where the change came from.
        private func commit(_ ids: Set<String>, via: String) {
            guard let selection, selection.isActive else { return }
            MacSelLog.mark(via)
            selection.set(ids)
        }

        /// The anchor (and the cursor) on `id`; a later ⇧ range keeps what is selected now.
        private func setAnchor(_ id: String?) {
            anchorID = id
            rangeBase = selection?.selected ?? []
            if let id, let i = orderIndex[id] { showCursor(true); setKeyIndex(i) }
        }

        /// The ids from `a` to `b` in the order shown, both included.
        private func run(_ a: String, _ b: String) -> Set<String> {
            guard let i = orderIndex[a], let j = orderIndex[b] else { return [b] }
            return Set(order[min(i, j)...max(i, j)])
        }

        /// The collection view takes the keys (arrows, Space, ↩, ⌘A), unless a text view is being typed in (a note, the
        /// Librarian's Ask). Block 2 fixes (MacSelectionSelfTest 65/69, then real keys): a ONE-LINE field left holding the
        /// keys — the toolbar search after its Esc / Esc (empty, SwiftUI focus off, UIKit first responder still) — kept
        /// them from the List after View › List and the Select button: real ↓ ↓ ↓ ⇧↓ Space moved no cursor (the keys went
        /// to the search). An explicit act on the content (a click on it, a box drag, Select / Select Entries) now takes the
        /// keys from such a field, as a click outside one does (`MacClickEndsFieldEditing`, Finder's search ↔ results).
        /// `fromField` false (the return from an entry, not a click): a field holding the keys keeps them.
        func takeKeys(fromField: Bool = true) {
            guard let cv = collectionView, cv.keysLive, !cv.isFirstResponder else { return }
            FirstResponderProbe.current = nil
            UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
            if let input = FirstResponderProbe.current as? UITextInput {
                guard fromField, let field = input as? UITextField else { return }
                let resigned = field.resignFirstResponder()
                MacProofLog.note("1.4", "the view takes the keys from \(type(of: field)): resigned \(resigned)")
            }
            cv.becomeFirstResponder()
        }

        // MARK: Click — the one path (real clicks via `clicked`, the self-test directly)

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g is UITapGestureRecognizer, let cv = collectionView {
                pressStoppedScroll = cv.isDecelerating || cv.isDragging
            }
            return true
        }
        /// The press's modifier keys, from its event as it lands (the 2b spike's ⌘ / ⇧-click read them here: PASS).
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
            if g is UITapGestureRecognizer, event.type == .touches {
                pressModifiers = event.modifierFlags
                if let cv = collectionView { pressStoppedScroll = cv.isDecelerating || cv.isDragging }
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func clicked(_ g: UITapGestureRecognizer) {
            guard let cv = collectionView else { return }
            if pressStoppedScroll { pressStoppedScroll = false; return }   // C18 — the press stopped a flick
            let mods = pressModifiers.union(g.modifierFlags)
            pressModifiers = []
            click(at: g.location(in: cv), modifiers: mods)
        }

        /// Rows 1, 3, 5–8, 20 — a plain click opens (outside the mode) or toggles (in it); ⌘-click toggles (entering the
        /// mode); ⇧-click adds the run from the anchor to the selection the anchor was set on (the Finder: ⌘-clicked
        /// ones stay), or with no anchor just the item; a plain click on empty space clears (the mode stays). Every click
        /// gives the view the keys.
        func click(at p: CGPoint, modifiers m: UIKeyModifierFlags = []) {
            guard let cv = collectionView else { return }
            takeKeys()
            let cmd = m.contains(.command), shift = m.contains(.shift)
            guard let ip = cv.indexPathForItem(at: p), let node = node(at: ip) else {
                if selecting, !cmd, !shift {
                    commit([], via: "ground")
                    anchorID = nil; rangeBase = []
                }
                return
            }
            let id = node.id
            if shift {
                guard enterMode(via: "shift"), let selection else { return }
                if let a = anchorID, orderIndex[a] != nil {
                    commit(rangeBase.union(run(a, id)), via: "shift")
                    if let i = orderIndex[id] { setKeyIndex(i) }   // the anchor stays where it was
                } else {
                    commit(selection.selected.union([id]), via: "shift")
                    setAnchor(id)
                }
            } else if cmd || selecting {
                toggle(id, via: cmd ? "cmd" : "click")
            } else {
                open(node, via: "click")
            }
        }

        /// Toggle one item (entering the mode); the anchor and cursor move to it.
        func toggle(_ id: String, via: String) {
            guard enterMode(via: via), let selection else { return }
            var s = selection.selected
            if s.contains(id) { s.remove(id) } else { s.insert(id) }
            commit(s, via: via)
            setAnchor(id)
        }

        /// Rows 9 / 10 — ⌘A: every item shown (the scope as filtered), entering the mode.
        func selectAll() {
            guard !order.isEmpty, enterMode(via: "cmdA") else { return }
            commit(Set(order), via: "cmdA")
            rangeBase = Set(order)
        }

        /// A click, ↩ or an accessibility press on an item (VoiceOver's activate: toggles in the mode, else opens).
        func activate(_ node: Node) {
            if selecting { toggle(node.id, via: "click") } else { open(node, via: "click") }
        }

        /// Opening leaves the mode (row 14, C30); the log names the item's position.
        private func open(_ node: Node, via: String) {
            if collectionView?.isFirstResponder == true { keysBeforeOpen = true }   // they come back on return
            if let selection, selection.isActive { MacSelLog.mark("open"); selection.exit() }
            MacSelLog.write("open idx=\(orderIndex[node.id] ?? -1) via=\(via)")
            Perf.mark("entry collection open")
            onOpen?(node)
        }

        // MARK: Keyboard cursor (List: parity L12; 1.4: Cards and Recents too)
        // ↓ / ↑ (Cards: one row = `columns`; ← / → one card) move it, from the first / last item when there is none,
        // the item scrolled into view; ⇧ extends the selection from the anchor (entering the mode); Space toggles the
        // cursor's item (in the mode); ↩ opens it. The cursor: List / Recents ink 11 % behind the row, Cards a ring.

        enum Arrow { case up, down, left, right }

        func moveCursor(_ arrow: Arrow, extend: Bool = false) {
            guard let cv = collectionView, !order.isEmpty else { return }
            let n = order.count, cols = mode.isCards ? max(1, columns) : 1
            let to: Int
            if let from = keyIndex {
                switch arrow {
                case .left: guard mode.isCards else { return }; to = max(from - 1, 0)
                case .right: guard mode.isCards else { return }; to = min(from + 1, n - 1)
                case .up: to = from - cols >= 0 ? from - cols : from
                case .down:
                    // The Finder: down from the row above a short last row lands on the last item; on the last row, stays.
                    to = from / cols == (n - 1) / cols ? from : min(from + cols, n - 1)
                }
            } else {
                if !mode.isCards, arrow == .left || arrow == .right { return }
                to = (arrow == .down || arrow == .right) ? 0 : n - 1
            }
            let from = keyIndex ?? to
            showCursor(true)
            setKeyIndex(to)
            if extend, enterMode(via: "arrow"), let selection {
                if anchorID == nil || orderIndex[anchorID!] == nil { anchorID = order[from]; rangeBase = selection.selected }
                commit(rangeBase.union(run(anchorID!, order[to])), via: "arrow")
            } else {
                anchorID = order[to]
                rangeBase = selection?.selected ?? []
            }
            MacSelLog.write("cursor idx=\(to) cols=\(cols) extend=\(extend ? 1 : 0)")
            if let ip = indexPath(for: order[to]), let f = cv.layoutAttributesForItem(at: ip)?.frame {
                cv.scrollRectToVisible(f.insetBy(dx: 0, dy: -spacing), animated: false)
            }
        }
        /// The List's ↓ / ↑ (1.3's name, kept for its callers).
        func moveKey(_ step: Int) { moveCursor(step > 0 ? .down : .up) }

        /// Row 13 — Space toggles the cursor's item (the mode on).
        func spaceKey() {
            guard selecting, let i = keyIndex, order.indices.contains(i) else { return }
            toggle(order[i], via: "space")
        }

        /// Row 14 — ↩ opens the cursor's item (and leaves the mode).
        func returnKey() {
            guard let i = keyIndex, order.indices.contains(i), let node = byID[order[i]] else { return }
            open(node, via: "return")
        }

        func isCursor(_ id: String) -> Bool { cursorShown && keyIndex != nil && orderIndex[id] == keyIndex }

        /// Show / hide the cursor's mark on its item, keeping the index.
        private func showCursor(_ on: Bool) {
            guard on != cursorShown else { return }
            cursorShown = on
            guard let i = keyIndex, order.indices.contains(i), let ip = indexPath(for: order[i]) else { return }
            (collectionView?.cellForItem(at: ip) as? MacEntryHoverCell)?.setCursor(on)
        }

        private func setKeyIndex(_ i: Int?) {
            guard i != keyIndex, let cv = collectionView else { keyIndex = i; return }
            let old = keyIndex
            keyIndex = i
            for (x, on) in [(old, false), (i, cursorShown)] {
                guard let x, order.indices.contains(x), let ip = indexPath(for: order[x]) else { continue }
                (cv.cellForItem(at: ip) as? MacEntryHoverCell)?.setCursor(on)
            }
        }

        // MARK: Box drag (rows 15, 16) — `UIBandSelectionInteraction`; begins only off an item

        func bandMayBegin(at p: CGPoint) -> Bool { collectionView?.indexPathForItem(at: p) == nil }

        private func bandChanged(_ i: UIBandSelectionInteraction) {
            switch i.state {
            case .began: bandBegan(modifiers: i.initialModifierFlags)
            case .selecting: if let r = i.selectionRect { bandSelecting(r) }
            case .ended: bandEnded()
            default: break
            }
        }

        /// ⌘ / ⇧ held: the box adds to the selection; otherwise it replaces it.
        func bandBegan(modifiers m: UIKeyModifierFlags) {
            bandActive = true
            takeKeys()
            bandBase = selecting && (m.contains(.command) || m.contains(.shift)) ? (selection?.selected ?? []) : []
            MacSelLog.write("band began mods=\(m.contains(.command) ? "cmd" : m.contains(.shift) ? "shift" : "none")")
        }

        /// The items the box touches (in content coordinates), with the base; the mode starts once it touches one.
        func bandSelecting(_ r: CGRect) {
            guard let cv = collectionView, bandActive else { return }
            let hits = (cv.collectionViewLayout.layoutAttributesForElements(in: r) ?? [])
                .filter { $0.representedElementCategory == .cell && $0.frame.intersects(r) }
                .compactMap { dataSource?.itemIdentifier(for: $0.indexPath) }
            guard selecting || !hits.isEmpty, enterMode(via: "band") else { return }
            commit(bandBase.union(hits), via: "band")
        }

        func bandEnded() {
            guard bandActive else { return }
            bandActive = false
            let s = selection?.selected ?? []
            if let first = order.first(where: s.contains) { setAnchor(first) }
            MacSelLog.write("band ended n=\(s.count)")
        }

        // MARK: Hover (parity C19 / C20)

        @objc private func hovered(_ g: UIHoverGestureRecognizer) {
            guard let cv = collectionView else { return }
            switch g.state {
            case .began, .changed:
                let w = g.location(in: nil)   // window points: content scrolling under a still pointer doesn't move it
                if let last = pointerInWindow, hypot(w.x - last.x, w.y - last.y) <= 0.5 { return }
                pointerInWindow = w
                pickHover(at: g.location(in: cv))
            default:
                pointerInWindow = nil
                setHover(nil)
            }
        }

        private func pickHover(at p: CGPoint) {
            guard let cv = collectionView, placeActive else { return }
            setHover(cv.indexPathForItem(at: p).flatMap { dataSource?.itemIdentifier(for: $0) })
        }

        /// The pointer's item (the hover recogniser's one entry point; the 1.5 self-test drives it too).
        func setHover(_ id: String?) {
            guard id != hoveredID, let cv = collectionView else { return }
            let old = hoveredID
            hoveredID = id
            defer { refreshAlive() }
            guard !PointerHover<RoundedRectangle>.forced else { return }
            for (x, on) in [(old, false), (id, true)] {
                if let x, let ip = indexPath(for: x), let cell = cv.cellForItem(at: ip) as? MacEntryHoverCell {
                    cell.setHover(on, animated: true)
                }
            }
        }

        // MARK: The hovered card comes alive (sweep 2c · 1.5, MacHoverAlive)

        @objc private func aliveConditionsChanged() { DispatchQueue.main.async { [weak self] in self?.refreshAlive() } }

        /// Re-decide which card (at most one) runs its field, and tell the cells that change.
        func refreshAlive() {
            guard let cv = collectionView else { return }
            if !observingAlive {
                observingAlive = true   // removed with the others in dismantleUIView (removeObserver(coordinator))
                for n in [UIAccessibility.reduceMotionStatusDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange,
                          ProcessInfo.thermalStateDidChangeNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(aliveConditionsChanged), name: n, object: nil)
                }
            }
            var want: String?
            if mode.isCards, placeShowing, let id = hoveredID, MacHoverAlive.blockedBy == nil,
               let n = byID[id], n.coverImageRelativePath == nil { want = id }
            guard want != aliveID else { return }
            let old = aliveID
            aliveID = want
            for (x, on) in [(old, false), (want, true)] {
                if let x, let ip = indexPath(for: x), let cell = cv.cellForItem(at: ip) as? MacEntryCardCell { cell.setAlive(on) }
            }
            // A cell prepared for another item that still says alive (reuse is covered by prepareForReuse).
            if want == nil { for case let cell as MacEntryCardCell in cv.subviews where cell.play.alive { cell.setAlive(false) } }
        }

        func scrollViewDidScroll(_ sv: UIScrollView) {
            // Content moving under a still pointer: the wash goes until the pointer moves (C19).
            if hoveredID != nil { setHover(nil) }
            onScroll?()
            // 1.3 speed — faces for the next screen in the direction of travel, ahead of it (one a turn).
            guard mode.isCards else { return }
            let now = CACurrentMediaTime(), y = sv.contentOffset.y
            let down = y >= lastScrollY
            lastScrollY = y
            lastScrollAt = now
            if now - lastAheadAt > 0.1 { lastAheadAt = now; requestAhead(down: down) }
        }

        // MARK: Card faces (1.3 speed fix-up, MacCardFace.swift)

        private var lastScrollY: CGFloat = 0
        private var lastScrollAt = 0.0
        private var lastAheadAt = 0.0
        private var warmWork: DispatchWorkItem?
        private var observingDecor = false

        /// What a face render needs (the environment the cards' SwiftUI had).
        var faceContext: MacCardFaces.Context? {
            guard let store, let router, let selection else { return nil }
            return MacCardFaces.Context(store: store, router: router, selection: selection, font: appFont)
        }

        /// Scrolling (in the last 250 ms) or scaling: the faces' idle work waits.
        var facesBusy: Bool { scaling || bandActive || CACurrentMediaTime() - lastScrollAt < 0.25 }

        /// A face was made: the cells of its entry show it if it is the one they want.
        func faceLanded(_ f: MacCardFaces.Face) {
            guard mode.isCards, let cv = collectionView else { return }
            for case let cell as MacEntryCardCell in cv.subviews where cell.node?.id == f.key.id { cell.faceLanded(f) }
        }

        /// A setting every card reads changed: every card picks its face again, then the scope is warmed again.
        func styleChanged() {
            guard mode.isCards, let cv = collectionView else { return }
            for case let cell as MacEntryCardCell in cv.subviews { cell.restyle() }
            scheduleWarm()
        }

        /// The next screen in the direction of a scroll: its missing faces, queued ahead of it.
        private func requestAhead(down: Bool) {
            guard let cv = collectionView, let ctx = faceContext else { return }
            let b = cv.bounds
            let r = CGRect(x: b.minX, y: down ? b.maxY : b.minY - b.height, width: b.width, height: b.height)
            let F = MacCardFaces.shared
            let dark = cv.traitCollection.userInterfaceStyle == .dark, scale = cv.traitCollection.displayScale
            for a in cv.collectionViewLayout.layoutAttributesForElements(in: r) ?? [] where a.representedElementCategory == .cell {
                guard let id = dataSource?.itemIdentifier(for: a.indexPath), let n = byID[id] else { continue }
                let k = F.key(n, size: a.size, dark: dark, scale: scale, font: appFont)
                if !F.has(k) { F.request(k, node: n, ctx: ctx, priority: .ahead) }
            }
        }

        func cancelWarm() { warmWork?.cancel(); warmWork = nil }

        /// The rest of the scope's faces at the cards' size, nearest the visible cards first, in idle turns.
        func scheduleWarm(after: Double = 0.4) {
            guard mode.isCards else { return }
            warmWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.warm() }
            warmWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
        }

        private func warm() {
            guard mode.isCards, let cv = collectionView, cv.window != nil, let ctx = faceContext, !order.isEmpty else { return }
            #if DEBUG || PERFLOG
            if MacCardsFloor.empty == "cells" { return }
            #endif
            if scaling { scheduleWarm(); return }
            guard let size = cv.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.size, size.width > 1 else { return }
            let F = MacCardFaces.shared
            F.dropWarm()
            let dark = cv.traitCollection.userInterfaceStyle == .dark, scale = cv.traitCollection.displayScale
            let vis = cv.indexPathsForVisibleItems.map(\.item)
            let mid = vis.isEmpty ? 0 : (vis.min()! + vis.max()!) / 2
            let idx = order.indices.sorted { abs($0 - mid) < abs($1 - mid) }
            var asked = 0
            for i in idx {
                guard let n = byID[order[i]] else { continue }
                let k = F.key(n, size: size, dark: dark, scale: scale, font: appFont)
                if !F.has(k) { F.request(k, node: n, ctx: ctx, priority: .warm); asked += 1 }
            }
            Perf.mark("cardface warm \(asked) of \(order.count)")
        }

        /// The overlays a card shows: the mode's badge, picked, the focus glow.
        func decor(_ id: String) -> (selecting: Bool, picked: Bool, glow: Bool) {
            let on = selection?.isActive ?? false
            return (on, on && (selection?.isSelected(id) ?? false), router?.focusedHighlightNodeID == id)
        }

        /// The selection and the focus glow, observed (re-armed after each change) and pushed to every card cell.
        private func observeDecor() {
            guard let selection, let router, !observingDecor else { return }
            observingDecor = true
            withObservationTracking {
                _ = selection.isActive; _ = selection.selected; _ = router.focusedHighlightNodeID
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.observingDecor = false
                    self.refreshDecor(animated: true)
                    self.observeDecor()
                }
            }
        }

        private func refreshDecor(animated: Bool) {
            guard mode.isCards, let cv = collectionView else { return }
            for case let cell as MacEntryCardCell in cv.subviews {
                guard let id = cell.node?.id else { continue }
                let d = decor(id)
                cell.setDecor(selecting: d.selecting, picked: d.picked, glow: d.glow, animated: animated && cell.window != nil)
            }
        }

        // MARK: Right-click (parity C21 / C22, §G-4)

        func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemsAt ips: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
            guard let ip = cv.indexPathForItem(at: point) ?? ips.first, let node = node(at: ip) else { return nil }   // a gap: no menu
            let id = node.id
            // 1.4 rows 17 / 18 — on one of several selected entries: the batch menu "N entries"; otherwise the entry's own.
            if isBatchTarget(id), let n = selection?.count {
                MacSelLog.write("menu kind=batch n=\(n) idx=\(orderIndex[id] ?? -1)")
                return UIContextMenuConfiguration(identifier: "batch" as NSString, previewProvider: nil) { [weak self] _ in
                    self?.batchMenu()
                }
            }
            MacSelLog.write("menu kind=entry n=1 idx=\(orderIndex[id] ?? -1)")
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
                self?.entryMenu(nodeID: id)
            }
        }

        /// The batch menu, titled "N entries".
        func batchMenu() -> UIMenu {
            MacMenuItem.menu("\(selection?.count ?? 0) entries", batchMenuItems())
        }

        /// The right-click on `id` acts on the whole selection: the mode is on, `id` is selected, and so is another.
        func isBatchTarget(_ id: String) -> Bool {
            guard let selection, selection.isActive, selection.count > 1 else { return false }
            return selection.isSelected(id)
        }

        /// The batch menu: the bar's actions (C30) — Tag (New Tag… and every tag), Organize (in a collection: Add to… /
        /// Remove from Current / Move to…; elsewhere: the collections), Delete… (the bar's confirmation).
        func batchMenuItems() -> [MacMenuItem] {
            guard let store, let selection, let router else { return [] }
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

        /// `EntryContextMenu.items` as UIKit actions: Open · Make Private / Make Not Private (only when private entries
        /// are available) · Export… · divider · Delete… (destructive), each one `router.requestEntryAction`.
        func entryMenu(nodeID id: String) -> UIMenu {
            let isPrivate = byID[id]?.isPrivate ?? false
            let router = self.router
            var top: [UIMenuElement] = [
                UIAction(title: "Open", image: UIImage(systemName: "arrow.up.forward.square")) { _ in router?.requestEntryAction(.open, id) }
            ]
            if PrivateEntries.shared.available {
                top.append(UIAction(title: isPrivate ? "Make Not Private" : "Make Private",
                                    image: UIImage(systemName: isPrivate ? "lock.open" : "lock")) { _ in router?.requestEntryAction(.togglePrivate, id) })
            }
            top.append(UIAction(title: "Export…", image: UIImage(systemName: "square.and.arrow.up")) { _ in router?.requestEntryAction(.export, id) })
            let delete = UIAction(title: "Delete…", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                router?.requestEntryAction(.delete, id)
            }
            return UIMenu(title: "", children: [UIMenu(title: "", options: .displayInline, children: top),
                                                UIMenu(title: "", options: .displayInline, children: [delete])])
        }

        // MARK: Scroll-to

        /// Parity C23 / L15 — the card / row centred (Cards, List). Deferred a runloop by `onFocusRequest` already.
        func scrollToCentre(_ id: String, animated: Bool, tries: Int = 10) {
            guard let cv = collectionView else { return }
            // A request made before this view was laid out (C23: "also fires on appear"): wait for a size and the item.
            guard cv.bounds.height > 1, let ip = indexPath(for: id) else {
                if tries > 0 { DispatchQueue.main.async { [weak self] in self?.scrollToCentre(id, animated: animated, tries: tries - 1) } }
                return
            }
            cv.layoutIfNeeded()
            cv.scrollToItem(at: ip, at: .centeredVertically, animated: animated)
        }

        /// Parity C25 — the rail: the item at the top.
        func scrollToTop(_ id: String) {
            guard let cv = collectionView, let ip = indexPath(for: id) else { return }
            cv.scrollToItem(at: ip, at: .top, animated: true)
        }

        func stopMomentum() {
            guard let cv = collectionView else { return }
            cv.setContentOffset(cv.contentOffset, animated: false)
        }

        // MARK: Cells on / off screen (a card's shader animates only on screen)

        func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt ip: IndexPath) {
            if let c = cell as? MacEntryCardCell {
                c.setPlaceShowing(placeShowing)
                c.setOnScreen(true)
                // A cell prepared (and laid out) while the width was scaling: laid out again at its size (1.3 fix-up 8).
                if !scaling { c.setNeedsLayout() }
            }
            // A cell configured before a hover / cursor / column change that happened while it was off screen.
            if let id = dataSource?.itemIdentifier(for: ip) { (cell as? MacEntryHoverCell)?.setCursor(isCursor(id)) }
            if let c = cell as? MacEntryListCell {
                c.setShowCollection(listCollectionColumn)
            }
        }

        /// Recents: the row is the last of its bucket (no hairline under it, R7).
        func isLastInSection(_ ip: IndexPath) -> Bool {
            guard let cv = collectionView, ip.section < cv.numberOfSections else { return true }
            return ip.item >= cv.numberOfItems(inSection: ip.section) - 1
        }
        func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt ip: IndexPath) {
            (cell as? MacEntryCardCell)?.setOnScreen(false)
        }
    }
}

/// The collection view: reports width changes BEFORE its layout pass (the scale method needs to know first), and owns
/// the keys: the List's ↑ / ↓ / ↩ (parity L12) and, 1.4, every view's arrows, ⇧-arrows, Space (in the mode), ↩ and ⌘A.
final class MacEntryUICollectionView: UICollectionView {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    var onWidth: ((CGFloat) -> Void)?
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            onWidth?(bounds.width)
        }
        super.layoutSubviews()
    }

    /// 1.3 fix-up 6 (all three views since 1.4) — the keys are live only while the view is in a window and no entry is
    /// open over it; and its commands are offered only while it is itself first responder (a focused text field — the
    /// Librarian, search, an editor — holds first responder, so the keys stay the field's).
    var keysLive: Bool {
        guard let c = coordinator, window != nil, c.placeActive else { return false }
        return !(c.store?.isInDetailView ?? false)
    }

    override var canBecomeFirstResponder: Bool { keysLive }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, isFirstResponder { resignFirstResponder() }
        coordinator?.windowChanged()
        if window != nil { coordinator?.scheduleWarm() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { coordinator?.scheduleWarm() }
    }

    /// 1.4 row 11 — the scroll view's own arrow-key scrolling (UIScrollView `allowsKeyboardScrolling`) took plain ↑ / ↓
    /// before the view's key commands (real events: no cursor line for 9 presses, an animated scroll each; ⇧↓, ← / →
    /// fine). Off on the List (its ↑ / ↓ cursor, L12) and in the selection mode on every view; outside the mode Cards
    /// and Recents keep scrolling with the arrows (and Space) as today.
    func updateKeyboardScrolling() {
        guard let c = coordinator else { return }
        let want = !(c.mode.isList || (c.selection?.isActive ?? false))
        if allowsKeyboardScrolling != want { allowsKeyboardScrolling = want }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard keysLive, isFirstResponder, let c = coordinator else { return super.keyCommands }
        func key(_ input: String, _ mods: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let k = UIKeyCommand(input: input, modifierFlags: mods, action: action)
            k.wantsPriorityOverSystemBehavior = true   // the scroll view's own arrow scrolling yields (the spike's lost ↑ / ↓)
            return k
        }
        var k = [key(UIKeyCommand.inputDownArrow, [], #selector(listKeyDown)), key(UIKeyCommand.inputUpArrow, [], #selector(listKeyUp)),
                 key(UIKeyCommand.inputDownArrow, .shift, #selector(keyShiftDown)), key(UIKeyCommand.inputUpArrow, .shift, #selector(keyShiftUp)),
                 key("\r", [], #selector(listKeyReturn))]
        if c.mode.isCards {
            k += [key(UIKeyCommand.inputLeftArrow, [], #selector(keyLeft)), key(UIKeyCommand.inputRightArrow, [], #selector(keyRight)),
                  key(UIKeyCommand.inputLeftArrow, .shift, #selector(keyShiftLeft)), key(UIKeyCommand.inputRightArrow, .shift, #selector(keyShiftRight))]
        }
        // Space only while selecting (outside the mode it stays whoever else's).
        if c.selection?.isActive == true { k.append(key(" ", [], #selector(keySpace))) }
        return k
    }
    @objc func listKeyDown() { if keysLive { coordinator?.moveCursor(.down) } }
    @objc func listKeyUp() { if keysLive { coordinator?.moveCursor(.up) } }
    @objc func listKeyReturn() { if keysLive { coordinator?.returnKey() } }
    @objc func keyLeft() { if keysLive { coordinator?.moveCursor(.left) } }
    @objc func keyRight() { if keysLive { coordinator?.moveCursor(.right) } }
    @objc func keyShiftDown() { if keysLive { coordinator?.moveCursor(.down, extend: true) } }
    @objc func keyShiftUp() { if keysLive { coordinator?.moveCursor(.up, extend: true) } }
    @objc func keyShiftLeft() { if keysLive { coordinator?.moveCursor(.left, extend: true) } }
    @objc func keyShiftRight() { if keysLive { coordinator?.moveCursor(.right, extend: true) } }
    @objc func keySpace() { if keysLive { coordinator?.spaceKey() } }

    /// Rows 9 / 10 — Edit › Select All (⌘A) arrives here while the view holds the keys (in the mode or not: it enters it).
    override func selectAll(_ sender: Any?) { if keysLive { coordinator?.selectAll() } }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(selectAll(_:)) { return keysLive }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// The compositional layout with its panels fitted to their rows: a section background (the List's panel, a Recents
/// pane) spans exactly the section's rows (the List's ± its 6 pt padding), whatever the section's header and insets.
final class MacEntryLayout: UICollectionViewCompositionalLayout {
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        super.layoutAttributesForElements(in: rect)?.map { $0.representedElementCategory == .decorationView ? fitted($0) : $0 }
    }

    override func layoutAttributesForDecorationView(ofKind kind: String, at ip: IndexPath) -> UICollectionViewLayoutAttributes? {
        super.layoutAttributesForDecorationView(ofKind: kind, at: ip).map(fitted)
    }

    private func fitted(_ a: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard let cv = collectionView, a.indexPath.section < cv.numberOfSections else { return a }
        let s = a.indexPath.section, n = cv.numberOfItems(inSection: s)
        guard n > 0, let first = super.layoutAttributesForItem(at: IndexPath(item: 0, section: s)),
              let last = super.layoutAttributesForItem(at: IndexPath(item: n - 1, section: s)),
              let b = a.copy() as? UICollectionViewLayoutAttributes else { return a }
        let pad: CGFloat = a.representedElementKind == MacListPanelView.kind ? 6 : 0
        b.frame = CGRect(x: first.frame.minX, y: first.frame.minY - pad, width: first.frame.width,
                         height: last.frame.maxY - first.frame.minY + 2 * pad)
        return b
    }
}

#endif
