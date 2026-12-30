import SwiftUI
import Observation

/// ★ Fix-up 3 (1.6, T's design 12-29 ~22:36, "Yup") — what a chat can be asked to do, wherever it shows. In every list of
/// chats (the launcher's Recent, All chats — the Dashboard's chats button opens All chats — and the Mac home's recent
/// chats) a long-press on a row opens Open · Rename · Pin to entry… · Delete; inside a chat the ••• at the top right
/// opens Rename · Pin to entry… · Copy chat · Delete. One host (`chatActionsHost`, on the Librarian surface) holds the
/// rename alert, the pin sheet and the delete confirm; rows and the ••• reach it through the environment. Delete asks
/// once, ends an answer still being written in that chat (`ChatSession.chatDeleted`, review s69e) and, from inside the
/// chat, returns to the launcher.
@MainActor @Observable
final class ChatActionsModel {
    var renamingID: UUID?
    var renameText = ""
    var pinningID: UUID?
    var deleting: Chat?
    /// The entry the chat being deleted is pinned to (its name, for the confirm), nil when none.
    var deletingPinnedTo: String?
    /// Set by the host.
    @ObservationIgnored var openChat: (Chat) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var chatActions: ChatActionsModel? = nil
}

/// DRAFT wordings (T's to rule).
enum ChatActionWords {
    static let open = "Open"
    static let rename = "Rename"
    static let pin = "Pin to entry…"
    static let changePin = "Change pin…"
    static let delete = "Delete"
    static let renameTitle = "Rename chat"
    static let save = "Save"
    static let deleteTitle = "Delete this chat?"
    static let deletePinnedTitle = "Delete pinned chat?"
    static let deleteMessage = "It's removed from your chats. This can't be undone."
    static func deletePinnedMessage(_ entry: String) -> String {
        "This chat is pinned to \(entry). Deleting it removes it from that entry too."
    }
    static let more = "Chat actions"
}

/// The list rows' long-press menu (and the Mac row's ··· menu): Open · Rename · Pin to entry… · Delete.
struct ChatRowMenuItems: View {
    let chat: Chat
    @Environment(\.chatActions) private var actions
    @Environment(CorpusStore.self) private var store

    var body: some View {
        let pinned = store.nodePinned(forChatID: chat.id) != nil
        Button { actions?.openChat(chat) } label: { Label(ChatActionWords.open, systemImage: "bubble.left") }
        Button { actions?.startRename(chat.id, title: ChatsEntryBody.displayTitle(chat)) } label: {
            Label(ChatActionWords.rename, systemImage: "pencil")
        }
        Button { actions?.pinningID = chat.id } label: {
            Label(pinned ? ChatActionWords.changePin : ChatActionWords.pin, systemImage: "pin")
        }
        Divider()
        Button(role: .destructive) { actions?.askDelete(chat, store: store) } label: { Label(ChatActionWords.delete, systemImage: "trash") }
    }
}

extension View {
    /// A long-press on this chat row opens the shared menu.
    func chatRowMenu(_ chat: Chat) -> some View { contextMenu { ChatRowMenuItems(chat: chat) } }

    /// The one host of the chat actions (alerts and sheets), on the surface that shows the lists and the chat.
    /// `onDeletedOpenChat`: the chat on screen was deleted (from its ••• or a list) — go back to the launcher.
    func chatActionsHost(onOpen: @escaping (Chat) -> Void, onDeletedOpenChat: @escaping () -> Void) -> some View {
        modifier(ChatActionsHost(onOpen: onOpen, onDeletedOpenChat: onDeletedOpenChat))
    }
}

extension ChatActionsModel {
    func startRename(_ id: UUID, title: String) { renameText = title; renamingID = id }
    func askDelete(_ chat: Chat, store: CorpusStore) {
        deletingPinnedTo = store.nodePinned(forChatID: chat.id).map { $0.title.isEmpty ? "Untitled" : $0.title }
        deleting = chat
    }
}

struct ChatActionsHost: ViewModifier {
    let onOpen: (Chat) -> Void
    let onDeletedOpenChat: () -> Void
    @State private var model = ChatActionsModel()
    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .environment(\.chatActions, model)
            .onAppear { model.openChat = onOpen }
            .alert(ChatActionWords.renameTitle, isPresented: Binding(get: { model.renamingID != nil }, set: { if !$0 { model.renamingID = nil } })) {
                TextField("Title", text: $model.renameText)
                Button("Cancel", role: .cancel) { model.renamingID = nil }
                Button(ChatActionWords.save) {
                    let t = model.renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let id = model.renamingID, !t.isEmpty { router.chatStore.renameChat(id: id, title: t) }
                    model.renamingID = nil
                }
            }
            .alert(model.deletingPinnedTo == nil ? ChatActionWords.deleteTitle : ChatActionWords.deletePinnedTitle,
                   isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } })) {
                Button("Cancel", role: .cancel) { model.deleting = nil }
                Button(ChatActionWords.delete, role: .destructive) {
                    if let c = model.deleting { performDelete(c.id) }
                    model.deleting = nil
                }
            } message: {
                Text(model.deletingPinnedTo.map(ChatActionWords.deletePinnedMessage) ?? ChatActionWords.deleteMessage)
            }
            .appSheet(isPresented: Binding(get: { model.pinningID != nil }, set: { if !$0 { model.pinningID = nil } })) {
                if let id = model.pinningID { PinChatSheet(chatID: id).environment(store) }
            }
    }

    /// The live session moves off a chat before it's deleted (else its next flush would bring it back); a turn of it
    /// still running is cancelled (review s69e); the chat leaves any entry it was pinned to.
    private func performDelete(_ id: UUID) {
        let wasOpen = id == router.chat.id
        if wasOpen { router.chat.startNew() }
        router.chatStore.delete(id: id)
        router.chat.chatDeleted(id)
        Task { await store.unpinChat(chatID: id) }
        if wasOpen { onDeletedOpenChat() }
    }
}

/// ★ Fix-up 3 (1.6 / 1.7) — the ••• at the top right inside a chat: Rename · Pin to entry… · Copy chat · Delete. Today's
/// styling (the entry's ••• glyph); where it sits beside the title is a draft for T.
struct ChatMoreMenu: View {
    let session: ChatSession
    @Environment(\.chatActions) private var actions
    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router

    var body: some View {
        let empty = session.messages.isEmpty
        let pinned = store.nodePinned(forChatID: session.id) != nil
        Menu {
            Button {
                session.flush()   // a chat not yet saved is in the list before it is renamed
                actions?.startRename(session.id, title: session.displayTitle)
            } label: { Label(ChatActionWords.rename, systemImage: "pencil") }
            Button {
                session.flush()   // persist so the chat resolves in the node's entry
                actions?.pinningID = session.id
            } label: { Label(pinned ? ChatActionWords.changePin : ChatActionWords.pin, systemImage: "pin") }
            Button { ChatCopy.copy(session, store: store) } label: { Label(ChatCopy.menuLabel, systemImage: "doc.on.doc") }
            Divider()
            Button(role: .destructive) {
                session.flush()
                let c = router.chatStore.chats.first { $0.id == session.id }
                    ?? Chat(id: session.id, title: session.displayTitle, createdAt: Date(), updatedAt: Date(), messages: [], room: nil, workingSet: [])
                actions?.askDelete(c, store: store)
            } label: { Label(ChatActionWords.delete, systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .fixedSize()   // a Menu is greedy: without this it spread across the header and a tap off the glyph did nothing
        .disabled(empty)
        .accessibilityLabel(ChatActionWords.more)
        .accessibilityIdentifier("librarian.chatMore")
    }
}
