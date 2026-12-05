import UIKit

// 2d · stage 6 · 6.2 — the Mac keyboard on the New Map (design `sweep-2d/stage6-design.md` §2d). The arrows move a cursor
// to the nearest orb in that direction (the cone rule, pure, in the model); Return opens the card, and on the card's own
// orb the entry; Space selects (entering the mode); ⇧-arrows add stage 4's ⇧-click box from the anchor. The cursor wears
// the focus ring (+6, width 4, cyan / the dark tuning's `focusRing`), and the camera glides only far enough to keep its orb
// inside the view inset by max(80 pt, 12 %). The key commands live on the Map's view (`MapMetalView.keyCommands`, stage 4's
// responder: `keysLive`); each calls one method here, and the self-test calls the same methods. New only: today's Map has
// no Metal view, so nothing here is reached (`Config.cardsSelection` off).

/// An arrow key, as a unit direction in view points (y down).
enum MapArrow: String, CaseIterable {
    case right, down, left, up
    var unit: CGVector {
        switch self {
        case .right: return CGVector(dx: 1, dy: 0)
        case .left: return CGVector(dx: -1, dy: 0)
        case .up: return CGVector(dx: 0, dy: -1)
        case .down: return CGVector(dx: 0, dy: 1)
        }
    }
}

/// The keyboard cursor (the controller holds one): its orb, whether its ring shows, and whether a key is driving a click
/// (so the click's own "the cursor moves here, hidden" rule leaves it alone).
struct MapKeyCursor {
    var id: String?
    var shown = false
    var driving = false
}

extension MapModel {
    /// 6.2 — the cone rule (pure): from `p`, the candidate the arrow `d` goes to. With v = c − p, along = v·d,
    /// perp = |v × d|: tier 1 is the 90° cone (along > 1 pt and perp ≤ along), scored along + 2·perp; when the cone is
    /// empty, tier 2 is the half-plane (along > 1 pt), scored along + 4·perp. The lowest score wins; ties go to the lower
    /// slot; nothing ahead → nil.
    static func coneNext(from p: CGPoint, direction d: MapArrow, candidates: [(slot: Int, centre: CGPoint)]) -> Int? {
        let u = d.unit
        var best: (tier: Int, score: CGFloat, slot: Int)?
        for c in candidates {
            let vx = c.centre.x - p.x, vy = c.centre.y - p.y
            let along = vx * u.dx + vy * u.dy
            guard along > 1 else { continue }
            let perp = abs(vx * u.dy - vy * u.dx)
            let tier = perp <= along ? 1 : 2
            let score = along + (tier == 1 ? 2 : 4) * perp
            if let b = best, (b.tier, b.score, b.slot) <= (tier, score, c.slot) { continue }
            best = (tier, score, c.slot)
        }
        return best?.slot
    }

    /// 6.2 — the orb an arrow goes to from library slot `slot`: from its drawn place (through the camera, even when it is
    /// faded under a card), over every orb drawn (alpha > 0; not only the visible ones: the camera follows).
    func nearestOrb(from slot: Int, direction d: MapArrow, only keep: ((Int) -> Bool)? = nil) -> Int? {
        guard slot >= 0, slot < library.count else { return nil }
        let p = camera.worldToView(orbs.placePoint(slot))
        var cands: [(slot: Int, centre: CGPoint)] = []
        cands.reserveCapacity(library.count)
        for i in 0..<library.count where i != slot {
            if keep.map({ !$0(i) }) ?? false { continue }   // 6.7 — the card holds the camera: candidates on the view only
            if let disc = drawnDisc(slot: i) { cands.append((i, disc.centre)) }
        }
        return Self.coneNext(from: p, direction: d, candidates: cands)
    }

    /// 6.2 — an orb's drawn radius (view pt) were the camera centred at `c` (same zoom, no card): `growOrbs`' own scale
    /// (resting × the zoom ramp × the annulus bloom off its home's distance to the camera), so the follow glide aims at the
    /// size the orb will have when it arrives (it blooms as it nears the middle).
    func drawnRadius(slot i: Int, cameraAt c: CGPoint) -> CGFloat {
        let s = camera.scale
        var scale = (library.restingScale[i].map { CGFloat($0) } ?? 1) * MapLens.zoomRampScale(s)
        let env = MapAnnulusTuning.envelope(s)
        if env > 0.001 {
            let h = library.home[i]
            scale *= MapLens.annulusAmplify(hypot(CGFloat(h.x) - c.x, CGFloat(h.y) - c.y), cameraScale: s, envelope: env)
        }
        return CGFloat(orbs.layoutRadius[i]) * CGFloat(MapOrbFrame.stored(Double(scale))) / max(s, 0.0001)
    }
}

extension MapController {
    /// 6.2 — Return's rule (also VoiceOver's "Open", the lead's ruling on 6.0's note 3): the card already open on this orb
    /// → its entry (the card's own tap path: `MapHaptics.detail`, the prewarm, `pendingNavigationNodeID`); otherwise leave
    /// the Select mode if it is on and open the card (a click on that orb, `tappedOrb`).
    @discardableResult
    func openByReturnRule(_ id: String, via: String) -> Bool {
        guard let slot = model.library.index[id], let cs = canvasState else { return false }
        if cs.cardedNodeID == id {
            MapHaptics.detail()   // the set's arrival tick
            #if DEBUG
            MapHaptics.record("detail", id, 1)
            #endif
            if let store, let node = store.nodes.first(where: { $0.id == id }) { Task { await store.prewarmOpening(node) } }
            cs.pendingNavigationNodeID = id   // → NodeDetailView (the card's verified route)
            cs.cardedNodeID = nil
            #if targetEnvironment(macCatalyst)
            MacSelLog.write("open idx=\(slot) via=\(via) to=entry")
            #endif
            return true
        }
        if let s = selection, s.isActive {
            #if targetEnvironment(macCatalyst)
            MacSelLog.mark(via)
            #endif
            s.exit()
        }
        keyCursor.driving = true
        tappedOrb(id, isDoubleTap: false, modifiers: [])
        keyCursor.driving = false
        #if targetEnvironment(macCatalyst)
        MacSelLog.write("open idx=\(slot) via=\(via) to=card")
        #endif
        return true
    }
}

#if targetEnvironment(macCatalyst)
extension MapController {
    /// The cursor's library slot (nil: none, or its orb left the library in a sync).
    var keyCursorSlot: Int? { keyCursor.id.flatMap { model.library.index[$0] } }

    /// A drawn orb whose disc meets the view. 6.6 — while the cursor's follow glide runs, also where that glide will put it
    /// (`afterGlide`): a held arrow (key repeat ~85 ms) presses again before the 0.25 s glide has brought the orb it chose
    /// onto the view, and that orb must still count as the cursor's (window H: the walk fell back to the centre's orb).
    private func keyOnView(_ i: Int, _ size: CGSize, afterGlide: Bool = false) -> Bool {
        guard let d = model.drawnDisc(slot: i) else { return false }
        func meets(_ c: CGPoint) -> Bool {
            let dx = max(-c.x, 0, c.x - size.width), dy = max(-c.y, 0, c.y - size.height)
            return dx * dx + dy * dy <= d.radius * d.radius
        }
        if meets(d.centre) { return true }
        guard afterGlide, let to = model.camera.tweens.first(where: { $0.key == Self.keyCursorGlideKey })?.toCentre else { return false }
        // the same disc through the glide's end camera (same zoom): view = (world − centre) / scale, y flipped
        let z = Double(max(model.camera.scale, 0.0001)), c = model.camera.position
        return meets(CGPoint(x: d.centre.x - CGFloat((to.x - Double(c.x)) / z), y: d.centre.y + CGFloat((to.y - Double(c.y)) / z)))
    }

    /// A click moved the cursor (`selectClick`): onto the clicked orb, hidden (as Cards' anchor); a click on empty ground
    /// forgets it. A click a key drives (Return, the card hop) leaves it alone.
    func keyCursorClicked(_ id: String?) {
        guard !keyCursor.driving else { return }
        keyCursor.id = id
        keyCursor.shown = false
        metalView?.setKeyCursorRing(nil)
    }

    /// ← → ↑ ↓ (⇧: `extend`). No cursor (or its orb is neither on the view nor under the open card): to the router's focus
    /// (a search hit / a citation; cleared, as a touch clears it) or else the orb on the view nearest its centre. Otherwise
    /// the cone rule's orb (nothing ahead: the cursor stays). Then: ⇧ adds the box from the anchor (stage 4's ⇧-click rule;
    /// the anchor is set on the first ⇧-arrow); a plain arrow moves the anchor to the cursor (Cards'); with the card open
    /// (mode off) the card hops to it; else the camera follows.
    func moveCursor(_ arrow: MapArrow, extend: Bool = false) {
        guard model.config.cardsSelection, let v = metalView, !model.library.isEmpty else { return }
        let lib = model.library, size = v.viewSize
        var from: Int?
        if let i = keyCursorSlot, keyOnView(i, size, afterGlide: true) || lib.ids[i] == canvasState?.cardedNodeID { from = i }
        let to: Int
        if let from {
            // 6.7 (review L3) — with the card open and no hop (⇧, or the Select mode on) the card holds the camera (`stepCard`
            // re-pins it every frame), so nothing can follow: the cone rule takes only orbs on the view (the cursor stays at
            // the view's edge), never one the next press would have to restart from the centre for
            let pinned = canvasState?.cardedNodeID != nil && (extend || selection?.isActive == true)
            to = model.nearestOrb(from: from, direction: arrow, only: pinned ? { [unowned self] i in self.keyOnView(i, size) } : nil) ?? from
        } else if let r = AppRouter.shared, let f = r.focusedHighlightNodeID, let fi = lib.index[f] {
            to = fi
            r.clearFocusHighlight()
        } else {
            let mid = CGPoint(x: size.width / 2, y: size.height / 2)
            var best: (d: CGFloat, i: Int)?
            for i in 0..<lib.count where keyOnView(i, size) {
                guard let d = model.drawnDisc(slot: i) else { continue }
                let dd = hypot(d.centre.x - mid.x, d.centre.y - mid.y)
                if best == nil || (dd, i) < (best!.d, best!.i) { best = (dd, i) }
            }
            guard let b = best else { return }
            to = b.i
        }
        let toID = lib.ids[to], fromID = from.map { lib.ids[$0] }
        keyCursor.id = toID
        keyCursor.shown = true
        v.setKeyCursorRing(toID)
        if extend {
            if select.anchorID.flatMap({ lib.index[$0] }) == nil { setSelectAnchor(fromID ?? toID) }
            if enterSelectMode(via: "arrow"), let a = select.anchorID {
                commitSelection(select.rangeBase.union(shiftRange(from: a, to: toID)), via: "arrow")
            }
        } else {
            setSelectAnchor(toID)
        }
        MacSelLog.write("cursor idx=\(to) dir=\(arrow.rawValue) extend=\(extend ? 1 : 0)")
        if let carded = canvasState?.cardedNodeID {
            if !extend, carded != toID, selection?.isActive != true {   // the neighbour hop (a click on it)
                keyCursor.driving = true
                tappedOrb(toID, isDoubleTap: false, modifiers: [])
                keyCursor.driving = false
            }
        } else {
            followCursor(to, size)
        }
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: v.axTree.orbElement(toID))
        }
    }

    /// The view inset the cursor's orb is kept inside: max(80 pt, 12 %) per side.
    static func keyCursorInset(_ size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: max(80, 0.12 * size.width), dy: max(80, 0.12 * size.height))
    }

    /// The camera follows: when the orb's disc is not inside the inset view, a model glide (key "keyCursor", 0.25 s
    /// easeInEaseOut) moves it only far enough to bring the disc to the inset (a held arrow walks smoothly; each press
    /// replaces the glide). Reduce Motion: today's glides ignore it (P16), so this one does too.
    private func followCursor(_ i: Int, _ size: CGSize) {
        guard let d = model.drawnDisc(slot: i) else { return }
        let inset = Self.keyCursorInset(size)
        func shift(_ lo: CGFloat, _ hi: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            if hi - lo > b - a { return (lo + hi) / 2 - (a + b) / 2 }
            if lo < a { return lo - a }
            if hi > b { return hi - b }
            return 0
        }
        // The radius it will have at the glide's end (it blooms nearer the middle): two passes of aim → radius there.
        let z = Double(model.camera.scale), c = model.camera.position
        var r = d.radius, dx: CGFloat = 0, dy: CGFloat = 0
        for _ in 0..<3 {
            dx = shift(d.centre.x - r, d.centre.x + r, inset.minX, inset.maxX)
            dy = shift(d.centre.y - r, d.centre.y + r, inset.minY, inset.maxY)
            r = max(d.radius, model.drawnRadius(slot: i, cameraAt: CGPoint(x: Double(c.x) + Double(dx) * z, y: Double(c.y) - Double(dy) * z)))
        }
        guard dx != 0 || dy != 0 else { return }
        renderer?.wakeFromRest("keyCursor")
        model.camera.coastVelocity = .zero
        model.camera.run(MapTween(key: Self.keyCursorGlideKey, toCentre: SIMD2(Double(c.x) + Double(dx) * z, Double(c.y) - Double(dy) * z),
                                  duration: 0.25, curve: .easeInEaseOut))
    }
    static let keyCursorGlideKey = "keyCursor"

    /// ↩ — Return's rule (`openByReturnRule`) on the cursor's orb.
    func returnKey() {
        guard model.config.cardsSelection, let i = keyCursorSlot else { return }
        openByReturnRule(model.library.ids[i], via: "return")
    }

    /// Space — toggles the cursor's orb, entering the mode outside it (ruling 5, "Space selects"; Cards' Space works only
    /// in the mode: listed for T). No cursor: nothing.
    func spaceKey() {
        guard model.config.cardsSelection, let i = keyCursorSlot else { return }
        selectToggle(model.library.ids[i], via: "space")
    }
}
#endif
