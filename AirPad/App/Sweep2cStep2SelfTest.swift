#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

/// Sweep 2c · step 2 — `-Sweep2cStep2SelfTest` (Sample Library scratch, `-MacWindowSize 1350x840`): the headless half of
/// T's 2b check findings, one row per claim, in the running app. The real-event half is `scripts/mac/perf/2c-2<n>.steps`
/// (the lead runs those by day). Rows touch only scratch entries this test makes (ids `s2c-…`) and temp folders.
@MainActor
enum Sweep2cStep2SelfTest {
    static func run(store: CorpusStore, router: AppRouter, selection: SelectionService) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func info(_ s: String) { rows.append("INFO \(s)") }
        func settle(_ s: Double = 0.5) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first
        else { return "[Sweep2cStep2SelfTest] FAIL — no window" }
        info("window \(Int(window.bounds.width))×\(Int(window.bounds.height))")

        func firstResponder() -> UIResponder? {
            FirstResponderProbe.current = nil
            UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
            return FirstResponderProbe.current
        }
        /// Every text input in the window (one-line fields and text views), with its text.
        func textInputs() -> [(view: UIView, text: String)] {
            var out: [(UIView, String)] = []
            func walk(_ v: UIView) {
                if let f = v as? UITextField { out.append((f, f.text ?? "")) } else if let t = v as? UITextView { out.append((t, t.text ?? "")) }
                v.subviews.forEach(walk)
            }
            walk(window)
            return out
        }
        func input(containing marker: String) -> UIView? { textInputs().first { $0.text.contains(marker) }?.view }
        func rect(_ v: UIView) -> CGRect { v.convert(v.bounds, to: window) }
        /// A point in the window outside `avoid` where a click lands on no text input (the entry's margin, the content).
        func outsidePoint(avoiding avoid: CGRect) -> CGPoint? {
            let b = window.bounds
            let candidates = [CGPoint(x: b.midX, y: b.maxY - 14), CGPoint(x: avoid.midX, y: min(b.maxY - 14, avoid.maxY + 160)),
                              CGPoint(x: 14, y: b.maxY - 14), CGPoint(x: b.midX, y: 70)]
            let inputs = textInputs().map { rect($0.view).insetBy(dx: -10, dy: -8) }
            return candidates.first { p in
                !avoid.insetBy(dx: -10, dy: -8).contains(p) && !inputs.contains { $0.contains(p) }
                    && !(window.hitTest(p, with: nil) is UITextInput)
            }
        }
        func disk(_ id: String) async -> Node? { await store.debugReloadFromDisk(id: id) }

        // ── 2.1 — a click on a photo opens the lightbox; Space on a hovered photo opens Quick Look ───────────────────
        // The views ask `MacPhotoRoute` (GalleryBody's three tile layouts, SingleMediaBody): the real click / Space are the
        // lead's steps (2c-21.steps).
        row("2.1 a click on a photo opens the lightbox", MacPhotoRoute.click(.image) == .lightbox)
        row("2.1 Space on a hovered photo opens Quick Look", MacPhotoRoute.space(.image) == .quickLook)
        row("2.1 videos: a click and Space both open the lightbox (no Quick Look for videos, unchanged)",
            MacPhotoRoute.click(.video) == .lightbox && MacPhotoRoute.space(.video) == .lightbox)

        // ── 2.3 — Esc closes Settings; in a Settings field the first Esc leaves the field ──────────────────────────
        // `MacSettingsEscape.escape()` is the Esc key monitor's body (the real key is 2c-23.steps).
        let layout = MacLayout.shared
        layout.openSettings(); await settle(1.2)
        row("2.3 setup: Settings is open (the panel is in the window)", layout.settingsOpen && MacClickEndsFieldEditing.formRect != nil)
        let took = MacSettingsEscape.escape(); await settle(0.6)
        row("2.3 Esc closes Settings", took && !layout.settingsOpen)
        row("2.3 control: with Settings closed, Esc is not Settings' (passes on)", !MacSettingsEscape.escape())
        layout.openSettings(); await settle(1.2)
        if let form = MacClickEndsFieldEditing.formRect {
            // A one-line field placed inside the Settings column stands in for Settings' own fields (Web search's key
            // field is T's: never typed into by a check, 2b step 7).
            let f = UITextField(frame: CGRect(x: form.minX + 20, y: form.midY, width: 200, height: 24))
            window.addSubview(f)
            f.becomeFirstResponder(); f.insertText("ab"); await settle(0.4)
            row("2.3 setup: a field inside Settings holds the keys", f.isFirstResponder)
            let first = MacSettingsEscape.escape(); await settle(0.5)
            row("2.3 in a Settings field, the first Esc leaves the field (Settings stays open)", first && !f.isFirstResponder && layout.settingsOpen)
            row("2.3 … the keys go to the content (not a text input)", !(firstResponder() is UITextInput))
            let second = MacSettingsEscape.escape(); await settle(0.6)
            row("2.3 … the next Esc closes Settings", second && !layout.settingsOpen)
            f.removeFromSuperview()
        } else {
            row("2.3 Settings column's frame known", false)
        }
        // With selection mode on: Settings takes the first Esc, the next ends selection.
        router.entryMode = .sampleCanvas; await settle(1.0)
        let scope = CanvasScope.nodeIDs(store.sampleNodeIDs)
        var fs = store.filterState(for: scope); fs.viewMode = .list; store.setFilterState(fs, for: scope); await settle(1.2)
        selection.enter(scope: scope); await settle(0.8)
        layout.openSettings(); await settle(1.2)
        let wired = MacSelectionEscape.exit != nil
        let selFirst = MacSelectionEscape.escape()
        row("2.3 selection on + Settings open: the selection monitor leaves the first Esc to Settings", wired && !selFirst && selection.isActive,
            "selection's Esc wired \(wired)")
        let setFirst = MacSettingsEscape.escape(); await settle(0.6)
        row("2.3 … Settings' Esc closes Settings, selection stays", setFirst && !layout.settingsOpen && selection.isActive)
        let selSecond = MacSelectionEscape.escape(); await settle(0.6)
        row("2.3 … the next Esc ends selection", selSecond && !selection.isActive)
        if selection.isActive { selection.exit() }

        // ── 2.5 — Keep-downloaded: a switch in Settings › Library, on by default, the library's size beside it ──────
        let keepKey = MacKeepDownloaded.key
        let keepWas = UserDefaults.standard.object(forKey: keepKey)
        UserDefaults.standard.removeObject(forKey: keepKey)
        row("2.5 on by default (no value stored)", MacKeepDownloaded.isOn)
        layout.openSettings(.library); await settle(1.5)
        let toggle = MacFixupSelfTest.elements(in: window) { _, i in i == "settingsKeepDownloaded" }.first
        row("2.5 the switch is in Settings › Library", toggle != nil)
        row("2.5 … and reads on", toggle?.accessibilityValue == "1", "value \(toggle?.accessibilityValue ?? "nil")")
        for _ in 0..<40 where MacLibrarySize.shared.bytes == nil { await settle(0.25) }
        // The Toggle merges its label's texts into one element: the size reads as part of the switch's label.
        let label = MacFixupSelfTest.elements(in: window) { _, i in i == "settingsKeepDownloaded" }.first?.accessibilityLabel ?? ""
        row("2.5 the library's size is beside it (the last scan's bytes)", MacLibrarySize.shared.bytes.map { $0 > 0 } == true
            && label.contains(MacLibrarySize.shared.text) && !label.contains("measuring"), "“\(label)” · bytes \(MacLibrarySize.shared.bytes ?? -1)")
        UserDefaults.standard.set(false, forKey: keepKey); await settle(0.8)
        let offVal = MacFixupSelfTest.elements(in: window) { _, i in i == "settingsKeepDownloaded" }.first?.accessibilityValue
        row("2.5 switched off: the keeper reads off, the switch shows off", !MacKeepDownloaded.isOn && offVal == "0", "value \(offVal ?? "nil")")
        UserDefaults.standard.set(true, forKey: keepKey); await settle(0.8)
        row("2.5 switched on again", MacKeepDownloaded.isOn)
        if let keepWas { UserDefaults.standard.set(keepWas, forKey: keepKey) } else { UserDefaults.standard.removeObject(forKey: keepKey) }
        layout.closeSettings(); await settle(0.8)

        // ── 2.8 — opened copies don't pile up: ≤ 50 unedited copies + the 7-day rule; edited copies are never removed ──
        // 60 copies in a temp folder shaped like Opened Copies: two edited (old, changed after they were made), five
        // unedited and back-dated past a week, the rest unedited a minute apart. A clone keeps its source's modified
        // date, so an unedited copy's file is dated BEFORE its folder.
        func makeCopies() -> (URL, [URL], [URL], [URL]) {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("s2c-copies-\(UUID().uuidString)", isDirectory: true)
            var all: [URL] = [], edited: [URL] = [], old: [URL] = []
            let now = Date()
            for i in 0..<60 {
                let d = root.appendingPathComponent(String(format: "%02d", i), isDirectory: true)
                try? fm.createDirectory(at: d, withIntermediateDirectories: true)
                let f = d.appendingPathComponent("copy.txt")
                try? Data("copy \(i)".utf8).write(to: f)
                var made = now.addingTimeInterval(-Double(i) * 60)
                if i >= 55 { made = now.addingTimeInterval(-8 * 86_400 - Double(i) * 60); old.append(d) }
                var fileDate = made.addingTimeInterval(-86_400)
                if i == 10 || i == 40 { made = now.addingTimeInterval(-30 * 86_400); fileDate = now.addingTimeInterval(-86_400); edited.append(d) }
                try? fm.setAttributes([.modificationDate: fileDate], ofItemAtPath: f.path)
                try? fm.setAttributes([.creationDate: made], ofItemAtPath: d.path)
                all.append(d)
            }
            return (root, all, edited, old)
        }
        do {
            let fm = FileManager.default
            let (ctl, _, _, _) = makeCopies()
            let c = MacDocumentActions.purgeOldCopies(root: ctl, keep: .max)
            row("2.8 control: the age rule alone (before 2c) leaves 53 unedited copies (no count limit)", c.keptUnedited == 53 && c.keptEdited == 2,
                "kept \(c.keptUnedited) unedited + \(c.keptEdited) edited")
            try? fm.removeItem(at: ctl)
            let (root, all, edited, old) = makeCopies()
            let r = MacDocumentActions.purgeOldCopies(root: root)
            let left = Set(((try? fm.contentsOfDirectory(atPath: root.path)) ?? []))
            row("2.8 the limit: 50 unedited + 2 edited remain of 60", r.keptUnedited == 50 && r.keptEdited == 2 && left.count == 52,
                "kept \(r.keptUnedited) + \(r.keptEdited) · removed \(r.removed) · on disk \(left.count)")
            row("2.8 … the five back-dated past a week are gone", old.allSatisfy { !left.contains($0.lastPathComponent) })
            row("2.8 … both edited copies are kept (even a month old)", edited.allSatisfy { left.contains($0.lastPathComponent) })
            let newest = all.filter { !edited.contains($0) && !old.contains($0) }.prefix(50).map(\.lastPathComponent)
            row("2.8 … the unedited ones kept are the 50 newest", newest.allSatisfy { left.contains($0) })
            row("2.8 the stated limit is 50 unedited copies and 7 days", MacDocumentActions.maxUneditedCopies == 50
                && MacDocumentActions.maxUneditedAge == 7 * 86_400)
            try? fm.removeItem(at: root)
        }

        // ── 2.6 — "You can give me a stronger brain" only when a stronger brain is available (ruling 6) ────────────────
        // The table is `BrainStrength.cases` (also LibrarianSelfAnswerSelfTest's rows, which run on the iPhone Simulator).
        for c in BrainStrength.cases {
            row("2.6 \(c.0)", BrainStrength.strongerAvailable(answering: c.1, available: c.2) == c.3)
        }
        for (name, want) in BrainStrength.sizeCases {
            row("2.6 size \(name) → \(want)", (BrainStrength.of(tag: name) ?? 0) == want)
        }
        let wrongBefore = BrainStrength.cases.filter { ($0.2.count > 1) != $0.3 }.count
        row("2.6 control (before): 2b's rule (more than one brain) is wrong in 5 of the table's cases", wrongBefore == 5, "\(wrongBefore)")
        row("2.6 the answer carries the line only when told a stronger brain exists",
            LibrarianSelfAnswer.text(apple: true, modelName: "", web: .on, strongerExists: true).hasSuffix(LibrarianSelfAnswer.strongerBrain)
            && !LibrarianSelfAnswer.text(apple: false, modelName: "Qwen3.5 9B", web: .on, strongerExists: false).contains(LibrarianSelfAnswer.strongerBrain))

        // A scratch entry for the field rows (2.4, 2.12): a title, a summary, one note.
        let id = "s2c-" + UUID().uuidString.prefix(8)
        var n = Node(id: id, createdAt: Date(), updatedAt: Date(), title: "Twofour title", summary: "Twelve summary", tags: [])
        let itemID = UUID().uuidString
        n.items = [NodeItem(id: itemID, type: .text, createdAt: Date(), content: "Twelve note line")]
        n.entrySchemaVersion = 1
        n.titleSource = .user
        n.summarySource = .user
        await store.addNode(n, position: .zero)
        router.pendingNodeNavigationID = id
        await settle(2.5)

        // ── 2.12 — typed text is saved when the window loses focus, without ending the edit ──────────────────────────
        // The typing pause (`CorpusStore.typingPause`, 1.75 s) also saves: every disk check here is inside a second of the
        // last key, and a control reads the disk BEFORE the window event (the word must not be there yet).
        if let note = input(containing: "Twelve note line") as? UITextView {
            info("2.12 note editor: \(type(of: note))")
            note.becomeFirstResponder(); await settle(0.5)
            note.selectedRange = NSRange(location: (note.text as NSString).length, length: 0)
            note.insertText(" osprey"); await settle(0.3)
            let before = await disk(id)?.items.first { $0.id == itemID }?.content ?? ""
            row("2.12 control: 0.3 s after typing, the word is not on disk yet (the pause is 1.75 s)", !before.contains("osprey"))
            // Block 2 fixes: what Catalyst posts when another app comes to the front (real events: AppKit's
            // NSApplicationWillResignActive / NSWindowDidResignKey, then the scene's willDeactivate — never
            // UIWindow.didResignKey), in that order, through `MacLeaveFront.fired` (posting those system notifications by
            // hand stalled the app): one leave, several notes, the words saved once.
            let real = ["NSApplicationWillResignActiveNotification", "NSWindowDidResignKeyNotification", "UISceneWillDeactivateNotification"].map { Notification.Name($0) }
            row("2.12 the Mac's leave notes are the ones Catalyst posts (measured with real events)", real.allSatisfy(MacLeaveFront.leavingNames.contains))
            real.forEach(MacLeaveFront.fired)
            await settle(0.5)
            let after = await disk(id)?.items.first { $0.id == itemID }?.content ?? ""
            row("2.12 the window loses focus → the note's words are on disk within a second", after.contains("osprey"))
            row("2.12 … once (nothing duplicated)", after.components(separatedBy: "osprey").count == 2)
            row("2.12 … and the edit is not ended (the note still holds the keys)", note.isFirstResponder)
            NotificationCenter.default.post(name: MacLeaveFront.back, object: nil)
            note.resignFirstResponder(); await settle(0.4)
        } else {
            row("2.12 the scratch entry's note editor is on screen", false, "\(textInputs().count) text inputs")
        }
        if let summary = input(containing: "Twelve summary") {
            info("2.12 summary field: \(type(of: summary))")
            summary.becomeFirstResponder(); await settle(0.5)
            (summary as? UITextInput)?.insertText(" plover"); await settle(0.3)
            let before = await disk(id)?.summary ?? ""
            row("2.12 control: the summary's word is not on disk yet", !before.contains("plover"))
            ["NSApplicationWillResignActiveNotification", "NSWindowDidResignKeyNotification", "UISceneWillDeactivateNotification"]
                .map { Notification.Name($0) }.forEach(MacLeaveFront.fired)
            await settle(0.5)
            let summaryOnDisk = await disk(id)?.summary ?? ""
            row("2.12 the window loses focus → the summary's words are on disk within a second", summaryOnDisk.contains("plover"))
            row("2.12 … and the summary is still being edited", summary.isFirstResponder)
            NotificationCenter.default.post(name: MacLeaveFront.back, object: nil)
            summary.resignFirstResponder(); await settle(0.6)
        } else {
            row("2.12 the scratch entry's summary field is on screen", false)
        }

        // 2.12 — the mechanism (widget fix-up 1's unit rows, ported): when it saves; save → drafts → time given back once.
        let trim: (String) -> String = { $0.hasPrefix("\n") ? String($0.drop { $0 == "\n" }) : $0 }
        row("2.12 needsSave: typed words yes; the display-trimmed stored text no; the same text twice no",
            NoteLeaveSave.needsSave(editing: "a b", stored: "a", lastSaved: nil, displayed: trim)
            && !NoteLeaveSave.needsSave(editing: "a", stored: "\na", lastSaved: nil, displayed: trim)
            && !NoteLeaveSave.needsSave(editing: "a b", stored: "a", lastSaved: "a b", displayed: trim))
        do {
            var order: [String] = [], ended = 0
            let fake = NoteLeaveSave.BackgroundTime(begin: { _ in UIBackgroundTaskIdentifier(rawValue: 7) }, end: { _ in ended += 1 })
            NoteLeaveSave.run({ try? await Task.sleep(nanoseconds: 50_000_000); order.append("save") },
                              then: { order.append("flush") }, time: fake)
            await settle(0.3)
            row("2.12 run: the save lands, then the drafts flush, then the time is given back once", order == ["save", "flush"] && ended == 1,
                "\(order) · ended \(ended)")
        }
        LocalDrafts.set("s2c-probe", node: "s2c-probe", text: "plover-draft")
        LocalDrafts.flushNow()
        let draftsOnDisk = LocalDrafts.url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        row("2.12 the drafts file is written synchronously (flushNow, every build)", draftsOnDisk.contains("plover-draft"))
        LocalDrafts.clear("s2c-probe"); LocalDrafts.flushNow()

        // ── 2.4 — a click outside the Title or Summary field ends editing and keeps the text ─────────────────────────
        if let title = input(containing: "Twofour title") {
            info("2.4 title field: \(type(of: title)) (a vertical TextField: \(title is UITextView ? "a text view" : "a one-line field"))")
            title.becomeFirstResponder(); await settle(0.5)
            row("2.4 setup: the title holds the keys", title.isFirstResponder)
            let r = rect(title)
            MacClickEndsFieldEditing.touchBegan(at: CGPoint(x: r.midX, y: r.midY), in: window); await settle(0.5)
            row("2.4 control: a click inside the title keeps editing", title.isFirstResponder)
            (title as? UITextInput)?.insertText(" kestrel"); await settle(0.3)
            if let p = outsidePoint(avoiding: r) {
                info("2.4 click outside at \(Int(p.x)),\(Int(p.y)) (title \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height)))")
                MacClickEndsFieldEditing.touchBegan(at: p, in: window); await settle(0.8)
                row("2.4 a click outside the title ends editing", !title.isFirstResponder)
                row("2.4 … the keys go to the content, not another text input", !(firstResponder() is UITextInput),
                    "first responder \(firstResponder().map { String(describing: type(of: $0)) } ?? "none")")
                row("2.4 … the field still shows the word", (title as? UITextView)?.text.contains("kestrel") ?? (title as? UITextField)?.text?.contains("kestrel") ?? false)
                await settle(0.8)
                let titleOnDisk = await disk(id)?.title ?? ""
                row("2.4 … and it is saved (store and disk)", store.nodes.first { $0.id == id }?.title.contains("kestrel") == true
                    && titleOnDisk.contains("kestrel"))
            } else {
                row("2.4 a point outside every text input was found", false)
            }
        } else {
            row("2.4 the scratch entry's title field is on screen", false, "\(textInputs().count) text inputs")
        }
        if let summary = input(containing: "Twelve summary") {
            summary.becomeFirstResponder(); await settle(0.5)
            if let p = outsidePoint(avoiding: rect(summary)) {
                MacClickEndsFieldEditing.touchBegan(at: p, in: window); await settle(0.8)
                row("2.4 a click outside the summary ends editing", !summary.isFirstResponder)
            }
        }
        if let note = input(containing: "Twelve note line") {
            note.becomeFirstResponder(); await settle(0.5)
            if let p = outsidePoint(avoiding: rect(note)) {
                MacClickEndsFieldEditing.touchBegan(at: p, in: window); await settle(0.8)
                row("2.4 control: the note body keeps editing on a click outside it (never registered)", note.isFirstResponder)
            }
            note.resignFirstResponder(); await settle(0.4)
        }
        router.perform(.back); await settle(1.0)
        // The scratch library is shared by every self-test: leave no entry behind (276 → 287 entries over this sweep's
        // runs pushed the List's only filed row off screen and failed MacCollection L8 / MacFixup B6).
        await store.deleteNode(id: id); await settle(0.5)

        // ── 2.7 — attachments take keyboard focus (Tab / ⇧Tab / arrows) with the hover highlight ─────────────────────
        // A scratch entry with four real photos (temp JPEGs copied in by the store's own add). `MacDocumentKeys.handle` is
        // the key monitor's body (the real keys are 2c-27.steps); `debugFocusLit` is what the tiles' own views drew.
        do {
            let gid = "s2c-" + UUID().uuidString.prefix(8)
            await store.addNode(Node(id: gid, createdAt: Date(), updatedAt: Date(), title: "Twoseven photos", summary: "", tags: []), position: .zero)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s2c-photos-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            var pending: [CorpusStore.PendingMediaItem] = []
            for (i, c) in [UIColor.systemTeal, .systemOrange, .systemPurple, .systemGreen].enumerated() {
                let img = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { ctx in c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300)) }
                let u = tmp.appendingPathComponent("p\(i).jpg")
                try? img.jpegData(compressionQuality: 0.8)?.write(to: u)
                pending.append(.init(itemID: "s2c-photo-\(i)-" + UUID().uuidString.prefix(6), mediaType: .image, sourceURL: u, fileExtension: "jpg"))
            }
            await store.addMediaItems(toNodeID: gid, mediaItems: pending, description: "", position: .zero)
            let photoIDs = Set(pending.map(\.itemID))
            MacAttachmentFocus.shared.id = nil
            router.pendingNodeNavigationID = gid
            for _ in 0..<20 where Set(MacDocumentKeys.readingOrder).intersection(photoIDs).count < 4 { await settle(0.25) }
            await settle(0.8)
            let order = MacDocumentKeys.readingOrder
            info("2.7 reading order: \(order.map { photoIDs.contains($0) ? String($0.prefix(11)) : "other" })")
            row("2.7 setup: the entry's four photos are on screen and registered for the keyboard", Set(order) == photoIDs, "\(order.count) registered")
            row("2.7 control (before any key): no photo has keyboard focus, none is lit", MacAttachmentFocus.shared.id == nil && MacSpaceHighlight.debugFocusLit.isEmpty)
            func lit() -> Set<String> { MacSpaceHighlight.debugFocusLit }
            if order.count == 4 {
                let tab1 = MacDocumentKeys.handle(code: 48, flags: 0); await settle(0.4)
                row("2.7 Tab puts the keyboard on the first photo (reading order) and it lights", tab1 && MacAttachmentFocus.shared.id == order[0] && lit() == [order[0]],
                    "taken \(tab1) · lit \(lit().count)")
                let tab2 = MacDocumentKeys.handle(code: 48, flags: 0); await settle(0.4)
                row("2.7 Tab again → the second photo; the highlight moves with it", tab2 && MacAttachmentFocus.shared.id == order[1] && lit() == [order[1]])
                _ = MacDocumentKeys.handle(code: 124, flags: 0); await settle(0.3)
                let right = MacAttachmentFocus.shared.id
                _ = MacDocumentKeys.handle(code: 123, flags: 0); await settle(0.3)
                row("2.7 → steps to the next photo, ← back", right == order[2] && MacAttachmentFocus.shared.id == order[1] && lit() == [order[1]])
                let before = MacAttachmentFocus.shared.id
                let downTaken = MacDocumentKeys.handle(code: 125, flags: 0); await settle(0.3)
                let downOK: Bool = {
                    guard downTaken else { return MacAttachmentFocus.shared.id == before }   // nothing below: the key passes
                    return MacAttachmentFocus.shared.id != before && MacAttachmentFocus.shared.id.map(order.contains) == true
                }()
                row("2.7 ↓ goes to the nearest photo below (or passes on when none is below)", downOK, "taken \(downTaken)")
                if downTaken { _ = MacDocumentKeys.handle(code: 126, flags: 0); await settle(0.3) }
                MacAttachmentFocus.shared.id = order[1]; await settle(0.3)
                let shiftTab = MacDocumentKeys.handle(code: 48, flags: 1 << 17); await settle(0.3)
                row("2.7 ⇧Tab goes back one", shiftTab && MacAttachmentFocus.shared.id == order[0])
                row("2.7 Space / ⌘O / ⌘⇧R act on the focused photo (no pointer over it)", MacDocumentKeys.target?.id == order[0])
                // A text input holding the keys: Tab and the arrows are its, nothing moves.
                let f = UITextField(frame: CGRect(x: 20, y: 20, width: 120, height: 24)); window.addSubview(f); f.becomeFirstResponder(); await settle(0.3)
                let tabWhileTyping = MacDocumentKeys.handle(code: 48, flags: 0), arrowWhileTyping = MacDocumentKeys.handle(code: 124, flags: 0)
                row("2.7 while typing in a field, Tab and → are the field's (not taken, focus stays)", !tabWhileTyping && !arrowWhileTyping
                    && MacAttachmentFocus.shared.id == order[0])
                f.resignFirstResponder(); f.removeFromSuperview(); await settle(0.3)
                // The pointer moving onto another photo takes over from the keyboard.
                let noop = MacDocumentKeys.Actions(quickLook: {}, open: {}, saveCopy: {})
                MacDocumentKeys.hover(order[3], noop, true); await settle(0.3)
                row("2.7 the pointer onto another photo takes over: the keyboard focus clears", MacAttachmentFocus.shared.id == nil && lit().isEmpty)
                MacDocumentKeys.hover(order[3], noop, false)
                // Tab past the last photo lets go (the key passes on, focus clears).
                for _ in 0..<4 { _ = MacDocumentKeys.handle(code: 48, flags: 0) }
                let atLast = MacAttachmentFocus.shared.id == order[3]
                let past = MacDocumentKeys.handle(code: 48, flags: 0); await settle(0.3)
                row("2.7 Tab past the last photo lets go (not taken; focus clears)", atLast && !past && MacAttachmentFocus.shared.id == nil)
                // Settings over the entry: Tab is not the photos'.
                layout.openSettings(); await settle(1.0)
                let tabSettings = MacDocumentKeys.handle(code: 48, flags: 0)
                row("2.7 with Settings open, Tab is not taken", !tabSettings && MacAttachmentFocus.shared.id == nil)
                layout.closeSettings(); await settle(0.8)
                _ = MacDocumentKeys.handle(code: 48, flags: 0); await settle(0.3)
            }
            router.perform(.back); await settle(1.2)
            row("2.7 leaving the entry: nothing registered, no keyboard focus", Set(MacDocumentKeys.readingOrder).isDisjoint(with: photoIDs)
                && MacAttachmentFocus.shared.id == nil && lit().isEmpty,
                "registered \(Set(MacDocumentKeys.readingOrder).intersection(photoIDs).count) · focus \(MacAttachmentFocus.shared.id ?? "none") · lit \(lit().count)")
            await store.deleteNode(id: gid); await settle(0.5)
            try? FileManager.default.removeItem(at: tmp)
        }

        // ── 2.9 — every recording save also writes a copy into the folder picked once; "pick again" when it stops working ──
        // The sandbox grants a folder OUTSIDE the container only through the picker (the lead's 2c-29 steps); here the
        // same bookmark + coordinated-write path writes into a scratch folder in this copy's own Caches
        // (`s2c-recordings`, left for the builder to list), never T's folders.
        do {
            let fm = FileManager.default, rf = RecordingsFolder.shared
            let priorKey = UserDefaults.standard.data(forKey: RecordingsFolder.key)
            rf.forget()
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let dir = caches.appendingPathComponent("s2c-recordings", isDirectory: true)
            try? fm.removeItem(at: dir); try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let probe = fm.temporaryDirectory.appendingPathComponent("perf-20261129-000000-s2c-probe.json")
            try? Data(#"{"version":1,"reason":"s2c probe"}"#.utf8).write(to: probe)
            let none = await rf.copyNow(probe)
            row("2.9 control: no folder picked → nothing copied, no \"pick again\"", none == nil && !rf.needsPick && ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty)
            rf.pick(dir)
            row("2.9 the picked folder is remembered (its name for the panel)", rf.name == "s2c-recordings" && !rf.needsPick, rf.name ?? "nil")
            let c1 = await rf.copyNow(probe), c2 = await rf.copyNow(probe)
            row("2.9 a save's copy lands in the folder; the same name again never overwrites (\" 2\")",
                c1?.lastPathComponent == "perf-20261129-000000-s2c-probe.json" && c2?.lastPathComponent == "perf-20261129-000000-s2c-probe 2.json",
                "\(c1?.lastPathComponent ?? "nil") · \(c2?.lastPathComponent ?? "nil")")
            // The recorder's own save (Save now = reason "panel button") copies too.
            let perfWas = UserDefaults.standard.bool(forKey: PerfRecorder.onKey)
            PerfRecorder.setEnabled(true); await settle(1.2)
            let saved = PerfRecorder.shared.save(reason: "panel button"); await settle(1.5)
            let listed = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            row("2.9 the performance recorder's Save now also writes its copy into the folder", saved.map { listed.contains($0.lastPathComponent) } == true,
                "saved \(saved?.lastPathComponent ?? "nil")")
            PerfRecorder.setEnabled(perfWas)
            // A relaunch reads the bookmark from the preference: a fresh PickedFolder resolves it, no picker.
            let fresh = PickedFolder(key: RecordingsFolder.key).url?.standardizedFileURL.resolvingSymlinksInPath().path
            row("2.9 the remembered folder resolves from the stored bookmark (what a relaunch reads)", fresh == dir.standardizedFileURL.resolvingSymlinksInPath().path, fresh ?? "nil")
            info("2.9 s2c-recordings holds: \(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted())")
            // The folder stops working (deleted): the next save says "pick again".
            let gone = caches.appendingPathComponent("s2c-recordings-gone", isDirectory: true)
            try? fm.createDirectory(at: gone, withIntermediateDirectories: true)
            rf.pick(gone); try? fm.removeItem(at: gone)
            let afterGone = await rf.copyNow(probe)
            rf.refresh()
            row("2.9 the remembered folder deleted → no copy, the panel asks to pick again", afterGone == nil && rf.needsPick)
            rf.forget()
            if let priorKey { UserDefaults.standard.set(priorKey, forKey: RecordingsFolder.key); rf.refresh() }
            try? fm.removeItem(at: probe)
        }

        // ── 2.11 — stills of the Mac-visible cosmetic spots, light and dark (`-S2cStills`; drawn in-process: works locked) ──
        if ProcessInfo.processInfo.arguments.contains("-S2cStills") {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let tag = style == .dark ? "dark" : "light"
                window.overrideUserInterfaceStyle = style; await settle(0.8)
                // Settings › Library scrolled: the back button over the bar's own background, not over content.
                layout.openSettings(.library); await settle(1.5)
                var scrolls: [UIScrollView] = []
                func walk(_ v: UIView) { if let sv = v as? UIScrollView, let f = MacClickEndsFieldEditing.formRect,
                                            f.intersects(sv.convert(sv.bounds, to: window)), sv.contentSize.height > sv.bounds.height { scrolls.append(sv) }
                                         v.subviews.forEach(walk) }
                walk(window)
                if let sv = scrolls.last { sv.setContentOffset(CGPoint(x: 0, y: min(160, sv.contentSize.height - sv.bounds.height)), animated: false) }
                await settle(0.8)
                info("2.11 still settings-scrolled-\(tag): \(RunningOnMac.snapshot("s2c-211-settings-scrolled-\(tag)") ?? "nil")")
                layout.closeSettings(); await settle(0.8)
                // The selection bar: Organize with its capsule beside Tag / Delete.
                router.entryMode = .sampleCanvas; await settle(0.8)
                let sc = CanvasScope.nodeIDs(store.sampleNodeIDs)
                var f2 = store.filterState(for: sc); f2.viewMode = .list; store.setFilterState(f2, for: sc); await settle(1.2)
                selection.enter(scope: sc); await settle(0.6)
                if let first = store.sampleNodeIDs.sorted().first { selection.toggle(first) }
                await settle(0.8)
                info("2.11 still selection-bar-\(tag): \(RunningOnMac.snapshot("s2c-211-selection-bar-\(tag)") ?? "nil")")
                selection.exit(); await settle(0.6)
            }
            window.overrideUserInterfaceStyle = .unspecified
        }

        let checks = rows.filter { !$0.hasPrefix("INFO") }.count
        return "[Sweep2cStep2SelfTest] \(fails == 0 ? "PASS" : "FAIL") \(checks - fails)/\(checks)\n" + rows.joined(separator: "\n")
    }
}
#endif
