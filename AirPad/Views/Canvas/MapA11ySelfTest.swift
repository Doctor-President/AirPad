#if DEBUG
import UIKit

/// 2d · stage 6 · 6.0–6.1 — `-MapA11ySelfTest` (with `-OpenMap -UITestLibraryFresh`; `-MapRenderer new`, or `today` for the
/// controls; Mac + iPhone Simulator; design `sweep-2d/stage6-design.md` §3 batch A). Every oracle is computed here, apart
/// from `MapAXTree` / `accessibilityPlan`: the visible set by brute force on `drawnDisc`, the regions from the library's
/// labels, the pill boxes from `labels.drawn`, the order re-derived.
///   (1) the element set = the model's visible set, exact (zoom framing, overview)
///   (2) every orb frame (container space) = its disc's box ±0.5 pt, clipped, inside the view
///   (3) the headings = the regions with a kept member; a drawn pill's frame = its pill box ±0.5 pt
///   (4) the order: regions by distance from the centre, each followed by its orbs by distance, the unregioned last
///   (5) label = `displayTitle`, value = the region's name; `.selected` after 3 are selected (control: none before)
///   (6) activate → the card on that orb; in the mode → toggled; "Open" → the card (the mode left); "Select" → selected
///   (7) a library over 512 (`-MapSyntheticEntries 5235`): ≤ 512 orbs, the nearest kept, the build's ms (p95 ≤ 3 on -O)
///   (8) rest: a client polling at 5 Hz for 10 s at rest wakes nothing (0 wakes, 0 ticks, 0 builds after the first);
///       control: a pan → builds ≤ 1 a second while it moves (6.5), then exactly 1 after, at the rest; no client → 0 builds
///   (9) the same element object for an id across two rebuilds
///  (10) a pan moves a kept orb's frame with no rebuild (±0.5 pt of its disc)
///  (11) 6.1 — the "Regions" rotor: next from heading k → heading k+1; from an orb in region k → heading k+1; previous;
///       nil at both ends
///  (12) Mac: the AppKit side (what macOS accessibility is handed): the Map's children = the UIKit count; roles INFO;
///       the rotor present (or listed as not bridged)
/// Today (`-MapRenderer today`): the controls: no `mapOrb-` element anywhere; SpriteKit's `node:<id>` elements INFO.
@MainActor
enum MapA11ySelfTest {
    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent else { return "[MapA11ySelfTest] FAIL — no Map" }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let v = hooks as? MapMetalView else {
            // Today: the controls
            await sleep(0.5)
            let ax = MapRevealSelfTest.axElements()
            let orbs = Set(ax.filter { $0.id.hasPrefix("mapOrb-") || $0.id.hasPrefix("mapRegion-") }.map(\.id)).count
            let nodes = Set(ax.filter { $0.label.hasPrefix("node:") || $0.id.hasPrefix("node:") }.map { $0.label + $0.id }).count
            row("Today: no mapOrb- / mapRegion- element (the tree is New's only)", orbs == 0, "\(orbs) found · \(ax.count) labelled elements walked")
            info("Today: SpriteKit's distinct node:<id> elements seen in-process: \(nodes) (sprites \(hooks.proofHomes.count))")
            return MapNewMapSelfTest.head("MapA11ySelfTest", lines)
        }
        guard let c = v.controller, !v.model.library.isEmpty else { return "[MapA11ySelfTest] FAIL — no library" }
        let m = v.model, lib = m.library
        let size = v.viewSize, bounds = CGRect(origin: .zero, size: size), mid = CGPoint(x: bounds.midX, y: bounds.midY)
        let tree = v.axTree
        info("library \(lib.count) · regions \(lib.labels.count) · view \(size) · cap \(MapAXTree.cap)")

        // ---- the oracle (apart from the code under test)
        func discBox(_ i: Int) -> CGRect? {
            guard let d = m.drawnDisc(slot: i) else { return nil }
            return CGRect(x: d.centre.x - d.radius, y: d.centre.y - d.radius, width: 2 * d.radius, height: 2 * d.radius)
        }
        func meets(_ i: Int) -> Bool {   // the disc meets the view (nearest point of the rect within the radius)
            guard let d = m.drawnDisc(slot: i) else { return false }
            let dx = max(bounds.minX - d.centre.x, 0, d.centre.x - bounds.maxX), dy = max(bounds.minY - d.centre.y, 0, d.centre.y - bounds.maxY)
            return dx * dx + dy * dy <= d.radius * d.radius
        }
        func dist(_ i: Int) -> CGFloat { m.drawnDisc(slot: i).map { hypot($0.centre.x - mid.x, $0.centre.y - mid.y) } ?? .infinity }
        var labelOf: [String: Int] = [:]
        for (r, l) in lib.labels.enumerated() { for id in l.memberIDs where labelOf[id] == nil { labelOf[id] = r } }
        func drawnPill(_ key: String) -> CGRect? {
            guard let p = m.labels.drawn.first(where: { $0.key == key }), p.lodAlpha * p.declutterAlpha > 0 else { return nil }
            let w = CGFloat(p.name.count) * RegionLabelPillMetrics.approxGlyphWidth + 2 * RegionLabelPillMetrics.hPad
            let h = max(RegionLabelPillMetrics.fontSize + 2 * RegionLabelPillMetrics.vPad, RegionLabelPillMetrics.minHeight)
            let r = CGRect(x: p.screenPosition.x - w / 2, y: p.screenPosition.y - h / 2, width: w, height: h).intersection(bounds)
            return r.isNull || r.isEmpty ? .zero : r
        }
        /// The expected order as ids ("r:<key>" / "o:<id>").
        func expected() -> [String] {
            let kept = (0..<lib.count).filter(meets).sorted { (dist($0), $0) < (dist($1), $1) }.prefix(MapAXTree.cap)
            var groups: [Int: [Int]] = [:], loose: [Int] = []
            for i in kept { if let r = labelOf[lib.ids[i]] { groups[r, default: []].append(i) } else { loose.append(i) } }
            func headCentre(_ r: Int) -> CGPoint {
                if let p = drawnPill(lib.labels[r].key) { return CGPoint(x: p.midX, y: p.midY) }
                var u = CGRect.null
                for i in groups[r]! { if let b = discBox(i) { u = u.union(b) } }
                let x = u.intersection(bounds)
                return x.isNull ? .zero : CGPoint(x: x.midX, y: x.midY)
            }
            let heads = groups.keys.sorted { a, b in
                let da = hypot(headCentre(a).x - mid.x, headCentre(a).y - mid.y), db = hypot(headCentre(b).x - mid.x, headCentre(b).y - mid.y)
                return da != db ? da < db : a < b
            }
            var out: [String] = []
            for r in heads { out.append("r:" + lib.labels[r].key); out += groups[r]!.map { "o:" + lib.ids[$0] } }
            return out + loose.map { "o:" + lib.ids[$0] }
        }
        func got(_ els: [Any]) -> [String] {
            els.compactMap { ($0 as? MapAXOrb).map { "o:" + $0.id } ?? ($0 as? MapAXRegion).map { "r:" + $0.key } }
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5 && abs(a.maxX - b.maxX) <= 0.5 && abs(a.maxY - b.maxY) <= 0.5
        }

        // ---- rows 1–4 at each framing (the Map at rest, the harness's camera)
        var framings = MapProofHarness.framings(v)
        if lib.count > MapAXTree.cap {   // (7): every orb's home in the view (the harness's overview clamps the zoom at 4)
            let xs = lib.home.map(\.x), ys = lib.home.map(\.y)
            let w = (xs.max()! - xs.min()! + 160) / Double(size.width), h = (ys.max()! - ys.min()! + 160) / Double(size.height)
            framings.insert(MapProofHarness.Framing(name: "all", position: CGPoint(x: (xs.max()! + xs.min()!) / 2, y: (ys.max()! + ys.min()!) / 2),
                                                    scale: CGFloat(max(w, h))), at: 0)
        }
        var lastEls: [Any] = []
        for f in framings.reversed() {   // zoom, then overview
            v.proofBegin(); v.proofSetCamera(f.position, scale: f.scale); _ = MapProofHarness.stepToRest(v); v.proofEnd()
            await sleep(0.6)
            for _ in 0..<20 where !v.restPaused { await sleep(0.1) }
            let els = v.accessibilityElements ?? []
            lastEls = els
            let exp = expected(), have = got(els)
            let expOrbs = Set(exp.filter { $0.hasPrefix("o:") }), haveOrbs = Set(have.filter { $0.hasPrefix("o:") })
            let capped = (0..<lib.count).filter(meets).count > MapAXTree.cap
            row("(1) \(f.name): the orb elements = the model's visible set\(capped ? " (capped: the nearest 512)" : "")", expOrbs == haveOrbs,
                "\(haveOrbs.count) elements · oracle \(expOrbs.count) · missing \(expOrbs.subtracting(haveOrbs).count) · extra \(haveOrbs.subtracting(expOrbs).count)")
            var badFrames = 0, outside = 0, worst: CGFloat = 0
            for case let e as MapAXOrb in els {
                guard let i = lib.index[e.id], let b = discBox(i) else { badFrames += 1; continue }
                let want = b.intersection(bounds), have = e.accessibilityFrameInContainerSpace
                if !near(want, have) { badFrames += 1; worst = max(worst, abs(want.minX - have.minX), abs(want.minY - have.minY)) }
                if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(have) { outside += 1 }
            }
            row("(2) \(f.name): every orb frame = its disc's box clipped (±0.5 pt), inside the view", badFrames == 0 && outside == 0,
                "off \(badFrames) (worst \(String(format: "%.2f", worst)) pt) · outside \(outside)")
            let expHeads = Set(exp.filter { $0.hasPrefix("r:") }), haveHeads = Set(have.filter { $0.hasPrefix("r:") })
            var pillsChecked = 0, pillsOff = 0
            for case let e as MapAXRegion in els {
                if let p = drawnPill(e.key) { pillsChecked += 1; if !near(p, e.accessibilityFrameInContainerSpace) { pillsOff += 1 } }
                if !e.accessibilityTraits.contains(.header) { pillsOff += 1 }
            }
            row("(3) \(f.name): the headings = the regions with a kept orb; drawn pills' frames = their boxes",
                expHeads == haveHeads && pillsOff == 0,
                "\(haveHeads.count) headings · oracle \(expHeads.count) · pills checked \(pillsChecked), off \(pillsOff)")
            let firstDiff = zip(exp, have).enumerated().first { $0.element.0 != $0.element.1 }?.offset
            row("(4) \(f.name): the order (regions by distance, their orbs by distance, unregioned last)", exp == have,
                firstDiff.map { "first difference at \($0): \(exp[$0]) vs \(have[$0])" } ?? "\(have.count) in order")
            if capped {
                let n = haveOrbs.count
                var ms: [Double] = []
                for _ in 0..<20 { tree.debugForceRebuild(v); ms.append(tree.lastBuildMs) }
                ms.sort()
                let p95 = ms[min(ms.count - 1, Int(Double(ms.count) * 0.95))]
                #if DEBUG
                let optimised = !_isDebugAssertConfiguration()
                #endif
                row("(7) \(f.name): a library over 512: ≤ 512 orb elements, the nearest the centre kept", n <= MapAXTree.cap && expOrbs == haveOrbs,
                    "\(n) orb elements of \((0..<lib.count).filter(meets).count) visible")
                let line = String(format: "(7) build ms over 20 rebuilds: p50 %.2f p95 %.2f max %.2f (%@)", ms[ms.count / 2], p95, ms.last!, optimised ? "-O" : "Debug -Onone: INFO")
                if optimised { row(line, p95 <= 3, "bar p95 ≤ 3") } else { info(line) }
            }
        }
        if lib.count > MapAXTree.cap {   // the 5,235 launch: (7), and (11) the rotor when the copies carry regions
            if lib.labels.count > 11 { await rotorRows(v, row: row, info: info) }   // 6.4 — `-MapSyntheticRegions YES`
            return MapNewMapSelfTest.head("MapA11ySelfTest", lines)
        }

        // ---- (5) labels, values, .selected (Mac: Cards' selection on the Map)
        let orbEls = lastEls.compactMap { $0 as? MapAXOrb }
        var labelsOff = 0
        for e in orbEls {
            let i = lib.index[e.id]!
            let region = labelOf[e.id].map { lib.labels[$0].name }
            if e.accessibilityLabel != lib.displayTitle[i] || e.accessibilityValue != region { labelsOff += 1 }
        }
        row("(5) label = the drawn title, value = the region's name", labelsOff == 0 && !orbEls.isEmpty, "\(orbEls.count) orbs · off \(labelsOff)")
        let three = Array(orbEls.prefix(3))
        let selBefore = orbEls.filter { $0.accessibilityTraits.contains(.selected) }.count
        #if targetEnvironment(macCatalyst)
        if m.config.cardsSelection, three.count == 3 {
            for e in three { c.selectToggle(e.id, via: "a11ytest") }
            await sleep(0.2)
            let sel = orbEls.filter { $0.accessibilityTraits.contains(.selected) }.map(\.id)
            row("(5) .selected on the 3 selected orbs only (control: none before)", selBefore == 0 && Set(sel) == Set(three.map(\.id)),
                "before \(selBefore) · after \(sel.count)")
            // (6) in the mode, activate toggles
            let t = three[0]
            _ = t.accessibilityActivate(); await sleep(0.2)
            row("(6) in the mode: activate toggles the orb", v.selection?.isSelected(t.id) == false, "selected after \(v.selection?.isSelected(t.id) ?? false)")
            v.selection?.exit(); await sleep(0.2)
        } else { info("(5)/(6) the selection rows need Cards' selection on the Map (Mac)") }
        #else
        info("(5) .selected: iPhone — the selection mode is entered elsewhere (stage 7); before: \(selBefore) selected")
        #endif
        // ---- (6) activate → the card; "Open"; "Select"
        if let e = orbEls.first {
            v.canvasState?.cardedNodeID = nil; await sleep(0.4)
            _ = e.accessibilityActivate(); await sleep(0.4)
            let carded = v.canvasState?.cardedNodeID
            row("(6) activate → the card on that orb", carded == e.id, "carded \(carded.map { String($0.prefix(8)) } ?? "none") · orb \(e.id.prefix(8))")
            v.canvasState?.cardedNodeID = nil; await sleep(0.6)
            if let open = e.accessibilityCustomActions?.first(where: { $0.name == "Open" }), let h = open.actionHandler {
                _ = h(open); await sleep(0.4)
                row("(6) \"Open\" → the card on that orb", v.canvasState?.cardedNodeID == e.id, "carded \(v.canvasState?.cardedNodeID.map { String($0.prefix(8)) } ?? "none")")
                v.canvasState?.cardedNodeID = nil; await sleep(0.6)
            } else { row("(6) \"Open\" present", false, "actions \(e.accessibilityCustomActions?.map(\.name) ?? [])") }
            #if targetEnvironment(macCatalyst)
            if m.config.cardsSelection, let s = e.accessibilityCustomActions?.first(where: { $0.name == "Select" }), let h = s.actionHandler {
                _ = h(s); await sleep(0.2)
                let on = v.selection?.isActive == true && v.selection?.isSelected(e.id) == true
                row("(6) \"Select\" → the mode on, the orb selected", on, "active \(v.selection?.isActive ?? false) · selected \(v.selection?.isSelected(e.id) ?? false)")
                v.selection?.exit(); await sleep(0.2)
            }
            #endif
        }

        // ---- (9) the same element objects across two rebuilds; (10) frames follow a pan with no rebuild
        do {
            for _ in 0..<20 where !v.restPaused { await sleep(0.1) }
            let a = (v.accessibilityElements ?? []).compactMap { $0 as? MapAXOrb }
            tree.debugForceRebuild(v)
            let b = (v.accessibilityElements ?? []).compactMap { $0 as? MapAXOrb }
            let byID = Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
            let same = a.filter { byID[$0.id] === $0 }.count
            row("(9) an id keeps its element object across a rebuild", same == a.count && !a.isEmpty, "\(same)/\(a.count) the same object")
            if let k = a.first(where: { lib.index[$0.id].map { meets($0) } ?? false }) {
                let b0 = tree.builds
                let cam = m.camera.position, sc = m.camera.scale
                v.proofBegin(); v.proofSetCamera(CGPoint(x: cam.x + 30 * sc, y: cam.y + 20 * sc), scale: sc); v.proofStep(dt: MapProofHarness.dt); v.proofEnd()
                let f = k.accessibilityFrameInContainerSpace, want = discBox(lib.index[k.id]!).map { $0.intersection(bounds) } ?? .zero
                row("(10) a pan moves a kept orb's frame with no rebuild (±0.5 pt)", near(f, want) && tree.builds == b0,
                    String(format: "frame (%.1f, %.1f) want (%.1f, %.1f) · builds +%d", f.minX, f.minY, want.minX, want.minY, tree.builds - b0))
                v.proofBegin(); v.proofSetCamera(cam, scale: sc); v.proofStep(dt: MapProofHarness.dt); v.proofEnd()
            }
        }

        // ---- (11) the "Regions" rotor (6.1)
        await rotorRows(v, row: row, info: info)

        // ---- (8) rest and the polling client (the live link: valid only when the pan's control ticks)
        await restRows(v, c, row: row, info: info)

        #if targetEnvironment(macCatalyst)
        // ---- (12) the AppKit side
        appKitRows(v, row: row, info: info)
        #endif
        return MapNewMapSelfTest.head("MapA11ySelfTest", lines)
    }

    // MARK: (11) the rotor
    static func rotorRows(_ v: MapMetalView, row: (String, Bool, String) -> Void, info: (String) -> Void) async {
        guard let rotor = v.accessibilityCustomRotors?.first(where: { $0.name == "Regions" }) else {
            row("(11) the \"Regions\" rotor is on the Map", false, "rotors \(v.accessibilityCustomRotors?.map(\.name) ?? [])")
            return
        }
        let els = v.accessibilityElements ?? []
        let heads = els.compactMap { $0 as? MapAXRegion }
        guard heads.count >= 2 else { info("(11) fewer than 2 headings here (\(heads.count))"); return }
        func step(_ from: NSObject?, _ dir: UIAccessibilityCustomRotor.Direction) -> NSObject? {
            let p = UIAccessibilityCustomRotorSearchPredicate()
            p.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: from ?? NSObject(), targetRange: nil)
            p.searchDirection = dir
            return rotor.itemSearchBlock(p)?.targetElement as? NSObject
        }
        var ok = 0, bad: [String] = []
        for k in 0..<heads.count {
            let next = step(heads[k], .next), prev = step(heads[k], .previous)
            let wantNext: NSObject? = k + 1 < heads.count ? heads[k + 1] : nil, wantPrev: NSObject? = k > 0 ? heads[k - 1] : nil
            if next === wantNext && prev === wantPrev { ok += 1 } else { bad.append("k\(k)") }
        }
        row("(11) next / previous from each heading → the neighbouring heading; nil at the ends", bad.isEmpty, "\(ok)/\(heads.count) · \(bad.prefix(4))")
        // from an orb in region k → heading k+1 (next) / heading k (previous: the heading before the orb)
        var orbOK = 0, orbBad = 0
        for (i, e) in els.enumerated() where e is MapAXOrb {
            guard let k = heads.lastIndex(where: { h in (els.firstIndex { ($0 as AnyObject) === h } ?? .max) < i }) else { continue }
            let next = step(e as? NSObject, .next), prev = step(e as? NSObject, .previous)
            let wantNext: NSObject? = k + 1 < heads.count ? heads[k + 1] : nil
            if next === wantNext && prev === heads[k] { orbOK += 1 } else { orbBad += 1 }
        }
        row("(11) from an orb in region k: next → heading k+1, previous → heading k", orbBad == 0 && orbOK > 0, "\(orbOK) ok · \(orbBad) off")
        row("(11) the rotor's name", rotor.name == "Regions", rotor.name)
    }

    // MARK: (8) rest
    static func restRows(_ v: MapMetalView, _ c: MapController, row: (String, Bool, String) -> Void, info: (String) -> Void) async {
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let tree = v.axTree
        // the 0-at-rest bar is read with no halo alive (as `-NewMapRestSelfTest`: a fading halo steps the Map every 2 s at rest)
        let halos = v.model.haloIDs
        for id in halos { v.model.clearHalo(id) }
        info("(8) halos cleared first: \(halos.count)")
        for _ in 0..<40 where !v.restPaused { await sleep(0.25) }
        // no client: a pan and the rest after it build nothing
        let b0 = tree.builds, a0 = tree.asks
        c.pointerGestureBegan(.scroll)
        for _ in 0..<60 { c.noteMapInput(.scroll); c.pointerPan(by: CGPoint(x: 2, y: 1)); await sleep(1.0 / 60) }
        c.pointerGestureEnded(.scroll, velocity: nil)
        for _ in 0..<40 where !v.restPaused { await sleep(0.25) }
        await sleep(1.0)
        row("(8) no client: a pan and the rest after it build nothing", tree.builds == b0 && tree.asks == a0,
            "builds +\(tree.builds - b0) · asks +\(tree.asks - a0)")
        // a client at rest: 5 Hz for 10 s
        _ = v.accessibilityElements   // the first ask after the pan: its one build
        await sleep(1.0)
        _ = v.debugTakeWakes()
        let t1 = v.ticks, w1 = v.debugWakeCount, b1 = tree.builds
        for _ in 0..<50 { _ = v.accessibilityElements; (v.accessibilityElements ?? []).forEach { _ = ($0 as? UIAccessibilityElement)?.accessibilityFrame }; await sleep(0.2) }
        row("(8) a client polling at 5 Hz for 10 s at rest: 0 wakes, 0 link ticks, 0 builds", v.ticks == t1 && v.debugWakeCount == w1 && tree.builds == b1,
            "ticks +\(v.ticks - t1) · wakes +\(v.debugWakeCount - w1) \(v.debugTakeWakes()) · builds +\(tree.builds - b1) · rest \(v.restPaused)")
        // control: a pan with the client polling: the link ticks; builds ≤ 1 a second while moving (6.5; was 0.5 s); exactly 1
        // after the motion, made when the Map comes to rest (6.5: the client was served a stale list) and none on the asks after
        let t2 = v.ticks, b2 = tree.builds, s0 = CACurrentMediaTime(), r2 = tree.restBuilds
        c.pointerGestureBegan(.scroll)
        for k in 0..<90 {
            c.noteMapInput(.scroll); c.pointerPan(by: CGPoint(x: -2, y: 1))
            if k % 12 == 0 { _ = v.accessibilityElements }
            await sleep(1.0 / 60)
        }
        c.pointerGestureEnded(.scroll, velocity: nil)
        let moving = CACurrentMediaTime() - s0, movingBuilds = tree.builds - b2, ticks = v.ticks - t2
        let b3 = tree.builds, stale = tree.staleServed
        for _ in 0..<40 where !v.restPaused { await sleep(0.25) }
        let atRest = tree.builds - b3, restMade = tree.restBuilds - r2
        for _ in 0..<10 { _ = v.accessibilityElements; await sleep(0.2) }
        let valid = ticks > 0
        if !valid { info("INVALID-ROW (8) control: the link did not tick during the pan (display asleep?) — the tick rows read 0 by force; wakes and builds still count") }
        row("(8) control: a pan with the client polling: builds ≤ 1 a second while moving, then exactly 1 after, made at the rest",
            Double(movingBuilds) <= ceil(moving / MapAXTree.movingInterval) + 1 && tree.builds - b3 == 1 && (!stale || (restMade == 1 && atRest == 1)),
            String(format: "moving %.1f s: ticks %d, builds %d · stale list served at the end %@ · at the rest: builds %d (rest builds %d) · after rest + 10 asks: builds %d",
                   moving, ticks, movingBuilds, stale ? "yes" : "no", atRest, restMade, tree.builds - b3))
        await reviewRows(v, c, row: row, info: info)
    }

    // MARK: 6.7 — the review's L1, L2, L7 (all oracles here: the visible set by brute force on `drawnDisc`, the regions from
    // the library's labels)
    static func reviewRows(_ v: MapMetalView, _ c: MapController, row: (String, Bool, String) -> Void, info: (String) -> Void) async {
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func rest() async { await sleep(0.3); for _ in 0..<40 where !v.restPaused { await sleep(0.25) }; await sleep(0.2) }
        let tree = v.axTree, m = v.model, lib = m.library
        func visible() -> Set<String> {
            let b = CGRect(origin: .zero, size: v.viewSize)
            return Set((0..<lib.count).filter { i in
                guard let d = m.drawnDisc(slot: i) else { return false }
                let dx = max(b.minX - d.centre.x, 0, d.centre.x - b.maxX), dy = max(b.minY - d.centre.y, 0, d.centre.y - b.maxY)
                return dx * dx + dy * dy <= d.radius * d.radius
            }.map { lib.ids[$0] })
        }
        func listed() -> Set<String> { Set(tree.elements.compactMap { ($0 as? MapAXOrb)?.id }) }   // the last list, NOT an ask
        var labelOf: [String: Int] = [:]
        for (r, l) in lib.labels.enumerated() { for id in l.memberIDs where labelOf[id] == nil { labelOf[id] = r } }
        MapAXTree.debugVoiceOver = true
        defer { MapAXTree.debugVoiceOver = false; tree.debugFocused = nil; tree.debugPosts = [] }

        // (L1a) a build mid-motion (≥ 1 s after the last, so not a stale serve), no ask after it: the final list at the rest
        await rest()
        _ = v.accessibilityElements
        await sleep(1.1)
        let r0 = tree.restBuilds, b0 = tree.builds
        tree.debugPosts = []
        c.pointerGestureBegan(.scroll)
        for k in 0..<60 {
            c.noteMapInput(.scroll); c.pointerPan(by: CGPoint(x: 6, y: -3))
            if k == 20 { _ = v.accessibilityElements }
            await sleep(1.0 / 60)
        }
        c.pointerGestureEnded(.scroll, velocity: nil)
        let midBuilt = tree.builds - b0, stale = tree.staleServed
        await rest()
        let want = visible(), have = listed()
        row("(L1) one ask mid-motion that built (not stale), none after: at the rest the list is rebuilt to the visible set and .layoutChanged is posted",
            midBuilt == 1 && !stale && have == want && tree.restBuilds - r0 == 1 && !tree.debugPosts.isEmpty,
            "builds mid-motion \(midBuilt) (stale \(stale)) · rest builds +\(tree.restBuilds - r0) · list \(have.count) vs visible \(want.count) (missing \(want.subtracting(have).count), extra \(have.subtracting(want).count)) · posts \(tree.debugPosts.count)")

        // (L1b) the Select mode on / off at rest, no ask: a build and a post each time
        #if targetEnvironment(macCatalyst)
        if m.config.cardsSelection, let sel = v.selection {
            _ = v.accessibilityElements; await rest()
            var built: [Int] = [], posted: [Int] = [], key: [Bool] = []
            for on in [true, false] {
                let r = tree.restBuilds; tree.debugPosts = []
                if on { _ = c.enterSelectMode(via: "a11ytest") } else { sel.exit() }
                await rest()
                built.append(tree.restBuilds - r); posted.append(tree.debugPosts.count); key.append(sel.isActive == on)
            }
            row("(L1) the Select mode turned on, then off, at rest with no ask: a build at the rest and a .layoutChanged each time",
                built == [1, 1] && posted == [1, 1] && key == [true, true], "rest builds \(built) · posts \(posted) · mode as set \(key)")
        }
        #endif
        // (L1c) a card opened, then closed, at rest with no ask: a build each time; the card's orb leaves the list while it shows
        if let id = listed().sorted().first(where: { visible().contains($0) }) {
            _ = v.accessibilityElements; await rest()
            var built: [Int] = [], posted: [Int] = []
            let r = tree.restBuilds; tree.debugPosts = []
            // through the orb's "Open" (VoiceOver's path: `openByReturnRule` → `tappedOrb`, which wakes the Map on both platforms;
            // a bare `cardedNodeID` write wakes it only on the Mac, CanvasView: "iPhone: every change comes with a touch")
            if let e = tree.elements.first(where: { ($0 as? MapAXOrb)?.id == id }) as? MapAXOrb,
               let a = e.accessibilityCustomActions?.first(where: { $0.name == "Open" }), let h = a.actionHandler { _ = h(a) }
            else { info("(L1) card row: no \"Open\" on \(id.prefix(8))") }
            await sleep(0.8); await rest()
            built.append(tree.restBuilds - r); posted.append(tree.debugPosts.count)
            let gone = !listed().contains(id), visOK = listed() == visible()
            let r2 = tree.restBuilds; tree.debugPosts = []
            v.canvasState?.cardedNodeID = nil; v.wakeFromRest("card", soft: false)   // the close and the wake its touch / CanvasView brings
            await sleep(0.8); await rest()
            built.append(tree.restBuilds - r2); posted.append(tree.debugPosts.count)
            row("(L1) a card opened, then closed, at rest with no ask: a build at the rest and a .layoutChanged each time; the card's orb out of the list while it shows",
                built == [1, 1] && posted.allSatisfy { $0 >= 1 } && gone && visOK && listed() == visible(),
                "rest builds \(built) · posts \(posted) · card's orb listed while open \(!gone) · list = visible (open) \(visOK), (closed) \(listed() == visible())")
        }

        // (L2) the Select / Deselect action's name follows the orb's state with no ask (Mac: Cards' selection on the Map)
        #if targetEnvironment(macCatalyst)
        if m.config.cardsSelection, let sel = v.selection {
            _ = v.accessibilityElements; await rest()
            let els = tree.elements.compactMap { $0 as? MapAXOrb }
            if els.count >= 2 {
                let e1 = els[0], e2 = els[1]
                func names(_ e: MapAXOrb) -> [String] { e.accessibilityCustomActions?.map(\.name) ?? [] }
                func press(_ e: MapAXOrb, _ n: String) async -> Bool {
                    guard let a = e.accessibilityCustomActions?.first(where: { $0.name == n }), let h = a.actionHandler else { return false }
                    _ = h(a); await sleep(0.3); return true
                }
                var log: [String] = [], ok = true
                func check(_ label: String, _ e: MapAXOrb, _ wantSel: Bool) {
                    let n = names(e), s = sel.isSelected(e.id)
                    let good = s == wantSel && n.contains(wantSel ? "Deselect" : "Select") && !n.contains(wantSel ? "Select" : "Deselect")
                    if !good { ok = false }
                    log.append("\(label): selected \(s) actions \(n)")
                }
                check("before", e1, false)
                ok = await press(e1, "Select") && ok; check("e1 Select", e1, true)
                ok = await press(e2, "Select") && ok; check("e2 Select (mode already on)", e2, true); check("e1", e1, true)
                ok = await press(e1, "Deselect") && ok; check("e1 Deselect", e1, false); check("e2", e2, true)
                sel.exit(); await rest()
                row("(L2) the orb's \"Select\" / \"Deselect\" action is named for its state at every read (no ask between)", ok, log.joined(separator: " · "))
            }
        }
        #endif

        // (L7) .layoutChanged's argument: the focused element when it is still listed; a focused orb that left → the kept orb of
        // its region nearest its place (world), else that region's heading
        await rest()
        _ = v.accessibilityElements
        let cam = m.camera.position, sc = m.camera.scale
        func move(_ dx: CGFloat) async {   // the camera dx view points right (content moves left), at rest, then one ask
            v.proofBegin(); v.proofSetCamera(CGPoint(x: cam.x + dx * sc, y: cam.y), scale: sc); _ = MapProofHarness.stepToRest(v, min: 4, max: 60); v.proofEnd()
            await rest()
            tree.debugPosts = []
            _ = v.accessibilityElements
        }
        let mid = CGPoint(x: v.viewSize.width / 2, y: v.viewSize.height / 2)
        let kept = tree.elements.compactMap { $0 as? MapAXOrb }
        if let f = kept.min(by: { a, b in
            let da = m.drawnDisc(slot: lib.index[a.id]!).map { hypot($0.centre.x - mid.x, $0.centre.y - mid.y) } ?? .infinity
            let db = m.drawnDisc(slot: lib.index[b.id]!).map { hypot($0.centre.x - mid.x, $0.centre.y - mid.y) } ?? .infinity
            return da < db }) {
            tree.debugFocused = f
            await move(160)
            let arg = tree.debugPosts.last ?? nil
            let still = tree.elements.contains { $0 === f }
            row("(L7) the focused orb is still listed after a rest rebuild: .layoutChanged's argument is its element",
                still && !tree.debugPosts.isEmpty && arg === f,
                "posts \(tree.debugPosts.count) · focused still listed \(still) · argument \(arg.map { ($0 as? MapAXOrb)?.id.prefix(8).description ?? "\(type(of: $0))" } ?? "nil") · focused \(f.id.prefix(8))")
        }
        await move(0)
        // the leftmost kept orb with a region that has other kept members, moved off the view's left edge
        let kept2 = tree.elements.compactMap { $0 as? MapAXOrb }
        let cands = kept2.filter { e in labelOf[e.id].map { r in kept2.contains { $0 !== e && labelOf[$0.id] == r } } ?? false }
        if let g = cands.min(by: { (m.drawnDisc(slot: lib.index[$0.id]!)?.centre.x ?? .infinity) < (m.drawnDisc(slot: lib.index[$1.id]!)?.centre.x ?? .infinity) }),
           let gd = m.drawnDisc(slot: lib.index[g.id]!) {
            tree.debugFocused = g
            await move(gd.centre.x + gd.radius + 12)
            let vis = visible(), r = labelOf[g.id]!
            let gp = m.orbs.placePoint(lib.index[g.id]!)
            let same = vis.filter { labelOf[$0] == r }.map { id -> (CGFloat, Int, String) in
                let i = lib.index[id]!, p = m.orbs.placePoint(i); return (hypot(p.x - gp.x, p.y - gp.y), i, id) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            let wantID: String? = same.first?.2
            let wantHead = wantID == nil && vis.contains { labelOf[$0] == r }
            let arg = tree.debugPosts.last ?? nil
            let argID = (arg as? MapAXOrb)?.id, argHead = (arg as? MapAXRegion)?.key
            let ok = !vis.contains(g.id) && !tree.debugPosts.isEmpty
                && (wantID != nil ? argID == wantID : (wantHead ? argHead == lib.labels[r].key : arg == nil))
            row("(L7) the focused orb left the view: the argument is the kept orb of its region nearest its place (else the region's heading)",
                ok, "focused \(g.id.prefix(8)) on the view \(vis.contains(g.id)) · posts \(tree.debugPosts.count) · argument \(argID.map { String($0.prefix(8)) } ?? argHead ?? "nil") · oracle \(wantID.map { String($0.prefix(8)) } ?? (wantHead ? "heading" : "nil")) · same-region kept \(same.count)")
        }
        tree.debugFocused = nil
        v.proofBegin(); v.proofSetCamera(cam, scale: sc); _ = MapProofHarness.stepToRest(v, min: 4, max: 60); v.proofEnd()
        await rest()
    }

    #if targetEnvironment(macCatalyst)
    // MARK: (12) the AppKit side (the bridge's output, in-process)
    static func appKitRows(_ v: MapMetalView, row: (String, Bool, String) -> Void, info: (String) -> Void) {
        let r = MapA11yAppKit.read(identifier: "mapMetal")
        guard let map = r.map else {
            info("(12) AppKit side: not readable in-process (\(r.visited) nodes walked: Catalyst hands UIKit's tree only to an outside AX client, the 6.0 spike) — the Map's children, roles, the heading trait and the \"Regions\" rotor wait for window H's outside walk")
            return
        }
        let ui = (v.accessibilityElements ?? []).count
        row("(12) AppKit side: the Map's children = the UIKit elements", r.children.count == ui, "AppKit \(r.children.count) · UIKit \(ui)")
        let roles = Dictionary(grouping: r.children, by: \.role).mapValues(\.count)
        info("(12) roles: \(roles) · map \(map.role)")
        info("(12) rotors on the Map: \(r.rotors)")
    }
    #endif
}
#endif
