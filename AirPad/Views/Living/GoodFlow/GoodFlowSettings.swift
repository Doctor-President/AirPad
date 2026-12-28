// Good Flow 1 · the testing switch and the live tuner's values (outcome 3).
// Good Flow enters as a look behind the testing switches: nothing a user gets by default changes (decisions 11-28).
// In builds with DEBUG or DEVSWITCHES (Xcode runs, TestFlight) the Hero theme can be set to Good Flow (Settings › About ›
// Version ×5 › "Hero theme", or the floating tuner); an App Store archive compiles `heroTheme` to Today and reads no switch.
// Every value is a UserDefaults key, so the same names work as launch arguments (`-hero.theme goodFlow`).
// Copy values prints the spike's names (touch-spike-2-answers.md) so T's round-2 pastes map one to one.
import Foundation
import SwiftUI
import Observation

@MainActor @Observable
final class GoodFlowSettings {
    static let shared = GoodFlowSettings()

    static var available: Bool {
        #if DEBUG || DEVSWITCHES || PHONEBENCH   // PHONEBENCH: the phone bench app (own bundle id, no iCloud; Hero theme fix · 3)
        true
        #else
        false
        #endif
    }
    nonisolated static let isMac = ProcessInfo.processInfo.isMacCatalystApp

    // Keys (UserDefaults; also launch arguments).
    enum K {
        /// The one Hero theme value (Hero theme fix, 2026-12-15). `goodflow.look` (the retired entry-only switch) is read
        /// once, when no Hero theme is stored, so old copies and `-goodflow.look YES` launches keep their choice.
        static let heroTheme = "hero.theme"
        static let look = "goodflow.look", tuner = "goodflow.tuner", zoom = "goodflow.zoom", posX = "goodflow.posX"
        static let posY = "goodflow.posY", fit = "goodflow.fit", tintDark = "goodflow.tintDark", tintLight = "goodflow.tintLight"
        static let glass = "goodflow.glass", bend = "goodflow.edgeBend", live = "goodflow.live", liveScale2 = "goodflow.liveScale2x"
        static let variant = "goodflow.variant", band = "goodflow.scrolledBand", partsFloor = "goodflow.partsFloor"
        static let fitMargin = "goodflow.fitMargin", fitPitch = "goodflow.fitPitch"
        /// Tuners put away (T 12-28) — the floating "Good Flow" capsules (the entry's and the new Map's) show only with
        /// this on (About › Version ×5 › "Good Flow tuner (testing)"; launch: `-goodflow.tuner.shown YES`).
        static let tunerShown = "goodflow.tuner.shown"
    }
    /// The starting values (Good Flow 1 report: where each comes from).
    enum D {
        static var zoom: Double { GoodFlowSettings.isMac ? 1.5 : 1.0 }   // frame-fit.md: Mac 1.5× with frame-fit on; iPhone the bench
        static let fit = 1.0                                             // frame-fit.md: on (a no-op on the phone at scale 1)
        static let tintDark = 0.0                                        // outcome 5: T rejected the brown; start at none
        static let tintLight = 1.0                                       // the light paper as approved (no cast to remove)
        static var live: Bool { GoodFlowSettings.isMac }                 // Mac BD50 passed; the iPhone starts as a still (outcome 7)
        static let liveScale2 = true                                     // the iPhone's live layer at 2× (spike round 2's arm)
        static let partsFloor = 1.5                                      // entry-to-look.md
    }

    @ObservationIgnored private let d = UserDefaults.standard

    /// The Hero theme as stored (`hero.theme`: today | goodFlow). Read it through `heroTheme` (or `HeroResolver`), which
    /// is Today in App Store builds whatever is stored.
    var heroThemeStored: HeroTheme {
        didSet {
            guard heroThemeStored != oldValue else { return }
            d.set(heroThemeStored.rawValue, forKey: K.heroTheme)
            d.removeObject(forKey: K.look)                           // the retired switch's value never decides again
            if heroThemeStored == .goodFlow { GoodFlowRenderer.warmUp() } else { GoodFlowStillCache.shared.purge() }
        }
    }
    /// The Hero theme in force: the stored choice in testing builds, Today in App Store builds (Good Flow compiles out).
    var heroTheme: HeroTheme { Self.available ? heroThemeStored : .today }
    var tunerOpen: Bool { didSet { d.set(tunerOpen, forKey: K.tuner) } }
    /// Tuners put away — the floating capsules show (default off). The values they hold apply either way.
    var tunerShown: Bool { didSet { d.set(tunerShown, forKey: K.tunerShown) } }
    var zoom: Double { didSet { d.set(zoom, forKey: K.zoom) } }
    var posX: Double { didSet { d.set(posX, forKey: K.posX) } }
    var posY: Double { didSet { d.set(posY, forKey: K.posY) } }
    var fit: Double { didSet { d.set(fit, forKey: K.fit) } }
    var tintDark: Double { didSet { d.set(tintDark, forKey: K.tintDark) } }
    var tintLight: Double { didSet { d.set(tintLight, forKey: K.tintLight) } }
    var glass: Bool { didSet { d.set(glass, forKey: K.glass) } }
    var edgeBend: Bool { didSet { d.set(edgeBend, forKey: K.bend) } }
    var live: Bool { didSet { d.set(live, forKey: K.live) } }
    var liveScale2x: Bool { didSet { d.set(liveScale2x, forKey: K.liveScale2) } }
    var variant: GoodFlowVariant { didSet { d.set(variant.rawValue, forKey: K.variant) } }
    /// The scrolled band: on (fades in as the image scrolls away, as T approved) · off (today's band).
    var scrolledBand: Bool { didSet { d.set(scrolledBand, forKey: K.band) } }
    var partsFloor: Double { didSet { d.set(partsFloor, forKey: K.partsFloor) } }
    var fitMargin: Double { didSet { d.set(fitMargin, forKey: K.fitMargin) } }
    var fitPitch: Double { didSet { d.set(fitPitch, forKey: K.fitPitch) } }

    private init() {
        let d = UserDefaults.standard
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) != nil ? d.double(forKey: k) : def }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) != nil ? d.bool(forKey: k) : def }
        heroThemeStored = HeroTheme(rawValue: d.string(forKey: K.heroTheme) ?? "")
            ?? (bool(K.look, false) ? .goodFlow : .today)
        tunerOpen = bool(K.tuner, false)
        tunerShown = bool(K.tunerShown, false)
        zoom = dbl(K.zoom, D.zoom)
        posX = dbl(K.posX, 0); posY = dbl(K.posY, 0)
        fit = dbl(K.fit, D.fit)
        tintDark = dbl(K.tintDark, D.tintDark); tintLight = dbl(K.tintLight, D.tintLight)
        glass = bool(K.glass, true); edgeBend = bool(K.bend, true)
        live = bool(K.live, D.live); liveScale2x = bool(K.liveScale2, D.liveScale2)
        variant = GoodFlowVariant(rawValue: d.string(forKey: K.variant) ?? "") ?? .BD50
        scrolledBand = bool(K.band, true)
        partsFloor = dbl(K.partsFloor, D.partsFloor)
        fitMargin = dbl(K.fitMargin, 0.65); fitPitch = dbl(K.fitPitch, 1.5)
    }

    func resetDials() {
        zoom = D.zoom; posX = 0; posY = 0; fit = D.fit; tintDark = D.tintDark; tintLight = D.tintLight
        glass = true; edgeBend = true; live = D.live; liveScale2x = D.liveScale2; variant = .BD50; scrolledBand = true
        partsFloor = D.partsFloor; fitMargin = 0.65; fitPitch = 1.5
    }

    func framing(_ theme: GoodFlowTheme) -> GoodFlowFraming {
        GoodFlowFraming(zoom: zoom, posX: posX, posY: posY, fit: fit, tint: theme == .dark ? tintDark : tintLight,
                        glass: glass, edgeBend: edgeBend, fitMargin: fitMargin, fitPitch: fitPitch)
    }

    /// The tuner's Copy values: the spike's names first (T's round-2 pastes), then the new dials.
    func copyText(bandPt: CGSize, scale: Double, theme: GoodFlowTheme, signals: GoodFlowSignals?, regionSlot: Int?) -> String {
        let now = Date()
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let device = Self.isMac ? "Mac (Catalyst)" : "iPhone"
        let widthZoom = max(bandPt.width, bandPt.height) / max(min(bandPt.width, bandPt.height), 1)
        let pos = log(max(zoom, 1e-6)) / max(log(widthZoom), 1e-6)
        var lines = [
            "Good Flow 1 · Copy values (\(f.string(from: now)))",
            "device \(device) · display scale \(String(format: "%.1f", scale))",
            "case Detail · theme \(theme.rawValue) · variant \(variant.rawValue)",
            String(format: "detail band %.0f × %.0f pt", bandPt.width, bandPt.height),
            String(format: "detail zoom %.2f× (Bench 1.00×, Width %.2f× for this band; scale %.2f on Bench 0 → Width 1)", zoom, widthZoom, pos),
            String(format: "position %.2f, %.2f (fraction of the band from its centre; + = right, up)", posX, posY),
            String(format: "frame-fit %.2f (0 = as the bench) · fitMargin %.2f · fitPitch %.2f", fit, fitMargin, fitPitch),
            String(format: "tint dark %.2f · tint light %.2f (0 = AirPad's page, 1 = the bench's paper)", tintDark, tintLight),
            "ScrolledBand \(scrolledBand ? "on" : "off")",
            "live \(live ? "on" : "off") @30 · LiveScale \(Self.isMac ? "display" : (liveScale2x ? "2×" : "display"))",
            "Pools cpu · glass \(glass ? "on (Clear 0.6)" : "off") · edge bend \(edgeBend ? "on (0.5)" : "off")",
            String(format: "parts floor %.2f", partsFloor),
        ]
        if let s = signals {
            lines.append(String(format: "entry signals: hue %.1f · mass %.2f · parts %.2f · conn %.2f · tempo %.2f · amp %.2f · patina %.2f · seed %.3f · region slot %@",
                                s.hue, s.mass, s.parts, s.conn, s.tempo, s.amp, s.patina, s.seed, regionSlot.map(String.init) ?? "none"))
        }
        if let blocked = GoodFlowSurfaceView.liveBlockedBy { lines.append("live blocked by: \(blocked)") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - the Hero theme (Hero theme fix, 2026-12-15)

/// How an entry's picture is drawn, the same on every surface (T's vocabulary, 12-14): a **Hero theme**. The Map's ground
/// is a Map theme (`GoodFlowMapOrbs`), never this.
enum HeroTheme: String, CaseIterable, Sendable {
    case today, goodFlow
    /// The on-screen name (the testing Settings picker).
    var label: String { self == .today ? "Today" : "Good Flow" }
}

/// What fills an entry's picture on any surface (entry view, cards, the Map card, List, Recents, Quick Capture).
enum HeroFill: Equatable, Sendable {
    /// The entry's photo (a photo always wins).
    case photo
    /// Good Flow's picture (testing builds with the Hero theme on Good Flow).
    case goodFlow
    /// Today's gradient.
    case today
}

/// The ONE decision every surface asks: photo › Hero theme. A surface that draws an entry's picture switches on
/// `fill(for:)`; nothing else reads the Hero theme's storage, so no surface can follow a different switch.
@MainActor
enum HeroResolver {
    /// The Hero theme in force (observed: a SwiftUI body that asks redraws when it changes).
    static var theme: HeroTheme { GoodFlowSettings.shared.heroTheme }
    static var goodFlow: Bool { theme == .goodFlow }
    static func fill(hasPhoto: Bool) -> HeroFill { hasPhoto ? .photo : (goodFlow ? .goodFlow : .today) }
    static func fill(for node: Node) -> HeroFill { fill(hasPhoto: node.coverImageRelativePath != nil) }
}
