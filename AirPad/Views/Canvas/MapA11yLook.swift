import UIKit

// 2d · stage 6 · 6.3 — Reduce Transparency and Increase Contrast on the New Map (design `sweep-2d/stage6-design.md` §2e).
// Read by the Map's view (the two system notifications and the accessibility-contrast trait; DEBUG `-MapA11yRT` /
// `-MapA11yIC` override the read), resolved here (pure), drawn by the renderer:
//  - solid pills (`LibrarianGlassAccessibility.pillIsSolid`: RT or IC, the app's own rule): the app's solid fill
//    (`solidHex`: FBF9F5 light / 141414 dark), opaque, no blur pass; the text light 232A2E, dark white at 1.0; under IC
//    the pill's outline at full opacity;
//  - IC: Outline's stroke on every orb in every look but Outline itself (its rings already are the stroke): Outline
//    Medium's width in screen points (2 pt) and opacity, Outline's colour rule (light: the orb's own colour; dark: the dark
//    band's colour), and where that stroke measures under WCAG's non-text 3:1 against the ground, the title ink instead.
// New only; today's Map reads none of it (plan §4).

struct MapA11yLook: Equatable {
    /// Opaque pills, no blur pass (Reduce Transparency or Increase Contrast).
    var solidPills = false
    /// Increase Contrast: the stroke on every orb, the pills' outline at full opacity.
    var contrast = false
    static let off = MapA11yLook()

    static func resolve(reduceTransparency rt: Bool, increaseContrast ic: Bool) -> MapA11yLook {
        MapA11yLook(solidPills: LibrarianGlassAccessibility.pillIsSolid(reduceTransparency: rt, increaseContrast: ic), contrast: ic)
    }

    /// The solid pill's fill (the app's solid, `LibrarianGlassAccessibility.solidHex`).
    static func solidPillHex(dark: Bool) -> String { LibrarianGlassAccessibility.solidHex(dark: dark) }
    /// The pills' text under the solid fill: light 232A2E (the Map's ink), dark white at 1.0.
    static func solidInk(dark: Bool) -> SIMD4<Float> { dark ? SIMD4(1, 1, 1, 1) : SIMD4(rgb(0x23), rgb(0x2A), rgb(0x2E), 1) }
    private static func rgb(_ v: Int) -> Float { Float(v) / 255 }
    /// The title ink the stroke falls back to: light 232A2E, dark white.
    static func ink(dark: Bool) -> SIMD3<Float> { dark ? SIMD3(1, 1, 1) : SIMD3(rgb(0x23), rgb(0x2A), rgb(0x2E)) }

    /// WCAG 2's non-text contrast bar.
    static let minRatio = 3.0
    /// The stroke (Outline Medium): its width (screen pt) and opacity per appearance.
    static var strokeWidth: Float { Float(OutlineLook().ringWidth) }
    static func strokeOpacity(dark: Bool) -> Float { Float(dark ? OutlineLook().ringOpacityDark : OutlineLook().ringOpacityLight) }

    /// Outline's ring colour for an orb's fill: light = the fill itself (the territory colour); dark = the dark band's
    /// colour (saturation × `DarkOrbTuning.sat`, brightness × `.val`, clamped: the Outline branch's `fillRGB`, defocus 0).
    static func outlineColour(fill: SIMD3<Float>, dark: Bool) -> SIMD3<Float> {
        guard dark else { return fill }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        UIColor(red: CGFloat(fill.x), green: CGFloat(fill.y), blue: CGFloat(fill.z), alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        s = min(max(s * CorpusPhysicsScene.DarkOrbTuning.sat, 0), 1)
        v = min(max(v * CorpusPhysicsScene.DarkOrbTuning.val, 0), 1)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(hue: h, saturation: s, brightness: v, alpha: 1).getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Float(r), Float(g), Float(b))
    }
    /// WCAG relative luminance of an sRGB colour (0…1 channels).
    static func luminance(_ c: SIMD3<Float>) -> Double {
        func lin(_ x: Float) -> Double { let v = Double(x); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
    }
    static func ratio(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
    /// The stroke an orb takes: Outline's colour at its opacity over the ground; under 3:1 against the ground → the ink.
    static func stroke(fill: SIMD3<Float>, dark: Bool, ground: SIMD3<Float>) -> (rgb: SIMD3<Float>, ratio: Double, ink: Bool) {
        let c = outlineColour(fill: fill, dark: dark), o = strokeOpacity(dark: dark)
        let seen = ground + (c - ground) * o
        let r = ratio(seen, ground)
        return r < minRatio ? (ink(dark: dark), r, true) : (c, r, false)
    }
}
