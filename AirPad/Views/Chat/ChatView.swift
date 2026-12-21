import SwiftUI

/// Full-screen chat host — passage-free FM instrument, reachable from the
/// Dashboard header. Thin by design: it owns the CHROME (black background,
/// navigation title, new-chat toolbar) and the HOST lifecycle (restore on
/// appear, flush on background) and delegates the entire conversation —
/// transcript, streaming tail, read-aloud, error banner, composer — to the
/// host-agnostic `ChatTranscript`. The same component backs the Librarian
/// chat lane (step 3).
struct ChatView: View {

    @Environment(AppRouter.self) private var router
    @Environment(CorpusStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var didRestoreOnAppear: Bool = false
    @State private var showingPinSheet: Bool = false

    private var session: ChatSession { router.chat }

    /// live-29 (B2) — the Librarian's citation path from the Chat view.
    private func openCitation(_ nodeID: String) {
        session.flush()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        guard router.showChatsList else { router.citedEntryToOpen = nodeID; return }
        router.showChatsList = false   // the Chats sheet closes first, then the surface underneath pushes the entry
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            router.citedEntryToOpen = nodeID
        }
    }
    private var isPinned: Bool { store.nodePinned(forChatID: session.id) != nil }

    var body: some View {
        ZStack {
            AppearancePalette.bgBase.ignoresSafeArea()
            // live-27 (4b) — the Librarian's General / Library toggle (it replaces the "Private" label, which meant only
            // "no library": every route — the Mac, Apple Intelligence, a server — answered it) and the Librarian's send,
            // so a turn here routes exactly as it would in the Librarian (they share the conversation and the setting).
            // live-28 (3) / live-29 (B2) — a citation (inline marker or source row) opens its entry in the app's normal
            // Detail View, exactly as a Librarian citation does (T: pushing it inside this chat's stack "is wrong"): the
            // Chats sheet closes and the surface underneath pushes the entry; Back returns to that surface. On the
            // Dashboard's stack the Dashboard pushes it (as a Recents card tap does); Back returns to this chat.
            ChatTranscript(session: session,
                           onOpenNode: { openCitation($0) },
                           leadingControl: AnyView(CorpusModeToggle(librarian: router.librarian, chat: session, identifier: "chat.scopeToggle")),
                           onSend: { text in
                               session.showPendingQuestion(text)   // sweep 1 · 1.2 — the question shows at once
                               await router.librarian.groundedSend(query: text, store: store, chat: session)
                               session.endPendingQuestion(text)
                           })
        }
        .task {
            guard !didRestoreOnAppear else { return }
            didRestoreOnAppear = true
            await session.restoreIfNeededFromStore()
            // BUG 36 Pillar 2 — a cold launch that restored a dropped Host partial (an app
            // KILL mid-stream) re-attaches to the held answer right away (D3, the app-kill case).
            await session.resumeHeldIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                session.flush()
            case .active:
                // Returning to the foreground: re-attach to any held Host result whose stream
                // dropped while we were backgrounded — the true walk-away (BUG 36 Pillar 2).
                Task { await session.resumeHeldIfNeeded() }
            default:
                break
            }
        }
        .navigationTitle(session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Pin this chat to a node (ws-chat-lane). Filled = already pinned
                // (shape, not hue — T is colorblind). Flush first so the chat is
                // persisted in ChatStore and resolves in the node's Chats entry.
                Button {
                    session.flush()
                    showingPinSheet = true
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppearancePalette.ink)
                }
                .accessibilityLabel(isPinned ? "Change pinned entry" : "Pin chat to an entry")
                // Mac D0.11 (T N8) — choose the entry to pin to in a popover on this button on the Mac and iPad.
                .pickerPopover(isPresented: $showingPinSheet) { PinChatSheet(chatID: session.id).environment(store) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    session.reset()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppearancePalette.ink)
                }
                .disabled(session.isStreaming || session.isResuming)
            }
        }
        .toolbarBackground(.visible, for: .navigationBar)
        .appSheet(isPresented: Binding(get: { showingPinSheet && !RunningOnMac.usesPickerPopovers }, set: { showingPinSheet = $0 })) {
            PinChatSheet(chatID: session.id).environment(store)
        }
    }
}
