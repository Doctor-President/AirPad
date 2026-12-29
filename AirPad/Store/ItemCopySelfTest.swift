#if DEBUG
import UIKit
import UniformTypeIdentifiers

/// Amend 12-28j — `-ItemCopySelfTest` (Sample Library scratch, `-SampleSeedDemo`): an item copied from one entry and
/// pasted into another arrives as the same item. Two synthetic entries (ids `icp-…`, removed at the end) hold one item
/// of each kind with real files; each is copied by every path that runs headlessly — ••• → Copy then the paste box
/// (the real pasteboard write, `ClipboardContentRouter`, `pasteCopiedItem`), ••• → Duplicate, and the fallback when
/// the copied item is gone — and its kind, name and content (every file present in the destination's folder, same
/// bytes) are checked. The control replays 4646f53f's Copy (a string: the internal file name) through today's paste
/// box: a note titled `<UUID>.jpg` — T's fault — which then feeds the repair rows (offer → taken → an image again).
@MainActor
enum ItemCopySelfTest {
    static func run(store: CorpusStore) async -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        func info(_ s: String) { rows.append("INFO \(s)") }
        CorpusStore.debugEnrichmentHoldPrefix = "icp-"
        defer { CorpusStore.debugEnrichmentHoldPrefix = nil }

        let run = UUID().uuidString.prefix(8)
        let src = "icp-src-\(run)", dst = "icp-dst-\(run)"
        let now = Date()
        await store.addNode(Node(id: src, createdAt: now, updatedAt: now, title: "Copy source", summary: "", tags: []), position: .zero)
        await store.addNode(Node(id: dst, createdAt: now, updatedAt: now, title: "Copy destination", summary: "", tags: []), position: .zero)
        guard let srcItems = await URLFolder(store, src, "items"), await URLFolder(store, dst, "items") != nil else {
            await cleanup(store, [src, dst]); return "[ItemCopySelfTest] FAIL — no library folder"
        }
        try? FileManager.default.createDirectory(at: srcItems, withIntermediateDirectories: true)
        func put(_ name: String, _ data: Data) { try? data.write(to: srcItems.appendingPathComponent(name), options: .atomic) }
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16)).jpegData(withCompressionQuality: 0.8) { c in
            UIColor(red: 0x1B / 255.0, green: 0x59 / 255.0, blue: 0xC2 / 255.0, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).pdfData { c in c.beginPage() }

        // One item of each kind (with its files).
        var items: [NodeItem] = []
        let imgID = UUID().uuidString
        put("\(imgID).jpg", jpeg)
        var image = NodeItem(id: imgID, type: .imageVideo, createdAt: now)
        image.displayName = "Image"; image.isExpanded = false; image.file = "items/\(imgID).jpg"
        image.mediaItems = [GalleryItem(id: imgID, mediaType: .image, file: "items/\(imgID).jpg", aspectRatio: 1.5, capturedAt: now)]
        items.append(image)
        var gallery = NodeItem(id: UUID().uuidString, type: .imageVideo, createdAt: now)
        gallery.displayName = "Harbour walk"
        gallery.mediaItems = (0..<3).map { _ in
            let g = UUID().uuidString; put("\(g).jpg", jpeg)
            return GalleryItem(id: g, mediaType: .image, file: "items/\(g).jpg", aspectRatio: 1.5, capturedAt: now)
        }
        gallery.file = gallery.mediaItems?.first?.file; gallery.viewMode = .carousel
        items.append(gallery)
        let vidID = UUID().uuidString
        put("\(vidID).mov", Data((0..<4096).map { UInt8($0 % 251) }))
        var video = NodeItem(id: vidID, type: .imageVideo, createdAt: now)
        video.mediaItems = [GalleryItem(id: vidID, mediaType: .video, file: "items/\(vidID).mov", aspectRatio: 1.78, capturedAt: now)]
        video.file = "items/\(vidID).mov"
        items.append(video)
        var docs = NodeItem(id: UUID().uuidString, type: .document, createdAt: now)
        docs.documentItems = (0..<2).map { i in
            let d = UUID().uuidString; put("\(d).pdf", pdf); put("\(d).thumb.jpg", jpeg)
            return DocumentItem(id: d, filePath: "items/\(d).pdf", fileName: "Tide log \(i + 1).pdf", fileType: "pdf", documentTitle: nil,
                                extractedText: "Low water 06:12", thumbnailFile: "items/\(d).thumb.jpg", pageCount: 1, wordCount: 3, capturedAt: now)
        }
        items.append(docs)
        let docID = UUID().uuidString
        put("\(docID).pdf", pdf)
        var doc = NodeItem(id: UUID().uuidString, type: .document, createdAt: now)
        doc.documentItems = [DocumentItem(id: docID, filePath: "items/\(docID).pdf", fileName: "Survey.pdf", fileType: "pdf", documentTitle: nil,
                                          extractedText: nil, thumbnailFile: nil, pageCount: 1, wordCount: nil, capturedAt: now)]
        items.append(doc)
        let linkID = UUID().uuidString
        put("\(linkID).og.jpg", jpeg)
        var link = NodeItem(id: UUID().uuidString, type: .link, createdAt: now)
        var li = LinkItem(id: linkID, url: "https://example.com/tides", title: "How spring tides work", siteName: "example.com", capturedAt: now)
        li.imageFile = "items/\(linkID).og.jpg"
        link.linkItems = [li]; link.url = li.url
        items.append(link)
        let audID = UUID().uuidString
        put("\(audID).m4a", Data((0..<2048).map { UInt8($0 % 199) }))
        var voice = NodeItem.audio(itemID: audID, file: "items/\(audID).m4a", transcript: "Check the north wall at low tide.", duration: 4)
        voice.displayName = "Voice"
        items.append(voice)
        var note = NodeItem(id: UUID().uuidString, type: .text, createdAt: now)
        note.content = "Packing\n\n- [ ] boots\n- [x] tide table"
        items.append(note)
        let inlID = UUID().uuidString
        put("\(inlID).jpg", jpeg)
        var inline = NodeItem(id: inlID, type: .imageVideo, createdAt: now)
        inline.mediaItems = [GalleryItem(id: inlID, mediaType: .image, file: "items/\(inlID).jpg", aspectRatio: 1.5, capturedAt: now)]
        inline.file = "items/\(inlID).jpg"
        var noteWithPicture = NodeItem(id: UUID().uuidString, type: .text, createdAt: now)
        noteWithPicture.content = "Slipway\n\n\(MarkdownCodec.imageTokenPrefix)\(inlID))\n\nSilt rising."
        noteWithPicture.displayName = "Slipway"
        items.append(noteWithPicture)
        let legID = UUID().uuidString
        put("\(legID).jpg", jpeg)
        var legacy = NodeItem(id: legID, type: .image, createdAt: now)
        legacy.file = "items/\(legID).jpg"; legacy.displayName = "Old photo"
        items.append(legacy)
        await store.mutateNode(id: src) { n in n.items = items + [inline] }
        info("source entry: \(store.nodes.contains { $0.id == src } ? "present" : "absent"), \(store.nodes.first { $0.id == src }?.items.count ?? -1) items; destination \(store.nodes.contains { $0.id == dst } ? "present" : "absent"); \(store.nodes.count) entries")

        func label(_ i: NodeItem) -> String {
            switch i.type {
            case .imageVideo: return (i.mediaItems?.count ?? 0) >= 2 ? "gallery" : i.mediaItems?.first?.mediaType == .video ? "video" : "image"
            case .document: return (i.documentItems?.count ?? 0) >= 2 ? "documents" : "document"
            case .text: return i.content?.contains(MarkdownCodec.imageTokenPrefix) == true ? "note+picture" : "note"
            case .image: return "legacy image"
            default: return i.type.rawValue
            }
        }
        /// Every file `item` points to, entry-relative.
        func paths(_ i: NodeItem) -> [String] {
            ([i.file, i.ogImageFile] + (i.mediaItems ?? []).map { Optional($0.file) }
             + (i.documentItems ?? []).flatMap { [Optional($0.filePath), $0.thumbnailFile] }
             + (i.linkItems ?? []).flatMap { [$0.imageFile, $0.faviconFile] }).compactMap { $0 }
        }
        func bytes(_ node: String, _ path: String) async -> Data? {
            guard let u = await store.entryFileURL(nodeID: node, relativePath: path) else { return nil }
            return try? Data(contentsOf: u)
        }
        /// The copy is the same item: kind, name, parts, words; fresh ids; each file in `toNode`'s folder, same bytes.
        func same(_ a: NodeItem, _ b: NodeItem, toNode: String, name: String?) async -> String? {
            if a.type != b.type { return "kind \(b.type.rawValue) ≠ \(a.type.rawValue)" }
            if b.displayName != name { return "name \(b.displayName ?? "nil") ≠ \(name ?? "nil")" }
            if a.id == b.id { return "same id" }
            if (a.mediaItems?.count, a.documentItems?.count, a.linkItems?.count) != (b.mediaItems?.count, b.documentItems?.count, b.linkItems?.count) {
                return "parts differ"
            }
            if a.mediaItems?.map(\.mediaType) != b.mediaItems?.map(\.mediaType) { return "media kinds differ" }
            if a.transcript != b.transcript || a.url != b.url || a.linkItems?.map(\.url) != b.linkItems?.map(\.url)
                || a.documentItems?.map(\.fileName) != b.documentItems?.map(\.fileName) || a.isExpanded != b.isExpanded { return "fields differ" }
            if a.type == .text, !a.content!.contains(MarkdownCodec.imageTokenPrefix), a.content != b.content { return "words differ" }
            let pa = paths(a), pb = paths(b)
            if pa.count != pb.count { return "file count \(pb.count) ≠ \(pa.count)" }
            for (x, y) in zip(pa, pb) {
                if x == y && toNode == src { return "shares the original's file \(y)" }
                guard let d0 = await bytes(src, x), let d1 = await bytes(toNode, y) else { return "file \(y) missing in the destination" }
                if d0 != d1 { return "file \(y) bytes differ" }
            }
            return nil
        }

        // 1. ••• → Copy, then the paste box (each kind).
        for item in items {
            let pb = UIPasteboard.withUniqueName()
            defer { UIPasteboard.remove(withName: pb.name) }
            let rep = await ItemCopyPasteboard.publicRepresentation(for: item, nodeID: src, text: item.content ?? "", store: store)
            ItemCopyPasteboard.write(item, nodeID: src, publicRepresentation: rep, to: pb)
            let kind = ClipboardContentRouter.detectKind(pb)
            let labelText = PastePadView.labelText(for: kind)
            guard case .item(let ref) = ClipboardContentRouter.classify(pb) else {
                row("paste \(label(item)): the paste box reads the copied item", false, "label \(labelText)"); continue
            }
            let before = store.nodes.first { $0.id == dst }?.items.count ?? 0
            guard let copy = await store.pasteCopiedItem(ref, into: dst) else { row("paste \(label(item))", false, "no copy"); continue }
            let after = store.nodes.first { $0.id == dst }?.items.count ?? 0
            var problem = await same(item, copy, toNode: dst, name: item.displayName)
            if store.nodes.first(where: { $0.id == dst })?.items.last?.id != copy.id { problem = problem ?? "not at the end" }
            if item.type == .text, item.content!.contains(MarkdownCodec.imageTokenPrefix) {
                // The inline picture came along and the note's token names the copy.
                let ids = MarkdownCodec.referencedImageItemIDs(in: copy.content ?? "")
                let child = ids.first.flatMap { id in store.nodes.first { $0.id == dst }?.items.first { $0.id == id } }
                if ids.first == inlID || child == nil { problem = problem ?? "inline picture not copied" }
                else if let c = child, let p = await same(inline, c, toNode: dst, name: inline.displayName) { problem = problem ?? "inline: \(p)" }
                if after != before + 2 { problem = problem ?? "added \(after - before) items" }
            } else if after != before + 1 { problem = problem ?? "added \(after - before) items" }
            row("paste \(label(item)): same kind, name, content, files in the new entry", problem == nil,
                problem ?? "label “\(labelText)”, \(paths(copy).count) file(s)")
        }

        // 2. ••• → Duplicate (same entry, " copy").
        for item in items where ([.imageVideo, .document, .link, .audio] as [NodeItemType]).contains(item.type) {
            await store.duplicateEntry(itemID: item.id, nodeID: src)
            let list = store.nodes.first { $0.id == src }?.items ?? []
            guard let i = list.firstIndex(where: { $0.id == item.id }), i + 1 < list.count else { row("duplicate \(label(item))", false, "none"); continue }
            let problem = await same(item, list[i + 1], toNode: src, name: item.displayName.map { "\($0) copy" })
            row("duplicate \(label(item)): same kind + content, own files", problem == nil, problem ?? "")
        }

        // 3. The copied item is gone: the paste box pastes what it carries for other apps (never an internal name).
        do {
            let pb = UIPasteboard.withUniqueName()
            defer { UIPasteboard.remove(withName: pb.name) }
            let rep = await ItemCopyPasteboard.publicRepresentation(for: image, nodeID: src, text: "Image", store: store)
            var ghost = NodeItem(id: UUID().uuidString, type: .imageVideo, createdAt: now)
            ghost.mediaItems = image.mediaItems
            ItemCopyPasteboard.write(ghost, nodeID: src, publicRepresentation: rep, to: pb)
            if case .item(let ref) = ClipboardContentRouter.classify(pb) {
                let none = await store.pasteCopiedItem(ref, into: dst)
                let rest = ClipboardContentRouter.classify(pb, ignoringItemCopies: true)
                let isImage: Bool = { if case .image = rest { return true }; return false }()
                row("gone: no item copy; the fallback is the picture", none == nil && isImage, "fallback \(rest)")
            } else { row("gone: reads as an item", false) }
            let chatsItem = NodeItem(id: UUID().uuidString, type: .chats, createdAt: now)
            row("chats / rating / field are not copied as items",
                !ItemCopyPasteboard.copiesAsItem(chatsItem) && !ItemCopyPasteboard.copiesAsItem(NodeItem(id: "r", type: .rating, createdAt: now)))
        }

        // 4. CONTROL — 4646f53f's Copy of an image: `UIPasteboard.general.string = <its file's last path component>`.
        //    Through today's paste box (unchanged for text) it is a note whose whole text — its title — is that name.
        let oldString = image.mediaItems!.first!.file.components(separatedBy: "/").last!
        let pbOld = UIPasteboard.withUniqueName()
        pbOld.string = oldString
        let oldContent = ClipboardContentRouter.classify(pbOld)
        UIPasteboard.remove(withName: pbOld.name)
        var broken: NodeItem?
        if case .text(let t) = oldContent {
            // NodeDetailView.handlePastedText (no empty note in the destination): a new note with the text.
            let n = NodeItem(id: UUID().uuidString, type: .text, createdAt: now, content: t, displayName: nil, isExpanded: true, updatedAt: now)
            await store.appendItemToNode(nodeID: dst, item: n)
            broken = n
        }
        row("CONTROL 4646f53f Copy→paste of an image: same kind (expected FAIL on the old path)",
            broken == nil, broken.map { "a \($0.type.rawValue) item titled “\($0.content ?? "")”, no file copied" } ?? "\(oldContent)")
        if broken != nil { fails -= 1; rows[rows.count - 1] = rows[rows.count - 1].replacingOccurrences(of: "FAIL CONTROL", with: "CONTROL-FAILS-AS-EXPECTED") }
        row("display fallback: an internal file name reads as machine-made (never a title)", DocumentNaming.looksGenerated(oldString))

        // 5. Repair — the broken note offers to become the image again; nothing changes until it's taken.
        if let broken {
            let offer = await ItemCopyRepair.offer(for: broken, nodeID: dst, store: store)
            let untouched = store.nodes.first { $0.id == dst }?.items.contains { $0.id == broken.id } == true
            row("repair: the broken note carries the offer (and is still a note)", offer != nil && untouched,
                offer.map { "“\(ItemCopyRepair.explanation)” / “\(ItemCopyRepair.buttonTitle($0))”" } ?? "no offer")
            if let offer {
                let index = store.nodes.first { $0.id == dst }?.items.firstIndex { $0.id == broken.id }
                let fixed = await ItemCopyRepair.apply(offer, nodeID: dst, store: store)
                let list = store.nodes.first { $0.id == dst }?.items ?? []
                var problem: String? = fixed == nil ? "not applied" : nil
                if let fixed {
                    problem = await same(image, fixed, toNode: dst, name: "Image")
                    if list.contains(where: { $0.id == broken.id }) { problem = problem ?? "the note is still there" }
                    if list.firstIndex(where: { $0.id == fixed.id }) != index { problem = problem ?? "not in the note's place" }
                }
                row("repair taken: an image item titled “Image”, picture in this entry's folder, in the note's place", problem == nil, problem ?? "")
                let original = store.nodes.first { $0.id == src }?.items.first { $0.id == image.id }
                let kept = await bytes(src, image.mediaItems!.first!.file)
                row("repair leaves the original untouched", original?.type == image.type && original?.displayName == image.displayName
                    && original?.mediaItems?.map(\.file) == image.mediaItems?.map(\.file) && kept == jpeg)
            }
        }
        // A picture of the gallery, copied the old way: the repaired item is that one photo.
        let galleryPart = gallery.mediaItems![1]
        let gNote = NodeItem(id: UUID().uuidString, type: .text, createdAt: now, content: "\(galleryPart.id).jpg", displayName: nil, isExpanded: true, updatedAt: now)
        await store.appendItemToNode(nodeID: dst, item: gNote)
        if let o = await ItemCopyRepair.offer(for: gNote, nodeID: dst, store: store), let fixed = await ItemCopyRepair.apply(o, nodeID: dst, store: store) {
            let ok = fixed.mediaItems?.count == 1 && fixed.displayName == "Image"
            let d = await bytes(dst, fixed.mediaItems?.first?.file ?? "-")
            row("repair of a gallery photo: one image item, its picture here", ok && d == jpeg, "\(fixed.mediaItems?.count ?? 0) photo(s), name \(fixed.displayName ?? "nil")")
        } else { row("repair of a gallery photo: offered", false) }
        // No offer for anything else.
        var negatives: [String] = []
        for text in ["hello.jpg", "\(UUID().uuidString).jpg", "See \(imgID).jpg here", "Packing"] {
            let n = NodeItem(id: UUID().uuidString, type: .text, createdAt: now, content: text, displayName: nil, isExpanded: true, updatedAt: now)
            if await ItemCopyRepair.offer(for: n, nodeID: dst, store: store) != nil { negatives.append(text) }
        }
        row("repair offered for nothing else (a real name, an unknown id, a sentence, a note)", negatives.isEmpty, negatives.joined(separator: ", "))

        info("Mac: an item's name-row drag or an attachment drag let go in another entry adds nothing (MacEntryDrop.perform guards) — not driven here")
        await cleanup(store, [src, dst])
        let head = "[ItemCopySelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(rows.filter { $0.hasPrefix("PASS") }.count)/\(rows.filter { $0.hasPrefix("PASS") || $0.hasPrefix("FAIL") }.count)"
        return ([head] + rows.map { "[ItemCopySelfTest] " + $0 }).joined(separator: "\n")
    }

    private static func URLFolder(_ store: CorpusStore, _ node: String, _ sub: String) async -> URL? {
        await store.entryFileURL(nodeID: node, relativePath: sub)
    }

    private static func cleanup(_ store: CorpusStore, _ ids: [String]) async {
        for id in ids { await store.deleteNode(id: id) }
    }
}
#endif
