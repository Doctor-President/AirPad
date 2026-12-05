import UIKit
import simd

/// 2d · stage 5 · 5.0 — what decides the drawn Map look and its numbers, the one way both Maps read it (design
/// `sweep-2d/stage5-design.md` §2a). Moved TEXTUALLY out of `CorpusPhysicsScene` (`mapTuning`'s body, `applyMapLook`'s
/// drawn look / mode / light opacity / `u_gl_look`, `syncGlassOrbs`' highlight + arcs, `lensLattice`, `study2Kind`,
/// `buildStudyFamilies`, `studyStops`, the Aura / Wash / study-2 uniform matrices, `groundRebuildVariant`'s rule,
/// `lightGlassExtras`). Pure: the tuning, the appearance and the values the scene read from its own uniforms in; the
/// numbers out. Today's scene calls these where its code was (same call order, same style keys); the DEBUG `[STRENGTH]`
/// log stays in the scene's `mapTuning` wrapper (the drivers' Today / New tell). The new Map calls the same functions.
/// 2d · stage 7 · 7.1 — Glass's tilt state (was today's `smoothedGlassTilt`, `drawnGlassHC` / `AD`, `drawnLightGlassOff`,
/// `maxOrbDiameterKey`, `maxOrbOnScreenPt`): what the shader was last given, and the drifting light. One per Map.
struct MapGlassTilt {
    var smoothed = SIMD2<Float>(0, 0)   // live-41 — the drifting light
    var hc = SIMD2<Float>(-0.16, 0.19)  // live-43 — what the shader was last given
    var ad = SIMD2<Float>(0, 1)
    var lightOff = SIMD2<Float>(0, 0)   // live-50 — the study's Light Glass (DEBUG `-MapStudyLightGlass`)
    private var maxOrbDiameterKey = SIMD2<Float>(-1, -1)
    private var maxOrbOnScreenPt: CGFloat = 0
    /// The largest on-screen orb in px, recomputed only when the zoom or the orb count changes (`diameters`: pt).
    mutating func largestPx(cameraScale: CGFloat, measured: Int, contentScale: CGFloat, diameters: () -> [CGFloat]) -> Float {
        let dk = SIMD2<Float>(Float(cameraScale), Float(measured))
        if dk != maxOrbDiameterKey { maxOrbDiameterKey = dk; maxOrbOnScreenPt = diameters().max() ?? 0 }
        return Float(maxOrbOnScreenPt * contentScale)
    }
}

@MainActor
enum MapLookInputs {

    // MARK: the tuning as drawn (was `mapTuning`)

    /// live-48 — the tuner's Map values AS DRAWN: thermal ≥ .critical → the orb look is Flat until the phone cools (the
    /// tuner keeps T's pick, nothing in the UI changes; the look returns by itself).
    /// pro-build — EVERY build: the baked values (T's final, `MapDarkTuning.today`; TestFlight / DEBUG: the tuner's when it is
    /// live), wearing the user's Map look (`MapLookChoice.effective`: a Pro look only with Pro; Flat otherwise).
    static func tuning() -> MapDarkTuning {
        #if DEBUG || TESTFLIGHT
        var m = AppearanceTuning.mapDark ?? MapDarkTuning.today
        #else
        var m = MapDarkTuning.today
        #endif
        m.orbLook = MapLookChoice.effective
        if MapHeatGuard.shared.critical { m.orbLook = .flat }
        // 1.1-B — the Pro-edited dark ground + dots (a gradient's middle stands in where one colour is needed).
        if let o = MapGround.override(light: false) {
            m.ground = TunerHSL(hex: CorpusPhysicsScene.hex6(o.meanRGB)); m.dot = TunerHSL(hex: o.dotShown); m.dotOpacity = o.dotOpacity
        }
        m.applyStrength(MapLookStrength.effective(m.orbLook))   // 1.1-B — the Pro look's Subtle / Medium / Strong
        #if PHONEBENCH
        if benchTiltLight { m.glass.tiltLight = true }
        #endif
        return m
    }
    #if PHONEBENCH
    /// 2d · stage 7 · 7.6 — the Map Bench has no tuner (no TESTFLIGHT), and Glass's "Tilt light" is off by default (live-43) and
    /// switched only in the tuner: `-MapBenchTiltLight YES` turns it on for both Maps (the one shared switch), so T's tilt step in
    /// the phone touch can see the light follow the phone. Compiled only into the bench.
    static let benchTiltLight: Bool = {
        let on = UserDefaults.standard.bool(forKey: "MapBenchTiltLight")
        if on { NSLog("[PhoneBench] tiltLight on (-MapBenchTiltLight)") }
        return on
    }()
    #endif

    // MARK: the look as drawn (was in `applyMapLook`)

    /// live-43 — Fresnel, Glass and (live-45-B) Aura are dark-only: the light Map draws Flat for them (Aura → Wash, below).
    static func drawn(_ m: MapDarkTuning, light: Bool, auraOnLight: Bool = CorpusPhysicsScene.auraOnLightDebug) -> MapOrbLook {
        (light && !m.orbLook.bothGrounds && !(m.orbLook.drawsWashOnLight && auraOnLight)) ? .flat : m.orbLook
    }
    /// live-46 / 47 — the Pro looks (Aura, Eclipse) on the light Map are Wash.
    static func washOn(_ m: MapDarkTuning, light: Bool, auraOnLight: Bool = CorpusPhysicsScene.auraOnLightDebug) -> Bool {
        light && m.orbLook.drawsWashOnLight && !auraOnLight
    }
    /// The orb shader's branch (`u_fr_on`): Fresnel 1, Glass 2, Outline 3, else 0 (Flat).
    static func orbMode(_ look: MapOrbLook) -> Float {
        look == .fresnel ? 1 : look == .glass ? 2 : look == .outline ? 3 : 0
    }
    /// The light Map draws its orbs at 70% (Brief AW); the Outline's own opacities replace that.
    /// live-50b: Glass carries its own transmittance on the light Map too → full opacity, as on dark.
    static func lightOrbOpacity(_ look: MapOrbLook) -> Float {
        (look == .outline || look == .glass) ? 1 : MapCompTuning.orbOpacity
    }
    /// `u_gl_look` cols 0–1 for the drawn look (cols 2–3 for Glass are `glassHighlight`'s); `lk` = the value it had.
    static func lookCols01(_ lk0: simd_float4x4, look: MapOrbLook, m: MapDarkTuning, light: Bool) -> simd_float4x4 {
        var lk = lk0
        switch look {
        case .fresnel:
            let f = m.fresnel
            lk.columns.0 = vector_float4(Float(f.bodyTint), Float(f.bodyDarkness), Float(f.rimBrightness), Float(f.rimWidth))
            lk.columns.1 = vector_float4(Float(f.rimPower), Float(f.rimIntensity), Float(f.innerGlow), Float(f.highlight))
        case .glass:   // cols 2 (highlight) + the arcs are syncGlassOrbs'
            let g = m.glassFor(light: light)   // live-50c: each Map's own values
            lk.columns.0 = vector_float4(Float(g.caustic), Float(g.causticSize), Float(g.causticColour), Float(g.tint))   // live-52
            lk.columns.1 = vector_float4(Float(g.brightness), Float(g.edge), Float(g.innerShadow), Float(g.dispersion))
        case .outline:
            let o = m.outline
            lk.columns.0 = vector_float4(Float(o.ringWidth), Float(light ? o.ringOpacityLight : o.ringOpacityDark),
                                         Float(o.fillOpacity), 0)
        case .flat, .aura, .eclipse, .riso, .gradient: break
        }
        return lk
    }

    // MARK: Glass's light (was in `syncGlassOrbs`)

    /// `u_gl_look` cols 2–3: the highlight (size, intensity, centre `hc`) and the window + lens.
    static func glassHighlight(_ look0: simd_float4x4, gv: GlassLook, hc: SIMD2<Float>) -> simd_float4x4 {
        var look = look0
        look.columns.2 = vector_float4(Float(gv.highlightSize), Float(gv.highlightIntensity), hc.x, hc.y)
        look.columns.3 = vector_float4(Float(gv.window), Float(gv.windowSize), Float(gv.windowSharpness), Float(gv.lens))   // live-52
        return look
    }
    /// 2d · stage 7 · 7.1 — the tilt Glass's light reads (moved TEXTUALLY out of today's `syncGlassOrbs`): the phone's, while
    /// `FlutedGlass.tiltRunning` ("Move with tilt" on, a motion sensor, not Low Power, not Reduce Motion), else zero. DEBUG:
    /// `MapGlassDebug.motion` is a stand-in sensor read through the same rule (the Simulator and the Mac have none:
    /// `motionAvailable` is the only term it skips; `lowPower` / `reduceMotion` may be overridden by the rows), and
    /// `MapGlassDebug.tilt` replaces the tilt outright (the stills).
    static func glassTiltInput() -> SIMD2<Float> {
        var tilt = FlutedGlass.shared.tiltRunning ? GlassMotion.shared.tilt : .zero
        #if DEBUG
        if let f = MapGlassDebug.motion {
            let g = FlutedGlass.shared
            let running = g.tiltOn && !(MapGlassDebug.lowPower ?? g.lowPower) && !(MapGlassDebug.reduceMotion ?? g.reduceMotion)
            tilt = running ? f : .zero
        }
        if let t = MapGlassDebug.tilt { tilt = t }
        #endif
        return tilt
    }
    /// 2d · stage 7 · 7.1 — Glass's light along the phone's tilt, one frame (moved TEXTUALLY out of today's `syncGlassOrbs`;
    /// both Maps call it once a frame while Glass is the look). live-41: "Tilt light" off → no tilt; otherwise the light DRIFTS
    /// toward the tilt (one-pole smoothing, time constant `tiltSmoothing`), × `tiltResponse` × 0.16. live-43: the drawn light
    /// (`hc`, `ad`; DEBUG `-MapStudyLightGlass`: the study's Light Glass offset) moves only by a VISIBLE step: Δ × the largest
    /// on-screen orb (px) > 0.5. Returns true on a visible step (the Map keeps awake at 30 fps while those come).
    /// `maxOrbPx`: the largest on-screen orb in px (`MapGlassTilt.largestPx`).
    static func glassTiltStep(_ s: inout MapGlassTilt, tilt t0: SIMD2<Float>, dt frameDT: TimeInterval, glass g: GlassLook,
                              lightStudy: Bool, maxOrbPx px: Float) -> Bool {
        var tilt = t0
        // live-41 — calmer light: "Tilt light" off → static; otherwise the light DRIFTS toward the tilt (one-pole smoothing,
        // time constant tiltSmoothing) instead of tracking it. One light direction for every orb.
        if !g.tiltLight { tilt = .zero }
        let tau = max(0.01, g.tiltSmoothing)
        let a = Float(1 - exp(-max(frameDT, 0) / tau))
        s.smoothed += (tilt - s.smoothed) * a
        let k = Float(g.tiltResponse) * 0.16
        let off = s.smoothed * k
        if lightStudy {
            // DEBUG A/B — the study's Light Glass: the glint + arcs lean with the same offset; syncStudy2 pushes u_s2b.
            // a visible step: Δoffset (radii) × the largest orb's radius in px
            if simd_distance(off, s.lightOff) * px / 2 > 0.5 { s.lightOff = off; return true }
            return false
        }
        var hc = SIMD2<Float>(-0.16 + off.x, 0.19 + off.y)
        let hl = simd_length(hc); if hl > 0.33 { hc *= 0.33 / hl }   // keep it on the bead
        let ad = simd_normalize(SIMD2<Float>(off.x * 4, 1 + off.y * 4))   // up, leaning with the (subtle) light
        let step = max(simd_distance(hc, s.hc), 0.5 * simd_distance(ad, s.ad)) * px   // rim = radius × Δangle
        if step > 0.5 {
            s.hc = hc; s.ad = ad
            return true
        }
        return false
    }
    /// `u_gl_arc`: the rim arcs (direction `ad`) and the lens lattice (`lensLattice`, zero when the lens is off).
    static func glassArc(_ g: GlassLook, ad: SIMD2<Float>, lens: (vector_float4, vector_float4)) -> simd_float4x4 {
        let (lensA, lensB) = g.lens > 0 ? lens : (vector_float4(0, 0, 0, 0), vector_float4(0, 0, 0, 0))
        return simd_float4x4(columns: (
            vector_float4(Float(g.topArc), Float(g.bottomArc), Float(g.arcSpan * .pi / 360), Float(g.arcThickness)),
            vector_float4(Float(g.arcSoftness), ad.x, ad.y, Float(g.dim)),
            lensA, lensB))
    }
    /// live-52 — the lens dots' lattice from the grid's own values: (magnification, the finer active level's on-screen
    /// spacing pt, the dot radius pt, its opacity) and (dot rgb, the 5× coarser level's opacity) — the grid's levelOpacity
    /// over its three nested levels, the two most visible ones. Changes only with the zoom.
    /// `cameraScale`, `period1`, `ratio`, `dotOpacity`, `dotRadiusPt`, `dotRGB` = the grid's `u_camera_scale`, `u_period1`,
    /// `u_ratio`, `u_dot_opacity`, `u_dot_base_px`, `u_dot_color`.
    static func lensLattice(magnification: Double, cameraScale: Float, period1 p1: Float, ratio: Float, dotOpacity base: Float,
                            dotRadiusPt rPt: Float, dotRGB rgb: vector_float3) -> (vector_float4, vector_float4) {
        let cs = max(cameraScale, 0.0001)
        func op(_ period: Float) -> Float { max(0, min(1, 1 - abs(log2(period / cs / 60)) * 0.3)) }
        let levels = [p1 / ratio, p1, p1 * ratio]
        let fine = op(levels[0]) >= op(levels[2]) ? 0 : 1   // the finer of the two most visible levels
        return (vector_float4(Float(magnification), levels[fine] / cs, rPt, op(levels[fine]) * base),
                vector_float4(rgb.x, rgb.y, rgb.z, op(levels[fine + 1]) * base))
    }

    // MARK: the study looks (Aura, Wash, Riso, Gradient; Light Glass DEBUG)

    /// Which v7 look the orbs wear now (nil = none): Glass on the light Map = Light Glass; Riso / Gradient on both.
    static func study2Kind(_ m: MapDarkTuning, light: Bool,
                           lightGlassDebug: Bool = CorpusPhysicsScene.studyLightGlassDebug) -> CorpusPhysicsScene.Study2Kind? {
        switch m.orbLook {
        case .glass: return light && lightGlassDebug ? .lightGlass : nil   // live-50b: Glass is ONE model on both Maps
        case .riso: return .riso
        case .gradient: return .gradient
        default: return nil
        }
    }
    /// The ground a study look composites over: the light Map's (`lightGroundRGB`), the dark field otherwise.
    static func studyGround(_ m: MapDarkTuning, light: Bool) -> vector_float3 {
        light ? CorpusPhysicsScene.lightGroundRGB : TunerHSL(hex: m.fieldHex).simd
    }

    /// Territory → family ONE-TO-ONE by hue (OrbStudyPalettes.assign: both sorted by hue, the placement with the least total
    /// hue distance); an orb outside every territory takes the family nearest its own Map colour's hue. A territory's hue
    /// = the OKLCH hue of its colour. `ids` in the caller's order; `slot(id)` = the orb's territory slot (nil = none, or no
    /// node); `hue(id)` = the OKLCH hue (0–360) of the orb's Map colour (nil = no node).
    static func families(ids: [String], slot: (String) -> Int?, hue: (String) -> Double?)
        -> (families: [String: Int], terrHue: [Int: Double], assign: [Int: Int], loose: Int) {
        var terrHue: [Int: Double] = [:]
        var nodeTerr: [String: Int] = [:]
        for id in ids {
            guard let slot = slot(id) else { continue }
            nodeTerr[id] = slot
            if terrHue[slot] == nil { terrHue[slot] = hue(id) ?? 0 }
        }
        let fam = OrbStudyPalettes.assign(territoryHues: terrHue)
        var out: [String: Int] = [:]
        var loose = 0
        for id in ids {
            if let f = nodeTerr[id].flatMap({ fam[$0] }) { out[id] = f; continue }
            loose += 1
            let h = hue(id) ?? 0
            out[id] = OrbStudyPalettes.nearest(hue: h)
        }
        return (out, terrHue, fam, loose)
    }
    /// An orb's study seed (the shaders' a_au_a.w).
    static func seed(_ nodeID: String) -> Float { Float(MapSyncRules.stableHash(nodeID) % 10_000) / 10_000 }
    /// An orb's study stops a, b, c + rim; `sorted` (Eclipse, Riso, Gradient) orders a, b, c by luma, dark → light, as the
    /// study does.
    static func stops(family: Int, seed: Float, sorted: Bool)
        -> (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, r: SIMD3<Float>, seed: Float) {
        let f = OrbStudyPalettes.families[family]
        var st = [f.a, f.b, f.c]
        if sorted { st.sort { OrbStudyPalettes.lum($0) < OrbStudyPalettes.lum($1) } }
        return (st[0], st[1], st[2], f.r, seed)
    }

    /// Aura / Eclipse's `u_au` (was in `syncAura`).
    static func auraU(_ v: any StudyOrbLook, eclipse: Bool, eclipseArc: Float, lodAll: Bool, contentScale: CGFloat,
                      lodRadiusPt: Double, ground: vector_float3) -> simd_float4x4 {
        simd_float4x4(columns: (
            vector_float4(Float(v.spread), Float(v.warp), Float(v.softness), Float(v.haloReach)),
            vector_float4(Float(v.rim), Float(v.fringe), Float(v.grain), eclipse ? 1 : 0),
            vector_float4(lodAll ? 1 : 0, Float(contentScale), v.drift ? 1 : 0,
                          Float(lodRadiusPt)),
            vector_float4(ground.x, ground.y, ground.z, eclipse ? eclipseArc : 1)))   // live-51: col 3.w = Eclipse's arc
    }
    /// Wash's `u_wa` (was in `syncWash`). 1.0r S1e: col 3 = the ground (`bg` of the shared ground code).
    static func washU(_ w: WashLook, lodAll: Bool, contentScale: CGFloat, lodRadiusPt: Double, ground lg: vector_float3) -> simd_float4x4 {
        simd_float4x4(columns: (
            vector_float4(Float(w.spread), Float(w.warp), Float(w.softness), Float(w.bleed)),
            vector_float4(Float(w.pooling), Float(w.misregistration), Float(w.paper), 0),
            vector_float4(lodAll ? 1 : 0, Float(contentScale), 0, Float(lodRadiusPt)),
            vector_float4(lg.x, lg.y, lg.z, 0)))
    }
    /// Light Glass / Riso / Gradient's `u_s2` (was in `syncStudy2`).
    static func study2U(_ v: any StudyOrbLook, kind: CorpusPhysicsScene.Study2Kind, lodAll: Bool, contentScale: CGFloat,
                        light: Bool, lodRadiusPt: Double, ground: vector_float3) -> simd_float4x4 {
        let mode: Float = kind == .lightGlass ? 3 : kind == .riso ? 5 : 6
        return simd_float4x4(columns: (
            vector_float4(Float(v.spread), Float(v.warp), Float(v.softness), Float(v.haloReach)),
            vector_float4(Float(v.rim), Float(v.fringe), Float(v.grain), mode),
            vector_float4(lodAll ? 1 : 0, Float(contentScale), light ? 0 : 1,
                          Float(kind == .lightGlass ? lodRadiusPt : 0)),
            vector_float4(ground.x, ground.y, ground.z, 0)))
    }
    /// live-50 — Light Glass's dark-Glass controls for u_s2b. `tilt` = the drawn light offset (orb radii; zero = the study's
    /// light from straight above and its glint at (−0.38, 0.52)).
    static func lightGlassExtras(_ g: LightGlassLook, tilt: SIMD2<Float>) -> simd_float4x4 {
        let ld = simd_normalize(SIMD2<Float>(tilt.x * 4, 1 + tilt.y * 4))
        return simd_float4x4(columns: (
            vector_float4(Float(g.topArc), Float(g.bottomArc), Float(g.arcSpan * .pi / 360), Float(g.arcThickness)),
            vector_float4(Float(g.arcSoftness), ld.x, ld.y, Float(g.dispersion)),
            vector_float4(Float(1 / max(g.highlightSize * g.highlightSize, 0.0001)), Float(g.innerShadow), tilt.x, tilt.y),
            vector_float4(0, 0, 0, 0)))
    }
    /// 1.0r S1c — Riso's / Wash's ground variant for the grid as it draws now: the field is read when the ripple or the sheen
    /// draws; the sheen is computed only when it can move a pixel by more than 1.5 / 255 — it screens toward at most white ×
    /// its amount, so its largest change is (1 − the ground's darkest channel) × amount (#FFEEED: 1.08 / 255; #111115: 14 / 255).
    /// The values are the grid's `u_ripple_amt`, `u_sh`, `u_ground_color`, `u_ground2`, `u_grad_dir`, `u_warp_mode`.
    static func groundVariant(rippleAmount: Float, sh: SIMD4<Float>, ground: SIMD3<Float>, ground2: SIMD3<Float>,
                              gradientDir: SIMD2<Float>, warpMode: Float) -> CorpusPhysicsScene.GroundVariant {
        let ripple = rippleAmount > 0
        var lo = ground.min()
        let gradient = simd_length_squared(gradientDir) > 0
        if gradient { lo = min(lo, ground2.min()) }
        let sheen = sh.x > 0 && warpMode > 2.5 && (1 - lo) * sh.x * 255 > 1.5
        return CorpusPhysicsScene.GroundVariant(field: ripple || sheen, sheen: sheen, gradient: gradient)
    }
}

/// 2d · stage 5 · 5.0 — the title ink per look (1.1-A (4): ONE rule for every look × palette × Map), moved TEXTUALLY out of
/// `CorpusPhysicsScene` (`TitleLook`, `drawnTitleLook`, `titleGround`, `titleInks`, `titleSamples`, `titleInkReadsGround`).
@MainActor
enum MapTitleInk {
    /// The look as DRAWN under a title on a Map (applyMapLook's choice: the light Map draws Flat for Fresnel and Wash for
    /// Aura / Eclipse; Light Glass only under the DEBUG `-MapStudyLightGlass` A/B).
    enum TitleLook: String, CaseIterable { case flat, fresnel, glass, aura, eclipse, wash, outline, riso, gradient, lightGlass }
    static func drawnTitleLook(_ look: MapOrbLook, light: Bool) -> TitleLook {
        switch look {
        case .flat: return .flat
        case .fresnel: return light ? .flat : .fresnel
        case .glass: return light && CorpusPhysicsScene.studyLightGlassDebug ? .lightGlass : .glass
        case .aura: return light && !CorpusPhysicsScene.auraOnLightDebug ? .wash : .aura
        case .eclipse: return light && !CorpusPhysicsScene.auraOnLightDebug ? .wash : .eclipse
        case .outline: return .outline
        case .riso: return .riso
        case .gradient: return .gradient
        }
    }

    /// The ground under the titles — an explicit INPUT to the ink rule (1.1-B's custom backgrounds plug in here): the light
    /// Map's #FFEEED; on the dark Map the field the grid draws next to an orb (the ground with the ambient ripple at zero,
    /// = the colour the Pro-look shaders composite over).
    /// 1.1-B: the Pro-edited ground plugs in here; with a gradient, the ground at the title's place on screen (`offset`, pt
    /// from the screen's centre, y up — the study's `groundAt`), or the gradient's middle when the place isn't known.
    static func titleGround(_ m: MapDarkTuning, light: Bool, offset: SIMD2<Float>? = nil,
                            viewport: SIMD2<Float> = SIMD2(440, 956)) -> SIMD3<Float> {
        if let g = MapGround.override(light: light) {
            let c = offset.map { g.ground(atOffset: $0, viewport: viewport) } ?? g.meanRGB
            return light ? c : c * Float(1 - m.ambientAmount)   // dark: the field next to an orb (= m.fieldHex's mix)
        }
        return light ? CorpusPhysicsScene.rgb3(MapCompTuning.lightGroundHex) : TunerHSL(hex: m.fieldHex).simd
    }

    /// Each look's two candidate inks — the colours each look already used: the study's #F4F2F8 / #1B1A20 (Aura, Eclipse,
    /// Wash, Riso, Gradient), Flat / Outline's warm off-white / near-black, Fresnel / Glass's label colour vs near-black.
    static func titleInks(_ look: TitleLook, light: Bool, m: MapDarkTuning) -> TitleInkRule.Inks {
        switch look {
        case .flat, .outline: return TitleInkRule.legibleInks
        case .fresnel: return .init(light: m.fresnel.label.simd, dark: TitleInkRule.legibleInks.dark)
        case .glass: return .init(light: m.glassFor(light: light).label.simd, dark: TitleInkRule.legibleInks.dark)
        case .aura, .eclipse, .wash, .riso, .gradient: return TitleInkRule.studyInks
        case .lightGlass: let l = m.lightGlass.label.simd; return .init(light: l, dark: l)   // DEBUG A/B: its label colour, fixed
        }
    }

    /// What `look` draws under an orb's title on a Map (sRGB samples over `TitleInkRule.titleBox`): `fill` = the orb's Map
    /// colour (its territory slot's), `alpha` = its fill alpha (0.55 for a meta orb), `family` / `seed` = its study palette.
    static func titleSamples(_ look: TitleLook, light: Bool, fill: UIColor, alpha: Float, family: Int, seed: Float,
                             m: MapDarkTuning, ground g: SIMD3<Float>, box: [SIMD2<Float>] = TitleInkRule.titleBox) -> [SIMD3<Float>] {
        func c3(_ c: UIColor) -> SIMD3<Float> { let v = MapSyncRules.rgbaVec(c); return SIMD3(v.x, v.y, v.z) }
        let f = OrbStudyPalettes.families[min(max(family, 0), OrbStudyPalettes.families.count - 1)]
        func stops(sorted: Bool) -> TitleInkTwin.Stops {
            var st = [f.a, f.b, f.c]
            if sorted { st.sort { OrbStudyPalettes.lum($0) < OrbStudyPalettes.lum($1) } }
            return .init(a: st[0], b: st[1], c: st[2], r: f.r, seed: seed)
        }
        // the colour the orb shader starts from: dark = the sat/val boost; light = the AE translate + OKLCH palette
        let orbCol = light ? c3(MapCompTuning.lightOrbColor(fill)) : c3(MapTitleLayout.darkOrbBoost(fill))
        switch look {
        case .flat:
            if light { return TitleInkTwin.flatLight(orb: orbCol, opacity: MapCompTuning.orbOpacity * alpha, ground: g) }
            let s = TitleInkTwin.flatDark(fill: orbCol, glow: m.orbGlow.simd, glowOpacity: Float(m.orbGlowOpacity),
                                          glowSize: MapCompTuning.glowSizeRel, box: box)
            return alpha >= 1 ? s : s.map { $0 * alpha + g * (1 - alpha) }
        case .outline:   // the light Map's ring + fill are the territory colour itself
            return TitleInkTwin.outline(fill: light ? c3(fill) : orbCol, fillOpacity: Float(m.outline.fillOpacity) * alpha, ground: g)
        case .fresnel: return TitleInkTwin.fresnel(col: orbCol, ground: g, m.fresnel, box: box)
        case .glass: return TitleInkTwin.glass(col: orbCol, ground: g, m.glassFor(light: light), box: box)
        case .aura: return TitleInkTwin.studySamples(stops(sorted: false), spread: m.aura.spread, warp: m.aura.warp, rim: m.aura.rim, box: box)
        case .wash: return TitleInkTwin.studySamples(stops(sorted: false), spread: m.wash.spread, warp: m.wash.warp, rim: 0, washGround: g, box: box)
        case .eclipse: return TitleInkTwin.eclipse(stops(sorted: true), m.eclipse, box: box)
        case .riso: return TitleInkTwin.riso(stops(sorted: true), m.riso, dark: !light, ground: g, box: box)
        case .gradient: return TitleInkTwin.gradient(stops(sorted: true), m.gradient, box: box)
        case .lightGlass: return []
        }
    }

    /// Whether `titleSamples` reads the ground for this look (keep in step with it): Aura, Eclipse and Gradient sample the
    /// orb alone; the dark Flat orb only mixes the ground in at a meta orb's 0.55 alpha.
    static func titleInkReadsGround(_ look: TitleLook, light: Bool, isMeta: Bool) -> Bool {
        switch look {
        case .aura, .eclipse, .gradient, .lightGlass: return false
        case .flat: return light || isMeta
        case .fresnel, .glass, .wash, .outline, .riso: return true
        }
    }
}
