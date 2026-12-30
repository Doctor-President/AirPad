// NodeCardView.swift
// Editorial 5:7 card face — full-bleed NodeGradientLayer + optional hero,
// dateline · serif title · deck · inline small-caps tags.
// Preserves the struct's interface and selection chrome.

import SwiftUI
import UIKit

// Non-optional Color hex initializer for palette colors
extension Color {
    init(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&int) else {
            self = .clear
            return
        }
        let r = Double((int >> 16) & 0xFF) / 255
        let g = Double((int >> 8) & 0xFF) / 255
        let b = Double(int & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

struct NodeCardView: View {
    /// Card-surface values are LIGHT-ONLY; every resolver is keyed on appearance.
    @Environment(\.colorScheme) private var colorScheme

    /// Brief BF — the app-wide content face. Card view was `.system(design: .serif)`
    /// (New York) at every text site; now every one of those sites resolves through the
    /// registry via `cardFont(_:weight:)`, so the whole card follows the chosen Font and
    /// switches live. Fixed sizes (× `fs`) and all trailing modifiers are preserved.
    @Environment(\.appBodyFont) private var appFont

    /// Choke point for every card text site (Brief BF). `.italic()` / `.tracking()` stay
    /// as Text modifiers at the call site — only the face + size + weight resolve here.
    private func cardFont(_ size: CGFloat, weight: UIFont.Weight = .regular) -> Font {
        appFont.font(size: size, weight: weight)
    }

    // R2 — the card observes the store itself so in-place mutations to
    // its node trigger a re-render without waiting for the list to
    // recycle. Mirrors NodeDetailView's pattern: keep the ID, look up
    // the live Node in `body`, fall back to the snapshot only if the
    // node has been deleted.
    let nodeID: String
    let fallbackNode: Node
    /// Grid context disables this — many tiny cards bouncing on viewport
    /// entry reads as noise. Default keeps carousel behavior unchanged.
    var animateEntry: Bool = true
    /// Which full-card surface this face renders in — selects the per-
    /// presentation tuning values (hero-zone / font / text-opacity) via
    /// `CardTuning`. Defaults to `.carousel` to preserve the memberwise-
    /// init call shape at existing sites.
    var presentation: CardPresentation = .carousel
    /// Multiplies the card's drop-shadow alpha. The presenting decks (carousel,
    /// vertical scroll) drive this to fade the shadow in on return from detail
    /// instead of letting it pop when the zoom transition tears down: snapped to
    /// 0 while in detail, animated to 1 on return. A PLAIN value — the card body
    /// never observes detailViewDepth itself (see the @Observable perf lesson).
    /// Default 1 keeps every other call site (grid, previews) byte-identical.
    var shadowOpacity: Double = 1

    // CardTuning dials. DEBUG: live @AppStorage — the DEBUG-only CardTuningPanel
    // (CoverFlow / VerticalScroll) dials them. RELEASE: plain constants set to
    // CardTuningDefaults with ZERO UserDefaults access (mirrors 725a646), so a
    // device carrying stale Debug-dialed keys no longer drifts on reinstall, and
    // a fresh install is unchanged (it always fell through to these defaults).
    #if DEBUG
    @AppStorage private var heroFraction: Double
    @AppStorage private var fontScale: Double
    @AppStorage private var textOpacity: Double
    #else
    private let heroFraction: Double
    private let fontScale: Double
    private let textOpacity: Double
    #endif

    private var hero: CGFloat { CGFloat(heroFraction) }
    private var fs: CGFloat { CGFloat(fontScale) }

    init(nodeID: String,
         fallbackNode: Node,
         animateEntry: Bool = true,
         presentation: CardPresentation = .carousel,
         shadowOpacity: Double = 1) {
        self.nodeID = nodeID
        self.fallbackNode = fallbackNode
        self.animateEntry = animateEntry
        self.presentation = presentation
        self.shadowOpacity = shadowOpacity
        #if DEBUG
        _heroFraction = AppStorage(wrappedValue: CardTuningDefaults.value(presentation, .heroZone),
                                   CardTuningKey.key(presentation, .heroZone))
        _fontScale = AppStorage(wrappedValue: CardTuningDefaults.value(presentation, .fontScale),
                                CardTuningKey.key(presentation, .fontScale))
        _textOpacity = AppStorage(wrappedValue: CardTuningDefaults.value(presentation, .textOpacity),
                                  CardTuningKey.key(presentation, .textOpacity))
        #else
        heroFraction = CardTuningDefaults.value(presentation, .heroZone)
        fontScale    = CardTuningDefaults.value(presentation, .fontScale)
        textOpacity  = CardTuningDefaults.value(presentation, .textOpacity)
        #endif
    }

    @Environment(CorpusStore.self) private var store
    @State private var appeared = false
    /// 2d · amend k · k.5 — the Map card's Good Flow picture (set by the Map's card overlay only; nil everywhere else).
    @Environment(\.mapCardGoodFlow) private var mapCardGoodFlow
    @Environment(\.mapCardHost) private var mapCardHost
    @Environment(\.displayScale) private var displayScale
    /// k.5 — the picture this face draws in its hero zone: the Map's, for this entry, and only without a photo (a photo entry
    /// keeps its photo, as the entry view does).
    static func goodFlowHero(_ p: MapFocalPicture?, nodeID: String, hasCover: Bool) -> MapFocalPicture? {
        guard !hasCover, let p, p.id == nodeID else { return nil }
        return p
    }

    private var node: Node {
        store.nodes.first(where: { $0.id == nodeID }) ?? fallbackNode
    }

    // Ink palette — trait-dynamic so text reads in BOTH rooms. Dark reproduces
    // the shipped warm-cream VERBATIM (byte-identical to Solar Flare); light
    // sources from the shipped light ink (AppearancePalette.ink, #232A2E) so
    // titles/decks/meta read on Cucumber-Water parchment. Same opacities either
    // way — the ink flip is coupled plumbing, not a judged knob. Built via a
    // trait UIColor (the AppearancePalette convention); the dark UIColor is the
    // exact SwiftUI cream round-tripped through UIColor so dark stays identical.
    private static let cream     = Color(red: 1.0, green: 0.976, blue: 0.941)
    private static let creamHair = Color(red: 1.0, green: 0.925, blue: 0.804)
    private static let inkLight: UIColor =
        UIColor(AppearancePalette.ink).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))

    private static func ink(_ darkOpaque: Color, _ alpha: CGFloat) -> Color {
        let dark = UIColor(darkOpaque).withAlphaComponent(alpha)
        let light = inkLight.withAlphaComponent(alpha)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    private static let inkTitle = ink(cream, 0.98)
    private static let inkDeck  = ink(cream, 0.86)
    private static let inkMetaOpacity: CGFloat = 0.68
    private static let inkMeta  = AppearancePalette.cardMetaInk(inkMetaOpacity)   // live-27 (1): light reaches AA
    private static let inkOverflow = AppearancePalette.cardMetaInk(0.68 * 0.85)
    private static let hairline = ink(creamHair, 0.22)

    // Legibility shadow behind ink. Dark: black (the shipped scrim substitute —
    // byte-identical). Light: a soft WHITE halo so type separates from the
    // multiplied mid-tone pigment without smearing dark onto parchment.
    private static let inkShadow = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor.black : UIColor.white
    })

    // Traveling-scrim ink. Dark: black (identical) — darkens the type bands over
    // the bright gradient. Light: clear — a dark scrim pools as dirty bands on
    // parchment; ink + halo carry legibility instead.
    private static let scrimInk = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor.black : UIColor.clear
    })

    private static let cornerRadius: CGFloat = 30

    // R6 — raised-panel float cue, copied from the Note panel's rim treatment
    // (TextEntryBody.Panel) and extended with a faint specular sheen. Two
    // intensities, dial on device. Keep faint: the gradient art stays the hero.
    private static let rimOpacity: Double = 0.24    // top-edge white rim light
    private static let sheenOpacity: Double = 0.14  // specular top sheen
    private static let rimWidth: CGFloat = 1.5       // rim hairline width

    // MARK: - Hero-LEFT look-see (branch layout/hero-left-variants; .vertical only)
    // A throwaway layout probe: on the vertical-scroll surface the hero moves to a
    // LEFT column and the editorial content sits on the resolved card surface.
    // Every knob is a live dial (HeroLeftDial) written by the DEBUG CardTuningPanel;
    // RELEASE forces the layout OFF so the shipped vertical face is untouched.
    // Carousel + grid never branch here.
    // SHIPPING hero-left face (baked baseline). No longer dialed — plain constants
    // so DEBUG and RELEASE render identically. Values live in HeroLeftDial.*Default.
    private let heroLeftEnabled   = HeroLeftDial.enabledDefault   // true → vertical renders hero-left
    private let heroLeftWidthFrac  = HeroLeftDial.widthDefault
    private let heroLeftFadeStart  = HeroLeftDial.fadeStartDefault
    private let heroLeftFadeEnd    = HeroLeftDial.fadeEndDefault
    private let heroLeftScrimOn    = HeroLeftDial.scrimDefault
    private let heroLeftHaloOn     = HeroLeftDial.haloDefault
    private let heroBlobScale      = HeroLeftDial.blobScaleDefault
    private let heroBlobVSpread    = HeroLeftDial.vSpreadDefault
    private let heroBlobHOffset    = HeroLeftDial.hOffsetDefault
    private let heroBlobOverlap    = HeroLeftDial.overlapDefault

    /// Ink legibility halo. Over the hero-left white column it (white in light)
    /// only smears, so it's dropped unless the halo dial turns it on. Every other
    /// face — and hero-left with the halo dialed on — keeps `Self.inkShadow`.
    private var inkHalo: Color {
        if presentation == .vertical && heroLeftEnabled && !heroLeftHaloOn { return .clear }
        return Self.inkShadow
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        if animateEntry {
            cardBody
                .transition(.scale(scale: 0.85, anchor: .center).combined(with: .opacity))
                .animation(.bouncy(duration: 0.4, extraBounce: 0.15), value: appeared)
                .onAppear { appeared = true }
        } else {
            cardBody
        }
    }

    @ViewBuilder
    private var cardBody: some View {
        // Hero-LEFT look-see: only the vertical-scroll surface branches, and only
        // when the dial is on (DEBUG). Carousel and grid keep the shipped face.
        if presentation == .vertical && heroLeftEnabled {
            heroLeftBody
        } else {
            topHeroBody
        }
    }

    private var topHeroBody: some View {
        // Selection affordance (checkmark + Klein outline) is applied by the
        // shared `.selectionHighlight` modifier at the call site (BUG 10), not
        // rendered here — this face is selection-agnostic.
        HStack(spacing: 12) {
            GeometryReader { geo in
                let hasHero = node.coverImageRelativePath != nil
                // Hero theme fix · 3 — the Map's card draws the Map's decision; every other card (carousel, vertical) asks
                // the Hero theme itself, at its own hero zone.
                let gfHero = Self.goodFlowHero(mapCardGoodFlow, nodeID: node.id, hasCover: hasHero)
                    ?? (mapCardHost ? nil : ownGoodFlowPicture(size: geo.size, hasCover: hasHero))
                // Anchor the color blobs to the hero zone when no cover exists
                // so a gradient-only card and a hero card share the same
                // silhouette: color form on top, dark text band below. Mirrors
                // NodeGridTile's resolver — same heroPercent (0.42) the
                // editorial topInset uses, so the gradient and the title band
                // stay in sync.
                let heroZoneHeight = geo.size.height * hero
                let gradientCenterY: CGFloat = (heroZoneHeight - geo.size.height) / 2
                ZStack {
                    // Hero-image cards anchor the gradient to the floor so the
                    // color pools beneath the photo instead of washing up into
                    // it. No-hero cards keep the full-bleed centered look.
                    // glow-parity dev tuner (CARD group) — carousel + list + canvas all render
                    // this body; defaults = today's literals, byte-identical until T dials.
                    // live-23 (2) — a photo card renders the same layers with no colour field (`showsBlobs`), so its
                    // body is the gradient card's body (was: blobs anchored `.bottom`, pooling colour under the text).
                    NodeGradientLayer(node: node,
                                      vignette: GradientBake.cardVignette,
                                      glowStart: GradientBake.cardGlowStart,
                                      glowEnd: GradientBake.cardGlowEnd,
                                      glowStrength: GradientBake.cardRadial,
                                      bloom: GradientBake.cardBloom,
                                      centerYOffset: gradientCenterY,
                                      undulation: GradientBake.cardAmplitude,
                                      warpScale: GradientBake.cardScale,
                                      anchor: .center,
                                      blobExpr: 1,   // carousel/canvas (addendum D)
                                      glassSurface: (hasHero || gfHero != nil) ? .photoCard : .carousel,
                                      showsBlobs: !hasHero && gfHero == nil)   // k.5 — the Map's picture: a photo card's body
                    if hasHero {
                        heroOverlay(width: geo.size.width, height: geo.size.height)
                    } else if let gfHero {
                        goodFlowHeroOverlay(gfHero, width: geo.size.width, height: geo.size.height)
                    }
                    travelingScrim
                    editorialContent(cardHeight: geo.size.height)
                        #if DEBUG
                        .opacity(UserDefaults.standard.bool(forKey: "CardHideText") ? 0 : 1)   // live-26 (3c): backdrop-only stills
                        #endif
                        // live-28 (A1) — light A / B: the band behind the dateline (under the text, kept in backdrop stills)
                        .backgroundPreferenceValue(DatelineRowKey.self) { DatelineBand(anchor: hasHero ? $0 : nil) }
                    sheen
                }
                // Pin the face to the GeometryReader's proposal. Without this the
                // ZStack grows to content whenever editorialContent's intrinsic
                // height exceeds the proposed height, and the clipShape below
                // follows the GROWN bounds — so the rounded mask sits past the
                // frame and the bottom edge reads clipped/squared. Carousel had
                // headroom so it never showed; other presentations do.
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
                // R6 — top-edge rim light (float cue). Brightest along the
                // upper edge, fading down the sides, so the face reads as a
                // raised panel catching ambient light from above.
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .strokeBorder(
                            CardSurfaceResolved.rimGradient(dark: colorScheme == .dark),
                            lineWidth: CardSurfaceResolved.rimWidth(dark: colorScheme == .dark)
                        )
                        .allowsHitTesting(false)
                )
                // Emboss — light-only; the SAME builder the grid tile uses.
                .overlay(CardEmbossOverlay(cornerRadius: Self.cornerRadius))
                // Warm, appearance-adaptive lift — shared AppearancePalette
                // token (dark = the shipped black@0.32, byte-identical; light =
                // warm brown-gray on parchment). The grid tiles reuse the same
                // token so carousel + grid can't drift. shadowOpacity (default 1)
                // multiplies the alpha so the decks can fade the shadow in on
                // return from detail instead of letting it pop.
                .shadow(color: AppearancePalette.cardShadow.opacity(shadowOpacity),
                        radius: CardSurfaceResolved.shadowRadius(dark: colorScheme == .dark),
                        x: 0,
                        y: CardSurfaceResolved.shadowY(dark: colorScheme == .dark))
            }
        }
    }

    // MARK: - Hero-LEFT body (look-see)

    private var heroLeftBody: some View {
        HStack(spacing: 12) {
            GeometryReader { geo in
                let heroWidth = geo.size.width * CGFloat(heroLeftWidthFrac)
                let textWidth = geo.size.width - heroWidth
                let hasHero = node.coverImageRelativePath != nil
                // Hero theme fix · 3 — the Hero theme's Good Flow picture sits where the photo would: the left column.
                let gfColumn = mapCardHost ? nil : ownGoodFlowColumnPicture(cardWidth: geo.size.width, height: geo.size.height, hasCover: hasHero)
                ZStack(alignment: .topLeading) {
                    if hasHero || gfColumn != nil {
                        // COVER card: image confined to the LEFT, its right edge easing into the card body between
                        // the two fade positions. live-23 (2) — the body is the gradient card's own layers with no
                        // colour field (was `paper` = the FIELD token `CardSurfaceResolved.ground(dark: true)`,
                        // #161616 → #1A1A1A, which nothing darkened: the charcoal body T saw beside true-black cards).
                        NodeGradientLayer(
                            node: node,
                            vignette: GradientBake.cardVignette,
                            glowStart: GradientBake.cardGlowStart,
                            glowEnd: GradientBake.cardGlowEnd,
                            glowStrength: GradientBake.cardRadial,
                            bloom: GradientBake.cardBloom,
                            undulation: GradientBake.cardAmplitude,
                            warpScale: GradientBake.cardScale,
                            blobExpr: 0,
                            glassSurface: .list,
                            showsBlobs: false)
                        Group {
                            if let gfColumn {
                                goodFlowCoverColumn(gfColumn, cardWidth: geo.size.width, height: geo.size.height)
                            } else {
                                heroCoverColumn(cardWidth: geo.size.width, height: geo.size.height)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    } else {
                        // GRADIENT-only card: the pigment fills the WHOLE face, but its
                        // three blobs are placed relative to the left COLUMN and stacked
                        // down its vertical axis so their colours meet and mix (dialed).
                        // No mask; the colour bleeds toward the text, which stays legible.
                        NodeGradientLayer(
                            node: node,
                            // Vertical-scroll (list) card = this hero-LEFT call site (default on),
                            // NOT :217 — uses the SAME baked CARD values so glow + morph match the
                            // carousel/canvas.
                            vignette: GradientBake.cardVignette,
                            glowStart: GradientBake.cardGlowStart,
                            glowEnd: GradientBake.cardGlowEnd,
                            glowStrength: GradientBake.cardRadial,
                            bloom: GradientBake.cardBloom,
                            undulation: GradientBake.cardAmplitude,
                            warpScale: GradientBake.cardScale,
                            blobExpr: 0,   // vertical-scroll / list (addendum D)
                            blobDistribution: NodeGradientLayer.BlobDistribution(
                                columnFrac: CGFloat(heroLeftWidthFrac),
                                blobScale: CGFloat(heroBlobScale),
                                verticalSpread: CGFloat(heroBlobVSpread),
                                horizontalOffset: CGFloat(heroBlobHOffset),
                                overlap: CGFloat(heroBlobOverlap)),
                            glassSurface: .list)
                    }
                    // Optional traveling scrim over the editorial (right) column.
                    if heroLeftScrimOn {
                        travelingScrim
                            .frame(width: textWidth)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    }
                    // Editorial column, pinned RIGHT. Dateline starts here; topInset dropped.
                    editorialContent(cardHeight: geo.size.height, topInsetOverride: 20)
                        #if DEBUG
                        .opacity(UserDefaults.standard.bool(forKey: "CardHideText") ? 0 : 1)   // live-27 (1): backdrop-only stills
                        #endif
                        .frame(width: textWidth, height: geo.size.height, alignment: .topLeading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .strokeBorder(
                            CardSurfaceResolved.rimGradient(dark: colorScheme == .dark),
                            lineWidth: CardSurfaceResolved.rimWidth(dark: colorScheme == .dark)
                        )
                        .allowsHitTesting(false)
                )
                .overlay(CardEmbossOverlay(cornerRadius: Self.cornerRadius))
                .shadow(color: AppearancePalette.cardShadow.opacity(shadowOpacity),
                        radius: CardSurfaceResolved.shadowRadius(dark: colorScheme == .dark),
                        x: 0,
                        y: CardSurfaceResolved.shadowY(dark: colorScheme == .dark))
            }
        }
    }

    /// COVER hero column: the cover image drawn from the left edge out to `fadeEnd`
    /// (fraction of card width), fully opaque up to `fadeStart` and easing to clear
    /// by `fadeEnd` with a SMOOTHSTEP falloff. The two positions are independent, so
    /// the fade band can sit inside the image or bleed into the text as dialed.
    @ViewBuilder
    private func heroCoverColumn(cardWidth: CGFloat, height: CGFloat) -> some View {
        let startF = CGFloat(min(heroLeftFadeStart, heroLeftFadeEnd - 0.01))
        let endF   = CGFloat(max(heroLeftFadeEnd, heroLeftFadeStart + 0.01))
        let colWidth = cardWidth * endF
        CardHeroImage(node: node)
            .equatable()
            .frame(width: colWidth, height: height)
            .clipped()
            .mask(
                LinearGradient(stops: Self.easedEdgeStops(innerStart: endF > 0 ? startF / endF : 1),
                               startPoint: .leading, endPoint: .trailing)
            )
    }

    /// Hero theme fix · 3 — the vertical card's Good Flow picture: the column a cover would fill (to `fadeEnd`), full height.
    private func ownGoodFlowColumnPicture(cardWidth: CGFloat, height: CGFloat, hasCover: Bool) -> MapFocalPicture? {
        guard HeroResolver.fill(hasPhoto: hasCover) == .goodFlow else { return nil }
        let endF = CGFloat(max(heroLeftFadeEnd, heroLeftFadeStart + 0.01))
        return GoodFlowCardPicture.picture(node: node, store: store, dark: colorScheme == .dark,
                                           heroSize: CGSize(width: cardWidth * endF, height: height), displayScale: Double(displayScale))
    }
    /// The same column and right-edge fade as the cover's (`heroCoverColumn`), with Good Flow's still in it.
    private func goodFlowCoverColumn(_ p: MapFocalPicture, cardWidth: CGFloat, height: CGFloat) -> some View {
        let startF = CGFloat(min(heroLeftFadeStart, heroLeftFadeEnd - 0.01))
        let endF   = CGFloat(max(heroLeftFadeEnd, heroLeftFadeStart + 0.01))
        return GoodFlowCardStill(picture: p)
            .frame(width: cardWidth * endF, height: height)
            .clipped()
            .mask(LinearGradient(stops: Self.easedEdgeStops(innerStart: endF > 0 ? startF / endF : 1), startPoint: .leading, endPoint: .trailing))
    }

    /// Smoothstep (ease-in-out) alpha stops for a right-edge fade. `innerStart` is
    /// the fraction of the image frame that stays fully opaque before the ease —
    /// reads as a gradual melt instead of the hard corners of a linear ramp.
    private static func easedEdgeStops(innerStart: CGFloat) -> [Gradient.Stop] {
        let start = min(max(innerStart, 0), 0.999)
        var stops: [Gradient.Stop] = [Gradient.Stop(color: .black, location: 0)]
        for f: CGFloat in [0, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1.0] {
            let s = f * f * (3 - 2 * f)                       // smoothstep
            stops.append(Gradient.Stop(color: .black.opacity(Double(1 - s)),
                                       location: start + f * (1 - start)))
        }
        return stops
    }

    // MARK: - Hero overlay

    @ViewBuilder
    private func heroOverlay(width: CGFloat, height: CGFloat) -> some View {
        // live-23 (3) — a longer, eased fade into the card body (`CardHeroFade`; was linear over the zone's last 22%).
        let fade = CardHeroFade.current(dark: colorScheme == .dark)
        let heroHeight = CardHeroFade.frameHeight(zone: height * hero, fade)
        VStack(spacing: 0) {
            CardHeroImage(node: node)
                .equatable()
                .frame(width: width, height: heroHeight)
                .clipped()
                .mask(LinearGradient(stops: CardHeroFade.stops(fade), startPoint: .top, endPoint: .bottom))
            Spacer(minLength: 0)
        }
    }

    /// Hero theme fix · 3 — a card's own Good Flow picture (outside the Map): the Hero theme decides (photo › Hero theme), the
    /// picture is the Map card's (the entry view's picture in the hero zone), at this card's hero-zone frame.
    private func ownGoodFlowPicture(size: CGSize, hasCover: Bool) -> MapFocalPicture? {
        guard HeroResolver.fill(hasPhoto: hasCover) == .goodFlow, size.width > 1, size.height > 1 else { return nil }
        let heroHeight = CardHeroFade.frameHeight(zone: size.height * hero, CardHeroFade.current(dark: colorScheme == .dark))
        return GoodFlowCardPicture.picture(node: node, store: store, dark: colorScheme == .dark,
                                           heroSize: CGSize(width: size.width, height: heroHeight), displayScale: Double(displayScale))
    }

    /// 2d · amend k · k.5 — the Map card's Good Flow picture where a photo would sit (the same frame and fade into the body).
    @ViewBuilder
    private func goodFlowHeroOverlay(_ p: MapFocalPicture, width: CGFloat, height: CGFloat) -> some View {
        let fade = CardHeroFade.current(dark: colorScheme == .dark)
        let heroHeight = CardHeroFade.frameHeight(zone: height * hero, fade)
        VStack(spacing: 0) {
            GoodFlowCardStill(picture: p, cancelKept: mapCardHost)
                .frame(width: width, height: heroHeight)
                .clipped()
                .mask(LinearGradient(stops: CardHeroFade.stops(fade), startPoint: .top, endPoint: .bottom))
            Spacer(minLength: 0)
        }
    }

    // MARK: - Traveling scrim
    // Vertical gradient that darkens only the very top and very bottom
    // (where type sits) and fades to nothing across the middle so the
    // gradient still breathes. Strength is an on-device dial.

    private var travelingScrim: some View {
        LinearGradient(
            stops: [
                .init(color: Self.scrimInk.opacity(0.42), location: 0.0),
                .init(color: Color.clear,                 location: 0.20),
                .init(color: Color.clear,                 location: 0.80),
                .init(color: Self.scrimInk.opacity(0.52), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    // MARK: - Specular sheen
    // R6 — a faint glassy highlight concentrated at the very top edge, fading
    // out fast so it re-lights the top of the raised panel without washing the
    // gradient art. Pairs with the top-edge rim light for the float cue.

    private var sheen: some View {
        LinearGradient(
            stops: [
                .init(color: Color.white.opacity(Self.sheenOpacity),        location: 0.0),
                .init(color: Color.white.opacity(Self.sheenOpacity * 0.35), location: 0.12),
                .init(color: Color.clear,                                   location: 0.40)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    // MARK: - Editorial content

    /// live-23 (4) — Today, or the card-content proposal (`CardContent.swift`) behind the tuner's switch.
    @ViewBuilder
    private func editorialContent(cardHeight: CGFloat, topInsetOverride: CGFloat? = nil) -> some View {
        if CardContentPresentation.isProposal {
            proposalEditorial(cardHeight: cardHeight, topInsetOverride: topInsetOverride)
        } else {
            todayEditorial(cardHeight: cardHeight, topInsetOverride: topInsetOverride)
        }
    }

    private func todayEditorial(cardHeight: CGFloat, topInsetOverride: CGFloat? = nil) -> some View {
        let category = node.primaryTag
        let titleText = displayTitle
        let showDeck = node.descriptionOnCard && !node.summary.isEmpty
        let tagList = Array(node.tags.prefix(3))
        // Reserve the SAME hero zone whether or not a hero exists, so the
        // title always sits below the color band (gradientCenterY in the
        // ZStack rides the same fraction). Parity with NodeGridTile.
        // Hero-left drops this (content starts at the top of the right column).
        let topInset: CGFloat = topInsetOverride ?? (cardHeight * hero + 18)

        // Entry-stream partition. Atomics are normalized to the contiguous
        // front of `node.items`; foldIndex is guaranteed ≥ atomicCount.
        // Clamped defensively for the case where a legacy node decoded
        // with foldIndex=0 but has atomics — keeps slicing safe.
        let atomics = Array(node.items.prefix(while: { $0.type.isAtomic }))
        let atomicCount = atomics.count
        let foldIdx = min(max(node.effectiveFoldIndex, atomicCount), node.items.count)
        let payloads = Array(node.items[atomicCount..<foldIdx])
        let hasFoldedPayload = !payloads.isEmpty

        let preBodyGap: CGFloat = 12     // gap the old `Spacer(minLength: 12)` carried
        let postStatGap: CGFloat = atomicCount > 0 ? 8 : 0

        return VStack(alignment: .leading, spacing: 0) {
            // Dateline row
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let category {
                    Text(category)
                        .font(cardFont(12 * fs))
                        .italic()
                        .foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(node.relativeTimestamp.uppercased())
                    .font(cardFont(10 * fs))
                    .tracking(2.2)
                    .foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity))
                    .lineLimit(1)
            }
            .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
            .anchorPreference(key: DatelineRowKey.self, value: .bounds) { $0 }   // live-28 (A1): the band behind it

            Rectangle()
                .fill(Self.hairline)
                .frame(height: 0.5)
                .padding(.top, 8)
                .padding(.bottom, 12)

            // Title
            Text(titleText)
                .font(cardFont(23 * fs, weight: .bold))
                .tracking(-0.35)
                .foregroundColor(Self.inkTitle)
                .shadow(color: inkHalo.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if showDeck {
                if hasFoldedPayload {
                    // Folded entries own the flex slot below — keep the deck a
                    // capped 3-line lede so the body has room.
                    Text(MarkdownPlain.label(node.summary))
                        .font(cardFont(14 * fs))
                        .italic()
                        .foregroundColor(Self.inkDeck)
                        .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
                        .lineSpacing(3)
                        .lineLimit(3)
                        .padding(.top, 8)
                } else {
                    // R3: nothing folded → the deck fills the body via the same
                    // line-fit math as the payload forms (fill to the last full
                    // line that fits, tail-truncate). fitLinesText is a greedy
                    // GeometryReader, so it claims the flex slot the empty body
                    // GeometryReader used to hold — stat line + tags still pin
                    // to the bottom.
                    fitLinesText(
                        MarkdownPlain.label(node.summary),
                        fontSize: 14 * fs,
                        italic: true,
                        lineSpacing: 3,
                        color: Self.inkDeck,
                        shadowOpacity: 0.4
                    )
                    .padding(.top, 8)
                }
            }

            // Entry stream — replaces the old `Spacer(minLength: 12)`.
            // Order: stat line (atomic prefix) → greedy-filled payload
            // stream against MEASURED leftover space → "+N more".
            // The GeometryReader takes the flexible slot, anchoring tags
            // to the bottom the same way the original spacer did.
            Spacer().frame(height: preBodyGap)

            if atomicCount > 0 {
                statLineView(atomics)
                    .padding(.bottom, postStatGap)
            }

            if hasFoldedPayload {
                // Selection (fitPayloads) runs at minimum footprints — no
                // feedback loop. After selection, elastic entries (.text,
                // .audio's transcript) flex to fill leftover slack via
                // `.frame(maxHeight: .infinity)`; rigid entries hold their
                // declared footprint. Multiple elastic entries share the
                // slack through SwiftUI's natural flex.
                GeometryReader { proxy in
                    let fit = Self.fitPayloads(payloads, budget: proxy.size.height)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(fit.rendered) { item in
                            payloadForm(for: item)
                                .frame(maxWidth: .infinity,
                                       maxHeight: Self.isElastic(item.type) ? .infinity : Self.payloadFootprint(for: item.type),
                                       alignment: .topLeading)
                        }
                        if fit.overflowCount > 0 {
                            overflowLine(fit.overflowCount)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .clipped()
            } else if !showDeck {
                // No deck to fill and nothing folded: hold the flex slot so the
                // tags still pin to the bottom (preserves the title-only layout).
                Spacer(minLength: 0)
            }

            // Tags row
            if !tagList.isEmpty {
                Rectangle()
                    .fill(Self.hairline)
                    .frame(height: 0.5)
                    .padding(.bottom, 10)
                Text(tagList.map { $0.uppercased() }.joined(separator: " · "))
                    .font(cardFont(10 * fs, weight: .medium))
                    .tracking(2.0)
                    .foregroundColor(Self.inkMeta)
                    .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, topInset)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Text-opacity dial — multiplies the whole editorial block (default
        // 1.0 = identical). Faint hairlines/shadows ride along, acceptable
        // for a face-tuning knob.
        .opacity(textOpacity)
    }

    // MARK: - live-23 (4) — the card-content proposal (carousel = vertical: same components, only the space differs)

    private func proposalEditorial(cardHeight: CGFloat, topInsetOverride: CGFloat?) -> some View {
        let topInset: CGFloat = topInsetOverride ?? (cardHeight * hero + 18)
        let isVertical = presentation == .vertical
        let summary = CardContentSummary.make(node, hasHero: node.coverImageRelativePath != nil)
        let atomics = Array(node.items.prefix(while: { $0.type.isAtomic }))
        let showDeck = node.descriptionOnCard && !node.summary.isEmpty
        let tagList = Array(node.tags.prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let category = node.primaryTag {
                    Text(category).font(cardFont(12 * fs)).italic().foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(node.relativeTimestamp.uppercased())
                    .font(cardFont(10 * fs)).tracking(2.2).foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity)).lineLimit(1)
            }
            .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
            .anchorPreference(key: DatelineRowKey.self, value: .bounds) { $0 }   // live-28 (A1): the band behind it

            Rectangle().fill(Self.hairline).frame(height: 0.5).padding(.top, 8).padding(.bottom, 12)

            Text(displayTitle)
                .font(cardFont(23 * fs, weight: .bold))
                .tracking(-0.35)
                .foregroundColor(Self.inkTitle)
                .shadow(color: inkHalo.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineLimit(isVertical ? 2 : 3)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if showDeck {
                Text(MarkdownPlain.label(node.summary))
                    .font(cardFont(14 * fs)).italic()
                    .foregroundColor(Self.inkDeck)
                    .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
                    .lineSpacing(3)
                    .lineLimit(isVertical ? 2 : 3)
                    .padding(.top, 6)
            }

            if !atomics.isEmpty {
                statLineView(atomics).padding(.top, 10)   // attributes: today's row
            }

            // ONE preview from the richest item, in whatever space is left (it steps down rather than clipping).
            // Fix-up 3 (1.2) — the preview sits in a slot exactly the column's width (an overlay on a flexible clear base),
            // so a preview wider than the column (four fixed 56-pt thumbnails = 242 pt) can no longer widen the column and
            // push the dateline's time label and its rule past the card's inner margin; anything wider is clipped inside it.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if let preview = summary.preview {
                        ViewThatFits(in: .vertical) {
                            previewView(preview, rows: 3, lines: 2)
                            previewView(preview, rows: 2, lines: 1)
                            previewView(preview, rows: 1, lines: 1)
                            Color.clear.frame(height: 0)
                        }
                        .padding(.top, 12)
                    }
                }
                .clipped()

            if !summary.strip.isEmpty {
                CardContentStrip(counts: summary.strip, size: 11 * fs, ink: Self.inkMeta, halo: inkHalo)
                    .padding(.top, 8)
                    .padding(.bottom, tagList.isEmpty ? 0 : 10)
            }
            if !tagList.isEmpty {
                Rectangle().fill(Self.hairline).frame(height: 0.5).padding(.bottom, 10)
                Text(tagList.map { $0.uppercased() }.joined(separator: " · "))
                    .font(cardFont(10 * fs, weight: .medium)).tracking(2.0)
                    .foregroundColor(Self.inkMeta)
                    .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, topInset)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(textOpacity)
    }

    private func photoRow(_ media: [GalleryItem], item: NodeItem, count: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(media.prefix(count)) { g in
                GalleryItemTile(galleryItem: g, nodeID: node.id, parentItem: item, showVideoBadge: true, onMeasuredAspect: nil)
                    .frame(width: 56, height: 56).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    @ViewBuilder
    private func previewView(_ p: CardContentSummary.Preview, rows: Int, lines: Int) -> some View {
        switch p {
        case .list(let all, let more):
            CardListPreview(rows: Array(all.prefix(rows)), more: more + max(all.count - rows, 0), size: 13,
                            ink: Self.inkDeck, markerInk: Self.inkMeta, halo: inkHalo)
        case .voice(let duration, let firstLine):
            CardVoicePreview(duration: duration, firstLine: firstLine, size: 13, lines: lines,
                             ink: Self.inkDeck, markerInk: Self.inkMeta, halo: inkHalo)
        case .text(let t):
            Text(t.rendered)   // live-26 (3b): styled, never raw markup — live-29 (B4): the one rendered path
                .font(cardFont(13)).foregroundColor(Self.inkDeck)
                .shadow(color: inkHalo.opacity(0.35), radius: 2, x: 0, y: 1)
                .lineSpacing(2)
                .lineLimit(rows + 1)
                .fixedSize(horizontal: false, vertical: true)
        case .photos(let itemID):
            if let item = node.items.first(where: { $0.id == itemID }), let media = item.mediaItems {
                // Fix-up 3 (1.2) — only whole thumbnails that fit the column: the row steps down 4 → 3 → 2 → 1 (the same
                // row as before whenever it fits), never a thumbnail cut by the card's edge.
                let most = rows >= 2 ? 4 : 3
                ViewThatFits(in: .horizontal) {
                    photoRow(media, item: item, count: most)
                    photoRow(media, item: item, count: min(most, 3))
                    photoRow(media, item: item, count: 2)
                    photoRow(media, item: item, count: 1)
                }
            }
        case .document(let itemID):
            if let d = node.items.first(where: { $0.id == itemID })?.documentItems?.first {
                CardDocumentTile(documentItem: d, nodeID: node.id)
            }
        case .link(let itemID):
            if let l = node.items.first(where: { $0.id == itemID })?.linkItems?.first {
                CardLinkTile(linkItem: l, nodeID: node.id)
            }
        }
    }

    // MARK: - Entry stream — stat line, payload card-forms, overflow

    /// Atomic prefix flowed onto one middot-separated line. Today the only
    /// atomic type is `.rating` (rendered as filled/empty stars to
    /// `rating.value` / `rating.scale`, mirroring `RatingAttributeRow` in
    /// NodeDetailView). Cook time / serves will slot in here as additional
    /// `case` branches in `atomicGlyph(_:)` when they ship.
    @ViewBuilder
    private func statLineView(_ atomics: [NodeItem]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(atomics.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                    Text("·")
                        .font(cardFont(12))
                        .foregroundColor(Self.inkMeta)
                }
                atomicGlyph(item)
            }
            Spacer(minLength: 0)
        }
        .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
    }

    @ViewBuilder
    private func atomicGlyph(_ item: NodeItem) -> some View {
        switch item.type {
        case .rating:
            let rating = item.rating ?? Rating(value: 0)
            HStack(spacing: 2) {
                ForEach(0..<rating.scale, id: \.self) { idx in
                    let filled = idx < rating.value
                    Image(systemName: filled ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundColor(Self.inkMeta)
                }
            }
        case .field:
            fieldGlyph(item)
        default:
            EmptyView()
        }
    }

    /// Stage 5.1 — the card stat-line glyph for a `.field` atomic. Resolves the
    /// corpus-level definition; a rating-kind field in the star style renders
    /// stars (mirroring the legacy `.rating` glyph), every other kind renders
    /// the shared formatter's compact value. Unfilled value / orphaned
    /// definition → renders nothing (the middot separator is suppressed by the
    /// empty glyph collapsing).
    @ViewBuilder
    private func fieldGlyph(_ item: NodeItem) -> some View {
        if let fv = item.field, let def = store.fieldDefinition(id: fv.definitionID) {
            if def.kind == .rating,
               (def.config.ratingStyle ?? .stars) == .stars,
               case .rating(let v)? = fv.value {
                let scale = def.config.ratingScale ?? 5
                HStack(spacing: 2) {
                    ForEach(0..<scale, id: \.self) { idx in
                        Image(systemName: idx < v ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundColor(Self.inkMeta)
                    }
                }
            } else if let text = FieldValueFormatter.display(
                fv, definition: def,
                resolveNodeTitle: { id in store.nodes.first { $0.id == id }?.title }
            ) {
                Text(text)
                    .font(cardFont(12))
                    .foregroundColor(Self.inkMeta)
                    .lineLimit(1)
            }
        }
    }

    /// Compact card-form per payload type. Elastic forms (`.text`,
    /// `.audio`) flex into the leftover card slack via the parent's
    /// `.frame(maxHeight: .infinity)`; their internal text uses
    /// `fitLinesText` so truncation happens at the last full line that
    /// fits (no mid-line clip). Rigid forms (galleries, links, docs)
    /// hold their declared footprint.
    @ViewBuilder
    private func payloadForm(for item: NodeItem) -> some View {
        switch item.type {
        case .text:
            fitLinesText(
                item.content ?? "",
                fontSize: 13,
                lineSpacing: 2,
                color: Self.inkDeck,
                shadowOpacity: 0.35,
                renderMarkdown: true   // #18: render formatted markdown, not raw `**…**`
            )
        case .imageVideo:
            galleryStrip(for: item)
        case .link:
            linkStrip(for: item)
        case .document:
            documentStrip(for: item)
        case .audio:
            audioRow(for: item)
        case .image:
            placeholderRow("Image", systemImage: "photo")
        case .video:
            placeholderRow("Video", systemImage: "video")
        case .rating, .field:
            // Atomic — rendered in the stat line via `atomicGlyph`, never as
            // a payload card form.
            EmptyView()
        case .chats:
            // ws-chat-lane — compact count in the card preview; the full list
            // lives in the detail view's Chats entry.
            let n = item.chatSessionIDs?.count ?? 0
            placeholderRow(n == 1 ? "1 Chat" : "\(n) Chats", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private func placeholderRow(_ label: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11))
            Text(label)
                .font(cardFont(11, weight: .medium))
                .tracking(1.4)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundColor(Self.inkMeta)
        .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
    }

    private func overflowLine(_ count: Int) -> some View {
        Text("+\(count) more")
            .font(cardFont(11))
            .italic()
            .foregroundColor(Self.inkOverflow)
            .shadow(color: inkHalo.opacity(0.35), radius: 2, x: 0, y: 1)
    }

    /// Horizontal scrollable thumbnail strip for a promoted `.imageVideo`
    /// entry. Reuses `GalleryItemTile` chrome-free — no per-tile tap (the
    /// whole card owns the tap), no aspect persistence (the card is a
    /// read-only mirror; the detail view's gallery owns that write path).
    /// Each tile is framed by its persisted aspect; tiles whose aspect
    /// hasn't been measured yet fall back to square. Empty/nil
    /// `mediaItems` collapses to nothing (the entry still occupies its
    /// booked 80pt budget — visible-empty is rare and the alternative
    /// would skew fold ordering).
    @ViewBuilder
    private func galleryStrip(for item: NodeItem) -> some View {
        if let media = item.mediaItems, !media.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(media) { gItem in
                        GalleryItemTile(
                            galleryItem: gItem,
                            nodeID: node.id,
                            parentItem: item,
                            showVideoBadge: true,
                            onMeasuredAspect: nil
                        )
                        .frame(
                            width: 80 * CGFloat(gItem.aspectRatio ?? 1.0),
                            height: 80
                        )
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(height: 80)
        }
    }

    /// Horizontal scrollable strip of compact link tiles for a promoted
    /// `.link` entry. Read-only mirror of `LinkGalleryTile` — no menu,
    /// no tap, no on-appear OG fetch. Renders cached fields only; the
    /// detail view owns the write path. Empty/nil `linkItems` collapses
    /// to nothing (the entry still occupies its booked 64pt budget).
    @ViewBuilder
    private func linkStrip(for item: NodeItem) -> some View {
        if let links = item.linkItems, !links.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(links) { linkItem in
                        CardLinkTile(linkItem: linkItem, nodeID: node.id)
                    }
                }
            }
            .frame(height: 64)
        }
    }

    /// Horizontal scrollable strip of compact document tiles for a
    /// promoted `.document` entry. Read-only mirror of
    /// `DocumentGalleryTile` — no menu, no tap-to-QuickLook, no
    /// extraction fire-and-forget. Renders cached fields only.
    @ViewBuilder
    private func documentStrip(for item: NodeItem) -> some View {
        if let docs = item.documentItems, !docs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(docs) { docItem in
                        CardDocumentTile(documentItem: docItem, nodeID: node.id)
                    }
                }
            }
            .frame(height: 64)
        }
    }

    /// Compact row for a promoted `.audio` entry. Read-only mirror of
    /// `VoiceEntryBody` — a static waveform glyph (no playback affordance:
    /// you can't play from the card, so a play glyph would be misleading)
    /// + duration (only when present and > 0) + transcript when present.
    /// Two-zone layout for elasticity: a rigid control row on top (glyph +
    /// duration, intrinsic height) and an elastic `fitLinesText` transcript
    /// below that fills the leftover slack and tail-truncates at the last
    /// full line.
    @ViewBuilder
    private func audioRow(for item: NodeItem) -> some View {
        let duration = Self.formattedDuration(item.durationSeconds)
        let transcript = (item.transcript?.isEmpty == false) ? item.transcript : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 22))
                    .foregroundColor(Self.inkDeck)
                if let duration {
                    Text(duration)
                        .font(cardFont(13, weight: .semibold))
                        .foregroundColor(Self.inkTitle)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .shadow(color: inkHalo.opacity(0.4), radius: 2, x: 0, y: 1)
            if let transcript {
                fitLinesText(
                    transcript,
                    fontSize: 11,
                    italic: true,
                    lineSpacing: 2,
                    color: Self.inkMeta,
                    shadowOpacity: 0.4
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // Returns nil when there's no real duration to show. Zero or
    // negative values are unknown/uninitialized states (entries created
    // before the duration probe ran) — emit nothing rather than "0:00"
    // or "--:--", which both lie about the audio.
    private static func formattedDuration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Footprints + greedy-fill engine
    // Tunable constants. Whole-or-skip: each card-form declares a fixed
    // bounded footprint; we sum in fold order; render while the running
    // sum + the next footprint ≤ budget. No live measurement.

    fileprivate struct PayloadFit {
        let rendered: [NodeItem]
        let overflowCount: Int
    }

    /// Inter-item spacing inside the body VStack (matches the VStack's
    /// own `spacing: 8` so the budget math is honest).
    private static let payloadInterSpacing: CGFloat = 8
    /// "+N more" line footprint (one short italic line).
    private static let overflowFootprint: CGFloat = 18

    private static func payloadFootprint(for type: NodeItemType) -> CGFloat {
        switch type {
        case .text:        return 64
        case .imageVideo:  return 80
        case .link:        return 64
        case .document:    return 64
        case .audio:       return 52
        case .image:       return 28
        case .video:       return 28
        case .rating, .field:  return 0
        case .chats:       return 28
        }
    }

    /// Elastic forms get `.frame(maxHeight: .infinity)` in the body
    /// ForEach so they expand to fill leftover slack after `fitPayloads`
    /// has selected at minimum footprints. Selection is unchanged —
    /// keeping `isElastic` out of `fitPayloads` is what avoids a feedback
    /// loop. Gallery growth is intentionally a separate later commit.
    private static func isElastic(_ type: NodeItemType) -> Bool {
        switch type {
        case .text, .audio: return true
        default:            return false
        }
    }

    /// Reusable "fit text to height" view: measures the slot, divides by
    /// `fontSize × 1.35 + lineSpacing`, and caps `lineLimit` so the tail
    /// truncates at the last full line that fits — no mid-line clip.
    /// Pulled out so both `.text` payload and the `.audio` transcript
    /// share the same line-fit math.
    @ViewBuilder
    private func fitLinesText(
        _ content: String,
        fontSize: CGFloat,
        weight: UIFont.Weight = .regular,
        italic: Bool = false,
        lineSpacing: CGFloat = 2,
        color: Color,
        shadowOpacity: Double = 0.35,
        renderMarkdown: Bool = false
    ) -> some View {
        // Decode ONCE here (not per geometry pass) when this is a markdown note body.
        let attributed: AttributedString? = renderMarkdown
            ? Self.markdownBody(content, fontSize: fontSize, weight: weight, italic: italic, face: appFont)
            : nil
        return GeometryReader { proxy in
            let lineHeight = fontSize * 1.35 + lineSpacing
            let maxLines = max(1, Int(proxy.size.height / lineHeight))
            let styled: Text = {
                if let attributed { return Text(attributed) }  // #18: formatted, not raw markdown
                var t = Text(content).font(appFont.font(size: fontSize, weight: weight))
                if italic { t = t.italic() }
                return t
            }()
            styled
                .foregroundColor(color)
                .shadow(color: inkHalo.opacity(shadowOpacity), radius: 2, x: 0, y: 1)
                .lineLimit(maxLines)
                .truncationMode(.tail)
                .lineSpacing(lineSpacing)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// #18 — renders a note body's markdown as read-only styled text for the card,
    /// REUSING the detail Note pipeline's PARSE (`MarkdownCodec.decode`) — NOT the
    /// editor/UITextView. Bold / italic / underline / strike / inline-code render;
    /// the card's serif scale + foreground are applied here (not `NoteTypography`,
    /// which is the note's 17pt paragraph typography). Attachment placeholders
    /// (inline images) are stripped — SwiftUI `Text` can't render `NSTextAttachment`.
    /// Best-effort: any decode oddity still renders as text, never raw asterisks.
    private static func markdownBody(_ markdown: String, fontSize: CGFloat,
                                     weight: UIFont.Weight, italic baseItalic: Bool,
                                     face: EntryBodyFont) -> AttributedString {
        let ns = MarkdownCodec.decode(MarkdownPlain.forDecoder(markdown))   // live-26 (3b): other tags + entities too
        guard ns.length > 0 else { return AttributedString(MarkdownPlain.text(markdown)) }
        var out = AttributedString()
        var strikeLine = false   // live-26 (3b): a done checklist row is struck through to its line's end
        ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length), options: []) { attrs, range, _ in
            // Strip attachment placeholders (U+FFFC); Text can't render attachments. live-26 (3b): a checklist box is an
            // attachment too — it shows as the checkbox glyph instead of vanishing.
            var seg = (ns.string as NSString).substring(with: range)
            if let checked = attrs[.airpadChecklistGlyph] as? Int {
                seg = seg.replacingOccurrences(of: "\u{FFFC}", with: checked == 1 ? MarkdownPlain.checkedGlyph : MarkdownPlain.uncheckedGlyph)
                strikeLine = checked == 1
            }
            seg = seg.replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !seg.isEmpty else { return }
            var piece = AttributedString(seg)
            if strikeLine, attrs[.airpadChecklistGlyph] == nil {
                let cut = piece.characters.firstIndex(of: "\n") ?? piece.endIndex
                piece[piece.startIndex..<cut].strikethroughStyle = .single
                if cut != piece.endIndex { strikeLine = false }
            }
            let traits = (attrs[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
            let isBold = traits.contains(.traitBold)
            let isItalic = traits.contains(.traitItalic) || baseItalic
            let isMono = (attrs[.airpadInlineCode] as? Bool) == true || traits.contains(.traitMonoSpace)
            // Brief BF — serif runs follow the app face (the registry); code runs stay on
            // SF Mono (the Mono role is platform-native, never re-faced).
            let piece_font: Font
            if isMono {
                var f = Font.system(size: fontSize, weight: isBold ? .bold : .regular, design: .monospaced)
                if isItalic { f = f.italic() }
                piece_font = f
            } else {
                piece_font = Font(face.uiFont(size: fontSize, weight: isBold ? .bold : weight, italic: isItalic))
            }
            piece.font = piece_font
            if (attrs[.underlineStyle] as? Int).map({ $0 != 0 }) ?? false { piece.underlineStyle = .single }
            if (attrs[.strikethroughStyle] as? Int).map({ $0 != 0 }) ?? false { piece.strikethroughStyle = .single }
            // No foreground — the card's `.foregroundColor(color)` controls it.
            out.append(piece)
        }
        return out.characters.isEmpty ? AttributedString(markdown) : out
    }

    fileprivate static func fitPayloads(_ payloads: [NodeItem], budget: CGFloat) -> PayloadFit {
        guard budget > 0, !payloads.isEmpty else {
            return PayloadFit(rendered: [], overflowCount: payloads.count)
        }
        var used: CGFloat = 0
        var rendered: [NodeItem] = []
        for (idx, item) in payloads.enumerated() {
            let footprint = payloadFootprint(for: item.type)
            let spacing: CGFloat = rendered.isEmpty ? 0 : payloadInterSpacing
            let leftAfter = payloads.count - idx - 1
            // Reserve "+N more" only when including this item would still
            // leave items behind. When this is the last fit, no reservation.
            let overflowReservation: CGFloat = leftAfter > 0
                ? (overflowFootprint + payloadInterSpacing)
                : 0
            if used + spacing + footprint + overflowReservation <= budget {
                rendered.append(item)
                used += spacing + footprint
            } else {
                break
            }
        }
        return PayloadFit(rendered: rendered, overflowCount: payloads.count - rendered.count)
    }

    // MARK: - Title fallback

    private var displayTitle: String {
        if !node.title.isEmpty { return node.title }
        if let firstText = node.untitledDisplayText { return firstText }   // live-25 (2): plain, never `**`
        return "Untitled"
    }
}

// MARK: - CardHeroImage
// Async cover-image loader for the card. Reuses `store.coverImageURL(for:)`
// — the same resolver `NodeDetailView.heroZone` / `HeroImageBanner` use —
// so card and hero stay byte-identical on what they resolve. Sized by its
// parent (no aspect-ratio math here); the card pins the hero to the top
// ~42% and masks the bottom edge into a fade.

private struct CardHeroImage: View, Equatable {
    let node: Node

    @Environment(CorpusStore.self) private var store
    @State private var image: UIImage? = nil
    /// Hero theme fix · 5 — the photo's file is on its way (iCloud): the quiet downloading state, not a blank card.
    @State private var downloading = false

    // `Node.==` is id-only, so a heroCrop (or cover-path) change on the SAME node
    // wouldn't re-render this child — the framing only refreshed after navigating
    // away and back (the reported cache-invalidation bug). Same fix RecentNodeRow
    // uses: diff on exactly what this view renders. The crop re-applies to the
    // already-cached image (no reload → no flash), riding the same @Observable
    // store publish that already updates title/summary in the parent body.
    static func == (l: CardHeroImage, r: CardHeroImage) -> Bool {
        l.node.id == r.node.id &&
        l.node.coverImageRelativePath == r.node.coverImageRelativePath &&
        l.node.heroCrop == r.node.heroCrop
    }

    /// live-16 — this frame's photo: its own decode, else one already in the shared cache at this size or larger
    /// (scrolling back to a card, or another surface showed it), so a recycled card never blinks empty.
    private var shown: UIImage? {
        image ?? DisplayImageCache.coverKey(node).flatMap { DisplayImageCache.shared.image(path: $0, atLeast: DisplaySize.card) }
    }

    var body: some View {
        Group {
            if let image = shown {
                // #7 — apply the node's hero crop so the card framing matches
                // what the user dialed in the detail banner. Fast path (no
                // GeometryReader) whenever there's no non-zero crop — the common
                // case across a scrolling list/grid.
                if node.heroCrop?.fit == .fullHeight {
                    // BUG 24 — whole image letterboxed inside the FIXED hero zone;
                    // the card's gradient shows through the bars. Tiles never grow.
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else if let crop = node.heroCrop, crop.offset != .zero {
                    croppedFill(image: image, crop: crop)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            } else if downloading {
                CoverDownloadingMark()
            } else {
                Color.clear
            }
        }
        .task(id: node.coverImageRelativePath) {
            image = nil
            guard node.coverImageRelativePath != nil,
                  let url = await store.coverImageURL(for: node) else { return }
            // live-16 — decoded at display size through the ONE shared cache (was the full original via
            // `UIImage(data:)`); the detail hero opened from this card renders this decode on its first frame.
            guard let key = DisplayImageCache.coverKey(node) else { return }
            // Hero theme fix · 5 — a file not downloaded yet is asked for now and decoded when it arrives.
            let decoded = await DisplayImageCache.shared.loadWhenReady(path: key, url: url, pixels: DisplaySize.card) { downloading = $0 }
            if let decoded { image = decoded }
        }
    }

    /// #7 — cover cropped by the node's hero offset. GeometryReader supplies the
    /// live frame the normalized offset is resolved against; the offset is
    /// clamped to the overflow so a crop can't expose an edge (shared math in
    /// `HeroCrop.clampedPointOffset`). Parent's frame/clip still bound this.
    private func croppedFill(image: UIImage, crop: HeroCrop) -> some View {
        GeometryReader { geo in
            let aspect: CGFloat = image.size.height > 0 ? image.size.width / image.size.height : 1
            let offset = HeroCrop.clampedPointOffset(
                normalizedOffset: crop.offset, imageAspect: aspect,
                width: geo.size.width, height: geo.size.height)
            Color.clear
                .overlay {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .offset(x: offset.x, y: offset.y)
                }
                .clipped()
        }
    }
}

