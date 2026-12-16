import SwiftUI

/// Recents — the chronological landing list. A child of the Dashboard hub
/// (pushed onto Dashboard's NavigationStack), so the back chevron is a
/// native pop and node taps stack a detail on the host path. Time-bucketed:
/// Today / Previous 7 Days / Previous 30 Days / month labels (year appended
/// for months older than the current year). Bucket + sort key are coupled —
/// flipping the sort menu re-buckets on the same active date (updatedAt by
/// default, createdAt as the alternate).
struct RecentsView: View {

    /// Pushes a node detail onto the host (Dashboard) stack. Recents no
    /// longer owns a stack, so node taps hand the selection up to the host.
    let onOpenNode: (Node) -> Void

    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Brief BF — section eyebrows + empty state follow the app-wide Font (the "Recents"
    /// nav title + sort/back icons stay SF chrome).
    @Environment(\.appBodyFont) private var appFont

    @State private var sortKey: SortKey = .modified
    /// Sweep 2c · 1.3 speed — the Mac keeps Recents built while another place shows (MacKeptPlaces); hidden, its sort goes
    /// back to Last Modified, as a new Recents started (parity R5: the sort is per view, not kept).
    @Environment(\.macPlaceActivity) private var placeActivity
    private var placeActive: Bool { placeActivity.active }
    /// …and while hidden it lists the entries it had (its body doesn't read the store, so an edit elsewhere doesn't
    /// re-bucket a list no one sees); shown again it reads them live.
    @State private var heldNodes: [Node]?
    private var userNodes: [Node] {   // (not `placeActive`: a flip alone re-buckets nothing)
        if let heldNodes { return heldNodes }
        #if DEBUG
        KeptPlaceProbe.live("recents")
        #endif
        return store.userNodes
    }
    /// Mac perf audit — one hover tracker and one right-click menu for the whole list (as the List view, E fix-up 4).
    @State private var macHover = MacListHover()
    #if targetEnvironment(macCatalyst)
    /// 2d · outcome 3 (T, 12-01: "Settle") — the ground drifts on arrival and while the list scrolls, and holds still
    /// `LavaSettle.after` s after the last of either (0 frames at rest).
    @State private var lavaSettle = LavaSettle()
    #endif
    #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
    /// Sweep 2c · 1.3 — new (the shared Mac collection view, the default) | old (today's SwiftUI panes). App Store: new.
    @AppStorage(MacCollectionViews.key) private var collectionViews = "new"
    #endif

    enum SortKey: Hashable {
        case modified
        case created
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        ZStack {
            Color.black.ignoresSafeArea()
            #if targetEnvironment(macCatalyst)
            DashboardLavaLamp().environment(\.lavaSettle, lavaSettle)
            #else
            DashboardLavaLamp()
            #endif

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 12)

                if userNodes.isEmpty && store.libraryOpening {
                    LibraryOpeningNote()   // library presence: the library is still being read, not empty
                } else if userNodes.isEmpty {   // Brief Z — match the userNodes buckets (was store.nodes: never empty while a sample is seeded)
                    emptyState
                } else {
                    bucketList
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar) // own glass-chrome header
        .onPlaceActivityChange { active in
            #if targetEnvironment(macCatalyst)
            if active { lavaSettle.poke() }   // arrival (also the first appearance when Recents is the place shown)
            #endif
            heldNodes = active || store.userNodes.isEmpty ? nil : store.userNodes   // (empty: the library still loading)
            #if DEBUG
            KeptPlaceProbe.held["recents"] = heldNodes != nil
            #endif
            if !active, sortKey != .modified { sortKey = .modified }
        }
        .background {
            // Restores the interactive edge-swipe-to-pop that
            // `.toolbar(.hidden, for: .navigationBar)` strips. Recents is a
            // pushed child of Dashboard's nav controller, so the shared
            // delegate's `viewControllers.count > 1` rule pops it to the hub.
            SwipeBackProxy()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center) {
            // Back control — native pop to the Dashboard hub (free slide +
            // edge-swipe-back, because Recents is a pushed child now).
            if RunningOnMac.isMac {
                Color.clear.frame(width: 40, height: 40)   // Mac D fix-up B4 — the toolbar's ‹ is the way back
            } else {
                glassCircleButton(systemName: "chevron.backward") {
                    dismiss()
                }
            }

            Spacer()

            Text("Recents")
                .font(appFont.font(size: 17, weight: .semibold, relativeTo: .body))
                // Light-mode pass — adaptive ink (dark `#FFFFFF` == `.white`,
                // byte-identical; light `#232A2E` so the title reads on parchment).
                .foregroundStyle(AppearancePalette.ink)

            Spacer()

            sortMenu
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sortKey) {
                Label("Last Modified", systemImage: "clock.arrow.circlepath")
                    .tag(SortKey.modified)
                Label("Date Created", systemImage: "calendar")
                    .tag(SortKey.created)
            }
        } label: {
            chromeCircle(
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 40, height: 40)
            )
        }
    }

    private func glassCircleButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            chromeCircle(
                Image(systemName: systemName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
                    .frame(width: 40, height: 40)
            )
        }
        .buttonStyle(.plain)
    }

    /// Back / sort chrome — the STANDARD `chromeSurface` liquid glass the
    /// Map/Card/List + dashboard chrome use (NOT the #2 peek-pill), same recipe
    /// as `DashboardBackButton` (contentShape → chromeSurface → clip). ONE
    /// implementation for both modes: `chromeSurface` is adaptive (Liquid Glass /
    /// `.thinMaterial`), so light and dark converge (T's standing decision) — the
    /// former dark-only solid `Color(white: 0.14)` circle is gone.
    private func chromeCircle<V: View>(_ label: V) -> some View {
        label
            .contentShape(Circle())
            .chromeSurface(Circle())
            .clipShape(Circle())
    }

    // MARK: - Bucket list

    /// ONE implementation for both modes (T's standing decision — no colorScheme
    /// fork). Each bucket is a `dashboardPaneSurface` pane — the SAME shared style
    /// the Today/Recents/Collections hub panes use (`.thinMaterial`, radius 22,
    /// white@0.12 rim, no shadow, lava reading through) — with the eyebrow header
    /// above each pane and appearance-aware `ink@0.08` hairlines between rows,
    /// mirroring the dashboard Collections list. `.thinMaterial` + adaptive `ink`
    /// carry the appearance, so this converges light and dark (dark shifts from
    /// the old inset-grouped List with `white@0.05` rows → frosted panes).
    /// Sweep 2c · 1.3 stage 2 — on the Mac the buckets are the shared collection view's `.recents` mode (one section per
    /// bucket: the eyebrow a header view, the frosted pane a section background, today's rows in cells), unless
    /// `MacCollectionViews` is old or `-MacPerfAB oldrecents` (today's panes below). iPhone / iPad: today's panes.
    @ViewBuilder private var bucketList: some View {
        #if targetEnvironment(macCatalyst)
        if macUsesCollection && !perfAB("oldrecents") { macRecentsCollection } else { bucketPanes }
        #else
        bucketPanes
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private var macUsesCollection: Bool {
        #if DEBUG || DEVSWITCHES
        return collectionViews != "old"
        #else
        return true
        #endif
    }

    private var macRecentsCollection: some View {
        let bs = buckets
        return MacEntryCollection(
            mode: .recents(byCreated: sortKey == .created),
            nodes: bs.flatMap(\.nodes),
            buckets: bs.map { MacEntryBucket(label: $0.label, ids: $0.nodes.map(\.id)) },
            appFont: appFont,
            onScroll: { [lavaSettle] in lavaSettle.poke() }
        ) { node in
            // live-16 — decode its hero + first gallery photos now; an uncached hero holds the push ≤ 300 ms.
            store.openAfterPrewarm(node) { onOpenNode(node) }
        }
        // Sweep 2c · 1.4 — Recents has a selection on the Mac (T's ruling 3): the canvases' header and batch bar over it.
        .overlay { MacRecentsSelectionChrome() }
    }
    #endif

    private var bucketPanes: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(buckets, id: \.label) { bucket in
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader(bucket.label)
                            .padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(Array(bucket.nodes.enumerated()), id: \.element.id) { index, node in
                                Button {
                                    // live-16 — decode its hero + first gallery photos now; an uncached hero holds the push ≤ 300 ms.
                                    store.openAfterPrewarm(node) { onOpenNode(node) }
                                } label: {
                                    RecentNodeRow(node: node, timestamp: date(for: node),
                                                  ink: AppearancePalette.ink, appFont: appFont)
                                        .equatable()
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 14)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .modifier(RecentRowPointer(node: node, hover: macHover))   // Mac batch C5 / perf audit
                                .accessibilityIdentifier("entryRow-\(node.id)")   // Brief CD — XCUITest reopens a specific entry
                                if index < bucket.nodes.count - 1 {
                                    rowHairline
                                }
                            }
                        }
                        .dashboardPaneSurface()
                    }
                }
            }
            .modifier(RecentsPointerTracker(hover: macHover, nodes: buckets.flatMap(\.nodes)))
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    /// Section eyebrow ("TODAY" / "PREVIOUS 7 DAYS" …). Adaptive ink (dark
    /// `#FFFFFF@0.5` byte-identical; light dark-ink so it reads on parchment).
    private func sectionHeader(_ label: String) -> some View {
        Self.eyebrow(label, appFont: appFont)
    }

    /// The eyebrow itself (also the Mac collection view's Recents section header, sweep 2c · 1.3).
    static func eyebrow(_ label: String, appFont: EntryBodyFont) -> some View {
        Text(label)
            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
            .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            .textCase(.uppercase)
            .tracking(0.8)
    }

    /// Between-row hairline in the light panes — the same appearance-aware ink
    /// divider the dashboard Collections pane uses.
    private var rowHairline: some View {
        Rectangle()
            .fill(AppearancePalette.ink.opacity(0.08))
            .frame(height: 0.5)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("Nothing yet")
                .font(appFont.font(size: 17, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            Text("Capture something to get started.")
                .font(appFont.font(size: 14))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bucketing

    private struct Bucket {
        let label: String
        let nodes: [Node]
    }

    private func date(for node: Node) -> Date {
        switch sortKey {
        case .modified: return node.updatedAt
        case .created: return node.createdAt
        }
    }

    /// Made once (they were made on every evaluation of the list).
    private static let monthFormatter: DateFormatter = { let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.dateFormat = "LLLL"; return f }()
    private static let monthYearFormatter: DateFormatter = { let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.dateFormat = "LLLL yyyy"; return f }()

    private var buckets: [Bucket] {
        let now = Date()
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        guard let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday),
              let thirtyDaysAgo = calendar.date(byAdding: .day, value: -30, to: startOfToday)
        else { return [] }
        let currentYear = calendar.component(.year, from: now)

        // Brief U — Recents lists only the user's own nodes; the seeded sample is
        // separate (its region on the Dashboard). `userNodes == nodes` when none seeded.
        let sorted = userNodes.sorted { date(for: $0) > date(for: $1) }

        var today: [Node] = []
        var prev7: [Node] = []
        var prev30: [Node] = []
        var monthOrder: [String] = []
        var monthGroups: [String: [Node]] = [:]

        let monthFormatter = Self.monthFormatter, monthYearFormatter = Self.monthYearFormatter

        for node in sorted {
            let d = date(for: node)
            if d >= startOfToday {
                today.append(node)
            } else if d >= sevenDaysAgo {
                prev7.append(node)
            } else if d >= thirtyDaysAgo {
                prev30.append(node)
            } else {
                let year = calendar.component(.year, from: d)
                let label = year == currentYear
                    ? monthFormatter.string(from: d)
                    : monthYearFormatter.string(from: d)
                if monthGroups[label] == nil {
                    monthOrder.append(label)
                    monthGroups[label] = []
                }
                monthGroups[label]?.append(node)
            }
        }

        var result: [Bucket] = []
        if !today.isEmpty { result.append(Bucket(label: "Today", nodes: today)) }
        if !prev7.isEmpty { result.append(Bucket(label: "Previous 7 Days", nodes: prev7)) }
        if !prev30.isEmpty { result.append(Bucket(label: "Previous 30 Days", nodes: prev30)) }
        for label in monthOrder {
            if let nodes = monthGroups[label] {
                result.append(Bucket(label: label, nodes: nodes))
            }
        }
        return result
    }
}

/// Shared row used by both `RecentsView` (sectioned list) and
/// `HistoryPanel` (flat list). Owns the color-dot + title + relative
/// timestamp layout so the two surfaces can't drift visually. Caller
/// passes the timestamp explicitly because Recents tracks an active
/// sort key (updatedAt ⇄ createdAt) and the row should reflect it.
struct RecentNodeRow: View, Equatable {
    let node: Node
    let timestamp: Date
    /// Text ink. Defaults to `.white` for the dark-only surfaces that own this
    /// row (Recents / History both sit on a hardcoded black ground). The List
    /// view — which rides the adaptive `AppearancePalette.mapBackground` (cream
    /// in light mode) — passes `AppearancePalette.ink` so the title/timestamp
    /// read dark on parchment. Not part of `==` (it's constant per surface, and
    /// the dynamic color re-resolves on the trait change regardless).
    var ink: Color = .white

    @Environment(CorpusStore.self) private var store
    /// Brief BF — the row's node TITLE follows the app-wide Font (the timestamp stays SF).
    /// A STORED `let` (not `@Environment`) so it's part of `==`: this row is `.equatable()`,
    /// and an `@Environment`-only dependency is skipped by `EquatableView` when the node
    /// data is unchanged — so a live Font switch wouldn't repaint the title. The parent
    /// reads `@Environment(\.appBodyFont)` and passes it in; it's now in `==`.
    var appFont: EntryBodyFont = .fallback
    /// Sweep 2c · 1.3 fix-up (R8) — the Mac collection view's Recents rows sit OVER the pane's glass (a section background),
    /// not inside it, so the untagged grey dot gets the blend the glass gave it there. `.normal` everywhere else.
    var untaggedDotBlend: BlendMode = .normal

    // Commit 3 — targeted re-render. Diff on exactly what this row renders:
    // the title, the tag that drives the color dot, and the timestamp. `Node.==`
    // is id-only, so without this a title change never re-renders the row.
    // (Tag-color *definition* edits in store.tags are a rare, separate concern
    // and intentionally out of this set.) Brief BF adds `appFont` for live Font switch.
    static func == (l: RecentNodeRow, r: RecentNodeRow) -> Bool {
        l.node.id == r.node.id &&
        l.node.title == r.node.title &&
        l.node.tags == r.node.tags &&
        l.timestamp == r.timestamp &&
        l.appFont == r.appFont &&
        l.untaggedDotBlend == r.untaggedDotBlend
    }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        let _ = LaunchClock.mark("first.entry", "Recents row")   // library presence: the launch clock
        HStack(spacing: 12) {
            Circle()
                .fill(nodeColor ?? .gray)
                .frame(width: 10, height: 10)
                .blendMode(nodeColor == nil ? untaggedDotBlend : .normal)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title)
                    .font(appFont.font(size: 15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Text("\(timestamp, style: .relative) ago")
                    .font(appFont.font(size: 12, relativeTo: .caption1))
                    .foregroundStyle(ink.opacity(0.4))
            }
            Spacer()
        }
    }

    /// The tag's colour; nil = untagged (drawn `.gray`).
    private var nodeColor: Color? {
        guard let tag = node.tags.first,
              let storeTag = store.tags.first(where: { $0.name == tag })
        else { return nil }
        return Color(hex: storeTag.colorHex)
    }
}

// MARK: - Priority working set

/// Priority — the manually-ordered working set, pushed from the Dashboard's
/// Priority row. Mirrors `RecentsView`'s chrome and reuses `RecentNodeRow`, but
/// lists `store.priorityNodes` in MANUAL order (no time bucketing) and offers a
/// drag-reorder (the same idiom as the Collections reorder sheet).
struct PriorityView: View {

    let onOpenNode: (Node) -> Void

    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Brief BF — empty state follows the app-wide Font ("Priority" nav title stays SF).
    @Environment(\.appBodyFont) private var appFont
    @State private var showReorder = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            DashboardLavaLamp()

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 12)

                if store.priorityNodes.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .background {
            SwipeBackProxy()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .appSheet(isPresented: $showReorder) {
            PriorityReorderSheet(nodes: store.priorityNodes)
                .environment(store)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            chromeCircleButton("chevron.backward") { dismiss() }
            Spacer()
            Text("Priority")
                .font(appFont.font(size: 17, weight: .semibold, relativeTo: .body))
                .foregroundStyle(AppearancePalette.ink)
            Spacer()
            // Reorder only makes sense with 2+; keep the layout balanced otherwise.
            if store.priorityNodes.count > 1 {
                chromeCircleButton("arrow.up.arrow.down") { showReorder = true }
            } else {
                Color.clear.frame(width: 40, height: 40)
            }
        }
    }

    private func chromeCircleButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .chromeSurface(Circle())
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(store.priorityNodes.enumerated()), id: \.element.id) { index, node in
                    Button {
                        onOpenNode(node)
                    } label: {
                        RecentNodeRow(node: node, timestamp: node.updatedAt,
                                      ink: AppearancePalette.ink, appFont: appFont)
                            .equatable()
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < store.priorityNodes.count - 1 {
                        Rectangle()
                            .fill(AppearancePalette.ink.opacity(0.08))
                            .frame(height: 0.5)
                    }
                }
            }
            .dashboardPaneSurface()
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("No priority entries")
                .font(appFont.font(size: 17, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            Text("Flag an entry as Priority from its ••• menu.")
                .font(appFont.font(size: 14))
                .foregroundStyle(AppearancePalette.ink.opacity(0.3))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Drag-to-reorder the Priority set — the SAME idiom as `CollectionReorderSheet`
/// (List + `.onMove` + always-active edit mode), writing through
/// `CorpusStore.setPriorityOrder`.
private struct PriorityReorderSheet: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var working: [Node]

    init(nodes: [Node]) {
        _working = State(initialValue: nodes)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(working) { node in
                    HStack(spacing: 12) {
                        Image(systemName: "flag")
                            .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        Text(node.title.isEmpty ? "Untitled" : node.title)
                            .font(appFont.font(size: 17, relativeTo: .body))
                            .foregroundStyle(AppearancePalette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
                .onMove(perform: move)
            }
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Priority")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        working.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = working.map(\.id)
        Task { await store.setPriorityOrder(orderedIDs) }
    }
}


/// Mac perf audit — Recents rows on the Mac. Each row used to carry its own hover responder and its own context menu
/// (≈ 260 of each); on the Mac a hover event fires every frame the list moves under a still pointer and SwiftUI answers
/// each by hit-testing through all of them (the cost measured on the List in E fix-up 4). Now a row only reports its
/// frame and draws the wash when the list's one tracker says the pointer is on it. iPhone / iPad (and
/// `-MacPerfAB oldrecents`): as before.
private struct RecentRowPointer: ViewModifier {
    let node: Node
    let hover: MacListHover
    func body(content: Content) -> some View {
        if RunningOnMac.isMac && !perfAB("oldrecents") {
            content
                .overlay(RecentRowWash(id: node.id, hover: hover))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("macRecentsRows")) } action: { hover.frames[node.id] = $0 }
        } else {
            content
                .pointerHover(Rectangle())
                .entryContextMenu(node)
        }
    }
}

private struct RecentRowWash: View {
    let id: String
    let hover: MacListHover
    var body: some View {
        Rectangle().fill(AppearancePalette.ink.opacity(hover.id == id ? 0.05 : 0)).allowsHitTesting(false)
            .animation(.easeOut(duration: 0.12), value: hover.id == id)
    }
}

private struct RecentsPointerTracker: ViewModifier {
    let hover: MacListHover
    let nodes: [Node]
    func body(content: Content) -> some View {
        if RunningOnMac.isMac && !perfAB("oldrecents") {
            content
                .coordinateSpace(.named("macRecentsRows"))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hover.listGlobal = $0 }
                .onContinuousHover(coordinateSpace: .global) { phase in
                    switch phase {
                    case .active(let g): hover.pointer(global: g)
                    case .ended: hover.pointer(global: nil)
                    }
                }
                .contextMenu { RecentsRowMenu(hover: hover, nodes: nodes) }
                .onChange(of: nodes.map(\.id)) { _, ids in   // rows that left don't keep a rectangle
                    let live = Set(ids); hover.frames = hover.frames.filter { live.contains($0.key) }
                }
        } else {
            content
        }
    }
}

/// The list's right-click menu: the entry menu for the row under the pointer (nothing between rows).
private struct RecentsRowMenu: View {
    let hover: MacListHover
    let nodes: [Node]
    @Environment(AppRouter.self) private var router
    var body: some View {
        if let id = hover.idForMenu, let node = nodes.first(where: { $0.id == id }) {
            EntryContextMenu.items(nodeID: node.id, isPrivate: node.isPrivate, router: router)
        }
    }
}
