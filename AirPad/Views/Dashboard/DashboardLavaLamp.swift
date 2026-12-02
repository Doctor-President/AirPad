import SwiftUI
import UIKit

/// Animated lavalamp background for the Dashboard (GPU `BlobField.metal`).
///
/// - **DARK**: T's baked additive lava — dialed cyan/blue blobs over the
///   `Color.black` ground, `sharedField` on. Values in `DashLavaDark.default`.
/// - **LIGHT**: cyan/gold/rust blobs (T's baked values) on parchment, using the
///   SAME light path the node cards use — the shared `.pigmentOnParchment()` recipe
///   (source-over field composited `.plusDarker` over parchment, so saturated colour
///   reads as pigment darkening the paper, never a white smear). Card-STYLE
///   (source-over) blobs, NOT the additive lava, because additive overlaps blow out
///   under `.plusDarker`. A slight low-frequency noise domain-warp adds irregularity.
///   Values baked into `DashLavaLight.default` (tuner retired).
struct DashboardLavaLamp: View {
    @Environment(\.colorScheme) private var colorScheme
    /// Sweep 2c · 1.3 speed — the Mac keeps Today / Recents built while another place shows: hidden, the lava holds still
    /// (0 frames at rest). Everywhere else always active.
    @Environment(\.macPlaceActivity) private var placeActivity
    @Environment(\.blobFieldPaused) private var pausedAbove
    #if targetEnvironment(macCatalyst)
    /// 2d · outcome 3 — Recents' settle clock (nil: Today, iPhone / iPad: the drift runs as before).
    @Environment(\.lavaSettle) private var settle
    #endif

    @AppStorage(DashLavaKey.light) private var lightJSON: String = DashLavaLight.defaultJSON
    @AppStorage(DashLavaKey.dark)  private var darkJSON: String = DashLavaDark.defaultJSON

    private var light: DashLavaLight { DashLavaLight.decode(lightJSON) ?? .default }
    private var dark:  DashLavaDark  { DashLavaDark.decode(darkJSON) ?? .default }

    var body: some View {
        Group {
            // 1.0r fix-up (T 2026-11-02) — the Dashboard keeps its own ground in both appearances, whatever Background is
            // set to: the Pro custom background is for the Map, List and Card views (reverses 1.1-B's lava over it).
            if colorScheme == .dark {
                darkLava
            } else {
                lightPigment
            }
        }
        .ignoresSafeArea()
        .environment(\.blobFieldPaused, pausedAbove || !placeActivity.active)
        #if targetEnvironment(macCatalyst)
        .environment(\.blobFieldLiveClock, settle.map { BlobFieldLiveClock(source: $0, running: $0.running) })
        #endif
    }

    // MARK: - Dark (additive lava; T's baked values)

    private var darkLava: some View {
        let d = dark
        let glass = FlutedGlass.shared.active(.dashboard)   // nil = both glass settings off → V1
        return BlobFieldView(parameters: .init(
            blobs: d.blobs.map {
                .init(origin: CGPoint(x: $0.originX, y: $0.originY), radius: CGFloat($0.radius),
                      speed: CGSize(width: $0.speedX, height: $0.speedY),
                      phase: CGFloat($0.phase), color: $0.color.color, peak: CGFloat($0.peak))
            },
            sharedField: d.sharedField
        ), glass: glass, slowWhenStill: true)   // R1 — slow drift when still, full rate while tilting
    }

    // MARK: - Light (#3 — mango pigment on parchment)

    private var lightPigment: some View {
        let s = light
        let glass = FlutedGlass.shared.active(.dashboard)   // nil = both glass settings off → V1
        return GeometryReader { geo in
            BlobFieldView(cardBlobs: Self.mangoBlobs(size: geo.size, style: s),
                          animated: true,
                          noiseAmount: s.noiseAmount,
                          noiseScale: s.noiseScale,
                          glass: glass,
                          slowWhenStill: true)   // R1 — slow drift when still, full rate while tilting
                .pigmentOnParchment()
        }
    }

    /// Four mango card-style blobs sized as fractions of the live canvas (the
    /// dashboard is much larger than a card, so positions/radii scale with it).
    private static func mangoBlobs(size: CGSize, style s: DashLavaLight) -> [BlobFieldView.CardBlob] {
        let minDim = min(size.width, size.height)
        let r = s.radiusScale * minDim
        let blur = s.blurScale * minDim
        let drift = s.driftScale * minDim
        // (baseXfrac, baseYfrac, fx, fy, px, py, colorIndex)
        let layout: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Int)] = [
            (-0.28, -0.22, 0.30, 0.25, 1.3, 0.9, 0),
            ( 0.30, -0.30, 0.35, 0.30, 1.7, 1.1, 1),
            ( 0.02,  0.26, 0.40, 0.35, 2.1, 0.7, 2),
            (-0.20,  0.34, 0.26, 0.22, 0.9, 1.4, 0),
        ]
        return layout.map { l in
            BlobFieldView.CardBlob(
                baseOffset: CGPoint(x: l.0 * size.width, y: l.1 * size.height),
                radius: r,
                driftFreq: CGSize(width: l.2, height: l.3),
                driftPhase: CGSize(width: l.4, height: l.5),
                driftAmp: drift,
                blurWidth: blur,
                color: s.colors[l.6 % s.colors.count].color,
                peak: s.peak
            )
        }
    }
}

#if targetEnvironment(macCatalyst)
/// 2d · outcome 3 (T, 12-01, on Recents' moving ground at rest: "Settle") — the Mac's Recents ground drifts on arrival and
/// while its list scrolls, and holds still `after` s after the last of these (0 frames at rest; before: the ambient
/// drift redrew the ground ~10 times a second for as long as Recents showed). The drift is today's, at today's rate
/// (`LavaAmbient.fps`); only its clock changes: it advances while running and holds the last drawn frame's time while
/// still, so nothing jumps when it stops or starts again.
@MainActor @Observable final class LavaSettle: BlobFieldClockSource {
    /// "A few seconds" after the last input. DEBUG `-LavaSettleAfter <s>` overrides it.
    static let after: Double = {
        #if DEBUG
        let v = UserDefaults.standard.double(forKey: "LavaSettleAfter")
        if v > 0 { return v }
        #endif
        return 3
    }()
    private(set) var running = false
    /// The field's time while still (and where a run starts from): the wall clock's, as the always-running drift had.
    @ObservationIgnored private var held = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)
    @ObservationIgnored private var runStart: Date?
    @ObservationIgnored private var lastDrawn: Double?
    @ObservationIgnored private var lastInput = 0.0
    @ObservationIgnored private var checkArmed = false

    /// Arrival or a scroll step: drift (if still), and settle `after` s after the last call.
    func poke() {
        lastInput = CACurrentMediaTime()
        if !running {
            runStart = Date(); lastDrawn = nil; running = true
            Perf.mark("lava drift")
        }
        arm(Self.after)
    }

    private func arm(_ s: Double) {
        guard !checkArmed else { return }
        checkArmed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self else { return }
            checkArmed = false
            let idle = CACurrentMediaTime() - lastInput
            if idle >= Self.after - 0.005 { settle() } else { arm(Self.after - idle) }
        }
    }

    private func settle() {
        guard running else { return }
        held = lastDrawn ?? held + Date().timeIntervalSince(runStart ?? Date())   // the frame on screen stays
        runStart = nil; running = false
        Perf.mark("lava settled")
    }

    func time(at date: Date, running r: Bool) -> Double {
        guard r, running, let runStart else { return held.truncatingRemainder(dividingBy: 1000) }
        let t = held + max(0, date.timeIntervalSince(runStart))
        lastDrawn = t
        return t.truncatingRemainder(dividingBy: 1000)
    }
}

private struct LavaSettleKey: EnvironmentKey { static let defaultValue: LavaSettle? = nil }
extension EnvironmentValues {
    var lavaSettle: LavaSettle? {
        get { self[LavaSettleKey.self] }
        set { self[LavaSettleKey.self] = newValue }
    }
}
#endif

// MARK: - Light style (dialable → bake → delete)

struct DashLavaRGB: Codable, Equatable {
    var r: Double, g: Double, b: Double
    var color: Color { Color(red: r, green: g, blue: b) }
}

struct DashLavaLight: Codable, Equatable {
    var colors: [DashLavaRGB]      // mango family
    var peak: Double
    var radiusScale: Double        // blob radius as fraction of minDim
    var blurScale: Double          // falloff half-width as fraction of minDim
    var driftScale: Double         // drift amplitude as fraction of minDim
    var noiseAmount: Double
    var noiseScale: Double

    /// ★ T's device-dialed values, baked 2026-08-11. Blob 1 is CYAN, not the
    /// mango-family default it replaced — intended.
    static let `default` = DashLavaLight(
        colors: [
            DashLavaRGB(r: 0,          g: 0.7843902, b: 1.0),        // Electric Cyan ~#00C8FF
            DashLavaRGB(r: 0.98,       g: 0.80,      b: 0.28),       // Gold          ~#FACC47
            DashLavaRGB(r: 0.7517886,  g: 0.3963415, b: 0.1016260),  // Rust          ~#C0651A
        ],
        peak: 0.90,
        radiusScale: 0.55,
        blurScale: 0.20,
        driftScale: 0.14512196,
        noiseAmount: 23.203251,
        noiseScale: 2.4536586
    )

    static func decode(_ json: String) -> DashLavaLight? {
        guard let d = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DashLavaLight.self, from: d)
    }
    func encoded() -> String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    static let defaultJSON = DashLavaLight.default.encoded()
}

enum DashLavaKey {
    static let light = "dashlava.light"
    static let dark  = "dashlava.dark"
}

// MARK: - Dark style (T's baked values; tuner retired)

/// One dark additive lava blob (Codable mirror of `BlobFieldView.Blob`; CGPoint/
/// CGSize flattened to Doubles for JSON).
struct DashLavaDarkBlob: Codable, Equatable {
    var originX: Double, originY: Double
    var radius: Double
    var speedX: Double, speedY: Double
    var phase: Double
    var color: DashLavaRGB
    var peak: Double
}

/// Mirrors `DashLavaLight` for the DARK additive lava. `.default` holds T's baked
/// device-dialed values; dark keeps its ADDITIVE path — do NOT converge it onto
/// the light pigment recipe (different grounds, different compositing).
struct DashLavaDark: Codable, Equatable {
    var blobs: [DashLavaDarkBlob]
    var sharedField: Bool

    /// ★ T's device-dialed DARK values, RE-BAKED 2026-09-25 (Brief AZ1) from his Copy. sharedField ON;
    /// blob 2 dialed BACK IN (peak 0.712, moved to originX 0, bigger + brighter). Copy-dump verbatim.
    static let `default` = DashLavaDark(
        blobs: [
            DashLavaDarkBlob(originX: 0.22, originY: 0.3, radius: 0.569047611951828, speedX: 0.001, speedY: 0.001,
                             phase: 0, color: DashLavaRGB(r: 0, g: 0.21770860254764557, b: 1), peak: 1),
            DashLavaDarkBlob(originX: 0, originY: 0.22, radius: 0.9738095521926878, speedX: 0.00016, speedY: 0.00026,
                             phase: 0, color: DashLavaRGB(r: 0, g: 0.337249755859375, b: 0.839202880859375), peak: 0.7121211886405945),
            DashLavaDarkBlob(originX: 0.04347684606909752, originY: 0.9418398141860962, radius: 0.6557142615318298, speedX: 0.00024, speedY: 0.0005346380472183227,
                             phase: 5.277698114454746, color: DashLavaRGB(r: 0.10588235294117647, g: 0.34901960784313724, b: 0.7607843137254902), peak: 1),
            DashLavaDarkBlob(originX: 1, originY: 1, radius: 0.59874729514122, speedX: 0.00013, speedY: 0.00022,
                             phase: 3.8, color: DashLavaRGB(r: 0.10588235294117647, g: 0.018795641139149666, b: 0.6282270550727844), peak: 1),
        ],
        sharedField: true
    )

    static func decode(_ json: String) -> DashLavaDark? {
        guard let d = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DashLavaDark.self, from: d)
    }
    func encoded() -> String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    static let defaultJSON = DashLavaDark.default.encoded()
}

