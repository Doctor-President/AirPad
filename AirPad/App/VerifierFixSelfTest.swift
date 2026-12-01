#if DEBUG
import SwiftUI
import UIKit

/// Sweep 2c · step 6 fix-up — `-VerifierFixSelfTest` (Sample Library scratch, `-UITestLibraryFresh`): the fresh verifier's
/// should-fixes, one row per claim, in the running app. Parts (`-VFOnly a,b` or env `VF_ONLY`; default all that apply):
///   merge   (iPhone / iPad / Mac) SF1 — words typed into either note inside the typing pause survive a merge; Undo.
///   bus     (iPhone / iPad / Mac) SF6 — views and pop-to-root through `AppCommandBus`, each send delivered once.
///   cmds    (Mac) SF6 — the commands the delivery test dry-runs, CALLED: each acts exactly once (sheets shown, cancelled).
///   places  (Mac) SF4 — Today / Recents pre-warmed hidden hold their lists before any visit (start with `-StartOnLibrary`).
///   engine  (Mac) SF5 — a stored 2b arm is cleared once at launch; a launch argument wins.
///   dragout (Mac) SF2 — attachments don't drag out unless the switch is on; the merge drag still lifts.
///   caches  (Mac) SF3 — the card caches go 30 s after leaving Cards and on the background; memory before / after.
/// Scratch entries only (ids `vf-…`, removed at the end); never deletes anything it didn't make.
@MainActor
enum VerifierFixSelfTest {
    final class Rec {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func info(_ s: String) { rows.append("INFO \(s)") }
    }
    static func settle(_ s: Double = 0.5) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    static func run(store: CorpusStore, router: AppRouter) async -> String {
        let t = Rec()
        let only = ProcessInfo.processInfo.environment["VF_ONLY"] ?? UserDefaults.standard.string(forKey: "VFOnly") ?? ""
        func wants(_ p: String) -> Bool { only.isEmpty || only.split(separator: ",").contains(Substring(p)) }
        t.info("platform \(RunningOnMac.isMac ? "Mac" : UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") · parts \(only.isEmpty ? "all" : only)")
        #if targetEnvironment(macCatalyst)
        if wants("places") { await places(store: store, router: router, t: t) }   // first: before anything visits Today / Recents
        if wants("engine") { engine(t: t) }
        #endif
        if wants("merge") { await merge(store: store, router: router, t: t) }
        if wants("bus") { await bus(store: store, router: router, t: t) }
        #if targetEnvironment(macCatalyst)
        if wants("cmds") { await cmds(store: store, router: router, t: t) }
        if wants("dragout") { await dragOut(store: store, router: router, t: t) }
        if wants("caches") { await caches(store: store, router: router, t: t) }
        #endif
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[VerifierFixSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    // MARK: helpers

    static var windows: [UIWindow] { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows) }
    static func editor(_ marker: String) -> RichTextUIView? {
        func walk(_ v: UIView) -> RichTextUIView? {
            if let t = v as? RichTextUIView, (t.text ?? "").contains(marker) { return t }
            for s in v.subviews { if let r = walk(s) { return r } }
            return nil
        }
        return windows.lazy.compactMap(walk).first
    }
    static func presented() -> UIViewController? {
        var vc = windows.compactMap(\.rootViewController).first { $0.presentedViewController != nil }?.presentedViewController
        while let n = vc?.presentedViewController { vc = n }
        return vc
    }
    static func closeAll() async {
        for _ in 0..<4 { guard let p = presented() else { break }; p.dismiss(animated: false); await settle(0.6) }
    }
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    static func typeInto(_ tv: RichTextUIView, _ s: String) async {
        tv.becomeFirstResponder(); await settle(0.3)
        tv.selectedRange = NSRange(location: ((tv.text ?? "") as NSString).length, length: 0)
        tv.insertText(s)
    }
    static func content(_ store: CorpusStore, _ nid: String, _ iid: String) -> String? {
        store.nodes.first { $0.id == nid }?.items.first { $0.id == iid }?.content
    }
    static func undoLastMerge() {
        #if targetEnvironment(macCatalyst)
        MacDropNote.shared.undo?()
        #else
        ItemMergeNote.shared.undo?()
        #endif
    }
    static func twoNoteEntry(_ store: CorpusStore, _ title: String) async -> (nid: String, a: String, b: String) {
        let nid = "vf-" + UUID().uuidString.prefix(8)
        var n = Node(id: nid, createdAt: Date(), updatedAt: Date(), title: title, summary: "", tags: [])
        let a = NodeItem(id: "vf-a-" + UUID().uuidString.prefix(6), type: .text, createdAt: Date(), content: "Alpha note line.")
        let b = NodeItem(id: "vf-b-" + UUID().uuidString.prefix(6), type: .text, createdAt: Date(), content: "Beta note line.")
        n.items = [a, b]
        n.entrySchemaVersion = 1
        n.titleSource = .user
        await store.addNode(n, position: .zero)
        return (nid, a.id, b.id)
    }

    // MARK: SF1 — merge keeps the words still in an editor

    static func merge(store: CorpusStore, router: AppRouter, t: Rec) async {
        let (nid, a, b) = await twoNoteEntry(store, "Verifier merge")
        if router.entryMode != .canvas { router.entryMode = .canvas; await settle(1.0) }
        router.pendingNodeNavigationID = nid
        await settle(3.0)
        guard let eb = editor("Beta note line") else {
            t.row("SF1 the scratch entry's two note editors are on screen", false); await store.deleteNode(id: nid); return
        }
        // 1. Typed into the SOURCE note, merged 0.2 s later (inside the 1.75 s typing pause).
        let um = UndoManager()
        await typeInto(eb, " heron")
        await settle(0.2)
        let stored0 = content(store, nid, b) ?? ""
        t.row("SF1 control: 0.2 s after typing, the source note's word is not stored yet (the pause is \(CorpusStore.typingPause) s)", !stored0.contains("heron"))
        ItemMergeNote.shared.merge(b, into: a, nodeID: nid, store: store, undoManager: um)
        await settle(3.0)   // past the typing pause: a queued commit would have landed
        var m = content(store, nid, a) ?? ""
        t.row("SF1 typed into the source note, merged within 0.5 s: the merged note has both notes and the typed word",
              m.contains("Alpha note line.") && m.contains("Beta note line.") && m.contains("heron") && !(store.nodes.first { $0.id == nid }?.items.contains { $0.id == b } ?? true),
              m.replacingOccurrences(of: "\n", with: "⏎"))
        let disk1 = await store.debugReloadFromDisk(id: nid)
        t.row("SF1 … and on disk", disk1?.items.first { $0.id == a }?.content?.contains("heron") == true && disk1?.items.count == 1)
        // Undo: both back, each with its own words.
        undoLastMerge()
        await settle(1.5)
        t.row("SF1 Undo puts both notes back, the typed word in the source note",
              content(store, nid, a) == "Alpha note line." && content(store, nid, b)?.contains("heron") == true,
              "\(content(store, nid, a) ?? "nil") | \(content(store, nid, b) ?? "nil")")
        await settle(1.0)
        // 2. Typed into the TARGET note, merged 0.2 s later.
        if let ea = editor("Alpha note line") {
            await typeInto(ea, " egret")
            await settle(0.2)
            ItemMergeNote.shared.merge(b, into: a, nodeID: nid, store: store, undoManager: um)
            await settle(3.0)
            m = content(store, nid, a) ?? ""
            t.row("SF1 typed into the target note, merged within 0.5 s: its word and the other note are both there",
                  m.contains("egret") && m.contains("Beta note line.") && m.contains("heron"), m.replacingOccurrences(of: "\n", with: "⏎"))
            let shown = editor("Alpha note line")?.text ?? ""
            t.row("SF1 … the open editor shows the merged note (it took the new text)", shown.contains("Beta note line.") && shown.contains("egret"))
            editor("Alpha note line")?.resignFirstResponder()
            await settle(2.5)   // end of editing + the leave-save: nothing writes the editor's old text back
            m = content(store, nid, a) ?? ""
            t.row("SF1 … still there after the editor ends editing (no stale write)", m.contains("egret") && m.contains("Beta note line."))
            undoLastMerge(); await settle(1.5)
        } else {
            t.row("SF1 the target note's editor is on screen", false)
        }
        // 3. CONTROL: the merge without the save first (as before the fix) — the typed word or the other note is lost.
        if let ea = editor("Alpha note line") {
            ItemMerge.debugSkipCommitForControl = true
            await typeInto(ea, " ibis")
            await settle(0.2)
            ItemMergeNote.shared.merge(b, into: a, nodeID: nid, store: store, undoManager: um)
            await settle(3.0)
            ItemMerge.debugSkipCommitForControl = false
            m = content(store, nid, a) ?? ""
            t.row("SF1 CONTROL (no save before the merge, as before the fix): words are lost", !(m.contains("ibis") && m.contains("Beta note line.")),
                  m.replacingOccurrences(of: "\n", with: "⏎"))
            editor("Alpha note line")?.resignFirstResponder()
        }
        router.requestDismissDetail(); await settle(1.0)
        await store.deleteNode(id: nid); await settle(0.8)
    }

    // MARK: SF6 — the bus on every platform: view commands, pop-to-root, each send once

    final class CountingTap: AppCommandBus.Tap {
        var sends = 0, expected = 0, delivered = 0
        var perSend: [Int: Int] = [:]
        func sent(_ token: Int, _ signal: RouterSignal, _ live: [AppCommandBus.Receiver]) { sends += 1; expected += live.count }
        func delivered(_ token: Int, _ signal: RouterSignal, _ receiver: AppCommandBus.Receiver) { delivered += 1; perSend[token, default: 0] += 1 }
        func dryRun(_ signal: RouterSignal) -> Bool { false }
    }

    static func bus(store: CorpusStore, router: AppRouter, t: Rec) async {
        let tap = CountingTap()
        router.commands.tap = tap
        defer { router.commands.tap = nil }
        router.entryMode = .canvas; await settle(1.5)
        for (c, mode) in [(AppCommand.viewList, ViewMode.list), (.viewCards, .grid), (.viewMap, .systemGraph), (.viewList, .list)] {
            router.perform(c); await settle(1.5)
            t.row("SF6 bus: \(c) → the library shows \(mode)", store.filterState(for: .corpus).viewMode == mode, "\(store.filterState(for: .corpus).viewMode)")
        }
        // An open entry popped by the request the iPhone's Librarian search row sends (and the Mac's view switches).
        let (nid, _, _) = await twoNoteEntry(store, "Verifier bus")
        router.pendingNodeNavigationID = nid; await settle(2.5)
        t.row("SF6 bus: an entry opened", store.isInDetailView, "depth \(store.detailViewDepth)")
        router.requestDismissDetail(); await settle(1.5)
        t.row("SF6 bus: pop-to-root (the Librarian row's request) closes it", !store.isInDetailView, "depth \(store.detailViewDepth)")
        router.pendingNodeNavigationID = nid; await settle(2.5)
        router.perform(.viewCards); await settle(1.5)
        t.row("SF6 bus: View › Cards over an open entry closes it and shows Cards", !store.isInDetailView && store.filterState(for: .corpus).viewMode == .grid)
        t.row("SF6 bus: each send reached every mounted handler exactly once", tap.expected == tap.delivered && tap.sends > 0,
              "\(tap.sends) sends · \(tap.delivered) deliveries of \(tap.expected) expected · live now: \(router.commands.liveSites.sorted().joined(separator: ","))")
        await store.deleteNode(id: nid); await settle(0.6)
    }

    #if targetEnvironment(macCatalyst)

    // MARK: SF6 — the commands the delivery test dry-runs, called

    static func cmds(store: CorpusStore, router: AppRouter, t: Rec) async {
        let tap = CountingTap()
        router.commands.tap = tap
        defer { router.commands.tap = nil }
        await closeAll()
        router.entryMode = .canvas; router.requestDismissDetail(); await settle(1.0)
        router.perform(.viewCards); await settle(2.0)
        func hits(_ k: String) -> Int { CommandEffectProbe.hits[k] ?? 0 }
        func pres() -> String { presented().map { String(describing: type(of: $0)) } ?? "nil" }

        // File › New Entry (⌘N): one new entry, opened as a capture.
        CommandEffectProbe.hits = [:]
        let count0 = store.nodes.count
        router.perform(.newEntry); await settle(2.5)
        let cid = router.captureNodeID
        t.row("SF6 File › New Entry: acts once — one new entry, opened", hits("newEntry") == 1 && store.nodes.count == count0 + 1 && cid != nil && store.isInDetailView,
              "acted \(hits("newEntry")) · entries +\(store.nodes.count - count0) · open \(store.isInDetailView)")
        router.requestDismissDetail(); await settle(1.5)
        router.isCapturing = false; router.captureNodeID = nil
        if let cid, store.nodes.contains(where: { $0.id == cid }) { await store.deleteNode(id: cid); await settle(0.8) }   // the test's own empty entry
        router.perform(.viewCards); await settle(1.0)

        // File › New Collection (⇧⌘N): its sheet, cancelled.
        CommandEffectProbe.hits = [:]
        router.perform(.newCollection); await settle(1.2)
        t.row("SF6 File › New Collection: acts once — its sheet shows", hits("newCollection") == 1 && presented() != nil, "acted \(hits("newCollection")) · \(pres())")
        await closeAll(); router.showNewCollection = false; await settle(0.6)

        // View › Filter… and Quarantine (on Cards).
        for (c, k) in [(AppCommand.filter, "filter"), (.quarantine, "quarantine")] {
            CommandEffectProbe.hits = [:]
            router.perform(c); await settle(1.2)
            t.row("SF6 \(k): acts once — its sheet shows", hits(k) == 1 && presented() != nil, "acted \(hits(k)) · \(pres())")
            await closeAll()
        }

        // View › Edit Map… (on the Map).
        router.perform(.viewMap); await settle(3.0)
        CommandEffectProbe.hits = [:]
        router.perform(.editMap); await settle(1.2)
        t.row("SF6 View › Edit Map…: acts once — its sheet shows", hits("editMap") == 1 && presented() != nil, "acted \(hits("editMap")) · \(pres())")
        await closeAll()

        // Toggle Private (stub authentication: `-PrivateStubAuth success`; never a real prompt).
        let p = PrivateEntries.shared
        if UserDefaults.standard.string(forKey: "PrivateStubAuth") != nil {
            let before = p.revealed
            CommandEffectProbe.hits = [:]
            router.perform(.togglePrivate); await settle(1.0)
            let mid = p.revealed
            router.perform(.togglePrivate); await settle(1.0)
            t.row("SF6 Toggle Private: acts once per press — shown, then hidden again", hits("togglePrivate") == 2 && mid != before && p.revealed == before,
                  "acted \(hits("togglePrivate")) · \(before) → \(mid) → \(p.revealed)")
        } else {
            t.row("SF6 Toggle Private needs -PrivateStubAuth success (no real prompt)", false)
        }

        // Analyze (on-device only: never a model server).
        if case .foundationModel = ModelRouter.active {
            CommandEffectProbe.hits = [:]
            router.perform(.analyze); await settle(0.3)
            let started = MacAnalyze.shared.phase != nil
            var waited = 0.0
            while MacAnalyze.shared.running, waited < 90 { await settle(0.5); waited += 0.5 }
            t.row("SF6 Analyze: acts once — the run starts and finishes", hits("analyze") == 1 && started && !MacAnalyze.shared.running,
                  "acted \(hits("analyze")) · started \(started) · \(Int(waited)) s")
        } else {
            t.row("SF6 Analyze: the model route is on-device (else not called: no model server)", false, "\(ModelRouter.active)")
        }

        // File › Export Entry… on an open entry, and the right-click actions on a scratch entry.
        router.perform(.viewCards); await settle(1.5)
        let (nid, _, _) = await twoNoteEntry(store, "Verifier commands")
        router.pendingNodeNavigationID = nid; await settle(2.5)
        CommandEffectProbe.hits = [:]
        router.perform(.export); await settle(1.2)
        t.row("SF6 File › Export Entry…: acts once — the export sheet shows", hits("export") == 1 && presented() != nil, "acted \(hits("export")) · \(pres())")
        await closeAll()
        router.requestDismissDetail(); await settle(1.2)

        CommandEffectProbe.hits = [:]
        if p.available {
            router.requestEntryAction(.togglePrivate, nid); await settle(1.0)
            let priv = store.userNodesIncludingPrivate.first { $0.id == nid }?.isPrivate
            router.requestEntryAction(.togglePrivate, nid); await settle(1.0)
            let back = store.userNodesIncludingPrivate.first { $0.id == nid }?.isPrivate
            t.row("SF6 right-click Make Private / Not Private: acts once each", hits("entry.togglePrivate") == 2 && priv == true && back == false,
                  "acted \(hits("entry.togglePrivate")) · \(String(describing: priv)) → \(String(describing: back))")
        } else {
            t.row("SF6 right-click Make Private: private entries available", false)
        }
        router.requestEntryAction(.export, nid); await settle(1.2)
        t.row("SF6 right-click Export…: acts once — the export sheet for that entry", hits("entry.export") == 1 && router.exportEntryID == nid && presented() != nil,
              "acted \(hits("entry.export")) · \(pres())")
        await closeAll(); router.exportEntryID = nil; await settle(0.5)
        router.requestEntryAction(.delete, nid); await settle(1.2)
        let dialog = presented() as? UIAlertController
        t.row("SF6 right-click Delete…: acts once — the confirmation shows", hits("entry.delete") == 1 && router.deleteEntryID == nid && dialog != nil,
              "acted \(hits("entry.delete")) · \(dialog?.title ?? pres())")
        dialog?.dismiss(animated: false); router.deleteEntryID = nil; await settle(1.0)
        t.row("SF6 … cancelled: the entry is still there", store.userNodesIncludingPrivate.contains { $0.id == nid })
        t.row("SF6 commands: every send reached its mounted handlers exactly once", tap.expected == tap.delivered,
              "\(tap.sends) sends · \(tap.delivered) of \(tap.expected)")
        await store.deleteNode(id: nid); await settle(0.6)   // the test's own entry
    }

    // MARK: SF4 — kept places hold still before the first visit

    static func places(store: CorpusStore, router: AppRouter, t: Rec) async {
        let control = ProcessInfo.processInfo.arguments.contains("-MacKeptNoInitialForControl")
        t.info("SF4 started on \(router.entryMode) (want the Library: `-StartOnLibrary`)\(control ? " · CONTROL run (no initial call)" : "")")
        // Wait for the pre-warm (2.5 s + idle, twice): both places mounted and read the library once.
        var waited = 0.0
        while (KeptPlaceProbe.liveReads["recents"] ?? 0) == 0 || (KeptPlaceProbe.liveReads["today"] ?? 0) == 0, waited < 30 { await settle(0.5); waited += 0.5 }
        await settle(2.0)
        t.info("SF4 pre-warmed after \(waited) s; live reads so far \(KeptPlaceProbe.liveReads)")
        let visitedFirst = router.entryMode == .recents || router.entryMode == .dashboard
        t.row("SF4 neither Today nor Recents was shown before this point", !visitedFirst, "\(router.entryMode)")
        let held = (KeptPlaceProbe.held["recents"] ?? false, KeptPlaceProbe.held["today"] ?? false)
        let r0 = KeptPlaceProbe.liveReads
        // A library write while both are hidden and never visited.
        let nid = "vf-" + UUID().uuidString.prefix(8)
        await store.addNode(Node(id: nid, createdAt: Date(), updatedAt: Date(), title: "Verifier places", summary: "", tags: []), position: .zero)
        await settle(1.0)
        if var n = store.nodes.first(where: { $0.id == nid }) { n.title = "Verifier places 2"; n.updatedAt = Date(); await store.updateNode(n) }
        await settle(1.5)
        let dr = (KeptPlaceProbe.liveReads["recents"] ?? 0) - (r0["recents"] ?? 0)
        let dt = (KeptPlaceProbe.liveReads["today"] ?? 0) - (r0["today"] ?? 0)
        if control {
            t.row("SF4 CONTROL (as before the fix): pre-warmed places don't hold, a write re-reads them", !held.0 && !held.1 && (dr > 0 || dt > 0),
                  "held \(held) · live reads after 2 writes: Recents +\(dr), Today +\(dt)")
        } else {
            t.row("SF4 pre-warmed Recents and Today hold their lists from the start", held.0 && held.1, "held \(held)")
            t.row("SF4 a library write while they were never visited re-reads (re-sorts) nothing hidden", dr == 0 && dt == 0, "Recents +\(dr), Today +\(dt)")
        }
        // Shown, it reads live (the new entry is there); left, it holds again.
        router.entryMode = .recents; await settle(1.5)
        let shownReads = (KeptPlaceProbe.liveReads["recents"] ?? 0) - (r0["recents"] ?? 0) - dr
        if control { t.info("SF4 Recents shown: +\(shownReads) live reads") }
        else { t.row("SF4 Recents shown: reads the library live again", shownReads > 0 && KeptPlaceProbe.held["recents"] == false, "+\(shownReads)") }
        router.entryMode = .canvas; await settle(1.5)
        t.row("SF4 … left: holds again", KeptPlaceProbe.held["recents"] == true)
        await store.deleteNode(id: nid); await settle(0.6)
    }

    // MARK: SF5 — a stored 2b arm doesn't outlive the rebuild

    static func engine(t: Rec) {
        let key = MacCardsSpike.engineKey, mark = MacCardsSpike.staleArmClearedKey
        let suite = "vf-sf5-" + UUID().uuidString.prefix(6)
        if let d = UserDefaults(suiteName: suite) {
            d.set("B", forKey: key)
            let c1 = MacCardsSpike.clearStaleArmOnce(d, setByLaunchArgument: false)
            t.row("SF5 a stored “B” is cleared at launch (back to the rebuild)", c1 == "B" && d.string(forKey: key) == nil && d.bool(forKey: mark))
            d.set("A", forKey: key)
            let c2 = MacCardsSpike.clearStaleArmOnce(d, setByLaunchArgument: false)
            t.row("SF5 … once: an arm picked in the panel afterwards is kept", c2 == nil && d.string(forKey: key) == "A")
            d.removePersistentDomain(forName: suite)
            d.set("A", forKey: key)
            let c3 = MacCardsSpike.clearStaleArmOnce(d, setByLaunchArgument: true)
            t.row("SF5 a launch argument (the bench) wins and doesn't use up the once", c3 == nil && d.string(forKey: key) == "A" && !d.bool(forKey: mark))
            let c4 = MacCardsSpike.clearStaleArmOnce(d, setByLaunchArgument: false)
            t.row("SF5 … the next launch without it clears the stored arm", c4 == "A" && d.string(forKey: key) == nil)
            d.removePersistentDomain(forName: suite)
            d.set("today", forKey: key)
            t.row("SF5 “Today” (the rebuild) is left alone", MacCardsSpike.clearStaleArmOnce(d, setByLaunchArgument: false) == nil && d.string(forKey: key) == "today")
            d.removePersistentDomain(forName: suite)
        }
        // This launch (the harness may have stored "B" before it): what the app runs now.
        let arg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String
        let inEffect = MacCardsSpike.string(key, "today")
        let stored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? String
        t.info("SF5 this launch: argument \(arg ?? "none") · stored \(stored ?? "none") · cleared-once mark \(UserDefaults.standard.bool(forKey: mark)) · in effect \(inEffect)")
        if let arg {
            t.row("SF5 this launch: the launch argument is the engine in effect", inEffect == arg)
        } else {
            t.row("SF5 this launch: the rebuild is in effect (no stored arm A / B left)", inEffect != "A" && inEffect != "B", inEffect)
        }
    }

    // MARK: SF2 — no drag-out unless switched on; the merge drag still lifts

    static func dragOut(store: CorpusStore, router: AppRouter, t: Rec) async {
        t.row("SF2 the drag-out switch is off by default", UserDefaults.standard.object(forKey: MacDragOut.key) == nil && !MacDragOut.on)
        let nid = "vf-" + UUID().uuidString.prefix(8)
        await store.addNode(Node(id: nid, createdAt: Date(), updatedAt: Date(), title: "Verifier drag-out", summary: "", tags: []), position: .zero)
        let src = Sweep2cStep3SelfTest.tempDir("vf")
        var pend: [CorpusStore.PendingMediaItem] = []
        for (i, c) in [UIColor.systemTeal, .systemPink].enumerated() {
            let u = src.appendingPathComponent("p\(i).jpg"); Sweep2cStep3SelfTest.jpeg(c, 320, 240, to: u)
            pend.append(.init(itemID: "vf-m\(i)-" + UUID().uuidString.prefix(6), mediaType: .image, sourceURL: u, fileExtension: "jpg"))
        }
        await store.addMediaItems(toNodeID: nid, mediaItems: pend, description: "", position: .zero)
        let du = src.appendingPathComponent("Doc.txt"); try? Data("document".utf8).write(to: du)
        _ = await store.addDocumentEntry(nodeID: nid, sourceURLs: [du])
        MacDragOut.armed = 0; MacDragOut.unarmed = 0
        router.pendingNodeNavigationID = nid; await settle(3.5)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        let itemDrags = Set(MacFixupSelfTest.elements(in: window) { _, i in i?.hasPrefix("entryItemDrag-") == true }
            .compactMap { ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ($0.value(forKey: "accessibilityIdentifier") as? String) }).count
        let off = (MacDragOut.armed, MacDragOut.unarmed)
        MacDragOut.armed = 0; MacDragOut.unarmed = 0
        UserDefaults.standard.set(true, forKey: MacDragOut.key); await settle(1.5)
        let on = (MacDragOut.armed, MacDragOut.unarmed)
        MacDragOut.armed = 0; MacDragOut.unarmed = 0
        UserDefaults.standard.removeObject(forKey: MacDragOut.key); await settle(1.5)
        let offAgain = (MacDragOut.armed, MacDragOut.unarmed)
        t.row("SF2 switch off: the photos and the document are built without a drag-out; on: with it; off again: without",
              off.0 == 0 && off.1 > 0 && on.0 > 0 && offAgain.0 == 0 && offAgain.1 > 0,
              "views built (armed, not armed): off \(off) · on \(on) · off again \(offAgain)")
        t.row("SF2 the 3.3 merge drag still lifts from the items' name rows", itemDrags >= 2, "\(itemDrags) distinct item drags (gallery + documents)")
        router.requestDismissDetail(); await settle(1.0)
        await store.deleteNode(id: nid); await settle(0.6)
        try? FileManager.default.removeItem(at: src)
    }

    // MARK: SF3 — the card caches go when Cards is left a while, and on the background

    static func caches(store: CorpusStore, router: AppRouter, t: Rec) async {
        let faces = MacCardFaces.shared, pics = MacCardPictures.shared
        func state() -> String {
            let scene = windows.first?.windowScene?.activationState
            let st = scene == .foregroundActive ? "active" : scene == .foregroundInactive ? "inactive" : scene == .background ? "background" : "?"
            return String(format: "footprint %.0f MB · faces %d (%.0f MB) · pictures %d (%.0f MB) · scene %@", footprintMB(), faces.cachedCount, faces.cachedMB,
                          pics.cachedCount, pics.cachedMB, st)
        }
        t.info("SF3 release after \(MacCardCacheRelease.delay) s")
        router.entryMode = .canvas; router.requestDismissDetail(); await settle(1.0)
        router.perform(.viewCards); await settle(12.0)
        let rest = footprintMB(), restFaces = faces.cachedMB, restPics = pics.cachedMB
        t.info("SF3 at rest on Cards (12 s): \(state())")
        t.row("SF3 Cards at rest: the caches hold faces and pictures", faces.cachedCount > 0 && pics.cachedCount > 0)
        // Leave for the List and come back inside 30 s: nothing released.
        let r0 = MacCardCacheRelease.releases
        router.perform(.viewList); await settle(15)
        router.perform(.viewCards); await settle(20)
        t.row("SF3 back on Cards within 30 s: nothing released", MacCardCacheRelease.releases == r0 && faces.cachedCount > 0)
        // Leave for the Map: not before 30 s, then released.
        router.perform(.viewMap); await settle(25)
        t.row("SF3 left for the Map: still kept at 25 s", MacCardCacheRelease.releases == r0 && faces.cachedCount > 0, state())
        await settle(35)
        let left = footprintMB()
        t.info("SF3 60 s after leaving Cards: \(state())")
        t.row("SF3 60 s after leaving Cards: faces and pictures released",
              MacCardCacheRelease.releases == r0 + 1 && faces.cachedCount == 0 && pics.cachedCount == 0,
              String(format: "faces %.0f → %.0f MB, pictures %.0f → %.0f MB, footprint %.0f → %.0f MB (%@)", restFaces, faces.cachedMB, restPics, pics.cachedMB,
                     rest, left, MacCardCacheRelease.last?.reason ?? "nil"))
        // Back on Cards: the screenful first.
        router.perform(.viewCards)
        await settle(1.5)
        let cv = MacEntryCollectionView.Coordinator.current?.collectionView
        let visible = cv?.visibleCells.count ?? 0
        let early = faces.cachedCount
        await settle(10)
        t.row("SF3 back on Cards: the screenful's faces are made first, the rest warm after",
              visible > 0 && early >= visible && faces.cachedCount > early, "visible \(visible) · faces at 1.5 s \(early) · at 11.5 s \(faces.cachedCount)")
        t.info("SF3 back on Cards (11.5 s): \(state())")
        // The background (Catalyst: hidden / minimized / closed window) — the system's notification, posted here.
        let r1 = MacCardCacheRelease.releases, before = footprintMB()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)
        await settle(3.0)
        t.row("SF3 the background releases at once", MacCardCacheRelease.releases == r1 + 1 && faces.cachedCount == 0 && pics.cachedCount == 0,
              String(format: "footprint %.0f → %.0f MB (%@)", before, footprintMB(), MacCardCacheRelease.last?.reason ?? "nil"))
        t.info("SF3 after the background note (in-process; window still on screen): \(state())")
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: UIApplication.shared)
        await settle(4)
        t.info("SF3 4 s later (Cards on screen): \(state())")
    }
    #endif
}
#endif
