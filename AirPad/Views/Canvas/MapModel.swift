//
//  MapModel.swift — sweep 2d, stage 1: the Map's state as plain numbers, apart from SpriteKit.
//
//  Today's Map (`CorpusPhysicsScene`) keeps its truth on SpriteKit's own objects. Stage 1 moves it here, one owner per
//  step (design: Ops `design-refs/sweep-2d/stage1-mapmodel-design.md`), so that a second renderer can draw from the same
//  numbers. Step 1.2 = the library (what a sync gives the Map); the scene's per-library dictionaries are views of it.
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

    /// A sync's new library (the scene builds it in `syncNodes`).
    func sync(_ lib: MapLibrary) { library = lib }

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
