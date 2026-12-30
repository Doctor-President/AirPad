import SwiftUI
import AVFoundation
import FloatingPanel

/// Librarian surface — full Librarian chrome rendered inside the
/// in-layout FloatingPanel mounted at `ContentView` root. Body content
/// branches on the panel's live detent (peek → whisper / pill content,
/// half/full → full chrome). The pre-Move-2 morphing-pill `surfaceMode`
/// and `isSystemSheet` brains are gone — the panel detent is the single
/// source of truth.
///
/// Retrieval rows hand off navigation via `router.pendingNodeNavigationID`
/// so the host NavigationStack (CanvasView / VerticalScrollView) owns the
/// detail-view push — mirroring the capture-overlay pattern.
struct LibrarianSurface: View {

    /// Scope of the host surface this Librarian is mounted on (Corpus
    /// canvas, Journal canvas, or a specific collection canvas/list).
    /// Used to seed `LibrarianState.selectedScope` on first appear in a
    /// new host so the Librarian defaults to the slice the user is
    /// already looking at.
    let hostScope: CanvasScope

    /// FloatingPanel state observer and proxy, supplied by the panel
    /// mount in `ContentView.floatingPanel { proxy in ... }`. The model
    /// is the detent SSOT (body content reads `panelModel.state`);
    /// the proxy is the channel for `.floatingPanelScrollTracking` on
    /// inner scrollables so the panel's drag and the scroll content
    /// don't move under the same finger.
    // @Observable (per-property tracking): the body re-evaluates only when a
    // property it actually reads changes — `state` (≈3×/drag) — NOT the
    // per-frame `progress.peekProgress`, which only the chrome leaves read.
    // This is the root perf fix: the old `@ObservedObject` invalidated the
    // whole body on ANY published change (peekProgress fires ~60×/sec).
    let panelModel: LibrarianPanelStateModel
    /// nil in the Mac's Librarian column (D3): no FloatingPanel, so no scroll tracking.
    let proxy: FloatingPanelProxy?

    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router
    /// Brief BF — the chat-collapse title follows the app-wide Font (Librarian header).
    @Environment(\.appBodyFont) private var appFont

    @State private var currentWhisperIndex = 0
    @State private var textOpacity: Double = 0.55
    /// Phase 2 — the model-picker sheet, opened by tapping the Model pill.
    @State private var showModelPicker = false
    /// Brief AL2 — "Manage models" must open Settings→Models AFTER the picker sheet is
    /// fully dismissed (presenting Settings while the picker dismisses is the sheet-over-
    /// sheet race that dropped the deep link, landing on the Settings root). The picker's
    /// `onDismiss` reads this and presents Settings then.
    @State private var pendingManageModels = false
    @State private var presentedCitation: PresentedCitation? = nil
    @State private var researchExportCopied = false
    /// Ask chat/home toggle. False → Librarian home (the iPhone launcher: recent chats; the Mac's first-open state).
    /// True → the active `router.chat` transcript. Set true on send / a recent chat / a chat from All chats, false on
    /// Back.
    @State private var isViewingActiveChat = false
    /// E fix-up G5 (Mac) / Part H (iPhone) — the panel shows All chats (the Mac's clock and sidebar Chats, "All chats",
    /// the Dashboard's bubble).
    @State private var showingChatHistory = false
    /// Part H — a chat opened from the recent rows / All chats / a request keeps showing in this room (Brief AH2 would
    /// otherwise start a fresh chat on the next raise, its room tag being where it was started). `room` = the room it
    /// was opened in; nil until the panel's next raise adopts the room it's raised in.
    private struct OpenedChat { let id: UUID; var room: String? }
    @State private var openedChat: OpenedChat?
    /// Part H — the iPhone launcher's measured parts: how many whole recent-chat rows fit is worked out from these.
    @State private var launcherTopHeight: CGFloat = 0
    @State private var recentHeaderHeight: CGFloat = 44
    @State private var recentRowHeight: CGFloat = 44
    /// G6 — the first-open state's sections, each hideable (View › Librarian brings them back).
    @AppStorage(MacLibrarianHome.hideTryKey) private var macHideTry = false
    @AppStorage(MacLibrarianHome.hideRecentKey) private var macHideRecent = false

    // #1-followup (chat chrome reclaim) — scroll offset from the transcript
    // top; drives the scroll-collapsing chat title's opacity.
    @State private var chatScrollTopOffset: CGFloat = 0

    // #1-followup chat-chrome values — BAKED from the DEBUG tuner (T-dialed,
    // settled 2026-07-29; the tuner panel + button were deleted). Plain literals:
    // top gap of the reclaimed chat header · top/bottom transcript fade fractions
    // · scroll distance the collapsing title fades in over · title point size ·
    // bottom-chrome inset under the backPill.
    private let cctTopGap: Double = 6
    private let cctTopFade: Double = 0.06
    private let cctBottomFade: Double = 0.06
    private let cctTitleCollapse: Double = 64
    private let cctTitleSize: Double = 15
    private let cctBottomInset: Double = 10
    /// Drives the active-chat pill's × → "Save or Delete" dialog.
    @State private var showChatDisposition = false
    /// ws-chat-lane — presents `PinChatSheet` for the active chat (the pill's pin
    /// button; the Librarian is the third pin entry point).
    @State private var showingLibrarianPinSheet = false
    /// STATE 2 — routes the "no model for chat" notice into Settings (same pattern as the
    /// lever's capability-boundary banner: CanvasChrome / DashboardView / LeverTray).
    /// Brief AM3 — ONE value-identified presentation drives the Settings sheet via
    /// `.sheet(item:)`, so the deep-link anchor (webSearch / models) is delivered atomically
    /// (the old `showSettings` + separate `settingsAnchor` pair desynced → the models deep
    /// link landed on the Settings root). `.root` = the gear (top level).
    @State private var settingsPresentation: SettingsView.Presentation? = nil
    /// Brief AG3/AG4 — the first-run callout over the raised sheet (`librarian.intro` in the
    /// user's rooms, `librarian.sample` in the Sample Library), if any.
    @State private var activeCallout: FirstRunCalloutKey?
    @State private var calloutTask: Task<Void, Never>?
    @FocusState private var isInputFocused: Bool
    /// Librarian rebuild step 6 — the composer's sheets (the hand, "An entry from your library", the spacing tuner) and
    /// its spacing values (testing builds tune them; T art-directs).
    @State private var showHand = false
    @State private var showEntryPicker = false
    /// Fix-up 2 · A10: the plus's pickers live here, on the composer, not on the plus (which moves between rows).
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var showComposerSpacing = false
    @State private var rebuildSpacing = RebuildSpacing.current
    /// Live measured height of the Ask field (grows with wrapped lines). Drives
    /// the Messages-style corner: `min(height/2, singleLineHeight/2)` — a PILL at
    /// one line, pinning to the single-line half-height (→ rounded rect) as it
    /// grows. Shared by the field shape AND its focus glow so they can't disagree.
    @State private var askFieldHeight: CGFloat = LibrarianSurface.askSingleLineHeight
    /// The Ask field's single-line height (`.frame(minHeight:)`). Half of it is
    /// the pinned corner radius once the field wraps. Sourced from the SHARED
    /// `ComposerMetrics` (== 52) so Chat View's field can't drift from this one.
    static let askSingleLineHeight: CGFloat = ComposerMetrics.fieldSingleLineHeight
    /// Messages-style corner from the live height: capsule at one line (radius =
    /// half-height), pinned to `askSingleLineHeight/2` (=26) once it grows taller.
    private var askCornerRadius: CGFloat {
        min(askFieldHeight / 2, LibrarianSurface.askSingleLineHeight / 2)
    }
    /// Focus state for the persistent search field. Kept separate from
    /// `isInputFocused` so each field's own promote-on-focus
    /// `.onChange` fires from its own state, and the lifted Done
    /// (Move 2 fix-pass B) can resign either without guessing which
    /// is live.
    @FocusState private var isSearchFocused: Bool

    /// Focus-driven Solar Flare accent. Mirrors which field is currently
    /// focused (Search → Mango #E8820A, Ask → Klein #1B59C2, neither →
    /// nil) so the panel's edge-glow layer can cross-fade to the
    /// focused field's hue. The field-glow halos read their own
    /// per-field visibility (isSearchFocused / isInputFocused) and
    /// don't consume this property — it exists purely for the panel
    /// edge-glow's color crossfade. Updated inside `withAnimation` so
    /// the cross-fade is centralized; gated on `accessibilityReduceMotion`.
    @State private var activeAccent: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme   // live-23 (1) — glass controls are per mode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast   // live-28 (4)

    @AppStorage(SolarFlareTuningKey.bloomOn) private var sfBloomOn: Bool = SolarFlareTuningDefaults.bloomOn

    // Ask-specific outer-pass overrides for `SolarFlareFieldGlow` —
    // surfaced here so the call site in `expandedChrome` can pass them
    // straight through. Search uses the shared `sf.fieldGlow*` defaults
    // (passes nil for these). See `SolarFlareTuningKey.askGlow*`.
    @AppStorage(SolarFlareTuningKey.askGlowWidth) private var askGlowWidth: Double = SolarFlareTuningDefaults.askGlowWidth
    @AppStorage(SolarFlareTuningKey.askGlowBlur) private var askGlowBlur: Double = SolarFlareTuningDefaults.askGlowBlur
    @AppStorage(SolarFlareTuningKey.askGlowOpacity) private var askGlowOpacity: Double = SolarFlareTuningDefaults.askGlowOpacity

    // #2 — the peek-pill masked "inner glow" flare (SolarFlarePeekFlare +
    // `sf.peekFlare*`) was REMOVED. The pill's appearance is now the typed
    // per-mode `PeekPillStyle` (material + tint + shadow-caster shadow/glow +
    // stroke), applied via `.peekPillBackground(_:)` at the morphingField mount.

    /// Live keyboard height, observed via UIResponder notifications.
    /// Drives in-content layout (the input row rides above the keyboard,
    /// the transcript stays readable, the dismiss-keyboard affordance
    /// in `inputRow` shows). The panel's frame is owned by FloatingPanel
    /// — this height never moves the panel detent.
    @State private var keyboardHeight: CGFloat = 0

    @State private var dictation = LiveDictationService.shared
    @State private var speech = SpeechSynthesisService.shared

    /// Identifiable wrapper so `.sheet(item:)` re-presents when the user
    /// taps a different chip without dismissing first. Carries the
    /// full citation list so the sheet can compute its bracket indices
    /// against the same numbering the model saw.
    private struct PresentedCitation: Identifiable {
        let nodeID: String
        let citations: [BlockMatch]
        var id: String { nodeID }
    }

    private var activeWhispers: [String] {
        store.ghostQuerySuggestions
    }

    private var displayText: String {
        guard !activeWhispers.isEmpty else { return "" }
        return activeWhispers[currentWhisperIndex % activeWhispers.count]
    }

    /// BUG 11 — race-proof suppression gate. The panel POSITION duck driven from
    /// ContentView can be raced on a warm canvas→capture transition (the peek
    /// pill can bleed into the capture editor / QuikCapture on device). This
    /// mirrors ContentView's `librarianSuppressed` SSOT but lives HERE, where the
    /// `@Environment(AppRouter.self)` body re-evaluates reactively on every
    /// `isCapturing`/`entryMode` change — so the surface renders empty + inert
    /// whenever a canvas-covering surface is up, regardless of where the panel
    /// physically sits. Canvas / collection-canvas show the peek as normal.
    private var panelSuppressed: Bool {
        if isMacColumn { return false }   // Mac batch D3 — the column is there on every place
        if router.isCapturing { return true }
        switch router.entryMode {
        case .canvas, .collectionCanvas, .sampleCanvas:
            return false
        case .quikCapture:
            return true
        case .dashboard, .recents:
            // BUG 15 — mirror ContentView.librarianSuppressed's Detail exemption.
            // The dashboard / recents LIST surfaces suppress the whole surface,
            // but a node DETAIL pushed from them is a canvas-like surface where
            // the Librarian belongs. Without this, the surface stayed opacity-0
            // in a Recents→Detail even after ContentView raised the panel — the
            // peek pill was POSITIONED but INVISIBLE. Confirmed by device log
            // (2026-07-29): here `panelSuppressed=true` / `surfaceAlpha=0` while
            // `librarianSuppressed=false`, `isViewingActiveChat=false`,
            // `fieldAlpha=1` — i.e. every other gate was already open; this one
            // wasn't. a91a0cd fixed the panel POSITION gate but not this SURFACE
            // OPACITY gate.
            return !store.isInDetailView
        }
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        @Bindable var librarian = router.librarian

        // GeometryReader exposes the LIVE surface size, which under
        // FloatingPanel's `.fitToBounds` re-fits per detent and grows
        // continuously during drag. The morphing field positions itself
        // against this live size so the field rides the panel's height
        // change as p climbs from 0→1.
        GeometryReader { geo in
            #if DEBUG
            let _ = FreezeProbe.hit("surface.body", "\(Int(geo.size.width))x\(Int(geo.size.height))")
            #endif
            ZStack {
                // Panel material — PER-MODE (T's decision 2026-07-24: the
                // Librarian is NO LONGER dark-only; the "deliberately dark Solar
                // Flare panel" exclusion is VOID). `LibrarianPanelMaterial` picks
                // by colorScheme (ONE typed selection, the PeekPillStyle pattern —
                // no colorScheme fork here): DARK = the untouched SolarFlareMaterial
                // (byte-identical); LIGHT = the Cucumber Water cream+glass surface
                // (baked values — light tuner deleted). The -150pt bottom buffer +
                // edge-vs-fill split live inside each material. Faded via PeekFadeLayer so the
                // peek posture shows only the morphing field's glass.
                PeekFadeLayer(
                    progress: panelModel.progress,
                    content: LibrarianPanelMaterial(isDragging: panelModel.isDragging,
                                                    activeAccent: activeAccent)
                        // Step 6 — square at the top position (edge to edge), the 40 pt corner everywhere else.
                        .environment(\.librarianPanelShape, panelModel.state == .full ? .phoneFull : .phone)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: panelModel.state == .full)
                        .allowsHitTesting(false)
                )
                // Step 6 — the surface runs under the status bar at the top position (the content keeps its inset).
                .ignoresSafeArea(.container, edges: panelModel.state == .full && !isMacColumn ? .top : [])

                // Born-in chrome. Header + chips + transcript/results
                // + input row + footer. The search field is NOT in here
                // — it's the morphing field overlaid on top, which lands
                // in the chrome's reserved slot at p=1. Faded via
                // PeekFadeLayer; heavy subtrees inside mount on
                // `contentRevealed` (p>0.4 crossing) so transcript/results
                // don't render while the panel is still at peek.
                PeekFadeLayer(
                    progress: panelModel.progress,
                    content: expandedChrome(librarian: librarian)
                        .allowsHitTesting(panelModel.contentRevealed)
                )

                // THE morphing field. Single view that is both the peek
                // pill and the expanded search field; never swapped,
                // only its frame / position / corner interpolate against
                // p. Position uses `geo.size` so the field tracks the
                // panel's live height. At p=0 it's the baked Maps pill
                // (340 × 64, corner 45, 21pt above safe area). At p=1
                // it's a full-width rounded field (~52pt tall, corner
                // 16) just below the chrome's header. Fed the live
                // per-frame value via PeekProgressReader's isolated
                // subtree so the parent body stays quiet during drag.
                PeekProgressReader(progress: panelModel.progress) { p in
                    // #1 / BUG 14 — while viewing the active chat, fade the
                    // morphing field out ONLY as it expands into the chat chrome
                    // (p → 1). The PEEK PILL (p ≈ 0) stays visible + tappable so
                    // collapsing to peek ALWAYS leaves a way back into the
                    // Librarian. The original c06f88f gate used a blanket
                    // opacity-0 across every posture — so a collapse-to-peek out
                    // of a chat suppressed the pill for the whole process
                    // lifetime and stranded the user (BUG 14). `isViewingActiveChat`
                    // stays set across postures by design (posture-persistent
                    // chat), so the fix is posture-awareness here, NOT clearing
                    // the flag. Not in a chat → always fully shown (unchanged).
                    let fieldOpacity: Double = isViewingActiveChat
                        ? Double(max(0, min(1, (0.5 - p) / 0.5)))
                        : 1
                    if !isMacColumn {   // Mac batch D3 — the toolbar holds the search
                        morphingField(geo: geo, librarian: librarian, p: p)
                            .opacity(fieldOpacity)
                            .allowsHitTesting(fieldOpacity > 0.01)
                    }
                }

            }
            // Brief AG3 / AH3 — first-run callout over the raised sheet. Read the chip
            // anchors (mode / model) so `librarian.mode` / `.model` can ring them; the
            // AG callouts (intro / sample) carry no targets and just centre the card.
            .overlayPreferenceValue(FirstRunCalloutTargetsKey.self) { anchors in
                if let key = activeCallout {
                    FirstRunCalloutOverlay(
                        key: key,
                        targetAnchors: anchors,
                        onAction: { question in sendCalloutQuestion(question, librarian: librarian) },
                        onDismiss: { finishLibrarianCallout(key) }
                    )
                    .id(key)
                }
            }
        }
        // live-24 — the pill rim's "while answering" animation reads this.
        .environment(\.librarianGenerating, isGenerating)
        // Mac batch D7 — Tab into the Librarian column: its Ask field takes the keyboard.
        .onReceive(NotificationCenter.default.publisher(for: .macFocusLibrarianAsk)) { _ in
            if isMacColumn { isInputFocused = true }
        }
        // G5 / Part H — a request for the chats (All chats, or one chat): handled once, also when the panel mounts.
        .onAppear { handleChatPanelRequest() }
        .onChange(of: router.chatPanelRequest) { _, _ in handleChatPanelRequest() }
        // ★ Walk fix f — a chat that opens (an Ask sent from the search's composer, the resume button, a callout question) ends
        // the search: the panel shows the transcript only when the search text is empty, so the old results drew where the
        // chat should be (and came back on ‹). Typing a search while a chat shows is unchanged (no change of this flag).
        .onChange(of: isViewingActiveChat) { _, inChat in if inChat, !router.librarian.searchText.isEmpty { router.librarian.searchText = "" } }
        // Review s66 closing fix 5 — on the surface itself (the pill mounts only with the composer's second row): when the
        // pill moves to a chat that has messages, the next chat's switch goes back to on.
        .onChange(of: pillShowsChatWithMessages) { _, withMessages in if withMessages { router.librarian.resetNextChat() } }
        // Mac batch D3 — the column stays mounted while the place changes: its scope follows the place.
        .onChange(of: hostScope) { _, scope in
            guard isMacColumn else { return }
            router.librarian.selectedScope = scope   // (the seed's key can't tell one entry's scope from another's)
            router.librarian.lastSeededHostKey = scope.key
        }
        .onAppear {
            startWhisperCycle()
            seedScopeFromHostIfNeeded(librarian: librarian)
            // Resolve the active-model indicator off the render path (Keychain +
            // possible network probe). Refreshed again on Ask-focus so a Settings
            // endpoint swap is reflected before the next turn.
            Task { await librarian.refreshActiveModel() }
            // Brief BW4 — warm the Host model now, while the user is still reading/typing, so the
            // first question finds it resident (no cold load) at the chat's num_ctx. Fire-and-forget,
            // no-op off the Host path.
            ModelRouter.warmHostModel()
            #if DEBUG
            // Real-screen verification hooks for the Ask-field shape/glow pass:
            // `-AskPrefill <text>` fills the Ask field (to see it wrap), `-AskFocus`
            // focuses it (to see the glow). No-ops without the args.
            if let prefill = UserDefaults.standard.string(forKey: "AskPrefill"), !prefill.isEmpty {
                librarian.inputText = prefill
            }
            // live-26 (2) — `-SearchPrefill <text>`: the open search pill with text (its × and magnifier, for contrast).
            if let prefill = UserDefaults.standard.string(forKey: "SearchPrefill"), !prefill.isEmpty {
                librarian.searchText = prefill
            }
            if UserDefaults.standard.bool(forKey: "AskFocus") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { isInputFocused = true }
            }
            // `-AskShrinkTest YES` — the height-shrink proof: fill to 4 lines, then
            // CLEAR after a beat. Screenshot after the clear must show a 1-line
            // pill (proves the field shrinks, not just grows).
            if UserDefaults.standard.bool(forKey: "AskShrinkTest") {
                librarian.inputText = "What is the difference between a gerund and a present participle, and how do I tell them apart when both end in -ing in a sentence?"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { librarian.inputText = "" }
            }
            // `-AskAutoSend <question>` — fires a real Ask through `groundedSend`
            // (honouring the live `corpusAware` mode) so the corpus-aware toggle can
            // be smoke-tested headlessly: screenshot the transcript to see the answer
            // + whether a citation footer appears. Expands to full so the transcript
            // is visible.
            // live-24 (3)+(5) — `-RenderLongAnswer YES`: open a synthetic four-paragraph answer at full (the preset
            // stills + the contrast backdrops, with `-RenderHideText YES`). Ported from live-21's render hooks.
            if let t = UserDefaults.standard.string(forKey: "RenderTableAnswer").flatMap(LibrarianRenderHooks.tableChat) {
                router.chat.load(t)
                // live-27 (4c) `-RenderInChatView YES` showed it in the Chat view; Part H removed that screen, so the arg
                // (kept for the scripts) lands where every chat opens now: the chat, in the panel.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    isViewingActiveChat = true
                    panelModel.expandToFull(animated: false)
                }
            } else if UserDefaults.standard.bool(forKey: "RenderLongAnswer") {
                router.chat.load(LibrarianRenderHooks.longAnswerChat)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    isViewingActiveChat = true
                    panelModel.expandToFull(animated: false)
                }
            }
            // Mac batch A — `-OpenLibrarian` raises the Librarian to full; `-OpenSettings root|models` opens Settings
            // (the Mac launch stills: no input automation there).
            if ProcessInfo.processInfo.arguments.contains("-OpenLibrarian") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { panelModel.expandToFull(animated: false) }
            }
            if ProcessInfo.processInfo.arguments.contains("-OpenSettings") {
                let at = UserDefaults.standard.string(forKey: "OpenSettings")   // `-OpenSettings models` → Settings › Models
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { settingsPresentation = at == "models" ? .at(.models) : .root }
            }
            // live-20 (3) — `-OpenSeededChat YES`: open the seeded chat at full (the read-in-full offer's still).
            if UserDefaults.standard.bool(forKey: "OpenSeededChat") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    isViewingActiveChat = true
                    panelModel.expandToFull(animated: false)
                }
            }
            // Cloud keys first cut — stills (`-CloudStill picker|consent|request`; with `-CloudStandinRoute YES` and the
            // stand-in): the model menu, the one-time consent sheet, the last request after an `-AskAutoSend` answer.
            switch UserDefaults.standard.string(forKey: "CloudStill") {
            case "picker"?: DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { showModelPicker = true }
            case "consent"?: DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { CloudStills.presentConsent() }
            case "request"?: DispatchQueue.main.asyncAfter(deadline: .now() + 14.0) { CloudLastRequest.present() }
            default: break
            }
            // Vision — stills: `-VisionStillAttach YES` attaches a test photo (a drawn landscape) before any auto-send.
            if UserDefaults.standard.bool(forKey: "VisionStillAttach") || UserDefaults.standard.string(forKey: "CloudStill") != nil {
                FirstRunCalloutKey.allCases.forEach { $0.markShown() }   // stills: no coach marks over the answer
                activeCallout = nil
            }
            let stillAttach = UserDefaults.standard.bool(forKey: "VisionStillAttach")
            let autoAsk = UserDefaults.standard.string(forKey: "AskAutoSend").flatMap { $0.isEmpty ? nil : $0 }
            if stillAttach && autoAsk == nil {
                Task { await librarian.attachPicture(VisionStills.photo()) }
            }
            if let q = autoAsk {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    Task {
                        // Vision stills: the picture is attached (prepared) before the question goes.
                        if stillAttach { await librarian.attachPicture(VisionStills.photo()) }
                        librarian.startAsk(q, store: store, chat: router.chat)   // review s69 — as the Ask bar
                    }
                }
            }
            // Brief CH-0 — Gauntlet v2 (XCUITest) entry: a FRESH chat, Library mode, the panel open on
            // the chat with the Ask composer ready. The test then types + taps Send like T does.
            // `-GauntletThink YES|NO` sets the per-chat Thinking toggle (the wire `think` is recorded by
            // the tap and cross-checked against the Host log); `-GauntletFMWindow <n>` forces a window
            // (BU2 case 9); `-GauntletFailFirstSend YES` points the FIRST send at a dead port (case 5's
            // Retry); `-GauntletSynthOffer YES` = the store harness's case-4 synthesis when no offer fired.
            if UserDefaults.standard.bool(forKey: "GauntletUI") {
                FirstRunCalloutKey.allCases.forEach { $0.markShown() }   // no coach marks over the composer
                activeCallout = nil
                // `-GauntletKeepChat YES` — skip the fresh-chat reset so the persisted ACTIVE chat restores
                // exactly as on a real relaunch (`restoreIfNeededFromStore`, the .task below).
                if !UserDefaults.standard.bool(forKey: "GauntletKeepChat") { router.chat.reset() }
                let seed = UserDefaults.standard.integer(forKey: "GauntletSeedChat")
                if seed > 0 { router.chat.debugSeed(turns: seed) }
                if seed > 0, UserDefaults.standard.bool(forKey: "GauntletSeedPartial") { router.chat.debugMarkLastPartial() }
                librarian.corpusAware = true
                librarian.selectedScope = .corpus
                librarian.thinkEnabled = UserDefaults.standard.bool(forKey: "GauntletThink")
                let w = UserDefaults.standard.integer(forKey: "GauntletFMWindow")
                librarian.debugContextWindowOverride = w > 0 ? w : nil
                if UserDefaults.standard.bool(forKey: "GauntletFailFirstSend") { HostPairing.debugForceUnreachableHost = true }
                // After the entry screen settles (the test also passes `-OpenMap`, so the Librarian is
                // mounted over the canvas, not hidden by Recents) — open on the chat with the composer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    activeCallout = nil
                    GauntletMetrics.shared.markOpen()
                    isViewingActiveChat = true
                    panelModel.expandToFull(animated: false)
                }
            }
            // `-PersistCorpusAware YES` — flips the toggle ON via the real setter
            // (didSet → UserDefaults), so a SUBSEQUENT launch with no arg proves the
            // preference persisted across an app restart (⊇ a surface remount).
            if UserDefaults.standard.bool(forKey: "PersistCorpusAware") {
                librarian.corpusAware = true
            }
            // `-DeadLinkTest YES` — inject an assistant turn with MODEL-AUTHORED URLs
            // (a markdown link + a bare url + a [1] ref) so `-Screen` can confirm the
            // fabricated URLs render as PLAIN TEXT (de-linked), while the activity-row
            // result links stay real + tappable.
            if UserDefaults.standard.bool(forKey: "DeadLinkTest") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugAppendAssistant(
                    "Two good SpongeBob video essays: [Full Fat Videos on YouTube](https://www.youtube.com/playlist?list=PLfabricated9x8y7z) and one at https://example.com/spongebob-essay-fake — see [1] for the source I used."
                )
            }
            // Brief AE — `-ScrollDemo YES` (committed) / `-ScrollDemoStreaming YES`
            // (in-flight) inject a long reply + thought process + adjacent citations so
            // `-Screen` can shoot the scroll/thought-process/citation layout.
            if UserDefaults.standard.bool(forKey: "ScrollDemo") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugScrollDemo(streaming: false)
            }
            if UserDefaults.standard.bool(forKey: "ScrollDemoStreaming") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugScrollDemo(streaming: true)
            }
            // live-17 (2a) — `-RangeCitationDemo YES`: a synthetic answer citing "[1–3]" and "[1-12]", streamed through
            // the real numberer, so the `RangeCitationChips` UI test reads what renders.
            if UserDefaults.standard.bool(forKey: "RangeCitationDemo") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugRangeCitationTurn()
            }
            // `-PartialTurnTest YES` — inject a user turn + a PARTIAL assistant turn
            // (BUG 36: the stream dropped mid-answer) so `-Screen` can confirm the calm
            // "Stopped early / Continue" affordance renders on the dropped turn — NOT a
            // red failure banner (the pre-fix behavior discarded the text + errored).
            if UserDefaults.standard.bool(forKey: "PartialTurnTest") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugAppendPartialTurn(
                    user: "Explain how a Cloudflare tunnel keeps my Mac reachable.",
                    partial: "A Cloudflare tunnel works by having a lightweight agent on your Mac dial OUT to Cloudflare's edge, so there's no inbound port to open. Your phone reaches a stable public hostname and Cloudflare routes that request down the"
                )
            }
            // `-ResumingState YES` — inject a partial turn + flip the auto-re-attach state
            // (BUG 36 Pillar 2) so `-Screen` can confirm the quiet "Resuming…" bubble that
            // replaces "Stopped early / Continue" while the held FULL answer is being fetched.
            if UserDefaults.standard.bool(forKey: "ResumingState") {
                isViewingActiveChat = true
                panelModel.expandToFull(animated: false)
                router.chat.debugSetResuming(
                    user: "Explain how a Cloudflare tunnel keeps my Mac reachable.",
                    partial: "A Cloudflare tunnel works by having a lightweight agent on your Mac dial OUT to Cloudflare's edge, so there's no inbound port to open. Your phone reaches a stable public hostname and Cloudflare routes that request down the"
                )
            }
            // `-BraveDiag YES` — verify the Brave executor without a live subscription:
            // (1) parseBrave on a mock payload → mapped {title,url,snippet}; (2) backend
            // selection given key present/absent; (3) live request wiring (fake key from
            // -BraveTestKey → reaches Brave, real results with T's key). → tmp/bravediag.txt
            if UserDefaults.standard.bool(forKey: "BraveDiag") {
                Task {
                    var out = "=== (1) parseBrave(mock) ===\n"
                    let mock = """
                    {"web":{"results":[
                      {"title":"Chicago <strong>Yoga</strong> Studio","url":"https://example.com/yoga","description":"A welcoming <strong>yoga</strong> studio in the South Loop."},
                      {"title":"Best Coffee in Chicago","url":"https://example.com/coffee","description":"Top roasters &amp; cafes."}
                    ]}}
                    """.data(using: .utf8)!
                    for l in BraveSearchToolExecutor.parseBrave(mock) {
                        out += "  • \(l.title) | \(l.url) | \(l.snippet ?? "-")\n"
                    }
                    out += "\n=== (2) WebSearchBackend.make() selection ===\n"
                    let dbgKey = UserDefaults.standard.string(forKey: "BraveTestKey") ?? ""
                    out += "  -BraveTestKey present=\(!dbgKey.isEmpty) → \(String(describing: type(of: WebSearchBackend.make())))\n"
                    out += "\n=== (3) live Brave request wiring ===\n"
                    let probeKey = dbgKey.isEmpty ? "FAKE-KEY-NO-SUB" : dbgKey
                    out += await BraveSearchToolExecutor.diagnose(query: "chicago yoga", apiKey: probeKey) + "\n"
                    let f = FileManager.default.temporaryDirectory.appendingPathComponent("bravediag.txt")
                    try? out.write(to: f, atomically: true, encoding: .utf8)
                }
            }
            #endif
        }
        .task {
            // Continue-by-default across launches: hydrate the shared
            // chat lane from the most-recent stored conversation on cold
            // launch. Internally guarded (`didRestore`) so it's a no-op
            // once any chat activity exists — safe to call alongside
            // ChatView's own restore.
            await router.chat.restoreIfNeededFromStore()
            // Review fix 12 — a restored chat's Retry / ↻ / walk-away pick-up go through the Librarian (the Claude chat lane
            // on Claude) before its first new question, not the plain lane.
            router.librarian.installResendHandler(chat: router.chat, store: store)
            // BUG 36 Pillar 2 — the Librarian is the PRIMARY chat surface, so a cold launch
            // that restored a dropped Host partial (app KILL mid-stream) must re-attach here
            // too (ChatView does the same). The foreground-return case is handled in the
            // shared ChatTranscript (didBecomeActive), which the Librarian also hosts.
            await router.chat.resumeHeldIfNeeded()
        }
        .onChange(of: hostScope) { _, _ in
            seedScopeFromHostIfNeeded(librarian: librarian)
        }
        .onChange(of: panelModel.state) { old, newState in
            // Brief AG3 — first raise of the sheet in a room → its callout, one beat after present.
            // Dropping back to peek / hidden while it's up counts as the dismiss.
            if newState == .half || newState == .full {
                reconcileChatRoom(librarian: librarian)   // AH2 — new room → new chat (before the callout picks intro/sample)
                scheduleLibrarianCallout()
            } else {
                calloutTask?.cancel()
                if let key = activeCallout { finishLibrarianCallout(key) }
            }
            // The keyboard belongs only at .full (promote-on-focus). Any exit —
            // flick to half, drop to peek, duck to hidden — tears it down. NOTE:
            // this no longer clears `isViewingActiveChat` — the conversation now
            // persists across half/full (Stage 3), so dragging to half keeps the
            // transcript mounted (just resized). Exiting the chat back to home is
            // an explicit action (Back pill / disposition ×).
            // Part H — the half position shows the launcher: All chats (a scrolling list with its Back row) lives at the
            // top position, so dropping to half from it lands on the launcher.
            if newState == .half && showingChatHistory && !isMacColumn { showingChatHistory = false }
            if newState != .full {
                isInputFocused = false
                isSearchFocused = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: isInputFocused) { _, focused in
            // Promote-on-focus: never type at a detent shorter than
            // full. Apple sheet pattern, also resolves the keyboard
            // probe's half-panel keyboard-composition defect (Round 2)
            // — at full there is no short-gap conflict to break the
            // keyboard's presentation.
            if focused {
                panelModel.expandToFull(animated: true)
                // About to ask — re-resolve which model will answer, so a Settings
                // endpoint swap is reflected on the next turn (read fresh).
                Task { await librarian.refreshActiveModel() }
            }
            updateActiveAccent()
            noteKeyboardOwner()
        }
        .onChange(of: isSearchFocused) { _, focused in
            // Mirror the chat input's promote-on-focus for the search
            // field. Move 2 fix-pass B: the search TextField was
            // previously unbound, so focusing it left the panel at
            // `.half` and the keyboard buried the field.
            if focused {
                panelModel.expandToFull(animated: true)
            }
            updateActiveAccent()
            noteKeyboardOwner()
        }
        .appSheet(item: $presentedCitation) { context in
            CitationSheet(
                nodeID: context.nodeID,
                allCitations: context.citations,
                onOpenNote: { router.pendingNodeNavigationID = context.nodeID }
            )
            .environment(store)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
        ) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                keyboardHeight = frame.height
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { _ in
            withAnimation(.easeOut(duration: 0.25)) {
                keyboardHeight = 0
            }
        }
        // BUG 11 — hard suppression. Empty + inert whenever a canvas-covering
        // surface is up, so a raced position-duck can't leak the peek pill into
        // the capture editor / QuikCapture. Reactive on `router` (see
        // `panelSuppressed`), so it never depends on the panel's physical detent.
        .opacity(panelSuppressed ? 0 : 1)
        .allowsHitTesting(!panelSuppressed)
        // 1.1-B fix-up (F) — out of the way while the ≡ menu is open, fading in step with its slide.
        .opacity(router.slideOutMenuOpen ? 0 : 1)
        .allowsHitTesting(!router.slideOutMenuOpen)
        .animation(CanvasSlideOutMenu.slide, value: router.slideOutMenuOpen)
    }

    /// Surface corner radius — unified at 39pt so the peek pill arc
    /// reads as concentric with the 38pt mode icon ring and the half /
    /// full chrome carries the same arc rather than flattening.
    private var surfaceCornerRadius: CGFloat { 39 }

    /// The RESTING field-definition stroke — shared by BOTH Search and Ask (ws-librarian-cleanup
    /// unified them; they had drifted — Ask carried an always-on adaptive-ink edge, Search a light-only
    /// `#232A2E` that was `.clear` in DARK, so Search had no resting edge on near-black). One gradient,
    /// two instances: `AppearancePalette.ink` (the app's adaptive ink — DARK `#FFFFFF` / LIGHT `#232A2E`)
    /// at α0.22→0.04 top→bottom. Search now GAINS a dark resting edge matching Ask; both then bloom in
    /// their own hue on focus (`SolarFlareFieldGlow`). Search fades this in with detent (`opacity(p)`)
    /// so it hands off cleanly from the peek-pill edge; Ask (no morph) carries it always-on.
    static var restingFieldStroke: LinearGradient {
        LinearGradient(
            colors: [AppearancePalette.ink.opacity(0.22), AppearancePalette.ink.opacity(0.04)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// Top-edge drag grabber. Live-tracks vertical drag: the surface
    /// height follows the finger between detents, with a light haptic
    /// pulse at each posture boundary crossed. On release the surface
    /// snaps to the nearest detent and the live offset is animated
    /// back to zero in the same spring as the mode change.
    @ViewBuilder
    private func dragGrabber(librarian: LibrarianState) -> some View {
        Capsule()
            // ws-dark-light-mode item 2 — peek-pill grabber. ink @0.22 (dark
            // #FFFFFF == the old .white@0.22, byte-identical); light = a faint
            // ink blue-black so the handle reads on the light glass. Only the
            // handle is converted here — full Librarian-panel theming is
            // surface 5 (gated on the canvas render-cost item).
            .fill(AppearancePalette.ink.opacity(0.22))
            .frame(width: 38, height: 5)
            .frame(height: 22)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    // MARK: - Morphing field (single-tree morph)

    /// THE search field — exists at all progress, never swapped. At p=0
    /// it draws as the baked Maps pill (340 × 64, corner 45, two-layer
    /// glass + darkened inset) sitting 21pt above the panel's bottom
    /// edge. At p=1 it sits full-width (surface − 28pt margins) just
    /// below the chrome header, corner relaxed to 16, inner inset
    /// collapsed so the field reads as a single rounded rectangle. The
    /// frame, position, and corner radius all interpolate continuously
    /// against `p` — this is what gives the morph its "single object
    /// growing" feel rather than two views crossfading.
    ///
    /// `geo` is the live surface geometry from `body`'s `GeometryReader`;
    /// under `.fitToBounds` the surface height continuously tracks the
    /// drag, so positioning against `geo.size.height` keeps the field
    /// anchored to the bottom-edge gap at peek and to the top-edge
    /// header gap at expanded.
    @ViewBuilder
    private func morphingField(geo: GeometryProxy, librarian: LibrarianState, p: CGFloat) -> some View {
        // Frame / corner interpolation. Values at p=0 are the baked
        // peek pill (Maps anatomy); values at p=1 are the full-width
        // expanded search field that the chrome's reserved slot expects.
        let peekW: CGFloat = 340
        let expandedW = max(0, geo.size.width - 28)
        let fieldW = lerp(peekW, expandedW, p)

        let peekH: CGFloat = 64
        let expandedH: CGFloat = 52
        let fieldH = lerp(peekH, expandedH, p)

        // Outer corner tracks half the field height so the shape stays
        // a full capsule at every interpolation step (32 → 26). Earlier
        // pass relaxed toward 16 and read as a squarish box at p=1;
        // half-height is the cleanest capsule across the morph.
        let outerCorner = fieldH / 2
        let outerShape = RoundedRectangle(cornerRadius: outerCorner, style: .continuous)

        // Y-position interpolation. Peek anchor: `peekBottomGap` above the
        // panel bottom (so the field's bottom edge sits at
        // geo.height − peekBottomGap). Shared with `peekDetentHeight` so
        // the capsule and the band reserving space for it move together.
        // Expanded anchor: anchors a few points inside the header's
        // bottom-padding band so the Search field sits snug to the
        // chevron (chevron bottom ≈ y=46; field top at y=54 with this
        // anchor → ~8pt gap). The header ZStack itself runs ~60pt tall,
        // but the bottom 14pt is empty padding the field can ride into
        // without colliding with chevron/grabber visuals.
        let peekCenterY = geo.size.height - LibrarianPanelLayout.peekBottomGap - peekH / 2
        let expandedCenterY: CGFloat = 54 + expandedH / 2
        let centerY = lerp(peekCenterY, expandedCenterY, p)

        // Mango identity (#E8820A). Caret + icons + (later, gradient
        // peek text) all read against this hue. At p=0 icons are dim
        // (0.66) so the field reads like the baked Maps pill; at p=1
        // they hit full Mango so the field reads as Search clearly.
        let mango = Color(hexString: "E8820A")
        let iconOpacity = lerpD(0.66, 1.0, p)
        // The tuner's peek look hands over to the search look as the peek styling fades (by p ≈ 0.35).
        let pillSearchShare = LibrarianGlassLook.searchShare(peekVisibility: max(0, min(1, 1 - Double(p) / 0.35)))
        let searchScheme = pillTextScheme(pillSearchShare < 0.5 ? glassLook.peek.grade : glassLook.search.grade)
        // Within-family top→bottom gradient: amber lifted top, mango
        // grounded bottom. Reads richer than a flat fill while staying
        // inside the Mango family, paired with the Klein/cyan grad on
        // the Ask icons so the two fields share treatment.
        let mangoGrad = LinearGradient(
            colors: [Color(hexString: "F2A93B"), Color(hexString: "E8820A")],
            startPoint: .top,
            endPoint: .bottom
        )

        ZStack {
            // #2 — the SolarFlarePeekFlare "inner glow" (masked color + dark
            // center) is gone; the pill's material/tint/shadow-glow now come
            // from `.peekPillBackground(outerShape)` below.
            HStack(spacing: 10) {
                // Neutral off-white at rest → Mango when expanded. The pill
                // reads as glass + flare at peek (icon near-white), warming to
                // the Search identity as it grows. Crossfade because
                // foregroundStyle can't lerp a gradient; the existing opacity
                // lerp rides on top.
                ZStack {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .regular))
                        // #2 FIX 2 — appearance-aware ink (dark #FFFFFF byte-identical,
                        // light dark-ink so the peek icon reads on the light pill).
                        .foregroundStyle(AppearancePalette.ink.opacity(LibrarianPillChrome.peekMagnifierOpacity(searchScheme)))
                        .opacity(Double(1 - p))
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .regular))
                        // live-28 (4) — Increase Contrast in light: the pill's ink (Mango is 2.6:1 on the solid pill).
                        .foregroundStyle(LibrarianPillChrome.searchMagnifierUsesInk(searchScheme, increaseContrast: colorSchemeContrast == .increased)
                                         ? AnyShapeStyle(AppearancePalette.ink) : AnyShapeStyle(mangoGrad))
                        .opacity(Double(p))
                }
                .opacity(iconOpacity)
                // The real Search TextField — binds to the same
                // `librarian.searchText` that drives instant MATCHES /
                // RELATED. Gated on `p > 0.5` so at peek the whole pill
                // takes the tap (to expand); once expanded the field
                // owns its own taps and the keyboard comes up via
                // `isSearchFocused`'s promote-on-focus.
                TextField("Search", text: Binding(
                    get: { librarian.searchText },
                    set: { librarian.searchText = $0 }
                ), prompt: LibrarianPillChrome.placeholder("Search", searchScheme))   // live-26 (2): 4.5:1
                    .focused($isSearchFocused)
                    .font(appFont.font(size: 15, relativeTo: .subheadline))
                    // #2 FIX 2 — entered text: appearance-aware ink (was `.white`,
                    // illegible on the light pill). Dark #FFFFFF byte-identical.
                    .foregroundStyle(AppearancePalette.ink)
                    .tint(mango)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .allowsHitTesting(p > 0.5)
                // Trailing slot: × and stop coexist during dictation so
                // the user can clear without losing the stop control.
                // × left, mic/stop right. Peek-gated so the pill at
                // peek doesn't show a clear before the keyboard is up.
                let isHot = dictation.isListening && dictation.activeToken == "search"
                let hasText = !librarian.searchText.isEmpty && p > 0.5
                HStack(spacing: 8) {
                    if hasText {
                        Button {
                            librarian.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                // #2 FIX 2 — appearance-aware ink; live-26 (2): 3:1 in light.
                                .foregroundStyle(AppearancePalette.ink.opacity(LibrarianPillChrome.clearGlyphOpacity(searchScheme)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                    if isHot || !hasText {
                        Button {
                            dictation.toggle(
                                token: "search",
                                baseline: librarian.searchText,
                                onUpdate: { librarian.searchText = $0 }
                            )
                        } label: {
                            Image(systemName: isHot ? "stop.fill" : "mic.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(mangoGrad)
                                // Absent at rest → revealed as the pill expands
                                // (p 0.5→1). The resting pill is glass + "Search"
                                // + flare only — no mic.
                                .opacity(Double(max(0, min(1, (p - 0.5) / 0.5))))
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(p > 0.5)
                        .accessibilityLabel(isHot ? "Stop dictation" : "Dictate search")
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: fieldH)
            // live-24 — light text on a dense dark graded tint (the Siri-style pill), dark on a light one. Peek's grade
            // until the pill has mostly become the search field, then Search's.
            .environment(\.colorScheme, pillTextScheme(pillSearchShare < 0.5 ? glassLook.peek.grade : glassLook.search.grade))
            #if DEBUG
            .opacity(UserDefaults.standard.bool(forKey: "RenderHideText") ? 0 : 1)   // backdrop-only still (contrast)
            #endif
        }
        .frame(width: fieldW, height: fieldH)
        // Whole-capsule tap target — single-tap focuses Search from
        // anywhere on the pill (icons, padded gaps, the empty trailing
        // area), not just the TextField's text region. Gated to
        // expanded so it doesn't fight the peek expand-overlay below;
        // at peek, the overlay catches the tap and expandToHalf
        // dispatches before this gesture is reachable.
        .contentShape(outerShape)
        .onTapGesture {
            if p > 0.5 { isSearchFocused = true }
        }
        // #2 — typed per-mode pill treatment: translucent material + tint + a
        // per-mode shadow/separation (+ optional stroke), baked in PeekPillStyle.
        // The shadow/stroke are scoped to PEEK: `visibility` is 1 at peek (p=0) and
        // fades to 0 by p≈0.35, so the half/full search field carries none of it
        // (material + tint stay).
        .peekPillBackground(outerShape,
                            visibility: max(0, min(1, 1 - Double(p) / 0.35)))
        // Item 4 / ws-librarian-cleanup — the RESTING field-definition stroke, now SHARED with Ask
        // (`restingFieldStroke`). The peek-pill stroke fades out by p≈0.35, so this fades IN as p→1 to
        // define the expanded field's edge — a clean handoff, no double-stroke on the pill. Now present
        // in BOTH appearances (DARK gains the white edge matching Ask; LIGHT is the same #232A2E), so
        // Search and Ask carry one resting treatment; Search's is detent-gated by its morph, Ask's is
        // always-on (no morph).
        .overlay(
            outerShape.strokeBorder(Self.restingFieldStroke, lineWidth: 1)
                .opacity(Double(p))
        )
        // Tap-to-expand overlay — only mounted at peek (`p < 0.5`).
        // Transparent Rectangle catches the entire pill area and routes
        // to `expandToHalf`. Once expanded the overlay disappears and
        // the parent ZStack's contentShape+onTapGesture (above) routes
        // taps to `isSearchFocused = true` for any region outside the
        // TextField's own text hit area.
        .overlay {
            if p < 0.5 {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(outerShape)
                    .onTapGesture {
                        panelModel.expandToHalf(animated: true)
                    }
            }
        }
        // Mango → amber field glow locked to the Search field's own
        // outerShape (the morphing capsule). Mounted as `.background`
        // so the outward bleed of the stroked-and-blurred halo
        // radiates past the field edge into the panel material; the
        // inward bleed is covered by the field's glass fill. NO clip
        // here — `.background` doesn't clip, so the blur extends
        // beyond the field bounds (clipped only by the floating-panel
        // surface boundary, as intended). Gated on `sf.bloomOn` for
        // isolated judgment.
        .background {
            if sfBloomOn {
                SolarFlareFieldGlow(
                    shape: outerShape,
                    accent: Color(hexString: "E8820A"),
                    secondary: Color(hexString: "F2A93B"),
                    isVisible: isSearchFocused
                )
            }
        }
        // Subtle Safari-style focus bounce — resting state sits at
        // 0.985, focus pops to 1.0 on a tight spring. Transform-only,
        // no layout / blur work, so it's effectively free. The halo
        // (.background above) and the field itself share the transform
        // so they bounce as one. Gated on reduceMotion.
        .scaleEffect(isSearchFocused ? 1.0 : 0.985)
        .animation(
            reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.6),
            value: isSearchFocused
        )
        // .position uses the parent's coordinate space (the
        // GeometryReader, which is the surface). Centered horizontally;
        // centerY interpolated above.
        .position(x: geo.size.width / 2, y: centerY)
    }

    /// Linear interpolation. Clamps `t` to 0…1 defensively — the
    /// `peekProgress` source is already clamped, but morph values fed
    /// into geometry want to be robust if the input ever drifts.
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return a + (b - a) * clamped
    }

    /// Double variant of `lerp` — `.opacity()` takes a Double, and the
    /// CGFloat→Double cast was sprinkling `Double(lerp(...))` through
    /// the morphing field. One helper, one cast site.
    private func lerpD(_ a: Double, _ b: Double, _ t: CGFloat) -> Double {
        let clamped = min(max(Double(t), 0), 1)
        return a + (b - a) * clamped
    }

    // #2 — `PeekGlassBackground` was removed; the peek pill's translucency now
    // comes from the typed `PeekPillStyle` (material choice incl. glass) applied
    // via `.peekPillBackground(_:)` (see PeekPillStyle.swift).

    // MARK: - Expanded chrome (born-in)

    /// Expanded chrome: everything that fades in BEHIND the morphing
    /// field as `p` climbs past 0.5. The header, chips, transcript /
    /// search results, input row, and footer. The search field that
    /// used to live inline here has been retired — the morphing field
    /// in `body` now IS the search field at p=1. A transparent
    /// `Color.clear` of the same height holds the vertical pocket so
    /// the morphing field lands in the right slot when fully grown.
    ///
    /// `p` is threaded through so the heavy subtrees (transcript,
    /// search results, research panel) can perf-gate on `p > 0.4` —
    /// they don't render at peek when the chrome is invisible anyway,
    /// keeping the cost of a drag tick close to the cost of the field
    /// alone.
    @ViewBuilder
    private func expandedChrome(librarian: LibrarianState) -> some View {
        VStack(spacing: 0) {
            // Header: grabber centered + chevron top-trailing. The mode
            // icon used to live top-leading here but was relocated to the
            // Ask input row's leading edge (header-reclaim pass) — the
            // freed vertical band tightens the chrome so the Search field
            // can land closer to the top with less dead space.
            ZStack(alignment: .top) {
                // FloatingPanel draws its own grabber on the surface;
                // we hide it in ContentView's panel mount so this
                // SwiftUI Capsule remains the single grabber owner —
                // sized/styled to match the Librarian's visual language.
                // Item 1 (T's call) — REMOVED in the chat view: it collided with
                // the scroll-collapsing title, and Back + the exit chevron cover
                // the affordances there. The panel stays DRAGGABLE — this Capsule
                // hosts no gesture; dragging lives on the FloatingPanel pan
                // recognizer, so only the visual signal goes.
                if isMacColumn {   // D fix-up F4 — the header stays in a chat too (history + new chat live there)
                    macColumnHeader(librarian: librarian)   // Mac batch D3 — "Librarian" + its mode switch
                } else if !isViewingActiveChat {
                    dragGrabber(librarian: librarian)
                        .padding(.top, 6)
                }

                // Chrome correction 2 — the lock + collapse controls exist ONLY
                // inside the chat interface (the backPill row). On non-chat
                // surfaces (home / search) the header carries no such controls;
                // `lockChevronControls()` stays the single shared source, just
                // not rendered here. (Was briefly top-trailing in 7410dee.)

                // #1-followup item 3 — scroll-collapsing chat title. Absent at
                // scroll-top; fades into the top chrome as the transcript scrolls
                // away (iOS large-title collapse). `displayTitle` always has a
                // real value (first-message truncation within ms, FM title in
                // 2–5s) so there's no blank window and no placeholder needed.
                if isViewingActiveChat && !isMacColumn {   // D fix-up — on the Mac it drew over the column header
                    Text(router.chat.displayTitle)
                        // Chrome correction 1 — Source Serif 4 BOLD (the app's
                        // registered serif family; PostScript "SourceSerif4-Bold",
                        // same face as ChatTypography's headings). It reads
                        // optically smaller than the system face, so the tuner's
                        // title-size still needs re-dialing — tuner stays, NOT baked.
                        .font(appFont.font(size: cctTitleSize, weight: .bold))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, 44)
                        .padding(.top, 12)
                        .opacity(titleCollapseOpacity)
                        .allowsHitTesting(false)
                }
                // ★ Fix-up 3 (1.6, T's design) — the chat's ••• at the top right: Rename · Pin to entry… · Copy chat · Delete.
                // Always there (the title beside it fades in on scroll); where it sits is a draft for T.
                if isViewingActiveChat && !isMacColumn {
                    HStack(spacing: 0) {   // the Menu keeps its own 44 pt size (a full-width frame on it made the tap miss)
                        Spacer(minLength: 0)
                        ChatMoreMenu(session: router.chat)
                    }
                    .padding(.trailing, 4)
                    .padding(.top, 2)
                }
            }
            .padding(.bottom, isViewingActiveChat ? 4 : 14)
            .contentShape(Rectangle())

            // Reserved slot for the morphing field at p=1. Height
            // matches the field's expandedH (52) + 10pt bottom gap.
            // Trimmed 68→62 to pull the chips + tile grid upward so
            // the bottom row (Capsule / Chats) clears the Ask field
            // at half detent. The field itself is drawn in the `body`
            // overlay; this just holds the pocket.
            // #1-followup item 1 — in an active chat the morphing field is
            // suppressed, so this pocket is dead space; collapse it to a small
            // gap (tunable) and let the transcript extend up into it.
            Color.clear.frame(height: isViewingActiveChat ? cctTopGap : (isMacColumn ? 0 : 62))   // Mac D3: no search slot

            // Brief AB2 — the scope-chip row is DELETED (T, 2026-09-21): a "Corpus"
            // chip default-selected the USER room while the user stood in the sample
            // (the Brief AB miss), it was a UI T rejected months ago, and it fought
            // the sheet's swipe gesture. Scope is now set ONCE from the room when the
            // sheet opens (`seedScopeFromHostIfNeeded`) and cannot change inside the
            // sheet. All that remains is a NON-interactive READABLE label of the room.
            if !isViewingActiveChat || isMacColumn {   // E2 — the Mac's scope line stays in a chat too
                scopeRoomLabel(librarian: librarian)
                    .padding(.top, isViewingActiveChat ? 2 : 12)   // Brief AC4 — ≥12pt below the search field (was flush)
                    .padding(.bottom, 8)
            }

            // Perf gate. Below the p=0.4 crossing the chrome is fully
            // invisible (PeekFadeLayer opacity = 0 until p=0.5) and the
            // morphing field covers the visible area anyway — skip
            // building the heavy transcript / search-results / research
            // subtrees so a drag tick stays cheap. `contentRevealed`
            // flips once at the crossing instead of being re-gated every
            // frame.
            // POSTURE-PERSISTENT CHAT. When viewing a chat, ChatTranscript is
            // mounted EXACTLY ONCE and stays mounted across ALL postures — peek
            // included — so it is NEVER rebuilt on a posture change. This is the
            // fix for the peek→half stall: the old `contentRevealed` gate
            // unmounted the transcript at peek, so swiping up rebuilt the whole
            // thing before the panel could move. Now the enclosing PeekFadeLayer
            // hides it at peek (opacity 0) and disables its touches
            // (allowsHitTesting(contentRevealed)); presentation changes by
            // posture, never mount state.
            if isViewingActiveChat && librarian.searchText.isEmpty {
                // ChatTranscript owns its own bottom scroll-edge fade at every
                // posture now (chat art-direction pass), so the panel no longer
                // masks it — the placeholder posture mask would have faded out
                // the transcript's footer buttons and scroll-to-latest arrow.
                ChatTranscript(
                    session: router.chat,
                    showsComposer: false,
                    onOpenNode: openNode,
                    onOpenWebSearchSettings: {
                        // Brief AF3 — the no-key notice's tap opens Settings scrolled to
                        // the Web-search row (same sheet the capability boundary uses).
                        settingsPresentation = .at(.webSearch)
                    },
                    onSwitchModel: { showModelPicker = true },   // live-23 (5b) — a decline's model switch
                    hiddenFromAccessibility: !panelModel.contentRevealed,   // live-30 — faded out at peek
                    topFadeFraction: cctTopFade,
                    bottomFadeFraction: cctBottomFade,
                    onScrollTopOffset: {
                        #if DEBUG
                        FreezeProbe.hit("surface.scrollTop", $0)
                        #endif
                        chatScrollTopOffset = $0
                    }
                )
                .frame(maxHeight: .infinity)
                #if DEBUG
                .opacity(UserDefaults.standard.bool(forKey: "RenderHideText") ? 0 : 1)   // live-24 (3): backdrop-only still (contrast)
                #endif
                // Brief AI5 — the app-level "Search the web instead" offer, under the
                // answer and above the composer (app UI, not model text / not a citation).
                if let offer = librarian.pendingWebSearchOffer {
                    webSearchOfferBar(query: offer, librarian: librarian)
                }
                // Brief BS3 — a survey where one entry clearly leads offers to read it in full.
                if let offer = librarian.pendingReadInFullOffer {
                    readInFullOfferBar(offer: offer, librarian: librarian)
                }
                askComposer(librarian: librarian)
            } else if panelModel.contentRevealed {
                // Home / search are light — free to mount/unmount with the
                // content-reveal gate (no rebuild-lag concern).
                if !librarian.searchText.isEmpty {
                    searchResultsView(librarian: librarian)
                        .frame(maxHeight: .infinity)
                } else if showingChatHistory {
                    chatHistoryView
                        .frame(maxHeight: .infinity)
                } else {
                    librarianHome(librarian: librarian)
                        .frame(maxHeight: .infinity)
                }
                askComposer(librarian: librarian)
            } else {
                // Peek with no active chat — hold the vertical flex so the
                // perf-gated swap doesn't collapse the chrome height.
                Spacer(minLength: 0)
            }

            // Back pill. In Ask it exits the active chat back to home, so
            // it rides with the transcript — shown only when the transcript
            // is (isViewingActiveChat && expanded). At half the home shows
            // "home only" with no stray Back pill. In the other modes it
            // stays the quickfix panel-collapse affordance. (The old
            // `endSessionFooter` / End-session dialog — dead since the
            // Ask→ChatSession rewire — were removed 2026-08-01; the live
            // chat ends via the active-chat pill × dialog above.)
            // Part H — All chats has the same Back row (its way back to the launcher).
            if (isViewingActiveChat || showingChatHistory) && !isMacColumn {   // D fix-up F4 — the Mac's way out is the header
                backPill()
            }
        }
        .frame(maxHeight: .infinity)
        #if targetEnvironment(macCatalyst)
        // E fix-up 6 (M8) — the toolbar's Search shows its results in this panel; on the iPhone Search wears mango and
        // Ask cyan, the Mac had lost that. While the panel shows SEARCH results: a subtle mango fade at the top (T's
        // idea), strongest at the top edge, gone by `height`; none in the Ask state.
        .background(alignment: .top) {
            if isMacColumn && macIsSearching(librarian) { MacSearchFade().transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: isMacColumn && macIsSearching(librarian))
        #endif
        // Lifted field-agnostic Done (Move 2 fix-pass v3 / Item 1).
        // Mounted as a bottom safeAreaInset so SwiftUI's automatic
        // keyboard avoidance — the same mechanism that already lifts
        // the chat input row above the keyboard — also lifts this
        // band. No manual `keyboardHeight` offset and no
        // `.ignoresSafeArea(.keyboard)`; both led to double-counting
        // and the mid-frame float seen in v2 / v3a. Visible only when
        // a field is up; reachable from both the search-results pane
        // and the transcript/input pane.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if keyboardHeight > 0 {
                VStack(spacing: 0) {
                    // Hairline rule so the band reads as a toolbar
                    // rather than a floating word above the keyboard.
                    AppearancePalette.ink.opacity(0.1)
                        .frame(height: 0.5)
                    HStack {
                        Spacer()
                        liftedDoneButton
                    }
                    .padding(.trailing, 16)
                    .padding(.vertical, 12)
                }
                .transition(.opacity)
            }
        }
        .onChange(of: librarian.searchText) { oldValue, newValue in
            // ws-librarian-perf Part 1 — debounce the O(nodes) substring scan
            // (was running on every keystroke). Semantic search is already
            // debounced inside kickOffSemanticSearch.
            librarian.scheduleSearchMatches(store: store)
            librarian.kickOffSemanticSearch(store: store)
            // First non-empty character → promote to full so the
            // results pane has the most room. The focus-driven promote
            // in `.onChange(of: isInputFocused)` usually fires earlier
            // (on focus, before the first keystroke), but this stays
            // as a safety net for paste / programmatic write paths
            // that bypass focus.
            guard oldValue.isEmpty && !newValue.isEmpty else { return }
            panelModel.expandToFull(animated: true)
        }
        // Active-chat pill × (UNPINNED chats only — pinned ones clear without a
        // dialog). Both non-cancel choices call `startNew()`, so BOTH clear the
        // pill; the only difference is whether the old chat is then tombstoned.
        // So the safe path is "Clear" (it stays in the Chats list), not "Save" —
        // × exists because the user may not want this to be the active chat, not
        // because saving is an opt-in.
        .confirmationDialog(
            "Clear or delete this chat?",
            isPresented: $showChatDisposition,
            titleVisibility: .visible
        ) {
            Button("Clear") {
                // Reset to a fresh empty session; the chat stays in the Chats list.
                router.chat.startNew()
            }
            Button("Delete", role: .destructive) {
                // Same order as the Chats-list delete: startNew() flushes
                // + resets the live session, then delete(id:) tombstones
                // the old chat so the lagging flush can't resurrect it.
                let currentID = router.chat.id
                router.chat.startNew()
                router.chatStore.delete(id: currentID)
                router.chat.chatDeleted(currentID)   // ★ review s69e — a turn of it still running is cancelled
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clear removes it from here; the chat stays in your Chats list. Delete removes it permanently.")
        }
        .appSheet(isPresented: $showingLibrarianPinSheet) {
            PinChatSheet(chatID: router.chat.id).environment(store)
        }
        // ★ Fix-up 3 (1.6) — the chat actions of every list of chats and of the chat's ••• (ChatActions.swift). A chat on
        // screen that is deleted goes back to the launcher.
        .chatActionsHost(onOpen: { openChat($0) }, onDeletedOpenChat: {
            isViewingActiveChat = false
            showingChatHistory = false
            if !isMacColumn { panelModel.dropToHalf(animated: true) }
        })
        .appSheet(item: macSettingsAsPanel) { presentation in
            SettingsView(initialAnchor: presentation.anchor)
        }
        // Vision amend (c) — a Claude key error's one tap: Settings at Claude (testing), the key field focused.
        .onReceive(NotificationCenter.default.publisher(for: .openClaudeSettings)) { _ in
            showModelPicker = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { settingsPresentation = .at(.claude) }
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: settingsPresentation?.id) { _, id in
            guard id != nil, let p = settingsPresentation else { return }
            settingsPresentation = nil
            MacLayout.shared.openSettings(p.anchor)
        }
        #endif
        #if DEBUG
        // Mac D fix-up B1 — `-MacSettingsSelfTest` opens Settings from this in-view sheet too (the ≡ drawer is gone on the Mac).
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenLibrarianSettings)) { _ in settingsPresentation = .root }
        #endif
        // Mac batch C1 — Edit › Find (⌘F): the library search, as a tap on the search pill gives (focus promotes it
        // to full). ContentView first brings the Librarian up when the screen had it put away.
        .onAppCommand("LibrarianSurface.find") { command in
            guard command == .find, panelModel.state != .hidden else { return }
            isSearchFocused = true
        }
    }

    /// Field-agnostic keyboard dismiss (Move 2 fix-pass B). Lifted out
    /// of `inputRow` so it's reachable from the search-results pane
    /// too — search has no input row to host its own dismiss. Resigns
    /// both focus states so a single tap clears whichever field is
    /// live without the surface having to know which one. Never moves
    /// the panel (probe Round 2: dismiss leaves the panel at full).
    private var liftedDoneButton: some View {
        Button {
            isInputFocused = false
            isSearchFocused = false
        } label: {
            Text("Done")
                .font(appFont.font(size: 17, weight: .semibold, relativeTo: .body))
                .foregroundStyle(AppearancePalette.ink.opacity(0.95))
                .contentShape(Rectangle())
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss keyboard")
    }

    /// Librarian rebuild step 6 — tells the rest of the app the Librarian's field has the keyboard (one Done).
    private func noteKeyboardOwner() {
        let owns = isInputFocused || isSearchFocused
        if LibrarianKeyboard.shared.ownsKeyboard != owns { LibrarianKeyboard.shared.ownsKeyboard = owns }
    }

    /// Recompute `activeAccent` from the two @FocusState bindings.
    /// Search wins if both are somehow set (shouldn't happen — focus
    /// is exclusive — but Search is the higher-up field, so a tie
    /// favors it). Wrapped in `withAnimation` so the panel edge-glow's
    /// color crossfade rides the same easing as the field glows'
    /// per-field opacity ramps; ReduceMotion gates the easing.
    private func updateActiveAccent() {
        let next: Color?
        if isSearchFocused {
            next = Color(hexString: "E8820A")
        } else if isInputFocused {
            next = Color(hexString: "1B59C2")
        } else {
            next = nil
        }
        if reduceMotion {
            activeAccent = next
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                activeAccent = next
            }
        }
    }

    /// Bottom Back pill. Exits the active chat back to the Librarian home
    /// and drops the panel to `.half`, touching NO session state — the
    /// Ask chat lane auto-persists per turn (`ChatSession.flush`), so
    /// leaving is "persist, not kill." Left-anchored with a left-pointing
    /// chevron to read as "back out" rather than "collapse." In non-Ask
    /// modes the `isViewingActiveChat = false` is a harmless no-op and the
    /// pill is just the quickfix panel-collapse affordance.
    /// Part H — also All chats' way back to the launcher; in a chat the row carries the chat's pin and New chat (the
    /// launcher's current-chat pill, where pin lived, is gone).
    @ViewBuilder
    private func backPill() -> some View {
        HStack {
            Button {
                // The live chat is saved first, so the launcher's recent rows have it (it opens again from there).
                if isViewingActiveChat { router.chat.flush() }
                isViewingActiveChat = false
                showingChatHistory = false
                panelModel.dropToHalf(animated: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Back")
                        .font(appFont.font(size: 13, weight: .medium, relativeTo: .footnote))
                }
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppearancePalette.ink.opacity(0.06))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Librarian home")
            .accessibilityIdentifier("librarian.back")
            Spacer()
            if isViewingActiveChat { chatPinAndNewControls() }
            // #1-followup item 2 — lock + collapse controls relocated here from
            // the top header so the transcript owns the top band. Right side,
            // vertically level with Back.
            lockChevronControls()
        }
        .padding(.horizontal, 20)
        // Item 2 — tunable so T can pull the bottom chrome down into the dead
        // space below Back (default 10 = the prior literal).
        .padding(.bottom, cctBottomInset)
    }

    /// Part H (T's ruling 4) — in an open chat on the iPhone: pin it to an entry (`pin` / `pin.fill` = pinned: shape, not
    /// hue), and start a new chat (the panel stays on the chat, empty, the composer ready — as the old Chat view's New
    /// did). Same look as the lock beside them.
    @ViewBuilder
    private func chatPinAndNewControls() -> some View {
        let chat = router.chat
        let isPinned = store.nodePinned(forChatID: chat.id) != nil
        Button {
            chat.flush()   // persist so the chat resolves in the node's entry
            showingLibrarianPinSheet = true
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .disabled(chat.messages.isEmpty)
        .accessibilityLabel(isPinned ? "Change pinned entry" : "Pin chat to an entry")
        .accessibilityIdentifier("librarian.chatPin")
        Button {
            chat.startNew()
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .disabled(chat.messages.isEmpty || chat.isStreaming || chat.isResuming)
        .accessibilityLabel("New chat")
        .accessibilityIdentifier("librarian.newChat")
    }

    /// #1-followup — the lock + collapse (chevron) controls, shared by the
    /// home/search header (top-trailing) and the active-chat backPill (bottom-
    /// right) so the two placements never diverge (one source, BUG-10 lesson).
    /// Lock shows only when unlocked; the chevron unlocks when locked, else
    /// drops the panel to peek.
    @ViewBuilder
    private func lockChevronControls() -> some View {
        if !panelModel.isLocked {
            Button {
                panelModel.lockToFull(animated: true)
            } label: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.35))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
        if panelModel.isLocked {
            Button {
                panelModel.unlock(animated: true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(AppearancePalette.ink.opacity(0.10)))
            }
            .buttonStyle(.plain)
        } else {
            Button {
                panelModel.raiseToPeek(animated: true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
    }

    /// #1-followup — scroll-collapsing title opacity: 0 at the transcript top,
    /// ramping to 1 over `cctTitleCollapse` points of upward scroll.
    private var titleCollapseOpacity: Double {
        guard cctTitleCollapse > 0 else { return 1 }
        return min(1, max(0, Double(chatScrollTopOffset) / cctTitleCollapse))
    }

    /// The Ask send (the send button, and Return on the Mac — sweep 1 · N15).
    /// ★ Review s69e (finding 1) — the composer is cleared only once the turn started; no new chat unless it can start.
    private func sendAsk(librarian: LibrarianState) {
        guard sendIsEnabled(librarian: librarian) else { return }   // review s69d — the typed words stay when nothing can start
        librarian.send(librarian.inputText, typed: true, store: store, chat: router.chat, newChat: askOpensNewChat) {
            startNewChatIfFromLauncher()
            isViewingActiveChat = true
            panelModel.expandToFull(animated: true)
        }   // review s69 — the one way a Librarian turn starts
    }

    /// Part H (T's ruling 1, both platforms) — asking from the launcher (not in a chat: the home, All chats, search
    /// results) always starts a NEW chat; the one that was live stays in the recent chats / All chats.
    /// Review s66 closing fix 4 — the rule no longer depends on whether the live chat has messages: whenever the pill speaks
    /// for the next chat, the Ask starts one (a fresh chat when the live one has messages; an empty chat is used as it is)
    /// and that chat takes the switch the pill showed.
    private func startNewChatIfFromLauncher() {
        guard askStartsNewChat else { return }
        if !router.chat.messages.isEmpty { router.chat.startNew() }
        router.librarian.applyNextChatLibrary(to: router.chat)   // s66 — the switch the launcher's pill showed
    }

    /// The next Ask starts a chat — the launcher (with or without a chat: deleting the live chat changes nothing here), or
    /// an empty chat in view that isn't mid-turn — so the pill shows and flips the next chat's switch
    /// (`LibrarianState.nextChatLibraryOn`). Mid-way through a chat's first turn it shows that chat's own switch.
    private var askStartsNewChat: Bool {
        !isViewingActiveChat || (router.chat.messages.isEmpty && !router.chat.isOwnTurnBusy)
    }
    /// ★ Review s69e — the next Ask opens a FRESH chat (`startNewChatIfFromLauncher`'s `startNew()`): its turn can start
    /// only when no turn runs at all (`ChatSession.canStartTurnNow(newChat:)`).
    private var askOpensNewChat: Bool { askStartsNewChat && !router.chat.messages.isEmpty }
    /// Closing fix 5 — the pill shows a chat that has messages (its first message landed, or he opened an existing chat):
    /// the next chat's switch goes back to on (`LibrarianState.resetNextChat`).
    private var pillShowsChatWithMessages: Bool { isViewingActiveChat && !router.chat.messages.isEmpty }

    private func sendIsEnabled(librarian: LibrarianState) -> Bool {
        // STATE 2 — no free-text provider on this device (gated behind a connected model).
        // Reads the CACHED flag (resolved off-render in `refreshActiveModel`), never XPC here.
        if librarian.askUnavailable { return false }
        let hasText = !librarian.inputText
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasText else { return false }
        // Ask routes through the clean ChatSession lane, so its in-flight
        // gate is the session's turn: streaming, or a question still reading (sweep 1).
        // ★ Review s69e (finding 1) — exactly what the start refuses, for the chat the Ask would start in.
        return librarian.askCanStart(chat: router.chat, newChat: askOpensNewChat)
    }

    // MARK: - Instant search (ws-instant-search C1)

    /// Persistent search field at the top of the Librarian. Independent
    /// of the mode pipeline's `inputText`; typing here drives the
    /// MATCHES + RELATED sections that take over the transcript pane
    /// while non-empty. Available regardless of `activeMode`.
    @ViewBuilder
    private func searchField(librarian: LibrarianState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            TextField("Search", text: Binding(
                get: { librarian.searchText },
                set: { librarian.searchText = $0 }
            ))
                .focused($isSearchFocused)
                .font(appFont.font(size: 15, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink)
                .tint(AppearancePalette.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !librarian.searchText.isEmpty {
                Button {
                    librarian.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppearancePalette.ink.opacity(0.06))
        .clipShape(Capsule())
        // (Reconciler signal moved to a status line beneath the launchpad search
        // field — see `reconcilerStatusLine`. The old `.background` glow here
        // never rendered: this `searchField(...)` is dead code, and even mounted
        // it was occluded behind the field's fill inside the panel material.)
    }

    /// MATCHES (text) and RELATED (semantic) sections rendered when
    /// the search field is non-empty. Resolves node IDs against the
    /// live store at render time so renames/deletes between
    /// keystroke and frame don't surface stale rows.
    @ViewBuilder
    private func searchResultsView(librarian: LibrarianState) -> some View {
        // ws-librarian-perf Part 1 — resolve IDs via an O(1) dictionary built once,
        // not `store.nodes.first(where:)` per row (was O(rows × nodes)).
        // Walk fix f — an entry marked Private (while Private entries are hidden) leaves the results the moment it is marked:
        // the results were computed before, so every row is resolved against the entries showing NOW.
        let byID: [String: Node] = Dictionary(
            store.hidingPrivate(store.nodes).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let matches = librarian.searchMatches.filter { byID[$0.id] != nil }
        let imageMatches = librarian.searchImageMatches.filter { byID[$0.nodeID] != nil }
        let related = librarian.searchRelated.filter { byID[$0.nodeID] != nil }
        // Breathing room below the search field, matching `librarianHome`'s
        // top inset. The home VStack carries `.padding(.vertical, 16)`, so its
        // tiles sit 16pt below the pane top; the results VStack had none, so the
        // first header (MATCHES) crowded the field. Pre-existing asymmetry — not
        // introduced by the reconciler status line (which lives only in the home
        // pane). 12pt here + MATCHES's own `.padding(.top, 4)` restores parity.
        let searchResultsTopInset: CGFloat = 12
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isMacColumn { macChatSearchMatches(librarian.searchText) }
                if matches.isEmpty && imageMatches.isEmpty && related.isEmpty && !librarian.searchSemanticInFlight {
                    Text("No matches")
                        .font(appFont.font(size: 13, weight: .medium, relativeTo: .footnote))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                        .padding(.top, 12)
                }

                if !matches.isEmpty {
                    Text("MATCHES")
                        .font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2))
                        .tracking(0.8)
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                        .padding(.top, 4)
                    ForEach(matches) { m in
                        if let node = byID[m.id] {
                            // #3 — two targets: row body focuses in the current
                            // view, the tail Open button pushes Detail.
                            SearchResultRow(
                                onFocus: { focusNode(m.id) },
                                onOpen: { openNode(m.id) }
                            ) {
                                SearchMatchRow(node: node, snippet: m.snippet)
                            }
                        }
                    }
                }

                // IMAGES — literal OCR hits, their own section (self-hides when
                // empty, the Collections/Priority idiom).
                if !imageMatches.isEmpty {
                    Text("IMAGES")
                        .font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2))
                        .tracking(0.8)
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                        .padding(.top, !matches.isEmpty ? 8 : 4)
                    ForEach(imageMatches) { m in
                        if let node = byID[m.nodeID] {
                            SearchResultRow(
                                onFocus: { focusNode(m.nodeID) },
                                onOpen: { openNode(m.nodeID) }
                            ) {
                                switch m.source {
                                case .gallery(let entryID):
                                    if let entry = node.items.first(where: { $0.id == entryID }),
                                       let media = entry.mediaItems?.first(where: { $0.id == m.id }) {
                                        SearchImageRow(node: node, entry: entry,
                                                       galleryItem: media, matchedText: m.recognizedText)
                                    }
                                case .hero:
                                    SearchHeroRow(node: node, matchedText: m.recognizedText)
                                }
                            }
                        }
                    }
                }

                // Sweep 2c · 2.11 — no empty "RELATED" header under "No matches": only with related rows, or while
                // they are being looked for (the spinner).
                if !related.isEmpty || librarian.searchSemanticInFlight {
                HStack(spacing: 6) {
                    Text("RELATED")
                        .font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2))
                        .tracking(0.8)
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    if librarian.searchSemanticInFlight {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(AppearancePalette.ink.opacity(0.45))
                    }
                }
                .padding(.top, (!matches.isEmpty || !imageMatches.isEmpty) ? 8 : 4)
                }

                ForEach(related) { rel in
                    if let node = byID[rel.nodeID] {
                        SearchResultRow(
                            onFocus: { focusNode(rel.nodeID) },
                            onOpen: { openNode(rel.nodeID) }
                        ) {
                            SearchRelatedRow(node: node, snippet: rel.snippet)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, searchResultsTopInset)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .scrollTracking(proxy)
    }

    /// Hand a search-result tap to the host NavigationStack via the
    /// router. Mirrors the `CitationSheet.onOpenNote` pattern so the
    /// detail-view push is owned by `CanvasView` / `VerticalScrollView`,
    /// not the Librarian surface. v1 navigates to top of the detail;
    /// scroll-to-block + highlight is its own follow-on brief.
    ///
    /// Also drops the panel to `.half` so the pushed detail view is
    /// visible above the Librarian rather than covered by it at full.
    /// The drop + push happen in the same tick; the host's
    /// `pendingNodeNavigationID` dedupe guards against double-pushes
    /// if the user multi-taps the same row.
    private func openNode(_ nodeID: String) {
        isInputFocused = false
        // Blunt resign-first-responder kept defensively: the search
        // TextField lives across the UIHostingController/FloatingPanel
        // boundary, so unfocusing via @FocusState alone has missed in
        // the past. Sending up the responder chain ensures whoever
        // holds the keyboard releases it.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        panelModel.dropToHalf(animated: true)
        router.pendingNodeNavigationID = nodeID
    }

    /// #3 (search-navigates-by-view) — focus the node in the user's CURRENT
    /// view instead of pushing Detail: fire the shared focus request
    /// (`requestFocus`; Map flies the camera to the orb, List/Card/Grid/
    /// CoverFlow scroll to it) and raise the panel to PEEK so the whole canvas
    /// is visible for the landing — dropToHalf would cover screen-center,
    /// exactly where Map centers the orb. Search never switches view mode. Same
    /// keyboard/panel teardown as `openNode`. The row's tail "Open" button still
    /// calls `openNode` for the direct route to Detail.
    private func focusNode(_ nodeID: String) {
        isInputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        // §3 (search row must pop out visibly) — if the user is inside a detail
        // view, the focus would fly the camera / scroll the list UNDERNEATH it,
        // where they can't see it. Pop the current surface's detail stack to root
        // first so the focus lands on the visible surface. No-op at depth 0.
        router.requestDismissDetail()
        // Request focus BEFORE the panel resize: `onFocusRequest` defers its
        // scroll one runloop so the raiseToPeek layout lands first, and any
        // surface that remounts across the resize catches the request on
        // `.onAppear`. (See `AppRouter.requestFocus` / `FocusRequestHandler`.)
        router.requestFocus(nodeID)
        panelModel.raiseToPeek(animated: true)
    }

    // MARK: - Chat layout (c14)

    /// Input row at the bottom of the chat pane. Lifted out of
    /// `expandedBody` so the transcript can sit above it as the
    /// The Ask composer = `inputRow` plus its focus glow / bounce / padding.
    /// Extracted so both the active-chat branch and the home/search branch mount
    /// the identical composer (the Librarian's own Ask field — sparkle glyph +
    /// ContextRing + cyan glow — stays the composer; ChatTranscript's built-in
    /// composer is off via `showsComposer: false`).
    /// Vision — what decides which model to measure (the route and the server's chosen model).
    private var visionKey: String { "\(HostCatalog.shared.answerer)|\(HostCatalog.server.chosen?.tag ?? "")|\(HostCatalog.shared.active?.tag ?? "")" }

    @ViewBuilder
    private func askComposer(librarian: LibrarianState) -> some View {
        // The SHARED composer layout (ComposerScaffold): the pill row above the field at the shared
        // spacing (8) + outer margins (14/14/10) — the same box Chat View mounts, so the pill→field
        // gap and the field width can't drift between the two surfaces. Values UNCHANGED from before.
        ComposerScaffold {
            // ★ Librarian rebuild step 6 (design 1.4; T 12-20 "generally right") — ONE ROW AT REST (the plus, the Ask
            // field with its hint, the mic); tapping Ask opens a SECOND ROW above it: the plus, the three-state pill, the
            // model, and the hand (only with a cloud model). The Mac keeps both rows (it has the room); its pill sits in
            // the column header. The row stays open while anything it opened is up or anything is attached.
            if composerSecondRow(librarian) {
                ModelPillRow(
                    catalog: HostCatalog.shared,
                    thinkEnabled: Binding(get: { librarian.thinkEnabled }, set: { librarian.thinkEnabled = $0 }),
                    onTapModel: {
                        // AH3 — the FIRST model-chip tap teaches (coach-mark) instead of opening the
                        // picker (a sheet would cover the callout); the next tap opens it.
                        if !FirstRunCalloutKey.librarianModel.hasShown, activeCallout == nil {
                            activeCallout = .librarianModel
                        } else {
                            showModelPicker = true
                        }
                    },
                    includePrivate: false,
                    // Mac batch D3 — on the Mac the mode switch sits in the column's header (and the plus in the field row).
                    leading: isMacColumn ? nil : AnyView(
                        HStack(spacing: rebuildSpacing.composerControlSpacing) {
                            composerPlus(librarian: librarian)
                            corpusModeToggle(librarian: librarian)
                        }),
                    // The hand: only with a cloud model (its sheet: the card setting, the cost line, today's spend).
                    trailing: HostCatalog.shared.answerer == .claude ? AnyView(composerHand) : nil
                )
                // Mac D0.11 (T N8) — on the Mac and iPad the picker is a popover on the pill (the row centres it).
                .pickerPopover(isPresented: $showModelPicker, onDismiss: modelPickerDismissed) { modelPicker(librarian) }
                .padding(.bottom, max(0, rebuildSpacing.composerRowGap - ComposerMetrics.rowSpacing))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // STATE 2 — no free-text model on this device: gate Ask (send disabled via
            // `sendIsEnabled`) and say so, routing to Settings. Honest capability boundary,
            // no Retry. (v1-gates § A item 1 — a device with no Ask model.)
            if librarian.askUnavailable {
                askNoModelNotice
            }

            // Vision — the attached picture, waiting for the question.
            if let p = librarian.attachedPreview {
                AttachedPictureChip(picture: p) { librarian.removeAttachedPicture() }
            }
            // Step 6 — the attached file, and what the chosen model will get of it.
            if let d = librarian.attachedDocument {
                let cloud = HostCatalog.shared.answerer == .claude
                AttachedFileChip(document: d, cloud: cloud, fieldsThatGo: librarian.attachedFieldsThatGo(cloud: cloud)) { librarian.removeAttachedDocument() }
            }
            if let note = librarian.attachNote {
                Text(note).font(.system(size: 12)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("composer.file.note")
            }
            // ★ Review s69d — another chat's answer is still being written: nothing can be asked here until it's done (the
            // typed words and the chips stay). Gone the moment that turn ends (`ChatSession.runningTurnChat` is observed).
            if let line = router.chat.stillAnsweringLine(nextChat: askStartsNewChat) {
                Text(line).font(.system(size: 12)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("composer.stillAnswering")
            }

            inputRow(librarian: librarian)
                // Item 2 — the focus glow is driven from the SAME Messages-style
                // RoundedRectangle the field uses (`askCornerRadius`), NOT its own
                // Capsule — so the halo hugs the actual shape at one line (pill) AND
                // when wrapped (rounded rect). No clip so the bloom radiates.
                .background {
                    if sfBloomOn {
                        SolarFlareFieldGlow(
                            shape: RoundedRectangle(cornerRadius: askCornerRadius, style: .continuous),
                            accent: Color(hexString: "1B59C2"),
                            secondary: Color(hexString: "00BFFF"),
                            isVisible: isInputFocused,
                            widthOverride: askGlowWidth,
                            blurOverride: askGlowBlur,
                            opacityOverride: askGlowOpacity
                        )
                    }
                }
                // Safari-style focus bounce — outside `.background` so halo + field
                // scale together. Transform-only; gated on reduceMotion.
                .scaleEffect(isInputFocused ? 1.0 : 0.985)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.6),
                    value: isInputFocused
                )
        }
        .task { HostCatalog.shared.refreshPaired(); await HostCatalog.shared.refresh() } // off-render
        // Vision — measure the active model (the user's server, Apple's) when it changes; a picture waiting for a model
        // that can't see is taken off.
        .task(id: visionKey) { VisionCapability.shared.measureActiveIfNeeded() }
        .onChange(of: VisionCapability.shared.activeCanSee) { _, ok in if !ok { librarian.removeAttachedPicture() } }
        // C2c / C4b2 (T 2026-10-09) — unpair, re-pair or the Apple Intelligence pick: re-derive the pill and label NOW
        // (they used to wait for the next appear/focus — the stale raw tag T saw after unpairing).
        .onReceive(NotificationCenter.default.publisher(for: .librarianRouteChanged)) { _ in
            HostCatalog.shared.refreshPaired()
            Task {
                await librarian.refreshActiveModel()
                await HostCatalog.shared.refresh()
            }
        }
        // iPhone: the sheet (Mac / iPad: the popover on the pill, above).
        .appSheet(isPresented: Binding(get: { showModelPicker && !RunningOnMac.usesPickerPopovers },
                                    set: { showModelPicker = $0 }), onDismiss: modelPickerDismissed) {
            modelPicker(librarian).sheetDetents([.medium, .large])
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: composerSecondRow(librarian))
        // Step 6 — the hand's sheet (the same view as Settings › Models › Claude (testing) › "Cost and the card").
        .sheet(isPresented: $showHand) {
            NavigationStack {
                ClaudeHandView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHand = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .modifier(ComposerPickers(canSee: VisionCapability.shared.activeCanSee, showPhotos: $showPhotos,
                                  showCamera: $showCamera, showFiles: $showFiles,
                                  onPicture: { d in Task { await librarian.attachPicture(d) } },
                                  onFile: { url in Task { await librarian.attachDocument(url) } }))
        .sheet(isPresented: $showEntryPicker) {
            ComposerEntryPicker { id in librarian.chooseEntry(id, chat: router.chat, forNextChat: askStartsNewChat) }   // closing fix 6
                .environment(store)
        }
        .sheet(isPresented: $showComposerSpacing) { RebuildSpacingSheet(group: .composer) }
        .onReceive(NotificationCenter.default.publisher(for: RebuildSpacing.changed)) { _ in rebuildSpacing = RebuildSpacing.current }
    }

    /// Step 6 — the second row shows while the Ask field is in use (focused, typed into, something attached, one of its
    /// sheets up); always on the Mac.
    private func composerSecondRow(_ librarian: LibrarianState) -> Bool {
        isMacColumn || isInputFocused || !librarian.inputText.isEmpty || showModelPicker || showHand || showEntryPicker
            || showPhotos || showCamera || showFiles
            || librarian.attachedPreview != nil || librarian.attachedDocument != nil
    }

    /// Step 6 — the one plus: pictures (while the model can see), a file, an entry from the library.
    private func composerPlus(librarian: LibrarianState) -> some View {
        ComposerPlusMenu(
            canSee: VisionCapability.shared.activeCanSee,
            onPhotos: { showPhotos = true },
            onCamera: { showCamera = true },
            onFiles: { showFiles = true },
            onEntry: { showEntryPicker = true },
            onSpacing: RebuildSpacing.tunable ? { showComposerSpacing = true } : nil
        )
    }

    /// Step 6 — the hand (cloud models only): opens the cost-and-card sheet.
    private var composerHand: some View {
        Button { showHand = true } label: {
            PickerPill {
                Image(systemName: "hand.raised").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .frame(height: 14)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cost and the card")
        .accessibilityIdentifier("composer.hand")
    }

    /// Step 6 / Part C — the Ask hint: "Ask about <entry>" while an entry handed in through the plus waits for the next
    /// question; otherwise "Ask anything" (a chat is a chat: the library is read when a question needs it). Drafts, T's.
    private func askHint(_ librarian: LibrarianState) -> String {
        let waiting = askStartsNewChat ? librarian.entryChosenForNewChat   // closing fix 6 — waits for the next chat
            : librarian.entryChosenForNext.flatMap { $0.chatID == router.chat.id ? $0.id : nil }
        if let id = waiting, let n = store.nodes.first(where: { $0.id == id && !store.isHidden($0) }) {
            return "Ask about \(n.title.isEmpty ? "this entry" : n.title)"
        }
        return "Ask anything"
    }

    /// Brief AJ3 — the model chip is the QUICK SWITCHER (fullControls: false, the default): no Memory policy /
    /// Eject-all; "Manage models" opens the full Settings → Models surface (AL2: routes to the paired Mac screen when
    /// paired).
    private func modelPicker(_ librarian: LibrarianState) -> some View {
        ModelPickerSheet(
            catalog: HostCatalog.shared,
            thinkEnabled: Binding(get: { librarian.thinkEnabled }, set: { librarian.thinkEnabled = $0 }),
            onManageModels: {
                pendingManageModels = true
                showModelPicker = false
            }
        )
    }

    /// Brief AL2 — present Settings only AFTER the picker is gone (else the second presentation is dropped and
    /// Settings opens at its root, not Models).
    private func modelPickerDismissed() {
        if pendingManageModels {
            pendingManageModels = false
            settingsPresentation = .at(.models)
        }
    }

    /// ★ General ↔ Library mode pill (Brief AH1: was "Private"→General; privacy is a
    /// whole-app property, so this axis is named for WHAT the Librarian reads).
    /// General = the model's own knowledge (+ the web once a search key exists), no
    /// retrieval; Library turns on entry-grounded answering with [n] citations.
    /// Legibility (T is colourblind): the state reads by SHAPE + LABEL + ICON, never
    /// colour — different SF Symbols (`globe` vs `books.vertical.fill`), different
    /// words, and Library adds a stroke + heavier fill so "on" is unmistakable in
    /// grayscale. AH4: the icon + label crossfade on toggle (spring; Reduce Motion →
    /// instant). AH3: the first tap surfaces the `librarian.mode` coach-mark.
    /// Brief AI5 — the app-level offer under an empty Library answer. Plain app UI (never
    /// model text, never a citation): tapping flips to General and re-sends the same
    /// question via `acceptWebSearchOffer` (AI4 applies — forced search with a key, the
    /// AF3 no-key notice without one). Colourblind-safe: reads by shape (globe) + label,
    /// no colour signal.
    @ViewBuilder
    private func webSearchOfferBar(query: String, librarian: LibrarianState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            Text("Nothing in your library covers this.")
                .font(appFont.font(size: 13, relativeTo: .footnote))
                .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                librarian.startWebSearchOffer(store: store, chat: router.chat)   // review s69 — bound to this chat
            } label: {
                Text("Search the web instead")
                    .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AppearancePalette.ink.opacity(0.1)))
                    .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(router.chat.isTurnBusy)   // review s69b/s69d — one accept at a time; none while another chat answers
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppearancePalette.bgBase)
        .transition(.opacity)
    }

    /// Brief BS3 — under a SURVEY answer where one entry clearly leads: "Read *Title* in full?".
    /// Tapping re-asks the SAME question with that entry force-read (`acceptReadInFullOffer`), so the
    /// user gets the deep read without learning that pinning is the trick. App UI — never model text.
    @ViewBuilder
    private func readInFullOfferBar(offer: LibrarianState.ReadInFullOffer, librarian: LibrarianState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "book")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            Text("One entry stands out: \(Text(offer.title).italic())")
                .font(appFont.font(size: 13, relativeTo: .footnote))
                .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                librarian.startReadInFullOffer(store: store, chat: router.chat)   // review s69 — bound to this chat
            } label: {
                Text("Read it in full")
                    .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AppearancePalette.ink.opacity(0.1)))
                    .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(router.chat.isTurnBusy)   // review s69b/s69d — one accept at a time; none while another chat answers
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppearancePalette.bgBase)
        .transition(.opacity)
    }

    private func corpusModeToggle(librarian: LibrarianState) -> some View {
        // live-27 (4b) — the toggle is one shared view: the Chat view shows the same one.
        CorpusModeToggle(librarian: librarian, chat: router.chat, identifier: "librarian.scopeToggle",
                         forNextChat: askStartsNewChat) {
            // AH3 — teach the toggle the first time it's used (once). The morph above
            // still plays; the coach-mark's ring pulses once (AH4).
            if !FirstRunCalloutKey.librarianMode.hasShown, activeCallout == nil {
                activeCallout = .librarianMode
            }
        }
        .firstRunCalloutTarget(FirstRunCalloutTargetID.librarianModeChip)
    }

    /// STATE 2 notice for the Ask composer — no free-text provider on this device. Honest
    /// capability boundary: NO Retry, and it deliberately does NOT claim the private model
    /// enables chat (it is wired to the lever only, not Ask). Colorblind-safe (icon SHAPE +
    /// text on a hueless ground, never colour alone). ★ T's final copy (2026-08-15): the verb
    /// is "connect", not "download" — on the floor the only Ask provider is an ollama/LM Studio
    /// endpoint, so offering the download here would promise chat the build cannot deliver.
    private var askNoModelNotice: some View {
        Button { settingsPresentation = .root } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "cpu")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                Text("Ask needs a model. This device has none available — you can connect one in Settings.")
                    .font(appFont.font(size: 12, relativeTo: .caption1))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(AppearancePalette.ink.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityHint("Opens Settings to connect a model for chat")
    }

    // (was askTrailingControls) — the inline send/mic/clear cluster is now the SHARED
    // `ComposerSendControls`, mounted as the field's bottom-trailing overlay above. T's
    // correction: the send control is shared idiom, not Librarian identity.

    /// live-24 — an answer is generating (the pill rim's "while answering" animation runs only then).
    private var isGenerating: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "RenderGenerating") { return true }   // stills / clips of the rim
        #endif
        return router.chat.isStreaming || router.librarian.isStreaming
    }

    /// live-24 — the tuner's glass + graded-tint look for this appearance (`.shipped` outside the tuner).
    private var glassLook: LibrarianGlassLook { LibrarianGlassLook.current(dark: colorScheme == .dark) }
    /// Text on a pill with a dense graded tint takes the tint's side (light text on near-black); else as is.
    private func pillTextScheme(_ grade: GradedTint) -> ColorScheme {
        LibrarianPillChrome.textScheme(grade, appearance: colorScheme,
                                       glassControls: LibrarianSurfaceSpec.glassControls(dark: colorScheme == .dark))
    }
    /// live-25 (1) — the glyphs beside the text (× / send / mic / stop) flip with it.
    private func pillControlsScheme(_ grade: GradedTint) -> ColorScheme {
        LibrarianPillChrome.controlsScheme(grade, appearance: colorScheme,
                                           glassControls: LibrarianSurfaceSpec.glassControls(dark: colorScheme == .dark))
    }

    /// The Ask field's fill — real Liquid Glass with glass controls (live-23 (1): T's tuning, both modes).
    @ViewBuilder
    private func askBackground(fill: Color, shape: RoundedRectangle) -> some View {
        if LibrarianSurfaceSpec.glassControls(dark: colorScheme == .dark) {
            // live-24 — real Liquid Glass + the tuner's graded tint / rim (all off in what ships).
            LibrarianPillGlass(shape: shape, pill: glassLook.ask, generating: isGenerating)
        } else {
            fill
        }
    }

    /// The Ask input row — the panel's persistent bottom composer. The one
    /// flexing element — chat-app convention: history scrolls above,
    /// typing happens at the bottom near the keyboard.
    @ViewBuilder
    private func inputRow(librarian: LibrarianState) -> some View {
        // Klein Blue identity (#1B59C2). Caret + trailing-slot glyph
        // (mic or send) read against this hue so the Ask field is
        // clearly differentiated from the Mango Search field above.
        // Body text stays white; only the accents are Klein.
        let klein = Color(hexString: "1B59C2")
        // The feather's Klein: cyan→Klein gradient in dark, solid Klein in light (`LibrarianPillChrome.accent`, live-26 (2)).

        // Item 1 — Messages behaviour: a PILL at one line, becoming a rounded
        // rect only as the text wraps. `askCornerRadius` = min(height/2,
        // singleLineHeight/2): at one line height≈52 → radius 26 = capsule
        // (matches the Search field); as it grows the radius stays pinned at 26
        // so it rounds-rects naturally. No line-counting; animates smoothly.
        let askShape = RoundedRectangle(cornerRadius: askCornerRadius, style: .continuous)
        // Item 4 — more separation from the (cream) panel. FILL: dark white@0.04
        // (byte-identical to the prior `ink.opacity(0.04)`); light a stronger dark
        // wash so the field reads. STROKE: the SHARED `restingFieldStroke` (adaptive
        // ink — dark = white / light = #232A2E, α0.22→0.04) — ws-librarian-cleanup
        // unified it with Search's resting stroke (one gradient, two instances).
        let askFill = Color(UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.04)
                : UIColor(Color(hexString: "232A2E")).withAlphaComponent(0.075)
        })
        let askStroke = Self.restingFieldStroke

        // Optical alignment — DERIVED from the text's LINE BOX (not container
        // padding, which lands off-centre because a line carries ascender/descender
        // space beyond the glyph). Feather centres on the FIRST line's box, the
        // trailing mic/send on the LAST line's box; at one line those coincide, so
        // both read centred with no special-casing. All values fall out of the font
        // line height, so they stay correct if the font/size changes.
        let askLineHeight = UIFont.systemFont(ofSize: ComposerMetrics.fieldFontSize, weight: .regular).lineHeight
        // TextField vertical padding chosen so a single line == the parity height
        // (52), removing the minHeight-forced extra space that decoupled the glyphs
        // from the text before.
        let askTextVPad = max(0, (LibrarianSurface.askSingleLineHeight - askLineHeight) / 2)
        // Centre of the top/bottom line box, measured from the field's top/bottom
        // edge (they're symmetric): at one line this is the field centre.
        let askLineCenter = askTextVPad + askLineHeight / 2
        // Feather is a 40pt frame, top-pinned in the row → offset its top so its
        // centre lands on line one's box centre.
        let featherTopInset = max(0, askLineCenter - 20)

        // Item 3 — TOP alignment so the feather (and the growing TextField) pin to
        // the FIRST line as the field wraps, rather than the whole row centring.
        // The trailing mic/send follow; adjusted below if that reads wrong.
        HStack(alignment: .top, spacing: 8) {
            // Librarian rebuild step 6 (T 12-21, open point 5: "Agreed") — the feather leaves the composer (it is the
            // Librarian's mark on the empty screen now); the plus sits here at rest, and moves up into the second row
            // while the field is in use (the Mac keeps it here).
            if isMacColumn || !composerSecondRow(librarian) {
                composerPlus(librarian: librarian)
                    .padding(.leading, max(0, rebuildSpacing.composerSidePadding - 4))
                    .padding(.top, max(0, featherTopInset + 2))
            } else {
                Color.clear.frame(width: max(0, rebuildSpacing.composerSidePadding - 8), height: 1)
            }

            TextField("Ask", text: Binding(
                get: { librarian.inputText },
                set: { librarian.inputText = $0 }
            ), prompt: LibrarianPillChrome.placeholder(askHint(librarian), pillTextScheme(glassLook.ask.grade)), axis: .vertical)   // live-26 (2); step 6: the hint names what's read
                .focused($isInputFocused)
                .accessibilityIdentifier("librarian.askField")   // step 6: the hint changes with the pill; tests find it by this
                .accessibilityLabel("Ask")                        // the field's name stays "Ask" (VoiceOver, the UI gates)
                .accessibilityHint(askHint(librarian))
                .font(.system(size: ComposerMetrics.fieldFontSize, weight: .regular))
                .foregroundStyle(AppearancePalette.ink)
                .tint(klein)
                // Leading 4 (+ the HStack's 8pt spacing) = 12pt from the
                // feather's frame to "Ask", matching the feather's 12pt gap to
                // the field's left edge so the glyph sits equidistant. Trailing
                // stays tight at 8 for the mic/send slot's compactness.
                .padding(.leading, 4)
                // Trailing clearance for the mic/send, which are now a
                // bottom-trailing OVERLAY (not an HStack sibling) — so the text
                // column stops before them at every height. Shared with Chat View.
                .padding(.trailing, ComposerMetrics.sendControlReserve)
                // Derived so a single line == the 52pt parity height (no minHeight
                // forcing → glyphs stay locked to the text line box).
                .padding(.vertical, askTextVPad)
                .lineLimit(1...4)
                .macReturnSends(focused: isInputFocused, enabled: sendIsEnabled(librarian: librarian)) { sendAsk(librarian: librarian) }

        }
        // live-24 — light text on a dense dark graded tint (the Siri-style pill), dark on a light one.
        .environment(\.colorScheme, pillTextScheme(glassLook.ask.grade))
        #if DEBUG
        .opacity(UserDefaults.standard.bool(forKey: "RenderHideText") ? 0 : 1)   // backdrop-only still (contrast)
        #endif
        // Height parity with the Search field (morphingField expandedH = 52) so
        // the two composers read as siblings. minHeight (not fixed) so Ask can
        // still grow with multi-line input.
        // minHeight 52 = single-line height (matches the Search field). No fixed
        // height and NO self-referential trailing frame, so the TextField drives
        // the height and it GROWS AND SHRINKS freely on every text change.
        .frame(minHeight: 52)
        // Item 1 — measure the live height to drive the Messages-style corner
        // (`askCornerRadius`). Read-only (feeds the corner, not the height), so no
        // ratchet. Grows/shrinks as the TextField wraps/unwraps (lineLimit 1...4).
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            #if DEBUG
            FreezeProbe.hit("ask.height", $0)
            #endif
            askFieldHeight = $0
        }
        .background { askBackground(fill: askFill, shape: askShape) }
        // Item 2 — mic/send/clear as a BOTTOM-TRAILING overlay (not an HStack
        // sibling). Optical: constrain the cluster to the LINE-BOX height and pin
        // it `askTextVPad` from the bottom, so the glyph centres on the LAST line's
        // box (derived — no magic number). At one line last == first, so it reads
        // centred; as the field grows it rides the last line. (Feather is top-
        // pinned on line one in the HStack above.)
        .overlay(alignment: .bottomTrailing) {
            // The SHARED inline send/mic control (was `askTrailingControls`; identical render).
            // Librarian-only pieces (feather, Klein glow, morphing corner, bounce) stay above/around.
            ComposerSendControls(
                text: Binding(get: { librarian.inputText }, set: { librarian.inputText = $0 }),
                sendEnabled: sendIsEnabled(librarian: librarian),
                onSend: { sendAsk(librarian: librarian) },
                dictationToken: "ask",
                isAnswering: router.chat.isOwnTurnBusy,   // ★ fix-up 3 (9) — Stop also during the library read
                onStop: { router.chat.stopAnswer() }
            )
            .frame(height: askLineHeight)
            .padding(.trailing, 10)
            .padding(.bottom, askTextVPad)
            // live-25 (1) — the × / send / mic / stop take the same light/dark side as the Ask text.
            .environment(\.colorScheme, pillControlsScheme(glassLook.ask.grade))
            #if DEBUG
            .opacity(UserDefaults.standard.bool(forKey: "RenderHideText") ? 0 : 1)   // backdrop-only still (contrast)
            #endif
        }
        // Whole-capsule tap target — single-tap focuses Ask from
        // anywhere on the pill (icons, the padded gap to the right of
        // the mode glyph, the trailing area before mic/send), not
        // just the TextField text region. The leading mode-glyph
        // Button and trailing send/mic Button consume their own taps
        // (`.buttonStyle(.plain)` does not propagate), so they still
        // fire correctly; this gesture only catches the "empty"
        // capsule regions.
        .contentShape(askShape)
        .onTapGesture {
            isInputFocused = true
        }
        // Item 1 — `askShape` = the Messages-style RoundedRectangle whose radius
        // is `askCornerRadius` (capsule at one line → rounded rect as it grows).
        // clip + stroke both use it; the focus glow (askComposer) uses the SAME
        // shape so they can't disagree (item 2). Stroke is the adaptive ink
        // gradient (dark = white lit-top-edge byte-identical; light = dark ink).
        .clipShape(askShape)
        .overlay(
            askShape.strokeBorder(askStroke, lineWidth: 1)
                // A rim that shows at rest replaces the resting stroke; a rim off at rest brings the stroke back.
                .opacity(glassLook.ask.rim.rest != .off && LibrarianSurfaceSpec.glassControls(dark: colorScheme == .dark) ? 0 : 1)
        )
    }

    /// Stable id for the bottom anchor used by the scroll-to-latest
    /// behavior. Sentinel string, not a real exchange id.
    private static let transcriptBottomAnchor = "_transcript_bottom"

    // MARK: - Ask chat lane (ChatSession)

    /// Bottom-anchor sentinel for the Ask chat transcript. Distinct from
    /// the pipeline transcript's anchor so the two scroll views never
    /// fight over the same id.
    private static let chatTranscriptBottomAnchor = "_chat_transcript_bottom"

    /// Ask-mode Librarian home — the landing surface when `isViewingActiveChat` is false; Back returns here from the
    /// transcript. The Mac column: its first-open state (and, while a chat is live, the current-chat pill). The iPhone:
    /// the launcher (`phoneLauncher`).
    @ViewBuilder
    private func librarianHome(librarian: LibrarianState) -> some View {
        if isMacColumn {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Reconciler status — a quiet line BENEATH the search field (which
                    // sits above this home), above the rest. Self-hiding on
                    // `isReconcilingSubstrate`; inserting/removing pushes the home
                    // down and back. No reserved space when absent.
                    if store.isReconcilingSubstrate {
                        reconcilerStatusLine()
                            .transition(.asymmetric(
                                insertion: .push(from: .top).combined(with: .opacity),
                                removal: .opacity))
                    }

                    // Librarian rebuild step 6 (open point 5) — the feather, out of the composer: the Librarian's mark on
                    // the empty screen. Today's styling; T art-directs the look (testing builds: long-press for its spacing).
                    librarianMark
                    macEmptyState   // D fix-up F4 — not the phone's launcher (the final design comes from the study)

                    // Active-chat pill — the one-tap breadcrumb back into the
                    // live conversation. Only when the chat has messages
                    // ("one pill at a time" — the single live session).
                    if !router.chat.messages.isEmpty {
                        activeChatPill()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.35), value: store.isReconcilingSubstrate)
            }
        } else {
            phoneLauncher()
        }
    }

    /// Part H (T's rulings 1–2, "frame 4") — the iPhone launcher: the recent chats as rows under a "Recent" label with
    /// "All chats" at its right; the Ask composer below (mounted by the caller) always starts a new chat. No tiles, no
    /// current-chat pill. Whole rows only, nothing scrolls: as many recent chats as fit the panel's height at this
    /// position (measured, at least one when any chat exists). The top position shows the same parts in the same
    /// order plus the feather and more rows; at half the feather shows only when there are no chats (with rows it
    /// would take a row's room).
    @ViewBuilder
    private func phoneLauncher() -> some View {
        let chats = router.chatStore.chats
        let showsMark = panelModel.state == .full || chats.isEmpty
        let hasTop = showsMark || store.isReconcilingSubstrate
        GeometryReader { geo in
            let topBlock = hasTop ? launcherTopHeight + 14 : 0   // 14 = the stack's spacing
            let room = geo.size.height - 32 - topBlock - recentHeaderHeight   // 32 = the vertical padding
            let fits = Int(((room + 0.5) / max(recentRowHeight, 1)).rounded(.down))
            let count = chats.isEmpty ? 0 : min(chats.count, max(1, fits))
            VStack(alignment: .leading, spacing: 14) {
                if hasTop {
                    VStack(alignment: .leading, spacing: 14) {
                        // Reconciler status (as the Mac's home): self-hiding on `isReconcilingSubstrate`.
                        if store.isReconcilingSubstrate {
                            reconcilerStatusLine()
                                .transition(.asymmetric(
                                    insertion: .push(from: .top).combined(with: .opacity),
                                    removal: .opacity))
                        }
                        if showsMark { librarianMark }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if abs(launcherTopHeight - h) > 0.5 { launcherTopHeight = h }
                    }
                }
                if !chats.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        recentHeader
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                if abs(recentHeaderHeight - h) > 0.5 { recentHeaderHeight = h }
                            }
                        ForEach(chats.prefix(count)) { chat in
                            recentChatRow(chat)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                    if abs(recentRowHeight - h) > 0.5 { recentRowHeight = h }
                                }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.35), value: store.isReconcilingSubstrate)
        }
        .task { await router.chatStore.loadIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("librarian.launcher")
    }

    /// Part H — "Recent", with "All chats" at its right (the Mac home's section-label and "All chats" styling).
    private var recentHeader: some View {
        HStack(spacing: 6) {
            Text("Recent".uppercased())
                .font(appFont.font(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button { openChatHistory() } label: {
                Text("All chats")
                    .font(appFont.font(size: 13, weight: .medium))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("librarian.allChats")
        }
    }

    /// Part H — one recent chat (the Mac home's recent-chat row: title, how long ago, a hairline above; a 44 pt row).
    private func recentChatRow(_ chat: Chat) -> some View {
        Button { openChat(chat) } label: {
            HStack(spacing: 8) {
                Text(ChatsEntryBody.displayTitle(chat))
                    .font(appFont.font(size: 15, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 4)
                ChatAnswerWaitingMark(chatID: chat.id)   // ★ amend 12-28e — an answer arrived while it wasn't open
                Text(chat.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))
                    .font(appFont.font(size: 12, relativeTo: .caption1))
                    .monospacedDigit()
                    .foregroundStyle(AppearancePalette.ink.opacity(0.45))
            }
            .frame(minHeight: 44)
            .overlay(alignment: .top) { Rectangle().fill(AppearancePalette.ink.opacity(0.08)).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .chatRowMenu(chat)   // ★ fix-up 3 (1.6) — the long-press menu of every list of chats
        .accessibilityIdentifier("librarian.recentChat")
    }

    /// ws-substrate — the reconciler's ambient signal, replacing the invisible
    /// glow. A quiet status line: an animated SF Symbol (built-in
    /// `.variableColor`, NOT a shimmer — shimmer is reserved for THE LEVER) plus
    /// STATIC text. Says "search works, results are still filling in" — never
    /// "wait". Signal = TEXT + MOTION (colorblind-safe; no hue carries meaning).
    /// Baked defaults, no tuner.
    private func reconcilerStatusLine() -> some View {
        HStack(spacing: 7) {
            // ellipsis — NOT sparkles/wand/magic iconography. App-wide ban:
            // sparkles has become the industry's "AI" shorthand and reads as an
            // empty promise; the Librarian is patient legible work, not performed
            // wonder. Dots fill in sequence via the built-in variableColor
            // animation — punctuation that reads as "ongoing" and nothing else.
            // NOT a shimmer (shimmer is reserved for THE LEVER).
            WorkingEllipsis()   // Mac: stepped, not a per-frame effect (Mac perf audit)
                .font(.system(size: 12))
                .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            // No trailing "…" — the glyph IS the ellipsis; the copy would say it twice.
            Text("Still adding older items")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Active-chat pill on the Mac column's home (Part H removed it from the iPhone launcher). Body tap resumes the live
    /// `router.chat`; trailing × opens the keep/discard dialog. Title
    /// tracks `displayTitle` (FM title once it lands, truncation
    /// fallback before).
    @ViewBuilder
    private func activeChatPill() -> some View {
        // ws-librarian — pinned-chat pill height. Was vertical-10 (T: "very
        // skinny, almost easy to ignore"); bumped so it holds its own against the
        // launchpad tiles above. Baked default, no tuner — height is the only
        // thing out of step; the rest of the visual vocabulary is unchanged.
        let verticalPadding: CGFloat = 16
        let isPinned = store.nodePinned(forChatID: router.chat.id) != nil
        return HStack(spacing: 10) {
            Button {
                #if DEBUG
                GauntletMetrics.shared.markOpen()   // perf gate: re-open timing
                #endif
                // Resume the chat: raise to full so the transcript shows
                // (transcript ⟺ isViewingActiveChat && expanded), never a
                // blank half. BUG 5 (A) — flip the mount-gate one runloop tick
                // LATER so ChatTranscript mounts after the spring starts, not
                // during it. (Instrumentation proved the mount is ~4ms and not
                // the cause; the crawl was the spring DURATION — fixed in
                // LibrarianPanelBehavior. Kept because it's correct + harmless.)
                panelModel.expandToFull(animated: true)
                Task { @MainActor in isViewingActiveChat = true }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hexString: "00BFFF"))
                    Text(router.chat.displayTitle)
                        .font(appFont.font(size: 14, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(AppearancePalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Resume chat: \(router.chat.displayTitle)")

            // ws-chat-lane — pin the active chat to a node. The THIRD entry point
            // (full chat toolbar + Chats-list context menu are the others): SAME
            // `PinChatSheet`, SAME `pin`/`pin.fill` glyph, pinned state from the
            // SAME derived source (`nodePinned`) — no third path, no local flag.
            // Shape not hue (colorblind-safe).
            Button {
                router.chat.flush()   // persist so the chat resolves in the node's entry
                showingLibrarianPinSheet = true
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 16))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPinned ? "Change pinned entry" : "Pin chat to an entry")

            Button {
                if isPinned {
                    // A pinned chat is already persisted AND has a home on a node,
                    // so "clear or delete?" would be the app forgetting what it was
                    // just told. Clear the pill immediately — Delete stays available
                    // from the Chats list, where the pinned-chat warning lives. This
                    // also removes the pill's unguarded destructive path.
                    router.chat.startNew()
                } else {
                    showChatDisposition = true
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPinned ? "Clear chat from here" : "Clear or delete chat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, verticalPadding)
        .background(AppearancePalette.ink.opacity(0.06))
        .clipShape(Capsule())
    }

    @ViewBuilder
    private func retrievalList(nodeIDs: [String]) -> some View {
        let nodes = nodeIDs.compactMap { id in
            store.nodes.first { $0.id == id }
        }

        if nodes.isEmpty {
            Text("No matches.")
                .font(appFont.font(size: 15, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(nodes) { node in
                    Button {
                        router.pendingNodeNavigationID = node.id
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(node.title)
                                .font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(AppearancePalette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if !node.summary.isEmpty {
                                Text(node.summary)
                                    .font(appFont.font(size: 14, relativeTo: .subheadline))
                                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(2)
                            }

                            Text(node.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(appFont.font(size: 12, relativeTo: .caption1))
                                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(AppearancePalette.ink.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Research mode (c8)


    // MARK: - Scope (read-only room label — Brief AB2; the chip row is deleted)

    /// Brief AB2 — the read-only room label that REPLACED the scope-chip row. Plain
    /// secondary text, no chip styling, no tap target, no gesture conflict — it only
    /// tells the user which room the Ask will search. The room is `selectedScope`,
    /// set once from the host when the sheet opened (`seedScopeFromHostIfNeeded`).
    @ViewBuilder
    private func scopeRoomLabel(librarian: LibrarianState) -> some View {
        Text(isMacColumn ? macScopeLine(librarian.selectedScope) : scopeRoomText(librarian.selectedScope))
            .font(appFont.font(size: 12, weight: .medium, relativeTo: .caption1))
            .foregroundStyle(AppearancePalette.ink.opacity(0.45))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .accessibilityLabel("Searching \(scopeRoomText(librarian.selectedScope))")
        // Deliberately NOT a Button — non-interactive by design (Brief AB2).
    }

    /// Brief AB2 — the room's human label: "Your notes" (user corpus) / "Sample
    /// library" / "Journal" / a collection's name.
    private func scopeRoomText(_ scope: CanvasScope) -> String {
        switch scope {
        case .corpus:
            return "Your library"
        case .collection(let id):
            if id == NodeCollection.journalID { return "Journal" }
            return store.collections.first { $0.id == id }?.name ?? "Collection"
        case .nodeIDs(let ids):
            return ids == store.sampleNodeIDs ? "Sample Library" : "Selected entries"
        }
    }

    // MARK: - First-run callouts (Brief AG3/AG4)

    /// The Sample Library room gets `librarian.sample`; every other room (the user's library,
    /// Journal, a collection) gets `librarian.intro`.
    private var librarianCalloutForRoom: FirstRunCalloutKey {
        if case .nodeIDs(let ids) = router.librarian.selectedScope, ids == store.sampleNodeIDs {
            return .librarianSample
        }
        return .librarianIntro
    }

    private func scheduleLibrarianCallout() {
        calloutTask?.cancel()
        guard activeCallout == nil, !librarianCalloutForRoom.hasShown else { return }
        calloutTask = Task { @MainActor in
            try? await Task.sleep(for: FirstRunCalloutTiming.beat)
            let key = librarianCalloutForRoom
            guard !Task.isCancelled, activeCallout == nil, !key.hasShown,
                  panelModel.state == .half || panelModel.state == .full else { return }
            activeCallout = key
        }
    }

    private func finishLibrarianCallout(_ key: FirstRunCalloutKey) {
        key.markShown()
        if activeCallout == key { activeCallout = nil }
    }

    /// `librarian.sample` tap-to-send. The card promises "Ask this LIBRARY", and the questions
    /// only resolve against the sample's entries — so the send runs in Library mode (the
    /// persisted default is Private). Same path as the composer's send.
    /// ★ Review s69e (finding 1) — the same check as the Ask bar's send (`LibrarianState.send`): nothing opens unless it starts.
    private func sendCalloutQuestion(_ question: String, librarian: LibrarianState) {
        librarian.send(question, typed: false, store: store, chat: router.chat, newChat: askOpensNewChat) {
            // Review fix 16 — the new chat (if one starts) first, then its switch: the chat that was bound before keeps its own.
            startNewChatIfFromLauncher()
            librarian.bindChat(router.chat)
            librarian.corpusAware = true
            isViewingActiveChat = true
            panelModel.expandToFull(animated: true)
        }   // review s69 — bound to this chat, as the Ask bar
    }

    /// Seeds `selectedScope` from the host the first time the surface
    /// appears in that host. Tracks the last-seeded host key on
    /// `LibrarianState` so within a single host the user's explicit
    /// chip selection survives remounts. Crossing into a different
    /// host (Corpus → Reading collection, say) re-seeds.
    /// Mac batch D3 — the Librarian as the Mac's column (no FloatingPanel): header, no in-panel search, scope follows.
    /// E fix-up 3 (H4) — on the Mac, Settings from here (the gear, "Manage models", the web-search and no-model notices)
    /// opens as the right slide-out at its section, in place of this panel; elsewhere the sheet, as before.
    private var macSettingsAsPanel: Binding<SettingsView.Presentation?> {
        #if targetEnvironment(macCatalyst)
        .constant(nil)   // the panel opens from `settingsPresentation`'s onChange
        #else
        $settingsPresentation
        #endif
    }
    private var isMacColumn: Bool { proxy == nil }

    /// E fix-up 6 (M8) — the panel is showing the toolbar Search's results (not a chat, the field not empty).
    private func macIsSearching(_ librarian: LibrarianState) -> Bool {
        isMacColumn && !isViewingActiveChat && !librarian.searchText.isEmpty
    }

    /// D3 — "Librarian" and its Library/General switch, where the phone's grabber is. Batch E2 (T's v3 pick): its glyph
    /// (the Ask field's feather) · "Librarian" · Library/General · New chat · Chat history; the scope line below.
    private func macColumnHeader(librarian: LibrarianState) -> some View {
        HStack(spacing: 10) {
            if isViewingActiveChat || showingChatHistory || macIsSearching(librarian) {
                // G5 — ‹ back to the panel's home (the first-open state) from a chat or the history; sweep 1 · N9: also
                // from Search (it ends the search: the field clears).
                Button { macGoHome() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).frame(width: 24, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .help("Back to the Librarian's home")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("macLibrarianBack")
            } else {
                Image("AirPadLogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(LibrarianPillChrome.accent(colorScheme))
                    .accessibilityHidden(true)
            }
            if macIsSearching(librarian) {
                // E fix-up 6 (M8) [T: "let's add that and see how it goes"] — searching, the header says so: "Search"
                // and the query (cut short at the end), back to "Librarian" in the Ask state.
                HStack(spacing: 6) {
                    Text("Search")
                        .font(appFont.font(size: 17, weight: .bold))
                        .foregroundStyle(AppearancePalette.ink)
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Text(librarian.searchText)
                        .font(appFont.font(size: 15))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .layoutPriority(-1)
                .accessibilityIdentifier("macLibrarianSearchTitle")
            } else {
            // The title gives way first: at the narrowest panel it's left out rather than cut to "…".
            ViewThatFits(in: .horizontal) {
                Text(showingChatHistory && !isViewingActiveChat ? "Chats" : "Librarian")
                    .font(appFont.font(size: 17, weight: .bold))
                    .foregroundStyle(AppearancePalette.ink)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Color.clear.frame(width: 0, height: 0)
            }
            .layoutPriority(-1)
            }
            Spacer(minLength: 4)
            corpusModeToggle(librarian: librarian)
            // D fix-up F4 — chat history and a new chat in the header (the phone's bottom Back bar is gone on the Mac).
            Button {
                // Part H (T's ruling 6) — a new chat, as on the phone: the launcher's rule is the same on both.
                router.chat.startNew()
                isViewingActiveChat = false
            } label: { Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .medium)).frame(width: 26, height: 26) }
            .buttonStyle(.plain)
            .foregroundStyle(AppearancePalette.ink.opacity(isViewingActiveChat ? 0.7 : 0.3))
            .disabled(!isViewingActiveChat)
            .help("New chat")
            .accessibilityLabel("New chat")
            .accessibilityIdentifier("macLibrarianNewChat")
            // G5 — the history shows IN the panel (was a menu + the Chats sheet); a second click goes back.
            // Sweep 1 · N9: from Search it ends the search and shows the chats. N10 [T]: the chats glyph (the sidebar's
            // "Chats" bubble), not a clock (the sidebar's clock is Recents).
            Button {
                if showingChatHistory && !isViewingActiveChat && !macIsSearching(librarian) { macGoHome() } else { showChatHistory() }
            } label: {
                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26)
                    .background(Circle().fill(AppearancePalette.ink.opacity(showingChatHistory && !isViewingActiveChat ? 0.12 : 0)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppearancePalette.ink.opacity(0.7))
            .help("Chats")
            .accessibilityLabel("Chats")
            .accessibilityAddTraits(showingChatHistory && !isViewingActiveChat ? .isSelected : [])
            .accessibilityIdentifier("macLibrarianHistory")
            #if targetEnvironment(macCatalyst)
            // E fix-up 5 (L5) — column / floating (was G5's "widen for reading").
            MacPanelFloatSwitch()
            #endif
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macLibrarianHeader")
        .onChange(of: isViewingActiveChat) { _, inChat in if inChat { showingChatHistory = false } }
    }

    /// D fix-up F4 / Part H — a chat picked from the recent rows, All chats, a search result or a request continues
    /// here: the Mac's column, the iPhone's panel (raised to the top position, unless `movePanel` is false — a request:
    /// ContentView brings the panel up, the library first when the Dashboard / Recents had it put away).
    private func openChat(_ chat: Chat, movePanel: Bool = true) {
        // The live chat is already here (maybe mid-answer): don't swap it for its saved copy.
        if chat.id != router.chat.id { router.chat.load(chat) }
        router.librarian.searchText = ""   // G5 — from a search result: the chat, not the results
        showingChatHistory = false
        if isMacColumn {
            isViewingActiveChat = true
            return
        }
        #if DEBUG
        GauntletMetrics.shared.markOpen()   // perf gate: re-open timing (was the current-chat pill's)
        #endif
        let raised = panelModel.state == .half || panelModel.state == .full
        openedChat = OpenedChat(id: chat.id, room: raised ? scopeRoomText(hostScope) : nil)
        if movePanel {
            // As the current-chat pill did: raise to full so the transcript shows, and flip the mount gate one runloop
            // tick later (BUG 5 (A)) so the transcript mounts after the spring starts.
            panelModel.expandToFull(animated: true)
            Task { @MainActor in isViewingActiveChat = true }
        } else {
            isViewingActiveChat = true
        }
    }

    /// Part H — the launcher's "All chats": the list at the top position (the half position is the launcher's).
    private func openChatHistory() {
        showChatHistory()
        if !isMacColumn { panelModel.expandToFull(animated: true) }
    }

    /// G5 — the panel's home (the first-open state); the chat stays (the composer starts the next one).
    private func macGoHome() {
        isViewingActiveChat = false
        showingChatHistory = false
        router.librarian.searchText = ""   // sweep 1 · N9 — ‹ from Search ends the search
    }

    private func showChatHistory() {
        isViewingActiveChat = false
        showingChatHistory = true
        router.librarian.searchText = ""   // sweep 1 · N9 — the chats, not the results (the results outrank history)
    }

    /// G5 / Part H — every way into the chats (the Mac sidebar's Chats, the Dashboard's bubble, an entry's pinned chat,
    /// `-OpenChatsList`) arrives here as a route; handled once, also when the panel mounts for it. The panel itself is
    /// brought up by ContentView.
    private func handleChatPanelRequest() {
        guard let req = router.chatPanelRequest, req.serial > router.chatPanelHandledSerial else { return }
        router.chatPanelHandledSerial = req.serial
        switch req.route {
        case .history:
            showChatHistory()
        case .chat(let id):
            Task { @MainActor in
                await router.chatStore.loadIfNeeded()
                if let chat = router.chatStore.chats.first(where: { $0.id == id }) { openChat(chat, movePanel: false) } else { showChatHistory() }
            }
        }
    }

    /// G5 / Part H — All chats, in the panel. The iPhone: under the same small-caps label as the launcher's "Recent";
    /// Back (the row below the composer) returns to the launcher.
    @ViewBuilder private var chatHistoryView: some View {
        if isMacColumn {
            MacChatHistory(onOpen: { openChat($0) })
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("All chats".uppercased())
                    .font(appFont.font(size: 11, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                MacChatHistory(onOpen: { openChat($0) }, proxy: proxy)
            }
        }
    }

    /// G5 — chats whose title or words match the search (Mac: the results show in the panel, so a chat opens there).
    @ViewBuilder private func macChatSearchMatches(_ query: String) -> some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits = q.count < 2 ? [] : router.chatStore.chats.filter { chat in
            ChatsEntryBody.displayTitle(chat).localizedCaseInsensitiveContains(q)
                || chat.messages.contains { $0.role != .activity && $0.text.localizedCaseInsensitiveContains(q) }
        }.prefix(5)
        if !hits.isEmpty {
            Text("CHATS")
                .font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2))
                .tracking(0.8)
                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                .padding(.top, 4)
            ForEach(Array(hits)) { chat in
                Button { openChat(chat) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 12)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        Text(ChatsEntryBody.displayTitle(chat))
                            .font(appFont.font(size: 13))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(chat.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))
                            .font(appFont.font(size: 12)).monospacedDigit()
                            .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("macSearchChat")
            }
        }
    }

    /// Batch E2 — the first open (no chat yet), T's v3 pick: one line on what it does, a few questions to try (they ask
    /// in Library mode, about the place the Librarian reads), the recent chats.
    /// Step 6 — the feather as the empty screen's mark.
    @State private var showMarkSpacing = false
    private var librarianMark: some View {
        Image("AirPadLogo")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: rebuildSpacing.markSize, height: rebuildSpacing.markSize)
            .foregroundStyle(LibrarianPillChrome.accent(pillTextScheme(glassLook.ask.grade)))
            .frame(maxWidth: .infinity)
            .offset(y: rebuildSpacing.markTopOffset)
            .accessibilityHidden(true)
            .accessibilityIdentifier("librarian.mark")
            .onLongPressGesture { if RebuildSpacing.tunable { showMarkSpacing = true } }
            .sheet(isPresented: $showMarkSpacing) { RebuildSpacingSheet(group: .mark) }
    }

    private var macEmptyState: some View {
        let librarian = router.librarian
        return VStack(alignment: .leading, spacing: 10) {
            Text("Ask about anything in your library, or anything at all. Answers link back to the entries they come from.")
                .font(appFont.font(size: 13.5))
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            if !macHideTry {
            macSectionLabel("Try") { macHideTry = true }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(macTryQuestions(librarian.selectedScope), id: \.self) { q in
                    Button { sendCalloutQuestion(q, librarian: librarian) } label: {
                        Text(q)
                            .font(appFont.font(size: 13))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppearancePalette.ink.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(AppearancePalette.ink.opacity(0.12), lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .pointerHover(cornerRadius: 10)
                    .disabled(librarian.askUnavailable)
                    .accessibilityIdentifier("macLibrarianTry")
                }
            }
            }
            let chats = router.chatStore.chats
            if !chats.isEmpty && !macHideRecent {
                macSectionLabel("Recent chats") { macHideRecent = true }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chats.prefix(3)) { chat in
                        Button { openChat(chat) } label: {
                            HStack(spacing: 8) {
                                Text(ChatsEntryBody.displayTitle(chat))
                                    .font(appFont.font(size: 13))
                                    .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                ChatAnswerWaitingMark(chatID: chat.id)   // ★ amend 12-28e
                                Text(chat.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))
                                    .font(appFont.font(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                            }
                            .padding(.vertical, 7)
                            .overlay(alignment: .top) { Rectangle().fill(AppearancePalette.ink.opacity(0.08)).frame(height: 1) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .chatRowMenu(chat)   // ★ fix-up 3 (1.6) — the long-press / right-click menu of every list of chats
                        .accessibilityIdentifier("macLibrarianRecentChat")
                    }
                    Button { showChatHistory() } label: {   // G5 — the history, in the panel
                        HStack {
                            Text("All chats").font(appFont.font(size: 13, weight: .medium))
                            Spacer(minLength: 4)
                            Text("\(chats.count) ›").font(appFont.font(size: 12)).monospacedDigit()
                        }
                        .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                        .padding(.vertical, 7)
                        .overlay(alignment: .top) { Rectangle().fill(AppearancePalette.ink.opacity(0.08)).frame(height: 1) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("macLibrarianAllChats")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macLibrarianEmpty")
    }

    /// A section's small-caps label; G6 — with a quiet "Hide" at its end (View › Librarian brings it back).
    private func macSectionLabel(_ title: String, hide: (() -> Void)? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(appFont.font(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let hide {
                Button("Hide", action: hide)
                    .buttonStyle(.plain)
                    .font(appFont.font(size: 11.5))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    .help("Hide \(title.lowercased()) (View › Librarian shows it again)")
                    .accessibilityLabel("Hide \(title)")
                    .accessibilityIdentifier("macLibrarianHide.\(title)")
            }
        }
        .padding(.top, 8)
    }

    /// E2 — questions that fit the place: the Sample Library's own (its first-run card), one entry, a collection, the
    /// whole library.
    private func macTryQuestions(_ scope: CanvasScope) -> [String] {
        switch scope {
        case .nodeIDs(let ids) where ids == store.sampleNodeIDs:
            return FirstRunCalloutKey.librarianSample.content.actions
        case .nodeIDs(let ids) where ids.count == 1:
            return ["Summarise this entry", "What else in my library connects to this?", "What does this entry leave open?"]
        case .collection(let id):
            let name = scopeRoomText(scope)
            return id == NodeCollection.journalID
                ? ["What keeps coming up in my Journal?", "Summarise my recent Journal entries", "How have my moods changed lately?"]
                : ["What's in \(name)?", "Summarise \(name)", "What keeps coming up in \(name)?"]
        default:
            return ["What are the main topics in my library?", "Summarise my most recent entries", "What keeps coming up in my Journal?"]
        }
    }

    /// D3 — the scope line follows the place: the open entry, a collection, or the whole library.
    private func macScopeLine(_ scope: CanvasScope) -> String {
        switch scope {
        case .corpus: return "Reading your whole library"
        case .collection: return "Reading " + scopeRoomText(scope)
        case .nodeIDs(let ids):
            if ids == store.sampleNodeIDs { return "Reading the Sample Library" }
            if ids.count == 1, let id = ids.first, let n = store.nodes.first(where: { $0.id == id }) {
                return "Reading “\(n.title.isEmpty ? "Untitled" : n.title)”"
            }
            return "Reading the selected entries"
        }
    }

    private func seedScopeFromHostIfNeeded(librarian: LibrarianState) {
        let key = hostScope.key
        guard librarian.lastSeededHostKey != key else { return }
        librarian.selectedScope = hostScope
        librarian.lastSeededHostKey = key
    }

    /// Brief AH2 — a chat belongs to the room it was started in. Called when the sheet
    /// is RAISED (not on bare canvas navigation): if the live chat's room differs from
    /// the room the Librarian is now open in, start a fresh chat (the outgoing one is
    /// already persisted in Chats, tagged with its room). A nil room = an unstamped
    /// chat (fresh launch / never opened here) → adopt this room. Same room → resume.
    /// Because the carried candidate list is keyed to the chat id, a fresh chat can
    /// never inherit the previous room's candidates.
    private func reconcileChatRoom(librarian: LibrarianState) {
        let roomLabel = scopeRoomText(hostScope)
        // Part H — a chat the user opened (recent row, All chats, an entry's pinned chat) stays in the room it was opened
        // in, whatever room it was started in; the first raise after a request adopts the room it's raised in. Moving
        // to another room and raising there starts a fresh chat, as AH2 does for every chat.
        if let opened = openedChat, opened.id == router.chat.id {
            if opened.room == nil { openedChat?.room = roomLabel; return }
            if opened.room == roomLabel { return }
            openedChat = nil
        }
        if router.chat.room == nil {
            router.chat.room = roomLabel
        } else if router.chat.room != roomLabel {
            router.chat.reset()          // flushes the outgoing chat, keeping its room tag
            router.chat.room = roomLabel
            isViewingActiveChat = false  // land on the composer, not the prior transcript
        }
    }

    // MARK: - Animations

    private func startWhisperCycle() {
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            cycleWhisper()
        }
    }

    private func cycleWhisper() {
        withAnimation(.easeInOut(duration: 0.6)) {
            textOpacity = 0
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let count = activeWhispers.count
            guard count > 0 else { return }
            currentWhisperIndex = (currentWhisperIndex + 1) % count

            withAnimation(.easeInOut(duration: 0.6)) {
                textOpacity = 0.55
            }
        }
    }
}

// MARK: - Search result rows

/// MATCHES row — node title prominently, scope/tag hint underneath.
/// Tap-through wiring lands in C3; visual stub today renders title +
/// summary preview without navigation.
/// #3 (search-navigates-by-view) — two-target wrapper for a search result row.
/// The body is a large tap target that **focuses the node in the user's current
/// view** (`onFocus` → `router.requestFocus`); the tail "Open" button
/// **pushes the Detail view** (`onOpen` → `openNode`). Search never switches
/// view mode — see `ws-instant-search.md` § NAVIGATION BEHAVIOUR ON TAP. Used
/// by both MATCHES and RELATED rows so the two targets stay consistent.
private struct SearchResultRow<Label: View>: View {
    let onFocus: () -> Void
    let onOpen: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onFocus) { label() }
                .buttonStyle(.plain)
            Button(action: onOpen) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in detail view")
        }
    }
}

private struct SearchMatchRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let node: Node
    /// Entry-BODY hit → a pull quote around the match. nil for title/summary/tag
    /// hits, where the row falls back to the node summary.
    var snippet: String? = nil

    private var displaySnippet: String {
        if let snippet, !snippet.isEmpty { return snippet }
        if let s = node.substrateSummary, !s.isEmpty { return MarkdownPlain.label(s) }   // live-29 (B4)
        return MarkdownPlain.label(node.summary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(node.title.isEmpty ? "Untitled" : node.title)
                .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.95))
                .lineLimit(1)
            if !displaySnippet.isEmpty {
                Text(displaySnippet)
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

/// IMAGE result row for a directly-picked HERO hit — the hero thumbnail, resolved
/// via the store's `coverImageURL` (the SAME source the hero banner uses), with the
/// matched OCR text as caption. Same shape as `SearchImageRow`; a hero just has no
/// `GalleryItem`, so the thumbnail loads from `coverImageRelativePath`.
private struct SearchHeroRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let node: Node
    let matchedText: String
    @Environment(CorpusStore.self) private var store
    @State private var image: UIImage? = nil

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Rectangle().fill(AppearancePalette.ink.opacity(0.08))
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(AppearancePalette.ink.opacity(0.3))
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title.isEmpty ? "Untitled" : node.title)
                    .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.95))
                    .lineLimit(1)
                Text(matchedText)
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .task(id: node.coverImageRelativePath) {
            guard let url = await store.coverImageURL(for: node) else { return }
            // live-16 — a 52 pt thumbnail: decoded at that size through the ONE shared cache (was the full original).
            guard let key = DisplayImageCache.coverKey(node) else { return }
            image = await DisplayImageCache.shared.loadWhenReady(path: key, url: url, pixels: Int(52 * DisplaySize.scale))   // Hero theme fix · 5
        }
    }
}

/// IMAGE result row — the gallery thumbnail (reusing `GalleryItemTile`'s own
/// resolve+decode; no second thumbnail path) with the matched OCR text as a
/// caption beneath. The picture is a better preview than a text snippet.
/// ★ TAP RULING (flagged for T): opens the NODE DETAIL, same as every other row.
/// Alternatives — the gallery entry, or the lightbox at this image — are
/// defensible; this is the simplest.
private struct SearchImageRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let node: Node
    let entry: NodeItem
    let galleryItem: GalleryItem
    let matchedText: String

    var body: some View {
        HStack(spacing: 10) {
            GalleryItemTile(galleryItem: galleryItem, nodeID: node.id, parentItem: entry)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title.isEmpty ? "Untitled" : node.title)
                    .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.95))
                    .lineLimit(1)
                Text(matchedText)
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

/// RELATED row — node title above, NLTokenizer-extracted pull quote
/// from the matched block below. Pull quote is pre-trimmed and
/// length-capped at compute time so the row stays bounded.
private struct SearchRelatedRow: View {
    let node: Node
    let snippet: String
    /// Brief BF — a cited-source row follows the app-wide Font (Librarian sources).
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(node.title.isEmpty ? "Untitled" : node.title)
                .font(appFont.font(size: 15, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.95))
                .lineLimit(1)
            if !snippet.isEmpty {
                Text(snippet)
                    .font(appFont.font(size: 13))
                    .italic()
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

/// Re-applies a peekProgress-derived opacity over BUILD-ONCE content. Parent builds the
/// content once and stores it; only this wrapper re-evaluates per frame (it observes the
/// isolated MorphProgressModel) and all it does is change `.opacity()` — a cheap
/// composite, NOT a rebuild. This keeps the SolarFlareMaterial blur + the chrome out of
/// the per-frame path.
private struct PeekFadeLayer<Content: View>: View {
    // @Observable: reads `progress.peekProgress` in body, so ONLY this leaf
    // re-evaluates per frame — the surface body holding the model does not.
    let progress: MorphProgressModel
    let content: Content
    var body: some View {
        content.opacity(max(0, (progress.peekProgress - 0.5) / 0.5))
    }
}

/// Hands the live per-frame peekProgress to a builder in an ISOLATED subtree. Only this
/// view re-evaluates per frame; the parent body does not (it doesn't observe the morph
/// model). Used by the morphing field, which genuinely needs the continuous value.
private struct PeekProgressReader<V: View>: View {
    // @Observable: only this isolated subtree re-evaluates per frame.
    let progress: MorphProgressModel
    @ViewBuilder let build: (CGFloat) -> V
    var body: some View { build(progress.peekProgress) }
}


private extension View {
    /// The panel's scroll tracking, when there is a FloatingPanel (not in the Mac's Librarian column).
    @ViewBuilder func scrollTracking(_ proxy: FloatingPanelProxy?) -> some View {
        if let proxy { self.floatingPanelScrollTracking(proxy: proxy) } else { self }
    }
}

#if DEBUG
extension Notification.Name {
    /// Mac D fix-up B1 — `-MacSettingsSelfTest`: open Settings from the Librarian's own sheet.
    static let debugOpenLibrarianSettings = Notification.Name("debugOpenLibrarianSettings")
}
#endif

#if targetEnvironment(macCatalyst)
/// E fix-up 6 (M8) — the Search state's mango (`#E8820A`, the iPhone's Search colour) fade at the top of the Librarian
/// panel: `strength` at the top edge, eased out to nothing at `height` pt. T tunes both by eye in Settings › About ›
/// Mac feel (testing) (builds with DEVSWITCHES); an App Store archive draws the defaults.
struct MacSearchFade: View {
    #if DEBUG || DEVSWITCHES
    @AppStorage(MacFeelSwitches.searchFadeStrengthKey) private var strength = MacFeelSwitches.searchFadeStrengthDefault
    @AppStorage(MacFeelSwitches.searchFadeHeightKey) private var height = MacFeelSwitches.searchFadeHeightDefault
    #else
    private let strength = MacFeelSwitches.searchFadeStrengthDefault
    private let height = MacFeelSwitches.searchFadeHeightDefault
    #endif

    var body: some View {
        let mango = Color(hexString: "E8820A")
        LinearGradient(stops: (0...8).map { i in
            let t = Double(i) / 8
            return .init(color: mango.opacity(strength * pow(1 - t, 2)), location: t)   // eased: no visible stop line
        }, startPoint: .top, endPoint: .bottom)
        .frame(height: max(0, height))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
