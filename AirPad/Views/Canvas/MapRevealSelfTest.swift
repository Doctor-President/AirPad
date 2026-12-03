#if DEBUG
import UIKit
import Metal

/// 2d · stage 3 — `-MapRevealSelfTest` (with `-OpenMap -UITestLibraryFresh`; `-MapRenderer new -goodflow.map.orbs all`, or
/// `-MapRenderer today -goodflow.map.orbs reveal` for row (8); Mac and iPhone Simulator; harness clock, offscreen: works
/// with the screen locked). Design `sweep-2d/stage3-design.md` §4. 3.2's rows:
///   (S) one still per tier = Good Flow's own still renderer drawing the same uniforms (`GoodFlowStillRenderer`, the
///       slot's centre cropped), byte for byte.
///   (5) pacing: over a scripted zoom sweep, no tick encodes more than one still while input lasts, and every fill buffer
///       is committed right after its tick's frame buffer (the commit log); controls: fills do happen during input, and
///       more than one in a tick once input stops.
///   (6) memory: after the sweep and an overview pass in "All Good Flow", the pool ≤ the budget (24 MB).
///   (7) a memory warning → the pool holds 0 bytes (control: it held some before).
///   (8) under Today with "Orbs" ≠ Flat: no pool exists (0 made, 0 bytes, Good Flow's pipelines never asked for).
/// 3.3 adds rows (1)–(4) (the reveal). The test removes any `goodflow.map.orbs` it wrote (the launch argument stays).
@MainActor
enum MapRevealSelfTest {
    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent, hooks.proofHomes.count > 1 else { return "[MapRevealSelfTest] FAIL — no Map" }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let orbs = GoodFlowMapOrbs.current
        lines.append("INFO renderer \(hooks is MapMetalView ? "new" : "today") · size \(Int(hooks.hookSize.width))×\(Int(hooks.hookSize.height))"
                     + " · orbs \(orbs.label) · orbs in the library \(hooks.proofHomes.count) · budget \(MapOrbStills.budgetBytes >> 20) MB")
        defer { UserDefaults.standard.removeObject(forKey: GoodFlowMapSettings.K.orbs) }
        guard let v = hooks as? MapMetalView else {
            row("(8) Today with Orbs \(orbs.label): no still pool (0 made, 0 bytes, 0 pipeline asks)",
                orbs != .flat && MapOrbStills.created == 0 && MapOrbStills.liveBytes == 0 && MapOrbStills.warmAsks == 0,
                "made \(MapOrbStills.created) · bytes \(MapOrbStills.liveBytes) · asks \(MapOrbStills.warmAsks) · orbs \(orbs.label)")
            return MapNewMapSelfTest.head("MapRevealSelfTest", lines)
        }
        guard orbs == .all else { return "[MapRevealSelfTest] FAIL — launch with -goodflow.map.orbs all" }
        let frs = MapProofHarness.framings(v)
        guard let zoom = frs.first(where: { $0.name == "zoom" }), let overview = frs.first(where: { $0.name == "overview" })
        else { return "[MapRevealSelfTest] FAIL — no framings" }

        // (S) one still per tier against Good Flow's own still renderer
        v.proofBegin()
        v.proofSetCamera(zoom.position, scale: zoom.scale)
        _ = MapProofHarness.stepToRest(v)
        v.debugFillStillsNow()
        if let id = v.model.library.ids.indices.min(by: { a, b in
            let pa = v.model.orbs.placePoint(a), pb = v.model.orbs.placePoint(b)
            return hypot(pa.x - zoom.position.x, pa.y - zoom.position.y) < hypot(pb.x - zoom.position.x, pb.y - zoom.position.y)
        }) {
            for t in 0..<3 {
                let r = v.debugStillAgainstRenderer(slot: id, tier: t)
                row("(S) tier \(MapOrbStills.tierPx[t]) px: the Map's still = GoodFlowStillRenderer, same uniforms (centre crop)",
                    r.compared > 0 && r.differ == 0,
                    "\(r.differ) of \(r.compared) bytes differ (max Δ \(r.maxD)) · slot \(MapOrbStills.slotPx(MapOrbStills.tierPx[t])) px, crop \(MapOrbStills.tierPx[t]) · variant \(GoodFlowSettings.shared.variant.rawValue)")
            }
        }
        v.proofEnd()

        // (5) pacing: a scripted zoom sweep (input held), then the input stops and the rest fills
        let size = v.bounds.size
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: Int(size.width * 2),
                                                         height: Int(size.height * 2), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        guard let tex = v.renderer.device.makeTexture(descriptor: d) else { return "[MapRevealSelfTest] FAIL — no texture" }
        v.stills?.purge()
        v.proofBegin()
        v.proofSetCamera(zoom.position, scale: 1.6)
        _ = MapProofHarness.stepToRest(v)
        v.debugFillLog = []
        // The GPU budget (last frame + a still's mean ≤ 3.0 ms) depends on this machine's GPU and the view's size (a Debug
        // Mac at 746 × 840 pt let 0–1 through in an earlier run): lifted here, so the per-tick cap is what is tested.
        v.debugFillBudgetMs = .infinity
        defer { v.debugFillBudgetMs = nil }
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let s0 = v.model.camera.scale
        v.proofGestureBegan()
        for _ in 0..<100 {
            v.proofZoom(by: 0.985, at: centre)   // < 1 zooms in: the orbs grow through the tiers
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        let s1 = v.model.camera.scale
        v.proofGestureEnded(velocity: nil)
        // the input window runs out (0.4 s), then the camera is moved by no input (the overview): the wants fill at rest
        for _ in 0..<60 {
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        v.proofSetCamera(overview.position, scale: overview.scale)
        var idleTicks = 0
        for k in 0..<480 {
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
            idleTicks = k + 1
            if k > 60, v.stillWants.isEmpty, (v.stills?.inFlightCount ?? 0) == 0 { break }
        }
        let log = v.debugFillLog
        let duringInput = log.filter { $0.input }, idle = log.filter { !$0.input }
        let maxInput = duringInput.map { $0.stills }.max() ?? 0
        row("(5) pacing: while input lasts no tick encodes more than one still (GPU budget lifted; control: fills do happen)",
            !duringInput.isEmpty && maxInput <= 1,
            String(format: "fill commits during input %d (stills in them: max %d, total %d) · camera scale %.3f → %.3f", duringInput.count,
                   maxInput, duringInput.reduce(0) { $0 + $1.stills }, Double(s0), Double(s1)))
        lines.append(String(format: "INFO the budget it lifted: last frame GPU %.3f ms + a still's running mean %.3f ms against %.1f ms",
                            v.lastFrameGPUms, v.stills?.meanStillMs ?? 0, MapMetalView.fillBudgetMs))
        row("(5) pacing: every fill buffer is committed right after its tick's frame buffer", !log.isEmpty && log.allSatisfy { $0.afterFrame },
            "\(log.filter { $0.afterFrame }.count) of \(log.count) fill commits follow their tick's frame commit")
        row("(5) control: with no input a tick takes more than one still (up to \(MapMetalView.fillsAtRest)) — the overview, moved to without input",
            (idle.map { $0.stills }.max() ?? 0) > 1, "after the input: \(idle.count) fill commits, max \(idle.map { $0.stills }.max() ?? 0) in a tick, \(idleTicks) ticks to an empty want list")

        // (6) memory: an overview pass too (every orb on screen wants a still), then the pool's bytes against the budget
        v.proofSetCamera(overview.position, scale: overview.scale)
        for k in 0..<240 {
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
            if k > 30, v.stillWants.isEmpty, (v.stills?.inFlightCount ?? 0) == 0 { break }
        }
        v.debugFillStillsNow()
        let st = v.stills
        let bytes = st?.bytes ?? 0
        let tierBytes = (0..<3).map { t in st?.arrays[t].map(MapOrbStills.texelBytes) ?? 0 }
        lines.append(String(format: "INFO allocatedSize (Metal's own count; 0 on the Simulator) %.2f MB",
                            Double((0..<3).reduce(0) { $0 + (st?.arrays[$1]?.allocatedSize ?? 0) }) / 1_048_576))
        row("(6) memory: the pool ≤ the budget after the sweep and an overview pass (All Good Flow)",
            bytes > 0 && bytes <= MapOrbStills.budgetBytes,
            String(format: "%.2f MB of %.0f MB (128: %.2f · 256: %.2f · 512: %.2f MB; slices %@) · stills filled %d",
                   Double(bytes) / 1_048_576, Double(MapOrbStills.budgetBytes) / 1_048_576, Double(tierBytes[0]) / 1_048_576,
                   Double(tierBytes[1]) / 1_048_576, Double(tierBytes[2]) / 1_048_576,
                   (st?.sliceCounts.map(String.init).joined(separator: "/") ?? "-") as NSString, st?.filled ?? 0))
        if let st {
            for t in 0..<3 where !st.stillMs[t].isEmpty {
                let a = st.stillMs[t].sorted()
                lines.append(String(format: "INFO fill GPU per still, tier %d px: p50 %.3f · p95 %.3f · max %.3f ms (%d stills, a batch's GPU ÷ its stills)",
                                    MapOrbStills.tierPx[t], a[a.count / 2], a[min(a.count - 1, Int(Double(a.count) * 0.95))], a.last ?? 0, a.count))
            }
        }

        // (7) a memory warning purges the pool
        let before = v.stills?.bytes ?? 0
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let after = v.stills?.bytes ?? -1
        row("(7) a memory warning → the pool holds 0 bytes (control: it held some)", before > 0 && after == 0 && MapOrbStills.liveBytes == 0,
            "before \(before) · after \(after) · live \(MapOrbStills.liveBytes)")
        v.proofEnd()
        return MapNewMapSelfTest.head("MapRevealSelfTest", lines)
    }
}

extension MapMetalView {
    /// (S) — slot `i`'s still at tier `t`, filled into the pool and read back, against `GoodFlowStillRenderer` drawing the
    /// same uniforms at the slot's own size (org 0), its centre cropped. Bytes compared in RGB (the still is opaque).
    func debugStillAgainstRenderer(slot i: Int, tier t: Int) -> (compared: Int, differ: Int, maxD: Int) {
        guard let st = stills, let job = debugStillJob(slot: i, tier: t), let cb = renderer.queue.makeCommandBuffer() else { return (0, 0, 0) }
        st.drop(id: job.id)
        let b = st.encode([job], into: cb, variant: GoodFlowSettings.shared.variant, seq: stillsSeq &+ 1)   // a slice even when all are wanted
        cb.commit(); cb.waitUntilCompleted()
        st.land(b, gpuMs: (cb.gpuEndTime - cb.gpuStartTime) * 1000)
        guard let j = b.jobs.first else { return (0, 0, 0) }
        let mine = st.debugReadSlice(tier: t, slice: j.slice, queue: renderer.queue)
        var ref = job.u
        ref.org = SIMD2(0, 0)
        guard let r = GoodFlowStillRenderer().render(ref, variant: GoodFlowSettings.shared.variant) else { return (0, 0, 0) }
        let T = MapOrbStills.tierPx[t], S = MapOrbStills.slotPx(T), o = (S - T) / 2
        guard mine.count == T * T * 4, r.rgba.count == S * S * 4 else { return (0, 0, 0) }
        var n = 0, differ = 0, m = 0
        for y in 0..<T {
            for x in 0..<T {
                let a = (y * T + x) * 4, b = ((y + o) * S + (x + o)) * 4
                for (ca, cb) in [(a + 2, b), (a + 1, b + 1), (a, b + 2)] {   // BGRA vs RGBA
                    n += 1
                    let dd = abs(Int(mine[ca]) - Int(r.rgba[cb]))
                    if dd != 0 { differ += 1; m = max(m, dd) }
                }
            }
        }
        return (n, differ, m)
    }
}

extension MapOrbStills {
    /// One slice's level 0, read back (BGRA, top row first).
    func debugReadSlice(tier t: Int, slice k: Int, queue: MTLCommandQueue) -> [UInt8] {
        guard let a = arrays[t], let cb = queue.makeCommandBuffer() else { return [] }
        let T = Self.tierPx[t]
        guard let buf = device.makeBuffer(length: T * T * 4, options: .storageModeShared), let bl = cb.makeBlitCommandEncoder() else { return [] }
        bl.copy(from: a, sourceSlice: k, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: T, height: T, depth: 1),
                to: buf, destinationOffset: 0, destinationBytesPerRow: T * 4, destinationBytesPerImage: T * T * 4)
        bl.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: T * T * 4), count: T * T * 4))
    }
}
#endif
