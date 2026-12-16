// Blob pilot (2026-12-16) · the SwiftUI faces of the Today blobs: a cached still (cards, thumbnails, tiles) or a live
// Metal layer (the entry view's hero, Quick Capture). `NodeGradientLayer` is the only caller.
import SwiftUI
import UIKit
import Metal
import QuartzCore

private struct BlobLookSyncKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// true = draw a missing still NOW, on this thread (an `ImageRenderer` snapshot must contain the picture).
    var blobLookSync: Bool {
        get { self[BlobLookSyncKey.self] }
        set { self[BlobLookSyncKey.self] = newValue }
    }
}

enum BlobLookClock {
    /// DEBUG `-GlassFreezeTime <s>` (the still harness) pins every blob picture to one time, as the old field did.
    static let frozen: Double? = {
        #if DEBUG
        guard UserDefaults.standard.object(forKey: "GlassFreezeTime") != nil else { return nil }
        return UserDefaults.standard.double(forKey: "GlassFreezeTime")
        #else
        return nil
        #endif
    }()
    /// The live clock: the wall clock mod 1000 s (the old field's), or the frozen time.
    static func now() -> Double { frozen ?? Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000) }
    /// A still's time (the old still path drew time 0; the harness pins it).
    static var still: Double { frozen ?? 0 }
}

/// One blob picture. `live` frames run their own layer; everything else is a still.
struct BlobLookView: View {
    let inputs: BlobLookInputs
    /// false = a still even on a live frame (the old `animated: false`).
    var animated = true
    /// The still's time (the Mac's hovered card hands back at its last frame).
    var stillTime: Double? = nil
    /// The Mac's hovered card: its owner's clock (live while running, else a still at the clock's time).
    var clock: BlobFieldLiveClock? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.blobLookSync) private var sync
    @Environment(\.blobFieldPaused) private var paused

    var body: some View {
        GeometryReader { geo in
            if let clock, !sync {
                // One layer for the hovered card's whole visit: live while its clock runs, holding the last frame when it
                // stops (review #10: swapping to a still flashed the ground until the still landed).
                BlobLookLive(inputs: inputs, paused: paused || !clock.running,
                             timeSource: { clock.source.time(at: Date(), running: clock.running) })
            } else if animated && inputs.frame.live && !sync {
                BlobLookLive(inputs: inputs, paused: paused)
            } else {
                BlobLookStill(inputs: inputs, size: geo.size, scale: min(displayScale, 2), time: stillTime ?? BlobLookClock.still, sync: sync)
            }
        }
    }
}

/// A still from the cache; the ground until it lands (or drawn now under `blobLookSync`).
struct BlobLookStill: View {
    let inputs: BlobLookInputs
    let size: CGSize
    let scale: Double
    let time: Double
    let sync: Bool
    @State private var cache = BlobLookStillCache.shared

    private var key: BlobLookStillCache.Key {
        BlobLookStillCache.Key(inputs: inputs, wPx: max(1, Int((size.width * scale).rounded())),
                               hPx: max(1, Int((size.height * scale).rounded())), scale: scale, time: time)
    }

    /// The last picture shown: kept (stretched) while a changed key's still is drawn, so a size, appearance or dial change
    /// never drops the card to its bare ground (review #3).
    @State private var held: CGImage?

    var body: some View {
        let k = key
        let _ = cache.generation
        if sync {
            // a snapshot: always the sRGB snapshot still, never the on-screen (P3) one (review #5)
            if let img = cache.renderNow(k) { Image(decorative: img, scale: scale).resizable().interpolation(.high) }
        } else {
            let current = cache.result(k)
            Group {
                if let img = current ?? held {
                    Image(decorative: img, scale: scale).resizable().interpolation(.high)
                } else {
                    Color(red: inputs.ground.x, green: inputs.ground.y, blue: inputs.ground.z)
                }
            }
            .task(id: k) { if cache.result(k) == nil { cache.request(k) } }
            .onChange(of: k) { old, _ in cache.cancel(old) }
            .onChange(of: current.map(ObjectIdentifier.init)) { _, _ in if let current { held = current } }
            .onAppear { if let current { held = current } }
            .onDisappear { cache.cancel(k) }
        }
    }
}

/// The live picture: its own CAMetalLayer, 30 frames a second while on screen and not paused.
struct BlobLookLive: UIViewRepresentable {
    let inputs: BlobLookInputs
    var paused = false
    var timeSource: (@MainActor () -> Double)? = nil
    func makeUIView(context: Context) -> BlobLookSurfaceView { BlobLookSurfaceView() }
    func updateUIView(_ v: BlobLookSurfaceView, context: Context) {
        v.timeSource = timeSource
        v.inputs = inputs
        v.paused = paused
    }
}

final class BlobLookSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let R = BlobLookRenderer.shared

    var inputs: BlobLookInputs? { didSet { if inputs != oldValue { cached = nil; needsStill() } } }
    var paused = false { didSet { if paused != oldValue { reevaluate() } } }
    /// The owner's clock (the Mac's hovered card); nil = the wall clock (`BlobLookClock`).
    var timeSource: (@MainActor () -> Double)?
    private(set) var frames = 0
    private(set) static var framesAll = 0

    private var link: CADisplayLink?
    private var stillPending = true
    private var cached: (w: Int, h: Int, scale: Double, values: [String: Double])?
    private var appActive = UIApplication.shared.applicationState != .background
    private var observers: [NSObjectProtocol] = []
    private final class Proxy: NSObject { weak var v: BlobLookSurfaceView?; @objc func step(_ l: CADisplayLink) { v?.tick() } }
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
        metalLayer.colorspace = BlobLookRenderer.colorSpace
        accessibilityIdentifier = "blobLook.surface"
        proxy.v = self
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.appActive = true; self?.reevaluate() })
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.appActive = false; self?.reevaluate() })
        registerForTraitChanges([UITraitDisplayScale.self]) { (v: BlobLookSurfaceView, _: UITraitCollection) in v.applyScale() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { link?.invalidate(); observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private var displayScale: CGFloat { window?.traitCollection.displayScale ?? traitCollection.displayScale }
    private func applyScale() {
        guard window != nil else { return }
        if metalLayer.contentsScale != displayScale { metalLayer.contentsScale = displayScale; needsStill() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { link?.invalidate(); link = nil; return }
        metalLayer.contentsScale = displayScale
        if link == nil {
            let l = CADisplayLink(target: proxy, selector: #selector(Proxy.step(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
            l.isPaused = true
            l.add(to: .main, forMode: .common)
            link = l
        }
        needsStill()
        reevaluate()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let s = metalLayer.contentsScale
        let size = CGSize(width: max(1, (bounds.width * s).rounded()), height: max(1, (bounds.height * s).rounded()))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size; stillPending = true }
        if stillPending { drawNow(sync: true) }
        reevaluate()
    }
    private func needsStill() { stillPending = true; setNeedsLayout() }

    private var liveAllowed: Bool { window != nil && !paused && appActive && !isHidden && (timeSource != nil || BlobLookClock.frozen == nil) }
    private func reevaluate() { link?.isPaused = !liveAllowed }
    private func tick() { guard liveAllowed else { link?.isPaused = true; return }; drawNow(sync: false) }

    private func drawNow(sync: Bool) {
        guard let inputs, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        metalLayer.presentsWithTransaction = sync
        defer { metalLayer.presentsWithTransaction = false }
        guard let drawable = metalLayer.nextDrawable(), let cb = R.queue.makeCommandBuffer() else { return }
        let tex = drawable.texture, scale = Double(metalLayer.contentsScale)
        var v: [String: Double]
        if let c = cached, c.w == tex.width, c.h == tex.height, c.scale == scale { v = c.values } else {
            v = inputs.values()
            v["resX"] = Double(tex.width); v["resY"] = Double(tex.height); v["scale"] = scale; v["p3"] = BlobLookRenderer.p3 ? 1 : 0
            cached = (tex.width, tex.height, scale, v)
        }
        v["time"] = timeSource?() ?? BlobLookClock.now()
        let tilt = BlobLookTilt.points(glassWidth: inputs.glassWidth)
        v["tiltX"] = tilt.x; v["tiltY"] = tilt.y
        cb.label = sync ? "BlobLook.still" : "BlobLook.live"
        R.encode(cb, target: tex, BlobLookSpec.shared.pack(v))
        if sync { cb.commit(); cb.waitUntilScheduled(); drawable.present() } else { cb.present(drawable); cb.commit() }
        stillPending = false
        frames += 1; Self.framesAll += 1
    }
}

/// The glass's tilt in points (the old field: tilt × range × the rib reference width), zero without a motion sensor.
enum BlobLookTilt {
    static func points(glassWidth: Double) -> SIMD2<Double> {
        guard FlutedGlass.shared.tiltRunning else { return .zero }
        let t = GlassMotion.shared.tilt
        return SIMD2(Double(t.x * GlassRender.tiltX), Double(t.y * GlassRender.tiltY)) * glassWidth
    }
}

#if DEBUG || DEVSWITCHES
/// Blob pilot — "Today blobs (testing)" (Settings › About, tap the version five times; under "Hero theme (testing)"):
/// the engine A/B, and the Lab's copy-values text pasted in (every blob picture redraws with it).
struct BlobLookTestingPanel: View {
    @State private var state = BlobLookState.shared
    @State private var note = ""
    private var engine: Binding<String> {
        Binding(get: { _ = state.revision; return UserDefaults.standard.string(forKey: BlobLookEngine.key) ?? "shader" },
                set: { UserDefaults.standard.set($0, forKey: BlobLookEngine.key); BlobLookStillCache.shared.purge(); state.revision &+= 1 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Today blobs (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            Picker("Blob engine", selection: engine) {
                Text("Shader").tag("shader")
                Text("Old field").tag("swiftui")
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("blobLookEngine")
            HStack(spacing: 10) {
                Button("Paste Lab values") {
                    let n = BlobLookDials.shared.apply(text: UIPasteboard.general.string ?? "")
                    BlobLookStillCache.shared.purge()
                    let skipped = BlobLookDials.shared.ignored
                    note = n == 0 && skipped == 0 ? "No -lab.blobs lines on the clipboard"
                        : "\(n) values in use" + (skipped > 0 ? " · \(skipped) ignored (unknown dial, appearance or frame)" : "")
                }.accessibilityIdentifier("blobLookPaste")
                Button("Copy values") {
                    let t = BlobLookDials.shared.text
                    UIPasteboard.general.string = t.isEmpty ? "(no values pasted: the approved look)" : t
                    note = "Copied"
                }.accessibilityIdentifier("blobLookCopy")
                Button("Reset") { BlobLookDials.shared.reset(); BlobLookStillCache.shared.purge(); note = "The approved look" }
                    .accessibilityIdentifier("blobLookReset")
            }
            .font(.system(size: 12)).buttonStyle(.bordered)
            Text(note.isEmpty ? "Shader: the look from blobs.wgsl (the same file the Lab runs). Old field: the SwiftUI field it replaces, for comparing." : note)
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
        .padding(.top, 8)
    }
}
#endif
