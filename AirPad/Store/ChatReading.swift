import Foundation
import Observation

/// Chat remembers (Part B; design note item 7) — what each chat read, kept in a synced sidecar `chat_reading.json` at
/// the library root. The 11-15 format rule holds for `chats.json`: no new field goes there (released builds rewrite it
/// from memory and drop what they don't know). Released builds never read or write this file, so a chat they continue
/// simply has questions with no record here: this build then carries those questions as typed and says so.
///
/// Per chat: the library switch (Part C), the tool list it started with (Part D), what the user dropped and the notices
/// shown (Part E). Per question (keyed by the user message's id): the entries its packet read (whole or as a summary, the
/// number each carried, when it was read and the entry's modified date then), the pictures and files it sent, and the
/// numbers its answer's marks stand for. Merged per chat, then per question (`AggregateMerge`, as `chats.json`).
/// Pictures' and files' bytes are not here: they stay in this device's cache folder (`ChatCarryCache`); a device
/// without them carries the message without them and says so.
struct ChatReadingRecord: Codable, Equatable, Sendable {
    var id: String                          // the chat's id
    var libraryOn: Bool? = nil              // Part C — the chat's library switch (nil: the new-chat default applies)
    var tools: String? = nil                // Part D — the tool list the chat's cache was written with
    var dropped: [String]? = nil            // Part E — keys the user took back ("entry:<id>", "file:<sha>", "pic:<sha>")
    var notices: [String: String]? = nil    // Part E — entry id → "shown" | "kept" | "removed" (ruling 10)
    var setAside: [String]? = nil           // Part B/F — entries kept as one line each (the ceiling / a small model's room)
    /// Review fix R2-4 — the Claude ceiling's set-aside lines, snapshotted when the question was set aside (question id →
    /// its entries' number, title and summary then): the carried line is rendered from this, so an edit or re-enrichment of
    /// the entry never moves the cached front.
    var asideLines: [String: [AsideLine]]? = nil
    var summary: String? = nil              // Part F — Apple's model: the earlier part of the chat as a short summary
    var questions: [Question] = []
    var updated: Double = 0
    /// Review fix 8 — when each chat-level choice was last set, so two devices' edits merge by "the newer wins" per field.
    var libraryOnAt: Double? = nil
    var noticesAt: [String: Double]? = nil
    var summaryAt: Double? = nil
    /// Review fix 15 — when this device first found the record's chat missing from chats.json (the record is pruned once the
    /// chat has been gone a week; a chat that comes back clears it).
    var goneSince: Double? = nil

    struct Question: Codable, Equatable, Sendable {
        var id: String                      // the user message's id
        var reads: [Read] = []
        var pictures: [Picture]? = nil
        var files: [File]? = nil
        var answer: String? = nil           // the answer's message id
        var marks: [String: Int]? = nil     // the answer's shown number → the number in the material it was written from
        /// Part D — entries Claude read with read_entry while answering (carried in the next question's message).
        var toolReads: [Read]? = nil
        /// Part C — asked with "Ask without them" (a re-ask keeps the choice). Was `Message.askedWithoutLibrary` in chats.json.
        var withoutLibrary: Bool? = nil
        /// Review fix 8 — when this question's record last changed (two devices' records of one question: the newer wins).
        var updated: Double? = nil
        /// Part K (K2) — what the Private check left out of this question's requests by itself: one Private entry id per
        /// item ("" when the entry is unknown). The answer's quiet line counts them; the entries are named on the device.
        var leftOut: [String]? = nil
        /// ★ s68 (T's check, step 13) — Private entries AirPad's own selection would have sent or listed for this question
        /// had they not been Private (the first pass, Claude's search_library): they were never gathered, so the check had
        /// nothing to leave out. Entry ids, once each, on this device's line only; never read for a request.
        var unsent: [String]? = nil
        /// ★ Review fix R3-6 — what the Private check cut from this question's carried packet (entry numbers), and whether
        /// it now goes as typed: kept, so later requests carry it cut without matching again (and the line shows once).
        var cut: [Int]? = nil
        var asTyped: Bool? = nil
        /// ★ Review s67 5 — every entry this exchange's request put in front of the model, on every route and model: read
        /// for it, carried or held (the held block too), read by tool, cited by its answer (and, transitively, whatever the
        /// exchanges it carried had in front of them). Nil: asked on a build that kept no such record.
        var inFront: [String]? = nil
    }
    struct AsideLine: Codable, Equatable, Sendable {
        var id: String                      // entry id
        var n: Int? = nil                   // the number it carried
        var title: String
        var summary: String                 // trimmed, ≤ 160 characters (what the line shows)
    }
    struct Read: Codable, Equatable, Sendable {
        var id: String                      // entry id
        var whole: Bool                     // read in full (false: a passage or its one-line summary)
        var n: Int? = nil                   // the number it carried in the packet ([n])
        var at: Double                      // when it was read (seconds since 1970)
        var mod: Double? = nil              // the entry's modified date when it was read
    }
    struct Picture: Codable, Equatable, Sendable {
        var sent: String                    // SHA-256 of the bytes sent (the cache file's name)
        var source: String                  // SHA-256 of the original file
        var node: String? = nil             // the entry it came from (nil: attached)
        var label: String
        var type: String                    // image/jpeg | image/png
        var w: Int
        var h: Int
        var dHash: UInt64? = nil
    }
    struct File: Codable, Equatable, Sendable {
        var sha: String                     // SHA-256 of the file (the cache file's name)
        var name: String
        var kind: String                    // pdf | text
        var pages: Int? = nil
        var whole: Bool                     // sent whole as a document block (else its text was in the message)
    }

    /// ★ Fix-up 3 (item 1.3) — `dropped` key "cut:<entry id>:<time>": the sweep cut the entry's copies from this chat (it went
    /// Private or was deleted) at that time; it is not held again until a question reads it whole after that (`ChatCopies.markCut`).
    /// Kept as a time, never removed: `dropped` merges across devices as a union, so a removed key would come back.
    static let cutPrefix = "cut:"
    /// Entries the sweep cut and nothing has read whole since.
    var cutEntries: Set<String> {
        var cutAt: [String: Double] = [:]
        for k in dropped ?? [] where k.hasPrefix(Self.cutPrefix) {
            let rest = k.dropFirst(Self.cutPrefix.count)
            guard let colon = rest.lastIndex(of: ":"), let t = Double(rest[rest.index(after: colon)...]) else { continue }
            let id = String(rest[..<colon])
            cutAt[id] = max(cutAt[id] ?? 0, t)
        }
        guard !cutAt.isEmpty else { return [] }
        var readAt: [String: Double] = [:]
        for q in questions { for r in q.reads + (q.toolReads ?? []) where r.whole && cutAt[r.id] != nil { readAt[r.id] = max(readAt[r.id] ?? -1, r.at) } }
        return Set(cutAt.filter { $0.value > (readAt[$0.key] ?? -1) }.keys)
    }

    func question(_ id: UUID) -> Question? { questions.first { $0.id == id.uuidString } }
    func question(forKey key: String) -> Question? { questions.first { $0.id == key } }

    /// ★ Review fix 8 — two devices' records of one chat, merged so neither loses the other's: questions united by id (per
    /// question the newer record wins); what the user took back (`dropped`) and what was set aside united; the library
    /// switch, each notice choice and Apple's summary by their own timestamps (the newer wins).
    /// ★ Review fix R2-9 — a tie (equal or missing stamps) is broken the same way on every device, never "keep mine": a
    /// question — the record with more reads wins, then the one whose bytes sort first; the switch — off wins; a notice —
    /// the stronger choice (removed > kept > shown > the rest); the summary and the tool list — the one that sorts first.
    /// So merged(a, b) and merged(b, a) agree on every field (two devices converge).
    static func merged(_ a: ChatReadingRecord, _ b: ChatReadingRecord) -> ChatReadingRecord {
        var out = a
        var qs = a.questions
        for qb in b.questions {
            if let i = qs.firstIndex(where: { $0.id == qb.id }) {
                let qa = qs[i]
                if Self.wins(qb, over: qa) { qs[i] = qb }
                // ★ Review s67 8 — what was in front of the model only ever grows: a device's later tool read must not be lost
                // to the other device's older copy that changed later (a cut, a picture forgotten). United, in a stable order.
                if qa.inFront != nil || qb.inFront != nil {
                    qs[i].inFront = Array(Set(qa.inFront ?? []).union(qb.inFront ?? [])).sorted()
                }
                var tool = qs[i].toolReads ?? []
                for r in (qa.toolReads ?? []) + (qb.toolReads ?? []) where !tool.contains(where: { $0.id == r.id }) { tool.append(r) }
                if !tool.isEmpty { qs[i].toolReads = tool.sorted { $0.id < $1.id } }
            } else { qs.append(qb) }
        }
        out.questions = qs
        func union(_ x: [String]?, _ y: [String]?) -> [String]? {
            var u = x ?? []
            for k in y ?? [] where !u.contains(k) { u.append(k) }
            return u.isEmpty ? nil : u.sorted()   // R2-9 — the same order whichever side starts
        }
        out.dropped = union(a.dropped, b.dropped)
        out.setAside = union(a.setAside, b.setAside)
        // R2-4 — set-aside snapshots united; the same question snapshotted on two devices keeps the one that sorts first.
        var lines = a.asideLines ?? [:]
        for (k, v) in b.asideLines ?? [:] {
            if let mine = lines[k] { if stableBytes(v) < stableBytes(mine) { lines[k] = v } } else { lines[k] = v }
        }
        out.asideLines = lines.isEmpty ? nil : lines
        let la = a.libraryOnAt ?? 0, lb = b.libraryOnAt ?? 0
        if b.libraryOn != nil, a.libraryOn == nil || lb > la || (lb == la && b.libraryOn == false && a.libraryOn == true) {
            out.libraryOn = b.libraryOn; out.libraryOnAt = b.libraryOnAt
        }
        let sa = a.summaryAt ?? 0, sb = b.summaryAt ?? 0
        if b.summary != nil || b.summaryAt != nil,
           (a.summary == nil && a.summaryAt == nil) || sb > sa || (sb == sa && (b.summary ?? "") < (a.summary ?? "")) {
            out.summary = b.summary; out.summaryAt = b.summaryAt
        }
        var notices = a.notices ?? [:], at = a.noticesAt ?? [:]
        func strength(_ v: String) -> Int { ["removed": 3, "kept": 2, "shown": 1][v] ?? 0 }
        for (k, v) in b.notices ?? [:] {
            let tb = b.noticesAt?[k] ?? 0, ta = at[k] ?? 0
            let tie = tb == ta && notices[k].map { strength(v) > strength($0) || (strength(v) == strength($0) && v < $0) } == true
            if notices[k] == nil || tb > ta || tie { notices[k] = v; if tb > 0 { at[k] = tb } }
        }
        out.notices = notices.isEmpty ? nil : notices
        out.noticesAt = at.isEmpty ? nil : at
        out.tools = [a.tools, b.tools].compactMap { $0 }.min()
        out.updated = max(a.updated, b.updated)
        return out
    }
    /// R2-9 — does question record `x` win over `y`? The newer stamp; on a tie more reads (and tool reads), then the one
    /// whose bytes sort first (a stable content order, the same on every device).
    static func wins(_ x: Question, over y: Question) -> Bool {
        let tx = x.updated ?? 0, ty = y.updated ?? 0
        if tx != ty { return tx > ty }
        let rx = x.reads.count + (x.toolReads?.count ?? 0), ry = y.reads.count + (y.toolReads?.count ?? 0)
        if rx != ry { return rx > ry }
        return stableBytes(x) < stableBytes(y)
    }
    private static func stableBytes<V: Encodable>(_ v: V) -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

@MainActor @Observable
final class ChatReading {
    static let shared = ChatReading()
    static let fileName = "chat_reading.json"

    private(set) var records: [String: ChatReadingRecord] = [:]
    @ObservationIgnored private let service = iCloudDriveService()
    @ObservationIgnored private var didSetup = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var syncObserver: NSObjectProtocol?
    #if DEBUG
    /// Self-tests run on records in memory only (no file).
    @ObservationIgnored var debugInMemory = false
    #endif

    func loadIfNeeded() async {
        guard !didSetup else { return }
        didSetup = true
        await service.setup()
        guard await service.isAvailable else { return }
        await reload()
        syncObserver = NotificationCenter.default.addObserver(forName: .librarySyncChanged, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?["files"] as? Set<String>)?.contains(ChatReading.fileName) == true else { return }
            MainActor.assumeIsolated { guard let self else { return }; Task { await self.reload() } }
        }
    }

    private func reload() async {
        #if DEBUG
        if debugInMemory { return }
        #endif
        guard let data = try? await service.loadChatReading(),
              let list = try? JSONDecoder().decode([ChatReadingRecord].self, from: data) else { return }
        mergeIncoming(list)
    }
    /// ★ Review fix 8 — what another device wrote joins what this one holds, record by record (`ChatReadingRecord.merged`):
    /// nothing of either is dropped. (Before: a newer record in memory replaced the disk's whole, and the next save wrote
    /// over the other device's questions.) A chat this device removed stays removed.
    func mergeIncoming(_ list: [ChatReadingRecord]) {
        var out = records
        for r in list where !removed.contains(r.id) {
            out[r.id] = out[r.id].map { ChatReadingRecord.merged($0, r) } ?? r
        }
        if out != records { records = out }
    }
    /// Chats whose record this device removed (a deleted chat, the week-gone prune): never merged back in this run.
    @ObservationIgnored private var removed = Set<String>()

    // MARK: - Reading

    func record(_ chatID: UUID) -> ChatReadingRecord? { records[chatID.uuidString] }
    /// The record of the question a user message asked (any chat).
    func question(_ userMessageID: UUID) -> ChatReadingRecord.Question? {
        let key = userMessageID.uuidString
        for r in records.values { if let q = r.questions.first(where: { $0.id == key }) { return q } }
        return nil
    }
    /// The highest number any material in this chat carried (new material is numbered after it).
    func maxNumber(_ chatID: UUID) -> Int {
        record(chatID)?.questions.flatMap { ($0.reads + ($0.toolReads ?? [])).compactMap(\.n) }.max() ?? 0   // fix 10: tool reads too
    }

    // MARK: - Writing

    private func edit(_ chatID: UUID, _ change: (inout ChatReadingRecord) -> Void) {
        var r = records[chatID.uuidString] ?? ChatReadingRecord(id: chatID.uuidString)
        change(&r)
        r.updated = Date().timeIntervalSince1970
        records[chatID.uuidString] = r
        scheduleSave()
    }
    private func editQuestion(_ chatID: UUID, _ questionID: UUID, _ change: (inout ChatReadingRecord.Question) -> Void) {
        let now = Date().timeIntervalSince1970
        edit(chatID) { r in
            if let i = r.questions.firstIndex(where: { $0.id == questionID.uuidString }) { change(&r.questions[i]); r.questions[i].updated = now }
            else { var q = ChatReadingRecord.Question(id: questionID.uuidString); change(&q); q.updated = now; r.questions.append(q) }
        }
    }

    func noteQuestion(chat: UUID, question: UUID, reads: [ChatReadingRecord.Read], pictures: [ModelPicture], files: [(ModelDocument, Bool)]) {
        for p in pictures { ChatCarryCache.put(p.data, key: p.sentHash) }
        for (f, _) in files { ChatCarryCache.put(f.data, key: f.sha256) }
        editQuestion(chat, question) { q in
            q.reads = reads
            q.pictures = pictures.isEmpty ? nil : pictures.map {
                .init(sent: $0.sentHash, source: $0.sourceHash, node: $0.nodeID, label: $0.label, type: $0.mediaType, w: $0.width, h: $0.height, dHash: $0.dHash)
            }
            q.files = files.isEmpty ? nil : files.map { .init(sha: $0.0.sha256, name: $0.0.name, kind: $0.0.kind.rawValue, pages: $0.0.pageCount, whole: $0.1) }
        }
    }
    /// Part C — a small model's library question: the entries its packet carried (no pictures or files are kept for it).
    func noteReads(chat: UUID, question: UUID, reads: [ChatReadingRecord.Read]) {
        guard !reads.isEmpty else { return }
        editQuestion(chat, question) { $0.reads = reads }
    }
    /// Part C — the entries the chat's questions read whole (and Claude's read_entry reads), newest first, minus dropped.
    func heldWhole(_ chatID: UUID) -> [String] {
        guard let r = record(chatID) else { return [] }
        let dropped = Set(r.dropped ?? []).union(r.cutEntries.map { "entry:" + $0 })   // fix-up 3 (item 1.3)
        var seen = Set<String>(), out: [String] = []
        for q in r.questions.reversed() {
            for read in (q.toolReads ?? []) + q.reads where read.whole && !dropped.contains("entry:" + read.id) {
                if seen.insert(read.id).inserted { out.append(read.id) }
            }
        }
        return out
    }
    /// Part E — pictures of entries taken out of the chat leave its record (their bytes stay in the cache, unused).
    func forgetPictures(chat: UUID, of entries: Set<String>) {
        guard !entries.isEmpty, let r = record(chat),
              r.questions.contains(where: { q in (q.pictures ?? []).contains { $0.node.map(entries.contains) == true } }) else { return }
        let now = Date().timeIntervalSince1970
        edit(chat) { r in
            for i in r.questions.indices {
                let kept = (r.questions[i].pictures ?? []).filter { !($0.node.map(entries.contains) ?? false) }
                let next = kept.isEmpty ? nil : kept
                if next != r.questions[i].pictures { r.questions[i].pictures = next; r.questions[i].updated = now }
            }
        }
    }
    /// Part E (ruling 10, "Remove those answers") — the entry leaves every question's record of this chat.
    func forgetEntry(chat: UUID, entry: String) {
        let now = Date().timeIntervalSince1970
        edit(chat) { r in
            for i in r.questions.indices {
                let before = r.questions[i]
                r.questions[i].reads.removeAll { $0.id == entry }
                if r.questions[i].toolReads != nil { r.questions[i].toolReads!.removeAll { $0.id == entry } }
                if r.questions[i] != before { r.questions[i].updated = now }
            }
        }
    }
    /// Part E — what the chat is holding (ruling 9: entries, files and pictures), minus what the user took back.
    /// `exists` filters out entries now Private or deleted (their copies are cut by the sweep).
    struct Holding: Equatable {
        var entries: [String] = []                              // entry ids, first read first
        var files: [(sha: String, name: String)] = []
        var pictures: [(sent: String, label: String)] = []      // attached pictures (an entry's go with the entry)
        var isEmpty: Bool { entries.isEmpty && files.isEmpty && pictures.isEmpty }
        static func == (a: Holding, b: Holding) -> Bool {
            a.entries == b.entries && a.files.map(\.sha) == b.files.map(\.sha) && a.pictures.map(\.sent) == b.pictures.map(\.sent)
        }
    }
    /// Review s67 1 — `leftOut`: questions whose exchange no longer goes to Claude (from the first that read an entry now
    /// Private); of those only the entries read whole count (they go again as held material), and their files and pictures don't.
    /// ★ s68 (T's check, step 3 fault 2) — `toolReadsCarriedOnly` (Claude): an entry Claude read by tool counts only while a
    /// request will carry it: it is the last question's (the next message carries it), or the question after carried it.
    /// One whose next question didn't (another route answered it) is in no request: not counted ("the bar = what the next
    /// request carries").
    /// ★ Fix-up 3 (Part 3 item 6) — `asidePrefix`: a question set aside for this route ("c:" Claude's ceiling, "q:" a small
    /// model's room) carries one line per entry, not the entry: its reads don't count as held (an entry held whole by
    /// another question still does).
    func holding(_ chatID: UUID, keep: (String) -> Bool, leftOut: (String) -> Bool = { _ in false },
                 toolReadsCarriedOnly: Bool = false, asidePrefix: String? = nil) -> Holding {
        guard let r = record(chatID) else { return Holding() }
        let dropped = Set(r.dropped ?? []).union(r.cutEntries.map { "entry:" + $0 })   // fix-up 3 (item 1.3): cut = not held
        var h = Holding(), seen = Set<String>()
        let aside = Set((r.setAside ?? []).compactMap { k in asidePrefix.flatMap { k.hasPrefix($0) ? String(k.dropFirst($0.count)) : nil } })
        for (i, q) in r.questions.enumerated() {
            let out = leftOut(q.id)
            var tool = q.toolReads ?? []
            let setAside = aside.contains(q.id)   // fix-up 3 (item 6) — its packet's entries go as one line each
            if toolReadsCarriedOnly, i + 1 < r.questions.count {
                let next = Set(r.questions[i + 1].reads.map(\.id))
                tool = tool.filter { next.contains($0.id) }
            }
            for read in (setAside ? [] : q.reads) + tool where !dropped.contains("entry:" + read.id) && keep(read.id) && (!out || read.whole) {
                if seen.insert("e" + read.id).inserted { h.entries.append(read.id) }
            }
            if out { continue }
            for f in q.files ?? [] where !dropped.contains("file:" + f.sha) {
                if seen.insert("f" + f.sha).inserted { h.files.append((f.sha, f.name)) }
            }
            for p in q.pictures ?? [] where p.node == nil && !dropped.contains("pic:" + p.sent) {
                if seen.insert("p" + p.sent).inserted { h.pictures.append((p.sent, p.label)) }
            }
        }
        return h
    }
    /// Walk fix g3 — a question cancelled on the plan card sent nothing: it read nothing (no holding, no ruling-10 notice).
    /// The question stays in the record, emptied, so a second device's older copy doesn't bring its reads back (newer wins).
    func forgetUnsent(chat: UUID, question: UUID) {
        guard let q = record(chat)?.question(question), !q.reads.isEmpty || q.pictures != nil || q.files != nil else { return }
        editQuestion(chat, question) { $0.reads = []; $0.pictures = nil; $0.files = nil }
    }
    func noteAnswer(chat: UUID, question: UUID, answer: UUID, marks: [Int: Int]) {
        editQuestion(chat, question) { q in
            q.answer = answer.uuidString
            q.marks = marks.isEmpty ? nil : Dictionary(uniqueKeysWithValues: marks.map { (String($0.key), $0.value) })
        }
    }
    func noteToolReads(chat: UUID, question: UUID, reads: [ChatReadingRecord.Read]) {
        guard !reads.isEmpty else { return }
        editQuestion(chat, question) { q in
            // ★ Fix-up 3 (item 2.1, notice) — adds, never replaces: a second write for the same question (the walk-away
            // delivery keeps only the reads it can number; the stray repair) dropped tool reads the first had recorded, while
            // `inFront` kept them — so the notice (reads/tool reads) and the leave-out (inFront) disagreed. A read already
            // there is updated in place (its number and time from the newer write).
            var merged = q.toolReads ?? []
            for r in reads {
                if let i = merged.firstIndex(where: { $0.id == r.id }) {
                    // ★ Review fix (fx3 #5) — the newer write's number, never a later time: a read happened when it was read,
                    // so a write after a cut (the walk-away delivery) can't make it look read again after the cut.
                    var r = r
                    #if DEBUG
                    if !ChatSession.debugFx3ReviewOld { r.at = min(r.at, merged[i].at) }
                    #else
                    r.at = min(r.at, merged[i].at)
                    #endif
                    merged[i] = r
                } else { merged.append(r) }
            }
            q.toolReads = merged
            q.inFront = Array(Set(q.inFront ?? []).union(reads.map(\.id))).sorted()   // review s67 5
        }
    }
    /// ★ Review s67 5 — adds to what this exchange put in front of the model (never removes: a request that went, went).
    func noteInFront(chat: UUID, question: UUID, ids: Set<String>) {
        if let q = record(chat)?.question(question), let have = q.inFront, ids.isSubset(of: Set(have)) { return }
        editQuestion(chat, question) { q in q.inFront = Array(Set(q.inFront ?? []).union(ids)).sorted() }
    }
    /// ★ Review s67 5 — what a request carrying these earlier questions had in front of the model through them: each one's
    /// record, or (no record: an older build) everything it read. ★ Review s67 10 — and an unrecorded question at or after
    /// a `firstread:<entry>` tombstone's anchor (`order`: the chat's questions in order) contributes that entry, Private now
    /// or not: "Remove those answers" stripped it from the reads, but a copy of the chat on another device may still carry
    /// those exchanges (and the entry's words) into a request.
    func inFront(chat: UUID, carrying questions: [UUID], order: [UUID] = []) -> Set<String> {
        guard let r = record(chat) else { return [] }
        let tombstones: [(entry: String, after: Int)] = (r.dropped ?? []).compactMap { key in
            guard key.hasPrefix(ChatSession.firstReadPrefix) else { return nil }
            let rest = key.dropFirst(ChatSession.firstReadPrefix.count)
            guard let colon = rest.lastIndex(of: ":") else { return nil }
            let anchor = String(rest[rest.index(after: colon)...])
            // Questions after this position are at or after the first read (an anchor not found: every question, the safe side).
            let at = anchor == ChatSession.firstReadStart ? -1 : (UUID(uuidString: anchor).flatMap { order.firstIndex(of: $0) } ?? -1)
            return (String(rest[..<colon]), at)
        }
        var out = Set<String>()
        for id in questions {
            let q = r.question(id)
            if let f = q?.inFront { out.formUnion(f); continue }
            out.formUnion(((q?.reads ?? []) + (q?.toolReads ?? [])).map(\.id))
            let pos = order.firstIndex(of: id) ?? Int.max
            for t in tombstones where pos > t.after { out.insert(t.entry) }
        }
        return out
    }
    /// ★ Fix-up 3 — THE predicate for "this request has a Private entry in front of the model" (for item 1.10 of amend
    /// 12-29a, built on top of this): the Private entries a request in this chat puts in front of the model, in this
    /// question's own material (`materialIDs`) or through any earlier exchange it carries (`carrying`: each exchange's
    /// `inFront` record — what its request had in front of the model, on every route, synced, only ever growing — or, with
    /// no record, what it read; plus a `firstread:` tombstone's entry for exchanges at or after it). Empty: none.
    /// Pass every earlier question of the chat as `carrying` on a local route: its history carries the earlier exchanges'
    /// words (set aside as one line, or summarised for Apple's model, they are still derived from them).
    /// A take-out ("Take out", `entry:` in `dropped`) does NOT clear it: the entry's copy is cut from the packets, but the
    /// answers written with it in front of the model are still carried on every local route (only Claude's history leaves
    /// such exchanges out, and only for an entry Private now). Un-marking the entry clears it (it is no longer Private);
    /// so does a new chat.
    func privateInFront(chat: UUID, carrying questions: [UUID], order: [UUID], materialIDs: Set<String> = [],
                        privateIDs: Set<String>) -> Set<String> {
        guard !privateIDs.isEmpty else { return [] }
        return inFront(chat: chat, carrying: questions, order: order).union(materialIDs).intersection(privateIDs)
    }
    /// ★ Fix-up 3 (9) — "Move it to that chat": a question's record noted in the chat its answer landed in (`from`) joins
    /// the home chat's record of it (reads, tool reads, pictures and files it lacked; what was in front of the model united),
    /// and is emptied in `from` — kept, emptied, so another device's older copy doesn't bring its reads back (newer wins).
    func moveQuestion(_ question: UUID, from: UUID, to home: UUID) {
        guard from != home, let q = record(from)?.question(question) else { return }
        editQuestion(home, question) { h in
            for r in q.reads where !h.reads.contains(where: { $0.id == r.id }) { h.reads.append(r) }
            var tool = h.toolReads ?? []
            for r in q.toolReads ?? [] where !tool.contains(where: { $0.id == r.id }) { tool.append(r) }
            h.toolReads = tool.isEmpty ? nil : tool
            if h.pictures == nil { h.pictures = q.pictures }
            if h.files == nil { h.files = q.files }
            if h.answer == nil { h.answer = q.answer; h.marks = q.marks }
            if q.inFront != nil || h.inFront != nil { h.inFront = Array(Set(h.inFront ?? []).union(q.inFront ?? [])).sorted() }
            if h.leftOut == nil { h.leftOut = q.leftOut }
            if h.unsent == nil { h.unsent = q.unsent }
        }
        editQuestion(from, question) { e in
            e.reads = []; e.toolReads = nil; e.pictures = nil; e.files = nil; e.answer = nil; e.marks = nil
            e.inFront = nil; e.leftOut = nil; e.unsent = nil
        }
    }
    /// Part K (K2) — the items the Private check left out of this question's requests (Private entry ids).
    func noteLeftOut(chat: UUID, question: UUID, entries: [String]) {
        guard !entries.isEmpty else { return }
        editQuestion(chat, question) { $0.leftOut = entries }
    }
    /// ★ s68 (step 13) — adds Private entries the selection would have sent or listed for this question (`Question.unsent`).
    func noteUnsentPrivate(chat: UUID, question: UUID, entries: [String]) {
        let have = record(chat)?.question(question)?.unsent ?? []
        let add = entries.reduce(into: [String]()) { if !$1.isEmpty, !have.contains($1), !$0.contains($1) { $0.append($1) } }
        guard !add.isEmpty else { return }
        editQuestion(chat, question) { $0.unsent = ($0.unsent ?? []) + add }
    }
    /// The question record an answer answers (Part K's line under it).
    func question(answering answerID: UUID, chat: UUID) -> ChatReadingRecord.Question? {
        record(chat)?.questions.first { $0.answer == answerID.uuidString }
    }
    /// ★ Review fix R3-6 — a carried packet's cut, kept (nil number: the question goes as typed from now on).
    func noteCarriedCut(chat: UUID, question: UUID, number: Int?) {
        editQuestion(chat, question) { q in
            if let n = number { var c = q.cut ?? []; if !c.contains(n) { c.append(n) }; q.cut = c } else { q.asTyped = true }
        }
    }
    func markWithoutLibrary(chat: UUID, question: UUID) { editQuestion(chat, question) { $0.withoutLibrary = true } }
    func setLibrary(chat: UUID, on: Bool) { let now = Date().timeIntervalSince1970; edit(chat) { $0.libraryOn = on; $0.libraryOnAt = now } }
    func setTools(chat: UUID, signature: String) { edit(chat) { $0.tools = signature } }
    func drop(chat: UUID, key: String) { edit(chat) { r in var d = r.dropped ?? []; if !d.contains(key) { d.append(key) }; r.dropped = d } }
    func undrop(chat: UUID, key: String) { edit(chat) { r in r.dropped = (r.dropped ?? []).filter { $0 != key }; if r.dropped?.isEmpty == true { r.dropped = nil } } }
    func setNotice(chat: UUID, entry: String, state: String) {
        let now = Date().timeIntervalSince1970
        edit(chat) { r in
            var n = r.notices ?? [:]; n[entry] = state; r.notices = n
            var at = r.noticesAt ?? [:]; at[entry] = now; r.noticesAt = at
        }
    }
    func setAside(chat: UUID, ids: [String]) { edit(chat) { $0.setAside = ids.isEmpty ? nil : ids } }
    /// Review fix R2-4 — keeps each set-aside question's lines as they were when it was set aside (never overwritten).
    func noteAsideLines(chat: UUID, _ lines: [UUID: [ChatReadingRecord.AsideLine]]) {
        let have = record(chat)?.asideLines ?? [:]
        let new = lines.filter { have[$0.key.uuidString] == nil }
        guard !new.isEmpty else { return }
        edit(chat) { r in
            var d = r.asideLines ?? [:]
            for (k, v) in new { d[k.uuidString] = v }
            r.asideLines = d
        }
    }
    func setSummary(chat: UUID, _ s: String?) { let now = Date().timeIntervalSince1970; edit(chat) { $0.summary = s; $0.summaryAt = now } }
    /// ★ Review fix 15 — the week-gone prune: a record whose chat is in `existing` is kept (and un-marked); one whose chat is
    /// missing is marked when first seen missing and removed once it has been missing 7 days (a chat deleted on a released
    /// build, or one whose delete reached this device by sync). Run at launch and after every sync change (`sweepAll`).
    static let pruneAfter: Double = 7 * 24 * 3600
    func pruneGone(existing: Set<String>, now: Double = Date().timeIntervalSince1970) {
        for (k, r) in records {
            if existing.contains(k) {
                if r.goneSince != nil { var c = r; c.goneSince = nil; records[k] = c; scheduleSave() }
            } else if let since = r.goneSince {
                if now - since > Self.pruneAfter { removed.insert(k); records.removeValue(forKey: k); scheduleSave() }
            } else {
                var c = r; c.goneSince = now; records[k] = c; scheduleSave()
            }
        }
    }
    func removeChat(_ chatID: UUID) { removed.insert(chatID.uuidString); records.removeValue(forKey: chatID.uuidString); scheduleSave() }

    /// Copies a question's ids from the device-only ledger (packets recorded before this build) into the sidecar.
    /// ★ Review fix R2-8 — the ledger knows only WHICH entries a packet read, not how: each is recorded not-whole (a
    /// passage-only read never counts as held whole), with no number, and the record carries `adoptedStamp` — older than
    /// any real record (a real one's stamp is its time, or 0 from a build before stamps), so a real record of the same
    /// question, from this device or syncing in later, always wins the merge.
    nonisolated static let adoptedStamp: Double = -1
    func adoptLedger(chat: UUID, question: UUID, ids: [String]) {
        guard record(chat)?.question(question) == nil else { return }
        edit(chat) { r in
            var q = ChatReadingRecord.Question(id: question.uuidString)
            q.reads = ids.map { .init(id: $0, whole: false, n: nil, at: 0, mod: nil) }
            q.updated = Self.adoptedStamp
            r.questions.append(q)
        }
    }

    private func scheduleSave() {
        #if DEBUG
        if debugInMemory { return }
        #endif
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            await self.saveNow()
        }
    }
    func saveNow() async {
        // Review fix 8 — never a "clean" save over what another device wrote since this one read the file: what is on disk
        // now is merged in first (record by record), then the whole is written.
        #if DEBUG
        if debugInMemory { return }
        #endif
        if let data = try? await service.loadChatReading(), let disk = try? JSONDecoder().decode([ChatReadingRecord].self, from: data) {
            mergeIncoming(disk)
        }
        let list = records.values.filter { !removed.contains($0.id) }.sorted { $0.id < $1.id }
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? await service.saveChatReading(data)
    }

    #if DEBUG
    func debugReplace(_ r: [ChatReadingRecord]) { records = Dictionary(uniqueKeysWithValues: r.map { ($0.id, $0) }) }
    #endif
}

/// This device's copies of the exact bytes a chat sent (pictures, attached files), so a carried message is identical
/// byte for byte and stays cached. Caches folder: the system may clear it; then that message goes without them.
enum ChatCarryCache {
    static var dir: URL? {
        guard let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = c.appendingPathComponent("chat-carry", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func put(_ data: Data, key: String) {
        guard let d = dir, !key.isEmpty else { return }
        let u = d.appendingPathComponent(key)
        if !FileManager.default.fileExists(atPath: u.path) { try? data.write(to: u, options: .atomic) }
    }
    static func get(_ key: String) -> Data? { dir.flatMap { try? Data(contentsOf: $0.appendingPathComponent(key)) } }
}
