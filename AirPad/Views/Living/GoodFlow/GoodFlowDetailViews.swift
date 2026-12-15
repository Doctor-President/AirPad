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

    func uniforms(wPx: Int, hPx: Int, scale: Double) -> GFUniforms {
        GFUniforms.detail(widthPx: wPx, heightPx: hPx, scale: scale, signals: signals, theme: theme, page: page,
                          framing: framing, fadeFoot: fadeFoot)
    }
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
    @ObservationIgnored private var order: [Key] = []               // least recently used first
    @ObservationIgnored private(set) var inFlight: Set<Key> = []
    @ObservationIgnored private var pending: [(Key, GoodFlowPictureSpec, Double)] = []
    @ObservationIgnored private var working = false
    @ObservationIgnored private let worker = DispatchQueue(label: "goodflow.stills", qos: .userInitiated)
    @ObservationIgnored private let renderer = GoodFlowStillRenderer()
    /// About 24 MB of stills (a band is ~2–4 MB).
    @ObservationIgnored var budgetBytes = 24 << 20

    func result(_ k: Key) -> Result? { results[k] }

    func request(_ k: Key, spec: GoodFlowPictureSpec, scale: Double) {
        guard k.wPx > 1, k.hPx > 1 else { return }
        if results[k] != nil { touch(k); return }
        guard !inFlight.contains(k) else { return }
        dropPending()                                               // only the newest wanted still waits (a dial drag)
        inFlight.insert(k)
        pending.append((k, spec, scale))
        pump()
    }
    /// Memory warning, or the look turned off.
    func purge() { results.removeAll(); order.removeAll(); dropPending() }
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    private init() {
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GoodFlowStillCache.shared.purge() }
        }
    }
    /// Drop the queued requests not in `keep` (a screen went away). Each dropped one leaves in-flight.
    func dropPending(keeping keep: Set<Key> = []) {
        let dropped = pending.filter { !keep.contains($0.0) }
        pending.removeAll { !keep.contains($0.0) }
        for d in dropped { inFlight.remove(d.0) }
    }
    var pendingCount: Int { pending.count }

    private func pump() {
        guard !working, !pending.isEmpty else { return }
        working = true
        let (k, spec, scale) = pending.removeLast()                  // the newest request first
        let r = renderer
        worker.async { [weak self] in
            let u = spec.uniforms(wPx: k.wPx, hPx: k.hPx, scale: scale)
            let out = r.render(u, variant: spec.variant)
            let lum = out.map { Self.leftLuminance($0.rgba, w: k.wPx, h: k.hPx) } ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = false
                self.inFlight.remove(k)
                if let out { self.store(k, Result(image: out.image, leftLuminance: lum, gpuMs: out.gpuMs)) }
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
    /// Ask the cache for it (one draw on its worker; a landed still is touched, an in-flight one is left).
    static func request(_ p: MapFocalPicture) { GoodFlowStillCache.shared.request(p.key, spec: p.key.spec, scale: p.scale) }
}

/// k.5 — the card's hero picture: the still once it landed, else nothing (the card's ground shows; never the gradient).
struct GoodFlowCardStill: View {
    let picture: MapFocalPicture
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
        .onAppear { GoodFlowCardPicture.request(picture) }
        .accessibilityHidden(true)
        .accessibilityIdentifier("mapCard.goodFlow")
    }
    #if DEBUG
    /// k.5c (review L5) — the hero zone's laid-out size (pt) per entry, as SwiftUI laid the card out.
    static var debugLaidOut: [String: CGSize] = [:]
    #endif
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
            Text("How entries without a photo are drawn everywhere: the entry view, Cards, the Map card, List, Recents and Quick Capture. With Good Flow, open an entry and tap \u{201C}Good Flow\u{201D} at the bottom for the dials.")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
        .padding(.top, 8)
    }
}
#endif
