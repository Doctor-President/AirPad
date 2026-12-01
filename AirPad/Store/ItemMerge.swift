import Foundation
import SwiftUI

/// Sweep 2c · 3.3 (T, 11-20: "merge items with each other … these two docs") — two items of the same kind become one:
/// photos and videos with a gallery, documents with documents, links with links, notes with notes. The dropped (or
/// chosen) item's contents go to the END of the target, in their order; the dropped item goes away. Mixed kinds don't
/// merge and say so; voice notes, ratings, fields and chats don't merge at all.
///
/// The format rule (11-15) holds: nothing new is written — a merged item is an ordinary item of its kind (`media_items`,
/// `document_items`, `link_items`, `content`), the same JSON 1.0 (34e90827) already writes and reads. No file moves:
/// every attachment's stored name is its OWN id (`items/<galleryItem.id>.<ext>`), not its parent item's, so the files
/// stay where they are and only `node.json` changes. Undo puts both items back exactly as they were.
enum ItemMergeKind: String, Equatable {
    case gallery, documents, links, notes

    /// "a gallery", "documents", "links", "a note" (in a sentence).
    var noun: String {
        switch self { case .gallery: "a gallery"; case .documents: "documents"; case .links: "links"; case .notes: "a note" }
    }
    /// The drop highlight's label, as a file drop's is ("Add to this gallery").
    var mergeLabel: String {
        switch self {
        case .gallery: "Merge into this gallery"
        case .documents: "Merge into these documents"
        case .links: "Merge into these links"
        case .notes: "Merge into this note"
        }
    }
    /// "No other gallery in this entry".
    var noneLeft: String {
        let what = switch self { case .gallery: "No other gallery"; case .documents: "No other documents"; case .links: "No other links"; case .notes: "No other note" }
        return what + " in this entry"
    }
}

extension NodeItem {
    /// What this item merges as, nil when it never merges (voice, rating, field, chats, an older photo / video item).
    var mergeKind: ItemMergeKind? {
        switch type {
        case .imageVideo: return (mediaItems?.isEmpty == false) ? .gallery : nil
        case .document: return (documentItems?.isEmpty == false) ? .documents : nil
        case .link: return (linkItems?.isEmpty == false || url?.isEmpty == false) ? .links : nil
        case .text: return .notes
        default: return nil
        }
    }

    /// How a sentence names it when it can't merge ("a voice note").
    var mergeNoun: String {
        if let k = mergeKind { return k.noun }
        switch type {
        case .audio: return "a voice note"
        case .rating: return "a rating"
        case .field: return "a field"
        case .chats: return "chats"
        default: return "this item"
        }
    }

    /// The link list, the older single-link fields included (a link item made before multi-link has only `url`).
    fileprivate var allLinks: [LinkItem] {
        if let l = linkItems, !l.isEmpty { return l }
        guard let u = url, !u.isEmpty else { return [] }
        return [LinkItem(id: id, url: u, title: title, imageFile: ogImageFile, siteName: ogSiteName, capturedAt: createdAt)]
    }
}

enum ItemMerge {
    #if DEBUG
    /// `-VerifierFixSelfTest`'s control only: a merge without saving the editors' words first (as before the SF1 fix).
    @MainActor static var debugSkipCommitForControl = false
    #endif
    enum Verdict: Equatable {
        case merge(ItemMergeKind)
        /// The item dropped on itself: nothing happens, no highlight.
        case same
        /// Two kinds, or one that never merges: the sentence that says so.
        case refuse(String)
    }

    /// The items `item` can merge into ("Merge into…"'s list): the entry's other items of the same kind, in order.
    static func targets(for item: NodeItem, in node: Node?) -> [NodeItem] {
        guard let kind = item.mergeKind else { return [] }
        return (node?.items ?? []).filter { $0.id != item.id && $0.mergeKind == kind }
    }

    static func verdict(_ source: NodeItem, into target: NodeItem) -> Verdict {
        if source.id == target.id { return .same }
        guard let s = source.mergeKind else { return .refuse(cap(source.mergeNoun) + " doesn't merge with other items.") }
        guard let t = target.mergeKind else { return .refuse(cap(target.mergeNoun) + " doesn't merge with other items.") }
        guard s == t else { return .refuse("\(cap(s.noun)) and \(t.noun) don't merge: only items of the same kind do.") }
        return .merge(s)
    }
    private static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// The entry with `sourceID` merged into `intoID` (pure; nil when they don't merge). The target keeps its id, name,
    /// expansion and view mode; the source's contents follow its own.
    static func merged(_ node: Node, source sourceID: String, into targetID: String) -> Node? {
        guard let si = node.items.firstIndex(where: { $0.id == sourceID }), let ti = node.items.firstIndex(where: { $0.id == targetID }),
              case .merge(let kind) = verdict(node.items[si], into: node.items[ti]) else { return nil }
        var n = node
        let s = node.items[si]
        var t = node.items[ti]
        switch kind {
        case .gallery:
            t.mediaItems = (t.mediaItems ?? []) + (s.mediaItems ?? [])
            if t.viewMode == nil, let c = t.mediaItems?.count, c >= 2 { t.viewMode = c <= 3 ? .carousel : .bento }   // as a first add would
        case .documents:
            t.documentItems = (t.documentItems ?? []) + (s.documentItems ?? [])
            if t.documentViewMode == nil, let c = t.documentItems?.count, c >= 2 { t.documentViewMode = c <= 3 ? .carousel : .grid }
        case .links:
            t.linkItems = t.allLinks + s.allLinks
            if t.linkViewMode == nil, let c = t.linkItems?.count, c >= 2 { t.linkViewMode = c <= 3 ? .carousel : .grid }
        case .notes:
            let a = (t.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let b = (s.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            t.content = [a, b].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        t.updatedAt = Date()
        n.items[ti] = t
        // Removing an item above an AUTHORED fold moves the fold up by one (as a delete does); an auto fold recomputes.
        if let f = n.foldIndex, si < f { n.foldIndex = max(0, f - 1) }
        n.items.remove(at: si)
        n.updatedAt = Date()
        return n
    }
}

/// What Undo puts back: both items as they were, the source at its place, the fold as it was.
struct ItemMergeUndo {
    let nodeID: String
    let source: NodeItem
    let sourceIndex: Int
    let target: NodeItem
    let foldIndex: Int?
    let kind: ItemMergeKind
    /// "Merged 2 photos into Gallery".
    let summary: String
}

extension CorpusStore {
    /// 3.3 — merges `sourceID` into `intoID` (same kind only). Returns the undo, nil when nothing merged.
    @discardableResult
    func mergeItems(sourceID: String, intoID: String, nodeID: String) async -> ItemMergeUndo? {
        // Sweep 2c · 6 fix (SF1) — words still in a note editor (either note, inside the typing pause) are saved first:
        // the merge then reads them, and the editor's queued commit can't put its note back without the other's text.
        #if DEBUG
        if !ItemMerge.debugSkipCommitForControl { await commitPendingItemEdits(forNodeID: nodeID) }
        #else
        await commitPendingItemEdits(forNodeID: nodeID)
        #endif
        guard let node = nodes.first(where: { $0.id == nodeID }),
              let si = node.items.firstIndex(where: { $0.id == sourceID }),
              let target = node.items.first(where: { $0.id == intoID }),
              let merged = ItemMerge.merged(node, source: sourceID, into: intoID),
              case .merge(let kind) = ItemMerge.verdict(node.items[si], into: target) else { return nil }
        let s = node.items[si]
        let count: Int = switch kind {
        case .gallery: s.mediaItems?.count ?? 0
        case .documents: s.documentItems?.count ?? 0
        case .links: max(1, s.linkItems?.count ?? 0)
        case .notes: 1
        }
        let what: String = switch kind {
        case .gallery: count == 1 ? "1 photo" : "\(count) photos and videos"
        case .documents: count == 1 ? "1 document" : "\(count) documents"
        case .links: count == 1 ? "1 link" : "\(count) links"
        case .notes: "the note"
        }
        let into = target.displayName?.isEmpty == false ? target.displayName! : target.type.defaultDisplayName
        let undo = ItemMergeUndo(nodeID: nodeID, source: s, sourceIndex: si, target: target, foldIndex: node.foldIndex, kind: kind,
                                 summary: "Merged \(what) into \(into)")
        await mutateNode(id: nodeID) { n in
            // Re-derived from the node as it is NOW (a write may have landed since the read above).
            if let m = ItemMerge.merged(n, source: sourceID, into: intoID) { n = m }
        }
        MacProofLog.note("3.3", "merged \(kind.rawValue) \(sourceID) into \(intoID)")
        return undo
    }

    /// 3.3 — Undo: the target back as it was and the source back at its place (skipped when either was deleted since).
    func undoItemMerge(_ u: ItemMergeUndo) async {
        await mutateNode(id: u.nodeID) { n in
            guard let ti = n.items.firstIndex(where: { $0.id == u.target.id }), !n.items.contains(where: { $0.id == u.source.id }) else { return }
            n.items[ti] = u.target
            n.items.insert(u.source, at: min(u.sourceIndex, n.items.count))
            n.foldIndex = u.foldIndex
            n.updatedAt = Date()
        }
        MacProofLog.note("3.3", "undo merge \(u.source.id)")
    }
}

/// 3.3 — after a merge (or a refused one): what happened, with Undo. On the Mac it is the drop note (`MacDropNote`, as
/// a file drop's); on the iPhone and iPad a small note at the foot of the entry (`ItemMergeNoteView`).
@MainActor @Observable
final class ItemMergeNote {
    static let shared = ItemMergeNote()
    var message: String?
    @ObservationIgnored var undo: (() -> Void)?
    @ObservationIgnored private var token = UUID()

    func show(_ text: String, undo: (() -> Void)?) {
        #if targetEnvironment(macCatalyst)
        MacDropNote.shared.show(text, undo: undo)
        #else
        message = text; self.undo = undo
        let t = UUID(); token = t
        Task { try? await Task.sleep(for: .seconds(6)); if self.token == t { self.message = nil } }
        #endif
    }

    /// Merges, registers ⌘Z / shake-to-undo, and shows the note.
    func merge(_ sourceID: String, into targetID: String, nodeID: String, store: CorpusStore, undoManager: UndoManager?) {
        guard let node = store.nodes.first(where: { $0.id == nodeID }),
              let s = node.items.first(where: { $0.id == sourceID }), let t = node.items.first(where: { $0.id == targetID }) else { return }
        if case .refuse(let why) = ItemMerge.verdict(s, into: t) {
            MacProofLog.note("3.3", "refused \(s.type.rawValue) into \(t.type.rawValue)")
            show(why, undo: nil); return
        }
        Task { @MainActor in
            guard let u = await store.mergeItems(sourceID: sourceID, intoID: targetID, nodeID: nodeID) else { return }
            let token = DropUndoTokenShared()
            undoManager?.registerUndo(withTarget: token) { [token] _ in _ = token; Task { @MainActor in await store.undoItemMerge(u) } }
            undoManager?.setActionName("Merge")
            show(u.summary) { [weak undoManager] in
                undoManager?.removeAllActions(withTarget: token)
                Task { await store.undoItemMerge(u) }
            }
        }
    }
}

/// One merge's undo target (its own, so the note's Undo removes exactly this one from ⌘Z's list).
final class DropUndoTokenShared {}

#if !targetEnvironment(macCatalyst)
/// 3.3 — the iPhone / iPad note after "Merge into…" (the Mac uses its drop note).
struct ItemMergeNoteView: View {
    @State private var note = ItemMergeNote.shared
    var body: some View {
        VStack {
            Spacer()
            if let m = note.message {
                HStack(spacing: 12) {
                    Text(m).font(.system(size: 14)).foregroundStyle(AppearancePalette.ink).lineLimit(2)
                    if note.undo != nil {
                        Button("Undo") { note.undo?(); note.message = nil }
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.accentColor)
                            .accessibilityIdentifier("itemMergeUndo")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(0.12)))
                .padding(.bottom, 90)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("itemMergeNote")
            }
        }
        .animation(.easeOut(duration: 0.2), value: note.message)
        .allowsHitTesting(note.message != nil)
    }
}
#endif
