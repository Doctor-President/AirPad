import UIKit

// 2d · stage 4 · 4.2 — Cards' selection model on the Map (design `sweep-2d/stage4-design.md` §2b–2c; ruling 4 "selection on
// the Map = Cards' model"). The gestures live here, on the controller (as the input does, MapInput.swift), so the real
// events and the self-test call the same methods (Cards' pattern, `MacEntryCollectionView.Coordinator`); the truth stays
// the one `SelectionService`; the model only gives the geometry (`MapModel.orbsTouching(viewRect:)`); the renderer only
// draws the rings. Behind `MapModel.Config.cardsSelection` (New on, Today off): today's Map never reaches any of it, and
// today's scene forwards its touches without modifier keys, so it could not see ⌘ or ⇧ even with the flag flipped.
//
// The click rules (Mac), before today's tap rules:
//   plain, mode off      orb → today (the card)              empty → today (the card closes)
//   plain, mode on       orb → toggle; anchor → it            empty → the selection clears (mode stays) + today's card clear
//   ⌘                    orb → toggle, entering the mode      empty → nothing
//   ⇧, no anchor         orb → enter the mode, add it; anchor empty → nothing
//   ⇧, anchor            orb → rangeBase ∪ the box from the anchor orb to it (grown by both orbs' drawn radii); the
//                        anchor stays (the Finder's way: ⌘-clicked ones stay)
// ⌘A (Edit › Select All on the Map's view, first responder) = every orb on the Map, entering the mode. The anchor, the
// range base and the box base are forgotten when the mode ends.

/// The gesture state (the controller holds one).
struct MapSelectGesture {
    /// The last orb clicked, ⌘-clicked or toggled (a ⇧-click's range starts here).
    var anchorID: String?
    /// The selection when the anchor was set: a ⇧ range is added to it.
    var rangeBase: Set<String> = []
    /// The selection when a box began (4.3).
    var bandBase: Set<String> = []
    /// The mode's end is observed (once armed).
    var observing = false
}

#if targetEnvironment(macCatalyst)

/// The new Map's view while it can take the keys (⌘A; stage 6's arrows): registered by the new Map only.
@MainActor enum MapKeys {
    static weak var current: MapMetalView?
    /// The Map's view takes the keys (Cards' rules: a one-line field holding them gives them up, a text view keeps them).
    static func take(fromField: Bool = true) {
        guard let v = current, v.window != nil else { return }
        MacKeys.take(v, live: v.keysLive, fromField: fromField)
    }
}

extension MapController {
    private var selecting: Bool { selection?.isActive ?? false }

    /// The mode's end forgets the anchor (Cards' `observeMode`).
    func observeSelectMode() {
        guard model.config.cardsSelection, let selection, !select.observing else { return }
        select.observing = true
        withObservationTracking { _ = selection.isActive } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.select.observing = false
                if !(self.selection?.isActive ?? false) { self.select = MapSelectGesture() }
                self.observeSelectMode()
            }
        }
    }

    /// 2d · stage 4 · 4.6d — Cards' entry rules on the Map (`refreshPlace`, MacEntryCollection.swift): an entry opened over
    /// the Map by ANY path (the card's body, the entry menu's Open, the Librarian…) ends the Select mode (row 22), and the
    /// Map's view gives up the keys it held; back from the entry it takes them again (a field holding them keeps them).
    /// `store.isInDetailView`, observed (re-armed after each change; read on the next runloop, after the change).
    func observeDetail() {
        guard model.config.cardsSelection, let store, !detailWatch.observing else { return }
        detailWatch.observing = true
        withObservationTracking { _ = store.isInDetailView } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.detailWatch.observing = false
                self.detailChanged()
                self.observeDetail()
            }
        }
    }
    func detailChanged() {
        guard model.config.cardsSelection, let store else { return }
        let open = store.isInDetailView
        #if DEBUG
        if MacSelLog.on { NSLog("[MapDetailWatch] open %d (was %d) · view %d window %d keys %d heldJustNow %d · keysBefore %d", open ? 1 : 0, detailWatch.open ? 1 : 0, metalView != nil ? 1 : 0, metalView?.window != nil ? 1 : 0, metalView?.isFirstResponder == true ? 1 : 0, metalView?.heldKeysJustNow == true ? 1 : 0, detailWatch.keysBeforeOpen ? 1 : 0) }
        #endif
        guard open != detailWatch.open else { return }
        detailWatch.open = open
        if open {
            if let selection, selection.isActive { MacSelLog.mark("open"); selection.exit() }
            if let v = metalView, v.heldKeysJustNow {
                detailWatch.keysBeforeOpen = true
                if v.isFirstResponder { v.resignFirstResponder() }
            }
        } else if detailWatch.keysBeforeOpen {
            detailWatch.keysBeforeOpen = false
            // The view may come back to the window after this runloop (the pop's transition): it takes them then.
            if metalView?.window != nil { DispatchQueue.main.async { MapKeys.take(fromField: false) } }
            else { metalView?.takeKeysOnWindow = true }
        }
    }

    /// The mode on here, if it isn't (⌘ / ⇧-click, ⌘A, a box enter it): the place's scope, as Cards'.
    @discardableResult
    func enterSelectMode(via: String) -> Bool {   // 2d · stage 6 · 6.2 — internal: the keys (MapKeyboard.swift) enter it too
        guard let selection else { return false }
        if selection.isActive { return true }
        guard let router = AppRouter.shared, let store, !store.isInDetailView,
              let scope = MacSelection.scope(router, store) else { return false }
        MacSelLog.mapSource = self
        MacSelLog.mark(via)
        selection.enter(scope: scope)
        observeSelectMode()
        return true
    }

    /// Replace the selected set (the mode is on), marking where the change came from; the rings follow at once.
    func commitSelection(_ ids: Set<String>, via: String) {   // 6.2 — internal (the ⇧-arrows)
        guard let selection, selection.isActive else { return }
        MacSelLog.mapSource = self
        MacSelLog.mark(via)
        selection.set(ids)
        renderer?.refreshSelectionOutlines()
    }

    func setSelectAnchor(_ id: String?) {   // 6.2 — internal (the arrows move the anchor, as Cards')
        select.anchorID = id
        select.rangeBase = selection?.selected ?? []
    }

    /// The orbs a ⇧-click adds: the box from the anchor orb's centre to the clicked orb's centre, grown by each end orb's
    /// drawn radius (both ends are drawn discs, so it does not depend on the zoom), and what it touches.
    func shiftRange(from a: String, to b: String) -> Set<String> {
        let lib = model.library
        guard let ia = lib.index[a], let ib = lib.index[b], let da = model.drawnDisc(slot: ia), let db = model.drawnDisc(slot: ib)
        else { return [b] }
        let r = Self.box(da, db)
        return Set(model.orbsTouching(viewRect: r).map { lib.ids[$0] }).union([b])
    }
    /// The rectangle spanning two drawn discs.
    static func box(_ a: (centre: CGPoint, radius: CGFloat), _ b: (centre: CGPoint, radius: CGFloat)) -> CGRect {
        let x0 = min(a.centre.x - a.radius, b.centre.x - b.radius), x1 = max(a.centre.x + a.radius, b.centre.x + b.radius)
        let y0 = min(a.centre.y - a.radius, b.centre.y - b.radius), y1 = max(a.centre.y + a.radius, b.centre.y + b.radius)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// A clean click on the Map with Cards' rules (`Config.cardsSelection`): true when it was handled here (today's tap
    /// rules then do nothing more). A plain click on empty space in the mode clears the selection and returns false, so
    /// today's rule still closes the card. Every click gives the Map's view the keys.
    func selectClick(on id: String?, modifiers m: UIKeyModifierFlags) -> Bool {
        observeSelectMode()
        keyCursorClicked(id)   // 2d · stage 6 · 6.2 — the keyboard cursor moves to the clicked orb, hidden (empty: forgotten)
        MapKeys.take()
        let cmd = m.contains(.command), shift = m.contains(.shift)
        guard let id else {
            if cmd || shift { return true }
            if selecting {
                commitSelection([], via: "ground")
                select.anchorID = nil; select.rangeBase = []
            }
            return false
        }
        if shift {
            guard enterSelectMode(via: "shift"), let selection else { return true }
            if let a = select.anchorID, model.library.index[a] != nil {
                commitSelection(select.rangeBase.union(shiftRange(from: a, to: id)), via: "shift")
            } else {
                commitSelection(selection.selected.union([id]), via: "shift")
                setSelectAnchor(id)
            }
            return true
        }
        if cmd || selecting {
            selectToggle(id, via: cmd ? "cmd" : "click")
            return true
        }
        return false
    }

    /// Toggle one orb (entering the mode); the anchor moves to it.
    func selectToggle(_ id: String, via: String) {
        guard enterSelectMode(via: via), let selection else { return }
        var s = selection.selected
        if s.contains(id) { s.remove(id) } else { s.insert(id) }
        commitSelection(s, via: via)
        setSelectAnchor(id)
    }

    /// ⌘A: every orb on the Map (the scope as the view filters it), entering the mode.
    func selectAllOrbs() {
        guard model.config.cardsSelection, !model.library.isEmpty, enterSelectMode(via: "cmdA") else { return }
        let all = Set(model.library.ids)
        commitSelection(all, via: "cmdA")
        select.rangeBase = all
    }

    /// The selected orbs as library slots (the grader's `idx` on the Map), sorted.
    func selectionSlots(_ ids: Set<String>) -> [Int] { ids.compactMap { model.library.index[$0] }.sorted() }

    /// A click at a view point through the Map's own tap path (`tapped`): the self-test's click.
    func click(atView p: CGPoint, modifiers: UIKeyModifierFlags) {
        tapped(at: model.camera.viewToWorld(p), isDoubleTap: false, modifiers: modifiers)
    }

    // MARK: 2d · stage 4 · 4.3 — the box (design §2d: ours, in the touch tracker; the start held in world points)

    /// Does a drag from `p` draw the box rather than pan? In the Select mode a drag from empty space does (Cards' rule);
    /// outside it only a ⌘- or ⇧-drag from empty space (a plain drag pans, as today); a drag from an orb always pans.
    func bandBegins(at p: CGPoint, modifiers m: UIKeyModifierFlags) -> Bool {
        guard model.config.cardsSelection, model.hitTest(view: p) == nil else { return false }
        return selecting || m.contains(.command) || m.contains(.shift)
    }
    /// The box began: with ⌘ / ⇧ held it adds to the selection, else it replaces it (Cards').
    func bandBegan(modifiers m: UIKeyModifierFlags) {
        observeSelectMode()
        MapKeys.take()
        select.bandBase = (selecting && (m.contains(.command) || m.contains(.shift))) ? (selection?.selected ?? []) : []
    }
    /// The box as drawn now (view points): its start (world) through the camera to the pointer. nil when none.
    var bandViewRect: CGRect? {
        guard case let .band(startWorld, current) = touches.gestureState else { return nil }
        let a = model.camera.worldToView(startWorld)
        return CGRect(x: min(a.x, current.x), y: min(a.y, current.y), width: abs(current.x - a.x), height: abs(current.y - a.y))
    }
    /// The box moved (the pointer, or the camera under it): `bandBase` ∪ the orbs it touches; the mode starts once it
    /// touches one. Written only on a change.
    func bandMoved() {
        guard let r = bandViewRect, let selection else { return }
        let hits = Set(model.orbsTouching(viewRect: r).map { model.library.ids[$0] })
        if !selection.isActive {
            guard !hits.isEmpty, enterSelectMode(via: "band") else { return }
        }
        let want = select.bandBase.union(hits)
        if want != selection.selected { commitSelection(want, via: "band") }
    }
    /// The box lifted: the anchor goes to the first selected orb in draw order.
    func bandEnded() {
        bandMoved()
        guard let selection, selection.isActive else { return }
        setSelectAnchor(drawOrder.first { selection.isSelected($0) })
        select.bandBase = []
    }

    // MARK: 4.3 — the right-click's batch menu

    /// The batch items for a right-click at `p`: the mode on, the orb under it selected and at least one other.
    func batchMenuItems(at p: CGPoint) -> [MacMenuItem]? {
        guard model.config.cardsSelection, let id = model.hitTest(view: p) else { return nil }
        let slot = model.library.index[id] ?? -1
        guard let selection, selection.isActive, selection.count > 1, selection.isSelected(id),
              let router = AppRouter.shared, let store else {
            MacSelLog.write("menu kind=entry n=1 idx=\(slot)")
            return nil
        }
        MacSelLog.write("menu kind=batch n=\(selection.count) idx=\(slot)")
        return MacBatch.menuItems(store: store, selection: selection, router: router)
    }
    func batchMenu(at viewPoint: CGPoint) -> UIMenu? {
        guard let items = batchMenuItems(at: viewPoint) else { return nil }
        return MacMenuItem.menu("\(selection?.count ?? 0) entries", items)
    }
}

#endif

#if DEBUG && targetEnvironment(macCatalyst)
// MARK: - `-MapSelectionSelfTest` (with `-OpenMap`; New: `-MapRenderer new`, Today: the split's controls)

/// Rows after the 2c table (`sweep-2c/selection-proof-table.md`), driven through the controller's own methods (the
/// Map's tap path `tapped`, the responder chain's ⌘A, the toolbar's and the menu's `MacSelection` calls, Esc's
/// `MacSelectionEscape.escape`), graded from `SelectionService` and `MacSelLog.lines`. The ⇧ / box expectation comes from
/// an independent brute-force disc–rectangle test over the orbs as the renderer drew them (not `orbsTouching`).
/// On Today (`cardsSelection` off) the same clicks must keep today's behaviour: the split's positive control.
@MainActor enum MapSelectionSelfTest {
    static func run(store: CorpusStore, router: AppRouter, selection: SelectionService) async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let h = MapHost.debugCurrent,
              let c = (h as? MapMetalView)?.controller ?? (h as? CorpusPhysicsScene)?.controller, !c.model.library.isEmpty else {
            return "[MapSelectionSelfTest] FAIL — no Map"
        }
        let onNew = c.model.config.cardsSelection
        let lib = c.model.library
        guard let fr = MapProofHarness.framings(h).first(where: { $0.name == "zoom" }) else { return "[MapSelectionSelfTest] FAIL — no framing" }
        h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h); h.proofEnd()
        await sleep(0.4)
        let size = h.hookSize, mid = CGPoint(x: size.width / 2, y: size.height / 2)
        // Orbs on screen that a click at their centre hits, nearest the view's centre first.
        let near = lib.ids.compactMap { id -> (String, CGFloat)? in
            guard let p = h.debugOrbViewPoint(id), p.x > 40, p.y > 40, p.x < size.width - 40, p.y < size.height - 40,
                  c.model.hitTest(view: p) == id else { return nil }
            return (id, hypot(p.x - mid.x, p.y - mid.y))
        }.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }.map(\.0)
        guard near.count >= 8 else { return "[MapSelectionSelfTest] FAIL — \(near.count) orbs to click" }
        let A = near[0], B = near[1], C = near[2]
        // F: the orb furthest from A among the 8 nearest (a range with something in between).
        func vp(_ id: String) -> CGPoint { h.debugOrbViewPoint(id) ?? .zero }
        let F = near[3..<8].max { hypot(vp($0).x - vp(A).x, vp($0).y - vp(A).y) < hypot(vp($1).x - vp(A).x, vp($1).y - vp(A).y) }!
        func empty() -> CGPoint? {
            var best: (CGPoint, CGFloat)?
            for gx in stride(from: 40.0, to: Double(size.width) - 40, by: 12) {
                for gy in stride(from: 40.0, to: Double(size.height) - 40, by: 12) {
                    let p = CGPoint(x: gx, y: gy)
                    guard c.model.hitTest(view: p) == nil, !lib.ids.contains(where: { id in
                        guard let i = lib.index[id], let d = c.model.drawnDisc(slot: i) else { return false }
                        return hypot(d.centre.x - p.x, d.centre.y - p.y) < d.radius + 8 }) else { continue }
                    let dd = hypot(p.x - mid.x, p.y - mid.y)
                    if best == nil || dd < best!.1 { best = (p, dd) }
                }
            }
            return best?.0
        }
        func short(_ id: String?) -> String { id.map { String($0.prefix(8)) } ?? "none" }
        func names(_ s: Set<String>) -> String { s.count > 6 ? "\(s.count)" : s.map { short($0) }.sorted().joined(separator: ",") }
        func click(_ id: String?, _ m: UIKeyModifierFlags = []) async {
            let p = id.map(vp) ?? empty() ?? .zero
            c.click(atView: p, modifiers: m)
            await sleep(0.2)
        }
        func reset() async {
            if selection.isActive { selection.exit() }
            c.canvasState?.cardedNodeID = nil
            await sleep(0.9)
        }
        /// The last selection line's `via`.
        func lastVia() -> String {
            guard let l = MacSelLog.lines.last(where: { $0.hasPrefix("sel ") }), let r = l.range(of: "via=") else { return "-" }
            return String(l[r.upperBound...].prefix { $0 != " " })
        }
        func selectAllKey() async {
            UIApplication.shared.sendAction(#selector(UIResponderStandardEditActions.selectAll(_:)), to: nil, from: nil, for: nil)
            await sleep(0.2)
        }
        MacSelLog.watch(selection)
        lines.append("INFO \(onNew ? "New (cardsSelection on)" : "Today (cardsSelection off)") · library \(lib.count) · A \(short(A)) B \(short(B)) C \(short(C)) F \(short(F)) · empty \(empty().map { "\(Int($0.x)),\(Int($0.y))" } ?? "none")")
        await reset()

        guard onNew else {
            // Today: the split's controls (today's behaviour must not change).
            await click(A, .command); await sleep(0.3)
            row("Today · ⌘-click opens the card (no mode)", c.canvasState?.cardedNodeID == A && !selection.isActive,
                "card \(short(c.canvasState?.cardedNodeID)) · mode \(selection.isActive)")
            await reset()
            await click(B, .shift); await sleep(0.3)
            row("Today · ⇧-click opens the card (no mode)", c.canvasState?.cardedNodeID == B && !selection.isActive,
                "card \(short(c.canvasState?.cardedNodeID)) · mode \(selection.isActive)")
            await reset()
            await click(nil); await selectAllKey()
            row("Today · ⌘A selects nothing", !selection.isActive && selection.count == 0, "mode \(selection.isActive) · \(selection.count) selected")
            MacSelection.buttonPressed(router, store, selection); await sleep(0.3)
            await click(A); await sleep(0.2)
            let before = selection.selected
            await click(nil); await sleep(0.2)
            row("Today · in the mode a click toggles; an empty click keeps the selection", before == [A] && selection.selected == [A] && selection.isActive,
                "after the click {\(names(before))} · after the empty click {\(names(selection.selected))} · mode \(selection.isActive)")
            // 4.3 — no box and no batch menu on today's Map (a drag pans; the right-click is the entry's menu).
            await click(B); await click(C)
            let e = empty() ?? .zero
            row("Today · a drag from empty space pans (no box), even with ⌘; the right-click on one of 3 selected is the entry's menu",
                !c.bandBegins(at: e, modifiers: []) && !c.bandBegins(at: e, modifiers: .command) && c.batchMenu(at: vp(A)) == nil && selection.count == 3,
                "box \(c.bandBegins(at: e, modifiers: [])) / ⌘ \(c.bandBegins(at: e, modifiers: .command)) · batch menu \(c.batchMenu(at: vp(A)) != nil) · \(selection.count) selected")
            await reset()
            return MapNewMapSelfTest.head("MapSelectionSelfTest", lines)
        }

        // Brute force over the orbs as the renderer drew them (its CPU instances): the box from a to b, grown by both discs.
        let v = h as? MapMetalView
        func drawnDisc(_ id: String) -> (centre: CGPoint, radius: CGFloat)? {
            guard let i = lib.index[id], let o = v?.renderer.drawnCPU(slot: i), o.p2.x > 0 else { return nil }
            let cam = max(c.model.camera.scale, 0.0001)
            return (c.model.camera.worldToView(CGPoint(x: CGFloat(o.p0.x), y: CGFloat(o.p0.y))), CGFloat(o.p0.z * o.p0.w) / cam)
        }
        func brute(_ a: String, _ b: String) -> Set<String> {
            guard let da = drawnDisc(a), let db = drawnDisc(b) else { return [b] }
            let x0 = min(da.centre.x - da.radius, db.centre.x - db.radius), x1 = max(da.centre.x + da.radius, db.centre.x + db.radius)
            let y0 = min(da.centre.y - da.radius, db.centre.y - db.radius), y1 = max(da.centre.y + da.radius, db.centre.y + db.radius)
            var out: Set<String> = [b]
            for id in lib.ids {
                guard let d = drawnDisc(id) else { continue }
                let dx = d.centre.x - min(max(d.centre.x, x0), x1), dy = d.centre.y - min(max(d.centre.y, y0), y1)
                if dx * dx + dy * dy <= d.radius * d.radius { out.insert(id) }
            }
            return out
        }

        // 1 — a plain click opens the card (no mode).
        await click(A); await sleep(0.3)
        row("1 · click an orb (no mode): its card opens, no mode", c.canvasState?.cardedNodeID == A && !selection.isActive,
            "card \(short(c.canvasState?.cardedNodeID)) · mode \(selection.isActive)")
        await reset()
        // 2 — Select.
        MacSelection.buttonPressed(router, store, selection); await sleep(0.3)
        row("2 · Select: the mode on, 0 selected", selection.isActive && selection.count == 0, "mode \(selection.isActive) · \(selection.count) · via \(lastVia())")
        // 3 — three clicks in the mode.
        await click(A); await click(B); await click(C)
        row("3 · in the mode, click 3 orbs: 3 selected, no card", selection.selected == [A, B, C] && c.canvasState?.cardedNodeID == nil,
            "{\(names(selection.selected))} · card \(short(c.canvasState?.cardedNodeID)) · via \(lastVia())")
        // 4 — Esc.
        await sleep(0.3)
        let escTaken = MacSelectionEscape.escape(); await sleep(0.3)
        row("4 · Esc: the mode off, 0 selected", escTaken && !selection.isActive && selection.count == 0,
            "taken \(escTaken) · mode \(selection.isActive) · \(selection.count) · via \(lastVia())")
        await reset()
        // 5, 6 — ⌘-click.
        await click(A, .command)
        row("5 · ⌘-click an orb (no mode): the mode on, it selected, no card", selection.isActive && selection.selected == [A] && c.canvasState?.cardedNodeID == nil && lastVia() == "cmd",
            "{\(names(selection.selected))} · card \(short(c.canvasState?.cardedNodeID)) · via \(lastVia())")
        await click(B, .command); await click(A, .command)
        row("6 · ⌘-click a second, then the first again: the second only", selection.selected == [B], "{\(names(selection.selected))} · via \(lastVia())")
        await reset()
        // 7 — ⇧ with no anchor, then ⇧ again.
        await click(A, .shift)
        let s7a = selection.selected, via7 = lastVia()
        let want7 = Set([A]).union(brute(A, F))
        await click(F, .shift)
        row("7 · ⇧-click (no mode): the mode on with it; ⇧-click another: + the box between them", selection.isActive && s7a == [A] && via7 == "shift" && selection.selected == want7,
            "first {\(names(s7a))} via \(via7) · then \(selection.count) (brute force \(want7.count); differ \(selection.selected.symmetricDifference(want7).count)) · via \(lastVia())")
        await reset()
        // 8 — ⌘A, ⌘C, ⇧F (the Finder's way: the ⌘-clicked ones stay).
        await click(A, .command); await click(C, .command)
        let want8 = Set([A, C]).union(brute(C, F))
        await click(F, .shift)
        row("8 · ⌘-click A, ⌘-click C, ⇧-click F: A + C ∪ the box C…F", selection.selected == want8 && selection.selected.contains(A),
            "\(selection.count) selected (want \(want8.count); differ \(selection.selected.symmetricDifference(want8).count)) · A kept \(selection.selected.contains(A))")
        // 20 — an empty click in the mode clears, the mode stays.
        await click(nil)
        row("20 · click empty space in the mode: cleared, the mode stays", selection.isActive && selection.count == 0 && lastVia() == "ground",
            "mode \(selection.isActive) · \(selection.count) · via \(lastVia())")
        // 9 — ⌘A in the mode (the Map took the keys on the click).
        await selectAllKey()
        let keys = MapKeys.current?.isFirstResponder ?? false
        row("9 · ⌘A in the mode: every orb on the Map", selection.isActive && selection.count == lib.count && lastVia() == "cmdA",
            "\(selection.count) of \(lib.count) · the Map holds the keys \(keys) · via \(lastVia())")
        await reset()
        // 10 — ⌘A outside the mode (after a click on the Map).
        await click(nil); await selectAllKey()
        row("10 · ⌘A outside the mode: the mode on with every orb", selection.isActive && selection.count == lib.count,
            "mode \(selection.isActive) · \(selection.count) of \(lib.count)")
        // The same bus: the Map's ⌘A count = the place's entries (what Cards' ⌘A selects on the same scope).
        if let scope = MacSelection.scope(router, store) {
            let n = store.filteredNodes(in: scope).count
            row("same bus: ⌘A on the Map = the scope's entries (Cards' ⌘A)", selection.count == n, "Map \(selection.count) · scope \(n)")
        }
        await reset()
        // MARK: 4.3 — the box and the batch menu
        /// The orbs a view rectangle touches, by the brute force over the drawn instances.
        func bruteRect(_ r: CGRect) -> Set<String> {
            var out: Set<String> = []
            for id in lib.ids {
                guard let d = drawnDisc(id) else { continue }
                let dx = d.centre.x - min(max(d.centre.x, r.minX), r.maxX), dy = d.centre.y - min(max(d.centre.y, r.minY), r.maxY)
                if dx * dx + dy * dy <= d.radius * d.radius { out.insert(id) }
            }
            return out
        }
        func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)) }
        /// A box drag as the touch path runs it: the decision, then began / moved (each point) / lifted.
        func drag(from a: CGPoint, through pts: [CGPoint], _ m: UIKeyModifierFlags = []) -> (began: Bool, after: [Set<String>]) {
            guard c.bandBegins(at: a, modifiers: m) else { return (false, []) }
            c.touches.gestureState = .band(startWorld: c.model.camera.viewToWorld(a), current: pts.first ?? a)
            c.bandBegan(modifiers: m)
            var after: [Set<String>] = []
            for p in pts { c.touches.gestureState = .band(startWorld: c.model.camera.viewToWorld(a), current: p); c.bandMoved(); after.append(selection.selected) }
            c.touches.gestureState = .idle
            c.bandEnded()
            return (true, after)
        }
        let E = empty() ?? .zero
        // An end point whose box from E catches 3…8 orbs, and the half-way point (fewer).
        let endPick = near.map(vp).first { p in (3...8).contains(bruteRect(rect(E, p)).count) } ?? vp(A)
        let halfway = CGPoint(x: E.x + (endPick.x - E.x) / 3, y: E.y + (endPick.y - E.y) / 3)   // dragged back to a third
        await reset()
        // 15 — in the mode, a box from empty space; dragging back shrinks it.
        MacSelection.buttonPressed(router, store, selection); await sleep(0.3)
        let want15 = bruteRect(rect(E, endPick)), want15b = bruteRect(rect(E, halfway))
        let d15 = drag(from: E, through: [endPick, halfway])
        let s15 = d15.after.first ?? [], s15back = d15.after.last ?? []
        row("15 · box from empty space in the mode: what it touches; dragging back shrinks it", d15.began && s15 == want15 && s15back == want15b && want15b.isSubset(of: want15) && s15back.count <= s15.count,
            "began \(d15.began) · \(s15.count) (brute \(want15.count)) → back \(s15back.count) (brute \(want15b.count)) · anchor \(short(c.select.anchorID)) · via \(lastVia())")
        await reset()
        // 15b — outside the mode a plain drag pans; a ⌘-drag draws the box and enters the mode.
        let plainPans = !c.bandBegins(at: E, modifiers: [])
        let d15b = drag(from: E, through: [endPick], .command)
        row("15b · outside the mode: a plain drag pans (no box); a ⌘-drag boxes and enters the mode", plainPans && d15b.began && selection.isActive && selection.selected == want15,
            "plain → box \(!plainPans) · ⌘ began \(d15b.began) · mode \(selection.isActive) · \(selection.count) (brute \(want15.count))")
        // 15c — in the mode, a drag that starts on an orb pans.
        row("15c · in the mode, a drag from an orb pans (no box)", !c.bandBegins(at: vp(A), modifiers: []) && !c.bandBegins(at: vp(A), modifiers: .command),
            "box from A \(c.bandBegins(at: vp(A), modifiers: [])) / with ⌘ \(c.bandBegins(at: vp(A), modifiers: .command))")
        // 16 — a ⌘-box over more adds to the selection.
        let base16 = selection.selected
        let other = near.map(vp).first { p in let n = bruteRect(rect(E, p)).subtracting(base16); return !n.isEmpty && n.count <= 4 }
        if let other {
            let add16 = bruteRect(rect(E, other))
            _ = drag(from: E, through: [other], .command)
            row("16 · a ⌘-box over more adds to the selection", selection.selected == base16.union(add16) && selection.count > base16.count,
                "\(base16.count) → \(selection.count) (want \(base16.union(add16).count))")
        } else { row("16 · a ⌘-box over more adds to the selection", false, "no second box found") }
        await reset()
        // 17 — right-click one of 3 selected: "3 entries"; Tag through MacBatch (intercepted): kind + the 3 ids.
        await click(A, .command); await click(B, .command); await click(C, .command)
        let menu17 = c.batchMenu(at: vp(A))
        let items17 = c.batchMenuItems(at: vp(A)) ?? []
        var got: (String, Set<String>)?
        MacBatch.intercept = { got = ($0, $1) }
        let tagItem = items17.first { $0.title == "Tag" }?.children.first { $0.title != "New Tag…" }
        tagItem?.run?()
        MacBatch.intercept = nil
        let menuLine = MacSelLog.lines.last { $0.hasPrefix("menu ") } ?? "-"
        row("17 · right-click a selected orb with 3 selected: \"3 entries\"; Tag acts on the 3", menu17?.title == "3 entries"
            && items17.map(\.title) == ["Tag", "Organize", "Delete…"] && got?.0 == "tag:\(tagItem?.title ?? "")" && got?.1 == [A, B, C] && menuLine.hasPrefix("menu kind=batch n=3"),
            "title \(menu17?.title ?? "none") · items \(items17.map(\.title)) · intercepted \(got.map { "\($0.0) on \($0.1.count)" } ?? "nothing") · log \(menuLine.prefix(40))")
        // 18 — an unselected orb in the mode: its own entry menu.
        let D = near.first { !selection.isSelected($0) && $0 != F } ?? near[7]
        let batch18 = c.batchMenu(at: vp(D)), titles18 = h.debugContextMenuTitles(at: vp(D))
        row("18 · right-click an unselected orb in the mode: its entry menu", batch18 == nil && titles18.contains("Open") && titles18.contains("Delete…") && titles18.count >= 3,
            "batch \(batch18 != nil) · \(titles18)")
        // 19 — Tag (for real, on the Sample scratch) ends the mode.
        if let tag = tagItem?.title {
            await click(C, .command)   // 2 selected: A, B
            let two = selection.selected
            tagItem?.run?()
            for _ in 0..<20 where selection.isActive { await sleep(0.2) }
            let tagged = two.allSatisfy { id in store.nodes.first { $0.id == id }?.tags.contains(tag) ?? false }
            row("19 · Tag on 2 selected: applied to both, the mode ends", two.count == 2 && tagged && !selection.isActive,
                "\(two.count) · tagged \(tagged) · mode \(selection.isActive) · via \(lastVia())")
        } else { row("19 · Tag on 2 selected", false, "no tag in the library") }
        await reset()
        // 25 — View › Select Entries.
        let entered = MacSelection.enter(router, store, selection, via: "menu"); await sleep(0.3)
        row("25 · View › Select Entries: the mode on, as row 2; the Map takes the keys", entered && selection.isActive && selection.count == 0 && (MapKeys.current?.isFirstResponder ?? false),
            "entered \(entered) · mode \(selection.isActive) · \(selection.count) · keys \(MapKeys.current?.isFirstResponder ?? false) · via \(lastVia())")
        // 22 — opening an entry ends the mode (last: it leaves the entry open).
        await click(A)
        c.canvasState?.pendingNavigationNodeID = A
        await sleep(1.2)
        row("22 · open an entry in the mode: the mode ends", !selection.isActive && selection.count == 0 && lastVia() == "open",
            "mode \(selection.isActive) · \(selection.count) · detail \(store.isInDetailView) · via \(lastVia())")
        // 4.6d — the keys go with the entry and come back with the Map (Cards' `keysBeforeOpen`): row 22's entry is open.
        let keysOpen = MapKeys.current?.isFirstResponder ?? false
        router.perform(.back)
        for _ in 0..<20 where store.isInDetailView || !(MapKeys.current?.isFirstResponder ?? false) { await sleep(0.2) }
        await sleep(0.3)
        let keysBack = MapKeys.current?.isFirstResponder ?? false
        row("22k · back from the entry: the Map takes the keys again (none while the entry was open)",
            !keysOpen && keysBack && !store.isInDetailView, "keys while open \(keysOpen) · after Back \(keysBack) · detail \(store.isInDetailView)")
        // 4.6d — row 22 by the entry menu's Open (window F 2-x): an unselected orb's menu › Open, in the mode.
        await click(B, .command)
        let modeBefore = selection.isActive
        let G = near.first { !selection.isSelected($0) } ?? near[6]
        let titlesG = h.debugContextMenuTitles(at: vp(G))
        router.requestEntryAction(.open, G)   // the entry menu's Open (EntryContextMenu: `router.requestEntryAction(.open, id)`)
        for _ in 0..<20 where !store.isInDetailView || selection.isActive { await sleep(0.2) }
        await sleep(0.3)
        row("22b · the entry menu's Open on an orb in the mode: the entry opens, the mode ends", modeBefore && titlesG.contains("Open")
            && store.isInDetailView && router.openEntryID == G && !selection.isActive && lastVia() == "open",
            "mode before \(modeBefore) · menu \(titlesG.contains("Open")) · detail \(store.isInDetailView) · mode \(selection.isActive) · via \(lastVia())")
        router.perform(.back)
        for _ in 0..<20 where store.isInDetailView || !(MapKeys.current?.isFirstResponder ?? false) { await sleep(0.2) }
        await sleep(0.3)
        row("22b · and back: the Map has the keys", !store.isInDetailView && (MapKeys.current?.isFirstResponder ?? false),
            "detail \(store.isInDetailView) · keys \(MapKeys.current?.isFirstResponder ?? false)")
        let marks = MacSelLog.lines.filter { $0.hasPrefix("sel ") }
        lines.append("INFO MacSelLog: \(marks.count) selection lines; last \(marks.last ?? "-")")
        return MapNewMapSelfTest.head("MapSelectionSelfTest", lines)
    }
}
#endif
