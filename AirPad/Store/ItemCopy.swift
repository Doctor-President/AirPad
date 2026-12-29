import Foundation
import UIKit
import UniformTypeIdentifiers

/// Amend 12-28j — an item copied from one entry and pasted into another arrives as the SAME item: its kind, its name,
/// its picture / file / links (the files copied into the new entry's folder), its menu and handle. Before, the item's
/// ••• → Copy put only a string on the pasteboard — for an image its internal file name (`<UUID>.jpg`) — and the paste
/// box made a note of that string: a "file name" item with nothing under it, the picture left behind in the first entry.
///
/// Copy now puts two things on the pasteboard, as one item:
///   - a reference to the item (this app's own type, `typePrefix` + a noun for the paste box's label), which the paste
///     box reads first and turns into a full copy (`CorpusStore.pasteCopiedItem`);
///   - what other apps can use: the picture's bytes for an image, else the item's words (never an internal file name).
/// When the reference can't be followed (the item was deleted, or the copy came from another device's library that
/// doesn't hold it), the paste box falls back to that second part, as any paste.
struct ItemCopyRef: Codable, Equatable {
    let nodeID: String
    let itemID: String
}

enum ItemCopyPasteboard {
    /// This app's pasteboard type for an item reference. The last part names the item for the paste box's label.
    static let typePrefix = "com.doctorpresident.airpad.item-copy."

    static func isItemCopyType(_ type: String) -> Bool { type.hasPrefix(typePrefix) }

    /// Kinds that copy as items. Ratings and fields live in the Attributes section (no ••• Copy); a Chats item is a
    /// reference to the entry's own chats.
    static func copiesAsItem(_ item: NodeItem) -> Bool {
        switch item.type {
        case .rating, .field, .chats: return false
        default: return true
        }
    }

    /// The paste box's noun for the item ("Paste image here"). DRAFT words.
    static func noun(for item: NodeItem) -> String {
        switch item.type {
        case .text: return "note"
        case .audio: return "voice memo"
        case .image: return "image"
        case .video: return "video"
        case .link: return (item.linkItems?.count ?? 0) >= 2 ? "links" : "link"
        case .document: return (item.documentItems?.count ?? 0) >= 2 ? "documents" : "document"
        case .imageVideo:
            let media = item.mediaItems ?? []
            if media.count >= 2 { return "gallery" }
            return media.first?.mediaType == .video ? "video" : "image"
        case .rating, .field, .chats: return "item"
        }
    }

    /// The noun a pasteboard item's reference type carries (nil: not an item copy).
    static func noun(inTypes types: [String]) -> String? {
        types.first(where: isItemCopyType).map { String($0.dropFirst(typePrefix.count)) }
    }

    /// The item reference on pasteboard item `index` (this app wrote it; reading it raises no paste prompt).
    static func ref(_ pasteboard: UIPasteboard, types: [String], at index: Int) -> ItemCopyRef? {
        guard let type = types.first(where: isItemCopyType),
              let data = pasteboard.data(forPasteboardType: type, inItemSet: IndexSet(integer: index))?.first
        else { return nil }
        return try? JSONDecoder().decode(ItemCopyRef.self, from: data)
    }

    /// Writes the copy: the reference + what other apps can use (`publicRepresentation`).
    static func write(_ item: NodeItem, nodeID: String, publicRepresentation: [String: Any], to pasteboard: UIPasteboard = .general) {
        var entry = publicRepresentation
        if copiesAsItem(item), let data = try? JSONEncoder().encode(ItemCopyRef(nodeID: nodeID, itemID: item.id)) {
            entry[typePrefix + noun(for: item)] = data
        }
        pasteboard.items = [entry]
    }

    /// What other apps get: an image item's picture (its file's bytes, under its own type), else `text` as plain text
    /// (a link's URL as a URL too).
    static func publicRepresentation(for item: NodeItem, nodeID: String, text: String, store: CorpusStore) async -> [String: Any] {
        var rep: [String: Any] = [:]
        let picture: String? = {
            switch item.type {
            case .image: return item.file
            case .imageVideo:
                return item.mediaItems?.first(where: { $0.mediaType == .image })?.file ?? (item.mediaItems == nil ? item.file : nil)
            default: return nil
            }
        }()
        if let picture, let url = await store.entryFileURL(nodeID: nodeID, relativePath: picture),
           let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: url) }).value {
            let type = UTType(filenameExtension: (picture as NSString).pathExtension)?.identifier ?? UTType.jpeg.identifier
            rep[type] = data
            return rep
        }
        if !text.isEmpty { rep[UTType.utf8PlainText.identifier] = text }
        if item.type == .link, let s = item.url ?? item.linkItems?.first?.url, let url = URL(string: s) { rep[UTType.url.identifier] = url }
        return rep
    }
}

extension CorpusStore {

    /// The paste box's copy of an item: the whole item, its files copied into this entry's folder, at the end of the
    /// entry. Nil when the reference can't be followed (the caller falls back to an ordinary paste).
    @discardableResult
    func pasteCopiedItem(_ ref: ItemCopyRef, into nodeID: String) async -> NodeItem? {
        guard let source = nodes.first(where: { $0.id == ref.nodeID })?.items.first(where: { $0.id == ref.itemID }),
              ItemCopyPasteboard.copiesAsItem(source) else { NSLog("[ItemCopy] copied item %@ not in this library", ref.itemID); return nil }
        return await copyItem(source, from: ref.nodeID, into: nodeID, insertAt: nil, displayName: source.displayName)
    }

    /// A deep copy of `source` (an item of entry `sourceNodeID`) into entry `destNodeID`: every field kept, every id
    /// fresh (the item's, its photos', documents', links'), every file it points to copied into the destination folder
    /// under the new ids, a note's inline pictures copied with it. `insertAt` nil = at the end. Returns the new item.
    @discardableResult
    func copyItem(_ source: NodeItem, from sourceNodeID: String, into destNodeID: String, insertAt: Int?,
                  displayName: String?) async -> NodeItem? {
        guard let srcNode = nodes.first(where: { $0.id == sourceNodeID }), nodes.contains(where: { $0.id == destNodeID })
        else { NSLog("[ItemCopy] entry %@ or %@ not found", sourceNodeID, destNodeID); return nil }
        let now = Date()
        // A note's inline pictures are their own (hidden) items; they come along, and the note's tokens name the copies.
        var inline: [NodeItem] = []
        var tokenMap: [String: String] = [:]
        if source.type == .text {
            for oldID in MarkdownCodec.referencedImageItemIDs(in: source.content ?? "") where tokenMap[oldID] == nil {
                guard let child = srcNode.items.first(where: { $0.id == oldID }),
                      let copy = await Self.copied(child, extraIDs: [:], now: now, displayName: child.displayName,
                                                   copyFile: { await self.copyEntryFile(from: sourceNodeID, $0, to: destNodeID, $1) })
                else { continue }
                tokenMap[oldID] = copy.id
                inline.append(copy)
            }
        }
        guard let copy = await Self.copied(source, extraIDs: tokenMap, now: now, displayName: displayName,
                                           copyFile: { await self.copyEntryFile(from: sourceNodeID, $0, to: destNodeID, $1) })
        else { return nil }
        await mutateNode(id: destNodeID) { n in
            n.items.append(contentsOf: inline)
            if let insertAt, insertAt >= 0, insertAt <= n.items.count { n.items.insert(copy, at: insertAt) } else { n.items.append(copy) }
            n.updatedAt = now
        }
        scheduleEnrichment(nodeID: destNodeID)
        if copy.type == .imageVideo || !inline.isEmpty { enqueueImageOCR(nodeID: destNodeID) }
        return copy
    }

    /// Keys whose values are an entry-relative file path (node item, photo, document, link).
    nonisolated static let itemPathKeys: Set<String> = ["file", "og_image_file", "file_path", "thumbnail_file", "image_file", "favicon_file"]

    /// `item` with fresh ids and timestamps, its files copied (`copyFile(old, new)`); nil if it can't be re-read.
    private static func copied(_ item: NodeItem, extraIDs: [String: String], now: Date, displayName: String?,
                               copyFile: (String, String) async -> Bool) async -> NodeItem? {
        let newID = UUID().uuidString
        var ids: [String: String] = [item.id: newID]
        for m in item.mediaItems ?? [] where ids[m.id] == nil { ids[m.id] = UUID().uuidString }
        for d in item.documentItems ?? [] where ids[d.id] == nil { ids[d.id] = UUID().uuidString }
        for l in item.linkItems ?? [] where ids[l.id] == nil { ids[l.id] = UUID().uuidString }
        ids.merge(extraIDs) { a, _ in a }
        guard let data = try? JSONEncoder.airPad.encode(item),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // Ids are replaced as whole values, and inside strings only when long enough to be unique (a UUID; a short
        // id could be part of a word).
        func remap(_ s: String) -> String {
            if let n = ids[s] { return n }
            var out = s
            for (old, new) in ids where old.count >= 16 && out.contains(old) { out = out.replacingOccurrences(of: old, with: new) }
            return out
        }
        var files: [(String, String)] = []
        func walk(_ value: Any, key: String?) -> Any {
            switch value {
            case let dict as [String: Any]:
                var o: [String: Any] = [:]
                for (k, v) in dict { o[k] = walk(v, key: k) }
                return o
            case let array as [Any]:
                return array.map { walk($0, key: nil) }
            case let s as String:
                guard let key, itemPathKeys.contains(key) else { return remap(s) }
                var path = remap(s)
                if path == s {   // a path without an id in it: keep it apart from the destination's own files
                    let dir = (s as NSString).deletingLastPathComponent
                    path = (dir.isEmpty ? "" : dir + "/") + "\(newID)-" + (s as NSString).lastPathComponent
                }
                if !files.contains(where: { $0.0 == s }) { files.append((s, path)) }
                return path
            default:
                return value
            }
        }
        guard var root = walk(object, key: nil) as? [String: Any] else { return nil }
        let stamp = ISO8601DateFormatter().string(from: now)
        root["created_at"] = stamp
        root["updated_at"] = stamp
        if let displayName { root["display_name"] = displayName } else { root.removeValue(forKey: "display_name") }
        root.removeValue(forKey: "extracted_from_item_id")
        let copy: NodeItem
        do {
            copy = try JSONDecoder.airPad.decode(NodeItem.self, from: try JSONSerialization.data(withJSONObject: root))
        } catch {
            NSLog("[ItemCopy] the copy of %@ could not be re-read: %@", item.id, String(describing: error))
            return nil
        }
        for (old, new) in files where !(await copyFile(old, new)) {
            print("[ItemCopy] file \(old) not copied (missing at the source)")
        }
        return copy
    }
}

// MARK: - Repair (items copied the old way)

/// A note that holds nothing but an internal file name (`<UUID>.<ext>`) — what the old Copy → paste made of an image or
/// a document. When the picture or document of that name is still in this library (this entry's folder first, else the
/// entry it was copied from), the note OFFERS to become that item again; nothing changes until the person taps it.
enum ItemCopyRepair {
    struct Offer: Equatable {
        let noteID: String
        /// Where the original lives, and which of its parts the name is.
        let sourceNodeID: String
        let sourceItemID: String
        let partID: String
        let isDocument: Bool
        let isVideo: Bool
    }

    /// The UUID a note's whole text is the internal file name of, else nil.
    static func internalName(in note: NodeItem) -> (id: String, ext: String)? {
        guard note.type == .text else { return nil }
        let s = (note.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(of: #"^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\.[A-Za-z0-9]{1,6}$"#, options: .regularExpression) != nil
        else { return nil }
        return (String(s.prefix(36)), String(s.dropFirst(37)))
    }

    /// The offer for `note` in entry `nodeID`, when the file it names is still here. Store reads only (in memory + one
    /// file-exists check).
    @MainActor static func offer(for note: NodeItem, nodeID: String, store: CorpusStore) async -> Offer? {
        guard let id = internalName(in: note)?.id else { return nil }
        let ordered = store.nodes.filter { $0.id == nodeID } + store.nodes.filter { $0.id != nodeID }
        for n in ordered {
            for item in n.items where item.id != note.id {
                if let m = item.mediaItems?.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
                   await store.entryFileURL(nodeID: n.id, relativePath: m.file).map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
                    return Offer(noteID: note.id, sourceNodeID: n.id, sourceItemID: item.id, partID: m.id, isDocument: false,
                                 isVideo: m.mediaType == .video)
                }
                if let d = item.documentItems?.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
                   await store.entryFileURL(nodeID: n.id, relativePath: d.filePath).map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
                    return Offer(noteID: note.id, sourceNodeID: n.id, sourceItemID: item.id, partID: d.id, isDocument: true, isVideo: false)
                }
            }
        }
        return nil
    }

    /// The offer's button. DRAFT words.
    static func buttonTitle(_ o: Offer) -> String {
        o.isDocument ? "Turn back into the document" : o.isVideo ? "Turn back into the video" : "Turn back into the image"
    }
    /// The line above it. DRAFT words.
    static let explanation = "This was copied as a file name."

    /// Taken: the note becomes the item again, in its place — a copy of the original's picture or document (the
    /// original stays where it is), named as the original was. Returns the new item.
    @MainActor @discardableResult
    static func apply(_ o: Offer, nodeID: String, store: CorpusStore) async -> NodeItem? {
        guard let note = store.nodes.first(where: { $0.id == nodeID })?.items.first(where: { $0.id == o.noteID }),
              internalName(in: note) != nil,
              let original = store.nodes.first(where: { $0.id == o.sourceNodeID })?.items.first(where: { $0.id == o.sourceItemID })
        else { return nil }
        // Only the part the name is: a gallery's one photo, a documents item's one document.
        var part = original
        var name = original.displayName
        if o.isDocument, let docs = original.documentItems, docs.count > 1 {
            part.documentItems = docs.filter { $0.id == o.partID }
            part.file = part.documentItems?.first?.filePath
            name = nil
        } else if !o.isDocument, let media = original.mediaItems, media.count > 1 {
            part.mediaItems = media.filter { $0.id == o.partID }
            part.file = part.mediaItems?.first?.file
            part.viewMode = nil
            name = o.isVideo ? "Video" : "Image"
        }
        if name == nil, !o.isDocument, original.type == .imageVideo { name = o.isVideo ? "Video" : "Image" }
        part.isExpanded = false
        let index = store.nodes.first(where: { $0.id == nodeID })?.items.firstIndex(where: { $0.id == o.noteID })
        guard let copy = await store.copyItem(part, from: o.sourceNodeID, into: nodeID, insertAt: index, displayName: name)
        else { return nil }
        await store.mutateNode(id: nodeID) { n in n.items.removeAll { $0.id == o.noteID } }
        return copy
    }
}
