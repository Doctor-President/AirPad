// Good Flow 1 · `-GoodFlowSelfTest` (DEBUG): the GPU checks, run at launch before the library is touched, then exit.
// Writes to Caches/gf1-selftest/: bench/<case>__<entry>__<theme>.png (the port at the bench's own uniforms, for
// tools/compare.py against the bench's reference stills), fit/… (frame-fit contact stills), result.json. Checks:
//   tint none = AirPad's page, exactly (pixel by pixel over the bare paper), with tint 1 as the positive control;
//   frame-fit off and on-at-scale-1 on the phone band = the same pixels; the still cache's dropped-request rule;
//   GPU ms per detail still (offscreen: an indication, not T's conditions).
#if DEBUG
import Foundation
import UIKit
import ImageIO
import simd
import SwiftUI
import UniformTypeIdentifiers

enum GoodFlowSelfTest {
    static func runIfAsked() {
        if UserDefaults.standard.bool(forKey: "GoodFlowSelfTestClean") {   // remove this run's output, then exit
            let out = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("gf1-selftest")
            try? FileManager.default.removeItem(at: out)
            print("GoodFlowSelfTestClean removed=\(!FileManager.default.fileExists(atPath: out.path))")
            exit(0)
        }
        guard UserDefaults.standard.bool(forKey: "GoodFlowSelfTest") else { return }
        let r = run()
        NSLog("GoodFlowSelfTest %@", r)
        print("GoodFlowSelfTest " + r)
        exit(0)
    }

    /// The bench's six entries (look.json) and their bench pool tables (T's bench draw, headless Chrome on the M1 Max).
    static let bench: [(String, GoodFlowSignals, [[Float]])] = [
        ("e0", GoodFlowSignals(hue: 77, mass: 0.08, parts: 4.22, conn: 0.66, tempo: 0.96, amp: 0.36, patina: 0.64, seed: 0.144), [[0.0859375, 0.54296875, 0.8828125], [0.10205078125, 0.4296875, 0.484375], [0.10546875, 0.47265625, 0.41162109375], [0.19140625, 0.83984375, 0.98828125], [0.9599609375, 0.158203125, 0.59765625], [0.6875, 0.4296875, 0.265625]]),
        ("e1", GoodFlowSignals(hue: 25, mass: 0.05, parts: 1.0, conn: 0.1, tempo: 0.15, amp: 0.15, patina: 0.1, seed: 0.611), [[0.9453125, 0.951171875, 0.64990234375], [0.7786865234375, 0.08203125, 0.29296875], [0.23046875, 0.078125, 0.828125], [0.40625, 0.67578125, 0.232421875], [0.248291015625, 0.77117919921875, 0.07421875], [0.421875, 0.08203125, 0.65234375]]),
        ("e2", GoodFlowSignals(hue: 140, mass: 0.25, parts: 2.0, conn: 0.3, tempo: 0.45, amp: 0.35, patina: 0.3, seed: 0.287), [[0, 0.8125, 0.32421875], [0.6201171875, 0.20703125, 0.1708984375], [0.23046875, 0.7890625, 0.46484375], [0.890625, 0.7666015625, 0.7509765625], [0.06640625, 0.19921875, 0.95703125], [0.9375, 0.24609375, 0.32421875]]),
        ("e3", GoodFlowSignals(hue: 205, mass: 0.5, parts: 3.0, conn: 0.5, tempo: 0.65, amp: 0.55, patina: 0.5, seed: 0.433), [[0.388671875, 0.52734375, 0.7890625], [0.18359375, 0.369140625, 0.283203125], [0.51171875, 0.56640625, 0.89453125], [0.1015625, 0.99609375, 0.56640625], [0.916015625, 0.0546875, 0.90966796875], [0.53125, 0.724609375, 0.046875]]),
        ("e4", GoodFlowSignals(hue: 285, mass: 0.8, parts: 4.6, conn: 0.8, tempo: 0.3, amp: 0.75, patina: 0.85, seed: 0.759), [[0.9609375, 0.53515625, 0.322265625], [0.642578125, 0.203125, 0.87890625], [0.0517578125, 0.7470703125, 0.814453125], [0.68359375, 0.64453125, 0.884765625], [0.119140625, 0.78125, 0.9296875], [0.7685546875, 0.9765625, 0.2392578125]]),
        ("e5", GoodFlowSignals(hue: 340, mass: 1.0, parts: 5.0, conn: 0.95, tempo: 0.1, amp: 0.95, patina: 1.0, seed: 0.902), [[0.046875, 0.3828125, 0.1640625], [0.625, 0.0234375, 0.80615234375], [0.7587890625, 0.34375, 0.26953125], [0.35546875, 0.35546875, 0.333984375], [0.5859375, 0.1484375, 0.984375], [0.53466796875, 0.85546875, 0.49609375]]),
    ]

    static func hex(_ v: UInt32) -> SIMD3<Double> {
        SIMD3(Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF)) / 255
    }
    static func gamma(_ lin: SIMD3<Double>) -> SIMD3<Double> { SIMD3(pow(lin.x, 1 / 2.2), pow(lin.y, 1 / 2.2), pow(lin.z, 1 / 2.2)) }

    static func writePNG(_ img: CGImage, _ url: URL) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    static func run() -> String {
        let fm = FileManager.default
        let out = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("gf1-selftest")
        try? fm.removeItem(at: out)
        for d in ["bench", "bench-cpu", "fit", "tint"] { try? fm.createDirectory(at: out.appendingPathComponent(d), withIntermediateDirectories: true) }
        let R = GoodFlowStillRenderer()
        var result: [String: Any] = ["device": GoodFlowRenderer.shared.device.name]
        var fails: [String] = []

        // 1 · the bench's detail cases at the bench's own uniforms: the page = the bench's page, tint 1, frame-fit 0.
        let cases: [(String, Int, Int, Double)] = [("detail-iphone", 440, 262, 3), ("detail-mac", 1728, 252, 2)]
        var benchMs: [String: Double] = [:]
        for (name, wPt, hPt, sc) in cases {
            for (id, sig, pools) in bench {
                for theme in [GoodFlowTheme.light, .dark] {
                    let pageLin: SIMD3<Double> = theme == .light ? SIMD3(0.83, 0.83, 0.82) : SIMD3(0.0012, 0.0012, 0.0018)
                    let F = GoodFlowFraming(zoom: 1, posX: 0, posY: 0, fit: 0, tint: 1, glass: true, edgeBend: true)
                    for (dir, table) in [("bench", pools.map { SIMD3<Float>($0[0], $0[1], $0[2]) } as [SIMD3<Float>]?), ("bench-cpu", nil)] {
                        let u = GFUniforms.detail(widthPx: Int(Double(wPt) * sc), heightPx: Int(Double(hPt) * sc), scale: sc, signals: sig,
                                                  theme: theme, page: gamma(pageLin), framing: F, pools: table)
                        guard let res = R.render(u, variant: .A) else { fails.append("render \(name) \(id)"); continue }
                        writePNG(res.image, out.appendingPathComponent("\(dir)/\(name)__\(id)__\(theme.rawValue).png"))
                        if dir == "bench" { benchMs["\(name)__\(id)__\(theme.rawValue)"] = res.gpuMs }
                    }
                }
            }
        }
        result["benchStills"] = benchMs.count

        // 2 · tint none = AirPad's page, exactly, on the bare paper of a wide band (zoom 1, frame-fit 0: two thirds paper).
        // Region: 40…300 pt from the left, 40 pt from the top to 40 pt above the foot (clear of the edge-bend rim light).
        var tint: [[String: Any]] = []
        let pages: [(String, UInt32, GoodFlowTheme)] = [("dark #1A1A1A", 0x1A1A1A, .dark), ("light #FFFFFA", 0xFFFFFA, .light),
                                                        ("dark custom #2B3A55", 0x2B3A55, .dark), ("light custom #F4E9D8", 0xF4E9D8, .light)]
        // The strict check uses a quiet entry (mass 0: no coverage floor; one pool): there the far band holds no pigment,
        // so it is the paper itself. The approved entry (mass 0.08) is reported beside it: its far band carries the
        // look's own faint wash (pres = Dl + 0.75·mass), which is the entry's colour, not the ground's tint.
        var quiet = bench[1].1; quiet.mass = 0; quiet.parts = 1
        for (entryName, sig) in [("quiet", quiet), ("e0", bench[0].1)] {
        for (label, h, theme) in pages {
            for t in [0.0, 1.0] {
                let F = GoodFlowFraming(zoom: 1, posX: 0, posY: 0, fit: 0, tint: t, glass: true, edgeBend: true)
                let (w, hh, sc) = (3456, 504, 2.0)
                let u = GFUniforms.detail(widthPx: w, heightPx: hh, scale: sc, signals: sig, theme: theme, page: hex(h), framing: F)
                guard let res = R.render(u, variant: .BD50) else { continue }
                let want = [UInt8((h >> 16) & 0xFF), UInt8((h >> 8) & 0xFF), UInt8(h & 0xFF)]
                var n = 0, off = 0, maxD = 0
                for y in stride(from: 80, to: hh - 80, by: 1) { for x in 80..<600 {
                    let i = (y * w + x) * 4; n += 1
                    let d0: Int = abs(Int(res.rgba[i]) - Int(want[0]))
                    let d1: Int = abs(Int(res.rgba[i + 1]) - Int(want[1]))
                    let d2: Int = abs(Int(res.rgba[i + 2]) - Int(want[2]))
                    let d = max(d0, max(d1, d2))
                    if d > 0 { off += 1 }; maxD = max(maxD, d)
                } }
                writePNG(res.image, out.appendingPathComponent("tint/\(entryName)-\(label.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "#", with: ""))-t\(Int(t)).png"))
                tint.append(["entry": entryName, "page": label, "tint": t, "pixels": n, "notEqual": off, "maxDiff": maxD])
                if entryName == "quiet" && t == 0 && off != 0 { fails.append("tint 0 ≠ page: \(label) (\(off) px, max \(maxD))") }
                if entryName == "quiet" && t == 1 && theme == .dark && off == 0 { fails.append("control: tint 1 equals the page (\(label)): the check sees nothing") }
            }
        }
        }
        result["tint"] = tint

        // 3 · frame-fit: on the phone band at scale 1 the dial changes nothing (exact zeros → the same pixels); on the Mac
        // band it moves the pools. Contact stills for e0–e5 at 1728 × 252 and 2245 × 241 pt, fit 0 / 0.5 / 1.
        var fitRows: [[String: Any]] = []
        for (id, sig, _) in bench {
            for (wPt, hPt, sc, z) in [(440.0, 262.0, 3.0, 1.0), (348.0, 213.0, 3.0, 1.0), (1728.0, 252.0, 2.0, 1.0), (1728.0, 252.0, 2.0, 1.5), (2245.0, 241.0, 2.0, 1.94)] {
                let F = GoodFlowFraming(zoom: z, posX: 0, posY: 0, fit: 1, tint: 1, glass: true, edgeBend: true)
                let u = GFUniforms.detail(widthPx: Int(wPt * sc), heightPx: Int(hPt * sc), scale: sc, signals: sig, theme: .light, page: hex(0xFFFFFA), framing: F)
                let off = GoodFlowFrameFit.offsets(u, fit: 1)
                let mag = off.map { simd_length($0) }.max() ?? 0
                fitRows.append(["entry": id, "band": "\(Int(wPt))x\(Int(hPt))", "zoom": z, "fitOn": Int(u.fitOn), "maxOffset": mag])
                if wPt < 500 && (u.fitOn != 0 || mag != 0) { fails.append("frame-fit moved the phone-shaped band (\(id) \(Int(wPt))×\(Int(hPt)))") }
            }
            for (wPt, hPt, z) in [(1728.0, 252.0, 1.5), (2245.0, 241.0, 1.94)] {
                for theme in [GoodFlowTheme.light, .dark] { for t in [0.0, 0.5, 1.0] {
                    let F = GoodFlowFraming(zoom: z, posX: 0, posY: 0, fit: t, tint: theme == .dark ? 0 : 1, glass: true, edgeBend: true)
                    let u = GFUniforms.detail(widthPx: Int(wPt * 2), heightPx: Int(hPt * 2), scale: 2, signals: sig, theme: theme,
                                              page: theme == .dark ? hex(0x1A1A1A) : hex(0xFFFFFA), framing: F)
                    if let res = R.render(u, variant: .BD50) {
                        writePNG(res.image, out.appendingPathComponent("fit/\(Int(wPt))x\(Int(hPt))__\(id)__\(theme.rawValue)__fit\(t).png"))
                    }
                } }
            }
        }
        // the phone band rendered at fit 0 and fit 1: byte-identical
        do {
            let sig = bench[0].1
            func px(_ t: Double) -> [UInt8] {
                let F = GoodFlowFraming(zoom: 1, posX: 0, posY: 0, fit: t, tint: 1, glass: true, edgeBend: true)
                return R.render(GFUniforms.detail(widthPx: 1320, heightPx: 786, scale: 3, signals: sig, theme: .light, page: hex(0xFFFFFA), framing: F), variant: .BD50)?.rgba ?? []
            }
            let same = px(0) == px(1)
            result["fitPhoneIdentical"] = same
            if !same { fails.append("phone band: frame-fit 1 changed pixels at scale 1") }
        }
        result["fit"] = fitRows

        // 4 · the still cache: a dropped request leaves in-flight (spike round 2's Cards break).
        do {
            let F = GoodFlowFraming()
            func key(_ hue: Double) -> (GoodFlowStillCache.Key, GoodFlowPictureSpec) {
                var s = bench[0].1; s.hue = hue
                let spec = GoodFlowPictureSpec(signals: s, theme: .light, page: hex(0xFFFFFA), framing: F, fadeFoot: false, variant: .BD50)
                return (GoodFlowStillCache.Key(spec: spec, wPx: 200, hPx: 40), spec)
            }
            let (a, sa) = key(10), (b, sb) = key(20)
            MainActor.assumeIsolated {
                let c = GoodFlowStillCache.shared
                c.request(a, spec: sa, scale: 2)          // starts drawing
                c.request(b, spec: sb, scale: 2)          // queued
                c.dropPending()                           // the screen went away: b dropped
                let afterDrop = c.inFlight.contains(b)
                c.request(b, spec: sb, scale: 2)          // asked again before the queue drained
                let requeued = c.pendingCount == 1 && c.inFlight.contains(b)
                result["cacheDroppedLeavesInFlight"] = !afterDrop
                result["cacheRequeued"] = requeued
                if afterDrop || !requeued { fails.append("still cache: a dropped request stayed in flight") }
            }
        }

        // 5 · GPU ms per detail still (median of 5, offscreen, this device; an indication only).
        var timing: [String: Double] = [:]
        for (name, w, h, sc) in [("iphone 440x262@3", 1320, 786, 3.0), ("iphone 440x262@2", 880, 524, 2.0), ("mac 1728x252@2", 3456, 504, 2.0), ("mac 2245x241@2", 4490, 482, 2.0)] {
            for v in [GoodFlowVariant.A, .BD50] {
                let F = GoodFlowFraming(zoom: name.hasPrefix("mac") ? 1.5 : 1, posX: 0, posY: 0, fit: 1, tint: 0, glass: true, edgeBend: true)
                let u = GFUniforms.detail(widthPx: w, heightPx: h, scale: sc, signals: bench[0].1, theme: .dark, page: hex(0x1A1A1A), framing: F)
                _ = R.render(u, variant: v)
                let ms: [Double] = (0..<5).compactMap { (_: Int) -> Double? in R.render(u, variant: v)?.gpuMs }.sorted()
                timing["\(name) \(v.rawValue)"] = ms.isEmpty ? -1 : ms[ms.count / 2]
            }
        }
        result["gpuMsMedian"] = timing
        result["fails"] = fails
        result["pass"] = fails.isEmpty
        if let d = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out.appendingPathComponent("result.json"))
        }
        return (fails.isEmpty ? "PASS" : "FAIL \(fails)") + " → " + out.path
    }
}
// List thumb rim (2026-12-17) · `-GoodFlowEdgeSweep YES` (DEBUG): every small and large Good Flow surface's picture, built by
// the same spec function its view calls, at that surface's size (2 px/pt, the stills' cap), light and dark, three bench
// entries; each drawn as built and with the glass layer off (`framing.glass = false`, the control). The difference is the
// glass's own contribution: its rim light along the top and side edges (and its edge shade). Per surface: the band's peak
// lift (/255, sRGB), its width (px over 4/255), top / left / right / bottom. Also the thumbnail as the seam fix left it
// (glass on) = the band T saw. Writes Caches/gf-edge-sweep/<surface>__<entry>__<theme>__{built,noglass}.png + result.json.
@MainActor
enum GoodFlowEdgeSweep {
    static func runIfAsked() {
        guard UserDefaults.standard.bool(forKey: "GoodFlowEdgeSweep") else { return }
        let r = run()
        NSLog("GoodFlowEdgeSweep %@", r); print("GoodFlowEdgeSweep " + r)
        exit(0)
    }

    private static func srgb(_ c: Color, dark: Bool) -> SIMD3<Double> {
        var env = EnvironmentValues(); env.colorScheme = dark ? .dark : .light
        return c.goodFlowSRGB(in: env)
    }

    /// (name, platform note, width pt, height pt, spec builder)
    private static func surfaces() -> [(String, Double, Double, (GoodFlowSignals, Bool) -> GoodFlowPictureSpec)] {
        let gf = GoodFlowSettings.shared
        let entry: (GoodFlowSignals, Bool) -> GoodFlowPictureSpec = { s, d in GoodFlowCardPicture.spec(signals: s, dark: d, settings: gf) }
        let detail: (GoodFlowSignals, Bool) -> GoodFlowPictureSpec = { s, d in
            GoodFlowDetailHero.spec(signals: s, theme: d ? .dark : .light, page: srgb(AppearancePalette.bgBase, dark: d), settings: gf)
        }
        let beforeFix: (GoodFlowSignals, Bool) -> GoodFlowPictureSpec = { s, d in   // a5dab256's thumbnail: glass still on
            var sp = GoodFlowCardPicture.thumbnailSpec(signals: s, dark: d, settings: gf); sp.framing.glass = gf.glass; return sp
        }
        let card: (Double, Double) -> (GoodFlowSignals, Bool) -> GoodFlowPictureSpec = { frac, corner in { s, d in
            GoodFlowCardFill.spec(signals: s, dark: d, page: srgb(GoodFlowCardFill.ground(dark: d), dark: d), heroFrac: frac, cornerPt: corner) } }
        let band: (Double, Double) -> (GoodFlowSignals, Bool) -> GoodFlowPictureSpec = { w, h in { s, d in   // GoodFlowBandStill.spec
            var f = gf.framing(d ? .dark : .light); f.zoom = max(w, h) / max(min(w, h), 1); f.posX = 0; f.posY = 0; f.fit = 0
            return GoodFlowPictureSpec(signals: s, theme: d ? .dark : .light, page: srgb(AppearancePalette.bgBase, dark: d), framing: f,
                                       fadeFoot: false, variant: gf.variant) } }
        let mapHero = GoodFlowCardPicture.heroSize(cardWidth: 280, dark: false)
        let carHero = GoodFlowCardPicture.heroSize(cardWidth: 190, dark: false)
        return [
            ("listThumb-macList", 40, 40, { s, d in GoodFlowCardPicture.thumbnailSpec(signals: s, dark: d, settings: gf) }),
            ("listThumb-beforeFix", 40, 40, beforeFix),
            ("todayTile-macPickUp", 260, 96, entry),
            ("mapCard-hero", Double(mapHero.width), Double(mapHero.height), entry),
            ("carouselCard-hero", Double(carHero.width), Double(carHero.height), entry),
            ("verticalCard-column", 120, 130, entry),
            ("cardsGrid-iPhoneTile", 170, 236, card(0.6, 14)),
            ("cardsGrid-macCard", 240, 336, card(0.6, 14)),
            ("entryHero-iPhone", 402, 262, detail),
            ("entryHero-mac", 900, 200, detail),
            ("quickCapture-iPhone", 402, 262, detail),
            ("scrolledBand-iPhone", 402, 110, band(402, 110)),
        ]
    }

    /// The band: per side, the mean signed difference (built − control, sRGB /255) of each row / column inward from the edge,
    /// over the middle half of that side; peak = the largest, width = px from the edge while the lift stays ≥ 4/255.
    private static func band(_ a: [UInt8], _ b: [UInt8], _ w: Int, _ h: Int) -> [String: [String: Double]] {
        func d(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * 4
            return (Double(a[i]) - Double(b[i]) + Double(a[i + 1]) - Double(b[i + 1]) + Double(a[i + 2]) - Double(b[i + 2])) / 3
        }
        let depth = min(16, min(w, h) / 2)
        func side(_ prof: [Double]) -> [String: Double] {
            var width = 0; for v in prof { if v >= 4 { width += 1 } else { break } }
            return ["peak": (prof.max() ?? 0).rounded(toPlaces: 1), "widthPx": Double(width), "edge": (prof.first ?? 0).rounded(toPlaces: 1)]
        }
        let xs = (w / 4)..<(3 * w / 4), ys = (h / 4)..<(3 * h / 4)
        let top = (0..<depth).map { y in xs.map { d($0, y) }.reduce(0, +) / Double(xs.count) }
        let bottom = (0..<depth).map { k in xs.map { d($0, h - 1 - k) }.reduce(0, +) / Double(xs.count) }
        let left = (0..<depth).map { x in ys.map { d(x, $0) }.reduce(0, +) / Double(ys.count) }
        let right = (0..<depth).map { k in ys.map { d(w - 1 - k, $0) }.reduce(0, +) / Double(ys.count) }
        return ["top": side(top), "left": side(left), "right": side(right), "bottom": side(bottom)]
    }

    static func run() -> String {
        let fm = FileManager.default
        let out = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("gf-edge-sweep")
        try? fm.removeItem(at: out); try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        let R = GoodFlowStillRenderer(), sc = 2.0
        var rows: [[String: Any]] = []
        var lines: [String] = []
        for (name, wPt, hPt, make) in surfaces() {
            let w = Int((wPt * sc).rounded()), h = Int((hPt * sc).rounded())
            var worst = 0.0, worstW = 0.0
            for dark in [false, true] {
                for (id, sig, _) in [GoodFlowSelfTest.bench[0], GoodFlowSelfTest.bench[3], GoodFlowSelfTest.bench[5]] {
                    let sp = make(sig, dark)
                    var ctl = sp; ctl.framing.glass = false
                    guard let a = R.render(sp.uniforms(wPx: w, hPx: h, scale: sc), variant: sp.variant),
                          let b = R.render(ctl.uniforms(wPx: w, hPx: h, scale: sc), variant: ctl.variant) else { continue }
                    let th = dark ? "dark" : "light"
                    GoodFlowSelfTest.writePNG(a.image, out.appendingPathComponent("\(name)__\(id)__\(th)__built.png"))
                    GoodFlowSelfTest.writePNG(b.image, out.appendingPathComponent("\(name)__\(id)__\(th)__noglass.png"))
                    let bd = band(a.rgba, b.rgba, w, h)
                    let peak = ["top", "left", "right"].map { bd[$0]!["peak"]! }.max()!
                    let wid = ["top", "left", "right"].map { bd[$0]!["widthPx"]! }.max()!
                    worst = max(worst, peak); worstW = max(worstW, wid)
                    rows.append(["surface": name, "entry": id, "theme": th, "wPx": w, "hPx": h, "glass": sp.framing.glass,
                                 "fadeFoot": sp.fadeFoot, "edgeBend": sp.framing.edgeBend, "card": sp.card != nil, "band": bd])
                }
            }
            lines.append("\(name) \(Int(wPt))x\(Int(hPt))pt band=\(worst >= 8 ? "YES" : "no") peak=\(worst.rounded(toPlaces: 1))/255 width=\(Int(worstW))px")
        }
        let result: [String: Any] = ["scale": sc, "rows": rows, "summary": lines]
        if let d = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out.appendingPathComponent("result.json"))
        }
        return lines.joined(separator: " | ") + " → " + out.path
    }
}

private extension Double {
    func rounded(toPlaces p: Int) -> Double { let m = Foundation.pow(10.0, Double(p)); return (self * m).rounded() / m }
}
#endif
