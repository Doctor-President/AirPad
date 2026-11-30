#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

/// Sweep 2c · 1.3 — `-MacCollectionSelfTest` (Sample Library, `-MacWindowSize 1350x840`): Cards on the shared collection
/// view, headless. The collection view is up with one item per filtered entry and the header says the same count; every
/// visible cell holds a card laid out at its cell's size; a width change scales mid-change and settles to identity;
/// ⌘+ / ⌘− change the columns by exactly one; the right-click menu has the entry menu's items for a card and none for a
/// gap; a focus request centres the card; a click toggles the card while selection mode is on and opens it otherwise.
/// With `-MacCollectionViews old`: no MacEntryCollection in the window (today's grid). Not a speed or real-event test.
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

        let scope = CanvasScope.nodeIDs(store.sampleNodeIDs)
        router.entryMode = .sampleCanvas; await settle(1.0)   // the Sample Library (the scratch's own library has ~1 entry)
        router.perform(.viewCards)   // View › Cards
        await settle(3.0)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return "[MacCollectionSelfTest] FAIL — no window" }
        func find(_ v: UIView) -> MacEntryUICollectionView? {
            if let c = v as? MacEntryUICollectionView { return c }
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        let cv = windows.lazy.compactMap { find($0) }.first
        let filtered = store.filteredNodes(in: scope)
        let engine = MacCardsSpike.string(MacCardsSpike.engineKey, "today")
        rows.append("INFO flag \(MacCollectionViews.useNew ? "new" : "old") · spike \(engine) · \(filtered.count) entries · view \(store.filterState(for: scope).viewMode.rawValue) · window \(Int(window.bounds.width))×\(Int(window.bounds.height))")
        func axIDs(_ prefix: String) -> [String] {
            MacFixupSelfTest.elements(in: window) { _, id in id?.hasPrefix(prefix) == true }
                .compactMap { ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ($0.value(forKey: "accessibilityIdentifier") as? String) }
        }

        guard MacCollectionViews.useNew, engine != "A", engine != "B" else {
            RunningOnMac.snapshot("collection-old")
            row("old: no MacEntryCollection in the window", cv == nil)
            row("old: today's grid shows cards (cardTile-<id>)", !axIDs("cardTile-").isEmpty, "\(Set(axIDs("cardTile-")).count) tiles")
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
        layout.sidebarVisible = side0
        await settle(1.0)

        // ⌘+ / ⌘− through the router (the View menu's path): one column fewer / more per press.
        let widthKey = NodeGridView.macCardWidthKey
        let stored = UserDefaults.standard.object(forKey: widthKey)
        UserDefaults.standard.set(NodeGridView.macCardWidthDefault, forKey: widthKey)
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
        if let stored { UserDefaults.standard.set(stored, forKey: widthKey) } else { UserDefaults.standard.removeObject(forKey: widthKey) }
        await settle(1.0)
        let after2 = cards()
        row("after the zoom steps: cards settled at the cell's size", !after2.isEmpty && after2.allSatisfy { $0.identity && abs($0.cell.width - $0.card.width) < 0.5 })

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
            selection.enter(scope: scope)
            await settle(0.4)
            coord.click(at: p)
            let on = selection.isSelected(node0.id)
            await settle(0.4)
            RunningOnMac.snapshot("collection-cards-selected")
            coord.click(at: p)
            let off = !selection.isSelected(node0.id)
            row("selection mode: a click toggles the card in SelectionService (on, off)", on && off && !store.isInDetailView)
            selection.exit()
            await settle(0.4)
            coord.click(at: p)
            await settle(1.5)
            row("a click opens the entry", store.isInDetailView)
            router.dismissDetailRequest += 1
            await settle(1.2)
            row("back on the cards", !store.isInDetailView && cv.window != nil)
        }
        return result()
    }
}
#endif
