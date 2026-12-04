#if DEBUG
import UIKit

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
}
#endif
