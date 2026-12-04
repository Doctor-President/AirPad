import UIKit

// 2d · stage 2 · 2.2 — the Map's sync, shared by whichever renderer draws it: the library a sync gives the Map (the
// staged `MapLibrary`), the orbs' places on arrival (placed, drop-in, drill spawn), the relayout and radius glides, the
// newcomer halos' birth, the landing ripple's clock, the resting state and the pan disc, the territory colours and
// labels, and a view-only rearrange. Moved out of `CorpusPhysicsScene.syncNodes` unchanged: the model calls run in
// today's node order (the orbs' glides start in it). The renderer gets a `MapSyncDiff` and applies it to its own
// resources (the scene: sprites, titles, bodies, halo and ripple nodes, Über-nodes).

/// What a sync changed, for the renderer. `items` keeps the sync's node order (the scene adds and updates its sprites
/// in it, as before).
struct MapSyncDiff {
    /// How an orb new to the Map arrives (its place is already the model's).
    enum Arrival {
        case placed
        /// Drill-down expansion: from the Über-node's place, gliding to the layout (staggered).
        case spawned
        /// A new entry: drops in from above onto its place, with the landing ripple (centre, radius) and the haptic.
        case droppedIn(ripple: CGPoint, radius: CGFloat)
    }
    enum Item {
        /// New to the Map: its node, how it arrives, and whether it wears a newcomer halo.
        case added(Node, Arrival, halo: Bool)
        /// Still on the Map: its node (the renderer re-colours / re-titles), and its new layout radius when it changed
        /// (the radius glide runs in the model).
        case kept(Node, resizedTo: CGFloat?)
    }
    /// Orbs no longer on the Map.
    var removed: [String] = []
    var items: [Item] = []
    /// The Über-nodes (drill-down) and the sync's nodes they sample.
    var uberClusters: [UberNodeCluster] = []
    var nodes: [Node] = []
}

/// The sync's colour and place rules (were the scene's).
enum MapSyncRules {
    // SB135 Stage 1a — per-neighborhood palette (PLACEHOLDER).
    // When the colorblind-tested set lands, replace this array — no other
    // rendering changes required. Six slots; collisions across neighborhoods
    // are accepted at this palette size.
    static let neighborhoodPalette: [UIColor] = [
        UIColor(red: 0x1B/255.0, green: 0x59/255.0, blue: 0xC2/255.0, alpha: 1.0),  // #1B59C2 Klein Blue
        UIColor(red: 0xE8/255.0, green: 0x82/255.0, blue: 0x0A/255.0, alpha: 1.0),  // #E8820A Mango
        UIColor(red: 0x00/255.0, green: 0xBF/255.0, blue: 0xFF/255.0, alpha: 1.0),  // #00BFFF Electric Cyan
        UIColor(red: 0x7B/255.0, green: 0x68/255.0, blue: 0xEE/255.0, alpha: 1.0),  // #7B68EE Slate Blue
        UIColor(red: 0x20/255.0, green: 0xB2/255.0, blue: 0xAA/255.0, alpha: 1.0),  // #20B2AA Sea Green
        UIColor(red: 0xFF/255.0, green: 0x6B/255.0, blue: 0x6B/255.0, alpha: 1.0),  // #FF6B6B Coral
    ]

    // SB135 Stage 1a — reserved low-saturation neutral for unattached nodes
    // (neighborhoodID nil). Three candidates declared; T picks on-device by
    // changing the active default below.
    static let unattachedNeutralCool = UIColor(red: 0xA8/255.0, green: 0xB0/255.0, blue: 0xBC/255.0, alpha: 1.0)  // desaturated slate
    static let unattachedNeutralWarm = UIColor(red: 0xB5/255.0, green: 0xAD/255.0, blue: 0xA0/255.0, alpha: 1.0)  // desaturated taupe
    static let unattachedNeutralPure = UIColor(red: 0xA8/255.0, green: 0xA8/255.0, blue: 0xAC/255.0, alpha: 1.0)  // pure neutral grey
    static let unattachedNeutral = unattachedNeutralCool  // T picks on-device

    /// DJB2 stable hash. Swift's `String.hashValue` randomizes per launch, so we
    /// use a deterministic hash to keep neighborhoodID → palette slot consistent
    /// across sessions.
    static func stableHash(_ s: String) -> UInt64 {
        var hash: UInt64 = 5381
        for byte in s.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        return hash
    }

    static func rgbaVec(_ c: UIColor) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
    }

    /// `#RRGGBB` for a UIColor (sRGB). Used to bridge the focal node's rendered
    /// shade to the SwiftUI bubble wash.
    static func hexString(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((max(0, min(1, r)) * 255).rounded()),
                      Int((max(0, min(1, g)) * 255).rounded()),
                      Int((max(0, min(1, b)) * 255).rounded()))
    }

    static func bubbleRadius(for node: Node) -> CGFloat {
        // Base diameter 60pt (radius 30), +8pt diameter per additional item (radius
        // +4), max diameter 120pt (radius 60). Shipped values, baked (Map tuner gone).
        // `OrbTuning.sizeScale` (default 1.0) multiplies base + extra + cap uniformly
        // so every orb grows proportionally; min(a,b)·s == min(a·s, b·s) for s>0.
        let extra = CGFloat(max(0, node.items.count - 1)) * 4
        return min(30 + extra, 60) * CorpusPhysicsScene.OrbTuning.sizeScale
    }

    /// What an orb's title draws: its title, or an untitled entry's display text.
    static func displayTitle(_ node: Node) -> String { node.title.isEmpty ? (node.untitledDisplayText ?? "") : node.title }
}

extension MapController {
    // MARK: - the sync

    /// Call whenever CorpusStore.nodes or tags change. tagColors: tag name → colour (Über-nodes); expandingFrom: the
    /// drill-down's spawn point; neighborhoodCache: neighborhood assignments; nodeRadii: the layout's radii. The model's
    /// half of today's `syncNodes`; the renderer applies the returned diff.
    func sync(
        _ nodes: [Node],
        layoutPositions: [String: CanvasPosition],
        tagColors: [String: UIColor],
        newNodeID: String?,
        uberNodeClusters: [UberNodeCluster],
        expandingFrom: CGPoint?,
        neighborhoodCache: NeighborhoodCache?,
        nodeRadii: [String: CGFloat],
        territoryColors: [String: UIColor],
        territorySlots: [String: Int],
        halos: Bool
    ) -> MapSyncDiff {
        self.tagColors = tagColors
        self.territoryColors = territoryColors
        self.territorySlots = territorySlots
        positionMap = layoutPositions
        self.neighborhoodCache = neighborhoodCache
        self.currentNodes = nodes  // Cache for relatedness computation
        // 2d · 1.2 — this sync's library, staged before the sprites (they read their intrinsic radius from it; an orb
        // being re-synced keeps its intrinsic radius, its previous saved place — the relayout compares the new target
        // with it — and its resting scale until `captureRestingState` below).
        let previous = model.library
        model.sync(stagedLibrary(nodes, nodeRadii: nodeRadii, previous: previous))

        var diff = MapSyncDiff()
        diff.nodes = nodes
        diff.uberClusters = uberNodeClusters
        // Sync regular nodes. "On the Map before" = in the previous library (the renderer's orbs are its ids: the
        // scene asserts it after every sync).
        let incomingNodeIDs = Set(nodes.map { $0.id })
        let existingNodeIDs = Set(previous.ids)

        let hasNewNodes = !incomingNodeIDs.subtracting(existingNodeIDs).isEmpty
        if hasNewNodes && existingNodeIDs.isEmpty {
            print("[Layout] Initial sync for \(nodes.count) nodes")
        }

        // Remove deleted nodes (the staged library has none of them)
        diff.removed = Array(existingNodeIDs.subtracting(incomingNodeIDs))
        if !diff.removed.isEmpty { let gone = Set(diff.removed); drawOrder.removeAll { gone.contains($0) } }

        // Add or update regular nodes
        let newlyAddedIDs = incomingNodeIDs.subtracting(existingNodeIDs)
        var onMap = existingNodeIDs
        for (index, node) in nodes.enumerated() {
            if !onMap.contains(node.id) {
                onMap.insert(node.id)
                drawOrder.append(node.id)
                let isNew = node.id == newNodeID
                let spawnPoint = expandingFrom != nil && newlyAddedIDs.contains(node.id) ? expandingFrom : nil
                let stagger = expandingFrom != nil ? TimeInterval(index) * 0.03 : 0
                diff.items.append(arrive(node, isNew: isNew, spawnPoint: spawnPoint, stagger: stagger, halos: halos))
            } else {
                // Animate to new position if changed
                diff.items.append(.kept(node, resizedTo: relayout(node.id, nodeRadii: nodeRadii)))
            }
        }

        // Canonical resting state: capture target positions and scales from the layout.
        // Reads `positionMap` / `nodeRadii` (the layout's target outputs), not mid-animation
        // sprite state — so engagements during a layout transition still resolve to the
        // correct fingerprint when they disengage.
        captureRestingState()
        return diff
    }

    /// 2d · 1.2 — the library for a sync, before its sprites exist: the sorted ids, each orb's base values from its
    /// node, and for an orb already on the Map its previous intrinsic radius, saved place and resting scale (a new orb:
    /// the layout's radius or `bubbleRadius`; its saved place from the layout).
    private func stagedLibrary(_ nodes: [Node], nodeRadii: [String: CGFloat], previous: MapLibrary) -> MapLibrary {
        var lib = MapLibrary(ids: nodes.map(\.id))
        var done = Set<String>()
        for node in nodes where done.insert(node.id).inserted {
            guard let i = lib.index[node.id] else { continue }
            lib.targetRadius[i] = nodeRadii[node.id].map { Double($0) }
            if let j = previous.index[node.id] {
                lib.radius[i] = previous.radius[j]
                lib.home[i] = previous.home[j]
                lib.restingScale[i] = previous.restingScale[j]
            } else {
                lib.radius[i] = Double(nodeRadii[node.id] ?? MapSyncRules.bubbleRadius(for: node))
                let p = storedPosition(for: node.id)
                lib.home[i] = SIMD2(p.x, p.y)
            }
            let fill = bubbleColor(for: node)
            lib.baseFill[i] = MapSyncRules.rgbaVec(fill)
            lib.shadeHex[i] = MapSyncRules.hexString(fill)   // 2d · 1.6 — the card's wash (was read per frame from `bubbleColor`)
            lib.title[i] = node.title
            lib.displayTitle[i] = MapSyncRules.displayTitle(node)
            lib.isMeta[i] = node.isMeta
            lib.isPrivate[i] = node.isPrivate
            lib.territorySlot[i] = territorySlots[node.id]
        }
        lib.labels = previous.labels
        lib.panBoundsCentre = previous.panBoundsCentre
        lib.panBoundsLimit = previous.panBoundsLimit
        return lib
    }

    /// An orb new to the Map: its first place, and its glide (drill spawn) or drop-in (a new entry: the ripple's clock
    /// and the impact haptic), and its newcomer halo's birth. (The model's half of the scene's `addNodeSprite`.)
    private func arrive(_ node: Node, isNew: Bool, spawnPoint: CGPoint?, stagger: TimeInterval, halos: Bool) -> MapSyncDiff.Item {
        // Use computed radius from LayoutService, fallback to old formula if not available
        // 2d · 1.2 — the staged library holds it (`stagedLibrary`: the layout's radius, else `bubbleRadius`)
        let radius = model.library.index[node.id].map { CGFloat(model.library.radius[$0]) } ?? MapSyncRules.bubbleRadius(for: node)
        // Position: stored layout or random near center
        let finalPosition = storedPosition(for: node.id)
        let arrival: MapSyncDiff.Arrival
        // 2d · 1.5 — the place is the model's (`placeOrb`); the renderer draws it. The glides are model glides.
        if let spawn = spawnPoint {
            // Drill-down expansion: spawn at Über-node position, animate to radial layout
            model.placeOrb(node.id, at: spawn)
            model.runOrbTween(MapOrbTween(id: node.id, key: nil, target: .place(SIMD2(finalPosition.x, finalPosition.y)),
                                          duration: 0.35, curve: .easeOut, delay: stagger))
            arrival = .spawned
        } else if isNew {
            // Drop-in from above, then ripple + haptic
            let start = CGPoint(x: finalPosition.x, y: finalPosition.y + 60)
            model.placeOrb(node.id, at: start)
            let impact = model.dropIn(node.id, to: finalPosition)
            model.startRipple(at: finalPosition, radius: radius)   // 2d · 2.2 — the ripple's 0.55 s is the model's; 4.1 — and its place
            fireHaptic(impact)
            arrival = .droppedIn(ripple: finalPosition, radius: radius)
        } else {
            model.placeOrb(node.id, at: finalPosition)
            arrival = .placed
        }
        // Add newcomer halo for new nodes (its birth: the frame clock, synthetic under the proof harness)
        let halo = isNew && halos
        if halo { model.bearHalo(node.id, now: mapClockNow()) }
        return .added(node, arrival, halo: halo)
    }

    /// An orb still on the Map: glide to its new place if the LAYOUT moved it, and to its new size if its layout radius
    /// changed (the model's half of the scene's `animateSpriteIfNeeded`). Returns the new radius when it changed.
    private func relayout(_ nodeID: String, nodeRadii: [String: CGFloat]) -> CGFloat? {
        let targetPosition = storedPosition(for: nodeID)

        // ★ Animate a move ONLY when the LAYOUT actually moved this node — its RESTING TARGET changed
        // since the last sync — NOT when the sprite merely sits away from rest. The viewport annulus
        // deliberately holds band orbs off their resting home (`applyBandRelaxation`), so measuring
        // the LIVE position against the target reported "out of place" for every band orb on
        // every sync, easing it back to rest over 1.5s while the band loop pulled it out again
        // — the "pucker" T saw on Analyze. A held orb is exactly where the annulus wants it; it is
        // not out of place. `sync` sets `positionMap` (the new target) BEFORE this loop and calls
        // `captureRestingState` (which overwrites the saved places) AFTER it, so here the library's
        // home still holds the PREVIOUS target — compare the two. Unchanged ⇒ the band loop already
        // governs this orb; leave it alone.
        let previousResting = model.library.homes[nodeID]
        let rdx = (previousResting?.x ?? targetPosition.x) - targetPosition.x
        let rdy = (previousResting?.y ?? targetPosition.y) - targetPosition.y
        let restingMoved = previousResting == nil || sqrt(rdx * rdx + rdy * rdy) > 5  // 5pt tolerance

        // Check if radius has changed
        // 2d · 1.5 — the radius the orb was last sized for is the model's (`layoutRadius`).
        var radiusChanged = false
        var newRadius: CGFloat = 30  // default
        let oldRadius = model.library.index[nodeID].map { CGFloat(model.orbs.layoutRadius[$0]) } ?? 30.0
        if let radius = nodeRadii[nodeID] {
            newRadius = radius
            radiusChanged = abs(radius - oldRadius) > 0.5
        }

        guard restingMoved || radiusChanged else { return nil }

        // Animate position if the resting target moved. 2d · 1.5 — a model glide (key "algorithmicLayout").
        if restingMoved {
            model.runOrbTween(MapOrbTween(id: nodeID, key: "algorithmicLayout",
                                          target: .place(SIMD2(targetPosition.x, targetPosition.y)),
                                          duration: 1.5, curve: .easeOut))
        }

        // Animate radius if changed
        guard radiusChanged else { return nil }
        let scaleRatio = newRadius / oldRadius
        // 2d · 1.5 — a model glide (key "scaleAnimation")
        model.runOrbTween(MapOrbTween(id: nodeID, key: "scaleAnimation", target: .scale(Double(scaleRatio)),
                                      duration: 1.5, curve: .easeOut))
        // The new radius (2d · 1.8 — only the model's: the rings and the hover read it there)
        model.setLayoutRadius(nodeID, Double(newRadius))
        return newRadius
    }

    /// Populate the saved places / resting scales from the current layout's target outputs. Called at the end of every
    /// sync (initial sync and recompute). Never call from gesture paths.
    private func captureRestingState() {
        // 2d · 1.2 — into the model's library. (Every id has its orb after a sync: the scene asserts it.)
        var lib = model.library
        for (i, nodeID) in lib.ids.enumerated() {
            let home = storedPosition(for: nodeID)
            lib.home[i] = SIMD2(home.x, home.y)
            let intrinsic = CGFloat(lib.radius[i])
            if intrinsic > 0 {
                let target = lib.targetRadius[i].map { CGFloat($0) } ?? intrinsic
                lib.restingScale[i] = Double(target / intrinsic)
            }
        }
        lib.meanRestingRadius = nil   // grid-warp mass reference re-derives from the new layout
        model.sync(lib)
        computePanBounds()              // the pan disc grows/shrinks with the corpus
    }

    /// Recompute the pannable disc from RESTING positions — never live ones (`MapLibrary.computePanBounds`). The corpus
    /// may have SHRUNK (nodes deleted) leaving the camera outside the new disc: ease it in here, at the moment the
    /// bounds change, rather than letting the next pan snap it. One spring, shared with release + coast.
    private func computePanBounds() {
        model.computePanBounds()
        model.springCameraInsideBounds()
    }

    /// 2d · 1.2 — the orbs' base colours as `bubbleColor` gives them now (after a live territory re-tint).
    private func refreshLibraryBaseFill() {
        let lib = model.library
        var fill = lib.baseFill, hex = lib.shadeHex
        var done = Set<String>()
        for node in currentNodes where done.insert(node.id).inserted {
            if let i = lib.index[node.id] {
                let c = bubbleColor(for: node)
                fill[i] = MapSyncRules.rgbaVec(c); hex[i] = MapSyncRules.hexString(c)
            }
        }
        model.setBaseFill(fill, shadeHex: hex)
    }

    /// 2d · 1.5 — a haptic the model asked for (the browse tick: the set's graze style × the computed intensity; the
    /// drop-in's impact, on the next main-queue turn as before).
    func fireHaptic(_ h: MapHapticEvent) {
        switch h.kind {
        case .graze:
            MapHaptics.graze(intensity: h.intensity)
            #if DEBUG
            MapProofClock.note("graze", h.id, h.intensity)   // 2d · 1.0 — the replay logs each haptic
            MapHaptics.record("graze", h.id, h.intensity)   // 2d · stage 4 · 4.5
            #endif
        case .dropIn:
            #if DEBUG
            MapProofClock.note("dropIn", h.id, h.intensity)   // 2d · 1.0 — the replay logs each haptic
            MapHaptics.record("dropIn", h.id, 1)   // 2d · stage 4 · 4.5 (a .medium impact at full intensity)
            #endif
            DispatchQueue.main.async {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        }
    }

    // MARK: - colours and places

    /// SB135 Stage 1a — non-focal idea-node fill routes through neighborhoodID against the placeholder palette; a
    /// designated-anchor territory's tint takes precedence; the substrate's HSB when it has one. (Über-nodes have their
    /// own path, `sampleChildColors`, which still reads `tagColors`.)
    func bubbleColor(for node: Node) -> UIColor {
        // Tag-anchored Map — territory tint takes precedence when the node sits
        // in a designated-anchor territory (paired with the on-canvas label for
        // colorblind-safe reading).
        if let territory = territoryColors[node.id] { return territory }
        // SB139 Stage 4c1.1 — substrate-as-baseline color path. When the flag
        // is on and the substrate has computed an HSB for this node, render
        // it. Otherwise fall through to the legacy neighborhood palette so
        // non-rankable / meta / pre-fit corpora keep their tag-driven colors.
        if FeatureFlags.substrateLayout,
           let hsb = SubstrateLayoutService.shared.colorHSB?[node.id] {
            return UIColor(
                hue: CGFloat(hsb.hue),
                saturation: CGFloat(hsb.saturation),
                brightness: CGFloat(hsb.brightness),
                alpha: 1.0
            )
        }
        guard let neighborhoodID = neighborhoodCache?.neighborhoodID(forNodeID: node.id) else {
            return MapSyncRules.unattachedNeutral
        }
        let palette = MapSyncRules.neighborhoodPalette
        let index = Int(MapSyncRules.stableHash(neighborhoodID) % UInt64(palette.count))
        return palette[index]
    }

    func storedPosition(for nodeID: String) -> CGPoint {
        if let pos = positionMap[nodeID] {
            // canvas_layout uses SwiftUI convention (y-down from center).
            // SpriteKit uses y-up from center. Flip Y.
            return CGPoint(x: pos.x, y: -pos.y)
        }
        // No layout yet (cold start, before territories have formed). Return a DETERMINISTIC,
        // spread-out position — NOT the old ±60 random, which piled every node within 60pt of the
        // origin as a single overlapping blob (the 2026-09-17 launch-blocker first-run experience).
        // FNV-1a over the id, then a splitmix64 finalizer so the bits fully avalanche (raw FNV left
        // sequential ids — e.g. the sample library's — clustered on an arc); high bits → angle, mid
        // bits → sqrt-radius over a 40…300pt disc. Even, non-overlapping scatter (min pairwise
        // spacing ~120pt for adjacent ids) that the real territory form then gently eases off.
        // Deterministic (not per-process-random) so a node never jitters between syncScene passes.
        var h: UInt64 = 14695981039346656037   // FNV-1a offset basis
        for byte in nodeID.utf8 { h = (h ^ UInt64(byte)) &* 1099511628211 }
        var z = h
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        z = z ^ (z >> 31)
        let angle = Double((z >> 40) & 0xFFFFFF) / 16777215.0 * 2 * .pi
        let radius = 40 + sqrt(Double((z >> 16) & 0xFFFFFF) / 16777215.0) * 260
        return CGPoint(x: CGFloat(cos(angle) * radius), y: CGFloat(sin(angle) * radius))
    }

    // MARK: - colours, labels, rearrange (apart from a sync)

    /// Re-tint the orbs already on screen for a live designate/demote — new orbs already read this via `bubbleColor`.
    /// Passing `[:]` restores each node's original (substrate/neighborhood) color.
    func applyTerritoryColors(_ colors: [String: UIColor]) {
        renderer?.wakeFromRest("applyTerritoryColors")   // R1
        territoryColors = colors
        refreshLibraryBaseFill()   // 2d · 1.2
        renderer?.baseFillsChanged()
    }

    /// Store the Map's territory label metadata (the pills are positioned each frame from the members' places). Passing
    /// `[]` clears them.
    func setTerritoryLabels(_ labels: [MapRegion]) {
        renderer?.wakeFromRest("setTerritoryLabels")   // R1
        #if DEBUG
        // 2d · stage 6 · 6.4 — `-MapSyntheticRegions YES` with `-MapSyntheticEntries <n>`: each tiled copy (`<id>-syn<c>`)
        // gets its own copy of its source's region (key `<key>-syn<c>`, name `<name> <c + 1>`): headings and the rotor at scale.
        var labels = labels
        let target = UserDefaults.standard.integer(forKey: "MapSyntheticEntries")
        if UserDefaults.standard.bool(forKey: "MapSyntheticRegions"), target > 0 {
            let base = labels.reduce(0) { $0 + $1.memberIDs.count }
            let copies = base > 0 ? Int((Double(target) / Double(base)).rounded(.up)) : 0
            var more: [MapRegion] = []
            for c in stride(from: 1, through: copies, by: 1) {
                for l in labels {
                    more.append(MapRegion(key: l.key + "-syn\(c)", name: l.name + " \(c + 1)", colorHex: l.colorHex,
                                          memberIDs: l.memberIDs.map { $0 + "-syn\(c)" }))
                }
            }
            labels += more
        }
        #endif
        model.setLabels(labels)   // 2d · 1.2
        model.resetLabelFades()   // C4: a rebuild / mode switch must not resurrect stale fade or incumbency (2d · 1.7)
    }

    /// Glide the orbs to new places (view-only rearrangement; does not mutate canvasLayout). Positions use SpriteKit
    /// convention (y-up from center).
    func rearrangeToPositions(_ positions: [String: CGPoint]) {
        renderer?.wakeFromRest("rearrangeToPositions")   // R1
        for (nodeID, target) in positions {
            guard model.library.index[nodeID] != nil else { continue }   // an orb on the Map
            renderer?.orbWillGlide(nodeID)
            // 2d · 1.5 — a model glide (was an SKAction, key "rearrange")
            model.runOrbTween(MapOrbTween(id: nodeID, key: "rearrange", target: .place(SIMD2(target.x, target.y)),
                                          duration: 0.55, curve: .easeInEaseOut))
        }
    }
}
