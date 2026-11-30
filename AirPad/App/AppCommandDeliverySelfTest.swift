import SwiftUI

#if DEBUG
/// Sweep 2c · 1.3 speed — the old channel, kept only as this self-test's CONTROL: a request value on an `@Observable`
/// read by `.onChange` inside a ViewModifier at ContentView's root (the reverted attempt's shape). Inert unless
/// `-AppCommandDeliverySelfTest` is running (it then reads the value; otherwise it reads nothing).
@MainActor @Observable final class LegacyCommandProbe {
    static let shared = LegacyCommandProbe()
    static let active = ProcessInfo.processInfo.arguments.contains("-AppCommandDeliverySelfTest")
    private(set) var request = 0
    func post(_ token: Int) { request = token }
    /// (token seen, the newest command token sent when it was seen)
    @ObservationIgnored var seen: [(token: Int, newest: Int)] = []
    /// The same, seen by the `let`-held variant (the reverted attempt's first shape).
    @ObservationIgnored var seenLet: [(token: Int, newest: Int)] = []
    @ObservationIgnored var newest = 0
}

struct LegacyCommandProbeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if LegacyCommandProbe.active {
            content
                .onChange(of: LegacyCommandProbe.shared.request) { _, token in
                    LegacyCommandProbe.shared.seen.append((token, LegacyCommandProbe.shared.newest))
                }
                .modifier(LetHeld(probe: LegacyCommandProbe.shared))
        } else {
            content
        }
    }
    /// The observable held in a `let` (as `let router` was).
    private struct LetHeld: ViewModifier {
        let probe: LegacyCommandProbe
        func body(content: Content) -> some View {
            content.onChange(of: probe.request) { _, token in probe.seenLet.append((token, probe.newest)) }
        }
    }
}
#endif

#if DEBUG && targetEnvironment(macCatalyst)
/// Sweep 2c · 1.3 speed — `-AppCommandDeliverySelfTest`: every `AppCommand` 25× (`-DeliveryRepeats`) in a seeded mixed
/// order, with right-click entry actions, entries opened and places switched (Recents / Library / Today) in between, at
/// mixed gaps (same turn, one yield, 16 / 80 / 300 ms), a third of them through the real menu bar. Through
/// `AppCommandBus`'s tap it checks that each send reaches every handler mounted at that moment exactly once, inside the
/// send (never late), in order; that the handler a command belongs to was mounted when its view was showing; and, right
/// after the send returns, that the command's effect is already there (View › Map / List / Cards, Today, Toggle Sidebar,
/// Librarian, Find, Zoom to Fit on Cards). Commands that would close the window, open sheets or edit entries reach the
/// tap but not their handlers (dry run). The old channel (`LegacyCommandProbe`) runs alongside as the control: its
/// on-time / late / dropped counts for the same sends are reported, not judged.
@MainActor
final class AppCommandDeliverySelfTest: AppCommandBus.Tap {
    static func run(store: CorpusStore, router: AppRouter) async -> String {
        let t = AppCommandDeliverySelfTest()
        return await t.go(store: store, router: router)
    }

    private struct Send { let token: Int; let signal: RouterSignal; let live: [ObjectIdentifier: String] }
    private var sends: [Send] = []
    private var deliveries: [Int: [ObjectIdentifier: Int]] = [:]   // token → receiver → count
    private var lastTokenFor: [ObjectIdentifier: Int] = [:]
    private var outOfOrder = 0, late = 0
    private var sendingToken = 0

    private static let dry: Set<AppCommand> = [.newEntry, .newCollection, .closeWindow, .export, .settings, .analyze,
                                               .togglePrivate, .quarantine, .filter, .editMap]

    func sent(_ token: Int, _ signal: RouterSignal, _ live: [AppCommandBus.Receiver]) {
        sendingToken = token
        sends.append(Send(token: token, signal: signal,
                          live: Dictionary(live.map { (ObjectIdentifier($0), $0.site) }, uniquingKeysWith: { a, _ in a })))
        if case .command = signal {
            LegacyCommandProbe.shared.newest = token
            LegacyCommandProbe.shared.post(token)
        }
    }
    func delivered(_ token: Int, _ signal: RouterSignal, _ r: AppCommandBus.Receiver) {
        let id = ObjectIdentifier(r)
        if token != sendingToken { late += 1 }
        if let last = lastTokenFor[id], last >= token { outOfOrder += 1 }
        lastTokenFor[id] = token
        deliveries[token, default: [:]][id, default: 0] += 1
    }
    func dryRun(_ signal: RouterSignal) -> Bool {
        switch signal {
        case .command(let c): return Self.dry.contains(c)
        case .entryAction(let a, _): return a != .open
        case .dismissDetail: return false
        }
    }

    private func go(store: CorpusStore, router: AppRouter) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)"))
            if !ok { fails += 1 }
        }
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let layout = MacLayout.shared
        let sidebar0 = layout.sidebarVisible, librarian0 = layout.librarianOpen
        router.perform(.viewCards); await settle(2.0)
        router.commands.tap = self
        NSLog("[AppCommandDeliverySelfTest] start: live %@ · attaches %d · receivers made %d freed %d", router.commands.liveSites.joined(separator: ","), router.commands.attaches, AppCommandBus.Receiver.made, AppCommandBus.Receiver.freed)

        let repeats = UserDefaults.standard.object(forKey: "DeliveryRepeats") == nil ? 25 : max(1, UserDefaults.standard.integer(forKey: "DeliveryRepeats"))
        var rng = SeededRNG(seed: 0x2C13)
        var plan: [AppCommand] = []
        for _ in 0..<repeats { plan += AppCommand.allCases }
        plan.shuffle(using: &rng)
        let entryIDs = Array(store.nodes.filter { !$0.isPrivate }.prefix(5).map(\.id))
        let menu: [AppCommand: (String, String)] = [
            .viewMap: ("View", "Map"), .viewList: ("View", "List"), .viewCards: ("View", "Cards"), .librarian: ("View", "Librarian"),
            .zoomIn: ("View", "Zoom In"), .zoomOut: ("View", "Zoom Out"), .zoomFit: ("View", "Zoom to Fit"),
            .selectEntries: ("View", "Select Entries"), .back: ("Go", "Back"), .forward: ("Go", "Forward"), .today: ("Go", "Today"),
            .find: ("Edit", "Find")]
        var effectFails: [String] = [], viaMenu = 0, menuSendMiss = 0, handlerMissing: [String] = [], places = 0, opened = 0, actions = 0
        let start = Date()

        for (i, command) in plan.enumerated() {
            // Switching places / opening entries in between (the views mount and unmount under the commands).
            switch rng.next() % 12 {
            case 0: router.entryMode = .recents; places += 1
            case 1: router.entryMode = .canvas; places += 1
            case 2: router.entryMode = .dashboard; places += 1
            case 3: if let id = entryIDs.randomElement(using: &rng), router.entryMode != .dashboard { router.pendingNodeNavigationID = id; opened += 1 }
            case 4: if let id = entryIDs.randomElement(using: &rng) {
                        router.requestEntryAction([.open, .export, .delete, .togglePrivate][Int(rng.next() % 4)], id); actions += 1 }
            default: break
            }
            switch rng.next() % 5 {   // the gap before this command
            case 0: break                                     // same turn as the previous one
            case 1: await Task.yield()
            case 2: await settle(0.016)
            case 3: await settle(0.08)
            default: await settle(0.3)
            }
            // What should hold the moment the send returns.
            let busy = router.isCapturing || router.entryMode == .quikCapture
            let sidebarBefore = layout.sidebarVisible, librarianBefore = layout.librarianOpen
            let cardsShowing = !store.isInDetailView && macViewScope(router, store).map { store.filterState(for: $0).viewMode == .grid } ?? false
            let before = router.commands.sent
            if let (m, title) = menu[command], rng.next() % 3 == 0, MacMenuSelfTest.fire(menu: m, title: title) {
                viaMenu += 1
                for _ in 0..<50 where router.commands.sent == before { await Task.yield() }
                if router.commands.sent == before { menuSendMiss += 1; continue }
            } else {
                router.perform(command)
            }
            guard let mine = sends.last(where: { $0.token > before && $0.signal == .command(command) }) else {
                effectFails.append("#\(i) \(command): no send"); continue
            }
            // The handler it belongs to was mounted.
            let sites = Set(mine.live.values)
            var need = ["ContentView"]
            switch command {
            case .find: need.append("MacToolbar.search")
            case .selectEntries: need.append("MacSelection.select")
            case .zoomIn, .zoomOut, .zoomFit: if cardsShowing { need.append("NodeGridView.zoom") }
            default: break
            }
            for n in need where !sites.contains(n) { handlerMissing.append("#\(i) \(command) → \(n)") }
            // The effect is already there (no update pass in between).
            func expect(_ ok: Bool, _ what: String) { if !ok { effectFails.append("#\(i) \(command): \(what)") } }
            switch command {
            case .viewMap, .viewList, .viewCards:
                guard !busy else { break }
                let mode: ViewMode = command == .viewMap ? .systemGraph : command == .viewList ? .list : .grid
                expect(macViewScope(router, store).map { store.filterState(for: $0).viewMode == mode } ?? false, "view not \(mode)")
            case .today: if !busy { expect(router.entryMode == .dashboard, "not Today") }
            case .toggleSidebar: expect(layout.sidebarVisible != sidebarBefore, "sidebar unchanged")
            case .librarian: expect(layout.librarianOpen != librarianBefore, "librarian unchanged")
            case .find: expect(layout.librarianOpen, "librarian not open")
            case .zoomFit:
                if cardsShowing {
                    expect(NodeGridView.macCardWidthStore.double(forKey: NodeGridView.macCardWidthKey) == NodeGridView.macCardWidthDefault, "card width not default")
                }
            default: break
            }
        }
        await settle(1.0)
        router.commands.tap = nil

        // Delivery accounting.
        var missed = 0, duplicate = 0, delivered = 0, extra = 0
        var byKind: [String: Int] = [:]
        for s in sends {
            let got = deliveries[s.token] ?? [:]
            for id in s.live.keys {
                let n = got[id] ?? 0
                if n == 0 { missed += 1 } else { delivered += 1 }
                if n > 1 { duplicate += n - 1 }
            }
            extra += got.keys.filter { s.live[$0] == nil }.count
            switch s.signal {
            case .command(let c): byKind[c.rawValue, default: 0] += 1
            case .dismissDetail: byKind["dismissDetail", default: 0] += 1
            case .entryAction: byKind["entryAction", default: 0] += 1
            }
        }
        let commandSends = sends.filter { if case .command = $0.signal { return true }; return false }
        let minKind = AppCommand.allCases.map { byKind[$0.rawValue] ?? 0 }.min() ?? 0
        row("every command kind sent ≥ \(repeats)×", minKind >= repeats,
            "\(commandSends.count) commands (\(viaMenu) through the menu bar), min per kind \(minKind); + \(byKind["dismissDetail"] ?? 0) pop-to-root, \(byKind["entryAction"] ?? 0) entry actions; \(places) place switches, \(opened) entries opened")
        row("each send reached every mounted handler exactly once", missed == 0 && duplicate == 0 && extra == 0,
            "\(delivered) deliveries over \(sends.count) sends · missed \(missed) · duplicate \(duplicate) · to an unmounted handler \(extra)")
        row("never late, always in order", late == 0 && outOfOrder == 0, "late \(late) · out of order \(outOfOrder)")
        row("menu bar → exactly one send", menuSendMiss == 0, "\(viaMenu) fired, \(menuSendMiss) without a send")
        row("the command's handler was mounted", handlerMissing.isEmpty, handlerMissing.prefix(5).joined(separator: "; "))
        row("the effect is there when the send returns", effectFails.isEmpty, effectFails.isEmpty ? "views, Today, sidebar, Librarian, Find, Zoom to Fit" : effectFails.prefix(6).joined(separator: "; "))
        row("handlers mounted at the end", true, router.commands.liveSites.sorted().joined(separator: ", "))

        // The control: the old channel over the same sends.
        let probe = LegacyCommandProbe.shared
        for (name, seen) in [("read in the modifier body", probe.seen), ("held in a let", probe.seenLet)] {
            let seenTokens = Dictionary(seen.map { ($0.token, $0.newest) }, uniquingKeysWith: { a, _ in a })
            var onTime = 0, lateOld = 0, dropped = 0
            for s in commandSends {
                if let newest = seenTokens[s.token] { if newest == s.token { onTime += 1 } else { lateOld += 1 } } else { dropped += 1 }
            }
            rows.append("INFO control — old channel (onChange in a root ViewModifier, \(name)) on the same \(commandSends.count) commands: on time \(onTime) · late \(lateOld) · dropped \(dropped)")
        }

        // Put things back.
        if layout.sidebarVisible != sidebar0 { layout.sidebarVisible = sidebar0 }
        layout.librarianOpen = librarian0
        router.entryMode = .canvas
        router.requestDismissDetail()
        await settle(0.5)
        router.perform(.viewList); await settle(1.0)
        router.perform(.sortEdited); await settle(0.3)
        router.perform(.viewCards); await settle(1.0)
        router.perform(.zoomFit); await settle(0.5)
        let secs = Date().timeIntervalSince(start)
        return "[AppCommandDeliverySelfTest] \(fails == 0 ? "PASS" : "FAIL") \(rows.count - fails - 2)/\(rows.count - 2) in \(Int(secs)) s\n" + rows.joined(separator: "\n")
    }
}

/// SplitMix64 — the plan is the same every run.
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
#endif
