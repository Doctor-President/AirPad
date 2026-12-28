// Good Flow 1 · outcome 2: the detail image for an entry with no photo (iPhone and Mac), the scrolled band, the still
// cache, and outcome 3's floating tuner. Shown only when the Hero theme is Good Flow (HeroResolver: testing
// builds); with it off NodeDetailView draws exactly today's views.
import SwiftUI
import UIKit
import Metal

// MARK: - the picture's inputs

/// Everything one Good Flow picture depends on; its hash is the surface's `revision` and the still cache's key.
struct GoodFlowPictureSpec: Hashable {
    var signals: GoodFlowSignals
    var theme: GoodFlowTheme
    var page: SIMD3<Double>          // AirPad's page, sRGB-encoded 0…1
    var framing: GoodFlowFraming
    var fadeFoot: Bool
    var variant: GoodFlowVariant
    /// Hero theme fix · 3 — a whole card (`GFUniforms.card`: the field on the card's image zone, fading down the card, its
    /// corners masked), as the Mac's Cards grid draws it; nil = the entry view's picture (`GFUniforms.detail`).
    var card: GoodFlowCardShape? = nil

    func uniforms(wPx: Int, hPx: Int, scale: Double) -> GFUniforms {
        if let card {
            return GFUniforms.card(widthPx: wPx, heightPx: hPx, scale: scale, signals: signals, theme: theme, page: page,
                                   framing: framing, heroFrac: card.heroFrac, cornerPt: card.cornerPt)
        }
        return GFUniforms.detail(widthPx: wPx, heightPx: hPx, scale: scale, signals: signals, theme: theme, page: page,
                                 framing: framing, fadeFoot: fadeFoot)
    }
}

/// Hero theme fix · 3 — a card picture's shape: the image zone's share of the card's height, the corner radius (pt).
struct GoodFlowCardShape: Hashable {
    var heroFrac: Double
    var cornerPt: Double
}

extension Color {
    /// sRGB-encoded components in this environment (dynamic colours resolved for its light / dark).
    func goodFlowSRGB(in env: EnvironmentValues) -> SIMD3<Double> {
        let r = resolve(in: env)
        return SIMD3(Double(r.red), Double(r.green), Double(r.blue))
    }
}

/// The eight signals, worked out when the entry opens and HELD for the visit (entry-to-look.md §4): typing never moves
/// the picture. Recomputed when the entry changes or T moves the parts floor.
@MainActor
enum GoodFlowHeld {
    private static var held: [String: (floor: Double, slot: Int?, signals: GoodFlowSignals)] = [:]
    static func signals(for node: Node, store: CorpusStore, partsFloor: Double) -> (GoodFlowSignals, Int?) {
        if let h = held[node.id], h.floor == partsFloor { return (h.signals, h.slot) }
        let slot = GoodFlowRegion.slot(for: node, store: store)
        let s = GoodFlowSignals.make(for: node, regionSlot: slot, now: Date(), partsFloor: partsFloor)
        held[node.id] = (partsFloor, slot, s)
        return (s, slot)
    }
    /// The visit ended (the detail view went away): the next open works the values out afresh.
    static func release(_ id: String) { held[id] = nil }
    /// k.5c (review L4) — the values the entry view would draw now, WITHOUT holding them: a visit's held values while one is
    /// open, else worked out afresh. The Map's card picture and its hover prewarm read these, so a hover or a card never pins
    /// an entry's values for a later open (only the entry view and the band hold, released when they go away).
    static func peek(for node: Node, store: CorpusStore, partsFloor: Double) -> GoodFlowSignals {
        if let h = held[node.id], h.floor == partsFloor { return h.signals }
        return GoodFlowSignals.make(for: node, regionSlot: GoodFlowRegion.slot(for: node, store: store), now: Date(), partsFloor: partsFloor)
    }
    #if DEBUG
    /// k.5c — whether values are held for `id` (the card picture rows).
    static func debugIsHeld(_ id: String) -> Bool { held[id] != nil }
    #endif
}

// MARK: - the live surface in SwiftUI

/// Every live Good Flow surface, so a scroll can re-read "on screen" without redrawing (a hidden surface pauses its
/// clock; this wakes it when it scrolls back).
@MainActor
enum GoodFlowLiveRegistry {
    private static let surfaces = NSHashTable<GoodFlowSurfaceView>.weakObjects()
    static func add(_ v: GoodFlowSurfaceView) { surfaces.add(v) }
    static func reevaluateAll() { for v in surfaces.allObjects where v.isLive { v.reevaluate() } }
    static var all: [GoodFlowSurfaceView] { surfaces.allObjects }
}

struct GoodFlowSurface: UIViewRepresentable {
    let spec: GoodFlowPictureSpec
    var isLive = false
    var layerScale: CGFloat? = nil

    func makeUIView(context: Context) -> GoodFlowSurfaceView {
        let v = GoodFlowSurfaceView(frame: .zero)
        GoodFlowLiveRegistry.add(v)
        configure(v)
        return v
    }
    func updateUIView(_ v: GoodFlowSurfaceView, context: Context) { configure(v) }
    private func configure(_ v: GoodFlowSurfaceView) {
        let spec = self.spec
        v.makeUniforms = { w, h, s in spec.uniforms(wPx: w, hPx: h, scale: s) }
        v.revision = spec.hashValue
        v.variant = spec.variant
        v.layerScale = layerScale
        v.isLive = isLive
    }
}

// MARK: - the detail image

/// The expanded detail image for an entry with no photo: full width, square corners, the foot fading into the page
/// (ruled 11-24), glass and edge bend at the bench's defaults (11-27). On the Mac the field is centred on the document
/// column (the pane's centre, where `.macReadingColumn()` centres the text; his 11-20 hero rulings).
struct GoodFlowDetailHero: View {
    let node: Node
    let height: CGFloat
    let page: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var env
    @Environment(CorpusStore.self) private var store
    @State private var settings = GoodFlowSettings.shared

    var body: some View {
        let theme: GoodFlowTheme = scheme == .dark ? .dark : .light
        let (signals, _) = GoodFlowHeld.signals(for: node, store: store, partsFloor: settings.partsFloor)
        let spec = Self.spec(signals: signals, theme: theme, page: page.goodFlowSRGB(in: env), settings: settings)
        let phone = !GoodFlowSettings.isMac
        GoodFlowSurface(spec: spec, isLive: settings.live, layerScale: (phone && settings.liveScale2x && settings.live) ? 2 : nil)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityIdentifier("goodFlow.hero")
            .accessibilityHidden(true)
            .onDisappear { GoodFlowHeld.release(node.id) }
    }
    /// The entry view's picture (k.5c: one function, the Map card draws it too): its framing with frame-fit, the foot fade,
    /// the app's variant, on `page`.
    static func spec(signals: GoodFlowSignals, theme: GoodFlowTheme, page: SIMD3<Double>, settings: GoodFlowSettings) -> GoodFlowPictureSpec {
        GoodFlowPictureSpec(signals: signals, theme: theme, page: page, framing: settings.framing(theme), fadeFoot: true, variant: settings.variant)
    }
}

// MARK: - the scrolled band (a still, as T approved: "it actually looks quite lovely, so let's keep that for sure")

/// The pinned band the hero collapses into, drawn at Width scale (the field by the band's width), no foot fade, frame-
/// fit off (frame-fit.md: the scrolled band stays as approved). A still from the cache; until it lands, the page.
struct GoodFlowBandStill: View {
    let node: Node
    let width: CGFloat
    let height: CGFloat
    let page: Color
    var onLuminance: ((Double) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var env
    @Environment(\.displayScale) private var displayScale
    @Environment(CorpusStore.self) private var store
    @State private var settings = GoodFlowSettings.shared
    @State private var cache = GoodFlowStillCache.shared

    static func spec(node: Node, signals: GoodFlowSignals, theme: GoodFlowTheme, page: SIMD3<Double>, settings: GoodFlowSettings,
                     width: CGFloat, height: CGFloat) -> GoodFlowPictureSpec {
        var f = settings.framing(theme)
        f.zoom = Double(max(width, height) / max(min(width, height), 1))   // Width: the spike's band
        f.posX = 0; f.posY = 0; f.fit = 0
        return GoodFlowPictureSpec(signals: signals, theme: theme, page: page, framing: f, fadeFoot: false, variant: settings.variant)
    }

    var body: some View {
        let theme: GoodFlowTheme = scheme == .dark ? .dark : .light
        let (signals, _) = GoodFlowHeld.signals(for: node, store: store, partsFloor: settings.partsFloor)
        let spec = Self.spec(node: node, signals: signals, theme: theme, page: page.goodFlowSRGB(in: env), settings: settings,
                             width: width, height: height)
        let key = GoodFlowStillCache.Key(spec: spec, wPx: Int((width * displayScale).rounded()), hPx: Int((height * displayScale).rounded()))
        Group {
            if let img = cache.result(key)?.image {
                Image(decorative: img, scale: displayScale).resizable().frame(width: width, height: height)
            } else {
                page.frame(width: width, height: height)
            }
        }
        .onAppear { cache.request(key, spec: spec, scale: Double(displayScale)) }
        .onChange(of: key) { _, k in cache.request(k, spec: spec, scale: Double(displayScale)) }
        .onChange(of: cache.result(key)?.leftLuminance, initial: true) { _, l in if let l { onLuminance?(l) } }
        .accessibilityIdentifier("goodFlow.band")
        .onDisappear { GoodFlowHeld.release(node.id) }
    }
}

// MARK: - the still cache

/// Stills keyed by everything the picture depends on, drawn off the main thread one at a time, newest wanted first.
/// Spike round 2's lesson is the rule here: a request that is dropped before it draws LEAVES "in flight", so a later
/// request for the same key is queued again (the Cards light break: dropped jobs stuck in flight for ever).
@MainActor @Observable
final class GoodFlowStillCache {
    static let shared = GoodFlowStillCache()
    struct Key: Hashable { let spec: GoodFlowPictureSpec; let wPx: Int; let hPx: Int }
    struct Result { let image: CGImage; let leftLuminance: Double; let gpuMs: Double }

    private var results: [Key: Result] = [:]
    /// Bumped by every purge (memory warning, the Hero theme back to Today): a card on screen asks for its still again.
    private(set) var generation = 0
    @ObservationIgnored private var order: [Key] = []               // least recently used first
    @ObservationIgnored private(set) var inFlight: Set<Key> = []
    @ObservationIgnored private var pending: [(key: Key, spec: GoodFlowPictureSpec, scale: Double, sticky: Bool)] = []
    @ObservationIgnored private var working = false
    @ObservationIgnored private let worker = DispatchQueue(label: "goodflow.stills", qos: .userInitiated)
    @ObservationIgnored private let renderer = GoodFlowStillRenderer()
    /// Hero theme fix · 3 — about 40 MB of stills: two screens of cards (an iPhone grid card ~0.8 MB at its 2× still) plus
    /// the entry view's band (~2–4 MB) and the Map card. A card on screen asks again if its still was trimmed (`generation`).
    @ObservationIgnored var budgetBytes = 40 << 20
    /// Counters for the speed gate (never entry text): stills drawn, their summed GPU ms, requests cancelled before a draw.
    @ObservationIgnored private(set) var drawn = 0
    @ObservationIgnored private(set) var gpuMsTotal = 0.0
    @ObservationIgnored private(set) var cancelledBeforeDraw = 0

    func result(_ k: Key) -> Result? { results[k] }

    /// Ask for a still. A plain request (the entry view's band, a dial drag) replaces the other plain requests still
    /// waiting: only the newest wanted still waits. A STICKY request (a card: Cards, the Map card) is never dropped by
    /// another request; its card withdraws it with `cancel` when it leaves the screen.
    func request(_ k: Key, spec: GoodFlowPictureSpec, scale: Double, sticky: Bool = false) {
        guard k.wPx > 1, k.hPx > 1 else { return }
        if results[k] != nil { touch(k); return }
        if inFlight.contains(k) {
            if sticky, let i = pending.firstIndex(where: { $0.key == k }) {   // wanted again: to the front, and kept
                var e = pending.remove(at: i); e.sticky = true; pending.append(e)
            }
            return
        }
        if !sticky { dropPending() }
        inFlight.insert(k)
        pending.append((k, spec, scale, sticky))
        pump()
    }
    /// A card left the screen: its still is no longer wanted unless it is already drawing.
    func cancel(_ k: Key) {
        guard let i = pending.firstIndex(where: { $0.key == k }) else { return }
        pending.remove(at: i); inFlight.remove(k); cancelledBeforeDraw += 1
    }
    /// Memory warning, or the look turned off.
    func purge() { results.removeAll(); order.removeAll(); dropPending(sticky: true); generation &+= 1 }
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    private init() {
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GoodFlowStillCache.shared.purge() }
        }
    }
    /// Drop the queued plain requests not in `keep` (a screen went away); `sticky: true` drops the cards' too. Each dropped
    /// one leaves in-flight.
    func dropPending(keeping keep: Set<Key> = [], sticky: Bool = false) {
        let drop: ((key: Key, spec: GoodFlowPictureSpec, scale: Double, sticky: Bool)) -> Bool = { !keep.contains($0.key) && (sticky || !$0.sticky) }
        let dropped = pending.filter(drop)
        pending.removeAll(where: drop)
        for d in dropped { inFlight.remove(d.key) }
    }
    var pendingCount: Int { pending.count }
    /// The stills' bytes (the speed gate).
    var cachedBytes: Int { results.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }

    private func pump() {
        guard !working, !pending.isEmpty else { return }
        working = true
        let (k, spec, scale, _) = pending.removeLast()               // the newest request first
        let r = renderer
        worker.async { [weak self] in
            let u = spec.uniforms(wPx: k.wPx, hPx: k.hPx, scale: scale)
            let out = r.render(u, variant: spec.variant)
            let lum = out.map { Self.leftLuminance($0.rgba, w: k.wPx, h: k.hPx) } ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = false
                self.inFlight.remove(k)
                if let out {
                    self.drawn += 1; self.gpuMsTotal += out.gpuMs
                    self.store(k, Result(image: out.image, leftLuminance: lum, gpuMs: out.gpuMs))
                }
                self.pump()
            }
        }
    }
    private func touch(_ k: Key) { if let i = order.firstIndex(of: k) { order.remove(at: i) }; order.append(k) }
    private func store(_ k: Key, _ r: Result) {
        results[k] = r; touch(k)
        var bytes = results.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        while bytes > budgetBytes, order.count > 1 {
            let old = order.removeFirst()
            if let o = results.removeValue(forKey: old) { bytes -= o.image.bytesPerRow * o.image.height }
        }
    }
    /// The mean relative luminance (sRGB-encoded, Rec. 709 weights) of the left 40 %: where the band's title sits.
    nonisolated static func leftLuminance(_ rgba: [UInt8], w: Int, h: Int) -> Double {
        let x1 = max(1, w * 2 / 5); var sum = 0.0, n = 0
        for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: x1, by: 2) {
            let i = (y * w + x) * 4
            sum += (0.2126 * Double(rgba[i]) + 0.7152 * Double(rgba[i + 1]) + 0.0722 * Double(rgba[i + 2])) / 255; n += 1
        } }
        return n > 0 ? sum / Double(n) : 0
    }
}

// MARK: - 2d · amend k · k.5 — the Map card's picture (the entry view's Good Flow picture in a card's hero zone)

/// One card's picture: the entry `id`, the still's key (spec + pixels) and the display scale it is drawn at.
struct MapFocalPicture: Equatable {
    let id: String
    let key: GoodFlowStillCache.Key
    let scale: Double
}

extension EnvironmentValues {
    /// k.5 — set by the Map's card overlay only (`MapFocalOverlay`); nil for every other `NodeCardView` caller.
    @Entry var mapCardGoodFlow: MapFocalPicture? = nil
    /// Hero theme fix · 3 — true for the Map's card (`CanvasView`): its picture is the Map's decision (`mapCardGoodFlow`),
    /// never the card's own (the iPhone's card relays itself out through the morph).
    @Entry var mapCardHost: Bool = false
}

/// k.5 — the Map card's Good Flow picture: the ENTRY VIEW's spec (`GoodFlowDetailHero`: its framing with frame-fit, the foot
/// fade, the app's variant, the entry's held signals `GoodFlowHeld`) on the card's own ground as the page, at the card's hero
/// zone (the photo's frame: `CardHeroFade` over the carousel face's zone), drawn by the still cache off the main thread.
@MainActor
enum GoodFlowCardPicture {
    /// The card's ground under its text band, sRGB 0…1: dark = the card's base token (`mapBackground(dark: true)`, what a
    /// photo card's body draws), light = the card surface (`CardSurfaceResolved`).
    static func page(dark: Bool) -> SIMD3<Double> {
        let c = dark ? UIColor(AppearancePalette.mapBackground(dark: true)) : UIColor(Color(hexString: CardSurfaceResolved.resolvedCardBackgroundHex))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Double(r), Double(g), Double(b))
    }
    static func spec(signals: GoodFlowSignals, dark: Bool, settings: GoodFlowSettings = .shared) -> GoodFlowPictureSpec {
        GoodFlowDetailHero.spec(signals: signals, theme: dark ? .dark : .light, page: page(dark: dark), settings: settings)   // k.5c
    }
    /// The hero zone of a card `w` pt wide (5:7, the carousel face the Map's card renders): the photo's frame.
    static func heroSize(cardWidth w: CGFloat, dark: Bool) -> CGSize {
        let zone = w * 1.4 * CGFloat(CardTuningDefaults.value(.carousel, .heroZone))
        return CGSize(width: w, height: CardHeroFade.frameHeight(zone: zone, CardHeroFade.current(dark: dark)))
    }
    /// The picture for entry `node` in a card `cardWidth` pt wide (signals: the entry view's, read without holding: k.5c).
    static func picture(node: Node, store: CorpusStore, dark: Bool, cardWidth: CGFloat, displayScale: Double) -> MapFocalPicture? {
        guard cardWidth > 1 else { return nil }
        let gf = GoodFlowSettings.shared
        let sig = GoodFlowHeld.peek(for: node, store: store, partsFloor: gf.partsFloor)   // k.5c — not held (review L4)
        let size = heroSize(cardWidth: cardWidth, dark: dark)
        let key = GoodFlowStillCache.Key(spec: spec(signals: sig, dark: dark, settings: gf), wPx: Int((size.width * displayScale).rounded()),
                                         hPx: Int((size.height * displayScale).rounded()))
        return MapFocalPicture(id: node.id, key: key, scale: displayScale)
    }
    /// Hero theme fix · 3 — the same picture for a card whose hero zone (the photo's frame) is `heroSize` pt: the carousel and
    /// vertical cards outside the Map (`NodeCardView`). Their signals are the cards' (held per entry version).
    static func picture(node: Node, store: CorpusStore, dark: Bool, heroSize: CGSize, displayScale: Double) -> MapFocalPicture? {
        guard heroSize.width > 1, heroSize.height > 1 else { return nil }
        let gf = GoodFlowSettings.shared
        let sig = MacCardGoodFlowSignals.signals(for: node, store: store, partsFloor: gf.partsFloor)
        let sc = stillScale(displayScale)
        let key = GoodFlowStillCache.Key(spec: spec(signals: sig, dark: dark, settings: gf), wPx: Int((heroSize.width * sc).rounded()),
                                         hPx: Int((heroSize.height * sc).rounded()))
        return MapFocalPicture(id: node.id, key: key, scale: sc)
    }
    /// Hero theme fix · 3 (speed gate) — card stills are drawn at most at 2× (a soft field; at 3× an iPhone screen of cards
    /// cost ~2.25× the memory for no visible gain).
    static func stillScale(_ displayScale: Double) -> Double { min(displayScale, 2) }
    /// List seam (2026-12-16) + List thumb rim (2026-12-17) — the thumbnail's picture: the entry's, with the entry view's band
    /// edges taken off: no foot fade into the page, no edge bend, and no glass. The glass's rim light (a ~3 pt highlight inside
    /// the frame's top and side edges, `finish()` in GoodFlow.metal) is switched off by the foot fade, so the entry view never
    /// shows it; with the fade gone it lit the thumbnail's edges. Cards keep their glass (their rounded edge, by design).
    static let thumbnailZoom = 2.3
    static func thumbnailSpec(signals: GoodFlowSignals, dark: Bool, settings: GoodFlowSettings = .shared) -> GoodFlowPictureSpec {
        var sp = spec(signals: signals, dark: dark, settings: settings)
        sp.fadeFoot = false; sp.framing.edgeBend = false; sp.framing.glass = false
        // Cloud keys first cut, outcome 6 (T ruled 2026-12-17: "at thumbnail size the colour fills the square") — the
        // field drawn at 2.3× so its pale paper falls outside the 40 pt square. Measured on the bench entries e0–e5, light
        // and dark (`build/runs/thumbfill`): pale pixels at most 43 % of a square at 1×, 1.8 % at 2×, 1.0 % at 2.3×; 2.6×
        // fills too but loses the field's variety.
        sp.framing.zoom = thumbnailZoom
        #if DEBUG
        // The before / after and the looks guard's positive control: `-GoodFlowThumbGlass YES` puts the glass back (the rim).
        if UserDefaults.standard.bool(forKey: "GoodFlowThumbGlass") { sp.framing.glass = settings.glass }
        // Cloud keys first cut, outcome 6 (the fill) — `-GoodFlowThumbZoom <x>`: measure a framing before baking it.
        let z = UserDefaults.standard.double(forKey: "GoodFlowThumbZoom"); if z > 0 { sp.framing.zoom = z }
        #endif
        return sp
    }
    /// List seam (2026-12-16) — a thumbnail (the Mac List's 40 pt square): `thumbnailSpec`, a clean crop of the field.
    static func thumbnail(node: Node, store: CorpusStore, dark: Bool, size: CGSize, displayScale: Double) -> MapFocalPicture? {
        guard size.width > 1, size.height > 1 else { return nil }
        let gf = GoodFlowSettings.shared
        let sp = thumbnailSpec(signals: MacCardGoodFlowSignals.signals(for: node, store: store, partsFloor: gf.partsFloor), dark: dark, settings: gf)
        let sc = stillScale(displayScale)
        let key = GoodFlowStillCache.Key(spec: sp, wPx: Int((size.width * sc).rounded()), hPx: Int((size.height * sc).rounded()))
        return MapFocalPicture(id: node.id, key: key, scale: sc)
    }
    /// Ask the cache for it (one draw on its worker; a landed still is touched, an in-flight one is left). Sticky: a card's.
    static func request(_ p: MapFocalPicture) { GoodFlowStillCache.shared.request(p.key, spec: p.key.spec, scale: p.scale, sticky: true) }
}

/// k.5 — the card's hero picture: the still once it landed, else nothing (the card's ground shows; never the gradient).
struct GoodFlowCardStill: View {
    let picture: MapFocalPicture
    /// The Map card keeps its request when it goes (its close morph; a reopen finds it drawn); a card in Cards withdraws it.
    var cancelKept = false
    @State private var cache = GoodFlowStillCache.shared
    var body: some View {
        Group {
            if let img = cache.result(picture.key)?.image {
                Image(decorative: img, scale: picture.scale).resizable()
            } else {
                Color.clear
            }
        }
        #if DEBUG
        .onGeometryChange(for: CGSize.self) { $0.size } action: { Self.debugLaidOut[picture.id] = $0 }   // k.5c — the size oracle
        #endif
        .task(id: CardStillAsk(key: picture.key, generation: cache.generation)) { GoodFlowCardPicture.request(picture) }
        .onDisappear { if !cancelKept { cache.cancel(picture.key) } }
        .onChange(of: picture.key) { old, new in   // re-sized: the old size is no longer wanted
            if !cancelKept { cache.cancel(old) }
            #if DEBUG || PERFLOG
            HeroCardsProbe.unmount(old); HeroCardsProbe.mount(new, id: picture.id)
            HeroCardsProbe.rekey(old, new)
            #endif
        }
        #if DEBUG || PERFLOG
        .onAppear { HeroCardsProbe.mount(picture.key, id: picture.id) }
        .onDisappear { HeroCardsProbe.unmount(picture.key) }
        #endif
        .accessibilityHidden(true)
        .accessibilityIdentifier("mapCard.goodFlow")
    }
    #if DEBUG
    /// k.5c (review L5) — the hero zone's laid-out size (pt) per entry, as SwiftUI laid the card out.
    static var debugLaidOut: [String: CGSize] = [:]
    #endif
}

/// Hero theme fix · 4 — an entry's Good Flow picture filling whatever frame it is given (the Mac List's thumbnail, the
/// Dashboard's pick-up tiles): the entry view's picture at that size, from the shared still cache, on `ground` until it lands.
struct HeroThemeStill: View {
    let node: Node
    var ground: Color = .clear
    /// List seam (2026-12-16) — a small square thumbnail: no foot fade, no edge bend (`GoodFlowCardPicture.thumbnail`).
    var thumbnail = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(CorpusStore.self) private var store
    var body: some View {
        GeometryReader { geo in
            ZStack {
                ground
                if let p = thumbnail
                    ? GoodFlowCardPicture.thumbnail(node: node, store: store, dark: scheme == .dark, size: geo.size, displayScale: Double(displayScale))
                    : GoodFlowCardPicture.picture(node: node, store: store, dark: scheme == .dark, heroSize: geo.size,
                                                  displayScale: Double(displayScale)) {
                    GoodFlowCardStill(picture: p)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// What a card's still request depends on: its key, and the cache's purge count (a purged still is asked for again).
struct CardStillAsk: Hashable { let key: GoodFlowStillCache.Key; let generation: Int }

/// Hero theme fix · 3 — a whole card's Good Flow picture (iPhone and iPad Cards grid: `NodeGridTile`), the same picture the
/// Mac's Cards grid draws (`GFUniforms.card` on the card's ground), from the shared still cache. Until it lands, the ground.
struct GoodFlowCardFill: View {
    let node: Node
    let size: CGSize
    let heroFrac: Double
    var cornerPt: Double = 14
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var env
    @Environment(CorpusStore.self) private var store
    @State private var cache = GoodFlowStillCache.shared

    /// The card's ground under the picture (today's tile ground): the dark ground, or the parchment.
    static func ground(dark: Bool) -> Color {
        dark ? AppearancePalette.mapBackground(dark: true)
            : AppearancePalette.parchmentGround(AppearancePalette.cwParchmentHex, lightness: CardSurfaceResolved.baseLightness)
    }
    static func spec(node: Node, store: CorpusStore, dark: Bool, page: SIMD3<Double>, heroFrac: Double, cornerPt: Double) -> GoodFlowPictureSpec {
        spec(signals: MacCardGoodFlowSignals.signals(for: node, store: store, partsFloor: GoodFlowSettings.shared.partsFloor),
             dark: dark, page: page, heroFrac: heroFrac, cornerPt: cornerPt)
    }
    /// The same from given signals (List thumb rim, 2026-12-17: the edge sweep and the looks guard's Good Flow card cell).
    static func spec(signals: GoodFlowSignals, dark: Bool, page: SIMD3<Double>, heroFrac: Double, cornerPt: Double) -> GoodFlowPictureSpec {
        let gf = GoodFlowSettings.shared
        let theme: GoodFlowTheme = dark ? .dark : .light
        var f = gf.framing(theme)
        f.zoom = 1; f.posX = 0; f.posY = 0; f.fit = 0; f.fitMargin = 0; f.fitPitch = 0   // the entry view's dials: not the card's
        return GoodFlowPictureSpec(signals: signals, theme: theme, page: page, framing: f, fadeFoot: false, variant: gf.variant,
                                   card: GoodFlowCardShape(heroFrac: heroFrac, cornerPt: cornerPt))
    }

    var body: some View {
        let dark = scheme == .dark
        let ground = Self.ground(dark: dark)
        let spec = Self.spec(node: node, store: store, dark: dark, page: ground.goodFlowSRGB(in: env), heroFrac: heroFrac, cornerPt: cornerPt)
        let sc = GoodFlowCardPicture.stillScale(Double(displayScale))
        let key = GoodFlowStillCache.Key(spec: spec, wPx: Int((size.width * sc).rounded()), hPx: Int((size.height * sc).rounded()))
        ZStack {
            ground
            if let img = cache.result(key)?.image { Image(decorative: img, scale: sc).resizable() }
        }
        .frame(width: size.width, height: size.height)
        .task(id: CardStillAsk(key: key, generation: cache.generation)) { cache.request(key, spec: spec, scale: sc, sticky: true) }
        .onDisappear { cache.cancel(key) }
        .onChange(of: key) { old, new in
            cache.cancel(old)
            #if DEBUG || PERFLOG
            HeroCardsProbe.unmount(old); HeroCardsProbe.mount(new, id: node.id)
            HeroCardsProbe.rekey(old, new)
            #endif
        }
        #if DEBUG || PERFLOG
        .onAppear { HeroCardsProbe.mount(key, id: node.id) }
        .onDisappear { HeroCardsProbe.unmount(key) }
        #endif
        .accessibilityHidden(true)
        .accessibilityIdentifier("card.goodFlow")
    }
}

// MARK: - the floating tuner (outcome 3: a tuner he can see while he looks; his 10-16 rule)

/// A small button over the detail view opens the panel; the panel floats, drags, and every dial applies at once.
struct GoodFlowTunerOverlay: View {
    let node: Node
    let bandSize: CGSize
    @State private var settings = GoodFlowSettings.shared
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    /// Above the iPhone's dock (search pill + capture button); the Mac has none.
    static var bottomClearance: CGFloat { GoodFlowSettings.isMac ? 24 : 118 }

    var body: some View {
        if settings.tunerOpen {
            GoodFlowTunerPanel(node: node, bandSize: bandSize)
                .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                .gesture(DragGesture().updating($drag) { v, s, _ in s = v.translation }
                    .onEnded { v in offset.width += v.translation.width; offset.height += v.translation.height })
                .padding(.bottom, Self.bottomClearance)
                .transition(.opacity)
        } else {
            Button { settings.tunerOpen = true } label: {
                Label("Good Flow", systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.bottom, Self.bottomClearance)
            .accessibilityIdentifier("goodFlow.tunerButton")
        }
    }
}

struct GoodFlowTunerPanel: View {
    let node: Node
    let bandSize: CGSize
    @State private var settings = GoodFlowSettings.shared
    @AppStorage(AppearanceOverride.storageKey) private var appearance = AppearanceOverride.system.rawValue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(CorpusStore.self) private var store
    @State private var copied = false
    private let isMac = GoodFlowSettings.isMac

    private func row(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: String, id: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11, weight: .medium)).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range).accessibilityIdentifier(id)
            Text(String(format: fmt, value.wrappedValue)).font(.system(size: 11).monospacedDigit()).frame(width: 40, alignment: .trailing)
        }
    }

    var body: some View {
        let theme: GoodFlowTheme = scheme == .dark ? .dark : .light
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Good Flow (testing)").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { settings.tunerOpen = false } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                    .buttonStyle(.plain).accessibilityIdentifier("goodFlow.tunerClose")
            }
            Picker("Hero theme", selection: Binding(get: { settings.heroThemeStored }, set: { settings.heroThemeStored = $0 })) {
                ForEach(HeroTheme.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("goodFlow.look")
            row("Scale", Binding(get: { settings.zoom }, set: { settings.zoom = $0 }), 0.5...4, "%.2f×", id: "goodFlow.zoom")
            row("Position x", Binding(get: { settings.posX }, set: { settings.posX = $0 }), -0.5...0.5, "%.2f", id: "goodFlow.posX")
            row("Position y", Binding(get: { settings.posY }, set: { settings.posY = $0 }), -0.5...0.5, "%.2f", id: "goodFlow.posY")
            row("Frame-fit", Binding(get: { settings.fit }, set: { settings.fit = $0 }), 0...1, "%.2f", id: "goodFlow.fit")
            if theme == .dark {
                row("Tint (dark)", Binding(get: { settings.tintDark }, set: { settings.tintDark = $0 }), 0...1, "%.2f", id: "goodFlow.tint")
            } else {
                row("Tint (light)", Binding(get: { settings.tintLight }, set: { settings.tintLight = $0 }), 0...1, "%.2f", id: "goodFlow.tint")
            }
            row("Parts floor", Binding(get: { settings.partsFloor }, set: { settings.partsFloor = $0 }), 1...3, "%.2f", id: "goodFlow.partsFloor")
            HStack(spacing: 12) {
                Toggle("Glass", isOn: Binding(get: { settings.glass }, set: { settings.glass = $0 })).accessibilityIdentifier("goodFlow.glass")
                Toggle("Edge bend", isOn: Binding(get: { settings.edgeBend }, set: { settings.edgeBend = $0 })).accessibilityIdentifier("goodFlow.edgeBend")
            }.font(.system(size: 12))
            HStack(spacing: 12) {
                Toggle("Live", isOn: Binding(get: { settings.live }, set: { settings.live = $0 })).accessibilityIdentifier("goodFlow.live")
                if !isMac {
                    Toggle("2× layer", isOn: Binding(get: { settings.liveScale2x }, set: { settings.liveScale2x = $0 }))
                        .disabled(!settings.live).accessibilityIdentifier("goodFlow.liveScale2x")
                }
            }.font(.system(size: 12))
            Toggle("Scrolled band", isOn: Binding(get: { settings.scrolledBand }, set: { settings.scrolledBand = $0 }))
                .font(.system(size: 12)).accessibilityIdentifier("goodFlow.scrolledBand")
            Picker("Appearance", selection: $appearance) {
                Text("Light").tag(AppearanceOverride.light.rawValue)
                Text("Dark").tag(AppearanceOverride.dark.rawValue)
                Text("System").tag(AppearanceOverride.system.rawValue)
            }
            .pickerStyle(.segmented).accessibilityIdentifier("goodFlow.appearance")
            if let why = GoodFlowSurfaceView.liveBlockedBy, settings.live {
                Text("Live is paused: \(why)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Button(copied ? "Copied" : "Copy values") {
                    let (s, slot) = GoodFlowHeld.signals(for: node, store: store, partsFloor: settings.partsFloor)
                    UIPasteboard.general.string = settings.copyText(bandPt: bandSize, scale: Double(displayScale), theme: theme,
                                                                    signals: s, regionSlot: slot)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .accessibilityIdentifier("goodFlow.copy")
                Spacer()
                Button("Reset") { settings.resetDials() }.accessibilityIdentifier("goodFlow.reset")
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .padding(12)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, x: 0, y: 6)
    }
}

// MARK: - the testing switch (Settings › About › Version ×5)

#if DEBUG || DEVSWITCHES
/// Tuners put away (T 12-28: "the tuner overlay … put away, both for this and for good flow") — the floating tuners show
/// only when switched on here. Off (the default) they show on no screen; their values still apply.
struct TunersTestingPanel: View {
    @State private var goodFlow = GoodFlowSettings.shared
    #if DEBUG || TESTFLIGHT
    @State private var appearanceShown = AppearanceTuning.handleShown
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if DEBUG || TESTFLIGHT
            if AppearanceTuning.isLive {
                Toggle("Appearance tuner (testing)", isOn: Binding(get: { appearanceShown },
                                                                   set: { appearanceShown = $0; AppearanceTunerWindow.setShown($0) }))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
                    .accessibilityIdentifier("tunersTesting.appearance")
            }
            #endif
            Toggle("Good Flow tuner (testing)", isOn: Binding(get: { goodFlow.tunerShown }, set: { goodFlow.tunerShown = $0 }))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
                .accessibilityIdentifier("tunersTesting.goodFlow")
            Text("Off: the tuner is put away. The values it holds still apply.")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
    }
}

/// The Hero theme (Hero theme fix, 2026-12-15): how every entry without a photo is drawn, on every surface (testing builds
/// only; Today stays the default). The Good Flow dials live in the floating tuner over the entry view.
struct GoodFlowTestingPanel: View {
    @State private var settings = GoodFlowSettings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hero theme (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            Picker("Hero theme", selection: Binding(get: { settings.heroThemeStored }, set: { settings.heroThemeStored = $0 })) {
                ForEach(HeroTheme.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("goodFlowTestingLook")
            Text("How entries without a photo are drawn everywhere: the entry view, Cards, the Map card, List, Recents and Quick Capture. With Good Flow and \u{201C}Good Flow tuner (testing)\u{201D} on, open an entry and tap \u{201C}Good Flow\u{201D} at the bottom for the dials.")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
        .padding(.top, 8)
    }
}
#endif

#if DEBUG || PERFLOG
// MARK: - Hero theme fix · 3 — the Cards speed gate (`-HeroCardsBench grid2|grid3|carousel|vertical`)

/// The card stills on screen, and how the Cards scroll went: with `-HeroCardsBench`, a line every 0.25 s and one SUMMARY per
/// run (`[HeroCards] …`): stills mounted / landed / pending, stills drawn and their mean GPU ms, the cache's MB, requests
/// cancelled, the most keys one card asked for (a card that re-keys while it scrolls), frames during the flicks (fps, hitches
/// over 1.5 frame intervals, the worst), the footprint, and after each flick whether every mounted card had its still 1 s
/// after the scroll stopped. Counts only: no entry text.
@MainActor
enum HeroCardsProbe {
    static let on = UserDefaults.standard.string(forKey: "HeroCardsBench") != nil
    private static var mounted: [GoodFlowStillCache.Key: Int] = [:]
    private static var keysPerCard: [String: Set<Int>] = [:]
    static func mount(_ k: GoodFlowStillCache.Key, id: String) {
        guard on else { return }
        mounted[k, default: 0] += 1; keysPerCard[id, default: []].insert(k.hashValue)
    }
    static func unmount(_ k: GoodFlowStillCache.Key) {
        guard on, let n = mounted[k] else { return }
        if n <= 1 { mounted[k] = nil } else { mounted[k] = n - 1 }
    }
    static var counts: (mounted: Int, landed: Int) {
        let c = GoodFlowStillCache.shared
        return (mounted.count, mounted.keys.filter { c.result($0) != nil }.count)
    }
    static var maxKeysPerCard: Int { keysPerCard.values.map(\.count).max() ?? 0 }
    private static var rekeys = 0
    static func rekey(_ a: GoodFlowStillCache.Key, _ b: GoodFlowStillCache.Key) {
        guard on else { return }
        rekeys += 1
        if rekeys <= 8 { NSLog("[HeroCards] rekey %dx%d -> %dx%d spec same %d", a.wPx, a.hPx, b.wPx, b.hPx, a.spec == b.spec ? 1 : 0) }
    }
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

/// Drives the Cards' scroll view by itself (no XCUITest: the Simulator and the phone bench alike): opens Cards at the asked
/// layout, rests, then 6 flicks one way and 6 back (each starting at 4,000 pt/s and slowing as UIKit's normal deceleration,
/// 1.5 s of rest after each), moving the scroll view's offset every display frame, as a finger's flick would.
@MainActor
final class HeroCardsBench: NSObject {
    static var current: HeroCardsBench?
    enum Layout: String { case grid2, grid3, carousel, vertical
        var columns: Int { switch self { case .grid2: 2; case .grid3: 3; case .carousel: 1; case .vertical: 4 } }
    }
    let layout: Layout
    private var link: CADisplayLink?
    private weak var scroll: UIScrollView?
    private var velocity: CGFloat = 0
    private var direction: CGFloat = 1
    private var last: CFTimeInterval = 0
    private var flicking = false
    // frames during the flicks
    private var frames = 0, hitches = 0, worstMs = 0.0, flickTime = 0.0
    private var peakMB = 0.0
    private var settles: [(ok: Bool, mounted: Int, landed: Int)] = []
    private var blankMs = 0.0, maxBlankMs = 0.0, blankSince: CFTimeInterval?
    private var lines: Timer?
    private var blobPendingAtSettle = 0

    init(layout: Layout) { self.layout = layout }

    static func startIfAsked(store: CorpusStore, router: AppRouter) {
        guard let raw = UserDefaults.standard.string(forKey: "HeroCardsBench"), let l = Layout(rawValue: raw) else { return }
        let b = HeroCardsBench(layout: l); current = b
        Task { @MainActor in await b.run(store: store, router: router) }
    }

    /// Every line also goes to `Caches/herocards.txt` (the phone run copies it back: NSLog is not readable there).
    private func log(_ s: String) {
        NSLog("[HeroCards] %@", s)
        guard s.contains("SUMMARY") || s.contains("BLOBS") || s.contains(" start ") || s.contains("FAIL") || s.contains("DONE") else { return }
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("herocards.txt")
        let line = Data(("[HeroCards] " + s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: url) }
    }
    private var head: String { "layout=\(layout.rawValue) theme=\(HeroResolver.theme.rawValue)" }

    func run(store: CorpusStore, router: AppRouter) async {
        UserDefaults.standard.set(layout.columns, forKey: "gridColumnCount")
        for _ in 0..<160 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
        var s = store.filterState(for: .corpus); s.viewMode = .grid; store.setFilterState(s, for: .corpus)
        router.entryMode = .canvas
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        guard let sv = findScroll() else { log("\(head) FAIL no scroll view"); return }
        scroll = sv
        let restMB = HeroCardsProbe.footprintMB()
        log("\(head) start entries=\(store.nodes.count) scroll=\(Int(sv.contentSize.width))x\(Int(sv.contentSize.height)) bounds=\(Int(sv.bounds.width))x\(Int(sv.bounds.height)) restMB=\(String(format: "%.0f", restMB))")
        lines = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { HeroCardsBench.current?.line() } }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common); link = l
        for k in 0..<12 {
            if k == 6 { direction = -direction }
            flicking = true; velocity = 4000; last = 0
            while flicking { try? await Task.sleep(nanoseconds: 16_000_000) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let c = HeroCardsProbe.counts
            settles.append((c.landed == c.mounted, c.mounted, c.landed))
            blobPendingAtSettle = max(blobPendingAtSettle, BlobLookStillCache.shared.pendingCount)   // blob pilot: Today's stills
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        link?.invalidate(); lines?.invalidate()
        let c = GoodFlowStillCache.shared
        let ok = settles.filter(\.ok).count
        log(String(format: "SUMMARY %@ flicks=12 fps=%.1f frames=%d hitches=%d (%.1f%%) worstMs=%.1f settledWithAllStills=%d/12 maxBlankMs=%.0f restMB=%.0f peakMB=%.0f endMB=%.0f drawn=%d gpuAvgMs=%.2f cacheMB=%.1f cancelled=%d maxKeysPerCard=%d",
                   head, flickTime > 0 ? Double(frames) / flickTime : 0, frames, hitches, frames > 0 ? 100 * Double(hitches) / Double(frames) : 0,
                   worstMs, ok, maxBlankMs, restMB, peakMB, HeroCardsProbe.footprintMB(), c.drawn, c.drawn > 0 ? c.gpuMsTotal / Double(c.drawn) : 0,
                   Double(c.cachedBytes) / 1_048_576, c.cancelledBeforeDraw, HeroCardsProbe.maxKeysPerCard))
        let bl = BlobLookStillCache.shared
        log(String(format: "BLOBS engine=%@ drawn=%d gpuAvgMs=%.2f cacheMB=%.1f maxPendingAtSettle=%d", BlobLookEngine.shader ? "shader" : "swiftui",
                   bl.drawn, bl.drawn > 0 ? bl.gpuMsTotal / Double(bl.drawn) : 0, Double(bl.cachedBytes) / 1_048_576, blobPendingAtSettle))
        log("\(head) DONE")
    }

    private func line() {
        let c = HeroCardsProbe.counts, g = GoodFlowStillCache.shared
        let mb = HeroCardsProbe.footprintMB(); peakMB = max(peakMB, mb)
        let now = CACurrentMediaTime()
        if c.landed < c.mounted { if blankSince == nil { blankSince = now } } else if let b = blankSince { maxBlankMs = max(maxBlankMs, (now - b) * 1000); blankSince = nil }
        log(String(format: "%@ mounted=%d landed=%d pending=%d drawn=%d cacheMB=%.1f footprintMB=%.0f flicking=%d", head, c.mounted, c.landed, g.pendingCount, g.drawn,
                   Double(g.cachedBytes) / 1_048_576, mb, flicking ? 1 : 0))
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let sv = scroll else { return }
        let now = l.timestamp
        defer { last = now }
        guard flicking, last > 0 else { return }
        let dt = now - last
        let expected = max(l.targetTimestamp - l.timestamp, 1.0 / 120)
        frames += 1; flickTime += dt
        if dt > expected * 1.5 { hitches += 1 }
        worstMs = max(worstMs, dt * 1000)
        let horizontal = layout == .carousel
        let ms = dt * 1000
        let step = velocity * CGFloat(dt) * direction
        velocity *= CGFloat(pow(0.998, ms))
        var o = sv.contentOffset
        let maxX = max(0, sv.contentSize.width - sv.bounds.width), maxY = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        if horizontal { o.x = min(max(o.x + step, 0), maxX) } else { o.y = min(max(o.y + step, -sv.adjustedContentInset.top), maxY) }
        sv.setContentOffset(o, animated: false)
        let atEnd = horizontal ? (o.x <= 0 || o.x >= maxX) : (o.y <= -sv.adjustedContentInset.top || o.y >= maxY)
        if velocity < 20 || atEnd { flicking = false }
    }

    /// The Cards' scroll view: the one with the most to scroll along the layout's axis.
    private func findScroll() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var best: (UIScrollView, CGFloat)?
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, s.window != nil, !s.isHidden {
                let extent = layout == .carousel ? s.contentSize.width - s.bounds.width : s.contentSize.height - s.bounds.height
                if extent > (best?.1 ?? 200) { best = (s, extent) }
            }
            v.subviews.forEach(walk)
        }
        windows.forEach(walk)
        return best?.0
    }
}
#endif
