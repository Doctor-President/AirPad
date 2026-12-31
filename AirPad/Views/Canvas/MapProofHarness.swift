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
///   2d · 1.0 — then, same launch and clock, SpriteKit's own tween curves (`curves.jsonl`) and the action-driven
///   scenarios (`scenario-<name>.jsonl`): `spring` (the pan-boundary spring: drag out + release, release with a lift
///   velocity, a coast across), `keyzoom` (⌘+ ⌘+ ⌘− interrupting, ⌘0, ⌘+ taken over by a scroll), `graze` (the graze
///   haptic's nearest at three pan speeds), `hover` (ring + tag sweep, a pan under the pointer, a sweep while zooming in),
///   `card` (open → hop → close: the 8 published values; Mac: MacCardMorph on the frame clock), `added` (an entry
///   dropped in: tween + ripple + halo + haptic, then removed), `relayout` (an Analyze-style move + grow over 1.5 s, and
///   back). Each frame logs the camera, every orb's place / scale / size / title / alpha, the pills, the card's 8 values,
///   the hover ring + tag, the haptics fired, the haptic nearest, the busy reason. The scene is stepped through an
///   SKRenderer (`MapProofClock.stepper`): `update`, the SKActions, physics and `didFinishUpdate` all at the synthetic
///   time; the Map's wall-clock reads go through `mapClockNow()`, which returns that time while the harness runs.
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

    /// 2d · stage 5 · 5.1 — `-MapLookStillsGround pro2`: 8 more cells (Flat, Glass, Riso Medium, Aura / Wash Medium × dark
    /// and light) on the Pro two-stop gradient with Pro dots (`proGround2`, the ground stills' "pro2"), after the 28. New files;
    /// the 28 are untouched. The stored ground (`map.ground.v1`) is put back after.
    static let groundCellsName = UserDefaults.standard.string(forKey: "MapLookStillsGround")
    static var proCells: [(dark: Bool, look: MapOrbLook, strength: LookStrength?, name: String)] {
        guard groundCellsName == "pro2" else { return [] }
        var out: [(Bool, MapOrbLook, LookStrength?, String)] = []
        for dark in [true, false] {
            let g = dark ? "dark" : "light"
            out.append((dark, .flat, nil, "\(g)-pro2-flat"))
            out.append((dark, .glass, nil, "\(g)-pro2-glass"))
            out.append((dark, .riso, .medium, "\(g)-pro2-riso-medium"))
            out.append((dark, .aura, .medium, "\(g)-pro2-\(dark ? "aura" : "wash")-medium"))
        }
        return out
    }
    /// The ground stills' "pro2" (3.7b): dark #111115 → #1D2A3A, light #FFEEED → #E4EEF8, at 60°, Pro dots.
    static let proGround2: (dark: MapGroundSide, light: MapGroundSide) = {
        func side(_ json: String) -> MapGroundSide { try! JSONDecoder().decode(MapGroundSide.self, from: Data(json.utf8)) }
        return (side(#"{"custom":true,"color":"111115","gradient":true,"color2":"1D2A3A","angle":60,"dot":"D6E2EE","dotOpacity":0.75,"dotEdited":true}"#),
                side(#"{"custom":true,"color":"FFEEED","gradient":true,"color2":"E4EEF8","angle":60,"dot":"3B362F","dotOpacity":0.805,"dotEdited":true}"#))
    }()
    /// 2d · stage 5 · 5.1 — `-MapLookInputsSelfTest` (with `-MapLookStills`): at every still, both Maps write the look's
    /// inputs as drawn (`lookinputs.jsonl`: Float32 bit patterns; Today read back from its SKShader uniforms and sprite
    /// attributes, the new Map from its frame and instances) and Today checks its pushes against `MapLookInputs`.
    static let inputsDump = ProcessInfo.processInfo.arguments.contains("-MapLookInputsSelfTest")
    /// 2d · stage 5 · 5.2b — `-MapLookStillsWarm` (the gate's captures only; the 56 goldens are taken without it): the first
    /// cell is run once through every framing and thrown away, so every reference arrives from the same path. Without it
    /// the first dark overview arrives from the launch camera and every later one from a zoom framing; today's dark ground
    /// at the overview keeps the wells' field of the last frame a title was still fading (`updateGridWarp` returns before
    /// rebuilding when no weight is left), so the first still's ripple differs from every later one's (G 1.4–1.5).
    static let warmFirst = ProcessInfo.processInfo.arguments.contains("-MapLookStillsWarm")
    /// Lab Map port (2026-12-31) — `-MapLookStillsStops`: the Lab's reference. Flat only (dark, light), at the four zoom
    /// stops S0 4.0 (furthest out) · S1 2.0 · S2 1.0 · S3 0.5, every one centred where the Map opened (the camera as the
    /// launch left it), each manifest row with the per-orb detail (`proofDetailJSON`: radius, fill, title lines, point
    /// size, ink) and the pills as published. The 28 cells and the two framings are untouched without it.
    static let stops = ProcessInfo.processInfo.arguments.contains("-MapLookStillsStops")
    static var openCamera: (x: CGFloat, y: CGFloat, scale: CGFloat)?

    /// Entry point (ContentView): wait for the Map, then run what was asked.
    static func runIfAsked() {
        guard asked else { return }
        Task { @MainActor in
            log("waiting for the Map")
            var scene: (any MapDebugHooks)?
            for _ in 0..<240 {
                if let s = MapHost.debugCurrent, s.proofHomes.count > 1, s.hookView?.window != nil { scene = s; break }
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
    static func framings(_ scene: any MapDebugHooks) -> [Framing] {
        if stops, let o = openCamera {
            let at = CGPoint(x: o.x, y: o.y)
            return [Framing(name: "s0", position: at, scale: 4.0), Framing(name: "s1", position: at, scale: 2.0),
                    Framing(name: "s2", position: at, scale: 1.0), Framing(name: "s3", position: at, scale: 0.5)]
        }
        let homes = scene.proofHomes
        let xs = homes.values.map(\.x), ys = homes.values.map(\.y)
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0, minY = ys.min() ?? 0, maxY = ys.max() ?? 0
        let centre = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let size = scene.hookSize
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

    static func setAppearance(_ scene: any MapDebugHooks, dark: Bool) async {
        guard let window = scene.hookView?.window else { return }
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        for _ in 0..<40 {
            await settle(0.25)
            if scene.appearanceIsLight == !dark && (scene.hookView?.traitCollection.userInterfaceStyle == .light) == !dark { break }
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
    static func stepToRest(_ scene: any MapDebugHooks, min: Int = 150, max: Int = 1200) -> Int {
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
    static func frameJSON(_ fr: MapProofFrame, ids: Bool) -> String {
        let cam = "[\(f(fr.camera.x)),\(f(fr.camera.y)),\(f(fr.camera.scale))]"
        let orbs = fr.orbs.map { o in
            (ids ? "\"\(esc(o.id))\"," : "") + "\(f(o.x)),\(f(o.y)),\(f(o.scale)),\(f(o.diameter)),\(f(o.title))"
        }.joined(separator: ",")
        let pills = fr.pills.map { "[\"\(esc($0.key))\",\(f($0.x)),\(f($0.y)),\(f($0.alpha))]" }.joined(separator: ",")
        return "\"c\":\(cam),\"o\":[\(orbs)],\"l\":[\(pills)],\"a\":\(fr.actions),\"h\":\(fr.halos)"
    }
    /// 2d · 1.0 — a replay / scenario frame: every orb of `ids` in that order (x, y, scale, diameter, title, alpha; nulls
    /// while an orb is not on the Map), the pills, the card's 8 values, the hover ring + tag, the haptics fired this
    /// frame, the haptic nearest, the busy reason and the halos (`CorpusPhysicsScene.proofFrame().extras`).
    static let replayFields = "[\"x\",\"y\",\"scale\",\"diameter\",\"title\",\"alpha\"]"
    static func replayFrameJSON(_ fr: MapProofFrame, ids: [String], haptics: [(kind: String, id: String, value: CGFloat)]) -> String {
        let cam = "[\(f(fr.camera.x)),\(f(fr.camera.y)),\(f(fr.camera.scale))]"
        var byID: [String: Int] = [:]
        for (i, o) in fr.orbs.enumerated() { byID[o.id] = i }
        let orbs = ids.map { id -> String in
            guard let i = byID[id] else { return "null,null,null,null,null,null" }
            let o = fr.orbs[i]
            return "\(f(o.x)),\(f(o.y)),\(f(o.scale)),\(f(o.diameter)),\(f(o.title)),\(f(o.alpha))"
        }.joined(separator: ",")
        let pills = fr.pills.map { "[\"\(esc($0.key))\",\(f($0.x)),\(f($0.y)),\(f($0.alpha))]" }.joined(separator: ",")
        let hp = haptics.map { "[\"\($0.kind)\",\"\(esc($0.id))\",\(f($0.value))]" }.joined(separator: ",")
        return "\"c\":\(cam),\"o\":[\(orbs)],\"l\":[\(pills)],\"a\":\(fr.actions),\"h\":\(fr.halos),\"hp\":[\(hp)],\(fr.extras)"
    }
    /// The haptics noted since the last call.
    static func takeHaptics() -> [(kind: String, id: String, value: CGFloat)] {
        let e = MapProofClock.events; MapProofClock.events = []; return e
    }

    /// FNV-1a over a CGImage's pixel bytes (a quick equality key; the compare script diffs the PNGs themselves).
    static func pixelHash(_ img: CGImage) -> String {
        guard let data = img.dataProvider?.data as Data? else { return "-" }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { for b in $0 { h ^= UInt64(b); h = h &* 0x100_0000_01b3 } }
        return String(format: "%016llx", h)
    }

    // MARK: -MapLookStills

    static func runStills(_ scene: any MapDebugHooks, name: String) async {
        let out = dir(name)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { log("FAIL — no Metal"); return }
        let renderer = SKRenderer(device: device)
        let scale = scene.hookView?.contentScaleFactor ?? 2
        if stops { openCamera = scene.proofFrame().camera }
        let frs = framings(scene)
        var manifest: [String] = []
        let pickedBefore = MapLookChoice.picked
        log("stills → \(out.path) cells=\(cells.count) framings=\(frs.map(\.name)) scale=\(scale) size=\(scene.hookSize)")
        var header = "{\"kind\":\"stills\",\"platform\":\"\(platform)\",\"size\":[\(f(scene.hookSize.width)),\(f(scene.hookSize.height))]"
        header += ",\"pxPerPt\":\(f(scale)),\"orbs\":\(scene.proofHomes.count),\"framings\":["
        header += frs.map { "{\"name\":\"\($0.name)\",\"c\":[\(f($0.position.x)),\(f($0.position.y)),\(f($0.scale))]}" }.joined(separator: ",")
        header += "],\"halos\":[\(scene.proofHaloIDs.map { "\"\($0)\"" }.joined(separator: ","))]"
        if let o = openCamera {
            header += ",\"open\":[\(f(o.x)),\(f(o.y)),\(f(o.scale))],\"orbFont\":\"\(MapOrbFont.current.atlasName)\""
        }
        header += ",\"hashSeed\":\"\(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] ?? "")\"}"
        manifest.append(header)
        var currentDark: Bool?
        // 2d · 2.3 — the new Map draws the Flat look only (stage 2): its 4 Flat cells.
        // 2d · stage 5 · 5.1 — the looks the new Map draws (`MapMetalView.supportedLooks`, grows per step); the rest skipped.
        let allCells = stops ? cells.filter { $0.look == .flat } : cells + proCells
        // 5.3 — Aura on the light Map is Wash (5.4's): skipped until the new Map draws it (it would draw Flat there).
        let cellList = scene is CorpusPhysicsScene ? allCells : allCells.filter {
            MapMetalView.supportedLooks.contains($0.look) && ($0.dark || $0.look != .aura || MapMetalView.drawsWash)
        }
        let skipped = allCells.filter { c in !cellList.contains { $0.name == c.name } }.map(\.name)
        if !skipped.isEmpty { log("skipped (the new Map does not draw them yet): \(skipped.joined(separator: " "))") }
        let groundBefore = MapGround.edited
        let hadGround = UserDefaults.standard.object(forKey: MapGround.storageKey) != nil
        var onPro = false
        var inputLines: [String] = [], inputRows: [String] = []
        let seq = (warmFirst ? Array(cellList.prefix(1)) : []) + cellList   // 5.2b — the throwaway first cell
        for (ci, cell) in seq.enumerated() {
            let discard = warmFirst && ci == 0
            let pro = cell.name.contains("-pro2-")
            if pro != onPro {   // 5.1 — the Pro gradient for the pro2 cells (both sides), the stored ground otherwise
                onPro = pro
                MapGround.edited = pro ? MapGround.Stored(dark: proGround2.dark, light: proGround2.light) : groundBefore
                currentDark = nil   // re-push the appearance (the grounds are read per appearance)
            }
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
                // 2d · 2.0 — the render is SpriteKit's own (today's Map); the rest goes through the Map's hooks.
                // 2d · 2.3 — or the new Map's own offscreen render (the same renderer as on screen, into a texture).
                let img = (scene as? CorpusPhysicsScene)?.proofRender(scale: scale, clear: clear, renderer: renderer,
                                                                      device: device, queue: queue)
                    ?? (scene as? MapMetalView)?.proofRender(scale: scale, clear: clear)
                if discard { log("warm still \(file) frames=\(k) (thrown away)"); continue }
                guard let img, let png = UIImage(cgImage: img).pngData() else { log("FAIL — render \(file)"); continue }
                try? png.write(to: out.appendingPathComponent(file))
                let frame = scene.proofFrame()
                let titles = frame.orbs.filter { $0.title > 0.5 }.count
                manifest.append("{\"cell\":\"\(cell.name)\",\"framing\":\"\(fr.name)\",\"file\":\"\(file)\",\"look\":\"\(cell.look.rawValue)\""
                    + ",\"strength\":\"\(cell.strength?.label ?? "-")\",\"dark\":\(cell.dark),\"drawn\":\"\(MapLookChoice.effective.rawValue)\""
                    + ",\"frames\":\(k),\"settled\":\(scene.proofSettled),\"titles\":\(titles),\"px\":\"\(pixelHash(img))\","
                    + frameJSON(frame, ids: true) + ((scene as? MapMetalView)?.proofDrawnJSON ?? "")
                    + (stops ? ((scene as? CorpusPhysicsScene)?.proofDetailJSON ?? "") : "") + "}")
                log("still \(file) frames=\(k) settled=\(scene.proofSettled) titles=\(titles) actions=\(frame.actions)")
                if stops, let mv = scene as? MapMetalView {   // Lab Map port — the new Map's GPU inputs for this still
                    try? mv.proofGPUJSON(scale: scale).write(to: out.appendingPathComponent("\(cell.name)-\(fr.name).gpu.json"),
                                                            atomically: true, encoding: .utf8)
                }
                if inputsDump {   // 5.1 — the look's inputs as drawn at this still
                    let dump = MapLookInputsDump.dump(scene)
                    for (key, v) in dump.values {
                        inputLines.append("{\"still\":\"\(cell.name)-\(fr.name)\",\"drawn\":\"\(dump.drawn)\",\"k\":\"\(esc(key))\",\"v\":\"\(MapLookInputsDump.bits(v))\"}")
                    }
                    inputRows += MapLookInputsDump.check(scene, still: "\(cell.name)-\(fr.name)", dump: dump)
                }
            }
        }
        scene.proofEnd()
        if onPro || groundCellsName != nil {
            MapGround.edited = groundBefore
            if !hadGround { UserDefaults.standard.removeObject(forKey: MapGround.storageKey) }
            // 5.1 — flushed before "done": the runner ends the app right after it (the iPhone Simulator lost the removal
            // once and the next launch drew its default cells on the Pro ground)
            UserDefaults.standard.synchronize()
            await settle(2)   // 5.2 — and time for the asynchronous flush to cfprefsd before "done" (the runners also clear the key)
        }
        if inputsDump {
            try? (inputLines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("lookinputs.jsonl"), atomically: true, encoding: .utf8)
            try? (inputRows.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("lookinputs-rows.txt"), atomically: true, encoding: .utf8)
            let bad = inputRows.filter { $0.hasPrefix("FAIL") }
            NSLog("[MapLookInputsSelfTest] %@ — %d rows, %d failed · renderer %@ · %d values dumped\n%@", bad.isEmpty ? "PASS" : "FAIL",
                  inputRows.count, bad.count, scene is MapMetalView ? "new" : "today", inputLines.count,
                  (bad.prefix(20) + inputRows.filter { !$0.hasPrefix("FAIL") }.prefix(40)).joined(separator: "\n"))
        }
        MapLookChoice.picked = pickedBefore
        UserDefaults.standard.synchronize()   // 5.1 — the restores flushed before "done" (the runner ends the app right after)
        try? (manifest.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("manifest.jsonl"), atomically: true, encoding: .utf8)
        if stops && ProcessInfo.processInfo.arguments.contains("-MapLookStillsHold") { await holdStops(scene, frs) }
        log("done \(out.path)")
    }

    /// Lab Map port — `-MapLookStillsHold` (with `-MapLookStillsStops`): after the stills, each stop is put ON SCREEN for
    /// 6 s (dark, then light; the view's own clock running) and logged `hold <appearance>-<stop>`, so the runner can take a
    /// Simulator screenshot with the SwiftUI pills the offscreen stills cannot draw (the pills' eye check).
    static func holdStops(_ scene: any MapDebugHooks, _ frs: [Framing]) async {
        MapLookChoice.picked = .flat
        for dark in [true, false] {
            if MapProofClock.owns { scene.proofEnd() }
            await setAppearance(scene, dark: dark)
            for fr in frs {
                scene.proofBegin()
                scene.proofSetCamera(fr.position, scale: fr.scale)
                _ = stepToRest(scene)
                scene.proofEnd()
                await settle(2.5)
                log("hold \(dark ? "dark" : "light")-\(fr.name)")
                await settle(3.5)
            }
        }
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

    static func runReplay(_ scene: any MapDebugHooks, name: String) async {
        let out = dir(name)
        await setAppearance(scene, dark: true)
        let pickedBefore = MapLookChoice.picked
        MapLookChoice.picked = .flat
        let frs = framings(scene)
        let start = frs[0].position
        scene.proofBegin()
        scene.proofSetCamera(start, scale: 2.0)
        _ = stepToRest(scene, min: 120)
        let mid = CGPoint(x: scene.hookSize.width / 2, y: scene.hookSize.height / 2)
        let first = scene.proofFrame()
        var lines: [String] = []
        let ids = first.orbs.map { "\"\(esc($0.id))\"" }.joined(separator: ",")
        lines.append("{\"kind\":\"replay\",\"platform\":\"\(platform)\",\"dt\":\(dt),\"frames\":\(replayFrames)"
            + ",\"size\":[\(f(scene.hookSize.width)),\(f(scene.hookSize.height))],\"fields\":\(replayFields)"
            + ",\"halos\":[\(scene.proofHaloIDs.map { "\"\($0)\"" }.joined(separator: ","))]"
            + ",\"hashSeed\":\"\(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] ?? "")\",\"ids\":[\(ids)]}")
        var maxActions = 0, maxTitles = 0, minScale = CGFloat.infinity
        let idList = first.orbs.map(\.id)
        _ = takeHaptics()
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
            lines.append("{\"f\":\(k)," + replayFrameJSON(fr, ids: idList, haptics: takeHaptics()) + "}")
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("replay.jsonl"), atomically: true, encoding: .utf8)
        log("replay frames=\(replayFrames) orbs=\(first.orbs.count) minScale=\(f(minScale)) maxTitles=\(maxTitles) maxActions=\(maxActions)")
        // 2d · 1.0 — the action-driven paths, each from its own start (proofBegin), same launch, same clock.
        runCurves(scene, out: out)
        runScenarios(scene, out: out)
        scene.proofEnd()
        MapLookChoice.picked = pickedBefore
        log("clock \(scene.proofClockLine)")
        if MapProofClock.refused > 0 { log("FAIL — the renderer refused \(MapProofClock.refused) steps (actions not evaluated there)") }
        log("done \(out.path)")
    }

    // MARK: 2d · 1.0 — SpriteKit's own tween curves (what step 1.3 matches)

    /// Seven probe nodes (never drawn) start the SKActions the Map uses, at the same synthetic frame, and every frame
    /// logs their value: proves the actions run on the harness's clock (two launches equal) and measures each curve.
    static func runCurves(_ hooks: any MapDebugHooks, out: URL) {
        // 2d · 2.0 — SpriteKit's own curves: today's Map only.
        guard let scene = hooks as? CorpusPhysicsScene else { log("curves skipped — not SpriteKit"); return }
        scene.proofBegin()
        let specs: [(name: String, make: () -> SKAction)] = [
            ("linear-1.0", { SKAction.move(to: CGPoint(x: 1000, y: 0), duration: 1.0) }),
            ("spring-easeOut-0.35", { let a = SKAction.move(to: CGPoint(x: 1000, y: 0), duration: 0.35); a.timingMode = .easeOut; return a }),
            ("keyzoom-easeInEaseOut-0.3", { let a = SKAction.move(to: CGPoint(x: 1000, y: 0), duration: 0.3); a.timingMode = .easeInEaseOut; return a }),
            ("relayout-easeOut-1.5", { let a = SKAction.move(to: CGPoint(x: 1000, y: 0), duration: 1.5); a.timingMode = .easeOut; return a }),
            ("dropIn-easeOut-0.45", { let a = SKAction.move(to: CGPoint(x: 1000, y: 0), duration: 0.45); a.timingMode = .easeOut; return a }),
            ("scale-easeInEaseOut-0.3", { let a = SKAction.scale(to: 2, duration: 0.3); a.timingMode = .easeInEaseOut; return a }),
            ("custom-0.55", { SKAction.customAction(withDuration: 0.55) { n, e in n.position.x = e * 1000 } }),
        ]
        let probes = specs.map { _ -> SKNode in let n = SKNode(); n.name = "proofProbe"; scene.addChild(n); return n }
        var lines = ["{\"kind\":\"curves\",\"platform\":\"\(platform)\",\"dt\":\(dt),\"start\":10,\"names\":[" + specs.map { "\"\($0.name)\"" }.joined(separator: ",") + "]}"]
        let t0 = MapProofClock.t
        for k in 0..<220 {
            if k == 10 { for (i, s) in specs.enumerated() { probes[i].run(s.make()) } }
            scene.proofStep(dt: dt)
            let v = probes.enumerated().map { i, n in specs[i].name.hasPrefix("scale") ? f(n.xScale) : f(n.position.x) }
            lines.append("{\"f\":\(k),\"t\":\(String(format: "%.6f", MapProofClock.t - t0)),\"v\":[\(v.joined(separator: ","))]}")
        }
        probes.forEach { $0.removeFromParent() }
        // Does a SpriteKit frame round a node's place? One node with a static body like the orbs', one without, both at
        // the same unrepresentable-in-Float x, stepped 3 frames.
        let withBody = SKNode(), without = SKNode()
        let x0: CGFloat = 1520.4558123
        withBody.position = CGPoint(x: x0, y: -x0); without.position = CGPoint(x: x0, y: -x0)
        let body = SKPhysicsBody(circleOfRadius: 30); body.isDynamic = false; body.affectedByGravity = false
        withBody.physicsBody = body
        scene.addChild(withBody); scene.addChild(without)
        for _ in 0..<3 { scene.proofStep(dt: dt) }
        log(String(format: "curves place round-trip: static body x=%.7f y=%.7f · no body x=%.7f (set %.7f)",
                   withBody.position.x, withBody.position.y, without.position.x, x0))
        withBody.removeFromParent(); without.removeFromParent()
        _ = takeHaptics()
        try? (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("curves.jsonl"), atomically: true, encoding: .utf8)
        log("curves frames=220 probes=\(specs.count)")
    }

    // MARK: 2d · 1.0 — the action-driven scenarios

    /// One scenario: from its own start (`proofBegin`, the camera set, stepped to rest), `frames` frames on the fixed
    /// clock; `input(k)` runs before frame k is stepped and names what it did (logged with the frame). Every frame logs
    /// the camera, every orb of `ids` (x, y, scale, diameter, title, alpha), pills, the card's 8 values, hover ring +
    /// tag, haptics, the haptic nearest, the busy reason. → `scenario-<name>.jsonl`.
    static func runScenario(_ scene: any MapDebugHooks, out: URL, name: String, camera: CGPoint, scale: CGFloat,
                            frames: Int, extraIDs: [String] = [], info: String = "", _ input: (Int) -> String?) {
        scene.proofBegin()
        scene.proofSetCamera(camera, scale: scale)
        _ = stepToRest(scene, min: 120)
        _ = takeHaptics()
        let ids = Array(Set(scene.proofFrame().orbs.map(\.id) + extraIDs)).sorted()
        var lines = ["{\"kind\":\"scenario\",\"name\":\"\(name)\",\"platform\":\"\(platform)\",\"dt\":\(dt),\"frames\":\(frames)"
            + ",\"size\":[\(f(scene.hookSize.width)),\(f(scene.hookSize.height))],\"start\":[\(f(camera.x)),\(f(camera.y)),\(f(scale))]"
            + ",\"fields\":\(replayFields)" + (info.isEmpty ? "" : ",\(info)")
            + ",\"hashSeed\":\"\(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] ?? "")\""
            + ",\"ids\":[\(ids.map { "\"\(esc($0))\"" }.joined(separator: ","))]}"]
        var events = 0, haptics = 0, maxActions = 0, busy = Set<String>()
        for k in 0..<frames {
            let e = input(k)
            scene.proofStep(dt: dt)
            let fr = scene.proofFrame()
            let hp = takeHaptics()
            haptics += hp.count; maxActions = max(maxActions, fr.actions)
            if let e { events += 1; _ = e }
            if let r = fr.extras.range(of: "\"b\":\"") { busy.insert(String(fr.extras[r.upperBound...].prefix { $0 != "\"" })) }
            lines.append("{\"f\":\(k),\"e\":\(e.map { "\"\(esc($0))\"" } ?? "null")," + replayFrameJSON(fr, ids: ids, haptics: hp) + "}")
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("scenario-\(name).jsonl"), atomically: true, encoding: .utf8)
        log("scenario \(name) frames=\(frames) orbs=\(ids.count) events=\(events) haptics=\(haptics) maxActions=\(maxActions) busy=\(busy.sorted())")
    }

    static func runScenarios(_ scene: any MapDebugHooks, out: URL) {
        let frs = framings(scene)
        let overview = frs[0].position, pick = frs[1].position
        let homes = scene.proofHomes
        let pickID = homes.filter { $0.value == pick }.map(\.key).sorted().first ?? homes.keys.sorted()[0]
        let w = scene.hookSize.width, h = scene.hookSize.height
        let mid = CGPoint(x: w / 2, y: h / 2)
        let bounds = scene.proofPanBounds

        // The spring at the pan boundary: a scroll drags the camera out past the disc (rubber band) and lets go (the
        // spring, an SKAction, 0.35 s easeOut); a diagonal drag with a lift velocity (Mac: a coast); a coast across the
        // boundary (the coast hands over to the spring).
        let edge = CGPoint(x: bounds.centre.x + bounds.limit * 0.9, y: bounds.centre.y)
        runScenario(scene, out: out, name: "spring", camera: edge, scale: 2.0, frames: 480,
                    info: "\"bounds\":[\(f(bounds.centre.x)),\(f(bounds.centre.y)),\(f(bounds.limit))]") { k in
            switch k {
            case 20: scene.proofGestureBegan(); scene.proofPan(by: CGPoint(x: -8, y: 0)); return "drag out"
            case 21..<80: scene.proofPan(by: CGPoint(x: -8, y: 0)); return nil
            case 80: scene.proofGestureEnded(); return "release (spring)"
            case 200: scene.proofGestureBegan(); scene.proofPan(by: CGPoint(x: -6, y: 6)); return "drag diagonal"
            case 201..<230: scene.proofPan(by: CGPoint(x: -6, y: 6)); return nil
            case 230: scene.proofGestureEnded(velocity: CGPoint(x: -900, y: 900)); return "release with velocity"
            case 340: scene.proofCoast(CGPoint(x: -24, y: 0)); return "coast across"
            default: return nil
            }
        }

        // ⌘+ / ⌘− / ⌘0: keyboard zoom glides (SKAction group, 0.3 s easeInEaseOut), one interrupted by the next, and one
        // taken over by a scroll.
        runScenario(scene, out: out, name: "keyzoom", camera: overview, scale: 1.5, frames: 480) { k in
            switch k {
            case 30: scene.proofKeyboard(.zoomIn); return "zoomIn"
            case 90: scene.proofKeyboard(.zoomIn); return "zoomIn"
            case 110: scene.proofKeyboard(.zoomOut); return "zoomOut (interrupts)"
            case 220: scene.proofKeyboard(.zoomFit); return "zoomFit"
            case 330: scene.proofKeyboard(.zoomIn); return "zoomIn"
            case 345: scene.proofGestureBegan(); scene.proofPan(by: CGPoint(x: 3, y: -2)); return "scroll takes over"
            case 346..<370: scene.proofPan(by: CGPoint(x: 3, y: -2)); return nil
            case 370: scene.proofGestureEnded(); return "scroll ends"
            default: return nil
            }
        }

        // The graze haptic: the nearest orb changes under a pan at three speeds (the fast one inside the 50 ms throttle).
        runScenario(scene, out: out, name: "graze", camera: pick, scale: 0.75, frames: 360) { k in
            switch k {
            case 20..<140: scene.proofPan(by: CGPoint(x: 1.0, y: 0.3)); return k == 20 ? "pan slow" : nil
            case 140..<200: scene.proofPan(by: CGPoint(x: 6, y: -2)); return k == 140 ? "pan fast" : nil
            case 200..<320: scene.proofPan(by: CGPoint(x: -0.5, y: 0.8)); return k == 200 ? "pan slower" : nil
            default: return nil
            }
        }

        // Hover: the pointer sweeps across the Map (ring + tag on each orb it crosses), holds while the Map pans under
        // it (the overlay follows its orb), leaves, then sweeps diagonally while zooming in (the tag hides once the orb
        // is big enough for its own title).
        runScenario(scene, out: out, name: "hover", camera: pick, scale: 1.6, frames: 600) { k in
            switch k {
            case 20..<260:
                let u = CGFloat(k - 20) / 240
                scene.proofHover(at: CGPoint(x: w * (0.15 + 0.7 * u), y: h * (0.5 + 0.1 * sin(u * 6 * .pi))))
                return k == 20 ? "sweep" : nil
            case 260..<380: scene.proofPan(by: CGPoint(x: 1.5, y: 0)); return k == 260 ? "pan under the pointer" : nil
            case 380: scene.proofHover(at: nil); return "leave"
            case 400..<520:
                let u = CGFloat(k - 400) / 120
                scene.proofHover(at: CGPoint(x: w * (0.3 + 0.4 * u), y: h * (0.3 + 0.4 * u)))
                scene.proofZoom(by: pow(0.4, 1.0 / 120), at: mid)
                return k == 400 ? "sweep + zoom in" : nil
            case 560: scene.proofHover(at: nil); return "leave"
            default: return nil
            }
        }

        // A card: open on the titled orb nearest the layout centre, hop to its nearest titled neighbour, close (the 8
        // values every frame; Mac: MacCardMorph's timing on the frame clock).
        let titled = scene.proofTitledIDs
        let a = pickID
        let b = homes.filter { titled.contains($0.key) && $0.key != a }
            .min { x, y in
                let dx = hypot(x.value.x - pick.x, x.value.y - pick.y), dy = hypot(y.value.x - pick.x, y.value.y - pick.y)
                return dx != dy ? dx < dy : x.key < y.key
            }?.key ?? a
        #if targetEnvironment(macCatalyst)
        let cardInfo = "\"card\":[\"\(a)\",\"\(b)\"],\"macTiming\":\(MacCardMorph.usesMacTiming)"
        #else
        let cardInfo = "\"card\":[\"\(a)\",\"\(b)\"]"
        #endif
        runScenario(scene, out: out, name: "card", camera: pick, scale: 1.0, frames: 600, info: cardInfo) { k in
            switch k {
            case 30: scene.proofCard(a); return "open"
            case 210: scene.proofCard(b); return "hop"
            case 390: scene.proofCard(nil); return "close"
            default: return nil
            }
        }

        // The mutating ones last (each puts the library back at its end).
        guard !scene.proofHasUberNodes else { log("WARN — über-nodes on the Map: skipping the add / relayout scenarios"); return }
        let lib = scene.proofLibrary

        // An entry added: today's drop-in (0.45 s easeOut from 60 pt above), the ripple (0.55 s), the newcomer halo (on
        // the frame clock) and the drop-in haptic; then removed again.
        let newID = "PROOF-ADDED-0001"
        if let src = lib.nodes.first(where: { $0.id == a }), let data = try? JSONEncoder().encode(src),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj["id"] = newID
            obj["title"] = "Proof entry"
            if let d2 = try? JSONSerialization.data(withJSONObject: obj), let node = try? JSONDecoder().decode(Node.self, from: d2) {
                var pos = lib.positions, radii = lib.radii
                let p = lib.positions[a] ?? CanvasPosition(x: 0, y: 0)
                pos[newID] = CanvasPosition(x: p.x + 60, y: p.y - 40)
                radii[newID] = lib.radii[a] ?? 30
                runScenario(scene, out: out, name: "added", camera: pick, scale: 1.0, frames: 420, extraIDs: [newID]) { k in
                    switch k {
                    case 30: scene.proofSync(nodes: [node] + lib.nodes, positions: pos, radii: radii, newNodeID: newID); return "add"
                    case 300: scene.proofSync(nodes: lib.nodes, positions: lib.positions, radii: lib.radii, newNodeID: nil); return "remove"
                    default: return nil
                    }
                }
            } else { log("WARN — could not make the added entry") }
        }

        // An Analyze relayout: a third of the orbs move one way, a third another (> 5 pt: the 1.5 s easeOut tween) and
        // every 11th grows 25 % (the 1.5 s scale tween); then the layout goes back (the same tweens home).
        let order = lib.nodes.map(\.id).sorted()
        var moved = lib.positions, grown = lib.radii
        for (i, id) in order.enumerated() {
            guard let p = lib.positions[id] else { continue }
            if i % 3 == 0 { moved[id] = CanvasPosition(x: p.x + 48, y: p.y - 32) }
            if i % 3 == 1 { moved[id] = CanvasPosition(x: p.x - 24, y: p.y + 40) }
            if i % 11 == 0, let r = lib.radii[id] { grown[id] = r * 1.25 }
        }
        runScenario(scene, out: out, name: "relayout", camera: overview, scale: 1.2, frames: 630) { k in
            switch k {
            case 30: scene.proofSync(nodes: lib.nodes, positions: moved, radii: grown, newNodeID: nil); return "analyze"
            case 330: scene.proofSync(nodes: lib.nodes, positions: lib.positions, radii: lib.radii, newNodeID: nil); return "back"
            default: return nil
            }
        }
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
