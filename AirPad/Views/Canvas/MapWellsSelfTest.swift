#if DEBUG
import UIKit

/// 2d · stage 3 — `-MapWellsSelfTest` (with `-OpenMap -MapHeatSim normal`; Today, or `-MapRenderer new`; Mac and iPhone
/// Simulator; harness clock, offscreen, works with the screen locked). Design `sweep-2d/stage3-design.md` §4. For each
/// appearance, the two harness framings (overview; zoom = a titled orb at scale 0.75), each stepped to rest:
///   (1) Today: the field the scene holds = the shared builder run on the scene's own last inputs (its bytes come from
///       `MapWellsField`, no second copy). New: the field it holds = the shared builder run afresh on the model at rest.
///       Both: INFO "afresh vs held" (Today builds BEFORE the frame's grow / push-apart and its dirty set has no "fades or
///       sizes changed", so after the harness's camera jump it can hold a field one step behind the model).
///   (3) Zoomed out (overview): every packed weight 0 → the builder says off (mode 0). New: the grid's mode is 0. Positive
///       control: the zoom framing packs a weight > 0 and draws mode 3.
/// Each framing logs the held and afresh fields' FNV-1a hashes, so two launches (Today, New) compare byte for byte.
struct MapWellsDebugState {
    var mode: Float = -1
    var rippleAmt: Float = -1
    /// The field the Map last built (bytes), and the largest weight of the set it was built from.
    var last: [UInt8] = []
    var lastMaxW = 0.0
    /// Today: the shared builder on the scene's own last inputs.
    var rebuiltFromLast: [UInt8]?
    /// The shared builder afresh on the model as it is now (nil = the warp draws nothing).
    var fresh: [UInt8]?
    var maxW = 0.0
    var titles = 0
    var packed = 0
}

@MainActor
enum MapWellsSelfTest {
    static func hash(_ b: [UInt8]) -> String {
        guard !b.isEmpty else { return "-" }
        var h: UInt64 = 0xcbf29ce484222325
        for x in b { h = (h ^ UInt64(x)) &* 0x100000001b3 }
        return String(format: "%016llx", h)
    }

    /// Bytes that differ (per channel R G B A) and the largest difference.
    static func delta(_ a: [UInt8], _ b: [UInt8]) -> (count: Int, ch: [Int], max: Int) {
        guard a.count == b.count else { return (max(a.count, b.count), [0, 0, 0, 0], 255) }
        var ch = [0, 0, 0, 0], m = 0
        for i in a.indices where a[i] != b[i] { ch[i % 4] += 1; m = max(m, abs(Int(a[i]) - Int(b[i]))) }
        return (ch.reduce(0, +), ch, m)
    }
    static func describe(_ d: (count: Int, ch: [Int], max: Int), of n: Int) -> String {
        "\(d.count) bytes differ of \(n) (R \(d.ch[0]) G \(d.ch[1]) B \(d.ch[2]), max Δ \(d.max))"
    }

    static func state(_ hooks: any MapDebugHooks) -> MapWellsDebugState? {
        if let s = hooks as? CorpusPhysicsScene { return s.debugWells }
        return nil
    }

    static func run() async -> String {
        guard let hooks = MapHost.debugCurrent, hooks.proofHomes.count > 1 else { return "[MapWellsSelfTest] FAIL — no Map" }
        guard state(hooks) != nil else { return "[MapWellsSelfTest] FAIL — this Map has no wells hook" }
        let today = hooks is CorpusPhysicsScene
        var lines: [String] = ["INFO renderer \(today ? "today" : "new") · size \(Int(hooks.hookSize.width))×\(Int(hooks.hookSize.height))"
                               + " · heat stressed \(MapHeatGuard.shared.stressed ? 1 : 0) · Gravity \(MapWells.userOn ? "on" : "off")"]
        func row(_ n: String, _ ok: Bool, _ d: String) { lines.append("\(ok ? "PASS" : "FAIL") \(n) — \(d)") }
        let frs = MapProofHarness.framings(hooks)
        for dark in [true, false] {
            if MapProofClock.owns { hooks.proofEnd() }
            await MapProofHarness.setAppearance(hooks, dark: dark)
            let g = dark ? "dark" : "light"
            for fr in frs {
                hooks.proofBegin()
                hooks.proofSetCamera(fr.position, scale: fr.scale)
                let k = MapProofHarness.stepToRest(hooks)
                guard let s = state(hooks) else { continue }
                lines.append(String(format: "INFO %@ %@ frames %d · mode %.0f · maxW afresh %.4f · held built from maxW %.4f · packed %d · titles %d",
                                    fr.name, g, k, s.mode, s.maxW, s.lastMaxW, s.packed, s.titles)
                             + " · field held \(hash(s.last)) afresh \(hash(s.fresh ?? []))")
                if let f = s.fresh, !s.last.isEmpty {
                    lines.append("INFO \(fr.name) \(g) afresh vs held: " + describe(delta(f, s.last), of: f.count))
                }
                if today, fr.name == "zoom" {
                    if let r = s.rebuiltFromLast {
                        row("(1) \(g) zoom: the field the scene holds = the shared builder on its own last inputs",
                            delta(r, s.last).count == 0 && !r.isEmpty, describe(delta(r, s.last), of: r.count))
                    } else {
                        row("(1) \(g) zoom: the field the scene holds = the shared builder on its own last inputs", false, "no inputs")
                    }
                } else if !today, fr.name == "zoom" {
                    if let f = s.fresh {
                        row("(1) \(g) zoom: the field New holds = the shared builder afresh on the model at rest",
                            delta(f, s.last).count == 0, describe(delta(f, s.last), of: f.count))
                    } else {
                        row("(1) \(g) zoom: the field New holds = the shared builder afresh on the model at rest", false, "no field")
                    }
                }
                if fr.name == "overview" {
                    if today {
                        row("(3) \(g) overview: zoomed out, every weight 0 → the builder says off (mode 0)",
                            s.maxW <= 0.002 && s.fresh == nil, String(format: "maxW %.4f", s.maxW))
                        lines.append(String(format: "INFO (3) %@ overview: the scene's grid mode %.0f%@", g, s.mode,
                                            s.mode > 0 ? String(format: " (its last field was built from weights up to %.4f: before the frame's grow)", s.lastMaxW) : ""))
                    } else {
                        row("(3) \(g) overview: zoomed out, every weight 0 → mode 0", s.maxW <= 0.002 && s.fresh == nil && s.mode == 0,
                            String(format: "maxW %.4f, mode %.0f", s.maxW, s.mode))
                    }
                } else {
                    row("(3) \(g) zoom: control, a weight > 0 → mode 3", s.maxW > 0.002 && s.mode == 3,
                        String(format: "maxW %.4f, mode %.0f", s.maxW, s.mode))
                }
            }
        }
        hooks.proofEnd()
        return MapNewMapSelfTest.head("MapWellsSelfTest", lines)
    }
}
#endif
