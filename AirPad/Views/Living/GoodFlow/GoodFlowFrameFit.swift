// Good Flow 1 · outcome 4, frame-fit: the colours lay themselves out for the frame they are in.
// Ops design-refs/good-flow-1/frame-fit.md (Fable 5.2), way 2 "lay out": every pool keeps the bench's size; in a wide
// band the colour pools fan out along the band's long axis until they stop touching, and above scale 1 they pull in so
// none is cut by the top or the foot. Nothing is scaled or stretched. The dial t runs 0 (today's picture, exactly:
// fitOn = 0 skips the shader's add) → 1 (full fan-out), linear: each pool slides in a straight line.
// Only the detail image (slot 1, theme 1, tank 2); cards, orbs and the pinned scrolled band always get fitOn = 0.
import Foundation
import simd

enum GoodFlowFrameFit {
    private static let YO: [Double] = [0.05, -0.38, 0.42, -0.02, 0.68, -0.7]

    /// Works out `lay[i]` and `fitOn` from the uniforms already set (pool table, entry, dials, res, zoom, ctr, rot).
    static func apply(_ u: inout GFUniforms, fit t0: Double, margin: Double = 0.65, pitch: Double = 1.5) {
        let lay = offsets(u, fit: t0, margin: margin, pitch: pitch)
        let any = lay.contains { abs($0.x) > 0 || abs($0.y) > 0 }
        let l4 = lay.map { SIMD4<Float>(Float($0.x), Float($0.y), 0, 0) }
        u.lay = (l4[0], l4[1], l4[2], l4[3], l4[4], l4[5])
        u.fitOn = any ? 1 : 0
    }

    /// The six pools' centre offsets in field (q) space for dial `t0`. All zeros when there is nothing to do.
    /// `margin` and `pitch` = the page's hidden values `fitMargin` (0.65) and `fitPitch` (1.5).
    static func offsets(_ u: GFUniforms, fit t0: Double, margin: Double = 0.65, pitch: Double = 1.5) -> [SIMD2<Double>] {
        let zero = [SIMD2<Double>](repeating: .zero, count: 6)
        let t = min(max(t0, 0), 1)
        guard t > 0, u.slot == 1, u.theme == 1, u.tank == 2 else { return zero }
        // 1 · constants
        let R = 0.8
        let r0 = 0.25 + (0.8 - 0.25) * Double(u.size)
        let st = 1 + 3.2 * Double(u.stretch)
        let L = 1.3 * r0 * st * R
        let m = margin * L, P = pitch * L, S0 = 1.15 * R
        // 2 · the frame in p units (1 = half the band's short side at zoom 1)
        let res = SIMD2<Double>(Double(u.res.x), Double(u.res.y))
        let hm = 0.5 * min(res.x, res.y) * Double(u.zoom)
        guard hm > 0 else { return zero }
        let H = 0.5 * res / hm
        let o = SIMD2<Double>(Double(u.ctr.x), Double(u.ctr.y)) / hm
        let li = res.x >= res.y ? 0 : 1, si = 1 - li          // long / short axis index
        let HL = H[li] + o[li], HR = H[li] - o[li]            // room on the negative / positive side of the long axis
        let Hs = H[si] - abs(o[si])
        // 3 · natural centres in frame space (the inverse of the shader's q line)
        let ang = Double(u.light) + Double(u.rot), ca = cos(ang), sa = sin(ang)
        let ph = [u.pool.0, u.pool.1, u.pool.2, u.pool.3, u.pool.4, u.pool.5]
        var Pf: [SIMD2<Double>] = []
        for i in 0..<6 {
            let spanX: Double = i == 0 ? 0.7 : 2.3
            let cx: Double = (Double(ph[i].x) - 0.5) * spanX
            let cy: Double = YO[i] * 0.85 + (Double(ph[i].y) - 0.5) * 0.3
            let px: Double = ca * cx - sa * cy, py: Double = sa * cx + ca * cy
            Pf.append(SIMD2(R * px, R * py))
        }
        // 4 · active pools (the shader's weights; tank is 2 here, so pool 0's weight has no tank factor)
        let parts = Double(u.parts), bodyl = Double(u.bodyl)
        var w = [Double](repeating: 0, count: 6)
        w[0] = min(bodyl * 1.3, 1); w[1] = 1
        for i in 2..<6 { w[i] = min(max(parts - Double(i - 1), 0), 1) }
        let colour = (1..<6).filter { w[$0] > 0 }
        let n = colour.count
        let nEff = colour.reduce(0) { $0 + w[$1] }
        let ranked = colour.sorted { Pf[$0][li] < Pf[$1][li] }
        var slot = [Double](repeating: 0, count: 6)
        for (k, i) in ranked.enumerated() { slot[i] = n > 1 ? -1 + 2 * Double(k) / Double(n - 1) : 0 }
        // 5 · fan-out per side
        let Ecap = max(nEff - 1, 0) * P / 2
        let EL = min(max(HL - m - S0, 0), Ecap), ER = min(max(HR - m - S0, 0), Ecap)
        // 6 · pull-in (only bites above zoom 1)
        let active = (0..<6).filter { w[$0] > 0 }
        let Xmax = active.map { abs(Pf[$0][li]) }.max() ?? 0
        let Ymax = active.map { abs(Pf[$0][si]) }.max() ?? 0
        let kx = Xmax > 0 ? min(1, (min(HL, HR) + 0.1) / Xmax) : 1
        let ky = Ymax > 0 ? min(1, (Hs + 0.1) / Ymax) : 1
        // 7 · targets, the dial, back to field space
        var out = zero
        for i in active {
            let s = slot[i]
            let D = i == 0 ? 0 : s * (s < 0 ? EL : ER)
            var target = Pf[i]
            target[li] = Pf[i][li] * kx + D
            target[si] = Pf[i][si] * ky
            let d = t * (target - Pf[i])
            out[i] = SIMD2(ca * d.x + sa * d.y, -sa * d.x + ca * d.y) / R
        }
        return out
    }
}
