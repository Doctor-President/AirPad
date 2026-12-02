import SwiftUI
import UIKit

/// GPU-computed animated blob field — the one primitive behind the lava lamp
/// (Stage 1) and the static card gradient (Stage 2). Backed by
/// `BlobField.metal`, driven as a SwiftUI `.colorEffect`: N blobs are computed
/// analytically in the fragment shader, so there is no CPU `Canvas`
/// rasterization and no Core Animation `.blur()` pass. The shader's falloff
/// ramp replaces `.blur(radius:)`.
///
/// Two typed entry points feed one shader:
/// - `init(parameters:)` — the LAVA style: wide ambient blobs, additive, in
///   normalized (fraction-of-view) space. Used by `DashboardLavaLamp`.
/// - `init(cardBlobs:animated:)` — the CARD style: opaque discs with a blurred
///   rim, composited source-over in absolute points. Used by the static
///   `NodeGradientLayer` path.
struct BlobFieldView: View {
    /// Sweep 1 · 1.5 (sheet E) — the drift holds still (the frame it was on) while its card isn't on screen.
    @Environment(\.blobFieldPaused) private var paused
    #if targetEnvironment(macCatalyst)
    /// Sweep 2c · 1.5 — the time a STILL frame is drawn at (default 0, as before): the Mac's hovered card drives its
    /// field frame by frame through this, and its hand-back still is drawn at the last frame's time. Mac only.
    @Environment(\.blobFieldStillTime) private var stillTime
    /// Sweep 2c · 1.5 — a still field driven by its owner's clock (the Mac's hovered card): only this view's canvas
    /// re-evaluates per frame, as an animated field's does.
    @Environment(\.blobFieldLiveClock) private var liveClock
    #else
    private var stillTime: Float { 0 }
    #endif

    /// Drives the per-appearance blob COMPOSITING mode (below). The blob surfaces are SwiftUI, so
    /// the scheme comes from the environment rather than the scene's pushed appearance flag.
    @Environment(\.colorScheme) private var blobColorScheme

    private enum Style {
        case lava, card, hero
        /// Uniform value passed to the shader's `style` argument.
        var shaderValue: Float {
            switch self {
            case .lava: return 0
            case .card: return 1
            case .hero: return 2
            }
        }
    }

    // MARK: Lava style (Stage 1)

    /// One lava blob. `origin`/`radius` are fractions of the view size so the
    /// field scales with whatever surface hosts it.
    struct Blob {
        /// Rest position as a fraction of view size (0...1). The blob drifts
        /// ±0.28 around this via sin/cos.
        var origin: CGPoint
        /// Radius as a fraction of `min(width, height)`.
        var radius: CGFloat
        /// Drift speed on each axis (x uses sin, y uses cos).
        var speed: CGSize
        /// Phase offset so blobs don't move in lockstep.
        var phase: CGFloat
        var color: Color
        /// Peak opacity at the blob center.
        var peak: CGFloat
    }

    struct Parameters {
        var blobs: [Blob]
        /// false → field sampled in the view's own local space (safe default,
        /// matches today's look). true → sampled in global/world space so
        /// sibling surfaces read different slices of one continuous field.
        var sharedField: Bool = false
        /// Animation cadence. 30fps matches the original lava lamp.
        var frameInterval: Double = 1.0 / 30.0
    }

    // MARK: Card style (Stage 2)

    /// One card blob — an opaque disc with a blurred rim, positioned in
    /// absolute points relative to the view center. Reproduces a
    /// `Circle().fill().blur()` from the static `NodeGradientLayer` path.
    struct CardBlob {
        /// Rest offset from the view center, in points. `y` folds in the
        /// consumer's `centerYOffset`.
        var baseOffset: CGPoint
        /// Disc radius in points (half the circle diameter).
        var radius: CGFloat
        /// Drift frequency per axis (x uses sin, y uses cos).
        var driftFreq: CGSize
        /// Drift phase per axis — already `phase * seed`, so no two blobs (or
        /// nodes) move in lockstep.
        var driftPhase: CGSize
        /// Drift amplitude in points.
        var driftAmp: CGFloat
        /// Falloff ramp half-width in points — the shader's answer to
        /// `.blur(radius:)`. Larger = softer rim.
        var blurWidth: CGFloat
        var color: Color
        /// Peak opacity at the disc core (1 = opaque fill).
        var peak: CGFloat
        /// Card-morph (2026-08-16): domain-warp amount. 0 (default) → a plain disc,
        /// byte-identical to the pre-card-morph path. > 0 warps the boundary in position space
        /// with 2-octave fbm noise (BlobField.metal) → an irregular, non-repeating organic edge
        /// that keeps the card's colour.
        var undulation: CGFloat = 0
        /// Per-blob noise offset so blobs don't warp in lockstep (only matters when undulation > 0).
        var seed: CGFloat = 0
        /// Warp noise wavelength as a MULTIPLE of blob radius (relative, so it reads the same on
        /// any blob size). Larger = longer wavelength = fewer, flowing lobes. Only matters when
        /// undulation > 0; default `2` ≈ one undulation across the blob.
        var warpScale: CGFloat = 2
    }

    // MARK: Hero style (Stage 3)

    /// One morphing hero blob — a source-over blurred blob (like `CardBlob`)
    /// whose boundary radius wobbles per angle via a harmonic sum, plus drift,
    /// buoyancy, and breathing. Reproduces the CPU `BlobShape` morph on the GPU.
    struct HeroBlob {
        /// Rest offset from view center, points (`y` folds `centerYOffset`).
        var baseOffset: CGPoint
        /// Blob diameter in points before breathing (`180 * circleScale`).
        var baseSize: CGFloat
        /// Drift frequency per axis (x = sin, y = cos).
        var driftFreq: CGSize
        /// Slow vertical swell frequency.
        var buoyancyFreq: CGFloat
        /// Size-pulse frequency.
        var breatheFreq: CGFloat
        /// Per-blob seed; harmonic and drift phases derive from it.
        var seedPhase: CGFloat
        /// The three morph harmonics: lobe counts, amplitudes (fraction of R),
        /// and rates (rad/s, already `base + index*0.03`). Each array is count 3.
        var harmonicKs: [CGFloat]
        var harmonicAmps: [CGFloat]
        var harmonicSpeeds: [CGFloat]
        /// Morph amount. Sum(amps) × undulation = peak radius swing.
        var undulation: CGFloat
        /// Falloff ramp half-width in points (the blur).
        var blurWidth: CGFloat
        var color: Color
        /// Peak opacity at the blob core (1 = opaque fill).
        var peak: CGFloat
    }

    // MARK: Stored config

    private let style: Style
    private let packed: [Float]
    private let sharedField: Bool
    private let animated: Bool
    private let frameInterval: Double
    /// Card rest reference as a fraction of view size (card style only).
    private let anchor: UnitPoint
    /// #3 — slight-irregularity domain warp. 0 = off; node cards / hero / dark
    /// lava all pass 0 → byte-identical. Only the dashboard LIGHT field dials it.
    private let noiseAmount: Float
    private let noiseScale: Float
    /// Imagery-derived bloom amount (card + hero styles). 0 (default) → no bloom →
    /// byte-identical. > 0 adds each blob's own soft additive colour halo (BlobField.metal).
    private let bloom: Float
    /// Fluted glass (ws-fluted-glass). nil (default) → the V1 `blobField` shader runs, unchanged
    /// (byte-identical). Callers pass `FlutedGlass.shared.active(_:)`, which is nil when both
    /// Appearance glass settings are off.
    private let glass: GlassRender?

    /// Map in-place fix R1 (T 2026-11-05) — the Dashboard / Recents ground: keeps its ambient drift, but draws it at
    /// `LavaAmbient.fps` while the phone is still, and at the full `frameInterval` while the tilt moves.
    private var slowWhenStill = false

    init(parameters: Parameters, glass: GlassRender? = nil, slowWhenStill: Bool = false) {
        self.slowWhenStill = slowWhenStill
        self.style = .lava
        self.packed = Self.packLava(parameters.blobs)
        self.sharedField = parameters.sharedField
        self.animated = true
        self.frameInterval = parameters.frameInterval
        self.anchor = .center   // unused by the lava path
        self.noiseAmount = 0
        self.noiseScale = 0
        self.bloom = 0
        self.glass = glass
    }

    /// - Parameter animated: `false` renders a single still frame (time = 0)
    ///   with no per-frame redraw — the GPU equivalent of the old frozen +
    ///   `.drawingGroup()` tile path. Per-blob phase still varies the frame.
    /// - Parameter anchor: rest reference for the blobs. `.center` (default)
    ///   matches today; `.bottom` pools the color at the card floor (used on
    ///   hero-image cards so the gradient doesn't bleed up into the photo).
    init(cardBlobs: [CardBlob],
         animated: Bool,
         anchor: UnitPoint = .center,
         sharedField: Bool = false,
         frameInterval: Double = 1.0 / 30.0,
         noiseAmount: CGFloat = 0,
         noiseScale: CGFloat = 0,
         bloom: CGFloat = 0,
         glass: GlassRender? = nil,
         slowWhenStill: Bool = false) {
        self.slowWhenStill = slowWhenStill
        self.style = .card
        self.packed = Self.packCard(cardBlobs)
        self.sharedField = sharedField
        self.animated = animated
        self.frameInterval = frameInterval
        self.anchor = anchor
        self.noiseAmount = Float(noiseAmount)
        self.noiseScale = Float(noiseScale)
        self.bloom = Float(bloom)
        self.glass = glass
    }

    init(heroBlobs: [HeroBlob],
         animated: Bool,
         sharedField: Bool = false,
         frameInterval: Double = 1.0 / 30.0,
         bloom: CGFloat = 0,
         glass: GlassRender? = nil) {
        self.style = .hero
        self.packed = Self.packHero(heroBlobs)
        self.sharedField = sharedField
        self.animated = animated
        self.frameInterval = frameInterval
        self.anchor = .center   // unused by the hero path
        self.noiseAmount = 0
        self.noiseScale = 0
        self.bloom = Float(bloom)
        self.glass = glass
    }

    var body: some View {
        GeometryReader { geo in
            // Mac perf audit: the shader uses the global origin only for a shared field (the Dashboard lava). Reading it
            // for every field made each gradient (every card, every entry header) re-evaluate whenever it MOVED on
            // screen: each frame of a scroll, each step of a sidebar drag. `-MacPerfAB oldblob` = as before.
            let origin = (sharedField || perfAB("oldblob")) ? geo.frame(in: .global).origin : .zero
            if perfAB("blobstill") {   // bench: every gradient a still frame (which share of the cost is the animation?)
                canvas(size: geo.size, origin: origin, time: 0)
            } else if animated && slowWhenStill {
                AmbientBlobTimeline(frameInterval: frameInterval, paused: paused, clock: liveClockIfAny) { clock in
                    canvas(size: geo.size, origin: origin, time: Self.frozenTime ?? clock)
                }
            } else if animated {
                TimelineView(.animation(minimumInterval: frameInterval, paused: paused)) { timeline in
                    // Wrap time to keep Float precision usable across the app's
                    // multi-hundred-million-second reference clock (per brief).
                    let t = Self.frozenTime ?? Float(timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1000.0))
                    canvas(size: geo.size, origin: origin, time: t)
                }
            } else if let clock = liveClockIfAny {
                TimelineView(.animation(minimumInterval: frameInterval, paused: !clock.running || paused)) { ctx in
                    canvas(size: geo.size, origin: origin, time: Float(clock.source.time(at: ctx.date, running: clock.running)))
                }
            } else {
                // Still frame: time pinned to 0 (the Mac's hovered card: `blobFieldStillTime`), no TimelineView driving
                // redraws. CA caches the rendered layer and scrolls it as flat
                // pixels — cheap, like the old `.drawingGroup()`.
                canvas(size: geo.size, origin: origin, time: stillTime)
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private var liveClockIfAny: BlobFieldLiveClock? { liveClock }
    #else
    private var liveClockIfAny: BlobFieldLiveClock? { nil }
    #endif

    /// DEBUG still harness (ws-fluted-glass): `-GlassFreezeTime <seconds>` pins every animated
    /// blob field to one clock value so two builds' Simulator stills can be pixel-diffed.
    /// nil (no arg / Release) → the live clock, unchanged.
    private static let frozenTime: Float? = {
        #if DEBUG
        guard UserDefaults.standard.object(forKey: "GlassFreezeTime") != nil else { return nil }
        return UserDefaults.standard.float(forKey: "GlassFreezeTime")
        #else
        return nil
        #endif
    }()

    /// Blob-compositing blend index (order matches `BlobField.metal`'s `blendColor`).
    /// ★ **T device-final 2026-09-14** (`blob: blend=`, see Ops/reference/tuner-state-accepted.md):
    /// **Screen (2) in DARK · Normal (0) in LIGHT.** Screen asymptotes rather than clipping, so
    /// overlapping blobs keep their hue on the dark ground; on cream, source-over is the ruled look.
    /// (Light therefore still takes the shader's `blend < 0.5` fast path.)
    private var blendValue: Float { blobColorScheme == .dark ? 2 : 0 }

    private func canvas(size: CGSize, origin: CGPoint, time: Float) -> some View {
        Rectangle()
            .fill(.black)
            .colorEffect(shader(size: size, origin: origin, time: time))
    }

    /// No glass → the V1 `blobField` with its V1 arguments, untouched. Glass → the
    /// separate `blobFieldGlass` entry point, same arguments + the glass buffer.
    private func shader(size: CGSize, origin: CGPoint, time: Float) -> Shader {
        let args: [Shader.Argument] = [
            .float(time),
            .float2(Float(size.width), Float(size.height)),
            .float2(Float(origin.x), Float(origin.y)),
            .float(sharedField ? 1 : 0),
            .float(style.shaderValue),
            .float2(Float(anchor.x), Float(anchor.y)),
            .float(noiseAmount),
            .float(noiseScale),
            .float(bloom),
            .float(blendValue),
            .floatArray(packed),
        ]
        guard let glass else { return Shader(function: ShaderLibrary.blobField, arguments: args) }
        // Tilt is read here, per TimelineView tick — a plain non-observed read.
        return Shader(function: ShaderLibrary.blobFieldGlass, arguments: args + [
            .floatArray(glass.packed(GlassGeometry.current, tilt: GlassMotion.shared.tilt))
        ])
    }

    // MARK: Packing — order must match the layouts in BlobField.metal

    /// LAVA layout, stride 10.
    private static func packLava(_ blobs: [Blob]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(blobs.count * 10)
        for blob in blobs {
            let (r, g, b) = rgb(blob.color)
            out.append(Float(blob.origin.x))
            out.append(Float(blob.origin.y))
            out.append(Float(blob.radius))
            out.append(Float(blob.speed.width))
            out.append(Float(blob.speed.height))
            out.append(Float(blob.phase))
            out.append(Float(blob.peak))
            out.append(r)
            out.append(g)
            out.append(b)
        }
        return out
    }

    /// CARD layout, stride 16.
    private static func packCard(_ blobs: [CardBlob]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(blobs.count * 16)
        for blob in blobs {
            let (r, g, b) = rgb(blob.color)
            out.append(Float(blob.baseOffset.x))
            out.append(Float(blob.baseOffset.y))
            out.append(Float(blob.radius))
            out.append(Float(blob.driftFreq.width))
            out.append(Float(blob.driftFreq.height))
            out.append(Float(blob.driftPhase.width))
            out.append(Float(blob.driftPhase.height))
            out.append(Float(blob.driftAmp))
            out.append(Float(blob.blurWidth))
            out.append(Float(blob.peak))
            out.append(r)
            out.append(g)
            out.append(b)
            out.append(Float(blob.undulation))
            out.append(Float(blob.seed))
            out.append(Float(blob.warpScale))
        }
        return out
    }

    /// HERO layout, stride 23.
    private static func packHero(_ blobs: [HeroBlob]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(blobs.count * 23)
        for blob in blobs {
            let (r, g, b) = rgb(blob.color)
            out.append(Float(blob.baseOffset.x))
            out.append(Float(blob.baseOffset.y))
            out.append(Float(blob.baseSize))
            out.append(Float(blob.driftFreq.width))
            out.append(Float(blob.driftFreq.height))
            out.append(Float(blob.buoyancyFreq))
            out.append(Float(blob.breatheFreq))
            out.append(Float(blob.seedPhase))
            // Three harmonics: k0..2, amp0..2, speed0..2.
            out.append(Float(blob.harmonicKs[0]))
            out.append(Float(blob.harmonicKs[1]))
            out.append(Float(blob.harmonicKs[2]))
            out.append(Float(blob.harmonicAmps[0]))
            out.append(Float(blob.harmonicAmps[1]))
            out.append(Float(blob.harmonicAmps[2]))
            out.append(Float(blob.harmonicSpeeds[0]))
            out.append(Float(blob.harmonicSpeeds[1]))
            out.append(Float(blob.harmonicSpeeds[2]))
            out.append(Float(blob.undulation))
            out.append(Float(blob.blurWidth))
            out.append(Float(blob.peak))
            out.append(r)
            out.append(g)
            out.append(b)
        }
        return out
    }

    private static func rgb(_ color: Color) -> (Float, Float, Float) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Float(r), Float(g), Float(b))
    }
}

/// Map in-place fix R1 (T 2026-11-05) — a blob field's TimelineView that keeps the ambient drift at a low frame rate
/// while the phone is still, and runs at the full `frameInterval` while the tilt visibly moves
/// (`GlassTiltActivity.moving`; never on a Simulator or a Mac, no motion sensor) so the glass highlight stays smooth.
/// Same wall clock as the always-running field (mod 1000 s), so nothing jumps when the rate changes.
private struct AmbientBlobTimeline<Content: View>: View {
    let frameInterval: Double
    /// Sweep 2c · 1.3 speed — a kept-but-hidden place's ground (the Mac's Today / Recents lava) holds still: 0 frames.
    var paused = false
    /// 2d · outcome 3 — the owner's clock (the Mac's Recents ground, `LavaSettle`): ticks only while it runs, and the
    /// field's time is the clock's (held while still). nil: the wall clock, always running, as before.
    var clock: BlobFieldLiveClock? = nil
    @ViewBuilder let content: (Float) -> Content
    private var activity: GlassTiltActivity { .shared }

    var body: some View {
        if let clock {
            TimelineView(.animation(minimumInterval: 1.0 / LavaAmbient.fps, paused: paused || !clock.running)) { timeline in
                content(Float(clock.source.time(at: timeline.date, running: clock.running)))
            }
        } else {
            TimelineView(.animation(minimumInterval: activity.moving ? frameInterval : 1.0 / LavaAmbient.fps, paused: paused)) { timeline in
                content(Float(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000.0)))
            }
        }
    }
}

enum LavaAmbient {
    /// The still-phone drift rate of the Dashboard / Recents ground. DEBUG `-LavaAmbientFPS <n>` overrides it.
    static let fps: Double = {
        #if DEBUG
        let v = UserDefaults.standard.double(forKey: "LavaAmbientFPS")
        if v > 0 { return v }
        #endif
        return 10
    }()
}

/// Sweep 1 · 1.5 (sheet E, T: "This all sounds good.") — a card's gradient animates only while the card is on screen and
/// its place is the one showing (the Mac perf audit measured every card redrawing 26–30 times a second, off screen and
/// under an open entry too: 20–28 % of a core in Cards at rest). Set per card by the grid.
private struct BlobFieldPausedKey: EnvironmentKey { static let defaultValue = false }
/// Sweep 2c · 1.5 — the owner of a still field's live clock (the Mac's hovered card). Declared on every platform (the
/// field's body names it); only the Mac sets one.
@MainActor protocol BlobFieldClockSource: AnyObject {
    /// The frame's time for a tick at `date` while running, else the time the field holds.
    func time(at date: Date, running: Bool) -> Double
}
struct BlobFieldLiveClock: Equatable {
    let source: any BlobFieldClockSource
    let running: Bool
    static func == (a: Self, b: Self) -> Bool { a.source === b.source && a.running == b.running }
}
#if targetEnvironment(macCatalyst)
private struct BlobFieldLiveClockKey: EnvironmentKey { static let defaultValue: BlobFieldLiveClock? = nil }
extension EnvironmentValues {
    var blobFieldLiveClock: BlobFieldLiveClock? {
        get { self[BlobFieldLiveClockKey.self] }
        set { self[BlobFieldLiveClockKey.self] = newValue }
    }
}
private struct BlobFieldStillTimeKey: EnvironmentKey { static let defaultValue: Float = 0 }
extension EnvironmentValues {
    /// Sweep 2c · 1.5 — see `BlobFieldView.stillTime`.
    var blobFieldStillTime: Float {
        get { self[BlobFieldStillTimeKey.self] }
        set { self[BlobFieldStillTimeKey.self] = newValue }
    }
}
#endif
extension EnvironmentValues {
    var blobFieldPaused: Bool {
        get { self[BlobFieldPausedKey.self] }
        set { self[BlobFieldPausedKey.self] = newValue }
    }
}
