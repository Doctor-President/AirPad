import SpriteKit
import UIKit
import simd
#if DEBUG
import Metal   // 1.1-A (6) — the `-MapGPUBench` offscreen SKRenderer harness
#endif

/// The tier-fit SIZE-CARRIER face — a UIFont whose only job is to pass the tier point
/// size through the wrap loop (`mapLabelFont`); the FACE never reaches the screen. The
/// actual orb-title face is a BAKED MSDF atlas chosen via `MapOrbFont` (Edit Map… → Orb
/// font), resolved in `makeTitleSprite`. Brief BF retired the `.fraunces` case here (that
/// was the last Fraunces reference in the app); `fontChoice` is now `.sfSemibold`.
enum MapLabelFont: String, CaseIterable {
    case sfSemibold
    case sourceSerif
    case lora
    case charter
}

/// Brief BF addendum — the five BAKED orb-title faces offered in **Edit Map… → Orb font**,
/// independent of the app-wide Font. Each is an MSDF atlas (all Bold, all OFL). The
/// post-V1 on-device generator later adds SF Pro / New York here (they can't be baked +
/// redistributed as an atlas). Persisted in UserDefaults so the scene (not a SwiftUI view)
/// can read the current choice directly.
enum MapOrbFont: String, CaseIterable, Identifiable {
    case spaceGrotesk
    case sourceSerif
    case lato
    case cinzel
    case bigShoulders

    var id: String { rawValue }

    /// The baked MSDF atlas resource name (no extension).
    var atlasName: String {
        switch self {
        case .spaceGrotesk: return "spacegroteskbold_msdf"
        case .sourceSerif:  return "sourceserifbold_msdf"
        case .lato:         return "latobold_msdf"
        case .cinzel:       return "cinzelbold_msdf"
        case .bigShoulders: return "bigshouldersbold_msdf"
        }
    }

    /// User-facing name (Edit Map… picker).
    var displayName: String {
        switch self {
        case .spaceGrotesk: return "Space Grotesk"
        case .sourceSerif:  return "Source Serif 4"
        case .lato:         return "Lato"
        case .cinzel:       return "Cinzel"
        case .bigShoulders: return "Big Shoulders"
        }
    }

    static let storageKey = "map.orbFont"
    /// Brief BG — the default Orb font is **Lato** (fresh installs; an explicit Edit Map…
    /// choice is kept). Was `.spaceGrotesk`.
    static let fallback: MapOrbFont = .lato
    /// The current choice, read straight from UserDefaults (the SpriteKit scene isn't a View).
    static var current: MapOrbFont {
        MapOrbFont(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? fallback
    }
}

/// Curated haptic ESCALATIONS for the browse→commit→detail→release loop. Weight
/// tracks commitment: graze tick (lightest) → tap-orb→card (firmer grab) → card→
/// detail (heaviest, arrival) → swipe-release (soft, "let go"). The `active` set
/// (A/B/C) selects the whole coherent set as one RELATIONSHIP, not individual
/// generators — baked to C ("Gentle"), T's device-final pick. Called from both the
/// scene (graze/commit) and the SwiftUI card overlay (detail/release). Generators
/// cached + reused (main-thread only).
enum MapHaptics {
    static let active: Int = 2   // BAKED: set C "Gentle" (T's device-final pick). 0=A 1=B 2=C
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    /// The set's graze generator (varies by set: A/B .light, C .soft).
    private static var grazeGen: UIImpactFeedbackGenerator { active == 2 ? soft : light }
    static func prepareGraze() { grazeGen.prepare() }
    /// Graze tick — intensity is already × envelope × centrality × the amount slider.
    static func graze(intensity: CGFloat) { let g = grazeGen; g.impactOccurred(intensity: intensity); g.prepare() }

    /// tap-orb → card (firmer grab).
    static func commit() {
        switch active {
        case 1:  selection.selectionChanged(); selection.prepare()   // B: selection click
        case 2:  light.impactOccurred()                              // C: gentle
        default: medium.impactOccurred()                             // A: medium
        }
    }
    /// card → detail (heaviest, the arrival).
    static func detail() {
        switch active {
        case 1:  notification.notificationOccurred(.success)         // B: success notif
        case 2:  medium.impactOccurred()                             // C
        default: rigid.impactOccurred()                              // A: rigid
        }
    }
    /// swipe-release dismiss — soft "let go" in every set.
    static func release() { soft.impactOccurred(intensity: 0.7) }
}

/// The SpriteKit physics canvas that renders nodes as floating bubbles.
/// Owned by CanvasView; communicates selection events back via CanvasState.
/// Brief AS — the Map "comp" look promoted from spike/map-depth to a real DARK-MODE feature: a vertical
/// tilt-shift focus band (dim + desaturate, zoom-coupled), T's AE inner glow, and a mass-field ground
/// ripple. ALL values live here (the TestFlight tuner and the eventual bake touch one place). The effect
/// is applied ONLY in the orb shader's DARK branch + a dark-gated ripple, so LIGHT renders exactly as
/// before — the WCAG title-ink rule is the one shared change (a legibility fix, both appearances).
enum MapCompTuning {
    // Focus matte D(screen-Y), yn 0 = top … 1 = bottom (MEASURED from T's focus_matte.png, Brief AP).
    static let topEdge0: Float = 0.0, topEdge1: Float = 0.268
    static let botEdge0: Float = 0.70, botEdge1: Float = 0.98
    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
    }
    static func defocus(_ yn: Float) -> Float {
        #if targetEnvironment(macCatalyst)
        // Mac sweep 1 · N6 [T: "It looks strange"]: no top/bottom focus band on the Mac (light + dark); the iPhone keeps it.
        return 0
        #else
        return max(1 - smoothstep(topEdge0, topEdge1, yn), smoothstep(botEdge0, botEdge1, yn))
        #endif
    }
    // Brief AU — focus is coupled to "READING MODE", NOT absolute camera scale (which didn't transfer
    // across library sizes: T's 5235-node library sits at a different absolute scale than the 210-node
    // sample, so the old `1-smoothstep(0.40,0.95,scale)` only reached strength at extreme zoom). Driver =
    // the average ON-SCREEN title LOD (the legibility fade the scene already computes) → focus arrives as
    // titles become readable, at the same ON-SCREEN orb size on any library. onset/ramp remap the driver.
    static func focusWeight(driver: Float, onset: Float, ramp: Float) -> Float {
        smoothstep(onset, min(1, onset + max(ramp, 0.01)), driver)
    }

    // Focus dim/desat at D=1 (AE Hue/Sat −40 lightness / −39 saturation → HSV ×0.60 / ×0.61).
    static let dim: Float = 0.40, desat: Float = 0.39
    // AE Inner Glow: white · Normal · Softer · Source Edge. Size = a constant UV fraction of the orb
    // radius (relative → holds at every zoom); ≈ 30 pt on a typical orb at the export zoom.
    static let glowSizeRel: Float = 0.34
    // Mass-field ripple: value = ‖warp‖/K → invert → AE Levels gamma → N% Normal over ground+dots.
    static let rippleK: Float = 1.08, rippleGamma: Float = 0.12

    // ── DARK comp, LOCKED FINAL (Brief AT 2026-09-25). Onset/ramp remap the reading driver: onset = where
    // focus starts on the driver, ramp = how fast it reaches full after onset. (Names keep the `def`
    // prefix from the tuner era; the tuner is deleted — these constants ARE the shipped values.)
    static let defFocusStrength:  Float = 1.96   // × on dim+desat
    static let defGlowOpacity:    Float = 0.12   // AE inner-glow opacity (T lock, O4)
    static let defRippleStrength: Float = 0.026  // mass-field ripple (pro-build: T's final; was 0.067)
    static let defFocusOnset:     Float = 0.10   // starts as titles fade in
    static let defFocusRamp:      Float = 0.40   // medium

    // ── Brief AT (LIGHT comp, LOCKED FINAL 2026-09-25). The tuner is deleted; these are T's values.
    // POOL + light RIM were REMOVED (T: the pool didn't read as depth, the rim was muddy). The light orb =
    // AE Hue/Sat translate → OKLCH palette dials (baked, applied PER-ORB in the shader so per-orb recency
    // shades survive) → fade toward the ground by the reading-mode focus band. The grid owns an opaque
    // #FFEEED ground so the dots read. Recorded in Ops/reference/tuner-state-accepted.md.
    static let lightGroundHex = "FFEEED"                // T's ground (kept knowingly)
    static let lightHueShift:    Float = -9.0 / 360.0   // AE hue −9° (HSV turns)
    static let lightSatMul:      Float = 0.76           // AE sat −24 → ×0.76
    static let lightValAdd:      Float = 0.02           // AE lightness +2 → mix(V, 1, 0.02)
    static let lightFocusBase:   Float = 0.55           // mix toward ground at D=1, focus strength 1
    static let orbOpacity:       Float = 0.60           // T lock — dots show through
    static let lightFocus:       Float = 1.02           // T lock — fade toward ground (reading-mode coupled)
    // OKLCH palette dials (AFTER the AE translate), baked to T's lock.
    static let palLightness:     Float = 0.109          // OKLCH L offset (T lock)
    static let palChroma:        Float = 1.26           // OKLCH C multiplier (T lock)
    static let palHueDeg:        Float = 30.0           // OKLCH H rotate ° (T lock)

    // ── The LIGHT orb fill pipeline, shared so the scene's WCAG ink + the tuner's swatch strip agree with
    // the rendered orb: AE Hue/Sat translate → OKLCH palette dials (both mirrored from the shader).
    static func lightOrbColor(_ c: UIColor) -> UIColor { oklchAdjust(aeTranslate(c)) }

    static func aeTranslate(_ c: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        guard c.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return c }
        h = (h + CGFloat(lightHueShift)).truncatingRemainder(dividingBy: 1); if h < 0 { h += 1 }
        s = min(1, s * CGFloat(lightSatMul))
        v = v + (1 - v) * CGFloat(lightValAdd)
        return UIColor(hue: h, saturation: s, brightness: v, alpha: 1)
    }

    /// OKLCH L-offset / C-mult / H-rotate (Ottosson) — the CPU twin of the shader `palette()`, baked to
    /// T's locked dials. Feeds the WCAG ink + the hex verification so both agree with the rendered orb.
    static func oklchAdjust(_ c: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func s2l(_ v: Double) -> Double { v > 0.04045 ? pow((v + 0.055) / 1.055, 2.4) : v / 12.92 }
        func l2s(_ v: Double) -> Double { v > 0.0031308 ? 1.055 * pow(v, 1 / 2.4) - 0.055 : 12.92 * v }
        let lr = s2l(Double(r)), lg = s2l(Double(g)), lb = s2l(Double(b))
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let sC = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let l_ = cbrt(l), m_ = cbrt(m), s_ = cbrt(sC)
        let okL = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let okA = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let okB = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        let L = min(1, max(0, okL + Double(palLightness)))
        let C = max(0, (okA * okA + okB * okB).squareRoot() * Double(palChroma))
        let H = atan2(okB, okA) + Double(palHueDeg) * .pi / 180
        let na = C * cos(H), nb = C * sin(H)
        let L2 = L + 0.3963377774 * na + 0.2158037573 * nb
        let M2 = L - 0.1055613458 * na - 0.0638541728 * nb
        let S2 = L - 0.0894841775 * na - 1.2914855480 * nb
        let Lc = L2 * L2 * L2, Mc = M2 * M2 * M2, Sc = S2 * S2 * S2
        let rr =  4.0767416621 * Lc - 3.3077115913 * Mc + 0.2309699292 * Sc
        let gg = -1.2684380046 * Lc + 2.6097574011 * Mc - 0.3413193965 * Sc
        let bb = -0.0041960863 * Lc - 0.7034186147 * Mc + 1.7076147010 * Sc
        return UIColor(red: min(1, max(0, l2s(rr))), green: min(1, max(0, l2s(gg))),
                       blue: min(1, max(0, l2s(bb))), alpha: 1)
    }

    /// The 12 light slot colours after `lightOrbColor`, with hex — for the tuner swatch strip.
    static func lightSwatches() -> [(color: UIColor, hex: String)] {
        RegionPalette.currentHexLight.map {
            let col = lightOrbColor(UIColor(hex: $0) ?? .gray)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            col.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (col, String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())))
        }
    }
}


final class CorpusPhysicsScene: SKScene {

    // MARK: - Public interface

    /// Set by CanvasView so the scene can report tap events.
    var canvasState: CanvasState?

    /// Set by CanvasView. When non-nil and `isActive`, taps toggle selection
    /// instead of opening the detail view.
    var selection: SelectionService?

    var spriteCount: Int { nodeSprites.count }

    /// White-flash fix (queue.md:879): fired once, the first time the scene has
    /// begun rendering (first `update`), so CanvasView reveals the map only after
    /// the SpriteView host has real content — its opaque mount-backing (the
    /// gray/white flash on entering the Map) never shows. Re-armed on every
    /// `didMove`. Assigning this AFTER the first render already happened fires it
    /// immediately (guards the set-after-render race that would otherwise leave
    /// the map hidden forever).
    var onFirstRender: (() -> Void)? {
        didSet { if hasRenderedFirstFrame { onFirstRender?() } }
    }
    private var hasRenderedFirstFrame = false

    /// Apply or remove the white outline child for a single node sprite.
    /// Mirrors the `addNewcomerHalo` pattern — the outline lives as a named
    /// child node so it tracks sprite motion automatically.
    func applySelectionOutline(nodeID: String, isSelected: Bool) {
        wakeFromRest("applySelectionOutline")   // R1
        guard let sprite = nodeSprites[nodeID] else { return }
        if let existing = sprite.children.first(where: { $0.name == "selectionOutline" }) {
            existing.removeFromParent()
        }
        guard isSelected else {
            syncOutlineEmphasis(sprite)
            return
        }
        let radius = (sprite.userData?["radius"] as? CGFloat) ?? 30
        let outline = SKShapeNode(circleOfRadius: radius + 6)
        // BUG 10 — unified selection outline colour: Klein Blue #1B59C2, raised
        // contrast over the old white. Distinct from the focus ring's cyan #00BFFF
        // (the two never coexist — entering selection is a touch that clears focus).
        outline.strokeColor = UIColor(red: 0x1B / 255.0, green: 0x59 / 255.0, blue: 0xC2 / 255.0, alpha: 1)
        if !currentIsLight, let m = mapTuning { outline.strokeColor = m.selectionRing.uiColor }   // live-39
        outline.fillColor = .clear
        outline.lineWidth = 3
        outline.zPosition = 1.0
        outline.name = "selectionOutline"
        sprite.addChild(outline)
        syncOutlineEmphasis(sprite)   // live-43-A — under Outline the orb's own ring thickens instead
    }

    /// Reconcile outlines against the current selection set. Called by
    /// CanvasView whenever `selection.selected` or `isActive` changes.
    func refreshSelectionOutlines() {
        wakeFromRest("refreshSelectionOutlines")   // R1
        let active = selection?.isActive ?? false
        let picked = selection?.selected ?? []
        for (id, sprite) in nodeSprites {
            let want = active && picked.contains(id)
            let existing = sprite.children.first(where: { $0.name == "selectionOutline" })
            if want, existing == nil {
                applySelectionOutline(nodeID: id, isSelected: true)
            } else if !want, existing != nil {
                existing?.removeFromParent()
                syncOutlineEmphasis(sprite)
            }
        }
    }

    /// #3 focus highlight on Map — the same primitive as the batch-select ring
    /// (`applySelectionOutline`) that T asked us to leverage, but in the focus
    /// colour (electric cyan `#00BFFF`) and slightly wider, so a focused orb
    /// reads as "focused" not "selected". Single-focus: any prior focus ring is
    /// removed first. `nil` clears it. Persists (a named child tracks the orb)
    /// until CanvasView clears it on the user's next touch — same
    /// `focusedHighlightNodeID` semantics as the card/tile glow.
    func applyFocusOutline(nodeID: String?) {
        wakeFromRest("applyFocusOutline")   // R1
        for (_, sprite) in nodeSprites {
            sprite.children.first(where: { $0.name == "focusOutline" })?.removeFromParent()
        }
        guard let nodeID, let sprite = nodeSprites[nodeID] else {
            syncOutlineEmphasis()
            return
        }
        let radius = (sprite.userData?["radius"] as? CGFloat) ?? 30
        let outline = SKShapeNode(circleOfRadius: radius + 6)
        outline.strokeColor = UIColor(red: 0x00 / 255.0, green: 0xBF / 255.0, blue: 0xFF / 255.0, alpha: 1)
        if !currentIsLight, let m = mapTuning { outline.strokeColor = m.focusRing.uiColor }   // live-39
        outline.fillColor = .clear
        outline.lineWidth = 4
        outline.zPosition = 1.0
        outline.name = "focusOutline"
        sprite.addChild(outline)
        syncOutlineEmphasis()
    }

    /// Animate all existing sprites to new positions (view-only rearrangement; does not
    /// mutate canvasLayout). Positions use SpriteKit convention (y-up from center).
    func rearrangeToPositions(_ positions: [String: CGPoint]) {
        wakeFromRest("rearrangeToPositions")   // R1
        for (nodeID, target) in positions {
            guard let shape = nodeSprites[nodeID] else { continue }
            shape.physicsBody?.velocity = .zero
            shape.physicsBody?.angularVelocity = 0
            let move = SKAction.move(to: target, duration: 0.55)
            move.timingMode = .easeInEaseOut
            shape.run(move, withKey: "rearrange")
        }
    }

    /// Center camera on a node and scale it up for detail preview
    func centerAndZoomNode(_ nodeID: String) {
        wakeFromRest("centerAndZoomNode")   // R1
        guard let shape = nodeSprites[nodeID],
              let view = self.view else { return }

        // Save original state
        originalCameraPosition = cameraNode.position
        originalCameraScale = cameraNode.xScale
        zoomedNodeID = nodeID

        // Save physics body and remove it (node becomes static while zoomed)
        savedPhysicsBody = shape.physicsBody
        shape.physicsBody = nil

        // Save zPosition and bring node to front
        savedZPosition = shape.zPosition
        shape.zPosition = 1000

        // Animate camera to center on node
        let cameraMove = SKAction.move(to: shape.position, duration: 0.38)
        cameraMove.timingMode = .easeInEaseOut

        // Calculate dynamic scale to match card height
        let currentNodeWidth = orbBaseWidth(shape) * shape.xScale   // live-43: the orb, not an Aura halo
        let screenWidth = view.bounds.width
        let targetWidth = (screenWidth - 80) * 0.75
        let scaleMultiplier = targetWidth / currentNodeWidth

        let nodeScale = SKAction.scale(to: scaleMultiplier, duration: 0.38)
        nodeScale.timingMode = .easeInEaseOut

        let nodeFade = SKAction.fadeAlpha(to: 0, duration: 0.38)
        nodeFade.timingMode = .easeInEaseOut

        cameraNode.run(cameraMove)
        shape.run(.group([nodeScale, nodeFade]), withKey: "zoom")

        // Update canvas state for overlay positioning
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.canvasState?.isZoomed = true
            // Center of screen in view coordinates
            self.canvasState?.zoomedNodeScreenPosition = CGPoint(
                x: view.bounds.midX,
                y: view.bounds.midY
            )
        }
    }

    /// #3 (search-navigates-by-view) — fly the camera to a node's orb WITHOUT
    /// the detail-preview treatment `centerAndZoomNode` does: no node scale-up,
    /// no fade-to-α0, no overlay, no physics removal. This is the Map consumer
    /// of the shared focus request (`requestFocus`) — "show me where it lives, in
    /// the view I'm already in." Same 0.38s ease as the grid scroll so the four
    /// views feel consistent. A scale-pulse emphasis is deliberately omitted:
    /// `applyOrbScales` rewrites each orb's scale every frame, so a hardcoded
    /// pulse would be stomped — emphasis, if wanted, belongs in that system.
    func focusNode(_ nodeID: String) {
        wakeFromRest("focusNode")   // R1
        guard let shape = nodeSprites[nodeID] else { return }
        // 2d · 1.3 — a model glide (was an SKAction on the camera node, key "focus")
        model.camera.run(MapTween(key: "focus", toCentre: SIMD2(shape.position.x, shape.position.y), duration: 0.38,
                                  curve: .easeInEaseOut))
    }

    /// Reset camera and node scale to original state
    func resetZoom() {
        wakeFromRest("resetZoom")   // R1
        guard let nodeID = zoomedNodeID,
              let shape = nodeSprites[nodeID] else {
            // If no zoomed node, just update state
            DispatchQueue.main.async { [weak self] in
                self?.canvasState?.isZoomed = false
            }
            // Delay clearing selectedNodeID to allow dismiss animation to complete
            afterWaking(0.55) { [weak self] in
                self?.canvasState?.selectedNodeID = nil
            }
            savedPhysicsBody = nil
            savedZPosition = 0
            return
        }

        // Animate camera back
        let cameraMove = SKAction.move(to: originalCameraPosition, duration: 0.38)
        cameraMove.timingMode = .easeInEaseOut

        // Scale node back to normal and fade back in
        let nodeScale = SKAction.scale(to: 1.0, duration: 0.38)
        nodeScale.timingMode = .easeInEaseOut

        let nodeFade = SKAction.fadeAlpha(to: 1, duration: 0.38)
        nodeFade.timingMode = .easeInEaseOut

        // Restore physics body and zPosition after animation completes
        let restorePhysics = SKAction.run { [weak self, weak shape] in
            guard let self = self, let shape = shape else { return }
            shape.physicsBody = self.savedPhysicsBody
            shape.zPosition = self.savedZPosition
            self.savedPhysicsBody = nil
        }

        cameraNode.run(cameraMove)
        shape.run(.sequence([.group([nodeScale, nodeFade]), restorePhysics]), withKey: "zoom")

        zoomedNodeID = nil

        // Update canvas state: set isZoomed false immediately for dismiss animation trigger
        DispatchQueue.main.async { [weak self] in
            self?.canvasState?.isZoomed = false
        }

        // Delay clearing selectedNodeID to allow dismiss animation to complete (0.53s + buffer)
        afterWaking(0.55) { [weak self] in
            self?.canvasState?.selectedNodeID = nil
        }
    }

    /// Call whenever CorpusStore.nodes or tags change.
    /// tagColors: map of tag name → UIColor for bubble coloring.
    /// expandingFrom: spawn point for drill-down expansion animation.
    /// neighborhoodCache: neighborhood assignments for cohesion forces.
    /// nodeRadii: computed radii for each node (from LayoutService)
    func syncNodes(
        _ nodes: [Node],
        layoutPositions: [String: CanvasPosition],
        tagColors: [String: UIColor] = [:],
        newNodeID: String? = nil,
        uberNodeClusters: [UberNodeCluster] = [],
        expandingFrom: CGPoint? = nil,
        neighborhoodCache: NeighborhoodCache? = nil,
        nodeRadii: [String: CGFloat] = [:],
        territoryColors: [String: UIColor] = [:],
        territorySlots: [String: Int] = [:]
    ) {
        wakeFromRest("syncNodes")   // R1
        #if DEBUG
        // Fix-up F1 — `-MapSyntheticEntries <n>`: tile the incoming library (with its layout) into a grid of copies up to
        // n entries, each copy's titles suffixed so every title is its own tile. Same density as the source library.
        var nodes = nodes, layoutPositions = layoutPositions, nodeRadii = nodeRadii
        Self.syntheticLibrary(&nodes, &layoutPositions, &nodeRadii)
        #endif
        #if DEBUG
        let syncT0 = CACurrentMediaTime()   // R2 — `-TitleTilesLog`: what a sync costs on the main thread, tiles vs per-glyph
        defer {
            if ProcessInfo.processInfo.arguments.contains("-TitleTilesLog") {
                NSLog("[SYNCNODES] %.1f ms nodes=%d tiles=%@", (CACurrentMediaTime() - syncT0) * 1000, nodes.count, TitleTiles.enabled ? "Y" : "n")
            }
        }
        #endif
        self.tagColors = tagColors
        self.territoryColors = territoryColors
        self.territorySlots = territorySlots
        positionMap = layoutPositions
        self.neighborhoodCache = neighborhoodCache
        self.currentNodes = nodes  // Cache for relatedness computation
        // 2d · 1.2 — this sync's library, staged before the sprites (they read their intrinsic radius from it; an orb
        // being re-synced keeps its intrinsic radius, its previous saved place — `animateSpriteIfNeeded` compares the
        // new target with it — and its resting scale until `captureRestingState` below).
        model.sync(stagedLibrary(nodes, nodeRadii: nodeRadii))

        // Sync regular nodes
        let incomingNodeIDs = Set(nodes.map { $0.id })
        let existingNodeIDs = Set(nodeSprites.keys)

        // Resting state: physics wake removed (continuous forces disabled)
        let hasNewNodes = !incomingNodeIDs.subtracting(existingNodeIDs).isEmpty
        if hasNewNodes && nodeSprites.isEmpty {
            print("[Layout] Initial sync for \(nodes.count) nodes")
        }

        // Remove deleted nodes
        for id in existingNodeIDs.subtracting(incomingNodeIDs) {   // (the staged library has none of them)
            nodeSprites[id]?.removeFromParent()
            nodeSprites.removeValue(forKey: id)
            nodeOnScreenDiameter.removeValue(forKey: id)   // grid-warp caches
            nodeTitleLodFade.removeValue(forKey: id)
        }

        // Add or update regular nodes
        let newlyAddedIDs = incomingNodeIDs.subtracting(existingNodeIDs)
        for (index, node) in nodes.enumerated() {
            if nodeSprites[node.id] == nil {
                let isNew = node.id == newNodeID
                let spawnPoint = expandingFrom != nil && newlyAddedIDs.contains(node.id) ? expandingFrom : nil
                let stagger = expandingFrom != nil ? TimeInterval(index) * 0.03 : 0
                addNodeSprite(node, isNew: isNew, spawnPoint: spawnPoint, stagger: stagger)
            } else {
                updateNodeSprite(node)
                // Animate to new position if changed
                animateSpriteIfNeeded(nodeID: node.id)
            }
        }

        // 2d · 1.1 / 1.2 — the one visiting order (`orderedIDs`) = the library's sorted ids, set by the staged library.
        assert(orderedIDs == nodeSprites.keys.sorted(), "the library's ids are the sprites' ids, sorted")

        // Sync Über-nodes
        let incomingUberIDs = Set(uberNodeClusters.map { $0.id })
        let existingUberIDs = Set(uberNodeSprites.keys)

        // Remove deleted Über-nodes
        for id in existingUberIDs.subtracting(incomingUberIDs) {
            uberNodeSprites[id]?.removeFromParent()
            uberNodeSprites.removeValue(forKey: id)
        }

        // Add or update Über-nodes
        for cluster in uberNodeClusters {
            if uberNodeSprites[cluster.id] == nil {
                addUberNodeSprite(cluster, childNodes: nodes)
            } else {
                updateUberNodeSprite(cluster, childNodes: nodes)
            }
        }

        // live-44 — Aura bakes each orb's colours when it styles it; a sync can bring the territory colours later
        // (launching straight into Aura showed neutral grey orbs until a look switch). Restyle on the next frame.
        if !auraStyleKey.isEmpty { auraStyleKey = "stale" }
        if !washStyleKey.isEmpty { washStyleKey = "stale" }
        if !study2StyleKey.isEmpty { study2StyleKey = "stale" }

        // Canonical resting state: capture target positions and scales from the layout.
        // Reads `positionMap` / `nodeRadii` (the layout's target outputs), not mid-animation
        // sprite state — so engagements during a layout transition still resolve to the
        // correct fingerprint when they disengage.
        captureRestingState()
    }

    /// 2d · 1.2 — the library for a sync, before its sprites exist: the sorted ids, each orb's base values from its
    /// node, and for an orb already on the Map its previous intrinsic radius, saved place and resting scale (a new orb:
    /// the layout's radius or `bubbleRadius`, as `addNodeSprite` records it; its saved place from the layout).
    private func stagedLibrary(_ nodes: [Node], nodeRadii: [String: CGFloat]) -> MapLibrary {
        let previous = model.library
        var lib = MapLibrary(ids: nodes.map(\.id))
        var done = Set<String>()
        for node in nodes where done.insert(node.id).inserted {
            guard let i = lib.index[node.id] else { continue }
            lib.targetRadius[i] = nodeRadii[node.id].map { Double($0) }
            if nodeSprites[node.id] != nil, let j = previous.index[node.id] {
                lib.radius[i] = previous.radius[j]
                lib.home[i] = previous.home[j]
                lib.restingScale[i] = previous.restingScale[j]
            } else {
                lib.radius[i] = Double(nodeRadii[node.id] ?? bubbleRadius(for: node))
                let p = storedPosition(for: node.id)
                lib.home[i] = SIMD2(p.x, p.y)
            }
            lib.baseFill[i] = Self.rgbaVec(bubbleColor(for: node))
            lib.title[i] = node.title
            lib.isMeta[i] = node.isMeta
            lib.isPrivate[i] = node.isPrivate
            lib.territorySlot[i] = territorySlots[node.id]
        }
        lib.labels = previous.labels
        lib.panBoundsCentre = previous.panBoundsCentre
        lib.panBoundsLimit = previous.panBoundsLimit
        return lib
    }

    /// 2d · 1.2 — the orbs' base colours as `bubbleColor` gives them now (after a live territory re-tint).
    private func refreshLibraryBaseFill() {
        let lib = model.library
        var fill = lib.baseFill
        var done = Set<String>()
        for node in currentNodes where done.insert(node.id).inserted {
            if let i = lib.index[node.id] { fill[i] = Self.rgbaVec(bubbleColor(for: node)) }
        }
        model.setBaseFill(fill)
    }

    #if DEBUG
    private static let syntheticTarget: Int = UserDefaults.standard.integer(forKey: "MapSyntheticEntries")

    private static func syntheticLibrary(_ nodes: inout [Node], _ positions: inout [String: CanvasPosition],
                                         _ radii: inout [String: CGFloat]) {
        let target = syntheticTarget, base = nodes.filter { positions[$0.id] != nil }
        guard target > nodes.count, !base.isEmpty else { return }
        let xs = base.compactMap { positions[$0.id]?.x }, ys = base.compactMap { positions[$0.id]?.y }
        let w = (xs.max()! - xs.min()!) * 1.08 + 200, h = (ys.max()! - ys.min()!) * 1.08 + 200
        let copies = Int((Double(target - nodes.count) / Double(base.count)).rounded(.up))
        let cols = Int(Double(copies + 1).squareRoot().rounded(.up))
        let enc = JSONEncoder(), dec = JSONDecoder()
        var added = 0
        outer: for c in 1...copies {
            let dx = w * Double(c % cols), dy = h * Double(c / cols)
            for n in base {
                guard nodes.count < target else { break outer }
                guard let data = try? enc.encode(n),
                      var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let id = n.id + "-syn\(c)"
                obj["id"] = id
                obj["title"] = (n.title.isEmpty ? "Entry" : n.title) + " \(c + 1)"
                guard let d2 = try? JSONSerialization.data(withJSONObject: obj), let copy = try? dec.decode(Node.self, from: d2)
                else { continue }
                nodes.append(copy)
                let p = positions[n.id]!
                positions[id] = CanvasPosition(x: p.x + dx, y: p.y + dy)
                if let r = radii[n.id] { radii[id] = r }
                added += 1
            }
        }
        NSLog("[SYNTHETIC] +%d entries → %d (copies=%d grid=%d cols)", added, nodes.count, copies, cols)
    }
    #endif

    /// Populate `nodeRestingPositions` / `nodeRestingScales` from the current layout's
    /// target outputs. Called at the end of every `syncNodes` (initial sync and recompute).
    /// Never call from gesture paths.
    private func captureRestingState() {
        // 2d · 1.2 — into the model's library (the scene's `nodeRestingPositions` / `nodeRestingScales` are views of it).
        var lib = model.library
        for (i, nodeID) in lib.ids.enumerated() where nodeSprites[nodeID] != nil {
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

    // MARK: - Pan boundary (rubber-banded circular clamp)

    /// A CIRCLE, not a rect, deliberately: a disc has no corner, so resistance is identical in every
    /// direction and a diagonal flick feels exactly like a sideways one.
    /// 2d · 1.2 — the constants live in the model (`MapPanBounds`, MapModel.swift); CGFloat here for the scene's maths.
    private enum PanBounds {
        static let slack = CGFloat(MapPanBounds.slack)
        static let emptyCorpusFloor = CGFloat(MapPanBounds.emptyCorpusFloor)
        static let rubberBandCoefficient = CGFloat(MapPanBounds.rubberBandCoefficient)
        static let springKey = MapPanBounds.springKey
    }

    // 2d · 1.2 — views of the model's library (`MapLibrary.computePanBounds`).
    private var panBoundsCentre: CGPoint { CGPoint(x: model.library.panBoundsCentre.x, y: model.library.panBoundsCentre.y) }
    private var panBoundsLimit: CGFloat { CGFloat(model.library.panBoundsLimit) }

    /// Recompute the pannable disc from RESTING positions — never live ones. Orbs near screen centre
    /// are amplified by the annulus every frame, and `applyBandRelaxation` displaces them, so bounds
    /// taken from live positions would PULSE as the camera moves. Same discipline as the relaxation
    /// (which also recomputes from resting each frame) and the grid warp's frame-invariant mass refs.
    ///
    /// O(n), one pass — it replaces the O(n²) median-spacing pass that used to run here for a value
    /// nothing read.
    private func computePanBounds() {
        model.computePanBounds()   // 2d · 1.2 — the model's library owns the disc (`MapLibrary.computePanBounds`)
        // The corpus may have SHRUNK (nodes deleted) leaving the camera outside the new disc. Ease it
        // in here, at the moment the bounds change, rather than letting the next pan snap it — the
        // rubber-band formula maps a far-outside position straight to just-past-the-limit, which would
        // read as a teleport. One spring, shared with release + coast.
        springCameraInsideBounds()
    }

    /// Compress a desired camera position radially once it passes the boundary — the standard iOS
    /// curve, so resistance grows with distance and ASYMPTOTES rather than stopping dead. Applied
    /// along the centre→position direction, which is what makes the feel rotationally uniform.
    /// Inside the disc this returns `desired` untouched, so normal panning is bit-for-bit as before.
    private func rubberBanded(_ desired: CGPoint) -> CGPoint { model.rubberBanded(desired) }   // 2d · 1.3

    /// THE spring — one implementation, three entry points (pan release, coast crossing, corpus
    /// shrink). Eases the camera to the nearest point ON the boundary and kills any coast so the two
    /// can't fight. No-op while the camera is inside.
    private func springCameraInsideBounds() {
        model.springCameraInsideBounds()   // 2d · 1.3 — a model glide (the 0.35 s easeOut spring), was an SKAction
    }

    // MARK: - Lens (a): global zoom-ramp on idle orb scale + label LOD

    /// Last `model.camera.scale` the idle ramp was applied at. `-1` forces a
    /// re-apply on the next idle frame (used on entering idle + on a DEBUG dial).
    private var lastRampCameraScale: CGFloat = -1
    private var lastRampCameraPos: CGPoint = .init(x: -1e9, y: -1e9)   // Brief AT — camera-still skip
    private var lastOrbScaleCount = -1
    private var lastBandCameraScale: CGFloat = -1
    private var lastBandCameraPos: CGPoint = .init(x: -1e9, y: -1e9)

    /// Global zoom → idle-scale multiplier ∈ [minShrink, 1.0]. `model.camera.scale`
    /// is 1.0 at rest and LARGER when zoomed OUT (SpriteKit camera). Zoomed in
    /// (≤ zoomIn) → 1.0 (orbs at the `OrbTuning.sizeScale` max); zoomed out
    /// (≥ zoomOut) → minShrink (airy); smoothstep between. Pure scalar of zoom.
    private func zoomRampScale(_ cameraScale: CGFloat) -> CGFloat {
        let zin = LensTuning.zoomIn, zout = LensTuning.zoomOut
        if cameraScale <= zin { return 1.0 }
        if cameraScale >= zout { return LensTuning.minShrink }
        let t = (cameraScale - zin) / max(zout - zin, 0.0001)
        let smooth = t * t * (3 - 2 * t)                      // smoothstep 0→1
        return 1.0 + (LensTuning.minShrink - 1.0) * smooth    // lerp 1.0 → minShrink
    }

    /// Clamped smoothstep, for the label LOD fade band.
    private func smoothstepClamp(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - e0) / max(e1 - e0, 0.0001), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Global `u_corner_radius` for the current zoom, on the SAME band as the scale
    /// ramp: zoomed in (≤ zoomIn) → cornerMin (rounded-square text box); zoomed out
    /// (≥ zoomOut) → 0.5 (circle, shape-reading); smoothstep between. Set once per
    /// frame on the shared shader → all orbs morph together, still one batch.
    private func cornerRadiusForZoom(_ cameraScale: CGFloat) -> CGFloat {
        let zin = LensTuning.zoomIn, zout = LensTuning.zoomOut
        let cmin = LensTuning.cornerMin
        if cameraScale <= zin { return cmin }
        if cameraScale >= zout { return 0.5 }
        let t = (cameraScale - zin) / max(zout - zin, 0.0001)
        let smooth = t * t * (3 - 2 * t)
        return cmin + (0.5 - cmin) * smooth
    }

    /// Gentle center-magnify: `1 + amplitude·envelope` at the viewport center,
    /// smoothstep falloff to `1.0` by `radius` (screen-pt band width). `dist` is
    /// scene-space; `/cameraScale` makes the band a consistent SCREEN size. The
    /// `envelope` (0→1, the zoom bloom) scales the bump so on/off is gradual.
    /// Normalized centrality: 1 dead-center → 0 at/beyond the falloff radius (screen).
    private func annulusFalloff(_ dist: CGFloat, cameraScale: CGFloat) -> CGFloat {
        let screenDist = dist / max(cameraScale, 0.0001)
        let t = min(screenDist / max(AnnulusTuning.radius, 1), 1)   // 0 center → 1 edge
        return 1 - (t * t * (3 - 2 * t))                            // 1 center → 0 edge
    }
    private func annulusAmplify(_ dist: CGFloat, cameraScale: CGFloat, envelope: CGFloat) -> CGFloat {
        1 + AnnulusTuning.amplitude * annulusFalloff(dist, cameraScale: cameraScale) * envelope
    }

    #if DEBUG
    private var mapCompLogTick = 0   // Brief AU — throttle the -MapCompLogDriver readout
    #endif

    /// PER-FRAME orb scale + label LOD. `scale = restingScale × zoomRamp × annulus
    /// Amplify(dist to viewport center)`, magnifying nodes near SCREEN CENTER as the
    /// zoom BLOOM envelope (0→1 across onset…fullZoom) opens — no hard on/off
    /// lurch. Off (envelope 0) → early-out on unchanged zoom. NEVER moves a node.
    private func applyOrbScales() {
        // 2d · 1.2 — the library's views, read once for the loops below
        let nodeRestingPositions = self.nodeRestingPositions, nodeRestingScales = self.nodeRestingScales
        let nodeIntrinsicRadii = self.nodeIntrinsicRadii, orderedIDs = self.orderedIDs
        let cameraScale = model.camera.scale
        let ramp = zoomRampScale(cameraScale)
        let envelope = AnnulusTuning.envelope(cameraScale)
        let annulusOn = envelope > 0.001
        let compOn = true
        let camPos = model.camera.position
        // Brief AT — SKIP the whole per-orb pass when the camera is STATIC, no card is animating, and the
        // orb set is unchanged. Everything this computes (scale, the screen-fixed focus matte a_defocus,
        // the reading driver, title LOD) is a pure function of the camera + HOME positions, so it's
        // identical frame-to-frame at rest. This is what stops applyOrbScales ticking over all 5235 orbs
        // every idle frame — the resting-CPU cost T's tuner build flagged. (Band relaxation moves sprite
        // POSITIONS, which this pass never reads, so skipping is safe while the band micro-settles.)
        let camStill = abs(cameraScale - lastRampCameraScale) < 0.0005
            && abs(camPos.x - lastRampCameraPos.x) < 0.01 && abs(camPos.y - lastRampCameraPos.y) < 0.01
        if camStill && activeCardID == nil && nodeSprites.count == lastOrbScaleCount && !TitleTiles.shared.needsPass { return }
        lastRampCameraScale = cameraScale
        lastRampCameraPos = camPos
        lastOrbScaleCount = nodeSprites.count
        let lod = LensTuning.labelLOD
        let fadeHi = lod * 1.5
        // Fix-up F1b — which titles need their tile: in view or within `titleWantMargin` screens of it, and at or past
        // `titleWantPreFade` × the LOD fade's start (built before they fade in).
        TitleTiles.shared.beginPass()
        // The want box: the screen plus `titleWantMargin` all round, stretched along the camera's motion by
        // `titleWantLookahead` seconds of it (screen pt, signed, relative to the camera).
        let wantNow = mapClockNow()   // 2d · 1.0 — the frame clock (synthetic under the proof harness)
        let wantDT = wantNow - titleWantLastT
        var lookX: CGFloat = 0, lookY: CGFloat = 0
        if wantDT > 0, wantDT < 0.25 {
            lookX = (camPos.x - titleWantLastCam.x) / CGFloat(wantDT) * Self.titleWantLookahead / max(cameraScale, 0.0001)
            lookY = (camPos.y - titleWantLastCam.y) / CGFloat(wantDT) * Self.titleWantLookahead / max(cameraScale, 0.0001)
        }
        titleWantLastT = wantNow; titleWantLastCam = camPos
        let mW = size.width * Self.titleWantMargin, mH = size.height * Self.titleWantMargin
        let wantX0 = -size.width / 2 - mW + min(lookX, 0), wantX1 = size.width / 2 + mW + max(lookX, 0)
        let wantY0 = -size.height / 2 - mH + min(lookY, 0), wantY1 = size.height / 2 + mH + max(lookY, 0)
        // Brief AU — READING-MODE focus weight (library-size-independent). Driver = the average ON-SCREEN
        // title LOD (last frame's cached lodFade; a 1-frame lag is imperceptible). onset/ramp remap it.
        // Also publish the driver + camera scale + median on-screen orb radius (pt) for the tuner Copy.
        var readingWeight: Float = 0
        if compOn {
            let halfW = size.width / 2, halfH = size.height / 2
            var lodSum: Float = 0, onCount = 0
            var radii: [Float] = []; radii.reserveCapacity(nodeSprites.count)
            for id in orderedIDs {   // 2d · 1.1 — fixed order (a Float sum)
                guard let home = nodeRestingPositions[id] else { continue }
                let sx = (home.x - camPos.x) / max(cameraScale, 0.0001)
                let sy = (home.y - camPos.y) / max(cameraScale, 0.0001)
                guard abs(sx) <= halfW, abs(sy) <= halfH else { continue }   // on-screen only
                lodSum += Float(nodeTitleLodFade[id] ?? 0); onCount += 1
                if let dia = nodeOnScreenDiameter[id] { radii.append(Float(dia) / 2) }
            }
            let avgLOD = onCount > 0 ? lodSum / Float(onCount) : 0
            readingWeight = MapCompTuning.focusWeight(driver: avgLOD,
                                                      onset: MapCompTuning.defFocusOnset,
                                                      ramp: MapCompTuning.defFocusRamp)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-MapCompLogDriver") {
                mapCompLogTick += 1
                let medianR = radii.isEmpty ? 0 : radii.sorted()[radii.count / 2]
                if mapCompLogTick % 60 == 0 {
                    NSLog("[MapComp] scale=%.3f onScreenOrbs=%d driver(avgLOD)=%.3f medianR=%.1fpt readingWeight=%.3f",
                          cameraScale, onCount, avgLOD, medianR, readingWeight)
                }
            }
            #endif
        }
        for nodeID in orderedIDs {   // 2d · 1.1 — fixed order (the title tiles are wanted in it)
            guard let sprite = nodeSprites[nodeID] else { continue }
            let resting = nodeRestingScales[nodeID] ?? 1.0
            var scale = resting * ramp
            if annulusOn {
                // Amplify off the node's HOME distance (not its displaced sprite
                // position) so scale and the relaxation don't feed back on each other.
                let home = nodeRestingPositions[nodeID] ?? sprite.position
                let dx = home.x - camPos.x
                let dy = home.y - camPos.y
                // Double-bump damp: as the committing node's card inflates, fade its
                // annulus contribution so it doesn't amplify THEN morph (two bumps).
                var env = envelope
                if nodeID == activeCardID { env *= 1 - smoothstepClamp(0.3, 0.6, cardProgress) }
                scale *= annulusAmplify(hypot(dx, dy), cameraScale: cameraScale, envelope: env)
            }
            sprite.setScale(scale)
            if compOn {
                // Brief AS/AU — per-orb tilt-shift matte D from the orb's SCREEN Y (0 top … 1 bottom),
                // scaled by the READING-MODE weight (0 at the overview → full once titles are readable).
                // Consumed by the orb dark branch (dim+desat) AND the light branch (fade toward ground).
                let home = nodeRestingPositions[nodeID] ?? sprite.position
                let sy = (home.y - camPos.y) / max(cameraScale, 0.0001)
                let yn = Float(min(max(0.5 - sy / size.height, 0), 1))
                // live-19 (4): the per-node attribute API lives on SKSpriteNode (SKNode's is deprecated since iOS 10).
                (sprite as? SKSpriteNode)?.setValue(SKAttributeValue(float: MapCompTuning.defocus(yn) * readingWeight),
                                                    forAttribute: "a_defocus")
            }
            guard let intrinsic = nodeIntrinsicRadii[nodeID] else { continue }
            // On-screen diameter (pt) = worldDiameter · spriteScale / cameraScale.
            let worldToScreen = scale / max(cameraScale, 0.0001)
            let onScreen = (intrinsic * 2) * worldToScreen
            // Orb edge crispness: drive the SDF feather to a screen-constant width so
            // zooming in doesn't blow the 1px edge into a soft blur (see updateOrbEdgeAA).
            updateOrbEdgeAA(sprite, onScreen: onScreen)

            // Title LOD fade — computed for EVERY orb (title-bearing or not, so the guard below can't
            // starve the grid-warp cache) and HOISTED above the title guard. Same value drives the
            // title alpha; the grid warp reads it so an orb's pinch fades in with its title (below).
            let lodFade = smoothstepClamp(lod, fadeHi, onScreen)
            // ONE derivation of on-screen size + title fade, cached here for the grid warp, which
            // MUST NOT recompute them (two copies of `intrinsic × xScale / cs` would drift).
            nodeOnScreenDiameter[nodeID] = onScreen   // pt
            nodeTitleLodFade[nodeID] = lodFade

            guard let title = sprite.children.first(where: { $0.name == "titleLabel" }) else { continue }
            title.alpha = lodFade   // culls the container cleanly at 0
            // MSDF glyph labels: the custom shader ignores SKNode.alpha, so push the LOD
            // fade to the glyphs as a_lod_alpha (with scale-aware smoothing, one pass).
            // Across the WHOLE band (not gated at alpha > 0) so the fade-IN from zero is
            // smooth — the loop already runs only on zoom-change / annulus, so it's cheap.
            if MSDFLabel.isGlyphContainer(title) {
                MSDFLabel.applyLOD(container: title, lodAlpha: lodFade,
                                   worldToScreenPt: worldToScreen, contentScale: glyphContentScale)
                if onScreen >= lod * Self.titleWantPreFade {
                    let home = nodeRestingPositions[nodeID] ?? sprite.position
                    let dx = (home.x - camPos.x) / max(cameraScale, 0.0001), dy = (home.y - camPos.y) / max(cameraScale, 0.0001)
                    let sx = abs(dx), sy = abs(dy)
                    let r = onScreen / 2
                    if dx >= wantX0 - r, dx <= wantX1 + r, dy >= wantY0 - r, dy <= wantY1 + r {
                        let visible = lodFade > 0 && sx <= size.width / 2 + r && sy <= size.height / 2 + r
                        // Nearest the screen first; titles still below the fade come after those already fading.
                        let outside = max(sx - size.width / 2, 0) / size.width + max(sy - size.height / 2, 0) / size.height
                        MSDFLabel.wantTile(title, urgent: visible, priority: outside + (lodFade > 0 ? 0 : 1))
                    }
                }
            }
        }
    }

    /// Fix-up F1b — the title tile look-ahead: 15% of the screen beyond each edge plus 0.35 s of the camera's motion
    /// ahead, and from 75% of the LOD fade's start.
    static let titleWantMargin: CGFloat = 0.15
    static let titleWantLookahead: CGFloat = 0.35
    static let titleWantPreFade: CGFloat = 0.75

    /// Cached `view.contentScaleFactor` for MSDF smoothing (device px per point).
    private var glyphContentScale: CGFloat { view?.contentScaleFactor ?? 3.0 }

    /// Brief AT (baked) — push the LOCKED Map-comp constants into the shaders per appearance. DARK: the orb
    /// dark branch (focus dim+desat, AE inner glow) + the dark-gated ripple. LIGHT: the orb light branch
    /// (AE translate + baked OKLCH palette + fade toward ground, at orb opacity) + the owned opaque #FFEEED
    /// ground. Pool + light rim are gone. Constant per appearance; re-pushed per frame (cheap).
    private func applyMapComp() {
        func setOrb(_ n: String, _ v: Float) { orbSpriteShader.uniforms.first { $0.name == n }?.floatValue = v }
        func setGrid(_ n: String, _ v: Float) { gridNode?.fillShader?.uniforms.first { $0.name == n }?.floatValue = v }
        if currentIsLight {
            setOrb("u_light_hue", MapCompTuning.lightHueShift)
            setOrb("u_light_sat", MapCompTuning.lightSatMul)
            setOrb("u_light_val_add", MapCompTuning.lightValAdd)
            setOrb("u_light_focus", MapCompTuning.lightFocusBase * MapCompTuning.lightFocus)
            setOrb("u_orb_opacity", MapCompTuning.orbOpacity)
            orbSpriteShader.uniforms.first { $0.name == "u_pal_lch" }?
                .vectorFloat3Value = vector_float3(MapCompTuning.palLightness, MapCompTuning.palChroma,
                                                   MapCompTuning.palHueDeg * Float.pi / 180)   // deg → rad
            orbSpriteShader.uniforms.first { $0.name == "u_ground_color" }?
                .vectorFloat3Value = Self.lightGroundRGB
            // Grid: opaque owned #FFEEED ground; no pool, no ripple.
            setGrid("u_ripple_amt", 0)
            setGrid("u_light_ground_on", 1)
            gridNode?.fillShader?.uniforms.first { $0.name == "u_ground_color" }?
                .vectorFloat3Value = Self.rgb3(MapCompTuning.lightGroundHex)
        } else {
            let fs = MapCompTuning.defFocusStrength
            setOrb("u_defocus_val", MapCompTuning.dim * fs)
            setOrb("u_defocus_sat", MapCompTuning.desat * fs)
            setOrb("u_ar_glow_op",  MapCompTuning.defGlowOpacity)
            setOrb("u_orb_opacity", 1.0)                 // dark = fully opaque (byte-identical premultiply)
            setOrb("u_glow_size",   MapCompTuning.glowSizeRel)
            setGrid("u_ripple_amt", MapCompTuning.defRippleStrength)
            setGrid("u_light_ground_on", 0)
            // Restore the dark ripple ground (#111115) after any light→dark flip left the light hex here.
            gridNode?.fillShader?.uniforms.first { $0.name == "u_ground_color" }?
                .vectorFloat3Value = vector_float3(0.0667, 0.0667, 0.0824)
            if let m = mapTuning { applyMapDarkTuning(m) }
        }
        // 1.1-B — the Pro-edited ground (colour + optional gradient) on the grid; nil = today's ground exactly.
        if let grid = gridNode {
            if let o = MapGround.override(light: currentIsLight) {
                BackgroundGridNode.setGround(grid, color: o.colorRGB, gradient: o.gradient ? (o.color2RGB, o.direction) : nil)
            } else {
                grid.fillShader?.uniformNamed("u_grad_dir")?.vectorFloat2Value = .zero
            }
        }
        applyMapLook(mapTuning)   // live-43 — the orb look on both grounds (Aura, Outline)
    }

    /// 1.1-B — the light Map's ground as one colour (the orb shaders' "ground"; a gradient's middle): the Pro edit, or #FFEEED.
    static var lightGroundRGB: vector_float3 { MapGround.override(light: true)?.meanRGB ?? rgb3(MapCompTuning.lightGroundHex) }

    /// live-48 — the tuner's Map values AS DRAWN: thermal ≥ .critical → the orb look is Flat until the phone cools (the
    /// tuner keeps T's pick, nothing in the UI changes; the look returns by itself). Every look read in the scene goes
    /// through here, so the title ink, Wash, the ground's grain and the Glass tilt follow.
    /// pro-build — EVERY build: the baked values (T's final, `MapDarkTuning.today`; TestFlight / DEBUG: the tuner's when it is
    /// live), wearing the user's Map look (`MapLookChoice.effective`: a Pro look only with Pro; Flat otherwise).
    private var mapTuning: MapDarkTuning? {
        #if DEBUG || TESTFLIGHT
        var m = AppearanceTuning.mapDark ?? MapDarkTuning.today
        #else
        var m = MapDarkTuning.today
        #endif
        m.orbLook = MapLookChoice.effective
        if MapHeatGuard.shared.critical { m.orbLook = .flat }
        // 1.1-B — the Pro-edited dark ground + dots (a gradient's middle stands in where one colour is needed).
        if let o = MapGround.override(light: false) {
            m.ground = TunerHSL(hex: Self.hex6(o.meanRGB)); m.dot = TunerHSL(hex: o.dotShown); m.dotOpacity = o.dotOpacity
        }
        m.applyStrength(MapLookStrength.effective(m.orbLook))   // 1.1-B — the Pro look's Subtle / Medium / Strong
        #if DEBUG
        let sk = "\(m.orbLook.rawValue)/\(MapLookStrength.effective(m.orbLook).label)"
        if sk != Self.lastStrengthLog {
            Self.lastStrengthLog = sk
            NSLog("[STRENGTH] %@ aura spread=%.2f warp=%.2f rim=%.2f · wash bleed=%.2f · riso fringe=%.2f · outline ring=%.1f", sk,
                  m.aura.spread, m.aura.warp, m.aura.rim, m.wash.bleed, m.riso.fringe, m.outline.ringWidth)
        }
        #endif
        return m
    }
    /// live-48 — a Pro look (Glass, Aura, Eclipse; Wash on the light Map) is what the orbs wear → 60 fps while panning.
    private var proLookShowing = false
    /// live-48 — Low Power / thermal ≥ .serious → the small-orb level of detail on EVERY orb (Aura, Eclipse, Wash).
    private var lodAllOrbs = false
    /// live-48 — below this on-screen radius (pt) Eclipse draws the plain ramp (no warp) and Wash drops bleed + granulation,
    /// fading over ± 3 pt. DEBUG `-MapLODRadius <pt>` (0 = off) for A/B stills.
    static let lodRadiusPt: Double = lodArg("MapLODRadius") ?? 28
    /// live-48 — Aura's: OFF. Its warp moves WHICH stop shows (the orb's colour), not fine detail, so the plain ramp is
    /// visible at every size (20–28 pt orbs: mean Δ 30–75 / 255 vs 2–6 for Eclipse), and after the noise texture it saves
    /// ~0.02 ms. Low Power / thermal ≥ .serious still drop it on every orb (lodAllOrbs). DEBUG `-MapAuraLODRadius <pt>`.
    static let auraLodRadiusPt: Double = lodArg("MapAuraLODRadius") ?? 0
    private static func lodArg(_ key: String) -> Double? {
        #if DEBUG
        if let v = UserDefaults.standard.object(forKey: key) as? String, let d = Double(v) { return d }
        #endif
        return nil
    }

    /// live-39 — the TestFlight tuner's dark-Map values over the baked ones (pushed per frame; dark only).
    private func applyMapDarkTuning(_ m: MapDarkTuning) {
        func orb(_ n: String) -> SKUniform? { orbSpriteShader.uniforms.first { $0.name == n } }
        func grid(_ n: String) -> SKUniform? { gridNode?.fillShader?.uniforms.first { $0.name == n } }
        orb("u_ar_glow_op")?.floatValue = Float(m.orbGlowOpacity)
        orb("u_ar_glow_col")?.vectorFloat3Value = m.orbGlow.simd
        grid("u_warp_shrink")?.floatValue = Float(m.effectiveShrink)   // live-40 — "Dots shrink under orbs" (mode 0 ignores it)
        orb("u_ground_color")?.vectorFloat3Value = m.ground.simd   // the dark branch reads it only for Fresnel + Glass
        grid("u_ground_color")?.vectorFloat3Value = m.ground.simd
        grid("u_ripple_amt")?.floatValue = Float(m.ambientAmount)
        grid("u_ripple_color")?.vectorFloat3Value = m.ambient.simd
        // Rings follow the tuner live; recolour only when their inputs change.
        let ringKey = m.focusRing.hex + m.selectionRing.hex
        if ringKey != lastRingKey {
            lastRingKey = ringKey
            for (_, sprite) in nodeSprites {
                for c in sprite.children {
                    if c.name == "focusOutline" { (c as? SKShapeNode)?.strokeColor = m.focusRing.uiColor }
                    if c.name == "selectionOutline" { (c as? SKShapeNode)?.strokeColor = m.selectionRing.uiColor }
                }
            }
        }
    }
    private var lastTitleInkKey = "flat"
    private var lastRingKey = ""

    /// live-45-B — DEBUG `-MapAuraOnLight`: draw Aura on the light Map anyway (the one comparison row for T's call).
    #if DEBUG
    static let auraOnLightDebug = ProcessInfo.processInfo.arguments.contains("-MapAuraOnLight")
    #else
    static let auraOnLightDebug = false
    #endif
    #if DEBUG
    private var swatchFramed = false
    private var swatchFamily: (String, Int)?
    private var inkTourActive = false   // 1.1-A (4) `-InkStillTour`
    #if DEBUG
    private static var lastStrengthLog = ""   // 1.1-B `[STRENGTH]`: log the drawn values once per look / strength change
    #endif
    static let noTitlesDebug = ProcessInfo.processInfo.arguments.contains("-MapNoTitles")
    #endif
    /// live-50b — DEBUG `-MapStudyLightGlass`: the light Map draws the study's Light Glass (live-49 / 50) instead of Glass, for A/B stills.
    #if DEBUG
    static let studyLightGlassDebug = ProcessInfo.processInfo.arguments.contains("-MapStudyLightGlass")
    #else
    static let studyLightGlassDebug = false
    #endif

    /// live-43 — the orb look on BOTH grounds, per frame (cheap: writes only on change). Fresnel, Glass and (live-45-B)
    /// Aura are dark-only (the light Map draws Flat for them); Aura swaps every orb to its own shader; Outline is u_fr_on 3 with its levers in
    /// u_gl_look col 0. Title ink and the Outline emphasis follow the look.
    private func applyMapLook(_ md: MapDarkTuning?) {
        func orb(_ n: String) -> SKUniform? { orbSpriteShader.uniforms.first { $0.name == n } }
        let m = md ?? .today
        let look: MapOrbLook = (currentIsLight && !m.orbLook.bothGrounds && !(m.orbLook.drawsWashOnLight && Self.auraOnLightDebug))
            ? .flat : m.orbLook
        let mode: Float = look == .fresnel ? 1 : look == .glass ? 2 : look == .outline ? 3 : 0
        if orb("u_fr_on")?.floatValue != mode { orb("u_fr_on")?.floatValue = mode }
        if let u = orb("u_gl_look") {
            var lk = u.matrixFloat4x4Value
            switch look {
            case .fresnel:
                let f = m.fresnel
                lk.columns.0 = vector_float4(Float(f.bodyTint), Float(f.bodyDarkness), Float(f.rimBrightness), Float(f.rimWidth))
                lk.columns.1 = vector_float4(Float(f.rimPower), Float(f.rimIntensity), Float(f.innerGlow), Float(f.highlight))
            case .glass:   // cols 2 (highlight) + the arcs are syncGlassOrbs'
                let g = m.glassFor(light: currentIsLight)   // live-50c: each Map's own values
                lk.columns.0 = vector_float4(Float(g.caustic), Float(g.causticSize), Float(g.causticColour), Float(g.tint))   // live-52
                lk.columns.1 = vector_float4(Float(g.brightness), Float(g.edge), Float(g.innerShadow), Float(g.dispersion))
            case .outline:
                let o = m.outline
                lk.columns.0 = vector_float4(Float(o.ringWidth), Float(currentIsLight ? o.ringOpacityLight : o.ringOpacityDark),
                                             Float(o.fillOpacity), 0)
            case .flat, .aura, .eclipse, .riso, .gradient: break
            }
            if lk != u.matrixFloat4x4Value { u.matrixFloat4x4Value = lk }
        }
        // The light Map draws its orbs at 70% (Brief AW); the Outline's own opacities replace that.
        // live-50b: Glass carries its own transmittance on the light Map too → full opacity, as on dark.
        if currentIsLight { orb("u_orb_opacity")?.floatValue = (look == .outline || look == .glass) ? 1 : MapCompTuning.orbOpacity }
        // live-46 / 47 — the Pro looks (Aura, Eclipse) on the light Map are Wash (unstyle the other look first: both own the
        // sprites).
        let washOn = currentIsLight && m.orbLook.drawsWashOnLight && !Self.auraOnLightDebug
        let studyLight = look == .aura || look == .eclipse
        let s2 = study2Kind(m)   // live-49 — Light Glass (Glass on the light Map), Riso, Gradient
        proLookShowing = washOn || s2 != nil || look == .glass || look == .aura || look == .eclipse || look == .fresnel   // live-48
        lodAllOrbs = MapHeatGuard.shared.stressed
        // Each shader owns the sprites it styles: unstyle the others first.
        if let s2 { syncAura(nil); syncWash(nil); syncStudy2(m, kind: s2) }
        else if washOn { syncStudy2(nil, kind: nil); syncAura(nil); syncWash(m) }
        else { syncStudy2(nil, kind: nil); syncWash(nil); syncAura(studyLight ? m : nil, eclipse: look == .eclipse) }
        // The ground's share of the study's paper / grain (grid u_light_ground_on): light = 1 + paper while Wash shows;
        // dark = −grain while Aura / Eclipse shows (0 = none).
        // live-49: u_grain_cfg = (grain coefficient, the chroma term 0/1, paper fibres 0/1).
        // live-51 (T: the grain painted the background too and he couldn't judge it): grain lives on the orbs only. The
        // ground is the Flat ground for every look (light 1, dark 0, cfg 0); each orb keeps its own grain × coverage.
        // Wash's paper fibres + paper grain and Riso's light-Map fibres existed ONLY on the ground, so they are gone; their
        // orbs are unchanged (Wash's `paper` still thins the granulation inside the orb).
        let g: Float = currentIsLight ? 1 : 0
        let cfg = vector_float3(0, 0, 0)
        if let gu = gridNode?.fillShader?.uniforms.first(where: { $0.name == "u_light_ground_on" }), gu.floatValue != g { gu.floatValue = g }
        if let gu = gridNode?.fillShader?.uniforms.first(where: { $0.name == "u_grain_cfg" }), gu.vectorFloat3Value != cfg { gu.vectorFloat3Value = cfg }
        let outlineNow = look == .outline
        if outlineNow != outlineLookOn { outlineLookOn = outlineNow; syncOutlineEmphasis() }
        // Title ink follows the look; recolour only when its inputs change.
        // 1.1-A (4): the key carries every input of the look's twin (and the ground), so the rule re-runs only when one moves.
        var inkKey: String
        switch look {
        case .fresnel: inkKey = "fr\(m.fresnel)"
        case .glass: inkKey = "gl\(m.glassFor(light: currentIsLight))\(currentIsLight)"
        case .aura: inkKey = "au\(m.aura.spread)\(m.aura.warp)\(m.aura.rim)\(auraStyleKey)\(currentIsLight)"
        case .eclipse: inkKey = "ec\(m.eclipse)\(auraStyleKey)\(currentIsLight)"
        case .outline: inkKey = "ol\(m.outline.fillOpacity)\(currentIsLight)"
        case .flat: inkKey = washOn ? "wa\(washStyleKey)\(m.wash.spread)\(m.wash.warp)" : "flat\(m.orbGlowOpacity)\(m.orbGlow.hex)"
        case .riso, .gradient: inkKey = "s2"
        }
        if let s2 { inkKey = "s2\(s2)\(study2StyleKey)\(currentIsLight)\(m.lightGlass.label.hex)\(m.riso)\(m.gradient)" }   // live-49 / 50 (label colour)
        inkKey += "|\(Self.titleGround(m, light: currentIsLight))"
        if inkKey != lastTitleInkKey { lastTitleInkKey = inkKey; restyleLabels() }
    }

    /// live-40 — per frame while the Glass look is on (dark): point the highlight + rim arcs along the phone's tilt
    /// (Dashboard fluted-glass tilt: same integrator, off in Low Power / Reduce Motion → centred). live-43: the refracted
    /// grid is gone (no per-frame grid copy, no a_orb), and the tilt keeps the Map awake only when the DRAWN light would
    /// move visibly: Δ(highlight centre, arc direction) × the largest on-screen orb > 0.5 px. Smaller drift is held back
    /// (not pushed) until it adds up to a visible step; while only the tilt moves, the Map renders at 30 fps.
    private func syncGlassOrbs() {
        // live-50: on the light Map too (Light Glass), with the same shared tilt settings and the same visible-step wake.
        guard let m = mapTuning, m.orbLook == .glass else { return }
        func o(_ n: String) -> SKUniform? { orbSpriteShader.uniforms.first { $0.name == n } }
        var tilt = FlutedGlass.shared.tiltRunning ? GlassMotion.shared.tilt : .zero
        #if DEBUG
        if let t = MapGlassDebug.tilt { tilt = t }
        #endif
        // live-41 — calmer light: "Tilt light" off → static; otherwise the light DRIFTS toward the tilt (one-pole smoothing,
        // time constant tiltSmoothing) instead of tracking it. One light direction for every orb.
        if !m.glass.tiltLight { tilt = .zero }
        let tau = max(0.01, m.glass.tiltSmoothing)
        let a = Float(1 - exp(-max(frameDT, 0) / tau))
        smoothedGlassTilt += (tilt - smoothedGlassTilt) * a
        let k = Float(m.glass.tiltResponse) * 0.16
        let off = smoothedGlassTilt * k
        if currentIsLight && Self.studyLightGlassDebug {
            // DEBUG A/B — the study's Light Glass: the glint + arcs lean with the same offset; syncStudy2 pushes u_s2b.
            let dk = SIMD2<Float>(Float(model.camera.scale), Float(nodeOnScreenDiameter.count))
            if dk != maxOrbDiameterKey { maxOrbDiameterKey = dk; maxOrbOnScreenPt = nodeOnScreenDiameter.values.max() ?? 0 }
            let px = Float(maxOrbOnScreenPt * glyphContentScale)
            // a visible step: Δoffset (radii) × the largest orb's radius in px
            if simd_distance(off, drawnLightGlassOff) * px / 2 > 0.5 { drawnLightGlassOff = off; glassTiltMoved = true }
            return
        }
        var hc = SIMD2<Float>(-0.16 + off.x, 0.19 + off.y)
        let hl = simd_length(hc); if hl > 0.33 { hc *= 0.33 / hl }   // keep it on the bead
        let ad = simd_normalize(SIMD2<Float>(off.x * 4, 1 + off.y * 4))   // up, leaning with the (subtle) light
        // The largest on-screen orb, recomputed only when the zoom or the orb count changes.
        let dk = SIMD2<Float>(Float(model.camera.scale), Float(nodeOnScreenDiameter.count))
        if dk != maxOrbDiameterKey { maxOrbDiameterKey = dk; maxOrbOnScreenPt = nodeOnScreenDiameter.values.max() ?? 0 }
        let px = Float(maxOrbOnScreenPt * glyphContentScale)
        let step = max(simd_distance(hc, drawnGlassHC), 0.5 * simd_distance(ad, drawnGlassAD)) * px   // rim = radius × Δangle
        if step > 0.5 {
            drawnGlassHC = hc; drawnGlassAD = ad
            glassTiltMoved = true
        }
        if let u = o("u_gl_look") {
            var look = u.matrixFloat4x4Value
            let gv = m.glassFor(light: currentIsLight)   // live-50c
            look.columns.2 = vector_float4(Float(gv.highlightSize), Float(gv.highlightIntensity), drawnGlassHC.x, drawnGlassHC.y)
            look.columns.3 = vector_float4(Float(gv.window), Float(gv.windowSize), Float(gv.windowSharpness), Float(gv.lens))   // live-52
            if look != u.matrixFloat4x4Value { u.matrixFloat4x4Value = look }
        }
        if let u = o("u_gl_arc") {
            let g = m.glassFor(light: currentIsLight)   // live-50c
            let (lensA, lensB) = g.lens > 0 ? lensLattice(magnification: g.lensMagnification) : (vector_float4(0, 0, 0, 0), vector_float4(0, 0, 0, 0))
            let arc = simd_float4x4(columns: (
                vector_float4(Float(g.topArc), Float(g.bottomArc), Float(g.arcSpan * .pi / 360), Float(g.arcThickness)),
                vector_float4(Float(g.arcSoftness), drawnGlassAD.x, drawnGlassAD.y, Float(g.dim)),
                lensA, lensB))
            if arc != u.matrixFloat4x4Value { u.matrixFloat4x4Value = arc }
        }
    }
    /// live-52 — the lens dots' lattice from the grid's own uniforms: (magnification, the finer active level's on-screen
    /// spacing pt, the dot radius pt, its opacity) and (dot rgb, the 5× coarser level's opacity) — the grid's levelOpacity
    /// over its three nested levels, the two most visible ones. Changes only with the zoom.
    private func lensLattice(magnification: Double) -> (vector_float4, vector_float4) {
        func gu(_ n: String) -> SKUniform? { gridNode?.fillShader?.uniforms.first { $0.name == n } }
        let cs = max(gu("u_camera_scale")?.floatValue ?? 1, 0.0001)
        let p1 = gu("u_period1")?.floatValue ?? 50, ratio = gu("u_ratio")?.floatValue ?? 5
        let base = gu("u_dot_opacity")?.floatValue ?? 0.5, rPt = gu("u_dot_base_px")?.floatValue ?? 1.5
        let rgb = gu("u_dot_color")?.vectorFloat3Value ?? vector_float3(1, 1, 1)
        func op(_ period: Float) -> Float { max(0, min(1, 1 - abs(log2(period / cs / 60)) * 0.3)) }
        let levels = [p1 / ratio, p1, p1 * ratio]
        let fine = op(levels[0]) >= op(levels[2]) ? 0 : 1   // the finer of the two most visible levels
        return (vector_float4(Float(magnification), levels[fine] / cs, rPt, op(levels[fine]) * base),
                vector_float4(rgb.x, rgb.y, rgb.z, op(levels[fine + 1]) * base))
    }
    private var smoothedGlassTilt = SIMD2<Float>(0, 0)   // live-41 — the drifting light
    private var drawnGlassHC = SIMD2<Float>(-0.16, 0.19)  // live-43 — what the shader was last given
    private var drawnGlassAD = SIMD2<Float>(0, 1)
    private var maxOrbDiameterKey = SIMD2<Float>(-1, -1)
    private var maxOrbOnScreenPt: CGFloat = 0
    private var outlineLookOn = false
    /// live-43 — the Glass light moved VISIBLY with the tilt this frame → keep the map awake at 30 fps (it idles at 8).
    private var glassTiltMoved = false
    private var lastTiltActivityTime: TimeInterval = -.infinity
    private static let tiltMapFPS = 30   // the gyro integrates at 30 Hz; also the Aura drift cap

    // Orb edge feather (a_geom.y) clamps — screen-constant AA, tunable.
    private static let orbEdgeMinAA: Float = 0.0003   // floor: avoid a razor-hard / aliased edge
    private static let orbEdgeMaxAA: Float = 0.06     // ceiling: avoid a fuzzy blob when tiny on screen

    /// Drive the orb SDF edge feather (`a_geom.y`) per frame to a SCREEN-CONSTANT width,
    /// like the MSDF `u_px_range`. It's a UV fraction set ONCE at creation (1px at BASE
    /// size), so it scales with the sprite → zooming in blows the feather into a soft
    /// blur. Re-derive it from the on-screen size each frame:
    ///   aa = clamp(contentScaleFactor / onScreenPx, minAA, maxAA),  onScreenPx = onScreen · csf
    /// → a big zoomed orb gets a tiny UV feather (crisp ~1px edge); a small orb gets a
    /// larger UV feather (still ~1px on screen). `a_geom.x` (stroke width) is PRESERVED —
    /// it's the orb's visual weight, not the softness. Called only in `applyOrbScales`,
    /// which already runs per-frame ONLY when the zoom changed (or the annulus is on).
    private func updateOrbEdgeAA(_ node: SKNode, onScreen: CGFloat) {
        // live-19 (4): the per-node attribute API lives on SKSpriteNode (SKNode's is deprecated since iOS 10).
        guard let sprite = node as? SKSpriteNode,
              let geom = sprite.value(forAttributeNamed: "a_geom")?.vectorFloat2Value else { return }
        let csf = glyphContentScale
        let onScreenPx = max(onScreen * csf, 0.5)
        let aa = min(Self.orbEdgeMaxAA, max(Self.orbEdgeMinAA, Float(csf / onScreenPx)))
        sprite.setValue(SKAttributeValue(vectorFloat2: vector_float2(geom.x, aa)), forAttribute: "a_geom")
    }

    /// TRANSIENT push-apart for the amplified band. Enlarged nodes (restingScale ×
    /// zoomRamp × annulusAmplify) shove each other apart to keep the breathing gap,
    /// as a per-frame OFFSET from restingPos — the base layout is never mutated.
    /// The PBD is recomputed FROM restingPos each frame (a pure function of the
    /// camera, no feedback), then the sprite damped-lerps toward it (anti-jitter).
    /// When a node's amplification fades (leaves the band) its target → restingPos,
    /// so it settles home. Envelope 0 (above onset) → everything lerps home.
    private func applyBandRelaxation() {
        // 2d · 1.2 — the library's views, read once for the loops below
        let nodeRestingPositions = self.nodeRestingPositions, nodeRestingScales = self.nodeRestingScales
        let nodeIntrinsicRadii = self.nodeIntrinsicRadii, orderedIDs = self.orderedIDs
        let cameraScale = model.camera.scale
        // Brief AT — skip the all-orbs band scan when the camera is STATIC and the band already settled
        // last frame (sprites within 0.5pt of target; the sub-pixel residual is abandoned, invisible). This
        // stops the per-frame scan of all 5235 orbs at rest. Camera move or a card morph → resume.
        let camStill = abs(cameraScale - lastBandCameraScale) < 0.0005
            && abs(model.camera.position.x - lastBandCameraPos.x) < 0.01
            && abs(model.camera.position.y - lastBandCameraPos.y) < 0.01
        if camStill && !orbsMovedLastFrame && activeCardID == nil { return }
        lastBandCameraScale = cameraScale; lastBandCameraPos = model.camera.position
        let envelope = AnnulusTuning.envelope(cameraScale)
        let lerp = AnnulusTuning.relaxLerp
        // Damped move of a sprite toward `target`; skips sub-pixel noise. Brief AY — only a PERCEPTIBLE
        // move (> 0.5 pt, ~1.5 device-px) keeps the map awake. The annulus is fully on at normal zoom, so
        // the band micro-jitters forever from the maxBand-boundary flip; that sub-pixel churn is invisible,
        // and counting it as "active" would pin the map at 120 fps at rest (the whole heat bug). The ease
        // still runs (smoothness) down to the 0.05 pt dead-zone; it just stops WAKING once it's settled.
        func ease(_ id: String, _ target: CGPoint) {
            guard let sprite = nodeSprites[id] else { return }
            let dx = target.x - sprite.position.x, dy = target.y - sprite.position.y
            if abs(dx) < 0.05 && abs(dy) < 0.05 { return }
            sprite.position = CGPoint(x: sprite.position.x + dx * lerp, y: sprite.position.y + dy * lerp)
            if abs(dx) > 0.5 || abs(dy) > 0.5 { animatingThisFrame = true }
        }

        guard envelope > 0.001 else {
            // Envelope closed → relax every displaced node back home; drop the haptic key.
            for id in orderedIDs { if let h = nodeRestingPositions[id] { ease(id, h) } }   // 2d · 1.1 — fixed order
            annulusNearestID = nil
            return
        }

        let ramp = zoomRampScale(cameraScale)
        let camPos = model.camera.position
        // Band = nodes meaningfully amplified (by their HOME distance to center),
        // CAPPED to the `maxBand` closest to center (the ones that actually overlap)
        // so the per-frame PBD stays O(maxBand²·passes) at any corpus size. Also track
        // the nearest-to-center node (most amplified) for the haptic tick.
        var band: [(id: String, dist: CGFloat, r: CGFloat, home: CGPoint)] = []
        var nearestID: String? = nil
        var nearestDist: CGFloat = .infinity
        for id in orderedIDs {   // 2d · 1.1 — fixed order: the band, its cap's ties and the pair passes follow it
            guard let home = nodeRestingPositions[id], let intrinsic = nodeIntrinsicRadii[id] else { continue }
            let dist = hypot(home.x - camPos.x, home.y - camPos.y)
            if dist < nearestDist { nearestDist = dist; nearestID = id }
            let amp = annulusAmplify(dist, cameraScale: cameraScale, envelope: envelope)
            if amp > 1.02 {
                band.append((id, dist, intrinsic * (nodeRestingScales[id] ?? 1) * ramp * amp, home))
            }
        }
        let nearestCentrality = nearestID != nil ? annulusFalloff(nearestDist, cameraScale: cameraScale) : 0
        fireAnnulusHaptic(nearestID, envelope: envelope, centrality: nearestCentrality)
        if band.count > AnnulusTuning.maxBand {
            band.sort { $0.dist < $1.dist }
            band.removeLast(band.count - AnnulusTuning.maxBand)
        }
        var ids: [String] = []
        var rad: [String: CGFloat] = [:]
        var pos: [String: CGPoint] = [:]
        for e in band { ids.append(e.id); rad[e.id] = e.r; pos[e.id] = e.home }
        // Pairwise PBD push-apart from resting homes (transient, recomputed each frame).
        // ★ item 2: orbs OVERLAP because the physics bodies are STATIC (isDynamic=false → no collision
        // resolution at all); separation is ONLY this PBD, and its gap was fixed. Dialing it wider
        // pushes amplified orbs apart (the real lever — a body-radius sync would do nothing here).
        // Separation gap: a flat constant added to radA+radB. Brief J re-based it on the orbs
        // (`max(radA,radB) × k`); T dialled k to 0 on device — LESS push read better, because the PBD
        // shoves orbs off the resting positions the territory layout computed. So the ×radius term was
        // removed and the floor baked as `breathingGap` (6.0, Brief L). minDist = radA + radB + gap.
        let gap = AnnulusTuning.breathingGap
        for _ in 0..<max(0, AnnulusTuning.relaxPasses) {
            for i in 0..<ids.count {
                for j in (i + 1)..<ids.count {
                    let a = ids[i], b = ids[j]
                    var pa = pos[a]!, pb = pos[b]!
                    let dx = pb.x - pa.x, dy = pb.y - pa.y
                    let dist = hypot(dx, dy)
                    let minDist = rad[a]! + rad[b]! + gap
                    if dist > 0.001 && dist < minDist {
                        let push = (minDist - dist) * 0.5
                        let nx = dx / dist, ny = dy / dist
                        pa.x -= nx * push; pa.y -= ny * push
                        pb.x += nx * push; pb.y += ny * push
                        pos[a] = pa; pos[b] = pb
                    }
                }
            }
        }
        // Ease band nodes toward the ENVELOPE-scaled relaxed offset (so push-apart
        // blooms in with the magnify); everyone else eases home.
        let bandSet = Set(ids)
        for id in orderedIDs {   // 2d · 1.1 — fixed order
            if bandSet.contains(id), let home = nodeRestingPositions[id] {
                let r = pos[id]!
                ease(id, CGPoint(x: home.x + (r.x - home.x) * envelope,
                                 y: home.y + (r.y - home.y) * envelope))
            } else if let h = nodeRestingPositions[id] { ease(id, h) }
        }
    }

    /// Browse tick: fire a heavy impact — scaled by `hapticIntensity × envelope`
    /// (so it's SILENT when the annulus is off and blooms in with the magnification,
    /// killing the zoomed-out phantom ticks) — when the most-amplified node (nearest
    /// to viewport center) CHANGES. Centrality toggle ON also × the node's centrality
    /// (firmer dead-center). Clamped to [minAudible, 1] when it fires; throttled.
    private func fireAnnulusHaptic(_ nearestID: String?, envelope: CGFloat, centrality: CGFloat) {
        guard AnnulusTuning.hapticOn, let nearestID, nearestID != annulusNearestID else {
            if let nearestID { annulusNearestID = nearestID }
            return
        }
        annulusNearestID = nearestID
        let now = mapClockNow()   // 2d · 1.0 — the frame clock (the proof harness's synthetic time while it runs)
        guard now - lastAnnulusHapticTime > annulusHapticThrottle else { return }
        var intensity = AnnulusTuning.hapticIntensity * envelope
        if AnnulusTuning.hapticCentrality { intensity *= centrality }
        intensity = min(1, max(AnnulusTuning.hapticMinAudible, intensity))
        MapHaptics.graze(intensity: intensity)   // set's graze style × the computed intensity
        #if DEBUG
        MapProofClock.note("graze", nearestID, intensity)   // 2d · 1.0 — the replay logs each haptic
        #endif
        lastAnnulusHapticTime = now
    }

    // MARK: - Private state

    private var cameraNode = SKCameraNode()
    // SKNode (not SKShapeNode) — unfocused orbs are SKSpriteNodes (shared-shader
    // substrate). Holds ONLY makeShape orbs; über nodes live in `uberNodeSprites`.
    private var nodeSprites: [String: SKNode] = [:]
    /// 2d · 1.1 — every orb's id in ONE fixed order (sorted), rebuilt whenever `syncNodes` adds or removes a sprite. The
    /// loops whose result depends on visiting order (the push-apart's Gauss-Seidel passes and its band, the ease, the
    /// sums behind the reading weight and the wells' mass reference, the hover tag's side) walk this instead of
    /// `nodeSprites`, whose Dictionary order changes with the per-launch hash seed (the same frame differed by up to
    /// 8 pt between launches). Sorted ids: a pure function of the set, so independent of the store's order and of the
    /// sync history.
    private var orderedIDs: [String] { model.library.ids }
    /// 2d · 1.2 — the Map's state apart from SpriteKit (MapModel.swift). The per-library dictionaries below are views of
    /// `model.library`, built in `syncNodes`.
    let model = MapModel()
    var uberNodeSprites: [String: SKShapeNode] = [:]  // Accessed by CanvasView for drill-down
    private var positionMap: [String: CanvasPosition] = [:]

    private var tagColors: [String: UIColor] = [:]
    /// Tag-anchored Map — per-node territory tint (nodeID → its territory tag's
    /// color). Empty in every other mode. Takes precedence in `bubbleColor`.
    private var territoryColors: [String: UIColor] = [:]
    /// Tag-anchored Map — per-node TERRITORY INDEX (nodeID → its territory's order in the layout).
    /// Lets `bubbleColor` re-resolve the tint live from a `RegionPalette` FAMILY (commit 2) instead
    /// of the frozen `territoryColors` snapshot. Empty in other modes / when Current family is active.
    private var territorySlots: [String: Int] = [:]

    /// Re-tint the sprites already on screen for a live designate/demote — new
    /// sprites already read this via `bubbleColor`. Passing `[:]` restores each
    /// node's original (substrate/neighborhood) color.
    func applyTerritoryColors(_ colors: [String: UIColor]) {
        wakeFromRest("applyTerritoryColors")   // R1
        territoryColors = colors
        refreshLibraryBaseFill()   // 2d · 1.2
        // Re-tint through the unfocused-orb styler so the light-mode fill dilution
        // + hue wash stay in sync with the new fill. DARK is byte-identical — the
        // styler reproduces the shipped opaque fill + white@0.12 stroke + black wash.
        restyleUnfocusedOrbs()
    }

    /// Designed, distinct territory palette (colorblind-considered qualitative set; hex literals so
    /// it's verifiable per house rule). Assigned to territories by anchor order; the label pill
    /// stroke and member tint share the same entry so colour + name always pair.
    ///
    /// ★ PER APPEARANCE since the 2026-09-15 palette bake — slot i is the same HUE in both, at a
    /// different lightness. `RegionPalette` owns the literals; this is the scene-side accessor.
    static func territoryPaletteHex(isLight: Bool) -> [String] { RegionPalette.currentHex(isLight: isLight) }
    static func territoryPalette(isLight: Bool) -> [UIColor] {
        (isLight ? cachedTerritoryPaletteLight : cachedTerritoryPaletteDark)
    }
    private static let cachedTerritoryPaletteDark: [UIColor] =
        RegionPalette.currentHexDark.map { UIColor(hex: $0) ?? .gray }
    private static let cachedTerritoryPaletteLight: [UIColor] =
        RegionPalette.currentHexLight.map { UIColor(hex: $0) ?? .gray }

    /// A territory name label. Position is NOT stored — it's re-derived each
    /// frame from members' live sprite positions and bridged to the SwiftUI
    /// overlay (`territoryLabelScreenInfo` → `canvasState.territoryLabels`), so
    /// the pill can render as real `.ultraThinMaterial` glass above the SK view.
    /// 2d · 1.2 — the model's type (`MapRegion`, MapModel.swift).
    typealias TerritoryLabel = MapRegion

    /// Store the Map's territory label metadata. The pills themselves are NOT
    /// drawn in-scene (SK can't reproduce `.ultraThinMaterial`); each frame
    /// `syncTerritoryLabelsToCanvasState` projects member centroids to screen
    /// space for the SwiftUI overlay. Passing `[]` clears the overlay.
    func setTerritoryLabels(_ labels: [TerritoryLabel]) {
        wakeFromRest("setTerritoryLabels")   // R1
        model.setLabels(labels)   // 2d · 1.2
        // C4: a rebuild / mode switch must not resurrect stale fade or incumbency.
        regionLabelDeclutterAlpha.removeAll()
        regionLabelPlacedLastFrame.removeAll()
    }

    /// Condensed system label font (SF Compact / condensed width) for the tiny
    /// RESTING node labels only — a serif reads muddy at 8–14pt on a wobbling
    /// blob, whereas condensed sans stays crisp and packs more glyphs per line.
    /// Serif (Source Serif 4) stays everywhere identity-bearing: focal bubble,
    /// card face, territory pills, über titles.
    static func condensedLabelFont(size: CGFloat) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: .semibold, width: .condensed)
    }

    /// Resting-label font — baked to non-condensed SF semibold (`.sans`), T's
    /// device-verified pick from the Map tuner (reverses the old SF Condensed
    /// default). The tuner's condensed / serif options are gone with it.
    static func mapLabelFont(size: CGFloat) -> UIFont {
        // Type arc #2 — the title typeface is auditionable (DEBUG picker; Release
        // baked). Same call site for fit + render, so metrics stay consistent. The
        // bundled/system faces fall back to the SourceSerif4 voice-unifier if a load
        // fails (which would show up as a face reading identical to `.sourceSerif`).
        // NB the orb-title FONT is selected at the MSDF-atlas level (see makeTitleSprite), since
        // titles render from a baked atlas — this UIFont only supplies pointSize for the tier fit.
        switch TypeTuning.fontChoice {
        case .sfSemibold:
            return UIFont.systemFont(ofSize: size, weight: .semibold)
        case .sourceSerif:
            return serifFont(size: size, weight: .bold)               // SourceSerif4-Bold
        case .lora:
            return UIFont(name: "Lora-Bold", size: size) ?? serifFont(size: size, weight: .bold)
        case .charter:
            return UIFont(name: "Charter-Bold", size: size) ?? serifFont(size: size, weight: .bold)
        }
    }

    /// Source Serif 4 — the app's editorial serif (note editor default, SB121).
    /// The Map's focal + identity text speak it so the type voice is one. Falls
    /// back to the system serif, then Georgia, if the bundled face fails to load.
    static func serifFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let isBold = weight.rawValue >= UIFont.Weight.semibold.rawValue
        if let f = UIFont(name: isBold ? "SourceSerif4-Bold" : "SourceSerif4-Regular", size: size) {
            return f
        }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let d = base.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: d, size: size)
        }
        return UIFont(name: isBold ? "Georgia-Bold" : "Georgia", size: size) ?? base
    }

    /// Type arc #2 — insert U+00AD soft hyphens at the current locale's hyphenation
    /// points, PER WORD. UILabel breaks at these under `.byWordWrapping` and renders a
    /// VISIBLE hyphen, reliably and EVEN when the text is later uppercased — iOS's
    /// automatic `hyphenationFactor` is skipped for all-caps runs and is finicky under
    /// `.byCharWrapping`; explicit soft hyphens are always honored. Each whitespace
    /// token is hyphenated independently: `CFStringGetHyphenationLocationBeforeIndex`
    /// walks backward and STOPS at the first space, so a whole-title call only breaks
    /// the last word — split first. Computed on the given (original-case) string so
    /// the dictionary recognizes the words; the caller uppercases afterward (U+00AD is
    /// case-neutral). Returns the input unchanged if hyphenation is unavailable (e.g.
    /// the Simulator, which lacks the dictionary) or no word has break points.
    static func softHyphenated(_ s: String) -> String {
        guard let locale = CFLocaleCopyCurrent() as CFLocale?,
              CFStringIsHyphenationAvailableForLocale(locale) else { return s }
        // Sweep 1 · 1.4 (sheet C) — kept per title: the Map builds a new scene each time it is shown, and every title that
        // didn't fit by word-wrap went through the dictionary again (a quarter of the Mac's Map / List → Map switch).
        // `-MacPerfAB nohyphencache` (bench) = as before.
        let key = ((CFLocaleGetIdentifier(locale)?.rawValue as String?) ?? "") + "\u{1}" + s
        if !perfAB("nohyphencache"), let hit = hyphenCache.get(key) { return hit }
        let out = s.split(separator: " ", omittingEmptySubsequences: true)
            .map { softHyphenatedWord(String($0), locale) }
            .joined(separator: " ")
        hyphenCache.set(key, out)
        return out
    }

    /// The soft-hyphenated titles, by locale + title (a pure function of both). Bounded: emptied past 4,096 titles.
    private static let hyphenCache = HyphenCache()
    private final class HyphenCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        func get(_ k: String) -> String? { lock.lock(); defer { lock.unlock() }; return map[k] }
        func set(_ k: String, _ v: String) {
            lock.lock(); defer { lock.unlock() }
            if map.count >= 4096 { map.removeAll(keepingCapacity: true) }
            map[k] = v
        }
    }

    /// Soft-hyphenate ONE word (no spaces). Indices are UTF-16; node titles are
    /// effectively ASCII so the Character-array insert lines up (a rare mismatch is
    /// cosmetic, never a crash).
    private static func softHyphenatedWord(_ w: String, _ locale: CFLocale) -> String {
        guard w.count > 4 else { return w }
        let cf = w as CFString
        let len = CFStringGetLength(cf)
        var locs: [Int] = []
        var probe = len
        while probe > 1 {
            let loc = CFStringGetHyphenationLocationBeforeIndex(cf, probe, CFRange(location: 0, length: len), 0, locale, nil)
            guard loc != kCFNotFound, loc > 0, loc < len else { break }
            locs.append(loc)
            probe = loc
        }
        guard !locs.isEmpty else { return w }
        var chars = Array(w)
        for loc in locs.sorted(by: >) where loc <= chars.count {
            chars.insert("\u{00AD}", at: loc)
        }
        return String(chars)
    }

    private var territoryLabelData: [TerritoryLabel] { model.library.labels }   // 2d · 1.2 — a view of the model
    /// True after we last wrote an empty territory-label set, so we clear the
    /// overlay once instead of every idle frame.
    private var lastTerritoryLabelsEmpty = true

    // ── REGION-LABEL DECLUTTER / EDGE FADE (SHIPPING — runs in Release) ──────────────────────────
    // Moved out of the SwiftUI layer so ONE place decides visibility, on LIVE positions (the layer
    // had a frame-stale copy), and so the decision has per-frame state to EASE against — fixing the
    // two pop causes: the hard screen-edge cull and the greedy overlap drop with no fade.
    //
    /// Per-key eased declutter/edge alpha [0,1], toward (placed ? edgeAlpha : 0). A new key starts at
    /// 0 so it fades IN rather than popping. Pruned to live keys each frame; cleared in
    /// `setTerritoryLabels` so a map rebuild / mode switch can't resurrect stale alphas.
    private var regionLabelDeclutterAlpha: [String: CGFloat] = [:]
    /// Keys that WON a slot last frame — incumbents. They get first refusal this frame with the
    /// smaller `haloKeep`, so a pair straddling the overlap threshold stops oscillating.
    private var regionLabelPlacedLastFrame: Set<String> = []

    // ── REGION-LABEL declutter — **T device-final 2026-09-14**, see
    // Ops/reference/tuner-state-accepted.md (`region-labels: fadeDur / edgeMargin / hysteresisGap`).
    // These replace the provisional 0.45 / 120 / 6 the arc shipped while the dials were live.

    /// Fade duration (s) for the region-label declutter ease.
    private var regionLabelFadeDuration: TimeInterval { 0.720 }
    /// Edge-fade margin M (points past the real bounds over which a leaving label fades out).
    private var regionLabelEdgeMargin: CGFloat { 200.000 }
    /// Hysteresis gap (points) = the EXTRA inset a newcomer must clear beyond an incumbent:
    /// `haloKeep` is fixed at the shared metric halo and `haloPlace = haloKeep + gap`.
    /// (Originally the gap shrank `haloKeep` toward 0 with `haloPlace` fixed at 6, so the 0–40 dial
    /// SATURATED at 6 — every value above it behaved identically and recorded nothing. Widening
    /// outward instead keeps gap=0 exactly equal to no-hysteresis and makes the full range live.)
    private var regionLabelHysteresisGap: CGFloat { 26.462 }

    /// Distance from `box` to `rect`: 0 while they intersect, growing as `box` moves outside.
    private func rectGap(from box: CGRect, to rect: CGRect) -> CGFloat {
        let dx = max(0, max(rect.minX - box.maxX, box.minX - rect.maxX))
        let dy = max(0, max(rect.minY - box.maxY, box.minY - rect.maxY))
        return hypot(dx, dy)
    }

    private var neighborhoodCache: NeighborhoodCache? = nil
    private var nodeRadii: MapLibrary.OptionalScalars { model.library.targetRadii }   // 2d · 1.2 — a view of the model

    /// Cached corpus snapshot. Source for strand neighbor lookup and other
    /// per-node consumers that need the live `Node` value (not just sprite).
    private var currentNodes: [Node] = []

    // Background grid (AT18.1.9: procedural adaptive shader).
    // Single SKShapeNode parented to cameraNode; shader reconstructs world
    // coordinates from camera position + scale uniforms each frame.
    private var gridNode: SKShapeNode?

    // Zoom state
    private var originalCameraPosition: CGPoint = .zero
    private var originalCameraScale: CGFloat = 1.0
    private var zoomedNodeID: String? = nil
    private var savedPhysicsBody: SKPhysicsBody? = nil
    private var savedZPosition: CGFloat = 0

    // MARK: - Shared shader resources (lazy; created once, reused across all nodes)

    /// 128×128 all-white texture — required so v_tex_coord carries valid 0→1 UV data
    /// on SKShapeNode.fillShader (without fillTexture, v_tex_coord is always (0,0)).
    private lazy var whiteUVTexture: SKTexture = {
        let size = CGSize(width: 128, height: 128)
        UIGraphicsBeginImageContext(size)
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let img = UIGraphicsGetImageFromCurrentImageContext()!
        UIGraphicsEndImageContext()
        return SKTexture(image: img)
    }()

    // (nodeWashTexture / nodeWashLightTexture deleted — the diagonal wash is now a
    //  shader term in orbSpriteShader (a_wash + u_wash_is_light), so it shares the
    //  rounded-box SDF and morphs with the fill instead of being a circular child.)

    /// Gradient shader matching blob.jsx lines 45-50, with inner glow layer
    private lazy var nodeFillShader: SKShader = {
        let src = """
        void main() {
            // Token colors from tokens.jsx
            vec3 purple    = vec3(0.478, 0.322, 1.000);  // #7A52FF
            vec3 coral     = vec3(0.890, 0.420, 0.306);  // #E36B4E
            vec3 ember     = vec3(0.769, 0.235, 0.165);  // #C43C2A
            vec3 magenta   = vec3(0.722, 0.341, 0.831);  // #B857D4
            vec3 highlight = vec3(1.000, 0.843, 0.761);  // #FFD7C2
            vec3 indigo    = vec3(0.231, 0.165, 0.722);  // #3B2AB8

            // UV: (0,0)=bottom-left in SpriteKit, but CSS uses top-left
            // So flip Y: css_y = 1.0 - gl_y
            vec2 uv = v_tex_coord;
            vec2 cssUV = vec2(uv.x, 1.0 - uv.y);

            // Base: linear-gradient(135deg, indigo, ember)
            // 135deg = bottom-left to top-right diagonal
            float diag = (cssUV.x + cssUV.y) * 0.5;
            vec3 base = mix(indigo, ember, diag);

            // Layer 1: radial-gradient(ellipse 70% 60% at 22% 30%, purple 0%, transparent 55%)
            vec2 p1 = (cssUV - vec2(0.22, 0.30)) / vec2(0.70, 0.60);
            float d1 = length(p1);
            float a1 = smoothstep(0.55, 0.0, d1);

            // Layer 2: radial-gradient(ellipse 55% 55% at 78% 28%, coral 0%, transparent 60%)
            vec2 p2 = (cssUV - vec2(0.78, 0.28)) / vec2(0.55, 0.55);
            float d2 = length(p2);
            float a2 = smoothstep(0.60, 0.0, d2);

            // Layer 3: radial-gradient(ellipse 65% 65% at 72% 78%, ember 0%, transparent 65%)
            vec2 p3 = (cssUV - vec2(0.72, 0.78)) / vec2(0.65, 0.65);
            float d3 = length(p3);
            float a3 = smoothstep(0.65, 0.0, d3);

            // Layer 4: radial-gradient(ellipse 50% 60% at 28% 80%, magenta 0%, transparent 65%)
            vec2 p4 = (cssUV - vec2(0.28, 0.80)) / vec2(0.50, 0.60);
            float d4 = length(p4);
            float a4 = smoothstep(0.65, 0.0, d4);

            // Layer 5: radial-gradient(circle at 55% 45%, highlight 0%, transparent 18%)
            vec2 p5 = cssUV - vec2(0.55, 0.45);
            float d5 = length(p5);
            float a5 = smoothstep(0.18, 0.0, d5);

            // Composite layers (CSS default: over blending, back-to-front)
            vec3 color = base;
            color = mix(color, purple,    a1);
            color = mix(color, coral,     a2);
            color = mix(color, ember,     a3);
            color = mix(color, magenta,   a4);
            color = mix(color, highlight, a5 * 0.2);

            // Inner glow: SDF distance-from-boundary falloff
            // Circle in UV space: centered at (0.5, 0.5), radius 0.5
            vec2 center = vec2(0.5, 0.5);
            float circleRadius = 0.5;
            float distFromCenter = length(cssUV - center);
            // Distance inward from boundary (positive inside circle, near boundary)
            float distFromBoundary = circleRadius - distFromCenter;

            // Normalize by glow reach (in UV space: reach_px / node_diameter_px)
            // Default reach: 12px, typical node diameter ~60-120px → ~0.1-0.2 in UV
            float reachNormalized = u_glow_reach / 60.0;  // assuming 60px base diameter
            float normalizedDist = distFromBoundary / reachNormalized;

            // Exponential falloff: glow = exp(-dist * falloff) when dist > 0
            float glowFalloff = u_glow_falloff;
            float glowStrength = 0.0;
            if (normalizedDist > 0.0 && normalizedDist < 1.0) {
                glowStrength = exp(-normalizedDist * glowFalloff) * u_glow_intensity;
            }

            // Glow color: near-white with warm bias, tinted by u_glow_tint
            vec3 glowBaseColor = vec3(1.0, 0.98, 0.94);  // warm white
            vec3 glowColor = mix(glowBaseColor, u_glow_tint, 0.3);

            // Layer glow on top using additive blending
            color = color + glowColor * glowStrength;

            // Chromatic aberration: boundary-based RGB channel shift
            vec2 aberrationDir = normalize(cssUV - center);
            float aberrationMag = smoothstep(0.1, 0.0, distFromBoundary) * u_aberration_scale;
            color.rg += aberrationDir * aberrationMag; color.b -= length(aberrationDir) * aberrationMag * 0.5;

            gl_FragColor = vec4(color, 1.0);
        }
        """
        let shader = SKShader(source: src)

        // Set default glow and chromatic aberration parameters
        shader.uniforms = [
            SKUniform(name: "u_glow_reach", float: 12.0),
            SKUniform(name: "u_glow_intensity", float: 0.5),
            SKUniform(name: "u_glow_falloff", float: 3.0),
            SKUniform(name: "u_glow_tint", vectorFloat3: vector_float3(1.0, 0.95, 0.9)),
            SKUniform(name: "u_aberration_scale", float: 0.008),
            SKUniform(name: "u_aberration_velocity_mult", float: 2.0),
            SKUniform(name: "u_aberration_decay", float: 1.0),
            SKUniform(name: "u_aberration_max", float: 0.02)
        ]

        return shader
    }()

    /// Create Über-node gradient shader with 3 drifting color blobs (per-instance).
    private func makeUberNodeShader(colors: [UIColor]) -> SKShader {
        let src = """
        void main() {
            vec2 uv = v_tex_coord;
            vec2 cssUV = vec2(uv.x, 1.0 - uv.y);
            vec2 center = vec2(0.5, 0.5);

            // Dark base color
            vec3 base = vec3(0.03, 0.03, 0.04);

            // 3 drifting Gaussian-falloff color blobs
            // Blob 1: top-left drift
            vec2 offset1 = vec2(
                0.3 + sin(u_time * 0.3 + u_phase_1) * 0.2,
                0.3 + cos(u_time * 0.25 + u_phase_1 * 0.9) * 0.2
            );
            float d1 = length(cssUV - offset1);
            float strength1 = exp(-d1 * d1 / 0.15);

            // Blob 2: center drift
            vec2 offset2 = vec2(
                0.5 + sin(u_time * 0.35 + u_phase_2) * 0.15,
                0.5 + cos(u_time * 0.3 + u_phase_2 * 1.1) * 0.15
            );
            float d2 = length(cssUV - offset2);
            float strength2 = exp(-d2 * d2 / 0.18);

            // Blob 3: bottom-right drift
            vec2 offset3 = vec2(
                0.7 + sin(u_time * 0.4 + u_phase_3) * 0.2,
                0.7 + cos(u_time * 0.35 + u_phase_3 * 0.7) * 0.2
            );
            float d3 = length(cssUV - offset3);
            float strength3 = exp(-d3 * d3 / 0.16);

            // Sum blobs
            vec3 color = base;
            color += u_color_1 * strength1;
            color += u_color_2 * strength2;
            color += u_color_3 * strength3;

            gl_FragColor = vec4(color, 1.0);
        }
        """

        let shader = SKShader(source: src)

        // Convert UIColors to vec3
        func colorToVec3(_ color: UIColor) -> vector_float3 {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return vector_float3(Float(r), Float(g), Float(b))
        }

        let color1 = colors.count > 0 ? colorToVec3(colors[0]) : vector_float3(0.5, 0.5, 0.5)
        let color2 = colors.count > 1 ? colorToVec3(colors[1]) : vector_float3(0.5, 0.5, 0.5)
        let color3 = colors.count > 2 ? colorToVec3(colors[2]) : vector_float3(0.5, 0.5, 0.5)

        shader.uniforms = [
            SKUniform(name: "u_time", float: 0.0),
            SKUniform(name: "u_color_1", vectorFloat3: color1),
            SKUniform(name: "u_color_2", vectorFloat3: color2),
            SKUniform(name: "u_color_3", vectorFloat3: color3),
            SKUniform(name: "u_phase_1", float: Float.random(in: 0...100)),
            SKUniform(name: "u_phase_2", float: Float.random(in: 0...100)),
            SKUniform(name: "u_phase_3", float: Float.random(in: 0...100))
        ]

        return shader
    }

    // Touch tracking
    private var activeTouches: [UITouch: CGPoint] = [:]    // screen-space positions
    private var tapStartInfo: (screenPoint: CGPoint, time: TimeInterval)?
    private var lastPinchDistance: CGFloat?
    private var lastTapTime: TimeInterval = 0
    private var lastTapLocation: CGPoint = .zero

    // Honeycomb gesture state machine. Browse ≠ commit: no grace sub-machine —
    // a drag is browse (honeycomb), a clean lift is a tap (commit → card).
    private enum GestureState {
        case idle
        case tapCandidate(initialPosition: CGPoint, startTime: TimeInterval)
        case honeycomb(initialPosition: CGPoint, lastPanPosition: CGPoint)
    }

    private var gestureState: GestureState = .idle
    private let dragThreshold: CGFloat = 10.0
    private let panMultiplier: CGFloat = 1.5

    // SB83c: Momentum scrolling on pan release.
    // Samples are screen-space touch positions; velocity is screen px/frame.
    // Coast applies the same `* panMultiplier * model.camera.scale` math as touchesMoved (SB83a).
    private var panSamples: [(time: TimeInterval, position: CGPoint)] = []
    private let panSampleWindow: TimeInterval = 0.1
    /// 2d · 1.3 — the model's (`model.camera.coast`).
    private var coastVelocity: CGPoint {
        get { model.camera.coastVelocity }
        set { model.camera.coastVelocity = newValue }
    }
    private let coastFriction: CGFloat = 0.95
    private let coastStopThreshold: CGFloat = 0.5
    private let coastLaunchThreshold: CGFloat = 2.0
    // SB83d: True for any tapCandidate → honeycomb transition (idle navigation OR grace-exit pan).
    private var momentumEligible: Bool = false

    // MARK: - Tap-driven card presentation (browse ≠ commit)
    /// The card currently being PRESENTED. Tracks `canvasState.cardedNodeID` and
    /// lingers through the dismiss/hop morph so the overlay follows the orb.
    private var activeCardID: String? = nil
    /// Card morph clock (0 = no card, 1 = full card), eased toward the target each
    /// frame in `updateCardPresentation`. Drives `focalScaleProgress`/`focalMorph`.
    private var cardProgress: CGFloat = 0
    /// Per-frame lerp for the card morph (tap → grow / dismiss) — BAKED 0.10
    /// (T's device-final graceful inflate).
    private let cardMorphLerp: CGFloat = 0.10
    #if targetEnvironment(macCatalyst)
    private var cardLastStepTime: CFTimeInterval = 0   // L2 — the morph's wall-clock step on the Mac
    #if targetEnvironment(macCatalyst)
    /// Sweep 1 · N14 — what the open card was last centred for (the covered strip, the Map's size), and a short glide
    /// to the new centre when a panel switches / opens / closes / resizes or the window resizes.
    private var cardRecentreKey: SIMD3<Double>?
    private var cardRecentre: (from: CGPoint, to: CGPoint, t0: CFTimeInterval)?
    #endif
    #endif
    /// Orb→card cross-fade band: the tapped orb holds full alpha until `Start`,
    /// then fades to 0 by `End` as the SwiftUI card face fades IN — so the orb
    /// INFLATES into the card (no instant pop).
    private let cardFadeStart: CGFloat = 0.15
    private let cardFadeEnd: CGFloat = 0.70
    /// On a node CHANGE, cardProgress dips to this so the morph visibly re-lerps
    /// from the new orb — neighbor-hop / re-tap inflates like a first tap (no pop).
    private let cardHopDip: CGFloat = 0.15
    /// Camera recenter-on-commit (pan only): glide `model.camera.position` from the
    /// snapshot at commit to the tapped node's home on the SAME cardProgress clock.
    private var cardCamStart: CGPoint? = nil
    private var cardCamTarget: CGPoint? = nil

    // Annulus browse tick — fires via MapHaptics (the set's graze style); throttled
    // so fast pans don't machine-gun it.
    private var annulusNearestID: String? = nil
    private var titleWantLastT: CFTimeInterval = 0          // fix-up F1b — the camera's motion for the tile look-ahead
    private var titleWantLastCam: CGPoint = .zero
    private var lastAnnulusHapticTime: TimeInterval = 0
    private let annulusHapticThrottle: TimeInterval = 0.05

    /// Last appearance applied to the unfocused orbs, so `update` re-themes them
    /// only when the trait actually flips (light ↔ dark), not every frame. nil
    /// until the first tick (which forces an initial apply once the SKView trait
    /// is available; a no-op if no sprites exist yet — `makeShape` themes those).
    private var lastAppearanceIsLight: Bool? = nil
    /// The most recent graze focal node, kept around through
    /// disengaging so syncFocalToCanvasState can continue bridging its
    /// shrinking position and diameter to the SwiftUI gradient overlay while
    /// the overlay's opacity fades to 0. Cleared at disengaging → idle.
    /// Node currently rendering with the gradient shader (focal render state).
    /// Mutated only via `setFocalShader(to:)`.
    private var focalShaderID: String? = nil

    /// Strand ring-target positions in the undistorted (substrate-resting)
    /// frame, keyed by neighbor nodeID. Populated on engaged-state entry +
    /// focal switch; cleared on honeycomb teardown. Bypasses
    /// the engaged-branch radial-compression target for any node in the dict.
    private var strandTargets: [String: CGPoint] = [:]

    /// Focal whose strand targets are currently in `strandTargets`. Used to
    /// detect focal-switch within engaged state and recompute the ring. nil
    /// when no ring is active (idle / disengaging).
    private var lastStrandFocalID: String? = nil

    /// IDs of sprites currently faded to `StrandService.dimAlpha` via SKAction.
    /// Used so `clearStrandDimming` knows exactly which sprites to fade back —
    /// avoids touching the focal or strand neighbors (which were never dimmed).
    /// SKAction-based on purpose: per-frame alpha writes here race with
    /// `setFocalShader`'s instant `alpha = 0` on the focal and let the focal's
    /// solid fill leak through behind the SwiftUI gradient overlay.
    private var dimmedSpriteIDs: Set<String> = []

    /// SKAction key for strand dim/restore fades. Re-running the action with
    /// the same key cancels any in-flight fade on that sprite — critical for
    /// mid-engagement focal switches where the dim set changes.
    private static let strandDimActionKey = "strandDim"
    private static let strandDimDuration: TimeInterval = 0.2

    /// Saved zPositions for strand neighbors before they were lifted above the
    /// dimmed corpus. Restored on disengage. Strands sit between corpus
    /// (zPosition = 1) and focal (zPosition = focalZPosition = 1000) so the
    /// ring is never occluded by a dimmed sibling.
    private var savedStrandZPositions: [String: CGFloat] = [:]
    private static let strandZPosition: CGFloat = 500

    /// Canonical resting fingerprint — target positions from the algorithmic layout.
    /// Captured at sprite creation, on layout recompute, and persists across engagement cycles.
    /// Never captured per-drag, never cleared on disengage.
    private var nodeRestingPositions: MapLibrary.Points { model.library.homes }   // 2d · 1.2 — a view of the model

    /// Canonical resting fingerprint — target xScale (layout radius / intrinsic radius).
    private var nodeRestingScales: MapLibrary.OptionalScalars { model.library.restingScales }   // 2d · 1.2

    /// Intrinsic (unscaled) sprite radius, captured once at creation. Pure value, never frame-derived.
    private var nodeIntrinsicRadii: MapLibrary.Scalars { model.library.radii }   // 2d · 1.2 — a view of the model

    /// Focal diameter as a fraction of screen width — LIVE, but for the tap→card morph
    /// (`focalNodeFinalDiameter` / the card-commit glide), not the retired browse lens.
    private let focalScreenFraction: CGFloat = 0.60

    /// The card's (and the inflating orb's) final on-screen width. iPhone: 60 % of the Map's width. E fix-up G4 (Mac):
    /// 60 % of what the reader can SEE — the Map's width minus a floating Librarian — at most 420 pt, and short
    /// enough that its 5:7 height fits the Map with a margin (the Map spans the whole content column under a floating
    /// panel, so 60 % of it made the card enormous and partly hidden).
    private func focalScreenDiameter(_ view: SKView) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        let room = view.bounds.width - macCardOcclusion
        let byHeight = max(160, (view.bounds.height - 48) / 1.4)
        return max(160, min(Self.macCardMaxWidth, room * focalScreenFraction, byHeight))
        #else
        return view.bounds.width * focalScreenFraction
        #endif
    }
    #if targetEnvironment(macCatalyst)
    static let macCardMaxWidth: CGFloat = 420
    /// The Map's trailing strip a floating Librarian covers (its width and the 10 pt inset either side), view points.
    private var macCardOcclusion: CGFloat {
        let l = MacLayout.shared
        return l.rightPanelOpen && l.librarianFloats ? l.floatingLibrarianWidth + 20 : 0
    }
    #endif

    // (The GRAZE-ERA constants that lived here — baselineScreenFraction, positionCompressionFalloff,
    // neighborBreathingGap, engagementLerp, steadyStateLerp, relaxationBand/Passes/BreathingGap,
    // position/scaleMatchTolerance, and characteristicSpacing with its O(n²) median pass — were
    // DELETED 2026-09-15. Each had a declaration and NO reader: they belonged to the focal-lens
    // model that the viewport-centred ANNULUS replaced (`applyOrbScales` / `annulusAmplify` /
    // `applyBandRelaxation` over `AnnulusTuning`). Unused `private let`s draw no compiler warning,
    // which is why a dozen of them sat here looking like tuning.)

    // Shader animation state
    private var shaderStartTime: TimeInterval = 0
    private var lastUpdateTime: TimeInterval = 0
    /// Brief AW — frame delta (s), captured at the top of `update` before the per-frame passes run, so
    /// `buildWarpField`'s pool temporal ease is frame-rate independent. Clamped to avoid a huge first step.
    private var frameDT: TimeInterval = 1.0 / 120.0

    // ── Brief AY — idle-when-static + heat instruments.
    /// Set by any per-frame animation (band ease, halo fade) so the idle detector keeps the map awake
    /// until it settles. Cleared each frame after the check.
    private var animatingThisFrame = false
    private var lastCamPosForIdle: CGPoint = .zero
    private var lastCamScaleForIdle: CGFloat = -1      // impossible scale → frame 1 always reads "moved"
    private var lastCardProgressForIdle: CGFloat = -1
    /// Sweep 2b · 2.1 — the inputs held down right now. Each source sets and clears ONLY its own flag: a trackpad pinch
    /// (or the magnify stream a two-finger scroll can bring along) ending mid-scroll no longer clears the scroll's.
    private var heldInputs: MapInputSources = []
    private var isTouchingMap: Bool { !heldInputs.isEmpty }
    /// Sweep 2b · 2.1 — the one input clock: ANY pointer event (scroll / pinch `.changed`, touch moves, a hover change)
    /// since the last frame. The next frame counts it as activity, so a held-then-moved finger never meets a paused Map.
    private var inputSinceLastFrame = false
    /// Sweep 2b · 2.1 (Mac) — pointer / drag camera movement queued for the next `update`.
    var pendingCamera: PendingCamera {   // 2d · 1.3 — the model's (`model.camera.pending`)
        get { model.camera.pending }
        set { model.camera.pending = newValue }
    }
    /// Sweep 2b · 2.1 (Mac) — a gesture ended: spring back inside the bounds once its queued movement is applied.
    var springDueAfterPending: Bool {   // 2d · 1.3 — the model's
        get { model.camera.springDueAfterPending }
        set { model.camera.springDueAfterPending = newValue }
    }
    /// Mac batch C2 — trackpad pinch / scroll / wheel / hover input (Mac, and iPad with a trackpad or mouse).
    private var pointerInput: MapPointerInput?
    /// The orb under the pointer (hover), with its ring + title tag shown.
    private var hoveredOrbID: String?
    /// Mac fix-up X2 — the hover ring + tag, children of the camera (screen space).
    private var hoverRing: SKShapeNode?
    /// Mac D0.4 — the hover tag's title, tint and size (the tag itself is SwiftUI: `CanvasState.hoverTag`).
    private var hoverTitle: String?
    private var hoverTint: UIColor = .gray
    private var hoverTagSize: CGSize = .zero
    private var hoverRingRadius: CGFloat = 0
    #if DEBUG
    /// C2 self-test: the Map on screen.
    static weak var debugCurrent: CorpusPhysicsScene?
    #endif
    private var lastActivityTime: TimeInterval = 0
    private var recentRenderTimes: [TimeInterval] = []   // for renderFPS (actual SKView renders / s)
    private var desiredMapFPS: Int = 120
    private var cpuSamples: [(t: TimeInterval, pct: Double)] = []
    private var lastCPUSampleTime: TimeInterval = 0
    private static let idleMapFPS = 8            // render rate at rest — visually identical, instant wake
    private static let activeMapFPS = 120
    private static let idleDelay: TimeInterval = 0.4   // stay awake this long after the last activity

    /// Immediately restore the full frame rate (called from `touchesBegan` so a pan/tap never waits for
    /// the next idle-rate frame). Also bumps `lastActivityTime` so the debounce starts fresh.
    // MARK: Sweep 2b · 2.1 — Mac frame pacing by display ticks

    /// Mac: the SKView runs at the display rate (set once, never written again) and the Map's rate is chosen per tick:
    /// draw every `pacerEvery`-th tick (1 = 120, 2 = a clean 60, 4 = 30, 15 = 8) — counted, never timed, so a 60 is every
    /// other vsync (16.7 / 16.7 ms), not SKView's time threshold (measured: 16.7 / 25 ms alternation at an asked 60).
    private var pacer = MapTickPacer(launchHz: displayFPS)
    private static let displayFPS = max(60, UIScreen.main.maximumFramesPerSecond)

    /// The asked rate: Mac → the tick pacer; iPhone → the SKView's own rate, as before.
    private func setMapRate(_ fps: Int) {
        #if targetEnvironment(macCatalyst)
        if pacer.ask(fps) { Perf.probe(.askSet, Double(fps)) }
        if let v = view, v.preferredFramesPerSecond != Self.displayFPS { v.preferredFramesPerSecond = Self.displayFPS }
        #else
        if let v = view, v.preferredFramesPerSecond != fps { Perf.probe(.askSet, Double(fps)); v.preferredFramesPerSecond = fps }
        #endif
    }

    /// The rate this frame was asked to run at (Mac: the display rate ÷ the pacer step).
    var askedMapFPS: Int {
        #if targetEnvironment(macCatalyst)
        return pacer.askedFPS
        #else
        return view?.preferredFramesPerSecond ?? 60
        #endif
    }

    /// SpriteView's `shouldRender`: asked before every display tick. Mac → the tick pacer; iPhone → every tick.
    func shouldRenderTick(at time: TimeInterval) -> Bool {
        #if targetEnvironment(macCatalyst)
        let ok = pacer.tick(at: time)
        Perf.probe(ok ? .tickOffered : .tickSkipped, ok ? 1 : 0)
        #if DEBUG || DEVSWITCHES
        if ok { measureOverlayGaps() }   // only while the recorder is on (⌃⌥⌘P builds record probe rows 34 / 35)
        #endif
        return ok
        #else
        Perf.probe(.tickOffered, 1)
        return true
        #endif
    }

    #if DEBUG || DEVSWITCHES
    /// Sweep 2b · 2.1 (amend d §4: also in T's DEVSWITCHES builds, recorder on only) — before this tick draws, how far the region pills (as last published) and the hover
    /// ring sit from their orbs with the camera as it is NOW (screen pt). A frame drawn without an `update` shows this gap.
    private func measureOverlayGaps() {
        guard PerfRecorder.on, let view else { return }
        if let published = canvasState?.territoryLabels, !published.isEmpty {
            var worst: CGFloat = 0
            for info in published {
                guard let label = territoryLabelData.first(where: { $0.key == info.key }) else { continue }
                var sum = CGPoint.zero, n: CGFloat = 0
                for id in label.memberIDs { if let sp = nodeSprites[id] { sum.x += sp.position.x; sum.y += sp.position.y; n += 1 } }
                guard n > 0 else { continue }
                let p = model.camera.worldToView(CGPoint(x: sum.x / n, y: sum.y / n))   // 2d · 1.3
                worst = max(worst, hypot(p.x - info.screenPosition.x, p.y - info.screenPosition.y))
            }
            Perf.probe(.labelGap, Double(worst))
        }
        if let id = hoveredOrbID, let ring = hoverRing, let sprite = nodeSprites[id], let parent = sprite.parent {
            let c = model.camera.worldToCamera(convert(sprite.position, from: parent))   // 2d · 1.3
            Perf.probe(.ringGap, Double(hypot(c.x - ring.position.x, c.y - ring.position.y)))
        }
    }
    #endif

    private func wakeMap(_ source: MapInputSources = .touch) {
        wakeFromRest(source == .scroll ? "scroll" : source == .pinch ? "pinch" : "touch")
        model.camera.removeTween(Self.keyboardZoomKey)   // G3 — a touch takes over from a keyboard glide
        heldInputs.insert(source)
        adaptiveTouchStart = true
        desiredMapFPS = activeFPSNow
        setMapRate(desiredMapFPS)
    }

    /// live-48 — the panning / zooming frame rate: 60 on EVERY look while Low Power is on or thermal ≥ .serious. 1.1-C (C8):
    /// otherwise `MapAdaptiveRate` (120 while the frames keep up, else 60) on every look (live-48's "60 on the Pro looks"
    /// never ran: without CADisableMinimumFrameDurationOnPhone the system capped everything at 60). Rest stays 8 fps.
    private var activeFPSNow: Int {
        if MapHeatGuard.shared.stressed { return Self.proActiveMapFPS }
        return adaptiveRate.rate
    }
    private static let proActiveMapFPS = 60
    private var adaptiveRate = MapAdaptiveRate()
    private var adaptiveAwake = false
    private var adaptiveTouchStart = false

    /// Brief AY — per-frame: count real renders, detect activity, drop/raise the SKView frame rate, and
    /// publish the heat instruments. At rest the map renders at `idleMapFPS` (a static image looks
    /// identical); ANY motion (touch/coast/camera/card/band/halo/pool-ease) keeps it at 120. Touch wake is
    /// instant via `wakeMap()`; everything else wakes within one idle frame (≤ 1/8 s).
    private func updateHeatAndIdle(_ currentTime: TimeInterval) {
        guard let v = view else { return }
        recentRenderTimes.append(currentTime)
        while let f = recentRenderTimes.first, currentTime - f > 1.0 { recentRenderTimes.removeFirst() }

        let cam = model.camera.position, scale = model.camera.scale
        let camMoved = !(abs(cam.x - lastCamPosForIdle.x) <= 0.01) || !(abs(cam.y - lastCamPosForIdle.y) <= 0.01)
                     || !(abs(scale - lastCamScaleForIdle) <= 0.0001)      // NaN-safe on first frame → moved
        let cardMoving = abs(cardProgress - lastCardProgressForIdle) > 0.0005
        lastCamPosForIdle = cam; lastCamScaleForIdle = scale; lastCardProgressForIdle = cardProgress
        let wasAnimating = animatingThisFrame
        if restWakePending { restWakePending = false; lastActivityTime = currentTime }   // R1 — a change woke the Map
        if inputSinceLastFrame { inputSinceLastFrame = false; lastActivityTime = currentTime }   // 2b · 2.1 — input clock
        let active = isTouchingMap || coastVelocity != .zero || camMoved || cardMoving || wasAnimating
        let tiltMoved = glassTiltMoved
        glassTiltMoved = false
        if active { lastActivityTime = currentTime }
        if tiltMoved { lastTiltActivityTime = currentTime }
        orbsMovedLastFrame = wasAnimating   // latch for next frame's updateGridWarp dirty check
        animatingThisFrame = false

        // 1.1-C (C8) — while awake, the adaptive controller sees every frame (it measures the intervals at 120); a new
        // gesture (waking from rest, or a touch-down) is the only moment it may go back up to 120.
        let awake = currentTime - lastActivityTime < Self.idleDelay
        let regime = lastWarpMode == 3 ? 1 : 0
        if awake && !MapHeatGuard.shared.stressed {
            _ = adaptiveRate.frame(at: currentTime, regime: regime, gestureStart: !adaptiveAwake || adaptiveTouchStart)
        } else if adaptiveAwake {
            adaptiveRate.gestureEnded(regime: regime)
        }
        adaptiveAwake = awake && !MapHeatGuard.shared.stressed
        adaptiveTouchStart = false
        var target = awake ? activeFPSNow : Self.idleMapFPS
        // live-43 — only the Glass light following the tilt (a visible step) → 30 fps, not 120; the Aura drift (motion
        // T asked for) → at least 30 fps. Nothing else at rest leaves the 8 fps idle.
        if target == Self.idleMapFPS && currentTime - lastTiltActivityTime < Self.idleDelay { target = Self.tiltMapFPS }
        var driftOn = false
        driftOn = auraDriftOn
        if driftOn { target = max(target, Self.tiltMapFPS) }
        #if DEBUG
        // A/B baseline: `-NoMapIdle YES` = forced 120; live-48 `-NoMapIdle active` = held at the panning rate (60 on a Pro look)
        if ProcessInfo.processInfo.arguments.contains("-NoMapIdle") {
            target = UserDefaults.standard.string(forKey: "NoMapIdle") == "active" ? activeFPSNow : Self.activeMapFPS
        }
        #endif
        if desiredMapFPS != target { desiredMapFPS = target }
        setMapRate(desiredMapFPS)
        decideRest(awake: awake, target: target)   // R1 — still → pause the SKView (0 frames)

        if currentTime - lastCPUSampleTime > 0.5 {
            let pct = Self.processCPUPercent()
            cpuSamples.append((currentTime, pct))
            while let f = cpuSamples.first, currentTime - f.t > 2.0 { cpuSamples.removeFirst() }
            let avg = cpuSamples.isEmpty ? pct : cpuSamples.map(\.pct).reduce(0, +) / Double(cpuSamples.count)
            lastCPUSampleTime = currentTime
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-MapHeatLog") {
                NSLog("[MapHeat] rendered=%d/s targetFPS=%d CPU=%.0f%% thermal=%@ lowPower=%@ pro=%@ guard=%@ active=%@ [touch=%@ coast=%@ cam=%@ card=%@ anim=%@ tilt=%@ drift=%@]",
                      recentRenderTimes.count, desiredMapFPS, avg, Self.thermalString(),
                      ProcessInfo.processInfo.isLowPowerModeEnabled ? "Y" : "n", proLookShowing ? "Y" : "n",
                      MapHeatGuard.shared.critical ? "flat" : MapHeatGuard.shared.stressed ? "60+lod" : "-", active ? "Y" : "n",
                      isTouchingMap ? "1":"0", coastVelocity != .zero ? "1":"0", camMoved ? "1":"0",
                      cardMoving ? "1":"0", wasAnimating ? "1":"0",
                      currentTime - lastTiltActivityTime < Self.idleDelay ? "1":"0", driftOn ? "1":"0")
            }
            #endif
        }
    }

    // MARK: - Map in-place fix R1: zero frames at rest

    /// The SKView is paused because the Map is still (not the DEBUG GPU bench's pause).
    private(set) var restPaused = false
    /// Consecutive frames that found nothing moving or pending after the 0.4 s idle delay. Two in a row → pause, so the
    /// frame before the pause drew exactly the state the pause keeps.
    private var restEligibleFrames = 0
    /// A change woke the Map: count it as activity on the next frame (the idle delay starts fresh).
    private var restWakePending = false
    /// A territory pill's declutter fade is still easing toward its target.
    private var regionLabelsFading = false
    private var restObservers: [NSObjectProtocol] = []
    /// A newcomer halo fades 0.5 → 0 alpha over 5 minutes: one 1/255 step every ~2.35 s. While one is fading the Map
    /// still pauses, and this timer draws one frame every `haloStepSeconds` (instead of 8–10 fps for 5 minutes).
    private var restHaloTimer: Timer?
    private static let haloStepSeconds: TimeInterval = 2.0
    private var restTraitRegistration: (any UITraitChangeRegistration)?
    #if DEBUG
    private var restFramesThisTick = 0
    private var restLogTimer: Timer?
    private var restLastWake = "-"
    private var restExternalWakes = 0
    private var restHeldBy = "-"
    static let restLog = ProcessInfo.processInfo.arguments.contains("-MapRestLog")
    #endif
    /// DEBUG / bench A/B: `-NoMapRest` keeps today's 8 fps idle instead of pausing.
    static let restDisabled: Bool = {
        #if DEBUG || PANBENCH
        return ProcessInfo.processInfo.arguments.contains("-NoMapRest")
        #else
        return false
        #endif
    }()

    /// Wake the Map from rest: something changed that the next frames must draw (a touch, a camera action, data, the
    /// appearance or look, a setting, a tilt step). Cheap and idempotent: only acts while paused.
    /// `soft`: draw, but don't count as activity (the newcomer halo's step frame: no 0.4 s at 120 fps).
    func wakeFromRest(_ reason: String, soft: Bool = false) {
        #if targetEnvironment(macCatalyst)
        if ["size", "appearance", "power", "heat", "ground"].contains(reason) { MapLaunchFrameLog.shared.event(reason) }
        #endif
        guard restPaused else { return }
        Perf.probe(.wake, MapProbeWake.code(reason)); Perf.mark("map wake " + reason)
        restPaused = false
        restEligibleFrames = 0
        restHaloTimer?.invalidate(); restHaloTimer = nil
        if !soft { restWakePending = true }
        view?.isPaused = false
        if canvasState?.mapAtRest == true { canvasState?.mapAtRest = false }
        #if DEBUG
        restLastWake = reason
        if Self.restLog { NSLog("[MAPREST] wake reason=%@", reason) }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Sweep 2b · 2.1 — the view came back on screen (SKViewWindowWatcher paused it when it left): run again.
    func viewReturnedToWindow() {
        if restPaused { wakeFromRest("window") } else { view?.isPaused = false }
    }
    /// The watcher paused the view off-window: the scene is at rest too (one state: paused view = resting Map, and the
    /// return goes through `wakeFromRest`).
    func viewLeftWindow() {
        guard !restPaused else { return }
        restPaused = true
        restEligibleFrames = 0
        Perf.probe(.pause)
        if canvasState?.mapAtRest == false { canvasState?.mapAtRest = true }
    }
    #endif

    /// Delayed work that touches the scene: wake first so it draws (a paused SKView runs no actions and draws nothing).
    private func afterWaking(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.wakeFromRest("delayed")
            work()
        }
    }

    /// Called at the top of every rendered frame. A frame while `restPaused` means something outside the scene
    /// un-paused the SKView (SpriteView re-applies `isPaused: false` when SwiftUI updates it): resync the flags.
    private func noteFrameForRest() {
        #if DEBUG
        restFramesThisTick += 1
        #endif
        if restPaused {
            Perf.probe(.wake, MapProbeWake.code("external")); Perf.mark("map wake external")
            restPaused = false
            restEligibleFrames = 0
            if canvasState?.mapAtRest == true { canvasState?.mapAtRest = false }
            #if DEBUG
            restExternalWakes += 1
            restLastWake = "external"
            #endif
        }
    }

    /// Anything still in motion or queued that a pause would freeze mid-way (nil = nothing).
    private var restBusyReason: String? {
        if model.camera.isTweening { return "cameraAction" }   // 2d · 1.3 — the model's glides (were the camera's SKActions)
        if !groundInkQueue.isEmpty { return "groundInk" }
        if regionLabelsFading { return "labelFade" }
        if TitleTiles.shared.pending || TitleTiles.shared.needsPass { return "titleTiles" }   // fix-up F1b
        #if DEBUG
        if TitleSweep.on, !TitleSweep.done { return "titleSweep" }
        #endif
        for (_, n) in nodeSprites where n.hasActions() { return "orbAction" }
        for n in children where n !== cameraNode && n.hasActions() { return "sceneAction" }   // ripples, über-node fades
        #if DEBUG || PANBENCH
        if PanBench.on, PanBench.state == nil || PanBench.state!.k < PanBench.state!.flicks.count { return "panBench" }
        #endif
        return nil
    }

    /// End of every frame (after the frame-rate decision): pause the SKView once the Map has been still for the idle
    /// delay and nothing is moving, fading or queued. The Aura drift and a moving Glass tilt keep their 30 fps.
    private func decideRest(awake: Bool, target: Int) {
        guard let v = view, !Self.restDisabled else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NoMapIdle") { return }
        #endif
        let busy = restBusyReason
        let still = hasRenderedFirstFrame && !awake && target == Self.idleMapFPS && busy == nil
        restEligibleFrames = still ? restEligibleFrames + 1 : 0
        #if DEBUG
        restHeldBy = !hasRenderedFirstFrame ? "firstFrame" : awake ? "awake" : target != Self.idleMapFPS ? "fps\(target)" : busy ?? "-"
        #endif
        guard restEligibleFrames >= 2, !restPaused else { return }
        restPaused = true
        Perf.probe(.pause)
        v.isPaused = true
        #if targetEnvironment(macCatalyst)
        MapLaunchFrameLog.shared.event("rest (0 fps)", context: launchLogContext)
        #endif
        if canvasState?.mapAtRest == false { canvasState?.mapAtRest = true }
        if nodeSprites.values.contains(where: { $0.userData?["haloCreatedAt"] != nil }) {
            restHaloTimer = Timer.scheduledTimer(withTimeInterval: Self.haloStepSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.wakeFromRest("haloStep", soft: true) }
            }
        }
        #if DEBUG
        if Self.restLog { NSLog("[MAPREST] pause") }
        #endif
    }

    /// Wake sources that don't come through a method call: settings (all stored in UserDefaults), the heat guard, the
    /// custom ground, the app coming back, the appearance, and a visible Glass tilt step.
    private func installRestObservers(on view: SKView) {
        guard restObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        let wakes: [(Notification.Name, String)] = [
            (UserDefaults.didChangeNotification, "defaults"),
            (.mapHeatGuardChanged, "heat"),
            (.mapGroundChanged, "ground"),
            (UIApplication.willEnterForegroundNotification, "foreground"),
            (UIApplication.didBecomeActiveNotification, "active"),
            (.NSProcessInfoPowerStateDidChange, "power"),
            (UIAccessibility.reduceMotionStatusDidChangeNotification, "reduceMotion"),
        ]
        for (name, reason) in wakes {
            restObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wakeFromRest(reason) }
            })
        }
        restObservers.append(nc.addObserver(forName: .glassTiltStep, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.restPaused, let m = self.mapTuning, m.orbLook == .glass, m.glass.tiltLight else { return }
                self.wakeFromRest("tilt")
            }
        })
        restTraitRegistration = view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: SKView, _: UITraitCollection) in
            self?.wakeFromRest("appearance")
        }
        #if DEBUG
        if Self.restLog && restLogTimer == nil {
            restLogTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NSLog("[MAPREST] frames=%d paused=%@ rest=%@ heldBy=%@ lastWake=%@ externalWakes=%d",
                          self.restFramesThisTick, self.view?.isPaused == true ? "Y" : "n", self.restPaused ? "Y" : "n",
                          self.restHeldBy, self.restLastWake, self.restExternalWakes)
                    self.restFramesThisTick = 0
                }
            }
        }
        #endif
    }

    /// Total CPU% of the app process across its threads (of one core; multi-core can exceed 100%).
    private static func processCPUPercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS,
              let threads = threadList else { return 0 }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: UnsafeRawPointer(threads))),
                          vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride))
        }
        // THREAD_BASIC_INFO_COUNT is a C macro Swift doesn't import — derive it.
        let basicCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        var total = 0.0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info_data_t()
            var count = basicCount
            let kr = withUnsafeMutablePointer(to: &info) { infoPtr -> kern_return_t in
                infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), rebound, &count)
                }
            }
            if kr == KERN_SUCCESS, (info.flags & TH_FLAGS_IDLE) == 0 {
                total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
            }
        }
        return total
    }

    #if targetEnvironment(macCatalyst)
    private var launchTitleBuilds = 0
    /// B3 — what the launch frame log notes with each second (title builds since the last line).
    private var launchLogContext: String {
        defer { launchTitleBuilds = 0 }
        return String(format: "titles=%d lowPower=%@ thermal=%@ heat=%@ look=%@ light=%@ size=%.0fx%.0f orbs=%d zoom=%.2f",
               launchTitleBuilds, ProcessInfo.processInfo.isLowPowerModeEnabled ? "Y" : "n", Self.thermalString(),
               MapHeatGuard.shared.critical ? "flat" : MapHeatGuard.shared.stressed ? "60+lod" : "-",
               (mapTuning ?? .today).orbLook.rawValue, appearanceIsLight ? "Y" : "n", size.width, size.height,
               nodeSprites.count, model.camera.scale)
    }
    #endif

    private static func thermalString() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  return "nominal"
        case .fair:     return "fair"
        case .serious:  return "serious"
        case .critical: return "critical"
        @unknown default: return "?"
        }
    }

    // MARK: - Neighborhood cohesion state

    /// Track velocity for convergence detection
    private var velocityHistory: [CGFloat] = []
    private var physicsIsSleeping = false
    private let convergenceThreshold: CGFloat = 0.5  // pt/sec
    private let convergenceFrames = 30

    // MARK: - Newcomer halo state

    private var enableNewcomerHalo: Bool = true
    private let haloFadeDuration: TimeInterval = 300  // 5 minutes

    // MARK: - Scene lifecycle

    #if DEBUG || DEVSWITCHES
    private var probeViewsMarkTime: TimeInterval = 0
    #endif
    override func willMove(from view: SKView) {
        super.willMove(from: view)
        Perf.mark("map view \(Int(MapProbeID.of(view))) scene \(Int(MapProbeID.of(self))): willMove(from:)")
    }

    override func didMove(to view: SKView) {
        self.isPaused = false
        installRestObservers(on: view)   // R1
        #if targetEnvironment(macCatalyst)
        if view.preferredFramesPerSecond != Self.displayFPS { view.preferredFramesPerSecond = Self.displayFPS }   // 2b · 2.1: once
        SKViewWindowWatcher.install(in: view, name: "map", onLeave: { [weak self] skv in   // Sweep 2b · 2.1
            if let self, skv.scene === self { self.viewLeftWindow() }
        }) { [weak self] skv in
            if let self, skv.scene === self { self.viewReturnedToWindow() }
        }
        #endif
        #if DEBUG || DEVSWITCHES
        // Sweep 2b · 2.1 probe — how many display ticks the SKView offers (its delegate is asked before each frame).
        if Perf.isAvailable {
            Perf.mark("map view \(Int(MapProbeID.of(view))) scene \(Int(MapProbeID.of(self))): delegate \(view.delegate.map { String(describing: type(of: $0)) } ?? "none") async \(view.isAsynchronous ? 1 : 0) rate \(view.preferredFramesPerSecond) layer \(String(describing: type(of: view.layer)))")
        }
        #endif
        if pointerInput == nil { pointerInput = MapPointerInput(scene: self, view: view) }   // Mac batch C2
        #if DEBUG
        Self.debugCurrent = self
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-MapNoHalo") { enableNewcomerHalo = false }   // R1 gate: no halo step frames
        // R2 crop gate — `-MapCameraScale <s>`: at 16 s (after -MapFrameOrbs / -MapZoom) set the camera scale absolutely
        // (the pinch clamp is 0.25 … 4: 0.25 = zoomed in 4×, 4 = zoomed out to ¼), keeping the centre.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-MapCameraScale"), i + 1 < ProcessInfo.processInfo.arguments.count,
           let sc = Double(ProcessInfo.processInfo.arguments[i + 1]) {
            afterWaking(16) { [weak self] in self?.model.camera.scale = CGFloat(sc); NSLog("[CAMSCALE] %.2f", sc) }
        }
        // R2 crop gate — `-TitleTilesFlip <s>`: at s seconds switch the title path (tiles ↔ per-glyph) and rebuild every title,
        // at 2s switch back; the stills before / between / after share the camera and the layout.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-TitleTilesFlip"), i + 1 < ProcessInfo.processInfo.arguments.count,
           let t = Double(ProcessInfo.processInfo.arguments[i + 1]) {
            for k in 1...2 {
                afterWaking(t * Double(k)) { [weak self] in
                    TitleTiles.enabled.toggle(); self?.reloadOrbTitles()
                    NSLog("[TITLEFLIP] %d tiles=%@", k, TitleTiles.enabled ? "Y" : "n")
                }
            }
        }
        #endif
        #if PANBENCH && !DEBUG
        // 1.1-C (C8) — the bench build's `-MapZoom <mult>` (DEBUG has its own below): zoomed in / out for the 120 run.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-MapZoom"), i + 1 < ProcessInfo.processInfo.arguments.count,
           let mult = Float(ProcessInfo.processInfo.arguments[i + 1]) {
            afterWaking(14) { self.model.camera.scale = self.model.camera.scale * CGFloat(mult) }
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LogSwatches") {
            NSLog("[Swatches] baked light slots: %@",
                  MapCompTuning.lightSwatches().map { "#\($0.hex)" }.joined(separator: " "))
        }
        // Brief AS — `-MapZoom <mult>` zooms the camera after the auto-fit settles, for headless
        // verification of the zoom-coupled focus (close vs overview). DEBUG harness only.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-MapZoom"),
           i + 1 < ProcessInfo.processInfo.arguments.count,
           let mult = Float(ProcessInfo.processInfo.arguments[i + 1]) {
            afterWaking(14) {
                self.model.camera.scale = self.model.camera.scale * CGFloat(mult)
                // live-43 stills — `-MapPan dx,dy` (screen points at the new zoom) frames a cluster.
                if let j = ProcessInfo.processInfo.arguments.firstIndex(of: "-MapPan"), j + 1 < ProcessInfo.processInfo.arguments.count {
                    let v = ProcessInfo.processInfo.arguments[j + 1].split(separator: ",").compactMap { Double($0) }
                    if v.count == 2 {
                        let k = self.model.camera.scale
                        self.model.camera.position.x += CGFloat(v[0]) * k
                        self.model.camera.position.y -= CGFloat(v[1]) * k
                    }
                }
            }
        }
        // live-45 stills — `-MapFrameOrbs <n>`: after the auto-fit settles, centre on the orb with the tightest n nearest
        // neighbours and zoom so those n orbs fill the screen (≈ n orbs, titles readable) — the same framing every launch.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-MapFrameOrbs"),
           i + 1 < ProcessInfo.processInfo.arguments.count, let n = Int(ProcessInfo.processInfo.arguments[i + 1]), n > 1 {
            afterWaking(14) { [weak self] in
                guard let self else { return }
                let pts = self.nodeSprites.keys.sorted().compactMap { id -> CGPoint? in
                    guard let s = self.nodeSprites[id], let p = s.parent else { return nil }
                    return self.convert(s.position, from: p)
                }
                guard pts.count > n else { return }
                var best = (CGFloat.infinity, CGPoint.zero)
                for a in pts {
                    let d = pts.map { hypot($0.x - a.x, $0.y - a.y) }.sorted()[n - 1]
                    if d < best.0 { best = (d, a) }
                }
                self.model.camera.position = best.1
                self.model.camera.scale = best.0 / (0.5 * min(self.size.width, self.size.height) * 0.95)
                self.applyOrbScales()
                NSLog("[MAPFRAME] n=%d scale=%.3f", n, self.model.camera.scale)
            }
        }
        // pro-build swatches — `-MapSwatch`: after the auto-fit settles, ONE orb alone (the largest by layout, ties by id —
        // the same orb every launch), centred and zoomed to ~45% of the screen width; the rest hidden, no territory pills.
        if ProcessInfo.processInfo.arguments.contains("-MapSwatch") {
            afterWaking(16) { [weak self] in
                guard let self else { return }
                let ids = self.nodeSprites.keys.sorted()
                guard let pick = ids.max(by: { (self.nodeIntrinsicRadii[$0] ?? 0, $1) < (self.nodeIntrinsicRadii[$1] ?? 0, $0) }),
                      let sp = self.nodeSprites[pick], let par = sp.parent else { return }
                for (id, s) in self.nodeSprites where id != pick { s.isHidden = true }
                self.swatchFramed = true
                // one fixed colour (#2F6FD6) so every look's swatch is the same orb: the orb shader's attributes and the
                // study looks' family, then every look restyles from them
                let fill = UIColor(red: 0x2F / 255.0, green: 0x6F / 255.0, blue: 0xD6 / 255.0, alpha: 1)
                if let shape = sp as? SKSpriteNode, shape.shader === self.orbSpriteShader {
                    self.styleUnfocusedOrb(shape, baseFill: fill, isMeta: false, isLight: self.currentIsLight)
                }
                let fam = OrbStudyPalettes.nearest(hue: (Self.oklch(fill).h + 360).truncatingRemainder(dividingBy: 360))
                self.swatchFamily = (pick, fam); self.studyFamilyOf[pick] = fam
                if !self.auraStyleKey.isEmpty { self.auraStyleKey = "stale" }
                if !self.washStyleKey.isEmpty { self.washStyleKey = "stale" }
                if !self.study2StyleKey.isEmpty { self.study2StyleKey = "stale" }
                let r = self.nodeIntrinsicRadii[pick] ?? 30
                self.model.camera.position = self.convert(sp.position, from: par)
                self.model.camera.scale = 2 * r / (0.2 * self.size.width)
                self.applyOrbScales()
                NSLog("[SWATCH] id-hash=%d r=%.1f scale=%.3f", pick.hashValue & 0xffff, r, self.model.camera.scale)
            }
        }
        startAuraSizeScriptIfAsked()
        scheduleGPUBenchIfAsked()   // 1.1-A (6) — `-MapGPUBench`
        if ProcessInfo.processInfo.arguments.contains("-DumpOrbShaders") { dumpOrbShaders() }   // 1.0r S1e
        // 1.0r S1c — `-RisoDotsScript <start-s>`: one launch, one layout: every 10 s from <start-s> Riso pre-fix / fixed with
        // the Dots at 0 (the port check), then pre-fix / fixed with the Dots at 100%; NSLog `[RISODOTS] <step>`.
        if let v = UserDefaults.standard.string(forKey: "RisoDotsScript"), let start = Double(v) {
            func dots(_ o: Double) { var e = MapGround.edited; e.dark.custom = true; e.light.custom = true
                e.dark.dotOpacity = o; e.light.dotOpacity = o; MapGround.edited = e }
            let steps: [(String, () -> Void)] = [
                ("legacy-dots0", { Self.dotsLegacyDebug = true; dots(0) }), ("fixed-dots0", { Self.dotsLegacyDebug = false }),
                ("legacy-dots100", { Self.dotsLegacyDebug = true; dots(1) }), ("fixed-dots100", { Self.dotsLegacyDebug = false }),
            ]
            for (i, st) in steps.enumerated() {
                afterWaking(start + Double(i) * 10) { st.1(); NSLog("[RISODOTS] %@", st.0) }
            }
        }
        // 1.1-B — `-MapSheenFlipAt <s>`: flip the Sheen once, s seconds in (a same-launch off/on still pair).
        if let v = UserDefaults.standard.string(forKey: "MapSheenFlipAt"), let t = Double(v) {
            afterWaking(t) { MapSheen.debugOff.toggle(); NSLog("[SHEEN] flipped → %@", MapSheen.debugOff ? "off" : "on") }
        }
        scheduleMapLayoutExportIfAsked()   // 1.1-B study — `-ExportMapLayout <tag>`
        // 1.1-A (4) — `-InkAudit` (the title-ink audit, after the auto-fit settles) and `-InkStillTour <n>` (before / after stills).
        if ProcessInfo.processInfo.arguments.contains("-DumpLookStrengths") { MapDarkTuning.dumpStrengths() }   // 1.1-B
        if ProcessInfo.processInfo.arguments.contains("-InkAudit") {
            whenOrbsSettled(after: 16) { [weak self] in self?.runInkAudit() }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-InkStillTour"), i + 1 < ProcessInfo.processInfo.arguments.count,
           let n = Int(ProcessInfo.processInfo.arguments[i + 1]) {
            whenOrbsSettled(after: 16) { [weak self] in self?.startInkStillTour(n: n, delay: 3) }
        }
        #endif
        // White-flash fix: a re-presented scene must re-signal its first frame so
        // CanvasView re-hides then reveals (each mount has the backing gap).
        hasRenderedFirstFrame = false
        backgroundColor = .clear
        physicsWorld.gravity = .zero
        physicsWorld.speed = 1.0

        // Camera
        addChild(cameraNode)
        camera = cameraNode
        model.camera.viewSize = SIMD2(size.width, size.height)   // 2d · 1.3 — the model's projection
        drawCamera()

        // Background grid (AT18.1.9): single procedural-shader SKShapeNode
        // parented to the camera so its screen position is fixed. Shader
        // reconstructs world coordinates from camera uniforms; pan and zoom
        // are entirely handled by the shader's coordinate math.
        let viewportSize = view.bounds.size
        // Map dot geometry, baked (bake-and-delete of the Map tuner): 0.5px dots
        // on an 83pt period. dotOpacity here is the dark seed (0.18) — the
        // per-frame block below drives the real per-mode value (0.18 dark ·
        // 0.47 light) + dot color from the view's trait.
        let grid = BackgroundGridNode.makeShape(viewportSize: viewportSize, fillTexture: whiteUVTexture,
                                                dotSizePx: 0.5, dotOpacity: 0.18, period: 83)
        cameraNode.addChild(grid)
        gridNode = grid

        // Large boundary so nodes don't escape to infinity
        let boundary = CGRect(x: -1500, y: -1500, width: 3000, height: 3000)
        physicsBody = SKPhysicsBody(edgeLoopFrom: boundary)

        view.isMultipleTouchEnabled = true

        // Start shader animation clock
        shaderStartTime = CACurrentMediaTime()
        lastUpdateTime = shaderStartTime

        // (The `-SPRMeasure` / `-SPRBand` synthetic-corpus harnesses were deleted at the
        // 2026-09-14 bake — they existed to dial the now-baked warp/band spikes and were
        // wired to the deleted tuner.)
    }

    override func didChangeSize(_ oldSize: CGSize) {
        wakeFromRest("size")   // R1
        super.didChangeSize(oldSize)
        model.camera.viewSize = SIMD2(size.width, size.height)   // 2d · 1.3 — the model's projection
        if let grid = gridNode {
            BackgroundGridNode.resize(grid, to: size)
        }
    }


    private var overlaySyncDue = false
    private var overlaySyncTime: TimeInterval = 0
    private var overlaySyncPreviousTime: TimeInterval = 0

    /// Mac fix-up X2 — the hover overlay follows its orb after this frame's camera / orb-scale passes.
    override func didFinishUpdate() {
        #if DEBUG
        if MapProofClock.owns && !MapProofClock.stepping { return }   // 2d stage 0 — the proof harness owns the clock
        if MapProofClock.stepping { MapProofClock.finishes += 1 }
        #endif
        Perf.probe(.didFinishUpdate)
        if hoveredOrbID != nil { updateHoverOverlay() }
        if overlaySyncDue {   // G3 — after this frame's actions (see update)
            overlaySyncDue = false
            syncClusterCentroidsToCanvasState()
            syncTerritoryLabelsToCanvasState(currentTime: overlaySyncTime, previousTime: overlaySyncPreviousTime)
        }
        #if DEBUG
        if Self.debugLabelLagOn { debugMeasureLabelLag() }
        #endif
    }

    override func update(_ currentTime: TimeInterval) {
        #if DEBUG
        // 2d stage 0 — while the proof harness owns the clock, a display tick does nothing (the harness steps the scene
        // itself on a fixed timestep; SpriteView can un-pause the view whenever SwiftUI updates it).
        if MapProofClock.owns && !MapProofClock.stepping { view?.isPaused = true; return }
        #endif
        if isPaused { Perf.probe(.updateEarlyReturn); return }
        #if DEBUG
        if MapProofClock.stepping { MapProofClock.updates += 1 }
        #endif
        Perf.probe(.update, Double(askedMapFPS))
        #if DEBUG || DEVSWITCHES
        if Perf.isAvailable, let v = view {
            Perf.probe(.updateView, MapProbeID.of(v))
            var bits = v.window == nil ? 1 : 0
            var u: UIView? = v
            while let w = u { if w.isHidden || w.alpha < 0.01 { bits |= 2; break }; u = w.superview }
            if bits != 0 { Perf.probe(.updateViewHidden, Double(bits)) }
            if currentTime - probeViewsMarkTime >= 1 {
                probeViewsMarkTime = currentTime
                let all = PerfRecorder.shared.knownSKViews().map { sv -> String in
                    var hid = false; var u: UIView? = sv
                    while let w = u { if w.isHidden || w.alpha < 0.01 { hid = true; break }; u = w.superview }
                    return "\(Int(MapProbeID.of(sv)))[scene \(sv.scene === self ? "self" : sv.scene == nil ? "nil" : String(Int(MapProbeID.of(sv.scene))))"
                        + " win \(sv.window == nil ? 0 : 1) hid \(hid ? 1 : 0) paused \(sv.isPaused ? 1 : 0) rate \(sv.preferredFramesPerSecond) \(Int(sv.bounds.width))x\(Int(sv.bounds.height))]"
                }
                Perf.mark("map views: scene \(Int(MapProbeID.of(self))) view \(Int(MapProbeID.of(v))) | " + all.joined(separator: " "))
            }
        }
        #endif
        #if targetEnvironment(macCatalyst)
        // Mac D fix-up B3 — the first 30 s of Map frames after launch, for the next stutter's evidence.
        let launchLog = MapLaunchFrameLog.shared.active ? CACurrentMediaTime() : nil
        defer {
            if let launchLog {
                MapLaunchFrameLog.shared.frame(currentTime, updateMs: (CACurrentMediaTime() - launchLog) * 1000,
                                               askFPS: askedMapFPS) { launchLogContext }
            }
        }
        #endif
        noteFrameForRest()   // R1
        let perfT0 = CACurrentMediaTime(); defer { Perf.mapFrame(updateMs: (CACurrentMediaTime() - perfT0) * 1000) }   // perf audit P6
        TitleTiles.shared.flush()   // R2 — upload new title tiles before this frame draws (no-op when none)
        #if DEBUG || PANBENCH
        let pbT0 = CACurrentMediaTime(); panBenchTick(currentTime)
        defer { panBenchEnd(pbT0) }
        #endif
        #if DEBUG
        titleSweepTick(currentTime)   // fix-up F1 — `-TitleSweep`
        #endif
        #if targetEnvironment(macCatalyst)
        applyPendingCamera()   // Sweep 2b · 2.1 — this frame's scroll / pinch / drag movement, before anything reads the camera
        if springDueAfterPending { springDueAfterPending = false; springCameraInsideBounds() }
        #endif
        // Frame delta (s), captured before the per-frame passes consume it. Clamp against a stall.
        frameDT = lastUpdateTime > 0 ? min(max(currentTime - lastUpdateTime, 0), 0.1) : 1.0 / 120.0

        // White-flash fix (queue.md:879): first non-paused frame → tell CanvasView
        // to reveal the map (orbs + labels) now that the host has real content.
        if !hasRenderedFirstFrame {
            hasRenderedFirstFrame = true
            onFirstRender?()
        }

        #if DEBUG
        applyAutoPanDebug(currentTime)   // 1.1-A (6) — `-MapAutoPan`: a slow camera drift (the "panning" state)
        let warpT0 = CACurrentMediaTime()
        #endif
        updateGridWarp()      // grid warp — SHIPS (baked 2026-09-14)
        #if DEBUG
        benchWarpCPU += CACurrentMediaTime() - warpT0
        #endif
        applyMapComp()        // Brief AS — push the live Map-comp levers (dark only)
        #if DEBUG
        applyGroundCaseGridDebug()   // 1.1-A (6) — `-MapGroundCase`: wells / ripple / dots / grid off
        #endif
        #if DEBUG
        syncLayoutRings()     // live-44 — `-AuraLayoutRings` audit overlay
        #endif

        // SB83c: Coast camera with friction. Same pan math as SB83a (`* model.camera.scale`).
        if coastVelocity != .zero {
            #if targetEnvironment(macCatalyst)
            // Sweep 2b · 2.1 — the coast is in pt per 60 Hz frame: at 120 the same flick travels as far in the same time.
            let k = CGFloat(min(max(frameDT * 60, 0.25), 4))
            #else
            let k: CGFloat = 1
            #endif
            let panDx = coastVelocity.x * panMultiplier * k
            let panDy = coastVelocity.y * panMultiplier * k
            let desired = CGPoint(x: model.camera.position.x - panDx * model.camera.scale,
                                  y: model.camera.position.y + panDy * model.camera.scale)
            // ★ A hard SWIPE escapes during the COAST, not under the finger — clamping only the drag
            // would leave the reported bug unfixed. Compress the same way here, then hand the crossing
            // to the one spring (which zeroes the velocity, so the two never fight).
            model.camera.position = rubberBanded(desired)
            if hypot(desired.x - panBoundsCentre.x, desired.y - panBoundsCentre.y) > panBoundsLimit {
                springCameraInsideBounds()
            } else {
                let f = k == 1 ? coastFriction : pow(coastFriction, k)
                coastVelocity.x *= f
                coastVelocity.y *= f
                if hypot(coastVelocity.x, coastVelocity.y) < coastStopThreshold {
                    coastVelocity = .zero
                }
            }
        }

        let elapsed = currentTime - shaderStartTime
        nodeFillShader.uniforms.first(where: { $0.name == "u_time" })?.floatValue = Float(elapsed)

        // Morph RETIRED to dormant: u_corner_radius stays at its 0.5 default (=
        // permanent circle). The per-frame cornerRadiusForZoom drive is gone; the
        // sdRoundBox + uniform machinery is preserved inert for possible revival.
        // Wash composite mode (global): light screen-deepen vs dark darken.
        orbSpriteShader.uniforms.first(where: { $0.name == "u_wash_is_light" })?
            .floatValue = currentIsLight ? 1.0 : 0.0

        // AT18.1.9: push camera state into the grid shader. The grid shape is
        // camera-parented (fixed screen position); the shader handles pan and
        // zoom by reconstructing world coordinates from these uniforms.
        if let grid = gridNode {
            BackgroundGridNode.update(grid,
                                      cameraPosition: model.camera.position,
                                      cameraScale: model.camera.scale)
            // ws-dark-light-mode — push the per-theme dot color + opacity. Dark:
            // white dots @0.18. Light: a cool graphite @0.47 so the dots read on
            // cream. Resolved from the view's trait so it tracks the same
            // appearance the SwiftUI canvas background flips on. (Dot geometry is
            // baked at construction; the tuner is gone.)
            let dotDark = view?.traitCollection.userInterfaceStyle != .light
            var dot = AppearancePalette.mapGridDotRGB(dark: dotDark)
            var dotOpacity = AppearancePalette.mapGridDotOpacity(dark: dotDark)
            if dotDark, let m = mapTuning {   // live-39 — the tuner's dark dots (1.1-B: the Pro-edited dots ride in mapTuning)
                let c = m.dot.simd; dot = (c.x, c.y, c.z); dotOpacity = Float(m.dotOpacity)
            } else if !dotDark, let o = MapGround.override(light: true) {   // 1.1-B — the Pro-edited light dots
                let c = o.dotShownRGB; dot = (c.x, c.y, c.z); dotOpacity = Float(o.dotOpacity)
            }
            BackgroundGridNode.setDotAppearance(grid, r: dot.r, g: dot.g, b: dot.b, opacity: dotOpacity)
            BackgroundGridNode.setSheen(grid, on: sheenOn)
            syncGroundRebuild()   // 1.0r S1c — after every grid uniform of the frame
            // 1.1-B — the titles' ink reads the ground: re-pick when the edit (or Pro) changes, and with a gradient also
            // after the camera has moved a quarter screen (each title then sits over another part of the gradient).
            // 1.1-B fix-up (A): the gradient re-pick ran the rule for EVERY title in one frame, six times per fast flick
            // (Sim: 1,260 picks per flick, update() 30 → 74 ms on those frames). Now only the titles whose look reads the
            // ground are queued (none on Aura / Eclipse / Gradient), on-screen first, `groundInkPerFrame` per frame.
            let ov = MapGround.override(light: currentIsLight)
            let camMoved = hypot(model.camera.position.x - lastGroundInkCam.x, model.camera.position.y - lastGroundInkCam.y)
                / max(model.camera.scale, 0.0001)
            if ov != lastGroundOverride {
                lastGroundOverride = ov; lastGroundInkCam = model.camera.position; groundInkQueue = []
                restyleLabels()
            } else if ov?.gradient == true && camMoved > size.height / 4 {
                lastGroundInkCam = model.camera.position
                #if DEBUG || PANBENCH
                if PanBench.oldInk { restyleLabels() } else { queueGroundInk() }
                #else
                queueGroundInk()
                #endif
            }
            drainGroundInk()
        }

        // Re-theme unfocused orbs when the appearance flips (light ↔ dark). Fires
        // only on an actual trait change (guarded by lastAppearanceIsLight), not
        // per frame — the DEBUG dial path re-themes separately via CanvasView.
        let orbIsLight = view?.traitCollection.userInterfaceStyle == .light
        if orbIsLight != lastAppearanceIsLight {
            lastAppearanceIsLight = orbIsLight
            restyleUnfocusedOrbs()
        }

        // Über-node shader updates disabled (sprites not rendered)
        // for (_, shape) in uberNodeSprites {
        //     shape.fillShader?.uniforms.first(where: { $0.name == "u_time" })?.floatValue = Float(elapsed)
        // }

        // Update newcomer halos
        if enableNewcomerHalo {
            updateNewcomerHalos(currentTime: currentTime)
        }

        // Per-frame orb scale (zoom ramp × viewport annulus), then the transient
        // pairwise push-apart so enlarged band nodes don't overlap. The engagement
        // machine is retired; displacement is per-frame off restingPos (never mutates
        // the base layout), so nodes settle home as they leave the band.
        applyOrbScales()
        TitleTiles.shared.flush()   // fix-up F1b — build the tiles this pass wants before the frame draws
        #if DEBUG
        titleSweepCheck()
        #endif
        applyBandRelaxation()
        syncGlassOrbs()        // live-40 — Glass orbs (live-40: tuner only; pro-build: every build)
        #if DEBUG
        if Self.noTitlesDebug {   // pro-build — `-MapNoTitles`: the swatch captures (look_swatches.sh)
            for (_, sp) in nodeSprites { sp.children.first { $0.name == "titleLabel" }?.isHidden = true }
        }
        applyGroundCaseNodesDebug()   // 1.1-A (6) — `-MapGroundCase titlesOff | orbsOff | empty`
        #endif

        updateCardPresentation()   // tap-driven card morph → SwiftUI overlay
        // E fix-up G3 — the region pills and cluster centroids are published at the END of the frame
        // (`didFinishUpdate`), after SpriteKit has run this frame's actions: published here, a camera moved by an action
        // (⌘0's glide, the pan-bounds spring) put them a frame behind their orbs (up to 282 pt in the ⌘0 glide).
        // Mac only in this fix-up (iPhone unchanged; its glides are the spring-back, ≤ 0.3 pt measured).
        #if targetEnvironment(macCatalyst)
        overlaySyncDue = true
        overlaySyncTime = currentTime
        overlaySyncPreviousTime = lastUpdateTime   // the fades' frame delta (lastUpdateTime moves on at the end of update)
        #else
        syncClusterCentroidsToCanvasState()
        syncTerritoryLabelsToCanvasState(currentTime: currentTime, previousTime: lastUpdateTime)
        #endif

        // Brief AY — idle the SKView frame rate when nothing moves + publish the heat instruments. Runs
        // LAST so it sees this frame's camera/card/band/pool state.
        updateHeatAndIdle(currentTime)

        // Resting state: continuous physics disabled (forces governed by algorithmic layout)
        // applyNeighborhoodForces and checkConvergence removed
        lastUpdateTime = currentTime

        // 2d · 1.3 — the camera's glides (spring, ⌘0 / ⌘±, focus) advance here, after every camera write of the frame:
        // where SpriteKit ran them as actions (after `update`, before `didFinishUpdate`). Then the reader writes the
        // camera node from the model, once a frame.
        model.advanceCamera(now: currentTime)
        drawCamera()
    }

    /// 2d · 1.3 — the reader: the camera node takes the model's camera (its values are already Float, as SKNode stores
    /// them). Nothing reads the camera node back for logic: the maths use `model.camera` and its projection.
    private func drawCamera() {
        cameraNode.position = model.camera.position
        cameraNode.setScale(model.camera.scale)
    }

    /// Tracks last focal-id pushed to CanvasState so we can detect transitions to
    /// nil and dispatch a single clear instead of polling canvasState off-isolation.
    private var lastSyncedFocalID: String? = nil

    /// SB139 Stage 4c2 commit D — cached nodeID → persistent cluster UUID
    /// lookup. Rebuilt only when the substrate service's `generation`
    /// counter advances (fit/load/clear/runClustering); per-frame the
    /// centroid pass walks this map without touching the service.
    private var nodeIDToPersistentClusterID: [String: UUID] = [:]

    /// Generation snapshot for `nodeIDToPersistentClusterID`. Sentinel
    /// `-1` forces the first build on first frame.
    private var lastSeenSubstrateGeneration: Int = -1

    /// Tracks which persistent-cluster pids we wrote to
    /// `canvasState.clusterCentroidScreenPositions` last frame, so we can
    /// remove entries whose cluster has dropped out of the live fit
    /// without churning the whole dictionary on every tick.
    private var lastWrittenCentroidPids: Set<UUID> = []

    /// Bridges the engaged focal node's screen-space center and diameter to
    /// CanvasState every frame so the SwiftUI gradient overlay can track it as the
    /// user drags. Runs from `update(_:)`, which SpriteKit invokes on the main
    /// thread; the dispatch is for @MainActor isolation only.
    /// Update the tap-driven card morph, then bridge it to the SwiftUI overlay.
    /// Browse never drives this — only `canvasState.cardedNodeID` does. Tap →
    /// `cardedNodeID` set → the orb INFLATES into the card (its alpha cross-fades to
    /// the SwiftUI card face mid-morph). Tap-empty / X clears it → shrink. Tapping
    /// another orb reassigns it → the card hops (progress stays up → no teardown).
    private func updateCardPresentation() {
        let carded = canvasState?.cardedNodeID
        if carded != activeCardID {
            if let prev = activeCardID, let s = nodeSprites[prev] { s.alpha = 1 }
            // COMMIT / NEIGHBOR-HOP: dip the morph so it visibly re-lerps from the new
            // orb (every commit inflates the same way — no full-progress re-point pop),
            // and snapshot the camera glide toward the new node (pan only). DISMISS
            // (carded == nil) leaves cardProgress + camera alone.
            if let id = carded {
                cardProgress = min(cardProgress, cardHopDip)
                cardCamStart = model.camera.position
                cardCamTarget = nodeRestingPositions[id] ?? nodeSprites[id]?.position
                #if targetEnvironment(macCatalyst)
                // G4 — centre the card in the visible area: the camera stops half a floating Librarian to the right,
                // so the orb (and the card on it) lands mid-way across what's left of the Map.
                if let t = cardCamTarget, macCardOcclusion > 0 {
                    cardCamTarget = CGPoint(x: t.x + macCardOcclusion / 2 * model.camera.scale, y: t.y)
                }
                #endif
                coastVelocity = .zero   // cancel any pan-coast momentum in flight
            } else {
                cardCamStart = nil; cardCamTarget = nil
            }
            activeCardID = carded
        }
        let target: CGFloat = (carded != nil) ? 1 : 0
        #if targetEnvironment(macCatalyst) && (DEBUG || PERFLOG)
        MorphLog.frame(target: target, progress: cardProgress)
        #endif
        #if targetEnvironment(macCatalyst)
        // E fix-up 5 (L2) — the Mac's timing (MacCardMorph), on the wall clock; nil = the iPhone's per-frame step.
        let now = mapClockNow()   // 2d · 1.0 — the proof harness's synthetic time while it runs (else CACurrentMediaTime)
        let frameDt = cardLastStepTime > 0 ? min(max(now - cardLastStepTime, 0), 0.1) : 1.0 / 60
        cardLastStepTime = now
        cardProgress += (target - cardProgress) * (MacCardMorph.step(dt: frameDt) ?? cardMorphLerp)
        #else
        cardProgress += (target - cardProgress) * cardMorphLerp
        #endif
        #if targetEnvironment(macCatalyst)
        // Sweep 1 · N14 — G4's rule kept while the card is open: any change of the covered strip or the Map's size
        // re-centres it in what's visible (a 0.28 s glide; the morph's own glide then holds the new centre).
        if let id = activeCardID, carded == id, cardCamTarget != nil, let v = view {
            let key = SIMD3<Double>(Double(macCardOcclusion), Double(v.bounds.width), Double(v.bounds.height))
            if key != cardRecentreKey {
                if cardRecentreKey != nil, let base = nodeRestingPositions[id] ?? nodeSprites[id]?.position {
                    let dest = CGPoint(x: base.x + macCardOcclusion / 2 * model.camera.scale, y: base.y)
                    cardRecentre = (from: model.camera.position, to: dest, t0: now)
                    cardCamStart = dest; cardCamTarget = dest
                    restWakePending = true
                }
                cardRecentreKey = key
            }
        } else {
            cardRecentreKey = nil; cardRecentre = nil
        }
        #endif
        if target == 0 && cardProgress < 0.01 {
            cardProgress = 0
            if let prev = activeCardID, let s = nodeSprites[prev] { s.alpha = 1 }
            activeCardID = nil
        }
        // MORPH-INFLATE: fade the tapped orb out as the card face fades IN.
        if let id = activeCardID, let sprite = nodeSprites[id] {
            sprite.alpha = 1 - smoothstepClamp(cardFadeStart, cardFadeEnd, cardProgress)
        }
        // RECENTER on the SAME clock as the morph (pan only — never touch xScale).
        // The annulus (centered on camera.position) follows the glide, so the node
        // amplifies as it reaches center, then the card takes over.
        if let start = cardCamStart, let dest = cardCamTarget, activeCardID != nil {
            let e = cardProgress * cardProgress * (3 - 2 * cardProgress)   // smoothstep
            model.camera.position = CGPoint(x: start.x + (dest.x - start.x) * e,
                                          y: start.y + (dest.y - start.y) * e)
        }
        #if targetEnvironment(macCatalyst)
        if let r = cardRecentre, activeCardID != nil {
            let u = min(1, (now - r.t0) / 0.28), e = u * u * (3 - 2 * u)
            model.camera.position = CGPoint(x: r.from.x + (r.to.x - r.from.x) * e, y: r.from.y + (r.to.y - r.from.y) * e)
            if u >= 1 { cardRecentre = nil }
        }
        #endif
        syncFocalToCanvasState()
    }

    /// Bridge the presented card (`activeCardID` + `cardProgress`) to the SwiftUI
    /// overlay each frame. Card-driven now (was graze-driven): `currentFocalNodeID`
    /// stays a scene-internal ANNULUS CENTER and no longer reaches CanvasState here.
    private func syncFocalToCanvasState() {
        guard let view = self.view else { return }
        let isActive = canvasState?.cardedNodeID != nil
        let trackedID = activeCardID

        if let trackedID, let sprite = nodeSprites[trackedID] {
            let centerScene = sprite.position
            let centerView = model.camera.worldToView(centerScene)   // 2d · 1.3 — the model's projection
            let radiusScene = (nodeIntrinsicRadii[trackedID] ?? 30) * sprite.xScale
            let edgeView = model.camera.worldToView(CGPoint(x: centerScene.x + radiusScene, y: centerScene.y))
            let diameterView = abs(edgeView.x - centerView.x) * 2
            // Write synchronously so the SwiftUI overlay commits in the same
            // CATransaction as the SpriteKit render. Dispatching async here
            // adds a runloop hop, leaving the overlay one frame behind the
            // surrounding sprites and producing visible jitter when the
            // camera is moving (it follows focal during engagement).
            // SpriteKit calls update(_:) on the main thread, so assumeIsolated
            // is sound — the dispatch was only here for @MainActor isolation.
            MainActor.assumeIsolated {
                canvasState?.currentFocalNodeID = isActive ? trackedID : nil
                canvasState?.disengagingFocalNodeID = isActive ? nil : trackedID
                canvasState?.focalNodeScreenPosition = centerView
                canvasState?.focalNodeDiameter = diameterView
                canvasState?.focalNodeFinalDiameter = focalScreenDiameter(view)
                canvasState?.focalScaleProgress = cardProgress
                canvasState?.focalMorph = morphAmount(cardProgress)
                if let focalNode = currentNodes.first(where: { $0.id == trackedID }) {
                    canvasState?.focalNodeShadeHex = hexString(bubbleColor(for: focalNode))
                }
            }
            lastSyncedFocalID = trackedID
        } else if lastSyncedFocalID != nil {
            MainActor.assumeIsolated {
                canvasState?.currentFocalNodeID = nil
                canvasState?.disengagingFocalNodeID = nil
                canvasState?.focalScaleProgress = 0
                canvasState?.focalMorph = 0
            }
            lastSyncedFocalID = nil
        }
    }

    /// `#RRGGBB` for a UIColor (sRGB). Used to bridge the focal node's rendered
    /// shade to the SwiftUI bubble wash.
    private func hexString(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((max(0, min(1, r)) * 255).rounded()),
                      Int((max(0, min(1, g)) * 255).rounded()),
                      Int((max(0, min(1, b)) * 255).rounded()))
    }

    /// Fraction of the focal's growth held before it starts morphing to a card.
    private let morphStartProgress: CGFloat = 0.6

    /// MORPH-TO-CARD easing: the focal holds as a bubble until it's mostly grown
    /// (`morphStartProgress`), then eases into the card face over the top of the
    /// grow. Shared clock = `focalScaleProgress`, so it also runs backward on
    /// release (card → bubble → shrink).
    private func morphAmount(_ p: CGFloat) -> CGFloat {
        guard p > morphStartProgress else { return 0 }
        let x = min(1, (p - morphStartProgress) / (1 - morphStartProgress))
        return x * x * (3 - 2 * x)   // smoothstep
    }

    /// The ONE CLOCK for focal presentation: how far `nodeID` has grown between
    /// its resting scale and full focal scale, clamped 0…1. Slaves the overlay
    /// text opacity (and, later, the morph) to the actual sprite scale, so a
    /// fast graze that never fully grows never lets text linger, and release
    /// fades it in lockstep with the shrink.
    private func focalScaleProgress(for nodeID: String, isActive: Bool) -> CGFloat {
        guard let sprite = nodeSprites[nodeID], let view = self.view else {
            return isActive ? 1 : 0
        }
        let intrinsic = max(nodeIntrinsicRadii[nodeID] ?? 30, 0.001)
        let restingScale = nodeRestingScales[nodeID] ?? 1.0
        let fullFocalWorldRadius = (focalScreenDiameter(view) / 2) * model.camera.scale
        let fullFocalScale = fullFocalWorldRadius / intrinsic
        let denom = fullFocalScale - restingScale
        guard denom > 0.0001 else { return isActive ? 1 : 0 }
        return min(1, max(0, (sprite.xScale - restingScale) / denom))
    }

    /// SB139 ws-canvas-visual-model — bridge bag centroids to
    /// `canvasState.clusterCentroidScreenPositions` each frame so the
    /// SwiftUI `clusterLabelOverlay` can render frosted `.ultraThinMaterial`
    /// pills at constant pixel size on top of the SpriteKitView.
    ///
    /// Pipeline each frame:
    /// 1. Refresh `nodeIDToPersistentClusterID` if the substrate service
    ///    generation has advanced (cheap cached lookup otherwise).
    /// 2. Walk member sprites to accumulate per-cluster centroids in
    ///    world coords.
    /// 3. Convert each centroid to view (screen) coords via
    ///    `view.convert(_:from: self)` so SwiftUI can position without
    ///    knowing the SK camera transform.
    /// 4. Write to canvasState; remove entries for pids that dropped out
    ///    of the live fit since the last frame.
    ///
    /// Declutter, declutter-priority (member count), and label text
    /// lookup all happen in the SwiftUI overlay — `clusterLabelOverlay`
    /// in CanvasView. Reading the registry there keeps the live
    /// observable trigger flowing (rename + clear hit the registry and
    /// the SwiftUI side picks it up via @Observable).
    ///
    /// Tradeoffs vs an all-SK render path (the prior attempt):
    /// - SwiftUI overlay sits above SpriteKitView, so labels render
    ///   above strands (SK z=500) too — partial z-order regression vs
    ///   the requested middle-band placement (above dots, below focal +
    ///   strands). Required because `.ultraThinMaterial` is not raw-SK
    ///   reproducible.
    /// - SwiftUI's render pass runs before the embedded SKView's pass
    ///   in the display cycle, so during fast pan/zoom the overlay
    ///   reads a 1-frame-stale centroid — visible as a brief trail.
    ///
    /// Centroid scan is sub-ms even at ~200 sprites.
    private func syncClusterCentroidsToCanvasState() {
        guard let view = self.view else { return }
        // SpriteKit invokes update(_:) on the main thread, so the
        // @MainActor singletons + canvasState are safe under assumeIsolated.
        MainActor.assumeIsolated {
            let service = SubstrateLayoutService.shared
            let currentGeneration = service.generation
            if currentGeneration != lastSeenSubstrateGeneration {
                lastSeenSubstrateGeneration = currentGeneration
                rebuildNodeIDToPersistentClusterIDMap(from: service)
            }

            guard !nodeIDToPersistentClusterID.isEmpty else {
                if !lastWrittenCentroidPids.isEmpty {
                    canvasState?.clusterCentroidScreenPositions = [:]
                    lastWrittenCentroidPids.removeAll()
                }
                return
            }

            // Accumulate sprite positions per persistent cluster UUID.
            var sums: [UUID: CGPoint] = [:]
            var counts: [UUID: Int] = [:]
            for (nodeID, pid) in nodeIDToPersistentClusterID {
                guard let sprite = nodeSprites[nodeID] else { continue }
                let p = sprite.position
                let prior = sums[pid] ?? .zero
                sums[pid] = CGPoint(x: prior.x + p.x, y: prior.y + p.y)
                counts[pid, default: 0] += 1
            }

            var screenPositions: [UUID: CGPoint] = [:]
            screenPositions.reserveCapacity(sums.count)
            var activePids = Set<UUID>()
            activePids.reserveCapacity(sums.count)
            for (pid, sum) in sums {
                let count = CGFloat(counts[pid] ?? 1)
                let worldCentroid = CGPoint(x: sum.x / count, y: sum.y / count)
                let viewCentroid = model.camera.worldToView(worldCentroid)   // 2d · 1.3
                screenPositions[pid] = viewCentroid
                activePids.insert(pid)
            }

            canvasState?.clusterCentroidScreenPositions = screenPositions
            lastWrittenCentroidPids = activePids
        }
    }

    /// Tag-anchored Map — bridge each territory label's screen-space centroid to
    /// `canvasState.territoryLabels` every frame so the SwiftUI overlay can draw
    /// real `.ultraThinMaterial` glass pills above the SpriteKitView. Centroid is
    /// the mean of the territory members' LIVE sprite positions (so the pill
    /// rides with its nodes through pan/zoom/engagement), projected via
    /// `view.convert(_:from:)`. Empty data clears the overlay once.
    private func syncTerritoryLabelsToCanvasState(currentTime: TimeInterval, previousTime: TimeInterval) {
        regionLabelsFading = false   // R1 — set again below while any pill is still easing
        guard let view = self.view else { return }
        #if DEBUG
        if swatchFramed || inkTourActive { model.setLabels([]) }   // pro-build `-MapSwatch` / 1.1-A `-InkStillTour`: no pills
        #endif
        // Local type (function body, not the closure) so it's capturable below.
        struct RegionCandidate {
            let key: String
            let name: String
            let colorHex: String
            let screen: CGPoint
            let box: CGRect
        }
        MainActor.assumeIsolated {
            guard !territoryLabelData.isEmpty else {
                if !lastTerritoryLabelsEmpty {
                    canvasState?.territoryLabels = []
                    lastTerritoryLabelsEmpty = true
                }
                // C4: an empty set clears the fade + incumbency state too.
                regionLabelDeclutterAlpha.removeAll()
                regionLabelPlacedLastFrame.removeAll()
                return
            }
            lastTerritoryLabelsEmpty = false

            // Region-label zoom fade — macro complement of the per-orb title LOD, at
            // T's device-dialed + accepted literals (ws-map-labels 2026-07-29; baked in
            // RegionLabelTuning, tuner deleted). xScale small = zoomed IN → floored;
            // large = zoomed OUT → full; smoothstep across the (end, start) band. Text
            // lands on a LOW FLOOR (region name stays faintly present); as the pill
            // nears the floor its MATERIAL drops out (below) leaving only faint text.
            // One value per frame (cameraScale is global) → no per-label cost.
            // (The engagement-coupled driver from f525711 was removed at bake — inert at
            // the accepted literals; see the RegionLabelTuning note in CanvasView.)
            let regionScale = model.camera.scale
            let regionRaw = smoothstepClamp(RegionLabelTuning.fadeBandEnd,
                                            RegionLabelTuning.fadeBandStart, regionScale)
            let regionFloor = RegionLabelTuning.alphaFloor
            let regionLodAlpha = regionFloor + (1 - regionFloor) * regionRaw
            let regionMatDrop = RegionLabelTuning.materialDropThreshold
            let regionMaterialAlpha = smoothstepClamp(regionMatDrop,
                                                      min(regionMatDrop + 0.2, 1.0), regionRaw)
            // ── PASS 0 — project each label's LIVE centroid to screen and compute its RAW pill box.
            // Stable order = territoryLabelData order (set once via setTerritoryLabels, never rebuilt
            // per frame) → incumbency is meaningful downstream.
            // Labels with no live members are skipped, exactly as before.
            var candidates: [RegionCandidate] = []
            candidates.reserveCapacity(territoryLabelData.count)
            for label in territoryLabelData {
                var sum = CGPoint.zero
                var n: CGFloat = 0
                for id in label.memberIDs {
                    guard let sprite = nodeSprites[id] else { continue }
                    sum.x += sprite.position.x
                    sum.y += sprite.position.y
                    n += 1
                }
                guard n > 0 else { continue }
                let world = CGPoint(x: sum.x / n, y: sum.y / n)
                // The label sits ON its members' live centroid, projected once. (The DEBUG
                // repel-from-orbs + tether solver that used to displace this was REMOVED 2026-09-13:
                // it kept a PERSISTENT screen-space position and eased toward the target by a damped
                // step, so every pan left the label trailing its orbs for several frames — that was
                // the "swim". Its on-orb-collision job is now done by the zoom fade: labels vanish
                // before orbs are big enough to sit under them. See ws-ios-polish.)
                let screen = model.camera.worldToView(world)   // 2d · 1.3 — the model's projection
                candidates.append(RegionCandidate(
                    key: label.key, name: label.name, colorHex: label.colorHex,
                    screen: screen,
                    box: RegionLabelPillMetrics.box(charCount: label.name.count, center: screen)))
            }

            // ── DECLUTTER (moved from SwiftUI; runs AFTER the sep solver, on LIVE boxes) ──
            // C1 edge fade replaces the old hard `intersects(bounds)` cull; C2 is a two-pass
            // hysteresis overlap so a threshold-straddling pair stops fluttering.
            let viewBounds = view.bounds
            let M = regionLabelEdgeMargin
            let expanded = viewBounds.insetBy(dx: -M, dy: -M)
            // The gap widens haloPlace OUTWARD from the fixed keep inset (it used to shrink haloKeep
            // toward 0, which saturated the whole dial at halo=6 — see the note on the property).
            let haloKeep = RegionLabelPillMetrics.halo
            let haloPlace = haloKeep + max(0, regionLabelHysteresisGap)

            var placedBoxes: [CGRect] = []
            placedBoxes.reserveCapacity(candidates.count)
            var placedKeys = Set<String>()
            placedKeys.reserveCapacity(candidates.count)
            // Claim a slot if, padded by the applicable halo, the box clears everything already
            // claimed. Beyond the edge-fade margin it's never a candidate (target alpha 0). The
            // claimed box is stored padded by its OWN halo, so incumbent↔incumbent clearance is
            // 2·haloKeep while a newcomer must clear haloKeep+gap → keeping is cheaper than winning.
            func tryPlace(_ c: RegionCandidate, halo: CGFloat) {
                guard c.box.intersects(expanded) else { return }
                let padded = c.box.insetBy(dx: -halo, dy: -halo)
                if placedBoxes.contains(where: { $0.intersects(padded) }) { return }
                placedBoxes.append(padded)
                placedKeys.insert(c.key)
            }
            // Pass 1: incumbents (placed last frame) first, in stable order, with the smaller haloKeep.
            for c in candidates where regionLabelPlacedLastFrame.contains(c.key) {
                tryPlace(c, halo: haloKeep)
            }
            // Pass 2: everyone else, in stable order, with the larger haloPlace, against pass-1's claims.
            for c in candidates where !regionLabelPlacedLastFrame.contains(c.key) {
                tryPlace(c, halo: haloPlace)
            }

            // ── C3 EASE + C1 edge alpha + C5 emit. dt = the scene's frame delta: `previousTime` is the previous
            // frame's update time, captured before update() moved lastUpdateTime on (G3: this runs at the frame's end).
            // Clamped so a stale first frame can't produce a giant step.
            let dt = min(max(currentTime - previousTime, 0), 0.1)
            let fadeStep = CGFloat(dt / max(regionLabelFadeDuration, 0.001))   // full 0→1 fade in `duration` s
            var out: [CanvasState.TerritoryLabelInfo] = []
            out.reserveCapacity(candidates.count)
            for c in candidates {
                let placed = placedKeys.contains(c.key)
                let d = rectGap(from: c.box, to: viewBounds)      // 0 on screen, → M as the box leaves
                let edgeAlpha = 1 - smoothstepClamp(0, M, d)
                let target: CGFloat = placed ? edgeAlpha : 0
                var a = regionLabelDeclutterAlpha[c.key] ?? 0     // new key → fade IN from 0, never pop
                if target > a { a = min(target, a + fadeStep) }
                else if target < a { a = max(target, a - fadeStep) }
                if a != target { regionLabelsFading = true }   // R1 — a pause would freeze it half-faded
                regionLabelDeclutterAlpha[c.key] = a
                // C5: omit from the bridged array only ONCE the ease actually reached ~0 — never as a
                // shortcut for target==0, or a fading-out label would vanish instead of being seen out.
                guard a > 0.001 else { continue }
                out.append(CanvasState.TerritoryLabelInfo(
                    key: c.key,
                    name: c.name,
                    colorHex: c.colorHex,
                    screenPosition: c.screen,
                    lodAlpha: regionLodAlpha,
                    materialAlpha: regionMaterialAlpha,
                    declutterAlpha: a
                ))
            }
            // C4: prune keys no longer in territoryLabelData (setTerritoryLabels also clears on
            // rebuild; this keeps the dict size == live label count — the verify step checks it).
            let liveKeys = Set(territoryLabelData.map { $0.key })
            regionLabelDeclutterAlpha = regionLabelDeclutterAlpha.filter { liveKeys.contains($0.key) }
            regionLabelPlacedLastFrame = placedKeys
            canvasState?.territoryLabels = out
        }
    }

    /// Rebuilds the nodeID → persistent-cluster-UUID lookup from the
    /// substrate service's current fitted model + persistent ID array.
    /// Empties the lookup when no model is loaded, when clustering hasn't
    /// run, or when the two arrays are unaligned (defensive — the service
    /// guarantees alignment but we're index-matching so a mismatch should
    /// degrade to "no labels" rather than crash).
    ///
    /// Caller responsibility: invoke only from a MainActor-isolated
    /// context — `service`'s fittedModel / persistentClusterIDs reads
    /// require it.
    private func rebuildNodeIDToPersistentClusterIDMap(from service: SubstrateLayoutService) {
        guard let model = service.fittedModel,
              let pids = service.persistentClusterIDs,
              model.trainingPoints.count == pids.count else {
            nodeIDToPersistentClusterID = [:]
            return
        }
        var out: [String: UUID] = [:]
        out.reserveCapacity(pids.count)
        for (i, point) in model.trainingPoints.enumerated() {
            if let pid = pids[i] {
                out[point.nodeID] = pid
            }
        }
        nodeIDToPersistentClusterID = out
    }



    // MARK: - Strand ring targets  ·  ⚠️ DORMANT (retired 2026-07-06)
    //
    // Strands are RETIRED from engagement. `recomputeStrandTargets` is neutered
    // to always clear `strandTargets` (and undo any dim / z-lift), so every
    // downstream `strandTargets`-guarded path (Phase 1 ring override, Phase 1.1
    // scale override, Phase 1.5 inclusion, dimming) is inert. The successor is
    // TETHERS-ON-TAP. The mechanism below (ringSlots, dimming, z-lift, radius)
    // is preserved DORMANT for reference / possible revival — reversible by
    // restoring `recomputeStrandTargets`'s original body (see git history).

    /// Default ring-radius multiplier applied to focal's steady-state world
    /// radius. Tunable from inspect view via `strand.ringRadiusMultiplier`.
    private static let defaultStrandRingRadiusMultiplier: CGFloat = 1.6

    private var strandRingRadiusMultiplier: CGFloat {
        let v = UserDefaults.standard.double(forKey: StrandService.ringRadiusMultiplierKey)
        return v > 0 ? CGFloat(v) : Self.defaultStrandRingRadiusMultiplier
    }

    /// World-space ring radius around `focalID`. Targets the focal's
    /// **steady-state** rendered radius (post-sigmoid) × multiplier — using
    /// the live sprite frame would chase a moving target during the
    /// engaging→engaged lerp and produce a ring that drifts outward as the
    /// focal scales up. Mirrors the sigmoid target math used by the engaged
    /// target loop so geometry stays consistent.
    private func strandRingRadius(focalID: String, screenWidth: CGFloat) -> CGFloat {
        let cameraScale = model.camera.scale
        let steadyStateFocalWorldRadius = focalScreenFraction * screenWidth * cameraScale / 2
        return steadyStateFocalWorldRadius * strandRingRadiusMultiplier
    }

    /// Compute strand-ring target positions for the given focal and store
    /// them in `strandTargets`. Flag-off or no-qualifying-neighbors clears
    /// the dict (a sparse or empty ring is valid output). Called from the
    /// engaged-state branch when focal changes — single source of trigger.
    private func recomputeStrandTargets(focalID: String, screenWidth: CGFloat) {
        // DORMANT — strands retired (see section banner). No ring is ever built:
        // clear targets and undo any lingering dim / z-lift so engagement runs
        // with the crowd solid and undimmed. Successor: tethers-on-tap.
        strandTargets.removeAll()
        clearStrandDimming()
        restoreStrandZPositions()
    }

    /// Saves the current zPosition of each strand neighbor, then lifts them to
    /// `strandZPosition` so they render above any dimmed corpus sibling that
    /// happens to land near the ring. Focal still sits above strands.
    /// Idempotent — re-running after a focal switch restores the previous
    /// strands first and then lifts the new set.
    private func liftStrandZPositions() {
        // Restore zPositions for sprites that are no longer strands.
        let currentStrandIDs = Set(strandTargets.keys)
        for (id, z) in savedStrandZPositions where !currentStrandIDs.contains(id) {
            if let sprite = nodeSprites[id] { sprite.zPosition = z }
            savedStrandZPositions.removeValue(forKey: id)
        }
        // Lift current strands (only if not already lifted).
        for id in currentStrandIDs {
            guard let sprite = nodeSprites[id] else { continue }
            if savedStrandZPositions[id] == nil {
                savedStrandZPositions[id] = sprite.zPosition
            }
            sprite.zPosition = Self.strandZPosition
        }
    }

    /// Restores every lifted strand sprite to its pre-engagement zPosition.
    private func restoreStrandZPositions() {
        for (id, z) in savedStrandZPositions {
            if let sprite = nodeSprites[id] { sprite.zPosition = z }
        }
        savedStrandZPositions.removeAll()
    }

    /// Fades every non-focal, non-strand sprite to `StrandService.dimAlpha` via
    /// SKAction so the ring stands out. Double-guarded against the focal: both
    /// the engagement-state focal (`focalID` arg) and `focalShaderID` are
    /// excluded, in case they momentarily disagree mid-transition. No-op when
    /// `strandTargets` is empty (sparse-ring or flag-off).
    private func applyStrandDimming(focalID: String) {
        guard !strandTargets.isEmpty else {
            clearStrandDimming()
            restoreStrandZPositions()
            return
        }
        let dimAlpha = StrandService.dimAlpha
        let duration = Self.strandDimDuration
        let key = Self.strandDimActionKey

        var newDimmed: Set<String> = []
        for (nodeID, sprite) in nodeSprites {
            if nodeID == focalID { continue }
            if nodeID == focalShaderID { continue }
            if strandTargets[nodeID] != nil { continue }
            newDimmed.insert(nodeID)
            sprite.removeAction(forKey: key)
            sprite.run(SKAction.fadeAlpha(to: dimAlpha, duration: duration), withKey: key)
        }

        // Restore any sprite that was previously dimmed but is no longer in the
        // dim set (e.g., became a strand neighbor after a focal switch).
        for staleID in dimmedSpriteIDs.subtracting(newDimmed) {
            guard let sprite = nodeSprites[staleID] else { continue }
            sprite.removeAction(forKey: key)
            sprite.run(SKAction.fadeAlpha(to: 1.0, duration: duration), withKey: key)
        }

        dimmedSpriteIDs = newDimmed
    }

    /// Fades every dimmed sprite back to full opacity. Called at engagement
    /// teardown (disengage / touch-cancelled).
    private func clearStrandDimming() {
        guard !dimmedSpriteIDs.isEmpty else { return }
        let duration = Self.strandDimDuration
        let key = Self.strandDimActionKey
        for nodeID in dimmedSpriteIDs {
            guard let sprite = nodeSprites[nodeID] else { continue }
            sprite.removeAction(forKey: key)
            sprite.run(SKAction.fadeAlpha(to: 1.0, duration: duration), withKey: key)
        }
        dimmedSpriteIDs.removeAll()
    }

    // MARK: - Debug controls (called from external UI)

    func setShaderRotationSpeed(_ speed: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_rotation_speed" })?.floatValue = speed
    }

    func setShaderColorIntensity(_ intensity: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_color_intensity" })?.floatValue = intensity
    }

    func setShaderCenterOffset(_ offset: CGPoint) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_center_offset" })?.vectorFloat2Value = vector_float2(Float(offset.x), Float(offset.y))
    }

    // MARK: - Inner glow debug controls

    func setGlowReach(_ reach: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_glow_reach" })?.floatValue = reach
    }

    func setGlowIntensity(_ intensity: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_glow_intensity" })?.floatValue = intensity
    }

    func setGlowFalloff(_ falloff: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_glow_falloff" })?.floatValue = falloff
    }

    func setGlowTint(_ tint: vector_float3) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_glow_tint" })?.vectorFloat3Value = tint
    }

    // MARK: - Chromatic aberration debug controls

    func setChromaticAberrationScale(_ scale: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_aberration_scale" })?.floatValue = scale
    }

    func setChromaticAberrationVelocityMult(_ mult: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_aberration_velocity_mult" })?.floatValue = mult
    }

    func setChromaticAberrationDecay(_ decay: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_aberration_decay" })?.floatValue = decay
    }

    func setChromaticAberrationMax(_ max: Float) {
        nodeFillShader.uniforms.first(where: { $0.name == "u_aberration_max" })?.floatValue = max
    }

    // MARK: - Honeycomb helpers


    // MARK: - Node sprites

    private func addNodeSprite(_ node: Node, isNew: Bool, spawnPoint: CGPoint? = nil, stagger: TimeInterval = 0) {
        // Use computed radius from LayoutService, fallback to old formula if not available
        // 2d · 1.2 — the staged library holds it (`stagedLibrary`: the layout's radius, else `bubbleRadius`)
        let radius = nodeIntrinsicRadii[node.id] ?? bubbleRadius(for: node)
        let shape = makeShape(
            radius: radius,
            fillColor: bubbleColor(for: node),
            isMeta: node.isMeta,
            nodeID: node.id
        )
        shape.name = "node:\(node.id)"

        // Cache neighborhoodID and radius
        shape.userData = NSMutableDictionary()
        shape.userData?["neighborhoodID"] = neighborhoodCache?.neighborhoodID(forNodeID: node.id)
        shape.userData?["radius"] = radius

        let displayText = node.title.isEmpty ? (node.untitledDisplayText ?? "") : node.title
        let labelSprite = makeTitleSprite(text: displayText, radius: radius, fillColor: bubbleColor(for: node),
                                          nodeID: node.id, isMeta: node.isMeta)
        shape.addChild(labelSprite)

        if node.isMeta {
            let spark = SKLabelNode(text: "✦")
            spark.fontSize = 10
            spark.fontColor = UIColor.white.withAlphaComponent(0.6)
            spark.verticalAlignmentMode = .center
            spark.horizontalAlignmentMode = .center
            spark.position = .zero
            spark.zPosition = 3
            shape.addChild(spark)
        }

        shape.physicsBody = Self.configuredOrbBody(radius: radius)

        // Position: stored layout or random near center
        let finalPosition = storedPosition(for: node.id)

        if let spawn = spawnPoint {
            // Drill-down expansion: spawn at Über-node position, animate to radial layout
            shape.position = spawn
            addChild(shape)
            nodeSprites[node.id] = shape

            let move = SKAction.move(to: finalPosition, duration: 0.35)
            move.timingMode = .easeOut
            let wait = SKAction.wait(forDuration: stagger)
            shape.run(.sequence([wait, move]))
        } else if isNew {
            // Drop-in from above, then ripple + haptic
            shape.position = CGPoint(x: finalPosition.x, y: finalPosition.y + 60)
            addChild(shape)
            nodeSprites[node.id] = shape

            let drop = SKAction.move(to: finalPosition, duration: 0.45)
            drop.timingMode = .easeOut
            shape.run(drop)

            playRipple(at: finalPosition, radius: radius)
            #if DEBUG
            MapProofClock.note("dropIn", node.id, 1)   // 2d · 1.0 — the replay logs each haptic
            #endif
            DispatchQueue.main.async {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }

            // Gentle random drift impulse
            let dx = CGFloat.random(in: -20...20)
            let dy = CGFloat.random(in: -20...20)
            shape.physicsBody?.applyImpulse(CGVector(dx: dx, dy: dy))
        } else {
            shape.position = finalPosition
            addChild(shape)
            nodeSprites[node.id] = shape
        }

        // Add newcomer halo for new nodes
        if isNew && enableNewcomerHalo {
            addNewcomerHalo(to: shape, radius: radius)
        }
    }

    private func updateNodeSprite(_ node: Node) {
        guard let shape = nodeSprites[node.id] else { return }
        // Re-color the sprite orb's fill attribute (opaque re-color — no light
        // dilution here, matching the prior behavior).
        let fill = bubbleColor(for: node).withAlphaComponent(node.isMeta ? 0.55 : 1.0)
        if let s = shape as? SKSpriteNode {
            s.setValue(SKAttributeValue(vectorFloat4: Self.rgbaVec(fill)), forAttribute: "a_node_color")
        }

        // Update cached neighborhoodID
        if shape.userData == nil {
            shape.userData = NSMutableDictionary()
        }
        shape.userData?["neighborhoodID"] = neighborhoodCache?.neighborhoodID(forNodeID: node.id)

        // Title label update — rebuild the glyph container if the title changed, so the
        // edited title re-wraps in glyph-space.
        if let titleNode = shape.children.first(where: { $0.name == "titleLabel" }),
           let oldTitle = titleNode.userData?["fullTitle"] as? String {
            let displayText = node.title.isEmpty ? (node.untitledDisplayText ?? "") : node.title
            if oldTitle != displayText {
                titleNode.removeFromParent()
                let radius = nodeIntrinsicRadii[node.id] ?? bubbleRadius(for: node)
                shape.addChild(makeTitleSprite(text: displayText, radius: radius,
                                               fillColor: bubbleColor(for: node), nodeID: node.id, isMeta: node.isMeta))
            }
        }
    }

    /// Animate sprite to target position and radius if they have changed.
    private func animateSpriteIfNeeded(nodeID: String) {
        guard let sprite = nodeSprites[nodeID] else { return }
        let targetPosition = storedPosition(for: nodeID)

        // ★ Animate a move ONLY when the LAYOUT actually moved this node — its RESTING TARGET changed
        // since the last sync — NOT when the sprite merely sits away from rest. The viewport annulus
        // deliberately holds band orbs off their resting home (`applyBandRelaxation`), so measuring
        // the LIVE sprite position against the target reported "out of place" for every band orb on
        // every `syncNodes`, easing it back to rest over 1.5s while the band loop pulled it out again
        // — the "pucker" T saw on Analyze (and, before it became colour-only, on an appearance flip).
        // A held sprite is exactly where the annulus wants it; it is not out of place. `syncNodes`
        // sets `positionMap` (the new target) BEFORE this loop and calls `captureRestingState` (which
        // overwrites `nodeRestingPositions`) AFTER it, so here `nodeRestingPositions[nodeID]` still
        // holds the PREVIOUS target — compare the two. Unchanged ⇒ the band loop already governs this
        // sprite; leave it alone. This protects every `syncScene` caller, not just Analyze.
        let previousResting = nodeRestingPositions[nodeID]
        let rdx = (previousResting?.x ?? targetPosition.x) - targetPosition.x
        let rdy = (previousResting?.y ?? targetPosition.y) - targetPosition.y
        let restingMoved = previousResting == nil || sqrt(rdx * rdx + rdy * rdy) > 5  // 5pt tolerance

        // Check if radius has changed
        var radiusChanged = false
        var newRadius: CGFloat = 30  // default
        if let radius = nodeRadii[nodeID] {
            newRadius = radius
            if let oldRadius = sprite.userData?["radius"] as? CGFloat {
                radiusChanged = abs(radius - oldRadius) > 0.5
            } else {
                radiusChanged = true  // First time setting radius
            }
        }

        guard restingMoved || radiusChanged else { return }

        // Animate position if the resting target moved.
        if restingMoved {
            let move = SKAction.move(to: targetPosition, duration: 1.5)
            move.timingMode = .easeOut
            sprite.run(move, withKey: "algorithmicLayout")
        }

        // Animate radius if changed
        if radiusChanged {
            let oldRadius = (sprite.userData?["radius"] as? CGFloat) ?? 30.0
            let scaleRatio = newRadius / oldRadius

            let scaleAction = SKAction.scale(to: scaleRatio, duration: 1.5)
            scaleAction.timingMode = .easeOut
            sprite.run(scaleAction, withKey: "scaleAnimation")

            // Update physics body to match new radius
            sprite.physicsBody = SKPhysicsBody(circleOfRadius: newRadius)
            sprite.physicsBody?.linearDamping = 0.6
            sprite.physicsBody?.angularDamping = 0.8
            sprite.physicsBody?.friction = 0.1
            sprite.physicsBody?.restitution = 0.25
            sprite.physicsBody?.mass = CGFloat(max(0.5, Float(newRadius / 30)))
            sprite.physicsBody?.allowsRotation = false
            sprite.physicsBody?.isDynamic = false

            // Cache new radius
            if sprite.userData == nil {
                sprite.userData = NSMutableDictionary()
            }
            sprite.userData?["radius"] = newRadius
        }
    }

    /// Add newcomer halo to a sprite.
    private func addNewcomerHalo(to sprite: SKNode, radius: CGFloat) {
        let haloRadius = radius + 12
        let halo = SKShapeNode(circleOfRadius: haloRadius)
        halo.strokeColor = UIColor.white.withAlphaComponent(0.5)
        halo.fillColor = .clear
        halo.lineWidth = 2
        halo.zPosition = -0.5
        halo.name = "newcomerHalo"

        // Store creation timestamp
        if sprite.userData == nil {
            sprite.userData = NSMutableDictionary()
        }
        sprite.userData?["haloCreatedAt"] = mapClockNow()   // 2d · 1.0 — the frame clock (synthetic under the proof harness)

        sprite.addChild(halo)
        print("[Halo] Newcomer halo spawned for node \(sprite.name ?? "unknown")")
    }

    /// Update newcomer halo opacity based on elapsed time.
    private func updateNewcomerHalos(currentTime: TimeInterval) {
        for (_, sprite) in nodeSprites {
            guard let halo = sprite.children.first(where: { $0.name == "newcomerHalo" }) as? SKShapeNode,
                  let createdAt = sprite.userData?["haloCreatedAt"] as? TimeInterval else {
                continue
            }

            let elapsed = currentTime - createdAt
            let progress = min(elapsed / haloFadeDuration, 1.0)

            if progress >= 1.0 {
                // Halo expired — remove it
                halo.removeFromParent()
                sprite.userData?["haloCreatedAt"] = nil
                print("[Halo] Newcomer halo expired for node \(sprite.name ?? "unknown")")
            } else {
                // Decay opacity from 0.5 to 0.0
                let opacity = 0.5 * (1.0 - progress)
                halo.strokeColor = UIColor.white.withAlphaComponent(opacity)
                // Brief AY — a newcomer halo fades over 5 MINUTES; that must NOT hold the map at 120 fps
                // (it fades imperceptibly at any rate). It renders fine at the idle rate.
            }
        }
    }

    // MARK: - Über-node sprites

    /// Drill into an Über-node: remove it and spread child nodes outward.
    private func drillIntoUberNode(clusterID: String) {
        guard let uberShape = uberNodeSprites[clusterID],
              let name = uberShape.name,
              name.hasPrefix("uber:") else { return }

        // Find the cluster to get child node IDs
        // We need access to the cluster data - store it in userData
        guard let childNodeIDs = uberShape.userData?["childNodeIDs"] as? [String] else { return }

        let uberPosition = uberShape.position

        // Remove Über-node sprite with fade-out animation
        let fadeOut = SKAction.fadeAlpha(to: 0, duration: 0.25)
        let remove = SKAction.removeFromParent()
        uberShape.run(.sequence([fadeOut, remove]))
        uberNodeSprites.removeValue(forKey: clusterID)

        // Spread child nodes outward from Über-node position
        for childID in childNodeIDs {
            guard let childShape = nodeSprites[childID] else { continue }

            // Calculate direction from Über-node to child
            let dx = childShape.position.x - uberPosition.x
            let dy = childShape.position.y - uberPosition.y
            let distance = hypot(dx, dy)

            // Normalize and apply outward impulse
            if distance > 0 {
                let impulseStrength: CGFloat = 80
                let impulseDx = (dx / distance) * impulseStrength
                let impulseDy = (dy / distance) * impulseStrength
                childShape.physicsBody?.applyImpulse(CGVector(dx: impulseDx, dy: impulseDy))
            } else {
                // If child is exactly at Über-node position, push in random direction
                let randomAngle = CGFloat.random(in: 0...(2 * .pi))
                let impulseStrength: CGFloat = 80
                childShape.physicsBody?.applyImpulse(CGVector(
                    dx: cos(randomAngle) * impulseStrength,
                    dy: sin(randomAngle) * impulseStrength
                ))
            }
        }

        // Play expansion ripple at Über-node position
        playRipple(at: uberPosition, radius: uberShape.frame.width / 2)

        // Haptic feedback
        DispatchQueue.main.async {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func addUberNodeSprite(_ cluster: UberNodeCluster, childNodes: [Node]) {
        let childCount = cluster.childNodeIDs.count
        let radius = uberNodeRadius(for: childCount)
        let colors = sampleChildColors(cluster: cluster, childNodes: childNodes)

        let shape = makeUberNodeShape(
            radius: radius,
            colors: colors,
            clusterID: cluster.id
        )
        shape.name = "uber:\(cluster.id)"
        shape.userData = ["childNodeIDs": cluster.childNodeIDs]

        // Title label (cluster title, e.g., "Work (12)")
        let titleLabel = SKLabelNode()
        titleLabel.attributedText = NSAttributedString(
            string: cluster.title,
            attributes: [
                // Mac D0.5 (T N2) — Map text follows the app font (Appearance → Font), not a fixed serif.
                .font: (EntryBodyFont(rawValue: UserDefaults.standard.string(forKey: EntryBodyFont.defaultStorageKey) ?? "")
                        ?? .fallback).uiFont(size: 11, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.85),
            ]
        )
        titleLabel.verticalAlignmentMode = .center
        titleLabel.horizontalAlignmentMode = .center
        titleLabel.position = .zero
        titleLabel.zPosition = 2
        titleLabel.name = "titleLabel"
        titleLabel.userData = ["fullTitle": cluster.title]
        shape.addChild(titleLabel)

        // Physics body (heavier than regular nodes)
        let body = SKPhysicsBody(circleOfRadius: radius)
        body.linearDamping = 0.7  // Slightly higher damping (slower drift)
        body.angularDamping = 0.8
        body.friction = 0.1
        body.restitution = 0.25
        body.mass = CGFloat(max(1.0, Float(radius / 20)))  // Heavier
        body.allowsRotation = false
        body.isDynamic = false  // Resting state: no continuous physics
        shape.physicsBody = body

        // Position: random near center (no stored layout for Über-nodes yet)
        let finalPosition = CGPoint(
            x: CGFloat.random(in: -80...80),
            y: CGFloat.random(in: -80...80)
        )
        shape.position = finalPosition

        // Disable cluster bubble rendering (keep data structure for honeycomb)
        // addChild(shape)
        uberNodeSprites[cluster.id] = shape

        // Slower breathing animation (disabled since sprite not added to scene)
    }

    private func updateUberNodeSprite(_ cluster: UberNodeCluster, childNodes: [Node]) {
        guard let shape = uberNodeSprites[cluster.id] else { return }
        // Update title if cluster membership changed
        if let label = shape.children.first(where: { $0.name == "titleLabel" }) as? SKLabelNode {
            label.text = cluster.title
            label.userData = ["fullTitle": cluster.title]
        }
    }

    /// Calculate Über-node radius based on child count.
    /// Base radius 40pt, +2pt per child, max 80pt.
    private func uberNodeRadius(for childCount: Int) -> CGFloat {
        let extra = CGFloat(max(0, childCount - 2)) * 2.0
        return min(40.0 + extra, 80.0)
    }

    /// Sample top 3 dominant colors from child nodes' primary tags.
    private func sampleChildColors(cluster: UberNodeCluster, childNodes: [Node]) -> [UIColor] {
        let children = childNodes.filter { cluster.childNodeIDs.contains($0.id) }
        var colorCounts: [UIColor: Int] = [:]

        for child in children {
            if let tag = child.tags.first, let color = tagColors[tag] {
                colorCounts[color, default: 0] += 1
            }
        }

        // Sort by frequency, take top 3
        let topColors = colorCounts.sorted { $0.value > $1.value }
            .prefix(3)
            .map { $0.key }

        // Fallback to neutral if no colors found
        if topColors.isEmpty {
            return [UIColor(red: 0.556, green: 0.556, blue: 0.576, alpha: 1.0)]
        }

        return Array(topColors)
    }

    // MARK: - Landing ripple

    private func playRipple(at position: CGPoint, radius: CGFloat) {
        let ripple = SKShapeNode(circleOfRadius: 1)
        ripple.position = position
        ripple.strokeColor = UIColor.white.withAlphaComponent(0.45)
        ripple.fillColor = .clear
        ripple.lineWidth = 2
        ripple.zPosition = -1
        addChild(ripple)

        let expand = SKAction.customAction(withDuration: 0.55) { node, elapsed in
            guard let shape = node as? SKShapeNode else { return }
            let progress = min(elapsed / 0.55, 1.0)
            let r = (radius + 50) * progress
            shape.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
            shape.alpha = 1 - progress
        }
        ripple.run(.sequence([expand, .removeFromParent()]))
    }

    // MARK: - Neighborhood cohesion physics

    private func applyNeighborhoodForces(deltaTime: TimeInterval) {
        let dt = CGFloat(deltaTime)

        // Force parameters (tunable)
        let centrAttractionStrength: CGFloat = 0.02
        let maxCentroidImpulse: CGFloat = 5.0
        let repulsionStrength: CGFloat = 50.0
        let repulsionThreshold: CGFloat = 200.0
        let maxRepulsionImpulse: CGFloat = 3.0

        // Group nodes by neighborhoodID to calculate centroids
        var neighborhoodGroups: [String: [SKNode]] = [:]
        for (_, sprite) in nodeSprites {
            guard let _neighborhoodID = sprite.userData?["neighborhoodID"] as? String else { continue }
            neighborhoodGroups[_neighborhoodID, default: []].append(sprite)
        }

        // Pass 1: Centroid attraction
        for (_, group) in neighborhoodGroups where group.count > 1 {
            for sprite in group {
                guard let body = sprite.physicsBody, body.isDynamic else { continue }

                // Calculate centroid of other nodes in this group
                var centroidX: CGFloat = 0
                var centroidY: CGFloat = 0
                var count = 0

                for other in group where other !== sprite {
                    centroidX += other.position.x
                    centroidY += other.position.y
                    count += 1
                }

                guard count > 0 else { continue }
                centroidX /= CGFloat(count)
                centroidY /= CGFloat(count)

                // Vector toward centroid
                let dx = centroidX - sprite.position.x
                let dy = centroidY - sprite.position.y
                let distance = sqrt(dx * dx + dy * dy)

                if distance > 0 {
                    // Impulse proportional to distance, clamped
                    let rawMagnitude = distance * centrAttractionStrength
                    let magnitude = min(rawMagnitude, maxCentroidImpulse)
                    let impulse = CGVector(
                        dx: (dx / distance) * magnitude * dt,
                        dy: (dy / distance) * magnitude * dt
                    )
                    body.applyImpulse(impulse)
                }
            }
        }

        // Pass 2: Inter-neighborhood repulsion
        let sprites = Array(nodeSprites.values)
        for i in 0..<sprites.count {
            let sprite1 = sprites[i]
            guard let body1 = sprite1.physicsBody, body1.isDynamic else { continue }
            guard let _neighborhoodID1 = sprite1.userData?["neighborhoodID"] as? String else { continue }

            for j in (i+1)..<sprites.count {
                let sprite2 = sprites[j]
                guard let body2 = sprite2.physicsBody, body2.isDynamic else { continue }
                guard let _neighborhoodID2 = sprite2.userData?["neighborhoodID"] as? String else { continue }

                // Only repel if different neighborhoods
                guard _neighborhoodID1 != _neighborhoodID2 else { continue }

                let dx = sprite2.position.x - sprite1.position.x
                let dy = sprite2.position.y - sprite1.position.y
                let distance = sqrt(dx * dx + dy * dy)

                // Only repel if within threshold
                guard distance > 0 && distance < repulsionThreshold else { continue }

                // Inverse square law, clamped
                let rawMagnitude = repulsionStrength / (distance * distance)
                let magnitude = min(rawMagnitude, maxRepulsionImpulse)

                let impulse1 = CGVector(
                    dx: -(dx / distance) * magnitude * dt,
                    dy: -(dy / distance) * magnitude * dt
                )
                let impulse2 = CGVector(
                    dx: (dx / distance) * magnitude * dt,
                    dy: (dy / distance) * magnitude * dt
                )

                body1.applyImpulse(impulse1)
                body2.applyImpulse(impulse2)
            }
        }
    }

    private func checkConvergence() {
        // Calculate mean velocity magnitude
        var totalVelocity: CGFloat = 0
        var count = 0

        for (_, sprite) in nodeSprites {
            guard let body = sprite.physicsBody, body.isDynamic else { continue }
            let vel = body.velocity
            let magnitude = sqrt(vel.dx * vel.dx + vel.dy * vel.dy)
            totalVelocity += magnitude
            count += 1
        }

        guard count > 0 else { return }
        let meanVelocity = totalVelocity / CGFloat(count)

        // Track history
        velocityHistory.append(meanVelocity)
        if velocityHistory.count > convergenceFrames {
            velocityHistory.removeFirst()
        }

        // Check if converged (all recent frames below threshold)
        if velocityHistory.count == convergenceFrames {
            let allBelowThreshold = velocityHistory.allSatisfy { $0 < convergenceThreshold }
            if allBelowThreshold && !physicsIsSleeping {
                sleepPhysics()
            }
        }
    }

    private func sleepPhysics() {
        physicsIsSleeping = true
        let elapsedTime = velocityHistory.count > 0 ? Double(velocityHistory.count) / 60.0 : 0
        print("[Neighborhood] Converged in \(String(format: "%.1f", elapsedTime))s, sleeping")

        // Set all non-interacting nodes to static
        for (_, sprite) in nodeSprites {
            guard let body = sprite.physicsBody else { continue }
            // Skip if node is currently being manipulated (zoomedNode, etc.)
            if sprite.name == "node:\(zoomedNodeID ?? "")" {
                continue
            }
            body.isDynamic = false
        }
    }

    private func wakePhysics(reason: String) {
        guard physicsIsSleeping else { return }
        physicsIsSleeping = false
        velocityHistory.removeAll()
        print("[Neighborhood] Woken by \(reason)")

        // Set all nodes back to dynamic
        for (_, sprite) in nodeSprites {
            sprite.physicsBody?.isDynamic = true
        }
    }

    // MARK: - Unfocused-orb appearance (Solar Flare dark / Cucumber Water light)

    // (`lightInk` — the light-mode orb STROKE ink — was deleted at the 2026-09-14 bake: T dialled
    // `stroke=0.000` in light, so light-mode orbs carry no stroke at all.)

    /// Authoritative light/dark — PUSHED from SwiftUI's `@Environment(\.colorScheme)`
    /// by CanvasView (the same signal that drives AppearancePalette; never nil).
    /// Was read as `view?.traitCollection.userInterfaceStyle == .light`, but `view?`
    /// resolves nil during a re-formation re-render (Analyze / idle) → false → orbs
    /// took the DARK branch and lost transmission. A pushed bool can't be nil.
    /// Restyles on an actual flip so live theme changes still take.
    var appearanceIsLight: Bool = true {
        didSet {
            wakeFromRest("appearanceIsLight")   // R1
            if oldValue != appearanceIsLight {
                restyleUnfocusedOrbs()
                restyleLabels()   // dark label ink depends on the sat/val boost → re-flip on theme change
            }
        }
    }
    private var currentIsLight: Bool { appearanceIsLight }

    // Baked Cucumber Water (light) unfocused-orb wash — Tom's device-locked
    // values (the DEBUG tuner is retired). Single source in both configs; dark
    // reads none of these, so Solar Flare stays byte-identical.
    // (`cwPigment` 0.60 and `cwStrokeInk` 0.35 were deleted at the 2026-09-14 bake — T's
    // `fill=1.000` makes the light fill SOLID and `stroke=0.000` removes the light stroke.)
    private static let cwWashStrength: CGFloat = 0.10     // diagonal hue-wash peak (light, screen)
    private static let cwWashDark: CGFloat = 0.38         // diagonal black-wash peak (dark, darken)

    /// A deeper, slightly richer shade of the node's OWN hue — the pigment the
    /// light wash pools into (instead of black): same hue, lower brightness,
    /// nudged saturation.
    private func washHueShade(_ base: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard base.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return base }
        return UIColor(hue: h,
                       saturation: min(1.0, s * 1.15),
                       brightness: max(0.0, b * 0.55),
                       alpha: 1.0)
    }

    /// Apply the unfocused-orb treatment to `shape` for `baseFill`. Fill / stroke /
    /// wash all ride per-node attributes on the shared shader (the wash is a shader
    /// term now, not a child sprite).
    /// - DARK (Solar Flare): opaque fill (meta `0.55`) + black diagonal darken
    ///   (peak 0.38) + white@0.12 stroke — byte-identical to the shipped look.
    /// - LIGHT (Cucumber Water): SOLID fill (T's `fill=1.000`, 2026-09-14 — the old
    ///   `cwPigment` dilution let the dot grid show through); the wash screen-deepens
    ///   the node's OWN hue (`washHueShade`, peak `cwWashStrength`); NO stroke
    ///   (`stroke=0.000`). Never touches `shape.alpha`, so focal/dimmed state
    ///   (set by `setFocalShader`) is preserved.
    private func styleUnfocusedOrb(_ node: SKNode,
                                   baseFill: UIColor,
                                   isMeta: Bool,
                                   isLight: Bool) {
        // Fill/stroke → per-node attributes on the shared-shader sprite orb.
        // ★ T device-final 2026-09-14 (Ops/reference/tuner-state-accepted.md): `orb: fill=1.000`
        // BOTH appearances, `stroke=1.000` dark / `0.000` light.
        //   • fill 1.000 is SET, not multiplied — a SOLID fill even in light. It retires the
        //     `cwPigment` (0.60) dilution, which let the dot grid show through the orb.
        //   • stroke 0.000 in light removes EVERY light-mode stroke (the near-invisible ink rim and
        //     the meta purple rim alike — the dial multiplied whatever stroke was computed).
        let metaAlpha: CGFloat = isMeta ? 0.55 : 1.0
        let fillAlpha = metaAlpha
        var stroke: UIColor = isMeta
            ? UIColor(red: 0.7, green: 0.5, blue: 1.0, alpha: 0.7)  // soft purple (dark only now)
            : UIColor.white.withAlphaComponent(0.12)
        if isLight { stroke = stroke.withAlphaComponent(0) }
        let fill = baseFill.withAlphaComponent(fillAlpha)
        let lineWidth: CGFloat = isMeta ? 1.5 : 1.0

        // Diagonal wash, now a shader term (was a circular child sprite): light
        // deepens the node's OWN hue (screen, peak 0.10); dark darkens toward black
        // (peak 0.38). Shipped values preserved; u_wash_is_light (set per-frame in
        // `update`) selects the composite. Shared with the fill's rounded-box SDF, so
        // it morphs as one shape — no circle-in-square.
        let washColor: UIColor = isLight ? washHueShade(baseFill) : .black
        let washStrength: CGFloat = isLight ? Self.cwWashStrength : Self.cwWashDark

        if let sprite = node as? SKSpriteNode {
            setOrbSpriteAttributes(sprite, fill: fill, stroke: stroke,
                                   lineWidth: lineWidth, radius: orbBaseWidth(sprite) / 2,
                                   wash: washColor, washStrength: washStrength)
        }
    }

    /// Re-apply the unfocused-orb treatment to every on-screen orb — called on
    /// appearance flip (from `update`, when the trait changes). Resolves the trait
    /// ONCE, then loops. Focal nodes are safe to include — `styleUnfocusedOrb`
    /// leaves `shape.alpha` (0 while focal) untouched, so they stay hidden and pick
    /// up the current theme on disengagement.
    func restyleUnfocusedOrbs() {
        wakeFromRest("restyleUnfocusedOrbs")   // R1
        let isLight = currentIsLight
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, shape) in nodeSprites {
            guard let node = byID[id] else { continue }
            styleUnfocusedOrb(shape, baseFill: bubbleColor(for: node), isMeta: node.isMeta,
                              isLight: isLight)
        }
        syncOutlineEmphasis()                                   // live-43-A — the restyle reset a_geom
        if !auraStyleKey.isEmpty { auraStyleKey = "stale" }    // live-43 — territory colours may have changed
        if !washStyleKey.isEmpty { washStyleKey = "stale" }
        if !study2StyleKey.isEmpty { study2StyleKey = "stale" }
    }

    // ─────────────────────────────────────────────────────────────────────────────────────────────
    // GRID WARP — SHIPS (baked 2026-09-14). Everything below is Release code: the orbs pinch the dot
    // grid like balls on a taut fabric, eased in per orb with its title. The tuner that dialled it is
    // gone; these are T's device-final values.
    // ─────────────────────────────────────────────────────────────────────────────────────────────

    /// Grid-warp values — **T device-final 2026-09-14, see Ops/reference/tuner-state-accepted.md**.
    /// Reach is in ORB RADII and depth is a FRACTION OF AN ORB RADIUS (both converted to px per frame
    /// from each orb's actual on-screen size), so the look holds at every zoom by construction.
    /// Per-appearance where T dialled them apart; `reach`/`depth`/`massLaw` converged on one value.
    enum GridWarpTuning {
        static let reachOrbRadii: Double = 6.000     // both appearances (top of the dialled range; T called it final)
        /// 1.1-B — T's ground study: 0.89 (was 0.600, T device-final 2026-09-14). DEBUG `-MapWellsDepth <x>` for A/B stills.
        static let depthOrbRadii: Double = {
            #if DEBUG
            if let v = UserDefaults.standard.string(forKey: "MapWellsDepth"), let d = Double(v) { return d }
            #endif
            return 0.89
        }()
        static let massLaw: Double = 2.177           // both appearances (exponent: displacement ∝ r^law)
        static let sign: Double = 1                  // +1 = converge (mass dimple)
        /// Mass influence — how strongly an orb's own size drives its dent. 0 = every orb equal.
        static func massInfluence(isLight: Bool) -> Double { isLight ? 0.647 : 0.636 }
        /// Mode-C dot shrink near mass (a depression recedes from the viewer).
        static func dotShrink(isLight: Bool) -> Double { isLight ? 0.540 : 1.000 }
    }

    private var lastWarpMode = 0
    private var lastWellsActive = true
    private var lastFieldIsLight: Bool?
    // 1.1-B — the editable ground's last state the titles were inked for, and where the camera was then.
    private var lastGroundOverride: MapGroundSide?
    private var lastGroundInkCam: CGPoint = .zero
    private var groundInkQueue: [String] = []        // 1.1-B fix-up (A) — titles still to re-pick after a gradient move
    private var groundInkNodes: [String: Node] = [:]
    /// 1.1-B — the sheen this frame (`MapSheen.active`; the shader also needs the wells drawing, mode 3). DEBUG: the bench
    /// and `-MapGroundCase sheen | sheenWellsOff` force it on.
    private var sheenOn: Bool {
        #if DEBUG
        if groundCase.sheenForced { return true }
        if benchRunning { return false }
        #endif
        return MapSheen.active
    }
    #if DEBUG
    // 1.1-A (6) Map ground measurement harness state (see `MapGroundCase`, end of file).
    var groundCase: MapGroundCase = MapGroundCase(rawValue: UserDefaults.standard.string(forKey: "MapGroundCase") ?? "") ?? .all
    fileprivate var groundCaseDotsOffApplied = false
    fileprivate var groundCaseHidden: [SKNode] = []
    fileprivate var benchWarpCPU: TimeInterval = 0
    fileprivate var autoPanLastPhase: Double?
    fileprivate var benchRunning = false
    static let autoPanDebug = ProcessInfo.processInfo.arguments.contains("-MapAutoPan")
    #endif
    // Brief AY — dirty-field tracking (reuse the last texture when nothing that feeds it changed).
    private var fieldBuiltOnce = false
    private var lastFieldCamPos: CGPoint = .zero      // gated by fieldBuiltOnce → init value is inert
    private var lastFieldCamScale: CGFloat = -1
    private var lastFieldOrbCount = -1
    private var lastFieldMeasuredCount = -1                      // live-40 — see the dirty check
    private var lastFieldReach = GridWarpTuning.reachOrbRadii   // live-40 — the tuner's reach rebuilds the field
    private var orbsMovedLastFrame = false   // latched from animatingThisFrame each frame (band ease)

    /// Cached corpus-wide resting-radius references (the grid-warp mass normalisers). Invalidated by
    /// `captureRestingState`; the count/exponent checks are a second line of defence.
    private var cachedMeanRestingRadius: (count: Int, exponent: Double, linear: Double, mass: Double)? {   // 2d · 1.2
        get { model.library.meanRestingRadius }
        set { model.cacheMeanRestingRadius(newValue) }
    }
    /// Grid-warp reads on-screen size + title-LOD fade from these, populated by applyOrbScales (the
    /// ONE place on-screen size is derived). Never recomputed in updateGridWarp — two copies drift.
    private var nodeOnScreenDiameter: [String: CGFloat] = [:]   // pt, per node (applyOrbScales)
    private var nodeTitleLodFade: [String: CGFloat] = [:]       // per node, = title.alpha (LOD fade)


    // MARK: - Grid warp (feeds BackgroundGridNode)

    /// Per frame: push the warp state into the grid shader. Mode is hardwired to RELOCATE C (T's
    /// ruling): the field moves each dot's CENTRE and draws a round dot around it, so dots can't
    /// smear, and they shrink near mass. The CPU builds a low-res displacement field once per frame.
    func updateGridWarp() {
        let nodeIntrinsicRadii = self.nodeIntrinsicRadii   // 2d · 1.2 — the library view, read once
        guard let grid = gridNode, let view = view else { return }
        let isLight = currentIsLight
        let mode: Float = 3                                   // Relocate C — the only mode that ships
        let cameraScale = model.camera.scale, camPos = model.camera.position
        let viewW = Double(view.bounds.width), viewH = Double(view.bounds.height)
        let cs = Double(cameraScale)

        // Brief AY — DIRTY-TRACK: rebuild the CPU field only when something that feeds it changed. Reuse
        // last frame's texture at rest. Rebuild if the camera moved, an orb moved (band ease, latched from
        // last frame since this runs BEFORE applyBandRelaxation), orbs entered/left, or on the first build.
        // Conservative — any doubt rebuilds (a wasted build is invisible; a missed one would stale the map).
        let camMovedSinceField = !fieldBuiltOnce
            || abs(camPos.x - lastFieldCamPos.x) > 0.01 || abs(camPos.y - lastFieldCamPos.y) > 0.01
            || abs(cameraScale - lastFieldCamScale) > 0.0001
        // live-40 — the field's sizes come from applyOrbScales, which runs AFTER this; on the first frames that cache is
        // empty, so the first build sees no orbs (warp off) and, with a still camera, was never redone. Rebuild once the
        // measured count changes.
        let orbsChanged = nodeSprites.count != lastFieldOrbCount || nodeOnScreenDiameter.count != lastFieldMeasuredCount
        var reachChanged = false
        let tunedReach = isLight ? GridWarpTuning.reachOrbRadii : (mapTuning?.shrinkReach ?? GridWarpTuning.reachOrbRadii)
        reachChanged = tunedReach != lastFieldReach; lastFieldReach = tunedReach
        // 1.1-A fix-up (1) — the Gravity wells toggle / Low Power / heat: a change re-pushes the uniforms.
        let wellsActive = MapWells.active
        let wellsChanged = wellsActive != lastWellsActive || !fieldBuiltOnce; lastWellsActive = wellsActive
        // A light/dark flip with a still camera must rebuild too: the field's ripple channel, the strength and the dot
        // shrink are per appearance (found by the 1.1-B study's export: the dark Map kept the light field until a pan).
        let appearanceChanged = isLight != lastFieldIsLight; lastFieldIsLight = isLight
        #if DEBUG
        if wellsChanged || appearanceChanged {
            NSLog("[MapWells] active=%@ (setting=%@ stressed=%@) light=%@ → field rebuild", wellsActive ? "Y" : "n",
                  MapWells.userOn ? "on" : "off", MapHeatGuard.shared.stressed ? "Y" : "n", isLight ? "Y" : "n")
        }
        #endif
        if !(camMovedSinceField || orbsChanged || orbsMovedLastFrame || reachChanged || wellsChanged || appearanceChanged) {
            return   // field inputs unchanged → last texture + uniforms stand
        }
        fieldBuiltOnce = true
        #if DEBUG || PANBENCH
        PanBench.fieldBuilds += 1
        #endif
        lastFieldCamPos = camPos; lastFieldCamScale = cameraScale; lastFieldOrbCount = nodeSprites.count
        lastFieldMeasuredCount = nodeOnScreenDiameter.count

        // ── ORB-UNIT BASIS (2026-09-14) ───────────────────────────────────────────────────────────
        // Reach and depth are dialled in ORB UNITS, converted to px per frame from each orb's ACTUAL
        // on-screen size. The old pixel values were anchored at cs = 1, so the look held at exactly one
        // zoom; three compensator dials (zoomWiden/zoomTighten/massReach) tried to patch that and each
        // was inert on one side of cs = 1. In orb units "distortion scales with the orb" is true BY
        // CONSTRUCTION at every zoom. Everything the shader consumes is still PIXELS: u_viewport_size
        // and the screenDist rank key live in the same point space applyOrbScales measures in, so there
        // is NO unit conversion — reach (orb-radii × on-screen radius) is already px.
        let ramp = max(Double(zoomRampScale(cameraScale)), 0.0001)
        let influence = min(1, max(0, GridWarpTuning.massInfluence(isLight: isLight)))
        let exponent = max(0.1, GridWarpTuning.massLaw)
        let massCeil = Double(BackgroundGridNode.warpMassCeiling)
        let massRange = BackgroundGridNode.warpMassRange(influence: influence)
        let refs = massReferenceRadii(exponent: exponent)
        // Corpus-average orb's on-screen RADIUS (px). refs.linear is a resting world radius (it already
        // folds in restingScale), so a resting orb draws at refs.linear × ramp / cs — the same formula
        // applyOrbScales uses per orb (onScreen ÷ 2), for the mean. This is the encode base.
        let refScreen = refs.linear * ramp / cs
        var reachUnits = GridWarpTuning.reachOrbRadii             // ORB RADII
        if !isLight, let m = mapTuning { reachUnits = m.shrinkReach }   // live-40 — tuner reach (dark)
        // DEFENSIVE CEILING on a single orb's reach. `buildWarpField` early-exits per texel with
        // `dist > o.reach`, which is what keeps its cost bounded; reach in ORB UNITS grows with the
        // orb's on-screen size, so zoomed close enough one orb's ring can cover the whole viewport
        // and that early-exit stops firing — every texel then sums every orb. A ring wider than half
        // the screen diagonal adds nothing visible, so capping there restores the exit without
        // touching the look. INERT at normal zooms (see the byte-identical check in the report).
        let reachCeiling = 0.5 * (viewW * viewW + viewH * viewH).squareRoot()
        let depth = GridWarpTuning.depthOrbRadii                  // fraction of an orb radius
        let strengthEff = depth * refScreen                      // px — global displacement depth; per-orb
                                                                 //      depth-dependence rides mass, as before

        // ── MASS (unchanged) — an orb dents in proportion to its AMPLIFIED radius. Zoom-invariant via
        // ÷ ramp; frame-invariant references so an orb's mass can't change because another orb moved.
        var scored: [(key: Double, sx: Double, sy: Double, mass: Double, reach: Double, fade: Double)] = []
        scored.reserveCapacity(nodeSprites.count)
        var titlesVisible = 0
        for id in orderedIDs {   // 2d · 1.1 — fixed order (the field sums the packed orbs in it)
            guard let sprite = nodeSprites[id] else { continue }
            // ONE derivation of on-screen size: read what applyOrbScales already measured (DIAMETER,
            // pt) from the cache — never recompute intrinsic × xScale / cs here (the two would drift).
            // A node not yet measured this launch is simply skipped for this frame.
            guard let onScreen = nodeOnScreenDiameter[id] else { continue }
            let orbScreen = Double(onScreen) / 2                 // on-screen RADIUS, px
            // EASE-IN is PER ORB, tied to TITLE VISIBILITY: fade = the exact lodFade applyOrbScales
            // assigned to this orb's title (LensTuning.labelLOD … labelLOD×1.5 band — referenced, not
            // copied). An orb's pinch and its title appear together by construction. Fully zoomed out
            // every fade is 0 → every packed weight is 0 → the grid is exactly undistorted.
            let fade = Double(nodeTitleLodFade[id] ?? 0)
            if fade > 0 { titlesVisible += 1 }
            let p = sprite.position
            let sx = 0.5 + Double((p.x - camPos.x) / cameraScale) / viewW
            let sy = 0.5 + Double((p.y - camPos.y) / cameraScale) / viewH
            let rWorld = Double((nodeIntrinsicRadii[id] ?? 30) * sprite.xScale) / ramp
            // MASS LAW: displacement ∝ r^exponent, mixed against 1.0 by the influence dial (0 = uniform).
            let mass = min(massCeil, (1 - influence) + influence * pow(rWorld / refs.mass, exponent))
            // REACH in orb radii → px off THIS orb's live on-screen radius (annulus included). Wider for
            // a bigger orb by construction — this is what the retired warpMassReach dial approximated.
            let reach = min(reachUnits * orbScreen, reachCeiling)
            // RANK by the influence circle's distance from centre so a far-reaching big orb isn't
            // evicted from the 48-set by a nearer small one.
            let screenDist = Double(hypot(p.x - camPos.x, p.y - camPos.y)) / cs
            scored.append((screenDist - reach, sx, sy, mass, reach, fade))
        }
        scored.sort { $0.key < $1.key }
        let n = BackgroundGridNode.maxWarpOrbs
        // MEMBERSHIP WEIGHT: fade each orb's contribution to 0 over the last ~25% of the nearest-48 set
        // so an orb crossing the set boundary does so at ~0 weight → no pop.
        func membership(_ i: Int) -> Double { 1 - smoothstepD(0.75, 1.0, Double(i) / Double(n)) }
        var packed: [(sx: Double, sy: Double, w: Double, reach: Double)] = []
        packed.reserveCapacity(n)
        var maxW = 0.0
        for (i, e) in scored.prefix(n).enumerated() {
            // PER-ORB EASE folds into the weight: w = membership × mass × title-fade.
            let w = membership(i) * e.mass * e.fade
            maxW = max(maxW, w)
            packed.append((e.sx, e.sy, w, e.reach))
        }

        // OFF when the warp would contribute nothing — depth 0, OR fully zoomed out (no title visible →
        // every weight 0). Push the exact mode-0 path → byte-identical to an unwarped grid. This is what
        // delivers "fully zoomed out = undistorted" by construction.
        guard depth > 0.0001, maxW > 0.002 else {
            if lastWarpMode != 0 {
                BackgroundGridNode.setWarp(grid, mode: 0, strength: 0, sign: 1,
                                           shrink: 0, massRange: 1, field: nil)
                lastWarpMode = 0
            }
            return
        }
        lastWarpMode = Int(mode)

        // Mode C consumes the field exclusively (the per-orb orb-data texture went with mode A).
        // Falloff baked 1.0; the field carries the per-orb title fade via w, so the dot shrink
        // (∝ field magnitude) eases in per orb too.
        let field = buildWarpField(orbs: packed, falloff: 1.0, massRange: massRange, viewW: viewW, viewH: viewH)
        #if DEBUG
        // 1.1-B study export — the field's exact inputs this frame.
        Self.debugLastWarp = ["mode": Double(mode), "strengthEff": strengthEff, "massRange": massRange, "refScreen": refScreen,
                              "refLinear": refs.linear, "refMass": refs.mass, "ramp": ramp, "influence": influence, "exponent": exponent,
                              "reachUnits": reachUnits, "depth": depth, "reachCeiling": reachCeiling, "viewW": viewW, "viewH": viewH,
                              "cs": cs, "rippleK": Double(MapCompTuning.rippleK), "rippleGamma": Double(MapCompTuning.rippleGamma),
                              "compBaked": currentIsLight ? 0 : 1]
        Self.debugLastPacked = packed.map { [$0.sx, $0.sy, $0.w, $0.reach] }
        #endif
        // 1.1-A fix-up (1) — wells off (the toggle, Low Power, heat): the field is still built (the dark ripple reads its
        // B channel), the dots stay on the lattice (mode 0) — the path 1.1-A (6) measured at 0.31–0.37 ms vs 1.5–1.9 ms.
        #if DEBUG
        let modeOut: Float = groundCase.wellsOff || !wellsActive ? 0 : mode
        #else
        let modeOut: Float = wellsActive ? mode : 0
        #endif
        BackgroundGridNode.setWarp(grid, mode: modeOut, strength: Float(strengthEff),
                                   sign: Float(GridWarpTuning.sign),
                                   shrink: Float(GridWarpTuning.dotShrink(isLight: isLight)),
                                   massRange: Float(massRange), field: field)
    }

    /// The two corpus-wide reference radii the grid-warp mass normalises against (world units).
    ///
    /// `linear` = the plain mean resting radius, used for the REACH widening (which must not move
    /// when the mass law changes). `mass` = the power mean `(mean rᵉ)^(1/e)`, chosen so that the
    /// MEAN MASS over the resting corpus is exactly 1 whatever the exponent — switching the law
    /// between linear and area then redistributes weight between big and small orbs WITHOUT
    /// changing the overall gain, so T's already-dialled Strength keeps its meaning and the A/B
    /// compares one thing at a time.
    ///
    /// Cached on (node count, exponent) and invalidated from `captureRestingState`. It must NOT
    /// vary per frame, or an orb's mass would change because another orb moved — which is the
    /// invisible driver this whole change exists to remove.
    private func massReferenceRadii(exponent: Double) -> (linear: Double, mass: Double) {
        if let c = cachedMeanRestingRadius, c.count == nodeSprites.count, c.exponent == exponent {
            return (c.linear, c.mass)
        }
        var sum = 0.0, sumPow = 0.0
        for id in orderedIDs {   // 2d · 1.1 — fixed order (a Double sum)
            let r = Double(nodeRadii[id] ?? nodeIntrinsicRadii[id] ?? 30)
            sum += r; sumPow += pow(r, exponent)
        }
        let n = Double(max(nodeSprites.count, 1))
        let linear = nodeSprites.isEmpty ? 30 : max(1, sum / n)
        let mass = nodeSprites.isEmpty ? 30 : max(1, pow(sumPow / n, 1 / exponent))
        cachedMeanRestingRadius = (nodeSprites.count, exponent, linear, mass)
        return (linear, mass)
    }

    /// B — CPU-build a low-res signed AWAY-pull field (rg = 0.5-biased). Same sign as A (converge).
    /// Cost O(texels × orbs), done ONCE/frame → the grid's per-fragment cost is constant at any count.
    /// `orbs.w` already carries membership × mass and `orbs.reach` is that orb's own mass-widened
    /// reach, so B and C agree with A. This is the ONLY consumer for modes B/C, and it works in full
    /// Double precision — the 8-bit squeeze happens once, at the encode below.
    private func buildWarpField(orbs: [(sx: Double, sy: Double, w: Double, reach: Double)],
                                falloff: Double, massRange: Double, viewW: Double, viewH: Double) -> SKTexture {
        let fw = 40, fh = 80
        var bytes = [UInt8](repeating: 128, count: fw * fh * 4)   // 128 = 0.5 = no pull
        let invRange = 1 / max(massRange, 0.001)
        let compBaked = !currentIsLight   // Brief AS — bake the ripple B channel only in dark
        let K = Double(MapCompTuning.rippleK)
        for j in 0..<fh {
            let fy = (Double(j) + 0.5) / Double(fh)
            let fragPy = (fy - 0.5) * viewH
            for i in 0..<fw {
                let fx = (Double(i) + 0.5) / Double(fw)
                let fragPx = (fx - 0.5) * viewW
                var px = 0.0, py = 0.0
                for o in orbs where o.w > 0.001 {
                    let dx = fragPx - (o.sx - 0.5) * viewW      // FRAGMENT - orb, in PIXELS = AWAY (matches A)
                    let dy = fragPy - (o.sy - 0.5) * viewH
                    let dist = (dx * dx + dy * dy).squareRoot()  // real px, isotropic
                    if dist > o.reach || dist < 1e-3 { continue }
                    let f = pow(max(0, 1 - dist / o.reach), 1 + falloff * 4)
                    px += (dx / dist) * f * o.w; py += (dy / dist) * f * o.w
                }
                // Encode against the same full-scale the shader decodes with. At influence 0 the
                // range is 1 and this is the pre-mass encoding byte-for-byte; at influence 1 it is
                // the mass ceiling, which is what stops a heavy orb's dimple CLIPPING flat at its
                // core (the pre-mass field already saturated at 1.0 directly under an orb).
                let ex = min(1, max(-1, px * invRange)), ey = min(1, max(-1, py * invRange))
                let b = (j * fw + i) * 4
                bytes[b] = UInt8((0.5 + ex * 0.5) * 255)
                bytes[b + 1] = UInt8((0.5 + ey * 0.5) * 255)
                if compBaked {
                    // Brief AS (AR1) — bake the RIPPLE layer value R into the B channel (DARK only) at FULL
                    // CPU precision (‖warp‖/K → invert → AE Levels gamma). The shader reads this single
                    // linear-filtered channel → no in-shader ^8.33 on an 8-bit field → no stepping.
                    let magN = (ex * ex + ey * ey).squareRoot()
                    let u = min(1, max(0, magN * massRange / K))
                    let R = pow(1 - u, 1 / max(Double(MapCompTuning.rippleGamma), 0.001))
                    bytes[b + 2] = UInt8(min(255, max(0, R * 255)))
                }
            }
        }
        #if DEBUG
        Self.debugLastField = (bytes, fw, fh)   // 1.1-B study export
        #endif
        let tex = SKTexture(data: Data(bytes), size: CGSize(width: fw, height: fh))
        tex.filteringMode = .linear
        return tex
    }

    /// Double smoothstep (the shader has one; the scene didn't).
    private func smoothstepD(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - e0) / max(e1 - e0, 1e-6))); return t * t * (3 - 2 * t)
    }

    // (The per-orb DROP SHADOW spike was DELETED at the bake, 2026-09-14 — T ruled it out: the
    // grid warp's dot shrink does the figure-ground job the shadow existed for.)

    /// Recolor every resting (non-focal) glyph label on APPEARANCE FLIP — the DARK ink
    /// depends on the sat/val boost, so light↔dark must re-flip. Glyph labels recolor in
    /// place (set `a_glyph_color`; no re-raster) — a one-time burst on flip.
    func restyleLabels() {
        wakeFromRest("restyleLabels")   // R1
        #if DEBUG || PANBENCH
        PanBench.restyles += 1
        #endif
        groundInkQueue = []   // this pass covers every title
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for nodeID in nodeSprites.keys { restyleLabel(nodeID, node: byID[nodeID]) }
    }

    private func restyleLabel(_ nodeID: String, node: Node?) {
        guard let shape = nodeSprites[nodeID], let titleNode = shape.children.first(where: { $0.name == "titleLabel" }),
              (titleNode.userData?["isFocal"] as? Bool) != true
        else { return }
        let p = titleInkPick(nodeID: nodeID, fill: node.map { bubbleColor(for: $0) } ?? .gray,
                             isMeta: node?.isMeta ?? false, box: Self.inkBox(titleNode))
        MSDFLabel.recolor(container: titleNode, color: Self.uiColor(p.ink))
    }

    /// 1.1-B fix-up (A) — the titles a gradient ground's re-pick must visit, nearest the screen's centre first.
    private func queueGroundInk() {
        let m = mapTuning ?? .today, light = currentIsLight
        let look = Self.drawnTitleLook(m.orbLook, light: light)
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let cam = model.camera.position
        groundInkQueue = nodeSprites.compactMap { id, sp -> (String, CGFloat)? in
            guard Self.titleInkReadsGround(look, light: light, isMeta: byID[id]?.isMeta ?? false), let par = sp.parent else { return nil }
            let p = convert(sp.position, from: par)
            return (id, hypot(p.x - cam.x, p.y - cam.y))
        }.sorted { $0.1 > $1.1 }.map(\.0)   // popped from the end → nearest first
        groundInkNodes = byID
    }

    private func drainGroundInk() {
        guard !groundInkQueue.isEmpty else { return }
        for _ in 0..<min(Self.groundInkPerFrame, groundInkQueue.count) {
            let id = groundInkQueue.removeLast()
            restyleLabel(id, node: groundInkNodes[id])
        }
        if groundInkQueue.isEmpty { groundInkNodes = [:] }
    }
    private static let groundInkPerFrame = 12

    /// Whether `titleSamples` reads the ground for this look (keep in step with it): Aura, Eclipse and Gradient sample the
    /// orb alone; the dark Flat orb only mixes the ground in at a meta orb's 0.55 alpha.
    static func titleInkReadsGround(_ look: TitleLook, light: Bool, isMeta: Bool) -> Bool {
        switch look {
        case .aura, .eclipse, .gradient, .lightGlass: return false
        case .flat: return light || isMeta
        case .fresnel, .glass, .wash, .outline, .riso: return true
        }
    }

    // MARK: - Sprite orb substrate (the sole unfocused-orb render path)

    /// ONE shared SKShader for every unfocused orb (created once, reused; NOT
    /// per-instance — that's the über anti-pattern that breaks batching). Renders
    /// an anti-aliased filled-circle SDF + inner stroke ring, colored PER NODE via
    /// SKAttributes (a_node_color / a_stroke_color / a_geom). Shared shader + shared
    /// texture + per-node attributes + `.ignoresSiblingOrder` collapse the orb fills
    /// to a handful of draws (sim-measured 2804→5; device-verified identical).
    private lazy var orbSpriteShader: SKShader = {
        let src = """
        // Lens: circle → rounded-square morph via one uniform. sdRoundBox is a true
        // signed distance (0 at edge, negative inside); `+ 0.5` shifts it so the
        // edge lands at d = R = 0.5, identical to the old `length(p)` when
        // u_corner_radius == 0.5 (that IS a circle). So the fill/stroke smoothstep
        // on d is UNCHANGED and the stroke ring (an inset of the same field)
        // follows the shape automatically. u_corner_radius is a global uniform →
        // one value for every orb → still batches.
        float sdRoundBox(vec2 p, vec2 b, float r) {
            vec2 q = abs(p) - b + r;
            return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
        }
        // HSV helpers for the DARK dimensionality block (hue-preserving sat/val +
        // tinted rim/glow). Standard GLSL (Hocevar). The LIGHT path never calls these.
        vec3 rgb2hsv(vec3 c) {
            vec4 K = vec4(0.0, -1.0/3.0, 2.0/3.0, -1.0);
            vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
            vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
            float dv = q.x - min(q.w, q.y);
            float e = 1.0e-10;
            return vec3(abs(q.z + (q.w - q.y) / (6.0 * dv + e)), dv / (q.x + e), q.x);
        }
        vec3 hsv2rgb(vec3 c) {
            vec4 K = vec4(1.0, 2.0/3.0, 1.0/3.0, 3.0);
            vec3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
            return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
        }
        // Brief AX2 — sRGB↔linear↔OKLab (Ottosson). Used only by the LIGHT palette dials (gated on
        // u_pal_on so the default light look is untouched). OKLab operates in LINEAR sRGB.
        float s2l(float v) { return v > 0.04045 ? pow((v + 0.055) / 1.055, 2.4) : v / 12.92; }
        float l2s(float v) { return v > 0.0031308 ? 1.055 * pow(v, 1.0/2.4) - 0.055 : 12.92 * v; }
        vec3 lin2oklab(vec3 c) {
            float l = 0.4122214708*c.r + 0.5363325363*c.g + 0.0514459929*c.b;
            float m = 0.2119034982*c.r + 0.6806995451*c.g + 0.1073969566*c.b;
            float s = 0.0883024619*c.r + 0.2817188376*c.g + 0.6299787005*c.b;
            float l_ = pow(max(l, 0.0), 1.0/3.0), m_ = pow(max(m, 0.0), 1.0/3.0), s_ = pow(max(s, 0.0), 1.0/3.0);
            return vec3(0.2104542553*l_ + 0.7936177850*m_ - 0.0040720468*s_,
                        1.9779984951*l_ - 2.4285922050*m_ + 0.4505937099*s_,
                        0.0259040371*l_ + 0.7827717662*m_ - 0.8086757660*s_);
        }
        vec3 oklab2lin(vec3 lab) {
            float l_ = lab.x + 0.3963377774*lab.y + 0.2158037573*lab.z;
            float m_ = lab.x - 0.1055613458*lab.y - 0.0638541728*lab.z;
            float s_ = lab.x - 0.0894841775*lab.y - 1.2914855480*lab.z;
            float l = l_*l_*l_, m = m_*m_*m_, s = s_*s_*s_;
            return vec3( 4.0767416621*l - 3.3077115913*m + 0.2309699292*s,
                        -1.2684380046*l + 2.6097574011*m - 0.3413193965*s,
                        -0.0041960863*l - 0.7034186147*m + 1.7076147010*s);
        }
        // OKLCH L-offset / C-mult / H-rotate on the fill. `lch` is a LOCAL passed from main (SKShader
        // helpers must not read uniforms directly — that silently fails to compile → white sprite).
        vec3 palette(vec3 col, vec3 lch) {
            vec3 lab = lin2oklab(vec3(s2l(col.r), s2l(col.g), s2l(col.b)));
            float L = clamp(lab.x + lch.x, 0.0, 1.0);
            float C = max(0.0, length(lab.yz) * lch.y);
            float H = atan(lab.z, lab.y) + lch.z;
            vec3 lin = oklab2lin(vec3(L, C * cos(H), C * sin(H)));
            return clamp(vec3(l2s(lin.r), l2s(lin.g), l2s(lin.b)), 0.0, 1.0);
        }
        void main() {
            // live-40 — the Fresnel/Glass look levers ride ONE mat4 (one buffer binding; the shader sits near Metal's
            // 31-binding cap): columns a, b, c, d.
            vec4 lk_a = u_gl_look[0]; vec4 lk_b = u_gl_look[1]; vec4 lk_c = u_gl_look[2];
            vec2 p = v_tex_coord - vec2(0.5);
            float d = sdRoundBox(p, vec2(0.5), u_corner_radius) + 0.5;
            float R = 0.5;
            float aa = a_geom.y;          // ~1px feather (uv)
            float sw = a_geom.x;          // stroke width (uv)
            float disc = 1.0 - smoothstep(R - aa, R, d);
            float ring = clamp(smoothstep(R - sw - aa, R - sw, d) - smoothstep(R - aa, R, d), 0.0, 1.0);
            vec4 fillC = a_node_color;
            vec4 strokeC = a_stroke_color;

            // Diagonal hue-wash, folded IN so it shares this SDF and morphs as ONE
            // shape (was a separate circular child sprite → circle-in-square). Ramp:
            // clear at top-leading (v_tex_coord 0,1) → deep at bottom-trailing (1,0),
            // matching the retired nodeWashTexture direction. Applied to the fill →
            // gated by `disc` → follows the rounded-box corners. a_wash.rgb = pigment
            // (light: hue shade; dark: black), a_wash.a = peak strength; u_wash_is_light
            // picks screen-deepen (Cucumber Water) vs darken (Solar Flare).
            float washT = clamp((v_tex_coord.x - v_tex_coord.y + 1.0) * 0.5, 0.0, 1.0);
            float wS = a_wash.a * washT;
            vec3 fillRGB = fillC.rgb;
            // live-43 — Glass = the orb's layers composited OVER the real background: premultiplied colour glC and
            // transmittance glT (the refracted copy of the grid is gone).
            float glOn = 0.0; vec3 glC = vec3(0.0); float glT = 1.0;
            vec3 baseCol = fillRGB;   // live-50b — each ground's orb colour, for Glass (one model on both Maps)
            if (u_wash_is_light > 0.5) {
                // Brief AT (LIGHT comp, LOCKED). Flat slot fill → AE Hue/Sat translate → OKLCH palette dials
                // (baked, applied PER-ORB so per-orb recency shades survive) → light FOCUS band (fade toward
                // the ground). NO diagonal wash, NO pool, NO rim (all removed at the lock). a_defocus + the
                // reading-mode weight are SHARED with dark; the orb draws at u_orb_opacity so the dots show.
                vec3 hsv = rgb2hsv(fillRGB);
                hsv.x = fract(hsv.x + u_light_hue);              // AE hue −9°
                hsv.y = clamp(hsv.y * u_light_sat, 0.0, 1.0);    // AE sat −24 → ×0.76
                hsv.z = mix(hsv.z, 1.0, u_light_val_add);        // AE lightness +2 → toward white
                vec3 col = hsv2rgb(hsv);
                vec3 lch = u_pal_lch; col = palette(col, lch);   // baked OKLCH L/C/H (T lock)
                // LIGHT FOCUS — fade toward the GROUND colour (lighten + desat) by the tilt-shift matte
                // a_defocus × strength (u_light_focus = base × 1.02). Same matte + reading weight as dark.
                col = mix(col, u_ground_color, clamp(u_light_focus * a_defocus, 0.0, 1.0));
                fillRGB = clamp(col, 0.0, 1.0);
                baseCol = col;
            } else {
                // DARK — emissive dimensionality register (the substrate's first
                // effect). Replaces the flat diagonal darken with a lit-ball look
                // while PRESERVING the cluster hue. All levers are global uniforms +
                // per-pixel math → one value for every orb → still one batch.
                // Composite: fill → sat/val → sphere-shade → +rim → +specular → +glow.
                vec3 hsv = rgb2hsv(fillRGB);
                hsv.y = clamp(hsv.y * u_dark_sat, 0.0, 1.0);   // 1. saturation (drab-killer, hue kept)
                hsv.z = clamp(hsv.z * u_dark_val, 0.0, 1.0);   //    + brightness
                // Brief AS — FOCUS BAND (dark only): desaturate + dim by the vertical tilt-shift matte
                // D = a_defocus (0 = in focus … 1 = defocused; zoom-coupled, computed per orb). AE
                // Hue/Sat −39 sat / −40 lightness → ×0.61 / ×0.60 at D=1, scaled by the focus-strength tuner.
                hsv.y = clamp(hsv.y * (1.0 - u_defocus_sat * a_defocus), 0.0, 1.0);
                hsv.z = clamp(hsv.z * (1.0 - u_defocus_val * a_defocus), 0.0, 1.0);
                vec3 col = hsv2rgb(hsv);
                baseCol = col;

                if (u_fr_on > 2.5) {
                    // live-43-A — OUTLINE: the ring + faint fill are drawn at the output below, in this colour.
                    fillRGB = clamp(col, 0.0, 1.0);
                } else if (u_fr_on > 1.5) {
                    // live-50b — GLASS runs after the ground branches (below), on BOTH Maps, from baseCol.
                } else if (u_fr_on > 0.5) {
                    // live-39 — FRESNEL (TestFlight tuner only; u_fr_on = 0 everywhere else → the flat path below).
                    // A dark body near the ground tinted by the orb's colour, with a rim in the orb's colour that
                    // falls off toward the centre: rim = (edge ramp over lk_a.w of the radius)^power. Recedes with
                    // the orb in the focus band. a = (body tint, body darkness, rim brightness, rim width);
                    // b = (power, rim intensity, inner glow, top-left highlight). All global → still one batch.
                    float rr = clamp(d / R, 0.0, 1.0);
                    float fDim = 1.0 - u_defocus_val * a_defocus;
                    vec3 body = mix(u_ground_color, col, lk_a.x) * (1.0 - lk_a.y);
                    float rimT = clamp((rr - (1.0 - lk_a.w)) / max(lk_a.w, 0.001), 0.0, 1.0);
                    float rimF = pow(rimT, lk_b.x) * lk_b.y;
                    vec3 fc = body + col * lk_a.z * rimF * fDim;
                    float cIn = 1.0 - rr;
                    fc += col * lk_b.z * cIn * cIn * fDim;
                    float hs = smoothstep(0.24, 0.0, distance(p, vec2(-0.19, 0.21)));
                    fc += vec3(lk_b.w * hs * hs * fDim);
                    fillRGB = clamp(fc, 0.0, 1.0);
                } else {
                vec2 ldir = normalize(u_light_dir);
                float shade = dot(normalize(p + vec2(1e-4)), ldir);          // 3. sphere-shade (-1..1, volume)
                col *= (1.0 + u_dark_sphere * shade);

                float rim = smoothstep(R - u_rim_width, R, d);               // 2. rim-light (lit edge)
                vec3 rimCol = hsv2rgb(vec3(hsv.x, hsv.y * 0.5, min(1.0, hsv.z + 0.4)));
                col += u_dark_rim * rim * rimCol;

                vec2 specP = ldir * (R * 0.55);                             // 4. specular catch-light
                float spec = smoothstep(u_spec_size, 0.0, distance(p, specP));
                col += u_dark_spec * spec;

                float glowFall = 1.0 - smoothstep(0.0, R, length(p));        // 5. inner glow / emissive bloom
                vec3 glowCol = hsv2rgb(vec3(hsv.x, hsv.y, 1.0));
                col += u_dark_glow * glowFall * glowCol;

                // Brief AS (AR2) — T's AE INNER GLOW: WHITE · Normal · opacity u_ar_glow_op · Softer
                // falloff from the EDGE inward reaching ~0 at Size (a_glow_size, UV; R = 0.5 = orb radius).
                // Recedes with the orb in the focus band (u_defocus_val·a_defocus).
                float edgeIn = clamp((R - d) / max(u_glow_size, 1e-4), 0.0, 1.0);   // 0 edge → 1 at Size inward
                float gf = 1.0 - edgeIn; gf = gf * gf * (3.0 - 2.0 * gf);           // Softer (smoothstep) falloff
                float gDim = 1.0 - u_defocus_val * a_defocus;
                col = mix(col, u_ar_glow_col, u_ar_glow_op * gf * gDim);   // live-39: colour tunable (white = today)

                fillRGB = clamp(col, 0.0, 1.0);
                }
            }

            if (u_fr_on > 1.5 && u_fr_on < 2.5) {
                vec3 col = baseCol;
                // live-40 — GLASS (TestFlight tuner only). live-43: NO refraction — the real background shows through
                // the body: behind-glass dim (A1.w), a family tint heavier toward the rim (glass reads clear face-on and
                // coloured at grazing angles), a frosted lift (lk_b.x); then a soft inner shadow and the additive lights:
                // a broad highlight + rim glint at lk_c.zw (optionally following the tilt), a thin bright edge (optional,
                // with a colour fringe) and the top / bottom rim arcs. a.w = tint; b = (lift, edge, inner shadow,
                // dispersion); c = (highlight size, intensity, centre xy). All global → still one batch.
                float rr = clamp(d / R, 0.0, 1.0);
                float pl = length(p);
                vec2 dir = pl > 0.0001 ? p / pl : vec2(0.0, 1.0);
                float gDim = 1.0 - u_defocus_val * a_defocus;
                vec4 A0 = u_gl_arc[0]; vec4 A1 = u_gl_arc[1];
                float tw = lk_a.w * gDim * mix(0.4, 1.0, rr * rr);
                glT = (1.0 - A1.w) * (1.0 - tw) * (1.0 - lk_b.x);
                glC = (col * tw) * (1.0 - lk_b.x) + vec3(lk_b.x);   // dim (black) → tint → frosted lift, premultiplied
                // live-52 — LENS DOTS (lk_d.w = amount; off = 0 → skipped, today's Glass exactly): part of what shows
                // through becomes the plain ground, with a magnified copy of a plain dot lattice over it — the grid's dots, evaluated
                // analytically in orb-local points (no texture, no field, no warp), M× at the centre and squeezed toward
                // the rim (the source radius runs 1/M → 1.25 radii). A2 = (M, the finer active level's spacing pt, dot
                // radius pt, its opacity), A3 = (dot rgb, the 5× coarser level's opacity) — the grid's own level blend.
                // A lattice cell under ~2 px fades out (no moiré). It rides with the orb → no shimmer while panning.
                vec4 lk_d = u_gl_look[3];
                if (lk_d.w > 0.0) {
                    vec4 A2 = u_gl_arc[2]; vec4 A3 = u_gl_arc[3];
                    float lM = max(A2.x, 1.0);
                    float rs = rr / lM + (1.25 - 1.0 / lM) * rr * rr * rr;
                    vec2 sq = dir * (rs * R) / max(aa, 0.000001);   // the source point, pt from the orb's centre
                    vec2 qf = sq / max(A2.y, 0.5);
                    vec2 qc = qf / 5.0;
                    float fwf = max(fwidth(qf.x), fwidth(qf.y));
                    float fwc = fwf / 5.0;
                    float dF = length(fract(qf + 0.5) - 0.5) * A2.y;   // pt to the nearest dot (source space)
                    float dC = length(fract(qc + 0.5) - 0.5) * A2.y * 5.0;
                    float fpt = max(fwf * A2.y, 0.0001);                 // source pt per pixel
                    float cF = (1.0 - smoothstep(A2.z - fpt, A2.z + fpt, dF)) * A2.w * (1.0 - smoothstep(0.35, 0.6, fwf));
                    float cC = (1.0 - smoothstep(A2.z - fpt, A2.z + fpt, dC)) * A3.w * (1.0 - smoothstep(0.35, 0.6, fwc));
                    float dA = clamp(max(cF, cC), 0.0, 1.0);
                    // the plain ground replaces part of what shows through (the real dots fade), then the magnified
                    // dots sit OVER the body layers, so a heavy tint (the light Map's) doesn't hide them
                    glC += lk_d.w * u_ground_color * glT;
                    glT *= 1.0 - lk_d.w;
                    float kD = lk_d.w * dA;
                    glC = glC * (1.0 - kD) + mix(A3.rgb, col, 0.5 * tw) * kD;
                    glT *= 1.0 - kD;
                }
                vec2 hc = lk_c.zw;
                vec2 ld = normalize(hc + vec2(0.0001));
                float ldd = dot(dir, ld);
                float lit = ldd * 0.5 + 0.5;
                float aaR = 2.0 * aa;                             // ~1px in rr units
                float shK = 1.0 - lk_b.z * smoothstep(0.6, 0.97, rr) * mix(1.0, 0.35, lit);   // inner shadow
                glC *= shK; glT *= shK;
                vec3 gc = vec3(0.0);                              // the additive lights
                float hs = smoothstep(lk_c.x, 0.0, distance(p, hc));
                gc += vec3(lk_c.y * hs * hs * gDim);            // broad highlight
                float rimBand = smoothstep(0.9 - 4.0 * aaR, 1.0 - 2.0 * aaR, rr);
                float glint = pow(max(ldd, 0.0), 6.0) + 0.35 * pow(max(-ldd, 0.0), 6.0);
                gc += vec3(lk_c.y * 1.3 * rimBand * glint * gDim);   // rim glint (+ a faint one opposite)
                float ew = 1.0 - 2.5 * aaR;
                float sh = lk_b.w * 3.0 * aaR;
                vec3 eL = vec3(smoothstep(ew - aaR + sh, ew + sh, rr),
                               smoothstep(ew - aaR, ew, rr),
                               smoothstep(ew - aaR - sh, ew - sh, rr));
                gc += lk_b.y * mix(0.5, 1.0, lit) * gDim * eL * mix(col, vec3(1.0), 0.7);   // thin bright edge (optional)
                // live-41 RIM LIGHT (iOS 27 Liquid Glass): a brighter TOP arc (key) + a softer BOTTOM arc (bounce),
                // centred on the light direction A1.yz (up + the subtle tilt) and its opposite, each fading toward
                // the sides. A0 = (top, bottom, half span rad, thickness); A1.x = softness. Same colour fringe.
                float ca = clamp(dot(dir, A1.yz), -1.0, 1.0);
                float tTop = acos(ca);
                float tBot = 3.14159265 - tTop;
                float hSpan = max(A0.z, 0.01);
                float a0e = hSpan * (1.0 - clamp(A1.x, 0.0, 1.0));
                float angTop = 1.0 - smoothstep(a0e, hSpan + 0.0001, tTop);
                float angBot = 1.0 - smoothstep(a0e, hSpan + 0.0001, tBot);
                float th = max(A0.w, 2.0 * aaR);
                vec3 rad = vec3(smoothstep(1.0 - th + sh, 1.0 - aaR + sh, rr),
                                smoothstep(1.0 - th, 1.0 - aaR, rr),
                                smoothstep(1.0 - th - sh, 1.0 - aaR - sh, rr));
                rad = rad * rad;
                gc += gDim * rad * (A0.x * angTop * mix(col, vec3(1.0), 0.8) + A0.y * angBot * mix(col, vec3(1.0), 0.45));
                // live-52 — CAUSTIC (lk_a.x amount, .y size, .z colour: the orb's colour ↔ white; 0 → skipped): the light
                // the bead focuses on its far side — a soft crescent inside the rim opposite the highlight (follows it).
                if (lk_a.x > 0.0) {
                    vec2 qn = p / R;
                    float cw = max(lk_a.y, 0.02);
                    float cSoft = 0.06 + 0.45 * cw;
                    float cOut = 1.0 - smoothstep(0.97 - cSoft, 0.97, length(qn));
                    float cIn = 1.0 - smoothstep(0.97 - cSoft, 0.97, length(qn - ld * cw));
                    float cres = clamp(cOut - cIn, 0.0, 1.0);
                    gc += mix(col, vec3(1.0), lk_a.z) * (cres * lk_a.x * gDim);
                }
                // live-52 — WINDOW (lk_d.x amount, .y size, .z sharpness; 0 → skipped): a hard-edged rounded-rect specular,
                // a studio window seen in the glass, at the highlight (it rides the highlight position and the tilt).
                if (lk_d.x > 0.0) {
                    float wsz = max(lk_d.y, 0.02);
                    float sdw = sdRoundBox((p - hc) / R, vec2(wsz, wsz * 0.72), wsz * 0.3);
                    float wEdge = mix(0.02 + 0.15 * wsz, 1.2 * aa / R, clamp(lk_d.z, 0.0, 1.0));
                    gc += vec3(lk_d.x * (1.0 - smoothstep(-wEdge, wEdge, sdw)) * gDim);
                }
                glC += gc;
                glOn = 1.0;
            }
            float fa = disc * fillC.a;
            float sa = ring * strokeC.a;
            float outA = sa + fa * (1.0 - sa);
            vec3 outRGB = strokeC.rgb * sa + fillRGB * fa * (1.0 - sa);  // premultiplied, stroke over washed fill
            if (glOn > 0.5) {   // live-43 Glass: the background shows through (transmittance glT)
                outA = sa + disc * (1.0 - glT) * (1.0 - sa);
                outRGB = strokeC.rgb * sa + clamp(glC, 0.0, 1.0) * disc * (1.0 - sa);
            }
            if (u_fr_on > 2.5) {
                // live-43-A — OUTLINE (both grounds): a ring of lk_a.x pt on screen (a_geom.y = 1 pt in uv, so it stays
                // that wide at every zoom; a_geom.x = 2 marks the focused / selected orb → twice as wide), at lk_a.y
                // opacity, over a fill of the same colour at lk_a.z. No halo, no gradient.
                float olW = lk_a.x * aa * (a_geom.x > 1.5 ? 2.0 : 1.0);
                float olRing = clamp(smoothstep(R - olW - aa, R - olW, d) - smoothstep(R - aa, R, d), 0.0, 1.0);
                float rA = olRing * lk_a.y;
                outA = (rA + disc * lk_a.z * (1.0 - rA)) * fillC.a;
                // The light Map's pastel fill would make a near-invisible ring there → the territory colour itself.
                vec3 olC = u_wash_is_light > 0.5 ? fillC.rgb : fillRGB;
                outRGB = olC * outA;
            }
            // Brief AW — LIGHT orb opacity (70% default) lets the dots + pool show through. Premultiplied
            // (rgb, a) × op reduces opacity uniformly. u_orb_opacity = 1 in dark → byte-identical.
            gl_FragColor = vec4(outRGB, outA) * u_orb_opacity;
        }
        """
        let shader = SKShader(source: src)
        shader.attributes = [
            SKAttribute(name: "a_node_color", type: .vectorFloat4),
            SKAttribute(name: "a_stroke_color", type: .vectorFloat4),
            SKAttribute(name: "a_geom", type: .vectorFloat2),
            SKAttribute(name: "a_wash", type: .vectorFloat4),   // rgb = wash pigment, a = peak strength
            SKAttribute(name: "a_defocus", type: .float)        // Brief AS — tilt-shift matte D (0 focus → 1)
        ]
        // u_corner_radius: 0.5 = circle. Held at 0.5 — the morph to rounded square
        // (cornerMin) is retired to dormant; the uniform + sdRoundBox stay inert for
        // revival. u_wash_is_light: 1 = light screen-deepen, 0 = dark darken.
        // Both global → the orb sprites still collapse to one batch.
        shader.uniforms = [
            SKUniform(name: "u_corner_radius", float: 0.5),
            SKUniform(name: "u_wash_is_light", float: 1.0),
            // Dark-mode dimensionality levers (global → one batch). Set once here from
            // the BAKED DarkOrbTuning literals (the tuner + live re-push were deleted).
            SKUniform(name: "u_dark_sat", float: Float(DarkOrbTuning.sat)),
            SKUniform(name: "u_dark_val", float: Float(DarkOrbTuning.val)),
            SKUniform(name: "u_dark_rim", float: Float(DarkOrbTuning.rim)),
            SKUniform(name: "u_rim_width", float: Float(DarkOrbTuning.rimWidth)),
            SKUniform(name: "u_dark_sphere", float: Float(DarkOrbTuning.sphere)),
            SKUniform(name: "u_light_dir", vectorFloat2: vector_float2(Float(DarkOrbTuning.lightDirX), Float(DarkOrbTuning.lightDirY))),
            SKUniform(name: "u_dark_spec", float: Float(DarkOrbTuning.spec)),
            SKUniform(name: "u_spec_size", float: Float(DarkOrbTuning.specSize)),
            SKUniform(name: "u_dark_glow", float: Float(DarkOrbTuning.glow)),
            // Brief AS — Map-comp focus + inner glow (DARK branch only; light ignores these). Init to the
            // MapCompTuning × tuner defaults; `applyMapComp` re-pushes them per frame from the live tuner.
            SKUniform(name: "u_defocus_val", float: MapCompTuning.dim * MapCompTuning.defFocusStrength),
            SKUniform(name: "u_defocus_sat", float: MapCompTuning.desat * MapCompTuning.defFocusStrength),
            SKUniform(name: "u_ar_glow_op",  float: MapCompTuning.defGlowOpacity),
            SKUniform(name: "u_glow_size",   float: MapCompTuning.glowSizeRel),
            // live-39 — the edge glow's colour (white = today) + the Fresnel look (off = today). TestFlight tuner only.
            SKUniform(name: "u_ar_glow_col", vectorFloat3: vector_float3(1, 1, 1)),
            SKUniform(name: "u_fr_on", float: 0),
            // live-40 — the look levers as one mat4 (columns a, b, c, d — see main()). Fresnel, Glass and Outline share it.
            SKUniform(name: "u_gl_look", matrixFloat4x4: simd_float4x4(columns: (vector_float4(0, 0, 0, 0), vector_float4(1, 0, 0, 0),
                                                                                  vector_float4(0.2, 0, -0.16, 0.19), vector_float4(1, 1, 1, 0)))),
            // live-41 — rim arcs + dim: columns (top, bottom, half span, thickness), (softness, light dir xy, dim); cols 2–3 spare.
            // live-43: the refracted grid's copy (u_gl_grid, the a_orb attribute, u_disp_field) is gone → 28 of 31 bindings.
            SKUniform(name: "u_gl_arc", matrixFloat4x4: simd_float4x4(columns: (vector_float4(0, 0, 1, 0.07), vector_float4(0.6, 0, 1, 0),
                                                                                 vector_float4(0, 0, 0, 0), vector_float4(0, 0, 0, 0)))),
            // Brief AT — LIGHT comp levers (light branch only). Dark holds them inert: u_orb_opacity = 1
            // (byte-identical premultiply), and the dark branch never reads the hue/sat/focus/palette/ground.
            // `applyMapComp` re-pushes them per appearance. Rim + pool uniforms were removed at the lock.
            SKUniform(name: "u_light_hue",     float: MapCompTuning.lightHueShift),
            SKUniform(name: "u_light_sat",     float: MapCompTuning.lightSatMul),
            SKUniform(name: "u_light_val_add", float: MapCompTuning.lightValAdd),
            SKUniform(name: "u_light_focus",   float: MapCompTuning.lightFocusBase * MapCompTuning.lightFocus),
            SKUniform(name: "u_orb_opacity",   float: 1.0),
            SKUniform(name: "u_ground_color",  vectorFloat3: Self.lightGroundRGB),
            SKUniform(name: "u_pal_lch",       vectorFloat3: vector_float3(MapCompTuning.palLightness,
                                                                           MapCompTuning.palChroma,
                                                                           MapCompTuning.palHueDeg * .pi / 180))
        ]
        return shader
    }()

    /// hex → straight rgb `vector_float3` (0…1), for shader uniforms. Falls back to mid-grey.
    private static func rgb3(_ hex: String) -> vector_float3 {
        guard let c = UIColor(hex: hex) else { return vector_float3(0.5, 0.5, 0.5) }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return vector_float3(Float(r), Float(g), Float(b))
    }

    private static func rgbaVec(_ c: UIColor) -> vector_float4 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return vector_float4(Float(r), Float(g), Float(b), Float(a))
    }

    /// Push per-node fill/stroke into the shared sprite shader via attributes.
    /// `sw`/`aa` are in uv (sprite spans size=2·radius → 1px = 1/(2·radius) uv).
    private func setOrbSpriteAttributes(_ sprite: SKSpriteNode, fill: UIColor,
                                        stroke: UIColor, lineWidth: CGFloat, radius: CGFloat,
                                        wash: UIColor, washStrength: CGFloat) {
        sprite.setValue(SKAttributeValue(vectorFloat4: Self.rgbaVec(fill)), forAttribute: "a_node_color")
        sprite.setValue(SKAttributeValue(vectorFloat4: Self.rgbaVec(stroke)), forAttribute: "a_stroke_color")
        let denom = Float(max(1, radius * 2))
        sprite.setValue(SKAttributeValue(vectorFloat2: vector_float2(Float(lineWidth) / denom, 1.0 / denom)),
                        forAttribute: "a_geom")
        let w = Self.rgbaVec(wash)   // straight rgb; alpha overridden by the wash peak strength
        sprite.setValue(SKAttributeValue(vectorFloat4: vector_float4(w.x, w.y, w.z, Float(washStrength))),
                        forAttribute: "a_wash")
        // Brief AS — 0 until applyOrbScales sets the per-orb focus matte (dark only; light ignores it).
        sprite.setValue(SKAttributeValue(float: 0), forAttribute: "a_defocus")
    }



    // MARK: - live-43 Aura / live-47 Eclipse (TestFlight tuner only)

    /// Aura and Eclipse — live-47: an EXACT port of the study's aura and (reworked) eclipse branches
    /// (Ops/reference/aura-orb-study.html v5), like Wash: ONE shared SKShader of its own (the orb shader's binding budget is
    /// untouched), u_au col 1.w picks the branch. Per orb its territory's study palette (OrbStudyPalettes; Eclipse gets the
    /// stops sorted dark → light by luma), the study's warped ramp, rim, edge (softness = a fraction of the radius), chromatic
    /// rim and halo, and nothing beyond the study's bound (1 + max(reach, 0.02)·3.2 + softness = the sprite's extent,
    /// a_au_b.w, written with its size by applyOrbSpriteSize). The study's grain is one field over the whole frame, 1 pt
    /// cells on screen: the body's share is here (× coverage), the ground's is the grid's (u_light_ground_on = −grain on
    /// the dark Map). The result over the KNOWN ground (u_au col 3) is emitted premultiplied with alpha = coverage, so it
    /// is exact over the plain ground, the halo adds (alpha 0), and the dots / neighbours show through where the orb is not
    /// opaque. u_au = (spread, warp, softness, halo reach), (rim, fringe, grain, eclipse 0/1), (LOD every orb 0/1, content scale, drift, LOD radius pt),
    /// (ground rgb, Eclipse's arc thickness ÷ the study's — live-51). a_au_a = (stop A rgb, seed), a_au_b = (stop B rgb, this sprite's extent), a_au_c = stop C,
    /// a_au_r = the rim colour.
    private lazy var auraShader: SKShader = {
        let src = """
        float auHash(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
        \(StudyNoise.glsl("au"))
        vec3 auRamp(vec3 a, vec3 b, vec3 c, float t) {
            t = clamp(t, 0.0, 1.0);
            return mix(mix(a, b, smoothstep(0.0, 0.55, t)), c, smoothstep(0.45, 1.0, t));
        }
        float auDisk(float d, float s) { return 1.0 - smoothstep(1.0 - s, 1.0 + s, d); }
        void main() {
            vec4 P0 = u_au[0]; vec4 P1 = u_au[1]; vec4 P2 = u_au[2]; vec4 P3 = u_au[3];
            float scale = max(P2.y, 1.0);
            float ext = a_au_b.w;
            // live-48 level of detail: an orb under P2.w pt radius on screen (Eclipse 28; Aura 0 = off) draws the plain ramp
            // (no warp), fading in over 6 pt so a zoom never pops; P2.x = 1 → every orb (Low Power / thermal ≥ serious).
            float rPt = 1.0 / (max(fwidth(v_tex_coord.x), 0.000001) * 2.0 * ext * scale);   // the orb's radius on screen, pt
            float lod = P2.x > 0.5 ? 0.0 : (P2.w > 0.0 ? smoothstep(P2.w - 3.0, P2.w + 3.0, rPt) : 1.0);
            float spread = P0.x; float warp = P0.y * lod; float s = P0.z; float reachK = P0.w;
            float rimK = P1.x; float fringe = P1.y; float grain = P1.z; bool ecl = P1.w > 0.5;
            vec3 bg = P3.rgb;
            vec2 q = (v_tex_coord - vec2(0.5)) * (2.0 * ext);   // orb radii, y up (this sprite's own extent)
            float d = length(q);
            float reach = max(reachK, 0.02);
            vec3 A = a_au_a.rgb; vec3 B = a_au_b.rgb; vec3 C = a_au_c.rgb; vec3 R = a_au_r.rgb;
            float seed = a_au_a.w;

            vec2 w = q * 0.62 + vec2(seed * 13.1, seed * 7.7);
            vec2 dr = u_time * vec2(0.05, 0.032) * P2.z;
            vec2 n = vec2(0.0);
            if (lod > 0.0) { n = vec2(auNV(texture2D(u_noise, auUV(w + dr))), auNV(texture2D(u_noise, auUV(w * 1.15 + vec2(5.2, 1.3) - dr)))) - vec2(0.4); }
            vec2 qw = q + warp * n * 1.8;
            float ang = seed * 6.2831853;
            vec2 dir = vec2(cos(ang), sin(ang));
            float t = dot(qw, dir) * 0.5 * spread + 0.5;
            t += 0.3 * warp * sin(dot(qw, vec2(-dir.y, dir.x)) * 1.9 + seed * 11.0);

            // halo (dark ground: added)
            float hd = max(d - 1.0, 0.0) / reach;
            float h = reachK < 0.005 ? 0.0 : exp(-hd * hd * 1.5);
            vec3 hc; float hk;
            if (!ecl) { hc = mix(R, (A + B + C) / 3.0, 0.45); hk = 1.0; }
            else { hc = R; hk = 0.7 + 0.45 * abs(q.y) / max(d, 0.001); }
            vec3 halo = hc * h * 0.55 * hk;

            vec3 body;
            if (!ecl) {
                body = auRamp(A, B, C, t);
                float rb = smoothstep(0.62, 1.02, d);
                body = mix(body, R, rb * rb * rimK);
                float z = sqrt(max(0.0, 1.0 - min(d * d, 1.0)));
                body *= 0.9 + 0.14 * z;
            } else {
                float vv = 0.5 - 0.5 * (q.y + warp * n.y * 0.35);   // 0 top, 1 bottom
                vec3 glow = auRamp(A, B, C, smoothstep(0.28, 1.0, vv) * spread);
                float dk = pow(1.0 - smoothstep(0.0, 0.62, vv), 1.5);
                body = mix(glow, vec3(0.012, 0.01, 0.03), dk);
                float rb = smoothstep(0.7, 1.02, d) * smoothstep(0.15, 0.6, vv);
                body = mix(body, min(R * 1.15, vec3(1.0)), rb * rimK);
                // live-51 amendment — Arc thickness: the occluder's offset and radius gap × P3.w (1 = the study's: −0.07, 0.95)
                float occ = auDisk(length(q - vec2(0.0, -0.07) * P3.w) / (0.95 + 0.05 * (1.0 - P3.w)), s * 0.6);
                float cres = (1.0 - occ) * smoothstep(0.0, 0.55, q.y / max(d, 0.001));
                body = mix(body, vec3(1.0, 0.93, 0.84), cres * clamp(rimK * 1.6, 0.0, 1.0));
            }
            // chromatic rim: the edge at three radii, one per channel
            float f = fringe * 0.045;
            vec3 a3 = vec3(auDisk(d * (1.0 - f), s), auDisk(d, s), auDisk(d * (1.0 + f), s));
            vec3 col = mix(bg + halo, body, a3);
            float am = max(a3.r, max(a3.g, a3.b));

            // the study's grain, 1 pt cells on screen (the ground's share is the grid's)
            vec2 gp = floor(gl_FragCoord.xy / scale);
            float g = auHash(gp * 1.37 + 3.1) - 0.5;
            float g2 = auHash(gp.yx * 0.91 + 7.7) - 0.5;
            col += (vec3(g) + vec3(g2, -g2, g2) * 0.25) * grain * 0.1 * am;

            vec3 outRGB = max(clamp(col, 0.0, 1.0) - bg * (1.0 - am), vec3(0.0));
            // nothing beyond the study's bound (= this sprite's extent; the square's corners). SKShader turns
            // gl_FragColor into the return value, so no early return.
            gl_FragColor = vec4(outRGB, am) * step(d, ext);
        }
        """
        let shader = SKShader(source: src)
        shader.attributes = [
            SKAttribute(name: "a_au_a", type: .vectorFloat4),
            SKAttribute(name: "a_au_b", type: .vectorFloat4),
            SKAttribute(name: "a_au_c", type: .vectorFloat4),
            SKAttribute(name: "a_au_r", type: .vectorFloat4),
        ]
        shader.uniforms = [SKUniform(name: "u_au", matrixFloat4x4: matrix_identity_float4x4),
                           SKUniform(name: "u_noise", texture: StudyNoise.texture)]   // live-48 — the fbm, one lookup each
        return shader
    }()

    /// "" = no orb wears Aura / Eclipse; otherwise what the sprites were last styled with (look / extent / count).
    private var auraStyleKey = ""
    /// The drift is on (and showing) → the Map renders at ≥ 30 fps.
    private var auraDriftOn = false
    /// live-47 — Aura or Eclipse is the one showing (they share the shader and the sprites' attributes).
    private var auraIsEclipse = false

    /// Per frame on the dark Map: swap every orb to the Aura / Eclipse shader (or back), restyle when the look, the extent
    /// or the orbs change, push the levers.
    private func syncAura(_ m: MapDarkTuning?, eclipse: Bool = false) {
        guard let m else {
            auraDriftOn = false
            if !auraStyleKey.isEmpty {
                auraStyleKey = ""
                for (id, node) in nodeSprites { if let sp = node as? SKSpriteNode { unstyleAuraSprite(sp, nodeID: id) } }
            }
            return
        }
        let v: any StudyOrbLook = eclipse ? m.eclipse : m.aura
        auraDriftOn = v.drift
        auraIsEclipse = eclipse
        let ext = v.spriteExtent
        let ground: vector_float3 = currentIsLight ? Self.lightGroundRGB : TunerHSL(hex: m.fieldHex).simd
        let u = simd_float4x4(columns: (
            vector_float4(Float(v.spread), Float(v.warp), Float(v.softness), Float(v.haloReach)),
            vector_float4(Float(v.rim), Float(v.fringe), Float(v.grain), eclipse ? 1 : 0),
            vector_float4(lodAllOrbs ? 1 : 0, Float(glyphContentScale), v.drift ? 1 : 0,
                          Float(eclipse ? Self.lodRadiusPt : Self.auraLodRadiusPt)),
            vector_float4(ground.x, ground.y, ground.z, eclipse ? m.eclipse.arcScale : 1)))   // live-51: col 3.w = Eclipse's arc
        if let uu = auraShader.uniforms.first, uu.matrixFloat4x4Value != u { uu.matrixFloat4x4Value = u }
        let key = "\(eclipse)|\(ext)|\(nodeSprites.count)"
        guard key != auraStyleKey else { return }
        let rebuild = auraStyleKey.isEmpty || auraStyleKey == "stale" || !auraStyleKey.hasSuffix("|\(nodeSprites.count)")
        auraStyleKey = key
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        if rebuild || studyFamilyOf.isEmpty { buildStudyFamilies(byID: byID) }
        for (id, node) in nodeSprites {
            guard let sp = node as? SKSpriteNode else { continue }
            styleAuraSprite(sp, nodeID: id, extent: ext)
        }
        #if DEBUG
        auditTitleInkIfAsked(m, byID: byID)
        #endif
    }

    private func styleAuraSprite(_ sp: SKSpriteNode, nodeID: String, extent e: Double) {
        applyOrbSpriteSize(sp, nodeID: nodeID, extent: CGFloat(e))
        if sp.shader !== auraShader { sp.shader = auraShader }
        let st = studyStops(nodeID: nodeID, sorted: auraIsEclipse)
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.a, st.seed)), forAttribute: "a_au_a")
        // .w = THIS sprite's extent (live-44): the shader maps the sprite to ± extent orb radii from the extent the
        // sprite was actually sized with — a per-orb attribute, not the shared uniform.
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.b, Float(e))), forAttribute: "a_au_b")
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.c, 0)), forAttribute: "a_au_c")
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.r, 0)), forAttribute: "a_au_r")
    }

    private func unstyleAuraSprite(_ sp: SKSpriteNode, nodeID: String) {
        applyOrbSpriteSize(sp, nodeID: nodeID, extent: 1)
        if sp.shader !== orbSpriteShader { sp.shader = orbSpriteShader }
    }

    // MARK: - live-47 the study's 12 territory palettes (Aura, Eclipse, Wash)

    /// Each orb's study family (OrbStudyPalettes.families index), rebuilt when the orbs or the territories change.
    private var studyFamilyOf: [String: Int] = [:]

    /// Territory → family ONE-TO-ONE by hue (OrbStudyPalettes.assign: both sorted by hue, the placement with the least total
    /// hue distance); an orb outside every territory takes the family nearest its own Map colour's hue. A territory's hue
    /// = the OKLCH hue of its colour. DEBUG logs `[STUDYPAL]` (territory slots + hues + family names only).
    private func buildStudyFamilies(byID: [String: Node]) {
        var terrHue: [Int: Double] = [:]
        var nodeTerr: [String: Int] = [:]
        for id in nodeSprites.keys {
            guard let slot = territorySlots[id], let node = byID[id] else { continue }
            nodeTerr[id] = slot
            if terrHue[slot] == nil { terrHue[slot] = (Self.oklch(bubbleColor(for: node)).h + 360).truncatingRemainder(dividingBy: 360) }
        }
        let fam = OrbStudyPalettes.assign(territoryHues: terrHue)
        var out: [String: Int] = [:]
        var loose = 0
        for id in nodeSprites.keys {
            if let f = nodeTerr[id].flatMap({ fam[$0] }) { out[id] = f; continue }
            loose += 1
            let h = byID[id].map { (Self.oklch(bubbleColor(for: $0)).h + 360).truncatingRemainder(dividingBy: 360) } ?? 0
            out[id] = OrbStudyPalettes.nearest(hue: h)
        }
        studyFamilyOf = out
        #if DEBUG
        if let (id, f) = swatchFamily { studyFamilyOf[id] = f }   // pro-build `-MapSwatch`: the swatch orb's fixed family
        let fs = OrbStudyPalettes.families
        let lines = terrHue.sorted { $0.value < $1.value }.map { slot, h -> String in
            let f = fam[slot] ?? 0
            return String(format: "t%d %.0f°→%@ %.0f° (Δ%.0f°)", slot, h, fs[f].name, fs[f].hue, OrbStudyPalettes.hueDist(h, fs[f].hue))
        }
        let total = terrHue.reduce(0.0) { $0 + OrbStudyPalettes.hueDist($1.value, fs[fam[$1.key] ?? 0].hue) }
        let used = Set(fam.values).count
        NSLog("[STUDYPAL] territories=%d families-used=%d total-Δhue=%.0f° %@", terrHue.count, used, total, lines.joined(separator: " · "))
        NSLog("[STUDYPAL] orbs=%d outside a territory=%d (nearest family by their own hue)", nodeSprites.count, loose)
        #endif
    }

    /// An orb's study stops a, b, c + rim; `sorted` (Eclipse) orders a, b, c by luma, dark → light, as the study does.
    private func studyStops(nodeID: String, sorted: Bool)
        -> (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, r: SIMD3<Float>, seed: Float) {
        let seed = Float(stableHash(nodeID) % 10_000) / 10_000
        let f = OrbStudyPalettes.families[studyFamilyOf[nodeID] ?? 0]
        var st = [f.a, f.b, f.c]
        if sorted { st.sort { OrbStudyPalettes.lum($0) < OrbStudyPalettes.lum($1) } }
        return (st[0], st[1], st[2], f.r, seed)
    }

    // MARK: - live-46 Wash (the light Map's half of the Pro "Aura" look; TestFlight tuner only)

    /// The Wash look — the study's `wash` branch (Ops/reference/aura-orb-study.html v2), ported line for line into its own
    /// SKShader, drawn with SKBlendMode.multiply: the shader emits 1 − absorb·coverage per channel (1 = no change outside
    /// the ink), so the pigment multiplies into the ground — and into overlapping orbs — exactly as the study's
    /// `col *= 1 − absorb·cov`. (1.0r S1e: now that multiply is done in the shader over the dot-free ground and drawn with
    /// the alpha blend; see `makeWashShader`.) Per orb: the study family's 3-stop ramp warped by two fbm fields, lifted 14% toward white;
    /// bleed (an angle-seeded wobble of the radius), misregistration (per-channel discs offset by (0.75, −0.55)·misreg·
    /// 0.035), edge pooling, bloom, and granulation in ORB-LOCAL on-screen points (q × the orb's on-screen radius from
    /// fwidth(v_tex_coord) ÷ the content scale), so it rides with the orb and never swims. The paper fibres + grain are
    /// the GROUND's (BackgroundGridNode, u_light_ground_on = 1 + paper). Sprite extent = the study's bound (a_au_b.w).
    /// u_wa = (spread, warp, softness, bleed), (pooling, misregistration, paper, 0), (LOD every orb 0/1, content scale, 0, LOD radius pt), 0.
    /// a_au_a = (stop A rgb, seed), a_au_b = (stop B rgb, this sprite's extent), a_au_c = stop C.
    /// 1.0r S1e — built in variants: nil = the pre-S1e source exactly (SKBlendMode.multiply; the DEBUG pre-fix A/B), or a
    /// `GroundVariant`: the multiply let the dot grid through the body, so the shader rebuilds the dot-free ground
    /// (`groundRebuildGLSL`, shared with Riso), lays the same pigment over it (G · (1 − absorb · cov)) and goes out
    /// premultiplied with alpha = the cover, drawn with the alpha blend: out = T(G) − G·(1 − a) is exactly the old multiply
    /// over plain ground for ANY cover a, and the dots under the body (dst − G) are scaled by (1 − a) = gone. (Where two
    /// Wash bodies overlap, the upper one now covers the lower instead of multiplying into it; the Map keeps orbs apart.)
    static func makeWashShader(_ g: GroundVariant?) -> SKShader {
        let out = g.map { g in "            vec3 bg = u_wa[3].rgb;   // the dark-Map fallback of the shared ground (Wash draws on the light Map only)\n"
            + Self.groundRebuildGLSL(g) + "\n" + """
                    vec3 mul = vec3(1.0) - absorb * cov;   // the study's multiply, unchanged
                    // full cover from the rim's mid-point in; the result over plain ground doesn't depend on the cover
                    float cover = min(1.0, 2.0 * max(cov.r, max(cov.g, cov.b)));
                    cover = max(cover, 1.0 - min(mul.r, min(mul.g, mul.b)));   // keeps G·(mul − 1 + a) ≥ 0
                    gl_FragColor = vec4(G * (mul - vec3(1.0) + cover), cover);
        """ } ?? "    gl_FragColor = vec4(vec3(1.0) - absorb * cov, 1.0);"   // the pre-S1e line, byte for byte
        let src = """
        float waHash(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
        float waNoise(vec2 p) {
            vec2 i = floor(p); vec2 f = fract(p); vec2 u = f * f * (3.0 - 2.0 * f);
            return mix(mix(waHash(i), waHash(i + vec2(1.0, 0.0)), u.x), mix(waHash(i + vec2(0.0, 1.0)), waHash(i + vec2(1.0, 1.0)), u.x), u.y);
        }
        \(StudyNoise.glsl("wa"))
        vec3 waRamp(vec3 a, vec3 b, vec3 c, float t) {
            t = clamp(t, 0.0, 1.0);
            return mix(mix(a, b, smoothstep(0.0, 0.55, t)), c, smoothstep(0.45, 1.0, t));
        }
        float waDisk(float d, float s) { return 1.0 - smoothstep(1.0 - s, 1.0 + s, d); }
        void main() {
            vec4 P0 = u_wa[0]; vec4 P1 = u_wa[1]; vec4 P2 = u_wa[2];
            float spread = P0.x; float warp = P0.y; float s = P0.z; float bleed = P0.w;
            float pooling = P1.x; float misreg = P1.y; float paper = P1.z;
            float scale = max(P2.y, 1.0);
            float ext = a_au_b.w;
            vec2 q = (v_tex_coord - vec2(0.5)) * (2.0 * ext);   // orb radii, y up
            float d = length(q);
            float rPt = 1.0 / (max(fwidth(v_tex_coord.x), 0.000001) * 2.0 * ext * scale);   // the orb's radius on screen, pt
            // live-48 level of detail (as Aura): under ~28 pt radius no bleed and no granulation, faded over 6 pt.
            float lod = P2.x > 0.5 ? 0.0 : (P2.w > 0.0 ? smoothstep(P2.w - 3.0, P2.w + 3.0, rPt) : 1.0);
            vec3 A = a_au_a.rgb; vec3 B = a_au_b.rgb; vec3 C = a_au_c.rgb;
            float seed = a_au_a.w;

            vec2 w = q * 0.62 + vec2(seed * 13.1, seed * 7.7);
            vec2 n = vec2(waNV(texture2D(u_noise, waUV(w))), waNV(texture2D(u_noise, waUV(w * 1.15 + vec2(5.2, 1.3))))) - vec2(0.4);
            vec2 qw = q + warp * n * 1.8;
            float ang = seed * 6.2831853;
            vec2 dir = vec2(cos(ang), sin(ang));
            float t = dot(qw, dir) * 0.5 * spread + 0.5;
            t += 0.3 * warp * sin(dot(qw, vec2(-dir.y, dir.x)) * 1.9 + seed * 11.0);

            vec3 pig = mix(waRamp(A, B, C, t), vec3(1.0), 0.14);
            float e = 0.0; float gran = 0.0;
            if (lod > 0.0) {
                // (cos, sin) of the angle = q / |q| (the study's atan → cos / sin, without the trig)
                e = waNV(texture2D(u_noise, waUV(q / max(d, 0.000001) * 2.2 + vec2(seed * 9.0) + q * 0.8))) - 0.42;
                gran = waNoise(q * rPt * 0.55 + vec2(seed * 40.0)) - 0.5;
            }
            float rr = 1.0 + bleed * lod * 0.11 * e;
            float dn = d / rr;
            vec2 off = vec2(0.75, -0.55) * misreg * 0.035;
            vec3 cov = vec3(waDisk(length(q + off) / rr, s), waDisk(dn, s), waDisk(length(q - off) / rr, s));
            float pq = (dn - 0.975) / max(0.035, s * 0.9);
            float pool = exp(-pq * pq) * pooling;
            float bloom = 0.88 + 0.3 * n.x;
            float dens = (0.6 * bloom + 0.5 * pool) * (1.0 - paper * 0.45 * gran * lod);
            vec3 absorb = clamp((vec3(1.0) - pig) * dens, 0.0, 1.0);
        \(out)
        }
        """
        let shader = SKShader(source: src)
        shader.attributes = [
            SKAttribute(name: "a_au_a", type: .vectorFloat4),
            SKAttribute(name: "a_au_b", type: .vectorFloat4),
            SKAttribute(name: "a_au_c", type: .vectorFloat4),
        ]
        shader.uniforms = [SKUniform(name: "u_wa", matrixFloat4x4: matrix_identity_float4x4),
                           SKUniform(name: "u_noise", texture: StudyNoise.texture)]   // live-48 — the fbm, one lookup each
        if let g { shader.uniforms += Self.groundRebuildUniforms(g) }   // 1.0r S1e — the grid's ground (syncGroundRebuild)
        return shader
    }
    /// 1.0r S1e — the Wash variant drawn now (nil = pre-fix, DEBUG A/B only) and its shaders.
    private var washVariant: GroundVariant? = GroundVariant()
    private var washShaders: [GroundVariant?: SKShader] = [:]
    private var washShader: SKShader {
        if let s = washShaders[washVariant] { return s }
        let s = Self.makeWashShader(washVariant)
        washShaders[washVariant] = s
        return s
    }

    /// "" = no orb wears Wash; otherwise what the Wash sprites were last styled with.
    private var washStyleKey = ""

    /// Per frame on the light Map while a Pro look (Aura / Eclipse) is chosen: swap every orb to the Wash shader (or back),
    /// restyle when the colours / extent / orb count change, push the levers and the ground's paper.
    private func syncWash(_ m: MapDarkTuning?) {
        guard let m else {
            if !washStyleKey.isEmpty {
                washStyleKey = ""
                for (id, node) in nodeSprites { if let sp = node as? SKSpriteNode { unstyleWashSprite(sp, nodeID: id) } }
            }
            return
        }
        let w = m.wash
        // 1.0r S1e — the dot-free ground under the body (the DEBUG pre-fix A/B keeps the multiply)
        #if DEBUG
        let legacy = Self.dotsLegacyDebug
        #else
        let legacy = false
        #endif
        washVariant = legacy ? nil : groundRebuildVariant()
        let lg = Self.lightGroundRGB
        let u = simd_float4x4(columns: (
            vector_float4(Float(w.spread), Float(w.warp), Float(w.softness), Float(w.bleed)),
            vector_float4(Float(w.pooling), Float(w.misregistration), Float(w.paper), 0),
            vector_float4(lodAllOrbs ? 1 : 0, Float(glyphContentScale), 0, Float(Self.lodRadiusPt)),
            vector_float4(lg.x, lg.y, lg.z, 0)))   // 1.0r S1e: col 3 = the ground (`bg` of the shared ground code)
        if let uu = washShader.uniforms.first, uu.matrixFloat4x4Value != u { uu.matrixFloat4x4Value = u }
        let ext = w.spriteExtent
        let vk = washVariant.map { "g\($0.field ? 1 : 0)\($0.sheen ? 1 : 0)\($0.gradient ? 1 : 0)" } ?? "legacy"
        let key = "\(vk)|\(ext)|\(nodeSprites.count)"
        guard key != washStyleKey else { return }
        let rebuild = washStyleKey.isEmpty || washStyleKey == "stale" || !washStyleKey.hasSuffix("|\(nodeSprites.count)")
        washStyleKey = key
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        if rebuild || studyFamilyOf.isEmpty { buildStudyFamilies(byID: byID) }
        #if DEBUG
        auditTitleInkIfAsked(m, byID: byID)
        #endif
        for (id, node) in nodeSprites {
            guard let sp = node as? SKSpriteNode else { continue }
            styleWashSprite(sp, nodeID: id, extent: ext)
        }
        syncGroundRebuild()   // a fresh variant's ground uniforms, this frame
    }

    private func styleWashSprite(_ sp: SKSpriteNode, nodeID: String, extent e: Double) {
        applyOrbSpriteSize(sp, nodeID: nodeID, extent: CGFloat(e))
        if sp.shader !== washShader { sp.shader = washShader }
        let blend: SKBlendMode = washVariant == nil ? .multiply : .alpha   // 1.0r S1e (was multiply)
        if sp.blendMode != blend { sp.blendMode = blend }
        let st = studyStops(nodeID: nodeID, sorted: false)
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.a, st.seed)), forAttribute: "a_au_a")
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.b, Float(e))), forAttribute: "a_au_b")
        sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.c, 0)), forAttribute: "a_au_c")
    }

    private func unstyleWashSprite(_ sp: SKSpriteNode, nodeID: String) {
        applyOrbSpriteSize(sp, nodeID: nodeID, extent: 1)
        if sp.shader !== orbSpriteShader { sp.shader = orbSpriteShader }
        if sp.blendMode != .alpha { sp.blendMode = .alpha }
    }

    // MARK: - live-49 Light Glass, Riso, Gradient (the study's v7 glass + cheap branches; TestFlight tuner only)

    /// The study's v7 `glass` branch (Light Glass, the light Map's half of Glass) and its `cheap` branch (Riso, Gradient,
    /// both Maps), ported line for line into ONE SKShader of their own; u_s2 col 1.w picks the branch (3 glass · 5 riso ·
    /// 6 gradient). Blending, so each is exact over whatever is under it:
    /// - Gradient: the ramp over the disc, premultiplied alpha = coverage (the study's mix(col, body, disc)).
    /// - Riso: two flat ink plates (the second offset by the misregistration and cut by a soft shape) — on the light Map
    ///   the study's `col *= 1 − (1 − ink)·c` (multiply), on the dark Map its screen. 1.0r S1c: computed in the shader over
    ///   the grid's own ground (no dots) and drawn with the alpha blend, so the dot grid no longer shows through the body
    ///   (SKBlendMode.multiply / .screen passed everything under the orb, dots included); same colours on plain ground.
    ///   The speckle is one octave of value noise in screen points, kept as maths (4 hashes) so its cells are the study's
    ///   everywhere (a tiling texture repeats past its window: port check 1.4 / 255 vs 0.0x).
    /// - Light Glass: the ground frosted, tinted and lit, a tinted edge line, a white arc + glint, and a soft shadow off the
    ///   body; computed over the KNOWN ground (u_s2 col 3) and emitted premultiplied (alpha = the body + the shadow), like
    ///   Aura. Its two fbm (the tint's "little life") are noise-texture lookups; under the level-of-detail radius they fade.
    /// The study's frame grain: the body's share here (× coverage), the ground's in the grid (u_grain_cfg).
    /// u_s2 = (spread, warp, softness, reach), (rim, fringe, grain, mode), (LOD every orb 0/1, content scale, dark 0/1,
    /// LOD radius pt), (ground rgb, 0). a_au_a = (stop A rgb, seed), a_au_b = (stop B rgb, extent), a_au_c = stop C.
    /// 1.0r S1c — built in variants (`Study2Variant`): `.legacy` is the pre-S1c source exactly (Gradient and Light Glass
    /// draw with it; so does the DEBUG pre-fix Riso); Riso draws with a ground variant that reads the warp field and
    /// computes the sheen only when they draw (code that is only skipped by a branch still costs: measured +0.09 ms).
    static func makeStudy2Shader(_ v: Study2Variant) -> SKShader {
        let risoOut = v.risoGround ? risoGroundGLSL(v) : """
                    if (dark) { outc = vec4(vec3(1.0) - (vec3(1.0) - i1 * c1) * (vec3(1.0) - i2 * c2 * 0.85), 1.0); }   // screen
                    else { outc = vec4((vec3(1.0) - (vec3(1.0) - i1) * c1 * 0.92) * (vec3(1.0) - (vec3(1.0) - i2) * c2 * 0.85), 1.0); }   // multiply
        """
        let tail = v.risoGround ? "" : " + vec4(riso && !dark ? 1.0 - step(d, ext) : 0.0)"
        let src = """
        float s2Hash(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
        float s2Noise(vec2 p) {
            vec2 i = floor(p); vec2 f = fract(p); vec2 u = f * f * (3.0 - 2.0 * f);
            return mix(mix(s2Hash(i), s2Hash(i + vec2(1.0, 0.0)), u.x), mix(s2Hash(i + vec2(0.0, 1.0)), s2Hash(i + vec2(1.0, 1.0)), u.x), u.y);
        }
        \(StudyNoise.glsl("s2"))
        vec3 s2Ramp(vec3 a, vec3 b, vec3 c, float t) {
            t = clamp(t, 0.0, 1.0);
            return mix(mix(a, b, smoothstep(0.0, 0.55, t)), c, smoothstep(0.45, 1.0, t));
        }
        float s2Disk(float d, float s) { return 1.0 - smoothstep(1.0 - s, 1.0 + s, d); }
        void main() {
            vec4 P0 = u_s2[0]; vec4 P1 = u_s2[1]; vec4 P2 = u_s2[2]; vec4 P3 = u_s2[3];
            float spread = P0.x; float warp = P0.y; float s = P0.z; float reachK = P0.w;
            float rimK = P1.x; float fringe = P1.y; float grain = P1.z; float mode = P1.w;
            bool glass = mode < 4.0; bool riso = abs(mode - 5.0) < 0.5;
            float scale = max(P2.y, 1.0); bool dark = P2.z > 0.5;
            vec3 bg = P3.rgb;
            float ext = a_au_b.w;
            vec2 q = (v_tex_coord - vec2(0.5)) * (2.0 * ext);   // orb radii, y up
            float d = length(q);
            vec3 A = a_au_a.rgb; vec3 B = a_au_b.rgb; vec3 C = a_au_c.rgb;
            float seed = a_au_a.w;
            vec2 pt = gl_FragCoord.xy / scale;                  // on-screen points (the study's pt)
            float rPt = 1.0 / (max(fwidth(v_tex_coord.x), 0.000001) * 2.0 * ext * scale);
            float lod = P2.x > 0.5 ? 0.0 : (P2.w > 0.0 ? smoothstep(P2.w - 3.0, P2.w + 3.0, rPt) : 1.0);
            float g = s2Hash(floor(pt) * 1.37 + 3.1) - 0.5;
            float aq = max(fwidth(d), 0.0001);                  // ~1 px in orb radii (live-50, Light Glass's arcs)
            vec4 outc;
            if (!glass) {
                // ---- the study's EASY looks: no fbm. Stops arrive sorted dark -> light. ----
                float ang = seed * 6.2831853; vec2 dir = vec2(cos(ang), sin(ang)); vec2 per = vec2(-dir.y, dir.x);
                float tt = dot(q, dir) * 0.5 * spread + 0.5 + 0.22 * warp * sin(dot(q, per) * 2.2 + seed * 11.0);
                float z = sqrt(max(0.0, 1.0 - min(d * d, 1.0)));
                vec3 nrm = vec3(q, z); float nl = dot(nrm, normalize(vec3(-0.45, 0.55, 0.7)));   // light from upper left
                if (riso) {
                    float cut = smoothstep(0.5 - 0.04 - s * 2.0, 0.5 + 0.04 + s * 2.0, tt);
                    vec2 off = vec2(0.7, -0.6) * fringe * 0.04;
                    float c1 = s2Disk(d, s); float c2 = s2Disk(length(q + off), s) * cut * reachK;
                    float sp = s2Noise(pt * 0.9 + vec2(seed * 31.0));   // one octave (4 hashes): the study's own cells everywhere
                    float spk = 1.0 - grain * 0.5 * smoothstep(0.55, 0.85, sp);
                    c1 *= rimK * spk; c2 *= rimK * spk;
                    vec3 i1 = B; vec3 i2 = dark ? C : A;
        \(risoOut)
                } else {
                    vec3 body = s2Ramp(A, B, C, tt);
                    body *= mix(1.0, 0.78 + 0.34 * max(nl, 0.0), rimK);
                    vec2 sq = q - vec2(-0.35, 0.42); body = mix(body, vec3(1.0), exp(-dot(sq, sq) * 7.0) * reachK * 0.35);
                    float rl = exp(-pow((d - 0.965) / 0.025, 2.0)); body = mix(body, mix(body, vec3(1.0), 0.6), rl * fringe);
                    float a = s2Disk(d, s);
                    outc = vec4(clamp(body + vec3(g) * grain * 0.06, 0.0, 1.0) * a, a);
                }
            } else {
                // ---- LIGHT GLASS: frosted, tinted, lifted off the paper (over the known ground) ----
                vec2 w = q * 0.62 + vec2(seed * 13.1, seed * 7.7);
                vec2 n = vec2(0.0);
                if (lod > 0.0) { n = (vec2(s2NV(texture2D(u_noise, s2UV(w))), s2NV(texture2D(u_noise, s2UV(w * 1.15 + vec2(5.2, 1.3))))) - vec2(0.4)) * lod; }
                vec2 qw = q + warp * n * 1.8;
                float ang = seed * 6.2831853;
                vec2 dir = vec2(cos(ang), sin(ang));
                float t = dot(qw, dir) * 0.5 * spread + 0.5;
                t += 0.3 * warp * sin(dot(qw, vec2(-dir.y, dir.x)) * 1.9 + seed * 11.0);
                vec3 tc = s2Ramp(A, B, C, mix(0.5, t, 0.45));
                float ds = length(q - vec2(0.0, -0.09));
                float sh = (1.0 - smoothstep(0.82, 1.18 + reachK * 0.35, ds)) * reachK;
                float cov = s2Disk(d, s);
                float S = 1.0 - 0.2 * sh * (1.0 - cov);
                vec3 col = bg * S;
                vec3 gg = mix(col, vec3(1.0), 0.18 + 0.5 * warp);
                gg = mix(gg, gg * mix(vec3(1.0), tc, 0.85), spread * 0.55);
                gg += 0.05 * smoothstep(-0.3, 0.9, q.y);
                float caus = smoothstep(0.45, 1.0, d) * smoothstep(0.15, -0.85, q.y);
                gg = mix(gg, mix(tc, vec3(1.0), 0.25), caus * 0.45 * spread);
                // live-50 — dark Glass's controls (u_s2b), each a no-op at its default: B0 = (top arc, bottom arc, half
                // span rad, thickness), B1 = (arc softness, light dir xy, colour fringe), B2 = (glint 1/size², inner
                // shadow, glint offset xy from the tilt).
                vec4 B0 = u_s2b[0]; vec4 B1 = u_s2b[1]; vec4 B2 = u_s2b[2];
                vec2 ldir = B1.yz;                              // (0, 1) unless the tilt leans it
                vec2 qd = q / max(d, 0.001);
                float lit = dot(qd, ldir) * 0.5 + 0.5;
                if (B2.y > 0.0) { gg *= 1.0 - B2.y * smoothstep(0.6, 0.97, d) * mix(1.0, 0.35, lit); }   // inner shadow (0 = none)
                vec3 fr = vec3(1.0 + B1.w * 0.012, 1.0, 1.0 - B1.w * 0.012);         // colour fringe: one radius per channel
                float ebw = 0.016 + s * 0.6;
                vec3 eb = B1.w > 0.0 ? exp(-pow((d * fr - vec3(0.982)) / ebw, vec3(2.0)))
                                     : vec3(exp(-pow((d - 0.982) / ebw, 2.0)));
                gg = mix(gg, gg * mix(vec3(1.0), tc, 0.9) * 0.8, eb * fringe);
                float arc = exp(-pow((d - 0.92) / 0.045, 2.0)) * smoothstep(0.2, 0.95, dot(qd, ldir));
                gg = mix(gg, vec3(1.0), arc * rimK);
                vec2 gq = q - vec2(-0.38, 0.52) - B2.zw;
                gg = mix(gg, vec3(1.0), exp(-dot(gq, gq) * B2.x) * rimK * 0.85);
                if (B0.x + B0.y > 0.0 && d > 1.0 - max(B0.w, 2.0 * aq) - 0.02) {   // only in the rim band
                    // rim light: dark Glass's top (key) + bottom (bounce) arcs, WHITE and screened (light catching the rim)
                    float ca = clamp(dot(qd, ldir), -1.0, 1.0);
                    float tTop = acos(ca); float tBot = 3.14159265 - tTop;
                    float hSpan = max(B0.z, 0.01);
                    float a0e = hSpan * (1.0 - clamp(B1.x, 0.0, 1.0));
                    float angTop = 1.0 - smoothstep(a0e, hSpan + 0.0001, tTop);
                    float angBot = 1.0 - smoothstep(a0e, hSpan + 0.0001, tBot);
                    float th = max(B0.w, 2.0 * aq);
                    vec3 rr3 = d * fr;
                    vec3 rad = smoothstep(vec3(1.0 - th), vec3(1.0 - aq), rr3) * (1.0 - smoothstep(vec3(1.0 - aq), vec3(1.0 + aq), rr3));
                    rad = rad * rad;
                    vec3 al = clamp(rad * (B0.x * angTop + B0.y * angBot), 0.0, 1.0);
                    gg = vec3(1.0) - (vec3(1.0) - gg) * (vec3(1.0) - al);
                }
                vec3 res = mix(col, gg, cov);
                float a = 1.0 - (1.0 - cov) * S;
                res += vec3(g) * grain * 0.04 * a;
                outc = vec4(max(clamp(res, 0.0, 1.0) - bg * (1.0 - a), vec3(0.0)), a);
            }
            // nothing beyond the study's bound (= this sprite's extent). No early return in an SKShader.
            gl_FragColor = outc * step(d, ext)\(tail);
        }
        """
        let shader = SKShader(source: src)
        shader.attributes = [
            SKAttribute(name: "a_au_a", type: .vectorFloat4),
            SKAttribute(name: "a_au_b", type: .vectorFloat4),
            SKAttribute(name: "a_au_c", type: .vectorFloat4),
        ]
        shader.uniforms = [SKUniform(name: "u_s2", matrixFloat4x4: matrix_identity_float4x4),
                           SKUniform(name: "u_noise", texture: StudyNoise.texture),
                           SKUniform(name: "u_s2b", matrixFloat4x4: Self.lightGlassExtras(LightGlassLook(), tilt: .zero))]   // live-50
        if v.risoGround { shader.uniforms += Self.groundRebuildUniforms(v.ground) }   // 1.0r S1c — Riso's copy of the grid's ground
        return shader
    }

    /// 1.0r S1c — which study-2 shader: the legacy source, or Riso's ground variant (reads the warp field when the ripple or
    /// the sheen draws; computes the sheen only when it can move a pixel by more than 1.5 / 255).
    struct Study2Variant: Hashable {
        var risoGround = false, field = false, sheen = false, gradient = false
        var ground: GroundVariant { GroundVariant(field: field, sheen: sheen, gradient: gradient) }
    }
    private var study2Shaders: [Study2Variant: SKShader] = [:]
    private var study2Variant = Study2Variant()
    private var study2Shader: SKShader {
        if let s = study2Shaders[study2Variant] { return s }
        let s = Self.makeStudy2Shader(study2Variant)
        study2Shaders[study2Variant] = s
        return s
    }

    /// 1.0r S1e — THE dot-free ground under an orb: one owner, shared by Riso (S1c) and light Wash (S1e). It rebuilds the
    /// ground exactly as the grid draws it WITHOUT its dots — colour or two-stop gradient, the dark ripple (warp field B),
    /// the sheen (warp field RG) — from the grid's own uniforms and field, which `syncGroundRebuild` copies into the shader
    /// per frame (u_s2g / u_s2h / u_s2f; the names are Riso's, kept so its shader text is unchanged). Declares `G` (and
    /// W0…W3, X0…X2, plus `vp` / `suv` / `F` when used); the host shader must define `scale` (content scale) and `bg` (the
    /// dark Map's ground, where the grid draws dots only). Variants (`GroundVariant`): the field is read and the sheen / the
    /// gradient computed only when they draw (code merely skipped by a branch still costs: measured +0.09 ms).
    struct GroundVariant: Hashable { var field = false, sheen = false, gradient = false }
    static func groundRebuildUniforms(_ g: GroundVariant) -> [SKUniform] {
        [SKUniform(name: "u_s2g", matrixFloat4x4: simd_float4x4()), SKUniform(name: "u_s2h", matrixFloat4x4: simd_float4x4())]
            + (g.field ? [SKUniform(name: "u_s2f", texture: SKTexture(data: Data([128, 128, 0, 255]), size: CGSize(width: 1, height: 1)))] : [])
    }
    static func groundRebuildGLSL(_ g: GroundVariant) -> String {
        let field = g.field ? """
                    vec4 F = texture2D(u_s2f, suv);
        """ : ""
        let sheen = g.sheen ? """
                    {   // the grid's sheen; per-frame constants from the CPU: X3 = (H, flatSpec), X2.z = shp, X2.w = 1 / (1 − flatSpec)
                        vec2 shPull = (F.rg - vec2(0.5)) * (2.0 * W1.w);
                        float depth = clamp(length(shPull), 0.0, 1.0);
                        if (depth < 1.0 && X1.w > 2.5) {   // its mask is exactly 0 at depth 1 (deep in a well, under an orb)
                            vec4 X3 = u_s2h[3];
                            vec2 grad = -shPull * 0.35 * W3.z;
                            vec3 N = normalize(vec3(grad, 1.0));
                            float nh = dot(N, X3.xyz);
                            if (nh > X3.z) {   // else pow(nh, shp) ≤ flatSpec = H.z^shp → spec 0: the slope faces away
                                float spec = max(pow(max(nh, 0.0), X2.z) - X3.w, 0.0) * X2.w;
                                float mask = 1.0 - smoothstep(1.0 - X0.w, 1.0, depth);
                                vec3 tint = G / max(max(G.r, G.g), max(G.b, 0.001));
                                vec3 shCol = mix(vec3(1.0), tint, W3.w);
                                float shK = clamp(spec * mask * W3.x, 0.0, 1.0);
                                G = vec3(1.0) - (vec3(1.0) - G) * (vec3(1.0) - shCol * shK);
                            }
                        }
                    }
        """ : ""
        let ripple = g.field ? """
                    if (W0.w > 0.0) { G = mix(G, vec3(F.b) * X1.rgb, W0.w); }   // the dark ripple
                    else if (X2.x < 0.5) { G = bg; }                             // dark, no ripple: the grid draws dots only
        """ : """
                    if (X2.x < 0.5) { G = bg; }                                  // dark, no ripple: the grid draws dots only
        """
        let suv = g.field || g.gradient ? """
                    vec2 vp = max(W2.zw, vec2(1.0));
                    vec2 suv = vec2(gl_FragCoord.x / (scale * vp.x), 1.0 - gl_FragCoord.y / (scale * vp.y));   // the grid's v_tex_coord
        """ : ""
        let gradient = g.gradient ? """
                    {   // the ground's two stops across the screen
                        vec2 soff = (suv - vec2(0.5)) * vp;
                        float gext = abs(vp.x * W2.x) + abs(vp.y * W2.y);
                        G = mix(W0.rgb, W1.rgb, clamp(0.5 + dot(soff, W2.xy) / gext, 0.0, 1.0));
                    }
        """ : ""
        return """
                    vec4 W0 = u_s2g[0]; vec4 W1 = u_s2g[1]; vec4 W2 = u_s2g[2]; vec4 W3 = u_s2g[3];
                    vec4 X0 = u_s2h[0]; vec4 X1 = u_s2h[1]; vec4 X2 = u_s2h[2];
                    vec3 G = W0.rgb;
        \(suv)
        \(gradient)
        \(field)
        \(sheen)
        \(ripple)
        """
    }

    /// Riso's output (1.0r S1c). The plates no longer blend into the framebuffer (multiply / screen let the dot grid through
    /// the body): the ground is rebuilt exactly as the grid draws it WITHOUT its dots (`groundRebuildGLSL`, the
    /// shared owner), the ink is laid over it as the study's multiply /
    /// screen, and the result goes out premultiplied with alpha = the plates' cover: out = T(G) − G·(1 − a), so over plain
    /// ground (dst = G) the alpha blend gives T(G) for ANY cover a, and the dots under the plates (dst − G) are scaled by
    /// (1 − a) = gone inside the body.
    static func risoGroundGLSL(_ v: Study2Variant) -> String {
        Self.groundRebuildGLSL(v.ground) + "\n" + """
                    // full cover from the rim's mid-point in (the soft rim is ~2% of the radius: on a big orb that's pixels
                    // a dot could show through); the result over plain ground doesn't depend on the cover
                    float cover = min(1.0, 2.0 * max(s2Disk(d, s), s2Disk(length(q + off), s) * cut));
                    if (dark) {   // screen
                        vec3 sc = vec3(1.0) - (vec3(1.0) - i1 * c1) * (vec3(1.0) - i2 * c2 * 0.85);
                        outc = vec4(sc + G * (cover - sc), cover);
                    } else {      // multiply
                        vec3 mul = (vec3(1.0) - (vec3(1.0) - i1) * c1 * 0.92) * (vec3(1.0) - (vec3(1.0) - i2) * c2 * 0.85);
                        cover = max(cover, 1.0 - min(mul.r, min(mul.g, mul.b)));   // keeps G·(mul − 1 + a) ≥ 0
                        outc = vec4(G * (mul - vec3(1.0) + cover), cover);
                    }
        """
    }

    enum Study2Kind: Equatable { case lightGlass, riso, gradient }
    /// "" = no orb wears Light Glass / Riso / Gradient; otherwise what the sprites were last styled with.
    private var study2StyleKey = ""

    /// Per frame: swap every orb to the shader (or back), restyle when the look, ground, extent or orbs change, push levers.
    private func syncStudy2(_ m: MapDarkTuning?, kind: Study2Kind?) {
        guard let m, let kind else {
            if !study2StyleKey.isEmpty {
                study2StyleKey = ""
                for (id, node) in nodeSprites { if let sp = node as? SKSpriteNode { unstyleStudy2Sprite(sp, nodeID: id) } }
            }
            return
        }
        let v: any StudyOrbLook
        switch kind { case .lightGlass: v = m.lightGlass; case .riso: v = m.riso; case .gradient: v = m.gradient }
        // 1.0r S1c — Riso draws with its ground variant (Gradient / Light Glass keep the legacy source)
        #if DEBUG
        let legacyRiso = Self.dotsLegacyDebug
        #else
        let legacyRiso = false
        #endif
        if kind == .riso && !legacyRiso {
            let g = groundRebuildVariant()
            study2Variant = Study2Variant(risoGround: true, field: g.field, sheen: g.sheen, gradient: g.gradient)
        } else { study2Variant = Study2Variant() }
        let ground: vector_float3 = currentIsLight ? Self.lightGroundRGB : TunerHSL(hex: m.fieldHex).simd
        let mode: Float = kind == .lightGlass ? 3 : kind == .riso ? 5 : 6
        let u = simd_float4x4(columns: (
            vector_float4(Float(v.spread), Float(v.warp), Float(v.softness), Float(v.haloReach)),
            vector_float4(Float(v.rim), Float(v.fringe), Float(v.grain), mode),
            vector_float4(lodAllOrbs ? 1 : 0, Float(glyphContentScale), currentIsLight ? 0 : 1,
                          Float(kind == .lightGlass ? Self.lodRadiusPt : 0)),
            vector_float4(ground.x, ground.y, ground.z, 0)))
        if let uu = study2Shader.uniforms.first, uu.matrixFloat4x4Value != u { uu.matrixFloat4x4Value = u }
        if kind == .lightGlass, let ub = study2Shader.uniforms.first(where: { $0.name == "u_s2b" }) {   // live-50
            let b = Self.lightGlassExtras(m.lightGlass, tilt: drawnLightGlassOff)
            if ub.matrixFloat4x4Value != b { ub.matrixFloat4x4Value = b }
        }
        let ext = v.spriteExtent
        // 1.0r S1c — Riso too: it covers the ground itself (was multiply / screen; the DEBUG pre-fix A/B keeps those)
        let blend: SKBlendMode = legacyRiso ? (currentIsLight ? .multiply : .screen) : .alpha
        let sv = study2Variant
        let vk = sv.risoGround ? "g\(sv.field ? 1 : 0)\(sv.sheen ? 1 : 0)\(sv.gradient ? 1 : 0)" : "legacy"
        let key = "\(kind)|\(vk)|\(currentIsLight)|\(ext)|\(nodeSprites.count)"
        guard key != study2StyleKey else { return }
        let rebuild = study2StyleKey.isEmpty || study2StyleKey == "stale" || !study2StyleKey.hasSuffix("|\(nodeSprites.count)")
        study2StyleKey = key
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        if rebuild || studyFamilyOf.isEmpty { buildStudyFamilies(byID: byID) }
        for (id, node) in nodeSprites {
            guard let sp = node as? SKSpriteNode else { continue }
            applyOrbSpriteSize(sp, nodeID: id, extent: CGFloat(ext))
            if sp.shader !== study2Shader { sp.shader = study2Shader }
            if sp.blendMode != blend { sp.blendMode = blend }
            let st = studyStops(nodeID: id, sorted: kind != .lightGlass)   // the study sorts Riso / Gradient dark → light
            sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.a, st.seed)), forAttribute: "a_au_a")
            sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.b, Float(ext))), forAttribute: "a_au_b")
            sp.setValue(SKAttributeValue(vectorFloat4: vector_float4(st.c, 0)), forAttribute: "a_au_c")
        }
        syncGroundRebuild()   // a fresh variant's ground uniforms, this frame
    }

    /// 1.0r S1c — the grid's uniforms by name (re-read when its shader is rebuilt).
    private func groundGridUniforms() -> [String: SKUniform]? {
        guard let gs = gridNode?.fillShader else { return nil }
        if gs !== groundGridShader {
            groundGridShader = gs
            groundGridU = Dictionary(gs.uniforms.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        }
        return groundGridU
    }
    /// 1.0r S1c — Riso's ground variant for the grid as it draws now: the field is read when the ripple or the sheen draws;
    /// the sheen is computed only when it can move a pixel by more than 1.5 / 255 — it screens toward at most white × its
    /// amount, so its largest change is (1 − the ground's darkest channel) × amount (#FFEEED: 1.08 / 255; #111115: 14 / 255).
    private func groundRebuildVariant() -> GroundVariant {
        guard let gu = groundGridUniforms() else { return GroundVariant() }
        let ripple = (gu["u_ripple_amt"]?.floatValue ?? 0) > 0
        let sh = gu["u_sh"]?.vectorFloat4Value ?? .zero
        var lo = (gu["u_ground_color"]?.vectorFloat3Value ?? .one).min()
        let gradient = simd_length_squared(gu["u_grad_dir"]?.vectorFloat2Value ?? .zero) > 0
        if gradient { lo = min(lo, (gu["u_ground2"]?.vectorFloat3Value ?? .one).min()) }
        let sheen = sh.x > 0 && (gu["u_warp_mode"]?.floatValue ?? 0) > 2.5 && (1 - lo) * sh.x * 255 > 1.5
        return GroundVariant(field: ripple || sheen, sheen: sheen, gradient: gradient)
    }

    /// live-50 — Light Glass's dark-Glass controls for u_s2b. `tilt` = the drawn light offset (orb radii; zero = the study's
    /// light from straight above and its glint at (−0.38, 0.52)).
    static func lightGlassExtras(_ g: LightGlassLook, tilt: SIMD2<Float>) -> simd_float4x4 {
        let ld = simd_normalize(SIMD2<Float>(tilt.x * 4, 1 + tilt.y * 4))
        return simd_float4x4(columns: (
            vector_float4(Float(g.topArc), Float(g.bottomArc), Float(g.arcSpan * .pi / 360), Float(g.arcThickness)),
            vector_float4(Float(g.arcSoftness), ld.x, ld.y, Float(g.dispersion)),
            vector_float4(Float(1 / max(g.highlightSize * g.highlightSize, 0.0001)), Float(g.innerShadow), tilt.x, tilt.y),
            vector_float4(0, 0, 0, 0)))
    }
    /// 1.0r S1c / S1e — per frame while Riso or light Wash shows, after every grid uniform of the frame is set: copy the
    /// grid's ground inputs (colour / gradient, sheen, ripple, the warp field) into that look's shader, which rebuilds the
    /// ground without its dots (`groundRebuildGLSL`) and lays the ink over it. u_s2g = (ground rgb, ripple amt), (ground 2 rgb, mass range), (gradient dir, viewport),
    /// u_sh; u_s2h = u_sh_l, (ripple colour, warp mode), (light ground on, 0, shp, 1 / (1 − flatSpec)), (H, flatSpec).
    private func syncGroundRebuild() {
        let riso = study2Variant.risoGround && study2StyleKey.hasPrefix("riso|")
        let wash = washVariant != nil && !washStyleKey.isEmpty
        guard riso || wash, let groundGridU = groundGridUniforms() else { return }
        func f(_ n: String) -> Float { groundGridU[n]?.floatValue ?? 0 }
        func v2(_ n: String) -> SIMD2<Float> { groundGridU[n]?.vectorFloat2Value ?? .zero }
        func v3(_ n: String) -> SIMD3<Float> { groundGridU[n]?.vectorFloat3Value ?? .zero }
        func v4(_ n: String) -> SIMD4<Float> { groundGridU[n]?.vectorFloat4Value ?? .zero }
        let g1 = v3("u_ground_color"), g2 = v3("u_ground2"), dir = v2("u_grad_dir"), vp = v2("u_viewport_size")
        let rc = v3("u_ripple_color")
        let a = simd_float4x4(columns: (SIMD4(g1, f("u_ripple_amt")), SIMD4(g2, f("u_warp_mass_range")),
                                        SIMD4(dir.x, dir.y, vp.x, vp.y), v4("u_sh")))
        // the sheen's per-frame constants, as the grid computes them per pixel: H = normalize(light + z), shp, flatSpec
        let sh = v4("u_sh"), shl = v4("u_sh_l")
        let H = simd_normalize(SIMD3(shl.x, shl.y, shl.z) + SIMD3(0, 0, 1))
        let shp = exp2(8 + (2.5 - 8) * sh.y), flatSpec = pow(H.z, shp)
        let b = simd_float4x4(columns: (shl, SIMD4(rc, f("u_warp_mode")),
                                        SIMD4(f("u_light_ground_on"), 0, shp, 1 / max(1 - flatSpec, 0.001)), SIMD4(H, flatSpec)))
        for sh in (riso ? [study2Shader] : []) + (wash ? [washShader] : []) {
            for u in sh.uniforms {
                switch u.name {
                case "u_s2g": if u.matrixFloat4x4Value != a { u.matrixFloat4x4Value = a }
                case "u_s2h": if u.matrixFloat4x4Value != b { u.matrixFloat4x4Value = b }
                case "u_s2f": if let t = groundGridU["u_disp_field"]?.textureValue, u.textureValue !== t { u.textureValue = t }
                default: break
                }
            }
        }
    }
    private weak var groundGridShader: SKShader?
    #if DEBUG
    /// 1.0r S1e — `-DumpOrbShaders`: every study-2 variant's and Wash's GLSL → Caches/orbshaders/*.glsl (a refactor of the
    /// shared ground code is checked by diffing these before / after).
    func dumpOrbShaders() {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("orbshaders") else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func w(_ n: String, _ src: String) { try? src.write(to: dir.appendingPathComponent(n + ".glsl"), atomically: true, encoding: .utf8) }
        w("study2-legacy", Self.makeStudy2Shader(Study2Variant()).source ?? "")
        for f in [false, true] { for sh in [false, true] where !sh || f { for g in [false, true] {
            w("riso-f\(f ? 1 : 0)s\(sh ? 1 : 0)g\(g ? 1 : 0)", Self.makeStudy2Shader(Study2Variant(risoGround: true, field: f, sheen: sh, gradient: g)).source ?? "")
        } } }
        w("wash-legacy", Self.makeWashShader(nil).source ?? "")
        for f in [false, true] { for sh in [false, true] where !sh || f { for g in [false, true] {
            w("wash-f\(f ? 1 : 0)s\(sh ? 1 : 0)g\(g ? 1 : 0)", Self.makeWashShader(GroundVariant(field: f, sheen: sh, gradient: g)).source ?? "")
        } } }
        NSLog("[ORBSHADERS] dumped")
    }
    /// 1.0r S1c — DEBUG A/B in one launch (`-RisoDotsScript`, `-MapGPUBenchRisoAB`): Riso drawn the pre-fix way — the
    /// legacy shader source with multiply / screen into the framebuffer. Release builds have no flag.
    static var dotsLegacyDebug = false
    #endif
    private var groundGridU: [String: SKUniform] = [:]

    /// live-50 — the Light Glass light offset last pushed (moves only by a visible step, as dark Glass's).
    private var drawnLightGlassOff = SIMD2<Float>(0, 0)

    private func unstyleStudy2Sprite(_ sp: SKSpriteNode, nodeID: String) {
        applyOrbSpriteSize(sp, nodeID: nodeID, extent: 1)
        if sp.shader !== orbSpriteShader { sp.shader = orbSpriteShader }
        if sp.blendMode != .alpha { sp.blendMode = .alpha }
    }

    /// Which v7 look the orbs wear now (nil = none): Glass on the light Map = Light Glass; Riso / Gradient on both.
    private func study2Kind(_ m: MapDarkTuning) -> Study2Kind? {
        switch m.orbLook {
        case .glass: return currentIsLight && Self.studyLightGlassDebug ? .lightGlass : nil   // live-50b: Glass is ONE model on both Maps
        case .riso: return .riso
        case .gradient: return .gradient
        default: return nil
        }
    }

    /// live-45 / 47 — the mean luma under an orb's title (the study's luma over `TitleInkTwin.studySamples`, the 7 × 5
    /// sampled twin of Aura / Wash). Since 1.1-A (4) only the old rule (`legacyTitleInk`, the audits) reads it.
    static func studyTitleLuma(a A: SIMD3<Float>, b B: SIMD3<Float>, c C: SIMD3<Float>, r R: SIMD3<Float>, seed: Float,
                               spread: Double, warp: Double, rim: Double, washGround: SIMD3<Float>? = nil) -> Float {
        let sm = TitleInkTwin.studySamples(.init(a: A, b: B, c: C, r: R, seed: seed), spread: spread, warp: warp, rim: rim,
                                           washGround: washGround)
        return sm.reduce(0) { $0 + OrbStudyPalettes.lum($1) } / Float(max(sm.count, 1))
    }
    /// The study's ink threshold (v5 `inkDark`: luma > 0.5 → dark ink).
    static let studyInkThreshold: Float = 0.5

    #if DEBUG
    // MARK: - 1.1-A (4) `-InkAudit` + `-InkStillTour` (DEBUG)

    /// Run `body` once the orbs have settled — the count (> 1) held, territory tints present and no orb moved more than
    /// 0.5 pt, for 4 s in a row —
    /// polled each second from `after` s (gives up waiting at 120 s).
    private func whenOrbsSettled(after: Double, _ body: @escaping () -> Void) {
        var last = -1, held = 0, waited = after, lastPos: [String: CGPoint] = [:]
        func poll() {
            afterWaking((waited == after ? after : 1)) { [weak self] in
                guard let self else { return }
                let n = self.nodeSprites.count
                var pos: [String: CGPoint] = [:], moved: CGFloat = 0
                for (id, sp) in self.nodeSprites {
                    pos[id] = sp.position
                    if let p = lastPos[id] { moved = max(moved, hypot(p.x - sp.position.x, p.y - sp.position.y)) } else { moved = .infinity }
                }
                lastPos = pos
                // …and the territories have coloured the orbs (positions settle before the territory tints land)
                let tinted = !self.territoryColors.isEmpty
                held = (n == last && n > 1 && moved < 0.5 && tinted) ? held + 1 : 0; last = n; waited += 1
                if held >= 4 || waited > 120 { NSLog("[INKAUDIT] orbs settled at %d (%.0f s), %d tinted", n, waited, self.territoryColors.count); body() } else { poll() }
            }
        }
        poll()
    }

    /// The territory tint CanvasView gives an orb (`familyTint`: the slot colour, shaded per orb) — to re-tint an orb
    /// in another palette slot or on the other Map with its own shade.
    private static func auditFamilyTint(_ base: UIColor, _ t: Double) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard base.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return base }
        let nb = min(1.0, max(0.40, b * CGFloat(0.78 + 0.44 * t)))
        let ns = min(1.0, max(0.0, s * CGFloat(1.05 - 0.15 * t)))
        return UIColor(hue: h, saturation: ns, brightness: nb, alpha: a)
    }
    /// The orb's shade back out of its fill (familyTint's brightness factor; 0.5 when it can't be read).
    private static func auditShade(fill: UIColor, base: UIColor) -> Double {
        var h: CGFloat = 0, s: CGFloat = 0, fb: CGFloat = 0, a: CGFloat = 0, bb: CGFloat = 0
        guard fill.getHue(&h, saturation: &s, brightness: &fb, alpha: &a), base.getHue(&h, saturation: &s, brightness: &bb, alpha: &a),
              bb > 0.01 else { return 0.5 }
        return min(1, max(0, (Double(fb / bb) - 0.78) / 0.44))
    }

    /// One audited title under three rules, each ink scored over the SAME twin samples by area (p80) and worst case:
    /// `pre` = before 1.1-A (`legacyTitleInk`), `aa` = 1.1-A's worst-case pick (its halo is gone), `new` = the area rule.
    struct InkAuditItem {
        let id: String; let look: TitleLook; let light: Bool; let palette: Int
        let preA: Float, preW: Float, aaA: Float, aaW: Float, newA: Float, newW: Float
        let flipped: Bool   // the area rule picks the other ink than 1.1-A
    }

    /// The looks as drawn on each Map (the light Map's Fresnel = Flat, Aura / Eclipse = Wash; Light Glass is DEBUG-only).
    static let inkAuditLooks: [(TitleLook, Bool)] =
        [TitleLook.flat, .fresnel, .glass, .aura, .eclipse, .outline, .riso, .gradient].map { ($0, false) }
        + [TitleLook.flat, .glass, .wash, .outline, .riso, .gradient].map { ($0, true) }

    /// Every title × every look × both Maps × (the real palette + each of the 12), under the three rules.
    /// palette −1 = the real configuration (its territory slot / study family); 0…11 = forced (Flat / Fresnel / Glass /
    /// Outline: RegionPalette slot p with the orb's own shade; the study looks: OrbStudyPalettes family p).
    func inkAuditItems(lookFilter: (TitleLook, Bool)? = nil, realOnly: Bool = false) -> [InkAuditItem] {
        let m = mapTuning ?? .today
        let byID = Dictionary(currentNodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if studyFamilyOf.count < nodeSprites.count { buildStudyFamilies(byID: byID) }
        let ids = nodeSprites.keys.sorted().filter { byID[$0] != nil }
        var out: [InkAuditItem] = []
        for (look, light) in Self.inkAuditLooks {
            if let f = lookFilter, f.0 != look || f.1 != light { continue }
            let g = Self.titleGround(m, light: light), inks = Self.titleInks(look, light: light, m: m)
            for id in ids {
                guard let node = byID[id] else { continue }
                let alpha: Float = node.isMeta ? 0.55 : 1, seed = studySeed(id)
                let box = Self.inkBox(nodeSprites[id]?.children.first { $0.name == "titleLabel" })
                let cur = bubbleColor(for: node)
                var shade = 0.5, realFill = cur
                if let slot = territorySlots[id] {
                    shade = Self.auditShade(fill: cur, base: RegionPalette.color(isLight: currentIsLight, slot: slot))
                    if light != currentIsLight { realFill = Self.auditFamilyTint(RegionPalette.color(isLight: light, slot: slot), shade) }
                }
                for p in -1..<(realOnly ? 0 : 12) {
                    let fill = p < 0 ? realFill : Self.auditFamilyTint(RegionPalette.color(isLight: light, slot: p), shade)
                    let fam = p < 0 ? studyFamily(id, fill: realFill) : p
                    let sm = titleSamples(look, light: light, fill: fill, alpha: alpha, family: fam, seed: seed, m: m, ground: g, box: box)
                    let pre = legacyTitleInk(look, light: light, fill: fill, family: fam, seed: seed, m: m)
                    let aa = Self.worstCaseInk(samples: sm, inks: inks)
                    let pk = TitleInkRule.pick(samples: sm, inks: inks)
                    out.append(InkAuditItem(id: id, look: look, light: light, palette: p,
                                            preA: TitleInkRule.areaContrast(pre, over: sm), preW: TitleInkRule.worstContrast(pre, over: sm),
                                            aaA: TitleInkRule.areaContrast(aa, over: sm), aaW: TitleInkRule.worstContrast(aa, over: sm),
                                            newA: pk.area, newW: pk.worst, flipped: pk.ink != aa))
                }
            }
        }
        return out
    }

    /// `-InkAudit`: logs `[INKAUDIT]` (ids + numbers only, never titles): a positive control of the rule, then per look ×
    /// Map, for the real configuration and the 12-palette sweep, the % of titles whose ink reaches 4.5:1 by AREA (p80)
    /// and by WORST case, under the pre-1.1-A rule, 1.1-A's worst-case pick and the area rule; then the worst 10 (real
    /// configuration) by the area rule.
    private func runInkAudit() {
        let t0 = CACurrentMediaTime()
        // positive controls: white → dark ink; black → light; 30 dark + 5 white samples → light by area, though the
        // worst case (1.1-A) picks dark
        let li = TitleInkRule.legibleInks
        let w = TitleInkRule.pick(samples: [SIMD3(1, 1, 1)], inks: li), b = TitleInkRule.pick(samples: [SIMD3(0, 0, 0)], inks: li)
        let mix = Array(repeating: SIMD3<Float>(repeating: 0.12), count: 30) + Array(repeating: SIMD3<Float>(repeating: 1), count: 5)
        let am = TitleInkRule.pick(samples: mix, inks: li), wm = Self.worstCaseInk(samples: mix, inks: li)
        let ctl = !w.lightInk && b.lightInk && am.lightInk && wm == li.dark
        NSLog("[INKAUDIT] control white→%@ black→%@ mostly-dark→area %@ / worst %@ %@", w.lightInk ? "light" : "dark",
              b.lightInk ? "light" : "dark", am.lightInk ? "light" : "dark", wm == li.light ? "light" : "dark", ctl ? "PASS" : "FAIL")
        let items = inkAuditItems()
        NSLog("[INKAUDIT] orbs=%d evaluations=%d light-now=%@ %.0f ms", nodeSprites.count, items.count, currentIsLight ? "yes" : "no",
              (CACurrentMediaTime() - t0) * 1000)
        func pct(_ r: [InkAuditItem], _ f: (InkAuditItem) -> Bool) -> Double { r.isEmpty ? 0 : 100 * Double(r.filter(f).count) / Double(r.count) }
        func med(_ v: [Float]) -> Float { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        func line(_ tag: String, _ r: [InkAuditItem]) {
            NSLog("[INKAUDIT] %@ n=%d p80>=4.5 pre=%.1f%% aa=%.1f%% new=%.1f%% | worst>=4.5 pre=%.1f%% aa=%.1f%% new=%.1f%% | flipped=%.1f%% newMinP80=%.2f newMedP80=%.2f | under4.5=%d under3=%d",
                  tag, r.count, pct(r) { $0.preA >= 4.5 }, pct(r) { $0.aaA >= 4.5 }, pct(r) { $0.newA >= 4.5 },
                  pct(r) { $0.preW >= 4.5 }, pct(r) { $0.aaW >= 4.5 }, pct(r) { $0.newW >= 4.5 }, pct(r) { $0.flipped },
                  r.map(\.newA).min() ?? 0, med(r.map(\.newA)),
                  // 1.1-B (T: "recount at 3:1 large") — titles are large text: WCAG's large-text bar is 3:1
                  r.filter { $0.newA < 4.5 }.count, r.filter { $0.newA < 3 }.count)
        }
        for real in [true, false] {
            let rr = items.filter { ($0.palette < 0) == real }
            for (look, light) in Self.inkAuditLooks {
                line("\(real ? "real " : "sweep") \(light ? "light" : "dark ") \(look.rawValue)", rr.filter { $0.look == look && $0.light == light })
            }
            line("\(real ? "real " : "sweep") ALL", rr)
            line("\(real ? "real " : "sweep") SHIPPING", rr.filter { $0.look != .fresnel && !($0.look == .glass && $0.light) })
        }
        let real = items.filter { $0.palette < 0 && $0.look != .fresnel }   // Fresnel doesn't ship (MapLookChoice)
        func distinct(_ v: [InkAuditItem]) -> [InkAuditItem] {   // one entry per title (its worst look × Map)
            var seen = Set<String>(); return v.filter { seen.insert($0.id).inserted }
        }
        for (k, it) in distinct(real.sorted(by: { ($0.newA, $0.id) < ($1.newA, $1.id) })).prefix(10).enumerated() {
            NSLog("[INKAUDIT] worst-after #%d id=%@ look=%@ map=%@ p80=%.2f worst=%.2f (1.1-A p80=%.2f worst=%.2f) flipped=%@", k + 1,
                  it.id, it.look.rawValue, it.light ? "light" : "dark", it.newA, it.newW, it.aaA, it.aaW, it.flipped ? "yes" : "no")
        }
        let sweep = items.filter { $0.palette >= 0 && $0.look != .fresnel }
        for (k, it) in distinct(sweep.sorted(by: { ($0.newA, $0.id) < ($1.newA, $1.id) })).prefix(10).enumerated() {
            NSLog("[INKAUDIT] worst-sweep #%d id=%@ look=%@ palette=%d map=%@ p80=%.2f worst=%.2f (1.1-A p80=%.2f worst=%.2f)", k + 1,
                  it.id, it.look.rawValue, it.palette, it.light ? "light" : "dark", it.newA, it.newW, it.aaA, it.aaW)
        }
        NSLog("[INKAUDIT] done")
    }

    /// `-InkStillTour <n>` (+ optional `-InkStillIDs id,id,…`): in the current look on the current Map, frame each of the
    /// n worst titles by 1.1-A's worst-case rule (real configuration; or the given ids) alone at the centre, first in
    /// 1.1-A's ink (`[INKSTILL] k old …`, no halo), then the area rule's (`[INKSTILL] k new …`), 3 s each. Pills hidden.
    private func startInkStillTour(n: Int, delay: Double) {
        afterWaking(delay) { [weak self] in
            guard let self else { return }
            let m = self.mapTuning ?? .today
            let look = Self.drawnTitleLook(m.orbLook, light: self.currentIsLight)
            let byNew = ProcessInfo.processInfo.arguments.contains("-InkStillSortNew")   // the n worst by the NEW rule
            var ids: [(String, Float, Float, Bool)] = self.inkAuditItems(lookFilter: (look, self.currentIsLight), realOnly: true)
                .sorted { byNew ? ($0.newA, $0.id) < ($1.newA, $1.id) : ($0.aaW, $0.id) < ($1.aaW, $1.id) }
                .map { ($0.id, $0.aaA, $0.newA, $0.flipped) }
            if let s = UserDefaults.standard.string(forKey: "InkStillIDs") {
                let want = s.split(separator: ",").map(String.init)
                ids = want.compactMap { w in ids.first { $0.0 == w } }
            }
            ids = Array(ids.prefix(n))
            self.inkTourActive = true
            NSLog("[INKSTILL] begin look=%@ map=%@ count=%d", look.rawValue, self.currentIsLight ? "light" : "dark", ids.count)
            for (k, e) in ids.enumerated() {
                for (j, old) in [true, false].enumerated() {
                    afterWaking(Double(k * 2 + j) * 4) { [weak self] in
                        guard let self, let sp = self.nodeSprites[e.0], let par = sp.parent else { return }
                        let r = self.nodeIntrinsicRadii[e.0] ?? 30
                        @MainActor func centre() {   // 2d · 1.3 — writes the model's camera (main actor)
                            self.model.camera.removeAllTweens()
                            self.model.camera.position = self.convert(sp.position, from: par)
                            self.model.camera.scale = 2 * r / (0.2 * self.size.width)
                            self.applyOrbScales()
                        }
                        centre()
                        Self.worstCaseInkDebug = old
                        self.restyleLabels()
                        // the lens / band relaxation moves orbs once the zoom lands: re-centre, then log where it sits
                        self.afterWaking(1.2) { centre() }
                        self.afterWaking(2.0) { [weak self] in
                            guard let self else { return }
                            // where the orb sits (view pt) + the twin's samples, so a still can be checked against the twin
                            let c = self.convert(sp.position, from: par), rs = self.orbBaseWidth(sp) * sp.xScale / 2
                            let vc = self.model.camera.worldToView(c), ve = self.model.camera.worldToView(CGPoint(x: c.x + rs, y: c.y))
                            if !old, let node = self.currentNodes.first(where: { $0.id == e.0 }) {
                                let fill = self.bubbleColor(for: node)
                                let sm = self.titleSamples(look, light: self.currentIsLight, fill: fill, alpha: node.isMeta ? 0.55 : 1,
                                                           family: self.studyFamily(e.0, fill: fill), seed: self.studySeed(e.0), m: m,
                                                           ground: Self.titleGround(m, light: self.currentIsLight),
                                                       box: Self.inkBox(sp.children.first { $0.name == "titleLabel" }))
                                let bx = Self.inkBox(sp.children.first { $0.name == "titleLabel" })
                                NSLog("[INKSTILL] box %d %.3f %.3f", k + 1, bx.last?.x ?? 0, bx.last?.y ?? 0)
                                NSLog("[INKSTILL] twin %d %@", k + 1, sm.map(OrbStudyPalettes.hex).joined(separator: ","))
                            }
                            NSLog("[INKSTILL] %d %@ id=%@ look=%@ map=%@ aaP80=%.2f newP80=%.2f flipped=%@ cx=%.1f cy=%.1f r=%.1f", k + 1,
                                  old ? "old" : "new", e.0, look.rawValue, self.currentIsLight ? "light" : "dark", e.1, e.2,
                                  e.3 ? "yes" : "no", vc.x, vc.y, hypot(ve.x - vc.x, ve.y - vc.y))
                        }
                    }
                }
            }
            afterWaking(Double(ids.count * 2) * 4) {
                Self.worstCaseInkDebug = false
                NSLog("[INKSTILL] end")
            }
        }
    }
    #endif

    #if DEBUG
    /// live-47 — `-AuraInkAudit`: once per restyle, the study's one-stop rule (dark ink when lum(a·.25 + b·.5 + c·.25) > 0.5;
    /// under Wash the same mix after multiply) against the sampled rule, for Aura and for Wash. Logs `[AURAINK]` with the
    /// orbs whose ink flips (ids only — never titles).
    private func auditTitleInkIfAsked(_ m: MapDarkTuning, byID: [String: Node]) {
        guard ProcessInfo.processInfo.arguments.contains("-AuraInkAudit") else { return }
        let g3 = Self.rgb3(MapCompTuning.lightGroundHex), g = SIMD3<Float>(g3.x, g3.y, g3.z)
        var line = "[AURAINK] orbs=\(nodeSprites.count)"
        for wash in [false, true] {
            var oldDark = 0, newDark = 0, toLight: [String] = [], toDark: [String] = [], lo: Float = 1, hi: Float = 0
            for id in nodeSprites.keys.sorted() {
                let st = studyStops(nodeID: id, sorted: false)
                let mid = st.a * 0.25 + st.b * 0.5 + st.c * 0.25
                let old: Bool
                let tl: Float
                if wash {
                    let after = g * (SIMD3<Float>(repeating: 1) - (SIMD3<Float>(repeating: 1) - (mid * 0.86 + 0.14)) * 0.53)
                    old = OrbStudyPalettes.lum(after) > 0.5
                    tl = Self.studyTitleLuma(a: st.a, b: st.b, c: st.c, r: st.r, seed: st.seed, spread: m.wash.spread,
                                             warp: m.wash.warp, rim: 0, washGround: g)
                } else {
                    old = OrbStudyPalettes.lum(mid) > 0.5
                    tl = Self.studyTitleLuma(a: st.a, b: st.b, c: st.c, r: st.r, seed: st.seed, spread: m.aura.spread,
                                             warp: m.aura.warp, rim: m.aura.rim)
                }
                lo = min(lo, tl); hi = max(hi, tl)
                let new = tl > Self.studyInkThreshold
                if old { oldDark += 1 }; if new { newDark += 1 }
                if old && !new { toLight.append(id) }; if !old && new { toDark.append(id) }
            }
            line += String(format: " | %@ study-rule darkInk=%d sampled darkInk=%d titleLuma=%.2f…%.2f flip→light=%d flip→dark=%d",
                           wash ? "wash" : "aura", oldDark, newDark, lo, hi, toLight.count, toDark.count)
            if !toLight.isEmpty { line += " light:" + toLight.prefix(8).joined(separator: ",") }
            if !toDark.isEmpty { line += " dark:" + toDark.prefix(8).joined(separator: ",") }
        }
        NSLog("%@", line); print(line)
    }
    #endif

    /// sRGB UIColor → OKLCH (l 0…1, c, h degrees).
    static func oklch(_ c: UIColor) -> (l: Double, c: Double, h: Double) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &al)
        func lin(_ v: CGFloat) -> Double { let x = Double(min(max(v, 0), 1)); return x > 0.04045 ? pow((x + 0.055) / 1.055, 2.4) : x / 12.92 }
        let R = lin(r), G = lin(g), B = lin(b)
        let l = cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B)
        let m = cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B)
        let s = cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let Bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return (L, (A * A + Bb * Bb).squareRoot(), atan2(Bb, A) * 180 / .pi)
    }

    /// OKLCH → sRGB (per-channel clamp to the gamut).
    static func srgb(l: Double, c: Double, h: Double) -> SIMD3<Float> {
        let hr = h * .pi / 180, L = min(max(l, 0), 1)
        let A = c * cos(hr), B = c * sin(hr)
        let l_ = L + 0.3963377774 * A + 0.2158037573 * B
        let m_ = L - 0.1055613458 * A - 0.0638541728 * B
        let s_ = L - 0.0894841775 * A - 1.2914855480 * B
        let l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_
        let R = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
        let G = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
        let Bl = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
        func enc(_ x: Double) -> Float { let v = min(max(x, 0), 1); return Float(v > 0.0031308 ? 1.055 * pow(v, 1 / 2.4) - 0.055 : 12.92 * v) }
        return SIMD3(enc(R), enc(G), enc(Bl))
    }

    /// live-43-A — Outline: the focused / selected orb's own ring doubles (a_geom.x = 2; the shader reads it only under
    /// Outline) instead of the separate cyan / blue rings, which hide. Off → each orb's stroke width comes back.
    private func syncOutlineEmphasis(_ only: SKNode? = nil) {
        let nodes: [SKNode] = only.map { [$0] } ?? Array(nodeSprites.values)
        for node in nodes {
            guard let sp = node as? SKSpriteNode, let g = sp.value(forAttributeNamed: "a_geom")?.vectorFloat2Value else { continue }
            let rings = sp.children.filter { $0.name == "focusOutline" || $0.name == "selectionOutline" }
            for r in rings where r.isHidden != outlineLookOn { r.isHidden = outlineLookOn }
            if outlineLookOn && !rings.isEmpty {
                if g.x != 2 {
                    if sp.userData == nil { sp.userData = NSMutableDictionary() }
                    sp.userData?["geomX"] = g.x
                    sp.setValue(SKAttributeValue(vectorFloat2: vector_float2(2, g.y)), forAttribute: "a_geom")
                }
            } else if g.x > 1.5 {
                let x = (sp.userData?["geomX"] as? Float) ?? 0
                sp.setValue(SKAttributeValue(vectorFloat2: vector_float2(x, g.y)), forAttribute: "a_geom")
            }
        }
    }

    /// live-44 — THE owner of an orb sprite's size; nothing else writes an orb sprite's `size`. Size = the LAYOUT diameter
    /// (2 × nodeIntrinsicRadii — the radius the layout, physics and title are built for) × the look's extent (Aura's halo
    /// room; 1 for every other look). Never derived from the sprite's current size: SKSpriteNode.size is in SCALED points
    /// (getter AND setter multiply by xScale / yScale) and the per-frame scale (zoom ramp × reading band × regrowth)
    /// moves all the time. live-43 read `size` back as the Aura base and re-wrote it at another scale (orbs too small /
    /// too big by whatever their scale was at that moment), and lost the base when addNodeSprite replaced userData
    /// (enlarged twice). So: write at scale 1, then put the scale back.
    private func applyOrbSpriteSize(_ sp: SKSpriteNode, nodeID: String, extent: CGFloat) {
        guard let r = nodeIntrinsicRadii[nodeID] else { return }
        let w = 2 * r * extent
        let sx = sp.xScale, sy = sp.yScale
        sp.xScale = 1; sp.yScale = 1
        if sp.size.width != w || sp.size.height != w { sp.size = CGSize(width: w, height: w) }
        sp.xScale = sx; sp.yScale = sy
    }

    /// The orb's own LAYOUT width (unscaled; ×xScale = on the scene): tap boxes, the card zoom and the stroke measure
    /// the orb, never an Aura halo or the sprite's (scaled) size.
    private func orbBaseWidth(_ node: SKNode) -> CGFloat {
        if let n = node.name, n.hasPrefix("node:"), let r = nodeIntrinsicRadii[String(n.dropFirst(5))] { return 2 * r }
        return node.frame.width / max(abs(node.xScale), 0.0001)
    }

    /// Today's tap test (the orb's bounding box), measured on the orb's layout width rather than an Aura sprite's halo.
    private func orbContains(_ node: SKNode, _ scenePoint: CGPoint) -> Bool {
        let p = node.parent.map { convert(scenePoint, to: $0) } ?? scenePoint
        let half = orbBaseWidth(node) / 2 * abs(node.xScale)
        return abs(p.x - node.position.x) <= half && abs(p.y - node.position.y) <= half
    }

    /// 2d · 1.1 — the orb under a scene point (tap, right-click, hover): of the orbs whose box contains it, the one whose
    /// centre is nearest; ties go to the first in `orderedIDs`. Was the first hit in Dictionary order, which changed
    /// per launch where boxes overlap.
    private func orbHit(_ scenePoint: CGPoint) -> SKNode? {
        var best: SKNode?, bestD = CGFloat.infinity
        for id in orderedIDs {
            guard let node = nodeSprites[id], orbContains(node, scenePoint) else { continue }
            let p = node.parent.map { convert(scenePoint, to: $0) } ?? scenePoint
            let d = hypot(p.x - node.position.x, p.y - node.position.y)
            if d < bestD { bestD = d; best = node }
        }
        return best
    }

    #if DEBUG
    // live-44 — orb-size audit. `-AuraLayoutRings` draws each orb's LAYOUT radius (the one the layout, physics and
    // title use) as a 1 px #FF00FF ring; `-AuraSizeScript <start-s>` runs launch · zoom out · zoom in · pan · look
    // switches · add an entry · background / foreground, and after each step logs `[AURASIZE]` (layout vs drawn body
    // radius, every orb) + writes tmp/aurasize/<n>-<step>.csv.
    private var auraSizeStepIndex = 0
    private static let auraLayoutRingsOn = ProcessInfo.processInfo.arguments.contains("-AuraLayoutRings")

    /// The body radius the orb's CURRENT shader draws, in the sprite's own (unscaled) points — the shader's own mapping:
    /// the orb shader fills the sprite; the Aura shader maps it to ± extent orb radii.
    private func drawnBodyLocalRadius(_ sp: SKSpriteNode) -> CGFloat {
        let unscaledW = sp.size.width / max(abs(sp.xScale), 0.0001)   // SKSpriteNode.size is in scaled points
        guard sp.shader === auraShader || sp.shader === washShader || sp.shader === study2Shader else { return unscaledW / 2 }   // live-46 / 49
        let e = CGFloat(sp.value(forAttributeNamed: "a_au_b")?.vectorFloat4Value.w ?? 0)
        return unscaledW / 2 / max(e, 0.0001)
    }

    private func auditOrbSizes(_ step: String) {
        auraSizeStepIndex += 1
        let cs = max(model.camera.scale, 0.0001), px = view?.contentScaleFactor ?? 3
        let titles = Dictionary(currentNodes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var rows = ["id,title,shader,layoutR,drawnR,unscaledSpriteW,xScale,errPx"]
        var bad = 0, aura = 0, maxErr: CGFloat = 0, worst = "-"
        for (id, node) in nodeSprites {
            guard let sp = node as? SKSpriteNode, let r = nodeIntrinsicRadii[id] else { continue }
            let isAura = sp.shader === auraShader || sp.shader === washShader || sp.shader === study2Shader   // live-46 / 49
            if isAura { aura += 1 }
            let d = drawnBodyLocalRadius(sp)
            let err = abs(d - r) * abs(sp.xScale) / cs * px
            if err > 1 { bad += 1 }
            let t = (titles[id] ?? "").replacingOccurrences(of: ",", with: " ").prefix(40)
            if err > maxErr { maxErr = err; worst = "\(t) layout=\(String(format: "%.1f", r)) drawn=\(String(format: "%.1f", d))" }
            rows.append("\(id),\(t),\(isAura ? "aura" : "orb"),\(String(format: "%.2f,%.2f,%.2f,%.3f,%.2f", r, d, sp.size.width / max(abs(sp.xScale), 0.0001), sp.xScale, err))")
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aurasize")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? rows.joined(separator: "\n").write(to: dir.appendingPathComponent(String(format: "%02d-%@.csv", auraSizeStepIndex, step)),
                                               atomically: true, encoding: .utf8)
        let look = mapTuning.map { "\($0.orbLook)" } ?? "flat"
        let line = String(format: "[AURASIZE] step=%@ look=%@ ground=%@ cam=%.2f orbs=%d aura=%d bad>1px=%d maxErrPx=%.1f worst=%@",
                          step, look, currentIsLight ? "light" : "dark", cs, rows.count - 1, aura, bad, maxErr, worst)
        NSLog("%@", line); print(line)
    }

    /// Per frame (with `-AuraLayoutRings`): a 1 px ring at each orb's layout radius, under its title.
    private func syncLayoutRings() {
        guard Self.auraLayoutRingsOn else { return }
        let cs = max(model.camera.scale, 0.0001), px = view?.contentScaleFactor ?? 3
        for (id, node) in nodeSprites {
            guard let r = nodeIntrinsicRadii[id] else { continue }
            var ring = node.childNode(withName: "layoutRing") as? SKShapeNode
            if ring == nil || (ring?.userData?["r"] as? CGFloat) != r {
                ring?.removeFromParent()
                let s = SKShapeNode(circleOfRadius: r)
                s.name = "layoutRing"; s.fillColor = .clear; s.zPosition = 1.5
                s.strokeColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)   // #FF00FF
                s.userData = ["r": r]
                node.addChild(s); ring = s
            }
            ring?.lineWidth = cs / max(abs(node.xScale), 0.0001) / px
        }
    }

    private func startAuraSizeScriptIfAsked() {
        guard let start = UserDefaults.standard.string(forKey: "AuraSizeScript").flatMap(Double.init) else { return }
        func look(_ f: @escaping (inout MapDarkTuning) -> Void) -> () -> Void { { f(&AppearanceTuner.shared.state.mapDark) } }
        let steps: [(String, () -> Void)] = [
            ("launch", {}),
            ("zoomOut", { [weak self] in self?.model.camera.scale = 4.0; self?.applyOrbScales() }),
            ("zoomIn", { [weak self] in self?.model.camera.scale = 0.3; self?.applyOrbScales() }),
            ("pan", { [weak self] in
                guard let self else { return }
                self.model.camera.position.x += 220 * self.model.camera.scale
                self.model.camera.position.y -= 160 * self.model.camera.scale
            }),
            ("toFlat", look { $0.orbLook = .flat }),
            ("toAura", look { $0.orbLook = .aura }),
            ("toEclipse", look { $0.orbLook = .eclipse; $0.eclipse = .strong }),   // live-47: Eclipse Strong (halo 0.3, extent 2.03)
            ("backToAura", look { $0.orbLook = .aura; $0.aura = AuraLook() }),
            ("addEntry", { NotificationCenter.default.post(name: Notification.Name("AuraSizeAddEntry"), object: nil) }),
            ("zoomMid", { [weak self] in self?.model.camera.scale = 1.0; self?.applyOrbScales() }),
            ("bgReady", {}),   // the shell backgrounds + foregrounds the app here; `foreground` audits on return
            ("toGlass", look { $0.orbLook = .glass }),
            ("toOutline", look { $0.orbLook = .outline }),
            ("toRiso", look { $0.orbLook = .riso }),               // live-49 (both grounds)
            ("toGradient", look { $0.orbLook = .gradient }),
            ("toGlassPair", look { $0.orbLook = .glass }),         // live-49: Light Glass on the light Map
            ("toFlatEnd", look { $0.orbLook = .flat }),
        ]
        let bg = steps.firstIndex { $0.0 == "bgReady" } ?? steps.count
        for (i, step) in steps.enumerated() {
            let t0 = start + Double(i) * 6 + (i > bg ? 12 : 0)   // room to background + foreground (shell) first
            afterWaking(t0) { [weak self] in
                print("[AURASIZE-STEP] \(step.0)"); NSLog("[AURASIZE-STEP] %@", step.0)
                step.1()
                self?.lastActivityTime = CACurrentMediaTime()
            }
            afterWaking(t0 + 3) { [weak self] in self?.auditOrbSizes(step.0) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.afterWaking(2) { self?.auditOrbSizes("foreground") }
        }
    }
    #endif

    // MARK: - Helpers

    /// The unfocused orb — ONE SKSpriteNode running the shared SDF `orbSpriteShader`
    /// (rounded-box fill + inner stroke ring + diagonal hue-wash, all per-node via
    /// SKAttributes). One sprite, one shape — the wash is shader-internal now, so it
    /// morphs with the fill. SOLE orb render path (promoted from the SKShapeNode
    /// spike). Über keeps its own `makeUberNodeShape`. Physics/label/name attached
    /// by `addNodeSprite`.
    private func makeShape(
        radius: CGFloat,
        fillColor: UIColor,
        isMeta: Bool = false,
        nodeID: String
    ) -> SKNode {
        let sprite = SKSpriteNode(texture: whiteUVTexture)  // texture → valid v_tex_coord
        sprite.name = "node:\(nodeID)"
        assert(nodeIntrinsicRadii[nodeID] == radius, "addNodeSprite records the layout radius before makeShape")
        applyOrbSpriteSize(sprite, nodeID: nodeID, extent: 1)   // live-44 — the one size owner (addNodeSprite set the radius)
        sprite.zPosition = 1
        sprite.shader = orbSpriteShader

        // Fill/stroke/wash appearance (dark Solar Flare vs light Cucumber Water),
        // re-applied on appearance flip via restyleUnfocusedOrbs().
        styleUnfocusedOrb(sprite, baseFill: fillColor, isMeta: isMeta,
                          isLight: currentIsLight)
        if !auraStyleKey.isEmpty, let m = mapTuning {   // live-43 — born into the Aura / Eclipse look
            if studyFamilyOf[nodeID] == nil { studyFamilyOf[nodeID] = OrbStudyPalettes.nearest(hue: (Self.oklch(fillColor).h + 360).truncatingRemainder(dividingBy: 360)) }
            styleAuraSprite(sprite, nodeID: nodeID, extent: auraIsEclipse ? m.eclipse.spriteExtent : m.aura.spriteExtent)
        }
        return sprite
    }

    /// Create Über-node shape with GLSL gradient shader using child colors.
    private func makeUberNodeShape(
        radius: CGFloat,
        colors: [UIColor],
        clusterID: String
    ) -> SKShapeNode {
        // ws-map — deformation retired (Level 1); nodes are circles.
        let shape = SKShapeNode(circleOfRadius: radius)

        // Apply per-instance shader with child node colors
        shape.fillTexture = whiteUVTexture
        shape.fillShader = makeUberNodeShader(colors: colors)
        shape.strokeColor = UIColor.white.withAlphaComponent(0.2)
        shape.lineWidth = 1.5
        shape.zPosition = 1

        return shape
    }

    /// Blend two UIColors with the given ratio (0.0 = all color1, 1.0 = all color2).
    private func blendColors(_ color1: UIColor, _ color2: UIColor, ratio: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0

        color1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        color2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)

        return UIColor(
            red: r1 * (1 - ratio) + r2 * ratio,
            green: g1 * (1 - ratio) + g2 * ratio,
            blue: b1 * (1 - ratio) + b2 * ratio,
            alpha: a1 * (1 - ratio) + a2 * ratio
        )
    }

    /// Ink that reads legibly over a given fill: warm near-black on a light
    /// fill, warm off-white on a dark one. Mirrors the focal bubble's
    /// SwiftUI rule (`NodeGradientLayer.legibleInk`), in UIKit for the sprite path.
    /// Brief AS (AQ2) — title ink by MEASURED WCAG contrast: white vs near-black, whichever has the
    /// higher contrast ratio against the orb's actual rendered fill. Replaces the old `lum > 0.6` proxy
    /// (a legibility fix applied in BOTH appearances — the one shared change vs today). Flip point L≈0.179.
    private func legibleInk(over fill: UIColor) -> UIColor {
        let white = UIColor(red: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
        let black = UIColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1.0)
        return Self.wcagContrast(white, fill) >= Self.wcagContrast(black, fill) ? white : black
    }

    // MARK: - 1.1-A (4) title ink — ONE rule for every look × palette × Map

    /// The look as DRAWN under a title on a Map (applyMapLook's choice: the light Map draws Flat for Fresnel and Wash for
    /// Aura / Eclipse; Light Glass only under the DEBUG `-MapStudyLightGlass` A/B).
    enum TitleLook: String, CaseIterable { case flat, fresnel, glass, aura, eclipse, wash, outline, riso, gradient, lightGlass }
    static func drawnTitleLook(_ look: MapOrbLook, light: Bool) -> TitleLook {
        switch look {
        case .flat: return .flat
        case .fresnel: return light ? .flat : .fresnel
        case .glass: return light && studyLightGlassDebug ? .lightGlass : .glass
        case .aura: return light && !auraOnLightDebug ? .wash : .aura
        case .eclipse: return light && !auraOnLightDebug ? .wash : .eclipse
        case .outline: return .outline
        case .riso: return .riso
        case .gradient: return .gradient
        }
    }

    /// The ground under the titles — an explicit INPUT to the ink rule (1.1-B's custom backgrounds plug in here): the light
    /// Map's #FFEEED; on the dark Map the field the grid draws next to an orb (the ground with the ambient ripple at zero,
    /// = the colour the Pro-look shaders composite over).
    /// 1.1-B: the Pro-edited ground plugs in here; with a gradient, the ground at the title's place on screen (`offset`, pt
    /// from the screen's centre, y up — the study's `groundAt`), or the gradient's middle when the place isn't known.
    static func titleGround(_ m: MapDarkTuning, light: Bool, offset: SIMD2<Float>? = nil,
                            viewport: SIMD2<Float> = SIMD2(440, 956)) -> SIMD3<Float> {
        if let g = MapGround.override(light: light) {
            let c = offset.map { g.ground(atOffset: $0, viewport: viewport) } ?? g.meanRGB
            return light ? c : c * Float(1 - m.ambientAmount)   // dark: the field next to an orb (= m.fieldHex's mix)
        }
        return light ? rgb3(MapCompTuning.lightGroundHex) : TunerHSL(hex: m.fieldHex).simd
    }
    static func hex6(_ c: SIMD3<Float>) -> String {
        String(format: "%02X%02X%02X", Int((min(max(c.x, 0), 1) * 255).rounded()), Int((min(max(c.y, 0), 1) * 255).rounded()),
               Int((min(max(c.z, 0), 1) * 255).rounded()))
    }
    /// Where an orb sits on screen for `titleGround` (only needed when the edited ground has a gradient).
    private func titleGroundOffset(_ nodeID: String) -> (SIMD2<Float>, SIMD2<Float>)? {
        guard MapGround.override(light: currentIsLight)?.gradient == true, let v = view,
              let sp = nodeSprites[nodeID], let par = sp.parent else { return nil }
        let p = model.camera.worldToView(convert(sp.position, from: par))   // 2d · 1.3
        let w = Float(v.bounds.width), h = Float(v.bounds.height)
        return (SIMD2(Float(p.x) - w / 2, h / 2 - Float(p.y)), SIMD2(w, h))
    }

    /// Each look's two candidate inks — the colours each look already used: the study's #F4F2F8 / #1B1A20 (Aura, Eclipse,
    /// Wash, Riso, Gradient), Flat / Outline's warm off-white / near-black, Fresnel / Glass's label colour vs near-black.
    static func titleInks(_ look: TitleLook, light: Bool, m: MapDarkTuning) -> TitleInkRule.Inks {
        switch look {
        case .flat, .outline: return TitleInkRule.legibleInks
        case .fresnel: return .init(light: m.fresnel.label.simd, dark: TitleInkRule.legibleInks.dark)
        case .glass: return .init(light: m.glassFor(light: light).label.simd, dark: TitleInkRule.legibleInks.dark)
        case .aura, .eclipse, .wash, .riso, .gradient: return TitleInkRule.studyInks
        case .lightGlass: let l = m.lightGlass.label.simd; return .init(light: l, dark: l)   // DEBUG A/B: its label colour, fixed
        }
    }

    /// What `look` draws under an orb's title on a Map (sRGB samples over `TitleInkRule.titleBox`): `fill` = the orb's Map
    /// colour (its territory slot's), `alpha` = its fill alpha (0.55 for a meta orb), `family` / `seed` = its study palette.
    func titleSamples(_ look: TitleLook, light: Bool, fill: UIColor, alpha: Float, family: Int, seed: Float,
                      m: MapDarkTuning, ground g: SIMD3<Float>, box: [SIMD2<Float>] = TitleInkRule.titleBox) -> [SIMD3<Float>] {
        func c3(_ c: UIColor) -> SIMD3<Float> { let v = Self.rgbaVec(c); return SIMD3(v.x, v.y, v.z) }
        let f = OrbStudyPalettes.families[min(max(family, 0), OrbStudyPalettes.families.count - 1)]
        func stops(sorted: Bool) -> TitleInkTwin.Stops {
            var st = [f.a, f.b, f.c]
            if sorted { st.sort { OrbStudyPalettes.lum($0) < OrbStudyPalettes.lum($1) } }
            return .init(a: st[0], b: st[1], c: st[2], r: f.r, seed: seed)
        }
        // the colour the orb shader starts from: dark = the sat/val boost; light = the AE translate + OKLCH palette
        let orbCol = light ? c3(MapCompTuning.lightOrbColor(fill)) : c3(applyDarkOrbBoost(fill))
        switch look {
        case .flat:
            if light { return TitleInkTwin.flatLight(orb: orbCol, opacity: MapCompTuning.orbOpacity * alpha, ground: g) }
            let s = TitleInkTwin.flatDark(fill: orbCol, glow: m.orbGlow.simd, glowOpacity: Float(m.orbGlowOpacity),
                                          glowSize: MapCompTuning.glowSizeRel, box: box)
            return alpha >= 1 ? s : s.map { $0 * alpha + g * (1 - alpha) }
        case .outline:   // the light Map's ring + fill are the territory colour itself
            return TitleInkTwin.outline(fill: light ? c3(fill) : orbCol, fillOpacity: Float(m.outline.fillOpacity) * alpha, ground: g)
        case .fresnel: return TitleInkTwin.fresnel(col: orbCol, ground: g, m.fresnel, box: box)
        case .glass: return TitleInkTwin.glass(col: orbCol, ground: g, m.glassFor(light: light), box: box)
        case .aura: return TitleInkTwin.studySamples(stops(sorted: false), spread: m.aura.spread, warp: m.aura.warp, rim: m.aura.rim, box: box)
        case .wash: return TitleInkTwin.studySamples(stops(sorted: false), spread: m.wash.spread, warp: m.wash.warp, rim: 0, washGround: g, box: box)
        case .eclipse: return TitleInkTwin.eclipse(stops(sorted: true), m.eclipse, box: box)
        case .riso: return TitleInkTwin.riso(stops(sorted: true), m.riso, dark: !light, ground: g, box: box)
        case .gradient: return TitleInkTwin.gradient(stops(sorted: true), m.gradient, box: box)
        case .lightGlass: return []
        }
    }

    /// An orb's study seed (the shaders' a_au_a.w; = studyStops').
    private func studySeed(_ nodeID: String) -> Float { Float(stableHash(nodeID) % 10_000) / 10_000 }

    /// The orb's study family — its territory's (buildStudyFamilies), else the family nearest its own Map colour's hue.
    private func studyFamily(_ nodeID: String, fill: UIColor) -> Int {
        studyFamilyOf[nodeID] ?? OrbStudyPalettes.nearest(hue: (Self.oklch(fill).h + 360).truncatingRemainder(dividingBy: 360))
    }

    /// 1.1-A (4) — THE title ink for an orb on the current Map, in the current look: its look's twin sampled under the
    /// title box over this Map's ground, then `TitleInkRule.pick` (the ink with the higher WCAG contrast at the 80th
    /// percentile of the title's area; no halo).
    private func titleInkPick(nodeID: String, fill: UIColor, isMeta: Bool, box: [SIMD2<Float>]) -> TitleInkRule.Pick {
        #if DEBUG || PANBENCH
        PanBench.inkPicks += 1
        #endif
        let m = mapTuning ?? .today, light = currentIsLight
        let look = Self.drawnTitleLook(m.orbLook, light: light)
        let fam = studyFamily(nodeID, fill: fill), seed = studySeed(nodeID)
        let at = titleGroundOffset(nodeID)
        let ground = at.map { Self.titleGround(m, light: light, offset: $0.0, viewport: $0.1) } ?? Self.titleGround(m, light: light)
        let samples = titleSamples(look, light: light, fill: fill, alpha: isMeta ? 0.55 : 1, family: fam, seed: seed, m: m,
                                   ground: ground, box: box)
        let inks = Self.titleInks(look, light: light, m: m)
        #if DEBUG
        if Self.worstCaseInkDebug {   // `-InkStillTour`'s "before" frames: 1.1-A's worst-case pick (its halo is gone)
            let ink = Self.worstCaseInk(samples: samples, inks: inks)
            return .init(ink: ink, area: TitleInkRule.areaContrast(ink, over: samples),
                         worst: TitleInkRule.worstContrast(ink, over: samples), lightInk: ink == inks.light)
        }
        #endif
        return TitleInkRule.pick(samples: samples, inks: inks)
    }

    /// The sample points under a title container's set type (stored by makeTitleSprite; the default box otherwise).
    static func inkBox(_ container: SKNode?) -> [SIMD2<Float>] {
        guard let v = container?.userData?["inkBox"] as? [Float], v.count == 2 else { return TitleInkRule.titleBox }
        return TitleInkRule.box(halfWidth: v[0], halfHeight: v[1])
    }

    static func uiColor(_ c: SIMD3<Float>, alpha: Float = 1) -> UIColor {
        UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(alpha))
    }

    #if DEBUG
    /// `-InkStillTour` flips this between its before / after frames (then restyleLabels).
    static var worstCaseInkDebug = false

    /// 1.1-A's rule, kept only for the audit and the still tour: the ink with the higher WORST-case contrast (ties light).
    static func worstCaseInk(samples: [SIMD3<Float>], inks: TitleInkRule.Inks) -> SIMD3<Float> {
        TitleInkRule.worstContrast(inks.light, over: samples) >= TitleInkRule.worstContrast(inks.dark, over: samples) ? inks.light : inks.dark
    }

    /// The title-ink rule BEFORE 1.1-A (4) — per-look special cases (live-39 … 50) — kept only so the audit and the
    /// still tour can show before vs after. Parameterised by look / Map / family; otherwise line for line the old
    /// `orbTitleInk`.
    func legacyTitleInk(_ look: TitleLook, light: Bool, fill: UIColor, family: Int, seed: Float, m: MapDarkTuning) -> SIMD3<Float> {
        let si = TitleInkRule.studyInks, li = TitleInkRule.legibleInks
        let fam = OrbStudyPalettes.families[min(max(family, 0), OrbStudyPalettes.families.count - 1)]
        let sorted = [fam.a, fam.b, fam.c].sorted { OrbStudyPalettes.lum($0) < OrbStudyPalettes.lum($1) }
        func c3(_ c: UIColor) -> SIMD3<Float> { let v = Self.rgbaVec(c); return SIMD3(v.x, v.y, v.z) }
        switch look {
        case .lightGlass: return m.lightGlass.label.simd
        case .riso, .gradient:   // live-49 — the sorted mid stop (Riso on the light Map: multiplied into the ground at 85%)
            if look == .riso && light {
                let g = Self.rgb3(MapCompTuning.lightGroundHex)
                return OrbStudyPalettes.lum(g * (SIMD3<Float>(repeating: 1) - (SIMD3<Float>(repeating: 1) - sorted[1]) * 0.85)) > 0.5 ? si.dark : si.light
            }
            return OrbStudyPalettes.lum(sorted[1]) > 0.5 ? si.dark : si.light
        case .outline: return light ? li.dark : li.light
        case .eclipse: return si.light
        case .aura, .wash:
            let g = Self.rgb3(MapCompTuning.lightGroundHex)
            let tl = look == .wash
                ? Self.studyTitleLuma(a: fam.a, b: fam.b, c: fam.c, r: fam.r, seed: seed, spread: m.wash.spread, warp: m.wash.warp,
                                      rim: 0, washGround: g)
                : Self.studyTitleLuma(a: fam.a, b: fam.b, c: fam.c, r: fam.r, seed: seed, spread: m.aura.spread, warp: m.aura.warp,
                                      rim: m.aura.rim)
            return tl > Self.studyInkThreshold ? si.dark : si.light
        case .fresnel:
            let f = m.fresnel, g = m.ground.rgb
            var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            applyDarkOrbBoost(fill).getRed(&r, green: &gg, blue: &b, alpha: &a)
            func ch(_ grd: Double, _ c: CGFloat) -> CGFloat {
                min(1, CGFloat(grd + (Double(c) - grd) * f.bodyTint) * CGFloat(1 - f.bodyDarkness) + c * CGFloat(f.innerGlow))
            }
            let body = UIColor(red: ch(g.r, r), green: ch(g.g, gg), blue: ch(g.b, b), alpha: 1)
            let label = f.label.uiColor, black = UIColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1)
            return c3(Self.wcagContrast(label, body) >= Self.wcagContrast(black, body) ? label : black)
        case .glass:
            let gl = m.glassFor(light: light), lg = Self.rgb3(MapCompTuning.lightGroundHex)
            let g: (r: Double, g: Double, b: Double) = light ? (Double(lg.x), Double(lg.y), Double(lg.z)) : m.ground.rgb
            var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            applyDarkOrbBoost(fill).getRed(&r, green: &gg, blue: &b, alpha: &a)
            func ch(_ grd0: Double, _ c: CGFloat) -> CGFloat {
                let grd = grd0 * (1 - gl.dim)
                let t = grd + (Double(c) - grd) * gl.tint * 0.55
                return CGFloat(min(1, t + (1 - t) * gl.brightness))
            }
            let body = UIColor(red: ch(g.r, r), green: ch(g.g, gg), blue: ch(g.b, b), alpha: 1)
            let label = gl.label.uiColor, black = UIColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1)
            return c3(Self.wcagContrast(label, body) >= Self.wcagContrast(black, body) ? label : black)
        case .flat:
            return c3(legibleInk(over: light ? lightCompFill(fill) : applyDarkOrbBoost(fill)))
        }
    }
    #endif

    /// WCAG 2.x relative luminance (sRGB linearised) + contrast ratio (hi+0.05)/(lo+0.05).
    static func wcagRelLum(_ c: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    static func wcagContrast(_ a: UIColor, _ b: UIColor) -> CGFloat {
        let la = wcagRelLum(a), lb = wcagRelLum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Replicate `orbSpriteShader`'s DARK sat/val boost EXACTLY (rgb→hsv,
    /// s ×= dark_sat, v ×= dark_val, clamp [0,1], hsv→rgb), reading the SAME
    /// `DarkOrbTuning` the shader uses so the label-ink decision can't drift from the
    /// rendered orb. `legibleInk` then evaluates its `lum > 0.6` threshold on the
    /// ACTUAL rendered tone → bright boosted orbs consistently get dark ink. The
    /// rim/sphere/spec/glow levers are localized highlights, not the base tone, so
    /// they don't enter the ink decision. Dark mode only.
    private func applyDarkOrbBoost(_ c: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        guard c.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return c }
        s = min(1.0, s * DarkOrbTuning.sat)
        v = min(1.0, v * DarkOrbTuning.val)
        return UIColor(hue: h, saturation: s, brightness: v, alpha: a)
    }

    /// Brief AW — the EFFECTIVE colour behind a light-comp title: the slot fill after the AE Hue/Sat
    /// translate (hue −9° · sat ×0.76 · lightness +2), then composited at the orb opacity OVER the ground
    /// (the title sees orb-over-ground because the orb is drawn at 70%). `legibleInk` evaluates WCAG
    /// contrast on THIS, so the ink decision tracks what actually renders. The inner-glow rim is an EDGE
    /// effect (doesn't reach the centred title) and the focus fade is ~0 at the readable centre, so
    /// neither enters the decision. Light only.
    private func lightCompFill(_ c: UIColor) -> UIColor {
        // AX2 — the orb fill = AE Hue/Sat translate → OKLCH palette dials (shared with the swatch strip).
        let orb = MapCompTuning.lightOrbColor(c)
        // Composite orb at opacity over the ground (straight-alpha over) — the title sees orb-over-ground.
        let op = CGFloat(MapCompTuning.orbOpacity)
        let ground = UIColor(hex: MapCompTuning.lightGroundHex) ?? UIColor(white: 0.9, alpha: 1)
        var or_: CGFloat = 0, og: CGFloat = 0, ob: CGFloat = 0, gr: CGFloat = 0, gg: CGFloat = 0, gb: CGFloat = 0, t: CGFloat = 0
        orb.getRed(&or_, green: &og, blue: &ob, alpha: &t)
        ground.getRed(&gr, green: &gg, blue: &gb, alpha: &t)
        return UIColor(red: or_ * op + gr * (1 - op), green: og * op + gg * (1 - op),
                       blue: ob * op + gb * (1 - op), alpha: 1)
    }

    /// Node-label size tiers — BAKED from T's device-final values (2026-07-21
    /// end-of-loop bake). Tier font sizes = box × fraction, clamped to [floor, cap].
    /// Plain literals, ZERO UserDefaults → Debug == Release.
    enum LabelTuning {
        static let largeFrac: CGFloat = 0.195
        static let medFrac:   CGFloat = 0.135
        static let smallFrac: CGFloat = 0.125
        static let floor:     CGFloat = 5
        static let maxLines:  Int = 3
        static let cap: CGFloat = 28   // absolute point ceiling

        /// The 3 tier point sizes for a `box`-wide label, largest → smallest.
        static func tierSizes(box: CGFloat) -> [CGFloat] {
            [largeFrac, medFrac, smallFrac].map { min(cap, max(floor, box * $0)) }
        }
    }

    /// Node-title typography — BAKED to T's device-final values (Type arc end,
    /// 2026-07-21). Plain literals, ZERO UserDefaults → Debug == Release; the DEBUG
    /// type tuner is gone. `resolveTitle` (clean-fit + whole-title hyphenation) and
    /// `softHyphenated` stay — the hyphenation LOGIC is retained; only the dials are
    /// frozen. Fraunces + all-caps + hyphenation on + no tracking.
    enum TypeTuning {
        static let allCaps: Bool = true
        static let hyphenation: Bool = true
        static let tracking: CGFloat = 0.0
        // Brief BF — the size-carrier face is inert (only pointSize is used; the real orb
        // face is a MapOrbFont MSDF atlas). Repointed off the retired `.fraunces`.
        static let fontChoice: MapLabelFont = .sfSemibold
    }

    /// Dark-mode orb POP — the substrate's first EFFECT: dimensionality levers fed to
    /// `orbSpriteShader`'s dark branch as GLOBAL uniforms (one value per orb → one
    /// batch). Light (Cucumber Water) is untouched. BAKED to T's device-final dialed
    /// mix (2026-07-21): the RESTRAINED register — vivid sat/val + a light rim, NO
    /// sphere-shade / specular / glow. Literals, zero UserDefaults → Debug == Release
    /// (the DEBUG dark-orb tuner panel + `dark.*` keys were baked-and-deleted). Pushed
    /// once into the shader's `uniforms` at `orbSpriteShader` init.
    enum DarkOrbTuning {
        // ★ T device-final 2026-09-14 (`orb: darkSat/darkVal/darkRim`, DARK-ONLY) —
        // see Ops/reference/tuner-state-accepted.md. Was 2.00 / 1.25 / 0.20 pre-bake.
        static let sat: CGFloat = 3.000       // saturation ×
        static let val: CGFloat = 1.952       // brightness ×
        static let rim: CGFloat = 0.000       // rim-light strength (dialled off)
        static let rimWidth: CGFloat = 0.17   // rim band width (uv)
        static let sphere: CGFloat = 0.00     // sphere-shade intensity (off)
        static let lightDirX: CGFloat = -1.0  // light direction x
        static let lightDirY: CGFloat = -1.0  // light direction y
        static let spec: CGFloat = 0.00       // specular strength (off)
        static let specSize: CGFloat = 0.18   // specular radius (uv)
        static let glow: CGFloat = 0.00       // inner glow (off)
    }

    /// Orb-size multiplier — BAKED 1.00 (T's device-final). Applied to the whole
    /// `bubbleRadius`; radius drives sprite + label box + physics body + CanvasView's
    /// layout-radii. Literal, zero UserDefaults → Debug == Release.
    enum OrbTuning {
        static let sizeScale: CGFloat = 1.0
    }

    /// Lens (a) — global zoom-ramp — BAKED (T's device-final, 2026-07-21). Shrinks
    /// IDLE orbs from the max as the camera zooms OUT; culls titles below labelLOD.
    /// `cornerMin` baked 0.50 = permanent CIRCLE — the morph is DORMANT (its
    /// sdRoundBox + u_corner_radius machinery is preserved inert in orbSpriteShader).
    /// `labelBoxFactor` 1.4 = circle-inscribed. Literals, zero UD → Debug == Release.
    enum LensTuning {
        static let zoomIn: CGFloat = 0.55
        static let zoomOut: CGFloat = 2.45
        static let minShrink: CGFloat = 0.79
        static let labelLOD: CGFloat = 33
        static let cornerMin: CGFloat = 0.50   // permanent circle (morph retired to dormant)
        static let labelBoxFactor: CGFloat = 1.4
    }

    /// Viewport-centered continuous-annulus — BAKED (T's device-final). `amplitude` =
    /// center bump; `onset`/`rampWidth` = the bloom envelope; `radius` = falloff band;
    /// the pairwise push-apart keeps enlarged band nodes apart. Literals, zero UD.
    enum AnnulusTuning {
        static let amplitude: CGFloat = 1.20
        static let onset: CGFloat = 3.00
        static let rampWidth: CGFloat = 1.50
        static let radius: CGFloat = 300
        static let breathingGap: CGFloat = 6.0     // T device-final 2026-09-17 (dialled floor; k=0 — the
                                                  // ×radius term was dialled to nothing and removed),
                                                  // see Ops/reference/tuner-state-accepted.md (was 8.923, was 30)
        static let relaxPasses: Int = 8
        static let relaxLerp: CGFloat = 0.22       // damped approach to the relaxed target
        static let hapticOn: Bool = true
        static let hapticIntensity: CGFloat = 0.60
        static let hapticCentrality: Bool = false
        static let hapticMinAudible: CGFloat = 0.10   // floor when a tick fires (never round to nothing)
        static let maxBand: Int = 56                  // PERF CAP: N most-central nodes relax (O(N²·passes))

        /// Full-bloom cameraScale (more zoomed in than onset), derived from the ramp.
        static var fullZoom: CGFloat { onset - rampWidth }

        /// Bloom-in envelope 0→1 as the camera zooms IN across [onset … fullZoom].
        /// One envelope drives BOTH amplify + relaxation. 0 at onset, 1 at fullZoom.
        static func envelope(_ cameraScale: CGFloat) -> CGFloat {
            let on = onset, full = fullZoom
            if cameraScale >= on { return 0 }
            if cameraScale <= full { return 1 }
            let t = (on - cameraScale) / max(on - full, 0.0001)
            return t * t * (3 - 2 * t)   // smoothstep
        }
    }

    // MARK: - Glyph-space line layout (Phase 2) — the MSDF port of resolveTitle

    /// How a segment attaches to the previous one ON THE SAME LINE. A break before a
    /// `.hyphen` segment (a soft-hyphen point, mid-word) leaves a VISIBLE "-"; a break
    /// before `.space` drops cleanly with no mark.
    private enum GlyphJoin { case start, space, hyphen }

    /// Glyph-space port of `resolveTitle`'s PASS 1/2/3 — SAME tier set / maxLines /
    /// softHyphenated dictionary / all-caps — but measured with `measure` (atlas
    /// advances) and producing EXPLICIT lines, so one metric system drives both fit and
    /// render. The raster path keeps `resolveTitle`'s UIKit measurer until Phase 3.
    private func resolveTitleLines(_ rawText: String, box: CGFloat,
                                   measure: (String, UIFont) -> CGFloat) -> (font: UIFont, lines: [String]) {
        let maxLines = LabelTuning.maxLines
        let tiers = LabelTuning.tierSizes(box: box)
        let capsText = TypeTuning.allCaps ? rawText.uppercased() : rawText

        // PASS 1 — clean WORD-WRAP across tiers (largest first). Each word must fit the
        // box alone (no char-break) and wrap within maxLines by word boundaries. No hyphens.
        for size in tiers {
            let f = CorpusPhysicsScene.mapLabelFont(size: size)
            let segs = capsText.split(separator: " ", omittingEmptySubsequences: true)
                .enumerated().map { ($0 == 0 ? GlyphJoin.start : .space, String($1)) }
            if let lines = Self.wrapSegments(segs, f, box: box, maxLines: maxLines, measure: measure) {
                return (f, lines)
            }
        }

        // PASS 2 — soft-hyphenate the whole title (original case for the dict), uppercase,
        // wrap allowing hyphen breaks (a VISIBLE "-"). First tier that fits within maxLines.
        // The Simulator lacks the hyphenation dictionary → softHyphenated is a no-op there,
        // so this pass finds nothing in-sim and PASS 3 handles it (device renders the hyphens).
        if TypeTuning.hyphenation {
            let hyBase = CorpusPhysicsScene.softHyphenated(rawText)
            if hyBase != rawText {
                let hyText = TypeTuning.allCaps ? hyBase.uppercased() : hyBase
                let segs = Self.hyphenSegments(hyText)
                for size in tiers {
                    let f = CorpusPhysicsScene.mapLabelFont(size: size)
                    if let lines = Self.wrapSegments(segs, f, box: box, maxLines: maxLines, measure: measure) {
                        return (f, lines)
                    }
                }
            }
        }

        // PASS 3 — floor tier. Single word → char-wrap (show every letter). Multiple words
        // → greedy word-wrap, drop the overflow, mark the last line with "..." (the atlas
        // has no U+2026 ellipsis glyph). Mirrors resolveTitle's last resort.
        let floorFont = CorpusPhysicsScene.mapLabelFont(size: tiers.last ?? LabelTuning.floor)
        let words = capsText.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if words.count <= 1 {
            return (floorFont, Self.charWrap(capsText, floorFont, box: box, maxLines: maxLines, measure: measure))
        }
        return (floorFont, Self.dropWithEllipsis(words, floorFont, box: box, maxLines: maxLines, measure: measure))
    }

    /// Greedy line wrapper over pre-tokenised `(join, segment)`s. `.space` break → new
    /// line, no mark; `.hyphen` break (mid-word) → a VISIBLE "-" ends the broken line.
    /// Returns nil if a segment can't fit the box alone or the wrap needs > maxLines.
    private static func wrapSegments(_ segs: [(GlyphJoin, String)], _ f: UIFont, box: CGFloat,
                                     maxLines: Int, measure: (String, UIFont) -> CGFloat) -> [String]? {
        var lines: [String] = []
        var cur = ""
        for (join, seg) in segs {
            if cur.isEmpty {
                if measure(seg, f) > box + 0.5 { return nil }
                cur = seg
                continue
            }
            let glue = (join == .space) ? " " : ""
            let trial = cur + glue + seg
            if measure(trial, f) <= box + 0.5 {
                cur = trial
            } else {
                lines.append(join == .hyphen ? cur + "-" : cur)
                if lines.count >= maxLines { return nil }
                if measure(seg, f) > box + 0.5 { return nil }
                cur = seg
            }
        }
        if !cur.isEmpty { lines.append(cur) }
        return lines.count <= maxLines ? lines : nil
    }

    /// Segment a soft-hyphenated (U+00AD) title: words split on spaces (`.space` join),
    /// syllables split on the soft hyphens (`.hyphen` join).
    private static func hyphenSegments(_ text: String) -> [(GlyphJoin, String)] {
        var segs: [(GlyphJoin, String)] = []
        for (wi, word) in text.split(separator: " ", omittingEmptySubsequences: true).enumerated() {
            for (si, syl) in word.split(separator: "\u{00AD}", omittingEmptySubsequences: true).enumerated() {
                let join: GlyphJoin = (wi == 0 && si == 0) ? .start : (si == 0 ? .space : .hyphen)
                segs.append((join, String(syl)))
            }
        }
        return segs
    }

    /// Char-wrap a single over-long word (raster's `.byCharWrapping`): pack characters
    /// per line, no hyphen, capped at maxLines.
    private static func charWrap(_ text: String, _ f: UIFont, box: CGFloat, maxLines: Int,
                                 measure: (String, UIFont) -> CGFloat) -> [String] {
        var lines: [String] = []
        var cur = ""
        for ch in text {
            let trial = cur + String(ch)
            if cur.isEmpty || measure(trial, f) <= box + 0.5 { cur = trial }
            else { lines.append(cur); cur = String(ch); if lines.count >= maxLines { return lines } }
        }
        if !cur.isEmpty, lines.count < maxLines { lines.append(cur) }
        return lines
    }

    /// Greedy word-wrap at the floor tier; drop the overflow and mark the last kept line
    /// with "..." (no U+2026 in the atlas). Best-effort — the rare PASS-3 multi-word case.
    private static func dropWithEllipsis(_ words: [String], _ f: UIFont, box: CGFloat, maxLines: Int,
                                         measure: (String, UIFont) -> CGFloat) -> [String] {
        var lines: [String] = []
        var cur = ""
        var i = 0
        while i < words.count {
            let w = words[i]
            let trial = cur.isEmpty ? w : cur + " " + w
            if cur.isEmpty || measure(trial, f) <= box + 0.5 { cur = trial; i += 1 }
            else if lines.count + 1 == maxLines { break }   // last line reached; rest overflow
            else { lines.append(cur); cur = "" }
        }
        if i < words.count {   // words were dropped → ellipsize the last line
            while cur.contains(" "), measure(cur + "...", f) > box + 0.5 {
                cur = String(cur[..<cur.range(of: " ", options: .backwards)!.lowerBound])
            }
            lines.append(cur.isEmpty ? "..." : cur + "...")
        } else if !cur.isEmpty {
            lines.append(cur)
        }
        return Array(lines.prefix(maxLines))
    }

    private func makeTitleSprite(text: String, radius: CGFloat, fillColor: UIColor, nodeID: String, isMeta: Bool) -> SKNode {
        #if DEBUG || PANBENCH
        PanBench.titleBuilds += 1
        #endif
        #if targetEnvironment(macCatalyst)
        launchTitleBuilds += 1   // B3 — the launch frame log's per-second count
        #endif
        // MSDF glyph label — the SOLE label path (raster retired in Phase 3). The wrap /
        // tier / hyphenation is resolved in glyph-space (resolveTitleLines, measured with
        // atlas advances → one metric system for fit + render); ink matches the orb
        // (legibleInk over the dark-boosted fill). Returns a container child of the orb
        // named "titleLabel", z 2 — resolution-independent (crisp at any zoom) + batched.
        let side = radius * LensTuning.labelBoxFactor
        // Orb-title FONT — the user's Orb-font choice (Edit Map…), default Space Grotesk Bold.
        // MSDF renders + measures from the SAME atlas, so a face swap re-wraps every title
        // consistently (fit uses this atlas's advances). Metrics travel with the container.
        let font = MSDFFont.orb(atlas: MapOrbFont.current.atlasName)
        let (glyphFont, lines) = resolveTitleLines(text, box: side) { s, f in
            MSDFLabel.textWidth(s, pointSize: f.pointSize, font: font)
        }
        // Title ink: T device-final 2026-09-14 is `titleColour=(auto)` + `titleOpacity=1.000`,
        // i.e. the legible-ink rule with no override — so the auto value IS the shipped value.
        // 1.1-A (4) / 1.1-B: the one rule (titleInkPick) — the ink with the better area contrast; no halo.
        // The set type's extent in orb radii (the widest line × the lines' cap-height span) = the box the rule samples.
        let pt = glyphFont.pointSize
        let hw = (lines.map { MSDFLabel.textWidth($0, pointSize: pt, font: font) }.max() ?? side) / 2 / max(radius, 1)
        let hh = (CGFloat(max(lines.count - 1, 0)) * font.lineHeightEm * pt + 0.72 * pt) / 2 / max(radius, 1)
        let inkBox = [Float(min(hw, 1)), Float(min(hh, 1))]
        let p = titleInkPick(nodeID: nodeID, fill: fillColor, isMeta: isMeta,
                             box: TitleInkRule.box(halfWidth: inkBox[0], halfHeight: inkBox[1]))
        let container = MSDFLabel.makeContainer(lines: lines, pointSize: pt,
                                                color: Self.uiColor(p.ink), fullTitle: text, font: font)
        container.userData?["inkBox"] = inkBox
        #if DEBUG
        container.userData?["debugLines"] = lines   // 1.1-B study export
        container.userData?["debugLineHeightEm"] = font.lineHeightEm
        #endif
        return container
    }

    /// Brief BF addendum — rebuild EVERY orb title in the newly-chosen Orb font (Edit Map…).
    /// Each title re-wraps in the chosen atlas's glyph-space and is swapped in place on the
    /// SAME orb — no territory re-form, no orb movement, layout/warp untouched. Forces the
    /// next `applyOrbScales` pass so the fresh containers pick up their LOD fade (no flash).
    func reloadOrbTitles() {
        wakeFromRest("reloadOrbTitles")   // R1
        for node in currentNodes {
            guard let shape = nodeSprites[node.id],
                  let titleNode = shape.children.first(where: { $0.name == "titleLabel" }),
                  MSDFLabel.isGlyphContainer(titleNode) else { continue }
            let displayText = node.title.isEmpty ? (node.untitledDisplayText ?? "") : node.title
            titleNode.removeFromParent()
            let radius = nodeIntrinsicRadii[node.id] ?? bubbleRadius(for: node)
            shape.addChild(makeTitleSprite(text: displayText, radius: radius,
                                           fillColor: bubbleColor(for: node), nodeID: node.id, isMeta: node.isMeta))
        }
        lastRampCameraScale = -1   // force applyOrbScales to re-apply title LOD next frame
    }

    /// The resting orb physics body for a given radius — extracted so a rebuild
    /// produces an IDENTICAL body (SKPhysicsBody radius is immutable, so a fresh
    /// radius means a fresh body). Static: mass derives only from radius.
    /// `isDynamic = false` — resting layout is algorithmic, not physics-settled;
    /// the body is kept coupled for hit-testing + future use.
    private static func configuredOrbBody(radius: CGFloat) -> SKPhysicsBody {
        let body = SKPhysicsBody(circleOfRadius: radius)
        body.linearDamping = 0.6
        body.angularDamping = 0.8
        body.friction = 0.1
        body.restitution = 0.25
        body.mass = CGFloat(max(0.5, Float(radius / 30)))
        body.allowsRotation = false
        body.isDynamic = false
        return body
    }

    private func bubbleRadius(for node: Node) -> CGFloat {
        // Base diameter 60pt (radius 30), +8pt diameter per additional item (radius
        // +4), max diameter 120pt (radius 60). Shipped values, baked (Map tuner gone).
        // `OrbTuning.sizeScale` (default 1.0) multiplies base + extra + cap uniformly
        // so every orb grows proportionally; min(a,b)·s == min(a·s, b·s) for s>0.
        let extra = CGFloat(max(0, node.items.count - 1)) * 4
        return min(30 + extra, 60) * OrbTuning.sizeScale
    }

    /// Hides the focal node's SpriteKit sprite so the SwiftUI gradient overlay in
    /// CanvasView owns the visual entirely. Pixel-perfect alignment between the two
    /// layers is impractical because the lens system continuously animates the
    /// SpriteKit node's scale; getting it out of the way is cleaner. Direct alpha
    /// assignment (not SKAction) so the transition is instant.
    /// Note: the sprite's "titleLabel" child inherits the parent alpha, so the
    /// SpriteKit-rendered title is hidden too. The SwiftUI overlay does not yet
    /// render the title — that's tracked separately.
    private func setFocalShader(to nodeID: String?) {
        // Cancel any in-flight strand-dim fade on either sprite — otherwise an
        // active `SKAction.fadeAlpha` keeps interpolating each frame toward the
        // dim target and clobbers the instant alpha assignment below, letting
        // the focal's solid fill bleed through behind the SwiftUI gradient.
        // Orbs are SKSpriteNodes with the shared orb shader — focal-hide is just
        // alpha=0 (keep the shader; don't clear it). Focal visual is the SwiftUI
        // overlay. (über is a separate dict, unaffected.)
        if let oldID = focalShaderID, oldID != nodeID,
           let oldShape = nodeSprites[oldID] {
            oldShape.removeAction(forKey: Self.strandDimActionKey)
            oldShape.alpha = 1
            dimmedSpriteIDs.remove(oldID)
        }
        if let newID = nodeID, newID != focalShaderID,
           let newShape = nodeSprites[newID] {
            newShape.removeAction(forKey: Self.strandDimActionKey)
            newShape.alpha = 0
            dimmedSpriteIDs.remove(newID)
        }
        focalShaderID = nodeID
    }

    // SB135 Stage 1a — per-neighborhood palette (PLACEHOLDER).
    // When the colorblind-tested set lands, replace this array — no other
    // rendering changes required. Six slots; collisions across neighborhoods
    // are accepted at this palette size.
    private static let neighborhoodPalette: [UIColor] = [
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
    private static let unattachedNeutralCool = UIColor(red: 0xA8/255.0, green: 0xB0/255.0, blue: 0xBC/255.0, alpha: 1.0)  // desaturated slate
    private static let unattachedNeutralWarm = UIColor(red: 0xB5/255.0, green: 0xAD/255.0, blue: 0xA0/255.0, alpha: 1.0)  // desaturated taupe
    private static let unattachedNeutralPure = UIColor(red: 0xA8/255.0, green: 0xA8/255.0, blue: 0xAC/255.0, alpha: 1.0)  // pure neutral grey
    private static let unattachedNeutral = unattachedNeutralCool  // T picks on-device

    /// DJB2 stable hash. Swift's `String.hashValue` randomizes per launch, so we
    /// use a deterministic hash to keep neighborhoodID → palette slot consistent
    /// across sessions.
    private func stableHash(_ s: String) -> UInt64 {
        var hash: UInt64 = 5381
        for byte in s.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        return hash
    }

    /// SB135 Stage 1a — non-focal idea-node fill routes through neighborhoodID
    /// against the placeholder palette. Tag identity is no longer a canvas
    /// color channel for non-focal nodes; tags remain a vocabulary in detail
    /// view, list mode, and swatch picker. The focal node's tag-driven gradient
    /// is preserved via `NodeGradientBackground` (SwiftUI overlay) — that path
    /// is unchanged.
    ///
    /// Über-nodes are not routed here — they have their own path via
    /// `makeUberNodeShape` + `sampleChildColors`, which still reads `tagColors`.
    private func bubbleColor(for node: Node) -> UIColor {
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
            return Self.unattachedNeutral
        }
        let palette = Self.neighborhoodPalette
        let index = Int(stableHash(neighborhoodID) % UInt64(palette.count))
        return palette[index]
    }

    private func storedPosition(for nodeID: String) -> CGPoint {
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

    // MARK: - Touch handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let view else { return }
        Perf.probe(.touchBegan)

        wakeMap()   // Brief AY — restore 120 fps THIS touch, before the gesture moves anything (no wake hitch)

        // SB83c: Touch-down kills momentum unconditionally — every touch, no exceptions.
        coastVelocity = .zero
        panSamples.removeAll()
        momentumEligible = false

        // Resting state: no physics wake needed (continuous forces disabled)

        for touch in touches {
            activeTouches[touch] = touch.location(in: view)
        }

        if activeTouches.count == 1, let touch = touches.first {
            let screenPoint = touch.location(in: view)
            tapStartInfo = (screenPoint: screenPoint, time: CACurrentMediaTime())

            // Browse ≠ commit: no grace sub-machine. Every touch-down just starts a
            // tap candidate; a drag promotes to honeycomb (browse), a clean lift
            // taps (commit → card). The card itself is a SwiftUI overlay.
            gestureState = .tapCandidate(
                initialPosition: screenPoint,
                startTime: CACurrentMediaTime()
            )
        }

        if activeTouches.count >= 2 {
            let pts = Array(activeTouches.values)
            lastPinchDistance = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
            tapStartInfo = nil  // cancel tap if two fingers
            gestureState = .idle  // cancel honeycomb
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let view else { return }
        Perf.probe(.touchMoved, restPaused ? 1 : 0)
        noteMapInput(.touch)

        let touchCount = activeTouches.count

        if touchCount == 1, let touch = touches.first {
            let current = touch.location(in: view)
            activeTouches[touch] = current

            // Honeycomb gesture state machine
            switch gestureState {
            case .tapCandidate(let initialPosition, _):
                // Check if drag threshold exceeded
                let dx = current.x - initialPosition.x
                let dy = current.y - initialPosition.y
                let distance = sqrt(dx * dx + dy * dy)

                if distance > dragThreshold {
                    // Browse = PAN only now (the engagement machine is retired; the
                    // annulus magnifies off camera.position every frame). RE-GRAZE
                    // DISMISS: starting a pan clears any open card.
                    if canvasState?.cardedNodeID != nil {
                        DispatchQueue.main.async { [weak self] in self?.canvasState?.cardedNodeID = nil }
                    }

                    // Transition to pan (honeycomb) mode
                    gestureState = .honeycomb(
                        initialPosition: initialPosition,
                        lastPanPosition: current
                    )
                    momentumEligible = true   // pan → coast-eligible
                    MapHaptics.prepareGraze()   // warm the browse-tick generator
                }

            case .honeycomb(let initialPosition, let lastPanPosition):
                // Apply pan to camera
                let panDx = (current.x - lastPanPosition.x) * panMultiplier
                let panDy = (current.y - lastPanPosition.y) * panMultiplier

                // Update camera position (inverted: drag right = pan left in scene), rubber-banded
                // past the corpus disc so a pan resists like scrolling past the end of a page.
                #if targetEnvironment(macCatalyst)
                // Sweep 2b · 2.1 — a mouse drag moves the camera inside `update`, as the scroll does.
                _ = (panDx, panDy)
                pendingCamera.pan.x += current.x - lastPanPosition.x; pendingCamera.pan.y += current.y - lastPanPosition.y
                pendingCamera.events += 1
                #else
                let desired = CGPoint(x: model.camera.position.x - panDx * model.camera.scale,
                                      y: model.camera.position.y + panDy * model.camera.scale)  // y-inverted in SpriteKit
                model.camera.position = rubberBanded(desired)
                #endif

                // SB83c: Sample touch position into the 100ms ring buffer for velocity calc on release.
                let sampleTime = CACurrentMediaTime()
                panSamples.append((time: sampleTime, position: current))
                let cutoff = sampleTime - panSampleWindow
                panSamples.removeAll(where: { $0.time < cutoff })

                // Update state with new pan position
                gestureState = .honeycomb(
                    initialPosition: initialPosition,
                    lastPanPosition: current
                )

            default:
                break
            }

        } else if touchCount >= 2 {
            // Pinch: use stored previous distance, then update positions.
            let prevPinchDist = lastPinchDistance
            for touch in touches {
                activeTouches[touch] = touch.location(in: view)
            }
            let pts = Array(activeTouches.values)
            let dist = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
            if let prev = prevPinchDist, prev > 0 {
                // prevDist / currDist > 1 when pinching in → scale up camera (zoom out)
                let factor = prev / dist
                let newScale = (model.camera.scale * factor).clamped(to: 0.25...4.0)
                model.camera.scale = newScale
                applyOrbScales()   // annulus + zoom ramp live with the pinch
            }
            lastPinchDistance = dist
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let view else { return }
        Perf.probe(.touchEnded)

        defer {
            for touch in touches { activeTouches.removeValue(forKey: touch) }
            if activeTouches.isEmpty {
                lastPinchDistance = nil
                tapStartInfo = nil
                heldInputs.remove(.touch)   // Brief AY — coast (if any) keeps it awake; else it idles after the delay
                Perf.probe(.touchFlagCleared, 3)
            }
        }

        // Pan lift: launch momentum/coast from the windowed velocity, then idle.
        // Nothing to disengage — the annulus is persistent (per-frame off
        // camera.position), so nothing snaps back.
        if case .honeycomb(_, _) = gestureState {
            if let first = panSamples.first, let last = panSamples.last, momentumEligible {
                let dt = last.time - first.time
                if dt > 0 {
                    let vxPerFrame = ((last.position.x - first.position.x) / CGFloat(dt)) / 60.0
                    let vyPerFrame = ((last.position.y - first.position.y) / CGFloat(dt)) / 60.0
                    if hypot(vxPerFrame, vyPerFrame) >= coastLaunchThreshold {
                        coastVelocity = CGPoint(x: vxPerFrame, y: vyPerFrame)
                    }
                }
            }
            panSamples.removeAll()
            momentumEligible = false
            gestureState = .idle
            // Released past the boundary → spring to it. Runs AFTER the coast launch above, and
            // `springCameraInsideBounds` zeroes `coastVelocity`, so a flick that ends outside springs
            // rather than coasting further out. Inside the disc this is a no-op.
            #if targetEnvironment(macCatalyst)
            springDueAfterPending = true   // Sweep 2b · 2.1 — after the drag's queued movement (next update)
            #else
            springCameraInsideBounds()
            #endif
            return
        }

        // Only evaluate tap if this is the last touch lifting
        guard activeTouches.count == 1,
              let touch = touches.first,
              let info = tapStartInfo else { return }

        let endPoint = touch.location(in: view)
        let duration = CACurrentMediaTime() - info.time
        let dist = hypot(endPoint.x - info.screenPoint.x, endPoint.y - info.screenPoint.y)

        guard duration < 0.3, dist < 14 else { return }

        // Convert screen point to scene coordinates (accounts for camera position + scale)
        let scenePoint = model.camera.viewToWorld(endPoint)   // 2d · 1.3 — the model's projection

        // Check for double-tap (within 0.3s of last tap, within 30pt radius)
        let currentTime = CACurrentMediaTime()
        let timeSinceLastTap = currentTime - lastTapTime
        let distFromLastTap = hypot(scenePoint.x - lastTapLocation.x, scenePoint.y - lastTapLocation.y)
        let isDoubleTap = timeSinceLastTap < 0.3 && distFromLastTap < 30

        // Update last tap tracking
        lastTapTime = currentTime
        lastTapLocation = scenePoint

        if let shape = orbHit(scenePoint),
                  let name = shape.name,
                  name.hasPrefix("node:") {
            let nodeID = String(name.dropFirst(5))

            // Selection mode: tap toggles, does not commit a card.
            if selection?.isActive == true {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.selection?.toggle(nodeID)
                    let nowPicked = self.selection?.isSelected(nodeID) ?? false
                    self.applySelectionOutline(nodeID: nodeID, isSelected: nowPicked)
                }
                return
            }

            // COMMIT: a clean tap on an orb morphs its CARD up. Reassigning while a
            // card is already up is a free NEIGHBOR-HOP (the morph re-points to the
            // new orb — no teardown). Card→detail + X + swipe live in the SwiftUI overlay.
            MapHaptics.commit()   // the set's "firmer grab" tick
            DispatchQueue.main.async { [weak self] in
                self?.canvasState?.cardedNodeID = nodeID
            }

        } else {
            // Tap on empty canvas
            if isDoubleTap && canvasState?.drilledInto != nil {
                // Double-tap on empty space while drilled in: exit drill-down (preserved)
                DispatchQueue.main.async { [weak self] in
                    self?.canvasState?.drilledInto = nil
                }
            } else if zoomedNodeID != nil {
                // Single tap: reset zoom (preserved for legacy zoom states)
                resetZoom()
            } else {
                // DISMISS: tap empty → clear the card (and any open detail selection).
                DispatchQueue.main.async { [weak self] in
                    self?.canvasState?.cardedNodeID = nil
                    self?.canvasState?.selectedNodeID = nil
                }
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.removeValue(forKey: touch) }
        lastPinchDistance = nil
        tapStartInfo = nil
        heldInputs.remove(.touch)   // Brief AY
        Perf.probe(.touchFlagCleared, 4)
        gestureState = .idle   // nothing to disengage — the annulus is per-frame
        springCameraInsideBounds()   // same spring as a normal release
    }
}

/// Sweep 2b · 2.1 — the inputs that can hold the Map awake, each with its own flag.
struct MapInputSources: OptionSet {
    let rawValue: UInt8
    static let touch = MapInputSources(rawValue: 1), scroll = MapInputSources(rawValue: 2), pinch = MapInputSources(rawValue: 4)
}


#if targetEnvironment(macCatalyst)
/// Sweep 2b · 2.1 — an SKView that is not in a window does not run. Measured (map-trackpad-cause.md §8): the List / Cards
/// background-dots SKView (`BackgroundGridSKView`, 10 fps, never paused) stayed alive OFF-window after a switch to the
/// Map and kept presenting at 10 fps; while it ran, the on-screen Map's `update` came at exactly 10 Hz (its view still
/// drew at 60 / 120: the camera moved, rings / pills / orb scales / the frame-rate controller did not), and the 100 ms
/// gaps demoted the Map to 60. Structural: a zero-size subview of every SKView we mount pauses it the moment it is
/// mounted off-window or leaves its window, and hands it back (`onReturn`) when it comes back.
final class SKViewWindowWatcher: UIView {
    private var onReturn: ((SKView) -> Void)?
    private var onLeave: ((SKView) -> Void)?
    private var name = ""
    static func install(in view: SKView, name: String, onLeave: ((SKView) -> Void)? = nil, onReturn: @escaping (SKView) -> Void) {
        if let w = view.subviews.first(where: { $0 is SKViewWindowWatcher }) as? SKViewWindowWatcher {
            w.onReturn = onReturn; w.onLeave = onLeave; return
        }
        let w = SKViewWindowWatcher(frame: .zero)
        w.isUserInteractionEnabled = false
        w.onReturn = onReturn; w.onLeave = onLeave; w.name = name
        view.addSubview(w)
        if view.window == nil {   // mounted off-window: a SwiftUI representable is built before it is placed
            Perf.mark("\(name) view \(Int(MapProbeID.of(view))) mounted off-window: paused")
            view.isPaused = true
        }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let skv = superview as? SKView else { return }
        if window == nil {
            Perf.mark("\(name) view \(Int(MapProbeID.of(skv))) left its window: paused")
            skv.isPaused = true
            onLeave?(skv)
        } else {
            Perf.mark("\(name) view \(Int(MapProbeID.of(skv))) in a window")
            onReturn?(skv)
        }
    }
}
#endif

// MARK: - Mac batch C2 — the Map on a trackpad, a mouse and the keyboard

/// Trackpad pinch (it arrives as a magnify, never as two touches, so the scene's touch pinch can't see it), two-finger
/// scroll / mouse wheel (pan; ⌥ + wheel zooms), and hover. Recognisers on the SKView that never take touches: an iPhone
/// gets the same scene code path as before (touch pinch and pan stay in `touchesBegan/Moved/Ended`).
final class MapPointerInput: NSObject, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    private weak var scene: CorpusPhysicsScene?

    init(scene: CorpusPhysicsScene, view: SKView) {
        self.scene = scene
        super.init()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        #if !targetEnvironment(macCatalyst)
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]   // trackpad only
        #endif
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []   // scroll events only: a finger or a click-drag still pans through the scene
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        for g in [pinch, scroll, hover] as [UIGestureRecognizer] {
            g.cancelsTouchesInView = false
            g.delaysTouchesBegan = false
            g.delaysTouchesEnded = false
            g.delegate = self
            view.addGestureRecognizer(g)
        }
        // Mac batch C5 — right-click (Mac) / secondary click or long-press (iPad) on an orb: the entry menu.
        if EntryContextMenu.enabled { view.addInteraction(UIContextMenuInteraction(delegate: self)) }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let scene, let id = scene.orbID(atViewPoint: location) else { return nil }
        let isPrivate = scene.nodeIsPrivate(id)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.entryMenu(id: id, isPrivate: isPrivate)
        }
    }

    /// The orb's entry menu: the same actions as `EntryContextMenu`.
    func entryMenu(id: String, isPrivate: Bool) -> UIMenu? {
        guard let router = AppRouter.shared else { return nil }
        do {
            var items: [UIMenuElement] = [
                UIAction(title: "Open", image: UIImage(systemName: "arrow.up.forward.square")) { _ in router.requestEntryAction(.open, id) },
            ]
            if PrivateEntries.shared.available {
                items.append(UIAction(title: isPrivate ? "Make Not Private" : "Make Private",
                                      image: UIImage(systemName: isPrivate ? "lock.open" : "lock")) { _ in
                    router.requestEntryAction(.togglePrivate, id)
                })
            }
            items.append(UIAction(title: "Export…", image: UIImage(systemName: "square.and.arrow.up")) { _ in router.requestEntryAction(.export, id) })
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Delete…", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in router.requestEntryAction(.delete, id) },
            ]))
            return UIMenu(children: items)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    #if DEBUG
    /// Mac fix-up X1 — what the pinch recogniser delivered, per event (state, scale before the reset, camera after).
    static var debugPinchLog: [(state: Int, scale: CGFloat, camera: CGFloat)] = []
    #endif

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard let scene, let view = g.view else { return }
        #if DEBUG
        let rawScale = g.scale
        defer { Self.debugPinchLog.append((g.state.rawValue, rawScale, scene.debugCamera.scale)) }
        #endif
        // Mac fix-up X1 — on the Mac the recogniser's `scale` is CUMULATIVE and setting it back to 1 is ignored, so
        // applying it per event compounded (barely moving, then running away). Apply each event's own change instead:
        // camera × exp(−Δ), from the first event (see `pinchTravel`).
        switch g.state {
        case .began:
            Perf.probe(.pinchBegan)
            scene.pointerGestureBegan(.pinch)
            lastPinchScale = 1
            applyPinch(g, in: view)
        case .changed:
            Perf.probe(scene.restPaused || (scene.view?.isPaused ?? false) ? .pinchChangedPaused : .pinchChanged, Double(g.scale - lastPinchScale))
            scene.noteMapInput(.pinch)
            applyPinch(g, in: view)
        default:
            Perf.probe(.pinchEnded, Double(g.state.rawValue))
            scene.pointerGestureEnded(.pinch)
        }
    }

    private var lastPinchScale: CGFloat = 1

    /// The finger travel (Σ magnification) behind a cumulative pinch `scale`, so equal travel → equal zoom steps both
    /// ways. Measured by replaying magnify events (-MapPinchReplaySelfTest; the same curve at any event size or rate):
    /// spreading, scale = 1 + Σ exactly; pinching together it bends (1/scale ≈ 1 + 1.4…2 × |Σ|), so that side is read
    /// back from the measured (Σ, ln scale) table, straight-line between points and past the last.
    static func pinchTravel(_ scale: CGFloat) -> CGFloat {
        if scale >= 1 { return scale - 1 }
        let l = log(scale)
        let table: [(sum: CGFloat, ln: CGFloat)] = [
            (0, 0), (-0.004, -0.0044), (-0.02, -0.0253), (-0.05, -0.0681), (-0.1, -0.1405), (-0.15, -0.2116),
            (-0.2, -0.2802), (-0.35, -0.469), (-0.5, -0.6345), (-0.65, -0.7804), (-0.8, -0.9108), (-1.1, -1.1344),
            (-1.4, -1.322), (-1.7, -1.4828), (-2.0, -1.6235), (-2.45, -1.8067),
        ]
        var i = 1
        while i < table.count - 1, l < table[i].ln { i += 1 }
        let a = table[i - 1], b = table[i]
        return a.sum + (l - a.ln) * (b.sum - a.sum) / (b.ln - a.ln)
    }

    private func applyPinch(_ g: UIPinchGestureRecognizer, in view: UIView) {
        guard let scene, g.scale > 0 else { return }
        let delta = Self.pinchTravel(g.scale) - Self.pinchTravel(lastPinchScale)
        lastPinchScale = g.scale
        if delta != 0 { scene.pointerZoom(by: exp(-delta), at: g.location(in: view)) }
    }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        guard let scene, let view = g.view else { return }
        #if DEBUG || DEVSWITCHES
        if Perf.isAvailable {
            let mode = RunLoop.current.currentMode
            Perf.probe(.runLoopMode, mode == .default ? 0 : mode?.rawValue == "UITrackingRunLoopMode" ? 1 : 2)
            switch g.state {
            case .began: Perf.probe(.scrollBegan)
            case .changed: Perf.probe(scene.restPaused || (scene.view?.isPaused ?? false) ? .scrollChangedPaused : .scrollChanged)
            default: Perf.probe(.scrollEnded, Double(g.state.rawValue))
            }
        }
        #endif
        switch g.state {
        case .began:
            scene.pointerGestureBegan(.scroll)
            #if PERFLOG
            scrollStamps.removeAll()
            #endif
        case .changed:
            #if PERFLOG
            scrollStamps.append(CACurrentMediaTime())   // sweep 1 · 1.1 bench: how often the scroll reaches the Map
            #endif
            scene.noteMapInput(.scroll)
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            if g.modifierFlags.contains(.alternate) {
                scene.pointerZoom(by: exp(-t.y * 0.01), at: g.location(in: view))   // ⌥ + wheel: up zooms in
            } else {
                scene.pointerPan(by: t)
            }
        default:
            scene.pointerGestureEnded(.scroll, velocity: g.state == .ended && !g.modifierFlags.contains(.alternate) ? g.velocity(in: view) : nil)
            #if PERFLOG
            let d = zip(scrollStamps.dropFirst(), scrollStamps).map { ($0 - $1) * 1000 }.sorted()
            if !d.isEmpty { Perf.mark(String(format: "map scroll events %d p50 %.1f p90 %.1f ms", scrollStamps.count, d[d.count / 2], d[d.count * 9 / 10])) }
            #endif
        }
    }
    #if PERFLOG
    private var scrollStamps: [CFTimeInterval] = []
    #endif

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        guard let scene, let view = g.view else { return }
        switch g.state {
        case .began, .changed: scene.pointerHover(at: g.location(in: view))
        default: scene.pointerHover(at: nil)
        }
    }
}

extension CorpusPhysicsScene {
    /// Mac batch C5 — the entry orb under a view point (nil off the orbs).
    func orbID(atViewPoint viewPoint: CGPoint) -> String? {
        let p = model.camera.viewToWorld(viewPoint)   // 2d · 1.3 — the model's projection
        guard let shape = orbHit(p), let name = shape.name, name.hasPrefix("node:")
        else { return nil }
        return String(name.dropFirst(5))
    }
    func nodeIsPrivate(_ id: String) -> Bool { model.library.index[id].map { model.library.isPrivate[$0] } == true }   // 2d · 1.2

    fileprivate func pointerGestureBegan(_ source: MapInputSources) {
        wakeMap(source)
        coastVelocity = .zero
        model.camera.removeTween(PanBounds.springKey)
        model.camera.removeTween(Self.keyboardZoomKey)   // G3 — the trackpad takes over from a ⌘0 / ⌘± glide
        if canvasState?.cardedNodeID != nil {   // as a touch pan does: moving the Map clears an open card
            DispatchQueue.main.async { [weak self] in self?.canvasState?.cardedNodeID = nil }
        }
    }

    /// Sweep 2b · 2.1 — the one input clock: every pointer / touch movement wakes a resting Map and counts as activity
    /// on the next frame (before, only a gesture's START woke it: a scroll held still past the idle delay, then moved,
    /// moved a paused Map until something else woke it).
    func noteMapInput(_ source: MapInputSources) {
        inputSinceLastFrame = true
        if restPaused { wakeFromRest(source == .scroll ? "scroll" : source == .pinch ? "pinch" : "touch") }
    }

    fileprivate func pointerGestureEnded(_ source: MapInputSources, velocity: CGPoint? = nil) {
        Perf.probe(.touchFlagCleared, source == .scroll ? 1 : 2)
        heldInputs.remove(source)
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — momentum: the pan recogniser ends when the fingers lift and the trackpad's momentum events
        // never reach it (probe: 0 `.changed` after `.ended`), so a flick stopped dead. Coast from the lift velocity, as a
        // touch pan does (pt / s → pt per 60 Hz frame). The spring (and the coast) wait for this frame's queued movement.
        if let v = velocity, heldInputs.isEmpty {
            let c = CGPoint(x: v.x / 60, y: v.y / 60)
            if hypot(c.x, c.y) >= coastLaunchThreshold { coastVelocity = c; Perf.probe(.coastSeeded, Double(hypot(c.x, c.y))) }
        }
        springDueAfterPending = true
        #else
        springCameraInsideBounds()
        #endif
    }

    /// Pan by a scroll delta, the same sense and speed as a finger drag.
    fileprivate func pointerPan(by t: CGPoint) {
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — the camera moves only inside `update`: queue the delta (60–170 scroll events a second become
        // one camera write per frame, and no frame is drawn with a camera the ring and pills haven't seen).
        pendingCamera.pan.x += t.x; pendingCamera.pan.y += t.y; pendingCamera.events += 1
        return
        #else
        Perf.probe(.cameraWriteOutsideUpdate)
        #endif
        let desired = CGPoint(x: model.camera.position.x - t.x * panMultiplier * model.camera.scale,
                              y: model.camera.position.y + t.y * panMultiplier * model.camera.scale)
        model.camera.position = rubberBanded(desired)
    }

    /// Zoom by `factor` (> 1 zooms out) keeping the scene point under `viewPoint` still — around the cursor.
    fileprivate func pointerZoom(by factor: CGFloat, at viewPoint: CGPoint) {
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — queued like the pan (any pan queued before it is applied first, so the order holds).
        if pendingCamera.pan != .zero { pendingCamera.zoomAfterPan = true }
        pendingCamera.zoom *= factor; pendingCamera.anchor = viewPoint; pendingCamera.events += 1
        return
        #else
        Perf.probe(.cameraWriteOutsideUpdate)
        #endif
        applyPointerZoom(by: factor, at: viewPoint)
    }

    fileprivate func applyPointerZoom(by factor: CGFloat, at viewPoint: CGPoint) {
        let before = model.camera.viewToWorld(viewPoint)   // 2d · 1.3 — the model's projection (was convertPoint(fromView:))
        model.camera.scale = (model.camera.scale * factor).clamped(to: 0.25...4.0)
        let after = model.camera.viewToWorld(viewPoint)
        model.camera.position = rubberBanded(CGPoint(x: model.camera.position.x + before.x - after.x,
                                                   y: model.camera.position.y + before.y - after.y))
        applyOrbScales()
    }

    /// Sweep 2b · 2.1 (Mac) — the scroll / pinch / drag movement since the last frame, applied first thing in `update`.
    typealias PendingCamera = MapPendingCamera   // 2d · 1.3 — the model's (`model.camera.pending`)

    func applyPendingCamera() {
        let p = pendingCamera
        guard p.events > 0 else { return }
        pendingCamera = PendingCamera()
        Perf.probe(.pendingCamApplied, Double(p.events))
        func pan() {
            guard p.pan != .zero else { return }
            let desired = CGPoint(x: model.camera.position.x - p.pan.x * panMultiplier * model.camera.scale,
                                  y: model.camera.position.y + p.pan.y * panMultiplier * model.camera.scale)
            model.camera.position = rubberBanded(desired)
        }
        if p.zoomAfterPan || p.zoom == 1 { pan() }
        if p.zoom != 1 { applyPointerZoom(by: p.zoom, at: p.anchor) }
        if !p.zoomAfterPan && p.zoom != 1 { pan() }
    }

    /// View › Zoom In / Zoom Out (around the middle) and Zoom to Fit (the whole library), eased like the other camera
    /// glides.
    static let keyboardZoomKey = "keyboardZoom"

    func keyboardZoom(_ command: AppCommand) {
        #if DEBUG
        Self.debugKeyboardZooms += 1
        #endif
        wakeFromRest("keyboardZoom")
        coastVelocity = .zero
        model.camera.removeTween(PanBounds.springKey)
        let scale: CGFloat, centre: CGPoint
        switch command {
        case .zoomIn:  scale = model.camera.scale / 1.5; centre = model.camera.position
        case .zoomOut: scale = model.camera.scale * 1.5; centre = model.camera.position
        default:
            let radius = panBoundsLimit / PanBounds.slack
            scale = radius / max(0.5 * min(size.width, size.height) * 0.92, 1)
            centre = panBoundsCentre
        }
        let target = scale.clamped(to: 0.25...4.0)
        // 2d · 1.3 — a model glide (was SKAction.group([scale(to:), move(to:)]), easeInEaseOut, on the camera node)
        model.camera.run(MapTween(key: Self.keyboardZoomKey, toCentre: SIMD2(centre.x, centre.y), toScale: Double(target),
                                  duration: 0.3, curve: .easeInEaseOut))
    }

    /// Hover: a light ring and the orb's title tag (what a glance at an orb tells you), cleared when the pointer
    /// leaves. Draws only when the orb under the pointer changes; at rest the Map stays paused.
    fileprivate func pointerHover(at viewPoint: CGPoint?) {
        #if DEBUG
        if MapProofClock.owns && !MapProofClock.hoverDriven { return }   // 2d stage 0 — only the harness's own hover while it runs
        #endif
        var id: String?
        var dragging = false
        if case .honeycomb = gestureState { dragging = true }
        if let viewPoint, !dragging {
            let p = model.camera.viewToWorld(viewPoint)   // 2d · 1.3 — the model's projection
            if let shape = orbHit(p), let name = shape.name, name.hasPrefix("node:") {
                id = String(name.dropFirst(5))
            }
        }
        guard id != hoveredOrbID else { return }
        hoveredOrbID = id
        hoverRing?.removeFromParent(); hoverRing = nil
        hoverTitle = nil
        if canvasState?.hoverTag != nil { canvasState?.hoverTag = nil }
        hoverRingRadius = 0
        Perf.probe(.hoverWake, restPaused ? 1 : 0)
        wakeFromRest("hover")
        guard let id, nodeSprites[id] != nil else { return }
        // Mac fix-up X2 — both live on the CAMERA (screen space), drawn at the current zoom every frame they're up: a
        // constant 2 pt stroke and 13 pt text, crisp at any zoom (on the orb they were rasterised once and magnified).
        let ring = SKShapeNode()
        ring.strokeColor = currentIsLight ? UIColor(white: 0, alpha: 0.35) : UIColor(white: 1, alpha: 0.5)
        ring.fillColor = .clear
        ring.lineWidth = 2
        ring.zPosition = 40
        ring.name = "hoverRing"
        cameraNode.addChild(ring)
        hoverRing = ring
        // Mac D0.4/D0.5 — the title tag is SwiftUI (above the region pills, in the app font); the scene places it.
        if let node = currentNodes.first(where: { $0.id == id }), !node.title.isEmpty {
            hoverTitle = node.title
            hoverTint = bubbleColor(for: node)
            hoverTagSize = MapHoverTagMetrics.size(of: node.title)
        }
        updateHoverOverlay()
    }

    /// Mac fix-up X2 — place the hover ring + label on the hovered orb (screen space). Every frame while one is up (the
    /// orb moves with pans, zooms and the annulus); nothing at rest, when nothing moves.
    func updateHoverOverlay() {
        guard let id = hoveredOrbID, let ring = hoverRing, let sprite = nodeSprites[id], let parent = sprite.parent else { return }
        let cam = model.camera.scale
        let centre = model.camera.worldToCamera(convert(sprite.position, from: parent))   // screen pt from the middle (2d · 1.3)
        let radius = (nodeOnScreenDiameter[id] ?? ((sprite.userData?["radius"] as? CGFloat ?? 30) * 2 * sprite.xScale / max(cam, 0.0001))) / 2
        let r = radius + 4
        if abs(r - hoverRingRadius) > 0.25 {
            ring.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            hoverRingRadius = r
        }
        ring.position = centre
        guard let title = hoverTitle else { return }
        // Only while the orb's own title is too small to read: once the orb is big enough for its title, the tag would
        // just repeat it.
        guard 2 * radius < Self.hoverLabelMaxOrbDiameter, view != nil else {
            if canvasState?.hoverTag != nil { canvasState?.hoverTag = nil }
            return
        }
        let p = hoverLabelPosition(id: id, centre: centre, ringRadius: r, labelSize: hoverTagSize)
        let v = model.camera.cameraToView(p)   // 2d · 1.3
        if let t = canvasState?.hoverTag, t.id == id, hypot(t.centre.x - v.x, t.centre.y - v.y) < 0.25 { return }
        canvasState?.hoverTag = CanvasState.HoverTagInfo(id: id, title: title, tint: hoverTint, centre: v)
    }

    /// The hover tag shows while the orb is smaller than this on screen (pt): below it the title inside the orb is
    /// under ~8 pt or still fading in (it starts at LensTuning.labelLOD = 33 pt).
    static let hoverLabelMaxOrbDiameter: CGFloat = 96

    /// Just below the ring, or just above it when that side runs into fewer neighbouring orbs (screen space).
    private func hoverLabelPosition(id: String, centre: CGPoint, ringRadius r: CGFloat, labelSize: CGSize) -> CGPoint {
        let gap: CGFloat = 7   // clears the tag's backing
        let below = CGPoint(x: centre.x, y: centre.y - r - gap - labelSize.height / 2)
        let above = CGPoint(x: centre.x, y: centre.y + r + gap + labelSize.height / 2)
        func overlap(_ c: CGPoint) -> CGFloat {
            let box = CGRect(x: c.x - labelSize.width / 2 - 3, y: c.y - labelSize.height / 2 - 2,
                             width: labelSize.width + 6, height: labelSize.height + 4)
            var total: CGFloat = 0
            for other in orderedIDs where other != id {   // 2d · 1.1 — fixed order (a sum of overlaps)
                guard let s = nodeSprites[other], let d = nodeOnScreenDiameter[other], let parent = s.parent else { continue }
                let o = model.camera.worldToCamera(convert(s.position, from: parent))   // 2d · 1.3
                let rr = d / 2
                guard o.x + rr > box.minX, o.x - rr < box.maxX, o.y + rr > box.minY, o.y - rr < box.maxY else { continue }
                total += box.intersection(CGRect(x: o.x - rr, y: o.y - rr, width: 2 * rr, height: 2 * rr)).width
                    * box.intersection(CGRect(x: o.x - rr, y: o.y - rr, width: 2 * rr, height: 2 * rr)).height
            }
            return total
        }
        let ob = overlap(below)
        return ob == 0 ? below : (overlap(above) < ob ? above : below)
    }

    #if DEBUG
    /// C2 self-test hooks: drive the pointer paths exactly as the recognisers do.
    var debugCamera: (position: CGPoint, scale: CGFloat) { (model.camera.position, model.camera.scale) }
    var debugHoveredOrbID: String? { hoveredOrbID }
    var debugHoverTitle: String? { hoverTitle }
    /// X2 — the hover overlay in view points: ring centre + radius, label frame (nil when hidden).
    var debugHoverOverlay: (ringCentre: CGPoint, ringRadius: CGFloat, label: CGRect?, orbDiameter: CGFloat)? {
        guard let ring = hoverRing, let id = hoveredOrbID else { return nil }
        func toView(_ p: CGPoint) -> CGPoint { model.camera.cameraToView(p) }   // 2d · 1.3
        let c = toView(ring.position)
        var label: CGRect?
        if let t = canvasState?.hoverTag, t.id == id {   // D0.4 — the SwiftUI tag's frame (its metrics are shared)
            label = CGRect(x: t.centre.x - hoverTagSize.width / 2, y: t.centre.y - hoverTagSize.height / 2,
                           width: hoverTagSize.width, height: hoverTagSize.height)
        }
        return (c, hoverRingRadius, label, nodeOnScreenDiameter[id] ?? 0)
    }
    /// X2 — on-screen orb circles (view points) for the neighbour check.
    func debugOrbCircle(_ id: String) -> (CGPoint, CGFloat)? {
        guard let p = debugOrbViewPoint(id), let d = nodeOnScreenDiameter[id] else { return nil }
        return (p, d / 2)
    }
    func debugOrbViewPoint(_ id: String) -> CGPoint? {
        guard let s = nodeSprites[id], let parent = s.parent else { return nil }
        return model.camera.worldToView(convert(s.position, from: parent))   // 2d · 1.3
    }
    var debugOrbIDs: [String] { nodeSprites.keys.sorted() }
    var debugTitledOrbIDs: [String] { currentNodes.filter { !$0.title.isEmpty }.map(\.id) }
    func debugPointerGesture(_ body: (CorpusPhysicsScene) -> Void) {
        pointerGestureBegan(.scroll); body(self); applyPendingCamera(); pointerGestureEnded(.scroll)
    }
    func debugPointerZoom(by f: CGFloat, at p: CGPoint) { pointerZoom(by: f, at: p) }
    func debugSetCameraScale(_ s: CGFloat) { wakeFromRest("debug"); model.camera.scale = s; applyOrbScales() }
    /// E fix-up G3 — the rest machinery's state in one line, and how often ⌘0 reached this scene.
    var debugRestLine: String {
        String(format: "rest=%d busy=%@ camActions=%d [spring=%d kz=%d] scale=%.3f pos=(%.0f,%.0f) frames/s=%d viewPaused=%d hidden=%d",
               restPaused ? 1 : 0, restBusyReason ?? "-", model.camera.isTweening ? 1 : 0,
               model.camera.hasTween(PanBounds.springKey) ? 1 : 0, model.camera.hasTween(Self.keyboardZoomKey) ? 1 : 0,
               model.camera.scale, model.camera.position.x, model.camera.position.y, recentRenderTimes.count,
               (view?.isPaused ?? false) ? 1 : 0, (view?.window == nil) ? 1 : 0)
    }
    var debugRestPaused: Bool { restPaused }
    var debugRenderedLastSecond: Int { recentRenderTimes.count }
    static var debugKeyboardZooms = 0
    /// G3 — how far (view pt) the published region pills sit from where this frame's FINAL camera puts their orbs
    /// (measured at the end of the frame, after actions). Max since the last reset.
    static var debugLabelLagOn = false
    static var debugLabelLagMax: CGFloat = 0
    static var debugLabelLagFrames = 0
    func debugMeasureLabelLag() {
        guard let view, let published = canvasState?.territoryLabels, !published.isEmpty else { return }
        var worst: CGFloat = 0
        for info in published {
            guard let label = territoryLabelData.first(where: { $0.key == info.key }) else { continue }
            var sum = CGPoint.zero, n: CGFloat = 0
            for id in label.memberIDs { if let sp = nodeSprites[id] { sum.x += sp.position.x; sum.y += sp.position.y; n += 1 } }
            guard n > 0 else { continue }
            let p = model.camera.worldToView(CGPoint(x: sum.x / n, y: sum.y / n))   // 2d · 1.3
            worst = max(worst, hypot(p.x - info.screenPosition.x, p.y - info.screenPosition.y))
        }
        Self.debugLabelLagMax = max(Self.debugLabelLagMax, worst)
        Self.debugLabelLagFrames += 1
    }
    /// X2 — centre the camera on an orb at a scale.
    func debugCentre(on id: String, scale: CGFloat) {
        guard let s = nodeSprites[id], let parent = s.parent else { return }
        wakeFromRest("debug")
        model.camera.removeAllTweens()
        model.camera.scale = scale
        model.camera.position = convert(s.position, from: parent)
        applyOrbScales()
    }
    /// X2 — the scene through its camera rendered OFFSCREEN (SKRenderer, 2×) to a PNG: what the SKView would draw now,
    /// even with the display asleep (a locked Mac presents no frames, so a window snapshot shows an old one).
    func debugRenderStill(to path: String) -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return false }
        let w = Int(size.width * 2), h = Int(size.height * 2)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc), let cb = queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let renderer = SKRenderer(device: device)
        renderer.scene = self
        renderer.render(withViewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, renderPassDescriptor: pass)
        cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let img = ctx.makeImage(), let data = UIImage(cgImage: img).pngData() else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
    var debugHoverInScreenSpace: Bool { hoverRing?.parent === cameraNode }
    func debugPointerPan(by t: CGPoint) { pointerPan(by: t) }
    func debugPointerHover(at p: CGPoint?) { pointerHover(at: p) }
    /// C5 — the orb menu's item titles at a view point ([] = no menu).
    func debugContextMenuTitles(at p: CGPoint) -> [String] {
        guard let input = pointerInput, let id = orbID(atViewPoint: p),
              let menu = input.entryMenu(id: id, isPrivate: nodeIsPrivate(id)) else { return [] }
        func titles(_ m: UIMenu) -> [String] { m.children.flatMap { ($0 as? UIMenu).map(titles) ?? [$0.title] } }
        return titles(menu)
    }
    var debugRecognizers: String {
        (view?.gestureRecognizers ?? []).compactMap { g -> String? in
            switch g {
            case let p as UIPinchGestureRecognizer: return "pinch(touchTypes=\(p.allowedTouchTypes.map(\.intValue)))"
            case let p as UIPanGestureRecognizer where p.allowedTouchTypes.isEmpty: return "scroll(mask=\(p.allowedScrollTypesMask.rawValue))"
            case is UIHoverGestureRecognizer: return "hover"
            default: return nil
            }
        }.joined(separator: " ")
    }
    func debugSceneUnder(_ p: CGPoint) -> CGPoint { model.camera.viewToWorld(p) }   // 2d · 1.3
    #endif
}

// MARK: - Comparable clamping helper

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// live-48 — the Map's heat safety net for the Pro looks (TestFlight / DEBUG). Cached, refreshed by the system's
/// notifications (main queue). `stressed` = Low Power or thermal ≥ .serious → a 60 fps cap on every look + the small-orb
/// level of detail on every orb; `critical` = thermal ≥ .critical → Flat until it cools. DEBUG
/// `-MapHeatSim lowpower|serious|critical` fakes the state for stills.
extension Notification.Name {
    /// `MapHeatGuard` re-read Low Power / the thermal state (main queue).
    static let mapHeatGuardChanged = Notification.Name("mapHeatGuardChanged")
}

final class MapHeatGuard {
    static let shared = MapHeatGuard()
    private(set) var stressed = false
    private(set) var critical = false
    /// Low Power Mode is on (else `stressed` means the phone is hot) — for the Gravity wells row's caption.
    private(set) var lowPower = false
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    /// `-MapHeatSim <state>`; `-MapHeatSimClearAfter <s>` drops it after s seconds (the "returns by itself" check).
    private var debugSim = UserDefaults.standard.string(forKey: "MapHeatSim")
    #endif
    private init() {
        refresh(notify: false)   // no post from inside `shared`'s own initialiser (a listener would re-enter it)
        let nc = NotificationCenter.default
        for n in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        #if DEBUG
        let secs = UserDefaults.standard.double(forKey: "MapHeatSimClearAfter")
        if secs > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self] in self?.debugSim = nil; self?.refresh() }
        }
        #endif
    }
    private func refresh(notify: Bool = true) {
        var t = ProcessInfo.processInfo.thermalState
        var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        #if DEBUG
        switch debugSim {
        case "lowpower": lowPower = true
        case "serious": t = .serious
        case "critical": t = .critical
        case "normal": t = .nominal; lowPower = false   // 2d stage 0 — the proof harness: never stressed, whatever the Mac's state
        default: break
        }
        #endif
        stressed = lowPower || t.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        critical = t.rawValue >= ProcessInfo.ThermalState.critical.rawValue
        self.lowPower = lowPower
        if notify { NotificationCenter.default.post(name: .mapHeatGuardChanged, object: nil) }
        #if DEBUG || TESTFLIGHT
        NSLog("[MapHeatGuard] thermal=%d lowPower=%@ → %@", t.rawValue, lowPower ? "Y" : "n",
              critical ? "Flat" : stressed ? "60 fps + LOD" : "normal")
        #endif
    }
}

#if DEBUG
// MARK: - 1.1-A (6) Map ground measurement harness (DEBUG only — Release-inert)

/// What `-MapGroundCase <case>` (device trace) / `-MapGPUBench` (in-app offscreen bench) switch off:
/// - `wellsOff`: the dots stay on the lattice (grid shader mode 0); the field is still built because the ripple reads it.
/// - `rippleOff`: `u_ripple_amt` = 0 (dark only; the grid then outputs premultiplied dots over the SwiftUI ground).
/// - `wellsRippleOff`: both (what a "Gravity wells" toggle that also drops the mass-field glow would leave).
/// - `dotsOff`: the dot coverage forced to 0 in the shader (the compiler drops the lattice); the ground + ripple remain.
/// - `gridOff`: the whole ground node hidden. `titlesOff`: orb titles hidden. `orbsOff`: orb sprites (and their titles)
///   hidden. `empty`: grid + orbs hidden (clear + SpriteKit overhead).
enum MapGroundCase: String, CaseIterable {
    case all, wellsOff, rippleOff, wellsRippleOff, dotsOff, gridOff, titlesOff, orbsOff, empty
    case sheen, sheenWellsOff   // 1.1-B — the sheen forced on (with the wells; and with them off, where it must cost 0)
    var wellsOff: Bool { self == .wellsOff || self == .wellsRippleOff || self == .sheenWellsOff }
    var sheenForced: Bool { self == .sheen || self == .sheenWellsOff }
    var rippleOff: Bool { self == .rippleOff || self == .wellsRippleOff }
}

extension CorpusPhysicsScene {
    /// Per frame, after `applyMapComp` (which re-pushes the ripple each frame).
    func applyGroundCaseGridDebug() {
        guard let grid = gridNode else { return }
        if groundCase.rippleOff { grid.fillShader?.uniformNamed("u_ripple_amt")?.floatValue = 0 }
        let hideGrid = groundCase == .gridOff || groundCase == .empty
        if grid.isHidden != hideGrid { grid.isHidden = hideGrid }
        let dotsOff = groundCase == .dotsOff
        if dotsOff != groundCaseDotsOffApplied {
            BackgroundGridNode.debugRebuildShader(grid, dotsOff: dotsOff)
            groundCaseDotsOffApplied = dotsOff
        }
    }

    /// Per frame, after `applyOrbScales` / `syncGlassOrbs` (so nothing re-shows what this hides).
    func applyGroundCaseNodesDebug() {
        let hideOrbs = groundCase == .orbsOff || groundCase == .empty
        let hideTitles = groundCase == .titlesOff
        if !hideOrbs && !hideTitles {
            if !groundCaseHidden.isEmpty { groundCaseHidden.forEach { $0.isHidden = false }; groundCaseHidden = [] }
            return
        }
        for (_, sp) in nodeSprites {
            let n: SKNode? = hideOrbs ? sp : sp.children.first { $0.name == "titleLabel" }
            if let n, !n.isHidden { n.isHidden = true; groundCaseHidden.append(n) }
        }
    }

    /// `-MapAutoPan`: drift the camera on a 12 pt (on-screen) circle every 4 s — the Map stays "active" (full frame rate,
    /// the warp field rebuilt every frame), like a slow pan, with no touch. The bench pans the same way.
    func applyAutoPanDebug(_ t: TimeInterval) {
        guard Self.autoPanDebug || benchRunning else { autoPanLastPhase = nil; return }
        let ph = t * 2 * Double.pi / 4
        defer { autoPanLastPhase = ph }
        guard let last = autoPanLastPhase else { return }
        let r = 12 * Double(model.camera.scale)
        model.camera.position.x += CGFloat(r * (cos(ph) - cos(last)))
        model.camera.position.y += CGFloat(r * (sin(ph) - sin(last)))
    }

    /// `-MapGPUBench`: ~20 s after the Map mounts (after `-MapFrameOrbs` / `-MapZoom` at 14 s), pause the SKView and render
    /// THIS scene offscreen with `SKRenderer` at the view's pixel size, every `MapGroundCase` in turn (two rounds), reading
    /// `MTLCommandBuffer` GPU start/end per frame. Results → `Caches/mapgpubench.txt` + NSLog `[MAPBENCH]`.
    func scheduleGPUBenchIfAsked() {
        guard ProcessInfo.processInfo.arguments.contains("-MapGPUBench") else { return }
        let delay = Double(UserDefaults.standard.string(forKey: "MapGPUBenchDelay") ?? "") ?? 20
        afterWaking(delay) { [weak self] in self?.runGPUBench() }
    }

    private func runGPUBench() {
        guard let view = view, let dev = MTLCreateSystemDefaultDevice(), let queue = dev.makeCommandQueue() else { return }
        let k = view.contentScaleFactor
        let W = Int(view.bounds.width * k), H = Int(view.bounds.height * k)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
        guard let target = dev.makeTexture(descriptor: td) else { return }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear; rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let r = SKRenderer(device: dev)
        r.scene = self
        r.ignoresSiblingOrder = view.ignoresSiblingOrder
        r.shouldCullNonVisibleNodes = view.shouldCullNonVisibleNodes
        view.isPaused = true
        isPaused = false
        benchRunning = true
        let startCase = groundCase
        let warm = 40, measure = Int(UserDefaults.standard.string(forKey: "MapGPUBenchFrames") ?? "") ?? 240
        var t = CACurrentMediaTime()
        var lines: [String] = []
        let titles = nodeTitleLodFade.values.filter { $0 > 0 }.count
        lines.append(String(format: "MAPBENCH %dx%d px  orbs %d  titles-visible %d  camScale %.3f  light %@  device %@",
                            W, H, nodeSprites.count, titles, Double(model.camera.scale), currentIsLight ? "Y" : "n", dev.name))
        lines.append("case             GPU-ts med | encode ms med | commit→done ms med  p10   p90 | update CPU ms | warp CPU ms | warpMode")
        func pct(_ a: [Double], _ q: Double) -> Double { a.isEmpty ? 0 : a.sorted()[min(a.count - 1, Int(Double(a.count) * q))] }
        let rounds = Int(UserDefaults.standard.string(forKey: "MapGPUBenchRounds") ?? "") ?? 2
        for round in 1...rounds {
            // 1.1-B: `-MapGPUBenchCases all,sheen,…` runs just those cases.
            let only = (UserDefaults.standard.string(forKey: "MapGPUBenchCases") ?? "").split(separator: ",").compactMap { MapGroundCase(rawValue: String($0)) }
            // 1.0r S1c — `-MapGPUBenchRisoAB`: each case twice, Riso pre-fix (legacy) then fixed, in this launch.
            let risoAB = ProcessInfo.processInfo.arguments.contains("-MapGPUBenchRisoAB")
            for (c, legacy) in (only.isEmpty ? MapGroundCase.allCases + [.all] : only).flatMap({ c in risoAB ? [(c, true), (c, false)] : [(c, false)] }) {
                groundCase = c
                if risoAB { Self.dotsLegacyDebug = legacy }
                var gpu: [Double] = [], wall: [Double] = [], upd: [Double] = [], warp: [Double] = [], enc: [Double] = []
                var modes = Set<Int>()
                for i in 0..<(warm + measure) {
                    t += 1.0 / 120
                    benchWarpCPU = 0
                    let c0 = CACurrentMediaTime()
                    r.update(atTime: t)
                    let c1 = CACurrentMediaTime()
                    guard let cb = queue.makeCommandBuffer() else { continue }
                    r.render(withViewport: CGRect(x: 0, y: 0, width: W, height: H), commandBuffer: cb, renderPassDescriptor: rpd)
                    let c1b = CACurrentMediaTime()
                    cb.commit(); cb.waitUntilCompleted()
                    let c2 = CACurrentMediaTime()
                    if i >= warm {
                        gpu.append((cb.gpuEndTime - cb.gpuStartTime) * 1000); enc.append((c1b - c1) * 1000)
                        wall.append((c2 - c1b) * 1000); upd.append((c1 - c0) * 1000); warp.append(benchWarpCPU * 1000)
                        modes.insert(lastWarpMode)
                    }
                }
                let cname = risoAB ? "\(c.rawValue)/\(legacy ? "pre" : "fix")" : c.rawValue
                lines.append(String(format: "r%d %-14@ %6.3f   | %7.3f       | %7.3f  %6.3f %6.3f        | %7.3f       | %7.3f     | %@",
                                    round, cname as NSString, pct(gpu, 0.5), pct(enc, 0.5), pct(wall, 0.5), pct(wall, 0.1),
                                    pct(wall, 0.9), pct(upd, 0.5), pct(warp, 0.5),
                                    modes.sorted().map(String.init).joined(separator: ",") as NSString))
                if round == 1, c == .all || c == .dotsOff || c == .sheen, let src = gridNode?.fillShader?.source,
                   let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                    try? src.write(to: dir.appendingPathComponent("grid-\(c.rawValue).glsl"), atomically: true, encoding: .utf8)
                }
            }
        }
        groundCase = startCase; Self.dotsLegacyDebug = false
        benchRunning = false
        view.isPaused = false
        let text = lines.joined(separator: "\n") + "\n"
        for l in lines { NSLog("[MAPBENCH] %@", l) }
        if let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let url = dir.appendingPathComponent("mapgpubench.txt")
            let prev = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (prev + text).write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
#endif

#if DEBUG
// MARK: - 1.1-B ground study export (DEBUG only — Release-inert)

extension CorpusPhysicsScene {
    /// The last warp field built (bytes RGBA, w, h) and its packed inputs — stashed by `updateGridWarp` / `buildWarpField`.
    static var debugLastField: ([UInt8], Int, Int) = ([], 0, 0)
    static var debugLastPacked: [[Double]] = []
    static var debugLastWarp: [String: Double] = [:]

    /// `-ExportMapLayout <tag>`: after the orbs settle (and `-MapFrameOrbs` has framed), write the Map AS DRAWN — every
    /// orb's position / size / shader attributes / title lines, both shaders' uniforms, the warp field and its inputs —
    /// to `Caches/maplayout-<tag>-<dark|light>.json`, in four steps a Mac script screenshots between (NSLog
    /// `[EXPORTMAP] ready <step>`): dark with titles, dark without, light with titles, light without. No territory pills.
    /// Sample Library only (the study's data) — never point it at a real library.
    func scheduleMapLayoutExportIfAsked() {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-ExportMapLayout"), i + 1 < a.count else { return }
        let tag = a[i + 1]
        whenOrbsSettled(after: 18) { [weak self] in self?.runMapLayoutExport(tag: tag) }
    }

    private func runMapLayoutExport(tag: String) {
        inkTourActive = true   // no territory pills
        let key = AppearanceOverride.storageKey
        let steps: [(Double, () -> Void)] = [
            // After each flip, nudge the camera 0.05 pt so the warp field rebuilds for the new Map (the field's dirty check
            // doesn't see an appearance flip with a still camera — any pan rebuilds it).
            (0, { UserDefaults.standard.set("dark", forKey: key) }),
            (2, { [weak self] in self?.model.camera.position.x += 0.05 }),
            (5, { [weak self] in self?.writeMapLayout(tag: tag); NSLog("[EXPORTMAP] ready dark-titles") }),
            (7, { [weak self] in self?.groundCase = .titlesOff }),
            (2, { NSLog("[EXPORTMAP] ready dark-notitles") }),
            (7, { [weak self] in self?.groundCase = .all; UserDefaults.standard.set("light", forKey: key) }),
            (2, { [weak self] in self?.model.camera.position.x -= 0.05 }),
            (5, { [weak self] in self?.writeMapLayout(tag: tag); NSLog("[EXPORTMAP] ready light-titles") }),
            (7, { [weak self] in self?.groundCase = .titlesOff }),
            (2, { NSLog("[EXPORTMAP] ready light-notitles") }),
            (7, { [weak self] in self?.groundCase = .all; NSLog("[EXPORTMAP] done") }),
        ]
        var t = 0.0
        for (d, f) in steps { t += d; afterWaking(t, f) }
    }

    private func writeMapLayout(tag: String) {
        func uniforms(_ list: [SKUniform]) -> [String: Any] {
            var out: [String: Any] = [:]
            for u in list {
                switch u.uniformType {
                case .float: out[u.name] = u.floatValue
                case .floatVector2: let v = u.vectorFloat2Value; out[u.name] = [v.x, v.y]
                case .floatVector3: let v = u.vectorFloat3Value; out[u.name] = [v.x, v.y, v.z]
                case .floatVector4: let v = u.vectorFloat4Value; out[u.name] = [v.x, v.y, v.z, v.w]
                case .floatMatrix4:
                    let m = u.matrixFloat4x4Value
                    out[u.name] = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
                default: break
                }
            }
            return out
        }
        func v4(_ s: SKSpriteNode, _ n: String) -> [Float]? {
            guard let v = s.value(forAttributeNamed: n) else { return nil }
            let x = v.vectorFloat4Value; return [x.x, x.y, x.z, x.w]
        }
        var orbs: [[String: Any]] = []
        for id in nodeSprites.keys.sorted() {
            guard let sp = nodeSprites[id], let par = sp.parent else { continue }
            let p = convert(sp.position, from: par)
            var o: [String: Any] = ["id": id, "x": p.x, "y": p.y, "xScale": sp.xScale, "hidden": sp.isHidden, "alpha": sp.alpha,
                                    "z": sp.zPosition]
            if let h = nodeRestingPositions[id] { let hp = convert(h, from: par); o["homeX"] = hp.x; o["homeY"] = hp.y }
            o["intrinsic"] = nodeIntrinsicRadii[id] ?? 0
            o["restingScale"] = nodeRestingScales[id] ?? 1
            o["onScreen"] = nodeOnScreenDiameter[id] ?? 0
            o["lodFade"] = nodeTitleLodFade[id] ?? 0
            if let s = sp as? SKSpriteNode {
                o["flatShader"] = s.shader === orbSpriteShader
                o["size"] = [s.size.width, s.size.height]   // SCALED (× xScale)
                o["a_node_color"] = v4(s, "a_node_color"); o["a_stroke_color"] = v4(s, "a_stroke_color")
                o["a_wash"] = v4(s, "a_wash")
                if let g = s.value(forAttributeNamed: "a_geom") { let x = g.vectorFloat2Value; o["a_geom"] = [x.x, x.y] }
                if let d = s.value(forAttributeNamed: "a_defocus") { o["a_defocus"] = d.floatValue }
            }
            if let t = sp.children.first(where: { $0.name == "titleLabel" }) {
                var ti: [String: Any] = ["text": (t.userData?["fullTitle"] as? String) ?? "", "z": t.zPosition,
                                         "pointSize": (t.userData?["msdfPointSize"] as? CGFloat) ?? 0,
                                         "lines": (t.userData?["debugLines"] as? [String]) ?? [],
                                         "lineHeightEm": (t.userData?["debugLineHeightEm"] as? CGFloat) ?? 1.2,
                                         "inkBox": (t.userData?["inkBox"] as? [Float]) ?? []]
                if let g = t.children.first as? SKSpriteNode {
                    ti["ink"] = v4(g, "a_glyph_color"); ti["halo"] = v4(g, "a_halo")
                }
                o["title"] = ti
            }
            orbs.append(o)
        }
        let (fb, fw, fh) = Self.debugLastField
        let json: [String: Any] = [
            "tag": tag, "light": currentIsLight, "orbs": orbs,
            "view": ["w": view?.bounds.width ?? 0, "h": view?.bounds.height ?? 0, "contentScale": view?.contentScaleFactor ?? 3],
            "scene": ["w": size.width, "h": size.height],
            "camera": ["x": model.camera.position.x, "y": model.camera.position.y, "scale": model.camera.scale],
            "gridUniforms": uniforms(gridNode?.fillShader?.uniforms ?? []),
            "gridHidden": gridNode?.isHidden ?? true,
            "orbUniforms": uniforms(orbSpriteShader.uniforms),
            "field": ["w": fw, "h": fh, "rgba": Data(fb).base64EncodedString()],
            "warp": Self.debugLastWarp, "packed": Self.debugLastPacked, "lastWarpMode": lastWarpMode,
            "tuning": [
                "lens": ["zoomIn": LensTuning.zoomIn, "zoomOut": LensTuning.zoomOut, "minShrink": LensTuning.minShrink,
                         "labelLOD": LensTuning.labelLOD, "labelBoxFactor": LensTuning.labelBoxFactor],
                "annulus": ["amplitude": AnnulusTuning.amplitude, "onset": AnnulusTuning.onset, "rampWidth": AnnulusTuning.rampWidth,
                            "radius": AnnulusTuning.radius],
                "warp": ["reachOrbRadii": GridWarpTuning.reachOrbRadii, "depthOrbRadii": GridWarpTuning.depthOrbRadii,
                         "massLaw": GridWarpTuning.massLaw, "sign": GridWarpTuning.sign,
                         "massInfluenceDark": GridWarpTuning.massInfluence(isLight: false),
                         "massInfluenceLight": GridWarpTuning.massInfluence(isLight: true),
                         "dotShrinkDark": GridWarpTuning.dotShrink(isLight: false), "dotShrinkLight": GridWarpTuning.dotShrink(isLight: true),
                         "maxWarpOrbs": BackgroundGridNode.maxWarpOrbs, "massCeiling": BackgroundGridNode.warpMassCeiling],
                "comp": ["focusOnset": MapCompTuning.defFocusOnset, "focusRamp": MapCompTuning.defFocusRamp,
                         "topEdge0": MapCompTuning.topEdge0, "topEdge1": MapCompTuning.topEdge1,
                         "botEdge0": MapCompTuning.botEdge0, "botEdge1": MapCompTuning.botEdge1]
            ]
        ]
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return }
        let url = dir.appendingPathComponent("maplayout-\(tag)-\(currentIsLight ? "light" : "dark").json")
        try? data.write(to: url)
        NSLog("[EXPORTMAP] wrote %@ (%d orbs, %d bytes)", url.lastPathComponent, orbs.count, data.count)
    }
}
#endif

#if DEBUG || PANBENCH
// MARK: - 1.1-B fix-up (A) — `-PanBench`: scripted fast pans + frame timing (DEBUG / -D PANBENCH builds only)

/// Counters the bench reads (bumped at the title-ink, label-build and warp-field sites).
enum PanBench {
    static var restyles = 0, inkPicks = 0, titleBuilds = 0, fieldBuilds = 0
    static let on = ProcessInfo.processInfo.arguments.contains("-PanBench")
    static let noGround = ProcessInfo.processInfo.arguments.contains("-PanBenchNoGround")
    static let oldInk = ProcessInfo.processInfo.arguments.contains("-PanBenchOldInk")   // the pre-fix whole-Map re-pick
    static var state: State?
    struct Flick { let dir: CGPoint; var dts: [Double] = []; var cpu: [Double] = []; var c0 = (0, 0, 0, 0); var c1 = (0, 0, 0, 0); var fps = 0
        var budgets: [Double] = []; var n120 = 0; var thermal = ""; var wall = Date() }   // 1.1-C (C8): each frame's intended interval; frames asked at 120
    struct State { var t0: TimeInterval = 0; var lastT: TimeInterval = 0; var k = 0; var flicks: [Flick] = []; var released = false }
    /// Flick plan: 0.22 s drag at `speed` pt/s (screen), release into the real coast, 1.4 s to settle; 8 flicks R L U D R L U D.
    static let drag = 0.22, settle = 1.4
    static var speed: Double { Double(UserDefaults.standard.string(forKey: "PanBenchSpeed") ?? "") ?? 2600 }
    static var tag: String { UserDefaults.standard.string(forKey: "PanBenchTag") ?? "run" }
}

extension CorpusPhysicsScene {
    func panBenchTick(_ t: TimeInterval) {
        guard PanBench.on else { return }
        let delay = Double(UserDefaults.standard.string(forKey: "PanBenchDelay") ?? "") ?? 18
        if PanBench.state == nil {
            if hasRenderedFirstFrame, CACurrentMediaTime() - panBenchMountT > delay {
                let dirs = [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)]
                let rep = max(1, Int(UserDefaults.standard.string(forKey: "PanBenchRepeat") ?? "") ?? 1)   // 1.1-C (C8): a long session
                PanBench.state = .init(t0: t, lastT: t, flicks: Array(repeating: dirs + dirs, count: rep).flatMap { $0 }.map { .init(dir: $0) })
                PanBench.state?.flicks[0].c0 = (PanBench.restyles, PanBench.inkPicks, PanBench.titleBuilds, PanBench.fieldBuilds)
                wakeMap()
                NSLog("[PANBENCH] start tag=%@", PanBench.tag)
            }
            return
        }
        guard var st = PanBench.state, st.k < st.flicks.count else { return }
        let dt = t - st.lastT; st.lastT = t
        let local = t - st.t0
        let f = st.flicks[st.k]
        if local < PanBench.drag {
            heldInputs.insert(.touch)
            let d = PanBench.speed * dt * Double(panMultiplier)
            let desired = CGPoint(x: model.camera.position.x - f.dir.x * CGFloat(d) * model.camera.scale,
                                  y: model.camera.position.y + f.dir.y * CGFloat(d) * model.camera.scale)
            model.camera.position = rubberBanded(desired)
        } else if !st.released {
            st.released = true
            heldInputs.remove(.touch)
            coastVelocity = CGPoint(x: f.dir.x * PanBench.speed / 60, y: f.dir.y * PanBench.speed / 60)
        }
        let askFPS = askedMapFPS
        if local > 0 {
            st.flicks[st.k].dts.append(dt * 1000); st.flicks[st.k].budgets.append(1000.0 / Double(max(askFPS, 1)))
            if askFPS >= 120 { st.flicks[st.k].n120 += 1 }
        }
        st.flicks[st.k].fps = max(st.flicks[st.k].fps, askFPS)
        if local > PanBench.drag + PanBench.settle {
            st.flicks[st.k].c1 = (PanBench.restyles, PanBench.inkPicks, PanBench.titleBuilds, PanBench.fieldBuilds)
            st.flicks[st.k].thermal = Self.thermalString(); st.flicks[st.k].wall = Date()
            st.k += 1; st.t0 = t; st.released = false
            coastVelocity = .zero
            if st.k < st.flicks.count {
                st.flicks[st.k].c0 = (PanBench.restyles, PanBench.inkPicks, PanBench.titleBuilds, PanBench.fieldBuilds)
                wakeMap()
            } else {
                PanBench.state = st
                panBenchReport(st)
                return
            }
        }
        PanBench.state = st
    }

    func panBenchEnd(_ t0: TimeInterval) {
        guard PanBench.on, var st = PanBench.state, st.k < st.flicks.count else { return }
        st.flicks[st.k].cpu.append((CACurrentMediaTime() - t0) * 1000)
        PanBench.state = st
    }

    private var panBenchMountT: TimeInterval {
        if let v = userData?["panBenchMount"] as? TimeInterval { return v }
        let now = CACurrentMediaTime()
        if userData == nil { userData = [:] }
        userData?["panBenchMount"] = now
        return now
    }

    private func panBenchReport(_ st: PanBench.State) {
        func pct(_ a: [Double], _ p: Double) -> Double {
            let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
        }
        var lines: [String] = []
        let ov = MapGround.override(light: currentIsLight)
        lines.append(String(format: "[PANBENCH] tag=%@ look=%@ light=%@ ground=%@ sheen=%@ wells=%@ titles=%d speed=%.0f zoom=%.2f adaptive=%@ thermal=%@ lowPower=%@",
                            PanBench.tag, (mapTuning ?? .today).orbLook.rawValue, currentIsLight ? "Y" : "n",
                            ov == nil ? "default" : (ov!.gradient ? "custom-gradient" : "custom"),
                            MapSheen.active ? "on" : "off",
                            MapWells.active ? "on" : "off", nodeSprites.count, PanBench.speed, model.camera.scale,
                            MapAdaptiveRate.enabled ? "on" : "off(60)", Self.thermalString(),
                            ProcessInfo.processInfo.isLowPowerModeEnabled ? "Y" : "n"))
        var all: [Double] = [], allCPU: [Double] = []
        var hitchesAll = 0, all120 = 0
        for (i, f) in st.flicks.enumerated() {
            // A hitch = a frame later than 1.5× the interval asked for at that frame (8.3 ms at 120, 16.7 ms at 60).
            let h = zip(f.dts, f.budgets).filter { $0.0 > $0.1 * 1.5 }.count
            hitchesAll += h; all += f.dts; allCPU += f.cpu; all120 += f.n120
            lines.append(String(format: "[PANBENCH] flick %d t=%.0f thermal=%@ dir=(%.0f,%.0f) fps=%d at120=%d frames=%d hitches=%d dt p50=%.1f p95=%.1f max=%.1f | update p50=%.2f p95=%.2f max=%.2f ms | restyles=%d inkPicks=%d titleBuilds=%d fieldBuilds=%d",
                                i + 1, f.wall.timeIntervalSince(st.flicks[0].wall), f.thermal, f.dir.x, f.dir.y, f.fps, f.n120, f.dts.count, h, pct(f.dts, 0.5), pct(f.dts, 0.95), f.dts.max() ?? 0,
                                pct(f.cpu, 0.5), pct(f.cpu, 0.95), f.cpu.max() ?? 0,
                                f.c1.0 - f.c0.0, f.c1.1 - f.c0.1, f.c1.2 - f.c0.2, f.c1.3 - f.c0.3))
        }
        lines.append(String(format: "[PANBENCH] ALL frames=%d at120=%d switches=%d hitches=%d dt p50=%.1f p95=%.1f p99=%.1f max=%.1f | update p50=%.2f p95=%.2f p99=%.2f max=%.2f ms | restyles=%d inkPicks=%d titleBuilds=%d",
                            all.count, all120, adaptiveRate.switches.count, hitchesAll, pct(all, 0.5), pct(all, 0.95), pct(all, 0.99), all.max() ?? 0,
                            pct(allCPU, 0.5), pct(allCPU, 0.95), pct(allCPU, 0.99), allCPU.max() ?? 0,
                            st.flicks.last!.c1.0 - st.flicks[0].c0.0, st.flicks.last!.c1.1 - st.flicks[0].c0.1,
                            st.flicks.last!.c1.2 - st.flicks[0].c0.2))
        for l in lines { NSLog("%@", l) }
        if let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let url = dir.appendingPathComponent("panbench.txt")
            let text = lines.joined(separator: "\n") + "\n"
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close() }
            else { try? text.write(to: url, atomically: true, encoding: .utf8) }
        }
        NSLog("[PANBENCH] done")
    }
}
#endif

#if DEBUG
// MARK: - Fix-up F1 — `-TitleSweep`: pan the whole Map in rows at a reading zoom; count blank titles every frame
//
// `-TitleSweep` (after `-TitleSweepDelay` s, default 20): camera scale `-TitleSweepScale` (default: keep the current
// framing), rows a screen apart across the bounding box of every orb, at `-TitleSweepSpeed` screen pt/s (default 2600,
// PanBench's flick speed). Every frame: titles drawn (on screen, LOD fade > 0) with no texture → `blank`.
enum TitleSweep {
    static let on = ProcessInfo.processInfo.arguments.contains("-TitleSweep")
    static var started = false, done = false
    static var path: [CGPoint] = [], seg = 0, segT = 0.0, lastT = 0.0, t0 = 0.0
    static var frames = 0, blankFrames = 0, blankTitles = 0, maxBlank = 0, drawnMax = 0, lastLog = 0.0
    static func arg(_ k: String) -> Double? { Double(UserDefaults.standard.string(forKey: k) ?? "") }
}

extension CorpusPhysicsScene {
    func titleSweepTick(_ t: TimeInterval) {
        guard TitleSweep.on, !TitleSweep.done else { return }
        if !TitleSweep.started {
            if TitleSweep.t0 == 0 { TitleSweep.t0 = CACurrentMediaTime() }
            guard CACurrentMediaTime() - TitleSweep.t0 > (TitleSweep.arg("TitleSweepDelay") ?? 20), !nodeRestingPositions.isEmpty
            else { return }
            if let sc = TitleSweep.arg("TitleSweepScale") { model.camera.scale = CGFloat(sc) }
            let cs = model.camera.scale
            let xs = nodeRestingPositions.all.map(\.x), ys = nodeRestingPositions.all.map(\.y)
            let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
            let rowH = size.height * cs
            var y = maxY, left = true
            var pts: [CGPoint] = []
            while y >= minY - rowH / 2 {
                pts.append(CGPoint(x: left ? minX : maxX, y: y)); pts.append(CGPoint(x: left ? maxX : minX, y: y))
                y -= rowH; left.toggle()
            }
            TitleSweep.path = pts; TitleSweep.seg = 0; TitleSweep.segT = 0; TitleSweep.lastT = t
            model.camera.position = pts[0]
            TitleSweep.started = true
            TitleTiles.shared.resetStats()   // count builds, late tiles and flush times over the sweep only
            wakeMap()
            NSLog("[TITLESWEEP] start scale=%.3f rows=%d box=%.0fx%.0f orbs=%d", cs, pts.count / 2, maxX - minX, maxY - minY, nodeSprites.count)
            return
        }
        let dt = min(t - TitleSweep.lastT, 0.1); TitleSweep.lastT = t
        let speed = (TitleSweep.arg("TitleSweepSpeed") ?? 2600) * Double(model.camera.scale)   // world pt/s
        var remaining = speed * dt
        var pos = model.camera.position
        while remaining > 0, TitleSweep.seg + 1 < TitleSweep.path.count {
            let b = TitleSweep.path[TitleSweep.seg + 1]
            let d = hypot(b.x - pos.x, b.y - pos.y)
            if d <= remaining { pos = b; remaining -= d; TitleSweep.seg += 1 }
            else { pos.x += (b.x - pos.x) / d * remaining; pos.y += (b.y - pos.y) / d * remaining; remaining = 0 }
        }
        model.camera.position = pos
        wakeMap()
        if TitleSweep.seg + 1 >= TitleSweep.path.count {
            TitleSweep.done = true
            NSLog("[TITLESWEEP] done frames=%d blankFrames=%d blankTitles=%d maxBlank=%d maxDrawn=%d",
                  TitleSweep.frames, TitleSweep.blankFrames, TitleSweep.blankTitles, TitleSweep.maxBlank, TitleSweep.drawnMax)
        }
    }

    func titleSweepCheck() {
        guard TitleSweep.on, TitleSweep.started, !TitleSweep.done else { return }
        let cs = max(model.camera.scale, 0.0001), cam = model.camera.position
        var blank = 0, drawn = 0
        for (id, sprite) in nodeSprites {
            guard (nodeTitleLodFade[id] ?? 0) > 0,
                  let title = sprite.children.first(where: { $0.name == "titleLabel" }) else { continue }
            let home = nodeRestingPositions[id] ?? sprite.position
            let r = (nodeOnScreenDiameter[id] ?? 0) / 2
            guard abs(home.x - cam.x) / cs <= size.width / 2 + r, abs(home.y - cam.y) / cs <= size.height / 2 + r else { continue }
            drawn += 1
            if MSDFLabel.isTitleBlank(title) { blank += 1 }
        }
        TitleSweep.frames += 1
        TitleSweep.drawnMax = max(TitleSweep.drawnMax, drawn)
        if blank > 0 { TitleSweep.blankFrames += 1; TitleSweep.blankTitles += blank; TitleSweep.maxBlank = max(TitleSweep.maxBlank, blank) }
        let now = CACurrentMediaTime()
        if now - TitleSweep.lastLog >= 1 {
            TitleSweep.lastLog = now
            NSLog("[TITLESWEEP] frames=%d drawn=%d blankFrames=%d blankTitles=%d", TitleSweep.frames, drawn, TitleSweep.blankFrames, TitleSweep.blankTitles)
        }
    }
}
#endif


#if targetEnvironment(macCatalyst) && (DEBUG || PERFLOG)
/// E fix-up 5 (L2) — `-MacMorphLog`: the orb → card morph frame by frame (wall clock ms, the frame's dt, the progress
/// before this frame's step), from the frame the commit is seen until it settles, so its programmed length and its
/// dropped frames can be told apart. One line per morph.
@MainActor enum MorphLog {
    static let on = ProcessInfo.processInfo.arguments.contains("-MacMorphLog")
    private static var lastTarget: CGFloat = 0
    private static var rows: [String] = []
    private static var last: CFTimeInterval = 0
    static func frame(target: CGFloat, progress: CGFloat) {
        guard on else { return }
        let now = CACurrentMediaTime()
        if target != lastTarget {
            if !rows.isEmpty { flush("cut") }
            lastTarget = target; last = now
            rows = ["start t=\(String(format: "%.0f", Date().timeIntervalSince1970 * 1000)) target=\(Int(target))"]
        }
        guard !rows.isEmpty else { return }
        rows.append(String(format: "%.1f:%.3f", (now - last) * 1000, progress))
        last = now
        if abs(target - progress) < 0.01 { flush("settled") }
    }
    private static func flush(_ why: String) {
        NSLog("[MorphLog] %@ %@ frames=%d", why, rows.joined(separator: " "), rows.count - 1)
        rows.removeAll()
    }
}
#endif

#if targetEnvironment(macCatalyst)
/// E fix-up 5 (L2) — the orb → card morph on the Mac. The iPhone's is a fixed step per frame (0.10 of the way, T's
/// device-final "graceful inflate"): 90 % in 22 frames = 0.37 s at the iPhone's 60 fps, and slower still whenever a
/// frame is late. The Mac proposal runs on the wall clock (a dropped frame doesn't stretch it) and shorter, as Mac
/// motion usually is: 90 % in 0.22 s. T judges the feel (TASTE): until he rules, Release keeps the iPhone timing and a
/// DEBUG build shows the proposal, with Settings › Developer › "Mac card morph" (or `-mac.cardMorph.timing iphone|mac`) to
/// compare the two.
enum MacCardMorph {
    static let key = "mac.cardMorph.timing"
    /// Time constant of the proposal (s): 1 − e^(−dt/τ) of the way per frame; 90 % at τ·ln 10 ≈ 0.22 s.
    static let tau: Double = 0.095
    /// E fix-up 6 (M7): the Mac timing is the Mac's default; the iPhone timing is a switch (`MacFeelSwitches`).
    static var usesMacTiming: Bool {
        #if DEBUG || DEVSWITCHES
        return (UserDefaults.standard.string(forKey: key) ?? "mac") == "mac"
        #else
        return true
        #endif
    }
    /// This frame's step, or nil for the iPhone's per-frame 0.10.
    static func step(dt: Double) -> CGFloat? {
        usesMacTiming ? CGFloat(1 - exp(-dt / tau)) : nil
    }
}
#endif

/// 2d · 1.0 — the clock the Map's maths reads where it used to read the wall clock (the Mac card morph, the newcomer
/// halo's birth, the graze haptic's throttle): `CACurrentMediaTime()`, or — DEBUG only, while the proof harness owns
/// the scene's clock — the harness's synthetic frame time. Release: exactly `CACurrentMediaTime()`.
@inline(__always) func mapClockNow() -> CFTimeInterval {
    #if DEBUG
    if MapProofClock.owns { return MapProofClock.t }
    #endif
    return CACurrentMediaTime()
}

#if DEBUG
// MARK: - 2d stage 0 / 1.0 — the proof harness's hooks (DEBUG only — Release-inert; MapProofHarness.swift drives them)

/// The proof harness's clock. While `owns`, the SKView's own ticks do nothing in `update` / `didFinishUpdate`; the
/// harness steps the scene itself on a fixed timestep (`proofStep`) through an SKRenderer, which runs SpriteKit's whole
/// frame — `update`, the SKActions, physics, `didFinishUpdate` — at the synthetic time, so two runs see the same frames,
/// actions included (2d · 1.0). `mapClockNow()` returns `t` meanwhile.
enum MapProofClock {
    static var owns = false
    static var stepping = false
    /// The harness's own pointer hover (real pointer events stay ignored while it owns the clock).
    static var hoverDriven = false
    static var t: TimeInterval = 0
    /// Steps the scene's frame (`SKRenderer.update(atTime:)`).
    static var stepper: SKRenderer?
    /// `didFinishUpdate` calls during harness steps (whether the renderer ran it, or the harness must).
    static var finishes = 0
    static var updates = 0
    /// Steps the renderer refused (a synthetic time at or before its last frame): must stay 0.
    static var refused = 0
    /// `-MapProofDirectStep`: step as stage 0 did (`update` + `didFinishUpdate` called directly: no SKActions, no
    /// physics pass). The control for 1.0: the SpriteKit frame (renderer) writes the orbs' places back through their
    /// static physics bodies in Float (≤ 0.0007 pt), which the stage-0 golden never saw.
    static let directStep = ProcessInfo.processInfo.arguments.contains("-MapProofDirectStep")
    /// Haptics fired since the harness last collected them: (kind, orb id, intensity).
    static var events: [(kind: String, id: String, value: CGFloat)] = []
    static func note(_ kind: String, _ id: String, _ value: CGFloat) { if owns { events.append((kind, id, value)) } }
}

extension CorpusPhysicsScene {
    /// Take the clock: pause the view, reset every piece of transient state that carries history from the wall-clock
    /// frames before (the push-apart's eased sprite places, the label fades, coast, queued input, hover, the Glass tilt
    /// smoothing, the passes' still-camera skips, the graze haptic's last orb and time, the card morph's last step),
    /// and start the synthetic clock at a fixed offset from the shader clock's origin (so `u_time` = 100 + k·dt).
    func proofBegin() {
        MapProofClock.owns = false
        pointerHover(at: nil)   // before taking the clock: a pointer over the window is ignored from here on
        MapProofClock.owns = true
        view?.isPaused = true
        isPaused = false
        coastVelocity = .zero
        pendingCamera = PendingCamera()
        springDueAfterPending = false
        heldInputs = []
        for (id, sp) in nodeSprites { if let h = nodeRestingPositions[id] { sp.position = h } }
        regionLabelDeclutterAlpha.removeAll()
        regionLabelPlacedLastFrame.removeAll()
        smoothedGlassTilt = .zero
        lastRampCameraScale = -1; lastRampCameraPos = CGPoint(x: -1e9, y: -1e9); lastOrbScaleCount = -1
        lastBandCameraScale = -1; lastBandCameraPos = CGPoint(x: -1e9, y: -1e9)
        fieldBuiltOnce = false
        orbsMovedLastFrame = false; animatingThisFrame = false
        annulusNearestID = nil; lastAnnulusHapticTime = 0   // 1.0 — the graze haptic's history
        titleWantLastT = 0                                   // 1.0 — the title look-ahead's last frame time
        #if targetEnvironment(macCatalyst)
        cardLastStepTime = 0                                 // 1.0 — the Mac card morph's last step (wall clock before)
        #endif
        MapProofClock.events = []
        // A fresh stepper: an SKRenderer ignores `update(atTime:)` at or before its last frame's time, and every
        // framing restarts the synthetic clock at the same t.
        MapProofClock.stepper = nil
        MapProofClock.t = shaderStartTime + 100
        lastUpdateTime = MapProofClock.t
        // A newcomer halo fades on the frame clock (age = frame time − its birth): give every halo the same age, 60 s,
        // at the start of each framing.
        for (_, sp) in nodeSprites where sp.userData?["haloCreatedAt"] != nil { sp.userData?["haloCreatedAt"] = MapProofClock.t - 60 }
        frameDT = 1.0 / 120.0
    }
    /// Give the clock back to the SKView.
    func proofEnd() {
        MapProofClock.owns = false
        MapProofClock.stepping = false
        lastUpdateTime = 0
        wakeFromRest("proof")
        view?.isPaused = false
    }
    private func stepperUpdate(_ t: TimeInterval) {
        if MapProofClock.directStep {   // `-MapProofDirectStep`: stage 0's stepping (update + didFinishUpdate, no actions)
            MapProofClock.stepping = true; isPaused = false
            update(t); didFinishUpdate()
            MapProofClock.stepping = false
            return
        }
        if MapProofClock.stepper == nil, let device = MTLCreateSystemDefaultDevice() { MapProofClock.stepper = SKRenderer(device: device) }
        guard let r = MapProofClock.stepper else { update(t); didFinishUpdate(); return }
        if r.scene !== self { r.scene = self }
        MapProofClock.stepping = true
        isPaused = false
        let before = MapProofClock.finishes, updatesBefore = MapProofClock.updates
        // The scene is `.resizeFill`: under an SKRenderer that has never drawn, `update(atTime:)` resizes it to the
        // renderer's (empty) viewport. `.fill` keeps its size (= the SKView's) for the step; restored right after.
        let mode = scaleMode
        scaleMode = .fill
        r.update(atTime: t)
        scaleMode = mode
        if MapProofClock.updates == updatesBefore {
            // The renderer ran no frame (it refuses a time at or before its last one): step the scene directly, without
            // actions, and count it — a valid run has none (`proofFrame` / the harness log report `refused`).
            MapProofClock.refused += 1
            update(t)
        }
        if MapProofClock.finishes == before { didFinishUpdate() }   // the renderer's frame did not reach it: as the view does
        MapProofClock.stepping = false
    }
    /// One frame on the synthetic clock, as the SKView runs it: `update`, the SKActions, physics, `didFinishUpdate`.
    func proofStep(dt: TimeInterval) {
        MapProofClock.t += dt
        stepperUpdate(MapProofClock.t)
    }
    /// Put the camera somewhere directly (no glide), stopping any coast or camera glide.
    func proofSetCamera(_ position: CGPoint, scale: CGFloat) {
        coastVelocity = .zero
        pendingCamera = PendingCamera()
        model.camera.removeAllTweens()
        model.camera.scale = scale
        model.camera.position = position
    }
    /// The scene's own input paths: a scroll / drag pan (view pt), a zoom around a view point (factor > 1 zooms out),
    /// and a coast launched at `v` (view pt per 60 Hz frame, as a touch / trackpad lift seeds it).
    func proofPan(by t: CGPoint) { pointerPan(by: t) }
    func proofZoom(by f: CGFloat, at p: CGPoint) { pointerZoom(by: f, at: p) }
    func proofCoast(_ v: CGPoint) { coastVelocity = v }
    /// 1.0 — a scroll gesture's start and end (the end springs the camera back inside the pan bounds; Mac: on the next
    /// frame, after its queued movement; and seeds the coast from `velocity`, pt/s).
    func proofGestureBegan() { pointerGestureBegan(.scroll) }
    func proofGestureEnded(velocity: CGPoint? = nil) { pointerGestureEnded(.scroll, velocity: velocity) }
    /// 1.0 — View › Zoom In / Zoom Out / Zoom to Fit (⌘+ / ⌘− / ⌘0).
    func proofKeyboard(_ c: AppCommand) { keyboardZoom(c) }
    /// 1.0 — the pointer over the Map at a view point (nil = it left): today's hover path.
    func proofHover(at p: CGPoint?) {
        MapProofClock.hoverDriven = true
        pointerHover(at: p)
        MapProofClock.hoverDriven = false
    }
    /// 1.0 — open a card on an orb, hop to another, close it (nil): what a committing tap / Esc writes.
    func proofCard(_ id: String?) { canvasState?.cardedNodeID = id }
    /// 1.0 — re-sync the Map with a changed library (an entry added: `newNodeID`; an Analyze relayout: new positions /
    /// radii) through today's `syncNodes`, with the colours and the rest of the last sync.
    var proofLibrary: (nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat]) {
        (currentNodes, positionMap, nodeRadii.dictionary)
    }
    var proofHasUberNodes: Bool { !uberNodeSprites.isEmpty }
    /// The stepper's bookkeeping: frames the renderer ran (`update` / `didFinishUpdate`) and refused (must be 0).
    var proofClockLine: String {
        "updates=\(MapProofClock.updates) finishes=\(MapProofClock.finishes) refused=\(MapProofClock.refused) size=\(size)"
    }
    func proofSync(nodes: [Node], positions: [String: CanvasPosition], radii: [String: CGFloat], newNodeID: String?) {
        syncNodes(nodes, layoutPositions: positions, tagColors: tagColors, newNodeID: newNodeID, uberNodeClusters: [],
                  neighborhoodCache: neighborhoodCache, nodeRadii: radii, territoryColors: territoryColors,
                  territorySlots: territorySlots)
    }
    var proofPanBounds: (centre: CGPoint, limit: CGFloat) { (panBoundsCentre, panBoundsLimit) }
    var proofCoasting: Bool { coastVelocity != .zero }
    /// Any SKAction still running (the camera's glides, the orbs' tweens, a ripple).
    var proofActionsRunning: Bool {
        model.camera.isTweening || nodeSprites.values.contains { $0.hasActions() }
            || children.contains { $0 !== cameraNode && $0.hasActions() }
    }
    /// Nothing left that the next frames would still change: titles built, no fade, ease or action running, no queued ink.
    var proofSettled: Bool {
        !TitleTiles.shared.pending && !TitleTiles.shared.needsPass && !regionLabelsFading && groundInkQueue.isEmpty
            && !orbsMovedLastFrame && coastVelocity == .zero && !proofActionsRunning
    }
    /// What the frame drew: the camera, every orb (id, place in scene coords, drawn scale, on-screen diameter pt, title
    /// fade, alpha), the region pills as published, how many nodes carry actions / halos, and (1.0) the frame's other
    /// outputs as a JSON fragment: the card's 8 published values, the hover ring + tag, the haptic nearest, the rest
    /// machinery's busy reason, the newcomer halos' alpha.
    struct ProofFrame {
        var camera: (x: CGFloat, y: CGFloat, scale: CGFloat)
        var orbs: [(id: String, x: CGFloat, y: CGFloat, scale: CGFloat, diameter: CGFloat, title: CGFloat, alpha: CGFloat)]
        var pills: [(key: String, x: CGFloat, y: CGFloat, alpha: CGFloat)]
        var actions: Int
        var halos: Int
        var extras: String
    }
    func proofFrame() -> ProofFrame {
        var orbs: [(id: String, x: CGFloat, y: CGFloat, scale: CGFloat, diameter: CGFloat, title: CGFloat, alpha: CGFloat)] = []
        orbs.reserveCapacity(nodeSprites.count)
        var actions = model.camera.isTweening ? 1 : 0, halos = 0
        var haloAlphas: [String] = []
        for id in nodeSprites.keys.sorted() {
            guard let sp = nodeSprites[id] else { continue }
            let p = sp.parent === self || sp.parent == nil ? sp.position : convert(sp.position, from: sp.parent!)
            orbs.append((id, p.x, p.y, sp.xScale, nodeOnScreenDiameter[id] ?? -1, nodeTitleLodFade[id] ?? -1, sp.alpha))
            if sp.hasActions() { actions += 1 }
            if sp.userData?["haloCreatedAt"] != nil {
                halos += 1
                if let h = sp.children.first(where: { $0.name == "newcomerHalo" }) as? SKShapeNode {
                    var a: CGFloat = 0; h.strokeColor.getWhite(nil, alpha: &a)
                    haloAlphas.append("[\(Self.proofJS(id)),\(Self.proofF(a))]")
                }
            }
        }
        for n in children where n !== cameraNode && n.hasActions() { actions += 1 }
        let pills = (canvasState?.territoryLabels ?? []).map {
            ($0.key, $0.screenPosition.x, $0.screenPosition.y, $0.lodAlpha * $0.declutterAlpha)
        }.sorted { $0.0 < $1.0 }
        // The card's 8 values as published (P14), plus the carded id.
        var card = "[]"
        if let s = canvasState {
            card = "[\(Self.proofJS(s.currentFocalNodeID)),\(Self.proofJS(s.disengagingFocalNodeID)),"
                + "\(Self.proofF(s.focalNodeScreenPosition.x)),\(Self.proofF(s.focalNodeScreenPosition.y)),"
                + "\(Self.proofF(s.focalNodeDiameter)),\(Self.proofF(s.focalNodeFinalDiameter)),"
                + "\(Self.proofF(s.focalScaleProgress)),\(Self.proofF(s.focalMorph)),\(Self.proofJS(s.focalNodeShadeHex)),"
                + "\(Self.proofJS(s.cardedNodeID))]"
        }
        // The hover ring (view pt: centre, radius) and the hover tag (id, centre view pt).
        var hover = "[]"
        if let ring = hoverRing, let id = hoveredOrbID {
            let c = model.camera.cameraToView(ring.position)   // 2d · 1.3
            let t = canvasState?.hoverTag
            hover = "[\(Self.proofJS(id)),\(Self.proofF(c.x)),\(Self.proofF(c.y)),\(Self.proofF(hoverRingRadius)),"
                + "\(Self.proofJS(t?.id)),\(Self.proofF(t?.centre.x ?? 0)),\(Self.proofF(t?.centre.y ?? 0))]"
        }
        let busy = restBusyReason ?? ""
        let extras = "\"k\":\(card),\"hv\":\(hover),\"hn\":\(Self.proofJS(annulusNearestID)),"
            + "\"b\":\(Self.proofJS(busy)),\"ha\":[\(haloAlphas.joined(separator: ","))]"
        return ProofFrame(camera: (model.camera.position.x, model.camera.position.y, model.camera.scale), orbs: orbs,
                          pills: pills, actions: actions, halos: halos, extras: extras)
    }
    static func proofF(_ v: CGFloat) -> String { String(format: "%.4f", Double(v)) }
    static func proofJS(_ s: String?) -> String {
        guard let s else { return "null" }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    /// The orbs wearing a newcomer halo (the Sample seed's reactive sync admits one).
    var proofHaloIDs: [String] { nodeSprites.filter { $0.value.userData?["haloCreatedAt"] != nil }.map(\.key).sorted() }
    /// The resting (home) places of every orb, for framing.
    var proofHomes: [String: CGPoint] { nodeRestingPositions.dictionary }
    var proofTitledIDs: Set<String> { Set(model.library.ids.indices.filter { !model.library.title[$0].isEmpty }.map { model.library.ids[$0] }) }
    /// The scene through its camera, rendered OFFSCREEN with an SKRenderer at `scale` px per pt over `clear` — what the
    /// SKView would draw now, even with the display asleep / the screen locked. Sibling order as the view draws it.
    func proofRender(scale: CGFloat, clear: (Double, Double, Double), renderer: SKRenderer, device: MTLDevice,
                     queue: MTLCommandQueue) -> CGImage? {
        drawCamera()   // 2d · 1.3 — the camera as the model has it now
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc), let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: clear.0, green: clear.1, blue: clear.2, alpha: 1)
        renderer.scene = self
        renderer.ignoresSiblingOrder = view?.ignoresSiblingOrder ?? true
        renderer.render(withViewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, renderPassDescriptor: pass)
        cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            return ctx.makeImage()
        }
    }
}
#endif
