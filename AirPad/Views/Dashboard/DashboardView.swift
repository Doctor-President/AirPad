import SwiftUI

/// Dashboard — app root.
///
/// Layout (top → bottom):
///   1. Header — AirPad wordmark centered, right-aligned Inbox + Recents +
///      Settings icons. Inbox badge stub = 0 (hidden when zero).
///   2. Today section — `TodayCardView`. Journal prompt opens today's journal
///      node via `CorpusStore.findOrCreateTodayJournalNode`.
///   3. Collections section — Corpus row pinned first (visually distinct:
///      larger text, more vertical padding) and routes to canvas via entry-
///      mode flip. User-collection rows + Journal route to a scoped canvas
///      via `router.entryMode = .collectionCanvas(id:)` (Canvas Chrome arc
///      D1c — was a NavigationStack push pre-D1c, but the inner stack in
///      CanvasView/VerticalScrollView collided with the dashboard's outer one).
///   4. Persistent floating "+" bottom-right — routes to QuikCapture with
///      `.dashboard` origin so the exit pill returns here rather than
///      suspending the app (c4.6).
/// Routes pushed onto the Dashboard's stack. Recents and node details are
/// both children of the Dashboard hub: Recents → Dashboard is a native pop;
/// Recents → Detail stacks deeper on the same path.
enum DashboardRoute: Hashable {
    case recents
    case priority
    case node(Node)
    /// Passage-free FM chat surface (`ChatView`). Pushed via the header
    /// chat icon. Detail-depth math (`detailDepth(count:)` + `landingOnStack`)
    /// treats this as a landing so the Librarian panel doesn't duck while the
    /// chat lane is open.
    case chat
}

struct DashboardView: View {

    /// Seeds the initial stack. `.recents` lands the app on Recents with the
    /// hub one pop beneath (cold-launch landing); nil opens the hub directly
    /// (returning from a canvas). Only read at creation — afterwards `path`
    /// is the source of truth.
    let initialRoute: DashboardRoute?

    init(initialRoute: DashboardRoute? = nil) {
        self.initialRoute = initialRoute
        var p = NavigationPath()
        if let r = initialRoute { p.append(r) }
        _path = State(initialValue: p)
        _landingOnStack = State(initialValue: initialRoute.map(Self.isLanding) ?? false)
    }

    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    @Environment(QuarantineStore.self) private var quarantineStore
    /// Brief BF — the app-wide content face (Dashboard eyebrow + collection names follow it).
    @Environment(\.appBodyFont) private var appFont
    /// Sweep 2c · 1.3 speed — false while this Dashboard is the Mac's Today or Recents kept built but hidden
    /// (`MacKeptPlaces`): it hands nothing up (detail depth, an entry to open, "back to Today") until shown again.
    @Environment(\.macPlaceActivity) private var placeActivity
    private var placeActive: Bool { placeActivity.active }

    // Related-nav fix (2026-08-24): the dashboard stack path is TYPE-ERASED
    // (`NavigationPath`), NOT a typed `[DashboardRoute]`. A Related link fires
    // `NavigationLink(value: NodeDetailRoute)`; a typed `[DashboardRoute]` path
    // silently DROPS that push (wrong element type) — the Recents→detail→Related
    // "tap registers but never navigates" bug. Type-erased path accepts it.
    @State private var path: NavigationPath
    /// Whether a non-detail LANDING screen (.recents / .priority / .chat) is on the
    /// stack. NavigationPath can't be inspected, so `detailDepth` subtracts this
    /// instead of filtering `.node` cases. A landing is always the FIRST push and
    /// the stack bottom, so it's present until the stack returns to root.
    @State private var landingOnStack: Bool
    /// Sweep 2c · 1.3 speed — the Mac's kept Recents was popped to its hub (Back to Today) and is hidden: its Recents
    /// goes back on the stack in idle time (or at once if shown first).
    @State private var relandWhenIdle = false
    /// Sweep 2c · 1.3 speed — the Mac's kept Today while hidden: the entries it showed (its body doesn't read the store,
    /// so an edit elsewhere doesn't re-sort a Today no one sees; shown again it reads them live).
    @State private var heldToday: (nodes: [Node], priority: [Node])?

    private static func isLanding(_ route: DashboardRoute) -> Bool {
        switch route {
        case .recents, .priority, .chat: return true
        case .node: return false
        }
    }

    /// Pushes a `DashboardRoute` and tracks a landing screen. Related links push
    /// `NodeDetailRoute` directly through the NavigationLink (bypassing this) and
    /// count as details in `detailDepth`.
    private func push(_ route: DashboardRoute) {
        if Self.isLanding(route) { landingOnStack = true }
        path.append(route)
    }
    @State private var renameTarget: NodeCollection?
    @State private var deleteTarget: NodeCollection?
    @State private var colorTarget: CollectionColorTarget?   // Mac batch E6
    @State private var showCreateCollectionSheet = false
    @State private var showCollectionReorder = false
    @State private var showSettings = false
    /// 1.1-A (A1) — the header's ≡ opens the SAME slide-out menu as the canvas (was a gear straight to Settings).
    @State private var showMenu = false
    @State private var showAppearancePanel = false
    @State private var showQuarantineReview = false
    /// Brief T — sample-library strip confirm + persisted collapse state
    /// (default false = expanded on first open). @AppStorage is fine here: the
    /// dashboard body is not a continuously-relaid-out surface, so the per-eval
    /// UserDefaults read is negligible (unlike the chat-tuner drag path).
    @State private var showRemoveSampleConfirmation = false
    @AppStorage("com.airpad.sampleStrip.collapsed") private var sampleStripCollapsed = false

    /// Dashboard Stage 3 — rows are derived at render time from
    /// `CorpusStore`. Virtual Corpus + Journal rows are prepended to the
    /// persisted user collections; counts and `lastEntryAt` are computed
    /// from `Node.collectionIDs` membership (and `Node.journalDate` for the
    /// Journal row) so they stay honest as nodes are added or moved.
    /// Brief U — the sample is SEPARATE: Corpus/Journal count only the user's
    /// nodes (`store.userNodes`) and COLLECTIONS omits the sample's collections.
    /// The sample gets its own region (`samplePane`). When no sample is seeded
    /// `userNodes == nodes` and `sampleCollectionIDs` is empty, so this is
    /// byte-for-byte the old behaviour.
    private var displayedCollections: [NodeCollection] {
        let userNodes = store.userNodes
        let corpus = NodeCollection(
            id: NodeCollection.corpusID,
            name: "Library",
            nodeCount: userNodes.count,
            lastEntryAt: userNodes.map(\.createdAt).max()
        )
        let journalNodes = userNodes.filter { $0.journalDate != nil }
        let journal = NodeCollection(
            id: NodeCollection.journalID,
            name: "Journal",
            nodeCount: journalNodes.count,
            lastEntryAt: journalNodes.compactMap(\.journalDate).max()
        )
        let userRows: [NodeCollection] = store.collections
            .filter { !store.sampleCollectionIDs.contains($0.id) }
            .map { collection in
                let members = userNodes.filter { $0.collectionIDs.contains(collection.id) }
                var row = collection
                row.nodeCount = members.count
                row.lastEntryAt = members.map(\.createdAt).max()
                return row
            }
        return [corpus, journal] + userRows
    }

    /// Brief U — the sample's OWN collections, in the sample's declared order (the
    /// seeder appends them to `store.collections` in bundle order, so filtering
    /// preserves it). Counts come from the sample's nodes. Empty when no sample.
    private var sampleDisplayedCollections: [NodeCollection] {
        store.collections
            .filter { store.sampleCollectionIDs.contains($0.id) }
            .map { collection in
                let members = store.hidingPrivate(store.nodes).filter { $0.collectionIDs.contains(collection.id) }   // 1.1-C
                var row = collection
                row.nodeCount = members.count
                row.lastEntryAt = members.map(\.createdAt).max()
                return row
            }
    }

    /// Brief U — the sample's "Corpus" row (all sample nodes), shown at the foot of
    /// the sample pane's collection list. Routes to `.sampleCanvas` (a node-set
    /// scope), never a collection, so it can't seed a capture default.
    private var sampleCorpusRow: NodeCollection {
        let sampleNodes = store.hidingPrivate(store.nodes).filter { store.isSample($0.id) }   // 1.1-C
        return NodeCollection(
            id: NodeCollection.sampleScopeID,
            name: "Library",
            nodeCount: sampleNodes.count,
            lastEntryAt: sampleNodes.map(\.createdAt).max()
        )
    }

    /// Sweep 1 · 1.4 (sheet C) — on the Mac, the sidebar's Recents is a Dashboard whose stack starts with Recents pushed,
    /// and popping it changes the place to Today (a NEW Dashboard: D fix-up B4), so this one's hub is never seen. It was
    /// still built under Recents on every switch (the Today panes, their six tiles, a second lava lamp). The ground stays.
    /// `-MacPerfAB oldrecents` (bench) = as before.
    private var macRecentsHost: Bool { RunningOnMac.isMac && initialRoute == .recents && !perfAB("oldrecents") }

    /// Mac batch D4 — the Dashboard's width, for its pane grid.
    @State private var macWidth: CGFloat = 0

    /// Mac batch E3 — Today on the Mac, T's v3 pick "compact": one column (max 860 pt) centred on the Dashboard's ground.
    /// Sweep 1 · N11 [T ruled "yes"]: Today = the date with the journal field, ONE "Recent" shelf (six tiles — hero image
    /// or the entry's own gradient — most recently edited first, "See all" opens Recents; three a row when narrow), then
    /// Priority. (Was Activity | Priority + "Pick up again".) No collections: the sidebar lists them.
    private var macCompactHome: some View {
        let recent = macHomeNodes.sorted { $0.updatedAt > $1.updatedAt }
        let today = macHomeNodes.filter { Calendar.current.isDateInToday($0.createdAt) }.count
        let wide = macWidth - macFloatingInset >= 700
        return VStack(alignment: .leading, spacing: 14) {
            TodayCardView(recentNodes: [], onJournalPromptTap: openTodayJournal, onRecentTap: { push(.node($0)) },
                          showsActivity: false,
                          dateNote: today == 0 ? nil : (today == 1 ? "1 entry today" : "\(today) entries today"))
            macRecentPane(Array(recent.prefix(6)), perRow: wide ? 6 : 3)
            macPriorityPane
        }
        .frame(maxWidth: 860)
        #if DEBUG
        // 2c follow-ups (item 1) — `-MacBatchESelfTest`: the home column as laid out (window coords). On macOS 27.2.1 the
        // accessibility frame keeps its first width after a resize, so the test reads this.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            let k = initialRoute == .recents ? "recents" : "today"
            KeptPlaceProbe.home[k] = $0; KeptPlaceProbe.homeWidthRead[k] = macWidth
        }
        #endif
        .frame(maxWidth: .infinity)
        .padding(.trailing, macFloatingInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macTodayHome-\(wide ? 2 : 1)")
    }

    /// E fix-up 4 (K6) — a floating Librarian / Settings panel covers the content's right side: Today centres in what's
    /// left (as G4 does for the Map's card) and stacks Activity over Priority when that gets narrow. 0 when it's docked.
    private var macFloatingInset: CGFloat {
        #if targetEnvironment(macCatalyst)
        MacLayout.shared.floatingPanelFootprint
        #else
        0
        #endif
    }

    /// The entries Today reads: the user's own (the sample has its own place). DEBUG `-MacTodaySample YES` reads the
    /// Sample Library instead, for stills of a fresh scratch.
    private var macHomeNodes: [Node] {
        if let held = heldToday { return held.nodes }   // 1.3 speed — kept hidden: what it showed
        #if DEBUG
        if initialRoute == nil { KeptPlaceProbe.live("today") }
        #endif
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "MacTodaySample") { return store.hidingPrivate(store.nodes).filter { store.isSample($0.id) } }
        #endif
        return store.userNodes
    }

    private func macPaneLabel(_ text: String) -> some View {
        Text(text)
            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
            .dashSecondaryInk(0.4)
            .textCase(.uppercase)
            .tracking(0.8)
    }

    private func macPaneRow(_ title: String, trailing: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(appFont.font(size: 14))
                    .dashSecondaryInk(0.85)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing)
                        .font(appFont.font(size: 12))
                        .monospacedDigit()
                        .dashSecondaryInk(0.45)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var macPriorityPane: some View {
        let flagged = heldToday?.priority ?? store.priorityNodes
        return VStack(alignment: .leading, spacing: 4) {
            macPaneLabel("Priority").padding(.bottom, 4)
            if flagged.isEmpty && store.libraryOpening {
                LibraryOpeningNote(compact: true)   // library presence: not "Nothing flagged" while the library is read
            } else if flagged.isEmpty {
                Text("Nothing flagged").font(appFont.font(size: 14)).dashSecondaryInk(0.4).padding(.vertical, 8)
            } else {
                ForEach(flagged.prefix(flagged.count > 3 ? 2 : 3)) { node in
                    macPaneRow(node.title.isEmpty ? (node.untitledDisplayText ?? "Untitled") : node.title, trailing: nil) {
                        push(.node(node))
                    }
                }
                if flagged.count > 3 {
                    macPaneRow("\(flagged.count - 2) more", trailing: "›") { push(.priority) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dashboardPaneSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macTodayPriority")
    }

    /// Sweep 1 · N11 — the "Recent" shelf: up to six tiles in rows of `perRow`; "See all" opens Recents.
    private func macRecentPane(_ nodes: [Node], perRow: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                macPaneLabel("Recent")
                Spacer(minLength: 8)
                if !nodes.isEmpty {
                    Button { push(.recents) } label: {
                        Text("See all").font(appFont.font(size: 13, weight: .medium)).dashSecondaryInk(0.6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("macTodayRecentSeeAll")
                }
            }
            if nodes.isEmpty && store.libraryOpening {
                LibraryOpeningNote(compact: true)   // library presence: not "Nothing yet" while the library is read
            } else if nodes.isEmpty {
                Text("Nothing yet").font(appFont.font(size: 14)).dashSecondaryInk(0.4).padding(.vertical, 8)
            } else {
                let rows = stride(from: 0, to: nodes.count, by: perRow).map { Array(nodes[$0..<min($0 + perRow, nodes.count)]) }
                VStack(spacing: 12) {
                    ForEach(rows.indices, id: \.self) { r in
                        HStack(spacing: 12) {
                            ForEach(rows[r]) { node in MacPickUpTile(node: node) { push(.node(node)) } }
                            ForEach(0..<(perRow - rows[r].count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashboardPaneSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macTodayRecent")
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        NavigationStack(path: $path) {
            ZStack {
                Color.black.ignoresSafeArea()
                if !macRecentsHost {
                    DashboardLavaLamp()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if !RunningOnMac.isMac {   // D fix-up F4 — the logo + chats/≡ pill repeat the Mac toolbar
                                header
                                    .padding(.top, 6)
                            }
                            if RunningOnMac.isMac {
                                macCompactHome   // Mac batch E3 — T's v3 pick (was D4's reflowing pane grid)
                                    .padding(.top, 28)
                            } else {
                                todaySection
                                quickReentrySection
                                if store.sampleLibraryPresent { samplePane }
                                collectionsSection
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, RunningOnMac.isMac ? 40 : 120)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { macWidth = $0 }
                }

                if !RunningOnMac.isMac { floatingPlusButton }   // Mac batch D1 — the toolbar's + New Entry

                CanvasSlideOutMenu(
                    isPresented: $showMenu,
                    filterActiveCount: 0,
                    quarantineCount: quarantineStore.entries.count,
                    onAnalyze: { Task { store.runCorpusAnalysis(trigger: .manual) } },
                    onFilter: nil,
                    onSettings: { showSettings = true },
                    onQuarantineReview: { showQuarantineReview = true },
                    onAppearance: { showAppearancePanel = true }
                )
            }
            .toolbar(.hidden, for: .navigationBar) // dashboard renders its own header
            .navigationDestination(for: DashboardRoute.self) { route in
                switch route {
                case .recents:
                    RecentsView(onOpenNode: { node in push(.node(node)) })
                case .priority:
                    PriorityView(onOpenNode: { node in push(.node(node)) })
                case .node(let node):
                    NodeDetailView(nodeID: node.id)
                case .chat:
                    ChatView()
                }
            }
            // In-detail link-following (backlinks, suggestion preview) from a
            // detail pushed on the dashboard stack STACKS here too, carrying the
            // optional entryID. See `NodeDetailRoute`. (Dashboard's own handoff
            // already appends, so it never had the swap defect — but backlinks
            // still need this destination registered to resolve.)
            .navigationDestination(for: NodeDetailRoute.self) { route in
                NodeDetailView(nodeID: route.nodeID, focusEntryID: route.entryID)
            }
            .appSheet(item: $renameTarget) { collection in
                RenameCollectionSheet(collectionID: collection.id, currentName: collection.name)
            }
            .appSheet(item: $colorTarget) { t in   // Mac batch E6 — long-press › Colour…
                CollectionColorSheet(collectionID: t.id, name: t.name)
            }
            #if DEBUG
            .task {   // E6 stills — `-OpenCollectionColor Film` (iPhone / iPad)
                guard !RunningOnMac.isMac, let n = UserDefaults.standard.string(forKey: "OpenCollectionColor") else { return }
                for _ in 0..<80 where !store.collections.contains(where: { $0.name == n }) { try? await Task.sleep(nanoseconds: 250_000_000) }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let c = store.collections.first(where: { $0.name == n }) { colorTarget = CollectionColorTarget(id: c.id, name: c.name) }
            }
            #endif
            .appSheet(isPresented: $showCreateCollectionSheet) {
                CollectionCreationSheet { _ in }
            }
            .appSheet(isPresented: $showCollectionReorder) {
                CollectionReorderSheet(collections: store.collections)
                    .environment(store)
            }
            .appSheet(isPresented: $showSettings) {
                SettingsView()
            }
            .appSheet(isPresented: $showAppearancePanel) {
                AppearancePanel()
            }
            #if DEBUG
            .onAppear {   // 1.1-A stills — see CanvasChrome
                if ProcessInfo.processInfo.arguments.contains("-OpenMenu") { showMenu = true }
                if ProcessInfo.processInfo.arguments.contains("-OpenAppearancePanel") { showAppearancePanel = true }
            }
            #endif
            .appSheet(isPresented: $showQuarantineReview) {
                QuarantineReviewSheet()
            }
            // In-app capture overlay handoff. The overlay (mounted at
            // ContentView) writes the picked / newly-captured node ID into
            // `router.pendingNodeNavigationID`; here we resolve it against
            // the store and push onto the dashboard's own NavigationStack.
            // Clear the field after handling so it fires exactly once.
            .onChange(of: router.pendingNodeNavigationID) { _, newValue in
                guard placeActive, let id = newValue,
                      let node = store.nodes.first(where: { $0.id == id })
                else { return }
                push(.node(node))
                router.pendingNodeNavigationID = nil
            }
            // Capture-mode "Done" now returns to origin via NodeDetailView's
            // `dismiss()` (pops the pushed capture detail back to whatever surface
            // summoned it — Recents/Dashboard included), so no forced path reset
            // lives here anymore. See NodeDetailView.finishCapture.
            // Authoritative depth signal. The path now mixes an optional landing
            // (.recents/.priority/.chat) with node details AND Related-pushed
            // NodeDetailRoutes, and is type-erased (can't be filtered) — so
            // `detailDepth(count:)` subtracts the single possible landing from the
            // raw count. ContentView's `isInDetailView` handler reads this for
            // first-enter / last-exit panel choreography. Reset the landing flag
            // when the stack empties (a landing is the bottom, popped last).
            .onChange(of: path) { _, newPath in
                if newPath.isEmpty { landingOnStack = false }
                guard placeActive else { return }
                // Mac D fix-up B4 — Recents is a place of its own on the Mac (the sidebar's Recents): popping it (the
                // toolbar ‹ / Go › Back) lands on Today, and the place says so — not Today under a "Recents" title.
                if RunningOnMac.isMac, newPath.isEmpty, router.entryMode == .recents { router.entryMode = .dashboard }
                store.detailViewDepth = detailDepth(count: newPath.count)
            }
            .onAppear { if placeActive { store.detailViewDepth = detailDepth(count: path.count) } }
            // Sweep 2c · 1.3 speed — kept built on the Mac (MacKeptPlaces): shown again, it says how deep it is (as an
            // appearing one did); hidden, it goes back to how a new one starts (an open entry closed, Recents at the
            // bottom of its stack), without the slide.
            // (Recents popped by Back: its landing is pushed again in idle time, not in the switch to Today.)
            .onPlaceActivityChange { active in
                var t = Transaction(); t.disablesAnimations = true
                heldToday = active || initialRoute != nil ? nil : (macHomeNodes, store.priorityNodes)
                #if DEBUG
                if initialRoute == nil { KeptPlaceProbe.held["today"] = heldToday != nil }
                #endif
                if active {
                    if relandWhenIdle, let r = initialRoute { relandWhenIdle = false; withTransaction(t) { push(r) } }
                    store.detailViewDepth = detailDepth(count: path.count)
                } else if initialRoute != nil, path.isEmpty {
                    relandWhenIdle = true
                } else if path.count > (initialRoute == nil ? 0 : 1) {
                    var fresh = NavigationPath()
                    if let r = initialRoute { fresh.append(r) }
                    withTransaction(t) { path = fresh; landingOnStack = initialRoute.map(Self.isLanding) ?? false }
                }
            }
            .task(id: relandWhenIdle) {
                guard relandWhenIdle, let r = initialRoute else { return }
                #if targetEnvironment(macCatalyst)
                await MacIdle.wait()
                #endif
                guard relandWhenIdle, !Task.isCancelled else { return }
                relandWhenIdle = false
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { push(r) }
            }
            .navigationHistory($path)   // Mac batch C1 — Go › Back / Forward
            // Mac batch C1 — Go › Today on the Dashboard itself: back to its top.
            .onAppCommand("DashboardView.today") { if $0 == .today, router.entryMode == .dashboard { path = NavigationPath() } }
            .confirmationDialog(
                deleteTarget.map { "Delete \"\($0.name)\"?" } ?? "Delete collection?",
                isPresented: deleteDialogBinding,
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { collection in
                Button("Delete", role: .destructive) {
                    Task { await store.deleteCollection(id: collection.id) }
                }
                Button("Cancel", role: .cancel) { }
            } message: { _ in
                Text("Its entries stay in your library.")
            }
        }
        .macInstantNavigation(path.count)   // E fix-up 6 (M7)
    }

    private var deleteDialogBinding: Binding<Bool> {
        Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )
    }

    /// Detail depth = node-detail screens on the stack = total pushes minus the
    /// single optional landing (.recents/.priority/.chat). Keeps `isInDetailView`
    /// (Librarian panel raise/duck) correct when a landing is on top.
    private func detailDepth(count: Int) -> Int {
        max(0, count - (landingOnStack ? 1 : 0))
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            Image("AirPadLogo")
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(AppearancePalette.ink)
                .frame(height: 56)
                .frame(maxWidth: .infinity, alignment: .center)

            HStack {
                Spacer()
                headerPill
            }
        }
        .frame(height: 48)
    }

    /// #3 — the chat / settings icons grouped into ONE liquid-glass pill,
    /// reusing the STANDARD `chromeSurface(Capsule())` chrome treatment (the same
    /// Map/Card/List chrome glass), NOT the #2 peek-pill style. Icons use the
    /// adaptive `AppearancePalette.ink` (dark #FFFFFF byte-identical; light
    /// dark-ink so they read on the light glass over parchment).
    /// ws-librarian-cleanup (2026-08-19): the middle Inbox icon (`inboxPillIcon`) was a dead pill —
    /// empty Button action + a hardcoded `badgeCount = 0` making the badge branch unreachable, with
    /// no roadmap story — removed.
    private var headerPill: some View {
        HStack(spacing: 2) {
            pillIcon("bubble.left.and.bubble.right.fill", size: 16) { router.showChatsList = true }
            pillIcon("line.3.horizontal", size: 16) { showMenu = true }   // 1.1-A (A1) — the menu, not Settings directly
                .accessibilityLabel("Menu")
                .accessibilityIdentifier("dashboard.menu")
        }
        .padding(.horizontal, 4)
        .chromeSurface(Capsule())
    }

    private func pillIcon(_ systemName: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Today

    private var todaySection: some View {
        TodayCardView(
            recentNodes: recentNodes,
            onJournalPromptTap: openTodayJournal,
            onRecentTap: { node in push(.node(node)) }
        )
    }

    private var recentNodes: [Node] {
        // Brief U — the Today "Activity" list shows only the user's own nodes; the
        // sample never appears here (it has its own region).
        store.userNodes
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(3)
            .map { $0 }
    }

    private func openTodayJournal() {
        Task {
            if let node = await store.findOrCreateTodayJournalNode() {
                push(.node(node))
            }
        }
    }

    // MARK: - Recents row

    /// Sits between Today and the Collections eyebrow. Distinct treatment
    /// from `CollectionRow` (no `.thinMaterial` card, no subtitle) so it
    /// reads as a sibling navigation row to the Collections list, not as
    /// one of the collections.
    /// Quick re-entry cluster — Priority (when non-empty) stacked over Recents in
    /// ONE grouped pane with a hairline between, the SAME treatment as the
    /// Collections pane (not two separate floating panes — T, 2026-07-30). When
    /// Priority is empty the pane is just Recents: no hairline, no gap, no empty
    /// container.
    private var quickReentrySection: some View {
        VStack(spacing: 0) {
            if !store.priorityNodes.isEmpty {
                priorityRow
                collectionsHairline
            }
            recentsRow
        }
        .dashboardPaneSurface()
    }

    /// Dashboard "Priority" row — mirrors `recentsRow`'s single-line pane rhythm
    /// (flag icon + label + trailing count + chevron). Navigates to `PriorityView`.
    private var priorityRow: some View {
        Button {
            push(.priority)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 28)
                Text("Priority")
                    .font(appFont.font(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                Spacer()
                Text("\(store.priorityNodes.count)")
                    .font(appFont.font(size: 14, weight: .medium, relativeTo: .subheadline))
                    .dashSecondaryInk(0.4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            }
            .padding(.vertical, 23)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var recentsRow: some View {
        Button {
            push(.recents)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 28)
                Text("Recents")
                    .font(appFont.font(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            }
            // #3 fix-up — vertical padding raised so this single-line pane matches
            // a (two-line) Collections row's height/rhythm (measured parity, see
            // report); horizontal 18 matches a Collections row's inset so the two
            // panes read as siblings. No subtitle added to fill the space.
            .padding(.vertical, 23)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sample library region (Brief U — supersedes Brief T's pane)

    /// The sample library as its OWN collapsible region, between the quick re-entry
    /// pane and COLLECTIONS, while the sample is seeded. Same `.dashboardPaneSurface()`
    /// as its siblings. Expanded, it IS the explanation — a header, the sample's own
    /// collections (real `CollectionRow`s), a Corpus row over the whole sample, and
    /// a remove footer. No copy about what a sample is; no character name.
    /// Collapsed key `com.airpad.sampleStrip.collapsed`.
    private var samplePane: some View {
        Group {
            if sampleStripCollapsed {
                VStack(spacing: 0) { sampleCollapsedRow }
                    .dashboardPaneSurface()
            } else {
                VStack(spacing: 0) {
                    sampleHeaderRow
                    collectionsHairline
                    // Corpus row FIRST (mirrors the real COLLECTIONS list, which
                    // pins Corpus at the top), then the sample's own collections.
                    CollectionRow(collection: sampleCorpusRow,
                                  onTap: { router.entryMode = .sampleCanvas },
                                  onRename: nil, onDelete: nil)
                    collectionsHairline
                    ForEach(sampleDisplayedCollections) { collection in
                        CollectionRow(collection: collection,
                                      onTap: { tap(collection) },
                                      onRename: nil, onDelete: nil,
                                      onColor: CollectionColors.retired ? nil : { colorTarget = CollectionColorTarget(id: collection.id, name: collection.name) })
                        collectionsHairline
                    }
                    sampleRemoveRow
                }
                .dashboardPaneSurface()
            }
        }
        .confirmationDialog(
            "Remove the Sample Library?",
            isPresented: $showRemoveSampleConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                Task { await store.removeSampleLibrary() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Your own entries are kept.")
        }
    }

    /// Expanded header — `recentsRow` rhythm (pad .v 23 / .h 18); tap anywhere
    /// collapses (symmetric with the collapsed row's tap-to-expand).
    private var sampleHeaderRow: some View {
        Button {
            withAnimation { sampleStripCollapsed = true }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 28)
                Text("Sample Library")
                    .font(appFont.font(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                Spacer()
                Image(systemName: "chevron.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            }
            .padding(.vertical, 23)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Collapsed: one line on `recentsRow` rhythm; tap anywhere expands.
    private var sampleCollapsedRow: some View {
        Button {
            withAnimation { sampleStripCollapsed = false }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 28)
                Text("Sample Library")
                    .font(appFont.font(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            }
            .padding(.vertical, 23)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Footer — plain-text remove control (opens the confirmation on `samplePane`).
    private var sampleRemoveRow: some View {
        Button {
            showRemoveSampleConfirmation = true
        } label: {
            HStack(spacing: 12) {
                Text("Remove Sample Library")
                    .font(appFont.font(size: 14, weight: .semibold, relativeTo: .subheadline))
                    .dashSecondaryInk(0.7)
                Spacer()
            }
            .padding(.vertical, 18)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Collections

    private var collectionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Collections")
                    .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    .dashSecondaryInk(0.4)
                    .textCase(.uppercase)
                    .tracking(0.8)
                Spacer()
                // Collections reorder — drag-to-reorder trigger (only meaningful
                // with >1 user collection; Corpus/Journal are synthetic rows).
                if store.collections.count > 1 {
                    Button { showCollectionReorder = true } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reorder collections")
                }
            }

            VStack(spacing: 0) {
                ForEach(displayedCollections) { collection in
                    CollectionRow(
                        collection: collection,
                        onTap: { tap(collection) },
                        onRename: canManage(collection) ? { renameTarget = collection } : nil,
                        onDelete: canDelete(collection) ? { deleteTarget = collection } : nil,
                        onColor: collection.isCorpus || CollectionColors.retired ? nil : { colorTarget = CollectionColorTarget(id: collection.id, name: collection.name) }
                    )
                    .accessibilityIdentifier("collectionRow-\(collection.id)")   // A3 — the user's Library row, not the sample's
                    // Hairline after every collection row. The final
                    // collection row sits above NewCollectionButton (not
                    // the section end), so a divider here is correct;
                    // NewCollectionButton itself is the last element and
                    // gets no trailing line.
                    collectionsHairline
                }
                NewCollectionButton { showCreateCollectionSheet = true }
            }
            // #3 fix-up — the SAME pane surface as the Today card
            // (`.thinMaterial` + white@0.12 rim, radius 22, no shadow; the lava
            // reads through it). Replaced the List-view row treatment (opaque
            // cream fill + heavy warm shadow + tight corners) that clashed here.
            .dashboardPaneSurface()
        }
    }

    /// Hairline between rows in `collectionsSection`. #3 — appearance-aware ink
    /// (dark #FFFFFF@0.08 byte-identical; light dark-ink so it reads on the
    /// translucent pane in both modes) — was `.white@0.08`, invisible in light.
    private var collectionsHairline: some View {
        Rectangle()
            .fill(AppearancePalette.ink.opacity(0.08))
            .frame(height: 0.5)
    }

    // MARK: - Row taps

    /// Corpus row routes to the existing canvas (no scoping — Corpus is the
    /// "everything" view). User-collection rows + Journal route to a scoped
    /// canvas surface via `router.entryMode = .collectionCanvas(id:)` —
    /// nested NavigationStacks broke the push-based variant (D1c).
    private func tap(_ collection: NodeCollection) {
        if collection.isCorpus {
            router.entryMode = .canvas
        } else {
            router.entryMode = .collectionCanvas(id: collection.id)
        }
    }

    /// Rows that expose the ellipsis menu. Corpus and Journal are system
    /// surfaces — Corpus has no user-editable name; Journal rename is
    /// deferred (the "Journal" label is hardcoded across capture + dashboard
    /// + chrome surfaces, so renaming it is its own arc).
    private func canManage(_ collection: NodeCollection) -> Bool {
        !collection.isSystem
    }

    /// Rows that expose the Delete entry inside the ellipsis menu. Same as
    /// `canManage` today since Journal has no ellipsis at all — kept as a
    /// distinct predicate so the row code doesn't need to relearn the
    /// reasoning if Journal gains rename later.
    private func canDelete(_ collection: NodeCollection) -> Bool {
        !collection.isSystem
    }

    // MARK: - Floating "+"

    private var floatingPlusButton: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    // Capture mode: a fresh blank node opens in the note primitive
                    // (keyboard up) with the Librarian ducked. Reuses the existing
                    // pendingNodeNavigationID handoff to push the detail route.
                    Task {
                        guard let node = await store.createCaptureNode() else { return }
                        router.isCapturing = true
                        router.captureNodeID = node.id
                        router.captureDraftHasText = false
                        router.pendingNodeNavigationID = node.id
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 60, height: 60)
                        .background(Color.white)
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 20)
                .padding(.bottom, 28)
            }
        }
    }

}

// MARK: - Secondary text ink (1.1-B)

/// 1.1-B (T, option B, 2026-10-29) — the Dashboard panes' secondary / tertiary text (counts, dates, captions, section
/// labels, placeholders) reaches 4.5:1 on EVERY Dashboard surface (Glass · Frosted · Clear glass · Solid) in both
/// appearances: each keeps its own opacity of `AppearancePalette.ink` but never below the floor of the surface it sits on
/// (`DashboardSurface.drawn`, the same pick the panes draw) in this appearance. Each floor = the least opacity whose
/// MINIMUM contrast over that surface's measured pane backgrounds (10 frames of the moving colour, text masked out)
/// reaches 4.5:1, + 0.01. Dark Glass is dimmed (`DashboardSurface.glassDarkTint`, T: "Dim the dark Glass a bit") so its
/// greys sit back below body. Icons (chevrons, ellipsis) keep their opacities.
struct DashSecondaryInk: ViewModifier {
    static func floor(_ surface: DashboardSurfaceChoice, dark: Bool) -> Double {
        switch (surface, dark) {
        case (.glass, false): 0.73
        case (.thin, false): 0.74
        case (.clear, false): 0.80
        case (.panel, false): 0.68
        case (.glass, true): 0.69
        case (.thin, true): 0.61
        case (.clear, true): 0.75
        case (.panel, true): 0.60
        }
    }
    let opacity: Double
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(DashboardSurfaceChoice.storageKey(dark: true)) private var darkRaw = DashboardSurfaceChoice.legacyRaw
    @AppStorage(DashboardSurfaceChoice.storageKey(dark: false)) private var lightRaw = DashboardSurfaceChoice.legacyRaw
    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let f = Self.floor(DashboardSurface.drawn(pickedRaw: dark ? darkRaw : lightRaw), dark: dark)
        content.foregroundStyle(AppearancePalette.ink.opacity(max(opacity, f)))   // 1.0r fix-up: no custom-background floor here
    }
}
extension View {
    /// Dashboard secondary text: `AppearancePalette.ink` at `opacity`, raised to the 4.5:1 floor (`DashSecondaryInk`).
    func dashSecondaryInk(_ opacity: Double) -> some View { modifier(DashSecondaryInk(opacity: opacity)) }
}

// MARK: - Collection row

private struct CollectionRow: View {
    /// Brief BF — collection NAMES are content, so they follow the app-wide Font.
    @Environment(\.appBodyFont) private var appFont
    let collection: NodeCollection
    let onTap: () -> Void
    /// Nil → no ellipsis menu on this row (Corpus, Journal).
    let onRename: (() -> Void)?
    /// Nil → Delete entry hidden inside the ellipsis menu. Only meaningful
    /// when `onRename` is also non-nil (the menu itself is gated on rename).
    let onDelete: (() -> Void)?
    /// Mac batch E6 — Colour… (long-press, and in the ··· menu). Nil for the Library row (not a collection).
    var onColor: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTap) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(collection.name)
                            .font(nameFont)
                            .foregroundStyle(AppearancePalette.ink)
                        Text(subtitle)
                            .font(appFont.font(size: 12, relativeTo: .caption1))
                            .dashSecondaryInk(0.5)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onRename {
                Menu {
                    Button {
                        onRename()
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    if let onColor {
                        Button { onColor() } label: { Label("Colour…", systemImage: "paintpalette") }
                    }
                    if let onDelete {
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, verticalPadding)
        .contextMenu {   // E6 — long-press › Colour…
            if let onColor { Button { onColor() } label: { Label("Colour…", systemImage: "paintpalette") } }
        }
    }

    private var nameFont: Font {
        collection.isCorpus
            ? appFont.font(size: 20, weight: .semibold)
            : appFont.font(size: 16, weight: .semibold)
    }

    private var verticalPadding: CGFloat {
        collection.isCorpus ? 20 : 14
    }

    private var subtitle: String {
        let count = "\(collection.nodeCount) " + (collection.nodeCount == 1 ? "entry" : "entries")
        guard let last = collection.lastEntryAt else { return count }
        return count + " · " + relativeTime(last)
    }

    private func relativeTime(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - New Collection button

/// Bottom-of-list affordance to create a new user collection. Quieter than
/// a `CollectionRow` (lower-opacity label) so it reads as auxiliary. Flat
/// to match the hairline-divided collection rows above it.
private struct NewCollectionButton: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                Text("New Collection")
                    .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
            }
            .dashSecondaryInk(0.7)   // 1.1-B — the 4.5:1 floors (it sat at 0.7, under Clear glass's light floor 0.80)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Collections reorder — drag-to-reorder sheet for the Dashboard's user
/// collections. The `ddbf66f`/`GalleryReorderSheet` shape: a modal `List` in
/// permanent edit mode over a local working copy; each move persists the
/// resulting order by ID via `CorpusStore.setCollectionOrder` (order = array
/// position, no migration). Only user collections are passed in — Corpus /
/// Journal are synthetic Dashboard rows and aren't reorderable.
private struct CollectionReorderSheet: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var working: [NodeCollection]

    init(collections: [NodeCollection]) {
        _working = State(initialValue: collections)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(working) { collection in
                    HStack(spacing: 12) {
                        Image(systemName: "folder")
                            .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        Text(collection.name)
                            .font(appFont.font(size: 17, relativeTo: .body))
                            .foregroundStyle(AppearancePalette.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
                .onMove(perform: move)
            }
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// Applies the List move to the local working copy (instant, smooth), then
    /// persists the resulting order by ID — one write per move.
    private func move(from source: IndexSet, to destination: Int) {
        working.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = working.map(\.id)
        Task { await store.setCollectionOrder(orderedIDs) }
    }
}

#Preview {
    DashboardView()
}

/// Mac batch E3 — a small hero tile: the entry's cover (or its gradient) over its title.
struct MacPickUpTile: View {
    static let imageHeight: CGFloat = 96
    let node: Node
    let action: () -> Void
    @Environment(\.appBodyFont) private var appFont
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    if HeroResolver.fill(for: node) == .goodFlow {   // Hero theme fix · 4
                        HeroThemeStill(node: node)
                    } else {
                        NodeGradientLayer(node: node, animated: false)
                    }
                    GridTileHeroImage(node: node)
                }
                // E fix-up 5 (L7) — 96 pt (was 64): T, "slightly taller to accommodate the hero images"; at the ~260 pt
                // tile of a 1,100–1,350 pt window a typical 4:3 hero keeps its subject instead of a thin strip.
                .frame(height: Self.imageHeight)
                .frame(maxWidth: .infinity)
                .clipped()
                Text(node.title.isEmpty ? (node.untitledDisplayText ?? "Untitled") : node.title)
                    .font(appFont.font(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(AppearancePalette.bgBase.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AppearancePalette.ink.opacity(hovering ? 0.28 : 0.12), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .onHover { hovering = $0 }
        .onAppear { LaunchClock.mark("first.entry", "Today tile") }   // library presence: the launch clock
        .accessibilityIdentifier("macTodayPickUpTile")
    }
}
