import Foundation

/// Chat remembers (Part E; design note item 8, ruling 10) — take one entry's copy out of a packet a question carried, by
/// the number it had in that packet. Its block in ENTRIES READ IN FULL, its line in ENTRIES ON THIS TOPIC and its blocks in
/// PASSAGES each become one line, "[n] (taken out of this chat)", so the number is retired and every other number still
/// points where it did. Nothing of the entry (title, text, date) is left. Deterministic: the same packet and numbers give
/// the same bytes, so a Claude chat's cache is rewritten once from that message on, then holds.
enum PacketCut {
    static func line(_ n: Int) -> String { "[\(n)] (taken out of this chat)" }

    /// Section headings a packet uses (`LibrarianState.buildAskContext`, Claude's read_entry block, computed facts).
    private static let headings = ["ENTRIES READ IN FULL", "ENTRIES YOU READ WITH read_entry", "ENTRIES ON THIS TOPIC:",
                                   "PASSAGES:", "COMPUTED FACTS", "ENTRIES THIS CHAT HOLDS"]

    /// ★ Review fix 9 (s65) — an entry's block ends only at the packet builder's real block boundary: the next block's
    /// header (`[n] <title> · <ownership> · <date>…`, the first line after the section heading or right after the builder's
    /// separator — a blank line, "———" (whole entries) or "---" (passages), a blank line), the section's end, or the end of
    /// the material (the turn line and the question are never part of a block). A body line that is "---" or starts with
    /// "[n]" (a footnote list) no longer ends the cut. (Before, the rest of a removed entry's text after such a line was
    /// left in the packet, and a removed last block swallowed the turn line and the question.)
    static func remove(_ numbers: Set<Int>, from packet: String) -> String {
        guard !numbers.isEmpty, !packet.isEmpty else { return packet }
        let end = materialEnd(packet)
        let material = packet[..<end], tail = packet[end...]
        // Split into sections at each heading (a heading starts a line, at the start or after a blank line).
        let lines = material.split(separator: "\n", omittingEmptySubsequences: false)
        var sections: [[Substring]] = []
        var current: [Substring] = []
        for (i, raw) in lines.enumerated() {
            let heading = headings.contains(where: { raw.hasPrefix($0) }) && (i == 0 || lines[i - 1].isEmpty)
            if heading, !current.isEmpty { sections.append(current); current = [] }
            current.append(raw)
        }
        if !current.isEmpty { sections.append(current) }
        return sections.map { cutSection($0, numbers) }.joined(separator: "\n") + tail
    }

    /// Where a packet's material ends: the Claude turn line before "Question: " (`ClaudeChat.message`), a small model's
    /// "END OF NOTES" line, else the last "Question: ". Everything from there on is never cut.
    static func materialEnd(_ p: String) -> String.Index {
        if let r = p.range(of: "\n\n(Today is ", options: .backwards),
           p[r.lowerBound...].range(of: #"^\n\n\(Today is [^\n]*\)\n\nQuestion: "#, options: .regularExpression) != nil { return r.lowerBound }
        if let r = p.range(of: "\nEND OF NOTES", options: .backwards) { return r.lowerBound }
        if let r = p.range(of: "\n\nQuestion: ", options: .backwards) { return r.lowerBound }
        return p.endIndex
    }

    private static func number(at s: Substring) -> Int? {
        guard s.hasPrefix("["), let close = s.firstIndex(of: "]") else { return nil }
        return Int(s[s.index(after: s.startIndex)..<close])
    }
    private static func isSeparator(_ s: Substring) -> Bool { s == "———" || s == "---" }
    /// A block header as the builder writes it: "[n] " then a title, " · " ownership, " · " date.
    private static func isHeader(_ s: Substring) -> Bool {
        guard number(at: s) != nil, let close = s.firstIndex(of: "]") else { return false }
        let rest = s[s.index(after: close)...]
        return rest.hasPrefix(" ") && rest.components(separatedBy: " · ").count >= 3
    }
    /// A small model's turn line inside the notes (after a blank line): it isn't part of the block above it.
    private static func isTurnLine(_ s: Substring) -> Bool { s.hasPrefix("In this message, ") || s.hasPrefix("This message carries") }

    private static func cutSection(_ lines: [Substring], _ numbers: Set<Int>) -> String {
        guard let head = lines.first else { return "" }
        if head.hasPrefix("ENTRIES ON THIS TOPIC:") {
            // One line per entry.
            return lines.map { l in number(at: l).map { numbers.contains($0) ? line($0) : String(l) } ?? String(l) }
                .joined(separator: "\n")
        }
        let isBlocks = head.hasPrefix("ENTRIES READ IN FULL") || head.hasPrefix("ENTRIES YOU READ WITH read_entry") || head.hasPrefix("PASSAGES:")
            || head.hasPrefix("ENTRIES THIS CHAT HOLDS")   // review s67 5 — the held material carried again
        guard isBlocks else { return lines.joined(separator: "\n") }
        let body = Array(lines.dropFirst())
        // The builder's block starts: the first line, or a header right after "", separator, "".
        var starts: [Int] = []
        for (i, l) in body.enumerated() where isHeader(l) {
            if i == 0 || (i >= 3 && body[i - 1].isEmpty && isSeparator(body[i - 2]) && body[i - 3].isEmpty) { starts.append(i) }
        }
        guard let first = starts.first else { return lines.joined(separator: "\n") }
        var out: [Substring] = [head] + body[0..<first]
        for (k, st) in starts.enumerated() {
            let last = k + 1 == starts.count
            var stop = last ? body.count : starts[k + 1] - 3
            // A small model's turn line after the last block stays.
            if last, let t = ((st + 1)..<body.count).first(where: { body[$0 - 1].isEmpty && isTurnLine(body[$0]) }) { stop = t - 1 }
            if let n = number(at: body[st]), numbers.contains(n) {
                // The block becomes one line; blank lines that ended it stay where they were.
                var trailing = stop
                while trailing > st + 1, body[trailing - 1].isEmpty { trailing -= 1 }
                out.append(Substring(line(n)))
                out += body[trailing..<stop]
            } else {
                out += body[st..<stop]
            }
            if last { out += body[stop..<body.count] } else { out += body[stop..<starts[k + 1]] }   // the separator, as it was
        }
        return out.joined(separator: "\n")
    }
}


/// Chat remembers (Part E) — what a chat holds, what the user took back, and ruling 10's sweep. One place decides which
/// copies a saved chat keeps: an entry the user dropped, or one since marked Private or deleted, is cut out of every packet
/// that carried it (by the number it had there), its pictures leave the record, and a Private / deleted one gets a one-time
/// notice on the chat. Idempotent: run when a chat opens, before each question, over every saved chat at launch, and after
/// a delete (a released build can save its older memory of `chats.json` back; the next sweep cuts again).
@MainActor
enum ChatCopies {
    enum Gone: String { case `private`, deleted }
    /// Posted when an entry is marked Private or not, deleted, or another device's changes arrive: sweep the chats.
    static let changed = Notification.Name("ChatCopies.changed")
    /// Entries known to be deleted (the library's tombstones, and this device's deletes). Only these count as deleted.
    static var deleted: Set<String> = []

    /// Entries the chat read that are now Private or deleted (id → which).
    static func gone(_ r: ChatReadingRecord, nodes: [String: Node]) -> [String: Gone] {
        var out: [String: Gone] = [:]
        for q in r.questions { for read in q.reads + (q.toolReads ?? []) {
            if let n = nodes[read.id] { if n.isPrivate { out[read.id] = .private } }
            else if deleted.contains(read.id) { out[read.id] = .deleted }
        } }
        return out
    }

    /// The saved messages with every removed entry's copy cut out (nil when nothing changes).
    nonisolated static func cut(_ msgs: [ChatSession.Message], record r: ChatReadingRecord, remove: Set<String>,
                                droppedFiles: Set<String>) -> [ChatSession.Message]? {
        guard !remove.isEmpty || !droppedFiles.isEmpty else { return nil }
        var out = msgs, changed = false
        var previous: ChatReadingRecord.Question? = nil
        for i in out.indices where out[i].role == .user {
            let q = r.question(out[i].id)
            defer { previous = q }
            guard let packet = out[i].modelText, let q else { continue }
            // A file whose text was the message's material: dropping it leaves the question as typed.
            if let files = q.files, files.contains(where: { !$0.whole && droppedFiles.contains($0.sha) }) {
                out[i].modelText = nil; out[i].systemPrompt = nil; changed = true; continue
            }
            var numbers = Set(q.reads.filter { remove.contains($0.id) }.compactMap(\.n))
            numbers.formUnion((previous?.toolReads ?? []).filter { remove.contains($0.id) }.compactMap(\.n))
            guard !numbers.isEmpty else { continue }
            let cutText = PacketCut.remove(numbers, from: packet)
            if cutText != packet { out[i].modelText = cutText; changed = true }
        }
        return changed ? out : nil
    }

    /// The live chat: cut, note pending notices, save.
    static func sweep(_ session: ChatSession, store: CorpusStore) {
        guard let r = ChatReading.shared.record(session.id) else { return }
        let nodes = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let g = gone(r, nodes: nodes)
        for (id, _) in g where r.notices?[id] == nil { ChatReading.shared.setNotice(chat: session.id, entry: id, state: "pending") }
        let dropped = Set((r.dropped ?? []).compactMap { $0.hasPrefix("entry:") ? String($0.dropFirst(6)) : nil })
        let files = Set((r.dropped ?? []).compactMap { $0.hasPrefix("file:") ? String($0.dropFirst(5)) : nil })
        if let cut = cut(session.messages, record: r, remove: dropped.union(g.keys), droppedFiles: files) {
            session.replaceMessagesForCopies(cut)
            session.flush()
        }
        ChatReading.shared.forgetPictures(chat: session.id, of: dropped.union(g.keys))
    }

    /// Every saved chat (launch, after a delete). The live chat is swept by its own session.
    static func sweepAll(_ chats: ChatStore, store: CorpusStore, except live: UUID?) async {
        deleted.formUnion(await store.tombstonedIDs())
        // Review fix 15 — the device ledger's packet ids copied into the sidecar once (design §7), so a second device knows
        // what those questions read; and the week-gone prune of records whose chat is no longer in chats.json.
        await chats.loadIfNeeded()
        await ChatReading.shared.loadIfNeeded()
        for chat in chats.chats {
            for m in chat.messages where m.role == .user && m.modelText != nil {
                if let ids = CloudLedger.shared.packet(m.id), !ids.isEmpty { ChatReading.shared.adoptLedger(chat: chat.id, question: m.id, ids: ids) }
            }
        }
        if !chats.chats.isEmpty { ChatReading.shared.pruneGone(existing: Set(chats.chats.map(\.id.uuidString))) }
        let nodes = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var any = false
        for chat in chats.chats where chat.id != live {
            guard let r = ChatReading.shared.record(chat.id) else { continue }
            let g = gone(r, nodes: nodes)
            for (id, _) in g where r.notices?[id] == nil { ChatReading.shared.setNotice(chat: chat.id, entry: id, state: "pending") }
            let dropped = Set((r.dropped ?? []).compactMap { $0.hasPrefix("entry:") ? String($0.dropFirst(6)) : nil })
            let files = Set((r.dropped ?? []).compactMap { $0.hasPrefix("file:") ? String($0.dropFirst(5)) : nil })
            if let cut = cut(chat.messages, record: r, remove: dropped.union(g.keys), droppedFiles: files) {
                var c = chat; c.messages = cut; chats.replaceMessages(c); any = true
            }
            ChatReading.shared.forgetPictures(chat: chat.id, of: dropped.union(g.keys))
        }
        if any { await chats.save() }
    }

    /// Ruling 10's two choices. "Remove those answers" (review s67 11: what the label says): the exchanges that read the
    /// entry or whose answer cites it go from the saved chat, with their questions; the entry leaves the record. The other
    /// exchanges it was in front of stay on screen and stay out of what is sent, by the rule "Keep the chat as it is" uses
    /// (their record has it, or no record at or after its first read). Where it was first read — worked out BEFORE anything
    /// is deleted or stripped — is kept as a `firstread:` tombstone, so that rule still works once the reader is gone.
    static func choose(_ session: ChatSession, entry: String, remove: Bool) {
        ChatReading.shared.setNotice(chat: session.id, entry: entry, state: remove ? "removed" : "kept")
        guard remove, let r = ChatReading.shared.record(session.id) else { return }
        let msgs = session.messages
        let leftOut = ChatSession.claudePrivateExchanges(msgs, record: r, privateIDs: [entry], ledger: CloudLedger.shared)
        var drop = Set<UUID>()
        for (i, m) in msgs.enumerated() where m.role == .user {
            let readIt = r.question(m.id).map { q in (q.reads + (q.toolReads ?? [])).contains { $0.id == entry } } ?? false
            var j = i + 1
            var answers: [UUID] = []
            while j < msgs.count, msgs[j].role != .user { answers.append(msgs[j].id); j += 1 }
            let cites = msgs[(i + 1)..<j].contains { a in a.role == .assistant && (a.citations ?? []).contains { $0.nodeID == entry } }
            if readIt || cites { drop.insert(m.id); drop.formUnion(answers) }
        }
        if let first = msgs.firstIndex(where: { leftOut.contains($0.id) }) {
            // The last QUESTION kept before it (an activity row or a declined answer isn't in the history the rule reads).
            let anchor = msgs[..<first].last(where: { $0.role == .user }).map(\.id.uuidString) ?? ChatSession.firstReadStart
            ChatReading.shared.drop(chat: session.id, key: ChatSession.firstReadPrefix + entry + ":" + anchor)
        }
        session.removeMessagesForCopies(drop)
        ChatReading.shared.forgetEntry(chat: session.id, entry: entry)
        session.flush()
    }

    /// The pending notices for a chat: (entry id, Private or deleted).
    static func pending(_ chatID: UUID, store: CorpusStore) -> [(id: String, gone: Gone)] {
        guard let r = ChatReading.shared.record(chatID) else { return [] }
        let nodes = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let g = gone(r, nodes: nodes)
        return (r.notices ?? [:]).filter { $0.value == "pending" }.keys.sorted().compactMap { id in g[id].map { (id, $0) } }
    }

    /// Draft wordings (T's).
    static func noticeText(_ g: Gone) -> String {
        g == .private ? "This chat read an entry you've since marked Private. Its answers may still mention it."
                      : "This chat read an entry you've since deleted. Its copy is gone from the chat; its answers may still mention it."
    }
    static let keepLabel = "Keep the chat as it is"
    static let removeLabel = "Remove those answers"
}
