#if DEBUG
import UIKit

/// 2d · stage 2 · 2.0 — what the Map's self-tests and the proof harness ask of the Map on screen, whichever renderer
/// draws it (today: `CorpusPhysicsScene`; batch B: the Metal Map). DEBUG only (Release-inert). The Map registers itself
/// as `MapHost.debugCurrent` when it is shown. What only SpriteKit can answer (the stills' `SKRenderer` render, the
/// SKAction curves, the window's SKViews) stays on the scene; the harness casts for it.
@MainActor
protocol MapDebugHooks: AnyObject {
    // The Map's view and size (view points), its appearance and its model.
    var hookView: UIView? { get }
    var hookSize: CGSize { get }
    var appearanceIsLight: Bool { get }
    var model: MapModel { get }

    // C2 / X2 / C5 self-test hooks (MapPointerSelfTest, MacClickSelfTest, EntryMenuSelfTest).
    var debugCamera: (position: CGPoint, scale: CGFloat) { get }
    var debugHoveredOrbID: String? { get }
    var debugHoverTitle: String? { get }
    var debugHoverOverlay: (ringCentre: CGPoint, ringRadius: CGFloat, label: CGRect?, orbDiameter: CGFloat)? { get }
    func debugOrbCircle(_ id: String) -> (CGPoint, CGFloat)?
    func debugOrbViewPoint(_ id: String) -> CGPoint?
    var debugOrbIDs: [String] { get }
    var debugTitledOrbIDs: [String] { get }
    func debugPointerGesture(_ body: (any MapDebugHooks) -> Void)
    func debugPointerZoom(by f: CGFloat, at p: CGPoint)
    func debugSetCameraScale(_ s: CGFloat)
    var debugRestLine: String { get }
    var debugRestPaused: Bool { get }
    func debugCentre(on id: String, scale: CGFloat)
    func debugRenderStill(to path: String) -> Bool
    var debugHoverInScreenSpace: Bool { get }
    func debugPointerPan(by t: CGPoint)
    func debugPointerHover(at p: CGPoint?)
    func debugContextMenuTitles(at p: CGPoint) -> [String]
    var debugRecognizers: String { get }
    func debugSceneUnder(_ p: CGPoint) -> CGPoint

    // The proof harness (MapProofHarness.swift) and -MapModelSelfTest: the fixed-step clock, the input paths, a re-sync,
    // and what a frame drew.
    func proofBegin()
    func proofEnd()
    func proofStep(dt: TimeInterval)
    func proofSetCamera(_ position: CGPoint, scale: CGFloat)
    func proofPan(by t: CGPoint)
    func proofZoom(by f: CGFloat, at p: CGPoint)
    func proofCoast(_ v: CGPoint)
    func proofGestureBegan()
    func proofGestureEnded(velocity: CGPoint?)
    func proofKeyboard(_ c: AppCommand)
    func proofHover(at p: CGPoint?)
    func proofCard(_ id: String?)
    var proofLibrary: (nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat]) { get }
    var proofHasUberNodes: Bool { get }
    var proofClockLine: String { get }
    func proofSync(nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat], newNodeID: String?)
    var proofPanBounds: (centre: CGPoint, limit: CGFloat) { get }
    var proofSettled: Bool { get }
    func proofFrame() -> MapProofFrame
    var proofHaloIDs: [String] { get }
    var proofHomes: [String: CGPoint] { get }
    var proofTitledIDs: Set<String> { get }
}

extension MapDebugHooks {
    func proofGestureEnded() { proofGestureEnded(velocity: nil) }
}

/// 2d · 2.0 — the Map on screen, for the self-tests and the harness (was `CorpusPhysicsScene.debugCurrent`).
@MainActor
enum MapHost {
    static weak var debugCurrent: (any MapDebugHooks)?
    /// E fix-up G3 — how often ⌘0 / ⌘± reached the Map (2d · 2.1: counted by the controller's keyboard zoom).
    static var debugKeyboardZooms = 0
}

/// What a frame drew: the camera, every orb (id, place in scene coords, drawn scale, on-screen diameter pt, title fade,
/// alpha), the region pills as published, how many nodes carry actions / halos, and the frame's other outputs as a JSON
/// fragment (the card's 8 published values, the hover ring + tag, the haptic nearest, the busy reason, the halos' alpha).
/// 2d · 2.0 — moved out of the scene (was `CorpusPhysicsScene.ProofFrame`), unchanged.
struct MapProofFrame {
    var camera: (x: CGFloat, y: CGFloat, scale: CGFloat)
    var orbs: [(id: String, x: CGFloat, y: CGFloat, scale: CGFloat, diameter: CGFloat, title: CGFloat, alpha: CGFloat)]
    var pills: [(key: String, x: CGFloat, y: CGFloat, alpha: CGFloat)]
    var actions: Int
    var halos: Int
    var extras: String
}

extension CorpusPhysicsScene: MapDebugHooks {
    var hookView: UIView? { view }
    var hookSize: CGSize { size }
}
#endif
