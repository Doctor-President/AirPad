import UIKit
import simd

/// 2d · stage 3 · 3.0 — the wells' field, built the one way both Maps draw it (design `sweep-2d/stage3-design.md` §2a).
/// Moved TEXTUALLY out of `CorpusPhysicsScene` (`updateGridWarp`'s packing, `massReferenceRadii`, `buildWarpField`): the
/// 48 orbs whose influence circles sit nearest the screen's centre, each weighted membership × mass × title fade, summed
/// into a 40 × 80 RGBA8 field (RG = the pull, 0.5-biased, full-scale `massRange`; B = the dark ripple value).
/// Pure: the model's places, drawn scales, on-screen sizes and title fades, the camera and the view size in; the packed
/// set and the bytes out. Today's scene calls it where it always did (before the frame's grow and push-apart, with its
/// dirty-tracking); the new Map calls it after the frame's step (3.1).
@MainActor
enum MapWellsField {
    typealias Tuning = CorpusPhysicsScene.GridWarpTuning
    nonisolated static let width = 40, height = 80

    /// One frame's packed set and the values the field and the grid shader are built from.
    struct Packed {
        /// Screen place (0…1, y up), weight (membership × mass × title fade), reach (px). At most `maxWarpOrbs`.
        var orbs: [(sx: Double, sy: Double, w: Double, reach: Double)] = []
        var maxW = 0.0
        var titlesVisible = 0
        var strengthEff = 0.0, massRange = 1.0, refScreen = 0.0, refLinear = 0.0, refMass = 0.0, ramp = 1.0
        var influence = 0.0, exponent = 1.0, reachUnits = 0.0, depth = 0.0, reachCeiling = 0.0, cs = 1.0
        var viewW = 0.0, viewH = 0.0
        /// OFF when the warp would contribute nothing — depth 0, OR fully zoomed out (no title visible → every weight 0).
        var drawn: Bool { depth > 0.0001 && maxW > 0.002 }
    }

    /// The reach dial (orb radii): the dark Map's tuning (the TestFlight tuner's "Reach"), the baked value on light.
    static func reachUnits(isLight: Bool, tuning: MapDarkTuning?) -> Double {
        var reachUnits = Tuning.reachOrbRadii             // ORB RADII
        if !isLight, let m = tuning { reachUnits = m.shrinkReach }   // live-40 — tuner reach (dark)
        return reachUnits
    }

    /// The 48-set. `present` = the orbs this Map draws (today's: those with a sprite; nil = every library orb), `count`
    /// = how many (the mass reference's divisor and cache key).
    static func pack(model: MapModel, viewW: Double, viewH: Double, isLight: Bool, reachUnits: Double,
                     present: ((String) -> Bool)?, count presentCount: Int) -> Packed {
        let cameraScale = model.camera.scale, camPos = model.camera.position
        let cs = Double(cameraScale)

        // ── ORB-UNIT BASIS (2026-09-14) ───────────────────────────────────────────────────────────
        // Reach and depth are dialled in ORB UNITS, converted to px per frame from each orb's ACTUAL
        // on-screen size. The old pixel values were anchored at cs = 1, so the look held at exactly one
        // zoom; three compensator dials (zoomWiden/zoomTighten/massReach) tried to patch that and each
        // was inert on one side of cs = 1. In orb units "distortion scales with the orb" is true BY
        // CONSTRUCTION at every zoom. Everything the shader consumes is still PIXELS: u_viewport_size
        // and the screenDist rank key live in the same point space applyOrbScales measures in, so there
        // is NO unit conversion — reach (orb-radii × on-screen radius) is already px.
        let ramp = max(Double(MapLens.zoomRampScale(cameraScale)), 0.0001)
        let influence = min(1, max(0, Tuning.massInfluence(isLight: isLight)))
        let exponent = max(0.1, Tuning.massLaw)
        let massCeil = Double(BackgroundGridNode.warpMassCeiling)
        let massRange = BackgroundGridNode.warpMassRange(influence: influence)
        let refs = massReferenceRadii(model: model, exponent: exponent, count: presentCount)
        // Corpus-average orb's on-screen RADIUS (px). refs.linear is a resting world radius (it already
        // folds in restingScale), so a resting orb draws at refs.linear × ramp / cs — the same formula
        // applyOrbScales uses per orb (onScreen ÷ 2), for the mean. This is the encode base.
        let refScreen = refs.linear * ramp / cs
        // DEFENSIVE CEILING on a single orb's reach. `build` early-exits per texel with
        // `dist > o.reach`, which is what keeps its cost bounded; reach in ORB UNITS grows with the
        // orb's on-screen size, so zoomed close enough one orb's ring can cover the whole viewport
        // and that early-exit stops firing — every texel then sums every orb. A ring wider than half
        // the screen diagonal adds nothing visible, so capping there restores the exit without
        // touching the look. INERT at normal zooms (see the byte-identical check in the report).
        let reachCeiling = 0.5 * (viewW * viewW + viewH * viewH).squareRoot()
        let depth = Tuning.depthOrbRadii                  // fraction of an orb radius
        let strengthEff = depth * refScreen                      // px — global displacement depth; per-orb
                                                                 //      depth-dependence rides mass, as before

        // ── MASS (unchanged) — an orb dents in proportion to its AMPLIFIED radius. Zoom-invariant via
        // ÷ ramp; frame-invariant references so an orb's mass can't change because another orb moved.
        var scored: [(key: Double, sx: Double, sy: Double, mass: Double, reach: Double, fade: Double)] = []
        scored.reserveCapacity(presentCount)
        var titlesVisible = 0
        let wellLib = model.library, wellOrbs = model.orbs   // 2d · 1.9 — places and drawn scales from the model
        // 2d · stage 1 review fix — the sizes and fades by slot, read once (the `nodeOnScreenDiameter` / `nodeTitleLodFade`
        // views build a column view, a copy of the whole library, on every lookup: two per orb per moving frame).
        let wellOnScreen = wellOrbs.onScreenDiameter, wellFade = wellOrbs.titleFade
        for (slot, id) in wellLib.ids.enumerated() {   // 2d · 1.1 — fixed order (the field sums the packed orbs in it)
            if let present, !present(id) { continue }
            // ONE derivation of on-screen size: read what applyOrbScales already measured (DIAMETER,
            // pt) from the cache — never recompute intrinsic × xScale / cs here (the two would drift).
            // A node not yet measured this launch is simply skipped for this frame.
            guard let onScreen = wellOnScreen[slot] else { continue }
            let orbScreen = Double(onScreen) / 2                 // on-screen RADIUS, px
            // EASE-IN is PER ORB, tied to TITLE VISIBILITY: fade = the exact lodFade applyOrbScales
            // assigned to this orb's title (LensTuning.labelLOD … labelLOD×1.5 band — referenced, not
            // copied). An orb's pinch and its title appear together by construction. Fully zoomed out
            // every fade is 0 → every packed weight is 0 → the grid is exactly undistorted.
            let fade = wellFade[slot] ?? 0
            if fade > 0 { titlesVisible += 1 }
            // 2d · 1.9 — last frame's pushed place and drawn scale (`stored`: the Float the sprite holds), from the model
            let p = wellOrbs.placePoint(slot)
            let sx = 0.5 + Double((p.x - camPos.x) / cameraScale) / viewW
            let sy = 0.5 + Double((p.y - camPos.y) / cameraScale) / viewH
            let rWorld = Double(CGFloat(wellLib.radius[slot]) * CGFloat(MapOrbFrame.stored(wellOrbs.scale[slot]))) / ramp
            // MASS LAW: displacement ∝ r^exponent, mixed against 1.0 by the influence dial (0 = uniform).
            let mass = min(massCeil, (1 - influence) + influence * pow(rWorld / refs.mass, exponent))
            // REACH in orb radii → px off THIS orb's live on-screen radius (annulus included). Wider for
            // a bigger orb by construction — this is what the retired warpMassReach dial approximated.
            let reach = min(reachUnits * orbScreen, reachCeiling)
            // RANK by the influence circle's distance from centre so a far-reaching big orb isn't
            // evicted from the 48-set by a nearer small one.
            let screenDist = Double(hypot(p.x - camPos.x, p.y - camPos.y)) / cs
            scored.append((screenDist - reach, sx, sy, mass, reach, fade))
        }
        scored.sort { $0.key < $1.key }
        let n = BackgroundGridNode.maxWarpOrbs
        // MEMBERSHIP WEIGHT: fade each orb's contribution to 0 over the last ~25% of the nearest-48 set
        // so an orb crossing the set boundary does so at ~0 weight → no pop.
        func membership(_ i: Int) -> Double { 1 - smoothstepD(0.75, 1.0, Double(i) / Double(n)) }
        var packed: [(sx: Double, sy: Double, w: Double, reach: Double)] = []
        packed.reserveCapacity(n)
        var maxW = 0.0
        for (i, e) in scored.prefix(n).enumerated() {
            // PER-ORB EASE folds into the weight: w = membership × mass × title-fade.
            let w = membership(i) * e.mass * e.fade
            maxW = max(maxW, w)
            packed.append((e.sx, e.sy, w, e.reach))
        }
        var out = Packed()
        out.orbs = packed; out.maxW = maxW; out.titlesVisible = titlesVisible
        out.strengthEff = strengthEff; out.massRange = massRange; out.refScreen = refScreen
        out.refLinear = refs.linear; out.refMass = refs.mass; out.ramp = ramp; out.influence = influence
        out.exponent = exponent; out.reachUnits = reachUnits; out.depth = depth; out.reachCeiling = reachCeiling
        out.cs = cs; out.viewW = viewW; out.viewH = viewH
        return out
    }

    /// The two corpus-wide reference radii the grid-warp mass normalises against (world units).
    ///
    /// `linear` = the plain mean resting radius, used for the REACH widening (which must not move
    /// when the mass law changes). `mass` = the power mean `(mean rᵉ)^(1/e)`, chosen so that the
    /// MEAN MASS over the resting corpus is exactly 1 whatever the exponent — switching the law
    /// between linear and area then redistributes weight between big and small orbs WITHOUT
    /// changing the overall gain, so T's already-dialled Strength keeps its meaning and the A/B
    /// compares one thing at a time.
    ///
    /// Cached on (node count, exponent) in the model's library and invalidated by a sync. It must NOT
    /// vary per frame, or an orb's mass would change because another orb moved — which is the
    /// invisible driver this whole change exists to remove.
    static func massReferenceRadii(model: MapModel, exponent: Double, count presentCount: Int) -> (linear: Double, mass: Double) {
        if let c = model.library.meanRestingRadius, c.count == presentCount, c.exponent == exponent {
            return (c.linear, c.mass)
        }
        let lib = model.library
        let nodeRadii = lib.targetRadii, nodeIntrinsicRadii = lib.radii
        var sum = 0.0, sumPow = 0.0
        for id in lib.ids {   // 2d · 1.1 — fixed order (a Double sum)
            let r = Double(nodeRadii[id] ?? nodeIntrinsicRadii[id] ?? 30)
            sum += r; sumPow += pow(r, exponent)
        }
        let n = Double(max(presentCount, 1))
        let linear = presentCount == 0 ? 30 : max(1, sum / n)
        let mass = presentCount == 0 ? 30 : max(1, pow(sumPow / n, 1 / exponent))
        model.cacheMeanRestingRadius((presentCount, exponent, linear, mass))
        return (linear, mass)
    }

    /// B — CPU-build a low-res signed AWAY-pull field (rg = 0.5-biased). Same sign as A (converge).
    /// Cost O(texels × orbs), done ONCE/frame → the grid's per-fragment cost is constant at any count.
    /// `orbs.w` already carries membership × mass and `orbs.reach` is that orb's own mass-widened
    /// reach, so B and C agree with A. This is the ONLY consumer for modes B/C, and it works in full
    /// Double precision — the 8-bit squeeze happens once, at the encode below.
    nonisolated static func build(orbs: [(sx: Double, sy: Double, w: Double, reach: Double)],
                                  falloff: Double, massRange: Double, viewW: Double, viewH: Double, isLight: Bool) -> [UInt8] {
        let fw = width, fh = height
        var bytes = [UInt8](repeating: 128, count: fw * fh * 4)   // 128 = 0.5 = no pull
        let invRange = 1 / max(massRange, 0.001)
        let compBaked = !isLight   // Brief AS — bake the ripple B channel only in dark
        let K = Double(MapCompTuning.rippleK)
        for j in 0..<fh {
            let fy = (Double(j) + 0.5) / Double(fh)
            let fragPy = (fy - 0.5) * viewH
            for i in 0..<fw {
                let fx = (Double(i) + 0.5) / Double(fw)
                let fragPx = (fx - 0.5) * viewW
                var px = 0.0, py = 0.0
                for o in orbs where o.w > 0.001 {
                    let dx = fragPx - (o.sx - 0.5) * viewW      // FRAGMENT - orb, in PIXELS = AWAY (matches A)
                    let dy = fragPy - (o.sy - 0.5) * viewH
                    let dist = (dx * dx + dy * dy).squareRoot()  // real px, isotropic
                    if dist > o.reach || dist < 1e-3 { continue }
                    let f = pow(max(0, 1 - dist / o.reach), 1 + falloff * 4)
                    px += (dx / dist) * f * o.w; py += (dy / dist) * f * o.w
                }
                // Encode against the same full-scale the shader decodes with. At influence 0 the
                // range is 1 and this is the pre-mass encoding byte-for-byte; at influence 1 it is
                // the mass ceiling, which is what stops a heavy orb's dimple CLIPPING flat at its
                // core (the pre-mass field already saturated at 1.0 directly under an orb).
                let ex = min(1, max(-1, px * invRange)), ey = min(1, max(-1, py * invRange))
                let b = (j * fw + i) * 4
                bytes[b] = UInt8((0.5 + ex * 0.5) * 255)
                bytes[b + 1] = UInt8((0.5 + ey * 0.5) * 255)
                if compBaked {
                    // Brief AS (AR1) — bake the RIPPLE layer value R into the B channel (DARK only) at FULL
                    // CPU precision (‖warp‖/K → invert → AE Levels gamma). The shader reads this single
                    // linear-filtered channel → no in-shader ^8.33 on an 8-bit field → no stepping.
                    let magN = (ex * ex + ey * ey).squareRoot()
                    let u = min(1, max(0, magN * massRange / K))
                    let R = pow(1 - u, 1 / max(Double(MapCompTuning.rippleGamma), 0.001))
                    bytes[b + 2] = UInt8(min(255, max(0, R * 255)))
                }
            }
        }
        return bytes
    }

    /// Double smoothstep (the shader has one; the scene didn't).
    nonisolated static func smoothstepD(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - e0) / max(e1 - e0, 1e-6))); return t * t * (3 - 2 * t)
    }
}
