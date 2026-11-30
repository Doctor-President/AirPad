// Good Flow 1 · one Good Flow surface in its own CAMetalLayer (the spike's LiveSurfaceView, re-hosted in AirPad).
//
// The 2b trial's core: CADisplayLink + nextDrawable on the main run loop in common modes, bgra8Unorm, opaque, sRGB,
// 3 drawables. THE REST RULE:
//   still  — a size / data / mode change draws ONE frame, synchronously inside the layout pass and presented with the
//            Core Animation transaction (presentsWithTransaction for that frame), so the picture lands with the view:
//            no empty first frame when an entry opens. Then nothing: 0 ticks, 0 frames.
//   live   — while `isLive` and the surface is on screen, the app active, Reduce Motion off, Low Power Mode off and the
//            thermal state below serious: the link draws `liveRate` (30) a second.
// A scroll never redraws it: the surface is part of the page, so a scroll MOVES the layer (spike round 2, outcome 4).
// The live clock starts at the still's time, so the first live frame IS the still; when live ends, the last live
// frame's time becomes the still's time (no jump, no redraw).
import UIKit
import Metal
import QuartzCore

final class GoodFlowSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let R = GoodFlowRenderer.shared

    /// The picture: given the drawable's pixel size and scale, the uniforms (`time` is overwritten with the clock).
    /// Setting it redraws only the first time; after that the owner changes `revision` (a hash of every input).
    var makeUniforms: ((_ wPx: Int, _ hPx: Int, _ scale: Double) -> GFUniforms)? { didSet { if oldValue == nil { needsStill() } } }
    /// What `makeUniforms` would return, as a hash of its inputs (signals, theme, page, dials): a change redraws.
    var revision = 0 { didSet { if revision != oldValue { needsStill() } } }
    var variant: GoodFlowVariant = .BD50 { didSet { if variant != oldValue { needsStill() } } }
    var isLive = false { didSet { if isLive != oldValue { reevaluate() } } }
    var liveRate = 30 { didSet { if liveRate != oldValue { applyRange(); reevaluate() } } }
    /// The live layer's pixels per point, below the display's (2 on a 3× phone: 0.44 of the pixels; the compositor scales
    /// it up). nil = the display's scale. Applies to the still as well (one picture, one size).
    var layerScale: CGFloat? { didSet { if layerScale != oldValue { applyScale() } } }
    /// Called with the uniforms of the first live frame (the still ↔ live check draws them offscreen).
    var onFirstLiveFrame: ((GFUniforms) -> Void)?
    /// Reads (diagnostics and self-tests).
    private(set) var drawnFrames = 0, liveFrames = 0, stillFrames = 0, ticks = 0
    private(set) var lastUniforms: GFUniforms?
    var stillTime: Double { stillT }
    /// Every frame any surface has drawn (sweep 2c · 1.5's bench and self-test: "0 frames once the pointer leaves").
    private(set) static var framesDrawnAll = 0
    /// Sweep 2c · 1.5 — the clock's starting point, set before the first draw: a hovered card that was live before
    /// continues from the frame it stopped on (its still is that frame). Ignored while live.
    func setStillTime(_ t: Double) {
        guard !liveRunning, stillT != t else { return }
        stillT = t; liveElapsed = 0
        needsStill()
    }

    private let scratch = GoodFlowScratch()
    private var link: CADisplayLink?
    private var stillPending = true
    private var liveRunning = false
    private var stillT = GoodFlowLook.stillTime
    private var liveElapsed = 0.0
    private var lastLiveTarget = 0.0
    private var observers: [NSObjectProtocol] = []
    private var appActive = UIApplication.shared.applicationState != .background

    private final class Proxy: NSObject {
        weak var v: GoodFlowSurfaceView?
        @objc func step(_ l: CADisplayLink) { v?.tick(l) }
    }
    private let proxy = Proxy()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isUserInteractionEnabled = false
        metalLayer.device = R.device
        metalLayer.pixelFormat = R.pixelFormat
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)   // the bench's canvas is sRGB; never P3
        accessibilityIdentifier = "goodFlow.surface"
        proxy.v = self
        let nc = NotificationCenter.default
        let re: (Notification) -> Void = { [weak self] _ in self?.reevaluate() }
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] n in self?.appActive = true; re(n) })
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] n in self?.appActive = false; re(n) })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] n in self?.appActive = false; re(n) })
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main, using: re))
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main, using: re))
        observers.append(nc.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main, using: re))
        // A window moved to a display of another scale (Mac): follow it.
        registerForTraitChanges([UITraitDisplayScale.self]) { (v: GoodFlowSurfaceView, _: UITraitCollection) in v.applyScale() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { link?.invalidate(); observers.forEach { NotificationCenter.default.removeObserver($0) } }

    // MARK: lifecycle

    private var displayScale: CGFloat { window?.traitCollection.displayScale ?? traitCollection.displayScale }
    private func applyScale() {
        guard window != nil else { return }
        let s = min(displayScale, layerScale ?? displayScale)
        if metalLayer.contentsScale != s { metalLayer.contentsScale = s; needsStill() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            link?.invalidate(); link = nil
            if liveRunning { endLive() }
            scratch.release()
            return
        }
        metalLayer.contentsScale = min(displayScale, layerScale ?? displayScale)
        if link == nil {
            let l = CADisplayLink(target: proxy, selector: #selector(Proxy.step(_:)))
            l.isPaused = true
            l.add(to: .main, forMode: .common)
            link = l
            applyRange()
        }
        needsStill()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = metalLayer.contentsScale
        let size = CGSize(width: max(1, (bounds.width * s).rounded()), height: max(1, (bounds.height * s).rounded()))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size; stillPending = true }
        if stillPending { drawStillNow() }
        reevaluate()
    }

    override var isHidden: Bool { didSet { reevaluate() } }
    override var alpha: CGFloat { didSet { reevaluate() } }

    /// A size / data change: one synchronous frame in the next layout pass.
    private func needsStill() {
        stillPending = true
        setNeedsLayout()
    }

    // MARK: the live rule

    /// Why live is off right now (nil = allowed): the platform states the spike read, now real only.
    static var liveBlockedBy: String? {
        if UIAccessibility.isReduceMotionEnabled { return "Reduce Motion" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return "thermal" }
        return nil
    }
    var liveAllowed: Bool {
        guard isLive, appActive, isVisibleOnScreen else { return false }
        return Self.liveBlockedBy == nil
    }
    var isVisibleOnScreen: Bool {
        guard let w = window, !isHidden, alpha > 0.01, bounds.width > 0, bounds.height > 0 else { return false }
        var v: UIView? = superview
        while let s = v { if s.isHidden || s.alpha < 0.01 { return false }; v = s.superview }
        return convert(bounds, to: w).intersects(w.bounds)
    }
    /// Re-read every live condition. Wakes or pauses the link. The detail view calls it on scroll (cheap: no draw).
    func reevaluate() {
        if liveAllowed {
            if let link, link.isPaused { link.isPaused = false }
            return
        }
        if liveRunning { endLive() }
        link?.isPaused = true
    }
    private func applyRange() {
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(liveRate), maximum: Float(liveRate), preferred: Float(liveRate))
    }
    private func endLive() {
        liveRunning = false
        stillT += liveElapsed; liveElapsed = 0          // the last live frame becomes the still (it is on screen)
    }

    /// The uniforms of the frame drawn now.
    func frameUniforms(width: Int, height: Int) -> GFUniforms? {
        let scale = Double(metalLayer.contentsScale)
        var u: GFUniforms
        if let c = cachedUniforms, c.revision == revision, c.w == width, c.h == height, c.scale == scale {
            u = c.u                                       // a live frame: only the clock moves
        } else {
            guard let made = makeUniforms?(width, height, scale) else { return nil }
            cachedUniforms = (revision, width, height, scale, made)
            u = made
        }
        u.time = Float(stillT + liveElapsed)
        return u
    }
    private var cachedUniforms: (revision: Int, w: Int, h: Int, scale: Double, u: GFUniforms)?

    // MARK: drawing

    private func drawStillNow() {
        guard window != nil, bounds.width > 0, bounds.height > 0, makeUniforms != nil else { return }
        metalLayer.presentsWithTransaction = true
        if draw(live: false) { stillPending = false }   // a missing drawable leaves it pending for the next layout pass
        metalLayer.presentsWithTransaction = false
    }

    private func tick(_ l: CADisplayLink) {
        ticks += 1
        guard liveAllowed else { l.isPaused = true; if liveRunning { endLive() }; return }
        var firstLive = false
        if liveRunning { liveElapsed += min(max(l.targetTimestamp - lastLiveTarget, 0), 0.25) } else { firstLive = true }
        liveRunning = true; lastLiveTarget = l.targetTimestamp
        draw(live: true, firstLive: firstLive)
    }

    @discardableResult
    private func draw(live: Bool, firstLive: Bool = false) -> Bool {
        guard let drawable = metalLayer.nextDrawable() else { return false }
        let tex = drawable.texture
        guard let u = frameUniforms(width: tex.width, height: tex.height), let cb = R.queue.makeCommandBuffer() else { return false }
        if firstLive { onFirstLiveFrame?(u) }
        lastUniforms = u
        cb.label = live ? "GoodFlow.live" : "GoodFlow.still"
        GoodFlowDraw.encode(cb, target: tex, u, variant, scratch: scratch)
        #if DEBUG || DEVSWITCHES
        if PerfRecorder.on {
            let px = Double(tex.width * tex.height)
            cb.addCompletedHandler { cb in Perf.probe(.goodFlowFrame, (cb.gpuEndTime - cb.gpuStartTime) * 1000) }
            Perf.probe(.goodFlowDraw, live ? px : -px)
            #if !targetEnvironment(simulator)
            let t0 = CACurrentMediaTime()
            drawable.addPresentedHandler { d in Perf.probe(.goodFlowPresented, d.presentedTime > 0 ? (d.presentedTime - t0) * 1000 : -1) }
            #endif
        }
        #endif
        if metalLayer.presentsWithTransaction {
            cb.commit()
            cb.waitUntilScheduled()
            drawable.present()
        } else {
            cb.present(drawable)
            cb.commit()
        }
        drawnFrames += 1
        Self.framesDrawnAll += 1
        if live { liveFrames += 1 } else { stillFrames += 1 }
        return true
    }
}
