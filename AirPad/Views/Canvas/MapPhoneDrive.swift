#if (DEBUG || PANBENCH) && !targetEnvironment(macCatalyst)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import QuartzCore
import Darwin

/// 2d · stage 7 · 7.4 — the phone driver: one scripted motion for either Map (design `stage7-design.md` §2e).
///
/// `-MapPhoneDrive <case>[,<case>…]` runs the cases in order on the Map on screen (Today or New), with no hook in either
/// renderer: it runs on its OWN `CADisplayLink` and writes the camera between the Map's frames through the controller's
/// iPhone input path, the way a finger's touch moves arrive between link ticks (`MapInput.swift` `touchesBegan / Moved /
/// Ended`, replayed step for step: the drag threshold, the immediate camera write, the 100 ms velocity window and the coast
/// seeded at release, the spring, `heldInputs`; the two-finger pinch's scale step + `growNow`; taps through `tappedOrb`).
/// Cases:
///   seed    wait until the Map has orbs and the process CPU stays under 15 % for 10 s (at most 90 s)
///   rest    waits until no newcomer halo is live (≤ `-MapPhoneDriveHaloWait`, default 330 s), then 10 s untouched (the
///           driver's link is stopped)
///   fill    pan across the library in rows at the reading zoom (`-MapPhoneDriveZoom`, × the start scale, default 0.6)
///   cool    wait until the thermal state is nominal (≤ `-MapPhoneDriveCoolMax` s, default 120): the heat run's start
///   cards   10 card opens on revealed orbs (nearest the centre first), each closed as the card's own swipe-down closes it,
///           with a slow pan (no coast) to a fresh area between opens
///   flicks  8 flicks R L U D R L U D × `-MapPhoneDriveRepeat` (default 1): 0.22 s drag at `-MapPhoneDriveSpeed` pt/s
///           (default 2600, the PanBench numbers), release into the coast, 1.4 s to settle
///   pinch   in to titles (× 0.4) and out again × `-MapPhoneDriveRepeat`
///   mix     flicks + pinch alternating for `-MapPhoneDriveSeconds` s (default 40)
/// Marks (`Perf.mark`, the recorder is switched on if it is not): `phone-<case>-start` / `-end`, one per flick / pinch / card,
/// each with the footprint (MB), the thermal state, the regime (wells drawing or not) and, per flick, the camera's move.
/// At the end: the whole session saved (`-PerfRecorderSeconds`, default 330) and one JSON line per case + a final
/// `{"status":"DONE","recording":…}` line appended to `Caches/phone-drive.json` (the run script polls it).
/// `-MapPhoneDriveWatch YES` (with or without a drive): logs `[PhoneDrive] settle …` each time the camera comes to rest after
/// moving (the same reader for the driver's flicks and for real touches: the driver = finger check, 7.4).
@MainActor
final class MapPhoneDrive: NSObject {
    static let shared = MapPhoneDrive()
    private static var controllers: [WeakController] = []
    private struct WeakController { weak var c: MapController? }
    private static var started = false

    /// Called from `MapController.init` (every Map the app makes; the one in a window is the one driven).
    static func register(_ c: MapController) {
        controllers.removeAll { $0.c == nil }
        controllers.append(WeakController(c: c))
        guard !started else { return }
        let drive = UserDefaults.standard.string(forKey: "MapPhoneDrive")
        let watch = UserDefaults.standard.bool(forKey: "MapPhoneDriveWatch")
        guard drive != nil || watch else { return }
        started = true
        Task { @MainActor in shared.start(cases: drive?.split(separator: ",").map(String.init) ?? [], watch: watch) }
    }

    // MARK: the Map on screen

    private var controller: MapController? {
        Self.controllers.compactMap(\.c).first { c in
            if let v = c.metalView { return v.window != nil }
            if let s = c.scene { return s.view?.window != nil }
            return false
        }
    }
    private var mapName: String { controller.map { $0.metalView != nil ? "new" : "today" } ?? "none" }
    private var viewSize: CGSize { controller?.renderer?.viewSize ?? .zero }

    // MARK: the link (the driver's own) and the motion it steps

    private var link: CADisplayLink?
    private var motion: ((Double) -> Bool)?
    private var motionT0 = 0.0
    private var motionDone: CheckedContinuation<Void, Never>?
    private var watch = false
    private var watchState = (moving: false, still: 0.0, from: CGPoint.zero, n: 0, last: CGPoint.zero, lastScale: CGFloat(0))

    private func ensureLink() {
        guard link == nil else { link?.isPaused = false; return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let m = motion {
            // 7.5 — the motion's clock is the link's own timestamp (the frame's vsync), not the callback's arrival (which
            // jitters ~1–2 ms): a finger's moves arrive on the digitizer's regular grid (observed: XCUITest's stream steps
            // 16.7 ms ± 0.3 on the Sim)
            if !m(l.timestamp - motionT0) { motion = nil; let k = motionDone; motionDone = nil; k?.resume() }
        }
        observeCard()
        if watch { stepWatch(now) }
        if motion == nil && !watch && cardWatch == nil { l.isPaused = true }
    }
    /// Run `m` once per link tick (argument: seconds since it began) until it returns false.
    private func run(_ m: @escaping (Double) -> Bool) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            motionDone = k; motionT0 = CACurrentMediaTime(); motion = m; ensureLink()
        }
    }
    private func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(s, 0) * 1e9)) }

    // MARK: the finger (MapInput.swift's iPhone touch path, step for step)

    private struct Finger {
        var start = CGPoint.zero, last = CGPoint.zero
        var panning = false
        var samples: [(t: Double, p: CGPoint)] = []
    }
    private var finger = Finger()

    /// touchesBegan: wake at the full rate this event, kill the coast, start a tap candidate.
    private func touchDown(at p: CGPoint) {
        guard let c = controller else { return }
        Perf.probe(.touchBegan)
        c.wakeMap()
        c.model.camera.coastVelocity = .zero
        finger = Finger(start: p, last: p)
        liftCam0 = c.model.camera.position
    }
    /// touchesMoved (one finger): the drag threshold, then the immediate camera write (rubber-banded) and the 100 ms samples.
    private func touchMove(to p: CGPoint, at fingerTime: Double? = nil) {
        guard let c = controller else { return }
        Perf.probe(.touchMoved, c.renderer?.restPaused == true ? 1 : 0)
        c.noteMapInput(.touch)
        if !finger.panning {
            guard hypot(p.x - finger.start.x, p.y - finger.start.y) > MapTouchTracker.dragThreshold else { return }
            if c.canvasState?.cardedNodeID != nil { DispatchQueue.main.async { c.canvasState?.cardedNodeID = nil } }
            finger.panning = true; finger.last = p
            MapHaptics.prepareGraze()
            return
        }
        let k = MapInputTuning.panMultiplier, cam = c.model.camera
        let desired = CGPoint(x: cam.position.x - (p.x - finger.last.x) * k * cam.scale,
                              y: cam.position.y + (p.y - finger.last.y) * k * cam.scale)
        c.model.camera.position = c.model.rubberBanded(desired)
        let t = fingerTime ?? CACurrentMediaTime()   // the finger's own clock (a drag's moves are placed on it)
        if watch { liftStream.append((CACurrentMediaTime(), t, p)) }
        finger.samples.append((t, p)); finger.samples.removeAll { $0.t < t - MapTouchTracker.panSampleWindow }
        finger.last = p
    }
    /// touchesEnded: a pan lifts → the coast from the windowed velocity (pt per 60 Hz frame), then the spring.
    private func touchUp() {
        guard let c = controller else { return }
        Perf.probe(.touchEnded)
        if finger.panning, let a = finger.samples.first, let b = finger.samples.last, b.t > a.t {
            let v = CGPoint(x: (b.p.x - a.p.x) / CGFloat(b.t - a.t) / 60, y: (b.p.y - a.p.y) / CGFloat(b.t - a.t) / 60)
            if hypot(v.x, v.y) >= MapInputTuning.coastLaunchThreshold { c.model.camera.coastVelocity = v }
            if watch { logLift(src: "driver", c: c, cam0: liftCam0, camLift: c.model.camera.position, v: c.model.camera.coastVelocity,
                               coastFrames: 0, samples: finger.samples.map { ($0.t, $0.p) }, stream: liftStream) }
            c.model.springCameraInsideBounds()
        }
        liftStream.removeAll()
        finger = Finger()
        c.heldInputs.remove(.touch)
        Perf.probe(.touchFlagCleared, 3)
    }

    /// One drag: down at `from`, move along `dir` at `speed` pt/s for `seconds` (one move per link tick, as a finger's moves
    /// arrive), then up. `easeOut`: the finger slows to a stop over its last 0.15 s (no coast). `path` (7.5): instead of the
    /// speed, a recorded motion replayed on its own clock: (time since its first move, the finger's distance along `dir`)
    /// per move, e.g. XCUITest's delivered stream read by the lift reader (`-MapPhoneDrivePath "ms:pt,ms:pt,…"`).
    /// 7.5 — the down is made ON a link tick and the moves follow on the link's grid from it (as a digitizer's events follow
    /// a press): before, the down came between ticks, so where the first move crossed the 10 pt threshold (the part of a
    /// drag that never moves the camera) depended on that phase, and the drag phase scattered 399–452 pt for one motion.
    private func drag(from: CGPoint, dir: CGPoint, speed: Double, seconds: Double, easeOut: Bool = false,
                      path: [(t: Double, d: Double)]? = nil) async {
        var downT: Double?, pathT0: Double?, k = 0
        await run { [weak self] t in
            guard let self else { return false }
            guard let t0 = downT else { self.touchDown(at: from); downT = t; return true }
            let e = t - t0
            var u = min(e, seconds), d: Double
            if let path {
                // the recorded moves due by now (its first move on the first tick after the down); the latest one is sent, as
                // a coalesced delivery would, stamped with its own recorded time (position and time agree on a late tick)
                if pathT0 == nil { pathT0 = e }
                let due = path.lastIndex { $0.t <= e - pathT0! + 0.004 } ?? 0
                guard due + 1 > k else { return true }
                k = due + 1; d = path[due].d; u = pathT0! + path[due].t
            } else {
                d = speed * u   // the last tick lands the finger at the drag's end, at the drag's own end time
                if easeOut, u > seconds - 0.15 {   // distance under a linear slow-down over the last 0.15 s
                    let a = seconds - 0.15, x = u - a
                    d = speed * a + speed * (x - x * x / (2 * 0.15))
                }
            }
            self.touchMove(to: CGPoint(x: from.x + dir.x * CGFloat(d), y: from.y + dir.y * CGFloat(d)), at: self.motionT0 + t0 + u)
            return path.map { k < $0.count } ?? (e < seconds)
        }
        touchUp()
    }

    /// Two fingers: the camera's scale × `factor` over `seconds` (the pinch's `prev / dist` steps), then up.
    private func pinch(to factor: Double, seconds: Double) async {
        guard let c = controller else { return }
        Perf.probe(.touchBegan); c.wakeMap(); c.model.camera.coastVelocity = .zero
        let d0 = 200.0, d1 = d0 / factor   // finger distance: scale × prev/dist
        var prev = d0
        await run { [weak self] t in
            guard let self, let c = self.controller else { return false }
            let u = max(0, min(t / seconds, 1))   // the first tick's vsync can precede the motion's start
            let dist = d0 + (d1 - d0) * u
            Perf.probe(.touchMoved, c.renderer?.restPaused == true ? 1 : 0)
            c.noteMapInput(.touch)
            c.model.camera.scale = (c.model.camera.scale * CGFloat(prev / dist)).clamped(lo: 0.25, hi: 4.0)
            c.renderer?.growNow()
            prev = dist
            return u < 1
        }
        Perf.probe(.touchEnded); c.heldInputs.remove(.touch); Perf.probe(.touchFlagCleared, 3)
    }

    /// A clean tap on orb `id` (touchesBegan → touchesEnded → `tappedOrb`).
    private func tap(_ id: String) async {
        guard let c = controller, let i = c.model.library.index[id] else { return }
        let p = c.model.camera.worldToView(c.model.orbs.placePoint(i))
        touchDown(at: p)
        await wait(0.06)
        Perf.probe(.touchEnded)
        c.tappedOrb(id, isDoubleTap: false, modifiers: [])
        finger = Finger(); c.heldInputs.remove(.touch); Perf.probe(.touchFlagCleared, 3)
    }

    // MARK: rows

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t(); var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    private static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    private static var thermal: Int { ProcessInfo.processInfo.thermalState.rawValue }
    /// Wells drawing (the regime `MapAdaptiveRate` keeps apart): the switch on and any title showing (zoomed fully out every
    /// weight is 0, so the wells draw nothing).
    private var regime: Int {
        guard MapWells.active, let c = controller else { return 0 }
        return c.model.orbs.titleFade.contains { ($0 ?? 0) > 0 } ? 1 : 0
    }
    private var newTicks: Int { controller?.metalView?.ticks ?? -1 }
    private func vitals() -> String {
        String(format: "fp=%.1f th=%ld rg=%ld tk=%ld", Self.footprintMB(), Self.thermal, regime, newTicks)
    }
    private func mark(_ s: String) { Perf.mark(s + " " + vitals()); NSLog("[PhoneDrive] %@ %@", s, vitals()) }

    // MARK: the cards' picture row (amend k's rule: the picture landed by the card's first morph frame), observed on the
    // driver's own ticks from the SwiftUI bridge (`CanvasState`) and the still cache — no renderer hook

    private var cardWatch: (id: String, sawPicture: Bool, landedAtMorph: Bool?)?
    private func observeCard() {
        guard var w = cardWatch, let cs = controller?.canvasState else { return }
        if let p = cs.focalPicture, p.id == w.id {
            w.sawPicture = true
            if w.landedAtMorph == nil, cs.focalMorph > 0 { w.landedAtMorph = GoodFlowStillCache.shared.result(p.key) != nil }
        } else if w.landedAtMorph == nil, cs.focalMorph > 0, !w.sawPicture {
            w.landedAtMorph = nil   // no picture decided (Flat, Today, a photo entry): not counted
        }
        cardWatch = w
    }

    // MARK: the watch (the driver = finger check): the camera at rest after a move

    private func stepWatch(_ now: Double) {
        guard let c = controller else { return }
        installLiftObserver(c)
        let p = c.model.camera.position, s = c.model.camera.scale
        if watchState.lastScale == 0 { watchState.last = p; watchState.lastScale = s; return }   // the first sample: no move yet
        let moved = hypot(p.x - watchState.last.x, p.y - watchState.last.y) > 0.001 || abs(s - watchState.lastScale) > 1e-6
        if moved {
            if !watchState.moving { watchState.moving = true; watchState.from = watchState.last }
            watchState.still = now
        } else if watchState.moving, now - watchState.still > 0.5 {
            watchState.moving = false; watchState.n += 1
            NSLog("[PhoneDrive] settle %ld map=%@ moved=(%.2f,%.2f) cam=(%.2f,%.2f) scale=%.4f", watchState.n, mapName,
                  p.x - watchState.from.x, p.y - watchState.from.y, p.x, p.y, s)
        }
        watchState.last = p; watchState.lastScale = s
    }

    // MARK: the lift reading (7.5, the driver = finger follow-up): for every one-finger pan, the drag phase (the camera at the
    // press → the camera at the lift, before any coast frame) and the release velocity the SHARED input path seeded
    // (`coastVelocity` read right after `touchesEnded` ran), with the samples it held at the lift. A real touch is read by a
    // passive recogniser on the Map's window (it never recognises, cancels or delays a touch: UIKit hands it each touch
    // phase before the Map's view gets the same one); the driver logs the same line from its own `touchUp`.

    private var liftCam0 = CGPoint.zero
    private var liftStream: [(deliver: Double, t: Double, p: CGPoint)] = []
    private var liftN = 0
    private weak var liftObserverWindow: UIWindow?

    private func installLiftObserver(_ c: MapController) {
        guard let v = c.metalView ?? c.scene?.view, let w = v.window, liftObserverWindow !== w else { return }
        let r = LiftObserver(target: nil, action: nil)
        r.cancelsTouchesInView = false; r.delaysTouchesBegan = false; r.delaysTouchesEnded = false
        r.onBegan = { [weak self] in
            guard let self, let c = self.controller else { return }
            self.liftCam0 = c.model.camera.position; self.liftStream.removeAll()
        }
        r.onMoved = { [weak self] touch in
            guard let self, let c = self.controller, let mv = c.metalView ?? c.scene?.view else { return }
            self.liftStream.append((CACurrentMediaTime(), touch.timestamp, touch.location(in: mv)))
        }
        r.onEnded = { [weak self] in
            guard let self, let c = self.controller, c.touches.isPanning else { self?.liftStream.removeAll(); return }
            // the Map's view gets this same touchesEnded right after this recogniser: the camera now is the drag's end
            let cam0 = self.liftCam0, camLift = c.model.camera.position
            let samples = c.touches.panSamples.map { ($0.time, $0.position) }, stream = self.liftStream
            self.liftStream.removeAll()
            DispatchQueue.main.async { [weak self] in
                guard let self, let c = self.controller else { return }
                // a Map frame between the lift and this read would have stepped the coast once (moved the camera, × friction)
                let p = c.model.camera.position, moved = hypot(p.x - camLift.x, p.y - camLift.y) > 0.0001
                let f = MapInputTuning.coastFriction, v = c.model.camera.coastVelocity
                self.logLift(src: "touch", c: c, cam0: cam0, camLift: camLift, v: moved ? CGPoint(x: v.x / f, y: v.y / f) : v,
                             coastFrames: moved ? 1 : 0, samples: samples, stream: stream)
            }
        }
        w.addGestureRecognizer(r)
        liftObserverWindow = w
        NSLog("[PhoneDrive] lift observer on %@", mapName)
    }

    private func logLift(src: String, c: MapController, cam0: CGPoint, camLift: CGPoint, v: CGPoint, coastFrames: Int,
                         samples: [(Double, CGPoint)], stream: [(deliver: Double, t: Double, p: CGPoint)]) {
        liftN += 1
        let s = c.model.camera.scale
        let win = (samples.last?.0 ?? 0) - (samples.first?.0 ?? 0)
        // the stream as delivered: per move, ms since the first move by the delivery clock and by the touch's own clock, pt
        let d0 = stream.first?.deliver ?? 0, t0 = stream.first?.t ?? 0
        let st = stream.map { String(format: "%.1f/%.1f/%.1f,%.1f", ($0.deliver - d0) * 1000, ($0.t - t0) * 1000, $0.p.x, $0.p.y) }.joined(separator: " ")
        let ss = samples.map { String(format: "%.1f:%.1f,%.1f", ($0.0 - (samples.first?.0 ?? 0)) * 1000, $0.1.x, $0.1.y) }.joined(separator: " ")
        let head = String(format: "lift %ld src=%@ map=%@ drag=(%.2f,%.2f) v=(%.3f,%.3f) speed=%.1f coastFrames=%ld scale=%.4f samples=%ld window=%.1fms",
                          liftN, src, mapName, camLift.x - cam0.x, camLift.y - cam0.y, v.x, v.y, hypot(v.x, v.y) * 60, coastFrames, s,
                          samples.count, win * 1000)
        NSLog("[PhoneDrive] %@", head)
        // the whole line (with the samples and the stream) in Caches/phone-lift.txt: the unified log cuts long lines
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let line = head + " | samples " + ss + " | stream " + st + "\n", url = dir.appendingPathComponent("phone-lift.txt")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    // MARK: the run

    private var lines: [String] = []
    private var home: (p: CGPoint, s: CGFloat)?

    private func start(cases: [String], watch: Bool) {
        self.watch = watch
        if watch { ensureLink(); NSLog("[PhoneDrive] watch on") }
        guard !cases.isEmpty else { return }
        #if DEBUG || DEVSWITCHES
        if !PerfRecorder.on { PerfRecorder.shared.start() }
        #endif
        UIDevice.current.isBatteryMonitoringEnabled = true
        Task { @MainActor in
            // the Map on screen with its library
            for _ in 0..<360 where controller == nil || (controller?.model.library.count ?? 0) == 0 { await wait(0.25) }
            let d = UIDevice.current
            let header: [String: Any] = ["status": "START", "map": mapName, "cases": cases, "orbs": controller?.model.library.count ?? 0,
                                         "battery": d.batteryLevel, "batteryState": d.batteryState.rawValue, "thermal": Self.thermal,
                                         "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled, "fp": Self.footprintMB(),
                                         "view": [Double(viewSize.width), Double(viewSize.height)], "maxFPS": UIScreen.main.maximumFramesPerSecond]
            append(header)
            mark("phone-drive bat=\(Int(d.batteryLevel * 100)) batState=\(d.batteryState.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0)")
            for name in cases {
                let t0 = CACurrentMediaTime(), fp0 = Self.footprintMB(), tk0 = newTicks
                mark("phone-\(name)-start")
                var row: [String: Any] = [:]
                switch name {
                case "seed": row = await seed()
                case "cool": row = await cool()
                case "rest": row = await rest()
                case "fill": row = await fill()
                case "cards": row = await cards()
                case "flicks": row = await flicks(repeatCount: Self.int("MapPhoneDriveRepeat", 1))
                case "pinch": row = await pinches(repeatCount: Self.int("MapPhoneDriveRepeat", 1))
                case "mix": row = await mix(seconds: Double(Self.int("MapPhoneDriveSeconds", 40)))
                default: row = ["error": "unknown case"]
                }
                mark("phone-\(name)-end")
                row["case"] = name; row["status"] = "DONE"; row["seconds"] = round((CACurrentMediaTime() - t0) * 100) / 100
                row["fpStart"] = fp0; row["fpEnd"] = Self.footprintMB(); row["thermal"] = Self.thermal
                if tk0 >= 0 { row["newTicks"] = newTicks - tk0 }
                append(row)
                await wait(0.5)
            }
            var file = ""
            #if DEBUG || DEVSWITCHES
            if let u = PerfRecorder.shared.save(reason: "harness", wholeBuffer: true) { file = "PerfRecordings/" + u.lastPathComponent }
            #endif
            append(["status": "DONE", "recording": file, "map": mapName])
            NSLog("[PhoneDrive] DONE %@", file)
            if !self.watch { link?.isPaused = true }
        }
    }

    private static func int(_ k: String, _ d: Int) -> Int { Int(UserDefaults.standard.string(forKey: k) ?? "") ?? d }
    private static func double(_ k: String, _ d: Double) -> Double { Double(UserDefaults.standard.string(forKey: k) ?? "") ?? d }

    private func append(_ o: [String: Any]) {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]),
              var s = String(data: data, encoding: .utf8) else { return }
        s += "\n"
        let url = dir.appendingPathComponent("phone-drive.json")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close() }
        else { try? s.write(to: url, atomically: true, encoding: .utf8) }
    }

    /// The camera the motion cases start from (the first case's; set between cases, not by a finger).
    private func goHome() async {
        guard let c = controller else { return }
        if home == nil { home = (c.model.camera.position, c.model.camera.scale) }
        guard let h = home else { return }
        c.model.camera.coastVelocity = .zero
        if c.model.camera.position != h.p || c.model.camera.scale != h.s {
            c.model.camera.position = h.p; c.model.camera.scale = h.s
            c.renderer?.wakeFromRest("touch"); c.renderer?.growNow()
            await wait(0.6)
        }
    }

    // MARK: cases

    private func seed() async -> [String: Any] {
        let t0 = CACurrentMediaTime()
        var quietSince = t0, lastCPU = Self.cpuSeconds(), lastT = t0, quiet = false, cpu: [Double] = []
        while CACurrentMediaTime() - t0 < 90 {
            await wait(1)
            let now = CACurrentMediaTime(), c = Self.cpuSeconds()
            let pct = (c - lastCPU) / max(now - lastT, 0.001) * 100
            cpu.append(pct); lastCPU = c; lastT = now
            if pct >= 15 || (controller?.model.library.count ?? 0) == 0 { quietSince = now }
            if now - quietSince >= 10 { quiet = true; break }
        }
        return ["quiet": quiet, "waited": round((CACurrentMediaTime() - t0) * 10) / 10, "orbs": controller?.model.library.count ?? 0,
                "cpuLast": cpu.suffix(10).map { round($0 * 10) / 10 }]
    }

    /// 7.6 — the heat run starts at nominal (design §4b P4): wait until the thermal state is nominal, at most
    /// `-MapPhoneDriveCoolMax` s (default 120); the wait and the state are the row.
    private func cool() async -> [String: Any] {
        let t0 = CACurrentMediaTime(), cap = Self.double("MapPhoneDriveCoolMax", 120), th0 = Self.thermal
        while Self.thermal > 0, CACurrentMediaTime() - t0 < cap { await wait(1) }
        return ["thermalStart": th0, "thermalNow": Self.thermal, "cooled": Self.thermal == 0, "waited": round((CACurrentMediaTime() - t0) * 10) / 10]
    }

    private func rest() async -> [String: Any] {
        link?.isPaused = !watch
        // 7.6 (lead's ruling b) — the run waits until no newcomer halo is live: a halo fades over 5 minutes from its birth
        // (one is born at every launch), and while one fades the Map takes one soft frame every 2 s (today's rule, both Maps).
        // `-MapPhoneDriveHaloWait <s>` caps the wait (default 330; 0 = no wait: the reader still prints the wakes by reason).
        let h0 = CACurrentMediaTime(), cap = Self.double("MapPhoneDriveHaloWait", 330)
        let halosAtStart = controller?.model.haloIDs.count ?? 0
        while (controller?.model.hasHalos ?? false), CACurrentMediaTime() - h0 < cap { await wait(0.5) }
        let haloWait = round((CACurrentMediaTime() - h0) * 10) / 10, halosLeft = controller?.model.haloIDs.count ?? 0
        mark("phone-rest-halos waited=\(haloWait) atStart=\(halosAtStart) left=\(halosLeft)")
        let w0 = CACurrentMediaTime()
        while controller?.renderer?.restPaused != true, CACurrentMediaTime() - w0 < 5 { await wait(0.1) }
        mark("phone-rest-window")
        let tk0 = newTicks, fp0 = Self.footprintMB()
        await wait(10)
        return ["restNewTicks": tk0 >= 0 ? newTicks - tk0 : -1, "fpBaseline": fp0, "fpAfter": Self.footprintMB(),
                "paused": controller?.renderer?.restPaused ?? false, "waitedForRest": round((CACurrentMediaTime() - w0 - 10) * 10) / 10,
                "haloWait": haloWait, "halosAtStart": halosAtStart, "halosLeft": halosLeft]
    }

    private func fill() async -> [String: Any] {
        await goHome()
        guard let c = controller else { return ["error": "no map"] }
        let zoom = Self.double("MapPhoneDriveZoom", 0.6)
        await pinch(to: zoom, seconds: 0.5); await wait(0.6)
        let size = viewSize, speed = 700.0, k = Double(MapInputTuning.panMultiplier)
        // rows across the library's pan disc: the camera crosses 1.4 × its radius per row
        let L = c.model.library.panBoundsLimit, sc = Double(c.model.camera.scale)
        let rowSeconds = min(max(1.4 * L / (speed * k * sc), 0.6), 4)
        var rows = 0
        for (i, dy) in [-0.45, 0.0, 0.45].enumerated() {
            let cx = c.model.library.panBoundsCentre
            let dir: CGFloat = i % 2 == 0 ? -1 : 1   // finger left = camera right
            c.model.camera.position = CGPoint(x: cx.x - Double(dir) * 0.7 * L, y: cx.y + dy * L)
            c.renderer?.wakeFromRest("touch"); await wait(0.3)
            let from = CGPoint(x: size.width / 2 - dir * CGFloat(speed * rowSeconds / 2), y: size.height / 2)
            await drag(from: from, dir: CGPoint(x: dir, y: 0), speed: speed, seconds: rowSeconds, easeOut: true)
            await wait(0.8); rows += 1
            mark("phone-fill-row \(rows)")
        }
        await wait(1.5)
        return ["rows": rows, "rowSeconds": round(rowSeconds * 100) / 100, "zoom": zoom]
    }

    private func cards() async -> [String: Any] {
        await goHome()
        guard let c = controller else { return ["error": "no map"] }
        await pinch(to: Self.double("MapPhoneDriveZoom", 0.6), seconds: 0.5); await wait(0.8)
        var opens = 0, carded = 0, landed = 0, late = 0, noPicture = 0, revealedPicked = 0, pans = 0
        var used = Set<String>()
        for n in 0..<10 {
            guard let o = cardPick(c, excluding: used) else { break }
            used.insert(o.id); if o.r >= 0.5 { revealedPicked += 1 }
            cardWatch = (o.id, false, nil); ensureLink()
            await tap(o.id)
            await wait(1.6)
            if c.canvasState?.cardedNodeID == o.id { carded += 1 }
            let w = cardWatch
            if w?.sawPicture == true { if w?.landedAtMorph == true { landed += 1 } else { late += 1 } } else { noPicture += 1 }
            mark("phone-card \(n + 1) revealed=\(o.r >= 0.5 ? 1 : 0) picture=\(w?.sawPicture == true ? 1 : 0) landedBeforeMorph=\(w?.landedAtMorph.map { $0 ? 1 : 0 } ?? -1)")
            c.canvasState?.cardedNodeID = nil   // the card's own swipe-down close (NodeCardView sets it nil)
            cardWatch = nil
            await wait(1.0)
            opens += 1
            // 7.6 (lead's ruling d) — a slow pan (it eases out: no coast) to a fresh area before the next open, so the next
            // card is a revealed orb whose still the pool has not made yet (the row "picture landed by the first morph")
            if n < 9 {
                let size = viewSize, d = Self.cardPans[n % Self.cardPans.count], len = Double(min(size.width, size.height)) * 0.45
                let from = CGPoint(x: size.width / 2 - d.x * CGFloat(len / 2), y: size.height / 2 - d.y * CGFloat(len / 2))
                await drag(from: from, dir: d, speed: 500, seconds: len / 500, easeOut: true)
                await wait(0.9)
                pans += 1
            }
        }
        return ["opens": opens, "carded": carded, "revealedPicked": revealedPicked, "pictureLanded": landed,
                "pictureLate": late, "noPicture": noPicture, "pans": pans]
    }

    /// The next card: a revealed orb (reveal ≥ 0.5, the stills' own rule from the model) nearest the centre, else the nearest.
    private func cardPick(_ c: MapController, excluding used: Set<String>) -> (id: String, r: Double)? {
        let size = viewSize, cam = c.model.camera, lib = c.model.library, D = c.model.orbs.onScreenDiameter
        let dials = MapReveal.dials, reveal = GoodFlowMapOrbs.current != .flat
        var cand: [(id: String, r: Double, d: CGFloat)] = []
        for i in 0..<lib.count {
            let p = cam.worldToView(c.model.orbs.placePoint(i))
            guard p.x > 40, p.x < size.width - 40, p.y > 120, p.y < size.height - 160, let d = i < D.count ? D[i] : nil, d > 0 else { continue }
            let h = lib.home[i]
            let hd = hypot(h.x - Double(cam.position.x), h.y - Double(cam.position.y)) / Double(cam.scale)
            cand.append((lib.ids[i], reveal ? MapReveal.amount(onScreen: d, homeDistScreen: hd, dials) : 0,
                         hypot(p.x - size.width / 2, p.y - size.height / 2)))
        }
        cand.removeAll { used.contains($0.id) }
        let best = cand.filter { $0.r >= 0.5 }.min { $0.d < $1.d } ?? cand.min { $0.d < $1.d }
        return best.map { ($0.id, $0.r) }
    }

    private static let dirs = [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)]
    /// 7.6 — the cards case's pans between opens: a slow spiral (right, down, left, left, up, up, right, right, …)
    private static let cardPans = [CGPoint(x: -1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 0),
                                   CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: -1, y: 0)]

    /// One flick: 0.22 s drag at `speed` from the centre side opposite its direction, release, 1.4 s settle.
    private func flick(_ dir: CGPoint, n: Int) async -> CGPoint {
        guard let c = controller else { return .zero }
        let speed = Self.double("MapPhoneDriveSpeed", 2600), secs = Self.double("MapPhoneDriveDrag", 0.22)
        // 7.5 — `-MapPhoneDrivePath d1,d2,…` (pt): replay a recorded flick, the finger's distance at each tick after the down
        let path = UserDefaults.standard.string(forKey: "MapPhoneDrivePath")?.split(separator: ",").compactMap { e -> (t: Double, d: Double)? in
            let p = e.split(separator: ":"); guard p.count == 2, let t = Double(p[0]), let d = Double(p[1]) else { return nil }
            return (t / 1000, d)
        }
        let length = path?.last?.d ?? speed * secs
        let size = viewSize, half = CGFloat(length / 2)
        let from = CGPoint(x: size.width / 2 - dir.x * half, y: size.height / 2 - dir.y * half)
        let p0 = c.model.camera.position
        await drag(from: from, dir: dir, speed: speed, seconds: secs, path: (path?.isEmpty ?? true) ? nil : path)
        await wait(Self.double("MapPhoneDriveSettle", 1.4))
        let p1 = c.model.camera.position
        let mv = CGPoint(x: p1.x - p0.x, y: p1.y - p0.y)
        mark(String(format: "phone-flick %ld dir=(%.0f,%.0f) moved=(%.2f,%.2f)", n, dir.x, dir.y, mv.x, mv.y))
        return mv
    }

    private func flicks(repeatCount: Int) async -> [String: Any] {
        await goHome()
        var moved: [[Double]] = []
        for r in 0..<max(1, repeatCount) {
            for (i, d) in (Self.dirs + Self.dirs).enumerated() {
                let m = await flick(d, n: r * 8 + i + 1)
                moved.append([Double(m.x), Double(m.y)].map { round($0 * 100) / 100 })
            }
        }
        return ["flicks": moved.count, "moved": moved]
    }

    private func onePinch(n: Int) async {
        await pinch(to: 0.4, seconds: 0.6); await wait(0.5)
        mark("phone-pinch \(n) in")
        await pinch(to: 2.5, seconds: 0.6); await wait(0.8)
        mark("phone-pinch \(n) out")
    }

    private func pinches(repeatCount: Int) async -> [String: Any] {
        await goHome()
        for n in 1...max(1, repeatCount) { await onePinch(n: n) }
        return ["pinches": max(1, repeatCount)]
    }

    private func mix(seconds: Double) async -> [String: Any] {
        await goHome()
        let t0 = CACurrentMediaTime(); var f = 0, p = 0
        while CACurrentMediaTime() - t0 < seconds {
            for d in Self.dirs where CACurrentMediaTime() - t0 < seconds { f += 1; _ = await flick(d, n: f) }
            if CACurrentMediaTime() - t0 < seconds { p += 1; await onePinch(n: p) }
            await goHome()
        }
        return ["flicks": f, "pinches": p]
    }
}

/// The passive touch reader behind the lift line: it never recognises (fails at the last lift), never cancels or delays.
private final class LiftObserver: UIGestureRecognizer {
    var onBegan: (() -> Void)?
    var onMoved: ((UITouch) -> Void)?
    var onEnded: (() -> Void)?
    private var down = 0
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if down == 0 { onBegan?() }
        down += touches.count
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if down == 1, let t = touches.first { onMoved?(t) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        down = max(0, down - touches.count)
        if down == 0 { onEnded?(); state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        down = max(0, down - touches.count)
        if down == 0 { state = .failed }
    }
    override func reset() { down = 0 }
}

private extension CGFloat {
    func clamped(lo: CGFloat, hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
#endif
