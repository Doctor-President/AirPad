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

    /// ★ Review fix (fx3 #1) — which entries the copy never names: each entry marked Private now (read before it was marked,
    /// or Private then), and each entry this chat's Private check left out or asked about. A read line, "What it read" and
    /// the sources name such an entry by a count only.
    struct Privacy {
        var ids: Set<String> = []
        var titles: Set<String> = []
        func hides(id: String?, title: String) -> Bool {
            if let id, ids.contains(id) { return true }
            return !title.isEmpty && titles.contains(title)
        }
        @MainActor static func of(_ session: ChatSession, store: CorpusStore) -> Privacy {
            var ids = Set(store.nodes.lazy.filter(\.isPrivate).map(\.id))
            if let r = ChatReading.shared.record(session.id) {
                ids.formUnion(r.notices?.keys.map { $0 } ?? [])
                for q in r.questions { ids.formUnion(q.leftOut ?? []); ids.formUnion(q.unsent ?? []) }
            }
            var titles = Set(store.nodes.lazy.filter { ids.contains($0.id) && !$0.title.isEmpty }.map(\.title))
            // ★ Review round 3 — a Private entry deleted since: any title this chat still keeps for its id (the set-aside
            // lines, the answers' sources, Claude's "What it read"). None kept: it can't be matched (a note for T).
            let gone = ids.subtracting(store.nodes.lazy.map(\.id))
            if !gone.isEmpty {
                for line in (ChatReading.shared.record(session.id)?.asideLines ?? [:]).values.joined() where gone.contains(line.id) { titles.insert(line.title) }
                for m in session.messages where m.role == .assistant {
                    for c in m.citations ?? [] where c.url == nil && c.nodeID.map(gone.contains) == true { titles.insert(c.title) }
                    for e in CloudLedger.shared.answer(m.id)?.readEntries ?? [] where gone.contains(e.nodeID) { titles.insert(e.title) }
                }
                titles.remove("")
            }
            return Privacy(ids: ids, titles: titles)
        }
    }

    /// The Markdown for the chat open in `session`.
    @MainActor static func markdown(_ session: ChatSession, store: CorpusStore) -> String {
        markdown(session, privacy: Privacy.of(session, store: store))
    }
    @MainActor static func markdown(_ session: ChatSession, privacy: Privacy) -> String {
        let msgs = session.messages.filter { $0.chatID == nil || $0.chatID == session.id }   // only this chat's (as `ChatBoundary.own`, with no log line)
        // ★ Review round 3 — a Private title is taken out of what he and the models wrote (the chat's title, each question,
        // each answer, a search's words), in one pass; AirPad's own lines and wordings are never matched.
        let names = mask(privacy.titles)
        func own(_ s: String) -> String { redact(s, names) }
        #if DEBUG
        let old4 = ChatSession.debugFx3Review4Old   // the control: the code of 81874a9a (app lines and file names not masked)
        #else
        let old4 = false
        #endif
        var out = ["# " + own(session.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines))]
        for m in msgs {
            switch m.role {
            case .user:
                var block = ["**\(questionHeader):** " + own(m.text.trimmingCharacters(in: .whitespacesAndNewlines))]
                if let f = m.attachedFile { block.append("- Attached: \(old4 ? f : own(f))") }   // round 4 — his file's name
                if m.attachedThumb != nil { block.append("- Attached: a picture") }
                if session.olderVersionQuestions.contains(m.id) { block.append("- " + ChatSession.olderVersionNote) }
                if session.isNotSentToClaude(m.id), !answerAfter(m.id, in: msgs).map({ session.isNotSentToClaude($0.id) }).orFalse {
                    block.append("- " + ChatSession.notSentNote)
                }
                out.append(block.joined(separator: "\n"))
            case .activity:
                if let a = m.activity { out.append("- " + activityLine(a, words: own)) }
            case .assistant:
                // Round 4 — AirPad's notices are messages too ("I couldn't find anything about <title> …"): masked the same.
                out.append(answerBlock(m, session: session, msgs: msgs, privacy: privacy, own: old4 && m.provenance?.isAppNotice == true ? { $0 } : own))
            }
        }
        if session.isStreaming || session.pendingUser != nil { out.append(stillWriting) }
        return out.joined(separator: "\n\n") + "\n"
    }

    /// Put it on the clipboard (nothing else: no log, no network).
    @MainActor static func copy(_ session: ChatSession, store: CorpusStore) {
        UIPasteboard.general.string = markdown(session, store: store)
    }

    /// A search row as the transcript shows it: "Searched the web · 5: “words” · Words by the model".
    static func activityLine(_ a: ChatSession.ToolActivity, words: (String) -> String = { $0 }) -> String {
        var s = a.label
        if !a.links.isEmpty { s += " · \(a.links.count)" }
        let d = words(ActivityRow.shownDetail(a))
        if !d.isEmpty { s += ": " + d }
        if let by = a.wordsBy { s += " · " + by.label }
        return s
    }

    private static func answerAfter(_ question: UUID, in msgs: [ChatSession.Message]) -> ChatSession.Message? {
        guard let i = msgs.firstIndex(where: { $0.id == question }) else { return nil }
        let a = msgs[(i + 1)...].first { $0.role != .activity }
        return a?.role == .assistant ? a : nil
    }

    @MainActor private static func answerBlock(_ m: ChatSession.Message, session: ChatSession, msgs: [ChatSession.Message], privacy: Privacy,
                                               own: (String) -> String) -> String {
        let header: String = {
            if m.provenance?.isAppNotice == true { return appHeader }
            if let p = m.provenance, !p.name.isEmpty { return p.name }
            return answerFallbackHeader
        }()
        var lines: [String] = []
        if let note = m.scopeNote { lines.append(own(plain(note))) }   // "Read *<title>* because your words matched it."
        if ChatTranscript.showsNoMatchLine(m) { lines.append(ChatTranscript.noMatchLine) }
        var block = ["**\(header):**"]
        if !lines.isEmpty { block.append(lines.map { "_\($0)_" }.joined(separator: "\n")) }
        block.append(m.declined == true ? AppleChat.declineLine : own(m.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        block.append(contentsOf: underLines(m, session: session, msgs: msgs, privacy: privacy).map { "- " + $0 })
        return block.joined(separator: "\n")
    }

    /// The lines under an answer, in the screen's order (`ChatMessageRow`, case .assistant).
    @MainActor static func underLines(_ m: ChatSession.Message, session: ChatSession, msgs: [ChatSession.Message], privacy: Privacy) -> [String] {
        var u: [String] = []
        if var r = m.readReceipt {
            // A receipt that names a Private entry (or read one in full) says the count wording instead ("Read 1 entry in full").
            let q = ChatReading.shared.question(answering: m.id, chat: session.id)
            let wholeIDs = ((q?.reads ?? []) + (q?.toolReads ?? [])).filter(\.whole).map(\.id)
            if (r.readTitles ?? []).contains(where: { privacy.hides(id: nil, title: $0) }) || wholeIDs.contains(where: { privacy.ids.contains($0) }) {
                r.readTitles = nil
            }
            u.append(plain(ChatTranscript.readReceiptText(r)))
        }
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
                let shown = info.readEntries.filter { !privacy.hides(id: $0.nodeID, title: $0.title) }
                var titles = shown.map { $0.title.isEmpty ? "Untitled" : $0.title }
                let hidden = info.readEntries.count - shown.count
                if hidden > 0 { titles.append(privateCount(hidden)) }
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
                if c.url == nil, privacy.hides(id: c.nodeID, title: c.title) { return "[\(c.index)] " + PrivateLeftOutLine.unknownEntry }
                let t = c.title.isEmpty ? "Untitled" : c.title
                return "[\(c.index)] " + (c.url.map { "\(t) (\($0))" } ?? t)
            }.joined(separator: "; "))
        }
        if m.isPartial == true { u.append(session.isResuming && m.id == session.messages.last?.id ? "Resuming…" : "Stopped early") }
        return u
    }

    /// ★ Review rounds 2–3 (T, 1.7: Copy chat never includes a Private entry's name) — in what he and the models wrote, each
    /// whole, case-insensitive occurrence of a Private entry's title becomes `privateName`: all titles in ONE pass (longest
    /// first in the alternation, so the replacement is never matched again); whole titles only (no letter or digit on
    /// either side); straight and curly apostrophes and quotes, and runs of spaces, count as the same.
    static let privateName = "an entry marked Private"   // DRAFT (T's to rule)
    /// The titles (longest first) and their one regex. ★ Round 4 — fail-closed: no regex (it couldn't be built) → each
    /// title is replaced literally, any case; the text is never returned with a title in it.
    struct Mask { let re: NSRegularExpression?; let titles: [String] }
    static func mask(_ titles: Set<String>) -> Mask {
        let ts = Set(titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        guard !ts.isEmpty else { return Mask(re: nil, titles: []) }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DebugMaskRegexFails") { return Mask(re: nil, titles: ts) }   // the fail-closed row
        #endif
        let alternation = ts.map(loosePattern).joined(separator: "|")
        return Mask(re: try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:" + alternation + ")(?![\\p{L}\\p{N}])", options: [.caseInsensitive]),
                    titles: ts)
    }
    static func redact(_ text: String, _ m: Mask) -> String {
        guard !m.titles.isEmpty else { return text }
        if let re = m.re {
            return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                               withTemplate: NSRegularExpression.escapedTemplate(for: privateName))
        }
        #if DEBUG
        if ChatSession.debugFx3Review4Old { return text }   // the control: 81874a9a returned the text untouched
        #endif
        // Literal, longest first, through a placeholder so the wording put in is never matched again.
        let mark = "\u{E000}"
        var out = text
        for t in m.titles { out = out.replacingOccurrences(of: t, with: mark, options: [.caseInsensitive]) }
        return out.replacingOccurrences(of: mark, with: privateName)
    }
    static func redact(_ text: String, titles: Set<String>) -> String { redact(text, mask(titles)) }
    /// A title as a pattern: apostrophes ' ‘ ’ ʼ alike, quotes " “ ” „ alike, any run of white space as one.
    private static func loosePattern(_ t: String) -> String {
        var out = "", inSpace = false
        for c in t {
            if c.isWhitespace { if !inSpace { out += "\\s+" }; inSpace = true; continue }
            inSpace = false
            switch c {
            case "'", "\u{2018}", "\u{2019}", "\u{02BC}": out += "['\u{2018}\u{2019}\u{02BC}]"
            case "\"", "\u{201C}", "\u{201D}", "\u{201E}": out += "[\"\u{201C}\u{201D}\u{201E}]"
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return out
    }

    /// DRAFT wording (T's to rule): "1 entry marked Private" / "2 entries marked Private".
    static func privateCount(_ n: Int) -> String { n == 1 ? "1 entry marked Private" : "\(n) entries marked Private" }

    /// A Markdown line with its emphasis marks taken out (the receipt's `*Title*`).
    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "*", with: "") }
}

private extension Optional where Wrapped == Bool {
    var orFalse: Bool { self ?? false }
}
