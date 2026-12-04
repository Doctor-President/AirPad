#if DEBUG
import UIKit
import Metal

/// 2d · stage 5 · 5.5 — `-MapLookFallbackSelfTest` (with `-OpenMap -UITestLibraryFresh -ProUnlocked YES`; `-MapRenderer today`
/// or `new`; Mac and iPhone Simulator; design `sweep-2d/stage5-design.md` §2e, §2f, 5.5). The fallbacks (P16) on both Maps,
/// read from what each Map pushed (the look's own matrix, read back: `MapLookInputsDump`) and from its frame-rate code:
///   (1) normal: each study look drawn (Aura, Gradient, Riso dark; Wash = Aura on the light Map), level of detail by radius
///       (the matrix's col 2.x = 0); the panning rate 120 (Today: its `MapAdaptiveRate`, 120 or 60; stage 7's).
///   (2) Low Power (`MapHeatGuard.debugSimulate("lowpower")`): the panning rate 60 while awake (today's `proActiveMapFPS`;
///       New's link) and the small-orb detail on every orb (col 2.x = 1) per study look.
///   (3) critical heat: Flat on both Maps (no study matrix pushed, the orb branch 0).
///   (4) cleared → back (control): the look again, rate 120, col 2.x = 0.
///   (5) New only — Good Flow × a Pro look (§2e): "Orbs" Reveal + Riso → Flat; "Orbs" Flat + Riso → Riso (control). Today:
///       Riso either way (INFO: Today has no Good Flow on the Map).
///   (P) with `-ProLocked YES` (and the pick Riso): Flat on both Maps, the pick kept (Pro lost → `MapLookChoice.effective`).
///   (D) `-MapLookFallbackDrift YES` (live link: Simulator; with `-AppearanceTuner YES -AppearanceTunerReset YES`):
///       the tuner's Aura drift. Off: New rests (0 ticks in 2 s), Today asks its idle rate. On: New ~30 ticks a second at
///       rest (link 30) and u_time runs; Today asks 30 (`tiltMapFPS`). Off again: rests (control).
/// The test puts back the pick, the strengths it read, "Orbs", the heat state and the tuner key it wrote.
@MainActor
enum MapLookFallbackSelfTest {
    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent, hooks.proofHomes.count > 1 else { return "[MapLookFallbackSelfTest] FAIL — no Map" }
        let new = hooks as? MapMetalView, today = hooks as? CorpusPhysicsScene
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let pickedBefore = MapLookChoice.picked
        let orbsBefore = GoodFlowMapSettings.shared.orbs
        // the stored values (not the launch arguments'): what the isolated copy / the Sim had before the test wrote
        let stored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        defer {
            MapLookChoice.picked = pickedBefore
            GoodFlowMapSettings.shared.orbs = orbsBefore
            for k in [MapLookChoice.storageKey, GoodFlowMapSettings.K.orbs] {
                if let v = stored[k] { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
            MapHeatGuard.shared.debugSimulate("normal")
        }
        lines.append("INFO renderer \(new != nil ? "new" : "today") · pick \(pickedBefore.rawValue) · Pro \(MapLookChoice.effective != .flat || pickedBefore == .flat ? "yes" : "no")")

        if UserDefaults.standard.bool(forKey: "MapLookFallbackDrift") {
            await driftRows(hooks, new: new, today: today, row: row, info: { lines.append("INFO " + $0) })
            return MapNewMapSelfTest.head("MapLookFallbackSelfTest", lines)
        }

        /// A few frames on the harness clock, then the look as the Map pushed it.
        func drawnNow() -> (drawn: String, values: [String: [Float]]) {
            hooks.proofBegin()
            for _ in 0..<6 { hooks.proofStep(dt: MapProofHarness.dt) }
            let d = MapLookInputsDump.dump(hooks)
            hooks.proofEnd()
            return (d.drawn, Dictionary(d.values, uniquingKeysWith: { a, _ in a }))
        }
        func matrixKey(_ look: MapOrbLook, light: Bool) -> String { look == .aura ? (light ? "wash.u_wa" : "aura.u_au") : "s2.u_s2" }
        func rate() -> Int { new.map { Int($0.activeRate) } ?? today?.debugFallback.activeFPS ?? -1 }
        /// Not stressed: New 120; Today its `MapAdaptiveRate` (120, or 60 when its frames don't keep up, as on the Simulator:
        /// not a fallback, the phone's rate policy is stage 7).
        func normalRateOK(_ r: Int) -> Bool { new != nil ? r == 120 : (r == 120 || r == 60) }
        let normalName = new != nil ? "rate 120" : "rate = Today's adaptive rate (120 or 60)"

        // (P) Pro lost
        if UserDefaults.standard.bool(forKey: "ProLocked") {
            await MapProofHarness.setAppearance(hooks, dark: true)
            let d = drawnNow()
            row("(P) Pro lost: Flat on this Map, the pick kept", d.drawn.hasPrefix("flat") && d.values["orb.u_fr_on"] == [0]
                && d.values["s2.u_s2"] == nil && d.values["aura.u_au"] == nil && MapLookChoice.picked == pickedBefore,
                "drawn \(d.drawn) · u_fr_on \(d.values["orb.u_fr_on"] ?? []) · pick \(MapLookChoice.picked.rawValue) · effective \(MapLookChoice.effective.rawValue)")
            return MapNewMapSelfTest.head("MapLookFallbackSelfTest", lines)
        }

        let cases: [(MapOrbLook, Bool)] = [(.aura, false), (.gradient, false), (.riso, false), (.gradient, true), (.riso, true), (.aura, true)]
        var currentLight: Bool?
        for (look, light) in cases {
            if currentLight != light { await MapProofHarness.setAppearance(hooks, dark: !light); currentLight = light }
            let name = light && look == .aura ? "Wash (light Aura)" : "\(look.rawValue)\(light ? " light" : "")"
            MapLookChoice.picked = look
            let key = matrixKey(look, light: light)
            MapHeatGuard.shared.debugSimulate("normal")
            let a = drawnNow(), ra = rate()
            MapHeatGuard.shared.debugSimulate("lowpower")
            let b = drawnNow(), rb = rate()
            let lodA = a.values[key].map { $0[8] }, lodB = b.values[key].map { $0[8] }
            // Wash: Today names it "flat+wash" (its orb shader is Flat, every sprite wears Wash); New draws it as light Aura
            func drawnOK(_ d: String) -> Bool { light && look == .aura ? (d == "aura" || d.hasSuffix("+wash")) : d.hasPrefix(look.rawValue) }
            row("(1) \(name), normal: drawn, small-orb detail by radius, \(normalName)", drawnOK(a.drawn) && lodA == 0 && normalRateOK(ra),
                "drawn \(a.drawn) · \(key) col2.x \(lodA.map { "\($0)" } ?? "none") · rate \(ra)")
            row("(2) \(name), Low Power: rate 60 while awake, small-orb detail on every orb", drawnOK(b.drawn) && lodB == 1 && rb == 60,
                "drawn \(b.drawn) · \(key) col2.x \(lodB.map { "\($0)" } ?? "none") · rate \(rb)")
        }
        // (3) critical → Flat; (4) cleared → back
        await MapProofHarness.setAppearance(hooks, dark: true)
        MapLookChoice.picked = .riso
        MapHeatGuard.shared.debugSimulate("critical")
        let c = drawnNow()
        row("(3) critical heat: Flat (no study matrix, orb branch 0)", c.drawn.hasPrefix("flat") && c.values["s2.u_s2"] == nil
            && c.values["orb.u_fr_on"] == [0] && (new?.drawnLook ?? .flat) == .flat,
            "drawn \(c.drawn) · s2 \(c.values["s2.u_s2"] == nil ? "none" : "pushed") · u_fr_on \(c.values["orb.u_fr_on"] ?? [])")
        MapHeatGuard.shared.debugSimulate("normal")
        let e = drawnNow()
        row("(4) control: cleared → Riso again, \(normalName), detail by radius", e.drawn.hasPrefix("riso") && e.values["s2.u_s2"].map { $0[8] } == 0 && normalRateOK(rate()),
            "drawn \(e.drawn) · rate \(rate())")
        // (5) Good Flow × a Pro look
        GoodFlowMapSettings.shared.orbs = .reveal
        let g = drawnNow()
        GoodFlowMapSettings.shared.orbs = .flat
        let h = drawnNow()
        if new != nil {
            row("(5) New: Orbs Reveal + Riso → the orbs draw Flat", g.drawn.hasPrefix("flat") && g.values["s2.u_s2"] == nil,
                "drawn \(g.drawn)")
            row("(5) control: Orbs Flat + Riso → Riso", h.drawn.hasPrefix("riso") && h.values["s2.u_s2"] != nil, "drawn \(h.drawn)")
        } else {
            lines.append("INFO (5) Today: Orbs Reveal + Riso → \(g.drawn); Orbs Flat → \(h.drawn) (Today has no Good Flow on the Map)")
        }
        return MapNewMapSelfTest.head("MapLookFallbackSelfTest", lines)
    }

    /// (D) the Aura drift on the live link (no harness clock).
    private static func driftRows(_ hooks: any MapDebugHooks, new: MapMetalView?, today: CorpusPhysicsScene?,
                                  row: (String, Bool, String) -> Void, info: (String) -> Void) async {
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let tuner = AppearanceTuner.shared
        let hadKey = UserDefaults.standard.object(forKey: AppearanceTuning.storageKey) != nil
        let driftBefore = tuner.state.mapDark.aura.drift
        defer {
            tuner.state.mapDark.aura.drift = driftBefore
            if !hadKey { UserDefaults.standard.removeObject(forKey: AppearanceTuning.storageKey) }
        }
        guard AppearanceTuning.isLive else { row("(D) the tuner is live (launch with -AppearanceTuner YES)", false, "not live"); return }
        await MapProofHarness.setAppearance(hooks, dark: true)
        MapLookChoice.picked = .aura
        if let new { for id in new.model.haloIDs { new.model.clearHalo(id) } }   // a fading halo steps a resting Map (NewMapRest's rule)
        func measure(_ label: String) async -> (ticks: Int, perS: Double, rate: Float, uTime: (Float, Float), todayFPS: Int, todayDrift: Bool) {
            hooks.debugPointerPan(by: CGPoint(x: 1, y: 0))   // a wake, then 1.5 s for the input window and glides to end
            await sleep(1.5)
            let t0 = new?.ticks ?? 0, u0 = new?.debugLookTime ?? 0
            await sleep(2.0)
            let n = (new?.ticks ?? 0) - t0
            return (n, Double(n) / 2.0, new?.linkRate ?? 0, (u0, new?.debugLookTime ?? 0),
                    today?.debugFallback.desiredFPS ?? -1, today?.debugFallback.driftOn ?? false)
        }
        tuner.state.mapDark.aura.drift = false
        let off = await measure("off")
        tuner.state.mapDark.aura.drift = true
        let on = await measure("on")
        tuner.state.mapDark.aura.drift = false
        let off2 = await measure("off again")
        if let new {
            info("New: \(new.debugRestLine)")
            row("(D) New, drift off: rests (0 ticks in 2 s)", off.ticks == 0, "\(off.ticks) ticks · link \(off.rate)")
            row("(D) New, drift on: ~30 ticks a second at rest, link 30, u_time runs", on.perS >= 20 && on.perS <= 40 && on.rate == 30
                && on.uTime.1 > on.uTime.0 + 1, String(format: "%.1f / s · link %.0f · u_time %.2f → %.2f", on.perS, on.rate, on.uTime.0, on.uTime.1))
            row("(D) control: drift off again → rests", off2.ticks == 0, "\(off2.ticks) ticks · link \(off2.rate)")
        } else {
            row("(D) Today, drift off: the idle rate (8)", off.todayFPS == 8 && !off.todayDrift, "asks \(off.todayFPS) · drift \(off.todayDrift)")
            row("(D) Today, drift on: 30 at rest", on.todayFPS == 30 && on.todayDrift, "asks \(on.todayFPS) · drift \(on.todayDrift)")
            row("(D) control: drift off again → 8", off2.todayFPS == 8 && !off2.todayDrift, "asks \(off2.todayFPS) · drift \(off2.todayDrift)")
        }
    }

    // MARK: 2d · stage 5 · 5.7g — the first pick of a Riso / Wash look shows on the next frame

    /// `-MapLookPickSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer new -ProUnlocked YES -appearance.override
    /// light`; Mac + iPhone Simulator; a FRESH launch: the test must be the process's first Wash pick). Window G (real
    /// clicks): New's first pick of Wash showed 1.07 s late, the second at once. The Map is stepped as the link runs it
    /// (`debugTick`: the frame on the harness clock, its command buffer into an offscreen texture), one tick every 1/120 s
    /// of wall time, so Metal's completions land between ticks as they would live. Each tick reads what the encode drew
    /// (`debugDrewLook`: the look's own pipeline, or the orbs' pipeline as its not-ready fallback) and its CPU.
    ///   (1) the first Glass → study-look pick (light: Wash; `-appearance.override dark`: Aura): the look's pipeline drawn
    ///       within 2 frames of the pick, no fallback frame, the pick frame's CPU ≤ 150 ms (Debug; the restyle is ~50 ms of
    ///       it; Today compiles its shader in that frame: window G read +49 ms press → change), and the noise texture not
    ///       made on main (5.7g's cause: made lazily inside the pick frame's encode, 1,069 ms unoptimised);
    ///   (2) control: the same look again in the same launch: on the first frame;
    ///   (3) the first Riso pick (the other appearance): the same as (1);
    ///   (4) every Riso / Wash variant of the looks picked still built in the background (six a look; no failure).
    static func runPick() async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView, let P = MapMetalPipelines.shared, !v.model.library.isEmpty else {
            return "[MapLookPickSelfTest] FAIL — not on the new Map (launch with -MapRenderer new)"
        }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let pickedBefore = MapLookChoice.picked
        let stored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        defer {
            MapLookChoice.picked = pickedBefore
            if let x = stored[MapLookChoice.storageKey] { UserDefaults.standard.set(x, forKey: MapLookChoice.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MapLookChoice.storageKey) }
        }
        let builds0 = P.lookPipelineBuilds
        lines.append("INFO pipelines built before the test: \(builds0) (a fresh launch: 0) · pick \(pickedBefore.rawValue) · light \(v.appearanceIsLight)")
        let r = v.renderer
        let w = max(Int(v.bounds.width * 2), 64), h = max(Int(v.bounds.height * 2), 64)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        guard let tex = r.device.makeTexture(descriptor: d) else { return "[MapLookPickSelfTest] FAIL — no texture" }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        struct Tick { var ms: Double; var cpu: Double; var drew: Int }
        /// Pick `look`, then tick for `seconds` (1/120 s of wall time apart): each tick's time since the pick, CPU, drawn.
        func pick(_ look: MapOrbLook, seconds: Double = 1.5) async -> [Tick] {
            let t0 = CACurrentMediaTime()
            MapLookChoice.picked = look   // as the picker's click: the stored key, the Map's wake
            var out: [Tick] = []
            while CACurrentMediaTime() - t0 < seconds {
                let c0 = CACurrentMediaTime()
                v.debugTick(dt: 1.0 / 120, into: tex)
                let c1 = CACurrentMediaTime()
                out.append(Tick(ms: (c1 - t0) * 1000, cpu: (c1 - c0) * 1000, drew: r.debugDrewLook))
                await sleep(max(0, 1.0 / 120 - (CACurrentMediaTime() - c0)))
            }
            return out
        }
        func describe(_ t: [Tick], kind: Int) -> (first: Int?, fallbacks: Int, text: String) {
            let first = t.firstIndex { $0.drew == kind }
            let fb = t.prefix(first ?? t.count).filter { $0.drew == -kind }.count
            let text = String(format: "first frame with the look's pipeline: %@ · fallback frames before it %d · pick frame CPU %.1f ms · max CPU %.1f ms · ticks %d",
                              first.map { String(format: "#%d at %.0f ms", $0 + 1, t[$0].ms) } ?? "none in \(t.count)", fb,
                              t.first?.cpu ?? -1, t.map(\.cpu).max() ?? -1, t.count)
            return (first, fb, text)
        }
        if UserDefaults.standard.bool(forKey: "MapLookPickTouchNoise") {   // the observation: the noise texture made first, timed
            let n0 = CACurrentMediaTime(); let made = P.noiseForPick() != nil
            lines.append(String(format: "INFO noise texture touched before the pick: %.1f ms (made %@)", (CACurrentMediaTime() - n0) * 1000, made ? "yes" : "no"))
        }
        v.proofBegin()
        // (1) the launch's appearance: Glass, then the first study look (light: Wash; dark: Aura)
        let light = v.appearanceIsLight, firstName = light ? "Wash" : "Aura", firstKind = light ? 4 : 1
        let onMain0 = P.debugNoiseMadeOnMain
        _ = await pick(.glass, seconds: 0.3)
        let a = await pick(.aura)
        let da = describe(a, kind: firstKind)
        let onMain = P.debugNoiseMadeOnMain - onMain0
        row("(1) the first \(firstName) pick draws \(firstName) within 2 frames, no fallback frame, pick frame ≤ 150 ms, the noise not made on main",
            (da.first ?? 99) <= 1 && da.fallbacks == 0 && (a.first?.cpu ?? 999) <= 150 && onMain == 0, da.text + " · noise made on main \(onMain)")
        lines.append("INFO (1) per tick (ms since pick / CPU / drew): " + a.prefix(12).map { String(format: "%.0f/%.1f/%d", $0.ms, $0.cpu, $0.drew) }.joined(separator: " "))
        // (2) control: the second pick in the same launch
        _ = await pick(.glass, seconds: 0.3)
        let b = await pick(.aura, seconds: 0.5)
        let db = describe(b, kind: firstKind)
        row("(2) control: \(firstName) again in the same launch, on the first frame", db.first == 0 && db.fallbacks == 0, db.text)
        // (3) the first Riso pick (the other appearance)
        await MapProofHarness.setAppearance(v, dark: light)
        _ = await pick(.glass, seconds: 0.3)
        let c = await pick(.riso)
        let dc = describe(c, kind: 3)
        row("(3) the first Riso pick draws Riso within 2 frames, no fallback frame, pick frame ≤ 150 ms",
            (dc.first ?? 99) <= 1 && dc.fallbacks == 0 && (c.first?.cpu ?? 999) <= 150, dc.text)
        v.proofEnd()
        // (4) the rest built in the background
        for _ in 0..<50 where P.debugGroundLookTimes().contains(where: { $0.landed == nil }) && P.debugGroundLookFailed == 0 { await sleep(0.1) }
        let times = P.debugGroundLookTimes()
        let landed = times.filter { $0.landed != nil }.count
        let want = light ? 12 : 6   // light: Wash's six + Riso's six (dark); dark: Riso's six (light Riso and Wash never picked)
        row("(4) every variant of the looks picked built in the background (\(want)), none failed",
            landed == want && times.count == want && P.debugGroundLookFailed == 0,
            "landed \(landed) / asked \(times.count) · failed \(P.debugGroundLookFailed)")
        lines.append("INFO variants (key: asked → landed ms after the first ask): " + times.map { t in
            String(format: "%d: %.0f → %@", t.key, (t.begun - (times.map(\.begun).min() ?? t.begun)) * 1000,
                   t.landed.map { String(format: "%.0f", ($0 - (times.map(\.begun).min() ?? t.begun)) * 1000) } ?? "-") }.joined(separator: " · "))
        await MapProofHarness.setAppearance(v, dark: !light)
        return MapNewMapSelfTest.head("MapLookPickSelfTest", lines)
    }
}
#endif
