import Foundation
import CoreGraphics
import QuartzCore
import SpriteKit
import Metal
import UIKit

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
        guard let scene = MapHost.debugCurrent, !scene.model.library.isEmpty else {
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
/// 2d · stage 1 · review fix — `-MapPauseSelfTest` (with `-OpenMap`; DEBUG; iPhone and Mac): what a pause does to a glide.
///   Rows (the live Map through the proof harness's clock; a pause = time passing with no frame): a ⌘0 camera glide and a
///   relayout orb glide, paused 1 s and 2 s mid-way, carry on from where they were (the model skips a frame gap over
///   `MapModel.glideGapLimit`, as SpriteKit's actions did); a 0.5 s pause counts in full (as SpriteKit's did); control:
///   with the skip off the 1 s pause jumps the glide to its end.
///   `-MapPauseProbeSpriteKit` adds (INFO):
///   1. **SpriteKit's own answer** (a small SKView of its own, in the key window): a 2 s linear `moveBy` (500 pt/s) is
///      started, then 0.5 s in the run is interrupted for 1 s by: nothing (control), `SKView.isPaused`, `SKScene.isPaused`,
///      or a main-thread stall. Reported: the node's x just before, during and just after, and when the action ended
///      (2.0 s after its start = paused time counted; 3.0 s = excluded). Per frame: `update`'s currentTime gap.
@MainActor
enum MapPauseSelfTest {
    final class ProbeScene: SKScene {
        let node = SKNode()
        var frames: [(t: TimeInterval, x: CGFloat, wall: CFTimeInterval)] = []
        override func didMove(to view: SKView) { if node.parent == nil { addChild(node) } }
        override func update(_ currentTime: TimeInterval) { frames.append((currentTime, node.position.x, CACurrentMediaTime())) }
    }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
    }

    /// One interruption kind → a result line.
    static func probe(_ mode: String, seconds: Double = 1.0, in win: UIWindow) async -> String {
        let v = SKView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
        let s = ProbeScene(size: CGSize(width: 48, height: 48))
        win.addSubview(v)
        v.presentScene(s)
        await sleep(0.4)   // the view runs
        s.node.run(SKAction.moveBy(x: 1000, y: 0, duration: 2.0), withKey: "m")   // linear: 500 pt per s
        let t0 = CACurrentMediaTime()
        await sleep(0.5)
        let xBefore = s.node.position.x, tBefore = CACurrentMediaTime() - t0
        let gapFrom = s.frames.count
        switch mode {
        case "viewPaused": v.isPaused = true; await sleep(seconds)
        case "scenePaused": s.isPaused = true; await sleep(seconds)
        case "stall": usleep(UInt32(seconds * 1e6))
        case "background":   // the script sends the app to the background for `seconds` (another app), then back
            var left = false, back = false
            let o1 = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in left = true }
            let o2 = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in if left { back = true } }
            NSLog("MAPPAUSE-BACKGROUND-NOW %.1f", seconds)
            for _ in 0..<600 where !back { await sleep(0.02) }
            NotificationCenter.default.removeObserver(o1); NotificationCenter.default.removeObserver(o2)
        default: await sleep(seconds)
        }
        let xDuring = s.node.position.x
        switch mode {
        case "viewPaused": v.isPaused = false
        case "scenePaused": s.isPaused = false
        default: break
        }
        let tResume = CACurrentMediaTime() - t0
        await sleep(0.1)
        let xAfter = s.node.position.x, tAfter = CACurrentMediaTime() - t0
        var tEnd = -1.0
        for _ in 0..<800 { if s.node.action(forKey: "m") == nil { tEnd = CACurrentMediaTime() - t0; break }; await sleep(0.01) }
        // The largest frame gap after the interruption began (update's currentTime vs the wall clock).
        var maxGap = 0.0, maxWallGap = 0.0, firstAfter = ""
        let fr = s.frames
        if fr.count > gapFrom + 1 {
            for k in max(gapFrom, 1)..<fr.count {
                let g = fr[k].t - fr[k - 1].t, w = fr[k].wall - fr[k - 1].wall
                if w > maxWallGap {
                    maxWallGap = w; maxGap = g
                    firstAfter = String(format: "x %.1f → %.1f across it", fr[k - 1].x, fr[k].x)
                }
            }
        }
        // The frames around the interruption: wall time and update's currentTime (from the run's start), x.
        let pauseWall = t0 + tBefore, resumeWall = t0 + tResume, ct0 = fr.first { $0.wall >= t0 }?.t ?? 0
        let around = fr.filter { ($0.wall > pauseWall - 0.04 && $0.wall < pauseWall + 0.04) || ($0.wall > resumeWall - 0.04 && $0.wall < resumeWall + 0.08) }
        let trace = around.map { String(format: "%.3f/%.3f:%.1f", $0.wall - t0, $0.t - ct0, $0.x) }.joined(separator: " ")
        let during = fr.filter { $0.wall > pauseWall + 0.05 && $0.wall < resumeWall - 0.05 }.count
        v.presentScene(nil); v.removeFromSuperview()
        return "frames (wall/currentTime s from start : x) " + trace + " · \(during) update calls inside the interruption\n     " + String(format: "%@ %.1f s: x %.1f at %.2f s · %.1f during · %.1f at %.2f s (resumed %.2f s) · action ended %.2f s after start (2.00 + 0 = the interruption counted, 2.00 + its length = excluded) · largest frame gap: wall %.3f s, update's currentTime %.3f s, %@",
                      mode, seconds, xBefore, tBefore, xDuring, xAfter, tAfter, tResume, tEnd, maxWallGap, maxGap, firstAfter)
    }

    static func run() async -> String {
        var lines: [String] = [], fails = 0
        // 2 — the model's glides on the live Map, through the proof harness's clock (deterministic): a pause = time
        // passing with no frame.
        if let scene = MapHost.debugCurrent, !scene.model.library.isEmpty {
            fails += modelRows(scene, into: &lines)
        } else { lines.append("FAIL no Map library"); fails += 1 }
        if ProcessInfo.processInfo.arguments.contains("-MapPauseProbeSpriteKit") {
            lines.append(contentsOf: await spriteKitProbe())
        }
        return "[MapPauseSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(lines.filter { $0.hasPrefix("PASS") }.count) rows pass, \(fails) fail\n"
            + lines.joined(separator: "\n")
    }

    /// One glide on the fixed 1/120 s clock, `frames` frames from its start; `pause` seconds pass (no frame) just before
    /// frame `pauseAt`. Returns the value read after each frame.
    static func glide(_ scene: any MapDebugHooks, start: () -> Void, read: () -> SIMD3<Double>, frames: Int,
                      pauseAt: Int?, pause: Double) -> [SIMD3<Double>] {
        let dt = 1.0 / 120
        scene.proofBegin()
        scene.proofSetCamera(scene.proofPanBounds.centre, scale: 1.5)
        for _ in 0..<60 { scene.proofStep(dt: dt) }
        start()
        var out: [SIMD3<Double>] = []
        for k in 0..<frames {
            if k == pauseAt { MapProofClock.t += pause }
            scene.proofStep(dt: dt)
            out.append(read())
        }
        return out
    }

    static func modelRows(_ scene: any MapDebugHooks, into lines: inout [String]) -> Int {
        var fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String) { lines.append("\(ok ? "PASS" : "FAIL") \(name) — \(detail)"); if !ok { fails += 1 } }
        func fmt(_ v: SIMD3<Double>) -> String { String(format: "(%.2f, %.2f, %.4f)", v.x, v.y, v.z) }
        func maxDiff(_ a: ArraySlice<SIMD3<Double>>, _ b: ArraySlice<SIMD3<Double>>) -> Double {
            zip(a, b).map { max(abs($0.x - $1.x), abs($0.y - $1.y), abs($0.z - $1.z)) }.max() ?? .infinity
        }
        let lib = scene.proofLibrary
        defer {   // the live Map back as it was
            scene.proofBegin()
            scene.proofSync(nodes: lib.nodes, positions: lib.positions, radii: lib.radii, newNodeID: nil)
            for _ in 0..<240 { scene.proofStep(dt: 1.0 / 120) }
            scene.proofEnd()
            MapModel.debugNoGlideGapSkip = false
        }
        // ⌘0: the camera's 0.3 s easeInEaseOut glide (36 frames), interrupted at frame 12.
        let cam: () -> SIMD3<Double> = { SIMD3(Double(scene.model.camera.position.x), Double(scene.model.camera.position.y), Double(scene.model.camera.scale)) }
        let zoomFit = { scene.proofKeyboard(.zoomFit) }
        // The relayout: the first orb (sorted ids) moves 48, −32 (the 1.5 s easeOut glide, 180 frames), interrupted at frame 60.
        let ids = lib.nodes.map(\.id).sorted()
        guard let id = ids.first, let p0 = lib.positions[id] else { row("relayout setup", false, "no orb"); return fails }
        var moved = lib.positions; moved[id] = CanvasPosition(x: p0.x + 48, y: p0.y - 32)
        let orb: () -> SIMD3<Double> = { let p = scene.model.orbPlace(id) ?? .zero; return SIMD3(Double(p.x), Double(p.y), 0) }
        let relayout = { scene.proofSync(nodes: lib.nodes, positions: moved, radii: lib.radii, newNodeID: nil) }
        let back = { scene.proofSync(nodes: lib.nodes, positions: lib.positions, radii: lib.radii, newNodeID: nil); for _ in 0..<240 { scene.proofStep(dt: 1.0 / 120) } }

        let runs: [(String, () -> Void, () -> SIMD3<Double>, Int, Int, () -> Void)] = [
            ("⌘0 camera glide (0.3 s)", zoomFit, cam, 60, 12, {}), ("relayout orb glide (1.5 s)", relayout, orb, 220, 60, back)]
        // Places are Float as SpriteKit stores them: a start time shifted by the gap can move the rounding by an ulp.
        let tol = 0.001
        for (name, start, read, frames, at, reset) in runs {
            MapModel.debugNoGlideGapSkip = false
            let ref = glide(scene, start: start, read: read, frames: frames, pauseAt: nil, pause: 0); reset()
            let end = ref.last!
            for pause in [1.0, 2.0] {
                let r = glide(scene, start: start, read: read, frames: frames, pauseAt: at, pause: pause); reset()
                // The frame across the gap advances no glide; from there on the glide is the reference one frame late.
                let d = maxDiff(r[at...].dropLast(0), ref[(at - 1)...].dropLast(1))
                let jump = maxDiff(r[at...at], r[(at - 1)...(at - 1)])
                row("\(name): a \(pause) s pause at frame \(at) carries on from where it was", d <= tol && r[at] != end,
                    "before the pause \(fmt(r[at - 1])), first frame after \(fmt(r[at])) (moved \(String(format: "%.4f", jump))), +10 frames \(fmt(r[min(at + 10, frames - 1)])), end \(fmt(end)); vs the unpaused glide one frame late: max Δ \(String(format: "%.2g", d))")
            }
            // A short pause (0.5 s) counts in full, as SpriteKit's did: the glide is 60 frames further on.
            let r5 = glide(scene, start: start, read: read, frames: frames, pauseAt: at, pause: 0.5); reset()
            let want = ref[min(at + 60, frames - 1)]
            let d5 = maxDiff(r5[at...at], [want][0...0])
            row("\(name): a 0.5 s pause at frame \(at) counts (as SpriteKit's did)", d5 <= tol,
                "first frame after \(fmt(r5[at])) = the unpaused glide 60 frames on \(fmt(want)) (Δ \(String(format: "%.2g", d5)))")
            // Positive control: the gap skip off, the 1 s pause jumps the glide to its end (the review's finding).
            MapModel.debugNoGlideGapSkip = true
            let rc = glide(scene, start: start, read: read, frames: frames, pauseAt: at, pause: 1.0); reset()
            MapModel.debugNoGlideGapSkip = false
            let dc = maxDiff(rc[at...at], [end][0...0])
            row("\(name): control — skip off, the 1 s pause jumps to the end", dc <= tol,
                "first frame after \(fmt(rc[at])), end \(fmt(end)) (Δ \(String(format: "%.2g", dc)))")
        }
        // 2d · stage 2 fix-ups (review note 4) — the landing ripple's clock (0.55 s, busy while it plays) across a gap: it
        // carries on like the glides (one frame late), so the Map cannot rest with it half-played. Frames it plays for.
        let rip: () -> SIMD3<Double> = { SIMD3(scene.model.ripplePlaying ? 1 : 0, 0, 0) }
        let startRip = { scene.model.startRipple() }
        func playing(_ r: [SIMD3<Double>]) -> Int { r.filter { $0.x > 0 }.count }
        MapModel.debugNoGlideGapSkip = false
        let ripRef = playing(glide(scene, start: startRip, read: rip, frames: 120, pauseAt: nil, pause: 0))
        let ripPaused = playing(glide(scene, start: startRip, read: rip, frames: 120, pauseAt: 10, pause: 1.5))
        row("landing ripple: a 1.5 s pause at frame 10 carries on (one frame late)", ripPaused == ripRef + 1,
            "plays \(ripPaused) frames, unpaused \(ripRef)")
        MapModel.debugNoGlideGapSkip = true
        let ripCtl = playing(glide(scene, start: startRip, read: rip, frames: 120, pauseAt: 10, pause: 1.5))
        MapModel.debugNoGlideGapSkip = false
        row("landing ripple: control — skip off, the pause ends it at once", ripCtl <= 12 && ripCtl < ripRef,
            "plays \(ripCtl) frames (unpaused \(ripRef))")
        return fails
    }

    /// 1 — SpriteKit's own answer (`-MapPauseProbeSpriteKit`).
    static func spriteKitProbe() async -> [String] {
        guard let win = keyWindow else { return ["INFO SpriteKit probe: no window"] }
        var lines: [String] = []
        let cases: [(String, Double)] = [("control", 1.0)]
            + [0.3, 0.5, 0.8, 1.0, 1.0, 1.0, 1.2, 1.5, 2.0, 3.0, 5.0].map { ("viewPaused", $0) }
            + [("scenePaused", 1.0), ("scenePaused", 3.0)]
            + [0.3, 0.5, 0.8, 0.95, 1.05, 1.2, 2.0].map { ("stall", $0) }
            + (ProcessInfo.processInfo.arguments.contains("-MapPauseBackground") ? [("background", 3.0), ("background", 3.0)] : [])
        for (mode, secs) in cases {
            lines.append("INFO SpriteKit " + (await probe(mode, seconds: secs, in: win)))
        }
        return lines
    }
}

extension MapModel {
    /// `MapPauseSelfTest`'s positive control: the scene does not skip long frame gaps (the glides read absolute time).
    static var debugNoGlideGapSkip = false
}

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

/// 2d · stage 2 · 2.2 — `-MapReattachSelfTest` (with `-OpenMap`; DEBUG; iPhone and Mac): today's scene detached from its
/// controller (every orb sprite gone) and attached again builds its sprites from the library and draws exactly what it
/// drew before. Each framing of the proof harness (overview, zoom) is stepped to rest on the harness clock and rendered
/// offscreen (SKRenderer, as `-MapLookStills`) before and after; rows: the sprite counts, the pixels (byte-identical)
/// and the frame's proof record (camera, every orb's place / scale / size / title / alpha, pills, card, hover, busy)
/// identical. Control: the two framings' pixels differ (the comparison sees a difference).
@MainActor
enum MapReattachSelfTest {
    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent, let scene = hooks as? CorpusPhysicsScene, let controller = scene.controller,
              !scene.model.library.isEmpty else { return "[MapReattachSelfTest] FAIL — no Map" }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return "[MapReattachSelfTest] FAIL — no Metal"
        }
        let renderer = SKRenderer(device: device)
        let frs = MapProofHarness.framings(scene)
        let clear = MapProofHarness.groundRGB(dark: !scene.appearanceIsLight)
        let scale = scene.view?.contentScaleFactor ?? 2
        func bytes(_ img: CGImage?) -> [UInt8] {
            guard let img, let d = img.dataProvider?.data, let p = CFDataGetBytePtr(d) else { return [] }
            return Array(UnsafeBufferPointer(start: p, count: CFDataGetLength(d)))
        }
        func capture(_ fr: MapProofHarness.Framing) -> (px: [UInt8], json: String) {
            scene.proofBegin()
            scene.proofSetCamera(fr.position, scale: fr.scale)
            _ = MapProofHarness.stepToRest(scene)
            let img = scene.proofRender(scale: scale, clear: clear, renderer: renderer, device: device, queue: queue)
            let json = MapProofHarness.frameJSON(scene.proofFrame(), ids: true)
            scene.proofEnd()
            return (bytes(img), json)
        }
        var lines: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { fails += 1 }
            lines.append("\(ok ? "PASS" : "FAIL") \(name) — \(detail)")
        }
        // Repeatability control: the same captures twice without a detach (the ground's warp field and its eases carry
        // state across captures; `after` is compared with `before`, taken right after the same sequence).
        let first = frs.map(capture)
        let before = frs.map(capture)
        let orbs = scene.drawnOrbCount
        controller.detach()
        let detached = scene.drawnOrbCount
        try? await Task.sleep(nanoseconds: 300_000_000)   // a few real frames with no orbs
        controller.attach(scene)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let reattached = scene.drawnOrbCount
        row("detach lets every orb sprite go", detached == 0, "\(orbs) → \(detached)")
        row("attach builds one sprite per library slot", reattached == orbs && reattached == scene.model.library.count,
            "\(reattached) sprites, \(scene.model.library.count) slots")
        let after = frs.map(capture)
        for (k, fr) in frs.enumerated() {
            let a = before[k].px, b = after[k].px
            var diff = 0, maxd = 0
            if a.count == b.count { for i in a.indices where a[i] != b[i] { diff += 1; maxd = max(maxd, abs(Int(a[i]) - Int(b[i]))) } }
            row("\(fr.name): pixels identical after re-attach", !a.isEmpty && a.count == b.count && diff == 0,
                "\(a.count) bytes, \(diff) differ (max \(maxd)/255)")
            row("\(fr.name): frame record identical", before[k].json == after[k].json,
                before[k].json == after[k].json ? "\(before[k].json.count) chars" : "differs")
        }
        for (k, fr) in frs.enumerated() {
            let a = first[k].px, b = before[k].px
            let same = a.count == b.count && a == b
            lines.append("INFO \(fr.name): two captures without a detach \(same ? "pixel-identical" : "differ")"
                + " (\(zip(a, b).filter { $0 != $1 }.count) bytes); records \(first[k].json == before[k].json ? "identical" : "differ")")
        }
        if before.count > 1 {
            let a = before[0].px, b = before[1].px
            let differs = a.count != b.count || zip(a, b).contains { $0 != $1 }
            row("control: two framings' pixels differ", differs, differs ? "the comparison sees a change" : "INVALID")
        }
        let rows = lines.filter { !$0.hasPrefix("INFO") }.count
        let head = "[MapReattachSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(rows - fails)/\(rows)"
        return ([head] + lines).joined(separator: "\n")
    }
}
#endif
