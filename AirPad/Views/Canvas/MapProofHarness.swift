#if DEBUG
import UIKit
import SpriteKit
import SwiftUI
import Metal

/// Sweep 2d · stage 0 — the stage-1 proof tools (DEBUG only; inert without their flags).
///
/// Stage 1 moves the Map's state off SpriteKit's sprites into a MapModel "without changing a pixel". These two harnesses
/// record what today's Map draws so a later build can be compared against it:
/// - `-MapLookStills <name>`: ONE launch renders the Map for all 28 look cells (Flat, Glass, Aura (Wash on light), Riso,
///   Gradient, Outline at Subtle / Medium / Strong where the look has strengths, × dark and light) at two framings
///   (an overview, and zoomed in with titles + push-apart), OFFSCREEN (SKRenderer: works with the screen locked), and
///   writes `<cell>-<framing>.png` + `manifest.jsonl` (camera, every orb's drawn place / scale / size, the region pills).
/// - `-MapReplay <name>`: a fixed synthetic camera path on a fixed 1/120 s timestep (pan + coast, pinch in to titles,
///   pan across + coast, pinch out and in; 16 s of simulated time), every frame's camera + every orb's drawn place /
///   scale / on-screen size + the pills written to `replay.jsonl`.
/// Both write under `<tmp>/mapproof/<name>/` and log `[MAPPROOF] done <dir>`. Determinism: the harness owns the scene's
/// clock (`MapProofClock`: the view's own ticks do nothing), resets the transient state at the start of every framing
/// (`proofBegin`), forces the heat guard to normal, and the Glass tilt to zero. Run with `-UITestLibrary
/// -UITestSampleLibrary -UITestLibraryFresh` (the Sample Library's baked layout) and `SWIFT_DETERMINISTIC_HASHING=1`
/// (the push-apart's pair order follows dictionary order; see `scripts/map/run_proof.sh`).
@MainActor
enum MapProofHarness {
    static let stillsName = UserDefaults.standard.string(forKey: "MapLookStills")
    static let replayName = UserDefaults.standard.string(forKey: "MapReplay")
    static var asked: Bool { stillsName != nil || replayName != nil }

    static func dir(_ name: String) -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("mapproof", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: d)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
    static func log(_ s: String) { NSLog("[MAPPROOF] %@", s) }

    /// The 28 look cells: (appearance, look, strength or nil, name).
    static var cells: [(dark: Bool, look: MapOrbLook, strength: LookStrength?, name: String)] {
        var out: [(Bool, MapOrbLook, LookStrength?, String)] = []
        for dark in [true, false] {
            let g = dark ? "dark" : "light"
            out.append((dark, .flat, nil, "\(g)-flat"))
            out.append((dark, .glass, nil, "\(g)-glass"))
            for l in [MapOrbLook.aura, .riso, .gradient, .outline] {
                let n = !dark && l == .aura ? "wash" : l.rawValue
                for s in LookStrength.allCases { out.append((dark, l, s, "\(g)-\(n)-\(s.label.lowercased())")) }
            }
        }
        return out
    }

    /// Entry point (ContentView): wait for the Map, then run what was asked.
    static func runIfAsked() {
        guard asked else { return }
        Task { @MainActor in
            log("waiting for the Map")
            var scene: CorpusPhysicsScene?
            for _ in 0..<240 {
                if let s = CorpusPhysicsScene.debugCurrent, s.proofHomes.count > 1, s.view?.window != nil { scene = s; break }
                await settle(0.25)
            }
            guard let scene else { log("FAIL — no Map"); return }
            // The layout restore, the territory tints and the first titles land over the first seconds: wait for the
            // homes to stop changing, then a little more.
            var last = scene.proofHomes, held = 0
            for _ in 0..<120 where held < 6 {
                await settle(0.5)
                let now = scene.proofHomes
                held = now == last ? held + 1 : 0
                last = now
            }
            await settle(2)
            if MapHeatGuard.shared.stressed || MapHeatGuard.shared.critical {
                log("WARN heat guard not normal (stressed=\(MapHeatGuard.shared.stressed)) — pass -MapHeatSim normal")
            }
            MapGlassDebug.tilt = .zero
            if let n = stillsName { await runStills(scene, name: n) }
            if let n = replayName { await runReplay(scene, name: n) }
        }
    }

    // MARK: framing

    struct Framing { let name: String; let position: CGPoint; let scale: CGFloat }

    /// Two framings from the layout alone (the same in every run on a platform): the overview fits every home with a
    /// margin; the zoom centres the titled orb nearest the layout's centre at scale 0.75 (titles readable, the
    /// push-apart's envelope fully open: it opens below 3.0 and is full at 1.5).
    static func framings(_ scene: CorpusPhysicsScene) -> [Framing] {
        let homes = scene.proofHomes
        let xs = homes.values.map(\.x), ys = homes.values.map(\.y)
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0, minY = ys.min() ?? 0, maxY = ys.max() ?? 0
        let centre = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let size = scene.size
        let fit = max((maxX - minX + 160) / max(size.width, 1), (maxY - minY + 160) / max(size.height, 1))
        let overview = Framing(name: "overview", position: centre, scale: min(max(fit, 0.25), 4))
        let titled = scene.proofTitledIDs
        let pick = homes.filter { titled.contains($0.key) }
            .min { a, b in
                let da = hypot(a.value.x - centre.x, a.value.y - centre.y), db = hypot(b.value.x - centre.x, b.value.y - centre.y)
                return da != db ? da < db : a.key < b.key
            }
        let zoom = Framing(name: "zoom", position: pick?.value ?? centre, scale: 0.75)
        return [overview, zoom]
    }

    // MARK: appearance

    static func setAppearance(_ scene: CorpusPhysicsScene, dark: Bool) async {
        guard let window = scene.view?.window else { return }
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        for _ in 0..<40 {
            await settle(0.25)
            if scene.appearanceIsLight == !dark && (scene.view?.traitCollection.userInterfaceStyle == .light) == !dark { break }
        }
        await settle(1.5)   // the territory tints are re-pushed for the appearance (CanvasView.flipMapColorsForAppearance)
    }

    /// The SwiftUI ground under the SKView (`CanvasView.mapGround`), as the render's clear colour.
    static func groundRGB(dark: Bool) -> (Double, Double, Double) {
        let c = UIColor(AppearancePalette.mapBackground(dark: dark))
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    // MARK: stepping

    static let dt: TimeInterval = 1.0 / 120.0

    /// Step at least `min` frames, then until settled (at most `max`); returns the frames stepped.
    static func stepToRest(_ scene: CorpusPhysicsScene, min: Int = 150, max: Int = 1200) -> Int {
        var k = 0
        while k < min || (!scene.proofSettled && k < max) { scene.proofStep(dt: dt); k += 1 }
        // Two more frames: the pills are published at the end of a frame from that frame's fades.
        scene.proofStep(dt: dt); scene.proofStep(dt: dt)
        return k + 2
    }

    // MARK: JSON

    static func f(_ v: CGFloat) -> String { String(format: "%.4f", Double(v)) }
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
    static func frameJSON(_ fr: CorpusPhysicsScene.ProofFrame, ids: Bool) -> String {
        let cam = "[\(f(fr.camera.x)),\(f(fr.camera.y)),\(f(fr.camera.scale))]"
        let orbs = fr.orbs.map { o in
            (ids ? "\"\(esc(o.id))\"," : "") + "\(f(o.x)),\(f(o.y)),\(f(o.scale)),\(f(o.diameter)),\(f(o.title))"
        }.joined(separator: ",")
        let pills = fr.pills.map { "[\"\(esc($0.key))\",\(f($0.x)),\(f($0.y)),\(f($0.alpha))]" }.joined(separator: ",")
        return "\"c\":\(cam),\"o\":[\(orbs)],\"l\":[\(pills)],\"a\":\(fr.actions),\"h\":\(fr.halos)"
    }

    /// FNV-1a over a CGImage's pixel bytes (a quick equality key; the compare script diffs the PNGs themselves).
    static func pixelHash(_ img: CGImage) -> String {
        guard let data = img.dataProvider?.data as Data? else { return "-" }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { for b in $0 { h ^= UInt64(b); h = h &* 0x100_0000_01b3 } }
        return String(format: "%016llx", h)
    }

    // MARK: -MapLookStills

    static func runStills(_ scene: CorpusPhysicsScene, name: String) async {
        let out = dir(name)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { log("FAIL — no Metal"); return }
        let renderer = SKRenderer(device: device)
        let scale = scene.view?.contentScaleFactor ?? 2
        let frs = framings(scene)
        var manifest: [String] = []
        let pickedBefore = MapLookChoice.picked
        log("stills → \(out.path) cells=\(cells.count) framings=\(frs.map(\.name)) scale=\(scale) size=\(scene.size)")
        var header = "{\"kind\":\"stills\",\"platform\":\"\(platform)\",\"size\":[\(f(scene.size.width)),\(f(scene.size.height))]"
        header += ",\"pxPerPt\":\(f(scale)),\"orbs\":\(scene.proofHomes.count),\"framings\":["
        header += frs.map { "{\"name\":\"\($0.name)\",\"c\":[\(f($0.position.x)),\(f($0.position.y)),\(f($0.scale))]}" }.joined(separator: ",")
        header += "],\"halos\":[\(scene.proofHaloIDs.map { "\"\($0)\"" }.joined(separator: ","))]"
        header += ",\"hashSeed\":\"\(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] ?? "")\"}"
        manifest.append(header)
        var currentDark: Bool?
        for cell in cells {
            if currentDark != cell.dark {
                // Leave the clock to the view while the appearance flips (SwiftUI pushes the new tints through it).
                if MapProofClock.owns { scene.proofEnd() }
                await setAppearance(scene, dark: cell.dark)
                currentDark = cell.dark
            }
            MapLookChoice.picked = cell.look
            if let s = cell.strength { MapLookStrength.set(s, for: cell.look) }
            let clear = groundRGB(dark: cell.dark)
            for fr in frs {
                scene.proofBegin()
                scene.proofSetCamera(fr.position, scale: fr.scale)
                let k = stepToRest(scene)
                let file = "\(cell.name)-\(fr.name).png"
                guard let img = scene.proofRender(scale: scale, clear: clear, renderer: renderer, device: device, queue: queue),
                      let png = UIImage(cgImage: img).pngData() else { log("FAIL — render \(file)"); continue }
                try? png.write(to: out.appendingPathComponent(file))
                let frame = scene.proofFrame()
                let titles = frame.orbs.filter { $0.title > 0.5 }.count
                manifest.append("{\"cell\":\"\(cell.name)\",\"framing\":\"\(fr.name)\",\"file\":\"\(file)\",\"look\":\"\(cell.look.rawValue)\""
                    + ",\"strength\":\"\(cell.strength?.label ?? "-")\",\"dark\":\(cell.dark),\"drawn\":\"\(MapLookChoice.effective.rawValue)\""
                    + ",\"frames\":\(k),\"settled\":\(scene.proofSettled),\"titles\":\(titles),\"px\":\"\(pixelHash(img))\","
                    + frameJSON(frame, ids: true) + "}")
                log("still \(file) frames=\(k) settled=\(scene.proofSettled) titles=\(titles) actions=\(frame.actions)")
            }
        }
        scene.proofEnd()
        MapLookChoice.picked = pickedBefore
        try? (manifest.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("manifest.jsonl"), atomically: true, encoding: .utf8)
        log("done \(out.path)")
    }

    // MARK: -MapReplay

    /// The input at frame k (120 Hz): a scroll / drag pan (view pt), a zoom factor around the view's middle, a coast.
    struct Input { var pan = CGPoint.zero; var zoom: CGFloat = 1; var coast: CGPoint? }
    static let replayFrames = 1920   // 16 s
    static func input(_ k: Int) -> Input {
        var i = Input()
        switch k {
        // From the layout's centre at 2.0: the pans stay over the dense middle of the Sample Library (the push-apart
        // works on every frame from the pinch on), and inside the pan bounds (no spring: it is an SKAction).
        case 60..<180: i.pan = CGPoint(x: -0.8, y: 0.4)                                    // pan (overview)
        case 180: i.coast = CGPoint(x: -1.6, y: 0.8)                                       // …lift: coast
        case 420..<780: i.zoom = pow(0.25, 1.0 / 360)                                      // pinch in 2.0 → 0.5
        case 780..<1020: i.pan = CGPoint(x: 2.5, y: -1.25)                                 // pan across (titles)
        case 1020: i.coast = CGPoint(x: 5, y: -2.5)                                        // …coast
        case 1140..<1380: i.zoom = pow(3.6, 1.0 / 240)                                     // pinch out 0.5 → 1.8
        case 1380..<1620: i.zoom = pow(1.0 / 3, 1.0 / 240)                                 // pinch in 1.8 → 0.6
        default: break
        }
        return i
    }

    static func runReplay(_ scene: CorpusPhysicsScene, name: String) async {
        let out = dir(name)
        await setAppearance(scene, dark: true)
        let pickedBefore = MapLookChoice.picked
        MapLookChoice.picked = .flat
        let frs = framings(scene)
        let start = frs[0].position
        scene.proofBegin()
        scene.proofSetCamera(start, scale: 2.0)
        _ = stepToRest(scene, min: 120)
        let mid = CGPoint(x: scene.size.width / 2, y: scene.size.height / 2)
        let first = scene.proofFrame()
        var lines: [String] = []
        let ids = first.orbs.map { "\"\(esc($0.id))\"" }.joined(separator: ",")
        lines.append("{\"kind\":\"replay\",\"platform\":\"\(platform)\",\"dt\":\(dt),\"frames\":\(replayFrames)"
            + ",\"size\":[\(f(scene.size.width)),\(f(scene.size.height))],\"fields\":[\"x\",\"y\",\"scale\",\"diameter\",\"title\"]"
            + ",\"halos\":[\(scene.proofHaloIDs.map { "\"\($0)\"" }.joined(separator: ","))]"
            + ",\"hashSeed\":\"\(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] ?? "")\",\"ids\":[\(ids)]}")
        var maxActions = 0, maxTitles = 0, minScale = CGFloat.infinity
        for k in 0..<replayFrames {
            let i = input(k)
            if i.pan != .zero { scene.proofPan(by: i.pan) }
            if i.zoom != 1 { scene.proofZoom(by: i.zoom, at: mid) }
            if let c = i.coast { scene.proofCoast(c) }
            scene.proofStep(dt: dt)
            let fr = scene.proofFrame()
            if fr.orbs.map(\.id) != first.orbs.map(\.id) { log("FAIL — the orb set changed at frame \(k)"); break }
            maxActions = max(maxActions, fr.actions)
            maxTitles = max(maxTitles, fr.orbs.filter { $0.title > 0.5 }.count)
            minScale = min(minScale, fr.camera.scale)
            lines.append("{\"f\":\(k)," + frameJSON(fr, ids: false) + "}")
        }
        scene.proofEnd()
        MapLookChoice.picked = pickedBefore
        try? (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("replay.jsonl"), atomically: true, encoding: .utf8)
        log("replay frames=\(replayFrames) orbs=\(first.orbs.count) minScale=\(f(minScale)) maxTitles=\(maxTitles) maxActions=\(maxActions)")
        log("done \(out.path)")
    }

    static var platform: String {
        #if targetEnvironment(macCatalyst)
        return "mac"
        #else
        return "ios"
        #endif
    }
}
#endif
