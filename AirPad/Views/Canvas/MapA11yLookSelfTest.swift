#if DEBUG
import UIKit

/// 2d · stage 6 · 6.3 — `-MapA11yLookSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer new`; Mac + iPhone Simulator;
/// design `sweep-2d/stage6-design.md` §3 batch C). The states are set through the view's DEBUG override (`debugSetA11y`,
/// what `-MapA11yRT` / `-MapA11yIC` set at launch), never T's settings. Each state renders once offscreen through the Map's
/// own render (`proofRender`: the same encode as on screen) and reads what was encoded. The oracles are written here: the
/// solid fill and inks as hex from the design (FBF9F5 / 141414, 232A2E / white), WCAG's luminance and Outline's dark band
/// in this file's own arithmetic, the screen width from the ring's own reading.
///   L1 off (control): the material tint, the blur pass encoded, no contrast list, no solid pill
///   L2 Reduce Transparency: one "a11y" wake (none for setting it again); solid fill + text ink; the blur pass not encoded
///      while pills draw; the pill's pixel = the solid fill; no contrast list
///   L3 Increase Contrast: solid pills, pill outline opacity 1; the contrast list = every instance, kind 4, 2 pt on screen at
///      two zooms, inside the disc's edge; each stroke = Outline's colour, or the ink where it measures under 3:1 (listed)
///   L4 back off: as L1
///   Outline + IC (`-mapLook.v1 outline -MapA11yIC YES`): no contrast list (Outline's own rings are the stroke)
///   `-MapA11yLookTraitWait YES` (the CC 2d Simulator): the REAL trait path, `xcrun simctl ui … increase_contrast` flipped by
///      the runner: the view's look follows, one "a11y" wake each way
@MainActor
enum MapA11yLookSelfTest {
    static func hex(_ s: String) -> SIMD3<Float> {
        let v = Int(s, radix: 16) ?? 0
        return SIMD3(Float((v >> 16) & 255) / 255, Float((v >> 8) & 255) / 255, Float(v & 255) / 255)
    }
    /// The test's own sRGB → relative luminance and ratio (WCAG 2.x).
    static func lum(_ c: SIMD3<Float>) -> Double {
        func l(_ x: Float) -> Double { let v = Double(x); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * l(c.x) + 0.7152 * l(c.y) + 0.0722 * l(c.z)
    }
    static func contrast(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Double { let x = lum(a), y = lum(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
    /// The test's own HSV band (the Outline branch's dark `fillRGB` with defocus 0): s × sat, v × val, clamped.
    static func darkBand(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let r = Double(c.x), g = Double(c.y), b = Double(c.z)
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6; if h < 0 { h += 1 }
        }
        let s = min(max((mx > 0 ? d / mx : 0) * Double(CorpusPhysicsScene.DarkOrbTuning.sat), 0), 1)
        let v = min(max(mx * Double(CorpusPhysicsScene.DarkOrbTuning.val), 0), 1)
        let c2 = v * s, x = c2 * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1)), m = v - c2
        let (r1, g1, b1): (Double, Double, Double)
        switch Int(h * 6) % 6 {
        case 0: (r1, g1, b1) = (c2, x, 0)
        case 1: (r1, g1, b1) = (x, c2, 0)
        case 2: (r1, g1, b1) = (0, c2, x)
        case 3: (r1, g1, b1) = (0, x, c2)
        case 4: (r1, g1, b1) = (x, 0, c2)
        default: (r1, g1, b1) = (c2, 0, x)
        }
        return SIMD3(Float(r1 + m), Float(g1 + m), Float(b1 + m))
    }
    static func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float = 0.004) -> Bool { abs(a.x - b.x) <= t && abs(a.y - b.y) <= t && abs(a.z - b.z) <= t }
    static func hexOf(_ c: SIMD3<Float>) -> String { String(format: "%02X%02X%02X", Int((c.x * 255).rounded()), Int((c.y * 255).rounded()), Int((c.z * 255).rounded())) }

    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let v = MapHost.debugCurrent as? MapMetalView, !v.model.library.isEmpty else { return "[MapA11yLookSelfTest] FAIL — no New Map" }
        if UserDefaults.standard.bool(forKey: "MapA11yLookTraitWait") { return await traitRun(v) }
        let r = v.renderer, m = v.model, dark = !v.appearanceIsLight
        let frs = MapProofHarness.framings(v)
        guard let over = frs.first(where: { $0.name == "overview" }), let zoom = frs.first(where: { $0.name == "zoom" }) else { return "[MapA11yLookSelfTest] FAIL — no framing" }
        func frame(_ f: MapProofHarness.Framing) { v.proofBegin(); v.proofSetCamera(f.position, scale: f.scale); _ = MapProofHarness.stepToRest(v); v.proofEnd() }
        let clear = MapProofHarness.groundRGB(dark: dark)
        /// One offscreen render; (blur passes it encoded, the image).
        func render() -> (blur: Int, img: CGImage?) {
            let b0 = r.debugBlurPasses
            let img = v.proofRender(scale: 1, clear: clear)
            return (r.debugBlurPasses - b0, img)
        }
        func pixel(_ img: CGImage?, _ p: CGPoint) -> SIMD3<Float>? {
            guard let img, let data = img.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
            let x = Int(p.x), y = Int(p.y)
            guard x >= 0, y >= 0, x < img.width, y < img.height else { return nil }
            let o = y * img.bytesPerRow + x * 4
            let bgra = img.bitmapInfo.contains(.byteOrder32Little)   // the render's bytes are BGRA (bgra8Unorm)
            return bgra ? SIMD3(Float(ptr[o + 2]) / 255, Float(ptr[o + 1]) / 255, Float(ptr[o]) / 255)
                        : SIMD3(Float(ptr[o]) / 255, Float(ptr[o + 1]) / 255, Float(ptr[o + 2]) / 255)
        }
        func set(_ rt: Bool, _ ic: Bool) async -> Int {
            _ = v.debugTakeWakes()
            v.debugSetA11y(rt: rt, ic: ic)
            await sleep(0.2)
            return v.debugTakeWakes().filter { $0 == "a11y" }.count
        }
        if v.drawnLook == .outline {   // Outline + IC: no contrast list
            _ = await set(false, true)
            frame(over)
            outlineRows(v, row: row)
            _ = await set(false, false)
            return MapNewMapSelfTest.head("MapA11yLookSelfTest", lines)
        }
        let mt = MapPillStyle.materialTint(light: !dark)
        info("library \(m.library.count) · \(dark ? "dark" : "light") · look \(v.drawnLook) · system RT \(UIAccessibility.isReduceTransparencyEnabled) IC \(UIAccessibility.isDarkerSystemColorsEnabled) (overridden here)")
        frame(over)

        // L1 — off (the control)
        _ = await set(false, false)
        frame(over)
        let r1 = render(), F1 = r.debugLastFrame
        let pills1 = r.pills
        row("L1 · off: the material tint, the blur pass encoded, no solid pill, no contrast list (control)",
            v.a11yLook == .off && r1.blur > 0 && !pills1.isEmpty && pills1.allSatisfy { $0.p1.z == 0 } && r.ringsContrast.isEmpty
                && F1.map { near(SIMD3($0.pillMat.x, $0.pillMat.y, $0.pillMat.z), hex(mt.hex)) && abs($0.pillMat.w - mt.amount) < 1e-6 } == true,
            "look \(v.a11yLook) · blur passes \(r1.blur) · pills \(pills1.count) · contrast \(r.ringsContrast.count)")

        // L2 — Reduce Transparency
        let w2 = await set(true, false), w2again = await set(true, false)
        frame(over)
        let r2 = render(), F2 = r.debugLastFrame, pills2 = r.pills
        let solid = hex(dark ? "141414" : "FBF9F5"), ink: SIMD4<Float> = dark ? SIMD4(1, 1, 1, 1) : SIMD4(hex("232A2E"), 1)
        let fillOK = F2.map { near(SIMD3($0.pillMat.x, $0.pillMat.y, $0.pillMat.z), solid) && $0.pillMat.w == 1 && $0.pillTune.w == 0 } ?? false
        let inkOK = F2.map { near(SIMD3($0.pillInk.x, $0.pillInk.y, $0.pillInk.z), SIMD3(ink.x, ink.y, ink.z)) && abs($0.pillInk.w - ink.w) < 1e-6 } ?? false
        // the pill's own pixel: in its left cap, before the text (the widest pill, fully drawn)
        var pixOK = false, pixNote = "no pill"
        if let p = pills2.filter({ $0.p1.y >= 0.99 && $0.p1.x >= 0.99 }).max(by: { $0.p0.z < $1.p0.z }) {
            let pt = CGPoint(x: CGFloat(p.p0.x - p.p0.z + p.p0.w * 0.7), y: CGFloat(p.p0.y))
            let px = pixel(r2.img, pt)
            pixOK = px.map { near($0, solid, 2.5 / 255) } ?? false
            pixNote = "pixel at (\(Int(pt.x)), \(Int(pt.y))) \(px.map(hexOf) ?? "none")"
        }
        row("L2 · Reduce Transparency: one \"a11y\" wake (none when set again); solid pills, the app's solid \(dark ? "141414" : "FBF9F5"), opaque; text ink; no blur pass; no contrast list",
            w2 == 1 && w2again == 0 && v.a11yLook.solidPills && !v.a11yLook.contrast && fillOK && inkOK && r2.blur == 0 && !pills2.isEmpty
                && pills2.allSatisfy { $0.p1.z == 1 } && r.ringsContrast.isEmpty && pixOK,
            "wakes \(w2) / again \(w2again) · fill \(fillOK) · ink \(inkOK) · blur passes \(r2.blur) with \(pills2.count) pills · \(pixNote)")
        row("L2b · Reduce Transparency keeps the pill outline's opacity (\(MapPillStyle.look(light: !dark).outlineOpacity))",
            pills2.allSatisfy { abs(Double($0.stroke.w) - MapPillStyle.look(light: !dark).outlineOpacity) < 1e-6 }, "\(pills2.first.map { $0.stroke.w } ?? -1)")

        // L3 — Increase Contrast
        let w3 = await set(false, true)
        frame(over)
        let r3 = render(), pills3 = r.pills
        let rings = r.ringsContrast
        let ground = MapMetalRenderer.groundLook(isLight: !dark).ground
        let opacity = Float(dark ? OutlineLook().ringOpacityDark : OutlineLook().ringOpacityLight)
        var colourOff = 0, inks: [String: (hex: String, ratio: Double, ink: Bool, n: Int)] = [:]
        let regionOf: [String: String] = Dictionary(m.library.labels.flatMap { l in l.memberIDs.map { ($0, l.name) } }, uniquingKeysWith: { a, _ in a })
        for g in rings {
            let k = Int(g.p0.x)
            guard k >= 0, k < r.instances.count else { colourOff += 1; continue }
            let o = r.instances[k], fill = SIMD3(o.fill.x, o.fill.y, o.fill.z)
            let c = dark ? darkBand(fill) : fill
            let seen = ground + (c - ground) * opacity
            let ratio = contrast(seen, ground)
            let want = ratio < 3 ? (dark ? SIMD3<Float>(1, 1, 1) : hex("232A2E")) : c
            if !near(SIMD3(g.color.x, g.color.y, g.color.z), want, 0.006) || abs(g.color.w - opacity) > 1e-6 { colourOff += 1 }
            let slot = Int(o.p2.w), id = slot < m.library.count ? m.library.ids[slot] : ""
            let region = regionOf[id] ?? "(no region)"
            if inks[region] == nil { inks[region] = (hexOf(c), ratio, ratio < 3, 0) }
            inks[region]!.n += 1
        }
        let n = r.instances.count
        let kinds = Set(rings.map { Int($0.p0.y) })
        let owners = Set(rings.map { Int($0.p0.x) })
        func widths() -> (w: [CGFloat], rOff: CGFloat) {
            let reads = v.debugRings().filter { $0.kind == "contrast" }
            var worst: CGFloat = 0
            for g in reads {
                guard let id = g.id, let i = m.library.index[id], let d = m.drawnDisc(slot: i) else { continue }
                worst = max(worst, abs((g.radius + g.width / 2) - d.radius))
            }
            return (reads.map(\.width), worst)
        }
        let wOver = widths()
        frame(zoom)
        let wZoom = widths()
        let widthOK = !wOver.w.isEmpty && !wZoom.w.isEmpty && (wOver.w + wZoom.w).allSatisfy { abs($0 - 2) < 0.01 }
        row("L3 · Increase Contrast: one \"a11y\" wake; solid pills, their outline at opacity 1; no blur pass",
            w3 == 1 && v.a11yLook.solidPills && v.a11yLook.contrast && pills3.allSatisfy { $0.stroke.w == 1 && $0.p1.z == 1 } && r3.blur == 0,
            "wakes \(w3) · \(pills3.count) pills · outline \(pills3.first.map { $0.stroke.w } ?? -1) · blur passes \(r3.blur)")
        row("L3b · the contrast list: one ring per instance (the GPU culls alpha 0 with its orb), kind 4, 2 pt on screen at the overview and the zoom, its outer edge on the disc's (±0.5 pt)",
            rings.count == n && owners.count == n && kinds == [4] && widthOK && wOver.rOff <= 0.5 && wZoom.rOff <= 0.5,
            String(format: "%d rings / %d instances · kinds %@ · widths %.3f…%.3f (overview) %.3f…%.3f (zoom) · edge off %.2f / %.2f pt", rings.count, n, "\(kinds.sorted())",
                   wOver.w.min() ?? 0, wOver.w.max() ?? 0, wZoom.w.min() ?? 0, wZoom.w.max() ?? 0, wOver.rOff, wZoom.rOff))
        row("L3c · each stroke = Outline's colour at its opacity, or the title ink where it measures under 3:1 against the ground (the test's own WCAG)",
            colourOff == 0 && !rings.isEmpty, "\(rings.count - colourOff)/\(rings.count) · ground \(hexOf(ground))")
        for (name, e) in inks.sorted(by: { $0.key < $1.key }) {
            info(String(format: "3:1 · %@ · %@ · ratio %.2f · %@ · %d orbs", name, e.hex, e.ratio, e.ink ? "INK" : "own colour", e.n))
        }
        // L4 — back off
        let w4 = await set(false, false)
        frame(over)
        let r4 = render()
        row("L4 · back off: one \"a11y\" wake; the blur pass again, no solid pill, no contrast list",
            w4 == 1 && v.a11yLook == .off && r4.blur > 0 && r.pills.allSatisfy { $0.p1.z == 0 } && r.ringsContrast.isEmpty,
            "wakes \(w4) · blur passes \(r4.blur) · contrast \(r.ringsContrast.count)")
        return MapNewMapSelfTest.head("MapA11yLookSelfTest", lines)
    }

    /// Outline + IC (`-mapLook.v1 outline -MapA11yIC YES`): no contrast list.
    static func outlineRows(_ v: MapMetalView, row: (String, Bool, String) -> Void) {
        row("O1 · Outline + Increase Contrast: no contrast list (Outline's own rings are the stroke); solid pills",
            v.a11yLook.contrast && v.a11yLook.solidPills && v.renderer.ringsContrast.isEmpty, "look \(v.drawnLook) · contrast \(v.renderer.ringsContrast.count)")
    }

    /// `-MapA11yLookTraitWait YES`: the real trait path. Logs READY, waits for the runner's `simctl ui … increase_contrast
    /// enabled`, then `disabled`.
    static func traitRun(_ v: MapMetalView) async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let before = v.a11yLook
        _ = v.debugTakeWakes()
        NSLog("[MapA11yLookTrait] READY look %@", "\(before)")
        var t = 0.0
        while !v.a11yLook.contrast && t < 90 { await sleep(0.1); t += 0.1 }
        await sleep(0.5)
        let on = v.a11yLook, wOn = v.debugTakeWakes().filter { $0 == "a11y" }.count
        NSLog("[MapA11yLookTrait] FLIPPED-ON after %.1f s", t)
        t = 0
        while v.a11yLook.contrast && t < 90 { await sleep(0.1); t += 0.1 }
        await sleep(0.5)
        let off = v.a11yLook, wOff = v.debugTakeWakes().filter { $0 == "a11y" }.count
        row("T1 · the real trait path (simctl increase_contrast enabled): the view's look follows (contrast, solid pills), one \"a11y\" wake",
            before == .off && on.contrast && on.solidPills && wOn == 1, "before \(before) · on \(on) · wakes \(wOn)")
        row("T2 · disabled again: back off, one \"a11y\" wake", off == .off && wOff == 1, "off \(off) · wakes \(wOff)")
        return MapNewMapSelfTest.head("MapA11yLookSelfTest", lines)
    }
}
#endif

#if DEBUG
/// 2d · amend k · k.3 — `-MapPillBlurSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer new`; Mac + iPhone Simulator;
/// light, and dark with `-appearance.override dark`; design `sweep-2d/amendk-design.md` §2c). Offscreen through the Map's own
/// render (`proofRender`, scale 2), the glass switched in-process (`MapPillStyle.debugGlass`): before (3, 0.5, 0.34) and
/// candidates A (4, 1.0), B (4, 1.5), C (A + tint 0.45).
///   (R) the reach: a hard black / white edge through the Map's own chain (`debugBlurStepRow`); the 10–90 % rise width, read
///       from the pixels here, in pt (target px ÷ the display scale). Bar: ≥ 2 × before.
///   (L) legibility per drawn pill (text and material alpha ≥ 0.5; the ink at the pill's own text alpha) at "zoom", "overview" and "busy" (the zoom framing's centre at the zoom × 1–4 where a
///       fully drawn pill overlaps the largest drawn orb ≥ 40 pt, picked from the model), in Flat and in Reveal at T's values: two renders, with and without the pills' text; the text box = where they
///       differ inside the pill; inside it, on the textless render, the backdrop's luminance σ and the text-vs-backdrop
///       contrast per pixel (WCAG, the ink composited at its own alpha over that pixel), its 5th percentile.
///       Bar: p5 ≥ 4.5 on every pill; median σ ≤ 0.6 × before's.
///   The sheet: 2× crops of each pill, before | candidate, under Caches/MapPillBlur/ (copied out by the runner).
@MainActor
enum MapPillBlurSelfTest {
    struct PillStat { var key: String; var sigma: Double; var p5: Double; var box: CGRect; var alpha: Float }
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        guard let v = MapHost.debugCurrent as? MapMetalView, !v.model.library.isEmpty else { return "[MapPillBlurSelfTest] FAIL — no New Map" }
        let r = v.renderer, m = v.model, dark = !v.appearanceIsLight
        let ds = Double(v.traitCollection.displayScale)
        defer {
            MapPillStyle.debugGlass = nil; r.debugHidePillGlyphs = false; GoodFlowMapSettings.shared.orbs = .flat
            let K = GoodFlowMapSettings.K.self   // the test wrote these (Reset, Orbs): the isolated container is left as found
            for k in [K.orbs, K.size, K.sizeLinked, K.ring, K.ringLinked, K.soft, K.sharp, K.regionRing] { UserDefaults.standard.removeObject(forKey: k) }
        }
        let glasses: [(String, MapPillStyle.Blur)] = [("before", MapPillStyle.before), ("A", MapPillStyle.candidateA),
                                                       ("B", MapPillStyle.candidateB), ("C", MapPillStyle.candidateC),
                                                       ("D", MapPillStyle.candidateD)]   // D: INFO, not the design's (3 levels, offset 1.5)
        info("library \(m.library.count) · \(dark ? "dark" : "light") · view \(Int(v.bounds.width))×\(Int(v.bounds.height)) pt · display scale \(ds) · shipped \(MapPillStyle.shipped)")

        // (R) the reach
        var rise: [String: Double] = [:]
        for (name, g) in glasses {
            let row = r.debugBlurStepRow(g)
            guard row.count > 4 else { continue }
            func cross(_ t: Double) -> Double? {
                for i in 1..<row.count where row[i - 1] < t && row[i] >= t { return Double(i - 1) + (t - row[i - 1]) / (row[i] - row[i - 1]) }
                return nil
            }
            if let a = cross(0.1), let b = cross(0.9) { rise[name] = (b - a) * 2 / ds }   // the last texture is ½ the target
        }
        let rb = rise["before"] ?? 0
        info("(R) 10–90 % rise in pt: " + glasses.map { String(format: "%@ %.2f", $0.0, rise[$0.0] ?? -1) }.joined(separator: " · "))
        row("(R) the reach: candidate A's rise ≥ 2 × before's (B, C listed)", rb > 0 && (rise["A"] ?? 0) >= 2 * rb,
            String(format: "before %.2f pt · A %.2f (×%.2f) · B %.2f (×%.2f) · C %.2f · D %.2f (×%.2f)", rb, rise["A"] ?? 0, (rise["A"] ?? 0) / max(rb, 1e-9),
                   rise["B"] ?? 0, (rise["B"] ?? 0) / max(rb, 1e-9), rise["C"] ?? 0, rise["D"] ?? 0, (rise["D"] ?? 0) / max(rb, 1e-9)))

        // (L) legibility
        let frs = MapProofHarness.framings(v)
        guard let over = frs.first(where: { $0.name == "overview" }), let zoom = frs.first(where: { $0.name == "zoom" }) else { return "[MapPillBlurSelfTest] FAIL — no framing" }
        let clear = MapProofHarness.groundRGB(dark: dark)
        let look = MapPillStyle.look(light: !dark)
        let ink: SIMD3<Float> = dark ? SIMD3(1, 1, 1) : MapA11yLookSelfTest.hex("232A2E")
        let inkA = Float(dark ? look.textOpacity : 1)
        func place(_ pos: CGPoint, _ scale: CGFloat) { v.proofBegin(); v.proofSetCamera(pos, scale: scale); _ = MapProofHarness.stepToRest(v); v.proofEnd() }
        func bytes(_ img: CGImage?) -> (UnsafePointer<UInt8>, Int, Int, Int, CFData)? {
            guard let img, let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return nil }
            return (p, img.width, img.height, img.bytesPerRow, data)
        }
        func px(_ b: (UnsafePointer<UInt8>, Int, Int, Int, CFData), _ x: Int, _ y: Int) -> SIMD3<Float> {
            let o = y * b.3 + x * 4
            return SIMD3(Float(b.0[o + 2]) / 255, Float(b.0[o + 1]) / 255, Float(b.0[o]) / 255)
        }
        /// The drawn pills at least half faded in (text and material alpha ≥ 0.5), inside the view: (pt box, text alpha).
        func pillList() -> [(box: CGRect, text: Float, alpha: Float)] {
            r.pills.filter { $0.p1.x >= 0.5 && $0.p1.y >= 0.5 }.map {
                (CGRect(x: CGFloat($0.p0.x - $0.p0.z), y: CGFloat($0.p0.y - $0.p0.w), width: CGFloat(2 * $0.p0.z), height: CGFloat(2 * $0.p0.w)), $0.p1.x, min($0.p1.x, $0.p1.y))
            }.filter { v.bounds.contains($0.box) }
        }
        /// The pills drawn in full (alpha ≥ 0.95): the glass is judged on these; half-faded ones are listed apart.
        func pillBoxes() -> [CGRect] { pillList().filter { $0.alpha >= 0.95 }.map(\.box) }
        /// One glass at the current camera: per pill, σ and p5 (and the two images for the sheet).
        func measure(_ g: MapPillStyle.Blur) -> (stats: [PillStat], text: CGImage?, bare: CGImage?) {
            MapPillStyle.debugGlass = g
            r.debugHidePillGlyphs = false
            let withText = v.proofRender(scale: 2, clear: clear)
            let list = pillList()
            r.debugHidePillGlyphs = true
            let bare = v.proofRender(scale: 2, clear: clear)
            r.debugHidePillGlyphs = false
            guard let a = bytes(withText), let b = bytes(bare) else { return ([], withText, bare) }
            var out: [PillStat] = []
            for (k, item) in list.enumerated() {
                let box = item.box, textA = inkA * item.text   // the text as drawn: its ink at the pill's text alpha
                let x0 = max(0, Int(box.minX * 2)), x1 = min(a.1 - 1, Int(box.maxX * 2)), y0 = max(0, Int(box.minY * 2)), y1 = min(a.2 - 1, Int(box.maxY * 2))
                var tx0 = Int.max, tx1 = -1, ty0 = Int.max, ty1 = -1
                for y in y0...y1 { for x in x0...x1 {
                    let p = px(a, x, y), q = px(b, x, y)
                    if max(abs(p.x - q.x), abs(p.y - q.y), abs(p.z - q.z)) > 8.0 / 255 { tx0 = min(tx0, x); tx1 = max(tx1, x); ty0 = min(ty0, y); ty1 = max(ty1, y) }
                } }
                guard tx1 > tx0, ty1 > ty0 else { continue }
                var Ys: [Double] = [], Cs: [Double] = []
                for y in ty0...ty1 { for x in tx0...tx1 {
                    let bg = px(b, x, y)
                    let fg = bg + (ink - bg) * textA
                    Ys.append(MapA11yLookSelfTest.lum(bg)); Cs.append(MapA11yLookSelfTest.contrast(fg, bg))
                } }
                let mean = Ys.reduce(0, +) / Double(Ys.count)
                let sigma = (Ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(Ys.count)).squareRoot()
                Cs.sort()
                out.append(PillStat(key: "\(k)", sigma: sigma, p5: Cs[Int(Double(Cs.count - 1) * 0.05)], box: box, alpha: item.alpha))
            }
            return (out, withText, bare)
        }
        // "busy": from the model, in Reveal at T's values — the pill that overlaps the largest drawn orb (D ≥ 60 pt), over
        // a few zooms round the zoom framing (the pills and orbs keep their screen offsets under a pan)
        let set = GoodFlowMapSettings.shared
        set.resetDials()   // T's values (k.1)
        set.orbs = .reveal
        var busy: (CGFloat, CGPoint, Double)?
        var scan: [String] = []
        for k in [2.0, 2.5, 3.0, 3.5, 4.0, 5.0] as [CGFloat] {
            place(zoom.position, zoom.scale * k)
            MapPillStyle.debugGlass = MapPillStyle.before
            _ = v.proofRender(scale: 1, clear: clear)   // the pills as drawn at this camera
            let boxes = pillBoxes()
            var best = 0.0
            for box in boxes {
                for i in 0..<m.library.count {
                    guard let d = m.drawnDisc(slot: i), d.radius * 2 >= 24 else { continue }
                    let nx = min(max(d.centre.x, box.minX), box.maxX), ny = min(max(d.centre.y, box.minY), box.maxY)
                    guard hypot(d.centre.x - nx, d.centre.y - ny) < d.radius * 0.8 else { continue }
                    best = max(best, Double(d.radius))
                    if busy == nil || Double(d.radius) > busy!.2 { busy = (zoom.scale * k, m.camera.position, Double(d.radius)) }
                }
            }
            let a = r.pills.map { min($0.p1.x, $0.p1.y) }
            scan.append(String(format: "×%.1f: %d pills (%d drawn in full, alpha max %.2f), over an orb r %.0f", Double(k), r.pills.count, boxes.count, a.max() ?? 0, best))
        }
        info("busy scan (zoom framing's centre): " + scan.joined(separator: " · "))
        let busyF = busy.map { MapProofHarness.Framing(name: "busy", position: $0.1, scale: $0.0) }
        info(busy.map { String(format: "busy: camera scale %.3f (zoom × %.2f), a pill over an orb of r %.1f pt", Double($0.0), Double($0.0 / zoom.scale), $0.2) } ?? "busy: no pill drawn in full over an orb ≥ 24 pt at zoom × 2–5; zoom stands in")
        let faded = MapProofHarness.Framing(name: "faded", position: zoom.position, scale: zoom.scale * 2)   // INFO: half-faded pills over orbs
        let framings = [zoom, over, busyF ?? zoom, faded]
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MapPillBlur", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let dst = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
        }
        func median(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        // per glass: every pill's (σ, p5) over the framings × Flat / Reveal
        var all: [String: [PillStat]] = [:]
        for (mode, orbs) in [("flat", GoodFlowMapOrbs.flat), ("reveal", GoodFlowMapOrbs.reveal)] {
            set.orbs = orbs
            for (fi, f) in framings.enumerated() {
                let fname = fi == 2 ? "busy" : fi == 3 ? "faded" : f.name
                place(f.position, f.scale)
                for (name, g) in glasses {
                    let res = measure(g)
                    all[name, default: []] += res.stats.map { var s = $0; s.key = "\(mode)/\(fname)/\($0.key)"; return s }
                    save(res.text, "\(dark ? "dark" : "light")-\(mode)-\(fname)-\(name).png")
                    if name == "before" || name == "A" {
                        let p5s = res.stats.map(\.p5), sg = res.stats.map(\.sigma)
                        info(String(format: "%@ %@ %@: %d pills · p5 min %.2f · σ median %.4f", mode, fname, name, res.stats.count, p5s.min() ?? 0,
                                    sg.sorted().dropFirst(sg.count / 2).first ?? 0))
                    }
                }
            }
        }
        let full = { (a: [PillStat]) in a.filter { $0.alpha >= 0.95 } }
        let before = full(all["before"] ?? [])
        for (name, _) in glasses {
            let f = (all[name] ?? []).filter { $0.alpha < 0.95 }
            info(String(format: "(L, INFO) half-faded pills (alpha 0.5–0.95, ink at the pill's text alpha) %@: %d · p5 min %.2f · σ median %.4f", name, f.count,
                        f.map(\.p5).min() ?? 0, median(f.map(\.sigma))))
        }
        var verdict: [String: Bool] = [:]
        for (name, _) in glasses where name != "before" {
            let c = full(all[name] ?? [])
            guard c.count == before.count, !c.isEmpty else { continue }
            let ratios = zip(c, before).map { $0.sigma / max($1.sigma, 1e-9) }
            let p5min = c.map(\.p5).min() ?? 0, under = c.filter { $0.p5 < 4.5 }
            let ok = p5min >= 4.5 && median(ratios) <= 0.6
            verdict[name] = ok
            info(String(format: "(L) %@: %d pills · p5 min %.2f (before %.2f) · under 4.5: %d %@ · σ ratio median %.2f max %.2f", name, c.count, p5min,
                        before.map(\.p5).min() ?? 0, under.count, under.prefix(4).map(\.key).joined(separator: ","), median(ratios), ratios.max() ?? 0))
        }
        let shippedName = glasses.first { $0.1 == MapPillStyle.shipped }?.0 ?? "?"
        let chosen = ["A", "B", "C"].first { verdict[$0] == true }
        info("(L, INFO) D (3 levels, offset 1.5; not the design's): \(verdict["D"].map { $0 ? "pass" : "fail" } ?? "-") · rise \(String(format: "%.2f", rise["D"] ?? 0)) pt")
        info("(L) the smallest candidate that passes: \(chosen ?? "none") · shipped \(shippedName)")
        row("(L) legibility of the shipped glass (\(shippedName)): p5 contrast ≥ 4.5 on every pill drawn in full (\(dark ? "dark" : "light"), zoom / overview / busy × Flat / Reveal), median σ ≤ 0.6 × before",
            verdict[shippedName] == true, "pills \(before.count) · verdicts A \(verdict["A"].map { $0 ? "pass" : "fail" } ?? "-") · B \(verdict["B"].map { $0 ? "pass" : "fail" } ?? "-") · C \(verdict["C"].map { $0 ? "pass" : "fail" } ?? "-")")
        info("sheets: \(dir.path)")
        return MapNewMapSelfTest.head("MapPillBlurSelfTest", lines)
    }
}
#endif

#if DEBUG
/// 2d · amend k · k.5 — `-MapCardPictureSelfTest` (with `-OpenMap -UITestLibraryFresh -MapRenderer new -MapHeatSim normal`; Mac and
/// iPhone Simulator; `-MapRenderer today` for the Today row). Design `sweep-2d/amendk-design.md` §2e. Harness clock, stepped at
/// ~120 Hz of wall time so the still cache's worker runs as it would.
///   (1) a revealed orb's card (held reveal × landed ≥ 0.5) → `focalPicture` for it; its still = `GoodFlowStillRenderer` drawing the
///       key's spec at the key's pixels (byte-identical); the spec = the entry view's (`GoodFlowDetailHero`'s, rebuilt here:
///       framing with frame-fit, foot fade, variant, held signals) except the page; the size = the card's hero zone.
///   (2) its signals = the Map's held signals for that entry (one picture source).
///   (3) 10 cold opens (the cache emptied first): the still landed before the card's first morph frame (m > 0); ms logged.
///   (4) controls: Flat → nil; held 0.26 → nil (and 0.5 → set: the threshold reads both ways); a photo entry → the card keeps its
///       photo (`NodeCardView.goodFlowHero`); another entry's picture → nil; Today → nil.
///   Cost: the decision's main ms, the still's GPU ms, its bytes.
@MainActor
enum MapCardPictureSelfTest {
    static func run() async -> String {
        var lines: [String] = []
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        func info(_ s: String) { lines.append("INFO " + s) }
        func frame() async { try? await Task.sleep(nanoseconds: 8_333_333) }
        if let sc = MapHost.debugCurrent as? CorpusPhysicsScene, let cs = sc.canvasState {   // Today: never written
            guard let x = sc.proofTitledIDs.sorted().first else { return "[MapCardPictureSelfTest] FAIL — no orb" }
            sc.proofBegin(); sc.proofCard(x)
            var seen = 0
            for _ in 0..<150 { sc.proofStep(dt: MapProofHarness.dt); if cs.focalPicture != nil { seen += 1 }; await frame() }
            sc.proofCard(nil); for _ in 0..<150 { sc.proofStep(dt: MapProofHarness.dt) }; sc.proofEnd()
            row("(4) Today: a card open never sets focalPicture (Today never writes it)", seen == 0, "frames with a picture \(seen) of 150 · morph reached \(String(format: "%.2f", Double(cs.focalMorph)))")
            return MapNewMapSelfTest.head("MapCardPictureSelfTest", lines)
        }
        guard let v = MapHost.debugCurrent as? MapMetalView, let cs = v.canvasState, let store = v.controller?.store, !v.model.library.isEmpty
        else { return "[MapCardPictureSelfTest] FAIL — no New Map" }
        let set = GoodFlowMapSettings.shared
        defer {
            MapMetalView.debugRevealOverride = nil; set.orbs = .flat
            let K = GoodFlowMapSettings.K.self
            for k in [K.orbs, K.size, K.sizeLinked, K.ring, K.ringLinked, K.soft, K.sharp, K.regionRing] { UserDefaults.standard.removeObject(forKey: k) }
        }
        set.resetDials(); set.orbs = .reveal
        let lib = v.model.library, dark = !v.appearanceIsLight
        guard let zoom = MapProofHarness.framings(v).first(where: { $0.name == "zoom" }) else { return "[MapCardPictureSelfTest] FAIL — no framing" }
        func settle(_ pos: CGPoint, _ scale: CGFloat) {
            v.proofBegin(); v.proofSetCamera(pos, scale: scale)
            for _ in 0..<60 { v.proofStep(dt: MapProofHarness.dt) }
            v.debugFillStillsNow()
            for _ in 0..<40 { v.proofStep(dt: MapProofHarness.dt) }
        }
        settle(zoom.position, zoom.scale)
        let size = v.bounds.size
        let revealed = (0..<lib.count).filter { i in
            guard i < v.revealColumn.count, v.revealColumn[i] >= 0.5, let o = v.renderer.drawnCPU(slot: i), o.p5.z >= 1, v.model.orbs.alpha[i] >= 1,
                  let p = v.debugOrbViewPoint(lib.ids[i]) else { return false }
            return p.x > 60 && p.x < size.width - 60 && p.y > 60 && p.y < size.height - 60
        }.sorted { v.revealColumn[$0] > v.revealColumn[$1] }
        info("view \(Int(size.width))×\(Int(size.height)) · \(dark ? "dark" : "light") · revealed (≥ 0.5) at the zoom framing: \(revealed.count) · display scale \(v.traitCollection.displayScale)")
        guard let first = revealed.first else { return MapNewMapSelfTest.head("MapCardPictureSelfTest", lines + ["INVALID no revealed orb at the zoom framing"]) }

        /// One open of `x` from `pos/scale` (cold cache unless `warm`): per frame until 40 frames past the first morph frame.
        struct Open { var pic: MapFocalPicture?; var firstMorph = -1; var landedAtMorph = false; var landedMs: Double?; var decideMs: Double?; var picFrames = 0
                      var laidOut: CGSize? }
        func open(_ x: String, at pos: CGPoint, _ scale: CGFloat, cold: Bool = true) async -> Open {
            settle(pos, scale)
            if cold { GoodFlowStillCache.shared.purge() }
            var r = Open()
            v.proofCard(x)
            for f in 0..<360 {
                v.proofStep(dt: MapProofHarness.dt)
                await frame()
                if let p = cs.focalPicture { r.pic = p; r.picFrames += 1 }
                if r.firstMorph < 0, cs.focalMorph > 0 {
                    r.firstMorph = f
                    r.landedAtMorph = cs.focalPicture.map { GoodFlowStillCache.shared.result($0.key) != nil } ?? false
                }
                if let p = cs.focalPicture, let s = GoodFlowCardStill.debugLaidOut[p.id] { r.laidOut = s }   // k.5c — as SwiftUI laid it out
                if r.firstMorph >= 0, f > r.firstMorph + 40 { break }
            }
            for _ in 0..<120 where r.pic.map({ GoodFlowStillCache.shared.result($0.key) == nil }) ?? false { await frame(); v.proofStep(dt: MapProofHarness.dt) }
            r.landedMs = v.debugCardPicture?.landedMs; r.decideMs = v.debugCardPicture?.decideMs
            v.proofCard(nil)
            for _ in 0..<150 { v.proofStep(dt: MapProofHarness.dt) }
            v.proofEnd()
            return r
        }
        let x = lib.ids[first]
        let o1 = await open(x, at: zoom.position, zoom.scale)
        // (1)
        if let p = o1.pic, let res = GoodFlowStillCache.shared.result(p.key) {
            let ref = GoodFlowStillRenderer().render(p.key.spec.uniforms(wPx: p.key.wPx, hPx: p.key.hPx, scale: p.scale), variant: p.key.spec.variant)
            var differ = -1, n = 0
            if let ref, let a = MapCardMorphSelfTest.rgbx(res.image), let b = MapCardMorphSelfTest.rgbx(ref.image), a.w == b.w, a.h == b.h {
                differ = 0
                for i in stride(from: 0, to: a.px.count, by: 4) { for c in 0..<3 { n += 1; if a.px[i + c] != b.px[i + c] { differ += 1 } } }
            }
            row("(1) a revealed orb's card: focalPicture for it, and its still = GoodFlowStillRenderer on the key's spec (byte-identical)",
                p.id == x && differ == 0 && n > 0, "\(differ) of \(n) bytes differ · \(p.key.wPx)×\(p.key.hPx) px · reveal \(String(format: "%.2f", v.revealColumn.indices.contains(first) ? Double(v.revealColumn[first]) : -1))")
            let theme: GoodFlowTheme = dark ? .dark : .light
            let gf = GoodFlowSettings.shared
            if let node = store.nodes.first(where: { $0.id == x }) {
                // k.5c (review L5) — the oracles apart from the card's path: the signals worked out here from the entry (the pure
                // `GoodFlowSignals.make`, not `GoodFlowHeld`), the spec by the entry view's own function, the size as SwiftUI laid
                // the card's hero zone out
                let sig = GoodFlowSignals.make(for: node, regionSlot: GoodFlowRegion.slot(for: node, store: store), now: Date(), partsFloor: gf.partsFloor)
                let s = p.key.spec
                let hero = GoodFlowDetailHero.spec(signals: sig, theme: theme, page: s.page, settings: gf)
                let same = s == hero
                let laid = o1.laidOut ?? .zero
                let sizeOK = laid.width > 0 && abs(Double(p.key.wPx) - Double(laid.width) * p.scale) <= 1 && abs(Double(p.key.hPx) - Double(laid.height) * p.scale) <= 1
                row("(1) the spec = the entry view's (GoodFlowDetailHero.spec on the entry's own signals; framing with frame-fit \(String(format: "%.2f", gf.framing(theme).fit)), foot fade, variant) but the page; the size = the hero zone SwiftUI laid out",
                    same && sizeOK, "same \(same) (signals \(s.signals == sig)) · key \(p.key.wPx)×\(p.key.hPx) px vs laid out \(String(format: "%.1f×%.1f", laid.width, laid.height)) pt × \(p.scale) (card \(Int(cs.focalNodeFinalDiameter)) pt wide)")
                // (2)
                let mapSig = v.debugStillSignals(x)
                row("(2) its signals = the Map's held signals for that entry (one picture source)", mapSig != nil && mapSig == s.signals,
                    "map \(mapSig != nil ? "held" : "none") · equal \(mapSig == s.signals)")
            }
            info(String(format: "cost (one open): decision on main %.3f ms · the still's GPU %.2f ms · %.2f MB (%d×%d px) · landed %.0f ms after the click",
                        o1.decideMs ?? -1, res.gpuMs, Double(res.image.bytesPerRow * res.image.height) / 1_048_576, res.image.width, res.image.height, o1.landedMs ?? -1))
        } else {
            row("(1) a revealed orb's card: focalPicture for it", false, "focalPicture \(o1.pic == nil ? "nil" : "set, not landed") · first morph frame \(o1.firstMorph)")
        }
        // (3) 10 cold opens over the revealed orbs
        var ms: [String] = [], ok = 0
        for k in 0..<10 {
            let i = revealed[k % revealed.count]
            let r = await open(lib.ids[i], at: zoom.position, zoom.scale)
            if r.pic != nil && r.landedAtMorph { ok += 1 }
            ms.append(String(format: "%.0f ms/f%d%@", r.landedMs ?? -1, r.firstMorph, r.landedAtMorph ? "" : "✗"))
        }
        row("(3) the still landed before the card's first morph frame in 10 / 10 cold opens (cache emptied each time)", ok == 10,
            "\(ok)/10 · landed ms / first morph frame (120 Hz): " + ms.joined(separator: " · "))
        // warm (INFO): the same orb hovered 0.3 s first (the Mac prewarm), then opened
        do {
            settle(zoom.position, zoom.scale)
            GoodFlowStillCache.shared.purge()
            if let pt = v.debugOrbViewPoint(x) {
                v.proofHover(at: pt)
                for _ in 0..<36 { v.proofStep(dt: MapProofHarness.dt); await frame() }
                let r = await open(x, at: zoom.position, zoom.scale, cold: false)
                v.proofHover(at: nil)
                info("warm open (hovered 0.3 s first): landed by the first morph frame \(r.landedAtMorph) · first morph frame \(r.firstMorph) · landed \(String(format: "%.0f", r.landedMs ?? -1)) ms after the click")
            }
        }
        // (5) k.5c (review L4) — the Map's hover and card leave nothing held for the entry view: x was just hovered and its card
        // opened and closed. The entry view's values on a later open (`GoodFlowHeld.signals`, what it calls) = worked out afresh
        // (`GoodFlowSignals.make` now: the pre-k.5 path), their still byte-identical; after an edit, the edited entry's.
        // Control: inside a visit (the entry view holds) an edit does not move the picture.
        if let node = store.nodes.first(where: { $0.id == x }) {
            let gf = GoodFlowSettings.shared, theme: GoodFlowTheme = dark ? .dark : .light
            let heldAfterMap = GoodFlowHeld.debugIsHeld(x)
            func make(_ n: Node) -> GoodFlowSignals { GoodFlowSignals.make(for: n, regionSlot: GoodFlowRegion.slot(for: n, store: store), now: Date(), partsFloor: gf.partsFloor) }
            func still(_ s: GoodFlowSignals) -> [UInt8]? {
                let sp = GoodFlowDetailHero.spec(signals: s, theme: theme, page: GoodFlowCardPicture.page(dark: dark), settings: gf)
                return MapCardMorphSelfTest.rgbx(GoodFlowStillRenderer().render(sp.uniforms(wPx: 240, hPx: 168, scale: 2), variant: sp.variant)?.image)?.px
            }
            var edited = node
            edited.updatedAt = node.updatedAt.timeIntervalSinceNow > -2 * 86_400 ? Date(timeIntervalSinceNow: -30 * 86_400) : Date()
            let changes = make(edited) != make(node)
            let openEdited = GoodFlowHeld.signals(for: edited, store: store, partsFloor: gf.partsFloor).0   // the entry view opens on the edit
            let freshOK = openEdited == make(edited)
            let bytesOK = still(openEdited).map { a in still(make(edited)).map { $0 == a } ?? false } ?? false
            let visitKeeps = GoodFlowHeld.signals(for: node, store: store, partsFloor: gf.partsFloor).0 == openEdited   // in the visit: held
            GoodFlowHeld.release(x)
            // a never-hovered entry: the entry view's values = afresh (the pre-k.5 path), its still byte-identical
            var neverOK = false, neverID = "none"
            if let y = lib.ids.first(where: { $0 != x && !GoodFlowHeld.debugIsHeld($0) }), let ny = store.nodes.first(where: { $0.id == y }) {
                neverID = String(y.prefix(8))
                let sy = GoodFlowHeld.signals(for: ny, store: store, partsFloor: gf.partsFloor).0
                neverOK = sy == make(ny) && (still(sy).map { a in still(make(ny)).map { $0 == a } ?? false } ?? false)
                GoodFlowHeld.release(y)
            }
            row("(5) the Map's hover and card hold nothing for the entry view; its later open is worked out afresh (still byte-identical to the pre-k.5 path) and follows an edit",
                !heldAfterMap && freshOK && bytesOK && neverOK && changes,
                "held after hover + card \(heldAfterMap) · after an edit: the entry's values afresh \(freshOK), still bytes \(bytesOK ? "identical" : "differ") (the edit changes the values \(changes)) · a never-hovered entry (\(neverID)) afresh + identical \(neverOK)")
            row("(5) control: inside a visit the entry view's held values do not follow an edit (typing never moves the picture)", visitKeeps,
                "held for the visit \(visitKeeps)")
        }
        // (4) controls
        set.orbs = .flat
        let flat = await open(x, at: zoom.position, zoom.scale)
        set.orbs = .reveal
        MapMetalView.debugRevealOverride = 0.26
        let low = await open(x, at: zoom.position, zoom.scale)
        MapMetalView.debugRevealOverride = 0.5
        let mid = await open(x, at: zoom.position, zoom.scale)
        MapMetalView.debugRevealOverride = nil
        row("(4) controls: Flat → nil; held 0.26 → nil; held 0.5 → set (the threshold reads both ways)",
            flat.picFrames == 0 && low.picFrames == 0 && mid.pic?.id == x,
            "Flat frames with a picture \(flat.picFrames) (morph frame \(flat.firstMorph)) · 0.26: \(low.picFrames) · 0.5: \(mid.pic != nil ? "set" : "nil")")
        let any = o1.pic ?? mid.pic
        let covers = store.nodes.filter { $0.coverImageRelativePath != nil }.count
        row("(4) a photo entry keeps its photo; another entry's picture is not drawn; no picture → today's card",
            any != nil && NodeCardView.goodFlowHero(any, nodeID: x, hasCover: true) == nil && NodeCardView.goodFlowHero(any, nodeID: x, hasCover: false) == any
            && NodeCardView.goodFlowHero(any, nodeID: "other", hasCover: false) == nil && NodeCardView.goodFlowHero(nil, nodeID: x, hasCover: false) == nil,
            "photo entries in the library: \(covers)")
        return MapNewMapSelfTest.head("MapCardPictureSelfTest", lines)
    }
}
#endif
