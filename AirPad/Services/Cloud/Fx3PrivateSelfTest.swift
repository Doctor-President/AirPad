#if DEBUG
import Foundation

/// Fix-up 3 · builder "private" — part `fx3p` of `-CloudKeysSelfTest` (with `-SampleSeedDemo -EmbedCPUOnly` and the Claude
/// stand-in, `scripts/cloud/standin.py`): Sample Library entries only, never a real key.
///   1.3   an entry the chat read, marked Private then un-marked, is out of the bar until it is read again; the bar equals
///         the entries whose text the next request carries (bytes), with the old count as the control.
///   2.1   the Private notice: shown before anything is left out; a question asked before it is ANSWERED is held for the
///         choice (nothing sent, the one-answer slot free); Keep going sends with the leave-out; Start a new chat sends
///         nothing and gives the question back; an answered notice doesn't hold (control); un-mark clears it and a re-mark
///         asks again. Notice fix: an entry the leave-out finds only through inFront / citations / the ledger has its notice
///         and holds the question (control: the old test found nothing); noteToolReads adds.
///   2.2   after the leave-out the request still carries the naming rule (opening), every held entry's title, and now the
///         rule again in the held block's heading (bytes).
///   2.3   a four-turn Claude chat: what each turn sends, which requests the line sums, whether the prefix holds (bytes and
///         the stand-in's modelled cache).
///   6     one token estimate (ceiling = card); set-aside entries out of the bar; an older build's packet goes as typed.
///   10    a one-word title is "named" only when quoted whole.
extension ChatRemembersSelfTest {
    static func fx3Private(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("fx3p · pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let savedAuto = d.object(forKey: "PlanCardAuto")
        defer { d.set(savedAuto, forKey: "PlanCardAuto") }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let sample = store.sampleNodeIDs
        var picks: [(node: Node, probe: String)] = []
        for n in store.nodes where sample.contains(n.id) && !n.isMeta && !n.isPrivate && n.title.split(separator: " ").count >= 3 && picks.count < 4 {
            guard !picks.contains(where: { $0.node.title == n.title }), store.nodes.filter({ $0.title == n.title }).count == 1 else { continue }
            let text = await store.readInFullText(nodeID: n.id)
            guard text.count > 400 else { continue }
            picks.append((n, String(text.split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(50))))
        }
        guard picks.count == 4 else { t.row("fx3p · four Sample Library entries with text (needs -SampleSeedDemo)", false, "\(picks.count)"); return }
        func flat(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        func has(_ b: [String: Any], _ probe: String) -> Bool { flat(allText(b)).contains(probe) }
        func setPrivate(_ id: String, _ on: Bool) {
            guard let k = store.nodes.firstIndex(where: { $0.id == id }) else { return }
            store.nodes[k].isPrivate = on; store.registerCloudBoundary()
        }
        defer { for p in picks { setPrivate(p.node.id, false) } }
        let lib = LibrarianState(); lib.selectedScope = .nodeIDs(sample); lib.corpusAware = true
        func newChat() -> ChatSession { let c = ChatSession(); lib.bindChat(c); return c }
        func ask(_ q: String, _ chat: ChatSession) async { await lib.groundedSend(query: q, store: store, chat: chat) }
        let (a, b, c, e) = (picks[0], picks[1], picks[2], picks[3])

        // ── 1.3 · T's ruling "A": un-marked, out of the bar until read again; the bar = what the next request carries ──
        /// The entries a request carries in any form: their block or line header "[n] <title> · …" (a whole entry, a line,
        /// a held block). The typed questions name titles too, but never in that shape; a cut entry is "[n] (taken out …)".
        func carriedIDs(_ body: [String: Any], among ids: [String]) -> Set<String> {
            let text = allText(body)
            return Set(ids.filter { id in
                guard let n = store.nodes.first(where: { $0.id == id }), !n.title.isEmpty else { return false }
                return text.contains("] \(n.title) · ")
            })
        }
        do {
            let chat = newChat()
            await ask("Summarise \u{201C}\(a.node.title)\u{201D} in two lines.", chat)
            await ask("Now summarise \u{201C}\(b.node.title)\u{201D} in two lines.", chat)
            await ask("And \u{201C}\(c.node.title)\u{201D}?", chat)
            let before = ChatHoldingBar.holding(chat, store: store).entries
            setPrivate(b.node.id, true); ChatCopies.sweep(chat, store: store)
            setPrivate(b.node.id, false); ChatCopies.sweep(chat, store: store)
            let bar = ChatHoldingBar.holding(chat, store: store).entries
            AnthropicClient.debugBodies = []
            await ask("Which of them is the oldest?", chat)
            let body = bodies().first ?? [:]
            let carried = carriedIDs(body, among: before)
            // Control: the count before this fix — the cut entry counted again once un-marked (order B, s69's bytes: 8 vs 7).
            let cutNow = ChatReading.shared.record(chat.id)?.cutEntries ?? []
            let oldBar = bar.count + cutNow.intersection(before).count
            t.row("1.3 · marked Private then un-marked: the bar leaves it out, and equals the entries the next request carries (bytes: their \"[n] title ·\" headers), its text not sent",
                  before.contains(b.node.id) && Set(bar) == carried && !bar.contains(b.node.id) && !has(body, b.probe),
                  "held before \(before.count) · bar after un-mark \(bar.count) · request carries \(carried.count)")
            t.row("1.3 · control: counted as before this fix (the un-marked entry back in the bar), the bar would say \(oldBar) for \(carried.count) carried (order B)",
                  oldBar == carried.count + 1, "old count \(oldBar) · carried \(carried.count)")
            // Read again (he names it): held again, counted, carried.
            await ask("Read \u{201C}\(b.node.title)\u{201D} again in full.", chat)
            let bar2 = ChatHoldingBar.holding(chat, store: store).entries
            AnthropicClient.debugBodies = []
            await ask("Which is the longest of the three?", chat)
            let body2 = bodies().first ?? [:]
            let carried2 = carriedIDs(body2, among: Array(Set(bar2).union(before)))
            t.row("1.3 · read again: the bar counts it again, = the entries the next request carries, and that request carries its text",
                  bar2.contains(b.node.id) && Set(bar2) == carried2 && has(body2, b.probe)
                    && ChatReading.shared.record(chat.id)?.cutEntries.contains(b.node.id) == false,
                  "bar \(bar2.count) · carried \(carried2.count) · its text \(has(body2, b.probe)) · still marked cut \(ChatReading.shared.record(chat.id)?.cutEntries.contains(b.node.id) == true) · read again whole \(ChatReading.shared.record(chat.id)?.questions.last(where: { q in q.reads.contains { $0.id == b.node.id } }).map { q in q.reads.first { $0.id == b.node.id }!.whole } ?? false)")
        }

        // ── 2.1 · the Private notice (T's ruling 12-29 ~23:29: the strict rule stays; the cost first) ──
        // These rows test the wait itself: CloudKeys' "answer the notice by itself" switch is off for them.
        let savedNoticeAuto = d.object(forKey: "PrivateNoticeAuto")
        d.removeObject(forKey: "PrivateNoticeAuto")
        defer { d.set(savedNoticeAuto, forKey: "PrivateNoticeAuto") }
        func readChat() async -> ChatSession {
            let chat = newChat()
            await ask("Summarise \u{201C}\(a.node.title)\u{201D} in two lines.", chat)
            await ask("Now summarise \u{201C}\(b.node.title)\u{201D} in two lines.", chat)
            return chat
        }
        /// The held question's resend runs as a new Ask (`startAsk`): wait until that turn is over.
        func waitAnswered(_ chat: ChatSession, after count: Int, secs: Double = 90) async {
            let t0 = Date()
            while Date().timeIntervalSince(t0) < secs {
                try? await Task.sleep(for: .milliseconds(200))
                if chat.messages.count > count, chat.messages.last?.role == .assistant, !chat.isStreaming, chat.runningTurnChat == nil { break }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        /// The slot is free: no turn runs, and a turn could start in this chat now (another chat would not be refused).
        func slotFree(_ chat: ChatSession) -> Bool { chat.runningTurnChat == nil && !chat.runningMainTurn && chat.canStartTurnNow(newChat: true) }
        do {
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let state = ChatReading.shared.record(chat.id)?.notices?[a.node.id]
            let cost = ChatCopies.leaveOut(chat, entry: a.node.id)
            let text = ChatCopies.privateNoticeText(left: cost.left, total: cost.total)
            t.row("2.1 · marked Private: the notice is pending for that entry and says what Claude stops seeing (\(cost.left) of \(cost.total) messages) before anything is left out",
                  state == "pending" && ChatCopies.pending(chat, store: store).map(\.id) == [a.node.id] && cost.left > 0
                    && ChatCopies.unansweredLeaveOut(chat, store: store) == [a.node.id] && text.contains("Claude won't see"),
                  "state \(state ?? "nil") · \(text)")
            // A question before the notice is answered: held on the chat; nothing is sent; the turn is over at once.
            AnthropicClient.debugBodies = []
            let before = chat.messages.count
            let q = "What else do they have in common?"
            await ask(q, chat)
            let sentWhileWaiting = AnthropicClient.debugBodies.count
            t.row("2.1 · a question asked before the notice is answered is held for the choice: no request, no question added",
                  chat.questionWaitsForNotice && chat.heldForNotice?.question == q && chat.heldForNotice?.entries == [a.node.id]
                    && sentWhileWaiting == 0 && chat.messages.count == before,
                  "held \(chat.questionWaitsForNotice) · requests \(sentWhileWaiting)")
            t.row("2.1 · and it doesn't hold the one-answer slot while it waits (no \"Still answering in …\" for another chat)",
                  slotFree(chat), "running \(chat.runningTurnChat?.uuidString.prefix(8) ?? "none") · main \(chat.runningMainTurn)")
            t.row("2.1 · nothing relies on the notice having been on screen: an old \"shown\" state still holds a question",
                  { ChatReading.shared.setNotice(chat: chat.id, entry: a.node.id, state: "shown")
                    let held = ChatCopies.unansweredLeaveOut(chat, store: store) == [a.node.id]
                    ChatReading.shared.setNotice(chat: chat.id, entry: a.node.id, state: "pending")
                    return held }())
            ChatCopies.choose(chat, entry: a.node.id, remove: false)   // the Keep going button
            chat.answerPrivateNotice(.keepGoing)
            await waitAnswered(chat, after: before)
            let sent = bodies()
            let answer = chat.messages.last { $0.role == .assistant }
            let info = answer.flatMap { CloudLedger.shared.answer($0.id) }
            t.row("2.1 · Keep going: the question goes, with the leave-out the notice named (the earlier messages out, no word of the entry)",
                  !sent.isEmpty && (info?.droppedHistoryTurns ?? 0) > 0 && sent.allSatisfy { !has($0, a.probe) && !allText($0).contains(a.node.title) }
                    && ChatReading.shared.record(chat.id)?.notices?[a.node.id] == "kept" && !chat.questionWaitsForNotice
                    && chat.messages.contains { $0.role == .user && $0.text == q },
                  "\(sent.count) request(s) · left out \(info?.droppedHistoryTurns ?? -1) messages")
            // ── 2.2 · after the leave-out: the naming rule and every held entry's title in the bytes ──
            if let first = sent.first {
                let system = ((first["system"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
                let users = userTexts(first)
                let held = users.first { $0.hasPrefix("ENTRIES THIS CHAT HOLDS") } ?? ""
                t.row("2.2 · after the leave-out the request carries the opening's naming rule and the held entry under its title (\"[n] title · held by this chat\")",
                      system.contains("name it by its title and put its number after the title") && held.contains("] \(b.node.title) · held by this chat"),
                      "held block \(held.isEmpty ? "absent" : "present") · rule in opening \(system.contains("name it by its title"))")
                t.row("2.2 · and the held block's heading says the rule where the entries are (fix-up 3): \"name it by its title with its number after\"",
                      held.hasPrefix(ChatSession.heldAgainHeading) && ChatSession.heldAgainHeading.contains("name it by its title"))
                t.info("2.2 · leave-out request: \(users.count) user message(s); first starts \"\(String(users.first?.prefix(140) ?? ""))\"")
            }
            // Un-mark: the notice clears; marked again: it asks again (T's A6b).
            setPrivate(a.node.id, false); ChatCopies.sweep(chat, store: store)
            let cleared = ChatReading.shared.record(chat.id)?.notices?[a.node.id]
            let pendAfterUnmark = ChatCopies.pending(chat, store: store)
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let again = ChatReading.shared.record(chat.id)?.notices?[a.node.id]
            t.row("2.1 · un-marked: the notice goes; marked Private again: it asks again (before: \"kept\" stayed and the re-mark showed nothing)",
                  cleared == "cleared" && pendAfterUnmark.isEmpty && again == "pending" && ChatCopies.pending(chat, store: store).map(\.id) == [a.node.id],
                  "after un-mark \(cleared ?? "nil") · after re-mark \(again ?? "nil")")
            setPrivate(a.node.id, false)
        }
        do {
            // Control: a notice already answered (Keep going) doesn't hold the question.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            ChatCopies.choose(chat, entry: a.node.id, remove: false)
            AnthropicClient.debugBodies = []
            await ask("What else do they have in common?", chat)
            t.row("2.1 · control: the notice already answered (Keep going) — the question goes at once, with the leave-out",
                  !chat.questionWaitsForNotice && !bodies().isEmpty, "held \(chat.questionWaitsForNotice) · requests \(bodies().count)")
            setPrivate(a.node.id, false)
        }
        do {
            // Start a new chat while a question waits: nothing sent; the question goes back to the field.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            AnthropicClient.debugBodies = []
            lib.inputText = ""
            let q = "Anything they disagree on?"
            await ask(q, chat)
            let waited = chat.questionWaitsForNotice
            let oldID = chat.id
            chat.startNew()   // the notice's Start a new chat (leaving the chat does the same)
            try? await Task.sleep(for: .milliseconds(300))
            t.row("2.1 · Start a new chat while a question waits: nothing is sent, a new chat opens, the question is back in the field",
                  waited && AnthropicClient.debugBodies.isEmpty && chat.id != oldID && lib.inputText == q && !chat.questionWaitsForNotice,
                  "waited \(waited) · requests \(AnthropicClient.debugBodies.count) · field \"\(lib.inputText)\"")
            lib.inputText = ""
            setPrivate(a.node.id, false)
        }
        // ── 2.1 · notice fix: T's A6 — an entry the leave-out finds but the record's reads don't (one test, two uses) ──
        // The chat's record loses the entry from its reads and tool reads (as a second write could), keeping `inFront` and
        // the first answer's citation (E1); then only the answers' citations and the ledger (E2). Control: the notice's
        // test before this fix (the record's reads and tool reads) finds nothing while the leave-out leaves messages out.
        for variant in ["E1 inFront + citation", "E2 citation + ledger only"] {
            let chat = await readChat()
            guard var r = ChatReading.shared.record(chat.id) else { t.row("2.1 · \(variant): a record", false); continue }
            for i in r.questions.indices {
                r.questions[i].reads.removeAll { $0.id == a.node.id }
                if r.questions[i].toolReads != nil { r.questions[i].toolReads!.removeAll { $0.id == a.node.id } }
                if variant.hasPrefix("E2") { r.questions[i].inFront?.removeAll { $0 == a.node.id } }
            }
            ChatReading.shared.debugReplace(Array(ChatReading.shared.records.values.filter { $0.id != r.id }) + [r])
            let cites = chat.messages.contains { m in m.role == .assistant && (m.citations ?? []).contains { $0.nodeID == a.node.id } }
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let rec = ChatReading.shared.record(chat.id)!
            let oldTest = rec.questions.contains { q in (q.reads + (q.toolReads ?? [])).contains { $0.id == a.node.id } }
            let leaves = ChatSession.claudePrivateExchanges(chat.messages.filter { $0.role != .activity }, record: rec,
                                                            privateIDs: [a.node.id], ledger: CloudLedger.shared).count
            let via = ChatCopies.privateTouch(rec, messages: chat.messages, nodes: Dictionary(store.nodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })).entries[a.node.id] ?? []
            t.row("2.1 · \(variant): control — the notice's old test (reads, tool reads) finds nothing while the leave-out leaves \(leaves) message(s) out (T's A6)",
                  !oldTest && leaves > 0, "old test \(oldTest) · leave-out \(leaves) · first answer cites it \(cites)")
            t.row("2.1 · \(variant): the notice is pending for it, found by the leave-out's own test (\(via.sorted().joined(separator: "+")))",
                  rec.notices?[a.node.id] == "pending" && ChatCopies.pending(chat, store: store).map(\.id) == [a.node.id]
                    && ChatCopies.unansweredLeaveOut(chat, store: store) == [a.node.id] && !via.isEmpty,
                  "state \(rec.notices?[a.node.id] ?? "nil")")
            AnthropicClient.debugBodies = []
            let before = chat.messages.count
            await ask("What else do they have in common?", chat)
            t.row("2.1 · \(variant): a question waits for the choice; nothing sent",
                  chat.questionWaitsForNotice && AnthropicClient.debugBodies.isEmpty && chat.messages.count == before && slotFree(chat),
                  "held \(chat.questionWaitsForNotice) · requests \(AnthropicClient.debugBodies.count)")
            chat.answerPrivateNotice(.cancel)
            setPrivate(a.node.id, false)
        }
        do {
            // noteToolReads adds (a second write for the same question kept only what it could number: it replaced).
            let cid = UUID(), qid = UUID()
            func rd(_ id: String, _ n: Int) -> ChatReadingRecord.Read { .init(id: id, whole: true, n: n, at: 0, mod: nil) }
            ChatReading.shared.noteToolReads(chat: cid, question: qid, reads: [rd(a.node.id, 1), rd(b.node.id, 2)])
            ChatReading.shared.noteToolReads(chat: cid, question: qid, reads: [rd(b.node.id, 5)])
            let tr = ChatReading.shared.record(cid)?.question(qid)?.toolReads ?? []
            t.row("2.1 · noteToolReads adds instead of replacing (a later write with fewer reads keeps the first's; a repeated read is updated)",
                  Set(tr.map(\.id)) == [a.node.id, b.node.id] && tr.first { $0.id == b.node.id }?.n == 5, "\(tr.map { "\($0.id.prefix(4)):\($0.n ?? -1)" })")
            ChatReading.shared.removeChat(cid)
        }

        // ── Review fixes fx3 #3–#6 (each row's control: `Fx3ReviewOld`, the code before the fix) ──
        func oldCode<T>(_ body: () async -> T) async -> T {
            d.set(true, forKey: "Fx3ReviewOld"); defer { d.removeObject(forKey: "Fx3ReviewOld") }
            return await body()
        }
        do {
            // #3 · ↻ on Claude, then the re-send is held by the notice, then given back (what Start a new chat and leaving the
            // chat do first): the exchange is back as it was, nothing sent. The same for "Read it in full"'s re-ask.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let beforeIDs = chat.messages.map(\.id)
            let lastQ = chat.messages.last { $0.role == .user }?.text ?? ""
            AnthropicClient.debugBodies = []; lib.inputText = ""
            await chat.regenerateLast()
            let held = chat.questionWaitsForNotice, shrank = chat.messages.count < beforeIDs.count
            chat.answerPrivateNotice(.cancel)
            t.row("fx3 #3 · ↻ held by the notice, then given back: the question and its answer are back as they were, nothing sent, the field untouched",
                  held && shrank && AnthropicClient.debugBodies.isEmpty && chat.messages.map(\.id) == beforeIDs && lib.inputText.isEmpty,
                  "held \(held) · taken out while held \(shrank) · rows \(chat.messages.count)/\(beforeIDs.count) · requests \(AnthropicClient.debugBodies.count)")
            chat.prepareForReask()   // "Read it in full" (acceptReadInFullOffer): the re-ask takes the exchange out, then sends
            await ask(lastQ, chat)
            let held2 = chat.questionWaitsForNotice
            chat.answerPrivateNotice(.cancel); chat.clearReaskRemoved()
            t.row("fx3 #3 · \"Read it in full\"'s re-ask held, then given back: the exchange is back as it was, nothing sent",
                  held2 && AnthropicClient.debugBodies.isEmpty && chat.messages.map(\.id) == beforeIDs && lib.inputText.isEmpty,
                  "held \(held2) · rows \(chat.messages.count)/\(beforeIDs.count)")
            let (heldOld, rowsOld, fieldOld) = await oldCode { () async -> (Bool, Int, String) in
                await chat.regenerateLast()
                let h = chat.questionWaitsForNotice
                chat.answerPrivateNotice(.cancel)
                return (h, chat.messages.count, lib.inputText)
            }
            t.row("fx3 #3 · control (the code before): the same ↻ held then given back loses the answer (the question goes to the field)",
                  heldOld && rowsOld < beforeIDs.count && fieldOld == lastQ, "rows \(rowsOld)/\(beforeIDs.count) · field \"\(fieldOld.prefix(40))\"")
            lib.inputText = ""
            setPrivate(a.node.id, false)
        }
        do {
            // #3 · Keep going after a held ↻: it goes once and replaces the answer (one question, a new answer).
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let beforeIDs = chat.messages.map(\.id), lastQ = chat.messages.last { $0.role == .user }?.text ?? ""
            let oldAnswer = chat.messages.last { $0.role == .assistant }?.id
            AnthropicClient.debugBodies = []
            await chat.regenerateLast()
            let held = chat.questionWaitsForNotice, afterRemoval = chat.messages.count
            ChatCopies.choose(chat, entry: a.node.id, remove: false)
            chat.answerPrivateNotice(.keepGoing)
            await waitAnswered(chat, after: afterRemoval)
            let asked = chat.messages.filter { $0.role == .user && $0.text == lastQ }.count
            t.row("fx3 #3 · Keep going after a held ↻: sent, the question once, its answer replaced",
                  held && !bodies().isEmpty && asked == 1 && chat.messages.last?.role == .assistant && chat.messages.last?.id != oldAnswer
                    && !chat.messages.contains { $0.id == oldAnswer },
                  "held \(held) · requests \(bodies().count) · the question ×\(asked)")
            setPrivate(a.node.id, false)
        }
        do {
            // #4 · Keep going while a turn runs: the re-send is refused; the question stays held (nothing sent), and goes once
            // when Keep going is tapped again after that turn. Control: the code before cleared the hold and lost the question.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            AnthropicClient.debugBodies = []
            let before = chat.messages.count
            let q = "QZ4 What links the two of them?"
            await ask(q, chat)
            let lostOld = await oldCode { () async -> Bool in
                chat.runningMainTurn = true
                chat.answerPrivateNotice(.keepGoing)
                chat.runningMainTurn = false
                return !chat.questionWaitsForNotice && AnthropicClient.debugBodies.isEmpty && !chat.messages.contains { $0.text == q }
            }
            t.row("fx3 #4 · control (the code before): Keep going while a turn runs — the hold is gone, nothing sent, the question lost", lostOld)
            await ask(q, chat)
            let held = chat.questionWaitsForNotice
            ChatCopies.choose(chat, entry: a.node.id, remove: false)
            chat.runningMainTurn = true   // another turn runs meanwhile
            chat.answerPrivateNotice(.keepGoing)
            try? await Task.sleep(for: .milliseconds(400))
            let stillHeld = chat.questionWaitsForNotice && chat.heldForNotice?.question == q, sentWhile = AnthropicClient.debugBodies.count
            chat.runningMainTurn = false
            chat.answerPrivateNotice(.keepGoing)   // the card's Keep going, once that turn is over
            await waitAnswered(chat, after: before)
            let asked = chat.messages.filter { $0.role == .user && $0.text == q }.count
            t.row("fx3 #4 · Keep going while a turn runs: still held, nothing sent; tapped again after it: sent once",
                  held && stillHeld && sentWhile == 0 && asked == 1 && !chat.questionWaitsForNotice && !bodies().isEmpty,
                  "held \(held) · still held \(stillHeld) · requests while running \(sentWhile) · the question ×\(asked)")
            setPrivate(a.node.id, false)
        }
        do {
            // #4 · given back while words are typed: they stay, the question follows on a new line (control: it was dropped).
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            AnthropicClient.debugBodies = []
            let q = "QZ4 Anything else they share?"
            lib.inputText = "QZ typed words"
            await ask(q, chat)
            let held = chat.questionWaitsForNotice
            chat.answerPrivateNotice(.cancel)
            let field = lib.inputText
            lib.inputText = "QZ typed words"
            let fieldOld = await oldCode { () async -> String in
                await ask(q, chat); chat.answerPrivateNotice(.cancel); return lib.inputText
            }
            t.row("fx3 #4 · given back while words are typed: the words stay and the question follows on a new line, nothing sent",
                  held && field == "QZ typed words\n" + q && AnthropicClient.debugBodies.isEmpty, "field \"\(field)\"")
            t.row("fx3 #4 · control (the code before): the question was dropped", fieldOld == "QZ typed words", "field \"\(fieldOld)\"")
            lib.inputText = ""
            setPrivate(a.node.id, false)
        }
        do {
            // #5 · a read keeps the time it was read: a later write (the walk-away delivery) doesn't move it after a cut.
            func cutCase(old: Bool) async -> (at: Double, n: Int, stillCut: Bool) {
                let cid = UUID(), qid = UUID(), x = c.node.id
                let run = { () async -> (Double, Int, Bool) in
                    ChatReading.shared.noteToolReads(chat: cid, question: qid, reads: [.init(id: x, whole: true, n: 1, at: 100, mod: nil)])
                    ChatReading.shared.drop(chat: cid, key: ChatReadingRecord.cutPrefix + x + ":200.000")
                    ChatReading.shared.noteToolReads(chat: cid, question: qid, reads: [.init(id: x, whole: true, n: 3, at: 300, mod: nil)])
                    let r = ChatReading.shared.record(cid)
                    let tr = r?.question(qid)?.toolReads?.first { $0.id == x }
                    return (tr?.at ?? -1, tr?.n ?? -1, r?.cutEntries.contains(x) == true)
                }
                let out = old ? await oldCode(run) : await run()
                ChatReading.shared.removeChat(cid)
                return out
            }
            let new = await cutCase(old: false), was = await cutCase(old: true)
            t.row("fx3 #5 · a second write of a read keeps its number's update but never a later time: read before the cut, still cut",
                  new.at == 100 && new.n == 3 && new.stillCut, "at \(new.at) · n \(new.n) · cut \(new.stillCut)")
            t.row("fx3 #5 · control (the code before): the later write's time made it look read again after the cut", was.at == 300 && !was.stillCut,
                  "at \(was.at) · cut \(was.stillCut)")
            // The walk-away delivery: an answer read before a cut and delivered after it.
            func deliverCase(old: Bool) async -> (cut: Bool, at: Double) {
                let s = ChatSession(), qid = UUID(), x = c.node.id
                var am = ChatSession.Message(role: .assistant, text: "QZ5 partial", isPartial: true)
                am.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet", library: true)
                s.replaceMessagesForCopies([ChatSession.Message(id: qid, role: .user, text: "QZ5 what does it say?"), am])
                let asked = Date().timeIntervalSince1970 - 60   // the turn read it a minute ago, before the cut
                ChatReading.shared.noteQuestion(chat: s.id, question: qid, reads: [.init(id: b.node.id, whole: false, n: 1, at: asked, mod: nil)], pictures: [], files: [])
                ChatReading.shared.drop(chat: s.id, key: ChatReadingRecord.cutPrefix + x + ":" + String(format: "%.3f", asked + 30))
                let deliver = { () async -> Void in
                    _ = s.walkAwayDeliver(messageID: am.id, text: "QZ5 It lists the heights.[2]", usage: nil, model: "claude-sonnet-5-5",
                                          candidates: [.init(index: 2, nodeID: x, title: c.node.title, snippet: "")],
                                          reads: [CloudReadEntry(nodeID: x, title: c.node.title)])
                }
                if old { await oldCode(deliver) } else { await deliver() }
                let r = ChatReading.shared.record(s.id)
                let out = (r?.cutEntries.contains(x) == true, r?.question(qid)?.toolReads?.first { $0.id == x }?.at ?? -1)
                ChatReading.shared.removeChat(s.id)
                return out
            }
            let dNew = await deliverCase(old: false), dOld = await deliverCase(old: true)
            t.row("fx3 #5 · delivered after a cut, read before it: the entry stays out of the bar (still cut), its read time the turn's",
                  dNew.cut && dNew.at > 0 && dNew.at < Date().timeIntervalSince1970 - 50, "cut \(dNew.cut) · read \(Int(Date().timeIntervalSince1970 - dNew.at)) s ago")
            t.row("fx3 #5 · control (the code before): stamped at delivery, it came back into the bar", !dOld.cut, "cut \(dOld.cut)")
        }
        do {
            // #6 · the saved-chats sweep waits for the library; an empty entry list never clears an answered notice.
            let chats = ChatStore(); await chats.loadIfNeeded()
            let cid = UUID(), qid = UUID(), now = Date()
            chats.upsert(Chat(id: cid, title: "QZ6 chat", createdAt: now, updatedAt: now,
                              messages: [ChatSession.Message(id: qid, role: .user, text: "QZ6 q"), ChatSession.Message(role: .assistant, text: "QZ6 a")]))
            func kept() -> String? { ChatReading.shared.record(cid)?.notices?[a.node.id] }
            func reset() {
                ChatReading.shared.noteReads(chat: cid, question: qid, reads: [.init(id: a.node.id, whole: true, n: 1, at: 1, mod: nil)])
                ChatReading.shared.setNotice(chat: cid, entry: a.node.id, state: "kept")
            }
            // Not Private now: a sweep that runs clears the notice (the case a not-yet-loaded library looks like).
            reset()
            store.debugSetLibraryOpening(true)
            let sweep = Task { await ChatCopies.sweepAll(chats, store: store, except: nil) }
            try? await Task.sleep(for: .milliseconds(700))
            let whileOpening = kept()
            store.debugSetLibraryOpening(false)
            await sweep.value
            let afterOpen = kept()
            t.row("fx3 #6 · the saved-chats sweep waits while the library opens (the answered notice untouched), then runs once it has",
                  whileOpening == "kept" && afterOpen == "cleared", "while opening \(whileOpening ?? "nil") · after \(afterOpen ?? "nil")")
            reset()
            store.debugSetLibraryOpening(true)
            let oldWhile = await oldCode { () async -> String? in await ChatCopies.sweepAll(chats, store: store, except: nil); return kept() }
            store.debugSetLibraryOpening(false)
            t.row("fx3 #6 · control (the code before): it ran while the library was opening and reset the notice", oldWhile == "cleared", "\(oldWhile ?? "nil")")
            reset()
            let r = ChatReading.shared.record(cid)!
            ChatCopies.noteNotices(cid, record: r, gone: [:], clearing: ChatCopies.canClear(store, [:]))
            let emptyNew = kept()
            reset()
            let emptyOld = await oldCode { () async -> String? in
                ChatCopies.noteNotices(cid, record: ChatReading.shared.record(cid)!, gone: [:], clearing: ChatCopies.canClear(store, [:])); return kept()
            }
            t.row("fx3 #6 · an empty entry list never clears an answered notice (control: the code before cleared it)",
                  emptyNew == "kept" && emptyOld == "cleared", "new \(emptyNew ?? "nil") · before \(emptyOld ?? "nil")")
            chats.delete(id: cid); ChatReading.shared.removeChat(cid)
        }

        // ── Review round 2 (R2-3…R2-5; each control: `Fx3Review2Old`, the code of ecf90719) ──
        func code2<T>(_ body: () async -> T) async -> T {
            d.set(true, forKey: "Fx3Review2Old"); defer { d.removeObject(forKey: "Fx3Review2Old") }
            return await body()
        }
        func modelTexts(_ ms: [ChatSession.Message]) -> String { flat(ms.compactMap(\.modelText).joined(separator: " ")) }
        for old in [false, true] {
            // R2-3 · an entry marked Private while a ↻ waits: the exchange put back on give-back is cut before it is saved.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let carriedB = modelTexts(chat.messages).contains(b.probe)
            AnthropicClient.debugBodies = []
            let run3 = { () async -> (Bool, Bool, Int) in
                await chat.regenerateLast()
                let held = chat.questionWaitsForNotice
                setPrivate(b.node.id, true)   // marked while the question waits (the exchange is out of the chat)
                chat.answerPrivateNotice(.cancel)
                return (held, modelTexts(chat.messages).contains(b.probe), chat.messages.count)
            }
            let restored = old ? await code2(run3) : await run3()
            if old {
                t.row("R2-3 · control (ecf90719): the put-back exchange still carries the just-marked entry's text in its saved packet",
                      restored.0 && restored.1, "held \(restored.0) · its text in the packets \(restored.1)")
            } else {
                t.row("R2-3 · marked Private while a ↻ waits, then given back: the exchange is back and cut (its text in no saved packet; it was there before)",
                      carriedB && restored.0 && !restored.1 && restored.2 == 4 && AnthropicClient.debugBodies.isEmpty,
                      "before: its text in the packets \(carriedB) · held \(restored.0) · after: \(restored.1) · rows \(restored.2)")
            }
            setPrivate(b.node.id, false); setPrivate(a.node.id, false)
        }
        for old in [false, true] {
            // R2-4 · ↻, then the chat is left before the re-ask reaches the notice: the exchange goes back into its own saved chat.
            let chats = ChatStore(); await chats.loadIfNeeded()
            let chat = newChat(); chat.store = chats
            await ask("Summarise \u{201C}\(a.node.title)\u{201D} in two lines.", chat)
            await ask("Now summarise \u{201C}\(b.node.title)\u{201D} in two lines.", chat)
            chat.flush()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            let aID = chat.id, beforeIDs = chat.messages.map(\.id)
            AnthropicClient.debugBodies = []
            d.set(1.5, forKey: "WalkAwayProbePrepDelay")
            let run4 = { () async -> ([UUID], Bool) in
                let turn = Task { await chat.regenerateLast() }
                try? await Task.sleep(for: .milliseconds(500))
                chat.startNew()   // left while the re-ask still prepares
                await turn.value
                try? await Task.sleep(for: .milliseconds(600))
                return (chats.chats.first { $0.id == aID }?.messages.map(\.id) ?? [], ChatAnswerWaiting.shared.has(aID))
            }
            let (saved, marked) = old ? await code2(run4) : await run4()
            let sentR24 = AnthropicClient.debugBodies.count   // (before the round-3 row below asks its own questions)
            if !old {   // round 3 (E) — the answer put back is not a new one (control: the code before marked the row)
                d.set(true, forKey: "Fx3Review3Old")
                let markedOld = await { () async -> Bool in
                    let chats2 = ChatStore(); await chats2.loadIfNeeded()
                    let c2 = newChat(); c2.store = chats2
                    setPrivate(a.node.id, false)
                    await ask("Summarise \u{201C}\(a.node.title)\u{201D} in two lines.", c2)
                    await ask("Now summarise \u{201C}\(b.node.title)\u{201D} in two lines.", c2)
                    c2.flush(); setPrivate(a.node.id, true); ChatCopies.sweep(c2, store: store)
                    let id2 = c2.id
                    let turn = Task { await c2.regenerateLast() }
                    try? await Task.sleep(for: .milliseconds(500))
                    c2.startNew(); await turn.value
                    try? await Task.sleep(for: .milliseconds(600))
                    let m = ChatAnswerWaiting.shared.has(id2)
                    chats2.delete(id: id2); ChatReading.shared.removeChat(id2)
                    return m
                }()
                d.removeObject(forKey: "Fx3Review3Old")
                t.row("round 3 (E) · the exchange put back in a left chat is not marked \"New answer\" (control: the code before marked it)",
                      !marked && markedOld, "marked \(marked) · before \(markedOld)")
            }
            d.removeObject(forKey: "WalkAwayProbePrepDelay")
            if old {
                t.row("R2-4 · control (ecf90719): the left chat lost the exchange the ↻ took out", saved.count < beforeIDs.count,
                      "saved rows \(saved.count)/\(beforeIDs.count)")
            } else {
                t.row("R2-4 · ↻ then the chat left before the notice check: its saved chat has the exchange back, nothing sent, no question waiting",
                      saved == beforeIDs && sentR24 == 0 && !chat.questionWaitsForNotice,
                      "saved rows \(saved.count)/\(beforeIDs.count) · requests \(sentR24)")
            }
            chats.delete(id: aID); ChatReading.shared.removeChat(aID)
            setPrivate(a.node.id, false)
        }
        do {
            // R2-5 · ↻'s "without the library" choice goes with the held question: dropped on give-back, kept for Keep going.
            let chat = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat, store: store)
            chat.pendingWithoutLibrary = true   // as ↻ of a question sent with "Ask without them" sets it
            await ask("QZ5 Which came first?", chat)
            let held = chat.questionWaitsForNotice
            chat.answerPrivateNotice(.cancel)
            let afterGiveBack = chat.pendingWithoutLibrary
            chat.pendingWithoutLibrary = true
            await ask("QZ5 Which came first?", chat)
            ChatCopies.choose(chat, entry: a.node.id, remove: false)
            let before = chat.messages.count
            chat.answerPrivateNotice(.keepGoing)
            let forResend = chat.pendingWithoutLibrary
            await waitAnswered(chat, after: before)
            t.row("R2-5 · ↻'s \"without the library\" choice: dropped when the held question is given back, kept for its Keep going re-send",
                  held && !afterGiveBack && forResend && !chat.pendingWithoutLibrary, "after give-back \(afterGiveBack) · for the re-send \(forResend)")
            setPrivate(a.node.id, false)
            let chat2 = await readChat()
            setPrivate(a.node.id, true); ChatCopies.sweep(chat2, store: store)
            let oldLeft = await code2 { () async -> Bool in
                chat2.pendingWithoutLibrary = true
                await ask("QZ5 Which came first?", chat2)
                chat2.answerPrivateNotice(.cancel)
                return chat2.pendingWithoutLibrary
            }
            t.row("R2-5 · control (ecf90719): given back, the choice stayed set for the next question", oldLeft)
            chat2.pendingWithoutLibrary = false
            setPrivate(a.node.id, false)
        }

        // ── 2.3 · a four-turn Claude chat: requests, the line's sums, the prefix ──
        do {
            let chat = newChat()
            let qs = ["Check my library for horror films. What do my entries say about them?",
                      "Summarise \u{201C}\(c.node.title)\u{201D} in two lines.",
                      "Which of these would you start with?",
                      "Check my library for coffee."]
            var turnBodies: [[[String: Any]]] = []
            var lines: [String] = []
            var sums = true
            for (i, q) in qs.enumerated() {
                AnthropicClient.debugBodies = []
                await ask(q, chat)
                let bs = bodies()
                turnBodies.append(bs)
                guard let ans = chat.messages.last(where: { $0.role == .assistant }), let info = CloudLedger.shared.answer(ans.id) else { lines.append("turn \(i + 1): no answer"); continue }
                let u = info.usage
                lines.append("turn \(i + 1): \(bs.count) request(s) · in \(u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens) (cache read \(u.cacheReadTokens), write \(u.cacheWriteTokens), new \(u.inputTokens)) · out \(u.outputTokens)")
                if bs.count > 1 && u.outputTokens < bs.count { sums = false }
            }
            for l in lines { t.info("2.3 · \(l)") }
            func strip(_ v: Any) -> Any {
                if let dct = v as? [String: Any] { return dct.filter { $0.key != "cache_control" }.mapValues(strip) }
                if let arr = v as? [Any] { return arr.map(strip) }
                return v
            }
            func canon(_ v: Any) -> String {
                (try? JSONSerialization.data(withJSONObject: strip(v), options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            let all = turnBodies.flatMap { $0 }
            let tools = Set(all.map { canon($0["tools"] ?? []) }), system = Set(all.map { canon($0["system"] ?? []) })
            t.row("2.3 · tools and opening are byte-identical on every request of the four turns (the cached front never moves)",
                  tools.count == 1 && system.count == 1, "\(all.count) requests · \(tools.count) tool list(s) · \(system.count) opening(s)")
            // Each turn's first request starts with the previous turn's carried conversation, byte for byte, up to its question.
            var prefixOK = true
            var prefixLines: [String] = []
            for i in 1..<turnBodies.count {
                guard let prevFirst = turnBodies[i - 1].first, let first = turnBodies[i].first,
                      let pm = prevFirst["messages"] as? [Any], let m = first["messages"] as? [Any] else { prefixOK = false; continue }
                let same = zip(pm, m).prefix { canon($0) == canon($1) }.count
                prefixLines.append("turn \(i + 1) repeats \(same) of turn \(i)'s first-request messages (\(pm.count))")
                if same != pm.count { prefixOK = false }
            }
            for l in prefixLines { t.info("2.3 · \(l)") }
            t.row("2.3 · each turn's first request repeats the previous turn's first request message for message (its question as sent), then adds the answer and the new question",
                  prefixOK, prefixLines.joined(separator: "; "))
            let ans = chat.messages.filter { $0.role == .assistant }
            let cachedLater = ans.dropFirst().compactMap { CloudLedger.shared.answer($0.id)?.usage.cacheReadTokens }
            t.row("2.3 · on the stand-in's model of Anthropic's cache (prefix, marks, 20-block lookback, 5 minutes) turns 2–4 each report a cache read",
                  cachedLater.count == 3 && cachedLater.allSatisfy { $0 > 0 }, "cache read on turns 2–4: \(cachedLater)")
            t.row("2.3 · the line sums every request of a turn (a turn of n requests reports at least n outputs)", sums)
        }

        // ── 6 · one token estimate; set-aside out of the bar; an older build's packet goes as typed ──
        do {
            let chat = newChat()
            await ask("Summarise \u{201C}\(a.node.title)\u{201D} in two lines.", chat)
            await ask("Now summarise \u{201C}\(e.node.title)\u{201D} in two lines.", chat)
            await ask("Thanks.", chat)
            let rec = ChatReading.shared.record(chat.id)
            let line: (UUID) -> [ChatReadingRecord.AsideLine]? = { _ in [.init(id: a.node.id, n: 1, title: "t", summary: "s")] }
            func carry(_ ceiling: Int) -> ChatSession.ClaudeCarry {
                ChatSession.claudeHistory(chat.messages, record: rec, privateIDs: [], deletedIDs: [], ledger: CloudLedger.shared, snapshot: line, ceilingTokens: ceiling)
            }
            let chars = carry(10_000_000).turns.reduce(0) { $0 + $1.content.count }
            let between = Int(Double(chars) / 3.75)   // over chars ÷ 4, under chars ÷ 3.5
            let atBetween = carry(between)
            let roomy = carry(Int(Double(chars) / 3.3))
            t.row("6 · the ceiling counts with the card's estimate (characters ÷ 3.5): a chat between ÷ 4 and ÷ 3.5 of the ceiling is over it now; control: under ÷ 3.5 it isn't",
                  !atBetween.newlySetAside.isEmpty && roomy.newlySetAside.isEmpty && CostEstimate.tokens(chars: chars) == Int((Double(chars) / CostEstimate.charsPerToken).rounded(.up)),
                  "\(chars) characters · ceiling \(between) · set aside \(atBetween.newlySetAside.count) · at \(Int(Double(chars) / 3.3)): \(roomy.newlySetAside.count)")
            let held = ChatHoldingBar.holding(chat, store: store).entries
            if let q1 = chat.messages.first(where: { $0.role == .user }) {
                ChatReading.shared.setAside(chat: chat.id, ids: [ChatSession.claudeAsidePrefix + q1.id.uuidString])
                let after = ChatHoldingBar.holding(chat, store: store).entries
                t.row("6 · an entry set aside (kept as one line) is out of the bar; the one still held whole stays (control)",
                      held.contains(a.node.id) && !after.contains(a.node.id) && after.contains(e.node.id), "held \(held.count) → \(after.count)")
                ChatReading.shared.setAside(chat: chat.id, ids: [])
            }
        }
        do {
            // An older build's packet: the ledger's ids, adopted with no numbers.
            let qid = UUID(), aid = UUID()
            let packet = "ENTRIES READ IN FULL\n[1] \(a.node.title) · your note · 3 Mar 2026\n\(a.probe) and the rest of it\n\nQuestion: What does it say?"
            let q1 = ChatSession.Message(id: qid, role: .user, text: "What does it say?", modelText: packet)
            let a1 = ChatSession.Message(id: aid, role: .assistant, text: "It says [1] something.")
            let q2 = ChatSession.Message(role: .user, text: "And then?")
            func record(adopted: Bool) -> ChatReadingRecord {
                var r = ChatReadingRecord(id: UUID().uuidString)
                var q = ChatReadingRecord.Question(id: qid.uuidString)
                q.reads = [.init(id: a.node.id, whole: !adopted, n: adopted ? nil : 1, at: 0, mod: nil)]
                q.answer = aid.uuidString
                q.updated = adopted ? ChatReading.adoptedStamp : 1
                r.questions = [q]
                return r
            }
            let none = CloudLedgerSnapshot(packets: [qid.uuidString: [a.node.id]], answerReads: [:])
            let old = ChatSession.claudeHistory([q1, a1, q2], record: record(adopted: true), privateIDs: [], deletedIDs: [], ledger: none)
            let noRecord = ChatSession.claudeHistory([q1, a1, q2], record: nil, privateIDs: [], deletedIDs: [], ledger: none)
            let today = ChatSession.claudeHistory([q1, a1, q2], record: record(adopted: false), privateIDs: [], deletedIDs: [], ledger: none)
            t.row("6 · an earlier build's packet (ledger ids only, or adopted with no numbers) goes as typed, said as from an older version; control: today's numbered packet goes whole",
                  old.turns.first?.content == "What does it say?" && old.olderVersion == 1 && noRecord.turns.first?.content == "What does it say?"
                    && today.turns.first?.content == packet,
                  "adopted → \(old.turns.first?.content.count ?? 0) chars · no record → \(noRecord.turns.first?.content.count ?? 0) · today → \(today.turns.first?.content.count ?? 0)")
        }

        // ── the one predicate for item 1.10 (amend 12-29a §2): a Private entry in front of the model, and a take-out ──
        do {
            let cid = UUID(), q1 = UUID(), q2 = UUID()
            let p = a.node.id
            ChatReading.shared.noteReads(chat: cid, question: q1, reads: [.init(id: p, whole: true, n: 1, at: Date().timeIntervalSince1970)])
            ChatReading.shared.noteInFront(chat: cid, question: q2, ids: [p])   // q2's request carried q1: p was in front of it
            func inFront(_ priv: Set<String>, material: Set<String> = []) -> Set<String> {
                ChatReading.shared.privateInFront(chat: cid, carrying: [q1, q2], order: [q1, q2], materialIDs: material, privateIDs: priv)
            }
            let whilePrivate = inFront([p])
            ChatReading.shared.drop(chat: cid, key: "entry:" + p)   // Take out
            let afterTakeOut = inFront([p])
            let notPrivate = inFront([])
            let materialOnly = ChatReading.shared.privateInFront(chat: UUID(), carrying: [], order: [], materialIDs: [p], privateIDs: [p])
            t.row("1.10 predicate · privateInFront: a Private entry read earlier, or in this request's material, counts; after Take out it still counts (answers written with it are still carried); un-marked it doesn't",
                  whilePrivate == [p] && afterTakeOut == [p] && notPrivate.isEmpty && materialOnly == [p],
                  "while Private \(whilePrivate.count) · after take-out \(afterTakeOut.count) · un-marked \(notPrivate.count) · material only \(materialOnly.count)")
            ChatReading.shared.removeChat(cid)
        }

        // ── 10 · a one-word title is named only when quoted whole ──
        do {
            func synth(_ id: String, _ title: String) -> Node { Node(id: id, createdAt: Date(), updatedAt: Date(), title: title, summary: "", tags: []) }
            let bday = synth("fx3-bday", "Birthday"), dolores = synth("fx3-dolores", "Dolores"), notes = synth("fx3-notes", "Trip notes")
            let room = store.nodes.filter { sample.contains($0.id) } + [bday, dolores, notes]
            let priv: Set<String> = [bday.id, dolores.id, notes.id]
            func named(_ q: String) -> [String] { LibrarianState.claudeNamedPrivate(question: q, room: room, privateIDs: priv) }
            let rows: [(q: String, want: [String])] = [
                ("What should I put on my Birthday list this year?", []),          // a common word written capitalised
                ("How did I meet Dolores?", []),                                   // a one-word name, unquoted: the quiet side
                ("Read me \"Birthday\"", [bday.id]),                               // quoted whole
                ("What did \u{201C}Dolores\u{201D} say?", [dolores.id]),           // quoted whole (curly)
                ("What did I write in trip notes?", [notes.id]),                   // two words typed whole: as before
                ("ideas for a birthday party", []),                                // a plain word: as before
            ]
            var ok = true, detail: [String] = []
            for r in rows { let got = named(r.q); if got != r.want { ok = false }; detail.append("\(got.isEmpty ? "-" : "named")") }
            t.row("10 · a one-word Private title is \"named\" only when quoted whole; written capitalised (\"my Birthday list\", \"meet Dolores\") it is not; two-word titles as before",
                  ok, detail.joined(separator: " "))
            // Control: the pin that picks what is READ still finds the capitalised one-word title (so the probe sees it).
            let pinned = LibrarianState.debugPinned(question: "What should I put on my Birthday list this year?", nodes: room)
            t.row("10 · control: the reading pin still finds \"Birthday\" written as a name (only \"named\" changed)", pinned.contains(bday.id), "pinned \(pinned.count)")
        }
    }
}

/// Starts a Librarian turn the way the Ask bar does (`ChatSession.startTurn`), for rows that leave the chat mid-turn.
@MainActor enum Chat0Turn {
    static func start(_ chat: ChatSession, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            var done = false
            chat.startTurn { await work(); done = true }
            while !done { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }
}
#endif
