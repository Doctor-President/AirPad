//
//  MapModel.swift — sweep 2d, stage 1: the Map's state as plain numbers, apart from SpriteKit.
//
//  Today's Map (`CorpusPhysicsScene`) keeps its truth on SpriteKit's own objects. Stage 1 moves it here, one owner per
//  step (design: Ops `design-refs/sweep-2d/stage1-mapmodel-design.md`), so that a second renderer can draw from the same
//  numbers. Step 1.2 = the library (what a sync gives the Map); the scene's per-library dictionaries are views of it.
//  Step 1.3 = the camera (place, zoom, coast, glides, the Mac's queued input, the projection).
//  Step 1.4 = growing (scale, on-screen size, title fade, focus matte). Step 1.5 = the push-apart and the orbs' glides.
//  Step 1.6 = the card (morph, commit glide, Mac recentre, fade, the 8 published values; `publish(to:)`).
//  Step 1.7 = the region pills (live centroids, declutter, fades); published at the end of the frame (`Config`).
//  Step 1.8 = the hit-test, the hover ring + tag, the newcomer halo's birth.
//  Nothing here imports SpriteKit or UIKit.
//

import CoreGraphics
import Foundation   // 2d · 1.10 — ProcessInfo (the DEBUG `-MapPinCardedOrb` flag)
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
    /// 2d · 2.2 — what the orb's title draws (the title, or an untitled entry's display text), so a renderer builds its
    /// titles from the library alone (`attach`).
    var displayTitle: [String] = []
    var isMeta: [Bool] = []
    var isPrivate: [Bool] = []
    /// The orb's territory's order in the layout (tag-anchored Map), nil elsewhere.
    var territorySlot: [Int?] = []
    /// 2d · 1.6 — the orb's shade as `#RRGGBB` (`bubbleColor`, the card's wash), set with `baseFill`. nil: none.
    var shadeHex: [String?] = []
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
        displayTitle = Array(repeating: "", count: n)
        isMeta = Array(repeating: false, count: n)
        isPrivate = Array(repeating: false, count: n)
        territorySlot = Array(repeating: nil, count: n)
        shadeHex = Array(repeating: nil, count: n)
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
    /// Hero theme fix · 2 — who decides the card's picture (`MapController.cardPicture`), and for which card and size it was
    /// last decided (`publish(to:)`).
    var cardPictureDecider: ((_ id: String, _ finalDiameter: CGFloat) -> MapFocalPicture?)?
    var cardPictureFor: (id: String, width: CGFloat)?
    /// What differs between today's Map and the new one (design §2a).
    struct Config {
        /// 2d · 1.7 — the region pills follow the frame's FINAL camera and places (published at the end of the frame,
        /// after the glides). On for the Mac (E fix-up G3) and the new Map; off for today's iPhone Map, which publishes
        /// them mid-frame (a glide frame behind: up to 32 pt in a ⌘0 / ⌘± glide, 0.15 pt in a relayout, measured 1.7).
        var publishLabelsAtEnd: Bool
        /// 2d · 1.10 — pin the carded orb (design §2f): in the push-apart the orb whose card is up does not move (inverse
        /// mass 0: its neighbour takes the whole push), eases to its home, and still pushes the others; on a hop the old
        /// one unpins and eases back into the push at the usual 0.22 per frame. So the card sits where the camera glided
        /// (the orb's home), not on a pushed place (P14: docked, the card sat up to 29 pt off). On for the new Map; OFF
        /// for today's Map (no default flipped without T). `-MapPinCardedOrb` (DEBUG) turns it on for testing.
        var pinCardedOrb: Bool
        /// 2d · 2.5 — the region pills go to `CanvasState.territoryLabels` (today's SwiftUI pill layer). Off for the new
        /// Map, which draws them in its own Metal pass from `labels.drawn` (CanvasView then mounts no SwiftUI pill
        /// layer). One flag back: if the Metal pill reads wrong, New can show the SwiftUI layer again.
        var publishPills: Bool = true
        // 2d · stage 2 fix-ups (builder K) — three bugs the day window found, all older than stage 1 (51211ea7 has them):
        // fixed for the new Map first; 2d · stage 4 · 4.d (amend d, T ruled "Yes"): on for today's Map too, by default.
        // DEBUG `-MapTodayOldBugs` turns them off on Today again (the self-tests' "before" control).
        /// The growing pass runs once more after the card lets go of its orb. Without it the orb keeps the scale it had
        /// under the card (its annulus damped to none) until the camera next moves: about half size after Esc.
        var regrowAfterCard: Bool = false
        /// No hover tag while a card is presented: the tag layer draws above the card (over its text).
        var hoverTagYieldsToCard: Bool = false
        /// A camera move under a resting pointer decides the hover again (else it stays on an orb that panned away).
        var hoverFollowsCamera: Bool = false
        /// 2d · stage 3 · 3.8a — CanvasView mounts the SwiftUI cluster-label layer (its per-frame `TimelineView`). Only
        /// today's scene writes `CanvasState.clusterCentroidScreenPositions`, so the new Map mounts none (on New it
        /// re-rendered an empty layer every awake frame: 0.26 ms/frame on main at 1439, investigator H).
        var swiftUIClusterLabels: Bool = true
        /// 2d · stage 4 · 4.2 — Cards' selection model on the Map (Mac): ⌘-click, ⇧-click (the box between the anchor and
        /// the orb), ⌘A, a plain click on empty space clears in the mode (MapSelect.swift). New only; today's Map keeps
        /// today's selection (Select button, click toggles, Esc) until T says. Turning it on for Today is this one line.
        var cardsSelection: Bool = false
        static var today: Config {
            #if targetEnvironment(macCatalyst)
            var c = Config(publishLabelsAtEnd: true, pinCardedOrb: false)
            #else
            var c = Config(publishLabelsAtEnd: false, pinCardedOrb: false)
            #endif
            // 2d · stage 4 · 4.d (amend d) — the three old-bug fixes, on today's Map too.
            c.regrowAfterCard = true
            c.hoverTagYieldsToCard = true
            c.hoverFollowsCamera = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-MapPinCardedOrb") { c.pinCardedOrb = true }   // testing only
            if ProcessInfo.processInfo.arguments.contains("-MapTodayOldBugs") {   // testing only: Today as at 7e4097ab
                c.regrowAfterCard = false; c.hoverTagYieldsToCard = false; c.hoverFollowsCamera = false
            }
            #endif
            return c
        }
        /// The new Map (stage 2 on): pills at the end of the frame, the carded orb pinned.
        static var newMap: Config {
            Config(publishLabelsAtEnd: true, pinCardedOrb: true, publishPills: false, regrowAfterCard: true,
                   hoverTagYieldsToCard: true, hoverFollowsCamera: true, swiftUIClusterLabels: false, cardsSelection: true)
        }
    }
    var config = Config.today
    private(set) var library = MapLibrary()
    /// 2d · 1.3 — where the Map looks (the scene's camera node is written from it once a frame and never read back).
    var camera = MapCamera()
    /// 2d · 1.4 — every orb's per-frame state (same slots as `library`).
    private(set) var orbs = MapOrbFrame()
    /// 2d · 1.4 — the growing pass's camera-still skip (was the scene's `lastRamp*` / `lastOrbScaleCount`).
    private var growLastScale: CGFloat = -1
    private var growLastPos = CGPoint(x: -1e9, y: -1e9)
    private var growLastCount = -1
    /// The last growing pass ran with a card presented (`Config.regrowAfterCard`: one more pass once it lets go).
    private var growLastHadCard = false
    /// 2d · 1.5 — the orbs' running glides (were SKActions on the sprites), in the order they started.
    private(set) var orbTweens: [MapOrbTween] = []
    /// 2d · 1.5 — the push-apart's camera-still skip (was the scene's `lastBand*`).
    private var relaxLastScale: CGFloat = -1
    private var relaxLastPos = CGPoint(x: -1e9, y: -1e9)
    /// 2d · 1.5 — the graze haptic's history (was the scene's `annulusNearestID` / `lastAnnulusHapticTime`): the orb
    /// nearest the view's centre last frame and when the last tick fired (frame clock).
    private(set) var hapticNearestID: String?
    private var lastHapticTime: Double = 0
    static let hapticThrottle: Double = 0.05
    /// 2d · 1.6 — the card (its morph, glide, fade and published values).
    private(set) var card = MapCard()
    /// 2d · 1.7 — the region pills' declutter, fades and published set.
    private(set) var labels = MapLabels()
    /// 2d · 1.8 — the hovered orb, its ring and its tag.
    private(set) var hover = MapHover()
    /// 2d · 2.2 — the landing ripples playing (their 0.55 s; the renderer draws them).
    fileprivate(set) var ripples: [MapRippleTimer] = []

    /// A sync's new library (the scene builds it in `syncNodes`). The orbs' per-frame state follows the ids: an orb still
    /// on the Map keeps its values, a new one starts empty.
    func sync(_ lib: MapLibrary) {
        if lib.ids != library.ids {
            orbs = orbs.remapped(from: library, to: lib)
            orbTweens.removeAll { lib.index[$0.id] == nil }   // a removed orb's glides stop with its sprite
        }
        library = lib
    }

    /// The pannable disc from the library's saved places and labels (after a sync's places are captured).
    func computePanBounds() { library.computePanBounds() }
    /// The region labels changed apart from a sync.
    func setLabels(_ labels: [MapRegion]) { library.labels = labels }
    /// The orbs' base colours changed apart from a sync (a live territory re-tint).
    func setBaseFill(_ fill: [SIMD4<Float>], shadeHex: [String?]) {
        precondition(fill.count == library.count && shadeHex.count == library.count)
        library.baseFill = fill
        library.shadeHex = shadeHex
    }
    /// The wells' mass reference, computed on first use after a sync.
    func cacheMeanRestingRadius(_ v: (count: Int, exponent: Double, linear: Double, mass: Double)?) {
        library.meanRestingRadius = v
    }
}

/// 2d · 2.2 — one landing ripple's clock. 2d · stage 4 · 4.1 — and its place: the centre (world) and the orb's radius
/// (the ring grows to radius + 50 over the 0.55 s), so the new Map draws it from the model (today's scene draws its own
/// SKAction from the sync's diff and ignores these).
struct MapRippleTimer {
    var t0: Double?
    var ended = false
    var centre: CGPoint = .zero
    var radius: CGFloat = 0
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
    /// The running glides start `seconds` later (a frame gap the glides skip: `MapModel.skipGlides`).
    mutating func shiftTweens(by seconds: Double) {
        for i in tweens.indices where tweens[i].t0 != nil { tweens[i].t0! += seconds }
    }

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
    /// 2d · 1.5 — the pushed place (scene coords), drawn here: the push-apart's own state (it eases from it), and where
    /// the place glides start. ★ Held exactly as the sprite holds it (`stored`): an SKNode stores its place in Float, and
    /// the static physics body rounds it once more at the end of every frame (`settleBodies`, `bodyRounded`), so the
    /// push-apart steps from the same numbers it read off the sprite before.
    fileprivate(set) var place: [SIMD2<Double>] = []
    /// 2d · 1.5 — the radius the orb's sprite and body were last sized for (was `userData["radius"]`, read back to see
    /// whether a relayout changed it).
    var layoutRadius: [Double] = []
    /// 2d · 1.6 — the card's fade (was `sprite.alpha`, written by the card and never stored elsewhere): 1 except on the
    /// orb inflating into its card.
    var alpha: [Double] = []
    /// 2d · 1.8 — a newcomer halo's birth (frame clock; was `userData["haloCreatedAt"]`), nil = no halo.
    var haloBorn: [Double?] = []
    /// Places / scales / alphas changed since the reader last drew them.
    fileprivate var placeDirty: [Int] = []
    fileprivate var scaleDirty: [Int] = []
    fileprivate var alphaDirty: [Int] = []

    init(count n: Int = 0) {
        scale = Array(repeating: 1, count: n)
        onScreenDiameter = Array(repeating: nil, count: n)
        titleFade = Array(repeating: nil, count: n)
        defocus = Array(repeating: 0, count: n)
        place = Array(repeating: .zero, count: n)
        layoutRadius = Array(repeating: 0, count: n)
        alpha = Array(repeating: 1, count: n)
        haloBorn = Array(repeating: nil, count: n)
    }

    /// SKNode's storage: Float.
    @inline(__always) static func stored(_ v: Double) -> Double { Double(Float(v)) }
    /// One frame of a static physics body (measured, `stage1-log.md` 1.5): SpriteKit carries the node's place into the
    /// body in metres (Float, ÷ 150) and back (× 150) at the end of every frame. Applied every frame, it walks a value by
    /// an ulp or two and then holds.
    @inline(__always) static func bodyRounded(_ v: Double) -> Double {
        let f = Float(v)
        return Double(f * Float(1.0 / 150.0) * Float(150))
    }

    func placePoint(_ i: Int) -> CGPoint { CGPoint(x: place[i].x, y: place[i].y) }
    fileprivate mutating func setPlace(_ i: Int, _ x: Double, _ y: Double) {
        place[i] = SIMD2(Self.stored(x), Self.stored(y))
        placeDirty.append(i)
    }
    fileprivate mutating func setScale(_ i: Int, _ v: Double) {
        scale[i] = v
        scaleDirty.append(i)
    }
    fileprivate mutating func setAlpha(_ i: Int, _ v: Double) {
        alpha[i] = v
        alphaDirty.append(i)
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
            f.place[i] = place[j]
            f.layoutRadius[i] = layoutRadius[j]
            f.alpha[i] = alpha[j]
            f.haloBorn[i] = haloBorn[j]
        }
        // A new orb: at its saved place until its sprite is placed (`MapModel.placeOrb`), sized for its intrinsic radius.
        for (i, id) in new.ids.enumerated() where old.index[id].map({ $0 >= scale.count }) ?? true {
            f.place[i] = SIMD2(Self.stored(new.home[i].x), Self.stored(new.home[i].y))
            f.layoutRadius[i] = new.radius[i]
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
        if camStill && cardID == nil && lib.count == growLastCount && !force
            && !(config.regrowAfterCard && growLastHadCard) { return nil }
        growLastHadCard = cardID != nil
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

// MARK: - 2d · 1.5 — push-apart and the orbs' glides

/// An orb's glide (was an SKAction on its sprite): the relayout's 1.5 s easeOut move and scale, the drop-in (0.45 s
/// easeOut), the rearrange (0.55 s easeInEaseOut), the drill spawn (0.35 s easeOut after a stagger). On SpriteKit's
/// curves and timing (`MapTween`): it reads its start place / scale on the first frame that advances it (elapsed 0),
/// then moves with the frame time; it overrides the push-apart's ease while it runs (the actions ran after `update`).
struct MapOrbTween {
    enum Target { case place(SIMD2<Double>), scale(Double) }
    let id: String
    /// Like `SKNode.run(_:withKey:)`: a new glide with the same key on the same orb replaces the old one. nil = unkeyed.
    let key: String?
    let target: Target
    let duration: Double
    let curve: MapTween.Curve
    /// A wait before it starts (an `SKAction.sequence([wait, move])`).
    let delay: Double
    fileprivate var t0: Double?
    fileprivate var started = false
    fileprivate var fromPlace = SIMD2<Double>(0, 0)
    fileprivate var fromScale: Double = 1

    init(id: String, key: String?, target: Target, duration: Double, curve: MapTween.Curve, delay: Double = 0) {
        self.id = id; self.key = key; self.target = target; self.duration = duration; self.curve = curve; self.delay = delay
    }
}

/// A haptic the host fires (the model never touches UIKit).
struct MapHapticEvent {
    enum Kind { case graze, dropIn }
    let kind: Kind
    let id: String
    let intensity: CGFloat
}

/// What one push-apart frame gives the host.
struct MapRelaxResult {
    /// An orb moved perceptibly (> 0.5 pt): keeps the Map awake (was `animatingThisFrame`).
    var moved = false
    /// The graze tick, when the orb nearest the centre changed (throttled).
    var haptic: MapHapticEvent?
}

extension MapModel {
    // MARK: places

    /// Put an orb somewhere directly (a new sprite's first place, the proof harness's reset).
    func placeOrb(_ id: String, at p: CGPoint) {
        guard let i = library.index[id] else { return }
        orbs.setPlace(i, p.x, p.y)
    }
    func orbPlace(_ id: String) -> CGPoint? { library.index[id].map { orbs.placePoint($0) } }
    /// 2d · 1.9 — the orb's scale as drawn (`stored`: the Float the sprite holds; what `sprite.xScale` read back).
    func orbDrawnScale(_ id: String) -> CGFloat? { library.index[id].map { CGFloat(MapOrbFrame.stored(orbs.scale[$0])) } }
    /// 2d · 1.9 — the orb's card fade (what `sprite.alpha` read back).
    func orbAlpha(_ id: String) -> CGFloat? { library.index[id].map { CGFloat(orbs.alpha[$0]) } }
    /// Every orb back on its saved place, no glide (the proof harness taking the clock).
    func resetOrbsHome() {
        for i in 0..<library.count { orbs.setPlace(i, library.home[i].x, library.home[i].y) }
    }
    /// The radius the orb's sprite was last sized for (the selection / focus rings; 2d · 1.8).
    func layoutRadius(_ id: String) -> CGFloat? { library.index[id].map { CGFloat(orbs.layoutRadius[$0]) } }
    func setLayoutRadius(_ id: String, _ r: Double) {
        guard let i = library.index[id] else { return }
        orbs.layoutRadius[i] = r
    }
    /// The places, scales and alphas changed since the last call (slots), for the reader.
    func takeDirty() -> (places: [Int], scales: [Int], alphas: [Int]) {
        defer {
            orbs.placeDirty.removeAll(keepingCapacity: true); orbs.scaleDirty.removeAll(keepingCapacity: true)
            orbs.alphaDirty.removeAll(keepingCapacity: true)
        }
        return (orbs.placeDirty, orbs.scaleDirty, orbs.alphaDirty)
    }
    /// End of a frame: every orb's static body rounds its place (what SpriteKit's physics pass does to each sprite after
    /// the actions). Call after the frame's last place write and after the reader drew it.
    func settleBodies() {
        for i in orbs.place.indices {
            let p = orbs.place[i]
            orbs.place[i] = SIMD2(MapOrbFrame.bodyRounded(p.x), MapOrbFrame.bodyRounded(p.y))
        }
    }

    // MARK: glides

    var orbsTweening: Bool { !orbTweens.isEmpty }
    func orbIsTweening(_ id: String) -> Bool { orbTweens.contains { $0.id == id } }
    func runOrbTween(_ t: MapOrbTween) {
        guard library.index[t.id] != nil else { return }
        if let key = t.key { orbTweens.removeAll { $0.id == t.id && $0.key == key } }
        orbTweens.append(t)
    }
    /// The drop-in: the orb falls 60 pt onto its place (0.45 s easeOut). Returns the impact the host fires.
    func dropIn(_ id: String, to p: CGPoint) -> MapHapticEvent {
        runOrbTween(MapOrbTween(id: id, key: nil, target: .place(SIMD2(p.x, p.y)), duration: 0.45, curve: .easeOut))
        return MapHapticEvent(kind: .dropIn, id: id, intensity: 1)
    }

    /// 2d · stage 1 review fix — SpriteKit's actions did not advance across a frame gap longer than about this: a paused
    /// view (the Map switched away, the Mac's off-window pause), the app in the background. Measured (`-MapPauseSelfTest
    /// -MapPauseProbeSpriteKit`, iPhone Simulator and Mac): a 2 s linear action interrupted 0.5 s in ran on to the
    /// interruption's end in full for view pauses of 0.3–0.8 s, but for pauses of 1–5 s it resumed where it was (it
    /// skipped 0–0.8 s of its time, never the whole pause), and after 3 s in the background it resumed where it was.
    /// The model's glides read absolute time (`u = (now − t0) / duration`), so without this they jumped to their end.
    static let glideGapLimit: Double = 1.0
    /// A frame gap longer than `glideGapLimit`: every running glide (the camera's and the orbs') starts `gap` later, so
    /// this frame advances none of them and they carry on from where they were. Per-frame maths unchanged.
    func skipGlides(by gap: Double) {
        camera.shiftTweens(by: gap)
        for k in orbTweens.indices where orbTweens[k].t0 != nil { orbTweens[k].t0! += gap }
        // 2d · stage 2 fix-ups (review note 4) — the landing ripple's clock too (SpriteKit's ripple action resumes where
        // it was; without this the model's ended on the first frame and the Map could rest with the ripple half-played).
        for k in ripples.indices where ripples[k].t0 != nil { ripples[k].t0! += gap }
    }

    /// One frame of every orb glide, in the order they started (end of `update`: where SpriteKit ran the actions).
    func advanceOrbTweens(now: Double) {
        guard !orbTweens.isEmpty else { return }
        var done: [Int] = []
        for k in orbTweens.indices {
            guard let i = library.index[orbTweens[k].id] else { done.append(k); continue }
            if orbTweens[k].t0 == nil { orbTweens[k].t0 = now }
            let t = orbTweens[k]
            let elapsed = now - t.t0! - t.delay
            guard elapsed >= 0 else { continue }   // still waiting
            if !t.started {
                orbTweens[k].started = true
                orbTweens[k].fromPlace = orbs.place[i]
                orbTweens[k].fromScale = MapOrbFrame.stored(orbs.scale[i])
            }
            let tw = orbTweens[k]
            let u = tw.duration > 0 ? min(max(elapsed / tw.duration, 0), 1) : 1
            let e = MapTween.ease(tw.curve, u)
            switch tw.target {
            case .place(let to):
                let p = u >= 1 ? to : tw.fromPlace + (to - tw.fromPlace) * e
                orbs.setPlace(i, p.x, p.y)
            case .scale(let to):
                orbs.setScale(i, u >= 1 ? to : tw.fromScale + (to - tw.fromScale) * e)
            }
            if u >= 1 { done.append(k) }
        }
        for k in done.reversed() { orbTweens.remove(at: k) }
    }

    // MARK: push-apart

    /// The push-apart and the graze haptic's history start over (the proof harness taking the clock).
    func resetRelax() {
        relaxLastScale = -1; relaxLastPos = CGPoint(x: -1e9, y: -1e9)
        hapticNearestID = nil; lastHapticTime = 0
    }

    /// TRANSIENT push-apart for the magnified band. Enlarged orbs (restingScale × zoomRamp × annulusAmplify) shove each
    /// other apart to keep the breathing gap, as a per-frame OFFSET from their saved place — the layout is never mutated.
    /// The PBD is recomputed FROM the saved places each frame (a pure function of the camera, no feedback); each orb's
    /// place then damped-lerps toward it (anti-jitter). An orb leaving the band eases home. Envelope 0 (above onset) →
    /// everything eases home.
    /// Skipped while the camera is still, nothing moved last frame (`movedLastFrame`, the host's latch) and no card is
    /// open. `now` = the frame clock, read only when the haptic's nearest orb changes.
    func relaxOrbs(cardOpen: Bool, movedLastFrame: Bool, now: () -> Double) -> MapRelaxResult {
        var result = MapRelaxResult()
        let lib = library
        let cameraScale = camera.scale
        let camPos = camera.position
        // Brief AT — skip the all-orbs band scan when the camera is STATIC and the band already settled last frame.
        let camStill = abs(cameraScale - relaxLastScale) < 0.0005
            && abs(camPos.x - relaxLastPos.x) < 0.01 && abs(camPos.y - relaxLastPos.y) < 0.01
        if camStill && !movedLastFrame && !cardOpen { return result }
        relaxLastScale = cameraScale; relaxLastPos = camPos
        let envelope = MapAnnulusTuning.envelope(cameraScale)
        let lerp = MapAnnulusTuning.relaxLerp
        // Damped move toward `target`; skips sub-pixel noise. Brief AY — only a PERCEPTIBLE move (> 0.5 pt) keeps the
        // Map awake; the ease still runs down to the 0.05 pt dead-zone.
        func ease(_ i: Int, _ target: CGPoint) {
            let p = orbs.placePoint(i)
            let dx = target.x - p.x, dy = target.y - p.y
            if abs(dx) < 0.05 && abs(dy) < 0.05 { return }
            orbs.setPlace(i, p.x + dx * lerp, p.y + dy * lerp)
            if abs(dx) > 0.5 || abs(dy) > 0.5 { result.moved = true }
        }
        func home(_ i: Int) -> CGPoint { CGPoint(x: lib.home[i].x, y: lib.home[i].y) }

        guard envelope > 0.001 else {
            // Envelope closed → every displaced orb eases home; the haptic forgets its orb.
            for i in 0..<lib.count { ease(i, home(i)) }
            hapticNearestID = nil
            return result
        }

        let ramp = MapLens.zoomRampScale(cameraScale)
        // 2d · 1.10 — the carded orb (the card being presented, as of last frame's card step), pinned when the config says.
        let pinned: Int? = config.pinCardedOrb ? card.activeID.flatMap { lib.index[$0] } : nil
        // Band = orbs meaningfully amplified (by their HOME distance to the centre), CAPPED to the `maxBand` nearest the
        // centre so the per-frame PBD stays O(maxBand²·passes) at any library size. The nearest orb drives the haptic.
        var band: [(i: Int, dist: CGFloat, r: CGFloat, home: CGPoint)] = []
        var nearest: Int? = nil
        var nearestDist: CGFloat = .infinity
        for i in 0..<lib.count {   // 2d · 1.1 — the fixed order: the band, its cap's ties and the pair passes follow it
            let h = home(i)
            let intrinsic = CGFloat(lib.radius[i])
            let dist = hypot(h.x - camPos.x, h.y - camPos.y)
            if dist < nearestDist { nearestDist = dist; nearest = i }
            let amp = MapLens.annulusAmplify(dist, cameraScale: cameraScale, envelope: envelope)
            if amp > 1.02 {
                band.append((i, dist, intrinsic * (lib.restingScale[i].map { CGFloat($0) } ?? 1) * ramp * amp, h))
            }
        }
        let centrality = nearest != nil ? MapLens.annulusFalloff(nearestDist, cameraScale: cameraScale) : 0
        result.haptic = grazeHaptic(nearest.map { lib.ids[$0] }, envelope: envelope, centrality: centrality, now: now)
        if band.count > MapAnnulusTuning.maxBand {
            band.sort { $0.dist < $1.dist }
            band.removeLast(band.count - MapAnnulusTuning.maxBand)
        }
        let rad = band.map(\.r)
        var pos = band.map(\.home)
        let pinK: Int? = pinned.flatMap { p in band.firstIndex { $0.i == p } }   // its slot in the band (nil: not in it)
        // Pairwise PBD push-apart from the saved places (transient, recomputed each frame). minDist = radA + radB + gap
        // (the breathing gap, T's dialled floor).
        let gap = MapAnnulusTuning.breathingGap
        let n = band.count
        for _ in 0..<max(0, MapAnnulusTuning.relaxPasses) {
            for a in 0..<n {
                for b in (a + 1)..<n {
                    var pa = pos[a], pb = pos[b]
                    let dx = pb.x - pa.x, dy = pb.y - pa.y
                    let dist = hypot(dx, dy)
                    let minDist = rad[a] + rad[b] + gap
                    if dist > 0.001 && dist < minDist {
                        let nx = dx / dist, ny = dy / dist
                        if let pk = pinK, pk == a || pk == b {
                            // 2d · 1.10 — the pinned orb has inverse mass 0: the other takes the whole push.
                            let push = minDist - dist
                            if pk == a { pb.x += nx * push; pb.y += ny * push; pos[b] = pb }
                            else { pa.x -= nx * push; pa.y -= ny * push; pos[a] = pa }
                        } else {
                            let push = (minDist - dist) * 0.5
                            pa.x -= nx * push; pa.y -= ny * push
                            pb.x += nx * push; pb.y += ny * push
                            pos[a] = pa; pos[b] = pb
                        }
                    }
                }
            }
        }
        // Band orbs ease toward the ENVELOPE-scaled relaxed offset (the push-apart blooms in with the magnify); everyone
        // else eases home. In the fixed order.
        var bandSlot = [Int: Int](minimumCapacity: n)
        for (k, e) in band.enumerated() { bandSlot[e.i] = k }
        for i in 0..<lib.count {
            let h = home(i)
            if let k = bandSlot[i] {
                let r = pos[k]
                ease(i, CGPoint(x: h.x + (r.x - h.x) * envelope, y: h.y + (r.y - h.y) * envelope))
            } else { ease(i, h) }
        }
        return result
    }

    /// Browse tick: a heavy impact scaled by `hapticIntensity × envelope` (SILENT when the annulus is off, blooming in
    /// with the magnification), when the most-amplified orb (nearest the centre) CHANGES. Clamped to [minAudible, 1]
    /// when it fires; throttled (frame clock).
    private func grazeHaptic(_ nearestID: String?, envelope: CGFloat, centrality: CGFloat,
                             now: () -> Double) -> MapHapticEvent? {
        guard MapAnnulusTuning.hapticOn, let nearestID, nearestID != hapticNearestID else {
            if let nearestID { hapticNearestID = nearestID }
            return nil
        }
        hapticNearestID = nearestID
        let t = now()
        guard t - lastHapticTime > Self.hapticThrottle else { return nil }
        var intensity = MapAnnulusTuning.hapticIntensity * envelope
        if MapAnnulusTuning.hapticCentrality { intensity *= centrality }
        intensity = min(1, max(MapAnnulusTuning.hapticMinAudible, intensity))
        lastHapticTime = t
        return MapHapticEvent(kind: .graze, id: nearestID, intensity: intensity)
    }
}

// MARK: - 2d · 1.6 — the card (tap → the orb inflates into its card; hop; dismiss)

/// The card's constants (were the scene's `let`s; T's device-final values).
enum MapCardTuning {
    /// The iPhone's per-frame step toward the target (BAKED 0.10, T's "graceful inflate").
    static let morphLerp: CGFloat = 0.10
    /// Orb → card cross-fade band: the orb holds full alpha until `fadeStart`, then fades to 0 by `fadeEnd` as the
    /// SwiftUI card face fades in.
    static let fadeStart: CGFloat = 0.15
    static let fadeEnd: CGFloat = 0.70
    /// On a node change the progress dips to this, so a hop inflates like a first tap.
    static let hopDip: CGFloat = 0.15
    /// Fraction of the growth held as a bubble before it morphs into the card face.
    static let morphStart: CGFloat = 0.6
    /// The card's final width as a fraction of the Map's width (iPhone) / of what's visible (Mac).
    static let screenFraction: CGFloat = 0.60
    /// Mac: the card's widest (pt), and the N14 recentre's glide (s).
    static let macMaxWidth: CGFloat = 420
    static let recentreDuration: Double = 0.28

    /// The card's (and the inflating orb's) final on-screen width. iPhone: 60 % of the Map's width. E fix-up G4 (Mac):
    /// 60 % of what the reader can SEE (the Map's width minus a floating Librarian), at most 420 pt, and short enough
    /// that its 5:7 height fits the Map with a margin.
    static func finalDiameter(viewSize: CGSize, occlusion: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        let room = viewSize.width - occlusion
        let byHeight = max(160, (viewSize.height - 48) / 1.4)
        return max(160, min(macMaxWidth, room * screenFraction, byHeight))
        #else
        return viewSize.width * screenFraction
        #endif
    }
    /// MORPH-TO-CARD easing: a bubble until `morphStart`, then smoothstep into the card face over the top of the grow
    /// (runs backward on dismiss).
    static func morphAmount(_ p: CGFloat) -> CGFloat {
        guard p > morphStart else { return 0 }
        let x = min(1, (p - morphStart) / (1 - morphStart))
        return x * x * (3 - 2 * x)
    }
}

/// The card's state (were the scene's `activeCardID`, `cardProgress`, `cardCam*`, `cardRecentre*`, `cardLastStepTime`,
/// `lastSyncedFocalID`).
struct MapCard {
    /// The card being PRESENTED: follows `CanvasState.cardedNodeID` and lingers through the dismiss / hop morph.
    var activeID: String?
    /// The morph clock (0 = no card, 1 = full card).
    var progress: CGFloat = 0
    /// The commit glide: the camera from `camStart` to `camTarget` (the orb's home, + G4's offset) on the progress clock.
    var camStart: CGPoint?
    var camTarget: CGPoint?
    /// Mac: the morph's last step (frame clock), the N14 key (covered strip, Map width, height) and its glide.
    var lastStepTime: Double = 0
    var recentreKey: SIMD3<Double>?
    var recentre: (from: CGPoint, to: CGPoint, t0: Double)?
    /// The id last published to `CanvasState` (so a close clears it once).
    var publishedID: String?
    /// This frame's 8 values for `CanvasState` (set by `stepCard`, written by `publish(to:)`).
    var out: MapCardOut = .none
}

/// The card's 8 published values for one frame.
enum MapCardOut {
    /// Nothing to write (no view, or nothing was published and nothing is open).
    case none
    /// The card closed (or its orb left): clear once.
    case clear
    case open(current: String?, disengaging: String?, centre: CGPoint, diameter: CGFloat, finalDiameter: CGFloat,
              progress: CGFloat, morph: CGFloat, shadeHex: String?)
}

/// What the card step needs from the host this frame.
struct MapCardInput {
    /// `CanvasState.cardedNodeID` (the tap / Esc / hop truth).
    var carded: String?
    /// The frame clock (`mapClockNow()`; the proof harness's synthetic time). Read on the Mac only.
    var now: Double
    /// Mac G4: the Map's trailing strip a floating Librarian covers (pt; 0 on the iPhone).
    var occlusion: CGFloat
    /// The Map view's size (nil: no view — no recentre, nothing published, as before).
    var viewSize: CGSize?
    /// 2d · stage 7 · 7.2 — the iPhone: nil = the morph's per-frame step (today's); the frame's seconds = the same step by
    /// time (`-MapPhoneTimeSteps`, New only): 1 − (1 − morphLerp)^(60·dt), today's numbers at 60 at any rate.
    var timeStepDT: Double? = nil
}

#if targetEnvironment(macCatalyst)
extension MapCardInput {
    /// G4 — the Map's trailing strip a floating Librarian covers (pt): the card centres in what is left. One rule for
    /// both Maps (2d · stage 2 fix-ups, review note 9: it was derived twice).
    @MainActor static var macOcclusion: CGFloat {
        let l = MacLayout.shared
        return l.rightPanelOpen && l.librarianFloats ? l.floatingLibrarianWidth + 20 : 0
    }
}
#endif

extension MapModel {
    /// The proof harness taking the clock: the Mac morph's step restarts.
    func resetCardClock() { card.lastStepTime = 0 }

    /// One frame of the card, at the point in the frame where the scene ran it (after the push-apart): the morph's
    /// progress, the orb's fade (`orbs.alpha`), the commit glide (a camera write after growing, as today), the Mac's N14
    /// recentre, and this frame's 8 published values from the model's places and scales. Returns true when an N14
    /// recentre started (the host wakes the Map).
    @discardableResult
    func stepCard(_ f: MapCardInput) -> Bool {
        var wake = false
        let carded = f.carded
        if carded != card.activeID {
            if let prev = card.activeID { setAlpha(prev, 1) }
            // COMMIT / NEIGHBOUR-HOP: dip the morph so it visibly re-lerps from the new orb, and start the camera glide
            // toward the new orb's home (pan only). DISMISS (carded == nil) leaves the progress and the camera alone.
            if let id = carded {
                card.progress = min(card.progress, MapCardTuning.hopDip)
                card.camStart = camera.position
                card.camTarget = library.index[id].map { CGPoint(x: library.home[$0].x, y: library.home[$0].y) }
                #if targetEnvironment(macCatalyst)
                // G4 — centre the card in the visible area: the camera stops half a floating Librarian to the right.
                if let t = card.camTarget, f.occlusion > 0 {
                    card.camTarget = CGPoint(x: t.x + f.occlusion / 2 * camera.scale, y: t.y)
                }
                #endif
                camera.coast = .zero   // cancel any pan-coast momentum in flight
            } else {
                card.camStart = nil; card.camTarget = nil
            }
            card.activeID = carded
        }
        let target: CGFloat = carded != nil ? 1 : 0
        #if targetEnvironment(macCatalyst) && (DEBUG || PERFLOG)
        MorphLog.frame(target: target, progress: card.progress)
        #endif
        #if targetEnvironment(macCatalyst)
        // E fix-up 5 (L2) — the Mac's timing (MacCardMorph) on the frame clock; nil = the iPhone's per-frame step.
        let now = f.now
        let frameDt = card.lastStepTime > 0 ? min(max(now - card.lastStepTime, 0), 0.1) : 1.0 / 60
        card.lastStepTime = now
        card.progress += (target - card.progress) * (MacCardMorph.step(dt: frameDt) ?? MapCardTuning.morphLerp)
        // Sweep 1 · N14 — G4's rule kept while the card is open: any change of the covered strip or the Map's size
        // re-centres it in what's visible (a 0.28 s glide; the morph's own glide then holds the new centre).
        if let id = card.activeID, carded == id, card.camTarget != nil, let v = f.viewSize {
            let key = SIMD3<Double>(Double(f.occlusion), Double(v.width), Double(v.height))
            if key != card.recentreKey {
                if card.recentreKey != nil, let i = library.index[id] {
                    let dest = CGPoint(x: library.home[i].x + f.occlusion / 2 * camera.scale, y: library.home[i].y)
                    card.recentre = (from: camera.position, to: dest, t0: now)
                    card.camStart = dest; card.camTarget = dest
                    wake = true
                }
                card.recentreKey = key
            }
        } else {
            card.recentreKey = nil; card.recentre = nil
        }
        #else
        if let dt = f.timeStepDT {   // 2d · stage 7 · 7.2 — by time (New, `-MapPhoneTimeSteps`)
            card.progress += (target - card.progress) * (1 - pow(1 - MapCardTuning.morphLerp, CGFloat(dt * 60)))
        } else {
            card.progress += (target - card.progress) * MapCardTuning.morphLerp
        }
        #endif
        if target == 0 && card.progress < 0.01 {
            card.progress = 0
            if let prev = card.activeID { setAlpha(prev, 1) }
            card.activeID = nil
        }
        // MORPH-INFLATE: the tapped orb fades out as the card face fades in.
        if let id = card.activeID {
            setAlpha(id, 1 - MapLens.smoothstepClamp(MapCardTuning.fadeStart, MapCardTuning.fadeEnd, card.progress))
        }
        // RECENTRE on the same clock as the morph (pan only, never the zoom).
        if let start = card.camStart, let dest = card.camTarget, card.activeID != nil {
            let p = card.progress, e = p * p * (3 - 2 * p)   // smoothstep
            camera.position = CGPoint(x: start.x + (dest.x - start.x) * e, y: start.y + (dest.y - start.y) * e)
        }
        #if targetEnvironment(macCatalyst)
        if let r = card.recentre, card.activeID != nil {
            let u = min(1, (now - r.t0) / MapCardTuning.recentreDuration), e = u * u * (3 - 2 * u)
            camera.position = CGPoint(x: r.from.x + (r.to.x - r.from.x) * e, y: r.from.y + (r.to.y - r.from.y) * e)
            if u >= 1 { card.recentre = nil }
        }
        #endif
        card.out = cardOut(f)
        return wake
    }

    /// The card's 8 values from the model: the orb's pushed place and drawn size (`stored(scale)`: what the sprite
    /// holds) through the model's projection.
    private func cardOut(_ f: MapCardInput) -> MapCardOut {
        guard let viewSize = f.viewSize else { return .none }
        let isActive = f.carded != nil
        if let id = card.activeID, let i = library.index[id] {
            let centre = orbs.placePoint(i)
            let centreView = camera.worldToView(centre)
            let radius = CGFloat(library.radius[i]) * CGFloat(MapOrbFrame.stored(orbs.scale[i]))
            let edgeView = camera.worldToView(CGPoint(x: centre.x + radius, y: centre.y))
            card.publishedID = id
            return .open(current: isActive ? id : nil, disengaging: isActive ? nil : id, centre: centreView,
                         diameter: abs(edgeView.x - centreView.x) * 2,
                         finalDiameter: MapCardTuning.finalDiameter(viewSize: viewSize, occlusion: f.occlusion),
                         progress: card.progress, morph: MapCardTuning.morphAmount(card.progress),
                         shadeHex: library.shadeHex[i])
        } else if card.publishedID != nil {
            card.publishedID = nil
            return .clear
        }
        return .none
    }

    /// Hero theme fix · 2 — the card's picture (`CanvasState.focalPicture`): asked of the controller once per card open and
    /// size (`MapController.cardPicture`: photo › Hero theme), for BOTH Maps, and published with the card's values. The one
    /// writer: no renderer and no Map theme decides it.
    /// (The decider and the last decision are stored on the class: `cardPictureDecider`, `cardPictureFor`.)
    /// Decide again at the next published frame (the appearance or the Hero theme changed under an open card).
    func redecideCardPicture() { cardPictureFor = nil }

    /// The model's per-frame outputs → the SwiftUI bridge (synchronously, so the overlay commits in the same
    /// CATransaction as the SpriteKit render). 1.6: the card's 8 values.
    func publish(to s: CanvasState?) {
        switch card.out {
        case .none: break
        case .clear:
            cardPictureFor = nil
            if s?.focalPicture != nil { s?.focalPicture = nil }
            s?.currentFocalNodeID = nil
            s?.disengagingFocalNodeID = nil
            s?.focalScaleProgress = 0
            s?.focalMorph = 0
        case let .open(current, disengaging, centre, diameter, finalDiameter, progress, morph, shadeHex):
            s?.currentFocalNodeID = current
            s?.disengagingFocalNodeID = disengaging
            s?.focalNodeScreenPosition = centre
            s?.focalNodeDiameter = diameter
            s?.focalNodeFinalDiameter = finalDiameter
            s?.focalScaleProgress = progress
            s?.focalMorph = morph
            if let shadeHex { s?.focalNodeShadeHex = shadeHex }
            if let id = current ?? disengaging, cardPictureFor?.id != id || cardPictureFor?.width != finalDiameter {
                cardPictureFor = (id, finalDiameter)
                let p = cardPictureDecider?(id, finalDiameter)
                if s?.focalPicture != p { s?.focalPicture = p }
            }
        }
        card.out = .none
        if let out = labels.out {   // 2d · 1.7 — the pills (2d · 2.5: only where they are SwiftUI)
            if config.publishPills { s?.territoryLabels = out }
            labels.out = nil
        }
    }

    /// The card's fade on an orb (the reader writes `sprite.alpha`).
    private func setAlpha(_ id: String, _ a: CGFloat) {
        guard let i = library.index[id] else { return }
        orbs.setAlpha(i, Double(a))
    }
}

// MARK: - 2d · 1.7 — the region pills (territory labels)

/// The pills' declutter + fades (T device-final 2026-09-14, Ops/reference/tuner-state-accepted.md
/// `region-labels: fadeDur / edgeMargin / hysteresisGap`; were the scene's computed constants).
enum MapLabelTuning {
    /// Fade duration (s) of the declutter / edge ease.
    static let fadeDuration: Double = 0.720
    /// Edge-fade margin M (pt past the view's bounds over which a leaving pill fades out).
    static let edgeMargin: CGFloat = 200.000
    /// Hysteresis gap (pt): the EXTRA inset a newcomer must clear beyond an incumbent (`haloPlace = haloKeep + gap`).
    static let hysteresisGap: CGFloat = 26.462

    /// Distance from `box` to `rect`: 0 while they intersect, growing as `box` moves outside.
    static func rectGap(from box: CGRect, to rect: CGRect) -> CGFloat {
        let dx = max(0, max(rect.minX - box.maxX, box.minX - rect.maxX))
        let dy = max(0, max(rect.minY - box.maxY, box.minY - rect.maxY))
        return hypot(dx, dy)
    }
}

/// The pills' per-frame state (were the scene's `regionLabelDeclutterAlpha`, `regionLabelPlacedLastFrame`,
/// `lastTerritoryLabelsEmpty`, `regionLabelsFading`).
struct MapLabels {
    /// Per-key eased declutter / edge alpha [0, 1], toward (placed ? edge alpha : 0). A new key starts at 0 (fades in).
    var declutterAlpha: [String: CGFloat] = [:]
    /// Keys that won a slot last frame (incumbents: first refusal, smaller halo).
    var placedLastFrame: Set<String> = []
    /// The last published set was empty (clear the bridge once, not every idle frame).
    var lastEmpty = true
    /// A pill is still easing this frame (a pause would freeze it half-faded).
    var fading = false
    /// This frame's pills for `CanvasState.territoryLabels` (nil: nothing to write).
    var out: [CanvasState.TerritoryLabelInfo]? { didSet { if let out { drawn = out } } }
    /// 2d · 2.5 — the pills as last computed (what a renderer that draws them itself draws; kept after `publish`).
    var drawn: [CanvasState.TerritoryLabelInfo] = []
}

extension MapModel {
    /// A rebuild / mode switch / the proof harness: no stale fade or incumbency.
    func resetLabelFades() {
        labels.declutterAlpha.removeAll()
        labels.placedLastFrame.removeAll()
    }

    /// One frame of the pills, at the end of the frame (after the camera's and the orbs' glides, the places settled):
    /// each label on its members' live centroid (`orbs.place`) through the model's projection, the zoom fade, the
    /// declutter (incumbents first) and the eased edge / declutter alpha. `viewBounds` nil = no view (nothing
    /// published, as before). `now` / `previous` = this and the previous frame's time (the fades' dt).
    func stepLabels(viewBounds: CGRect?, now: Double, previous: Double) {
        labels.fading = false
        guard let viewBounds else { return }
        let regions = library.labels
        guard !regions.isEmpty else {
            if !labels.lastEmpty { labels.out = []; labels.lastEmpty = true }
            resetLabelFades()   // C4: an empty set clears the fade + incumbency state too
            return
        }
        labels.lastEmpty = false
        // The zoom fade (one value per frame): xScale small = zoomed in → floored; large = zoomed out → full.
        let regionRaw = MapLens.smoothstepClamp(RegionLabelTuning.fadeBandEnd, RegionLabelTuning.fadeBandStart, camera.scale)
        let regionFloor = RegionLabelTuning.alphaFloor
        let lodAlpha = regionFloor + (1 - regionFloor) * regionRaw
        let matDrop = RegionLabelTuning.materialDropThreshold
        let materialAlpha = MapLens.smoothstepClamp(matDrop, min(matDrop + 0.2, 1.0), regionRaw)
        // PASS 0 — each label's live centroid on screen and its raw pill box, in the labels' stable order. A label with
        // no live member is skipped.
        struct Candidate { let key: String; let name: String; let colorHex: String; let screen: CGPoint; let box: CGRect }
        var candidates: [Candidate] = []
        candidates.reserveCapacity(regions.count)
        for label in regions {
            var sum = CGPoint.zero
            var n: CGFloat = 0
            for id in label.memberIDs {
                guard let i = library.index[id] else { continue }
                let p = orbs.placePoint(i)
                sum.x += p.x; sum.y += p.y
                n += 1
            }
            guard n > 0 else { continue }
            let screen = camera.worldToView(CGPoint(x: sum.x / n, y: sum.y / n))
            candidates.append(Candidate(key: label.key, name: label.name, colorHex: label.colorHex, screen: screen,
                                        box: RegionLabelPillMetrics.box(charCount: label.name.count, center: screen)))
        }
        // DECLUTTER — C1 edge fade, C2 two-pass hysteresis overlap (incumbents first with the smaller halo).
        let M = MapLabelTuning.edgeMargin
        let expanded = viewBounds.insetBy(dx: -M, dy: -M)
        let haloKeep = RegionLabelPillMetrics.halo
        let haloPlace = haloKeep + max(0, MapLabelTuning.hysteresisGap)
        var placedBoxes: [CGRect] = []
        placedBoxes.reserveCapacity(candidates.count)
        var placedKeys = Set<String>()
        placedKeys.reserveCapacity(candidates.count)
        func tryPlace(_ c: Candidate, halo: CGFloat) {
            guard c.box.intersects(expanded) else { return }
            let padded = c.box.insetBy(dx: -halo, dy: -halo)
            if placedBoxes.contains(where: { $0.intersects(padded) }) { return }
            placedBoxes.append(padded)
            placedKeys.insert(c.key)
        }
        for c in candidates where labels.placedLastFrame.contains(c.key) { tryPlace(c, halo: haloKeep) }
        for c in candidates where !labels.placedLastFrame.contains(c.key) { tryPlace(c, halo: haloPlace) }
        // C3 EASE + C1 edge alpha + C5 emit. dt clamped so a stale first frame can't make a giant step.
        let dt = min(max(now - previous, 0), 0.1)
        let fadeStep = CGFloat(dt / max(MapLabelTuning.fadeDuration, 0.001))
        var out: [CanvasState.TerritoryLabelInfo] = []
        out.reserveCapacity(candidates.count)
        for c in candidates {
            let placed = placedKeys.contains(c.key)
            let d = MapLabelTuning.rectGap(from: c.box, to: viewBounds)
            let edgeAlpha = 1 - MapLens.smoothstepClamp(0, M, d)
            let target: CGFloat = placed ? edgeAlpha : 0
            var a = labels.declutterAlpha[c.key] ?? 0
            if target > a { a = min(target, a + fadeStep) } else if target < a { a = max(target, a - fadeStep) }
            if a != target { labels.fading = true }
            labels.declutterAlpha[c.key] = a
            // C5: omit only once the ease actually reached ~0 (a fading-out pill is seen out).
            guard a > 0.001 else { continue }
            out.append(CanvasState.TerritoryLabelInfo(key: c.key, name: c.name, colorHex: c.colorHex, screenPosition: c.screen,
                                                      lodAlpha: lodAlpha, materialAlpha: materialAlpha, declutterAlpha: a))
        }
        // C4: prune keys no longer in the labels.
        let liveKeys = Set(regions.map { $0.key })
        labels.declutterAlpha = labels.declutterAlpha.filter { liveKeys.contains($0.key) }
        labels.placedLastFrame = placedKeys
        labels.out = out
    }
}

// MARK: - 2d · 1.8 — hit-test, hover, halo

/// The hovered orb and where its ring and tag go (were the scene's `hoveredOrbID`, the ring node's place and the
/// tag's size; the ring node, the title and the tint stay with the renderer).
struct MapHover {
    /// The orb under the pointer (nil = none).
    var id: String?
    /// The hover tag's size (pt), nil for an untitled orb (no tag).
    var tagSize: CGSize?
    /// The ring: centre in the camera's own frame (pt from the view's centre, y up) and radius (pt, orb + 4).
    var ringCentre = CGPoint.zero
    var ringRadius: CGFloat = 0
    /// The tag's centre (view pt), nil while hidden (untitled, or the orb is big enough to show its own title).
    var tagCentre: CGPoint?
}

extension MapModel {
    /// The orb under a world point (tap, right-click, hover): of the orbs whose box (the layout radius × the drawn
    /// scale, each side) contains it, the one whose centre is nearest; ties go to the first in the library's order
    /// (2d · 1.1's rule). Reads the drawn place and scale (`stored`), as the sprite holds them.
    func hitTest(world p: CGPoint) -> String? {
        var best: Int?, bestD = CGFloat.infinity
        for i in 0..<library.count {
            let c = orbs.placePoint(i)
            let half = CGFloat(library.radius[i]) * abs(CGFloat(MapOrbFrame.stored(orbs.scale[i])))
            guard abs(p.x - c.x) <= half && abs(p.y - c.y) <= half else { continue }
            let d = hypot(p.x - c.x, p.y - c.y)
            if d < bestD { bestD = d; best = i }
        }
        return best.map { library.ids[$0] }
    }
    /// The orb under a view point (through the model's projection).
    func hitTest(view p: CGPoint) -> String? { hitTest(world: camera.viewToWorld(p)) }

    /// 2d · stage 4 · 4.2 — an orb as drawn, in view points: its pushed place through the camera and its radius (layout
    /// radius × the drawn scale ÷ the camera). nil for a hidden orb (alpha 0) or an unknown slot.
    func drawnDisc(slot i: Int) -> (centre: CGPoint, radius: CGFloat)? {
        guard i >= 0, i < library.count, orbs.alpha[i] > 0 else { return nil }
        let r = CGFloat(orbs.layoutRadius[i]) * CGFloat(MapOrbFrame.stored(orbs.scale[i])) / max(camera.scale, 0.0001)
        return (camera.worldToView(orbs.placePoint(i)), r)
    }
    /// 2d · stage 4 · 4.2 — the orbs a view rectangle touches (a disc–rectangle test on each orb as drawn), in slot order:
    /// the Map's box (4.3) and its ⇧-click range (the box from the anchor orb to the clicked one).
    func orbsTouching(viewRect r: CGRect) -> [Int] {
        var out: [Int] = []
        for i in 0..<library.count {
            guard let d = drawnDisc(slot: i) else { continue }
            let nx = min(max(d.centre.x, r.minX), r.maxX), ny = min(max(d.centre.y, r.minY), r.maxY)
            if hypot(d.centre.x - nx, d.centre.y - ny) <= d.radius { out.append(i) }
        }
        return out
    }

    /// The pointer moved onto another orb (or off the orbs: nil). `tagSize` nil = untitled.
    func setHover(_ id: String?, tagSize: CGSize?) {
        hover = MapHover(id: id, tagSize: tagSize)
    }

    /// Place the hover ring + tag on the hovered orb (screen space): its pushed place through the camera, its on-screen
    /// diameter (or, before its first growing pass, layout radius × drawn scale ÷ zoom), and the tag just below the
    /// ring, or above it when that side runs into fewer neighbouring orbs. Every frame while one is up. `hasView` false:
    /// the tag stays hidden. Returns false when no orb is hovered (nothing to draw).
    @discardableResult
    func stepHover(hasView: Bool, maxOrbDiameter: CGFloat) -> Bool {
        guard let id = hover.id, let i = library.index[id] else { return false }
        let cam = camera.scale
        let centre = camera.worldToCamera(orbs.placePoint(i))
        let diameter = orbs.onScreenDiameter[i].map { CGFloat($0) }
            ?? CGFloat(orbs.layoutRadius[i]) * 2 * CGFloat(MapOrbFrame.stored(orbs.scale[i])) / max(cam, 0.0001)
        let radius = diameter / 2
        let r = radius + 4
        hover.ringCentre = centre
        hover.ringRadius = r
        let cardUp = config.hoverTagYieldsToCard && card.activeID != nil
        guard let size = hover.tagSize, 2 * radius < maxOrbDiameter, hasView, !cardUp else {
            hover.tagCentre = nil
            return true
        }
        hover.tagCentre = camera.cameraToView(hoverTagPosition(slot: i, centre: centre, ringRadius: r, labelSize: size))
        return true
    }

    /// Just below the ring, or just above it when that side runs into fewer neighbouring orbs (screen space; a sum of
    /// overlaps in the library's fixed order).
    private func hoverTagPosition(slot: Int, centre: CGPoint, ringRadius r: CGFloat, labelSize: CGSize) -> CGPoint {
        let gap: CGFloat = 7   // clears the tag's backing
        let below = CGPoint(x: centre.x, y: centre.y - r - gap - labelSize.height / 2)
        let above = CGPoint(x: centre.x, y: centre.y + r + gap + labelSize.height / 2)
        func overlap(_ c: CGPoint) -> CGFloat {
            let box = CGRect(x: c.x - labelSize.width / 2 - 3, y: c.y - labelSize.height / 2 - 2,
                             width: labelSize.width + 6, height: labelSize.height + 4)
            var total: CGFloat = 0
            for j in 0..<library.count where j != slot {
                guard let d = orbs.onScreenDiameter[j].map({ CGFloat($0) }) else { continue }
                let o = camera.worldToCamera(orbs.placePoint(j))
                let rr = d / 2
                guard o.x + rr > box.minX, o.x - rr < box.maxX, o.y + rr > box.minY, o.y - rr < box.maxY else { continue }
                let hit = box.intersection(CGRect(x: o.x - rr, y: o.y - rr, width: 2 * rr, height: 2 * rr))
                total += hit.width * hit.height
            }
            return total
        }
        let ob = overlap(below)
        return ob == 0 ? below : (overlap(above) < ob ? above : below)
    }

    // MARK: halo

    // MARK: ripple

    /// 2d · 2.2 — the landing ripple's length (s): the Map is busy while one plays (was its SKAction in the scene).
    static let rippleDuration: Double = 0.55
    /// A landing ripple starts (a drop-in). Its clock starts on the first frame that advances it (elapsed 0 then), as an
    /// action added between frames did.
    func startRipple(at centre: CGPoint = .zero, radius: CGFloat = 0) {
        ripples.append(MapRippleTimer(centre: centre, radius: radius))
    }
    /// Any landing ripple still playing ("sceneAction" in the rest machinery's busy reason).
    var ripplePlaying: Bool { !ripples.isEmpty }
    /// One frame of the ripples (with the orbs' glides, where SpriteKit ran the actions): a ripple ends when 0.55 s have
    /// passed, and goes the frame after (the ripple node's action was [expand 0.55 s, removeFromParent]: the removal ran
    /// on the next frame).
    func advanceRipples(now: Double) {
        guard !ripples.isEmpty else { return }
        ripples.removeAll { $0.ended }
        for k in ripples.indices {
            if ripples[k].t0 == nil { ripples[k].t0 = now }
            if now - ripples[k].t0! >= Self.rippleDuration { ripples[k].ended = true }
        }
    }

    /// 2d · 2.2 — the model's half of the rest machinery's busy reason (nil = nothing of the model's is moving, fading or
    /// playing), in today's order. Today's scene puts its own renderer reasons between these (ground ink and title tiles
    /// after the camera glides) — `CorpusPhysicsScene.restBusyReason` keeps that order; a renderer with no reasons of its
    /// own (the new Map) asks this.
    var busyReason: String? {
        if camera.isTweening { return "cameraAction" }
        if labels.fading { return "labelFade" }
        if orbsTweening { return "orbAction" }
        if ripplePlaying { return "sceneAction" }
        return nil
    }

    /// A newcomer halo is born now (frame clock).
    func bearHalo(_ id: String, now: Double) {
        guard let i = library.index[id] else { return }
        orbs.haloBorn[i] = now
    }
    func haloBorn(_ id: String) -> Double? { library.index[id].flatMap { orbs.haloBorn[$0] } }
    func clearHalo(_ id: String) {
        guard let i = library.index[id] else { return }
        orbs.haloBorn[i] = nil
    }
    /// Any halo still fading (the rest timer steps it).
    var hasHalos: Bool { orbs.haloBorn.contains { $0 != nil } }
    /// The orbs wearing a halo (sorted ids).
    var haloIDs: [String] { library.ids.indices.filter { orbs.haloBorn[$0] != nil }.map { library.ids[$0] } }
    /// Move every halo's birth by `dt` (the proof harness handing the clock over: the age carries on).
    func shiftHalos(by dt: Double) {
        for i in orbs.haloBorn.indices { if let b = orbs.haloBorn[i] { orbs.haloBorn[i] = b + dt } }
    }
    /// Every halo born at `t` (the proof harness: the same age at the start of each framing).
    func setHalosBorn(at t: Double) {
        for i in orbs.haloBorn.indices where orbs.haloBorn[i] != nil { orbs.haloBorn[i] = t }
    }
}
