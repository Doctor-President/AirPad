#if DEBUG
import Foundation

/// ★ Fix-up 3 (Part 3 item 9) — the chat-boundary edges, rows of part `chatboundary` (Sample Library, synthetic words).
/// Each row runs the fix, then the same steps with `ChatFx3Old` (f7096bf0's code paths: no task per bound call, no turn
/// clock, the old stray rule, the old "Move it", a late note dropped, a stopped partial marking "New answer") as its
/// control, and passes only when the fix holds AND the control shows the fault.
@MainActor
extension ChatBoundarySelfTest {
    static func fx3Rows(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let d = UserDefaults.standard
        defer { d.removeObject(forKey: "ChatFx3Old"); d.removeObject(forKey: "AnswerWallClockSec"); d.removeObject(forKey: "WalkAwayProbePrepDelay") }
        func both<R>(_ f: () async -> R) async -> (fix: R, old: R) {
            d.removeObject(forKey: "ChatFx3Old"); let a = await f()
            d.set(true, forKey: "ChatFx3Old"); let b = await f()
            d.removeObject(forKey: "ChatFx3Old")
            return (a, b)
        }
        // (a) the turn limit covers the library read, a model load and a held-answer resume.
        let read = await both { await limitDuringRead(store: store) }
        t.row("fx3 (a1) the turn limit (set to 2 s) reaches a turn still reading the library (held 8 s): it ends at the limit, nothing is sent, the question stays with the stop's line (control f7096bf0: \(read.old.detail))",
              read.fix.ended < 4.5 && !read.fix.sent && read.fix.stoppedLine && read.old.sent, read.fix.detail)
        let load = await both { await limitDuringLoad(store: store) }
        t.row("fx3 (a2) the turn limit reaches \"Load and ask\" while the model loads (held 8 s): the turn ends at the limit (control f7096bf0: \(load.old.detail))",
              load.fix.ended < 4.5 && load.old.ended > 7, load.fix.detail)
        let resume = await both { await limitDuringResume() }
        t.row("fx3 (a3) the turn limit reaches a held-answer resume (held 8 s): it ends at the limit and frees the chat (control f7096bf0: \(resume.old.detail))",
              resume.fix.ended < 4.5 && resume.old.ended > 7, resume.fix.detail)
        // (b) ↻ / Retry / Continue can be stopped during their library read (Continue: before its first words).
        for kind in ["↻", "Retry"] {
            let r = await both { await stopDuringRead(kind, store: store) }
            t.row("fx3 (b) \(kind) during its library read (held 8 s): Stop shows and ends it at once, nothing is sent, the question stays with \"\(AnswerCap.userLine)\" (control f7096bf0: \(r.old.detail))",
                  r.fix.ended < 1.5 && !r.fix.sent && r.fix.stoppedLine && r.old.sent, r.fix.detail)
        }
        let cont = await both { await stopContinue() }
        t.row("fx3 (b) Continue: Stop ends it at once (control f7096bf0: \(cont.old.detail))", cont.fix.ended < 1.5 && cont.old.ended > 2, cont.fix.detail)
        // (c) a held-answer resume of a deleted chat is cancelled.
        let del = await both { await deleteDuringResume() }
        t.row("fx3 (c) a held-answer resume runs in A; A is deleted: the resume is cancelled at once and the session is free (control f7096bf0: \(del.old.detail))",
              del.fix.ended < 1.5 && del.old.ended > 7, del.fix.detail)
        // (d) a stopped partial answer doesn't mark its chat "New answer".
        let mark = await both { await stoppedPartialMark(store: store) }
        t.row("fx3 (d) A's answer stopped (left the app) while B was open: A's row doesn't say \"\(ChatAnswerWaiting.rowLabel)\", its stopped answer is saved in A (control f7096bf0: marked \(mark.old.marked))",
              !mark.fix.marked && mark.fix.savedStopped && mark.old.marked, mark.fix.detail)
        // (e) after "Move it to that chat" the old chat's bar no longer counts that question.
        let move = await both { await moveCounts(store: store) }
        t.row("fx3 (e) \"\(ChatStrays.moveLabel)\": the question's reads noted in the chat it landed in leave that chat's bar and join the home chat's (control f7096bf0: \(move.old.detail))",
              !move.fix.oldCounts && move.fix.homeCounts && move.old.oldCounts, move.fix.detail)
        // (f) the stray check never offers an old app answer for removal.
        let strays = await both { strayRule() }
        t.row("fx3 (f) the stray check: an old app line saved without its mark (after an answer, no record) is not offered; a real stray (AirPad's record names its question in another chat) still is (control f7096bf0: app line offered \(strays.old.appOffered))",
              !strays.fix.appOffered && strays.fix.strayOffered && strays.old.appOffered, strays.fix.detail)
        // (g) a late "called back" note for a chat that isn't open lands in that chat.
        let note = await both { await lateNote() }
        t.row("fx3 (g) a \"called back\" note arriving once A's turn has ended and B is open: it goes on A's answer in A's saved file, nothing in B (control f7096bf0: \(note.old.detail))",
              note.fix.inA && !note.fix.inB && !note.old.inA, note.fix.detail)
        t.info("fx3 · turn-clock stops in this run: \(ChatSession.debugTurnClockStops)")
    }

    struct Timed { var ended: Double = 99; var sent = true; var stoppedLine = false; var detail = "" }
    static func holdCancellable(_ s: Double) async {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < s { if Task.isCancelled { return }; try? await Task.sleep(for: .milliseconds(100)) }
    }
    /// Wait until the session holds no turn (outside every turn); the seconds it took.
    static func timeToFree(_ chat: ChatSession, from t0: Date, max: Double = 15) async -> Double {
        while Date().timeIntervalSince(t0) < max {
            if chat.runningTurnChat == nil, !chat.runningMainTurn, chat.parked == nil, !chat.isStreaming, !chat.isResuming, chat.pendingUser == nil { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return (Date().timeIntervalSince(t0) * 10).rounded() / 10
    }

    static func limitDuringRead(store: CorpusStore) async -> Timed {
        use(.claude)
        let d = UserDefaults.standard
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store); lib.bindChat(chat); chat.startNew()
        d.set(2, forKey: "AnswerWallClockSec"); d.set(8, forKey: "WalkAwayProbePrepDelay")
        defer { d.removeObject(forKey: "AnswerWallClockSec"); d.removeObject(forKey: "WalkAwayProbePrepDelay") }
        let m = mark(), t0 = Date()
        lib.startAsk("QZFX3LIMIT what do the entries say about tides?", store: store, chat: chat)
        var r = Timed()
        r.ended = await timeToFree(chat, from: t0)
        try? await Task.sleep(for: .milliseconds(300))
        r.sent = requests(since: m).contains { $0.contains("QZFX3LIMIT") }
        let last = chat.messages.last
        r.stoppedLine = chat.messages.contains { $0.role == .user && $0.text.contains("QZFX3LIMIT") } && last?.stopped == .tooLong
        r.detail = "ended after \(r.ended) s · sent \(r.sent) · question kept + stopped(\(last?.stopped?.rawValue ?? "none"))"
        let id = chat.id; chat.startNew(); chats.delete(id: id)
        if UserDefaults.standard.bool(forKey: "ChatFx3Old") { await settle(chat) }
        return r
    }

    static func limitDuringLoad(store: CorpusStore) async -> Timed {
        use(.claude)
        let d = UserDefaults.standard
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store); lib.bindChat(chat); chat.startNew()
        d.set(2, forKey: "AnswerWallClockSec")
        defer { d.removeObject(forKey: "AnswerWallClockSec"); ChatSession.debugCatalogLoad = nil }
        ChatSession.debugCatalogLoad = { _ in await holdCancellable(8) }
        chat.debugSetLoadOffer("qz/fake-model")
        let t0 = Date()
        await outside { Task { await chat.loadAndAsk() } }
        var r = Timed()
        r.ended = await timeToFree(chat, from: t0)
        r.detail = "ended after \(r.ended) s"
        let id = chat.id; chat.startNew(); chats.delete(id: id)
        return r
    }

    static func limitDuringResume() async -> Timed {
        let d = UserDefaults.standard
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        chat.startNew()
        d.set(2, forKey: "AnswerWallClockSec")
        defer { d.removeObject(forKey: "AnswerWallClockSec") }
        let t0 = Date()
        await outside { Task { await chat.bound(overlaps: true) { await holdCancellable(8) } } }   // the resume's own bound
        var r = Timed()
        r.ended = await timeToFree(chat, from: t0)
        r.detail = "ended after \(r.ended) s"
        return r
    }

    /// A chat with one answered question; ↻ (or, its answer removed, Retry) re-reads for 8 s; Stop at the read.
    static func stopDuringRead(_ kind: String, store: CorpusStore) async -> Timed {
        use(.claude)
        let d = UserDefaults.standard
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store); lib.bindChat(chat); chat.startNew()
        let q = kind == "↻" ? "QZFX3REGEN what is a tide, in one line?" : "QZFX3RETRY what is a tide, in one line?"
        await ask(q, chat: chat, lib: lib, store: store)
        if kind == "Retry", let i = chat.messages.lastIndex(where: { $0.role == .assistant }) {
            chat.removeMessagesForCopies([chat.messages[i].id])   // the question is left unanswered (as after a failure)
        }
        d.set(8, forKey: "WalkAwayProbePrepDelay")
        defer { d.removeObject(forKey: "WalkAwayProbePrepDelay") }
        let m = mark()
        await outside { Task { if kind == "↻" { await chat.regenerateLast() } else { await chat.retryLastUserTurn() } } }
        let w0 = Date()
        while chat.pendingUser == nil, Date().timeIntervalSince(w0) < 5 { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(300))
        var r = Timed()
        let stopShown = chat.isOwnTurnBusy   // the Ask bar's Stop shows while it is true (`isAnswering`)
        let t0 = Date()
        await outside { chat.stopAnswer() }
        r.ended = await timeToFree(chat, from: t0)
        try? await Task.sleep(for: .milliseconds(300))
        let qs = q.prefix(11)
        r.sent = requests(since: m).contains { $0.contains(qs) }
        r.stoppedLine = chat.messages.last(where: { $0.role == .user })?.text == q && chat.messages.last?.stopped == .user
        r.detail = "Stop shown \(stopShown) · ended \(r.ended) s after Stop · sent \(r.sent) · stopped(\(chat.messages.last?.stopped?.rawValue ?? "none"))"
        if UserDefaults.standard.bool(forKey: "ChatFx3Old") { await settle(chat) }
        let id = chat.id; chat.startNew(); chats.delete(id: id)
        return r
    }

    /// Continue on Apple's stub (slow words): Stop at its first words.
    static func stopContinue() async -> Timed {
        use(.apple)
        UserDefaults.standard.set(400, forKey: "StubAnswerDelayMS")
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let aID = UUID(), now = Date()
        var partial = M(role: .assistant, text: "QZFX3CONT Tides rise and"); partial.isPartial = true
        chats.upsert(Chat(id: aID, title: "QZFX3CONT", createdAt: now, updatedAt: now, messages: [M(role: .user, text: "QZFX3CONT tell me about tides"), partial]))
        guard let a = chats.chats.first(where: { $0.id == aID }) else { return Timed(detail: "set up") }
        chat.load(a)
        await outside { Task { await chat.continuePartial() } }
        let w0 = Date()
        while chat.streamingText.isEmpty, Date().timeIntervalSince(w0) < 8 { try? await Task.sleep(for: .milliseconds(50)) }
        let t0 = Date()
        await outside { chat.stopAnswer() }
        var r = Timed()
        r.ended = await timeToFree(chat, from: t0)
        r.detail = "ended \(r.ended) s after Stop"
        chat.startNew(); chats.delete(id: aID)
        return r
    }

    static func deleteDuringResume() async -> Timed {
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        typealias M = ChatSession.Message
        let aID = UUID(), now = Date()
        chats.upsert(Chat(id: aID, title: "QZFX3DEL", createdAt: now, updatedAt: now,
                          messages: [M(role: .user, text: "QZFX3DEL a question"), M(role: .assistant, text: "QZFX3DEL an answer")]))
        guard let a = chats.chats.first(where: { $0.id == aID }) else { return Timed(detail: "set up") }
        chat.load(a)
        await outside { Task { await chat.bound(overlaps: true) { await holdCancellable(8) } } }
        let w0 = Date()
        while chat.runningTurnChat != aID, Date().timeIntervalSince(w0) < 3 { try? await Task.sleep(for: .milliseconds(50)) }
        let t0 = Date()
        await outside { chat.startNew(); chats.delete(id: aID); chat.chatDeleted(aID) }   // as the Delete sites do
        var r = Timed()
        r.ended = await timeToFree(chat, from: t0)
        r.detail = "free \(r.ended) s after the delete"
        return r
    }

    struct MarkResult { var marked = true; var savedStopped = false; var detail = "" }
    static func stoppedPartialMark(store: CorpusStore) async -> MarkResult {
        use(.claude)
        guard let s = await twoChats(store: store) else { return MarkResult(detail: "set up") }
        let chat = s.chat, lib = s.lib
        ChatSession.debugMidTurn = {
            await outside {
                chat.load(s.bChat)
                chat.walkAwayStop(.leftApp, why: "fx3 test: left the app", chat: s.aID)
            }
        }
        lib.startAsk("QZFX3MARK tell me more about it", store: store, chat: chat)
        await settle(chat)
        ChatSession.debugMidTurn = nil
        try? await Task.sleep(for: .milliseconds(400))
        var r = MarkResult()
        r.marked = ChatAnswerWaiting.shared.has(s.aID)
        let last = s.chats.chats.first { $0.id == s.aID }?.messages.last
        r.savedStopped = last?.role == .assistant && last?.stopped == .leftApp
        r.detail = "marked \(r.marked) · A's last answer stopped(\(last?.stopped?.rawValue ?? "none")) · B open \(chat.id == s.bID)"
        ChatAnswerWaiting.shared.clear(s.aID)
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
        return r
    }

    struct MoveResult { var oldCounts = true; var homeCounts = false; var detail = "" }
    static func moveCounts(store: CorpusStore) async -> MoveResult {
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let aID = UUID(), bID = UUID(), now = Date()
        guard let entry = store.nodes.first(where: { !$0.isMeta && !$0.isPrivate }) else { return MoveResult(detail: "an entry") }
        let aQ = M(role: .user, text: "QZFX3MOVE the question asked in A")
        let bQ = M(role: .user, text: "QZFX3B what is a neap tide?"), bA = M(role: .assistant, text: "QZFX3B a small tide.")
        let stray = M(role: .assistant, text: "QZFX3STRAY the answer to A's question, landed in B")
        chats.upsert(Chat(id: aID, title: "QZFX3A", createdAt: now, updatedAt: now, messages: [aQ]))
        chats.upsert(Chat(id: bID, title: "QZFX3B", createdAt: now, updatedAt: now, messages: [bQ, bA, stray]))
        // What the older build wrote: A's question's read and its answer noted under B, where the answer landed.
        let read = ChatReadingRecord.Read(id: entry.id, whole: true, n: 1, at: now.timeIntervalSince1970)
        ChatReading.shared.noteReads(chat: bID, question: aQ.id, reads: [read])
        ChatReading.shared.noteAnswer(chat: bID, question: aQ.id, answer: stray.id, marks: [:])
        let session = ChatSession(); session.store = chats
        guard let b = chats.chats.first(where: { $0.id == bID }) else { return MoveResult(detail: "set up") }
        session.load(b)
        if let o = ChatStrays.origin(of: stray.id, in: bID, store: chats) { ChatStrays.move(stray.id, from: session, to: o) }
        var r = MoveResult()
        r.oldCounts = ChatReading.shared.holding(bID, keep: { _ in true }).entries.contains(entry.id)
        r.homeCounts = ChatReading.shared.holding(aID, keep: { _ in true }).entries.contains(entry.id)
        r.detail = "B counts it \(r.oldCounts) · A counts it \(r.homeCounts) · moved \(chats.chats.first { $0.id == aID }?.messages.contains { $0.id == stray.id } == true)"
        session.startNew()
        for id in [aID, bID] { chats.delete(id: id) }
        return r
    }

    struct StrayResult { var appOffered = true; var strayOffered = false; var detail = "" }
    static func strayRule() -> StrayResult {
        typealias M = ChatSession.Message
        let chatID = UUID(), elsewhere = UUID()
        let q1 = M(role: .user, text: "QZFX3S a question"), a1 = M(role: .assistant, text: "QZFX3S its answer")
        let oldApp = M(role: .assistant, text: "QZFX3S the library is off, so this answer didn't read it.")   // no provenance (older build)
        let q2 = M(role: .user, text: "QZFX3S another question"), a2 = M(role: .assistant, text: "QZFX3S its answer")
        let stray = M(role: .assistant, text: "QZFX3S an answer to a question asked in another chat")
        ChatReading.shared.noteAnswer(chat: chatID, question: elsewhere, answer: stray.id, marks: [:])
        let found = ChatStrays.strays([q1, a1, oldApp, q2, a2, stray], chat: chatID)
        ChatReading.shared.removeChat(chatID)
        var r = StrayResult()
        r.appOffered = found.contains(oldApp.id)
        r.strayOffered = found.contains(stray.id)
        r.detail = "app line offered \(r.appOffered) · stray offered \(r.strayOffered)"
        return r
    }

    struct NoteResult { var inA = false; var inB = true; var detail = "" }
    static func lateNote() async -> NoteResult {
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let aID = UUID(), bID = UUID(), now = Date()
        let aA = M(role: .assistant, text: "QZFX3NOTE A's answer")
        chats.upsert(Chat(id: aID, title: "QZFX3NA", createdAt: now, updatedAt: now, messages: [M(role: .user, text: "QZFX3NOTE A's question"), aA]))
        chats.upsert(Chat(id: bID, title: "QZFX3NB", createdAt: now, updatedAt: now,
                          messages: [M(role: .user, text: "QZFX3NOTE B's question"), M(role: .assistant, text: "QZFX3NOTE B's answer")]))
        guard let b = chats.chats.first(where: { $0.id == bID }) else { return NoteResult(detail: "set up") }
        chat.load(b)
        let note = WalkAway.calledBackNote(cost: "about $0.01")
        await outside { chat.walkAwayNote(messageID: aA.id, note) }   // as `Turn.end` does, outside A's turn
        try? await Task.sleep(for: .milliseconds(300))
        var r = NoteResult()
        r.inA = chats.chats.first { $0.id == aID }?.messages.last?.walkAwayNote == note
        r.inB = chat.messages.contains { $0.walkAwayNote == note } || chats.chats.first { $0.id == bID }?.messages.contains { $0.walkAwayNote == note } == true
        r.detail = "in A's file \(r.inA) · in B \(r.inB)"
        chat.startNew()
        for id in [aID, bID] { chats.delete(id: id) }
        return r
    }
}
#endif
