import Foundation
import SwiftUI

/// ★ Amend 12-28e §5 — chats already mixed by the fault (builds up to 202612280453: an answer asked in one chat landed in
/// the chat that was open when it finished). Those builds saved no chat id on a message, so a stray is recognised by what
/// AirPad itself saved, never by guessing at its words:
/// - it is an answer with no question of its own in this chat (the message above it, past its search rows, is another
///   answer: its question stayed in the chat it was asked in), and it isn't an app line;
/// - and, when it can be found, AirPad's own record names its question: the turn noted "question Q was answered by this
///   message" in the chat that was open (`ChatReading.question(answering:)`), and Q is a question in another saved chat.
/// The offer (nothing is moved or deleted until he chooses): move it to the chat it was asked in, under its question, or
/// remove it from this chat. Until then it stays, and goes with this chat's next questions as it did.
enum ChatStrays {
    /// The strays in a chat's messages (oldest first).
    /// ★ Fix-up 3 (9) — and AirPad's own record says it answered a question that is not in this chat
    /// (`ChatReading.question(answering:)`, noted where it landed). Two answers in a row with no such record are not
    /// offered: an app line saved before app lines were marked (`provenance` nil), an answer from before the record
    /// existed, a re-ask's or a delivery's second answer — nothing AirPad saved says they came from another chat, and a
    /// stray is never recognised by guessing. (Before: any second answer in a row was offered for removal.)
    @MainActor static func strays(_ msgs: [ChatSession.Message], chat: UUID) -> [UUID] {
        var out: [UUID] = []
        var previous: ChatSession.Message? = nil
        let questions = Set(msgs.filter { $0.role == .user }.map { $0.id.uuidString })
        for m in msgs where m.role != .activity {
            if m.role == .assistant, m.provenance?.isAppNotice != true, previous?.role == .assistant,
               m.chatID == nil || m.chatID != chat, !m.text.isEmpty,
               ChatSession.debugFx3OldValue || ChatReading.shared.question(answering: m.id, chat: chat).map({ !questions.contains($0.id) }) == true {
                out.append(m.id)
            }
            previous = m
        }
        return out
    }

    struct Origin { let chat: Chat; let question: UUID; let answered: Bool }
    /// The saved chat and question a stray answered, when AirPad's record says so.
    @MainActor static func origin(of stray: UUID, in chat: UUID, store: ChatStore?) -> Origin? {
        guard let q = ChatReading.shared.question(answering: stray, chat: chat), let qid = UUID(uuidString: q.id),
              let home = store?.chats.first(where: { c in c.id != chat && c.messages.contains { $0.id == qid && $0.role == .user } }),
              let i = home.messages.firstIndex(where: { $0.id == qid }) else { return nil }
        let after = home.messages[(i + 1)...].prefix { $0.role != .user }
        let answered = after.contains { $0.role == .assistant && !$0.text.isEmpty && $0.stopped == nil && $0.isPartial != true }
        return Origin(chat: home, question: qid, answered: answered)
    }

    /// The stray and the search rows just above it (they came with it).
    static func block(_ stray: UUID, in msgs: [ChatSession.Message]) -> [ChatSession.Message] {
        guard let i = msgs.firstIndex(where: { $0.id == stray }) else { return [] }
        var start = i
        while start > 0, msgs[start - 1].role == .activity { start -= 1 }
        return Array(msgs[start...i])
    }

    /// "Remove it from this chat": the stray and its rows leave this chat (its cost stays in Today).
    @MainActor static func remove(_ stray: UUID, from session: ChatSession) {
        let ids = Set(block(stray, in: session.messages).map(\.id))
        session.removeMessagesForCopies(ids)
        session.flush()
        ChatBoundary.log("a stray answer was removed from the chat it landed in, as he chose")
    }

    /// "Move it to that chat": the stray and its rows go under their question in the chat it was asked in (replacing an
    /// unfinished answer there), stamped with that chat's id; this chat no longer holds or sends it.
    @MainActor static func move(_ stray: UUID, from session: ChatSession, to origin: Origin) {
        guard let store = session.store, !origin.answered, session.parked?.chat != origin.chat.id,
              var home = store.chats.first(where: { $0.id == origin.chat.id }),
              let qi = home.messages.firstIndex(where: { $0.id == origin.question }) else { return }
        var moved = block(stray, in: session.messages)
        guard !moved.isEmpty else { return }
        for k in moved.indices { moved[k].chatID = home.id }
        var end = qi + 1
        while end < home.messages.count, home.messages[end].role != .user { end += 1 }
        // Its own rows stay; an unfinished answer (stopped, partial, empty) under the question gives way to the whole one.
        let keep = home.messages[(qi + 1)..<end].filter { !($0.role == .assistant && ($0.text.isEmpty || $0.stopped != nil || $0.isPartial == true)) }
        home.messages.replaceSubrange((qi + 1)..<end, with: Array(keep) + moved)
        home.updatedAt = Date()
        store.replaceMessages(home)
        Task { await store.save() }
        // AirPad's record of what that question's answer read and cited goes with it.
        if let q = ChatReading.shared.question(answering: stray, chat: session.id) {
            let marks = Dictionary(uniqueKeysWithValues: (q.marks ?? [:]).compactMap { k, v in Int(k).map { ($0, v) } })
            ChatReading.shared.noteAnswer(chat: home.id, question: origin.question, answer: stray, marks: marks)
            if let t = q.toolReads { ChatReading.shared.noteToolReads(chat: home.id, question: origin.question, reads: t) }
            if let f = q.inFront { ChatReading.shared.noteInFront(chat: home.id, question: origin.question, ids: Set(f)) }
            // ★ Fix-up 3 (9) — and leaves this chat's record: the question's reads noted here (where its answer landed) no
            // longer count in this chat's bar or go with its requests (before: "Move it" left them, so the bar still counted
            // that question). The home chat's own record of the question gets what it lacked.
            if !ChatSession.debugFx3OldValue, let qid = UUID(uuidString: q.id) {
                ChatReading.shared.moveQuestion(qid, from: session.id, to: home.id)
            }
        }
        session.removeMessagesForCopies(Set(moved.map(\.id)))
        session.flush()
        ChatAnswerWaiting.shared.mark(home.id)
        ChatBoundary.log("a stray answer was moved to the chat it was asked in, as he chose")
    }

    /// DRAFT wordings (T's to rule).
    static func noticeText(homeTitle: String?) -> String {
        if let t = homeTitle {
            return "An answer above belongs to another chat, “\(t)”: it was written for a question asked there and landed here by mistake. It goes with this chat's next questions until you move it."
        }
        return "An answer above has no question of its own in this chat: it was written for a question asked in another chat and landed here by mistake. It goes with this chat's next questions until you remove it."
    }
    static let moveLabel = "Move it to that chat"
    static let removeLabel = "Remove it from this chat"
}

/// The offer, above the holding line (structure and today's styling: the Private notice's).
struct ChatStrayNotice: View {
    let session: ChatSession
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        let ids = session.isStreaming ? [] : ChatStrays.strays(session.messages, chat: session.id)
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(ids, id: \.self) { id in
                    let origin = ChatStrays.origin(of: id, in: session.id, store: session.store)
                    let movable = origin.map { !$0.answered } ?? false
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ChatStrays.noticeText(homeTitle: movable ? origin.map { ChatsEntryBody.displayTitle($0.chat) } : nil))
                            .font(appFont.font(size: 13, relativeTo: .footnote))
                            .foregroundStyle(AppearancePalette.ink.opacity(0.8))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 14) {
                            if movable, let origin {
                                Button(ChatStrays.moveLabel) { ChatStrays.move(id, from: session, to: origin) }
                                    .accessibilityIdentifier("chat.stray.move")
                            }
                            Button(ChatStrays.removeLabel) { ChatStrays.remove(id, from: session) }
                                .accessibilityIdentifier("chat.stray.remove")
                        }
                        .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                        .foregroundStyle(Color(hexString: "1B59C2"))
                        .buttonStyle(.plain)
                    }
                    .accessibilityIdentifier("chat.stray")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}
