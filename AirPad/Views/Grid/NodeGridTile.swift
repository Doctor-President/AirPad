// NodeGridTile.swift
// Lightweight browse primitive for the uniform-tile grid. Self-contained:
// does NOT call NodeCardView. Renders the gradient + hero + identity block
// + a type-badge manifest in place of the card's full payload strips. The
// full card stays the workspace primitive (detail / Studio / Canvas);
// this tile is the scan-the-corpus surface.
//
// One async load: the hero cover image (same resolver the card uses).
// Badge manifest is a cheap aggregate of already-loaded `node.items` —
// no file reads, no thumbnail fetches. That's the perf point.
//
// The grid cell owns shape (`.frame` + `.clipShape(14)` in NodeGridView).
// This view does NOT apply its own clip.
//
// Every layout constant in this file is sourced from a per-density tuning
// snapshot (`TileTuningValues`) backed by @AppStorage and dialed live via
// the DEBUG TileTuningPanel (see NodeGridTileTuning.swift). Once the final
// numbers settle, bake them as static constants and drop both the storage
// indirection and the tuning file.

import SwiftUI
import UIKit

struct NodeGridTile: View {
    let node: Node
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    /// Forwarded to `NodeGradientLayer`. The grid passes `true` only at
    /// 2-col; 3 and 4-col render the gradient as a still frame to keep
    /// scrolling smooth when many blurred Circles share the viewport.
    var animateGradient: Bool = true
    /// Density driver. 2-col = editorial composition; 3-col+ = title-only.
    let columnCount: Int
    /// Mac D fix-up F3 — the card width its type and spacing are designed at (the iPhone's 2-column card); the tile
    /// scales as one design from there. nil = derived from this grid's own 2-column width (iPhone / iPad).
    var designWidth: CGFloat? = nil

    /// Drift-speed multiplier for the gradient on dense (3-col+) tiles, where
    /// the blobs are small and full-speed drift reads as shimmer. Slows them
    /// to ambient breathing. The one dial to nudge on device — T's eye is the
    /// spec on the exact value (brief suggests ~0.3–0.5).
    private static let denseGradientDriftScale: CGFloat = 0.4

    @Environment(CorpusStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme   // live-23 (3) — the hero fade is per appearance (tuner)

    /// Brief BF — the app-wide content face. Grid tiles were `.system(design: .serif)`
    /// (New York) at every text site; each now resolves through the registry via
    /// `tileFont(_:weight:)`, so tiles follow the chosen Font and switch live. The
    /// density-responsive `scaled(...)` sizes and all trailing modifiers are preserved.
    @Environment(\.appBodyFont) private var appFont

    /// Choke point for every grid-tile text site (Brief BF). `.italic()` / `.tracking()`
    /// stay as Text modifiers — only the face + size + weight resolve here.
    private func tileFont(_ size: CGFloat, weight: UIFont.Weight = .regular) -> Font {
        appFont.font(size: size, weight: weight)
    }

    // MARK: - Tuning storage (per-density, live)
    // Mirrors every key declared in TileTuningKey. The panel mutates the
    // same UserDefaults entries → these @AppStorage observers fire → every
    // visible tile re-renders. `tuning(for:)` collapses this set into a
    // single `TileTuningValues` snapshot consumed by the body.

    // Hero
    @AppStorage(TileTuningKey.heroPercent_2col)       private var heroPercent_2col: Double       = TileTuningDefaults.heroPercent_2col
    @AppStorage(TileTuningKey.heroPercent_3col)       private var heroPercent_3col: Double       = TileTuningDefaults.heroPercent_3col
    @AppStorage(TileTuningKey.heroBottomPadding_2col) private var heroBottomPadding_2col: Double = TileTuningDefaults.heroBottomPadding_2col
    @AppStorage(TileTuningKey.heroBottomPadding_3col) private var heroBottomPadding_3col: Double = TileTuningDefaults.heroBottomPadding_3col
    // Title
    @AppStorage(TileTuningKey.titleBaseSize_2col)     private var titleBaseSize_2col: Double     = TileTuningDefaults.titleBaseSize_2col
    @AppStorage(TileTuningKey.titleBaseSize_3col)     private var titleBaseSize_3col: Double     = TileTuningDefaults.titleBaseSize_3col
    @AppStorage(TileTuningKey.titleHPadding_2col)     private var titleHPadding_2col: Double     = TileTuningDefaults.titleHPadding_2col
    @AppStorage(TileTuningKey.titleHPadding_3col)     private var titleHPadding_3col: Double     = TileTuningDefaults.titleHPadding_3col
    @AppStorage(TileTuningKey.titleTracking_2col)     private var titleTracking_2col: Double     = TileTuningDefaults.titleTracking_2col
    @AppStorage(TileTuningKey.titleTracking_3col)     private var titleTracking_3col: Double     = TileTuningDefaults.titleTracking_3col
    @AppStorage(TileTuningKey.titleLineSpacing_2col)  private var titleLineSpacing_2col: Double  = TileTuningDefaults.titleLineSpacing_2col
    @AppStorage(TileTuningKey.titleLineSpacing_3col)  private var titleLineSpacing_3col: Double  = TileTuningDefaults.titleLineSpacing_3col
    @AppStorage(TileTuningKey.titleLineLimit_2col)    private var titleLineLimit_2col: Int       = TileTuningDefaults.titleLineLimit_2col
    @AppStorage(TileTuningKey.titleLineLimit_3col)    private var titleLineLimit_3col: Int       = TileTuningDefaults.titleLineLimit_3col
    @AppStorage(TileTuningKey.titleMinScale_2col)     private var titleMinScale_2col: Double     = TileTuningDefaults.titleMinScale_2col
    @AppStorage(TileTuningKey.titleMinScale_3col)     private var titleMinScale_3col: Double     = TileTuningDefaults.titleMinScale_3col
    @AppStorage(TileTuningKey.titleMaxScale_2col)     private var titleMaxScale_2col: Double     = TileTuningDefaults.titleMaxScale_2col
    @AppStorage(TileTuningKey.titleMaxScale_3col)     private var titleMaxScale_3col: Double     = TileTuningDefaults.titleMaxScale_3col
    @AppStorage(TileTuningKey.titleAnchor_3col)       private var titleAnchorRaw_3col: String    = TileTuningDefaults.titleAnchor_3col
    // Deck (2-col only)
    @AppStorage(TileTuningKey.deckBaseSize_2col)      private var deckBaseSize_2col: Double      = TileTuningDefaults.deckBaseSize_2col
    @AppStorage(TileTuningKey.deckTracking_2col)      private var deckTracking_2col: Double      = TileTuningDefaults.deckTracking_2col
    @AppStorage(TileTuningKey.deckLineSpacing_2col)   private var deckLineSpacing_2col: Double   = TileTuningDefaults.deckLineSpacing_2col
    @AppStorage(TileTuningKey.deckLineLimit_2col)     private var deckLineLimit_2col: Int        = TileTuningDefaults.deckLineLimit_2col
    // Meta (2-col only)
    @AppStorage(TileTuningKey.metaBaseSize_2col)      private var metaBaseSize_2col: Double      = TileTuningDefaults.metaBaseSize_2col
    @AppStorage(TileTuningKey.metaTracking_2col)      private var metaTracking_2col: Double      = TileTuningDefaults.metaTracking_2col
    // Spacing
    @AppStorage(TileTuningKey.spacingDatelineToTitle_2col) private var spacingDatelineToTitle_2col: Double = TileTuningDefaults.spacingDatelineToTitle_2col
    @AppStorage(TileTuningKey.spacingTitleToDeck_2col)     private var spacingTitleToDeck_2col: Double     = TileTuningDefaults.spacingTitleToDeck_2col
    @AppStorage(TileTuningKey.spacingDeckToTags_2col)      private var spacingDeckToTags_2col: Double      = TileTuningDefaults.spacingDeckToTags_2col
    @AppStorage(TileTuningKey.bottomPadding_2col)          private var bottomPadding_2col: Double          = TileTuningDefaults.bottomPadding_2col
    @AppStorage(TileTuningKey.bottomPadding_3col)          private var bottomPadding_3col: Double          = TileTuningDefaults.bottomPadding_3col
    // Hairline
    @AppStorage(TileTuningKey.hairlineOpacity_2col)        private var hairlineOpacity_2col: Double        = TileTuningDefaults.hairlineOpacity_2col
    // Gradient
    @AppStorage(TileTuningKey.gradientCircleScale_2col)    private var gradientCircleScale_2col: Double    = TileTuningDefaults.gradientCircleScale_2col
    @AppStorage(TileTuningKey.gradientCircleScale_3col)    private var gradientCircleScale_3col: Double    = TileTuningDefaults.gradientCircleScale_3col
    @AppStorage(TileTuningKey.gradientBlurScale_2col)      private var gradientBlurScale_2col: Double      = TileTuningDefaults.gradientBlurScale_2col
    @AppStorage(TileTuningKey.gradientBlurScale_3col)      private var gradientBlurScale_3col: Double      = TileTuningDefaults.gradientBlurScale_3col
    @AppStorage(TileTuningKey.gradientOffsetScale_2col)    private var gradientOffsetScale_2col: Double    = TileTuningDefaults.gradientOffsetScale_2col
    @AppStorage(TileTuningKey.gradientOffsetScale_3col)    private var gradientOffsetScale_3col: Double    = TileTuningDefaults.gradientOffsetScale_3col
    @AppStorage(TileTuningKey.gradientVignette_2col)       private var gradientVignette_2col: Double       = TileTuningDefaults.gradientVignette_2col
    @AppStorage(TileTuningKey.gradientVignette_3col)       private var gradientVignette_3col: Double       = TileTuningDefaults.gradientVignette_3col

    private var isEditorial: Bool { columnCount <= 2 }

    /// Per-render snapshot. The 3-col branch leaves deck/meta/spacing slots
    /// populated with their (inert) defaults so we don't need optional
    /// plumbing — the title-only path simply doesn't reference them.
    private var tuning: TileTuningValues {
        if isEditorial {
            return TileTuningValues(
                heroPercent:            CGFloat(heroPercent_2col),
                heroBottomPadding:      CGFloat(heroBottomPadding_2col),
                titleBaseSize:          CGFloat(titleBaseSize_2col),
                titleHPadding:          CGFloat(titleHPadding_2col),
                titleTracking:          CGFloat(titleTracking_2col),
                titleLineSpacing:       CGFloat(titleLineSpacing_2col),
                titleLineLimit:         titleLineLimit_2col,
                titleMinScale:          CGFloat(titleMinScale_2col),
                titleMaxScale:          CGFloat(titleMaxScale_2col),
                titleAnchor:            .top, // unused in 2-col
                deckBaseSize:           CGFloat(deckBaseSize_2col),
                deckTracking:           CGFloat(deckTracking_2col),
                deckLineSpacing:        CGFloat(deckLineSpacing_2col),
                deckLineLimit:          deckLineLimit_2col,
                metaBaseSize:           CGFloat(metaBaseSize_2col),
                metaTracking:           CGFloat(metaTracking_2col),
                spacingDatelineToTitle: CGFloat(spacingDatelineToTitle_2col),
                spacingTitleToDeck:     CGFloat(spacingTitleToDeck_2col),
                spacingDeckToTags:      CGFloat(spacingDeckToTags_2col),
                bottomPadding:          CGFloat(bottomPadding_2col),
                hairlineOpacity:        hairlineOpacity_2col,
                gradientCircleScale:    CGFloat(gradientCircleScale_2col),
                gradientBlurScale:      CGFloat(gradientBlurScale_2col),
                gradientOffsetScale:    CGFloat(gradientOffsetScale_2col),
                gradientVignette:       CGFloat(gradientVignette_2col)
            )
        } else {
            return TileTuningValues(
                heroPercent:            CGFloat(heroPercent_3col),
                heroBottomPadding:      CGFloat(heroBottomPadding_3col),
                titleBaseSize:          CGFloat(titleBaseSize_3col),
                titleHPadding:          CGFloat(titleHPadding_3col),
                titleTracking:          CGFloat(titleTracking_3col),
                titleLineSpacing:       CGFloat(titleLineSpacing_3col),
                titleLineLimit:         titleLineLimit_3col,
                titleMinScale:          CGFloat(titleMinScale_3col),
                titleMaxScale:          CGFloat(titleMaxScale_3col),
                titleAnchor:            TileTitleAnchor(rawValue: titleAnchorRaw_3col) ?? .top,
                deckBaseSize:           CGFloat(TileTuningDefaults.deckBaseSize_2col),
                deckTracking:           CGFloat(TileTuningDefaults.deckTracking_2col),
                deckLineSpacing:        CGFloat(TileTuningDefaults.deckLineSpacing_2col),
                deckLineLimit:          TileTuningDefaults.deckLineLimit_2col,
                metaBaseSize:           CGFloat(TileTuningDefaults.metaBaseSize_2col),
                metaTracking:           CGFloat(TileTuningDefaults.metaTracking_2col),
                spacingDatelineToTitle: CGFloat(TileTuningDefaults.spacingDatelineToTitle_2col),
                spacingTitleToDeck:     CGFloat(TileTuningDefaults.spacingTitleToDeck_2col),
                spacingDeckToTags:      CGFloat(TileTuningDefaults.spacingDeckToTags_2col),
                bottomPadding:          CGFloat(bottomPadding_3col),
                hairlineOpacity:        TileTuningDefaults.hairlineOpacity_2col,
                gradientCircleScale:    CGFloat(gradientCircleScale_3col),
                gradientBlurScale:      CGFloat(gradientBlurScale_3col),
                gradientOffsetScale:    CGFloat(gradientOffsetScale_3col),
                gradientVignette:       CGFloat(gradientVignette_3col)
            )
        }
    }

    /// Reserved top zone for hero-or-gradient. Hero and gradient-only tiles
    /// share one silhouette: text always starts below this height.
    private var heroZoneHeight: CGFloat { cellHeight * zoneFraction }

    /// live-23 (4) — the proposal's 3-col tile without a photo gives its colour zone up to the title (52% → 40%), so a
    /// 3-line title and the icon strip fit; with a photo the zone (and the photo) keep their size and the title gets 2.
    private var zoneFraction: CGFloat {
        if CardContentPresentation.isProposal && !isEditorial && !hasHero { return 0.40 }
        return tuning.heroPercent
    }

    // Adaptive ink palette — trait-dynamic port of NodeCardView's (the tile had
    // copied NodeCardView's OLD static cream, before the card went adaptive). Dark
    // reproduces the shipped warm-cream VERBATIM (byte-identical to Solar Flare);
    // light sources from AppearancePalette.ink (#232A2E) so title/deck/meta/hairline
    // read as DARK type on the gradient's cream lower section (Cucumber Water),
    // matching the single card. Same opacities either way — the flip is coupled
    // plumbing, not a judged knob.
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
    // Full-alpha base; the body multiplies by `t.hairlineOpacity`.
    private static let hairlineColor = ink(creamHair, 1.0)

    // Legibility shadow behind ink. Dark: black (shipped scrim substitute —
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

    // MARK: - Type scaling

    private static let minScale: CGFloat = 0.62

    /// Mirrors `NodeGridView.tileSpacing`. Duplicated rather than threaded
    /// because the tile shouldn't gain an extra plumbing parameter for one
    /// constant.
    private static let gridTileSpacing: CGFloat = 10

    /// 2-col cell width, derived from the current `cellWidth` + `columnCount`
    /// by inverting NodeGridView's sizing math. At `columnCount == 2` this
    /// equals `cellWidth`, so `scaled(_:)` lands exactly on the base sizes.
    private var referenceCellWidth: CGFloat {
        if let designWidth { return designWidth }
        let spacing = Self.gridTileSpacing
        let containerW = cellWidth * CGFloat(columnCount) + spacing * CGFloat(columnCount + 1)
        return (containerW - spacing * 3) / 2
    }

    private func scaled(_ base: CGFloat) -> CGFloat {
        base * max(cellWidth / referenceCellWidth, Self.minScale)
    }

    /// Char-count-driven title boost in [1.0, maxScale]. Short titles get
    /// the full boost; titles past `boostCeiling` chars settle at 1.0. Per
    /// density now — caller passes the active `tuning.titleMaxScale`.
    private func titleScaleFactor(for text: String, maxScale: CGFloat) -> CGFloat {
        let chars = CGFloat(text.count)
        let boostFloor: CGFloat = 12
        let boostCeiling: CGFloat = 40
        let t = max(0, min(1, (chars - boostFloor) / (boostCeiling - boostFloor)))
        return maxScale - (maxScale - 1.0) * t
    }

    private var hasHero: Bool { node.coverImageRelativePath != nil }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        // Anchor the color blobs to the hero zone when no cover exists, so
        // a gradient-only tile and a hero tile share the same silhouette:
        // color form on top, dark text band below. Derived from the
        // current heroPercent + cellHeight — not a separate knob (yet).
        let gradientCenterY: CGFloat = (heroZoneHeight - cellHeight) / 2
        return ZStack {
            #if targetEnvironment(macCatalyst)
            macCardBackground(gradientCenterY: gradientCenterY)   // sweep 2c · 1.1 — a still picture on the Mac (below)
            #else
            if HeroResolver.fill(hasPhoto: hasHero) == .goodFlow {
                // Hero theme fix · 3 — the Hero theme is Good Flow: the card's still (the Mac grid's picture), shared cache
                GoodFlowCardFill(node: node, size: CGSize(width: cellWidth, height: cellHeight), heroFrac: Double(zoneFraction))
            } else {
            NodeGradientLayer(
                node: node,
                circleScale:   tuning.gradientCircleScale,
                blurScale:     tuning.gradientBlurScale,
                offsetScale:   tuning.gradientOffsetScale,
                vignette:      tuning.gradientVignette,   // grid keeps its own per-density vignette
                // Baked glow-parity values (T device-settled 2026-08-16); glow radii only — grid
                // vignette stays per-density above.
                glowStart:     GradientBake.gridGlowStart,
                glowEnd:       GradientBake.gridGlowEnd,
                glowStrength:  GradientBake.gridRadial,
                bloom:         GradientBake.gridBloom,
                centerYOffset: gradientCenterY,
                animated:      animateGradient,
                // Hero tiles pool the gradient at the floor beneath the photo.
                anchor:        .center,
                // Dense tiles now animate (motion is ~free on the GPU) but at
                // slowed drift so small blobs breathe rather than shimmer.
                driftSpeedScale: columnCount >= 3 ? Self.denseGradientDriftScale : 1.0,
                blobExpr: 2,   // grid (addendum D)
                glassSurface: hasHero ? .photoCard : .grid,
                // live-23 (2) — a photo tile's body is the gradient tile's body: same layers, no colour field
                // (was: blobs anchored `.bottom`, pooling colour under the text).
                showsBlobs: !hasHero
            )
            }
            #endif
            if hasHero {
                heroOverlay
            }
            travelingScrim
            identityContent
                #if DEBUG
                .opacity(UserDefaults.standard.bool(forKey: "CardHideText") ? 0 : 1)   // live-26 (3c): backdrop-only stills
                #endif
                // live-28 (A1) — light A / B: the band behind the dateline (under the text, kept in backdrop stills)
                .backgroundPreferenceValue(DatelineRowKey.self) { DatelineBand(anchor: hasHero ? $0 : nil) }
        }
    }

    #if targetEnvironment(macCatalyst)
    // MARK: - Mac card background (sweep 2c · 1.1)

    /// The one seam (`CardFill`): the cell asks what fills its background and draws it; a later look changes the filling,
    /// not the cell. On the Mac a card without a photo is a STILL PICTURE (`MacCardPicture`: Good Flow's still when that
    /// look is chosen, else today's gradient drawn once), so Cards at rest draws nothing. A card with a photo keeps its
    /// body as it was (no colour field: no shader, no timeline). `-MacPerfAB cardshader` (bench) = today's animated field.
    @ViewBuilder
    private func macCardBackground(gradientCenterY: CGFloat) -> some View {
        switch CardFill.mac(hasPhoto: hasHero) {
        case .shader:
            macGradientLayer(gradientCenterY: gradientCenterY, animated: animateGradient)
        case .flat:   // sweep 2c · 1.2 bench (`-MacPerfAB cardflat`): the card's ground, no field
            colorScheme == .dark ? AppearancePalette.mapBackground(dark: true)
                : AppearancePalette.parchmentGround(AppearancePalette.cwParchmentHex, lightness: CardSurfaceResolved.baseLightness)
        case .picture:
            MacCardPicture(
                node: node,
                size: CGSize(width: cellWidth, height: cellHeight),
                heroFrac: Double(zoneFraction),
                today: MacCardPictureToday(
                    tag: node.primaryTag,
                    circleScale: Double(tuning.gradientCircleScale),
                    blurScale: Double(tuning.gradientBlurScale),
                    offsetScale: Double(tuning.gradientOffsetScale),
                    vignette: Double(tuning.gradientVignette),
                    centerYOffset: Double(gradientCenterY),
                    glass: FlutedGlass.shared.active(.grid).map { $0.ribbed ? 1 : 2 } ?? 0
                )
            ) {
                macGradientLayer(gradientCenterY: gradientCenterY, animated: false,
                                 stillPhase: MacCardPictures.stillPhase(for: node))
            }
        }
    }

    /// Today's tile gradient: the same arguments as the iPhone / iPad call in `body`.
    private func macGradientLayer(gradientCenterY: CGFloat, animated: Bool, stillPhase: Double? = nil) -> NodeGradientLayer {
        NodeGradientLayer(
            node: node,
            circleScale:   tuning.gradientCircleScale,
            blurScale:     tuning.gradientBlurScale,
            offsetScale:   tuning.gradientOffsetScale,
            vignette:      tuning.gradientVignette,
            glowStart:     GradientBake.gridGlowStart,
            glowEnd:       GradientBake.gridGlowEnd,
            glowStrength:  GradientBake.gridRadial,
            bloom:         GradientBake.gridBloom,
            centerYOffset: gradientCenterY,
            animated:      animated,
            anchor:        .center,
            driftSpeedScale: columnCount >= 3 ? Self.denseGradientDriftScale : 1.0,
            blobExpr: 2,
            glassSurface: hasHero ? .photoCard : .grid,
            showsBlobs: !hasHero,
            stillPhase: stillPhase
        )
    }
    #endif

    // MARK: - Hero overlay

    private var heroOverlay: some View {
        // live-23 (3) — a longer, eased fade into the tile body (`CardHeroFade`; was linear over the zone's last 22%).
        let fade = CardHeroFade.current(dark: colorScheme == .dark)
        let heroHeight = CardHeroFade.frameHeight(zone: heroZoneHeight, fade)
        return VStack(spacing: 0) {
            GridTileHeroImage(node: node)
                .equatable()
                .frame(width: cellWidth, height: heroHeight)
                .clipped()
                .mask(LinearGradient(stops: CardHeroFade.stops(fade), startPoint: .top, endPoint: .bottom))
            Spacer(minLength: 0)
        }
    }

    // MARK: - Traveling scrim

    private var travelingScrim: some View {
        // Lower clear stop pulled up from 0.80 → 0.55 so the dark band reaches
        // higher behind the bumped-up text.
        LinearGradient(
            stops: [
                .init(color: Self.scrimInk.opacity(0.42), location: 0.0),
                .init(color: Color.clear,                 location: 0.20),
                .init(color: Color.clear,                 location: 0.55),
                .init(color: Self.scrimInk.opacity(0.52), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    // MARK: - Identity content

    @ViewBuilder
    private var identityContent: some View {
        // Text always begins below the reserved hero zone plus the density's
        // air gap (`heroBottomPadding`) so the leading line clears the fade.
        let topInset: CGFloat = heroZoneHeight + tuning.heroBottomPadding

        if CardContentPresentation.isProposal {
            if isEditorial { proposal2col(topInset: topInset) } else { proposal3col(topInset: topInset) }
        } else if isEditorial {
            editorialContent(topInset: topInset)
        } else {
            titleOnlyContent(topInset: topInset)
        }
    }

    // MARK: 2-col editorial composition

    private func editorialContent(topInset: CGFloat) -> some View {
        let category = node.primaryTag
        let titleText = displayTitle
        let showDeck = node.descriptionOnCard && !node.summary.isEmpty
        let tagList = Array(node.tags.prefix(3))
        let t = tuning

        return VStack(alignment: .leading, spacing: 0) {
            // Dateline
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let category {
                    Text(category)
                        .font(tileFont(scaled(t.metaBaseSize)))
                        .italic()
                        .foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(node.relativeTimestamp.uppercased())
                    .font(tileFont(scaled(t.metaBaseSize)))
                    .tracking(t.metaTracking)
                    .foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity))
                    .lineLimit(1)
            }
            .shadow(color: Self.inkShadow.opacity(0.4), radius: 2, x: 0, y: 1)
            .anchorPreference(key: DatelineRowKey.self, value: .bounds) { $0 }   // live-28 (A1): the band behind it

            Rectangle()
                .fill(Self.hairlineColor.opacity(t.hairlineOpacity))
                .frame(height: 0.5)
                .padding(.top, 8)
                .padding(.bottom, t.spacingDatelineToTitle)

            // Title — hyphenated via cached AttributedString so the wrap
            // looks intentional when a line ends mid-word.
            Text(HyphenatedTextCache.attributed(titleText))
                .font(tileFont(scaled(t.titleBaseSize * titleScaleFactor(for: titleText, maxScale: t.titleMaxScale)), weight: .bold))
                .tracking(t.titleTracking)
                .foregroundColor(Self.inkTitle)
                .shadow(color: Self.inkShadow.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineSpacing(t.titleLineSpacing)
                .lineLimit(t.titleLineLimit)
                .minimumScaleFactor(t.titleMinScale)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if showDeck {
                Text(HyphenatedTextCache.attributed(MarkdownPlain.label(node.summary)))
                    .font(tileFont(scaled(t.deckBaseSize)))
                    .italic()
                    .foregroundColor(Self.inkDeck)
                    .shadow(color: Self.inkShadow.opacity(0.4), radius: 2, x: 0, y: 1)
                    .tracking(t.deckTracking)
                    .lineSpacing(t.deckLineSpacing)
                    .lineLimit(t.deckLineLimit)
                    .minimumScaleFactor(t.titleMinScale)
                    .multilineTextAlignment(.leading)
                    .padding(.top, t.spacingTitleToDeck)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Flex slot — pushes tags to the bottom (min gap configurable).
            Spacer(minLength: t.spacingDeckToTags)

            // Tags
            if !tagList.isEmpty {
                Rectangle()
                    .fill(Self.hairlineColor.opacity(t.hairlineOpacity))
                    .frame(height: 0.5)
                    .padding(.bottom, 10)
                Text(tagList.map { $0.uppercased() }.joined(separator: " · "))
                    .font(tileFont(scaled(t.metaBaseSize), weight: .medium))
                    .tracking(t.metaTracking)
                    .foregroundColor(Self.inkMeta)
                    .shadow(color: Self.inkShadow.opacity(0.4), radius: 2, x: 0, y: 1)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, t.titleHPadding)
        .padding(.top, topInset)
        .padding(.bottom, t.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: 3-col+ title-only composition

    private func titleOnlyContent(topInset: CGFloat) -> some View {
        let t = tuning
        // titleAnchor drives Spacer placement within the text zone:
        //   .top    → no leading Spacer, trailing Spacer
        //   .center → Spacer / Title / Spacer
        //   .bottom → leading Spacer, no trailing Spacer
        return VStack(spacing: 0) {
            if t.titleAnchor != .top {
                Spacer(minLength: 0)
            }
            Text(HyphenatedTextCache.attributed(displayTitle))
                .font(tileFont(scaled(t.titleBaseSize * titleScaleFactor(for: displayTitle, maxScale: t.titleMaxScale)), weight: .bold))
                .tracking(t.titleTracking)
                .foregroundColor(Self.inkTitle)
                .shadow(color: Self.inkShadow.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineSpacing(t.titleLineSpacing)
                .lineLimit(t.titleLineLimit)
                .minimumScaleFactor(t.titleMinScale)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if t.titleAnchor != .bottom {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, t.titleHPadding)
        .padding(.top, topInset)
        .padding(.bottom, t.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - live-23 (4) — the card-content proposal

    /// 2-col: dateline · title (2 lines) · summary (2 lines) · the content strip with counts.
    private func proposal2col(topInset: CGFloat) -> some View {
        let t = tuning
        let summary = CardContentSummary.make(node, hasHero: hasHero)
        let showDeck = node.descriptionOnCard && !node.summary.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let category = node.primaryTag {
                    Text(category).font(tileFont(scaled(t.metaBaseSize))).italic().foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(node.relativeTimestamp.uppercased())
                    .font(tileFont(scaled(t.metaBaseSize))).tracking(t.metaTracking).foregroundColor(AppearancePalette.cardDatelineInk(Self.inkMetaOpacity)).lineLimit(1)
            }
            .shadow(color: Self.inkShadow.opacity(0.4), radius: 2, x: 0, y: 1)
            .anchorPreference(key: DatelineRowKey.self, value: .bounds) { $0 }   // live-28 (A1): the band behind it
            Rectangle().fill(Self.hairlineColor.opacity(t.hairlineOpacity)).frame(height: 0.5)
                .padding(.top, 8).padding(.bottom, t.spacingDatelineToTitle)
            Text(HyphenatedTextCache.attributed(displayTitle))
                .font(tileFont(scaled(t.titleBaseSize), weight: .bold))
                .tracking(t.titleTracking)
                .foregroundColor(Self.inkTitle)
                .shadow(color: Self.inkShadow.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showDeck {
                Text(HyphenatedTextCache.attributed(MarkdownPlain.label(node.summary)))
                    .font(tileFont(scaled(t.deckBaseSize))).italic()
                    .foregroundColor(Self.inkDeck)
                    .shadow(color: Self.inkShadow.opacity(0.4), radius: 2, x: 0, y: 1)
                    .lineSpacing(t.deckLineSpacing)
                    .lineLimit(2)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 6)
            if !summary.strip.isEmpty {
                Rectangle().fill(Self.hairlineColor.opacity(t.hairlineOpacity)).frame(height: 0.5).padding(.bottom, 8)
                CardContentStrip(counts: summary.strip, size: scaled(9.5), ink: Self.inkMeta, halo: Self.inkShadow)
            }
        }
        .padding(.horizontal, t.titleHPadding)
        .padding(.top, topInset)
        .padding(.bottom, t.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 3-col: an adaptive title — up to 3 lines without a photo, 2 with one, scaling to 0.85 before it truncates —
    /// and the strip as icons only for the 2–3 most-present types, pinned to the bottom so every tile reads level.
    private func proposal3col(topInset: CGFloat) -> some View {
        let t = tuning
        let summary = CardContentSummary.make(node, hasHero: hasHero)
        let title = displayTitle
        return VStack(alignment: .leading, spacing: 0) {
            Text(HyphenatedTextCache.attributed(title))
                .font(tileFont(scaled(t.titleBaseSize * titleScaleFactor(for: title, maxScale: 1.4)), weight: .bold))
                .tracking(t.titleTracking)
                .foregroundColor(Self.inkTitle)
                .shadow(color: Self.inkShadow.opacity(0.45), radius: 3, x: 0, y: 1)
                .lineLimit(hasHero ? 2 : 3)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 4)
            if !summary.strip.isEmpty {
                CardContentStrip(counts: summary.mostPresent(3), iconsOnly: true, size: 11, ink: Self.inkMeta,
                                 halo: Self.inkShadow)
            }
        }
        .padding(.horizontal, t.titleHPadding)
        .padding(.top, topInset)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Badge manifest
    // Aggregate per-payload-type content counts across all of node.items.
    // Text and rating are excluded by design.

    private struct Badge {
        let glyph: String
        let count: Int
    }

    private var badgeManifest: [Badge] {
        var images = 0
        var links = 0
        var docs = 0
        var audio = 0
        for item in node.items {
            switch item.type {
            case .imageVideo:
                images += item.mediaItems?.count ?? 0
            case .link:
                links += item.linkItems?.count ?? 0
            case .document:
                docs += item.documentItems?.count ?? 0
            case .audio:
                audio += 1
            case .text, .image, .video, .rating, .field, .chats:
                break
            }
        }
        var result: [Badge] = []
        if images > 0 { result.append(Badge(glyph: "photo.stack", count: images)) }
        if links > 0  { result.append(Badge(glyph: "link",        count: links)) }
        if docs > 0   { result.append(Badge(glyph: "doc.text",    count: docs)) }
        if audio > 0  { result.append(Badge(glyph: "waveform",    count: audio)) }
        return result
    }

    // MARK: - Title fallback

    private var displayTitle: String {
        if !node.title.isEmpty { return node.title }
        if let firstText = node.untitledDisplayText { return firstText }   // live-25 (2): plain, never `**`
        return "Untitled"
    }
}

// MARK: - GridTileHeroImage
// Self-contained mirror of NodeCardView.CardHeroImage (which is private
// to that file). Same resolver path — `store.coverImageURL(for:)` — so
// card and tile stay byte-identical on what they resolve.

struct GridTileHeroImage: View, Equatable {   // internal: the Mac Today tiles use it too (batch E3)
    let node: Node

    @Environment(CorpusStore.self) private var store
    @State private var image: UIImage? = nil
    /// Hero theme fix · 5 — the photo's file is on its way (iCloud): the quiet downloading state, not a blank tile.
    @State private var downloading = false
    #if targetEnvironment(macCatalyst)
    /// Sweep 2c · 1.3 speed fix-up — set while a Mac card's face is rendered: a photo not yet decoded is noted there.
    @Environment(\.macCardFaceProbe) private var faceProbe
    #endif

    // `Node.==` is id-only → a heroCrop / cover-path change on the same node
    // wouldn't re-render this child (framing stale until navigating away + back).
    // Diff on exactly what this view renders; the crop re-applies to the cached
    // image with no reload. Mirrors CardHeroImage / RecentNodeRow.
    static func == (l: GridTileHeroImage, r: GridTileHeroImage) -> Bool {
        l.node.id == r.node.id &&
        l.node.coverImageRelativePath == r.node.coverImageRelativePath &&
        l.node.heroCrop == r.node.heroCrop
    }

    /// live-16 — this frame's photo: its own decode, else one already in the shared cache at this size or larger
    /// (scrolling back to a card, or another surface showed it), so a recycled card never blinks empty.
    private var shown: UIImage? {
        image ?? heldForFace ?? DisplayImageCache.coverKey(node).flatMap { DisplayImageCache.shared.image(path: $0, atLeast: DisplaySize.tile) }
    }

    /// Library presence — in a Mac card face's render: the photo its last load fetched (held by the face's job, so the
    /// shared cache can't have let it go since).
    private var heldForFace: UIImage? {
        #if targetEnvironment(macCatalyst)
        guard let probe = faceProbe, let key = DisplayImageCache.coverKey(node) else { return nil }
        return probe.held.photos[key]
        #else
        return nil
        #endif
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        #if targetEnvironment(macCatalyst)
        let _ = noteMissing()
        let _ = notePhotoState()
        #elseif DEBUG
        let _ = PhonePresenceCheck.note(node.id, shown != nil ? "photo" : downloading ? "cloud" : "nothing")
        #endif
        Group {
            if let image = shown {
                // #7 — apply the node's hero crop so the tile framing matches
                // the detail banner. Fast path (no GeometryReader) when there's
                // no non-zero crop — the common case across a scrolling grid.
                if node.heroCrop?.fit == .fullHeight {
                    // BUG 24 — whole image letterboxed inside the FIXED tile zone;
                    // the tile's gradient shows through the bars. Tiles never grow.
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
            } else if faceWaiting {
                CoverDownloadingMark(still: true)   // a Mac card face drawn while the file is on its way
            } else {
                Color.clear
            }
        }
        #if DEBUG && !targetEnvironment(macCatalyst)
        .onDisappear { PhonePresenceCheck.gone(node.id) }
        #endif
        .task(id: node.coverImageRelativePath) {
            image = nil
            guard node.coverImageRelativePath != nil,
                  let url = await store.coverImageURL(for: node) else { return }
            // live-16 — decoded at display size through the ONE shared cache (was the full original via
            // `UIImage(data:)`); the detail hero opened from this card renders this decode on its first frame.
            guard let key = DisplayImageCache.coverKey(node) else { return }
            // Hero theme fix · 5 — a file not downloaded yet is asked for now and decoded when it arrives.
            let decoded = await DisplayImageCache.shared.loadWhenReady(path: key, url: url, pixels: DisplaySize.tile) { downloading = $0 }
            if let decoded { image = decoded }
        }
    }

    /// Hero theme fix · 5 — a Mac card face (a picture, no `.task`) of a photo whose file is on its way.
    private var faceWaiting: Bool {
        #if targetEnvironment(macCatalyst)
        guard faceProbe != nil, let key = DisplayImageCache.coverKey(node) else { return false }
        return MediaArrivals.shared.isWaiting(key: key)
        #else
        return false
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Library presence — a face render records what this photo area holds (the presence self-test counts it per card).
    private func notePhotoState() {
        guard let probe = faceProbe else { return }
        probe.photo = shown != nil ? .photo : (downloading || faceWaiting) ? .cloud : .nothing
    }

    /// A face render (the probe set) before this photo is decoded: note how to decode it (the `.task` below, once).
    private func noteMissing() {
        guard let probe = faceProbe, image == nil, shown == nil, node.coverImageRelativePath != nil else { return }
        // Hero theme fix · 5 — its file is on its way: the face is drawn as it is (the downloading state) and drawn again
        // when the file arrives (the watch below), instead of three tries and a photo-less face kept for ever.
        // (Another surface may be the one waiting — a List row, the Librarian — so the face registers its own watch too.)
        let store = self.store, node = self.node
        if faceWaiting {
            Task { if let url = await store.coverImageURL(for: node) { Self.watchForFace(url, node: node, onlyIfAway: false) } }
            return
        }
        let held = probe.held
        probe.loads.append {
            guard let url = await store.coverImageURL(for: node), let key = DisplayImageCache.coverKey(node) else { return }
            if let image = await DisplayImageCache.shared.load(path: key, url: url, pixels: DisplaySize.tile) {
                held.photos[key] = image   // library presence: kept for the face's next render
            } else {
                Self.watchForFace(url, node: node, onlyIfAway: true)
            }
        }
    }
    #endif

    #if targetEnvironment(macCatalyst)
    /// Hero theme fix · 5 — the face is drawn again when the file arrives. Off the main thread (a file probe and the iCloud
    /// request). `onlyIfAway`: only a file that isn't readable now (one readable but undecodable would call back at once).
    nonisolated private static func watchForFace(_ url: URL, node: Node, onlyIfAway: Bool) {
        guard let key = DisplayImageCache.coverKey(node) else { return }
        let id = node.id
        Task.detached(priority: .utility) {
            if onlyIfAway, MediaArrivals.readable(url) { return }
            MediaArrivals.shared.watch(url, key: "face:\(id)", cacheKey: key) {
                Task { @MainActor in MacCardFaces.shared.refresh(id) }
            }
        }
    }
    #endif

    /// #7 — cover cropped by the node's hero offset (mirror of
    /// `CardHeroImage.croppedFill`; shared math in `HeroCrop.clampedPointOffset`).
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

// MARK: - HyphenatedTextCache
// Process-wide memo of the AttributedString produced for each source
// string. Hyphenation via Unicode soft hyphens (U+00AD) inserted at
// OS-computed hyphenation points; SwiftUI Text honors them at wrap time.
// Per-render computation across a scrolling LazyVGrid of 30–50 tiles is
// measurable; this cache makes each unique title cost a one-time hit,
// then reads are dictionary lookups.
//
// Cache is unbounded — typical AirPad corpora are a few thousand nodes,
// so worst-case footprint is bounded and small. MainActor-isolated since
// SwiftUI bodies run on the main actor; no locking needed.

@MainActor
enum HyphenatedTextCache {
    private static var cache: [String: AttributedString] = [:]

    static func attributed(_ source: String) -> AttributedString {
        if let cached = cache[source] { return cached }
        let value = make(source)
        cache[source] = value
        return value
    }

    private static func make(_ source: String) -> AttributedString {
        AttributedString(insertingSoftHyphens(source))
    }

    private static func insertingSoftHyphens(_ source: String) -> String {
        guard !source.isEmpty else { return source }
        let locale: CFLocale = CFLocaleCopyCurrent()
        guard CFStringIsHyphenationAvailableForLocale(locale) else { return source }

        // Only hyphenate words at/above this length. Short words wrap fine
        // at spaces; hyphenating them produces awkward breaks like
        // "Dream Jour-nal" when "Dream" / "Journal" would be cleaner.
        let minHyphenatedLength = 10

        // Split into alternating whitespace/word runs, preserving exact
        // whitespace so re-joining is lossless.
        var runs: [Substring] = []
        var startIdx = source.startIndex
        var prevWS = source.first?.isWhitespace ?? false
        for idx in source.indices {
            let isWS = source[idx].isWhitespace
            if isWS != prevWS {
                runs.append(source[startIdx..<idx])
                startIdx = idx
                prevWS = isWS
            }
        }
        runs.append(source[startIdx...])

        return runs.map { run -> String in
            guard let first = run.first, !first.isWhitespace,
                  run.count >= minHyphenatedLength else {
                return String(run)
            }
            return hyphenateWord(String(run), locale: locale)
        }.joined()
    }

    /// Position-walking soft-hyphen insertion for a single word. Called
    /// only for words at/above `minHyphenatedLength`; short words flow
    /// through `insertingSoftHyphens` unchanged.
    private static func hyphenateWord(_ word: String, locale: CFLocale) -> String {
        let cf = word as CFString
        let length = CFStringGetLength(cf)
        guard length > 1 else { return word }
        let range = CFRange(location: 0, length: length)

        var positions: [Int] = []
        var pivot = length - 1
        while pivot > 0 {
            let loc = CFStringGetHyphenationLocationBeforeIndex(cf, pivot, range, 0, locale, nil)
            if loc == kCFNotFound || loc <= 0 || loc >= pivot { break }
            positions.append(loc)
            pivot = loc
        }
        guard !positions.isEmpty else { return word }

        var result = word
        for cfIndex in positions {
            guard
                let utf16Idx = result.utf16.index(result.utf16.startIndex,
                                                  offsetBy: cfIndex,
                                                  limitedBy: result.utf16.endIndex),
                let stringIdx = String.Index(utf16Idx, within: result)
            else { continue }
            result.insert("\u{00AD}", at: stringIdx)
        }
        return result
    }
}

#if DEBUG && !targetEnvironment(macCatalyst)
/// Library presence (2026-12-16) — `-PhonePresenceCheck` (iPhone / iPad Simulator, a seeded test library:
/// `-UITestLibraryFresh -UITestSeedPerfLibrary`): the iPhone side of the Mac's `-MacCardPresenceSelfTest`. One collection of
/// 24 photo entries (20 with a 4032 × 3024 cover only), half of them journal days; its Cards and the journal's, and at
/// 0.5 s, 2 s and 10 s counts each mounted photo card: its photo, the cloud, or nothing. FAIL on nothing at 2 s or later.
@MainActor
enum PhonePresenceCheck {
    private static var mounted: [String: String] = [:]   // card id → photo / cloud / nothing
    static func note(_ id: String, _ state: String) { mounted[id] = state }
    static func gone(_ id: String) { mounted[id] = nil }

    static func run(store: CorpusStore, router: AppRouter) async -> String {
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        for _ in 0..<240 where store.nodes.count < 10 { await settle(0.5) }
        await settle(1.0)
        let c = await store.createCollection(name: "Presence dense")
        for node in store.nodes.filter({ $0.coverImageRelativePath != nil }).prefix(4) {
            var m = node; m.collectionIDs.append(c.id); await store.updateNode(m)
        }
        for (k, node) in store.nodes.filter({ $0.coverImageRelativePath == nil && !$0.isMeta }).prefix(20).enumerated() {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("presence-cover-\(k).jpg")
            var g = UInt64(k + 1) &* 0x9E3779B97F4A7C15
            func r() -> CGFloat { g = g &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((g >> 33) % 1000) / 1000 }
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let img = UIGraphicsImageRenderer(size: CGSize(width: 4032, height: 3024), format: f).image { ctx in
                for _ in 0..<40 {
                    UIColor(hue: r(), saturation: 0.5 + r() / 2, brightness: 0.4 + r() / 2, alpha: 1).setFill()
                    ctx.fill(CGRect(x: r() * 4032, y: r() * 3024, width: 200 + r() * 1800, height: 200 + r() * 1400))
                }
            }
            try? img.jpegData(compressionQuality: 0.9)?.write(to: tmp)
            await store.setCoverImageFromTempFile(sourceURL: tmp, fileExtension: "jpg", nodeID: node.id)
            if var m = store.nodes.first(where: { $0.id == node.id }) {
                m.collectionIDs.append(c.id)
                if k % 2 == 0 { m.journalDate = m.createdAt }
                await store.updateNode(m)
            }
        }
        await settle(1.0)
        var rows: [String] = [], fails = 0
        for (label, id) in [("dense", c.id), ("journal", NodeCollection.journalID)] {
            var fs = store.filterState(for: .collection(id)); fs.viewMode = .grid; store.setFilterState(fs, for: .collection(id))
            router.entryMode = .collectionCanvas(id: id)
            var line = label, t = 0.0
            for at in [0.5, 2.0, 10.0] {
                await settle(at - t); t = at
                let v = Array(mounted.values)
                let photo = v.filter { $0 == "photo" }.count, cloud = v.filter { $0 == "cloud" }.count
                let nothing = v.filter { $0 == "nothing" }.count
                line += " · \(at)s photo \(photo) cloud \(cloud) nothing \(nothing)"
                if at >= 2 && nothing > 0 { fails += 1; line += " ✗" }
            }
            rows.append((line.contains("✗") ? "FAIL " : "PASS ") + line)
            router.entryMode = .recents; await settle(1.0)
        }
        return "[PhonePresenceCheck] \(fails == 0 ? "PASS" : "FAIL") — \(rows.count - rows.filter { $0.hasPrefix("FAIL") }.count)/\(rows.count)\n" + rows.joined(separator: "\n")
    }
}
#endif
