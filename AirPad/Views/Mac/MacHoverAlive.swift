import SwiftUI
import UIKit

// Sweep 2c · 1.5 — the hovered card comes alive (ruling 2; Ops meta/relay/directive-queued-sweep-2c-rebuilds.md step 1.5,
// amend b: the Good Flow spike's route, amend c §2: Good Flow 1's live surface when that look is chosen, amend e).
//
// The route (spike page §5 ruling 3): a card-sized live layer over the card's still, in the card's background slot, so
// the scrim, the text, the sheen and the rim stay over it. ONE card at a time: the collection view's coordinator picks
// it (`aliveID`: the hovered card, Cards only, a card without a photo, the place showing, this switch on, nothing
// blocking) and tells that cell; the cell's play state hands it to the card's picture (`\.macCardAlive`).
//
//   · Good Flow look: Good Flow 1's own live surface (`GoodFlowSurfaceView`, 30 a second) with the card's uniforms. Its
//     clock starts at the still's time, so the first live frame IS the still (same uniforms, same draw).
//   · Today's look: today's tile field (`NodeGradientLayer`, the same view the still is drawn from) driven frame by frame
//     at 30 a second through `blobFieldStillTime`, starting at the still's time (0).
//   · Leaving: the field stops on the frame it is showing (0 frames from then on), a still of THAT frame is drawn once
//     (the same draw as the cache's), and when it lands it replaces the live layer: no jump back. Hovering the same card
//     again continues from that frame.
//   · Never live: Reduce Motion (also Low Power Mode and a serious thermal state, the Good Flow live rule), the switch
//     off, a scroll (the hover clears), an entry open over Cards or the app inactive (the place isn't showing).
//
// The switch: `macFeelHoverAlive`, off by default, Settings › About › Version ×5 › Mac feel (testing). Applies at once.
// An App Store build has no switch and reads none: never live.

#if targetEnvironment(macCatalyst)

@MainActor
enum MacHoverAlive {
    static let key = "macFeelHoverAlive"
    /// The live field's rate, both looks (the spike's 30 a second; Good Flow's `liveRate`).
    static let rate = 30

    /// T's switch (testing builds only; App Store: off, not read).
    static var switchOn: Bool {
        #if DEBUG || DEVSWITCHES
        return UserDefaults.standard.bool(forKey: key)
        #else
        return false
        #endif
    }

    #if DEBUG || PERFLOG
    /// The self-test's Reduce Motion (the real setting can't be flipped from inside the app).
    static var simulateReduceMotion = false
    /// The self-test's on-screen jump check: the live clock holds at its first frame (Good Flow: the surface shows its
    /// first frame and does not tick), so a capture of the screen IS the first live frame.
    static var holdClock = false
    #endif
    static var reduceMotion: Bool {
        #if DEBUG || PERFLOG
        if simulateReduceMotion { return true }
        #endif
        return UIAccessibility.isReduceMotionEnabled
    }

    /// Why no card may come alive now (nil = one may).
    static var blockedBy: String? {
        if !switchOn { return "switch off" }
        if reduceMotion { return "Reduce Motion" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return "thermal" }
        return nil
    }

    /// The switch moved (the panel): the collection view on screen re-decides at once.
    static func switchChanged() { MacEntryCollectionView.Coordinator.current?.refreshAlive() }

    // MARK: counters (the bench and the self-test; ids and counts only)

    /// Card pictures whose field is running now (node ids).
    private(set) static var running: Set<String> = []
    static func note(_ id: String, running on: Bool) {
        if on { running.insert(id) } else { running.remove(id) }
    }
    /// Frames today's live field has been asked to draw.
    static var todayFrames = 0
    /// Every live-field frame drawn, both looks (Good Flow: every surface frame, the entry view's too: a strict count).
    static var frames: Int { todayFrames + GoodFlowSurfaceView.framesDrawnAll }
    /// Hand-back stills drawn / landed.
    static var handBacks = 0
}

private struct MacCardAliveKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Sweep 2c · 1.5 — this card is the hovered one that comes alive (set by the cell's play gate; false everywhere else).
    var macCardAlive: Bool {
        get { self[MacCardAliveKey.self] }
        set { self[MacCardAliveKey.self] = newValue }
    }
}

/// A card picture's live state.
enum MacCardLiveMode: Equatable {
    case off
    /// The field runs.
    case live
    /// The pointer left: the field holds its last frame while a still of that frame is drawn.
    case handingBack
}

// MARK: - the two live fields

/// Good Flow's live surface for one card: the card's uniforms, starting at `startTime` (the time of the still under it).
struct MacCardGoodFlowLive: UIViewRepresentable {
    let look: MacCardPictureGoodFlow
    let startTime: Double
    let isLive: Bool
    let held: MacCardPictureHeld

    func makeUIView(context: Context) -> GoodFlowSurfaceView {
        let v = GoodFlowSurfaceView(frame: .zero)
        v.setStillTime(startTime)                     // before the first draw: the first frame is the still under it
        v.liveRate = MacHoverAlive.rate
        held.surface = v
        #if DEBUG || PERFLOG
        let h = held
        v.onFirstLiveFrame = { u in h.firstLiveUniforms = u }
        #endif
        configure(v)
        return v
    }
    func updateUIView(_ v: GoodFlowSurfaceView, context: Context) { configure(v) }
    static func dismantleUIView(_ v: GoodFlowSurfaceView, coordinator: ()) { v.isLive = false }

    private func configure(_ v: GoodFlowSurfaceView) {
        let look = self.look
        v.makeUniforms = { w, h, s in look.uniforms(wPx: w, hPx: h, scale: s) }
        v.revision = look.hashValue
        v.variant = look.variant
        var live = isLive
        #if DEBUG || PERFLOG
        if MacHoverAlive.holdClock { live = false }
        #endif
        v.isLive = live
    }
}

/// Today's tile field for one card, live: the still's own view, its field driven by the card's clock (30 a second while
/// `running`, else held at the last frame's time). The clock lives in the field (`blobFieldLiveClock`), so a frame
/// re-evaluates the shader's canvas only, as today's animated cards do, not the whole tile gradient.
///
/// It is hosted in a view of its own (`MacCardIsolatedField`): inside the card's SwiftUI the field shares the card's one
/// drawn layer, so every frame redrew the text, rim and sheen with it (bench: +15 points of a core, then +8.6 with the
/// clock in the field). On its own layer a frame redraws the field only.
struct MacCardTodayLive<Today: View>: View {
    let held: MacCardPictureHeld
    let running: Bool
    @ViewBuilder let draw: () -> Today
    @Environment(\.blobFieldPaused) private var paused
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MacCardIsolatedField(content: AnyView(
            draw()
                .environment(\.colorScheme, scheme)
                .environment(\.blobFieldPaused, paused)
                .environment(\.blobFieldLiveClock, BlobFieldLiveClock(source: held, running: running))
        ))
    }
}

/// SwiftUI content in a hosting view of its own (its own drawn layer), not hit-tested.
struct MacCardIsolatedField: UIViewRepresentable {
    let content: AnyView
    private var config: UIHostingConfiguration<AnyView, EmptyView> { UIHostingConfiguration { content }.margins(.all, 0) }
    func makeUIView(context: Context) -> UIView {
        let v = config.makeContentView()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { (v as? UIContentView)?.configuration = config }
}

extension MacCardPictureHeld: BlobFieldClockSource {
    func time(at date: Date, running: Bool) -> Double { running ? tick(date) : liveT }
}

// MARK: - the hand-back still

extension MacCardPictures {
    /// One still of a live field's last frame (not cached: it belongs to the card view that asked). Today's look: its
    /// view drawn by `ImageRenderer` as the cache draws it; Good Flow: the shared draw off the main thread.
    func handBack(_ drawer: Drawer, size: CGSize, scale: CGFloat) async -> UIImage? {
        MacHoverAlive.handBacks += 1
        switch drawer {
        case .view(let content):
            let t0 = CACurrentMediaTime()
            let r = ImageRenderer(content: content.environment(\.blobLookSync, true).environment(\.displayScale, scale).frame(width: size.width, height: size.height))   // blob pilot
            r.scale = scale
            r.isOpaque = true
            let img = r.uiImage
            Perf.mark(String(format: "cardpic handback today %.1fms", (CACurrentMediaTime() - t0) * 1000))
            return img
        case let .goodFlow(u, variant):
            return await withCheckedContinuation { c in
                renderFlowOnce(u, variant: variant, scale: scale) { c.resume(returning: $0) }
            }
        }
    }
}

#endif
