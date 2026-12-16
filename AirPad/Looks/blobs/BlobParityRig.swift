// Blob pilot (2026-12-16) · DEBUG parity rig: each Today blob frame drawn by the OLD SwiftUI field (left) and the shared
// shader (right), the same call-site arguments, nothing on top. `-BlobParity` (+ `-BlobParityPage 0|1`,
// `-BlobParityEntry <n>`: the n-th entry without a photo; `-BlobParityEngine old|new` draws one engine in both columns).
// The looks guard (scripts/looks/guard.sh) shoots it.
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
            if i < nodes.count {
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
#endif
