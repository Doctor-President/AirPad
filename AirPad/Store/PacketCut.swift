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
    /// ★ Fix-up 3 (item 2.1, notice) — Private: every entry Claude's history leaves out an exchange for
    /// (`ChatSession.claudePrivateTouch`, the leave-out's own test: reads, tool reads, the ledger, `inFront`, citations), plus
    /// the record's reads and tool reads. So a leave-out without its notice can't happen: the notice is found by the very
    /// test that leaves the messages out. `messages`: the chat's (the bar, the sweeps pass them; [] = the record alone).
    static func gone(_ r: ChatReadingRecord, messages: [ChatSession.Message] = [], nodes: [String: Node]) -> [String: Gone] {
        var out: [String: Gone] = [:]
        for q in r.questions { for read in q.reads + (q.toolReads ?? []) {
            if let n = nodes[read.id] { if n.isPrivate { out[read.id] = .private } }
            else if deleted.contains(read.id) { out[read.id] = .deleted }
        } }
        for id in privateTouch(r, messages: messages, nodes: nodes).entries.keys { out[id] = .private }
        return out
    }
    /// The leave-out's test over this chat, for every entry Private now (the notice, the hold and the log line read it).
    static func privateTouch(_ r: ChatReadingRecord, messages: [ChatSession.Message], nodes: [String: Node])
        -> (exchanges: Set<UUID>, entries: [String: Set<String>]) {
        let privateIDs = Set(nodes.values.lazy.filter(\.isPrivate).map(\.id))
        return ChatSession.claudePrivateTouch(messages.filter { $0.role != .activity }, record: r, privateIDs: privateIDs,
                                              ledger: CloudLedger.shared)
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

    /// Ruling 10's notice, one per entry gone (Private now, or deleted), per chat. ★ Fix-up 3 (item 2.1) — a notice whose entry
    /// is no longer gone (un-marked) is cleared, so marking it Private again asks again: each marking is its own choice (T's
    /// A6b re-mark showed nothing). "removed" stays (those answers are gone). States: pending → shown (on screen) → kept.
    /// `clearing` false (★ review fix fx3 #6: the library's entries aren't in the store yet, or the store has none): an entry
    /// not found Private is not taken as no longer Private, so no answered notice is reset.
    static func noteNotices(_ chatID: UUID, record r: ChatReadingRecord, gone g: [String: Gone], clearing: Bool = true) {
        for (id, _) in g where r.notices?[id] == nil || r.notices?[id] == "cleared" {
            ChatReading.shared.setNotice(chat: chatID, entry: id, state: "pending")
        }
        guard clearing else { return }
        for (id, state) in r.notices ?? [:] where g[id] == nil && state != "removed" && state != "cleared" {
            ChatReading.shared.setNotice(chat: chatID, entry: id, state: "cleared")
        }
    }
    /// ★ Fix-up 3 (item 2.1; T's ruling 12-29 ~23:29: the strict rule stays, the notice says the cost first) — how many of
    /// the chat's messages Claude stops seeing because of this Private entry (the exchanges `claudePrivateExchanges` leaves
    /// out), of how many (questions and answers on screen).
    static func leaveOut(_ session: ChatSession, entry: String) -> (left: Int, total: Int) {
        let shown = session.messages.filter { $0.role == .user || $0.role == .assistant }
        let out = ChatSession.claudePrivateExchanges(session.messages.filter { $0.role != .activity }, record: ChatReading.shared.record(session.id),
                                                     privateIDs: [entry], ledger: CloudLedger.shared)
        return (shown.filter { out.contains($0.id) }.count, shown.count)
    }
    /// ★ Fix-up 3 (item 2.1, notice) — the Private notices that must be ANSWERED (Keep going, Start a new chat, Un-mark) before
    /// a Claude question may go: the entry's leave-out drops at least one message and the notice is unanswered ("pending";
    /// "shown" from the build before counts as unanswered too). Nothing relies on the notice having been on screen. Ids.
    static func unansweredLeaveOut(_ session: ChatSession, store: CorpusStore) -> [String] {
        let notices = ChatReading.shared.record(session.id)?.notices ?? [:]
        return pending(session, store: store).filter { p in
            p.gone == .private && (notices[p.id] == "pending" || notices[p.id] == "shown") && leaveOut(session, entry: p.id).left > 0
        }.map(\.id)
    }

    /// ★ Fix-up 3 (item 2.1, notice) — one content-free line per sweep that finds an entry gone, in the walk-away log T can
    /// copy on TestFlight (Settings › About › Version ×5 › "Leaving the app (testing)" › Copy log): the chat's and the
    /// entry's id prefixes, which lists the leave-out's test found it in, the notice's state, how many messages it leaves
    /// out. No titles, no text. The same line twice in a row for a chat is written once.
    static func logSweep(_ chatID: UUID, record r: ChatReadingRecord, gone g: [String: Gone], messages: [ChatSession.Message],
                         nodes: [String: Node]) {
        guard !g.isEmpty else { loggedSweep[chatID] = nil; return }
        let touch = privateTouch(r, messages: messages, nodes: nodes)
        let notices = ChatReading.shared.record(chatID)?.notices ?? [:]
        let parts = g.keys.sorted().map { id -> String in
            let lists = (touch.entries[id] ?? []).sorted().joined(separator: "+")
            let inRecord = r.questions.contains { q in (q.reads + (q.toolReads ?? [])).contains { $0.id == id } }
            return "entry \(id.prefix(8)) \(g[id] == .deleted ? "deleted" : "private") via \(lists.isEmpty ? (inRecord ? "record" : "-") : lists) notice \(notices[id] ?? "none")"
        }
        let line = "private notice: chat \(chatID.uuidString.prefix(8)) · " + parts.joined(separator: " · ") + " · leaves out \(touch.exchanges.count) message(s)"
        guard loggedSweep[chatID] != line else { return }
        loggedSweep[chatID] = line
        WalkAway.log(line)
    }
    static var loggedSweep: [UUID: String] = [:]

    /// ★ Fix-up 3 (item 1.3, T's ruling "A") — an entry whose copies the sweep cuts (it is Private now, or deleted) is marked
    /// `cut:<id>:<time>`: from then on the chat doesn't hold it — the bar, "What it read" and the carry leave it out — until a
    /// question reads it whole after that time (`ChatReadingRecord.cutEntries`). Un-marking the entry brings nothing back by
    /// itself: its text was cut from the packets and is not sent again on its own.
    static func markCut(_ chatID: UUID, record r: ChatReadingRecord, ids: Dictionary<String, Gone>.Keys) {
        let cut = r.cutEntries
        let now = Date().timeIntervalSince1970
        for id in ids where !cut.contains(id) {
            ChatReading.shared.drop(chat: chatID, key: ChatReadingRecord.cutPrefix + id + ":" + String(format: "%.3f", now))
        }
    }

    /// Review fix fx3 #6 — a notice may be cleared only from a library that has opened and has entries.
    static func canClear(_ store: CorpusStore, _ nodes: [String: Node]) -> Bool {
        #if DEBUG
        if ChatSession.debugFx3ReviewOld { return true }
        #endif
        return !store.libraryOpening && !nodes.isEmpty
    }

    /// The live chat: cut, note pending notices, save.
    static func sweep(_ session: ChatSession, store: CorpusStore) {
        guard let r = ChatReading.shared.record(session.id) else { return }
        let nodes = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let g = gone(r, messages: session.messages, nodes: nodes)
        noteNotices(session.id, record: r, gone: g, clearing: Self.canClear(store, nodes))
        markCut(session.id, record: r, ids: g.keys)   // fix-up 3 (item 1.3)
        logSweep(session.id, record: r, gone: g, messages: session.messages, nodes: nodes)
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
        // ★ Review fix (fx3 #6) — not before the library has opened: with no entries in the store yet, nothing reads as
        // Private and every answered notice would be reset (then asked again at the next sweep).
        #if DEBUG
        let waits = !ChatSession.debugFx3ReviewOld
        #else
        let waits = true
        #endif
        while waits && store.libraryOpening {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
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
            let g = gone(r, messages: chat.messages, nodes: nodes)
            noteNotices(chat.id, record: r, gone: g, clearing: Self.canClear(store, nodes))
            markCut(chat.id, record: r, ids: g.keys)   // fix-up 3 (item 1.3)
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

    /// The pending notices for a chat: (entry id, Private or deleted). `messages`: the chat's (fix-up 3 — the leave-out's test
    /// reads its citations); the session overload passes them.
    static func pending(_ session: ChatSession, store: CorpusStore) -> [(id: String, gone: Gone)] {
        pending(session.id, store: store, messages: session.messages)
    }
    static func pending(_ chatID: UUID, store: CorpusStore, messages: [ChatSession.Message] = []) -> [(id: String, gone: Gone)] {
        guard let r = ChatReading.shared.record(chatID) else { return [] }
        let nodes = Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let g = gone(r, messages: messages, nodes: nodes)
        return (r.notices ?? [:]).filter { $0.value == "pending" || $0.value == "shown" }.keys.sorted().compactMap { id in g[id].map { (id, $0) } }
    }

    /// Draft wordings (T's).
    static func noticeText(_ g: Gone) -> String {
        g == .private ? "This chat read an entry you've since marked Private. Its answers may still mention it."
                      : "This chat read an entry you've since deleted. Its copy is gone from the chat; its answers may still mention it."
    }
    /// ★ Fix-up 3 (item 2.1; T's ruling 12-29 ~23:29) — the Private notice says the cost first, in plain words, then the ways
    /// on (DRAFT wording, T's). `left` of `total` messages Claude will no longer see.
    static func privateNoticeText(left: Int, total: Int) -> String {
        let cost = left >= total
            ? (total == 2 ? "Claude won't see this chat's question and answer from now on."
                          : "Claude won't see any of this chat's \(total) earlier messages from now on.")
            : "Claude won't see \(left) of this chat's \(total) earlier messages from now on."
        return "This chat read an entry you've since marked Private. " + cost + " You can keep going, start a new chat, or un-mark the entry."
    }
    static let waitingLine = "Your question will go once you choose."
    static let keepGoingLabel = "Keep going"
    static let newChatLabel = "Start a new chat"
    static let unmarkLabel = "Un-mark the entry"
    static let keepLabel = "Keep the chat as it is"
    static let removeLabel = "Remove those answers"
}
