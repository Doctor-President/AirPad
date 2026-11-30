import Foundation

/// Sweep 2c · 1.3 speed — where values written on a hot path live (a ⌘+ / ⌘− press, a View › Cards / List switch).
///
/// Measured (`-PerfWhy`, the in-process speed bench): ANY write to `UserDefaults.standard` re-evaluates EVERY view that
/// holds an `@AppStorage` on it, with its value unchanged — "ContentView: _appearanceRaw changed", "LibrarianSurface:
/// _macHideTry, _sfBloomOn, … changed" once per ⌘± press and per view switch — and ContentView's re-evaluation re-runs the
/// Mac frame, the chrome and the grid under it. These keys are written to their own suite instead, so a write re-renders
/// only the views that read that key.
enum QuietDefaults {
    static let store: UserDefaults = {
        guard let s = UserDefaults(suiteName: "com.airpad.quiet") else { return .standard }
        // First launch with the suite: carry the remembered values over from the standard store (read once, not removed).
        for key in movedKeys where s.object(forKey: key) == nil {
            if let v = UserDefaults.standard.object(forKey: key) { s.set(v, forKey: key) }
        }
        return s
    }()
    /// NodeGridView's Mac card width, the per-scope view / sort / filter state.
    static let movedKeys = ["mac.cards.width.v1", "com.airpad.filterStates"]
}
