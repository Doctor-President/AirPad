#if DEBUG
import UIKit
import QuartzCore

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

    /// 2d · stage 4 · 4.0 — every ring the Map draws (selection, focus, halo, ripple), in view points, read-only: Today
    /// from its SKShapeNodes through their node transforms (scale and alpha cascaded from the orb sprite), New from its
    /// ring instances on the orbs as uploaded. Rows of `-MapRingsSelfTest`.
    func debugRings() -> [MapRingReading]
}

/// 2d · stage 4 · 4.0 — one ring as drawn: kind (selection | focus | halo | ripple), its orb (nil: a world ring), centre,
/// radius and stroke width (view pt), straight rgba with the alpha it is drawn at.
struct MapRingReading {
    var kind: String
    var id: String?
    var centre: CGPoint
    var radius: CGFloat
    var width: CGFloat
    var rgba: SIMD4<Float>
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
// MARK: - 2d · stage 2 fix-ups — the real-event hook reader (DEBUG only; was the day window's injected scratch reader)

/// Reads the Map's hooks (`MapHost.debugCurrent`) for a real-event window, so no DYLD injection is needed. Installed by the
/// launch argument `-MapHookReader YES`; then driven by Darwin notifications (`notifyutil -p <name>`):
///   com.airpad.mapreader.dump        one JSON line: camera, size, the view's screen origin (Mac), rest, hover, ring, tag,
///                                    card, pan bounds, the new Map's ticks / presents / rest reason / pills
///   com.airpad.mapreader.orbs        the 40 orbs nearest the view's centre: view pt, screen pt, on-screen radius, title fade
///   com.airpad.mapreader.trace.on    sample every 1/120 s (`-MapHookReaderHz <n>` changes it) until …
///   com.airpad.mapreader.trace.off   … then the samples are written
/// Output: JSON lines in `<the app's container>/tmp/mapreader.log` (the injected reader's file and format, extended).
@MainActor
final class MapHookReader {
    static let shared = MapHookReader()
    private var fh: FileHandle?
    private var timer: Timer?
    private var traceLines: [String] = []
    private(set) var path = ""

    func install() {
        guard fh == nil else { return }
        path = NSTemporaryDirectory() + "mapreader.log"
        FileManager.default.createFile(atPath: path, contents: nil)
        fh = FileHandle(forWritingAtPath: path)
        log("{\"ev\":\"start\",\"pid\":\(getpid())}")
        let c = CFNotificationCenterGetDarwinNotifyCenter()
        for n in ["dump", "orbs", "trace.on", "trace.off"] {
            CFNotificationCenterAddObserver(c, nil, { _, _, name, _, _ in
                let s = (name?.rawValue as String?) ?? ""
                DispatchQueue.main.async { MainActor.assumeIsolated { MapHookReader.shared.handle(s) } }
            }, ("com.airpad.mapreader." + n) as CFString, nil, .deliverImmediately)
        }
        // 2d · stage 7 · 7.5 — `-MapHapticsRecord YES`: the haptics recorder (4.5) on from launch; each dump lists it so far
        if UserDefaults.standard.bool(forKey: "MapHapticsRecord") { MapHaptics.recording = [] }
        NSLog("[MapHookReader] installed → %@", path)
    }
    private func log(_ s: String) { fh?.write(Data((s + "\n").utf8)) }
    func handle(_ name: String) {
        switch name {
        case "com.airpad.mapreader.dump": log(dump())
        case "com.airpad.mapreader.orbs": orbs()
        case "com.airpad.mapreader.trace.on":
            traceLines.removeAll(); timer?.invalidate()
            let hz = max(1, UserDefaults.standard.integer(forKey: "MapHookReaderHz") > 0 ? UserDefaults.standard.integer(forKey: "MapHookReaderHz") : 120)
            let t = Timer(timeInterval: 1.0 / Double(hz), repeats: true) { _ in MainActor.assumeIsolated { MapHookReader.shared.sample() } }
            RunLoop.main.add(t, forMode: .common); timer = t
            log("{\"ev\":\"trace.on\",\"ms\":\(ms()),\"hz\":\(hz)}")
        case "com.airpad.mapreader.trace.off":
            timer?.invalidate(); timer = nil
            for l in traceLines { log(l) }
            log("{\"ev\":\"trace.off\",\"ms\":\(ms()),\"n\":\(traceLines.count)}"); traceLines.removeAll()
        default: break
        }
    }
    private func ms() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
    private func f(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }
    private func pt(_ p: CGPoint?) -> String { p.map { "[\(f($0.x)),\(f($0.y))]" } ?? "null" }
    private func q(_ s: String?) -> String {
        s.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" } ?? "null"
    }
    private func controller(_ h: any MapDebugHooks) -> MapController? {
        (h as? MapMetalView)?.controller ?? (h as? CorpusPhysicsScene)?.controller
    }
    /// The view's top-left in global screen points (top-left origin), through the NSWindow (Mac); nil on the iPhone.
    private func screenOrigin(_ view: UIView) -> CGPoint? {
        #if targetEnvironment(macCatalyst)
        guard let w = view.window,
              let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject,
              let wins = app.value(forKey: "windows") as? [NSObject],
              let ns = wins.first(where: { ($0.value(forKey: "isVisible") as? NSNumber)?.boolValue == true && String(describing: type(of: $0)).contains("UINSWindow") })
        else { return nil }
        let inWin = view.convert(CGPoint.zero, to: w)
        let content = (ns.value(forKey: "contentView") as? NSObject)?.value(forKey: "frame") as? CGRect ?? .zero
        let frame = ns.value(forKey: "frame") as? CGRect ?? .zero
        let primary = ((NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "screens") as? [NSObject])?.first?.value(forKey: "frame") as? CGRect ?? .zero
        let screenY = frame.origin.y + content.height - inWin.y
        return CGPoint(x: frame.origin.x + inWin.x, y: primary.height - screenY)
        #else
        return nil
        #endif
    }
    func dump() -> String {
        guard let h = MapHost.debugCurrent else {
            return "{\"ev\":\"dump\",\"ms\":\(ms()),\"map\":null,\"choice\":\"\(MapRendererSwitch.shared.choice)\"}"
        }
        let cam = h.debugCamera
        var s = "{\"ev\":\"dump\",\"ms\":\(ms()),\"map\":\"\(type(of: h))\",\"choice\":\"\(MapRendererSwitch.shared.choice)\""
        s += ",\"cam\":[\(f(cam.position.x)),\(f(cam.position.y)),\(String(format: "%.5f", Double(cam.scale)))]"
        s += ",\"size\":[\(f(h.hookSize.width)),\(f(h.hookSize.height))]"
        if let v = h.hookView { s += ",\"origin\":\(pt(screenOrigin(v)))" }
        s += ",\"rest\":\(q(h.debugRestLine)),\"paused\":\(h.debugRestPaused)"
        s += ",\"hover\":\(q(h.debugHoveredOrbID)),\"hoverTitle\":\(q(h.debugHoverTitle))"
        if let o = h.debugHoverOverlay {
            s += ",\"ring\":[\(f(o.ringCentre.x)),\(f(o.ringCentre.y)),\(f(o.ringRadius))],\"orbD\":\(f(o.orbDiameter))"
            if let l = o.label { s += ",\"label\":[\(f(l.midX)),\(f(l.midY)),\(f(l.width)),\(f(l.height))]" }
        }
        let b = h.proofPanBounds
        s += ",\"bounds\":[\(f(b.centre.x)),\(f(b.centre.y)),\(f(b.limit))]"
        if let cs = controller(h)?.canvasState {
            s += ",\"carded\":\(q(cs.cardedNodeID)),\"mapAtRest\":\(cs.mapAtRest)"
            s += ",\"mapCardPicture\":\"\(cs.focalPicture != nil ? "goodFlow" : "today")\""   // 2d · amend k · k.5 — window H7
            if let v = h as? MapMetalView, let p = v.debugCardPicture {
                s += ",\"cardPic\":{\"id\":\(q(p.id)),\"landedMs\":\(p.landedMs.map { String(format: "%.1f", $0) } ?? "null"),\"landedBeforeMorph\":\(p.beforeMorph.map { "\($0)" } ?? "null")}"
            }
            if let t = cs.hoverTag { s += ",\"tag\":{\"id\":\(q(t.id)),\"c\":\(pt(t.centre))}" } else { s += ",\"tag\":null" }
        }
        // 2d · stage 7 · 7.5 — the selection (the chrome's Select mode) and the haptics recorded so far (-MapHapticsRecord)
        if let sel = controller(h)?.selection {
            s += ",\"selActive\":\(sel.isActive),\"sel\":[\(sel.selected.sorted().map { q($0) }.joined(separator: ","))]"
        }
        if let rec = MapHaptics.recording {
            s += ",\"haptics\":[\(rec.map { "[\(q($0.kind)),\(q($0.id)),\(String(format: "%.2f", Double($0.intensity)))]" }.joined(separator: ","))]"
        }
        if let id = h.debugHoveredOrbID, let i = h.model.library.index[id] {
            s += ",\"hoverFade\":\(h.model.orbs.titleFade[i].map { String(format: "%.3f", $0) } ?? "null"),\"hoverOrbPt\":\(pt(h.debugOrbViewPoint(id)))"
        }
        if let v = h as? MapMetalView {
            s += ",\"fbOnly\":\((v.layer as? CAMetalLayer)?.framebufferOnly ?? false),\"pills\":\(v.renderer.pills.count)"
            s += ",\"ticks\":\(v.ticks),\"presents\":\(v.presents),\"restReason\":\(q(v.restReason)),\"viewPaused\":\(v.viewPaused),\"sceneHidden\":\(v.sceneHidden)"
        }
        return s + "}"
    }
    func orbs() {
        guard let h = MapHost.debugCurrent, let v = h.hookView else { log("{\"ev\":\"orbs\",\"map\":null}"); return }
        let o = screenOrigin(v) ?? .zero
        let mid = CGPoint(x: h.hookSize.width / 2, y: h.hookSize.height / 2)
        let titled = Set(h.debugTitledOrbIDs)
        var rows: [(String, CGPoint, CGFloat, Double)] = []
        for id in h.debugOrbIDs {
            guard let (p, r) = h.debugOrbCircle(id) else { continue }
            let fade = h.model.library.index[id].flatMap { h.model.orbs.titleFade[$0] } ?? -1
            rows.append((id, p, r, fade))
        }
        rows.sort { hypot($0.1.x - mid.x, $0.1.y - mid.y) < hypot($1.1.x - mid.x, $1.1.y - mid.y) }
        log("{\"ev\":\"orbs\",\"ms\":\(ms()),\"n\":\(rows.count),\"origin\":\(pt(o))}")
        for (id, p, r, fade) in rows.prefix(40) {
            log("{\"ev\":\"orb\",\"id\":\(q(id)),\"v\":\(pt(p)),\"s\":\(pt(CGPoint(x: o.x + p.x, y: o.y + p.y))),\"r\":\(f(r)),\"fade\":\(String(format: "%.3f", fade)),\"titled\":\(titled.contains(id))}")
        }
    }
    func sample() {
        guard let h = MapHost.debugCurrent else { return }
        let cam = h.debugCamera
        var s = "{\"ev\":\"tr\",\"ms\":\(ms()),\"t\":\(String(format: "%.4f", CACurrentMediaTime())),\"cam\":[\(f(cam.position.x)),\(f(cam.position.y)),\(String(format: "%.5f", Double(cam.scale)))],\"hover\":\(q(h.debugHoveredOrbID))"
        if let o = h.debugHoverOverlay { s += ",\"ring\":\(pt(o.ringCentre))" }
        if let id = h.debugHoveredOrbID { s += ",\"orb\":\(pt(h.debugOrbViewPoint(id)))" }
        if let cs = controller(h)?.canvasState {
            if let t = cs.hoverTag { s += ",\"tag\":\(pt(t.centre))" }
            s += ",\"carded\":\(q(cs.cardedNodeID)),\"pic\":\(cs.focalPicture != nil ? 1 : 0)"   // k.5
            if cs.focalPicture.map({ GoodFlowStillCache.shared.result($0.key) != nil }) == true { s += ",\"picLanded\":1" }
        }
        if let v = h as? MapMetalView {
            s += ",\"ticks\":\(v.ticks),\"presents\":\(v.presents),\"paused\":\(v.restPaused),\"pills\":\(v.renderer.pills.count)"
        }
        traceLines.append(s + "}")
    }
}
#endif
