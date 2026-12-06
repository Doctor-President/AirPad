import UIKit

// 2d · stage 6 · 6.0 — the New Map's accessibility tree (design `sweep-2d/stage6-design.md` §2a–2c). The Metal view is a
// container of one element per visible orb and one heading per region that has a kept orb. Elements are kept by id and
// reused across rebuilds (VoiceOver holds on to the element object); their frames are computed live from the model and
// the camera whenever they are read, so only the membership is rebuilt. The membership is built only when an
// accessibility client asks (the view's `accessibilityElements` getter), and while the Map moves at most once a second
// (6.5), with one build when it comes to rest if a client was handed a stale list while it moved: with no client nothing
// here runs, and nothing here wakes the Map or runs per frame. New only: today's Map keeps
// SpriteKit's own tree (`node:<id>`). Order: regions nearest the view's centre first, each heading followed by its orbs
// nearest the centre first; orbs with no region last; ties to the lower library slot. At most 512 orb elements (the
// nearest the centre).

/// One planned element: a region heading (its label index) or an orb (its library slot).
enum MapAXItem: Equatable {
    case region(String)
    case orb(Int)
}

extension MapModel {
    /// 6.0 — the accessibility order (pure; the tree's membership): the visible orbs (drawn: alpha > 0, the disc meets
    /// the view), the `cap` nearest the view's centre kept, grouped by region (each region's heading first), regions and
    /// orbs by distance from the centre, the orbs with no region last. `regionOf` = library slot → the label's index.
    func accessibilityPlan(viewSize: CGSize, cap: Int, regionOf: [Int: Int]) -> [MapAXItem] {
        let bounds = CGRect(origin: .zero, size: viewSize)
        let mid = CGPoint(x: bounds.midX, y: bounds.midY)
        var vis: [(slot: Int, d: CGFloat, box: CGRect)] = []
        for i in 0..<library.count {
            guard let disc = drawnDisc(slot: i) else { continue }
            let nx = min(max(disc.centre.x, bounds.minX), bounds.maxX), ny = min(max(disc.centre.y, bounds.minY), bounds.maxY)
            guard hypot(disc.centre.x - nx, disc.centre.y - ny) <= disc.radius else { continue }
            let box = CGRect(x: disc.centre.x - disc.radius, y: disc.centre.y - disc.radius, width: 2 * disc.radius, height: 2 * disc.radius)
            vis.append((i, hypot(disc.centre.x - mid.x, disc.centre.y - mid.y), box))
        }
        vis.sort { $0.d != $1.d ? $0.d < $1.d : $0.slot < $1.slot }
        if vis.count > cap { vis.removeLast(vis.count - cap) }
        var byRegion: [Int: [(slot: Int, d: CGFloat, box: CGRect)]] = [:], loose: [(slot: Int, d: CGFloat, box: CGRect)] = []
        for v in vis { if let r = regionOf[v.slot] { byRegion[r, default: []].append(v) } else { loose.append(v) } }
        let regions = library.labels
        var heads: [(r: Int, d: CGFloat)] = []
        for (r, members) in byRegion {
            let f = accessibilityRegionFrame(key: regions[r].key, members: members.map(\.slot), viewSize: viewSize)
            heads.append((r, hypot(f.midX - mid.x, f.midY - mid.y)))
        }
        heads.sort { $0.d != $1.d ? $0.d < $1.d : $0.r < $1.r }
        var out: [MapAXItem] = []
        for h in heads {
            out.append(.region(regions[h.r].key))
            out += byRegion[h.r]!.map { .orb($0.slot) }   // already by distance, then slot
        }
        out += loose.map { .orb($0.slot) }
        return out
    }

    /// 6.0 — a region heading's frame in view points: its drawn pill's box when the pill is drawn (alpha > 0), else the
    /// union of its members' drawn discs' boxes, clipped to the view (`.zero` when nothing of it is on the view).
    func accessibilityRegionFrame(key: String, members: [Int], viewSize: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: viewSize)
        if let p = labels.drawn.first(where: { $0.key == key }), p.lodAlpha * p.declutterAlpha > 0 {
            return RegionLabelPillMetrics.box(charCount: p.name.count, center: p.screenPosition).intersection(bounds).nonNullOrZero
        }
        var u = CGRect.null
        for i in members {
            guard let d = drawnDisc(slot: i) else { continue }
            u = u.union(CGRect(x: d.centre.x - d.radius, y: d.centre.y - d.radius, width: 2 * d.radius, height: 2 * d.radius))
        }
        return u.intersection(bounds).nonNullOrZero
    }
    /// 6.0 — an orb's frame in view points: its drawn disc's bounding square, clipped to the view (`.zero`: hidden / off).
    func accessibilityOrbFrame(slot i: Int, viewSize: CGSize) -> CGRect {
        guard let d = drawnDisc(slot: i) else { return .zero }
        return CGRect(x: d.centre.x - d.radius, y: d.centre.y - d.radius, width: 2 * d.radius, height: 2 * d.radius)
            .intersection(CGRect(origin: .zero, size: viewSize)).nonNullOrZero
    }
}

private extension CGRect {
    var nonNullOrZero: CGRect { isNull || isEmpty ? .zero : self }
}

/// An orb's element (Cards' pattern: what the Map draws and nothing more).
final class MapAXOrb: UIAccessibilityElement {
    let id: String
    fileprivate(set) var slot: Int
    fileprivate weak var tree: MapAXTree?
    init(id: String, slot: Int, tree: MapAXTree, container: UIView) {
        self.id = id; self.slot = slot; self.tree = tree
        super.init(accessibilityContainer: container)
        accessibilityIdentifier = "mapOrb-\(id)"
    }
    override var accessibilityFrameInContainerSpace: CGRect {
        get { tree?.orbFrame(self) ?? .zero }
        set {}
    }
    override var accessibilityFrame: CGRect {
        get {
            guard let v = tree?.view else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(accessibilityFrameInContainerSpace, in: v)
        }
        set {}
    }
    override var accessibilityTraits: UIAccessibilityTraits {
        get { tree?.isSelected(id) == true ? [.button, .selected] : .button }
        set {}
    }
    override func accessibilityActivate() -> Bool { tree?.activate(id) ?? false }
    /// 6.7 (review L2) — read live, as the traits are: "Select" / "Deselect" follows the orb's state between rebuilds.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { tree?.actions(for: self) }
        set {}
    }
    fileprivate var actionSet: (open: UIAccessibilityCustomAction, select: UIAccessibilityCustomAction, deselect: UIAccessibilityCustomAction)?
}

/// A region's heading (no activation: a pill does nothing on click today).
final class MapAXRegion: UIAccessibilityElement {
    let key: String
    fileprivate(set) var members: [Int] = []
    fileprivate weak var tree: MapAXTree?
    init(key: String, tree: MapAXTree, container: UIView) {
        self.key = key; self.tree = tree
        super.init(accessibilityContainer: container)
        accessibilityIdentifier = "mapRegion-\(key)"
        accessibilityTraits = .header
    }
    override var accessibilityFrameInContainerSpace: CGRect {
        get { tree?.regionFrame(self) ?? .zero }
        set {}
    }
    override var accessibilityFrame: CGRect {
        get {
            guard let v = tree?.view else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(accessibilityFrameInContainerSpace, in: v)
        }
        set {}
    }
}

/// The tree the New Map's view owns.
@MainActor
final class MapAXTree {
    static let cap = 512
    /// While the Map moves, the membership is rebuilt at most this often (s); at rest, on the next ask after a change.
    /// 6.5 — 1 s (was 0.5): bench X read a 5 Hz client adding +0.12–0.21 ms main p95 during a pan at 0.5 s.
    static let movingInterval: CFTimeInterval = 1.0
    fileprivate weak var view: MapMetalView?
    private var orbEls: [String: MapAXOrb] = [:]
    private var regionEls: [String: MapAXRegion] = [:]
    private(set) var elements: [UIAccessibilityElement] = []
    /// The headings in the tree's order (the "Regions" rotor, 6.1).
    private(set) var headings: [MapAXRegion] = []
    private var lastKey: Key?
    private var lastBuild: CFTimeInterval = -.infinity
    /// Slot → label index, for the library it was made from.
    private var regionOf: [Int: Int] = [:]
    private var regionOfGeneration = (-1, -1)
    private static func regionsSignature(_ lib: MapLibrary) -> Int {
        lib.labels.reduce(lib.labels.count &* 1_000_003) { $0 &+ $1.memberIDs.count &* 31 &+ $1.key.hashValue }
    }
    /// How many times the membership was built, and the last build's time (ms); how many times a client asked.
    private(set) var builds = 0
    private(set) var lastBuildMs = 0.0
    private(set) var asks = 0
    /// 6.5 — a client was handed the last list although its key had changed (the Map moving): `mapCameToRest` builds once.
    private(set) var staleServed = false
    /// 6.5 — the builds made when the Map came to rest (the "final" build after motion).
    private(set) var restBuilds = 0
    /// 6.7 (review L1) — a client asked while the Map moved (its list may be a mid-motion one, built or stale).
    private var askedMoving = false
    #if DEBUG
    /// The probe element (`-MapA11yProbe YES`): its value is the order as JSON, for an outside walk.
    static let probeOn = UserDefaults.standard.bool(forKey: "MapA11yProbe")
    private var probe: UIAccessibilityElement?
    /// 6.4 — `-MapA11yProbeFrames YES`: a second probe whose value is every element's live `accessibilityFrame` (screen
    /// points, read when asked), for the Simulator's outside walk (`MapA11yUITests`).
    static let probeFramesOn = UserDefaults.standard.bool(forKey: "MapA11yProbeFrames")
    private var probeFrames: MapAXProbeFrames?
    /// 6.7 — the rows' VoiceOver: posts as if it ran (`debugVoiceOver`), the element it is on (`debugFocused`), and every
    /// `.layoutChanged` the tree posted, with its argument (`debugPosts`).
    static var debugVoiceOver = false
    var debugFocused: NSObject?
    var debugPosts: [AnyObject?] = []
    #endif
    /// VoiceOver runs (DEBUG: or the rows say so).
    static var voiceOverRunning: Bool {
        #if DEBUG
        if debugVoiceOver { return true }
        #endif
        return UIAccessibility.isVoiceOverRunning
    }
    private func postLayoutChanged(_ arg: Any?) {
        #if DEBUG
        debugPosts.append(arg.map { $0 as AnyObject })
        #endif
        UIAccessibility.post(notification: .layoutChanged, argument: arg)
    }

    struct Key: Equatable {
        var cam: SIMD3<Double>
        var generation: Int
        /// The library's labels as set apart from a sync (`setTerritoryLabels`): their count and members.
        var regions: Int
        var labels: [String]
        var size: CGSize
        var card: String?
        var selecting: Bool
    }

    init(view: MapMetalView) { self.view = view }

    private func key(_ v: MapMetalView) -> Key {
        let m = v.model
        return Key(cam: SIMD3(Double(m.camera.position.x), Double(m.camera.position.y), Double(m.camera.scale)),
                   generation: v.axGeneration, regions: Self.regionsSignature(m.library),
                   labels: m.labels.drawn.filter { $0.lodAlpha * $0.declutterAlpha > 0 }.map(\.key),
                   size: v.viewSize, card: v.canvasState?.cardedNodeID, selecting: v.selection?.isActive ?? false)
    }

    /// The container's children (the view's `accessibilityElements` getter): the last list, rebuilt first when its key
    /// changed and the Map is at rest or the last build is ≥ 0.5 s old.
    func elements(for v: MapMetalView) -> [Any] {
        asks += 1
        if !v.restPaused { askedMoving = true }
        let k = key(v)
        if k != lastKey {
            if lastKey == nil || v.restPaused || CACurrentMediaTime() - lastBuild >= Self.movingInterval {
                rebuild(v, key: k)
            } else {
                staleServed = true
            }
        }
        return elements
    }

    /// 6.5 — the Map came to rest (`decideRest`, once per rest; never per frame). 6.7 (review L1): build the final list now
    /// if a client asked while the Map moved (served a stale list, or one built mid-motion), or if the Select mode or the
    /// card changed since the last build (no motion needed: the next ask may never come); VoiceOver hears `.layoutChanged`.
    /// No client ever: nothing; a pan nobody asked about: nothing.
    func mapCameToRest(_ v: MapMetalView) {
        guard let last = lastKey else { return }
        let moved = staleServed || askedMoving
        staleServed = false; askedMoving = false
        let k = key(v)
        guard k != last, moved || k.selecting != last.selecting || k.card != last.card else { return }
        rebuild(v, key: k)
        restBuilds += 1
    }

    private func rebuild(_ v: MapMetalView, key k: Key) {
        let t0 = CACurrentMediaTime()
        let m = v.model, lib = m.library
        if regionOfGeneration != (v.axGeneration, k.regions) {
            regionOf = [:]
            for (r, label) in lib.labels.enumerated() {
                for id in label.memberIDs { if let i = lib.index[id], regionOf[i] == nil { regionOf[i] = r } }
            }
            regionOfGeneration = (v.axGeneration, k.regions)
        }
        let plan = m.accessibilityPlan(viewSize: v.viewSize, cap: Self.cap, regionOf: regionOf)
        let before = elements.map(ObjectIdentifier.init)
        var out: [UIAccessibilityElement] = [], heads: [MapAXRegion] = []
        var seenOrbs = Set<String>(), seenRegions = Set<String>()
        var current: MapAXRegion?
        for item in plan {
            switch item {
            case .region(let key):
                let e = regionEls[key] ?? MapAXRegion(key: key, tree: self, container: v)
                regionEls[key] = e
                if let r = lib.labels.firstIndex(where: { $0.key == key }) {
                    let label = lib.labels[r]
                    e.accessibilityLabel = label.name
                    let n = label.memberIDs.filter { lib.index[$0] != nil }.count
                    e.accessibilityValue = n == 1 ? "1 entry" : "\(n) entries"
                }
                e.members = []
                current = e; heads.append(e); seenRegions.insert(key); out.append(e)
            case .orb(let slot):
                let id = lib.ids[slot]
                let e = orbEls[id] ?? MapAXOrb(id: id, slot: slot, tree: self, container: v)
                orbEls[id] = e
                e.slot = slot
                e.accessibilityLabel = lib.displayTitle[slot]
                let r = regionOf[slot]
                e.accessibilityValue = r.map { lib.labels[$0].name }
                if let r, let c = current, lib.labels[r].key == c.key { c.members.append(slot) }
                seenOrbs.insert(id); out.append(e)
            }
        }
        orbEls = orbEls.filter { seenOrbs.contains($0.key) }
        regionEls = regionEls.filter { seenRegions.contains($0.key) }
        #if DEBUG
        if Self.probeOn {
            let p = probe ?? UIAccessibilityElement(accessibilityContainer: v)
            p.accessibilityIdentifier = "mapA11yProbe"; p.accessibilityLabel = "probe"
            p.accessibilityFrameInContainerSpace = CGRect(x: 0, y: 0, width: 1, height: 1)
            let ids: [String] = out.compactMap { ($0 as? MapAXOrb).map { "o:" + $0.id } ?? ($0 as? MapAXRegion).map { "r:" + $0.key } }
            p.accessibilityValue = (try? JSONSerialization.data(withJSONObject: ids)).flatMap { String(data: $0, encoding: .utf8) }
            probe = p; out.append(p)
        }
        if Self.probeFramesOn {
            let p = probeFrames ?? MapAXProbeFrames(accessibilityContainer: v)
            p.tree = self
            p.accessibilityIdentifier = "mapA11yProbeFrames"; p.accessibilityLabel = "probe frames"
            p.accessibilityFrameInContainerSpace = CGRect(x: 1, y: 0, width: 1, height: 1)
            probeFrames = p; out.append(p)
        }
        #endif
        elements = out; headings = heads
        staleServed = false
        let flipped = lastKey.map { $0.selecting != k.selecting || $0.card != k.card } ?? false
        lastKey = k; lastBuild = CACurrentMediaTime()
        builds += 1
        lastBuildMs = (lastBuild - t0) * 1000
        if Self.voiceOverRunning, flipped || out.map(ObjectIdentifier.init) != before {   // 6.7 — also a mode / card change
            postLayoutChanged(focusArgument(v, kept: out))
        }
    }

    /// 6.7 (review L7, design §2a) — `.layoutChanged`'s argument: the element VoiceOver is on if the new list still holds it;
    /// an orb of ours that left → the kept orb of its region nearest its place (world points; ties to the lower slot), else
    /// that region's heading; anything else → nil.
    private func focusArgument(_ v: MapMetalView, kept out: [UIAccessibilityElement]) -> Any? {
        var f: Any? = UIAccessibility.focusedElement(using: .notificationVoiceOver)
        #if DEBUG
        if let d = debugFocused { f = d }
        #endif
        guard let fe = f as? UIAccessibilityElement else { return nil }
        if out.contains(where: { $0 === fe }) { return fe }
        guard let o = fe as? MapAXOrb, o.tree === self else { return nil }
        let m = v.model, lib = m.library
        guard let i = lib.index[o.id], let r = regionOf[i] else { return nil }
        let p = m.orbs.placePoint(i)
        var best: (d: CGFloat, slot: Int, e: MapAXOrb)?
        for case let e as MapAXOrb in out where regionOf[e.slot] == r {
            let q = m.orbs.placePoint(e.slot), d = hypot(q.x - p.x, q.y - p.y)
            if best == nil || (d, e.slot) < (best!.d, best!.slot) { best = (d, e.slot, e) }
        }
        if let b = best { return b.e }
        let key = lib.labels[r].key
        return out.first { ($0 as? MapAXRegion)?.key == key }
    }

    #if DEBUG
    /// The rows' rebuild on demand (rows 7, 9): the key forgotten, built now.
    func debugForceRebuild(_ v: MapMetalView) { lastKey = nil; _ = elements(for: v) }
    #endif

    // Live frames (view points; the elements convert to the screen).
    fileprivate func orbFrame(_ e: MapAXOrb) -> CGRect {
        guard let v = view else { return .zero }
        let lib = v.model.library
        guard let i = lib.index[e.id] else { return .zero }
        return v.model.accessibilityOrbFrame(slot: i, viewSize: v.viewSize)
    }
    fileprivate func regionFrame(_ e: MapAXRegion) -> CGRect {
        guard let v = view else { return .zero }
        let lib = v.model.library
        let slots = e.members.compactMap { $0 < lib.count ? $0 : nil }
        return v.model.accessibilityRegionFrame(key: e.key, members: slots, viewSize: v.viewSize)
    }
    fileprivate func isSelected(_ id: String) -> Bool {
        guard let s = view?.selection, s.isActive else { return false }
        return s.isSelected(id)
    }
    /// Activate = a click on that orb (`tappedOrb`: toggles in the mode, opens the card otherwise).
    fileprivate func activate(_ id: String) -> Bool {
        guard let c = view?.controller, c.model.library.index[id] != nil else { return false }
        c.tappedOrb(id, isDoubleTap: false, modifiers: [])
        return true
    }
    /// The orb's actions, read live (6.7, review L2): "Open", and "Select" / "Deselect" for its state now. The action objects
    /// are made once per element and reused.
    fileprivate func actions(for e: MapAXOrb) -> [UIAccessibilityCustomAction] {
        let id = e.id
        let set = e.actionSet ?? {
            let s = (open: UIAccessibilityCustomAction(name: "Open") { [weak self] _ in self?.open(id) ?? false },
                     select: UIAccessibilityCustomAction(name: "Select") { [weak self] _ in self?.toggleSelect(id) ?? false },
                     deselect: UIAccessibilityCustomAction(name: "Deselect") { [weak self] _ in self?.toggleSelect(id) ?? false })
            e.actionSet = s
            return s
        }()
        guard view?.model.config.cardsSelection == true || view?.selection?.isActive == true else { return [set.open] }
        return [set.open, isSelected(id) ? set.deselect : set.select]
    }
    /// "Open": Return's rule (2d · stage 6 · 6.2, `openByReturnRule`): the card on this orb, leaving the Select mode
    /// (Cards: "↩ opens it and leaves the mode"); a second Open, with the card on this orb, opens the entry.
    fileprivate func open(_ id: String) -> Bool {
        guard let v = view, let c = v.controller, c.model.library.index[id] != nil else { return false }
        return c.openByReturnRule(id, via: "ax")
    }
    /// 6.2 — a kept orb's element (the keyboard cursor's VoiceOver move); nil when it is not in the last build.
    func orbElement(_ id: String) -> MapAXOrb? { orbEls[id] }
    /// "Select" / "Deselect": toggles this orb, entering the mode (Space's rule, ruling 5).
    fileprivate func toggleSelect(_ id: String) -> Bool {
        guard let v = view, let c = v.controller, c.model.library.index[id] != nil else { return false }
        #if targetEnvironment(macCatalyst)
        if v.model.config.cardsSelection { c.selectToggle(id, via: "ax"); return true }
        #endif
        guard let s = v.selection, s.isActive else { return false }
        c.tappedOrb(id, isDoubleTap: false, modifiers: [])
        return true
    }
}

#if DEBUG
/// 6.4 — the frames probe: `{identifier: [x, y, w, h]}` of every orb and heading element, read live when asked.
final class MapAXProbeFrames: UIAccessibilityElement {
    weak var tree: MapAXTree?
    override var accessibilityValue: String? {
        get {
            var d: [String: [Double]] = [:]
            for e in tree?.elements ?? [] where e is MapAXOrb || e is MapAXRegion {
                let f = e.accessibilityFrame
                d[e.accessibilityIdentifier ?? ""] = [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)]
            }
            return (try? JSONSerialization.data(withJSONObject: d)).flatMap { String(data: $0, encoding: .utf8) }
        }
        set {}
    }
}
#endif

// MARK: 2d · stage 6 · 6.1 — the "Regions" rotor (design §2b)

extension MapAXTree {
    /// Steps between the region headings in the tree's order: from the current element (a heading or an orb), next = the
    /// first heading after it, previous = the last heading before it (for an orb: its own region's heading); nil at the
    /// ends. No current element: next = the first heading, previous = the last.
    func regionsRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: "Regions") { [weak self] p in
            guard let self, let v = self.view else { return nil }
            let els = self.elements(for: v)
            let cur = p.currentItem.targetElement as AnyObject?
            let i = els.firstIndex { ($0 as AnyObject) === cur }
            let heads = els.indices.filter { els[$0] is MapAXRegion }
            let j: Int? = p.searchDirection == .next ? heads.first { $0 > (i ?? -1) } : heads.last { $0 < (i ?? els.count) }
            guard let j, let e = els[j] as? MapAXRegion else { return nil }
            return UIAccessibilityCustomRotorItemResult(targetElement: e, targetRange: nil)
        }
    }
}

#if DEBUG
/// 2d close-out · outcome 3 — `-MapAXFocusLog YES`: one NSLog line per element an assistive technology (VoiceOver) moves its
/// cursor to (`UIAccessibility.elementFocusedNotification`): its class, label and identifier. How a machine reads VoiceOver's
/// path through the window without hearing it.
@MainActor
enum MapAXFocusLog {
    private static var token: NSObjectProtocol?
    static func installIfAsked() {
        guard token == nil, UserDefaults.standard.bool(forKey: "MapAXFocusLog") else { return }
        token = NotificationCenter.default.addObserver(forName: UIAccessibility.elementFocusedNotification, object: nil,
                                                       queue: .main) { n in
            let e = n.userInfo?[UIAccessibility.focusedElementUserInfoKey] as AnyObject?
            let label = (e as? NSObject)?.accessibilityLabel ?? "-"
            let ident = (e as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? "-"
            NSLog("[AXFOCUS] %@ · %@ · %@", e.map { String(describing: type(of: $0)) } ?? "nil", label, ident)
        }
    }
}
#endif
