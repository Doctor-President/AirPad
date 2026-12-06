import SwiftUI
import Observation

/// 2d · stage 2 · 2.3 — which Map draws: today's SpriteKit Map or the new Metal Map (design §2 "The switch"). Key
/// `MapRenderer` = `today` | `new` (also the launch argument `-MapRenderer new`). App Store archives get the platform's
/// default: without `DEBUG || DEVSWITCHES` the stored value is never read (structural, whatever the defaults say).
/// 2d close-out · ruling 1 (T, 12-06: "Okay, New it is") — the Mac's default is New; the iPhone (and iPad) stay on Today
/// until their own gate. SpriteKit stays behind the testing switch for one release: a testing build that stored "today"
/// (picked in "Map (testing)") keeps it; nothing stored → the platform's default.
enum MapRendererChoice: String, CaseIterable {
    case today, new

    static let key = "MapRenderer"

    /// The Map a build draws when nothing is stored: New on the Mac, Today elsewhere.
    static var platformDefault: MapRendererChoice {
        #if targetEnvironment(macCatalyst)
        return .new
        #else
        return .today
        #endif
    }

    /// What the defaults (or the launch argument) ask for, in builds that can reach the switch; else the platform's default.
    static var current: MapRendererChoice {
        #if DEBUG || DEVSWITCHES
        return MapRendererChoice(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? platformDefault
        #else
        return platformDefault
        #endif
    }

    var label: String { self == .today ? "Today" : "New" }
}

/// The live switch: `CanvasView` reads `choice` (observation tracks only it) and flips its one Map view when it
/// changes; the Settings panel writes it. Release: always the platform's default, the setter does nothing.
@MainActor @Observable
final class MapRendererSwitch {
    static let shared = MapRendererSwitch()
    private(set) var choice: MapRendererChoice = MapRendererChoice.current

    func set(_ c: MapRendererChoice) {
        #if DEBUG || DEVSWITCHES
        guard c != choice else { return }
        UserDefaults.standard.set(c.rawValue, forKey: MapRendererChoice.key)
        choice = c
        #endif
    }
}

#if DEBUG || DEVSWITCHES
/// Settings › About › Version ×5 › "Map (testing)": the segmented control "Map" (Today | New). Testing builds only.
struct MapRendererTestingPanel: View {
    @State private var sw = MapRendererSwitch.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Map (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
                .accessibilityIdentifier("mapTestingHeader")
            Picker("Map", selection: Binding(get: { sw.choice }, set: { sw.set($0) })) {
                ForEach(MapRendererChoice.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Map")
            .accessibilityIdentifier("mapRendererPicker")
            GoodFlowMapOrbsControl(newMap: sw.choice == .new)   // 2d · stage 3 · 3.2 — "Orbs": Flat | Reveal (amend k · k.2)
            Text("\(MapRendererChoice.platformDefault.label) is this device\u{2019}s default Map. New is the Metal Map, in every Map look. The reveal draws only in the Flat look, so with Orbs on Reveal, New draws Flat whatever Map look is picked.")   // 2d · stage 5 · 5.5; k.2; 8.8a (MapMetal noteLook: Orbs ≠ Flat → look = .flat)
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
        .padding(.top, 8)
    }
}
#endif
