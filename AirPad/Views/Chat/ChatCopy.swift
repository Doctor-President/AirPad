import Foundation
import UIKit

/// ★ Fix-up 3 (1.7, T 12-29 ~22:51: "Yes please.") — "Copy chat" in the chat's ••• menu: the whole chat on the clipboard
/// as plain Markdown. His own tap, his own clipboard: nothing is sent anywhere and nothing is logged (no print, no os_log,
/// no walk-away or boundary log line carries the text).
///
/// What it holds is what the chat screen shows, in the screen's order, and nothing it doesn't: each question (with the
/// file or picture attached to it, by name), each search row (its label, its exact words, who wrote them, how many
/// results), each answer as shown (its citation numbers as on screen), and the lines under the answer — what it read,
/// what the Private check left out (a count: a Private entry is never named here), a stop, the app's notes, the model
/// that wrote it, Claude's cost line and "What it read", the pictures it looked at, and its sources (title, and the
/// address of a web source). Never in it: the reading packets sent to a model (`modelText`), the system prompts, an
/// entry's text, a thought process, anything stamped with another chat (`ChatBoundary.own`), and Private entries' titles.
enum ChatCopy {
    /// DRAFT wordings (T's to rule).
    static let menuLabel = "Copy chat"
    static let questionHeader = "You"
    static let appHeader = "AirPad"
    static let answerFallbackHeader = "Answer"
    static let stillWriting = "_(An answer is still being written.)_"

    /// The Markdown for the chat open in `session`.
    @MainActor static func markdown(_ session: ChatSession) -> String {
        let msgs = session.messages.filter { $0.chatID == nil || $0.chatID == session.id }   // only this chat's (as `ChatBoundary.own`, with no log line)
        var out = ["# " + session.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)]
        for m in msgs {
            switch m.role {
            case .user:
                var block = ["**\(questionHeader):** " + m.text.trimmingCharacters(in: .whitespacesAndNewlines)]
                if let f = m.attachedFile { block.append("- Attached: \(f)") }
                if m.attachedThumb != nil { block.append("- Attached: a picture") }
                if session.olderVersionQuestions.contains(m.id) { block.append("- " + ChatSession.olderVersionNote) }
                if session.isNotSentToClaude(m.id), !answerAfter(m.id, in: msgs).map({ session.isNotSentToClaude($0.id) }).orFalse {
                    block.append("- " + ChatSession.notSentNote)
                }
                out.append(block.joined(separator: "\n"))
            case .activity:
                if let a = m.activity { out.append("- " + activityLine(a)) }
            case .assistant:
                out.append(answerBlock(m, session: session, msgs: msgs))
            }
        }
        if session.isStreaming || session.pendingUser != nil { out.append(stillWriting) }
        return out.joined(separator: "\n\n") + "\n"
    }

    /// Put it on the clipboard (nothing else: no log, no network).
    @MainActor static func copy(_ session: ChatSession) {
        UIPasteboard.general.string = markdown(session)
    }

    /// A search row as the transcript shows it: "Searched the web · 5: “words” · Words by the model".
    static func activityLine(_ a: ChatSession.ToolActivity) -> String {
        var s = a.label
        if !a.links.isEmpty { s += " · \(a.links.count)" }
        let d = ActivityRow.shownDetail(a)
        if !d.isEmpty { s += ": " + d }
        if let by = a.wordsBy { s += " · " + by.label }
        return s
    }

    private static func answerAfter(_ question: UUID, in msgs: [ChatSession.Message]) -> ChatSession.Message? {
        guard let i = msgs.firstIndex(where: { $0.id == question }) else { return nil }
        let a = msgs[(i + 1)...].first { $0.role != .activity }
        return a?.role == .assistant ? a : nil
    }

    @MainActor private static func answerBlock(_ m: ChatSession.Message, session: ChatSession, msgs: [ChatSession.Message]) -> String {
        let header: String = {
            if m.provenance?.isAppNotice == true { return appHeader }
            if let p = m.provenance, !p.name.isEmpty { return p.name }
            return answerFallbackHeader
        }()
        var lines: [String] = []
        if let note = m.scopeNote { lines.append(plain(note)) }
        if ChatTranscript.showsNoMatchLine(m) { lines.append(ChatTranscript.noMatchLine) }
        var block = ["**\(header):**"]
        if !lines.isEmpty { block.append(lines.map { "_\($0)_" }.joined(separator: "\n")) }
        block.append(m.declined == true ? AppleChat.declineLine : m.text.trimmingCharacters(in: .whitespacesAndNewlines))
        block.append(contentsOf: underLines(m, session: session, msgs: msgs).map { "- " + $0 })
        return block.joined(separator: "\n")
    }

    /// The lines under an answer, in the screen's order (`ChatMessageRow`, case .assistant).
    @MainActor static func underLines(_ m: ChatSession.Message, session: ChatSession, msgs: [ChatSession.Message]) -> [String] {
        var u: [String] = []
        if let r = m.readReceipt { u.append(plain(ChatTranscript.readReceiptText(r))) }
        if session.isNotSentToClaude(m.id) { u.append(ChatSession.notSentNote) }
        if let stop = m.stopped, ChatTranscript.showsStopLine(m) { u.append(AnswerCap.line(for: stop)) }
        if let n = m.appNote { u.append(n) }
        if let n = m.walkAwayNote { u.append(n) }
        if m.generalKnowledge == true {
            u.append(m.searchUnconfirmed == true ? WebGrounding.searchUnconfirmedNote
                     : m.datedKnowledge == true ? WebGrounding.datedKnowledgeNote : WebGrounding.generalKnowledgeNote)
        }
        if ChatTranscript.showsCaption(m), let p = m.provenance { u.append("Written by " + p.caption) }
        if let info = CloudLedger.shared.answer(m.id) {
            u.append(CloudAnswerFooter.costLine(info, chat: CloudLedger.shared.chatTotal(msgs), today: CloudSpend.today(),
                                                chatApprox: CloudLedger.shared.chatApprox(msgs)))
            if info.readEntries.isEmpty {
                u.append(CloudAnswerFooter.nothingReadLine(held: info.heldEntries ?? 0))
            } else {
                let titles = info.readEntries.map { $0.title.isEmpty ? "Untitled" : $0.title }
                u.append(CloudAnswerFooter.whatItReadLabel(new: info.readEntries.count, held: info.heldEntries ?? 0) + ": " + titles.joined(separator: "; "))
            }
            // The searches under a Claude answer are the rows above it (said once, where the screen shows the row).
            if info.droppedHistoryTurns > 0 {
                u.append("Left out \(info.droppedHistoryTurns) earlier message\(info.droppedHistoryTurns == 1 ? "" : "s") of this chat: they read an entry that is private.")
            }
        }
        // What the Private check left out: the count only (the screen names the entries on a tap; the copy never does).
        if let shown = PrivateLeftOutLine.shown(ChatReading.shared.question(answering: m.id, chat: session.id)) { u.append(shown.text) }
        if let notes = m.pictures, !notes.isEmpty {
            u.append(PicturesShownLine.label(shown: notes.count, entryShown: notes.filter { $0.origin != .attached }.count, available: m.picturesAvailable))
        } else if let n = m.picturesAvailable, n > 0 {
            u.append("Didn't look at the \(n == 1 ? "picture" : "\(n) pictures") in what it read: \(m.provenance.map { $0.name.isEmpty ? "this model" : $0.name } ?? "this model") can't see pictures")
        }
        if let cites = m.citations, !cites.isEmpty {
            var seen = Set<String>()
            let sources = cites.filter { seen.insert($0.nodeID ?? $0.url ?? "\($0.index)").inserted }
            u.append("Sources: " + sources.map { c in
                let t = c.title.isEmpty ? "Untitled" : c.title
                return "[\(c.index)] " + (c.url.map { "\(t) (\($0))" } ?? t)
            }.joined(separator: "; "))
        }
        if m.isPartial == true { u.append(session.isResuming && m.id == session.messages.last?.id ? "Resuming…" : "Stopped early") }
        return u
    }

    /// A Markdown line with its emphasis marks taken out (the receipt's `*Title*`).
    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "*", with: "") }
}

private extension Optional where Wrapped == Bool {
    var orFalse: Bool { self ?? false }
}
