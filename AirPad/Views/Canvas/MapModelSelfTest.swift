import Foundation
import CoreGraphics
import QuartzCore

#if DEBUG
/// 2d · stage 1 · 1.11 — `-MapModelSelfTest` (with `-OpenMap`; DEBUG): the MapModel on its own, off the live Map.
/// Copies the live Map's library (the Sample Library, ~210 orbs) into fresh models and checks:
///   1. **step timing** — the model's per-frame maths in today's frame order (`MapModelSelfTest.step`: growing, push-apart,
///      card, pills, glides, bodies, hover; no SpriteKit) over a pan / zoom path with a card open part of the way, at the
///      library's size and at 5,235 orbs (the library tiled as `-MapSyntheticEntries 5235` tiles it). Bars (design §2e):
///      p50 and p95 ≤ 0.3 ms at ~210–262 orbs, ≤ 1.5 ms at 5,235. CPU-sensitive: run it alone, on power.
///   2. **replay equal** — the same path run twice in-process on fresh models: every frame's outputs bit-identical.
///   3. **hit-test table** — a hand-built library (overlapping and lone orbs): centres, edges, overlaps, ties, empty space.
///   4. **projection round trip** — world → view → world ≤ 1e-9 at several scales and view sizes.
@MainActor
enum MapModelSelfTest {
    static func run() async -> String {
        guard let scene = CorpusPhysicsScene.debugCurrent, !scene.model.library.isEmpty else {
            return "[MapModelSelfTest] FAIL — no Map library"
        }
        var lines: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String) { lines.append("\(ok ? "PASS" : "FAIL") \(name) — \(detail)"); if !ok { fails += 1 } }
        func info(_ s: String) { lines.append("INFO " + s) }
        let base = scene.model.library
        let viewSize = CGSize(width: 967, height: 800)   // the proof's Mac Map
        info("library \(base.count) orbs · \(base.labels.count) regions · build \(buildKind)")

        // 1 + 2 — timing and replay, at the library's size and at 5,235.
        var baseHashes: [UInt64] = []
        for (label, lib, bar) in [("\(base.count)", base, 0.3), ("5235", tiled(base, to: 5235), 1.5)] {
            let a = runPath(lib, viewSize: viewSize)   // also the warm-up
            let b = runPath(lib, viewSize: viewSize)
            if lib.count == base.count { baseHashes = b.hashes }
            let diff = zip(a.hashes, b.hashes).enumerated().first { $0.element.0 != $0.element.1 }?.offset
            row("replay equal at \(lib.count) orbs", diff == nil && a.hashes.count == b.hashes.count,
                diff.map { "first differing frame \($0)" } ?? "\(a.hashes.count) frames bit-identical (places, scales, sizes, fades, alphas, pills, card, hover)")
            let t = b.times.sorted(), p50 = t[t.count / 2] * 1000, p95 = t[Int(Double(t.count) * 0.95)] * 1000
            let mean = t.reduce(0, +) / Double(t.count) * 1000, mx = (t.last ?? 0) * 1000
            let detail = String(format: "p50 %.3f ms · p95 %.3f ms · mean %.3f · max %.3f · %d frames (orbs off home, max %d)", p50, p95, mean, mx, t.count, b.maxBand)
            if _isDebugAssertConfiguration() {
                // The bar is for optimized code; an -Onone build reports the numbers only (build Debug with
                // SWIFT_OPTIMIZATION_LEVEL=-O for the gated run, alone, on power).
                info("step at \(label) orbs (bar \(bar) ms applies to -O; this build is -Onone) — " + detail)
            } else {
                row("step at \(label) orbs ≤ \(bar) ms (p50, p95)", p50 <= bar && p95 <= bar, detail)
            }
            if lib.count <= 300, p50 > 1 { info("★ STOP LINE (design §4): step > 1 ms at \(lib.count) orbs") }
        }

        // The replay check's positive control: one orb's home moved by 0.001 pt must change the frames.
        var nudged = base; nudged.home[nudged.count / 2].x += 0.001
        let nh = runPath(nudged, viewSize: viewSize).hashes
        let firstDiff = zip(baseHashes, nh).enumerated().first { $0.element.0 != $0.element.1 }?.offset
        row("replay control: one home moved 0.001 pt is seen", firstDiff != nil,
            firstDiff.map { "frames differ from frame \($0)" } ?? "no frame differs (the hash is blind)")

        // 3 — hit-test table on a hand-built library.
        var tiny = MapLibrary(ids: ["A", "B", "C"])
        for (id, x, y, r) in [("A", 0.0, 0.0, 30.0), ("B", 50.0, 0.0, 30.0), ("C", 200.0, 200.0, 10.0)] {
            let i = tiny.index[id]!; tiny.home[i] = SIMD2(x, y); tiny.radius[i] = r; tiny.restingScale[i] = 1
        }
        let tm = MapModel(); tm.sync(tiny)
        let cases: [(String, CGPoint, String?)] = [
            ("centre A", CGPoint(x: 0, y: 0), "A"), ("centre B", CGPoint(x: 50, y: 0), "B"), ("centre C", CGPoint(x: 200, y: 200), "C"),
            ("A's left edge inside", CGPoint(x: -29.9, y: 0), "A"), ("A's left edge outside", CGPoint(x: -30.1, y: 0), nil),
            ("A's top edge inside", CGPoint(x: 0, y: 29.9), "A"), ("A's corner (box)", CGPoint(x: -29.9, y: 29.9), "A"),
            ("B's right edge inside", CGPoint(x: 79.9, y: 0), "B"), ("B's right edge outside", CGPoint(x: 80.1, y: 0), nil),
            ("C's edge inside", CGPoint(x: 209.9, y: 200), "C"), ("C's edge outside", CGPoint(x: 210.1, y: 200), nil),
            ("overlap nearer A", CGPoint(x: 24, y: 0), "A"), ("overlap nearer B", CGPoint(x: 26, y: 0), "B"),
            ("A's right edge in B's box: nearer B", CGPoint(x: 29.9, y: 0), "B"),
            ("overlap tie → first in order", CGPoint(x: 25, y: 10), "A"),
            ("empty between", CGPoint(x: 100, y: 100), nil), ("empty far", CGPoint(x: 1e6, y: -1e6), nil),
        ]
        var bad: [String] = []
        for (name, p, want) in cases where tm.hitTest(world: p) != want { bad.append("\(name): got \(tm.hitTest(world: p) ?? "nil") want \(want ?? "nil")") }
        // Through the view: camera on A at zoom 2 in a 800 × 600 view.
        tm.camera.viewSize = SIMD2(800, 600); tm.camera.position = .zero; tm.camera.scale = 2
        let viewCases: [(String, CGPoint, String?)] = [
            ("view: A's centre", CGPoint(x: 400, y: 300), "A"), ("view: B's centre", CGPoint(x: 425, y: 300), "B"),
            ("view: above A (y flipped)", CGPoint(x: 400, y: 300 - 14.9), "A"), ("view: past A's top", CGPoint(x: 400, y: 300 - 15.1), nil),
            ("view: C", CGPoint(x: 500, y: 200), "C"), ("view: empty", CGPoint(x: 700, y: 550), nil),
        ]
        for (name, p, want) in viewCases where tm.hitTest(view: p) != want { bad.append("\(name): got \(tm.hitTest(view: p) ?? "nil") want \(want ?? "nil")") }
        row("hit-test table", bad.isEmpty, bad.isEmpty ? "\(cases.count + viewCases.count) cases (centres, edges in / out, box corner, overlaps, tie, empty, through the view)" : bad.joined(separator: "; "))
        // And every Sample orb at rest: a click on its centre hits it, or an orb whose centre is no farther (a coincident one).
        let lm = MapModel(); lm.sync(base); lm.camera.viewSize = SIMD2(Double(viewSize.width), Double(viewSize.height))
        lm.camera.position = CGPoint(x: base.panBoundsCentre.x, y: base.panBoundsCentre.y); lm.camera.scale = 1
        var miss = 0
        for (i, id) in base.ids.enumerated() {
            let c = lm.orbs.placePoint(i)
            if lm.hitTest(view: lm.camera.worldToView(c)) != id, let got = lm.hitTest(view: lm.camera.worldToView(c)), let j = base.index[got] {
                let q = lm.orbs.placePoint(j)
                if hypot(q.x - c.x, q.y - c.y) > 1e-6 { miss += 1 }
            }
        }
        row("hit-test: every library orb's centre hits it", miss == 0, "\(base.count) orbs, \(miss) misses")

        // 4 — projection round trip.
        var worst = 0.0, n = 0
        var rng = SplitMix(seed: 0x2d11)
        for scale in [0.05, 0.3, 0.75, 1, 2.5, 4, 10, 40] {
            for size in [SIMD2<Double>(393, 852), SIMD2(967, 800), SIMD2(1316, 840), SIMD2(2560, 1440)] {
                var cam = MapCamera(); cam.viewSize = size
                cam.position = CGPoint(x: rng.unit() * 6000 - 3000, y: rng.unit() * 6000 - 3000); cam.scale = CGFloat(scale)
                for _ in 0..<50 {
                    let p = CGPoint(x: rng.unit() * 20000 - 10000, y: rng.unit() * 20000 - 10000)
                    let q = cam.viewToWorld(cam.worldToView(p))
                    worst = max(worst, abs(q.x - p.x), abs(q.y - p.y)); n += 1
                    let v = CGPoint(x: rng.unit() * size.x, y: rng.unit() * size.y)
                    let w = cam.worldToView(cam.viewToWorld(v))
                    worst = max(worst, abs(w.x - v.x), abs(w.y - v.y)); n += 1
                }
            }
        }
        row("projection round trip ≤ 1e-9", worst <= 1e-9, String(format: "%d points, 8 scales (0.05–40) × 4 view sizes, worst %.2e pt", n, worst))
        return "[MapModelSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(fails) fail\n" + lines.joined(separator: "\n")
    }

    private static var buildKind: String { _isDebugAssertConfiguration() ? "-Onone (Debug)" : "-O" }

    /// One frame of the model's maths in today's frame order (stage 1 keeps the scene's order: growing, push-apart, card,
    /// pills, then the glides, the bodies' rounding and the hover; the reader's sprite writes are not the model's).
    static func step(_ m: MapModel, now: Double, previous: Double, viewSize: CGSize, carded: String?, movedLastFrame: Bool) -> Bool {
        _ = m.growOrbs(viewSize: viewSize, cardID: m.card.activeID, cardProgress: m.card.progress, force: false)
        let r = m.relaxOrbs(cardOpen: m.card.activeID != nil, movedLastFrame: movedLastFrame, now: { now })
        m.stepCard(MapCardInput(carded: carded, now: now, occlusion: 0, viewSize: viewSize))
        m.stepLabels(viewBounds: CGRect(origin: .zero, size: viewSize), now: now, previous: previous)
        m.advanceCamera(now: now)
        m.advanceOrbTweens(now: now)
        _ = m.takeDirty()
        m.settleBodies()
        m.stepHover(hasView: true, maxOrbDiameter: 96)
        return r.moved
    }

    /// The path: 720 frames at 1/120 s. Pan in at zoom 2.0 → 0.55 across the library's middle (push-apart, titles), a card
    /// open on the orb nearest the centre for 180 frames, a pan at 0.6, then out to 3.5 (everything home).
    private static func runPath(_ lib: MapLibrary, viewSize: CGSize) -> (hashes: [UInt64], times: [Double], maxBand: Int) {
        let m = MapModel()
        m.sync(lib)
        m.camera.viewSize = SIMD2(Double(viewSize.width), Double(viewSize.height))
        let c = CGPoint(x: lib.panBoundsCentre.x, y: lib.panBoundsCentre.y)
        let span = min(lib.panBoundsLimit, 1500)
        var hashes: [UInt64] = [], times: [Double] = []
        hashes.reserveCapacity(720); times.reserveCapacity(720)
        let dt = 1.0 / 120, t0 = 20_000.0
        var moved = false, carded: String?, maxBand = 0
        for k in 0..<720 {
            let u = Double(k)
            let pos: CGPoint, scale: Double
            switch k {
            case 0..<240:
                let e = u / 240; pos = CGPoint(x: c.x - span * 0.5 + span * 0.5 * e, y: c.y + span * 0.2 * (1 - e)); scale = 2.0 + (0.55 - 2.0) * e
            case 240..<420: pos = CGPoint(x: c.x + (u - 240) * 0.4, y: c.y); scale = 0.55
            case 420..<600: let e = (u - 420) / 180; pos = CGPoint(x: c.x + 72 + span * 0.4 * e, y: c.y - span * 0.3 * e); scale = 0.6
            default: let e = (u - 600) / 120; pos = CGPoint(x: c.x + 72 + span * 0.4, y: c.y - span * 0.3); scale = 0.6 + (3.5 - 0.6) * e
            }
            m.camera.position = pos; m.camera.scale = CGFloat(scale)
            if k == 250 {   // the orb nearest the centre gets a card (and the pointer)
                let p = m.camera.position
                carded = lib.ids.indices.min { hypot(lib.home[$0].x - p.x, lib.home[$0].y - p.y) < hypot(lib.home[$1].x - p.x, lib.home[$1].y - p.y) }.map { lib.ids[$0] }
                m.setHover(carded, tagSize: CGSize(width: 120, height: 24))
            }
            if k == 430 { carded = nil; m.setHover(nil, tagSize: nil) }
            let now = t0 + u * dt
            let s = CACurrentMediaTime()
            moved = step(m, now: now, previous: now - dt, viewSize: viewSize, carded: carded, movedLastFrame: moved)
            times.append(CACurrentMediaTime() - s)
            maxBand = max(maxBand, m.orbs.place.indices.reduce(0) { n, i in n + (abs(m.orbs.place[i].x - lib.home[i].x) > 0.05 || abs(m.orbs.place[i].y - lib.home[i].y) > 0.05 ? 1 : 0) })
            hashes.append(frameHash(m))
        }
        return (hashes, times, maxBand)
    }

    /// FNV-1a over every output's bit pattern.
    private static func frameHash(_ m: MapModel) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        @inline(__always) func mix(_ v: UInt64) { h = (h ^ v) &* 0x100000001b3 }
        func d(_ x: Double) { mix(x.bitPattern) }
        let o = m.orbs
        for i in o.place.indices {
            d(o.place[i].x); d(o.place[i].y); d(o.scale[i]); d(o.onScreenDiameter[i] ?? -1); d(o.titleFade[i] ?? -1)
            d(o.alpha[i]); mix(UInt64(o.defocus[i].bitPattern))
        }
        for l in m.labels.out ?? [] { d(Double(l.screenPosition.x)); d(Double(l.screenPosition.y)); d(Double(l.lodAlpha)); d(Double(l.declutterAlpha)) }
        for ch in String(describing: m.card.out).utf8 { mix(UInt64(ch)) }
        d(Double(m.card.progress))
        d(Double(m.hover.ringCentre.x)); d(Double(m.hover.ringCentre.y)); d(Double(m.hover.ringRadius))
        d(Double(m.camera.position.x)); d(Double(m.camera.position.y)); d(Double(m.camera.scale))
        return h
    }

    /// The library tiled into a grid of copies up to `target` orbs, as `-MapSyntheticEntries` tiles the store
    /// (`CorpusPhysicsScene.syntheticLibrary`: copy c at (w·(c mod cols), h·(c div cols)), w / h = the layout's extent ×
    /// 1.08 + 200, ids suffixed "-syn<c>"). The regions stay the source's (as with the launch flag).
    static func tiled(_ src: MapLibrary, to target: Int) -> MapLibrary {
        guard target > src.count, src.count > 0 else { return src }
        let xs = src.home.map(\.x), ys = src.home.map(\.y)
        let w = (xs.max()! - xs.min()!) * 1.08 + 200, h = (ys.max()! - ys.min()!) * 1.08 + 200
        let copies = Int((Double(target - src.count) / Double(src.count)).rounded(.up))
        let cols = Int(Double(copies + 1).squareRoot().rounded(.up))
        var ids = src.ids, from: [(Int, SIMD2<Double>)] = src.ids.indices.map { ($0, .zero) }
        outer: for c in 1...copies {
            let off = SIMD2(w * Double(c % cols), h * Double(c / cols))
            for i in src.ids.indices {
                guard ids.count < target else { break outer }
                ids.append(src.ids[i] + "-syn\(c)"); from.append((i, off))
            }
        }
        var lib = MapLibrary(ids: ids)
        for (k, id) in ids.enumerated() {
            let j = lib.index[id]!, (i, off) = from[k]
            lib.home[j] = src.home[i] + off; lib.radius[j] = src.radius[i]; lib.restingScale[j] = src.restingScale[i]
            lib.targetRadius[j] = src.targetRadius[i]; lib.baseFill[j] = src.baseFill[i]; lib.title[j] = src.title[i]
            lib.isMeta[j] = src.isMeta[i]; lib.isPrivate[j] = src.isPrivate[i]; lib.territorySlot[j] = src.territorySlot[i]
            lib.shadeHex[j] = src.shadeHex[i]
        }
        lib.labels = src.labels
        lib.computePanBounds()
        return lib
    }
}

/// A tiny fixed-seed generator (the round-trip points are the same every run).
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
#endif
