import Foundation
import SwiftUI

// ★ Amend 12-28e (T's check, step 12) — a chat-boundary fault: a walk-away answer asked in one chat landed in the chat
// that was open when it finished, was saved and charged there, and was carried in that chat's next request. The cause:
// every Librarian chat is the ONE `AppRouter.chat` session, and opening another chat swapped its `id` and `messages`
// under a turn that was still running. Fix: a turn is bound to the chat it was asked in (`ChatTurnScope`); a chat left
// while its turn runs is parked (`ChatTurnSide`) and the turn goes on writing there; and below that, every request a chat
// assembles takes only messages stamped with its own id (`ChatBoundary.own`), so a second fault of this kind fails closed.

/// The chat a running turn was asked in, for one session object (task-local: the turn's own reads and writes see it).
struct ChatTurnScope: Sendable {
    let session: ObjectIdentifier
    let chat: UUID
    @TaskLocal static var current: ChatTurnScope?
}

/// A chat left while its turn still ran: its state, written by that turn until it ends (`ChatSession.turnEnded`).
struct ChatTurnSide {
    let chat: UUID
    var messages: [ChatSession.Message]
    var isStreaming: Bool
    var isResuming: Bool
    var lastError: String?
    var privateStop: ChatSession.PrivateStop?
    var claudeKeyError: Bool
    var loadOfferTag: String?
    var pendingUser: String?
    var createdAt: Date
    var room: String?
    var workingSet: [String]
    var didGenerateTitle: Bool
    var task: Task<Void, Never>?
    /// The chat's last answer when it was left (a new one after it = the row shows an answer waiting).
    var lastAnswerAtPark: UUID?
    /// ★ Review s69b (finding 4) — the answer being written there (the chat opened has its own `streamingText`).
    var streamingText: String = ""
    /// ★ Review s69c (finding 3) — its reasoning (the chat opened has its own `streamingThinking`: no Thought-process panel
    /// of this turn shows under another chat's answer).
    var streamingThinking: String = ""
}

/// ★ Review s69b (finding 1) — a turn waiting for the session (one turn at a time, in the order asked). ★ Review s69c —
/// no turn ever starts in a chat that isn't open: if its chat is left while it waits, it is taken out (nothing is sent;
/// an Ask's words stay in that chat as the app's "Not sent" line, `ChatSession.notSentText`). Stop in its chat takes it
/// out too.
@MainActor
final class ChatTurnWaiter {
    let chat: UUID
    /// The question's words (the Ask bar's), shown as its bubble while it waits; nil for an offer, ↻, Continue…
    let question: String?
    /// The words the "Not sent" line names if its chat is left while it waits: an Ask's (a typed question, a Sample tap,
    /// an offer's question); nil for ↻ / Retry / Continue (their answer stays as it was).
    let notice: String?
    var cancelled = false
    var task: Task<Void, Never>?
    init(chat: UUID, question: String?, notice: String?) { self.chat = chat; self.question = question; self.notice = notice }
}

extension ChatSession {
    /// The chat the turn running here was asked in (nil outside a bound turn, or in a turn on another session object).
    var turnChatID: UUID? {
        guard let s = ChatTurnScope.current, s.session == ObjectIdentifier(self) else { return nil }
        return s.chat
    }
    /// Inside a turn whose chat is not the one on screen.
    var inParkedTurn: Bool { turnChatID.map { $0 != liveID } ?? false }
}

enum ChatBoundary {
    /// Content-free (the walk-away log, read in the testing builds' About panel).
    nonisolated static func log(_ line: String) { WalkAway.log("chat boundary: " + line) }

    #if DEBUG
    /// The self-tests read how many messages the guard refused.
    nonisolated(unsafe) static var refusedCount = 0
    #endif

    /// A message a turn adds is stamped with the turn's chat (messages already there, and messages added outside a turn,
    /// are left as they are).
    static func stamp(_ new: [ChatSession.Message], old: [ChatSession.Message], chat: UUID?) -> [ChatSession.Message] {
        guard let chat, new.contains(where: { $0.chatID == nil }) else { return new }
        let had = Set(old.map(\.id))
        var out = new
        for i in out.indices where out[i].chatID == nil && !had.contains(out[i].id) { out[i].chatID = chat }
        return out
    }

    /// The guard every request's history goes through: only this chat's messages. A message stamped with another chat's id
    /// is refused and logged. A message with no stamp (saved before this build, or an app row) belongs to the chat whose
    /// file holds it. With `chat` nil (a caller that names no chat: the pure self-tests) nothing is filtered.
    nonisolated static func own(_ msgs: [ChatSession.Message], chat: UUID?, path: String) -> [ChatSession.Message] {
        // ★ Review s69c — the app's lines for the user alone (the "Not sent" line) never go to any model.
        let msgs = msgs.filter { $0.appOnly != true }
        guard let chat else { return msgs }
        let out = msgs.filter { $0.chatID == nil || $0.chatID == chat }
        let refused = msgs.count - out.count
        if refused > 0 {
            log("\(refused) message\(refused == 1 ? "" : "s") stamped with another chat refused from a request (\(path))")
            #if DEBUG
            refusedCount += refused
            #endif
        }
        return out
    }
}

/// ★ Amend 12-28e — chats with an answer that arrived while they weren't open (a parked turn's, or a background answer
/// kept for them). Their row says so until they are opened. On this device only.
@MainActor @Observable
final class ChatAnswerWaiting {
    static let shared = ChatAnswerWaiting()
    private static let key = "chatAnswerWaiting"
    private(set) var chats: Set<UUID>
    private init() {
        chats = Set((UserDefaults.standard.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:)))
    }
    func has(_ id: UUID) -> Bool { chats.contains(id) }
    func mark(_ id: UUID) {
        guard chats.insert(id).inserted else { return }
        UserDefaults.standard.set(chats.map(\.uuidString), forKey: Self.key)
    }
    func clear(_ id: UUID) {
        guard chats.remove(id) != nil else { return }
        UserDefaults.standard.set(chats.map(\.uuidString), forKey: Self.key)
    }
    /// DRAFT wording (T's to rule): the mark on a chat's row.
    static let rowLabel = "New answer"
}

/// The mark on a chat's row (structure and today's caption styling only).
struct ChatAnswerWaitingMark: View {
    let chatID: UUID
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        if ChatAnswerWaiting.shared.has(chatID) {
            Text(ChatAnswerWaiting.rowLabel)
                .font(appFont.font(size: 12, relativeTo: .caption1))
                .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                .lineLimit(1)
                .accessibilityIdentifier("chat.answerWaiting")
        }
    }
}
