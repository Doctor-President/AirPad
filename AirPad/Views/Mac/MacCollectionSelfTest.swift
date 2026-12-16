#if DEBUG && targetEnvironment(macCatalyst)
import UIKit
import SwiftUI

/// Sweep 2c · 1.3 — `-MacCollectionSelfTest` (Sample Library, `-MacWindowSize 1350x840`): Cards on the shared collection
/// view, headless. The collection view is up with one item per filtered entry and the header says the same count; every
/// visible cell holds a card laid out at its cell's size; a width change scales mid-change and settles to identity;
/// ⌘+ / ⌘− change the columns by exactly one; the right-click menu has the entry menu's items for a card and none for a
/// gap; a focus request centres the card; a click toggles the card while selection mode is on and opens it otherwise.
/// With `-MacCollectionViews old`: no MacEntryCollection in the window (today's grid). Not a speed or real-event test.
/// Stage 2 adds the List (`listCollectionView`: items, header, `listRow-<id>`, the panel fitted to the rows, the collection
/// column across its width threshold and the rows' rebuild count on a width change, sort, ↓ ×3 + ↩, the menu, a focus
/// request, a click in and out of selection mode) and Recents (`recentsCollection`: one section per non-empty bucket with
/// its eyebrow, `entryRow-<id>`, the panes fitted to the rows, hairlines, the menu, a click and Back), and stills of both,
/// light and dark (old: the same stills of today's views). Recents lists the user's entries only, so run it with a
/// seeded library (`-UITestLibraryFresh -UITestSeedPerfLibrary`); with none it reports Recents empty.
/// 1.3 fix-up: a duplicated id fed to Cards and Recents (kept once, no raise); the cards' play state (displayed and the
/// place showing → playing; prepared-not-shown or an entry open → paused); no card cell (visible or prepared) left scaled
/// after a settle; after a scroll every mounted card picture is its cell's entry; VoiceOver's activate opens a card and a
/// row; the List header is the section's header (the panel's lift has room above it); `macListPanel` / `macListHeader`
/// are SwiftUI accessibility elements; an edit shows in its row at once; with an entry open ↩ opens nothing.
@MainActor
enum MacCollectionSelfTest {
    static func run(store: CorpusStore, router: AppRouter, selection: SelectionService) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func result() -> String {
            let n = rows.filter { !$0.hasPrefix("INFO") }.count
            return "[MacCollectionSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(n - fails)/\(n)\n" + rows.joined(separator: "\n")
        }
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

        // The Sample Library (the shared scratch's own library has ~1 entry); with a seeded test library and no sample
        // (`-UITestLibraryFresh -UITestSeedPerfLibrary`: the sample only seeds into an empty library) the Library itself.
        // A seeded library takes a while to write and load (the perf library's photos: > 30 s): wait for it first.
        for _ in 0..<240 where store.nodes.count < 10 { await settle(0.5) }
        await settle(1.0)
        let onSample = !store.sampleNodeIDs.isEmpty
        let scope: CanvasScope = onSample ? .nodeIDs(store.sampleNodeIDs) : .corpus
        let home: AppRouter.EntryMode = onSample ? .sampleCanvas : .canvas
        router.entryMode = home; await settle(1.0)
        router.perform(.viewCards)   // View › Cards
        await settle(3.0)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return "[MacCollectionSelfTest] FAIL — no window" }
        func find(_ v: UIView) -> MacEntryUICollectionView? {
            if let c = v as? MacEntryUICollectionView, c.coordinator?.placeActive != false { return c }   // not a kept, hidden Recents
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        let cv = windows.lazy.compactMap { find($0) }.first
        let filtered = store.filteredNodes(in: scope)
        let engine = MacCardsSpike.string(MacCardsSpike.engineKey, "today")
        rows.append("INFO \(onSample ? "Sample Library" : "Library (no sample seeded)") · flag \(MacCollectionViews.useNew ? "new" : "old") · spike \(engine) · \(filtered.count) entries · view \(store.filterState(for: scope).viewMode.rawValue) · window \(Int(window.bounds.width))×\(Int(window.bounds.height))")
        /// The elements whose identifier is `id`, and whether each is a SwiftUI accessibility node (not a UIView: the tree
        /// the hosting views hand the Mac's AX bridge, not a view found by walking subviews).
        /// The view an element lives in (itself, or up its accessibility containers), and whether that view is shown: not
        /// hidden itself or by an ancestor (a reused / discarded cell is kept hidden in the collection view; the Mac's AX
        /// bridge leaves hidden views out, the in-process walk doesn't).
        func hostView(_ e: NSObject) -> UIView? {
            var o: Any? = e
            for _ in 0..<30 {
                if let v = o as? UIView { return v }
                o = (o as? NSObject)?.value(forKey: "accessibilityContainer")
            }
            return nil
        }
        func isShown(_ e: NSObject) -> Bool {
            guard var v = hostView(e), v.window != nil else { return false }
            while true {
                if v.isHidden || v.alpha < 0.01 { return false }
                guard let s = v.superview else { return true }
                v = s
            }
        }
        func axNodes(_ id: String, all: Bool = false) -> [NSObject] {
            var seen = Set<ObjectIdentifier>()   // the walk can reach one element by more than one path
            return MacFixupSelfTest.elements(in: window) { _, i in i == id }.filter { seen.insert(ObjectIdentifier($0)).inserted && (all || isShown($0)) }
        }
        /// `e` is reachable from `root` through the accessibility API / subviews.
        func underView(_ e: NSObject, _ root: NSObject) -> Bool {
            var found = false
            func walk(_ o: NSObject, _ d: Int) {
                guard !found, d < 40 else { return }
                if o === e { found = true; return }
                if let v = o as? UIView { v.subviews.forEach { walk($0, d + 1) } }
                let n = o.accessibilityElementCount()
                if n != NSNotFound, n > 0 { for i in 0..<n { if let x = o.accessibilityElement(at: i) as? NSObject { walk(x, d + 1) } } }
                (o.accessibilityElements as? [NSObject])?.forEach { walk($0, d + 1) }
            }
            walk(root, 0)
            return found
        }
        func describe(_ els: [NSObject]) -> String {
            els.prefix(4).map { e in let f = e.accessibilityFrame; return "\(type(of: e)) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))" }
                .joined(separator: "; ") + (els.count > 4 ? " … (\(els.count))" : "")
        }
        func axIDs(_ prefix: String) -> [String] {
            MacFixupSelfTest.elements(in: window) { _, id in id?.hasPrefix(prefix) == true }
                .compactMap { ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ($0.value(forKey: "accessibilityIdentifier") as? String) }
        }

        func findCV(_ id: String) -> MacEntryUICollectionView? {
            func walk(_ v: UIView) -> MacEntryUICollectionView? {
                if let c = v as? MacEntryUICollectionView, c.accessibilityIdentifier == id, c.window != nil { return c }
                for s in v.subviews { if let c = walk(s) { return c } }
                return nil
            }
            return windows.lazy.compactMap { walk($0) }.first
        }
        func stills(_ name: String) async {
            AppearanceApplier.apply(.light); await settle(1.2); RunningOnMac.snapshot("\(name)-light")
            AppearanceApplier.apply(.dark); await settle(1.2); RunningOnMac.snapshot("\(name)-dark")
            AppearanceApplier.apply(AppearanceOverride.current().uiStyle); await settle(0.8)
        }
        // Recents' expected buckets, computed here from the store (today's rule: Today / Previous 7 Days / Previous 30
        // Days / month [year], by last edit, newest first, empty ones left out).
        func expectedBuckets() -> [(label: String, count: Int)] {
            let cal = Calendar.current, now = Date(), start = cal.startOfDay(for: now)
            let d7 = cal.date(byAdding: .day, value: -7, to: start)!, d30 = cal.date(byAdding: .day, value: -30, to: start)!
            let mf = DateFormatter(); mf.dateFormat = "LLLL"
            let myf = DateFormatter(); myf.dateFormat = "LLLL yyyy"
            var out: [(label: String, count: Int)] = []
            for n in store.userNodes.sorted(by: { $0.updatedAt > $1.updatedAt }) {
                let d = n.updatedAt
                let label = d >= start ? "Today" : d >= d7 ? "Previous 7 Days" : d >= d30 ? "Previous 30 Days"
                    : (cal.component(.year, from: d) == cal.component(.year, from: now) ? mf.string(from: d) : myf.string(from: d))
                if out.last?.label == label { out[out.count - 1].count += 1 } else { out.append((label, 1)) }
            }
            return out
        }

        guard MacCollectionViews.useNew, engine != "A", engine != "B" else {
            RunningOnMac.snapshot("collection-old")
            row("old: no MacEntryCollection in the window", cv == nil)
            row("old: today's grid shows cards (cardTile-<id>)", !axIDs("cardTile-").isEmpty, "\(Set(axIDs("cardTile-")).count) tiles")
            router.perform(.viewList); await settle(2.5)
            row("old List: no collection view (listCollectionView)", findCV("listCollectionView") == nil && windows.lazy.compactMap { find($0) }.first == nil)
            row("old List: today's rows (listRow-<id>) and panel", !axIDs("listRow-").isEmpty && !axIDs("macListPanel").isEmpty,
                "\(Set(axIDs("listRow-")).count) rows")
            await stills("collection-list-old")
            router.entryMode = .recents; await settle(2.5)
            row("old Recents: no collection view (recentsCollection)", findCV("recentsCollection") == nil)
            let users = store.userNodes.count
            row("old Recents: today's rows (entryRow-<id>)", users == 0 || !axIDs("entryRow-").isEmpty, "\(Set(axIDs("entryRow-")).count) rows of \(users) entries")
            let tagNames = Set(store.tags.map(\.name))
            let top = store.userNodes.sorted { $0.updatedAt > $1.updatedAt }.prefix(11)
            rows.append("INFO Recents newest 11 with a coloured tag dot: \(top.filter { $0.tags.first.map(tagNames.contains) == true }.count) (store tags \(tagNames.count))")
            await stills("collection-recents-old")
            router.entryMode = home; await settle(1.0)
            return result()
        }
        guard let cv, let coord = cv.coordinator else { row("the collection view is in the window", false); return result() }
        RunningOnMac.snapshot("collection-cards")

        // Items, identifiers, header.
        let n = cv.numberOfItems(inSection: 0)
        row("one item per filtered entry", n == filtered.count && n > 0, "\(n) items, \(filtered.count) entries")
        row("collection view: id cardsCollection, UIKit selection off", cv.accessibilityIdentifier == "cardsCollection" && !cv.allowsSelection)
        let header = "\(n) \(n == 1 ? "entry" : "entries")"
        row("header count matches", !MacFixupSelfTest.elements(in: window) { l, _ in l == header }.isEmpty, "\"\(header)\"")

        // Cells: a card laid out at the cell's size; each visible card findable as cardTile-<id>.
        func cards() -> [(cell: CGSize, card: CGSize, identity: Bool, id: String)] {
            cv.visibleCells.compactMap { c in
                guard let c = c as? MacEntryCardCell, let v = c.cardView, let id = c.node?.id else { return nil }
                return (c.bounds.size, v.bounds.size, v.transform.isIdentity, id)
            }
        }
        let c0 = cards()
        row("visible cells hold a card at the cell's size", c0.count >= 4 && c0.count == cv.visibleCells.count
            && c0.allSatisfy { $0.identity && abs($0.cell.width - $0.card.width) < 0.5 && abs($0.cell.height - $0.card.height) < 0.5 },
            "\(c0.count) of \(cv.visibleCells.count) cells · first \(c0.first.map { "\($0.cell) / \($0.card)" } ?? "-")")
        let tiles = Set(axIDs("cardTile-"))
        let missing = c0.filter { !tiles.contains("cardTile-\($0.id)") }.count
        row("each visible card is cardTile-<id>", missing == 0, "\(c0.count - missing) of \(c0.count)")

        // 1.3 speed fix-up — every visible card shows its exact face (one cached picture), and a face = today's card: the
        // same card's live SwiftUI (the cell's own content, hosted over the face for the shot), drawn on screen, light and dark.
        let exactFaces = cv.visibleCells.compactMap { $0 as? MacEntryCardCell }.filter(\.showsExactFace).count
        row("1.3 speed: every visible card shows its exact face", exactFaces == cv.visibleCells.count && exactFaces > 0,
            "\(exactFaces) of \(cv.visibleCells.count) · \(MacCardFaces.shared.summary)")
        func liveShot(_ cell: MacEntryCardCell) async -> CGImage? {
            guard let card = cell.cardView, let node = cell.node, let ctx = coord.faceContext else { return nil }
            let size = card.bounds.size
            let v = UIHostingConfiguration {
                MacCardFaceContent(node: node, size: size).environment(ctx.store).environment(ctx.router)
                    .environment(ctx.selection).environment(\.appBodyFont, ctx.font).environment(\.blobFieldPaused, true)
            }.margins(.all, 0).makeContentView()
            v.isUserInteractionEnabled = false
            v.frame = card.bounds
            card.insertSubview(v, at: 2)
            await settle(0.8)
            let img = MacHoverAliveProbe.shot(card)
            v.removeFromSuperview()
            return img
        }
        let ap0 = AppearanceOverride.current().uiStyle
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            AppearanceApplier.apply(style); await settle(1.6)
            RunningOnMac.snapshot("collection-cards-\(name)")
            let vis = cv.visibleCells.compactMap { $0 as? MacEntryCardCell }.filter { cv.bounds.contains($0.frame) }
                .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            var pick = Array(vis.filter { $0.node?.coverImageRelativePath == nil }.prefix(3))
            if let photo = vis.first(where: { $0.node?.coverImageRelativePath != nil }) { pick.append(photo) }
            var worst = 0.0, worstMax = 0, sum = 0.0, nShots = 0, allExact = true
            for cell in pick {
                allExact = allExact && cell.showsExactFace
                guard let face = cell.cardView.flatMap(MacHoverAliveProbe.shot), let live = await liveShot(cell) else { continue }
                let d = MacHoverAliveProbe.diff(face, live)
                sum += d.mean; nShots += 1; worst = max(worst, d.mean); worstMax = max(worstMax, d.max)
            }
            row("1.3 speed: a card's face = its live SwiftUI card on screen, \(name) (mean ≤ 1.0 of 255 each)",
                nShots == pick.count && nShots >= 1 && worst <= 1.0 && allExact,
                String(format: "%d cards (%d with a photo), mean %.3f, worst %.3f, max %d", nShots,
                       pick.filter { $0.node?.coverImageRelativePath != nil }.count, nShots > 0 ? sum / Double(nShots) : -1, worst, worstMax))
        }
        AppearanceApplier.apply(ap0); await settle(1.2)

        // 1.3 fix-up 1 — a duplicated id: kept once (the first), no raise, a count of what was dropped.
        let feed0 = coord.nodes
        if let first = feed0.first {
            coord.debugFeed(feed0 + [first] + feed0.prefix(3), buckets: [])
            let dupN = cv.numberOfItems(inSection: 0)
            row("a duplicated id: kept once, the view survives", dupN == feed0.count && coord.lastDuplicatesDropped == 4,
                "\(dupN) items for \(feed0.count + 4) fed, \(coord.lastDuplicatesDropped) dropped")
            coord.debugFeed(feed0, buckets: [])
        }

        // 1.3 fix-up 7 — the play state: displayed + place showing → playing; prepared-not-shown → paused.
        func cardCells() -> [MacEntryCardCell] { cv.subviews.compactMap { $0 as? MacEntryCardCell } }
        let scene = window.windowScene?.activationState == .foregroundActive
        let shown = Set(cv.visibleCells.map(ObjectIdentifier.init))
        let prepared = cardCells().filter { !shown.contains(ObjectIdentifier($0)) && $0.node != nil }
        let visCards = cv.visibleCells.compactMap { $0 as? MacEntryCardCell }
        rows.append("INFO play: scene \(scene ? "active" : "not active") · place \(coord.placeShowing ? "showing" : "hidden") · \(visCards.count) displayed, \(prepared.count) prepared-not-shown (\(prepared.filter(\.onScreen).count) marked on screen)")
        row("C12: the place is showing (no entry open, scene active, in a window) iff it should", coord.placeShowing == (scene && !store.isInDetailView))
        row("C12: displayed cards play while the place shows; prepared-not-shown cards are paused",
            visCards.allSatisfy { $0.play.paused == !coord.placeShowing } && prepared.allSatisfy { $0.play.paused && !$0.onScreen },
            "\(visCards.filter { !$0.play.paused }.count) of \(visCards.count) playing, \(prepared.filter(\.play.paused).count) of \(prepared.count) prepared paused")

        // A width change: the sidebar toggled; caught on the first pass at the new width.
        let layout = MacLayout.shared
        let side0 = layout.sidebarVisible, w0 = cv.bounds.width
        layout.sidebarVisible.toggle()
        for _ in 0..<150 where cv.bounds.width == w0 { try? await Task.sleep(nanoseconds: 10_000_000) }
        let mid = cards()
        rows.append(String(format: "INFO width %.0f → %.0f; mid-change %d of %d scaled, scaling %@", w0, cv.bounds.width,
                           mid.filter { !$0.identity }.count, mid.count, coord.scaling ? "on" : "off"))
        row("mid-change: the cards are scaled, not re-laid out", coord.scaling && mid.contains { !$0.identity })
        await settle(0.8)
        let after = cards()
        row("settled: identity, card = cell", !coord.scaling && !after.isEmpty
            && after.allSatisfy { $0.identity && abs($0.cell.width - $0.card.width) < 0.5 },
            after.first.map { "\($0.cell) / \($0.card)" } ?? "-")
        // 1.3 fix-up 8 — every card cell the view holds (prepared-not-shown too) is unscaled after the settle.
        let held = cardCells().filter { $0.cardView != nil }
        let scaled = held.filter { !($0.cardView?.transform.isIdentity ?? true) }.count
        row("settled: no card cell in the view (visible or prepared) stays scaled", scaled == 0 && !held.isEmpty,
            "\(scaled) of \(held.count) cells scaled")
        layout.sidebarVisible = side0
        await settle(1.0)

        // ⌘+ / ⌘− through the router (the View menu's path): one column fewer / more per press.
        let widthKey = NodeGridView.macCardWidthKey
        let stored = NodeGridView.macCardWidthStore.object(forKey: widthKey)
        NodeGridView.macCardWidthStore.set(NodeGridView.macCardWidthDefault, forKey: widthKey)
        await settle(1.0)
        let cols0 = coord.columns
        router.perform(.zoomIn); await settle(1.0)
        let cols1 = coord.columns
        router.perform(.zoomOut); await settle(1.0)
        let cols2 = coord.columns
        router.perform(.zoomOut); await settle(1.0)
        let cols3 = coord.columns
        router.perform(.zoomFit); await settle(1.0)
        let cols4 = coord.columns
        row("⌘+ removes exactly one column", cols1 == cols0 - 1, "\(cols0) → \(cols1)")
        row("⌘− adds exactly one column (twice)", cols2 == cols1 + 1 && cols3 == cols2 + 1, "\(cols1) → \(cols2) → \(cols3)")
        row("⌘0 back to the default width", cols4 == cols0, "\(cols4)")
        if let stored { NodeGridView.macCardWidthStore.set(stored, forKey: widthKey) } else { NodeGridView.macCardWidthStore.removeObject(forKey: widthKey) }
        await settle(1.0)
        let after2 = cards()
        row("after the zoom steps: cards settled at the cell's size", !after2.isEmpty && after2.allSatisfy { $0.identity && abs($0.cell.width - $0.card.width) < 0.5 })

        // 1.3 fix-up 5 (C11) — scroll a few pages (cells reused), then every mounted card picture is its cell's entry.
        for k in 1...6 {
            cv.setContentOffset(CGPoint(x: 0, y: min(CGFloat(k) * cv.bounds.height * 0.9, max(0, cv.contentSize.height - cv.bounds.height))), animated: false)
            cv.layoutIfNeeded(); await settle(0.25)
        }
        await settle(0.8)
        let cellIDs = Set(cardCells().compactMap(\.node?.id))
        let mountedIDs = MacCardCoverage.mountedIDs
        let stray = mountedIDs.subtracting(cellIDs)
        row("C11: after a scroll every mounted card picture belongs to its cell's entry", stray.isEmpty,
            "\(MacCardCoverage.mounted) pictures mounted, \(stray.count) not of a cell's entry, \(cellIDs.count) cells")

        // The right-click menu: a card → the entry menu; a gap → none.
        cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false)
        cv.layoutIfNeeded()
        let ip0 = IndexPath(item: 0, section: 0)
        if let f0 = cv.layoutAttributesForItem(at: ip0)?.frame, let node0 = coord.node(at: ip0) {
            let config = coord.collectionView(cv, contextMenuConfigurationForItemsAt: [ip0], point: CGPoint(x: f0.midX, y: f0.midY))
            func titles(_ m: UIMenu) -> [String] {
                m.children.flatMap { e -> [String] in
                    if let sub = e as? UIMenu { return titles(sub) }
                    return [(e as? UIAction)?.title ?? "?"]
                }
            }
            let got = titles(coord.entryMenu(nodeID: node0.id))
            let want = ["Open"] + (PrivateEntries.shared.available ? [node0.isPrivate ? "Make Not Private" : "Make Private"] : []) + ["Export…", "Delete…"]
            row("right-click on a card: the entry menu", config != nil && (config?.identifier as? String) == node0.id && got == want,
                got.joined(separator: " · "))
            let gap = coord.columns > 1 ? CGPoint(x: f0.maxX + 5, y: f0.midY) : CGPoint(x: f0.midX, y: f0.maxY + 5)
            let gapConfig = coord.collectionView(cv, contextMenuConfigurationForItemsAt: [], point: gap)
            row("right-click on a gap: no menu", cv.indexPathForItem(at: gap) == nil && gapConfig == nil)
        } else {
            row("right-click: first card laid out", false)
        }

        // A focus request: the card centred (as far as the content allows) and glowing.
        if n > 8 {
            let ip = IndexPath(item: n * 2 / 3, section: 0)
            if let node = coord.node(at: ip) {
                router.requestFocus(node.id)
                await settle(1.6)
                let f = cv.layoutAttributesForItem(at: ip)?.frame ?? .zero
                let inset = cv.adjustedContentInset, h = cv.bounds.height
                let want = min(max(f.midY - h / 2, -inset.top), max(-inset.top, cv.contentSize.height + inset.bottom - h))
                row("focus request: the card scrolled to the centre", abs(cv.contentOffset.y - want) < 2,
                    String(format: "offset %.0f, want %.0f (item %d)", cv.contentOffset.y, want, ip.item))
                row("focus request: the glow is on that card", router.focusedHighlightNodeID == node.id)
                RunningOnMac.snapshot("collection-cards-focus")
                router.clearFocusHighlight()
            }
        } else {
            rows.append("INFO focus request: too few entries to scroll (\(n))")
        }

        // The click path: selection mode toggles SelectionService; otherwise a click opens.
        cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false)
        cv.layoutIfNeeded()
        if let f0 = cv.layoutAttributesForItem(at: ip0)?.frame, let node0 = coord.node(at: ip0) {
            let p = CGPoint(x: f0.midX, y: f0.midY)
            let kbOut0 = cv.allowsKeyboardScrolling
            selection.enter(scope: scope)
            await settle(0.4)
            let kbIn = cv.allowsKeyboardScrolling
            coord.click(at: p)
            let on = selection.isSelected(node0.id)
            await settle(0.4)
            RunningOnMac.snapshot("collection-cards-selected")
            coord.click(at: p)
            let off = !selection.isSelected(node0.id)
            row("selection mode: a click toggles the card in SelectionService (on, off)", on && off && !store.isInDetailView)
            selection.exit()
            await settle(0.4)
            // 1.4 row 11 — in the mode the scroll view's own arrow scrolling is off (plain ↑ / ↓ reach the cursor's key
            // commands); outside it Cards scroll with the arrows as before. (The real-key proof is the lead's rerun.)
            row("1.4 row 11: Cards — arrow-key scrolling off in the mode, on outside it", kbOut0 && !kbIn && cv.allowsKeyboardScrolling,
                "outside \(kbOut0) · in the mode \(kbIn) · after \(cv.allowsKeyboardScrolling)")
            coord.click(at: p)
            await settle(1.5)
            row("a click opens the entry", store.isInDetailView)
            row("C12: an entry open pauses every card cell", !coord.placeShowing && cardCells().allSatisfy(\.play.paused),
                "\(cardCells().filter { !$0.play.paused }.count) of \(cardCells().count) playing")
            router.requestDismissDetail()
            await settle(1.2)
            row("back on the cards", !store.isInDetailView && cv.window != nil)
            row("C12: back on the cards, the displayed cards play again", coord.placeShowing == scene
                && cv.visibleCells.compactMap { $0 as? MacEntryCardCell }.allSatisfy { $0.play.paused == !scene })
            // 1.3 fix-up 10 — VoiceOver's activate (and its "Open" action) on a card opens it.
            if let el = axNodes("cardTile-\(node0.id)").first {
                let named = (el.accessibilityCustomActions ?? []).map(\.name)
                let ok = el.accessibilityActivate()
                await settle(1.5)
                row("VoiceOver: a card's activate opens it (and it has an Open action)", ok && store.isInDetailView
                    && router.openEntryID == node0.id && named.contains("Open"), "actions \(named)")
                router.requestDismissDetail()
                await settle(1.2)
            } else {
                row("VoiceOver: the card's element found", false)
            }
        }

        // 1.3 speed fix-up — after the zooms and scrolls: every face kept is a whole one (its picture / photo in it), and
        // every visible card shows its exact face again.
        for _ in 0..<40 where MacCardFaces.shared.pending > 0 { await settle(0.25) }
        let visNow = cv.visibleCells.compactMap { $0 as? MacEntryCardCell }
        row("1.3 speed: no face kept without its picture or photo; the visible cards on their exact faces",
            MacCardFaces.shared.gaveUp == 0 && !visNow.isEmpty && visNow.allSatisfy(\.showsExactFace),
            "\(visNow.filter(\.showsExactFace).count) of \(visNow.count) exact · \(MacCardFaces.shared.summary)")

        // MARK: List (stage 2)
        func listRows() async {
            router.perform(.viewList)   // View › List
            await settle(3.0)
            guard let lcv = findCV("listCollectionView"), let lc = lcv.coordinator else { row("List: the collection view is in the window", false); return }
            let ln = lcv.numberOfItems(inSection: 0)
            row("List: one item per filtered entry, one section, UIKit selection off", ln == filtered.count && lcv.numberOfSections == 1 && !lcv.allowsSelection,
                "\(ln) items, \(filtered.count) entries")
            let lheader = "\(ln) \(ln == 1 ? "entry" : "entries") ·"
            row("List: header count matches (macListHeader)", !MacFixupSelfTest.elements(in: window) { l, _ in l == lheader }.isEmpty && !axIDs("macListHeader").isEmpty,
                "\"\(lheader)\"")
            func listCells() -> [MacEntryListCell] { lcv.visibleCells.compactMap { $0 as? MacEntryListCell }.sorted { $0.frame.minY < $1.frame.minY } }
            let rowsOn = Set(axIDs("listRow-"))
            let lcells = listCells()
            let unnamed = lcells.filter { !rowsOn.contains("listRow-\($0.node?.id ?? "-")") }.count
            row("List: every visible row is listRow-<id>", !lcells.isEmpty && unnamed == 0, "\(lcells.count - unnamed) of \(lcells.count)")
            let ip0 = IndexPath(item: 0, section: 0)
            if let f0 = lcv.layoutAttributesForItem(at: ip0)?.frame, let fl = lcv.layoutAttributesForItem(at: IndexPath(item: ln - 1, section: 0))?.frame,
               let panel = lcv.collectionViewLayout.layoutAttributesForDecorationView(ofKind: MacListPanelView.kind, at: ip0)?.frame {
                rows.append(String(format: "INFO List geometry: width %.0f · row %.1f pt · first row x %.0f y %.0f w %.0f · panel x %.0f y %.0f w %.0f h %.0f · content %.0f",
                                   lcv.bounds.width, f0.height, f0.minX, f0.minY, f0.width, panel.minX, panel.minY, panel.width, panel.height, lcv.contentSize.height))
                row("List: one panel (16 pt sides, 6 pt padding, 24 pt under it) fitted to the rows",
                    abs(panel.minX - 16) < 0.5 && abs(panel.minY - (f0.minY - 6)) < 0.5 && abs(panel.maxY - (fl.maxY + 6)) < 0.5
                    && abs(lcv.contentSize.height - (panel.maxY + 24)) < 0.5 && abs(panel.width - (lcv.bounds.width - 32)) < 0.5)
            }
            // 1.3 fix-up 2 — the header is the section's header: above the panel, scrolling with the rows, and the panel's
            // light lift (radius 26, y 11 → ~15 pt above the panel) has that room inside the content. From the top (a focus
            // request made on Cards is answered again when the List appears).
            lcv.setContentOffset(.zero, animated: false); lcv.layoutIfNeeded()
            await settle(0.4)
            let hk = MacListHeaderView.kind
            let headAttr = lcv.collectionViewLayout.layoutAttributesForSupplementaryView(ofKind: hk, at: ip0)?.frame
            let headView = lcv.supplementaryView(forElementKind: hk, at: ip0)
            if let hf = headAttr, let f0 = lcv.layoutAttributesForItem(at: ip0)?.frame,
               let panel = lcv.collectionViewLayout.layoutAttributesForDecorationView(ofKind: MacListPanelView.kind, at: ip0)?.frame {
                rows.append(String(format: "INFO List header x %.0f y %.0f w %.0f h %.1f · panel y %.1f · first row y %.1f", hf.minX, hf.minY, hf.width, hf.height, panel.minY, f0.minY))
                row("List: the header is the section's header, over the panel, with ≥ 15 pt for the lift above the panel",
                    headView?.isDescendant(of: lcv) == true && abs(hf.minY) < 0.5 && abs(hf.maxY - f0.minY) < 0.5 && panel.minY >= 15
                    && abs(hf.minX - 16) < 0.5 && abs(hf.width - (lcv.bounds.width - 32)) < 0.5)
            } else {
                row("List: the header is the section's header", false)
            }
            // 1.3 fix-up 3 — macListPanel and macListHeader are SwiftUI accessibility elements (the tree the hosting views
            // hand the AX bridge), the header's inside the header view's frame.
            let panelEls = axNodes("macListPanel"), headerEls = axNodes("macListHeader")
            let headScreen = headView.map { UIAccessibility.convertToScreenCoordinates($0.bounds, in: $0) } ?? .null
            row("List: macListPanel is an accessibility element (not a view), around the collection view",
                panelEls.count == 1 && !(panelEls[0] is UIView)
                && panelEls[0].accessibilityFrame.insetBy(dx: -1, dy: -1).contains(UIAccessibility.convertToScreenCoordinates(lcv.bounds, in: lcv)),
                describe(panelEls) + " · cv " + String(describing: UIAccessibility.convertToScreenCoordinates(lcv.bounds, in: lcv)))
            // (The id is on the header's row, so SwiftUI hands it to both its elements: the count and the sort menu.)
            row("List: macListHeader is an accessibility element inside the header view", !headerEls.isEmpty
                && headerEls.allSatisfy { !($0 is UIView) && headScreen.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) }, describe(headerEls) + " · header view " + String(describing: headScreen))
            // The stills from the top (a focus request made on Cards is answered again when the List appears, as today's).
            lcv.setContentOffset(.zero, animated: false); lcv.layoutIfNeeded()
            await stills("collection-list")

            // The collection column across its threshold (window resized), and what a width change rebuilds.
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let scene = scenes.first, let r = scene.sizeRestrictions {
                let keep = (r.minimumSize, r.maximumSize, window.bounds.size)
                func resize(_ w: CGFloat) async {
                    let size = CGSize(width: w, height: keep.2.height)
                    r.minimumSize = size; r.maximumSize = size
                    var origin = scene.effectiveGeometry.systemFrame.origin
                    origin.x = max(0, min(origin.x, scene.screen.bounds.width - w))
                    scene.requestGeometryUpdate(.Mac(systemFrame: CGRect(origin: origin, size: size)))
                    await settle(1.6)
                }
                let w0 = lcv.bounds.width, col0 = lc.listCollectionColumn
                // The column's own id is merged into the row Button's label (MacFixupSelfTest B6): count the filed rows on
                // screen whose label names their collection.
                var namedMiss: [String] = []
                func namedRows() -> (named: Int, filed: Int) {
                    var named = 0, filed = 0
                    namedMiss = []
                    for cell in listCells() {
                        guard let node = cell.node,
                              let c = store.collections.first(where: { !$0.isSystem && node.collectionIDs.contains($0.id) }) else { continue }
                        filed += 1
                        let els = axNodes("listRow-\(node.id)", all: true)
                        let label = els.first(where: isShown)?.accessibilityLabel ?? ""
                        // The label ends "…, <collection>, <age>" only while the column shows (a title or summary can
                        // hold the collection's name too).
                        if label.hasSuffix("\(c.name), \(MacListRow.age(node.updatedAt))") {
                            named += 1
                            let inCell = els.map { e in cell.rowView.map { underView(e, $0) } ?? false }
                            namedMiss.append("\(els.count) els, column \(cell.showCollection), row \(Int(cell.frame.minY)), ends \(label.suffix(24)); labels "
                                + els.enumerated().map { "\(inCell[$0.offset] ? "cell" : "other") \(isShown($0.element) ? "shown" : "hidden") host \(hostView($0.element).map { "\(type(of: $0))" } ?? "-") …\(($0.element.accessibilityLabel ?? "").suffix(16))" }.joined(separator: " / "))
                        }
                    }
                    return (named, filed)
                }
                let colIDs0 = namedRows()
                // A small change that stays on the same side of the threshold: rows lay out again, nothing is rebuilt.
                MacEntryListCell.renders = 0; MacEntryListCell.bodies = 0
                let small: CGFloat = col0 ? 24 : -24
                await resize(keep.2.width + small)
                rows.append(String(format: "INFO List width %.0f → %.0f (same side): %d hosting configurations set, %d row bodies, %d rows on screen",
                                   w0, lcv.bounds.width, MacEntryListCell.renders, MacEntryListCell.bodies, listCells().count))
                row("List: a width change on one side of the threshold rebuilds no row", MacEntryListCell.renders == 0 && lcv.bounds.width != w0,
                    "\(MacEntryListCell.renders) configurations, \(MacEntryListCell.bodies) bodies")
                let widthsOK = listCells().allSatisfy { abs(($0.rowView?.frame.width ?? 0) - $0.bounds.width) < 0.5 && abs($0.bounds.width - (lcv.bounds.width - 32)) < 0.5 }
                row("List: rows laid out at the new width", widthsOK)
                // Across the threshold: the column comes / goes; each row on screen configured once.
                let need = col0 ? (w0 - 32 - NodeListView.macCollectionColumnMinWidth) + 40 : (NodeListView.macCollectionColumnMinWidth + 32 - w0) + 40
                MacEntryListCell.renders = 0; MacEntryListCell.bodies = 0
                await resize(keep.2.width + (col0 ? -need : need))
                let on1 = listCells().count
                let colIDs1 = namedRows()
                rows.append(String(format: "INFO List width → %.0f (crossed): column %@ → %@, rows naming their collection %d/%d → %d/%d; %d configurations, %d row bodies, %d rows on screen",
                                   lcv.bounds.width, col0 ? "on" : "off", lc.listCollectionColumn ? "on" : "off", colIDs0.named, colIDs0.filed,
                                   colIDs1.named, colIDs1.filed, MacEntryListCell.renders, MacEntryListCell.bodies, on1))
                let (with, without) = col0 ? (colIDs0, colIDs1) : (colIDs1, colIDs0)
                row("List: the collection column only at ≥ 660 pt of content (L8)", lc.listCollectionColumn != col0
                    && lc.listCollectionColumn == (lcv.bounds.width - 32 >= NodeListView.macCollectionColumnMinWidth)
                    && with.filed > 0 && with.named == with.filed && without.named == 0, namedMiss.joined(separator: " | "))
                row("List: crossing it configures each row on screen at most once", MacEntryListCell.renders <= on1 + 2,
                    "\(MacEntryListCell.renders) configurations for \(on1) rows")
                // A row's element appears once among the SHOWN views; a reused / discarded cell keeps its last row, hidden
                // (the walk finds it; the AX bridge leaves hidden views out).
                var hiddenDup = 0, shownDup = 0
                for cell in listCells() {
                    guard let id = cell.node?.id else { continue }
                    let all = axNodes("listRow-\(id)", all: true)
                    let vis = all.filter(isShown)
                    if vis.count > 1 { shownDup += 1 }
                    if all.count > vis.count { hiddenDup += 1 }
                }
                rows.append("INFO List rows on screen with a copy of their element in a hidden (reused) cell: \(hiddenDup)")
                row("List: each row on screen has exactly one shown element", shownDup == 0, "\(shownDup) with more than one")
                let rowCells = lcv.subviews.compactMap { $0 as? MacEntryListCell }.filter { $0.node != nil }
                row("List: every row cell the view holds (prepared too) follows the column", rowCells.allSatisfy { $0.showCollection == lc.listCollectionColumn },
                    "\(rowCells.filter { $0.showCollection == lc.listCollectionColumn }.count) of \(rowCells.count)")
                RunningOnMac.snapshot("collection-list-\(lc.listCollectionColumn ? "column" : "nocolumn")")
                r.minimumSize = keep.0; r.maximumSize = keep.1
                await resize(keep.2.width)
                r.minimumSize = keep.0; r.maximumSize = keep.1
                await settle(0.6)
            }

            // Sort: View › Sort List By › Title puts the alphabetically-first entry first; back to Last Edited.
            router.perform(.sortTitle); await settle(1.5)
            // From the store now (the test library's entries can be enriched — retitled, re-dated — while the test runs).
            let az = store.filteredNodes(in: scope).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            let firstID = lc.node(at: ip0)?.id
            let ordered = zip(lc.nodes, lc.nodes.dropFirst()).allSatisfy { $0.title.localizedCaseInsensitiveCompare($1.title) != .orderedDescending }
            row("List: Sort › Title puts the alphabetically-first entry first (and orders the rest)", firstID != nil && firstID == az.first?.id && ordered
                && lc.nodes.count == az.count)
            router.perform(.sortEdited); await settle(1.5)
            let newest = store.filteredNodes(in: scope).sorted { $0.updatedAt > $1.updatedAt }
            row("List: Sort › Last Edited back to newest first", lc.node(at: ip0)?.id == newest.first?.id
                && zip(lc.nodes, lc.nodes.dropFirst()).allSatisfy { $0.updatedAt >= $1.updatedAt })

            // The menu: a row → the entry menu; the gutter beside the panel → none.
            lcv.setContentOffset(.zero, animated: false); lcv.layoutIfNeeded()
            if let f0 = lcv.layoutAttributesForItem(at: ip0)?.frame, let node0 = lc.node(at: ip0) {
                let config = lc.collectionView(lcv, contextMenuConfigurationForItemsAt: [ip0], point: CGPoint(x: f0.midX, y: f0.midY))
                let want = ["Open"] + (PrivateEntries.shared.available ? [node0.isPrivate ? "Make Not Private" : "Make Private"] : []) + ["Export…", "Delete…"]
                let got = menuTitles(lc.entryMenu(nodeID: node0.id))
                row("List: right-click on a row: the entry menu", (config?.identifier as? String) == node0.id && got == want, got.joined(separator: " · "))
                let gap = CGPoint(x: 6, y: f0.midY)
                row("List: right-click beside the rows: no menu", lcv.indexPathForItem(at: gap) == nil
                    && lc.collectionView(lcv, contextMenuConfigurationForItemsAt: [], point: gap) == nil)
            }

            // Keys: ↓ ×3 then ↩ through the collection view's own key commands opens the 3rd row.
            lcv.becomeFirstResponder()   // a click does this (the keys are offered only to the first responder)
            let keys = (lcv.keyCommands ?? []).compactMap(\.input)
            row("1.4 row 11 / L12: List — the scroll view's arrow-key scrolling off (↑ / ↓ are the cursor's)", !lcv.allowsKeyboardScrolling)
            row("List: ↓ / ↑ / ↩ are the collection view's key commands", lcv.canBecomeFirstResponder && lcv.isFirstResponder
                && keys.contains(UIKeyCommand.inputDownArrow) && keys.contains(UIKeyCommand.inputUpArrow) && keys.contains("\r"))
            if ln >= 3, let third = lc.node(at: IndexPath(item: 2, section: 0)) {
                lcv.listKeyDown(); lcv.listKeyDown(); lcv.listKeyDown()
                await settle(0.3)
                let cursorCell = lcv.cellForItem(at: IndexPath(item: 2, section: 0)) as? MacEntryListCell
                row("List: ↓ ×3 puts the cursor (ink 11 %) on the 3rd row", lc.keyIndex == 2 && cursorCell?.cursorOn == true
                    && listCells().filter(\.cursorOn).count == 1)
                RunningOnMac.snapshot("collection-list-cursor")
                lcv.listKeyReturn()
                await settle(1.5)
                row("List: ↩ opens the 3rd row", store.isInDetailView && router.openEntryID == third.id)
                // 1.3 fix-up 6 — with the entry open the List's keys are gone: no commands, ↩ opens nothing more.
                let depth = store.detailViewDepth
                let openKeys = (lcv.keyCommands ?? []).compactMap(\.input)
                lcv.listKeyDown(); lcv.listKeyReturn()
                await settle(1.2)
                row("List: with an entry open ↩ opens no second entry (keys off, not first responder)",
                    !openKeys.contains("\r") && !lcv.keysLive && !lcv.isFirstResponder && store.detailViewDepth == depth
                    && router.openEntryID == third.id && lc.keyIndex == 2,
                    "depth \(depth) → \(store.detailViewDepth), \(openKeys.count) commands")
                router.requestDismissDetail()
                await settle(1.2)
            }

            // A focus request: a far row centred; the List draws no glow (L15).
            if ln > 12 {
                let ip = IndexPath(item: ln * 2 / 3, section: 0)
                if let node = lc.node(at: ip) {
                    router.requestFocus(node.id)
                    await settle(1.6)
                    let f = lcv.layoutAttributesForItem(at: ip)?.frame ?? .zero
                    let inset = lcv.adjustedContentInset, h = lcv.bounds.height
                    let want = min(max(f.midY - h / 2, -inset.top), max(-inset.top, lcv.contentSize.height + inset.bottom - h))
                    row("List: focus request: the row scrolled to the centre", abs(lcv.contentOffset.y - want) < 2,
                        String(format: "offset %.0f, want %.0f (item %d)", lcv.contentOffset.y, want, ip.item))
                    RunningOnMac.snapshot("collection-list-focus")
                    router.clearFocusHighlight()
                }
            }

            // 1.3 fix-up 9 — an edit shows in its row at once (the row compares what it draws, not the id).
            lcv.setContentOffset(.zero, animated: false); lcv.layoutIfNeeded()
            let feedL = lc.nodes
            if let n0 = lc.node(at: ip0) {
                var edited = n0; edited.title = "Fixup edit \(Int.random(in: 1000...9999))"
                lc.debugFeed(feedL.map { $0.id == n0.id ? edited : $0 }, buckets: [])
                await settle(0.6)
                let label = axNodes("listRow-\(n0.id)").first?.accessibilityLabel ?? ""
                row("List: an edit shows in its row at once", label.contains(edited.title), "label starts \(label.prefix(18))…")
                lc.debugFeed(feedL, buckets: [])
                await settle(0.6)
                // 1.3 fix-up 10 — VoiceOver's activate on a row opens it (the row is a Button wired to the same path).
                if let el = axNodes("listRow-\(n0.id)").first {
                    let ok = el.accessibilityActivate()
                    await settle(1.5)
                    row("VoiceOver: a row's activate opens it", ok && store.isInDetailView && router.openEntryID == n0.id)
                    router.requestDismissDetail()
                    await settle(1.2)
                }
            }

            // Selection mode toggles (and the row wears the mark); otherwise a click opens.
            lcv.setContentOffset(.zero, animated: false); lcv.layoutIfNeeded()
            if let f0 = lcv.layoutAttributesForItem(at: ip0)?.frame, let node0 = lc.node(at: ip0) {
                let p = CGPoint(x: f0.midX, y: f0.midY)
                selection.enter(scope: scope); await settle(0.4)
                lc.click(at: p)
                let on = selection.isSelected(node0.id)
                await settle(0.5)
                RunningOnMac.snapshot("collection-list-selected")
                AppearanceApplier.apply(.dark); await settle(1.0); RunningOnMac.snapshot("collection-list-selected-dark")
                AppearanceApplier.apply(AppearanceOverride.current().uiStyle); await settle(0.6)
                lc.click(at: p)
                let off = !selection.isSelected(node0.id)
                row("List: selection mode: a click toggles the row (on, off), opens nothing", on && off && !store.isInDetailView)
                selection.exit(); await settle(0.4)
                lc.click(at: p); await settle(1.5)
                row("List: a click opens the entry", store.isInDetailView && router.openEntryID == node0.id)
                router.requestDismissDetail(); await settle(1.2)
                row("List: back on the list", !store.isInDetailView && lcv.window != nil)
            }
        }

        // MARK: Recents (stage 2)
        func recentsRows() async {
            router.entryMode = .recents
            await settle(3.0)
            let expected = expectedBuckets()
            let users = store.userNodes.count
            guard users > 0 else {
                rows.append("INFO Recents: the library has no user entries (sample only) — run with -UITestLibraryFresh -UITestSeedPerfLibrary")
                row("Recents: empty state \"Nothing yet\"", !MacFixupSelfTest.elements(in: window) { l, _ in l == "Nothing yet" }.isEmpty)
                router.entryMode = home; await settle(1.0)
                return
            }
            guard let rcv = findCV("recentsCollection"), let rc = rcv.coordinator else { row("Recents: the collection view is in the window", false); return }
            let sections = rcv.numberOfSections
            let total = (0..<sections).reduce(0) { $0 + rcv.numberOfItems(inSection: $1) }
            row("Recents: one item per user entry", total == users, "\(total) items, \(users) entries")
            row("Recents: one section per non-empty bucket", sections == expected.count && (0..<sections).allSatisfy { rcv.numberOfItems(inSection: $0) == expected[$0].count },
                "\(sections) sections, \(expected.count) buckets")
            row("Recents: eyebrows in order", rc.buckets.map(\.label) == expected.map(\.label), rc.buckets.prefix(4).map(\.label).joined(separator: " · "))
            let kind = UICollectionView.elementKindSectionHeader
            let shownHeaders = rcv.indexPathsForVisibleSupplementaryElements(ofKind: kind).sorted { $0.section < $1.section }
                .compactMap { (rcv.supplementaryView(forElementKind: kind, at: $0) as? MacRecentsHeaderView)?.label }
            row("Recents: the eyebrows on screen are their sections' labels", !shownHeaders.isEmpty
                && shownHeaders == Array(expected.map(\.label).prefix(shownHeaders.count)), shownHeaders.joined(separator: " · "))
            row("Recents: id recentsCollection, UIKit selection off", rcv.accessibilityIdentifier == "recentsCollection" && !rcv.allowsSelection)
            // 1.3 fix-up 1 — an id in two buckets (and twice in one): kept once, the first; the emptied bucket left out.
            let feedR = rc.nodes, bucketsR = rc.buckets
            if let b0 = bucketsR.first, let id0 = b0.ids.first, let n0 = feedR.first(where: { $0.id == id0 }) {
                rc.debugFeed(feedR + [n0], buckets: [MacEntryBucket(label: b0.label, ids: b0.ids + [id0])] + bucketsR.dropFirst()
                                + [MacEntryBucket(label: "Duplicate", ids: [id0])])
                let total2 = (0..<rcv.numberOfSections).reduce(0) { $0 + rcv.numberOfItems(inSection: $1) }
                row("Recents: a duplicated id: kept once, the view survives", total2 == users && rcv.numberOfSections == sections
                    && rc.lastDuplicatesDropped == 2, "\(total2) items, \(rcv.numberOfSections) sections, \(rc.lastDuplicatesDropped) dropped")
                rc.debugFeed(feedR, buckets: bucketsR)
                await settle(0.5)
            }
            let entryIDs = Set(axIDs("entryRow-"))
            let rcells = rcv.visibleCells.compactMap { $0 as? MacEntryRecentsCell }
            let unnamed = rcells.filter { !entryIDs.contains("entryRow-\($0.node?.id ?? "-")") }.count
            row("Recents: every visible row is entryRow-<id>", !rcells.isEmpty && unnamed == 0, "\(rcells.count - unnamed) of \(rcells.count)")
            // Geometry: eyebrow 10 pt over its pane, panes fitted to their rows, 20 pt sides, 24 pt between buckets.
            let layout = rcv.collectionViewLayout
            var geo: [String] = [], geoOK = true
            for s in 0..<min(sections, 3) {
                let n = rcv.numberOfItems(inSection: s)
                guard let h = layout.layoutAttributesForSupplementaryView(ofKind: kind, at: IndexPath(item: 0, section: s))?.frame,
                      let pane = layout.layoutAttributesForDecorationView(ofKind: MacRecentsPaneView.kind, at: IndexPath(item: 0, section: s))?.frame,
                      let f = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: s))?.frame,
                      let l = layout.layoutAttributesForItem(at: IndexPath(item: n - 1, section: s))?.frame else { geoOK = false; continue }
                geo.append(String(format: "s%d header x%.0f y%.1f w%.0f h%.1f · pane x%.0f y%.1f w%.0f h%.1f · row %.1f", s, h.minX, h.minY, h.width, h.height,
                                  pane.minX, pane.minY, pane.width, pane.height, f.height))
                geoOK = geoOK && abs(pane.minX - 20) < 0.5 && abs(pane.width - (rcv.bounds.width - 40)) < 0.5 && abs(h.minX - 20) < 0.5
                    && abs(h.maxY - pane.minY) < 0.5 && abs(pane.minY - f.minY) < 0.5 && abs(pane.maxY - l.maxY) < 0.5
                if s == 0 { geoOK = geoOK && abs(h.minY) < 0.5 }
                if s > 0, let prev = layout.layoutAttributesForDecorationView(ofKind: MacRecentsPaneView.kind, at: IndexPath(item: 0, section: s - 1))?.frame {
                    geo[geo.count - 1] += String(format: " · gap %.1f", h.minY - prev.maxY)
                    geoOK = geoOK && abs(h.minY - prev.maxY - 24) < 0.5
                }
            }
            rows.append("INFO Recents geometry: " + geo.joined(separator: " | "))
            row("Recents: eyebrow 10 pt over its pane; panes fitted to their rows; 20 pt sides; 24 pt between buckets", geoOK)
            let lastBottom = layout.layoutAttributesForDecorationView(ofKind: MacRecentsPaneView.kind, at: IndexPath(item: 0, section: sections - 1))?.frame.maxY ?? 0
            row("Recents: 120 pt under the last pane", abs(rcv.contentSize.height - lastBottom - 120) < 0.5,
                String(format: "content %.0f, last pane bottom %.0f", rcv.contentSize.height, lastBottom))
            let hairOK = rcells.allSatisfy { c in
                guard let ip = rcv.indexPath(for: c) else { return true }
                return c.hasHairline == (ip.item < rcv.numberOfItems(inSection: ip.section) - 1)
            }
            row("Recents: a hairline under every row but each bucket's last", hairOK && !rcells.isEmpty)
            let tagNames = Set(store.tags.map(\.name))
            let coloured = rcells.filter { $0.node?.tags.first.map(tagNames.contains) == true }.count
            rows.append("INFO Recents rows on screen with a coloured tag dot: \(coloured) of \(rcells.count) (store tags \(tagNames.count))")
            await stills("collection-recents")
            // The menu: a row → the entry menu; the gutter → none.
            let ip0 = IndexPath(item: 0, section: 0)
            if let f0 = layout.layoutAttributesForItem(at: ip0)?.frame, let node0 = rc.node(at: ip0) {
                let config = rc.collectionView(rcv, contextMenuConfigurationForItemsAt: [ip0], point: CGPoint(x: f0.midX, y: f0.midY))
                let want = ["Open"] + (PrivateEntries.shared.available ? [node0.isPrivate ? "Make Not Private" : "Make Private"] : []) + ["Export…", "Delete…"]
                let got = menuTitles(rc.entryMenu(nodeID: node0.id))
                row("Recents: right-click on a row: the entry menu", (config?.identifier as? String) == node0.id && got == want, got.joined(separator: " · "))
                let gap = CGPoint(x: 8, y: f0.midY)
                row("Recents: right-click beside the panes: no menu", rcv.indexPathForItem(at: gap) == nil
                    && rc.collectionView(rcv, contextMenuConfigurationForItemsAt: [], point: gap) == nil)
                // A click opens (no mode; Recents' selection is MacSelectionSelfTest's, 1.4); Back returns to Recents.
                rc.click(at: CGPoint(x: f0.midX, y: f0.midY))
                await settle(1.6)
                row("Recents: a click opens the entry", store.isInDetailView && router.openEntryID == node0.id)
                router.perform(.back)
                await settle(1.4)
                row("Recents: Back returns to Recents", !store.isInDetailView && router.entryMode == .recents && rcv.window != nil)
            }
            router.entryMode = home; await settle(1.0)
        }

        await listRows()
        await recentsRows()
        return result()
    }

    private static func menuTitles(_ m: UIMenu) -> [String] {
        m.children.flatMap { e -> [String] in
            if let sub = e as? UIMenu { return menuTitles(sub) }
            return [(e as? UIAction)?.title ?? "?"]
        }
    }
}

/// Library presence (2026-12-16) — `-MacCardPresenceSelfTest`: what's on the device is on screen. Opens Cards in the
/// journal and in every collection that holds a photo entry (on a seeded test library: `-UITestLibraryFresh
/// -UITestSeedPerfLibrary`), and at 0.5 s, 2 s and 10 s after each arrival counts what each visible photo card's picture
/// area holds: its photo, the cloud (the file is on its way) or NOTHING (the empty area T saw inside a collection, 12-16).
/// Two readings per card: the face's own record (`MacCardPhotoState`, set while it was drawn) and, as a control that
/// doesn't trust that record, the spread of the face's pixels across its photo area (a photo varies; the bare card ground
/// is flat). FAIL on any empty picture area at 2 s or later. `-PresenceFrom library` visits Library › Cards first (the
/// warm path T took); `-PresenceScopes <n>` limits the collections. Counts and synthetic ids only.
@MainActor
enum MacCardPresenceSelfTest {
    static func run(store: CorpusStore, router: AppRouter) async -> String {
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        for _ in 0..<240 where store.nodes.count < 10 { await settle(0.5) }
        await settle(1.0)
        var rows: [String] = [], fails = 0
        let photoIDs = Set(store.nodes.filter { $0.coverImageRelativePath != nil }.map(\.id))
        var scopes: [(String, String)] = []   // (label, collection id)
        for (i, c) in store.collections.filter({ !$0.isSystem }).enumerated()
        where store.filteredNodes(in: .collection(c.id)).contains(where: { photoIDs.contains($0.id) }) {
            scopes.append(("collection \(i)", c.id))
        }
        if let n = Int(UserDefaults.standard.string(forKey: "PresenceScopes") ?? "") { scopes = Array(scopes.prefix(n)) }
        // `-PresenceDense <n>`: one collection of n photo entries plus 4 entries whose photo is a cover only (no counted
        // attachment, 4032 × 3024 like a phone photo), first in the visit order — the shape of the collection T opened.
        if let n = Int(UserDefaults.standard.string(forKey: "PresenceDense") ?? "") {
            let existing = store.collections.first { $0.name == "Presence dense" }
            let c: NodeCollection
            if let existing { c = existing } else { c = await store.createCollection(name: "Presence dense") }
            if existing == nil {
                for node in store.nodes.filter({ photoIDs.contains($0.id) }).prefix(n) {
                    var m = node; m.collectionIDs.append(c.id); await store.updateNode(m)
                }
                let covers = Int(UserDefaults.standard.string(forKey: "PresenceCovers") ?? "") ?? 4
                for (k, node) in store.nodes.filter({ $0.coverImageRelativePath == nil && !$0.isMeta }).prefix(covers).enumerated() {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("presence-cover-\(k).jpg")
                    try? coverJPEG(seed: k).write(to: tmp)
                    await store.setCoverImageFromTempFile(sourceURL: tmp, fileExtension: "jpg", nodeID: node.id)
                    if var m = store.nodes.first(where: { $0.id == node.id }) {
                        m.collectionIDs.append(c.id)
                        if k % 2 == 0 { m.journalDate = m.createdAt }   // half of them are journal days too (the journal's Cards)
                        await store.updateNode(m)
                    }
                }
                await settle(1.0)
            }
            let dense = Set(store.filteredNodes(in: .collection(c.id)).filter { $0.coverImageRelativePath != nil }.map(\.id))
            rows.append("INFO dense collection: \(dense.count) photo entries (\(UserDefaults.standard.string(forKey: "PresenceCovers") ?? "4") with a 4032 × 3024 cover only)")
            scopes.insert(("dense", c.id), at: 0)
        }
        // The journal's Cards (after the dense setup: its cover-only entries are journal days too).
        if store.filteredNodes(in: .collection(NodeCollection.journalID)).contains(where: { $0.coverImageRelativePath != nil }) {
            scopes.insert(("journal", NodeCollection.journalID), at: min(1, scopes.count))
        }
        let from = UserDefaults.standard.string(forKey: "PresenceFrom") ?? "launch"
        rows.append("INFO entries \(store.nodes.count), photo entries \(photoIDs.count), scopes \(scopes.count), from \(from), hero theme \(HeroResolver.theme.rawValue), tile px \(DisplaySize.tile)")
        if from == "library" {
            router.entryMode = .canvas; await settle(0.3); router.perform(.viewCards); await settle(4.0)
            rows.append("INFO Library › Cards first: " + census().line)
        }
        let F = MacCardFaces.shared, D = DisplayImageCache.shared
        for (label, id) in scopes {
            let e0 = D.evictions, g0 = F.gaveUp, p0 = F.incomplete
            router.entryMode = .collectionCanvas(id: id); await settle(0.05)
            router.perform(.viewCards)
            var line = "\(label) (\(store.filteredNodes(in: .collection(id)).filter { $0.coverImageRelativePath != nil }.count) photo entries)"
            var t = 0.05
            for at in [0.5, 2.0, 10.0] {
                await settle(at - t); t = at
                let c = census()
                line += " · \(at)s " + c.line
                if at >= 2.0 && c.nothing > 0 { fails += 1; line += " ✗ empty: " + c.emptyIDs.joined(separator: ",") }
            }
            line += " · evicted \(D.evictions - e0), drawn partial \(F.incomplete - p0), kept partial \(F.gaveUp - g0)"
            rows.append((line.contains("✗") ? "FAIL " : "PASS ") + line)
        }
        rows.append("INFO image cache: decodes \(D.decodes), evictions \(D.evictions), held \(D.currentCost / 1_048_576) MB (limit \(DisplayImageCache.costLimit / 1_048_576) MB) · faces: made \(F.rendered), partial \(F.incomplete), kept partial \(F.gaveUp), arrivals \(F.arrivals) · render \(String(format: "%.1f", F.rendered > 0 ? F.renderMs / Double(F.rendered) : 0)) ms mean, \(String(format: "%.1f", F.renderMsMax)) max")
        let n = rows.filter { !$0.hasPrefix("INFO") }.count
        return "[MacCardPresenceSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(n - fails)/\(n)\n" + rows.joined(separator: "\n")
    }

    /// A phone-sized synthetic photo (4032 × 3024): soft colour fields and noise, so it decodes like a real one.
    static func coverJPEG(seed: Int) -> Data {
        var g = UInt64(seed + 1) &* 0x9E3779B97F4A7C15
        func r() -> CGFloat { g = g &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((g >> 33) % 1000) / 1000 }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 4032, height: 3024), format: f).image { ctx in
            for _ in 0..<40 {
                UIColor(hue: r(), saturation: 0.5 + r() / 2, brightness: 0.4 + r() / 2, alpha: 1).setFill()
                ctx.fill(CGRect(x: r() * 4032, y: r() * 3024, width: 200 + r() * 1800, height: 200 + r() * 1400))
            }
            for _ in 0..<4000 {
                UIColor(white: r(), alpha: 0.3).setFill()
                ctx.fill(CGRect(x: r() * 4032, y: r() * 3024, width: 6, height: 6))
            }
        }
        return img.jpegData(compressionQuality: 0.9) ?? Data()
    }

    struct Census {
        var photo = 0, cloud = 0, nothing = 0, noFace = 0, pixelFlat = 0, cards = 0
        var emptyIDs: [String] = []
        var line: String { "photo \(photo) cloud \(cloud) nothing \(nothing) noface \(noFace) (pixels flat \(pixelFlat) of \(cards))" }
    }

    /// The visible photo cards of the Cards view on screen.
    static func census() -> Census {
        var c = Census()
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        func find(_ v: UIView) -> MacEntryUICollectionView? {
            if let cv = v as? MacEntryUICollectionView, cv.coordinator?.placeActive != false, !cv.isHidden, cv.window != nil { return cv }
            for s in v.subviews { if let cv = find(s) { return cv } }
            return nil
        }
        guard let cv = windows.lazy.compactMap({ find($0) }).first else { return c }
        let visible = cv.bounds
        for case let cell as MacEntryCardCell in cv.visibleCells where !cell.isHidden && cell.frame.intersects(visible) {
            guard let node = cell.node, node.coverImageRelativePath != nil, !cell.live else { continue }
            c.cards += 1
            guard let f = cell.face else { c.noFace += 1; c.nothing += 1; c.emptyIDs.append(String(node.id.suffix(4))); continue }
            if spread(f.image) < 4 { c.pixelFlat += 1 }
            switch f.photo {
            case .photo?: c.photo += 1
            case .cloud?: c.cloud += 1
            case .nothing?, nil: c.nothing += 1; c.emptyIDs.append(String(node.id.suffix(4)))
            }
        }
        return c
    }

    /// The standard deviation (0–255) of the luminance across the top third of a face (its photo area), at 24 × 8 px.
    static func spread(_ img: CGImage) -> Double {
        let w = 24, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let top = img.cropping(to: CGRect(x: img.width / 10, y: img.height / 20, width: img.width * 8 / 10, height: img.height / 4))
        else { return 0 }
        ctx.draw(top, in: CGRect(x: 0, y: 0, width: w, height: h))
        var ys: [Double] = []
        for i in 0..<(w * h) { ys.append(0.299 * Double(px[i * 4]) + 0.587 * Double(px[i * 4 + 1]) + 0.114 * Double(px[i * 4 + 2])) }
        let m = ys.reduce(0, +) / Double(ys.count)
        return (ys.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(ys.count)).squareRoot()
    }
}
#endif
