import SwiftUI
import UIKit

// Sweep 2c · 1.3 — ONE collection view for the Mac's Cards, List and Recents (Ops design-refs/sweep-2c/rebuild-plan.md).
//
// Stage 1 (this file + MacEntryCollectionCells.swift): the shared component and Cards on it. List (stage 2) and Recents
// (stage 3) are the `.list` / `.recents` cases of `MacEntryCollectionMode`, marked TODO where they slot in.
//
//   · A `UIViewRepresentable` around a `UICollectionView` subclass, a diffable data source keyed by node id.
//   · Cards: today's column rule (parity C4–C6), 5:7 cells, the SAME SwiftUI card in each cell (`NodeGridTile`, 1.1's
//     still pictures), scale-then-settle on a width change (the 2b spike's arm B: the card a cell has is scaled while
//     the width moves and laid out again once it has been still for 150 ms).
//   · Selection truth is `SelectionService` (shared with the Map, the selection header and the batch bar). UIKit's own
//     selection is OFF (`allowsSelection = false`), so there is never a second selected set. 1.3 keeps today's model
//     (a click opens; while View › Select Entries is on, a click toggles); 1.4 adds the Select button, ⌘ / ⇧-click,
//     box drag, ⌘A, arrows and Esc on top of `Coordinator.click(at:modifiers:)`, the one click path.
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

/// What the collection view shows. Only `.cards` is built (stage 1).
enum MacEntryCollectionMode: Equatable {
    /// Today's Cards: as many columns as keep the cards nearest `targetWidth`; `railLane` = the 30 pt the A–Z rail keeps
    /// (0 without a rail).
    case cards(targetWidth: Double, railLane: CGFloat)
    /// TODO(sweep 2c · 1.3 stage 2) — the List: one flat section of rows on one rounded panel (parity L4–L8), the panel a
    /// section background decoration; `collectionColumn` = the 150 pt collection column shown.
    case list(collectionColumn: Bool)
    /// TODO(sweep 2c · 1.3 stage 3) — Recents: one section per time bucket, a header supplementary view (R6) and a frosted
    /// pane per section as a background decoration (R7).
    case recents

    var accessibilityIdentifier: String {
        switch self {
        case .cards: return "cardsCollection"
        case .list: return "listCollection"
        case .recents: return "recentsCollection"
        }
    }
}

/// Lets the SwiftUI overlays (the rail, the focus request) reach the coordinator.
@MainActor final class MacEntryCollectionHandle {
    weak var coordinator: MacEntryCollectionView.Coordinator?
}

/// The SwiftUI face: the collection view, the focus request and (Cards) the A–Z rail over it.
struct MacEntryCollection: View {
    let mode: MacEntryCollectionMode
    let nodes: [Node]
    var scrubberMode: ScrubMode? = nil
    var spacing: CGFloat = 10
    var topInset: CGFloat = 6
    var bottomInset: CGFloat = 24
    let appFont: EntryBodyFont
    var onGridWidth: (CGFloat) -> Void = { _ in }
    var onOpen: (Node) -> Void

    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(SelectionService.self) private var selection
    @State private var handle = MacEntryCollectionHandle()

    var body: some View {
        let _ = Perf.body(Self.self)
        MacEntryCollectionView(
            mode: mode, nodes: nodes, spacing: spacing, topInset: topInset, bottomInset: bottomInset, appFont: appFont,
            store: store, router: router, selection: selection, handle: handle,
            onGridWidth: onGridWidth, onOpen: onOpen
        )
        // Parity C23 — a focus request (Librarian row, Done after +) scrolls the card to the centre, animated.
        .onFocusRequest { id in handle.coordinator?.scrollToCentre(id, animated: true) }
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
    let spacing: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let appFont: EntryBodyFont
    let store: CorpusStore
    let router: AppRouter
    let selection: SelectionService
    let handle: MacEntryCollectionHandle
    var onGridWidth: (CGFloat) -> Void
    var onOpen: (Node) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MacEntryUICollectionView {
        let c = context.coordinator
        c.apply(self)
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
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        weak var collectionView: MacEntryUICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>?
        private(set) var mode: MacEntryCollectionMode = .cards(targetWidth: NodeGridView.macCardWidthDefault, railLane: 0)
        private(set) var nodes: [Node] = []
        private var byID: [String: Node] = [:]
        private var spacing: CGFloat = 10
        private var topInset: CGFloat = 6
        private var bottomInset: CGFloat = 24
        private(set) var appFont: EntryBodyFont = .sourceSerif4
        private(set) var store: CorpusStore?
        private(set) var router: AppRouter?
        private(set) var selection: SelectionService?
        private var onGridWidth: ((CGFloat) -> Void)?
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
        /// The press that's landing began while the content was moving: it stops the momentum and opens nothing (C18).
        private var pressStoppedScroll = false

        func apply(_ v: MacEntryCollectionView) {
            mode = v.mode; spacing = v.spacing; topInset = v.topInset; bottomInset = v.bottomInset
            appFont = v.appFont; store = v.store; router = v.router; selection = v.selection
            onGridWidth = v.onGridWidth; onOpen = v.onOpen
        }

        // MARK: Layout

        func makeLayout() -> UICollectionViewCompositionalLayout {
            UICollectionViewCompositionalLayout { [weak self] _, env in
                guard let self else { return nil }
                return self.section(width: env.container.effectiveContentSize.width)
            }
        }

        private func section(width w: CGFloat) -> NSCollectionLayoutSection {
            switch mode {
            case let .cards(targetWidth, railLane):
                return cardsSection(width: w, targetWidth: targetWidth, railLane: railLane)
            case .list, .recents:
                // TODO(sweep 2c · 1.3 stages 2 / 3) — the List's and Recents' sections. Until then: full-width rows.
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(56)))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(56)), subitems: [item])
                return NSCollectionLayoutSection(group: group)
            }
        }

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
                cell.setHover(self.hoveredID == id || PointerHover<RoundedRectangle>.forced, animated: false)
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
            if dataSource == nil {
                dataSource = UICollectionViewDiffableDataSource(collectionView: cv) { cv, ip, id in
                    // TODO(sweep 2c · 1.3 stages 2 / 3) — `.list` / `.recents` dequeue their row cells here.
                    cv.dequeueConfiguredReusableCell(using: cards, for: ip, item: id)
                }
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

            cv.onWidth = { [weak self] w in self?.widthChanged(w) }
            applySnapshot()
        }

        func update(_ v: MacEntryCollectionView) {
            let oldMode = mode, oldFont = appFont
            apply(v)
            guard let cv = collectionView else { return }
            if mode != oldMode {
                widthChanged(cv.bounds.width, force: true)
                cv.collectionViewLayout.invalidateLayout()
            }
            nodesChanged(v.nodes, fontChanged: appFont != oldFont)
        }

        /// Parity C14 — a card is configured again only when a field it draws changed (`reconfigureItems`); an order or
        /// membership change applies a new snapshot without animation (C27).
        private func nodesChanged(_ new: [Node], fontChanged: Bool) {
            let ids = new.map(\.id)
            let oldIDs = nodes.map(\.id)
            var changed: [String] = []
            for n in new { if let o = byID[n.id], !Self.sameCard(o, n) { changed.append(n.id) } }
            nodes = new
            byID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            if ids != oldIDs { applySnapshot() }
            if fontChanged { changed = ids }   // a live Font switch repaints every card
            if !changed.isEmpty, var snap = dataSource?.snapshot() {
                snap.reconfigureItems(changed.filter { snap.indexOfItem($0) != nil })
                dataSource?.apply(snap, animatingDifferences: false)
            }
        }

        private func applySnapshot() {
            byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            snap.appendSections([0])   // TODO(stage 3) — Recents: one section per time bucket
            snap.appendItems(nodes.map(\.id))
            dataSource?.apply(snap, animatingDifferences: false)
        }

        /// The fields the card draws (today's `NodeTileView ==`; font, size and selection are handled apart).
        private static func sameCard(_ l: Node, _ r: Node) -> Bool {
            l.title == r.title && l.summary == r.summary && l.tags == r.tags && l.items == r.items &&
            l.coverImageRelativePath == r.coverImageRelativePath && l.descriptionOnCard == r.descriptionOnCard &&
            l.updatedAt == r.updatedAt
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
                for cell in cv.visibleCells { cell.setNeedsLayout() }
                cv.layoutIfNeeded()
            }
            // C20 — the wash lands on the card now under a still pointer.
            if let p = pointerInWindow, let window = cv.window { pickHover(at: cv.convert(p, from: window)) }
        }

        // MARK: Click — the one path (1.4 adds ⌘ / ⇧-click and the Select button's mode here, on SelectionService)

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g is UITapGestureRecognizer, let cv = collectionView {
                pressStoppedScroll = cv.isDecelerating || cv.isDragging
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func clicked(_ g: UITapGestureRecognizer) {
            guard let cv = collectionView else { return }
            if pressStoppedScroll { pressStoppedScroll = false; return }   // C18 — the press stopped a flick
            click(at: g.location(in: cv), modifiers: g.modifierFlags)
        }

        /// Parity C15 / C29 — today's model: a click on a card opens it; while selection mode is on (View › Select
        /// Entries) it toggles the card in `SelectionService` instead. A click on a gap does nothing (yet: 1.4).
        /// `modifiers` is unused in 1.3; 1.4's ⌘ / ⇧-click read it here.
        func click(at p: CGPoint, modifiers: UIKeyModifierFlags = []) {
            guard let cv = collectionView, let ip = cv.indexPathForItem(at: p), let node = node(at: ip) else { return }
            if let selection, selection.isActive {
                selection.toggle(node.id)
            } else {
                open(node)
            }
        }

        private func open(_ node: Node) {
            Perf.mark("entry collection open")
            onOpen?(node)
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
            guard let cv = collectionView else { return }
            setHover(cv.indexPathForItem(at: p).flatMap { dataSource?.itemIdentifier(for: $0) })
        }

        private func setHover(_ id: String?) {
            guard id != hoveredID, let cv = collectionView else { return }
            let old = hoveredID
            hoveredID = id
            guard !PointerHover<RoundedRectangle>.forced else { return }
            for (x, on) in [(old, false), (id, true)] {
                if let x, let ip = indexPath(for: x), let cell = cv.cellForItem(at: ip) as? MacEntryCardCell {
                    cell.setHover(on, animated: true)
                }
            }
        }

        func scrollViewDidScroll(_ sv: UIScrollView) {
            // Content moving under a still pointer: the wash goes until the pointer moves (C19).
            if hoveredID != nil { setHover(nil) }
        }

        // MARK: Right-click (parity C21 / C22, §G-4)

        func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemsAt ips: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
            guard let ip = cv.indexPathForItem(at: point) ?? ips.first, let node = node(at: ip) else { return nil }   // a gap: no menu
            let id = node.id
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
                self?.entryMenu(nodeID: id)
            }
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

        /// Parity C23 — the card centred (Cards; the List in stage 2). Deferred a runloop by `onFocusRequest` already.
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
            (cell as? MacEntryCardCell)?.setOnScreen(true)
        }
        func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt ip: IndexPath) {
            (cell as? MacEntryCardCell)?.setOnScreen(false)
        }
    }
}

/// The collection view: reports width changes BEFORE its layout pass (the scale method needs to know first).
/// TODO(sweep 2c · 1.3 stage 2 / 1.4) — key commands (List ↑ / ↓ / Return; Cards' arrows, ⌘A, Esc) land here.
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
}

#endif
