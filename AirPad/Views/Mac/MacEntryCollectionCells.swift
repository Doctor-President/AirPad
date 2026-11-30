import SwiftUI
import UIKit

// Sweep 2c · 1.3 — the cells of `MacEntryCollection` (MacEntryCollection.swift): the card (stage 1), the List row and
// the Recents row, the Recents eyebrow (a header view) and the two panels (section background decorations) (stage 2).

#if targetEnvironment(macCatalyst)

/// A cell that draws the hover wash (the coordinator's one hover recogniser picks it) and, 1.4, the keyboard cursor.
@MainActor protocol MacEntryHoverCell: UICollectionViewCell {
    func setHover(_ on: Bool, animated: Bool)
    var hoverShown: Bool { get }
    func setCursor(_ on: Bool)
    var cursorOn: Bool { get }
}

/// Ink at `alpha`, resolved per appearance.
private func inkColour(_ alpha: CGFloat) -> UIColor {
    UIColor { tc in UIColor(AppearancePalette.ink).resolvedColor(with: tc).withAlphaComponent(alpha) }
}

/// The wash's fade: 0.12 s ease-out (parity C19 / L13 / R10, S12), or at once.
@MainActor private func fade(_ v: UIView, to a: CGFloat, animated: Bool) {
    guard v.alpha != a else { return }
    if animated {
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) { v.alpha = a }
    } else {
        v.layer.removeAllAnimations()
        v.alpha = a
    }
}

/// A card's play state (1.3 fix-up 7, parity C12): its photo-card shader runs only while the cell has been displayed
/// (`willDisplay`, not merely prepared) AND the place is showing (no entry open, the app active, the view in a window —
/// the coordinator's signal, not `\.scenePhase` read inside a hosting view). Read by one small view only
/// (`MacCardPlayGate`), so a flip re-evaluates the environment, not the card. `activate` = the accessibility "Open".
@MainActor @Observable final class MacCardPlay {
    var paused = true
    /// Sweep 2c · 1.5 — the hovered card comes alive (the coordinator picks at most one: `aliveID`).
    var alive = false
    @ObservationIgnored var activate: () -> Void = {}
}

/// Sets the card's shader pause from its play state (the only reader of `paused`).
private struct MacCardPlayGate<Content: View>: View {
    let play: MacCardPlay
    let content: Content
    var body: some View {
        content.environment(\.blobFieldPaused, play.paused).environment(\.macCardAlive, play.alive && !play.paused)
    }
}

/// One card. The SwiftUI card's content view is placed by hand (not the cell's `contentConfiguration` slot) so a width
/// change can keep the card it has, at the size it was laid out at, under a transform until the width settles (the 2b
/// spike's arm B, "scale"). The hover wash is a plain view over the card (parity C19), not SwiftUI state.
final class MacEntryCardCell: UICollectionViewCell, MacEntryHoverCell {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    private(set) var node: Node?
    private var host: (UIView & UIContentView)?
    private(set) var rendered: CGSize = .zero
    private var nodeDirty = true
    /// Displayed (`willDisplay` … `didEndDisplaying`). A cell prepared ahead (prefetch) starts NOT on screen (C12).
    private(set) var onScreen = false
    /// The coordinator's "place showing" (no entry open, the app active, in a window).
    private var placeShowing = false
    let play = MacCardPlay()
    private let wash = UIView()
    /// 1.4 — the keyboard cursor: a 2 pt ring of ink 55 %, 3 pt outside the card (a shape, not a colour: T is colourblind).
    private let ring = UIView()
    private(set) var cursorOn = false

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
        ring.isUserInteractionEnabled = false
        ring.layer.cornerRadius = 17
        ring.layer.cornerCurve = .continuous
        ring.layer.borderWidth = 2
        ring.isHidden = true
        contentView.addSubview(ring)
        play.activate = { [weak self] in
            guard let self, let node = self.node else { return }
            self.coordinator?.activate(node)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The card view inside (for the self-test: its size and transform).
    var cardView: UIView? { host }

    func show(_ n: Node) {
        node = n
        nodeDirty = true
        setNeedsLayout()
    }
    /// C12 — no reconfigure: only the gate's environment changes.
    func setOnScreen(_ on: Bool) { onScreen = on; updatePlay() }
    /// Sweep 2c · 1.5 — this card's field runs (the coordinator's one hovered card); its picture hands back a still when off.
    func setAlive(_ on: Bool) { if play.alive != on { play.alive = on } }
    var isAlive: Bool { play.alive && !play.paused }
    func setPlaceShowing(_ on: Bool) { placeShowing = on; updatePlay() }
    private func updatePlay() {
        let p = !(onScreen && placeShowing)
        if play.paused != p { play.paused = p }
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

    func setCursor(_ on: Bool) {
        cursorOn = on
        ring.isHidden = !on
        if on { ring.layer.borderColor = UIColor(AppearancePalette.ink).resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor }
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if cursorOn { setCursor(true) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        wash.frame = contentView.bounds
        ring.frame = contentView.bounds.insetBy(dx: -3, dy: -3)
        guard node != nil, size.width > 1, size.height > 1 else { return }
        if (coordinator?.scaling ?? false) && !nodeDirty && rendered != .zero {
            // Scale, then settle: keep the card laid out at `rendered`, scaled to the cell.
            guard let host else { return }
            host.transform = .identity
            host.bounds = CGRect(origin: .zero, size: rendered)
            host.center = CGPoint(x: size.width / 2, y: size.height / 2)
            host.transform = CGAffineTransform(scaleX: size.width / rendered.width, y: size.height / rendered.height)
        } else {
            if nodeDirty || rendered != size { render(size) }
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
                MacCardPlayGate(play: play, content: MacEntryCardContent(node: node, size: size, play: play)
                    .environment(store)
                    .environment(router)
                    .environment(selection)
                    .environment(\.appBodyFont, coordinator.appFont))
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
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        nodeDirty = true
        setOnScreen(false)
        setAlive(false)
        setHover(false, animated: false)
        setCursor(false)
    }
}

/// The cell's SwiftUI: today's card and its grid dressing exactly as `NodeGridView.gridContent` draws it (parity C10–C13):
/// the editorial card at the 205 pt design width scaled to the cell, the 14 pt clip, selection badge, sheen, lift
/// shadow, rim, emboss; then the focus glow (C24). Selection and the focus glow are read here from `SelectionService` /
/// `AppRouter`, so only the cards whose look depends on a change redraw. `.id` = the entry (C11, 1.3 fix-up 5): a reused
/// cell starts the card's state afresh, so it never shows the previous entry's photo (`GridTileHeroImage`) or picture
/// (`MacCardPicture`) for a frame. The shader's pause comes from `MacCardPlayGate` around it (C12).
private struct MacEntryCardContent: View {
    let node: Node
    let size: CGSize
    /// Not read for `paused` here (the gate reads it); only its `activate` (VoiceOver's Open).
    let play: MacCardPlay
    @Environment(SelectionService.self) private var selection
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
        // 1.3 fix-up 10 — VoiceOver opens the card (a click's path: toggles in selection mode).
        .accessibilityAddTraits(.isButton)
        // 1.4 — the selected state in the accessibility tree (the real-click grader reads it).
        .accessibilityAddTraits(selection.isActive && selection.isSelected(node.id) ? .isSelected : [])
        .accessibilityAction { play.activate() }
        .accessibilityAction(named: "Open") { play.activate() }
        .id(node.id)
    }
}

#endif

#if targetEnvironment(macCatalyst)

// MARK: - List (stage 2)

/// One List row: today's `MacListRow` (thumb · title over a line of summary · [collection] · age, parity L6–L9) in a
/// SwiftUI hosting view placed by hand. A width change only lays the row out again (the hosting view and its row stay);
/// crossing the collection-column width, a font change or a new node configures it again. The hover wash (ink 5 %) and
/// the keyboard cursor (ink 11 %) are plain views behind the row on its 9 pt rounded rect (L12 / L13), not SwiftUI state.
final class MacEntryListCell: UICollectionViewCell, MacEntryHoverCell {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    private(set) var node: Node?
    private(set) var showCollection = false
    private var host: (UIView & UIContentView)?
    private var dirty = true
    private var hoverOn = false
    private(set) var cursorOn = false
    private let wash = UIView()
    private let cursor = UIView()
    #if DEBUG
    /// Self-test counters: hosting configurations set, and row bodies evaluated.
    static var renders = 0
    static var bodies = 0
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (v, a) in [(wash, 0.05), (cursor, 0.11)] as [(UIView, CGFloat)] {
            v.isUserInteractionEnabled = false
            v.backgroundColor = inkColour(a)
            v.layer.cornerRadius = 9
            v.layer.cornerCurve = .continuous
            v.alpha = 0
            contentView.addSubview(v)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    var rowView: UIView? { host }

    func show(_ n: Node, showCollection: Bool) {
        node = n
        self.showCollection = showCollection
        dirty = true
        setNeedsLayout()
    }
    func setShowCollection(_ on: Bool) {
        guard on != showCollection else { return }
        showCollection = on
        dirty = true
        setNeedsLayout()
    }

    /// The cursor's 11 % replaces the hover's 5 % on its row (today's one fill: cursor ? 0.11 : hover ? 0.05 : 0).
    func setCursor(_ on: Bool) {
        cursorOn = on
        fade(cursor, to: on ? 1 : 0, animated: false)
        fade(wash, to: hoverOn && !on ? 1 : 0, animated: false)
    }
    func setHover(_ on: Bool, animated: Bool) {
        hoverOn = on
        fade(wash, to: on && !cursorOn ? 1 : 0, animated: animated)
    }
    var hoverShown: Bool { wash.alpha > 0.5 }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        let rowRect = b.insetBy(dx: 10, dy: 0)   // the row's own 10 pt side padding: the wash hugs the row's rect
        wash.frame = rowRect
        cursor.frame = rowRect
        guard node != nil, b.width > 1 else { return }
        if dirty { render() }
        host?.frame = b
    }

    private func render() {
        guard let node, let coordinator, let store = coordinator.store,
              let router = coordinator.router, let selection = coordinator.selection else { return }
        #if DEBUG
        Self.renders += 1
        #endif
        let config = UIHostingConfiguration {
            MacListCellContent(node: node, showCollection: showCollection, appFont: coordinator.appFont) { [weak coordinator] in
                coordinator?.activate(node)
            }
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
            v.isUserInteractionEnabled = false   // the collection view takes the clicks
            contentView.addSubview(v)            // over the wash and the cursor (today's fill is the row's background)
            host = v
        }
        dirty = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        dirty = true
        setHover(false, animated: false)
        setCursor(false)
    }
}

/// The List cell's SwiftUI: today's row (equatable), the selection mark on (§G-1), findable as `listRow-<id>` (a Button
/// whose label joins title, summary, collection and age). `.id` = the entry: a reused cell starts the row's state afresh.
private struct MacListCellContent: View {
    let node: Node
    let showCollection: Bool
    let appFont: EntryBodyFont
    let activate: () -> Void
    @Environment(SelectionService.self) private var selection

    var body: some View {
        #if DEBUG
        let _ = { MacEntryListCell.bodies += 1 }()
        #endif
        MacListRow(node: node, showCollection: showCollection, keyboardFocused: false,
                   hover: MacEntryCollectionView.Coordinator.noHover, appFont: appFont, selectionMark: true, action: activate)
            .equatable()
            .accessibilityIdentifier("listRow-\(node.id)")
            .accessibilityAddTraits(selection.isActive && selection.isSelected(node.id) ? .isSelected : [])   // 1.4
            .id(node.id)
    }
}

/// Parity L5 — the List's one panel (a section background): 14 pt continuous corners; dark the ultra-thin material,
/// light the warm elevated fill with its lift (radius 26, y 11). Today's SwiftUI shape, hosted.
final class MacListPanelView: UICollectionReusableView {
    static let kind = "macListPanel"
    private let host: UIView & UIContentView = UIHostingConfiguration { MacListPanelShape() }.margins(.all, 0).makeContentView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        host.isUserInteractionEnabled = false
        addSubview(host)
        // 1.3 fix-up 3 — `macListPanel` is on the SwiftUI wrapper of the List's collection view (NodeListView), where an
        // external AX walk finds it; a decoration view is not an accessibility child of the collection view.
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        host.frame = bounds
    }
}

private struct MacListPanelShape: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(colorScheme == .dark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(AppearancePalette.bgElevated))
            .shadow(color: AppearancePalette.listRowLift, radius: 26, x: 0, y: 11)
    }
}

/// The List's header (count + sort menu, today's SwiftUI `macListHeader`), the section's header view (1.3 fix-up 2: it
/// scrolls with the rows as today, and the panel's lift has room above the panel). Interactive: the sort menu is clicked.
final class MacListHeaderView: UICollectionReusableView {
    static let kind = "macListHeaderSection"
    private var host: (UIView & UIContentView)?
    func show(_ header: AnyView, appFont: EntryBodyFont) {
        let config = UIHostingConfiguration {
            header
                .environment(\.appBodyFont, appFont)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .margins(.all, 0)
        if let host {
            host.configuration = config
        } else {
            let v = config.makeContentView()
            addSubview(v)
            host = v
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        host?.frame = bounds
    }
}

// MARK: - Recents (stage 2)

/// One Recents row: today's `RecentNodeRow` (dot · title · "<relative> ago", parity R8) as today's Button, in a hosting
/// view placed by hand; the hover wash (ink 5 %, a rectangle, R10) a plain view over it; the 0.5 pt ink-8 % hairline under
/// every row but the bucket's last (R7) — the layout makes such a row 0.5 pt taller.
final class MacEntryRecentsCell: UICollectionViewCell, MacEntryHoverCell {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    private(set) var node: Node?
    private var byCreated = false
    private var host: (UIView & UIContentView)?
    private var dirty = true
    private let wash = UIView()
    private let hairline = UIView()
    /// 1.4 — the keyboard cursor: ink 11 % behind the row (as the List's).
    private let cursor = UIView()
    private(set) var cursorOn = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        cursor.isUserInteractionEnabled = false
        cursor.backgroundColor = inkColour(0.11)
        cursor.alpha = 0
        wash.isUserInteractionEnabled = false
        wash.backgroundColor = inkColour(0.05)
        wash.alpha = 0
        hairline.isUserInteractionEnabled = false
        hairline.backgroundColor = inkColour(0.08)
        contentView.addSubview(cursor)
        contentView.addSubview(hairline)
        contentView.addSubview(wash)
    }
    required init?(coder: NSCoder) { fatalError() }

    var hasHairline: Bool { !hairline.isHidden }

    func show(_ n: Node, byCreated: Bool) {
        node = n
        self.byCreated = byCreated
        dirty = true
        setNeedsLayout()
    }
    func setHover(_ on: Bool, animated: Bool) { fade(wash, to: on ? 1 : 0, animated: animated) }
    var hoverShown: Bool { wash.alpha > 0.5 }
    func setCursor(_ on: Bool) { cursorOn = on; fade(cursor, to: on ? 1 : 0, animated: false) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        let rh = coordinator?.recentsRowHeight ?? b.height
        let hair = b.height - rh > 0.25
        let row = CGRect(x: 0, y: 0, width: b.width, height: hair ? rh : b.height)
        wash.frame = row
        cursor.frame = row
        hairline.frame = CGRect(x: 0, y: row.maxY, width: b.width, height: 0.5)
        hairline.isHidden = !hair
        guard node != nil, b.width > 1 else { return }
        if dirty { render() }
        host?.frame = row
    }

    private func render() {
        guard let node, let coordinator, let store = coordinator.store, let selection = coordinator.selection else { return }
        let config = UIHostingConfiguration {
            MacRecentsCellContent(node: node, timestamp: byCreated ? node.createdAt : node.updatedAt,
                                  appFont: coordinator.appFont) { [weak coordinator] in coordinator?.activate(node) }
                .environment(store)
                .environment(selection)
                .environment(\.appBodyFont, coordinator.appFont)
        }
        .margins(.all, 0)
        if let host {
            host.configuration = config
        } else {
            let v = config.makeContentView()
            v.isUserInteractionEnabled = false
            contentView.insertSubview(v, belowSubview: wash)   // R10 — the wash is over the row, as today's overlay
            host = v
        }
        dirty = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        dirty = true
        setHover(false, animated: false)
        setCursor(false)
    }
}

/// The Recents cell's SwiftUI: today's row in today's Button, findable as `entryRow-<id>`. 1.4 — in the mode the shared
/// selection badge (`SelectionCheckBadge`, checkmark first) sits at the row's leading edge and the row steps aside for it.
private struct MacRecentsCellContent: View {
    let node: Node
    let timestamp: Date
    let appFont: EntryBodyFont
    let activate: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(SelectionService.self) private var selection
    @AppStorage(DashboardSurfaceChoice.storageKey(dark: true)) private var darkRaw = DashboardSurfaceChoice.legacyRaw
    @AppStorage(DashboardSurfaceChoice.storageKey(dark: false)) private var lightRaw = DashboardSurfaceChoice.legacyRaw
    /// The glass surfaces (Glass, Clear glass) made their content's grey vibrant; Frosted and Solid did not.
    private var dotBlend: BlendMode {
        let dark = scheme == .dark
        switch DashboardSurface.drawn(pickedRaw: dark ? darkRaw : lightRaw) {
        case .glass, .clear: return dark ? .screen : .multiply
        case .thin, .panel: return .normal
        }
    }
    var body: some View {
        Button(action: activate) {
            // R8 (1.3 fix-up 4) — the pane's glass is a section background here, so the row is no longer the glass's
            // content: the untagged grey dot takes the treatment the glass gave it (stills: light ≈ multiply over the
            // pane, dark ≈ screen). Title, timestamp and hairlines measured the same without it.
            RecentNodeRow(node: node, timestamp: timestamp, ink: AppearancePalette.ink, appFont: appFont,
                          untaggedDotBlend: dotBlend)
                .equatable()
                .padding(.leading, selection.isActive ? 30 : 0)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .overlay(alignment: .leading) {
                    if selection.isActive {
                        SelectionCheckBadge(isPicked: selection.isSelected(node.id))
                            .scaleEffect(0.85)
                            .padding(.leading, 12)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: selection.isActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("entryRow-\(node.id)")
        .accessibilityAddTraits(selection.isActive && selection.isSelected(node.id) ? .isSelected : [])   // 1.4
        .id(node.id)
    }
}

/// Parity R6 — a bucket's eyebrow (12 pt semibold, uppercase, tracking 0.8, ink 50 %), 4 pt in from the pane's edge and
/// 10 pt above it (the view is that much taller; the first bucket's also holds today's 4 pt top padding).
final class MacRecentsHeaderView: UICollectionReusableView {
    private var host: (UIView & UIContentView)?
    private(set) var label = ""
    func show(_ label: String, appFont: EntryBodyFont, topPad: CGFloat) {
        self.label = label
        let config = UIHostingConfiguration {
            RecentsView.eyebrow(label, appFont: appFont)
                .padding(.horizontal, 4)
                .padding(.top, topPad)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .margins(.all, 0)
        if let host {
            host.configuration = config
        } else {
            let v = config.makeContentView()
            v.isUserInteractionEnabled = false
            addSubview(v)
            host = v
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        host?.frame = bounds
    }
}

/// Parity R7 — a bucket's frosted pane (a section background): `dashboardPaneSurface` (the Dashboard's pane, radius 22,
/// its rim; the lava lamp reads through), today's SwiftUI surface, hosted.
final class MacRecentsPaneView: UICollectionReusableView {
    static let kind = "macRecentsPane"
    private let host: UIView & UIContentView = UIHostingConfiguration { Color.clear.dashboardPaneSurface() }.margins(.all, 0).makeContentView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        host.isUserInteractionEnabled = false
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        host.frame = bounds
    }
}

#endif
