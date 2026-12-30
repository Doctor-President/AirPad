import SwiftUI
import FloatingPanel

struct ContentView: View {

    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    #if targetEnvironment(macCatalyst)
    @Environment(\.undoManager) private var undoManager   // sweep 1 · N5 — a window drop into the open entry
    #endif
    @Environment(SelectionService.self) private var selection
    @Environment(QuarantineStore.self) private var quarantineStore

    /// Single persistent in-layout panel. Mounted at ContentView root via
    /// the non-modal `.floatingPanel { proxy in … }` modifier on the outer
    /// ZStack — added as a child VC by the modifier, never `present()`.
    /// Entry-mode transitions raise it to `.tip` on canvas surfaces and
    /// `.hidden` on dashboard / QuikCapture; user drag covers
    /// `.tip` ↔ `.half` ↔ `.full`.
    @State private var panelState = LibrarianPanelStateModel()
    /// Mac batch C4 — something is being dragged over the window (the drop highlight).
    @State private var dropTargeted = false
    private let panelLayout = LibrarianPanelLayout()
    // Brief AT5 — app-wide Appearance override (System / Light / Dark), applied to the window(s).
    @AppStorage(AppearanceOverride.storageKey) private var appearanceRaw = AppearanceOverride.system.rawValue
    @Environment(\.colorScheme) private var colorScheme   // live-23 (1) — the Librarian's dim is per mode

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        @Bindable var routerBinding = router
        ZStack {
            // Brief AT5 — pin the window appearance to the user's choice (System = follow iOS). Live.
            AppearanceApplier(style: (AppearanceOverride(rawValue: appearanceRaw) ?? .system).uiStyle)
                .frame(width: 0, height: 0)
            // 1.1-A (A6) — the Face ID lock + app-switcher cover, in their own window above everything.
            AppLockInstaller()
            #if targetEnvironment(macCatalyst)
            // Mac batch D1 — the window's toolbar (hosted SwiftUI, given the app's environment).
            Color.clear.frame(width: 0, height: 0).onAppear {
                let (r, s, sel, q) = (router, store, selection, quarantineStore)
                MacToolbarController.shared.install { view in
                    AnyView(view.environment(r).environment(s).environment(sel).environment(q).provideAppBodyFont())
                }
            }
            #endif
            #if DEBUG || TESTFLIGHT
            // live-22 (2) — the on-device appearance tuner floats in its own pass-through window, over every view,
            // sheet and the Librarian panel (TestFlight only; in DEBUG only with `-AppearanceTuner YES`).
            // Tuners put away (T 12-28) — mounted only with "Appearance tuner (testing)" on; its values apply either way.
            if AppearanceTuning.isLive && AppearanceTuning.handleShownAtLaunch { AppearanceTunerInstaller().frame(width: 0, height: 0) }
            #endif
            #if DEBUG || PERFLOG
            // Library presence — `-LaunchClock`: the window, then what the first screen shows until every entry is drawn.
            Color.clear.frame(width: 0, height: 0).onAppear { LaunchClock.mark("window"); LaunchClock.watch() }
            #endif
            #if PANBENCH && !DEBUG
            Color.clear.frame(width: 0, height: 0).onAppear {   // bench builds: `-OpenMap` (DEBUG has its own)
                if ProcessInfo.processInfo.arguments.contains("-OpenMap"), router.entryMode != .canvas { router.entryMode = .canvas }
            }
            #endif
            #if targetEnvironment(macCatalyst) && (DEBUG || PERFLOG)
            Color.clear.frame(width: 0, height: 0).onAppear {   // sweep 2b · 4.x proof — `-Open4x gallery|single|document`
                if let kind = UserDefaults.standard.string(forKey: "Open4x") {
                    Task { @MainActor in await Proof4x.open(kind, store: store, router: router) }
                }
            }
            #endif
            #if (PANBENCH || PERFLOG) && !DEBUG
            Color.clear.frame(width: 0, height: 0).onAppear {   // Good Flow 1 — bench builds: `-OpenFirstGradientEntry` (DEBUG has its own)
                if ProcessInfo.processInfo.arguments.contains("-OpenFirstGradientEntry") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if let node = store.nodes.first(where: { $0.coverImageRelativePath == nil }) { router.pendingNodeNavigationID = node.id }
                    }
                }
            }
            #endif
            #if PANBENCH && !DEBUG && targetEnvironment(macCatalyst)
            Color.clear.frame(width: 0, height: 0).onAppear {   // sweep 2c · 1.1 — bench builds: `-OpenCardView` (DEBUG has its own)
                if ProcessInfo.processInfo.arguments.contains("-OpenCardView") {
                    var s = store.filterState(for: .corpus); s.viewMode = .grid; store.setFilterState(s, for: .corpus)
                    router.entryMode = .canvas
                }
            }
            #endif
            #if (DEBUG || PERFLOG) && targetEnvironment(macCatalyst)
            Color.clear.frame(width: 0, height: 0).onAppear {   // sweep 2c · 1.1 — `-MacCardsCoverageBench`: every card gets its picture
                if ProcessInfo.processInfo.arguments.contains("-MacCardsCoverageBench") {
                    Task { @MainActor in await MacCardsCoverageBench.run(store: store, router: router) }
                }
                MacCardsAutoScroll.startIfAsked()   // sweep 2c · 1.2 — `-MacCardsAutoScroll <pt per s>` (no-op without it)
                MacSpeedBench.startIfAsked(store: store, router: router)   // 1.3 speed — `-MacSpeedBench switch|zoom`
                // Sweep 2c · 1.5 — the hovered card comes alive: `-MacHoverAliveSelfTest` (rows) / `-MacHoverAliveBench` (cost).
                if ProcessInfo.processInfo.arguments.contains("-MacHoverAliveSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacHoverAliveSelfTest.run(store: store, router: router))
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-MacHoverAliveBench") {
                    Task { @MainActor in await MacHoverAliveBench.run(store: store, router: router) }
                }
            }
            #endif
            #if DEBUG || PERFLOG
            // Hero theme fix · 3 — the Cards speed gate: `-HeroCardsBench grid2|grid3|carousel|vertical` (no-op without it)
            Color.clear.frame(width: 0, height: 0).onAppear { HeroCardsBench.startIfAsked(store: store, router: router) }
            #endif
            #if PANBENCH && targetEnvironment(macCatalyst)
            Color.clear.frame(width: 0, height: 0).onAppear {   // sweep 1 · 1.4 — `-MacSwitchBench <rounds>` (bench builds)
                if let n = Int(UserDefaults.standard.string(forKey: "MacSwitchBench") ?? "") {
                    Task { @MainActor in await MacSwitchBench.run(rounds: n, store: store, router: router) }
                }
            }
            #endif
            #if DEBUG
            // `-OpenCardView` companion — `entryMode` defaults to `.recents`, so the
            // viewMode seed alone never reaches the canvas.
            Color.clear.frame(width: 0, height: 0).onAppear {
                if ProcessInfo.processInfo.arguments.contains("-OpenCardView") || ProcessInfo.processInfo.arguments.contains("-OpenListView"),
                   router.entryMode != .canvas { router.entryMode = .canvas }
                #if !targetEnvironment(macCatalyst)
                // Library presence — `-PhonePresenceCheck`: no photo card is empty in a collection / the journal (iPhone).
                if ProcessInfo.processInfo.arguments.contains("-PhonePresenceCheck") {
                    Task { @MainActor in NSLog("%@", await PhonePresenceCheck.run(store: store, router: router)) }
                }
                #endif
                // Mac batch E6 stills — the Sample Library's own place (its Map forms collection regions).
                if ProcessInfo.processInfo.arguments.contains("-OpenSampleCanvas") { router.entryMode = .sampleCanvas }
                // live-19 (3a) — `-DebugFocusSweep`: once the library is up, fire the REAL focus request (the one a
                // Librarian search row fires) at five nodes spread across it, 5 s apart — far rows the surface has
                // never realised. `ScrollToLanding` asserts each lands on screen (iOS 27: FB24968838 reports
                // `scrollTo` missing unrealised lazy rows).
                if ProcessInfo.processInfo.arguments.contains("-DebugFocusSweep") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 50 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        let ids = store.nodes.map(\.id).sorted()
                        for (k, i) in [30, 90, 150, 200, ids.count - 1].enumerated() where i < ids.count {
                            print("[FocusSweep] request k=\(k) id=\(ids[i])")
                            router.requestFocus(ids[i])
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                        }
                        print("[FocusSweep] done")
                    }
                }
                // Mac batch A — `-MacReport`: the Mac-sensitive answers, logged once the window is up (and again after a
                // resize settles, so the window-sized DisplaySize shows).
                RunningOnMac.snapshotIfAsked()
                MapProofHarness.runIfAsked()   // 2d stage 0 — `-MapLookStills` / `-MapReplay` (DEBUG)
                // Mac batch C2 — `-MapPointerSelfTest`: the Map's trackpad / wheel / hover / keyboard-zoom paths.
                if ProcessInfo.processInfo.arguments.contains("-MapPointerSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        NSLog("%@", await MapPointerSelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2c · 3.3 — `-MergeTwoWay <entry id>` (the two-way check with 1.0, iPhone Simulator): in that entry, every
                // second item of a kind is merged into the first of its kind, then the entry is printed as counts.
                if let target = UserDefaults.standard.string(forKey: "MergeTwoWay"), !target.isEmpty {
                    Task { @MainActor in
                        for _ in 0..<240 where !store.nodes.contains(where: { $0.id == target }) { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        var merged = 0
                        for kind in [ItemMergeKind.gallery, .documents, .links, .notes] {
                            guard let n = store.nodes.first(where: { $0.id == target }) else { break }
                            let same = n.items.filter { $0.mergeKind == kind }
                            for s in same.dropFirst() where await store.mergeItems(sourceID: s.id, intoID: same[0].id, nodeID: target) != nil { merged += 1 }
                        }
                        let n = store.nodes.first(where: { $0.id == target })
                        print("[Merge2Way] merged \(merged) · items \(n?.items.count ?? -1) · media \(n?.items.compactMap(\.mediaItems).joined().count ?? -1) · docs \(n?.items.compactMap(\.documentItems).joined().count ?? -1) · links \(n?.items.compactMap(\.linkItems).joined().count ?? -1) · notes \(n?.items.filter { $0.type == .text }.count ?? -1)")
                    }
                }
                // Sweep 2c · 6 fix-up — `-VerifierFixSelfTest`: the fresh verifier's should-fixes (iPhone / iPad / Mac parts).
                if ProcessInfo.processInfo.arguments.contains("-VerifierFixSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await VerifierFixSelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2c · 6 fix-up (SF7) — `-VFMergeSetup`: a scratch entry with two notes, opened (the iPhone UI test then
                // drives ··· › Merge into… and Undo for real).
                if ProcessInfo.processInfo.arguments.contains("-VFMergeSetup") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        let e = await VerifierFixSelfTest.twoNoteEntry(store, "Merge test")
                        router.entryMode = .canvas
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        router.pendingNodeNavigationID = e.nid
                    }
                }
                // Sweep 2c · 2.10 — `-GridPauseCheck -MapAutoPan`: the List's dots view off-window vs the Map's update rate.
                if ProcessInfo.processInfo.arguments.contains("-GridPauseCheck") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        NSLog("%@", await GridPauseCheck.run(store: store, router: router))
                    }
                }
                // 2d · stage 1 · review fix — `-MapPauseSelfTest` (with `-OpenMap`): a pause mid-glide (SpriteKit's own
                // actions, then the model's glides on the live Map).
                if ProcessInfo.processInfo.arguments.contains("-MapPauseSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MapPauseSelfTest.run())
                    }
                }
                // 2d · stage 2 · 2.2 — `-MapReattachSelfTest` (with `-OpenMap`): the scene detached and attached again draws
                // what it drew (sprites rebuilt from the library).
                if ProcessInfo.processInfo.arguments.contains("-MapReattachSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MapReattachSelfTest.run())
                    }
                }
                // 2d · stage 2 fix-ups — `-MapHookReader YES`: the Map's hooks read on Darwin notifications for a real-event
                // window (MapDebugHooks.swift; replaces the injected scratch reader).
                if UserDefaults.standard.bool(forKey: "MapHookReader") { MapHookReader.shared.install() }
                // 2d · stage 2 · 2.5–2.6 — the new Map's self-tests and bench (NewMapSelfTest.swift; with `-OpenMap`).
                for (arg, wait) in [("-NewMapGapSelfTest", 4.0), ("-NewMapRestSelfTest", 4.0), ("-MapFlipSelfTest", 4.0), ("-NewMapBench", 6.0),
                                  ("-MapCardHoverSelfTest", 4.0), ("-MapWellsSelfTest", 4.0), ("-MapRevealSelfTest", 4.0),
                                  ("-NewMapGroundStills", 6.0), ("-MapRingsSelfTest", 4.0), ("-MapCardMorphSelfTest", 4.0),
                                  ("-MapHapticsSelfTest", 4.0), ("-MapMorphCadenceSelfTest", 4.0), ("-BandLookProbe", 1.0),
                                  ("-MapBubbleLiveSelfTest", 4.0), ("-MapLookFallbackSelfTest", 4.0),
                                  ("-MapLookPickSelfTest", 4.0), ("-MapA11ySelfTest", 4.0), ("-MapA11ySpike", 4.0),
                                  ("-MapKeysSelfTest", 4.0), ("-MapA11yLookSelfTest", 4.0),
                                  ("-MapPillBlurSelfTest", 4.0), ("-MapAliasSweep", 4.0),
                                  ("-MapCardPictureSelfTest", 4.0), ("-MapGlassTiltSelfTest", 4.0),
                                  ("-MapPhoneStepsSelfTest", 4.0), ("-MapPresentedStampSelfTest", 4.0),
                                  ("-MapRecencyTintSelfTest", 4.0)]
                    where ProcessInfo.processInfo.arguments.contains(arg) {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                        let lookKeys = MapLookKeysSnapshot()   // 2d · tests · t.1 (review L9) — T's look values survive any of these
                        defer {
                            let back = lookKeys.restore()
                            if !back.isEmpty { NSLog("[SelfTestLookKeys] restored %@", back.joined(separator: ",")) }
                        }
                        switch arg {
                        case "-NewMapGapSelfTest": NSLog("%@", await MapNewMapSelfTest.runGaps())
                        case "-NewMapRestSelfTest": NSLog("%@", await MapNewMapSelfTest.runRest())
                        case "-MapFlipSelfTest": NSLog("%@", await MapNewMapSelfTest.runFlip())
                        case "-MapCardHoverSelfTest": NSLog("%@", await MapNewMapSelfTest.runCardHover())   // 2d · stage 2 fix-ups
                        case "-MapWellsSelfTest": NSLog("%@", await MapWellsSelfTest.run())   // 2d · stage 3 · 3.0
                        case "-MapRevealSelfTest": NSLog("%@", await MapRevealSelfTest.run())   // 2d · stage 3 · 3.2
                        case "-MapRingsSelfTest": NSLog("%@", await MapRingsSelfTest.run())   // 2d · stage 4 · 4.0
                        case "-MapCardMorphSelfTest": NSLog("%@", await MapCardMorphSelfTest.run())   // 2d · stage 4 · 4.4
                        case "-MapHapticsSelfTest": NSLog("%@", await MapHapticsSelfTest.run())   // 2d · stage 4 · 4.5
                        case "-MapBubbleLiveSelfTest": NSLog("%@", await MapBubbleLiveSelfTest.run())   // 2d · stage 4 · 4.6f
                        case "-MapLookFallbackSelfTest": NSLog("%@", await MapLookFallbackSelfTest.run())   // 2d · stage 5 · 5.5
                        case "-MapLookPickSelfTest": NSLog("%@", await MapLookFallbackSelfTest.runPick())   // 2d · stage 5 · 5.7g
                        case "-MapA11ySelfTest": NSLog("%@", await MapA11ySelfTest.run())   // 2d · stage 6 · 6.0–6.1
                        case "-MapA11yLookSelfTest": NSLog("%@", await MapA11yLookSelfTest.run())   // 2d · stage 6 · 6.3
                        case "-MapPillBlurSelfTest": NSLog("%@", await MapPillBlurSelfTest.run())   // 2d · amend k · k.3
                        case "-MapAliasSweep": NSLog("%@", await MapAliasSweep.run())   // 2d · amend k · k.4
                        case "-MapCardPictureSelfTest": NSLog("%@", await MapCardPictureSelfTest.run())   // 2d · amend k · k.5
                        case "-MapGlassTiltSelfTest": NSLog("%@", await MapGlassTiltSelfTest.run())   // 2d · stage 7 · 7.1
                        case "-MapPhoneStepsSelfTest": NSLog("%@", await MapPhoneStepsSelfTest.run())   // 2d · stage 7 · 7.2
                        case "-MapPresentedStampSelfTest": NSLog("%@", await MapPresentedStampSelfTest.run())   // 2d · stage 7 · 7.6
                        case "-MapRecencyTintSelfTest": NSLog("%@", await MapRecencyTintSelfTest.run())   // 2d · stage 8 · 8.9 (P7)
                        #if targetEnvironment(macCatalyst)
                        case "-MapMorphCadenceSelfTest": NSLog("%@", await MapMorphCadenceSelfTest.run())   // 2d · stage 4 · 4.6a
                        case "-BandLookProbe": NSLog("%@", BandLookProbe.run())   // 2d · stage 4 · 4.6e
                        case "-MapA11ySpike": NSLog("%@", await MapA11ySpike.run())   // 2d · stage 6 · 6.0 — the bridge spike
                        case "-MapKeysSelfTest": NSLog("%@", await MapKeysSelfTest.run())   // 2d · stage 6 · 6.2 — the Mac keys
                        #endif
                        case "-NewMapGroundStills":   // 2d · stage 3 · 3.7b — the ground cut's before / after
                            _ = await MapNewMapSelfTest.runGroundStills(name: UserDefaults.standard.string(forKey: "NewMapGroundStills") ?? "ground")
                        default: _ = await MapNewMapSelfTest.runBench()
                        }
                    }
                }
                #if targetEnvironment(macCatalyst)
                // Mac fix-up X1 — `-MapPinchReplaySelfTest`: magnify events replayed through the real pinch recogniser.
                if ProcessInfo.processInfo.arguments.contains("-MapPinchReplaySelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        NSLog("%@", await MapPinchReplaySelfTest.run())
                    }
                }
                // 2d · stage 4 · 4.2 — `-MapSelectionSelfTest` (with `-OpenMap`): Cards' selection model on the Map (New: the
                // rows; Today: the split's controls). MapSelect.swift.
                if ProcessInfo.processInfo.arguments.contains("-MapSelectionSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MapSelectionSelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Mac fix-up X7 — `-CaptureClickSelfTest`: a new entry's Done, clicked for real.
                if ProcessInfo.processInfo.arguments.contains("-CaptureClickSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        NSLog("%@", await CaptureClickSelfTest.run(store: store, router: router))
                    }
                }
                // Mac fix-up X2 — `-MapHoverStillsSelfTest`: hover ring + tag measured and shot at three zooms.
                if ProcessInfo.processInfo.arguments.contains("-MapHoverStillsSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        NSLog("%@", await MapHoverStillsSelfTest.run(look: UserDefaults.standard.string(forKey: "appearance.override") ?? "light"))
                    }
                }
                // 2d · 1.11 — `-MapModelSelfTest`: the MapModel alone, off the live Map (step timing at the library's size
                // and at 5,235, replay equal, hit-test table, projection round trip).
                if ProcessInfo.processInfo.arguments.contains("-MapModelSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        NSLog("%@", await MapModelSelfTest.run())
                    }
                }
                #endif
                // Mac batch C4 — `-ShowDropHighlight`: the drop highlight, for its still.
                if ProcessInfo.processInfo.arguments.contains("-ShowDropHighlight") { dropTargeted = true }
                #if DEBUG
                // E fix-up 6 (M2) — `-UITestDropFile <path>`: the file as a drop (a new entry), then opened (the iPhone
                // Simulator's stills of the shared video player).
                if let path = UserDefaults.standard.string(forKey: "UITestDropFile") {
                    Task { @MainActor in
                        for _ in 0..<40 where store.nodes.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                        guard let p = NSItemProvider(contentsOf: URL(fileURLWithPath: path)) else { return }
                        if let id = await store.importDrop([p]).first {
                            try? await Task.sleep(nanoseconds: 800_000_000)
                            router.pendingNodeNavigationID = id
                        }
                    }
                }
                // Amend 12-28j — `-ItemCopySelfTest`: an item copied between entries arrives as the same item (+ the repair).
                if ProcessInfo.processInfo.arguments.contains("-ItemCopySelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        let lines = await ItemCopySelfTest.run(store: store).components(separatedBy: "\n")
                        for l in lines.dropFirst() { NSLog("%@", l) }
                        NSLog("%@", lines.first ?? "[ItemCopySelfTest] FAIL — no result")
                    }
                }
                #endif
                // E fix-up 5 (L3) — `-ForceDropHighlightAfter <s>`: the highlight turned on with no drag (the stuck state),
                // after <s> s, so the watchdog's recovery can be watched.
                if let after = UserDefaults.standard.string(forKey: "ForceDropHighlightAfter").flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) { NSLog("[DropWatch] forced on"); dropTargeted = true }
                }
                // Mac batch C3 — `-FocusNoteEditor <s>`: focus the first note editor on screen after <s> s (inline-bar stills).
                if let after = UserDefaults.standard.string(forKey: "FocusNoteEditor").flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                        func walk(_ v: UIView) -> RichTextUIView? {
                            if let t = v as? RichTextUIView, !(t.text ?? "").isEmpty { return t }
                            for s in v.subviews { if let r = walk(s) { return r } }
                            return nil
                        }
                        let tv = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).lazy.compactMap(walk).first
                        tv?.becomeFirstResponder()
                        tv?.selectedRange = NSRange(location: 0, length: min(5, (tv?.text as NSString?)?.length ?? 0))
                    }
                }
                // Mac batch C5 — `-EntryMenuSelfTest`: the entry menu's actions, the orb menu, delete-after-edit.
                if ProcessInfo.processInfo.arguments.contains("-EntryMenuSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<160 where !router.mapSettled { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        NSLog("%@", await EntryMenuSelfTest.run(store: store, router: router))
                    }
                }
                // Mac batch C3 — `-EditorRoundTripSelfTest`: every Format command → save → disk → re-open.
                if ProcessInfo.processInfo.arguments.contains("-EditorRoundTripSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await EditorRoundTripSelfTest.run(store: store, router: router))
                    }
                }
                // Mac D0.10 — `-BoldMarkupSelfTest`: bold/italic written as CommonMark spans.
                if ProcessInfo.processInfo.arguments.contains("-BoldMarkupSelfTest") {
                    Task { @MainActor in NSLog("%@", BoldMarkupSelfTest.run()) }
                }
                // Mac D0.8 — `-EmptyLineListSelfTest`: list commands on an empty line.
                if ProcessInfo.processInfo.arguments.contains("-EmptyLineListSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await EmptyLineListSelfTest.run(store: store, router: router))
                    }
                }
                // Mac fix-up X8 — `-NoteWeightSelfTest`: regular note weight; B and Body on bold.
                if ProcessInfo.processInfo.arguments.contains("-NoteWeightSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await NoteWeightSelfTest.run(store: store, router: router))
                    }
                }
                #if targetEnvironment(macCatalyst)
                // Mac batch C6 — `-MacWindowFrameTest set|check`: set the main window's frame (then quit), or log it at
                // the next launch (the harness compares).
                if let mode = UserDefaults.standard.string(forKey: "MacWindowFrameTest") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                        if mode == "set", let cls = NSClassFromString("NSApplication") as? NSObject.Type,
                           let app = cls.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject,
                           let win = (app.value(forKey: "windows") as? [NSObject])?.first(where: { ($0.value(forKey: "visible") as? NSNumber)?.boolValue == true }) {
                            typealias SetFrame = @convention(c) (AnyObject, Selector, CGRect, Bool) -> Void
                            let sel = NSSelectorFromString("setFrame:display:")
                            unsafeBitCast(win.method(for: sel), to: SetFrame.self)(win, sel, CGRect(x: 160, y: 140, width: 1180, height: 760), true)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NSLog("[MacWindowFrameTest] %@ frame=%@", mode, RunningOnMac.mainWindowFrame.map { NSCoder.string(for: $0) } ?? "nil")
                        }
                    }
                }
                // Mac batch C1 — `-MacMenuSelfTest`: the real menu bar, fired item by item, once the library is up.
                if ProcessInfo.processInfo.arguments.contains("-MacMenuSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacMenuSelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2c · 1.3 speed — `-AppCommandDeliverySelfTest`: every command 25×, mixed, counted at the handlers.
                if ProcessInfo.processInfo.arguments.contains("-AppCommandDeliverySelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await AppCommandDeliverySelfTest.run(store: store, router: router))
                    }
                }
                // Mac D fix-up B1 — `-MacSettingsSelfTest`: Settings opened and closed 50× in a row.
                if ProcessInfo.processInfo.arguments.contains("-MacSettingsSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacSettingsSelfTest.run(store: store, router: router))
                    }
                }
                // Mac D fix-up B2 — `-MacWebKeySelfTest`: a dummy Brave key through Settings, the Keychain and the search route.
                if ProcessInfo.processInfo.arguments.contains("-MacWebKeySelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacWebKeySelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2b · step 5 — `-Sweep2bFixupSelfTest`: the verifier's Mac findings 3 (tick pacer) and 6 (⌘O vs close).
                if ProcessInfo.processInfo.arguments.contains("-Sweep2bFixupSelfTest") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        NSLog("%@", await Sweep2bFixupSelfTest.run())
                    }
                }
                // Sweep 2c · step 2 — `-Sweep2cStep2SelfTest`: T's 2b-check findings, the headless half (2.1–2.12).
                if ProcessInfo.processInfo.arguments.contains("-Sweep2cStep2SelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await Sweep2cStep2SelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Sweep 2c · step 3 — `-Sweep2cStep3SelfTest`: names on the way out (3.1), merge items (3.3), the hero (3.4).
                if ProcessInfo.processInfo.arguments.contains("-Sweep2cStep3SelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await Sweep2cStep3SelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Sweep 2c · 5.2 amend e — `-GoodFlowMappingStills`: the mapping stills (today / A / B / C), Sample Library only.
                if ProcessInfo.processInfo.arguments.contains("-GoodFlowMappingStills") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await GoodFlowMappingStills.run(store: store))
                    }
                }
                // Mac D fix-up — `-MacFixupSelfTest`: the fix-up's layout items (B4–F5) in the running app.
                if ProcessInfo.processInfo.arguments.contains("-MacFixupSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacFixupSelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Mac batch E — `-MacBatchESelfTest`: the v3 layout (E2–E5) and collection colours (E6).
                if ProcessInfo.processInfo.arguments.contains("-MacBatchESelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacBatchESelfTest.run(store: store, router: router))
                    }
                }
                MacClickTrace.start()   // E fix-up 3 — DEBUG `-MacClickTrace`
                // Mac E fix-up — `-MacClickSelfTest`: every toolbar item pressed with a real (AppKit) click.
                if ProcessInfo.processInfo.arguments.contains("-MacClickSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacClickSelfTest.run(store: store, router: router))
                    }
                }
                // Mac E fix-up G2 — `-MacResizeSelfTest`: scripted panel-edge drags, per-step layout time.
                if ProcessInfo.processInfo.arguments.contains("-MacResizeSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacResizeSelfTest.run(store: store, router: router))
                    }
                }
                // Mac E fix-up G3 — `-MacZoomFitSelfTest` (with `-OpenMap`): ⌘0 on the Map, rest after it, view scoping.
                if ProcessInfo.processInfo.arguments.contains("-MacZoomFitSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacZoomFitSelfTest.run(store: store, router: router))
                    }
                }
                // Mac E fix-up G4 — `-MacCardSizeSelfTest` (with `-OpenMap`): the orb's preview card at three widths.
                if ProcessInfo.processInfo.arguments.contains("-MacCardSizeSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacCardSizeSelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2b · 2.2 — `-MacCardsSpikeSelfTest` (with `-MacCardsCollection A|B [-MacCardsResize …]`): the spike's arms.
                if ProcessInfo.processInfo.arguments.contains("-MacCardsSpikeSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacCardsSpikeSelfTest.run(store: store, router: router))
                    }
                }
                // Sweep 2c · 1.3 — `-MacCollectionSelfTest`: Cards on the shared collection view (MacEntryCollection).
                if ProcessInfo.processInfo.arguments.contains("-MacCollectionSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacCollectionSelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Amend a (library presence run) — `-BlobDialsSelfTest`: the Lab paste's four forms and their precedence.
                if ProcessInfo.processInfo.arguments.contains("-BlobDialsSelfTest") { NSLog("%@", BlobLookDials.selfTest()) }
                // Library presence — `-MacCardPresenceSelfTest`: no photo card's picture area is empty in a collection / journal.
                if ProcessInfo.processInfo.arguments.contains("-MacCardPresenceSelfTest") {
                    Task { @MainActor in NSLog("%@", await MacCardPresenceSelfTest.run(store: store, router: router)) }
                }
                // Sweep 2c · 1.4 — `-MacSelectionSelfTest`: the selection proof table's rows, headless (MacSelectionSelfTest).
                if ProcessInfo.processInfo.arguments.contains("-MacSelectionSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacSelectionSelfTest.run(store: store, router: router, selection: selection))
                    }
                }
                // Mac E fix-up G5/G6 — `-MacChatsPanelSelfTest`: chats in the Librarian panel, hideable home sections.
                if ProcessInfo.processInfo.arguments.contains("-MacChatsPanelSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacChatsPanelSelfTest.run(store: store, router: router))
                    }
                }
                // Mac batch D — `-MacLayoutSelfTest`: the toolbar, sidebar and Librarian column.
                if ProcessInfo.processInfo.arguments.contains("-MacLayoutSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacLayoutSelfTest.run(store: store, router: router))
                    }
                }
                // Mac D0.11 — `-MacSheetsSelfTest` (with `-OpenMap -OpenAppearancePanel -ProLocked YES`): popovers + closes.
                if ProcessInfo.processInfo.arguments.contains("-MacSheetsSelfTest") {
                    Task { @MainActor in
                        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        NSLog("%@", await MacSheetsSelfTest.run(store: store, router: router))
                    }
                }
                #endif
                RunningOnMac.forceOrientationIfAsked()   // C7 — iPad four-orientation stills
                if ProcessInfo.processInfo.arguments.contains("-MacReport") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { RunningOnMac.report() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { RunningOnMac.report() }
                }
                // Brief AS — `-OpenMap` lands on the canvas (Map) for headless verification.
                if ProcessInfo.processInfo.arguments.contains("-OpenMap"),
                   router.entryMode != .canvas { router.entryMode = .canvas }
                // CH ruling 5 — `-OpenChatsList` opens the chats list so the off-pillar smoke test can drive rename /
                // delete headlessly. Part H: the Librarian panel's All chats (the Chats sheet is gone).
                if ProcessInfo.processInfo.arguments.contains("-OpenChatsList") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { router.requestChatPanel(.history) }
                }
                // `-OpenDashboard` — land on the Dashboard ROOT (not Recents) so the
                // sample-library strip (Brief T) is screenshot-reachable headlessly.
                if ProcessInfo.processInfo.arguments.contains("-OpenDashboard"),
                   router.entryMode != .dashboard { router.entryMode = .dashboard }
                // ws-fluted-glass still harness — `-OpenFirstGradientEntry` pushes the detail of
                // the first gradient-only (no cover image) entry, so the entry hero is reachable
                // headlessly. Waits for the corpus to load.
                // live-28 (5) — `-OpenEntryTitled <title>`: push that entry's detail (the Sample Library attribute stills).
                if let title = UserDefaults.standard.string(forKey: "OpenEntryTitled"), !title.isEmpty {
                    Task { @MainActor in
                        // Sweep 2c · 2.12 — up to 60 s (was 10): a fresh Debug install on the Simulator seeds the Sample
                        // Library slower than that, and the UI test's entry never opened.
                        for _ in 0..<240 where !store.nodes.contains(where: { $0.title == title }) {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        // live-29 (4) — three "Sid" and two "Linda" entries share a title; the one with attributes is
                        // the one these stills are about (live-28's sheet opened a field-less "Sid" and read it as broken).
                        let titled = store.nodes.filter { $0.title == title }
                        if let node = titled.first(where: { $0.items.contains { $0.type == .field } }) ?? titled.first {
                            router.pendingNodeNavigationID = node.id
                        }
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-OpenFirstGradientEntry") {
                    Task { @MainActor in
                        for _ in 0..<40 where store.nodes.isEmpty {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        }
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if let node = store.nodes.first(where: { $0.coverImageRelativePath == nil }) {
                            router.pendingNodeNavigationID = node.id
                        }
                    }
                }
                // Brief CD acceptance tests — `-EntryQuikCapture` is the EXACT production
                // Quick Capture entry: it sets `entryMode = .quikCapture`, the same line the
                // `airpad://quikcapture` deep-link handler runs (AirPadApp.onOpenURL). NOT a
                // seeded screen — QuikCaptureView's own `.task` creates the real capture node,
                // and Done runs the real path. Lets an XCUITest drive the real Quick Capture flow.
                if ProcessInfo.processInfo.arguments.contains("-EntryQuikCapture"),
                   router.entryMode != .quikCapture { router.entryMode = .quikCapture }
                // Brief CD diag/test — `-RealCapturePlus` runs the REAL "+" capture ACTION (the exact
                // calls CanvasChrome's captureTriggerButton makes: createCaptureNode → router handoff →
                // push NodeDetailView in capture mode), then STOPS. No seeded node content, no seeded
                // proposal — the XCUITest types into the REAL note editor from here, so the whole
                // pipeline (editor → scheduleCaptureLiveCommit → updateTextItem → scheduleEnrichment →
                // gate → processNodeWithAI → recordProposal → ghost) runs for real. (On the empty-corpus
                // canvas the "+" chrome is awkward to hit by coordinate; the ACTION is identical.)
                if ProcessInfo.processInfo.arguments.contains("-RealCapturePlus") {
                    Task { @MainActor in
                        // CH-B — act once the library is in memory, as a person's first tap would: at launch the
                        // initial load REPLACES `store.nodes` wholesale, and a capture node made before it lands
                        // came back with no note (no `noteEditor` on the Simulator; T's device was fine).
                        for _ in 0..<40 where store.nodes.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard let node = await store.createCaptureNode() else { return }
                        router.isCapturing = true
                        router.captureNodeID = node.id
                        router.captureDraftHasText = false
                        router.pendingNodeNavigationID = node.id   // the real "+" handoff → push detail
                        // Auto-focus the note so the XCUITest's typeText lands (createCaptureNode opens
                        // "calm" by design; the test needs the keyboard up to type). Real editor, real pipeline.
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        if let fresh = store.nodes.first(where: { $0.id == node.id }),
                           let textID = fresh.items.first(where: { $0.type == .text })?.id {
                            store.pendingAutoFocusItemID = textID
                        }
                        // Brief CD — REPRODUCE THE DEVICE BUG: the detail-exit handler clears
                        // router.isCapturing during the "+"→push on device. Clear it here too, so the
                        // XCUITest composes with cap=0 — and the ghost must STILL appear via the robust
                        // `isComposing` signal. (`-RealCapturePlusKeepFlag` skips this for the old path.)
                        if !ProcessInfo.processInfo.arguments.contains("-RealCapturePlusKeepFlag") {
                            router.isCapturing = false
                            router.captureNodeID = nil
                        }
                    }
                }
            }
            #endif
            macDesktop {
                #if targetEnvironment(macCatalyst)
                if MacKeptPlaces.on {
                    // Sweep 2c · 1.3 speed — Today and Recents are kept built and only shown / hidden (MacKeptPlaces).
                    MacPlaceHost {
                        switch router.entryMode {
                        case .dashboard, .recents:
                            EmptyView()
                        case .quikCapture:
                            QuikCaptureView()
                        case .canvas:
                            CanvasChrome(scope: .corpus)
                        case .collectionCanvas(let id):
                            CollectionView(collectionID: id)
                        case .sampleCanvas:
                            CanvasChrome(scope: .nodeIDs(store.sampleNodeIDs))
                        }
                    }
                } else {
                    placeSwitch
                }
                #else
                placeSwitch
                #endif
            }
            // live-23 (1) — "dim content behind" (T's tuning: light 10%, dark 20%): black over the content (not the
            // panel), scaled by how far the Librarian is up, so the peek dims nothing.
            .overlay {
                let dim = LibrarianSurfaceSpec.dimAmount(dark: colorScheme == .dark) * Double(panelState.progress.peekProgress)
                if dim > 0 { Color.black.opacity(dim).ignoresSafeArea().allowsHitTesting(false) }
            }
            #if DEBUG
            // Brief CA — headless screenshot harness for the model pill; renders on top of everything.
            if ProcessInfo.processInfo.arguments.contains("-PillGallery") {
                PillGalleryView()
            }
            // live-23 — the card showcase: every synthetic case as the real card faces, for the contact sheets.
            if ProcessInfo.processInfo.arguments.contains("-CardShowcase") {
                CardShowcaseGallery()
            }
            // Brief CD1 — ghost-suggestion look options (opacity × font × light/dark + shimmer).
            if ProcessInfo.processInfo.arguments.contains("-GhostGallery") {
                GhostGalleryView()
            }
            // A3 — `-StoreProbe`: the live store's shape for an XCUITest (which can read the disk but not memory):
            // node count, unique-id count, and each node's id + committed title. Invisible, never hit-testable.
            if ProcessInfo.processInfo.arguments.contains("-StoreProbe") {
                let ids = store.nodes.map(\.id)
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("storeProbe")
                    .accessibilityLabel("nodes=\(ids.count) unique=\(Set(ids).count)")
                    .accessibilityValue(store.nodes.map { "\($0.id)=\($0.title)" }.joined(separator: "\n"))
                    .allowsHitTesting(false)
            }
            // Mac batch C1 — `-RouterProbe`: what the menu / key commands changed, for the iPad key-command UI test.
            if ProcessInfo.processInfo.arguments.contains("-RouterProbe") {
                let mode: String = {
                    switch router.entryMode {
                    case .dashboard: return "dashboard"
                    case .recents: return "recents"
                    case .canvas: return "canvas"
                    case .quikCapture: return "quikCapture"
                    case .collectionCanvas: return "collection"
                    case .sampleCanvas: return "sample"
                    }
                }()
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("routerProbe")
                    .accessibilityLabel("routerProbe")
                    .accessibilityValue("mode=\(mode) view=\(store.filterState(for: .corpus).viewMode.rawValue) depth=\(store.detailViewDepth) peek=\(router.librarianAtPeek ? 1 : 0) capturing=\(router.isCapturing ? 1 : 0) back=\(router.canGoBack ? 1 : 0) forward=\(router.canGoForward ? 1 : 0) settings=\(router.showSettings ? 1 : 0) newCollection=\(router.showNewCollection ? 1 : 0) editor=\(ActiveRichTextEditor.shared.state == nil ? 0 : 1) bold=\(ActiveRichTextEditor.shared.state?.isBold == true ? 1 : 0) heading=\(ActiveRichTextEditor.shared.state?.currentHeadingLevel?.rawValue ?? 0) bullet=\(ActiveRichTextEditor.shared.state?.isBulletList == true ? 1 : 0) checklist=\(ActiveRichTextEditor.shared.state?.isChecklist == true ? 1 : 0) inlineBarMode=\(ActiveRichTextEditor.usesInlineBar ? 1 : 0)")
                    .allowsHitTesting(false)
            }
            // live-11 (2) — `-PasteProbe`: main-thread stalls + paste → naming → ghost times for a long paste.
            if PasteProbe.enabled { PasteProbeView() }
            #endif
        }
        // 1.0r S0 — the read-only banner on every screen, and the message for a refused capture or save.
        // Below the top chrome row (back / title / sort sit in the first ~56 pt), and taps pass through to it.
        .overlay(alignment: .top) {
            if store.libraryIsNewerFormat { NewerLibraryBanner().padding(.top, 56).allowsHitTesting(false) }
        }
        // Mac batch C3 — the note editor's formatting bar on a Mac / an iPad with a keyboard, inline under the top
        // chrome row (the iPhone's rides on the keyboard).
        .overlay(alignment: .top) {
            if let editor = ActiveRichTextEditor.shared.state {
                RichTextInlineBar(state: editor)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ActiveRichTextEditor.shared.barFrame = $0 }
                    .padding(.top, 58)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: ActiveRichTextEditor.shared.state != nil)
        // Mac batch C4 — drop onto the window: new entries through the share import, or — with an entry open — added to
        // that entry. (A drop on the open note's text lands at the drop point: the editor takes it.)
        .onDrop(of: [.item], isTargeted: $dropTargeted) { providers in
            guard router.entryMode != .quikCapture else { return false }
            #if targetEnvironment(macCatalyst)
            if MacAttachmentOut.outgoingDrag != nil { return false }   // sweep 2c · 3.1 — our own attachment, dragged out
            #endif
            let target = store.isInDetailView ? router.openEntryID : nil
            #if targetEnvironment(macCatalyst)
            if let target {   // sweep 1 · N5 — anywhere in an open entry: sorted like a drop on the entry itself
                MacEntryDrop.perform(providers, .at(index: .max), nodeID: target, store: store, undoManager: undoManager)
                return true
            }
            #endif
            Task { await store.importDrop(providers, appendTo: target) }
            return true
        }
        #if targetEnvironment(macCatalyst)
        .overlay { MacDropNoteView() }   // sweep 1 · N5 — what a drop added where, with Undo
        #endif
        #if DEBUG
        .overlay { if BlobParityRig.requested { BlobParityRig() } }   // blob pilot — old | new, the looks guard's rig
        .task { if BlobLabExport.requested { await BlobLabExport.run(store: store) } }   // blob pilot — the Lab's app stills
        #endif
        // Part E (ruling 10) — saved chats lose their copies of entries now Private or deleted: at launch, and on each change.
        // ★ Fix-up 3 (item 2.1) — was inside the `#if DEBUG` block above since Part E, so TestFlight never swept saved chats.
        .task { await ChatCopies.sweepAll(router.chatStore, store: store, except: router.chat.id) }
        .onReceive(NotificationCenter.default.publisher(for: ChatCopies.changed)) { _ in
            Task { await ChatCopies.sweepAll(router.chatStore, store: store, except: router.chat.id) }
        }
        #if targetEnvironment(macCatalyst)
        // E fix-up 5 (L3) — T saw a blue outline round the whole window "appearing unpredictably": this highlight is
        // the only whole-window blue outline in the app, and SwiftUI's `isTargeted` can stay true after a drag that
        // entered the window ends elsewhere (dropped into the note editor, or left the window). A drag needs a held
        // mouse button: while the highlight is up, no button held for two checks in a row clears it.
        .onChange(of: dropTargeted) { _, on in
            if on { MacEntryDragState.shared.began() }   // E fix-up 6 (M6) — the open entry's gaps open up
            if on, !ProcessInfo.processInfo.arguments.contains("-ShowDropHighlight") { DropHighlightWatchdog.watch { dropTargeted = false } }
        }
        #endif
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.06)))
                    .padding(4)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("dropHighlight")
            }
        }
        .alert(LibraryFormatGuard.message, isPresented: Binding(
            get: { store.newerFormatNotice }, set: { store.newerFormatNotice = $0 })) {
            Button("OK", role: .cancel) {}
        }
        // Mac batch C1 — File › New Collection and Settings… (menu bar / key commands).
        .appSheet(isPresented: $routerBinding.showNewCollection) {
            CollectionCreationSheet { _ in }
                .environment(store)
        }
        .appSheet(isPresented: $routerBinding.showSettings) {
            SettingsView()
                .environment(store)
                .environment(router)
                .environment(selection)
                .environment(quarantineStore)
        }
        .onAppCommand("ContentView") { perform($0) }
        #if DEBUG
        .modifier(LegacyCommandProbeModifier())   // `-AppCommandDeliverySelfTest`'s control only; inert otherwise
        #endif
        // E fix-up G5 (Mac) + Part H (iPhone) — no Chats sheet: a request for the chats brings the Librarian up (the Mac's
        // column; the iPhone's panel at the top position), and the Librarian shows All chats or the chat.
        .onChange(of: router.chatPanelRequest) { _, request in
            guard request != nil else { return }
            #if targetEnvironment(macCatalyst)
            MacLayout.shared.closeSettings()
            MacLayout.shared.librarianOpen = true
            router.librarianAtPeek = false
            #else
            raiseLibrarianForChats()
            #endif
        }
        // Mac batch C5 — an entry's right-click menu, wherever it was shown.
        .onEntryActionRequest("ContentView") { perform($0, on: $1) }
        .appSheet(item: Binding(get: { router.exportEntryID.map(ExportTarget.init) }, set: { router.exportEntryID = $0?.id })) { t in
            EntryExportSheet(nodeID: t.id)
                .environment(store)
                .environment(router)
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(
            get: { router.deleteEntryID != nil }, set: { if !$0 { router.deleteEntryID = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let id = router.deleteEntryID else { return }
                router.deleteEntryID = nil
                if store.isInDetailView, router.openEntryID == id { router.perform(.back) }
                Task { await store.deleteNode(id: id) }
            }
            Button("Cancel", role: .cancel) { router.deleteEntryID = nil }
        } message: {
            Text("This will permanently delete the entry and all its items. Can't be undone.")
        }
        // In-layout FloatingPanel — the Librarian's structural home. Mounted
        // once at ContentView root and never torn down across entry-mode
        // switches. Step C below moves it to `.tip` / `.hidden` per mode.
        // Move 1 ships dummy content; Move 2 swaps `LibrarianSurface` in.
        .floatingPanel { proxy in
            // Env objects don't cross FloatingPanel's UIHostingController
            // mount automatically, so we inject the four the surface
            // needs explicitly. `hostScope` drives the Librarian's
            // first-appear scope seed; we collapse the four entry modes
            // to corpus/collection so the surface sees a clean slice.
            // Mac batch D3 — on the Mac the Librarian is a column (`MacDesktopFrame`); the panel stays mounted, empty.
            (RunningOnMac.isMac ? nil : LibrarianSurface(
                hostScope: hostScope(for: router.entryMode),
                panelModel: panelState,
                proxy: proxy
            ))
                .environment(store)
                .environment(router)
                .environment(selection)
                .environment(quarantineStore)
                .onAppear {
                    panelState.controller = proxy.controller
                    proxy.controller.delegate = panelState
                    // FloatingPanel always draws its own grabber on the
                    // surface (`SurfaceView.grabberHandle`); the
                    // Librarian draws a styled SwiftUI Capsule in its
                    // expanded header. Hide the library's so we ship a
                    // single grabber owner (Step E carry-forward; the
                    // probe's doubled-pill artifact was the two
                    // stacking).
                    proxy.controller.surfaceView.grabberHandle.isHidden = true
                    // Clear FloatingPanel's default opaque SurfaceView fill
                    // so the Librarian's `.regularMaterial` rectangle has
                    // the canvas behind it to blur. Both layers need to go
                    // clear: `appearance.backgroundColor` paints the
                    // containerView, `backgroundColor` is the UIView itself.
                    proxy.controller.surfaceView.appearance.backgroundColor = .clear
                    proxy.controller.surfaceView.backgroundColor = .clear
                    // ws-dark-light-mode — remove FloatingPanel's default
                    // surface drop-shadow (`SurfaceAppearance.shadows =
                    // [Shadow()]`). It's invisible on the #1A1A1A dark ground
                    // but reads as a faint line at the surface's top edge on
                    // cream — the hairline above the peek pill. Not
                    // load-bearing (no visible lift in dark).
                    //
                    // ⚠️ Must REPLACE the appearance object, not mutate
                    // `appearance.shadows` in place. `SurfaceAppearance` is a
                    // class, and the `SurfaceView.appearance` didSet — the only
                    // thing that rebuilds the shadow sublayers — fires only on
                    // whole-object assignment. A nested `appearance.shadows =
                    // []` never rebuilds them, and `updateShadow()` (per
                    // layoutSubviews) only configures PRESENT shadows, never
                    // clears an already-drawn one. So reassigning the object is
                    // what actually removes it (measured from SurfaceView.swift;
                    // a prior nested-mutation attempt was a no-op). Durable
                    // across detents: the library never reassigns `appearance`,
                    // and the only other `shadowLayers` rebuild is init-only
                    // (`addSubViews`). Reassigning the SAME object still fires
                    // didSet (Swift runs it on every assignment) and preserves
                    // the `.clear` backgroundColor set above.
                    let clearedAppearance = proxy.controller.surfaceView.appearance
                    clearedAppearance.shadows = []
                    proxy.controller.surfaceView.appearance = clearedAppearance
                    // First-render alignment with the current surface.
                    // SwiftUI's `.onChange` doesn't fire for the initial
                    // value reliably across the panel-mount boundary, so
                    // align here once the controller is wired up. Routes
                    // through the same `librarianSuppressed` SSOT as every
                    // runtime transition (BUG 11).
                    applyLibrarianVisibility(animated: false)
                    #if DEBUG
                    // `-LibrarianDetent tip|half|full` — drives the panel to a
                    // detent for headless real-screen shots of the light panel
                    // (peek/half/full). No-op without the arg.
                    switch UserDefaults.standard.string(forKey: "LibrarianDetent") {
                    case "half": proxy.controller.move(to: .half, animated: false)
                    case "full": proxy.controller.move(to: .full, animated: false)
                    default:     break
                    }
                    #endif
                }
        }
        .floatingPanelLayout(panelLayout)
        // BUG 5 — snappy detent spring. Overrides the library default
        // springResponseTime (0.4, a ~1.6s critically-damped crawl half→full)
        // with a shorter response. Applies to every programmatic move and the
        // drag-release settle; morph-preserving (see LibrarianPanelBehavior).
        .floatingPanelBehavior(LibrarianPanelBehavior())
        // Content tracks each detent's bounds instead of being laid out once
        // at full height and slid down (the .static default). Under .static,
        // the surface stays full-detent-tall and translates for shorter
        // detents, dragging the content's bottom — the Ask input row + end-
        // session footer — off-screen at .half. With .fitToBounds the surface
        // is re-fit per detent (top pinned by the state constraint, bottom
        // pinned to vc.view.bottom), so the pinned bottom row stays visible
        // at every posture. Applied here at configuration time, NOT inside
        // .onAppear: setting `contentMode` after the panel mounts triggers
        // a relayout against the controller's initial state one tick before
        // our `move(to: .tip)` runs, producing a posture flash.
        .floatingPanelContentMode(.fitToBounds)
        // Single existence rule: canvas / collectionCanvas raise the panel
        // to peek; dashboard / recents duck it offscreen. Panel stays
        // mounted across all modes — never torn down. `.hidden` is not in
        // the layout's anchor set, so the duck goes through `hide()` (which
        // routes to a library-default offscreen anchor) — keeping `.tip`
        // as the hard user-facing floor for drag.
        // BUG 11 — single suppression SSOT. Both the entry-mode switch AND
        // capture mode feed `librarianSuppressed`; re-applying visibility on
        // either input change (instead of two independent imperative ducks
        // that a later raise could silently override) is what keeps the peek
        // out of every canvas-COVERING surface — QuikCapture, the ducked entry
        // modes, and capture mode alike. The FloatingPanel is a root-mounted
        // ZStack sibling that's never auto-dismissed, so this is the level
        // where all of those surfaces get suppression.
        .onChange(of: router.entryMode) { _, _ in
            applyLibrarianVisibility(animated: true)
        }
        // Capture mode (Dashboard "+"): the focused blank-node surface ducks the
        // Librarian so the note + capture buttons own the screen — folded into
        // the same SSOT so exit restores per the live surface.
        .onChange(of: router.isCapturing) { _, _ in
            applyLibrarianVisibility(animated: true)
        }
        // 1.1-C fix-up (1) — while the ≡ menu is open the faded Librarian takes no touches (position unchanged).
        .onChange(of: router.slideOutMenuOpen) { _, _ in
            applyLibrarianInteraction()
        }
        // Detail-view coexistence. ContentView's panel visibility is keyed
        // on entryMode, but a node detail is pushed inside the host
        // surface's NavigationStack without changing entryMode — so a
        // detail reached from a ducked host (Recents) would inherit the
        // ducked panel and hide the Librarian. `store.isInDetailView` is
        // a depth-derived computed bool driven by each host's
        // `path.count` observer: it flips false→true only on first-
        // detail-enter (depth 0→1) and true→false only on last-detail-
        // exit (depth 1→0). Stacked transitions (1↔2) don't reach this
        // handler — the Librarian's `openNode` half stays put.
        //
        // Enter-branch is rescue-only: raise only if the panel is
        // actually hidden. Leaves the Librarian's own choreography
        // (`openNode`'s `dropToHalf`) and any user-chosen detent alone.
        // Exit-branch fires at pop-commit (path.count → 0 lands
        // synchronously with `dismiss()` for chevron, at release for
        // swipe), so the duck animates alongside the pop without a
        // separate early-restore signal.
        // live-29 (B2) — a Chat-view citation: the Librarian's own choreography (`openNode`): a full panel drops to half,
        // then the surface pushes the entry's Detail View.
        .onChange(of: router.citedEntryToOpen) { _, id in
            guard let id else { return }
            router.citedEntryToOpen = nil
            if panelState.state == .full { panelState.dropToHalf(animated: true) }
            router.pendingNodeNavigationID = id
        }
        // E fix-up 5 (L1) — watched by a leaf view, not here: `.onChange(of: store.isInDetailView)` in this body made
        // every entry open / close re-run ContentView's whole body (the depth flips on each).
        .background {
            if perfAB("oldwatch") {
                Color.clear.onChange(of: store.isInDetailView) { _, inDetail in detailDepthChanged(inDetail) }
            } else {
                DetailDepthWatcher(store: store) { detailDepthChanged($0) }
            }
        }
        #if DEBUG || DEVSWITCHES
        .background { PerfScreenWatcher(router: router, store: store) }   // perf recorder (P6): which screen, as kinds and counts
        #endif
        // Selection coexistence. When batch selection activates in
        // Map / List view, retract the panel to peek so the bottom
        // BatchActionBar (shifted up by peekDetentHeight + 12 in
        // CanvasChrome) reads as the dominant action. No restore on
        // exit — peek is the correct resting state after a batch action.
        .onChange(of: selection.isActive) { _, isActive in
            // Retract-to-peek is a canvas affordance (the BatchActionBar sits
            // above the peek). Guard on the SSOT so activating selection can
            // never raise the peek in a suppressed surface (BUG 11).
            if isActive && !librarianSuppressed {
                panelState.raiseToPeek(animated: true)
            }
        }
        // Mirror the panel detent onto the router (fix-pass v3 Item 2a)
        // so views without a direct handle on `panelState` can gate
        // themselves on peek vs raised — the "+" capture trigger in
        // CanvasView / VerticalScrollView uses this.
        // live-26 (3d): `initial` — a launch that starts at peek mirrors it too (else the floating buttons stayed hidden
        // until the panel first moved; seen in every -Open* still).
        .onChange(of: panelState.state, initial: true) { _, newState in
            router.librarianAtPeek = (newState == .tip)
            #if targetEnvironment(macCatalyst)
            router.librarianAtPeek = !MacLayout.shared.librarianOpen   // Mac batch D3 — the column, not the panel
            #endif
        }
    }

    /// BUG 11 — single source of truth for whether the Librarian peek must be
    /// ducked for the CURRENT surface. Every canvas-COVERING surface hides it:
    /// capture mode (the Dashboard "+" note editor) and the three ducked entry
    /// modes (dashboard / QuikCapture / recents). Only a plain canvas /
    /// collection-canvas shows the peek. Because the FloatingPanel is a
    /// root-mounted ZStack sibling that's never auto-dismissed, this predicate
    /// — not a scattered set of imperative ducks — is what guarantees the peek
    /// can't persist into a surface that never asked for it.
    private var librarianSuppressed: Bool {
        if router.isCapturing { return true }
        switch router.entryMode {
        case .canvas, .collectionCanvas, .sampleCanvas:
            return false
        case .quikCapture:
            return true
        case .dashboard, .recents:
            // BUG 15 — the dashboard / recents LIST surfaces suppress the peek,
            // but a node DETAIL pushed from them (depth ≥ 1) is a canvas-like
            // surface where the Librarian belongs. Keying suppression on
            // entryMode alone left a detail reached from Recents with a ducked
            // panel and no Librarian at all. Capture mode is caught above, so
            // its detail-like editor stays ducked regardless.
            return !store.isInDetailView
        }
    }

    /// The first detail entered / the last one left (was an `.onChange` in the body; see `DetailDepthWatcher`).
    private func detailDepthChanged(_ inDetail: Bool) {
        if inDetail {
            // Rescue-raise ONLY when the current surface actually wants the
            // Librarian (a canvas / collection-canvas detail). Any suppressed
            // surface — capture mode OR QuikCapture / dashboard / recents —
            // must stay ducked, so gate on the same SSOT (BUG 11). The bare
            // `!isCapturing` guard let a detail-depth flip re-raise the peek
            // over a non-canvas surface.
            if panelState.state == .hidden && !librarianSuppressed {
                // BUG 15 — go through the visibility SSOT, not a bare
                // raiseToPeek: entering .recents both ducked the panel AND
                // disabled its UIKit interaction, so a raise alone would
                // surface a NON-tappable pill. `applyLibrarianVisibility`
                // re-enables interaction and raises (we only reach here when
                // hidden + unsuppressed, so no user detent is overridden).
                applyLibrarianVisibility(animated: true)
            }
        } else {
            // Leaving the detail ends capture mode (Done → Recents and a
            // plain back-out both land here).
            if router.isCapturing {
                router.isCapturing = false
                router.captureNodeID = nil
            }
            restorePanelForEntryMode()
        }
    }

    /// Drive the panel position from `librarianSuppressed`. Called on every
    /// input change (entry mode, capture) and at first-render alignment, so the
    /// position never drifts from the visible surface. Raise-intent callers
    /// (selection retract, detail rescue) stay separate but gate on the same
    /// predicate so they can't override a suppression.
    private func applyLibrarianVisibility(animated: Bool) {
        // BUG 11 dead-zone fix. The position duck can be raced by a concurrent
        // NavigationStack push (warm Map→"+" capture), leaving the panel's UIKit
        // surfaceView physically at peek. `LibrarianSurface`'s opacity gate hides
        // it visually, but the surfaceView (and its pan recognizer) still SWALLOW
        // touches in the bottom band — the QuikCapture / capture toolbar under it
        // needs ~a dozen taps to register. A SwiftUI `.allowsHitTesting(false)`
        // can't reach that UIKit view, so make the whole panel non-interactive at
        // the controller level when suppressed: touches then fall through to the
        // surface below. Instant (not animated), so it can't be raced.
        applyLibrarianInteraction()
        #if targetEnvironment(macCatalyst)
        // Mac batch D3 — the Librarian is the column, never the panel. E fix-up 5 (L1): only once — every entry
        // open / close came through here, and each duck sent resignFirstResponder down the whole responder chain (a
        // first-responder change rebuilds the Mac menu bar) for a panel that was already hidden.
        if panelState.state != .hidden || perfAB("alwaysduck") { panelState.duck(animated: false) }
        panelState.controller?.view.isUserInteractionEnabled = false
        return
        #endif
        if librarianSuppressed {
            panelState.duck(animated: animated)
        } else {
            panelState.raiseToPeek(animated: animated)
        }
    }

    /// Part H — a request for the chats (the Dashboard's bubble, an entry's pinned chat, `-OpenChatsList`): the panel goes
    /// to the top position. As the Librarian command: the Dashboard / Recents put the Librarian away — it lives over the
    /// library — so from there the library comes first, then the panel.
    private func raiseLibrarianForChats() {
        guard !router.isCapturing, router.entryMode != .quikCapture else { return }
        if librarianSuppressed {
            router.entryMode = .canvas
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { panelState.expandToFull(animated: true) }
        } else {
            panelState.expandToFull(animated: true)
        }
    }

    /// The panel's UIKit view takes touches only when the Librarian is up AND the ≡ menu is closed. 1.1-C fix-up (1):
    /// the open menu faded the surface with SwiftUI's `.allowsHitTesting(false)`, which can't reach the panel's
    /// surfaceView (same trap as BUG 11), so the faded surface still swallowed taps on the menu's lower rows (Settings).
    private func applyLibrarianInteraction() {
        panelState.controller?.view.isUserInteractionEnabled = !librarianSuppressed && !router.slideOutMenuOpen
    }

    /// Restore panel visibility for the live surface. Shared by capture-overlay
    /// dismiss and detail-view exit; delegates to the `librarianSuppressed` SSOT.
    private func restorePanelForEntryMode() {
        applyLibrarianVisibility(animated: true)
    }

    // MARK: - Mac batch C1 — menu bar / key commands

    /// The commands ContentView owns. Find also lives in LibrarianSurface (the field), Export in the open entry, Back /
    /// Forward in the mounted NavigationStack.
    private func perform(_ command: AppCommand) {
        let busy = router.isCapturing || router.entryMode == .quikCapture
        switch command {
        case .newEntry:
            guard !busy else { return }
            // The capture "+" (CanvasChrome / Dashboard): a fresh entry, opened with its note.
            Task {
                guard let node = await store.createCaptureNode() else { return }
                CommandEffectProbe.hit("newEntry")
                router.isCapturing = true
                router.captureNodeID = node.id
                router.captureDraftHasText = false
                router.pendingNodeNavigationID = node.id
            }
        case .newCollection:
            guard router.entryMode != .quikCapture else { return }
            CommandEffectProbe.hit("newCollection")
            router.showNewCollection = true
        case .viewMap:   if !busy { showLibraryView(.systemGraph) }
        case .viewList:  if !busy { showLibraryView(.list) }
        case .viewCards: if !busy { showLibraryView(.grid) }
        case .today:
            guard !busy else { return }
            if router.entryMode != .dashboard { router.entryMode = .dashboard }   // on the Dashboard, it pops to its top
        case .settings:
            #if targetEnvironment(macCatalyst)
            MacLayout.shared.openSettings()   // E fix-up 3 (H4) — the right slide-out, not a sheet
            return
            #endif
            router.showSettings = true
        case .librarian:
            #if targetEnvironment(macCatalyst)
            // Mac batch D3 — ⌘L opens / closes the Librarian column, anywhere.
            MacClickTrace.mark("perform.librarian")
            MacLayout.shared.toggleLibrarian(router)
            return
            #endif
            guard !busy else { return }
            if librarianSuppressed {
                // The Dashboard / Recents put the Librarian away; it lives over the library.
                router.entryMode = .canvas
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { panelState.expandToHalf(animated: true) }
            } else if panelState.state == .tip || panelState.state == .hidden {
                panelState.expandToHalf(animated: true)
            } else {
                panelState.raiseToPeek(animated: true)
            }
        case .find:
            #if targetEnvironment(macCatalyst)
            MacLayout.shared.closeSettings()
            MacLayout.shared.librarianOpen = true   // Mac batch D — the search lives in the toolbar; results in the column
            router.librarianAtPeek = false
            return
            #endif
            guard !busy, librarianSuppressed else { return }   // with the Librarian up, LibrarianSurface focuses it
            router.entryMode = .canvas
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !librarianSuppressed { router.perform(.find) } }
        case .closeWindow:
            #if targetEnvironment(macCatalyst)
            // Mac perf audit P5 (real keys: ⌘, then ⌘W closed the window and with it the app) — with Settings open,
            // ⌘W closes Settings, as it does a Settings window in any Mac app; the next ⌘W closes the window.
            if MacLayout.shared.settingsOpen { MacLayout.shared.closeSettings(); return }
            RunningOnMac.closeFrontWindow()   // one window for now; the same as its close button
            #endif
        case .toggleSidebar:
            #if targetEnvironment(macCatalyst)
            MacLayout.shared.sidebarVisible.toggle()
            #endif
        case .analyze:
            CommandEffectProbe.hit("analyze")
            #if targetEnvironment(macCatalyst)
            MacAnalyze.shared.run(store)   // E fix-up 4 (K5) — the Map's Analyze button shows the run
            #else
            store.runCorpusAnalysis(trigger: .manual)
            #endif
        case .togglePrivate:
            CommandEffectProbe.hit("togglePrivate")
            if PrivateEntries.shared.revealed { PrivateEntries.shared.hide() } else { Task { await PrivateEntries.shared.reveal() } }
        case .export, .back, .forward, .zoomIn, .zoomOut, .zoomFit, .editMap, .closePreview,
             .selectEntries, .sortEdited, .sortOldest, .sortTitle, .filter, .quarantine:
            break   // handled by the view on screen (CanvasChrome, NodeListView, …)
        }
    }

    /// Mac batch C5 — the entry menu's actions, the same paths as the open entry's own menu.
    private func perform(_ action: EntryAction, on nodeID: String) {
        switch action {
        case .open:
            if router.entryMode == .quikCapture { return }
            router.pendingNodeNavigationID = nodeID
        case .togglePrivate:
            guard PrivateEntries.shared.available, var updated = store.nodes.first(where: { $0.id == nodeID }) else { return }
            CommandEffectProbe.hit("entry.togglePrivate")
            updated.isPrivate.toggle()
            Task { await store.updateNode(updated) }
        case .export:
            CommandEffectProbe.hit("entry.export")
            router.exportEntryID = nodeID
        case .delete:
            CommandEffectProbe.hit("entry.delete")
            router.deleteEntryID = nodeID
        }
    }

    private struct ExportTarget: Identifiable { let id: String }

    /// View › Map / List / Cards: that view of the library being looked at (a collection stays that collection), with
    /// any open entry closed so the view shows.
    private func showLibraryView(_ mode: ViewMode) {
        let scope: CanvasScope
        switch router.entryMode {
        case .collectionCanvas(let id): scope = .collection(id)
        case .sampleCanvas:             scope = .nodeIDs(store.sampleNodeIDs)
        case .canvas:                   scope = .corpus
        case .dashboard, .recents, .quikCapture:
            scope = .corpus
            router.entryMode = .canvas
        }
        var s = store.filterState(for: scope)
        if s.viewMode != mode {
            s.viewMode = mode
            store.setFilterState(s, for: scope)
        }
        router.requestDismissDetail()
    }

    /// The entry mode's view, built fresh on every switch (iPhone / iPad; the Mac with `-MacPerfAB oldplaces`).
    @ViewBuilder private var placeSwitch: some View {
        switch router.entryMode {
        case .dashboard:
            DashboardView(initialRoute: nil)
        case .recents:
            DashboardView(initialRoute: .recents)
        case .quikCapture:
            QuikCaptureView()
        case .canvas:
            CanvasChrome(scope: .corpus)
        case .collectionCanvas(let id):
            CollectionView(collectionID: id)
        case .sampleCanvas:
            // Brief U — the sample library scoped to its node set. Rendered
            // directly via CanvasChrome (NOT CollectionView) so it never
            // calls markCollectionUsed — the sample must not become a
            // capture's default collection.
            CanvasChrome(scope: .nodeIDs(store.sampleNodeIDs))
        }
    }

    /// Collapse the entry modes to a Librarian scope.
    /// `canvas` and the two ducked modes (dashboard/recents) show
    /// the whole-corpus slice; only an explicit collection canvas
    /// scopes the Librarian to that collection. The Librarian reads
    /// this on first appear in a new host and seeds
    /// `LibrarianState.selectedScope` so search/Ask default to the
    /// slice the user is already looking at.
    /// Mac batch D — the entry-mode content inside the desktop frame (sidebar | content | Librarian); elsewhere as is.
    @ViewBuilder private func macDesktop<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        #if targetEnvironment(macCatalyst)
        MacDesktopFrame(hostScope: hostScope(for: router.entryMode)) { content() }
        #else
        Group { content() }
        #endif
    }

    private func hostScope(for mode: AppRouter.EntryMode) -> CanvasScope {
        switch mode {
        case .collectionCanvas(let id):
            return .collection(id)
        // Brief W2 — scope follows the room: the Librarian opened FROM the sample
        // canvas is scoped to the sample's nodes, so Ask answers from the sample and
        // the scope chip reads "Sample library" (scopeDisplayName arm, Brief U).
        case .sampleCanvas:
            return .nodeIDs(store.sampleNodeIDs)
        case .canvas, .dashboard, .quikCapture, .recents:
            return .corpus
        }
    }
}

/// E fix-up 5 (L1) — observes the detail depth in its own (empty) body, so a change re-runs this leaf, not the view
/// that owns the handler.
private struct DetailDepthWatcher: View {
    let store: CorpusStore
    let changed: (Bool) -> Void
    var body: some View {
        Color.clear.onChange(of: store.isInDetailView) { _, inDetail in changed(inDetail) }
    }
}

#if targetEnvironment(macCatalyst)
/// E fix-up 5 (L3) — clears a drop highlight left on when no drag is in progress (no mouse button held, AppKit's
/// `NSEvent.pressedMouseButtons`, read through the runtime: Catalyst has no drag-in-progress API).
@MainActor enum DropHighlightWatchdog {
    private static var timer: Timer?
    /// E fix-up 6 (M6) — several highlights at once (the window's, an entry item's, a gap's), each cleared by its key.
    private static var clears: [String: @MainActor () -> Void] = [:]
    static func watch(_ key: String = "window", _ clear: @escaping @MainActor () -> Void) {
        clears[key] = clear
        guard timer == nil else { return }
        var idle = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { t in
            MainActor.assumeIsolated {
                let buttons = ((NSClassFromString("NSEvent") as? NSObject.Type)?.value(forKey: "pressedMouseButtons") as? Int) ?? 1
                idle = buttons == 0 ? idle + 1 : 0
                guard idle >= 2 else { return }
                t.invalidate(); timer = nil
                let all = clears; clears = [:]
                NSLog("[DropWatch] no button held: cleared %d", all.count)
                for c in all.values { c() }
            }
        }
    }
}
#endif

#if PANBENCH && targetEnvironment(macCatalyst)
/// Sweep 1 · 1.4 (sheet C) — the view / place switches driven from inside the app, the way the toolbar's view switch and
/// the sidebar make them (no real events: for profiling where a switch's main-thread time goes, e.g. while the screen is
/// locked; the real-click run, `switch.steps`, is the measure). Writes `Library/Caches/switch-bench.tsv` (steps.py's
/// `<label>\t<verb>\t<wall ms>` lines) when done; the harness then saves the recording.
@MainActor enum MacSwitchBench {
    static func run(rounds: Int, store: CorpusStore, router: AppRouter) async {
        for _ in 0..<120 where store.nodes.count < 10 { try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        var out = ""
        func step(_ label: String, _ wait: Double, _ change: () -> Void) async {
            out += "\(label)\tclick\t\(Int(Date().timeIntervalSince1970 * 1000))\n"
            Perf.mark("bench \(label)")
            change()
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        func view(_ m: ViewMode) {
            var s = store.filterState(for: .corpus); s.viewMode = m; store.setFilterState(s, for: .corpus)
        }
        router.entryMode = .canvas; view(.systemGraph)
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        for _ in 0..<rounds {
            await step("view-list", 1.5) { view(.list) }
            await step("view-cards", 1.5) { view(.grid) }
            await step("view-map", 2.5) { view(.systemGraph) }
            await step("place-today", 1.5) { router.entryMode = .dashboard }
            await step("place-recents", 1.5) { router.entryMode = .recents }
            await step("place-library", 2.5) { router.entryMode = .canvas }
            await step("view-list", 1.5) { view(.list) }
            await step("place-today", 1.5) { router.entryMode = .dashboard }
            await step("place-recents", 1.5) { router.entryMode = .recents }
            await step("place-library", 1.5) { router.entryMode = .canvas }
            await step("view-cards", 1.5) { view(.grid) }
            await step("view-map", 2.5) { view(.systemGraph) }
        }
        out += "end\twait\t\(Int(Date().timeIntervalSince1970 * 1000))\n"
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? out.write(to: dir.appendingPathComponent("switch-bench.tsv"), atomically: true, encoding: .utf8)
    }
}
#endif
