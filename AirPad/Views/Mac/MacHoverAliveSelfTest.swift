#if (DEBUG || PERFLOG) && targetEnvironment(macCatalyst)
import UIKit
import Darwin

// Sweep 2c · 1.5 — the hovered card comes alive (MacHoverAlive.swift): the self-test and the cost bench. Headless (no
// posted events): both drive the collection view's own hover entry point (`Coordinator.setHover`). Ids and counts only.

/// Shared helpers: pixels, captures, CPU.
@MainActor
enum MacHoverAliveProbe {
    /// RGBA8 sRGB pixels of `img` drawn at w × h.
    static func pixels(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return px }
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }
    /// Mean absolute difference over R, G, B (0…255) at a's pixel size, and the largest single difference.
    static func diff(_ a: CGImage, _ b: CGImage) -> (mean: Double, max: Int) {
        let w = a.width, h = a.height
        let pa = pixels(a, w, h), pb = pixels(b, w, h)
        var sum = 0, mx = 0
        for i in stride(from: 0, to: pa.count, by: 4) {
            for c in 0..<3 { let d = abs(Int(pa[i + c]) - Int(pb[i + c])); sum += d; mx = max(mx, d) }
        }
        return (Double(sum) / Double(w * h * 3), mx)
    }
    /// The luminance range across a coarse grid (a blank capture reads ~0).
    static func range(_ img: CGImage) -> Double {
        let p = pixels(img, 24, 32)
        var lo = 255.0, hi = 0.0
        for i in stride(from: 0, to: p.count, by: 4) {
            let l = 0.2126 * Double(p[i]) + 0.7152 * Double(p[i + 1]) + 0.0722 * Double(p[i + 2])
            lo = min(lo, l); hi = max(hi, l)
        }
        return (hi - lo) / 255
    }
    /// The view as the screen shows it, drawn in-process (works with the screen locked; `RunningOnMac.snapshot`).
    static func shot(_ v: UIView) -> CGImage? {
        let f = UIGraphicsImageRendererFormat(); f.scale = v.window?.screen.scale ?? 2; f.opaque = true
        return UIGraphicsImageRenderer(bounds: v.bounds, format: f).image { _ in
            _ = v.drawHierarchy(in: v.bounds, afterScreenUpdates: true)
        }.cgImage
    }
    /// Process CPU seconds (user + system).
    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    static func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    static func collection() -> (MacEntryCollectionView.Coordinator, MacEntryUICollectionView)? {
        guard let c = MacEntryCollectionView.Coordinator.current, let cv = c.collectionView, cv.window != nil else { return nil }
        return (c, cv)
    }
    static func cardCells(_ cv: UICollectionView) -> [MacEntryCardCell] { cv.subviews.compactMap { $0 as? MacEntryCardCell } }
    /// Visible cards without a photo showing their exact still, top to bottom: the exact face (1.3 speed fix-up: a card
    /// is a cached picture until it comes alive), or a live card whose picture shows its exact still.
    static func stillCards(_ cv: UICollectionView) -> [MacEntryCardCell] {
        cv.visibleCells.compactMap { $0 as? MacEntryCardCell }
            .filter { c in
                guard let n = c.node, n.coverImageRelativePath == nil, cv.bounds.contains(c.frame) else { return false }
                if !c.live { return c.showsExactFace }
                guard let h = MacCardCoverage.held(for: n.id) else { return false }
                return h.exact && h.image != nil
            }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }
}

/// `-MacHoverAliveSelfTest` (Sample Library, `-MacWindowSize 1350x840`): hover → exactly one card live; another card →
/// the first hands back a still, the second live; leave → 0 live and 0 frames; Reduce Motion (simulated) → 0 live;
/// switch off → 0 live; a scroll, an entry open, a photo card → 0 live; the first live frame's picture = the still's
/// (offscreen, exact) and on screen (in-process capture of the card, the clock held at the first frame), and the
/// hand-back still = the last live frame on screen. Today's look, then Good Flow's (its testing switch). Not a speed test.
@MainActor
enum MacHoverAliveSelfTest {
    static func run(store: CorpusStore, router: AppRouter) async -> String {
        typealias P = MacHoverAliveProbe
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func result() -> String {
            let n = rows.filter { !$0.hasPrefix("INFO") }.count
            return "[MacHoverAliveSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(n - fails)/\(n)\n" + rows.joined(separator: "\n")
        }
        let d = UserDefaults.standard
        let flagBefore = d.object(forKey: MacHoverAlive.key), lookBefore = GoodFlowSettings.shared.heroThemeStored
        defer {
            if let flagBefore { d.set(flagBefore, forKey: MacHoverAlive.key) } else { d.removeObject(forKey: MacHoverAlive.key) }
            GoodFlowSettings.shared.heroThemeStored = lookBefore
            MacHoverAlive.simulateReduceMotion = false; MacHoverAlive.holdClock = false
        }
        for _ in 0..<240 where store.nodes.count < 10 { await P.settle(0.5) }
        await P.settle(1.0)
        router.entryMode = store.sampleNodeIDs.isEmpty ? .canvas : .sampleCanvas
        await P.settle(1.0)
        router.perform(.viewCards)
        await P.settle(4.0)
        guard let (coord, cv) = P.collection() else { return "[MacHoverAliveSelfTest] FAIL — no collection view on screen" }
        cv.setContentOffset(CGPoint(x: 0, y: -cv.adjustedContentInset.top), animated: false)
        await P.settle(1.0)
        GoodFlowSettings.shared.heroThemeStored = .today
        d.set(false, forKey: MacHoverAlive.key); MacHoverAlive.switchChanged()
        await P.settle(2.0)

        // The switch is off by default: hovering changes nothing.
        if let a = P.stillCards(cv).first?.node {
            coord.setHover(a.id); await P.settle(0.5)
            row("switch off (the default): a hovered card stays a still", coord.aliveID == nil && MacHoverAlive.running.isEmpty)
            coord.setHover(nil); await P.settle(0.3)
        }
        d.set(true, forKey: MacHoverAlive.key); MacHoverAlive.switchChanged()

        for look in ["today", "goodflow"] {
            if look == "goodflow" {
                GoodFlowSettings.shared.heroThemeStored = .goodFlow
                for _ in 0..<40 {
                    await P.settle(0.25)
                    if MacCardPictures.shared.pending == 0 && MacCardCoverage.missing == 0 && P.stillCards(cv).count >= 2 { break }
                }
                await P.settle(1.0)
            }
            let L = look == "today" ? "today's look" : "Good Flow look"
            func liveCells() -> [MacEntryCardCell] { P.cardCells(cv).filter(\.isAlive) }
            func stateLine() -> String {
                "aliveID \(coord.aliveID.map { String($0.prefix(6)) } ?? "nil") · cells live \(liveCells().count) · fields running \(MacHoverAlive.running.count)"
            }
            let cards = P.stillCards(cv)
            rows.append("INFO \(L): \(cards.count) visible cards without a photo showing their still; window \(Int(cv.window?.bounds.width ?? 0))×\(Int(cv.window?.bounds.height ?? 0))")
            guard cards.count >= 2, let A = cards[0].node, let B = cards[1].node else {
                row("\(L): two cards without a photo on screen", false); continue
            }
            let cellA = cards[0]

            // 1 · On screen, the clock held at the first frame: the card before (its face, a cached picture) ↔ its first
            // live frame (today's live SwiftUI card, mounted on hover) ↔ the hand-back.
            MacHoverAlive.holdClock = true
            let before = cellA.cardView.flatMap(P.shot)
            coord.setHover(A.id); await P.settle(0.8)
            guard let hA = MacCardCoverage.held(for: A.id) else {
                row("\(L): the hovered card's live card mounted", false); MacHoverAlive.holdClock = false; coord.setHover(nil); continue
            }
            let held = cellA.cardView.flatMap(P.shot)
            let mountedLive = hA.liveMode == .live && (look == "today" || hA.surface != nil)
            coord.setHover(nil)
            for _ in 0..<20 { await P.settle(0.1); if hA.liveMode == .off { break } }
            await P.settle(0.4)
            let back = cellA.cardView.flatMap(P.shot)
            MacHoverAlive.holdClock = false
            if let before, let held, let back {
                let s = P.diff(before, held), e = P.diff(held, back)
                let rng = P.range(before)
                row("\(L): no jump on screen, still → first live frame (mean ≤ 1.0 of 255)", mountedLive && s.mean <= 1.0 && rng > 0.02,
                    String(format: "mean %.3f, max %d (capture range %.2f, live layer mounted %@)", s.mean, s.max, rng, mountedLive ? "yes" : "no"))
                row("\(L): no jump on screen, last live frame → hand-back still (mean ≤ 1.0)", e.mean <= 1.0 && hA.handBackImage != nil,
                    String(format: "mean %.3f, max %d", e.mean, e.max))
            } else {
                row("\(L): on-screen captures", false, "no capture")
            }
            // A's hand-back sits at the still's time (the clock was held): the next hover starts there.
            hA.handBackImage = nil; hA.handBackKey = nil

            // 2 · Hover A → exactly one card live, running ~30 a second.
            let f0 = MacHoverAlive.frames
            let stillA = hA.image?.cgImage
            coord.setHover(A.id); await P.settle(1.0)
            let f1 = MacHoverAlive.frames
            await P.settle(2.0)
            let rate = Double(MacHoverAlive.frames - f1) / 2.0
            // Positive control for the on-screen captures: 3 s into a live hover the card differs from its still.
            if let before, let moving = cellA.cardView.flatMap(P.shot) {
                let m = P.diff(before, moving)
                row("\(L): control — the capture sees the field move (3 s live vs the still: mean > 1.0)", m.mean > 1.0,
                    String(format: "mean %.3f, max %d", m.mean, m.max))
            }
            row("\(L): hover → exactly one card live (the hovered one)",
                coord.aliveID == A.id && liveCells().count == 1 && liveCells().first?.node?.id == A.id && MacHoverAlive.running == [A.id] && hA.liveMode == .live,
                stateLine())
            row("\(L): the live field draws ~30 a second (20…40)", rate >= 20 && rate <= 40 && f1 > f0, String(format: "%.1f a second", rate))
            // The first live frame = the still (offscreen, exact).
            if look == "goodflow" {
                if let u = hA.firstLiveUniforms, let stillA, case let .goodFlow(g)? = hA.key?.look,
                   let img = GoodFlowStillRenderer().render(u, variant: g.variant)?.image {
                    let s = P.diff(stillA, img)
                    row("\(L): first live frame = the still, offscreen (mean ≤ 1/255)", s.mean <= 1.0,
                        String(format: "mean %.4f, max %d (time %.3f, still time %.3f)", s.mean, s.max, u.time, GoodFlowLook.stillTime))
                } else { row("\(L): first live frame recorded", false) }
            } else {
                row("\(L): first live frame's time = the still's (0)", hA.firstLiveT == 0, "first frame t = \(hA.firstLiveT.map { String($0) } ?? "none")")
            }

            // 3 · Move to B → A hands back a still at its last frame, B live; still one.
            coord.setHover(B.id); await P.settle(1.0)
            guard let hB = MacCardCoverage.held(for: B.id) else {
                row("\(L): the second hovered card's live card mounted", false); coord.setHover(nil); continue
            }
            let keyA = hA.key
            row("\(L): move to another card → the first back to a still, the second live, one live",
                hA.liveMode == .off && hA.handBackImage != nil && hA.handBackKey == keyA && hB.liveMode == .live
                    && coord.aliveID == B.id && liveCells().count == 1 && MacHoverAlive.running == [B.id], stateLine())
            if let keyA {
                row("\(L): the first card's still is its last live frame (it moved: t > the still's), and a new hover continues there",
                    hA.restTime(for: keyA) == hA.handBackTime && hA.handBackTime > (look == "today" ? 0 : GoodFlowLook.stillTime) + 0.5,
                    String(format: "hand-back t %.2f", hA.handBackTime))
            }
            if look == "goodflow", let u = hA.handBackUniforms, let hb = hA.handBackImage?.cgImage, case let .goodFlow(g)? = keyA?.look,
               let img = GoodFlowStillRenderer().render(u, variant: g.variant)?.image {
                let s = P.diff(hb, img)
                row("\(L): hand-back still = the last live frame's uniforms, offscreen", s.mean <= 1.0, String(format: "mean %.4f", s.mean))
            }

            // 4 · Leave → 0 live, then 0 frames.
            coord.setHover(nil)
            for _ in 0..<20 { await P.settle(0.1); if hB.liveMode == .off { break } }
            await P.settle(0.5)
            let r0 = MacHoverAlive.frames
            await P.settle(2.0)
            row("\(L): leave → 0 live (the card handed back)", coord.aliveID == nil && liveCells().isEmpty && MacHoverAlive.running.isEmpty
                && hB.liveMode == .off && hB.handBackImage != nil, stateLine())
            row("\(L): 0 frames in the 2 s after leaving", MacHoverAlive.frames == r0, "\(MacHoverAlive.frames - r0) frames")

            // 5 · Reduce Motion (simulated) → never live.
            MacHoverAlive.simulateReduceMotion = true
            coord.setHover(A.id); await P.settle(0.6)
            row("\(L): Reduce Motion → 0 live", coord.aliveID == nil && MacHoverAlive.running.isEmpty && liveCells().isEmpty, stateLine())
            coord.setHover(nil); MacHoverAlive.simulateReduceMotion = false; await P.settle(0.3)

            // 6 · The switch turned off while a card is live → it stops; hovering with it off → nothing.
            coord.setHover(A.id); await P.settle(0.6)
            let wasLive = MacHoverAlive.running == [A.id]
            d.set(false, forKey: MacHoverAlive.key); MacHoverAlive.switchChanged()
            await P.settle(0.8)
            let stopped = coord.aliveID == nil && MacHoverAlive.running.isEmpty && hA.liveMode == .off
            coord.setHover(nil); coord.setHover(B.id); await P.settle(0.6)
            row("\(L): switch off → 0 live (a live card stops; a new hover stays still)", wasLive && stopped && MacHoverAlive.running.isEmpty, stateLine())
            coord.setHover(nil)
            d.set(true, forKey: MacHoverAlive.key); MacHoverAlive.switchChanged()
            await P.settle(0.3)

            // 7 · A scroll clears it (the hover recogniser's rule).
            coord.setHover(A.id); await P.settle(0.5)
            let y0 = cv.contentOffset.y
            cv.setContentOffset(CGPoint(x: 0, y: y0 + 40), animated: false)
            await P.settle(0.6)
            row("\(L): scrolling → not live", coord.aliveID == nil && MacHoverAlive.running.isEmpty, stateLine())
            cv.setContentOffset(CGPoint(x: 0, y: y0), animated: false)
            await P.settle(0.6)

            // 8 · An entry open over Cards → not live.
            coord.setHover(A.id); await P.settle(0.5)
            let liveBeforeOpen = MacHoverAlive.running == [A.id]
            coord.activate(A)
            await P.settle(1.5)
            let openOK = store.isInDetailView && coord.aliveID == nil && MacHoverAlive.running.isEmpty
            row("\(L): an entry open over Cards → not live", liveBeforeOpen && openOK, "open \(store.isInDetailView) · " + stateLine())
            router.requestDismissDetail()
            await P.settle(1.5)
            coord.setHover(nil); await P.settle(0.5)

            // 9 · A card with a photo has no field: hovering it → nothing live.
            if let photo = cv.visibleCells.compactMap({ ($0 as? MacEntryCardCell)?.node }).first(where: { $0.coverImageRelativePath != nil }) {
                coord.setHover(photo.id); await P.settle(0.5)
                row("\(L): a card with a photo → not live", coord.aliveID == nil && MacHoverAlive.running.isEmpty, stateLine())
                coord.setHover(nil)
            } else {
                rows.append("INFO \(L): no photo card on screen (row skipped)")
            }
            // 10 · Rest: nothing draws.
            await P.settle(1.0)
            let q0 = MacHoverAlive.frames
            await P.settle(2.0)
            row("\(L): at rest after all of it, 0 frames in 2 s", MacHoverAlive.frames == q0, "\(MacHoverAlive.frames - q0) frames")
        }
        rows.append("INFO hand-back stills drawn: \(MacHoverAlive.handBacks)")
        return result()
    }
}

/// `-MacHoverAliveBench` (bench / DEBUG Mac builds; run with `-macFeelHoverAlive YES`, `-goodflow.look YES` for Good
/// Flow's look): Cards on the copy's own library; after `-MacHoverAliveBenchSettle` s (30) three 10 s phases — rest, one
/// card live (the coordinator's hover entry point, the visible card without a photo nearest the middle), and after
/// leaving (starting 1 s after). Per phase: process CPU (getrusage, % of one core), live-field frames, hand-backs. The
/// recorder's marks `hoveralive <phase> start|end` let the script read layer redraws and the recorder's own CPU.
@MainActor
enum MacHoverAliveBench {
    static func run(store: CorpusStore, router: AppRouter) async {
        typealias P = MacHoverAliveProbe
        func log(_ s: String) { NSLog("[HoverAliveBench] %@", s) }
        for _ in 0..<240 where store.nodes.count < 10 { await P.settle(0.25) }
        var fs = store.filterState(for: .corpus); fs.viewMode = .grid; store.setFilterState(fs, for: .corpus)
        router.entryMode = .canvas
        let settle = UserDefaults.standard.object(forKey: "MacHoverAliveBenchSettle") == nil ? 30 : UserDefaults.standard.double(forKey: "MacHoverAliveBenchSettle")
        await P.settle(settle)
        guard let (coord, cv) = P.collection() else { log("FAIL no collection view"); return }
        let blocked = MacHoverAlive.blockedBy
        log("start entries \(store.nodes.count) · look \(HeroResolver.goodFlow ? "goodflow" : "today") · switch \(MacHoverAlive.switchOn) · blocked \(blocked ?? "no") · window \(Int(cv.window?.bounds.width ?? 0))×\(Int(cv.window?.bounds.height ?? 0)) · lowPower \(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        let mid = CGPoint(x: cv.bounds.midX, y: cv.bounds.midY)
        guard let target = P.stillCards(cv).min(by: { hypot($0.center.x - mid.x, $0.center.y - mid.y) < hypot($1.center.x - mid.x, $1.center.y - mid.y) })?.node else {
            log("FAIL no visible card without a photo"); return
        }
        var out: [String: (cpu: Double, frames: Int, handBacks: Int)] = [:]
        func phase(_ name: String, _ seconds: Double) async {
            let w0 = Date().timeIntervalSince1970, c0 = P.cpuSeconds(), f0 = MacHoverAlive.frames, h0 = MacHoverAlive.handBacks
            Perf.mark("hoveralive \(name) start")
            await P.settle(seconds)
            Perf.mark("hoveralive \(name) end")
            let w1 = Date().timeIntervalSince1970
            let cpu = (P.cpuSeconds() - c0) / (w1 - w0) * 100
            out[name] = (cpu, MacHoverAlive.frames - f0, MacHoverAlive.handBacks - h0)
            log(String(format: "phase %@ wall %.3f %.3f · cpu %.2f %% of a core · frames %d (%.1f a second) · hand-backs %d",
                       name, w0, w1, cpu, MacHoverAlive.frames - f0, Double(MacHoverAlive.frames - f0) / (w1 - w0), MacHoverAlive.handBacks - h0))
        }
        await phase("rest", 10)
        coord.setHover(target.id)
        await P.settle(0.5)
        log("live: aliveID set \(coord.aliveID == target.id) · fields running \(MacHoverAlive.running.count)")
        await phase("live", 10)
        coord.setHover(nil)
        await P.settle(1.0)
        log("left: fields running \(MacHoverAlive.running.count)")
        await phase("after", 10)
        let r = out["rest"]!, l = out["live"]!, a = out["after"]!
        let pass = l.frames > 100 && a.frames == 0 && MacHoverAlive.running.isEmpty
        log(String(format: "%@ live − rest %.2f points of a core (rest %.2f, live %.2f, after %.2f) · frames after leaving %d · live frames %d",
                   pass ? "PASS" : "FAIL", l.cpu - r.cpu, r.cpu, l.cpu, a.cpu, a.frames, l.frames))
        log("DONE")
    }
}
#endif
