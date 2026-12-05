import UIKit
import QuartzCore

// 2d · stage 2 · 2.1 — the Map's input, shared by whichever renderer draws it: the Mac's queued pointer movement, the
// coast and the spring, a gesture's start and end, scroll pans, zooms around a point, ⌘+ ⌘− ⌘0, the search focus glide,
// the hover decision, and touches / click-drags (`MapTouchTracker`). Moved out of `CorpusPhysicsScene` unchanged: the
// same maths in the same order, on the controller's model. What is the renderer's (the hover ring node, the growing
// pass a pinch runs between frames, the frame rate, waking from rest, the selection ring) goes back to it.

/// What `MapPointerInput` (the trackpad / mouse / hover recognisers on the Map's view) drives.
@MainActor
protocol MapInputTarget: AnyObject {
    func pointerGestureBegan(_ source: MapInputSources)
    func noteMapInput(_ source: MapInputSources)
    func pointerGestureEnded(_ source: MapInputSources, velocity: CGPoint?)
    func pointerPan(by t: CGPoint)
    func pointerZoom(by factor: CGFloat, at viewPoint: CGPoint)
    func pointerHover(at viewPoint: CGPoint?)
    /// The entry orb under a view point (nil off the orbs), for the right-click menu.
    func orbID(atViewPoint viewPoint: CGPoint) -> String?
    func nodeIsPrivate(_ id: String) -> Bool
    /// The Map is at rest or its view is paused (the recorder's probes tell those events apart).
    var inputArrivesPaused: Bool { get }
    /// The camera's scale now (the pinch log).
    var cameraScale: CGFloat { get }
    /// 2d · stage 4 · 4.3 — the right-click's batch menu ("N entries") at a view point, or nil for the entry's own menu
    /// (Cards' selection model on the Map: the mode on, the orb selected and another too). Today: always nil.
    func batchMenu(at viewPoint: CGPoint) -> UIMenu?
}
extension MapInputTarget {
    func batchMenu(at viewPoint: CGPoint) -> UIMenu? { nil }
}

/// The touch / click-drag state (was the scene's): the touches down (view points), the tap candidate, the pinch's last
/// distance, the last tap (double-tap), the gesture's state, and the 100 ms pan samples behind a lift's coast.
struct MapTouchTracker {
    /// Browse ≠ commit: no grace sub-machine — a drag is browse (honeycomb), a clean lift is a tap (commit → card).
    enum GestureState {
        case idle
        case tapCandidate(initialPosition: CGPoint, startTime: TimeInterval)
        case honeycomb(initialPosition: CGPoint, lastPanPosition: CGPoint)
        /// 2d · stage 4 · 4.3 — a box drag (Cards' selection model on the Map, Mac): its start held in WORLD points (a
        /// scroll during the box extends it), the pointer's view point now. Never on the iPhone; never on today's Map.
        case band(startWorld: CGPoint, current: CGPoint)
    }
    var activeTouches: [ObjectIdentifier: CGPoint] = [:]    // screen-space positions
    var tapStartInfo: (screenPoint: CGPoint, time: TimeInterval)?
    var lastPinchDistance: CGFloat?
    var lastTapTime: TimeInterval = 0
    var lastTapLocation: CGPoint = .zero
    var gestureState: GestureState = .idle
    // SB83c: Momentum scrolling on pan release. Samples are screen-space touch positions; velocity is screen px/frame.
    var panSamples: [(time: TimeInterval, position: CGPoint)] = []
    // SB83d: True for any tapCandidate → honeycomb transition (idle navigation OR grace-exit pan).
    var momentumEligible: Bool = false
    /// 2d · stage 4 · 4.2 — the press's modifier keys (⌘ / ⇧), from its events (the new Map passes them; today's scene
    /// does not, so it never sees one). Read by Cards' selection model on the Map (`Config.cardsSelection`).
    var pressModifiers: UIKeyModifierFlags = []

    static let dragThreshold: CGFloat = 10.0
    static let panSampleWindow: TimeInterval = 0.1

    /// A finger (or a click-drag) is panning the Map.
    var isPanning: Bool { if case .honeycomb = gestureState { return true } else { return false } }
}

/// The input's constants (were the scene's).
enum MapInputTuning {
    static let panMultiplier: CGFloat = 1.5
    static let coastFriction: CGFloat = 0.95
    static let coastStopThreshold: CGFloat = 0.5
    static let coastLaunchThreshold: CGFloat = 2.0
    /// View › Zoom In / Zoom Out / Zoom to Fit's glide key.
    static let keyboardZoomKey = "keyboardZoom"
}

extension MapController: MapInputTarget {
    private var panMultiplier: CGFloat { MapInputTuning.panMultiplier }
    private var coastVelocity: CGPoint {
        get { model.camera.coastVelocity }
        set { model.camera.coastVelocity = newValue }
    }
    private func rubberBanded(_ desired: CGPoint) -> CGPoint { model.rubberBanded(desired) }
    private func springCameraInsideBounds() { model.springCameraInsideBounds() }

    // MARK: the frame's input phases (today's order: `update` calls them where the scene ran them)

    /// The frame's start: (Mac) this frame's queued scroll / pinch / drag movement, before anything reads the camera, and
    /// the spring a gesture's end asked for; then a frame gap over `MapModel.glideGapLimit` (the view was paused, the
    /// app was in the background) shifts the running glides instead of advancing them (they carry on from where they
    /// were, as SpriteKit's actions did).
    func beginFrame(now currentTime: TimeInterval, last lastUpdateTime: TimeInterval) {
        #if targetEnvironment(macCatalyst)
        applyPendingCamera()   // Sweep 2b · 2.1 — this frame's scroll / pinch / drag movement, before anything reads the camera
        if model.camera.springDueAfterPending { model.camera.springDueAfterPending = false; springCameraInsideBounds() }
        #endif
        // 2d · stage 1 review fix — a frame gap over `MapModel.glideGapLimit` does not advance the model's glides.
        if lastUpdateTime > 0, currentTime - lastUpdateTime > MapModel.glideGapLimit {
            #if DEBUG
            if !MapModel.debugNoGlideGapSkip { model.skipGlides(by: currentTime - lastUpdateTime) }
            #else
            model.skipGlides(by: currentTime - lastUpdateTime)
            #endif
        }
    }

    /// SB83c: Coast camera with friction. Same pan math as SB83a (`* model.camera.scale`). `frameDT`: this frame's delta
    /// (s, clamped).
    func stepCoast(frameDT: TimeInterval, perTime: Bool = false) {
        guard coastVelocity != .zero else { return }
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — the coast is in pt per 60 Hz frame: at 120 the same flick travels as far in the same time.
        let k = CGFloat(min(max(frameDT * 60, 0.25), 4))
        let travel = k
        #else
        // 2d · stage 7 · 7.2 — `perTime` (New, `-MapPhoneTimeSteps`): k 60 Hz frames' worth, and the distance those frames
        // cover exactly (the velocity decays by coastFriction each 60 Hz frame: Σ f^i over k of them), so a flick's path in
        // time is today's at 60 at any rate. Default: once a frame (today's iPhone).
        let k: CGFloat = perTime ? CGFloat(min(max(frameDT * 60, 0.25), 4)) : 1
        let travel: CGFloat = k == 1 ? 1 : (1 - pow(MapInputTuning.coastFriction, k)) / (1 - MapInputTuning.coastFriction)
        #endif
        let panDx = coastVelocity.x * panMultiplier * travel
        let panDy = coastVelocity.y * panMultiplier * travel
        let desired = CGPoint(x: model.camera.position.x - panDx * model.camera.scale,
                              y: model.camera.position.y + panDy * model.camera.scale)
        // ★ A hard SWIPE escapes during the COAST, not under the finger — clamping only the drag
        // would leave the reported bug unfixed. Compress the same way here, then hand the crossing
        // to the one spring (which zeroes the velocity, so the two never fight).
        model.camera.position = rubberBanded(desired)
        let centre = model.library.panBoundsCentre
        if hypot(desired.x - CGFloat(centre.x), desired.y - CGFloat(centre.y)) > CGFloat(model.library.panBoundsLimit) {
            springCameraInsideBounds()
        } else {
            let f = k == 1 ? MapInputTuning.coastFriction : pow(MapInputTuning.coastFriction, k)
            coastVelocity.x *= f
            coastVelocity.y *= f
            if hypot(coastVelocity.x, coastVelocity.y) < MapInputTuning.coastStopThreshold {
                coastVelocity = .zero
            }
        }
    }

    // MARK: waking

    /// A touch / pointer gesture starts: wake the Map at the full rate THIS event (no wake hitch), stop a keyboard glide
    /// (G3), and hold the Map awake for this source until it ends.
    func wakeMap(_ source: MapInputSources = .touch) {
        renderer?.wakeFromRest(source == .scroll ? "scroll" : source == .pinch ? "pinch" : "touch")
        model.camera.removeTween(MapInputTuning.keyboardZoomKey)   // G3 — a touch takes over from a keyboard glide
        heldInputs.insert(source)
        renderer?.raiseRateForInput()
    }

    /// Sweep 2b · 2.1 — the one input clock: every pointer / touch movement wakes a resting Map and counts as activity
    /// on the next frame (before, only a gesture's START woke it: a scroll held still past the idle delay, then moved,
    /// moved a paused Map until something else woke it).
    func noteMapInput(_ source: MapInputSources) {
        inputSinceLastFrame = true
        if renderer?.restPaused == true { renderer?.wakeFromRest(source == .scroll ? "scroll" : source == .pinch ? "pinch" : "touch") }
    }

    /// The renderer's frame takes the input clock (true once after any input since the last frame).
    func takeInputSinceLastFrame() -> Bool {
        guard inputSinceLastFrame else { return false }
        inputSinceLastFrame = false
        return true
    }

    // MARK: pointer (Mac batch C2: trackpad, mouse, wheel)

    func pointerGestureBegan(_ source: MapInputSources) {
        wakeMap(source)
        coastVelocity = .zero
        model.camera.removeTween(MapPanBounds.springKey)
        model.camera.removeTween(MapInputTuning.keyboardZoomKey)   // G3 — the trackpad takes over from a ⌘0 / ⌘± glide
        if canvasState?.cardedNodeID != nil {   // as a touch pan does: moving the Map clears an open card
            DispatchQueue.main.async { [weak self] in self?.canvasState?.cardedNodeID = nil }
        }
    }

    func pointerGestureEnded(_ source: MapInputSources, velocity: CGPoint? = nil) {
        Perf.probe(.touchFlagCleared, source == .scroll ? 1 : 2)
        heldInputs.remove(source)
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — momentum: the pan recogniser ends when the fingers lift and the trackpad's momentum events
        // never reach it (probe: 0 `.changed` after `.ended`), so a flick stopped dead. Coast from the lift velocity, as a
        // touch pan does (pt / s → pt per 60 Hz frame). The spring (and the coast) wait for this frame's queued movement.
        if let v = velocity, heldInputs.isEmpty {
            let c = CGPoint(x: v.x / 60, y: v.y / 60)
            if hypot(c.x, c.y) >= MapInputTuning.coastLaunchThreshold { coastVelocity = c; Perf.probe(.coastSeeded, Double(hypot(c.x, c.y))) }
        }
        model.camera.springDueAfterPending = true
        #else
        springCameraInsideBounds()
        #endif
    }

    /// Pan by a scroll delta, the same sense and speed as a finger drag.
    func pointerPan(by t: CGPoint) {
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — the camera moves only inside `update`: queue the delta (60–170 scroll events a second become
        // one camera write per frame, and no frame is drawn with a camera the ring and pills haven't seen).
        model.camera.pending.pan.x += t.x; model.camera.pending.pan.y += t.y; model.camera.pending.events += 1
        return
        #else
        Perf.probe(.cameraWriteOutsideUpdate)
        #endif
        let desired = CGPoint(x: model.camera.position.x - t.x * panMultiplier * model.camera.scale,
                              y: model.camera.position.y + t.y * panMultiplier * model.camera.scale)
        model.camera.position = rubberBanded(desired)
    }

    /// Zoom by `factor` (> 1 zooms out) keeping the scene point under `viewPoint` still — around the cursor.
    func pointerZoom(by factor: CGFloat, at viewPoint: CGPoint) {
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — queued like the pan (any pan queued before it is applied first, so the order holds).
        if model.camera.pending.pan != .zero { model.camera.pending.zoomAfterPan = true }
        model.camera.pending.zoom *= factor; model.camera.pending.anchor = viewPoint; model.camera.pending.events += 1
        return
        #else
        Perf.probe(.cameraWriteOutsideUpdate)
        #endif
        applyPointerZoom(by: factor, at: viewPoint)
    }

    private func applyPointerZoom(by factor: CGFloat, at viewPoint: CGPoint) {
        let before = model.camera.viewToWorld(viewPoint)   // 2d · 1.3 — the model's projection (was convertPoint(fromView:))
        model.camera.scale = (model.camera.scale * factor).clamped(to: 0.25...4.0)
        let after = model.camera.viewToWorld(viewPoint)
        model.camera.position = rubberBanded(CGPoint(x: model.camera.position.x + before.x - after.x,
                                                   y: model.camera.position.y + before.y - after.y))
        renderer?.growNow()
    }

    /// Sweep 2b · 2.1 (Mac) — the scroll / pinch / drag movement since the last frame, applied first thing in the frame.
    func applyPendingCamera() {
        let p = model.camera.pending
        guard p.events > 0 else { return }
        model.camera.pending = MapPendingCamera()
        Perf.probe(.pendingCamApplied, Double(p.events))
        func pan() {
            guard p.pan != .zero else { return }
            let desired = CGPoint(x: model.camera.position.x - p.pan.x * panMultiplier * model.camera.scale,
                                  y: model.camera.position.y + p.pan.y * panMultiplier * model.camera.scale)
            model.camera.position = rubberBanded(desired)
        }
        if p.zoomAfterPan || p.zoom == 1 { pan() }
        if p.zoom != 1 { applyPointerZoom(by: p.zoom, at: p.anchor) }
        if !p.zoomAfterPan && p.zoom != 1 { pan() }
    }

    /// View › Zoom In / Zoom Out (around the middle) and Zoom to Fit (the whole library), eased like the other camera
    /// glides.
    func keyboardZoom(_ command: AppCommand) {
        #if DEBUG
        MapHost.debugKeyboardZooms += 1
        #endif
        renderer?.wakeFromRest("keyboardZoom")
        coastVelocity = .zero
        model.camera.removeTween(MapPanBounds.springKey)
        let scale: CGFloat, centre: CGPoint
        switch command {
        case .zoomIn:  scale = model.camera.scale / 1.5; centre = model.camera.position
        case .zoomOut: scale = model.camera.scale * 1.5; centre = model.camera.position
        default:
            let radius = CGFloat(model.library.panBoundsLimit) / CGFloat(MapPanBounds.slack)
            let size = renderer?.viewSize ?? CGSize(width: model.camera.viewSize.x, height: model.camera.viewSize.y)
            scale = radius / max(0.5 * min(size.width, size.height) * 0.92, 1)
            centre = CGPoint(x: model.library.panBoundsCentre.x, y: model.library.panBoundsCentre.y)
        }
        let target = scale.clamped(to: 0.25...4.0)
        // 2d · 1.3 — a model glide (was SKAction.group([scale(to:), move(to:)]), easeInEaseOut, on the camera node)
        model.camera.run(MapTween(key: MapInputTuning.keyboardZoomKey, toCentre: SIMD2(centre.x, centre.y),
                                  toScale: Double(target), duration: 0.3, curve: .easeInEaseOut))
    }

    /// #3 (search-navigates-by-view) — fly the camera to a node's orb WITHOUT the detail-preview treatment: no node
    /// scale-up, no fade, no overlay. The Map consumer of the shared focus request (`requestFocus`). Same 0.38 s ease as
    /// the grid scroll so the four views feel consistent.
    func focusNode(_ nodeID: String) {
        renderer?.wakeFromRest("focusNode")   // R1
        guard let p = model.orbPlace(nodeID) else { return }   // 2d · 1.9 — the model's pushed place (was the sprite's)
        // 2d · 1.3 — a model glide (was an SKAction on the camera node, key "focus")
        model.camera.run(MapTween(key: "focus", toCentre: SIMD2(p.x, p.y), duration: 0.38, curve: .easeInEaseOut))
    }

    /// Hover: the orb under the pointer (none while a finger or click-drag pans). Only a change goes on: the model's
    /// hover, then the renderer's ring and tag (it wakes to draw them). At rest the Map stays paused.
    func pointerHover(at viewPoint: CGPoint?) {
        #if DEBUG
        if MapProofClock.owns && !MapProofClock.hoverDriven { return }   // 2d stage 0 — only the harness's own hover while it runs
        #endif
        if model.config.hoverFollowsCamera {
            hoverPoint = viewPoint
            hoverDecidedCamera = SIMD3(Double(model.camera.position.x), Double(model.camera.position.y), Double(model.camera.scale))
        }
        decideHover(at: viewPoint)
    }

    /// The hover decision: the orb under the pointer (none while a finger or click-drag pans); only a change goes on.
    /// `byCamera`: decided again because the camera moved under a still pointer (2d · stage 3 · 3.8c: not input).
    private func decideHover(at viewPoint: CGPoint?, byCamera: Bool = false) {
        var id: String?
        let dragging = touches.isPanning
        if let viewPoint, !dragging {
            id = model.hitTest(view: viewPoint)   // 2d · 1.8 — the model's hit-test
        }
        guard id != model.hover.id else { return }
        model.setHover(id, tagSize: nil)
        if byCamera { renderer?.hoverChanged(to: id, byCamera: true) } else { renderer?.hoverChanged(to: id) }
    }

    /// 2d · stage 2 fix-ups (`Config.hoverFollowsCamera`; the renderer calls it once a frame, after the camera's last
    /// write and before the hover is drawn): the camera moved under a pointer resting over the Map → decide the hover
    /// again at the same view point (the orb that panned away lets go; the one now under the pointer takes it). Off
    /// (`-MapTodayOldBugs` on Today): returns at once.
    func followHoverWithCamera() {
        guard model.config.hoverFollowsCamera, let p = hoverPoint else { return }
        let cam = SIMD3(Double(model.camera.position.x), Double(model.camera.position.y), Double(model.camera.scale))
        guard cam != hoverDecidedCamera else { return }
        hoverDecidedCamera = cam
        decideHover(at: p, byCamera: true)   // 3.8c — the camera's change, not the user's: the ring follows, no input stamp
    }

    func orbID(atViewPoint viewPoint: CGPoint) -> String? {
        model.hitTest(view: viewPoint)   // 2d · 1.8 — the model's hit-test (through its projection)
    }
    func nodeIsPrivate(_ id: String) -> Bool { model.library.index[id].map { model.library.isPrivate[$0] } == true }   // 2d · 1.2

    var inputArrivesPaused: Bool { (renderer?.restPaused ?? false) || (renderer?.viewPaused ?? false) }
    var cameraScale: CGFloat { model.camera.scale }

    // MARK: touches (a finger on the iPhone; a click-drag on the Mac)

    /// 2d · stage 4 · 4.2 — with the press's modifier keys (the new Map's view: `event?.modifierFlags`).
    func touchesBegan(_ touches: Set<UITouch>, in view: UIView, modifiers: UIKeyModifierFlags) {
        self.touches.pressModifiers = modifiers
        touchesBegan(touches, in: view)
    }
    func touchesEnded(_ touches: Set<UITouch>, in view: UIView, modifiers: UIKeyModifierFlags) {
        self.touches.pressModifiers.formUnion(modifiers)
        touchesEnded(touches, in: view)
    }

    func touchesBegan(_ touches: Set<UITouch>, in view: UIView) {
        Perf.probe(.touchBegan)

        wakeMap()   // Brief AY — restore 120 fps THIS touch, before the gesture moves anything (no wake hitch)

        // SB83c: Touch-down kills momentum unconditionally — every touch, no exceptions.
        coastVelocity = .zero
        self.touches.panSamples.removeAll()
        self.touches.momentumEligible = false

        for touch in touches {
            self.touches.activeTouches[ObjectIdentifier(touch)] = touch.location(in: view)
        }

        if self.touches.activeTouches.count == 1, let touch = touches.first {
            let screenPoint = touch.location(in: view)
            self.touches.tapStartInfo = (screenPoint: screenPoint, time: CACurrentMediaTime())

            // Browse ≠ commit: no grace sub-machine. Every touch-down just starts a
            // tap candidate; a drag promotes to honeycomb (browse), a clean lift
            // taps (commit → card). The card itself is a SwiftUI overlay.
            self.touches.gestureState = .tapCandidate(
                initialPosition: screenPoint,
                startTime: CACurrentMediaTime()
            )
        }

        if self.touches.activeTouches.count >= 2 {
            let pts = Array(self.touches.activeTouches.values)
            self.touches.lastPinchDistance = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
            self.touches.tapStartInfo = nil  // cancel tap if two fingers
            self.touches.gestureState = .idle  // cancel honeycomb
        }
    }

    func touchesMoved(_ touches: Set<UITouch>, in view: UIView) {
        Perf.probe(.touchMoved, renderer?.restPaused == true ? 1 : 0)
        noteMapInput(.touch)

        let touchCount = self.touches.activeTouches.count

        if touchCount == 1, let touch = touches.first {
            let current = touch.location(in: view)
            self.touches.activeTouches[ObjectIdentifier(touch)] = current

            // Honeycomb gesture state machine
            switch self.touches.gestureState {
            case .tapCandidate(let initialPosition, _):
                // Check if drag threshold exceeded
                let dx = current.x - initialPosition.x
                let dy = current.y - initialPosition.y
                let distance = sqrt(dx * dx + dy * dy)

                #if targetEnvironment(macCatalyst)
                // 2d · stage 4 · 4.3 — Cards' box: where a pan would begin, a drag from empty space in the Select mode (or
                // a ⌘ / ⇧-drag from empty space outside it) draws the box instead (`Config.cardsSelection` only).
                if distance > MapTouchTracker.dragThreshold,
                   bandBegins(at: initialPosition, modifiers: self.touches.pressModifiers) {
                    self.touches.gestureState = .band(startWorld: model.camera.viewToWorld(initialPosition), current: current)
                    bandBegan(modifiers: self.touches.pressModifiers)
                    bandMoved()
                    break
                }
                #endif
                if distance > MapTouchTracker.dragThreshold {
                    // Browse = PAN only now (the engagement machine is retired; the
                    // annulus magnifies off camera.position every frame). RE-GRAZE
                    // DISMISS: starting a pan clears any open card.
                    if canvasState?.cardedNodeID != nil {
                        DispatchQueue.main.async { [weak self] in self?.canvasState?.cardedNodeID = nil }
                    }

                    // Transition to pan (honeycomb) mode
                    self.touches.gestureState = .honeycomb(
                        initialPosition: initialPosition,
                        lastPanPosition: current
                    )
                    self.touches.momentumEligible = true   // pan → coast-eligible
                    MapHaptics.prepareGraze()   // warm the browse-tick generator
                }

            case .honeycomb(let initialPosition, let lastPanPosition):
                // Apply pan to camera
                let panDx = (current.x - lastPanPosition.x) * panMultiplier
                let panDy = (current.y - lastPanPosition.y) * panMultiplier

                // Update camera position (inverted: drag right = pan left in scene), rubber-banded
                // past the corpus disc so a pan resists like scrolling past the end of a page.
                #if targetEnvironment(macCatalyst)
                // Sweep 2b · 2.1 — a mouse drag moves the camera inside `update`, as the scroll does.
                _ = (panDx, panDy)
                model.camera.pending.pan.x += current.x - lastPanPosition.x
                model.camera.pending.pan.y += current.y - lastPanPosition.y
                model.camera.pending.events += 1
                #else
                let desired = CGPoint(x: model.camera.position.x - panDx * model.camera.scale,
                                      y: model.camera.position.y + panDy * model.camera.scale)  // y-inverted in SpriteKit
                model.camera.position = rubberBanded(desired)
                #endif

                // SB83c: Sample touch position into the 100ms ring buffer for velocity calc on release.
                let sampleTime = CACurrentMediaTime()
                self.touches.panSamples.append((time: sampleTime, position: current))
                let cutoff = sampleTime - MapTouchTracker.panSampleWindow
                self.touches.panSamples.removeAll(where: { $0.time < cutoff })

                // Update state with new pan position
                self.touches.gestureState = .honeycomb(
                    initialPosition: initialPosition,
                    lastPanPosition: current
                )

            case .band(let startWorld, _):
                self.touches.gestureState = .band(startWorld: startWorld, current: current)
                #if targetEnvironment(macCatalyst)
                bandMoved()
                #endif

            default:
                break
            }

        } else if touchCount >= 2 {
            // Pinch: use stored previous distance, then update positions.
            let prevPinchDist = self.touches.lastPinchDistance
            for touch in touches {
                self.touches.activeTouches[ObjectIdentifier(touch)] = touch.location(in: view)
            }
            let pts = Array(self.touches.activeTouches.values)
            let dist = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
            if let prev = prevPinchDist, prev > 0 {
                // prevDist / currDist > 1 when pinching in → scale up camera (zoom out)
                let factor = prev / dist
                let newScale = (model.camera.scale * factor).clamped(to: 0.25...4.0)
                model.camera.scale = newScale
                renderer?.growNow()   // annulus + zoom ramp live with the pinch
            }
            self.touches.lastPinchDistance = dist
        }
    }

    func touchesEnded(_ touches: Set<UITouch>, in view: UIView) {
        Perf.probe(.touchEnded)

        defer {
            for touch in touches { self.touches.activeTouches.removeValue(forKey: ObjectIdentifier(touch)) }
            if self.touches.activeTouches.isEmpty {
                self.touches.lastPinchDistance = nil
                self.touches.tapStartInfo = nil
                heldInputs.remove(.touch)   // Brief AY — coast (if any) keeps it awake; else it idles after the delay
                Perf.probe(.touchFlagCleared, 3)
            }
        }

        // 2d · stage 4 · 4.3 — a box lifts: its last selection stands, the anchor goes to its first orb (no tap, no coast).
        if case .band = self.touches.gestureState {
            self.touches.gestureState = .idle
            self.touches.pressModifiers = []
            #if targetEnvironment(macCatalyst)
            bandEnded()
            #endif
            return
        }

        // Pan lift: launch momentum/coast from the windowed velocity, then idle.
        // Nothing to disengage — the annulus is persistent (per-frame off
        // camera.position), so nothing snaps back.
        if case .honeycomb(_, _) = self.touches.gestureState {
            let samples = self.touches.panSamples
            if let first = samples.first, let last = samples.last, self.touches.momentumEligible {
                let dt = last.time - first.time
                if dt > 0 {
                    let vxPerFrame = ((last.position.x - first.position.x) / CGFloat(dt)) / 60.0
                    let vyPerFrame = ((last.position.y - first.position.y) / CGFloat(dt)) / 60.0
                    if hypot(vxPerFrame, vyPerFrame) >= MapInputTuning.coastLaunchThreshold {
                        coastVelocity = CGPoint(x: vxPerFrame, y: vyPerFrame)
                    }
                }
            }
            self.touches.panSamples.removeAll()
            self.touches.momentumEligible = false
            self.touches.gestureState = .idle
            // Released past the boundary → spring to it. Runs AFTER the coast launch above, and
            // `springCameraInsideBounds` zeroes `coastVelocity`, so a flick that ends outside springs
            // rather than coasting further out. Inside the disc this is a no-op.
            #if targetEnvironment(macCatalyst)
            model.camera.springDueAfterPending = true   // Sweep 2b · 2.1 — after the drag's queued movement (next update)
            #else
            springCameraInsideBounds()
            #endif
            return
        }

        // Only evaluate tap if this is the last touch lifting
        guard self.touches.activeTouches.count == 1,
              let touch = touches.first,
              let info = self.touches.tapStartInfo else { return }

        let endPoint = touch.location(in: view)
        let duration = CACurrentMediaTime() - info.time
        let dist = hypot(endPoint.x - info.screenPoint.x, endPoint.y - info.screenPoint.y)

        guard duration < 0.3, dist < 14 else { return }

        // Convert screen point to scene coordinates (accounts for camera position + scale)
        let scenePoint = model.camera.viewToWorld(endPoint)   // 2d · 1.3 — the model's projection

        // Check for double-tap (within 0.3s of last tap, within 30pt radius)
        let currentTime = CACurrentMediaTime()
        let timeSinceLastTap = currentTime - self.touches.lastTapTime
        let distFromLastTap = hypot(scenePoint.x - self.touches.lastTapLocation.x,
                                    scenePoint.y - self.touches.lastTapLocation.y)
        let isDoubleTap = timeSinceLastTap < 0.3 && distFromLastTap < 30

        // Update last tap tracking
        self.touches.lastTapTime = currentTime
        self.touches.lastTapLocation = scenePoint

        let modifiers = self.touches.pressModifiers
        self.touches.pressModifiers = []
        tapped(at: scenePoint, isDoubleTap: isDoubleTap, modifiers: modifiers)
    }

    /// A clean tap / click on the Map (scene point): today's rules (an orb opens its card, or toggles in the Select mode;
    /// empty space clears the card), after Cards' selection model when `Config.cardsSelection` (Mac; MapSelect.swift).
    /// 2d · stage 4 · 4.2 — moved out of `touchesEnded` unchanged, so the self-test clicks through the same path.
    func tapped(at scenePoint: CGPoint, isDoubleTap: Bool, modifiers: UIKeyModifierFlags) {
        let hit = model.hitTest(world: scenePoint)   // 2d · 1.8 — the model's hit-test
        tappedOrb(hit, isDoubleTap: isDoubleTap, modifiers: modifiers)
    }

    /// 2d · stage 6 · 6.0 — the tap's rules for a known orb (nil: empty ground), split out of `tapped(at:)` unchanged, so
    /// VoiceOver's activate and the custom actions click THAT orb (an overlapping neighbour can never win a hit-test).
    func tappedOrb(_ hit: String?, isDoubleTap: Bool, modifiers: UIKeyModifierFlags) {
        #if targetEnvironment(macCatalyst)
        if model.config.cardsSelection, selectClick(on: hit, modifiers: modifiers) { return }
        #endif
        if let nodeID = hit {

            // Selection mode: tap toggles, does not commit a card.
            if selection?.isActive == true {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.selection?.toggle(nodeID)
                    let nowPicked = self.selection?.isSelected(nodeID) ?? false
                    self.renderer?.applySelectionOutline(nodeID: nodeID, isSelected: nowPicked)
                }
                return
            }

            // COMMIT: a clean tap on an orb morphs its CARD up. Reassigning while a
            // card is already up is a free NEIGHBOR-HOP (the morph re-points to the
            // new orb — no teardown). Card→detail + X + swipe live in the SwiftUI overlay.
            MapHaptics.commit()   // the set's "firmer grab" tick
            #if DEBUG
            MapHaptics.record("commit", nodeID, 1)   // 2d · stage 4 · 4.5
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.canvasState?.cardedNodeID = nodeID
            }

        } else {
            // Tap on empty canvas
            if isDoubleTap && canvasState?.drilledInto != nil {
                // Double-tap on empty space while drilled in: exit drill-down (preserved)
                DispatchQueue.main.async { [weak self] in
                    self?.canvasState?.drilledInto = nil
                }
            } else if renderer?.legacyZoomActive == true {
                // Single tap: reset zoom (preserved for legacy zoom states)
                renderer?.resetZoom()
            } else {
                // DISMISS: tap empty → clear the card (and any open detail selection).
                DispatchQueue.main.async { [weak self] in
                    self?.canvasState?.cardedNodeID = nil
                    self?.canvasState?.selectedNodeID = nil
                }
            }
        }
    }

    func touchesCancelled(_ touches: Set<UITouch>) {
        #if targetEnvironment(macCatalyst)
        if case .band = self.touches.gestureState { bandEnded() }   // 2d · stage 4 · 4.3 — the box keeps what it caught
        #endif
        for touch in touches { self.touches.activeTouches.removeValue(forKey: ObjectIdentifier(touch)) }
        self.touches.lastPinchDistance = nil
        self.touches.tapStartInfo = nil
        heldInputs.remove(.touch)   // Brief AY
        Perf.probe(.touchFlagCleared, 4)
        self.touches.gestureState = .idle   // nothing to disengage — the annulus is per-frame
        springCameraInsideBounds()   // same spring as a normal release
    }
}

private extension Comparable {
    /// The scene's clamp (its own copy is file-private there).
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
