#if DEBUG && targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Mac batch E — `-MacBatchESelfTest` (run with `-MacWindowSize 1350x840`): T's v3 layout picks checked in the running
/// app, Sample Library scratch (E1's toolbar rows are in `MacLayoutSelfTest`). One row per claim; stills are the
/// visual half.
@MainActor
enum MacBatchESelfTest {
    static func run(store: CorpusStore, router: AppRouter) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func settle(_ s: Double = 1.0) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first, let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
        else { return "[MacBatchESelfTest] FAIL — no window" }
        let layout = MacLayout.shared
        func els(_ id: String) -> [NSObject] { MacFixupSelfTest.elements(in: window) { _, i in i == id } }
        func frame(_ id: String) -> CGRect? { els(id).first?.accessibilityFrame }   // screen points
        let win = { UIAccessibility.convertToScreenCoordinates(window.bounds, in: window) }
        func resize(_ w: CGFloat, _ h: CGFloat = 840) async {
            guard let r = scene.sizeRestrictions else { return }
            let size = CGSize(width: w, height: h)
            r.minimumSize = size; r.maximumSize = size
            var origin = scene.effectiveGeometry.systemFrame.origin
            origin.x = max(0, min(origin.x, scene.screen.bounds.width - w))
            scene.requestGeometryUpdate(.Mac(systemFrame: CGRect(origin: origin, size: size)))
            await settle(1.4)
        }
        let restore = (scene.sizeRestrictions?.minimumSize, scene.sizeRestrictions?.maximumSize, layout.sidebarWidth, layout.librarianWidth,
                       layout.sidebarVisible, layout.librarianOpen)
        rows.append("INFO window \(Int(window.bounds.width))×\(Int(window.bounds.height))")

        // E2 — the Librarian announces itself.
        layout.sidebarVisible = true; layout.librarianOpen = true
        layout.librarianWidth = MacLayout.librarianWidthDefault; layout.sidebarWidth = MacLayout.sidebarWidthDefault
        router.entryMode = .canvas; await settle(1.5)
        let libIDs = MacFixupSelfTest.elements(in: window) { _, i in i?.hasPrefix("macLibrarian") == true }
            .compactMap { ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ($0.value(forKey: "accessibilityIdentifier") as? String) }
        rows.append("INFO Librarian ids: \(Dictionary(grouping: libIDs, by: { $0 }).mapValues(\.count))")
        let libW = frame("macLibrarianColumn")?.width ?? 0
        row("E2 toolbar button = glyph + \"Librarian\" (drawn in the trailing item)", MacToolbarProbe.x["toolbar.librarian"] != nil)
        row("E2 default width 370", MacLayout.librarianWidthDefault == 370 && abs(libW - 370) < 2, "\(libW) pt")
        row("E2 header: New chat + Chat history", !els("macLibrarianNewChat").isEmpty && !els("macLibrarianHistory").isEmpty)
        // The walk meets each button more than once (as a view and as its element): count distinct rows.
        let tries = Set(els("macLibrarianTry").map { Int($0.accessibilityFrame.minY.rounded()) }).count
        row("E2 first open: intro + 3 questions to try", !els("macLibrarianEmpty").isEmpty && tries == 3, "try rows \(tries)")

        // E3 — Today = the compact home: one column (≤ 860, centred), Activity | Priority, Pick up again, no collections.
        router.entryMode = .dashboard; await settle(1.8)
        func sz(_ s: CGSize?) -> String { s.map { "\(Int($0.width))×\(Int($0.height))" } ?? "nil" }
        /// 2c follow-ups (item 1): what each kept place is laid out at vs the column (sizes only).
        func placeSizes() -> String {
            "column \(sz(KeptPlaceProbe.column)) · Today laid out \(sz(KeptPlaceProbe.laidOut["today"])) held \(sz(KeptPlaceProbe.heldSize["today"]))"
            + " · Recents laid out \(sz(KeptPlaceProbe.laidOut["recents"])) held \(sz(KeptPlaceProbe.heldSize["recents"]))"
            + " · floating footprint \(layout.librarianFloats ? Int(layout.floatingPanelFootprint) : 0)"
        }
        /// 2c follow-ups (item 1) — Today's home column as laid out (window coords, DEBUG probe) vs its accessibility frame. On
        /// macOS 27.2.1 the accessibility frame keeps its FIRST width after a resize (the origin follows; seen on the
        /// 5e619f8f base too), so the E3 row measures the laid-out frame; the element's id still says which layout is shown.
        func homeProbe() -> String {
            let h = KeptPlaceProbe.home["today"]
            let ax = ["macTodayHome-1", "macTodayHome-2"].compactMap { id in els(id).first.map { "\(id) \(Int($0.accessibilityFrame.width)) at \(Int($0.accessibilityFrame.midX - win().minX))" } }
            return "laid out \(h.map { "\(Int($0.width)) at \(Int($0.midX))" } ?? "nil") (Dashboard width \(Int(KeptPlaceProbe.homeWidthRead["today"] ?? -1))) · a11y " + (ax.isEmpty ? "none" : ax.joined(separator: " · "))
        }
        for (w, side, want) in [(1350, true, 2), (1920, true, 2), (900, true, 1)] as [(CGFloat, Bool, Int)] {
            await resize(w); layout.sidebarVisible = side
            if w == 900 { layout.sidebarWidth = 300 }
            await settle(1.0)
            if w == 1920, MacKeptPlaces.on {
                // 2c follow-ups (item 1) — deterministic: Recents shown at the 1920 pt column, then hidden, so at 900 pt it is
                // held wider than the column (before, the hold came from the launch pre-warm's timing: 746 at 1350).
                router.entryMode = .recents; await settle(1.2)
                router.entryMode = .dashboard; await settle(1.2)
            }
            if w == 900 { rows.append("INFO E3 900 pt sizes: \(placeSizes())") }
            rows.append("INFO E3 \(Int(w)) pt home: \(homeProbe())")
            let home: CGRect? = els("macTodayHome-\(want)").isEmpty ? nil
                : KeptPlaceProbe.home["today"].map { $0.offsetBy(dx: win().minX, dy: win().minY) }   // screen points, as below
            let content = frame("macLibrarianColumn").map { lib -> CGRect in
                let left = win().minX + (layout.sidebarVisible ? layout.sidebarWidth + 1 : 0)
                // E fix-up 4 (K6) — a floating panel covers the content's right side; Today centres in what's left.
                return CGRect(x: left, y: 0, width: (layout.librarianFloats ? win().maxX - layout.floatingPanelFootprint : lib.minX - 1) - left, height: 1)
            }
            let centred = home.flatMap { h in content.map { abs(h.midX - $0.midX) < 3 } } ?? false
            let collectionsShown = MacFixupSelfTest.elements(in: window) { l, _ in l == "Collections" || l == "COLLECTIONS" }
                .contains { $0.accessibilityFrame.minX > win().minX + layout.sidebarWidth + 2 }
            row("E3/N11 \(Int(window.bounds.width)) pt: \(want == 2 ? "Recent six a row" : "Recent three a row"), ≤ 860, centred, no collections",
                home != nil && (home?.width ?? 999) <= 861 && centred && !collectionsShown
                && !els("macTodayRecent").isEmpty && !els("macTodayPriority").isEmpty && els("macTodayActivity").isEmpty,
                "home \(home.map { "\(Int($0.width)) at \(Int($0.midX - win().minX))" } ?? "nil") · content mid \(content.map { Int($0.midX - win().minX) } ?? -1)")
            if w == 900, MacKeptPlaces.on {
                let col = KeptPlaceProbe.column.width, today = KeptPlaceProbe.laidOut["today"]?.width ?? -1
                let held = KeptPlaceProbe.heldSize["recents"]?.width ?? -1
                row("E3 a hidden place held wider than the column (Recents) leaves the shown one (Today) at the column's width",
                    held > col + 1 && abs(today - col) < 1, placeSizes())
            }
            layout.sidebarWidth = MacLayout.sidebarWidthDefault
        }
        if MacKeptPlaces.on {
            // The mirror case: Today held wide (shown at 1920, then hidden), Recents shown at 900 pt.
            await resize(1920); layout.sidebarVisible = true; await settle(1.0)
            router.entryMode = .dashboard; await settle(1.2)
            router.entryMode = .recents; await settle(1.2)
            await resize(900); layout.sidebarWidth = 300; await settle(1.2)
            let col = KeptPlaceProbe.column.width, recents = KeptPlaceProbe.laidOut["recents"]?.width ?? -1
            let held = KeptPlaceProbe.heldSize["today"]?.width ?? -1
            row("E3 a hidden place held wider than the column (Today) leaves the shown one (Recents) at the column's width",
                held > col + 1 && abs(recents - col) < 1, placeSizes())
            layout.sidebarWidth = MacLayout.sidebarWidthDefault
            router.entryMode = .dashboard; await settle(1.0)
        } else {
            rows.append("INFO kept places off (-MacPerfAB oldplaces): the held-place rows don't apply")
        }
        await resize(1350)
        let pickUp = Set(els("macTodayPickUpTile").map { Int($0.accessibilityFrame.minX.rounded()) }).count
        let homeCount = UserDefaults.standard.bool(forKey: "MacTodaySample") ? store.nodes.filter { store.isSample($0.id) }.count : store.userNodes.count
        row("N11 Recent: up to 6 tiles in one row at 1,350 pt (most recently edited first)", pickUp == min(6, homeCount),
            "tiles \(pickUp) · entries Today reads \(homeCount)")

        // E4 — Cards default 210 (a remembered size wins).
        let key = NodeGridView.macCardWidthKey
        NodeGridView.macCardWidthStore.removeObject(forKey: key)
        row("E4 Cards default 210", NodeGridView.macCardWidthDefault == 210)
        NodeGridView.macCardWidthStore.set(330.0, forKey: key)
        row("E4 a remembered size wins", NodeGridView.macCardWidthStore.double(forKey: key) == 330)
        NodeGridView.macCardWidthStore.removeObject(forKey: key)

        // E5 — the open entry's + never meets the Librarian (column or floating) or the window edge.
        if let entry = store.nodes.first(where: { !$0.isPrivate && !$0.title.isEmpty }) {
            router.entryMode = .sampleCanvas; await settle(1.5)
            router.pendingNodeNavigationID = entry.id; await settle(2.5)
            for (w, sw, lw, side) in [(1350, 232, 370, true), (1180, 232, 370, true), (1920, 232, 520, true), (900, 300, 520, true),
                                      (900, 232, 520, false), (1220, 232, 370, true)] as [(CGFloat, CGFloat, CGFloat, Bool)] {
                await resize(w)
                layout.sidebarVisible = side; layout.sidebarWidth = sw; layout.librarianWidth = lw; layout.librarianOpen = true
                await settle(1.2)
                let plus = frame("entryAddButton"), lib = frame("macLibrarianColumn"), wf = win()
                let leftEdge = wf.minX + (side ? sw + 1 : 0)
                let ok = plus.map { p in
                    !(lib.map { p.intersects($0.insetBy(dx: -6, dy: 0)) } ?? false)
                        && p.minX >= leftEdge + 8 && p.maxX <= wf.maxX - 8 && p.maxY <= wf.maxY - 8
                } ?? false
                row("E5 \(Int(w)) pt, sidebar \(side ? Int(sw) : 0), Librarian \(Int(lw)) \(layout.librarianFloats ? "floating" : "column"): + clear",
                    ok, "+ \(plus.map { "\(Int($0.minX - wf.minX))…\(Int($0.maxX - wf.minX))" } ?? "nil") · Librarian \(lib.map { "\(Int($0.minX - wf.minX))…\(Int($0.maxX - wf.minX))" } ?? "nil")")
            }
            router.perform(.back); await settle(1.0)
        } else { row("E5 an entry to open", false) }

        if let mn = restore.0, let mx = restore.1, let r = scene.sizeRestrictions { r.minimumSize = mn; r.maximumSize = mx }
        await resize(restore.1?.width ?? 1350, restore.1?.height ?? 840)
        layout.sidebarWidth = restore.2; layout.librarianWidth = restore.3; layout.sidebarVisible = restore.4; layout.librarianOpen = restore.5

        let e6 = await e6Rows(store: store, router: router)
        fails += e6.filter { $0.hasPrefix("FAIL") }.count
        rows += e6
        let checks = rows.filter { !$0.hasPrefix("INFO") }.count
        return "[MacBatchESelfTest] \(fails == 0 ? "PASS" : "FAIL") \(checks - fails)/\(checks)\n" + rows.joined(separator: "\n")
    }

    /// E6 — a chosen colour reaches the Map: the collection's region label pill and its orbs' family tint (same hue);
    /// Automatic puts the palette colour back. (The sidebar dot and List column read the same resolver.)
    static func e6Rows(store: CorpusStore, router: AppRouter) async -> [String] {
        var rows: [String] = []
        func row(_ name: String, _ ok: Bool, _ detail: String = "") { rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")) }
        func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        router.entryMode = .sampleCanvas; await settle(1.0)
        var fs = store.filterState(for: .nodeIDs(store.sampleNodeIDs)); fs.viewMode = .systemGraph
        store.setFilterState(fs, for: .nodeIDs(store.sampleNodeIDs)); await settle(4.0)
        guard let key = MapColorProbe.labelHex.keys.sorted().first(where: { $0.hasPrefix("col:") }),
              let id = CollectionColors.collectionID(territoryKey: key) else {
            return ["FAIL E6 a collection region on the Map — labels \(MapColorProbe.labelHex.count)"]
        }
        let regions = MapColorProbe.labelHex.keys.sorted().compactMap { k in
            CollectionColors.collectionID(territoryKey: k).map { cid in store.collections.first { $0.id == cid }?.name ?? cid } }
        rows.append("INFO collection regions on this Map: \(regions)")
        let autoHex = MapColorProbe.labelHex[key]
        func hue(_ c: UIColor) -> CGFloat { var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; c.getHue(&h, saturation: &s, brightness: &b, alpha: &a); return h }
        func memberHues() -> [CGFloat] {
            MapColorProbe.territoryOfNode.filter { $0.value == key }.keys.compactMap { MapColorProbe.tints[$0] }.map(hue)
        }
        await store.setCollectionColor(id, hex: "#D6249F"); await settle(1.5)
        let want = hue(CollectionColors.uiColor("#D6249F")!)
        let hues = memberHues()
        if CollectionColors.retired {
            // Sweep 1 · N16 — collection colours are retired: a stored choice no longer recolours the Map.
            row("E6 Map (colours retired): the region pill keeps its palette colour", MapColorProbe.labelHex[key] == autoHex,
                "\(autoHex ?? "nil") → \(MapColorProbe.labelHex[key] ?? "nil")")
            row("E6 Map (colours retired): its orbs don't take the stored colour", hues.isEmpty || !hues.allSatisfy { abs($0 - want) < 0.02 },
                "\(hues.count) orbs")
        } else {
            row("E6 Map: the region pill takes the chosen colour", MapColorProbe.labelHex[key] == "#D6249F", "\(autoHex ?? "nil") → \(MapColorProbe.labelHex[key] ?? "nil")")
            row("E6 Map: its orbs take the chosen colour's family (hue)", !hues.isEmpty && hues.allSatisfy { abs($0 - want) < 0.02 },
                "\(hues.count) orbs")
        }
        row("E6 sidebar / List: the resolver returns the chosen colour", CollectionDot.color(id, light: true, chosen: store.collectionColorHex(id))
            == Color(uiColor: CollectionColors.uiColor("#D6249F")!))
        await store.setCollectionColor(id, hex: nil); await settle(1.5)
        row("E6 Automatic: the palette colour comes back", MapColorProbe.labelHex[key] == autoHex, "\(MapColorProbe.labelHex[key] ?? "nil")")
        return rows
    }
}
#endif
