import SwiftUI
import SpriteKit
import UIKit

/// SwiftUI wrapper that hosts the same procedural grid shader used in
/// CorpusPhysicsScene, for screens without a camera (NodeListView, CoverFlowView,
/// VerticalScrollView, NodeGridView). Static uniforms (cameraPosition=(0,0),
/// cameraScale=1.0) so the grid sits fixed in screen space. The dot field is
/// STATIC — the translating value-noise (and its u_time dependence) was removed
/// in c17484a.
///
/// Matches the Map's tuned dot appearance: 0.5px dots on an 83pt period. Those
/// are the Map's baked literals verbatim, not a coincidence — both surfaces run
/// the shader at cameraScale 1.0 (the Map rests at xScale 1.0; it only leaves 1.0
/// via user pinch), and the shader makes screen dot-size scale-invariant and
/// screen-period = period/scale, so the same literals read the same here.
///
/// Dot color + opacity are per-mode (AppearancePalette), pushed from the SwiftUI
/// `colorScheme` through updateUIView — an SKView never receives SwiftUI's
/// environment, so the trait is read up here and pushed down. This fixes the
/// white-only dots (they were the makeShape default, unreadable on light ground).
struct BackgroundGridSKView: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    /// 1.1-C fix-up (2) — the appearance's custom background (`MapGround.override`), read by the caller's body so an edit
    /// re-runs updateUIView: its Dots (colour + opacity) draw here as on the Map. nil = today's library dots.
    var ground: MapGroundSide? = nil

    func makeUIView(context: Context) -> SKView {
        let view = SKView()
        view.backgroundColor = .clear
        view.allowsTransparency = true
        view.isOpaque = false
        // Static grid (noise stripped in c17484a — no per-frame content), so it
        // does not need 120fps. 10fps repaints resize + trait flip within ~100ms
        // (imperceptible, and inside the ~0.35s system appearance cross-fade)
        // while cutting idle GPU ~12×. Not paused: a permanently paused SKView
        // wouldn't render the resize/flip uniform pushes at all — the repaint on
        // those two events is exactly what must survive.
        view.preferredFramesPerSecond = 10

        let initialSize = CGSize(width: max(1, view.bounds.width),
                                 height: max(1, view.bounds.height))
        let scene = BackgroundGridScene(size: initialSize)
        scene.backgroundColor = .clear
        scene.scaleMode = .resizeFill
        scene.anchorPoint = CGPoint(x: 0.5, y: 0.5)

        // Map's tuned dot geometry (0.5 / 83 — see the type doc for why the
        // literals transfer). dotOpacity here is only the makeShape seed;
        // pushAppearance immediately overrides it with the per-mode value.
        let grid = BackgroundGridNode.makeShape(
            viewportSize: initialSize,
            fillTexture: Self.whiteUVTexture,
            dotSizePx: 0.5, period: 83
        )
        scene.addChild(grid)
        scene.grid = grid
        pushAppearance(to: grid)   // initial push, so frame 1 isn't the white default

        view.presentScene(scene)
        #if DEBUG
        GridPauseCheck.views.add(view)
        #endif
        #if targetEnvironment(macCatalyst)
        // Sweep 2b · 2.1 — paused whenever it is not in a window: kept alive off-window after a switch to the Map, its
        // 10 fps held the on-screen Map's scene updates to 10 Hz (map-trackpad-cause.md §8).
        SKViewWindowWatcher.install(in: view, name: "grid") { $0.isPaused = false }
        #endif
        return view
    }

    func updateUIView(_ uiView: SKView, context: Context) {
        // Re-push per-mode appearance on trait flip. BackgroundGridView reads
        // @Environment(\.colorScheme), so SwiftUI re-invokes updateUIView when
        // dark/light flips; the SKView itself never sees that environment. (Grid
        // resize stays automatic: .resizeFill -> didChangeSize -> resize.)
        if let grid = (uiView.scene as? BackgroundGridScene)?.grid {
            pushAppearance(to: grid)
        }
    }

    /// Push per-mode dot color + opacity via the SAME AppearancePalette tokens
    /// the Map uses (`mapGridDotRGB` + `mapGridDotOpacity`), so list/grid dots
    /// track the theme instead of the white-only makeShape default: dark = white
    /// @0.18, light = graphite #2E3A40 @0.47.
    private func pushAppearance(to grid: SKShapeNode) {
        let d = Self.dots(dark: colorScheme == .dark, ground: ground)
        BackgroundGridNode.setDotAppearance(grid, r: d.rgb.x, g: d.rgb.y, b: d.rgb.z, opacity: d.opacity)
    }

    /// The library views' dots. 1.1-C fix-up (2): on a custom background, its Dots (colour + opacity), as on the Map.
    /// Otherwise today's: §4 — LIBRARY views use the QUIETER library dot opacity; the Map keeps `mapGridDotOpacity`
    /// (byte-for-byte), so this can't touch the Map. Hue (`mapGridDotRGB`) stays shared.
    static func dots(dark: Bool, ground: MapGroundSide?) -> (rgb: SIMD3<Float>, opacity: Float) {
        if let g = ground { return (g.dotShownRGB, Float(g.dotOpacity)) }
        let dot = AppearancePalette.mapGridDotRGB(dark: dark)
        return (SIMD3(dot.r, dot.g, dot.b), AppearancePalette.libraryGridDotOpacity(dark: dark))
    }

    /// Shared 128x128 white texture for SKShapeNode.fillShader UV validity.
    private static let whiteUVTexture: SKTexture = {
        let size = CGSize(width: 128, height: 128)
        UIGraphicsBeginImageContext(size)
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let img = UIGraphicsGetImageFromCurrentImageContext()!
        UIGraphicsEndImageContext()
        return SKTexture(image: img)
    }()
}

private final class BackgroundGridScene: SKScene {
    weak var grid: SKShapeNode?

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        guard let grid = grid else { return }
        BackgroundGridNode.resize(grid, to: size)
    }
}

/// §4 background pass wrapper. The dots render in `BackgroundGridSKView`; this adds the optional dim-2
/// dark VERTICAL GRADIENT (current charcoal `#161616` at top → near-black `#0A0A0C` at bottom) BEHIND the
/// dots, replacing the flat dark ground. Light mode and the flat-dark case are byte-identical to before
/// (just the SK dots). Every corpus view already mounts `BackgroundGridView`, so this one seam covers
/// List / Grid / Vertical / Carousel at once.
struct BackgroundGridView: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        ZStack {
            // §4 background-pass bake (T 2026-10-02): the dark ground is a VERTICAL GRADIENT
            // (#161616 top → #0A0A0C bottom), replacing the flat #161616; light stays flat.
            // 1.1-B: not over a Pro custom background (the container draws that). 1.1-C fix-up (2): with one, the dots
            // are its Dots, as on the Map.
            let ground = MapGround.override(light: colorScheme == .light)
            if colorScheme == .dark, ground == nil {
                LinearGradient(colors: [Color(hexString: "161616"), Color(hexString: "0A0A0C")],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            BackgroundGridSKView(ground: ground)
        }
    }
}

#if DEBUG
/// Sweep 2c · 2.10 — `-GridPauseCheck -MapAutoPan` (iPhone Simulator; also runs on the Mac): does the List's dots SKView
/// (`BackgroundGridSKView`, 10 fps) stay alive and running OFF-window after a switch to the Map, and does it hold the
/// Map's `update` to 10 Hz as it did on the Mac in 2b (map-trackpad-cause.md §8)? List → Map, then the Map's updates per
/// second with the off-window dots views as they are, then with them paused by hand (the control: what the fix gives).
@MainActor
enum GridPauseCheck {
    static let views = NSHashTable<SKView>.weakObjects()
    static func run(store: CorpusStore, router: AppRouter) async -> String {
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func rate(_ seconds: Double) async -> Double {
            let a = Perf.debugMapFrames; await settle(seconds); return Double(Perf.debugMapFrames &- a) / seconds
        }
        func census() -> (alive: Int, inWindow: Int, offRunning: Int) {
            let all = views.allObjects
            return (all.count, all.filter { $0.window != nil }.count, all.filter { $0.window == nil && !$0.isPaused }.count)
        }
        router.entryMode = .sampleCanvas; await settle(1.5)
        let scope = CanvasScope.nodeIDs(store.sampleNodeIDs)
        var fs = store.filterState(for: scope); fs.viewMode = .list; store.setFilterState(fs, for: scope); await settle(3)
        let onList = census()
        fs.viewMode = .systemGraph; store.setFilterState(fs, for: scope); await settle(4)
        let onMap = census()
        let withDots = await rate(5)
        let offWindow = views.allObjects.filter { $0.window == nil && !$0.isPaused }
        offWindow.forEach { $0.isPaused = true }
        await settle(1)
        let paused = await rate(5)
        offWindow.forEach { $0.isPaused = false }
        let fps = UIScreen.main.maximumFramesPerSecond
        let holds = onMap.offRunning > 0 && withDots < 0.5 * paused
        return "[GridPauseCheck] \(holds ? "HOLDS" : "DOES NOT HOLD") — on the List: dots views \(onList.alive) (in a window \(onList.inWindow)); "
            + "on the Map: dots views alive \(onMap.alive), in a window \(onMap.inWindow), off-window and running \(onMap.offRunning); "
            + "the Map's updates/s with them running \(String(format: "%.1f", withDots)), with them paused \(String(format: "%.1f", paused)) (display \(fps) Hz)"
    }
}
#endif
