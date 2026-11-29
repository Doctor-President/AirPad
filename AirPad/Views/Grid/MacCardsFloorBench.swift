import SwiftUI
import UIKit
import QuartzCore

// Sweep 2c · 1.2 — the Cards floor bench (Ops design-refs/sweep-2c/cards-floor.md §2, "The measurement plan").
// Bench and DEBUG builds only (PERFLOG / DEBUG), Mac only; a shipping build has none of this file.
//
//   `-MacCardsEmpty cells`   the spike's collection view (arm B's host) with bare cells: no SwiftUI, no shadow, two flat
//                            alternating colours so movement shows (`MacCardsCollectionView`, `bareCells`).
//   `-MacCardsEmpty scroll`  a plain UIScrollView with ONE tall striped layer, no cells, in the grid's own slot (same frame).
//   `-MacCardsAutoScroll <pt per s>`  the app scrolls the Cards scroll view itself at a steady speed, down then up, for
//                            `-MacCardsAutoScrollSeconds` (10) s, starting `-MacCardsAutoScrollAfter` (20) s after launch.
//                            Driven by its own display link (120–120): each tick sets the offset for the link's
//                            `targetTimestamp`, so the motion is a function of the display's clock, not of when the
//                            callback ran. Marks "autoscroll start …" / "autoscroll end …" in the recorder, so a reader
//                            (`scripts/mac/perf/floor.py --marks autoscroll`) can cut the window. Works on the empty arms, on
//                            the spike's collection view (any background arm), and on today's SwiftUI grid (the largest
//                            vertically scrollable scroll view in the key window).
//
// Arms for the floor runs (all with `-OpenCardView`):
//   scroll  `-MacCardsCollection B -MacCardsEmpty scroll`
//   cells   `-MacCardsCollection B -MacCardsEmpty cells`
//   a flat  `-MacCardsCollection B -MacCardsResize scale -MacPerfAB cardflat`
//   b today `-MacCardsCollection B -MacCardsResize scale -MacPerfAB cardshader`   (the per-card animated shader)
//   d still `-MacCardsCollection B -MacCardsResize scale`                         (1.1's picture, the Mac default now)

#if targetEnvironment(macCatalyst) && (DEBUG || PERFLOG)

enum MacCardsFloor {
    /// nil | "cells" | "scroll"
    static let empty: String? = {
        let v = UserDefaults.standard.string(forKey: "MacCardsEmpty")
        return v == "cells" || v == "scroll" ? v : nil
    }()

    /// The two flat colours (hex: #1B59C2 Klein Blue, #E8820A Mango).
    static let colourA = UIColor(red: 0x1B / 255.0, green: 0x59 / 255.0, blue: 0xC2 / 255.0, alpha: 1)
    static let colourB = UIColor(red: 0xE8 / 255.0, green: 0x82 / 255.0, blue: 0x0A / 255.0, alpha: 1)

    /// The scroll view the auto-scroll drives, when a bench host registers one (collection view / empty scroll view).
    @MainActor static weak var target: UIScrollView?
}

// MARK: - bare cells (in the spike's collection view)

final class MacCardsBareCell: UICollectionViewCell {
    func show(index: Int) {
        // Checkerboard-ish: alternate by item, so neighbouring cells (and rows, with an odd column count) differ.
        contentView.backgroundColor = index % 2 == 0 ? MacCardsFloor.colourA : MacCardsFloor.colourB
        contentView.layer.cornerRadius = 0
        layer.shadowOpacity = 0
    }
}

// MARK: - the plain scroll view, one striped layer

struct MacCardsEmptyScrollView: UIViewRepresentable {
    let topInset: CGFloat
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> MacCardsEmptyUIScrollView {
        let v = MacCardsEmptyUIScrollView()
        v.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        MacCardsFloor.target = v
        Perf.mark("cards floor empty scroll make")
        return v
    }
    func updateUIView(_ v: MacCardsEmptyUIScrollView, context: Context) {}
}

final class MacCardsEmptyUIScrollView: UIScrollView {
    /// Tall enough for a 10 s auto-scroll at 1,800 pt/s (9,000 pt each way) with room to spare.
    static let contentHeight: CGFloat = 24_000
    private let stripes = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        accessibilityIdentifier = "cardsEmptyScroll"
        // ONE layer: its background is a pattern colour (a 200 pt tile, two 100 pt bands), tiled by Core Animation.
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 200)).image { c in
            MacCardsFloor.colourA.setFill(); c.fill(CGRect(x: 0, y: 0, width: 8, height: 100))
            MacCardsFloor.colourB.setFill(); c.fill(CGRect(x: 0, y: 100, width: 8, height: 100))
        }
        stripes.backgroundColor = UIColor(patternImage: tile).cgColor
        stripes.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        layer.addSublayer(stripes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: bounds.width, height: Self.contentHeight)
        if contentSize != size { contentSize = size }
        let f = CGRect(origin: .zero, size: size)
        if stripes.frame != f {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            stripes.frame = f
            CATransaction.commit()
        }
    }
}

// MARK: - the auto-scroll

@MainActor
final class MacCardsAutoScroll: NSObject {
    static var live: MacCardsAutoScroll?

    private let speed: Double
    private let seconds: Double
    private weak var view: UIScrollView?
    private var link: CADisplayLink?
    private var t0 = 0.0
    private var minY: CGFloat = 0
    private var range: CGFloat = 0
    private var ticks = 0

    private init(speed: Double, seconds: Double) {
        self.speed = speed; self.seconds = seconds
    }

    /// From the app's launch hook: `-MacCardsAutoScroll <pt per s>` (no-op without it).
    static func startIfAsked() {
        let d = UserDefaults.standard
        guard let speed = Double(d.string(forKey: "MacCardsAutoScroll") ?? ""), speed > 0, live == nil else { return }
        let seconds = Double(d.string(forKey: "MacCardsAutoScrollSeconds") ?? "") ?? 10
        let after = Double(d.string(forKey: "MacCardsAutoScrollAfter") ?? "") ?? 20
        let s = MacCardsAutoScroll(speed: speed, seconds: max(1, seconds))
        live = s
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, after) * 1_000_000_000))
            s.begin()
        }
    }

    private func begin() {
        guard let v = MacCardsFloor.target.flatMap({ $0.window != nil ? $0 : nil }) ?? Self.largestScrollView() else {
            Perf.mark("autoscroll none: no scroll view")
            NSLog("[MacCardsAutoScroll] no scroll view")
            Self.live = nil
            return
        }
        view = v
        let inset = v.adjustedContentInset
        minY = -inset.top
        range = max(0, v.contentSize.height + inset.bottom - v.bounds.height - minY)
        v.setContentOffset(CGPoint(x: v.contentOffset.x, y: minY), animated: false)
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        NSLog("[MacCardsAutoScroll] start %@ speed %.0f range %.0f", String(describing: type(of: v)), speed, range)
    }

    /// Down for half the time, then up; reflected at the ends when the content is shorter than the travel.
    private func offset(at elapsed: Double) -> CGFloat {
        let half = seconds / 2
        let s = elapsed < half ? speed * elapsed : speed * half - speed * (elapsed - half)
        guard range > 0 else { return minY }
        var p = abs(s).truncatingRemainder(dividingBy: Double(range) * 2)
        if p > Double(range) { p = Double(range) * 2 - p }
        return minY + CGFloat(p)
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let v = view, v.window != nil else { finish(reason: "view gone"); return }
        if ticks == 0 {
            t0 = l.targetTimestamp
            Perf.mark(String(format: "autoscroll start %.0f pt/s %.0f s range %.0f view %@", speed, seconds, range, String(describing: type(of: v))))
        }
        ticks += 1
        let elapsed = l.targetTimestamp - t0
        if elapsed >= seconds {
            v.contentOffset.y = offset(at: seconds)
            finish(reason: "done")
            return
        }
        v.contentOffset.y = offset(at: elapsed)
    }

    private func finish(reason: String) {
        link?.invalidate(); link = nil
        Perf.mark("autoscroll end \(reason) ticks \(ticks)")
        NSLog("[MacCardsAutoScroll] end %@ ticks %d", reason, ticks)
        Self.live = nil
    }

    /// Today's SwiftUI grid (or any host without a registered target): the largest scroll view in the key window that
    /// scrolls vertically.
    private static func largestScrollView() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        var best: UIScrollView?, bestArea: CGFloat = 0
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, !s.isHidden, s.contentSize.height > s.bounds.height + 1 {
                let a = s.bounds.width * s.bounds.height
                if a > bestArea { best = s; bestArea = a }
            }
            v.subviews.forEach(walk)
        }
        walk(w)
        return best
    }
}

#endif
