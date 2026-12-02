import SpriteKit
import UIKit

/// 2d · stage 2 · 2.0 — the Map's owner, one per Map view (`CanvasView` holds it as `@State`). It owns the `MapModel`
/// (stage 1: "the model is the truth") and the renderer that draws it. Today the renderer is `CorpusPhysicsScene`, made
/// here with the settings `CanvasView` gave it, and attached (`scene.attach(to:)`: it draws this controller's model).
/// Every call `CanvasView` made into the scene comes through here and is forwarded; later steps move the input (2.1)
/// and the sync (2.2) into the controller itself, so a second renderer (the Metal Map, batch B) attaches to the same
/// model, input and sync. Main actor, not observable (per-frame values stay out of SwiftUI; the bridge is `CanvasState`).
@MainActor
final class MapController {
    /// The Map's state (camera, library, orbs, card, pills, hover).
    let model = MapModel()
    /// Today's renderer: the SpriteKit scene the `SpriteView` presents.
    let scene: CorpusPhysicsScene

    // 2d · 2.1 — the input's state (MapInput.swift; was the scene's).
    /// Sweep 2b · 2.1 — the inputs held down right now. Each source sets and clears ONLY its own flag: a trackpad pinch
    /// (or the magnify stream a two-finger scroll can bring along) ending mid-scroll no longer clears the scroll's.
    var heldInputs: MapInputSources = []
    /// Sweep 2b · 2.1 — the one input clock: ANY pointer event (scroll / pinch `.changed`, touch moves, a hover change)
    /// since the last frame. The next frame counts it as activity, so a held-then-moved finger never meets a paused Map.
    var inputSinceLastFrame = false
    /// The touches down and the gesture they make (a finger on the iPhone, a click-drag on the Mac).
    var touches = MapTouchTracker()

    init() {
        // As `CanvasView`'s `@State scene` made it (2d · 2.0 moved here unchanged).
        let s = CorpusPhysicsScene(size: CGSize(width: 393, height: 852))
        s.scaleMode = .resizeFill
        s.backgroundColor = .clear
        scene = s
        s.attach(to: self)
    }

    // MARK: - What CanvasView sets and calls (forwarded to the renderer)

    var canvasState: CanvasState? {
        get { scene.canvasState }
        set { scene.canvasState = newValue }
    }
    var selection: SelectionService? {
        get { scene.selection }
        set { scene.selection = newValue }
    }
    var onFirstRender: (() -> Void)? {
        get { scene.onFirstRender }
        set { scene.onFirstRender = newValue }
    }
    var appearanceIsLight: Bool {
        get { scene.appearanceIsLight }
        set { scene.appearanceIsLight = newValue }
    }
    var spriteCount: Int { scene.spriteCount }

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
        scene.syncNodes(nodes, layoutPositions: layoutPositions, tagColors: tagColors, newNodeID: newNodeID,
                        uberNodeClusters: uberNodeClusters, expandingFrom: expandingFrom,
                        neighborhoodCache: neighborhoodCache, nodeRadii: nodeRadii, territoryColors: territoryColors,
                        territorySlots: territorySlots)
    }
    func setTerritoryLabels(_ labels: [MapRegion]) { scene.setTerritoryLabels(labels) }
    func rearrangeToPositions(_ positions: [String: CGPoint]) { scene.rearrangeToPositions(positions) }
    func applyTerritoryColors(_ colors: [String: UIColor]) { scene.applyTerritoryColors(colors) }
    func refreshSelectionOutlines() { scene.refreshSelectionOutlines() }
    func applyFocusOutline(nodeID: String?) { scene.applyFocusOutline(nodeID: nodeID) }
    func reloadOrbTitles() { scene.reloadOrbTitles() }
    func wakeFromRest(_ reason: String) { scene.wakeFromRest(reason) }
    /// The legacy detail-preview zoom (`centerAndZoomNode`'s undo; dead-parts #7).
    func resetZoom() { scene.resetZoom() }
    /// The drill-down's expansion origin: the Über-node's place, with the physics frozen for the transition (0.5 s).
    func beginDrill(into clusterID: String) -> CGPoint? {
        guard let uber = scene.uberNodeSprites[clusterID] else { return nil }
        let p = uber.position
        scene.physicsWorld.speed = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [scene] in scene.physicsWorld.speed = 1.0 }
        return p
    }
}
