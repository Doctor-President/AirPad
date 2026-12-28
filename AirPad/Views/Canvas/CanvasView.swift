import SwiftUI
import SpriteKit

/// The real canvas view for Session 2+. Wraps a SpriteKit physics scene with SwiftUI overlays.
struct CanvasView: View {

    @Environment(CorpusStore.self) private var store
    @Environment(SelectionService.self) private var selection
    @Environment(AppRouter.self) private var router
    /// Brief BF — the graze/focal-node preview overlay (a SwiftUI card, NOT the MSDF orb
    /// pipeline) shows entry title + summary content, so it follows the app-wide Font.
    @Environment(\.appBodyFont) private var appFont
    @State private var canvasState = CanvasState()
    /// What slice of the corpus this canvas renders. Defaults to `.corpus`
    /// so the existing ContentView call site (the only one in A1) keeps its
    /// behavior unchanged. Collection canvases pass `.collection(id)` once
    /// commit D1 wires them up.
    var scope: CanvasScope = .corpus
    @State private var previousNodeIDs: Set<String> = []
    /// Frozen tag-anchored territory formation. Computed ONLY on deliberate
    /// triggers (appear, anchor/weight/tint change, Analyze/idle) and reused by
    /// the reactive `syncScene` — so capture/cancel never re-territorialize.
    /// Territory identity is a corpus-clock event; the `nodes` observer is the
    /// interaction clock (decisions.md 2026-07-06 — "the map is a place").
    @State private var territory: FrozenTerritory? = nil
    @State private var navigationPath = NavigationPath()
    /// Node ID currently sitting at the top of the navigation stack
    /// after a router-driven push. Used to dedupe rapid multi-taps on
    /// the same Librarian match (which otherwise stack identical
    /// detail views). Set on every append from the pendingNavigationID
    /// handlers below; cleared when the path returns to root.
    @State private var currentDetailNodeID: String? = nil
    @State private var localTagSuggestions: TagSuggestionContext? = nil
    @State private var isDismissing = false
    /// Swipe-down-to-dismiss follow-finger offset for the presented card (0 = at rest).
    @State private var cardDragY: CGFloat = 0

    /// SB139 Stage 4c2 commit E — cluster identity being renamed by the
    /// user via long-press → "Rename" on a cluster label badge. Drives
    /// the rename alert + text-field binding.
    @State private var clusterBeingRenamedID: UUID? = nil
    @State private var clusterRenameDraft: String = ""

    @Namespace private var zoomNamespace

    // Tag-anchored Map — signal weights (the "gravity" strengths). Tunable dials;
    // T calibrates on device, bake later. The permeability dial binds `language`.
    @AppStorage("map.weight.collection") private var wCollection: Double = 1.0
    @AppStorage("map.weight.anchor") private var wAnchor: Double = 0.6
    @AppStorage("map.weight.language") private var wLanguage: Double = 0.3
    @AppStorage("map.weight.backlink") private var wBacklink: Double = 0.4
    @AppStorage("map.tintByRecency") private var tintByRecency: Bool = true
    /// Brief BF addendum — the Orb-font choice (Edit Map…). Independent of the app Font;
    /// the scene reads `MapOrbFont.current` from UserDefaults, this drives the live reload.
    @AppStorage(MapOrbFont.storageKey) private var orbFontRaw = MapOrbFont.fallback.rawValue

    /// SKView HUD (draw-call count / fps / nodes) for node-perf spikes. DEBUG only;
    /// empty in Release.
    private var mapDebugOptions: SpriteView.DebugOptions {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NoMapDebugHUD") { return [] }   // live-39: clean stills
        return [.showsFPS, .showsDrawCount, .showsNodeCount]
        #else
        return []
        #endif
    }

    // ws-dark-light-mode — Map background flips with the interface style:
    // #111115 dark / #F4EFE3 light (the detail-view ground). Baked (Map tuner
    // gone); colorScheme drives the live SwiftUI recompute on appearance flip.
    @Environment(\.colorScheme) private var mapColorScheme
    private var mapWeights: TagTerritoryLayout.SignalWeights {
        .init(collection: wCollection, anchor: wAnchor, language: wLanguage, backlink: wBacklink)
    }

    /// Commit 3 — Map is a SpriteKit surface, not a SwiftUI cell, so it can't
    /// diff per-cell. `.onChange(of: store.nodes)` is gated by `Node.==` (id-only)
    /// and never fires on a title/summary/color edit, so an enriched node's sprite
    /// stays stale until a structural resync. This signature captures EXACTLY the
    /// fields `updateNodeSprite` / `bubbleColor` render — id, title, fallback
    /// content, isMeta, tags — so an onChange on it re-runs `syncScene` (which
    /// reuses the frozen territory cache and re-rasterizes only changed sprites)
    /// on precisely those changes and nothing else.
    private var spriteDisplaySignature: [String] {
        store.visibleNodes(in: scope).map { n in
            "\(n.id)\u{01}\(n.title)\u{01}\(n.isMeta ? 1 : 0)\u{01}\(n.tags.joined(separator: ","))\u{01}\(n.items.first?.content ?? "")"
        }
    }

    /// Per-node territory tint — a within-family gradient anchored on the
    /// territory's palette hex, varied by recency (or a stable hash when off).
    /// Label pills keep the flat family anchor.
    /// nodeID → within-family SHADE (0…1). Colour-free on purpose: the base hue comes from the
    /// territory's persisted slot at push time, so this survives an appearance flip unchanged.
    private func mapTerritoryShades(_ layout: TagTerritoryLayout.Layout, nodes: [Node]) -> [String: Double] {
        let dates = nodes.map { $0.updatedAt.timeIntervalSince1970 }
        let minD = dates.min() ?? 0
        let span = max(1, (dates.max() ?? 1) - minD)
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Double] = [:]
        out.reserveCapacity(layout.nodeTerritory.count)
        for (nodeID, _) in layout.nodeTerritory {
            out[nodeID] = nodeShade(nodeID, node: byID[nodeID], minD: minD, span: span)
        }
        return out
    }

    /// The ONE shade rule. Both the formation path and the drift-in path call this, so a
    /// newly-placed node is shaded by the same rule as the neighbours it lands among. The drift-in
    /// path used to ignore `tintByRecency` and always hash, so a just-placed node's shade disagreed
    /// with every recency-tinted node around it until the next re-form.
    private func nodeShade(_ nodeID: String, node: Node?, minD: Double, span: Double) -> Double {
        if tintByRecency, let node {
            return (node.updatedAt.timeIntervalSince1970 - minD) / span
        }
        return Self.stableFraction(nodeID)
    }

    /// A stable 0…1 from a node ID — FNV-1a over the UTF-8 bytes.
    ///
    /// ★ NOT `String.hashValue`. Swift seeds SipHash per PROCESS, so `abs(nodeID.hashValue) % 100`
    /// gave a node a different shade on every launch — the same trap `TerritoryLayoutRestore
    /// .signature` calls out for the restore key. (It was also a latent crash: `abs()` traps on
    /// `Int.min`, which a hashValue may legitimately be.)
    ///
    /// FNV-1a rather than SHA-256 — `cardContentHash`'s pattern — because this runs per node per
    /// formation and needs only to be stable and well-spread, not collision-resistant. Nothing
    /// security- or identity-bearing depends on it; a collision costs two nodes the same shade.
    private static func stableFraction(_ s: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325          // FNV-1a offset basis
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3                // FNV prime
        }
        return Double(hash % 1000) / 1000.0
    }

    /// Resolve a formation's per-node tints for the CURRENT appearance: slot → base colour, then
    /// the frozen shade. Called at every push rather than stored, which is what an appearance flip
    /// needs (`FrozenTerritory`).
    private func nodeTints(_ frozen: FrozenTerritory) -> [String: UIColor] {
        let isLight = mapColorScheme != .dark
        var out: [String: UIColor] = [:]
        out.reserveCapacity(frozen.shades.count)
        for (nodeID, key) in frozen.layout.nodeTerritory {
            guard let slot = frozen.slots[key] else { continue }
            out[nodeID] = familyTint(territoryBase(key, slot: slot, isLight: isLight),
                                     frozen.shades[nodeID] ?? 0.5)
        }
        #if DEBUG
        MapColorProbe.territoryOfNode = frozen.layout.nodeTerritory
        MapColorProbe.tints = out
        #endif
        return out
    }

    /// Mac batch E6 — a territory's base colour: the collection's chosen colour (both appearances; the orbs' shade and
    /// title ink still follow from it), else its palette slot ("Automatic").
    private func territoryBase(_ key: String, slot: Int, isLight: Bool) -> UIColor {
        if !CollectionColors.retired, let id = CollectionColors.collectionID(territoryKey: key), let hex = store.collectionColorHex(id),
           let c = CollectionColors.uiColor(hex) { return c }
        return RegionPalette.color(isLight: isLight, slot: slot)
    }

    /// A frozen territory formation — the deliberate-clock output that reactive
    /// syncs reuse. `layout` carries frozen positions, membership, centers, centroids.
    ///
    /// ★ WHAT IS FROZEN, AND WHAT DELIBERATELY IS NOT. The SHADE is frozen: it is derived from the
    /// recency span across the visible set, so leaving it live would let a capture/cancel shift
    /// every existing node's tint. The BASE COLOUR is NOT frozen — it is re-resolved from `slots`
    /// for whichever appearance is current, every time it is pushed. That split is what makes an
    /// appearance flip correct. Freezing the resolved colour (the old `colors: [String: UIColor]`,
    /// persisted as `colorsHex`) meant a formation made in dark kept dark tints in light, while the
    /// label-pill strokes re-resolved correctly — so the two disagreed.
    private struct FrozenTerritory {
        let layout: TagTerritoryLayout.Layout
        /// Territory key → palette slot. The claim map (see `TerritoryLayoutSnapshot.territorySlot`).
        let slots: [String: Int]
        /// nodeID → within-family shade (0…1, dimmer → brighter).
        let shades: [String: Double]
        /// Which basis this layout was formed on (or restored as). Always `.card` now — the map has
        /// no other formation basis (§2b). Retained so the launch-time warm+reform's `alreadyCurrent`
        /// early-out reads a card layout explicitly rather than implicitly.
        var basis: LayoutBasis = .card
        /// Signature of the inputs this layout was formed for. Lets the launch-time
        /// warm+reform early-out when a restored card layout already matches.
        var signature: String = ""
        /// True for a cold-start PROVISIONAL form: an anchor-basis layout placed synchronously (before
        /// the card-vector cache is warm) so the FIRST FRAME is a real territory map instead of the ±60
        /// fallback blob. Deliberately kept OUT of `alreadyCurrent` so `warmCardVectorsThenReform` still
        /// re-forms on the card basis and persists over it. Never persisted (a cold form isn't).
        var provisional: Bool = false
    }

    /// Deliberately (re)form territories and cache the result. The ONLY place
    /// `TagTerritoryLayout.layout` runs — never on the `nodes` observer. Clears
    /// the cache when the corpus/config has no territories. Logs so console and
    /// on-screen behavior can be reconciled (the old `[Layout]` line was blind
    /// to this path). A CARD-basis result is persisted so the next launch restores
    /// it instead of re-forming + animating (the map-relayout fix).
    private func formTerritories(nodes: [Node], trigger: String, provisional: Bool = false) {
        guard !store.canvasAnchorTags.isEmpty || hasUserCollections else {
            territory = nil
            print("[Territory] No territories (no anchors / user collections) — trigger: \(trigger)")
            return
        }
        // 1.0r S1d — nothing to form from zero entries; an empty formation would hold the corpus that lands next.
        guard !nodes.isEmpty else { territory = nil; return }
        // Sample-map FREEZE — a frozen scope NEVER fresh-forms: it restores the BAKED snapshot verbatim
        // when the corpus matches its signature, and otherwise DEFERS (keeps the current territory) rather
        // than forming with wrong slots. This closes the fresh-install flake: the async seed re-forms
        // mid-population, where `restoredTerritory` returns nil (partial-corpus signature mismatch) — a
        // fresh form there claimed FILM its natural alphabetical slot (pink in light) instead of the baked
        // slot 9. Deferring means the LATER re-form (full corpus) restores the baked layout. The freeze
        // releases itself only when the scope is no longer frozen (the production corpus key once the user
        // has their own nodes is handled by the signature: a changed corpus simply never matches).
        if store.frozenTerritoryScopes.contains(scope.key) {
            if let restored = restoredTerritory(nodes: nodes) {
                territory = restored
                print("[Territory] FROZEN scope \(scope.key) — restored baked layout (trigger: \(trigger))")
            } else {
                print("[Territory] FROZEN scope \(scope.key) — corpus not matching yet, deferring (trigger: \(trigger))")
            }
            return
        }
        let layout = TagTerritoryLayout.layout(
            nodes: nodes, anchors: store.canvasAnchorTags,
            collections: store.collections, weights: mapWeights, radii: mapLayoutRadii(for: nodes)
        )
        // Claim slots against the persisted map on EVERY re-form — Analyze, the idle fallback,
        // anchor change, batch resync — so a territory's colour is decided once and then only
        // looked up. Held claims come along, so a returning territory is recognised.
        let slots = claimSlots(for: layout.territories, existing: persistedSlotClaims())
        let shades = mapTerritoryShades(layout, nodes: nodes)
        // ★ The map forms on the CARD basis, always. There is no longer a legacy formation path: the
        // cold-start syncScene defers to the warm re-form (§2a) rather than forming on legacy, and
        // `languageVector` has no legacy fallback (§2b). So a formation is card-basis by construction.
        let basis: LayoutBasis = .card
        let signature = territorySignature(nodes: nodes, basis: basis)
        territory = FrozenTerritory(layout: layout, slots: slots, shades: shades,
                                    basis: basis, signature: signature, provisional: provisional)
        print("[Territory] Forming \(layout.territories.count) territories — trigger: \(trigger), basis: \(basis.rawValue)")
        // Persist only when the CARD CACHE IS WARM. A form on a cold cache (the impossible-timing
        // edge — Analyze/reblend in the first launch frames before the preload lands) is language-
        // blind and provisional; persisting it would let the next launch restore a language-blind
        // geography whose signature matches, so the warm re-form would skip it and it would stick.
        // Gating on the cache (not on a `.legacy` basis label) is what makes that unrepresentable.
        if SubstrateLayoutService.shared.cardVectors != nil {
            persistTerritory(layout: layout, slots: slots, signature: signature)
        }
    }

    #if DEBUG
    /// Sample-map bake — persist the CURRENTLY-DISPLAYED territory to disk on demand (`-ExportLayout`),
    /// regardless of the card-warm persist gate. Timed from `onAppear` so it captures the settled form
    /// that's actually on screen (not an early/empty one). The captured snapshot is what gets baked.
    func exportDisplayedTerritory() {
        guard let frozen = territory else { print("[SampleBake] -ExportLayout: no territory to export"); return }
        persistTerritory(layout: frozen.layout, slots: frozen.slots, signature: frozen.signature)
        print("[SampleBake] -ExportLayout: persisted \(frozen.layout.territories.count) territories, \(frozen.slots.count) slots")
    }
    #endif

    /// The persisted slot claims, read UNCONDITIONALLY.
    ///
    /// ★★ DELIBERATELY NOT BEHIND `TerritoryLayoutRestore.canRestore`. That gate answers "is this
    /// GEOGRAPHY still valid?", and adding a node correctly makes it false. Colour must survive
    /// exactly the changes that invalidate geography — one gate for both is what recoloured the map
    /// every time a node was captured. Two questions, two gates.
    private func persistedSlotClaims() -> [String: Int] {
        store.allTerritorySlotClaims   // Brief Z Z2 — slots are global across scopes
    }

    /// Claim slots for this formation's territories. The rule itself lives in
    /// `TerritorySlotClaims` — pure, so it can be exercised by the self-test without a view,
    /// a store or a corpus (the same reason `EnrichmentGate` was pulled out).
    private func claimSlots(for territories: [TagTerritoryLayout.Territory],
                            existing: [String: Int]) -> [String: Int] {
        var seed = existing
        #if DEBUG
        // Sample-map bake render override — pin a territory (by display NAME) to a palette slot, so CC can
        // render the sample Map with a chosen territory colour before freezing. e.g. `-ForceTerritorySlot FILM=9`
        // (slot 9 = yellow in the CURRENT dark palette). DEBUG harness only; the real colour ships baked
        // into the sample TerritoryLayoutSnapshot.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ForceTerritorySlot"), i + 1 < args.count {
            let parts = args[i + 1].split(separator: "=")
            if parts.count == 2, let slot = Int(parts[1]) {
                let name = parts[0].lowercased()
                for t in territories where t.name.lowercased() == name { seed[t.key] = slot }
            }
        }
        #endif
        return TerritorySlotClaims.claim(currentKeys: territories.map(\.key), existing: seed)
    }

    /// STABLE fingerprint of the current territory-determining inputs, for the
    /// persist/restore gate. Extraction mirrors `TagTerritoryLayout.layout`'s own
    /// membership rules (user collections + anchor tags); the hashing is delegated
    /// to `TerritoryLayoutRestore.signature` (SHA-256, launch-stable, testable).
    private func territorySignature(nodes: [Node], basis: LayoutBasis) -> String {
        let userCollections = store.collections.filter {
            !$0.isCorpus && !$0.isJournal && $0.id != NodeCollection.librarianSessionsID
        }
        let userCollectionIDs = userCollections.map(\.id)
        let userCollectionIDSet = Set(userCollectionIDs)
        let anchorSet = Set(store.canvasAnchorTags.map(\.name))
        let memberships = nodes.map { node in
            TerritoryLayoutRestore.NodeMembership(
                id: node.id,
                collectionIDs: node.collectionIDs.filter { userCollectionIDSet.contains($0) },
                anchorTags: node.tags.filter { anchorSet.contains($0) }
            )
        }
        return TerritoryLayoutRestore.signature(
            memberships: memberships,
            anchorNames: Array(anchorSet),
            userCollectionIDs: userCollectionIDs,
            weights: mapWeights,
            basis: basis
        )
    }

    /// Cold-start restore: if a persisted CARD-basis snapshot matches the current
    /// inputs, reconstruct the frozen territory from it (placed instantly by
    /// `syncScene`, no reform, no animation). `nil` ⇒ form fresh.
    private func restoredTerritory(nodes: [Node]) -> FrozenTerritory? {
        let sig = territorySignature(nodes: nodes, basis: .card)
        let scoped = store.territoryLayout(for: scope)   // Brief Z Z2 — this scope's snapshot
        guard TerritoryLayoutRestore.canRestore(scoped, currentCardSignature: sig),
              let snap = scoped else {
            print("[Territory] saved layout not restorable for \(nodes.count) entries — saved=\(scoped?.signature ?? "none") current=\(sig)")
            return nil
        }
        var layout = TagTerritoryLayout.Layout()
        layout.positions = snap.positions
        layout.nodeTerritory = snap.nodeTerritory
        layout.territories = snap.territories.map { .init(key: $0.key, name: $0.name) }
        layout.centers = snap.centers.mapValues { CGPoint(x: $0.x, y: $0.y) }
        layout.centroids = snap.centroids
        layout.centroidBasis = snap.centroidBasis.map(VectorBasis.init(rawValue:))
        // Colour is NOT restored — it is RE-RESOLVED. The snapshot carries slot claims, not hexes,
        // so a formation persisted in one appearance comes back correct in the other.
        let slots = claimSlots(for: layout.territories, existing: snap.territorySlot)
        let shades = mapTerritoryShades(layout, nodes: nodes)
        print("[Territory] Restored persisted card-basis geography (\(layout.positions.count) positions) — no reform")
        return FrozenTerritory(layout: layout, slots: slots, shades: shades, basis: .card, signature: sig)
    }

    /// Encode the derived geography for persistence (card-basis only).
    private func persistTerritory(layout: TagTerritoryLayout.Layout, slots: [String: Int], signature: String) {
        let snapshot = TerritoryLayoutSnapshot(
            version: TerritoryLayoutSnapshot.currentVersion,
            updatedAt: Date(),
            basis: .card,
            signature: signature,
            positions: layout.positions,
            nodeTerritory: layout.nodeTerritory,
            territories: layout.territories.map { .init(key: $0.key, name: $0.name) },
            centers: layout.centers.mapValues { .init(x: Double($0.x), y: Double($0.y)) },
            centroids: layout.centroids,
            centroidBasis: layout.centroidBasis?.rawValue,
            territorySlot: slots
        )
        store.persistTerritoryLayout(snapshot, for: scope)   // Brief Z Z2 — per scope
    }

    /// `#RRGGBB` for a tint, for persistence (mirrors the scene's own encoder).
    private static func territoryHexString(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((max(0, min(1, r)) * 255).rounded()),
                      Int((max(0, min(1, g)) * 255).rounded()),
                      Int((max(0, min(1, b)) * 255).rounded()))
    }

    /// B7 — warm the CARD-VECTOR cache, then RE-FORM the territories off it.
    ///
    /// ★ THIS IS THE RACE FIX, and it is the whole point of the wiring.
    /// `TagTerritoryLayout.layout` is synchronous; the preload is async. The
    /// cold-start formation inside `syncScene` therefore runs BEFORE the cache
    /// can possibly be warm, resolves NLContextual vectors, and produces a map
    /// that looks completely unchanged — a correct implementation connected to
    /// nothing (exactly how the block-pooled vectors never reached the map).
    /// So we do not try to win the race: we let the cold formation happen, then
    /// AWAIT the preload and deliberately re-form on top of it.
    ///
    /// Deliberately NOT behind `FeatureFlags.substrateLayout` — that flag is
    /// off by default and is the reason block vectors never arrived here.
    ///
    /// Idempotent: once `cardVectors` is warm, re-entry (returning to the
    /// canvas) re-forms against the same basis and settles identically.
    private func warmCardVectorsThenReform() {
        guard !store.canvasAnchorTags.isEmpty || hasUserCollections else { return }
        let nodes = store.visibleNodes(in: scope)
        // MAP-RELAYOUT FIX: if the current territory is already a CARD-basis layout matching the
        // live inputs — `syncScene` restored the persisted snapshot, or a deliberate reform already
        // ran — the map is correct and must NOT be re-laid-out (the 94e5a48 regression).
        let alreadyCurrent = territory.map {
            // A PROVISIONAL cold-start form (anchor basis, card cache cold) is never "current" —
            // it exists only to avoid the first-frame blob, and MUST be replaced by the card-basis
            // re-form below so the map gains language gravity and gets persisted.
            !$0.provisional && $0.basis == .card && $0.signature == territorySignature(nodes: nodes, basis: .card)
        } ?? false
        Task { @MainActor in
            // ★ THE BASIS IS WARMED UNCONDITIONALLY — the early return above governs whether to
            // RE-FORM, and it used to gate this too. That left `cardVectors` nil for the entire
            // session on the common relaunch path (`preloadCardVectors` has exactly one caller). With
            // the legacy fallback deleted (§2b) that now means every `languageVector` returns nil for
            // the whole session — zero language gravity, silently — so warming the basis is what
            // makes the map card-aware at all. Skipping the RELAYOUT is correct; skipping the BASIS
            // never was.
            // Idempotent and once-per-session: the cache is only cold before the first warm.
            if SubstrateLayoutService.shared.cardVectors == nil {
                // Time the preload: it is N sequential card-sidecar disk reads + JSON decodes, and
                // the cold-start map now WAITS for it before forming (§2a), so its cost is on the
                // launch path. This line is the device measurement (the Simulator corpus is empty).
                let t0 = Date()
                await SubstrateLayoutService.shared.preloadCardVectors(
                    allNodes: store.nodes, store: store
                )
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                let warmed = SubstrateLayoutService.shared.cardVectors?.count ?? 0
                print("[Territory] card-vector preload warmed \(warmed) vectors in \(ms)ms")
            }
            guard !alreadyCurrent else {
                print("[Territory] card-basis layout already current — skipping reform (basis warmed, no relayout)")
                return
            }
            // Re-form on the now-warm basis. The consumer-side `[Territory/language]` line printed
            // by this run is the proof the map is actually on card vectors.
            formTerritories(nodes: nodes, trigger: "card-vectors-warm")
            guard let frozen = territory else { return }
            // SwiftUI-space → SpriteKit (y-up), same as `reblendMap`.
            map.rearrangeToPositions(frozen.layout.positions.mapValues { CGPoint(x: $0.x, y: -$0.y) })
            map.applyTerritoryColors(nodeTints(frozen))
        }
    }

    /// ★ PLACE ON MEANING, NOT ON CREATION. A node is added to the corpus the moment capture opens —
    /// deliberately, for autosave / crash-recovery / sync — so the drift at creation runs against an
    /// EMPTY node and reports `no-vector`. `addedID` is non-nil exactly once, so nothing ever placed
    /// it again and the content-free position was permanent.
    ///
    /// The card-gist vector — what `languageVector` reads — is built ~500ms after the substrate
    /// lands (the card debounce), so "place when the substrate lands" re-drifted against a cache that
    /// did not yet hold the node and logged `no-vector` a second time. The trigger has to be CARD
    /// ADMISSION (`cardVectorAdmitted`), the one moment the warm cache actually holds this node.
    ///
    /// Re-placement is safe: `reblendMap` and the card-vector warm-reform already move every node
    /// this way, and `captureRestingState` re-runs at the end of every `syncNodes`, so resting
    /// positions, the annulus band and the pan-boundary disc all refresh off the new layout.
    private func placeNodeOnCardVectorAdmission(_ admitted: String?) {
        guard let admitted, territory != nil else { return }
        guard !store.canvasAnchorTags.isEmpty || hasUserCollections else { return }
        // The frozen layout never contained this node (drift writes into a LOCAL copy), so
        // `syncScene`'s `positions[newNodeID] == nil` guard is already true — passing the ID is
        // enough to re-run drift, now with a card vector in the warm cache to argmax on.
        syncScene(nodes: store.visibleNodes(in: scope), newNodeID: admitted)
        store.cardVectorAdmitted = nil
    }

    /// Appearance flip → re-push COLOUR only, never re-sync geometry.
    ///
    /// ORDER MATTERS. Set `appearanceIsLight` FIRST so the restyle resolves the new light/dark wash
    /// direction, THEN push the recomputed territory tints via `applyTerritoryColors`, which sets the
    /// `territoryColors` dict and re-styles fill + wash + stroke together against the NEW palette in
    /// one pass. Routing the flip through `syncScene` (the old path) instead set the tint dict AFTER
    /// the didSet restyle, so the wash (`washHueShade(baseFill)`) was computed from the OLD hue — the
    /// "beat late" colour — and ran `animateSpriteIfNeeded` on every sprite, easing annulus-held orbs
    /// back toward rest for 1.5s (the "pucker"). No `syncNodes` here, so neither happens.
    ///
    /// The per-frame `u_wash_is_light` uniform (set in `update` from `appearanceIsLight`) flips the
    /// wash COMPOSITE immediately; non-territory orbs are re-tinted by the didSet's own
    /// `restyleUnfocusedOrbs`; the grid-warp uniforms are appearance-independent. So colour is the
    /// only thing that needs an explicit push.
    private func flipMapColorsForAppearance() {
        map.appearanceIsLight = (mapColorScheme == .light)
        // Non-Map / cold (no frozen formation): the didSet restyle above already re-tinted every orb
        // through `bubbleColor`'s substrate/neighborhood fallback — nothing territory-specific to push.
        guard let frozen = territory else { return }
        // Tints: sets the dict THEN restyles against the new palette (the ordering that fixes the
        // late wash). Same tints `syncScene` would compute for this frozen formation.
        map.applyTerritoryColors(nodeTints(frozen))
        // Label pill hexes are PER APPEARANCE and live in the SwiftUI overlay via `setTerritoryLabels`,
        // which only `syncScene` used to rebuild — so the colour-only path must re-push them. Built
        // identically to `syncScene`'s tag-anchored branch with no drifted node (a flip adds none).
        var membersByKey: [String: [String]] = [:]
        for (nodeID, key) in frozen.layout.nodeTerritory { membersByKey[key, default: []].append(nodeID) }
        let keyHex = territoryHexMap(frozen.slots)
        let labels = frozen.layout.territories.compactMap { t -> CorpusPhysicsScene.TerritoryLabel? in
            guard let members = membersByKey[t.key], !members.isEmpty else { return nil }
            return CorpusPhysicsScene.TerritoryLabel(
                key: t.key, name: t.name,
                colorHex: keyHex[t.key] ?? "#BBBBBB", memberIDs: members
            )
        }
        map.setTerritoryLabels(labels)
    }

    /// Re-derive Map positions + tint live (weight or tint-toggle change — a
    /// DELIBERATE map action, so it re-forms the frozen cache).
    private func reblendMap() {
        guard !store.canvasAnchorTags.isEmpty || hasUserCollections else { return }
        let nodes = store.visibleNodes(in: scope)
        formTerritories(nodes: nodes, trigger: "reblend")
        guard let frozen = territory else { return }
        map.rearrangeToPositions(frozen.layout.positions.mapValues { CGPoint(x: $0.x, y: -$0.y) })
        map.applyTerritoryColors(nodeTints(frozen))
    }

    /// Shift a base color within its hue family — brightness (+ a touch of
    /// saturation) by `t` (0 dimmer/older → 1 brighter/newer). Hue is anchored.
    private func familyTint(_ base: UIColor, _ t: Double) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard base.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return base }
        let nb = min(1.0, max(0.40, b * CGFloat(0.78 + 0.44 * t)))
        let ns = min(1.0, max(0.0, s * CGFloat(1.05 - 0.15 * t)))
        return UIColor(hue: h, saturation: ns, brightness: nb, alpha: a)
    }

    /// White-flash fix (queue.md:879): false until the SpriteView's scene has
    /// rendered its first frame, so the map content (orbs + labels) is revealed
    /// over the correct `mapBackground` instead of the host's opaque mount-backing.
    @State private var mapContentRevealed = false

    /// 2d · stage 2 · 2.0 — the Map's owner: its model, and the renderer (today's SpriteKit scene, made by the controller
    /// as this view made it). Every call into the Map goes through it.
    @State private var map = MapController()
    /// 2d · 2.3 — the Map view mounted (set after a flip, so the body mounts the other view).
    @State private var mapRendererMounted: MapRendererChoice = MapRendererChoice.current

    // MARK: - Body

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        canvasWithLateObservers
            // Live theme flip → push the authoritative colorScheme into the scene
            // (the orb-desync fix). Placed on `body` — a light chunk — so the
            // observer chains stay within the type-checker's budget.
            .onChange(of: mapColorScheme) { _, _ in
                // ★ A flip is a COLOUR-ONLY event — tints, label-pill hexes, and the wash — nothing
                // geometric. It used to route through `syncScene`, which ran `animateSpriteIfNeeded`
                // on every sprite: any orb the viewport annulus was holding off-rest got eased back
                // toward rest over 1.5s while the band loop pulled it out again (the ~1s "pucker"),
                // and the wash landed a beat late (the didSet restyle ran before the tint dict
                // updated, so `washHueShade` used the OLD hue). `flipMapColorsForAppearance` re-pushes
                // colour without `syncNodes`, so no geometry animation fires and the wash is computed
                // against the new palette in one pass.
                flipMapColorsForAppearance()
            }
            // Mac batch E6 — a collection's chosen colour changed (here or on another device): the same colour-only push.
            .onChange(of: store.collectionColors) { _, _ in flipMapColorsForAppearance() }
            // Brief AG3 — publish "the Map has settled" for the first-run callouts.
            .onChange(of: mapSettledForCallouts, initial: true) { _, settled in
                router.mapSettled = settled
            }
            .task(id: mapContentRevealed) {
                // Fallback so a territory that stays provisional can never strand the callouts.
                guard mapContentRevealed else { return }
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { mapSettleFallback = true }
            }
            .onDisappear {
                router.mapSettled = false
                mapSettleFallback = false
            }
    }

    /// Brief AG3 — settled = first frame rendered and, when the Map is in territory mode, the
    /// card-basis territories formed (not the provisional cold-start pass). 3 s fallback.
    @State private var mapSettleFallback = false
    private var mapSettledForCallouts: Bool {
        guard mapContentRevealed else { return false }
        if mapSettleFallback { return true }
        guard !store.canvasAnchorTags.isEmpty || hasUserCollections else { return true }
        return territory.map { !$0.provisional } ?? false
    }

    // Body observers are split across two computed properties purely to keep
    // each modifier chain within the Swift type-checker's budget (same reason
    // `canvasStack` is extracted). Order is preserved; behavior is unchanged.
    private var canvasWithEarlyObservers: some View {
        NavigationStack(path: $navigationPath) {
            canvasStack
        }
        .macInstantNavigation(navigationPath.count)   // E fix-up 6 (M7)
        #if DEBUG
        // live-44 — the `-AuraSizeScript` "add an entry" step: a real store add (as Capture does), so the Map syncs it in.
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("AuraSizeAddEntry"))) { _ in
            Task {
                let now = Date()
                await store.addNode(Node(id: UUID().uuidString, createdAt: now, updatedAt: now, title: "Aura size probe",
                                         summary: "", tags: [], entrySchemaVersion: 1), position: .zero)
            }
        }
        #endif
        .onAppear {
            // Push the authoritative light/dark into the scene so the orbs stop
            // reading it through a nil-prone `view?.traitCollection` (dropped
            // transmission on Analyze re-formation). Same signal as AppearancePalette.
            map.appearanceIsLight = (mapColorScheme == .light)
            // White-flash fix (queue.md:879): reveal the SpriteView + labels only
            // once the scene has actually rendered its first frame, so its opaque
            // mount-backing (the gray/white flash) never shows — the correct
            // `mapBackground` covers the gap. Fires immediately if the scene has
            // already rendered (set-after-render race guard in the scene).
            mapContentRevealed = false
            map.onFirstRender = {
                withAnimation(.easeOut(duration: 0.2)) { mapContentRevealed = true }
            }
            map.canvasState = canvasState
            map.selection = selection
            map.store = store   // 2d · stage 3 · 3.2 — the new Map's Good Flow stills (an entry's region slot)
            store.canvasState = canvasState
            #if DEBUG
            // live-26 (3b) — `-MapCardNode <id>`: open that entry's card on the Map (the popover still), as a tap would.
            if let id = UserDefaults.standard.string(forKey: "MapCardNode") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { canvasState.cardedNodeID = id }
            }
            #endif
            store.detailViewDepth = navigationPath.count
            previousNodeIDs = Set(store.filteredNodes(in: scope).map { $0.id })
            // .onAppear RENDERS — it must never re-derive territories. A
            // view-lifecycle event (e.g. returning from the capture sheet, which
            // re-presents the canvas underneath) would otherwise rebuild every
            // territory from zero — the cancel shift. syncScene forms ONCE on cold
            // start (territory == nil); a valid cache is only rendered. Deliberate
            // re-formation is Analyze/idle/anchor/weights/batch — not appear.
            syncScene(nodes: store.visibleNodes(in: scope))
            map.refreshSelectionOutlines()
            kickOffSubstrateAutoFitIfNeeded()
            kickOffClusterLabelingIfNeeded()
            warmCardVectorsThenReform()
            #if DEBUG
            // Sample-map bake — capture the SETTLED displayed territory to disk for baking.
            if ProcessInfo.processInfo.arguments.contains("-ExportLayout") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 14) { exportDisplayedTerritory() }
            }
            #endif
        }
        .onChange(of: store.territoryFormationRequest) { _, _ in
            // DELIBERATE re-formation — Analyze button / idle fallback bumped the
            // signal (runCorpusAnalysis). This is the only reactive path allowed
            // to re-territorialize; capture/cancel reuse the frozen formation.
            formTerritories(nodes: store.visibleNodes(in: scope), trigger: "analyze")
            syncScene(nodes: store.visibleNodes(in: scope))
        }
        .onChange(of: store.nodes) { old, newNodes in
            // Observe the broad signal (raw nodes) so collection scopes still
            // pick up membership changes that don't visibly add/remove from
            // the scope. Compare scoped IDs so `addedID` correctly fires the
            // drop-in animation only for nodes that landed in this canvas.
            let scopedNew = store.nodes(in: scope)
            let newIDs = Set(scopedNew.map { $0.id })
            // 2d · 1.1 — the smallest new id, not `Set.first` (whose pick changed per launch: on the Sample seed, where every
            // entry arrives at once, a different orb got the newcomer drop-in + halo each launch).
            let addedID = newIDs.subtracting(previousNodeIDs).min()
            previousNodeIDs = newIDs
            print("[Canvas] onChange(nodes): \(old.count)→\(newNodes.count), addedID=\(addedID ?? "nil"), visibleNodes=\(store.visibleNodes(in: scope).count), layoutPositions=\(store.canvasLayout.positions.count)")
            syncScene(nodes: store.visibleNodes(in: scope), newNodeID: addedID)
            kickOffSubstrateAutoFitIfNeeded()
        }
        .onChange(of: store.cardVectorAdmitted) { _, admitted in
            placeNodeOnCardVectorAdmission(admitted)
        }
        .onChange(of: spriteDisplaySignature) { _, _ in
            // Commit 3 — a sprite's rendered fields (title/summary/color) changed
            // (e.g. enrichment wrote a title) but `Node.==` hid it from the nodes
            // observer above. Re-sync so `updateNodeSprite` re-rasterizes the
            // changed sprite. Reuses the frozen territory cache — no reshuffle.
            syncScene(nodes: store.visibleNodes(in: scope))
        }
        .onChange(of: SubstrateLayoutService.shared.generation) { _, _ in
            // SB139 Stage 4c1 — fit/load/clear in the substrate service bumps
            // `generation`. Re-sync so substrate-derived positions replace
            // legacy ones (or vice versa on clear).
            syncScene(nodes: store.visibleNodes(in: scope))
            // SB139 Stage 4c2 commit D — kick off FM label generation for any
            // persistent clusters whose registry identity has no label yet.
            // Gated by `labelMissingClusters` on identity.label == nil so a
            // re-fit on the same membership is a no-op. Summary closure
            // resolves through the live store so a node summary updated
            // between fits is reflected in the prompt.
            kickOffClusterLabelingIfNeeded()
        }
        .onChange(of: store.filteredNodes) { old, filtered in
            // Re-sync when filter state changes (tag filter, type filter, etc.)
            print("[Canvas] onChange(filteredNodes): \(old.count)→\(filtered.count), visibleNodes=\(store.visibleNodes(in: scope).count)")
            syncScene(nodes: store.visibleNodes(in: scope))
        }
        .onChange(of: store.tags) { _, _ in
            syncScene(nodes: store.visibleNodes(in: scope))
        }
        // 1.1-C (C3) — "Show private" / hidden again, or an entry flagged Private: the Map drops or regains it.
        .onChange(of: store.hiddenNodeIDs) { _, _ in
            syncScene(nodes: store.visibleNodes(in: scope))
        }
    }

    private var canvasWithLateObservers: some View {
        canvasWithEarlyObservers
        // Tag-anchored Map — migration. When the anchor SET changes (designate /
        // demote), animate existing sprites to their new territory homes (or
        // back to the canonical layout when the last anchor is demoted). `syncScene`
        // above already refreshed `positionMap` for new sprites; this moves the
        // ones already on screen so nothing teleports.
        .onChange(of: store.tags.filter(\.isCanvasAnchor).map(\.id.uuidString).sorted()) { _, _ in
            // Designating/demoting an anchor is a DELIBERATE map action → re-form.
            let nodes = store.visibleNodes(in: scope)
            if store.canvasAnchorTags.isEmpty && !hasUserCollections {
                // No territories left → animate back to the canonical layout and
                // clear the tint + frozen cache.
                territory = nil
                let sk = store.canvasLayout.positions.mapValues { CGPoint(x: $0.x, y: -$0.y) }
                map.rearrangeToPositions(sk)
                map.applyTerritoryColors([:])
            } else if let restored = restoredTerritory(nodes: nodes) {
                // 1.0r S1d — the anchors ARRIVING with the library at launch (none → the loaded set) is not a
                // user's anchor change: the saved layout still matches the whole corpus, so it is restored, not
                // re-formed. (A real designate / demote changes the anchor set, so the signature can't match.)
                territory = restored
                print("[Territory] anchor-change matches the saved layout — restored, no re-form")
                syncScene(nodes: nodes)
            } else {
                formTerritories(nodes: nodes, trigger: "anchor-change")
                // ★ Route through syncScene (not just rearrangeToPositions) so the freshly-formed
                // territory becomes the DURABLE `positionMap` + resting positions. This is the anchors-
                // load-after-mount path (a cold launch: anchors arrive from disk/iCloud a beat after the
                // canvas appears, firing this onChange). rearrangeToPositions only runs a transient
                // SKAction move — it leaves each node's RESTING home at the ±60 fallback, so the map
                // eased back into the overlapping blob until Analyze forced a full resync. syncScene
                // reads the now-non-nil `territory`, writes real positions into `positionMap`, and
                // refreshes resting positions — the layout sticks with no user action.
                syncScene(nodes: nodes)
            }
        }
        // Tag-anchored Map — re-blend live as the gravity weights (and tint
        // toggle) are dialed.
        .onChange(of: [wCollection, wAnchor, wLanguage, wBacklink]) { _, _ in
            reblendMap()
        }
        .onChange(of: tintByRecency) { _, _ in reblendMap() }
        // Brief BF addendum — Orb-font switch: rebuild every orb title in the new face,
        // in place (no territory re-form, no orb movement, warp/LOD untouched).
        .onChange(of: orbFontRaw) { _, _ in map.reloadOrbTitles() }
        .onChange(of: store.filterState.sortOrder) { _, newOrder in
            rearrangeForSortOrder(newOrder, nodes: store.visibleNodes(in: scope))
        }
        .onChange(of: store.canvasNeedsSync) { _, _ in
            // Fired by batchImportText after canvasLayout is updated with all new positions.
            // Belt-and-suspenders: ensures the scene reflects the final store state even if
            // the per-node onChange chain was coalesced or ran before canvasLayout was ready.
            // Batch import is a DELIBERATE bulk placement → re-form territories so the
            // imported nodes land in geography (single-node drift can't cover a bulk add).
            previousNodeIDs = Set(store.nodes(in: scope).map { $0.id })
            print("[Canvas] canvasNeedsSync: forcing full resync — visibleNodes=\(store.visibleNodes(in: scope).count) layoutPositions=\(store.canvasLayout.positions.count) sprites=\(map.spriteCount)")
            formTerritories(nodes: store.visibleNodes(in: scope), trigger: "batch-resync")
            syncScene(nodes: store.visibleNodes(in: scope))
            print("[Canvas] canvasNeedsSync: after syncScene sprites=\(map.spriteCount)")
        }
        .onChange(of: canvasState.drilledInto) { oldValue, newValue in
            // Drill-down state changed — resync to show only child nodes or full canvas
            print("[Canvas] onChange(drilledInto): \(newValue ?? "nil"), visibleNodes=\(store.visibleNodes(in: scope).count)")

            // Find Über-node position for expansion animation
            let expandingFrom: CGPoint?
            // (The Über-node's place; the physics frozen for 0.5 s during the transition — `MapController.beginDrill`.)
            if let drilledClusterID = newValue, let p = map.beginDrill(into: drilledClusterID) {
                expandingFrom = p
            } else {
                expandingFrom = nil
            }

            syncScene(nodes: store.visibleNodes(in: scope), expandingFrom: expandingFrom)
        }
        .onChange(of: canvasState.pendingNavigationNodeID) { _, nodeID in
            guard let nodeID, let node = store.nodes.first(where: { $0.id == nodeID }) else { return }
            #if targetEnvironment(macCatalyst)
            // 2d · stage 4 · 4.2 — Cards' rule on the new Map (row 22): opening an entry ends the Select mode.
            if map.model.config.cardsSelection, selection.isActive { MacSelLog.mark("open"); selection.exit() }
            #endif
            if nodeID != currentDetailNodeID {
                navigationPath.append(node)
                currentDetailNodeID = nodeID
            }
            canvasState.pendingNavigationNodeID = nil
        }
        .onChange(of: selection.isActive) { _, _ in
            map.refreshSelectionOutlines()
        }
        .onChange(of: selection.selected) { _, _ in
            map.refreshSelectionOutlines()
        }
    }

    // MARK: - Canvas stack (extracted to keep body type-checkable)

    private var canvasStack: some View {
        canvasZStack
            .animation(.spring(response: 0.28), value: store.nodes(in: scope).isEmpty)
            .animation(.spring(response: 0.28), value: canvasState.selectedNodeID)
            .navigationDestination(for: Node.self) { node in
                NodeDetailView(nodeID: node.id)
                    .navigationTransition(.zoom(sourceID: node.id, in: zoomNamespace))
            }
            // In-detail link-following (backlinks, suggestion preview) STACKS
            // here — a standard push (no zoom source) so back returns to the
            // originating detail. See `NodeDetailRoute`.
            .navigationDestination(for: NodeDetailRoute.self) { route in
                NodeDetailView(nodeID: route.nodeID, focusEntryID: route.entryID)
            }
            .appSheet(item: $localTagSuggestions) { context in
                tagCreationSheet(context: context)
            }
            .alert("Rename cluster", isPresented: Binding(
                get: { clusterBeingRenamedID != nil },
                set: { if !$0 { clusterBeingRenamedID = nil } }
            )) {
                TextField("Label", text: $clusterRenameDraft)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled(false)
                Button("Cancel", role: .cancel) {
                    clusterBeingRenamedID = nil
                    clusterRenameDraft = ""
                }
                Button("Save") {
                    commitClusterRename()
                }
            } message: {
                Text("Up to 32 characters. The FM label service will not overwrite a manual rename — use Clear label to re-open it.")
            }
            .onChange(of: store.pendingTagSuggestions) { _, new in
                if let new, localTagSuggestions == nil { localTagSuggestions = new }
            }
            // §3 — Librarian search ROW tap pops the detail so the camera fly
            // lands on the visible map (it flies UNDER a pushed detail otherwise).
            // No-op at root.
            .navigationHistory($navigationPath)   // Mac batch C1 — Go › Back / Forward
            .onDismissDetailRequest("CanvasView") { navigationPath = NavigationPath() }
            .onChange(of: router.pendingNodeNavigationID) { _, newValue in
                guard let id = newValue,
                      let node = store.nodes.first(where: { $0.id == id })
                else { return }
                if id != currentDetailNodeID {
                    // Atomic wholesale assignment — single state mutation, so
                    // there's no transient depth-0 frame between removeLast and
                    // append (which let chrome bleed and let rapid taps stack).
                    // Rapid-fire taps converge to last-write-wins at depth=1.
                    navigationPath = NavigationPath([node])
                    currentDetailNodeID = id
                }
                router.pendingNodeNavigationID = nil
            }
            // #3 — shared focus signal: Map flies the camera to the node's orb
            // in place (no view-mode switch, no Detail push).
            .onFocusRequest { id in
                map.focusNode(id)
            }
            // #3 focus highlight on Map — a persistent cyan ring around the
            // focused orb (leverages the batch-select ring primitive). Shown
            // while `focusedHighlightNodeID` is set, cleared (nil) on next touch.
            .onChange(of: router.focusedHighlightNodeID) { _, id in
                map.applyFocusOutline(nodeID: id)
            }
            .onAppear { map.applyFocusOutline(nodeID: router.focusedHighlightNodeID) }
            // Mac batch C2 — View › Zoom In / Out / to Fit (⌘+ ⌘− ⌘0; fix-up X10).
            .onAppear { router.mapShowing = true }
            .onDisappear { router.mapShowing = false }
            .onAppCommand("CanvasView.zoom") { c in
                // G3 — strictly the Map's: only while the Map is the place's visible view (Cards owns ⌘+ ⌘− ⌘0 then).
                guard [.zoomIn, .zoomOut, .zoomFit, .closePreview].contains(c), navigationPath.isEmpty,
                      store.filterState(for: scope).viewMode == .systemGraph else { return }
                if c == .closePreview { canvasState.cardedNodeID = nil; return }
                map.keyboardZoom(c)
            }
            .onChange(of: navigationPath.count) { _, newCount in
                // Authoritative depth signal. `navigationPath` only ever
                // contains Node values (the sole `.navigationDestination
                // (for: Node.self)`), so `count` is the detail depth.
                // ContentView's `isInDetailView` handler reads this for
                // first-enter/last-exit panel choreography.
                store.detailViewDepth = newCount
                // Back-out → root: clear so a subsequent tap on the
                // same node pushes a fresh detail view.
                if newCount == 0 { currentDetailNodeID = nil }
            }
    }

    /// The Map's SwiftUI ground (behind the SpriteKit view; the dark grid paints its own opaque ground over it).
    /// live-39: a ground dialled in the TestFlight tuner shows here too, so the mount frame matches.
    /// 1.1-B — a Pro custom background shows here too (the grid paints the same over it).
    @ViewBuilder private var mapGround: some View {
        #if DEBUG || TESTFLIGHT
        if mapColorScheme == .dark, MapGround.override(light: false) == nil, let m = AppearanceTuning.mapDark,
           m.ground != MapDarkTuning.today.ground {
            m.ground.color
        } else {
            AppearancePalette.libraryBackground(dark: mapColorScheme == .dark)
        }
        #else
        AppearancePalette.libraryBackground(dark: mapColorScheme == .dark)
        #endif
    }

    private var canvasZStack: some View {
        ZStack(alignment: .bottomTrailing) {
            mapGround
                .ignoresSafeArea()
                // ★ SYNCHRONISED SNAP (Brief H). The SpriteKit content (orbs, dots, labels' ink)
                // snaps its appearance imperatively; SwiftUI would otherwise cross-dissolve THIS
                // Color fill under the system appearance transition, giving the "dissolving ground
                // vs snapping content" mismatch T saw. Suppress the ground's implicit fade so ground
                // and content land on one appearance together. Scoped to `mapColorScheme` — this is
                // the ONLY appearance-driven animation we disable, and ONLY on the Map ground; Card
                // and List (pure SwiftUI) keep fading correctly. See ws-ios-polish (2026-09-16).
                .animation(nil, value: mapColorScheme)

            mapRendererView
            .ignoresSafeArea()
            .blur(radius: (canvasState.isZoomed || isDismissing) ? 8 : 0)
            .animation(.easeInOut(duration: 0.25), value: canvasState.isZoomed)
            // White-flash fix: hidden until the scene's first frame; the labels
            // below carry the same gate so orbs + labels appear together.
            // 2d · stage 2 fix-ups (E) — the new Map is not gated: its layer shows its own ground until its first frame
            // (no SpriteView mount backing to hide), so it is there from mount instead of a blank page + a 0.2 s fade.
            .opacity(mapContentRevealed || map.choice == .new ? 1 : 0)

            if store.nodes(in: scope).isEmpty {
                if store.libraryOpening {
                    LibraryOpeningNote().allowsHitTesting(false)   // library presence: not "Add one!" while it is read
                } else {
                    EmptyStateOverlay()
                        .transition(.opacity)
                }
            }

            // 2d · stage 3 · 3.8a — only where the Map writes the cluster centroids (today's); the new Map mounts none.
            if clusterLabelsAreSwiftUI {
                clusterLabelOverlay
                    .opacity(mapContentRevealed ? 1 : 0)
            }
            // 2d · 2.5 — the SwiftUI region pills only where the model publishes them (today's Map); the new Map draws
            // its pills in its Metal pass (`MapModel.Config.publishPills`).
            if pillsAreSwiftUI {
                territoryLabelOverlay
                    .opacity(mapContentRevealed ? 1 : 0)
            }
            focalEngagementOverlay
            nodeSummaryLayer
            // Mac D0.4 (T N1) — the hover tag draws above everything on the Map, region pills included.
            // Mac perf audit: the layer reads the tag itself. Read here, every hover-tag move (each frame an orb moves
            // under the pointer, e.g. while panning) re-ran this whole body. `-MacPerfAB oldhovertag` = as before.
            MapHoverTagLayer(state: canvasState, fixedTag: perfAB("oldhovertag") ? canvasState.hoverTag : nil)
                .allowsHitTesting(false)
                .ignoresSafeArea()
            drillDownBackButton
            #if DEBUG || DEVSWITCHES
            goodFlowMapTuner   // 2d · stage 3 · 3.4 — the new Map's Good Flow tuner (testing builds only)
            #endif

        }
    }

    #if DEBUG || DEVSWITCHES
    /// 2d · stage 3 · 3.4 — the "Good Flow" capsule and its panel, on the new Map only (it owns the only still pool).
    @ViewBuilder
    private var goodFlowMapTuner: some View {
        let _ = mapRendererMounted
        // Tuners put away (T 12-28) — only with "Good Flow tuner (testing)" on.
        if GoodFlowSettings.shared.tunerShown, map.choice == .new, let v = map.metalView {
            GoodFlowMapTunerOverlay(mapView: v)
        }
    }
    #endif

    /// 2d · stage 3 · 3.8a — the mounted Map's Config mounts the SwiftUI cluster-label layer (re-read after a flip).
    private var clusterLabelsAreSwiftUI: Bool {
        let _ = mapRendererMounted
        return map.model.config.swiftUIClusterLabels
    }

    /// 2d · 2.5 — the mounted Map's Config publishes the region pills to SwiftUI (re-read after a flip).
    private var pillsAreSwiftUI: Bool {
        let _ = mapRendererMounted
        return map.model.config.publishPills
    }

    /// 2d · stage 2 · 2.3 — exactly one Map view: today's `SpriteView`, or the new Metal Map (the switch "Map (testing)"
    /// › "Map"). Reading `MapRendererSwitch.shared.choice` here flips it live (`map.switchRenderer` first, below).
    @ViewBuilder
    private var mapRendererView: some View {
        let asked = MapRendererSwitch.shared.choice
        let _ = mapRendererMounted   // set after a flip: this view re-evaluates and mounts the controller's new view
        Group {
            if let scene = map.scene {
                SpriteView(
                    scene: scene,
                    preferredFramesPerSecond: 120,
                    options: [.allowsTransparency, .ignoresSiblingOrder],
                    debugOptions: mapDebugOptions,
                    shouldRender: { [scene] t in scene.shouldRenderTick(at: t) }   // sweep 2b · 2.1: Mac paces the Map by display ticks
                )
                .id(ObjectIdentifier(scene))
            } else if let v = map.metalView {
                MapMetalRepresentable(view: v)
                    .id(ObjectIdentifier(v))
            }
        }
        .onChange(of: asked) { _, c in
            map.switchRenderer(to: c)
            mapRendererMounted = map.choice
            map.applyFocusOutline(nodeID: router.focusedHighlightNodeID)
            map.refreshSelectionOutlines()
        }
    }

    @ViewBuilder
    private var drillDownBackButton: some View {
        if let drilledClusterID = canvasState.drilledInto,
           let cluster = store.uberNodeCache?.clusters.first(where: { $0.id == drilledClusterID }) {
            VStack {
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            canvasState.drilledInto = nil
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .semibold))
                            Text(cluster.title)
                                .font(appFont.font(size: 14, weight: .medium, relativeTo: .subheadline))
                        }
                        // Light-mode convergence — adaptive ink (dark `#FFFFFF`,
                        // light `#232A2E`) on the already-adaptive `.ultraThinMaterial`
                        // drill-down pill; was hardcoded `.white` (illegible on the
                        // cream map in light).
                        .foregroundStyle(AppearancePalette.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .macPlainButton()   // E fix-up 6 (M3): no Mac bezel behind its own shape
                    .padding(.leading, 16)
                    .padding(.top, 60)
                    Spacer()
                }
                Spacer()
            }
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    private func tagCreationSheet(context: TagSuggestionContext) -> some View {
        TagCreationSheet(context: context)
            .onDisappear {
                store.pendingTagSuggestions = nil
                localTagSuggestions = nil
            }
    }

    /// Open the rename alert for `pid`, seeding the draft from the
    /// current label so the user can edit in place. Kept available for
    /// when rename gets a real surface (long-press on cluster dot,
    /// settings list); not currently called now that the SwiftUI label
    /// overlay has been migrated into the SpriteKit scene.
    private func beginRenamingCluster(_ pid: UUID) {
        clusterRenameDraft = SubstrateClusterRegistry.shared.label(for: pid) ?? ""
        clusterBeingRenamedID = pid
    }

    /// Commit the rename draft. Trims whitespace, drops empty input
    /// (treat as cancel), caps at 32 chars to keep the badge tidy.
    /// Stamps `.user` source so the FM label service will not overwrite
    /// it on subsequent passes; a separate "Clear label" gesture
    /// re-opens the identity to `.fm` regeneration.
    private func commitClusterRename() {
        defer {
            clusterBeingRenamedID = nil
            clusterRenameDraft = ""
        }
        guard let pid = clusterBeingRenamedID else { return }
        let trimmed = clusterRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let capped = String(trimmed.prefix(32))
        SubstrateClusterRegistry.shared.setLabel(persistentID: pid, label: capped, source: .user)
    }

    /// Tag-colored gradient that tracks the focal node during honeycomb engagement.
    /// SpriteKit owns the geometry (position, scale via lens); CanvasState bridges
    /// position and diameter here continuously, including through preCollapse and
    /// disengaging via `disengagingFocalNodeID` so the overlay shrinks with the
    /// sprite as it eases back into the corpus instead of cutting at full size.
    /// Hidden during zoom — `nodeSummaryLayer` morphs in with the same gradient
    /// and takes over.
    /// Title/summary text renders HERE (the SpriteKit sprite + its child
    /// titleLabel are alpha-0 during engagement, and `swapToFocalTexture` no
    /// longer rasterizes focal text). The type is drawn at the FINAL focal size
    /// (`focalNodeFinalDiameter`) so it doesn't reflow as the node grows, with a
    /// single opacity crossfade in on engage / out on release.
    /// E fix-up 5 (L2) — its own view: the morph writes the card's size, progress and position every frame, and while
    /// this was a computed property of CanvasView those reads made the whole CanvasView body (and its observers) run
    /// every morph frame — on the Mac the open ran at 30–40 fps, stretching the per-frame morph to ~0.55 s.
    private var focalEngagementOverlay: some View {
        MapFocalOverlay(canvasState: canvasState, isDismissing: isDismissing, cardDragY: $cardDragY, map: map)
    }

    @ViewBuilder
    private var nodeSummaryLayer: some View {
        if (canvasState.isZoomed || isDismissing),
           let id = canvasState.selectedNodeID,
           let node = store.nodes.first(where: { $0.id == id }) {
            // Full-screen tap target for dismiss
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { map.resetZoom() }
                .ignoresSafeArea()

            // Detail content overlay positioned at screen center
            NodeDetailOverlay(
                node: node,
                canvasState: canvasState,
                isDismissing: $isDismissing,
                navigationPath: $navigationPath,
                map: map
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .transition(.opacity)
        }
    }

    /// Per-cluster "background context" labels — frosted `.ultraThinMaterial`
    /// pills with serif type, positioned at each bag's screen-space
    /// centroid (bridged from CorpusPhysicsScene via
    /// `canvasState.clusterCentroidScreenPositions`).
    ///
    /// Why SwiftUI instead of SK: `.ultraThinMaterial` is not raw-SK
    /// reproducible without a custom render pass, and that's the visual
    /// the user wants. Tradeoffs (flagged in `syncClusterCentroidsToCanvasState`):
    /// labels render above strands too (SwiftUI overlay can't sit
    /// between SK z-bands) and read centroids 1 frame stale on fast pan.
    ///
    /// Declutter: greedy, largest-bag-first; ties broken by uuidString
    /// for determinism. A candidate is skipped if its bbox intersects
    /// an already-placed candidate's bbox (+ small halo). Off-screen
    /// candidates are dropped so they don't suppress on-screen
    /// neighbors.
    ///
    /// `TimelineView(.animation)` forces a SwiftUI re-render every
    /// frame so the overlay reads the latest centroid write from the
    /// SK update tick instead of waiting on an @Observable propagation
    /// scheduled for next runloop hop.
    @ViewBuilder
    private var clusterLabelOverlay: some View {
        MapRestTimeline(canvasState: canvasState) {
            ClusterLabelLayer(
                positions: canvasState.clusterCentroidScreenPositions,
                memberCounts: bagMemberCounts()
            )
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    /// Tag-anchored Map — territory name pills as real `.ultraThinMaterial`
    /// glass above the SpriteKitView (same overlay pattern + rationale as the
    /// cluster labels). Positions are bridged screen-space centroids, refreshed
    /// every frame via `TimelineView(.animation)`.
    @ViewBuilder
    private var territoryLabelOverlay: some View {
        MapRestTimeline(canvasState: canvasState) {
            TerritoryLabelLayer(labels: canvasState.territoryLabels)
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    /// Pulls per-persistent-cluster member counts off the live bag
    /// layout for declutter prioritization. Empty when no fit is
    /// loaded; the overlay handles that as "no labels to draw".
    private func bagMemberCounts() -> [UUID: Int] {
        guard let bags = SubstrateLayoutService.shared.bagLayout?.bags else { return [:] }
        var out: [UUID: Int] = [:]
        out.reserveCapacity(bags.count)
        for bag in bags { out[bag.persistentClusterID] = bag.memberCount }
        return out
    }

    private func rearrangeForSortOrder(_ order: SortOrder, nodes: [Node]) {
        guard !nodes.isEmpty else { return }
        var positions: [String: CGPoint] = [:]

        switch order {
        case .recency, .alphabetical:
            // Spiral outward from center — index 0 (most recent / first in
            // sort order) near center. Alphabetical sort is a list/grid
            // concern with no spatial meaning in the System Graph; route it
            // through the same neutral spiral as `.recency` so the graph
            // surfaces a default arrangement without lying about ordering.
            let goldenAngle = 2.399963229728653  // radians ≈ 137.5°
            for (index, node) in nodes.enumerated() {
                let angle = Double(index) * goldenAngle
                let radius = 40.0 + sqrt(Double(index)) * 38.0
                positions[node.id] = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            }

        case .thematic:
            // Group by primary tag; arrange group centers in a ring, nodes within each group
            // in a smaller circle around the group center.
            let groups = Dictionary(grouping: nodes) { $0.tags.first ?? "" }
            let tagKeys = groups.keys.sorted()
            let groupCount = tagKeys.count
            let groupRadius = groupCount > 1 ? max(160.0, Double(groupCount) * 55.0) : 0.0
            for (gi, tag) in tagKeys.enumerated() {
                let groupAngle = groupCount > 1
                    ? Double(gi) / Double(groupCount) * 2 * .pi
                    : 0.0
                let cx = cos(groupAngle) * groupRadius
                let cy = sin(groupAngle) * groupRadius
                let members = groups[tag] ?? []
                let innerRadius = max(35.0, Double(members.count) * 12.0)
                for (ni, node) in members.enumerated() {
                    let nodeAngle = members.count > 1
                        ? Double(ni) / Double(members.count) * 2 * .pi
                        : 0.0
                    positions[node.id] = CGPoint(
                        x: cx + cos(nodeAngle) * innerRadius,
                        y: cy + sin(nodeAngle) * innerRadius
                    )
                }
            }
        }

        map.rearrangeToPositions(positions)
    }

    /// True when there's at least one user (non-system) collection — collections
    /// are gravity territories, so the Map activates for them even without anchors.
    private var hasUserCollections: Bool {
        store.collections.contains {
            !$0.isCorpus && !$0.isJournal && $0.id != NodeCollection.librarianSessionsID
        }
    }

    /// Territory key → designed palette colour, resolved from the territory's persisted SLOT.
    ///
    /// ★ Was `palette[i % count]` over the territories array — i.e. colour by ARRAY POSITION. That
    /// array is sorted alphabetically by key (`TagTerritoryLayout.swift:191`), so a territory
    /// blinking in or out shifted every index after it and recoloured the map. Slot claims are held
    /// for life, so position no longer has anything to do with colour.
    private func territoryColorMap(_ slots: [String: Int]) -> [String: UIColor] {
        let isLight = mapColorScheme != .dark
        return Dictionary(uniqueKeysWithValues: slots.map { ($0.key, territoryBase($0.key, slot: $0.value, isLight: isLight)) })
    }

    /// Map layout radii — mirror the substrate path's documented fallback chain
    /// (`store.nodeRadii[id]` → `min(30 + 4×(items−1), 60)`, then `× 1.15 + 0.5`
    /// visual inflation) so TagTerritoryLayout is never blind to big nodes' real
    /// extent. `store.nodeRadii` is NOT persisted — on a fresh launch it starts
    /// empty and only fills after capture/import, so passing it raw left big
    /// nodes (Project: AirPad) packed as default-radius and overlapping at rest.
    /// THE EMPTY-nodeRadii-ON-LAUNCH TRAP — 2nd occurrence (1st was substrate 4c1.3).
    private func mapLayoutRadii(for nodes: [Node]) -> [String: CGFloat] {
        var out: [String: CGFloat] = [:]
        out.reserveCapacity(nodes.count)
        for node in nodes {
            let geometric: CGFloat
            if let r = store.nodeRadii[node.id] {
                geometric = r
            } else {
                let extra = CGFloat(max(0, node.items.count - 1)) * 4.0
                geometric = min(30.0 + extra, 60.0)
            }
            // ×OrbTuning.sizeScale (default 1.0) so the layout spaces grown orbs
            // proportionally — same scale the scene applies to the visual radius,
            // keeping spacing coupled to size. Layout math unchanged; only its input.
            out[node.id] = (geometric * 1.15 + 0.5) * CorpusPhysicsScene.OrbTuning.sizeScale
        }
        return out
    }

    /// Territory key → palette HEX, resolved from the SAME slot the tint uses, so the pill stroke
    /// and the node tint cannot drift apart. Hex literal for the label overlay, per the colourblind
    /// house rule.
    private func territoryHexMap(_ slots: [String: Int]) -> [String: String] {
        let isLight = mapColorScheme != .dark
        let out = Dictionary(uniqueKeysWithValues: slots.map { k, slot in
            (k, CollectionColors.collectionID(territoryKey: k).flatMap { CollectionColors.retired ? nil : store.collectionColorHex($0) }.flatMap(CollectionColors.normalized)
                ?? RegionPalette.hex(isLight: isLight, slot: slot))
        })
        #if DEBUG
        MapColorProbe.labelHex = out
        #endif
        return out
    }

    private func syncScene(nodes: [Node], newNodeID: String? = nil, expandingFrom: CGPoint? = nil) {
        print("[Canvas] syncScene: \(nodes.count) nodes, expandingFrom=\(expandingFrom != nil), sprites before=\(map.spriteCount)")

        let tagColorMap = Dictionary(
            store.tags.compactMap { tag -> (String, UIColor)? in
                guard let color = UIColor(hex: tag.colorHex) else { return nil }
                return (tag.name, color)
            },
            uniquingKeysWith: { first, _ in first }
        )

        // Compute layout: radial when drilled in, substrate when flag on +
        // fitted, canonical otherwise.
        let layoutPositions: [String: CanvasPosition]
        var territoryColors: [String: UIColor] = [:]
        var territorySlots: [String: Int] = [:]   // node → territory index (for RegionPalette families, commit 2)
        var territoryLabels: [CorpusPhysicsScene.TerritoryLabel] = []
        if let drilledClusterID = canvasState.drilledInto,
           store.uberNodeCache?.clusters.first(where: { $0.id == drilledClusterID }) != nil,
           let centerPos = expandingFrom {
            // Radial layout around Über-node position
            layoutPositions = computeRadialLayout(nodes: nodes, center: centerPos)
        } else if !store.canvasAnchorTags.isEmpty || hasUserCollections {
            // Tag-anchored Map (gravity model). REUSE the frozen formation —
            // never re-derive here (this runs on the interaction clock). A
            // newly captured node DRIFTS into the frozen geography at its
            // best-fit centroid; every existing node keeps its frozen position,
            // tint, and territory. Re-formation happens only on deliberate
            // triggers (see `formTerritories`).
            // 1.0r S1d — never form from ZERO entries (a fresh install's Map mounts before the sample is seeded):
            // an empty formation is non-nil, so the seeded corpus would land in it with no positions (the pile).
            if territory == nil, !nodes.isEmpty {
                // MAP-RELAYOUT FIX: restore the persisted card-basis geography
                // verbatim when it still matches the inputs (placed instantly
                // below, no reform, no animation). The common launch path.
                if let restored = restoredTerritory(nodes: nodes) {
                    territory = restored
                } else if SubstrateLayoutService.shared.cardVectors != nil {
                    // Cache ALREADY warm (mid-session canvas re-entry where the persisted snapshot
                    // no longer matches): form once, synchronously, on the card basis — instant, no
                    // flash, no throwaway legacy pass.
                    formTerritories(nodes: nodes, trigger: "cold-start")
                } else {
                    // ★ LAUNCH-BLOCKER FIX (2026-09-17): cache COLD, genuine cold launch, no restorable
                    // snapshot AND no `canvas_layout.json` (fresh install / seeded sample). The old code
                    // formed NOTHING here and fell through to `store.canvasLayout.positions` — which is
                    // EMPTY on a fresh install, so every node took the ±60 random fallback in
                    // `storedPosition` and the whole Map came up as one overlapping blob until the user
                    // pressed Analyze. Instead, form a PROVISIONAL anchor-basis layout NOW (synchronous,
                    // card vectors not required — TagTerritoryLayout places by anchor/collection), so the
                    // first frame is a real territory map. Marked `provisional` so the async
                    // `warmCardVectorsThenReform` still re-forms on the card basis and persists over it;
                    // formTerritories does NOT persist a cold-cache form, so this placeholder never sticks.
                    formTerritories(nodes: nodes, trigger: "cold-start-provisional", provisional: true)
                }
            }
            if let frozen = territory {
                let layout = frozen.layout
                var positions = layout.positions
                var colors = nodeTints(frozen)
                var membersByKey: [String: [String]] = [:]
                for (nodeID, key) in layout.nodeTerritory {
                    membersByKey[key, default: []].append(nodeID)
                }
                // Territory slot per node — the SAME claim map the tint and the pill stroke resolve
                // through, so the scene can never be handed a slot that disagrees with what is drawn.
                for (nodeID, key) in layout.nodeTerritory { if let s = frozen.slots[key] { territorySlots[nodeID] = s } }
                // Drift the newly captured node into the frozen formation.
                if let newNodeID, positions[newNodeID] == nil,
                   let newNode = nodes.first(where: { $0.id == newNodeID }) {
                    let placement = TagTerritoryLayout.driftPlacement(
                        for: newNode, anchors: store.canvasAnchorTags,
                        collections: store.collections, weights: mapWeights, in: layout
                    )
                    positions[newNodeID] = placement.position
                    // If the sprite is already on screen (re-placement once its vector landed), ease
                    // it to the new home rather than leaving it where it was created — `syncNodes`
                    // only positions sprites it CREATES. Same 0.55s move `reblendMap` uses: the
                    // settling vocabulary the map already has, not a new animation. No-op when the
                    // sprite doesn't exist yet (`rearrangeToPositions` guards on that).
                    map.rearrangeToPositions([
                        newNodeID: CGPoint(x: placement.position.x, y: -placement.position.y)
                    ])
                    if let key = placement.key {
                        membersByKey[key, default: []].append(newNodeID)
                        if let slot = frozen.slots[key] {
                            let dates = nodes.map { $0.updatedAt.timeIntervalSince1970 }
                            let minD = dates.min() ?? 0
                            let span = max(1, (dates.max() ?? 1) - minD)
                            let base = territoryBase(key, slot: slot, isLight: mapColorScheme != .dark)
                            colors[newNodeID] = familyTint(base, nodeShade(newNodeID, node: newNode,
                                                                          minD: minD, span: span))
                        }
                    }
                }
                layoutPositions = positions
                territoryColors = colors
                let keyHex = territoryHexMap(frozen.slots)   // flat family anchor — label pill stroke
                territoryLabels = layout.territories.compactMap { t in
                    guard let members = membersByKey[t.key], !members.isEmpty else { return nil }
                    return CorpusPhysicsScene.TerritoryLabel(
                        key: t.key,
                        name: t.name,
                        colorHex: keyHex[t.key] ?? "#BBBBBB",
                        memberIDs: members
                    )
                }
            } else {
                // No territories in this corpus/config — canonical positions.
                layoutPositions = store.canvasLayout.positions
            }
        } else if FeatureFlags.substrateLayout,
                  let placements = SubstrateLayoutService.shared.canvasPlacements() {
            // SB139 Stage 4c1 — substrate-as-baseline. Below the auto-fit
            // threshold or before a model lands, `canvasPlacements()`
            // returns nil and the canonical legacy path runs silently.
            let truth = SubstrateCanvasLayoutAdapter.map(placements)
            // SB139 Stage 4c1.3 — one-shot tethered relaxation resolves
            // visual overlap. Truth coords stay first-class on the service;
            // the canvas reads display positions when the flag is on and
            // falls back to truth when off.
            //
            // Radii are inflated from geometric → visual before PBD sees
            // them. `CorpusPhysicsScene` renders nodes as circles with a
            // 1 pt centered stroke (the per-frame blob deformation was
            // retired — Level 1), so the rendered extent exceeds the
            // geometric radius by ~0.5 pt of stroke. PBD's collision model
            // is a circle of the
            // radius it's given; feeding visual radii lets `minGap` keep
            // its honest meaning ("breathing room between visible edges").
            //
            // The source of truth for geometric radius mirrors the scene's
            // fallback chain at `CorpusPhysicsScene.addNodeSprite` line
            // ~1500: prefer `store.nodeRadii` when populated (legacy layout
            // pass ran), otherwise compute from item count via the same
            // formula `bubbleRadius` uses (30 + 4×extras, capped at 60).
            // `store.nodeRadii` is not persisted — on a fresh launch it
            // starts empty and only fills after capture/import/neighborhood
            // events. Relying on it directly leaves PBD blind to large
            // nodes' real extent for an entire session, which produced the
            // cross-color overlap pattern in the 4c1.3 first-light test.
            // Non-substrate stragglers (meta, non-rankable, unembedded) have
            // no UMAP coord and would otherwise drop into the scene at their
            // tag-driven `store.canvasLayout.positions` coord untouched —
            // mixed into the substrate scene unrelaxed, they visibly overlap
            // substrate-fit nodes (the cross-color overlap T saw in the 4c1.3
            // first-light test: green/red/teal "neighborhood palette" nodes
            // sitting inside the blue/orange "substrate HSB" cluster cores).
            //
            // Fix: include every displayed node in PBD. Substrate-fit nodes
            // tether to their substrate truth; non-fit nodes tether to their
            // tag-driven position. Projection resolves cross-class collisions
            // uniformly. Caller owns input assembly; service just caches the
            // result and short-circuits on input-fingerprint match.
            let mergedTruth: [String: CanvasPosition] = {
                var m = store.canvasLayout.positions
                for (id, pos) in truth.positions { m[id] = pos }
                return m
            }()
            let substratePositions: [String: CanvasPosition]
            if FeatureFlags.substrateRelaxation {
                let nodesByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })   // BN0 — tolerate a dup id
                var visualRadii: [String: CGFloat] = [:]
                visualRadii.reserveCapacity(mergedTruth.count)
                for id in mergedTruth.keys {
                    let geometric: CGFloat
                    if let r = store.nodeRadii[id] {
                        geometric = r
                    } else if let node = nodesByID[id] {
                        let extra = CGFloat(max(0, node.items.count - 1)) * 4.0
                        geometric = min(30.0 + extra, 60.0)
                    } else {
                        geometric = 24
                    }
                    // ×OrbTuning.sizeScale — mirror mapLayoutRadii so the substrate
                    // relaxation re-spaces grown orbs too (same scale as the visual).
                    visualRadii[id] = (geometric * 1.15 + 0.5) * CorpusPhysicsScene.OrbTuning.sizeScale
                }
                SubstrateLayoutService.shared.ensureRelaxation(
                    truthPositions: mergedTruth,
                    nodeRadii: visualRadii
                )
                substratePositions = SubstrateLayoutService.shared.displayCanvasPositions
                    ?? mergedTruth
            } else {
                substratePositions = mergedTruth
            }
            layoutPositions = substratePositions
        } else {
            layoutPositions = store.canvasLayout.positions
        }

        let uberClusters = canvasState.drilledInto == nil ? (store.uberNodeCache?.clusters ?? []) : []

        map.syncNodes(
            nodes,
            layoutPositions: layoutPositions,
            tagColors: tagColorMap,
            newNodeID: newNodeID,
            uberNodeClusters: uberClusters,
            expandingFrom: expandingFrom,
            neighborhoodCache: store.neighborhoodCache,
            nodeRadii: store.nodeRadii,
            territoryColors: territoryColors,
            territorySlots: territorySlots
        )
        // Tag-anchored Map — territory name labels (empty in non-Map modes,
        // which clears any previously drawn labels).
        map.setTerritoryLabels(territoryLabels)
        map.refreshSelectionOutlines()
        print("[Canvas] syncScene: \(map.spriteCount) sprites after, \(uberClusters.count) Über-nodes")
    }

    /// SB139 Stage 4c2 commit D — FM cluster-label generation trigger.
    /// Builds the persistent-ID-by-node-ID lookup from the substrate
    /// service and a `summaryProvider` closure that resolves through the
    /// live `store.nodes` (substrate summary preferred, falls back to the
    /// pipeline summary, then title). Bails when no fit is loaded or
    /// clustering hasn't run.
    ///
    /// `labelMissingClusters` is itself idempotent (gates on
    /// identity.label == nil) so calling on every generation change is
    /// safe — a re-fit on the same membership produces a no-op pass.
    private func kickOffClusterLabelingIfNeeded() {
        guard FeatureFlags.substrateLayout else { return }
        let service = SubstrateLayoutService.shared
        guard let model = service.fittedModel,
              let pids = service.persistentClusterIDs,
              model.trainingPoints.count == pids.count else { return }

        var persistentIDByNodeID: [String: UUID] = [:]
        persistentIDByNodeID.reserveCapacity(pids.count)
        // Build the embedding snapshot in the same pass — the labeler's
        // coherence gate reads it to decide whether to ask FM at all.
        // Same vectors HDBSCAN cut on, so coherence aligns with the
        // boundary that defined the cluster.
        var embeddingByNodeID: [String: [Float]] = [:]
        embeddingByNodeID.reserveCapacity(pids.count)
        for (i, point) in model.trainingPoints.enumerated() {
            if let pid = pids[i] {
                persistentIDByNodeID[point.nodeID] = pid
                embeddingByNodeID[point.nodeID] = point.inputVector
            }
        }
        guard !persistentIDByNodeID.isEmpty else { return }

        // Capture snapshot maps so the async task doesn't reach into
        // the live store off-MainActor.
        let nodesByID = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })   // BN0 — tolerate a dup id
        Task { @MainActor in
            await SubstrateClusterLabelService.shared.labelMissingClusters(
                persistentIDByNodeID: persistentIDByNodeID,
                summaryProvider: { nodeID in
                    guard let node = nodesByID[nodeID] else { return nil }
                    if let s = node.substrateSummary, !s.isEmpty { return s }
                    if !node.summary.isEmpty { return node.summary }
                    return node.title.isEmpty ? nil : node.title
                },
                embeddingProvider: { nodeID in
                    embeddingByNodeID[nodeID]
                },
                tagsProvider: { nodeID in
                    nodesByID[nodeID]?.tags ?? []
                }
            )
        }
    }

    /// SB139 Stage 4c1 — substrate-as-baseline auto-fit trigger. Cheap to
    /// call multiple times: the service early-returns if a model is already
    /// loaded or the rankable count is below `autoFitMinNodeCount`. Called
    /// on canvas appear and whenever `store.nodes` changes so corpus growth
    /// past the threshold triggers the first fit.
    private func kickOffSubstrateAutoFitIfNeeded() {
        guard FeatureFlags.substrateLayout else { return }
        guard SubstrateLayoutService.shared.fittedModel == nil else { return }
        let snapshot = store.nodes
        Task { @MainActor in
            do {
                try await SubstrateLayoutService.shared.ensureFittedIfPossible(allNodes: snapshot, store: store)
            } catch {
                print("[Canvas] Substrate auto-fit error: \(error)")
            }
        }
    }

    /// Compute radial layout for drilled-in child nodes around center point.
    private func computeRadialLayout(nodes: [Node], center: CGPoint) -> [String: CanvasPosition] {
        var positions: [String: CanvasPosition] = [:]
        let count = nodes.count
        let baseRadius: Double = 120.0

        for (index, node) in nodes.enumerated() {
            let angle = (Double(index) / Double(max(count, 1))) * 2 * .pi
            let x = center.x + cos(angle) * baseRadius
            let y = center.y + sin(angle) * baseRadius
            positions[node.id] = CanvasPosition(x: x, y: -y)  // Flip Y for SpriteKit
        }

        return positions
    }

}

// MARK: - Node detail overlay (animated gradient card, morphs from circle)

struct NodeDetailOverlay: View {   // internal: live-20 (3) stills (TextRunsGallery)
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let node: Node
    @Bindable var canvasState: CanvasState
    @Binding var isDismissing: Bool
    @Binding var navigationPath: NavigationPath
    let map: MapController

    @Environment(CorpusStore.self) private var store
    @State private var isExpanded = false
    @State private var showText = false

    // Calculate initial node diameter based on item count (matches bubbleRadius logic)
    private var initialDiameter: CGFloat {
        let radius = {
            let extra = CGFloat(max(0, node.items.count - 1)) * 4.0
            return min(30.0 + extra, 60.0)
        }()
        return radius * 2
    }

    // Overlay dimensions: screen width minus 80pt (40pt padding each side)
    private var finalWidth: CGFloat {
        DisplaySize.screenWidth - 80
    }

    private var finalHeight: CGFloat {
        finalWidth * 0.75  // More content room than previous 0.6
    }

    var body: some View {
        ZStack {
            NodeGradientBackground(
                node: node,
                cornerRadius: isExpanded ? 32 : initialDiameter / 2
            )
            .frame(
                width: isExpanded ? finalWidth : initialDiameter,
                height: isExpanded ? finalHeight : initialDiameter
            )
            .clipShape(RoundedRectangle(cornerRadius: isExpanded ? 32 : initialDiameter / 2))
            .opacity(isExpanded ? 1.0 : 0.0)

            // Text content: fades in after morph completes
            if showText {
                // Light-mode convergence — adaptive ink. The focal bubble's
                // luminance follows the APP MODE (light → pigment-on-parchment,
                // dark → Solar Flare), so the mode-tracking `AppearancePalette.ink`
                // (dark `#FFFFFF` — byte-identical to the old flat `.white`; light
                // `#232A2E`) is the correct token — NOT the palette-keyed
                // `legibleInk`, which would return cream ink on a light bubble for
                // dark-palette nodes. Opacity ratios (1.0 / 0.85 / 0.65) preserved.
                VStack(alignment: .leading, spacing: 12) {
                    // Title
                    Text(node.title.isEmpty ? (node.untitledDisplayText ?? "Untitled") : node.title)
                        .font(appFont.font(size: 24, weight: .semibold, relativeTo: .title1))
                        .foregroundStyle(AppearancePalette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    // Summary
                    if !node.summary.isEmpty {
                        Text(MarkdownPlain.label(node.summary))   // live-29 (B4)
                            .font(appFont.font(size: 16, relativeTo: .subheadline))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Spacer()

                    // Item counts and timestamp
                    HStack(spacing: 16) {
                        ItemCountsRow(items: node.items)

                        Text("\(node.createdAt, style: .relative) ago")
                            .font(appFont.font(size: 12, relativeTo: .caption1))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(width: finalWidth, height: finalHeight)
                .transition(.opacity.animation(.easeInOut(duration: 0.15)))
            }

            // X dismiss button (fades in with text)
            if showText {
                ZStack(alignment: .topTrailing) {
                    Color.clear
                    Button {
                        map.resetZoom()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12))
                            // On frosted `.ultraThinMaterial` (adaptive), so adaptive
                            // ink — not the node-face `legibleInk` used for the text.
                            .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                            .frame(width: 28, height: 28)
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                    }
                    .macPlainButton()   // E fix-up 6 (M3): no Mac bezel behind its own shape
                    .padding(.top, 12)
                    .padding(.trailing, 12)
                }
                .frame(width: finalWidth, height: finalHeight)
                .transition(.opacity.animation(.easeInOut(duration: 0.15)))
            }
        }
        .drawingGroup()
        .onTapGesture {
            // Tap card to navigate to NodeDetailView
            navigationPath.append(node)
            map.resetZoom()
        }
        .onAppear {
            // Phase 1: Morph shape from circle to rounded rect (0.25s)
            withAnimation(.easeInOut(duration: 0.25)) {
                isExpanded = true
            }

            // Phase 2: Fade in text after morph completes (0.25s delay, 0.1s duration)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                withAnimation(.easeInOut(duration: 0.1)) {
                    showText = true
                }
            }
        }
        .onChange(of: canvasState.isZoomed) { wasZoomed, isZoomed in
            // Detect dismiss trigger (zoom → not zoomed)
            if wasZoomed && !isZoomed {
                // Keep overlay visible during dismiss animation
                isDismissing = true

                // Phase 1: Fade out text (0.1s)
                withAnimation(.easeInOut(duration: 0.1)) {
                    showText = false
                }

                // Phase 2: Collapse shape back to circle after text fades (0.1s delay, 0.25s duration)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isExpanded = false
                    }
                }

                // Phase 3: Remove overlay after full animation sequence (0.35s total)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    isDismissing = false
                }
            }
        }
        .onDisappear {
            // Reset state for next appearance
            isExpanded = false
            showText = false
        }
    }
}

// MARK: - Item counts row

private struct ItemCountsRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let items: [NodeItem]

    private var counts: (text: Int, image: Int, audio: Int, video: Int, link: Int, document: Int) {
        var t = 0, i = 0, a = 0, v = 0, l = 0, d = 0
        for item in items {
            switch item.type {
            case .text:     t += 1
            case .image:    i += 1
            case .audio:    a += 1
            case .video:    v += 1
            case .link:     l += 1
            case .document: d += 1
            case .imageVideo: i += 1
            // Stage 4.8 / 5.1 — Rating and fields are typed atomics and don't
            // slot into the legacy six-bucket count chip row; skipped here.
            // If the canvas grows a typed-entry chip later it can read
            // off `.rating` / `.field` directly.
            case .rating, .field:   break
            // ws-chat-lane — pinned-chats entry gets no legacy six-bucket chip.
            case .chats:            break
            }
        }
        return (t, i, a, v, l, d)
    }

    var body: some View {
        HStack(spacing: 10) {
            if counts.text     > 0 { chip("pencil",    counts.text)     }
            if counts.image    > 0 { chip("photo",     counts.image)    }
            if counts.audio    > 0 { chip("mic",       counts.audio)    }
            if counts.video    > 0 { chip("video",     counts.video)    }
            if counts.link     > 0 { chip("link",      counts.link)     }
            if counts.document > 0 { chip("doc",       counts.document) }
        }
    }

    private func chip(_ icon: String, _ count: Int) -> some View {
        Label("\(count)", systemImage: icon)
            .font(appFont.font(size: 12, relativeTo: .caption1))
            // Light-mode convergence — adaptive ink (was hardcoded `.white`).
            .foregroundStyle(AppearancePalette.ink.opacity(0.55))
    }
}

// MARK: - Cluster label layer

/// Per-cluster frosted pill labels rendered on top of the SpriteKitView.
///
/// Reads positions written by `CorpusPhysicsScene.syncClusterCentroidsToCanvasState`
/// and label text from `SubstrateClusterRegistry.shared` (re-reads
/// reactively because the registry is `@Observable`). Pills use
/// `.ultraThinMaterial` for the frosted backdrop blur, serif type at
/// fixed pixel size — they do not scale with canvas zoom because they
/// live in SwiftUI, not in the SK scene transform.
///
/// Declutter uses approximate pill widths computed from the rendered
/// string. Exact rendering still happens in `LabelPill` so on-screen
/// fidelity is preserved; the approximation only affects which
/// overlapping pair gets suppressed.
private struct ClusterLabelLayer: View {
    let positions: [UUID: CGPoint]
    let memberCounts: [UUID: Int]

    private static let fontSize: CGFloat = 13
    private static let hPad: CGFloat = 12
    private static let vPad: CGFloat = 6
    private static let minHeight: CGFloat = 26
    private static let approxGlyphWidth: CGFloat = 6.5  // serif 13pt empirical
    private static let halo: CGFloat = 4

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            let visibleIDs = declutter(in: bounds)
            ZStack(alignment: .topLeading) {
                ForEach(visibleIDs, id: \.self) { pid in
                    if let pt = positions[pid],
                       let label = SubstrateClusterRegistry.shared.label(for: pid),
                       !label.isEmpty {
                        LabelPill(text: label)
                            .position(pt)
                    }
                }
            }
        }
    }

    /// Greedy member-count-first placement with bbox intersection check.
    /// Off-screen candidates are dropped so they can't suppress
    /// on-screen neighbors. Ties broken by uuidString for determinism.
    private func declutter(in bounds: CGRect) -> [UUID] {
        struct Candidate {
            let pid: UUID
            let box: CGRect
            let priority: Int
        }
        var candidates: [Candidate] = []
        candidates.reserveCapacity(positions.count)
        for (pid, pt) in positions {
            guard let label = SubstrateClusterRegistry.shared.label(for: pid),
                  !label.isEmpty else { continue }
            let textW = CGFloat(label.count) * Self.approxGlyphWidth
            let w = textW + Self.hPad * 2
            let h = max(Self.fontSize + Self.vPad * 2, Self.minHeight)
            let box = CGRect(x: pt.x - w / 2, y: pt.y - h / 2, width: w, height: h)
                .insetBy(dx: -Self.halo, dy: -Self.halo)
            if !box.intersects(bounds) { continue }
            candidates.append(Candidate(
                pid: pid,
                box: box,
                priority: memberCounts[pid] ?? 0
            ))
        }
        candidates.sort { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            return a.pid.uuidString < b.pid.uuidString
        }
        var placed: [CGRect] = []
        placed.reserveCapacity(candidates.count)
        var visible: [UUID] = []
        visible.reserveCapacity(candidates.count)
        for c in candidates {
            if placed.contains(where: { $0.intersects(c.box) }) { continue }
            placed.append(c.box)
            visible.append(c.pid)
        }
        return visible
    }
}

private struct LabelPill: View {
    let text: String
    /// Brief BG — this map label pill follows the app-wide Font (was `.system(.serif)`).
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        Text(text)
            .font(appFont.font(size: 13, weight: .medium))
            // Light-mode convergence — adaptive ink on the already-adaptive
            // `.ultraThinMaterial` pill (was hardcoded `.white`, illegible on the
            // cream map in light). The white rim (below) is a frosted-glass
            // highlight, correct in both modes — left as-is.
            .foregroundStyle(AppearancePalette.ink.opacity(0.95))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 26)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule().stroke(.white.opacity(0.10), lineWidth: 0.5)
            )
    }
}

/// Shared pill-box geometry for the Map region labels — ONE definition read by
/// both the SwiftUI render (`TerritoryLabelPill`) and the in-scene declutter pass
/// (`CorpusPhysicsScene.syncTerritoryLabelsToCanvasState`). Two copies of these
/// numbers that can silently disagree is the exact failure this hoist prevents:
/// the declutter box must match the pill it stands in for. `internal` so the scene
/// (a different file, same module) can read it.
enum RegionLabelPillMetrics {
    static let fontSize: CGFloat = 15
    static let hPad: CGFloat = 14
    static let vPad: CGFloat = 7
    static let minHeight: CGFloat = 30
    static let approxGlyphWidth: CGFloat = 10.5  // Source Serif 4 15pt uppercase + tracking, empirical
    /// Default overlap-declutter inset = `haloPlace` (a newcomer trying to WIN a slot).
    /// The scene derives `haloKeep` (an incumbent) as this minus the tuner's hysteresis gap.
    static let halo: CGFloat = 6

    /// The RAW (un-haloed) pill box for a `charCount`-character label centred at `center`.
    /// The halo is applied by the overlap test (which varies it for hysteresis); the edge
    /// fade measures against this raw box.
    static func box(charCount: Int, center: CGPoint) -> CGRect {
        let textW = CGFloat(charCount) * approxGlyphWidth
        let w = textW + hPad * 2
        let h = max(fontSize + vPad * 2, minHeight)
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }
}

/// Tag-anchored Map — territory name pills, screen-positioned from bridged
/// centroids. Real `.ultraThinMaterial` glass; Source Serif 4; palette stroke.
/// Visibility (edge fade + declutter hysteresis) is decided IN THE SCENE and
/// carried on `declutterAlpha`; this layer only renders — it no longer culls.
/// Mac D0.4/D0.5 — the hover tag's size, shared by the pill and the scene's placement (above/below the ring).
enum MapHoverTagMetrics {
    static let fontSize: CGFloat = 13
    static let hPad: CGFloat = 9
    static let height: CGFloat = 24
    static let maxWidth: CGFloat = 300
    /// In the app font (Appearance → Font), read when a tag is made, so it follows a change of font.
    static var font: UIFont {
        let face = EntryBodyFont(rawValue: UserDefaults.standard.string(forKey: EntryBodyFont.defaultStorageKey) ?? "") ?? .fallback
        return face.uiFont(size: fontSize, weight: .semibold)
    }
    static func size(of title: String) -> CGSize {
        let w = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2 * hPad
        return CGSize(width: min(w, maxWidth), height: height)
    }
}

/// Mac D0.4/D0.5 (T N1/N2, 2026-11-13) — the Map's hover tag, as a pill like the region labels' (glass, the orb's colour
/// as tint + outline), in the user's app font, above the region pills.
private struct MapHoverTagLayer: View {
    let state: CanvasState
    let fixedTag: CanvasState.HoverTagInfo?
    private var tag: CanvasState.HoverTagInfo? { perfAB("oldhovertag") ? fixedTag : state.hoverTag }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        GeometryReader { _ in
            if let tag {
                Text(tag.title)
                    .font(appFont.font(size: MapHoverTagMetrics.fontSize, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.95) : AppearancePalette.ink)
                    .padding(.horizontal, MapHoverTagMetrics.hPad)
                    .frame(width: MapHoverTagMetrics.size(of: tag.title).width, height: MapHoverTagMetrics.height)
                    .background {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(Color(uiColor: tag.tint).opacity(colorScheme == .dark ? 0.42 : 0.30)))
                            .overlay(Capsule().stroke(Color(uiColor: tag.tint).opacity(0.95), lineWidth: 1.5))
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    }
                    .position(tag.centre)
                    .accessibilityIdentifier("mapHoverTag")
            }
        }
    }
}

private struct TerritoryLabelLayer: View {
    let labels: [CanvasState.TerritoryLabelInfo]

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        // GeometryReader kept deliberately: it pins the pill coordinate space to the
        // full-bleed overlay bounds (origin = view-bounds origin), matching the
        // `view.convert` screen positions the scene bridges. Nothing here reads
        // `geo` except the one-time DEBUG size probe (verifies geo.size == view.bounds.size).
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                #if DEBUG
                Color.clear.onAppear {
                    print("[region-labels] overlay geo.size=\(geo.size)")
                }
                #endif
                // Render only what the scene has faded IN. Below epsilon the pill is
                // DROPPED from the view tree (not `.opacity(0)`) — `.ultraThinMaterial`
                // still rasterizes at zero opacity, so leaving it in defeats the point.
                ForEach(labels.filter { $0.declutterAlpha > 0.001 }) { label in
                    // Both scene-computed alphas fold in the declutter fade at the call
                    // site (TerritoryLabelPill's own alpha handling is unchanged).
                    TerritoryLabelPill(text: label.name, colorHex: label.colorHex,
                                       textAlpha: label.lodAlpha * label.declutterAlpha,
                                       materialAlpha: label.materialAlpha * label.declutterAlpha)
                        .position(label.screenPosition)
                }
            }
        }
    }
}

private struct TerritoryLabelPill: View {
    let text: String
    let colorHex: String
    /// Text alpha — fades to the low floor as the camera zooms in.
    var textAlpha: CGFloat = 1
    /// Material (capsule fill + stroke + shadow) alpha — drops to 0 as the pill
    /// nears its floor so only faint text remains over a legible node title.
    var materialAlpha: CGFloat = 1
    /// Same theme accessor the rest of the canvas chrome uses. Dark keeps the
    /// shipped white; light darkens the text to the detail-view ink so it reads
    /// on cream (this pill was missed by the canvas white-sweep).
    @Environment(\.colorScheme) private var colorScheme
    /// Brief BF — territory pills are NOT MSDF, so they follow the app-wide Font (the orb
    /// TITLES stay Space Grotesk via the MSDF atlas / Orb-font choice). Bold caps.
    @Environment(\.appBodyFont) private var appFont

    /// Today's pill (0.95 text · territory outline 0.95 @ 1.5 pt · no tint); live-39: the TestFlight tuner, dark only.
    private var look: (textOpacity: Double, tint: Color?, outline: Color?, outlineOpacity: Double, outlineWidth: CGFloat) {
        #if DEBUG || TESTFLIGHT
        if colorScheme == .dark, let m = AppearanceTuning.mapDark {
            return (m.pillTextOpacity, m.pillTintAmount > 0 ? m.pillTint.color.opacity(m.pillTintAmount) : nil,
                    m.pillOutlineCustom ? m.pillOutline.color : nil, m.pillOutlineOpacity, CGFloat(m.pillOutlineWidth))
        }
        #endif
        return (0.95, nil, nil, 0.95, 1.5)
    }

    var body: some View {
        Text(text.uppercased())
            // Font size + padding + minHeight read the SHARED RegionLabelPillMetrics so the
            // rendered pill and the scene's declutter box can't drift apart.
            .font(appFont.font(size: RegionLabelPillMetrics.fontSize, weight: .bold))
            .tracking(1.5)
            // Dark (Solar Flare): byte-identical white@0.95. Light (Cucumber
            // Water): AppearancePalette.ink — the same token the detail view uses.
            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(look.textOpacity) : AppearancePalette.ink)
            .opacity(textAlpha)
            .padding(.horizontal, RegionLabelPillMetrics.hPad)
            .padding(.vertical, RegionLabelPillMetrics.vPad)
            .frame(minHeight: RegionLabelPillMetrics.minHeight)
            // MATERIAL (fill + stroke + shadow) on its OWN alpha, so it can drop out
            // from under the still-visible text as the pill approaches its floor.
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay { if let t = look.tint { Capsule().fill(t) } }   // live-39: tuner tint over the glass (none = today)
                    .overlay(
                        Capsule().stroke((look.outline ?? Color(hexString: colorHex)).opacity(look.outlineOpacity),
                                         lineWidth: look.outlineWidth)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    .opacity(materialAlpha)
            }
    }
}

// MARK: - Region-label zoom fade (BAKED)
//
// Zoom-driven fade of the region/territory-label pills, BAKED from T's on-device
// dial (2026-07-29, accepted; the RegionLabelTuningPanel tuner + its rlt.* keys are
// deleted). Consumed by CorpusPhysicsScene.syncTerritoryLabelsToCanvasState via
// smoothstepClamp(fadeBandEnd, fadeBandStart, xScale).
//
//   • fadeBandStart / fadeBandEnd — the camera xScale band: floored (zoomed IN) at
//     ≤ fadeBandEnd, full (zoomed OUT) at ≥ fadeBandStart. T's accepted band spans
//     the whole zoom range. Do NOT "correct" start > end — that's the dialed shape,
//     consumed via the (end, start) argument order, not a bug.
//   • alphaFloor = 0 — the label fades ENTIRELY OUT when zoomed in (was 0.255, T's
//     original "stays faintly present" decision; changed 2026-09-13). At legible zoom
//     the orbs are large enough to sit underneath a pill, and the DEBUG repel-from-orbs
//     separation solver that used to dodge them is GONE (its damped screen-space step
//     was the label "swim"). Vanishing at that zoom IS the collision fix: node titles
//     have taken over by then, so the region name has no job left. See ws-ios-polish.
//   • materialDropThreshold = 0 — the pill's MATERIAL (capsule fill + stroke +
//     shadow) stays full through almost the whole fade and drops to 0 only over the
//     final 0.2 of fade progress (regionRaw 0.2 → 0): the capsule persists until the
//     text is nearly at its floor, then clears, leaving only faint text over a
//     title. Deliberate — T dialed 0.
//
// The engagement-driven fade explored in f525711 was REMOVED before baking. At T's
// accepted literals its band was zero-width (engageBandStart == engageBandEnd == 1)
// so engageRaw ≡ 1 and min(zoomRaw, engageRaw) == zoomRaw — a no-op. It was correctly
// wired to lodAlpha but keyed on `cardProgress` (the TAP-committed card clock), which
// the graze/honeycomb browse never drives; not shipped as dead code. If an
// engagement-coupled fade is ever wanted, re-derive off a signal the graze path
// actually moves (see the retired focal-scale lens in applyOrbScales), not cardProgress.
enum RegionLabelTuning {
    static let fadeBandStart: CGFloat = 2.45
    static let fadeBandEnd: CGFloat = 0.55
    static let alphaFloor: CGFloat = 0
    static let materialDropThreshold: CGFloat = 0.0
}

/// Map in-place fix R1 — the label overlays' per-frame `TimelineView(.animation)`, paused while the Map rests
/// (`CanvasState.mapAtRest`). A leaf view, so the flag's flips re-render only this view, never CanvasView's
/// SpriteView.
private struct MapRestTimeline<Content: View>: View {
    let canvasState: CanvasState
    @ViewBuilder let content: () -> Content
    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: canvasState.mapAtRest)) { _ in content() }
    }
}

#if DEBUG
/// Mac batch E6 — what the Map last pushed (label pill hex per territory key, orb tint per node), for the self-test.
@MainActor enum MapColorProbe {
    static var labelHex: [String: String] = [:]
    static var tints: [String: UIColor] = [:]
    static var territoryOfNode: [String: String] = [:]
}
#endif

#if targetEnvironment(macCatalyst)
/// E fix-up 3 (H5) — the Map card's two-finger swipe down on the Mac. SwiftUI's drag doesn't see trackpad scrolls, so a
/// scroll-only pan (continuous = the trackpad; the mouse wheel's discrete clicks aren't in its mask, so a wheel never
/// dismisses) on the window begins only for a downward swipe over the open card, and reports how far it has come.
@MainActor final class MacCardSwipe: NSObject, UIGestureRecognizerDelegate {
    static let shared = MacCardSwipe()
    var cardFrame: CGRect = .null
    var active = false
    var changed: ((CGFloat) -> Void)?
    var ended: ((CGFloat, CGFloat) -> Void)?
    private weak var installedOn: UIWindow?

    func install(on w: UIWindow) {
        guard installedOn !== w else { return }
        let g = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        g.allowedScrollTypesMask = .continuous
        g.allowedTouchTypes = []          // scrolls only: a click or a mouse drag never starts it
        g.cancelsTouchesInView = false
        g.delegate = self
        w.addGestureRecognizer(g)
        installedOn = w
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard active, let pan = g as? UIPanGestureRecognizer, let v = g.view else { return false }
        let t = pan.translation(in: v), vel = pan.velocity(in: v)
        let down = (t.y > 0 && abs(t.y) >= abs(t.x)) || (t == .zero && vel.y > 0 && abs(vel.y) >= abs(vel.x))
        return down && cardFrame.contains(pan.location(in: v))
    }
    /// Over the card it takes the swipe from whatever else would scroll there (other scroll pans wait for it; clicks and
    /// touch gestures never do).
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        (other as? UIPanGestureRecognizer).map { !$0.allowedScrollTypesMask.isEmpty } ?? false
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let v = g.view else { return }
        let dy = max(0, g.translation(in: v).y)
        switch g.state {
        case .changed: changed?(dy)
        case .ended: ended?(dy, g.velocity(in: v).y)
        case .cancelled, .failed: ended?(0, 0)
        default: break
        }
    }
}

/// Installs the swipe on the card's window and keeps its callbacks pointed at the card on screen.
struct MacCardSwipeHost: UIViewRepresentable {
    let active: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void
    func makeUIView(context: Context) -> HostView { HostView() }
    func updateUIView(_ v: HostView, context: Context) {
        let s = MacCardSwipe.shared
        s.active = active; s.changed = changed; s.ended = ended
        if let w = v.window { s.install(on: w) }
    }
    static func dismantleUIView(_ v: HostView, coordinator: ()) { MacCardSwipe.shared.active = false }
    final class HostView: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); if let window { MacCardSwipe.shared.install(on: window) } }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }   // never takes a click
    }
}
#endif

/// The Map's tap-driven card (orb → card morph), moved out of CanvasView verbatim (E fix-up 5, L2): only this view
/// re-renders per morph frame.
private struct MapFocalOverlay: View {
    let canvasState: CanvasState
    let isDismissing: Bool
    @Binding var cardDragY: CGFloat
    let map: MapController
    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        let isFading = canvasState.currentFocalNodeID == nil
        let trackedID = canvasState.currentFocalNodeID ?? canvasState.disengagingFocalNodeID

        ZStack {
            if let id = trackedID,
               !canvasState.isZoomed,
               !isDismissing,
               canvasState.focalNodeDiameter > 0,
               let node = store.nodes.first(where: { $0.id == id }) {
                let diameter = canvasState.focalNodeDiameter
                // Final (settled) focal size — the title renders at THIS size and
                // just crossfades, so it doesn't reflow/scale as the node grows in.
                let finalDiameter = canvasState.focalNodeFinalDiameter > 0
                    ? canvasState.focalNodeFinalDiameter : diameter
                let displayTitle = node.title.isEmpty ? (node.untitledDisplayText ?? "") : node.title

                // MORPH-TO-CARD — one clock (focalMorph): the focal grows as a
                // bubble, then morphs into the node's actual Card View face in
                // place. Frame + corner interpolate circle → 5:7 card; the bubble
                // crossfades out as the card fades in. Release runs it back.
                let m = canvasState.focalMorph
                // This overlay is now a COMMITTED card (tap-driven cardedNodeID),
                // not a transient graze — so it catches taps (card→detail + X) once
                // mostly morphed. During the dismiss fade cardedNodeID is nil → the
                // card stops catching taps and empty taps pass through to the scene.
                let isCarded = (canvasState.cardedNodeID == id)
                let cardH = finalDiameter * 1.4          // 5:7 portrait
                let w = diameter + (finalDiameter - diameter) * m
                let h = diameter + (cardH - diameter) * m
                let cardCorner: CGFloat = 30             // mirrors NodeCardView.cornerRadius
                let corner = (diameter / 2) + (cardCorner - diameter / 2) * m

                ZStack {
                    // BUBBLE — gradient + centered title, clipped to the morphing
                    // shape, crossfading out as the card comes in. Title opacity is
                    // slaved to scale progress (one clock) so a fast graze never
                    // lets it linger; it also hands off to the card's own title.
                    ZStack {
                        // Node wash (option 3) — a subtle DIAGONAL two-stop gradient
                        // of the node's own territory shade (one hue, light → dark),
                        // topLeading → bottomTrailing. The dark stop is clamped out
                        // of the mid-luminance dead zone, so there's always a dark
                        // region under the text.
                        let (washLight, washDark) = NodeGradientLayer.washStops(
                            baseHex: canvasState.focalNodeShadeHex ?? "#5B8FFF")
                        LinearGradient(colors: [washLight, washDark],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .opacity(canvasState.focalWashOpacity)   // 2d · stage 4 · 4.4 — 1 unless New draws the picture

                        // The wash guarantees a dark region under the text, so the
                        // contrast rule resolves to light ink + a dark halo (the
                        // halo also carries the type across the lighter diagonal end).
                        let ink = Color(red: 1.0, green: 0.98, blue: 0.95)
                        let halo = Color.black.opacity(0.6)
                        VStack(spacing: finalDiameter * 0.025) {
                            Text(displayTitle)
                                .font(appFont.font(size: finalDiameter * 0.085, weight: .bold))
                                .foregroundStyle(ink)
                                .shadow(color: halo, radius: 3)
                                .shadow(color: halo, radius: 1)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)

                            if !node.summary.isEmpty {
                                Text(MarkdownPlain.label(node.summary))   // live-29 (B4)
                                    .font(appFont.font(size: finalDiameter * 0.05))
                                    .foregroundStyle(ink)
                                    .shadow(color: halo, radius: 3)
                                    .shadow(color: halo, radius: 1)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(4)
                            }
                        }
                        .frame(width: finalDiameter * 0.7)
                        .opacity(canvasState.focalScaleProgress)
                    }
                    .frame(width: w, height: h)
                    .clipShape(RoundedRectangle(cornerRadius: corner))
                    .opacity(1 - m)
                    .allowsHitTesting(false)   // bubble never eats taps

                    // CARD — the node's real face (same type voice), fading in as
                    // the bubble morphs. Built only while morphing (m>0), so a fast
                    // graze that never settles never instantiates the card.
                    if m > 0.001 {
                        // Swipe-down-to-dismiss: follow-finger offset + fade/scale.
                        let dismissDistance: CGFloat = 240
                        let dragFrac = min(cardDragY / dismissDistance, 1)
                        ZStack(alignment: .topTrailing) {
                            NodeCardView(nodeID: id, fallbackNode: node, animateEntry: false)
                                .environment(\.mapCardGoodFlow, canvasState.focalPicture)
                                .environment(\.mapCardHost, true)   // Hero theme fix · 2 — the model decides it on both Maps (nil: a photo, or Today)
                                .macMorphCard(final: CGSize(width: finalDiameter, height: cardH), current: CGSize(width: w, height: h),
                                              corner: corner)
                                // CARD → DETAIL: tapping the presented card pushes
                                // NodeDetailView (reuses the working pendingNavigation
                                // path) and clears the card.
                                .contentShape(RoundedRectangle(cornerRadius: cardCorner))
                                .onTapGesture {
                                    MapHaptics.detail()   // the set's arrival tick
                                    #if DEBUG
                                    MapHaptics.record("detail", id, 1)   // 2d · stage 4 · 4.5
                                    #endif
                                    // live-16 — the card showed the cover (cached); prewarm the gallery's first photos.
                                    Task { await store.prewarmOpening(node) }
                                    canvasState.pendingNavigationNodeID = id  // → NodeDetailView (verified route)
                                    canvasState.cardedNodeID = nil
                                }
                            // DISMISS X (upper-right) → back to browse.
                            if isCarded && m > 0.5 {
                                Button {
                                    canvasState.cardedNodeID = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 26))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.35))
                                        .padding(10)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Close")
                                .help("Close")
                                .accessibilityIdentifier("mapCard.close")
                                .transition(.opacity)
                            }
                        }
                        .frame(width: w, height: h)
                        .accessibilityIdentifier("mapCard")
                        #if targetEnvironment(macCatalyst)
                        // E fix-up 3 (H5) — the Mac's swipe down: a two-finger trackpad swipe over the card follows and
                        // dismisses as the iPhone's drag does (the mouse wheel never does); Esc dismisses too.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { MacCardSwipe.shared.cardFrame = $0 }
                        .background {
                            MacCardSwipeHost(active: isCarded && m > 0.5,
                                             changed: { cardDragY = $0 },
                                             ended: { dy, velocity in
                                                 if isCarded && (dy > 120 || velocity > 1000) {
                                                     MapHaptics.release()
                                                     #if DEBUG
                                                     MapHaptics.record("release", id, 0.7)   // 2d · stage 4 · 4.5
                                                     #endif
                                                     withAnimation(.easeOut(duration: 0.22)) { cardDragY = dismissDistance * 1.6 }
                                                     canvasState.cardedNodeID = nil
                                                 } else {
                                                     withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) { cardDragY = 0 }
                                                 }
                                             })
                        }
                        #endif
                        .scaleEffect(1 - dragFrac * 0.12)
                        .offset(y: cardDragY)
                        .opacity(m * (1 - dragFrac * 0.6))
                        // Only the committed, mostly-morphed card is interactive; a
                        // transient/fading overlay lets taps reach the scene beneath.
                        .allowsHitTesting(isCarded && m > 0.5)
                        // SWIPE DOWN — follow-finger, threshold/flick-commit else spring
                        // back. DOWN-ONLY (damp up + lateral) so it never fights the
                        // canvas pan/pinch below. A third dismiss path beside X + tap-away.
                        .gesture(
                            DragGesture(minimumDistance: 8)
                                .onChanged { value in
                                    cardDragY = max(0, value.translation.height)
                                }
                                .onEnded { value in
                                    let dy = max(0, value.translation.height)
                                    let flick = value.predictedEndTranslation.height > 360
                                    if isCarded && (dy > 120 || flick) {
                                        MapHaptics.release()   // soft "let go"
                                        #if DEBUG
                                        MapHaptics.record("release", id, 0.7)   // 2d · stage 4 · 4.5
                                        #endif
                                        withAnimation(.easeOut(duration: 0.22)) { cardDragY = dismissDistance * 1.6 }
                                        canvasState.cardedNodeID = nil
                                    } else {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) { cardDragY = 0 }
                                    }
                                }
                        )
                    }
                }
                .position(canvasState.focalNodeScreenPosition)
                .opacity(isFading ? 0 : 1)
                .ignoresSafeArea()
                // Single crossfade in/out — no scale/bounce.
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: isFading)
        // Reset the swipe offset when a NEW card commits/hops (not on dismiss — a
        // swipe-commit sets cardedNodeID nil and needs its slide-out animation intact).
        .onChange(of: canvasState.cardedNodeID) { _, newID in
            if newID != nil { cardDragY = 0 }
            router.mapCardOpen = newID != nil   // H5 — View › Close Preview (Esc)
            // E fix-up 5 (L4) — the card's morph runs in the scene's frame loop, which stops while the Map rests: a
            // change that comes with no pointer over the Map (Esc / View › Close Preview) cleared the card's state but
            // never ran its shrink, so the card stayed drawn without its ×. (The × worked: the pointer's hover wakes
            // the Map.) Every change of the presented card wakes it. (iPhone: every change comes with a touch.)
            if RunningOnMac.isMac { map.wakeFromRest("card") }
        }
        #if targetEnvironment(macCatalyst)
        // Sweep 1 · N14 — a panel switch / open / close / resize or a window resize with a card open: wake the Map so the
        // scene re-centres the card in what's visible (the change comes with no pointer over the Map).
        .onChange(of: macCardLayoutKey) { _, _ in
            if canvasState.cardedNodeID != nil { map.wakeFromRest("cardLayout") }
        }
        #endif
    }
}

#if targetEnvironment(macCatalyst)
@MainActor private var macCardLayoutKey: [Double] {
    let l = MacLayout.shared
    return [l.rightPanelOpen ? 1 : 0, l.librarianFloats ? 1 : 0, Double(l.rightWidth), Double(l.windowWidth)]
}
#endif

private extension View {
    /// E fix-up 5 (L2) — the morphing card on the Mac: laid out ONCE at its final size and grown with a scale and a
    /// growing rounded clip, instead of re-laid-out at a new size every frame (its text, gradient and chips were
    /// rebuilt ~40 times per morph; with the rest of the Map's frame the open ran at 30–40 fps). iPhone: as before.
    @ViewBuilder func macMorphCard(final: CGSize, current: CGSize, corner: CGFloat) -> some View {
        if RunningOnMac.isMac && !perfAB("relayoutmorph") {
            self.frame(width: final.width, height: final.height)
                .scaleEffect(final.width > 0 ? current.width / final.width : 1)
                .frame(width: current.width, height: current.height)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        } else {
            self.frame(width: current.width, height: current.height)
        }
    }
}
