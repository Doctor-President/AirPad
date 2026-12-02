#if DEBUG && targetEnvironment(macCatalyst)
import UIKit
import CryptoKit
import AVFoundation
import UniformTypeIdentifiers

/// Sweep 2c · step 3 — `-Sweep2cStep3SelfTest` (Sample Library scratch, `-MacWindowSize 1350x840`): the headless half of
/// 3.1 (attachments leave under their real names), 3.3 (merge items) and 3.4 (the hero), one row per claim, in the
/// running app. The real-event half is `scripts/mac/perf/2c-3<n>.steps` (the lead runs those by day). Rows touch only
/// scratch entries this test makes (ids `s3c-…`, removed at the end) and temp folders in this copy's own container.
@MainActor
enum Sweep2cStep3SelfTest {
    static func run(store: CorpusStore, router: AppRouter, selection: SelectionService) async -> String {
        let t = Rec()
        func info(_ s: String) { t.info(s) }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first
        else { return "[Sweep2cStep3SelfTest] FAIL — no window" }
        info("window \(Int(window.bounds.width))×\(Int(window.bounds.height))")
        let only = ProcessInfo.processInfo.environment["S3C_ONLY"] ?? UserDefaults.standard.string(forKey: "S3cOnly") ?? ""
        func wants(_ part: String) -> Bool { only.isEmpty || only.split(separator: ",").contains(Substring(part)) }

        // Enrichment (Apple Intelligence titles / summaries / the substrate pass) is held for this test's scratch entries
        // (ids `s3c-…`) for the whole test: its storage controls then read only what the test's own actions wrote, and
        // anything else that writes still fails them. (It used to land mid-check ~1 run in 2: folksonomy, embeddings.)
        CorpusStore.debugEnrichmentHoldPrefix = "s3c-"; CorpusStore.debugEnrichmentHeld = 0
        defer { CorpusStore.debugEnrichmentHoldPrefix = nil }
        if wants("31") { await part31(store: store, router: router, window: window, t: t) }
        if wants("33") { await part33(store: store, router: router, window: window, t: t) }
        if wants("34") { await part34(store: store, router: router, window: window, t: t) }
        info("enrichment held for the scratch entries: \(CorpusStore.debugEnrichmentHeld) attempts")

        let rows = t.rows, fails = t.fails
        let head = "[Sweep2cStep3SelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(rows.filter { $0.hasPrefix("PASS") }.count)/\(rows.filter { !$0.hasPrefix("INFO") }.count)"
        return ([head] + rows).joined(separator: "\n")
    }

    /// The rows so far (each part appends to it).
    final class Rec {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func info(_ s: String) { rows.append("INFO \(s)") }
    }
    static func settle(_ s: Double = 0.5) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    // MARK: - Shared helpers

    /// A fingerprint of an entry's folder as stored: every file under `items/` (name + bytes) and `node.json`.
    static func fingerprint(_ folder: URL) -> (items: String, nodeJSON: String, files: Int) {
        let fm = FileManager.default
        let items = folder.appendingPathComponent("items", isDirectory: true)
        var h = SHA256(), n = 0
        for name in ((try? fm.contentsOfDirectory(atPath: items.path)) ?? []).sorted() {
            h.update(data: Data(name.utf8))
            h.update(data: (try? Data(contentsOf: items.appendingPathComponent(name))) ?? Data([0xFF])); n += 1
        }
        let nj = (try? Data(contentsOf: folder.appendingPathComponent("node.json"))) ?? Data()
        func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
        return (hex(h.finalize()), hex(SHA256.hash(data: nj)), n)
    }

    /// Waits until the entry's folder stops changing (extraction, schema migration, the first render's writes).
    static func waitStable(_ folder: URL) async -> (items: String, nodeJSON: String, files: Int) {
        var last = fingerprint(folder)
        for _ in 0..<20 {
            await settle(1.5)
            let now = fingerprint(folder)
            if now.items == last.items && now.nodeJSON == last.nodeJSON { return now }
            last = now
        }
        return last
    }

    /// Which fields of node.json differ (key paths, two levels into `items`) — names the writer when a control fails.
    static func jsonDiff(_ a: Data, _ b: Data) -> String {
        func obj(_ d: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:] }
        let x = obj(a), y = obj(b)
        var out: [String] = []
        for k in Set(x.keys).union(y.keys).sorted() {
            let l = x[k].map { "\($0)" }, r = y[k].map { "\($0)" }
            guard l != r else { continue }
            if k == "items", let li = x[k] as? [[String: Any]], let ri = y[k] as? [[String: Any]], li.count == ri.count {
                for (i, (p, q)) in zip(li, ri).enumerated() {
                    for f in Set(p.keys).union(q.keys).sorted() where p[f].map({ "\($0)" }) != q[f].map({ "\($0)" }) { out.append("items[\(i)].\(f)") }
                }
            } else { out.append(k) }
        }
        return "changed: " + (out.isEmpty ? "(bytes only: key order / formatting)" : out.joined(separator: ", "))
    }

    static func tempDir(_ tag: String) -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("s3c-\(tag)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func jpeg(_ c: UIColor, _ w: CGFloat, _ h: CGFloat, to u: URL) {
        let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .image { ctx in c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        try? img.jpegData(compressionQuality: 0.8)?.write(to: u)
    }

    /// Half a second of silence as AAC in an .m4a (a real file for the voice item).
    static func silence(to u: URL) {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1),
              let file = try? AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050,
                                                                   AVNumberOfChannelsKey: 1]),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 11025) else { return }
        buf.frameLength = 11025
        try? file.write(from: buf)
    }

    // MARK: - 3.1 · attachments leave AirPad under their real names

    static func part31(store: CorpusStore, router: AppRouter, window: UIWindow, t: Rec) async {
        func row(_ n: String, _ ok: Bool, _ d: String = "") { t.row(n, ok, d) }
        func info(_ s: String) { t.info(s) }
        // ── The naming function (pure) ──────────────────────────────────────────────────────────────────────────
        row("3.1 name: “:” and “/” become “ - ”, the banned characters a space", AttachmentName.fileName("Recipe: bread/rye?*", ext: "pdf") == "Recipe - bread - rye.pdf",
            AttachmentName.fileName("Recipe: bread/rye?*", ext: "pdf"))
        row("3.1 name: no leading dot, no trailing dot or space", AttachmentName.fileName(" ..hidden. ", ext: "txt") == "hidden.txt")
        row("3.1 name: line breaks and quotes are spaces, runs collapse", AttachmentName.fileName("a\n\"b\"  <c>", ext: "md") == "a b c.md")
        row("3.1 name: only separators left → the fallback", AttachmentName.fileName("  /  ", ext: "pdf", fallback: "Document") == "Document.pdf")
        let cjk = AttachmentName.fileName(String(repeating: "潮", count: 150), ext: "pdf")
        row("3.1 name: 200 UTF-8 bytes at most, cut at a whole character", cjk.utf8.count <= 204 && cjk.hasSuffix(".pdf")
            && (cjk as NSString).deletingPathExtension.allSatisfy { $0 == "潮" }, "\(cjk.utf8.count) bytes")
        row("3.1 name: a name already ending in its extension keeps it once", AttachmentName.fileName("Report.PDF", ext: "pdf") == "Report.PDF")
        let nfd = "Cafe\u{301}.txt", nfc = "Caf\u{E9}.txt"
        row("3.1 name: NFC (two ways of writing “é” give one name)", AttachmentName.fileName("Cafe\u{301}", ext: "txt") == nfc)
        row("3.1 clash: “Report” and “report”, NFC and NFD, count as the same name → “(2)”",
            AttachmentName.uniqued(["Report.pdf", "report.pdf", nfc, nfd]) == ["Report.pdf", "report (2).pdf", nfc, "Cafe\u{301} (2).txt"],
            "\(AttachmentName.uniqued(["Report.pdf", "report.pdf", nfc, nfd]))")
        row("3.1 clash: never “ 2” (iCloud's conflict copies), “(3)” after “(2)”",
            AttachmentName.uniqued(["a.jpg", "a.jpg", "a.jpg"]) == ["a.jpg", "a (2).jpg", "a (3).jpg"])
        let day = AttachmentName.isoDay(Date())
        row("3.1 dated names read 2026-05-03 in every country", day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, day)
        var voice = NodeItem.audio(file: "items/x.m4a", transcript: "", duration: 1)
        voice.displayName = "Voice 2"
        row("3.1 a voice note's default name (“Voice 2”) is not a name → “Recording <date>”", AttachmentName.base(forVoice: voice) == "Recording \(day)")
        voice.displayName = "Interview"
        row("3.1 … a name the person gave it is kept", AttachmentName.base(forVoice: voice) == "Interview")

        // ── A scratch entry: two documents in one item, a named photo, a nameless photo, a video, a voice note, two links ──
        let fm = FileManager.default
        let nid = "s3c-" + UUID().uuidString.prefix(8)
        await store.addNode(Node(id: nid, createdAt: Date(), updatedAt: Date(), title: "Threeone names", summary: "", tags: []), position: .zero)
        let src = tempDir("src")
        let docA = src.appendingPathComponent("Tide notes: draft?.txt")
        let docB = src.appendingPathComponent("6F9619FF-8B86-D011-B42D-00C04FC964FF.txt")
        try? Data("tide notes, the first document".utf8).write(to: docA)
        try? Data("the second document of the same item".utf8).write(to: docB)
        let docItem = await store.addDocumentEntry(nodeID: nid, sourceURLs: [docA, docB])
        let p1 = src.appendingPathComponent("p1.jpg"), p2 = src.appendingPathComponent("p2.jpg"), v1 = src.appendingPathComponent("v1.mov")
        jpeg(.systemTeal, 400, 300, to: p1); jpeg(.systemOrange, 300, 400, to: p2)
        try? Data((0..<4096).map { UInt8($0 % 251) }).write(to: v1)
        let ph1 = "s3c-ph1-" + UUID().uuidString.prefix(6), ph2 = "s3c-ph2-" + UUID().uuidString.prefix(6), vid = "s3c-vid-" + UUID().uuidString.prefix(6)
        await store.addMediaItems(toNodeID: nid, mediaItems: [
            .init(itemID: ph1, mediaType: .image, sourceURL: p1, fileExtension: "jpg", originalName: "IMG_4012.jpg"),
            .init(itemID: ph2, mediaType: .image, sourceURL: p2, fileExtension: "jpg"),
            .init(itemID: vid, mediaType: .video, sourceURL: v1, fileExtension: "mov"),
        ], description: "", position: .zero)
        let au = src.appendingPathComponent("a.m4a"); silence(to: au)
        let vo = "s3c-vo-" + UUID().uuidString.prefix(6)
        await store.appendItemToNodeWithAudio(nodeID: nid, item: NodeItem.audio(itemID: vo, file: "items/\(vo).m4a", transcript: "", duration: 0.5),
                                              audioURL: au, audioItemID: vo)
        let now = Date()
        var link = NodeItem(id: "s3c-lk-" + UUID().uuidString.prefix(6), type: .link, createdAt: now, url: "https://example.invalid/first")
        link.linkItems = [LinkItem(id: link.id, url: "https://example.invalid/first", capturedAt: now),
                          LinkItem(id: UUID().uuidString, url: "https://example.invalid/second", capturedAt: now)]
        await store.appendItemToNode(nodeID: nid, item: link)

        guard let node = store.nodes.first(where: { $0.id == nid }), let docItem, let docs = node.items.first(where: { $0.id == docItem.id })?.documentItems,
              docs.count == 2, let gallery = node.items.first(where: { $0.type == .imageVideo })?.mediaItems, gallery.count == 3
        else { row("3.1 setup: the scratch entry holds 2 documents, 3 photos/videos, a voice note, 2 links", false); await store.deleteNode(id: nid); return }
        row("3.1 setup: the scratch entry holds 2 documents in one item, 2 photos + a video, a voice note, 2 links", true)
        guard let firstDocURL = await store.documentFileURL(for: docs[0], nodeID: nid) else { row("3.1 setup: stored files resolve", false); return }
        let folder = firstDocURL.deletingLastPathComponent().deletingLastPathComponent()

        // Open it (the UI rows need its views; the first render's own writes settle before the "before" fingerprint).
        router.pendingNodeNavigationID = nid
        let ids = Set(docs.map(\.id) + gallery.map(\.id) + [vo])
        for _ in 0..<40 where !ids.isSubset(of: Set(MacDocumentKeys.readingOrder)) { await settle(0.25) }
        row("3.1 every attachment (documents, photos, the video, the voice note) takes the keys (registered on screen)",
            ids.isSubset(of: Set(MacDocumentKeys.readingOrder)), "\(Set(MacDocumentKeys.readingOrder).intersection(ids).count) of \(ids.count)")
        let before = await waitStable(folder)
        let beforeJSON = (try? Data(contentsOf: folder.appendingPathComponent("node.json"))) ?? Data()
        info("3.1 control: before = \(before.files) files in items/ · items \(before.items.prefix(12)) · node.json \(before.nodeJSON.prefix(12))")

        // The files and the names they must leave under.
        guard let fresh = store.nodes.first(where: { $0.id == nid }) else { return }
        let fDocs = fresh.items.first(where: { $0.id == docItem.id })?.documentItems ?? docs
        var outs: [MacOutFile] = []
        for d in fDocs { if let u = await store.documentFileURL(for: d, nodeID: nid) { outs.append(MacOutFile(id: d.id, kind: .document, stored: u, base: AttachmentName.base(for: d))) } }
        let gParent = fresh.items.first(where: { $0.type == .imageVideo })
        for g in gParent?.mediaItems ?? [] {
            if let u = await store.resolveGalleryItemURL(g, nodeID: nid, fallbackParentItem: gParent) {
                outs.append(MacOutFile(id: g.id, kind: g.mediaType == .video ? .video : .photo, stored: u, base: AttachmentName.base(for: g)))
            }
        }
        if let v = fresh.items.first(where: { $0.id == vo }), let u = await store.itemFileURL(for: v, nodeID: nid) {
            outs.append(MacOutFile(id: vo, kind: .voice, stored: u, base: AttachmentName.base(forVoice: v)))
        }
        let expected: [String: String] = [
            fDocs[0].id: "Tide notes - draft.txt", fDocs[1].id: "TXT \(day).txt",
            ph1: "IMG_4012.jpg", ph2: "Photo \(day).jpg", vid: "Video \(day).mov", vo: "Recording \(day).m4a",
        ]
        row("3.1 the six attachments resolve to their stored files", outs.count == 6, "\(outs.count)")
        for f in outs {
            row("3.1 \(f.kind.rawValue) leaves as “\(expected[f.id] ?? "?")” (stored as <id>.\(f.stored.pathExtension))",
                f.name == expected[f.id] && f.stored.lastPathComponent.hasPrefix(f.id), f.name)
        }

        // ── Save a Copy… (the panel's copy made directly into a scratch folder; the panel itself has its own row) ──
        let dest = tempDir("saved")
        MacAttachmentOut.debugDestination = dest
        for f in outs {
            let saved = await MacAttachmentOut.saveCopy(f).value
            let same = saved.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: f.stored))
            row("3.1 Save a Copy: \(f.kind.rawValue) → “\(saved?.lastPathComponent ?? "nil")”, the same bytes", saved?.lastPathComponent == f.name && same)
        }
        if let photo = outs.first(where: { $0.id == ph2 }) {
            let again = await MacAttachmentOut.saveCopy(photo).value
            row("3.1 Save a Copy twice into one folder → “(2)”", again?.lastPathComponent == "Photo \(day) (2).jpg", again?.lastPathComponent ?? "nil")
        }
        // ⌘⇧R on the attachment the keyboard is on (the key monitor's body; the real keys are 2c-31.steps).
        MacAttachmentFocus.shared.id = nil
        let cmdShift: UInt = (1 << 20) | (1 << 17)
        let tab = MacDocumentKeys.handle(code: 48, flags: 0)
        let focused = MacAttachmentFocus.shared.id
        MacAttachmentOut.debugLastSaved = nil
        let tookR = MacDocumentKeys.handle(code: 15, flags: cmdShift)
        for _ in 0..<20 where MacAttachmentOut.debugLastSaved == nil { await settle(0.2) }
        row("3.1 ⌘⇧R saves a copy of the focused attachment under its real name", tab && tookR && focused != nil
            && MacAttachmentOut.debugLastSaved?.lastPathComponent.hasPrefix((expected[focused ?? ""] as NSString?)?.deletingPathExtension ?? "§") == true,
            "focus \(focused.map { String($0.prefix(10)) } ?? "nil") → \(MacAttachmentOut.debugLastSaved?.lastPathComponent ?? "nil")")

        // "Downloading…": a slow download stands in for a file iCloud evicted (the scratch library is local).
        if let target = outs.first(where: { $0.id == focused }) ?? outs.first {
            MacAttachmentOut.debugSlowDownload = 2.0
            let t = MacAttachmentOut.saveCopy(target)
            await settle(0.7)
            let flagged = MacOutProgress.shared.downloading.contains(target.id)
            let badge = !MacFixupSelfTest.elements(in: window) { _, i in i == "attachmentDownloading-\(target.id)" }.isEmpty
            row("3.1 a file that isn't downloaded yet shows “Downloading…” on the item", flagged && badge, "flag \(flagged) · badge on screen \(badge)")
            _ = await t.value
            await settle(0.4)
            row("3.1 … and the badge goes once the copy is made", !MacOutProgress.shared.downloading.contains(target.id)
                && MacFixupSelfTest.elements(in: window) { _, i in i == "attachmentDownloading-\(target.id)" }.isEmpty)
            MacAttachmentOut.debugSlowDownload = 0
        }
        row("3.1 a local (not iCloud) file needs no download", MacAttachmentOut.isLocal(outs[0].stored))

        // The panel itself: the system Save panel, Downloads first, handed the named copy; Cancel removes the staged copy.
        MacAttachmentOut.debugDestination = nil
        if let photo = outs.first(where: { $0.id == ph1 }) {
            let staged0 = ((try? fm.contentsOfDirectory(atPath: MacAttachmentOut.stagingRoot.path)) ?? []).count
            MacAttachmentOut.saveCopy(photo)
            for _ in 0..<20 where MacAttachmentOut.debugLastPicker?.presentingViewController == nil { await settle(0.25) }
            let picker = MacAttachmentOut.debugLastPicker
            let staged1 = ((try? fm.contentsOfDirectory(atPath: MacAttachmentOut.stagingRoot.path)) ?? []).count
            row("3.1 Save a Copy… opens the system Save panel", picker?.presentingViewController != nil)
            row("3.1 … starting in Downloads", picker?.directoryURL?.standardizedFileURL.path == MacAttachmentOut.downloadsFolder.standardizedFileURL.path,
                picker?.directoryURL?.lastPathComponent ?? "nil")
            row("3.1 … with the named copy staged for it", staged1 == staged0 + 1, "\(staged0) → \(staged1)")
            if let picker {
                picker.delegate?.documentPickerWasCancelled?(picker)
                picker.dismiss(animated: false)
                await settle(0.8)
            }
            let staged2 = ((try? fm.contentsOfDirectory(atPath: MacAttachmentOut.stagingRoot.path)) ?? []).count
            row("3.1 … Cancel: the staged copy is removed, nothing saved", staged2 == staged0, "\(staged2)")
        }

        // ── Drag-out: the item provider a drag carries (the real drag to the Finder is 2c-31.steps) ──
        for f in outs {
            let p = MacAttachmentOut.itemProvider(f)
            let loaded: (String, Data?)? = await withCheckedContinuation { c in
                _ = p.loadFileRepresentation(forTypeIdentifier: f.type.identifier) { u, _ in
                    c.resume(returning: u.map { ($0.lastPathComponent, try? Data(contentsOf: $0)) })
                }
            }
            let same = loaded?.1 == (try? Data(contentsOf: f.stored))
            row("3.1 drag-out: \(f.kind.rawValue) carries “\(f.name)” (\(f.type.identifier)), the file arrives as “\(loaded?.0 ?? "nil")”, the same bytes",
                p.suggestedName == f.name && p.registeredTypeIdentifiers == [f.type.identifier] && loaded?.0 == f.name && same)
        }
        // A drag started in this app and let go inside it imports nothing (MacEntryDrop's guard).
        if let f = outs.first {
            let count0 = store.nodes.first(where: { $0.id == nid })?.items.count
            MacAttachmentOut.noteDragBegan(f)
            MacEntryDrop.perform([MacAttachmentOut.itemProvider(f)], .at(index: .max), nodeID: nid, store: store, undoManager: nil)
            await settle(1.2)
            row("3.1 an attachment dragged out and let go inside the app is not imported again", store.nodes.first(where: { $0.id == nid })?.items.count == count0)
            MacAttachmentOut.outgoingDrag = nil
        }

        // ⌘O's opened copy uses the same name.
        if let photo = outs.first(where: { $0.id == ph2 }), let copy = await MacDocumentActions.makeCopy(of: photo.stored, named: photo.base, ext: "jpg") {
            row("3.1 ⌘O's opened copy has the same name (“Photo <date>.jpg”)", copy.lastPathComponent == "Photo \(day).jpg", copy.lastPathComponent)
            try? fm.removeItem(at: copy.deletingLastPathComponent())
        }

        // ── The export's second document / link (export-sheet.md: "a second document or link may be skipped") ──
        let exp = tempDir("export")
        if let n = store.nodes.first(where: { $0.id == nid }), let md = try? await EntryExporter.save(n, toFolder: exp, store: store),
           let text = try? String(contentsOf: exp.appendingPathComponent(md), encoding: .utf8) {
            let att = ((try? fm.contentsOfDirectory(atPath: exp.appendingPathComponent("attachments").path)) ?? [])
            row("3.1 export: both links of one link item are in the .md", text.contains("example.invalid/first") && text.contains("example.invalid/second"))
            row("3.1 export: both documents of one item are in the .md and copied", text.contains("Tide notes - draft") && text.contains("TXT \(day)")
                && att.filter { $0.hasSuffix(".txt") }.count == 2, "\(att.filter { $0.hasSuffix(".txt") }.count) .txt copied")
        } else {
            row("3.1 export ran", false)
        }

        // ── The control: storage untouched by every action above ──
        let after = fingerprint(folder)
        row("3.1 CONTROL: the entry's items/ folder is byte-identical after every action", after.items == before.items && after.files == before.files,
            "\(before.files) → \(after.files) files")
        row("3.1 CONTROL: node.json is byte-identical after every action", after.nodeJSON == before.nodeJSON,
            after.nodeJSON == before.nodeJSON ? "" : jsonDiff(beforeJSON, (try? Data(contentsOf: folder.appendingPathComponent("node.json"))) ?? Data()))
        // Positive control: the fingerprint does see a one-byte change (on a copy of the folder, never the library).
        let probe = tempDir("probe").appendingPathComponent("entry", isDirectory: true)
        try? fm.copyItem(at: folder, to: probe)
        let p0 = fingerprint(probe)
        if let first = (try? fm.contentsOfDirectory(atPath: probe.appendingPathComponent("items").path))?.sorted().first,
           let h = try? FileHandle(forWritingTo: probe.appendingPathComponent("items").appendingPathComponent(first)) {
            h.seekToEndOfFile(); h.write(Data([0x20])); try? h.close()
        }
        row("3.1 positive control: the fingerprint catches one byte added to one stored file (on a copy)", fingerprint(probe).items != p0.items && p0.items == before.items)

        // Clean up: the scratch entry, the temp folders.
        router.pendingNodeNavigationID = nil
        router.perform(.back)
        await settle(0.8)
        await store.deleteNode(id: nid)
        for d in [src, dest, exp, probe.deletingLastPathComponent()] { try? fm.removeItem(at: d) }
        await settle(0.5)
    }

    static func part33(store: CorpusStore, router: AppRouter, window: UIWindow, t: Rec) async {
        func row(_ n: String, _ ok: Bool, _ d: String = "") { t.row(n, ok, d) }
        func info(_ s: String) { t.info(s) }
        let fm = FileManager.default
        // ── The rule (pure) ──
        let now = Date()
        func gal(_ n: Int) -> NodeItem {
            var i = NodeItem(id: UUID().uuidString, type: .imageVideo, createdAt: now)
            i.mediaItems = (0..<n).map { _ in let g = UUID().uuidString; return GalleryItem(id: g, mediaType: .image, file: "items/\(g).jpg", capturedAt: now) }
            return i
        }
        var legacyLink = NodeItem(id: UUID().uuidString, type: .link, createdAt: now, url: "https://example.invalid/legacy")
        legacyLink.title = "Legacy"
        let note = NodeItem.text(content: "a note"), voice = NodeItem.audio(file: "items/v.m4a", transcript: "", duration: 1)
        row("3.3 rule: a gallery onto a gallery merges", ItemMerge.verdict(gal(1), into: gal(2)) == .merge(.gallery))
        row("3.3 rule: a link item made before multi-link (url only) merges as links", legacyLink.mergeKind == .links)
        if case .refuse(let why) = ItemMerge.verdict(gal(1), into: note) {
            row("3.3 rule: mixed kinds don't merge and say so", why.contains("don't merge"), why)
        } else { row("3.3 rule: mixed kinds don't merge and say so", false) }
        let voice2 = NodeItem.audio(file: "items/v2.m4a", transcript: "", duration: 1)
        if case .refuse(let why) = ItemMerge.verdict(voice, into: voice2) { row("3.3 rule: voice notes don't merge (said so)", why.contains("voice note"), why) }
        else { row("3.3 rule: voice notes don't merge (said so)", false) }
        let g1 = gal(2), g2 = gal(1)
        row("3.3 rule: an item dropped on itself does nothing", ItemMerge.verdict(g1, into: g1) == .same)
        var n0 = Node(id: "s3c-pure", createdAt: now, updatedAt: now, title: "", summary: "", tags: [])
        n0.items = [note, g2, g1, legacyLink]
        n0.foldIndex = 2
        if let m = ItemMerge.merged(n0, source: g2.id, into: g1.id) {
            let t1 = m.items.first { $0.id == g1.id }
            row("3.3 rule: the target keeps its id and gets the source's photos at its end, in order",
                t1?.mediaItems?.map(\.id) == (g1.mediaItems! + g2.mediaItems!).map(\.id) && !m.items.contains { $0.id == g2.id })
            row("3.3 rule: an authored fold above the source moves up by one (as a delete)", m.foldIndex == 1)
        } else { row("3.3 rule: merged() ran", false) }
        var n1 = n0; var l2 = NodeItem(id: UUID().uuidString, type: .link, createdAt: now)
        l2.linkItems = [LinkItem(id: UUID().uuidString, url: "https://example.invalid/two", capturedAt: now)]
        n1.items.append(l2)
        let ml = ItemMerge.merged(n1, source: l2.id, into: legacyLink.id)?.items.first { $0.id == legacyLink.id }
        row("3.3 rule: links onto an older single link keep the old one first (its url stays for 1.0)",
            ml?.linkItems?.map(\.url) == ["https://example.invalid/legacy", "https://example.invalid/two"] && ml?.url == "https://example.invalid/legacy")
        row("3.3 Merge into… lists only the entry's other items of the same kind", ItemMerge.targets(for: g2, in: n0).map(\.id) == [g1.id]
            && ItemMerge.targets(for: voice, in: n0).isEmpty)

        // ── A scratch entry: two galleries, two document items, two link items, two notes, a voice note ──
        let nid = "s3c-" + UUID().uuidString.prefix(8)
        await store.addNode(Node(id: nid, createdAt: now, updatedAt: now, title: "Threethree merge", summary: "", tags: []), position: .zero)
        let src = tempDir("msrc")
        var photoIDs: [String] = []
        for (k, colors) in [[UIColor.systemTeal, .systemPink], [UIColor.systemYellow]].enumerated() {
            var pend: [CorpusStore.PendingMediaItem] = []
            for (i, c) in colors.enumerated() {
                let u = src.appendingPathComponent("g\(k)-\(i).jpg"); jpeg(c, 320, 240, to: u)
                let id = "s3c-m\(k)\(i)-" + UUID().uuidString.prefix(6); photoIDs.append(id)
                pend.append(.init(itemID: id, mediaType: .image, sourceURL: u, fileExtension: "jpg"))
            }
            await store.addMediaItems(toNodeID: nid, mediaItems: pend, description: "", position: .zero)
        }
        for k in 0..<2 {
            let u = src.appendingPathComponent("Doc \(k).txt"); try? Data("document \(k)".utf8).write(to: u)
            _ = await store.addDocumentEntry(nodeID: nid, sourceURLs: [u])
        }
        for k in 0..<2 {
            var l = NodeItem(id: "s3c-l\(k)-" + UUID().uuidString.prefix(6), type: .link, createdAt: now, url: "https://example.invalid/\(k)")
            l.linkItems = [LinkItem(id: l.id, url: "https://example.invalid/\(k)", capturedAt: now)]
            await store.appendItemToNode(nodeID: nid, item: l)
        }
        await store.appendItemToNode(nodeID: nid, item: NodeItem.text(content: "First note of three-three."))
        await store.appendItemToNode(nodeID: nid, item: NodeItem.text(content: "Second note of three-three."))
        let au = src.appendingPathComponent("a.m4a"); silence(to: au)
        let vo = "s3c-vo-" + UUID().uuidString.prefix(6)
        await store.appendItemToNodeWithAudio(nodeID: nid, item: NodeItem.audio(itemID: vo, file: "items/\(vo).m4a", transcript: "", duration: 0.5),
                                              audioURL: au, audioItemID: vo)
        guard let node = store.nodes.first(where: { $0.id == nid }) else { row("3.3 setup", false); return }
        let galleries = node.items.filter { $0.type == .imageVideo }, docItems = node.items.filter { $0.type == .document }
        let links = node.items.filter { $0.type == .link }, notes = node.items.filter { $0.type == .text }
        row("3.3 setup: the scratch entry holds 2 galleries (2 + 1 photos), 2 document items, 2 link items, 2 notes, a voice note",
            galleries.count == 2 && docItems.count == 2 && links.count == 2 && notes.count == 2)
        guard galleries.count == 2, docItems.count == 2, links.count == 2, notes.count == 2,
              let firstPhoto = galleries[0].mediaItems?.first, let fu = await store.resolveGalleryItemURL(firstPhoto, nodeID: nid, fallbackParentItem: galleries[0])
        else { await store.deleteNode(id: nid); return }
        let folder = fu.deletingLastPathComponent().deletingLastPathComponent()
        router.pendingNodeNavigationID = nid
        await settle(3.0)
        let before = await waitStable(folder)
        guard let start = store.nodes.first(where: { $0.id == nid }) else { return }
        let keysBefore = jsonKeys(folder)

        // ── The drag (Mac): the name row's drag, then a drop on an item of the same kind (the real drag is 2c-33.steps) ──
        _ = MacItemDrag.provider(nodeID: nid, itemID: galleries[1].id, name: "Gallery")
        let over = MacItemDrag.verdict(onto: galleries[0], store: store)
        row("3.3 drag: a gallery dragged over the other gallery offers the merge (“\(ItemMergeKind.gallery.mergeLabel)”)", over == .merge(.gallery))
        let overMixed = MacItemDrag.verdict(onto: docItems[0], store: store)
        row("3.3 drag: over documents it says it won't merge", { if case .refuse = overMixed { return true } else { return false } }())
        // The highlight as drawn (forced, as a hovering drag would set it) — stills light + dark.
        MacMergeHighlightDebug.shared.forced = [galleries[0].id: .merge(.gallery)]
        await settle(0.6)
        let lit = !MacFixupSelfTest.elements(in: window) { _, i in i == "entryMergeInto-\(galleries[0].id)" }.isEmpty
        row("3.3 drag: the target lights with the file drop's highlight, labelled for the merge", lit)
        await stills("s3c-33-merge-highlight", window: window)
        MacMergeHighlightDebug.shared.forced = [docItems[0].id: .refuse("x")]
        await settle(0.6)
        row("3.3 drag: mixed kinds draw the refusal frame (“Doesn't merge”)", !MacFixupSelfTest.elements(in: window) { _, i in i == "entryMergeRefused-\(docItems[0].id)" }.isEmpty)
        await stills("s3c-33-merge-refused", window: window)
        MacMergeHighlightDebug.shared.forced = [:]
        // Let go over the gap / the margin: nothing happens.
        let count0 = store.nodes.first(where: { $0.id == nid })?.items.count
        MacEntryDrop.perform([NSItemProvider()], .at(index: 1), nodeID: nid, store: store, undoManager: nil)
        await settle(0.8)
        row("3.3 drag: let go off an item (a gap, the margin) — nothing added, nothing merged", store.nodes.first(where: { $0.id == nid })?.items.count == count0)
        // Drop on the gallery: merged. (The drag is armed again: with no mouse button held, the watchdog clears a drag
        // within ~0.6 s, and the stills above took longer. A real drag holds the button.)
        _ = MacItemDrag.provider(nodeID: nid, itemID: galleries[1].id, name: "Gallery")
        let um = UndoManager()
        MacItemDrag.drop(onto: galleries[0].id, nodeID: nid, store: store, undoManager: um)
        await settle(1.5)
        let afterDrag = store.nodes.first(where: { $0.id == nid })
        let mergedGallery = afterDrag?.items.first { $0.id == galleries[0].id }
        row("3.3 drop: one gallery now, holding all 3 photos in order (target's, then the dropped one's)",
            afterDrag?.items.filter { $0.type == .imageVideo }.count == 1 && mergedGallery?.mediaItems?.map(\.id) == photoIDs,
            "\(mergedGallery?.mediaItems?.count ?? -1) photos")
        row("3.3 drop: the note says what was merged, with Undo", MacDropNote.shared.message?.hasPrefix("Merged 1 photo into") == true && MacDropNote.shared.hasUndo,
            MacDropNote.shared.message ?? "nil")
        let disk = await store.debugReloadFromDisk(id: nid)
        row("3.3 drop: node.json on disk holds the merged gallery", disk?.items.first { $0.id == galleries[0].id }?.mediaItems?.count == 3
            && disk?.items.contains { $0.id == galleries[1].id } == false)
        var resolved = 0
        for g in mergedGallery?.mediaItems ?? [] { if let u = await store.resolveGalleryItemURL(g, nodeID: nid, fallbackParentItem: mergedGallery), fm.fileExists(atPath: u.path) { resolved += 1 } }
        row("3.3 drop: every photo still resolves to its stored file (no file moved)", resolved == 3, "\(resolved)/3")
        let mid = fingerprint(folder)
        row("3.3 CONTROL: items/ is byte-identical after the merge (only node.json changed)", mid.items == before.items && mid.files == before.files && mid.nodeJSON != before.nodeJSON)
        // Undo (the note's) — both galleries back exactly.
        MacDropNote.shared.undo?()
        await settle(1.5)
        let undone = store.nodes.first(where: { $0.id == nid })
        row("3.3 Undo puts both items back exactly as they were, in place", undone?.items == start.items && undone?.foldIndex == start.foldIndex)
        // ⌘Z after the note's Undo: nothing more happens (its registration was taken off, and an undo of a merge whose
        // source is back is a no-op).
        if um.canUndo { um.undo() }
        await settle(1.0)
        row("3.3 … ⌘Z after the note's Undo changes nothing more", store.nodes.first(where: { $0.id == nid })?.items == start.items)

        // ── Merge into… (the menu's action) for documents, links, notes; Undo through ⌘Z ──
        let um2 = UndoManager()
        ItemMergeNote.shared.merge(docItems[1].id, into: docItems[0].id, nodeID: nid, store: store, undoManager: um2); await settle(1.2)
        ItemMergeNote.shared.merge(links[1].id, into: links[0].id, nodeID: nid, store: store, undoManager: um2); await settle(1.2)
        ItemMergeNote.shared.merge(notes[1].id, into: notes[0].id, nodeID: nid, store: store, undoManager: um2); await settle(1.2)
        let m2 = store.nodes.first(where: { $0.id == nid })
        row("3.3 Merge into…: documents → one item with both", m2?.items.first { $0.id == docItems[0].id }?.documentItems?.count == 2
            && m2?.items.filter { $0.type == .document }.count == 1)
        row("3.3 Merge into…: links → one item with both", m2?.items.first { $0.id == links[0].id }?.linkItems?.map(\.url) == ["https://example.invalid/0", "https://example.invalid/1"])
        row("3.3 Merge into…: notes → one note, the second's text after a blank line",
            m2?.items.first { $0.id == notes[0].id }?.content == "First note of three-three.\n\nSecond note of three-three.")
        ItemMergeNote.shared.merge(vo, into: notes[0].id, nodeID: nid, store: store, undoManager: um2); await settle(0.8)
        row("3.3 a voice note onto a note: refused, said so, nothing changed", store.nodes.first(where: { $0.id == nid })?.items.contains { $0.id == vo } == true
            && MacDropNote.shared.message?.contains("doesn't merge") == true && !MacDropNote.shared.hasUndo, MacDropNote.shared.message ?? "nil")
        // The format rule: no key the entry didn't already use (the view-mode keys are the item's own, 1.0 writes them).
        let keysAfter = jsonKeys(folder)
        let newKeys = keysAfter.subtracting(keysBefore).subtracting(["view_mode", "document_view_mode", "link_view_mode"])
        row("3.3 FORMAT RULE: a merged entry's node.json uses no new field", newKeys.isEmpty, newKeys.sorted().joined(separator: ","))
        row("3.3 CONTROL: items/ still byte-identical after three more merges", fingerprint(folder).items == before.items)
        for _ in 0..<3 { if um2.canUndo { um2.undo(); await settle(1.0) } }
        row("3.3 ⌘Z three times: back to the entry as it was", store.nodes.first(where: { $0.id == nid })?.items == start.items)

        router.perform(.back); await settle(0.8)
        await store.deleteNode(id: nid)
        try? fm.removeItem(at: src)
        await settle(0.5)
    }

    /// Every key used anywhere in the entry's node.json (nested), for the format rule.
    static func jsonKeys(_ folder: URL) -> Set<String> {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("node.json")), let o = try? JSONSerialization.jsonObject(with: d) else { return [] }
        var out = Set<String>()
        func walk(_ x: Any) {
            if let m = x as? [String: Any] { for (k, v) in m { out.insert(k); walk(v) } } else if let a = x as? [Any] { a.forEach(walk) }
        }
        walk(o)
        return out
    }

    static func stills(_ name: String, window: UIWindow) async {
        AppearanceApplier.apply(.light); await settle(1.2); RunningOnMac.snapshot("\(name)-light")
        AppearanceApplier.apply(.dark); await settle(1.2); RunningOnMac.snapshot("\(name)-dark")
        AppearanceApplier.apply(AppearanceOverride.current().uiStyle); await settle(0.8)
    }
    static func part34(store: CorpusStore, router: AppRouter, window: UIWindow, t: Rec) async {
        func row(_ n: String, _ ok: Bool, _ d: String = "") { t.row(n, ok, d) }
        func info(_ s: String) { t.info(s) }
        let fm = FileManager.default, d = UserDefaults.standard
        // ── The placement rule (pure): pane 1350 pt, scale 2, band 412 pt (360 + the 52 pt toolbar) ──
        let col = MacHeroPlacement.column(in: 1350)
        let b = MacHeroPlacement.frame(for: .b, pixels: CGSize(width: 4032, height: 3024), scale: 2, width: 1350, band: 412)
        row("3.4 rule B: a 4:3 phone photo keeps its aspect at the band's height, centred on the document column",
            b.height == 412 && abs(b.width / b.height - 4.0 / 3.0) < 0.01 && abs(b.midX - col.centre) <= 1, "\(b)")
        let c = MacHeroPlacement.frame(for: .c, pixels: CGSize(width: 4032, height: 3024), scale: 2, width: 1350, band: 412)
        row("3.4 rule C: the same photo starts at the document's left edge (the title's)", c.minX == col.textLeft && c.size == b.size, "x \(c.minX) · text \(col.textLeft)")
        let small = MacHeroPlacement.frame(for: .b, pixels: CGSize(width: 300, height: 200), scale: 2, width: 1350, band: 412)
        row("3.4 rule: never above its pixel resolution (300 × 200 px at 2× → 150 × 100 pt)", small.size == CGSize(width: 150, height: 100), "\(small.size)")
        let pano = MacHeroPlacement.frame(for: .b, pixels: CGSize(width: 6000, height: 1000), scale: 2, width: 1350, band: 412)
        row("3.4 rule: a panorama wider than the pane shrinks to the pane's width (never strip-cropped, never full-bleed taller)",
            pano.width == 1350 && pano.height == 225, "\(pano.size)")
        let panoC = MacHeroPlacement.frame(for: .c, pixels: CGSize(width: 6000, height: 1000), scale: 2, width: 1350, band: 412)
        row("3.4 rule C: … from the text's edge it fits the room right of it", panoC.maxX <= 1350 && panoC.minX == col.textLeft, "\(panoC)")
        row("5 default placement is Blur (T's ruling, 12-01 evening)", d.string(forKey: MacHeroPlacement.key) == nil ? MacHeroPlacement.current == .blur : true,
            d.string(forKey: MacHeroPlacement.key).map { "switch set to \($0) in this copy" } ?? "unset")
        let bl = MacHeroPlacement.frame(for: .blur, pixels: CGSize(width: 4032, height: 3024), scale: 2, width: 1350, band: 412)
        row("5 rule Blur: the sharp photo is placed as B (own aspect, band height, centred on the column)", bl == b, "\(bl)")
        let blSmall = MacHeroPlacement.frame(for: .blur, pixels: CGSize(width: 300, height: 200), scale: 2, width: 1350, band: 412)
        row("5 rule Blur: never above its pixel resolution (150 × 100 pt)", blSmall.size == CGSize(width: 150, height: 100), "\(blSmall.size)")

        // ── Live: an entry with a photo hero, one with a small one, one without (today's blob) ──
        let src = tempDir("hero")
        func pattern(_ w: CGFloat, _ h: CGFloat, to u: URL) {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { ctx in
                let cols: [UIColor] = [UIColor(red: 0.11, green: 0.35, blue: 0.76, alpha: 1), UIColor(red: 0.91, green: 0.51, blue: 0.04, alpha: 1),
                                       UIColor(red: 0, green: 0.75, blue: 1, alpha: 1)]
                for i in 0..<12 { cols[i % 3].setFill(); ctx.fill(CGRect(x: CGFloat(i) * w / 12, y: 0, width: w / 12 + 1, height: h)) }
                UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: h * 0.45, width: w, height: h * 0.1))
            }
            try? img.jpegData(compressionQuality: 0.85)?.write(to: u)
        }
        // 2c follow-ups · 5 — a photo-like synthetic picture (sky, sun, hills, a fine grid to judge sharpness) for the Blur stills.
        func scenery(_ w: CGFloat, _ h: CGFloat, to u: URL) {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { ctx in
                let cg = ctx.cgContext, space = CGColorSpaceCreateDeviceRGB()
                let sky = CGGradient(colorsSpace: space, colors: [UIColor(red: 0.13, green: 0.32, blue: 0.62, alpha: 1).cgColor,
                                                                  UIColor(red: 0.96, green: 0.62, blue: 0.38, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
                cg.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: h * 0.62), options: [.drawsAfterEndLocation])
                UIColor(red: 1, green: 0.86, blue: 0.42, alpha: 1).setFill()
                cg.fillEllipse(in: CGRect(x: w * 0.62, y: h * 0.22, width: min(w, h) * 0.22, height: min(w, h) * 0.22))
                for (i, c) in [UIColor(red: 0.18, green: 0.42, blue: 0.27, alpha: 1), UIColor(red: 0.10, green: 0.28, blue: 0.20, alpha: 1)].enumerated() {
                    let p = UIBezierPath(); let base = h * (0.58 + 0.1 * CGFloat(i))
                    p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: 0, y: base))
                    for k in 0...8 { p.addLine(to: CGPoint(x: w * CGFloat(k) / 8, y: base - h * 0.08 * sin(CGFloat(k + i * 3) * 0.9))) }
                    p.addLine(to: CGPoint(x: w, y: h)); p.close(); c.setFill(); p.fill()
                }
                UIColor(white: 1, alpha: 0.55).setStroke(); cg.setLineWidth(max(1, w / 800))
                let step = max(w, h) / 24
                for k in 0...24 { let x = CGFloat(k) * step; cg.move(to: CGPoint(x: x, y: h * 0.8)); cg.addLine(to: CGPoint(x: x, y: h)) }
                cg.strokePath()
            }
            try? img.jpegData(compressionQuality: 0.88)?.write(to: u)
        }
        func heroEntry(_ title: String, _ w: CGFloat, _ h: CGFloat, photo: Bool = false) async -> String {
            let nid = "s3c-" + UUID().uuidString.prefix(8)
            await store.addNode(Node(id: nid, createdAt: Date(), updatedAt: Date(), title: title, summary: "A synthetic entry for the hero stills.", tags: []), position: .zero)
            let u = src.appendingPathComponent("\(nid).jpg")
            if photo { scenery(w, h, to: u) } else { pattern(w, h, to: u) }
            let gid = "s3c-hero-" + UUID().uuidString.prefix(6)
            await store.addMediaItems(toNodeID: nid, mediaItems: [.init(itemID: gid, mediaType: .image, sourceURL: u, fileExtension: "jpg")], description: "", position: .zero)
            await store.setCoverImage(relativePath: "items/\(gid).jpg", nodeID: nid)
            return nid
        }
        func frameOf(_ id: String) -> CGRect? {
            (MacFixupSelfTest.elements(in: window) { _, i in i == id }.first as? NSObject).map { ($0.value(forKey: "accessibilityFrame") as? CGRect) ?? .zero }
        }
        let big = await heroEntry("Threefour photo hero", 1600, 1200)
        let low = await heroEntry("Threefour small hero", 300, 200)
        let blob = "s3c-" + UUID().uuidString.prefix(8)
        await store.addNode(Node(id: blob, createdAt: Date(), updatedAt: Date(), title: "Threefour blob hero", summary: "No photo: today's gradient.", tags: []), position: .zero)
        await store.appendItemToNode(nodeID: blob, item: NodeItem.text(content: "A note under the blob hero."))
        let placeWas = d.object(forKey: MacHeroPlacement.key)
        let scale = window.screen.scale
        // ── 2c follow-ups · 5 — Blur: the sharp photo centred over its blurred copy; the blur drawn once per open ──
        let land = await heroEntry("Blur hero landscape", 1600, 1200, photo: true)
        let port = await heroEntry("Blur hero portrait", 1200, 1600, photo: true)
        let tiny = await heroEntry("Blur hero small", 300, 200, photo: true)
        let ww = Int(window.bounds.width)
        info("5 window \(ww)×\(Int(window.bounds.height)) pt at \(Int(scale))×")
        d.set(MacHeroPlacement.blur.rawValue, forKey: MacHeroPlacement.key)
        func openBlur(_ id: String) async {
            router.pendingNodeNavigationID = id
            for _ in 0..<24 where frameOf("macHeroPhoto") == nil || frameOf("macHeroBackdrop") == nil { await settle(0.25) }
            await settle(1.0)
        }
        let r0 = MacHeroBlur.renders, h0 = MacHeroBlur.hits
        await openBlur(land)
        if let pane = frameOf("macHero-blur"), let ph = frameOf("macHeroPhoto"), let bd = frameOf("macHeroBackdrop") {
            let colL = MacHeroPlacement.column(in: pane.width)
            row("5 Blur landscape: the sharp photo at its own aspect, centred on the column",
                abs(ph.width / ph.height - 4.0 / 3.0) < 0.02 && abs((ph.midX - pane.minX) - colL.centre) <= 2,
                "pane \(Int(pane.width)) · photo \(Int(ph.minX - pane.minX))…\(Int(ph.maxX - pane.minX)) × \(Int(ph.height))")
            row("5 Blur landscape: no larger than its pixels (1600 × 1200 px at \(Int(scale))×)", ph.width <= 1600 / scale + 1 && ph.height <= 1200 / scale + 1)
            row("5 Blur landscape: the backdrop spans the pane's width at the photo's height, behind it",
                abs(bd.minX - pane.minX) <= 1 && abs(bd.width - pane.width) <= 1 && abs(bd.height - ph.height) <= 1 && abs(bd.maxY - ph.maxY) <= 1,
                "backdrop \(Int(bd.minX - pane.minX))…\(Int(bd.maxX - pane.minX)) × \(Int(bd.height)) · photo h \(Int(ph.height))")
        } else { row("5 Blur landscape: photo and backdrop on screen", false) }
        row("5 Blur: one blur drawn for the open (renders +1, hits +0)", MacHeroBlur.renders - r0 == 1 && MacHeroBlur.hits - h0 == 0,
            "renders +\(MacHeroBlur.renders - r0) · hits +\(MacHeroBlur.hits - h0) · \(String(format: "%.1f", MacHeroBlur.lastMs)) ms")
        info("5 blur cost (landscape, this open): \(String(format: "%.1f", MacHeroBlur.lastMs)) ms off the main thread")
        // Scroll the entry down and back (its scroll view: the tallest vertical one in the window).
        func scrollViews(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
        if let sv = scrollViews(window).filter({ $0.contentSize.height > $0.bounds.height + 40 && $0.bounds.width > 600 })
            .max(by: { $0.contentSize.height < $1.contentSize.height }) {
            for y in stride(from: 0, through: min(500, sv.contentSize.height - sv.bounds.height), by: 50) { sv.setContentOffset(CGPoint(x: 0, y: y), animated: false); await settle(0.05) }
            await settle(0.4); sv.setContentOffset(.zero, animated: false); await settle(0.6)
            info("5 scrolled the entry \(Int(min(500, sv.contentSize.height - sv.bounds.height))) pt down and back")
        } else { info("5 no scrollable entry view found (the entry fits)") }
        row("5 Blur: a scroll draws no blur", MacHeroBlur.renders - r0 == 1, "renders +\(MacHeroBlur.renders - r0)")
        await stills("s3c-5-blur-landscape-\(ww)", window: window)
        row("5 Blur: light / dark stills draw no blur", MacHeroBlur.renders - r0 == 1, "renders +\(MacHeroBlur.renders - r0)")
        router.perform(.back); await settle(1.0)
        await openBlur(land)
        row("5 Blur: reopening the entry is a cache hit (renders still +1, hits +1)", MacHeroBlur.renders - r0 == 1 && MacHeroBlur.hits - h0 == 1,
            "renders +\(MacHeroBlur.renders - r0) · hits +\(MacHeroBlur.hits - h0)")
        router.perform(.back); await settle(1.0)
        await openBlur(port)
        if let pane = frameOf("macHero-blur"), let ph = frameOf("macHeroPhoto"), let bd = frameOf("macHeroBackdrop") {
            let colL = MacHeroPlacement.column(in: pane.width)
            row("5 Blur portrait: own aspect (3:4), centred, backdrop the pane's width at the photo's height",
                abs(ph.width / ph.height - 3.0 / 4.0) < 0.02 && abs((ph.midX - pane.minX) - colL.centre) <= 2
                && abs(bd.width - pane.width) <= 1 && abs(bd.height - ph.height) <= 1,
                "photo \(Int(ph.width)) × \(Int(ph.height)) · backdrop \(Int(bd.width)) × \(Int(bd.height))")
        } else { row("5 Blur portrait: photo and backdrop on screen", false) }
        info("5 blur cost (portrait): \(String(format: "%.1f", MacHeroBlur.lastMs)) ms")
        await stills("s3c-5-blur-portrait-\(ww)", window: window)
        router.perform(.back); await settle(1.0)
        await openBlur(tiny)
        if let pane = frameOf("macHero-blur"), let ph = frameOf("macHeroPhoto"), let bd = frameOf("macHeroBackdrop") {
            row("5 Blur small: 300 × 200 px shown no larger than its pixels, centred; the backdrop fills the band (pane's width)",
                ph.width <= 300 / scale + 1 && ph.height <= 200 / scale + 1 && abs(bd.width - pane.width) <= 1 && bd.height >= ph.height
                && abs(bd.maxY - ph.maxY) <= 1,
                "photo \(Int(ph.width)) × \(Int(ph.height)) · backdrop \(Int(bd.width)) × \(Int(bd.height))")
        } else { row("5 Blur small: photo and backdrop on screen", false) }
        info("5 blur cost (small): \(String(format: "%.1f", MacHeroBlur.lastMs)) ms")
        await stills("s3c-5-blur-small-\(ww)", window: window)
        router.perform(.back); await settle(1.0)
        row("5 Blur: three entries opened four times → three blurs drawn, one cache hit", MacHeroBlur.renders - r0 == 3 && MacHeroBlur.hits - h0 == 1,
            "renders +\(MacHeroBlur.renders - r0) · hits +\(MacHeroBlur.hits - h0)")
        for place in [MacHeroPlacement.b, .c] {
            d.set(place.rawValue, forKey: MacHeroPlacement.key)
            router.pendingNodeNavigationID = big
            for _ in 0..<24 where frameOf("macHeroPhoto") == nil { await settle(0.25) }
            await settle(1.0)
            if let pane = frameOf("macHero-\(place.rawValue)"), let ph = frameOf("macHeroPhoto") {
                let colL = MacHeroPlacement.column(in: pane.width)
                let aspectOK = abs(ph.width / ph.height - 4.0 / 3.0) < 0.02
                let placed = place == .b ? abs((ph.midX - pane.minX) - colL.centre) <= 2 : abs((ph.minX - pane.minX) - colL.textLeft) <= 2
                row("3.4 \(place.rawValue.uppercased()): the photo hero is drawn at its own aspect, \(place == .b ? "centred on the column" : "from the text's edge")",
                    aspectOK && placed, "pane \(Int(pane.width)) · photo \(Int(ph.minX - pane.minX))…\(Int(ph.maxX - pane.minX)) × \(Int(ph.height))")
                row("3.4 \(place.rawValue.uppercased()): not full width", ph.width < pane.width - 100)
                row("5 \(place.rawValue.uppercased()): no blurred backdrop", frameOf("macHeroBackdrop") == nil)
            } else {
                row("3.4 \(place.rawValue.uppercased()): the photo hero is on screen", false)
            }
            await stills("s3c-34-hero-\(place.rawValue)", window: window)
            router.perform(.back); await settle(1.0)
        }
        d.set(MacHeroPlacement.b.rawValue, forKey: MacHeroPlacement.key)
        router.pendingNodeNavigationID = low
        for _ in 0..<24 where frameOf("macHeroPhoto") == nil { await settle(0.25) }
        await settle(1.0)
        if let ph = frameOf("macHeroPhoto") {
            row("3.4 a 300 × 200 px photo is shown no larger than its pixels (\(Int(300 / scale)) × \(Int(200 / scale)) pt at \(Int(scale))×)",
                ph.width <= 300 / scale + 1 && ph.height <= 200 / scale + 1, "\(Int(ph.width)) × \(Int(ph.height))")
        } else { row("3.4 the small photo hero is on screen", false) }
        await stills("s3c-34-hero-small", window: window)
        router.perform(.back); await settle(1.0)
        router.pendingNodeNavigationID = blob
        for _ in 0..<24 where frameOf("macHeroBlobCentred") == nil { await settle(0.25) }
        await settle(1.2)
        let goodFlowOn = GoodFlowSettings.available && GoodFlowSettings.shared.lookOn
        if goodFlowOn {
            info("3.4 the Good Flow look is on in this copy: the blob entry shows Good Flow's own (untouched) detail image")
        } else if let pane = frameOf("macHeroBlobCentred") {
            // The box is centred in the pane by construction (`.frame(width:)` centres it); the still shows the colour.
            row("3.4 today's-look blob hero: the centred hero is the one drawn (not the old left-anchored one)", pane.width > 0
                && frameOf("macHeroLeft") == nil, "pane \(Int(pane.width))")
        } else { row("3.4 the centred blob hero is on screen", false) }
        await stills("s3c-34-hero-blob", window: window)
        router.perform(.back); await settle(1.0)
        if let placeWas { d.set(placeWas, forKey: MacHeroPlacement.key) } else { d.removeObject(forKey: MacHeroPlacement.key) }
        for id in [big, low, blob, land, port, tiny] { await store.deleteNode(id: id) }
        try? fm.removeItem(at: src)
        await settle(0.5)
    }
}
#endif
