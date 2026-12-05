import UIKit
import SwiftUI
import Metal
import Observation
import simd

// 2d · stage 3 · 3.2 — Good Flow orb stills on the new Map (design `sweep-2d/stage3-design.md` §2c, §2e).
// One stored choice, "Orbs": Flat | Reveal | All Good Flow, read by the new Map only (`MapMetalView` owns the only still
// pool: Today cannot show one, whatever the default says). An App Store build (no DEBUG, no DEVSWITCHES) compiles the
// choice to Flat and carries none of its keys or labels. The stills are Good Flow's own draw (`GoodFlowDraw.encode`, the
// app's variant) of each orb's padded slot (`GFUniforms.orb`, the spike's `.orb` case), filled into three tiers of
// mipmapped texture arrays on the Map's own queue, in a second command buffer committed right after the frame's.

/// What the new Map's orbs show ("Reveal" reveals by the model, 3.3). 2d · amend k · k.2 (T: "All Good Flow" is not
/// something he wants): `all` (3.2: every orb reveals) exists in Debug builds only, as the tests' compare path
/// (`-goodflow.map.orbs all`); the pickers offer `pickable` (Flat | Reveal), so no build shows it, and a testing
/// (DEVSWITCHES) build cannot hold it (a stored "all" parses to nil → Flat).
enum GoodFlowMapOrbs: CaseIterable {
    case flat, reveal
    #if DEBUG
    case all
    #endif

    static var allCases: [GoodFlowMapOrbs] {
        #if DEBUG
        return [.flat, .reveal, .all]
        #else
        return [.flat, .reveal]
        #endif
    }
    /// k.2 — the choices the pickers offer (Settings' "Orbs" and the tuner's), in every build.
    static let pickable: [GoodFlowMapOrbs] = [.flat, .reveal]

    /// What the new Map draws: Flat unless a testing build (structural, as `MapRendererChoice.current`).
    @MainActor static var current: GoodFlowMapOrbs {
        #if DEBUG || DEVSWITCHES
        return GoodFlowMapSettings.shared.orbs
        #else
        return .flat
        #endif
    }
    /// The Map's sharpness dial (1 = one still pixel per screen pixel at the orb's drawn size); outside testing builds the
    /// default (amend k · k.1: `GoodFlowMapDefaults`, unreachable there: Orbs compiles to Flat).
    @MainActor static var sharpness: Double {
        #if DEBUG || DEVSWITCHES
        return GoodFlowMapSettings.shared.sharp
        #else
        return GoodFlowMapDefaults.sharp
        #endif
    }
    /// 3.3 — the "Region ring" dial (a 2 pt stroke in the orb's Flat colour at its edge, alpha = its reveal); outside
    /// testing builds the default (k.1; unreachable there).
    @MainActor static var regionRing: Bool {
        #if DEBUG || DEVSWITCHES
        return GoodFlowMapSettings.shared.regionRing
        #else
        return GoodFlowMapDefaults.regionRing
        #endif
    }
}

/// 2d · amend k · k.1 — T's look values (his early look, 2026-12-04: "let's keep these values for now") as New + Reveal's
/// defaults: the ONE source (`GoodFlowMapSettings.D`, `resetDials`, and the non-testing branches of `MapReveal.dials`,
/// `GoodFlowMapOrbs.sharpness` / `.regionRing` all read it). The two points are stored relative to the bases T set them
/// against, the title start (`MapLensTuning.labelLOD`, 33 pt) and the Map's ring (`MapAnnulusTuning.radius`, 300 pt), both
/// frozen here: linked, they scale with those (`MapReveal.resolve`), so 33 × 33 / 33 = 33 and 167 × 300 / 300 = 167 exactly
/// today, and they keep their meaning (167 pt = where the lens magnifies 1.50×) if the ring is retuned.
enum GoodFlowMapDefaults {
    /// The bases T's points were set against (2026-12-04): titles begin at 33 pt; the Map's ring is 300 pt.
    static let titleBase = 33.0, ringBase = 300.0
    static let sizePt = 33.0, ringPt = 167.0
    static let soft = 1.00, sharp = 1.50
    static let regionRing = true, sizeLinked = true, ringLinked = true
}

#if DEBUG || DEVSWITCHES
extension GoodFlowMapOrbs {
    var key: String {
        switch self {
        case .flat: return "flat"
        case .reveal: return "reveal"
        #if DEBUG
        case .all: return "all"   // k.2 — Debug only (the tests' compare path)
        #endif
        }
    }
    /// The on-screen labels (design §2c / §3).
    var label: String {
        switch self {
        case .flat: return "Flat"
        case .reveal: return "Reveal"
        #if DEBUG
        case .all: return "All Good Flow"   // k.2 — Debug only; never in a picker (`pickable`)
        #endif
        }
    }
    init?(key: String) {
        guard let o = Self.parse(key, from: GoodFlowMapOrbs.allCases) else { return nil }
        self = o
    }
    /// k.2 — a stored / launch key among `cases` (`allCases`: in a non-Debug build that is `pickable`, so "all" → nil → Flat).
    static func parse(_ key: String, from cases: [GoodFlowMapOrbs]) -> GoodFlowMapOrbs? { cases.first { $0.key == key } }
}

/// The `goodflow.map.*` values (UserDefaults, so they are also launch arguments: `-goodflow.map.orbs reveal`). Testing builds
/// only. 3.2 reads "Orbs" and "Sharpness"; the reveal's dials (3.3) and the tuner (3.4) read the rest. Every default is
/// linked to the Map's own values (design §3), never a spike value.
@MainActor @Observable
final class GoodFlowMapSettings {
    static let shared = GoodFlowMapSettings()
    enum K {
        static let orbs = "goodflow.map.orbs", size = "goodflow.map.size", sizeLinked = "goodflow.map.sizeLinked"
        static let ring = "goodflow.map.ring", ringLinked = "goodflow.map.ringLinked", soft = "goodflow.map.soft"
        static let sharp = "goodflow.map.sharp", regionRing = "goodflow.map.regionRing"
    }
    /// k.1 — T's values (`GoodFlowMapDefaults`; linked: they scale with the title start and the Map's ring).
    enum D {
        static let size = GoodFlowMapDefaults.sizePt, ring = GoodFlowMapDefaults.ringPt
        static let soft = GoodFlowMapDefaults.soft, sharp = GoodFlowMapDefaults.sharp
        static let regionRing = GoodFlowMapDefaults.regionRing
        static let sizeLinked = GoodFlowMapDefaults.sizeLinked, ringLinked = GoodFlowMapDefaults.ringLinked
    }
    @ObservationIgnored private let d: UserDefaults

    var orbs: GoodFlowMapOrbs {
        didSet {
            d.set(orbs.key, forKey: K.orbs)
            if orbs != .flat { MapOrbStills.warmPipelines() }   // off-main, before the Map asks for a still
        }
    }
    var size: Double { didSet { d.set(size, forKey: K.size) } }
    var sizeLinked: Bool { didSet { d.set(sizeLinked, forKey: K.sizeLinked) } }
    var ring: Double { didSet { d.set(ring, forKey: K.ring) } }
    var ringLinked: Bool { didSet { d.set(ringLinked, forKey: K.ringLinked) } }
    var soft: Double { didSet { d.set(soft, forKey: K.soft) } }
    var sharp: Double { didSet { d.set(sharp, forKey: K.sharp) } }
    var regionRing: Bool { didSet { d.set(regionRing, forKey: K.regionRing) } }
    /// 3.4 — the Map's floating tuner panel is open (not stored: it opens from the "Good Flow" capsule).
    var tunerOpen = false

    private convenience init() { self.init(defaults: .standard) }
    /// k.1 — from a store (`.standard` for the app; the self-test's rows D1 / D4 read a fresh, empty suite).
    init(defaults d: UserDefaults) {
        self.d = d
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) != nil ? d.double(forKey: k) : def }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) != nil ? d.bool(forKey: k) : def }
        orbs = GoodFlowMapOrbs(key: d.string(forKey: K.orbs) ?? "") ?? .flat
        size = dbl(K.size, D.size); sizeLinked = bool(K.sizeLinked, D.sizeLinked)
        ring = dbl(K.ring, D.ring); ringLinked = bool(K.ringLinked, D.ringLinked)
        soft = dbl(K.soft, D.soft); sharp = min(1.5, max(0.25, dbl(K.sharp, D.sharp)))
        regionRing = bool(K.regionRing, D.regionRing)
    }
    /// k.1 — the dials these values resolve to (`MapReveal.resolve` against the Map's title start and ring).
    var dials: MapReveal.Dials {
        let r = MapReveal.resolve(size: size, sizeLinked: sizeLinked, ring: ring, ringLinked: ringLinked,
                                  titleStart: Double(MapLensTuning.labelLOD), mapRing: Double(MapAnnulusTuning.radius))
        return MapReveal.Dials(startsAt: r.S, ring: r.R, soft: soft)
    }
}
#endif

/// 2d · stage 3 · 3.3 — the reveal (design §2d): ONE pure function of what the model already holds, the orb's drawn size
/// after growing (`MapOrbFrame.onScreenDiameter`) and its HOME distance from the camera in screen pt (the distance the
/// growing's annulus reads: no feedback with the push-apart), against the dials. The new Map computes it once a frame
/// after the grow and the push-apart into a per-orb column; the same column feeds the orb shader's blend, the titles' ink,
/// the want list (`widened`: the stills land before an orb starts to reveal), the tuner's readout and the self-tests.
enum MapReveal {
    /// S = starts at (pt, the drawn diameter where the picture begins), R = the ring (screen pt from the centre where it
    /// is gone), k = softness (both bands span a ratio of 1 + k).
    struct Dials: Equatable {
        var startsAt: Double
        var ring: Double
        var soft: Double
        /// The want list's gates: S ÷ 1.15 and R × 1.15.
        var widened: Dials { Dials(startsAt: startsAt / MapReveal.wantMargin, ring: ring * MapReveal.wantMargin, soft: soft) }
    }
    static let wantMargin = 1.15
    /// `size = smoothstep(S, S·(1+k), D)`, `ring = 1 − smoothstep(R/(1+k), R, d)`, reveal = size × ring. With k = 0 both are
    /// steps (D ≥ S, d < R).
    static func amount(onScreen D: Double, homeDistScreen d: Double, _ k: Dials) -> Double {
        let s = max(k.soft, 0)
        let size = step(k.startsAt, k.startsAt * (1 + s), D)
        let ring = 1 - step(k.ring / (1 + s), k.ring, d)
        return size * ring
    }
    /// Clamped smoothstep; e1 ≤ e0 = a step at e0 (x ≥ e0 → 1).
    static func step(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        guard e1 > e0 else { return x >= e0 ? 1 : 0 }
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
    /// The dials as the Map reads them (k.1): the stored points through `resolve` against the Map's own title start
    /// (`MapLensTuning.labelLOD`) and ring (`MapAnnulusTuning.radius`, the ring that drives growing and push-apart).
    @MainActor static var dials: Dials {
        #if DEBUG || DEVSWITCHES
        return GoodFlowMapSettings.shared.dials
        #else
        typealias G = GoodFlowMapDefaults
        let r = resolve(size: G.sizePt, sizeLinked: G.sizeLinked, ring: G.ringPt, ringLinked: G.ringLinked,
                        titleStart: Double(MapLensTuning.labelLOD), mapRing: Double(MapAnnulusTuning.radius))
        return Dials(startsAt: r.S, ring: r.R, soft: G.soft)
        #endif
    }
    /// 2d · amend k · k.1 — the reveal's two points (pure). Linked: they scale with the bases they were set against
    /// (S = size × titleStart ÷ 33, R = ring × mapRing ÷ 300: "linked" means "scales with"); unlinked: the stored points.
    static func resolve(size: Double, sizeLinked: Bool, ring: Double, ringLinked: Bool, titleStart: Double, mapRing: Double)
        -> (S: Double, R: Double) {
        (sizeLinked ? size * titleStart / GoodFlowMapDefaults.titleBase : size,
         ringLinked ? ring * mapRing / GoodFlowMapDefaults.ringBase : ring)
    }
    /// The heat fallback (design §2f): Low Power or thermal ≥ serious (`MapHeatGuard.stressed`, which `critical` implies)
    /// → reveal 0 for every orb and no new fills (the pool is kept until a memory warning). nil = none.
    enum Fallback: Equatable { case lowPower, hot, critical }
    @MainActor static var fallback: Fallback? {
        let g = MapHeatGuard.shared
        if g.critical { return .critical }
        guard g.stressed else { return nil }
        return g.lowPower ? .lowPower : .hot
    }
    /// The land fade: a still that arrives cross-fades over Flat in this long (a short busy reason "still").
    static let landFade: Double = 0.2
}

extension GFUniforms {
    /// 3.2 — an orb's still: the spike's `.orb` case (Look.swift) on the app's look and housing — the padded slot (1.5 × the
    /// orb's diameter) with the theme-0 circle, no tank, mass 1, zoom fit 0.986 × 1.3 / 1.5, the page as its surface, the
    /// still time. `slotPx` = the slot's side in pixels; `org` = its top-left in the target (negative: the target is the
    /// slot's centre, cropped). No grain: the Map adds it per screen pixel. Same draw as the entry's and the card's
    /// (`GoodFlowDraw`), the same frame-fit off as a card's.
    static func orb(slotPx S: Int, org: Double, scale: Double, signals e: GoodFlowSignals, theme: GoodFlowTheme,
                    page: SIMD3<Double>, framing F: GoodFlowFraming) -> GFUniforms {
        var f = F
        f.zoom = 0.986 * 1.3 / 1.5; f.posX = 0; f.posY = 0; f.fit = 0
        var u = GFUniforms.detail(widthPx: S, heightPx: S, scale: scale, signals: e, theme: theme, page: page, framing: f,
                                  fadeFoot: false)
        u.theme = 0; u.tank = 0; u.mass = 1
        u.surf = u.back
        u.org = SIMD2(Float(org), Float(org))
        u.grainOn = 0
        return u
    }
}

/// The still pool of one new Map: three tiers of `texture2DArray` (bgra8, mipmapped), 128 / 256 / 512 px, sliced and
/// least-recently-wanted. Capped by the app's still budget (24 MB, `GoodFlowStillCache`'s) through the slice counts
/// (24 / 16 / 6 ≈ 16.1 MB with mips; amend k · k.4f: the 512 tier 4 → 6). Fills are encoded into a command buffer the caller commits right after its frame's.
/// A memory warning purges; "Orbs" → Flat frees the pool (the Map drops it).
@MainActor
final class MapOrbStills {
    static let tierPx = [128, 256, 512]
    /// 2d · amend k · k.4f — the 512 tier 4 → 6 slices: at T's Sharpness 1.5 the alias sweep found 9 of 133 revealed orb-steps
    /// showing a lower tier because the 512 tier was full (C1, its error 1.12 vs 0.99); with 6, none (+2.8 MB, under 24 MB).
    static let defaultSlices = [24, 16, 6]
    /// The Good Flow slot is 1.5 D; a slice holds its centre, `tierPx` of `slotPx` pixels (an even crop, the same for every
    /// tier: 128 of 154) = `cover` D, about the 1.25 D the Map draws.
    static func slotPx(_ t: Int) -> Int { t * 154 / 128 }
    static var cover: Double { 1.5 * Double(tierPx[0]) / Double(slotPx(tierPx[0])) }
    /// The app's still budget (24 MB); DEBUG `-GoodFlowMapBudgetMB` changes it.
    static var budgetBytes: Int {
        #if DEBUG
        if let mb = Double(UserDefaults.standard.string(forKey: "GoodFlowMapBudgetMB") ?? ""), mb > 0 { return Int(mb * 1_048_576) }
        #endif
        return 24 << 20
    }

    // DEBUG rows (8): how many pools were made and how many times the Map asked Good Flow's pipelines to warm.
    static private(set) var created = 0
    static private(set) var warmAsks = 0
    /// Bytes held by every live pool (row (8): 0 under Today).
    static private(set) var liveBytes = 0

    /// Good Flow's pipelines, built off the main thread (the Map never compiles one on a frame).
    static func warmPipelines() {
        warmAsks += 1
        GoodFlowRenderer.warmUp()
    }
    /// The pipelines the variant draws with are built (else a fill would compile one on the main thread: wait).
    nonisolated static func pipelinesWarm(_ v: GoodFlowVariant) -> Bool {
        let R = GoodFlowRenderer.shared
        return v.passScale == nil ? R.hasPipe("gf_fragment") : (R.hasPipe("gf_body") && R.hasPipe("gf_fringe"))
    }

    struct Slice {
        var id: String?
        var landed = false
        var inFlight = false
        var lastWanted = 0
        /// The still's mean colour under the title (3.3: the centre 2 × 2 texels of its 4 × 4 mip = the middle ±0.31 D, where
        /// the title box sits; sRGB-encoded 0…1) and the entry's patina (the screen grain's weight).
        var ink = SIMD3<Float>(repeating: 0.5)
        var patina: Float = 0
        /// 3.3 — the titles' ink over this still: `TitleInkRule` (the Flat pair) on those four texels.
        var titleInk = SIMD3<Float>(repeating: 1)
        /// 3.3 — the frame time this slice was first shown (the land fade's start; nil = not yet shown).
        var shownSince: Double?
    }
    let device: MTLDevice
    let sliceCounts: [Int]
    private(set) var arrays: [MTLTexture?] = [nil, nil, nil]
    private var views: [[MTLTexture?]] = [[], [], []]
    private(set) var slices: [[Slice]]
    /// id → the slices it holds, by tier.
    private var held: [String: [Int: Int]] = [:]
    private let scratch = [GoodFlowScratch(), GoodFlowScratch(), GoodFlowScratch()]
    private var memoryObserver: NSObjectProtocol?
    /// The look the stills were drawn for (appearance, variant, parts floor, ground, tint): a change drops them all.
    private var generation: Int?
    /// Stills encoded and not yet landed.
    var inFlightCount: Int {
        var n = 0
        for tier in slices { for s in tier where s.inFlight { n += 1 } }
        return n
    }
    /// 3.6 — what one still of each tier costs the GPU (ms): a running mean per tier of the GPU time its fill buffer adds
    /// after its frame's buffer ends (`ownGPUms`), from single-tier buffers. The pacing reads it per tier. Seeded until a
    /// tier is measured (a Debug -O M1 Max at 1439 pt measured p50 0.07 / 0.08 / 0.26, p95 0.16 / 0.17 / 0.29).
    static let costSeedMs = [0.3, 0.5, 1.0]
    private(set) var costMs = MapOrbStills.costSeedMs
    /// The per-tier samples of the same (the bench / self-test rows).
    private(set) var stillMs: [[Double]] = [[], [], []]
    private(set) var filled = 0
    var onLand: (() -> Void)?
    /// 3.4 — when stills landed (wall clock), for the tuner's "fills /s" (the last 64).
    private var landTimes: [CFTimeInterval] = []
    /// Stills landed per second over the last 2 s.
    func fillsPerSecond(now: CFTimeInterval = CACurrentMediaTime()) -> Double {
        Double(landTimes.filter { now - $0 <= 2 }.count) / 2
    }

    init?(device: MTLDevice) {
        guard GoodFlowRenderer.shared.device === device else {
            NSLog("[MapOrbStills] Good Flow's device is not the Map's: plain orbs")
            return nil
        }
        self.device = device
        let k = min(1.0, Double(Self.budgetBytes) / Double(24 << 20))
        var base = Self.defaultSlices
        #if DEBUG
        // 2d · amend k · k.4 — `-MapStillSlices 24,16,6`: the alias sweep's slice-count variants (never in a proof)
        let ds = (UserDefaults.standard.string(forKey: "MapStillSlices") ?? "").split(separator: ",").compactMap { Int($0) }
        if ds.count == 3 { base = ds }
        #endif
        sliceCounts = base.map { max(1, Int((Double($0) * k).rounded(.down))) }
        slices = sliceCounts.map { [Slice](repeating: Slice(), count: $0) }
        Self.created += 1
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.purge() }
        }
    }
    deinit {
        if let o = memoryObserver { NotificationCenter.default.removeObserver(o) }
    }

    /// Bytes the pool holds: its arrays' texels, every mip level (from their sizes: the Simulator reports
    /// `allocatedSize` 0 for private textures).
    var bytes: Int { arrays.reduce(0) { $0 + ($1.map(Self.texelBytes) ?? 0) } }
    static func texelBytes(_ a: MTLTexture) -> Int {
        var n = 0
        for l in 0..<a.mipmapLevelCount { n += max(1, a.width >> l) * max(1, a.height >> l) * 4 }
        return n * a.arrayLength
    }

    /// Free every still (a memory warning; the Map drops the pool on Flat).
    func purge() {
        Self.liveBytes -= bytes
        arrays = [nil, nil, nil]; views = [[], [], []]
        slices = sliceCounts.map { [Slice](repeating: Slice(), count: $0) }
        held = [:]
        tierFades = [:]; lastShown = [:]
        for s in scratch { s.release() }
    }
    /// A new look: every still is stale (dropped; the orbs show Flat until they refill).
    func setGeneration(_ g: Int) {
        guard g != generation else { return }
        if generation != nil { for id in Array(held.keys) { drop(id: id) } }
        generation = g
    }
    /// An entry changed (its picture is stale): drop its stills (one in flight lands, then is dropped by the next check).
    func drop(id: String) {
        guard let h = held[id] else { return }
        for (t, k) in h {
            if slices[t][k].inFlight { slices[t][k].id = nil }   // lands into nothing (`land` checks the id); free again
            else { slices[t][k] = Slice() }
        }
        held[id] = nil
        tierFades[id] = nil; lastShown[id] = nil
    }
    var heldIDs: [String] { Array(held.keys) }

    /// The smallest tier with at least `px` pixels across its slice (the top tier past 512).
    static func tier(forPx px: Double) -> Int {
        for (t, p) in tierPx.enumerated() where Double(p) >= px { return t }
        return tierPx.count - 1
    }

    /// One frame's use of `id` at `tier`: stamps what it shows (least-recently-wanted). Returns the slice to draw (the
    /// wanted tier if landed; else the best landed below it; else one above) and whether the wanted tier needs a fill.
    func use(id: String, tier: Int, seq: Int) -> (shown: (tier: Int, slice: Int)?, needsFill: Bool) {
        guard let h = held[id] else { return (nil, true) }
        var shown: (tier: Int, slice: Int)?
        if let k = h[tier], slices[tier][k].landed { shown = (tier, k) }
        else {
            for t in stride(from: tier - 1, through: 0, by: -1) { if let k = h[t], slices[t][k].landed { shown = (t, k); break } }
            if shown == nil { for t in (tier + 1)..<3 { if let k = h[t], slices[t][k].landed { shown = (t, k); break } } }
        }
        if let s = shown { slices[s.tier][s.slice].lastWanted = seq }
        let pending = h[tier].map { slices[tier][$0].inFlight } ?? false
        if pending, let k = h[tier] { slices[tier][k].lastWanted = seq }
        let needsFill = !pending && !(shown.map { $0.tier >= tier } ?? false)
        return (shown, needsFill)
    }
    func slice(_ t: Int, _ k: Int) -> Slice { slices[t][k] }
    /// 3.3 — `id` has a fill in flight at tier `t`.
    func isInFlight(id: String, tier t: Int) -> Bool { held[id]?[t].map { slices[t][$0].inFlight } ?? false }
    #if DEBUG
    /// 3.3 — every landed still counts as shown long ago (its land fade done): the proof harness's stills.
    func debugSettleFades() {
        for t in 0..<3 { for k in slices[t].indices where slices[t][k].landed { slices[t][k].shownSince = -.infinity } }
        tierFades = [:]; lastShown = [:]   // k.4g — and no tier cross-fade (the next step shows the wanted still in full)
    }
    #endif

    // MARK: 2d · amend k · k.4g — the tier cross-fade (C3)

    /// A still that replaces the one an orb showed on the last frame (a sharper tier landing, a lower one on the way out, a
    /// full tier's fallback) cross-fades from it over this long (s): both are sampled, the old one's weight 1 → 0. The alias
    /// sweep found the swap on one frame moved the picture 0.65–1.3 levels (mean over the disc) against ~0.2 between
    /// neighbouring steps (C3, both sharpnesses); the tiers' own difference stays, spread over 0.12 s.
    static let tierFadeTime: Double = 0.12
    #if DEBUG
    /// `-MapStillTierFade 0`: the swap on one frame, as before k.4g (the sweep's control).
    static var debugTierFadeOff = UserDefaults.standard.string(forKey: "MapStillTierFade") == "0"
    #else
    static let debugTierFadeOff = false
    #endif
    /// What each orb showed on its last stepped frame (tier, slice, the frame's seq), and the fades running.
    private var lastShown: [String: (tier: Int, slice: Int, seq: Int)] = [:]
    private var tierFades: [String: (tier: Int, slice: Int, start: Double)] = [:]
    /// Orbs whose cross-fade is running (DEBUG rows / the sweep).
    var tierFadingCount: Int { tierFades.count }
    /// `id` shows `shown` this frame (seq): the still it showed until a change one frame ago and that one's weight now
    /// (1 → 0 over `tierFadeTime`); nil = none (no change, the orb was not shown last frame, or the old slice is gone). The
    /// old slice is stamped wanted while it fades (least-recently-wanted keeps it).
    func tierFade(id: String, shown: (tier: Int, slice: Int), now: Double, seq: Int) -> (tier: Int, slice: Int, weight: Float)? {
        let prev = lastShown[id]
        lastShown[id] = (shown.tier, shown.slice, seq)
        if let p = prev, p.seq &+ 1 == seq, p.tier != shown.tier || p.slice != shown.slice, !Self.debugTierFadeOff {
            tierFades[id] = (p.tier, p.slice, now)
        }
        guard let f = tierFades[id] else { return nil }
        let w = 1 - (now - f.start) / Self.tierFadeTime
        guard w > 0, f.tier != shown.tier || f.slice != shown.slice, slices[f.tier].indices.contains(f.slice),
              slices[f.tier][f.slice].id == id, slices[f.tier][f.slice].landed else {
            tierFades[id] = nil
            return nil
        }
        slices[f.tier][f.slice].lastWanted = seq
        return (f.tier, f.slice, Float(min(w, 1)))
    }
    /// k.4h (review S1) — once per stepped frame, after every orb's `tierFade`: drop the fades that have run their length or
    /// whose orb showed no still this frame (off the view, its still gone, the heat fallback). A running fade keeps the Map
    /// awake (`restReason` "still"), so nothing may linger.
    func pruneTierFades(now: Double, seq: Int) {
        guard !tierFades.isEmpty else { return }
        for (id, f) in tierFades where now - f.start >= Self.tierFadeTime || lastShown[id]?.seq != seq { tierFades[id] = nil }
    }

    /// 3.3 — the land fade of `id`'s still shown at `shown` (0 → 1 over `MapReveal.landFade` from the first frame any still
    /// of this orb showed): a sharper tier replacing a lower one does not fade again. Stamps the shown slice.
    func landedFade(id: String, shown: (tier: Int, slice: Int), now: Double) -> Double {
        var since: Double?
        if let h = held[id] {
            for (t, k) in h where slices[t][k].landed { if let s = slices[t][k].shownSince { since = min(since ?? s, s) } }
        }
        if slices[shown.tier][shown.slice].shownSince == nil { slices[shown.tier][shown.slice].shownSince = since ?? now }
        let s0 = since ?? now
        return min(max((now - s0) / MapReveal.landFade, 0), 1)
    }

    /// How many fills tier `t` can take this frame (free slices + ones not wanted this frame, not in flight).
    func room(tier t: Int, seq: Int) -> Int {
        slices[t].reduce(0) { $0 + (($1.id == nil || ($1.lastWanted < seq && !$1.inFlight)) ? 1 : 0) }
    }

    private func ensureArray(_ t: Int) -> MTLTexture? {
        if let a = arrays[t] { return a }
        let px = Self.tierPx[t]
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray; d.pixelFormat = .bgra8Unorm
        d.width = px; d.height = px; d.arrayLength = sliceCounts[t]
        d.mipmapLevelCount = Int(log2(Double(px))) + 1
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        guard let a = device.makeTexture(descriptor: d) else { return nil }
        a.label = "MapOrbStills.\(px)"
        arrays[t] = a
        views[t] = [MTLTexture?](repeating: nil, count: sliceCounts[t])
        Self.liveBytes += Self.texelBytes(a)
        return a
    }
    private func view(_ t: Int, _ k: Int) -> MTLTexture? {
        guard let a = ensureArray(t) else { return nil }
        if let v = views[t][k] { return v }
        let v = a.makeTextureView(pixelFormat: .bgra8Unorm, textureType: .type2D, levels: 0..<a.mipmapLevelCount, slices: k..<(k + 1))
        views[t][k] = v
        return v
    }
    /// A slice of tier `t` for `id`: free, else the least recently wanted one not wanted this frame and not in flight.
    private func allocate(_ t: Int, id: String, seq: Int) -> Int? {
        var best: Int?
        for k in slices[t].indices {
            let s = slices[t][k]
            if s.id == nil { best = k; break }
            guard s.lastWanted < seq, !s.inFlight else { continue }
            if best == nil || s.lastWanted < slices[t][best!].lastWanted { best = k }
        }
        guard let k = best else { return nil }
        if let old = slices[t][k].id {
            held[old]?[t] = nil
            if held[old]?.isEmpty == true { held[old] = nil }
        }
        if let prev = held[id]?[t], prev != k { slices[t][prev] = Slice() }   // an older one of this tier (stale) goes
        slices[t][k] = Slice(id: id, landed: false, inFlight: true, lastWanted: seq)
        held[id, default: [:]][t] = k
        return k
    }

    struct Job { let id: String; let tier: Int; let u: GFUniforms; let patina: Float }
    /// The fills encoded into one command buffer, and the buffer their 4 × 4 mips are copied into (64 bytes each).
    struct Batch {
        var jobs: [(id: String, tier: Int, slice: Int, patina: Float)] = []
        var ink: MTLBuffer?
    }

    /// Bytes of one still's ink read-back (its 4 × 4 mip, BGRA).
    static let inkBytes = 64
    /// 3.6 — the GPU time a fill buffer costs: its end − the later of its start and its frame's end. The GPU starts a fill
    /// buffer while the frame's is still running (its first pass draws into Good Flow's scratch, which the frame does not
    /// read) and its slice pass waits for the frame (the frame samples the array), so `gpuEnd − gpuStart` spans most of
    /// the frame: ~1.6 ms at every tier on a 1.8 ms frame, against ~0.07–0.26 ms of its own (`-NewMapBenchCases E P`,
    /// 3.6). `frame` = the frame buffer committed just before (nil, or not yet complete: the plain span).
    nonisolated static func ownGPUms(_ cb: MTLCommandBuffer, after frame: MTLCommandBuffer?) -> Double {
        var start = cb.gpuStartTime
        if let f = frame, f.gpuEndTime > start { start = f.gpuEndTime }   // 0 until the frame completes
        return max(0, cb.gpuEndTime - start) * 1000
    }

    /// Encode `jobs` into `cb`: each still drawn by Good Flow into its slice, its mips, its 4 × 4 mip copied for the ink.
    /// The caller commits `cb` (right after its frame's, `after`). A completion lands them on the main thread.
    func encode(_ jobs: [Job], into cb: MTLCommandBuffer, variant: GoodFlowVariant, seq: Int, after frame: MTLCommandBuffer? = nil) -> Batch {
        var batch = Batch()
        var targets: [MTLTexture] = []
        for j in jobs {
            guard let k = allocate(j.tier, id: j.id, seq: seq), let v = view(j.tier, k) else { continue }
            GoodFlowDraw.encode(cb, target: v, j.u, variant, scratch: scratch[j.tier])
            batch.jobs.append((j.id, j.tier, k, j.patina))
            targets.append(v)
        }
        guard !batch.jobs.isEmpty else { return batch }
        batch.ink = device.makeBuffer(length: Self.inkBytes * batch.jobs.count, options: .storageModeShared)
        if let ink = batch.ink, let bl = cb.makeBlitCommandEncoder() {
            bl.label = "MapOrbStills.mips"
            for (n, v) in targets.enumerated() {
                bl.generateMipmaps(for: v)
                // 3.3 — the 4 × 4 mip (64 bytes): its centre 2 × 2 is the still's mean under the title (the 1 × 1 mip
                // would average in the page around the disc, about half the slice)
                bl.copy(from: v, sourceSlice: 0, sourceLevel: v.mipmapLevelCount - 3, sourceOrigin: MTLOrigin(),
                        sourceSize: MTLSize(width: 4, height: 4, depth: 1), to: ink, destinationOffset: Self.inkBytes * n,
                        destinationBytesPerRow: 16, destinationBytesPerImage: 64)
            }
            bl.endEncoding()
        }
        let b = batch
        cb.addCompletedHandler { [weak self] cb in
            let ms = MapOrbStills.ownGPUms(cb, after: frame)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.land(b, gpuMs: ms) } }
        }
        return batch
    }
    /// A fill's command buffer completed: its stills show. Idempotent (DEBUG lands a waited-on batch at once; its
    /// completion then finds nothing in flight). `gpuMs` = the buffer's own GPU time (`ownGPUms`).
    func land(_ b: Batch, gpuMs: Double) {
        var n = 0
        let p = b.ink.map { $0.contents().bindMemory(to: UInt8.self, capacity: Self.inkBytes * b.jobs.count) }
        for (i, j) in b.jobs.enumerated() {
            guard slices[j.tier].indices.contains(j.slice), slices[j.tier][j.slice].inFlight else { continue }
            if slices[j.tier][j.slice].id == nil { slices[j.tier][j.slice].inFlight = false; continue }   // dropped meanwhile
            guard slices[j.tier][j.slice].id == j.id else { continue }
            slices[j.tier][j.slice].inFlight = false
            slices[j.tier][j.slice].landed = true
            if let p {   // BGRA; the centre 2 × 2 of the 4 × 4 mip (rows 1–2, columns 1–2)
                var under: [SIMD3<Float>] = []
                for (x, y) in [(1, 1), (2, 1), (1, 2), (2, 2)] {
                    let o = Self.inkBytes * i + y * 16 + x * 4
                    under.append(SIMD3(Float(p[o + 2]), Float(p[o + 1]), Float(p[o])) / 255)
                }
                slices[j.tier][j.slice].ink = under.reduce(.zero, +) / 4
                slices[j.tier][j.slice].titleInk = TitleInkRule.pick(samples: under, inks: TitleInkRule.legibleInks).ink
            }
            slices[j.tier][j.slice].patina = j.patina
            n += 1
        }
        guard n > 0 else { return }
        filled += n
        let t = CACurrentMediaTime()
        landTimes.append(contentsOf: repeatElement(t, count: n))
        if landTimes.count > 64 { landTimes.removeFirst(landTimes.count - 64) }
        let per = gpuMs / Double(b.jobs.count)
        if let t = b.jobs.first?.tier, b.jobs.allSatisfy({ $0.tier == t }) {   // 3.6 — per tier, single-tier buffers only
            costMs[t] = costMs[t] * 0.8 + per * 0.2
            stillMs[t].append(per); if stillMs[t].count > 512 { stillMs[t].removeFirst(256) }
        }
        onLand?()
    }
}

#if DEBUG || DEVSWITCHES
/// Settings › About › Version ×5 › "Map (testing)" › "Orbs": Flat | Reveal — New Map only (k.2: `pickable`).
struct GoodFlowMapOrbsControl: View {
    @State private var settings = GoodFlowMapSettings.shared
    let newMap: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Orbs").font(.system(size: 12)).foregroundStyle(AppearancePalette.ink)
            Picker("Orbs", selection: Binding(get: { settings.orbs }, set: { settings.orbs = $0 })) {
                ForEach(GoodFlowMapOrbs.pickable, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!newMap)
            .accessibilityLabel("Orbs")
            .accessibilityIdentifier("mapOrbsPicker")
            if !newMap {
                Text("New Map only").font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .accessibilityIdentifier("mapOrbsNewOnly")
            }
        }
    }
}
#endif
