#if (DEBUG || PANBENCH) && !targetEnvironment(macCatalyst)
import UIKit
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
///   rest    10 s untouched (the driver's link is stopped)
///   fill    pan across the library in rows at the reading zoom (`-MapPhoneDriveZoom`, × the start scale, default 0.6)
///   cards   10 card opens on revealed orbs (nearest the centre first), each closed as the card's own swipe-down closes it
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
            if !m(now - motionT0) { motion = nil; let k = motionDone; motionDone = nil; k?.resume() }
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
            c.model.springCameraInsideBounds()
        }
        finger = Finger()
        c.heldInputs.remove(.touch)
        Perf.probe(.touchFlagCleared, 3)
    }

    /// One drag: down at `from`, move along `dir` at `speed` pt/s for `seconds` (one move per link tick, as a finger's moves
    /// arrive), then up. `easeOut`: the finger slows to a stop over its last 0.15 s (no coast).
    private func drag(from: CGPoint, dir: CGPoint, speed: Double, seconds: Double, easeOut: Bool = false) async {
        touchDown(at: from)
        await run { [weak self] t in
            guard let self else { return false }
            let u = min(t, seconds)   // the last tick lands the finger at the drag's end, at the drag's own end time
            var d = speed * u
            if easeOut, u > seconds - 0.15 {   // distance under a linear slow-down over the last 0.15 s
                let a = seconds - 0.15, x = u - a
                d = speed * a + speed * (x - x * x / (2 * 0.15))
            }
            self.touchMove(to: CGPoint(x: from.x + dir.x * CGFloat(d), y: from.y + dir.y * CGFloat(d)), at: self.motionT0 + u)
            return t < seconds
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
            let u = min(t / seconds, 1)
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

    private func rest() async -> [String: Any] {
        link?.isPaused = !watch
        let w0 = CACurrentMediaTime()
        while controller?.renderer?.restPaused != true, CACurrentMediaTime() - w0 < 5 { await wait(0.1) }
        mark("phone-rest-window")
        let tk0 = newTicks, fp0 = Self.footprintMB()
        await wait(10)
        return ["restNewTicks": tk0 >= 0 ? newTicks - tk0 : -1, "fpBaseline": fp0, "fpAfter": Self.footprintMB(),
                "paused": controller?.renderer?.restPaused ?? false, "waitedForRest": round((CACurrentMediaTime() - w0 - 10) * 10) / 10]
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
        var opens = 0, carded = 0, landed = 0, late = 0, noPicture = 0, revealedPicked = 0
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
        }
        return ["opens": opens, "carded": carded, "revealedPicked": revealedPicked, "pictureLanded": landed,
                "pictureLate": late, "noPicture": noPicture]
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

    /// One flick: 0.22 s drag at `speed` from the centre side opposite its direction, release, 1.4 s settle.
    private func flick(_ dir: CGPoint, n: Int) async -> CGPoint {
        guard let c = controller else { return .zero }
        let speed = Self.double("MapPhoneDriveSpeed", 2600), secs = Self.double("MapPhoneDriveDrag", 0.22)
        let size = viewSize, half = CGFloat(speed * secs / 2)
        let from = CGPoint(x: size.width / 2 - dir.x * half, y: size.height / 2 - dir.y * half)
        let p0 = c.model.camera.position
        await drag(from: from, dir: dir, speed: speed, seconds: secs)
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

private extension CGFloat {
    func clamped(lo: CGFloat, hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
#endif
