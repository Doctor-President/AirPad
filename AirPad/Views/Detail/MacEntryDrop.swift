import SwiftUI
import UniformTypeIdentifiers

#if targetEnvironment(macCatalyst)
/// E fix-up 6 (M6) [T ruled 2026-11-18 "Hover"] — dropping into an open entry on the Mac, by where the pointer is:
/// - over an item that can take everything dragged (images / videos → a gallery, files → a documents item, web links →
///   a Link item): that item lights up with a short label and the drop is added at its end;
/// - over the gap between two items (or above the first / below the last): an insertion line, and the drop becomes
///   new items there;
/// - anywhere else in the entry (or over an item that can't take all of it): today's drop, new items at the end.
/// No prompt; Edit › Undo (⌘Z) takes the add back. Highlights clear with the window's (`DropHighlightWatchdog`) when
/// a drag ends elsewhere.
struct MacEntryItemDrop: ViewModifier {
    let item: NodeItem
    let nodeID: String
    let index: Int
    @Environment(CorpusStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var fits = false
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if over && fits {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.06)))
                        .overlay(alignment: .top) {
                            Text(Self.label(for: item))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(Color.accentColor))
                                .offset(y: -11)
                        }
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("entryDropInto-\(item.id)")
                }
            }
            // Sweep 1 · drop diagnosis: SwiftUI offers a drop only where something hit-testable is under the pointer — on a
            // card's empty space it fell through and was lost. The whole card frame takes it.
            .contentShape(Rectangle())
            .onDrop(of: [.item], delegate: ItemDelegate(item: item, fits: $fits, over: $over, perform: perform))
            #if DEBUG
            // The harness finds each item's frame by this marker (the card's own identifiers stay as they are).
            .background(Color.clear.accessibilityElement().accessibilityLabel("drop item").accessibilityIdentifier("entryDropItem-\(item.id)"))
            #endif
    }

    static func label(for item: NodeItem) -> String {
        switch CorpusStore.entryDropKind(of: item) {
        case .media: return "Add to this gallery"
        case .document: return "Add to these documents"
        case .link: return "Add to these links"
        default: return "Add here"
        }
    }

    private func perform(_ providers: [NSItemProvider], _ placement: CorpusStore.EntryDropPlacement) {
        MacEntryDrop.perform(providers, placement, nodeID: nodeID, store: store, undoManager: undoManager)
    }

    private struct ItemDelegate: DropDelegate {
        let item: NodeItem
        @Binding var fits: Bool
        @Binding var over: Bool
        let perform: ([NSItemProvider], CorpusStore.EntryDropPlacement) -> Void

        func dropEntered(info: DropInfo) {
            // 2c · 3.1 — one of this app's own attachments being dragged out: nothing to add here (no highlight).
            fits = MacAttachmentOut.outgoingDrag == nil && CorpusStore.entryDropFits(info.itemProviders(for: [.item]), into: item)
            over = true
            MacEntryDragState.shared.began()
            let o = $over
            DropHighlightWatchdog.watch("item-\(item.id)") { o.wrappedValue = false }
        }
        func dropExited(info: DropInfo) { over = false }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
        func performDrop(info: DropInfo) -> Bool {
            let providers = info.itemProviders(for: [.item])
            over = false
            // Sweep 1 · N5 — the hovered item takes what fits; the rest sorts (`dropIntoEntry`).
            perform(providers, .into(itemID: item.id))
            return true
        }
    }
}

/// While a drag is over the window the entry's gaps open up (4 pt → 14 pt) so there is somewhere to aim; they close
/// once the drag ends (the watchdog: no mouse button held).
@Observable final class MacEntryDragState {
    static let shared = MacEntryDragState()
    var active = false
    @MainActor func began() {
        if !active { active = true }
        DropHighlightWatchdog.watch("entryDrag") { MacEntryDragState.shared.active = false }
    }
}

/// One drop's undo target (see `MacEntryDrop.perform`).
final class DropUndoToken {}

enum MacEntryDrop {
    static let openGap: CGFloat = 14

    @MainActor static func perform(_ providers: [NSItemProvider], _ placement: CorpusStore.EntryDropPlacement, nodeID: String,
                                   store: CorpusStore, undoManager: UndoManager?) {
        // Sweep 2c · 3.1 — an attachment of this app dragged out and let go inside the entry is not imported a second time
        // (dropping a photo back on its own gallery would copy it).
        if let out = MacAttachmentOut.outgoingDrag {
            MacProofLog.note("3.1", "drag-out \(out) let go inside the app: nothing added")
            return
        }
        Task { @MainActor in
            guard let undo = await store.dropIntoEntry(providers, nodeID: nodeID, placement: placement,
                                                       choose: { kind, items in await MacDropNote.shared.ask(kind, items) })
            else { return }
            // Cancelled (nothing added): no Undo, no note.
            guard !undo.summary.isEmpty else { NSLog("[EntryDrop] %@ → nothing added", String(describing: placement)); return }
            // Each drop is its own undo target, so the note's Undo takes back exactly this drop (not whatever was done last)
            // and removes it from ⌘Z's list (sweep 1 review).
            let token = DropUndoToken()
            undoManager?.registerUndo(withTarget: token) { [token] _ in _ = token; Task { @MainActor in await store.undoEntryDrop(undo) } }
            undoManager?.setActionName("Add")
            // Sweep 1 · N5 — say what went where, with Undo (⌘Z still works).
            if !undo.summary.isEmpty {
                MacDropNote.shared.show(undo.summary) { [weak undoManager] in
                    undoManager?.removeAllActions(withTarget: token)
                    Task { await store.undoEntryDrop(undo) }
                }
            }
            NSLog("[EntryDrop] %@ → gallery %d docs %d links %d new %d", String(describing: placement),
                  undo.gallery.count, undo.documents.count, undo.links.count, undo.newItems.count)
        }
    }
}

/// The gap between two items (on the Mac the stack's spacing IS this view, same height): an insertion line while a
/// drag is over it; the drop becomes new items there. (A zone drawn as an overlay outside a card took no drops.)
struct MacEntryGapDrop: View {
    let nodeID: String
    let insertAt: Int
    let height: CGFloat
    var openHeight: CGFloat = MacEntryDrop.openGap
    @Environment(CorpusStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var on = false

    var body: some View {
        Color.clear
            .frame(height: MacEntryDragState.shared.active ? max(height, openHeight) : height)
            .animation(.easeOut(duration: 0.15), value: MacEntryDragState.shared.active)
            .contentShape(Rectangle())
            #if DEBUG
            .accessibilityElement().accessibilityLabel("drop gap").accessibilityIdentifier("entryDropGapZone-\(insertAt)")   // the harness's aim
            #endif
            .overlay {
                if on && MacAttachmentOut.outgoingDrag == nil {
                    Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 6)
                        .accessibilityIdentifier("entryDropGap-\(insertAt)")
                }
            }
            .onDrop(of: [.item], isTargeted: $on) { providers in
                MacEntryDrop.perform(providers, .at(index: insertAt), nodeID: nodeID, store: store, undoManager: undoManager)
                return true
            }
            .onChange(of: on) { _, v in
                if v { MacEntryDragState.shared.began(); DropHighlightWatchdog.watch("gap-\(insertAt)") { on = false } }
            }
    }
}

/// Sweep 1 · N5 — the short note after a sorted drop ("Added 1 photo to Gallery · 1 PDF to Documents", Undo), and the
/// question when two items of the same kind could take a drop (a small choice naming them, plus "New Item").
@MainActor @Observable final class MacDropNote {
    static let shared = MacDropNote()
    var message: String?
    @ObservationIgnored var undo: (() -> Void)?
    var question: (title: String, options: [(id: String, name: String)])?
    @ObservationIgnored private var answer: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var token = UUID()

    func show(_ text: String, undo: @escaping () -> Void) {
        message = text; self.undo = undo
        let t = UUID(); token = t
        Task { try? await Task.sleep(for: .seconds(6)); if self.token == t { self.message = nil } }
    }

    func ask(_ kind: CorpusStore.EntryDropKind, _ items: [NodeItem]) async -> String? {
        let noun = kind == .media ? "photos and videos" : kind == .document ? "files" : "links"
        answer?.resume(returning: CorpusStore.entryDropCancel)
        return await withCheckedContinuation { c in
            answer = c
            question = ("Add the \(noun) to…", items.map { ($0.id, $0.displayName ?? $0.type.defaultDisplayName) })
        }
    }

    func reply(_ id: String?) {
        answer?.resume(returning: id); answer = nil; question = nil
    }
}

struct MacDropNoteView: View {
    @State private var note = MacDropNote.shared
    var body: some View {
        VStack {
            Spacer()
            if let m = note.message {
                HStack(spacing: 12) {
                    Text(m).font(.system(size: 13)).foregroundStyle(AppearancePalette.ink).lineLimit(2)
                    Button("Undo") { note.undo?(); note.message = nil }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("entryDropNoteUndo")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(0.12)))
                .padding(.bottom, 24)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("entryDropNote")
            }
        }
        .animation(.easeOut(duration: 0.2), value: note.message)
        .allowsHitTesting(note.message != nil)
        .confirmationDialog(note.question?.title ?? "", isPresented: Binding(
            // Dismissed (Esc, a click outside) = Cancel: nothing added (sweep 1 · proof 6 — it made a new item).
            get: { note.question != nil }, set: { if !$0 && note.question != nil { note.reply(CorpusStore.entryDropCancel) } }
        ), titleVisibility: .visible) {
            ForEach(note.question?.options ?? [], id: \.id) { o in Button(o.name) { note.reply(o.id) } }
            Button("New Item") { note.reply(nil) }
            Button("Cancel", role: .cancel) { note.reply(CorpusStore.entryDropCancel) }
        }
    }
}

/// Sweep 1 · drop diagnosis — the open entry's whole area (its margins, around the cards) takes a drop: it sorts like any
/// drop into the entry and anything new goes at the end. Behind the items, so an item or a gap under the pointer wins.
struct MacEntryAreaDrop: View {
    let nodeID: String
    @Environment(CorpusStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onDrop(of: [.item], isTargeted: nil) { providers in
                MacEntryDrop.perform(providers, .at(index: .max), nodeID: nodeID, store: store, undoManager: undoManager)
                return true
            }
    }
}
#endif
