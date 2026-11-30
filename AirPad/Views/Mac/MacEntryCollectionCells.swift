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

/// One card (1.3 speed fix-up): its FACE — today's SwiftUI card rendered once into a cached picture (`MacCardFaces`,
/// MacCardFace.swift) — in a plain layer, the shared lift shadow under it, and over it the layers for what changes
/// without the entry changing: the selection outline and badge (C30 / 1.4), the focus glow (C24), the hover wash (C19)
/// and the keyboard ring (1.4). `card` is the card's frame: its bounds are the size of the picture it shows, and a
/// transform scales it to the cell while the width moves or until the exact picture lands (scale, then settle; ⌘±).
/// The hovered card that comes alive (1.5) swaps in today's live SwiftUI card, kept until the cell is reused (its
/// hand-back still stays on it, as today). The cell is the accessibility element `cardTile-<id>` (S11).
final class MacEntryCardCell: UICollectionViewCell, MacEntryHoverCell {
    weak var coordinator: MacEntryCollectionView.Coordinator?
    private(set) var node: Node?
    /// The card's frame (scaled as one: the shadow, the face or live card, the outline, the badge, the glow).
    private let card = UIView()
    private let shadowView = UIView()
    private let faceView = UIView()
    private let outlineView = UIImageView()
    private let badgeView = UIImageView()
    private let glowView = UIImageView()
    /// 1.5 — today's live SwiftUI card, while this cell's card is (or was, since it was configured) the live one.
    private var host: (UIView & UIContentView)?
    private(set) var live = false
    /// The face shown, and the one this cell's size and look want (its exact face).
    private(set) var face: MacCardFaces.Face?
    private(set) var wantKey: MacCardFaces.Key?
    /// The size (pt) of what `card` shows: = the cell's size once the exact face (or the live card) is in.
    private(set) var rendered: CGSize = .zero
    private var nodeDirty = true
    private var liveDirty = false
    /// Displayed (`willDisplay` … `didEndDisplaying`). A cell prepared ahead (prefetch) starts NOT on screen (C12).
    private(set) var onScreen = false
    /// The coordinator's "place showing" (no entry open, the app active, in a window).
    private var placeShowing = false
    let play = MacCardPlay()
    private let wash = UIView()
    /// 1.4 — the keyboard cursor: a 2 pt ring of ink 55 %, 3 pt outside the card (a shape, not a colour: T is colourblind).
    private let ring = UIView()
    private(set) var cursorOn = false
    /// The overlays' state (C30 / C24): in the mode, this card picked, its focus glow on.
    private(set) var selecting = false, picked = false, glowing = false
    #if DEBUG || PERFLOG
    /// Self-test / bench counters: faces put in a cell (exact, stand-in), faces rendered on the spot for a cell.
    static var shownExact = 0, shownStandIn = 0, madeForCell = 0
    #endif

    /// Parity C19 — ink at 5 %, 14 pt continuous corners.
    private static let washColour = UIColor { tc in UIColor(AppearancePalette.ink).resolvedColor(with: tc).withAlphaComponent(0.05) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for v in [card, shadowView, faceView, outlineView, badgeView, glowView] as [UIView] { v.isUserInteractionEnabled = false }
        contentView.addSubview(card)
        card.addSubview(shadowView)
        card.addSubview(faceView)
        card.addSubview(outlineView)
        card.addSubview(badgeView)
        card.addSubview(glowView)
        outlineView.alpha = 0
        badgeView.alpha = 0
        glowView.alpha = 0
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
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Open") { [weak self] _ in
            self?.play.activate(); return true
        }]
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The card's frame (the self-test reads its size and transform).
    var cardView: UIView? { node == nil ? nil : card }
    /// The face picture shown (nil in live mode or before one is made).
    var faceImage: CGImage? { live ? nil : face?.image }
    /// The exact face is in (not a stand-in, not partial).
    var showsExactFace: Bool { !live && face != nil && face?.key == wantKey && (face?.complete ?? false) }

    func show(_ n: Node) {
        node = n
        nodeDirty = true
        accessibilityIdentifier = "cardTile-\(n.id)"
        accessibilityLabel = Self.label(n)
        setNeedsLayout()
    }

    /// The card's words, joined (title · summary when shown · tags), for VoiceOver.
    private static func label(_ n: Node) -> String {
        let title = !n.title.isEmpty ? n.title : (n.untitledDisplayText ?? "Untitled")
        var parts = [title]
        if n.descriptionOnCard && !n.summary.isEmpty { parts.append(MarkdownPlain.label(n.summary)) }
        if !n.tags.isEmpty { parts.append(n.tags.prefix(3).joined(separator: ", ")) }
        parts.append(n.relativeTimestamp)
        return parts.joined(separator: ", ")
    }

    // MARK: accessibility (S11, 1.3 fix-up 10, 1.4)

    override var isAccessibilityElement: Bool { get { node != nil } set {} }
    override var accessibilityTraits: UIAccessibilityTraits {
        get { selecting && picked ? [.button, .selected] : .button }
        set {}
    }
    override func accessibilityActivate() -> Bool { play.activate(); return true }

    // MARK: play (C12), alive (1.5)

    /// C12 — no reconfigure: only the gate's environment changes.
    func setOnScreen(_ on: Bool) { onScreen = on; updatePlay() }
    /// Sweep 2c · 1.5 — this card's field runs (the coordinator's one hovered card): the live card comes in.
    func setAlive(_ on: Bool) {
        if play.alive != on { play.alive = on }
        if on && !live {
            live = true
            liveDirty = true
            setNeedsLayout()
            layoutIfNeeded()
        }
    }
    var isAlive: Bool { play.alive && !play.paused }
    func setPlaceShowing(_ on: Bool) { placeShowing = on; updatePlay() }
    private func updatePlay() {
        let p = !(onScreen && placeShowing)
        if play.paused != p { play.paused = p }
    }

    // MARK: hover, cursor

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
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle || previous?.displayScale != traitCollection.displayScale {
            nodeDirty = true   // another face (light / dark, scale); the live card follows its environment itself
            setNeedsLayout()
        }
    }

    // MARK: the overlays (C30 selection, C24 focus glow)

    /// The mode on (badge shown), this card picked (badge checked, Klein outline), its focus glow (0.25 s fade).
    func setDecor(selecting s: Bool, picked p: Bool, glow g: Bool, animated: Bool) {
        let size = rendered == .zero ? contentView.bounds.size : rendered
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let F = MacCardFaces.shared
        if s != selecting || p != picked || badgeView.image == nil && s {
            let wasSelecting = selecting, wasPicked = picked
            selecting = s; picked = p
            if s, let img = F.badge(picked: p, scale: scale) {
                let ui = UIImage(cgImage: img, scale: scale, orientation: .up)
                if animated && wasSelecting && wasPicked != p {
                    UIView.transition(with: badgeView, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.badgeView.image = ui }
                } else {
                    badgeView.image = ui
                }
            }
            if s && p && (outlineView.image == nil || outlineView.bounds.size != size), let img = F.outline(size, scale: scale) {
                outlineView.image = UIImage(cgImage: img, scale: scale, orientation: .up)
            }
            let badgeA: CGFloat = s ? 1 : 0, outlineA: CGFloat = s && p ? 1 : 0
            let changes = {
                self.badgeView.alpha = badgeA
                self.badgeView.transform = s ? .identity : CGAffineTransform(scaleX: 0.8, y: 0.8)
                self.outlineView.alpha = outlineA
            }
            if animated {
                if s && !wasSelecting { badgeView.transform = CGAffineTransform(scaleX: 0.8, y: 0.8) }
                UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: changes)
            } else {
                changes()
            }
            setNeedsLayout()
        }
        if g != glowing {
            glowing = g
            if g, let img = F.glow(size, scale: scale) { glowView.image = UIImage(cgImage: img, scale: scale, orientation: .up) }
            let a: CGFloat = g ? 1 : 0
            if animated {
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) { self.glowView.alpha = a }
            } else {
                glowView.alpha = a
            }
            setNeedsLayout()
        }
    }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        wash.frame = contentView.bounds
        ring.frame = contentView.bounds.insetBy(dx: -3, dy: -3)
        guard node != nil, size.width > 1, size.height > 1 else { return }
        let scaling = coordinator?.scaling ?? false
        if live {
            // Scale, then settle (as before): keep the live card at its size while the width moves.
            if liveDirty || nodeDirty || (rendered != size && !scaling) || host == nil { renderLive(size) }
        } else {
            pickFace(size, scaling: scaling)
        }
        place(size)
    }

    /// The face for this cell's size and look: the cached exact one; else (the same card in the same look at another
    /// size — what it shows now, or the newest made) scaled, its exact one queued; else rendered now.
    private func pickFace(_ size: CGSize, scaling: Bool) {
        guard let node, let c = coordinator, let ctx = c.faceContext else { return }
        let F = MacCardFaces.shared
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let k = F.key(node, size: size, dark: traitCollection.userInterfaceStyle == .dark, scale: scale, font: c.appFont)
        if !nodeDirty, face?.key == k { return }
        wantKey = k
        if let f = F.cached(k) {
            put(f, exact: true, size: size)
            return
        }
        // While the width moves, the card keeps what it shows (scaled); its exact face is asked for at the settle.
        if !nodeDirty, let f = face, f.key.look == k.look {
            if !scaling { F.request(k, node: node, ctx: ctx, priority: .visible) }
            rendered = f.size
            return
        }
        if let f = F.standIn(for: k) {
            put(f, exact: false, size: size)
            if !scaling { F.request(k, node: node, ctx: ctx, priority: .visible) }
            return
        }
        #if DEBUG || PERFLOG
        Self.madeForCell += 1
        #endif
        if let f = F.renderNow(k, node: node, ctx: ctx) { put(f, exact: true, size: size) }
    }

    private func put(_ f: MacCardFaces.Face, exact: Bool, size: CGSize) {
        face = f
        nodeDirty = false
        faceView.layer.contents = f.image
        faceView.isHidden = false
        rendered = exact ? size : f.size
        #if DEBUG || PERFLOG
        if exact { Self.shownExact += 1 } else { Self.shownStandIn += 1 }
        #endif
    }

    /// A (complete) face landed (the coordinator passes the ones of this cell's entry): shown if it's the one wanted.
    func faceLanded(_ f: MacCardFaces.Face) {
        guard !live, f.key == wantKey else { return }
        put(f, exact: true, size: contentView.bounds.size)
        setNeedsLayout()
    }

    /// The style changed (a setting every card reads): pick the face again.
    func restyle() { nodeDirty = true; setNeedsLayout() }

    /// Places the card's layers for `rendered`, scaled to the cell.
    private func place(_ size: CGSize) {
        let r = rendered == .zero ? size : rendered
        let dark = traitCollection.userInterfaceStyle == .dark
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        card.transform = .identity
        card.bounds = CGRect(origin: .zero, size: r)
        card.center = CGPoint(x: size.width / 2, y: size.height / 2)
        if abs(r.width - size.width) > 0.01 || abs(r.height - size.height) > 0.01 {
            card.transform = CGAffineTransform(scaleX: size.width / r.width, y: size.height / r.height)
        }
        let b = CGRect(origin: .zero, size: r)
        faceView.frame = b
        host?.frame = b
        let m = MacCardFaces.shadowMargin(r, dark: dark)
        let sf = b.insetBy(dx: -m, dy: -m)
        if shadowView.frame != sf || shadowDark != dark || shadowView.layer.contents == nil || shadowStyle != MacCardFaces.shared.styleGeneration {
            shadowView.frame = sf
            shadowView.layer.contents = MacCardFaces.shared.shadow(r, dark: dark, scale: scale)
            shadowDark = dark
            shadowStyle = MacCardFaces.shared.styleGeneration
        }
        outlineView.frame = b
        if picked && selecting, outlineView.image.map({ abs($0.size.width - r.width) > 0.5 }) ?? true,
           let img = MacCardFaces.shared.outline(r, scale: scale) {
            outlineView.image = UIImage(cgImage: img, scale: scale, orientation: .up)
        }
        let bm = MacCardFaces.badgeMargin
        badgeView.bounds = CGRect(x: 0, y: 0, width: 26 + 2 * bm, height: 26 + 2 * bm)
        badgeView.center = CGPoint(x: r.width - 8 - 13, y: 8 + 13)
        let gm = MacCardFaces.glowMargin
        glowView.frame = b.insetBy(dx: -gm, dy: -gm)
        if glowing, glowView.image.map({ abs($0.size.width - r.width - 2 * gm) > 0.5 }) ?? true,
           let img = MacCardFaces.shared.glow(r, scale: scale) {
            glowView.image = UIImage(cgImage: img, scale: scale, orientation: .up)
        }
    }
    private var shadowDark = false
    private var shadowStyle = -1

    /// 1.5 — today's live card (the face's SwiftUI in the play gate) at `size`.
    private func renderLive(_ size: CGSize) {
        guard let node, let coordinator, let store = coordinator.store,
              let router = coordinator.router, let selection = coordinator.selection else { return }
        Perf.interval("entryCollection.cell") {
            let config = UIHostingConfiguration {
                MacCardPlayGate(play: play, content: MacCardFaceContent(node: node, size: size)
                    .environment(store)
                    .environment(router)
                    .environment(selection)
                    .environment(\.appBodyFont, coordinator.appFont)
                    .id(node.id))
            }
            .margins(.all, 0)
            if let host {
                host.configuration = config
            } else {
                let v = config.makeContentView()
                v.isUserInteractionEnabled = false   // the collection view takes the clicks; nothing in the card is hit-tested (C17)
                v.accessibilityElementsHidden = true // the cell is the card's element
                card.insertSubview(v, aboveSubview: faceView)
                host = v
            }
        }
        rendered = size
        nodeDirty = false
        liveDirty = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        nodeDirty = true
        if live {
            live = false
            host?.removeFromSuperview()
            host = nil
        }
        setOnScreen(false)
        setAlive(false)
        setHover(false, animated: false)
        setCursor(false)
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
