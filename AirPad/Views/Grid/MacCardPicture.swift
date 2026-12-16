import SwiftUI
import UIKit

// Sweep 2c · 1.1 — card backgrounds become a still picture per card on the Mac (ruling 2, arm d; Ops
// meta/relay/directive-queued-sweep-2c-rebuilds.md step 1.1, amend c §2, amend e).
//
// The per-card shader and its 30-a-second timeline go, on the Mac only: a card without a photo draws ONE picture,
// cached, and redraws it only when what it is made of changes (the entry's look inputs, light / dark, the card's pixel
// size). Cards at rest then draw nothing (renderer-trial.md §2: arm d = the flat floor, 26 % → 2 % CPU).
//
// The one seam (`CardFill`): the cell asks what fills its background (today: the animated shader, or a picture) and draws
// it; a later look changes the FILLING, not the cell. A third filling (a shared layer behind the collection view,
// renderer-trial.md arm c) would be a new case here; it is not built.
//
// The picture's filling: Good Flow's still (Good Flow 1's core: the same draw as the entry view's image, the card case
// of the spike, its defaults as they stand: amend e) when the Hero theme is Good Flow (`HeroResolver`, the
// testing switch); otherwise today's tile gradient drawn once, at a phase fixed per entry.
//
// The queue does not lose cards (the Good Flow spike's round-1 failure): a request belongs to the card view that made it
// (its `.task`); nothing else ever drops it. A card that scrolls away cancels its own request; one that comes back asks
// again. Requests for the same picture share one draw. `-MacCardsCoverageBench` proves it (every mounted card has its
// picture after each step of a scroll through the whole library, slow and fast).
//
// iPhone and iPad: none of this file is compiled; their cards keep the animated shader, unchanged.

// Hero theme fix · 3 — the card's Good Flow picture (`GFUniforms.card`) and its held signals are shared with the iPhone and
// iPad cards (`GoodFlowCardFill`, the shared still cache): one card picture on every platform.
extension GFUniforms {
    /// A card (the spike's card case, `Look.swift` `GFUniforms.make` `.card`, value for value): the field centred on the
    /// card's image zone (the top `heroFrac` of its height), fading out down the card (`fadeV`), the card's rounded
    /// corners masked, the surface the card's body. Built on `detail` (look dials, entry signals, pool table, housing,
    /// tint), with frame-fit off and the bench's scale (1): frame-fit and the Mac's 1.5× are the entry view's.
    static func card(widthPx w: Int, heightPx h: Int, scale: Double, signals: GoodFlowSignals, theme: GoodFlowTheme,
                     page: SIMD3<Double>, framing F: GoodFlowFraming, heroFrac: Double, cornerPt: Double) -> GFUniforms {
        var f = F
        f.zoom = 1; f.posX = 0; f.posY = 0; f.fit = 0
        var u = GFUniforms.detail(widthPx: w, heightPx: h, scale: scale, signals: signals, theme: theme, page: page,
                                  framing: f, fadeFoot: false)
        let W = Double(w), H = Double(h), hh = max(1, H * heroFrac)
        u.ctr = SIMD2(0, Float((H - hh) / 2))                    // the image zone's centre, y up, pixels
        let hmn = min(W, hh)
        u.tankH = SIMD2(Float(W / hmn), Float(hh / hmn))
        u.mask = 1; u.maskR = Float(cornerPt * scale)
        u.fadeV = SIMD2(Float(heroFrac * 0.62), Float(heroFrac))
        // The surface: the bench's card at tint 1, the card's own body at 0 (as `detail` does with the band).
        let benchCard: SIMD3<Double> = theme == .light ? SIMD3(0.94, 0.93, 0.90) : SIMD3(0, 0, 0)
        let pageLin = GoodFlowPaper.lin(page)
        let t = min(max(F.tint, 0), 1)
        let s = t >= 1 ? benchCard : pageLin + (benchCard - pageLin) * t
        u.surf = SIMD3(Float(s.x), Float(s.y), Float(s.z))
        return u
    }
}

/// The Good Flow signals of a card, worked out once per entry version and held (the entry view holds its own per visit:
/// `GoodFlowHeld`). An edit (updatedAt) or a new parts floor works them out again, and the card redraws.
@MainActor
enum MacCardGoodFlowSignals {
    private static var held: [String: (updated: Date, floor: Double, signals: GoodFlowSignals)] = [:]
    static func signals(for node: Node, store: CorpusStore, partsFloor: Double) -> GoodFlowSignals {
        if let h = held[node.id], h.updated == node.updatedAt, h.floor == partsFloor { return h.signals }
        let slot = GoodFlowRegion.slot(for: node, store: store)
        let s = GoodFlowSignals.make(for: node, regionSlot: slot, now: Date(), partsFloor: partsFloor)
        held[node.id] = (node.updatedAt, partsFloor, s)
        return s
    }
}

#if targetEnvironment(macCatalyst)

/// The one seam: what fills a card's background.
enum CardFill {
    /// Today's per-card shader (`NodeGradientLayer` → `BlobFieldView`), animated.
    case shader
    /// A still picture, drawn once per look / appearance / size and cached (`MacCardPicture`).
    case picture
    /// Sweep 2c · 1.2 bench only (`-MacPerfAB cardflat`, DEBUG / PERFLOG): the card's flat ground, no colour field
    /// (the floor's arm a). `perfAB` is false in every other build, so this case is never chosen there.
    case flat

    /// The Mac's filling. A card with a photo keeps its body as it was (no colour field: no shader, no timeline, already
    /// still). `-MacPerfAB cardshader` (bench / DEBUG) = today's animated field, for the before / after.
    static func mac(hasPhoto: Bool) -> CardFill {
        if !hasPhoto && perfAB("cardflat") { return .flat }
        if hasPhoto || perfAB("cardshader") { return .shader }
        return .picture
    }
}

/// Everything today's tile gradient is made of, besides the entry's id (the key holds the size and light / dark).
struct MacCardPictureToday: Hashable {
    var tag: String?
    var circleScale: Double
    var blurScale: Double
    var offsetScale: Double
    var vignette: Double
    var centerYOffset: Double
    /// 0 = no glass, 1 = ribbed, 2 = tilt-only (`FlutedGlass.active(.grid)`).
    var glass: Int
}

/// Everything a Good Flow card picture is made of (its `GFUniforms.card`), besides the pixel size.
struct MacCardPictureGoodFlow: Hashable {
    var signals: GoodFlowSignals
    var theme: GoodFlowTheme
    /// The card's body under the picture, sRGB-encoded 0…1 (today's tile ground: the dark ground / the parchment).
    var page: SIMD3<Double>
    /// The tint, glass and edge bend from the Good Flow settings; the entry view's own dials (scale, position, frame-fit)
    /// are fixed here (frame-fit is the entry view's only: GoodFlowFrameFit).
    var framing: GoodFlowFraming
    var variant: GoodFlowVariant
    var heroFrac: Double

    func uniforms(wPx: Int, hPx: Int, scale: Double) -> GFUniforms {
        GFUniforms.card(widthPx: wPx, heightPx: hPx, scale: scale, signals: signals, theme: theme, page: page,
                        framing: framing, heroFrac: heroFrac, cornerPt: 14)
    }
}

enum MacCardLook: Hashable {
    case today(id: String, MacCardPictureToday)
    case goodFlow(MacCardPictureGoodFlow)
}

// MARK: - the cache and the draw queue

@MainActor
final class MacCardPictures {
    static let shared = MacCardPictures()

    struct Key: Hashable {
        let look: MacCardLook
        let wPx: Int
        let hPx: Int
        let dark: Bool
        func sameLook(_ o: Key?) -> Bool { o.map { $0.look == look && $0.dark == dark } ?? false }
    }

    enum Drawer {
        /// Today's gradient: a SwiftUI view, drawn on the main thread by `ImageRenderer` (the shader is SwiftUI's own).
        case view(AnyView)
        /// Good Flow: the shared draw, off the main thread (`GoodFlowStillRenderer`).
        case goodFlow(GFUniforms, GoodFlowVariant)
    }

    private final class Job {
        let key: Key
        let drawer: Drawer
        let size: CGSize
        let scale: CGFloat
        var waiters: [Int: CheckedContinuation<UIImage?, Never>] = [:]
        var started = false
        init(key: Key, drawer: Drawer, size: CGSize, scale: CGFloat) {
            self.key = key; self.drawer = drawer; self.size = size; self.scale = scale
        }
    }

    private var images: [Key: UIImage] = [:]
    private var order: [Key] = []                     // least recently used first
    private var bytes = 0
    /// About 160 cards at the Mac's ~230 × 320 pt, 2× (a card is ~1.2 MB). A card on screen keeps its own picture
    /// (`MacCardPicture.Held`), so trimming never blanks one.
    var budgetBytes = 192 << 20
    private var jobs: [Key: Job] = [:]
    private var viewQueue: [Key] = []                 // newest last; drawn newest first
    private var flowQueue: [Key] = []
    private var viewScheduled = false
    private var flowBusy = false
    private var nextWaiter = 0
    private let worker = DispatchQueue(label: "airpad.cardpictures.goodflow", qos: .userInitiated)
    private let flowRenderer = GoodFlowStillRenderer()

    /// Counters for the bench and the recorder (never entry text).
    private(set) var drawnToday = 0, drawnFlow = 0, cancelledBeforeDraw = 0, failed = 0
    var drawn: Int { drawnToday + drawnFlow }
    var pending: Int { jobs.count }

    private var memoryObserver: NSObjectProtocol?
    private init() {
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacCardPictures.shared.trim(to: 0) }
        }
    }

    /// Today's gradient is drawn at a phase fixed per entry (the live card's phase is random per view).
    static func stillPhase(for node: Node) -> Double {
        Double(NodeGradientLayer.stableHash(node.id) % 10_000) / 100
    }

    func cached(_ k: Key) -> UIImage? { images[k] }

    /// The picture for `key`: from the cache, or drawn (one draw per key however many cards wait for it). Returns nil
    /// when the calling task is cancelled (the card went away or its key changed) or the draw failed.
    func picture(_ key: Key, size: CGSize, scale: CGFloat, drawer: () -> Drawer) async -> UIImage? {
        if let i = images[key] { touch(key); return i }
        let id = nextWaiter; nextWaiter += 1
        let d = drawer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<UIImage?, Never>) in
                if Task.isCancelled { c.resume(returning: nil); return }
                if let i = images[key] { c.resume(returning: i); return }
                let job: Job
                if let j = jobs[key] {
                    job = j
                } else {
                    job = Job(key: key, drawer: d, size: size, scale: scale)
                    jobs[key] = job
                    if case .goodFlow = d { flowQueue.append(key) } else { viewQueue.append(key) }
                }
                job.waiters[id] = c
                pump()
            }
        } onCancel: {
            Task { @MainActor in MacCardPictures.shared.cancel(key, waiter: id) }
        }
    }

    private func cancel(_ key: Key, waiter: Int) {
        guard let j = jobs[key], let c = j.waiters.removeValue(forKey: waiter) else { return }
        c.resume(returning: nil)
        if j.waiters.isEmpty && !j.started {        // nobody wants it any more and it hasn't begun: forget it
            jobs[key] = nil
            cancelledBeforeDraw += 1
        }
    }

    /// The newest queued job somebody still waits for (stale queue entries are skipped).
    private func popLive(_ q: inout [Key]) -> Job? {
        while let k = q.popLast() {
            if let j = jobs[k], !j.started, !j.waiters.isEmpty { return j }
        }
        return nil
    }

    private func pump() {
        if !flowBusy, let j = popLive(&flowQueue), case let .goodFlow(u, variant) = j.drawer {
            j.started = true
            flowBusy = true
            let r = flowRenderer, scale = j.scale
            worker.async {
                let t0 = CACurrentMediaTime()
                let out = r.render(u, variant: variant)
                let ms = (CACurrentMediaTime() - t0) * 1000
                let img = out.map { UIImage(cgImage: $0.image, scale: scale, orientation: .up) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let s = MacCardPictures.shared
                        s.flowBusy = false
                        s.drawnFlow += 1
                        Perf.mark(String(format: "cardpic flow %.1fms", ms))
                        s.finish(j, img)
                        s.pump()
                    }
                }
            }
        }
        if !viewScheduled, !viewQueue.isEmpty {
            viewScheduled = true
            // A later turn of the run loop, so the frame that asked is committed first; then up to ~6 ms of draws a turn.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) {
                MainActor.assumeIsolated { MacCardPictures.shared.drainViews() }
            }
        }
    }

    /// Sweep 2c · 1.5 — one Good Flow picture on the cache's own worker and renderer (so it never races the queue's draws),
    /// not stored: the hovered card's hand-back still (`MacHoverAlive`).
    func renderFlowOnce(_ u: GFUniforms, variant: GoodFlowVariant, scale: CGFloat, done: @escaping @MainActor (UIImage?) -> Void) {
        let r = flowRenderer
        worker.async {
            let t0 = CACurrentMediaTime()
            let out = r.render(u, variant: variant)
            let ms = (CACurrentMediaTime() - t0) * 1000
            let img = out.map { UIImage(cgImage: $0.image, scale: scale, orientation: .up) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Perf.mark(String(format: "cardpic handback flow %.1fms", ms))
                    done(img)
                }
            }
        }
    }

    private func drainViews() {
        viewScheduled = false
        let t0 = CACurrentMediaTime()
        while let j = popLive(&viewQueue) {
            guard case let .view(content) = j.drawer else { continue }
            j.started = true
            let s0 = CACurrentMediaTime()
            let r = ImageRenderer(content: content.environment(\.blobLookSync, true).environment(\.displayScale, j.scale).frame(width: j.size.width, height: j.size.height))   // blob pilot: the still in the snapshot
            r.scale = j.scale
            r.isOpaque = true
            let img = r.uiImage
            drawnToday += 1
            Perf.mark(String(format: "cardpic today %.1fms", (CACurrentMediaTime() - s0) * 1000))
            finish(j, img)
            if CACurrentMediaTime() - t0 > 0.006 { break }
        }
        pump()
    }

    private func finish(_ j: Job, _ img: UIImage?) {
        if jobs[j.key] === j { jobs[j.key] = nil }
        if let img { store(j.key, img) } else { failed += 1 }
        let ws = j.waiters.values
        j.waiters.removeAll()
        for c in ws { c.resume(returning: img) }
    }

    private func touch(_ k: Key) {
        if let i = order.firstIndex(of: k) { order.remove(at: i) }
        order.append(k)
    }

    private func store(_ k: Key, _ img: UIImage) {
        if images[k] == nil { bytes += Self.cost(img) }
        images[k] = img
        touch(k)
        trim(to: budgetBytes)
    }

    private func trim(to budget: Int) {
        while bytes > budget, !order.isEmpty {
            let old = order.removeFirst()
            if let o = images.removeValue(forKey: old) { bytes -= Self.cost(o) }
        }
    }

    /// Sweep 2c · 6 fix (SF3) — every cached picture goes (`MacCardCacheRelease`); a card's own held picture stays.
    func releaseAll() { trim(to: 0) }

    private static func cost(_ i: UIImage) -> Int {
        guard let cg = i.cgImage else { return Int(i.size.width * i.size.height * i.scale * i.scale * 4) }
        return cg.bytesPerRow * cg.height
    }

    #if DEBUG || PERFLOG
    /// The bench's positive control: how much the cached pictures vary inside (a flat ground reads ~0). Up to `n`
    /// pictures per look kind: (kind, luminance range 0…1 across a coarse sample grid).
    func contentRanges(_ n: Int) -> [(String, Double)] {
        var out: [(String, Double)] = []
        var taken: [String: Int] = [:]
        for (k, img) in images {
            let kind: String
            if case .goodFlow = k.look { kind = "goodflow" } else { kind = "today" }
            guard taken[kind, default: 0] < n, let cg = img.cgImage else { continue }
            taken[kind, default: 0] += 1
            let w = 24, h = 32
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var lo = 1.0, hi = 0.0
            for i in stride(from: 0, to: px.count, by: 4) {
                let l = (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
                lo = min(lo, l); hi = max(hi, l)
            }
            out.append((kind, hi - lo))
        }
        return out
    }
    #endif
    /// The cache's size (the bench, the recorder; 6 fix SF3: the release reads it in every build).
    var cachedCount: Int { images.count }
    var cachedMB: Double { Double(bytes) / 1_048_576 }
}

// MARK: - the card's picture view

/// What a card picture view is showing (not observed: changing it never re-runs the body by itself).
final class MacCardPictureHeld {
    var key: MacCardPictures.Key?
    var image: UIImage?
    // Sweep 2c · 1.5 — the hovered card's live field (MacHoverAlive).
    /// The live state, mirrored from the view's `@State` (the self-test reads it).
    var liveMode: MacCardLiveMode = .off
    /// The clock: the time the field started from, today's first tick's date, today's current frame time.
    var liveBase = 0.0
    var liveStart: Date?
    var liveT = 0.0
    /// Good Flow's surface while it is mounted.
    weak var surface: GoodFlowSurfaceView?
    /// The still of the last live frame, the key it was drawn for and its time (the card shows it instead of the cached
    /// still, and the next hover continues from it). Ignored once the key changes (size, appearance, look).
    var handBackImage: UIImage?
    var handBackKey: MacCardPictures.Key?
    var handBackTime = 0.0
    /// Bumped by every live on / off: a hand-back still that lands after the card went live again is dropped.
    var handBackGen = 0
    #if DEBUG || PERFLOG
    var firstLiveUniforms: GFUniforms?
    var firstLiveT: Double?
    var handBackUniforms: GFUniforms?
    #endif

    /// Today's look: the frame time for a tick at `date` (the first tick is the start: exactly `liveBase`).
    @MainActor func tick(_ date: Date) -> Double {
        #if DEBUG || PERFLOG
        if MacHoverAlive.holdClock { liveStart = nil; liveT = liveBase; return liveT }
        #endif
        if liveStart == nil {
            liveStart = date
            #if DEBUG || PERFLOG
            firstLiveT = liveBase
            #endif
        }
        liveT = liveBase + max(0, date.timeIntervalSince(liveStart!))
        MacHoverAlive.todayFrames += 1
        return liveT
    }
    /// The time of the still the card shows for `key`: the hand-back's, else the look's own still time.
    func restTime(for key: MacCardPictures.Key) -> Double {
        if handBackKey == key { return handBackTime }
        if case .goodFlow = key.look { return GoodFlowLook.stillTime }
        return 0
    }
    #if DEBUG || PERFLOG
    var nodeID = ""
    var exact = false
    #endif
}

/// A card's background as a still picture. Until its picture lands the card shows its own ground (or, after a size
/// change, its previous picture scaled, so a window resize never flashes the cards flat).
struct MacCardPicture<Today: View>: View {
    let node: Node
    let size: CGSize
    let heroFrac: Double
    let today: MacCardPictureToday
    /// Today's gradient as a still (the tile's own `NodeGradientLayer`, not animated, at `MacCardPictures.stillPhase`).
    @ViewBuilder let drawToday: () -> Today

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var env
    @Environment(CorpusStore.self) private var store
    @State private var held = MacCardPictureHeld()
    @State private var landed: MacCardPictures.Key?       // set when this card's picture arrives (the redraw trigger)
    /// Sweep 2c · 1.5 — this is the hovered card that comes alive (`MacHoverAlive`; false everywhere else).
    @Environment(\.macCardAlive) private var alive
    @State private var liveMode: MacCardLiveMode = .off
    /// Sweep 2c · 1.3 speed fix-up — set while the card's face is being rendered (`MacCardFaces`): a missing picture is
    /// noted there with how to fetch it, so the face is drawn again once it lands.
    @Environment(\.macCardFaceProbe) private var faceProbe

    /// Today's tile ground under the colour field: the dark ground, or the parchment.
    static func ground(dark: Bool) -> Color {
        dark ? AppearancePalette.mapBackground(dark: true)
            : AppearancePalette.parchmentGround(AppearancePalette.cwParchmentHex, lightness: CardSurfaceResolved.baseLightness)
    }

    private var look: MacCardLook {
        let gf = GoodFlowSettings.shared
        guard HeroResolver.fill(for: node) == .goodFlow else { return .today(id: node.id, today) }
        let theme: GoodFlowTheme = scheme == .dark ? .dark : .light
        var f = gf.framing(theme)
        f.zoom = 1; f.posX = 0; f.posY = 0; f.fit = 0; f.fitMargin = 0; f.fitPitch = 0   // the entry view's dials: not the card's
        return .goodFlow(MacCardPictureGoodFlow(
            signals: MacCardGoodFlowSignals.signals(for: node, store: store, partsFloor: gf.partsFloor),
            theme: theme,
            page: Self.ground(dark: scheme == .dark).goodFlowSRGB(in: env),
            framing: f, variant: gf.variant, heroFrac: heroFrac))
    }

    var body: some View {
        let dark = scheme == .dark
        let key = MacCardPictures.Key(look: look, wPx: Int((size.width * displayScale).rounded()),
                                      hPx: Int((size.height * displayScale).rounded()), dark: dark)
        let _ = landed
        let hit = (MacCardPictures.shared.cached(key) ?? faceProbe?.held.pictures[key]).map { keep(key, $0) }
        let _ = noteMissing(hit == nil, key)
        // The exact picture, else the previous one of the same look and appearance (a size change), else the ground.
        let shown: UIImage? = hit ?? (held.key == key || key.sameLook(held.key) ? held.image : nil)
        #if DEBUG || PERFLOG
        let _ = { held.exact = hit != nil || held.key == key }()
        #endif
        // 1.5 — after a hover, the still of the field's last live frame (same key only).
        let still = (held.handBackKey == key ? held.handBackImage : nil) ?? shown
        ZStack {
            Self.ground(dark: dark)
            if let still { Image(uiImage: still).resizable() }
            if liveMode != .off { liveField(key) }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .task(id: key) { await load(key) }
        .onChange(of: alive, initial: true) { _, on in setLive(on, key: key) }
        .onDisappear { if liveMode == .live { MacHoverAlive.note(node.id, running: false) } }
        #if DEBUG || PERFLOG
        .onAppear { held.nodeID = node.id; MacCardCoverage.mount(held) }
        .onDisappear { MacCardCoverage.unmount(held) }
        #endif
    }

    // MARK: the live field (sweep 2c · 1.5)

    @ViewBuilder
    private func liveField(_ key: MacCardPictures.Key) -> some View {
        switch key.look {
        case .goodFlow(let g):
            MacCardGoodFlowLive(look: g, startTime: held.liveBase, isLive: liveMode == .live, held: held)
        case .today:
            MacCardTodayLive(held: held, running: liveMode == .live) { drawToday() }
        }
    }

    private func setMode(_ m: MacCardLiveMode) { liveMode = m; held.liveMode = m }

    /// The cell said alive / not alive. On: the field starts from the time of the still it covers (or, mid hand-back,
    /// carries on from the frame it holds). Off: the field holds its last frame (no more frames), a still of that frame
    /// is drawn once, and when it lands it replaces the field.
    private func setLive(_ on: Bool, key: MacCardPictures.Key) {
        held.handBackGen &+= 1
        if on {
            guard liveMode != .live else { return }
            if liveMode == .off {
                held.liveBase = held.restTime(for: key)
                held.liveT = held.liveBase
            } else {
                // Handing back: Good Flow's surface keeps its clock (its still time = the frame it holds); today's
                // field carries on from its last frame.
                held.liveBase = held.liveT
            }
            held.liveStart = nil
            setMode(.live)
            MacHoverAlive.note(node.id, running: true)
            return
        }
        guard liveMode == .live else { return }
        MacHoverAlive.note(node.id, running: false)
        let drawer: MacCardPictures.Drawer
        let t: Double
        switch key.look {
        case .goodFlow(let g):
            // Stop it now: the frame on screen stays, and its uniforms (time included) are the hand-back's.
            held.surface?.isLive = false
            t = held.surface?.stillTime ?? held.liveBase
            var u = held.surface?.lastUniforms ?? g.uniforms(wPx: key.wPx, hPx: key.hPx, scale: Double(displayScale))
            u.time = Float(t)
            #if DEBUG || PERFLOG
            held.handBackUniforms = u
            #endif
            drawer = .goodFlow(u, g.variant)
        case .today:
            t = held.liveT
            held.liveStart = nil
            let scheme = self.scheme
            drawer = .view(AnyView(drawToday().environment(\.colorScheme, scheme).environment(\.blobFieldStillTime, Float(t))))
        }
        held.liveT = t
        setMode(.handingBack)
        let gen = held.handBackGen, size = self.size, scale = displayScale, held = self.held
        Task { @MainActor in
            let img = await MacCardPictures.shared.handBack(drawer, size: size, scale: scale)
            guard held.handBackGen == gen, held.liveMode == .handingBack else { return }
            if let img { held.handBackImage = img; held.handBackKey = key; held.handBackTime = t }
            setMode(.off)
        }
    }

    /// A face render (the probe set) without this card's picture: note how to fetch it.
    private func noteMissing(_ missing: Bool, _ key: MacCardPictures.Key) {
        guard missing, let probe = faceProbe else { return }
        let size = self.size, scale = displayScale, scheme = self.scheme, draw = drawToday, held = probe.held
        probe.loads.append {
            if let img = await MacCardPictures.shared.picture(key, size: size, scale: scale, drawer: {
                Self.drawer(key, scheme: scheme, scale: scale, drawToday: draw)
            }) {
                held.pictures[key] = img   // library presence: kept for the face's next render
            }
        }
    }

    /// How `key`'s picture is drawn (today's gradient as a still, or Good Flow's).
    private static func drawer(_ key: MacCardPictures.Key, scheme: ColorScheme, scale: CGFloat,
                               drawToday: () -> Today) -> MacCardPictures.Drawer {
        switch key.look {
        case .today:
            return .view(AnyView(drawToday().environment(\.colorScheme, scheme)))
        case .goodFlow(let s):
            return .goodFlow(s.uniforms(wPx: key.wPx, hPx: key.hPx, scale: Double(scale)), s.variant)
        }
    }

    @discardableResult
    private func keep(_ key: MacCardPictures.Key, _ img: UIImage) -> UIImage {
        held.key = key; held.image = img
        return img
    }

    private func load(_ key: MacCardPictures.Key) async {
        if let i = MacCardPictures.shared.cached(key) { keep(key, i); return }
        // The same look at a new size (a window or sidebar drag): draw once the size has been still for 150 ms.
        if held.image != nil, key.sameLook(held.key) {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
        }
        let size = self.size, scale = displayScale, scheme = self.scheme
        for attempt in 0..<2 {
            let img = await MacCardPictures.shared.picture(key, size: size, scale: scale) {
                Self.drawer(key, scheme: scheme, scale: scale, drawToday: drawToday)
            }
            if Task.isCancelled { return }
            if let img {
                keep(key, img)
                landed = key
                return
            }
            if attempt == 0 { try? await Task.sleep(nanoseconds: 500_000_000) }   // a failed draw: once more
            if Task.isCancelled { return }
        }
    }
}

// MARK: - the coverage proof (bench and DEBUG builds only)

#if DEBUG || PERFLOG
/// Every mounted card picture view, and whether it shows its exact picture.
@MainActor
enum MacCardCoverage {
    private static var live: [ObjectIdentifier: MacCardPictureHeld] = [:]
    static func mount(_ h: MacCardPictureHeld) { live[ObjectIdentifier(h)] = h }
    static func unmount(_ h: MacCardPictureHeld) { live[ObjectIdentifier(h)] = nil }
    static var mounted: Int { live.count }
    static var missing: Int { live.values.filter { !$0.exact }.count }
    static var mountedIDs: Set<String> { Set(live.values.map(\.nodeID)) }
    /// Sweep 2c · 1.5's self-test: the mounted picture of an entry.
    static func held(for id: String) -> MacCardPictureHeld? { live.values.first { $0.nodeID == id } }
}

/// `-MacCardsCoverageBench` (bench / DEBUG Mac builds): opens Cards, scrolls the whole library slowly (settling at each
/// step) and then fast (16 ms steps, so requests are cancelled mid-flight), and after every settle counts the mounted
/// cards that do not show their picture. PASS = 0 at every settle, every entry without a photo seen, the pictures not
/// flat. Also: 0 pictures drawn over 10 s of rest, and an appearance flip redraws only the mounted cards. Counts only.
@MainActor
enum MacCardsCoverageBench {
    static func run(store: CorpusStore, router: AppRouter) async {
        func log(_ s: String) { NSLog("[CardCoverage] %@", s) }
        for _ in 0..<160 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
        var fs = store.filterState(for: .corpus); fs.viewMode = .grid; store.setFilterState(fs, for: .corpus)
        router.entryMode = .canvas
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        let P = MacCardPictures.shared
        let noPhoto = store.nodes.filter { $0.coverImageRelativePath == nil }.count
        log("start entries=\(store.nodes.count) withoutPhoto=\(noPhoto) goodFlow=\(HeroResolver.goodFlow)")
        guard let sv = Self.gridScrollView() else { log("FAIL no grid scroll view"); return }
        let page = sv.bounds.height
        let maxY = max(0, sv.contentSize.height - page)
        log(String(format: "grid scroll view %.0f × %.0f pt, content %.0f pt", sv.bounds.width, page, sv.contentSize.height))
        var fails = 0, settles = 0, worst = 0
        var seen = Set<String>()

        func settle(_ label: String, quiet: Bool = true) async {
            // until nothing is queued, then 250 ms more (max 8 s)
            let t0 = CACurrentMediaTime()
            while CACurrentMediaTime() - t0 < 8 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if P.pending == 0 && MacCardCoverage.missing == 0 { break }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            let m = MacCardCoverage.missing
            settles += 1; worst = max(worst, m); seen.formUnion(MacCardCoverage.mountedIDs)
            if m > 0 { fails += 1 }
            if !quiet || m > 0 {
                log("\(label) mounted=\(MacCardCoverage.mounted) missing=\(m) pending=\(P.pending) drawn=\(P.drawn) waited=\(String(format: "%.2f", CACurrentMediaTime() - t0))s")
            }
        }
        func go(_ y: CGFloat) { sv.setContentOffset(CGPoint(x: 0, y: min(max(0, y), maxY)), animated: false) }

        // 0 · cold and fast: straight down the whole library in 16 ms steps of a third of a page BEFORE anything is cached,
        // so requests are cancelled mid-flight (the spike's round-1 loss), then back to the top. The slow pass below then
        // proves no card was left without its picture.
        let c0 = P.cancelledBeforeDraw
        var yc: CGFloat = 0
        while yc < maxY { yc += page / 3; go(yc); try? await Task.sleep(nanoseconds: 16_000_000) }
        await settle("cold fast down", quiet: false)
        log("cold fast down: cancelled before drawing \(P.cancelledBeforeDraw - c0)")
        // 1 · slow: a page at a time, settling at each step.
        go(0); await settle("top", quiet: false)
        var y: CGFloat = 0, steps = 0
        while y < maxY { y += page * 0.8; go(y); steps += 1; await settle("slow step \(steps)") }
        log("slow pass: \(steps) steps, settles \(settles), worst missing \(worst), drawn \(P.drawn), seen \(seen.count) of \(noPhoto)")
        // 2 · fast: back to the top and down again in 16 ms steps of a third of a page (cancels requests mid-flight).
        for (label, from, to) in [("fast up", maxY, CGFloat(0)), ("fast down", CGFloat(0), maxY), ("fast up again", maxY, CGFloat(0))] {
            var yy = from
            let dy = (to > from ? 1 : -1) * page / 3
            while (dy > 0 && yy < to) || (dy < 0 && yy > to) {
                yy += dy; go(yy)
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            go(to)
            await settle(label, quiet: false)
        }
        // 3 · a jump into the middle and out again before anything lands, then settle.
        go(maxY / 2); try? await Task.sleep(nanoseconds: 30_000_000); go(maxY / 4); await settle("jump", quiet: false)
        // 4 · rest: 10 s, nothing drawn.
        let d0 = P.drawn
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        let restDraws = P.drawn - d0
        log("rest 10 s: pictures drawn \(restDraws)")
        // 5 · an appearance flip redraws the mounted cards once (and only them); flipping back draws nothing new.
        let key = AppearanceOverride.storageKey
        let before = UserDefaults.standard.string(forKey: key)
        let isDark = sv.traitCollection.userInterfaceStyle == .dark
        let mountedNow = MacCardCoverage.mounted
        let a0 = P.drawn
        UserDefaults.standard.set(isDark ? AppearanceOverride.light.rawValue : AppearanceOverride.dark.rawValue, forKey: key)
        await settle("appearance flip", quiet: false)
        let flipDraws = P.drawn - a0
        let b0 = P.drawn
        UserDefaults.standard.set(isDark ? AppearanceOverride.dark.rawValue : AppearanceOverride.light.rawValue, forKey: key)
        await settle("appearance back", quiet: false)
        let backDraws = P.drawn - b0
        if let before { UserDefaults.standard.set(before, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        log("appearance: mounted \(mountedNow), flip drew \(flipDraws), back drew \(backDraws)")
        // 6 · the pictures are pictures (positive control: a flat ground reads ~0).
        let ranges = P.contentRanges(6)
        let flat = ranges.filter { $0.1 < 0.04 }.count
        log("content: " + ranges.map { "\($0.0) \(String(format: "%.2f", $0.1))" }.joined(separator: " · ") + " · flat \(flat)")
        log(String(format: "cache %d pictures, %.0f MB; drawn today %d, Good Flow %d; cancelled before drawing %d; failed %d",
                   P.cachedCount, P.cachedMB, P.drawnToday, P.drawnFlow, P.cancelledBeforeDraw, P.failed))
        let pass = fails == 0 && seen.count >= noPhoto && restDraws == 0 && flat == 0 && P.failed == 0
            && flipDraws <= mountedNow && backDraws <= mountedNow
        log("\(pass ? "PASS" : "FAIL") settles \(settles) with a card missing its picture: \(fails) (worst \(worst)); seen \(seen.count) of \(noPhoto); rest draws \(restDraws)")
    }

    /// The Cards grid's scroll view: the tallest-content vertical scroll view in the key window.
    static func gridScrollView() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var best: UIScrollView?
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, s.contentSize.height > s.bounds.height * 2, s.bounds.width > 300,
               s.contentSize.height > (best?.contentSize.height ?? 0) { best = s }
            for c in v.subviews { walk(c) }
        }
        for w in windows where w.isKeyWindow || windows.count == 1 { walk(w) }
        if best == nil { windows.forEach(walk) }
        return best
    }
}
#endif

#endif
