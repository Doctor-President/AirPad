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
