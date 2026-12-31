import UIKit
import SwiftUI
import Metal
import QuartzCore
import simd

// 2d · stage 2 · 2.3 — the new Map (design `sweep-2d/stage2-design.md` §2): a thin Metal renderer of the controller's
// model. `MapMetalRenderer` encodes one frame into ANY texture (the on-screen drawable, the offscreen stills and bench);
// `MapMetalView` is the UIView in the Map's slot: a `CAMetalLayer`, a `CADisplayLink` (120, common modes), the touches
// forwarded to the shared input and `MapPointerInput` attached. Its frame runs the controller's frame phases back to
// back in today's order (the scene's `update`, without its SpriteKit passes), uploads the orbs the model changed, then
// takes the drawable LAST (after all CPU work), encodes and presents. It draws what the model says: every orb at its
// `orbs.place`, `scale`, `alpha` (push-apart, growing and the card's fade come with it); no SpriteKit scene exists.
// Compiles on iOS and the Mac, Debug and Release; only the switch (`MapRendererChoice`) is gated.

/// GPU layouts (MapMetal.metal; all float4).
struct MMFrame {
    var view = SIMD4<Float>()     // view w, h (pt), camera x, y
    var cam = SIMD4<Float>()      // camera scale, px per pt, orb opacity, light (1) / dark (0)
    var ground = SIMD4<Float>()   // ground rgb, dot opacity
    var dot = SIMD4<Float>()      // dot rgb, dot radius (pt)
    var grid = SIMD4<Float>()     // dot period, ratio, LOD levels, 0
    // 2.4 — the Flat look's uniforms (today's orbSpriteShader's, same sources)
    var lt0 = SIMD4<Float>()      // LIGHT: hue shift (turns), sat ×, val add, focus
    var lt1 = SIMD4<Float>()      // LIGHT: OKLCH L offset, C ×, H rotate (rad), 0
    var lt2 = SIMD4<Float>()      // LIGHT: the orbs' ground rgb, 0
    var dk0 = SIMD4<Float>()      // DARK: sat ×, val ×, rim, rim width
    var dk1 = SIMD4<Float>()      // DARK: sphere, light dir x, y, spec
    var dk2 = SIMD4<Float>()      // DARK: spec size, glow, defocus val, defocus sat
    var dk3 = SIMD4<Float>()      // DARK: AE inner glow opacity, glow size, 0, 0
    var dk4 = SIMD4<Float>()      // DARK: AE inner glow rgb, 0
    // 2.5 — the hover ring and the region pills
    var ring = SIMD4<Float>()     // hover ring centre x, y (view pt), radius (pt), on
    var ringColor = SIMD4<Float>()// straight rgba
    var pillMat = SIMD4<Float>()  // the material's stand-in tint rgb, amount
    var pillTune = SIMD4<Float>() // the tuner's tint rgb, amount
    var pillInk = SIMD4<Float>()  // text rgb, opacity
    var pillMisc = SIMD4<Float>() // atlas distance range, atlas size, outline width (pt), blur (1) / flat (0)
    // 2d · stage 3 · 3.1 — the full ground (MapMetal.metal `mm_ground_f`)
    var ground2 = SIMD4<Float>()  // the gradient's second stop rgb, 0
    var wells = SIMD4<Float>()    // mode (0 | 3), strength (pt), sign, dot shrink
    var wells2 = SIMD4<Float>()   // mass range, ripple amount, gradient direction x, y (0, 0 = one colour)
    var ripple = SIMD4<Float>()   // ripple rgb, 0
    var sheen = SIMD4<Float>()    // amount (0 = off), softness, relief, colour
    var sheenL = SIMD4<Float>()   // light direction xyz, falloff near the wells
    var stills = SIMD4<Float>()   // 3.2 — a still slice's cover (orb diameters), the look's grain dial, 0, 0
    // 2d · stage 4 · 4.3 — the box (Cards' selection model on the Map): view pt; on when band.z > band.x
    var band = SIMD4<Float>()     // x0, y0, x1, y1 (view pt)
    var bandFill = SIMD4<Float>() // straight rgba
    var bandEdge = SIMD4<Float>() // straight rgba (1 pt inside the rectangle)
    // 2d · stage 5 · 5.2 — the look (today's orbSpriteShader `u_fr_on`, `u_ground_color`, `u_gl_look`, `u_gl_arc`)
    var look = SIMD4<Float>()     // mode (0 Flat · 2 Glass · 3 Outline), Glass's ground rgb
    var gl0 = SIMD4<Float>(), gl1 = SIMD4<Float>(), gl2 = SIMD4<Float>(), gl3 = SIMD4<Float>()   // u_gl_look's columns
    var ga0 = SIMD4<Float>(), ga1 = SIMD4<Float>(), ga2 = SIMD4<Float>(), ga3 = SIMD4<Float>()   // u_gl_arc's columns
}

/// 2d · stage 3 · 3.1 — what the new Map's ground draws this frame, read once per frame from the sources today's scene
/// pushes into its grid shader (`applyMapComp`, `applyMapDarkTuning`, the dots in `update`, `setSheen`): the Pro ground
/// (`MapGround.override`), the Gravity switch and the heat guard (`MapWells.active`), the sheen (`MapSheen.active`), the
/// dark Map tuning (`MapMetalRenderer.darkTuning`: the baked values; TestFlight / DEBUG the tuner's) and the palette.
/// Today's scene keeps its own pushes (they carry SpriteKit's ordering); this reads the same sources.
struct MapGroundInputs: Equatable {
    var ground: SIMD3<Float>
    /// The gradient's second stop and direction (y up, unit); nil = one colour.
    var gradient: (color2: SIMD3<Float>, dir: SIMD2<Float>)?
    var dot: SIMD3<Float>
    var dotOpacity: Float
    var rippleAmount: Float
    var rippleColor: SIMD3<Float>
    /// Gravity on and not stressed: the wells draw (mode 3); off → the dots stay on the lattice, the ripple still reads the field.
    var wellsActive: Bool
    var sheen: Bool
    var shrink: Float

    static func == (a: Self, b: Self) -> Bool {
        a.ground == b.ground && a.gradient?.color2 == b.gradient?.color2 && a.gradient?.dir == b.gradient?.dir && a.dot == b.dot
            && a.dotOpacity == b.dotOpacity && a.rippleAmount == b.rippleAmount && a.rippleColor == b.rippleColor
            && a.wellsActive == b.wellsActive && a.sheen == b.sheen && a.shrink == b.shrink
    }

    @MainActor static func current(isLight: Bool) -> MapGroundInputs {
        let ov = MapGround.override(light: isLight)
        let wellsActive = MapWells.active
        let sheen = MapSheen.active
        if isLight {
            // applyMapComp (light): the owned #FFEEED ground, no ripple; the dots: the Pro-edited ones, else the palette's.
            var dot = AppearancePalette.mapGridDotRGB(dark: false)
            var dotOpacity = AppearancePalette.mapGridDotOpacity(dark: false)
            if let o = ov { let c = o.dotShownRGB; dot = (c.x, c.y, c.z); dotOpacity = Float(o.dotOpacity) }
            return MapGroundInputs(ground: ov?.colorRGB ?? MapMetalRenderer.rgb(MapCompTuning.lightGroundHex),
                                   gradient: ov.flatMap { $0.gradient ? ($0.color2RGB, $0.direction) : nil },
                                   dot: SIMD3(dot.r, dot.g, dot.b), dotOpacity: dotOpacity, rippleAmount: 0, rippleColor: SIMD3(1, 1, 1),
                                   wellsActive: wellsActive, sheen: sheen,
                                   shrink: Float(CorpusPhysicsScene.GridWarpTuning.dotShrink(isLight: true)))
        }
        // Dark: the scene's `mapTuning` (the Pro-edited ground and dots ride in it), `applyMapDarkTuning`'s ground, ripple
        // and shrink, then the Pro ground's own colour and gradient (`setGround`).
        var m = MapMetalRenderer.darkTuning()
        if let o = ov {
            m.ground = TunerHSL(hex: CorpusPhysicsScene.hex6(o.meanRGB)); m.dot = TunerHSL(hex: o.dotShown); m.dotOpacity = o.dotOpacity
        }
        return MapGroundInputs(ground: ov?.colorRGB ?? m.ground.simd,
                               gradient: ov.flatMap { $0.gradient ? ($0.color2RGB, $0.direction) : nil },
                               dot: m.dot.simd, dotOpacity: Float(m.dotOpacity), rippleAmount: Float(m.ambientAmount),
                               rippleColor: m.ambient.simd, wellsActive: wellsActive, sheen: sheen, shrink: Float(m.effectiveShrink))
    }

    /// One colour for the layer's own ground (the mount colour): a gradient's middle.
    var meanGround: SIMD3<Float> { gradient.map { (ground + $0.color2) * 0.5 } ?? ground }
}

/// 2d · stage 3 · 3.1 — the wells' uniforms of the frame (today's `BackgroundGridNode.setWarp`): mode 0 = the dots on the
/// lattice (zoomed out, Gravity off, Low Power / heat), 3 = relocation C; strength in pt; the mass range the field encodes
/// against. The dot shrink rides the ground inputs (dark: the tuning's; light: 0.54).
struct MapWellsUniforms: Equatable {
    var mode: Float, strength: Float, sign: Float, massRange: Float
    static let off = MapWellsUniforms(mode: 0, strength: 0, sign: 1, massRange: 1)
}
/// 2.5 — one region pill (MapMetal.metal `MMPill`).
struct MMPill {
    var p0: SIMD4<Float>          // centre x, y (view pt), half width, half height
    var p1: SIMD4<Float>          // text alpha, material alpha, 0, 0
    var stroke: SIMD4<Float>      // outline rgb, opacity
}

/// 2d · 2.5 — the region pill's look for the new Map, from the same sources as today's SwiftUI `TerritoryLabelPill`
/// (CanvasView.swift): `RegionLabelPillMetrics`, the text opacity / outline / tint of its `look` (the TestFlight /
/// DEBUG dark tuner, else 0.95 text, the territory's colour at 0.95, 1.5 pt, no tint), the ink of the appearance
/// (`AppearancePalette.ink`: dark #FFFFFF, light #232A2E), bold caps tracked 1.5 pt, in the app's Font.
/// Not today's: the text is MSDF (the app Font's bold atlas where there is one: Source Serif 4, Lato; SF Pro → Lato,
/// New York → Source Serif 4), and `.ultraThinMaterial` (a system material with no app colour) is the blurred Map under a
/// tint (`materialTint`). Both are for T's eye (stage 3) and the stage-5 pixel gate.
enum MapPillStyle {
    static let tracking: CGFloat = 1.5
    /// The system material's stand-in over the blurred Map: tint (hex) and how much of it (amend k · k.3: `Blur.tint`).
    static func materialTint(light: Bool) -> (hex: String, amount: Float) { light ? ("FFFFFF", glass.tint) : ("1C1C20", glass.tint) }
    /// 2d · amend k · k.3 — the pills' glass in one place: `levels` = the dual-Kawase depth (down passes from the half-size
    /// copy; as many up, less one, back to ½), `offset` = the taps' offset in destination texels, `tint` = the material
    /// tint's amount. `before` is 2.5–6.4's (½ ¼ ⅛ ¼ ½, half a texel, 0.34); `shipped` is the candidate the pill self-test
    /// chose (amendk-log; the design: the smallest of A / B / C that passes its radius and legibility bars).
    struct Blur: Equatable {
        var levels: Int
        var offset: Float
        var tint: Float
        /// The chain's texture divisors of the target (levels 3: 2, 4, 8, 4, 2; levels 4: 2, 4, 8, 16, 8, 4, 2).
        var divisors: [Int] { (1...max(1, levels)).map { 1 << $0 } + (1..<max(1, levels)).reversed().map { 1 << $0 } }
    }
    static let before = Blur(levels: 3, offset: 0.5, tint: 0.34)
    static let candidateA = Blur(levels: 4, offset: 1.0, tint: 0.34)
    static let candidateB = Blur(levels: 4, offset: 1.5, tint: 0.34)
    static let candidateC = Blur(levels: 4, offset: 1.0, tint: 0.45)
    /// Not one of the design's: today's 3 levels with the taps 1.5 texels out (no extra passes), measured because A / B / C's
    /// fourth level costs ~+0.06 ms GPU p95 against the design's +0.03 bar (amendk-log). INFO for the lead.
    static let candidateD = Blur(levels: 3, offset: 1.5, tint: 0.34)
    /// k.3 — B: the self-test (amendk-log) found no candidate reaching p5 4.5 on every dark pill drawn in full; A misses on 6 of
    /// 42, B and C on the same 2 (one pill over a bright orb: 3.64 / 3.75); B has the calmest backdrop (σ median 0.12 × before,
    /// C 0.21) and is blur only, as T asked, so the extra tint (C) did not earn its place. Light passes with all three.
    static let shipped = candidateB
    /// The glass the Map draws: `shipped`; DEBUG `-MapPillBlurLevels` / `-MapPillBlurOffset` / `-MapPillTintAmount` (the
    /// sweep) and the self-test's `debugGlass` override it.
    static var glass: Blur {
        #if DEBUG
        if let g = debugGlass { return g }
        return launchGlass
        #else
        return shipped
        #endif
    }
    #if DEBUG
    static var debugGlass: Blur?
    private static let launchGlass: Blur = {
        let d = UserDefaults.standard
        var b = shipped
        if d.object(forKey: "MapPillBlurLevels") != nil { b.levels = min(6, max(1, d.integer(forKey: "MapPillBlurLevels"))) }
        if d.object(forKey: "MapPillBlurOffset") != nil { b.offset = d.float(forKey: "MapPillBlurOffset") }
        if d.object(forKey: "MapPillTintAmount") != nil { b.tint = d.float(forKey: "MapPillTintAmount") }
        return b
    }()
    #endif
    struct Look { var textOpacity: Double; var tint: SIMD3<Float>?; var tintAmount: Double
                  var outline: SIMD3<Float>?; var outlineOpacity: Double; var outlineWidth: CGFloat }
    /// `TerritoryLabelPill.look`'s values.
    static func look(light: Bool) -> Look {
        #if DEBUG || TESTFLIGHT
        if !light, let m = AppearanceTuning.mapDark {
            return Look(textOpacity: m.pillTextOpacity, tint: m.pillTintAmount > 0 ? m.pillTint.simd : nil,
                        tintAmount: m.pillTintAmount, outline: m.pillOutlineCustom ? m.pillOutline.simd : nil,
                        outlineOpacity: m.pillOutlineOpacity, outlineWidth: CGFloat(m.pillOutlineWidth))
        }
        #endif
        return Look(textOpacity: 0.95, tint: nil, tintAmount: 0, outline: nil, outlineOpacity: 0.95, outlineWidth: 1.5)
    }
    /// The app Font's MSDF face (read when the pills are built, as the SwiftUI pill reads `appBodyFont`).
    static var font: MSDFFont {
        let face = EntryBodyFont(rawValue: UserDefaults.standard.string(forKey: EntryBodyFont.defaultStorageKey) ?? "") ?? .fallback
        switch face {
        case .sourceSerif4, .newYork: return MSDFFont.orb(atlas: MapOrbFont.sourceSerif.atlasName)
        case .lato, .sfPro: return MSDFFont.orb(atlas: MapOrbFont.lato.atlasName)
        }
    }
}
struct MMOrb {
    var p0: SIMD4<Float>          // place x, y (world), base radius, drawn scale
    var fill: SIMD4<Float>        // straight rgba
    var p2: SIMD4<Float>          // alpha, defocus, title fade, slot
    var stroke = SIMD4<Float>()   // straight rgba (2.4)
    var p4 = SIMD4<Float>()       // stroke width (uv of the diameter), title glyphs, 0, 0 (2.4)
    var p5 = SIMD4<Float>()       // 3.2 — the still: tier, slice, landed (3.3: the 0.2 s land fade 0…1), reveal (landed × reveal = 0: Flat only)
    var p6 = SIMD4<Float>()       // 3.2 — the titles' ink over the still (3.3: TitleInkRule on its mean under the title), the entry's patina
    var p7 = SIMD4<Float>()       // amend k · k.4g — the tier cross-fade: the still shown before (tier, slice), its weight (1 → 0; 0 = none), 0
}
/// 2d · stage 5 · 5.3 — the study looks' uniforms (MapMetal.metal `MMLookU`): today's u_au / u_s2 (`MapLookInputs.auraU` /
/// `study2U`) and x = (u_time, gl_FragCoord y up 1 / Metal's top-left 0 (today's), noise rows flipped 1 / 0, the target's height px).
struct MMLookU {
    var m0 = SIMD4<Float>(), m1 = SIMD4<Float>(), m2 = SIMD4<Float>(), m3 = SIMD4<Float>()
    var x = SIMD4<Float>()
}
/// 2d · stage 5 · 5.3 — one orb's study attributes, by instance (today's a_au_a (stop A, seed), a_au_b (stop B, extent),
/// a_au_c (stop C), a_au_r (Aura's rim)); rebuilt only on a style change.
struct MMLookOrb: Equatable { var a, b, c, r: SIMD4<Float> }
/// 2d · stage 4 · 4.0 — one ring (MapMetal.metal `MMRing`): a selection / focus outline on an orb (4.1: a halo, the
/// landing ripple in world space).
struct MMRing: Equatable {
    var p0: SIMD4<Float>          // owner instance (−1 = a world ring), kind (0 selection, 1 focus, 2 halo, 3 ripple), radius, stroke width (the orb's space; world: pt)
    var color: SIMD4<Float>       // straight rgba
    var w = SIMD4<Float>()        // a world ring's centre x, y (world), 0, 0
}
struct MMGlyph {
    var plane: SIMD4<Float>       // x0, y0, w, h (pt at the title's point size, y up, from the orb's centre)
    var uv: SIMD4<Float>          // atlas u0, v0, w, h
    var ink: SIMD4<Float>         // straight rgba
    var g3: SIMD4<Float>          // owner instance, point size, distance range (texels), atlas size (px per em)
}

/// 2d · stage 5 · 5.7d (review S2) — Riso's / Wash's variant pipelines by key: written from Metal's completion queues, read
/// on main (a lock). A key is made, building, or failed (kept: never built again).
final class MapGroundLookStore: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [Int: MTLRenderPipelineState] = [:]
    private var building: Set<Int> = [], failed: Set<Int> = []
    private var made_ = 0
    var builds: Int { lock.withLock { made_ } }
    var pending: Int { lock.withLock { building.count } }
    var failures: Int { lock.withLock { failed.count } }
    func ready(_ k: Int) -> MTLRenderPipelineState? { lock.withLock { made[k] } }
    /// true: start building `k` (not made, not building, never failed).
    func begin(_ k: Int) -> Bool {
        lock.withLock {
            guard made[k] == nil, !building.contains(k), !failed.contains(k) else { return false }
            building.insert(k)
            #if DEBUG
            begunAt[k] = CACurrentMediaTime()
            #endif
            return true
        }
    }
    func done(_ k: Int, _ p: MTLRenderPipelineState) {
        lock.withLock {
            building.remove(k); made[k] = p; made_ += 1
            #if DEBUG
            landedAt[k] = CACurrentMediaTime()
            #endif
        }
    }
    #if DEBUG
    /// 5.7g — when each key was asked for and when it landed (media time).
    private var begunAt: [Int: Double] = [:], landedAt: [Int: Double] = [:]
    func debugTimes() -> [(key: Int, begun: Double, landed: Double?)] {
        lock.withLock { begunAt.keys.sorted().map { ($0, begunAt[$0]!, landedAt[$0]) } }
    }
    #endif
    func fail(_ k: Int) { lock.withLock { building.remove(k); failed.insert(k) } }
}
/// 2d · stage 5 · 5.7g — the study looks' noise texture (`StudyNoise`'s 1025² RGBA8), made off the main thread. Window G:
/// New's first Wash pick showed 1.07 s late; observed (`-MapLookPickSelfTest`): the pick frame made this texture on main,
/// lazily inside its encode (1,069 ms unoptimised, 32 ms optimised; the variant pipelines landed within 2 ms of the ask).
final class MapNoiseStore: @unchecked Sendable {
    private let lock = NSLock()
    private var tex: MTLTexture?
    private var started = false
    private let done = DispatchGroup()
    var ready: MTLTexture? { lock.withLock { tex } }
    #if DEBUG
    private(set) var madeOnMain = 0   // 5.7g — the row's counter: a frame or a pick that had to make it on main
    private(set) var buildMs = 0.0
    #endif
    /// Start the build on a utility queue (once per process).
    func warm(device: MTLDevice) {
        let go: Bool = lock.withLock { if started { return false }; started = true; done.enter(); return true }
        guard go else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let t = Self.make(device)
            lock.withLock { tex = t }
            done.leave()
            DispatchQueue.main.async { NotificationCenter.default.post(name: .mapGroundLookReady, object: nil) }
        }
    }
    /// The texture now: an in-flight build is waited for (its remainder); never started → made here (on the caller's thread).
    func now(device: MTLDevice) -> MTLTexture? {
        if let t = ready { return t }
        let mine: Bool = lock.withLock { if started { return false }; started = true; return true }
        if mine {
            #if DEBUG
            madeOnMain += 1
            #endif
            let t = Self.make(device)
            lock.withLock { tex = t }
            return t
        }
        done.wait()
        return ready
    }
    private static func make(_ device: MTLDevice) -> MTLTexture? {
        let n = StudyNoise.cells + 1
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: false)
        d.usage = [.shaderRead]
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        StudyNoise.makeBytes().withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
        return t
    }
}
extension Notification.Name {
    /// 5.7d — a Riso / Wash variant pipeline landed (the Map wakes to draw it).
    static let mapGroundLookReady = Notification.Name("mapGroundLookReady")
}

/// 2d · stage 2 fix-ups (review should-fix 1) — the device, queue, library and the 8 pipeline states, built ONCE per
/// process and shared by every `MapMetalRenderer` (SwiftUI evaluates `CanvasView`'s `@State` initial value on every
/// `CanvasChrome` body, so a renderer is made and thrown away often: it must cost nothing). nil = no Metal device or a
/// pipeline failed (→ today's Map), decided once.
@MainActor
final class MapMetalPipelines {
    static let shared: MapMetalPipelines? = MapMetalPipelines()
    /// How many times the set was built (DEBUG rows: 1 per process).
    static private(set) var builds = 0
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ground, orb, title, ring, pill, pillText, blurDown, blurUp: MTLRenderPipelineState
    /// 2d · stage 4 · 4.0 — the instanced rings (selection, focus; 4.1 halos, ripples).
    let rings: MTLRenderPipelineState
    /// 2d · stage 4 · 4.3 — the box.
    let band: MTLRenderPipelineState
    /// 2d · stage 3 · 3.1b — the wells' field pass (40 × 80 RGBA8).
    let field: MTLRenderPipelineState
    /// 2d · stage 3 · 3.7c — the ground's dots as dots: a depth-only pass (Depth32Float coverage, compare greater = max).
    let dot: MTLRenderPipelineState
    let dotDepth: MTLDepthStencilState
    /// 2d · stage 5 · 5.3 — Aura and study-2 (Gradient; Riso 5.4): one quad per orb at the look's extent.
    let aura, study2: MTLRenderPipelineState
    /// 5.3 — `StudyNoise`'s bytes as a texture (the same 1025² RGBA8, linear), for the study looks. 5.7g: made off the main
    /// thread (`MapNoiseStore`): warmed when the New Map joins a window with Pro unlocked (a study look can be picked) or a
    /// study look becomes the drawn look; the pick waits only for what is left of that build (`noiseForPick`), so the pick's
    /// first frame draws the look. The encode only reads it (nil: not made yet → the orbs' pipeline, as a missing variant).
    private let noiseStore = MapNoiseStore()
    var noise: MTLTexture? { noiseStore.ready }
    func warmNoise() { noiseStore.warm(device: device) }
    /// 5.7g — at a study look's pick (a settings click, not a gesture): the texture, waiting for the in-flight build.
    @discardableResult func noiseForPick() -> MTLTexture? { noiseStore.now(device: device) }
    /// 2d · stage 5 · 5.4 — Riso (`mm_riso_f`) and Wash (`mm_wash_f`) by ground variant (function constants 0–2 = field, sheen,
    /// gradient: `MapLookInputs.groundVariant`), kept once made (6 a look: the sheen needs the field). 5.7d (review S2): built
    /// off the main thread — all six of a look when that look is picked (`warmGroundLook`, from `noteLook`), through Metal's
    /// async compiles — never inside a frame; a frame whose variant is not ready yet draws the orbs' own pipeline (Flat), as
    /// on a failure, and the Map wakes when one lands (`.mapGroundLookReady`). A failure is kept: never compiled again.
    /// `lookPipelineBuilds`: how many were made (a row reads it).
    private let lib: MTLLibrary
    private let groundLook = MapGroundLookStore()
    var lookPipelineBuilds: Int { groundLook.builds }
    /// 5.7d — the variants that occur (`MapLookInputs.groundVariant`: bits 1 field, 2 sheen (only with the field), 4 gradient).
    static let groundVariants = [0, 1, 3, 4, 5, 7]
    func groundLookPipeline(wash: Bool, variant v: Int) -> MTLRenderPipelineState? {
        let key = (wash ? 8 : 0) | v
        if let p = groundLook.ready(key) { return p }
        buildGroundLook(key)   // not warmed (a variant outside the six): asked now, ready on a later frame
        return nil
    }
    /// 5.7d — every variant of Riso (`wash` false) or Wash, built in the background (made, building or failed: skipped).
    func warmGroundLook(wash: Bool) { for v in Self.groundVariants { buildGroundLook((wash ? 8 : 0) | v) } }
    private func buildGroundLook(_ key: Int) {
        guard groundLook.begin(key) else { return }
        let store = groundLook, device = device, format = MapMetalRenderer.pixelFormat
        func landed() { DispatchQueue.main.async { NotificationCenter.default.post(name: .mapGroundLookReady, object: nil) } }
        guard let vf = lib.makeFunction(name: "mm_look_v") else { store.fail(key); return }
        let cv = MTLFunctionConstantValues()
        var f = key & 1 != 0, sh = key & 2 != 0, g = key & 4 != 0
        cv.setConstantValue(&f, type: .bool, index: 0)
        cv.setConstantValue(&sh, type: .bool, index: 1)
        cv.setConstantValue(&g, type: .bool, index: 2)
        lib.makeFunction(name: key & 8 != 0 ? "mm_wash_f" : "mm_riso_f", constantValues: cv) { ff, _ in
            guard let ff else { store.fail(key); landed(); return }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vf; d.fragmentFunction = ff
            d.colorAttachments[0].pixelFormat = format
            if let c = d.colorAttachments[0] {   // premultiplied over (today's sprites: SKBlendMode.alpha)
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            device.makeRenderPipelineState(descriptor: d) { p, _ in
                if let p { store.done(key, p) } else { store.fail(key) }
                landed()
            }
        }
    }
    #if DEBUG
    /// 5.7d — the proof's renders wait for the builds in flight (≤ 10 s), so a still never draws the not-ready fallback.
    func debugWaitGroundLook() {
        let t0 = CACurrentMediaTime()
        while groundLook.pending > 0 && CACurrentMediaTime() - t0 < 10 { Thread.sleep(forTimeInterval: 0.002) }
    }
    /// 5.7g — the row's counter: how many times the noise was made on main (a pick that found no build started).
    var debugNoiseMadeOnMain: Int { noiseStore.madeOnMain }
    var debugGroundLookFailed: Int { groundLook.failures }
    /// 5.7g — each variant's ask → land times (`-MapLookPickSelfTest`).
    func debugGroundLookTimes() -> [(key: Int, begun: Double, landed: Double?)] { groundLook.debugTimes() }
    #endif
    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let q = device.makeCommandQueue(),
              let lib = device.makeDefaultLibrary() else { return nil }
        func make(_ v: String, _ f: String, blend: Bool, format: MTLPixelFormat = MapMetalRenderer.pixelFormat) -> MTLRenderPipelineState? {
            guard let vf = lib.makeFunction(name: v), let ff = lib.makeFunction(name: f) else { return nil }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vf; d.fragmentFunction = ff
            d.colorAttachments[0].pixelFormat = format
            if blend, let c = d.colorAttachments[0] {   // premultiplied over
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let g = make("mm_ground_v", "mm_ground_f", blend: false), let o = make("mm_orb_v", "mm_orb_f", blend: true),
              let t = make("mm_title_v", "mm_glyph_f", blend: true),
              let rg = make("mm_ring_v", "mm_ring_f", blend: true), let pl = make("mm_pill_v", "mm_pill_f", blend: true),
              let pt = make("mm_pilltext_v", "mm_glyph_f", blend: true),
              let bd = make("mm_blur_v", "mm_kawase_down_f", blend: false), let bu = make("mm_blur_v", "mm_kawase_up_f", blend: false),
              let fl = make("mm_ground_v", "mm_field_f", blend: false, format: .rgba8Unorm),
              let rs = make("mm_rings_v", "mm_rings_f", blend: true),
              let bx = make("mm_band_v", "mm_band_f", blend: true),
              let au = make("mm_look_v", "mm_aura_f", blend: true), let s2 = make("mm_look_v", "mm_study2_f", blend: true)
        else { return nil }
        let dd = MTLRenderPipelineDescriptor()
        dd.vertexFunction = lib.makeFunction(name: "mm_dot_v"); dd.fragmentFunction = lib.makeFunction(name: "mm_dot_f")
        dd.depthAttachmentPixelFormat = .depth32Float
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .greater; ds.isDepthWriteEnabled = true
        guard dd.vertexFunction != nil, dd.fragmentFunction != nil, let dp = try? device.makeRenderPipelineState(descriptor: dd),
              let dss = device.makeDepthStencilState(descriptor: ds) else { return nil }
        self.device = device; queue = q; self.lib = lib
        ground = g; orb = o; title = t; ring = rg; rings = rs; band = bx; pill = pl; pillText = pt; blurDown = bd; blurUp = bu; field = fl
        dot = dp; dotDepth = dss
        aura = au; study2 = s2
        Self.builds += 1
    }
}

/// Encodes one frame of the Map into a texture. The pipelines are the process's shared set (`MapMetalPipelines`, built
/// once: no first-frame hitch, nothing per `CanvasView` init); `init` fails (→ today's Map) when there is none.
@MainActor
final class MapMetalRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let groundPipe: MTLRenderPipelineState
    private let orbPipe: MTLRenderPipelineState
    private let titlePipe: MTLRenderPipelineState
    // 2.5 — the hover ring, the pills, their text and blur
    private let ringPipe: MTLRenderPipelineState
    private let pillPipe: MTLRenderPipelineState
    private let pillTextPipe: MTLRenderPipelineState
    private let blurDownPipe: MTLRenderPipelineState
    private let blurUpPipe: MTLRenderPipelineState
    // 2d · stage 4 · 4.0 — the rings: `over` (selection, focus) draw above the orbs and under the titles, `under` (4.1: halos,
    // the landing ripple) under the orbs: today's z (outline 1, title 2, halo −0.5, ripple −1). Set only when they change
    // (a new buffer each time: frames in flight keep the old one); the GPU places each from its orb's instance.
    private let ringsPipe: MTLRenderPipelineState
    private let bandPipe: MTLRenderPipelineState   // 4.3
    private(set) var ringsOver: [MMRing] = []
    private(set) var ringsUnder: [MMRing] = []
    private var ringsOverBuffer: MTLBuffer?
    private var ringsUnderBuffer: MTLBuffer?
    /// 2d · stage 6 · 6.3 — Reduce Transparency / Increase Contrast as the view resolved them (MapA11yLook.swift): solid
    /// pills (no blur pass), and under Increase Contrast the `contrast` list (Outline's stroke on every orb, kind 4: its width
    /// in screen points), drawn above the orbs and under the over list and the titles. Set only on a sync, a look or
    /// appearance change, or the toggle.
    var a11y = MapA11yLook.off
    private(set) var ringsContrast: [MMRing] = []
    private var ringsContrastBuffer: MTLBuffer?
    func setRingsContrast(_ c: [MMRing]) {
        guard c != ringsContrast || ringsContrastBuffer == nil && !c.isEmpty else { return }
        ringsContrast = c; ringsContrastBuffer = ringBuffer(c)
    }
    #if DEBUG
    /// 6.3 — the pills' blur passes encoded (rows: none under a solid pill), and the last encoded frame's uniforms.
    private(set) var debugBlurPasses = 0
    private(set) var debugLastFrame: MMFrame?
    /// k.3 — `-MapPillGlyphs off` (and the pill self-test): the pills drawn without their text (the legibility rows read the
    /// backdrop inside the text box).
    var debugHidePillGlyphs = UserDefaults.standard.string(forKey: "MapPillGlyphs") == "off"
    #endif
    /// How many times the over list (selection, focus) was built anew (DEBUG rows: not once a frame). 4.1: the under list
    /// (halos, ripples) changes while one fades or plays, as today's nodes do every frame; it is not counted.
    private(set) var ringSets = 0
    private func ringBuffer(_ a: [MMRing]) -> MTLBuffer? {
        a.isEmpty ? nil : a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }
    /// The over list (selection, focus): set only when it changes (a new buffer: frames in flight keep the old one).
    func setRingsOver(_ over: [MMRing]) {
        if over != ringsOver || ringsOverBuffer == nil && !over.isEmpty { ringsOver = over; ringsOverBuffer = ringBuffer(over); ringSets += 1 }
    }
    /// 2d · stage 4 · 4.6b (review S1) — the under list (halos, ripples) alone: never compares the over list (O(selected),
    /// 5,235 after ⌘A). A list that fits `setVertexBytes` (≤ 4 KB, 85 rings) is encoded from the array itself, so a
    /// playing ripple allocates no buffer a frame; a longer one gets a buffer.
    func setRingsUnder(_ under: [MMRing]) {
        guard under != ringsUnder else { return }
        ringsUnder = under
        ringsUnderBuffer = under.count * MemoryLayout<MMRing>.stride > Self.ringBytesLimit ? ringBuffer(under) : nil
        ringUnderSets += 1
    }
    static let ringBytesLimit = 4096
    /// How many times the under list was set (DEBUG rows: a fading halo sets it about once per 2 s, not once a frame).
    private(set) var ringUnderSets = 0
    func setRings(over: [MMRing], under: [MMRing]) { setRingsOver(over); setRingsUnder(under) }
    /// The instance a library slot draws as (the rings' owner), nil when it has none.
    func instance(ofSlot i: Int) -> Int? { i >= 0 && i < instanceOfSlot.count && instanceOfSlot[i] < instances.count ? instanceOfSlot[i] : nil }
    /// 4.6b — the under list from its buffer, or (≤ 4 KB) from the array's bytes.
    private func encodeRingsUnder(_ enc: MTLRenderCommandEncoder, orbs: MTLBuffer) {
        guard !ringsUnder.isEmpty else { return }
        if ringsUnderBuffer != nil { encodeRings(enc, ringsUnderBuffer, count: ringsUnder.count, orbs: orbs); return }
        enc.setRenderPipelineState(ringsPipe)
        enc.setVertexBuffer(orbs, offset: 0, index: 1)
        ringsUnder.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: ringsUnder.count)
    }
    private func encodeRings(_ enc: MTLRenderCommandEncoder, _ buf: MTLBuffer?, count: Int, orbs: MTLBuffer) {
        guard let buf, count > 0 else { return }
        enc.setRenderPipelineState(ringsPipe)
        enc.setVertexBuffer(orbs, offset: 0, index: 1)
        enc.setVertexBuffer(buf, offset: 0, index: 3)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    /// 2d · stage 4 · 4.4 — the card's bubble from a revealed orb: one extra orb instance (a copy of the carded orb's, at
    /// the bubble's centre and width, alpha (1 − morph) × reveal × landed), drawn last: over the Map, under the SwiftUI
    /// bubble whose wash fades by the same reveal × landed. nil = none (Flat, no card, the orb shows no still).
    var bubble: MMOrb?
    /// 4.6c — the carded orb's own instance while the bubble draws its copy: uploaded with its fill at ~0 (the copy is the
    /// orb; drawing both would compose a translucent orb twice). Its title stays (`p2.x > 0`).
    var bubbleHides: Int?
    #if DEBUG
    /// 4.6c — the S2 row's renders: the orbs and the bubble only (no titles, no pills), so the row reads the orb itself.
    static var debugBare = false
    #else
    static let debugBare = false
    #endif
    private func encodeBubble(_ enc: MTLRenderCommandEncoder) {
        guard var b = bubble, b.p2.x > 0 else { return }
        enc.setRenderPipelineState(orbPipe)
        enc.setVertexBytes(&b, length: MemoryLayout<MMOrb>.stride, index: 1)
        for t in 0..<3 { enc.setFragmentTexture(stillArrays[t] ?? stillStandIn, index: 1 + t) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
    }

    /// The orbs, one instance each in draw order (the CPU's copy; `upload` copies it into the ring buffer the GPU reads).
    private(set) var instances: [MMOrb] = []
    /// 2d · stage 5 · 5.3 — instance → library slot (the inverse of `instanceOfSlot`).
    private(set) var slotOfInstance: [Int] = []
    /// 5.3 — the study look drawn instead of the orb pipeline: 0 none (Flat / Glass / Outline), 1 Aura, 2 study-2 (Gradient);
    /// 5.4: 3 Riso, 4 Wash (the light Map's Aura).
    var lookKind = 0
    #if DEBUG
    /// 2d · stage 5 · 5.7g — what the last encode drew for the orbs: `lookKind` (the look's own pipeline), 0 (the orbs'
    /// pipeline, no study look), −`lookKind` (the orbs' pipeline as the look's not-ready fallback).
    var debugDrewLook = 0
    #endif
    /// 5.4 — Riso's / Wash's ground variant this frame (bits: 1 field, 2 sheen, 4 gradient; `MapLookInputs.groundVariant`).
    var lookGround = 0
    var lookU = MMLookU()
    /// 5.3 — the study attributes by instance, and their buffer (set only on a style change: a new buffer each time, so
    /// frames in flight keep the old one). `lookSets` / `lookBytes`: how many times and how many bytes (a steady frame: 0).
    private(set) var lookOrbs: [MMLookOrb] = []
    private var lookBuffer: MTLBuffer?
    private(set) var lookSets = 0
    private(set) var lookBytes = 0
    /// 5.3 — each slot's study family (`MapLookInputs.families`), read by the titles' ink under a study look.
    var lookFamilies: [Int] = []
    func setLookOrbs(_ a: [MMLookOrb]) {
        guard a != lookOrbs || lookBuffer == nil && !a.isEmpty else { return }
        lookOrbs = a
        lookBuffer = a.isEmpty ? nil : a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        lookSets += 1; lookBytes += a.count * MemoryLayout<MMLookOrb>.stride
    }
    /// Library slot → instance index.
    private(set) var instanceOfSlot: [Int] = []
    /// Four buffers for three frames in flight (one spare: an offscreen still between two on-screen frames).
    private var ring: [MTLBuffer?] = [nil, nil, nil, nil]
    private var ringIndex = 0
    /// What the last upload gave the GPU (the proof's "drawn" values are read back from it).
    private(set) var uploaded: MTLBuffer?
    /// Frames in flight (signalled from the command buffer's completion, off the main thread).
    nonisolated let inFlight = DispatchSemaphore(value: 3)

    // 2d · stage 3 · 3.1 — the wells' field (MapWellsField, 40 × 80 RGBA8): a ring of four textures, as the instances'
    // (three frames in flight + one spare), so a new field never overwrites one a frame still reads.
    // 3.1b — built on the GPU (the switch rule of design §2a fired: the CPU build read p95 0.81–1.80 ms at 210 orbs): the
    // frame's packed set (CPU, `MapWellsField.pack`) is queued, and the next encode draws it into the next texture of the
    // ring before the Map's pass (`mm_field_f`, the CPU builder's loop). Today keeps the CPU builder.
    private var fieldRing: [MTLTexture?] = [nil, nil, nil, nil]
    private var fieldIndex = 0
    /// The field the next encode binds (nil until the first build: the ground then draws the neutral field, mode 0).
    private(set) var field: MTLTexture?
    private let fieldPipe: MTLRenderPipelineState
    /// The field pass's uniforms (MapMetal.metal `MMFieldU`).
    struct FieldU { var a = SIMD4<Float>(); var b = SIMD4<Float>(); var n = SIMD4<Int32>() }
    /// A packed set waiting for the next encode (a newer one replaces it: only the latest is drawn).
    private var pendingField: (u: FieldU, orbs: [SIMD4<Float>])?
    /// Fields drawn on the GPU (DEBUG rows).
    private(set) var fieldPasses = 0
    /// Queue the frame's field: `wp` from `MapWellsField.pack`, built with falloff 1 (the scene's), for this appearance.
    func queueField(_ wp: MapWellsField.Packed, isLight: Bool) {
        var u = FieldU()
        let falloff = 1.0
        u.a = SIMD4(Float(wp.viewW), Float(wp.viewH), Float(1 / max(wp.massRange, 0.001)), Float(1 + falloff * 4))
        u.b = SIMD4(Float(wp.massRange), MapCompTuning.rippleK, Float(1 / max(Double(MapCompTuning.rippleGamma), 0.001)), isLight ? 0 : 1)
        var orbs: [SIMD4<Float>] = []
        orbs.reserveCapacity(wp.orbs.count)
        for o in wp.orbs {   // the place in px from the centre, as the CPU's (o.sx − 0.5) × viewW, worked out in double
            orbs.append(SIMD4(Float((o.sx - 0.5) * wp.viewW), Float((o.sy - 0.5) * wp.viewH), Float(o.w), Float(o.reach)))
        }
        u.n = SIMD4(Int32(orbs.count), 0, 0, 0)
        pendingField = (u, orbs)
    }
    /// Draw a queued field into the next texture of the ring (in `cb`, before the pass that samples it).
    private func encodeField(_ cb: MTLCommandBuffer) {
        guard var p = pendingField else { return }
        pendingField = nil
        let w = MapWellsField.width, h = MapWellsField.height
        fieldIndex = (fieldIndex + 1) % fieldRing.count
        if fieldRing[fieldIndex] == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            fieldRing[fieldIndex] = device.makeTexture(descriptor: d)
        }
        guard let t = fieldRing[fieldIndex] else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "MapWellsField"
        enc.setRenderPipelineState(fieldPipe)
        enc.setFragmentBytes(&p.u, length: MemoryLayout<FieldU>.stride, index: 0)
        if p.orbs.isEmpty { p.orbs = [SIMD4<Float>()] }
        p.orbs.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        field = t
        fieldPasses &+= 1
    }
    #if DEBUG
    /// The field the Map holds, read back (a queued one is drawn first): `-MapWellsSelfTest`.
    func debugFieldBytes() -> [UInt8] {
        let w = MapWellsField.width, h = MapWellsField.height
        guard let cb = queue.makeCommandBuffer() else { return [] }
        encodeField(cb)
        guard let t = field, let buf = device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let bl = cb.makeBlitCommandEncoder() else { cb.commit(); return [] }
        bl.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: buf, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        bl.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
    }
    #endif
    /// A neutral field (no pull; the ripple's far value) until the first build: what the shared builder gives for no orbs.
    private lazy var neutralField: MTLTexture? = {
        let w = MapWellsField.width, h = MapWellsField.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let bytes = MapWellsField.build(orbs: [], falloff: 1, massRange: 1, viewW: 1, viewH: 1, isLight: false)
        bytes.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        return t
    }()

    init?() {
        guard let p = MapMetalPipelines.shared else { return nil }
        device = p.device; queue = p.queue; groundPipe = p.ground; orbPipe = p.orb; titlePipe = p.title
        ringPipe = p.ring; ringsPipe = p.rings; bandPipe = p.band; pillPipe = p.pill; pillTextPipe = p.pillText; blurDownPipe = p.blurDown; blurUpPipe = p.blurUp
        fieldPipe = p.field
        dotPipe = p.dot; dotDepth = p.dotDepth
    }

    // MARK: 2d · stage 3 · 3.7c — the ground's dots as dots (MapMetal.metal `mm_dot_v` / `mm_dot_f`)

    /// The dots' coverage (Depth32Float, the target's size): written by the dots pass (max-combined by the depth test),
    /// read once a pixel by the ground. One texture: the frames on the queue run in order and Metal orders its write after
    /// the last frame's read.
    private var dotsTex: MTLTexture?
    private let dotPipe: MTLRenderPipelineState
    private let dotDepth: MTLDepthStencilState
    /// The dots drawn by the last encode (DEBUG rows, the bench).
    private(set) var lastDotInstances = 0

    /// The lattice levels to draw this frame: (first cell x, y, columns, level) and the instance count. A level is left out
    /// where its opacity is 0 for certain (screen period outside 5.95 … 604.7 pt, a margin each side; inside, the GPU's
    /// own `mmLevelOpacity` decides) or where `grid.z` gates it (level 0 below 3 levels, level 2 below 2), as the ground's
    /// `c0g` / `c2g`. The cells cover the screen + 2 each side (a moved dot reaches in from the next cell; the per-pixel loop
    /// saw the 3 × 3 round a pixel).
    static func dotLevels(_ F: MMFrame) -> [(lv: SIMD4<Float>, count: Int)] {
        let cs = Double(F.cam.x), vw = Double(F.view.x), vh = Double(F.view.y), cx = Double(F.view.z), cy = Double(F.view.w)
        let p1 = Double(F.grid.x), ratio = Double(F.grid.y)
        guard cs > 0, p1 > 0, ratio > 0 else { return [] }
        var out: [(SIMD4<Float>, Int)] = []
        for L in 0..<3 {
            if L == 0 && F.grid.z < 2.5 { continue }
            if L == 2 && F.grid.z < 1.5 { continue }
            let p = L == 0 ? p1 / ratio : (L == 2 ? p1 * ratio : p1)
            let sp = p / cs
            guard sp > 5.9, sp < 610 else { continue }
            let x0 = floor((cx - vw * 0.5 * cs) / p) - 2, x1 = floor((cx + vw * 0.5 * cs) / p) + 2
            let y0 = floor((cy - vh * 0.5 * cs) / p) - 2, y1 = floor((cy + vh * 0.5 * cs) / p) + 2
            let cols = Int(x1 - x0) + 1, rows = Int(y1 - y0) + 1
            guard cols > 0, rows > 0, cols * rows <= 2_000_000 else { continue }
            out.append((SIMD4(Float(x0), Float(y0), Float(cols), Float(L)), cols * rows))
        }
        return out
    }

    /// The dots pass: the coverage target cleared to 0, one instanced draw per level. Returns the coverage (nil: no texture).
    private func encodeDots(_ cb: MTLCommandBuffer, width: Int, height: Int, frame: MMFrame) -> MTLTexture? {
        if dotsTex?.width != width || dotsTex?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            dotsTex = device.makeTexture(descriptor: d)
        }
        guard let t = dotsTex else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = t
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        enc.label = "MapGroundDots"
        var F = frame
        enc.setRenderPipelineState(dotPipe)
        enc.setDepthStencilState(dotDepth)
        enc.setVertexBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        enc.setFragmentBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        enc.setVertexTexture(field ?? neutralField, index: 0)
        var n = 0
        for l in Self.dotLevels(F) {
            var lv = l.lv
            enc.setVertexBytes(&lv, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: l.count)
            n += l.count
        }
        enc.endEncoding()
        lastDotInstances = n
        return t
    }

    // MARK: 3.2 — Good Flow's orb stills (the pool lives with the view; the renderer binds its three tier arrays)

    /// The pool's tier arrays this frame (nil = none: a 1 × 1 stand-in is bound, never sampled: every `p5` is 0).
    var stillArrays: [MTLTexture?] = [nil, nil, nil]
    private lazy var stillStandIn: MTLTexture? = {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray; d.pixelFormat = .bgra8Unorm; d.width = 1; d.height = 1; d.arrayLength = 1
        d.usage = .shaderRead; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }()
    /// Slot `i`'s still this frame (nil = Flat).
    /// 3.3: `landed` = the land fade (0 → 1 over 0.2 s), `reveal` = the reveal column's value, `ink` = the titles' ink over
    /// the still (the glyphs cross-fade to it by landed × reveal).
    /// k.4g: `from` = the still it showed before a tier change and that one's weight (the cross-fade; nil = none).
    func setStill(slot i: Int, _ s: (tier: Int, slice: Int, landed: Float, reveal: Float, ink: SIMD3<Float>, patina: Float)?,
                  from: (tier: Int, slice: Int, weight: Float)? = nil) {
        guard i < instanceOfSlot.count else { return }
        let k = instanceOfSlot[i]
        guard k < instances.count else { return }
        if let s {
            instances[k].p5 = SIMD4(Float(s.tier), Float(s.slice), s.landed, s.reveal)
            instances[k].p6 = SIMD4(s.ink, s.patina)
            instances[k].p7 = from.map { SIMD4(Float($0.tier), Float($0.slice), $0.weight, 0) } ?? .zero
        } else if instances[k].p5 != .zero || instances[k].p7 != .zero {
            instances[k].p5 = .zero; instances[k].p6 = .zero; instances[k].p7 = .zero
        }
    }
    /// Every orb Flat (the pool went).
    func clearStills() {
        for k in instances.indices where instances[k].p5 != .zero || instances[k].p7 != .zero {
            instances[k].p5 = .zero; instances[k].p6 = .zero; instances[k].p7 = .zero
        }
        stillArrays = [nil, nil, nil]
    }

    // MARK: the orbs' instances

    // 2.4 — the titles: one glyph instance per drawable glyph, built with the instances (a sync, an attach, the
    // appearance, the Orb font); immutable between rebuilds (a new buffer each time: frames in flight keep the old one).
    private(set) var glyphs: [MMGlyph] = []
    private var glyphBuffer: MTLBuffer?
    private var atlasTextures: [String: MTLTexture] = [:]
    private var atlas: MTLTexture?
    /// Title layouts by (face, radius, text): a rebuild re-inks, it does not re-wrap.
    private var titleCache: [TitleKey: (title: MapTitleLayout.Title, quads: [MSDFFont.MapQuad])] = [:]

    /// One MSDF atlas as a data texture (RGBX, no sRGB decode), cached by name.
    private func atlasTexture(_ font: MSDFFont) -> MTLTexture? {
        if let t = atlasTextures[font.atlasName] { return t }
        let a = font.atlasBytes
        guard a.width > 0, a.bytes.count >= a.width * a.height * 4 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: a.width, height: a.height, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        a.bytes.withUnsafeBytes { buf in
            if let base = buf.baseAddress {
                t.replace(region: MTLRegionMake2D(0, 0, a.width, a.height), mipmapLevel: 0, withBytes: base, bytesPerRow: a.width * 4)
            }
        }
        atlasTextures[font.atlasName] = t
        return t
    }

    /// Every instance from the library, in `drawOrder` (the order the orbs arrived on the Map), with the Flat look's
    /// per-orb fill and stroke (the scene's `styleUnfocusedOrb`) and the titles. `fills` = each slot's Map colour
    /// (`bubbleColor`; nil → the library's base fill).
    func rebuild(_ model: MapModel, drawOrder: [String], isLight: Bool, fills: [UIColor]? = nil,
                 inkGround: ((Int) -> SIMD3<Float>)? = nil) {
        let lib = model.library
        var order: [Int] = []
        order.reserveCapacity(lib.count)
        var seen = [Bool](repeating: false, count: lib.count)
        for id in drawOrder { if let i = lib.index[id], !seen[i] { seen[i] = true; order.append(i) } }
        for i in 0..<lib.count where !seen[i] { order.append(i) }   // defensive: every slot is drawn
        // 2d · stage 2 fix-ups (review note 7) — the library and the orbs read once, not copied per slot.
        let orbs = model.orbs
        var slotOf = [Int](repeating: 0, count: lib.count)
        var out: [MMOrb] = []
        out.reserveCapacity(order.count)
        for (k, i) in order.enumerated() { slotOf[i] = k; out.append(Self.instance(lib, orbs, i, isLight: isLight)) }
        instanceOfSlot = slotOf
        slotOfInstance = order
        instances = out
        buildTitles(lib, order: order, isLight: isLight, fills: fills, inkGround: inkGround)
    }

    /// A title layout's cache key (2d · stage 2 fix-ups: no string built per orb).
    private struct TitleKey: Hashable { let atlas: String; let radius: Double; let text: String }

    /// 2d · stage 5 · 5.2 — the look the titles are inked for (`MapTitleInk.drawnTitleLook` of the drawn look; Flat = 2.4's
    /// `flatInk` path, unchanged) and that look's tuning (`MapLookInputs.tuning`). Set by the view before a rebuild.
    var inkLook: MapTitleInk.TitleLook = .flat
    var inkTuning = MapDarkTuning.today
    /// A title's ink in `inkLook` (today's `titleInkPick` for Glass / Outline: the look's twin under the title box over the
    /// ground, then `TitleInkRule.pick`; the study looks' family / seed are not read by these two).
    private func inkFor(fill: UIColor, isMeta: Bool, light: Bool, inkBox: [Float], flatTuning: MapDarkTuning,
                        ground: SIMD3<Float>, family: Int = 0, seed: Float = 0) -> SIMD3<Float> {
        guard inkLook != .flat else {
            return MapTitleLayout.flatInk(fill: fill, isMeta: isMeta, light: light, inkBox: inkBox, tuning: flatTuning, ground: ground)
        }
        let box = TitleInkRule.box(halfWidth: inkBox[0], halfHeight: inkBox[1])
        let samples = MapTitleInk.titleSamples(inkLook, light: light, fill: fill, alpha: isMeta ? 0.55 : 1, family: family, seed: seed,
                                               m: inkTuning, ground: ground, box: box)
        return TitleInkRule.pick(samples: samples, inks: MapTitleInk.titleInks(inkLook, light: light, m: inkTuning)).ink
    }

    private func buildTitles(_ lib: MapLibrary, order: [Int], isLight: Bool, fills: [UIColor]?,
                             inkGround: ((Int) -> SIMD3<Float>)?) {
        var out: [MMGlyph] = []
        var ranges = [Range<Int>](repeating: 0..<0, count: order.count), boxes = [[Float]](repeating: [], count: order.count)
        out.reserveCapacity(glyphs.count)
        var face: MSDFFont?
        let atlasName = MapOrbFont.current.atlasName   // review note 7: one defaults read per rebuild, not per orb
        // 3.1 — `inkGround`: a Pro gradient's ground at each orb's place on screen (nil: one ground for every title)
        let tuning = Self.darkTuning()
        let plainGround = CorpusPhysicsScene.titleGround(inkLook == .flat ? tuning : inkTuning, light: isLight)   // and the ink's
        for (k, i) in order.enumerated() {
            let text = lib.displayTitle[i]
            guard !text.isEmpty else { continue }
            let r = CGFloat(lib.radius[i])
            let key = TitleKey(atlas: atlasName, radius: lib.radius[i], text: text)
            let t: MapTitleLayout.Title, quads: [MSDFFont.MapQuad]
            if let c = titleCache[key] { t = c.title; quads = c.quads } else {   // the layout and its glyph quads, once
                t = MapTitleLayout.title(text, radius: r)
                quads = t.font.mapQuads(lines: t.lines, pointSize: t.pointSize)
                titleCache[key] = (t, quads)
            }
            face = t.font
            guard !quads.isEmpty else { continue }
            let f = lib.baseFill[i]
            let fill = fills.map { $0[i] } ?? UIColor(red: CGFloat(f.x), green: CGFloat(f.y), blue: CGFloat(f.z), alpha: 1)
            let ink = inkFor(fill: fill, isMeta: lib.isMeta[i], light: isLight, inkBox: t.inkBox,
                             flatTuning: tuning, ground: inkGround?(i) ?? plainGround,
                             family: i < lookFamilies.count ? lookFamilies[i] : 0, seed: inkLook == .flat ? 0 : MapLookInputs.seed(lib.ids[i]))   // 5.3
            ranges[k] = out.count..<(out.count + quads.count); boxes[k] = t.inkBox
            let g3 = SIMD4<Float>(Float(k), Float(t.pointSize), Float(t.font.distanceRange), Float(t.font.atlasSize))
            for q in quads {
                out.append(MMGlyph(plane: SIMD4(Float(q.plane.minX), Float(q.plane.minY), Float(q.plane.width), Float(q.plane.height)),
                                   uv: SIMD4(Float(q.uv.minX), Float(q.uv.minY), Float(q.uv.width), Float(q.uv.height)),
                                   ink: SIMD4(ink, 1), g3: g3))
            }
            instances[k].p4.y = Float(quads.count)
        }
        if titleCache.count > 4 * max(lib.count, 64) { titleCache = [:] }   // a font change or many re-titles: start over
        atlas = face.flatMap { atlasTexture($0) }
        glyphs = out
        glyphRange = ranges; titleInkBox = boxes; titleFills = fills; titlesLight = isLight; glyphsDirty = false
        glyphBuffer = out.isEmpty ? nil : out.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }
    // 3.1 — each instance's glyphs and ink box (a gradient's re-pick re-inks one orb's title in place).
    private var glyphRange: [Range<Int>] = []
    private var titleInkBox: [[Float]] = []
    private var titleFills: [UIColor]?
    private var titlesLight = false
    private var glyphsDirty = false
    /// Whether slot `i` has a title drawn.
    func hasTitle(slot i: Int) -> Bool {
        i < instanceOfSlot.count && instanceOfSlot[i] < glyphRange.count && !glyphRange[instanceOfSlot[i]].isEmpty
    }
    /// 1.1-B's gradient re-pick, on the new Map: slot `i`'s title re-inked for the ground under it (`ground`).
    func reinkTitle(_ lib: MapLibrary, slot i: Int, ground: SIMD3<Float>) {
        guard i < instanceOfSlot.count else { return }
        let k = instanceOfSlot[i]
        guard k < glyphRange.count, !glyphRange[k].isEmpty else { return }
        let f = lib.baseFill[i]
        let fill = titleFills.map { $0[i] } ?? UIColor(red: CGFloat(f.x), green: CGFloat(f.y), blue: CGFloat(f.z), alpha: 1)
        let ink = SIMD4(inkFor(fill: fill, isMeta: lib.isMeta[i], light: titlesLight, inkBox: titleInkBox[k],
                               flatTuning: Self.darkTuning(), ground: ground,
                               family: i < lookFamilies.count ? lookFamilies[i] : 0, seed: inkLook == .flat ? 0 : MapLookInputs.seed(lib.ids[i])), 1)
        for g in glyphRange[k] where glyphs[g].ink != ink { glyphs[g].ink = ink; glyphsDirty = true }
    }
    /// After re-inks: the glyphs into a new buffer (frames in flight keep the old one).
    func flushGlyphs() {
        guard glyphsDirty else { return }
        glyphsDirty = false
        glyphBuffer = glyphs.isEmpty ? nil : glyphs.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }
    private static func instance(_ lib: MapLibrary, _ o: MapOrbFrame, _ i: Int, isLight: Bool) -> MMOrb {
        let f = lib.baseFill[i]
        // The scene's `styleUnfocusedOrb`: fill at the meta alpha; dark stroke white 0.12 (meta: purple 0.7), 1 pt (meta
        // 1.5) of the base diameter; light: no stroke.
        let meta = lib.isMeta[i]
        var stroke: SIMD4<Float> = meta ? SIMD4(0.7, 0.5, 1.0, 0.7) : SIMD4(1, 1, 1, 0.12)
        if isLight { stroke.w = 0 }
        let lineWidth: Float = meta ? 1.5 : 1.0
        return MMOrb(p0: SIMD4(Float(o.place[i].x), Float(o.place[i].y), Float(lib.radius[i]), Float(o.scale[i])),
                     fill: SIMD4(f.x, f.y, f.z, meta ? 0.55 : 1),
                     p2: SIMD4(Float(o.alpha[i]), o.defocus[i], Float(o.titleFade[i] ?? 0), Float(i)),
                     stroke: stroke, p4: SIMD4(lineWidth / max(1, Float(lib.radius[i]) * 2), 0, 0, 0))
    }
    /// The per-frame values of these slots (place, scale, alpha, defocus, title fade).
    func update(_ model: MapModel, slots: some Sequence<Int>) {
        let o = model.orbs
        for i in slots where i < instanceOfSlot.count {
            let k = instanceOfSlot[i]
            instances[k].p0 = SIMD4(Float(o.place[i].x), Float(o.place[i].y), instances[k].p0.z, Float(o.scale[i]))
            instances[k].p2 = SIMD4(Float(o.alpha[i]), o.defocus[i], Float(o.titleFade[i] ?? 0), instances[k].p2.w)
        }
    }
    /// Copy the instances into the next ring buffer (for the GPU when `gpu`: waits for a free one of the three — the bench's
    /// and the harness's frames; the live frame takes `uploadIfFree`).
    @discardableResult
    func upload(gpu: Bool) -> MTLBuffer? {
        if gpu { inFlight.wait() }
        return fillRing(gpu: gpu)
    }
    /// 2d · stage 7 · 7.2 — the live frame's copy, never waiting on the main thread (plan §6): a free buffer of the three, or
    /// none (`skipped`: all three are still with the GPU; the frame's model steps ran, it encodes nothing, and the next frame
    /// draws the state as it is then — the display cannot show a fourth frame anyway).
    func uploadIfFree() -> (buffer: MTLBuffer?, skipped: Bool) {
        guard inFlight.wait(timeout: .now()) == .success else { return (nil, true) }
        return (fillRing(gpu: true), false)
    }
    private func fillRing(gpu: Bool) -> MTLBuffer? {
        ringIndex = (ringIndex + 1) % ring.count
        let need = max(MemoryLayout<MMOrb>.stride * instances.count, MemoryLayout<MMOrb>.stride)
        if (ring[ringIndex]?.length ?? 0) < need {
            ring[ringIndex] = device.makeBuffer(length: need * 5 / 4 + 256, options: .storageModeShared)
        }
        guard let b = ring[ringIndex] else { if gpu { inFlight.signal() }; return nil }
        instances.withUnsafeBytes { src in
            if let base = src.baseAddress, src.count > 0 { b.contents().copyMemory(from: base, byteCount: src.count) }
        }
        if let k = bubbleHides, bubble != nil, k < instances.count, instances[k].p2.x > 0 {
            b.contents().bindMemory(to: MMOrb.self, capacity: instances.count)[k].p2.x = 1e-7   // < 1/255 of any channel
        }
        uploaded = b
        return b
    }
    /// 2d · stage 5 · 5.2 — Outline: these instances' own rings double (today's `syncOutlineEmphasis`, a_geom.x = 2).
    func setOutlineEmphasis(_ ks: Set<Int>) {
        for k in instances.indices {
            let e: Float = ks.contains(k) ? 1 : 0
            if instances[k].p4.z != e { instances[k].p4.z = e }
        }
    }
    /// The CPU's copy of slot `i` (what this frame's upload gives the GPU).
    func drawnCPU(slot i: Int) -> MMOrb? { i < instanceOfSlot.count && instanceOfSlot[i] < instances.count ? instances[instanceOfSlot[i]] : nil }
    /// The GPU's copy of slot `i` (what the last upload gave it).
    func drawn(slot i: Int) -> MMOrb? {
        guard let b = uploaded, i < instanceOfSlot.count else { return nil }
        return b.contents().bindMemory(to: MMOrb.self, capacity: instances.count)[instanceOfSlot[i]]
    }
    #if DEBUG
    /// 2d · stage 5 · 5.1 — slot `i`'s title ink as drawn (its first glyph's), nil = no title.
    func debugInk(slot i: Int) -> SIMD4<Float>? {
        guard i < instanceOfSlot.count, instanceOfSlot[i] < glyphRange.count, let g = glyphRange[instanceOfSlot[i]].first,
              g < glyphs.count else { return nil }
        return glyphs[g].ink
    }
    #endif

    #if DEBUG
    /// Lab Map port — the pills' glyphs and the instance → slot map, for `proofGPUJSON`.
    var debugPillGlyphs: [MMGlyph] { pillGlyphs }
    var debugSlotOfInstance: [Int] { slotOfInstance }
    #endif
    // MARK: 2.5 — the region pills (from the model's labels, this frame)

    /// This frame's pills and their glyphs (rebuilt each frame they show; nothing while none shows).
    private(set) var pills: [MMPill] = []
    private var pillGlyphs: [MMGlyph] = []
    private var pillFont: MSDFFont?
    private var pillAtlas: MTLTexture?
    /// Text layout per (face, name): glyph quads (pt, from the pill's centre) and the text width.
    private var pillTextCache: [String: (quads: [MSDFFont.MapQuad], width: CGFloat)] = [:]
    /// The blur's chain (½, ¼, ⅛, ¼, ½ of the target), made for the target's size.
    private var blurTex: [MTLTexture] = []
    /// The pill blur is on (DEBUG `-MapPillBlur off` draws them flat; the bench sets `benchBlur` per case).
    var pillBlur: Bool { benchBlur ?? Self.defaultBlur }
    var benchBlur: Bool?
    private static let defaultBlur: Bool = {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "MapPillBlur") != "off"
        #else
        return true
        #endif
    }()

    /// The pills to draw this frame: `labels` = the model's (`labels.drawn`), placed and faded by it; nil = none.
    func setPills(_ labels: [CanvasState.TerritoryLabelInfo]?, isLight: Bool) {
        pills.removeAll(keepingCapacity: true)
        pillGlyphs.removeAll(keepingCapacity: true)
        guard let labels, !labels.isEmpty else { return }
        let font = MapPillStyle.font
        if pillFont !== font { pillFont = font; pillAtlas = atlasTexture(font); pillTextCache = [:] }
        let look = MapPillStyle.look(light: isLight)
        let pt = RegionLabelPillMetrics.fontSize
        let h = max(RegionLabelPillMetrics.fontSize + RegionLabelPillMetrics.vPad * 2, RegionLabelPillMetrics.minHeight)
        for l in labels {
            let textA = Float(l.lodAlpha * l.declutterAlpha), matA = Float(l.materialAlpha * l.declutterAlpha)
            guard textA > 0.001 || matA > 0.001 else { continue }
            let key = l.name
            let t: (quads: [MSDFFont.MapQuad], width: CGFloat)
            if let c = pillTextCache[key] { t = c } else {
                let n = CGFloat(l.name.uppercased().unicodeScalars.count)
                let q = font.mapQuads(lines: [l.name.uppercased()], pointSize: pt, tracking: MapPillStyle.tracking)
                let w = (q.map(\.plane.maxX).max() ?? 0) - (q.map(\.plane.minX).min() ?? 0)
                t = (q, w + (n > 0 ? MapPillStyle.tracking : 0))   // SwiftUI's tracking also follows the last letter
                pillTextCache[key] = t
            }
            let w = t.width + RegionLabelPillMetrics.hPad * 2
            let outline = look.outline ?? MapMetalRenderer.rgb(l.colorHex)
            let k = Float(pills.count)
            // 6.3 — p1.z = 1: a solid pill (opaque, no blur); Increase Contrast: the outline at full opacity
            pills.append(MMPill(p0: SIMD4(Float(l.screenPosition.x), Float(l.screenPosition.y), Float(w / 2), Float(h / 2)),
                                p1: SIMD4(textA, matA, a11y.solidPills ? 1 : 0, 0),
                                stroke: SIMD4(outline, a11y.contrast ? 1 : Float(look.outlineOpacity))))
            for q in t.quads {
                pillGlyphs.append(MMGlyph(plane: SIMD4(Float(q.plane.minX), Float(q.plane.minY), Float(q.plane.width), Float(q.plane.height)),
                                          uv: SIMD4(Float(q.uv.minX), Float(q.uv.minY), Float(q.uv.width), Float(q.uv.height)),
                                          ink: SIMD4(1, 1, 1, 1), g3: SIMD4(k, Float(pt), Float(font.distanceRange), Float(font.atlasSize))))
            }
        }
        if pillTextCache.count > 512 { pillTextCache = [:] }
    }
    /// Pills show this frame (their pass and, with the blur, a readable target are needed).
    var pillsShowing: Bool { !pills.isEmpty }

    // MARK: a frame

    /// The frame's uniforms: the model's camera, the view's size and pixel scale, the ground and dots of the appearance.
    static func frame(camera: MapCamera, viewSize: CGSize, pxPerPt: CGFloat, isLight: Bool,
                      ground gi: MapGroundInputs? = nil, wells: MapWellsUniforms = .off) -> MMFrame {
        var F = MMFrame()
        F.view = SIMD4(Float(viewSize.width), Float(viewSize.height), Float(camera.position.x), Float(camera.position.y))
        F.cam = SIMD4(Float(camera.scale), Float(pxPerPt), isLight ? MapCompTuning.orbOpacity : 1, isLight ? 1 : 0)
        // 3.1 — the full ground (the Pro ground and gradient, the dots, the dark ripple, the sheen) and the wells
        let g = gi ?? MapGroundInputs.current(isLight: isLight)
        F.ground = SIMD4(g.ground, g.dotOpacity)
        F.dot = SIMD4(g.dot, 0.5)                 // the Map's dot: 0.5 pt (CorpusPhysicsScene's grid)
        F.grid = SIMD4(83, 5, 3, 0)               // period 83 pt, ratio 5, 3 levels
        F.ground2 = SIMD4(g.gradient?.color2 ?? g.ground, 0)
        F.wells = SIMD4(wells.mode, wells.strength, wells.sign, g.shrink)
        F.wells2 = SIMD4(wells.massRange, g.rippleAmount, g.gradient?.dir.x ?? 0, g.gradient?.dir.y ?? 0)
        F.ripple = SIMD4(g.rippleColor, 0)
        // The sheen reads the field's slope; it draws only with the wells (mode 3), as today's `setSheen` + shader.
        F.sheen = g.sheen ? SIMD4(MapSheen.amount, MapSheen.softness, MapSheen.relief, MapSheen.colour) : .zero
        let l = MapSheen.light
        F.sheenL = SIMD4(l.x, l.y, l.z, MapSheen.falloffNearWells)
        F.stills = SIMD4(Float(MapOrbStills.cover), Float(GoodFlowLook.dial("grain")), GoodFlowMapOrbs.regionRing ? 1 : 0, 0)   // 3.2; 3.3 the region ring
        #if DEBUG
        F.stills.w = MapMetalView.gateFault   // 2d · stage 5 · 5.1 — the gate's positive control (0 = none; Release: always 0)
        if MapMetalView.debugStillGrainOff { F.stills.y = 0 }   // 2d · amend k · k.4 — `-MapStillGrain 0` (the alias sweep)
        #endif
        // 2.4 — the Flat look (the scene's orbSpriteShader uniforms: its init values, `applyMapComp`, `applyMapDarkTuning`)
        typealias D = CorpusPhysicsScene.DarkOrbTuning
        F.lt0 = SIMD4(MapCompTuning.lightHueShift, MapCompTuning.lightSatMul, MapCompTuning.lightValAdd,
                      MapCompTuning.lightFocusBase * MapCompTuning.lightFocus)
        F.lt1 = SIMD4(MapCompTuning.palLightness, MapCompTuning.palChroma, MapCompTuning.palHueDeg * Float.pi / 180, 0)
        let lg = CorpusPhysicsScene.lightGroundRGB
        F.lt2 = SIMD4(lg.x, lg.y, lg.z, 0)
        let m = darkTuning()
        let fs = MapCompTuning.defFocusStrength
        F.dk0 = SIMD4(Float(D.sat), Float(D.val), Float(D.rim), Float(D.rimWidth))
        F.dk1 = SIMD4(Float(D.sphere), Float(D.lightDirX), Float(D.lightDirY), Float(D.spec))
        F.dk2 = SIMD4(Float(D.specSize), Float(D.glow), MapCompTuning.dim * fs, MapCompTuning.desat * fs)
        F.dk3 = SIMD4(Float(m.orbGlowOpacity), MapCompTuning.glowSizeRel, 0, 0)
        F.dk4 = SIMD4(m.orbGlow.simd, 0)
        // 2.5 — the hover ring's colour (the scene's ring node: light black 0.35, dark white 0.5) and the pills' look
        F.ringColor = isLight ? SIMD4(0, 0, 0, 0.35) : SIMD4(1, 1, 1, 0.5)
        let mt = MapPillStyle.materialTint(light: isLight)
        F.pillMat = SIMD4(rgb(mt.hex), mt.amount)
        let look = MapPillStyle.look(light: isLight)
        F.pillTune = SIMD4(look.tint ?? SIMD3(1, 1, 1), look.tint == nil ? 0 : Float(look.tintAmount))
        F.pillInk = isLight ? SIMD4(rgb("232A2E"), 1) : SIMD4(1, 1, 1, Float(look.textOpacity))
        F.pillMisc = SIMD4(0, 1, Float(look.outlineWidth), 0)
        return F
    }
    /// 2d · stage 6 · 6.3 — a solid pill's uniforms (Reduce Transparency / Increase Contrast): the app's solid fill, opaque,
    /// the dark tuner's tint off, the text light 232A2E / dark white at 1.0. Off: nothing changes.
    static func applyA11y(_ F: inout MMFrame, _ a: MapA11yLook, isLight: Bool) {
        guard a.solidPills else { return }
        F.pillMat = SIMD4(rgb(MapA11yLook.solidPillHex(dark: !isLight)), 1)
        F.pillTune.w = 0
        F.pillInk = MapA11yLook.solidInk(dark: !isLight)
    }
    /// 2.5 — the hover ring in this frame's uniforms: centre in view pt, radius pt (nil = none).
    static func setRing(_ F: inout MMFrame, centre: CGPoint?, radius: CGFloat) {
        guard let c = centre, radius > 0 else { F.ring = SIMD4(0, 0, 0, 0); return }
        F.ring = SIMD4(Float(c.x), Float(c.y), Float(radius), 1)
    }
    /// The Map's dark tuning as today's scene reads it (`mapTuning`: the baked values; TestFlight / DEBUG: the tuner's).
    static func darkTuning() -> MapDarkTuning {
        #if DEBUG || TESTFLIGHT
        return AppearanceTuning.mapDark ?? MapDarkTuning.today
        #else
        return MapDarkTuning.today
        #endif
    }
    /// The ground and dots as today's grid draws them (3.1: through `MapGroundInputs`, the Pro ground included; a
    /// gradient's middle as the one colour).
    static func groundLook(isLight: Bool) -> (ground: SIMD3<Float>, dot: SIMD3<Float>, dotOpacity: Float) {
        let g = MapGroundInputs.current(isLight: isLight)
        return (g.meanGround, g.dot, g.dotOpacity)
    }
    static func rgb(_ hex: String) -> SIMD3<Float> {
        guard let c = UIColor(hex: hex) else { return SIMD3(0.5, 0.5, 0.5) }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Float(r), Float(g), Float(b))
    }

    /// Encode the Map into `texture` (cleared to the ground; the ground pass covers it).
    func encode(into texture: MTLTexture, commandBuffer cb: MTLCommandBuffer, frame: MMFrame, orbs: MTLBuffer?) {
        var F = frame
        #if DEBUG
        debugLastFrame = frame   // 6.3 — the rows read the pills' uniforms as encoded
        #endif
        encodeField(cb)   // 3.1b — the frame's field first (same command buffer: the ground's sample is ordered after it)
        // 3.7c — the dots, then the ground reads their coverage (no coverage target: nothing drawn this frame)
        guard let dots = encodeDots(cb, width: texture.width, height: texture.height, frame: F) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setVertexBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        enc.setFragmentBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        enc.setRenderPipelineState(groundPipe)
        enc.setFragmentTexture(field ?? neutralField, index: 0)   // 3.1 — the wells' field
        enc.setFragmentTexture(dots, index: 1)                      // 3.7c — the dots' coverage
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let orbs, !instances.isEmpty {
            encodeRingsUnder(enc, orbs: orbs)   // 4.1 — halos, ripples: under the orbs
            if lookKind != 0, let lb = lookBuffer, lookOrbs.count == instances.count,
               let P = MapMetalPipelines.shared, let noise = P.noise,
               let lp = lookKind == 1 ? P.aura : lookKind == 2 ? P.study2
                   : P.groundLookPipeline(wash: lookKind == 4, variant: lookGround) {   // 5.3 — a study look: its quads instead of the orbs'
                enc.setRenderPipelineState(lp)
                #if DEBUG
                debugDrewLook = lookKind   // 5.7g — this frame drew the look's own pipeline
                #endif
                if lookKind >= 3 { enc.setFragmentTexture(field ?? neutralField, index: 1) }   // 5.4 — Riso / Wash rebuild the ground
                enc.setVertexBuffer(orbs, offset: 0, index: 1)
                enc.setVertexBuffer(lb, offset: 0, index: 3)
                var U = lookU
                U.x.w = Float(texture.height)
                enc.setFragmentBytes(&U, length: MemoryLayout<MMLookU>.stride, index: 2)
                enc.setFragmentTexture(noise, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
            } else {
            #if DEBUG
            debugDrewLook = -lookKind   // 5.7g — the orbs' pipeline (0: no study look; < 0: the look's fallback)
            #endif
            enc.setRenderPipelineState(orbPipe)
            enc.setVertexBuffer(orbs, offset: 0, index: 1)
            for t in 0..<3 { enc.setFragmentTexture(stillArrays[t] ?? stillStandIn, index: 1 + t) }   // 3.2 — the stills
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
            }
            encodeRings(enc, ringsContrastBuffer, count: ringsContrast.count, orbs: orbs)   // 6.3 — Increase Contrast's stroke: under the over list
            encodeRings(enc, ringsOverBuffer, count: ringsOver.count, orbs: orbs)   // 4.0 — selection, focus: above the orbs
            if !Self.debugBare, let gb = glyphBuffer, let atlas, !glyphs.isEmpty {   // 2.4 — the titles, above every orb
                enc.setRenderPipelineState(titlePipe)
                enc.setVertexBuffer(gb, offset: 0, index: 2)
                enc.setFragmentTexture(atlas, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: glyphs.count)
            }
        }
        if F.ring.w > 0.5 {   // 2.5 — the hover ring (screen space, above the orbs and titles, below the pills)
            enc.setRenderPipelineState(ringPipe)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if F.band.z > F.band.x {   // 4.3 — the box (screen space, over the Map, under the pills)
            enc.setRenderPipelineState(bandPipe)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        guard !pills.isEmpty, !Self.debugBare else { encodeBubble(enc); enc.endEncoding(); return }
        // 2.5 — the pills: with the blur, end the pass, blur a half-size copy of it, draw them over it in a second pass
        // (the target must be readable: a drawable with framebufferOnly off, or a shader-readable texture).
        let readable = !texture.isFramebufferOnly && texture.usage.contains(.shaderRead)
        let glass = MapPillStyle.glass
        if pillBlur, !a11y.solidPills, readable, makeBlurTextures(for: texture, glass), let blurOut = blurTex.last {   // 6.3 — a solid pill has no blur pass
            #if DEBUG
            debugBlurPasses += 1
            #endif
            enc.endEncoding()
            encodeBlur(cb, from: texture, through: blurTex, glass)
            let pp = MTLRenderPassDescriptor()
            pp.colorAttachments[0].texture = texture
            pp.colorAttachments[0].loadAction = .load
            pp.colorAttachments[0].storeAction = .store
            guard let pe = cb.makeRenderCommandEncoder(descriptor: pp) else { return }
            F.pillMisc.w = 1
            encodePills(pe, &F, blur: blurOut)
            encodeBubble(pe)   // 4.4 — last: over the pills, as the SwiftUI bubble is
            pe.endEncoding()
        } else {
            F.pillMisc.w = 0
            encodePills(enc, &F, blur: nil)
            encodeBubble(enc)
            enc.endEncoding()
        }
    }

    /// 2d · stage 2 fix-ups (review note 7) — the pills' and their glyphs' buffers past 4 KB: a ring of four reused
    /// buffers (three frames in flight + one spare, as the orbs' ring), grown when a frame needs more; was a new
    /// `MTLBuffer` every frame.
    private var pillRing: [MTLBuffer?] = [nil, nil, nil, nil]
    private var pillRingIndex = 0

    private func encodePills(_ enc: MTLRenderCommandEncoder, _ F: inout MMFrame, blur: MTLTexture?) {
        guard let font = pillFont else { return }
        F.pillMisc.x = Float(font.distanceRange); F.pillMisc.y = Float(font.atlasSize)
        enc.setVertexBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        enc.setFragmentBytes(&F, length: MemoryLayout<MMFrame>.stride, index: 0)
        let nPills = MemoryLayout<MMPill>.stride * pills.count, nGlyphs = MemoryLayout<MMGlyph>.stride * pillGlyphs.count
        let glyphOffset = (nPills + 255) / 256 * 256
        var buf: MTLBuffer?
        if nPills > 4096 || nGlyphs > 4096 {
            pillRingIndex = (pillRingIndex + 1) % pillRing.count
            let need = glyphOffset + nGlyphs
            if (pillRing[pillRingIndex]?.length ?? 0) < need {
                pillRing[pillRingIndex] = device.makeBuffer(length: need * 5 / 4 + 256, options: .storageModeShared)
            }
            buf = pillRing[pillRingIndex]
        }
        func bind<T>(_ a: [T], _ index: Int, offset: Int) {
            let n = MemoryLayout<T>.stride * a.count
            a.withUnsafeBytes { b in
                guard let base = b.baseAddress else { return }
                if n <= 4096 { enc.setVertexBytes(base, length: n, index: index) }
                else if let buf {
                    (buf.contents() + offset).copyMemory(from: base, byteCount: n)
                    enc.setVertexBuffer(buf, offset: offset, index: index)
                }
            }
        }
        bind(pills, 1, offset: 0)
        enc.setRenderPipelineState(pillPipe)
        enc.setFragmentTexture(blur, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pills.count)
        #if DEBUG
        let hideGlyphs = debugHidePillGlyphs
        #else
        let hideGlyphs = false
        #endif
        if !pillGlyphs.isEmpty, let pillAtlas, !hideGlyphs {
            bind(pillGlyphs, 2, offset: glyphOffset)
            enc.setRenderPipelineState(pillTextPipe)
            enc.setFragmentTexture(pillAtlas, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pillGlyphs.count)
        }
    }

    /// The chain's textures for the target and the glass (k.3: `glass.divisors`; made again when either changes).
    private func makeBlurTextures(for target: MTLTexture, _ glass: MapPillStyle.Blur) -> Bool {
        let w = target.width, h = target.height, ks = glass.divisors
        if blurTex.count == ks.count, zip(blurTex, ks).allSatisfy({ $0.width == max(1, w / $1) && $0.height == max(1, h / $1) }) { return true }
        blurTex = makeChain(w, h, ks, storage: .private)
        return blurTex.count == ks.count
    }
    private func makeChain(_ w: Int, _ h: Int, _ ks: [Int], storage: MTLStorageMode) -> [MTLTexture] {
        ks.compactMap { k in
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: max(1, w / k), height: max(1, h / k), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = storage
            return device.makeTexture(descriptor: d)
        }
    }
    /// 2.5 / k.3 — dual Kawase: `levels` down passes (the target → ½ → …), then back up to ½; each pass's taps sit
    /// `offset` destination texels out (2.5–6.4: 3 levels, half a texel).
    private func encodeBlur(_ cb: MTLCommandBuffer, from target: MTLTexture, through tex: [MTLTexture], _ glass: MapPillStyle.Blur) {
        let L = max(1, glass.levels)
        for i in tex.indices {
            let src = i == 0 ? target : tex[i - 1], dst = tex[i], down = i < L
            let bp = MTLRenderPassDescriptor()
            bp.colorAttachments[0].texture = dst
            bp.colorAttachments[0].loadAction = .dontCare
            bp.colorAttachments[0].storeAction = .store
            guard let be = cb.makeRenderCommandEncoder(descriptor: bp) else { continue }
            be.setRenderPipelineState(down ? blurDownPipe : blurUpPipe)
            var half = SIMD2<Float>(glass.offset / Float(dst.width), glass.offset / Float(dst.height))
            be.setFragmentTexture(src, index: 0)
            be.setFragmentBytes(&half, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            be.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            be.endEncoding()
        }
    }
    #if DEBUG
    /// k.3 — the blur's reach on a hard edge: a `w`×`h` px target, black left of the middle and white right of it, through
    /// the Map's own chain for `glass`; returns the last texture's middle row (its own pixels, ½ the target's width) as
    /// luminance 0…1. The rise width is measured by the self-test, not here.
    func debugBlurStepRow(_ glass: MapPillStyle.Blur, w: Int = 1024, h: Int = 256) -> [Double] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let src = device.makeTexture(descriptor: d) else { return [] }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in (w / 2)..<w { let o = (y * w + x) * 4; px[o] = 255; px[o + 1] = 255; px[o + 2] = 255; px[o + 3] = 255 } }
        for y in 0..<h { for x in 0..<(w / 2) { px[(y * w + x) * 4 + 3] = 255 } }
        src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        let tex = makeChain(w, h, glass.divisors, storage: .shared)
        guard tex.count == glass.divisors.count, let cb = queue.makeCommandBuffer(), let out = tex.last else { return [] }
        encodeBlur(cb, from: src, through: tex, glass)
        cb.commit(); cb.waitUntilCompleted()
        var row = [UInt8](repeating: 0, count: out.width * 4)
        out.getBytes(&row, bytesPerRow: out.width * 4, from: MTLRegionMake2D(0, out.height / 2, out.width, 1), mipmapLevel: 0)
        return (0..<out.width).map { Double(row[$0 * 4 + 1]) / 255 }
    }
    #endif
    /// Bytes held by the renderer's buffers and textures (the bench's memory row).
    var memoryBytes: Int {
        var n = (ring.compactMap { $0?.length }.reduce(0, +)) + (glyphBuffer?.length ?? 0) + pillRing.compactMap { $0?.length }.reduce(0, +)
        n += atlasTextures.values.reduce(0) { $0 + $1.allocatedSize }
        n += blurTex.reduce(0) { $0 + $1.allocatedSize }
        n += dotsTex?.allocatedSize ?? 0   // 3.7c
        return n
    }
}

/// The display link's target, holding the view weakly (the run loop keeps the link alive).
private final class MapMetalLinkTarget: NSObject {
    weak var view: MapMetalView?
    @objc func step(_ l: CADisplayLink) { MainActor.assumeIsolated { view?.tick(l) } }
}

/// The new Map's view (2d · 2.3). One per controller while the switch says New.
final class MapMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }   // layerClass above: always a CAMetalLayer
    let renderer: MapMetalRenderer

    /// The new Map, or nil when there is no Metal device or a pipeline failed (the controller shows Today).
    static func make() -> MapMetalView? {
        guard let r = MapMetalRenderer() else { return nil }
        return MapMetalView(renderer: r)
    }

    private(set) weak var controller: MapController?
    private(set) var model = MapModel()
    var canvasState: CanvasState? { didSet { if canvasState !== oldValue { watchCard() } } }
    var selection: SelectionService?
    var onFirstRender: (() -> Void)? { didSet { if drewFirst { onFirstRender?() } } }
    var appearanceIsLight: Bool = true {
        didSet { if oldValue != appearanceIsLight { stylesStale = true; setLayerGround() }; wakeFromRest("appearanceIsLight") }
    }
    /// 2d · stage 2 fix-ups (E, the mount flash) — the layer's own colour is the Map's ground, so before its first
    /// drawable is presented the view shows the ground it is about to draw (not black, not the SwiftUI page). With it
    /// the new Map is shown from mount (`CanvasView` does not hold it behind the reveal gate): no blank page, no fade.
    private func setLayerGround() {
        let g = MapMetalRenderer.groundLook(isLight: appearanceIsLight).ground
        metalLayer.backgroundColor = CGColor(srgbRed: CGFloat(g.x), green: CGFloat(g.y), blue: CGFloat(g.z), alpha: 1)
    }

    private var link: CADisplayLink?
    private let linkTarget = MapMetalLinkTarget()
    private var pointerInput: MapPointerInput?
    private var drewFirst = false
    /// The instances' fills / order must be rebuilt (a sync, an attach, a re-tint, the appearance).
    private var stylesStale = true
    /// The growing pass ran (every orb's scale, focus and title fade may have changed): upload all of them.
    private var allChanged = true

    // The frame's state (as the scene's: its `update` bookkeeping)
    private(set) var lastUpdateTime: TimeInterval = 0
    private var frameDT: TimeInterval = 1.0 / 120.0
    private var animatingThisFrame = false
    private var orbsMovedLastFrame = false
    private var restWakePending = false
    private var lastCardProgressForIdle: CGFloat = 0
    private(set) var restPaused = false
    /// The newcomer halos' fade (alpha per id; drawn in stage 4).
    private var haloAlpha: [String: CGFloat] = [:]
    #if DEBUG
    /// 4.1 — the wake reasons (DEBUG rows).
    fileprivate var debugWakes: [String] = []
    /// 2d · stage 6 · 6.0 — every wake (row 8).
    private(set) var debugWakeCount = 0
    #endif
    /// 2d · stage 4 · 4.0 — the orbs that wear a selection ring (the selection's, while its mode is on) and the focus ring
    /// (search / a Librarian citation): ids, resolved to instances when the ring lists are built (only when one of these,
    /// the instances, the appearance or the dark tuning changes; never once a frame).
    private var selectionRingIDs: Set<String> = []
    private var focusRingID: String?
    /// 2d · stage 6 · 6.2 — the keyboard cursor's ring (the focus ring's geometry and colour, its own entry in the over-list so
    /// it does not fight the router's focus; MapKeyboard.swift).
    private(set) var cursorRingID: String?
    private var ringsStale = false
    /// 2d · stage 6 · 6.3 — Reduce Transparency / Increase Contrast as read (MapA11yLook.swift), and the contrast list to build.
    private(set) var a11yLook = MapA11yLook.off
    private var contrastStale = false
    private static let haloFadeDuration: TimeInterval = 300
    /// 2.6 — the input window: 0.4 s after the last input the Map may rest.
    private static let idleDelay: TimeInterval = 0.4
    /// 2d · stage 5 · 5.5 — the fallbacks' frame rate (P16, design §2f): while awake 60 under Low Power or thermal ≥ serious
    /// (today's `proActiveMapFPS`; `MapHeatGuard.stressed`), else 120; the Aura drift (a tuner-only switch) alone keeps the
    /// Map awake at 30 (today's `tiltMapFPS`: "the Aura drift → at least 30 fps"). Set on the link only when it changes.
    /// `MapAdaptiveRate` (120 ↔ 60 by the frames' own timing) is the phone's: stage 7.
    private(set) var linkRate: Float = 0
    var activeRate: Float {
        var rate: Float = MapHeatGuard.shared.stressed ? 60 : 120
        #if DEBUG
        if UserDefaults.standard.integer(forKey: "MapRendererRate") == 60 { rate = 60 }   // the clean-60 control
        #endif
        return rate
    }
    private func applyLinkRate() {
        guard let l = link else { return }
        let why = restReason
        let rate: Float = (driftOn && why == "drift") || why == "tilt" ? Self.tiltMapFPS : activeRate   // 7.1 — the tilt alone: 30
        guard rate != linkRate else { return }
        linkRate = rate
        l.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    }
    /// 5.5 — the Aura drift shows (dark Aura with the tuner's drift on): u_time runs and the Map stays awake at 30.
    var driftOn: Bool { lookState.map { $0.look == .aura && !$0.light } == true && lookTuning.aura.drift }
    private let driftOrigin = CACurrentMediaTime()

    // Hover (the scene's ring node and tag, without the node: the ring is drawn in stage 2.5)
    private var hoverRingOn = false
    private var hoverRingCentre = CGPoint.zero
    private var hoverRingRadius: CGFloat = 0
    private var hoverTitle: String?
    private var hoverTint: UIColor = .gray
    private var hoverTagSize: CGSize = .zero
    static let hoverLabelMaxOrbDiameter: CGFloat = 96

    let showsNewcomerHalos: Bool = {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("-MapNoHalo")
        #else
        return true
        #endif
    }()

    private init(renderer: MapMetalRenderer) {
        self.renderer = renderer
        super.init(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        isOpaque = true
        isMultipleTouchEnabled = true
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = MapMetalRenderer.pixelFormat
        // 2d · stage 2 fix-ups (review should-fix 3) — off once, for good: the pill blur reads the drawable back, and a
        // per-frame toggle would rebuild the drawable pool on every frame that crosses the pills' zoom (the bench: off
        // costs nothing, ±0.01 ms GPU).
        metalLayer.framebufferOnly = false
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        setLayerGround()
        // The colour space stays untagged (as SKView's: the trial's d66b024f fix).
        linkTarget.view = self
        accessibilityIdentifier = "mapMetal"
        // 2d · stage 6 · 6.0 — an accessibility container (its children: `axTree`, built only when a client asks)
        #if targetEnvironment(macCatalyst)
        // 2d close-out · outcome 3 (T, 12-06: ruling "A") — no label and no group type on the Mac: Mac VoiceOver stops on a
        // labelled group ("Map, group") and needs "interact" (VO-⇧-↓) to go in, so VO-→ stepped over the whole Map. As an
        // unlabelled container it is walked through like the sidebar's groups: VO-→ goes region heading → its orbs → the
        // next region. Machine-read with real VoiceOver (`-MapAXFocusLog`, Ops `design-refs/sweep-2d/closeout-log.md`).
        accessibilityContainerType = .none
        #else
        accessibilityLabel = "Map"
        accessibilityContainerType = .semanticGroup
        #endif
        #if DEBUG
        MapAXFocusLog.installIfAsked()
        #endif
    }

    // MARK: 2d · stage 6 · 6.0 — the accessibility tree (MapAccessibility.swift)
    /// The orbs' and regions' elements (lazy, live frames, reused by id; design `sweep-2d/stage6-design.md` §2a).
    private(set) lazy var axTree: MapAXTree = { let t = MapAXTree(view: self); axTreeMade = t; return t }()
    /// 6.5 — the tree once a client asked (rest reads this, never `axTree`, so no client means nothing is made).
    private weak var axTreeMade: MapAXTree?
    /// Bumped on every sync: the tree's region map is made again for a new library.
    private(set) var axGeneration = 0
    override var isAccessibilityElement: Bool { get { false } set {} }
    override var accessibilityElements: [Any]? { get { axTree.elements(for: self) } set {} }
    /// 6.1 — the "Regions" rotor (made once).
    private lazy var axRotors = [axTree.regionsRotor()]
    override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? { get { axRotors } set {} }
    required init?(coder: NSCoder) { nil }

    // 2d · stage 2 fix-ups (review note 8) — what today's scene wakes for (`installRestObservers`): the defaults (the
    // TestFlight / DEBUG tuners), heat, ground, foreground, power, reduce motion; a new display scale (a Mac window
    // dragged to another display); and no frames while the window's scene is in the background (iPhone backgrounded, a
    // Mac window minimised or its app hidden), where `nextDrawable` can block.
    private var observers: [NSObjectProtocol] = []
    private var traitRegistration: (any UITraitChangeRegistration)?
    /// The window's scene is in the background: the link stays paused and a wake does not unpause it.
    private(set) var sceneHidden = false
    private func installObservers() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        let wakes: [(Notification.Name, String)] = [
            (UserDefaults.didChangeNotification, "defaults"), (.mapHeatGuardChanged, "heat"), (.mapGroundChanged, "ground"),
            (UIApplication.willEnterForegroundNotification, "foreground"), (UIApplication.didBecomeActiveNotification, "active"),
            (.NSProcessInfoPowerStateDidChange, "power"), (UIAccessibility.reduceMotionStatusDidChangeNotification, "reduceMotion"),
            (.mapGroundLookReady, "pipeline"),   // 5.7d — a look's variant landed: draw it
        ]
        for (name, reason) in wakes {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wakeFromRest(reason) }
            })
        }
        // 2d · stage 7 · 7.1 — the tilt moved the glass a visible step: wake a resting Map under Glass (today's observer)
        observers.append(nc.addObserver(forName: .glassTiltStep, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let m = MapLookInputs.tuning()
                guard let self, self.restPaused, m.orbLook == .glass, m.glass.tiltLight else { return }
                self.wakeFromRest("tilt")
            }
        })
        for (name, hidden) in [(UIScene.didEnterBackgroundNotification, true), (UIScene.willEnterForegroundNotification, false)] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let scene = n.object as? UIScene, scene === self.window?.windowScene else { return }
                    self.setSceneHidden(hidden)
                }
            })
        }
        traitRegistration = registerForTraitChanges([UITraitDisplayScale.self]) { (v: MapMetalView, _: UITraitCollection) in
            v.displayScaleChanged()
        }
        // 2d · stage 6 · 6.3 — Reduce Transparency / Increase Contrast (the two notifications and the contrast trait)
        for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification, UIAccessibility.darkerSystemColorsStatusDidChangeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshA11yLook() }
            })
        }
        a11yTraitRegistration = registerForTraitChanges([UITraitAccessibilityContrast.self]) { (v: MapMetalView, _: UITraitCollection) in
            v.refreshA11yLook()
        }
        refreshA11yLook()
    }
    private var a11yTraitRegistration: (any UITraitChangeRegistration)?

    /// 2d · stage 7 · 7.00 — the presented card changed, by any path: wake, so the card's morph runs. The card steps in the
    /// frame loop, which stops at rest; a change with no touch on the Map's view (VoiceOver's activate / "Open", the card's
    /// own swipe or ×, a hop from the Librarian) set `cardedNodeID` and nothing drew it. The Mac: `CanvasView` already
    /// wakes either Map on every card change, so this runs off the Mac only (Today is not touched). Observed and re-armed
    /// after each change (read on the next runloop turn, after it); inert while the proof harness owns the clock (it
    /// steps the frames itself and wakes at `proofEnd`). DEBUG `-MapNoCardWatch YES` turns it off (the rows' control).
    private var cardWatchGen = 0
    private func watchCard() {
        cardWatchGen &+= 1
        guard !RunningOnMac.isMac, let cs = canvasState else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "MapNoCardWatch") { return }
        #endif
        let gen = cardWatchGen
        withObservationTracking { _ = cs.cardedNodeID } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, gen == self.cardWatchGen else { return }
                #if DEBUG
                if MapProofClock.owns { self.watchCard(); return }
                #endif
                self.wakeFromRest("card")
                self.watchCard()
            }
        }
    }
    #if DEBUG
    /// 6.3 — `-MapA11yRT` / `-MapA11yIC` (YES / NO) override the system's read; the rows set it at run time.
    private static var a11yOverride: (rt: Bool?, ic: Bool?) = {
        let d = UserDefaults.standard
        return (d.object(forKey: "MapA11yRT").map { _ in d.bool(forKey: "MapA11yRT") }, d.object(forKey: "MapA11yIC").map { _ in d.bool(forKey: "MapA11yIC") })
    }()
    func debugSetA11y(rt: Bool?, ic: Bool?) { Self.a11yOverride = (rt, ic); refreshA11yLook() }
    #endif
    /// 6.3 — read Reduce Transparency and Increase Contrast; a change restyles the pills and the strokes and wakes the Map once.
    func refreshA11yLook() {
        var rt = UIAccessibility.isReduceTransparencyEnabled
        var ic = UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high
        #if DEBUG
        if let o = Self.a11yOverride.rt { rt = o }
        if let o = Self.a11yOverride.ic { ic = o }
        #endif
        let look = MapA11yLook.resolve(reduceTransparency: rt, increaseContrast: ic)
        guard look != a11yLook else { return }
        a11yLook = look
        renderer.a11y = look
        contrastStale = true
        wakeFromRest("a11y")
    }
    /// 6.3 — Increase Contrast's stroke on every orb (Outline's: Medium's width in screen points and opacity, its colour rule,
    /// the title ink where it measures under 3:1 against the ground). Not under Outline itself (its rings are the stroke).
    private func buildContrastRings() {
        guard a11yLook.contrast, drawnLook != .outline else { renderer.setRingsContrast([]); return }
        let dark = !appearanceIsLight
        let ground = MapMetalRenderer.groundLook(isLight: !dark).ground
        let w = MapA11yLook.strokeWidth, o = MapA11yLook.strokeOpacity(dark: dark)
        var out: [MMRing] = []
        out.reserveCapacity(renderer.instances.count)
        for (k, orb) in renderer.instances.enumerated() {
            let slot = Int(orb.p2.w)
            guard slot >= 0, slot < model.library.count else { continue }
            let s = MapA11yLook.stroke(fill: SIMD3(orb.fill.x, orb.fill.y, orb.fill.z), dark: dark, ground: ground)
            out.append(MMRing(p0: SIMD4(Float(k), 4, Float(model.orbs.layoutRadius[slot]), w), color: SIMD4(s.rgb, o)))
        }
        renderer.setRingsContrast(out)
    }
    private func displayScaleChanged() {
        guard let w = window, metalLayer.contentsScale != w.traitCollection.displayScale else { return }
        metalLayer.contentsScale = w.traitCollection.displayScale
        setNeedsLayout()
        wakeFromRest("scale")
    }
    func setSceneHidden(_ hidden: Bool) {
        guard hidden != sceneHidden else { return }
        sceneHidden = hidden
        if hidden { link?.isPaused = true } else { wakeFromRest("foreground") }
    }

    /// Stop the link (the flip tears the view down; the run loop would otherwise keep it).
    func tearDown() {
        link?.invalidate(); link = nil
        restHaloTimer?.invalidate(); restHaloTimer = nil   // 4.1
        stills?.purge(); stills = nil   // 3.2
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        #if DEBUG
        if MapHost.debugCurrent === self { MapHost.debugCurrent = nil }
        #endif
    }

    // MARK: life

    #if targetEnvironment(macCatalyst)
    /// 2d · stage 4 · 4.6d — when the view last gave up the keys (a pushed entry takes it out of the window and UIKit
    /// resigns it on the way, before `willMove(toWindow:)` and before the entry watch reads it), and a return from an
    /// entry that found it out of the window: take them when it is back.
    private(set) var keysLostAt: CFTimeInterval = -1_000
    var takeKeysOnWindow = false
    override func resignFirstResponder() -> Bool {
        let wasFirst = isFirstResponder
        let r = super.resignFirstResponder()
        if wasFirst, r { keysLostAt = CACurrentMediaTime() }
        return r
    }
    /// The view held the keys just now (it has them, or lost them in the last 0.5 s: the entry opening took them).
    var heldKeysJustNow: Bool { isFirstResponder || CACurrentMediaTime() - keysLostAt < 0.5 }
    #endif

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if targetEnvironment(macCatalyst)
        if window != nil {
            if takeKeysOnWindow { takeKeysOnWindow = false; DispatchQueue.main.async { MapKeys.take(fromField: false) } }
        }
        #endif
        // 2d · stage 2 fix-ups (review note 5) — off the window the link goes (Map → List → Map left a paused link and its
        // target in the run loop per close); the next window makes a new one.
        guard let w = window else {
            link?.invalidate(); link = nil
            // Off the window it draws nothing: at rest, and the overlays' timelines pause (today's `viewLeftWindow`).
            // Without this a view that left while awake (a wake just before) read "not at rest" forever.
            restPaused = true
            if canvasState?.mapAtRest == false { canvasState?.mapAtRest = true }
            return
        }
        metalLayer.contentsScale = w.traitCollection.displayScale
        installObservers()
        // 2d · stage 5 · 5.7g — a study look can be picked: its noise texture made now, off the main thread
        if ProEntitlement.isPro { MapMetalPipelines.shared?.warmNoise() }
        if link == nil {
            let l = CADisplayLink(target: linkTarget, selector: #selector(MapMetalLinkTarget.step(_:)))
            linkRate = 0
            link = l
            applyLinkRate()   // 2d · stage 5 · 5.5 — 120, or 60 under Low Power / heat
            l.add(to: .main, forMode: .common)
        }
        if pointerInput == nil, let controller { pointerInput = MapPointerInput(target: controller, view: self) }
        #if DEBUG
        MapHost.debugCurrent = self
        #endif
        wakeFromRest("window")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = metalLayer.contentsScale
        let px = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
        if metalLayer.drawableSize != px { metalLayer.drawableSize = px }
        if benchSize == nil, model.camera.viewSize != SIMD2(bounds.width, bounds.height) {
            model.camera.viewSize = SIMD2(bounds.width, bounds.height)   // the model's projection (the scene's didChangeSize)
            wakeFromRest("size")
        }
    }

    // MARK: touches → the shared input (a finger on the iPhone, a click-drag on the Mac)

    // 2d · stage 4 · 4.2 — the press's modifier keys go with it (Cards' selection model reads ⌘ / ⇧; today's scene
    // passes none).
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        controller?.touchesBegan(touches, in: self, modifiers: event?.modifierFlags ?? [])
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { controller?.touchesMoved(touches, in: self) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        controller?.touchesEnded(touches, in: self, modifiers: event?.modifierFlags ?? [])
    }

    #if targetEnvironment(macCatalyst)
    // MARK: 2d · stage 4 · 4.2 — the keys (⌘A; stage 6's arrows / Return / Space plug in here)
    /// The Map's view can take the keys: on screen, Cards' selection model on, not under an entry.
    var keysLive: Bool { window != nil && controller?.model.config.cardsSelection == true && controller?.store?.isInDetailView != true }
    override var canBecomeFirstResponder: Bool { keysLive }
    /// Edit › Select All (⌘A) with the Map's view holding the keys: every orb, entering the mode.
    override func selectAll(_ sender: Any?) { if keysLive { controller?.selectAllOrbs() } }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.selectAll(_:)) { return keysLive }
        return super.canPerformAction(action, withSender: sender)
    }
    // MARK: 2d · stage 6 · 6.2 — ← → ↑ ↓, ⇧-arrows, Return, Space (MapKeyboard.swift); while the view holds the keys
    override var keyCommands: [UIKeyCommand]? {
        guard keysLive, isFirstResponder, controller != nil else { return super.keyCommands }
        func key(_ input: String, _ mods: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let k = UIKeyCommand(input: input, modifierFlags: mods, action: action)
            k.wantsPriorityOverSystemBehavior = true   // Cards' lesson: a key without it can lose to the system's behaviour
            return k
        }
        return [key(UIKeyCommand.inputLeftArrow, [], #selector(mapKeyLeft)), key(UIKeyCommand.inputRightArrow, [], #selector(mapKeyRight)),
                key(UIKeyCommand.inputUpArrow, [], #selector(mapKeyUp)), key(UIKeyCommand.inputDownArrow, [], #selector(mapKeyDown)),
                key(UIKeyCommand.inputLeftArrow, .shift, #selector(mapKeyShiftLeft)), key(UIKeyCommand.inputRightArrow, .shift, #selector(mapKeyShiftRight)),
                key(UIKeyCommand.inputUpArrow, .shift, #selector(mapKeyShiftUp)), key(UIKeyCommand.inputDownArrow, .shift, #selector(mapKeyShiftDown)),
                key("\r", [], #selector(mapKeyReturn)), key(" ", [], #selector(mapKeySpace))]
    }
    @objc func mapKeyLeft() { if keysLive { controller?.moveCursor(.left) } }
    @objc func mapKeyRight() { if keysLive { controller?.moveCursor(.right) } }
    @objc func mapKeyUp() { if keysLive { controller?.moveCursor(.up) } }
    @objc func mapKeyDown() { if keysLive { controller?.moveCursor(.down) } }
    @objc func mapKeyShiftLeft() { if keysLive { controller?.moveCursor(.left, extend: true) } }
    @objc func mapKeyShiftRight() { if keysLive { controller?.moveCursor(.right, extend: true) } }
    @objc func mapKeyShiftUp() { if keysLive { controller?.moveCursor(.up, extend: true) } }
    @objc func mapKeyShiftDown() { if keysLive { controller?.moveCursor(.down, extend: true) } }
    @objc func mapKeyReturn() { if keysLive { controller?.returnKey() } }
    @objc func mapKeySpace() { if keysLive { controller?.spaceKey() } }
    #endif
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { controller?.touchesCancelled(touches) }

    // MARK: the frame

    fileprivate func tick(_ l: CADisplayLink) {
        #if DEBUG
        if MapProofClock.owns || benchSize != nil { return }   // the proof harness / the bench step the Map themselves
        #endif
        let now = CACurrentMediaTime()
        ticks &+= 1
        frame(now: now)
        draw()
        let ms = (CACurrentMediaTime() - now) * 1000
        Perf.probe(.newMapFrame, ms)
        Perf.mapFrame(updateMs: ms)
        #if DEBUG || DEVSWITCHES
        // 3.5 — the 1439 reading's size gate (`bench_1439_read.py`): the Map's layer, once a second while recording
        if PerfRecorder.on, now - sizeMarkTime >= 1 {
            sizeMarkTime = now
            let b = metalLayer.bounds.size, d = metalLayer.drawableSize
            Perf.mark("metal layers new map: \(Int(MapProbeID.of(metalLayer))) depth 0 bounds \(b.width)×\(b.height) drawable \(Int(d.width))×\(Int(d.height))")
        }
        #endif
        if !drewFirst { drewFirst = true; onFirstRender?() }
        applyLinkRate()   // 5.5
        decideRest(now: now)
        #if DEBUG
        if Self.debugTickLogOn || Self.morphTicksOn {
            debugTickLog.append(DebugTick(t: now, cpuMs: (CACurrentMediaTime() - now) * 1000, waitMs: debugLastWaitMs,
                                          target: l.targetTimestamp, linkTs: l.timestamp, paused: link?.isPaused ?? true,
                                          seq: debugTickSeq))
            if !Self.debugTickLogOn, debugTickLog.count > 1200 { debugTickLog.removeFirst(600) }
        }
        #endif
    }
    #if DEBUG
    /// 2d · stage 4 · 4.6a — the live link's ticks (`-MapMorphCadenceSelfTest`): when each ran, its CPU, its drawable wait,
    /// the link's own timestamps, and whether the tick paused the link (rest).
    struct DebugTick { var t: Double; var cpuMs: Double; var waitMs: Double; var target: Double; var linkTs: Double; var paused: Bool
                       var seq: Int = 0 }
    static var debugTickLogOn = false
    var debugTickLog: [DebugTick] = []
    /// `-MacMorphLog` on New (a real-event window's observation seam): the ticks above kept in a ring, each frame's GPU
    /// time and presented time (by the tick's seq), and the main run loop's busy spans; `[MorphTicks]` after each
    /// `[MorphLog]` line says where every frame of that morph went.
    static let morphTicksOn: Bool = {
        #if targetEnvironment(macCatalyst)
        return ProcessInfo.processInfo.arguments.contains("-MacMorphLog")
        #else
        return false
        #endif
    }()
    private var debugTickSeq = 0
    private(set) var debugGPU: [Int: (gpuMs: Double, presented: Double)] = [:]
    static var debugSpans: [(Double, Double)] = []
    private static var debugSpanObserver: CFRunLoopObserver?
    static func installSpanObserver() {
        guard debugSpanObserver == nil else { return }
        var wokeAt = 0.0
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, act in
            let t = CACurrentMediaTime()
            if act == .afterWaiting { wokeAt = t } else if wokeAt > 0 {
                MapMetalView.debugSpans.append((wokeAt, t)); wokeAt = 0
                if MapMetalView.debugSpans.count > 8000 { MapMetalView.debugSpans.removeFirst(4000) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        debugSpanObserver = obs
    }
    /// One morph's frames (from `t0` to `t1`, media time), each "dt/cpu/wait/gpu/busy-outside/present-lag" in ms; `p-`
    /// = not presented (yet). The tail: what the long intervals had before them.
    func debugMorphTicks(from t0: Double, to t1: Double) -> String {
        let ts = debugTickLog.filter { $0.t >= t0 - 0.0001 && $0.t <= t1 + 0.0001 }
        guard ts.count > 1 else { return "no ticks (\(debugTickLog.count) kept)" }
        var out: [String] = []
        var longs = 0, longCpu = 0.0, longWait = 0.0, longBusy = 0.0, longGpu = 0.0
        for i in 1..<ts.count {
            let a = ts[i - 1], b = ts[i]
            let dt = (b.t - a.t) * 1000
            let aEnd = a.t + a.cpuMs / 1000
            let busy = Self.debugSpans.reduce(0.0) { acc, s in acc + max(0, min(s.1, b.t) - max(s.0, aEnd)) } * 1000
            let g = debugGPU[a.seq]
            let lag = g.map { $0.presented > 0 ? String(format: "%.1f", ($0.presented - a.t) * 1000) : "-" } ?? "?"
            out.append(String(format: "%.1f/%.1f/%.1f/%.1f/%.1f/%@", dt, a.cpuMs, a.waitMs, g?.gpuMs ?? -1, busy, lag))
            if dt > 12 { longs += 1; longCpu += a.cpuMs; longWait += a.waitMs; longBusy += busy; longGpu += max(g?.gpuMs ?? 0, 0) }
        }
        let k = Double(max(longs, 1))
        return out.joined(separator: " ") + String(format: " · %d > 12 ms: avg cpu %.1f wait %.1f gpu %.1f busy-outside %.1f", longs, longCpu / k, longWait / k, longGpu / k, longBusy / k)
    }
    var debugWakeLog: [(t: Double, reason: String, wasPaused: Bool)] = []
    private var debugLastWaitMs: Double = 0
    #endif
    #if DEBUG || DEVSWITCHES
    private var sizeMarkTime: CFTimeInterval = 0
    #endif
    /// 2.6 — the last sync + instance / glyph build (ms).
    private(set) var lastSyncMs: Double = 0
    /// 2.6 — link ticks and presented drawables since launch (the rest self-test counts them; DEBUG reads them).
    private(set) var ticks = 0
    private(set) var presents = 0
    /// 2.6 — DEBUG `-NewMapBench`: the Map's size while the bench drives it offscreen (T's 1439 × 1027 pt); nil = the view's.
    var benchSize: CGSize?
    /// The size the frame phases see (the view's, or the bench's).
    private var mapSize: CGSize { benchSize ?? bounds.size }

    /// The controller's frame phases, back to back, in today's order (the scene's `update` + `didFinishUpdate` without
    /// its SpriteKit passes), then the orbs' upload.
    func frame(now currentTime: TimeInterval) {
        guard let controller else { return }
        controller.beginFrame(now: currentTime, last: lastUpdateTime)
        frameDT = lastUpdateTime > 0 ? min(max(currentTime - lastUpdateTime, 0), 0.1) : 1.0 / 120.0
        controller.stepCoast(frameDT: frameDT, perTime: Self.phoneTimeSteps)   // 7.2 — per frame unless the switch
        stepHalos(now: currentTime)
        grow()
        let r = model.relaxOrbs(cardOpen: model.card.activeID != nil, movedLastFrame: orbsMovedLastFrame, now: { mapClockNow() })
        if r.moved { animatingThisFrame = true }
        if let h = r.haptic { controller.fireHaptic(h) }
        stepCard()
        if !model.config.publishLabelsAtEnd { stepLabels(now: currentTime, previous: lastUpdateTime) }
        noteActivity(currentTime)
        let previousUpdateTime = lastUpdateTime
        lastUpdateTime = currentTime
        model.advanceCamera(now: currentTime)
        model.advanceOrbTweens(now: currentTime)
        model.advanceRipples(now: currentTime)
        #if DEBUG
        if !MapProofClock.directStep { model.settleBodies() }
        #else
        model.settleBodies()
        #endif
        if model.config.publishLabelsAtEnd { stepLabels(now: currentTime, previous: previousUpdateTime) }
        controller.followHoverWithCamera()   // 2d · stage 2 fix-ups — the hover follows a camera move under a still pointer
        #if targetEnvironment(macCatalyst)
        if case .band = controller.touches.gestureState { controller.bandMoved() }   // 4.3 — a scroll under the box extends it
        #endif
        if model.hover.id != nil { updateHoverOverlay() }
        let groundEdit = noteGroundForInk()
        noteLook()   // 2d · stage 5 · 5.2
        stepGlassTilt()   // 2d · stage 7 · 7.1
        syncInstances()
        drainGroundInk(queueAll: groundEdit)
        stepWells()   // 2d · stage 3 · 3.1 — after the frame's grow, push-apart and settle: no one-frame lag
        noteLookGround()   // 2d · stage 5 · 5.4 — Riso / Wash: a ground-variant change re-inks the titles (today's ink key)
        drainVariantInk()   // 2d close-out · ruling 9 — the off-screen rest of a crossing's re-ink, a few a frame
        // 3.2 — Good Flow's stills: what each orb shows and what to fill (the input state paces the fills)
        stillsInput = currentTime - stillsInputTime < Self.idleDelay || !controller.heldInputs.isEmpty
            || model.camera.coastVelocity != .zero || model.camera.pending.events > 0
        stepStills()
        stepBubble()   // 2d · stage 4 · 4.4 — after the stills: the carded orb's reveal × landed this frame
    }

    // MARK: 2d · stage 4 · 4.4 — the card's bubble from a revealed orb (design §2g)

    #if DEBUG
    /// The self-test's control: the bubble code off (Flat must draw byte-identically either way).
    static var debugNoBubble = false
    /// 4.6c — the self-test's controls: 4.4's formula (alpha (1 − m) × r over the orb, wash 1 − r), and the reveal held.
    static var debugOldBubble = false
    static var debugRevealOverride: Float?
    /// Re-run this frame's bubble step alone (the S2 row's control render).
    func debugStepBubbleOnly() { stepBubble() }
    #else
    static let debugNoBubble = false
    #endif
    /// When the presented card's orb shows a still (`reveal × landed > 0`: "Reveal" / "All Good Flow"), the bubble starts
    /// from the orb AS DRAWN: a copy of the orb's instance (its own blend, Flat × (1 − r) + picture × r, r = reveal ×
    /// landed) at the bubble's centre and width (the overlay's `w`), alpha (1 − morph); the orb's own instance is not drawn
    /// under it (`bubbleHides`), and the SwiftUI wash is off (it would count the Flat part a second time). At morph 0 the
    /// bubble is the orb's pixels; it fades as the morph grows (title and summary unchanged; the cross-fade into the card
    /// stays at `morph`). 4.6c (review S2, lead ruling): was alpha (1 − morph) × r over the orb with the wash at 1 − r,
    /// which counted r twice (the ground showed through at a partial reveal). The values are the ones this frame
    /// published (`stepCard`), so the picture sits exactly under the SwiftUI bubble. A closing card (SwiftUI fades the
    /// whole overlay out): no picture and the wash back at 1, so the title and summary always have the wash or the
    /// picture behind them. Flat, no card, or no still: nothing drawn, the wash at 1.
    private func stepBubble() {
        var b: MMOrb?, hides: Int?
        var wash: CGFloat = 1
        if !Self.debugNoBubble, GoodFlowMapOrbs.current != .flat, let cs = canvasState,
           let id = cs.currentFocalNodeID, cs.focalNodeDiameter > 0, !cs.isZoomed,
           let i = model.library.index[id], var o = renderer.drawnCPU(slot: i), o.p5.z * o.p5.w > 0 {
            let d = cs.focalNodeDiameter, m = cs.focalMorph
            let final = cs.focalNodeFinalDiameter > 0 ? cs.focalNodeFinalDiameter : d
            let w = d + (final - d) * m   // the overlay's bubble width
            let world = model.camera.viewToWorld(cs.focalNodeScreenPosition)
            o.p0 = SIMD4(Float(world.x), Float(world.y), o.p0.z, Float(w / 2 * model.camera.scale) / max(o.p0.z, 0.0001))
            o.p2.x = Float(1 - m)
            b = o
            hides = renderer.instance(ofSlot: i)
            wash = 0
            #if DEBUG
            if Self.debugOldBubble { let rl = o.p5.z * o.p5.w; b?.p2.x = Float(1 - m) * rl; hides = nil; wash = CGFloat(1 - rl) }
            #endif
        }
        renderer.bubble = b
        renderer.bubbleHides = hides
        if let cs = canvasState, cs.focalWashOpacity != wash { cs.focalWashOpacity = wash }
        stepCardPicture()   // 2d · amend k · k.5
    }

    // MARK: 2d · amend k · k.5 → Hero theme fix · 2 — the Map card's picture follows the Hero theme

    /// Hero theme fix · 2 — the card's picture is decided by the model for BOTH Maps (`MapModel.publish`, asking
    /// `MapController.cardPicture`: the Hero theme, never the Map's "Orbs"). This Map only prewarms it: on the Mac an orb
    /// hovered 150 ms (no card) asks for its card's still, so it has usually landed by the card's first morph frame.
    private var cardPictureHover: (id: String, since: Double, asked: Bool)?
    private func stepCardPicture() {
        guard let cs = canvasState else { return }
        #if DEBUG
        if let p = cs.focalPicture {   // window H7's hook: decided (first frame seen), landed ms, landed by the first morph frame
            if debugCardPicture?.id != p.id { debugCardPicture = (id: p.id, decided: CACurrentMediaTime(), decideMs: 0, landedMs: nil, beforeMorph: nil) }
            if var d = debugCardPicture {
                let landed = GoodFlowStillCache.shared.result(p.key) != nil
                if landed, d.landedMs == nil { d.landedMs = (CACurrentMediaTime() - d.decided) * 1000 }
                if d.beforeMorph == nil, cs.focalMorph > 0 { d.beforeMorph = landed }
                debugCardPicture = d
            }
        }
        #endif
        if HeroResolver.goodFlow, cs.cardedNodeID == nil, let id = model.hover.id {
            if cardPictureHover?.id != id { cardPictureHover = (id, lastUpdateTime, false) }
            if let hv = cardPictureHover, !hv.asked, lastUpdateTime - hv.since >= 0.15 {
                cardPictureHover?.asked = true
                let w = cs.focalNodeFinalDiameter > 0 ? cs.focalNodeFinalDiameter : MapCardTuning.finalDiameter(viewSize: mapSize, occlusion: 0)
                _ = controller?.cardPicture(id, width: w)   // asks for the still (nil: a photo entry, or Today)
            }
        } else if cardPictureHover != nil, cs.cardedNodeID == nil {
            cardPictureHover = nil
        }
    }
    #if DEBUG
    /// k.5 — the last decided picture: when (wall clock), the decision's main-thread ms, when its still landed, and whether it
    /// had landed by the card's first morph frame (`-MapCardPictureSelfTest`, `-MapHookReader`).
    var debugCardPicture: (id: String, decided: CFTimeInterval, decideMs: Double, landedMs: Double?, beforeMorph: Bool?)?
    /// k.5 — the Map's held signals for `id` (the stills' own, row (2)).
    func debugStillSignals(_ id: String) -> GoodFlowSignals? { stillSignals[id]?.signals }
    #endif

    // MARK: 2d · stage 3 · 3.2 — Good Flow's orb stills ("Orbs" = Reveal / All Good Flow; New only)

    /// The pool (made on the first frame that is not Flat; dropped, its textures freed, on Flat).
    private(set) var stills: MapOrbStills?
    private var stillsDeviceFailed = false
    private(set) var stillsSeq = 0
    /// Input in the last 0.4 s, held, a coast or queued camera events: at most one fill a tick, within the GPU budget.
    private(set) var stillsInput = false
    /// The last frame that took input (the frame's own clock: the harness's fixed clock in the self-tests).
    private var stillsInputTime: TimeInterval = -1_000
    /// This frame's wanted fills, each with room in its tier: nearest the centre first at rest; under input the smallest
    /// tier first (3.6). `tier` = the fill's, `wanted` = the orb's own tier, `shown` = what it shows (-1 = nothing).
    private(set) var stillWants: [(slot: Int, tier: Int, wanted: Int, shown: Int)] = []
    private var stillsNodes: [String: Node] = [:]
    private var stillsNodesStale = true
    private var stillSignals: [String: (updated: Date, floor: Double, signals: GoodFlowSignals)] = [:]
    /// The last frame's GPU ms (its command buffer's completion), the pacing's other half.
    private(set) var lastFrameGPUms = 0.0
    /// 3.6 — while input lasts a fill goes only if the last frame's GPU time + its tier's measured cost
    /// (`MapOrbStills.costMs`) fit in this (ms): headroom under the plan's 4.0 ms GPU p95 bar (the lead's ruling; the
    /// design's 3.0 was inferred, and the cost it was summed with was the fill buffer's span, not its cost).
    static let fillBudgetDefaultMs = 3.5
    /// The budget in force: `fillBudgetDefaultMs`; DEBUG `-MapStillFillBudgetMs <ms>` overrides it.
    static var fillBudgetMs: Double {
        #if DEBUG
        if let v = Double(UserDefaults.standard.string(forKey: "MapStillFillBudgetMs") ?? ""), v > 0 { return v }
        #endif
        return fillBudgetDefaultMs
    }
    /// Fills a tick with no input (the link is kept awake by "fill" until the want list is empty).
    static let fillsAtRest = 4

    /// 3.3 — the reveal column: each slot's reveal this frame (0 off screen, Flat, or under the heat fallback), from
    /// `MapReveal.amount` on the model's drawn size and home distance. The shader's blend, the titles' ink, the want list,
    /// the readout and the self-tests all read this one column.
    private(set) var revealColumn: [Float] = []
    /// 3.3 — the camera the last growing pass saw (the drawn size `onScreenDiameter` is from that pass): the reveal's home
    /// distance is measured from it, exactly as the annulus measured it (nil = no pass yet: the current camera).
    private(set) var growCamera: (position: CGPoint, scale: CGFloat)?
    /// 3.3 — this frame: orbs on screen with reveal > 0; of those with a still shown, how many are still in their land
    /// fade (the busy reason "still" while > 0); the orbs in the want gates (S ÷ 1.15, R × 1.15).
    private(set) var revealedCount = 0
    private(set) var stillsShownCount = 0
    /// 4.6f — the opening card's orb and the reveal it was drawn with on the frame before its card (`stepStills`).
    private var cardRevealHeld: (id: String, reveal: Float)?
    /// 5.7a (review S1) — the last capture, kept past its card's close: a re-click whose column the damp shrank reuses it.
    private var cardRevealLast: (id: String, reveal: Float)?
    /// 5.7a — the orb the last growing pass damped (the card's, while its progress > 0.3: `growOrbs`' double-bump damp),
    /// and that of the pass behind the reveal column (last frame's); `columnFresh` false after a detach (no column yet).
    private var growDampedID: String?
    private var columnDampedID: String?
    private var columnFresh = false
    private(set) var stillsFadingCount = 0
    private(set) var wantGateCount = 0
    /// 3.3 — the heat fallback this frame (nil = none).
    private(set) var revealFallback: MapReveal.Fallback?
    #if DEBUG || PANBENCH
    /// 2d · stage 7 · 7.6 — the stills' tier fallbacks so far: fills made at a lower tier than the one aimed at because that
    /// tier had no room (k.4f: the 512 tier's 6 slices on a 3× phone). Read by the phone reader (probe 48). Counts only.
    /// 7.7 (review L-4) — counted in `commitStillFills`, for the fills actually encoded: a want that waits in the queue is
    /// planned again every frame and was counted on every frame (7.6).
    private(set) var stillsFallbacks = 0
    /// 7.7 — this frame's planned fallbacks: the want's id → the lower tier it was planned at (rebuilt by `stepStills`).
    private var stillFallbackTier: [String: Int] = [:]
    #endif
    #if DEBUG
    /// 7.7 — the 7.6 count (every frame's planned fallbacks), kept beside the real one for the L-4 control
    /// (`-MapStillFillLog YES` prints both with every fill made: `[STILLFILL]`).
    private var debugFallbackPlans = 0
    private static let debugStillFillLog = UserDefaults.standard.bool(forKey: "MapStillFillLog")
    #endif

    /// What each orb shows this frame and which stills to fill. "All Good Flow" (Debug only, k.2): every orb on screen reveals (reveal 1).
    /// "Reveal" (3.3): `MapReveal.amount` from the model (the drawn size after growing, the home distance against the ring);
    /// an orb inside the widened gates (S ÷ 1.15, R × 1.15) wants its still, so it lands before the orb starts to reveal.
    /// A wanted orb asks for the smallest tier with ≥ its drawn diameter × the slice's cover × the display scale ×
    /// Sharpness pixels and shows the best still it has meanwhile; a still that arrives fades in over 0.2 s. The heat
    /// fallback (Low Power / hot) → reveal 0 everywhere and no new fills; the pool is kept.
    private func stepStills() {
        let mode = GoodFlowMapOrbs.current
        stillWants.removeAll(keepingCapacity: true)
        #if DEBUG || PANBENCH
        stillFallbackTier.removeAll(keepingCapacity: true)
        #endif
        revealedCount = 0; stillsShownCount = 0; stillsFadingCount = 0; wantGateCount = 0
        let n = model.library.count
        // 4.6f — the opening card's orb keeps the reveal it was drawn with before its card (read from last frame's column,
        // before it is cleared): the card's damp shrinks the orb (`growOrbs`, progress 0.3–0.6) and a glide moves the camera,
        // and the live reveal would drop the picture (or raise it) before the bubble's copy shows. Held while that card is
        // the current one (`cardedNodeID`); the close and every other orb read the live reveal.
        // 5.7a (review S1): captured only from a column the damp did not shrink for that orb (a re-click on the frame after
        // its close reads the close frame's shrunk column; the hop dips the progress, so the progress alone cannot tell),
        // else the earlier capture for that id, else the live reveal.
        if let id = canvasState?.cardedNodeID, model.card.activeID == id {
            if cardRevealHeld?.id != id {
                if columnFresh, columnDampedID != id, let i = model.library.index[id], i < revealColumn.count {
                    cardRevealHeld = (id, revealColumn[i]); cardRevealLast = cardRevealHeld
                } else if cardRevealLast?.id == id {
                    cardRevealHeld = cardRevealLast
                }
            }
        } else if cardRevealHeld != nil {
            cardRevealHeld = nil
        }
        columnDampedID = growDampedID; columnFresh = true
        if revealColumn.count != n { revealColumn = [Float](repeating: 0, count: n) }
        else { for i in revealColumn.indices where revealColumn[i] != 0 { revealColumn[i] = 0 } }
        guard mode != .flat else {
            revealFallback = nil
            if let st = stills { st.purge(); stills = nil; renderer.clearStills() }   // Flat frees everything
            return
        }
        revealFallback = MapReveal.fallback
        if stills == nil, !stillsDeviceFailed {
            MapOrbStills.warmPipelines()
            stills = MapOrbStills(device: renderer.device)
            if stills == nil { stillsDeviceFailed = true }   // Good Flow's device is not the Map's: plain orbs (logged)
            stills?.onLand = { [weak self] in self?.wakeFromRest("still") }
        }
        guard let st = stills else { return }
        stillsSeq &+= 1
        let seq = stillsSeq
        let light = appearanceIsLight
        let gf = GoodFlowSettings.shared
        let page = (groundInputs ?? MapGroundInputs.current(isLight: light)).meanGround
        var h = Hasher()   // the look the stills are drawn for: a change drops them all
        h.combine(light); h.combine(gf.variant.rawValue); h.combine(gf.partsFloor); h.combine(page.x); h.combine(page.y)
        h.combine(page.z); h.combine(light ? gf.tintLight : gf.tintDark); h.combine(gf.glass); h.combine(gf.edgeBend)
        st.setGeneration(h.finalize())
        if stillsNodesStale, let c = controller {   // a sync: an edited entry's stills are stale
            stillsNodesStale = false
            stillsNodes = Dictionary(c.currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for id in st.heldIDs where stillsNodes[id] == nil || stillSignals[id].map({ $0.updated != stillsNodes[id]?.updatedAt }) == true {
                st.drop(id: id); stillSignals[id] = nil
            }
        }
        renderer.stillArrays = st.arrays
        let lib = model.library, o = model.orbs, cam = model.camera, size = mapSize
        let px = Double(metalLayer.contentsScale) * GoodFlowMapOrbs.sharpness * MapOrbStills.cover
        let dials = MapReveal.dials, wantDials = dials.widened
        let gc = growCamera ?? (cam.position, cam.scale)
        let gScale = Double(max(gc.scale, 0.0001))
        let now = lastUpdateTime
        let fallback = revealFallback
        let diam = o.onScreenDiameter
        // 4.4 — the presented card's orb keeps its still while the card fades it out (the bubble draws the picture)
        let cardSlot = model.card.activeID.flatMap { lib.index[$0] } ?? -1
        let held = cardRevealHeld.flatMap { h in lib.index[h.id].map { (slot: $0, reveal: h.reveal) } }   // 4.6f
        var wants: [(slot: Int, tier: Int, shown: Int, dist: CGFloat)] = []
        for i in 0..<lib.count {
            guard fallback == nil, i < diam.count, let D = diam[i], D > 0, o.alpha[i] > 0 || i == cardSlot else { renderer.setStill(slot: i, nil); continue }
            let reveal: Float, wanted: Bool
            #if DEBUG
            let forced = Self.debugRevealOverride
            #else
            let forced: Float? = nil
            #endif
            #if DEBUG
            let everyOrb = mode == .all   // k.2 — "All Good Flow": Debug only (the tests' compare path)
            #else
            let everyOrb = false
            #endif
            if let forced { reveal = forced; wanted = true } else if everyOrb { reveal = 1; wanted = true } else if let held, held.slot == i {
                reveal = held.reveal; wanted = true   // 4.6f — the opening card's orb: its reveal at the click (its still kept)
            } else {
                let home = lib.home[i]
                let d = hypot(Double(home.x) - Double(gc.position.x), Double(home.y) - Double(gc.position.y)) / gScale
                reveal = Float(MapReveal.amount(onScreen: D, homeDistScreen: d, dials))
                wanted = reveal > 0 || MapReveal.amount(onScreen: D, homeDistScreen: d, wantDials) > 0
            }
            guard wanted else { renderer.setStill(slot: i, nil); continue }
            let p = cam.worldToView(o.placePoint(i))
            let r = CGFloat(D) * CGFloat(MapOrbStills.cover) / 2
            guard p.x + r > 0, p.x - r < size.width, p.y + r > 0, p.y - r < size.height else { renderer.setStill(slot: i, nil); continue }
            wantGateCount += 1
            revealColumn[i] = reveal
            if reveal > 0 { revealedCount += 1 }
            let tier = MapOrbStills.tier(forPx: D * px)
            let id = lib.ids[i]
            let use = st.use(id: id, tier: tier, seq: seq)
            if let sh = use.shown {
                let sl = st.slice(sh.tier, sh.slice)
                let landed = Float(st.landedFade(id: id, shown: sh, now: now))
                stillsShownCount += 1
                if landed < 1, reveal > 0 { stillsFadingCount += 1 }
                let from = st.tierFade(id: id, shown: sh, now: now, seq: seq)   // k.4g — a tier change cross-fades (C3)
                renderer.setStill(slot: i, (sh.tier, sh.slice, landed, reveal, sl.titleInk, sl.patina), from: from)
            } else {
                renderer.setStill(slot: i, nil)
            }
            if use.needsFill, stillsNodes[id] != nil {
                wants.append((i, tier, use.shown?.tier ?? -1, hypot(p.x - size.width / 2, p.y - size.height / 2)))
            }
        }
        st.pruneTierFades(now: now, seq: seq)   // k.4h — a fade whose orb showed no still this frame ends (nothing lingers awake)
        guard !wants.isEmpty else { return }
        wants.sort { $0.dist < $1.dist }
        var room = (0..<3).map { st.room(tier: $0, seq: seq) }
        // 3.6 — under input a lower tier now: the next above what the orb shows (128 px when it shows nothing), the smallest
        // tier first; the sharper one fills at rest
        let lower = stillsInput
        // 3.3 — a tier with no room (the 512 px tier has 6 slices: k.4f) falls back to the sharpest lower tier that has room and is
        // sharper than what the orb shows; an orb with a fill in flight at that tier waits for it.
        for w in wants {
            let aim = lower ? min(w.tier, w.shown + 1) : w.tier
            var t = aim
            while t > w.shown, room[t] == 0, !st.isInFlight(id: lib.ids[w.slot], tier: t) { t -= 1 }
            guard t > w.shown, room[t] > 0, !st.isInFlight(id: lib.ids[w.slot], tier: t) else { continue }
            #if DEBUG || PANBENCH
            if t < aim {   // 2d · stage 7 · 7.6 — a fill planned below the tier it aimed at, for lack of room (k.4f); 7.7: counted when made
                stillFallbackTier[lib.ids[w.slot]] = t
                #if DEBUG
                debugFallbackPlans &+= 1
                #endif
            }
            #endif
            room[t] -= 1; stillWants.append((w.slot, t, w.tier, w.shown))
        }
        if lower, stillWants.count > 1 {   // smallest tier first, nearest the centre within a tier
            stillWants = stillWants.enumerated().sorted { ($0.element.tier, $0.offset) < ($1.element.tier, $1.offset) }.map(\.element)
        }
    }

    /// One still's uniforms (the entry's signals held by its edit date, as the cards hold theirs).
    private func stillJob(slot i: Int, tier t: Int) -> MapOrbStills.Job? {
        let id = model.library.ids[i]
        guard let node = stillsNodes[id] else { return nil }
        let gf = GoodFlowSettings.shared
        let sig: GoodFlowSignals
        if let held = stillSignals[id], held.updated == node.updatedAt, held.floor == gf.partsFloor { sig = held.signals } else {
            let region = controller?.store.flatMap { GoodFlowRegion.slot(for: node, store: $0) }
            sig = GoodFlowSignals.make(for: node, regionSlot: region, now: Date(), partsFloor: gf.partsFloor)
            stillSignals[id] = (node.updatedAt, gf.partsFloor, sig)
        }
        let theme: GoodFlowTheme = appearanceIsLight ? .light : .dark
        let g = (groundInputs ?? MapGroundInputs.current(isLight: appearanceIsLight)).meanGround
        let T = MapOrbStills.tierPx[t], S = MapOrbStills.slotPx(T)
        let u = GFUniforms.orb(slotPx: S, org: -Double(S - T) / 2, scale: 2, signals: sig, theme: theme,
                               page: SIMD3(Double(g.x), Double(g.y), Double(g.z)), framing: gf.framing(theme))
        return MapOrbStills.Job(id: id, tier: t, u: u, patina: Float(sig.patina))
    }

    /// After the frame's command buffer (`frame`) is committed: this tick's fills in a second command buffer on the same
    /// queue, committed straight after it (the slice pass runs after the frame's pass and before the next frame's). While
    /// input lasts at most one still, the smallest tier wanted, and only if the last frame's GPU time + that tier's
    /// measured cost ≤ `fillBudgetMs`; with none, up to `fillsAtRest`.
    /// Returns the fill buffer and its batch (nil = no fill this tick): the DEBUG bench waits on it.
    @discardableResult
    private func commitStillFills(after frame: MTLCommandBuffer?) -> (cb: MTLCommandBuffer, batch: MapOrbStills.Batch)? {
        guard let st = stills, !stillWants.isEmpty else { return nil }
        let variant = GoodFlowSettings.shared.variant
        guard MapOrbStills.pipelinesWarm(variant) else { return nil }   // still warming off the main thread: a later tick
        var budget = Self.fillBudgetMs
        #if DEBUG
        if let b = debugFillBudgetMs { budget = b }   // `-MapRevealSelfTest` (5): the per-tick cap alone
        #endif
        let first = stillWants[0]
        let n = stillsInput ? (lastFrameGPUms + st.costMs[first.tier] <= budget ? 1 : 0) : Self.fillsAtRest
        #if DEBUG
        if stillsInput {   // 3.6 — every decision under input, for `-MapRevealSelfTest` (5)
            debugPaceLog.append((stillsSeq, first.tier, first.wanted, first.shown, lastFrameGPUms, st.costMs[first.tier], budget, n))
        }
        #endif
        guard n > 0, let cb = renderer.queue.makeCommandBuffer() else { return nil }
        cb.label = "MapOrbStills.fill"
        let jobs = stillWants.prefix(n).compactMap { stillJob(slot: $0.slot, tier: $0.tier) }
        let b = st.encode(jobs, into: cb, variant: variant, seq: stillsSeq, after: frame)
        #if DEBUG || PANBENCH
        for j in b.jobs where stillFallbackTier[j.id] == j.tier {   // 7.7 (L-4) — the fills made at a fallback tier, once each
            stillsFallbacks &+= 1
            Perf.probe(.newMapStillsFallback, Double(stillsFallbacks))
        }
        #endif
        #if DEBUG
        if Self.debugStillFillLog {   // 7.7 — the L-4 control's raw facts, one line per fill made
            for j in b.jobs {
                guard let w = stillWants.first(where: { model.library.ids[$0.slot] == j.id }) else { continue }
                NSLog("[STILLFILL] seq=%d tier=%d wanted=%d shown=%d input=%d plans=%d fills=%d", stillsSeq, j.tier, w.wanted, w.shown,
                      stillsInput ? 1 : 0, debugFallbackPlans, stillsFallbacks)
            }
        }
        #endif
        #if DEBUG || DEVSWITCHES
        if PerfRecorder.on, !b.jobs.isEmpty {   // 3.5 — rows 43–45 (the 1439 reading): fill GPU, its stills, the pool's bytes
            let count = Double(b.jobs.count)
            cb.addCompletedHandler { [weak self] cb in
                let ms = MapOrbStills.ownGPUms(cb, after: frame)   // 3.6 — what the fill adds after its frame
                DispatchQueue.main.async {
                    Perf.probe(.newMapFillGPU, ms); Perf.probe(.newMapFillStills, count)
                    Perf.probe(.newMapPoolBytes, Double(self?.stills?.bytes ?? 0))
                }
            }
        }
        #endif
        cb.commit()
        #if DEBUG
        debugFillLog.append((stillsSeq, debugFrameCommittedSeq == stillsSeq, b.jobs.count, stillsInput))
        debugLastBatch = b
        #endif
        return (cb, b)
    }
    /// The frame's GPU time, for the pacing (only while there is a pool).
    private func noteFrameGPU(_ cb: MTLCommandBuffer) {
        guard stills != nil else { return }
        cb.addCompletedHandler { [weak self] cb in
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            DispatchQueue.main.async { self?.lastFrameGPUms = ms }
        }
    }
    #if DEBUG
    /// Every fill commit: the tick, whether the frame's buffer of that tick was committed first, stills in it, input.
    var debugFillLog: [(seq: Int, afterFrame: Bool, stills: Int, input: Bool)] = []
    /// The GPU budget while input lasts, overridden (nil = `fillBudgetMs`).
    var debugFillBudgetMs: Double?
    /// 3.6 — every pacing decision while input lasts: the tick, the first want's tier (the fill's), the orb's wanted tier,
    /// what it showed, the last frame's GPU ms, that tier's cost, the budget, stills let through.
    var debugPaceLog: [(seq: Int, tier: Int, wanted: Int, shown: Int, frameMs: Double, costMs: Double, budget: Double, n: Int)] = []
    private var debugFrameCommittedSeq = -1
    private(set) var debugLastBatch: MapOrbStills.Batch?
    #endif

    // MARK: 2d · stage 3 · 3.1 — the wells and the ground

    /// The frame's ground (read once per frame, `MapGroundInputs`) and the wells' uniforms.
    private var groundInputs: MapGroundInputs?
    private(set) var wellsUniforms = MapWellsUniforms.off
    private var wellsBuiltOnce = false
    private var lastWellsCamPos = CGPoint.zero
    private var lastWellsCamScale: CGFloat = -1
    private var lastWellsCount = -1, lastWellsMeasured = -1
    private var lastWellsReach = -1.0
    private var lastWellsActive = false
    private var lastWellsLight: Bool?
    private var lastWellsSize = CGSize.zero
    /// The instances changed this frame (places, scales, alphas, a rebuild): the field reads them.
    private var instancesChanged = true
    /// The last field build (pack + bytes + upload), ms, and how many builds (the bench's rows).
    private(set) var lastFieldMs: Double = 0
    /// Of which the packing (the 48-set from every orb), ms.
    private(set) var lastPackMs: Double = 0
    private(set) var fieldBuilds = 0
    #if DEBUG
    private(set) var debugLastPacked = MapWellsField.Packed()
    static let keepUndrawnField = ProcessInfo.processInfo.arguments.contains("-NewMapKeepUndrawnField")   // 5.2b
    private var fieldQueuedOnce = false
    private(set) var debugLastLight = false
    #endif

    /// The wells' field (3.1b: packed here by the shared `MapWellsField.pack`, its bytes drawn on the GPU at the next encode),
    /// built when something that feeds it changed: the camera, the orbs (their
    /// places, drawn sizes and title fades, which this frame's step already wrote), the count, the reach dial, Gravity /
    /// the heat guard, the appearance, the size. At rest it is reused. Zoomed out the field is still built (the dark
    /// ripple reads its B channel) and the dots stay on the lattice (mode 0), as with Gravity off.
    private func stepWells() {
        let isLight = appearanceIsLight
        let gi = MapGroundInputs.current(isLight: isLight)
        groundInputs = gi
        let cam = model.camera, size = mapSize
        let reach = MapWellsField.reachUnits(isLight: isLight, tuning: isLight ? nil : MapMetalRenderer.darkTuning())
        let changed = instancesChanged; instancesChanged = false
        let camMoved = !wellsBuiltOnce || abs(cam.position.x - lastWellsCamPos.x) > 0.01 || abs(cam.position.y - lastWellsCamPos.y) > 0.01
            || abs(cam.scale - lastWellsCamScale) > 0.0001
        guard camMoved || changed || model.library.count != lastWellsCount || model.orbs.measuredCount != lastWellsMeasured
                || reach != lastWellsReach || gi.wellsActive != lastWellsActive || isLight != lastWellsLight || size != lastWellsSize
        else { return }
        wellsBuiltOnce = true
        lastWellsCamPos = cam.position; lastWellsCamScale = cam.scale
        lastWellsCount = model.library.count; lastWellsMeasured = model.orbs.measuredCount
        lastWellsReach = reach; lastWellsActive = gi.wellsActive; lastWellsLight = isLight; lastWellsSize = size
        let t0 = CACurrentMediaTime()
        let w = Double(size.width), h = Double(size.height)
        let wp = MapWellsField.pack(model: model, viewW: w, viewH: h, isLight: isLight, reachUnits: reach,
                                    present: nil, count: model.library.count)
        lastPackMs = (CACurrentMediaTime() - t0) * 1000
        #if DEBUG
        // 2d · stage 5 · 5.2b — `-NewMapKeepUndrawnField` (a diagnostic, never on by default): today's rule in
        // `updateGridWarp`, which returns before rebuilding when no weight is left (`!wp.drawn`, e.g. zoomed out with every
        // title faded), so the dark ripple keeps the field of the last frame a title was still fading. New rebuilds it
        // (every weight 0 → no ripple). For the gate's control and T's ruling; New's default is unchanged.
        if Self.keepUndrawnField && !wp.drawn && fieldQueuedOnce { } else { renderer.queueField(wp, isLight: isLight) }
        fieldQueuedOnce = true
        #else
        renderer.queueField(wp, isLight: isLight)   // 3.1b — the bytes on the GPU (MapMetal.metal `mm_field_f`), at the next encode
        #endif
        wellsUniforms = wp.drawn && gi.wellsActive
            ? MapWellsUniforms(mode: 3, strength: Float(wp.strengthEff), sign: Float(CorpusPhysicsScene.GridWarpTuning.sign),
                               massRange: Float(wp.massRange))
            : MapWellsUniforms(mode: 0, strength: Float(wp.strengthEff), sign: Float(CorpusPhysicsScene.GridWarpTuning.sign),
                               massRange: wp.drawn ? Float(wp.massRange) : 1)
        lastFieldMs = (CACurrentMediaTime() - t0) * 1000
        fieldBuilds &+= 1
        #if DEBUG
        debugLastPacked = wp; debugLastLight = isLight
        #endif
    }

    // 1.1-B's title ink on a Pro gradient (today's `queueGroundInk` / `drainGroundInk`): a change of the Pro ground re-inks
    // every title (a rebuild, each title over the ground at its place); with a gradient, after the camera has moved a
    // quarter screen the titles whose ink reads the ground are re-picked, nearest the centre first, 12 a frame.
    private var lastGroundOverride: MapGroundSide?
    private var groundOverrideSeen = false
    private var lastGroundInkCam = CGPoint.zero
    private var groundInkQueue: [Int] = []
    private static let groundInkPerFrame = 12
    // 2d · stage 5 · 5.2 — the drawn look (MapLookInputs, the one source both Maps read), noted once a frame before the sync:
    // a change of look, strength or appearance restyles (the titles re-ink for the look; the rings follow Outline).
    private struct LookState: Equatable { var look: MapOrbLook; var strength: LookStrength; var light: Bool }
    private var lookState: LookState?
    private var lookTuning = MapDarkTuning.today
    /// The look this frame draws: a look the new Map does not draw yet (and Wash) → Flat.
    var drawnLook: MapOrbLook { lookState?.look ?? .flat }
    private func noteLook() {
        let light = appearanceIsLight
        var look: MapOrbLook = .flat
        var m = lookTuning
        if MapLookChoice.effective != .flat {
            m = MapLookInputs.tuning()
            look = MapLookInputs.drawn(m, light: light)
            // 5.4 — Wash (Aura on the light Map) is drawn as `.aura` with `light` (the look draw picks Wash's shader)
            if MapLookInputs.washOn(m, light: light) { look = Self.drawsWash && Self.supportedLooks.contains(.aura) ? .aura : .flat }
            else if !Self.supportedLooks.contains(look) { look = .flat }
            // 5.5 — Good Flow × a Pro look (testing builds only; design §2e): with "Orbs" ≠ Flat the orbs draw Flat (the
            // reveal blend lives only in the Flat path); App Store builds compile "Orbs" to Flat.
            if GoodFlowMapOrbs.current != .flat { look = .flat }
        }
        let s = LookState(look: look, strength: MapLookStrength.effective(m.orbLook), light: light)
        lookTuning = m
        if s != lookState {
            lookState = s
            stylesStale = true   // the titles re-ink for the look (renderer.inkLook), the rings follow Outline
            // 5.7d (review S2) — Riso / Wash picked: their ground variants built now, off the main thread
            if s.look == .riso || (s.look == .aura && s.light) { MapMetalPipelines.shared?.warmGroundLook(wash: s.look == .aura) }
            // 5.7g — a study look picked: its noise texture (warmed at attach with Pro: normally ready; else the build's rest)
            if Self.studyLooks.contains(s.look) { MapMetalPipelines.shared?.noiseForPick() }
        }
    }
    /// u_gl_look's value at today's shader init (Outline reads col 0 only; Glass sets all four).
    private static let glLookInit = simd_float4x4(columns: (SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(1, 0, 0, 0),
                                                            SIMD4<Float>(0.2, 0, -0.16, 0.19), SIMD4<Float>(1, 1, 1, 0)))
    /// 2d · stage 7 · 7.1 — Glass's light along the phone's tilt (today's `syncGlassOrbs`, through the shared
    /// `MapLookInputs.glassTiltStep`): the drifting light and what the frame was last given (`hc`, `ad`); centred while the
    /// tilt is zero (the Mac, the Simulator, "Move with tilt" off, Reduce Motion, Low Power, "Tilt light" off).
    private(set) var glassTilt = MapGlassTilt()
    /// The last frame whose tilt moved the drawn light a visible step: the Map keeps awake at 30 for `idleDelay` after it
    /// (today's `lastTiltActivityTime` / `tiltMapFPS`).
    private var lastTiltStepTime: TimeInterval = -.infinity
    private static let tiltMapFPS: Float = 30
    private func stepGlassTilt() {
        guard let s = lookState, s.look == .glass else { return }
        let px = glassTilt.largestPx(cameraScale: model.camera.scale, measured: model.orbs.measuredCount,
                                     contentScale: contentScaleFactor,
                                     diameters: { MapOrbColumn(library: model.library, values: model.orbs.onScreenDiameter,
                                                               count: model.orbs.measuredCount).values })
        if MapLookInputs.glassTiltStep(&glassTilt, tilt: MapLookInputs.glassTiltInput(), dt: frameDT, glass: lookTuning.glass,
                                       lightStudy: false, maxOrbPx: px) {
            lastTiltStepTime = CACurrentMediaTime()   // the rest rule's clock (not the harness's)
            #if DEBUG
            debugTiltSteps &+= 1
            #endif
        }
    }
    #if DEBUG
    /// 7.1 — the visible tilt steps (the rows).
    private(set) var debugTiltSteps = 0
    #endif
    /// This frame's look uniforms (Flat: nothing to set: mode 0, the orb opacity as 2.4).
    /// 5.4 — Riso's / Wash's ground variant as of this frame's wells (-1: neither shows). Today's title-ink key carries their
    /// style key, and the style key the variant: a variant change (the wells' mode as the zoom crosses it) re-inks every
    /// title where it sits now, in the same frame. The same here: after the frame's wells, a change restyles at once.
    /// 5.7c (review L5) — the one source of the variant: `applyLook` draws this value (it no longer derives its own from F).
    private var lookGroundNoted = -1
    #if DEBUG
    /// 5.7c — how many variant changes restyled (the bench's crossing readout, S3).
    private(set) var debugLookGroundRestyles = 0
    #endif
    private func noteLookGround() {
        guard let s = lookState, s.look == .riso || (s.look == .aura && s.light) else { lookGroundNoted = -1; return }
        let g = groundInputs ?? MapGroundInputs.current(isLight: appearanceIsLight)
        let sh: SIMD4<Float> = g.sheen ? SIMD4(MapSheen.amount, MapSheen.softness, MapSheen.relief, MapSheen.colour) : .zero
        let v = MapLookInputs.groundVariant(rippleAmount: g.rippleAmount, sh: sh, ground: g.ground, ground2: g.gradient?.color2 ?? g.ground,
                                            gradientDir: g.gradient?.dir ?? .zero, warpMode: wellsUniforms.mode)
        let k = (v.field ? 1 : 0) | (v.sheen ? 2 : 0) | (v.gradient ? 4 : 0)
        if lookGroundNoted >= 0, k != lookGroundNoted {
            reinkForGroundVariant()   // 5.7e (review S3) — was a full restyle (85–105 ms a crossing at 5,235)
            #if DEBUG
            debugLookGroundRestyles += 1
            #endif
        }
        lookGroundNoted = k
    }
    /// 5.7e (review S3) — a ground-variant change re-inks every title where it sits now (today's title-ink key carries the
    /// variant), without the restyle: only the variant changed, so the families, the fills, the instances and the look's ink
    /// inputs stand, and the one input that moves with the orbs is a Pro gradient's ground under each title (`titleGroundFn`).
    /// Each title re-inked in place (`reinkTitle`: `buildTitles`' own pick, from the fills and families the last restyle
    /// kept). No gradient: every ink is what the last restyle made, so there is nothing to redo.
    /// 2d close-out · ruling 9 (T, 12-06 "as recommended") — re-inking all 5,235 titles in the crossing frame cost ~80 ms
    /// (stage 8 · 8.4, Wash on a Pro gradient). Now only the titles on screen (the view and 15 % around it, as
    /// `drainGroundInk`) are re-inked in that frame; the rest go to `variantInkQueue`, `variantInkPerFrame` a frame, so
    /// every title is right before it can come into view at any ordinary pan speed, and nothing is left stale.
    private func reinkForGroundVariant() {
        guard let groundAt = titleGroundFn() else { variantInkQueue = []; return }
        let lib = model.library, cam = model.camera.position
        let half = CGSize(width: mapSize.width / 2 * model.camera.scale * 1.15, height: mapSize.height / 2 * model.camera.scale * 1.15)
        var later: [Int] = []
        for i in 0..<lib.count where renderer.hasTitle(slot: i) {
            let p = model.orbs.placePoint(i)
            if Self.debugInkAllAtCrossing || (abs(p.x - cam.x) < half.width && abs(p.y - cam.y) < half.height) {
                renderer.reinkTitle(lib, slot: i, ground: groundAt(i))
            } else {
                later.append(i)
            }
        }
        variantInkQueue = later   // a second crossing before the queue empties starts it again (the newer variant)
        #if DEBUG
        debugVariantInkNow = lib.count - later.count
        #endif
        renderer.flushGlyphs()
    }
    /// Ruling 9 — the control: DEBUG `-MapInkAllAtCrossing YES` re-inks every title in the crossing frame (the old way).
    #if DEBUG
    private static let debugInkAllAtCrossing = UserDefaults.standard.bool(forKey: "MapInkAllAtCrossing")
    #else
    private static let debugInkAllAtCrossing = false
    #endif
    /// Ruling 9 — the off-screen titles a ground-variant change left to re-ink, a few a frame (`drainVariantInk`).
    private var variantInkQueue: [Int] = []
    private static let variantInkPerFrame = 48
    #if DEBUG
    /// Ruling 9 — how many slots the last crossing re-inked in its own frame (the bench's readout).
    private(set) var debugVariantInkNow = 0
    #endif
    private func drainVariantInk() {
        guard !variantInkQueue.isEmpty else { return }
        guard let groundAt = titleGroundFn() else { variantInkQueue = []; return }
        let n = min(Self.variantInkPerFrame, variantInkQueue.count)
        let count = model.library.count
        for i in variantInkQueue.suffix(n) where i < count { renderer.reinkTitle(model.library, slot: i, ground: groundAt(i)) }
        variantInkQueue.removeLast(n)
        renderer.flushGlyphs()
    }
    private func applyLook(_ F: inout MMFrame) {
        renderer.lookKind = 0
        guard let s = lookState, s.look != .flat else { return }
        let m = lookTuning, light = s.light
        // 5.3 — Aura and Gradient: their own quads (u_au / u_s2 from MapLookInputs, as today's syncAura / syncStudy2)
        // 5.4 — + Riso (u_s2, mode 5) and Wash (Aura on the light Map: u_wa, as today's syncWash), with the ground variant
        if Self.studyLooks.contains(s.look) {
            let ground = MapLookInputs.studyGround(m, light: light)
            let stressed = MapHeatGuard.shared.stressed
            let wash = s.look == .aura && light
            let u: simd_float4x4
            if wash {
                u = MapLookInputs.washU(m.wash, lodAll: stressed, contentScale: contentScaleFactor, lodRadiusPt: CorpusPhysicsScene.lodRadiusPt,
                                        ground: CorpusPhysicsScene.lightGroundRGB)
            } else if s.look == .aura {
                u = MapLookInputs.auraU(m.aura, eclipse: false, eclipseArc: m.eclipse.arcScale, lodAll: stressed,
                                        contentScale: contentScaleFactor, lodRadiusPt: CorpusPhysicsScene.auraLodRadiusPt, ground: ground)
            } else {
                u = MapLookInputs.study2U(s.look == .riso ? m.riso : m.gradient, kind: s.look == .riso ? .riso : .gradient,
                                          lodAll: stressed, contentScale: contentScaleFactor, light: light,
                                          lodRadiusPt: CorpusPhysicsScene.lodRadiusPt, ground: ground)
            }
            renderer.lookKind = wash ? 4 : s.look == .aura ? 1 : s.look == .gradient ? 2 : 3
            if wash || s.look == .riso {   // today's `groundRebuildVariant`: 5.7c (L5) — `noteLookGround`'s, from the same ground + wells
                renderer.lookGround = max(lookGroundNoted, 0)
            }
            renderer.lookU = MMLookU(m0: u.columns.0, m1: u.columns.1, m2: u.columns.2, m3: u.columns.3,
                                     x: SIMD4(driftOn ? Float(CACurrentMediaTime() - driftOrigin) : 0,   // 5.5 — u_time: the drift
                                              Self.lookFragFlip, Self.lookNoiseFlip, 0))
        }
        let g: SIMD3<Float> = light ? CorpusPhysicsScene.lightGroundRGB : m.ground.simd   // today's orb u_ground_color
        F.look = SIMD4(MapLookInputs.orbMode(s.look), g.x, g.y, g.z)
        if light { F.cam.z = MapLookInputs.lightOrbOpacity(s.look) }
        var lk = MapLookInputs.lookCols01(Self.glLookInit, look: s.look, m: m, light: light)
        if s.look == .glass {
            let gv = m.glassFor(light: light)
            lk = MapLookInputs.glassHighlight(lk, gv: gv, hc: glassTilt.hc)
            let lens = gv.lens > 0 ? MapLookInputs.lensLattice(magnification: gv.lensMagnification, cameraScale: F.cam.x,
                                                                period1: F.grid.x, ratio: F.grid.y, dotOpacity: F.ground.w,
                                                                dotRadiusPt: F.dot.w, dotRGB: SIMD3(F.dot.x, F.dot.y, F.dot.z))
                : (SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(0, 0, 0, 0))
            let arc = MapLookInputs.glassArc(gv, ad: glassTilt.ad, lens: lens)
            F.ga0 = arc.columns.0; F.ga1 = arc.columns.1; F.ga2 = arc.columns.2; F.ga3 = arc.columns.3
        }
        F.gl0 = lk.columns.0; F.gl1 = lk.columns.1; F.gl2 = lk.columns.2; F.gl3 = lk.columns.3
    }

    /// Before the instances sync: true when the Pro ground changed (the sync's rebuild re-inks every title).
    private func noteGroundForInk() -> Bool {
        let ov = MapGround.override(light: appearanceIsLight)
        let cam = model.camera.position
        if !groundOverrideSeen || ov != lastGroundOverride {
            groundOverrideSeen = true
            lastGroundOverride = ov; lastGroundInkCam = cam; groundInkQueue = []
            stylesStale = true
            return false
        }
        if ov?.gradient == true,
           hypot(cam.x - lastGroundInkCam.x, cam.y - lastGroundInkCam.y) / max(model.camera.scale, 0.0001) > mapSize.height / 4 {
            lastGroundInkCam = cam
            return true
        }
        return false
    }
    /// The ground under slot `i`'s title (a gradient: where the orb sits on screen; nil: no gradient, one ground).
    private func titleGroundFn() -> ((Int) -> SIMD3<Float>)? {
        guard let ov = MapGround.override(light: appearanceIsLight), ov.gradient else { return nil }
        let m = MapMetalRenderer.darkTuning(), light = appearanceIsLight, size = mapSize
        let vp = SIMD2(Float(size.width), Float(size.height))
        return { [model] i in
            let p = model.camera.worldToView(model.orbs.placePoint(i))
            return CorpusPhysicsScene.titleGround(m, light: light, offset: SIMD2(Float(p.x) - vp.x / 2, vp.y / 2 - Float(p.y)),
                                                  viewport: vp)
        }
    }
    private func drainGroundInk(queueAll: Bool) {
        if queueAll {
            // The titles on screen whose Flat ink reads the ground (light: every one; dark: the meta orbs'), nearest last.
            let lib = model.library, light = appearanceIsLight, cam = model.camera.position
            let half = CGSize(width: mapSize.width / 2 * model.camera.scale, height: mapSize.height / 2 * model.camera.scale)
            groundInkQueue = lib.ids.indices.compactMap { i -> (Int, CGFloat)? in
                guard renderer.hasTitle(slot: i),
                      CorpusPhysicsScene.titleInkReadsGround(renderer.inkLook, light: light, isMeta: lib.isMeta[i]) else { return nil }
                let p = model.orbs.placePoint(i)
                let dx = abs(p.x - cam.x), dy = abs(p.y - cam.y)
                guard dx < half.width * 1.15, dy < half.height * 1.15 else { return nil }
                return (i, hypot(dx, dy))
            }.sorted { $0.1 > $1.1 }.map(\.0)   // popped from the end → nearest first
        }
        guard !groundInkQueue.isEmpty, let groundAt = titleGroundFn() else { groundInkQueue = []; return }
        for _ in 0..<min(Self.groundInkPerFrame, groundInkQueue.count) {
            let i = groundInkQueue.removeLast()
            renderer.reinkTitle(model.library, slot: i, ground: groundAt(i))
        }
        renderer.flushGlyphs()
    }

    /// The growing pass (scale, on-screen size, title fade, focus): also run mid-pinch, between frames.
    private func grow() {
        if model.growOrbs(viewSize: mapSize, cardID: model.card.activeID, cardProgress: model.card.progress,
                          force: false) != nil {
            allChanged = true
            growCamera = (model.camera.position, model.camera.scale)   // 3.3 — the reveal's home distance reads this pass's camera
            growDampedID = model.card.progress > 0.3 ? model.card.activeID : nil   // 5.7a — the damp is smoothstep(0.3, 0.6)
        }
    }

    private func stepCard() {
        #if targetEnvironment(macCatalyst)
        let now = mapClockNow()
        let occlusion = MapCardInput.macOcclusion
        #else
        let now: Double = 0, occlusion: CGFloat = 0
        #endif
        var input = MapCardInput(carded: canvasState?.cardedNodeID, now: now, occlusion: occlusion, viewSize: mapSize)
        if Self.phoneTimeSteps { input.timeStepDT = frameDT }   // 7.2 — the iPhone's morph on the frame's time
        if model.stepCard(input) { restWakePending = true }
        model.publish(to: canvasState)
    }

    private func stepLabels(now: TimeInterval, previous: TimeInterval) {
        model.stepLabels(viewBounds: CGRect(origin: .zero, size: mapSize), now: now, previous: previous)
        model.publish(to: canvasState)
    }

    /// A newcomer halo fades 0.5 → 0 over 5 minutes, then goes (the model forgets it).
    private func stepHalos(now: TimeInterval) {
        guard showsNewcomerHalos, model.hasHalos else { if !haloAlpha.isEmpty { haloAlpha = [:] }; return }
        for id in model.haloIDs {
            guard let born = model.haloBorn(id) else { continue }
            let progress = min((now - born) / Self.haloFadeDuration, 1)
            if progress >= 1 { model.clearHalo(id); haloAlpha[id] = nil } else { haloAlpha[id] = 0.5 * (1 - progress) }
        }
    }

    /// The frame's bookkeeping for the rest rule: the input clock, the card's morph, the push-apart's settling.
    private func noteActivity(_ now: TimeInterval) {
        cardMoving = abs(model.card.progress - lastCardProgressForIdle) > 0.0005
        lastCardProgressForIdle = model.card.progress
        if controller?.takeInputSinceLastFrame() == true { lastInputTime = now; stillsInputTime = now }
        if restWakePending { restWakePending = false; frameAsked = true }
        orbsMovedLastFrame = animatingThisFrame
        animatingThisFrame = false
    }
    private var cardMoving = false
    /// 2d · stage 7 · 7.2 — frames that encoded nothing because all three buffers were still with the GPU.
    private(set) var inFlightSkips = 0
    #if DEBUG
    /// 2d · stage 7 · 7.6 — `-MapPresentedStampSelfTest`: each presented handler's (run time, presentedTime) while non-nil.
    static var debugPresentedLog: [(handler: Double, presented: Double)]?
    #endif
    #if DEBUG
    /// 7.2 — the longest in-flight take on the main thread (ms; the rows reset it), `-MapGPUStall <ms>`, and the control
    /// (the old blocking wait).
    var debugInFlightWaitMaxMs = 0.0
    static var debugGPUStallMs: Double = UserDefaults.standard.double(forKey: "MapGPUStall")
    static var debugInFlightBlocking = false
    #endif
    /// 2d · stage 7 · 7.2 — `-MapPhoneTimeSteps YES` (DEBUG / PANBENCH, the iPhone, New only): the coast and the card morph
    /// step by the frame's time (a flick and a morph run the same path in time at 60 and at 120; today's 60 Hz numbers),
    /// not once a frame (the default: parity with today's Map, P12).
    #if DEBUG
    static var phoneTimeSteps = UserDefaults.standard.bool(forKey: "MapPhoneTimeSteps")
    #elseif PANBENCH
    static let phoneTimeSteps = UserDefaults.standard.bool(forKey: "MapPhoneTimeSteps")
    #else
    static let phoneTimeSteps = false
    #endif
    /// A change asked for a frame (a sync, the looks, the size, an attach): this frame drew it.
    private var frameAsked = false
    /// The last input (scroll, pinch, a touch or click-drag moving, a hover change, a touch down).
    private var lastInputTime: TimeInterval = 0

    /// 2.6 — the rest rule, structural (design §5 2.6): the link runs only while one of these holds. Nothing else keeps
    /// it awake (no "something moved" catch-all): input in the last 0.4 s, an input held, a coast, queued pointer
    /// movement, the model busy (a camera or orb glide, a label fade, the ripple), the card morphing, the push-apart
    /// settling, or a change that asked for one frame. Waking: a touch down, a scroll / pinch, a hover change
    /// (`wakeFromRest` with those reasons stamps the input clock) and every change (`wakeFromRest`).
    var restReason: String? {
        let now = CACurrentMediaTime()
        if now - lastInputTime < Self.idleDelay { return "input" }
        if !(controller?.heldInputs.isEmpty ?? true) { return "held" }
        if model.camera.coastVelocity != .zero { return "coast" }
        if model.camera.pending.events > 0 { return "pending" }
        if let b = model.busyReason { return b }
        if cardMoving { return "card" }
        if orbsMovedLastFrame { return "relax" }
        if let st = stills, !stillWants.isEmpty || st.inFlightCount > 0 { return "fill" }   // 3.2 — bounded: wants have room
        if stillsFadingCount > 0 { return "still" }   // 3.3 — a still's 0.2 s land fade (bounded)
        if let st = stills, st.tierFadingCount > 0 { return "still" }   // k.4h (review S1) — a tier cross-fade (0.12 s, pruned per frame)
        if frameAsked { return "frame" }
        if driftOn { return "drift" }   // 5.5 — today's Aura drift (tuner only): ≥ 30 a second
        if now - lastTiltStepTime < Self.idleDelay { return "tilt" }   // 7.1 — the Glass light moved a visible step: 30 a second
        return nil
    }
    private func decideRest(now: TimeInterval) {
        let reason = restReason
        frameAsked = false
        guard reason == nil else { return }
        link?.isPaused = true
        restPaused = true
        if canvasState?.mapAtRest == false { canvasState?.mapAtRest = true }   // the SwiftUI overlays' timelines pause too
        Perf.probe(.pause, 0)
        axTreeMade?.mapCameToRest(self)   // 6.5 — the final build after motion, only if a client was served a stale list
        // 4.1 — today's rule: while a halo fades the Map still rests, and one soft frame every 2 s steps it ("haloStep":
        // not input, no frame asked, so that frame rests again at once).
        if showsNewcomerHalos, model.hasHalos {
            restHaloTimer?.invalidate()
            restHaloTimer = Timer.scheduledTimer(withTimeInterval: Self.haloStepSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.wakeFromRest("haloStep", soft: true) }
            }
        }
    }
    /// 4.1 — the halo's step while the Map rests (today's `restHaloTimer`, `haloStepSeconds`).
    private var restHaloTimer: Timer?
    private static let haloStepSeconds: TimeInterval = 2.0

    /// Bring the instances (the CPU's copy) up to date with the model.
    private func syncInstances() {
        if stylesStale, let controller {
            stylesStale = false; allChanged = false
            _ = model.takeDirty()
            // 5.2 — the titles' ink follows the drawn look (Flat: 2.4's path)
            renderer.inkLook = drawnLook == .flat ? .flat : MapTitleInk.drawnTitleLook(lookTuning.orbLook, light: appearanceIsLight)
            renderer.inkTuning = lookTuning
            let fills = slotFills(controller)
            let study = Self.studyLooks.contains(drawnLook)
            renderer.lookFamilies = study ? studyFamilies(controller) : []   // 5.3 — before the titles (their ink reads them)
            renderer.rebuild(model, drawOrder: controller.drawOrder, isLight: appearanceIsLight, fills: fills,
                             inkGround: titleGroundFn())
            setLookOrbs(study)
            instancesChanged = true
            ringsStale = true   // 4.0 — the instances (and so the rings' owners) may have moved; the colours follow the appearance
            contrastStale = true   // 6.3 — and Increase Contrast's strokes (a sync, a look or appearance change)
        } else {
            let d = model.takeDirty()
            if allChanged { allChanged = false; renderer.update(model, slots: 0..<model.library.count); instancesChanged = true }
            else if !d.places.isEmpty || !d.scales.isEmpty || !d.alphas.isEmpty {
                renderer.update(model, slots: Set(d.places + d.scales + d.alphas))
                instancesChanged = true
            }
        }
        if ringsStale { ringsStale = false; buildRings() }
        if contrastStale { contrastStale = false; buildContrastRings() }   // 6.3
        stepUnderRings()
    }

    /// 2d · stage 4 · 4.1 — the newcomer halos and the landing ripples (under the orbs; today's z −0.5 / −1), set only when
    /// they change: a halo is today's `addNewcomerHalo` ring (the orb's radius + 12, stroke 2, in the orb's space; white at
    /// the halo's alpha 0.5 → 0 over 300 s); a ripple today's `playRipple` (world: radius (r + 50) × t, stroke 2, white
    /// 0.45 × (1 − t), t = elapsed / 0.55 on the model's clock).
    private func stepUnderRings() {
        guard !haloAlpha.isEmpty || model.ripplePlaying || !renderer.ringsUnder.isEmpty else { return }
        let lib = model.library
        var under: [MMRing] = []
        for id in haloAlpha.keys.sorted() {
            // 4.6b (review S1) — the alpha on the 8-bit target's own steps (1/255): 0.5 over 300 s moves one step about
            // every 2.3 s, so a fading halo sets the list then, not every awake frame (within half an 8-bit step of the exact alpha).
            guard let a = haloAlpha[id], case let q = (Float(a) * 255).rounded() / 255, q > 0,
                  let i = lib.index[id], let k = renderer.instance(ofSlot: i) else { continue }
            under.append(MMRing(p0: SIMD4(Float(k), 2, Float(lib.radius[i] + 12), 2), color: SIMD4(1, 1, 1, q)))
        }
        for r in model.ripples {
            let t = min(max((r.t0.map { lastUpdateTime - $0 } ?? 0) / MapModel.rippleDuration, 0), 1)
            under.append(MMRing(p0: SIMD4(-1, 3, Float((r.radius + 50) * t), 2), color: SIMD4(1, 1, 1, Float(0.45 * (1 - t))),
                                w: SIMD4(Float(r.centre.x), Float(r.centre.y), 0, 0)))
        }
        renderer.setRingsUnder(under)   // 4.6b — compares the under list only (≤ a few dozen rings)
    }

    // MARK: 2d · stage 4 · 4.0 — the selection and focus rings (today's `applySelectionOutline` / `applyFocusOutline`)

    /// Today's outline geometry and colours: radius = the orb's layout radius + 6 (selection) / + 6 (focus), stroke 3 / 4,
    /// both in the orb's own space; Klein #1B59C2 / cyan #00BFFF in light, the dark tuning's `selectionRing` / `focusRing`
    /// in dark (`mapTuning`: the baked values; TestFlight / DEBUG the tuner's).
    private func buildRings() {
        let light = appearanceIsLight
        let tuning = light ? nil : MapMetalRenderer.darkTuning()
        func rgba(_ c: UIColor) -> SIMD4<Float> {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD4(Float(r), Float(g), Float(b), Float(a))
        }
        let selColor = rgba(tuning?.selectionRing.uiColor ?? UIColor(red: 0x1B / 255.0, green: 0x59 / 255.0, blue: 0xC2 / 255.0, alpha: 1))
        let focusColor = rgba(tuning?.focusRing.uiColor ?? UIColor(red: 0x00 / 255.0, green: 0xBF / 255.0, blue: 0xFF / 255.0, alpha: 1))
        let lib = model.library
        func ring(_ id: String, kind: Float, extra: CGFloat, width: Float, _ color: SIMD4<Float>) -> MMRing? {
            guard let i = lib.index[id], let k = renderer.instance(ofSlot: i) else { return nil }
            let r = Float(CGFloat(model.orbs.layoutRadius[i]) + extra)
            return MMRing(p0: SIMD4(Float(k), kind, r, width), color: color)
        }
        // 2d · stage 5 · 5.2 — Outline (today's `syncOutlineEmphasis`): the selected / focused orbs' own rings double and the
        // separate rings hide (halos and the ripple stay: the under list).
        if drawnLook == .outline {
            var ks = Set<Int>()
            for id in lib.ids where selectionRingIDs.contains(id) || id == focusRingID || id == cursorRingID {   // 6.2 — the cursor too
                if let i = lib.index[id], let k = renderer.instance(ofSlot: i) { ks.insert(k) }
            }
            renderer.setOutlineEmphasis(ks)
            renderer.setRingsOver([])
            return
        }
        renderer.setOutlineEmphasis([])
        var over: [MMRing] = []
        over.reserveCapacity(selectionRingIDs.count + 1)
        // In the library's order (a fixed order: the list is the same whatever order the set iterates in).
        for id in lib.ids where selectionRingIDs.contains(id) {
            if let r = ring(id, kind: 0, extra: 6, width: 3, selColor) { over.append(r) }
        }
        if let id = focusRingID, let r = ring(id, kind: 1, extra: 6, width: 4, focusColor) { over.append(r) }
        // 2d · stage 6 · 6.2 — the keyboard cursor: the focus ring's geometry and colour (once, when it is not the focus's orb)
        if let id = cursorRingID, id != focusRingID, let r = ring(id, kind: 1, extra: 6, width: 4, focusColor) { over.append(r) }
        renderer.setRingsOver(over)
    }
    /// Each library slot's Map colour (`bubbleColor`, as today's sprites are styled from it).
    /// 2d · stage 5 · 5.3 — each slot's study family: `MapLookInputs.families` with today's inputs (`buildStudyFamilies`: the
    /// orb's territory slot when it has a node, the OKLCH hue of its Map colour).
    private func studyFamilies(_ controller: MapController) -> [Int] {
        let lib = model.library
        let byID = Dictionary(controller.currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let slots = controller.territorySlots
        let fam = MapLookInputs.families(
            ids: lib.ids,
            slot: { id in byID[id] == nil ? nil : slots[id] },
            hue: { id in byID[id].map { (CorpusPhysicsScene.oklch(controller.bubbleColor(for: $0)).h + 360).truncatingRemainder(dividingBy: 360) } })
        return lib.ids.map { fam.families[$0] ?? 0 }
    }
    /// 5.3 — the study attributes by instance (today's `styleAuraSprite` / `syncStudy2`: the stops — sorted dark → light for
    /// Gradient — the seed, the extent, Aura's rim). Called on a restyle only (a look, strength, appearance or orb change).
    private func setLookOrbs(_ study: Bool) {
        guard study else { renderer.setLookOrbs([]); return }
        let m = lookTuning, lib = model.library
        let aura = drawnLook == .aura   // 5.4 — on the light Map: Wash (unsorted stops, as today's styleWashSprite)
        let wash = aura && (lookState?.light ?? false)
        let ext = Float(wash ? m.wash.spriteExtent : aura ? m.aura.spriteExtent
                        : drawnLook == .riso ? m.riso.spriteExtent : m.gradient.spriteExtent)
        let fam = renderer.lookFamilies
        renderer.setLookOrbs(renderer.slotOfInstance.map { i in
            let st = MapLookInputs.stops(family: i < fam.count ? fam[i] : 0, seed: MapLookInputs.seed(lib.ids[i]), sorted: !aura)
            return MMLookOrb(a: SIMD4(st.a, st.seed), b: SIMD4(st.b, ext), c: SIMD4(st.c, 0), r: SIMD4(st.r, 0))
        })
    }
    private func slotFills(_ controller: MapController) -> [UIColor] {
        let lib = model.library
        var out = lib.baseFill.map { UIColor(red: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: 1) }
        for node in controller.currentNodes { if let i = lib.index[node.id] { out[i] = controller.bubbleColor(for: node) } }
        return out
    }
    /// Up to date, and copied into a buffer the GPU (or the proof's read-back) can see.
    private func upload() {
        syncInstances()
        renderer.upload(gpu: false)
    }

    /// The drawable is taken after every CPU step of the frame.
    private func draw() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        // 2d · stage 7 · 7.2 — the in-flight wait, non-blocking: no free buffer → this frame encodes nothing (counted) and
        // asks for the next one (the rest rule never pauses on a frame that was not drawn). Row `newMapInFlightWait`: the ms
        // the take spent (0 when a buffer was free).
        let takeT0 = CACurrentMediaTime()
        #if DEBUG
        let take: (buffer: MTLBuffer?, skipped: Bool) = Self.debugInFlightBlocking ? (buffer: renderer.upload(gpu: true), skipped: false)
            : renderer.uploadIfFree()   // the rows' control
        #else
        let take = renderer.uploadIfFree()
        #endif
        let waitMs = (CACurrentMediaTime() - takeT0) * 1000
        Perf.probe(.newMapInFlightWait, waitMs)
        #if DEBUG
        debugInFlightWaitMaxMs = max(debugInFlightWaitMaxMs, waitMs)
        #endif
        if take.skipped {
            inFlightSkips &+= 1
            Perf.probe(.newMapFrameSkipped, Double(inFlightSkips))
            frameAsked = true
            return
        }
        guard let orbs = take.buffer else { return }
        guard let cb = renderer.queue.makeCommandBuffer() else { renderer.inFlight.signal(); return }
        let sem = renderer.inFlight
        #if DEBUG
        if Self.debugGPUStallMs > 0 {   // `-MapGPUStall <ms>`: the buffer comes back that long after the GPU finished it
            let ms = Self.debugGPUStallMs
            cb.addCompletedHandler { _ in DispatchQueue.global().asyncAfter(deadline: .now() + ms / 1000) { sem.signal() } }
        } else {
            cb.addCompletedHandler { _ in sem.signal() }
        }
        #else
        cb.addCompletedHandler { _ in sem.signal() }
        #endif
        noteFrameGPU(cb)   // 3.2 — the pacing reads it
        let F = frameUniforms(pxPerPt: metalLayer.contentsScale)
        let w0 = CACurrentMediaTime()
        guard let drawable = metalLayer.nextDrawable() else { cb.commit(); return }
        Perf.probe(.drawableWait, (CACurrentMediaTime() - w0) * 1000)   // 2.6 — row 19: the drawable is taken last
        #if DEBUG
        debugLastWaitMs = (CACurrentMediaTime() - w0) * 1000
        #endif
        renderer.encode(into: drawable.texture, commandBuffer: cb, frame: F, orbs: orbs)
        #if targetEnvironment(simulator)
        presents &+= 1   // the Simulator has no presented handler: count the presents asked for
        #else
        drawable.addPresentedHandler { [weak self] d in
            let shown = d.presentedTime > 0
            DispatchQueue.main.async { if shown { self?.presents &+= 1 } }
            #if DEBUG || DEVSWITCHES
            // 2d · stage 7 · 7.6 — code 20 is stamped with the drawable's presentedTime (when it reached the glass), as today's
            // SKView hook stamps it; it was the handler's own run time, which carries the handler's dispatch delay into the
            // reader's on-time row (New only). A dropped drawable (presentedTime 0) keeps the handler's time, as today's does.
            if PerfRecorder.on {
                let ht = CACurrentMediaTime(), pt = d.presentedTime
                PerfRecorder.shared.noteProbe(MapProbe.presented.rawValue, shown ? 1 : 0, at: shown ? pt : ht)
                #if DEBUG
                DispatchQueue.main.async { MapMetalView.debugPresentedLog?.append((ht, pt)) }   // -MapPresentedStampSelfTest
                #endif
            }
            #endif
        }
        #endif
        #if DEBUG || DEVSWITCHES
        if PerfRecorder.on {   // row 38: the frame's GPU time
            cb.addCompletedHandler { cb in
                let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
                DispatchQueue.main.async { Perf.probe(.newMapGPU, ms) }
            }
        }
        #endif
        #if DEBUG
        if Self.morphTicksOn {
            debugTickSeq &+= 1
            let seq = debugTickSeq
            cb.addCompletedHandler { [weak self] cb in
                let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.debugGPU[seq, default: (0, 0)].gpuMs = ms
                    if self.debugGPU.count > 1200 { self.debugGPU = self.debugGPU.filter { $0.key > seq - 600 } }
                }
            }
            #if !targetEnvironment(simulator)
            drawable.addPresentedHandler { [weak self] d in
                let t = d.presentedTime
                DispatchQueue.main.async { self?.debugGPU[seq, default: (0, 0)].presented = t }
            }
            #endif
        }
        #endif
        cb.present(drawable)
        cb.commit()
        #if DEBUG
        debugFrameCommittedSeq = stillsSeq
        #endif
        commitStillFills(after: cb)   // 3.2 — right after the frame's
    }

    /// 2.5 — this frame's uniforms with the hover ring, and the renderer given this frame's pills (the model's labels,
    /// placed at the end of the frame: drawn in the same pass as the orbs they sit on, so their gap is 0 by construction).
    private func frameUniforms(pxPerPt: CGFloat) -> MMFrame {
        // 3.1 — the Map's size (the view's; the bench's while it drives the Map offscreen), as the field was built for it
        var F = MapMetalRenderer.frame(camera: model.camera, viewSize: mapSize, pxPerPt: pxPerPt, isLight: appearanceIsLight,
                                       ground: groundInputs, wells: wellsUniforms)
        let ringOn = hoverRingOn && model.hover.id != nil
        MapMetalRenderer.setRing(&F, centre: ringOn ? model.camera.cameraToView(hoverRingCentre) : nil, radius: hoverRingRadius)
        #if targetEnvironment(macCatalyst)
        // 4.3 — the box. 4.6e: Cards' look (UIKit's band, `MapBandLook`), light and dark.
        if let r = controller?.bandViewRect {
            F.band = SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY))
            let look = MapBandLook.colors(isLight: appearanceIsLight)
            F.bandFill = look.fill
            F.bandEdge = look.edge
        }
        #endif
        renderer.setPills(model.config.publishPills ? nil : model.labels.drawn, isLight: appearanceIsLight)
        MapMetalRenderer.applyA11y(&F, a11yLook, isLight: appearanceIsLight)   // 2d · stage 6 · 6.3
        applyLook(&F)   // 2d · stage 5 · 5.2
        measureOverlayGaps()
        return F
    }

    /// 2.5 — the `labelGap` / `ringGap` rows (as today's scene measures them before it draws): how far the pills and the
    /// hover ring sit from their orbs with the camera as it is NOW. Drawn from the same frame's model, they are 0.
    private(set) var lastLabelGap: CGFloat = 0
    private(set) var lastRingGap: CGFloat = 0
    private func measureOverlayGaps() {
        #if DEBUG || DEVSWITCHES
        #if DEBUG
        let forced = MapNewMapSelfTest.measuringGaps
        #else
        let forced = false
        #endif
        guard PerfRecorder.on || forced else { return }
        if !model.config.publishPills, !model.labels.drawn.isEmpty {
            var worst: CGFloat = 0
            for info in model.labels.drawn {
                guard let label = model.library.labels.first(where: { $0.key == info.key }) else { continue }
                var sum = CGPoint.zero, n: CGFloat = 0
                for id in label.memberIDs {
                    guard let i = model.library.index[id], let g = renderer.drawnCPU(slot: i) else { continue }
                    sum.x += CGFloat(g.p0.x); sum.y += CGFloat(g.p0.y); n += 1   // the orbs as this frame draws them
                }
                guard n > 0 else { continue }
                let p = model.camera.worldToView(CGPoint(x: sum.x / n, y: sum.y / n))
                worst = max(worst, hypot(p.x - info.screenPosition.x, p.y - info.screenPosition.y))
            }
            lastLabelGap = worst
            Perf.probe(.labelGap, Double(worst))
        }
        if hoverRingOn, let id = model.hover.id, let i = model.library.index[id], let g = renderer.drawnCPU(slot: i) {
            let c = model.camera.worldToCamera(CGPoint(x: CGFloat(g.p0.x), y: CGFloat(g.p0.y)))   // the orb as drawn
            lastRingGap = hypot(c.x - hoverRingCentre.x, c.y - hoverRingCentre.y)                  // the ring as drawn
            Perf.probe(.ringGap, Double(lastRingGap))
        }
        #endif
    }

    // MARK: hover (the scene's `hoverChanged` / `updateHoverOverlay`: the model decides, this draws the tag)

    private func updateHoverOverlay() {
        guard let id = model.hover.id, hoverRingOn,
              model.stepHover(hasView: true, maxOrbDiameter: Self.hoverLabelMaxOrbDiameter) else { return }
        let h = model.hover
        if abs(h.ringRadius - hoverRingRadius) > 0.25 { hoverRingRadius = h.ringRadius }
        hoverRingCentre = h.ringCentre
        guard let title = hoverTitle else { return }
        guard let v = h.tagCentre else {
            if canvasState?.hoverTag != nil { canvasState?.hoverTag = nil }
            return
        }
        if let t = canvasState?.hoverTag, t.id == id, hypot(t.centre.x - v.x, t.centre.y - v.y) < 0.25 { return }
        canvasState?.hoverTag = CanvasState.HoverTagInfo(id: id, title: title, tint: hoverTint, centre: v)
    }
}

// MARK: - The new Map as a `MapRendering`

extension MapMetalView: MapRendering {
    /// Build every instance from the controller's library and model (none before the first sync); the next growing pass
    /// runs in full.
    func attach(to controller: MapController) {
        self.controller = controller
        model = controller.model
        model.camera.viewSize = SIMD2(bounds.width, bounds.height)
        stylesStale = true
        model.invalidateGrowing(all: true)
        if pointerInput == nil, window != nil { pointerInput = MapPointerInput(target: controller, view: self) }
        syncInstances()
        stillsNodesStale = true
        if GoodFlowMapOrbs.current != .flat { MapOrbStills.warmPipelines() }   // 3.2 — off-main, before a fill needs them
        if let id = model.hover.id { hoverChanged(to: id) }   // 2d · stage 2 fix-ups (review note 6): the ring and tag come back
        refreshSelectionOutlines()   // 4.0 — as today's attach (the focus ring comes from CanvasView after a flip)
        #if targetEnvironment(macCatalyst)
        if controller.model.config.cardsSelection { MapKeys.current = self; controller.observeSelectMode(); controller.observeDetail() }   // 4.2, 4.6d
        #endif
        wakeFromRest("attach")
    }
    func detach() {
        restHaloTimer?.invalidate(); restHaloTimer = nil   // 4.1
        selectionRingIDs = []; focusRingID = nil; cursorRingID = nil; ringsStale = false   // 4.0 — as today's sprites take their rings with them
        renderer.setRings(over: [], under: [])
        stills?.purge(); stills = nil; renderer.clearStills()   // 3.2
        cardRevealHeld = nil; cardRevealLast = nil; columnFresh = false   // 5.7a (review S1) — no hold across a flip
        renderer.bubble = nil   // 4.4 — and the wash back to today's (the next renderer may be Today's, which never writes it)
        if canvasState?.focalWashOpacity != 1 { canvasState?.focalWashOpacity = 1 }
        cardPictureHover = nil   // Hero theme fix · 2 — the card's picture is the model's (it carries over a flip)
        renderer.rebuild(MapModel(), drawOrder: [], isLight: appearanceIsLight)
        hoverRingOn = false; hoverTitle = nil; hoverRingRadius = 0
        if canvasState?.hoverTag != nil { canvasState?.hoverTag = nil }
        link?.isPaused = true
        // 2d · stage 2 fix-ups (review should-fix 2) — a detached view writes nothing shared (`layoutSubviews` writes the
        // camera's view size, `decideRest` / a wake `mapAtRest`): a throwaway model, no bridge.
        canvasState = nil
        model = MapModel()
        controller = nil
    }

    func syncNodes(_ nodes: [Node], layoutPositions: [String: CanvasPosition], tagColors: [String: UIColor],
                   newNodeID: String?, uberNodeClusters: [UberNodeCluster], expandingFrom: CGPoint?,
                   neighborhoodCache: NeighborhoodCache?, nodeRadii: [String: CGFloat],
                   territoryColors: [String: UIColor], territorySlots: [String: Int]) {
        wakeFromRest("syncNodes")
        guard let controller else { return }
        #if DEBUG
        // `-MapSyntheticEntries <n>` (as today's scene: the library tiled into copies up to n entries; the bench's 5,235)
        var nodes = nodes, layoutPositions = layoutPositions, nodeRadii = nodeRadii
        CorpusPhysicsScene.syntheticLibrary(&nodes, &layoutPositions, &nodeRadii)
        #endif
        let t0 = CACurrentMediaTime()   // row 39: the sync and the buffers (not the DEBUG tiling above)
        axGeneration &+= 1   // 6.0 — the accessibility tree's region map follows the library
        _ = controller.sync(nodes, layoutPositions: layoutPositions, tagColors: tagColors, newNodeID: newNodeID,
                            uberNodeClusters: uberNodeClusters, expandingFrom: expandingFrom,
                            neighborhoodCache: neighborhoodCache, nodeRadii: nodeRadii, territoryColors: territoryColors,
                            territorySlots: territorySlots, halos: showsNewcomerHalos)
        stylesStale = true
        stillsNodesStale = true   // 3.2 — the stills' nodes (an edited entry's picture is redrawn)
        syncInstances()
        lastSyncMs = (CACurrentMediaTime() - t0) * 1000
        Perf.probe(.newMapSync, lastSyncMs)
        #if DEBUG
        if MapProofClock.owns { upload() }   // the proof reads the buffer back (no frame is drawn while it runs)
        #endif
    }
    func baseFillsChanged() { stylesStale = true; wakeFromRest("restyle") }
    func orbWillGlide(_ id: String) {}
    var drawnOrbCount: Int { renderer.instances.count }

    // 2d · stage 4 · 4.0 — the selection rings and the focus outline (today's scene's three calls, same triggers).
    func refreshSelectionOutlines() {
        wakeFromRest("refreshSelectionOutlines")
        let want: Set<String> = (selection?.isActive ?? false) ? (selection?.selected ?? []) : []
        if want != selectionRingIDs { selectionRingIDs = want; ringsStale = true }
    }
    func applySelectionOutline(nodeID: String, isSelected: Bool) {
        wakeFromRest("applySelectionOutline")
        guard isSelected != selectionRingIDs.contains(nodeID) else { return }
        if isSelected { selectionRingIDs.insert(nodeID) } else { selectionRingIDs.remove(nodeID) }
        ringsStale = true
    }
    func applyFocusOutline(nodeID: String?) {
        wakeFromRest("applyFocusOutline")
        guard nodeID != focusRingID else { return }
        focusRingID = nodeID
        ringsStale = true
    }
    func reloadOrbTitles() { stylesStale = true; wakeFromRest("titles") }
    /// 2d · stage 6 · 6.2 — the keyboard cursor's ring on this orb (nil: none). Only a change rebuilds the ring lists.
    func setKeyCursorRing(_ id: String?) {
        guard id != cursorRingID else { return }
        cursorRingID = id
        ringsStale = true
        wakeFromRest("keyCursor")
    }

    func wakeFromRest(_ reason: String, soft: Bool) {
        restHaloTimer?.invalidate(); restHaloTimer = nil   // 4.1 — any wake ends the rest's halo step (the next rest re-arms it)
        #if DEBUG
        debugWakeCount &+= 1   // 6.0 — row 8: an accessibility client wakes nothing
        debugWakes.append(reason); if debugWakes.count > 256 { debugWakes.removeFirst(128) }
        if Self.debugTickLogOn { debugWakeLog.append((CACurrentMediaTime(), reason, link?.isPaused ?? true)) }
        #endif
        if !soft { restWakePending = true }
        if reason == "defaults", focusRingID != nil || !selectionRingIDs.isEmpty { ringsStale = true }   // 4.0 — the tuner's ring colours
        if Self.inputReasons.contains(reason) { lastInputTime = CACurrentMediaTime() }   // 2.6 — touch down, hover change
        guard let link, window != nil, !sceneHidden else { return }
        if link.isPaused { link.isPaused = false; Perf.probe(.wake, MapProbeWake.code(reason)) }
        if restPaused { restPaused = false }
        if canvasState?.mapAtRest == true { canvasState?.mapAtRest = false }
    }
    /// The wake reasons that are input (they count on the input clock, as a moved finger does).
    private static let inputReasons: Set<String> = ["touch", "scroll", "pinch", "hover"]
    var viewPaused: Bool { link?.isPaused ?? true }
    func raiseRateForInput() {}

    var viewSize: CGSize { bounds.size }
    func growNow() { grow() }
    func hoverChanged(to id: String?) { hoverChanged(to: id, byCamera: false) }
    /// 3.8c — `byCamera` (the camera moved orbs under a still pointer): the ring and tag follow and a frame is asked, but
    /// the input clock isn't stamped (no 0.4 s awake after a coast ends: a camera-caused change is not the user's input).
    func hoverChanged(to id: String?, byCamera: Bool) {
        hoverRingOn = false
        hoverTitle = nil
        if canvasState?.hoverTag != nil { canvasState?.hoverTag = nil }
        hoverRingRadius = 0
        wakeFromRest(byCamera ? "hoverCamera" : "hover")
        guard let id, model.library.index[id] != nil, let controller else { return }
        hoverRingOn = true
        if let node = controller.currentNodes.first(where: { $0.id == id }), !node.title.isEmpty {
            hoverTitle = node.title
            hoverTint = controller.bubbleColor(for: node)
            hoverTagSize = MapHoverTagMetrics.size(of: node.title)
            model.setHover(id, tagSize: hoverTagSize)
        }
        updateHoverOverlay()
    }
    var legacyZoomActive: Bool { false }
    func resetZoom() {}
    func beginDrill(into clusterID: String) -> CGPoint? { nil }
}

/// `CanvasView` mounts this instead of the `SpriteView` while the switch says New.
struct MapMetalRepresentable: UIViewRepresentable {
    let view: MapMetalView
    func makeUIView(context: Context) -> MapMetalView { view }
    func updateUIView(_ v: MapMetalView, context: Context) {}
}

#if DEBUG
// MARK: - 2d · 2.3 — the hooks (MapDebugHooks): the proof harness and the self-tests on the new Map

extension MapMetalView: MapDebugHooks {
    var hookView: UIView? { self }
    var hookSize: CGSize { bounds.size }

    var debugCamera: (position: CGPoint, scale: CGFloat) { (model.camera.position, model.camera.scale) }
    var debugHoveredOrbID: String? { model.hover.id }
    /// 2d · stage 5 · 5.7a — 4.6f's held reveal (the opening card's orb), read by `-MapBubbleLiveSelfTest`'s rows 4–5.
    var debugCardRevealHeld: (id: String, reveal: Float)? { cardRevealHeld }
    var debugHoverTitle: String? { hoverTitle }
    var debugHoverOverlay: (ringCentre: CGPoint, ringRadius: CGFloat, label: CGRect?, orbDiameter: CGFloat)? {
        guard hoverRingOn, let id = model.hover.id, let i = model.library.index[id] else { return nil }
        let c = model.camera.cameraToView(model.hover.ringCentre)
        var label: CGRect?
        if let t = canvasState?.hoverTag, t.id == id {
            label = CGRect(x: t.centre.x - hoverTagSize.width / 2, y: t.centre.y - hoverTagSize.height / 2,
                           width: hoverTagSize.width, height: hoverTagSize.height)
        }
        return (c, hoverRingRadius, label, CGFloat(model.orbs.onScreenDiameter[i] ?? 0))
    }
    /// 2d · stage 4 · 4.0 — the ring instances as drawn: each on its orb's uploaded instance (the shader's arithmetic).
    func debugRings() -> [MapRingReading] {
        let cam = max(model.camera.scale, 0.0001)
        let names = ["selection", "focus", "halo", "ripple", "contrast"]
        var out: [MapRingReading] = []
        for g in renderer.ringsUnder + renderer.ringsContrast + renderer.ringsOver {
            let kind = names[min(max(Int(g.p0.y), 0), names.count - 1)]
            let k = Int(g.p0.x)
            if k >= 0 {
                guard k < renderer.instances.count else { continue }
                let slot = Int(renderer.instances[k].p2.w)
                guard let o = renderer.drawn(slot: slot) ?? renderer.drawnCPU(slot: slot), slot < model.library.count else { continue }
                let s = CGFloat(o.p0.w) / cam
                let screenW = g.p0.y > 3.5   // 6.3 — the contrast stroke: width in screen pt, inside the edge (the shader's)
                out.append(MapRingReading(kind: kind, id: model.library.ids[slot],
                                          centre: model.camera.worldToView(CGPoint(x: CGFloat(o.p0.x), y: CGFloat(o.p0.y))),
                                          radius: screenW ? CGFloat(g.p0.z) * s - CGFloat(g.p0.w) / 2 : CGFloat(g.p0.z) * s,
                                          width: screenW ? CGFloat(g.p0.w) : CGFloat(g.p0.w) * s,
                                          rgba: SIMD4(g.color.x, g.color.y, g.color.z, g.color.w * o.p2.x)))
            } else {
                out.append(MapRingReading(kind: kind, id: nil, centre: model.camera.worldToView(CGPoint(x: CGFloat(g.w.x), y: CGFloat(g.w.y))),
                                          radius: CGFloat(g.p0.z) / cam, width: CGFloat(g.p0.w) / cam, rgba: g.color))
            }
        }
        return out
    }
    /// 4.0 — how many times the ring lists were set (the ⌘A row: not once a frame).
    var debugRingSets: Int { renderer.ringSets }
    /// 4.1 — the wake reasons since the last read (the halo-at-rest row).
    func debugTakeWakes() -> [String] { defer { debugWakes = [] }; return debugWakes }
    func debugOrbCircle(_ id: String) -> (CGPoint, CGFloat)? {
        guard let p = debugOrbViewPoint(id), let i = model.library.index[id], let d = model.orbs.onScreenDiameter[i]
        else { return nil }
        return (p, CGFloat(d) / 2)
    }
    func debugOrbViewPoint(_ id: String) -> CGPoint? { model.orbPlace(id).map { model.camera.worldToView($0) } }
    var debugOrbIDs: [String] { model.library.ids }
    var debugTitledOrbIDs: [String] { (controller?.currentNodes ?? []).filter { !$0.title.isEmpty }.map(\.id) }
    func debugPointerGesture(_ body: (any MapDebugHooks) -> Void) {
        controller?.pointerGestureBegan(.scroll); body(self); controller?.applyPendingCamera()
        controller?.pointerGestureEnded(.scroll)
    }
    func debugPointerZoom(by f: CGFloat, at p: CGPoint) { controller?.pointerZoom(by: f, at: p) }
    func debugSetCameraScale(_ s: CGFloat) { wakeFromRest("debug"); model.camera.scale = s; grow() }
    var debugRestLine: String {
        String(format: "rest=%d busy=%@ camActions=%d scale=%.3f pos=(%.0f,%.0f) viewPaused=%d hidden=%d",
               restPaused ? 1 : 0, model.busyReason ?? "-", model.camera.isTweening ? 1 : 0, model.camera.scale,
               model.camera.position.x, model.camera.position.y, viewPaused ? 1 : 0, window == nil ? 1 : 0)
    }
    var debugRestPaused: Bool { restPaused }
    func debugCentre(on id: String, scale: CGFloat) {
        guard let p = model.orbPlace(id) else { return }
        wakeFromRest("debug")
        model.camera.removeAllTweens()
        model.camera.scale = scale
        model.camera.position = p
        grow()
    }
    func debugRenderStill(to path: String) -> Bool {
        guard let img = proofRender(scale: 2, clear: (0, 0, 0)), let data = UIImage(cgImage: img).pngData() else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
    var debugHoverInScreenSpace: Bool { true }
    func debugPointerPan(by t: CGPoint) { controller?.pointerPan(by: t) }
    func debugPointerHover(at p: CGPoint?) { controller?.pointerHover(at: p) }
    func debugContextMenuTitles(at p: CGPoint) -> [String] {
        guard let input = pointerInput, let c = controller, let id = c.orbID(atViewPoint: p),
              let menu = input.entryMenu(id: id, isPrivate: c.nodeIsPrivate(id)) else { return [] }
        func titles(_ m: UIMenu) -> [String] { m.children.flatMap { ($0 as? UIMenu).map(titles) ?? [$0.title] } }
        return titles(menu)
    }
    var debugRecognizers: String {
        (gestureRecognizers ?? []).compactMap { g -> String? in
            switch g {
            case let p as UIPinchGestureRecognizer: return "pinch(touchTypes=\(p.allowedTouchTypes.map(\.intValue)))"
            case let p as UIPanGestureRecognizer where p.allowedTouchTypes.isEmpty: return "scroll(mask=\(p.allowedScrollTypesMask.rawValue))"
            case is UIHoverGestureRecognizer: return "hover"
            default: return nil
            }
        }.joined(separator: " ")
    }
    func debugSceneUnder(_ p: CGPoint) -> CGPoint { model.camera.viewToWorld(p) }
    /// 2.5 — this frame's pills and ring measured against the orbs as drawn (the gap rows), and how many pills draw.
    func debugMeasureGaps() -> (label: CGFloat, pills: Int, ring: Bool, ringGap: CGFloat) {
        lastLabelGap = 0; lastRingGap = 0
        _ = frameUniforms(pxPerPt: metalLayer.contentsScale)
        return (lastLabelGap, renderer.pills.count, hoverRingOn && model.hover.id != nil, lastRingGap)
    }
    /// 2.6 — the bench's uniforms (the frame's, with the pills and the ring).
    func benchUniforms(pxPerPt: CGFloat) -> MMFrame { frameUniforms(pxPerPt: pxPerPt) }

    /// 2d · stage 3 · 3.1 — `-MapWellsSelfTest` on the new Map: the wells' uniforms and the last field built, and the
    /// shared builder called afresh on the model as it is now (nil bytes = the warp draws nothing).
    var debugWells: MapWellsDebugState {
        var s = MapWellsDebugState()
        s.mode = wellsUniforms.mode
        s.rippleAmt = groundInputs?.rippleAmount ?? -1
        s.last = renderer.debugFieldBytes()   // 3.1b — the GPU's field, read back
        s.lastMaxW = debugLastPacked.maxW
        // 3.1b — the shared CPU builder on the same packed inputs the GPU field was drawn from (the parity row)
        let lp = debugLastPacked
        s.cpuSameInputs = MapWellsField.build(orbs: lp.orbs, falloff: 1.0, massRange: lp.massRange, viewW: lp.viewW, viewH: lp.viewH,
                                              isLight: debugLastLight)
        s.gpu = true
        let isLight = appearanceIsLight, w = Double(mapSize.width), h = Double(mapSize.height)
        let reach = MapWellsField.reachUnits(isLight: isLight, tuning: isLight ? nil : MapMetalRenderer.darkTuning())
        let wp = MapWellsField.pack(model: model, viewW: w, viewH: h, isLight: isLight, reachUnits: reach,
                                    present: nil, count: model.library.count)
        s.maxW = wp.maxW; s.titles = wp.titlesVisible; s.packed = wp.orbs.count
        if wp.drawn {
            s.fresh = MapWellsField.build(orbs: wp.orbs, falloff: 1.0, massRange: wp.massRange, viewW: w, viewH: h, isLight: isLight)
        }
        return s
    }

    // The proof harness (as the scene's: the same resets, the same fixed clock, the controller's input paths).
    func proofBegin() {
        MapProofClock.owns = false
        controller?.pointerHover(at: nil)
        MapProofClock.owns = true
        link?.isPaused = true
        model.camera.coastVelocity = .zero
        model.camera.pending = MapPendingCamera()
        model.camera.springDueAfterPending = false
        controller?.heldInputs = []
        model.resetOrbsHome()
        model.resetLabelFades()
        model.invalidateGrowing(all: true)
        orbsMovedLastFrame = false; animatingThisFrame = false
        model.resetRelax()
        model.resetCardClock()
        glassTilt.smoothed = .zero   // 7.1 — as today's proofBegin
        MapProofClock.events = []
        MapProofClock.t = MapProofClock.origin + 100
        lastUpdateTime = MapProofClock.t
        model.setHalosBorn(at: MapProofClock.t - 60)
        frameDT = 1.0 / 120.0
        allChanged = true
        upload()
    }
    func proofEnd() {
        MapProofClock.owns = false
        model.shiftHalos(by: CACurrentMediaTime() - MapProofClock.t)   // the halos' age carries on the wall clock
        lastUpdateTime = 0
        wakeFromRest("proof")
    }
    func proofStep(dt: TimeInterval) {
        MapProofClock.t += dt
        MapProofClock.stepping = true
        frame(now: MapProofClock.t)
        upload()
        MapProofClock.stepping = false
        MapProofClock.updates += 1; MapProofClock.finishes += 1
    }
    func proofSetCamera(_ position: CGPoint, scale: CGFloat) {
        model.camera.coastVelocity = .zero
        model.camera.pending = MapPendingCamera()
        model.camera.removeAllTweens()
        model.camera.scale = scale
        model.camera.position = position
    }
    func proofPan(by t: CGPoint) { controller?.pointerPan(by: t) }
    func proofZoom(by f: CGFloat, at p: CGPoint) { controller?.pointerZoom(by: f, at: p) }
    func proofCoast(_ v: CGPoint) { model.camera.coastVelocity = v }
    func proofGestureBegan() { controller?.pointerGestureBegan(.scroll) }
    func proofGestureEnded(velocity: CGPoint?) { controller?.pointerGestureEnded(.scroll, velocity: velocity) }
    func proofKeyboard(_ c: AppCommand) { controller?.keyboardZoom(c) }
    func proofHover(at p: CGPoint?) {
        MapProofClock.hoverDriven = true
        controller?.pointerHover(at: p)
        MapProofClock.hoverDriven = false
    }
    func proofCard(_ id: String?) { canvasState?.cardedNodeID = id }
    var proofLibrary: (nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat]) {
        let lib = model.library
        var radii: [String: CGFloat] = [:]
        for (i, id) in lib.ids.enumerated() { if let r = lib.targetRadius[i] { radii[id] = CGFloat(r) } }   // the layout's (as today's)
        return (controller?.currentNodes ?? [], controller?.positionMap ?? [:], radii)
    }
    var proofHasUberNodes: Bool { false }
    var proofClockLine: String {
        "updates=\(MapProofClock.updates) finishes=\(MapProofClock.finishes) refused=\(MapProofClock.refused) size=\(bounds.size) renderer=metal"
    }
    func proofSync(nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat], newNodeID: String?) {
        guard let c = controller else { return }
        syncNodes(nodes, layoutPositions: positions, tagColors: c.tagColors, newNodeID: newNodeID, uberNodeClusters: [],
                  expandingFrom: nil, neighborhoodCache: c.neighborhoodCache, nodeRadii: radii,
                  territoryColors: c.territoryColors, territorySlots: c.territorySlots)
    }
    var proofPanBounds: (centre: CGPoint, limit: CGFloat) {
        (CGPoint(x: model.library.panBoundsCentre.x, y: model.library.panBoundsCentre.y), CGFloat(model.library.panBoundsLimit))
    }
    var proofSettled: Bool {
        !model.labels.fading && !orbsMovedLastFrame && model.camera.coastVelocity == .zero && !model.camera.isTweening
            && !model.orbsTweening && !model.ripplePlaying
    }
    /// What the GPU was given: every orb's place, scale and alpha READ BACK from the uploaded instance buffer (Float32);
    /// its on-screen size and title fade from the model (the instance's title fade is the model's too).
    func proofFrame() -> MapProofFrame {
        let lib = model.library
        var orbs: [(id: String, x: CGFloat, y: CGFloat, scale: CGFloat, diameter: CGFloat, title: CGFloat, alpha: CGFloat)] = []
        orbs.reserveCapacity(lib.count)
        var actions = model.camera.isTweening ? 1 : 0
        var haloAlphas: [String] = []
        for (i, id) in lib.ids.enumerated() {
            guard let g = renderer.drawn(slot: i) else { continue }
            orbs.append((id, CGFloat(g.p0.x), CGFloat(g.p0.y), CGFloat(g.p0.w),
                         CGFloat(model.orbs.onScreenDiameter[i] ?? -1), CGFloat(model.orbs.titleFade[i] ?? -1), CGFloat(g.p2.x)))
            if model.orbIsTweening(id) { actions += 1 }
            if let a = haloAlpha[id], model.haloBorn(id) != nil { haloAlphas.append("[\(Self.js(id)),\(Self.f(a))]") }
        }
        actions += model.ripplePlaying ? 1 : 0
        let pills = (model.config.publishPills ? canvasState?.territoryLabels ?? [] : model.labels.drawn).map {
            ($0.key, $0.screenPosition.x, $0.screenPosition.y, $0.lodAlpha * $0.declutterAlpha)
        }.sorted { $0.0 < $1.0 }
        var card = "[]"
        if let s = canvasState {
            card = "[\(Self.js(s.currentFocalNodeID)),\(Self.js(s.disengagingFocalNodeID)),"
                + "\(Self.f(s.focalNodeScreenPosition.x)),\(Self.f(s.focalNodeScreenPosition.y)),"
                + "\(Self.f(s.focalNodeDiameter)),\(Self.f(s.focalNodeFinalDiameter)),"
                + "\(Self.f(s.focalScaleProgress)),\(Self.f(s.focalMorph)),\(Self.js(s.focalNodeShadeHex)),"
                + "\(Self.js(s.cardedNodeID))]"
        }
        var hover = "[]"
        if hoverRingOn, let id = model.hover.id {
            let c = model.camera.cameraToView(CGPoint(x: CGFloat(Float(hoverRingCentre.x)), y: CGFloat(Float(hoverRingCentre.y))))
            let t = canvasState?.hoverTag
            hover = "[\(Self.js(id)),\(Self.f(c.x)),\(Self.f(c.y)),\(Self.f(hoverRingRadius)),"
                + "\(Self.js(t?.id)),\(Self.f(t?.centre.x ?? 0)),\(Self.f(t?.centre.y ?? 0))]"
        }
        let extras = "\"k\":\(card),\"hv\":\(hover),\"hn\":\(Self.js(model.hapticNearestID)),"
            + "\"b\":\(Self.js(model.busyReason ?? "")),\"ha\":[\(haloAlphas.joined(separator: ","))]"
        return MapProofFrame(camera: (model.camera.position.x, model.camera.position.y, model.camera.scale), orbs: orbs,
                             pills: pills, actions: actions, halos: model.haloIDs.count, extras: extras)
    }
    /// 2d · 2.3 — for a still: every orb's drawn radius (world pt: base × scale, read back from the GPU's buffer) and its
    /// base radius (the library's), so a comparison can take today's radius as base × today's drawn scale.
    var proofDrawnJSON: String {
        let lib = model.library
        let rows = lib.ids.indices.compactMap { i -> String? in
            guard let g = renderer.drawn(slot: i) else { return nil }
            return "[\(Self.js(lib.ids[i])),\(Self.f(CGFloat(g.p0.z * g.p0.w))),\(Self.f(CGFloat(lib.radius[i]))),\(Int(g.p4.y))]"
        }
        // 2.4 — the glyphs drawn: every glyph instance of an orb whose title shows (fade > 0.5).
        let tg = lib.ids.indices.reduce(0) { n, i in
            (model.orbs.titleFade[i] ?? 0) > 0.5 ? n + Int(renderer.drawn(slot: i)?.p4.y ?? 0) : n
        }
        // 5.3 — the study attributes' uploads so far (count, bytes): a steady frame adds none, a style change one
        return ",\"renderer\":\"metal\",\"tg\":\(tg),\"lookSets\":[\(renderer.lookSets),\(renderer.lookBytes)],\"dr\":[" + rows.joined(separator: ",") + "]"
    }
    #if DEBUG
    /// 2d · stage 5 · 5.5 — the study looks' u_time as last pushed (`-MapLookFallbackSelfTest` drift rows).
    var debugLookTime: Float { renderer.lookU.x.x }
    #endif
    #if DEBUG
    /// 2d · stage 5 · 5.1 — `-MapLookGateFault <k>`: a deliberate one-term error for the gate's positive control (the
    /// orbs' saturation × (1 + k) in both branches of `mm_orb_f`). Never on in a proof. 5.2b — a negative k is written
    /// `neg0.1` (a value with a leading "−" is read as a flag by the argument domain).
    static let gateFault: Float = {
        let s = UserDefaults.standard.string(forKey: "MapLookGateFault") ?? ""
        return s.hasPrefix("neg") ? -(Float(s.dropFirst(3)) ?? 0) : Float(s) ?? 0
    }()
    #endif
    #if DEBUG
    /// 2d · stage 5 · 5.1 — `-MapLookInputsSelfTest`: the look's inputs as the new Map draws them (its frame and instances),
    /// under the same keys as Today's read-back (`CorpusPhysicsScene.debugLookInputs`).
    func debugLookInputs() -> (drawn: String, values: [(String, [Float])]) {
        let F = benchUniforms(pxPerPt: contentScaleFactor)
        let light = F.cam.w > 0.5
        var out: [(String, [Float])] = [("orb.u_fr_on", [F.look.x])]
        func cols(_ c: [SIMD4<Float>]) -> [Float] { c.flatMap { [$0.x, $0.y, $0.z, $0.w] } }
        if F.look.x == 2 {   // 5.2 — Glass
            out.append(("orb.u_gl_look", cols([F.gl0, F.gl1, F.gl2, F.gl3])))
            out.append(("orb.u_gl_arc", cols([F.ga0, F.ga1, F.ga2, F.ga3])))
        } else if F.look.x == 3 {
            out.append(("orb.u_gl_look.c0", cols([F.gl0])))
        }
        if light { out.append(("orb.u_orb_opacity", [F.cam.z])) }
        let lib = model.library
        if renderer.lookKind != 0 {   // 5.3 — Aura / Gradient: the matrix and each orb's attributes, under today's keys
            let U = renderer.lookU
            let lk = renderer.lookKind   // 5.4 — + Riso (s2), Wash (wash.u_wa, today's shader 2) and the ground variant
            out.append((lk == 1 ? "aura.u_au" : lk == 4 ? "wash.u_wa" : "s2.u_s2", cols([U.m0, U.m1, U.m2, U.m3])))
            if lk >= 3 { let v = renderer.lookGround; out.append(("look.groundVariant", [Float(v & 1), Float((v >> 1) & 1), Float((v >> 2) & 1)])) }
            for i in lib.ids.indices.sorted(by: { lib.ids[$0] < lib.ids[$1] }) {
                guard let k = renderer.instance(ofSlot: i), k < renderer.lookOrbs.count else { continue }
                let o = renderer.lookOrbs[k], id = lib.ids[i]
                out.append(("orb/\(id).shader", [lk == 1 ? 1 : lk == 4 ? 2 : 3]))
                out.append(("orb/\(id).a_au_a", cols([o.a]))); out.append(("orb/\(id).a_au_b", cols([o.b])))
                out.append(("orb/\(id).a_au_c", cols([o.c])))
                if renderer.lookKind == 1 { out.append(("orb/\(id).a_au_r", cols([o.r]))) }
            }
        }
        for i in lib.ids.indices.sorted(by: { lib.ids[$0] < lib.ids[$1] }) {
            if let v = renderer.debugInk(slot: i) { out.append(("ink/\(lib.ids[i])", [v.x, v.y, v.z, v.w])) }
        }
        return (drawnLook.rawValue, out)
    }
    #endif
    var proofHaloIDs: [String] { model.haloIDs }
    var proofHomes: [String: CGPoint] {
        var out: [String: CGPoint] = [:]
        for (i, id) in model.library.ids.enumerated() { out[id] = CGPoint(x: model.library.home[i].x, y: model.library.home[i].y) }
        return out
    }
    var proofTitledIDs: Set<String> {
        Set(model.library.ids.indices.filter { !model.library.title[$0].isEmpty }.map { model.library.ids[$0] })
    }
    private static func f(_ v: CGFloat) -> String { String(format: "%.4f", Double(v)) }
    private static func js(_ s: String?) -> String {
        guard let s else { return "null" }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// 3.2 — every wanted still filled now, unpaced, waited on and landed (the proof harness's stills and the self-tests;
    /// never the frame path). Nothing under Flat.
    func debugFillStillsNow() {
        guard GoodFlowMapOrbs.current != .flat else { return }
        let variant = GoodFlowSettings.shared.variant
        for _ in 0..<400 where !MapOrbStills.pipelinesWarm(variant) { MapOrbStills.warmPipelines(); Thread.sleep(forTimeInterval: 0.02) }
        let input = stillsInput
        stillsInput = false   // 3.6 — every still at the tier it wants (no lower tier first)
        defer { stillsInput = input }
        for _ in 0..<64 {
            stepStills()
            guard let st = stills, !stillWants.isEmpty, let cb = renderer.queue.makeCommandBuffer() else { break }
            let jobs = stillWants.compactMap { stillJob(slot: $0.slot, tier: $0.tier) }
            guard !jobs.isEmpty else { break }
            let b = st.encode(jobs, into: cb, variant: variant, seq: stillsSeq)
            cb.commit(); cb.waitUntilCompleted()
            st.land(b, gpuMs: MapOrbStills.ownGPUms(cb, after: nil))
            debugLastBatch = b
        }
        stills?.debugSettleFades()   // 3.3 — the harness's stills show every landed still past its 0.2 s land fade
        stepStills()
    }
    /// 3.2 — one still's job (`-MapRevealSelfTest` (S)).
    func debugStillJob(slot i: Int, tier t: Int) -> MapOrbStills.Job? { stillJob(slot: i, tier: t) }
    /// 3.2 — one tick as the link runs it, offscreen into `tex`: the frame on the harness clock, the frame's command buffer
    /// committed, then this tick's paced fills (`-MapRevealSelfTest` (5)).
    func debugTick(dt: TimeInterval, into tex: MTLTexture) {
        MapProofClock.t += dt
        MapProofClock.stepping = true
        frame(now: MapProofClock.t)
        MapProofClock.stepping = false
        guard let cb = renderer.queue.makeCommandBuffer(), let orbs = renderer.upload(gpu: true) else { return }
        let sem = renderer.inFlight
        cb.addCompletedHandler { _ in sem.signal() }
        noteFrameGPU(cb)
        let F = frameUniforms(pxPerPt: 2)
        renderer.encode(into: tex, commandBuffer: cb, frame: F, orbs: orbs)
        cb.commit()
        debugFrameCommittedSeq = stillsSeq
        commitStillFills(after: cb)
    }
    /// 3.5 — `-NewMapBench` cases C / D: this tick's paced fills exactly as `draw()` commits them (right after the frame's
    /// buffer), with `frameGPUms` as the pacing's "last frame's GPU time" (the bench waits on its frames, so their async
    /// completions never reach the main queue while it runs). Returns the fill buffer to wait on and land (nil = none).
    func debugBenchFills(lastFrameGPUms ms: Double, frame: MTLCommandBuffer) -> (cb: MTLCommandBuffer, batch: MapOrbStills.Batch)? {
        lastFrameGPUms = ms
        debugFrameCommittedSeq = stillsSeq
        return commitStillFills(after: frame)
    }

    /// The Map rendered OFFSCREEN by the same renderer (a texture, not the drawable): works with the screen locked.
    /// Lab Map port (`-MapLookStillsStops`, 2026-12-31) — the GPU's inputs for this still as JSON, so the browser port can be
    /// checked number for number: the frame's uniforms (`MMFrame`, float4s in declaration order), every orb instance in
    /// instance order (+ its slot's id), the title glyphs, the pills and their glyphs, the dot levels, the wells field
    /// (40 × 80 RGBA8, base64) and the pills' glass. Call after `proofRender` (the same frame's state).
    func proofGPUJSON(scale: CGFloat) -> String {
        let F = frameUniforms(pxPerPt: scale)
        func fl(_ v: [Float]) -> String { v.map { $0.isFinite ? String(format: "%.7g", $0) : "0" }.joined(separator: ",") }
        func v4(_ a: [SIMD4<Float>]) -> String { "[" + fl(a.flatMap { [$0.x, $0.y, $0.z, $0.w] }) + "]" }
        let frame: [Float] = withUnsafeBytes(of: F) { Array($0.bindMemory(to: Float.self)) }
        let r = renderer
        let ids = r.instances.indices.map { k -> String in
            let i = k < r.debugSlotOfInstance.count ? r.debugSlotOfInstance[k] : -1
            return i >= 0 && i < model.library.ids.count ? "\"\(model.library.ids[i])\"" : "null"
        }
        let orbs = r.instances.flatMap { [$0.p0, $0.fill, $0.p2, $0.stroke, $0.p4, $0.p5, $0.p6, $0.p7] }
        let glyphs = r.glyphs.flatMap { [$0.plane, $0.uv, $0.ink, $0.g3] }
        let pills = r.pills.flatMap { [$0.p0, $0.p1, $0.stroke] }
        let pg = r.debugPillGlyphs.flatMap { [$0.plane, $0.uv, $0.ink, $0.g3] }
        let lv = MapMetalRenderer.dotLevels(F).map { [$0.lv] }.flatMap { $0 }
        let field = Data(r.debugFieldBytes()).base64EncodedString()
        let g = MapPillStyle.glass
        return "{\"frame\":[\(fl(frame))],\"ids\":[\(ids.joined(separator: ","))],\"orbs\":\(v4(orbs)),\"glyphs\":\(v4(glyphs)),"
            + "\"pills\":\(v4(pills)),\"pillGlyphs\":\(v4(pg)),\"dotLevels\":\(v4(lv)),\"field\":\"\(field)\","
            + "\"glass\":[\(g.levels),\(g.offset),\(g.tint)],\"pillFont\":\"\(MapPillStyle.font.atlasName)\","
            + "\"orbFont\":\"\(MapOrbFont.current.atlasName)\",\"mapSize\":[\(mapSize.width),\(mapSize.height)]}"
    }
    func proofRender(scale: CGFloat, clear: (Double, Double, Double), hidingTitleOf hidden: String? = nil,
                     hidingOrbOf hiddenOrb: String? = nil) -> CGImage? {
        if !Self.debugSkipProofFill { debugFillStillsNow() }   // 3.2 — "Orbs" ≠ Flat: every wanted still filled first (unpaced; the harness's stills); k.4's "ship" pass draws what the ticks left
        MapMetalPipelines.shared?.debugWaitGroundLook()   // 5.7d — Riso's / Wash's variants built (the stills never draw the fallback)
        upload()
        // 4.4 — `-MapCardMorphSelfTest`'s title read: one orb's title faded to 0 in this render only (the uploaded copy)
        if let hidden, let i = model.library.index[hidden], let k = renderer.instance(ofSlot: i), let b = renderer.uploaded {
            b.contents().bindMemory(to: MMOrb.self, capacity: renderer.instances.count)[k].p2.z = 0
        }
        if let hiddenOrb, let i = model.library.index[hiddenOrb], let k = renderer.instance(ofSlot: i), let b = renderer.uploaded {
            b.contents().bindMemory(to: MMOrb.self, capacity: renderer.instances.count)[k].p2.x = 0   // the orb and its title
        }
        if Self.debugFullRevealRender, let b = renderer.uploaded {   // k.4 — the alias sweep: every still shown in full (its tier as chosen)
            let o = b.contents().bindMemory(to: MMOrb.self, capacity: renderer.instances.count)
            for k in renderer.instances.indices where o[k].p5 != .zero { o[k].p5.z = 1; o[k].p5.w = 1 }
        }
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MapMetalRenderer.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard w > 0, h > 0, let tex = renderer.device.makeTexture(descriptor: desc), let cb = renderer.queue.makeCommandBuffer()
        else { return nil }
        let F = frameUniforms(pxPerPt: scale)
        renderer.encode(into: tex, commandBuffer: cb, frame: F, orbs: renderer.uploaded)
        cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            return ctx.makeImage()
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
/// 2d · stage 4 · 4.6e — the box on the Map in Cards' look: UIKit's band (`_UISelectionBandView`, what
/// `UIBandSelectionInteraction` draws over Cards), read from the view itself (`-BandLookProbe`, 2026-12-03): light, black
/// at 6.5 % with a 1 pt black edge at 25.9 % drawn over it; dark, white at 6.2 % with a white edge at 24.7 %; no corner
/// radius. Window F measured the light one on Cards (the fill = ground × 0.93, the edge = ground × 0.69). The shader draws
/// the edge INSTEAD of the fill, so the edge's alpha here is the two composed (a_e + a_f − a_e·a_f).
enum MapBandLook {
    static let light = (fillAlpha: Float(0.065), edgeAlpha: Float(0.259))
    static let dark = (fillAlpha: Float(0.062), edgeAlpha: Float(0.247))
    static func colors(isLight: Bool) -> (fill: SIMD4<Float>, edge: SIMD4<Float>) {
        let k = isLight ? light : dark
        let c: Float = isLight ? 0 : 1
        let edge = k.edgeAlpha + k.fillAlpha - k.edgeAlpha * k.fillAlpha
        return (SIMD4(c, c, c, k.fillAlpha), SIMD4(c, c, c, edge))
    }
}
#endif

// 2d · stage 5 · 5.6 — the look switches every build reads (`noteLook`, `applyLook`, the harness): moved out of the DEBUG-only
// `MapDebugHooks` extension, where they sat since 5.1 / 5.3 and broke the Release and Perf builds (found by 5.6's Release check).
extension MapMetalView {
    /// 2d · stage 5 · 5.1 — the looks the new Map draws (the stills and the gate skip the rest). Grows per step.
    static let supportedLooks: Set<MapOrbLook> = [.flat, .glass, .outline, .aura, .gradient, .riso]   // 5.3 + Aura, Gradient; 5.4 + Riso
    /// 5.3 — Aura on the light Map draws as Wash: 5.4 draws it (`noteLook`).
    static let drawsWash = true
    /// 5.4 — the looks drawn by their own quads (`mm_look_v`): Aura (Wash on the light Map), Gradient, Riso.
    static let studyLooks: Set<MapOrbLook> = [.aura, .gradient, .riso]
    #if DEBUG
    /// 2d · stage 5 · 5.3 — the frag-coord / noise-row probes (A/B on the real cells, Mac): SpriteKit's gl_FragCoord in
    /// today's offscreen stills is Metal's own (top-left, pixel centres): with it the grain matches (Aura / Gradient O mean
    /// 0.15–0.17); `-MapLookFragFlip 1` = y up from the bottom (the design's guess) reads 1.2–2.6. The noise rows: StudyNoise's
    /// row j = the texture's row j; `-MapLookNoiseFlip 1` = the other order reads 16–20 (the positive control).
    static let lookFragFlip: Float = UserDefaults.standard.string(forKey: "MapLookFragFlip") == "1" ? 1 : 0
    static let lookNoiseFlip: Float = UserDefaults.standard.string(forKey: "MapLookNoiseFlip") == "1" ? 1 : 0
    #else
    static let lookFragFlip: Float = 0
    static let lookNoiseFlip: Float = 0
    #endif
}
