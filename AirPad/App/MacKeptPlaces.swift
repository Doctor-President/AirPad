import SwiftUI

// Sweep 2c · 1.3 speed — Today and Recents kept built on the Mac.
//
// Switching into Today or Recents built a new Dashboard each time (a NavigationStack, the lava lamp, Today's panes or
// Recents' collection view and its first screenful of rows) and threw it away on the way out: 159–201 ms per switch-in.
// Now each of the two places is built once (the first visit, or in idle time after launch), kept mounted while another
// place shows, and only shown / hidden on a switch. A hidden place is invisible (opacity 0), takes no clicks and no
// accessibility, and is told so through `\.macPlaceActivity`: its lava lamp pauses (0 frames at rest), its command
// handlers stand down, and on the way out it is put back to how a freshly built one starts (stack at its root, scroll
// at the top, sort and selection reset) so what T sees on the next visit is what a new one showed.
// `-MacPerfAB oldplaces` (bench / DEBUG) = as before (built on every switch).

/// Whether a place is the one shown. An observable object handed down ONCE (its identity never changes), so a show / hide
/// re-evaluates only the few views that read `active` — changing an environment VALUE at the root of a kept place
/// re-resolved every Text and pushed new traits through every hosting controller under it (measured: ~15 % of a switch).
@MainActor @Observable final class MacPlaceActivity {
    var active: Bool
    init(active: Bool = true) { self.active = active }
    /// Everywhere outside a kept place (and on the iPhone / iPad): always active.
    static let always = MacPlaceActivity()
}

private struct MacPlaceActivityKey: EnvironmentKey {
    static var defaultValue: MacPlaceActivity { MainActor.assumeIsolated { MacPlaceActivity.always } }
}
extension EnvironmentValues {
    /// `active` is false while this view's place is kept built but hidden (Today / Recents on the Mac). Everywhere else
    /// true. Command handlers, Go › Back / Forward, the open-entry handoff, the lava lamp and the collection view's keys
    /// and hover stand down while it is false.
    var macPlaceActivity: MacPlaceActivity {
        get { self[MacPlaceActivityKey.self] }
        set { self[MacPlaceActivityKey.self] = newValue }
    }
}

/// Calls `action` when this view's place is shown or hidden, from a tiny view of its own: the caller's body doesn't read
/// the activity, so a show / hide doesn't re-evaluate it (Recents re-bucketing, Today re-sorting on every switch).
/// Sweep 2c · 6 fix (SF4) — also once when it appears (`initial`): a place pre-warmed while hidden holds its lists from
/// the start, not only after T's first visit-and-leave (an active place's action only clears the hold: harmless).
private struct PlaceActivityWatcher: View {
    @Environment(\.macPlaceActivity) private var activity
    let action: (Bool) -> Void
    var body: some View {
        Color.clear.frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of: activity.active, initial: PlaceActivityWatcher.initialCall) { _, active in action(active) }
    }
    /// DEBUG `-MacKeptNoInitialForControl` — the self-test's control: as before the fix (no call on appearing).
    private static let initialCall: Bool = {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("-MacKeptNoInitialForControl")
        #else
        return true
        #endif
    }()
}

#if DEBUG
/// Sweep 2c · 6 fix (SF4) — `-VerifierFixSelfTest`'s counters: how often a place read the library live (Recents' entries,
/// Today's), and whether it holds its lists now. Ids and counts only.
@MainActor enum KeptPlaceProbe {
    static var liveReads: [String: Int] = [:]
    static var held: [String: Bool] = [:]
    static func live(_ place: String) { liveReads[place, default: 0] += 1 }
    /// 2c follow-ups (item 1) — `-MacBatchESelfTest`'s reads: the column's size, each kept place's laid-out size, and the
    /// size each hidden place is held at (nil = shown or not held). Sizes only.
    static var column: CGSize = .zero
    static var laidOut: [String: CGSize] = [:]
    static var heldSize: [String: CGSize] = [:]
    /// Today's compact home as laid out (window coords) and the Dashboard width it reads (`macWidth`), per place.
    static var home: [String: CGRect] = [:]
    static var homeWidthRead: [String: CGFloat] = [:]
}
#endif

extension View {
    /// Sweep 2c · 1.3 speed — the Mac's kept place (Today / Recents) was shown (true) or hidden (false).
    func onPlaceActivityChange(_ action: @escaping (Bool) -> Void) -> some View {
        background(PlaceActivityWatcher(action: action))
    }
}

#if targetEnvironment(macCatalyst)

enum MacKeptPlaces {
    /// Kept places on (the default); `-MacPerfAB oldplaces` builds them on every switch as before.
    static var on: Bool { !perfAB("oldplaces") }
}

/// The content column's place: the current entry mode's view, with Today and Recents kept built under it.
struct MacPlaceHost<Other: View>: View {
    @Environment(AppRouter.self) private var router
    /// The canvas / collection / Quick Capture view for the current entry mode (EmptyView for Today and Recents).
    @ViewBuilder var other: Other
    @State private var keepToday = false
    @State private var keepRecents = false
    @State private var todayActivity = MacPlaceActivity(active: false)
    @State private var recentsActivity = MacPlaceActivity(active: false)
    /// The column's size, and each kept place's size while hidden: a hidden place holds the size it had (a window resize,
    /// the sidebar or the Librarian opening doesn't lay it out again while no one sees it; shown, it takes the column's).
    @State private var size: CGSize = .zero
    @State private var todayHeld: CGSize?
    @State private var recentsHeld: CGSize?

    var body: some View {
        let mode = router.entryMode
        // The kept places ride in an overlay: sized by the column, never sizing it (a hidden place held at its old size
        // must not push the column, the frame and the toolbar's inset around).
        ZStack { Color.clear; other }   // (a base that is there when `other` is empty: Today, Recents)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 2c follow-ups (item 1) — one overlay per place, not one shared ZStack: each place is proposed the column's size
            // and a hidden place held at an older size overflows its own overlay (invisible, no hits) without sizing the
            // other. Before, a place held wider than the column (Recents held at 746 pt, the column 599 at a 900 pt window)
            // made the shared ZStack that wide, and the ZStack proposed its own size to the SHOWN place too (Today laid out
            // 746 wide: off-centre, under the floating Librarian).
            .overlay(alignment: .topLeading) {
                if keepToday || mode == .dashboard {
                    KeptDashboard(initialRoute: nil).equatable()
                        .modifier(MacKeptPlace(name: "today", active: mode == .dashboard, held: todayHeld, activity: todayActivity))
                        .onAppear { keepToday = true }
                }
            }
            .overlay(alignment: .topLeading) {
                if keepRecents || mode == .recents {
                    KeptDashboard(initialRoute: .recents).equatable()
                        .modifier(MacKeptPlace(name: "recents", active: mode == .recents, held: recentsHeld, activity: recentsActivity))
                        .onAppear { keepRecents = true }
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                size = $0
                #if DEBUG
                KeptPlaceProbe.column = $0
                #endif
            }
            .onChange(of: mode, initial: true) { _, m in
                if todayActivity.active != (m == .dashboard) { todayActivity.active = m == .dashboard }
                if recentsActivity.active != (m == .recents) { recentsActivity.active = m == .recents }
                todayHeld = m == .dashboard || size == .zero ? nil : (todayHeld ?? size)
                recentsHeld = m == .recents || size == .zero ? nil : (recentsHeld ?? size)
                #if DEBUG
                KeptPlaceProbe.heldSize["today"] = todayHeld; KeptPlaceProbe.heldSize["recents"] = recentsHeld
                #endif
            }
            .task {
                // Pre-warm: the places not yet visited, in idle time after launch (one per quiet moment).
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await MacIdle.wait()
                if !keepRecents { recentsHeld = size == .zero ? nil : size; keepRecents = true }
                #if DEBUG
                KeptPlaceProbe.heldSize["recents"] = recentsHeld
                #endif
                try? await Task.sleep(nanoseconds: 600_000_000)
                await MacIdle.wait()
                if !keepToday { todayHeld = size == .zero ? nil : size; keepToday = true }
                #if DEBUG
                KeptPlaceProbe.heldSize["today"] = todayHeld
                #endif
            }
    }
}

/// The kept Dashboard, compared by its route only: this host re-renders on every place switch (it reads the entry mode),
/// and a bare `DashboardView` (State made in its init) counted as changed each time — Today's and Recents' bodies ran on
/// every switch, even Cards → List (measured: ~15 % of a switch).
private struct KeptDashboard: View, Equatable {
    let initialRoute: DashboardRoute?
    nonisolated static func == (a: Self, b: Self) -> Bool { a.initialRoute == b.initialRoute }
    var body: some View { DashboardView(initialRoute: initialRoute) }
}

/// A kept place: shown, or invisible / inert while another place shows (at the size it was hidden at).
private struct MacKeptPlace: ViewModifier {
    let name: String
    let active: Bool
    let held: CGSize?
    let activity: MacPlaceActivity
    func body(content: Content) -> some View {
        content
            .frame(width: active ? nil : held?.width, height: active ? nil : held?.height)
            #if DEBUG
            .onGeometryChange(for: CGSize.self) { $0.size } action: { KeptPlaceProbe.laidOut[name] = $0 }
            #endif
            .environment(\.macPlaceActivity, activity)   // the same object always: only its readers update
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
            .zIndex(active ? 1 : 0)
    }
}

/// Waits for a quiet main thread: three 50 ms naps in a row that wake on time (≤ 75 ms apart); at most `maxSeconds`.
@MainActor enum MacIdle {
    static func wait(maxSeconds: Double = 30) async {
        let start = CACurrentMediaTime()
        var last = CACurrentMediaTime(), good = 0
        while good < 3, CACurrentMediaTime() - start < maxSeconds {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let now = CACurrentMediaTime()
            good = now - last < 0.075 ? good + 1 : 0
            last = now
        }
    }
}

#endif
