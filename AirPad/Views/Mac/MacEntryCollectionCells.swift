import SwiftUI
import UIKit

// Sweep 2c · 1.3 — the cells of `MacEntryCollection` (MacEntryCollection.swift). Stage 1: the card.
// TODO(sweep 2c · 1.3 stages 2 / 3) — the List row cell and the Recents row cell join this file.

#if targetEnvironment(macCatalyst)

/// One card. The SwiftUI card's content view is placed by hand (not the cell's `contentConfiguration` slot) so a width
/// change can keep the card it has, at the size it was laid out at, under a transform until the width settles (the 2b
/// spike's arm B, "scale"). The hover wash is a plain view over the card (parity C19), not SwiftUI state.
final class MacEntryCardCell: UICollectionViewCell {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    private(set) var node: Node?
    private var host: (UIView & UIContentView)?
    private(set) var rendered: CGSize = .zero
    private var nodeDirty = true
    private var stateDirty = false
    private var onScreen = true
    private let wash = UIView()

    /// Parity C19 — ink at 5 %, 14 pt continuous corners.
    private static let washColour = UIColor { tc in UIColor(AppearancePalette.ink).resolvedColor(with: tc).withAlphaComponent(0.05) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wash.isUserInteractionEnabled = false
        wash.backgroundColor = Self.washColour
        wash.layer.cornerRadius = 14
        wash.layer.cornerCurve = .continuous
        wash.alpha = 0
        contentView.addSubview(wash)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The card view inside (for the self-test: its size and transform).
    var cardView: UIView? { host }

    func show(_ n: Node) {
        node = n
        nodeDirty = true
        setNeedsLayout()
    }
    func markDirty() { stateDirty = true; setNeedsLayout() }
    func setOnScreen(_ on: Bool) {
        guard on != onScreen else { return }
        onScreen = on
        markDirty()
    }

    /// The wash on / off: 0.12 s ease-out (parity C19), or at once (a cell being configured).
    func setHover(_ on: Bool, animated: Bool) {
        let a: CGFloat = on ? 1 : 0
        guard wash.alpha != a else { return }
        if animated {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) { self.wash.alpha = a }
        } else {
            wash.layer.removeAllAnimations()
            wash.alpha = a
        }
    }
    var hoverShown: Bool { wash.alpha > 0.5 }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        wash.frame = contentView.bounds
        guard node != nil, size.width > 1, size.height > 1 else { return }
        if (coordinator?.scaling ?? false) && !nodeDirty && rendered != .zero {
            // Scale, then settle: keep the card laid out at `rendered`, scaled to the cell.
            if stateDirty { render(rendered) }
            guard let host else { return }
            host.transform = .identity
            host.bounds = CGRect(origin: .zero, size: rendered)
            host.center = CGPoint(x: size.width / 2, y: size.height / 2)
            host.transform = CGAffineTransform(scaleX: size.width / rendered.width, y: size.height / rendered.height)
        } else {
            if nodeDirty || stateDirty || rendered != size { render(size) }
            guard let host else { return }
            host.transform = .identity
            host.frame = CGRect(origin: .zero, size: size)
        }
    }

    private func render(_ size: CGSize) {
        guard let node, let coordinator, let store = coordinator.store,
              let router = coordinator.router, let selection = coordinator.selection else { return }
        Perf.interval("entryCollection.cell") {
            let config = UIHostingConfiguration {
                MacEntryCardContent(node: node, size: size, onScreen: onScreen)
                    .environment(store)
                    .environment(router)
                    .environment(selection)
                    .environment(\.appBodyFont, coordinator.appFont)
            }
            .margins(.all, 0)
            if let host {
                host.configuration = config
            } else {
                let v = config.makeContentView()
                v.isUserInteractionEnabled = false   // the collection view takes the clicks; nothing in the card is hit-tested (C17)
                contentView.insertSubview(v, belowSubview: wash)
                host = v
            }
        }
        rendered = size
        nodeDirty = false
        stateDirty = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        nodeDirty = true
        setHover(false, animated: false)
    }
}

/// The cell's SwiftUI: today's card and its grid dressing exactly as `NodeGridView.gridContent` draws it (parity C10–C13):
/// the editorial card at the 205 pt design width scaled to the cell, the 14 pt clip, selection badge, sheen, lift
/// shadow, rim, emboss; then the focus glow (C24). Selection and the focus glow are read here from `SelectionService` /
/// `AppRouter`, so only the cards whose look depends on a change redraw.
private struct MacEntryCardContent: View {
    let node: Node
    let size: CGSize
    let onScreen: Bool
    @Environment(CorpusStore.self) private var store
    @Environment(SelectionService.self) private var selection
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = Perf.body(Self.self)
        let dark = colorScheme == .dark
        let shadowScale = min(size.width / 360, 1)
        NodeGridTile(
            node: node,
            cellWidth: size.width,
            cellHeight: size.height,
            animateGradient: !perfAB("cardstatic"),
            columnCount: 2,
            designWidth: NodeGridView.macCardDesignWidth
        )
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .selectionHighlight(isSelecting: selection.isActive, isPicked: selection.isSelected(node.id), cornerRadius: 14)
        // C12 — a card's shader (photo cards / bench) is paused off screen, under an open entry, or with the app inactive.
        .environment(\.blobFieldPaused, !(onScreen && !store.isInDetailView && phase == .active))
        .allowsHitTesting(false)
        .overlay(NodeGridView.tileSheen)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: AppearancePalette.cardShadow,
                radius: CardSurfaceResolved.shadowRadius(dark: dark) * shadowScale,
                x: 0,
                y: CardSurfaceResolved.shadowY(dark: dark) * shadowScale)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(CardSurfaceResolved.rimGradient(dark: dark), lineWidth: CardSurfaceResolved.rimWidth(dark: dark))
                .allowsHitTesting(false)
        )
        .overlay(CardEmbossOverlay(cornerRadius: 14))
        .focusHighlight(nodeID: node.id, cornerRadius: 14)
        // S11 / §E — one tile per entry, findable by id; its children stay reachable.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cardTile-\(node.id)")
    }
}

#endif
