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
    /// widget fix-up 3 — the entry this view itself last put on top of the stack, and the path depth it sits at. It is
    /// the top while `path.count == depth` (a Related push goes deeper, Back goes shallower; below its depth it is
    /// forgotten). So a request to open the entry already on screen changes nothing, from any caller.
    @State private var topEntry: (id: String, depth: Int)?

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
        if case .node(let n) = route { topEntry = (n.id, path.count) }
    }

    /// widget fix-up 3 — is this entry the one on screen right now?
    private func isOnTop(_ id: String) -> Bool {
        guard let t = topEntry else { return false }
        return t.id == id && t.depth == path.count
    }

    /// widget fix-up 3 — an entry opened from outside the app (a widget tap) ARRIVES: the stack becomes the landing
    /// (Recents) + that entry in one assignment with animations off, so there is no push slide and, however many taps,
    /// exactly one Back to the landing.
    private func arrive(at node: Node) {
        var p = NavigationPath()
        p.append(DashboardRoute.recents)
        p.append(DashboardRoute.node(node))
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            landingOnStack = true
            path = p
        }
        topEntry = (node.id, 2)
        #if DEBUG
        NSLog("[WidgetNav] arrived (dashboard) depth=2 at %.3f", ProcessInfo.processInfo.systemUptime)
        #endif
    }
    @State private var renameTarget: NodeCollection?
    @State private var deleteTarget: NodeCollection?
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

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Color.black.ignoresSafeArea()
                DashboardLavaLamp()

                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        header
                            .padding(.top, 6)
                        todaySection
                        quickReentrySection
                        if store.sampleLibraryPresent { samplePane }
                        collectionsSection
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 120)
                }

                floatingPlusButton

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
            .sheet(item: $renameTarget) { collection in
                RenameCollectionSheet(collectionID: collection.id, currentName: collection.name)
            }
            .sheet(isPresented: $showCreateCollectionSheet) {
                CollectionCreationSheet { _ in }
            }
            .sheet(isPresented: $showCollectionReorder) {
                CollectionReorderSheet(collections: store.collections)
                    .environment(store)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showAppearancePanel) {
                AppearancePanel()
            }
            #if DEBUG
            .onAppear {   // 1.1-A stills — see CanvasChrome
                if ProcessInfo.processInfo.arguments.contains("-OpenMenu") { showMenu = true }
                if ProcessInfo.processInfo.arguments.contains("-OpenAppearancePanel") { showAppearancePanel = true }
            }
            #endif
            .sheet(isPresented: $showQuarantineReview) {
                QuarantineReviewSheet()
            }
            // In-app capture overlay handoff. The overlay (mounted at
            // ContentView) writes the picked / newly-captured node ID into
            // `router.pendingNodeNavigationID`; here we resolve it against
            // the store and push onto the dashboard's own NavigationStack.
            // Clear the field after handling so it fires exactly once.
            .onChange(of: router.pendingNodeNavigationID) { _, newValue in
                // widget fix-up 3 (review) — taken before the guard: if the entry is gone the flag must not leak into the next
                // open (a "+" capture would arrive as Recents + capture).
                let external = router.takeExternalNavigation()
                guard let id = newValue,
                      let node = store.nodes.first(where: { $0.id == id })
                else { return }
                router.pendingNodeNavigationID = nil
                // widget fix-up 3 — that entry is already on screen: nothing changes (any caller). Otherwise a widget
                // tap arrives (landing + entry, no slide); everything else keeps its push (a citation from the Chat
                // view stacks on it, so Back returns to the Chat).
                if isOnTop(id) {
                    #if DEBUG
                    NSLog("[WidgetNav] already on top (dashboard) external=%d", external ? 1 : 0)
                    #endif
                    return
                }
                if external { arrive(at: node) } else { push(.node(node)) }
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
                if let t = topEntry, newPath.count < t.depth { topEntry = nil }   // popped below it: no longer known
                store.detailViewDepth = detailDepth(count: newPath.count)
            }
            .onAppear { store.detailViewDepth = detailDepth(count: path.count) }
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
                                      onRename: nil, onDelete: nil)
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
                        onDelete: canDelete(collection) ? { deleteTarget = collection } : nil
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
