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
///       more than one in a tick once input stops. 3.6: the shipped budget (last frame GPU + the fill tier's measured cost
///       ≤ `MapMetalView.fillBudgetMs`, 3.5 ms) decides each input tick, at the tier above what the orb shows; controls:
///       some input fills go in below the wanted tier, and a 0.01 ms budget lets none through.
///   (6) memory: after the sweep and an overview pass in "All Good Flow", the pool ≤ the budget (24 MB).
///   (7) a memory warning → the pool holds 0 bytes (control: it held some before).
///   (8) under Today with "Orbs" ≠ Flat: no pool exists (0 made, 0 bytes, Good Flow's pipelines never asked for).
/// 3.3's rows (the reveal, run first, switching "Orbs" itself; launch with `all` or `reveal`):
///   (1) the formula at known D, d: both bands' edges and middles, softness 0 = steps, the want gates (S ÷ 1.15, R × 1.15).
///   (2) linked dials read the model's constants (titles at `MapLensTuning.labelLOD`, the ring `MapAnnulusTuning.radius`);
///       unlinked ones read the dial.
///   (3) "Reveal" at the zoom framing: every orb with reveal > 0 has D ≥ S and d < R, and its value is the function's on
///       the model's D and home distance (one derivation); control: some are revealed. The want gates hold more orbs than
///       the reveal. Control: "All Good Flow" reveals orbs beyond R. The land fade: a still that arrives shows at < 1, is
///       busy ("still") until 1, ~0.2 s later. The titles' ink over the stills (INFO: contrast against the still's mean).
///   (4) the heat fallback forced (Low Power): 0 revealed, 0 wants, 0 fills, the pool kept; control: cleared → revealed
///       again and fills queued.
/// The test removes any `goodflow.map.*` it wrote (the launch argument stays).
@MainActor
enum MapRevealSelfTest {
    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent, hooks.proofHomes.count > 1 else { return "[MapRevealSelfTest] FAIL — no Map" }
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let orbs = GoodFlowMapOrbs.current
        lines.append("INFO renderer \(hooks is MapMetalView ? "new" : "today") · size \(Int(hooks.hookSize.width))×\(Int(hooks.hookSize.height))"
                     + " · orbs \(orbs.label) · orbs in the library \(hooks.proofHomes.count) · budget \(MapOrbStills.budgetBytes >> 20) MB")
        defer {
            let K = GoodFlowMapSettings.K.self
            for k in [K.orbs, K.size, K.sizeLinked, K.ring, K.ringLinked, K.soft, K.sharp, K.regionRing] { UserDefaults.standard.removeObject(forKey: k) }
        }
        guard let v = hooks as? MapMetalView else {
            row("(8) Today with Orbs \(orbs.label): no still pool (0 made, 0 bytes, 0 pipeline asks)",
                orbs != .flat && MapOrbStills.created == 0 && MapOrbStills.liveBytes == 0 && MapOrbStills.warmAsks == 0,
                "made \(MapOrbStills.created) · bytes \(MapOrbStills.liveBytes) · asks \(MapOrbStills.warmAsks) · orbs \(orbs.label)")
            return MapNewMapSelfTest.head("MapRevealSelfTest", lines)
        }
        guard orbs != .flat else { return "[MapRevealSelfTest] FAIL — launch with -goodflow.map.orbs all (or reveal)" }
        let frs = MapProofHarness.framings(v)
        guard let zoom = frs.first(where: { $0.name == "zoom" }), let overview = frs.first(where: { $0.name == "overview" })
        else { return "[MapRevealSelfTest] FAIL — no framings" }

        await revealRows(v, zoom: zoom, row: row, info: { lines.append("INFO " + $0) })
        await tierRestRows(v, zoom: zoom, row: row, info: { lines.append("INFO " + $0) })   // 2d · amend k · k.4h

        // 3.2's rows run in "All Good Flow"
        GoodFlowMapSettings.shared.orbs = .all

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
        v.debugPaceLog = []
        // 3.6 — the shipped budget (`MapMetalView.fillBudgetMs`: last frame GPU + the fill tier's measured cost ≤ 3.5 ms)
        v.debugFillBudgetMs = nil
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
        let pace = v.debugPaceLog
        v.proofGestureEnded(velocity: nil)
        // the input window runs out (0.4 s), then the camera is moved by no input (the overview): the wants fill at rest
        for _ in 0..<60 {
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        // 3.3 — the pool is emptied first, so the overview has demand at rest (with a full tier falling back to a lower one
        // the sweep can leave every 128 px slice held by an orb still on screen: nothing to fill, the control unmeasured)
        v.stills?.purge()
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
        row("(5) pacing: while input lasts no tick encodes more than one still (the shipped budget; control: fills do happen)",
            !duringInput.isEmpty && maxInput <= 1,
            String(format: "fill commits during input %d (stills in them: max %d, total %d) · camera scale %.3f → %.3f", duringInput.count,
                   maxInput, duringInput.reduce(0) { $0 + $1.stills }, Double(s0), Double(s1)))
        // 3.6 — each decision under input: let through iff last frame GPU + the fill tier's cost ≤ the budget; the tier is the
        // next above what the orb shows (a lower tier now), and the decisions saw both answers (control: the budget bites)
        let wrong = pace.filter { ($0.frameMs + $0.costMs <= $0.budget) != ($0.n == 1) }
        let lowerOK = pace.allSatisfy { $0.tier == $0.shown + 1 }
        let demoted = pace.filter { $0.n == 1 && $0.tier < $0.wanted }.count
        let fms = pace.map { $0.frameMs }.sorted()
        row("(5) pacing: under input a still goes iff last frame GPU + its tier's cost ≤ \(MapMetalView.fillBudgetMs) ms, at the tier above what the orb shows",
            !pace.isEmpty && wrong.isEmpty && lowerOK && pace.allSatisfy({ $0.budget == MapMetalView.fillBudgetMs }),
            String(format: "%d decisions, %d let through, %d wrong, tier = shown + 1 in %d · frame GPU p50 %.3f max %.3f · tier costs %@",
                   pace.count, pace.filter { $0.n == 1 }.count, wrong.count, pace.filter { $0.tier == $0.shown + 1 }.count,
                   fms.isEmpty ? 0 : fms[fms.count / 2], fms.last ?? 0,
                   (v.stills?.costMs.map { String(format: "%.3f", $0) }.joined(separator: " / ") ?? "-") as NSString))
        row("(5) control: under input some stills went in below the orb's wanted tier (a lower tier now, the sharper at rest)",
            demoted > 0, "\(demoted) of \(pace.filter { $0.n == 1 }.count) input fills below the wanted tier")
        // control: the same sweep with a budget no frame fits (0.01 ms) lets nothing through while wants exist
        v.stills?.purge()
        v.proofSetCamera(zoom.position, scale: 1.6)
        _ = MapProofHarness.stepToRest(v)
        v.debugPaceLog = []
        v.debugFillLog = []
        v.debugFillBudgetMs = 0.01
        v.proofGestureBegan()
        for _ in 0..<40 {
            v.proofZoom(by: 0.985, at: centre)
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        let tight = v.debugPaceLog, tightFills = v.debugFillLog.filter { $0.input }.reduce(0) { $0 + $1.stills }
        v.proofGestureEnded(velocity: nil)
        for _ in 0..<60 {   // the input window runs out (its rest fills happen; not counted)
            v.debugTick(dt: 1.0 / 120, into: tex)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        v.debugFillBudgetMs = nil
        row("(5) control: a 0.01 ms budget lets no still through while input lasts (the budget decides)",
            !tight.isEmpty && tightFills == 0 && tight.allSatisfy { $0.n == 0 },
            "\(tight.count) decisions with wants, \(tightFills) stills filled")
        v.debugFillLog = log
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
                lines.append(String(format: "INFO fill GPU per still, tier %d px: p50 %.3f · p95 %.3f · max %.3f ms (%d single-tier buffers: its own GPU ÷ its stills)",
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

        // 3.4 — the Map's Good Flow tuner (its capsule and panel, read by the accessibility tree; Copy values round trip)
        await tunerRows(v, zoom: zoom, row: row, info: { lines.append("INFO " + $0) })
        return MapNewMapSelfTest.head("MapRevealSelfTest", lines)
    }
}

extension MapRevealSelfTest {
    /// Accessibility elements of the app's windows (SwiftUI's included): (label, identifier, value, element).
    static func axElements() -> [(label: String, id: String, value: String, el: NSObject)] {
        var out: [(label: String, id: String, value: String, el: NSObject)] = []
        func walk(_ o: NSObject, _ depth: Int) {
            guard depth < 60 else { return }
            let id = (o as? UIAccessibilityIdentification)?.accessibilityIdentifier
                ?? (o.responds(to: Selector(("accessibilityIdentifier"))) ? o.value(forKey: "accessibilityIdentifier") as? String : nil) ?? ""
            if !(o is UIWindow), !(o.accessibilityLabel ?? "").isEmpty || !id.isEmpty {
                out.append((label: o.accessibilityLabel ?? "", id: id, value: o.accessibilityValue ?? "", el: o))
            }
            if let v = o as? UIView { v.subviews.forEach { walk($0, depth + 1) } }
            let n = o.accessibilityElementCount()
            if n != NSNotFound, n > 0 { for i in 0..<n { if let e = o.accessibilityElement(at: i) as? NSObject { walk(e, depth + 1) } } }
            (o.accessibilityElements as? [NSObject])?.forEach { walk($0, depth + 1) }
        }
        for w in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) { walk(w, 0) }
        return out
    }

    /// (T1) the capsule, then every label of the panel as design §3 writes it, found by its `goodflowMap.*` identifier;
    /// (T2) "Copy values" (activated through the accessibility tree, written to a private pasteboard, never the general
    /// one) read back and parsed: its lines, and its launch-argument line round-trips the values after "Reset".
    static func tunerRows(_ v: MapMetalView, zoom: MapProofHarness.Framing, row: (String, Bool, String) -> Void,
                          info: (String) -> Void) async {
        func settle(_ s: Double = 0.8) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let set = GoodFlowMapSettings.shared
        // Tuners put away (T 12-28) — the capsule shows only with "Good Flow tuner (testing)" on: on for these rows.
        let shownBefore = GoodFlowSettings.shared.tunerShown
        GoodFlowSettings.shared.tunerShown = true
        defer { GoodFlowSettings.shared.tunerShown = shownBefore }
        set.orbs = .reveal; set.resetDials(); set.tunerOpen = false
        // at the zoom framing, its stills filled (the readout then has something to count)
        v.proofBegin(); v.proofSetCamera(zoom.position, scale: zoom.scale); _ = MapProofHarness.stepToRest(v); v.debugFillStillsNow(); v.proofEnd()
        await settle(1.2)
        var ax = axElements()
        func el(_ id: String) -> (label: String, id: String, value: String, el: NSObject)? { ax.first { $0.id == id } }
        let cap = el("goodflowMap.tunerButton")
        let capMounted = GoodFlowMapSettings.debugCapsuleShown
        set.tunerOpen = true
        await settle(1.2)
        ax = axElements()
        // The Mac publishes SwiftUI's accessibility tree to an in-process walk; the iPhone Simulator builds it only for an
        // assistive client (VoiceOver, UI tests). There the walk is reported, and the rows read the same code's state.
        let walk = ax.contains { $0.id.hasPrefix("goodflowMap.") }
        info("accessibility walk: \(ax.count) elements, \(ax.filter { $0.id.hasPrefix("goodflowMap.") }.count) goodflowMap.* · capsule mounted \(capMounted) · panel mounted \(GoodFlowMapSettings.debugPanelShown)")
        if walk {
            row("(T1) the capsule \"Good Flow\" on the new Map while Orbs ≠ Flat (panel closed)", cap?.label == "Good Flow" && capMounted,
                "goodflowMap.tunerButton label \(cap.map { "\"\($0.label)\"" } ?? "absent")")
        } else {
            row("(T1, no accessibility tree here) the capsule is mounted while Orbs ≠ Flat (panel closed), then the panel when opened",
                capMounted && GoodFlowMapSettings.debugPanelShown, "capsule \(capMounted) · panel \(GoodFlowMapSettings.debugPanelShown)")
        }
        let want: [(String, String)] = [
            ("goodflowMap.title", "Good Flow on the Map (testing)"), ("goodflowMap.orbs.label", "Orbs"),
            ("goodflowMap.size.label", "Starts at"), ("goodflowMap.size.value", "33 pt"), ("goodflowMap.sizeLinked", "Linked to titles"),
            ("goodflowMap.ring.label", "Ring"), ("goodflowMap.ring.value", "167 pt"), ("goodflowMap.ringLinked", "Linked to the Map's ring"),
            ("goodflowMap.soft.label", "Softness"), ("goodflowMap.soft.value", "1.00"), ("goodflowMap.sharp.label", "Sharpness"),
            ("goodflowMap.sharp.value", "1.50×"), ("goodflowMap.regionRing", "Region ring"), ("goodflowMap.copy", "Copy values"),
            ("goodflowMap.reset", "Reset"),
        ]
        if walk {
            var missing: [String] = []
            for (id, label) in want where el(id)?.label != label { missing.append("\(id): \(el(id).map { "\"\($0.label)\"" } ?? "absent")") }
            let segs = ["Flat", "Reveal"].filter { l in !ax.contains { $0.label == l } }   // k.2 — "All Good Flow" is not offered
            let sliders = ["goodflowMap.size", "goodflowMap.ring", "goodflowMap.soft", "goodflowMap.sharp", "goodflowMap.orbs"].filter { el($0) == nil }
            row("(T1) the panel's labels as design §3 writes them, by goodflowMap.* identifier (\(want.count) + the Orbs segments + 5 controls)",
                missing.isEmpty && segs.isEmpty && sliders.isEmpty,
                missing.isEmpty && segs.isEmpty && sliders.isEmpty ? "all present" :
                    "wrong / absent: \((missing + segs.map { "segment \($0)" } + sliders.map { "control \($0)" }).joined(separator: "; "))")
        } else {
            info("labels: not walked here (no accessibility tree); the panel is the same code the Mac's walk checks")
        }
        // k.2 — "All Good Flow" is not offered: the pickers (Settings' "Orbs" and the tuner's) iterate `pickable` = Flat | Reveal
        let pickLabels = GoodFlowMapOrbs.pickable.map(\.label)
        if walk {
            let flatOK = ax.contains { $0.label == "Flat" }, revealOK = ax.contains { $0.label == "Reveal" }
            let allSeen = ax.contains { $0.label == "All Good Flow" }
            row("(k.2) the tuner's Orbs segments: exactly \"Flat\", \"Reveal\" (control: both present); no \"All Good Flow\"; Settings' control iterates the same list",
                flatOK && revealOK && !allSeen && pickLabels == ["Flat", "Reveal"],
                "Flat \(flatOK) · Reveal \(revealOK) · All Good Flow \(allSeen ? "present" : "absent") · pickable \(pickLabels)")
        } else {
            row("(k.2, no accessibility tree here) the pickers' list = Flat, Reveal", pickLabels == ["Flat", "Reveal"], "pickable \(pickLabels)")
        }
        let nonDebug = GoodFlowMapOrbs.parse("all", from: GoodFlowMapOrbs.pickable)
        row("(k.2) a stored \"all\" in a non-Debug build parses to nil → Flat (non-Debug allCases = pickable); Debug still parses it (the compare path)",
            nonDebug == nil && (GoodFlowMapOrbs.parse("all", from: GoodFlowMapOrbs.pickable) ?? .flat) == .flat
                && GoodFlowMapOrbs(key: "all") == .all && GoodFlowMapOrbs.parse("reveal", from: GoodFlowMapOrbs.pickable) == .reveal,
            "non-Debug \(nonDebug.map { $0.key } ?? "nil") → Flat · Debug \(GoodFlowMapOrbs(key: "all")?.key ?? "nil")")
        let readout = walk ? (el("goodflowMap.readout")?.label ?? "") : v.goodFlowReadout.line
        let shape = readout.range(of: #"^revealed \d+ · stills \d+ · \d+\.\d / \d+ MB · fills \d+\.\d/s$"#, options: .regularExpression) != nil
        row("(T1) the readout line (revealed · stills · MB · fills/s)\(walk ? "" : ", read from the Map")", shape, "\"\(readout)\"")
        // the fallback line appears when the heat guard is forced
        MapHeatGuard.shared.debugSimulate("lowpower")
        v.wakeFromRest("proof")
        await settle(1.4)
        let fb = walk ? axElements().first { $0.id == "goodflowMap.fallback" }?.label : GoodFlowMapSettings.fallbackLine(v.goodFlowReadout.fallback)
        MapHeatGuard.shared.debugSimulate("normal")
        v.wakeFromRest("proof")
        await settle(1.2)
        let fbGone = walk ? axElements().first { $0.id == "goodflowMap.fallback" } == nil : GoodFlowMapSettings.fallbackLine(v.goodFlowReadout.fallback) == nil
        row("(T1) the fallback line under Low Power (\"Plain orbs: Low Power Mode\"), gone when cleared",
            fb == "Plain orbs: Low Power Mode" && fbGone, "\(fb.map { "\"\($0)\"" } ?? "absent") · cleared: \(fbGone ? "gone" : "still there")")

        // (T2) Copy values, read back from a private pasteboard
        let pbName = UIPasteboard.Name("com.airpad.selftest.goodflowmap")
        let pb = UIPasteboard(name: pbName, create: true)
        GoodFlowMapSettings.debugCopyTarget = pb
        defer { GoodFlowMapSettings.debugCopyTarget = nil; UIPasteboard.remove(withName: pbName) }
        pb?.string = ""
        set.sizeLinked = false; set.size = 50; set.soft = 0.3; set.sharp = 0.75; set.regionRing = true
        let before = (set.orbs, set.sizeLinked, set.size, set.ringLinked, set.ring, set.soft, set.sharp, set.regionRing)
        await settle(0.8)
        let activated: Bool
        if walk { activated = axElements().first { $0.id == "goodflowMap.copy" }?.el.accessibilityActivate() ?? false }
        else {   // the button's own action
            GoodFlowMapSettings.copyValues(v, displayScale: Double(v.traitCollection.displayScale), dark: !v.appearanceIsLight)
            activated = true
        }
        await settle(0.6)
        let text = pb?.string ?? ""
        for l in text.split(separator: "\n") { info("copied: " + l) }
        let L = text.split(separator: "\n").map(String.init)
        let args = GoodFlowMapSettings.parseLaunchArguments(L.last ?? "")
        let K = GoodFlowMapSettings.K.self
        let expect: [String: String] = [K.orbs: "reveal", K.sizeLinked: "NO", K.size: "50.0", K.ringLinked: "YES", K.ring: "167.0",
                                        K.soft: "0.30", K.sharp: "0.75", K.regionRing: "YES"]   // k.1: size and ring always
        let linesOK = L.count == 7 && L[0].hasPrefix("Good Flow on the Map · Copy values (") && L[1].hasPrefix("device ")
            && L[2].hasPrefix("map ") && L[3].hasPrefix("orbs Reveal · starts at 50 pt (unlinked) · ring 167 pt (linked to the Map's ring)")
            && L[4].hasPrefix("softness 0.30 · sharpness 0.75× (tier ") && L[4].contains("region ring on") && L[5].hasPrefix("now: revealed ")
        row("(T2) Copy values (\(walk ? "activated through the accessibility tree" : "the button's action")) puts the §3 text on the pasteboard: 7 lines, the dials as set",
            activated && linesOK, "activated \(activated) · \(L.count) lines")
        row("(T2) its last line parses as launch arguments naming every key with the values set", args == expect,
            args == expect ? "\(args.count) keys" : "got \(args.sorted { $0.key < $1.key })")
        // Reset, then the pasted line sets the values again
        let resetOK: Bool
        if walk { resetOK = axElements().first { $0.id == "goodflowMap.reset" }?.el.accessibilityActivate() ?? false }
        else { set.resetDials(); resetOK = true }
        await settle(0.6)
        let afterReset = set.sizeLinked && set.ringLinked && set.soft == 1.00 && set.sharp == 1.50 && set.regionRing   // k.1: T's values
            && MapReveal.dials.startsAt == 33 && MapReveal.dials.ring == 167
        set.apply(launchArguments: args)
        let back = (set.orbs, set.sizeLinked, set.size, set.ringLinked, set.ring, set.soft, set.sharp, set.regionRing)
        let same = back.0 == before.0 && back.1 == before.1 && back.2 == before.2 && back.3 == before.3 && back.4 == before.4
            && back.5 == before.5 && back.6 == before.6 && back.7 == before.7
        row("(T2) Reset puts every dial back to its default (k.1: T's values, linked: 33 / 167 pt, 1.00, 1.50×, ring on); the copied line then round-trips the values", resetOK && afterReset && same,
            "reset \(resetOK) · defaults after reset \(afterReset) · values back \(same)")
        // control: Orbs → Flat hides the capsule (the panel closed)
        set.resetDials(); set.tunerOpen = false; set.orbs = .flat
        await settle(1.0)
        let capFlat = walk ? axElements().contains { $0.id == "goodflowMap.tunerButton" } : GoodFlowMapSettings.debugCapsuleShown
        row("(T1) control: with Orbs Flat (panel closed) there is no capsule", !capFlat, "capsule \(capFlat ? "present" : "absent")")
        set.orbs = .reveal
        await settle(0.4)
    }
}

extension MapRevealSelfTest {
    /// 3.3's rows (1)–(4).
    static func revealRows(_ v: MapMetalView, zoom: MapProofHarness.Framing, row: (String, Bool, String) -> Void,
                           info: (String) -> Void) async {
        let set = GoodFlowMapSettings.shared
        // (1) the formula
        let k = MapReveal.Dials(startsAt: 33, ring: 300, soft: 0.5)
        func A(_ D: Double, _ d: Double, _ k: MapReveal.Dials) -> Double { MapReveal.amount(onScreen: D, homeDistScreen: d, k) }
        let cases: [(String, Double, Double)] = [
            ("D = S (33), d 0 → 0", A(33, 0, k), 0), ("D = S·(1+k) (49.5), d 0 → 1", A(49.5, 0, k), 1),
            ("D = S·(1+k/2) (41.25), d 0 → 0.5", A(41.25, 0, k), 0.5), ("D 20 (under S) → 0", A(20, 0, k), 0),
            ("D 100, d = R/(1+k) (200) → 1", A(100, 200, k), 1), ("D 100, d = R (300) → 0", A(100, 300, k), 0),
            ("D 100, d 250 (the band's middle) → 0.5", A(100, 250, k), 0.5), ("D 100, d 400 (beyond R) → 0", A(100, 400, k), 0),
            ("D 41.25, d 250 → 0.25 (the product)", A(41.25, 250, k), 0.25),
            ("softness 0: D 33.01, d 299.9 → 1", A(33.01, 299.9, MapReveal.Dials(startsAt: 33, ring: 300, soft: 0)), 1),
            ("softness 0: D 33 (= S), d 0 → 1", A(33, 0, MapReveal.Dials(startsAt: 33, ring: 300, soft: 0)), 1),
            ("softness 0: D 32.99, d 0 → 0", A(32.99, 0, MapReveal.Dials(startsAt: 33, ring: 300, soft: 0)), 0),
            ("softness 0: D 100, d 300 → 0", A(100, 300, MapReveal.Dials(startsAt: 33, ring: 300, soft: 0)), 0),
            ("want gates: D 31 (S ÷ 1.15 = 28.7 < 31 < 33), d 0 → > 0 (reveal 0)", A(31, 0, k.widened) > 0 && A(31, 0, k) == 0 ? 1 : 0, 1),
            ("want gates: D 100, d 320 (300 < 320 < 345) → > 0 (reveal 0)", A(100, 320, k.widened) > 0 && A(100, 320, k) == 0 ? 1 : 0, 1),
        ]
        let bad = cases.filter { abs($0.1 - $0.2) > 1e-12 }
        row("(1) the formula at known D, d (\(cases.count) cases: both bands' edges and middles, softness 0, the want gates)", bad.isEmpty,
            bad.isEmpty ? "all exact" : bad.map { "\($0.0): got \($0.1)" }.joined(separator: "; "))

        // (2) k.1 — linked dials scale the stored points by the Map's own bases (title start ÷ 33, ring ÷ 300); unlinked read
        // the points as they are
        let saved = (set.size, set.sizeLinked, set.ring, set.ringLinked, set.soft)
        set.sizeLinked = true; set.ringLinked = true; set.size = 50; set.ring = 420
        let linked = MapReveal.dials
        set.sizeLinked = false; set.ringLinked = false
        let unlinked = MapReveal.dials
        set.size = saved.0; set.sizeLinked = saved.1; set.ring = saved.2; set.ringLinked = saved.3; set.soft = saved.4
        let lod = Double(MapLensTuning.labelLOD), mr = Double(MapAnnulusTuning.radius)
        row("(2) linked: the points × the Map's bases (titles \(GoodFlowMapSettings.num(lod)) ÷ 33, ring \(GoodFlowMapSettings.num(mr)) ÷ 300; dials hold 50 / 420); unlinked: the points",
            abs(linked.startsAt - 50 * lod / 33) < 1e-12 && abs(linked.ring - 420 * mr / 300) < 1e-12
                && unlinked.startsAt == 50 && unlinked.ring == 420,
            String(format: "linked %.3f pt / %.3f pt (bases %.1f / %.1f) · unlinked %.1f / %.1f · softness %.2f",
                   linked.startsAt, linked.ring, lod, mr, unlinked.startsAt, unlinked.ring, linked.soft))

        await defaultsRows(v, zoom: zoom, row: row, info: info)

        // (3) "Reveal" at the zoom framing
        set.orbs = .reveal
        v.proofBegin()
        v.proofSetCamera(zoom.position, scale: zoom.scale)
        _ = MapProofHarness.stepToRest(v)
        v.debugFillStillsNow()
        let dials = MapReveal.dials
        func check() -> (revealed: Int, wrong: [String], beyondR: Int, maxDiff: Double) {
            let lib = v.model.library, o = v.model.orbs, col = v.revealColumn
            let gc = v.growCamera ?? (v.model.camera.position, v.model.camera.scale)
            var n = 0, beyond = 0, maxDiff = 0.0
            var wrong: [String] = []
            for i in 0..<min(lib.count, col.count) where col[i] > 0 {
                n += 1
                let D = o.onScreenDiameter[i] ?? 0
                let h = lib.home[i]
                let d = hypot(Double(h.x) - Double(gc.position.x), Double(h.y) - Double(gc.position.y)) / Double(max(gc.scale, 0.0001))
                if d >= dials.ring { beyond += 1 }
                if !(D >= dials.startsAt && d < dials.ring) && wrong.count < 3 { wrong.append(String(format: "slot %d D %.1f d %.1f", i, D, d)) }
                maxDiff = max(maxDiff, abs(Double(col[i]) - Double(Float(MapReveal.amount(onScreen: D, homeDistScreen: d, dials)))))
            }
            return (n, wrong, beyond, maxDiff)
        }
        let r = check()
        row("(3) Reveal: every orb with reveal > 0 has D ≥ S and d < R, its value = MapReveal.amount on the model (control: some revealed)",
            r.revealed > 0 && r.wrong.isEmpty && r.maxDiff == 0,
            String(format: "revealed %d · outside the gates %@ · max |column − function| %.1e · S %.1f pt, R %.1f pt, softness %.2f",
                   r.revealed, (r.wrong.isEmpty ? "0" : r.wrong.joined(separator: ", ")) as NSString, r.maxDiff,
                   dials.startsAt, dials.ring, dials.soft))
        row("(3) the want gates (S ÷ 1.15, R × 1.15) hold every revealed orb and more", v.wantGateCount > v.revealedCount && v.revealedCount > 0,
            "on screen in the want gates \(v.wantGateCount) · revealed \(v.revealedCount) · stills shown \(v.stillsShownCount)")
        row("(3) after the fills every orb in the want gates shows a still (a full tier falls back to a lower one)",
            v.stillsShownCount == v.wantGateCount && v.wantGateCount > 0,
            "shown \(v.stillsShownCount) of \(v.wantGateCount) · pool slices in use (128 / 256 / 512) "
            + (v.stills.map { st in (0..<3).map { t in "\((0..<st.sliceCounts[t]).filter { st.slice(t, $0).landed }.count)" }.joined(separator: " / ") } ?? "-"))
        // the titles' ink over the stills (the design's risk row: < 4.5 : 1 against the still's mean is reported)
        if let st = v.stills {
            var cs: [Float] = []
            for i in 0..<v.revealColumn.count where v.revealColumn[i] > 0 {
                guard let inst = v.renderer.drawnCPU(slot: i), inst.p5.z > 0 else { continue }
                let sl = st.slice(Int(inst.p5.x), Int(inst.p5.y))
                cs.append(TitleInkRule.contrast(sl.titleInk, sl.ink))
            }
            cs.sort()
            info(String(format: "titles over stills: %d · contrast of the still's ink against its mean under the title: min %.2f · median %.2f · under 4.5 : 1: %d",
                        cs.count, cs.first ?? 0, cs.isEmpty ? 0 : cs[cs.count / 2], cs.filter { $0 < 4.5 }.count))
        }
        // control: "All Good Flow" reveals orbs beyond R
        set.orbs = .all
        for _ in 0..<3 { v.proofStep(dt: 1.0 / 120) }
        let rAll = check()
        row("(3) control: All Good Flow reveals orbs beyond R", rAll.beyondR > 0,
            "revealed \(rAll.revealed), of which beyond R \(rAll.beyondR)")

        // the land fade: a still that arrives shows at < 1, the Map stays busy ("still") until 1, ~0.2 s later
        set.orbs = .reveal
        v.stills?.purge()
        let size = v.bounds.size
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: Int(size.width * 2),
                                                          height: Int(size.height * 2), mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
        if let tex = v.renderer.device.makeTexture(descriptor: td) {
            let dt = 1.0 / 120
            // follow the first orb whose still shows (p5 set: its reveal > 0): landed from 0 to 1, the Map busy meanwhile
            var slot: Int?, t0 = 0.0, z0: Float = -1, busy = true, full: Double?
            var t = 0.0
            for _ in 0..<600 {
                v.debugTick(dt: dt, into: tex); t += dt
                try? await Task.sleep(nanoseconds: 2_000_000)
                if slot == nil {
                    for i in 0..<v.revealColumn.count where v.revealColumn[i] > 0 {
                        if let p = v.renderer.drawnCPU(slot: i)?.p5, p.w > 0 { slot = i; t0 = t; z0 = p.z; break }
                    }
                    if slot != nil { busy = busy && v.stillsFadingCount > 0 }
                } else if let i = slot, let p = v.renderer.drawnCPU(slot: i)?.p5 {
                    if p.z >= 1 { full = t - t0; break }
                    busy = busy && v.stillsFadingCount > 0
                    if t - t0 > 1 { break }
                }
            }
            row("(3) land fade: a still shows first at landed 0 (Flat), the Map busy (\"still\") until it reaches 1, 0.2 s later",
                slot != nil && z0 == 0 && busy && (full.map { abs($0 - MapReveal.landFade) <= 1.5 * dt } ?? false),
                String(format: "slot %d first shown at landed %.3f · busy every frame %@ · landed 1 after %.4f s (bar 0.200 ± %.4f)",
                       slot ?? -1, z0, busy ? "yes" : "no", full ?? -1, 1.5 * dt))
        }

        // (4) the heat fallback forced: 0 revealed, 0 wants, 0 fills, the pool kept
        _ = MapProofHarness.stepToRest(v, min: 4, max: 60)
        let poolBefore = v.stills?.bytes ?? 0
        v.stills.map { st in for id in st.heldIDs { st.drop(id: id) } }   // wants would exist without the fallback
        MapHeatGuard.shared.debugSimulate("lowpower")
        v.debugFillLog = []
        if let tex = v.renderer.device.makeTexture(descriptor: td) {
            for _ in 0..<30 { v.debugTick(dt: 1.0 / 120, into: tex); try? await Task.sleep(nanoseconds: 2_000_000) }
            let fb = v.revealFallback, rev = v.revealColumn.filter { $0 > 0 }.count, wants = v.stillWants.count
            let fills = v.debugFillLog.reduce(0) { $0 + $1.stills }
            let poolAfter = v.stills?.bytes ?? 0
            MapHeatGuard.shared.debugSimulate("normal")
            v.debugFillLog = []
            for _ in 0..<30 { v.debugTick(dt: 1.0 / 120, into: tex); try? await Task.sleep(nanoseconds: 2_000_000) }
            let cRev = v.revealedCount, cFills = v.debugFillLog.reduce(0) { $0 + $1.stills }
            row("(4) fallback forced (Low Power): 0 revealed, 0 wants, 0 fills, the pool kept; control: cleared → revealed and filling",
                fb == .lowPower && rev == 0 && wants == 0 && fills == 0 && poolAfter == poolBefore && poolBefore > 0 && cRev > 0 && cFills > 0,
                "fallback \(fb.map { "\($0)" } ?? "none") · revealed \(rev) · wants \(wants) · fills \(fills) · pool \(poolBefore) → \(poolAfter) bytes"
                + " · cleared: revealed \(cRev), fills \(cFills)")
        }
        v.proofEnd()
    }

    /// 2d · amend k · k.4h (review S1) — the tier cross-fade (k.4g) at rest. One revealed orb near the centre is given its
    /// next lower tier (its wanted still dropped, the lower one filled and settled), then the live link runs with no input: the
    /// wanted tier fills at rest, lands, and cross-fades. Read by polling the drawn instance (p5.x = the tier shown, p7.z = the
    /// old still's weight): after the Map rests the orb draws 100 % of the new tier (p7.z = 0), the rest comes ≤ 0.2 s after
    /// the landing, and no tick runs for 0.4 s after the rest. Control: the fade ran (p7.z > 0 seen). Then, on the harness
    /// clock, an orb whose still stops being shown mid-fade (the camera moved away) leaves no fade behind (nothing to keep
    /// the Map awake).
    static func tierRestRows(_ v: MapMetalView, zoom: MapProofHarness.Framing, row: (String, Bool, String) -> Void,
                             info: (String) -> Void) async {
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let set = GoodFlowMapSettings.shared
        let orbsBefore = set.orbs
        defer { set.orbs = orbsBefore }
        set.orbs = .reveal
        let lib = v.model.library
        let mid = CGPoint(x: v.bounds.width / 2, y: v.bounds.height / 2)
        /// Settle at the zoom framing with every still at its wanted tier; give the revealed orb nearest the centre that shows
        /// tier ≥ 1 its next lower tier instead (landed, its land fade done). Returns (slot, wanted tier).
        func prepare() -> (slot: Int, tier: Int)? {
            v.proofBegin()
            v.proofSetCamera(zoom.position, scale: zoom.scale)
            _ = MapProofHarness.stepToRest(v, min: 4, max: 60)
            v.debugFillStillsNow()
            guard let st = v.stills else { return nil }
            var pick: (slot: Int, tier: Int)?, best = CGFloat.infinity
            for i in 0..<min(lib.count, v.revealColumn.count) where v.revealColumn[i] > 0 {
                guard let o = v.renderer.drawnCPU(slot: i), o.p5.w > 0, o.p5.z >= 1, Int(o.p5.x) >= 1,
                      let p = v.debugOrbViewPoint(lib.ids[i]) else { continue }
                let d = hypot(p.x - mid.x, p.y - mid.y)
                if d < best { best = d; pick = (i, Int(o.p5.x)) }
            }
            guard let pk = pick, let job = v.debugStillJob(slot: pk.slot, tier: pk.tier - 1),
                  let cb = v.renderer.queue.makeCommandBuffer() else { return nil }
            st.drop(id: lib.ids[pk.slot])
            let b = st.encode([job], into: cb, variant: GoodFlowSettings.shared.variant, seq: v.stillsSeq &+ 1)
            cb.commit(); cb.waitUntilCompleted()
            st.land(b, gpuMs: 0)
            st.debugSettleFades()
            v.proofStep(dt: MapProofHarness.dt)   // the frame shows the lower tier
            return pk
        }
        for id in v.model.haloIDs { v.model.clearHalo(id) }   // a fading halo steps a resting Map every 2 s
        guard let pk = prepare() else {
            v.proofEnd()
            row("(k.4h) a sharper tier landing at rest: an orb to swap found", false, "no revealed orb at tier ≥ 256 at the zoom framing")
            return
        }
        let shownLower = v.renderer.drawnCPU(slot: pk.slot).map { Int($0.p5.x) } ?? -1
        v.proofEnd()   // the live link: no input; the wanted tier fills at rest
        let t0 = CACurrentMediaTime()
        var landAt: Double?, restAt: Double?, maxW: Float = 0, wAtRest: Float = -1, tierAtRest = -1, reason = "-"
        while CACurrentMediaTime() - t0 < 3 {
            await sleep(0.002)
            guard let o = v.renderer.drawnCPU(slot: pk.slot) else { continue }
            if landAt == nil, Int(o.p5.x) == pk.tier { landAt = CACurrentMediaTime() }
            maxW = max(maxW, o.p7.z)
            if landAt == nil { reason = v.restReason ?? "-" }
            if landAt != nil, v.restPaused { restAt = CACurrentMediaTime(); wAtRest = o.p7.z; tierAtRest = Int(o.p5.x); break }
        }
        let ticksAtRest = v.ticks
        await sleep(0.4)
        let after = v.ticks - ticksAtRest
        let o = v.renderer.drawnCPU(slot: pk.slot)
        let wAfter = o?.p7.z ?? -1, tierAfter = o.map { Int($0.p5.x) } ?? -1
        let gap = (restAt ?? .infinity) - (landAt ?? 0)
        row("(k.4h) a sharper tier landing at rest: after the rest the orb draws 100 % of the new tier (old weight 0), the rest ≤ 0.2 s after the landing, 0 ticks for 0.4 s after",
            landAt != nil && restAt != nil && wAtRest == 0 && tierAtRest == pk.tier && wAfter == 0 && tierAfter == pk.tier && gap <= 0.2 && after == 0,
            String(format: "slot %d: tier %d → %d · landed %@ · rest %.3f s after the landing · at the rest: tier %d, old weight %.3f · 0.4 s later: tier %d, old weight %.3f, ticks +%d · awake before the landing for \"%@\"",
                   pk.slot, shownLower, pk.tier, landAt == nil ? "never" : "yes", restAt == nil ? -1 : gap, tierAtRest, Double(wAtRest),
                   tierAfter, Double(wAfter), after, reason))
        row("(k.4h) control: the cross-fade ran at the landing (old weight > 0 seen)", maxW > 0,
            String(format: "max old weight seen %.3f%@", Double(maxW), MapOrbStills.debugTierFadeOff ? " (-MapStillTierFade 0: none expected)" : ""))

        // prune: an orb whose still stops being shown mid-fade leaves no fade behind (harness clock)
        guard let pk2 = prepare(), let st = v.stills, let job = v.debugStillJob(slot: pk2.slot, tier: pk2.tier),
              let cb = v.renderer.queue.makeCommandBuffer() else {
            v.proofEnd(); row("(k.4h) prune: an orb to swap found", false, "none"); return
        }
        let b = st.encode([job], into: cb, variant: GoodFlowSettings.shared.variant, seq: v.stillsSeq &+ 1)
        cb.commit(); cb.waitUntilCompleted()
        st.land(b, gpuMs: 0)
        v.proofStep(dt: MapProofHarness.dt)   // the sharper tier shows: its fade starts
        let fading = st.tierFadingCount
        let cam = v.model.camera.position
        v.model.camera.position = CGPoint(x: cam.x + 100_000, y: cam.y)   // nothing of the view's orbs is on screen now
        v.proofStep(dt: MapProofHarness.dt)
        let after1 = st.tierFadingCount
        for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
        let after60 = st.tierFadingCount
        v.model.camera.position = cam
        _ = MapProofHarness.stepToRest(v, min: 4, max: 60)
        v.proofEnd()
        row("(k.4h) prune: an orb that stops showing its still mid-fade leaves no fade (control: a fade was running)",
            fading > 0 && after1 == 0 && after60 == 0,
            "fades running \(fading) → \(after1) on the frame it left the view → \(after60) after 0.5 s")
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

#if DEBUG
extension MapRevealSelfTest {
    /// 2d · amend k · k.1 — T's values as the defaults (design `sweep-2d/amendk-design.md` §2a). The oracles are the numbers
    /// as T's "Copy values" line writes them (33, 167, 1.00, 1.50, ring on), not `GoodFlowMapDefaults`.
    ///   (D1) a fresh store (an empty suite) → the dials 33 / 167 / 1.00 / 1.50× / region ring on, linked; Orbs Flat.
    ///   (D2) T's Copy-values line (unlinked 33 / 167) and the defaults resolve to equal dials (1e-9; exact), and the reveal
    ///        column at the zoom framing is byte-identical between them; control: the ring at 300 changes the column.
    ///   (D3) the resolver with the Map's ring at 400 → R = 222.67 linked, 167 unlinked; the title start at 40 → S = 40 / 33.
    ///   (D4) Reset → (D1); the new Copy-values line (size and ring always) round-trips.
    static func defaultsRows(_ v: MapMetalView, zoom: MapProofHarness.Framing, row: (String, Bool, String) -> Void,
                             info: (String) -> Void) async {
        let K = GoodFlowMapSettings.K.self
        var suites: [String] = []
        defer { for n in suites { UserDefaults.standard.removePersistentDomain(forName: n) } }
        func fresh() -> GoodFlowMapSettings {
            let n = "com.airpad.selftest.k1.\(UUID().uuidString)"
            suites.append(n)
            return GoodFlowMapSettings(defaults: UserDefaults(suiteName: n)!)
        }
        func isT(_ s: GoodFlowMapSettings) -> Bool {
            let k = s.dials
            return s.size == 33 && s.ring == 167 && s.soft == 1.00 && s.sharp == 1.50 && s.regionRing && s.sizeLinked && s.ringLinked
                && k.startsAt == 33 && k.ring == 167 && k.soft == 1.00
        }
        func show(_ s: GoodFlowMapSettings) -> String {
            String(format: "size %@ (%@) · ring %@ (%@) → S %.6f R %.6f · soft %.2f · sharp %.2f× · region ring %@",
                   GoodFlowMapSettings.num(s.size), s.sizeLinked ? "linked" : "unlinked", GoodFlowMapSettings.num(s.ring),
                   s.ringLinked ? "linked" : "unlinked", s.dials.startsAt, s.dials.ring, s.soft, s.sharp, s.regionRing ? "on" : "off")
        }
        // (D1)
        let f = fresh()
        // a suite still reads the argument domain: Orbs is the launch argument's (`-goodflow.map.orbs`), else Flat
        let argOrbs = (UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[K.orbs] as? String).flatMap(GoodFlowMapOrbs.init(key:)) ?? .flat
        row("(D1) a fresh store → 33 / 167 pt, 1.00, 1.50×, region ring on, both linked (Orbs: the launch argument's, else Flat)",
            isT(f) && f.orbs == argOrbs, show(f) + " · orbs \(f.orbs.key) (launch \(argOrbs.key))")
        // (D2)
        let his = "-goodflow.map.orbs reveal -goodflow.map.sizeLinked NO -goodflow.map.size 33.0 -goodflow.map.ringLinked NO -goodflow.map.ring 167.0 -goodflow.map.soft 1.00 -goodflow.map.sharp 1.50 -goodflow.map.regionRing YES"
        let g = fresh()
        g.apply(launchArguments: GoodFlowMapSettings.parseLaunchArguments(his))
        let a = g.dials, b = f.dials
        let dialsEqual = a == b && abs(a.startsAt - b.startsAt) <= 1e-9 && abs(a.ring - b.ring) <= 1e-9 && g.sharp == f.sharp && g.regionRing == f.regionRing
        let set = GoodFlowMapSettings.shared
        let saved = set.launchArguments
        func column() -> [Float] {
            v.proofBegin(); v.proofSetCamera(zoom.position, scale: zoom.scale); _ = MapProofHarness.stepToRest(v); v.proofEnd()
            return v.revealColumn
        }
        set.apply(launchArguments: GoodFlowMapSettings.parseLaunchArguments(his))
        let colHis = column()
        set.resetDials(); set.orbs = .reveal
        let colDef = column()
        set.ringLinked = false; set.ring = 300
        let colCtl = column()
        set.apply(launchArguments: GoodFlowMapSettings.parseLaunchArguments(saved))
        let bytesEqual = colHis.withUnsafeBytes { x in colDef.withUnsafeBytes { y in x.elementsEqual(y) } }
        let revealed = colDef.filter { $0 > 0 }.count, ctlDiff = zip(colDef, colCtl).filter { $0 != $1 }.count
        info(String(format: "(D2) this view %.0f × %.0f pt (T's window: 1154 × 955 pt; the dials do not depend on the window: both bases are constants) · camera scale %.3f",
                    Double(v.bounds.width), Double(v.bounds.height), Double(v.model.camera.scale)))
        row("(D2) T's Copy-values line (unlinked 33 / 167) = the defaults (linked): equal dials, and the reveal column at the zoom framing byte-identical",
            dialsEqual && bytesEqual && colDef.count == v.model.library.count && revealed > 0,
            "his: \(show(g)) · defaults: \(show(f)) · column \(colDef.count) orbs, \(revealed) revealed, bytes \(bytesEqual ? "identical" : "differ")")
        row("(D2) control: the ring at 300 pt (unlinked) changes the column", ctlDiff > 0, "\(ctlDiff) of \(colCtl.count) orbs differ")
        // (D3)
        let r4 = MapReveal.resolve(size: 33, sizeLinked: true, ring: 167, ringLinked: true, titleStart: 40, mapRing: 400)
        let u4 = MapReveal.resolve(size: 33, sizeLinked: false, ring: 167, ringLinked: false, titleStart: 40, mapRing: 400)
        row("(D3) the resolver: Map ring 400 → R 222.67 linked / 167 unlinked; title start 40 → S 40 linked / 33 unlinked",
            abs(r4.R - 222.666_666_666_666_7) < 1e-9 && u4.R == 167 && abs(r4.S - 40) < 1e-12 && u4.S == 33,
            String(format: "linked S %.4f R %.4f · unlinked S %.4f R %.4f", r4.S, r4.R, u4.S, u4.R))
        // (D4)
        let h = fresh()
        h.sizeLinked = false; h.size = 50; h.ringLinked = false; h.ring = 420; h.soft = 0.2; h.sharp = 0.5; h.regionRing = false
        h.resetDials()
        let resetOK = isT(h)
        let line = f.launchArguments
        let j = fresh()
        j.sizeLinked = false; j.size = 70; j.ring = 500; j.soft = 0.1; j.sharp = 0.3; j.regionRing = false
        j.apply(launchArguments: GoodFlowMapSettings.parseLaunchArguments(line))
        let trip = isT(j) && line.contains("-\(K.size) 33.0") && line.contains("-\(K.ring) 167.0")
        row("(D4) Reset → (D1); the defaults' Copy-values line (size and ring always) round-trips", resetOK && trip,
            "after reset: \(show(h)) · line \"\(line)\" · back: \(trip)")
        // (D5) t.1 (review L9) — the runner's guard on a throwaway store: T's values planted, then what the tests do (every
        // goodflow.map.* key removed, Reset, Orbs written, a key added), then the guard's restore → the planted values exactly,
        // the added key gone, a key that is not a look key left as the test set it. Control: before the restore they differ.
        let n5 = "com.airpad.selftest.t1.\(UUID().uuidString)"
        suites.append(n5)
        if let d = UserDefaults(suiteName: n5) {
            let planted: [String: Any] = [K.orbs: "reveal", K.size: 33.0, K.sizeLinked: false, K.ring: 167.0, K.ringLinked: false,
                                          K.soft: 1.0, K.sharp: 1.5, K.regionRing: true, "mapLook.v1": "flat", "MapRenderer": "today"]
            for (k, v) in planted { d.set(v, forKey: k) }
            d.set(7, forKey: "selftest.other")
            func look() -> [String: Any] { (d.persistentDomain(forName: n5) ?? [:]).filter { MapLookKeysSnapshot.isLookKey($0.key) } }
            func same(_ a: [String: Any], _ b: [String: Any]) -> Bool { a.count == b.count && a.allSatisfy { k, v in b[k].map { ($0 as AnyObject).isEqual(v) } ?? false } }
            let snap = MapLookKeysSnapshot(defaults: d, domain: n5)
            for k in [K.orbs, K.size, K.sizeLinked, K.ring, K.ringLinked, K.soft, K.sharp, K.regionRing] { d.removeObject(forKey: k) }
            let s = GoodFlowMapSettings(defaults: d)
            s.resetDials(); s.orbs = .all
            d.set("x", forKey: "goodflow.map.added"); d.set(8, forKey: "selftest.other"); d.set("new", forKey: "MapRenderer")
            let erased = !same(look(), planted)
            let back = snap.restore()
            let restored = same(look(), planted), other = d.integer(forKey: "selftest.other") == 8
            row("(D5) the self-tests' look-keys guard: a test that erases and rewrites the Map's keys leaves T's stored values exactly as found (control: they differed before the restore)",
                erased && restored && other && d.object(forKey: "goodflow.map.added") == nil,
                "planted \(planted.count) · differed before the restore \(erased) · put back / removed \(back.count) · equal after \(restored) · other key left \(other)")
        }
    }
}
#endif

#if DEBUG
/// 2d · tests · t.1 (review L9) — the user's stored look values, as the app's own preferences hold them (the launch-argument
/// domain left out): every `goodflow.*` (Good Flow and the Map's Reveal dials), `mapLook.*`, `map.ground.*` and `MapRenderer`.
/// Taken before each Map self-test and put back after it (ContentView's runner), so a test that erases or rewrites them (the
/// tests' own `defer`s remove every `goodflow.map.*` key; `resetDials`, "Orbs" writes) leaves the container as it found it,
/// in whatever container it runs.
struct MapLookKeysSnapshot {
    static let prefixes = ["goodflow.", "hero.", "mapLook.", "map.ground."]
    static let names: Set<String> = ["MapRenderer"]
    static func isLookKey(_ k: String) -> Bool { names.contains(k) || prefixes.contains { k.hasPrefix($0) } }
    let defaults: UserDefaults
    let domain: String
    let saved: [String: Any]
    init(defaults: UserDefaults = .standard, domain: String = Bundle.main.bundleIdentifier ?? "") {
        self.defaults = defaults; self.domain = domain
        saved = (defaults.persistentDomain(forName: domain) ?? [:]).filter { Self.isLookKey($0.key) }
    }
    /// Every saved key back as it was, every look key the test added removed; flushed. Returns the keys put back or removed.
    @discardableResult
    func restore() -> [String] {
        let now = (defaults.persistentDomain(forName: domain) ?? [:]).filter { Self.isLookKey($0.key) }
        var changed: [String] = []
        for (k, v) in saved where !(now[k].map { ($0 as AnyObject).isEqual(v) } ?? false) { defaults.set(v, forKey: k); changed.append(k) }
        for k in now.keys where saved[k] == nil { defaults.removeObject(forKey: k); changed.append(k) }
        if !changed.isEmpty { defaults.synchronize() }
        return changed.sorted()
    }
}

extension MapMetalView {
    /// 2d · amend k · k.4 — `-MapStillGrain 0` (and the alias sweep): the stills' screen grain off (`F.stills.y = 0`).
    static var debugStillGrainOff = UserDefaults.standard.string(forKey: "MapStillGrain") == "0"
    /// k.4 — the sweep's "as shipped" pass: `proofRender` draws what the paced ticks left (no unpaced fill first).
    static var debugSkipProofFill = false
    /// k.4 — the sweep's renders: every orb that has a still (the wants at T's values: the reveal's widened gates) draws it in
    /// full, at the tier the Map chose for it (no fill changes; the uploaded copy only), so every size in the gates is read.
    static var debugFullRevealRender = false
}

/// 2d · amend k · k.4 — `-MapAliasSweep` (with `-OpenMap -UITestLibraryFresh -MapRenderer new -MapHeatSim normal`; Mac at
/// `-MacWindowSize 1386x955 -MacLibrarian closed` = T's 1154 × 955 pt Map view, scale 2; design `sweep-2d/amendk-design.md`
/// §2d). New + "Reveal" at T's values (`resetDials`), the stills' grain off, titles and pills out (`debugBare`). Camera scale
/// 0.25 → 2.0 in × 1.04 steps (54; `-MapAliasSweepZooms a,b,c` for a short list), centred on the zoom framing, at Sharpness
/// 1.0 (the positive control: what T saw) and 1.5 (his value). Two passes per sharpness:
///   "rest": each step placed, the pool emptied and every wanted still filled (`debugFillStillsNow`: the wanted tier, or the sharpest lower
///           tier with room when a tier is full), then rendered offscreen;
///   "ship": a slow zoom IN under input (12 paced ticks per step, as shipped: one fill a tick within the budget, the lower
///           tier first), rendered as the ticks left it.
///   "tick" (k.4g, opt-in: `-MapAliasSweepPasses rest,ship,tick`): the ship pass rendered after every tick, the tracked orbs'
///           frame-to-frame Δ (the tier pop itself, C3); written to ticks-<sharp>.jsonl, summarised in INFO lines.
/// Every orb with a still (the wants at T's values) is drawn with it in full (`debugFullRevealRender`, its tier as the Map
/// chose it). Per step, measured: the 3 largest orbs with a landed still and 5 spread over the rest (their drawn crop and the TRUTH: the
/// shown tier's still drawn by `GoodFlowStillRenderer` at ≥ 4 × the drawn pixels where it fits (≤ 2048 px across; the
/// factor is logged), the same uniforms scaled (res, org, pt), box-filtered 4 × 4 per screen pixel, under the same alpha
/// band over the render with that orb hidden), plus 2 Flat orbs (drawn crop only: the non-Good-Flow control). Per orb:
/// D, wanted / shown tier, texel : px ratio, the mip LOD, fallback. Written to Caches/MapAliasSweep/ (records.jsonl + PNG
/// crops); `scripts/map/alias_sweep.py` computes E_pic / E_edge / E_hf, Δ_k, the flags and the sheet.
@MainActor
enum MapAliasSweep {
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        guard let v = MapHost.debugCurrent as? MapMetalView, !v.model.library.isEmpty else { return "[MapAliasSweep] FAIL — no New Map" }
        let m = v.model, dark = !v.appearanceIsLight
        let set = GoodFlowMapSettings.shared
        let grain0 = MapMetalView.debugStillGrainOff
        defer {
            MapMetalRenderer.debugBare = false; MapMetalView.debugStillGrainOff = grain0; MapMetalView.debugSkipProofFill = false
            MapMetalView.debugFullRevealRender = false
            set.orbs = .flat
            let K = GoodFlowMapSettings.K.self   // the test wrote these: the isolated container is left as found
            for k in [K.orbs, K.size, K.sizeLinked, K.ring, K.ringLinked, K.soft, K.sharp, K.regionRing] { UserDefaults.standard.removeObject(forKey: k) }
        }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MapAliasSweep", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let frs = MapProofHarness.framings(v)
        guard let zoom = frs.first(where: { $0.name == "zoom" }) else { return "[MapAliasSweep] FAIL — no framing" }
        let clear = MapProofHarness.groundRGB(dark: dark)
        var scales: [CGFloat] = (0..<54).map { 0.25 * pow(1.04, CGFloat($0)) }
        if let s = UserDefaults.standard.string(forKey: "MapAliasSweepZooms") {
            let l = s.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            if !l.isEmpty { scales = l }
        }
        let sharps: [Double] = (UserDefaults.standard.string(forKey: "MapAliasSweepSharps") ?? "1.0,1.5").split(separator: ",").compactMap { Double($0) }
        let passes = (UserDefaults.standard.string(forKey: "MapAliasSweepPasses") ?? "rest,ship").split(separator: ",").map(String.init)
        set.resetDials()   // T's values (k.1)
        // `-MapAliasSweepAll YES`: every orb on screen shows its still (Debug's "all": the same tiers and sampling, more sizes
        // per step; the 512 tier's slices overflow sooner, so its fallbacks are logged and read apart)
        let allOrbs = UserDefaults.standard.bool(forKey: "MapAliasSweepAll")
        set.orbs = allOrbs ? .all : .reveal
        MapMetalRenderer.debugBare = true
        MapMetalView.debugStillGrainOff = true
        MapMetalView.debugFullRevealRender = true
        let ds = 2.0   // the render's px per pt (T's display)
        let cover = MapOrbStills.cover
        let variant = GoodFlowSettings.shared.variant
        let truthR = GoodFlowStillRenderer()
        info("library \(m.library.count) · \(dark ? "dark" : "light") · view \(Int(v.bounds.width))×\(Int(v.bounds.height)) pt · render scale \(ds) · zoom framing scale \(zoom.scale) · steps \(scales.count) (\(String(format: "%.3f", Double(scales.first ?? 0))) → \(String(format: "%.3f", Double(scales.last ?? 0)))) · sharpness \(sharps) · passes \(passes) · orbs \(allOrbs ? "all (Debug)" : "reveal") · dials S \(set.dials.startsAt) R \(set.dials.ring) soft \(set.soft) · region ring \(set.regionRing) · variant \(variant.rawValue)")

        struct Img { let p: UnsafePointer<UInt8>; let w: Int; let h: Int; let bpr: Int; let data: CFData
            func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
                let xx = min(max(x, 0), w - 1), yy = min(max(y, 0), h - 1), o = yy * bpr + xx * 4
                return SIMD3(Float(p[o + 2]), Float(p[o + 1]), Float(p[o]))
            }
        }
        func img(_ i: CGImage?) -> Img? {
            guard let i, let d = i.dataProvider?.data, let p = CFDataGetBytePtr(d) else { return nil }
            return Img(p: p, w: i.width, h: i.height, bpr: i.bytesPerRow, data: d)
        }
        func savePNG(_ rgb: [UInt8], _ w: Int, _ h: Int, _ name: String) {
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) { rgba[i * 4] = rgb[i * 3]; rgba[i * 4 + 1] = rgb[i * 3 + 1]; rgba[i * 4 + 2] = rgb[i * 3 + 2] }
            guard let prov = CGDataProvider(data: Data(rgba) as CFData),
                  let im = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let dst = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, im, nil); CGImageDestinationFinalize(dst)
        }
        func ss(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        /// The orbs to measure in the frame just rendered: (slot, kind) — "gf" = fully revealed and landed (largest 3 + a mid),
        /// "flat" = no still (2 nearest the centre, D ≥ 20 pt).
        func pick() -> [(slot: Int, kind: String)] {
            let r = v.renderer
            var gf: [(Int, CGFloat)] = [], flat: [(Int, CGFloat)] = []
            let c = CGPoint(x: v.bounds.width / 2, y: v.bounds.height / 2)
            for i in 0..<m.library.count {
                guard let d = m.drawnDisc(slot: i), m.orbs.alpha[i] >= 0.999, let k = r.instance(ofSlot: i) else { continue }
                let e = d.radius * CGFloat(cover) + 2
                guard d.centre.x - e > 0, d.centre.x + e < v.bounds.width, d.centre.y - e > 0, d.centre.y + e < v.bounds.height else { continue }
                let p5 = r.instances[k].p5
                if p5 != .zero && p5.z >= 0.999 { gf.append((i, d.radius)) }   // a landed still (drawn in full: `debugFullRevealRender`)
                else if p5 == .zero, d.radius >= 10 { flat.append((i, hypot(d.centre.x - c.x, d.centre.y - c.y))) }
            }
            gf.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            var out = gf.prefix(3).map { ($0.0, "gf") }
            if gf.count > 3 {   // + a mid-size one; with "all", 5 spread over the rest (the small tiers' switches)
                let rest = Array(gf.dropFirst(3)), n = min(5, rest.count)
                var seen = Set<Int>()
                for j in 0..<n { let q = n == 1 ? rest.count / 2 : j * (rest.count - 1) / max(n - 1, 1); if seen.insert(q).inserted { out.append((rest[q].0, "gf")) } }
            }
            flat.sort { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
            out += flat.prefix(2).map { ($0.0, "flat") }
            return out
        }
        var nRec = 0, nTruth = 0
        var recs = ""
        var fallbacks: [String: Int] = [:]
        var truthCheck: String?
        /// Measure and write the frame just rendered (`im`) at step k.
        func measure(_ im: Img, pass: String, sharp: Double, k: Int) {
            let r = v.renderer
            for (i, kind) in pick() {
                guard let disc = m.drawnDisc(slot: i), let inst = r.instance(ofSlot: i) else { continue }
                let p5 = r.instances[inst].p5
                let Dpt = Double(disc.radius) * 2, Dpx = Dpt * ds
                let Dmodel = (i < m.orbs.onScreenDiameter.count ? m.orbs.onScreenDiameter[i] : nil) ?? Dpt
                let wanted = MapOrbStills.tier(forPx: Dmodel * ds * sharp * cover)
                let shown = kind == "gf" ? Int(p5.x + 0.5) : -1
                let cx = Double(disc.centre.x) * ds, cy = Double(disc.centre.y) * ds
                let half = 0.65 * Dpx
                let x0 = Int((cx - half).rounded(.down)), y0 = Int((cy - half).rounded(.down))
                let x1 = Int((cx + half).rounded(.up)), y1 = Int((cy + half).rounded(.up))
                let w = x1 - x0, h = y1 - y0
                guard w > 4, h > 4 else { continue }
                var drawn = [UInt8](repeating: 0, count: w * h * 3)
                for y in 0..<h { for x in 0..<w {
                    let c = im.rgb(x0 + x, y0 + y), o = (y * w + x) * 3
                    drawn[o] = UInt8(c.x); drawn[o + 1] = UInt8(c.y); drawn[o + 2] = UInt8(c.z)
                } }
                let base = String(format: "%.2f-%@-%02d-%d-%@", sharp, pass, k, i, kind)
                savePNG(drawn, w, h, base + "-drawn.png")
                var ratio = 0.0, factor = 0, truthOK = false
                if kind == "gf", shown >= 0, let job = v.debugStillJob(slot: i, tier: shown) {
                    let T = MapOrbStills.tierPx[shown]
                    ratio = Double(T) / (cover * Dpx)
                    // the truth: the shown tier's uniforms at T' = 128·n px across the slice (≥ 4 × the drawn pixels, ≤ 2048)
                    let n = min(16, max(1, Int((4 * cover * Dpx / 128).rounded(.up))))
                    let Tt = 128 * n, St = MapOrbStills.slotPx(Tt), f = Double(St) / Double(MapOrbStills.slotPx(T))
                    factor = Tt
                    var u = job.u
                    u.res = SIMD2(Float(St), Float(St)); u.org = SIMD2(0, 0); u.pt = Float(Double(u.pt) * f)
                    // the background: the same frame with this orb (and its title) hidden
                    let bg = img(v.proofRender(scale: CGFloat(ds), clear: clear, hidingOrbOf: m.library.ids[i]))
                    if let tr = truthR.render(u, variant: variant), let bg {
                        let o = (St - Tt) / 2
                        func tex(_ px: Double, _ py: Double) -> SIMD3<Float> {   // bilinear in the slice (texel centres at +0.5)
                            let fx = min(max(px - 0.5, 0), Double(Tt - 1)), fy = min(max(py - 0.5, 0), Double(Tt - 1))
                            let ix = min(Int(fx), Tt - 2), iy = min(Int(fy), Tt - 2), ax = Float(fx - Double(ix)), ay = Float(fy - Double(iy))
                            func at(_ x: Int, _ y: Int) -> SIMD3<Float> { let q = ((y + o) * St + (x + o)) * 4; return SIMD3(Float(tr.rgba[q]), Float(tr.rgba[q + 1]), Float(tr.rgba[q + 2])) }
                            let a = at(ix, iy) * (1 - ax) + at(ix + 1, iy) * ax, b = at(ix, iy + 1) * (1 - ax) + at(ix + 1, iy + 1) * ax
                            return a * (1 - ay) + b * ay
                        }
                        let kD = cover * Dpx
                        var truth = [UInt8](repeating: 0, count: w * h * 3)
                        for y in 0..<h { for x in 0..<w {
                            var acc = SIMD3<Float>(repeating: 0)
                            let b = bg.rgb(x0 + x, y0 + y)
                            for sy in 0..<4 { for sx in 0..<4 {
                                let px = Double(x0 + x) + (Double(sx) + 0.5) / 4, py = Double(y0 + y) + (Double(sy) + 0.5) / 4
                                let rx = (px - cx) / Dpx, ry = (py - cy) / Dpx
                                let a = Float(1 - ss(0.52, 0.62, (rx * rx + ry * ry).squareRoot()))
                                let c = tex((rx * Dpx / kD + 0.5) * Double(Tt), (ry * Dpx / kD + 0.5) * Double(Tt))
                                acc += c * a + b * (1 - a)
                            } }
                            acc /= 16
                            let q = (y * w + x) * 3
                            truth[q] = UInt8(min(max(acc.x.rounded(), 0), 255)); truth[q + 1] = UInt8(min(max(acc.y.rounded(), 0), 255)); truth[q + 2] = UInt8(min(max(acc.z.rounded(), 0), 255))
                        } }
                        savePNG(truth, w, h, base + "-truth.png")
                        truthOK = true; nTruth += 1
                        // once: the truth's resolution independence (the tier's own still vs the 2 × render box-filtered 2 × 2)
                        if truthCheck == nil {
                            var u1 = job.u; u1.org = SIMD2(0, 0)
                            var u2 = job.u; let S1 = MapOrbStills.slotPx(T), S2 = MapOrbStills.slotPx(2 * T)
                            u2.res = SIMD2(Float(S2), Float(S2)); u2.org = SIMD2(0, 0); u2.pt = Float(Double(u2.pt) * Double(S2) / Double(S1))
                            if let a = truthR.render(u1, variant: variant), let b = truthR.render(u2, variant: variant) {
                                var sum = 0.0, mx = 0, n = 0
                                for y in 0..<S1 { for x in 0..<S1 { for c in 0..<3 {
                                    var s = 0
                                    for dy in 0..<2 { for dx in 0..<2 { s += Int(b.rgba[((2 * y + dy) * S2 + 2 * x + dx) * 4 + c]) } }
                                    let d = abs(Int(a.rgba[(y * S1 + x) * 4 + c]) - (s + 2) / 4)
                                    sum += Double(d); mx = max(mx, d); n += 1
                                } } }
                                truthCheck = String(format: "the truth's scale check (tier %d px vs its 2 × render box-filtered): mean |Δ| %.2f, max %d (8-bit levels)", T, sum / Double(max(n, 1)), mx)
                            }
                        }
                    }
                }
                if kind == "gf", shown < wanted { fallbacks["\(pass) \(String(format: "%.1f", sharp))", default: 0] += 1 }
                let lod = ratio > 0 ? log2(ratio) : 0
                // the other orbs that reach into the crop (their drawn extent, 0.62 D): their pixels are left out of the read
                var nb: [String] = []
                for j in 0..<m.library.count where j != i {
                    guard let e = m.drawnDisc(slot: j), m.orbs.alpha[j] > 0 else { continue }
                    let ex = Double(e.centre.x) * ds, ey = Double(e.centre.y) * ds, er = Double(e.radius) * ds * 1.24 + 2
                    if ex + er > Double(x0), ex - er < Double(x1), ey + er > Double(y0), ey - er < Double(y1) { nb.append(String(format: "[%.2f,%.2f,%.2f]", ex, ey, er)) }
                }
                recs += String(format: "{\"pass\":\"%@\",\"sharp\":%.2f,\"k\":%d,\"cam\":%.5f,\"slot\":%d,\"id\":\"%@\",\"kind\":\"%@\",\"D\":%.3f,\"Dmodel\":%.3f,\"cx\":%.3f,\"cy\":%.3f,\"x0\":%d,\"y0\":%d,\"w\":%d,\"h\":%d,\"wanted\":%d,\"shown\":%d,\"slice\":%d,\"ratio\":%.4f,\"lod\":%.4f,\"fallback\":%@,\"landed\":%.3f,\"reveal\":%.3f,\"truthPx\":%d,\"truth\":%@,\"file\":\"%@\",\"nb\":[%@]}\n",
                               pass, sharp, k, Double(m.camera.scale), i, m.library.ids[i], kind, Dpt, Dmodel, cx, cy, x0, y0, w, h, wanted, shown,
                               Int(p5.y + 0.5), ratio, lod, (kind == "gf" && shown < wanted) ? "true" : "false", Double(p5.z), Double(p5.w), factor,
                               truthOK ? "true" : "false", base, nb.joined(separator: ","))
                nRec += 1
            }
        }

        let size = v.bounds.size
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: Int(size.width * 2), height: Int(size.height * 2), mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
        guard let tex = v.renderer.device.makeTexture(descriptor: td) else { return "[MapAliasSweep] FAIL — no texture" }
        var slicesLine: [String] = []
        var ticksRun = 0
        for sharp in sharps {
            set.sharp = sharp
            if passes.contains("rest") {
                v.stills?.purge()
                for (k, s) in scales.enumerated() {
                    v.stills?.purge()   // each step from an empty pool: every orb at its wanted tier (or a full tier's fallback), never one kept from the last step
                    v.proofBegin(); v.proofSetCamera(zoom.position, scale: s); _ = MapProofHarness.stepToRest(v); v.proofEnd()
                    MapMetalView.debugSkipProofFill = false
                    guard let im = img(v.proofRender(scale: CGFloat(ds), clear: clear)) else { continue }
                    measure(im, pass: "rest", sharp: sharp, k: k)
                    if let st = v.stills, k % 9 == 0 || k == scales.count - 1 {
                        let used = (0..<3).map { t in st.slices[t].filter { $0.id != nil }.count }
                        slicesLine.append(String(format: "%.1f× k%d cam %.3f: slices held %@ of %@", sharp, k, Double(s),
                                                 used.map(String.init).joined(separator: "/"), st.sliceCounts.map(String.init).joined(separator: "/")))
                    }
                }
            }
            if passes.contains("ship"), scales.count > 1 {
                // a slow zoom IN under input from the far end, as shipped (paced fills, the lower tier first), 12 ticks a step
                v.stills?.purge()
                let rev = Array(scales.enumerated().reversed())
                v.proofBegin(); v.proofSetCamera(zoom.position, scale: rev[0].element); _ = MapProofHarness.stepToRest(v)
                v.debugFillBudgetMs = nil
                v.proofGestureBegan()
                var cur = rev[0].element
                for (k, s) in rev {
                    let f = pow(s / cur, 1.0 / 12)
                    for _ in 0..<12 {
                        if k != rev[0].offset { v.proofZoom(by: f, at: centre) }
                        v.debugTick(dt: 1.0 / 120, into: tex)
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                    cur = s
                    MapMetalView.debugSkipProofFill = true
                    if let im = img(v.proofRender(scale: CGFloat(ds), clear: clear)) { measure(im, pass: "ship", sharp: sharp, k: k) }
                    MapMetalView.debugSkipProofFill = false
                }
                v.proofGestureEnded(velocity: nil)
                v.proofEnd()
            }
            if passes.contains("tick"), scales.count > 1 {
                // k.4g — the pop itself: the ship pass's slow zoom IN, rendered after EVERY tick; per tracked orb (the 3 largest
                // with a landed still, held while they stay so) the mean |Δ| of its canonical disc (64 × 64 inside 0.45 D) against
                // the tick before. A tick whose shown still changed (tier or slice) is a swap; flagged = Δ > 2 × the median of its
                // 4 neighbouring ticks and > 0.5 levels (the sweep's Δ_k rule, per tick). Control: `-MapStillTierFade 0`.
                v.stills?.purge()
                let rev = Array(scales.enumerated().reversed())
                v.proofBegin(); v.proofSetCamera(zoom.position, scale: rev[0].element); _ = MapProofHarness.stepToRest(v)
                v.debugFillBudgetMs = nil
                v.proofGestureBegan()
                var cur = rev[0].element
                struct Tk { var canon: [Float]; var tier: Int; var slice: Int }
                var prevTk: [Int: Tk] = [:]
                var series: [Int: [(t: Int, d: Float, swap: Bool, xw: Float, D: Double, from: String)]] = [:]
                var t = 0
                var tickLog = ""
                for (k, s) in rev {
                    let f = pow(s / cur, 1.0 / 12)
                    for _ in 0..<12 {
                        if k != rev[0].offset { v.proofZoom(by: f, at: centre) }
                        v.debugTick(dt: 1.0 / 120, into: tex)
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        t += 1
                        MapMetalView.debugSkipProofFill = true
                        guard let im = img(v.proofRender(scale: CGFloat(ds), clear: clear)) else { MapMetalView.debugSkipProofFill = false; continue }
                        MapMetalView.debugSkipProofFill = false
                        let r = v.renderer
                        var now: [Int: Tk] = [:]
                        for (i, kind) in pick() where kind == "gf" {
                            guard let disc = m.drawnDisc(slot: i), let inst = r.instance(ofSlot: i) else { continue }
                            let o = r.instances[inst]
                            let Dpx = Double(disc.radius) * 2 * ds, cx = Double(disc.centre.x) * ds, cy = Double(disc.centre.y) * ds
                            var canon = [Float](repeating: 0, count: 64 * 64 * 3)
                            for y in 0..<64 { for x in 0..<64 {
                                let ux = (Double(x) + 0.5) / 64 * 2 - 1, uy = (Double(y) + 0.5) / 64 * 2 - 1
                                guard ux * ux + uy * uy <= 1 else { continue }
                                let px = cx + ux * 0.45 * Dpx - 0.5, py = cy + uy * 0.45 * Dpx - 0.5
                                let ix = Int(px.rounded(.down)), iy = Int(py.rounded(.down)), ax = Float(px - Double(ix)), ay = Float(py - Double(iy))
                                let a = im.rgb(ix, iy) * (1 - ax) + im.rgb(ix + 1, iy) * ax, b = im.rgb(ix, iy + 1) * (1 - ax) + im.rgb(ix + 1, iy + 1) * ax
                                let c = a * (1 - ay) + b * ay, q = (y * 64 + x) * 3
                                canon[q] = c.x; canon[q + 1] = c.y; canon[q + 2] = c.z
                            } }
                            let tk = Tk(canon: canon, tier: Int(o.p5.x + 0.5), slice: Int(o.p5.y + 0.5))
                            if let p = prevTk[i] {
                                var sum: Float = 0, n = 0
                                for q in stride(from: 0, to: canon.count, by: 3) where canon[q] + canon[q + 1] + canon[q + 2] > 0 || p.canon[q] + p.canon[q + 1] + p.canon[q + 2] > 0 {
                                    sum += abs(canon[q] - p.canon[q]) + abs(canon[q + 1] - p.canon[q + 1]) + abs(canon[q + 2] - p.canon[q + 2]); n += 3
                                }
                                let d = sum / Float(max(n, 1))
                                let swap = p.tier != tk.tier || p.slice != tk.slice
                                series[i, default: []].append((t, d, swap, o.p7.z, Double(disc.radius) * 2, "\(p.tier)>\(tk.tier)"))
                                tickLog += String(format: "{\"sharp\":%.2f,\"t\":%d,\"k\":%d,\"slot\":%d,\"D\":%.3f,\"tier\":%d,\"slice\":%d,\"swap\":%@,\"xw\":%.3f,\"d\":%.4f}\n",
                                                  sharp, t, k, i, Double(disc.radius) * 2, tk.tier, tk.slice, swap ? "true" : "false", Double(o.p7.z), Double(d))
                            }
                            now[i] = tk
                        }
                        prevTk = now
                    }
                    cur = s
                }
                v.proofGestureEnded(velocity: nil)
                v.proofEnd()
                ticksRun += t
                try? tickLog.write(to: dir.appendingPathComponent(String(format: "ticks-%.2f.jsonl", sharp)), atomically: true, encoding: .utf8)
                // per orb series (consecutive ticks only): the swap ticks' Δ, the next 15 ticks' max (the fade), the rest
                var swapD: [Float] = [], afterMax: [Float] = [], other: [Float] = [], flagged: [String] = [], flagSwap = 0, flagOther = 0
                for (slot, ser) in series.sorted(by: { $0.key < $1.key }) {
                    for (j, e) in ser.enumerated() {
                        let nb = (max(0, j - 2)...min(ser.count - 1, j + 2)).filter { $0 != j }.map { ser[$0].d }.sorted()
                        let med = nb.isEmpty ? 0 : nb[nb.count / 2]
                        let flag = e.d > 2 * med && e.d > 0.5
                        let inFade = ser[max(0, j - 15)...j].contains { $0.swap }
                        if e.swap { swapD.append(e.d) } else if inFade { afterMax.append(e.d) } else { other.append(e.d) }
                        if flag {
                            if e.swap { flagSwap += 1 } else { flagOther += 1 }
                            if flagged.count < 12 { flagged.append(String(format: "slot %d t %d D %.1f %@ Δ %.2f (med %.2f)%@", slot, e.t, e.D, e.from, Double(e.d), Double(med), e.swap ? " swap" : "")) }
                        }
                    }
                }
                func st(_ a: [Float]) -> String { a.isEmpty ? "n 0" : String(format: "n %d · mean %.3f · max %.3f", a.count, Double(a.reduce(0, +) / Float(a.count)), Double(a.max() ?? 0)) }
                info(String(format: "tick %.1f× (tier fade %@): swap ticks %@ | the 15 ticks after a swap %@ | other ticks %@ | flagged: at a swap %d, elsewhere %d", sharp,
                            MapOrbStills.debugTierFadeOff ? "OFF" : String(format: "%.2f s", MapOrbStills.tierFadeTime), st(swapD), st(afterMax), st(other), flagSwap, flagOther))
                for l in flagged { info(String(format: "tick %.1f× flag: ", sharp) + l) }
            }
        }
        try? recs.write(to: dir.appendingPathComponent("records.jsonl"), atomically: true, encoding: .utf8)
        for l in slicesLine { info("pool: " + l) }
        info("fallbacks (a fully revealed orb showing below its wanted tier): " + (fallbacks.isEmpty ? "none" : fallbacks.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ")))
        if let truthCheck { info(truthCheck) }
        info("dir: \(dir.path)")
        if passes == ["tick"] { row("the tick pass ran", ticksRun > 0, "\(ticksRun) ticks") }   // k.4g — no records in a tick-only run
        else { row("the sweep ran: records written, truths drawn", nRec > 0 && nTruth > 0, "\(nRec) records · \(nTruth) truths") }
        return MapNewMapSelfTest.head("MapAliasSweep", lines)
    }
}
#endif
