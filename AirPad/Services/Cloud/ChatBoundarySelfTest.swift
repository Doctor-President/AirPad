#if DEBUG
import Foundation
import UIKit
import Observation

/// ★ Amend 12-28e — a chat's answer stays in that chat. Part `chatboundary` of `-CloudKeysSelfTest` (Sample Library,
/// synthetic questions only). Every row runs the REAL Ask call (`chat.startTurn { groundedSend }`) on ONE `ChatSession`
/// (as the app's `AppRouter.chat`) with its own `ChatStore`, and does what T did at the turn's first answer words: leaves
/// AirPad and comes back (walk-away's own hooks: the copy is started, then called back) and opens another chat. Then it
/// reads where the answer is: the chat it was asked in, its saved file, the other chat's screen, saved file, next
/// request (bytes, as they left) and cost.
///
/// Routes: Claude (the stand-in), his server (`-BoundaryServerURL` + `-BoundaryServerLog`: `scripts/librarian/boundary/
/// fake_server.py`, which logs every request whole), his Mac and Apple's model (`-StubAnswerModels`, the wire messages
/// read at the stub; the Mac rows need `-FakeHostPairing YES`). A route whose stand-in isn't given is listed, not failed.
@MainActor
enum ChatBoundarySelfTest {
    enum Route: String { case claude, server, mac, apple }
    enum Case: String { case returnToB = "ask in A, leave, return with B open", launcher = "return to the launcher",
                        deleted = "return with A deleted", leaveFromB = "ask in A, start B, leave from B" }

    /// `entryOnly` — part `chatentry`: only review s69's rows (the entry points, the offers, one turn at a time, the
    /// continuation, the small models' history) and the control.
    static func run(store: CorpusStore, t: CloudKeysSelfTest.Rec, entryOnly: Bool = false) async {
        let d = UserDefaults.standard
        let saved = (route: ModelRouter.chosenRoute, card: d.object(forKey: "PlanCardAuto"), stub: d.string(forKey: "StubAnswerModels"),
                     slow: d.object(forKey: "StubAnswerDelayMS"), endpoint: d.string(forKey: "DebugEndpointURL"),
                     model: d.string(forKey: "DebugEndpointModel"), onDevice: d.object(forKey: "StubOnDeviceModel"))
        defer {
            ModelRouter.chosenRoute = saved.route
            d.set(saved.card, forKey: "PlanCardAuto"); d.set(saved.stub, forKey: "StubAnswerModels"); d.set(saved.slow, forKey: "StubAnswerDelayMS")
            d.set(saved.endpoint, forKey: "DebugEndpointURL"); d.set(saved.model, forKey: "DebugEndpointModel"); d.set(saved.onDevice, forKey: "StubOnDeviceModel")
            ChatSession.debugMidTurn = nil
            d.removeObject(forKey: "ChatEntryOldPaths")
        }
        d.set("send", forKey: "PlanCardAuto")
        var routes: [Route] = []
        if AnthropicClient.baseURL.host == "127.0.0.1" { routes.append(.claude) } else { t.info("chat boundary: Claude rows need the stand-in") }
        if serverURL != nil { routes.append(.server) } else { t.info("chat boundary: server rows need -BoundaryServerURL (fake_server.py)") }
        if HostPairing.load() != nil { routes.append(.mac) } else { t.info("chat boundary: Mac rows need -FakeHostPairing YES") }
        routes.append(.apple)
        if !entryOnly {
            for r in routes {
                for c in [Case.returnToB, .launcher, .deleted, .leaveFromB] { await runCase(r, c, store: store, t: t) }
            }
            await guardRows(t)
            await repairRows(t)
            if routes.contains(.claude) { for o in ["A", "B", "C", "C-old", "D"] { await privateOrder(o, store: store, t: t) } }
            if routes.contains(.server), routes.contains(.claude) { await privateCanary(store: store, t: t) }
        }
        #if S69D_CONTROL
        // The control build (cf760752 with this file): only the s69d row, which fails there (B's Ask waits, then goes).
        if routes.contains(.claude) { await noStartElsewhere(store: store, t: t) }
        return
        #endif
        // ★ Review s69.
        if routes.contains(.claude) {
            await entryControl(store: store, t: t)
            for e in [Entry.sample, .web, .read] { await entryCase(e, store: store, t: t) }
            await offerRows(store: store, t: t)
            // ★ Review s69d (replaces s69's one-turn-at-a-time row and the s69b / s69c waiting rows: nothing waits now).
            await noStartElsewhere(store: store, t: t)
            #if !S69D_CONTROL
            await s69eRows(store: store, t: t)   // ★ Review s69e
            #endif
            await doubleRegenerate(store: store, t: t)
            await fx3Rows(store: store, t: t)   // ★ fix-up 3 (9) — the chat-boundary edges (ChatBoundaryFx3SelfTest.swift)
        }
        await continuationRow(store: store, t: t)
        await continuationForeignRow(store: store, t: t)
        await parkedThinking(store: store, t: t)
        if routes.contains(.server) { await smallModelHistoryRow(store: store, t: t) }
        t.info("chat boundary: \(ChatBoundary.refusedCount) message(s) refused by the guard in this run")
    }

    static var serverURL: String? { UserDefaults.standard.string(forKey: "BoundaryServerURL") }
    static var serverLog: String? { UserDefaults.standard.string(forKey: "BoundaryServerLog") }

    /// Point the app at a route (what the model menu does).
    static func use(_ r: Route) {
        let d = UserDefaults.standard
        d.removeObject(forKey: "StubAnswerModels"); d.removeObject(forKey: "StubAnswerDelayMS"); d.removeObject(forKey: "StubOnDeviceModel")
        switch r {
        case .claude:
            CloudBoundary.recordConsent(.anthropic); ClaudeCatalog.pickedModel = "claude-sonnet-5-5"; ModelRouter.chosenRoute = .claude
        case .server:
            d.set(serverURL, forKey: "DebugEndpointURL"); d.set("fake/boundary-server", forKey: "DebugEndpointModel")
            ModelRouter.chosenRoute = .endpoint
        case .mac:
            d.removeObject(forKey: "DebugEndpointURL"); ModelRouter.chosenRoute = nil
            d.set("qwen3:4b-instruct-2507-q4_K_M", forKey: "StubAnswerModels"); d.set(250, forKey: "StubAnswerDelayMS")
        case .apple:
            d.removeObject(forKey: "DebugEndpointURL"); ModelRouter.chosenRoute = .onDevice
            d.set(true, forKey: "StubOnDeviceModel"); d.set("apple", forKey: "StubAnswerModels"); d.set(250, forKey: "StubAnswerDelayMS")
        }
    }

    /// Every request a route sent since `mark`, as text (Claude: the bodies as they left; server: the bodies the stand-in
    /// logged whole; Mac / Apple: the wire messages the stub was given).
    struct Mark { let claude: Int; let server: Int; let stub: Int }
    static func mark() -> Mark { Mark(claude: AnthropicClient.debugBodies.count, server: serverLines().count, stub: ModelRouter.debugStubRequests.count) }
    static func serverLines() -> [String] {
        guard let p = serverLog, let s = try? String(contentsOfFile: p, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").map(String.init)
    }
    static func requests(since m: Mark) -> [String] {
        var out = Array(AnthropicClient.debugBodies.dropFirst(m.claude))
        out += serverLines().dropFirst(m.server).filter { $0.contains("\"stream\": true") }
        out += ModelRouter.debugStubRequests.dropFirst(m.stub).map { msgs in
            String(decoding: (try? JSONSerialization.data(withJSONObject: msgs)) ?? Data(), as: UTF8.self)
        }
        return out
    }

    /// Ask as the Ask bar does, and wait for the turn (and an answer still being written for another chat) to end.
    static func ask(_ q: String, chat: ChatSession, lib: LibrarianState, store: CorpusStore) async {
        chat.showPendingQuestion(q)
        chat.startTurn { await lib.groundedSend(query: q, store: store, chat: chat); chat.endPendingQuestion(q) }
        await settle(chat)
    }
    static func settle(_ chat: ChatSession, seconds: Double = 90) async {
        let t0 = Date()
        try? await Task.sleep(for: .milliseconds(200))
        while Date().timeIntervalSince(t0) < seconds {
            if chat.runningTurnChat == nil, chat.parked == nil, !chat.isStreaming { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(300))
    }
    /// Run `f` outside every turn (a detached task inherits no turn): what the app's own taps and notifications do.
    static func outside(_ f: @escaping @MainActor () -> Void) async { await Task.detached { await MainActor.run { f() } }.value }

    static func runCase(_ r: Route, _ c: Case, store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(r)
        let tag = "\(r.rawValue) · \(c.rawValue)"
        let copy = r == .claude || r == .server   // the routes walk-away hands a copy of (the Mac keeps its own; Apple can't)
        let chats = ChatStore()
        await chats.loadIfNeeded()
        let chat = ChatSession()
        chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store)
        // Chat B: its own first exchange.
        chat.startNew()
        await ask("QZBRAVO what is a neap tide, in two lines?", chat: chat, lib: lib, store: store)
        let bID = chat.id
        let bOwn = chat.messages.map(\.id)
        if r == .mac, !chat.messages.contains(where: { $0.role == .assistant && !$0.text.isEmpty }) {
            t.info("\(tag): the Mac route didn't answer here (\(chat.lastError ?? "no answer")): skipped"); return
        }
        // Chat A: a question, then the follow-up that only means something with A's history (his "Sure").
        chat.startNew()
        await ask("QZALPHA tell me about spring tides in a few lines.", chat: chat, lib: lib, store: store)
        let aID = chat.id
        let aBefore = Set(chat.messages.map(\.id))
        guard let bChat = chats.chats.first(where: { $0.id == bID }), aID != bID, !bOwn.isEmpty else {
            t.row("\(tag): set up (two chats)", false, "B saved \(chats.chats.contains { $0.id == bID }) · \(bOwn.count) messages · \(chat.lastError ?? "")"); return
        }
        let spendBefore = CloudSpend.today()
        let follow = "QZALPHA sure, go on"
        var switched = false
        var bScreenDuring: [UUID] = []
        var streamingShownInB = false
        // The moment of his return: the copy (Claude / server) is started on leaving and called back on return, and the
        // answer goes on in the app; then the other chat is opened.
        ChatSession.debugMidTurn = {
            if c == .leaveFromB {
                // He is in B already (switched while A's question was still being read); he leaves AirPad from B.
                if copy {
                    await outside { WalkAway.Turn.current?.appLeft() }
                    await outside { WalkAway.Turn.current?.appBackgrounded() }
                }
                return
            }
            if copy {
                await outside { WalkAway.Turn.current?.appLeft() }
                try? await Task.sleep(for: .milliseconds(200))
                await outside { WalkAway.Turn.current?.appBecameActive() }
                try? await Task.sleep(for: .milliseconds(WalkAway.Turn.bounceWait * 1000 + 400))   // the copy is called back
            }
            await outside {
                switch c {
                case .returnToB: chat.load(bChat)
                case .launcher: chat.startNew()
                case .deleted: chat.load(bChat); chats.delete(id: aID)
                case .leaveFromB: break
                }
                switched = true
                bScreenDuring = chat.messages.map(\.id)
                streamingShownInB = chat.isStreaming
            }
        }
        chat.showPendingQuestion(follow)
        chat.startTurn { await lib.groundedSend(query: follow, store: store, chat: chat); chat.endPendingQuestion(follow) }
        if c == .leaveFromB {
            // "start B" at once, while A's question is still being read.
            chat.load(bChat)
            switched = true
            bScreenDuring = chat.messages.map(\.id)
            streamingShownInB = chat.isStreaming || chat.pendingUser != nil
        }
        await settle(chat)
        if c == .leaveFromB, copy {
            // The copy finishes in the background and is kept for A (B is open).
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 60, !WalkAway.Turn.live.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        ChatSession.debugMidTurn = nil
        guard switched else { t.row("\(tag): the chat was switched mid-turn", false, chat.lastError ?? "the turn never reached its answer"); return }
        let liveNow = chat.id
        let screen = chat.messages
        let savedA = chats.chats.first { $0.id == aID }
        let newInA = (savedA?.messages ?? []).filter { !aBefore.contains($0.id) }
        let aAnswer = newInA.last { $0.role == .assistant && !$0.text.isEmpty }
        let waitingA = ChatAnswerWaiting.shared.has(aID)
        let pendingA = WalkAway.pending.contains { $0.tag.chatID == aID }

        // 1 · where the answer is.
        switch c {
        case .deleted:
            t.row("\(tag): A's answer is dropped (A stays deleted), not saved anywhere, Today still counts it",
                  savedA == nil && !chats.chats.contains { ch in ch.messages.contains { $0.text.contains("QZALPHA") && ch.id != aID } }
                    && !waitingA && (r != .claude || CloudSpend.today().dollars > spendBefore.dollars),
                  "A saved \(savedA != nil) · waiting \(waitingA) · today +\(String(format: "%.4f", CloudSpend.today().dollars - spendBefore.dollars))")
        case .leaveFromB where copy:
            t.row("\(tag): A's question and its partial are in A; the copy's answer waits for A (kept, the row says so)",
                  newInA.contains { $0.role == .user && $0.text == follow } && (pendingA || aAnswer?.stopped == nil && aAnswer != nil) && waitingA,
                  "new in A \(newInA.count) · pending \(pendingA) · waiting \(waitingA)")
        default:
            t.row("\(tag): the answer is in A (saved), its row shows an answer is waiting",
                  newInA.contains { $0.role == .user && $0.text == follow } && aAnswer != nil && waitingA,
                  "new in A \(newInA.count) · answer \(aAnswer?.text.count ?? 0) chars · waiting \(waitingA)")
        }
        if c == .returnToB, r == .claude {   // only Claude's called-back copy is said (it was likely billed); his server's is free
            // (Needs the stand-in slower than the 0.5 s bounce wait — run_boundary.sh's --delay 0.15 — or the copy finishes
            // before it is called back: then it is "not used" and no line is due.)
            t.row("\(tag): it is his case — the copy was called back on return and the line under the answer says so, in A",
                  aAnswer?.walkAwayNote?.contains("called back when you returned") == true, aAnswer?.walkAwayNote ?? "no line")
        }
        // 2 · the other chat's screen (during the switch and after).
        let foreignOnScreen = screen.contains { m in !bOwn.contains(m.id) && (m.text.contains("QZALPHA") || newInA.contains { $0.id == m.id }) }
        let duringClean = c == .launcher ? bScreenDuring.isEmpty : bScreenDuring == bOwn
        t.row("\(tag): the chat on screen shows nothing of A (not its answer, its rows or its writing)",
              duringClean && !streamingShownInB && !foreignOnScreen && (c == .launcher ? liveNow != aID && liveNow != bID : liveNow == bID),
              "during \(bScreenDuring.count) · streaming shown \(streamingShownInB) · now \(screen.count) messages")
        // 3 · its saved file.
        let savedB = chats.chats.first { $0.id == bID }
        t.row("\(tag): B's saved file holds only B's messages", savedB?.messages.map(\.id) == bOwn, "\(savedB?.messages.count ?? -1) vs \(bOwn.count)")
        // 4 · its next request (bytes) and 5 · its cost.
        if c == .deleted || c == .returnToB || c == .launcher || c == .leaveFromB {
            if c == .launcher, liveNow == bID { t.row("\(tag): on the launcher", false); return }
            let m = mark()
            let next = "QZBRAVO and one more line on it?"
            await ask(next, chat: chat, lib: lib, store: store)
            let reqs = requests(since: m).filter { !$0.contains("Give this conversation a short title") }
            // A's answer, whole (a stand-in answer differs from B's own only in its numbers, so never a prefix).
            let ownTexts = Set(chat.messages.map(\.text))
            let aWords = [aAnswer?.text, newInA.first { $0.role == .assistant }?.text].compactMap { $0 }.filter { $0.count > 20 && !ownTexts.contains($0) }
            let enc = { (x: String) in String(decoding: (try? JSONSerialization.data(withJSONObject: [x])) ?? Data(), as: UTF8.self).dropFirst(2).dropLast(2) }
            let leaked = reqs.contains { b in b.contains("QZALPHA") || aWords.contains { b.contains(enc($0)) } || b.contains("QZSERVER") && r == .claude }
            t.row("\(tag): the next request from the chat on screen carries nothing of A (bytes as sent)",
                  !reqs.isEmpty && !leaked, "\(reqs.count) request(s) · \(reqs.map(\.count).max() ?? 0) bytes")
            let here = chat.messages
            let total = CloudLedger.shared.chatTotal(here)
            let mine = here.filter { $0.role == .assistant && CloudLedger.shared.answer($0.id) != nil }.count
            t.row("\(tag): that chat's cost counts only its own answers",
                  !here.contains { m in newInA.contains { $0.id == m.id } } && total.answers == mine,
                  "\(total.answers) answers counted · \(mine) its own")
        }
        // 6 · opening A: the answer lands there (a kept one too) and the row's mark goes.
        if c != .deleted {
            if let fresh = chats.chats.first(where: { $0.id == aID }) {
                await outside { chat.load(fresh) }
                await settle(chat)
                let inA = chat.messages
                let landed = inA.last { $0.role == .assistant && !$0.text.isEmpty && !aBefore.contains($0.id) }
                t.row("\(tag): opening A shows its answer under its question, and the row's mark goes",
                      landed != nil && landed?.stopped == nil && !ChatAnswerWaiting.shared.has(aID)
                        && !inA.contains { $0.text.contains("QZBRAVO") },
                      "\(inA.count) messages · \(landed?.text.count ?? 0) chars · stopped \(landed?.stopped?.rawValue ?? "none")")
            } else { t.row("\(tag): A is saved", false) }
        }
        chats.delete(id: aID); chats.delete(id: bID)
        if liveNow != aID && liveNow != bID { chats.delete(id: liveNow) }
    }

    /// §5 — a chat already mixed by an older build (his case, rebuilt with made-up words): recognised by what AirPad saved,
    /// offered, and moved home or removed only when chosen.
    static func repairRows(_ t: CloudKeysSelfTest.Rec) async {
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let aID = UUID(), bID = UUID()
        let aQ1 = M(role: .user, text: "QZALPHA which harbour has the oldest lighthouse?")
        let aA1 = M(role: .assistant, text: "QZALPHA an answer about lighthouses, ending with an offer to look further.")
        let aSure = M(role: .user, text: "Sure")
        let bQ1 = M(role: .user, text: "QZBRAVO what is a neap tide?"), bA1 = M(role: .assistant, text: "QZBRAVO a neap tide is a small one.")
        var row = M(role: .activity, text: "Searched the web"); row.activity = ChatSession.ToolActivity(icon: "globe", label: "Searched the web", detail: "q", links: [])
        var stray = M(role: .assistant, text: "QZSTRAY a long answer about the lighthouse search, from the other chat.")
        stray.walkAwayNote = WalkAway.calledBackNote(cost: "about $0.02")
        let bQ2 = M(role: .user, text: "QZBRAVO and the checklist?"), bA2 = M(role: .assistant, text: "QZBRAVO the checklist answer.")
        let now = Date()
        chats.upsert(Chat(id: aID, title: "QZALPHA chat", createdAt: now, updatedAt: now, messages: [aQ1, aA1, aSure]))
        chats.upsert(Chat(id: bID, title: "QZBRAVO chat", createdAt: now, updatedAt: now, messages: [bQ1, bA1, row, stray, bQ2, bA2]))
        // What the older build wrote: the stray's question noted (with its answer) under the chat it landed in.
        ChatReading.shared.noteAnswer(chat: bID, question: aSure.id, answer: stray.id, marks: [:])
        let session = ChatSession(); session.store = chats
        guard let bChat = chats.chats.first(where: { $0.id == bID }) else { t.row("repair: set up", false); return }
        session.load(bChat)
        let found = ChatStrays.strays(session.messages, chat: bID)
        let origin = found.first.flatMap { ChatStrays.origin(of: $0, in: bID, store: chats) }
        var notice = M(role: .assistant, text: "QZNOTICE library is off."); notice.provenance = .appNotice
        let clean = ChatStrays.strays([bQ1, bA1, notice, bQ2, bA2], chat: bID)
        t.row("repair · his mixed chat: the stray answer is recognised (an answer with no question of its own) and AirPad's record names its chat and question; a normal chat (an app line after an answer too) has none",
              found == [stray.id] && origin?.chat.id == aID && origin?.question == aSure.id && origin?.answered == false && clean.isEmpty,
              "\(found.count) found · origin \(origin?.chat.id == aID)")
        t.row("repair · nothing is moved or removed until he chooses", session.messages.count == 6 && chats.chats.first { $0.id == aID }?.messages.count == 3)
        if let o = origin { ChatStrays.move(stray.id, from: session, to: o) }
        try? await Task.sleep(for: .milliseconds(500))   // the saves land
        let home = chats.chats.first { $0.id == aID }?.messages ?? []
        let carry = ChatSession.claudeHistory(session.messages, record: ChatReading.shared.record(bID), privateIDs: [], deletedIDs: [],
                                              ledger: CloudLedger.shared, chat: bID)
        t.row("repair · \"\(ChatStrays.moveLabel)\": it goes under its question in its own chat, with its rows; it leaves this chat, its saved file and what it sends",
              home.map(\.id) == [aQ1.id, aA1.id, aSure.id, row.id, stray.id] && home.last?.chatID == aID
                && !session.messages.contains { $0.id == stray.id || $0.id == row.id }
                && chats.chats.first { $0.id == bID }?.messages.contains { $0.id == stray.id } == false
                && !carry.turns.contains { $0.content.contains("QZSTRAY") } && ChatAnswerWaiting.shared.has(aID),
              "home \(home.count) (ids in place \(home.map(\.id) == [aQ1.id, aA1.id, aSure.id, row.id, stray.id]), stamped \(home.last?.chatID == aID)) · here \(session.messages.count) · B saved without it \(chats.chats.first { $0.id == bID }?.messages.contains { $0.id == stray.id } == false) · not sent \(!carry.turns.contains { $0.content.contains("QZSTRAY") }) · mark \(ChatAnswerWaiting.shared.has(aID))")
        // "Remove it from this chat" (no chat to go home to: its record is gone).
        let cID = UUID()
        var stray2 = M(role: .assistant, text: "QZSTRAY2 an answer from a chat that no longer exists.")
        stray2.walkAwayNote = WalkAway.calledBackNote(cost: "about $0.01")
        chats.upsert(Chat(id: cID, title: "QZCHARLIE chat", createdAt: now, updatedAt: now, messages: [bQ1, bA1, stray2, bQ2, bA2]))
        // ★ Fix-up 3 (9) — what the older build wrote: the stray's question (in a chat since deleted) noted where it landed.
        ChatReading.shared.noteAnswer(chat: cID, question: UUID(), answer: stray2.id, marks: [:])
        if let c = chats.chats.first(where: { $0.id == cID }) { session.load(c) }
        let o2 = ChatStrays.origin(of: stray2.id, in: cID, store: chats)
        let offered2 = ChatStrays.strays(session.messages, chat: cID) == [stray2.id]
        ChatStrays.remove(stray2.id, from: session)
        t.row("repair · with no chat to go home to, only \"\(ChatStrays.removeLabel)\" is offered; it removes just that answer",
              offered2 && o2 == nil && session.messages.map(\.id) == [bQ1.id, bA1.id, bQ2.id, bA2.id])
        session.startNew()
        for id in [aID, bID, cID] { chats.delete(id: id) }
    }

    /// The guard below the feature: whatever assembles a request takes only this chat's messages.
    static func guardRows(_ t: CloudKeysSelfTest.Rec) async {
        typealias M = ChatSession.Message
        let a = UUID(), b = UUID()
        func stamped(_ m: M, _ c: UUID?) -> M { var x = m; x.chatID = c; return x }
        let mine = [stamped(M(role: .user, text: "Q1"), b), stamped(M(role: .assistant, text: "A1"), b)]
        let legacy = [M(role: .user, text: "Q0"), M(role: .assistant, text: "A0")]
        let stray = stamped(M(role: .assistant, text: "QZSTRAY an answer from another chat"), a)
        let before = ChatBoundary.refusedCount
        let wire = ChatSession.historyWire(legacy + mine + [stray], replayFrom: nil, reserveChars: 0, windowTokens: 8_000, chat: b)
        let claude = ChatSession.claudeHistory(legacy + mine + [stray], record: nil, privateIDs: [], deletedIDs: [], ledger: CloudLedger.shared, chat: b)
        let cloud = ChatSession.cloudHistory(legacy + mine + [stray], privateIDs: [], ledger: CloudLedger.shared, chat: b)
        t.row("guard · an exchange stamped with another chat's id is refused by every history (server/Mac/Apple, Claude, Claude plain) and logged",
              !wire.contains { ($0["content"] ?? "").contains("QZSTRAY") } && !claude.turns.contains { $0.content.contains("QZSTRAY") }
                && !cloud.turns.contains { $0.content.contains("QZSTRAY") } && ChatBoundary.refusedCount - before == 3
                && WalkAway.logLines.suffix(20).contains { $0.contains("chat boundary:") && $0.contains("refused") },
              "refused \(ChatBoundary.refusedCount - before)")
        // Default settings, a normal chat: the bytes are the same with the guard as without it.
        let plain = legacy + mine
        let w1 = ChatSession.historyWire(plain, replayFrom: nil, reserveChars: 0, windowTokens: 8_000)
        let w2 = ChatSession.historyWire(plain, replayFrom: nil, reserveChars: 0, windowTokens: 8_000, chat: b)
        let enc = { (x: [ModelRouter.WireMessage]) in String(decoding: (try? JSONSerialization.data(withJSONObject: x, options: [.sortedKeys])) ?? Data(), as: UTF8.self) }
        t.row("guard · a normal chat (its own and older unstamped messages) sends the same bytes with the guard as without it",
              enc(w1) == enc(w2) && w2.count == 4)
        t.row("guard · a message saved before this build (no chat id) decodes and belongs to the chat whose file holds it",
              (try? JSONDecoder().decode(M.self, from: Data(#"{"id":"\#(UUID().uuidString)","role":"assistant","text":"old"}"#.utf8)))?.chatID == nil
                && ChatBoundary.own(legacy, chat: b, path: "test").count == 2)
    }

    /// Amend 12-28f §1 — step 12's orders, on Claude, the request bytes in hand: a chat holds three entries; one (P) is
    /// marked Private; back in the chat, the notice; then
    /// A · "Keep the chat as it is" → ask (P still Private): 2 held, P's text in no request, the left-out line shown.
    /// B · the same, but P un-marked before asking: what happens is recorded (does P rejoin the held set, is its text sent
    ///     again, is he told).
    /// C · A, with an answer from another chat called back between the choice and the question (his case): it goes to its
    ///     own chat; this chat's request is A's.
    /// C-old · A, with that stray answer already in this chat's saved file (as an older build left it on his phone).
    /// D · A, with "Remove those answers".
    static func privateOrder(_ order: String, store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        var three: [(Node, String)] = []
        for n in room where three.count < 3 {
            let text = await store.readInFullText(nodeID: n.id)
            if text.count > 400 { three.append((n, String(text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ").prefix(60)))) }
        }
        guard three.count == 3, let k = store.nodes.firstIndex(where: { $0.id == three[1].0.id }) else { t.row("12-28f \(order): three entries", false); return }
        let (e1, p1) = three[0], (pe, pp) = three[1], (e2, p2) = three[2]
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store)
        chat.startNew()
        for e in [e1, pe, e2] { await ask("Summarise \"\(e.title)\" in two lines.", chat: chat, lib: lib, store: store) }
        let xID = chat.id
        func held() -> Set<String> {
            ChatHoldingBar.holding(chat, store: store).entries.reduce(into: Set<String>()) { $0.insert($1) }
        }
        let heldBefore = held()
        store.nodes[k].isPrivate = true; store.registerCloudBoundary()
        defer { store.nodes[k].isPrivate = false; store.registerCloudBoundary() }
        ChatCopies.sweep(chat, store: store)
        let notice = ChatCopies.pending(xID, store: store).map(\.id) == [pe.id]
        ChatCopies.choose(chat, entry: pe.id, remove: order == "D")
        if order == "B" { store.nodes[k].isPrivate = false; store.registerCloudBoundary(); ChatCopies.sweep(chat, store: store) }
        if order == "C" {
            // An answer asked in another chat, still being written when he came back and opened this one.
            guard let xChat = chats.chats.first(where: { $0.id == xID }) else { t.row("12-28f C: saved", false); return }
            chat.startNew()
            ChatSession.debugMidTurn = {
                await outside { WalkAway.Turn.current?.appLeft() }
                try? await Task.sleep(for: .milliseconds(200))
                await outside { WalkAway.Turn.current?.appBecameActive() }
                try? await Task.sleep(for: .milliseconds(900))
                await outside { chat.load(xChat) }
            }
            let q = "QZOTHER what's a good name for a boat?"
            chat.showPendingQuestion(q)
            chat.startTurn { await lib.groundedSend(query: q, store: store, chat: chat); chat.endPendingQuestion(q) }
            await settle(chat)
            ChatSession.debugMidTurn = nil
        }
        if order == "C-old", let xChat = chats.chats.first(where: { $0.id == xID }) {
            // The older build's stray: an assistant message with no question, no chat id, the called-back line.
            var stray = ChatSession.Message(role: .assistant, text: "QZOTHER Here is a long answer about naming boats, from another chat.")
            stray.walkAwayNote = WalkAway.calledBackNote(cost: "about $0.02")
            var c = xChat; c.messages.append(stray)
            chats.upsert(c)
            chat.startNew(); chat.load(c)
        }
        let heldAtAsk = held()
        AnthropicClient.debugBodies = []
        await ask("Anything else worth knowing?", chat: chat, lib: lib, store: store)
        let bodies = ChatRemembersSelfTest.bodies()
        let flat = bodies.map { ChatRemembersSelfTest.allText($0).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let pInRequest = flat.contains { $0.contains(pp) || $0.contains(pe.title) }
        let othersCarried = flat.contains { $0.contains(p1) } && flat.contains { $0.contains(p2) }
        let answer = chat.messages.last { $0.role == .assistant }
        let info = answer.flatMap { CloudLedger.shared.answer($0.id) }
        let leftLine = (info?.droppedHistoryTurns ?? 0) > 0
        let strayCarried = flat.contains { $0.contains("QZOTHER") }
        let detail = "held \(heldBefore.count)→\(heldAtAsk.count) (P held \(heldAtAsk.contains(pe.id))) · P in request \(pInRequest) · others carried \(othersCarried) · left-out line \(leftLine) (\(info?.droppedHistoryTurns ?? 0)) · stray carried \(strayCarried) · \(bodies.count) request(s)"
        switch order {
        case "B":
            // Recorded, not judged here (T's to rule): what un-marking does.
            t.info("12-28f B (un-marked before asking): " + detail)
            t.row("12-28f B · un-marked before asking: no Private entry is in any request (P is not Private now); what happens is recorded above",
                  notice && !bodies.isEmpty, detail)
        default:
            let label = ["A": "Keep the chat as it is → ask (P still Private)", "C": "Keep → an answer from another chat called back in between → ask (his case)",
                         "C-old": "Keep → the older build's stray answer already in the chat → ask", "D": "Remove those answers → ask"][order] ?? order
            // D removes every exchange that read P (with what else those read), so only "fewer held, P not among them" holds there.
            t.row("12-28f \(order) · \(label): \(order == "D" ? "fewer" : "one fewer") held, P not among them, P's text in no request\(order == "D" ? "" : ", the other entries carried, the left-out line shown")\(order == "C" ? ", the other chat's answer not here" : "")",
                  notice && !heldAtAsk.contains(pe.id) && heldBefore.contains(pe.id) && !pInRequest && !bodies.isEmpty
                    && (order == "D" ? heldAtAsk.count < heldBefore.count : heldAtAsk.count == heldBefore.count - 1 && othersCarried && leftLine)
                    && (order != "C" || !strayCarried),
                  detail)
        }
        for c in chats.chats where c.messages.contains(where: { $0.text.contains("QZOTHER") }) || c.id == xID { chats.delete(id: c.id) }
    }

    /// A Private entry read in chat A on his server, then chat B on Claude: nothing of it (its id, its title, its words, or
    /// the server's answer written from it) is in any Claude request.
    static func privateCanary(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        var picked: Node? = nil
        for n in room { if await store.readInFullText(nodeID: n.id).count > 600 { picked = n; break } }
        guard let entry = picked, let k = store.nodes.firstIndex(where: { $0.id == entry.id }) else { t.row("canary (A server, B Claude): an entry", false); return }
        let original = store.nodes[k].title
        store.nodes[k].title = original + " QX7-CANARY-B"
        store.nodes[k].isPrivate = true
        PrivateEntries.shared.debugSetRevealed(true)   // unlocked: his own server may read it
        store.registerCloudBoundary()
        defer {
            store.nodes[k].title = original; store.nodes[k].isPrivate = false
            PrivateEntries.shared.debugSetRevealed(false); store.registerCloudBoundary()
        }
        let text = await store.readInFullText(nodeID: entry.id)
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        var needles = [entry.id.lowercased(), "qx7-canary"]
        var i = flat.startIndex
        while flat.distance(from: i, to: flat.endIndex) >= 40 { let j = flat.index(i, offsetBy: 40); needles.append(String(flat[i..<j])); i = j }
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store)
        use(.claude)
        chat.startNew()
        await ask("QZBRAVO what is a neap tide?", chat: chat, lib: lib, store: store)
        let bID = chat.id
        guard let bChat = chats.chats.first(where: { $0.id == bID }) else { t.row("canary (A server, B Claude): B saved", false); return }
        use(.server)
        chat.startNew()
        let sm = mark()
        ChatSession.debugMidTurn = {
            await outside { WalkAway.Turn.current?.appLeft() }
            try? await Task.sleep(for: .milliseconds(200))
            await outside { WalkAway.Turn.current?.appBecameActive() }
            try? await Task.sleep(for: .milliseconds(900))
            await outside { chat.load(bChat) }
        }
        let q = "Summarise \"\(original)\" in detail."
        chat.showPendingQuestion(q)
        chat.startTurn { await lib.groundedSend(query: q, store: store, chat: chat); chat.endPendingQuestion(q) }
        await settle(chat)
        ChatSession.debugMidTurn = nil
        let serverRead = requests(since: sm).contains { b in needles.dropFirst(2).contains { b.lowercased().contains($0) } }
        use(.claude)
        let m = mark()
        AnthropicClient.debugBodies = []
        await ask("QZBRAVO and what about the moon?", chat: chat, lib: lib, store: store)
        await ask("QZBRAVO say it again in one line.", chat: chat, lib: lib, store: store)
        _ = m
        let bodies = AnthropicClient.debugBodies
        var leaks = 0
        for b in bodies {
            let low = (ChatRemembersSelfTest.allText((try? JSONSerialization.jsonObject(with: Data(b.utf8))) as? [String: Any] ?? [:])).lowercased()
            if low.contains("qzserver") { leaks += 1 }
            for nd in needles where low.contains(nd) { leaks += 1; break }
        }
        t.row("canary (A on his server reads a Private entry, B on Claude): 0 leaks — no id, title, words or server answer in any Claude request",
              serverRead && bodies.count >= 2 && leaks == 0 && chat.privateStop == nil,
              "server read it \(serverRead) · \(bodies.count) Claude requests · \(leaks) leaks · stopped \(chat.privateStop != nil)")
        if let a = chats.chats.first(where: { $0.messages.contains { $0.text.contains("QZSERVER") } }) { chats.delete(id: a.id) }
        chats.delete(id: bID)
    }
    // MARK: - ★ Review s69 — every way a turn starts is bound to its chat

    enum Entry: String { case sample = "the Sample's tap-to-send", web = "\"Search the web instead\"", read = "\"Read it in full\"" }

    /// Two chats on one session (as the app's `AppRouter.chat`): B with its own exchange, then A with one; A is open.
    static func twoChats(store: CorpusStore) async -> (chats: ChatStore, chat: ChatSession, lib: LibrarianState, aID: UUID, bID: UUID,
                                                         aBefore: Set<UUID>, bOwn: [UUID], bChat: Chat)? {
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store)
        lib.bindChat(chat)
        chat.startNew()
        await ask("QZBRAVO what is a neap tide, in two lines?", chat: chat, lib: lib, store: store)
        let bID = chat.id, bOwn = chat.messages.map(\.id)
        chat.startNew()
        await ask("QZALPHA tell me about spring tides in a few lines.", chat: chat, lib: lib, store: store)
        let aID = chat.id
        guard let bChat = chats.chats.first(where: { $0.id == bID }), aID != bID, !bOwn.isEmpty else { return nil }
        return (chats, chat, lib, aID, bID, Set(chat.messages.map(\.id)), bOwn, bChat)
    }

    /// Start `e` in A the way the surface does; B is opened at the answer's first words (outside the turn).
    static func startEntry(_ e: Entry, chat: ChatSession, lib: LibrarianState, store: CorpusStore) {
        switch e {
        case .sample: lib.startAsk("QZALPHA what do the sample entries say about tides?", store: store, chat: chat)
        case .web:
            lib.pendingWebSearchOffer = "QZALPHA latest news about spring tides"
            lib.startWebSearchOffer(store: store, chat: chat)
        case .read:
            let n = store.nodes.first { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
            lib.pendingReadInFullOffer = .init(query: "QZALPHA tell me about spring tides in a few lines.", nodeID: n?.id ?? "", title: n?.title ?? "")
            lib.startReadInFullOffer(store: store, chat: chat)
        }
    }

    /// The control: the Sample's tap-to-send as at ec82e054 (a bare `Task`, no binding): the answer lands in B.
    static func entryControl(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        guard let s = await twoChats(store: store) else { t.row("s69 control: set up (two chats)", false); return }
        var switched = false
        ChatSession.debugMidTurn = { await outside { s.chat.load(s.bChat); switched = true } }
        UserDefaults.standard.set(true, forKey: "ChatEntryOldPaths")
        startEntry(.sample, chat: s.chat, lib: s.lib, store: store)
        // The old path takes no part in the session's turn bookkeeping: wait for the answer itself.
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 60 {
            try? await Task.sleep(for: .milliseconds(200))
            if switched, !s.chat.isStreaming, s.chat.messages.map(\.id) != s.bOwn { break }
        }
        try? await Task.sleep(for: .milliseconds(800))
        UserDefaults.standard.removeObject(forKey: "ChatEntryOldPaths")
        ChatSession.debugMidTurn = nil
        let onB = s.chat.id == s.bID ? s.chat.messages : []
        let savedB = s.chats.chats.first { $0.id == s.bID }?.messages ?? []
        let landed = onB.map(\.id) != s.bOwn && onB.contains { $0.role == .assistant && !s.bOwn.contains($0.id) }
        t.row("s69 control · \(Entry.sample.rawValue) as at ec82e054 (a bare Task): A's answer lands in B (on screen, saved) — the entry rows below fail there",
              switched && landed && savedB.map(\.id) != s.bOwn, "switched \(switched) · on B's screen +\(onB.count - s.bOwn.count) · B saved \(savedB.count) vs \(s.bOwn.count)")
        for id in [s.aID, s.bID, s.chat.id] { s.chats.delete(id: id) }
        s.chat.startNew()
    }

    static func entryCase(_ e: Entry, store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        let tag = "s69 entry · \(e.rawValue)"
        guard let s = await twoChats(store: store) else { t.row("\(tag): set up (two chats)", false); return }
        let chat = s.chat, lib = s.lib
        let unboundBefore = ChatSession.debugUnboundStarts
        var switched = false, bScreenDuring: [UUID] = [], shownInB = false, offerInB = false
        ChatSession.debugMidTurn = {
            await outside {
                chat.load(s.bChat)
                switched = true
                bScreenDuring = chat.messages.map(\.id)
                shownInB = chat.isStreaming || chat.pendingUser != nil
                offerInB = lib.pendingWebSearchOffer != nil || lib.pendingReadInFullOffer != nil
            }
        }
        startEntry(e, chat: chat, lib: lib, store: store)
        await settle(chat)
        ChatSession.debugMidTurn = nil
        guard switched else { t.row("\(tag): B was opened mid-turn", false, chat.lastError ?? "the turn never reached its answer"); return }
        try? await Task.sleep(for: .milliseconds(500))
        let savedA = s.chats.chats.first { $0.id == s.aID }
        let newInA = (savedA?.messages ?? []).filter { !s.aBefore.contains($0.id) }
        let aAnswer = newInA.last { $0.role == .assistant && !$0.text.isEmpty }
        t.row("\(tag): started in A, B opened before the answer landed — the answer is in A (saved), its row shows an answer is waiting; it started through startTurn",
              newInA.contains { $0.role == .user && $0.text.contains("QZALPHA") } && aAnswer != nil && ChatAnswerWaiting.shared.has(s.aID)
                && ChatSession.debugUnboundStarts == unboundBefore,
              "new in A \(newInA.count) · answer \(aAnswer?.text.count ?? 0) chars · unbound starts \(ChatSession.debugUnboundStarts - unboundBefore)")
        let screen = chat.messages
        t.row("\(tag): B's screen shows nothing of A (during and after), and no offer of A's shows in B",
              bScreenDuring == s.bOwn && !shownInB && !offerInB && chat.id == s.bID && !screen.contains { $0.text.contains("QZALPHA") }
                && lib.pendingWebSearchOffer == nil && lib.pendingReadInFullOffer == nil,
              "during \(bScreenDuring.count)/\(s.bOwn.count) · writing shown \(shownInB) · offer \(offerInB) · now \(screen.count)")
        t.row("\(tag): B's saved file holds only B's messages", s.chats.chats.first { $0.id == s.bID }?.messages.map(\.id) == s.bOwn)
        let m = mark()
        await ask("QZBRAVO and one more line on it?", chat: chat, lib: lib, store: store)
        let reqs = requests(since: m).filter { !$0.contains("Give this conversation a short title") }
        let aWords = [aAnswer?.text].compactMap { $0 }.filter { $0.count > 20 && !chat.messages.map(\.text).contains($0) }
        let enc = { (x: String) in String(decoding: (try? JSONSerialization.data(withJSONObject: [x])) ?? Data(), as: UTF8.self).dropFirst(2).dropLast(2) }
        t.row("\(tag): B's next request carries nothing of A (bytes as sent)",
              !reqs.isEmpty && !reqs.contains { b in b.contains("QZALPHA") || aWords.contains { b.contains(enc($0)) } },
              "\(reqs.count) request(s)")
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
    }

    /// The offers belong to the chat whose answer they are under.
    static func offerRows(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        lib.installResendHandler(chat: chat, store: store); lib.bindChat(chat)
        let aID = UUID(), bID = UUID(), now = Date()
        let aMsgs = [M(role: .user, text: "QZALPHA what changed this week?"), M(role: .assistant, text: "QZALPHA nothing in the library covers it.")]
        let bMsgs = [M(role: .user, text: "QZBRAVO what is a neap tide?"), M(role: .assistant, text: "QZBRAVO a small tide.")]
        chats.upsert(Chat(id: aID, title: "QZALPHA", createdAt: now, updatedAt: now, messages: aMsgs))
        chats.upsert(Chat(id: bID, title: "QZBRAVO", createdAt: now, updatedAt: now, messages: bMsgs))
        guard let a = chats.chats.first(where: { $0.id == aID }), let b = chats.chats.first(where: { $0.id == bID }) else { t.row("s69 offers: set up", false); return }
        chat.load(a)
        let n = store.nodes.first { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        lib.pendingWebSearchOffer = "QZALPHA latest news this week"
        lib.pendingReadInFullOffer = .init(query: "QZALPHA what changed this week?", nodeID: n?.id ?? "", title: n?.title ?? "")
        let shownInA = lib.pendingWebSearchOffer != nil && lib.pendingReadInFullOffer != nil
        chat.load(b)
        let hiddenInB = lib.pendingWebSearchOffer == nil && lib.pendingReadInFullOffer == nil
        // A turn of A's still running while B is open (parked) makes its offer: stamped with A, not shown in B.
        ChatTurnScope.$current.withValue(ChatTurnScope(session: ObjectIdentifier(chat), chat: aID)) {
            lib.pendingWebSearchOffer = "QZALPHA latest news, from the parked turn"
        }
        let parkedHidden = lib.pendingWebSearchOffer == nil
        let bodies = AnthropicClient.debugBodies.count
        lib.startWebSearchOffer(store: store, chat: chat)
        lib.startReadInFullOffer(store: store, chat: chat)
        await lib.acceptReadInFullOffer(store: store, chat: chat)   // a caller that reaches the accept itself: still refused
        try? await Task.sleep(for: .milliseconds(800))
        let nothingInB = !chat.isTurnBusy && chat.messages.map(\.id) == bMsgs.map(\.id) && AnthropicClient.debugBodies.count == bodies
        chat.load(a)
        let backInA = lib.pendingWebSearchOffer == "QZALPHA latest news, from the parked turn" && lib.pendingReadInFullOffer != nil
        t.row("s69 offers · an offer made in A (and one a turn of A's makes while B is open) doesn't show in B; tapped there it does nothing (no re-ask, no turn removed, nothing sent); back in A it shows again",
              shownInA && hiddenInB && parkedHidden && nothingInB && backInA,
              "A \(shownInA) · hidden in B \(hiddenInB) · parked hidden \(parkedHidden) · nothing in B \(nothingInB) · back in A \(backInA)")
        lib.pendingWebSearchOffer = nil; lib.pendingReadInFullOffer = nil
        for id in [aID, bID] { chats.delete(id: id) }
        chat.startNew()
    }

    // MARK: - ★ Review s69d — while a turn of one chat runs, no other chat starts one (nothing waits)

    static func whole(_ m: ChatSession.Message?) -> Bool {
        guard let x = m?.text else { return false }
        return x.components(separatedBy: "Stand-in answer from").count == 2 && x.hasSuffix("(stand-in).")
    }
    /// Wait (outside every turn) until `done` or `seconds`.
    static func until(_ seconds: Double = 120, _ done: @MainActor () -> Bool) async {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < seconds, !done() { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// A synthetic text file ("QZDOCWORDS …") and a small picture, attached as the composer's plus does.
    static func attachments(_ lib: LibrarianState) async -> (doc: ModelDocument?, picture: Data?, preview: ModelPicture?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qz-tide-table.txt")
        try? "QZDOCWORDS the tide table says high water at noon and low water at six.".write(to: url, atomically: true, encoding: .utf8)
        let doc = await ModelDocument.make(url: url)
        try? FileManager.default.removeItem(at: url)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { c in
            UIColor(red: CGFloat(0x33) / 255, green: CGFloat(0x66) / 255, blue: CGFloat(0x99) / 255, alpha: 1).setFill()   // #336699; c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let keep = (lib.attachedSource, lib.attachedPreview)
        await lib.attachPicture(png)
        let preview = lib.attachedPreview
        lib.attachedSource = keep.0; lib.attachedPreview = keep.1
        return (doc, png, preview)
    }
    static func hasImage(_ body: String) -> Bool { body.contains("\"type\":\"image\"") || body.contains("\"type\" : \"image\"") }
    final class Flag: @unchecked Sendable { var on = false }

    /// (a) A's answer is being written (parked: B opened at its first words). In B, with words typed, a file and a picture
    /// attached and B's own two offers showing, every way a turn starts — the Ask bar, the Sample's tap-to-send, "Search
    /// the web instead", "Read it in full", ↻, Retry, Continue, "Continue without it" — is refused: nothing sent (then or
    /// after A's ends), no bubble, B unchanged on screen and in its file, the typed words, chips and offers kept; B is busy
    /// with the "Still answering in …" line (A's own composer has none; the launcher's does).
    /// (b) When A's turn ends the line goes and B's controls are back (observed, no polling); an Ask in B then goes, in B,
    /// with the chips. (Control, cf760752 + this file built with S69D_CONTROL: B's Ask waits — its bubble shows, the chips
    /// are taken at the tap — and is sent after A's ends.)
    static func noStartElsewhere(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        guard let s = await twoChats(store: store) else { t.row("s69d no turn starts in another chat: set up", false); return }
        let chat = s.chat, lib = s.lib
        let a = await attachments(lib)
        guard let doc = a.doc, let png = a.picture else { t.row("s69d no turn starts in another chat: the file and picture", false); return }
        let bQ = s.bChat.messages.first { $0.role == .user }?.text ?? ""
        let typed = "QZBRAVO words typed while A answers"
        let qAsk = "QZBRAVO how high does a neap tide reach?", qSample = "QZBRAVO what do the sample entries say about neap tides?"
        var ownLine: String? = "x", launcherLine: String?, busy = false, elsewhere = false, line: String?, refused = -1
        var sentDuring = true, bubble: String? = "x", bScreen = false, kept = false, offersKept = false
        let notified = Flag()
        let m = mark()
        #if !S69D_CONTROL
        let refused0 = ChatSession.debugRefusedStarts
        #endif
        ChatSession.debugMidTurn = {
            #if !S69D_CONTROL
            await outside { ownLine = chat.stillAnsweringLine(); launcherLine = chat.stillAnsweringLine(nextChat: true) }   // in A
            #endif
            await outside { chat.load(s.bChat) }
            await outside {
                lib.inputText = typed
                lib.attachedDocument = doc; lib.attachedSource = png; lib.attachedPreview = a.preview
                let n = store.nodes.first { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
                lib.pendingWebSearchOffer = "QZBRAVO latest news about neap tides"   // B's own offers (made with B open)
                lib.pendingReadInFullOffer = .init(query: bQ, nodeID: n?.id ?? "", title: n?.title ?? "")
                busy = chat.isTurnBusy
                #if !S69D_CONTROL
                elsewhere = chat.answeringElsewhere == s.aID
                line = chat.stillAnsweringLine()
                withObservationTracking { _ = chat.answeringElsewhere } onChange: { notified.on = true }
                #endif
                lib.startAsk(qAsk, store: store, chat: chat)       // the Ask bar
                lib.startAsk(qSample, store: store, chat: chat)    // the Sample's tap-to-send
                lib.startWebSearchOffer(store: store, chat: chat)
                lib.startReadInFullOffer(store: store, chat: chat)
            }
            await outside { Task { await chat.regenerateLast() } }          // ↻
            await outside { Task { await chat.retryLastUserTurn() } }       // Retry
            await outside { Task { await chat.continuePartial() } }         // Continue
            await outside { Task { await chat.continueWithoutPrivate() } }  // Continue without it
            try? await Task.sleep(for: .milliseconds(700))   // A's turn is held here
            await outside {
                sentDuring = requests(since: m).contains { $0.contains("QZBRAVO") }
                bubble = chat.pendingUser
                bScreen = chat.id == s.bID && chat.messages.map(\.id) == s.bOwn
                kept = lib.inputText == typed && lib.attachedDocument == doc && lib.attachedSource == png
                offersKept = lib.webSearchOffer(in: chat) != nil && lib.readInFullOffer(in: chat) != nil
                #if !S69D_CONTROL
                refused = ChatSession.debugRefusedStarts - refused0
                #endif
            }
        }
        lib.startAsk("QZALPHA sure, go on", store: store, chat: chat)
        await until { chat.runningTurnChat == nil && chat.parked == nil && !chat.isStreaming && ChatSession.debugMidTurn == nil }
        try? await Task.sleep(for: .milliseconds(3000))   // long enough for a waiting turn to have started and been sent
        ChatSession.debugMidTurn = nil
        let sentLater = requests(since: m).contains { $0.contains("QZBRAVO") }
        let savedB = s.chats.chats.first { $0.id == s.bID }?.messages ?? []
        let aNew = (s.chats.chats.first { $0.id == s.aID }?.messages ?? []).filter { !s.aBefore.contains($0.id) }
        let titleA = s.chats.chats.first { $0.id == s.aID }?.title
        #if S69D_CONTROL
        let expected: String? = nil
        #else
        let expected: String? = ChatSession.stillAnsweringText(title: titleA)
        #endif
        let lineOK = expected != nil && line == expected && line?.hasPrefix("Still answering in ") == true
        t.row("s69d (a) no turn starts in another chat · A's answer is written (B open): in B the Ask bar, the Sample's tap, both offers, ↻, Retry, Continue and \"Continue without it\" are all refused — nothing sent (then or after A's), no bubble, B unchanged on screen and in its file, the typed words, chips and offers kept; B busy with the \"Still answering in …\" line (none in A's own composer; the launcher's has it)",
              busy && elsewhere && lineOK && ownLine == nil && launcherLine == line && refused == 8 && !sentDuring && !sentLater
                && bubble == nil && bScreen && savedB.map(\.id) == s.bOwn && kept && offersKept
                && whole(aNew.last { $0.role == .assistant }) && !aNew.contains { $0.text.contains("QZBRAVO") },
              "busy \(busy) · elsewhere \(elsewhere) · line \(lineOK) (A's own \(ownLine == nil ? "none" : "SHOWN"), launcher \(launcherLine == line)) · refused \(refused)/8 · sent during \(sentDuring) after \(sentLater) · bubble \(bubble ?? "none") · B unchanged \(bScreen)/\(savedB.map(\.id) == s.bOwn) · words+chips kept \(kept) · offers kept \(offersKept) · A whole \(whole(aNew.last { $0.role == .assistant }))")
        // (b) A's turn is over: the line goes, the controls come back; an Ask in B goes, in B, and takes the chips now.
        #if S69D_CONTROL
        let back = !chat.isTurnBusy && notified.on
        #else
        let back = !chat.isTurnBusy && chat.answeringElsewhere == nil && chat.stillAnsweringLine() == nil && notified.on
        #endif
        let m2 = mark()
        lib.startAsk(qAsk, store: store, chat: chat)
        await settle(chat)
        let bNow = chat.messages
        let tail = Array(bNow.dropFirst(s.bOwn.count))
        let reqs = requests(since: m2).filter { $0.contains("neap tide reach") }
        let tookFile = reqs.contains { $0.contains("QZDOCWORDS") }
        t.row("s69d (b) when A's turn ends · the line goes and B's controls are back (observed, no polling); an Ask in B then goes, in B (a whole answer), and takes the file attached in B",
              back && chat.id == s.bID && Array(bNow.prefix(s.bOwn.count)).map(\.id) == s.bOwn && tail.first?.text == qAsk
                && whole(tail.last { $0.role == .assistant }) && tookFile && lib.attachedDocument == nil
                && !(s.chats.chats.first { $0.id == s.aID }?.messages ?? []).contains { $0.text.contains("QZBRAVO") },
              "back \(back) (observed \(notified.on)) · B +\(tail.count) · whole \(whole(tail.last { $0.role == .assistant })) · took the file \(tookFile)")
        lib.inputText = ""; lib.removeAttachedDocument(); lib.removeAttachedPicture()
        lib.pendingWebSearchOffer = nil; lib.pendingReadInFullOffer = nil
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
    }

    // MARK: - ★ Review s69e — the controls read what the start refuses; a refused re-ask stays; a deleted chat's turn ends
    // (Not in the S69D_CONTROL build: it compiles against cf760752, which has none of this.)
    #if !S69D_CONTROL

    /// Each scenario runs twice: as at c56b07ab (`ChatS69eOld`, the control: the fault shows) and as now.
    static func s69eRows(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        func both<R>(_ f: () async -> R?) async -> (old: R?, now: R?) {
            UserDefaults.standard.set(true, forKey: "ChatS69eOld")
            let o = await f()
            UserDefaults.standard.removeObject(forKey: "ChatS69eOld")
            return (o, await f())
        }
        let held = await both { await heldSend(store: store) }
        if let o = held.old, let n = held.now {
            t.row("s69e (1a) \"Load and ask\" still loading (a bound turn, nothing streams) · the Ask send is off and refused: the typed words and the file chip stay, no bubble, nothing sent (control c56b07ab: \(o.loadEnabled ? "send ON" : "off"), words \(o.loadKept ? "kept" : "LOST"))",
                  !n.loadEnabled && n.loadKept && !n.loadSent && o.loadEnabled && !o.loadKept, n.loadDetail)
            t.row("s69e (1b) a held-answer resume runs, from the launcher · the Ask send and the Sample's tap are off and refused: no new (empty) chat, the typed words and chip stay, the \"Still answering in …\" line shows (control c56b07ab: \(o.resumeEnabled ? "send ON" : "off"), \(o.resumeSameChat ? "same chat" : "an EMPTY chat opened"), words \(o.resumeKept ? "kept" : "LOST"))",
                  !n.resumeEnabled && n.resumeSameChat && n.resumeKept && n.resumeLine && !n.resumeSent && o.resumeEnabled && !o.resumeSameChat && !o.resumeKept,
                  n.resumeDetail)
        } else { t.row("s69e (1) held send: set up", false) }
        let pick = await both { await refusedPickUp(store: store) }
        if let o = pick.old, let n = pick.now {
            t.row("s69e (2a) B's pick-up while A's answer is written · refused, it stays pending (nothing sent meanwhile) and runs in B when A's turn ends with B open: a whole new answer replaces the stopped one (control c56b07ab: \(o.pendingDuring ? "kept" : "DROPPED"), re-asked \(o.reasked))",
                  n.pendingDuring && !n.sentDuring && n.reasked && !n.pendingAfter && !o.pendingDuring && !o.reasked, n.detail)
        } else { t.row("s69e (2a) pick-up: set up", false) }
        if serverURL != nil {
            let copy = await both { await askAgainWhileOther(store: store) }
            if let o = copy.old, let n = copy.now {
                t.row("s69e (2b) \"Ask again now\" under B's copy while A's answer is written · the button is off and a tap doesn't cancel the copy (it is left to land; nothing re-asked) (control c56b07ab: copy \(o.cancelled ? "CANCELLED" : "kept"))",
                      n.busy && !n.cancelled && n.running && !n.sent && o.cancelled, n.detail)
            } else { t.row("s69e (2b) Ask again now: set up", false) }
        } else { t.info("s69e (2b) needs -BoundaryServerURL (the copy is a request to fake_server.py)") }
        let del = await both { await deleteRunning(store: store) }
        if let o = del.old, let n = del.now {
            t.row("s69e (3) the chat whose answer is written is deleted · its turn is cancelled (the answer cut short and dropped, not saved), the other chats are free at once and an Ask there goes (control c56b07ab: \(o.cutShort ? "cut" : "ran to its END") in \(o.freedAfter) s)",
                  n.cutShort && !n.saved && n.freed && n.nextAsked && !o.cutShort && o.freedAfter >= 1.5, n.detail)
        } else { t.row("s69e (3) delete: set up", false) }
    }

    struct HeldSend { var loadEnabled, loadKept, loadSent, resumeEnabled, resumeSameChat, resumeKept, resumeLine, resumeSent: Bool
                      var loadDetail, resumeDetail: String }
    /// (1a) "Load and ask" in A, its model load held (`debugCatalogLoad`); (1b) a held-answer resume in A (its own bound,
    /// held) and the Ask from the launcher (a new chat). The sends go through `LibrarianState.send`, as the surface's.
    static func heldSend(store: CorpusStore) async -> HeldSend? {
        use(.claude)
        guard let s = await twoChats(store: store) else { return nil }
        let chat = s.chat, lib = s.lib
        let a = await attachments(lib)
        guard let doc = a.doc else { return nil }
        let release = Flag()
        func hold() async { let t0 = Date(); while !release.on, Date().timeIntervalSince(t0) < 20 { try? await Task.sleep(for: .milliseconds(100)) } }
        var r = HeldSend(loadEnabled: true, loadKept: false, loadSent: true, resumeEnabled: true, resumeSameChat: false, resumeKept: false,
                         resumeLine: false, resumeSent: true, loadDetail: "", resumeDetail: "")
        // (1a)
        let typed = "QZLOADWORDS typed while the model loads"
        ChatSession.debugCatalogLoad = { _ in await hold() }
        chat.debugSetLoadOffer("qz/fake-model")
        let m = mark()
        await outside { Task { await chat.loadAndAsk() } }
        await until(10) { chat.runningMainTurn }
        await outside {
            lib.inputText = typed; lib.attachedDocument = doc
            r.loadEnabled = lib.askCanStart(chat: chat, newChat: false)
            lib.send(typed, typed: true, store: store, chat: chat, newChat: false) {}
        }
        try? await Task.sleep(for: .milliseconds(600))
        let bubbleA = chat.pendingUser
        r.loadKept = lib.inputText == typed && lib.attachedDocument == doc && chat.id == s.aID
        release.on = true
        await settle(chat)
        ChatSession.debugCatalogLoad = nil
        r.loadSent = requests(since: m).contains { $0.contains("QZLOADWORDS") }
        r.loadDetail = "in the load: send \(r.loadEnabled ? "ON" : "off") · words+chip kept \(r.loadKept) · bubble \(bubbleA ?? "none") · sent \(r.loadSent)"
        // (1b)
        release.on = false
        let typed2 = "QZRESUMEWORDS typed from the launcher while A resumes"
        await outside { lib.inputText = typed2; lib.attachedDocument = doc }
        let m2 = mark()
        await outside { Task { await chat.bound(overlaps: true) { await hold() } } }   // the held-answer resume's own bound
        await until(10) { chat.runningTurnChat == s.aID }
        var line: String?
        await outside {
            r.resumeEnabled = lib.askCanStart(chat: chat, newChat: true)
            line = chat.stillAnsweringLine(nextChat: true)
            lib.send(typed2, typed: true, store: store, chat: chat, newChat: true) { chat.startNew() }                    // the Ask bar
            lib.send("QZRESUMEWORDS the sample's tap", typed: false, store: store, chat: chat, newChat: true) { chat.startNew() }   // the Sample
        }
        try? await Task.sleep(for: .milliseconds(600))
        r.resumeSameChat = chat.id == s.aID
        r.resumeKept = lib.inputText == typed2 && lib.attachedDocument == doc
        r.resumeLine = line == ChatSession.stillAnsweringText(title: s.chats.chats.first { $0.id == s.aID }?.title)
        release.on = true
        await settle(chat)
        r.resumeSent = requests(since: m2).contains { $0.contains("QZRESUMEWORDS") }
        r.resumeDetail = "in the resume: send \(r.resumeEnabled ? "ON" : "off") · same chat \(r.resumeSameChat) · words+chip kept \(r.resumeKept) · line \(r.resumeLine) · sent \(r.resumeSent)"
        lib.inputText = ""; lib.removeAttachedDocument(); lib.removeAttachedPicture()
        let extra = chat.id
        for id in [s.aID, s.bID, extra] { s.chats.delete(id: id) }
        chat.startNew()
        return r
    }

    /// B with a stopped answer (stopped when the user left: a pick-up armed for it). A's answer is written; B is opened at
    /// its first words, so B's pick-up is tried while A's turn runs.
    struct PickUpResult { var pendingDuring = false, sentDuring = true, reasked = false, pendingAfter = true; var detail = "" }
    static func refusedPickUp(store: CorpusStore) async -> PickUpResult? {
        use(.claude)
        guard let s = await twoChats(store: store) else { return nil }
        let chat = s.chat, lib = s.lib
        var b = s.bChat
        guard let li = b.messages.lastIndex(where: { $0.role == .assistant }) else { return nil }
        b.messages[li].stopped = .leftApp
        let stoppedID = b.messages[li].id   // the stand-in answers alike: a new answer is a new message
        s.chats.upsert(b)
        WalkAway.PickUp.items.removeAll()
        WalkAway.PickUp.items.append(.init(chatID: s.bID, messageID: stoppedID, session: chat))
        var r = PickUpResult()
        let m = mark()
        ChatSession.debugMidTurn = {
            await outside { chat.load(b) }
            try? await Task.sleep(for: .milliseconds(1500))   // the pick-up's own wait (600 ms) is over: tried, refused
            await outside {
                r.pendingDuring = WalkAway.PickUp.items.contains { $0.messageID == stoppedID }
                r.sentDuring = requests(since: m).contains { $0.contains("QZBRAVO") }
            }
        }
        lib.startAsk("QZALPHA sure, go on", store: store, chat: chat)
        await until(30) { chat.runningTurnChat == nil && chat.parked == nil && ChatSession.debugMidTurn == nil }
        ChatSession.debugMidTurn = nil
        // A's turn is over with B open: the pick-up goes now (its own 600 ms), as one re-ask in B.
        await until(15) { chat.id == s.bID && !chat.isStreaming && chat.runningTurnChat == nil && chat.messages.last?.role == .assistant
                            && chat.messages.last?.stopped == nil && chat.messages.last?.id != stoppedID }
        await settle(chat)
        let last = chat.id == s.bID ? chat.messages.last : nil
        r.reasked = last?.role == .assistant && last?.stopped == nil && last?.id != stoppedID && whole(last)
            && requests(since: m).contains { $0.contains("QZBRAVO") }
        r.pendingAfter = WalkAway.PickUp.items.contains { $0.messageID == stoppedID }
        r.detail = "during A: pending \(r.pendingDuring) · sent \(r.sentDuring) · after A: re-asked in B \(r.reasked) (in B \(chat.id == s.bID), last \(last?.role.rawValue ?? "none") stopped \(last?.stopped.map { "\($0)" } ?? "nil") whole \(whole(last)) changed \(last?.id != stoppedID) sent \(requests(since: m).contains { $0.contains("QZBRAVO") })) · still pending \(r.pendingAfter)"
        WalkAway.PickUp.items.removeAll()
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
        return r
    }

    /// B's last answer is still being written by its copy (a background request to the server stand-in, tagged for it); A's
    /// answer is written with B open; "Ask again now" is tapped under B's copy.
    struct CopyResult { var busy = false, cancelled = true, running = false, sent = true; var detail = "" }
    static func askAgainWhileOther(store: CorpusStore) async -> CopyResult? {
        use(.claude)
        guard let url = serverURL.flatMap({ URL(string: $0 + "/v1/chat/completions") }),
              let s = await twoChats(store: store) else { return nil }
        let chat = s.chat, lib = s.lib
        var b = s.bChat
        guard let li = b.messages.lastIndex(where: { $0.role == .assistant }) else { return nil }
        b.messages[li].stopped = .handedOff
        let copyID = b.messages[li].id
        s.chats.upsert(b)
        var r = CopyResult()
        let m = mark()
        ChatSession.debugMidTurn = {
            await outside { chat.load(b) }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": "fake/boundary-server", "stream": true,
                                                                        "messages": [["role": "user", "content": "QZCOPY a copy still being written"]]])
            let task = WalkAway.Background.shared.session.downloadTask(with: req)
            let tag = WalkAway.Background.Tag(chatID: s.bID, messageID: copyID, route: WalkAway.RouteKind.server.rawValue, model: "fake/boundary-server")
            task.taskDescription = (try? JSONEncoder().encode(tag)).map { String(decoding: $0, as: UTF8.self) }
            task.resume()
            try? await Task.sleep(for: .milliseconds(300))
            await outside {
                r.busy = chat.isTurnBusy   // "Ask again now" is .disabled(isTurnBusy)
                WalkAway.Reconcile.check(chat)
                WalkAway.Reconcile.restartRequested.insert(copyID)   // the tap
            }
            try? await Task.sleep(for: .milliseconds(2500))
            await outside {
                r.cancelled = WalkAway.Background.shared.cancelledOnReturn.contains(task.taskIdentifier)
                    || (task.error as? URLError)?.code == .cancelled   // the take-back's cancel (its end may be handled already)
                r.running = task.state == .running || task.state == .suspended || (task.state == .completed && task.error == nil)
                r.sent = requests(since: m).contains { $0.contains("QZBRAVO") }
                // Clean up: the copy goes (not a take-back), the tap with it, and A comes back on screen (B's check ends).
                WalkAway.Reconcile.restartRequested.remove(copyID)
                WalkAway.Background.shared.cancelledHere.insert(task.taskIdentifier)
                task.cancel()
                if let aChat = s.chats.chats.first(where: { $0.id == s.aID }) { chat.load(aChat) }
            }
        }
        lib.startAsk("QZALPHA sure, go on", store: store, chat: chat)
        await until(30) { chat.runningTurnChat == nil && chat.parked == nil && ChatSession.debugMidTurn == nil }
        ChatSession.debugMidTurn = nil
        await settle(chat)
        r.detail = "B busy \(r.busy) · copy cancelled \(r.cancelled) · still running/landed \(r.running) · re-asked \(r.sent)"
        WalkAway.Reconcile.restartRequested.remove(copyID)
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
        return r
    }

    /// A's answer is written; at its first words A is deleted the way the surface's Delete does (startNew, delete, then the
    /// session told); a new chat is open. Then an Ask in that chat.
    struct DeleteResult { var cutShort = false, saved = true, freed = false, nextAsked = false; var freedAfter = 0.0; var detail = "" }
    static func deleteRunning(store: CorpusStore) async -> DeleteResult? {
        use(.claude)
        guard let s = await twoChats(store: store) else { return nil }
        let chat = s.chat, lib = s.lib
        var r = DeleteResult()
        var seen = ""
        var deletedAt = Date()
        ChatSession.debugMidTurn = {
            await outside {
                chat.startNew()
                s.chats.delete(id: s.aID)
                chat.chatDeleted(s.aID)
                deletedAt = Date()
            }
        }
        lib.startAsk("QZALPHA sure, go on", store: store, chat: chat)
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 30 {
            if let p = chat.parked, p.chat == s.aID {
                for x in [p.streamingText, p.messages.last(where: { $0.role == .assistant && !s.aBefore.contains($0.id) })?.text ?? ""] where x.count > seen.count { seen = x }
            }
            if ChatSession.debugMidTurn == nil, chat.runningTurnChat == nil { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        r.freedAfter = (Date().timeIntervalSince(deletedAt) * 10).rounded() / 10
        // Cut short: the turn ends at once (the stand-in writes a word every 0.15 s, so a turn left running ends seconds later).
        r.cutShort = r.freedAfter < 1.0 && !(seen.components(separatedBy: "Stand-in answer from").count == 2 && seen.hasSuffix("(stand-in)."))
        r.saved = s.chats.chats.contains { $0.id == s.aID }
        r.freed = chat.runningTurnChat == nil && chat.canStartTurnNow() && chat.stillAnsweringLine() == nil
        ChatSession.debugMidTurn = nil
        let newID = chat.id
        lib.startAsk("QZCHARLIE what is a tide, in one line?", store: store, chat: chat)
        await settle(chat)
        r.nextAsked = chat.id == newID && whole(chat.messages.last { $0.role == .assistant })
        r.detail = "A's answer seen \(seen.count) chars, cut short \(r.cutShort) · A saved \(r.saved) · free after \(r.freedAfter) s \(r.freed) · an Ask in the new chat \(r.nextAsked)"
        for id in [s.aID, s.bID, newID] { s.chats.delete(id: id) }
        chat.startNew()
        return r
    }

    #endif

    /// Finding 5 — ↻ tapped twice in one frame (before the button disables): one regeneration, as one tap.
    static func doubleRegenerate(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.claude)
        guard let s = await twoChats(store: store) else { t.row("s69c double ↻: set up", false); return }
        let chat = s.chat
        func quiet() async { await settle(chat); try? await Task.sleep(for: .milliseconds(2500)); await settle(chat) }
        let m1 = mark()
        await outside { Task { await chat.regenerateLast() } }
        await quiet()
        let one = requests(since: m1).count
        let m2 = mark()
        await outside { Task { await chat.regenerateLast() }; Task { await chat.regenerateLast() } }
        await quiet()
        let two = requests(since: m2).count
        let users = chat.messages.filter { $0.role == .user }.count, answers = chat.messages.filter { $0.role == .assistant }.count
        t.row("s69c double ↻ · two taps of ↻ in one frame: one regeneration (as many requests as one tap), one question and one answer",
              one > 0 && two == one && users == 1 && answers == 1 && whole(chat.messages.last),
              "one tap \(one) request(s) · two taps \(two) · questions \(users) answers \(answers)")
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
    }

    /// Finding 3 — a turn with a thought process (the stub's, Apple route) whose chat is left mid-answer: its reasoning
    /// stays its own; the chat opened shows no Thought-process panel, during or after.
    static func parkedThinking(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.apple)
        let d = UserDefaults.standard
        guard let s = await twoChats(store: store) else { t.row("s69c parked thinking: set up", false); return }
        let chat = s.chat, lib = s.lib
        d.set(true, forKey: "StubAnswerThinking")
        defer { d.removeObject(forKey: "StubAnswerThinking") }
        var inTurn = "", inTurnParked = "", liveDuring = "x", panelDuring = true
        ChatSession.debugMidTurn = {
            inTurn = chat.streamingThinking   // the positive control: the turn has its reasoning
            await outside { chat.load(s.bChat) }
            inTurnParked = chat.streamingThinking
            await outside {
                liveDuring = chat.streamingThinking
                panelDuring = !chat.isStreaming && !chat.streamingThinking.isEmpty
            }
        }
        await ask("QZALPHA sure, go on", chat: chat, lib: lib, store: store)
        await until(60) { chat.runningTurnChat == nil && chat.parked == nil && ChatSession.debugMidTurn == nil }
        ChatSession.debugMidTurn = nil
        let liveAfter = chat.streamingThinking
        let panelAfter = chat.messages.last?.role == .assistant && !chat.isStreaming && !liveAfter.isEmpty
        t.row("s69c parked thinking · A's answer has a thought process; B opened mid-answer: the turn keeps its reasoning, B shows no Thought-process panel (during or after A's answer)",
              inTurn.contains("QZTHINK") && inTurnParked.contains("QZTHINK") && liveDuring.isEmpty && !panelDuring
                && !liveAfter.contains("QZTHINK") && !panelAfter && chat.id == s.bID,
              "in turn \(inTurn.contains("QZTHINK")) · parked \(inTurnParked.contains("QZTHINK")) · B during \(liveDuring.isEmpty ? "none" : "SHOWN") · B after \(liveAfter.isEmpty ? "none" : "SHOWN")")
        for id in [s.aID, s.bID] { s.chats.delete(id: id) }
        chat.startNew()
    }

    /// Finding 3 — Continue's request after a message stamped with another chat (a mis-stamp): the foreign message isn't
    /// carried; the chat's own are; and a Claude partial continued on a small model goes without its plain marks.
    static func continuationForeignRow(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.apple)
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let aID = UUID(), now = Date()
        var foreign = M(role: .assistant, text: "QZFOREIGN an answer of another chat"); foreign.chatID = UUID()
        var partial = M(role: .assistant, text: "QZCONT2 Tides rise [#3] and"); partial.isPartial = true
        partial.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
        let msgs = [M(role: .user, text: "QZCONT2 first question"), foreign, M(role: .user, text: "QZCONT2 tell me about tides"), partial]
        chats.upsert(Chat(id: aID, title: "QZCONT2", createdAt: now, updatedAt: now, messages: msgs))
        guard let a = chats.chats.first(where: { $0.id == aID }) else { t.row("s69b continuation guard: set up", false); return }
        chat.load(a)
        let m = mark()
        Task { await chat.continuePartial() }   // as the row's Continue button
        await settle(chat)
        let reqs = requests(since: m)
        let own = reqs.contains { $0.contains("QZCONT2 first question") }
        let foreignSent = reqs.contains { $0.contains("QZFOREIGN") }
        let marks = reqs.contains { $0.contains("[#3]") }
        t.row("s69b continuation guard · Continue after a message stamped with another chat: the foreign message isn't carried (its own are), and the Claude partial goes to the small model without its plain mark",
              !reqs.isEmpty && own && !foreignSent && !marks,
              "\(reqs.count) request(s) · own carried \(own) · foreign carried \(foreignSent) · [#3] sent \(marks)")
        chats.delete(id: aID)
        chat.startNew()
    }

    /// Finding 4 — a continuation whose chat is left mid-stream saves its whole text (Apple's model, the stub).
    static func continuationRow(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.apple)
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let aID = UUID(), bID = UUID(), now = Date()
        var partial = M(role: .assistant, text: "QZCONT Tides rise and"); partial.isPartial = true
        chats.upsert(Chat(id: aID, title: "QZCONT", createdAt: now, updatedAt: now, messages: [M(role: .user, text: "QZCONT tell me about tides"), partial]))
        chats.upsert(Chat(id: bID, title: "QZBRAVO", createdAt: now, updatedAt: now,
                          messages: [M(role: .user, text: "QZBRAVO what is a neap tide?"), M(role: .assistant, text: "QZBRAVO a small tide.")]))
        guard let a = chats.chats.first(where: { $0.id == aID }), let b = chats.chats.first(where: { $0.id == bID }) else { t.row("s69 continuation: set up", false); return }
        chat.load(a)
        var switched = false
        ChatSession.debugMidTurn = { await outside { chat.load(b); switched = true } }
        Task { await chat.continuePartial() }   // as the row's Continue button
        await settle(chat)
        ChatSession.debugMidTurn = nil
        try? await Task.sleep(for: .milliseconds(500))
        let last = chats.chats.first { $0.id == aID }?.messages.last
        let text = last?.text ?? ""
        t.row("s69 continuation · Continue in A, B opened mid-stream: A's answer is saved whole (its first words too, not only what came after the switch), finished; B holds nothing of it",
              switched && text.hasPrefix("QZCONT Tides rise and") && text.contains("QZSTUB") && text.trimmingCharacters(in: .whitespaces).hasSuffix("(stub).") && last?.isPartial == nil
                && chat.id == bID && !chat.messages.contains { $0.text.contains("QZCONT") },
              "switched \(switched) · saved \(text.count) chars · first words kept \(text.contains("QZSTUB"))")
        for id in [aID, bID] { chats.delete(id: id) }
        chat.startNew()
    }

    /// Finding 6 — a mixed chat (a Claude answer with a mark no source stands behind, then a question to his server): the
    /// server's request carries the answer as it did before s68 (no `[#n]`); Claude's own carry keeps the mark.
    static func smallModelHistoryRow(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        use(.server)
        typealias M = ChatSession.Message
        let chats = ChatStore(); await chats.loadIfNeeded()
        let chat = ChatSession(); chat.store = chats
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = false
        lib.installResendHandler(chat: chat, store: store); lib.bindChat(chat)
        let id = UUID(), now = Date()
        var claude = M(role: .assistant, text: "QZMIX a neap tide is a small one [#4] and comes twice a month.")
        claude.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
        let msgs = [M(role: .user, text: "QZMIX what is a neap tide?"), claude]
        chats.upsert(Chat(id: id, title: "QZMIX", createdAt: now, updatedAt: now, messages: msgs))
        guard let c = chats.chats.first(where: { $0.id == id }) else { t.row("s69 small-model history: set up", false); return }
        chat.load(c)
        let m = mark()
        await ask("QZMIX and in one line?", chat: chat, lib: lib, store: store)
        let reqs = requests(since: m).filter { !$0.contains("Give this conversation a short title") }
        let carried = reqs.contains { $0.contains("QZMIX a neap tide is a small one and comes twice a month.") }
        let marked = reqs.contains { $0.contains("[#") }
        let claudeCarry = ChatSession.claudeHistory(msgs, record: nil, privateIDs: [], deletedIDs: [], ledger: CloudLedger.shared, chat: id)
        // Claude's carry is its own derivation (`carriedAnswer`, untouched): a plain mark goes back as [n] only when the chat
        // numbers that entry, else it is left out there too.
        let claudeKeeps = claudeCarry.turns.contains { $0.role == "assistant" && $0.content == ChatSession.carriedAnswer(claude, marks: nil) }
        t.row("s69 small-model history · a Claude answer with a mark no source stands behind, then his server: the server's request has no [#n] (the answer as before s68); Claude's own carry is its own derivation, unchanged",
              !reqs.isEmpty && carried && !marked && claudeKeeps,
              "\(reqs.count) request(s) · answer carried as before \(carried) · [#n] in request \(marked) · Claude's carry unchanged \(claudeKeeps)")
        chats.delete(id: id)
        chat.startNew()
    }
}
#endif
