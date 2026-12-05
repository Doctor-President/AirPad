#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

/// Sweep 2c · 1.4 — `-MacSelectionSelfTest` (`-MacWindowSize 1350x840`, best with `-MacSelLog YES`): the selection proof
/// table's rows (Ops design-refs/sweep-2c/selection-proof-table.md) driven headlessly through the SAME entry points the
/// real events reach — the coordinator's `click(at:modifiers:)` (a real click lands there from the tap recogniser with
/// the press's modifier flags), the collection view's key-command selectors and `selectAll(_:)` (Edit › Select All),
/// the band handlers with a synthetic rect (`UIBandSelectionInteraction` calls them), the right-click configuration and
/// the batch menu's items, the Select button's action, `MacSelectionEscape.escape()` / `MacSearchEscape.escape()` (the
/// Esc key monitors' bodies) and View › Select Entries. Each change is read back from `SelectionService` and from the
/// grader's log line (`MacSelLog`). Cards and List on the Sample Library (or the seeded Library), Recents on a seeded
/// library (`-UITestLibraryFresh -UITestSeedPerfLibrary`; with none it says so), the Map's Select button and Esc.
/// NOT proven here (real events only): that a real ⌘ / ⇧-click, key, drag and right-click reach these entry points on
/// Catalyst — the lead's real-click steps (scripts/mac/perf/2c-select-*.steps) do that.
@MainActor
enum MacSelectionSelfTest {
    static func run(store: CorpusStore, router: AppRouter, selection: SelectionService) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func result() -> String {
            let n = rows.filter { !$0.hasPrefix("INFO") }.count
            return "[MacSelectionSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(n - fails)/\(n)\n" + rows.joined(separator: "\n")
        }
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

        for _ in 0..<240 where store.nodes.count < 10 { await settle(0.5) }
        await settle(1.0)
        let onSample = !store.sampleNodeIDs.isEmpty
        let scope: CanvasScope = onSample ? .nodeIDs(store.sampleNodeIDs) : .corpus
        let home: AppRouter.EntryMode = onSample ? .sampleCanvas : .canvas
        router.entryMode = home; await settle(1.0)
        router.perform(.viewCards)
        await settle(3.0)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return "[MacSelectionSelfTest] FAIL — no window" }
        rows.append("INFO \(onSample ? "Sample Library" : "Library") · \(store.filteredNodes(in: scope).count) entries · user entries \(store.userNodes.count) · log \(MacSelLog.on ? "on" : "off") · window \(Int(window.bounds.width))×\(Int(window.bounds.height))")

        func findCV(_ id: String) -> MacEntryUICollectionView? {
            func walk(_ v: UIView) -> MacEntryUICollectionView? {
                if let c = v as? MacEntryUICollectionView, c.accessibilityIdentifier == id, c.window != nil { return c }
                for s in v.subviews { if let c = walk(s) { return c } }
                return nil
            }
            return windows.lazy.compactMap { walk($0) }.first
        }
        func labelled(_ text: String) -> Bool { windows.contains { !MacFixupSelfTest.elements(in: $0) { l, _ in l == text }.isEmpty } }
        func element(_ id: String) -> NSObject? { windows.lazy.compactMap { MacFixupSelfTest.elements(in: $0) { _, i in i == id }.first }.first }
        func lastLine(_ prefix: String) -> String { MacSelLog.lines.last { $0.hasPrefix(prefix) } ?? "-" }
        /// An open lands after the entry's prewarm (a heavy entry: over a second): wait for it, up to 5 s.
        func opened() async { for _ in 0..<50 where !store.isInDetailView { await settle(0.1) }; await settle(0.6) }
        func esc() async -> Bool { let r = MacSelectionEscape.escape(); await settle(0.25); return r }
        func back() async {
            router.requestDismissDetail(); await settle(1.2)
            if store.isInDetailView { router.perform(.back); await settle(1.2) }
        }
        func reset() async {
            if selection.isActive { selection.exit() }
            await settle(0.2)
        }

        // MARK: One screen (Cards, List, Recents)
        func screen(_ tag: String, _ cvID: String) async {
            guard let cv = findCV(cvID), let c = cv.coordinator else { row("\(tag): the collection view is in the window", false); return }
            let cards = c.mode.isCards, recents = c.mode.isRecents
            cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false); cv.layoutIfNeeded()
            await settle(0.4)
            let n = c.order.count, cols = cards ? max(1, c.columns) : 1
            func frClass() -> String {
                FirstResponderProbe.current = nil
                UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
                return FirstResponderProbe.current.map { String(describing: type(of: $0)) } ?? "none"
            }
            rows.append("INFO \(tag): \(n) items · \(cols) column(s) · first responder \(frClass()) · key window \(cv.window?.isKeyWindow ?? false) · scene \(cv.window?.windowScene?.activationState.rawValue ?? -9)")
            guard n >= 12 else { row("\(tag): enough items for the rows (≥ 12)", false, "\(n)"); return }
            func frame(_ i: Int) -> CGRect { c.indexPath(for: c.order[i]).flatMap { cv.layoutAttributesForItem(at: $0)?.frame } ?? .null }
            func at(_ i: Int) -> CGPoint { let f = frame(i); return CGPoint(x: f.midX, y: f.midY) }
            func ids(_ idx: [Int]) -> Set<String> { Set(idx.map { c.order[$0] }) }
            func sel() -> [Int] { c.indices(of: selection.selected) }
            let gap = CGPoint(x: 4, y: frame(0).midY)
            let r = recents ? "R " : ""
            await reset()

            // 1 — a click (no mode) opens; no mode.
            c.click(at: at(0)); await opened()
            row("\(tag) 1 \(r)click (no mode) opens, no mode", store.isInDetailView && router.openEntryID == c.order[0] && !selection.isActive,
                lastLine("open"))
            let openKeys = (cv.keyCommands ?? []).compactMap(\.input)
            row("\(tag) keys: with an entry open, none of the view's keys (↩, Space, arrows) and not first responder",
                !openKeys.contains("\r") && !openKeys.contains(" ") && !cv.keysLive && !cv.isFirstResponder, "\(openKeys.count) commands")
            await back()
            row("\(tag) 22 \(r)back from the entry: mode off, on the screen", !store.isInDetailView && cv.window != nil && !selection.isActive)

            // 2 — the Select button: mode on, 0 selected, "Select items", the button reads Done.
            row("\(tag) the Select button is shown here (toolbar.select)", MacSelection.placeSelectable(router) && element("toolbar.select") != nil)
            MacSelection.buttonPressed(router, store, selection); await settle(0.6)
            row("\(tag) 2 \(r)Select button: mode on, 0 selected, \"Select items\", button reads Done",
                selection.isActive && selection.count == 0 && labelled("Select items") && element("toolbar.select")?.accessibilityLabel == "Done"
                && cv.isFirstResponder, "\(lastLine("sel")) · first responder \(cv.isFirstResponder) (\(frClass()))")
            // 3 — three clicks: 3 selected, nothing opens, "3 selected".
            c.click(at: at(0)); c.click(at: at(1)); c.click(at: at(2)); await settle(0.6)
            let cellID = recents ? "entryRow-" : cards ? "cardTile-" : "listRow-"
            let axSel = (0..<3).filter { element("\(cellID)\(c.order[$0])")?.accessibilityTraits.contains(.selected) == true }.count
            row("\(tag) 3 \(r)in the mode 3 clicks: 3 selected, nothing opens, \"3 selected\", AX selected",
                Set(sel()) == [0, 1, 2] && !store.isInDetailView && labelled("3 selected") && axSel == 3, "\(lastLine("sel")) · AX selected \(axSel)/3")
            RunningOnMac.snapshot("selection-\(tag)-3")
            // 4 — Esc: mode off, 0 selected.
            let took = await esc()
            row("\(tag) 4 \(r)Esc: mode off, 0 selected", took && !selection.isActive && selection.count == 0 && lastLine("sel").contains("via=esc"), lastLine("sel"))
            // 2c follow-ups (item 5, walk W4) — the mode ended: no item keeps the cursor's mark; the index is kept (L12), and
            // the next ↓ draws the mark again, one row on from the last clicked item.
            func marked() -> [Int] {
                (0..<n).filter { i in c.indexPath(for: c.order[i]).flatMap { cv.cellForItem(at: $0) as? MacEntryHoverCell }?.cursorOn == true }
            }
            let marked4 = marked()
            row("\(tag) 4b \(r)after Esc no item keeps the cursor's mark; the cursor's place is kept",
                marked4.isEmpty && c.keyIndex == 2, "marked \(marked4) · cursor \(c.keyIndex.map(String.init) ?? "nil")")
            let keysAfterEsc = cv.keysLive
            cv.listKeyDown(); await settle(0.2)
            let want4c = min(2 + cols, n - 1)
            row("\(tag) 4c \(r)↓ after Esc: the mark comes back, one row on (\(want4c)), on that item only",
                c.keyIndex == want4c && marked() == [want4c], "keys live \(keysAfterEsc) · cursor \(c.keyIndex.map(String.init) ?? "nil") · marked \(marked())")

            // 5 / 6 — ⌘-click (no mode) enters with that one; ⌘-click a second, then the first again → the second.
            c.click(at: at(3), modifiers: .command); await settle(0.3)
            row("\(tag) 5 \(r)⌘-click (no mode): mode on, that 1, nothing opens", selection.isActive && sel() == [3] && !store.isInDetailView
                && lastLine("sel").contains("via=cmd"), lastLine("sel"))
            c.click(at: at(5), modifiers: .command); c.click(at: at(3), modifiers: .command); await settle(0.3)
            row("\(tag) 6 \(r)⌘-click a second, ⌘-click the first again: 1 (the second)", sel() == [5], lastLine("sel"))
            _ = await esc()

            // 7 — ⇧-click (no mode): just it; ⇧-click 4 further: the 5 between.
            c.click(at: at(2), modifiers: .shift); await settle(0.3)
            let s7a = sel()
            c.click(at: at(6), modifiers: .shift); await settle(0.3)
            row("\(tag) 7 \(r)⇧-click (no mode): mode on with it; ⇧-click 4 further: 5", s7a == [2] && sel() == [2, 3, 4, 5, 6]
                && lastLine("sel").contains("via=shift"), "\(s7a) → \(sel())")
            _ = await esc()

            // 8 — ⌘-click A, ⌘-click C, ⇧-click F: the Finder's A + C…F.
            c.click(at: at(0), modifiers: .command); c.click(at: at(2), modifiers: .command); c.click(at: at(5), modifiers: .shift)
            await settle(0.3)
            row("\(tag) 8 \(r)⌘A·⌘C·⇧F: A + C…F (the Finder's way)", sel() == [0, 2, 3, 4, 5], "\(sel())")
            // ⇧ again nearer the anchor: the range shrinks, the ⌘-clicked A stays.
            c.click(at: at(3), modifiers: .shift); await settle(0.2)
            row("\(tag) 8b ⇧-click nearer the anchor: A + C…D", sel() == [0, 2, 3], "\(sel())")

            // 9 — ⌘A in the mode: every item.
            row("\(tag) ⌘A is offered (Edit › Select All reaches the view)", cv.canPerformAction(#selector(UIResponder.selectAll(_:)), withSender: nil))
            cv.selectAll(nil); await settle(0.3)
            row("\(tag) 9 \(r)⌘A in the mode: all \(n)", selection.count == n && lastLine("sel").contains("via=cmdA"), "\(selection.count) of \(n)")
            _ = await esc()
            // 10 — ⌘A outside the mode (the keys in the view): enters with all.
            c.click(at: gap); await settle(0.2)   // a click on empty space gives the view the keys
            let groundNoMode = !selection.isActive && cv.isFirstResponder
            cv.selectAll(nil); await settle(0.3)
            row("\(tag) 10 \(r)⌘A outside the mode (view has the keys after a click on empty space): mode on, all",
                groundNoMode && selection.isActive && selection.count == n, "\(selection.count) of \(n)")
            _ = await esc()

            // 11 — ↓ ×3 then ⇧↓ ×2: one row per press (Cards: a row = the columns); ⇧ extends; the cursor kept in view.
            MacSelection.buttonPressed(router, store, selection); await settle(0.3)
            c.click(at: at(0)); c.click(at: at(0)); await settle(0.2)   // cursor on the first, nothing selected
            let k = (cv.keyCommands ?? [])
            let haveKeys = [UIKeyCommand.inputDownArrow, UIKeyCommand.inputUpArrow].allSatisfy { i in k.contains { $0.input == i && $0.modifierFlags.isEmpty && $0.wantsPriorityOverSystemBehavior } }
                && k.contains { $0.input == UIKeyCommand.inputDownArrow && $0.modifierFlags == .shift } && k.contains { $0.input == " " }
                && (!cards || k.contains { $0.input == UIKeyCommand.inputLeftArrow })
            row("\(tag) keys: ↑ ↓ (⇧) \(cards ? "← → " : "")Space ↩ are the view's key commands, with priority over the scroll view", haveKeys && cv.isFirstResponder,
                k.compactMap(\.input).map { $0 == " " ? "space" : $0 == "\r" ? "return" : String($0.unicodeScalars.first.map { "\($0.value)" } ?? "?") }.joined(separator: ","))
            let c0 = c.keyIndex
            cv.listKeyDown(); cv.listKeyDown(); cv.listKeyDown(); await settle(0.2)
            let c3 = c.keyIndex
            cv.keyShiftDown(); cv.keyShiftDown(); await settle(0.4)
            let c5 = c.keyIndex ?? -1
            let wantRun = Array((3 * cols)...min(5 * cols, n - 1))
            let curFrame = frame(c5)
            let visible = CGRect(origin: cv.contentOffset, size: cv.bounds.size)
            row("\(tag) 11 \(r)↓×3 then ⇧↓×2: the cursor one row per press, ⇧ extends, kept in view",
                c0 == 0 && c3 == 3 * cols && c5 == min(5 * cols, n - 1) && sel() == wantRun && visible.contains(curFrame)
                && lastLine("cursor").contains("extend=1"),
                "cursor \(c0.map(String.init) ?? "nil") → \(c3.map(String.init) ?? "nil") → \(c5) · selected \(sel().count) (want \(wantRun.count)) · in view \(visible.contains(curFrame))")
            let cursorCell = c.indexPath(for: c.order[c5]).flatMap { cv.cellForItem(at: $0) as? MacEntryHoverCell }
            row("\(tag) the cursor is drawn on its item only", cursorCell?.cursorOn == true
                && cv.visibleCells.compactMap { $0 as? MacEntryHoverCell }.filter(\.cursorOn).count == 1)
            RunningOnMac.snapshot("selection-\(tag)-cursor")
            if cards {
                // 12 — ← / → one card.
                cv.keyRight(); await settle(0.1); let r1 = c.keyIndex
                cv.keyLeft(); await settle(0.1); let l1 = c.keyIndex
                row("\(tag) 12 → / ←: the cursor one card", r1 == c5 + 1 && l1 == c5, "\(c5) → \(r1 ?? -1) → \(l1 ?? -1)")
            }
            // 13 — Space toggles the cursor's item (it was in the ⇧ range: off).
            let before13 = selection.count
            cv.keySpace(); await settle(0.3)
            let off13 = !selection.isSelected(c.order[c5])
            cv.keySpace(); await settle(0.3)
            row("\(tag) 13 \(r)Space toggles the cursor's item", off13 && selection.isSelected(c.order[c5]) && selection.count == before13
                && lastLine("sel").contains("via=space"), lastLine("sel"))
            // 14 — ↩ opens the cursor's item; the mode is left.
            let want14 = c.order[c5]
            cv.listKeyReturn(); await opened()
            row("\(tag) 14 \(r)↩ opens the cursor's item; mode left", store.isInDetailView && router.openEntryID == want14 && !selection.isActive
                && lastLine("open").contains("via=return"), lastLine("open"))
            await back()
            row("\(tag) back from ↩: the view has the keys again", cv.isFirstResponder && !selection.isActive)
            cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false); cv.layoutIfNeeded(); await settle(0.3)

            // 15 / 16 — the box drag (the handlers UIBandSelectionInteraction calls, with a synthetic rect).
            row("\(tag) box: begins only off an item", c.bandMayBegin(at: gap) && !c.bandMayBegin(at: at(1)))
            let four = cards && cols >= 2 ? frame(0).union(frame(cols + 1)) : frame(0).union(frame(3))
            let want4 = cards && cols >= 2 ? [0, 1, cols, cols + 1] : [0, 1, 2, 3]
            c.bandBegan(modifiers: []); c.bandSelecting(four.insetBy(dx: 6, dy: 6)); await settle(0.3)
            let s15 = sel()
            c.bandSelecting(frame(0).union(frame(1)).insetBy(dx: 6, dy: 6)); await settle(0.2)
            let shrunk = sel()
            c.bandSelecting(four.insetBy(dx: 6, dy: 6)); c.bandEnded(); await settle(0.3)
            row("\(tag) 15 box over 4: mode on, those 4; dragging back shrinks it", selection.isActive && s15 == want4.sorted() && shrunk == [0, 1]
                && sel() == want4.sorted() && lastLine("sel").contains("via=band"), "\(s15) → \(shrunk) → \(sel())")
            let two = cards ? [2 * cols, 2 * cols + 1].filter { $0 < n } : [6, 7]
            c.bandBegan(modifiers: .command); c.bandSelecting(frame(two[0]).union(frame(two.last!)).insetBy(dx: 6, dy: 6)); c.bandEnded(); await settle(0.3)
            row("\(tag) 16 ⌘-box over 2 more: added", sel() == (want4 + two).sorted(), "\(sel())")
            c.bandBegan(modifiers: []); c.bandSelecting(frame(4).insetBy(dx: 6, dy: 6)); c.bandEnded(); await settle(0.2)
            row("\(tag) a plain box in the mode replaces the selection", sel() == [4], "\(sel())")
            _ = await esc()

            // 17 — right-click on one of 3 selected: "3 entries" with the batch actions; acting applies to the 3.
            c.click(at: at(0), modifiers: .command); c.click(at: at(1), modifiers: .command); c.click(at: at(2), modifiers: .command)
            await settle(0.2)
            let ip1 = c.indexPath(for: c.order[1])!
            let config = c.collectionView(cv, contextMenuConfigurationForItemsAt: [ip1], point: at(1))
            let items = c.batchMenuItems()
            let top = items.map(\.title)
            var acted: [(String, Set<String>)] = []
            MacBatch.intercept = { acted.append(($0, $1)) }
            if let firstTag = items.first?.children.dropFirst().first { firstTag.run?() }
            if let organize = items.dropFirst().first?.children.first(where: { $0.run != nil }) { organize.run?() }
            MacBatch.intercept = nil
            let three = ids([0, 1, 2])
            row("\(tag) 17 \(r)right-click a selected one of 3: \"3 entries\" · Tag · Organize · Delete…; acts on the 3",
                (config?.identifier as? String) == "batch" && c.batchMenu().title == "3 entries" && top == ["Tag", "Organize", "Delete…"]
                && items.first?.children.first?.title == "New Tag…" && !acted.isEmpty && acted.allSatisfy { $0.1 == three }
                && lastLine("menu").hasPrefix("menu kind=batch n=3"),
                "\(c.batchMenu().title) · \(top) · acted \(acted.map { "\($0.0.prefix(4)) n=\($0.1.count)" }) · tags \(store.tags.count)")
            // 18 — right-click an unselected entry in the mode: that entry's menu.
            let ip7 = c.indexPath(for: c.order[7])!
            let config18 = c.collectionView(cv, contextMenuConfigurationForItemsAt: [ip7], point: at(7))
            row("\(tag) 18 \(r)right-click an unselected entry in the mode: its own menu", (config18?.identifier as? String) == c.order[7]
                && lastLine("menu").hasPrefix("menu kind=entry"))
            // Delete… from the batch menu asks the chrome on screen for the bar's confirmation (dismissed, nothing deleted).
            let before = store.nodes.count
            MacBatchRequest.shared.askDelete(); await settle(1.2)
            let asked = MacPresentation.somethingPresented()
            for w in windows { w.rootViewController?.presentedViewController?.dismiss(animated: false) }
            await settle(0.8)
            row("\(tag) the batch menu's Delete… asks the bar's confirmation", asked && store.nodes.count == before && selection.count == 3)

            // 20 — a click on empty space in the mode clears, the mode stays.
            c.click(at: gap); await settle(0.3)
            row("\(tag) 20 click on empty space in the mode: cleared, mode stays", selection.isActive && selection.count == 0
                && lastLine("sel").contains("via=ground"), lastLine("sel"))
            _ = await esc()

            // 22 — an entry opened by another path (the menu's Open) leaves the mode; back, still off.
            c.click(at: at(1), modifiers: .command); await settle(0.2)
            router.requestEntryAction(.open, c.order[1]); await opened()
            let off22 = store.isInDetailView && !selection.isActive
            await back()
            row("\(tag) 22 \(r)open (the menu's Open) with the mode on: mode off, and off on return", off22 && !selection.isActive && !store.isInDetailView)

            // 25 — View › Select Entries: as the Select button.
            router.perform(.selectEntries); await settle(0.5)
            row("\(tag) 25 \(r)View › Select Entries: mode on, 0 selected", selection.isActive && selection.count == 0
                && lastLine("sel").contains("via=menu"), lastLine("sel"))
            MacSelection.buttonPressed(router, store, selection); await settle(0.3)
            row("\(tag) Done (the Select button again): mode off", !selection.isActive && lastLine("sel").contains("via=button"))
            await reset()
        }

        // MARK: Cards
        await screen("Cards", "cardsCollection")

        // 21 — Cards ↔ List keeps the selection; 24 — the search field takes the first Esc (on Cards).
        if let cv = findCV("cardsCollection"), let c = cv.coordinator, c.order.count > 3 {
            func at(_ i: Int) -> CGPoint { let f = c.indexPath(for: c.order[i]).flatMap { cv.layoutAttributesForItem(at: $0)?.frame } ?? .null; return CGPoint(x: f.midX, y: f.midY) }
            c.click(at: at(0), modifiers: .command); c.click(at: at(2), modifiers: .command); c.click(at: at(3), modifiers: .command)
            await settle(0.3)
            let picked = selection.selected
            router.perform(.viewList); await settle(2.5)
            let onList = selection.isActive && selection.selected == picked
            let listIdx = findCV("listCollectionView")?.coordinator?.indices(of: selection.selected) ?? []
            router.perform(.viewCards); await settle(2.5)
            row("Cards 21 Cards → List → Cards in the mode: the selection kept", onList && selection.isActive && selection.selected == picked,
                "List positions \(listIdx)")
            // 24 — text in the toolbar search, then Esc: the field's first; the second leaves the mode.
            router.perform(.find); await settle(1.0)
            router.librarian.searchText = "zq"; await settle(0.6)
            let cvLostKeys = !(findCV("cardsCollection")?.isFirstResponder ?? true)
            let searching = MacSearchEscape.active
            // The two key monitors, both orders (AppKit's order between them isn't promised).
            let e1 = MacSelectionEscape.escape() || MacSearchEscape.escape(); await settle(0.8)
            let after1 = selection.isActive && router.librarian.searchText.isEmpty
            let e2 = MacSearchEscape.escape() || MacSelectionEscape.escape(); await settle(0.4)
            row("Cards 24 text in the toolbar search, Esc: the field's first (search cleared, mode on); 2nd Esc leaves the mode",
                searching && cvLostKeys && e1 && after1 && e2 && !selection.isActive,
                "search focused \(searching) · view lost keys \(cvLostKeys) · after Esc 1 mode \(after1) · after Esc 2 mode \(selection.isActive)")
            await reset()
        }

        // MARK: List
        router.perform(.viewList); await settle(3.0)
        await screen("List", "listCollectionView")

        // MARK: Map — the Select button and Esc (the Map's own selection unchanged).
        router.perform(.viewMap); await settle(4.0)
        MacSelection.buttonPressed(router, store, selection); await settle(0.6)
        let mapOn = selection.isActive && selection.count == 0 && labelled("Select items")
        // 2d · stage 8 · 8.8b — the Map's select chrome beside Cards' (stills `selection-map-<renderer>-0/-3` + INFO, no row).
        let mapName = "map-\(MapRendererChoice.current.rawValue)"
        RunningOnMac.snapshot("selection-\(mapName)-0")
        for n in store.filteredNodes(in: scope).prefix(3) { selection.toggle(n.id) }
        await settle(0.8)
        rows.append("INFO \(mapName) 8.8b select chrome: \(selection.count) selected · \"\(selection.count) selected\" shown \(labelled("\(selection.count) selected"))")
        RunningOnMac.snapshot("selection-\(mapName)-3")
        for n in store.filteredNodes(in: scope).prefix(3) { selection.toggle(n.id) }
        await settle(0.4)
        let mapEsc = await esc()
        row("Map 23 Select button: the Map's mode on (\"Select items\"); Esc leaves", mapOn && mapEsc && !selection.isActive, lastLine("sel"))
        router.perform(.viewCards); await settle(2.0)

        // MARK: Recents
        router.entryMode = .recents; await settle(3.0)
        if store.userNodes.count < 12 {
            rows.append("INFO Recents: \(store.userNodes.count) user entries — run with -UITestLibraryFresh -UITestSeedPerfLibrary for its rows")
            row("Recents: the Select button is shown", element("toolbar.select") != nil)
        } else {
            await screen("Recents", "recentsCollection")
            // Changing place leaves the mode.
            MacSelection.buttonPressed(router, store, selection); await settle(0.3)
            router.entryMode = home; await settle(1.5)
            row("changing place (Recents → the library) leaves the mode", !selection.isActive && lastLine("sel").contains("via=place"), lastLine("sel"))
        }
        router.entryMode = home; await settle(1.0)
        await reset()
        return result()
    }
}
#endif
