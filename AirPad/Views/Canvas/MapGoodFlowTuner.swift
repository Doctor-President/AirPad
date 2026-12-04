#if DEBUG || DEVSWITCHES
import SwiftUI
import UIKit

// 2d · stage 3 · 3.4 — the new Map's Good Flow tuner (design `sweep-2d/stage3-design.md` §2c, §3). A capsule "Good Flow" at
// the new Map's bottom-trailing corner (while "Orbs" is not Flat, or while its panel is open) opens the floating panel
// "Good Flow on the Map (testing)": the "Orbs" choice, the reveal's dials (linked to the Map's own values by default),
// a readout, the heat fallback's line, "Copy values" and "Reset". The entry's own tuner (`GoodFlowTunerOverlay`) is
// untouched; this one is built the same way (300 pt, draggable, a 64 pt label column, monospaced values). Testing builds
// only: an App Store build carries none of it.

extension GoodFlowMapSettings {
    /// Every dial back to its default (the "Orbs" choice stays: Reset is for the dials). k.1: the defaults are T's values,
    /// linked (they scale with the title start and the Map's ring), so Reset gives the same picture as his stored values.
    func resetDials() {
        sizeLinked = D.sizeLinked; size = D.size
        ringLinked = D.ringLinked; ring = D.ring
        soft = D.soft; sharp = D.sharp
        regionRing = D.regionRing
    }

    /// The last line of "Copy values": launch arguments that set these values again. k.1: `-goodflow.map.size` / `.ring`
    /// always (linked, they are the points at today's bases, so they matter).
    var launchArguments: String {
        func b(_ v: Bool) -> String { v ? "YES" : "NO" }
        var a = ["-\(K.orbs) \(orbs.key)", "-\(K.sizeLinked) \(b(sizeLinked))"]
        a.append(String(format: "-\(K.size) %.1f", size))
        a.append("-\(K.ringLinked) \(b(ringLinked))")
        a.append(String(format: "-\(K.ring) %.1f", ring))
        a += [String(format: "-\(K.soft) %.2f", soft), String(format: "-\(K.sharp) %.2f", sharp), "-\(K.regionRing) \(b(regionRing))"]
        return a.joined(separator: " ")
    }
    /// `-key value` pairs of a launch-argument line (the self-test's round trip).
    static func parseLaunchArguments(_ line: String) -> [String: String] {
        let w = line.split(separator: " ").map(String.init)
        var out: [String: String] = [:]
        var i = 0
        while i + 1 < w.count { if w[i].hasPrefix("-") { out[String(w[i].dropFirst())] = w[i + 1]; i += 2 } else { i += 1 } }
        return out
    }
    /// Set the values a launch-argument line names, as the argument domain would read them (YES / NO, numbers).
    func apply(launchArguments a: [String: String]) {
        func bool(_ k: String) -> Bool? { a[k].map { $0 == "YES" || $0 == "1" || $0.lowercased() == "true" } }
        if let v = a[K.orbs].flatMap(GoodFlowMapOrbs.init(key:)) { orbs = v }
        if let v = bool(K.sizeLinked) { sizeLinked = v }
        if let v = a[K.size].flatMap(Double.init) { size = v }
        if let v = bool(K.ringLinked) { ringLinked = v }
        if let v = a[K.ring].flatMap(Double.init) { ring = v }
        if let v = a[K.soft].flatMap(Double.init) { soft = v }
        if let v = a[K.sharp].flatMap(Double.init) { sharp = v }
        if let v = bool(K.regionRing) { regionRing = v }
    }

    /// The text "Copy values" puts on the pasteboard (design §3): no entry names or signals; the last line pastes as launch
    /// arguments.
    func copyText(_ r: MapMetalView.GoodFlowReadout?, displayScale: Double, dark: Bool, now: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let device = RunningOnMac.isMac ? "Mac (Catalyst)" : "iPhone"
        let lod = Double(MapLensTuning.labelLOD), dials = MapReveal.dials
        let refPt = 96.0
        let tierPx = MapOrbStills.tierPx[MapOrbStills.tier(forPx: refPt * displayScale * sharp * MapOrbStills.cover)]
        var lines = [
            "Good Flow on the Map · Copy values (\(f.string(from: now)))",
            String(format: "device %@ · display scale %.1f · theme %@ · ws-mac build %@", device, displayScale, dark ? "dark" : "light", version),
        ]
        if let r {
            lines.append(String(format: "map %.0f × %.0f pt · camera scale %.2f · Map ring %.0f pt · titles show %@–%@ pt", r.mapSize.width,
                                r.mapSize.height, r.cameraScale, Double(MapAnnulusTuning.radius), Self.num(lod), Self.num(lod * 1.5)))
        } else {
            lines.append(String(format: "map (not on the new Map) · Map ring %.0f pt · titles show %@–%@ pt", Double(MapAnnulusTuning.radius),
                                Self.num(lod), Self.num(lod * 1.5)))
        }
        lines.append("orbs \(orbs.label) · starts at \(Self.num(dials.startsAt)) pt (\(sizeLinked ? "linked to titles" : "unlinked"))"
                     + " · ring \(Self.num(dials.ring)) pt (\(ringLinked ? "linked to the Map's ring" : "unlinked"))")
        lines.append(String(format: "softness %.2f · sharpness %.2f× (tier %d px for a %.0f pt orb) · region ring %@ · variant %@", soft, sharp,
                            tierPx, refPt, regionRing ? "on" : "off", GoodFlowSettings.shared.variant.rawValue))
        let gravity = MapWells.userOn ? (MapWells.active ? "on" : "on (paused)") : "off"
        if let r {
            lines.append(String(format: "now: revealed %d · stills %d (%.1f of %.0f MB) · fills %.1f/s · fallback %@ · Gravity %@", r.revealed,
                                r.stills, r.poolMB, r.budgetMB, r.fillsPerSecond, r.fallbackText as NSString, gravity))
        } else {
            lines.append("now: - · Gravity \(gravity)")
        }
        lines.append(launchArguments)
        return lines.joined(separator: "\n")
    }
    /// 33 → "33", 49.5 → "49.5".
    static func num(_ v: Double) -> String {
        v.rounded() == v ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    /// The heat fallback's line in the panel (nil = none), worded as the Gravity row words it.
    static func fallbackLine(_ f: MapReveal.Fallback?) -> String? {
        switch f {
        case .lowPower: return "Plain orbs: Low Power Mode"
        case .hot, .critical: return "Plain orbs: the \(ModelRouter.deviceNoun) is hot"
        case nil: return nil
        }
    }
}

extension MapReveal.Fallback {
    var text: String {
        switch self { case .lowPower: return "Low Power"; case .hot: return "hot"; case .critical: return "critical" }
    }
}

extension MapMetalView {
    /// 3.4 — what the tuner's readout and "Copy values" show of this Map now.
    struct GoodFlowReadout {
        var revealed: Int
        var stills: Int
        var poolMB: Double
        var budgetMB: Double
        var fillsPerSecond: Double
        var fallback: MapReveal.Fallback?
        var mapSize: CGSize
        var cameraScale: Double
        var fallbackText: String { fallback?.text ?? "none" }
        /// "revealed 12 · stills 14 · 6.1 / 24 MB · fills 2.4/s"
        var line: String {
            String(format: "revealed %d · stills %d · %.1f / %.0f MB · fills %.1f/s", revealed, stills, poolMB, budgetMB, fillsPerSecond)
        }
    }
    var goodFlowReadout: GoodFlowReadout {
        GoodFlowReadout(revealed: revealedCount, stills: stillsShownCount, poolMB: Double(stills?.bytes ?? 0) / 1_048_576,
                        budgetMB: Double(MapOrbStills.budgetBytes) / 1_048_576, fillsPerSecond: stills?.fillsPerSecond() ?? 0,
                        fallback: revealFallback, mapSize: bounds.size, cameraScale: Double(model.camera.scale))
    }
}

/// The capsule and the floating panel over the new Map (CanvasView mounts it while the new Map is mounted).
struct GoodFlowMapTunerOverlay: View {
    weak var mapView: MapMetalView?
    @State private var settings = GoodFlowMapSettings.shared
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        if settings.tunerOpen {
            GoodFlowMapTunerPanel(mapView: mapView)
                .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                .gesture(DragGesture().updating($drag) { v, s, _ in s = v.translation }
                    .onEnded { v in offset.width += v.translation.width; offset.height += v.translation.height })
                .padding(.trailing, 16)
                .padding(.bottom, GoodFlowTunerOverlay.bottomClearance)
                .transition(.opacity)
        } else if settings.orbs != .flat {
            Button { settings.tunerOpen = true } label: {
                Label("Good Flow", systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.bottom, GoodFlowTunerOverlay.bottomClearance)
            .accessibilityIdentifier("goodflowMap.tunerButton")
            #if DEBUG
            .onAppear { GoodFlowMapSettings.debugCapsuleShown = true }
            .onDisappear { GoodFlowMapSettings.debugCapsuleShown = false }
            #endif
        }
    }
}

struct GoodFlowMapTunerPanel: View {
    weak var mapView: MapMetalView?
    @State private var settings = GoodFlowMapSettings.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var copied = false

    private func row(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ text: String, id: String,
                     disabled: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11, weight: .medium)).frame(width: 64, alignment: .leading)
                .accessibilityIdentifier(id + ".label")
            Slider(value: value, in: range).disabled(disabled).accessibilityLabel(label).accessibilityIdentifier(id)
            Text(text).font(.system(size: 11).monospacedDigit()).frame(width: 44, alignment: .trailing)
                .accessibilityIdentifier(id + ".value")
        }
    }

    var body: some View {
        let s = settings
        let dials = MapReveal.dials
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Good Flow on the Map (testing)").font(.system(size: 13, weight: .semibold))
                    .accessibilityIdentifier("goodflowMap.title")
                Spacer()
                Button { s.tunerOpen = false } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                    .buttonStyle(.plain).accessibilityLabel("Close").accessibilityIdentifier("goodflowMap.close")
            }
            HStack(spacing: 6) {
                Text("Orbs").font(.system(size: 11, weight: .medium)).frame(width: 64, alignment: .leading)
                    .accessibilityIdentifier("goodflowMap.orbs.label")
                Picker("Orbs", selection: Binding(get: { s.orbs }, set: { s.orbs = $0 })) {
                    ForEach(GoodFlowMapOrbs.pickable, id: \.self) { Text($0.label).tag($0) }   // k.2 — Flat | Reveal
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityLabel("Orbs").accessibilityIdentifier("goodflowMap.orbs")
            }
            // k.1 — the sliders stay live while linked: they hold the points at today's bases (linked = "scales with")
            row("Starts at", Binding(get: { s.size }, set: { s.size = $0 }), 16...160,
                "\(GoodFlowMapSettings.num(dials.startsAt.rounded())) pt", id: "goodflowMap.size")
            Toggle("Linked to titles", isOn: Binding(get: { s.sizeLinked }, set: { v in
                // the picture stays: unlinking stores the resolved points; linking stores them at the base
                s.size = v ? dials.startsAt * GoodFlowMapDefaults.titleBase / Double(MapLensTuning.labelLOD) : dials.startsAt
                s.sizeLinked = v
            }))
            .font(.system(size: 11)).padding(.leading, 70).accessibilityIdentifier("goodflowMap.sizeLinked")
            row("Ring", Binding(get: { s.ring }, set: { s.ring = $0 }), 100...700,
                "\(GoodFlowMapSettings.num(dials.ring.rounded())) pt", id: "goodflowMap.ring")
            Toggle("Linked to the Map's ring", isOn: Binding(get: { s.ringLinked }, set: { v in
                s.ring = v ? dials.ring * GoodFlowMapDefaults.ringBase / Double(MapAnnulusTuning.radius) : dials.ring
                s.ringLinked = v
            }))
            .font(.system(size: 11)).padding(.leading, 70).accessibilityIdentifier("goodflowMap.ringLinked")
            row("Softness", Binding(get: { s.soft }, set: { s.soft = $0 }), 0...1, String(format: "%.2f", s.soft), id: "goodflowMap.soft")
            row("Sharpness", Binding(get: { s.sharp }, set: { s.sharp = $0 }), 0.25...1.5, String(format: "%.2f×", s.sharp),
                id: "goodflowMap.sharp")
            Toggle("Region ring", isOn: Binding(get: { s.regionRing }, set: { s.regionRing = $0 }))
                .font(.system(size: 12)).accessibilityIdentifier("goodflowMap.regionRing")
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let r = mapView?.goodFlowReadout
                VStack(alignment: .leading, spacing: 2) {
                    Text(r?.line ?? "not on the new Map").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityIdentifier("goodflowMap.readout")
                    if let line = GoodFlowMapSettings.fallbackLine(r?.fallback) {
                        Text(line).font(.system(size: 11)).foregroundStyle(.secondary).accessibilityIdentifier("goodflowMap.fallback")
                    }
                }
            }
            HStack {
                Button(copied ? "Copied" : "Copy values") {
                    GoodFlowMapSettings.copyValues(mapView, displayScale: Double(displayScale), dark: scheme == .dark)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .accessibilityIdentifier("goodflowMap.copy")
                Spacer()
                Button("Reset") { s.resetDials() }.accessibilityIdentifier("goodflowMap.reset")
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .padding(12)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("goodflowMap.panel")
        #if DEBUG
        .onAppear { GoodFlowMapSettings.debugPanelShown = true }
        .onDisappear { GoodFlowMapSettings.debugPanelShown = false }
        #endif
    }
}

extension GoodFlowMapSettings {
    /// Where "Copy values" writes: the general pasteboard; DEBUG self-tests swap in a private named one (never T's
    /// clipboard).
    static var copyTarget: UIPasteboard {
        #if DEBUG
        if let p = debugCopyTarget { return p }
        #endif
        return .general
    }
    /// "Copy values": the §3 text onto the pasteboard (the button's action).
    static func copyValues(_ mapView: MapMetalView?, displayScale: Double, dark: Bool) {
        copyTarget.string = shared.copyText(mapView?.goodFlowReadout, displayScale: displayScale, dark: dark)
    }
    #if DEBUG
    static var debugCopyTarget: UIPasteboard?
    /// The capsule / the panel are on screen (their onAppear; the iPhone self-test's check where the accessibility tree is
    /// not published).
    static var debugCapsuleShown = false
    static var debugPanelShown = false
    #endif
}
#endif
