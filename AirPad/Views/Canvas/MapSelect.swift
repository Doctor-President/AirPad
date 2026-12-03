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

    /// The mode on here, if it isn't (⌘ / ⇧-click, ⌘A, a box enter it): the place's scope, as Cards'.
    @discardableResult
    private func enterSelectMode(via: String) -> Bool {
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
    private func commitSelection(_ ids: Set<String>, via: String) {
        guard let selection, selection.isActive else { return }
        MacSelLog.mapSource = self
        MacSelLog.mark(via)
        selection.set(ids)
        renderer?.refreshSelectionOutlines()
    }

    private func setSelectAnchor(_ id: String?) {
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
        let marks = MacSelLog.lines.filter { $0.hasPrefix("sel ") }
        lines.append("INFO MacSelLog: \(marks.count) selection lines; last \(marks.last ?? "-")")
        return MapNewMapSelfTest.head("MapSelectionSelfTest", lines)
    }
}
#endif
