#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

/// 2d · stage 6 · 6.2 — `-MapKeysSelfTest` (Mac; with `-OpenMap -UITestLibraryFresh -MacSelLog YES`; `-MapRenderer new`, or
/// `today` for the controls; design `sweep-2d/stage6-design.md` §3 batch B). The cone rule is graded against an oracle written
/// apart here (angles from atan2, not the dot / cross products of `MapModel.coneNext`); the ⇧ range against a brute-force
/// disc–rectangle test over the orbs as the renderer drew them (its CPU instances, not `orbsTouching`). The keys go through
/// the view's own key-command handlers (`mapKeyRight` …), as a real key press does.
///   (C1–C5) the cone on synthetic discs: a plus shape, a diagonal-only neighbour (tier 2), nothing ahead, equal scores,
///           a 7×7 jittered grid (every cell × 4 arrows; → then ← returns where the oracle says so)
///   (C6)    the Sample framing: 20 seeded starts × 4 arrows = the oracle
///   (K…)    the key commands present with priority; the first arrow → the orb nearest the centre; each arrow → the oracle's;
///           the cursor ring = the focus ring's geometry and colour; from a router focus; Return → card, Return → entry,
///           back; Space → the mode + selected, Space → deselected; ⇧→ ⇧→ = the range; the follow glide; the card hop;
///           VoiceOver's "Open" twice → the entry; a click moves / forgets the cursor; Outline (`-mapLook.v1 outline`) →
///           emphasis instead of a ring
/// Today: the controls (no Metal view: no cursor, an arrow call changes nothing, no arrow key commands).
@MainActor
enum MapKeysSelfTest {
    /// The oracle: for each candidate, its angle off the arrow (atan2) and its distance; in the 90° cone (|angle| ≤ 45°,
    /// ahead by more than 1 pt) → tier 1, score along + 2·perp; else ahead → tier 2, along + 4·perp; lowest wins, ties
    /// (to 1e-9) to the lower slot.
    static func oracle(_ p: CGPoint, _ a: MapArrow, _ cs: [(Int, CGPoint)]) -> Int? {
        let axis: Double
        switch a { case .right: axis = 0; case .down: axis = .pi / 2; case .left: axis = .pi; case .up: axis = -.pi / 2 }
        var best: (tier: Int, score: Double, slot: Int)?
        for (s, q) in cs {
            let dx = Double(q.x - p.x), dy = Double(q.y - p.y)
            let r = (dx * dx + dy * dy).squareRoot()
            guard r > 0 else { continue }
            var off = atan2(dy, dx) - axis
            while off > .pi { off -= 2 * .pi }
            while off <= -.pi { off += 2 * .pi }
            let along = r * cos(off), perp = r * abs(sin(off))
            guard along > 1 else { continue }
            let tier = abs(off) <= .pi / 4 ? 1 : 2
            let score = along + (tier == 1 ? 2 : 4) * perp
            if let b = best {
                if tier > b.tier { continue }
                if tier == b.tier {
                    if score > b.score + 1e-9 { continue }
                    if abs(score - b.score) <= 1e-9 && s > b.slot { continue }
                }
            }
            best = (tier, score, s)
        }
        return best?.slot
    }

    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let h = MapHost.debugCurrent else { return "[MapKeysSelfTest] FAIL — no Map" }

        // ---- the cone rule on synthetic discs (pure; both Maps run it)
        do {
            let o = CGPoint.zero
            let plus: [(slot: Int, centre: CGPoint)] = [(1, CGPoint(x: 100, y: 0)), (2, CGPoint(x: -100, y: 0)), (3, CGPoint(x: 0, y: -100)), (4, CGPoint(x: 0, y: 100))]
            let want: [MapArrow: Int] = [.right: 1, .left: 2, .up: 3, .down: 4]
            let got = MapArrow.allCases.map { MapModel.coneNext(from: o, direction: $0, candidates: plus) }
            let ora = MapArrow.allCases.map { oracle(o, $0, plus.map { ($0.slot, $0.centre) }) }
            row("C1 · a plus shape: each arrow → its arm (= the oracle)", got == MapArrow.allCases.map { want[$0] } && got == ora, "\(got) · oracle \(ora)")
            let diag: [(slot: Int, centre: CGPoint)] = [(7, CGPoint(x: 40, y: 100))]
            let r = MapModel.coneNext(from: o, direction: .right, candidates: diag), dn = MapModel.coneNext(from: o, direction: .down, candidates: diag)
            row("C2 · a diagonal-only neighbour (perp > along for →: tier 2) is still reached; ↓ takes it in the cone", r == 7 && dn == 7 && oracle(o, .right, [(7, diag[0].centre)]) == 7,
                "→ \(r.map(String.init) ?? "nil") · ↓ \(dn.map(String.init) ?? "nil")")
            let behind: [(slot: Int, centre: CGPoint)] = [(1, CGPoint(x: -50, y: 0)), (2, CGPoint(x: -10, y: 80)), (3, CGPoint(x: 0.5, y: -200))]
            let n = MapModel.coneNext(from: o, direction: .right, candidates: behind)
            row("C3 · nothing ahead (along ≤ 1 pt): nil, the cursor stays", n == nil && oracle(o, .right, behind.map { ($0.slot, $0.centre) }) == nil, "\(n.map(String.init) ?? "nil")")
            let tie: [(slot: Int, centre: CGPoint)] = [(5, CGPoint(x: 100, y: 20)), (3, CGPoint(x: 100, y: -20))]
            let t = MapModel.coneNext(from: o, direction: .right, candidates: tie)
            row("C4 · equal scores → the lower slot", t == 3 && oracle(o, .right, tie.map { ($0.slot, $0.centre) }) == 3, "\(t.map(String.init) ?? "nil")")
            // C5 — a 7×7 jittered grid (seeded)
            var seed: UInt64 = 0x2D56_0602
            func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
            var grid: [(slot: Int, centre: CGPoint)] = []
            for gy in 0..<7 { for gx in 0..<7 { grid.append((gy * 7 + gx, CGPoint(x: Double(gx) * 60 + (rnd() - 0.5) * 30, y: Double(gy) * 60 + (rnd() - 0.5) * 30))) } }
            var agree = 0, off: [String] = [], back = 0, backWant = 0
            for c in grid {
                let others = grid.filter { $0.slot != c.slot }
                for a in MapArrow.allCases {
                    let m = MapModel.coneNext(from: c.centre, direction: a, candidates: others)
                    let w = oracle(c.centre, a, others.map { ($0.slot, $0.centre) })
                    if m == w { agree += 1 } else { off.append("\(c.slot)\(a.rawValue.prefix(1))") }
                }
                if let nx = oracle(c.centre, .right, others.map { ($0.slot, $0.centre) }) {
                    let o2 = grid.filter { $0.slot != nx }
                    if oracle(grid[nx].centre, .left, o2.map { ($0.slot, $0.centre) }) == c.slot {
                        backWant += 1
                        let m1 = MapModel.coneNext(from: c.centre, direction: .right, candidates: others) ?? -1
                        let m2 = m1 >= 0 ? MapModel.coneNext(from: grid[m1].centre, direction: .left, candidates: grid.filter { $0.slot != m1 }) : nil
                        if m2 == c.slot { back += 1 }
                    }
                }
            }
            row("C5 · a 7×7 jittered grid: 49 × 4 arrows = the oracle; → then ← returns wherever the oracle says it does",
                agree == 196 && back == backWant && backWant > 20, "\(agree)/196 · returns \(back)/\(backWant) · off \(off.prefix(6))")
        }

        guard let v = h as? MapMetalView else {
            // Today: the controls
            guard let c = (h as? CorpusPhysicsScene)?.controller else { return "[MapKeysSelfTest] FAIL — no controller" }
            let cam = c.model.camera.position, card = c.canvasState?.cardedNodeID
            c.moveCursor(.right); c.moveCursor(.down, extend: true); c.returnKey(); c.spaceKey()
            await sleep(0.4)
            row("Today · no Metal view, the arrow / Return / Space methods change nothing (no cursor, camera, card or mode)",
                c.metalView == nil && c.keyCursor.id == nil && c.model.camera.position == cam && c.canvasState?.cardedNodeID == card && c.selection?.isActive != true,
                "metalView \(c.metalView != nil) · cursor \(c.keyCursor.id ?? "nil") · camera moved \(c.model.camera.position != cam) · mode \(c.selection?.isActive ?? false)")
            let arrows = (h.hookView?.keyCommands ?? []).filter { [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow].contains($0.input ?? "") }
            row("Today · the Map's view has no arrow key commands; MapKeys has no view", arrows.isEmpty && MapKeys.current?.window == nil,
                "arrows \(arrows.count) · MapKeys view \(MapKeys.current?.window != nil)")
            return MapNewMapSelfTest.head("MapKeysSelfTest", lines)
        }
        guard let c = v.controller, !c.model.library.isEmpty, let store = c.store, let router = AppRouter.shared, let selection = c.selection,
              let fr = MapProofHarness.framings(h).first(where: { $0.name == "zoom" }) else { return "[MapKeysSelfTest] FAIL — no library" }
        let m = c.model, lib = m.library
        h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h); h.proofEnd()
        await sleep(0.5)
        let size = v.viewSize, mid = CGPoint(x: size.width / 2, y: size.height / 2), bounds = CGRect(origin: .zero, size: size)
        let outline = v.drawnLook == .outline
        info("library \(lib.count) · view \(Int(size.width))×\(Int(size.height)) · look \(v.drawnLook) · appearance \(v.appearanceIsLight ? "light" : "dark")")
        func short(_ id: String?) -> String { id.map { String($0.prefix(8)) } ?? "none" }

        // ---- the oracle's inputs (the model's drawn discs, brute force)
        func onView(_ i: Int) -> Bool {
            guard let d = m.drawnDisc(slot: i) else { return false }
            let nx = min(max(d.centre.x, 0), size.width), ny = min(max(d.centre.y, 0), size.height)
            return hypot(d.centre.x - nx, d.centre.y - ny) <= d.radius
        }
        func cands(except s: Int) -> [(Int, CGPoint)] { (0..<lib.count).compactMap { i in i == s ? nil : m.drawnDisc(slot: i).map { (i, $0.centre) } } }
        func from(_ s: Int) -> CGPoint { m.camera.worldToView(m.orbs.placePoint(s)) }
        func oracleNext(_ s: Int, _ a: MapArrow) -> Int { oracle(from(s), a, cands(except: s)) ?? s }
        func nearestCentre() -> Int? {
            (0..<lib.count).filter(onView).min { a, b in
                let da = m.drawnDisc(slot: a).map { hypot($0.centre.x - mid.x, $0.centre.y - mid.y) } ?? .infinity
                let db = m.drawnDisc(slot: b).map { hypot($0.centre.x - mid.x, $0.centre.y - mid.y) } ?? .infinity
                return da != db ? da < db : a < b
            }
        }
        func cursorSlot() -> Int? { c.keyCursor.id.flatMap { lib.index[$0] } }
        func settleGlide() async {
            for _ in 0..<20 where m.camera.hasTween(MapController.keyCursorGlideKey) { await sleep(0.05) }
            if m.camera.hasTween(MapController.keyCursorGlideKey) {   // the link is not ticking (display asleep): step it
                h.proofBegin(); for _ in 0..<60 { h.proofStep(dt: MapProofHarness.dt) }; h.proofEnd()
            }
            await sleep(0.1)
        }
        func reset() async {
            if selection.isActive { selection.exit() }
            c.canvasState?.cardedNodeID = nil
            await sleep(0.7)
        }
        func lastVia() -> String {
            guard let l = MacSelLog.lines.last(where: { $0.hasPrefix("sel ") }), let r = l.range(of: "via=") else { return "-" }
            return String(l[r.upperBound...].prefix { $0 != " " })
        }
        MacSelLog.watch(selection)

        // C6 — the Sample framing: 20 seeded starts × 4 arrows
        do {
            let vis = (0..<lib.count).filter(onView)
            var seed: UInt64 = 0x5A3D_0602, agree = 0, total = 0, off: [String] = []
            for _ in 0..<20 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let s = vis[Int(seed >> 33) % max(vis.count, 1)]
                for a in MapArrow.allCases {
                    total += 1
                    let got = m.nearestOrb(from: s, direction: a), want = oracle(from(s), a, cands(except: s))
                    if got == want { agree += 1 } else { off.append("\(s)\(a.rawValue.prefix(1)):\(got ?? -1)/\(want ?? -1)") }
                }
            }
            row("C6 · Sample (zoom framing): 20 starts × 4 arrows = the oracle", agree == total && total == 80, "\(agree)/\(total) · \(vis.count) on the view · off \(off.prefix(4))")
        }

        // ---- the keys
        await reset()
        router.focusedHighlightNodeID = nil
        // a click on empty ground gives the Map the keys (stage 4's MapKeys.take) and forgets the cursor
        func emptyPoint() -> CGPoint? {
            var best: (CGPoint, CGFloat)?
            for gx in stride(from: 40.0, to: Double(size.width) - 40, by: 12) {
                for gy in stride(from: 40.0, to: Double(size.height) - 40, by: 12) {
                    let p = CGPoint(x: gx, y: gy)
                    guard m.hitTest(view: p) == nil, !(0..<lib.count).contains(where: { i in
                        guard let d = m.drawnDisc(slot: i) else { return false }
                        return hypot(d.centre.x - p.x, d.centre.y - p.y) < d.radius + 8 }) else { continue }
                    let dd = hypot(p.x - mid.x, p.y - mid.y)
                    if best == nil || dd < best!.1 { best = (p, dd) }
                }
            }
            return best?.0
        }
        guard let E = emptyPoint() else { return "[MapKeysSelfTest] FAIL — no empty ground" }
        c.keyCursor.id = lib.ids[0]
        c.click(atView: E, modifiers: []); await sleep(0.3)
        let kc = v.keyCommands ?? []
        let inputs = Set(kc.map { "\($0.input ?? "")|\($0.modifierFlags.rawValue)" })
        let wantInputs: Set<String> = Set([UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
            .flatMap { ["\($0)|0", "\($0)|\(UIKeyModifierFlags.shift.rawValue)"] } + ["\r|0", " |0"])
        row("K1 · a click on empty ground: the Map holds the keys; 10 key commands (← → ↑ ↓, ⇧ each, Return, Space), all with priority; the cursor forgotten",
            v.isFirstResponder && inputs == wantInputs && kc.count == 10 && kc.allSatisfy(\.wantsPriorityOverSystemBehavior) && c.keyCursor.id == nil,
            "keys \(v.isFirstResponder) · \(kc.count) commands · inputs match \(inputs == wantInputs) · priority \(kc.allSatisfy(\.wantsPriorityOverSystemBehavior)) · cursor \(short(c.keyCursor.id))")

        // K2 — the first arrow → the orb on the view nearest the centre; its ring = the focus ring's
        let sets0 = v.debugRingSets
        let wantFirst = nearestCentre()
        v.mapKeyRight(); await settleGlide()
        let first = cursorSlot()
        row("K2 · the first → (no cursor): the orb on the view nearest the centre, shown", first != nil && first == wantFirst && c.keyCursor.shown,
            "cursor \(first ?? -1) · oracle \(wantFirst ?? -1) · shown \(c.keyCursor.shown)")
        await sleep(0.3)
        if !outline, let s = first {
            let rings = v.debugRings().filter { $0.kind == "focus" }
            let cam = max(m.camera.scale, 0.0001)
            let o = v.renderer.drawnCPU(slot: s)
            let k = o.map { CGFloat($0.p0.w) / cam } ?? 0
            let wantR = (CGFloat(m.orbs.layoutRadius[s]) + 6) * k, wantW = 4 * k
            let light = v.appearanceIsLight
            let wantC: SIMD4<Float> = light ? SIMD4(0, Float(0xBF) / 255, 1, 1) : {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                (MapMetalRenderer.darkTuning().focusRing.uiColor).getRed(&r, green: &g, blue: &b, alpha: &a)
                return SIMD4(Float(r), Float(g), Float(b), Float(a))
            }()
            let r0 = rings.first
            let colourOK = r0.map { abs($0.rgba.x - wantC.x) < 0.002 && abs($0.rgba.y - wantC.y) < 0.002 && abs($0.rgba.z - wantC.z) < 0.002 } ?? false
            let centre = m.drawnDisc(slot: s)?.centre ?? .zero
            row("K3 · the cursor's ring = the focus ring: +6, width 4 (orb space), cyan / the dark tuning's focusRing; one ring, on the cursor",
                rings.count == 1 && r0?.id == lib.ids[s] && abs((r0?.radius ?? 0) - wantR) <= 0.5 && abs((r0?.width ?? 0) - wantW) <= 0.5 && colourOK
                    && hypot((r0?.centre.x ?? 0) - centre.x, (r0?.centre.y ?? 0) - centre.y) <= 0.5,
                String(format: "%d ring(s) · id %@ · r %.2f (want %.2f) · w %.2f (want %.2f) · colour %@", rings.count, short(r0?.id), r0?.radius ?? 0, wantR, r0?.width ?? 0, wantW, colourOK ? "ok" : "off"))
        } else if outline, let s = first {
            let emph = v.renderer.drawnCPU(slot: s)?.p4.z == 1
            let over = v.debugRings().filter { $0.kind == "focus" || $0.kind == "selection" }.count
            row("K3o · Outline: the cursor's orb takes the doubled outline (emphasis), no separate ring", emph && over == 0, "emphasis \(emph) · over-rings \(over)")
        }
        // K4 — ↓ ← ↑ → each to the oracle's orb
        var walk: [String] = [], walkOK = true
        for a in [MapArrow.down, .left, .up, .right] {
            guard let s = cursorSlot() else { walkOK = false; break }
            let want = oracleNext(s, a)
            switch a { case .down: v.mapKeyDown(); case .left: v.mapKeyLeft(); case .up: v.mapKeyUp(); case .right: v.mapKeyRight() }
            let got = cursorSlot()
            walk.append("\(a.rawValue.prefix(1)) \(s)→\(got ?? -1) (\(want))")
            if got != want { walkOK = false }
            await settleGlide()
        }
        row("K4 · ↓ ← ↑ → from there: each to the oracle's orb", walkOK, walk.joined(separator: " · "))
        await sleep(0.5)
        let setsAfter = v.debugRingSets
        await sleep(1.0)
        row("K5 · the ring lists are set only on a change (not once a frame): none in 1 s at rest", v.debugRingSets == setsAfter && (outline || setsAfter > sets0),   // Outline: emphasis, no ring list to set
            "sets \(sets0) → \(setsAfter) over 5 moves → \(v.debugRingSets) after 1 s")

        // K6 — from a router focus
        c.keyCursor = MapKeyCursor(); v.setKeyCursorRing(nil)
        let vis = (0..<lib.count).filter(onView)
        let F = vis.first { $0 != nearestCentre() } ?? 0
        router.focusedHighlightNodeID = lib.ids[F]; await sleep(0.2)
        v.mapKeyRight(); await settleGlide()
        row("K6 · no cursor and a router focus (search / citation): the arrow starts on that orb and clears the focus",
            cursorSlot() == F && router.focusedHighlightNodeID == nil, "cursor \(cursorSlot() ?? -1) · focus orb \(F) · router focus \(short(router.focusedHighlightNodeID))")

        // K7 — Return → card; Return again → the entry; back
        await reset()
        let R = cursorSlot() ?? F
        v.mapKeyReturn(); await sleep(0.5)
        let card1 = c.canvasState?.cardedNodeID
        v.mapKeyReturn()
        for _ in 0..<20 where !store.isInDetailView { await sleep(0.1) }
        await sleep(0.4)
        let entry = store.isInDetailView, openID = router.openEntryID
        let opens = MacSelLog.lines.filter { $0.hasPrefix("open ") }.suffix(2)
        row("K7 · Return: the card on the cursor's orb; Return again: its entry", card1 == lib.ids[R] && entry && openID == lib.ids[R],
            "card \(short(card1)) (cursor \(short(lib.ids[R]))) · entry \(entry) \(short(openID)) · log \(opens.map { $0.prefix(34) })")
        router.perform(.back)
        for _ in 0..<30 where store.isInDetailView || !v.isFirstResponder { await sleep(0.2) }
        await sleep(0.5)
        row("K7b · back from the entry: the Map holds the keys again", !store.isInDetailView && v.isFirstResponder, "detail \(store.isInDetailView) · keys \(v.isFirstResponder)")
        // 6.6 (window H finding 2) — back from the entry no card is open: Return's entry path clears the card as the card's own
        // tap does (`MapFocalOverlay`'s onTapGesture, shared with Today: `pendingNavigationNodeID` then `cardedNodeID = nil`)
        info("K7b · after back: card \(short(c.canvasState?.cardedNodeID)) (Today's card tap clears it the same way) · cursor \(short(c.keyCursor.id))")

        // K8 — Space → the mode on + selected; Space → deselected (the mode stays)
        await reset()
        if cursorSlot() == nil || !onView(cursorSlot()!) { c.keyCursor = MapKeyCursor(); v.mapKeyRight(); await settleGlide() }
        let S = cursorSlot() ?? 0
        v.mapKeySpace(); await sleep(0.3)
        let s1 = selection.selected, on1 = selection.isActive, via1 = lastVia()
        v.mapKeySpace(); await sleep(0.3)
        row("K8 · Space outside the mode: the mode on with the cursor's orb; Space again: deselected, the mode stays",
            on1 && s1 == [lib.ids[S]] && via1 == "space" && selection.isActive && selection.count == 0,
            "first {\(s1.map { short($0) }.joined(separator: ","))} mode \(on1) via \(via1) · then \(selection.count) mode \(selection.isActive)")

        // K9 — ⇧→ ⇧→: rangeBase ∪ the box from the anchor (brute force over the drawn instances)
        await reset()
        func drawnDisc(_ id: String) -> (centre: CGPoint, radius: CGFloat)? {
            guard let i = lib.index[id], let o = v.renderer.drawnCPU(slot: i), o.p2.x > 0 else { return nil }
            let cam = max(m.camera.scale, 0.0001)
            return (m.camera.worldToView(CGPoint(x: CGFloat(o.p0.x), y: CGFloat(o.p0.y))), CGFloat(o.p0.z * o.p0.w) / cam)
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
        c.keyCursor = MapKeyCursor(); v.mapKeyRight(); await settleGlide()   // a plain arrow: the anchor = the cursor
        let A = cursorSlot() ?? 0
        let want9a = brute(lib.ids[A], lib.ids[oracleNext(A, .right)])
        v.mapKeyShiftRight()
        let got9a = selection.selected
        await sleep(0.3)
        let via9 = lastVia()
        await settleGlide(); await sleep(0.2)
        let B = cursorSlot() ?? 0
        let want9b = brute(lib.ids[A], lib.ids[oracleNext(B, .right)])
        v.mapKeyShiftRight()
        let got9b = selection.selected
        await settleGlide()
        row("K9 · → then ⇧→ ⇧→: the mode on with the box from the anchor to the cursor (stage 4's ⇧-click rule), each time",
            selection.isActive && got9a == want9a && got9b == want9b && got9b.contains(lib.ids[A]) && via9 == "arrow",
            "first \(got9a.count) (brute \(want9a.count), differ \(got9a.symmetricDifference(want9a).count)) · second \(got9b.count) (brute \(want9b.count), differ \(got9b.symmetricDifference(want9b).count)) · via \(via9)")

        // K10 — the follow glide: an off-inset target → a glide whose end puts the disc inside the inset (±1 pt); a near one → none
        await reset()
        let inset = MapController.keyCursorInset(size)
        func inside(_ i: Int, _ tol: CGFloat) -> Bool {
            guard let d = m.drawnDisc(slot: i) else { return false }
            return d.centre.x - d.radius >= inset.minX - tol && d.centre.x + d.radius <= inset.maxX + tol
                && d.centre.y - d.radius >= inset.minY - tol && d.centre.y + d.radius <= inset.maxY + tol
        }
        var farCase: (Int, MapArrow, Int)?, nearCase: (Int, MapArrow, Int)?
        for s in (0..<lib.count).filter(onView) where inside(s, 0) {
            for a in MapArrow.allCases {
                let t = oracleNext(s, a)
                guard t != s else { continue }
                if farCase == nil, !inside(t, 0), m.drawnDisc(slot: t) != nil { farCase = (s, a, t) }
                if nearCase == nil, inside(t, -2) { nearCase = (s, a, t) }
            }
            if farCase != nil && nearCase != nil { break }
        }
        func press(_ a: MapArrow) { switch a { case .down: v.mapKeyDown(); case .left: v.mapKeyLeft(); case .up: v.mapKeyUp(); case .right: v.mapKeyRight() } }
        if let (s, a, t) = farCase {
            c.keyCursor = MapKeyCursor(id: lib.ids[s], shown: true)
            let d0 = m.drawnDisc(slot: t), cam0 = m.camera.position
            press(a)
            let glides = m.camera.hasTween(MapController.keyCursorGlideKey)
            await settleGlide()
            let d = m.drawnDisc(slot: t)
            row("K10 · an arrow to an orb outside the inset view: a glide, and at its end the disc is inside the inset (±1 pt)",
                glides && cursorSlot() == t && inside(t, 1),
                String(format: "glide %@ · cursor %d (want %d) · disc (%.1f, %.1f) r %.1f · inset (%.0f, %.0f)–(%.0f, %.0f)", glides ? "yes" : "no",
                       cursorSlot() ?? -1, t, d?.centre.x ?? 0, d?.centre.y ?? 0, d?.radius ?? 0, inset.minX, inset.minY, inset.maxX, inset.maxY)
                + String(format: " · at the press (%.1f, %.1f) r %.1f · camera (%.1f, %.1f) → (%.1f, %.1f) · scale %.3f", d0?.centre.x ?? 0, d0?.centre.y ?? 0, d0?.radius ?? 0, cam0.x, cam0.y, m.camera.position.x, m.camera.position.y, m.camera.scale))
        } else { row("K10 · an off-inset target found", false, "none at this framing") }
        if let (s, a, t) = nearCase {
            let cam = m.camera.position
            c.keyCursor = MapKeyCursor(id: lib.ids[s], shown: true)
            press(a)
            row("K10b · an arrow to an orb inside the inset: no glide, the camera stays", cursorSlot() == t && !m.camera.hasTween(MapController.keyCursorGlideKey) && m.camera.position == cam,
                "cursor \(cursorSlot() ?? -1) (want \(t)) · glide \(m.camera.hasTween(MapController.keyCursorGlideKey))")
        } else { row("K10b · a near target found", false, "none") }

        // K11 — the card open + →: the card hops to the new orb
        await reset()
        if let (s, a, t) = nearCase {
            c.keyCursor = MapKeyCursor(id: lib.ids[s], shown: true)
            v.mapKeyReturn(); await sleep(0.5)
            let card0 = c.canvasState?.cardedNodeID
            press(a); await sleep(0.5)
            row("K11 · with the card open, an arrow moves the cursor and the card hops to it (no glide)",
                card0 == lib.ids[s] && c.canvasState?.cardedNodeID == lib.ids[t] && cursorSlot() == t,
                "card \(short(card0)) → \(short(c.canvasState?.cardedNodeID)) · want \(short(lib.ids[t])) · cursor \(cursorSlot() ?? -1)")
        }

        // K12 — VoiceOver's "Open" twice (Return's rule): the card, then the entry
        await reset()
        let els = (v.accessibilityElements ?? []).compactMap { $0 as? MapAXOrb }
        if let e = els.first, let open = e.accessibilityCustomActions?.first(where: { $0.name == "Open" }), let hdl = open.actionHandler {
            _ = hdl(open); await sleep(0.5)
            let cardAX = c.canvasState?.cardedNodeID
            _ = hdl(open)
            for _ in 0..<20 where !store.isInDetailView { await sleep(0.1) }
            await sleep(0.3)
            row("K12 · VoiceOver's \"Open\": the card; a second \"Open\": the entry (Return's rule)", cardAX == e.id && store.isInDetailView && router.openEntryID == e.id,
                "card \(short(cardAX)) · entry \(store.isInDetailView) \(short(router.openEntryID)) · orb \(short(e.id))")
            router.perform(.back)
            for _ in 0..<30 where store.isInDetailView || !v.isFirstResponder { await sleep(0.2) }
            await sleep(0.5)
        } else { row("K12 · an orb element with \"Open\"", false, "\(els.count) orb elements") }

        // K13 — a click moves the cursor (hidden, no ring); a click on empty ground forgets it
        await reset()
        if let Z = (0..<lib.count).filter(onView).first(where: { i in m.drawnDisc(slot: i).map { m.hitTest(view: $0.centre) == lib.ids[i] && bounds.insetBy(dx: 40, dy: 40).contains($0.centre) } ?? false }) {
            c.keyCursor = MapKeyCursor(); v.mapKeyRight(); await sleep(0.2)
            c.click(atView: m.drawnDisc(slot: Z)!.centre, modifiers: []); await sleep(0.4)
            let movedHidden = c.keyCursor.id == lib.ids[Z] && !c.keyCursor.shown && v.cursorRingID == nil
            c.canvasState?.cardedNodeID = nil; await sleep(0.5)
            c.click(atView: emptyPoint() ?? E, modifiers: []); await sleep(0.3)   // the ground now (the camera has moved since K1)
            row("K13 · a click on an orb moves the cursor there, hidden (no ring); a click on empty ground forgets it", movedHidden && c.keyCursor.id == nil,
                "after the orb click \(movedHidden) · after the empty click \(short(c.keyCursor.id))")
        }
        // K14 — 6.6: a held → (key repeat ~85 ms) through the key handler with the follow glide live: the walk only goes
        // right (each press's orb lies to the right of the last on the world's x), visits no orb twice, and never falls back
        // to "the orb nearest the centre" while a cursor exists. Logged per press: the cursor's orb, its disc and its on-view
        // test (this file's own `onView`), whether the follow glide was in flight, and where it went. The frames come from the
        // display link when it ticks; when it does not (display asleep) the test calls the view's own frame at 120 Hz.
        await reset()
        h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h); h.proofEnd()
        await sleep(0.5)
        do {
            let t0 = v.ticks; c.renderer?.wakeFromRest("k14"); await sleep(0.1)
            let linkLive = v.ticks > t0
            func advance(_ seconds: Double) async {
                if linkLive { await sleep(seconds); return }
                let n = Int((seconds * 120).rounded())
                for _ in 0..<n { v.frame(now: CACurrentMediaTime()); await sleep(1.0 / 120) }
            }
            c.keyCursor = MapKeyCursor(); v.setKeyCursorRing(nil)
            v.mapKeyRight(); await advance(0.085)
            var visited: [Int] = cursorSlot().map { [$0] } ?? []
            var log: [String] = [], back = 0, revisit = 0, offView = 0, fellBack = 0
            for p in 1...40 {
                guard let s = cursorSlot() else { log.append("#\(p) no cursor"); break }
                let d = m.drawnDisc(slot: s)
                let ov = onView(s), glide = m.camera.hasTween(MapController.keyCursorGlideKey)
                let nc = nearestCentre()
                let xs = m.orbs.placePoint(s).x
                v.mapKeyRight()
                let t = cursorSlot() ?? -1
                if !ov { offView += 1 }
                if t != s {
                    let xt = t >= 0 ? m.orbs.placePoint(t).x : xs
                    if xt <= xs { back += 1 }
                    if visited.contains(t) { revisit += 1 }
                    if t == nc, !ov { fellBack += 1 }
                    visited.append(t)
                    log.append(String(format: "#%d %d→%d onView %@ glide %@ disc (%.0f,%.0f) r %.0f%@", p, s, t, ov ? "Y" : "N", glide ? "Y" : "n",
                                      d?.centre.x ?? -1, d?.centre.y ?? -1, d?.radius ?? -1, xt <= xs ? " BACK" : ""))
                }
                await advance(0.085)
            }
            info("K14 · link \(linkLive ? "live" : "not ticking: frames called at 120 Hz") · walk \(visited.map(String.init).joined(separator: " → "))")
            for l in log where l.contains("onView N") || l.contains("BACK") { info("K14 · " + l) }
            row("K14 · a held → at ~85 ms with the follow glide live: only rightward, no orb twice, never back to the centre's orb while a cursor exists",
                back == 0 && revisit == 0 && fellBack == 0 && visited.count >= 6,
                "\(visited.count) orbs · back \(back) · revisits \(revisit) · fell back to the centre's orb \(fellBack) · presses with the cursor's orb off the view \(offView)")
            await settleGlide()
        }
        // K15 — 6.7 (review L3): the card open, then ⇧→ ×4 (the Select mode turns on; the card stays) and → ×4 (the mode on: no hop).
        // The card holds the camera, so the cursor walks among the orbs on the view: each press = the cone rule over the orbs on
        // the view (this file's oracle and `onView`), never off the view, only rightward, no orb twice
        await reset()
        h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h); h.proofEnd()
        await sleep(0.5)
        do {
            c.keyCursor = MapKeyCursor(); v.setKeyCursorRing(nil)
            v.mapKeyRight(); await settleGlide()
            v.mapKeyReturn(); await sleep(0.8)
            let card0 = c.canvasState?.cardedNodeID
            var walk: [Int] = cursorSlot().map { [$0] } ?? [], back = 0, revisit = 0, off = 0, log: [String] = [], cardModeSeen = false, oracleOff = 0
            for p in 1...8 {
                guard let s = cursorSlot() else { break }
                let xs = m.orbs.placePoint(s).x
                let want = oracle(from(s), .right, cands(except: s).filter { onView($0.0) }) ?? s
                if p <= 4 { v.mapKeyShiftRight() } else { v.mapKeyRight() }
                await settleGlide(); await sleep(0.15)
                if selection.isActive && c.canvasState?.cardedNodeID != nil { cardModeSeen = true }
                if cursorSlot() != want { oracleOff += 1 }
                guard let t = cursorSlot(), t != s else { log.append("#\(p) nothing ahead on the view"); continue }
                let xt = m.orbs.placePoint(t).x, ov = onView(t)
                if xt <= xs { back += 1 }
                if walk.contains(t) { revisit += 1 }
                if !ov { off += 1 }
                walk.append(t)
                log.append("#\(p)\(p <= 4 ? "⇧" : "")→ \(s)→\(t) onView \(ov ? "Y" : "N")\(xt <= xs ? " BACK" : "")")
            }
            info("K15 · card \(short(card0)) · card open with the mode on: \(cardModeSeen) · " + log.joined(separator: " · "))
            row("K15 · the card open + ⇧→ ×4, → ×4 (the mode on, the card kept, the camera held by it): each press = the cone rule over the orbs on the view; never off the view, only rightward, no orb twice",
                card0 != nil && cardModeSeen && oracleOff == 0 && back == 0 && revisit == 0 && off == 0 && walk.count >= 3,
                "\(walk.count) orbs · off the oracle \(oracleOff) · back \(back) · revisits \(revisit) · cursor off the view after a press \(off) · card + mode \(cardModeSeen)")
        }
        await reset()
        let marks = MacSelLog.lines.filter { $0.hasPrefix("cursor ") }
        info("MacSelLog: \(marks.count) cursor lines; last \(marks.last ?? "-")")
        return MapNewMapSelfTest.head("MapKeysSelfTest", lines)
    }

}
#endif
