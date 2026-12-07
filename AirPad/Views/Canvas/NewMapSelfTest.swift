#if DEBUG
import UIKit
import SpriteKit
import Metal

// 2d · stage 2 · 2.5–2.6 — the new (Metal) Map's own self-tests and bench (DEBUG; Release-inert). Launched from
// ContentView with `-OpenMap` on the Sample Library scratch:
//   -NewMapGapSelfTest   (2.5, with -MapRenderer new) the pills and the hover ring drawn on their orbs: labelGap / ringGap
//                        0 on the harness clock while the camera pans and zooms; control: a camera move with no new frame
//                        shows the gap (the measurement sees a lag).
//   -NewMapRestSelfTest  (2.6, with -MapRenderer new) the rest rule on the live link: 0 ticks / 0 presents in a 3 s window
//                        from 1 s after a pan; control: the same counters > 0 during the pan, else INVALID.
//   -MapFlipSelfTest     (2.6, with -MapRenderer today) Today → New → Today with a card open mid-glide: camera, card values
//                        and places equal across each flip; today's two framings pixel-identical after the round trip.
//   -NewMapBench         (2.6, with -MapRenderer new) offscreen at T's 1439 × 1027 pt × 2, the 12 pt circle + a zoom sweep
//                        2.0 → 0.55 → 2.0, 600 frames × 2 rounds per case (blur on; blur off with framebufferOnly on / off).

/// 2d · stage 3 · 3.7a — paces a bench at a display rate: each tick starts at the previous tick's start + 1 / hz (not back
/// to back), so the GPU sits in the performance state it picks on screen at 120 Hz (an offscreen bench driven back to back
/// keeps it at a high clock and read the 1439 frame ~3× short). hz 0 = back to back (the old benches). A tick that starts
/// late (the last one ran past its slot) starts at once and is counted.
struct BenchPacer {
    let hz: Double
    private var next = 0.0
    private(set) var late = 0
    init(hz: Double) { self.hz = max(hz, 0) }
    /// `-<key> <hz>` (e.g. `-NewMapBenchPaced 120`); absent = back to back.
    static func fromDefaults(_ key: String) -> BenchPacer { BenchPacer(hz: Double(UserDefaults.standard.string(forKey: key) ?? "") ?? 0) }
    var label: String { hz > 0 ? String(format: "paced %.0f Hz (each tick at the last start + %.3f ms)", hz, 1000 / hz) : "back to back" }
    /// Block until this tick's start (sleep, then spin the last half millisecond).
    mutating func wait() {
        guard hz > 0 else { return }
        let now = CACurrentMediaTime()
        if next == 0 || now >= next { if next != 0 && now > next + 0.0005 { late += 1 }; next = now }
        else {
            if next - now > 0.0007 { Thread.sleep(forTimeInterval: next - now - 0.0005) }
            while CACurrentMediaTime() < next {}
        }
        next += 1 / hz
    }
    /// A buffer's own GPU time: from the later of its start and the previous buffer's end (a buffer the GPU picks up
    /// while the one before it still runs would count the wait as its cost: memory `metal-gpu-timing-traps`).
    static func ownMs(_ cb: MTLCommandBuffer, after prevEnd: CFTimeInterval) -> Double {
        (cb.gpuEndTime - max(cb.gpuStartTime, prevEnd)) * 1000
    }
}

@MainActor
enum MapNewMapSelfTest {
    /// The gap rows are measured on every frame while a self-test asks (else only with the recorder on).
    static var measuringGaps = false

    static func head(_ name: String, _ lines: [String]) -> String {
        let rows = lines.filter { $0.hasPrefix("PASS") || $0.hasPrefix("FAIL") }
        let fails = rows.filter { $0.hasPrefix("FAIL") }.count
        let invalid = lines.contains { $0.hasPrefix("INVALID") }
        let verdict = invalid ? "INVALID" : fails == 0 ? "PASS" : "FAIL"
        return (["[\(name)] \(verdict) — \(rows.count - fails)/\(rows.count)"] + lines).joined(separator: "\n")
    }
    static func f(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }

    // MARK: 2.5 — the pills and the ring on their orbs

    static func runGaps() async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty else {
            return "[NewMapGapSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let m = v.model
        lines.append("INFO config: publishPills \(m.config.publishPills) · pinCardedOrb \(m.config.pinCardedOrb) · pills in the library \(m.library.labels.count) · SwiftUI pills published \(c.canvasState?.territoryLabels.count ?? -1)")
        row("SwiftUI pills off on New", !m.config.publishPills && (c.canvasState?.territoryLabels.isEmpty ?? true),
            "Config.publishPills \(m.config.publishPills), territoryLabels \(c.canvasState?.territoryLabels.count ?? -1)")
        measuringGaps = true
        defer { measuringGaps = false }
        v.proofBegin()
        let fr = MapProofHarness.framings(v)
        guard let overview = fr.first else { v.proofEnd(); return "[NewMapGapSelfTest] FAIL — no framing" }
        // Zoomed out (the pills show) and a hovered orb near the middle.
        v.proofSetCamera(overview.position, scale: max(overview.scale, 1.6))
        _ = MapProofHarness.stepToRest(v, min: 60)
        let size = v.hookSize
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let target = m.library.ids.min { a, b in
            let pa = v.debugOrbViewPoint(a) ?? .zero, pb = v.debugOrbViewPoint(b) ?? .zero
            return hypot(pa.x - mid.x, pa.y - mid.y) < hypot(pb.x - mid.x, pb.y - mid.y)
        }
        if let id = target, let p = v.debugOrbViewPoint(id) { v.proofHover(at: p) }
        v.proofStep(dt: MapProofHarness.dt)
        var worstLabel: CGFloat = 0, worstRing: CGFloat = 0, pillFrames = 0, ringFrames = 0, frames = 0
        var maxPills = 0
        // 240 frames: a pan (a quarter of the view) then a zoom in and out around the middle, the pointer resting.
        for k in 0..<240 {
            if k < 120 { v.proofPan(by: CGPoint(x: 2.5, y: 1.0)) } else { v.proofZoom(by: k < 180 ? 0.985 : 1.015, at: mid) }
            v.proofStep(dt: MapProofHarness.dt)
            let g = v.debugMeasureGaps()
            frames += 1
            if g.pills > 0 { pillFrames += 1; worstLabel = max(worstLabel, g.label); maxPills = max(maxPills, g.pills) }
            if g.ring { ringFrames += 1; worstRing = max(worstRing, g.ringGap) }
        }
        row("labelGap 0 (pills drawn from the frame's own orbs)", pillFrames > 0 && worstLabel <= 0.01,
            "max \(f(worstLabel)) pt over \(pillFrames)/\(frames) frames with pills (up to \(maxPills) pills)")
        row("ringGap 0 (the ring drawn on its orb as drawn)", ringFrames > 0 && worstRing <= 0.01,
            "max \(f(worstRing)) pt over \(ringFrames)/\(frames) frames with the ring")
        // Control: move the camera with no new frame: the measurement must see it (else a 0 above proves nothing).
        v.proofPan(by: CGPoint(x: 12, y: 0))
        c.applyPendingCamera()   // the Mac queues pointer movement until the frame: apply it, no frame
        let g = v.debugMeasureGaps()
        row("control: a 12 pt camera move without a frame shows in both rows", g.label > 5 && (!g.ring || g.ringGap > 5),
            "labelGap \(f(g.label)) pt · ringGap \(g.ring ? f(g.ringGap) : "—") pt")
        v.proofStep(dt: MapProofHarness.dt)
        // The drawn pills: a still of the frame (pills + ring) for the sheet.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("newmapgap")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("pills-\(v.appearanceIsLight ? "light" : "dark").png").path
        let ok = v.debugRenderStill(to: path)
        let drawn = v.debugMeasureGaps()
        row("pills drawn in the Metal pass (a still)", ok && drawn.pills > 0, "\(drawn.pills) pills, still \(ok ? path : "failed")")
        lines.append("INFO blur \(v.renderer.pillBlur ? "on" : "off") · pill font \(MapPillStyle.font.atlasName)")
        v.proofHover(at: nil)
        v.proofEnd()
        return head("NewMapGapSelfTest", lines)
    }

    // MARK: stage 2 fix-ups (builder K) — the day window's three shared bugs, the hover on attach, a detached renderer

    /// `-MapCardHoverSelfTest` (with `-OpenMap`; Today or `-MapRenderer new`; Mac and iPhone), on the harness clock. The
    /// three bugs are older than stage 1 (51211ea7 has them, reproduced headless), so they are fixed behind
    /// `MapModel.Config` flags (on for both Maps since 2d · stage 4 · 4.d, amend d): with a flag on each row asks for the
    /// fix; with it off (Today with DEBUG `-MapTodayOldBugs`, i.e. Today as at 7e4097ab) each row asks for the old
    /// behaviour, which is the positive control (the same measurement sees the bug).
    ///  1. `regrowAfterCard`: an orb's card opens (the camera glides it to the centre) and closes: its on-screen radius
    ///     equals one forced growing pass's (Today: about half of it, until the camera moves).
    ///  2. `hoverTagYieldsToCard`: the pointer on the carded orb shows the ring but no tag (Today: the tag, over the card).
    ///  3. `hoverFollowsCamera`: a 300 pt pan under a still pointer hands the hover to the orb now under it, or none
    ///     (Today: the hover stays on the orb that panned away).
    ///  4. (review note 6, both Maps) detach + attach with an orb hovered: the ring and tag are drawn again.
    ///  5. (review should-fix 2, both Maps) a detached renderer holds no bridge and not the controller's model.
    ///  6. (review should-fix 1, New) three more `MapController`s made and dropped build no pipeline set.
    static func runCardHover() async -> String {
        guard let h = MapHost.debugCurrent, !h.model.library.isEmpty else { return "[MapCardHoverSelfTest] FAIL — no Map" }
        let scene = h as? CorpusPhysicsScene, metal = h as? MapMetalView
        guard let c = scene?.controller ?? metal?.controller else { return "[MapCardHoverSelfTest] FAIL — no controller" }
        let cfg = h.model.config
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func step(_ n: Int) { for _ in 0..<n { h.proofStep(dt: MapProofHarness.dt) } }
        func short(_ id: String?) -> String { id.map { String($0.prefix(8)) } ?? "none" }
        lines.append("INFO \(metal != nil ? "New" : "Today") · regrowAfterCard \(cfg.regrowAfterCard) · hoverTagYieldsToCard \(cfg.hoverTagYieldsToCard) · hoverFollowsCamera \(cfg.hoverFollowsCamera) · view \(h.hookSize)")
        h.proofBegin()
        // The titled orb nearest the layout's centre, 150 pt left of the view's centre at scale 1.185 (the annulus full on).
        let homes = h.proofHomes, titled = h.proofTitledIDs
        let n = CGFloat(max(homes.count, 1))
        let mid = CGPoint(x: homes.values.map(\.x).reduce(0, +) / n, y: homes.values.map(\.y).reduce(0, +) / n)
        guard let x = titled.filter({ homes[$0] != nil }).sorted().min(by: {
            hypot(homes[$0]!.x - mid.x, homes[$0]!.y - mid.y) < hypot(homes[$1]!.x - mid.x, homes[$1]!.y - mid.y) }),
              let hx = homes[x] else { h.proofEnd(); return "[MapCardHoverSelfTest] FAIL — no titled orb" }
        let scale: CGFloat = 1.185
        h.proofSetCamera(CGPoint(x: hx.x + 150 * scale, y: hx.y), scale: scale)
        step(60)
        let r0 = h.debugOrbCircle(x)?.1 ?? -1
        // 1 + 2 — the card opens; the pointer comes to rest on its orb.
        h.proofCard(x); step(150)
        let p = h.debugOrbViewPoint(x) ?? .zero
        h.proofHover(at: p); step(3)
        let ov = h.debugHoverOverlay
        let tagUp = ov?.label != nil
        if cfg.hoverTagYieldsToCard {
            row("2 · no hover tag over the open card (its ring stays)", h.debugHoveredOrbID == x && ov != nil && !tagUp,
                "hovered \(short(h.debugHoveredOrbID)) · ring \(ov != nil) · tag \(ov?.label.map { "\($0)" } ?? "none")")
        } else {
            row("2 · old behaviour (control, -MapTodayOldBugs): the tag shows over the open card", h.debugHoveredOrbID == x && tagUp,
                "hovered \(short(h.debugHoveredOrbID)) · tag \(ov?.label.map { "\($0)" } ?? "none")")
        }
        h.proofHover(at: nil)
        h.proofCard(nil); step(150)
        let r1 = h.debugOrbCircle(x)?.1 ?? -1
        h.model.invalidateGrowing(all: true); step(1)   // one forced growing pass at the same camera
        let r2 = h.debugOrbCircle(x)?.1 ?? -1
        let stuck = abs(r2 - r1) / max(r2, 0.01) > 0.01
        let d1 = "before the card r \(f(r0)) (off centre) · after it closed r \(f(r1)) · one forced growing pass r \(f(r2))"
        if cfg.regrowAfterCard { row("1 · the orb regrows when its card closes", !stuck && r2 > 0, d1) }
        else { row("1 · old behaviour (control, -MapTodayOldBugs): the orb stays small after its card", stuck, d1) }
        // 3 — the pointer rests on the orb, the camera pans 300 pt under it.
        let p3 = h.debugOrbViewPoint(x) ?? .zero
        h.proofHover(at: p3); step(3)
        let before = h.debugHoveredOrbID
        h.proofPan(by: CGPoint(x: 300, y: 0)); step(30)
        let after = h.debugHoveredOrbID
        let q = h.debugOrbViewPoint(x) ?? .zero
        let under = h.model.hitTest(view: p3)
        let ring = h.debugHoverOverlay
        let d3 = "hovered \(short(before)) → after the pan \(short(after)); that orb \(f(hypot(q.x - p3.x, q.y - p3.y))) pt from the pointer; under the pointer now \(short(under)) · ring \(ring.map { "at \(f($0.ringCentre.x)),\(f($0.ringCentre.y))" } ?? "none")"
        if cfg.hoverFollowsCamera {
            let ringOK = under == nil ? ring == nil : ring.map { hypot($0.ringCentre.x - p3.x, $0.ringCentre.y - p3.y) <= $0.ringRadius } ?? false
            row("3 · the hover follows a camera move under a still pointer", before == x && after == under && after != x && ringOK, d3)
        } else {
            row("3 · old behaviour (control, -MapTodayOldBugs): the hover stays on the orb that panned away", before == x && after == x && under != x, d3)
        }
        // 4 — the hover drawn again after detach + attach (pointer on an orb: the one under p3, or x put back under it).
        if h.debugHoveredOrbID == nil { h.proofHover(at: nil); h.proofHover(at: h.debugOrbViewPoint(x) ?? p3) }
        step(2)
        let hovered = h.debugHoveredOrbID
        let r = c.renderer
        c.detach()
        // 5 — a detached renderer writes nothing shared.
        let detachedBridge = scene?.canvasState ?? metal?.canvasState
        let sharedModel = (scene.map { $0.model === c.model } ?? false) || (metal.map { $0.model === c.model } ?? false)
        row("5 · a detached renderer holds no bridge and not the controller's model", detachedBridge == nil && !sharedModel,
            "canvasState \(detachedBridge == nil ? "nil" : "kept") · model \(sharedModel ? "the controller's" : "a throwaway")")
        if let r { c.attach(r) }
        step(2)
        let back = h.debugHoverOverlay
        row("4 · the hover ring is drawn again after detach + attach", hovered != nil && back != nil && h.debugHoveredOrbID == hovered,
            "hovered \(short(hovered)) · after attach: \(short(h.debugHoveredOrbID)), ring \(back != nil)")
        h.proofHover(at: nil)
        h.proofEnd()
        // 6 — the pipeline set is the process's (New only: Today makes none).
        if metal != nil {
            let b0 = MapMetalPipelines.builds
            for _ in 0..<3 { _ = MapController() }
            row("6 · three more MapControllers build no pipeline set (the static one)", b0 == 1 && MapMetalPipelines.builds == 1,
                "builds \(b0) → \(MapMetalPipelines.builds)")
        }
        return head("MapCardHoverSelfTest", lines)
    }

    // MARK: 2.6 — the rest rule on the live link

    static func runRest() async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty else {
            return "[NewMapRestSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        // 2d · stage 4 · 4.1 — the 0-at-rest bar is read with no halo alive (as today's): a fading halo steps the Map once
        // every 2 s at rest (today's rule, now New's too; -MapRingsSelfTest proves that step).
        let halos = v.model.haloIDs
        for id in halos { v.model.clearHalo(id) }
        lines.append("INFO halos cleared before the rest rows: \(halos.count)")
        // 2d · stage 3 · 3.3 — with "Orbs" ≠ Flat, start at the harness's zoom framing, so orbs reveal and their stills
        // fill and land (the fills and the land fade must end in rest too).
        if GoodFlowMapOrbs.current != .flat, let zoom = MapProofHarness.framings(v).first(where: { $0.name == "zoom" }) {
            await sleep(1.0)
            v.proofSetCamera(zoom.position, scale: zoom.scale)
            v.wakeFromRest("proof")
        }
        // Let a launch's glides end first (and, with Good Flow, its fills and land fades).
        for _ in 0..<40 where v.restReason != nil || !v.restPaused { await sleep(0.25) }
        if GoodFlowMapOrbs.current != .flat {
            lines.append("INFO Good Flow: revealed \(v.revealedCount) · stills shown \(v.stillsShownCount) · filled \(v.stills?.filled ?? 0)"
                         + " · fallback \(v.revealFallback.map { "\($0)" } ?? "none")")
        }
        lines.append("INFO before: rest \(v.restPaused) reason \(v.restReason ?? "-") · window \(v.window != nil) · screen \(v.window?.screen.bounds.size ?? .zero)")
        // 1. A pan through the controller (the scroll path): 0.6 s of movement, then the lift (no coast).
        let t0 = v.ticks, p0 = v.presents
        c.pointerGestureBegan(.scroll)
        for _ in 0..<36 {
            c.noteMapInput(.scroll)
            c.pointerPan(by: CGPoint(x: 3, y: 1))
            await sleep(1.0 / 60)
        }
        c.pointerGestureEnded(.scroll, velocity: nil)
        await sleep(0.1)
        let inputTicks = v.ticks - t0, inputPresents = v.presents - p0
        // 2. 1 s after the input, a 3 s window.
        await sleep(0.9)
        let t1 = v.ticks, p1 = v.presents
        await sleep(3.0)
        let restTicks = v.ticks - t1, restPresents = v.presents - p1
        let valid = inputTicks > 0 && inputPresents > 0
        if !valid {
            lines.append("INVALID control: during the pan \(inputTicks) ticks, \(inputPresents) presents (a locked or sleeping display gives a false 0) — rerun by day")
        } else {
            row("control: the link ticks and presents during the pan", true, "\(inputTicks) ticks, \(inputPresents) presents")
        }
        row("at rest: 0 ticks and 0 presents in 3 s from 1 s after the input", restTicks == 0 && restPresents == 0,
            "\(restTicks) ticks, \(restPresents) presents · rest \(v.restPaused) · mapAtRest \(c.canvasState?.mapAtRest ?? false)")
        // 3. A hover change wakes it; it rests again.
        let size = v.hookSize, mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let near = v.model.library.ids.min { a, b in
            let pa = v.debugOrbViewPoint(a) ?? .zero, pb = v.debugOrbViewPoint(b) ?? .zero
            return hypot(pa.x - mid.x, pa.y - mid.y) < hypot(pb.x - mid.x, pb.y - mid.y)
        }
        let t2 = v.ticks
        if let id = near, let p = v.debugOrbViewPoint(id) { c.pointerHover(at: p) }
        await sleep(0.2)
        let hoverTicks = v.ticks - t2
        await sleep(1.0)
        let t3 = v.ticks
        await sleep(2.0)
        row("a hover change wakes the Map, then it rests", hoverTicks > 0 && v.ticks - t3 == 0,
            "\(hoverTicks) ticks on the hover · \(v.ticks - t3) in 2 s from 1.2 s after")
        c.pointerHover(at: nil)
        // 3b. 2d · stage 3 · 3.8c — a hover change the camera makes under a still pointer (`hoverFollowsCamera`) is not
        // input: the ring follows, the input clock isn't stamped. Control: a pointer's hover change is input.
        do {
            await sleep(0.6)
            for _ in 0..<20 where !v.restPaused { await sleep(0.1) }
            let pA = near.flatMap { v.debugOrbViewPoint($0) } ?? mid
            c.pointerHover(at: pA)   // the pointer comes to an orb: input
            let ctlHover = v.model.hover.id, ctlReason = v.restReason ?? "-"
            await sleep(0.8)
            for _ in 0..<20 where !v.restPaused { await sleep(0.1) }
            let restedBefore = v.restPaused
            let cam = v.model.camera.position, sc = v.model.camera.scale
            v.proofSetCamera(CGPoint(x: cam.x + 300 * sc, y: cam.y), scale: sc)   // the orb slides 300 pt from the pointer
            v.wakeFromRest("proof")
            await sleep(0.1)
            let camHover = v.model.hover.id, camReason = v.restReason ?? "-"
            let ring = v.debugHoverOverlay
            let under = v.model.hitTest(view: pA)
            let ringOK = under == nil ? ring == nil : ring.map { hypot($0.ringCentre.x - pA.x, $0.ringCentre.y - pA.y) <= $0.ringRadius } ?? false
            row("3b · control: a pointer's hover change is input", ctlHover != nil && ctlReason == "input",
                "hovered \(ctlHover.map { String($0.prefix(8)) } ?? "none") · rest reason \(ctlReason)")
            row("3b · a hover change the camera makes is not input (the ring follows)",
                restedBefore && camHover != ctlHover && camHover == under && ringOK && camReason != "input",
                "rested first \(restedBefore) · hovered → \(camHover.map { String($0.prefix(8)) } ?? "none") · under the pointer \(under.map { String($0.prefix(8)) } ?? "none") · ring \(ring != nil) ok \(ringOK) · rest reason \(camReason)")
            c.pointerHover(at: nil)
            v.proofSetCamera(cam, scale: sc); v.wakeFromRest("proof")
        }
        // 4. A glide (⌘−, 0.3 s) keeps it awake (busy), then it rests.
        await sleep(0.6)
        let t4 = v.ticks
        c.keyboardZoom(.zoomOut)
        await sleep(0.35)
        let glideTicks = v.ticks - t4
        await sleep(0.9)
        let t5 = v.ticks
        await sleep(2.0)
        row("a glide keeps it awake (busy), then it rests", glideTicks >= 10 && v.ticks - t5 == 0,
            "\(glideTicks) ticks in the 0.35 s glide · \(v.ticks - t5) in 2 s after")
        c.keyboardZoom(.zoomIn)
        lines.append("INFO after: rest \(v.restPaused) reason \(v.restReason ?? "-")")
        return head("NewMapRestSelfTest", lines)
    }

    // MARK: 2.6 — the live flip with a card open mid-glide

    struct Snap {
        var camera: (CGPoint, CGFloat)
        var card: [String]
        var places: [CGPoint]
        var tweening: Bool
    }
    static func snap(_ c: MapController) -> Snap {
        let m = c.model
        var card: [String] = []
        if let s = c.canvasState {
            card = [s.currentFocalNodeID ?? "nil", s.disengagingFocalNodeID ?? "nil", f(s.focalNodeScreenPosition.x),
                    f(s.focalNodeScreenPosition.y), f(s.focalNodeDiameter), f(s.focalNodeFinalDiameter),
                    f(s.focalScaleProgress), f(s.focalMorph), s.focalNodeShadeHex ?? "nil", s.cardedNodeID ?? "nil", f(m.card.progress)]
        }
        return Snap(camera: (m.camera.position, m.camera.scale), card: card,
                    places: m.library.ids.indices.map { m.orbs.placePoint($0) }, tweening: m.camera.isTweening)
    }
    static func compare(_ a: Snap, _ b: Snap) -> (cam: CGFloat, places: CGFloat, card: Bool) {
        let cam = max(hypot(a.camera.0.x - b.camera.0.x, a.camera.0.y - b.camera.0.y), abs(a.camera.1 - b.camera.1))
        var p: CGFloat = a.places.count == b.places.count ? 0 : .infinity
        if a.places.count == b.places.count { for i in a.places.indices { p = max(p, hypot(a.places[i].x - b.places[i].x, a.places[i].y - b.places[i].y)) } }
        return (cam, p, a.card == b.card)
    }

    static func runFlip() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty else {
            return "[MapFlipSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "[MapFlipSelfTest] FAIL — no Metal" }
        let skr = SKRenderer(device: device)
        func bytes(_ img: CGImage?) -> [UInt8] {
            guard let img, let d = img.dataProvider?.data, let p = CFDataGetBytePtr(d) else { return [] }
            return Array(UnsafeBufferPointer(start: p, count: CFDataGetLength(d)))
        }
        func captures(_ scene: CorpusPhysicsScene) -> [(px: [UInt8], json: String)] {
            let scale = scene.view?.contentScaleFactor ?? 2
            let clear = MapProofHarness.groundRGB(dark: !scene.appearanceIsLight)
            return MapProofHarness.framings(scene).map { fr in
                scene.proofBegin()
                scene.proofSetCamera(fr.position, scale: fr.scale)
                _ = MapProofHarness.stepToRest(scene)
                let img = scene.proofRender(scale: scale, clear: clear, renderer: skr, device: device, queue: queue)
                let json = MapProofHarness.frameJSON(scene.proofFrame(), ids: true)
                scene.proofEnd()
                return (bytes(img), json)
            }
        }
        // Today's two framings, captured twice (the ground carries state across captures: compare second with second).
        _ = captures(scene0)
        let before = captures(scene0)
        await sleep(0.5)
        // A card mid-glide.
        let ids = c.model.library.ids
        let size = scene0.hookSize, mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let id = ids.min { a, b in
            let pa = scene0.debugOrbViewPoint(a) ?? .zero, pb = scene0.debugOrbViewPoint(b) ?? .zero
            return hypot(pa.x - mid.x - 120, pa.y - mid.y) < hypot(pb.x - mid.x - 120, pb.y - mid.y)
        } ?? ids[0]
        c.canvasState?.cardedNodeID = id
        c.wakeFromRest("card")
        c.focusNode(id)          // and a camera glide (0.38 s): both are mid-way at the flip
        await sleep(0.06)
        // Today → New
        let a0 = snap(c)
        c.switchRenderer(to: .new)
        let a1 = snap(c)
        MapRendererSwitch.shared.set(.new)   // CanvasView mounts the controller's new view (its switch is then a no-op)
        let d1 = compare(a0, a1)
        row("Today → New: the renderer is the Metal Map", c.choice == .new && c.metalView != nil && c.scene == nil,
            "choice \(c.choice) · metal \(c.metalView != nil) · scene \(c.scene != nil)")
        row("Today → New mid-glide: camera, card values, places equal", d1.cam == 0 && d1.places == 0 && d1.card,
            "camera Δ \(f(d1.cam)) · places max Δ \(f(d1.places)) pt · card \(d1.card ? "equal" : "differs") · gliding \(a0.tweening) · card progress \(a0.card.last ?? "-")")
        await sleep(0.2)
        let v = c.metalView
        lines.append("INFO on New 0.2 s: ticks \(v?.ticks ?? -1) · window \(v?.window != nil) · instances \(v?.drawnOrbCount ?? -1) · card progress \(f(c.model.card.progress))")
        row("New builds every orb from the library", (v?.drawnOrbCount ?? 0) == c.model.library.count,
            "\(v?.drawnOrbCount ?? -1) instances, \(c.model.library.count) slots")
        // New → Today (still mid-glide when the link ticks: the morph takes ~0.6 s)
        let b0 = snap(c)
        c.switchRenderer(to: .today)
        let b1 = snap(c)
        MapRendererSwitch.shared.set(.today)
        let d2 = compare(b0, b1)
        row("New → Today: the renderer is today's scene", c.choice == .today && c.scene != nil && c.metalView == nil,
            "choice \(c.choice) · scene \(c.scene != nil) · metal \(c.metalView != nil)")
        row("New → Today: camera, card values, places equal", d2.cam == 0 && d2.places == 0 && d2.card,
            "camera Δ \(f(d2.cam)) · places max Δ \(f(d2.places)) pt · card \(d2.card ? "equal" : "differs") · gliding \(b0.tweening)")
        // Close the card, let the new scene mount and settle, then today's stills again.
        c.canvasState?.cardedNodeID = nil
        c.wakeFromRest("card")
        for _ in 0..<40 where (MapHost.debugCurrent as? CorpusPhysicsScene) !== c.scene { await sleep(0.25) }
        await sleep(2.5)
        guard let scene1 = c.scene else { return head("MapFlipSelfTest", lines + ["FAIL no scene after the flip back"]) }
        row("the new scene is the one on screen", MapHost.debugCurrent === scene1 && scene1 !== scene0,
            "debugCurrent is the new scene \(MapHost.debugCurrent === scene1) · a new scene \(scene1 !== scene0) · sprites \(scene1.drawnOrbCount)")
        _ = captures(scene1)
        let after = captures(scene1)
        for (k, name) in ["overview", "zoom"].enumerated() where k < before.count && k < after.count {
            let x = before[k].px, y = after[k].px
            let diff = x.count == y.count ? zip(x, y).filter { $0 != $1 }.count : -1
            row("\(name): today's still pixel-identical after Today → New → Today", !x.isEmpty && diff == 0, "\(x.count) bytes, \(diff) differ")
            row("\(name): today's frame record identical", before[k].json == after[k].json,
                before[k].json == after[k].json ? "\(before[k].json.count) chars" : "differs")
        }
        if before.count > 1 {
            let differs = before[0].px != before[1].px
            row("control: two framings' pixels differ", differs, differs ? "the comparison sees a change" : "INVALID")
        }
        return head("MapFlipSelfTest", lines)
    }

    // MARK: 2d · stage 3 · 3.7b — the ground stills (the ground cut's before / after)

    /// `-NewMapGroundStills <name>` (with `-MapRenderer new -ProUnlocked YES -MapHeatSim normal`, the Sample Library scratch,
    /// `SWIFT_DETERMINISTIC_HASHING=1`): the new Map rendered offscreen at T's 1439 × 1027 pt × 2 on the harness clock, for
    /// every ground the cut redraws: dark / light × the default ground, a Pro one-colour ground, a Pro two-stop gradient
    /// (each Pro ground with Pro dots), with Gravity on (sheen on; the dark ripple on) at seven zooms across all three dot
    /// levels' fades (0.25 … 4.0 and the overview fit), centred on the titled orb nearest the layout's centre (the wells under
    /// orbs), each at rest and once mid-pan (12 frames into a scroll pan); plus Gravity off (mode 0) at two zooms. Writes
    /// `<cell>.png` (the target's bytes, lossless) + `manifest.jsonl` under `<tmp>/mapproof/<name>/` and logs
    /// `[GROUNDSTILLS] done <dir>`. The stored ground and the Gravity switch are put back at the end.
    static func runGroundStills(name: String) async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView, !v.model.library.isEmpty else {
            return "[GROUNDSTILLS] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        let out = MapProofHarness.dir(name)
        let r = v.renderer, m = v.model
        let pt = CGSize(width: 1439, height: 1027), k: CGFloat = 2
        let W = Int(pt.width * k), H = Int(pt.height * k)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: W, height: H, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let tex = r.device.makeTexture(descriptor: d) else { return "[GROUNDSTILLS] FAIL — no texture" }
        func side(_ json: String) -> MapGroundSide { try! JSONDecoder().decode(MapGroundSide.self, from: Data(json.utf8)) }
        let darkDefault = MapGround.defaults.dark, lightDefault = MapGround.defaults.light
        let grounds: [(name: String, dark: MapGroundSide, light: MapGroundSide)] = [
            ("default", darkDefault, lightDefault),
            ("pro1", side(#"{"custom":true,"color":"1B2430","gradient":false,"color2":"1B2430","angle":90,"dot":"C8D2DC","dotOpacity":0.62,"dotEdited":true}"#),
                     side(#"{"custom":true,"color":"F4EFE6","gradient":false,"color2":"F4EFE6","angle":90,"dot":"5A4A3A","dotOpacity":0.7,"dotEdited":true}"#)),
            ("pro2", side(#"{"custom":true,"color":"111115","gradient":true,"color2":"1D2A3A","angle":60,"dot":"D6E2EE","dotOpacity":0.75,"dotEdited":true}"#),
                     side(#"{"custom":true,"color":"FFEEED","gradient":true,"color2":"E4EEF8","angle":60,"dot":"3B362F","dotOpacity":0.805,"dotEdited":true}"#)),
        ]
        let storedBefore = MapGround.edited
        let hadStored = UserDefaults.standard.object(forKey: MapGround.storageKey) != nil
        let gravityBefore = MapWells.userOn
        let hadGravity = UserDefaults.standard.object(forKey: MapWells.storageKey) != nil
        v.benchSize = pt
        m.camera.viewSize = SIMD2(pt.width, pt.height)
        let frs = MapProofHarness.framings(v)
        let centre = frs.last?.position ?? .zero
        let fit = frs.first?.scale ?? 2
        // Level 0 (16.6 pt) fades out above scale 2.79, level 2 (415 pt) below 0.686: these cross every fade.
        let zooms: [(String, CGFloat)] = [("z025", 0.25), ("z050", 0.5), ("z075", 0.75), ("z120", 1.2), ("z200", 2.0),
                                          ("z275", 2.75), ("z400", 4.0), ("fit", fit)]
        var manifest: [String] = []
        var lines: [String] = []
        func render(_ cell: String) {
            guard let cb = r.queue.makeCommandBuffer() else { return }
            r.encode(into: tex, commandBuffer: cb, frame: v.benchUniforms(pxPerPt: k), orbs: r.uploaded)
            cb.commit(); cb.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: W * H * 4)
            tex.getBytes(&bytes, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
            let img: CGImage? = bytes.withUnsafeMutableBytes { buf in
                CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
            }
            guard let img, let png = UIImage(cgImage: img).pngData() else { lines.append("FAIL render \(cell)"); return }
            try? png.write(to: out.appendingPathComponent("\(cell).png"))
            let F = v.benchUniforms(pxPerPt: k)
            manifest.append(String(format: "{\"cell\":\"%@\",\"scale\":%.4f,\"cam\":[%.3f,%.3f],\"wellsMode\":%.0f,\"sheen\":%.3f,\"ripple\":%.4f,\"gradient\":%@,\"px\":\"%@\"}",
                                   cell, Double(m.camera.scale), Double(m.camera.position.x), Double(m.camera.position.y),
                                   F.wells.x, F.sheen.x, F.wells2.y, (F.wells2.z != 0 || F.wells2.w != 0) ? "true" : "false",
                                   MapProofHarness.pixelHash(img)))
            lines.append(String(format: "still %@ scale %.3f wells %.0f sheen %.2f ripple %.3f", cell, Double(m.camera.scale), F.wells.x, F.sheen.x, F.wells2.y))
        }
        func atRest(_ pos: CGPoint, _ s: CGFloat) {
            v.proofBegin()
            v.benchSize = pt
            v.proofSetCamera(pos, scale: s)
            _ = MapProofHarness.stepToRest(v)
        }
        for dark in [true, false] {
            if MapProofClock.owns { v.proofEnd() }
            await MapProofHarness.setAppearance(v, dark: dark)
            v.benchSize = pt; m.camera.viewSize = SIMD2(pt.width, pt.height)
            let a = dark ? "dark" : "light"
            MapWells.userOn = true
            for g in grounds {
                var s = MapGround.edited
                if dark { s.dark = g.dark } else { s.light = g.light }
                MapGround.edited = s
                for (zn, zs) in zooms {
                    atRest(zn == "fit" ? (frs.first?.position ?? centre) : centre, zs)
                    render("\(a)-\(g.name)-\(zn)-rest")
                }
                // mid-pan at the titled zoom: 12 frames into a scroll pan (the field follows the moving camera)
                atRest(centre, 0.75)
                v.proofGestureBegan()
                for _ in 0..<12 { v.proofPan(by: CGPoint(x: 7, y: 3)); v.proofStep(dt: MapProofHarness.dt) }
                render("\(a)-\(g.name)-z075-pan")
                v.proofGestureEnded(velocity: nil)
            }
            // Gravity off: the dots on the lattice (mode 0), the ripple still drawn (dark)
            var s = MapGround.edited
            if dark { s.dark = darkDefault } else { s.light = lightDefault }
            MapGround.edited = s
            MapWells.userOn = false
            for (zn, zs) in [("z075", CGFloat(0.75)), ("z200", 2.0)] {
                atRest(centre, zs)
                render("\(a)-default-\(zn)-gravityoff")
            }
            MapWells.userOn = true
        }
        v.proofEnd()
        MapGround.edited = storedBefore
        if !hadStored { UserDefaults.standard.removeObject(forKey: MapGround.storageKey) }
        MapWells.userOn = gravityBefore
        if !hadGravity { UserDefaults.standard.removeObject(forKey: MapWells.storageKey) }
        v.benchSize = nil
        v.setNeedsLayout()
        v.wakeFromRest("groundstills")
        try? (manifest.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("manifest.jsonl"), atomically: true, encoding: .utf8)
        for l in lines { NSLog("[GROUNDSTILLS] %@", l) }
        NSLog("[GROUNDSTILLS] done %@", out.path)
        MapProofHarness.log("done \(out.path)")   // run_proof.sh waits on it
        return lines.joined(separator: "\n")
    }

    // MARK: 2.6 — the offscreen bench

    static func runBench() async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty else {
            return "[NEWMAPBENCH] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        let r = v.renderer, m = v.model
        // 2d · stage 7 · 7.4 — `-NewMapBenchSize 440x956 -NewMapBenchScale 3`: the bench at another size (the phone's pixels,
        // the INFO pre-estimate); default T's 1439 × 1027 pt × 2.
        let sz = (UserDefaults.standard.string(forKey: "NewMapBenchSize") ?? "").split(separator: "x").compactMap { Double($0) }
        let pt = sz.count == 2 ? CGSize(width: sz[0], height: sz[1]) : CGSize(width: 1439, height: 1027)
        let k = CGFloat(Double(UserDefaults.standard.string(forKey: "NewMapBenchScale") ?? "") ?? 2)
        let W = Int(pt.width * k), H = Int(pt.height * k)
        func target(readable: Bool) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: W, height: H, mipmapped: false)
            d.usage = readable ? [.renderTarget, .shaderRead] : [.renderTarget]; d.storageMode = .private
            return r.device.makeTexture(descriptor: d)
        }
        guard let readT = target(readable: true), let fbT = target(readable: false) else { return "[NEWMAPBENCH] FAIL — no texture" }
        let frames = Int(UserDefaults.standard.string(forKey: "NewMapBenchFrames") ?? "") ?? 600
        let rounds = 2
        // 3.7a — `-NewMapBenchPaced 120`: one tick per 1 / 120 s (else back to back, as before)
        var pacer = BenchPacer.fromDefaults("NewMapBenchPaced")
        // The Map at T's size (the frame phases see it), the link held off.
        v.benchSize = pt
        m.camera.viewSize = SIMD2(pt.width, pt.height)
        m.invalidateGrowing(all: true)
        canvasHoverOff(c)
        // The circle's centre: the region pills' orbs (the source library's; at 5,235 the tiles of copies surround it),
        // so the pills show on both sizes.
        var cx = 0.0, cy = 0.0, n = 0.0
        for l in m.library.labels { for id in l.memberIDs { if let i = m.library.index[id] { cx += Double(m.library.home[i].x); cy += Double(m.library.home[i].y); n += 1 } } }
        if n == 0 { for h in m.library.home { cx += Double(h.x); cy += Double(h.y); n += 1 } }
        let centre = CGPoint(x: cx / max(n, 1), y: cy / max(n, 1))
        // A rebuild (fills, order, title glyphs) timed on its own (the sync's buffer half).
        let rb0 = CACurrentMediaTime()
        r.rebuild(m, drawOrder: c.drawOrder, isLight: v.appearanceIsLight)
        let rebuildMs = (CACurrentMediaTime() - rb0) * 1000
        var lines: [String] = []
        lines.append(String(format: "NEWMAPBENCH %dx%d px  orbs %d  glyphs %d  pills(library) %d  light %@  device %@  frames %d × %d rounds",
                            W, H, m.library.count, r.glyphs.count, m.library.labels.count, v.appearanceIsLight ? "Y" : "n", r.device.name, frames, rounds))
        lines.append(String(format: "INFO sync (launch: model sync + instances + title glyphs) %.1f ms · rebuild (instances + glyphs) %.1f ms",
                            v.lastSyncMs, rebuildMs))
        lines.append("INFO timing: \(pacer.label); frame GPU = its own (end − the later of its start and the previous buffer's end)")
        func pct(_ a: [Double], _ q: Double) -> Double { a.isEmpty ? 0 : a.sorted()[min(a.count - 1, Int(Double(a.count) * q))] }
        // 2d · stage 3 · 3.1 — the cases (design §4b): A = Flat + the wells + the full ground, dark; B = A in light with a
        // Pro gradient ground (launch with `-ProUnlocked YES -MapGroundDebug <a light gradient>`). Both with the pills' blur
        // (the drawable is readable since stage 2's fix-ups). `-NewMapBenchStage2` = stage 2's three blur cases instead.
        // 3.5 — C = A with "Orbs" = "Reveal" and the live paced fills (the want list → at most one still a tick within the
        // GPU budget, as `draw()` commits them: every bench frame is an input frame, the camera moves every frame; 3.6: the
        // smallest tier first, last frame + that tier's cost ≤ `MapMetalView.fillBudgetMs`);
        // D = "All Good Flow" (every orb on screen reveals), the upper bound. Each fill round starts from an empty pool, so
        // its stills are filled during the measured sweep. E / F = C / D with the GPU budget lifted (the per-tick cap alone,
        // as `-MapRevealSelfTest` (5)): what the fills cost when they run under input. `-NewMapBenchCases "A B C D E F"` picks.
        // 3.7a — Z = the control: a tick with only a 4-byte blit (what the timing reads for a buffer with next to no work).
        // 2d · stage 4 · 4.5 — S = A with every orb selected (one ring each), 20 newcomer halos fading and one landing ripple
        // always playing (a new one started when the last ends): the rings' cost against A.
        // 2d · stage 5 · 5.6 — L = A in each Map look at Medium (Wash = Aura on the light Map), launch with `-ProUnlocked YES`;
        // `-NewMapBenchLStrong <look>` adds that look at Strong (the heaviest's). The pick and the strengths are put back.
        struct Case { let name: String; let blur: Bool; let readable: Bool; var dark: Bool? = nil; var orbs: GoodFlowMapOrbs = .flat; var lift = false; var rings = false
                      var look: MapOrbLook? = nil; var strength: LookStrength = .medium
                      var a11y: (rt: Bool, ic: Bool)? = nil; var ax = false }   // 2d · stage 6 · 6.4 — case X
        var lookCases: [Case] = [(MapOrbLook.flat, true), (.glass, true), (.outline, true), (.aura, true), (.gradient, true), (.riso, true),
                                 (.aura, false), (.riso, false)].map { l, dark in
            Case(name: "L \(dark ? "" : "light ")\(!dark && l == .aura ? "wash" : l.rawValue)", blur: true, readable: true, dark: dark, look: l)
        }
        if let s = UserDefaults.standard.string(forKey: "NewMapBenchLStrong"), let l = s == "wash" ? .aura : MapOrbLook(rawValue: s) {
            lookCases.append(Case(name: "L \(s) Strong", blur: true, readable: true, dark: s != "wash", look: l, strength: .strong))
            // `-NewMapBenchLPair YES`: only that look, Medium then Strong (the heaviest's strength row)
            if UserDefaults.standard.bool(forKey: "NewMapBenchLPair") {
                lookCases = lookCases.filter { $0.look == l && $0.dark == (s != "wash") }
            }
        }
        // 5.7c — `-NewMapBenchLOnly riso,light_wash`: only those L cases (by name after "L ", "_" for a space); `-NewMapBenchZoomOut <s>`: the
        // sweep's zoomed-out end (default 2.0; past the wells' mode it crosses it twice a sweep: S3's crossing readout).
        if let only = UserDefaults.standard.string(forKey: "NewMapBenchLOnly") {
            let names = Set(only.split(separator: ",").map { "L " + $0.replacingOccurrences(of: "_", with: " ") })
            lookCases = lookCases.filter { names.contains($0.name) }
        }
        let zoomOut = Double(UserDefaults.standard.string(forKey: "NewMapBenchZoomOut") ?? "") ?? 2.0
        let pickedBefore = MapLookChoice.picked
        let storedDomain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        let strengthsBefore = MapOrbLook.allCases.map { ($0, MapLookStrength.picked($0)) }
        let pick = Set((UserDefaults.standard.string(forKey: "NewMapBenchCases") ?? "A B C D E F Z S").split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init))
        let cases = UserDefaults.standard.bool(forKey: "NewMapBenchStage2")
            ? [Case(name: "blur on (fbOnly off)", blur: true, readable: true),
               Case(name: "blur off, fbOnly on", blur: false, readable: false),
               Case(name: "blur off, fbOnly off", blur: false, readable: true)]
            : ([Case(name: "A dark, wells + ground", blur: true, readable: true, dark: true),
               Case(name: "B light, Pro gradient", blur: true, readable: true, dark: false),
               Case(name: "C dark, Reveal + fills", blur: true, readable: true, dark: true, orbs: .reveal),
               Case(name: "D dark, All Good Flow", blur: true, readable: true, dark: true, orbs: .all),
               Case(name: "E = C, budget lifted", blur: true, readable: true, dark: true, orbs: .reveal, lift: true),
               Case(name: "F = D, budget lifted", blur: true, readable: true, dark: true, orbs: .all, lift: true),
               Case(name: "Z control: 4-byte blit", blur: true, readable: true),
               Case(name: "S = A + all sel, 20 halos, ripple", blur: true, readable: true, dark: true, rings: true),
               // 2d · stage 6 · 6.4 — X = A under Increase Contrast (solid pills + the stroke on every orb), under Reduce
               // Transparency (solid pills, no blur pass), and with an accessibility client asking for the tree at 5 Hz
               Case(name: "X IC", blur: true, readable: true, dark: true, a11y: (false, true)),
               Case(name: "X RT", blur: true, readable: true, dark: true, a11y: (true, false)),
               Case(name: "X AX client 5 Hz", blur: true, readable: true, dark: true, ax: true)] + lookCases)
                .filter { pick.contains(String($0.name.prefix(1))) }
        let orbsBefore = GoodFlowMapSettings.shared.orbs
        let orbsStored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[GoodFlowMapSettings.K.orbs]
        lines.append(String(format: "INFO ground: Gravity %@ · heat stressed %d · sheen %@ · Pro ground dark %@ · light %@",
                            MapWells.userOn ? "on" : "off", MapHeatGuard.shared.stressed ? 1 : 0, MapSheen.active ? "on" : "off",
                            MapGround.override(light: false).map { $0.gradient ? "gradient" : "one colour" } ?? "none",
                            MapGround.override(light: true).map { $0.gradient ? "gradient" : "one colour" } ?? "none"))
        lines.append("case                      | CPU ms p50  p95  max | GPU ms p50  p95  max | pill frames | titles shown"
                     + " | field build ms p50  p95  max (builds) | of which pack p50 p95 | wells frames | GPU > 2× p50")
        var fillLines: [String] = ["fills (C–F; ms; a tick = one frame + its fill buffer) | ticks with a fill | fill GPU per tick (its own: end − the later of its start and the frame's end) p50  p95  max"
                                   + " | frame + fill (tick span: frame start → the later end) p50  p95  max | ticks frame + fill > 4.0 | stills | fills/s (120 Hz) | pool MB end"
                                   + " | revealed max · shown max | per still by tier 128 / 256 / 512: p50 p95 (n) | pacing cost by tier at end"]
        var t = CACurrentMediaTime()
        // 2d · stage 5 · 5.7c — case L's crossing readout (review S3): the frames whose ground variant changed (a restyle,
        // `debugLookGroundRestyles`) and those that made a look pipeline (`lookPipelineBuilds`), with the max frame CPU;
        // round 0 (the warm round, else not printed) is where a variant is first used: kept for the r1 line.
        var firstUse: [String: String] = [:]
        var prevEnd: CFTimeInterval = 0   // 3.7a — the last committed buffer's GPU end
        let tiny = r.device.makeBuffer(length: 64, options: .storageModePrivate)
        // Round 0 warms the CPU and GPU clocks (the first ~2,000 frames ran up to 3× slower: discarded, not printed).
        for round in 0...rounds {
            for cs in cases {
                if let dark = cs.dark, v.appearanceIsLight == dark {
                    await MapProofHarness.setAppearance(v, dark: dark)
                    v.benchSize = pt; m.camera.viewSize = SIMD2(pt.width, pt.height)
                }
                r.benchBlur = cs.blur
                // 5.6 — case L: the look (Flat for every other case, as before: the launch's pick otherwise)
                if let l = cs.look { MapLookChoice.picked = l; if MapLookStrength.has(l) { MapLookStrength.set(cs.strength, for: l) } }
                else if !lookCases.isEmpty, pick.contains("L") { MapLookChoice.picked = pickedBefore }
                let tex = cs.readable ? readT : fbT
                var cpu: [Double] = [], gpu: [Double] = [], field: [Double] = [], pack: [Double] = []
                var pillFrames = 0, titles = 0, wellsFrames = 0
                var dotsMax = 0, dotsSum = 0   // 3.7c — the dots drawn a frame (instances)
                // 3.5 — the fill cases: the choice set, the pool emptied (its stills are filled during this sweep)
                if GoodFlowMapSettings.shared.orbs != cs.orbs { GoodFlowMapSettings.shared.orbs = cs.orbs }
                v.stills?.purge()
                v.debugFillBudgetMs = cs.lift ? 1_000 : nil
                var fillMs: [Double] = [], sumMs: [Double] = [], perTier: [[Double]] = [[], [], []]
                var stillsFilled = 0, revealedMax = 0, shownMax = 0, lastGPU = 0.0
                // 3.6 — the fill buffer's timestamps against its frame's: how far it starts before the frame ends, what it
                // adds to the tick (end − the frame's end), the tick's span (frame start → the later end), by tier
                var fillLead: [Double] = [], fillSpan: [Double] = [], fillAdded: [Double] = [], tickSpan: [Double] = [], addedTier: [[Double]] = [[], [], []]
                // 4.5 — case S: the selection (every orb), 20 halos born a minute ago on the bench's clock
                var benchHalos: [String] = []
                if cs.rings, let sel = c.selection {
                    sel.enter(scope: .corpus); sel.set(Set(m.library.ids)); c.refreshSelectionOutlines()
                    benchHalos = m.library.ids.filter { m.haloBorn($0) == nil }.prefix(20).map { $0 }
                    for id in benchHalos { m.bearHalo(id, now: t - 60) }
                }
                let ringSets0 = r.ringSets
                if let a = cs.a11y { v.debugSetA11y(rt: a.rt, ic: a.ic) }   // 6.4 — case X
                if cs.name.hasPrefix("X") { for id in m.haloIDs { m.clearHalo(id) } }   // 6.4 — X reads with no newcomer halo alive
                let axBuilds0 = v.axTree.builds
                var ringsMax = 0, underMax = 0, ripples = 0
                var crossCPU: [Double] = [], buildCPU: [Double] = [], otherCPU: [Double] = [], firstFrameCPU = 0.0   // 5.7c
                for i in 0..<(frames + 30) {
                    if cs.rings, !m.ripplePlaying { m.startRipple(at: centre, radius: 30); ripples += 1 }
                    let u = Double(i % frames) / Double(frames)
                    let tri = u < 0.5 ? u * 2 : (1 - u) * 2               // 0 → 1 → 0
                    let s = zoomOut * pow(0.55 / zoomOut, tri)             // 2.0 → 0.55 → 2.0 (5.7c: `-NewMapBenchZoomOut` moves the 2.0)
                    let ph = Double(i) * 2 * Double.pi / 480                // the 12 pt (on-screen) circle, 4 s at 120 Hz
                    m.camera.removeAllTweens()
                    m.camera.scale = CGFloat(s)
                    m.camera.position = CGPoint(x: centre.x + CGFloat(12 * s * cos(ph)), y: centre.y + CGFloat(12 * s * sin(ph)))
                    t += 1.0 / 120
                    if cs.orbs != .flat { c.inputSinceLastFrame = true }   // 3.5 — a sweep under input: the paced fills
                    pacer.wait()   // 3.7a
                    if cs.name.hasPrefix("Z") {   // 3.7a — the control tick
                        guard let cb = r.queue.makeCommandBuffer(), let tiny, let bl = cb.makeBlitCommandEncoder() else { continue }
                        bl.fill(buffer: tiny, range: 0..<4, value: UInt8(i & 0xFF)); bl.endEncoding()
                        cb.commit(); cb.waitUntilCompleted()
                        if i >= 30 { gpu.append(BenchPacer.ownMs(cb, after: prevEnd)); cpu.append(0) }
                        prevEnd = cb.gpuEndTime
                        continue
                    }
                    let c0 = CACurrentMediaTime()
                    if cs.ax, i % 24 == 0 {   // 6.4 — the client's ask (5 Hz at 120): the tree and every frame, on the frame's CPU
                        for e in v.accessibilityElements ?? [] { _ = (e as? UIAccessibilityElement)?.accessibilityFrame }
                    }
                    let builds0 = v.fieldBuilds
                    let restyles0 = v.debugLookGroundRestyles, pipes0 = MapMetalPipelines.shared?.lookPipelineBuilds ?? 0   // 5.7c
                    v.frame(now: t)
                    guard let cb = r.queue.makeCommandBuffer(), let orbs = r.upload(gpu: true) else { continue }
                    let sem = r.inFlight
                    cb.addCompletedHandler { _ in sem.signal() }
                    let F = v.benchUniforms(pxPerPt: k)
                    r.encode(into: tex, commandBuffer: cb, frame: F, orbs: orbs)
                    cb.commit()
                    let fill = cs.orbs != .flat ? v.debugBenchFills(lastFrameGPUms: lastGPU, frame: cb) : nil   // as draw(): after the frame's
                    let c1 = CACurrentMediaTime()
                    if cs.look != nil {   // 5.7c — every frame (the 30 warm ones too: a look's first frames)
                        let ms = (c1 - c0) * 1000
                        if i == 0 { firstFrameCPU = ms }
                        if v.debugLookGroundRestyles != restyles0 { crossCPU.append(ms) }
                        if (MapMetalPipelines.shared?.lookPipelineBuilds ?? 0) != pipes0 { buildCPU.append(ms) }
                        if v.debugLookGroundRestyles == restyles0, (MapMetalPipelines.shared?.lookPipelineBuilds ?? 0) == pipes0, i > 0 { otherCPU.append(ms) }
                    }
                    cb.waitUntilCompleted()
                    let frameMs = BenchPacer.ownMs(cb, after: prevEnd)   // 3.7a (was gpuEnd − gpuStart: the same when nothing ran before)
                    prevEnd = cb.gpuEndTime
                    lastGPU = frameMs
                    var tickFill = 0.0, tickSpan0 = frameMs
                    if let fill {
                        fill.cb.waitUntilCompleted()
                        tickFill = MapOrbStills.ownGPUms(fill.cb, after: cb)   // 3.6 — what the fill adds after its frame
                        tickSpan0 = (max(fill.cb.gpuEndTime, cb.gpuEndTime) - cb.gpuStartTime) * 1000
                        prevEnd = max(prevEnd, fill.cb.gpuEndTime)
                        v.stills?.land(fill.batch, gpuMs: tickFill)   // landed now (its completion then finds nothing in flight)
                    }
                    if i >= 30, cs.orbs != .flat {
                        if let fill, !fill.batch.jobs.isEmpty {
                            fillMs.append(tickFill); stillsFilled += fill.batch.jobs.count
                            let per = tickFill / Double(fill.batch.jobs.count)
                            for j in fill.batch.jobs { perTier[j.tier].append(per) }
                            let fe = fill.cb.gpuEndTime, fs = fill.cb.gpuStartTime, re = cb.gpuEndTime, rs = cb.gpuStartTime
                            fillLead.append((re - fs) * 1000); fillSpan.append((fe - fs) * 1000)
                            let added = (max(fe, re) - re) * 1000
                            fillAdded.append(added); tickSpan.append((max(fe, re) - rs) * 1000)
                            for j in fill.batch.jobs { addedTier[j.tier].append(added / Double(fill.batch.jobs.count)) }
                        }
                        sumMs.append(tickSpan0)   // 3.6 — the tick's GPU: the frame's start → the later end
                        revealedMax = max(revealedMax, v.revealedCount); shownMax = max(shownMax, v.stillsShownCount)
                    }
                    if i >= 30 {   // 30 warm frames
                        cpu.append((c1 - c0) * 1000); gpu.append(frameMs)
                        if r.pillsShowing { pillFrames += 1 }
                        if v.fieldBuilds != builds0 { field.append(v.lastFieldMs); pack.append(v.lastPackMs) }
                        if v.wellsUniforms.mode > 2.5 { wellsFrames += 1 }
                        dotsMax = max(dotsMax, r.lastDotInstances); dotsSum += r.lastDotInstances
                        ringsMax = max(ringsMax, r.ringsOver.count); underMax = max(underMax, r.ringsUnder.count)
                        titles = max(titles, m.library.ids.indices.filter { (m.orbs.titleFade[$0] ?? 0) > 0.5 }.count)
                    }
                }
                let ringSetsInSweep = r.ringSets - ringSets0
                if cs.a11y != nil {   // 6.4 — back to the system's read
                    if round > 0 { lines.append("   X: \(cs.name): contrast rings \(r.ringsContrast.count) · solid pills \(v.a11yLook.solidPills ? 1 : 0)") }
                    v.debugSetA11y(rt: nil, ic: nil)
                }
                if cs.ax, round > 0 { lines.append("   X: the client's tree builds in the sweep \(v.axTree.builds - axBuilds0) (≤ 1 a second while moving, 6.5) · at rest \(v.axTree.restBuilds)") }
                if cs.rings, let sel = c.selection {   // 4.5 — back as it was
                    sel.exit(); c.refreshSelectionOutlines()
                    for id in benchHalos { m.clearHalo(id) }
                }
                if cs.look != nil {   // 5.7c
                    let s = String(format: "first frame %.3f · crossings %d, max %.3f · frames that made a pipeline %d, max %.3f · other frames max %.3f p95 %.3f",
                                   firstFrameCPU, crossCPU.count, crossCPU.max() ?? 0, buildCPU.count, buildCPU.max() ?? 0,
                                   otherCPU.max() ?? 0, pct(otherCPU, 0.95))
                    // 2d close-out · ruling 9 — each crossing's frame, in order (the first can be the look's own first frame)
                    let s2 = s + " · each crossing " + crossCPU.map { String(format: "%.1f", $0) }.joined(separator: " / ")
                        + " · re-inked in the crossing frame \(v.debugVariantInkNow)"
                    if round == 0 { firstUse[cs.name] = s2 } else {
                        lines.append("   frame CPU ms (5.7c): r\(round) \(s2)" + (round == 1 ? " · r0 (first use) \(firstUse[cs.name] ?? "-")" : ""))
                    }
                }
                if round == 0 { continue }
                if cs.rings {
                    lines.append(String(format: "   S: rings over (selection) max %d · under (halos + ripples) max %d · ripples started %d · selection ring lists set in the sweep %d",
                                        ringsMax, underMax, ripples, ringSetsInSweep))
                }
                let gp50 = pct(gpu, 0.5)
                lines.append(String(format: "r%d %-22@ | %6.3f %6.3f %6.3f | %6.3f %6.3f %6.3f | %4d/%d | %d | %6.3f %6.3f %6.3f (%d) | %6.3f %6.3f | %d | %d",
                                    round, cs.name as NSString, pct(cpu, 0.5), pct(cpu, 0.95), cpu.max() ?? 0,
                                    pct(gpu, 0.5), pct(gpu, 0.95), gpu.max() ?? 0, pillFrames, cpu.count, titles,
                                    pct(field, 0.5), pct(field, 0.95), field.max() ?? 0, field.count, pct(pack, 0.5), pct(pack, 0.95), wellsFrames,
                                    gpu.filter { $0 > 2 * gp50 }.count))
                if !cs.name.hasPrefix("Z") {
                    lines.append(String(format: "   dots drawn a frame (3.7c instances): mean %.0f max %d", Double(dotsSum) / Double(max(cpu.count, 1)), dotsMax))
                }
                if cs.orbs != .flat {
                    let tiers = (0..<3).map { String(format: "%.3f %.3f (%d)", pct(perTier[$0], 0.5), pct(perTier[$0], 0.95), perTier[$0].count) }
                    fillLines.append(String(format: "r%d %-22@ | %d | %6.3f %6.3f %6.3f | %6.3f %6.3f %6.3f | %d | %d | %.1f | %.2f | %d · %d | %@ | %@",
                                            round, cs.name as NSString, fillMs.count, pct(fillMs, 0.5), pct(fillMs, 0.95), fillMs.max() ?? 0,
                                            pct(sumMs, 0.5), pct(sumMs, 0.95), sumMs.max() ?? 0, sumMs.filter { $0 > 4.0 }.count,
                                            stillsFilled, Double(stillsFilled) / (Double(frames) / 120),
                                            Double(v.stills?.bytes ?? 0) / 1_048_576, revealedMax, shownMax,
                                            tiers.joined(separator: " / ") as NSString,
                                            (v.stills?.costMs.map { String(format: "%.3f", $0) }.joined(separator: " / ") ?? "-") as NSString))
                    if !fillAdded.isEmpty {
                        let at = (0..<3).map { String(format: "%.3f %.3f (%d)", pct(addedTier[$0], 0.5), pct(addedTier[$0], 0.95), addedTier[$0].count) }
                        fillLines.append(String(format: "   timestamps %@: fill buffer span (gpuEnd − gpuStart, 3.5's column) p50 %.3f p95 %.3f · it starts before its frame ends by p50 %.3f max %.3f · adds to the tick p50 %.3f p95 %.3f max %.3f · tick span (frame start → later end) p50 %.3f p95 %.3f max %.3f · added by tier %@",
                                                cs.name.prefix(1) as NSString, pct(fillSpan, 0.5), pct(fillSpan, 0.95), pct(fillLead, 0.5), fillLead.max() ?? 0,
                                                pct(fillAdded, 0.5), pct(fillAdded, 0.95), fillAdded.max() ?? 0,
                                                pct(tickSpan, 0.5), pct(tickSpan, 0.95), tickSpan.max() ?? 0, at.joined(separator: " / ") as NSString))
                    }
                }
            }
        }
        lines += fillLines
        if pacer.hz > 0 { lines.append("INFO paced ticks that started late (the last ran past its slot): \(pacer.late)") }
        if pick.contains("P") { lines += fillProbe(v, tex: readT, pxPerPt: k, t: &t) }
        v.debugFillBudgetMs = nil
        // 5.6 — the look and the strengths back as they were
        MapLookChoice.picked = pickedBefore
        for (l, st) in strengthsBefore where MapLookStrength.has(l) { MapLookStrength.set(st, for: l) }
        for k in [MapLookChoice.storageKey, MapLookStrength.storageKey] {   // the stored values as they were (not the arguments')
            if let v = storedDomain[k] { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
        }
        // the choice back as it was (the isolated copy's stored value too)
        if GoodFlowMapSettings.shared.orbs != orbsBefore { GoodFlowMapSettings.shared.orbs = orbsBefore }
        if orbsStored == nil { UserDefaults.standard.removeObject(forKey: GoodFlowMapSettings.K.orbs) }
        r.benchBlur = nil
        lines.append(String(format: "INFO renderer memory (instance ring, title glyphs, atlases, blur chain) %.1f MB",
                            Double(r.memoryBytes) / 1_048_576))
        v.benchSize = nil
        v.setNeedsLayout()
        v.wakeFromRest("bench")
        for l in lines { NSLog("[NEWMAPBENCH] %@", l) }
        if let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("newmapbench.txt"), atomically: true, encoding: .utf8)
        }
        NSLog("[NEWMAPBENCH] done")
        return lines.joined(separator: "\n")
    }
    private static func canvasHoverOff(_ c: MapController) { c.pointerHover(at: nil) }

    /// 3.6 — where a still's fill buffer's GPU time goes (`-NewMapBenchCases P`). Per tier, 40 samples each, on probe
    /// textures of the pool's shape (one mipmapped slice; the pool is untouched), the same encode as `MapOrbStills.encode`
    /// (Good Flow's draw, the slice's mips, its 4 × 4 mip copied out). Modes: after = committed right after a frame's buffer
    /// (as `draw()` does); alone = after the frame's buffer completed; draw = the draw only; blit = the mips + ink only;
    /// ctl = one 4-byte buffer fill (the control: a buffer with next to no work); idle = alone after 20 ms of GPU idle.
    /// Rows: the buffer's span (gpuEnd − gpuStart), its start relative to the frame's end, what it adds after the frame.
    static func fillProbe(_ v: MapMetalView, tex: MTLTexture, pxPerPt k: CGFloat, t: inout Double) -> [String] {
        let r = v.renderer, dev = r.device
        let variant = GoodFlowSettings.shared.variant
        guard let slot = v.model.library.ids.indices.first(where: { v.debugStillJob(slot: $0, tier: 0) != nil }),
              let ink = dev.makeBuffer(length: 64, options: .storageModeShared),
              let tiny = dev.makeBuffer(length: 64, options: .storageModePrivate) else { return ["fill probe: no job"] }
        var out = ["fill probe (ms; 40 samples per row; variant \(variant.rawValue); span = gpuEnd − gpuStart) | mode tier | span p50 p95 | starts after frame end p50 | adds after frame end p50 p95 | CPU encode p50"]
        let scratch = [GoodFlowScratch(), GoodFlowScratch(), GoodFlowScratch()]
        var views: [MTLTexture] = []
        for px in MapOrbStills.tierPx {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray; d.pixelFormat = .bgra8Unorm; d.width = px; d.height = px; d.arrayLength = 1
            d.mipmapLevelCount = Int(log2(Double(px))) + 1; d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            let a = dev.makeTexture(descriptor: d)!
            views.append(a.makeTextureView(pixelFormat: .bgra8Unorm, textureType: .type2D, levels: 0..<a.mipmapLevelCount, slices: 0..<1)!)
        }
        func frameCB() -> MTLCommandBuffer? {
            t += 1.0 / 120
            v.frame(now: t)
            guard let cb = r.queue.makeCommandBuffer(), let orbs = r.upload(gpu: true) else { return nil }
            let sem = r.inFlight
            cb.addCompletedHandler { _ in sem.signal() }
            r.encode(into: tex, commandBuffer: cb, frame: v.benchUniforms(pxPerPt: k), orbs: orbs)
            cb.commit()
            return cb
        }
        func pct(_ a: [Double], _ q: Double) -> Double { a.isEmpty ? 0 : a.sorted()[min(a.count - 1, Int(Double(a.count) * q))] }
        for mode in ["after", "alone", "draw", "blit", "ctl-after", "ctl", "idle"] {
            for tier in 0..<3 {
                guard let job = v.debugStillJob(slot: slot, tier: tier) else { continue }
                let tv = views[tier]
                var span: [Double] = [], startAfter: [Double] = [], added: [Double] = [], cpu: [Double] = []
                for _ in 0..<40 {
                    guard let f = frameCB() else { continue }
                    if mode != "after" && mode != "ctl-after" { f.waitUntilCompleted() }
                    if mode == "idle" { usleep(20_000) }
                    guard let cb = r.queue.makeCommandBuffer() else { continue }
                    let c0 = CACurrentMediaTime()
                    if mode.hasPrefix("ctl") {
                        let bl = cb.makeBlitCommandEncoder()!; bl.fill(buffer: tiny, range: 0..<4, value: 1); bl.endEncoding()
                    } else {
                        if mode != "blit" { GoodFlowDraw.encode(cb, target: tv, job.u, variant, scratch: scratch[tier]) }
                        if mode != "draw" {
                            let bl = cb.makeBlitCommandEncoder()!
                            bl.generateMipmaps(for: tv)
                            bl.copy(from: tv, sourceSlice: 0, sourceLevel: tv.mipmapLevelCount - 3, sourceOrigin: MTLOrigin(),
                                    sourceSize: MTLSize(width: 4, height: 4, depth: 1), to: ink, destinationOffset: 0,
                                    destinationBytesPerRow: 16, destinationBytesPerImage: 64)
                            bl.endEncoding()
                        }
                    }
                    cpu.append((CACurrentMediaTime() - c0) * 1000)
                    cb.commit()
                    f.waitUntilCompleted(); cb.waitUntilCompleted()
                    span.append((cb.gpuEndTime - cb.gpuStartTime) * 1000)
                    startAfter.append((cb.gpuStartTime - f.gpuEndTime) * 1000)
                    added.append((max(cb.gpuEndTime, f.gpuEndTime) - f.gpuEndTime) * 1000)
                }
                out.append(String(format: "   %-9@ %3d | %6.3f %6.3f | %7.3f | %6.3f %6.3f | %6.3f",
                                  mode as NSString, MapOrbStills.tierPx[tier], pct(span, 0.5), pct(span, 0.95), pct(startAfter, 0.5),
                                  pct(added, 0.5), pct(added, 0.95), pct(cpu, 0.5)))
                if mode.hasPrefix("ctl") { break }   // the control has no tier
            }
        }
        return out
    }
}

// MARK: - 2d · stage 4 · 4.0 — the rings on both Maps

@MainActor
enum MapRingsSelfTest {
    private static func f(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }

    /// A still's pixel at a view point (straight RGB 0…255), whatever the image's byte layout.
    private static func sampler(_ img: CGImage?, scale: CGFloat) -> (CGPoint) -> SIMD3<Float>? {
        guard let img else { return { _ in nil } }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return { _ in nil } }
        return { p in
            let x = Int((p.x * scale).rounded(.down)), y = Int((p.y * scale).rounded(.down))
            guard x >= 0, y >= 0, x < w, y < h else { return nil }
            let o = (y * w + x) * 4
            return SIMD3(Float(px[o]), Float(px[o + 1]), Float(px[o + 2]))
        }
    }

    /// `-MapRingsSelfTest` (with `-OpenMap -MapRenderer today`; Mac and iPhone), on the harness clock. Three orbs selected
    /// and a fourth focused (`router.focusedHighlightNodeID`, CanvasView's own path) at the harness's zoom framing; today's
    /// rings read from its SKShapeNodes (node chain), then a live flip to New (CanvasView re-applies the focus and the
    /// selection, as on a real flip) and New's ring instances; in light and in dark:
    ///  - per ring, New vs Today: centre and radius ≤ 0.5 pt, width ≤ 0.1 pt, colour equal (≤ 1/255);
    ///  - the pixels: each ring's four compass points in an offscreen still of each Map, Today vs New (≥ 3 of 4 within
    ///    40/255), the shader's output, not the CPU's arithmetic;
    ///  - controls: Today's list holds the 3 + 1 (the reading sees rings); with the selection and focus cleared New draws
    ///    none and its pixels at the same points are not the ring's colour;
    ///  - ⌘A-sized: every orb selected → one ring per orb, and the ring lists are not set again while the camera pans
    ///    (no per-frame rebuild; the frame's CPU time with and without, INFO).
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty else {
            return "[MapRingsSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        guard let sel = c.selection, let router = AppRouter.shared else { return "[MapRingsSelfTest] FAIL — no selection / router" }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "[MapRingsSelfTest] FAIL — no Metal" }
        let skr = SKRenderer(device: device)
        guard let fr = MapProofHarness.framings(scene0).first(where: { $0.name == "zoom" }) else { return "[MapRingsSelfTest] FAIL — no framing" }
        let startDark = !scene0.appearanceIsLight
        // The four orbs nearest the view's centre at the zoom framing (inset 60 pt), by distance then id.
        scene0.proofBegin(); scene0.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(scene0)
        let size = scene0.hookSize, mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let near = c.model.library.ids.compactMap { id -> (String, CGFloat)? in
            guard let p = scene0.debugOrbViewPoint(id), p.x > 60, p.y > 60, p.x < size.width - 60, p.y < size.height - 60 else { return nil }
            return (id, hypot(p.x - mid.x, p.y - mid.y))
        }.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        scene0.proofEnd()
        guard near.count >= 4 else { return "[MapRingsSelfTest] FAIL — \(near.count) orbs on screen" }
        let picked = Set(near.prefix(3).map(\.0)), focus = near[3].0
        lines.append("INFO selected \(picked.sorted().map { String($0.prefix(8)) }) · focus \(focus.prefix(8)) · zoom scale \(f(fr.scale)) · view \(size)")
        sel.enter(scope: .corpus); sel.set(picked); c.refreshSelectionOutlines()
        router.focusedHighlightNodeID = focus
        await sleep(0.6)

        func capture(_ h: any MapDebugHooks, still: (any MapDebugHooks) -> CGImage?) -> ([MapRingReading], CGImage?) {
            h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h)
            let r = h.debugRings(), img = still(h)
            h.proofEnd()
            return (r, img)
        }
        let px: CGFloat = 2
        func todayStill(_ h: any MapDebugHooks) -> CGImage? {
            guard let sc = h as? CorpusPhysicsScene else { return nil }
            return sc.proofRender(scale: px, clear: MapProofHarness.groundRGB(dark: !sc.appearanceIsLight), renderer: skr, device: device, queue: queue)
        }
        func newStill(_ h: any MapDebugHooks) -> CGImage? {
            guard let v = h as? MapMetalView else { return nil }
            return v.proofRender(scale: px, clear: MapProofHarness.groundRGB(dark: !v.appearanceIsLight))
        }
        func key(_ r: MapRingReading) -> String { r.kind + ":" + (r.id ?? "-") }
        func points(_ r: MapRingReading) -> [CGPoint] {
            [CGPoint(x: r.centre.x + r.radius, y: r.centre.y), CGPoint(x: r.centre.x - r.radius, y: r.centre.y),
             CGPoint(x: r.centre.x, y: r.centre.y + r.radius), CGPoint(x: r.centre.x, y: r.centre.y - r.radius)]
        }
        // 4.1 — an entry added (today's drop-in: the landing ripple and the newcomer halo), as the harness's "added" scenario.
        let lib0 = scene0.proofLibrary
        let newID = "RINGS-ADDED-0001"
        var added: (node: Node, pos: [String: CanvasPosition], radii: [String: CGFloat])?
        if let src = lib0.nodes.first(where: { $0.id == focus }), let data = try? JSONEncoder().encode(src),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj["id"] = newID; obj["title"] = "Rings entry"
            if let d2 = try? JSONSerialization.data(withJSONObject: obj), let node = try? JSONDecoder().decode(Node.self, from: d2) {
                var pos = lib0.positions, radii = lib0.radii
                let p = lib0.positions[focus] ?? CanvasPosition(x: 0, y: 0)
                pos[newID] = CanvasPosition(x: p.x + 60, y: p.y - 40)
                radii[newID] = lib0.radii[focus] ?? 30
                added = (node, pos, radii)
            }
        }
        let rippleSteps = [1, 34, 67]   // elapsed 0, 0.275 s, 0.55 s on the model's clock (it starts on step 1)
        let haloAges: [Double] = [0, 150, 300]
        /// The added entry's ripple at `rippleSteps` and its halo at `haloAges` (s) on one Map; then the entry goes again
        /// and every halo the ages ended is born again (for the next Map).
        func haloAndRipple(_ h: any MapDebugHooks) -> [String: MapRingReading?] {
            guard let added else { return [:] }
            var out: [String: MapRingReading?] = [:]
            let halos = h.model.haloIDs
            h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h)
            h.proofSync(nodes: [added.node] + lib0.nodes, positions: added.pos, radii: added.radii, newNodeID: newID)
            for k in 1...rippleSteps.last! {
                h.proofStep(dt: MapProofHarness.dt)
                if rippleSteps.contains(k) { out["ripple@\(k)"] = h.debugRings().first { $0.kind == "ripple" } }
            }
            for age in haloAges {
                h.model.setHalosBorn(at: MapProofClock.t - age)
                h.proofStep(dt: MapProofHarness.dt)
                out["halo@\(Int(age))"] = h.debugRings().first { $0.kind == "halo" && $0.id == newID }
            }
            h.proofSync(nodes: lib0.nodes, positions: lib0.positions, radii: lib0.radii, newNodeID: nil)
            for _ in 0..<4 { h.proofStep(dt: MapProofHarness.dt) }
            for id in halos { h.model.bearHalo(id, now: MapProofClock.t - 60) }
            h.proofEnd()
            return out
        }
        // Today, light then dark (the appearance as launched first).
        var today: [Bool: ([MapRingReading], CGImage?)] = [:]
        for dark in [startDark, !startDark] {
            await MapProofHarness.setAppearance(scene0, dark: dark); await sleep(0.4)
            today[dark] = capture(scene0, still: todayStill)
            if scene0.appearanceIsLight == dark { lines.append("INVALID Today did not switch to \(dark ? "dark" : "light")") }
        }
        // 2d · stage 5 · 5.2 — Outline (launch with -ProUnlocked YES): the selected / focused orbs' own rings double (today's
        // `syncOutlineEmphasis`: a_geom.x = 2) and the separate rings hide; New flags the same instances, draws no over ring.
        let lookBefore = MapLookChoice.picked
        let ringIDs = picked.union([focus])
        func outlineCapture(_ h: any MapDebugHooks, still: (any MapDebugHooks) -> CGImage?) -> ([MapRingReading], CGImage?, [String: Float]) {
            MapLookChoice.picked = .outline
            let (r, img) = capture(h, still: still)
            var e: [String: Float] = [:]
            if let sc = h as? CorpusPhysicsScene { e = sc.debugOutlineEmphasis() }
            if let mv = h as? MapMetalView {
                for (i, id) in mv.model.library.ids.enumerated() { if let g = mv.renderer.drawnCPU(slot: i), g.p4.z != 0 { e[id] = 2 } }
            }
            MapLookChoice.picked = lookBefore
            h.proofBegin(); for _ in 0..<4 { h.proofStep(dt: MapProofHarness.dt) }; h.proofEnd()
            return (r, img, e)
        }
        let todayOL = ProEntitlement.isPro ? Optional(outlineCapture(scene0, still: todayStill)) : nil
        let todayOLDark = !scene0.appearanceIsLight
        let todayHR = haloAndRipple(scene0)   // 5.2: after the Outline capture (both Maps capture Outline in the rings' state)
        for dark in [false, true] {
            let t = today[dark]?.0 ?? []
            let nSel = t.filter { $0.kind == "selection" }.count, nFoc = t.filter { $0.kind == "focus" }.count
            row("control (\(dark ? "dark" : "light")): today's list holds the 3 selection rings + 1 focus ring",
                nSel == 3 && nFoc == 1 && Set(t.filter { $0.kind == "selection" }.compactMap(\.id)) == picked,
                "\(nSel) selection · \(nFoc) focus · \(t.count) rings")
        }
        // The live flip to New (CanvasView's onChange re-applies the focus and the selection on the new renderer). The switch
        // persists its choice: the stored value is put back when the test ends (a later run without -MapRenderer must not
        // find New).
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        defer {
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.0)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapRingsSelfTest", lines + ["FAIL no new Map after the flip"]) }
        var new: [Bool: ([MapRingReading], CGImage?)] = [:]
        for dark in [!startDark, startDark] {
            await MapProofHarness.setAppearance(v, dark: dark); await sleep(0.4)
            new[dark] = capture(v, still: newStill)
            if v.appearanceIsLight == dark { lines.append("INVALID New did not switch to \(dark ? "dark" : "light")") }
        }
        // 5.2 — Outline on New, in the appearance today's Outline capture was taken in (before the halo / ripple run, as Today's)
        var newOL: ([MapRingReading], CGImage?, [String: Float])?
        if todayOL != nil {
            await MapProofHarness.setAppearance(v, dark: todayOLDark); await sleep(0.4)
            newOL = outlineCapture(v, still: newStill)
            await MapProofHarness.setAppearance(v, dark: startDark); await sleep(0.4)
        }
        let newHR = haloAndRipple(v)
        if let a = todayOL, let b = newOL {
            let tE = Set(a.2.filter { $0.value > 1.5 }.keys), nE = Set(b.2.keys)
            let nOver = b.0.filter { $0.kind == "selection" || $0.kind == "focus" }.count
            row("5.2 Outline (\(todayOLDark ? "dark" : "light")): Today doubles the selected + focused orbs' rings (a_geom.x 2); New flags the same instances and draws no selection / focus ring",
                tE == ringIDs && nE == ringIDs && nOver == 0,
                "today \(tE.count) · new \(nE.count) flagged (want \(ringIDs.count)) · new over rings \(nOver)")
            // The pixels over each of the four orbs (a square of the selection ring's radius): Today's Outline still vs New's,
            // and the control: Today's Outline vs Today's Flat over the same squares (the reading sees the look).
            let sa = sampler(a.1, scale: px), sb = sampler(b.1, scale: px), sf = sampler(today[todayOLDark]?.1, scale: px)
            let rr = (today[todayOLDark]?.0 ?? []).filter { ($0.kind == "selection" || $0.kind == "focus") && ringIDs.contains($0.id ?? "") }
            var worst: Float = 0, ctl: Float = .infinity
            // the two Outline stills + Today's Flat, for the log's sheet (tmp/mapproof/rings-outline/)
            let od = MapProofHarness.dir("rings-outline")
            for (n, img) in [("today-outline", a.1), ("new-outline", b.1), ("today-flat", today[todayOLDark]?.1)] {
                if let img, let png = UIImage(cgImage: img).pngData() { try? png.write(to: od.appendingPathComponent("\(n).png")) }
            }
            var perOrb: [String] = []
            for r in rr {
                var sum: Float = 0, sumC: Float = 0, n: Float = 0
                var y = r.centre.y - r.radius
                while y <= r.centre.y + r.radius {
                    var x = r.centre.x - r.radius
                    while x <= r.centre.x + r.radius {
                        let q = CGPoint(x: x, y: y)
                        if let p1 = sa(q), let p2 = sb(q), let p3 = sf(q) {
                            let d = abs(p1 - p2), dc = abs(p1 - p3)
                            sum += max(d.x, max(d.y, d.z)); sumC += max(dc.x, max(dc.y, dc.z)); n += 1
                        }
                        x += 0.5
                    }
                    y += 0.5
                }
                if n > 0 { worst = max(worst, sum / n); ctl = min(ctl, sumC / n)
                    perOrb.append("\((r.id ?? "-").prefix(8)) \(r.kind) c \(f(r.centre.x)),\(f(r.centre.y)) r \(f(r.radius)) Δ \(String(format: "%.2f", sum / n))") }
            }
            row("5.2 Outline: the four emphasised orbs' pixels, Today's still vs New's (mean |Δ| ≤ 2/255 per orb square); control: Today's Outline vs its Flat > 2",
                rr.count == ringIDs.count && worst <= 2 && ctl > 2,
                "\(rr.count) orbs · worst mean Δ \(String(format: "%.2f", worst)) · control min \(String(format: "%.2f", ctl)) · \(perOrb.joined(separator: " · "))")
        } else {
            lines.append("INFO 5.2 Outline rows skipped (no Pro: launch with -ProUnlocked YES)")
        }
        // 4.6b (review S1) — a fading halo over 2 s of frames on New: the under list set about once (the alpha on 1/255
        // steps), the over list (selection, focus) not at all; was every frame.
        do {
            v.proofBegin(); v.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(v)
            let halos = v.model.haloIDs.count, u0 = v.renderer.ringUnderSets, o0 = v.renderer.ringSets
            let frames = Int((2.0 / MapProofHarness.dt).rounded())
            for _ in 0..<frames { v.proofStep(dt: MapProofHarness.dt) }
            let u = v.renderer.ringUnderSets - u0, o = v.renderer.ringSets - o0
            v.proofEnd()
            row("4.6b · a fading halo, 2 s of frames: the under list set ≤ 2 times, the over list 0", halos > 0 && u <= 2 && o == 0,
                "halos \(halos) · \(frames) frames · under sets \(u) · over sets \(o)")
        }
        if added == nil { lines.append("INVALID could not make the added entry") }
        let rAdded = added?.radii[newID] ?? 0
        for k in rippleSteps {
            let a = todayHR["ripple@\(k)"] ?? nil, b = newHR["ripple@\(k)"] ?? nil
            let t = CGFloat(k - 1) * CGFloat(MapProofHarness.dt) / CGFloat(MapModel.rippleDuration)
            let want = (rAdded + 50) * min(t, 1) / fr.scale, wantA = Float(0.45 * (1 - min(t, 1)))
            let ok = a != nil && b != nil && hypot(a!.centre.x - b!.centre.x, a!.centre.y - b!.centre.y) <= 0.5
                && abs(a!.radius - b!.radius) <= 0.5 && abs(a!.width - b!.width) <= 0.1 && abs(a!.rgba.w - b!.rgba.w) <= 1.0 / 255 + 1e-6
                && abs(b!.radius - want) <= 0.5 && abs(b!.rgba.w - wantA) <= 0.01
            row("ripple at elapsed \(String(format: "%.3f", Double(k - 1) * MapProofHarness.dt)) s: New = Today (≤ 0.5 pt, alpha ≤ 1/255) and = (r + 50)·t",
                ok, "today \(a.map { "r \(f($0.radius)) w \(f($0.width)) a \(String(format: "%.3f", $0.rgba.w)) at \(f($0.centre.x)),\(f($0.centre.y))" } ?? "none") · new \(b.map { "r \(f($0.radius)) w \(f($0.width)) a \(String(format: "%.3f", $0.rgba.w)) at \(f($0.centre.x)),\(f($0.centre.y))" } ?? "none") · want r \(f(want)) a \(String(format: "%.3f", wantA))")
        }
        for age in haloAges {
            let a = todayHR["halo@\(Int(age))"] ?? nil, b = newHR["halo@\(Int(age))"] ?? nil
            let wantA = 0.5 * (1 - (age + MapProofHarness.dt) / 300)
            let ok: Bool
            if age >= 300 { ok = a == nil && b == nil }
            else {
                ok = a != nil && b != nil && hypot(a!.centre.x - b!.centre.x, a!.centre.y - b!.centre.y) <= 0.5 && abs(a!.radius - b!.radius) <= 0.5
                    && abs(a!.width - b!.width) <= 0.1 && abs(a!.rgba.w - b!.rgba.w) <= 1.0 / 255 + 1e-6 && abs(Double(b!.rgba.w) - wantA) <= 0.002
            }
            row("halo at \(Int(age)) s: New = Today\(age >= 300 ? " (gone on both)" : " (≤ 0.5 pt, alpha = 0.5 · (1 − age / 300))")", ok,
                "today \(a.map { "r \(f($0.radius)) w \(f($0.width)) a \(String(format: "%.4f", $0.rgba.w))" } ?? "none") · new \(b.map { "r \(f($0.radius)) w \(f($0.width)) a \(String(format: "%.4f", $0.rgba.w))" } ?? "none")\(age < 300 ? " · want a \(String(format: "%.4f", wantA))" : "")")
        }
        // The two appearances' stills differ (the appearance really changed under both captures).
        let lightPx = sampler(new[false]?.1, scale: px)(CGPoint(x: 8, y: 8)), darkPx = sampler(new[true]?.1, scale: px)(CGPoint(x: 8, y: 8))
        lines.append("INFO New's ground at (8, 8): light \(lightPx.map { "\($0)" } ?? "-") · dark \(darkPx.map { "\($0)" } ?? "-")")
        // The kinds New draws (4.0: selection, focus; 4.1 adds the halos and the ripple).
        let kinds: Set<String> = ["selection", "focus", "halo"]
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            let t = (today[dark]?.0 ?? []).filter { kinds.contains($0.kind) }, n = (new[dark]?.0 ?? []).filter { kinds.contains($0.kind) }
            var dc: CGFloat = 0, dr: CGFloat = 0, dw: CGFloat = 0, dcol: Float = 0, missing = 0
            for a in t {
                guard let b = n.first(where: { key($0) == key(a) }) else { missing += 1; continue }
                dc = max(dc, hypot(a.centre.x - b.centre.x, a.centre.y - b.centre.y))
                dr = max(dr, abs(a.radius - b.radius)); dw = max(dw, abs(a.width - b.width))
                let d = abs(a.rgba - b.rgba); dcol = max(dcol, max(max(d.x, d.y), max(d.z, d.w)))
            }
            row("\(name): New's rings = Today's, \(kinds.sorted().joined(separator: " + ")) (centre, radius ≤ 0.5 pt, width ≤ 0.1 pt, colour ≤ 1/255)",
                !t.isEmpty && n.count == t.count && missing == 0 && dc <= 0.5 && dr <= 0.5 && dw <= 0.1 && dcol <= 1.0 / 255 + 1e-6,
                "today \(t.count) · new \(n.count) · missing \(missing) · max Δ centre \(f(dc)) radius \(f(dr)) width \(f(dw)) colour \(String(format: "%.4f", dcol))"
                + (t.first.map { " · e.g. \($0.kind) r \(f($0.radius)) w \(f($0.width)) rgba \(String(format: "%.3f,%.3f,%.3f,%.3f", $0.rgba.x, $0.rgba.y, $0.rgba.z, $0.rgba.w))" } ?? ""))
            // The pixels: each ring's compass points, Today's still vs New's (the GPU's output).
            let st = sampler(today[dark]?.1, scale: px), sn = sampler(new[dark]?.1, scale: px)
            var ringsOK = 0, worst: Float = 0, onColour = 0
            for a in t {
                var good = 0
                for p in points(a) {
                    guard let x = st(p), let y = sn(p) else { continue }
                    let d = abs(x - y), m = max(d.x, max(d.y, d.z)); worst = max(worst, m)
                    if m <= 40 { good += 1 }
                    let ring = SIMD3(a.rgba.x, a.rgba.y, a.rgba.z) * 255, e = abs(y - ring)
                    if max(e.x, max(e.y, e.z)) <= 40 { onColour += 1 }
                }
                if good >= 3 { ringsOK += 1 }
            }
            row("\(name): the rings' pixels, Today's still vs New's (≥ 3 of 4 compass points within 40/255)", !t.isEmpty && ringsOK == t.count,
                "\(ringsOK)/\(t.count) rings · worst point Δ \(Int(worst)) · New's points on the ring's colour \(onColour)/\(t.count * 4)")
        }
        // ⌘A-sized: every orb selected (New, the appearance as launched).
        let all = Set(c.model.library.ids)
        sel.set(all); c.refreshSelectionOutlines()
        v.proofBegin(); v.proofSetCamera(fr.position, scale: fr.scale)
        for _ in 0..<4 { v.proofStep(dt: MapProofHarness.dt) }
        let sets0 = v.debugRingSets
        let nAll = v.debugRings().filter { $0.kind == "selection" }.count
        func timedPan(_ n: Int) -> Double {
            let t0 = CACurrentMediaTime()
            for _ in 0..<n { v.proofPan(by: CGPoint(x: 3, y: 1)); v.proofStep(dt: MapProofHarness.dt) }
            return (CACurrentMediaTime() - t0) * 1000 / Double(n)
        }
        let msAll = timedPan(120)
        let sets1 = v.debugRingSets
        row("⌘A-sized: one ring per orb, the selection list not built again while the camera pans (120 frames)",
            nAll == all.count && sets1 == sets0, "\(nAll) rings for \(all.count) orbs · ring-list sets \(sets0) → \(sets1)")
        // Controls: nothing selected or focused → New draws no ring, and its pixels at the rings' points are not the ring's.
        sel.exit(); c.refreshSelectionOutlines()
        router.focusedHighlightNodeID = nil
        await sleep(0.4)
        v.proofSetCamera(fr.position, scale: fr.scale)
        for _ in 0..<4 { v.proofStep(dt: MapProofHarness.dt) }
        let msNone = timedPan(120)
        v.proofEnd()
        lines.append("INFO frame CPU on the harness clock (frame + upload, Debug): all \(all.count) selected \(String(format: "%.3f", msAll)) ms · none \(String(format: "%.3f", msNone)) ms")
        let (empty, bare) = capture(v, still: newStill)
        let dark = startDark
        let t = (today[dark]?.0 ?? []).filter { kinds.contains($0.kind) }
        let sb = sampler(bare, scale: px)
        var onRing = 0, n = 0
        for a in t { for p in points(a) { guard let y = sb(p) else { continue }; n += 1
            let e = abs(y - SIMD3(a.rgba.x, a.rgba.y, a.rgba.z) * 255); if max(e.x, max(e.y, e.z)) <= 40 { onRing += 1 } } }
        row("control: selection exited and focus cleared → New draws no ring, its pixels there are not the rings' colour",
            empty.filter { kinds.contains($0.kind) && $0.kind != "halo" }.isEmpty && n > 0 && onRing <= n / 4, "\(empty.count) rings · \(onRing)/\(n) points on a ring's colour")
        await MapProofHarness.setAppearance(v, dark: startDark)
        // 4.1 — at rest with a halo fading: one soft "haloStep" frame every 2 s (today's rule), nothing else; none → 0.
        func restWindow() async -> (ticks: Int, wakes: [String], restAtStart: Bool) {
            for _ in 0..<40 where !v.debugRestPaused { await sleep(0.25) }
            let rest0 = v.debugRestPaused
            _ = v.debugTakeWakes()
            let t0 = v.ticks
            await sleep(10)
            return (v.ticks - t0, v.debugTakeWakes(), rest0)
        }
        if c.model.haloIDs.isEmpty, let id = c.model.library.ids.first { c.model.bearHalo(id, now: mapClockNow() - 60) }
        let withHalo = await restWindow()
        // Other wakes from outside (a defaults write, the app's own) add up to two frames each (the wake's frame and the
        // frame it asks for): counted, not input.
        let steps = withHalo.wakes.filter { $0 == "haloStep" }.count, others = withHalo.wakes.filter { $0 != "haloStep" }
        let input = others.filter { ["touch", "scroll", "pinch", "hover"].contains($0) }
        row("at rest with a halo: 5 ± 1 soft haloStep frames in 10 s, no input, no frame unexplained",
            withHalo.restAtStart && abs(steps - 5) <= 1 && input.isEmpty && withHalo.ticks <= steps + 2 * others.count,
            "halos \(c.model.haloIDs.count) · ticks \(withHalo.ticks) · wakes \(withHalo.wakes.count) (\(Set(withHalo.wakes).sorted().joined(separator: ", "))) · at rest first \(withHalo.restAtStart)")
        for id in c.model.haloIDs { c.model.clearHalo(id) }
        v.wakeFromRest("debug", soft: false)
        let noHalo = await restWindow()
        row("control: no halo → 0 frames in 10 s at rest", noHalo.restAtStart && noHalo.ticks == 0,
            "ticks \(noHalo.ticks) · wakes \(noHalo.wakes)")
        return MapNewMapSelfTest.head("MapRingsSelfTest", lines)
    }
}

// MARK: - 2d · stage 4 · 4.4 — the card on New: the title during the morph, the picture's bubble

@MainActor
enum MapCardMorphSelfTest {
    private static func f(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }
    /// The card's 8 published values (CanvasState), one frame.
    struct Vals {
        var current: String?, disengaging: String?, centre: CGPoint, diameter: CGFloat, finalDiameter: CGFloat
        var progress: CGFloat, morph: CGFloat, shade: String?, wash: CGFloat
    }
    static func read(_ s: CanvasState) -> Vals {
        Vals(current: s.currentFocalNodeID, disengaging: s.disengagingFocalNodeID, centre: s.focalNodeScreenPosition,
             diameter: s.focalNodeDiameter, finalDiameter: s.focalNodeFinalDiameter, progress: s.focalScaleProgress,
             morph: s.focalMorph, shade: s.focalNodeShadeHex, wash: s.focalWashOpacity)
    }
    /// A still's bytes as straight RGBX (whatever the image's layout).
    static func rgbx(_ img: CGImage?) -> (w: Int, h: Int, px: [UInt8])? {
        guard let img else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (w, h, px) : nil
    }
    /// Two stills inside a disc (view pt, `k` px per pt): mean and max channel Δ (0…255) and the pixels with Δ > 8.
    static func discDelta(_ a: CGImage?, _ b: CGImage?, centre c: CGPoint, radius r: CGFloat, k: CGFloat) -> (mean: Double, max: Int, n: Int, of: Int)? {
        guard let A = rgbx(a), let B = rgbx(b), A.w == B.w, A.h == B.h else { return nil }
        var sum = 0.0, mx = 0, n = 0, of = 0
        let x0 = max(0, Int((c.x - r) * k)), x1 = min(A.w - 1, Int((c.x + r) * k)), y0 = max(0, Int((c.y - r) * k)), y1 = min(A.h - 1, Int((c.y + r) * k))
        guard x0 <= x1, y0 <= y1 else { return nil }
        for y in y0...y1 { for x in x0...x1 {
            let dx = (CGFloat(x) + 0.5) / k - c.x, dy = (CGFloat(y) + 0.5) / k - c.y
            guard dx * dx + dy * dy <= r * r else { continue }
            let o = (y * A.w + x) * 4
            let d = max(abs(Int(A.px[o]) - Int(B.px[o])), abs(Int(A.px[o + 1]) - Int(B.px[o + 1])), abs(Int(A.px[o + 2]) - Int(B.px[o + 2])))
            sum += Double(d); mx = max(mx, d); of += 1; if d > 8 { n += 1 }
        } }
        return (sum / Double(max(of, 1)), mx, n, of)
    }

    /// `-MapCardMorphSelfTest` (with `-OpenMap -MapRenderer today -MapNewMapConfig today`; Mac and iPhone), on the harness
    /// clock. One titled orb near the layout's centre (the card-hover framing), its card opened and closed on each Map:
    ///  - the title during the morph (design §1d): each Map's still at progress 0 and at the first frame with progress ≥ 0.5,
    ///    each rendered again with that orb's title hidden; the title's contribution = the pair's Δ inside the orb's disc
    ///    (progress 0 = the control: the title is there on both);
    ///  - (a) Today vs New under Config.today: the 8 published values every frame of the open and the close (Δ ≤ 0.5 pt,
    ///    progress / morph ≤ 1e-6, ids and shade equal); the wash stays 1 on both (Flat);
    ///  - (c) Flat on New: no bubble instance, wash 1, the mid-morph still byte-identical with the bubble code off;
    ///  - (b) New + "All Good Flow" / "Reveal": every frame of the open, bubble alpha = (1 − morph) × reveal × landed (1e-6),
    ///    at the published centre and the overlay's width (≤ 0.5 pt), wash = 1 − reveal × landed; the picture stays once the
    ///    orb has faded out (alpha 0); the still differs from the same frame with the bubble code off (the pixels see it);
    ///    the close puts the wash back to 1 and draws no bubble.
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty,
              let cs = scene0.canvasState else {
            return "[MapCardMorphSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "[MapCardMorphSelfTest] FAIL — no Metal" }
        let skr = SKRenderer(device: device)
        let k: CGFloat = 2
        // The orb: the titled one nearest the layout's centre, 150 pt left of the view's centre at scale 1.185 (MapCardHover's).
        let homes = scene0.proofHomes, titled = scene0.proofTitledIDs
        let n = CGFloat(max(homes.count, 1))
        let mid = CGPoint(x: homes.values.map(\.x).reduce(0, +) / n, y: homes.values.map(\.y).reduce(0, +) / n)
        guard let x = titled.filter({ homes[$0] != nil }).sorted().min(by: {
            hypot(homes[$0]!.x - mid.x, homes[$0]!.y - mid.y) < hypot(homes[$1]!.x - mid.x, homes[$1]!.y - mid.y) }),
              let hx = homes[x] else { return "[MapCardMorphSelfTest] FAIL — no titled orb" }
        let scale: CGFloat = 1.185, camAt = CGPoint(x: hx.x + 150 * scale, y: hx.y)
        lines.append("INFO orb \(x.prefix(8)) · view \(scene0.hookSize) · launched Config: pinCardedOrb \(c.model.config.pinCardedOrb) · -MapNewMapConfig \(UserDefaults.standard.string(forKey: "MapNewMapConfig") ?? "-")")
        let openFrames = 150, closeFrames = 150

        struct Run { var vals: [Vals] = []; var midFrame = -1; var s0: CGImage?; var s0h: CGImage?; var sm: CGImage?; var smh: CGImage?
                     var s0o: CGImage?; var smo: CGImage?
                     var disc0: (CGPoint, CGFloat) = (.zero, 0); var discM: (CGPoint, CGFloat) = (.zero, 0); var alphaM: CGFloat = 0 }
        /// Open and close the card on one Map, the stills at progress 0 and at `midAt` (nil: the first frame ≥ 0.5).
        /// `render(m)`: m 0 = as drawn, 1 = the orb's title hidden, 2 = the whole orb hidden.
        func sequence(_ h: any MapDebugHooks, midAt: Int?, render: (Int) -> CGImage?) -> Run {
            var r = Run()
            h.proofBegin(); h.proofSetCamera(camAt, scale: scale)
            for _ in 0..<60 { h.proofStep(dt: MapProofHarness.dt) }
            r.disc0 = h.debugOrbCircle(x) ?? (.zero, 0)
            r.s0 = render(0); r.s0h = render(1); r.s0o = render(2)
            h.proofCard(x)
            for f in 0..<(openFrames + closeFrames) {
                if f == openFrames { h.proofCard(nil) }
                h.proofStep(dt: MapProofHarness.dt)
                r.vals.append(read(cs))
                let isMid = midAt.map { $0 == f } ?? (r.midFrame < 0 && f < openFrames && cs.focalScaleProgress >= 0.5)
                if isMid {
                    r.midFrame = f
                    r.discM = h.debugOrbCircle(x) ?? (.zero, 0)
                    r.alphaM = h.model.library.index[x].map { CGFloat(h.model.orbs.alpha[$0]) } ?? -1
                    r.sm = render(0); r.smh = render(1); r.smo = render(2)
                }
            }
            h.proofEnd()
            return r
        }
        // Today.
        let today = sequence(scene0, midAt: nil, render: { m in
            scene0.debugSetTitleHidden(x, m == 1); scene0.debugSetOrbHidden(x, m == 2)
            defer { scene0.debugSetTitleHidden(x, false); scene0.debugSetOrbHidden(x, false) }
            return scene0.proofRender(scale: k, clear: MapProofHarness.groundRGB(dark: !scene0.appearanceIsLight), renderer: skr, device: device, queue: queue)
        })
        guard today.midFrame >= 0 else { return MapNewMapSelfTest.head("MapCardMorphSelfTest", lines + ["FAIL the card never reached progress 0.5 on Today"]) }

        // The live flip to New (the stored choice put back at the end, as MapRingsSelfTest does).
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        let set = GoodFlowMapSettings.shared, orbsBefore = set.orbs
        let orbsStored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[GoodFlowMapSettings.K.orbs]
        defer {
            MapMetalView.debugNoBubble = false
            if set.orbs != orbsBefore { set.orbs = orbsBefore }
            if orbsStored == nil { UserDefaults.standard.removeObject(forKey: GoodFlowMapSettings.K.orbs) }
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        if set.orbs != .flat { set.orbs = .flat }
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.0)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapCardMorphSelfTest", lines + ["FAIL no new Map after the flip"]) }
        let ground = MapProofHarness.groundRGB(dark: !v.appearanceIsLight)
        var bubbleSeen = 0
        let new = sequence(v, midAt: today.midFrame, render: { m in
            if v.renderer.bubble != nil { bubbleSeen += 1 }
            return v.proofRender(scale: k, clear: ground, hidingTitleOf: m == 1 ? x : nil, hidingOrbOf: m == 2 ? x : nil)
        })
        lines.append("INFO New's Config: pinCardedOrb \(v.model.config.pinCardedOrb) · mid frame \(today.midFrame) (progress \(f(today.vals[today.midFrame].progress)), morph \(f(today.vals[today.midFrame].morph)))")

        // The title during the morph: its contribution inside the orb's disc, each Map, progress 0 vs mid.
        let t0 = discDelta(today.s0, today.s0h, centre: today.disc0.0, radius: today.disc0.1, k: k)
        let tm = discDelta(today.sm, today.smh, centre: today.discM.0, radius: today.discM.1, k: k)
        let n0 = discDelta(new.s0, new.s0h, centre: new.disc0.0, radius: new.disc0.1, k: k)
        let nm = discDelta(new.sm, new.smh, centre: new.discM.0, radius: new.discM.1, k: k)
        func td(_ d: (mean: Double, max: Int, n: Int, of: Int)?) -> String {
            d.map { String(format: "mean Δ %.2f max %d, %d of %d px > 8", $0.mean, $0.max, $0.n, $0.of) } ?? "none"
        }
        let pm = discDelta(today.sm, new.sm, centre: today.discM.0, radius: today.discM.1, k: k)
        lines.append("INFO title · Today p 0: \(td(t0)) · mid (orb alpha \(f(today.alphaM))): \(td(tm))")
        lines.append("INFO title · New   p 0: \(td(n0)) · mid (orb alpha \(f(new.alphaM))): \(td(nm))")
        lines.append("INFO mid-morph still, Today vs New inside the disc: \(td(pm)) · control at progress 0: \(td(discDelta(today.s0, new.s0, centre: today.disc0.0, radius: today.disc0.1, k: k)))")
        // The orb itself (with its title, against the same frame with the orb hidden), at progress 0 and mid.
        func orbIn(_ r: Run, mid: Bool) -> String {
            td(mid ? discDelta(r.sm, r.smo, centre: r.discM.0, radius: r.discM.1 * 0.8, k: k) : discDelta(r.s0, r.s0o, centre: r.disc0.0, radius: r.disc0.1 * 0.8, k: k))
        }
        lines.append("INFO the orb's own card fade (the orb vs the same frame without it): Today p 0 \(orbIn(today, mid: false)) · mid \(orbIn(today, mid: true))")
        lines.append("INFO the orb's own card fade: New p 0 \(orbIn(new, mid: false)) · mid \(orbIn(new, mid: true))")
        let todayKeeps = (t0?.n ?? 0) > 0 && Double(tm?.n ?? 0) >= 0.6 * Double(t0?.n ?? 0) && (tm?.mean ?? 0) >= 0.6 * (t0?.mean ?? 1)
        let newKeeps = (n0?.n ?? 0) > 0 && Double(nm?.n ?? 0) >= 0.6 * Double(n0?.n ?? 0) && (nm?.mean ?? 0) >= 0.6 * (n0?.mean ?? 1)
        lines.append("INFO title decision input: Today \(todayKeeps ? "keeps" : "fades") its title mid-morph · New \(newKeeps ? "keeps" : "fades") it")
        row("the title mid-morph: New does what Today does (controls: the title is seen at progress 0 on both)",
            (t0?.n ?? 0) > 0 && (n0?.n ?? 0) > 0 && todayKeeps == newKeeps, "Today \(todayKeeps ? "keeps" : "fades") · New \(newKeeps ? "keeps" : "fades")")

        // (a) the 8 values every frame, Today vs New (Config.today on both when launched with -MapNewMapConfig today).
        var dPt: CGFloat = 0, dP: CGFloat = 0, idDiff = 0, washOff = 0
        for (a, b) in zip(today.vals, new.vals) {
            dPt = max(dPt, hypot(a.centre.x - b.centre.x, a.centre.y - b.centre.y), abs(a.diameter - b.diameter), abs(a.finalDiameter - b.finalDiameter))
            dP = max(dP, abs(a.progress - b.progress), abs(a.morph - b.morph))
            if a.current != b.current || a.disengaging != b.disengaging || a.shade != b.shade { idDiff += 1 }
            if a.wash != 1 || b.wash != 1 { washOff += 1 }
        }
        let sameConfig = v.model.config.pinCardedOrb == c.model.config.pinCardedOrb
        row("(a) the 8 values, Today vs New, \(today.vals.count) frames (open + close)\(sameConfig ? "" : " [INVALID: New is not under Config.today]")",
            sameConfig && today.vals.count == new.vals.count && dPt <= 0.5 && dP <= 1e-6 && idDiff == 0,
            "max Δ \(f(dPt)) pt · progress / morph \(String(format: "%.2e", Double(dP))) · frames with other ids / shade \(idDiff) · final progress \(f(today.vals.last?.progress ?? -1)) / \(f(new.vals.last?.progress ?? -1))")
        row("(a) Flat: the wash stays 1 on both Maps every frame", washOff == 0, "frames with wash ≠ 1: \(washOff)")
        // (c) Flat on New: no bubble, and the mid-morph still byte-identical with the bubble code off.
        func midStill(noBubble: Bool, orbs: GoodFlowMapOrbs) -> (CGImage?, MMOrb?, CGFloat) {
            MapMetalView.debugNoBubble = noBubble
            if set.orbs != orbs { set.orbs = orbs }
            v.proofBegin(); v.proofSetCamera(camAt, scale: scale)
            for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
            v.debugFillStillsNow(); v.proofStep(dt: MapProofHarness.dt)
            v.proofCard(x)
            for _ in 0...today.midFrame { v.proofStep(dt: MapProofHarness.dt) }
            let img = v.proofRender(scale: k, clear: ground), b = v.renderer.bubble, w = cs.focalWashOpacity
            v.proofCard(nil)
            for _ in 0..<closeFrames { v.proofStep(dt: MapProofHarness.dt) }
            v.proofEnd()
            MapMetalView.debugNoBubble = false
            return (img, b, w)
        }
        let flatOn = midStill(noBubble: false, orbs: .flat), flatOff = midStill(noBubble: true, orbs: .flat)
        let A = rgbx(flatOn.0), B = rgbx(flatOff.0)
        let same = A != nil && B != nil && A!.px == B!.px
        row("(c) Flat on New: no bubble instance, wash 1, the mid-morph still byte-identical with the bubble code off",
            bubbleSeen == 0 && flatOn.1 == nil && flatOn.2 == 1 && same,
            "bubble at the renders \(bubbleSeen) · at mid \(flatOn.1 == nil ? "none" : "drawn") · wash \(f(flatOn.2)) · stills \(same ? "byte-identical" : "differ") (\(A?.px.count ?? 0) bytes)")
        // (b) "All Good Flow" and "Reveal": the bubble every frame of the open.
        for mode in [GoodFlowMapOrbs.all, .reveal] {
            let name = mode == .all ? "All Good Flow" : "Reveal"
            set.orbs = mode
            v.proofBegin(); v.proofSetCamera(camAt, scale: scale)
            for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
            v.debugFillStillsNow(); v.proofStep(dt: MapProofHarness.dt)
            guard let i = v.model.library.index[x] else { continue }
            let rl0 = v.renderer.drawnCPU(slot: i).map { $0.p5.z * $0.p5.w } ?? 0
            v.proofCard(x)
            var frames = 0, drawn = 0, dA: Float = 0, dW: CGFloat = 0, dC: CGFloat = 0, dR: CGFloat = 0, fadedOut = 0, minRL: Float = 1
            var px: (mean: Double, max: Int, n: Int, of: Int)?, pxAt = "", pxAlpha: Float = 0
            for _ in 0..<openFrames {
                v.proofStep(dt: MapProofHarness.dt)
                // The pixels at the first frame with morph ≥ 0.3: the same frame with and without the bubble (proofRender
                // does not run the frame).
                if px == nil, cs.focalMorph >= 0.3, let b = v.renderer.bubble {
                    let withB = v.proofRender(scale: k, clear: ground)
                    v.renderer.bubble = nil
                    let withoutB = v.proofRender(scale: k, clear: ground)
                    v.renderer.bubble = b
                    let r = CGFloat(b.p0.z * b.p0.w) / v.model.camera.scale
                    px = discDelta(withB, withoutB, centre: cs.focalNodeScreenPosition, radius: r * 0.8, k: k)
                    pxAt = "progress \(f(cs.focalScaleProgress)) morph \(f(cs.focalMorph)) bubble r \(f(r))"; pxAlpha = b.p2.x
                }
                guard let o = v.renderer.drawnCPU(slot: i) else { continue }
                frames += 1
                let rl = o.p5.z * o.p5.w
                minRL = min(minRL, rl)
                let m = cs.focalMorph, d = cs.focalNodeDiameter
                let fin = cs.focalNodeFinalDiameter > 0 ? cs.focalNodeFinalDiameter : d
                // 4.6c (S2) — the copy is the orb as drawn (its own reveal blend) at alpha (1 − morph); the wash is off
                // while it draws (Flat × (1 − r) is in the copy already), 1 when no still shows.
                let wantA: Float = rl > 0 ? Float(1 - m) : 0
                dW = max(dW, abs(cs.focalWashOpacity - (rl > 0 ? 0 : 1)))
                if let b = v.renderer.bubble {
                    drawn += 1
                    dA = max(dA, abs(b.p2.x - wantA))
                    let cv = v.model.camera.worldToView(CGPoint(x: CGFloat(b.p0.x), y: CGFloat(b.p0.y)))
                    dC = max(dC, hypot(cv.x - cs.focalNodeScreenPosition.x, cv.y - cs.focalNodeScreenPosition.y))
                    dR = max(dR, abs(CGFloat(b.p0.z * b.p0.w) / v.model.camera.scale - (d + (fin - d) * m) / 2))
                    if v.model.orbs.alpha[i] == 0, b.p2.x > 0 { fadedOut += 1 }
                } else if wantA > 1e-6 { dA = max(dA, wantA) }
            }
            v.proofCard(nil)
            var washEnd: CGFloat = -1, bubbleClosing = 0
            var washClosingMin: CGFloat = 1
            for _ in 0..<closeFrames {
                v.proofStep(dt: MapProofHarness.dt); if v.renderer.bubble != nil { bubbleClosing += 1 }
                washEnd = cs.focalWashOpacity; washClosingMin = min(washClosingMin, washEnd)
            }
            v.proofEnd()
            if rl0 <= 0 && minRL <= 0 {
                lines.append("INFO (b) \(name): the orb shows no still at this framing (reveal × landed \(rl0)): nothing to draw")
                row("(b) \(name): no still → no bubble, wash 1", drawn == 0 && dW <= 1e-6, "bubble frames \(drawn) · wash max Δ \(f(dW))")
                continue
            }
            row("(b) \(name): bubble alpha = 1 − morph (the copy blends its own reveal), wash 0 while it draws, every frame of the open",
                frames == openFrames && drawn > 0 && dA <= 1e-6 && dW <= 1e-6,
                "reveal × landed at the start \(String(format: "%.3f", rl0)) (min \(String(format: "%.3f", minRL))) · bubble on \(drawn)/\(frames) frames · max Δ alpha \(String(format: "%.2e", dA)) · wash \(String(format: "%.2e", Double(dW)))")
            row("(b) \(name): the bubble at the published centre and the overlay's width (≤ 0.5 pt); it stays once the orb faded out",
                drawn > 0 && dC <= 0.5 && dR <= 0.5 && fadedOut > 0, "max Δ centre \(f(dC)) · radius \(f(dR)) pt · frames with the orb at alpha 0 and the picture on \(fadedOut)")
            row("(b) \(name): the pixels see the picture (the same frame with vs without the bubble, morph ≥ 0.3)",
                (px?.n ?? 0) > (px?.of ?? 0) / 4, "\(pxAt) · alpha \(String(format: "%.3f", pxAlpha)) · \(td(px))")
            row("(b) \(name): the close draws no picture and keeps the wash at 1 (the text never floats on nothing)",
                bubbleClosing == 0 && washEnd == 1 && washClosingMin == 1,
                "bubble frames while closing \(bubbleClosing) · wash min while closing \(f(washClosingMin)) · at the end \(f(washEnd))")
        }
        // 4.6c (review S2, lead ruling) — at morph 0 the bubble IS the orb as drawn, at a partial reveal too: "All Good
        // Flow" with the reveal held at 0.5 (landed 1 → r 0.5), the first frames of the open (morph 0): the frame with the
        // bubble vs the same frame with the bubble code off (the orb drawn as it is), inside the orb's disc, the orb's Map title
        // hidden in every render, and the other titles and the pills (`debugBare`: the copy is drawn over them, as the
        // SwiftUI bubble is); control: the
        // old formula (alpha (1 − m) × r over the orb) differs there.
        do {
            set.orbs = .all
            MapMetalView.debugRevealOverride = 0.5
            MapMetalRenderer.debugBare = true   // the orbs and the bubble only: neighbours' titles and the pills out of the read
            defer { MapMetalView.debugRevealOverride = nil; MapMetalView.debugOldBubble = false; MapMetalRenderer.debugBare = false }
            v.proofBegin(); v.proofSetCamera(camAt, scale: scale)
            for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
            v.debugFillStillsNow()
            for _ in 0..<40 { v.proofStep(dt: MapProofHarness.dt) }   // the 0.2 s land fade ends: landed 1
            let atRest = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
            let restDisc = v.debugOrbCircle(x) ?? (.zero, 0)
            v.proofCard(x)
            v.proofStep(dt: MapProofHarness.dt)
            let rl = v.model.library.index[x].flatMap { v.renderer.drawnCPU(slot: $0) }.map { $0.p5.z * $0.p5.w } ?? -1
            let m0 = cs.focalMorph, b0 = v.renderer.bubble
            let withB = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
            MapMetalView.debugNoBubble = true; v.debugStepBubbleOnly()
            let without = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)   // re-uploads: the orb as drawn, no copy
            MapMetalView.debugNoBubble = false
            MapMetalView.debugOldBubble = true   // control: 4.4's formula on the same frame
            v.debugStepBubbleOnly()
            let old = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
            MapMetalView.debugOldBubble = false
            v.debugStepBubbleOnly()
            let disc = v.debugOrbCircle(x) ?? (.zero, 0)
            do {   // the pair for a look (the app's tmp/morph-stills)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("morph-stills")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for (img, name) in [(withB, "s2-bubble.png"), (without, "s2-orb.png"), (old, "s2-4.4.png")] {
                    if let img, let d = UIImage(cgImage: img).pngData() { try? d.write(to: dir.appendingPathComponent(name)) }
                }
                lines.append(String(format: "INFO S2 disc centre %.1f, %.1f r %.1f pt (× %.0f px)", disc.0.x, disc.0.y, disc.1, k))
            }
            // Inside 0.75 r: past it a neighbour's soft edge overlaps this orb at this framing, and the bubble is drawn over it
            // (as the SwiftUI bubble is) where the orb as drawn sits under it — the whole disc is an INFO.
            let inner = discDelta(withB, without, centre: disc.0, radius: disc.1 * 0.75, k: k)
            let whole = discDelta(withB, without, centre: disc.0, radius: disc.1, k: k)
            let ctl = discDelta(old, without, centre: disc.0, radius: disc.1 * 0.75, k: k)
            let rest = discDelta(atRest, without, centre: restDisc.0, radius: restDisc.1 * 0.95, k: k)
            lines.append("INFO S2 frame: reveal × landed \(String(format: "%.3f", rl)) · morph \(f(m0)) · bubble alpha \(b0.map { String(format: "%.3f", $0.p2.x) } ?? "none") · the frame vs the orb at rest before the card (camera glide 1 frame): \(td(rest))")
            row("S2 · at morph 0, reveal 0.5: the bubble region = the orb as drawn (≤ 2/255 inside 0.75 r)",
                abs(rl - 0.5) < 0.01 && m0 == 0 && b0 != nil && (inner?.max ?? 99) <= 2,
                "inside 0.75 r: \(td(inner)) · whole disc (a neighbour's edge under the bubble): \(td(whole)) · control (4.4's alpha (1 − m) × r over the orb): \(td(ctl))")
            row("S2 · control: 4.4's formula differs there (the row can fail)", (ctl?.max ?? 0) > 2, td(ctl))
            MapMetalRenderer.debugBare = false
            // T's still at morph ≈ 0.3 (Metal only: the SwiftUI title / summary / card are not in it), new and 4.4's.
            var shot = false
            for _ in 0..<openFrames where !shot {
                v.proofStep(dt: MapProofHarness.dt)
                if cs.focalMorph >= 0.3 {
                    shot = true
                    let a = v.proofRender(scale: k, clear: ground)
                    MapMetalView.debugOldBubble = true; v.debugStepBubbleOnly()
                    let b = v.proofRender(scale: k, clear: ground)
                    MapMetalView.debugOldBubble = false; v.debugStepBubbleOnly()
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("morph-stills")
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    func png(_ img: CGImage?, _ name: String) {
                        guard let img, let d = UIImage(cgImage: img).pngData() else { return }
                        try? d.write(to: dir.appendingPathComponent(name))
                    }
                    png(a, "bubble-reveal05-morph03-new.png"); png(b, "bubble-reveal05-morph03-4.4.png")
                    lines.append("INFO stills at morph \(f(cs.focalMorph)) (reveal 0.5, Metal only) → \(dir.path)")
                }
            }
            v.proofCard(nil)
            for _ in 0..<closeFrames { v.proofStep(dt: MapProofHarness.dt) }
            v.proofEnd()
        }
        return MapNewMapSelfTest.head("MapCardMorphSelfTest", lines)
    }
}

// MARK: - 2d · stage 4 · 4.6f — the bubble's open on the LIVE reveal (no `debugRevealOverride`)

@MainActor
enum MapBubbleLiveSelfTest {
    /// Inside `frac` × the current disc of `a` (centre `ca`, radius `ra`, view pt) against `b` sampled at the same place
    /// relative to its own disc (`cb`, `rb`): the orb as drawn moved and resized with the camera / the card's damp is still
    /// the same picture. Max channel Δ (0…255), pixels > 8, pixels read.
    static func scaledDelta(_ a: CGImage?, _ ca: CGPoint, _ ra: CGFloat, _ b: CGImage?, _ cb: CGPoint, _ rb: CGFloat,
                            frac: CGFloat, k: CGFloat, blur: Bool = false) -> (mean: Double, max: Int, n: Int, of: Int)? {
        guard let A = MapCardMorphSelfTest.rgbx(a), let B = MapCardMorphSelfTest.rgbx(b), A.w == B.w, A.h == B.h, ra > 0, rb > 0
        else { return nil }
        let r = ra * frac
        var sum = 0.0, mx = 0, n = 0, of = 0
        let x0 = max(0, Int((ca.x - r) * k)), x1 = min(A.w - 1, Int((ca.x + r) * k))
        let y0 = max(0, Int((ca.y - r) * k)), y1 = min(A.h - 1, Int((ca.y + r) * k))
        guard x0 <= x1, y0 <= y1 else { return nil }
        for y in y0...y1 { for x in x0...x1 {
            let dx = (CGFloat(x) + 0.5) / k - ca.x, dy = (CGFloat(y) + 0.5) / k - ca.y
            guard dx * dx + dy * dy <= r * r else { continue }
            // b sampled bilinearly at the same place in its own disc (a fractional shift is not a difference); `blur`: both
            // read as a 3 × 3 px mean (the look's grain is hashed per SCREEN pixel, so a moved orb's grain differs pixel
            // by pixel while its picture does not: MapMetal.metal `mmHash(in.pos.xy)`)
            let taps: [(Int, Int)] = blur ? [(-1, -1), (0, -1), (1, -1), (-1, 0), (0, 0), (1, 0), (-1, 1), (0, 1), (1, 1)] : [(0, 0)]
            var inside = true
            var av = [CGFloat](repeating: 0, count: 3), bv = [CGFloat](repeating: 0, count: 3)
            for (ox, oy) in taps {
                let axp = min(max(x + ox, 0), A.w - 1), ayp = min(max(y + oy, 0), A.h - 1)
                let o = (ayp * A.w + axp) * 4
                for ch in 0..<3 { av[ch] += CGFloat(A.px[o + ch]) }
                let ddx = (CGFloat(axp) + 0.5) / k - ca.x, ddy = (CGFloat(ayp) + 0.5) / k - ca.y
                let fx = (cb.x + ddx / ra * rb) * k - 0.5, fy = (cb.y + ddy / ra * rb) * k - 0.5
                let bx = Int(fx.rounded(.down)), by = Int(fy.rounded(.down))
                guard bx >= 0, by >= 0, bx + 1 < B.w, by + 1 < B.h else { inside = false; break }
                let tx = fx - CGFloat(bx), ty = fy - CGFloat(by)
                for ch in 0..<3 {
                    let q00 = (by * B.w + bx) * 4 + ch, q10 = q00 + 4, q01 = q00 + B.w * 4, q11 = q01 + 4
                    let top = CGFloat(B.px[q00]) * (1 - tx) + CGFloat(B.px[q10]) * tx
                    let bot = CGFloat(B.px[q01]) * (1 - tx) + CGFloat(B.px[q11]) * tx
                    bv[ch] += top * (1 - ty) + bot * ty
                }
            }
            guard inside else { continue }
            let nt = CGFloat(taps.count)
            let d = (0..<3).map { abs(Int((av[$0] / nt).rounded()) - Int((bv[$0] / nt).rounded())) }.max() ?? 0
            sum += Double(d); mx = max(mx, d); of += 1; if d > 8 { n += 1 }
        } }
        return (sum / Double(max(of, 1)), mx, n, of)
    }

    /// `-MapBubbleLiveSelfTest` (with `-OpenMap -MapRenderer new`; Mac and iPhone), on the harness clock, "Orbs" = Reveal
    /// with the reveal as the Map computes it (no override): an orb whose reveal is partial is hovered, pressed and clicked
    /// through the Map's own tap path (`tapped`: the async `cardedNodeID` write, as a real click), then every frame to
    /// morph 0.2 is logged (progress, morph, the orb's drawn size, its reveal column, its instance's landed / reveal / fill
    /// as uploaded, `bubbleHides`, the copy's alpha / reveal / centre / width) and rendered (orbs only: `debugBare`, the
    /// orb's Map title hidden). Rows: (1) until the copy starts to grow (morph 0), inside 0.75 r the pixels ≈ the orb as
    /// drawn just before the click (max channel Δ ≤ 8 on ≥ 99 %; the disc read relative to its centre and radius, so the
    /// camera's glide and the card's damp move / resize it); (2) to morph 0.2 the orb-or-copy keeps the pre-click blend
    /// (reveal, landed) and the copy's alpha is 1 − morph; (3) control: the same frame with the bubble code off is not the
    /// orb as drawn (the pixels see a pale orb). A centred orb (no glide) and, when there is one, an off-centre one.
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func f(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty, let cs = v.canvasState else {
            return "[MapBubbleLiveSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        let k: CGFloat = 2
        let ground = MapProofHarness.groundRGB(dark: !v.appearanceIsLight)
        let set = GoodFlowMapSettings.shared, orbsBefore = set.orbs
        let orbsStored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[GoodFlowMapSettings.K.orbs]
        defer {
            MapMetalRenderer.debugBare = false; MapMetalView.debugNoBubble = false
            if set.orbs != orbsBefore { set.orbs = orbsBefore }
            if orbsStored == nil { UserDefaults.standard.removeObject(forKey: GoodFlowMapSettings.K.orbs) }
        }
        if set.orbs != .reveal { set.orbs = .reveal }
        let lib = v.model.library
        let n = CGFloat(max(lib.count, 1))
        let mid = CGPoint(x: (0..<lib.count).map { CGFloat(lib.home[$0].x) }.reduce(0, +) / n,
                          y: (0..<lib.count).map { CGFloat(lib.home[$0].y) }.reduce(0, +) / n)
        let size = v.bounds.size, vc = CGPoint(x: size.width / 2, y: size.height / 2)
        lines.append("INFO view \(Int(size.width)) × \(Int(size.height)) · dials S \(MapReveal.dials.startsAt) R \(MapReveal.dials.ring) k \(MapReveal.dials.soft) · Config cardsSelection \(v.model.config.cardsSelection) pinCardedOrb \(v.model.config.pinCardedOrb)")

        /// Settle a framing and fill the stills (landed 1).
        func settle(_ pos: CGPoint, _ scale: CGFloat) {
            v.proofBegin(); v.proofSetCamera(pos, scale: scale)
            for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
            v.debugFillStillsNow()
            for _ in 0..<40 { v.proofStep(dt: MapProofHarness.dt) }
        }
        /// The orbs on screen (inside 85 % of the view) with a partial reveal and a landed still: (slot, reveal, view dist).
        func partial() -> [(slot: Int, r: Float, dist: CGFloat)] {
            var out: [(Int, Float, CGFloat)] = []
            for i in 0..<lib.count where i < v.revealColumn.count {
                let r = v.revealColumn[i]
                guard r >= 0.25, r <= 0.75, let o = v.renderer.drawnCPU(slot: i), o.p5.z >= 1, v.model.orbs.alpha[i] >= 1,
                      let p = v.debugOrbViewPoint(lib.ids[i]) else { continue }
                guard abs(p.x - vc.x) < size.width * 0.425, abs(p.y - vc.y) < size.height * 0.425 else { continue }
                out.append((i, r, hypot(p.x - vc.x, p.y - vc.y)))
            }
            return out.sorted { $0.2 < $1.2 }
        }
        // The framings: the layout's centre at a few scales. Centred (no glide): an orb re-framed on its own home whose
        // reveal is still partial there (by its drawn size: zoomed out, as the real check's ⌘− ⌘−); off-centre (the card
        // glides the camera): the first partial orb past the ring's partial band's inner edge.
        // 2d · amend k · k.5b — both from the RESOLVED dials (`MapReveal.dials`), not constants: the off-centre distance is
        // 0.9 × R ÷ (1 + k) (= 180 pt at the pre-k.1 dials R 300, k 0.5, the old constant; 75.2 pt at T's R 167, k 1.0,
        // whose band is 83.5–167 pt, inside the old 180); a centred orb not found at the fixed scales is searched for at the
        // scale where its drawn size sits mid-ramp, D* = S × (1 + k ÷ 2) (the size ramp runs S … S × (1 + k)).
        let dl = MapReveal.dials
        let offMin = CGFloat(0.9 * dl.ring / (1 + max(dl.soft, 0)))
        let dMid = dl.startsAt * (1 + max(dl.soft, 0) / 2)
        lines.append(String(format: "INFO framings from the dials: off-centre ≥ %.1f pt from the view's centre · centred target D %.1f pt", Double(offMin), dMid))
        var centred: (name: String, pos: CGPoint, scale: CGFloat, slot: Int)?
        var offCentre: (name: String, pos: CGPoint, scale: CGFloat, slot: Int)?
        for s: CGFloat in [1.0, 1.4, 1.8, 2.25, 2.7, 3.2] where centred == nil || offCentre == nil {
            settle(mid, s)
            let cand = partial()
            if offCentre == nil, let b = cand.first(where: { $0.dist > offMin }) { offCentre = ("off-centre", mid, s, b.slot) }
            guard centred == nil else { continue }
            // the orbs nearest the layout's centre, each re-framed on its own home (at the view's centre the ring is 1
            // and the reveal is its drawn size alone)
            let near = (0..<lib.count).sorted {
                hypot(CGFloat(lib.home[$0].x) - mid.x, CGFloat(lib.home[$0].y) - mid.y) < hypot(CGFloat(lib.home[$1].x) - mid.x, CGFloat(lib.home[$1].y) - mid.y)
            }
            for a in near.prefix(16) where centred == nil {
                let home = CGPoint(x: CGFloat(lib.home[a].x), y: CGFloat(lib.home[a].y))
                settle(home, s)
                if a < v.revealColumn.count, v.revealColumn[a] >= 0.15, v.revealColumn[a] <= 0.85,
                   (v.renderer.drawnCPU(slot: a)?.p5.z ?? 0) >= 1, v.model.orbs.alpha[a] >= 1 { centred = ("centred", home, s, a) }
            }
        }
        if centred == nil {   // k.5b — bisect (log scale, 0.5 … 4) for the scale that puts a near orb's drawn size mid-ramp: the
            // drawn size is not ∝ 1 / scale (growing near the ring), so a proportional step overshoots
            let near = (0..<lib.count).sorted {
                hypot(CGFloat(lib.home[$0].x) - mid.x, CGFloat(lib.home[$0].y) - mid.y) < hypot(CGFloat(lib.home[$1].x) - mid.x, CGFloat(lib.home[$1].y) - mid.y)
            }
            var tried: [String] = []
            for a in near.prefix(4) where centred == nil {
                let home = CGPoint(x: CGFloat(lib.home[a].x), y: CGFloat(lib.home[a].y))
                var lo = log(0.5), hi = log(4.0)   // lo: drawn larger than mid-ramp, hi: smaller
                var path: [String] = []
                for _ in 0..<10 where centred == nil {
                    let s = CGFloat(exp((lo + hi) / 2))
                    settle(home, s)
                    let D = (a < v.model.orbs.onScreenDiameter.count ? v.model.orbs.onScreenDiameter[a] : nil) ?? 0
                    let col = a < v.revealColumn.count ? v.revealColumn[a] : -1
                    path.append(String(format: "%.2f→%.0f/%.2f", Double(s), D, Double(col)))
                    if col >= 0.15, col <= 0.85, (v.renderer.drawnCPU(slot: a)?.p5.z ?? 0) >= 1, v.model.orbs.alpha[a] >= 1 {
                        centred = ("centred", home, s, a)
                    } else if D > dMid { lo = log(Double(s)) } else { hi = log(Double(s)) }
                }
                tried.append("slot \(a): " + path.joined(separator: " "))
            }
            lines.append("INFO centred, the scale search (scale→D/reveal): " + tried.joined(separator: " · ") + (centred.map { String(format: " → slot %d at scale %.3f", $0.slot, Double($0.scale)) } ?? " → none"))
        }
        let picks = [centred, offCentre].compactMap { $0 }
        if centred == nil { lines.append("INFO no centred orb with a partial reveal at these scales") }
        guard !picks.isEmpty else {
            v.proofEnd()
            return MapNewMapSelfTest.head("MapBubbleLiveSelfTest", lines + ["INVALID no orb with a partial reveal at any framing"])
        }
        for pk in picks {
            let x = lib.ids[pk.slot], i = pk.slot
            MapMetalRenderer.debugBare = false
            settle(pk.pos, pk.scale)
            guard let p = v.debugOrbViewPoint(x) else { continue }
            // The real click's shape: the pointer onto the orb (hover, 0.8 s), the press (touch input, 80 ms), the lift.
            v.proofHover(at: p)
            for _ in 0..<96 { v.proofStep(dt: MapProofHarness.dt) }
            c.noteMapInput(.touch)
            for _ in 0..<10 { v.proofStep(dt: MapProofHarness.dt) }
            MapMetalRenderer.debugBare = true
            let pre = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
            let preDisc = v.debugOrbCircle(x) ?? (.zero, 0)
            let pre5 = v.renderer.drawnCPU(slot: i)?.p5 ?? .zero
            let preCam = v.model.camera.position
            lines.append(String(format: "INFO %@ orb %@ · scale %.3f · at (%.1f, %.1f) r %.2f pt · reveal %.3f landed %.3f · hover %@",
                                pk.name, String(x.prefix(8)), Double(pk.scale), preDisc.0.x, preDisc.0.y, preDisc.1, pre5.w, pre5.z,
                                v.model.hover.id == x ? "on it" : (v.model.hover.id.map { String($0.prefix(8)) } ?? "none")))
            c.tapped(at: v.model.camera.viewToWorld(p), isDoubleTap: false, modifiers: [])
            try? await Task.sleep(nanoseconds: 30_000_000)   // the tap's async `cardedNodeID` write
            lines.append("INFO \(pk.name) after the click: cardedNodeID \(cs.cardedNodeID == x ? "= orb" : (cs.cardedNodeID ?? "nil"))")
            var barFrames = 0, barFail = 0, worst = "", holdFail = 0, holdFrames = 0, ctl: (mean: Double, max: Int, n: Int, of: Int)?
            var lastM0Frame = -1, barWorst = 0.0
            for fr in 0..<150 {
                v.proofStep(dt: MapProofHarness.dt)
                let m = cs.focalMorph, prog = cs.focalScaleProgress
                let o = v.renderer.drawnCPU(slot: i)
                let up = v.renderer.drawn(slot: i)
                let b = v.renderer.bubble
                let D = v.model.orbs.onScreenDiameter[i] ?? 0
                let col = i < v.revealColumn.count ? v.revealColumn[i] : -1
                let img = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
                // the disc now: the copy's (centre, width) when it draws, else the orb's own
                var cNow = v.debugOrbCircle(x) ?? (.zero, 0)
                if let b { cNow = (v.model.camera.worldToView(CGPoint(x: CGFloat(b.p0.x), y: CGFloat(b.p0.y))), CGFloat(b.p0.z * b.p0.w) / v.model.camera.scale) }
                let d1 = scaledDelta(img, cNow.0, cNow.1, pre, preDisc.0, preDisc.1, frac: 0.75, k: k)
                let db = scaledDelta(img, cNow.0, cNow.1, pre, preDisc.0, preDisc.1, frac: 0.75, k: k, blur: true)
                // the bar's read: per pixel when the orb stays where it was; when the camera glides, the 3 × 3 mean (grain)
                let glides = hypot(v.model.camera.position.x - preCam.x, v.model.camera.position.y - preCam.y) > 0.01
                let d = glides ? db : d1
                let pct = d.map { Double($0.n) / Double(max($0.of, 1)) } ?? 1
                lines.append(String(format: "FRAME %@ %3d prog %.3f morph %.3f carded %d active %d · D %.2f col %.3f · orb landed %.3f reveal %.3f alpha %.3f fill-up %.2g · hides %@ · copy %@ · cam (%.1f, %.1f) · Δ0.75r max %d, %.2f%% > 8 (mean %.2f, %d px) · 3×3 max %d, %.2f%%",
                                    pk.name, fr, prog, m, cs.cardedNodeID == x ? 1 : 0, v.model.card.activeID == x ? 1 : 0, D, col,
                                    o?.p5.z ?? -1, o?.p5.w ?? -1, v.model.orbs.alpha[i], up?.p2.x ?? -1,
                                    v.renderer.bubbleHides.map { "\($0)" } ?? "nil",
                                    b.map { String(format: "alpha %.3f reveal %.3f landed %.3f at (%.1f, %.1f) w %.2f", $0.p2.x, $0.p5.w, $0.p5.z, cNow.0.x, cNow.0.y, cNow.1 * 2) } ?? "none",
                                    v.model.camera.position.x - preCam.x, v.model.camera.position.y - preCam.y,
                                    d1?.max ?? -1, d1.map { Double($0.n) / Double(max($0.of, 1)) * 100 } ?? -1, d1?.mean ?? -1, d1?.of ?? 0,
                                    db?.max ?? -1, db.map { Double($0.n) / Double(max($0.of, 1)) * 100 } ?? -1))
                if fr == 0 && glides { lines.append("INFO \(pk.name): the camera glides; the bar reads the 3 × 3 mean (the grain is per screen pixel)") }
                if m <= 0 {   // (1) until the copy starts to grow
                    barFrames += 1; lastM0Frame = fr
                    if pct > 0.01 || d == nil { barFail += 1; if worst.isEmpty { worst = String(format: "frame %d prog %.3f: max %d, %.2f%% > 8%@", fr, prog, d?.max ?? -1, pct * 100, glides ? " (3 × 3)" : "") } }
                    barWorst = max(barWorst, pct)
                }
                if m <= 0.2 {   // (2) the pre-click blend held by the orb or the copy
                    holdFrames += 1
                    let shown: SIMD4<Float>? = b != nil ? b!.p5 : ((up?.p2.x ?? 0) > 0.01 ? o?.p5 : nil)
                    let wantAlpha: Float = Float(1 - m)
                    let ok = shown.map { abs($0.w - pre5.w) < 1e-4 && abs($0.z - pre5.z) < 1e-4 } == true
                        && (b == nil ? v.model.card.activeID != x || prog <= 0 : abs(b!.p2.x - wantAlpha) < 1e-5)
                    if !ok { holdFail += 1 }
                }
                if m > 0.2 { break }
            }
            // (3) control at the last morph-0 frame's state is gone; take it now: the bubble code off on the current frame
            // vs with — no: re-run the click to the last morph-0 frame and render it with the bubble code off.
            if lastM0Frame >= 0 {
                cs.cardedNodeID = nil
                for _ in 0..<150 { v.proofStep(dt: MapProofHarness.dt) }
                MapMetalRenderer.debugBare = false
                settle(pk.pos, pk.scale)
                v.proofHover(at: p)
                for _ in 0..<96 { v.proofStep(dt: MapProofHarness.dt) }
                c.noteMapInput(.touch)
                for _ in 0..<10 { v.proofStep(dt: MapProofHarness.dt) }
                MapMetalRenderer.debugBare = true
                c.tapped(at: v.model.camera.viewToWorld(p), isDoubleTap: false, modifiers: [])
                try? await Task.sleep(nanoseconds: 30_000_000)
                for _ in 0...lastM0Frame { v.proofStep(dt: MapProofHarness.dt) }
                MapMetalView.debugNoBubble = true; v.debugStepBubbleOnly()
                let off = v.proofRender(scale: k, clear: ground, hidingTitleOf: x)
                MapMetalView.debugNoBubble = false; v.debugStepBubbleOnly()
                let cNow = v.debugOrbCircle(x) ?? (.zero, 0)
                ctl = scaledDelta(off, cNow.0, cNow.1, pre, preDisc.0, preDisc.1, frac: 0.75, k: k,
                                  blur: hypot(v.model.camera.position.x - preCam.x, v.model.camera.position.y - preCam.y) > 0.01)
            }
            row("(1) \(pk.name): click → morph 0 (the copy not grown yet), inside 0.75 r = the orb as drawn before the click (Δ ≤ 8 on ≥ 99 %, every frame)",
                barFrames > 0 && barFail == 0, "\(barFrames) frames, \(barFail) over · worst \(String(format: "%.2f", barWorst * 100)) % > 8\(worst.isEmpty ? "" : " · first: " + worst)")
            row("(2) \(pk.name): click → morph 0.2, the orb-or-copy keeps the pre-click blend (reveal \(String(format: "%.3f", pre5.w)), landed \(String(format: "%.3f", pre5.z))); the copy's alpha 1 − morph",
                holdFrames > 0 && holdFail == 0, "\(holdFrames) frames, \(holdFail) not")
            row("(3) \(pk.name) control: the last morph-0 frame with the bubble code off is not the orb as drawn (the read sees a pale orb)",
                ctl.map { Double($0.n) / Double(max($0.of, 1)) > 0.01 } == true,
                ctl.map { String(format: "max %d, %d of %d px > 8 (mean %.2f)", $0.max, $0.n, $0.of, $0.mean) } ?? "no morph-0 frame")
            MapMetalRenderer.debugBare = false
            cs.cardedNodeID = nil
            v.proofHover(at: nil)
            for _ in 0..<150 { v.proofStep(dt: MapProofHarness.dt) }
            v.proofEnd()
        }
        // 2d · stage 5 · 5.7a (review S1) — the hold across a flip, and a re-click on the frame after a close (the frame
        // whose column the card's damp shrank). On the first pick's orb; the card opened by the click's write.
        if let pk = picks.first {
            let x = lib.ids[pk.slot], i = pk.slot
            func step(_ n: Int) { for _ in 0..<n { v.proofStep(dt: MapProofHarness.dt) } }
            func hs(_ h: (id: String, reveal: Float)?) -> String {
                h.map { String(format: "(%@, %.3f)", String($0.id.prefix(8)), $0.reveal) } ?? "none"
            }
            func openFresh() -> Float {   // no card, the framing settled, then the click's write: the pre-click reveal
                cs.cardedNodeID = nil; step(150)
                settle(pk.pos, pk.scale)
                let r0 = i < v.revealColumn.count ? v.revealColumn[i] : -1
                cs.cardedNodeID = x
                return r0
            }
            // (4) the card open, the Map flips away (detach); on Today the card is closed and opened again; the Map flips
            // back (attach) with that card current: the hold from before the flip must not come back.
            let r4 = openFresh(); step(150)
            let h0 = v.debugCardRevealHeld
            c.detach()
            cs.cardedNodeID = nil; cs.cardedNodeID = x   // on Today: closed, opened again
            c.attach(v)
            step(4)
            let h1 = v.debugCardRevealHeld
            row("(4) flip away with the card open, close + reopen on Today, flip back: the hold from before the flip is gone",
                h0?.id == x && h1 == nil,
                "pre-click reveal \(String(format: "%.3f", r4)) · held before the flip \(hs(h0)) · after the flip back \(hs(h1)) · progress \(f(v.model.card.progress))")
            // (5) the card open; closed; clicked again on the next frame (the close's frame grew the orb under the damp):
            // the hold is the open's capture, not that frame's shrunk column. (5c) control: clicked again 30 frames after
            // the close (the orb regrown): a fresh capture = the live column.
            let r5 = openFresh(); step(150)
            let hOpen = v.debugCardRevealHeld
            cs.cardedNodeID = nil; step(1)
            let colClose = i < v.revealColumn.count ? v.revealColumn[i] : -1
            cs.cardedNodeID = x; step(1)
            let h2 = v.debugCardRevealHeld
            lines.append(String(format: "INFO (5) pre-click reveal %.3f · held while open %@ · the close frame's column %.3f%@ · progress at the re-click %.3f",
                                r5, hs(hOpen), colClose, abs(colClose - (hOpen?.reveal ?? colClose)) > 0.02 ? " (shrunk)" : " (NOT shrunk: the row cannot fail)",
                                Double(v.model.card.progress)))
            row("(5) re-click on the frame after the close: the hold = the open's capture, not the close frame's shrunk column",
                hOpen?.id == x && h2?.id == x && abs((h2?.reveal ?? -9) - (hOpen?.reveal ?? 9)) < 1e-4,
                "held while open \(hs(hOpen)) · after the re-click \(hs(h2)) · the close frame's column \(String(format: "%.3f", colClose))")
            let r5c = openFresh(); step(150)
            cs.cardedNodeID = nil; step(30)
            let colLater = i < v.revealColumn.count ? v.revealColumn[i] : -1
            cs.cardedNodeID = x; step(1)
            let h3 = v.debugCardRevealHeld
            row("(5c) control: re-click 30 frames after the close (the orb regrown): a fresh capture = the column before the re-click",
                h3?.id == x && abs((h3?.reveal ?? -9) - colLater) < 1e-4,
                "pre-click reveal \(String(format: "%.3f", r5c)) · column 30 frames after the close \(String(format: "%.3f", colLater)) · held \(hs(h3))")
            cs.cardedNodeID = nil; step(150)
            v.proofEnd()
        }
        return MapNewMapSelfTest.head("MapBubbleLiveSelfTest", lines)
    }
}

// MARK: - 2d · stage 4 · 4.5 — the haptics, Today vs New

@MainActor
enum MapHapticsSelfTest {
    /// `-MapHapticsSelfTest` (with `-OpenMap -MapRenderer today`; the iPhone Simulator, also runs on the Mac), on the harness
    /// clock, the recorder in `MapHaptics` on: one scripted sequence on Today, then a live flip and the same on New:
    ///  - a pan at the graze scenario's three speeds (the browse ticks: `graze`);
    ///  - a tap on the orb nearest the centre through the controller's tap path (`commit`), the card open, then closed;
    ///  - an entry added through the sync (`dropIn`), then removed again.
    /// Row: the sequences equal (kind, id, intensity ≤ 1e-6). Control: Today's sequence holds each kind (the recorder sees
    /// them). Not driven: `detail` and `release` (the SwiftUI card overlay over both Maps, one view: window F / stage 7).
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty else {
            return "[MapHapticsSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        let frs = MapProofHarness.framings(scene0)
        guard frs.count > 1 else { return "[MapHapticsSelfTest] FAIL — no framing" }
        let pick = frs[1].position
        let lib0 = scene0.proofLibrary
        // The added entry (as MapRingsSelfTest's): a copy of the first entry, 60 pt right of it.
        let newID = "HAPTICS-ADDED-0001"
        var added: (node: Node, pos: [String: CanvasPosition], radii: [String: CGFloat])?
        if let src = lib0.nodes.sorted(by: { $0.id < $1.id }).first, let data = try? JSONEncoder().encode(src),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj["id"] = newID; obj["title"] = "Haptics entry"
            if let d2 = try? JSONSerialization.data(withJSONObject: obj), let node = try? JSONDecoder().decode(Node.self, from: d2) {
                var pos = lib0.positions, radii = lib0.radii
                let p = lib0.positions[src.id] ?? CanvasPosition(x: 0, y: 0)
                pos[newID] = CanvasPosition(x: p.x + 60, y: p.y)
                radii[newID] = lib0.radii[src.id] ?? 30
                added = (node, pos, radii)
            }
        }
        typealias Rec = (kind: String, id: String?, intensity: CGFloat)
        func sequence(_ h: any MapDebugHooks, _ ctl: MapController) async -> [Rec] {
            func step(_ n: Int) { for _ in 0..<n { h.proofStep(dt: MapProofHarness.dt) } }
            h.proofBegin(); h.proofSetCamera(pick, scale: 0.75)
            _ = MapProofHarness.stepToRest(h, min: 120)
            let halos = h.model.haloIDs
            MapHaptics.recording = []
            // 1 — the pan (the graze scenario's three speeds)
            for k in 0..<320 {
                switch k {
                case 20..<140: h.proofPan(by: CGPoint(x: 1.0, y: 0.3))
                case 140..<200: h.proofPan(by: CGPoint(x: 6, y: -2))
                case 200..<320: h.proofPan(by: CGPoint(x: -0.5, y: 0.8))
                default: break
                }
                h.proofStep(dt: MapProofHarness.dt)
            }
            step(60)
            // 2 — a tap on the orb nearest the view's centre (the controller's tap path: the commit tick), the card, closed
            let size = h.hookSize, mid = CGPoint(x: size.width / 2, y: size.height / 2)
            let target = h.model.library.ids.compactMap { id -> (String, CGFloat)? in
                guard let p = h.debugOrbViewPoint(id) else { return nil }
                return (id, hypot(p.x - mid.x, p.y - mid.y))
            }.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }.first?.0
            if let target, let w = h.model.orbPlace(target) {
                ctl.tapped(at: w, isDoubleTap: false, modifiers: [])
                await sleep(0.05)   // the tap writes the card on the next main-queue turn
                step(120)
                h.proofCard(nil); step(150)
            }
            // 3 — an entry added (the drop-in), then gone again (and the halos as they were)
            if let added {
                h.proofSync(nodes: [added.node] + lib0.nodes, positions: added.pos, radii: added.radii, newNodeID: newID)
                step(90)
                h.proofSync(nodes: lib0.nodes, positions: lib0.positions, radii: lib0.radii, newNodeID: nil)
                step(4)
                for id in h.model.haloIDs where !halos.contains(id) { h.model.clearHalo(id) }
            }
            let out = MapHaptics.recording ?? []
            MapHaptics.recording = nil
            h.proofEnd()
            return out
        }
        let today = await sequence(scene0, c)
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        defer {
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.0)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapHapticsSelfTest", lines + ["FAIL no new Map after the flip"]) }
        let new = await sequence(v, c)
        func count(_ a: [Rec]) -> String {
            Dictionary(grouping: a, by: \.kind).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
        }
        lines.append("INFO Config Today pinCardedOrb \(scene0.model.config.pinCardedOrb) · New \(v.model.config.pinCardedOrb) · -MapNewMapConfig \(UserDefaults.standard.string(forKey: "MapNewMapConfig") ?? "-")")
        lines.append("INFO Today: \(today.count) events (\(count(today))) · New: \(new.count) events (\(count(new)))")
        let kinds = Set(today.map(\.kind))
        row("control: Today's recorder sees each driven kind (graze, commit, dropIn)", kinds.isSuperset(of: ["graze", "commit", "dropIn"]),
            "kinds \(kinds.sorted())")
        var firstDiff = -1, dI: CGFloat = 0
        for (k, (a, b)) in zip(today, new).enumerated() {
            dI = max(dI, abs(a.intensity - b.intensity))
            if firstDiff < 0, a.kind != b.kind || a.id != b.id || abs(a.intensity - b.intensity) > 1e-6 { firstDiff = k }
        }
        if firstDiff < 0, today.count != new.count { firstDiff = min(today.count, new.count) }
        func show(_ a: [Rec], _ k: Int) -> String { k >= 0 && k < a.count ? "\(a[k].kind) \(a[k].id.map { String($0.prefix(8)) } ?? "-") \(String(format: "%.6f", Double(a[k].intensity)))" : "none" }
        row("the sequence on New = Today's (kind, id, intensity ≤ 1e-6)", !today.isEmpty && firstDiff < 0,
            firstDiff < 0 ? "\(today.count) events equal · max intensity Δ \(String(format: "%.2e", Double(dI)))"
                          : "first difference at #\(firstDiff): today \(show(today, firstDiff)) · new \(show(new, firstDiff))")
        return MapNewMapSelfTest.head("MapHapticsSelfTest", lines)
    }
}

#if targetEnvironment(macCatalyst)
/// 2d · stage 4 · 4.6a — `-MapMorphCadenceSelfTest` (Mac, with `-OpenMap -MapRenderer today`; needs the display awake):
/// the card's morph on the LIVE display link (no harness clock), its card opened and closed programmatically (the tap's
/// own write, `cardedNodeID`), N rounds on Today, a live flip, N rounds on New. Each Map's frames per open / close from
/// `-MacMorphLog`'s capture; on New every link tick (CPU, drawable wait, the link's timestamps, rest) and the main run
/// loop's busy spans, so a missing frame is told apart: main busy outside the tick, a drawable wait, or the link paused.
@MainActor
enum MapMorphCadenceSelfTest {
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty,
              let cs = scene0.canvasState else {
            return "[MapMorphCadenceSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        let rounds = max(2, UserDefaults.standard.integer(forKey: "MapMorphCadenceRounds"))
        let via = UserDefaults.standard.string(forKey: "MapMorphCadenceVia") ?? "write"
        let homes = scene0.proofHomes, titled = scene0.proofTitledIDs
        let n = CGFloat(max(homes.count, 1))
        let mid = CGPoint(x: homes.values.map(\.x).reduce(0, +) / n, y: homes.values.map(\.y).reduce(0, +) / n)
        guard let x = titled.filter({ homes[$0] != nil }).sorted().min(by: {
            hypot(homes[$0]!.x - mid.x, homes[$0]!.y - mid.y) < hypot(homes[$1]!.x - mid.x, homes[$1]!.y - mid.y) })
        else { return "[MapMorphCadenceSelfTest] FAIL — no titled orb" }
        lines.append("INFO orb \(x.prefix(8)) · rounds \(rounds) · screen max \(UIScreen.main.maximumFramesPerSecond) fps · orbs \(GoodFlowMapOrbs.current) · via \(via)")

        // The main run loop's busy spans (after waiting → before waiting), while a Map's rounds run.
        var spans: [(Double, Double)] = []
        var wokeAt = 0.0
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, act in
            let t = CACurrentMediaTime()
            if act == .afterWaiting { wokeAt = t } else if wokeAt > 0 { spans.append((wokeAt, t)); wokeAt = 0 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes); MapMetalView.debugTickLogOn = false; MorphLog.on = ProcessInfo.processInfo.arguments.contains("-MacMorphLog") }

        struct Morph { var target: Int; var dts: [Double]; var settled: Bool }
        func runRounds(_ name: String) async -> [Morph] {
            MorphLog.on = true; MorphLog.captured = []
            for _ in 0..<rounds {
                // `-MapMorphCadenceVia click`: the click's own path (`tapped`: on New with Cards' selection model the Map's
                // view takes the keys first, as a real click does); else the tap's write alone.
                // The real click's shape (window F / `l2-morph`): the pointer comes onto the orb (a hover), the press wakes
                // the Map (the touch input) ~80 ms before the lift commits; before the Esc the pointer leaves the Map.
                if via == "click", let h = MapHost.debugCurrent, let p = h.debugOrbViewPoint(x) {
                    c.pointerHover(at: p)
                    await sleep(0.8)
                    c.noteMapInput(.touch)
                    await sleep(0.08)
                    c.click(atView: p, modifiers: [])
                } else {
                    cs.cardedNodeID = x
                }
                await sleep(1.6)
                if via == "click" { c.pointerHover(at: nil); await sleep(0.2) }
                cs.cardedNodeID = nil
                await sleep(1.4)
            }
            let m = MorphLog.captured.map { Morph(target: $0.target, dts: $0.dts, settled: $0.settled) }
            MorphLog.captured = []
            return m
        }
        func summary(_ ms: [Morph], target: Int) -> (frames: [Int], late: [Int], dur: [Double]) {
            let sel = ms.filter { $0.target == target && $0.settled }
            return (sel.map { $0.dts.count - 1 }, sel.map { $0.dts.dropFirst().filter { $0 > 12 }.count },
                    sel.map { $0.dts.dropFirst().reduce(0, +) })
        }
        func fmt(_ s: (frames: [Int], late: [Int], dur: [Double])) -> String {
            "frames \(s.frames) · > 12 ms \(s.late) · ms \(s.dur.map { String(format: "%.0f", $0) })"
        }
        func median(_ a: [Int]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : Double(s[s.count / 2]) }

        await sleep(1.0)
        spans = []
        let todayM = await runRounds("today")
        let todaySpans = spans
        let tOpen = summary(todayM, target: 1), tClose = summary(todayM, target: 0)
        lines.append("INFO Today open: \(fmt(tOpen))")
        lines.append("INFO Today close: \(fmt(tClose))")

        // The live flip to New (the stored choice put back at the end).
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        defer {
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.5)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapMorphCadenceSelfTest", lines + ["FAIL no new Map after the flip"]) }
        v.debugTickLog = []; v.debugWakeLog = []; spans = []
        MapMetalView.debugTickLogOn = true
        let t0 = CACurrentMediaTime()
        let newM = await runRounds("new")
        MapMetalView.debugTickLogOn = false
        let nOpen = summary(newM, target: 1), nClose = summary(newM, target: 0)
        lines.append("INFO New's view first responder after the rounds: \(v.isFirstResponder) · keysLive \(v.keysLive)")
        lines.append("INFO New open: \(fmt(nOpen))")
        lines.append("INFO New close: \(fmt(nClose))")

        // Where New's long intervals go: for each tick after a > 12 ms interval, the previous tick's CPU and drawable
        // wait, the main thread's busy time between the two ticks outside them, whether the link was paused.
        let ticks = v.debugTickLog
        var longN = 0, cpuSum = 0.0, waitSum = 0.0, outsideBusy = 0.0, pausedBefore = 0, skippedVsyncs = 0
        var shortCpu = 0.0, shortN = 0
        for i in 1..<max(ticks.count, 1) {
            let a = ticks[i - 1], b = ticks[i]
            let dt = (b.t - a.t) * 1000
            if dt > 12, dt < 200 {
                longN += 1; cpuSum += a.cpuMs; waitSum += a.waitMs
                if a.paused { pausedBefore += 1 }
                skippedVsyncs += max(0, Int(((b.linkTs - a.linkTs) * 1000 / 8.333).rounded()) - 1)
                let aEnd = a.t + a.cpuMs / 1000
                outsideBusy += spans.reduce(0.0) { acc, s in acc + max(0, min(s.1, b.t) - max(s.0, aEnd)) } * 1000
            } else if dt <= 12 { shortCpu += a.cpuMs; shortN += 1 }
        }
        func avg(_ x: Double, _ k: Int) -> String { String(format: "%.2f", k > 0 ? x / Double(k) : 0) }
        lines.append("INFO New ticks \(ticks.count) in \(String(format: "%.1f", CACurrentMediaTime() - t0)) s · intervals > 12 ms: \(longN), before them: tick CPU avg \(avg(cpuSum, longN)) ms (8 ms ticks: \(avg(shortCpu, shortN))), drawable wait avg \(avg(waitSum, longN)) ms, main busy outside the ticks avg \(avg(outsideBusy, longN)) ms, link paused \(pausedBefore), link vsyncs skipped \(skippedVsyncs)")
        let wakes = Dictionary(grouping: v.debugWakeLog, by: { $0.reason }).map { "\($0.key) \($0.value.count) (\($0.value.filter { $0.wasPaused }.count) from rest)" }.sorted()
        lines.append("INFO New wakes in the rounds: \(wakes.joined(separator: ", "))")
        // The busy spans: Today vs New, per second of rounds (the main thread's load around the morph).
        func busy(_ sp: [(Double, Double)]) -> String {
            let tot = sp.reduce(0.0) { $0 + ($1.1 - $1.0) } * 1000
            let long = sp.filter { ($0.1 - $0.0) * 1000 > 8 }.count
            return String(format: "%.0f ms busy in %d spans, %d > 8 ms", tot, sp.count, long)
        }
        lines.append("INFO main run loop: Today \(busy(todaySpans)) · New \(busy(spans))")
        // One open on New, tick by tick (the second round: the camera is already at the orb, as Today's).
        if ProcessInfo.processInfo.arguments.contains("-MapMorphCadenceDump") {
            for tk in ticks { lines.append(String(format: "TICK t=%.4f cpu=%.2f wait=%.2f linkTs=%.4f target=%.4f paused=%d", tk.t, tk.cpuMs, tk.waitMs, tk.linkTs, tk.target, tk.paused ? 1 : 0)) }
            for s in spans where (s.1 - s.0) * 1000 > 2 { lines.append(String(format: "SPAN %.4f %.2f", s.0, (s.1 - s.0) * 1000)) }
            for w in v.debugWakeLog { lines.append(String(format: "WAKE %.4f %@ %d", w.t, w.reason, w.wasPaused ? 1 : 0)) }
        }
        // The bar: New's frames per open / close within 5 % of Today's (medians over the rounds after the first).
        let valid = !tOpen.frames.isEmpty && !nOpen.frames.isEmpty && median(tOpen.frames) > 20
        if !valid { lines.append("INVALID Today's open read \(tOpen.frames) frames (a sleeping or covered display gives few) — rerun with the display awake") }
        func later(_ a: [Int]) -> [Int] { a.count > 1 ? Array(a.dropFirst()) : a }
        let to = median(later(tOpen.frames)), no = median(later(nOpen.frames)), tc = median(later(tClose.frames)), nc = median(later(nClose.frames))
        row("open: New's frames within 5 % of Today's (median, rounds 2…)", no >= to * 0.95, "Today \(to) · New \(no)")
        row("close: New's frames within 5 % of Today's (median, rounds 2…)", nc >= tc * 0.95, "Today \(tc) · New \(nc)")
        return MapNewMapSelfTest.head("MapMorphCadenceSelfTest", lines)
    }
}
#endif

#if targetEnvironment(macCatalyst)
/// 2d · stage 4 · 4.6e — `-BandLookProbe`: UIKit's band (the box `UIBandSelectionInteraction` draws on Cards) read from
/// its own view class, light and dark: its fill / edge colours and width as UIKit sets them (no real drag needed).
@MainActor
enum BandLookProbe {
    static func run() -> String {
        var lines: [String] = []
        // Names only from the image list (no class is messaged or bridged while enumerating: some root classes abort).
        var views: [(String, UIView.Type)] = []
        var names: [String] = []
        var bandRows: [(Bool, String)] = []
        var imgCount: UInt32 = 0
        do {
            let images = objc_copyImageNames(&imgCount)
            for j in 0..<Int(imgCount) {
                let img = String(cString: images[j])
                guard img.contains("UIKitCore") else { continue }
                var cn: UInt32 = 0
                guard let cls = objc_copyClassNamesForImage(images[j], &cn) else { continue }
                for i in 0..<Int(cn) {
                    let s = String(cString: cls[i])
                    if s.localizedCaseInsensitiveContains("band") { names.append(s) }
                }
                free(cls)
            }
            free(images)
        }
        for s in names {
            guard let c = NSClassFromString(s) else { continue }
            var sup: AnyClass? = class_getSuperclass(c)
            while let k = sup, k != UIView.self { sup = class_getSuperclass(k) }
            if sup != nil { views.append((s, unsafeBitCast(c, to: UIView.Type.self))) }
        }
        lines.append("INFO classes: \(names.sorted().joined(separator: ", "))")
        // Their own methods (the names say where a colour could be set for dark).
        for s in names {
            guard let c = NSClassFromString(s) else { continue }
            for (k, cls) in [("-", c as AnyClass), ("+", object_getClass(c)!)] {
                var mc: UInt32 = 0
                guard let ms = class_copyMethodList(cls, &mc) else { continue }
                let sels = (0..<Int(mc)).map { NSStringFromSelector(method_getName(ms[$0])) }
                free(ms)
                lines.append("INFO \(s) \(k)methods: \(sels.sorted().joined(separator: " "))")
            }
        }
        func hex(_ c: CGColor?) -> String {
            guard let c, let sp = CGColorSpace(name: CGColorSpace.sRGB), let cc = c.converted(to: sp, intent: .defaultIntent, options: nil),
                  let k = cc.components, k.count >= 4 else { return "\(String(describing: c))" }
            return String(format: "rgba(%.0f,%.0f,%.0f,%.3f)", k[0] * 255, k[1] * 255, k[2] * 255, k[3])
        }
        for (name, t) in views {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let v = t.init(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
                // In a window (as the interaction puts it), the appearance overridden, its own trait-driven look applied.
                let win = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                win?.addSubview(v)
                v.frame.origin = CGPoint(x: -400, y: -400)
                v.overrideUserInterfaceStyle = style
                let upd = NSSelectorFromString("_updateAppearance")
                if v.responds(to: upd) { v.perform(upd) }
                v.setNeedsLayout(); v.layoutIfNeeded()
                defer { v.removeFromSuperview() }
                lines.append("INFO   in a window \(v.window != nil) · trait style \(v.traitCollection.userInterfaceStyle == .dark ? "dark" : "light")")
                v.traitCollection.performAsCurrent {
                    var d = "bg \(hex(v.backgroundColor?.cgColor)) · border \(hex(v.layer.borderColor)) w \(v.layer.borderWidth) · corner \(v.layer.cornerRadius)"
                    for (i, l) in (v.layer.sublayers ?? []).enumerated() {
                        d += " · sub\(i) \(type(of: l)) bg \(hex(l.backgroundColor)) border \(hex(l.borderColor)) w \(l.borderWidth)"
                        if let sl = l as? CAShapeLayer { d += " fill \(hex(sl.fillColor)) stroke \(hex(sl.strokeColor)) lw \(sl.lineWidth)" }
                    }
                    for (i, sv) in v.subviews.enumerated() {
                        d += " · view\(i) \(type(of: sv)) bg \(hex(sv.backgroundColor?.cgColor)) border \(hex(sv.layer.borderColor)) w \(sv.layer.borderWidth)"
                    }
                    lines.append("INFO \(name) \(style == .light ? "light" : "dark"): \(d)")
                }
                // Rendered over white, black and mid grey: the centre and the edge pixel; and the Map's box constants
                // (`MapBandLook`, the shader's fill / edge) composited over the same ground: equal within 1/255.
                let look = MapBandLook.colors(isLight: style == .light)
                for (gi, ground) in [UIColor.white, UIColor.black, UIColor(white: 0.5, alpha: 1)].enumerated() {
                    let g: Float = gi == 0 ? 1 : gi == 1 ? 0 : 0.5
                    func comp(_ c: SIMD4<Float>) -> Int { Int(((g * (1 - c.w) + c.x * c.w) * 255).rounded()) }
                    let img2 = UIGraphicsImageRenderer(size: v.bounds.size).image { ctx in
                        ground.setFill(); ctx.fill(v.bounds); v.layer.render(in: ctx.cgContext)
                    }
                    if let cg = img2.cgImage, let px = MapCardMorphSelfTest.rgbx(cg) {
                        let sc = cg.width / 120
                        func at(_ x: Int, _ y: Int) -> Int { Int(px.px[(y * sc * px.w + x * sc) * 4]) }
                        let dc = abs(at(60, 40) - comp(look.fill)), de = abs(at(0, 40) - comp(look.edge))
                        bandRows.append((dc <= 1 && de <= 1, "\(style == .light ? "light" : "dark") over \(g): UIKit centre \(at(60, 40)) edge \(at(0, 40)) · the Map's box \(comp(look.fill)) / \(comp(look.edge))"))
                    }
                }
                for ground in [UIColor.white, UIColor.black] {
                    let img = UIGraphicsImageRenderer(size: v.bounds.size).image { ctx in
                        ground.setFill(); ctx.fill(v.bounds); v.layer.render(in: ctx.cgContext)
                    }
                    if let cg = img.cgImage, let px = MapCardMorphSelfTest.rgbx(cg) {
                        let sc = cg.width / 120
                        func at(_ x: Int, _ y: Int) -> String { let o = (y * sc * px.w + x * sc) * 4; return "\(px.px[o]),\(px.px[o + 1]),\(px.px[o + 2])" }
                        lines.append("INFO   rendered over \(ground == .white ? "white" : "black"): centre \(at(60, 40)) · edge \(at(0, 40)) · 1 in \(at(1, 40)) · 2 in \(at(2, 40))")
                    }
                }
            }
        }
        lines.append(views.isEmpty ? "FAIL no band view class found" : "PASS read \(views.count) view class(es)")
        lines.append("\(!bandRows.isEmpty && bandRows.allSatisfy(\.0) ? "PASS" : "FAIL") 4.6e · the Map's box = UIKit's band, light and dark, over white / black / grey (centre and edge ≤ 1/255) — "
                     + bandRows.map(\.1).joined(separator: " · "))
        return MapNewMapSelfTest.head("BandLookProbe", lines)
    }
}
#endif

// MARK: - 2d · stage 7 · 7.1 — the Glass tilt on New

/// `-MapGlassTiltSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer today -ProUnlocked YES -mapLook.v1 glass
/// -AppearanceTuner YES -AppearanceTunerReset YES`, dark or light; Mac and iPhone Simulator). The tuner's "Tilt light" is
/// turned on for the run (the stored tuner state is put back after). A scripted tilt (`MapGlassDebug.tilt`: a 4 s sweep, a
/// sub-pixel drift, a still) on the harness clock, on Today, then a live flip to New:
///  (1) each frame's drawn light (`hc`, `ad`) New = Today (≤ 1e-6) and both = an oracle written here apart from
///      `MapLookInputs.glassTiltStep` (the smoothing, the 0.16 × response, the 0.33 clamp, the arc direction, the visible step
///      against the largest on-screen orb); the visible steps on the same frames; the drawn still moves with the tilt on both
///      Maps (control: the still at a held tilt differs from the centred one);
///  (2) live, New: a visible sweep (`.glassTiltStep` posted as `GlassMotion` posts it) keeps the Map awake at the link's 30
///      ("tilt"); a drift whose light moves less than a visible step never holds 30 and steps nothing;
///  (3) a still tilt: the Map rests, 0 link ticks in 5 s;
///  (4) the input rule (`MapLookInputs.glassTiltInput`, a stand-in sensor through `FlutedGlass.tiltRunning`'s rule): "Move
///      with tilt" off, Reduce Motion, Low Power → centred on both Maps; control: all on → the light leaves the centre;
///      "Tilt light" off → centred.
@MainActor
enum MapGlassTiltSelfTest {
    /// The oracle: today's live-41 / 43 arithmetic, written out again (not `MapLookInputs`).
    struct Oracle {
        var sm = SIMD2<Double>(0, 0), hc = SIMD2<Double>(-0.16, 0.19), ad = SIMD2<Double>(0, 1), lightOff = SIMD2<Double>(0, 0)
        mutating func step(tilt t: SIMD2<Double>, dt: Double, on: Bool, tau: Double, response: Double, px: Double) -> Bool {
            let tilt = on ? t : .zero
            let a = 1 - exp(-max(dt, 0) / max(0.01, tau))
            sm = sm + (tilt - sm) * a
            let off = sm * (response * 0.16)
            var h = SIMD2<Double>(-0.16 + off.x, 0.19 + off.y)
            let l = (h.x * h.x + h.y * h.y).squareRoot(); if l > 0.33 { h = h * (0.33 / l) }
            let raw = SIMD2<Double>(off.x * 4, 1 + off.y * 4), rl = (raw.x * raw.x + raw.y * raw.y).squareRoot()
            let d = raw / rl
            let dh = ((h.x - hc.x) * (h.x - hc.x) + (h.y - hc.y) * (h.y - hc.y)).squareRoot()
            let da = ((d.x - ad.x) * (d.x - ad.x) + (d.y - ad.y) * (d.y - ad.y)).squareRoot()
            if max(dh, 0.5 * da) * px > 0.5 { hc = h; ad = d; return true }
            return false
        }
    }
    /// The scripted tilt, frame `i` at 120 a second: a 4 s sweep, then 1 s of sub-pixel drift, then 1 s still.
    static func series(_ i: Int) -> SIMD2<Float> {
        let t = Double(i) / 120
        if t < 4 { return SIMD2(Float(0.8 * sin(2 * .pi * t / 4)), Float(0.6 * sin(2 * .pi * t / 2))) }
        if t < 5 { return SIMD2(Float(0.0004 * (t - 4)), 0) }
        return SIMD2(0.0004, 0)
    }
    static let frames = 720

    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func f6(_ v: Float) -> String { String(format: "%.6f", v) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty else {
            return "[MapGlassTiltSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        // The tuner's "Tilt light" on for the run; the stored tuner state, "Move with tilt" and the renderer choice put back.
        let tuner = AppearanceTuner.shared
        let storedTuner = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[AppearanceTuning.storageKey]
        let stateBefore = tuner.state
        let fg = FlutedGlass.shared, tiltOnBefore = fg.tiltOn
        let tiltKeyStored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[FlutedGlass.Key.tilt]
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        defer {
            MapGlassDebug.tilt = nil; MapGlassDebug.motion = nil; MapGlassDebug.lowPower = nil; MapGlassDebug.reduceMotion = nil
            tuner.state = stateBefore
            if let storedTuner { UserDefaults.standard.set(storedTuner, forKey: AppearanceTuning.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: AppearanceTuning.storageKey) }
            if fg.tiltOn != tiltOnBefore { fg.tiltOn = tiltOnBefore }
            if let tiltKeyStored { UserDefaults.standard.set(tiltKeyStored, forKey: FlutedGlass.Key.tilt) }
            else { UserDefaults.standard.removeObject(forKey: FlutedGlass.Key.tilt) }
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        tuner.state.mapDark.glass.tiltLight = true
        if !fg.tiltOn { fg.tiltOn = true }
        let g0 = MapLookInputs.tuning()
        guard g0.orbLook == .glass, g0.glass.tiltLight else {
            return MapNewMapSelfTest.head("MapGlassTiltSelfTest", ["INVALID the drawn look is \(g0.orbLook), Tilt light \(g0.glass.tiltLight) (launch with -ProUnlocked YES -mapLook.v1 glass -AppearanceTuner YES)"])
        }
        let gl = g0.glass
        lines.append("INFO light \(scene0.appearanceIsLight) · tiltSmoothing \(gl.tiltSmoothing) · tiltResponse \(gl.tiltResponse) · motion sensor \(fg.motionAvailable)")
        // The framing: the titled orb nearest the layout's centre, at the card-hover scale.
        let homes = scene0.proofHomes, titled = scene0.proofTitledIDs
        let n = CGFloat(max(homes.count, 1))
        let mid = CGPoint(x: homes.values.map(\.x).reduce(0, +) / n, y: homes.values.map(\.y).reduce(0, +) / n)
        guard let x = titled.filter({ homes[$0] != nil }).sorted().min(by: {
            hypot(homes[$0]!.x - mid.x, homes[$0]!.y - mid.y) < hypot(homes[$1]!.x - mid.x, homes[$1]!.y - mid.y) }),
              let hx = homes[x] else { return "[MapGlassTiltSelfTest] FAIL — no titled orb" }
        let scale: CGFloat = 1.185

        struct Trace { var hc: [SIMD2<Float>] = []; var ad: [SIMD2<Float>] = []; var steps: [Bool] = []; var px: [Double] = [] }
        /// The series on one Map, harness clock; `read` gives that Map's tilt state after each frame.
        func sequence(_ h: any MapDebugHooks, read: () -> MapGlassTilt) -> Trace {
            var t = Trace()
            MapGlassDebug.tilt = .zero
            h.proofBegin(); h.proofSetCamera(hx, scale: scale)
            for _ in 0..<60 { h.proofStep(dt: MapProofHarness.dt) }
            var last = read()
            for i in 0..<frames {
                MapGlassDebug.tilt = series(i)
                h.proofStep(dt: MapProofHarness.dt)
                let s = read()
                t.hc.append(s.hc); t.ad.append(s.ad); t.steps.append(s.hc != last.hc || s.ad != last.ad)
                t.px.append(Double((MapOrbColumn(library: h.model.library, values: h.model.orbs.onScreenDiameter,
                                                 count: h.model.orbs.measuredCount).values.max() ?? 0) * (h.hookView?.contentScaleFactor ?? 1)))
                last = s
            }
            MapGlassDebug.tilt = .zero
            h.proofEnd()
            return t
        }
        /// The input rule's cases on one Map: hc after 240 frames of a stand-in sensor at (0.8, 0.5).
        func inputCase(_ h: any MapDebugHooks, read: () -> MapGlassTilt, tiltOn: Bool, reduceMotion: Bool?, lowPower: Bool?,
                       tiltLight: Bool = true) -> SIMD2<Float> {
            MapGlassDebug.tilt = nil; MapGlassDebug.motion = SIMD2(0.8, 0.5)
            MapGlassDebug.reduceMotion = reduceMotion; MapGlassDebug.lowPower = lowPower
            if fg.tiltOn != tiltOn { fg.tiltOn = tiltOn }
            if tuner.state.mapDark.glass.tiltLight != tiltLight { tuner.state.mapDark.glass.tiltLight = tiltLight }
            h.proofBegin(); h.proofSetCamera(hx, scale: scale)
            for _ in 0..<240 { h.proofStep(dt: MapProofHarness.dt) }
            let hc = read().hc
            h.proofEnd()
            MapGlassDebug.motion = nil; MapGlassDebug.reduceMotion = nil; MapGlassDebug.lowPower = nil
            if !fg.tiltOn { fg.tiltOn = true }
            if !tuner.state.mapDark.glass.tiltLight { tuner.state.mapDark.glass.tiltLight = true }
            return hc
        }
        let cases: [(String, Bool, Bool?, Bool?, Bool)] = [("all on (control)", true, false, false, true),
                                                           ("Move with tilt off", false, false, false, true),
                                                           ("Reduce Motion", true, true, false, true),
                                                           ("Low Power", true, false, true, true),
                                                           ("Tilt light off", true, false, false, false)]
        let centre = SIMD2<Float>(-0.16, 0.19)

        // Today.
        let today = sequence(scene0, read: { scene0.glassTilt })
        let todayCases = cases.map { inputCase(scene0, read: { scene0.glassTilt }, tiltOn: $0.1, reduceMotion: $0.2, lowPower: $0.3, tiltLight: $0.4) }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "[MapGlassTiltSelfTest] FAIL — no Metal" }
        let skr = SKRenderer(device: device)
        let k: CGFloat = 2
        func todayStill(_ tilt: SIMD2<Float>) -> CGImage? {
            MapGlassDebug.tilt = tilt
            scene0.proofBegin(); scene0.proofSetCamera(hx, scale: scale)
            for _ in 0..<600 { scene0.proofStep(dt: MapProofHarness.dt) }   // the light settled (τ ≤ 0.8 s)
            let img = scene0.proofRender(scale: k, clear: MapProofHarness.groundRGB(dark: !scene0.appearanceIsLight), renderer: skr, device: device, queue: queue)
            scene0.proofEnd(); MapGlassDebug.tilt = .zero
            return img
        }
        let tz = todayStill(.zero), tt = todayStill(SIMD2(1, 1))

        // The live flip to New.
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.0)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapGlassTiltSelfTest", lines + ["FAIL no new Map after the flip"]) }
        let new = sequence(v, read: { v.glassTilt })
        let newCases = cases.map { inputCase(v, read: { v.glassTilt }, tiltOn: $0.1, reduceMotion: $0.2, lowPower: $0.3, tiltLight: $0.4) }
        func newStill(_ tilt: SIMD2<Float>) -> CGImage? {
            MapGlassDebug.tilt = tilt
            v.proofBegin(); v.proofSetCamera(hx, scale: scale)
            for _ in 0..<600 { v.proofStep(dt: MapProofHarness.dt) }
            let img = v.proofRender(scale: k, clear: MapProofHarness.groundRGB(dark: !v.appearanceIsLight))
            v.proofEnd(); MapGlassDebug.tilt = .zero
            return img
        }
        let nz = newStill(.zero), nt = newStill(SIMD2(1, 1))

        // (1) New = Today = the oracle, frame by frame
        var oracle = Oracle(), oh: [SIMD2<Double>] = [], oa: [SIMD2<Double>] = [], os: [Bool] = []
        for i in 0..<frames {
            let t = series(i)
            os.append(oracle.step(tilt: SIMD2(Double(t.x), Double(t.y)), dt: MapProofHarness.dt, on: true, tau: gl.tiltSmoothing,
                                  response: gl.tiltResponse, px: today.px[i]))
            oh.append(oracle.hc); oa.append(oracle.ad)
        }
        var dTN: Float = 0, dTO = 0.0, dNO = 0.0
        for i in 0..<frames {
            dTN = max(dTN, simd_length(today.hc[i] - new.hc[i]), simd_length(today.ad[i] - new.ad[i]))
            dTO = max(dTO, simd_length(SIMD2<Double>(Double(today.hc[i].x), Double(today.hc[i].y)) - oh[i]),
                      simd_length(SIMD2<Double>(Double(today.ad[i].x), Double(today.ad[i].y)) - oa[i]))
            dNO = max(dNO, simd_length(SIMD2<Double>(Double(new.hc[i].x), Double(new.hc[i].y)) - oh[i]),
                      simd_length(SIMD2<Double>(Double(new.ad[i].x), Double(new.ad[i].y)) - oa[i]))
        }
        let stepsT = today.steps.filter { $0 }.count, stepsN = new.steps.filter { $0 }.count, stepsO = os.filter { $0 }.count
        let sweepSteps = new.steps[0..<480].filter { $0 }.count, driftSteps = new.steps[480..<720].filter { $0 }.count
        let pxSame = zip(today.px, new.px).allSatisfy { abs($0 - $1) < 1e-6 }
        let moved = today.hc.map { simd_length($0 - centre) }.max() ?? 0
        row("(1) the drawn light (hc, ad) every frame of the series: New = Today (≤ 1e-6), both = the oracle (≤ 1e-5); the visible steps on the same frames",
            dTN <= 1e-6 && dTO <= 1e-5 && dNO <= 1e-5 && today.steps == new.steps && stepsT == stepsO && moved > 0.01 && pxSame,
            "max |New − Today| \(String(format: "%.2e", dTN)) · |Today − oracle| \(String(format: "%.2e", dTO)) · |New − oracle| \(String(format: "%.2e", dNO)) · visible steps Today \(stepsT) New \(stepsN) oracle \(stepsO) (sweep \(sweepSteps), drift + still \(driftSteps)) · largest orb px \(String(format: "%.1f", today.px.last ?? 0)) (same on both \(pxSame)) · light moved up to \(String(format: "%.3f", moved))")
        func diff(_ a: CGImage?, _ b: CGImage?) -> Int {
            guard let A = MapCardMorphSelfTest.rgbx(a), let B = MapCardMorphSelfTest.rgbx(b), A.w == B.w, A.h == B.h else { return -1 }
            var n = 0; for j in stride(from: 0, to: A.px.count, by: 4) where A.px[j] != B.px[j] || A.px[j + 1] != B.px[j + 1] || A.px[j + 2] != B.px[j + 2] { n += 1 }
            return n
        }
        let dToday = diff(tz, tt), dNew = diff(nz, nt)
        row("(1) the drawn still follows the tilt on both Maps (control: tilt (1, 1) settled vs centred: pixels differ)",
            dToday > 0 && dNew > 0, "pixels changed: Today \(dToday) · New \(dNew)")

        // (4) the input rule, both Maps
        var caseLines: [String] = [], caseOK = true
        for (j, cse) in cases.enumerated() {
            let tc = todayCases[j], nc = newCases[j]
            let centred = cse.0 != "all on (control)"
            let ok = simd_length(tc - nc) <= 1e-6 && (centred ? simd_length(nc - centre) <= 1e-6 : simd_length(nc - centre) > 0.01)
            if !ok { caseOK = false }
            caseLines.append("\(cse.0): Today (\(f6(tc.x)), \(f6(tc.y))) New (\(f6(nc.x)), \(f6(nc.y)))\(centred ? "" : " [must move]")")
        }
        row("(4) the input rule (a stand-in sensor through tiltRunning's rule): Move with tilt off / Reduce Motion / Low Power / Tilt light off → centred on both Maps; control: all on → moved, New = Today",
            caseOK, caseLines.joined(separator: " · "))

        // (2) and (3) live on New
        func waitRest() async { for _ in 0..<60 where !v.restPaused { await sleep(0.1) }; await sleep(0.3) }
        MapGlassDebug.tilt = .zero
        await waitRest()
        // (2a) a visible sweep: the tilt as GlassMotion reads it, a step posted whenever it moved > its visibleStep (30 Hz)
        let t0 = v.ticks, s0 = v.debugTiltSteps
        var rates: [Float] = [], reasons: [String: Int] = [:]
        var lastPosted = SIMD2<Float>(0, 0)
        for i in 0..<60 {   // 2 s at 30 Hz
            let tt = Double(i) / 30
            let tilt = SIMD2<Float>(Float(0.8 * sin(2 * .pi * tt / 2)), Float(0.4 * sin(2 * .pi * tt)))
            MapGlassDebug.tilt = tilt
            if simd_distance(tilt, lastPosted) > GlassMotion.visibleStep { lastPosted = tilt; NotificationCenter.default.post(name: .glassTiltStep, object: nil) }
            await sleep(1.0 / 30)
            rates.append(v.linkRate)
            if let r = v.restReason { reasons[r, default: 0] += 1 }
        }
        let sweepTicks = v.ticks - t0, sweepVis = v.debugTiltSteps - s0
        let tiltShare = Double(reasons["tilt"] ?? 0) / 60
        row("(2) live, New: a visible sweep keeps the Map awake at the link's 30 (rest reason \"tilt\"), stepping the light",
            sweepVis > 10 && rates.suffix(30).allSatisfy { $0 == 30 } && sweepTicks >= 40 && sweepTicks <= 90 && tiltShare > 0.8,
            "2 s: ticks \(sweepTicks) · visible steps \(sweepVis) · link rate (last 1 s) \(Set(rates.suffix(30)).sorted()) · reasons \(reasons.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        // (3) a still tilt: rest, 0 ticks in 5 s — from a light that has caught up with the held tilt (6 s on the harness
        // clock; after a sweep the drifting light still owes a visible step, which the next wake of any kind would draw)
        let held = MapGlassDebug.tilt ?? SIMD2(0.5, 0.3)
        MapGlassDebug.tilt = held
        v.proofBegin(); for _ in 0..<720 { v.proofStep(dt: MapProofHarness.dt) }; v.proofEnd()
        await waitRest()
        let t1 = v.ticks
        _ = v.debugTakeWakes()
        await sleep(5)
        let wakes = v.debugTakeWakes(), halo = wakes.filter { $0 == "haloStep" }.count, other = wakes.filter { $0 != "haloStep" }
        row("(3) a still tilt: the Map rests, nothing wakes it in 5 s (the newcomer halo's own 2 s step, today's rule, counted apart)",
            v.restPaused && other.isEmpty && v.ticks - t1 <= 2 * halo,
            "rest \(v.restPaused) · ticks +\(v.ticks - t1) · wakes: halo steps \(halo), other \(other)")
        // (2b) a drift below a visible step: steps posted (as a sensor would at 30 Hz) but the light moves < 0.5 px a frame.
        // From a settled light (the harness's reset: the drifting light at the centre, tilt zero), so no catch-up of an
        // earlier tilt counts.
        MapGlassDebug.tilt = .zero
        v.proofBegin(); for _ in 0..<10 { v.proofStep(dt: MapProofHarness.dt) }; v.proofEnd()
        await waitRest()
        let base = SIMD2<Float>(0, 0)
        let t2 = v.ticks, s2 = v.debugTiltSteps
        var held30 = 0
        for i in 0..<60 {
            MapGlassDebug.tilt = base + SIMD2<Float>(Float(i) * 0.00002, 0)
            NotificationCenter.default.post(name: .glassTiltStep, object: nil)
            await sleep(1.0 / 30)
            if v.restReason == "tilt" { held30 += 1 }
        }
        await waitRest()
        let drift = simd_length((MapGlassDebug.tilt ?? .zero) - base)
        row("(2) live, New: a drift below a visible step (the light moves < 0.5 px): no step, never held at 30",
            v.debugTiltSteps == s2 && held30 == 0 && v.restPaused,
            "drift \(String(format: "%.4f", drift)) in 2 s · visible steps +\(v.debugTiltSteps - s2) · held at 30 \(held30) of 60 reads · ticks +\(v.ticks - t2) (one per wake) · rest \(v.restPaused)")
        MapGlassDebug.tilt = nil
        return MapNewMapSelfTest.head("MapGlassTiltSelfTest", lines)
    }
}

// MARK: - 2d · stage 7 · 7.2 — the waits, and the time-steps switch

/// `-MapPhoneStepsSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer new`; the Simulator; the wait rows on the Mac too).
///  (W1) a GPU stall (`debugGPUStallMs` 150: each ring buffer comes back 150 ms after its GPU end, so three cover ~150 ms
///       of frames while a frame comes every 8–17 ms): a 2 s pan → frames skipped > 0, the main thread's longest in-flight take < 0.1 ms, frames still drawn;
///  (W2) control: the same stall with the old blocking wait → the longest take > 5 ms (the row can see a wait);
///  (W3) control: no stall → 0 skips in the same pan;
///  (T1) `-MapPhoneTimeSteps` on (iPhone): a flick and a card morph, harness clock at 60 and at 120 a second: the camera at each
///       60 Hz frame time agrees (≤ 0.5 pt) and with an oracle written here (Σ v·f^i over the 60 Hz frames, ≤ 0.5 pt); the
///       morph's progress at 0.1 / 0.2 / 0.4 s agrees (≤ 0.01) and = 1 − 0.9^(60 t);
///  (T2) control: the switch off at 120: the path runs ahead in time (the camera at 0.1 s differs from 60's by > 5 pt) and the
///       morph at 0.1 s by > 0.05 — the rows can see the difference; and off = today's per-frame oracle (≤ 0.5 pt).
@MainActor
enum MapPhoneStepsSelfTest {
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty else {
            return "[MapPhoneStepsSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        let stall0 = MapMetalView.debugGPUStallMs, steps0 = MapMetalView.phoneTimeSteps
        defer { MapMetalView.debugGPUStallMs = stall0; MapMetalView.debugInFlightBlocking = false; MapMetalView.phoneTimeSteps = steps0 }
        func waitRest() async { for _ in 0..<80 where !v.restPaused { await sleep(0.1) }; await sleep(0.3) }

        // The waits: a live 2 s pan (the pointer path, 60 events a second), under a stall / the control / none.
        func pan(stall: Double, blocking: Bool) async -> (skips: Int, maxWait: Double, ticks: Int) {
            MapMetalView.debugGPUStallMs = stall; MapMetalView.debugInFlightBlocking = blocking
            await waitRest()
            let s0 = v.inFlightSkips, t0 = v.ticks
            v.debugInFlightWaitMaxMs = 0
            c.pointerGestureBegan(.scroll)
            for k in 0..<120 {
                c.noteMapInput(.scroll); c.pointerPan(by: CGPoint(x: k < 60 ? 4 : -4, y: 2))
                await sleep(1.0 / 60)
            }
            c.pointerGestureEnded(.scroll, velocity: nil)
            let r = (v.inFlightSkips - s0, v.debugInFlightWaitMaxMs, v.ticks - t0)
            MapMetalView.debugGPUStallMs = 0; MapMetalView.debugInFlightBlocking = false
            await sleep(0.3)   // the stalled buffers come back
            return r
        }
        let w1 = await pan(stall: 150, blocking: false)
        let w2 = await pan(stall: 150, blocking: true)
        let w3 = await pan(stall: 0, blocking: false)
        func ms(_ x: Double) -> String { String(format: "%.3f ms", x) }
        row("(W1) a GPU stall (buffers back 150 ms late): frames skipped, the main thread never waits (longest in-flight take < 0.1 ms), frames still drawn",
            w1.skips > 0 && w1.maxWait < 0.1 && w1.ticks > w1.skips, "2 s pan: skips \(w1.skips) · longest take \(ms(w1.maxWait)) · ticks \(w1.ticks)")
        row("(W2) control: the same stall with the old blocking wait → the main thread waits (> 5 ms)", w2.maxWait > 5,
            "longest take \(ms(w2.maxWait)) · skips \(w2.skips) · ticks \(w2.ticks)")
        row("(W3) control: no stall → 0 skips", w3.skips == 0 && w3.ticks > 60, "skips \(w3.skips) · longest take \(ms(w3.maxWait)) · ticks \(w3.ticks)")

        #if !targetEnvironment(macCatalyst)
        // The time steps: a flick (the coast) and a card morph on the harness clock at 60 and 120 a second.
        let m = v.model, f0 = Double(MapInputTuning.coastFriction), pm = Double(MapInputTuning.panMultiplier)
        let homes = v.proofHomes
        let n = CGFloat(max(homes.count, 1))
        let mid = CGPoint(x: homes.values.map(\.x).reduce(0, +) / n, y: homes.values.map(\.y).reduce(0, +) / n)
        let scale: CGFloat = 1.0, vx: CGFloat = 8   // pt per 60 Hz frame (×1.5 pan multiplier: ~720 pt/s), ~200 pt in all: inside the bounds
        /// The camera's x at the 60 Hz frame times 0…36 (0.6 s), and the morph's progress at 0.1 / 0.2 / 0.4 s.
        func runAt(_ hz: Double, timeSteps: Bool) -> (x: [Double], p: [Double]) {
            MapMetalView.phoneTimeSteps = timeSteps
            let dt = 1 / hz, per = Int(hz / 60)
            v.proofBegin(); v.proofSetCamera(mid, scale: scale)
            for _ in 0..<10 { v.proofStep(dt: dt) }
            var xs: [Double] = [Double(m.camera.position.x)]
            v.proofCoast(CGPoint(x: vx, y: 0))
            for i in 1...(36 * per) { v.proofStep(dt: dt); if i % per == 0 { xs.append(Double(m.camera.position.x)) } }
            v.proofCoast(.zero)
            // the card: the titled orb nearest the middle
            var ps: [Double] = []
            if let id = v.proofTitledIDs.filter({ homes[$0] != nil }).sorted().min(by: { hypot(homes[$0]!.x - mid.x, homes[$0]!.y - mid.y) < hypot(homes[$1]!.x - mid.x, homes[$1]!.y - mid.y) }) {
                v.proofCard(id)
                let marks = Set([Int(0.1 * hz), Int(0.2 * hz), Int(0.4 * hz)])
                for i in 1...Int(0.4 * hz) { v.proofStep(dt: dt); if marks.contains(i) { ps.append(Double(m.card.progress)) } }
                v.proofCard(nil)
                for _ in 0..<Int(0.6 * hz) { v.proofStep(dt: dt) }
            }
            v.proofEnd()
            MapMetalView.phoneTimeSteps = steps0
            return (xs, ps)
        }
        let on60 = runAt(60, timeSteps: true), on120 = runAt(120, timeSteps: true)
        let off60 = runAt(60, timeSteps: false), off120 = runAt(120, timeSteps: false)
        // The oracle (today's 60 Hz coast): x_n = x_0 − v·pm·scale·Σ_{i<n} f^i, until the speed drops under the stop threshold.
        var ox: [Double] = [on60.x[0]], speed = Double(vx), x = on60.x[0]
        for _ in 1...36 {
            if speed == 0 { ox.append(x); continue }
            x -= speed * pm * Double(scale); ox.append(x)
            speed *= f0; if speed < Double(MapInputTuning.coastStopThreshold) { speed = 0 }
        }
        func maxD(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.max() ?? .infinity }
        let pOracle = [0.1, 0.2, 0.4].map { 1 - pow(1 - Double(MapCardTuning.morphLerp), 60 * $0) }
        let travel = abs(on60.x.last! - on60.x[0])
        row("(T1) -MapPhoneTimeSteps: a flick's camera at each 60 Hz frame time, 60 = 120 (≤ 0.5 pt) = the oracle (≤ 0.5 pt); the morph at 0.1 / 0.2 / 0.4 s, 60 = 120 (≤ 0.01) = 1 − 0.9^(60 t)",
            maxD(on60.x, on120.x) <= 0.5 && maxD(on60.x, ox) <= 0.5 && maxD(on120.x, ox) <= 0.5 && travel > 50
                && on60.p.count == 3 && maxD(on60.p, on120.p) <= 0.01 && maxD(on60.p, pOracle) <= 0.01,
            String(format: "flick travel %.1f pt · |60 − 120| %.3f pt · |60 − oracle| %.3f · |120 − oracle| %.3f · morph 60 %@ · 120 %@ · oracle %@",
                   travel, maxD(on60.x, on120.x), maxD(on60.x, ox), maxD(on120.x, ox),
                   on60.p.map { String(format: "%.3f", $0) }.joined(separator: "/"), on120.p.map { String(format: "%.3f", $0) }.joined(separator: "/"),
                   pOracle.map { String(format: "%.3f", $0) }.joined(separator: "/")))
        // off: 120 runs ahead; 60 is today's per-frame path (= the oracle) and the morph 1 − 0.9^frames
        let ahead = abs(off120.x[6] - off60.x[6]), pAhead = abs((off120.p.first ?? 0) - (off60.p.first ?? 0))
        let off120Oracle = [12, 24, 48].map { 1 - pow(0.9, Double($0)) }
        row("(T2) control, the switch off (default): 120 runs the flick and the morph ahead in time (camera at 0.1 s > 5 pt, morph at 0.1 s > 0.05); 60 off = the 60 Hz oracle; 120 off's morph = 1 − 0.9^frames",
            ahead > 5 && pAhead > 0.05 && maxD(off60.x, ox) <= 0.5 && maxD(off120.p, off120Oracle) <= 0.01,
            String(format: "camera at 0.1 s: 120 − 60 = %.1f pt · morph at 0.1 s: %.3f vs %.3f · |off 60 − oracle| %.3f pt · off 120 morph %@ (oracle %@)",
                   ahead, off120.p.first ?? -1, off60.p.first ?? -1, maxD(off60.x, ox),
                   off120.p.map { String(format: "%.3f", $0) }.joined(separator: "/"), off120Oracle.map { String(format: "%.3f", $0) }.joined(separator: "/")))
        #else
        lines.append("INFO the time-steps rows are the iPhone's (the Mac's coast and morph already step by time)")
        #endif
        return MapNewMapSelfTest.head("MapPhoneStepsSelfTest", lines)
    }
}

// MARK: - 2d · stage 7 · 7.6 — New's presented probe (code 20) stamped with presentedTime

/// `-MapPresentedStampSelfTest` (New; Mac and Sim). A live coast (~1.5 s of frames) with the recorder on; every presented
/// handler logs its own run time (what code 20 was stamped with before 7.6) beside the drawable's presentedTime (what it is
/// stamped with now). Rows (Mac): (P1) every shown present's code-20 probe is stamped with its presentedTime; (P2) the reader's
/// on-time row and gaps, computed both ways (before = handler times, after = the probes); (P3) control: the handler times differ
/// from presentedTime (they lag it), else the change would be invisible. On the Simulator there is no presented handler (the
/// SDK has none): 0 code-20 probes while frames are drawn, both before and after (the reader uses ticks there).
@MainActor
enum MapPresentedStampSelfTest {
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let v = MapHost.debugCurrent as? MapMetalView, let c = v.controller, !v.model.library.isEmpty else {
            return "[MapPresentedStampSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        let wasOn = PerfRecorder.on
        if !wasOn { PerfRecorder.shared.start() }
        defer { if !wasOn { PerfRecorder.shared.stop() } }
        for _ in 0..<80 where !v.restPaused { await sleep(0.1) }
        MapMetalView.debugPresentedLog = []
        let t0 = CACurrentMediaTime(), k0 = v.ticks
        // a live coast: the camera moves every frame until the friction stops it
        c.model.camera.coastVelocity = CGPoint(x: 9, y: 4); v.wakeFromRest("touch")
        for _ in 0..<40 where c.model.camera.coastVelocity != .zero { await sleep(0.1) }
        await sleep(0.6)   // the last handlers land
        let log = MapMetalView.debugPresentedLog ?? []; MapMetalView.debugPresentedLog = nil
        let probes = PerfRecorder.shared.debugProbes(code: MapProbe.presented.rawValue, since: t0 - 0.1)
        let ticks = v.ticks - k0
        #if targetEnvironment(simulator)
        row("(S1) Simulator: no presented handler — 0 code-20 probes while frames are drawn (the reader stands in ticks)",
            probes.isEmpty && log.isEmpty && ticks > 20, "probes \(probes.count) · handler calls \(log.count) · ticks \(ticks)")
        #else
        let shown = log.filter { $0.presented > 0 }
        guard shown.count >= 20 else {
            row("(P0) enough presented frames to read (≥ 20)", false, "shown \(shown.count) of \(log.count) handler calls · ticks \(ticks) "
                + "(the window may be off screen or the display asleep: INCONCLUSIVE, the stamp is not proven)")
            return MapNewMapSelfTest.head("MapPresentedStampSelfTest", lines)
        }
        let pts = Set(probes.filter { $0.v > 0 }.map { Int64(($0.t * 1e9).rounded()) })
        let matched = shown.filter { pts.contains(Int64(($0.presented * 1e9).rounded())) }.count
        row("(P1) every shown present's code-20 probe carries its presentedTime", matched == shown.count && probes.filter { $0.v > 0 }.count == shown.count,
            "shown \(shown.count) · probes at presentedTime \(matched) · shown probes \(probes.filter { $0.v > 0 }.count)")
        // the reader's on-time row (read_phone.py: gaps < 1.38 vsyncs at the display's top rate), both ways
        let hz = Double(UIScreen.main.maximumFramesPerSecond), vs = 1000 / hz
        func stats(_ ts: [Double]) -> (on: Double, p50: Double, p95: Double, offGrid: Double) {
            let s = ts.sorted(), g = zip(s, s.dropFirst()).map { ($1 - $0) * 1000 }
            guard !g.isEmpty else { return (0, 0, 0, 0) }
            let gs = g.sorted()
            func pc(_ p: Double) -> Double { gs[min(gs.count - 1, Int(Double(gs.count - 1) * p + 0.5))] }
            // how far each gap sits from a whole number of vsyncs (0 = on the display's grid)
            let off = g.map { abs($0 - (($0 / vs).rounded()) * vs) }.sorted()
            return (100 * Double(g.filter { $0 < 1.38 * vs }.count) / Double(g.count), pc(0.5), pc(0.95), off[min(off.count - 1, Int(Double(off.count - 1) * 0.95 + 0.5))])
        }
        let before = stats(shown.map(\.handler)), after = stats(probes.filter { $0.v > 0 }.map(\.t))
        func f(_ x: Double) -> String { String(format: "%.2f", x) }
        row("(P2) the reader's row: after (presentedTime) sits on the display's grid (95 % of gaps within 0.25 ms of whole vsyncs)",
            after.offGrid < 0.25,
            "\(Int(hz)) Hz · before (handler time): on time \(f(before.on)) % · gap p50 / p95 \(f(before.p50)) / \(f(before.p95)) ms · off-grid p95 \(f(before.offGrid)) ms → "
            + "after: on time \(f(after.on)) % · gap p50 / p95 \(f(after.p50)) / \(f(after.p95)) ms · off-grid p95 \(f(after.offGrid)) ms")
        let lag = shown.map { ($0.handler - $0.presented) * 1000 }.sorted()
        row("(P3) control: the handler runs after presentedTime (the old stamp differs from the new: lag p50 > 0.05 ms) and sits off the grid more",
            lag[lag.count / 2] > 0.05 && before.offGrid > after.offGrid,
            "handler − presentedTime p50 / max \(f(lag[lag.count / 2])) / \(f(lag.last ?? 0)) ms · off-grid p95 before \(f(before.offGrid)) vs after \(f(after.offGrid)) ms")
        #endif
        return MapNewMapSelfTest.head("MapPresentedStampSelfTest", lines)
    }
}
// MARK: - 2d · stage 8 · 8.9 — P7 "vary tint by recency" on both Maps

@MainActor
enum MapRecencyTintSelfTest {
    /// `-MapRecencyTintSelfTest` (with `-OpenMap -MapRenderer today -UITestLibraryFresh`; Mac and iPhone), on the harness
    /// clock. Plan §2 P7: each orb's tint within its region varies with how recently the entry was edited (CanvasView's
    /// `map.tintByRecency`, on by default; the shade is pushed to the shared controller, so New has it by construction —
    /// this reads it in the pixels). Per appearance (light, dark), at the overview and the zoom framing, an offscreen still
    /// of each Map (Today's SKRenderer, then a live flip to New): each on-screen orb's colour = the per-channel median of 16
    /// pixels on a circle at 0.72 of its drawn radius (off its title; points inside another orb's disc or under a region pill skipped). Per region on screen, the oldest and newest entry
    /// (by `updatedAt`, read from the library, apart from the code under test). Rows:
    ///  - positive control (light; Today's dark Map clamps the shade to nothing visible, said as INFO): on Today the pair it
    ///    draws most apart differs (the reading sees the tint);
    ///  - New: the same pair differs, and every sampled orb's colour on New equals Today's (max channel Δ ≤ 12/255);
    ///  - order: in each pair the newer is brighter (HSB brightness) or, where brightness is clamped, less saturated
    ///    (CanvasView's `familyTint`: brightness × (0.78 + 0.44 t), saturation × (1.05 − 0.15 t)); both ends clamped →
    ///    "same"; never reversed, and each pair's verdict on New = Today's;
    ///  - control on New: `map.tintByRecency` off (the shade from the id's hash instead) moves the pair's colours; on again
    ///    → back to the first reading (≤ 1/255).
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let scene0 = MapHost.debugCurrent as? CorpusPhysicsScene, let c = scene0.controller, !c.model.library.isEmpty else {
            return "[MapRecencyTintSelfTest] FAIL — not on today's Map (launch with -MapRenderer today)"
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "[MapRecencyTintSelfTest] FAIL — no Metal" }
        let skr = SKRenderer(device: device)
        let px: CGFloat = 2
        let startDark = !scene0.appearanceIsLight
        let nodes = scene0.proofLibrary.nodes
        let updated = Dictionary(nodes.map { ($0.id, $0.updatedAt.timeIntervalSince1970) }, uniquingKeysWith: { a, _ in a })
        let region = MapColorProbe.territoryOfNode
        let framings = MapProofHarness.framings(scene0)
        lines.append("INFO library \(nodes.count) · regions \(Set(region.values).count) · updatedAt span \(String(format: "%.1f", ((updated.values.max() ?? 0) - (updated.values.min() ?? 0)) / 86400)) days · tintByRecency \(UserDefaults.standard.object(forKey: "map.tintByRecency") as? Bool ?? true)")

        let shotDir = MapProofHarness.dir("recency-tint")
        /// Per framing: the pills' boxes (both Maps' frames; the same pills, the same places).
        var pillBoxes: [String: [CGRect]] = [:]
        /// The proof frame's orb (x, y, scale, alpha, diameter) per framing, per Map (for the INFO on outliers).
        var frameInfo: [String: [String: String]] = [:]
        /// Per framing: orb id → its drawn colour (0…255) in an offscreen still of `h`.
        func read(_ h: any MapDebugHooks) -> [String: [String: SIMD3<Float>]] {
            var out: [String: [String: SIMD3<Float>]] = [:]
            for fr in framings {
                h.proofBegin(); h.proofSetCamera(fr.position, scale: fr.scale); _ = MapProofHarness.stepToRest(h)
                let tag = (h is MapMetalView ? "N:" : "T:") + fr.name
                let pf = h.proofFrame()
                // the region pills (New draws them into its still; Today's are a SwiftUI overlay its SKRenderer still leaves
                // out): a sample point under a pill's box (generous: 75 × 18 pt half-sizes) is skipped on both Maps
                for l in pf.pills where l.alpha > 0.05 { pillBoxes[fr.name, default: []].append(CGRect(x: l.x - 75, y: l.y - 18, width: 150, height: 36)) }
                for o in pf.orbs {
                    let vp = h.debugOrbViewPoint(o.id) ?? .zero
                    frameInfo[tag, default: [:]][o.id] = String(format: "view %.0f,%.0f s %.2f a %.2f d %.0f", vp.x, vp.y, o.scale, o.alpha, o.diameter)
                }
                let clear = MapProofHarness.groundRGB(dark: !h.appearanceIsLight)
                let img: CGImage?
                if let sc = h as? CorpusPhysicsScene { img = sc.proofRender(scale: px, clear: clear, renderer: skr, device: device, queue: queue) }
                else if let v = h as? MapMetalView { img = v.proofRender(scale: px, clear: clear) }
                else { img = nil }
                let size = h.hookSize
                var got: [String: SIMD3<Float>] = [:]
                if let img, let png = UIImage(cgImage: img).pngData() {   // the stills, for the log's sheet (tmp/mapproof/recency-tint/)
                    try? png.write(to: shotDir.appendingPathComponent("\(tag)-\(h.appearanceIsLight ? "light" : "dark").png".replacingOccurrences(of: ":", with: "-")))
                }
                if let img {
                    let w = img.width, hh = img.height
                    var buf = [UInt8](repeating: 0, count: w * hh * 4)
                    let ok = buf.withUnsafeMutableBytes { b -> Bool in
                        guard let ctx = CGContext(data: b.baseAddress, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: hh)); return true
                    }
                    let lib = c.model.library
                    // every drawn disc on screen (for the overlap rule: a sample point inside another orb's disc is skipped,
                    // since the two Maps need not stack overlapping orbs in the same order)
                    var discs: [(id: String, p: CGPoint, r: CGFloat)] = []
                    for (i, id) in lib.ids.enumerated() {
                        if let p = h.debugOrbViewPoint(id), let d = c.model.orbs.onScreenDiameter[i], d > 0 { discs.append((id, p, d / 2)) }
                    }
                    for (i, id) in lib.ids.enumerated() where ok && region[id] != nil {
                        guard let p = h.debugOrbViewPoint(id), let d = c.model.orbs.onScreenDiameter[i], d >= 14,
                              p.x > d, p.y > d, p.x < size.width - d, p.y < size.height - d else { continue }
                        var rs: [Float] = [], gs: [Float] = [], bs: [Float] = []
                        for k in 0..<16 {
                            let a = Double(k) * .pi / 8, r = 0.72 * d / 2
                            let q = CGPoint(x: p.x + CGFloat(cos(a)) * r, y: p.y + CGFloat(sin(a)) * r)
                            if discs.contains(where: { $0.id != id && hypot(q.x - $0.p.x, q.y - $0.p.y) < $0.r + 2 }) { continue }
                            if (pillBoxes[fr.name] ?? []).contains(where: { $0.contains(q) }) { continue }
                            let x = Int((q.x * px).rounded(.down)), y = Int((q.y * px).rounded(.down))
                            guard x >= 0, y >= 0, x < w, y < hh else { continue }
                            let o = (y * w + x) * 4
                            rs.append(Float(buf[o])); gs.append(Float(buf[o + 1])); bs.append(Float(buf[o + 2]))
                        }
                        guard rs.count >= 6 else { continue }
                        let m = rs.count / 2
                        got[id] = SIMD3(rs.sorted()[m], gs.sorted()[m], bs.sorted()[m])
                    }
                }
                h.proofEnd()
                out[fr.name] = got
            }
            return out
        }
        func dmax(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = abs(a - b); return max(d.x, max(d.y, d.z)) }
        func hsb(_ v: SIMD3<Float>) -> (s: Float, b: Float) {
            let mx = max(v.x, max(v.y, v.z)), mn = min(v.x, min(v.y, v.z))
            return (mx > 0 ? (mx - mn) / mx : 0, mx / 255)
        }
        /// Per region on screen (per framing): (oldest, newest) by updatedAt, when the two differ.
        func pairs(_ r: [String: [String: SIMD3<Float>]]) -> [(fr: String, old: String, new: String, days: Double)] {
            var out: [(String, String, String, Double)] = []
            for (fr, got) in r.sorted(by: { $0.key < $1.key }) {
                for key in Set(got.keys.compactMap { region[$0] }).sorted() {
                    let m = got.keys.filter { region[$0] == key && updated[$0] != nil }.sorted { updated[$0]! != updated[$1]! ? updated[$0]! < updated[$1]! : $0 < $1 }
                    guard let a = m.first, let b = m.last, a != b, updated[b]! - updated[a]! > 60 else { continue }
                    out.append((fr, a, b, (updated[b]! - updated[a]!) / 86400))
                }
            }
            return out
        }
        func ordered(_ o: SIMD3<Float>, _ n: SIMD3<Float>) -> Bool {
            let a = hsb(o), b = hsb(n)
            return b.b > a.b + 1.0 / 255 || (abs(b.b - a.b) <= 1.0 / 255 && b.s < a.s - 0.004)
        }
        func fmt(_ v: SIMD3<Float>?) -> String { v.map { "(\(Int($0.x)),\(Int($0.y)),\(Int($0.z)))" } ?? "nil" }

        // Today, both appearances
        var today: [Bool: [String: [String: SIMD3<Float>]]] = [:]
        for dark in [startDark, !startDark] {
            await MapProofHarness.setAppearance(scene0, dark: dark); await sleep(0.4)
            today[dark] = read(scene0)
        }
        // the live flip to New (CanvasView mounts the controller's Metal view), restored after
        let storedChoice = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[MapRendererChoice.key]
        let storedTint = UserDefaults.standard.object(forKey: "map.tintByRecency")
        defer {
            if let storedTint { UserDefaults.standard.set(storedTint, forKey: "map.tintByRecency") } else { UserDefaults.standard.removeObject(forKey: "map.tintByRecency") }
            c.switchRenderer(to: .today)
            MapRendererSwitch.shared.set(.today)
            if let storedChoice { UserDefaults.standard.set(storedChoice, forKey: MapRendererChoice.key) }
            else { UserDefaults.standard.removeObject(forKey: MapRendererChoice.key) }
        }
        c.switchRenderer(to: .new)
        MapRendererSwitch.shared.set(.new)
        for _ in 0..<40 where !(MapHost.debugCurrent is MapMetalView) { await sleep(0.25) }
        await sleep(1.0)
        guard let v = c.metalView, MapHost.debugCurrent === v else { return MapNewMapSelfTest.head("MapRecencyTintSelfTest", lines + ["FAIL no new Map after the flip"]) }
        var new: [Bool: [String: [String: SIMD3<Float>]]] = [:]
        for dark in [startDark, !startDark] {
            await MapProofHarness.setAppearance(v, dark: dark); await sleep(0.4)
            new[dark] = read(v)
        }
        var widest: (fr: String, old: String, new: String, days: Double)?
        /// A pair's verdict from its two drawn colours: newer brighter (or, brightness clamped, less saturated) = "ordered";
        /// both within 2/255 = "same" (the rule clamped at both ends: no visible shade); else "reversed".
        func verdict(_ o: SIMD3<Float>, _ n: SIMD3<Float>) -> String { dmax(o, n) <= 2 ? "same" : ordered(o, n) ? "ordered" : "reversed" }
        for dark in [false, true] {
            guard let t = today[dark], let n = new[dark] else { continue }
            let side = dark ? "dark" : "light"
            let ps = pairs(t)
            guard !ps.isEmpty else { row("\(side) a region with two ages on screen", false, "pairs 0"); continue }
            // the pair Today shows most differently (the positive control: the reading sees the tint)
            let w = ps.max { a, b in
                let da = t[a.fr].flatMap { g in g[a.old].flatMap { x in g[a.new].map { dmax(x, $0) } } } ?? 0
                let db = t[b.fr].flatMap { g in g[b.old].flatMap { x in g[b.new].map { dmax(x, $0) } } } ?? 0
                return da != db ? da < db : a.old > b.old
            }!
            if dark == startDark { widest = w }
            let to = t[w.fr]![w.old]!, tn = t[w.fr]![w.new]!
            let no = n[w.fr]?[w.old], nn = n[w.fr]?[w.new]
            lines.append("INFO \(side) pair Today shows most apart (\(w.fr)): \(w.old.prefix(8)) → \(w.new.prefix(8)), \(String(format: "%.1f", w.days)) days · Today \(fmt(to)) → \(fmt(tn)) · New \(fmt(no)) → \(fmt(nn))")
            let nd = no.flatMap { a in nn.map { dmax(a, $0) } }
            if dark && dmax(to, tn) < 6 {
                // Today's own dark Map shows no shade here (the dark look clamps it): no positive control in dark; rows 3–4 still compare
                lines.append("INFO dark: Today draws no visible recency shade (most-apart pair Δ \(Int(dmax(to, tn)))); New Δ \(nd.map { String(Int($0)) } ?? "nil")")
            } else {
                row("\(side) 1 positive control: Today draws a region's oldest and newest entry in different tints (max channel Δ ≥ 6)", dmax(to, tn) >= 6, "Δ \(Int(dmax(to, tn)))")
                row("\(side) 2 New draws the same pair in different tints too (Δ ≥ 6)", (nd ?? 0) >= 6, "Δ \(nd.map { String(Int($0)) } ?? "nil")")
            }
            var ds: [(Float, String)] = [], missing = 0
            for (fr, got) in t { for (id, a) in got { if let b = n[fr]?[id] { ds.append((dmax(a, b), "\(fr):\(id.prefix(8)) T\(fmt(a)) [\(frameInfo["T:" + fr]?[id] ?? "-")] N\(fmt(b)) [\(frameInfo["N:" + fr]?[id] ?? "-")]")) } else { missing += 1 } } }
            ds.sort { $0.0 > $1.0 }
            let within = ds.filter { $0.0 <= 12 }.count
            row("\(side) 3 every sampled orb: New's colour = Today's (max channel Δ ≤ 12)", !ds.isEmpty && within == ds.count && missing == 0,
                "\(within)/\(ds.count) within · worst Δ \(Int(ds.first?.0 ?? 0)) · missing on New \(missing)")
            for fr in framings.map(\.name) {
                let f = ds.filter { $0.1.hasPrefix(fr + ":") }
                lines.append("INFO \(side) \(fr): \(f.filter { $0.0 <= 12 }.count)/\(f.count) within 12")
            }
            if within < ds.count { lines.append("INFO \(side) worst: " + ds.prefix(6).map { "Δ\(Int($0.0)) \($0.1)" }.joined(separator: " · ")) }
            func tally(_ g: [String: [String: SIMD3<Float>]]) -> [String: Int] {
                var c: [String: Int] = [:]
                for p in ps { if let a = g[p.fr]?[p.old], let b = g[p.fr]?[p.new] { c[verdict(a, b), default: 0] += 1 } else { c["missing", default: 0] += 1 } }
                return c
            }
            let vt = tally(t), vn = tally(n)
            let both = ps.filter { p in t[p.fr].flatMap { g in g[p.old].flatMap { a in g[p.new].map { verdict(a, $0) } } } == n[p.fr].flatMap { g in g[p.old].flatMap { a in g[p.new].map { verdict(a, $0) } } } }.count
            row("\(side) 4 the order: no region pair drawn newer-darker (reversed 0) on either Map, and each pair's verdict on New = Today's",
                (vt["reversed"] ?? 0) == 0 && (vn["reversed"] ?? 0) == 0 && both == ps.count,
                "\(ps.count) pairs · Today \(vt.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) · New \(vn.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) · same verdict \(both)/\(ps.count)")
        }
        // control on New, in the starting appearance: the tint follows the recency switch
        await MapProofHarness.setAppearance(v, dark: startDark); await sleep(0.4)
        if let w = widest, let before = new[startDark]?[w.fr] {
            UserDefaults.standard.set(false, forKey: "map.tintByRecency"); await sleep(1.5)
            let off = read(v)[w.fr] ?? [:]
            UserDefaults.standard.set(true, forKey: "map.tintByRecency"); await sleep(1.5)
            let back = read(v)[w.fr] ?? [:]
            let moved = [w.old, w.new].map { id in before[id].flatMap { a in off[id].map { dmax(a, $0) } } ?? 0 }
            let ret = before.keys.map { id in before[id].flatMap { a in back[id].map { dmax(a, $0) } } ?? 99 }.max() ?? 99
            let movedAll = before.keys.filter { id in before[id].flatMap { a in off[id].map { dmax(a, $0) >= 3 } } ?? false }.count
            row("5 control (New): tintByRecency off → the pair's colours move (one of the two by ≥ 3); on again → back (≤ 1)", (moved.max() ?? 0) >= 3 && ret <= 1,
                "off Δ old \(Int(moved[0])) new \(Int(moved[1])) · \(movedAll)/\(before.count) orbs moved ≥ 3 · on again worst Δ \(Int(ret))")
        } else { row("5 control (New): a widest pair to read", false, "none") }
        return MapNewMapSelfTest.head("MapRecencyTintSelfTest", lines)
    }
}
#endif   // DEBUG
