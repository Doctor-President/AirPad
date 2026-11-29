// Good Flow 1 · the approved look's values, the eight signals, the pool table and how the detail image sets the
// shader's uniforms. Carried from the Good Flow spike (ws-good-flow-spike 235688a0, Look.swift), value for value: the
// look is "Good Flow - Light 1" (decisions 11-24; the dark is the same look on a dark ground, 11-26), the housing is the
// bench's defaults (glass Clear 0.6, edge bend 0.5: ruled on, 11-27).
import Foundation
import simd

/// The eight values the look takes per entry (where each comes from: GoodFlowSignals.make, entry-to-look.md).
struct GoodFlowSignals: Equatable, Hashable {
    var hue: Double        // degrees (OKLab hue, as `vivid()` reads it)
    var mass: Double       // 0…1
    var parts: Double      // 1…5
    var conn: Double       // 0…1
    var tempo: Double      // 0…1
    var amp: Double        // 0…1
    var patina: Double     // 0…1
    var seed: Double       // 0…1
    /// The bench entry T approved the look on (look.json e0).
    static let approved = GoodFlowSignals(hue: 77, mass: 0.08, parts: 4.22, conn: 0.66, tempo: 0.96, amp: 0.36, patina: 0.64, seed: 0.144)
}

enum GoodFlowTheme: String { case light, dark
    var ground: Int32 { self == .light ? 1 : 0 }
}

/// The approved look's dials (look.json "look" + "housing" + "stillTime", Good Flow - Light 1).
enum GoodFlowLook {
    static let dials: [String: Double] = [
        "amp": 0.36, "band": 0.35, "bodyl": 0.64, "conn": 0.66, "contrast": 0.34, "core": 0.2, "deep": 0.5, "detail": 0.21,
        "dist": 0.4, "drift": 0.5, "fall": 2, "flow": 0.35, "form": 0.55, "fringe": 0.52, "front": 0.35, "fsoft": 0,
        "gmix": 0.24, "grain": 0.13, "ground": 1, "hue": 77, "lblend": 0, "light": 180, "lineop": 0.1, "lines": 0.39,
        "look": 2, "lsoft": 0.84, "mass": 0.08, "merge": 0.45, "motion": 0, "parts": 4.22, "patina": 0.64, "power": 0.76,
        "range": 0.6, "rim": 0.06, "round": 1, "sat": 0.87, "seed": 0.144, "shape": 0, "size": 0.43, "soft": 0.05,
        "spread": 204, "stir": 0.81, "stretch": 0.66, "tempo": 0.96, "theme": 0, "transl": 0,
    ]
    static let housing: [String: Double] = ["glass": 1, "glassAmt": 0.6, "flute": 0.45, "medium": 0.6, "tdrift": 0.6, "lens": 0.5]
    /// The bench's uTime the stills are drawn at; the live clock starts here, so the first live frame IS the still.
    static let stillTime = 12.0
    static func dial(_ k: String) -> Double { dials[k] ?? 0 }
}

/// The pool table (spike round 2, outcome 5). The bench placed and sized its six pools with
/// hash11 = fract(sin(n·127.1)·43758.5453) inside the shader; a GPU's fast sin differs per chip family (the phone drew
/// every entry differently, 0/120). Worked out here instead, in double precision, and passed in: one picture everywhere.
enum GoodFlowPools {
    /// The three hash values of pool i: the argument in float32 as the shader formed it, sin in double.
    static func cpu(seed: Double, i: Int) -> SIMD3<Float> {
        func h(_ a: Float, _ b: Float) -> Float {
            let fi = Float(i), sd = Float(seed)
            let n = Double(fi * a + sd * b)
            let x = sin(n * 127.1) * 43758.5453
            return Float(x - floor(x))
        }
        return SIMD3(h(7.3, 19), h(3.9, 29), h(5.7, 7))
    }
    static func table(seed: Double) -> [SIMD3<Float>] { (0..<6).map { cpu(seed: seed, i: $0) } }
}

/// The CPU half of outcome 5 (the dark ground's tint): the paper value that comes out of the shader as exactly AirPad's
/// own page. Where nothing is drawn, the shader's colour is grade(shoulder(paper)) in dark and grade(paper) in light,
/// then gamma 1/2.2; so paper0 = the inverse of that at the page's colour (fixed-point iteration; both are monotone).
enum GoodFlowPaper {
    /// sRGB-encoded 0…1 → the shader's "linear" (its own gamma is a plain 2.2, not the sRGB curve).
    static func lin(_ c: SIMD3<Double>) -> SIMD3<Double> { SIMD3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) }

    static func shoulder(_ c0: SIMD3<Double>) -> SIMD3<Double> {
        let c = simd_max(c0, .zero)
        let m = max(c.x, c.y, c.z, 1e-5)
        let a = c * ((1 - exp(-m)) / m)
        let b = SIMD3(1 - exp(-c.x), 1 - exp(-c.y), 1 - exp(-c.z))
        return simd_mix(a, b, SIMD3(repeating: 0.4))
    }
    static func grade(_ lin: SIMD3<Double>) -> SIMD3<Double> {
        let sat = GoodFlowLook.dial("sat"), contrast = GoodFlowLook.dial("contrast")
        let cl = simd_clamp(lin, .zero, SIMD3(repeating: 1))
        var g = SIMD3(pow(cl.x, 1 / 2.2), pow(cl.y, 1 / 2.2), pow(cl.z, 1 / 2.2))
        let l = simd_dot(g, SIMD3(0.2126, 0.7152, 0.0722))
        g = simd_clamp(simd_mix(SIMD3(repeating: l), g, SIMD3(repeating: sat)), .zero, SIMD3(repeating: 1))
        g = simd_mix(g, g * g * (3 - 2 * g), SIMD3(repeating: contrast))
        return SIMD3(pow(g.x, 2.2), pow(g.y, 2.2), pow(g.z, 2.2))
    }
    static func forward(_ p: SIMD3<Double>, _ theme: GoodFlowTheme) -> SIMD3<Double> {
        theme == .dark ? grade(shoulder(p)) : grade(p)
    }
    /// paper0 for a page colour (linear, the shader's 2.2 convention).
    static func paper0(page: SIMD3<Double>, theme: GoodFlowTheme) -> SIMD3<Double> {
        var p = page
        for _ in 0..<60 {
            let err = page - forward(p, theme)
            if simd_reduce_max(simd_abs(err)) < 1e-7 { break }
            p = simd_max(p + err, .zero)
        }
        return p
    }
}

/// What the tuner sets on the detail image (GoodFlowSettings holds them; the uniforms read them here).
struct GoodFlowFraming: Equatable, Hashable {
    var zoom = 1.0          // × the bench's own size (1 = Bench: the field by the band's short side)
    var posX = 0.0          // the field's centre, a fraction of the band's width from its centre (+ = right)
    var posY = 0.0          // … of its height (+ = up)
    var fit = 0.0           // frame-fit, 0 = as the bench
    var tint = 1.0          // the ground's tint, 1 = the bench's paper, 0 = AirPad's page exactly
    var glass = true
    var edgeBend = true
    var fitMargin = 0.65    // frame-fit.md's hidden values
    var fitPitch = 1.5
}

extension GFUniforms {
    /// The detail image (the bench's "hero" case): `w`×`h` pixels at `scale` px/pt, the foot fading into `page`
    /// (sRGB-encoded 0…1, AirPad's own page colour), square corners.
    static func detail(widthPx w: Int, heightPx h: Int, scale: Double, signals e: GoodFlowSignals, theme: GoodFlowTheme,
                       page: SIMD3<Double>, framing F: GoodFlowFraming, fadeFoot: Bool = true,
                       pools: [SIMD3<Float>]? = nil) -> GFUniforms {
        var u = GFUniforms()
        let L = GoodFlowLook.self, H = GoodFlowLook.housing
        func f(_ x: Double) -> Float { Float(x) }
        func v3(_ x: SIMD3<Double>) -> SIMD3<Float> { SIMD3(Float(x.x), Float(x.y), Float(x.z)) }
        u.power = f(L.dial("power")); u.size = f(L.dial("size")); u.lsoft = f(L.dial("lsoft")); u.bodyl = f(L.dial("bodyl"))
        u.stir = f(L.dial("stir")); u.detail = f(L.dial("detail")); u.stretch = f(L.dial("stretch")); u.lines = f(L.dial("lines"))
        u.lineop = f(L.dial("lineop")); u.lblend = Int32(L.dial("lblend")); u.fall = Int32(L.dial("fall")); u.fsoft = f(L.dial("fsoft"))
        u.light = f(L.dial("light") * Double.pi / 180); u.spread = f(L.dial("spread")); u.soft = f(L.dial("soft")); u.rim = f(L.dial("rim"))
        u.fringe = f(L.dial("fringe")); u.gmix = f(L.dial("gmix")); u.grain = f(L.dial("grain")); u.contrast = f(L.dial("contrast"))
        u.sat = f(L.dial("sat")); u.flow = f(L.dial("flow")); u.look = Int32(L.dial("look"))
        u.ground = theme.ground
        u.grid = SIMD2(1, 1); u.sheet = 0; u.slot = 1; u.shape = 0; u.live = 0; u.liveT = 0
        u.time = f(L.stillTime)
        // The page: the foot fades into AirPad's own page. The slot's surface: the bench's band at tint 1, the page at 0
        // (the grain is gated off where the picture equals the surface, so at 0 the bare paper carries no grain).
        let pageLin = GoodFlowPaper.lin(page)
        let benchBand: SIMD3<Double> = theme == .light ? SIMD3(0.90, 0.90, 0.885) : SIMD3(0.0012, 0.0012, 0.0018)
        let t = min(max(F.tint, 0), 1)
        u.back = v3(pageLin)
        u.surf = v3(t >= 1 ? benchBand : simd_mix(pageLin, benchBand, SIMD3(repeating: t)))
        u.paper0 = v3(GoodFlowPaper.paper0(page: pageLin, theme: theme))
        u.tint = f(t)
        u.glass = F.glass ? Int32(H["glass"] ?? 1) : 0
        u.glassAmt = f(H["glassAmt"] ?? 0.6); u.medium = f(H["medium"] ?? 0.6)
        u.tdrift = f(H["tdrift"] ?? 0.6); u.flute = f(H["flute"] ?? 0.45); u.pt = f(scale)
        u.lens = F.edgeBend ? f(H["lens"] ?? 0.5) : 0
        u.res = SIMD2(Float(w), Float(h)); u.org = SIMD2(0, 0)
        u.theme = 1; u.tank = 2; u.tankH = SIMD2(1, 1); u.fadeB = fadeFoot ? 0.24 : 0
        u.fadeV = SIMD2(0, 0); u.fade = SIMD2(0, 0)
        u.mask = 0; u.maskR = 0; u.maskR2 = 0
        u.ctr = SIMD2(f(F.posX * Double(w)), f(F.posY * Double(h)))
        u.zoom = f(F.zoom)
        u.rot = f((frac(sin(e.seed * 91.7) * 43758.5453) - 0.5) * 1.4)
        u.hue = f(e.hue); u.mass = f(e.mass); u.parts = f(e.parts); u.conn = f(e.conn); u.tempo = f(e.tempo)
        u.amp = f(e.amp); u.patina = f(e.patina); u.seed = f(e.seed)
        u.grainOn = 1; u.flat = 0; u.fwScale = 1
        // `pools` = a given table (the self-test's bench draw of e0–e5); real entries always use the CPU's.
        let p = (pools ?? GoodFlowPools.table(seed: e.seed)).map { SIMD4<Float>($0, 0) }
        u.pool = (p[0], p[1], p[2], p[3], p[4], p[5])
        GoodFlowFrameFit.apply(&u, fit: F.fit, margin: F.fitMargin, pitch: F.fitPitch)
        return u
    }
}

private func frac(_ x: Double) -> Double { x - floor(x) }
