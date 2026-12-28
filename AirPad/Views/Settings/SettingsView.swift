import SwiftUI

struct SettingsView: View {

    /// Brief AF3 / AJ — a submenu Settings can open PUSHED-to on appear. `.webSearch`
    /// = the Librarian's no-Brave-key notice; `.models` = the model chip's "Manage
    /// models". (AJ2: the deep link now PUSHES the submenu, it no longer scrolls.)
    enum Anchor: Hashable { case webSearch, models, library, claude }   // claude: vision amend (c), a key error's one tap   // library: sweep 2c · 2.5 (the self-test's deep link)

    /// Brief AM3 — a value-identified presentation, so hosts present via `.sheet(item:)`
    /// instead of a `.sheet(isPresented:) { SettingsView(initialAnchor: separateState) }`
    /// pair. That pair DESYNCED: the separate anchor `@State` read `nil` when the sheet
    /// content closure evaluated, so the model-chip deep link landed on the Settings ROOT
    /// (reproduced by `ManageModelsRepro`). `.sheet(item:)` hands the closure the exact
    /// presented value, so the anchor can't be lost.
    struct Presentation: Identifiable {
        let anchor: Anchor?
        var id: String { anchor.map { "\($0)" } ?? "root" }
        static let root = Presentation(anchor: nil)
        static func at(_ anchor: Anchor) -> Presentation { Presentation(anchor: anchor) }
    }

    /// Which submenu to push on open (nil = the top-level list). Default keeps every
    /// existing `SettingsView()` call site unchanged.
    var initialAnchor: Anchor? = nil

    /// Brief AJ1 — the submenu destinations (iOS-Settings-style navigation).
    enum Dest: Hashable {
        case library, tags, models, webSearch, librarian, appearance, privacy, about, support
        case macModels, advanced   // nested under Models
        case serverModels          // 1.1-D — nested under Your own models
        case privateReview         // Librarian rebuild — the privacy audit list, nested under Privacy
        case claudeHand            // Librarian rebuild step 4 — the hand's sheet, nested under Models › Claude
        case manageModels          // Librarian rebuild step 7 — every model by where it runs, nested under Models
        #if DEBUG
        case developer
        #endif
    }

    @State private var path: [Dest] = []

    #if DEBUG
    /// Screenshot harness only (`-Screen settings-<dest>`): pushes a submenu on open so
    /// each screen can be captured headlessly. Never set in production.
    var debugInitialDest: Dest? = nil
    #endif

    /// Brief AM3 — SEED the navigation path in `init`, so the `NavigationStack` is BORN at
    /// its destination. The build-M fix assigned `path` in `.onAppear`, which is unreliable
    /// when Settings is presented from the model-picker's `onDismiss` (a sheet-over-sheet
    /// sequence): the deep link landed on the Settings ROOT (reproduced by `ManageModelsRepro`).
    /// Seeding at birth removes the timing dependency entirely.
    init(initialAnchor: Anchor? = nil) {
        self.initialAnchor = initialAnchor
        _path = State(initialValue: Self.seededPath(anchor: initialAnchor))
    }

    /// E fix-up 3 (H4) — Mac: Settings as the right slide-out, not a sheet. Done closes the panel (`close`).
    var panelClose: (() -> Void)? = nil
    init(initialAnchor: Anchor?, inPanel close: @escaping () -> Void) {
        self.init(initialAnchor: initialAnchor)
        panelClose = close
    }
    #if DEBUG
    init(debugInitialDest: Dest?) {
        self.debugInitialDest = debugInitialDest
        _path = State(initialValue: debugInitialDest.map { [$0] } ?? [])
    }
    #endif

    /// The initial `path` for a deep-link anchor. `.models` lands on the paired Mac screen
    /// when a Host is paired (`HostCatalog.shared.isPaired`, primed off-render before Settings
    /// opens), else on Models.
    #if DEBUG
    static func debugSeededPath(_ a: Anchor) -> String { seededPath(anchor: a).map { "\($0)" }.joined(separator: ",") }
    #endif
    private static func seededPath(anchor: Anchor?) -> [Dest] {
        switch anchor {
        case .webSearch: return [.webSearch]
        // Librarian rebuild step 7 — "Manage models" opens one page for every place a model runs (was: the Mac's list
        // when a Mac was paired, else Models).
        case .models:    return [.models, .manageModels]
        case .library:   return [.library]
        case .claude:    return [.models]
        case .none:      return []
        }
    }

    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Brief BG — Settings text follows the app-wide Font. All the `.font(...)` sites below
    /// are instance-method helpers on this one struct, so this one property covers them;
    /// native controls (Toggle/Picker UI, nav back button) + SF Symbol icons stay system.
    @Environment(\.appBodyFont) private var appFont

    // Frontier API keys (loaded from Keychain on appear)
    @State private var anthropicKey = ""
    @State private var anthropicWorkspace = ""
    @FocusState private var claudeKeyFocused: Bool
    @State private var showSpeechEngineTesting = false
    @State private var openAIKey = ""
    @State private var deepSeekKey = ""
    @State private var braveSearchKey = ""
    @State private var tavilySearchKey = ""   // live-28 (A2)
    /// Mac D fix-up B2 — the key fields as `loadKeys` read them (`saveKeys` writes only what differs).
    @State private var loadedKeyValues: [String: String] = [:]
    @State private var quickSave = false   // 1.1-C (C1) — mirrors ShareShared.quickSave (App Group)
    /// live-28 (A2) — Web search on/off (the keys stay in the Keychain) and the provider.
    @AppStorage(WebSearchBackend.enabledKey) private var webSearchEnabled = true
    /// Librarian rebuild step 5 — who runs Claude's searches ("" = the default: your key when one is saved).
    @AppStorage(ClaudeSearch.runnerKey) private var claudeSearchRunner: String = ""
    @AppStorage(WebSearchBackend.providerKey) private var webSearchProvider = WebSearchBackend.Provider.brave.rawValue
    @State private var ollamaEndpoint = ""
    // Optional bearer token sent as `Authorization: Bearer <token>` on every request to
    // the endpoint above. Empty = today's behavior (no auth header). Needed for the
    // AirPad Bridge/Host (the Host requires the QR-derived bearer) and any authed proxy.
    @State private var ollamaAPIToken = ""

    // Brief AT5 — Appearance override (shared with the ≡ menu).
    @AppStorage(AppearanceOverride.storageKey) private var appearanceRaw = AppearanceOverride.system.rawValue
    // Brief AZ4 — the app-wide "Default font" for entry body text (shared with the note
    // toolbar's font chip via the SAME @AppStorage key). New entries + entries with no
    // per-entry override follow it.
    @AppStorage(EntryBodyFont.defaultStorageKey) private var defaultBodyFontRaw = EntryBodyFont.fallback.rawValue

    // SB126 Stage 2 — bound to the same key FeatureFlags.useCorpusAwareTagging reads.
    @AppStorage("ff.useCorpusAwareTagging") private var useCorpusAwareTagging = false
    /// Brief BI — Done-delegates. When ON (default), Done on an untitled capture names it.
    @AppStorage(AuthorshipPosture.delegateSettingKey) private var autoNameCaptures = true
    // ★ Brief J §2 — one-shot "Copy all tuner state" result (keys copied), TEMP.
    @State private var tunerExportStatus = ""

    // Librarian c7 — standing system-prompt prefix injected on every Librarian
    // query. Same key LibrarianState reads, so edits here take effect on the
    // next Ask without app restart.
    @AppStorage("librarianPersonalPrompt") private var librarianPersonalPrompt = ""

    private static let librarianPersonalPromptMaxChars = 300
    private static let librarianPersonalPromptPlaceholder =
        "Ex: Be direct and honest. I'm a creative professional who thinks in systems. Connect insights to my work and don't shy away from uncomfortable observations."

    // UI state
    @State private var connectionTestResult: String? = nil
    /// 1.1-D — the endpoint/token are saved (and the server detected again) a moment after they stop changing.
    @State private var endpointSaveTask: Task<Void, Never>? = nil
    @State private var isTestingConnection = false
    @State private var showTagEditor = false
    @State private var editingTag: Tag? = nil
    /// Brief AJ — Manage Tags search field.
    @State private var tagSearch = ""
    /// Brief K — Manage Tags CRUD (room-scoped, corpus-mutating).
    @State private var tagPendingDelete: Tag? = nil
    @State private var tagRenaming: Tag? = nil
    @State private var tagRenameText = ""
    /// Brief K addendum — Manage Tags multi-select batch delete (Edit → select → Delete N).
    @State private var tagSelection = Set<UUID>()
    @State private var showBatchTagDelete = false
    // Stage 4 — desktop Host pairing. `hostPairing` is cached (Keychain read is XPC-backed;
    // never read HostPairing.load() from `body`); refreshed on appear + after the sheet closes.
    @State private var showPairingQR = false
    @State private var hostPairing: HostPairing? = nil
    /// 1.1-A (8) — the hidden AirPad Host switch (observed so the Models screen follows it); written via `HostAccess`.
    @AppStorage(HostAccess.storageKey) private var hostAccessOn = false
    @State private var versionTaps = 0
    #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
    /// E fix-up 6 (M7/M8) — 5 taps on the version show "Mac feel (testing)" (and it stays shown).
    @AppStorage(MacFeelSwitches.shownKey) private var macFeelShown = false
    #endif
    #if DEBUG || DEVSWITCHES
    /// Mac perf audit (P6) — 5 taps on the version also show the performance recorder (Mac and iPhone; stays shown).
    @AppStorage("perf.recorder.shown") private var perfRecorderShown = false
    #endif
    @State private var showImportIdeas = false
    @State private var showReviewQueue = false
    @State private var showClearConfirmation = false
    @State private var showRemoveSampleConfirmation = false

    // Local on-device model (ws-local-model Stage 1). Settings surface + plumbing only —
    // this does NOT change any generation path yet (AIService / ModelRouter untouched).
    @State private var localModel = LocalModelService.shared
    /// ws-local-model Stage 2 — the opt-in that moves the note-enrichment lever to the
    /// on-device model. FM stays the default; ModelRouter.structuredProvider() reads this
    /// key AND requires `.ready`, so toggling it on only takes effect while the model is
    /// downloaded (configured-but-absent falls back to FM). Shown ONLY in the `.ready` state.
    @AppStorage(ModelRouter.useLocalEnrichmentKey) private var useLocalEnrichment = false
    @State private var isTestingLocal = false
    @State private var localTestOutput = ""
    // AC2 — "Copy Librarian log" confirmation flash.
    @State private var librarianLogCopied = false
    /// Brief AG3 — "Reset first-time tips" confirmation flash.
    @State private var tipsReset = false
    #if DEBUG
    // Dev diagnostics — SubstrateInspectView carries a DESTRUCTIVE "Reset cluster
    // registry"; it must not be reachable in a shipping build. DEBUG-gated
    // (state + gesture + sheet all gated).
    @State private var showSubstrateInspect = false
    #endif

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        NavigationStack(path: $path) {
            List {
                // Group 1 — the library and its labels.
                Section {
                    settingsRow(.library,  icon: "books.vertical.fill",       tint: "1B59C2", title: "Library")
                    settingsRow(.tags,     icon: "tag.fill",                   tint: "E8820A", title: "Tags")
                }
                // Group 2 — who answers and how.
                Section {
                    settingsRow(.models,   icon: "cpu",                        tint: "7A3FF2", title: "Models")
                    settingsRow(.webSearch,icon: "magnifyingglass",            tint: "2E9E4F", title: "Web search")
                    settingsRow(.librarian,icon: "character.book.closed.fill", tint: "C2571B", title: "Librarian")
                }
                // Brief AZ4 — Appearance is now a submenu (Theme + Default font), so the
                // app-wide light/dark override and the default entry font live together.
                Section {
                    settingsRow(.appearance, icon: "circle.righthalf.filled", tint: "5E5CE6", title: "Appearance")
                }
                // Group 3 — privacy and about.
                Section {
                    settingsRow(.privacy,  icon: "lock.fill",                  tint: "3A8DDE", title: "Privacy")
                    settingsRow(.support,  icon: "heart.fill",                 tint: "D6336C", title: "Support AirPad")   // pro-build — the tip jar
                    settingsRow(.about,    icon: "info.circle.fill",           tint: "8A8A8E", title: "About")
                }
                #if DEBUG
                Section {
                    settingsRow(.developer, icon: "hammer.fill",              tint: "8A8A8E", title: "Developer")
                }
                #endif
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppearancePalette.bgBase.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationDestination(for: Dest.self) { submenu(for: $0) }
            .toolbar {
                #if targetEnvironment(macCatalyst)
                // E fix-up 5 (L5) — Settings in the right slot follows the Librarian's column / floating switch.
                if panelClose != nil {
                    ToolbarItem(placement: .cancellationAction) { MacPanelFloatSwitch() }
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        saveKeys()
                        if let panelClose { panelClose() } else { dismiss() }
                    }
                    .foregroundStyle(AppearancePalette.ink)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("settingsDone")   // sweep 2c · 2.3 — the steps' "Done still closes"
                }
            }
        }
        .modifier(SettingsSheetSizing(inPanel: panelClose != nil))
        .onAppear {
            loadKeys()
            // Brief AL1 — pairing state is the shared observable `HostCatalog.shared.isPaired`
            // (the SAME source the Librarian reads), refreshed off-render here so Settings and
            // the Librarian can never disagree. `hostPairing` is kept only for the display
            // name / Unpair / sheets. (AM3: the deep-link `path` is now SEEDED in `init`, not
            // pushed here — the onAppear push was unreliable through the picker's onDismiss.)
            HostCatalog.shared.refreshPaired()
        }
        // Mac D fix-up B2 — saved however Settings closes (T's Brave key on the Mac was lost: Esc / the window close a
        // sheet without Done, and the Web search screen has no Done of its own).
        .onDisappear { saveKeys() }
    }

    // MARK: - Brief AJ1 — top-level rows + submenu routing

    /// One iOS-Settings-style row: a tinted rounded-square SF Symbol tile + label +
    /// chevron. Tint is decoration (T ruled): the symbol + label carry the meaning.
    private func settingsRow(_ dest: Dest, icon: String, tint: String, title: String) -> some View {
        NavigationLink(value: dest) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(hexString: tint))
                    .frame(width: 29, height: 29)
                    .overlay(Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white))
                Text(title).font(appFont.font(size: 17, relativeTo: .body)).foregroundStyle(AppearancePalette.ink)
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(AppearancePalette.ink.opacity(0.04))
        .accessibilityIdentifier("settingsRow.\(title)")
    }

    @ViewBuilder
    private func submenu(for dest: Dest) -> some View {
        switch dest {
        case .library:   librarySubmenu
        case .tags:      tagsSubmenu
        case .models:    modelsSubmenu
        case .macModels: macModelsSubmenu
        case .advanced:  advancedSubmenu
        case .serverModels: serverModelsSubmenu
        case .webSearch: webSearchSubmenu
        case .librarian: librarianSubmenu
        case .appearance: appearanceSubmenu
        case .privacy:   privacySubmenu
        case .privateReview: PrivacyAuditView()
        case .claudeHand: ClaudeHandView()
        case .manageModels: manageModelsSubmenu
        case .about:     aboutSubmenu
        case .support:   submenuScroll(header: { submenuHeader(icon: "heart.fill", tint: "D6336C", title: "Support AirPad",
                             blurb: "Tips keep AirPad going. They unlock nothing.") }) { TipJarView() }
        #if DEBUG
        case .developer: submenuScroll { developerSection }
        #endif
        }
    }

    /// A submenu screen: header card (icon, title, one sentence) + content, on the
    /// standard Settings ground. Reused by every submenu (Brief AJ1).
    @ViewBuilder
    private func submenuScroll<Content: View>(header: (() -> AnyView)? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let header { header() }
                content()
            }
            .padding(20)
            .dismissKeyboardOnTapOutside()
        }
        .background(AppearancePalette.bgBase.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        #if targetEnvironment(macCatalyst)
        // Sweep 2c · 2.11 — the back button no longer floats over the content scrolled under it: a bar with the
        // Settings ground behind it on every sub-screen (`.toolbarBackground(.visible)` alone left it clear, still
        // 11-29) and a hard scroll edge under it.
        .toolbarBackground(AppearancePalette.bgBase, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .scrollEdgeEffectStyle(.hard, for: .top)
        #endif
    }

    /// iOS-General-style header card: a big tinted tile + title + one sentence.
    private func submenuHeader(icon: String, tint: String, title: String, blurb: String) -> AnyView {
        AnyView(
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hexString: tint))
                    .frame(width: 60, height: 60)
                    .overlay(Image(systemName: icon).font(.system(size: 30, weight: .semibold)).foregroundStyle(.white))
                Text(title).font(appFont.font(size: 20, weight: .semibold, relativeTo: .title3)).foregroundStyle(AppearancePalette.ink)
                Text(blurb)
                    .font(appFont.font(size: 15, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        )
    }

    // MARK: - Brief AJ — submenu screens (reuse the existing controls; only their home changes)

    /// Thinking default for the paired Mac (the Mac-screen toggle). Persisted; seeding
    /// new Librarian sessions from it is a follow-up.
    @AppStorage("hostThinkingDefault") private var hostThinkingDefault = false

    private var librarySubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "books.vertical.fill", tint: "1B59C2", title: "Library",
            blurb: "Everything you've saved, and the ways to bring more in or take it out.") }) {
            captureSection     // Brief BI — Done-delegates toggle
            shareSection       // 1.1-C (C1) — Quick save
            corpusSection      // counts · search index + rebuild · export · clear · sample add/remove
            #if targetEnvironment(macCatalyst)
            MacKeepDownloadedRow()   // sweep 2c · 2.5 — keep the library on this Mac, with its size
            #endif
            importSection      // "each paragraph becomes an entry"
            reviewSection      // Needs review (import review queue)
        }
    }

    /// Brief BI — Done-delegates. One toggle, default ON: hitting Done on an untitled
    /// capture names + describes it (a typed field is never overwritten). The native
    /// Toggle control stays system; its label follows the app Font (BG).
    private var captureSection: some View {
        Section {
            Toggle(isOn: $autoNameCaptures) {
                Text("Name and describe new entries automatically")
                    .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink)
            }
            .tint(Color(hexString: "1B59C2"))
        } footer: {
            Text("When you hit Done without a title, AirPad writes one.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
        }
    }

    /// 1.1-C (C1) — the share sheet: AirPad's own sheet (title, note, new or existing entry) by default; "Quick save"
    /// brings back 1.0's one tap ("Saved!", a new entry). Stored in the App Group so the extension reads it.
    private var shareSection: some View {
        Section {
            Toggle(isOn: Binding(get: { quickSave }, set: { quickSave = $0; ShareShared.quickSave = $0 })) {
                Text("Quick save")
                    .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink)
            }
            .tint(Color(hexString: "1B59C2"))
            .accessibilityIdentifier("settings.quickSave")
        } footer: {
            Text("Sharing to AirPad saves at once as a new entry, without asking for a title or where to put it.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
        }
        .onAppear { quickSave = ShareShared.quickSave }
    }

    /// Brief K — Manage Tags CRUD. A `List` (native swipe + context menu). Room-SEALED:
    /// sample-only tags never appear; counts + delete/rename act on the USER room only.
    private var tagsSubmenu: some View {
        List(selection: $tagSelection) {
            Section {
                submenuHeader(icon: "tag.fill", tint: "E8820A", title: "Tags",
                              blurb: "Tags label entries. Pinned tags form territories on the Map.")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            if manageTagRows.isEmpty {
                Text(tagSearch.isEmpty ? "No tags yet — AI will suggest them as you capture entries." : "No tags match.")
                    .font(appFont.font(size: 16, relativeTo: .callout)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    .listRowBackground(AppearancePalette.ink.opacity(0.04))
            } else {
                Section("\(manageTagRows.count) \(manageTagRows.count == 1 ? "tag" : "tags")") {
                    ForEach(manageTagRows, id: \.tag.id) { row in
                        HStack(spacing: 10) {
                            Circle().fill(Color(hex: row.tag.colorHex) ?? .gray).frame(width: 11, height: 11)
                            Text(row.tag.name).font(appFont.font(size: 17, relativeTo: .body)).foregroundStyle(AppearancePalette.ink)
                            if row.tag.isCanvasAnchor {
                                Image(systemName: "map.fill").font(.system(size: 10)).foregroundStyle(AppearancePalette.ink.opacity(0.3))
                            }
                            Spacer()
                            Text("\(row.count)").font(appFont.font(size: 17, relativeTo: .body).monospacedDigit()).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        }
                        .listRowBackground(AppearancePalette.ink.opacity(0.04))
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { tagPendingDelete = row.tag } label: { Label("Delete", systemImage: "trash") }
                        }
                        .contextMenu {
                            Button { tagRenaming = row.tag; tagRenameText = row.tag.name } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { tagPendingDelete = row.tag } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(AppearancePalette.bgBase.ignoresSafeArea())
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $tagSearch, prompt: "Search tags")
        .confirmationDialog(tagDeleteTitle(tagPendingDelete),
                            isPresented: Binding(get: { tagPendingDelete != nil }, set: { if !$0 { tagPendingDelete = nil } }),
                            titleVisibility: .visible, presenting: tagPendingDelete) { tag in
            Button("Remove", role: .destructive) { Task { await store.deleteTagInUserRoom(tag) } }
            Button("Cancel", role: .cancel) {}
        } message: { tag in
            if tag.isCanvasAnchor { Text("Its territory on the Map will dissolve.") }
        }
        .alert("Rename tag", isPresented: Binding(get: { tagRenaming != nil }, set: { if !$0 { tagRenaming = nil } })) {
            TextField("Tag name", text: $tagRenameText).autocorrectionDisabled()
            Button("Rename") { if let t = tagRenaming { Task { await store.renameTagInUserRoom(t, to: tagRenameText) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Renames it on your entries and keeps its colour. The Sample Library keeps the old name.")
        }
        // Brief K addendum — Edit → multi-select → Delete (N), one confirmation with totals.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { if !manageTagRows.isEmpty { EditButton() } }
            ToolbarItem(placement: .bottomBar) {
                if !tagSelection.isEmpty {
                    Button("Delete (\(tagSelection.count))", role: .destructive) { showBatchTagDelete = true }
                }
            }
        }
        .confirmationDialog(batchTagDeleteTitle, isPresented: $showBatchTagDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                let selected = store.tags.filter { tagSelection.contains($0.id) }
                Task { await store.deleteTagsInUserRoom(selected); tagSelection.removeAll() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The delete-confirmation title names the cost (Brief K rule 1): the user-room count.
    private func tagDeleteTitle(_ tag: Tag?) -> String {
        guard let tag else { return "Remove tag?" }
        let n = store.userNodeCount(forTag: tag.name)
        return "Remove \u{201C}\(tag.name)\u{201D} from \(n) \(n == 1 ? "entry" : "entries")?"
    }

    /// Batch-delete confirmation names the TOTALS: N tags across M user entries (an entry
    /// carrying several selected tags counts once).
    private var batchTagDeleteTitle: String {
        let names = Set(store.tags.filter { tagSelection.contains($0.id) }.map(\.name))
        let entries = store.userNodes.filter { n in names.contains { n.tags.contains($0) } }.count
        return "Remove \(names.count) \(names.count == 1 ? "tag" : "tags") from \(entries) \(entries == 1 ? "entry" : "entries")?"
    }

    /// Librarian rebuild step 7 (design open point 8; T 12-21 "yes") — Manage models: every model AirPad can use, grouped by
    /// where it runs (This iPhone, Your Mac, Your server, Claude), a group shown only when it is set up. Each group: the
    /// model it would answer with, a check on the group answering now, and the way into its full list. Structure with
    /// today's styling; T art-directs the look. Setting a group up stays where it is (Models).
    private var manageModelsSubmenu: some View {
        let cat = HostCatalog.shared
        let answering = cat.answerer
        return submenuScroll(header: { submenuHeader(icon: "square.stack.3d.up", tint: "7A3FF2", title: "Manage models",
            blurb: "Every model AirPad can use, by where it runs. The check is the one answering now.") }) {
            VStack(alignment: .leading, spacing: 18) {
                if cat.onDeviceAvailable || cat.onDeviceNote != nil || !RunningOnMac.isMac {
                    manageGroup("This \(ModelRouter.deviceNoun)", symbol: ModelGroupSymbols.device, model: ModelRouter.foundationModelName,
                                note: cat.onDeviceNote, answering: answering == .onDevice, id: "iphone") {
                        if answering != .onDevice, cat.onDeviceAvailable {
                            Button("Use \(ModelRouter.foundationModelName)") { cat.useOnDevice() }
                                .accessibilityIdentifier("manage.iphone.use")
                        }
                        if !RunningOnMac.isMac { localModelSubsection }
                    }
                }
                if cat.macGroupSetUp {   // fix-up 1 (A8) — the same rule as the model menu
                    manageGroup("Your Mac", symbol: ModelGroupSymbols.mac, model: cat.active.map { cat.name($0) }, note: cat.reachable ? nil : HostCatalog.notReachable,
                                answering: answering == .mac, id: "mac") {
                        NavigationLink(value: Dest.macModels) { macRowLabel(icon: "desktopcomputer", text: "The Mac's models", chevron: true) }
                            .buttonStyle(.plain)
                    }
                }
                if let endpoint = cat.endpoint {
                    let server = HostCatalog.server
                    manageGroup("Your server", symbol: ModelGroupSymbols.server, model: cat.endpointLastModel,   // fix-up 2 (A3): never "Your server" twice
                                note: cat.endpointReachable ? (URL(string: endpoint)?.host ?? endpoint) : HostCatalog.notReachable,
                                answering: answering == .endpoint, id: "server") {
                        NavigationLink(value: Dest.serverModels) { macRowLabel(icon: "server.rack", text: "The server's models", chevron: true) }
                            .buttonStyle(.plain)
                        NavigationLink(value: Dest.advanced) { macRowLabel(icon: "gearshape", text: "Address and key", chevron: true) }
                            .buttonStyle(.plain)
                    }
                }
                if FeatureFlags.cloudProviders, AnthropicClient.apiKey != nil {
                    manageGroup("Claude", symbol: ModelGroupSymbols.cloud, model: ClaudeCatalog.pickedModel.map { ClaudeCatalog.shared.name(for: $0) },
                                note: CloudBoundary.hasConsent(.anthropic) ? nil : "Not switched on yet: pick a Claude model in the model menu",
                                answering: answering == .claude, id: "claude") {
                        NavigationLink(value: Dest.claudeHand) { macRowLabel(icon: "hand.raised", text: "Cost and the card", chevron: true) }
                            .buttonStyle(.plain)
                        // Fix-up 2 (B) — a model the pricing page doesn't list yet: ≈ its price, and the user's own price.
                        ForEach(ClaudeCatalog.shared.models.filter { ClaudeEnteredPriceRow.needsRow($0.id) }) { m in
                            ClaudeEnteredPriceRow(modelID: m.id, name: ClaudeCatalog.shared.name(for: m.id))
                        }
                    }
                }
                Text("To add a place a model runs, go back to Models.")
                    .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }
        }
        .task { await HostCatalog.shared.refresh() }
    }

    @ViewBuilder
    private func manageGroup<C: View>(_ title: String, symbol: String, model: String?, note: String?, answering: Bool, id: String,
                                      @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
                    .frame(width: 26).accessibilityHidden(true)   // fix-up 1 (B5) — the group's symbol, as in the model menu
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    Text(model ?? "No model chosen").font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.65))
                    if let note {
                        Text(note).font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    }
                }
                Spacer()
                if answering {
                    Label("Answering now", systemImage: "checkmark").labelStyle(.iconOnly)
                        .foregroundStyle(Color(hexString: "1B59C2"))
                }
            }
            content()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(AppearancePalette.ink.opacity(0.04)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("manage.group.\(id)")
    }

    private var modelsSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "cpu", tint: "7A3FF2", title: "Models",
            blurb: "Choose who answers. Apple Intelligence works right away — everything here is optional.") }) {
            // Step 7 — one page for every model, by where it runs.
            NavigationLink(value: Dest.manageModels) {
                macRowLabel(icon: "square.stack.3d.up", text: "Manage models", chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.manageModels")
            VStack(alignment: .leading, spacing: 16) {
                sectionHeader("On this \(ModelRouter.deviceNoun)")
                appleIntelligenceRow
                // Mac batch A — no downloadable model on Mac (MLX is iOS-only); the Mac's private path is the user's
                // own server, below.
                if !RunningOnMac.isMac { localModelSubsection }   // "Downloaded model"
            }
            // 1.1-A (8) — the custom server (was "Advanced") is the "your own models" path; AirPad Host is parked.
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("Your own models")
                NavigationLink(value: Dest.advanced) {
                    macRowLabel(icon: "server.rack", text: ollamaEndpoint.isEmpty ? "Connect Ollama or LM Studio"
                                                          : (URL(string: ollamaEndpoint)?.host ?? ollamaEndpoint), chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.ownModels")
                Text("Run Ollama or LM Studio on your own computer and point AirPad at it.")
                    .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }
            // Cloud keys first cut — Claude with the user's own key (testing builds only; compiled out of App Store builds).
            if FeatureFlags.cloudProviders {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader("Claude (testing)")
                    apiKeyField(label: "Anthropic API key", placeholder: "sk-ant-...", text: $anthropicKey)
                        .focused($claudeKeyFocused)
                        .accessibilityIdentifier("settings.claude.key")
                    apiKeyField(label: "Workspace ID (only for a key made for your whole organization)", placeholder: "wrkspc_...",
                                text: $anthropicWorkspace)
                        .accessibilityIdentifier("settings.claude.workspace")
                    // Vision amend (c) — say at once whether the key works.
                    ClaudeKeyStatusLine(key: anthropicKey, workspace: anthropicWorkspace)
                    // Librarian rebuild step 4 — the hand's sheet (the composer's hand opens it too, step 6).
                    NavigationLink(value: Dest.claudeHand) {
                        macRowLabel(icon: "hand.raised", text: "Cost and the card", chevron: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.claudeHand")
                    Text("With a key, Claude appears in the model menu. Entries marked Private are never sent to it. Checking the key sends only the key to Anthropic, nothing from your library; Claude still asks before your first question.")
                        .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                }
            }
            // The hidden developer switch (About → tap the version 7 times) brings back T's own Mac.
            if hostAccessOn {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader("AirPad Host (developer)")
                    macRow
                }
            }
        }
        // Brief AL1 — refresh the shared pairing observable + the local name off-render when
        // the Models screen appears (covers the deep-link push, where the root `onAppear`
        // may not have committed `hostPairing` before this destination first resolved).
        .onAppear {
            HostCatalog.shared.refreshPaired()
            if hostPairing == nil { hostPairing = HostPairing.load() }
            // Vision amend (c) — opened from a key error: the key field, ready to edit.
            if initialAnchor == .claude { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { claudeKeyFocused = true } }
        }
        .appSheet(isPresented: $showPairingQR, onDismiss: {
            hostPairing = HostPairing.load()
            HostCatalog.shared.refreshPaired()
        }) {
            HostPairingSheet()
        }
    }

    /// Apple Intelligence — built in, always available. Colourblind-safe (icon + text).
    private var appleIntelligenceRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "apple.logo").font(.system(size: 16)).foregroundStyle(AppearancePalette.ink.opacity(0.8)).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Intelligence").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                Text("Built in, ready. The default.").font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
            }
            Spacer()
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green.opacity(0.8))
        }
        .padding(14).background(AppearancePalette.ink.opacity(0.05)).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// One "On your Mac" row: unpaired → Host setup (QR); paired → push the Mac screen.
    /// Brief AL1 — the branch reads `HostCatalog.shared.isPaired` (the shared observable,
    /// refreshed off-render), NOT the per-view `@State hostPairing`. The old code branched
    /// on `hostPairing == nil`, which a deep-linked / pushed destination could resolve
    /// against a stale-nil snapshot before `loadKeys()` committed — so Settings showed
    /// "unpaired" while the Librarian (reading the same observable) showed paired.
    /// `hostPairing` is still used for the display NAME + the Mac-models screen + Unpair.
    @ViewBuilder private var macRow: some View {
        if HostCatalog.shared.isPaired {
            NavigationLink(value: Dest.macModels) {
                macRowLabel(icon: "checkmark.seal.fill", text: HostCatalog.shared.pairing?.displayHost ?? hostPairing?.displayHost ?? "Your Mac", chevron: true, green: true)
            }.buttonStyle(.plain)
        } else {
            Button { showPairingQR = true } label: {
                macRowLabel(icon: "qrcode", text: "Connect your Mac", chevron: true)
            }.buttonStyle(.plain)
            Text("Use models running on your own Mac, from anywhere — end-to-end encrypted.")
                .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
    }

    private func macRowLabel(icon: String, text: String, chevron: Bool, green: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(green ? .green : AppearancePalette.ink.opacity(0.8))
            Text(text).font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.85))
            Spacer()
            if chevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppearancePalette.ink.opacity(0.3)) }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(AppearancePalette.ink.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Settings → Models → your Mac: the FULL model-management surface (reuses
    /// ModelPickerSheet with `fullControls: true`), plus "Forget this Mac" (Brief AJ3; C2c renamed + confirmed).
    private var macModelsSubmenu: some View {
        ModelPickerSheet(
            catalog: HostCatalog.shared,
            thinkEnabled: $hostThinkingDefault,
            fullControls: true,
            macName: HostCatalog.shared.pairing?.displayHost ?? hostPairing?.displayHost,
            onForget: {
                HostCatalog.shared.forgetMac()
                hostPairing = nil
                if !path.isEmpty { path.removeLast() }
            }
        )
        .navigationTitle("Your Mac")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var advancedSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "server.rack", tint: "8A8A8E", title: "Your own models",
            blurb: "Point AirPad at Ollama or LM Studio on your own computer.") }) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ollama / LM Studio endpoint").font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    TextField("http://192.168.x.x:11434", text: $ollamaEndpoint)
                        .font(appFont.font(size: 15, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink).tint(AppearancePalette.ink)
                        .padding(12).background(AppearancePalette.ink.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 10))
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                apiKeyField(label: "API token (optional)", placeholder: "Bearer token — leave empty for none", text: $ollamaAPIToken)
                ServerDetectionRow(endpointText: $ollamaEndpoint)
                HStack {
                    Button { testConnection() } label: {
                        HStack(spacing: 6) {
                            if isTestingConnection { ProgressView().tint(AppearancePalette.ink).scaleEffect(0.7) }
                            Text(isTestingConnection ? "Testing…" : "Test connection").font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                        }
                        .foregroundStyle(AppearancePalette.ink.opacity(0.75)).padding(.horizontal, 16).padding(.vertical, 9)
                        .background(AppearancePalette.ink.opacity(0.09)).clipShape(Capsule())
                    }.buttonStyle(.plain).disabled(isTestingConnection)
                    if let result = connectionTestResult {
                        Text(result).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(connectionResultColor(result))
                    }
                    Spacer()
                }
                // Brief AJ5 — cloud (frontier) providers ONLY when the flag is on (DEBUG).
                // In Release these fields never render; their Keychain entries are untouched.
                if FeatureFlags.cloudProviders {
                    Divider().overlay(AppearancePalette.ink.opacity(0.1)).padding(.vertical, 4)
                    #if DEBUG
                    // Cloud keys first cut — no route for these yet (developer builds only).
                    apiKeyField(label: "OpenAI API key", placeholder: "sk-...", text: $openAIKey)
                    apiKeyField(label: "DeepSeek API key", placeholder: "sk-...", text: $deepSeekKey)
                    #endif
                }
            }
        }
        .onChange(of: ollamaEndpoint) { _, _ in scheduleEndpointSave() }
        .onChange(of: ollamaAPIToken) { _, _ in scheduleEndpointSave() }
        .task { await HostCatalog.server.refreshServer(redetect: true) }
    }

    /// Settings → Your own models → Models: the full picker surface for the server (list, pick, load/eject, downloads).
    private var serverModelsSubmenu: some View {
        ModelPickerSheet(catalog: HostCatalog.server, thinkEnabled: $hostThinkingDefault, fullControls: true)
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
    }

    /// Save the endpoint + token shortly after the last edit, forget what was detected there, and detect again.
    private func scheduleEndpointSave() {
        endpointSaveTask?.cancel()
        endpointSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            persistKey("ollamaEndpoint", value: ollamaEndpoint.trimmingCharacters(in: .whitespacesAndNewlines))
            persistKey("ollamaAPIToken", value: ollamaAPIToken.trimmingCharacters(in: .whitespacesAndNewlines))
            CustomServer.forget(nil)
            connectionTestResult = nil
            await HostCatalog.server.refreshServer(redetect: true)
            HostCatalog.shared.refreshRoute()
            NotificationCenter.default.post(name: .librarianRouteChanged, object: nil)
        }
    }

    private var webSearchSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "magnifyingglass", tint: "2E9E4F", title: "Web search",
            blurb: "Lets the Librarian look things up on the web when a question needs it.") }) {
            VStack(alignment: .leading, spacing: 6) {
                // live-28 (A2) — off keeps every key: General then answers as with no key (no search, the dated line).
                Toggle("Web search", isOn: $webSearchEnabled)
                    .font(appFont.font(size: 15, relativeTo: .body))
                    .accessibilityIdentifier("settings.webSearchSwitch")
                if webSearchEnabled {
                    Picker("Provider", selection: $webSearchProvider) {
                        ForEach(WebSearchBackend.Provider.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.webSearchProvider")
                    if webSearchProvider == WebSearchBackend.Provider.tavily.rawValue {
                        apiKeyField(label: "Tavily API key", placeholder: "tvly-...", text: $tavilySearchKey)
                        Text("Tavily's free plan covers 1,000 searches a month and needs no card. Paste your key here.")
                            .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        Link("Get a free Tavily key", destination: URL(string: "https://app.tavily.com")!)
                            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1)).tint(Color(hexString: "E8820A"))
                    } else {
                        apiKeyField(label: "Brave Search API key", placeholder: "BSA...", text: $braveSearchKey)
                        Text("Web search uses Brave's Search API. Brave gives a monthly credit that covers normal use, but needs an account with a card on file. Paste your key here.")
                            .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        Link("Get a Brave Search API key", destination: URL(string: "https://brave.com/search/api/")!)
                            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1)).tint(Color(hexString: "E8820A"))
                    }
                    if FeatureFlags.cloudProviders { claudeSearchRunnerRow }
                } else {
                    Text("Off: the Librarian answers from the model's own knowledge and never searches the web. Your keys are kept.")
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                }
            }
        }
    }

    /// Librarian rebuild step 5 (T 12-19) — Claude decides when to search; the user chooses who runs the search.
    @ViewBuilder private var claudeSearchRunnerRow: some View {
        let hasKey = !(webSearchProvider == WebSearchBackend.Provider.tavily.rawValue ? tavilySearchKey : braveSearchKey)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shown = claudeSearchRunner.isEmpty ? (hasKey ? ClaudeSearch.Runner.ownKey : .anthropic).rawValue : claudeSearchRunner
        Text("Claude's searches")
            .font(appFont.font(size: 15, weight: .semibold, relativeTo: .body))
            .padding(.top, 10)
        if ClaudeSearch.anthropicOffered {
            Picker("Claude's searches", selection: Binding(get: { shown }, set: { claudeSearchRunner = $0 })) {
                ForEach(ClaudeSearch.Runner.allCases, id: \.rawValue) { Text($0.settingsLabel).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.claudeSearchRunner")
        }
        // T 12-27 (option (a)) — only the user's key runs Claude's searches in this build (draft wording, T's).
        if !ClaudeSearch.anthropicOffered {
            Text(hasKey ? "Claude decides when to search; AirPad runs the search with your key above and hands Claude the results."
                        : "Claude can't search the web until you add a search key above.")
                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                .accessibilityIdentifier("settings.claudeSearchNote")
        } else {
        Text(shown == ClaudeSearch.Runner.ownKey.rawValue
             ? (hasKey ? "Claude decides when to search; AirPad runs the search with your key above and hands Claude the results."
                       : "Claude can't search until you add a key above, or choose Anthropic's search.")
             : "Claude decides when to search; Anthropic runs the search. About 1¢ a search (up to \(ClaudeSearch.maxAnthropicSearches) a question), added to Claude's cost.")
            .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
        }
    }

    private var librarianSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "character.book.closed.fill", tint: "C2571B", title: "Librarian",
            blurb: "How the Librarian talks to you.") }) {
            personalPromptField
            resetTipsButton
            librarianLogRow
        }
    }

    /// Brief AZ4 — Appearance submenu: the app-wide Theme override (System / Light /
    /// Dark, shared with the ≡ menu via `AppearanceOverride.storageKey`) + the "Default
    /// font" for entry body text (shared with the note toolbar chip via
    /// `EntryBodyFont.defaultStorageKey`).
    private var appearanceSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "circle.righthalf.filled", tint: "5E5CE6", title: "Appearance",
            blurb: "How AirPad looks, and the font it uses.") }) {
            VStack(alignment: .leading, spacing: 20) {
                MapLookSection()   // pro-build — the Map's look (Flat free; the rest AirPad Pro)
                MapGroundSection()                   // 1.1-B — Pro: the Map's ground + dots
                GravityWellsToggle(detailed: true)   // 1.1-A fix-up (1)
                DashboardSurfaceSection()            // 1.1-A fix-up (2) — Glass free; the rest AirPad Pro
                VStack(alignment: .leading, spacing: 8) {
                    Text("Theme").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    Picker("Theme", selection: Binding(
                        get: { AppearanceOverride(rawValue: appearanceRaw) ?? .system },
                        set: { appearanceRaw = $0.rawValue }
                    )) {
                        ForEach(AppearanceOverride.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Font").font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                        Spacer()
                        Picker("Font", selection: Binding(
                            get: { EntryBodyFont(rawValue: defaultBodyFontRaw) ?? .fallback },
                            set: { defaultBodyFontRaw = $0.rawValue }
                        )) {
                            ForEach(EntryBodyFont.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .tint(AppearancePalette.ink)
                    }
                    Text("AirPad uses this typeface everywhere. An entry can still pick its own font from the editor toolbar.")
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                }
                GlassAppearanceToggles(detailed: true)   // ws-fluted-glass
            }
        }
    }

    private var privacySubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "lock.fill", tint: "3A8DDE", title: "Privacy",
            blurb: "What AirPad keeps, and where.") }) {
            appLockSection   // 1.1-A (A6)
            // Librarian rebuild (T 12-21) — the privacy audit list: every entry, Private first, one tap to move one.
            if FeatureFlags.cloudProviders {
                NavigationLink(value: Dest.privateReview) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Review what's private").font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                                .foregroundStyle(AppearancePalette.ink)
                            Text("Every entry in two lists, Private and everything else. A tap moves an entry between them.")
                                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.3))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.privateReview")
            }
            if !hasAnyFrontierKey {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.green.opacity(0.8))
                    Text("No account, no tracking. Your notes stay in your iCloud Drive.").font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                }
            }
        }
    }

    /// 1.1-A (A6) — "Require Face ID" (off by default) + lock after (Immediately / 1 min / 5 min, default 1 min).
    /// Turning it on asks for Face ID / the passcode first. Copy never says "encryption".
    private var appLockSection: some View {
        let lock = AppLock.shared
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { lock.enabled },
                set: { on in
                    if on { Task { _ = await lock.requestEnable() } } else { lock.enabled = false }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(lock.requireLabel).font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(AppearancePalette.ink)
                    Text(lock.method == .none ? AppLock.noPasscodeHint
                                              : "AirPad asks before it opens. Quick Capture and the share sheet can still add entries.")
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Color(hexString: "3A8DDE"))
            .disabled(lock.method == .none && !lock.enabled)
            .accessibilityIdentifier("settings.requireFaceID")
            if lock.enabled {
                HStack {
                    Text("Lock").font(appFont.font(size: 15, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    Spacer()
                    Picker("Lock", selection: Binding(get: { lock.after }, set: { lock.after = $0 })) {
                        ForEach(AppLock.After.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(AppearancePalette.ink)
                    .accessibilityIdentifier("settings.lockAfter")
                }
            }
        }
        .padding(14).background(AppearancePalette.ink.opacity(0.05)).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var aboutSubmenu: some View {
        submenuScroll(header: { submenuHeader(icon: "info.circle.fill", tint: "8A8A8E", title: "About",
            blurb: "It works around you. Not the other way around.") }) {
            VStack(alignment: .leading, spacing: 10) {
                Text("AirPad").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("Version \(version) (\(build))").font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.25))
                        .accessibilityIdentifier("aboutVersion")
                        // 1.1-A (8) — the hidden AirPad Host switch: 7 taps on the version line toggle it.
                        .onTapGesture {
                            versionTaps += 1
                            #if DEBUG || DEVSWITCHES
                            if versionTaps == 5 { perfRecorderShown = true }   // perf audit P6
                            #endif
                            #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
                            if versionTaps == 5 { macFeelShown = true }   // E fix-up 6 — 7 still toggles AirPad Host
                            #endif
                            guard versionTaps >= 7 else { return }
                            versionTaps = 0
                            HostAccess.enabled.toggle()
                            HostCatalog.shared.refreshPaired()
                        }
                        #if DEBUG || TESTFLIGHT
                        // live-12 (2) — TestFlight/DEBUG only: long-press → "Speech engine (testing)"; compiled out of
                        // App Store builds (live-19 (4)).
                        .onLongPressGesture { showSpeechEngineTesting = true }
                        #endif
                }
                if hostAccessOn {
                    Text("Developer: AirPad Host on").font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.35))
                        .accessibilityIdentifier("aboutHostDeveloper")
                }
                #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
                if macFeelShown { MacFeelSwitchesPanel() }
                #endif
                #if DEBUG || DEVSWITCHES
                if perfRecorderShown && !RunningOnMac.isMac { WalkAwayLogPanel() }   // fix-up 1 (A2) — "Leaving the app (testing)": Copy log
                if perfRecorderShown { GoodFlowTestingPanel() }     // Good Flow 1 — the look's testing switch (both platforms)
                if perfRecorderShown { TunersTestingPanel() }       // tuners put away (T 12-28) — the way back to each
                if perfRecorderShown { BlobLookTestingPanel() }     // blob pilot — the Today blobs: engine A/B, Lab values
                if perfRecorderShown && !RunningOnMac.isMac { LaunchHandoffTestingPanel() }   // launch hand-off — "Launch (testing)" (iPhone / iPad)
                if perfRecorderShown { MapRendererTestingPanel() }  // 2d · stage 2 — "Map (testing)": Today | New (both platforms)
                if perfRecorderShown { PerfRecorderPanel() }
                if perfRecorderShown { LibrarianRecorderPanel() }   // sweep 2a — same hidden unlock
                if perfRecorderShown && RunningOnMac.isMac { RecordingsFolderPanel() }   // sweep 2c · 2.9 — the Mac's hand-over
                #endif
            }
        }
        #if DEBUG || TESTFLIGHT
        .appSheet(isPresented: $showSpeechEngineTesting) { SpeechEngineTestingPanel() }
        #endif
    }

    /// Brief AG3 — moved to the Librarian submenu (Brief AJ2). Brings back every callout.
    private var resetTipsButton: some View {
        Button {
            FirstRunCalloutKey.resetAll()
            tipsReset = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { tipsReset = false }
        } label: {
            HStack {
                Image(systemName: tipsReset ? "checkmark" : "lightbulb")
                Text(tipsReset ? "First-time tips will show again" : "Reset first-time tips").font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
            }
            .foregroundStyle(AppearancePalette.ink.opacity(0.75)).padding(.horizontal, 16).padding(.vertical, 10)
            .background(AppearancePalette.ink.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }

    /// Brief AJ (build J) — READ-ONLY Manage Tags: sorted by use, trailing count, search,
    /// "N tags" header. NO delete/rename (that would orphan tags today; the full CRUD +
    /// per-room seal land in build K). Derived from the global vocabulary.
    /// Brief K — the user-room tag rows: SEALED (sample-only tags never appear), counted
    /// by USER coverage, sorted by use (then alphabetical), filtered by the search field.
    private var manageTagRows: [(tag: Tag, count: Int)] {
        store.tags.compactMap { t -> (tag: Tag, count: Int)? in
            let count = store.userNodeCount(forTag: t.name)
            let sampleOnly = count == 0 && store.nodes.contains { store.isSample($0.id) && $0.tags.contains(t.name) }
            guard !sampleOnly else { return nil }   // rule 3: sample-only tags never show in the user room
            return (t, count)
        }
        .filter { tagSearch.isEmpty || $0.tag.name.localizedCaseInsensitiveContains(tagSearch) }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.name.lowercased() < $1.tag.name.lowercased() }
    }

    // MARK: - Brief AC2 — Copy Librarian log (device diagnosis, no Mac needed)
    /// Puts the last 10 corpus-Ask S5 records (scope · empty · shape · per-candidate
    /// rows) on the clipboard. os_log isn't readable on TestFlight, so this is the
    /// on-device channel for "a Librarian answer looked wrong — what did retrieval do?"
    private var librarianLogRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                let log = LibrarianState.recentCandidateLog
                var text = log.isEmpty ? "(no Librarian Library-mode turns yet this session)" : log.joined(separator: "\n\n")
                #if DEBUG || TESTFLIGHT
                text += "\n\n" + ChatScrollTrace.shared.text()   // live-29 (C1) — the chat scroll trace (TestFlight only)
                text += "\n\n" + RetryTrace.text()   // live-32 (A1) — every ↻ / Retry tap and why it was refused
                text += "\n\n" + PrivateCheckLog.text()   // Part K (K6) — every Private stop / left-out: rule and where, no words
                #endif
                UIPasteboard.general.string = text
                librarianLogCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { librarianLogCopied = false }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: librarianLogCopied ? "checkmark" : "doc.on.clipboard")
                    Text(librarianLogCopied ? "Copied" : "Copy Librarian log")
                        .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                }
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(AppearancePalette.ink.opacity(0.09))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            Text("The last 10 Library-mode retrievals (scope, whether empty, shape, candidate rows). Paste it when a Librarian answer looks wrong.")
                .font(appFont.font(size: 11, relativeTo: .caption2))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
    }

    // MARK: - Local on-device model (Stage 1: download + status only; NOT wired to generation)

    private var localModelSubsection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(AppearancePalette.ink.opacity(0.1))
            Text("Downloaded model")
                .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            // Brief AJ3 — copy states its real job TODAY (bake-off may change it later).
            Text("An optional model you download to run entirely on your phone. Writes titles, summaries and tags on your phone. The Librarian doesn't use it.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))

            if !localModel.isAvailable {
                localStatusRow(symbol: "xmark.octagon", text: "Not available on this device")
            } else {
                switch localModel.state {
                case .notDownloaded:
                    Text("Download \(localModel.modelDisplayName) · \(localModel.downloadSizeLabel). Use Wi-Fi — this is a large download.")
                        .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    localCapsuleButton("Download model", symbol: "arrow.down.circle") { localModel.download() }
                case .downloading(let p):
                    VStack(alignment: .leading, spacing: 6) {
                        localStatusRow(symbol: "arrow.down.circle.dotted", text: "Downloading… \(Int(p * 100))%")
                        ProgressView(value: p).tint(AppearancePalette.ink)
                        localCapsuleButton("Cancel", symbol: "xmark") { localModel.cancelDownload() }
                    }
                case .paused(let p):
                    // ws-bg-download — honest "waiting" state, NOT a frozen "Downloading X%" (BUG 35 §7).
                    // The transfer keeps running in the background and resumes on its own.
                    VStack(alignment: .leading, spacing: 6) {
                        localStatusRow(symbol: "pause.circle", text: "Paused — waiting for a connection… \(Int(p * 100))%")
                        ProgressView(value: p).tint(AppearancePalette.ink.opacity(0.6))
                        localCapsuleButton("Cancel", symbol: "xmark") { localModel.cancelDownload() }
                    }
                case .ready:
                    localStatusRow(symbol: "checkmark.circle", text: "Downloaded & ready")
                    // ws-local-model Stage 2 — the real opt-in. FM is the default; this only
                    // moves the note-enrichment lever. Toggle position (not colour) carries the
                    // state, and the caption stays honest in both settings (T is colorblind).
                    Toggle(isOn: $useLocalEnrichment) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use for entry enrichment")
                                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                                .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                            Text(useLocalEnrichment
                                 ? "New entry titles, summaries, and tags use the downloaded model."
                                 : "Apple Intelligence is still doing the thinking. Turn on to use the downloaded model.")
                                .font(appFont.font(size: 11, relativeTo: .caption2))
                                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Color(hexString: "1B59C2"))
                    Text("Not backed up to iCloud. You can download it again anytime.")
                        .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.35))
                    localCapsuleButton("Delete model · reclaim \(reclaimLabel)", symbol: "trash") { localModel.deleteModel() }
                    if InternalBuild.showsDevTuners { localTestBlock }
                case .failed(let reason):
                    // A DOWNLOAD failure — the weights aren't (fully) on disk, so re-downloading is right.
                    localStatusRow(symbol: "exclamationmark.triangle", text: "Download failed")
                    Text(reason).font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(.orange.opacity(0.8)).lineLimit(3)
                    localCapsuleButton("Retry download", symbol: "arrow.clockwise") { localModel.download() }
                case .loadFailed(let reason):
                    // ws-bg-download Fix Path A — the weights ARE on disk; this is a LOAD failure, so the
                    // remedy is a cheap retry (repair sidecars + load), NOT a 1.8 GB re-download. That
                    // re-download is exactly what cost T two cellular downloads. Delete stays as the
                    // deliberate escape hatch.
                    localStatusRow(symbol: "exclamationmark.triangle", text: "Downloaded — but couldn't load")
                    Text(reason).font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(.orange.opacity(0.8)).lineLimit(3)
                    localCapsuleButton("Try again", symbol: "arrow.clockwise") { localModel.retryLoad() }
                    localCapsuleButton("Delete model · reclaim \(reclaimLabel)", symbol: "trash") { localModel.deleteModel() }
                }
            }
        }
    }

    private var reclaimLabel: String {
        ByteCountFormatter.string(fromByteCount: localModel.diskUsageBytes(), countStyle: .file)
    }

    // Colorblind-safe: shape (SF Symbol) + text carry the meaning; no colour-only state.
    private func localStatusRow(symbol: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(AppearancePalette.ink.opacity(0.55))
            Text(text).font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
        }
    }

    private func localCapsuleButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title).font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
            }
            .foregroundStyle(AppearancePalette.ink.opacity(0.75))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(AppearancePalette.ink.opacity(0.09))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // STEP 5 — verification hook, DEBUG/dev-only (InternalBuild.showsDevTuners → false in Release).
    private var localTestBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            localCapsuleButton(isTestingLocal ? "Testing…" : "Test generation",
                               symbol: "play.circle") { runLocalTest() }
            if !localTestOutput.isEmpty {
                Text(localTestOutput)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .textSelection(.enabled)
                if localModel.lastOutTokens > 0 {
                    Text("\(localModel.lastOutTokens) out-tokens · \(String(format: "%.1f", localModel.lastTokPerSec)) tok/s")
                        .font(appFont.font(size: 11, relativeTo: .caption2).monospacedDigit()).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                }
            }
        }
    }

    private func runLocalTest() {
        guard !isTestingLocal else { return }
        isTestingLocal = true; localTestOutput = ""
        Task {
            do {
                let out = try await localModel.generate(
                    systemPrompt: "You are a note-distillation assistant. Reply ONLY with a JSON object: {\"title\": \"...\", \"summary\": \"...\"}.",
                    userPrompt: "Breakfast, lunch, dinner — why three meals? The whole structure feels like a social construct the food industry reinforced to sell cereal and coffee.")
                localTestOutput = out
            } catch {
                localTestOutput = "ERROR: \(error)"
            }
            isTestingLocal = false
        }
    }

    private var personalPromptField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Personal voice")
                    .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
                Spacer()
                Text("\(librarianPersonalPrompt.count) / \(Self.librarianPersonalPromptMaxChars)")
                    .font(appFont.font(size: 11, relativeTo: .caption2).monospacedDigit())
                    .foregroundStyle(
                        librarianPersonalPrompt.count >= Self.librarianPersonalPromptMaxChars
                        ? .orange.opacity(0.8)
                        : AppearancePalette.ink.opacity(0.3)
                    )
            }
            TextField(
                Self.librarianPersonalPromptPlaceholder,
                text: $librarianPersonalPrompt,
                axis: .vertical
            )
            .font(appFont.font(size: 15, relativeTo: .subheadline))
            .foregroundStyle(AppearancePalette.ink)
            .tint(AppearancePalette.ink)
            .lineLimit(3...8)
            .padding(12)
            .background(AppearancePalette.ink.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .onChange(of: librarianPersonalPrompt) { _, new in
                if new.count > Self.librarianPersonalPromptMaxChars {
                    librarianPersonalPrompt = String(
                        new.prefix(Self.librarianPersonalPromptMaxChars)
                    )
                }
            }

            Text("Prepended to every Librarian query — shapes how the model engages with you.")
                .font(appFont.font(size: 11, relativeTo: .caption2))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
    }

    @ViewBuilder
    private func apiKeyField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            SecureField(placeholder, text: text)
                .font(appFont.font(size: 15, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink)
                .tint(AppearancePalette.ink)
                .padding(12)
                .background(AppearancePalette.ink.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Privacy")

            if !hasAnyFrontierKey {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(.green.opacity(0.8))
                    Text("No account, no tracking. Your notes stay in your iCloud Drive.")
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                }
            }
        }
    }

    private var hasAnyFrontierKey: Bool {
        // Brief AJ5 — with cloud providers gated off (Release), data never leaves the
        // device regardless of any Keychain remnant, so the lock line always shows.
        guard FeatureFlags.cloudProviders else { return false }
        return !anthropicKey.isEmpty || !openAIKey.isEmpty || !deepSeekKey.isEmpty
    }

    // MARK: - Tags

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Tags")

            if store.tags.isEmpty {
                Text("No tags yet — AI will suggest them as you capture entries.")
                    .font(appFont.font(size: 12, relativeTo: .caption1))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.35))
            } else {
                FlowLayoutSettings(spacing: 8) {
                    ForEach(store.tags) { tag in
                        tagPill(tag)
                    }
                }
            }

            Button {
                editingTag = nil
                showTagEditor = true
            } label: {
                Label("New Tag", systemImage: "plus")
                    .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(AppearancePalette.ink.opacity(0.09))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .appSheet(isPresented: $showTagEditor) {
            TagEditorSheet(existing: editingTag)
        }
    }

    private func tagPill(_ tag: Tag) -> some View {
        Button {
            editingTag = tag
            showTagEditor = true
        } label: {
            Text(tag.name)
                .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background((Color(hex: tag.colorHex) ?? .gray).opacity(0.3))
                .overlay(Capsule().stroke(Color(hex: tag.colorHex) ?? .gray, lineWidth: 1))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Import

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Import")

            Button {
                showImportIdeas = true
            } label: {
                HStack {
                    Image(systemName: "square.and.arrow.down")
                    Text("Import entries")
                }
                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppearancePalette.ink.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .appSheet(isPresented: $showImportIdeas) {
                ImportIdeasSheet()
            }

            Text("Paste a block of text or share a .txt / .md file — each paragraph becomes an entry.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
    }

    // MARK: - Review queue

    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Needs review")

            Button {
                showReviewQueue = true
            } label: {
                HStack {
                    Image(systemName: "tray.and.arrow.down")
                    Text("Needs review")
                    Spacer()
                    if store.reviewQueue.isEmpty {
                        Text("Clear")
                            .font(appFont.font(size: 12, relativeTo: .caption1))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.3))
                    } else {
                        Text("\(store.reviewQueue.count)")
                            .font(appFont.font(size: 12, weight: .bold, relativeTo: .caption1))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.7))
                            .clipShape(Capsule())
                    }
                }
                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppearancePalette.ink.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .appSheet(isPresented: $showReviewQueue) {
                ReviewQueueSheet()
            }

            Text("Entries that didn't pass the quality gate during import. Promote or discard — nothing is lost.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
    }

    // MARK: - Developer (DEBUG-only)

    // ★ Whole section is `#if DEBUG` — it never ships. Stripped 2026-08-01:
    // "Simulate thread" (fabricated a fake ThreadSuggestion into the review
    // queue — a privacy-oath violation, deleted outright) and "Run Gate
    // Diagnostic Test" (read a ~/Desktop path absent on device, deleted) are
    // gone. What remains is dev-only: corpus maintenance (Reprocess / Backfill —
    // no honest user-facing home yet; promote to a real Settings "Maintenance"
    // section if ever user-exposed), the SB126 experimental tagging flag, and
    // the substrate-inspect long-press.
    #if DEBUG
    private var developerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // E fix-up 6 — the Mac card morph / entry open-close pickers moved to About › Mac feel (testing).
            reprocessRow

            backfillEmbeddingRow

            Toggle(isOn: $useCorpusAwareTagging) {
                Text("SB126 Stage 2 — corpus-aware tagging")
                    .font(.caption2)
                    .foregroundStyle(.orange.opacity(0.5))
            }
            .tint(.orange)
            .padding(.horizontal, 16)

            // ★ Brief L §1 — orb-separation dials retired: T ruled floor = 6. The value is baked into
            // `AnnulusTuning.breathingGap` and the ×radius term is deleted; the sliders/toggle are gone
            // and their persisted keys are purged in AirPadApp.

            // ★ Brief K §2 — one-shot export of EVERY app-domain UserDefaults key (not a prefix
            // allow-list — that can't find a key we didn't anticipate). Values only. T pastes it back.
            Button {
                tunerExportStatus = SettingsView.copyAllTunerState()
            } label: {
                Text(tunerExportStatus.isEmpty ? "Copy all tuner state → clipboard" : tunerExportStatus)
                    .font(.caption2).foregroundStyle(.orange.opacity(0.6))
            }
            .padding(.horizontal, 16)

            // SB139 Stage 1 — hidden long-press opens the substrate dev
            // inspect view. Label is faint on purpose; this surface is for
            // Thomas debugging the substrate, not for end users.
            Text("· · ·")
                .font(.caption2)
                .foregroundStyle(AppearancePalette.ink.opacity(0.12))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 12)
                .contentShape(Rectangle())
                #if DEBUG
                .onLongPressGesture(minimumDuration: 1.0) {
                    showSubstrateInspect = true
                }
                #endif
        }
        #if DEBUG
        .appSheet(isPresented: $showSubstrateInspect) {
            SubstrateInspectView()
                .environment(store)
        }
        #endif
    }

    /// ★ Brief K §2 — export EVERY app-domain UserDefaults key (excluding Apple's NS*/Apple*/com.apple.*
    /// system keys) to the pasteboard. A prefix allow-list can't surface a key we didn't anticipate —
    /// which is exactly the `count=1` result we're chasing — so dump the whole domain. Values only, no
    /// node content (UserDefaults holds config/dials, not corpus prose). TEMP — removable in one commit.
    static func copyAllTunerState() -> String {
        let all = UserDefaults.standard.dictionaryRepresentation()
        let keys = all.keys
            .filter { k in !(k.hasPrefix("NS") || k.hasPrefix("Apple") || k.hasPrefix("com.apple.")) }
            .sorted()
        var lines = ["===== AirPad TUNER — DIALED STATE (all app UserDefaults keys) =====",
                     "(keys NOT listed are still at their code seed default)"]
        for k in keys { lines.append("\(k) = \(String(describing: all[k] ?? ""))") }
        lines.append("count=\(keys.count)")
        lines.append("===== END =====")
        UIPasteboard.general.string = lines.joined(separator: "\n")
        return "Copied \(keys.count) keys to clipboard"
    }
    #endif

    @ViewBuilder
    private var reprocessRow: some View {
        let state = store.reprocessing
        let inFlight = state != nil && state?.done == false

        VStack(spacing: 4) {
            Button {
                Task { await store.reprocessUntaggedNodes() }
            } label: {
                Text(inFlight ? "Reprocessing…" : "Reprocess Untagged Nodes")
                    .font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(.orange.opacity(inFlight ? 0.3 : 0.5))
            }
            .buttonStyle(.plain)
            .disabled(inFlight)
            .frame(maxWidth: .infinity, alignment: .center)

            if let s = state {
                Text(reprocessStatusText(s))
                    .font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.35))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func reprocessStatusText(_ s: ReprocessingState) -> String {
        if s.done {
            return "\(s.total) attempted · \(s.tagged) tagged · \(s.failed) refused/failed"
        }
        return "\(s.current)/\(s.total) · \(s.tagged) tagged · \(s.failed) refused"
    }

    @ViewBuilder
    private var backfillEmbeddingRow: some View {
        let state = store.backfillingEmbeddings
        let inFlight = state != nil && state?.done == false

        VStack(spacing: 4) {
            Button {
                Task { await store.backfillContentEmbeddings() }
            } label: {
                Text(inFlight ? "Backfilling embeddings…" : "Backfill content embeddings")
                    .font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(.orange.opacity(inFlight ? 0.3 : 0.5))
            }
            .buttonStyle(.plain)
            .disabled(inFlight)
            .frame(maxWidth: .infinity, alignment: .center)

            if let s = state {
                Text(backfillStatusText(s))
                    .font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.35))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func backfillStatusText(_ s: BackfillEmbeddingState) -> String {
        if s.done {
            return "\(s.total) attempted · \(s.populated) populated · \(s.skippedNoContent) skipped"
        }
        return "\(s.current)/\(s.total) · \(s.populated) populated · \(s.skippedNoContent) skipped"
    }

    // MARK: - Corpus

    private var corpusSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Library")

            // Brief Z R3 — counts are the user's ROOM; the sample gets its own line.
            HStack(spacing: 16) {
                statBox(value: "\(store.corpusRoomNodes.count)", label: "Entries")
                statBox(value: "\(store.tags.count)", label: "Tags")
                statBox(value: "\(store.corpusRoomNodes.filter { $0.isMeta }.count)", label: "Threads")
            }
            if store.sampleLibraryPresent {
                Text("Sample Library: \(store.sampleNodeIDs.count) entries")
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }

            // Brief Y Part E — search-index coverage dial. Reads the block-reconciler
            // tally (nodes with a current index / nodes with text; no-text nodes
            // excluded) + the embedder version, shows "rebuilding…" while the
            // reconciler runs, and offers a foreground "Rebuild now" (same pacing).
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                if store.blockIndexRebuilding {
                    Text("Search index · rebuilding…")
                } else if let cov = store.blockIndexCoverage {
                    Text("Search index · \(cov.current)/\(cov.total) entries current · v\(BlockEmbeddingService.currentEmbedderVersion)")
                } else {
                    Text("Search index · checking…")
                }
                Spacer()
                Button("Rebuild now") {
                    Task { await store.rebuildBlockIndexNow() }
                }
                .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                .disabled(store.blockIndexRebuilding)
            }
            .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
            .foregroundStyle(AppearancePalette.ink.opacity(0.6))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppearancePalette.ink.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task { await store.refreshBlockIndexCoverage() }

            // Export library — not built (V1: hidden, T 2026-10-07 ruling 3; inventory 1.1 list).

            Button {
                showClearConfirmation = true
            } label: {
                HStack {
                    Image(systemName: "trash")
                    Text("Clear all entries")
                }
                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(.red.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                "Clear all entries?",
                isPresented: $showClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Everything", role: .destructive) {
                    Task { await store.clearAllData() }
                }
            } message: {
                Text("This will permanently delete all entries and cannot be undone.")
            }

            // Brief U Step 3 — add OR remove the bundled sample library on demand.
            // "Remove" (marker present) deletes exactly what was seeded, keyed to the
            // manifest, leaving the user's own notes untouched. "Add" (marker absent)
            // seeds it over the user's existing corpus — so T can have the sample
            // beside his real corpus without a fresh install. Always shown; the
            // launch auto-seed gate (empty corpus + no marker) is unchanged.
            Button {
                if store.sampleLibraryPresent {
                    showRemoveSampleConfirmation = true
                } else {
                    Task { await store.addSampleLibrary() }
                }
            } label: {
                HStack {
                    Image(systemName: store.sampleLibraryPresent
                          ? "sparkles.rectangle.stack" : "sparkles.rectangle.stack.fill")
                    Text(store.sampleLibraryPresent ? "Remove Sample Library" : "Add Sample Library")
                }
                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppearancePalette.ink.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                "Remove Sample Library?",
                isPresented: $showRemoveSampleConfirmation,
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    Task { await store.removeSampleLibrary() }
                }
            } message: {
                Text("Removes the bundled sample entries and their collections. Your own entries are not affected.")
            }
        }
    }

    private func statBox(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(appFont.font(size: 22, weight: .bold, relativeTo: .title2))
                .foregroundStyle(AppearancePalette.ink)
            Text(label)
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(AppearancePalette.ink.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("About")
            Text("AirPad")
                .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink)
            Text("It works around you. Not the other way around.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            // Brief AG3 — bring back every first-run callout (each shows again on its surface).
            Button {
                FirstRunCalloutKey.resetAll()
                tipsReset = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { tipsReset = false }
            } label: {
                HStack {
                    Image(systemName: tipsReset ? "checkmark" : "lightbulb")
                    Text(tipsReset ? "First-time tips will show again" : "Reset first-time tips")
                }
                .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppearancePalette.ink.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                Text("Version \(version) (\(build))")
                    .font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.25))
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
            .foregroundStyle(AppearancePalette.ink.opacity(0.35))
            .textCase(.uppercase)
            .tracking(0.6)
    }

    private func loadKeys() {
        // Brief AJ5 — cloud keys are neither loaded nor saved when the flag is off
        // (Release): the fields don't exist, and existing Keychain entries are LEFT
        // exactly as-is (never read back, never re-written, never deleted).
        if FeatureFlags.cloudProviders {
            anthropicKey   = KeychainHelper.load(key: "anthropicAPIKey")   ?? ""
            anthropicWorkspace = KeychainHelper.load(key: AnthropicClient.workspaceKeychainKey) ?? ""
            openAIKey      = KeychainHelper.load(key: "openAIAPIKey")      ?? ""
            deepSeekKey    = KeychainHelper.load(key: "deepSeekAPIKey")    ?? ""
        }
        braveSearchKey = KeychainHelper.load(key: WebSearchBackend.keychainKey) ?? ""
        tavilySearchKey = KeychainHelper.load(key: WebSearchBackend.tavilyKeychainKey) ?? ""
        ollamaEndpoint = KeychainHelper.load(key: "ollamaEndpoint")    ?? ""
        #if DEBUG
        // 1.1-D — stills/UI tests point Settings at a fake server the way routing already does (`configuredEndpoint`).
        if ollamaEndpoint.isEmpty, let e = UserDefaults.standard.string(forKey: "DebugEndpointURL") { ollamaEndpoint = e }
        #endif
        ollamaAPIToken = KeychainHelper.load(key: "ollamaAPIToken")    ?? ""
        hostPairing    = HostPairing.load()
        loadedKeyValues = ["anthropicAPIKey": anthropicKey, AnthropicClient.workspaceKeychainKey: anthropicWorkspace, "openAIAPIKey": openAIKey, "deepSeekAPIKey": deepSeekKey,
                           WebSearchBackend.keychainKey: braveSearchKey, WebSearchBackend.tavilyKeychainKey: tavilySearchKey,
                           "ollamaEndpoint": ollamaEndpoint, "ollamaAPIToken": ollamaAPIToken]
    }

    private func saveKeys() {
        // Mac D fix-up B2 — only what changed since `loadKeys` is written. Settings now saves whenever it closes (Esc and
        // the window close a Mac sheet without Done), and a key that failed to read (a locked device) shows empty: it
        // must never be "saved" as a delete.
        guard !loadedKeyValues.isEmpty else { return }   // not loaded yet: nothing the user typed to save
        func persistKey(_ key: String, value: String) {
            guard loadedKeyValues[key] != value else { return }
            self.persistKey(key, value: value)
            loadedKeyValues[key] = value
        }
        if FeatureFlags.cloudProviders {
            let claudeKeyChanged = loadedKeyValues["anthropicAPIKey"] != anthropicKey
                || loadedKeyValues[AnthropicClient.workspaceKeychainKey] != anthropicWorkspace
            persistKey("anthropicAPIKey", value: anthropicKey)
            persistKey(AnthropicClient.workspaceKeychainKey, value: anthropicWorkspace.trimmingCharacters(in: .whitespacesAndNewlines))
            persistKey("openAIAPIKey",    value: openAIKey)
            persistKey("deepSeekAPIKey",  value: deepSeekKey)
            // Cloud keys first cut — a new (or removed) key: list its models again, and re-derive who answers.
            if claudeKeyChanged {
                Task { @MainActor in
                    await ClaudeCatalog.shared.refresh()
                    HostCatalog.shared.refreshRoute()
                    NotificationCenter.default.post(name: .librarianRouteChanged, object: nil)
                }
            }
        }
        persistKey(WebSearchBackend.keychainKey, value: braveSearchKey)
        persistKey(WebSearchBackend.tavilyKeychainKey, value: tavilySearchKey)
        persistKey("ollamaEndpoint",  value: ollamaEndpoint)
        persistKey("ollamaAPIToken",  value: ollamaAPIToken)
    }

    private func persistKey(_ key: String, value: String) {
        if value.isEmpty {
            KeychainHelper.delete(key: key)
        } else {
            KeychainHelper.save(key: key, value: value)
        }
    }

    /// "Test connection" for the local-server (Ollama / LM Studio) endpoint — three honest,
    /// in-place outcomes. Empty short-circuits BEFORE the spinner (no attempt, no spinner-to-
    /// nothing). Otherwise it actually probes the endpoint via `ModelRouter.probeEndpoint`, which
    /// reuses the same path the live Librarian uses.
    private func testConnection() {
        let trimmed = ollamaEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            connectionTestResult = "Enter an endpoint above to test it."   // no connection attempt
            return
        }
        isTestingConnection = true
        connectionTestResult = nil
        Task {
            switch await ModelRouter.probeEndpoint(trimmed) {
            case .needsEndpoint:
                connectionTestResult = "Enter an endpoint above to test it."
            case .reachable(let server, let model):
                connectionTestResult = "✓ \(server)" + (model.map { " — chats use \($0)" } ?? " — no models yet")
                await HostCatalog.server.refreshServer()
            case .unreachable(let reason):
                connectionTestResult = "✗ \(reason)"
            }
            isTestingConnection = false
        }
    }

    /// ✓ green / ✗ red / neutral guidance (the empty-field line is not an error).
    private func connectionResultColor(_ result: String) -> Color {
        if result.hasPrefix("✓") { return .green }
        if result.hasPrefix("✗") { return .red.opacity(0.8) }
        return AppearancePalette.ink.opacity(0.55)
    }
}

/// 1.1-D — what answered at the endpoint ("Ollama 0.13.2", "LM Studio 0.4.14", "OpenAI-compatible server"), or why it
/// can't be reached; once something answered, the way into its models. Its OWN view, so it observes `HostCatalog.server`
/// (built inside the pushed destination's closure, it never re-rendered — the navdest stale-state trap).
private struct ServerDetectionRow: View {
    @Environment(\.appBodyFont) private var appFont
    @Binding var endpointText: String   // a binding: a plain value here is the destination's stale snapshot
    var body: some View {
        let server = HostCatalog.server
        if !endpointText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if server.isLoading && server.serverKind == nil {
                Text("Looking for the server…").font(appFont.font(size: 12, relativeTo: .caption1))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            } else if server.reachable, let kind = server.serverKind {
                NavigationLink(value: SettingsView.Dest.serverModels) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.label).font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                                .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                                .accessibilityIdentifier("settings.serverKind")
                            Text(server.chosen.map { "Models · chats use \(server.name($0))" } ?? "Models")
                                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppearancePalette.ink.opacity(0.3))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(AppearancePalette.ink.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.serverModels")
            } else if let err = server.serverError {
                VStack(alignment: .leading, spacing: 4) {
                    Label(err, systemImage: "wifi.slash").font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                        .accessibilityIdentifier("settings.serverError")
                    if server.serverUnreachable {
                        Text(CustomServer.networkHint).font(appFont.font(size: 12, relativeTo: .caption1))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.serverNetworkHint")
                    }
                }
            }
        }
    }
}

// MARK: - Wrapping flow layout for tag pills

private struct FlowLayoutSettings: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var height: CGFloat = 0
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if rowWidth + size.width + (rowWidth > 0 ? spacing : 0) > maxWidth {
                height += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += size.width + (rowWidth > 0 ? spacing : 0)
                rowHeight = max(rowHeight, size.height)
            }
        }
        height += rowHeight
        return CGSize(width: maxWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// The sheet's sizing (Mac batch C6) — not in the Mac's Settings panel (H4), which takes the slot's width.
private struct SettingsSheetSizing: ViewModifier {
    let inPanel: Bool
    func body(content: Content) -> some View {
        if inPanel {
            content
        } else {
            content.presentationBackground(AppearancePalette.bgBase).macSheetSize()
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Sweep 2c · 2.5 (ruling 5) — Settings › Library: keep the library downloaded on this Mac, on by default, with the
/// library's size beside it. Every build (App Store too). Off: AirPad stops asking iCloud to bring back what macOS
/// evicted (`MacLibraryKeeper`); nothing already downloaded is removed.
private struct MacKeepDownloadedRow: View {
    @Environment(\.appBodyFont) private var appFont
    @AppStorage(MacKeepDownloaded.key) private var keep = true
    @State private var size = MacLibrarySize.shared
    var body: some View {
        Section {
            Toggle(isOn: $keep) {
                HStack(spacing: 8) {
                    Text("Keep the library on this Mac")
                        .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(AppearancePalette.ink)
                    Spacer(minLength: 8)
                    Text(size.text)
                        .font(appFont.font(size: 13, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .accessibilityIdentifier("settingsKeepDownloadedSize")
                }
            }
            .tint(Color(hexString: "1B59C2"))
            .accessibilityIdentifier("settingsKeepDownloaded")
            .onChange(of: keep) { _, on in
                MacProofLog.note("2.5", "Settings switch \(on ? "on" : "off")")
                Task { await MacLibraryKeeper.shared.switchChanged() }
            }
            .task { await MacLibraryKeeper.shared.measureIfNeeded() }
        } footer: {
            Text("AirPad asks iCloud to bring back any of your library macOS removed to save space, so photos and documents open at once.")
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.4))
        }
    }
}
#endif

#if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
/// E fix-up 6 (M7/M8) — T's Mac feel switches: Settings › About, 5 taps on the version line. Defaults are Companion's
/// recommendations (instant entries, the Mac morph timing, the search fade's starting values); each switch brings
/// back today's behaviour or tunes by eye. Compiled out of App Store archives (DEVSWITCHES).
private struct MacFeelSwitchesPanel: View {
    @AppStorage(macInstantNavigationKey) private var instant = true
    @AppStorage(MacCardMorph.key) private var morph = "mac"
    @AppStorage(MacFeelSwitches.searchFadeStrengthKey) private var fadeStrength = MacFeelSwitches.searchFadeStrengthDefault
    @AppStorage(MacFeelSwitches.searchFadeHeightKey) private var fadeHeight = MacFeelSwitches.searchFadeHeightDefault
    // Sweep 2c · 3.4 — the photo hero's place (Blur — 2c follow-ups · 5, T's ruling, the default — / B / C), its side
    // fade (B / C and the blob hero) and band height.
    @AppStorage(MacHeroPlacement.key) private var heroPlacement = MacHeroPlacement.blur.rawValue
    @AppStorage(MacHeroPlacement.fadeKey) private var heroFade = MacHeroPlacement.fadeDefault
    @AppStorage(MacHeroPlacement.heightKey) private var heroHeight = MacHeroPlacement.heightDefault
    // Sweep 2b · 2.2 — the Cards collection-view spike (MacCardsSpike.swift); the same keys are the bench's launch args.
    @AppStorage(MacCardsSpike.engineKey) private var cardsEngine = "today"
    @AppStorage(MacCardsSpike.resizeKey) private var cardsResize = "relayout"
    @AppStorage(MacCardsSpike.clickKey) private var cardsClick = "open"
    // Sweep 2c · 1.3 — Cards / List / Recents on the shared collection view (MacEntryCollection), or today's SwiftUI views.
    @AppStorage(MacCollectionViews.key) private var collectionViews = "new"
    // Sweep 2c · 1.5 — the hovered card comes alive (MacHoverAlive); off by default.
    @AppStorage(MacHoverAlive.key) private var hoverAlive = false
    // Sweep 2c · 6 fix (SF2) — an attachment drags out to the Finder (proved unreliable: off by default).
    @AppStorage(MacDragOut.key) private var dragOut = false
    // Sweep 2b · 4.6 — keep the library downloaded on the Mac (MacLibraryKeeper); on by default.
    @AppStorage(MacKeepDownloaded.key) private var keepDownloaded = true
    @State private var keeperSummary = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mac feel (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            // Sweep 2c · 2.11 — short segment labels (the long ones were cut off in the column); B "click selects" =
            // double-click / Return opens; A = a grid whose card is not resized.
            Picker("Entry open / close", selection: $instant) {
                Text("Instant").tag(true)
                Text("Slide (old)").tag(false)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelEntryNav")
            Picker("Orb → card", selection: $morph) {
                Text("Mac 0.22 s").tag("mac")
                Text("iPhone 0.37 s").tag("iphone")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelMorph")
            Text("Search fade (Librarian panel)").font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            HStack {
                Text("Strength").frame(width: 70, alignment: .leading)
                Slider(value: $fadeStrength, in: 0...0.6).accessibilityIdentifier("macFeelFadeStrength")
                Text(String(format: "%.2f", fadeStrength)).monospacedDigit().frame(width: 40)
            }
            HStack {
                Text("Height").frame(width: 70, alignment: .leading)
                Slider(value: $fadeHeight, in: 40...400, step: 10).accessibilityIdentifier("macFeelFadeHeight")
                Text("\(Int(fadeHeight)) pt").monospacedDigit().frame(width: 50)
            }
            Text("Entry hero (sweep 2c · 3.4)").font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            Picker("Photo hero", selection: $heroPlacement) {
                Text("Blur").tag(MacHeroPlacement.blur.rawValue)
                Text("B: centred").tag(MacHeroPlacement.b.rawValue)
                Text("C: text's edge").tag(MacHeroPlacement.c.rawValue)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelHeroPlacement")
            HStack {
                Text("Side fade").frame(width: 70, alignment: .leading)
                Slider(value: $heroFade, in: 0.02...0.45, step: 0.01).accessibilityIdentifier("macFeelHeroFade")
                Text("\(Int(heroFade * 100)) %").monospacedDigit().frame(width: 50)
            }
            HStack {
                Text("Height").frame(width: 70, alignment: .leading)
                Slider(value: $heroHeight, in: 200...560, step: 10).accessibilityIdentifier("macFeelHeroHeight")
                Text("\(Int(heroHeight)) pt").monospacedDigit().frame(width: 50)
            }
            Text("Cards spike (sweep 2b)").font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            Picker("Cards engine", selection: $cardsEngine) {
                Text("Today").tag("today")
                Text("A: grid").tag("A")
                Text("B: coll. view").tag("B")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelCardsEngine")
            Picker("B: on a width change", selection: $cardsResize) {
                Text("Re-lay out").tag("relayout")
                Text("Scale, settle").tag("scale")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelCardsResize")
            Picker("B: click", selection: $cardsClick) {
                Text("Click opens").tag("open")
                Text("Click selects").tag("select")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelCardsClick")
            Text("Collection views (sweep 2c · 1.3; the spike's A / B win while on)").font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            Picker("Cards / List / Recents", selection: $collectionViews) {
                Text("New").tag("new")
                Text("Old (SwiftUI)").tag("old")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("macFeelCollectionViews")
            // Sweep 2c · 1.5 — one card at a time, never under Reduce Motion; applies at once.
            Toggle("Hovered card comes alive (sweep 2c · 1.5)", isOn: $hoverAlive)
                .accessibilityIdentifier("macFeelHoverAlive")
                .onChange(of: hoverAlive) { _, _ in MacHoverAlive.switchChanged() }
            // Sweep 2c · 6 fix (SF2) — Save a Copy (⌘⇧R) is the way out; this brings back the unreliable drag-out to test it.
            Toggle("Drag a photo or document out to the Finder (sweep 2c · 3.1, unreliable)", isOn: $dragOut)
                .accessibilityIdentifier("macFeelDragOut")
            // Sweep 2c · 2.5 — the switch itself is in Settings › Library now (every build); the last sweep's line stays here.
            Text("Library on this Mac (sweep 2b · 4.6; the switch: Settings › Library)").font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            Text(keeperSummary.isEmpty ? MacLibraryKeeper.lastSummary : keeperSummary)
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                .accessibilityIdentifier("macFeelKeepDownloadedStatus")
                .onAppear { keeperSummary = MacLibraryKeeper.lastSummary }
                .onChange(of: keepDownloaded) { _, _ in   // Reset puts it back on
                    Task { await MacLibraryKeeper.shared.switchChanged() }
                }
            HStack(spacing: 12) {
                Button(copied ? "Copied" : "Copy values") {
                    UIPasteboard.general.string = """
                    Mac feel (E fix-up 6)
                    entry open / close: \(instant ? "instant" : "slide")
                    orb → card morph: \(morph == "mac" ? "Mac timing" : "iPhone timing")
                    search fade strength: \(String(format: "%.2f", fadeStrength))
                    search fade height: \(Int(fadeHeight)) pt
                    photo hero: \(heroPlacement == MacHeroPlacement.c.rawValue ? "C, from the text's edge, fading right" : heroPlacement == MacHeroPlacement.b.rawValue ? "B, centred, fading both sides" : "Blur, centred over a blurred copy of itself")
                    hero side fade: \(Int(heroFade * 100)) % of the photo
                    hero height: \(Int(heroHeight)) pt
                    cards engine: \(cardsEngine)
                    cards B width change: \(cardsResize)
                    cards B click: \(cardsClick)
                    collection views: \(collectionViews)
                    hovered card comes alive: \(hoverAlive ? "on" : "off")
                    attachment drag-out: \(dragOut ? "on" : "off")
                    keep library downloaded: \(keepDownloaded ? "on" : "off")
                    """
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .accessibilityIdentifier("macFeelCopy")
                Button("Reset") {
                    instant = true; morph = "mac"
                    fadeStrength = MacFeelSwitches.searchFadeStrengthDefault; fadeHeight = MacFeelSwitches.searchFadeHeightDefault
                    heroPlacement = MacHeroPlacement.blur.rawValue; heroFade = MacHeroPlacement.fadeDefault
                    heroHeight = MacHeroPlacement.heightDefault
                    cardsEngine = "today"; cardsResize = "relayout"; cardsClick = "open"
                    collectionViews = "new"
                    hoverAlive = false
                    dragOut = false
                    keepDownloaded = true
                }
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .background(AppearancePalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macFeelSwitches")
    }
}
#endif
