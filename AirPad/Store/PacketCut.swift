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
                                   "PASSAGES:", "COMPUTED FACTS"]

    static func remove(_ numbers: Set<Int>, from packet: String) -> String {
        guard !numbers.isEmpty, !packet.isEmpty else { return packet }
        // Split into sections at each heading (a heading starts a line).
        var sections: [String] = []
        var current: [Substring] = []
        for raw in packet.split(separator: "\n", omittingEmptySubsequences: false) {
            if headings.contains(where: { raw.hasPrefix($0) }), !current.isEmpty {
                sections.append(current.joined(separator: "\n")); current = []
            }
            current.append(raw)
        }
        if !current.isEmpty { sections.append(current.joined(separator: "\n")) }
        return sections.map { cutSection($0, numbers) }.joined(separator: "\n")
    }

    private static func number(at s: Substring) -> Int? {
        guard s.hasPrefix("["), let close = s.firstIndex(of: "]") else { return nil }
        return Int(s[s.index(after: s.startIndex)..<close])
    }

    private static func cutSection(_ section: String, _ numbers: Set<Int>) -> String {
        let lines = section.split(separator: "\n", omittingEmptySubsequences: false)
        guard let head = lines.first else { return section }
        if head.hasPrefix("ENTRIES ON THIS TOPIC:") {
            // One line per entry.
            return lines.map { l in number(at: l).map { numbers.contains($0) ? line($0) : String(l) } ?? String(l) }
                .joined(separator: "\n")
        }
        let isBlocks = head.hasPrefix("ENTRIES READ IN FULL") || head.hasPrefix("ENTRIES YOU READ WITH read_entry") || head.hasPrefix("PASSAGES:")
        guard isBlocks else { return section }
        // Blocks start at a line "[n] …" and run to the next block's start or the section's end; separators ("———", "---")
        // between blocks stay where they are.
        var out: [String] = [String(head)]
        var skipping = false
        for l in lines.dropFirst() {
            if let n = number(at: l) {
                skipping = numbers.contains(n)
                out.append(skipping ? line(n) : String(l))
                continue
            }
            let isSeparator = l == "———" || l == "---"
            if isSeparator { skipping = false; out.append(String(l)); continue }
            if !skipping { out.append(String(l)) }
        }
        // A cut block leaves its trailing blank line before a separator; keep the layout as it was otherwise.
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

    /// Ruling 10's two choices. "Remove those answers": the exchange that read it and every answer citing it go from the
    /// saved chat (with their questions), and the entry leaves the record, so the rest of the chat is carried again.
    static func choose(_ session: ChatSession, entry: String, remove: Bool) {
        ChatReading.shared.setNotice(chat: session.id, entry: entry, state: remove ? "removed" : "kept")
        guard remove, let r = ChatReading.shared.record(session.id) else { return }
        var drop = Set<UUID>()
        let msgs = session.messages
        for (i, m) in msgs.enumerated() where m.role == .user {
            let readIt = r.question(m.id).map { q in (q.reads + (q.toolReads ?? [])).contains { $0.id == entry } } ?? false
            var j = i + 1
            var answers: [UUID] = []
            while j < msgs.count, msgs[j].role != .user { answers.append(msgs[j].id); j += 1 }
            let cites = msgs[(i + 1)..<j].contains { a in a.role == .assistant && (a.citations ?? []).contains { $0.nodeID == entry } }
            if readIt || cites { drop.insert(m.id); drop.formUnion(answers) }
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
