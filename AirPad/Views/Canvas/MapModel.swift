//
//  MapModel.swift — sweep 2d, stage 1: the Map's state as plain numbers, apart from SpriteKit.
//
//  Today's Map (`CorpusPhysicsScene`) keeps its truth on SpriteKit's own objects. Stage 1 moves it here, one owner per
//  step (design: Ops `design-refs/sweep-2d/stage1-mapmodel-design.md`), so that a second renderer can draw from the same
//  numbers. Step 1.2 = the library (what a sync gives the Map); the scene's per-library dictionaries are views of it.
//  Step 1.3 = the camera (place, zoom, coast, glides, the Mac's queued input, the projection).
//  Nothing here imports SpriteKit or UIKit.
//

import CoreGraphics
import simd

/// A region (territory) label: its key, name, colour and member orbs (ids, in the layout's order).
/// `CorpusPhysicsScene.TerritoryLabel` is this type.
struct MapRegion {
    /// Unique territory key ("col:<id>" / "tag:<name>"). Distinct from `name` so two same-named territories (a collection
    /// and a tag both named "AirPad") get distinct Identifiable ids downstream.
    let key: String
    let name: String
    let colorHex: String
    let memberIDs: [String]
}

/// The pan disc's constants (were `CorpusPhysicsScene.PanBounds`).
enum MapPanBounds {
    /// Slack past the outermost node. ★ This is what guarantees a rim node or territory label can be brought to the
    /// CENTRE of the screen: the camera position IS what sits at screen centre, so reaching the outermost node needs
    /// `limit ≥ radius`, and 1.18 leaves 18% beyond that. Multiplicative, so the guarantee is scale-free.
    static let slack: Double = 1.18
    /// Floor for an empty / one-node corpus, where the measured radius is 0 or tiny and the camera would otherwise be
    /// pinned. ≈ the world-space half-diagonal of the viewport at max zoom-out (hypot(440, 956)/2 × 4.0 ≈ 2105 on a
    /// 440×956 screen), i.e. a new user with two nodes can always pan a full screen away from them.
    static let emptyCorpusFloor: Double = 2000
    /// The standard iOS rubber-band coefficient.
    static let rubberBandCoefficient: Double = 0.55
    /// Key of the spring-back, so it can be cancelled without touching the programmatic camera glides.
    static let springKey = "panSpring"
}

/// What one sync gives the Map: every orb's id and layout values, in ONE fixed order. Value type, rebuilt on every sync.
/// Index = orb slot; slots follow `ids`, the orbs' ids SORTED (2d · 1.1: a pure function of the set, so the loops whose
/// result depends on visiting order give the same result on every launch).
struct MapLibrary {
    /// Sorted ids (= 1.1's `orderedIDs`).
    private(set) var ids: [String] = []
    private(set) var index: [String: Int] = [:]
    /// Saved place (the layout's target, scene coords: y up). Was `nodeRestingPositions`.
    var home: [SIMD2<Double>] = []
    /// Intrinsic layout radius, recorded when the orb's sprite is made (a later relayout's radius change is a scale).
    /// Was `nodeIntrinsicRadii`.
    var radius: [Double] = []
    /// The layout's radius ÷ the intrinsic radius; nil when the intrinsic radius is 0. Was `nodeRestingScales`.
    var restingScale: [Double?] = []
    /// The layout's radius for this sync (nil: the layout gave none). Was `nodeRadii`.
    var targetRadius: [Double?] = []
    /// The orb's base colour (its territory tint, else its neighbourhood colour) as sRGB + alpha, before any look.
    var baseFill: [SIMD4<Float>] = []
    var title: [String] = []
    var isMeta: [Bool] = []
    var isPrivate: [Bool] = []
    /// The orb's territory's order in the layout (tag-anchored Map), nil elsewhere.
    var territorySlot: [Int?] = []
    /// The region labels (set by `setTerritoryLabels`, apart from the sync).
    var labels: [MapRegion] = []
    /// The pannable disc (from the saved places and the labels; `computePanBounds`).
    var panBoundsCentre = SIMD2<Double>(0, 0)
    var panBoundsLimit: Double = MapPanBounds.emptyCorpusFloor
    /// The wells' mass reference, filled on first use after a sync (count, exponent, linear, mass).
    var meanRestingRadius: (count: Int, exponent: Double, linear: Double, mass: Double)?

    var count: Int { ids.count }
    var isEmpty: Bool { ids.isEmpty }

    /// Empty columns for `ids` (sorted here; duplicates dropped).
    init(ids unsorted: [String] = []) {
        ids = Array(Set(unsorted)).sorted()
        index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let n = ids.count
        home = Array(repeating: .zero, count: n)
        radius = Array(repeating: 0, count: n)
        restingScale = Array(repeating: nil, count: n)
        targetRadius = Array(repeating: nil, count: n)
        baseFill = Array(repeating: SIMD4(0, 0, 0, 1), count: n)
        title = Array(repeating: "", count: n)
        isMeta = Array(repeating: false, count: n)
        isPrivate = Array(repeating: false, count: n)
        territorySlot = Array(repeating: nil, count: n)
    }

    /// The pannable disc from the SAVED places — never live ones (orbs near the centre are magnified and pushed every
    /// frame, so bounds from live places would pulse as the camera moves). A circle, not a rect: no corner, so the
    /// resistance is the same in every direction. O(n).
    mutating func computePanBounds() {
        guard !home.isEmpty else {
            panBoundsCentre = .zero
            panBoundsLimit = MapPanBounds.emptyCorpusFloor
            return
        }
        var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        for p in home {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        var r: Double = 0
        for p in home { r = max(r, hypot(p.x - cx, p.y - cy)) }
        // Label anchors (the mean of each label's members). Today this cannot raise the radius — a mean lies inside its
        // members' hull — but it is free, states the intent, and stays right if labels ever gain an offset.
        for label in labels {
            var sx: Double = 0, sy: Double = 0, n: Double = 0
            for id in label.memberIDs {
                guard let i = index[id] else { continue }
                sx += home[i].x; sy += home[i].y; n += 1
            }
            guard n > 0 else { continue }
            r = max(r, hypot(sx / n - cx, sy / n - cy))
        }
        panBoundsCentre = SIMD2(cx, cy)
        panBoundsLimit = max(r * MapPanBounds.slack, MapPanBounds.emptyCorpusFloor)
    }

    // MARK: Views by id (the scene's old dictionaries; CGFloat / CGPoint as the scene uses them)

    struct Points {
        fileprivate let index: [String: Int]
        fileprivate let values: [SIMD2<Double>]
        subscript(id: String) -> CGPoint? {
            guard let i = index[id] else { return nil }
            let v = values[i]; return CGPoint(x: v.x, y: v.y)
        }
        var isEmpty: Bool { values.isEmpty }
        var all: [CGPoint] { values.map { CGPoint(x: $0.x, y: $0.y) } }
        var dictionary: [String: CGPoint] {
            Dictionary(uniqueKeysWithValues: index.map { ($0.key, CGPoint(x: values[$0.value].x, y: values[$0.value].y)) })
        }
    }
    struct Scalars {
        fileprivate let index: [String: Int]
        fileprivate let values: [Double]
        subscript(id: String) -> CGFloat? { index[id].map { CGFloat(values[$0]) } }
    }
    struct OptionalScalars {
        fileprivate let index: [String: Int]
        fileprivate let values: [Double?]
        subscript(id: String) -> CGFloat? { index[id].flatMap { values[$0] }.map { CGFloat($0) } }
        var dictionary: [String: CGFloat] {
            var d: [String: CGFloat] = [:]
            for (id, i) in index { if let v = values[i] { d[id] = CGFloat(v) } }
            return d
        }
    }
    var homes: Points { Points(index: index, values: home) }
    var radii: Scalars { Scalars(index: index, values: radius) }
    var restingScales: OptionalScalars { OptionalScalars(index: index, values: restingScale) }
    var targetRadii: OptionalScalars { OptionalScalars(index: index, values: targetRadius) }
}

/// The Map's state, one per Map view. Plain main-actor class, NOT observable (per-frame values on an observable model
/// would re-run SwiftUI bodies at 120 Hz); the SwiftUI bridge stays `CanvasState`.
@MainActor
final class MapModel {
    private(set) var library = MapLibrary()
    /// 2d · 1.3 — where the Map looks (the scene's camera node is written from it once a frame and never read back).
    var camera = MapCamera()
    /// 2d · 1.4 — every orb's per-frame state (same slots as `library`).
    private(set) var orbs = MapOrbFrame()
    /// 2d · 1.4 — the growing pass's camera-still skip (was the scene's `lastRamp*` / `lastOrbScaleCount`).
    private var growLastScale: CGFloat = -1
    private var growLastPos = CGPoint(x: -1e9, y: -1e9)
    private var growLastCount = -1

    /// A sync's new library (the scene builds it in `syncNodes`). The orbs' per-frame state follows the ids: an orb still
    /// on the Map keeps its values, a new one starts empty.
    func sync(_ lib: MapLibrary) {
        if lib.ids != library.ids { orbs = orbs.remapped(from: library, to: lib) }
        library = lib
    }

    /// The pannable disc from the library's saved places and labels (after a sync's places are captured).
    func computePanBounds() { library.computePanBounds() }
    /// The region labels changed apart from a sync.
    func setLabels(_ labels: [MapRegion]) { library.labels = labels }
    /// The orbs' base colours changed apart from a sync (a live territory re-tint).
    func setBaseFill(_ fill: [SIMD4<Float>]) {
        precondition(fill.count == library.count)
        library.baseFill = fill
    }
    /// The wells' mass reference, computed on first use after a sync.
    func cacheMeanRestingRadius(_ v: (count: Int, exponent: Double, linear: Double, mass: Double)?) {
        library.meanRestingRadius = v
    }
}

// MARK: - 2d · 1.3 — the camera

/// A camera glide (was an `SKAction` on the camera node: the pan-bounds spring, ⌘0 / ⌘± and the search focus), on
/// SpriteKit's own curves and timing, measured in 1.0 (`stage1-log.md`): `.easeOut` = u + u² − u³, `.easeInEaseOut` =
/// u²(3 − 2u). A glide starts on the first frame that advances it (elapsed 0 that frame: its start place and zoom are
/// read then, as `SKAction.move(to:)` reads them) and then moves with the frame time. Glides advance once a frame after
/// the frame's own camera writes (`MapModel.advanceCamera`, at the end of `update`: where SpriteKit ran the actions).
struct MapTween {
    enum Curve { case linear, easeOut, easeInEaseOut }
    let key: String
    var toCentre: SIMD2<Double>?
    var toScale: Double?
    let duration: Double
    let curve: Curve
    fileprivate var t0: Double?
    fileprivate var fromCentre = SIMD2<Double>(0, 0)
    fileprivate var fromScale: Double = 1

    init(key: String, toCentre: SIMD2<Double>? = nil, toScale: Double? = nil, duration: Double, curve: Curve) {
        self.key = key; self.toCentre = toCentre; self.toScale = toScale; self.duration = duration; self.curve = curve
    }

    static func ease(_ curve: Curve, _ u: Double) -> Double {
        switch curve {
        case .linear: return u
        case .easeOut: return u + u * u - u * u * u
        case .easeInEaseOut: return u * u * (3 - 2 * u)
        }
    }
}

/// The Mac's queued pointer movement since the last frame (Sweep 2b · 2.1), applied first thing in a frame.
struct MapPendingCamera {
    var pan = CGPoint.zero
    var zoom: CGFloat = 1
    var anchor = CGPoint.zero
    var zoomAfterPan = false
    var events = 0
}

/// Where the Map looks: the world point at the view's centre and the world points per view point (1 = 1:1; larger =
/// zoomed out), the view size, the coast, the running glides and the Mac's queued input.
/// ★ Stage 1 keeps SpriteKit's precision: an `SKNode` stores its place and scale in Float, and today's maths read them
/// back rounded. Every write rounds to Float the same way (`quantized`), so the numbers downstream are bit for bit the
/// ones the scene read from its camera node.
struct MapCamera {
    private(set) var centre = SIMD2<Double>(0, 0)
    private(set) var zoom: Double = 1
    var viewSize = SIMD2<Double>(393, 852)
    /// The coast, in view pt per 60 Hz frame (was `coastVelocity`).
    var coast = SIMD2<Double>(0, 0)
    /// The Mac's queued pointer movement (was `pendingCamera`), and the spring it owes after it.
    var pending = MapPendingCamera()
    var springDueAfterPending = false
    private(set) var tweens: [MapTween] = []

    @inline(__always) static func quantized(_ v: Double) -> Double { Double(Float(v)) }

    var position: CGPoint {
        get { CGPoint(x: centre.x, y: centre.y) }
        set { centre = SIMD2(Self.quantized(newValue.x), Self.quantized(newValue.y)) }
    }
    var scale: CGFloat {
        get { CGFloat(zoom) }
        set { zoom = Self.quantized(newValue) }
    }

    // MARK: glides
    var isTweening: Bool { !tweens.isEmpty }
    func hasTween(_ key: String) -> Bool { tweens.contains { $0.key == key } }
    /// Start a glide; one with the same key stops first (`SKNode.run(_:withKey:)`).
    mutating func run(_ t: MapTween) { removeTween(t.key); tweens.append(t) }
    mutating func removeTween(_ key: String) { tweens.removeAll { $0.key == key } }
    mutating func removeAllTweens() { tweens.removeAll() }

    /// One frame of every glide, in the order they started.
    mutating func advanceTweens(now: Double) {
        guard !tweens.isEmpty else { return }
        var done: [Int] = []
        for i in tweens.indices {
            if tweens[i].t0 == nil { tweens[i].t0 = now; tweens[i].fromCentre = centre; tweens[i].fromScale = zoom }
            let t = tweens[i]
            let u = t.duration > 0 ? min(max((now - t.t0!) / t.duration, 0), 1) : 1
            let e = MapTween.ease(t.curve, u)
            if let s = t.toScale { zoom = Self.quantized(u >= 1 ? s : t.fromScale + (s - t.fromScale) * e) }
            if let c = t.toCentre {
                let p = u >= 1 ? c : t.fromCentre + (c - t.fromCentre) * e
                centre = SIMD2(Self.quantized(p.x), Self.quantized(p.y))
            }
            if u >= 1 { done.append(i) }
        }
        for i in done.reversed() { tweens.remove(at: i) }
    }

    // MARK: projection (the scene is `.resizeFill` with a camera: view = (world − centre) / scale, y flipped, + size / 2)
    func worldToView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - centre.x) / zoom + viewSize.x / 2, y: viewSize.y / 2 - (p.y - centre.y) / zoom)
    }
    func viewToWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: centre.x + (p.x - viewSize.x / 2) * zoom, y: centre.y + (viewSize.y / 2 - p.y) * zoom)
    }
    /// World → the camera's own frame (pt from the view's centre, y up; where the hover ring lives).
    func worldToCamera(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - centre.x) / zoom, y: (p.y - centre.y) / zoom) }
    /// The camera's own frame → view pt.
    func cameraToView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + viewSize.x / 2, y: viewSize.y / 2 - p.y) }
}

extension MapCamera {
    /// The coast as the scene's maths use it (view pt per 60 Hz frame).
    var coastVelocity: CGPoint {
        get { CGPoint(x: coast.x, y: coast.y) }
        set { coast = SIMD2(newValue.x, newValue.y) }
    }
}

extension MapModel {
    /// Compress a desired camera place radially once it passes the pan disc — the standard iOS curve, so resistance grows
    /// with distance and asymptotes rather than stopping dead. Inside the disc it returns `desired` untouched.
    func rubberBanded(_ desired: CGPoint) -> CGPoint {
        let cx = CGFloat(library.panBoundsCentre.x), cy = CGFloat(library.panBoundsCentre.y)
        let limit = CGFloat(library.panBoundsLimit)
        let dx = desired.x - cx
        let dy = desired.y - cy
        let d = hypot(dx, dy)
        guard d > limit, d > 0.0001, limit > 0 else { return desired }
        let excess = d - limit
        let compressed = (1 - 1 / (excess * CGFloat(MapPanBounds.rubberBandCoefficient) / limit + 1)) * limit
        let scale = (limit + compressed) / d
        return CGPoint(x: cx + dx * scale, y: cy + dy * scale)
    }

    /// THE spring — one implementation, three entry points (pan release, coast crossing, corpus shrink): glide the camera
    /// to the nearest point ON the pan disc's edge (0.35 s, easeOut), and stop any coast so the two can't fight. No-op
    /// inside the disc.
    func springCameraInsideBounds() {
        let cx = CGFloat(library.panBoundsCentre.x), cy = CGFloat(library.panBoundsCentre.y)
        let limit = CGFloat(library.panBoundsLimit)
        let dx = camera.position.x - cx
        let dy = camera.position.y - cy
        let d = hypot(dx, dy)
        guard d > limit, d > 0.0001 else { return }
        camera.coast = .zero
        let target = CGPoint(x: cx + dx / d * limit, y: cy + dy / d * limit)
        camera.run(MapTween(key: MapPanBounds.springKey, toCentre: SIMD2(target.x, target.y), duration: 0.35, curve: .easeOut))
    }

    /// One frame of the camera's glides (end of the frame's own camera writes: where SpriteKit ran the camera's actions).
    func advanceCamera(now: Double) { camera.advanceTweens(now: now) }
}

// MARK: - 2d · 1.4 — growing (scale = resting × zoom ramp × annulus lift; on-screen size, title fade, focus matte)

/// The zoom lens (was `CorpusPhysicsScene.LensTuning`). Literals, zero UD → Debug == Release.
/// Global zoom → idle-scale ramp ∈ [minShrink, 1]; titles culled below `labelLOD` on-screen pt.
/// `cornerMin` baked 0.50 = permanent CIRCLE — the morph is DORMANT (its sdRoundBox + u_corner_radius machinery is
/// preserved inert in orbSpriteShader). `labelBoxFactor` 1.4 = circle-inscribed.
enum MapLensTuning {
    static let zoomIn: CGFloat = 0.55
    static let zoomOut: CGFloat = 2.45
    static let minShrink: CGFloat = 0.79
    static let labelLOD: CGFloat = 33
    static let cornerMin: CGFloat = 0.50   // permanent circle (morph retired to dormant)
    static let labelBoxFactor: CGFloat = 1.4
}

/// Viewport-centred continuous annulus — BAKED (T's device-final; was `CorpusPhysicsScene.AnnulusTuning`). `amplitude` =
/// centre bump; `onset`/`rampWidth` = the bloom envelope; `radius` = falloff band; the pairwise push-apart keeps
/// enlarged band orbs apart. Literals, zero UD.
enum MapAnnulusTuning {
    static let amplitude: CGFloat = 1.20
    static let onset: CGFloat = 3.00
    static let rampWidth: CGFloat = 1.50
    static let radius: CGFloat = 300
    static let breathingGap: CGFloat = 6.0     // T device-final 2026-09-17 (dialled floor; k=0 — the
                                              // ×radius term was dialled to nothing and removed),
                                              // see Ops/reference/tuner-state-accepted.md (was 8.923, was 30)
    static let relaxPasses: Int = 8
    static let relaxLerp: CGFloat = 0.22       // damped approach to the relaxed target
    static let hapticOn: Bool = true
    static let hapticIntensity: CGFloat = 0.60
    static let hapticCentrality: Bool = false
    static let hapticMinAudible: CGFloat = 0.10   // floor when a tick fires (never round to nothing)
    static let maxBand: Int = 56                  // PERF CAP: N most-central orbs relax (O(N²·passes))

    /// Full-bloom camera scale (more zoomed in than onset), derived from the ramp.
    static var fullZoom: CGFloat { onset - rampWidth }

    /// Bloom-in envelope 0→1 as the camera zooms IN across [onset … fullZoom].
    /// One envelope drives BOTH amplify + relaxation. 0 at onset, 1 at fullZoom.
    static func envelope(_ cameraScale: CGFloat) -> CGFloat {
        let on = onset, full = fullZoom
        if cameraScale >= on { return 0 }
        if cameraScale <= full { return 1 }
        let t = (on - cameraScale) / max(on - full, 0.0001)
        return t * t * (3 - 2 * t)   // smoothstep
    }
}

/// The growing maths, pure functions of the camera (were scene methods).
enum MapLens {
    /// Global zoom → idle-scale multiplier ∈ [minShrink, 1.0]. The camera scale is 1.0 at rest and LARGER when zoomed
    /// OUT. Zoomed in (≤ zoomIn) → 1.0; zoomed out (≥ zoomOut) → minShrink; smoothstep between.
    static func zoomRampScale(_ cameraScale: CGFloat) -> CGFloat {
        let zin = MapLensTuning.zoomIn, zout = MapLensTuning.zoomOut
        if cameraScale <= zin { return 1.0 }
        if cameraScale >= zout { return MapLensTuning.minShrink }
        let t = (cameraScale - zin) / max(zout - zin, 0.0001)
        let smooth = t * t * (3 - 2 * t)                      // smoothstep 0→1
        return 1.0 + (MapLensTuning.minShrink - 1.0) * smooth    // lerp 1.0 → minShrink
    }
    /// Clamped smoothstep.
    static func smoothstepClamp(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - e0) / max(e1 - e0, 0.0001), 0), 1)
        return t * t * (3 - 2 * t)
    }
    /// Normalised centrality: 1 dead-centre → 0 at/beyond the falloff radius. `dist` is world; ÷ cameraScale makes the
    /// band a constant SCREEN size.
    static func annulusFalloff(_ dist: CGFloat, cameraScale: CGFloat) -> CGFloat {
        let screenDist = dist / max(cameraScale, 0.0001)
        let t = min(screenDist / max(MapAnnulusTuning.radius, 1), 1)   // 0 center → 1 edge
        return 1 - (t * t * (3 - 2 * t))                            // 1 center → 0 edge
    }
    /// Gentle centre-magnify: `1 + amplitude·falloff·envelope`.
    static func annulusAmplify(_ dist: CGFloat, cameraScale: CGFloat, envelope: CGFloat) -> CGFloat {
        1 + MapAnnulusTuning.amplitude * annulusFalloff(dist, cameraScale: cameraScale) * envelope
    }
}

/// Every orb's per-frame state, struct of arrays, same slots as `MapLibrary`.
struct MapOrbFrame {
    /// The grown scale (resting × zoom ramp × annulus), as the growing pass computed it (the sprite stores it as Float).
    var scale: [Double] = []
    /// On-screen diameter (pt) and title LOD fade, nil until the orb's first growing pass. ONE derivation: the wells
    /// and the hover read these, never recompute them.
    var onScreenDiameter: [Double?] = []
    var titleFade: [Double?] = []
    /// The focus matte (`a_defocus`): the screen-Y band × the reading weight.
    var defocus: [Float] = []
    /// How many orbs have been measured (non-nil `onScreenDiameter`).
    private(set) var measuredCount = 0

    init(count n: Int = 0) {
        scale = Array(repeating: 1, count: n)
        onScreenDiameter = Array(repeating: nil, count: n)
        titleFade = Array(repeating: nil, count: n)
        defocus = Array(repeating: 0, count: n)
    }

    /// The state for a new library: an orb on both keeps its values; a new orb starts as a new sprite does (scale 1,
    /// unmeasured).
    func remapped(from old: MapLibrary, to new: MapLibrary) -> MapOrbFrame {
        var f = MapOrbFrame(count: new.count)
        for (i, id) in new.ids.enumerated() {
            guard let j = old.index[id], j < scale.count else { continue }
            f.scale[i] = scale[j]
            f.onScreenDiameter[i] = onScreenDiameter[j]
            f.titleFade[i] = titleFade[j]
            f.defocus[i] = defocus[j]
        }
        f.measuredCount = f.onScreenDiameter.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
        return f
    }

    fileprivate mutating func measure(_ i: Int, onScreen: Double, fade: Double) {
        if onScreenDiameter[i] == nil { measuredCount += 1 }
        onScreenDiameter[i] = onScreen
        titleFade[i] = fade
    }
}

/// What a growing pass that ran gives the renderer beyond the per-orb columns.
struct MapGrowPass {
    var readingWeight: Float
    /// The reading driver: the mean on-screen title fade, over `onScreenCount` orbs (last frame's fades).
    var averageTitleFade: Float
    var onScreenCount: Int
    /// The on-screen radii (pt) that fed it (the `-MapCompLogDriver` readout's median).
    var onScreenRadii: [Float]
}

extension MapModel {
    /// The next growing pass runs in full (a title rebuild, the proof harness taking the clock).
    func invalidateGrowing(all: Bool = false) {
        growLastScale = -1
        if all { growLastPos = CGPoint(x: -1e9, y: -1e9); growLastCount = -1 }
    }

    /// PER-FRAME orb scale + title LOD + focus matte. `scale = restingScale × zoomRamp × annulusAmplify(home distance to
    /// the view's centre)`, magnifying orbs near the SCREEN CENTRE as the zoom BLOOM envelope (0→1 across onset…fullZoom)
    /// opens. NEVER moves an orb. Returns nil (and changes nothing) when the camera is still, no card is open, the orb
    /// set is unchanged and nothing forces a pass (`force`: the title tiles want one): every value here is a pure
    /// function of the camera and the HOME places, so it is the same frame to frame at rest.
    /// `viewSize` = the scene's size (pt); `cardID` / `cardProgress` = the open card (its annulus fades as it inflates).
    func growOrbs(viewSize: CGSize, cardID: String?, cardProgress: CGFloat, force: Bool) -> MapGrowPass? {
        let lib = library
        let cameraScale = camera.scale
        let ramp = MapLens.zoomRampScale(cameraScale)
        let envelope = MapAnnulusTuning.envelope(cameraScale)
        let annulusOn = envelope > 0.001
        let camPos = camera.position
        let camStill = abs(cameraScale - growLastScale) < 0.0005
            && abs(camPos.x - growLastPos.x) < 0.01 && abs(camPos.y - growLastPos.y) < 0.01
        if camStill && cardID == nil && lib.count == growLastCount && !force { return nil }
        growLastScale = cameraScale
        growLastPos = camPos
        growLastCount = lib.count
        let lod = MapLensTuning.labelLOD
        let fadeHi = lod * 1.5
        let cardIndex = cardID.flatMap { lib.index[$0] }

        // Brief AU — READING-MODE focus weight (library-size-independent). Driver = the average ON-SCREEN title fade
        // (last frame's; a 1-frame lag is imperceptible). onset/ramp remap it. Fixed order (a Float sum).
        let halfW = viewSize.width / 2, halfH = viewSize.height / 2
        var lodSum: Float = 0, onCount = 0
        var radii: [Float] = []; radii.reserveCapacity(lib.count)
        for i in 0..<lib.count {
            let home = lib.home[i]
            let sx = (CGFloat(home.x) - camPos.x) / max(cameraScale, 0.0001)
            let sy = (CGFloat(home.y) - camPos.y) / max(cameraScale, 0.0001)
            guard abs(sx) <= halfW, abs(sy) <= halfH else { continue }   // on-screen only
            lodSum += Float(CGFloat(orbs.titleFade[i] ?? 0)); onCount += 1
            if let dia = orbs.onScreenDiameter[i] { radii.append(Float(CGFloat(dia)) / 2) }
        }
        let avgLOD = onCount > 0 ? lodSum / Float(onCount) : 0
        let readingWeight = MapCompTuning.focusWeight(driver: avgLOD,
                                                      onset: MapCompTuning.defFocusOnset,
                                                      ramp: MapCompTuning.defFocusRamp)

        for i in 0..<lib.count {
            let home = CGPoint(x: lib.home[i].x, y: lib.home[i].y)
            let resting = lib.restingScale[i].map { CGFloat($0) } ?? 1.0
            var scale = resting * ramp
            if annulusOn {
                // Amplify off the orb's HOME distance (not its pushed place) so scale and the push-apart don't feed back.
                let dx = home.x - camPos.x
                let dy = home.y - camPos.y
                // Double-bump damp: as the committing orb's card inflates, fade its annulus contribution so it doesn't
                // amplify THEN morph (two bumps).
                var env = envelope
                if i == cardIndex { env *= 1 - MapLens.smoothstepClamp(0.3, 0.6, cardProgress) }
                scale *= MapLens.annulusAmplify(hypot(dx, dy), cameraScale: cameraScale, envelope: env)
            }
            orbs.scale[i] = Double(scale)
            // Brief AS/AU — the tilt-shift matte D from the orb's SCREEN Y (0 top … 1 bottom), × the reading weight
            // (0 at the overview → full once titles are readable). iPhone only (`MapCompTuning.defocus` is 0 on the Mac).
            let sy = (home.y - camPos.y) / max(cameraScale, 0.0001)
            let yn = Float(min(max(0.5 - sy / viewSize.height, 0), 1))
            orbs.defocus[i] = MapCompTuning.defocus(yn) * readingWeight
            // On-screen diameter (pt) = worldDiameter · scale / cameraScale; the title fade from it (every orb, titled
            // or not: the wells read it).
            let intrinsic = CGFloat(lib.radius[i])
            let worldToScreen = scale / max(cameraScale, 0.0001)
            let onScreen = (intrinsic * 2) * worldToScreen
            let lodFade = MapLens.smoothstepClamp(lod, fadeHi, onScreen)
            orbs.measure(i, onScreen: Double(onScreen), fade: Double(lodFade))
        }
        return MapGrowPass(readingWeight: readingWeight, averageTitleFade: avgLOD, onScreenCount: onCount,
                           onScreenRadii: radii)
    }
}

/// A per-orb column of `MapOrbFrame` seen by id (the scene's old `[String: CGFloat]` caches): nil = not measured yet.
struct MapOrbColumn {
    let library: MapLibrary
    let column: [Double?]
    /// The measured orbs (non-nil values).
    let count: Int
    init(library: MapLibrary, values: [Double?], count: Int) { self.library = library; column = values; self.count = count }
    subscript(id: String) -> CGFloat? { library.index[id].flatMap { column[$0] }.map { CGFloat($0) } }
    /// The measured values (any order).
    var values: [CGFloat] { column.compactMap { $0.map { CGFloat($0) } } }
}
