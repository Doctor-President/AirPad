// Blob pilot (2026-12-16) · DEBUG parity rig: each Today blob frame drawn by the OLD SwiftUI field (left) and the shared
// shader (right), the same call-site arguments, nothing on top. `-BlobParity` (+ `-BlobParityPage 0|1`,
// `-BlobParityEntry <n>`: the n-th entry without a photo; `-BlobParityEngine old|new` draws one engine in both columns).
// The looks guard (scripts/looks/guard.sh) shoots it. Page 3 (List thumb rim, 2026-12-17): Good Flow's cells (no old engine:
// the same picture in both columns), from the bench entries' fixed signals so the cells don't move with the clock or the
// library: the Mac List's thumbnail as its row draws it (40 pt, 7 pt corners) and a Cards tile (the shared card picture).
#if DEBUG
import SwiftUI

struct BlobParityRig: View {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-BlobParity") }
    @Environment(CorpusStore.self) private var store

    private struct Cell {
        let name: String
        let size: CGSize
        let make: (Node, Bool) -> NodeGradientLayer
    }

    private var page: Int { UserDefaults.standard.integer(forKey: "BlobParityPage") }
    private var forced: Bool? {
        switch UserDefaults.standard.string(forKey: "BlobParityEngine") { case "old": return false; case "new": return true; default: return nil }
    }

    private var cells: [Cell] {
        let card: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, vignette: GradientBake.cardVignette, glowStart: GradientBake.cardGlowStart,
                              glowEnd: GradientBake.cardGlowEnd, glowStrength: GradientBake.cardRadial, bloom: GradientBake.cardBloom,
                              centerYOffset: -60, undulation: GradientBake.cardAmplitude, warpScale: GradientBake.cardScale,
                              anchor: .center, blobExpr: 1, glassSurface: .carousel, engineOverride: e)
        }
        let grid: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, circleScale: 0.64, blurScale: 0.5, offsetScale: 0.7, vignette: 0.62,
                              glowStart: GradientBake.gridGlowStart, glowEnd: GradientBake.gridGlowEnd, glowStrength: GradientBake.gridRadial,
                              bloom: GradientBake.gridBloom, centerYOffset: -45, anchor: .center, blobExpr: 2, glassSurface: .grid,
                              engineOverride: e)
        }
        let vertical: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, vignette: GradientBake.cardVignette, glowStart: GradientBake.cardGlowStart,
                              glowEnd: GradientBake.cardGlowEnd, glowStrength: GradientBake.cardRadial, bloom: GradientBake.cardBloom,
                              undulation: GradientBake.cardAmplitude, warpScale: GradientBake.cardScale, blobExpr: 0,
                              blobDistribution: .init(columnFrac: CGFloat(HeroLeftDial.widthDefault), blobScale: CGFloat(HeroLeftDial.blobScaleDefault),
                                                      verticalSpread: CGFloat(HeroLeftDial.vSpreadDefault), horizontalOffset: CGFloat(HeroLeftDial.hOffsetDefault),
                                                      overlap: CGFloat(HeroLeftDial.overlapDefault)),
                              glassSurface: .list, engineOverride: e)
        }
        let entry: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, circleScale: GradientBake.bandCircle, vignette: GradientBake.bandVignette,
                              glowStart: GradientBake.bandGlowStart, glowEnd: GradientBake.bandGlowEnd, glowStrength: GradientBake.bandRadial,
                              bloom: GradientBake.bandBloom, undulation: GradientBake.bandAmplitude, warpScale: GradientBake.bandScale,
                              blobExpr: 3, glassSurface: .entry, engineOverride: e)
        }
        let quick: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, circleScale: 1.3, undulation: 1.0, blobSet: .hero, glassSurface: .entry, engineOverride: e)
        }
        let thumb: (Node, Bool) -> NodeGradientLayer = { n, e in
            NodeGradientLayer(node: n, vignette: GradientBake.cardVignette, glowStart: GradientBake.cardGlowStart,
                              glowEnd: GradientBake.cardGlowEnd, glowStrength: GradientBake.cardRadial, bloom: GradientBake.cardBloom,
                              undulation: GradientBake.cardAmplitude, warpScale: GradientBake.cardScale, animated: false,
                              anchor: .center, blobExpr: 1, glassSurface: nil, showsBlobs: true, engineOverride: e)
        }
        let tile: (Node, Bool) -> NodeGradientLayer = { n, e in NodeGradientLayer(node: n, animated: false, engineOverride: e) }
        if page == 2 {   // the dark glow / vignette alone (no lobes): the ground through the old SwiftUI layers
            let bare: (Node, Bool) -> NodeGradientLayer = { n, e in NodeGradientLayer(node: n, animated: false, showsBlobs: false, engineOverride: e) }
            let band: (Node, Bool) -> NodeGradientLayer = { n, e in
                NodeGradientLayer(node: n, circleScale: GradientBake.bandCircle, vignette: GradientBake.bandVignette,
                                  glowStart: GradientBake.bandGlowStart, glowEnd: GradientBake.bandGlowEnd, glowStrength: GradientBake.bandRadial,
                                  bloom: 0, undulation: GradientBake.bandAmplitude, warpScale: GradientBake.bandScale, animated: false,
                                  blobExpr: 3, glassSurface: nil, showsBlobs: false, engineOverride: e)
            }
            let pinned: (Node, Bool) -> NodeGradientLayer = { n, e in   // BandGradientCollapsed's layer (before its blur)
                NodeGradientLayer(node: n, circleScale: GradientBake.bandCircle, vignette: 0, glowStart: GradientBake.bandGlowStart,
                                  glowEnd: GradientBake.bandGlowEnd, glowStrength: GradientBake.bandRadial, bloom: GradientBake.bandBloom,
                                  undulation: GradientBake.bandAmplitude, warpScale: GradientBake.bandScale, animated: false, engineOverride: e)
            }
            return [Cell(name: "glowTile", size: CGSize(width: 200, height: 200), make: bare),
                    Cell(name: "glowBand", size: CGSize(width: 200, height: 200), make: band),
                    Cell(name: "pinnedBand", size: CGSize(width: 205, height: 90), make: pinned)]
        }
        if page == 0 {
            return [Cell(name: "carousel", size: CGSize(width: 190, height: 260), make: card),
                    Cell(name: "grid2", size: CGSize(width: 150, height: 205), make: grid),
                    Cell(name: "vertical", size: CGSize(width: 200, height: 130), make: vertical)]
        }
        return [Cell(name: "entry", size: CGSize(width: 205, height: 150), make: entry),
                Cell(name: "quickCapture", size: CGSize(width: 205, height: 150), make: quick),
                Cell(name: "listThumb", size: CGSize(width: 64, height: 64), make: thumb),
                Cell(name: "tile", size: CGSize(width: 160, height: 100), make: tile)]
    }

    var body: some View {
        let nodes = store.nodes.filter { $0.coverImageRelativePath == nil }
        let i = UserDefaults.standard.integer(forKey: "BlobParityEntry")
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if page == 3 {
                GoodFlowGuardCells(entry: i)   // List thumb rim (2026-12-17): Good Flow's cells, the same picture in both columns
            } else if i < nodes.count {
                VStack(spacing: 14) {
                    ForEach(cells, id: \.name) { c in
                        HStack(spacing: 12) {
                            c.make(nodes[i], forced ?? false).frame(width: c.size.width, height: c.size.height).clipped()
                            c.make(nodes[i], forced ?? true).frame(width: c.size.width, height: c.size.height).clipped()
                        }
                        .accessibilityIdentifier("blobParity.\(c.name)")
                    }
                }
                .padding(.top, 70)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The looks guard's Good Flow cells: the views' own drawing (`GoodFlowCardStill` + the shared still cache) of the pictures their
/// surfaces ask for (`GoodFlowCardPicture.thumbnailSpec`, `GoodFlowCardFill.spec`), for bench entry `entry % 6`.
/// `-GoodFlowThumbGlass YES` (the guard's positive control) puts the glass back on the thumbnail: the band the 12-17 fix removed.
private struct GoodFlowGuardCells: View {
    let entry: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var env

    private func picture(_ spec: GoodFlowPictureSpec, _ size: CGSize, id: String) -> MapFocalPicture {
        let sc = GoodFlowCardPicture.stillScale(Double(displayScale))
        return MapFocalPicture(id: id, key: GoodFlowStillCache.Key(spec: spec, wPx: Int((size.width * sc).rounded()), hPx: Int((size.height * sc).rounded())), scale: sc)
    }

    var body: some View {
        let dark = scheme == .dark
        let sig = GoodFlowSelfTest.bench[entry % GoodFlowSelfTest.bench.count].1
        let thumbSpec = GoodFlowCardPicture.thumbnailSpec(signals: sig, dark: dark)
        let thumbSize = CGSize(width: 40, height: 40), cardSize = CGSize(width: 150, height: 205)
        let ground = GoodFlowCardFill.ground(dark: dark)
        let cardSpec = GoodFlowCardFill.spec(signals: sig, dark: dark, page: ground.goodFlowSRGB(in: env), heroFrac: 0.6, cornerPt: 14)
        let thumb = picture(thumbSpec, thumbSize, id: "gfGuard.thumb")
        let card = picture(cardSpec, cardSize, id: "gfGuard.card")
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { _ in
                    ZStack {   // MacListRow's thumbnail: the ink wash, the picture, 7 pt continuous corners
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(AppearancePalette.ink.opacity(0.07))
                        GoodFlowCardStill(picture: thumb, cancelKept: true)
                    }
                    .frame(width: thumbSize.width, height: thumbSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .accessibilityIdentifier("blobParity.gfListThumb")
            HStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { _ in
                    ZStack { ground; GoodFlowCardStill(picture: card, cancelKept: true) }
                        .frame(width: cardSize.width, height: cardSize.height)
                }
            }
            .accessibilityIdentifier("blobParity.gfCard")
        }
        .padding(.top, 70)
    }
}
#endif
