import SwiftUI

/// Sweep 2c · 1.3 speed — the router's one-shot requests (menu / key commands, "pop to the root", an entry's right-click
/// action) travel here, OUTSIDE SwiftUI observation.
///
/// Before: each was a monotonic value on the `@Observable` router (`commandRequest`, `dismissDetailRequest`,
/// `entryAction`) and ten views put `.onChange(of: router.commandRequest)` in their body, so every menu command (⌘+, ⌘−,
/// View › Cards …) invalidated those bodies — ContentView, the Mac frame, the chrome — and SwiftUI re-evaluated the window
/// (37 of 42 ⌘± stall samples). An `onChange` also only sees the value at the next graph update: two requests in one
/// update coalesce (the first is lost), and an observer whose body isn't re-evaluated until a later update sees a
/// request late (the reverted ViewModifier attempt: 2 of 25 commands landed one command late).
///
/// Now `send` calls every mounted handler directly, synchronously, in order: a request reaches only its handlers and
/// invalidates nothing by itself (a handler's own state change re-renders what it changes, as a tap would). A handler is
/// registered by the view that answers it (`.onAppCommand` / `.onDismissDetailRequest` / `.onEntryActionRequest`) for as
/// long as that view is in the hierarchy — the same views an `onChange` used to reach. A request sent from inside a
/// handler is queued and delivered after the current one has reached every handler, so the order always holds.
/// Sweep 2c · 6 fix (SF6) — where a command's handler ACTS (opens its sheet, makes the entry, flips the flag), counted
/// for `-VerifierFixSelfTest` (each action exactly once per send). Empty outside DEBUG.
@MainActor enum CommandEffectProbe {
    #if DEBUG
    static var hits: [String: Int] = [:]
    /// `-CommandEffectLog YES` — one stderr line per action (the real-key spot check counts them in the app's log).
    static let log = UserDefaults.standard.bool(forKey: "CommandEffectLog")
    #endif
    @inline(__always) static func hit(_ what: String) {
        #if DEBUG
        hits[what, default: 0] += 1
        if log { NSLog("[CommandEffect] %@ %d", what, hits[what] ?? 0) }
        #endif
    }
}

enum RouterSignal: Equatable {
    case command(AppCommand)
    case dismissDetail
    case entryAction(EntryAction, nodeID: String)
}

@MainActor
final class AppCommandBus {
    /// One mounted handler. Held weakly by the bus and strongly by its view's `@State`, so it lives as long as the view.
    final class Receiver {
        var site = ""
        var handle: (RouterSignal) -> Void = { _ in }
        /// Sweep 2c · 1.3 speed — false while its view's place is kept built but hidden (`\.macPlaceActivity`): not called.
        var active = true
        #if DEBUG
        nonisolated(unsafe) static var made = 0, freed = 0
        init() { Self.made += 1 }
        deinit { Self.freed += 1 }
        #endif
    }
    private struct WeakReceiver { weak var receiver: Receiver? }
    private var receivers: [WeakReceiver] = []
    private var queue: [RouterSignal] = []
    private var delivering = false
    /// Signals delivered so far (also the token a signal carries in the self-test's tap).
    private(set) var sent = 0

    func attach(_ r: Receiver) {
        guard !receivers.contains(where: { $0.receiver === r }) else { return }
        #if DEBUG
        attaches += 1
        #endif
        receivers.removeAll { $0.receiver == nil }
        receivers.append(WeakReceiver(receiver: r))
    }

    func send(_ signal: RouterSignal) {
        queue.append(signal)
        guard !delivering else { return }   // sent from a handler: after the current one
        delivering = true
        defer { delivering = false }
        while !queue.isEmpty {
            let s = queue.removeFirst()
            sent += 1
            let live = receivers.compactMap(\.receiver).filter(\.active)   // a snapshot: a handler may mount / unmount views
            #if DEBUG
            tap?.sent(sent, s, live)
            #endif
            for r in live {
                #if DEBUG
                tap?.delivered(sent, s, r)
                if let tap, tap.dryRun(s) { continue }
                #endif
                r.handle(s)
            }
        }
    }

    #if DEBUG
    /// `-AppCommandDeliverySelfTest` — sees every send (with the handlers mounted at that moment) and every delivery;
    /// `dryRun` signals reach the tap but not the handler (commands that would close the window, open sheets, edit).
    protocol Tap: AnyObject {
        func sent(_ token: Int, _ signal: RouterSignal, _ live: [Receiver])
        func delivered(_ token: Int, _ signal: RouterSignal, _ receiver: Receiver)
        func dryRun(_ signal: RouterSignal) -> Bool
    }
    weak var tap: Tap?
    var attaches = 0
    var liveSites: [String] { receivers.compactMap(\.receiver).filter(\.active).map(\.site) }
    #endif
}

private struct RouterSignalReceiver: ViewModifier {
    let site: String
    let handle: (RouterSignal) -> Void
    @Environment(AppRouter.self) private var router
    @Environment(\.macPlaceActivity) private var placeActivity
    private var placeActive: Bool { placeActivity.active }
    @State private var receiver = AppCommandBus.Receiver()

    func body(content: Content) -> some View {
        // Refreshed on every evaluation (the closure carries this view's current values); reads nothing observable.
        receiver.site = site
        receiver.handle = handle
        receiver.active = placeActive
        router.commands.attach(receiver)
        // Not `content` alone: a modifier whose body IS its content is skipped by SwiftUI (measured: this body never ran,
        // 0 receivers made); the appear action makes it a real modifier (and re-attaches after a disappear).
        return content.onAppear { [receiver, router] in router.commands.attach(receiver) }
    }
}

extension View {
    /// The menu / key commands this view answers (`AppRouter.perform`), called directly — see `AppCommandBus`.
    func onAppCommand(_ site: String, perform: @escaping (AppCommand) -> Void) -> some View {
        modifier(RouterSignalReceiver(site: site) { if case .command(let c) = $0 { perform(c) } })
    }
    /// `AppRouter.requestDismissDetail()`: pop this surface's NavigationStack to its root.
    func onDismissDetailRequest(_ site: String, perform: @escaping () -> Void) -> some View {
        modifier(RouterSignalReceiver(site: site) { if case .dismissDetail = $0 { perform() } })
    }
    /// `AppRouter.requestEntryAction`: an entry's right-click menu choice.
    func onEntryActionRequest(_ site: String, perform: @escaping (EntryAction, String) -> Void) -> some View {
        modifier(RouterSignalReceiver(site: site) { if case .entryAction(let a, let id) = $0 { perform(a, id) } })
    }
}
