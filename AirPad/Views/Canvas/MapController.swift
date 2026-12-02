import SpriteKit
import UIKit

/// 2d · stage 2 · 2.0 — the Map's owner, one per Map view (`CanvasView` holds it as `@State`). It owns the `MapModel`
/// (stage 1: "the model is the truth"), the input (2.1, MapInput.swift), the sync (2.2, MapSync.swift), and the renderer
/// slot: the one renderer that draws the model now (`MapRendering`). Today that is `CorpusPhysicsScene`, made here with
/// the settings `CanvasView` gave it. Batch B attaches a Metal renderer to the same model, input and sync. Main actor,
/// not observable (per-frame values stay out of SwiftUI; the bridge is `CanvasState`).
@MainActor
final class MapController {
    /// The Map's state (camera, library, orbs, card, pills, hover).
    let model = MapModel()
    /// Today's renderer: the SpriteKit scene the `SpriteView` presents.
    let scene: CorpusPhysicsScene
    /// The renderer drawing the model now (attached; nil between a detach and the next attach).
    private(set) var renderer: (any MapRendering)?

    // 2d · 2.1 — the input's state (MapInput.swift; was the scene's).
    /// Sweep 2b · 2.1 — the inputs held down right now. Each source sets and clears ONLY its own flag: a trackpad pinch
    /// (or the magnify stream a two-finger scroll can bring along) ending mid-scroll no longer clears the scroll's.
    var heldInputs: MapInputSources = []
    /// Sweep 2b · 2.1 — the one input clock: ANY pointer event (scroll / pinch `.changed`, touch moves, a hover change)
    /// since the last frame. The next frame counts it as activity, so a held-then-moved finger never meets a paused Map.
    var inputSinceLastFrame = false
    /// The touches down and the gesture they make (a finger on the iPhone, a click-drag on the Mac).
    var touches = MapTouchTracker()

    // 2d · 2.2 — the last sync's inputs (MapSync.swift; were the scene's).
    /// The layout's places (SwiftUI convention, y-down).
    var positionMap: [String: CanvasPosition] = [:]
    /// Tag name → colour (the Über-nodes' fills).
    var tagColors: [String: UIColor] = [:]
    /// Tag-anchored Map — per-node territory tint (nodeID → its territory tag's color). Empty in every other mode. Takes
    /// precedence in `bubbleColor`.
    var territoryColors: [String: UIColor] = [:]
    /// Tag-anchored Map — per-node TERRITORY INDEX (nodeID → its territory's order in the layout).
    var territorySlots: [String: Int] = [:]
    var neighborhoodCache: NeighborhoodCache?
    /// The sync's nodes (the renderer's per-node passes read them).
    var currentNodes: [Node] = []
    /// The orbs in the order they arrived on the Map (the first sync's node order, later arrivals appended). Today's
    /// scene adds its sprites in this order, and SpriteKit draws overlapping orbs of the same depth in it, so a renderer
    /// that rebuilds (`attach`) or draws the Map anew keeps it.
    var drawOrder: [String] = []

    // What CanvasView sets (pushed to the attached renderer).
    var canvasState: CanvasState? { didSet { renderer?.canvasState = canvasState } }
    var selection: SelectionService? { didSet { renderer?.selection = selection } }

    init() {
        // As `CanvasView`'s `@State scene` made it (2d · 2.0 moved here unchanged).
        let s = CorpusPhysicsScene(size: CGSize(width: 393, height: 852))
        s.scaleMode = .resizeFill
        s.backgroundColor = .clear
        scene = s
        attach(s)
    }

    /// Draw the model with `r`: it builds everything from the current library (an empty library before the first
    /// sync), and takes the SwiftUI bridge.
    func attach(_ r: any MapRendering) {
        precondition(renderer == nil, "one renderer at a time")
        renderer = r
        r.canvasState = canvasState
        r.selection = selection
        r.attach(to: self)
    }

    /// The renderer lets go of its resources (its orbs, halos, ripples, hover ring). The model is untouched.
    func detach() {
        renderer?.detach()
        renderer = nil
    }

    // MARK: - What CanvasView sets and calls

    var onFirstRender: (() -> Void)? {
        get { renderer?.onFirstRender }
        set { renderer?.onFirstRender = newValue }
    }
    var appearanceIsLight: Bool {
        get { renderer?.appearanceIsLight ?? true }
        set { renderer?.appearanceIsLight = newValue }
    }
    var spriteCount: Int { renderer?.drawnOrbCount ?? 0 }

    /// Call whenever CorpusStore.nodes or tags change (`CanvasView.syncScene`): the model's half here (MapSync.swift),
    /// then the renderer applies the diff.
    func syncNodes(
        _ nodes: [Node],
        layoutPositions: [String: CanvasPosition],
        tagColors: [String: UIColor] = [:],
        newNodeID: String? = nil,
        uberNodeClusters: [UberNodeCluster] = [],
        expandingFrom: CGPoint? = nil,
        neighborhoodCache: NeighborhoodCache? = nil,
        nodeRadii: [String: CGFloat] = [:],
        territoryColors: [String: UIColor] = [:],
        territorySlots: [String: Int] = [:]
    ) {
        guard let renderer else { return }
        renderer.syncNodes(nodes, layoutPositions: layoutPositions, tagColors: tagColors, newNodeID: newNodeID,
                           uberNodeClusters: uberNodeClusters, expandingFrom: expandingFrom,
                           neighborhoodCache: neighborhoodCache, nodeRadii: nodeRadii, territoryColors: territoryColors,
                           territorySlots: territorySlots)
    }
    func refreshSelectionOutlines() { renderer?.refreshSelectionOutlines() }
    func applyFocusOutline(nodeID: String?) { renderer?.applyFocusOutline(nodeID: nodeID) }
    func reloadOrbTitles() { renderer?.reloadOrbTitles() }
    func wakeFromRest(_ reason: String) { renderer?.wakeFromRest(reason) }
    /// The legacy detail-preview zoom (`centerAndZoomNode`'s undo; dead-parts #7).
    func resetZoom() { renderer?.resetZoom() }
    /// The drill-down's expansion origin: the Über-node's place (the renderer freezes its physics for the transition).
    func beginDrill(into clusterID: String) -> CGPoint? { renderer?.beginDrill(into: clusterID) }
}

/// 2d · stage 2 · 2.2 — a renderer of the Map: it draws the controller's model. The controller owns the model, the
/// input and the sync's model half; a renderer owns its drawing resources and applies what the controller decided.
/// Exactly one is attached at a time. Today: `CorpusPhysicsScene`. Batch B: the Metal Map.
@MainActor
protocol MapRendering: AnyObject {
    // Life
    /// Build everything from the controller's current library and model (nothing before the first sync).
    func attach(to controller: MapController)
    /// Let go of every per-orb resource. The model is untouched.
    func detach()
    var canvasState: CanvasState? { get set }
    var selection: SelectionService? { get set }
    var onFirstRender: (() -> Void)? { get set }

    // The sync
    /// A sync from `CanvasView` (the renderer asks the controller's `sync` for the diff, then applies it: today's
    /// scene brackets it with its own DEBUG timing and synthetic-library hooks).
    func syncNodes(_ nodes: [Node], layoutPositions: [String: CanvasPosition], tagColors: [String: UIColor],
                   newNodeID: String?, uberNodeClusters: [UberNodeCluster], expandingFrom: CGPoint?,
                   neighborhoodCache: NeighborhoodCache?, nodeRadii: [String: CGFloat],
                   territoryColors: [String: UIColor], territorySlots: [String: Int])
    /// The orbs' base colours changed apart from a sync (a live territory re-tint): restyle them.
    func baseFillsChanged()
    /// An orb is about to glide (a view-only rearrange).
    func orbWillGlide(_ id: String)
    /// Newcomer halos are drawn (`-MapNoHalo` turns them off).
    var showsNewcomerHalos: Bool { get }
    var drawnOrbCount: Int { get }

    // Looks and rings
    var appearanceIsLight: Bool { get set }
    func refreshSelectionOutlines()
    func applySelectionOutline(nodeID: String, isSelected: Bool)
    func applyFocusOutline(nodeID: String?)
    func reloadOrbTitles()

    // Rest and frame rate
    func wakeFromRest(_ reason: String, soft: Bool)
    var restPaused: Bool { get }
    /// The view is paused (at rest, or off-window).
    var viewPaused: Bool { get }
    /// The full frame rate for an input, this event.
    func raiseRateForInput()

    // Input effects
    /// The view's size (points).
    var viewSize: CGSize { get }
    /// Run the growing pass now (a pinch / zoom between frames).
    func growNow()
    /// The hovered orb changed (the model's hover is set): draw the ring and the tag.
    func hoverChanged(to id: String?)
    /// The legacy detail-preview zoom is up (an empty tap resets it).
    var legacyZoomActive: Bool { get }
    func resetZoom()
    /// The drill-down's expansion origin (an Über-node's place).
    func beginDrill(into clusterID: String) -> CGPoint?
}

extension MapRendering {
    func wakeFromRest(_ reason: String) { wakeFromRest(reason, soft: false) }
}
