#if DEBUG
import Foundation

/// Chat remembers — the boundary's self-tests (synthetic entries only; run as part `boundary` of `-CloudKeysSelfTest`).
/// Part A: the Private check covers what a chat carries (F15) and every search's words and page address before they
/// go (F21), on every route.
@MainActor
enum ChatRemembersSelfTest {
    /// A stand-in search provider that records what reached it.
    final class Spy: ToolExecutor, @unchecked Sendable {
        var calls: [String] = []
        func run(_ call: CheckedOutbound) async -> ToolResult {
            calls.append((call.arguments["query"] as? String) ?? (call.arguments["url"] as? String) ?? "")
            return ToolResult(textForModel: "[1] A result", links: [ToolLink(title: "A result", url: "https://example.org/a", snippet: "s")])
        }
    }

    static func boundary(_ t: CloudKeysSelfTest.Rec) async {
        typealias T = CloudDraft.Turn
        let saved = (entries: CloudBoundary.privateEntries, pictures: CloudBoundary.privatePictures, files: CloudBoundary.privateFiles,
                     consent: CloudBoundary.hasConsent(.anthropic))
        defer {
            CloudBoundary.privateEntries = saved.entries; CloudBoundary.privatePictures = saved.pictures; CloudBoundary.privateFiles = saved.files
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
        }
        CloudBoundary.recordConsent(.anthropic)
        let mark = CloudBoundary.PrivateMark(id: "7A1E0C55-AAAA-BBBB-CCCC-0123456789AB", title: "Lantern quay ledger",
                                             fileNames: ["lantern-quay.pdf"],
                                             text: "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk.")
        CloudBoundary.privateEntries = { [mark] }
        let privateText = "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk."
        func draft(_ turns: [T], q: String = "What next?") -> CloudDraft {
            CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(turns + [T(role: "user", content: "Q: " + q, typed: [q])]),
                       maxTokens: 10, typedQuestion: q, readEntries: [])
        }
        func refused(_ d: CloudDraft) async -> Bool {
            do { _ = try await CloudBoundary.seal(d); return false } catch { return error is CloudBoundaryError }
        }

        // F15 — a packet carried in an earlier user message is material: scanned, even though the question in it was typed.
        let carried = T(role: "user", content: "ENTRIES READ IN FULL\n[1] Notes\n" + privateText + "\n\nQuestion: What does it say?", typed: ["What does it say?"])
        t.row("A · a carried packet holding Private text is refused (F15: before, a typed question's message went unread)",
              await refused(draft([carried, T(role: "assistant", content: "It says…")])))
        let carriedClean = T(role: "user", content: "ENTRIES READ IN FULL\n[1] Garden\nTomatoes want staking before Thursday's rain.\n\nQuestion: What does it say?",
                             typed: ["What does it say?"])
        t.row("A · control: the same carried packet with clean text passes", !(await refused(draft([carriedClean, T(role: "assistant", content: "Staking.")]))))
        t.row("A · the user's own earlier question naming a Private title still passes (their words)",
              !(await refused(draft([T(role: "user", content: "Is the lantern quay ledger up to date?", typed: ["Is the lantern quay ledger up to date?"]),
                                     T(role: "assistant", content: "I can't see that one.")]))))
        t.row("A · a Private title in an answer the user never typed is refused",
              await refused(draft([T(role: "user", content: "What's new?", typed: ["What's new?"]),
                                   T(role: "assistant", content: "Your Lantern quay ledger changed.")])))
        t.row("A · a Private title in a carried packet is refused even when the typed question is short",
              await refused(draft([T(role: "user", content: "[1] Lantern quay ledger · 3 Dec\n\nwhy", typed: ["why"])])))
        t.row("A · an untagged user message is material (the safe default)",
              await refused(draft([T(role: "user", content: privateText), T(role: "assistant", content: "ok")])))

        // Pictures and files a carried message holds are checked like this turn's.
        let px = ModelPicture(origin: .entry, nodeID: mark.id, label: "x", mediaType: "image/jpeg", data: Data([1]), width: 1, height: 1,
                              sourceHash: "aa", sentHash: "bb")
        var withPic = T(role: "user", content: "Q1", typed: ["Q1"]); withPic.pictures = [px]
        t.row("A · a carried picture from a Private entry is refused", await refused(draft([withPic, T(role: "assistant", content: "a picture")])))
        CloudBoundary.privatePictures = { CloudBoundary.PrivatePictures(sha: ["cafe"], looks: [], unreadable: 0) }
        let attached = ModelPicture(origin: .attached, nodeID: nil, label: "Attached picture", mediaType: "image/jpeg", data: Data([2]), width: 1, height: 1,
                                    sourceHash: "cafe", sentHash: "cafe2")
        var withAttached = T(role: "user", content: "Q1", typed: ["Q1"]); withAttached.pictures = [attached]
        t.row("A · a carried attached picture whose bytes are a Private entry's picture is refused",
              await refused(draft([withAttached, T(role: "assistant", content: "a picture")])))
        CloudBoundary.privateFiles = { ["f00d": "synthetic-private-file"] }
        let doc = ModelDocument(name: "x.pdf", kind: .pdf, data: Data([3]), text: "plain", pageCount: 1, sha256: "f00d")
        var withDoc = T(role: "user", content: "Q1", typed: ["Q1"]); withDoc.documents = [doc]
        t.row("A · a carried file that is a Private entry's file is refused", await refused(draft([withDoc, T(role: "assistant", content: "a file")])))
        let docText = ModelDocument(name: "y.pdf", kind: .pdf, data: Data([4]), text: privateText, pageCount: 1, sha256: "beef")
        var withDocText = T(role: "user", content: "Q1", typed: ["Q1"]); withDocText.documents = [docText]
        t.row("A · a carried file holding Private text is refused", await refused(draft([withDocText, T(role: "assistant", content: "a file")])))
        CloudBoundary.privatePictures = saved.pictures; CloudBoundary.privateFiles = saved.files

        // F21 — every search's words and page address, before they go.
        func outbound(_ name: String, _ args: [String: Any], own: [String]) async -> Bool {
            if case .success = await CloudBoundary.checkOutbound(name: name, arguments: args, ownWords: own) { return true } else { return false }
        }
        t.row("A · search: words with no mark go", await outbound(AgentTools.webSearch, ["query": "fog bell history"], own: []))
        t.row("A · search: a Private title the user never typed is not sent",
              !(await outbound(AgentTools.webSearch, ["query": "lantern quay ledger 2026"], own: ["What's new this week?"])))
        t.row("A · search: a Private title the user typed in this chat goes (their words)",
              await outbound(AgentTools.webSearch, ["query": "lantern quay ledger 2026"], own: ["Find me news about the Lantern quay ledger"]))
        t.row("A · search: six words from a Private entry are not sent",
              !(await outbound(AgentTools.webSearch, ["query": "keeper counts eleven lamps along the quay"], own: [])))
        t.row("A · page read: an address carrying a Private file name is not read",
              !(await outbound(AgentTools.fetchURL, ["url": "https://files.example.org/lantern-quay.pdf"], own: [])))
        t.row("A · page read: a plain address goes", await outbound(AgentTools.fetchURL, ["url": "https://example.org/fog-bells"], own: []))

        // The seam: an executor runs nothing the check kept back (every route goes through `execute(…, ownWords:)`).
        let spy = Spy()
        let kept = await spy.execute(name: AgentTools.webSearch, arguments: ["query": "lantern quay ledger"], ownWords: [])
        let sent = await spy.execute(name: AgentTools.webSearch, arguments: ["query": "fog bells"], ownWords: [])
        t.row("A · executor: a kept-back search never reaches the provider; a clean one does",
              kept.notSentPrivate && !sent.notSentPrivate && spy.calls == ["fog bells"], "provider saw \(spy.calls)")

        // Claude's own tool call (the loop on screen and the walk-away copy share `runClientTool`).
        let sealed = SealedCloudRequest(debugDraft: draft([], q: "What changed this week?"))
        var loop = ClaudeLoopState(sealed: sealed, runner: .ownKey, question: "What changed this week?")
        let spy2 = Spy()
        let r = await loop.runClientTool(name: AgentTools.webSearch, input: ["query": "lantern quay ledger changes"], executor: spy2, background: true)
        t.row("A · Claude's search worded from a Private title: not sent, listed under the answer with its words, Claude told",
              r.isError && spy2.calls.isEmpty && loop.activities.last?.label == ToolResult.notSentRowLabel
                && loop.activities.last?.detail == "lantern quay ledger changes" && r.text.contains("wasn't sent"),
              loop.activities.last?.label ?? "no row")
        let r2 = await loop.runClientTool(name: AgentTools.webSearch, input: ["query": "fog bell maintenance"], executor: spy2, background: true)
        t.row("A · control: Claude's clean search runs", !r2.isError && spy2.calls == ["fog bell maintenance"])
    }
}
#endif

#if DEBUG
/// Part B (and the end-to-end rows Part A owed): through the REAL Librarian turn on the Sample Library and the stand-in.
extension ChatRemembersSelfTest {
    static func bodies() -> [[String: Any]] {
        AnthropicClient.debugBodies.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    /// Every readable string of a body (system blocks, message text, tool results), not pictures' bytes.
    static func allText(_ b: [String: Any]) -> String {
        var out: [String] = []
        func walk(_ v: Any, key: String?) {
            if let s = v as? String { if key != "data" && key != "signature" { out.append(s) } }
            else if let d = v as? [String: Any] { for (k, x) in d { walk(x, key: k) } }
            else if let a = v as? [Any] { for x in a { walk(x, key: key) } }
        }
        walk(b["system"] ?? "", key: nil); walk(b["messages"] ?? [], key: nil)
        return out.joined(separator: "\n")
    }
    static func userTexts(_ b: [String: Any]) -> [String] {
        ((b["messages"] as? [[String: Any]]) ?? []).filter { $0["role"] as? String == "user" }.map { m in
            ((m["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }

    /// Part C — a chat is a chat: the library switch per chat (sidecar), no modes, no entry state; the small-model order.
    /// Runs on the stub answer model (no network, no model): what was sent is read from the turn plan and the messages.
    static func modes(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let d = UserDefaults.standard
        d.set("apple", forKey: "StubAnswerModels"); ModelRouter.chosenRoute = nil; ModelRouter.stubAnswerCount = 0
        defer { d.removeObject(forKey: "StubAnswerModels") }
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.split(separator: " ").count >= 2 && !store.isHidden($0) }
        var picked: Node? = nil
        for n in room { if await store.readInFullText(nodeID: n.id).count > 400 { picked = n; break } }
        guard let entry = picked else { t.row("C · a Sample Library entry with text", false); return }
        let lib = LibrarianState(); lib.selectedScope = .corpus
        // C1 — a new chat starts with the library on; another chat's switch doesn't move it.
        let off = ChatSession(); lib.bindChat(off); lib.corpusAware = false
        let fresh = ChatSession(); lib.bindChat(fresh)
        t.row("C · a new chat starts with the library on; turning another chat's off doesn't change it",
              lib.libraryOn(fresh) && !lib.libraryOn(off) && ChatReading.shared.record(off.id)?.libraryOn == false)
        // Review s66 closing fixes 4–6 — the next chat's switch (the pill wherever the next Ask starts a chat): a chat that
        // starts takes it; it stays as he set it until the pill moves to a chat with messages; the plus's entry chosen
        // there waits for the new chat and never flips the old chat's switch.
        lib.nextChatLibraryOn = false
        let next1 = ChatSession()
        lib.applyNextChatLibrary(to: next1)
        let startedOff = !lib.libraryOn(next1) && !lib.nextChatLibraryOn   // not reset before the chat's first message
        lib.resetNextChat()
        t.row("C · closing fix 4/5: a chat started from the next-chat pill takes its off; it stays off until reset, then on",
              startedOff && lib.nextChatLibraryOn && !lib.libraryOn(off))
        lib.nextChatLibraryOn = false
        lib.chooseEntry(entry.id, chat: off, forNextChat: true)
        let oldUntouched = !lib.libraryOn(off) && lib.entryChosenForNext == nil && lib.entryChosenForNewChat == entry.id
        let next2 = ChatSession()
        lib.applyNextChatLibrary(to: next2)
        t.row("C · closing fix 6: the plus's entry on the launcher waits for the new chat (library on); the old chat's switch is untouched",
              oldUntouched && lib.libraryOn(next2) && lib.entryChosenForNext?.chatID == next2.id && lib.entryChosenForNext?.id == entry.id
                && lib.entryChosenForNewChat == nil && !lib.libraryOn(off))
        lib.entryChosenForNext = nil; lib.resetNextChat()
        ChatReading.shared.removeChat(next1.id); ChatReading.shared.removeChat(next2.id)
        // C2 — library off, a question naming an entry: the app's notice alone, no model call.
        lib.bindChat(off)
        let n0 = ModelRouter.stubAnswerCount
        await lib.groundedSend(query: "What does \"\(entry.title)\" say?", store: store, chat: off)
        t.row("C · library off: a question that reaches for an entry gets the app's notice and no model call",
              ModelRouter.stubAnswerCount == n0 && off.messages.last?.text == ChatSession.libraryOffNoticeText,
              "calls \(ModelRouter.stubAnswerCount - n0) · \(off.messages.last?.text.prefix(50) ?? "-")")
        // C3 — library off, a general question: answered, nothing from the library in it.
        await lib.groundedSend(query: "What is the capital of France?", store: store, chat: off)
        let u3 = off.messages.last { $0.role == .user }
        t.row("C · library off: a general question is answered with nothing from the library",
              ModelRouter.stubAnswerCount == n0 + 1 && u3?.modelText == nil)
        // C4 — the plus's entry: the next question reads it whole whatever its words, then the chat simply holds it.
        let chat = ChatSession(); lib.bindChat(chat)
        lib.chooseEntry(entry.id, chat: chat)
        lib.debugLastTurn = nil
        await lib.groundedSend(query: "Give me three takeaways.", store: store, chat: chat)
        let held = lib.heldEntries(chat, store: store)
        t.row("C · an entry handed in through the plus is read first, whole, and then held by the chat (sidecar)",
              lib.debugLastTurn?.readNodeIDs.contains(entry.id) == true && held.contains(entry.id) && lib.entryChosenForNext == nil,
              "mode \(lib.debugLastTurn?.mode ?? "-")")
        // C5 — no entry state: nothing written to the chat's working set or mode; the switch is only on / off.
        t.row("C · no entry state: the chat's working set and mode are never written", chat.workingSet.isEmpty && lib.libraryOn(chat))
        // C6 — a general question in a chat holding an entry isn't held to it.
        lib.debugLastTurn = nil
        await lib.groundedSend(query: "What is the chemical symbol for gold?", store: store, chat: chat)
        t.row("C · a general question in a chat that holds an entry is not held to it",
              !(lib.debugLastTurn?.readNodeIDs.contains(entry.id) ?? false), "mode \(lib.debugLastTurn?.mode ?? "none")")
        // C7 — a follow-up about the held entry (its own words) reads it again.
        let text = await store.readInFullText(nodeID: entry.id)
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { $0.count > 5 }.prefix(6).joined(separator: " ")
        lib.debugLastTurn = nil
        await lib.groundedSend(query: "What does it say about \(words)?", store: store, chat: chat)
        t.row("C · a follow-up the phone's search puts on the held entry reads it again",
              lib.debugLastTurn?.readNodeIDs.contains(entry.id) == true, "mode \(lib.debugLastTurn?.mode ?? "none")")
        // D — every search an answer ran (web and library) and every one kept back, in its exact words, under the answer.
        typealias M = ChatSession.Message
        let sWords = "tide tables for the harbour this weekend"
        let msgs = [M(role: .user, text: "q1"), M(role: .assistant, text: "a1"), M(role: .user, text: "q2"),
                    M(role: .activity, text: "", activity: .init(icon: "magnifyingglass", label: ToolResult.notSentRowLabel, detail: "kept back words", links: [])),
                    M(role: .activity, text: "", activity: .init(icon: "magnifyingglass", label: "Searched the web", detail: sWords, links: [])),
                    M(role: .activity, text: "", activity: .init(icon: "books.vertical", label: ClaudeLibraryRunner.searchedRow, detail: "kelp", links: [])),
                    M(role: .assistant, text: "a2")]
        let listed = CloudAnswerFooter.searches(for: msgs[6], in: msgs)
        t.row("D · under the answer: each search in its exact words, in order, the kept-back one included; none from the question before",
              listed.map { $0.detail ?? "" } == ["kept back words", sWords, "kelp"] && CloudAnswerFooter.searches(for: msgs[1], in: msgs).isEmpty
                && listed.first?.label == ToolResult.notSentRowLabel)
        t.row("D · the words are shown whole and quoted; a page's address as it is",
              listed.count == 3 && ActivityRow.shownDetail(listed[1]) == "“\(sWords)”"
                && ActivityRow.shownDetail(.init(icon: "doc.text", label: "Fetched a page", detail: "https://example.org/a", links: [])) == "https://example.org/a")
        // C8 — "Search the web instead" doesn't move the chat's switch.
        lib.pendingWebSearchOffer = "latest news about tides"
        await lib.acceptWebSearchOffer(store: store, chat: chat)
        t.row("C · \"Search the web instead\" leaves the chat's library switch where it was", lib.libraryOn(chat))

        // ★ Walk fix h — on Claude with no search key, a question that wants the web: the app's "add a search key" line sits
        // under Claude's answer, not as a second answer with "No matching entries" under it (s66 walk-13e).
        if AnthropicClient.baseURL.host == "127.0.0.1", !WebSearchBackend.hasKey {
            let savedAuto = d.object(forKey: "PlanCardAuto")
            defer { d.set(savedAuto, forKey: "PlanCardAuto"); ModelRouter.chosenRoute = nil }
            d.removeObject(forKey: "StubAnswerModels")
            d.set("send", forKey: "PlanCardAuto")
            CloudBoundary.recordConsent(.anthropic)
            ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
            ModelRouter.chosenRoute = .claude
            let cl = LibrarianState(); cl.selectedScope = .corpus; cl.corpusAware = true
            let kc = ChatSession(); cl.bindChat(kc)
            await cl.groundedSend(query: "What's the latest news about the Mars sample return mission?", store: store, chat: kc)
            let after = kc.messages.drop { $0.role == .user }
            let notices = after.filter { $0.provenance == .appNotice }
            let last = kc.messages.last
            t.row("walk fix h · no search key on Claude: the \"add a search key\" line is under Claude's answer, no second bubble, no \"No matching entries\"",
                  last?.provenance?.isCloud == true && last?.appNote == LibrarianState.claudeNoKeyLine && notices.isEmpty
                    && !kc.messages.contains { $0.text == LibrarianState.claudeNoKeyLine },
                  "last \(last?.provenance?.caption ?? "-") · note \(last?.appNote.map { String($0.prefix(30)) } ?? "none") · app notices \(notices.count)")
        } else {
            t.info("walk fix h · skipped: needs the stand-in and no search key")
        }
    }

    /// Part F — the user's own server or Mac: one fixed opening, every library packet carried, the set-aside rule; Apple's
    /// model fitted by its own token counter. Stub answer model (no server); the route forced by `debug.smallCarryForce`.
    static func carry(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        for r in SmallModelCarry.selfTestRows() { t.row("F · " + r.name, r.ok) }
        let d = UserDefaults.standard
        d.set("qwen3.5:4b", forKey: "StubAnswerModels"); ModelRouter.chosenRoute = nil; ModelRouter.stubAnswerCount = 0
        d.set(true, forKey: "debug.smallCarryForce")
        defer { d.removeObject(forKey: "StubAnswerModels"); d.removeObject(forKey: "debug.smallCarryForce") }
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.split(separator: " ").count >= 2 && !store.isHidden($0) }
        var picked: [Node] = []
        for n in room where picked.count < 2 { if await store.readInFullText(nodeID: n.id).count > 400 { picked.append(n) } }
        guard picked.count == 2 else { t.row("F · two synthetic entries with text", false); return }
        let lib = LibrarianState(); lib.selectedScope = .corpus
        let chat = ChatSession(); lib.bindChat(chat)
        lib.chooseEntry(picked[0].id, chat: chat)
        await lib.groundedSend(query: "Give me three takeaways.", store: store, chat: chat)
        lib.chooseEntry(picked[1].id, chat: chat)
        await lib.groundedSend(query: "And what does this one add?", store: store, chat: chat)
        await lib.groundedSend(query: "Write a two-line poem about rain.", store: store, chat: chat)
        let packets = chat.messages.filter { $0.role == .user && $0.modelText != nil }
        t.row("F · every library turn of the chat has the same opening (the server's cache keeps the front)",
              packets.count == 2 && Set(packets.compactMap(\.systemPrompt)).count == 1 && packets.first?.systemPrompt == lib.smallOpening,
              "packets \(packets.count)")
        t.row("F · the turn says what it carries, inside the notes (before END OF NOTES)",
              packets.allSatisfy { p in
                  guard let m = p.modelText, let a = m.range(of: "In this message, ENTRIES READ IN FULL") ?? m.range(of: "This message carries a SURVEY"),
                        let b = m.range(of: LibrarianState.packetEndLine) else { return false }
                  return a.upperBound <= b.lowerBound
              })
        t.row("G · the opening states the role first, and F23's \"just answer\" is gone",
              lib.smallOpening.hasPrefix(LibrarianState.roleStatement) && !lib.smallOpening.contains("just answer")
                && lib.smallOpening.contains("never say you can't see material that is there"))
        t.row("G · Apple's role is described, never named (no AirPad, no Librarian in it)",
              !LibrarianState.roleStatementApple.contains("AirPad") && !LibrarianState.roleStatementApple.contains("Librarian"))
        let plan = chat.carriedPlan(chat.messages, reserveChars: 4_000, windowTokens: 20_480)
        t.row("F · three questions on, the chat still carries what it read (both packets, whole)",
              plan.packets.count == 2 && plan.turns.contains { $0.content == packets[0].modelText }, "carried \(plan.packets.count)")
        // A window whose room (3 chars a token, less 6,000) the whole chat fills to about 90 % — over the 85 % mark, whatever
        // the entries' length (s66: the old fixed sum + 9,000 only crossed it for packets over ~23k chars).
        let whole = plan.turns.reduce(4_000) { $0 + $1.content.count }
        let tight = chat.carriedPlan(chat.messages, reserveChars: 4_000, windowTokens: (whole * 10 / 9 + 6_000) / 3)
        let first = tight.turns.first { $0.role == "user" }?.content ?? ""
        t.row("F · over the room: the oldest packet is kept as one line per entry, with its title and number, then the question",
              tight.newlySetAside.first == packets[0].id && first.contains(picked[0].title) && first.hasSuffix("Question: Give me three takeaways."),
              "set aside \(tight.newlySetAside.count)")
        // Apple's model: a long chat is fitted (the last exchange whole, the rest as a summary); a short one is left alone.
        typealias M = ChatSession.Message
        let long = (0..<12).flatMap { i in [["role": "user", "content": "Question \(i) " + String(repeating: "word ", count: 220)],
                                            ["role": "assistant", "content": "Answer \(i). " + String(repeating: "more ", count: 220)]] }
        let fit = await AppleFit.fit(system: "S", history: long, user: "Now?", answerTokens: 800)
        let short = await AppleFit.fit(system: "S", history: Array(long.prefix(2)), user: "Now?", answerTokens: 800)
        t.row("F · Apple: a chat over its room keeps the last exchange whole and the earlier part as a summary",
              fit.shortened && fit.history.count == 2 && fit.history.last?["content"]?.hasPrefix("Answer 11.") == true
                && fit.system.contains("Earlier in this chat (a short summary)"), "kept \(fit.history.count)")
        t.row("F · Apple: a chat that fits is sent as it is", !short.shortened && short.history.count == 2)
        _ = M.self
    }

    /// Part E — what a chat holds and taking it back; ruling 10 (Private or deleted after a chat read it). Synthetic, on the
    /// Sample Library and the stand-in.
    static func copies(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        // E1 — the cut, pure.
        let packet = """
        ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):
        [1] Alpha · authored by you · 1 Jan 2026 — read in full
        alpha body line one
        alpha body line two

        ———

        [2] Bravo secret · authored by you · 2 Jan 2026 — read in full
        bravo body words here

        ENTRIES ON THIS TOPIC:
        [3] Charlie · authored by you · 3 Jan 2026 — charlie gist
        [4] Delta · authored by you · 4 Jan 2026 — delta gist

        PASSAGES:
        [5] Bravo secret · authored by you · 2 Jan 2026
        bravo passage text
        """
        let cut = PacketCut.remove([2, 3, 5], from: packet)
        t.row("E · the cut: the entry's block, line and passages become one line each; nothing of it is left; others untouched",
              !cut.contains("Bravo") && !cut.contains("bravo") && !cut.contains("Charlie") && cut.contains("alpha body line two")
                && cut.contains("[4] Delta") && cut.contains(PacketCut.line(2)) && cut.contains(PacketCut.line(3)) && cut.contains(PacketCut.line(5))
                && PacketCut.remove([2, 3, 5], from: cut) == cut, cut)
        t.row("E · the holding line counts entries, files and pictures",
              ChatHoldingBar.line(.init(entries: ["a", "b", "c"], files: [("s", "f.pdf")], pictures: [])) == "This chat is holding 3 entries and 1 file"
                && ChatHoldingBar.line(.init(entries: ["a"], files: [], pictures: [("p", "x")])) == "This chat is holding 1 entry and 1 picture")

        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("E · pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let savedAuto = d.object(forKey: "PlanCardAuto")
        defer { d.set(savedAuto, forKey: "PlanCardAuto") }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        var two: [(Node, String)] = []
        for n in room where two.count < 2 {
            let text = await store.readInFullText(nodeID: n.id)
            if text.count > 400 { two.append((n, String(text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ").prefix(60)))) }
        }
        guard two.count == 2 else { t.row("E · two Sample Library entries with text", false); return }
        let (a, probeA) = two[0], (b, probeB) = two[1]
        func has(_ body: [String: Any], _ s: String) -> Bool { allText(body).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(s) }
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        let chat = ChatSession()
        await lib.groundedSend(query: "Summarise \"\(a.title)\" in two lines.", store: store, chat: chat)
        await lib.groundedSend(query: "Now summarise \"\(b.title)\" in two lines.", store: store, chat: chat)
        let held = ChatReading.shared.holding(chat.id) { _ in true }
        t.row("E · the chat is holding both entries it read", held.entries.contains(a.id) && held.entries.contains(b.id), "\(held.entries.count)")
        // E2 — take one out: the next request is without it; the questions and answers stay; the other is still carried.
        ChatReading.shared.drop(chat: chat.id, key: "entry:" + a.id)
        ChatCopies.sweep(chat, store: store)
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Which of the two is longer?", store: store, chat: chat)
        let bd = bodies().first
        t.row("E · taken out: the next request has none of its text, the other entry's text is still there, the questions stay",
              bd.map { !has($0, probeA) && has($0, probeB) && allText($0).contains("Summarise \"\(a.title)\"") && allText($0).contains("(taken out of this chat)") } == true,
              bd == nil ? "nothing sent" : "")
        t.row("E · taken out of the saved chat too, and out of what it holds",
              !chat.messages.contains { ($0.modelText ?? "").contains(probeA) }
                && !ChatReading.shared.holding(chat.id) { _ in true }.entries.contains(a.id))
        // E3 — ruling 10: b marked Private after the chat read it: its copy leaves the saved chat, a one-time notice.
        guard let k = store.nodes.firstIndex(where: { $0.id == b.id }) else { return }
        store.nodes[k].isPrivate = true
        store.registerCloudBoundary()
        ChatCopies.sweep(chat, store: store)
        let pend = ChatCopies.pending(chat.id, store: store)
        t.row("E · marked Private after it was read: its copy is cut from the saved chat and the chat shows the notice once",
              !chat.messages.contains { ($0.modelText ?? "").contains(probeB) } && pend.map(\.id) == [b.id] && pend.first?.gone == .private)
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Anything else?", store: store, chat: chat)
        t.row("E · and no later request has it", bodies().allSatisfy { !has($0, probeB) && !allText($0).contains(b.title) })
        ChatCopies.choose(chat, entry: b.id, remove: false)
        t.row("E · \"Keep the chat as it is\": the notice goes and doesn't come back",
              ChatCopies.pending(chat.id, store: store).isEmpty && { ChatCopies.sweep(chat, store: store); return ChatCopies.pending(chat.id, store: store).isEmpty }())
        // "Remove those answers" on a second chat.
        let chat2 = ChatSession()
        store.nodes[k].isPrivate = false; store.registerCloudBoundary()
        await lib.groundedSend(query: "How do tides work?", store: store, chat: chat2)   // review s67 7 — before it was read
        await lib.groundedSend(query: "Summarise \"\(b.title)\" in two lines.", store: store, chat: chat2)
        await lib.groundedSend(query: "What is the capital of France?", store: store, chat: chat2)
        store.nodes[k].isPrivate = true; store.registerCloudBoundary()
        ChatCopies.sweep(chat2, store: store)
        ChatCopies.choose(chat2, entry: b.id, remove: true)
        let carry2 = await chat2.claudeCarry(deletedIDs: ChatCopies.deleted, onDevice: Set(store.nodes.map(\.id)))
        // Review s67 11 — Remove deletes the exchange that read b; the France one (b was in front of Claude there) stays on
        // screen and out of what is sent; the exchange before b was read is carried.
        t.row("E · \"Remove those answers\": the exchange that read b leaves the saved chat; the later one stays on screen, not sent; the one before is carried (review s67 11)",
              !chat2.messages.contains { $0.text.contains(b.title) } && chat2.messages.contains { $0.text == "What is the capital of France?" }
                && carry2.turns.contains { $0.content.contains("How do tides work?") } && !carry2.turns.contains { $0.content.contains("capital of France") }
                && carry2.dropped == 2,
              "dropped \(carry2.dropped) · turns \(carry2.turns.count)")
        store.nodes[k].isPrivate = false; store.registerCloudBoundary()
        // E4 — deleted (a tombstone): the copy is cut, the exchange is not dropped, the notice says deleted.
        let chat3 = ChatSession()
        await lib.groundedSend(query: "Summarise \"\(a.title)\" in two lines.", store: store, chat: chat3)
        await lib.groundedSend(query: "Thanks. And the weather on Mars?", store: store, chat: chat3)
        ChatCopies.deleted.insert(a.id)
        let carry3 = ChatSession.claudeHistory(chat3.messages, record: ChatReading.shared.record(chat3.id), privateIDs: [],
                                               deletedIDs: [a.id], ledger: CloudLedger.shared)
        let saved = ChatCopies.cut(chat3.messages, record: ChatReading.shared.record(chat3.id)!, remove: [a.id], droppedFiles: [])
        let goneKinds = ChatCopies.gone(ChatReading.shared.record(chat3.id)!, nodes: Dictionary(store.nodes.filter { $0.id != a.id }.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x }))
        t.row("E · deleted: its copy leaves the request and the saved chat, the rest is carried, the notice says deleted",
              carry3.dropped == 0 && !carry3.turns.contains { $0.content.contains(probeA) } && carry3.turns.count >= 3
                && saved.map { !$0.contains { ($0.modelText ?? "").contains(probeA) } } == true && goneKinds[a.id] == .deleted,
              "dropped \(carry3.dropped) · turns \(carry3.turns.count)")
        ChatCopies.deleted.remove(a.id)
        t.row("E · an entry merely missing (no tombstone) is never treated as deleted",
              ChatCopies.gone(ChatReading.shared.record(chat3.id)!, nodes: [:])[a.id] == nil)
    }

    static func remember(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("remember: pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let savedAuto = d.object(forKey: "PlanCardAuto")
        defer { d.set(savedAuto, forKey: "PlanCardAuto") }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        var picked: Node? = nil
        for n in room { if await store.readInFullText(nodeID: n.id).count > 400 { picked = n; break } }
        guard let entry = picked else { t.row("remember: a Sample Library entry with text", false, "\(room.count) entries"); return }
        let text = await store.readInFullText(nodeID: entry.id)
        let probe = String(text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ").prefix(60))
        func has(_ b: [String: Any], _ s: String) -> Bool {
            allText(b).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(s)
        }
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
        let chat = ChatSession()
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Summarise \"\(entry.title)\" in two lines.", store: store, chat: chat)
        guard let b1 = bodies().first else { t.row("remember: the first question was sent", false, chat.lastError ?? "no body"); return }
        let rec = ChatReading.shared.record(chat.id)
        let q1 = rec?.questions.first
        t.row("B · the first question reads the entry whole and the sidecar records it (id, whole, number)",
              has(b1, probe) && q1?.reads.contains { $0.id == entry.id && $0.whole && $0.n != nil } == true,
              "reads \(q1?.reads.count ?? -1)")
        let firstUser = userTexts(b1).first ?? ""
        // Follow-ups that need nothing new.
        var follow: [[String: Any]] = []
        for q in ["And what else does it say? Two more lines.", "Which part of it matters most?", "Say that again in one sentence."] {
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: q, store: store, chat: chat)
            if let b = bodies().first { follow.append(b) }
        }
        t.row("B · three questions on, the request still holds what the first read, byte for byte, in place",
              follow.count == 3 && follow.allSatisfy { userTexts($0).first == firstUser } && has(follow[2], probe),
              "\(follow.count) follow-ups sent")
        let sys = { (b: [String: Any]) in (b["system"] as? [[String: Any]])?.first?["text"] as? String ?? "" }
        let tools = { (b: [String: Any]) in String(decoding: (try? JSONSerialization.data(withJSONObject: b["tools"] ?? [], options: [.sortedKeys])) ?? Data(), as: UTF8.self) }
        t.row("B · one opening and one tool list for the whole chat (byte for byte), no tool_choice",
              follow.allSatisfy { sys($0) == sys(b1) && tools($0) == tools(b1) && $0["tool_choice"] == nil } && !sys(b1).isEmpty
                && tools(b1).contains("search_library") && tools(b1).contains("read_entry"))
        let marks = { (b: [String: Any]) -> Int in
            var n = b["cache_control"] == nil ? 0 : 1
            for blk in (b["system"] as? [[String: Any]]) ?? [] where blk["cache_control"] != nil { n += 1 }
            for m in (b["messages"] as? [[String: Any]]) ?? [] { for blk in (m["content"] as? [[String: Any]]) ?? [] where blk["cache_control"] != nil { n += 1 } }
            return n
        }
        t.row("B · cache marks: the opening, the last carried message, the new message, and the automatic one (≤ 4)",
              follow.allSatisfy { (3...4).contains(marks($0)) }, follow.map { "\(marks($0))" }.joined(separator: ","))
        let answers = chat.messages.filter { $0.role == .assistant }
        let usages = answers.compactMap { CloudLedger.shared.answer($0.id)?.usage }
        t.row("B · the follow-ups are read from the cache (the stand-in, by Anthropic's documented rules)",
              usages.count >= 4 && usages.dropFirst().allSatisfy { $0.cacheReadTokens > 0 },
              usages.map { "\($0.cacheReadTokens)r/\($0.cacheWriteTokens)w/\($0.inputTokens)i" }.joined(separator: " · "))
        t.row("B · no card on a follow-up that needs nothing new (default hand)", chat.lastPlan == nil || chat.lastPlan?.card.headline.contains("entr") == false)
        let line = answers.last.flatMap { CloudLedger.shared.answer($0.id) }.map {
            CloudAnswerFooter.costLine($0, chat: (0, 0, 0), today: CloudSpend.today())
        } ?? ""
        t.row("B · the cost line says what came from the cache (walk fix c: \"N cached · M new in\", never \"from this chat\")",
              line.contains(" cached · ") && line.contains(" new in · ") && !line.contains("from this chat"), String(line.prefix(80)))
        // ★ Walk fix c — the first message of a new chat: the stand-in reads the fixed opening other chats wrote (Anthropic's
        // rules: tools + instructions are one shared prefix), so its line says "cached" but not "from this chat"; and a request
        // under the model's minimum is never shown or priced as cached, on the card or under the answer.
        do {
            let m = "claude-sonnet-5-5", minimum = ClaudePrices.minCacheable(m)
            let first = answers.first.flatMap { CloudLedger.shared.answer($0.id) }
            let firstLine = first.map { CloudAnswerFooter.costLine($0, chat: (0, 0, 0), today: CloudSpend.today()) } ?? ""
            t.info("walk fix c · first message of the chat: \(first.map { "\($0.usage.cacheReadTokens)r/\($0.usage.cacheWriteTokens)w/\($0.usage.inputTokens)i" } ?? "-") · \"\(String(firstLine.prefix(60)))\"")
            // Review s67 3 — under an answer and in spend the reply's figures are the truth: a model the local table doesn't
            // know (minimum 4,096 by default) that reports a cached read is priced and shown as cached; the plan card alone
            // uses the minimum (a request under it is never estimated as cached).
            let odd = "claude-haiku-4-5"   // the table's minimum here is 4,096: a reported 2,000-token read must still count
            let reported = AnthropicClient.Usage(inputTokens: 100, outputTokens: 50, cacheReadTokens: 2_000, cacheWriteTokens: 50)
            let oddInfo = CloudAnswerInfo(model: odd, usage: reported, estimateUSD: ClaudePrices.estimate(reported, model: odd), priceTableDate: "",
                                          readEntries: [], historyTurns: 0, droppedHistoryTurns: 0)
            let oddLine = CloudAnswerFooter.costLine(oddInfo, chat: (0, 0, 0), today: CloudSpend.today())
            let oddPrice = ClaudePrices.estimate(reported, model: odd)
            let oddPlain = ClaudePrices.estimate(.init(inputTokens: 2_150, outputTokens: 50), model: odd)
            let card = CostEstimate.of(system: String(repeating: "word ", count: (minimum - 120) * 7 / 10), messages: ["q"], pictures: [], model: m,
                                       typicalAnswer: 300, maxTokens: 1_000).withCache(carriedTokens: minimum - 150, warm: true)
            t.row("review s67 3 · under the answer the reply's cache figures are trusted (a model whose table minimum is \(ClaudePrices.minCacheable(odd)) shows and prices a reported 2,000-token read as cached); the card never estimates a request under the minimum as cached",
                  oddLine.contains("2,000 cached") && oddPrice != nil && oddPlain != nil && oddPrice! < oddPlain!
                    && card.cachedTokens == 0 && card.cacheLine == nil && !firstLine.contains("from this chat"),
                  "line \(String(oddLine.prefix(40))) · price \(oddPrice.map { String(format: "%.6f", $0) } ?? "nil") vs plain \(oddPlain.map { String(format: "%.6f", $0) } ?? "nil") · card \(card.cachedTokens)")
        }

        // ★ Walk fix d — a follow-up answered from what the chat holds: "What it read" says so, and no general-knowledge line.
        let quiet = answers.dropFirst().compactMap { a in CloudLedger.shared.answer(a.id).map { (a, $0) } }.filter { $0.1.readEntries.isEmpty }
        t.row("walk fix d · a follow-up that read nothing new says \"nothing new · the entry this chat holds\" (review s67 4: no label only when it cites a held entry)",
              !quiet.isEmpty && quiet.allSatisfy { ($0.1.heldEntries ?? 0) >= 1
                && (($0.0.citations ?? []).contains { $0.nodeID != nil } ? $0.0.generalKnowledge != true : true)
                && CloudAnswerFooter.nothingReadLine(held: $0.1.heldEntries ?? 0).contains("nothing new") }
                && CloudAnswerFooter.nothingReadLine(held: 0) == "What it read: no entries, only this chat.",
              quiet.map { "held \($0.1.heldEntries.map(String.init) ?? "nil") gk \($0.0.generalKnowledge == true)" }.joined(separator: " · ")
                + " · \"\(quiet.first.map { CloudAnswerFooter.nothingReadLine(held: $0.1.heldEntries ?? 0) } ?? "-")\"")

        // ★ Review s67 4 — a general question in a chat that holds entries keeps its general-knowledge label (it cites none).
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "What's the capital of France?", store: store, chat: chat)
        let fr = chat.messages.last { $0.role == .assistant }
        let frInfo = fr.flatMap { CloudLedger.shared.answer($0.id) }
        t.row("review s67 4 · \"What's the capital of France?\" in a chat holding entries keeps the general-knowledge label; the line says what the chat holds",
              fr?.generalKnowledge == true && !(fr?.citations ?? []).contains { $0.nodeID != nil } && (frInfo?.heldEntries ?? 0) >= 1,
              "gk \(fr?.generalKnowledge == true) · cites \((fr?.citations ?? []).count) · held \(frInfo?.heldEntries.map(String.init) ?? "nil")")

        // A second device: no device ledger, only the synced sidecar (saved and read back).
        await ChatReading.shared.saveNow()
        CloudLedger.shared.debugReset()
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "One more line about it, please.", store: store, chat: chat)
        t.row("B · a second device (no device ledger, the synced sidecar only) carries the same reading",
              bodies().first.map { userTexts($0).first == firstUser } == true)

        // Part A end to end: the entry marked Private after the chat read it is out of the very next request.
        guard let k = store.nodes.firstIndex(where: { $0.id == entry.id }) else { return }
        store.nodes[k].isPrivate = true
        store.registerCloudBoundary()
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Anything else to add?", store: store, chat: chat)
        let bp = bodies().first
        t.row("A · an entry marked Private after the chat read it is in no later request (text, title)",
              bp.map { !has($0, probe) && !allText($0).contains(entry.title) } ?? true,
              bp == nil ? "nothing sent" : "sent without it")
        store.nodes[k].isPrivate = false
        store.registerCloudBoundary()
        // Deleted: an entry missing from the library isn't carried (unit, on the same chat).
        let gone = ChatSession.claudeHistory(chat.messages, record: ChatReading.shared.record(chat.id), privateIDs: [],
                                             deletedIDs: [entry.id], ledger: CloudLedger.shared)
        t.row("A · an entry deleted after the chat read it is in no later request", !gone.turns.contains { $0.content.contains(probe) })

        // Part D: Claude searches the library and reads an entry; the next question carries what it read.
        let other = room.first { $0.id != entry.id && $0.title.split(separator: " ").count >= 2 } ?? entry
        let chat2 = ChatSession()
        AnthropicClient.debugBodies = []
        d.set(true, forKey: "ClaudeFirstPassOff")   // Claude's own tools only (the first pass would read it already)
        defer { d.removeObject(forKey: "ClaudeFirstPassOff") }
        await lib.groundedSend(query: "Look in my library for \(other.title)", store: store, chat: chat2)
        let rows = chat2.messages.filter { $0.role == .activity }.map(\.text)
        let a2 = chat2.messages.last { $0.role == .assistant }
        t.row("D · Claude searched the library and read an entry: both listed under the answer, the entry cited",
              rows.contains { $0.hasPrefix(ClaudeLibraryRunner.searchedRow) } && rows.contains(ClaudeLibraryRunner.readRow)
                && a2?.citations?.contains { $0.nodeID != nil } == true, rows.joined(separator: " | "))
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "Thanks. One line on why it matters?", store: store, chat: chat2)
        t.row("D · what Claude read with read_entry is carried in the next question's message",
              bodies().first.map { userTexts($0).last?.contains("ENTRIES YOU READ WITH read_entry") == true } == true)
        // A Private entry is invisible to search_library.
        if let pk = store.nodes.firstIndex(where: { $0.id == other.id }) {
            store.nodes[pk].isPrivate = true; store.registerCloudBoundary()
            let runner = ClaudeLibraryRunner(store: store, state: lib, chat: chat2, on: true)
            let r = await runner.searchLibrary(input: ["query": other.title], firstFree: 1, background: false)
            let rb = await runner.searchLibrary(input: ["query": other.title], firstFree: 1, background: true)
            _ = (r, rb)
            t.row("A/D · a Private entry is invisible to search_library (on screen and away)", !runner.debugListedAll.contains(other.id),
                  "listed \(runner.debugListedAll.count)")
            store.nodes[pk].isPrivate = false; store.registerCloudBoundary()
        }

        // Part C: the library off for a chat → nothing new read, Claude told, the app's notice.
        let chat3 = ChatSession()
        ChatReading.shared.setLibrary(chat: chat3.id, on: false)
        AnthropicClient.debugBodies = []
        await lib.groundedSend(query: "What did I write in \"\(entry.title)\"?", store: store, chat: chat3)
        let b3 = bodies().first
        // Walk fix g5 — Claude answered, so the notice is a line under its answer, not a second answer.
        let last3 = chat3.messages.last
        t.row("C · library off: nothing new is read, the turn line says access is off, and the app's notice follows (walk fix g5: as a line under Claude's answer)",
              b3.map { !has($0, probe) && (userTexts($0).last ?? "").contains("Library access is off") } == true
                && last3?.provenance?.isCloud == true && last3?.appNote == ChatSession.libraryOffLineUnderClaude
                && !chat3.messages.contains { $0.text == ChatSession.libraryOffNoticeText },
              "last \(last3?.provenance?.caption ?? "-") · note \(last3?.appNote?.prefix(40).description ?? "none")")
    }
}
#endif

#if DEBUG
/// Review fixes (s65, branch ws-cr-fix) — one row (or more) per fix, synthetic data only. Part `review` of
/// `-CloudKeysSelfTest`; the rows that need a Claude turn run on the stand-in like Part B's.
extension ChatRemembersSelfTest {
    static func review(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let saved = (entries: CloudBoundary.privateEntries, consent: CloudBoundary.hasConsent(.anthropic))
        defer {
            CloudBoundary.privateEntries = saved.entries
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
        }
        CloudBoundary.recordConsent(.anthropic)
        let mark = CloudBoundary.PrivateMark(id: "5C0FFEE0-1234-4321-AAAA-0123456789AB", title: "Lantern quay ledger",
                                             fileNames: ["lantern-quay.pdf"],
                                             text: "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk.")
        CloudBoundary.privateEntries = { [mark] }
        func outbound(_ name: String, _ args: [String: Any], own: [String]) async -> Bool {
            if case .success = await CloudBoundary.checkOutbound(name: name, arguments: args, ownWords: own) { return true } else { return false }
        }

        // Fix 1 — Wikipedia goes through the same check as a search, before it starts.
        let requestsBefore = WikipediaGrounding.debugRequests
        let kept = await WikipediaGrounding.lookup(query: "lantern quay ledger history", ownWords: ["What's new this week?"], on: true)
        t.row("fix 1 · a Wikipedia lookup worded from a Private title is checked first: not sent, no request made",
              kept.notSent && kept.sources.isEmpty && WikipediaGrounding.debugRequests == requestsBefore,
              "notSent \(kept.notSent) · requests \(WikipediaGrounding.debugRequests - requestsBefore)")
        t.row("fix 1 · control: clean words pass Wikipedia's check (the same check as a search)",
              await outbound(WikipediaGrounding.lookupName, ["query": "fog bell history"], own: []))

        // Fix 3 — search words and page addresses: a Private entry's whole title of ≥ 2 words, or one word of ≥ 6 letters.
        let shortMarks = [CloudBoundary.PrivateMark(id: "5C0FFEE1-0000-0000-0000-000000000001", title: "Fog Bells", fileNames: [], text: ""),
                          CloudBoundary.PrivateMark(id: "5C0FFEE1-0000-0000-0000-000000000002", title: "Marigold", fileNames: [], text: ""),
                          CloudBoundary.PrivateMark(id: "5C0FFEE1-0000-0000-0000-000000000003", title: "Notes", fileNames: [], text: "")]
        CloudBoundary.privateEntries = { shortMarks }
        let fogKept = !(await outbound(AgentTools.webSearch, ["query": "history of fog-bells, maintenance"], own: ["What's new?"]))
        let pageKept = !(await outbound(AgentTools.fetchURL, ["url": "https://example.org/blog/Fog_Bells"], own: []))
        let oneKept = !(await outbound(AgentTools.webSearch, ["query": "marigold seed prices"], own: []))
        let shortGoes = await outbound(AgentTools.webSearch, ["query": "meeting notes template"], own: [])
        let partGoes = await outbound(AgentTools.webSearch, ["query": "fog lights for bicycles"], own: [])
        let ownGoes = await outbound(AgentTools.webSearch, ["query": "fog bells history"], own: ["Tell me about fog bells"])
        let f3 = CloudBoundary.fingerprints(shortMarks)
        let sealUnchanged = CloudBoundary.findPrivate(in: ["Your Fog Bells note"], exempt: nil, fingerprints: f3) == nil
        t.row("fix 3 · a search or page address holding a Private entry's whole two-word or long one-word title is not sent",
              fogKept && pageKept && oneKept, "fog \(fogKept) · page \(pageKept) · one word \(oneKept)")
        t.row("fix 3 · controls: a short one-word title, part of a title, or the user's own words still go; general material is unchanged",
              shortGoes && partGoes && ownGoes && sealUnchanged, "short \(shortGoes) · part \(partGoes) · own \(ownGoes) · seal \(sealUnchanged)")
        CloudBoundary.privateEntries = { [mark] }

        // Shared pieces for the carry rows (pure: `ChatSession.claudeHistory` on synthetic messages and records).
        typealias M = ChatSession.Message
        typealias R = ChatReadingRecord
        let noLedger = CloudLedgerSnapshot(packets: [:], answerReads: [:])
        func claudeAnswer(_ text: String, citations: [M.Citation]? = nil) -> M {
            var a = M(role: .assistant, text: text, citations: citations)
            a.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
            return a
        }
        func localAnswer(_ text: String) -> M {
            var a = M(role: .assistant, text: text)
            a.provenance = ChatProvenance(route: .host, model: "qwen3.5:9b", name: "Qwen 3.5 9B", library: true)
            return a
        }
        func claudePacket(_ n: Int, _ title: String, _ body: String, q: String) -> String {
            "ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n[\(n)] \(title) · authored by you · 2026-01-0\(n) — read in full\n\(body)\n\n(Today is Monday, January 5, 2026. This message carries 1 entry read in full.)\n\nQuestion: \(q)"
        }

        // Fix 2 — a question answered on a non-Claude route goes to Claude as typed with its answer, never its packet.
        let sq = M(role: .user, text: "What did the pier log say?",
                   modelText: "Some of your notes were retrieved for you:\n[1] Pier log · authored by you\nsmall-model packet body about the pier\n\nQuestion: What did the pier log say?")
        let sa = localAnswer("It says the pier was painted in May.")
        let cq = M(role: .user, text: "And the boat?", modelText: claudePacket(2, "Boat notes", "the boat is blue and twelve feet long", q: "And the boat?"))
        let ca = claudeAnswer("The boat is blue.")
        var rec2 = R(id: UUID().uuidString)
        rec2.questions = [R.Question(id: sq.id.uuidString, reads: [.init(id: "e-pier", whole: true, n: 1, at: 0)]),
                          R.Question(id: cq.id.uuidString, reads: [.init(id: "e-boat", whole: true, n: 2, at: 0)], answer: ca.id.uuidString)]
        let h2 = ChatSession.claudeHistory([sq, sa, cq, ca], record: rec2, privateIDs: [], deletedIDs: [], ledger: noLedger)
        t.row("fix 2 · a question a local model answered goes to Claude as typed + its answer; Claude's own question keeps its packet",
              h2.turns.count == 4 && h2.turns[0].content == sq.text && h2.turns[0].typed == [sq.text]
                && h2.turns[1].content.contains("pier was painted") && h2.turns[2].content == cq.modelText
                && !h2.turns.contains { $0.content.contains("small-model packet body") },
              h2.turns.map { String($0.content.prefix(24)) }.joined(separator: " | "))

        // Fix 4 — an entry Claude read with read_entry, marked Private since: that exchange and everything after are left out,
        // from the synced record alone (a second device: no ledger).
        let tq = M(role: .user, text: "Look in my library for the kelp notes")
        let ta = claudeAnswer("The kelp notes say harvest in June [1].", citations: nil)
        let tq2 = M(role: .user, text: "Thanks. Anything else?")
        let ta2 = claudeAnswer("Nothing more.")
        var rec4 = R(id: UUID().uuidString)
        rec4.questions = [R.Question(id: tq.id.uuidString, reads: [], answer: ta.id.uuidString,
                                     toolReads: [.init(id: "e-kelp", whole: true, n: 1, at: 0)]),
                          R.Question(id: tq2.id.uuidString, reads: [], answer: ta2.id.uuidString)]
        let h4 = ChatSession.claudeHistory([tq, ta, tq2, ta2], record: rec4, privateIDs: ["e-kelp"], deletedIDs: [], ledger: noLedger)
        let h4c = ChatSession.claudeHistory([tq, ta, tq2, ta2], record: rec4, privateIDs: [], deletedIDs: [], ledger: noLedger)
        // Review s67 1 — that exchange and everything after are left out (from the synced record alone): a later answer may
        // restate what Claude read without a mark.
        t.row("fix 4 · second device: an entry Claude read by tool, now Private, leaves that exchange and everything after out",
              h4.turns.isEmpty && h4.dropped == 4 && h4c.turns.count == 4, "turns \(h4.turns.count) · dropped \(h4.dropped) · control \(h4c.turns.count)")

        // ★ Review s67 1 (the leak in walk fix b) — "Keep the chat as it is": from the first exchange that read the now-Private
        // entry, every exchange is left out (a later answer can restate it with no number and no title, which the Private
        // check can't see), whoever answered; exchanges before it still go; the chat's other held entries go again as held
        // material, numbers kept; exchanges asked after he chose to keep go again.
        do {
            let q0 = M(role: .user, text: "How do tides work?")
            let a0 = claudeAnswer("The moon pulls the sea.")
            let q1 = M(role: .user, text: "What's in my ferry ledger?", modelText:
                "ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n[1] Ferry ledger · authored by you · 2026-01-02 — read in full\nPRIVATE-PROBE the ferry keeper owes nine crowns\n\n———\n\n[2] Tide table · authored by you · 2026-01-03 — read in full\nhigh water at six\n\n(Today is Monday, January 5, 2026. This message carries 2 entries read in full.)\n\nQuestion: What's in my ferry ledger?")
            let a1 = claudeAnswer("The keeper owes nine crowns [1].", citations: [.init(index: 1, nodeID: "e-ferry", title: "Ferry ledger", snippet: "")])
            let q2 = M(role: .user, text: "Which of those did I write first?")
            let a2 = claudeAnswer("PARAPHRASE-PROBE: the note about the boatman's nine-coin debt came first.")
            let q3 = M(role: .user, text: "Thanks.")
            let a3 = claudeAnswer("You're welcome.")
            var rec = R(id: UUID().uuidString)
            rec.questions = [R.Question(id: q0.id.uuidString, reads: [], answer: a0.id.uuidString),
                             R.Question(id: q1.id.uuidString, reads: [.init(id: "e-ferry", whole: true, n: 1, at: 0), .init(id: "e-tide", whole: true, n: 2, at: 0)], answer: a1.id.uuidString),
                             R.Question(id: q2.id.uuidString, reads: [], answer: a2.id.uuidString),
                             R.Question(id: q3.id.uuidString, reads: [], answer: a3.id.uuidString)]
            let held = ["e-tide": ChatSession.HeldText(title: "Tide table", text: "HELD-PROBE high water at six"),
                        "e-ferry": ChatSession.HeldText(title: "Ferry ledger", text: "PRIVATE-PROBE the ferry keeper owes nine crowns")]
            let chatP = [q0, a0, q1, a1, q2, a2, q3, a3]
            let hp = ChatSession.claudeHistory(chatP, record: rec, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let all = hp.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 1 · an answer that restates the Private entry with no number or title (A2 after \"Which of those…\") is not sent",
                  !all.contains("PARAPHRASE-PROBE") && !all.contains("PRIVATE-PROBE") && !all.contains(q3.text) && hp.dropped == 6,
                  "dropped \(hp.dropped) · paraphrase \(all.contains("PARAPHRASE-PROBE")) · private \(all.contains("PRIVATE-PROBE"))")
            let again = hp.turns.first { $0.content.hasPrefix(ChatSession.heldAgainHeading) }
            t.row("review s67 1 · the chat's other held entry still goes, as held material with its number ([2] Tide table), and is counted as held",
                  again?.content.contains("[2] Tide table") == true && again?.content.contains("HELD-PROBE") == true && again?.typed.isEmpty == true
                    && hp.heldWhole["e-tide"] != nil && hp.heldWhole["e-ferry"] == nil && hp.numbers["e-tide"] == 2 && hp.heldAgain == ["e-tide"],
                  "held \(hp.heldWhole.keys.sorted()) · numbers \(hp.numbers) · block \(again != nil)")
            t.row("review s67 1 · exchanges before the entry was first read still go (Q0 / A0 as they were)",
                  Array(hp.turns.prefix(2).flatMap(\.sourceIDs)) == [q0.id, a0.id], hp.turns.prefix(2).map { String($0.content.prefix(20)) }.joined(separator: " | "))
            // ★ Review s67 5 — each exchange records what its request put in front of the model (`inFront`). After "Keep the
            // chat as it is" a new Claude exchange had no P in front of it → it goes; the ones with no record before it
            // (an older build) stay out from the first read of P on.
            let q4 = M(role: .user, text: "And how long does a tide take?")
            let a4 = claudeAnswer("About six hours each way.")
            var recK = rec
            recK.questions.append(R.Question(id: q4.id.uuidString, reads: [], answer: a4.id.uuidString, inFront: ["e-tide"]))
            let hk = ChatSession.claudeHistory(chatP + [q4, a4], record: recK, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let allK = hk.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 5 · a new Claude exchange after \"Keep the chat as it is\" (P in front of nothing) goes; the older ones with no record stay out from P's first read",
                  allK.contains(q4.text) && allK.contains(a4.text) && !allK.contains("PARAPHRASE-PROBE") && !allK.contains(q3.text) && hk.dropped == 6
                    && allK.contains(q0.text),
                  "dropped \(hk.dropped) · q4 \(allK.contains(q4.text)) · q0 \(allK.contains(q0.text))")
            // Leak case 1 — after Keep, his own server with Private entries showing read and cited P: recorded → left out.
            let s5 = M(role: .user, text: "On my server: what's in the ferry ledger?", modelText: "Some of your notes were retrieved for you:\n[1] Ferry ledger\nPRIVATE-PROBE\n\nQuestion: On my server: what's in the ferry ledger?")
            let sa5 = localAnswer("SERVER-PROBE the keeper's debts, in brief.")
            let q6 = M(role: .user, text: "Back on Claude: thanks.")
            let a6 = claudeAnswer("You're welcome.")
            var rec1 = recK
            rec1.questions.append(R.Question(id: s5.id.uuidString, reads: [.init(id: "e-ferry", whole: true, n: 1, at: 0)], inFront: ["e-ferry", "e-tide"]))
            rec1.questions.append(R.Question(id: q6.id.uuidString, reads: [], answer: a6.id.uuidString, inFront: ["e-tide"]))
            let h1 = ChatSession.claudeHistory(chatP + [q4, a4, s5, sa5, q6, a6], record: rec1, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let all1 = h1.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 5 · leak case 1: after Keep, his own server (Private showing) read P → that exchange is left out; the later Claude exchange goes",
                  !all1.contains("SERVER-PROBE") && !all1.contains("PRIVATE-PROBE") && all1.contains(q4.text) && all1.contains(q6.text),
                  "server \(all1.contains("SERVER-PROBE")) · q6 \(all1.contains(q6.text)) · dropped \(h1.dropped)")
            // Leak case 2 — P was un-marked, a Claude exchange carried it (recorded), then P was marked again: left out.
            let q7 = M(role: .user, text: "While it was public: summarise the ledger.")
            let a7 = claudeAnswer("PUBLIC-TIME-PROBE: debts, mostly to the keeper.")
            var rec2 = rec1
            rec2.questions.append(R.Question(id: q7.id.uuidString, reads: [], answer: a7.id.uuidString, inFront: ["e-ferry", "e-tide"]))
            let h2b = ChatSession.claudeHistory(chatP + [q4, a4, s5, sa5, q6, a6, q7, a7], record: rec2, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let all2 = h2b.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 5 · leak case 2: an exchange asked while P was public (P carried, recorded) is left out when P is marked again",
                  !all2.contains("PUBLIC-TIME-PROBE") && all2.contains(q6.text), "public-time \(all2.contains("PUBLIC-TIME-PROBE"))")
            // Leak case 3 — another device asked with P in front (its record, synced) before it saw the Private mark: left out.
            let q8 = M(role: .user, text: "From the Mac: and the ledger's last line?")
            let a8 = claudeAnswer("OTHER-DEVICE-PROBE: the keeper is owed nine.")
            var rec3 = rec1
            rec3.questions.append(R.Question(id: q8.id.uuidString, reads: [], answer: a8.id.uuidString, inFront: ["e-ferry"]))
            let h3b = ChatSession.claudeHistory(chatP + [q4, a4, s5, sa5, q6, a6, q8, a8], record: rec3, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let all3 = h3b.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 5 · leak case 3: an exchange another device asked with P in front (its synced record) is left out",
                  !all3.contains("OTHER-DEVICE-PROBE") && all3.contains(q6.text), "other device \(all3.contains("OTHER-DEVICE-PROBE"))")
            // Old build / a gap: no record, before P's first read → goes; at or after → out.
            t.row("review s67 5 · no record (older build): before P's first read it goes, at or after it it's left out",
                  all.contains(q0.text) && !all.contains(q2.text) && !all.contains(q3.text), "q0 \(all.contains(q0.text)) · q2 \(all.contains(q2.text))")
            // ★ Review s67 5 (Fable 2) — a Private match inside the held block (a public held entry repeating a Private entry's
            // words): AirPad gathered it, so the check cuts that entry from the block quietly and the request goes.
            let saved5 = CloudBoundary.privateEntries
            defer { CloudBoundary.privateEntries = saved5 }
            CloudBoundary.privateEntries = { [mark] }
            let dupHeld = ["e-tide": ChatSession.HeldText(title: "Tide table", text: "HELD-PROBE high water at six"),
                           "e-dup": ChatSession.HeldText(title: "Harbour copy", text: "A copy: " + mark.text)]
            var recD = rec
            recD.questions[1].reads.append(.init(id: "e-dup", whole: true, n: 3, at: 0))
            for withLater in [false, true] {
                let msgs = withLater ? chatP + [q4, a4] : chatP
                var r = recD
                if withLater { r.questions.append(R.Question(id: q4.id.uuidString, reads: [], answer: a4.id.uuidString, inFront: ["e-tide"])) }
                let hd = ChatSession.claudeHistory(msgs, record: r, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: dupHeld)
                let w = ChatSession.PrivateWork(carry: hd.turns, material: "", facts: ClaudeChat.TurnFacts(), question: "And the tides tomorrow?",
                                                pictures: [], citations: [], packetReads: [], reads: [])
                func mk(_ w: ChatSession.PrivateWork) -> CloudDraft {
                    CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(w.carry + [w.lastTurn]), maxTokens: 10,
                               typedQuestion: w.question, readEntries: w.packetReads)
                }
                let res = try? await ChatSession.sealDropping(w, make: mk)
                let block = res?.work.carry.first { $0.content.hasPrefix(ChatSession.heldAgainHeading) }?.content ?? ""
                t.row("review s67 5 · a Private match in the held block (\(withLater ? "a later exchange after it" : "merged into the new question")): that entry is cut quietly, the other held entry and the request go",
                      res != nil && !block.contains("eleven lamps") && block.contains("HELD-PROBE") && res?.leftOut.count == 1,
                      res.map { "left out \($0.leftOut.count) · \($0.leftOut.first?.line ?? "-") · block keeps tide \(block.contains("HELD-PROBE"))" } ?? "stopped")
            }
            // ★ Review s67 7 — "Remove those answers" on a chat from an older build (no records of what was in front): exactly
            // what the history would leave out goes from the saved chat (worked out before the entry leaves the record), so A2
            // and A3 that restate it never go; where it was first read stays as a tombstone for any later exchange with no record.
            do {
                let s7 = ChatSession()
                defer { ChatReading.shared.removeChat(s7.id) }
                s7.replaceMessagesForCopies(chatP)
                ChatReading.shared.noteQuestion(chat: s7.id, question: q1.id, reads: [.init(id: "e-ferry", whole: true, n: 1, at: 0),
                                                                                    .init(id: "e-tide", whole: true, n: 2, at: 0)], pictures: [], files: [])
                ChatCopies.choose(s7, entry: "e-ferry", remove: true)
                let left = s7.messages.map(\.id)
                let r7 = ChatReading.shared.record(s7.id)
                let h7 = ChatSession.claudeHistory(s7.messages, record: r7, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger)
                let q9 = M(role: .user, text: "From an older phone: and the ledger?"), a9 = claudeAnswer("OLD-DEVICE-PROBE")
                let h9 = ChatSession.claudeHistory(s7.messages + [q9, a9], record: r7, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger)
                // Review s67 11 — Remove deletes what the label says (the exchange that read it); A2 / A3 stay on screen and,
                // by the tombstone, out of what is sent.
                t.row("review s67 7/11 · \"Remove those answers\" on an older-build chat: Q1/A1 (read it) leave the saved chat; A2/A3 stay on screen but aren't sent; Q0 is carried; a later no-record exchange is judged by the tombstone",
                      left == [q0.id, a0.id, q2.id, a2.id, q3.id, a3.id] && h7.turns.flatMap(\.sourceIDs) == [q0.id, a0.id] && h7.dropped == 4
                        && !h7.turns.contains { $0.content.contains("PARAPHRASE-PROBE") }
                        && !h9.turns.contains { $0.content.contains("OLD-DEVICE-PROBE") }
                        && (r7?.dropped ?? []).contains { $0.hasPrefix(ChatSession.firstReadPrefix + "e-ferry:") },
                      "left \(left.count) · carried \(h7.turns.count) · dropped \(h7.dropped) · later no-record sent \(h9.turns.contains { $0.content.contains("OLD-DEVICE-PROBE") })")
            }
            // ★ Review s67 10 — an unrecorded question at or after a firstread tombstone's anchor counts that entry as in front of
            // the model when a request carries it (another device may still hold the removed exchanges), Private now or not.
            do {
                let s10 = ChatSession()
                defer { ChatReading.shared.removeChat(s10.id) }
                ChatReading.shared.noteQuestion(chat: s10.id, question: q0.id, reads: [], pictures: [], files: [])
                ChatReading.shared.drop(chat: s10.id, key: ChatSession.firstReadPrefix + "e-ferry:" + q0.id.uuidString)
                let order = [q0.id, q1.id, q2.id]
                let after = ChatReading.shared.inFront(chat: s10.id, carrying: [q1.id, q2.id], order: order)
                let before = ChatReading.shared.inFront(chat: s10.id, carrying: [q0.id], order: order)
                t.row("review s67 10 · carrying unrecorded questions after the entry's first read (tombstone) puts the entry in front of the model; the one before doesn't",
                      after.contains("e-ferry") && !before.contains("e-ferry"), "after \(after.sorted()) · before \(before.sorted())")
            }
            // ★ Review s67 8 — two devices: what was in front of the model only grows in a merge (A's later tool read of P is
            // kept although B's older copy of the question changed later and wins).
            do {
                var ra = R(id: "merge-s67"), rb = R(id: "merge-s67")
                ra.questions = [R.Question(id: q2.id.uuidString, reads: [], toolReads: [.init(id: "e-ferry", whole: true, n: 1, at: 0)], updated: 10,
                                           inFront: ["e-ferry", "e-tide"])]
                rb.questions = [R.Question(id: q2.id.uuidString, reads: [], updated: 20, cut: [3], inFront: ["e-tide"])]
                let ab = ChatReadingRecord.merged(ra, rb), ba = ChatReadingRecord.merged(rb, ra)
                let qa = ab.question(forKey: q2.id.uuidString), qb = ba.question(forKey: q2.id.uuidString)
                t.row("review s67 8 · a merge unites what was in front of the model and the tool reads (either order); the newer copy's other fields win",
                      qa?.inFront == ["e-ferry", "e-tide"] && qb?.inFront == qa?.inFront && qa?.toolReads?.map(\.id) == ["e-ferry"]
                        && qb?.toolReads?.map(\.id) == ["e-ferry"] && qa?.cut == [3] && qb?.cut == [3],
                      "inFront \(qa?.inFront ?? []) / \(qb?.inFront ?? []) · tool \(qa?.toolReads?.map(\.id) ?? []) · cut \(qa?.cut ?? [])")
            }
            // ★ Review s67 9 — the held block where no one entry's block clears the match (two held entries repeat it): the whole
            // block leaves this request, the request goes, and no source question is marked "as typed".
            do {
                let saved9 = CloudBoundary.privateEntries
                defer { CloudBoundary.privateEntries = saved9 }
                CloudBoundary.privateEntries = { [mark] }
                let twoDup = ["e-tide": ChatSession.HeldText(title: "Tide table", text: "HELD-PROBE high water at six"),
                              "e-dup": ChatSession.HeldText(title: "Harbour copy", text: "A copy: " + mark.text),
                              "e-dup2": ChatSession.HeldText(title: "Harbour copy two", text: "Again: " + mark.text)]
                var r9 = rec
                r9.questions[1].reads += [.init(id: "e-dup", whole: true, n: 3, at: 0), .init(id: "e-dup2", whole: true, n: 4, at: 0)]
                let hd = ChatSession.claudeHistory(chatP, record: r9, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: twoDup)
                let w = ChatSession.PrivateWork(carry: hd.turns, material: "", facts: ClaudeChat.TurnFacts(), question: "And the tides tomorrow?",
                                                pictures: [], citations: [], packetReads: [], reads: [])
                func mk(_ w: ChatSession.PrivateWork) -> CloudDraft {
                    CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(w.carry + [w.lastTurn]), maxTokens: 10,
                               typedQuestion: w.question, readEntries: w.packetReads)
                }
                let res = try? await ChatSession.sealDropping(w, make: mk)
                let sent = res.map { mk($0.work).messages.map(\.content).joined(separator: "\n") } ?? ""
                t.row("review s67 9 · a held block no single entry cut clears: the whole block leaves this request, the request goes, nothing is marked as typed",
                      res != nil && !sent.contains(ChatSession.heldAgainHeading) && !sent.contains("eleven lamps") && res?.work.carriedCuts.isEmpty == true
                        && res?.leftOut.count == 1,
                      res.map { "left out \($0.leftOut.count) · cuts \($0.work.carriedCuts.count) · block sent \(sent.contains(ChatSession.heldAgainHeading))" } ?? "stopped")
            }
            // A chat begun on his own model (which carried the entry), then moved to Claude.
            let l1 = M(role: .user, text: "What's in my ferry ledger?", modelText: "Some of your notes were retrieved for you:\n[1] Ferry ledger · authored by you\nPRIVATE-PROBE the ferry keeper owes nine crowns\n\nQuestion: What's in my ferry ledger?")
            let la1 = localAnswer("The keeper owes nine crowns.")
            let l2 = M(role: .user, text: "Which of those came first?")
            let la2 = localAnswer("PARAPHRASE-PROBE: the boatman's debt note.")
            let c3 = M(role: .user, text: "And now on Claude: anything else?")
            let ca3 = claudeAnswer("Nothing more.")
            var recL = R(id: UUID().uuidString)
            recL.questions = [R.Question(id: l1.id.uuidString, reads: [.init(id: "e-ferry", whole: true, n: 1, at: 0)]),
                              R.Question(id: l2.id.uuidString, reads: []),
                              R.Question(id: c3.id.uuidString, reads: [], answer: ca3.id.uuidString)]
            let hl = ChatSession.claudeHistory([l1, la1, l2, la2, c3, ca3], record: recL, privateIDs: ["e-ferry"], deletedIDs: [], ledger: noLedger, heldTexts: held)
            let allL = hl.turns.map(\.content).joined(separator: "\n")
            t.row("review s67 1 · a chat begun on his own model (it carried the entry), moved to Claude: its answers restating the entry are not sent",
                  !allL.contains("PARAPHRASE-PROBE") && !allL.contains("PRIVATE-PROBE") && !allL.contains("nine crowns") && hl.dropped == 6,
                  "dropped \(hl.dropped) · turns \(hl.turns.count)")
        }

        // Fix 5 — a short typing is not cut out of its message before the scan (the 12-character floor, as findPrivate's).
        let packet5 = "ENTRIES READ IN FULL\n[1] Garden · authored by you\nThe ferry keeper counts eleven lamps along the quay\n\nQuestion: a"
        let short5 = CloudDraft.Turn(role: "user", content: packet5, typed: ["a"])
        let long5 = CloudDraft.Turn(role: "user", content: "Question: What does the garden note say?", typed: ["What does the garden note say?"])
        t.row("fix 5 · typing \"a\" no longer blanks every \"a\" in its packet; a real question is still cut out",
              short5.scanned == packet5 && (long5.scanned ?? "").trimmingCharacters(in: .whitespaces) == "Question:",
              String((short5.scanned ?? "nil").prefix(40)))

        // Fix 8 — two devices' edits of one chat both survive the sidecar's merge (per question the newer wins; dropped is
        // united; the library switch and a notice choice by their own timestamps).
        let cid = UUID()
        var devA = R(id: cid.uuidString)
        devA.questions = [R.Question(id: "q-a", reads: [.init(id: "e-1", whole: true, n: 1, at: 1)], updated: 10)]
        devA.libraryOn = false; devA.libraryOnAt = 30; devA.updated = 30
        var devB = R(id: cid.uuidString)
        devB.questions = [R.Question(id: "q-b", reads: [.init(id: "e-2", whole: true, n: 2, at: 2)], updated: 20),
                          R.Question(id: "q-a", reads: [], updated: 5)]
        devB.dropped = ["entry:e-9"]; devB.notices = ["e-9": "kept"]; devB.noticesAt = ["e-9": 25]
        devB.libraryOn = true; devB.libraryOnAt = 20; devB.updated = 40
        ChatReading.shared.debugReplace(Array(ChatReading.shared.records.values.filter { $0.id != cid.uuidString }) + [devA])
        ChatReading.shared.mergeIncoming([devB])
        let m8 = ChatReading.shared.record(cid)
        t.row("fix 8 · two devices' edits of one chat both survive (questions united, newer question wins, dropped united, switch by its time)",
              Set(m8?.questions.map(\.id) ?? []) == ["q-a", "q-b"] && m8?.question(forKey: "q-a")?.reads.count == 1
                && m8?.dropped == ["entry:e-9"] && m8?.notices?["e-9"] == "kept" && m8?.libraryOn == false && m8?.updated == 40,
              "questions \(m8?.questions.map(\.id) ?? []) · dropped \(m8?.dropped ?? []) · library \(String(describing: m8?.libraryOn))")
        let m8b = ChatReadingRecord.merged(devB, devA)
        t.row("fix 8 · the merge is the same whichever side it starts from (for what each side changed)",
              Set(m8b.questions.map(\.id)) == ["q-a", "q-b"] && m8b.question(forKey: "q-a")?.reads.count == 1 && m8b.libraryOn == false
                && m8b.dropped == ["entry:e-9"])
        ChatReading.shared.removeChat(cid)
        // R2-9 — equal (or missing) stamps: the same winner whichever device merges (before: each kept its own, for ever).
        var tieA = R(id: cid.uuidString), tieB = R(id: cid.uuidString)
        tieA.questions = [R.Question(id: "q-t", reads: [.init(id: "e-1", whole: true, n: 1, at: 1)], updated: 10),
                          R.Question(id: "q-n", reads: [.init(id: "e-5", whole: true, n: 5, at: 1)])]
        tieB.questions = [R.Question(id: "q-t", reads: [.init(id: "e-1", whole: true, n: 1, at: 1), .init(id: "e-2", whole: false, n: 2, at: 1)], updated: 10),
                          R.Question(id: "q-n", reads: [.init(id: "e-6", whole: true, n: 6, at: 1)])]
        tieA.libraryOn = true; tieA.libraryOnAt = 30; tieB.libraryOn = false; tieB.libraryOnAt = 30
        tieA.notices = ["e-9": "shown"]; tieA.noticesAt = ["e-9": 7]; tieB.notices = ["e-9": "kept"]; tieB.noticesAt = ["e-9": 7]
        tieA.setAside = ["c:2", "c:1"]; tieB.setAside = ["c:1", "c:3"]
        let ab = ChatReadingRecord.merged(tieA, tieB), ba = ChatReadingRecord.merged(tieB, tieA)
        func byID(_ r: R) -> [String: R.Question] { Dictionary(uniqueKeysWithValues: r.questions.map { ($0.id, $0) }) }
        t.row("R2-9 · a tie (equal or missing stamps) has one winner whichever device merges: questions, switch, notice, set-aside order",
              byID(ab) == byID(ba) && ab.question(forKey: "q-t")?.reads.count == 2 && ab.libraryOn == ba.libraryOn && ab.libraryOn == false
                && ab.notices == ba.notices && ab.notices?["e-9"] == "kept" && ab.setAside == ba.setAside,
              "q-t reads \(ab.question(forKey: "q-t")?.reads.count ?? -1)/\(ba.question(forKey: "q-t")?.reads.count ?? -1) · q-n \(ab.question(forKey: "q-n")?.reads.first?.id ?? "-")/\(ba.question(forKey: "q-n")?.reads.first?.id ?? "-") · switch \(String(describing: ab.libraryOn))/\(String(describing: ba.libraryOn))")

        // Fix 9 — the cut ends an entry's block only at the builder's real block boundary: a body line "---" or a footnote
        // list "[2] …" doesn't end it, and the turn line and question after the last block stay.
        let packet9 = """
        ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):
        [1] Kelp diary · authored by you · 2026-01-01 — read in full
        kelp line one
        ---
        kelp after the rule
        [2] kelp footnote two
        [3] kelp footnote three

        ———

        [2] Oyster notes · authored by you · 2026-01-02 — read in full
        oyster body line

        PASSAGES:
        [4] Kelp diary · authored by you · 2026-01-01
        kelp passage text
        ---
        kelp passage after a rule

        ---

        [5] Oyster notes · authored by you · 2026-01-02
        oyster passage text

        (Today is Monday, January 5, 2026. This message carries 2 entries read in full, 2 passages.)

        Question: Compare them.
        """
        let cut9 = PacketCut.remove([1, 4], from: packet9)
        let cut9b = PacketCut.remove([2, 5], from: packet9)
        t.row("fix 9 · a body \"---\" or footnote list \"[2] …\" doesn't end the cut: nothing of the entry is left, the others and the question stay",
              !cut9.lowercased().contains("kelp") && cut9.contains("[2] Oyster notes") && cut9.contains("oyster body line") && cut9.contains("oyster passage text")
                && cut9.contains(PacketCut.line(1)) && cut9.contains(PacketCut.line(4)) && cut9.hasSuffix("Question: Compare them.")
                && cut9.contains("(Today is Monday") && PacketCut.remove([1, 4], from: cut9) == cut9, cut9)
        t.row("fix 9 · cutting the last block keeps the turn line and the question; the other entry's footnote lines stay",
              !cut9b.contains("Oyster") && !cut9b.contains("oyster") && cut9b.contains("[2] kelp footnote two") && cut9b.contains("kelp passage after a rule")
                && cut9b.hasSuffix("(Today is Monday, January 5, 2026. This message carries 2 entries read in full, 2 passages.)\n\nQuestion: Compare them."), cut9b)

        // Fix 10 — search_library lists by chat-wide number; read_entry(n) reads the entry shown as n; an entry the chat
        // holds keeps its number (synthetic Sample Library entries, the words-only search, no network).
        CloudBoundary.privateEntries = saved.entries
        store.registerCloudBoundary()
        if let e = store.nodes.first(where: { !$0.isMeta && !$0.isPrivate && !store.isHidden($0) && $0.title.split(separator: " ").count >= 2 }) {
            let runner = ClaudeLibraryRunner(store: store, state: LibrarianState(), chat: ChatSession(), on: true)
            runner.spentUSD = -1_000   // never the mid-answer card here
            runner.held = [e.id: 3]
            let r1 = await runner.searchLibrary(input: ["query": e.title], firstFree: 7, background: true)
            let newNumber = r1.text.split(separator: "\n").compactMap { l -> Int? in
                guard let dot = l.firstIndex(of: "."), let k = Int(l[..<dot]) else { return nil }
                return k >= 7 ? k : nil
            }.first
            _ = await runner.searchLibrary(input: ["query": "harbour garden"], firstFree: 7, background: true)   // a later search resets nothing
            let readHeld = await runner.readEntry(input: ["number": 3], background: true)
            var newOK = true
            if let k = newNumber {
                let rn = await runner.readEntry(input: ["number": k], background: true)
                newOK = rn.citations.first?.index == k && rn.citations.first?.nodeID != e.id
            }
            t.row("fix 10 · search lists by chat-wide number (a held entry under its own), read_entry(n) reads the entry shown as n after a later search",
                  r1.text.contains("3. \(e.title)") && readHeld.citations.first?.nodeID == e.id && readHeld.citations.first?.index == 3 && newOK,
                  String(r1.text.prefix(160)))
        }

        // Fix 12 — a restored chat (no turn yet this launch) re-sends through the Librarian, not the plain lane.
        do {
            let restored = ChatSession()
            restored.debugAppendUser("What did I note about the harbour?")
            let before = restored.resendHandler == nil
            LibrarianState().installResendHandler(chat: restored, store: store)
            t.row("fix 12 · a restored chat's Retry / ↻ / pick-up handler is installed before its first new question",
                  before && restored.resendHandler != nil && restored.carryCompact != nil)
        }

        // Fix 13 — an entry missing from a half-synced library (no tombstone, not deleted here) is carried as it was; only a
        // deleted one (ChatCopies' definition) is cut.
        let mq = M(role: .user, text: "Summarise the oyster notes.", modelText: claudePacket(1, "Oyster notes", "oyster beds need cold water", q: "Summarise the oyster notes."))
        let ma = claudeAnswer("Cold water [1].")
        var rec13 = R(id: UUID().uuidString)
        rec13.questions = [R.Question(id: mq.id.uuidString, reads: [.init(id: "e-oyster", whole: true, n: 1, at: 0)], answer: ma.id.uuidString)]
        let missing = ChatSession.claudeHistory([mq, ma], record: rec13, privateIDs: [], deletedIDs: [], ledger: noLedger)
        let deleted = ChatSession.claudeHistory([mq, ma], record: rec13, privateIDs: [], deletedIDs: ["e-oyster"], ledger: noLedger)
        t.row("fix 13 · an entry merely missing from a half-synced library is not cut; a deleted one is",
              missing.turns.first?.content.contains("oyster beds need cold water") == true
                && deleted.turns.first.map { !$0.content.contains("oyster beds") && $0.content.contains(PacketCut.line(1)) } == true)

        // R2-1 — an entry this device doesn't have yet (no node, not deleted): the question goes as typed with its answer (still
        // scanned) until the node arrives; nothing of the saved chat is cut. With the node here, the packet goes as before.
        let notHere = ChatSession.claudeHistory([mq, ma], record: rec13, privateIDs: [], deletedIDs: [], ledger: noLedger, onDevice: ["e-other"])
        let here = ChatSession.claudeHistory([mq, ma], record: rec13, privateIDs: [], deletedIDs: [], ledger: noLedger, onDevice: ["e-oyster"])
        t.row("R2-1 · a question whose packet holds an entry not on this device goes as typed (+ its answer); with the node here, its packet",
              notHere.turns.count == 2 && notHere.turns[0].content == mq.text && notHere.turns[0].typed == [mq.text]
                && notHere.turns[1].content.contains("Cold water") && notHere.numbers.isEmpty && notHere.dropped == 0
                && mq.modelText?.contains("oyster beds need cold water") == true
                && here.turns.first?.content.contains("oyster beds need cold water") == true,
              "not here: \(notHere.turns.map { String($0.content.prefix(20)) }) · here: \(here.turns.count)")

        // Fix 14 — over the ceiling the oldest reading is set aside as one line per entry; with that remembered (sticky), the
        // next turn's carried front is byte-identical. (A small ceiling stands in for ~150k tokens.)
        var chat14: [M] = []
        var rec14 = R(id: UUID().uuidString)
        for i in 1...3 {
            let q = "Question \(i)?"
            let um = M(role: .user, text: q, modelText: claudePacket(i, "Entry \(i)", String(repeating: "word\(i) ", count: 240), q: q))
            let am = claudeAnswer("Answer \(i) [\(i)].")
            chat14 += [um, am]
            rec14.questions.append(R.Question(id: um.id.uuidString, reads: [.init(id: "e-\(i)", whole: true, n: i, at: 0)], answer: am.id.uuidString))
        }
        let snapshot14: (UUID) -> [R.AsideLine]? = { id in
            guard let q = rec14.question(id) else { return nil }
            return q.reads.map { R.AsideLine(id: $0.id, n: $0.n, title: "Entry \($0.n ?? 0)", summary: "one line") }
        }
        let over = ChatSession.claudeHistory(chat14, record: rec14, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: snapshot14, ceilingTokens: 1_000)
        var rec14b = rec14
        rec14b.setAside = over.setAside.map { ChatSession.claudeAsidePrefix + $0.uuidString }
        rec14b.asideLines = Dictionary(uniqueKeysWithValues: over.newAsideLines.map { ($0.key.uuidString, $0.value) })
        let next14 = ChatSession.claudeHistory(chat14, record: rec14b, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: snapshot14, ceilingTokens: 1_000)
        t.row("fix 14 · a chat over the ceiling sets aside its oldest reading (one line per entry, its number kept)",
              over.newlySetAside.first == chat14[0].id && over.turns.count == 6 && over.turns[0].content.contains("[1] Entry 1 — one line")
                && !over.turns[0].content.contains("word1") && over.turns[4].content.contains("word3 word3"),
              "set aside \(over.setAside.count)")
        t.row("fix 14 · the next turn's carried front is byte-identical (what was set aside stays set aside)",
              next14.newlySetAside.isEmpty && next14.turns == over.turns && next14.numbers["e-1"] == 1)
        t.row("fix 14 · under the ceiling nothing is set aside",
              ChatSession.claudeHistory(chat14, record: rec14, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: snapshot14).setAside.isEmpty)
        // R2-4 — the set-aside line is the sidecar's snapshot: an edit of the entry since leaves the front byte-identical; an
        // entry taken back leaves its line; set-aside entries count as sent; with no snapshot the full packet never comes back.
        let renamed: (UUID) -> [R.AsideLine]? = { id in
            snapshot14(id).map { $0.map { var l = $0; l.title += " (renamed)"; l.summary = "re-enriched"; return l } }
        }
        let edited14 = ChatSession.claudeHistory(chat14, record: rec14b, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: renamed, ceilingTokens: 1_000)
        var rec14d = rec14b; rec14d.dropped = ["entry:e-1"]
        let takenBack14 = ChatSession.claudeHistory(chat14, record: rec14d, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: snapshot14, ceilingTokens: 1_000)
        var rec14e = rec14; rec14e.setAside = rec14b.setAside
        let noSnap14 = ChatSession.claudeHistory(chat14, record: rec14e, privateIDs: [], deletedIDs: [], ledger: noLedger, snapshot: { _ in nil }, ceilingTokens: 1_000)
        t.row("R2-4 · set aside, then the entry's title and summary change: the carried front is byte-identical (the sidecar's snapshot)",
              !over.newAsideLines.isEmpty && edited14.turns == over.turns && edited14.newAsideLines.isEmpty,
              "snapshots \(over.newAsideLines.count) · same \(edited14.turns == over.turns)")
        t.row("R2-4 · a taken-back entry leaves its set-aside line; set-aside entries are in what was sent; no snapshot never brings the full packet back",
              takenBack14.turns.first.map { !$0.content.contains("Entry 1") && $0.content.contains("Question 1?") } == true
                && over.readEntries.contains { $0.nodeID == "e-1" } && noSnap14.turns.first.map { !$0.content.contains("word1") } == true,
              "taken back: \(String(takenBack14.turns.first?.content.prefix(60) ?? "-")) · sent \(over.readEntries.map(\.nodeID))")

        // R2-6 — held citations are narrowed to what this request carries (a rebuilt carry that left an entry out; "Continue
        // without them": none).
        var carry6 = ChatSession.ClaudeCarry(); carry6.numbers = ["e-1": 1]
        let held6 = [M.Citation(index: 1, nodeID: "e-1", title: "One", snippet: ""), M.Citation(index: 2, nodeID: "e-2", title: "Two", snippet: ""),
                     M.Citation(index: 3, nodeID: "e-1", title: "One", snippet: "")]
        let new6 = [M.Citation(index: 4, nodeID: "e-4", title: "Four", snippet: "")]
        let in6 = ChatSession.heldInRequest(held6, carry: carry6, bare: false, newMaterial: new6)
        let bare6 = ChatSession.heldInRequest(held6, carry: carry6, bare: true, newMaterial: new6)
        t.row("R2-6 · a held [n] counts only for material in this request: an entry the carry left out, or any under \"Continue without them\", gets no chip",
              in6.map(\.index) == [1] && bare6.isEmpty, "in request \(in6.map(\.index)) · bare \(bare6.map(\.index))")

        // Fix 15 — owed smalls: the week-gone prune, the "older version" note, the missing-bytes turn line.
        let gone = UUID(), back = UUID(), kept15 = UUID()
        let others = Array(ChatReading.shared.records.values.filter { ![gone, back, kept15].map(\.uuidString).contains($0.id) })
        var rGone = R(id: gone.uuidString); rGone.goneSince = 1_000
        var rBack = R(id: back.uuidString); rBack.goneSince = 1_000
        ChatReading.shared.debugReplace(others + [rGone, rBack, R(id: kept15.uuidString)])
        let existing = Set(others.map(\.id)).union([back.uuidString, kept15.uuidString])
        ChatReading.shared.pruneGone(existing: existing, now: 1_000 + ChatReading.pruneAfter + 60)
        t.row("fix 15 · a record whose chat has been gone over a week is pruned; one whose chat came back is kept and un-marked",
              ChatReading.shared.record(gone) == nil && ChatReading.shared.record(back)?.goneSince == nil && ChatReading.shared.record(kept15) != nil)
        ChatReading.shared.removeChat(back); ChatReading.shared.removeChat(kept15)
        let oq = M(role: .user, text: "What did my old note say?", modelText: "a packet from a build with no record\n\nQuestion: What did my old note say?")
        let oa = claudeAnswer("It said hello.")
        let older = ChatSession.claudeHistory([oq, oa], record: nil, privateIDs: [], deletedIDs: [], ledger: noLedger)
        t.row("fix 15 · a question with no record is carried as typed and listed for the \"\(ChatSession.olderVersionNote)\" note",
              older.olderVersionIDs == [oq.id] && older.turns.first?.content == oq.text)
        var facts15 = ClaudeChat.TurnFacts(); facts15.missingCarried = 1
        t.row("fix 15 · a carried picture or file whose bytes aren't on this device is said in the turn line",
              ClaudeChat.turnLine(facts15).contains(ClaudeChat.missingCarriedLine) && !ClaudeChat.turnLine(ClaudeChat.TurnFacts()).contains(ClaudeChat.missingCarriedLine))

        // R2-8 — ids adopted from the device ledger: not whole, an old stamp (a real record always wins), and a removed one
        // with no number never drops the whole exchange (the question goes as typed, its answer stays).
        do {
            let chat8 = UUID(), q8 = UUID()
            ChatReading.shared.adoptLedger(chat: chat8, question: q8, ids: ["e-led"])
            let adopted = ChatReading.shared.record(chat8)?.question(q8)
            let heldWhole = ChatReading.shared.heldWhole(chat8)
            var real = R(id: chat8.uuidString)
            real.questions = [R.Question(id: q8.uuidString, reads: [.init(id: "e-led", whole: false, n: 4, at: 1)], updated: 5)]
            real.updated = 5
            ChatReading.shared.mergeIncoming([real])
            let afterMerge = ChatReading.shared.record(chat8)?.question(q8)
            ChatReading.shared.removeChat(chat8)
            let lq = M(role: .user, text: "What did the tide table say?", modelText: claudePacket(1, "Tide table", "the ebb runs slack at noon", q: "What did the tide table say?"))
            let la = claudeAnswer("High water at six.")
            let lq2 = M(role: .user, text: "And tomorrow?")
            let la2 = claudeAnswer("Probably seven.")
            var rec8 = R(id: UUID().uuidString)
            rec8.questions = [R.Question(id: lq.id.uuidString, reads: [.init(id: "e-tide", whole: false, n: nil, at: 0)], answer: la.id.uuidString,
                                         updated: ChatReading.adoptedStamp)]
            let h8 = ChatSession.claudeHistory([lq, la, lq2, la2], record: rec8, privateIDs: [], deletedIDs: ["e-tide"], ledger: noLedger)
            t.row("R2-8 · ledger ids are adopted not-whole with an old stamp; a real record syncing later wins",
                  adopted?.reads.first?.whole == false && (adopted?.updated ?? 0) < 0 && heldWhole.isEmpty && afterMerge?.reads.first?.n == 4,
                  "whole \(String(describing: adopted?.reads.first?.whole)) · stamp \(adopted?.updated ?? 0) · held whole \(heldWhole.count) · after merge n \(String(describing: afterMerge?.reads.first?.n))")
            t.row("R2-8 · a deleted entry with no number: its question goes as typed, nothing else is left out",
                  h8.dropped == 0 && h8.turns.count == 4 && h8.turns[0].content == lq.text && h8.turns[1].content.contains("High water")
                    && !h8.turns.contains { $0.content.contains("ebb runs slack") },
                  "turns \(h8.turns.count) · dropped \(h8.dropped)")
        }

        // Fix 16 — the small ones.
        t.row("fix 16 · a saved \"anthropic\" runner reads as the user's own key while Anthropic's search isn't offered",
              ClaudeHandView.shownRunner(saved: ClaudeSearch.Runner.anthropic.rawValue, offered: false) == ClaudeSearch.Runner.ownKey.rawValue
                && ClaudeHandView.shownRunner(saved: ClaudeSearch.Runner.anthropic.rawValue, offered: true) == ClaudeSearch.Runner.anthropic.rawValue)
        do {
            // The callout's order: the new chat first, then its switch — the chat bound before keeps its own.
            let lib16 = LibrarianState(), c16 = ChatSession()
            lib16.bindChat(c16); lib16.corpusAware = false
            let oldID = c16.id
            c16.debugAppendUser("an earlier question")
            c16.startNew(); lib16.bindChat(c16); lib16.corpusAware = true
            t.row("fix 16 · starting a new chat for a callout question leaves the old chat's switch where it was",
                  ChatReading.shared.record(oldID)?.libraryOn == false && lib16.libraryOn(c16) && c16.id != oldID)
            ChatReading.shared.removeChat(oldID); ChatReading.shared.removeChat(c16.id)
        }
        var d16 = CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: [.init(role: "user", content: "q", typed: ["q"])],
                             maxTokens: 10, typedQuestion: "q", readEntries: [])
        d16.tools = .anthropicSearch(maxUses: 3)
        let body16 = AnthropicClient.body(SealedCloudRequest(debugDraft: d16))
        t.row("fix 16 · no request carries tool_choice (the unreachable step-limit path is gone; the tools stay for the way back)",
              body16["tool_choice"] == nil && body16["tools"] != nil)

        // Fix 18 — a time limit that holds: work that ignores cancellation (3 s) under a 0.5 s cap returns nil in < 1 s.
        let dl = await Deadline.selfTestRow()
        t.row("fix 18 · a 0.5 s cap on 3 s of work that ignores cancellation returns nil in under 1 s", dl.ok, dl.detail)
        // R2-5 — the caller's cancellation: already cancelled → nil at once, no work started; cancelled mid-wait → the work is
        // cancelled too.
        let dc = await Deadline.selfTestCancelRow()
        t.row("R2-5 · a caller already cancelled gets nil at once and no work starts; cancelled mid-wait, the work sees it", dc.ok, dc.detail)
        // R3-8 — and its timer is cancelled too (nothing left sleeping).
        let dtm = await Deadline.selfTestTimerRow()
        t.row("R3-8 · a caller cancelled mid-wait leaves no Deadline timer sleeping", dtm.ok, dtm.detail)

        // ---- MARK: pure rows end; the rows below run a real Claude turn through the Librarian on the stand-in ----
        CloudBoundary.privateEntries = saved.entries
        store.registerCloudBoundary()
        await reviewHeldFollowUp(store: store, t: t)
        await reviewOnStandIn(store: store, t: t)
        await reviewR3(store: store, t: t)
    }

    /// Fix 17 (bench U1) — a follow-up about what the chat holds reads it again; an unrelated general question doesn't.
    /// R2-3 — the mention test is narrowed (a real pointer, or the question's uncommon words mentioned in the held text).
    /// Stub answer model (no network); synthetic Sample Library entries.
    static func reviewHeldFollowUp(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let d = UserDefaults.standard
        d.set("qwen3.5:4b", forKey: "StubAnswerModels"); ModelRouter.chosenRoute = nil; ModelRouter.stubAnswerCount = 0
        defer { d.removeObject(forKey: "StubAnswerModels") }
        // R2-3 — the test itself, on a synthetic kitchen-project entry (bench U1's shape): the follow-up is about it; three
        // lower-case general questions are not (fix 17 held all three: "long", "there", the opener "And").
        let kitchen = "Kitchen project. Budget: 48,000. The cabinet supplier is Nordwood; their lead time is long, about ten weeks. There is an open question about the weather window for the delivery.\nKitchen project"
        let u1 = LibrarianState.heldMention("And who is the cabinet supplier?", heldText: kitchen)
        let controls = ["how long should I boil an egg?", "is there a pharmacy open?", "And what's the weather?"]
        let held = controls.filter { LibrarianState.heldMention($0, heldText: kitchen) }
        t.row("R2-3 · the mention test: \"And who is the cabinet supplier?\" is about the kitchen entry; boil an egg / a pharmacy open / the weather are not",
              u1 && held.isEmpty && !LibrarianState.heldMention("What is the capital of France?", heldText: kitchen),
              "follow-up \(u1) · held controls \(held)")
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.split(separator: " ").count >= 2 && !store.isHidden($0) }
        var picked: (Node, String)? = nil
        for n in room {
            let text = await store.fullEntryText(nodeID: n.id)
            // a lower-case, uncommon word of 7+ letters from the entry's text (what a follow-up would ask about); an entry
            // that doesn't mention the controls' own words
            guard text.count > 400, !ComputedFacts.mentions(text, "boil"), !ComputedFacts.mentions(text, "pharmacy") else { continue }
            if let w = text.split(whereSeparator: { !$0.isLetter }).map(String.init)
                .first(where: { $0.count >= 7 && $0 == $0.lowercased() && LibrarianState.uncommonWords($0) == [$0] }) { picked = (n, w); break }
        }
        guard let (entry, word) = picked else { t.row("fix 17 · a Sample Library entry with text", false); return }
        let lib = LibrarianState(); lib.selectedScope = .corpus
        let chat = ChatSession(); lib.bindChat(chat)
        lib.chooseEntry(entry.id, chat: chat)
        await lib.groundedSend(query: "Give me three takeaways.", store: store, chat: chat)
        lib.debugLastTurn = nil; lib.debugHeldTrigger = ""
        await lib.groundedSend(query: "And what about the \(word)?", store: store, chat: chat)
        let followRead = lib.debugLastTurn?.readNodeIDs.contains(entry.id) == true
        let trigger = lib.debugHeldTrigger
        lib.debugLastTurn = nil; lib.debugHeldTrigger = ""
        await lib.groundedSend(query: "What is the capital of France?", store: store, chat: chat)
        let generalRead = lib.debugLastTurn?.readNodeIDs.contains(entry.id) == true
        t.row("fix 17 · a follow-up about what the chat holds reads it again (rank or mention); an unrelated general question doesn't",
              followRead && !generalRead, "follow-up read \(followRead) (\(trigger.isEmpty ? "-" : trigger)) · general read \(generalRead) · word \(word)")
        // R2-3 — through the real turn with the rank rule off: the follow-up is held by the MENTION test (trigger asserted);
        // the three general controls are not held.
        lib.debugHeldRankOff = true
        defer { lib.debugHeldRankOff = false }
        lib.debugLastTurn = nil; lib.debugHeldTrigger = ""
        await lib.groundedSend(query: "And what about the \(word)?", store: store, chat: chat)
        let mentionRead = lib.debugLastTurn?.readNodeIDs.contains(entry.id) == true
        let mentionTrigger = lib.debugHeldTrigger
        var controlTriggers: [String] = []
        for q in controls {
            lib.debugLastTurn = nil; lib.debugHeldTrigger = ""
            await lib.groundedSend(query: q, store: store, chat: chat)
            if !lib.debugHeldTrigger.isEmpty { controlTriggers.append("\(q) → \(lib.debugHeldTrigger)") }
        }
        t.row("R2-3 · real turn: the follow-up reads the held entry by the mention test (trigger \"mention\"); the general controls are not held",
              mentionRead && mentionTrigger == "mention" && controlTriggers.isEmpty,
              "read \(mentionRead) · trigger \(mentionTrigger.isEmpty ? "-" : mentionTrigger) · held controls \(controlTriggers) · word \(word)")
    }

    static func reviewOnStandIn(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("review: pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let savedAuto = d.object(forKey: "PlanCardAuto"), savedMode = d.object(forKey: ClaudeHand.modeKey)
        defer {
            d.set(savedAuto, forKey: "PlanCardAuto"); d.set(savedMode, forKey: ClaudeHand.modeKey)
            ChatSession.debugWhileCardWaited = nil
        }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        func has(_ b: [String: Any], _ s: String) -> Bool { allText(b).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(s) }
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 }
        var two: [(Node, String)] = []
        for n in room where two.count < 2 {
            let text = await store.readInFullText(nodeID: n.id)
            if text.count > 400 { two.append((n, String(text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ").prefix(60)))) }
        }
        guard two.count == 2 else { t.row("review: two Sample Library entries with text", false); return }
        let (a, probeA) = two[0], (b, _) = two[1]
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true

        // Fix 6 — an entry marked Private while the cost card waited is out of the request that follows the card.
        if let ka = store.nodes.firstIndex(where: { $0.id == a.id }) {
            let chat6 = ChatSession()
            await lib.groundedSend(query: "Summarise \"\(a.title)\" in two lines.", store: store, chat: chat6)
            ClaudeHand.mode = .always
            ChatSession.debugWhileCardWaited = { store.nodes[ka].isPrivate = true; store.registerCloudBoundary() }
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Summarise \"\(b.title)\" in two lines.", store: store, chat: chat6)
            ChatSession.debugWhileCardWaited = nil
            store.nodes[ka].isPrivate = false; store.registerCloudBoundary()
            d.set(savedMode, forKey: ClaudeHand.modeKey)
            let b6 = bodies().first
            t.row("fix 6 · marked Private while the card waited: re-checked after the card, sent without that exchange",
                  chat6.lastPlan != nil && b6.map { !has($0, probeA) } == true,
                  b6 == nil ? "nothing sent: \(chat6.lastError ?? "-")" : "card \(chat6.lastPlan != nil)")
        }

        // R2-7 — un-marked Private while the card waited: the re-check uses the union of the Private set at card time and now,
        // so the request can only shrink — the exchange left out when the card was shown stays out (before: it came back,
        // more sent than the card showed), and what is sent is not larger than what the card priced.
        if let ka = store.nodes.firstIndex(where: { $0.id == a.id }) {
            let chatR7 = ChatSession()
            await lib.groundedSend(query: "Summarise \"\(a.title)\" in two lines.", store: store, chat: chatR7)
            store.nodes[ka].isPrivate = true; store.registerCloudBoundary()
            ClaudeHand.mode = .always
            ChatSession.debugWhileCardWaited = { store.nodes[ka].isPrivate = false; store.registerCloudBoundary() }
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Summarise \"\(b.title)\" in two lines.", store: store, chat: chatR7)
            ChatSession.debugWhileCardWaited = nil
            store.nodes[ka].isPrivate = false; store.registerCloudBoundary()
            d.set(savedMode, forKey: ClaudeHand.modeKey)
            let bR7 = bodies().first
            let shown = chatR7.lastPlan?.card.estimate?.inputTokens
            let sent = chatR7.lastEstimate?.inputTokens
            t.row("R2-7 · un-marked Private while the card waited: the left-out exchange stays out; the request is not larger than the card showed",
                  chatR7.lastPlan != nil && bR7.map { userTexts($0).count == 1 && !has($0, probeA) } == true && (sent ?? .max) <= (shown ?? 0),
                  bR7 == nil ? "nothing sent: \(chatR7.lastError ?? "-")" : "user messages \(bR7.map { userTexts($0).count } ?? -1) · tokens sent \(sent ?? -1) ≤ shown \(shown ?? -1)")
        }

        // Fix 7 — sitting 1's centre case: question 3 brings nothing new and cites [n] from question 1 → the chip opens that
        // entry, the sidecar records the mark, and the answer isn't marked general knowledge. (The stand-in cites the [n]s it
        // finds in the last message, so the question names the number the chat gave the entry.)
        let chat7 = ChatSession()
        await lib.groundedSend(query: "Summarise \"\(a.title)\" in two lines.", store: store, chat: chat7)
        let n7 = ChatReading.shared.record(chat7.id)?.questions.first?.reads.first { $0.id == a.id }?.n
        await lib.groundedSend(query: "Thanks. What is the capital of France?", store: store, chat: chat7)
        if let n7 {
            await lib.groundedSend(query: "Remind me what [\(n7)] said, in one line.", store: store, chat: chat7)
            let a3 = chat7.messages.last { $0.role == .assistant }
            let u3 = chat7.messages.last { $0.role == .user }
            let q3 = u3.flatMap { ChatReading.shared.record(chat7.id)?.question($0.id) }
            let chip = a3?.citations?.first { $0.nodeID == a.id }
            t.row("fix 7 · question 3 brings nothing new and cites [n] from question 1: chip present, mark recorded, not general knowledge",
                  chip != nil && (q3?.marks ?? [:]).values.contains(n7) && a3?.generalKnowledge != true,
                  "chip \(chip != nil) · marks \(q3?.marks ?? [:]) · new reads \(q3?.reads.count ?? -1) · general \(a3?.generalKnowledge == true)")
        } else {
            t.row("fix 7 · question 1 recorded the entry's number", false)
        }
    }
}
#endif

#if DEBUG
/// ★ Part K — the Private check never leaves a dead end (part `privatestop` of `-CloudKeysSelfTest`; synthetic entries only).
/// Pure rows on `CloudBoundary.seal` / `ChatSession.sealDropping`; turn rows through `ChatSession.sendClaudeChat` with the
/// canned-reply seam (`debugCannedClaudeReply`: nothing leaves the device, the sealed request is kept for the row to read).
/// Rows print the rule and the place only — never the synthetic entry's title or words (they are synthetic, but the
/// rows follow the rule the app does).
extension ChatRemembersSelfTest {
    static func privateStop(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        typealias T = CloudDraft.Turn
        typealias M = ChatSession.Message
        let saved = (entries: CloudBoundary.privateEntries, pictures: CloudBoundary.privatePictures, files: CloudBoundary.privateFiles,
                     title: CloudBoundary.entryTitle, consent: CloudBoundary.hasConsent(.anthropic))
        defer {
            CloudBoundary.privateEntries = saved.entries; CloudBoundary.privatePictures = saved.pictures
            CloudBoundary.privateFiles = saved.files; CloudBoundary.entryTitle = saved.title
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
            ChatSession.debugCannedClaudeReply = nil; ChatSession.debugSentDrafts = []
        }
        CloudBoundary.recordConsent(.anthropic)
        let privID = "9E1F0C55-AAAA-BBBB-CCCC-0000000000A1"
        let title = "Lantern quay ledger"
        let privateText = "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk."
        let mark = CloudBoundary.PrivateMark(id: privID, title: title, fileNames: ["lantern-quay.pdf"], text: privateText)
        let shared = "5a1d0000shared0picture0bytes"
        let look: UInt64 = 0x0F0F_F0F0_0F0F_F0F0
        CloudBoundary.privateEntries = { [mark] }
        CloudBoundary.entryTitle = { $0 == privID ? title : nil }
        CloudBoundary.privatePictures = { CloudBoundary.PrivatePictures(sha: [shared], looks: [look], unreadable: 0,
                                                                         shaOwner: [shared: privID], lookOwner: [look: privID]) }
        CloudBoundary.privateFiles = { [:] }
        let f = CloudBoundary.fingerprints([mark])
        let privateWords = " " + CloudBoundary.normalized(privateText) + " "
        /// A row's detail may say the rule and the place; never the title or the words (checked).
        func clean(_ s: String) -> Bool {
            let l = s.lowercased()
            return !l.contains(title.lowercased()) && !l.contains("eleven lamps") && !l.contains(privID.lowercased()) && !l.contains(privID.prefix(8).lowercased())
        }

        let pubID = "pub-harbour-sketchbook"
        let pubBlock = "[1] Harbour sketchbook · authored by you · 2026-01-02 — read in full\nTide tables and gull counts for the harbour mouth."
        let pubMaterial = "ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n" + pubBlock
        func pic(_ origin: ModelPicture.Origin, node: String?, source: String, sent: String, dHash: UInt64? = nil) -> ModelPicture {
            ModelPicture(origin: origin, nodeID: node, label: origin == .attached ? "Attached picture" : "Harbour sketchbook", mediaType: "image/jpeg",
                         data: Data([7, 7, 7]), width: 1, height: 1, sourceHash: source, sentHash: sent, dHash: dHash)
        }
        func draft(_ carry: [T] = [], material: String = pubMaterial, pictures: [ModelPicture] = [], chatTyped: [String] = []) -> CloudDraft {
            var d = CloudDraft(model: "claude-sonnet-5-5", system: "You are the Librarian.",
                               messages: CloudDraft.alternating(carry + [T(role: "user", content: material + "\n\nQuestion: What does it show?",
                                                                            typed: ["What does it show?"])]),
                               maxTokens: 10, typedQuestion: "What does it show?", readEntries: [CloudReadEntry(nodeID: pubID, title: "Harbour sketchbook")])
            d.pictures = pictures
            d.chatTyped = chatTyped
            return d
        }
        func sealError(_ d: CloudDraft) async -> CloudBoundaryError? {
            do { _ = try await CloudBoundary.seal(d); return nil } catch { return error as? CloudBoundaryError }
        }

        // K1 — the cause, reproduced: Private entries are hidden from the search, but the picture check matches by
        // fingerprint, whoever's entry the picture came from. A public entry the search picked, whose picture has the same
        // bytes as a Private entry's picture (or looks the same: a re-encoded or resized copy), is caught as "a picture
        // that belongs to an entry marked Private" — and before Part K the whole request stopped, with only Retry.
        let e1 = await sealError(draft(pictures: [pic(.entry, node: pubID, source: shared, sent: "sent-pub-1")]))
        let e1clean = await sealError(draft())
        t.row("K1 · cause: a search pick's picture with the same bytes as a Private entry's picture is caught by fingerprint (the pick itself is public; its text passes)",
              e1?.isPrivatePicture == true && e1?.hit?.rule == .pictureByte && e1?.hit?.entryID == privID && e1clean == nil,
              e1?.hit?.line ?? "not caught")
        let e1b = await sealError(draft(pictures: [pic(.entry, node: pubID, source: "other-bytes", sent: "sent-pub-2", dHash: look ^ 0b1)]))
        t.row("K1 · cause: the same picture re-encoded or resized (another file, the same look) is caught by its look, owner the Private entry",
              e1b?.hit?.rule == .pictureLook && e1b?.hit?.entryID == privID, e1b?.hit?.line ?? "not caught")
        var carriedPic = T(role: "user", content: "Question: Earlier?", typed: ["Earlier?"], sourceIDs: [UUID()])
        carriedPic.pictures = [pic(.entry, node: pubID, source: shared, sent: "sent-pub-3")]
        let e1c = await sealError(draft([carriedPic, T(role: "assistant", content: "A harbour.")], material: ""))
        t.row("K1 · cause: the same picture carried from earlier in the chat is caught the same way, on every later request (placed in its message)",
              e1c?.hit?.rule == .pictureByte && e1c?.hit?.messageIndex == 0, e1c?.hit?.line ?? "not caught")

        // K2 — pure: sealDropping leaves out a pick's block, a carried packet's entry, a tool's result.
        let privBlock = "[2] Pier notes · authored by you · 2026-01-01 — read in full\n" + privateText
        let twoBlocks = "ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n" + pubBlock + "\n\n———\n\n" + privBlock
        let w0 = ChatSession.PrivateWork(carry: [], material: twoBlocks, facts: ClaudeChat.TurnFacts(), question: "What do they say?", pictures: [],
                                         citations: [.init(index: 1, nodeID: pubID, title: "Harbour sketchbook", snippet: ""),
                                                     .init(index: 2, nodeID: "pub-pier", title: "Pier notes", snippet: "")],
                                         packetReads: [CloudReadEntry(nodeID: pubID, title: "Harbour sketchbook"), CloudReadEntry(nodeID: "pub-pier", title: "Pier notes")],
                                         reads: [.init(id: pubID, whole: true, n: 1, at: 0), .init(id: "pub-pier", whole: true, n: 2, at: 0)])
        func make(_ w: ChatSession.PrivateWork) -> CloudDraft {
            CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(w.carry + [w.lastTurn]), maxTokens: 10,
                       typedQuestion: w.question, readEntries: w.packetReads)
        }
        let r2 = try? await ChatSession.sealDropping(w0, make: make)
        t.row("K2 · a first-pass pick whose text repeats a Private entry's words: that entry's block is left out, the other stays, the request goes",
              r2 != nil && r2!.work.material.contains("Tide tables") && !r2!.work.material.contains("eleven lamps")
                && r2!.work.packetReads.map(\.nodeID) == [pubID] && r2!.leftOut.first?.place == .thisTurn && r2!.leftOut.first?.entryID == privID,
              r2.map { $0.leftOut.map(\.line).joined(separator: " | ") } ?? "stopped")
        // Walk fix g1 — the receipt under that answer agrees with "What it read": 2 read in full before, 1 after the left-out.
        let rr2 = ChatSession.receiptAfterLeftOut(.init(readInFull: 2, skimmed: 0, partial: false, readTitles: ["Harbour sketchbook", "Pier notes"]),
                                                  before: w0.reads, after: r2?.work.reads ?? [], kept: r2?.work.packetReads ?? [])
        t.row("walk fix g1 · the receipt counts what went: \"Read 2 entries in full\" becomes 1 (\"Harbour sketchbook\") when the check leaves one out, matching What it read",
              rr2?.readInFull == 1 && rr2?.readTitles == ["Harbour sketchbook"] && (r2?.work.packetReads.count ?? 0) == 1,
              "readInFull \(rr2?.readInFull ?? -1) · titles \(rr2?.readTitles ?? []) · what it read \(r2?.work.packetReads.count ?? -1)")
        let carriedPacket = T(role: "user", content: twoBlocks + "\n\n(Today is Monday, January 5, 2026. This message carries 2 entries read in full.)\n\nQuestion: Earlier?",
                              typed: ["Earlier?"], sourceIDs: [UUID()])
        var wc = ChatSession.PrivateWork(carry: [carriedPacket, T(role: "assistant", content: "Tides.", sourceIDs: [UUID()])], material: "",
                                         facts: ClaudeChat.TurnFacts(), question: "And now?", pictures: [], citations: [], packetReads: [], reads: [])
        wc.facts.entriesWhole = 0
        let rc = try? await ChatSession.sealDropping(wc, make: make)
        t.row("K2 · a carried packet holding a Private entry's words: that entry is cut from it (by number), the rest of the chat goes",
              rc != nil && rc!.work.carry[0].content.contains("Tide tables") && !rc!.work.carry[0].content.contains("eleven lamps")
                && rc!.leftOut.first?.place == .carried, rc.map { $0.leftOut.map(\.line).joined(separator: " | ") } ?? "stopped")
        var results: [[String: Any]] = [["type": "tool_result", "tool_use_id": "t1", "content": "[3] Pier notes\n" + privateText],
                                        ["type": "tool_result", "tool_use_id": "t2", "content": "[4] Garden diary\nTomatoes want staking."]]
        let toolHits = await ClaudeLoopState.leaveOutPrivateResults(&results, ownWords: [])
        t.row("K2 · a tool's result holding a Private entry's words is replaced by a line saying so; the other result goes",
              toolHits.count == 1 && toolHits[0].place == .toolResult && (results[0]["content"] as? String) == ClaudeLoopState.leftOutResultText
                && (results[1]["content"] as? String)?.contains("Tomatoes") == true, toolHits.map(\.line).joined(separator: " | "))

        // K5 — fewer false stops, by rule.
        let echoTyped = "Remind me: the ferry keeper counts eleven lamps along the quay, right?"
        let echo = T(role: "assistant", content: "Yes: the ferry keeper counts eleven lamps along the quay.")
        let carriedEcho = await sealError(draft([T(role: "user", content: echoTyped, typed: [echoTyped]), echo], material: ""))
        let leftOutEcho = await sealError(draft([T(role: "user", content: "Next?", typed: ["Next?"]), echo], material: "", chatTyped: [echoTyped]))
        let notHis = await sealError(draft([T(role: "user", content: "Next?", typed: ["Next?"]), echo], material: ""))
        t.row("K5a · an answer echoing his own earlier typing passes — carried, or left out of the request (his typing in this chat); words he never typed still stop",
              carriedEcho == nil && leftOutEcho == nil && notHis?.hit?.place == .answer,
              "carried \(carriedEcho?.hit?.line ?? "passes") · left out \(leftOutEcho?.hit?.line ?? "passes") · control \(notHis?.hit?.line ?? "passes")")
        let common = [CloudBoundary.PrivateMark(id: "9E1F0C55-0000-0000-0000-0000000000B1", title: "Weekly notes", fileNames: [], text: ""),
                      CloudBoundary.PrivateMark(id: "9E1F0C55-0000-0000-0000-0000000000B2", title: "Notes for the week", fileNames: [], text: ""),
                      CloudBoundary.PrivateMark(id: "9E1F0C55-0000-0000-0000-0000000000B3", title: "My weekly notes", fileNames: [], text: "")]
        let fc = CloudBoundary.fingerprints(common)
        let commonHit = CloudBoundary.findPrivate(in: ["Here are your notes for the week: my weekly notes, and the weekly notes from May."], exempt: nil, fingerprints: fc)
        CloudBoundary.privateEntries = { common }
        var searchKept = false
        if case .failure = await CloudBoundary.checkOutbound(name: AgentTools.webSearch, arguments: ["query": "notes for the week template"], ownWords: []) { searchKept = true }
        CloudBoundary.privateEntries = { [mark] }
        t.row("K5b · a common title (\"Weekly notes\", \"Notes for the week\", \"My weekly notes\") in an answer doesn't stop; the search-words title rule (fix 3) still keeps it from a search",
              commonHit == nil && searchKept, "material \(commonHit ?? "passes") · search kept \(searchKept)")
        // The true match still stops: an answer by one of his own models that had read the Private entry, in a chat moved
        // to Claude, quoting its distinctive title or six words of it.
        func ownModel(_ text: String) -> M {
            var a = M(role: .assistant, text: text)
            a.provenance = ChatProvenance(route: .host, model: "qwen3.5:9b", name: "Qwen 3.5 9B", library: true)
            return a
        }
        let q0 = M(role: .user, text: "What's in my notes this week?")
        let noLedger = CloudLedgerSnapshot(packets: [:], answerReads: [:])
        func historyDraft(_ a: M) -> CloudDraft {
            let h = ChatSession.claudeHistory([q0, a], record: nil, privateIDs: [], deletedIDs: [], ledger: noLedger)
            return draft(h.turns, material: "", chatTyped: [q0.text])
        }
        let byTitle = await sealError(historyDraft(ownModel("Your Lantern quay ledger has three new lines.")))
        let byWords = await sealError(historyDraft(ownModel("It says the keeper counts eleven lamps along the quay.")))
        t.row("K5 · control: his own model's answer quoting a distinctive Private title, or six words of it, still stops (in an earlier answer)",
              byTitle?.hit?.rule == .title && byTitle?.hit?.place == .answer && byWords?.hit?.rule == .words && byWords?.hit?.place == .answer,
              "title \(byTitle?.hit?.line ?? "passed") · words \(byWords?.hit?.line ?? "passed")")
        _ = f

        // Turn rows: the real Claude turn (sendClaudeChat), with the canned reply — nothing leaves the device.
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        guard case .anthropic = ModelRouter.active else {
            t.row("privatestop · the Claude route is ready for the turn rows (run with -DebugAnthropicKey)", false); return
        }
        ChatSession.debugCannedClaudeReply = "Here is the answer."
        ChatSession.debugSentDrafts = []
        func turn(_ q: String) -> ChatSession.ClaudeTurn { ChatSession.ClaudeTurn(displayText: q, opening: "You are the Librarian.", web: false) }

        // K2 — a search pick's picture that is a Private entry's picture: the request goes without it, the text stays, the
        // note is recorded with the question.
        let chat2 = ChatSession()
        var t2 = turn("What does the harbour sketchbook show?")
        t2.material = pubMaterial
        t2.citations = [.init(index: 1, nodeID: pubID, title: "Harbour sketchbook", snippet: "")]
        t2.packetReads = [CloudReadEntry(nodeID: pubID, title: "Harbour sketchbook")]
        t2.reads = [.init(id: pubID, whole: true, n: 1, at: 0)]
        t2.pictures = [pic(.entry, node: pubID, source: shared, sent: "sent-pub-4")]
        t2.facts.entriesWhole = 1; t2.facts.pictures = t2.pictures
        let before2 = ChatSession.debugSentDrafts.count
        await chat2.sendClaudeChat(t2)
        let d2 = ChatSession.debugSentDrafts.count > before2 ? ChatSession.debugSentDrafts.last : nil
        let q2 = chat2.messages.first { $0.role == .user }
        let rec2 = q2.flatMap { ChatReading.shared.record(chat2.id)?.question($0.id) }
        let a2 = chat2.messages.last { $0.role == .assistant }
        t.row("K2 · a search pick's picture that is a Private entry's picture: sent without it (the entry's text kept), the note recorded under the answer",
              d2 != nil && d2!.allPictures.isEmpty && d2!.messages.last?.content.contains("Tide tables") == true && rec2?.leftOut == [privID]
                && a2 != nil && ChatReading.shared.question(answering: a2!.id, chat: chat2.id)?.leftOut?.count == 1
                && chat2.lastError == nil && chat2.privateStop == nil
                && PrivateLeftOutLine.line(items: 1, entries: 1) == "Left out 1 item from an entry marked Private",
              d2 == nil ? "nothing sent: \(chat2.privateStop?.hit.line ?? chat2.lastError ?? "-")" : "pictures \(d2!.allPictures.count) · left out \(rec2?.leftOut?.count ?? 0)")

        // K3 — a picture he attached that is a Private entry's picture: the stop names the entry, offers both ways on, no Retry.
        let chat3 = ChatSession()
        chat3.resendHandler = { [weak chat3] q in await chat3?.sendClaudeChat(turn(q)) }   // as the Librarian: the attachment was taken once
        var t3 = turn("What is in this picture?")
        t3.pictures = [pic(.attached, node: nil, source: shared, sent: "sent-att-1")]
        t3.facts.pictures = t3.pictures
        let before3 = ChatSession.debugSentDrafts.count
        await chat3.sendClaudeChat(t3)
        let stop3 = chat3.privateStop
        let sent3 = ChatSession.debugSentDrafts.count > before3
        t.row("K3 · an attached picture that is a Private entry's picture stops: the entry named (on screen), \"Continue without it\" and \"Open the entry\", no Retry",
              !sent3 && stop3?.hit.entryID == privID && stop3?.headline.contains(title) == true && stop3?.canContinue == true
                && stop3?.entryID == privID && stop3?.wayOn == .resend,
              (stop3.map { "\($0.hit.line) · way on \($0.wayOn == .resend ? "ask again without it" : "other")" } ?? "no stop") + (sent3 ? " · SENT" : ""))
        await chat3.continueWithoutPrivate()
        let d3 = ChatSession.debugSentDrafts.count > before3 ? ChatSession.debugSentDrafts.last : nil
        t.row("K3 · \"Continue without it\" asks again without the attached picture, and it goes",
              d3 != nil && d3!.allPictures.isEmpty && chat3.privateStop == nil && chat3.messages.filter { $0.role == .user }.count == 1,
              d3 == nil ? "nothing sent: \(chat3.privateStop?.hit.line ?? chat3.lastError ?? "-")" : "sent, pictures \(d3!.allPictures.count)")

        // K4 — fault 2: a chat (made on fix-up 2's build: no sidecar record) whose earlier answer, by his own model, quotes six
        // words of a Private entry. The next send stops once, naming the entry; "Continue without it" leaves that exchange
        // out from then on (it stays on screen, marked) and the send goes; the next one goes too.
        let chat4 = ChatSession()
        let q41 = M(role: .user, text: "What did the ferry log say?")
        let a41 = ownModel("It says the keeper counts eleven lamps along the quay before dusk.")
        let q42 = M(role: .user, text: "Thanks. And the weather tomorrow?")
        var a42 = M(role: .assistant, text: "Sunny, light wind.")
        a42.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
        chat4.replaceMessagesForCopies([q41, a41, q42, a42])
        chat4.resendHandler = { [weak chat4] q in await chat4?.sendClaudeChat(turn(q)) }
        let noRecord = ChatReading.shared.record(chat4.id) == nil
        let before4 = ChatSession.debugSentDrafts.count
        await chat4.sendClaudeChat(turn("What should I pack for the trip?"))
        let stop4 = chat4.privateStop
        let sent4 = ChatSession.debugSentDrafts.count > before4
        let excluded: [UUID] = { if case .exclude(let ids)? = stop4?.wayOn { return ids } else { return [] } }()
        let matched4 = stop4?.hit.matched ?? ""
        t.row("K4 · a chat stuck on fix-up 2's build: the send stops once, naming the entry and the six words (on screen); the way on leaves that exchange out",
              noRecord && !sent4 && stop4?.hit.place == .answer && stop4?.hit.entryID == privID && stop4?.headline.contains(title) == true
                && matched4.split(separator: " ").count == 6 && privateWords.contains(" " + matched4 + " ")
                && Set(excluded) == [q41.id, a41.id] && stop4?.detail?.contains(matched4) == true,
              (stop4?.hit.line ?? "no stop") + " · leaves out \(excluded.count) messages" + (sent4 ? " · SENT" : ""))
        await chat4.continueWithoutPrivate()
        let d4 = ChatSession.debugSentDrafts.count > before4 ? ChatSession.debugSentDrafts.last : nil
        let text4 = d4.map { $0.messages.map(\.content).joined(separator: "\n") } ?? ""
        let before4b = ChatSession.debugSentDrafts.count
        await chat4.sendClaudeChat(turn("And a packing list for two days?"))
        let d4b = ChatSession.debugSentDrafts.count > before4b ? ChatSession.debugSentDrafts.last : nil
        t.row("K4 · \"Continue without it\": the send goes without that exchange (on screen it stays, marked \"Not sent to Claude…\"), and so does the next",
              d4 != nil && !text4.contains("eleven lamps") && !text4.contains(q41.text) && text4.contains("Sunny")
                && chat4.messages.contains { $0.id == a41.id } && chat4.isNotSentToClaude(a41.id) && chat4.privateStop == nil && d4b != nil,
              d4 == nil ? "nothing sent: \(chat4.privateStop?.hit.line ?? chat4.lastError ?? "-")" : "sent · next \(d4b != nil ? "sent" : "stopped")")

        // K6 — the log: one line per stop and per thing left out, with the rule and where; never words, the entry or its id.
        let lines = PrivateCheckLog.recent
        let stopped = lines.filter { $0.contains("stopped") }, leftOutLines = lines.filter { $0.contains("left out") }
        let described = [String(describing: CloudBoundaryError.privateContent(stop4?.hit ?? .init(rule: .words, place: .answer))),
                         WalkAway.describe(SealStopped(error: .privatePicture(stop3?.hit ?? .init(rule: .pictureByte, place: .picture)), wayOn: .resend))]
        t.row("K6 · every stop and every left-out item logs one line with the rule and where, and no words, entry or id (the error's description too)",
              !stopped.isEmpty && !leftOutLines.isEmpty && lines.allSatisfy { $0.contains("rule=") && $0.contains("where=") && clean($0) }
                && described.allSatisfy(clean),
              "\(stopped.count) stopped · \(leftOutLines.count) left out · e.g. \(stopped.last.map { String($0.dropFirst(9)) } ?? "-")")
        for c in [chat2, chat3, chat4] { ChatReading.shared.removeChat(c.id) }
    }
}
/// The reviewer's third pass (s65, R3-1 … R3-8): part `review3` of `-CloudKeysSelfTest` (also at the end of `review`).
/// Synthetic entries only; no row needs the network (turn rows use the canned-reply seam).
extension ChatRemembersSelfTest {
    static func reviewR3(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        typealias M = ChatSession.Message
        // R3-1 — a Claude question keeps modelText on every question; only one that sent library material is a library
        // turn. Before: every Claude turn read as a library turn, so a web follow-up on Apple / the server lost its subject.
        let cloud = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
        let q1 = M(role: .user, text: "Has Mr. Beast ever been to Antarctica?",
                   modelText: "(Today is Sunday, December 27, 2026. " + ClaudeChat.libraryOnNothingSentLine + ")\n\nQuestion: Has Mr. Beast ever been to Antarctica?")
        var a1 = M(role: .assistant, text: "Yes, he filmed there in 2023 [1]."); var p1 = cloud; p1.web = true; a1.provenance = p1
        let q2 = M(role: .user, text: "What's in my harbour notebook?", modelText: "ENTRIES READ IN FULL:\n[2] Harbour notebook …\n\nQuestion: What's in my harbour notebook?")
        var a2 = M(role: .assistant, text: "Tide tables [2]."); var p2 = cloud; p2.library = true; a2.provenance = p2
        let q3 = M(role: .user, text: "And the gulls?", modelText: "Some of your notes… [1] Harbour notebook — read in full\nQuestion: And the gulls?")
        var a3 = M(role: .assistant, text: "Eleven gulls."); a3.provenance = ChatProvenance(route: .host, model: "qwen3:4b", name: "Qwen3 4B")
        let admitted = AppleWebGrounding.admittedTurns([q1, a1, q2, a2, q3, a3]).map(\.question)
        t.row("R3-1 · a Claude question with modelText but no library material is a web turn (its subject carries); a Claude turn with material and a small model's packet are not",
              admitted == [q1.text], "\(admitted)")

        // R3-2 — an answer finished while away records what the check left out (the line under it), and a stop while away
        // is the Part K banner (the entry named, Continue without it), not a plain failure. Before: neither.
        let away = ChatSession()
        away.debugAppendUser("What's in the harbour notebook?")
        away.debugAppendAssistant("Tide tables…")
        let answerID = away.messages.last!.id
        _ = away.walkAwayDeliver(messageID: answerID, text: "Tide tables and gull counts.", usage: nil, model: "claude-sonnet-5-5",
                                 candidates: [], leftOut: ["r3-private-entry"])
        let line = ChatReading.shared.question(answering: answerID, chat: away.id)?.leftOut
        t.row("R3-2 · an answer finished while away carries the \"Left out … marked Private\" line (left-out entries recorded with its question)",
              line == ["r3-private-entry"], "\(line ?? [])")
        let stopChat = ChatSession()
        stopChat.debugAppendUser("And the gulls?")
        stopChat.debugAppendAssistant("Eleven")
        let stopID = stopChat.messages.last!.id
        stopChat.walkAwayStoppedPrivate(messageID: stopID, hit: CloudBoundary.Hit(rule: .readEntry, place: .toolResult,
                                                                                    entryID: "r3-private-entry", entryTitle: "Synthetic pier notes"))
        t.row("R3-2 · a Private stop while away shows on return as the Part K banner: the entry named, a way on (Continue), the answer so far kept",
              stopChat.privateStop?.entryID == "r3-private-entry" && stopChat.privateStop?.canContinue == true
                && stopChat.messages.last?.stopped == .leftApp && stopChat.messages.last?.text == "Eleven",
              "\(stopChat.privateStop?.headline ?? "no banner")")
        for c in [away, stopChat] { ChatReading.shared.removeChat(c.id) }

        // R3-3 — a stop belongs to the question it stopped, on Claude: a newer question (any route) makes it stale — not shown,
        // and its Continue writes nothing and asks nothing. Before: it stayed over a small model's answer and Continue acted.
        let savedRoute = ModelRouter.chosenRoute
        ModelRouter.chosenRoute = .claude
        let st = ChatSession()
        st.debugAppendUser("What does the pier log say?")
        st.debugAppendAssistant("The pier")
        st.walkAwayStoppedPrivate(messageID: st.messages.last!.id, hit: CloudBoundary.Hit(rule: .words, place: .answer, entryID: "r3-private-entry",
                                                                                            entryTitle: "Synthetic pier notes", messageIndex: 0))
        let current = st.currentPrivateStop != nil
        st.debugAppendUser("And the harbour? (asked on a small model)")
        st.debugAppendAssistant("The harbour is calm.")
        let stale = st.currentPrivateStop == nil
        if stale { await st.continueWithoutPrivate() }
        let nothingWritten = (ChatReading.shared.record(st.id)?.dropped ?? []).isEmpty && st.privateStop == nil && !st.isStreaming
        ModelRouter.chosenRoute = savedRoute
        t.row("R3-3 · a Private stop is current only for its own question on Claude; after a newer question it isn't shown and Continue does nothing but clear it",
              current && stale && nothingWritten, "current \(current) · stale \(stale) · nothing written \(nothingWritten)")
        ChatReading.shared.removeChat(st.id)

        // R3-4 — every stop names its entry: a file (the owner per hash), a picture from an entry the request doesn't read
        // (that entry), and the system prompt is never a dead end (it isn't scanned: AirPad's text and the user's own typing).
        do {
            let saved4 = (entries: CloudBoundary.privateEntries, files: CloudBoundary.privateFiles, title: CloudBoundary.entryTitle,
                          consent: CloudBoundary.hasConsent(.anthropic))
            defer {
                CloudBoundary.privateEntries = saved4.entries; CloudBoundary.privateFiles = saved4.files; CloudBoundary.entryTitle = saved4.title
                if !saved4.consent { CloudBoundary.withdrawConsent(.anthropic) }
            }
            CloudBoundary.recordConsent(.anthropic)
            let pid = "r3-private-quay-deeds"
            let words = "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk."
            CloudBoundary.privateEntries = { [CloudBoundary.PrivateMark(id: pid, title: "Synthetic quay deeds ledger", fileNames: [], text: words)] }
            CloudBoundary.privateFiles = { ["r3-sha-deeds": pid] }
            CloudBoundary.entryTitle = { $0 == pid ? "Synthetic quay deeds ledger" : ($0 == "r3-public-sketch" ? "Synthetic harbour sketch" : nil) }
            func draft4(system: String = "s") -> CloudDraft {
                CloudDraft(model: "claude-sonnet-5-5", system: system, messages: [.init(role: "user", content: "Question: What is in it?", typed: ["What is in it?"])],
                           maxTokens: 10, typedQuestion: "What is in it?", readEntries: [])
            }
            func stopOf(_ d: CloudDraft) async -> CloudBoundary.Hit? {
                do { _ = try await CloudBoundary.seal(d); return nil } catch { return (error as? CloudBoundaryError)?.hit }
            }
            var withFile = draft4()
            withFile.documents = [ModelDocument(name: "r3-deeds.pdf", kind: .pdf, data: Data([1, 2, 3]), text: "", pageCount: 1, sha256: "r3-sha-deeds")]
            let fileHit = await stopOf(withFile)
            var withPic = draft4()
            withPic.pictures = [ModelPicture(origin: .entry, nodeID: "r3-public-sketch", label: "Synthetic harbour sketch", mediaType: "image/jpeg",
                                             data: Data([9, 9]), width: 1, height: 1, sourceHash: "r3-src", sentHash: "r3-sent", dHash: nil)]
            let picHit = await stopOf(withPic)
            let systemHit = await stopOf(draft4(system: "You are the Librarian. The user has told you how they'd like you to sound — follow it: counts eleven lamps along the quay before the fog"))
            t.row("R3-4 · a stop on a Private entry's file names that entry; one on a picture from an entry the request doesn't read names that entry",
                  fileHit?.entryID == pid && fileHit?.entryTitle == "Synthetic quay deeds ledger"
                    && picHit?.rule == .listing && picHit?.entryID == "r3-public-sketch" && picHit?.entryTitle == "Synthetic harbour sketch",
                  "file \(fileHit?.entryTitle ?? "unnamed") · picture \(picHit?.entryTitle ?? "unnamed")")
            t.row("R3-4 · the system prompt (AirPad's text + the user's own standing voice) is never a dead-end stop",
                  systemHit == nil, systemHit.map { "stopped: \($0.line)" } ?? "sealed")
        }

        // R3-5 — the user's own typing is compared per message: a six-word run of a Private entry that only appears across the
        // end of one typed message and the start of the next is not his typing (caught); typed whole in one message, it is.
        do {
            let fp = CloudBoundary.fingerprints([CloudBoundary.PrivateMark(id: "r3-own", title: "Synthetic lamp ledger notes", fileNames: [],
                                                                            text: "The ferry keeper counts eleven lamps along the quay before dusk.")])
            let material = "A note: counts eleven lamps along the quay before the bell."
            let split = CloudBoundary.matchPrivate(in: [material], exempt: nil, ownWords: ["I wonder who counts eleven", "lamps along the quay today"], fingerprints: fp)
            let whole = CloudBoundary.matchPrivate(in: [material], exempt: nil, ownWords: ["He counts eleven lamps along the quay before the bell"], fingerprints: fp)
            t.row("R3-5 · a Private run spanning two typed messages is not the user's typing (caught); typed in one message it is (passes)",
                  split != nil && whole == nil, "split \(split?.rule.rawValue ?? "passed") · whole \(whole?.rule.rawValue ?? "passed")")
        }

        // R3-6 — a carried packet's cut is kept (sidecar): the next request carries it cut and leaves nothing out again (the
        // line shows once). An attached text file's question is never cut to "as typed" without asking: it stops.
        do {
            let saved6 = (entries: CloudBoundary.privateEntries, consent: CloudBoundary.hasConsent(.anthropic))
            defer { CloudBoundary.privateEntries = saved6.entries; if !saved6.consent { CloudBoundary.withdrawConsent(.anthropic) } }
            CloudBoundary.recordConsent(.anthropic)
            let words = "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk."
            CloudBoundary.privateEntries = { [CloudBoundary.PrivateMark(id: "r3-priv6", title: "Synthetic lamp count ledger", fileNames: [], text: words)] }
            let q1 = UUID()
            let packet = "ENTRIES READ IN FULL (the complete text of your most relevant entries — answer from these):\n"
                + "[1] Harbour diary · authored by you · 2026-01-01 — read in full\nTide tables and gull counts for the harbour mouth."
                + "\n\n———\n\n[2] Pier copy · authored by you · 2026-01-02 — read in full\n" + words
                + "\n\n(Today is Monday, January 5, 2026. This message carries 2 entries read in full.)\n\nQuestion: What do they say?"
            let ans = "Tides and gulls [1]."
            func make6(_ w: ChatSession.PrivateWork) -> CloudDraft {
                CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(w.carry + [w.lastTurn]),
                           maxTokens: 10, typedQuestion: "And now?", readEntries: [])
            }
            func work6(_ carry: [CloudDraft.Turn]) -> ChatSession.PrivateWork {
                ChatSession.PrivateWork(carry: carry, material: "", facts: ClaudeChat.TurnFacts(), question: "And now?", pictures: [],
                                        citations: [], packetReads: [], reads: [])
            }
            let first = try? await ChatSession.sealDropping(work6([.init(role: "user", content: packet, typed: ["What do they say?"], sourceIDs: [q1]),
                                                                  .init(role: "assistant", content: ans)]), make: make6)
            let recorded = first?.work.carriedCuts == [ChatSession.PrivateWork.CarriedCut(question: q1, number: 2)]
            let mq = M(id: q1, role: .user, text: "What do they say?", modelText: packet)
            var ma = M(role: .assistant, text: ans); ma.provenance = cloud
            var rec6 = ChatReadingRecord(id: UUID().uuidString)
            var q6 = ChatReadingRecord.Question(id: q1.uuidString, reads: [.init(id: "e-diary", whole: true, n: 1, at: 0), .init(id: "e-pier", whole: true, n: 2, at: 0)],
                                                answer: ma.id.uuidString)
            q6.cut = [2]
            rec6.questions = [q6]
            let carried = ChatSession.claudeHistory([mq, ma], record: rec6, privateIDs: [], deletedIDs: [],
                                                    ledger: CloudLedgerSnapshot(packets: [:], answerReads: [:]))
            let applied = carried.turns.first.map { !$0.content.contains("eleven lamps") && $0.content.contains("Tide tables") } == true
            let again = try? await ChatSession.sealDropping(work6(carried.turns), make: make6)
            t.row("R3-6 · a carried packet's cut is recorded and kept: the next request carries it cut and leaves nothing out again (the line shows once)",
                  recorded && applied && again != nil && again?.leftOut.isEmpty == true,
                  "recorded \(recorded) · applied \(applied) · left out again \(again?.leftOut.count ?? -1)")
            let qf = UUID()
            var wf = work6([.init(role: "user", content: "THE ATTACHED FILE (notes.txt):\n" + words + "\n\nQuestion: Summarise it.", typed: ["Summarise it."], sourceIDs: [qf]),
                            .init(role: "assistant", content: "A summary.")])
            wf.fileQuestions = [qf]
            var stoppedFile = false
            do { _ = try await ChatSession.sealDropping(wf, make: make6) } catch { stoppedFile = error is SealStopped }
            t.row("R3-6 · an earlier question's attached text file holding a Private match stops and asks (never cut to as-typed silently)", stoppedFile)
        }

        // R3-7 — a sticky set-aside question that goes as typed (R2-1: its entry isn't on this device yet) stays in the sticky
        // list. Before: it dropped out, and the sidecar's list was rewritten without it.
        do {
            let qa = UUID()
            let mq = M(id: qa, role: .user, text: "Summarise the oyster notes.",
                       modelText: "ENTRIES READ IN FULL:\n[1] Oyster notes · authored by you · 2026-01-01 — read in full\noyster beds need cold water\n\n(Today is Monday, January 5, 2026. This message carries 1 entry read in full.)\n\nQuestion: Summarise the oyster notes.")
            var ma = M(role: .assistant, text: "Cold water [1]."); ma.provenance = cloud
            var rec7 = ChatReadingRecord(id: UUID().uuidString)
            rec7.questions = [ChatReadingRecord.Question(id: qa.uuidString, reads: [.init(id: "e-oyster", whole: true, n: 1, at: 0)], answer: ma.id.uuidString)]
            rec7.setAside = [ChatSession.claudeAsidePrefix + qa.uuidString]
            let c7 = ChatSession.claudeHistory([mq, ma], record: rec7, privateIDs: [], deletedIDs: [],
                                               ledger: CloudLedgerSnapshot(packets: [:], answerReads: [:]), onDevice: ["e-other"])
            t.row("R3-7 · a sticky set-aside question that goes as typed stays in the sticky set-aside list",
                  c7.setAside.contains(qa) && c7.turns.first?.content == mq.text, "set aside \(c7.setAside.count)")
        }

        // s66 fix 4 — a Claude turn whose sidecar question read entries (sent, or by Claude's tools) is a library turn even
        // when its answer carries no mark (a kept partial after a tool read). Before: admitted, so its words fed a web search.
        do {
            let q4 = M(role: .user, text: "What's in the pier ledger?",
                       modelText: "(Today is Sunday, December 27, 2026. " + ClaudeChat.libraryOnNothingSentLine + ")\n\nQuestion: What's in the pier ledger?")
            var a4 = M(role: .assistant, text: "The ledger lists", isPartial: true); a4.provenance = cloud
            let without = AppleWebGrounding.admittedTurns([q1, a1, q4, a4]).map(\.question)
            let with = AppleWebGrounding.admittedTurns([q1, a1, q4, a4], libraryQuestions: [q4.id]).map(\.question)
            let side = ChatSession()
            ChatReading.shared.noteToolReads(chat: side.id, question: q4.id, reads: [.init(id: "s66-pier", whole: true, n: 1, at: 0)])
            let found = AppleWebGrounding.sidecarLibraryQuestions(side)
            ChatReading.shared.removeChat(side.id)
            t.row("s66-4 · a Claude turn whose question read entries by tool (sidecar) is a library turn though its kept partial has no mark",
                  without == [q1.text, q4.text] && with == [q1.text] && found == [q4.id], "admitted \(with) · sidecar \(found.count)")
        }

        // s66 fix 5 — "Continue without it" after a stop while away (the answer so far kept, so the exchange is answered)
        // actually asks the question again. Before: `retryLastUserTurn` rejected it and nothing was asked.
        do {
            let savedRoute5 = ModelRouter.chosenRoute
            ModelRouter.chosenRoute = .claude
            let c5 = ChatSession()
            c5.debugAppendUser("And the gulls?")
            c5.debugAppendAssistant("Eleven")
            c5.walkAwayStoppedPrivate(messageID: c5.messages.last!.id, hit: CloudBoundary.Hit(rule: .readEntry, place: .toolResult,
                                                                                              entryID: "r3-private-entry", entryTitle: "Synthetic pier notes"))
            var asked: [String] = []
            c5.resendHandler = { asked.append($0) }
            let banner = c5.currentPrivateStop != nil
            await c5.continueWithoutPrivate()
            t.row("s66-5 · \"Continue without it\" after a stop while away asks the question again (not only canContinue)",
                  banner && asked == ["And the gulls?"] && c5.privateStop == nil,
                  "banner \(banner) · asked \(asked)")
            ChatReading.shared.removeChat(c5.id)
            ModelRouter.chosenRoute = savedRoute5
        }

        // s66 fix 6 — "Ask without them" (library on) keeps the pre-Part-L sentence: no invitation to search.
        var f6 = ClaudeChat.TurnFacts(); f6.withoutLibrary = true
        let l6 = ClaudeChat.turnLine(f6), plain6 = ClaudeChat.turnLine(ClaudeChat.TurnFacts())
        t.row("s66-6 · an \"Ask without them\" turn line says it carries nothing new, without the search-if-needed line; a plain turn keeps it",
              l6.contains("carries nothing new from the library") && !l6.contains(ClaudeChat.libraryOnNothingSentLine)
                && plain6.contains(ClaudeChat.libraryOnNothingSentLine), l6)
    }
}

/// ★ Part L (L4) — the measurement harness for Claude's first pass (`-FirstPassSelfTest`, or part `firstpass` of
/// `-CloudKeysSelfTest`). Against the bundled Sample Library plus four synthetic fiction-like entries written here (a
/// tabletop character sketch, a short-story outline, a worldbuilding note, a session recap), it runs the Claude first
/// pass's DECISION ONLY (`LibrarianState.claudeFirstPass`: the phone's search, the boundary, Part L's rule; no model
/// call, nothing leaves the device) for 36 messages — 14 conversation, 10 general, 12 that refer to the user's things —
/// plus 2 edge rows that are reported but not counted. Each message runs under the new rule and the old one (the
/// switch off), each in a fresh chat. One line per message: category, decision, entries sent (Sample / synthetic titles),
/// the scores that matter. The rows PASS when the new rule sends nothing for any conversation or general message, and
/// reports how many messages about his things sent the right entry, and which were missed (amend 12-27d §4).
/// Needs `-SampleSeedDemo -EmbedCPUOnly` (the Simulator's embedder returns zeros without it: the control row says so).
@MainActor
enum FirstPassSelfTest {
    enum Category: String { case conversation = "conv", general = "general", own = "own", edge = "edge" }
    enum Expect { case none, title(String), window }
    struct Case { let id: String; let cat: Category; let q: String; let expect: Expect }

    static let cases: [Case] = [
        // Conversation: story development, an idea being bounced around, small talk sharing words with an entry.
        .init(id: "C1", cat: .conversation, q: "I'm developing a story about a half-orc ranger who lost his brother in a border war. What could his central flaw be?", expect: .none),
        .init(id: "C2", cat: .conversation, q: "Bouncing an idea: a lighthouse keeper starts getting letters from someone who drowned fifty years ago. Where could the middle go?", expect: .none),
        .init(id: "C3", cat: .conversation, q: "What if the villain turns out to be the narrator's sister? Is that too obvious a twist?", expect: .none),
        .init(id: "C4", cat: .conversation, q: "For my campaign, the party is about to reach a drowned city in the marshes. How do I make the arrival feel eerie?", expect: .none),
        .init(id: "C5", cat: .conversation, q: "My character keeps a ledger of every debt he's owed. How could that pay off in the last session?", expect: .none),
        .init(id: "C6", cat: .conversation, q: "Thanks, that helps a lot. I like the second option best.", expect: .none),
        .init(id: "C7", cat: .conversation, q: "Ha, I had coffee way too late again, so this brainstorm might get weird.", expect: .none),
        .init(id: "C8", cat: .conversation, q: "Can you give the smuggler captain a better name? Something salty and short.", expect: .none),
        .init(id: "C9", cat: .conversation, q: "I've been thinking about horror films lately. What makes a slow burn work?", expect: .none),
        .init(id: "C10", cat: .conversation, q: "Let's write the opening line for the chapter where the fog rolls in over the quay.", expect: .none),
        // Review s66 — "I think / I feel" alone is conversation, not his things.
        .init(id: "C11", cat: .conversation, q: "I feel like the smuggler's betrayal comes too early. How would you pace it?", expect: .none),
        // Review s66 closing fix 2 — a library word used as a verb, one that belongs to a character, and talk about the draft.
        .init(id: "C12", cat: .conversation, q: "My character notes every debt he's owed. Should he forgive one at the end?", expect: .none),
        .init(id: "C13", cat: .conversation, q: "My character's journal says the reveal happens at the lighthouse. Does that work?", expect: .none),
        .init(id: "C14", cat: .conversation, q: "Have I written this villain too flat?", expect: .none),
        // General questions.
        .init(id: "G1", cat: .general, q: "What is the capital of Australia?", expect: .none),
        .init(id: "G2", cat: .general, q: "How do you make a roux for a sauce?", expect: .none),
        .init(id: "G3", cat: .general, q: "What's the difference between baking soda and baking powder?", expect: .none),
        .init(id: "G4", cat: .general, q: "Explain how a bill becomes law in the US.", expect: .none),
        .init(id: "G5", cat: .general, q: "What does the derivative of a function tell you?", expect: .none),
        .init(id: "G6", cat: .general, q: "How long should I boil an egg for a jammy yolk?", expect: .none),
        .init(id: "G7", cat: .general, q: "What happened at the Battle of Hastings?", expect: .none),
        .init(id: "G8", cat: .general, q: "Is cold brew less acidic than hot coffee?", expect: .none),
        .init(id: "G9", cat: .general, q: "Who directed Parasite?", expect: .none),
        .init(id: "G10", cat: .general, q: "What were the biggest science stories last year?", expect: .none),
        // About his things: a title, "my notes on…", a time, a plain single match.
        .init(id: "O1", cat: .own, q: "What did I write about the Kuleshov effect?", expect: .title("Kuleshov")),
        .init(id: "O2", cat: .own, q: "What's in \"Bolex H16 — mine\"?", expect: .title("Bolex H16 — mine")),
        .init(id: "O3", cat: .own, q: "Summarise Hereditary is a grief film for me.", expect: .title("Hereditary is a grief film")),
        .init(id: "O4", cat: .own, q: "What are my notes on cold brew?", expect: .title("cold brew")),
        .init(id: "O5", cat: .own, q: "What did I add last week?", expect: .window),
        .init(id: "O6", cat: .own, q: "What was I writing about in June?", expect: .window),
        .init(id: "O7", cat: .own, q: "What have I got on Brannoc's backstory?", expect: .title("Brannoc")),
        .init(id: "O8", cat: .own, q: "Remind me how The Lamplighter's Letters ends.", expect: .title("Lamplighter")),
        .init(id: "O9", cat: .own, q: "How much does the Bolex cost?", expect: .title("Bolex")),
        .init(id: "O10", cat: .own, q: "Did I ever settle V60 vs Chemex?", expect: .title("V60")),
        // Review s66 — "check my library for …" (a possessive governing a library word) and a time asked with a capture verb.
        .init(id: "O11", cat: .own, q: "Check my library for anything about the drowned city.", expect: .title("Saltmarsh")),
        .init(id: "O12", cat: .own, q: "What did I write last week?", expect: .window),
        // Walk fix a — the s66 walk's messages about his things (the "those" follow-up runs below, in a chat that holds entries).
        .init(id: "W2", cat: .own, q: "Check my library for anything about cold brew", expect: .title("cold brew")),
        .init(id: "W3", cat: .own, q: "What did I say in my note Hereditary is a grief film?", expect: .title("Hereditary is a grief film")),
        // Edge rows (reported, not counted): a general question that names an entry's title; an explicit ask to look.
        .init(id: "E1", cat: .edge, q: "Who wrote The Turn of the Screw?", expect: .none),
        .init(id: "E2", cat: .edge, q: "Check my library for anything about fog.", expect: .none),
    ]

    /// Synthetic fiction-like entries (text written for this test; nothing of the user's).
    static func synthetic(now: Date) -> [(id: String, title: String, daysAgo: Int, text: String)] { [
        ("fp-synth-brannoc", "Brannoc Ashvale", 3,
         "Character sketch for the Thursday tabletop campaign. Brannoc Ashvale, half-orc ranger, level 5. Lost his younger brother Teo in the border war at Kessmoor and blames the baron who sent them. Keeps a small leather ledger of every debt owed to him, and every debt he owes. Distrusts the marsh folk but owes one of them his life. Flaw: pride that looks like loyalty. Bond: will not leave a companion behind. Wants to find out who sold the patrol route. Speaks little, whistles when nervous, carries Teo's broken bow."),
        ("fp-synth-lamplighter", "The Lamplighter's Letters", 7,
         "Short story outline. Act one: Ines, the lamplighter of a harbour town, finds a bundle of letters under a loose quay stone, addressed to her and dated fifty years ago. Act two: the letters predict small things that come true; she begins answering them and leaving her replies under the stone. The fog thickens every night she writes. Act three: she learns the writer was the lamplighter before her, who drowned the night the lamps went out, and that her last letter will be the one that lights them again. Ending: she lights every lamp on the quay and the letters stop."),
        ("fp-synth-saltmarsh", "Saltmarsh Reaches", 40,
         "Worldbuilding notes. The Saltmarsh Reaches are tidal flats around a drowned city called Old Verran, whose bell towers still show at low tide. Smugglers run brandy through the reed channels by flat-bottomed punts. The marsh spirits are not evil: they keep the dead quiet and take payment in salt. Fog bells ring at dusk; a missed bell means a boat is lost. The Reeve of Verran collects a tithe of salt from every household. Factions: the punt-runners, the bell-wardens, the drowned choir."),
        ("fp-synth-session", "Session 12 recap", 20,
         "Tabletop session recap. The party crossed the reed channels with a smuggler captain called Gull, who wants passage money in salt. Brannoc argued with the bell-warden and nearly started a fight. We found a map of Old Verran's drowned streets and a sealed letter with the baron's crest. Next session: the bell tower at low tide, and whether to trust Gull."),
    ] }

    static func run(store: CorpusStore) async -> String {
        let t = CloudKeysSelfTest.Rec()
        await run(store: store, t: t)
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[FirstPassSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    static func run(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let now = Date()
        let cal = Calendar.current
        // The synthetic entries, saved through the real capture path into the scratch library and indexed now.
        // s66 — a fresh id each run: the delete at the end leaves a tombstone, and in a library that persists (CloudKeys runs
        // on the Simulator's own library, not a scratch) a later run's entry with the same id was covered by it — never saved
        // or indexed, so its own words didn't find it.
        let runTag = String(UUID().uuidString.prefix(8))
        func runID(_ id: String) -> String { id + "-" + runTag }
        var synthIDs: [String] = []
        for e in synthetic(now: now) {
            let day = cal.date(byAdding: .day, value: -e.daysAgo, to: now) ?? now
            let id = runID(e.id)
            var n = Node(id: id, createdAt: day, updatedAt: day, title: e.title, summary: String(e.text.prefix(160)), tags: [])
            n.items = [NodeItem(id: id + "-text", type: .text, createdAt: day, content: e.text)]
            n.entrySchemaVersion = 1
            n.titleSource = .user
            if !store.nodes.contains(where: { $0.id == id }) { await store.addNode(n, position: .zero) }
            await store.debugIndexNow(nodeID: id)
            synthIDs.append(id)
        }
        // The room: every entry on device (the Sample Library in the scratch) plus the synthetic ones. A `.nodeIDs` scope so
        // adding user entries doesn't move the corpus room off the Sample Library.
        let scope = CanvasScope.nodeIDs(Set(store.nodes.map(\.id)))
        let titles = Dictionary(store.nodes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        t.info("room: \(store.nodes(in: scope).count) entries (\(synthIDs.count) synthetic) · route \(ModelRouter.active)")

        // Control: the synthetic sketch's own words find it first (else the embedder isn't working and nothing below means much).
        let cq = "half-orc ranger Brannoc Ashvale ledger of debts"
        let cvec = await CardEmbeddingService.shared.embed(cq) ?? []
        let ctop = await store.askMatches(query: cq, scope: scope, topK: 4, queryVector: cvec).first
        t.row("L4 · control: a synthetic entry is searchable (its own words find it first, over 0.60)",
              ctop?.nodeID == runID("fp-synth-brannoc") && (ctop?.score ?? 0) >= CorpusStore.minRelevanceScore,
              "top \(ctop.map { titles[$0.nodeID] ?? "?" } ?? "none") \(String(format: "%.2f", ctop?.score ?? 0))")

        func fmt(_ x: Float) -> String { String(format: "%.2f", x) }
        struct Out { var mode = ""; var sent: [String] = []; var top: [String: Float] = [:]; var rule = "" }
        /// `picks` — walk fix a's clear-picks rule (off = the rule at d09e7a36, "PREV"). `held` — entries the chat holds whole.
        func decide(_ q: String, clear: Bool, picks: Bool = true, held: [String] = []) async -> Out {
            let lib = LibrarianState(); lib.selectedScope = scope; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            defer { ChatReading.shared.removeChat(chat.id) }
            if !held.isEmpty {
                ChatReading.shared.noteQuestion(chat: chat.id, question: UUID(), reads: held.enumerated().map { i, id in
                    .init(id: id, whole: true, n: i + 1, at: now.timeIntervalSince1970, mod: store.nodes.first { $0.id == id }?.updatedAt.timeIntervalSince1970)
                }, pictures: [], files: [])
            }
            let (cands, _) = await lib.claudeFirstPass(query: q, store: store, chat: chat, clearMatchOnly: clear, clearPicksOnly: picks)
            var seen = Set<String>(), ids: [String] = []
            for c in cands where seen.insert(c.nodeID).inserted { ids.append(c.nodeID) }
            return Out(mode: lib.firstPassMode, sent: ids, top: lib.firstPassTopPassage, rule: lib.claudeFirstPassRule)
        }
        func right(_ c: Case, _ ids: [String]) -> Bool {
            switch c.expect {
            case .none: return ids.isEmpty
            case .title(let s): return ids.contains { (titles[$0] ?? "").localizedCaseInsensitiveContains(s) }
            case .window:
                guard let w = ComputedFacts.relativeWindow(question: c.q, today: now, calendar: cal) else { return false }
                return ids.contains { id in
                    guard let d = store.nodes.first(where: { $0.id == id })?.createdAt else { return false }
                    let day = cal.startOfDay(for: d)
                    return day >= cal.startOfDay(for: w.start) && day <= cal.startOfDay(for: w.end)
                }
            }
        }
        var leakNew: [String] = [], leakOld: [String] = [], ownRightNew: [String] = [], ownRightOld: [String] = [], missNew: [String] = []
        var leakPrev: [String] = [], ownRightPrev: [String] = [], missPrev: [String] = []
        // Walk fix a — the hub entry the walk met under almost every message, counted under each rule.
        let hubID = titles.first { $0.value == "what I actually do all day" }?.key
        var hubNew = 0, hubPrev = 0, hubOld = 0, sentNew = 0, sentPrev = 0
        for c in cases {
            let qvec = await CardEmbeddingService.shared.embed(c.q) ?? []
            let ranking = LibrarianState.entryRanking(passages: await store.askMatches(query: c.q, scope: scope, topK: 12, queryVector: qvec))
            let lead = ranking.first
            let all = ranking.map(\.top)
            let top = all.max() ?? 0
            let own = LibrarianState.looksLikeOwnershipQuestion(c.q)
            let claudeOwn = LibrarianState.claudeAboutOwnThings(c.q)   // review s66 fix 1: the test Claude's first pass uses
            let time = ComputedFacts.relativeWindow(question: c.q, today: now, calendar: cal)?.phrase ?? "-"
            let new = await decide(c.q, clear: true)
            let prev = await decide(c.q, clear: true, picks: false)
            let old = await decide(c.q, clear: false)
            func list(_ ids: [String]) -> String { ids.isEmpty ? "nothing" : "\(ids.count) [" + ids.prefix(4).map { titles[$0] ?? $0 }.joined(separator: "; ") + (ids.count > 4 ? "; …" : "") + "]" }
            if let hubID { hubNew += new.sent.contains(hubID) ? 1 : 0; hubPrev += prev.sent.contains(hubID) ? 1 : 0; hubOld += old.sent.contains(hubID) ? 1 : 0 }
            if c.cat == .own { sentNew += new.sent.count; sentPrev += prev.sent.count }
            // Walk fix a — every entry PREV sent, with its best passage on this message: kept (NEW) or dropped.
            if !prev.sent.isEmpty {
                func s(_ id: String) -> String { "\(titles[id] ?? id) \(prev.top[id].map(fmt) ?? "–")" }
                t.info("\(c.id) · walk fix a · NEW keeps \(new.sent.count) [\(new.sent.map(s).joined(separator: "; "))] · drops \(prev.sent.filter { !new.sent.contains($0) }.count) ["
                       + prev.sent.filter { !new.sent.contains($0) }.map(s).joined(separator: "; ") + "]")
            }
            t.info("\(c.id) \(c.cat.rawValue) · mode \(new.mode.isEmpty ? "-" : new.mode) · NEW sends \(list(new.sent)) · PREV sends \(list(prev.sent)) · OLD sends \(list(old.sent)) · "
                   + "top \(fmt(top)) · lead \(lead.map { titles[$0.nodeID] ?? "?" } ?? "-") (top \(fmt(lead?.top ?? 0)), \(lead?.count ?? 0) passages, agg \(fmt(lead?.aggregate ?? 0))) · "
                   + "entries ≥0.60 \(all.filter { $0 >= 0.60 }.count) · ≥0.70 \(all.filter { $0 >= 0.70 }.count) · own \(own) · Claude own \(claudeOwn) · time \(time) · \"\(c.q)\"")
            switch c.cat {
            case .conversation, .general:
                if !new.sent.isEmpty { leakNew.append(c.id) }
                if !prev.sent.isEmpty { leakPrev.append(c.id) }
                if !old.sent.isEmpty { leakOld.append(c.id) }
            case .own:
                if right(c, new.sent) { ownRightNew.append(c.id) } else { missNew.append(c.id) }
                if right(c, prev.sent) { ownRightPrev.append(c.id) } else { missPrev.append(c.id) }
                if right(c, old.sent) { ownRightOld.append(c.id) }
            case .edge: break
            }
        }
        let counted = cases.filter { $0.cat == .conversation || $0.cat == .general }.count
        let ownN = cases.filter { $0.cat == .own }.count
        t.row("L4 · new rule: conversation + general messages with anything sent by the first pass = 0",
              leakNew.isEmpty, "\(leakNew.count) of \(counted)" + (leakNew.isEmpty ? "" : ": " + leakNew.joined(separator: ", ")))
        t.info("L4 · old rule (switch off): conversation + general with anything sent = \(leakOld.count) of \(counted)" + (leakOld.isEmpty ? "" : ": " + leakOld.joined(separator: ", ")))
        t.info("walk fix a · PREV (d09e7a36's rule, clear picks off): conversation + general with anything sent = \(leakPrev.count) of \(counted) · own right \(ownRightPrev.count)/\(ownN) (missed: \(missPrev.isEmpty ? "none" : missPrev.joined(separator: ", ")))")
        t.info("walk fix a · entries sent over the own rows: NEW \(sentNew) · PREV \(sentPrev) · \"what I actually do all day\" sent on NEW \(hubNew) · PREV \(hubPrev) · OLD \(hubOld) of \(cases.count) messages")
        t.row("walk fix a · clear picks: \"what I actually do all day\" is never sent (no message here is about it)", hubID != nil && hubNew == 0, "NEW \(hubNew) · PREV \(hubPrev)")
        // Walk fix a (1) — the walk's follow-up about entries the chat holds: nothing new goes (a held entry goes again only if it
        // changed, which the turn decides; here none changed). The chat holds the four synthetic entries and a Sample note.
        do {
            let w1 = "Which of those did I write first?"
            let heldSet = synthIDs + (titles.first { $0.value == "Hereditary is a grief film" }.map { [$0.key] } ?? [])
            let n1 = await decide(w1, clear: true, held: heldSet)
            let p1 = await decide(w1, clear: true, picks: false, held: heldSet)
            let newOf = { (o: Out) in o.sent.filter { !heldSet.contains($0) } }
            t.info("W1 own · \"\(w1)\" in a chat holding \(heldSet.count) · mode \(n1.mode) · NEW sends \(n1.sent.count) (not held: \(newOf(n1).count)) · PREV sends \(p1.sent.count) (not held: \(newOf(p1).count) [\(newOf(p1).prefix(6).map { titles[$0] ?? $0 }.joined(separator: "; "))])")
            t.row("walk fix a (1) · a follow-up about what the chat holds (\"Which of those…\") sends nothing new", newOf(n1).isEmpty,
                  "NEW not held \(newOf(n1).count) · PREV not held \(newOf(p1).count)")
            // Control: the same chat, a message that names a new entry still sends it (the rule doesn't silence the chat).
            let n1b = await decide("What are my notes on cold brew?", clear: true, held: heldSet)
            t.row("walk fix a (1) · control: in that chat, \"What are my notes on cold brew?\" still sends the cold brew note",
                  n1b.sent.contains { (titles[$0] ?? "").localizedCaseInsensitiveContains("cold brew") }, "sent \(n1b.sent.map { titles[$0] ?? $0 })")
            t.row("walk fix a (1) · the pointer test: \"those / the second one / both of them\" point back; \"What are my notes on cold brew?\" doesn't",
                  LibrarianState.claudePointsBackToHeld(w1) && LibrarianState.claudePointsBackToHeld("What did the second one say about salt?")
                    && LibrarianState.claudePointsBackToHeld("Compare both of them for me") && !LibrarianState.claudePointsBackToHeld("What are my notes on cold brew?"))
            // ★ Review s67 2 — messages that ask for something new, in a chat holding one entry: the held-follow-up rule
            // doesn't fire (Part L's own rule decides what goes).
            let bolex = titles.first { $0.value == "Bolex H16 — mine" }.map { [$0.key] } ?? []
            for (id, q) in [("R2a", "Check my library for the note on tide tables"), ("R2b", "What do my notes say about both cameras?"),
                            ("R2c", "What did I write last week? Summarise them.")] {
                let n = await decide(q, clear: true, held: bolex)
                let p = await decide(q, clear: true, picks: false, held: bolex)
                let newOnes = n.sent.filter { !bolex.contains($0) }
                t.row("review s67 2 · \(id) \"\(q)\" in a chat holding one entry: not a held follow-up (rule \(n.rule), mode \(n.mode))",
                      n.rule != "heldFollowUp" && !LibrarianState.claudePointsBackToHeld(q),
                      "sends \(newOnes.count) new [\(newOnes.prefix(4).map { titles[$0] ?? $0 }.joined(separator: "; "))] · PREV (no clear picks) \(p.sent.filter { !bolex.contains($0) }.count)")
            }
            t.row("walk fix a (2) · distinctive words: \"Brannoc's backstory\" → brannoc, backstory; \"Which of those did I write first?\" → none",
                  LibrarianState.claudeDistinctiveWords("What have I got on Brannoc's backstory?") == ["brannoc", "backstory"]
                    && LibrarianState.claudeDistinctiveWords(w1).isEmpty,
                  "\(LibrarianState.claudeDistinctiveWords("What have I got on Brannoc's backstory?").sorted())")
        }
        t.info("L4 · own things, right entry sent: new \(ownRightNew.count)/\(ownN) (missed: \(missNew.isEmpty ? "none" : missNew.joined(separator: ", "))) · old \(ownRightOld.count)/\(ownN)")
        // Review s66 — the expectation for his things is a counted row too: every own row sends its right entry.
        // s66: amend 12-27d §4 asks how many and which were missed (Claude looks for the rest itself), so this is reported,
        // not failed: a miss is a message about his things with no title, library word or capture verb (e.g. O9).
        t.info("L4 · new rule: messages about his things that sent the right entry: \(ownRightNew.count) of \(ownN)"
               + (missNew.isEmpty ? "" : " · missed (Claude looks itself): " + missNew.joined(separator: ", ")))
        // Review s66 fix 1 — the wording test alone (no search): conversation never reads as his things; own rows that
        // depend on the wording do.
        let wordingConv = cases.filter { ($0.cat == .conversation || $0.cat == .general) && LibrarianState.claudeAboutOwnThings($0.q) }.map(\.id)
        let wordingOwn = ["O1", "O4", "O5", "O6", "O7", "O10", "O11", "O12"].filter { id in !(cases.first { $0.id == id }.map { LibrarianState.claudeAboutOwnThings($0.q) } ?? false) }
        // Closing fix 2: C12–C14 ("My character notes every…", "My character's journal says…", "Have I written this villain
        // too flat?") are conversation rows, so they are counted here too.
        t.row("L4 · Claude's own-things wording: no conversation or general message reads as his things (C12–C14 included); \"my notes on…\", \"did I add / was I writing… <time>\", \"check my library for…\" do",
              wordingConv.isEmpty && wordingOwn.isEmpty,
              "conversation/general read as own: \(wordingConv.isEmpty ? "none" : wordingConv.joined(separator: ", ")) · own rows missed: \(wordingOwn.isEmpty ? "none" : wordingOwn.joined(separator: ", "))")
        // Review s66 closing fix 2 — the wording alone on phrasings beyond the case list: his things with a topic word after
        // "my" still count; a library word used as a verb, or capture verbs about the draft, don't.
        let ownExtra = ["What do my harbour notes say about low water?", "Summarise my tide notes", "Put my coffee entries in a table",
                        "Summarise my recent Journal entries", "Have I written anything on the lighthouse?", "Where did I note the plumber's number?"]
        let convExtra = ["My villain captures the prince in act two.", "Did I add too much backstory?", "My list goes on and on, honestly."]
        let ownMissed = ownExtra.filter { !LibrarianState.claudeAboutOwnThings($0) }
        let convRead = convExtra.filter { LibrarianState.claudeAboutOwnThings($0) }
        t.row("L4 · closing fix 2: \"my <topic> notes say…\" / \"anything on…\" count; \"my villain captures the…\", \"Did I add too much backstory?\" don't",
              ownMissed.isEmpty && convRead.isEmpty, "own missed: \(ownMissed) · conversation read as own: \(convRead)")
        // Review s66 closing fix 1 — a conversation message in a chat that holds the leading entry: only that held lead may
        // go (re-sent if it changed), never its neighbours' passages or summary lines. Pure rule first, then the real pass.
        let c5 = cases.first { $0.id == "C5" }!.q
        t.row("L4 · closing fix 1: a held lead on a conversation message → the lead only; own-things wording keeps the packet",
              LibrarianState.claudeSendsHeldLeadOnly(mode: "read(dominance)", query: c5, clearMatchOnly: true, leadIsHeld: true)
                && !LibrarianState.claudeSendsHeldLeadOnly(mode: "read(dominance)", query: "What are my notes on Brannoc?", clearMatchOnly: true, leadIsHeld: true)
                && !LibrarianState.claudeSendsHeldLeadOnly(mode: "read(dominance)", query: c5, clearMatchOnly: true, leadIsHeld: false)
                && !LibrarianState.claudeSendsHeldLeadOnly(mode: "read(dominance)", query: c5, clearMatchOnly: false, leadIsHeld: true))
        do {
            let sketch = runID("fp-synth-brannoc")
            let lib = LibrarianState(); lib.selectedScope = scope; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            defer { ChatReading.shared.removeChat(chat.id) }
            ChatReading.shared.noteQuestion(chat: chat.id, question: UUID(),
                                            reads: [.init(id: sketch, whole: true, n: 1, at: now.timeIntervalSince1970,
                                                          mod: store.nodes.first { $0.id == sketch }?.updatedAt.timeIntervalSince1970)],
                                            pictures: [], files: [])
            let (cands, _) = await lib.claudeFirstPass(query: c5, store: store, chat: chat, clearMatchOnly: true)
            let others = Set(cands.map(\.nodeID)).subtracting([sketch])
            t.row("L4 · closing fix 1: chat holds the sketch, C5 asked → nothing but the sketch is sent (no neighbours)",
                  others.isEmpty, "mode \(lib.firstPassMode.isEmpty ? "-" : lib.firstPassMode) · sent \(cands.count) · others \(others.map { titles[$0] ?? $0 })")
        }
        await store.deleteNodes(ids: Set(synthIDs))   // the scratch library as it was
    }
}
#endif

#if DEBUG
/// s67 Part C fix — the ceiling's set-aside (sticky, and ruling 6's line "To fit Claude, N entries … one line each") is
/// written only when the request goes WITH what the chat read: through the real Claude turn on the stand-in, coming back to
/// a chat over a lowered ceiling (`ChatSession.debugClaudeCeilingTokens`) and over the cost line, so ruling 4's card shows.
extension ChatRemembersSelfTest {
    static func setAsideCard(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("C · set-aside card: pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let saved = (auto: d.object(forKey: "PlanCardAuto"), mode: d.object(forKey: ClaudeHand.modeKey), line: d.object(forKey: ClaudeHand.costLineKey))
        defer {
            d.set(saved.auto, forKey: "PlanCardAuto"); d.set(saved.mode, forKey: ClaudeHand.modeKey); d.set(saved.line, forKey: ClaudeHand.costLineKey)
            ChatSession.debugClaudeCeilingTokens = nil
        }
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 && !store.isHidden($0) }
        var picked: [Node] = []
        for n in room where picked.count < 2 { if await store.readInFullText(nodeID: n.id).count > 400 { picked.append(n) } }
        guard picked.count == 2 else { t.row("C · set-aside card: two Sample Library entries with text", false); return }
        func lineCount(_ c: ChatSession) -> Int {
            c.messages.filter { $0.role == .activity && $0.text.hasPrefix("To fit Claude") }.count
        }
        func sticky(_ c: ChatSession) -> [String] {
            (ChatReading.shared.record(c.id)?.setAside ?? []).filter { $0.hasPrefix(ChatSession.claudeAsidePrefix) }
        }
        /// Two questions that read an entry each (sent, under the normal ceiling), then the chat left for ten minutes and a
        /// lowered ceiling: the next question sets both aside, behind ruling 4's card answered with `choice`.
        func comeBack(_ choice: PlanCard.Choice) async -> (LibrarianState, ChatSession) {
            ChatSession.debugClaudeCeilingTokens = nil
            d.set("send", forKey: "PlanCardAuto")
            d.removeObject(forKey: ClaudeHand.modeKey); d.removeObject(forKey: ClaudeHand.costLineKey)
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            lib.chooseEntry(picked[0].id, chat: chat)
            await lib.groundedSend(query: "Give me three takeaways from this.", store: store, chat: chat)
            lib.chooseEntry(picked[1].id, chat: chat)
            await lib.groundedSend(query: "And what does this one add?", store: store, chat: chat)
            ChatSession.claudeCacheAt[chat.id] = Date().addingTimeInterval(-600)
            ClaudeHand.mode = .aboveLine; ClaudeHand.costLine = 0.0001
            ChatSession.debugClaudeCeilingTokens = 1
            d.set(choice.rawValue, forKey: "PlanCardAuto")
            await lib.groundedSend(query: "Where were we?", store: store, chat: chat)
            return (lib, chat)
        }
        func shape(_ c: ChatSession) -> String {
            "card \(c.lastPlan.map { "\($0.choice.rawValue), offers without \($0.card.offersWithout)" } ?? "none") · planned aside \(c.lastCarry?.newlySetAside.count ?? -1) · lines \(lineCount(c)) · sticky \(sticky(c).count)"
        }

        // (a) "Bring back what this chat read" → the line once, the set-aside sticky (a later question keeps it, no 2nd line).
        let (libA, chatA) = await comeBack(.send)
        let planned = chatA.lastCarry?.setAside.count ?? 0
        let firstA = (lineCount(chatA), sticky(chatA))
        ChatSession.claudeCacheAt[chatA.id] = Date()
        d.set("send", forKey: "PlanCardAuto")
        await libA.groundedSend(query: "Thanks. One more thought on that?", store: store, chat: chatA)
        t.row("C (a) · \"Bring back\" → the set-aside line once, and the set-aside is sticky for later questions",
              chatA.lastPlan != nil && firstA.0 == 1 && !firstA.1.isEmpty && firstA.1.count == planned
                && lineCount(chatA) == 1 && sticky(chatA) == firstA.1,
              shape(chatA) + " · first: lines \(firstA.0), sticky \(firstA.1.count)")
        // (b) "Continue without them" → the card offered it, the carry planned the set-aside, but no line and nothing sticky.
        let (_, chatB) = await comeBack(.withoutLibrary)
        t.row("C (b) · \"Continue without them\" → no set-aside line and nothing sticky",
              chatB.lastPlan?.card.offersWithout == true && chatB.lastCarry?.newlySetAside.isEmpty == false
                && lineCount(chatB) == 0 && sticky(chatB).isEmpty, shape(chatB))
        // (c) Cancel → nothing sent: no line, nothing sticky.
        let (_, chatC) = await comeBack(.cancel)
        t.row("C (c) · Cancel on the card → no set-aside line and nothing sticky",
              chatC.lastPlan?.choice == .cancel && chatC.lastCarry?.newlySetAside.isEmpty == false && lineCount(chatC) == 0 && sticky(chatC).isEmpty,
              shape(chatC))
        // (d) The line's count: unique entries across the newly set-aside questions (a question with no record counts one).
        let q1 = UUID(), q2 = UUID(), q3 = UUID()
        var rec = ChatReadingRecord(id: UUID().uuidString)
        rec.questions = [.init(id: q1.uuidString, reads: [.init(id: "e1", whole: true, at: 0), .init(id: "e2", whole: true, at: 0)]),
                         .init(id: q2.uuidString, reads: [.init(id: "e2", whole: true, at: 1), .init(id: "e1", whole: false, at: 1)])]
        let n12 = ChatSession.setAsideEntryCount([q1, q2], record: rec), n123 = ChatSession.setAsideEntryCount([q1, q2, q3], record: rec)
        t.row("C (d) · the line counts unique entries: two questions reading the same two entries → 2 (was 4); + one with no record → 3",
              n12 == 2 && n123 == 3, "\(n12), \(n123)")
    }
}
// MARK: - Part E (s68) · Claude's search_library also searches the card catalog

extension ChatRemembersSelfTest {
    /// The card-only case (Sample Library): "Fourteen years" — its card's gist names estrangement and grief; none of its
    /// passages says either word. Chosen with `-ClaudeSearchBarBench` (scripts/librarian/partE/).
    static let cardOnlyQuery = "estrangement grief"
    static let cardOnlyID = "1D521599"   // id prefix of the Sample Library entry "Fourteen years"

    /// Part E rows (part `searchcards` of `-CloudKeysSelfTest`): a card-only entry is listed on screen (control: the passages
    /// alone don't list it); a Private entry's card is never scored, listed or counted, on screen and away (the walk-away
    /// copy's words-only search); the reply keeps its shape (ten lines at most, the same line).
    static func searchCards(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard let target = store.nodes.first(where: { $0.id.hasPrefix(cardOnlyID) }), !store.sampleNodeIDs.isEmpty else {
            t.row("E · the Sample Library is seeded (needs -SampleSeedDemo)", false); return
        }
        let sample = store.sampleNodeIDs
        let lib = LibrarianState()
        lib.selectedScope = .nodeIDs(sample)
        func runner() -> ClaudeLibraryRunner {
            let r = ClaudeLibraryRunner(store: store, state: lib, chat: ChatSession(), on: true); r.spentUSD = -1_000; return r
        }
        let input: [String: Any] = ["query": cardOnlyQuery]
        // Control: the passages alone (the search before Part E) don't list it.
        let qvec = await CardEmbeddingService.shared.embed(cardOnlyQuery) ?? []
        let passages = await store.askMatches(query: cardOnlyQuery, scope: .nodeIDs(sample), topK: 30, queryVector: qvec)
        let cards = await CloudBoundary.$building.withValue(true) { await store.cloudCardMatches(vector: qvec, scope: .nodeIDs(sample)) }
        let before = Array(ClaudeLibraryRunner.merged(passages: passages, cards: cards, bar: ClaudeLibraryRunner.passagesOnly).prefix(10)).map(\.id)
        let r0 = runner()
        let on = await r0.searchLibrary(input: input, firstFree: 1, background: false)
        let away0 = await runner().searchLibrary(input: input, firstFree: 1, background: true)
        let cardScore = cards.first { $0.nodeID == target.id }?.score ?? 0
        t.row("E · an entry whose card fits and whose passages don't is listed on screen (control: the passages alone don't list it)",
              !before.contains(target.id) && on.text.contains(". \(target.title) · "),
              "card \(String(format: "%.3f", cardScore)) · before: \(before.count) listed, after: \(on.text.split(separator: "\n").count - 1) lines")
        t.row("E · away (words only, title + card gist): the same entry is listed while it isn't Private (the control for the Private row)",
              away0.text.contains(". \(target.title) · "))
        let lineRE = try! NSRegularExpression(pattern: #"^\d+\. .+ · \d{1,2} [A-Z][a-z]{2} \d{4}( · .+)?$"#)
        let lines = on.text.split(separator: "\n").dropFirst().map(String.init)
        t.row("E · the reply keeps its shape: ten lines at most, each \"n. Title · date · gist\"",
              (1...10).contains(lines.count) && lines.allSatisfy { lineRE.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil },
              "\(lines.count) lines")

        // Private: the same search with the entry marked Private, against the same search with the entry not in the room at all.
        // Equal replies = nothing of it is listed or counted; and its card is never scored.
        lib.selectedScope = .nodeIDs(sample.subtracting([target.id]))
        let absentOn = await runner().searchLibrary(input: input, firstFree: 1, background: false)
        let absentAway = await runner().searchLibrary(input: input, firstFree: 1, background: true)
        lib.selectedScope = .nodeIDs(sample)
        guard let k = store.nodes.firstIndex(where: { $0.id == target.id }) else { return }
        store.nodes[k].isPrivate = true; store.registerCloudBoundary()
        let rp = runner()
        let privOn = await rp.searchLibrary(input: input, firstFree: 1, background: false)
        let ra = runner()
        let privAway = await ra.searchLibrary(input: input, firstFree: 1, background: true)
        // "Show private" unlocked changes nothing: the search builds for the cloud.
        PrivateEntries.shared.debugSetRevealed(true)
        let rr = runner()
        let privShown = await rr.searchLibrary(input: input, firstFree: 1, background: false)
        PrivateEntries.shared.debugSetRevealed(false)
        store.nodes[k].isPrivate = false; store.registerCloudBoundary()
        func clean(_ s: String) -> Bool { !s.contains(target.title) && !s.contains(ClaudeLibraryRunner.gist(target)) && !s.lowercased().contains(target.id.lowercased()) }
        t.row("E · Private, on screen: its card is never scored, it is never listed, and the reply equals the one with the entry absent",
              !rp.debugCardScored.contains(target.id) && !rp.debugListedAll.contains(target.id) && clean(privOn.text) && privOn.text == absentOn.text
                && !rp.debugCardScored.isEmpty,
              "cards scored \(rp.debugCardScored.count)")
        t.row("E · Private, away (the walk-away copy's search): never scored, never listed, the reply equals the one with the entry absent",
              !ra.debugCardScored.contains(target.id) && !ra.debugListedAll.contains(target.id) && clean(privAway.text) && privAway.text == absentAway.text)
        t.row("E · Private with \"Show private\" unlocked: still never scored or listed",
              !rr.debugCardScored.contains(target.id) && !rr.debugListedAll.contains(target.id) && clean(privShown.text) && privShown.text == absentOn.text)
    }
}

/// Part E — `-ClaudeSearchBarBench <cases.json>` (with `-SampleSeedDemo -EmbedCPUOnly`): for each search, the raw passage and
/// card scores (so `scripts/librarian/partE/grade.py` can try bars offline), the ten before (passages only) and the ten the
/// real `search_library` lists now, on screen and away. Writes Documents/selftest/ClaudeSearchBarBench.jsonl; no network.
@MainActor
enum ClaudeSearchBarBench {
    static func run(store: CorpusStore) async -> String {
        let path = UserDefaults.standard.string(forKey: "ClaudeSearchBarBench") ?? ""
        guard let data = FileManager.default.contents(atPath: path),
              let cases = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return "[ClaudeSearchBarBench] FAIL — can't read cases at \(path)"
        }
        let sample = store.sampleNodeIDs
        guard !sample.isEmpty else { return "[ClaudeSearchBarBench] FAIL — no Sample Library (needs -SampleSeedDemo)" }
        let scope = CanvasScope.nodeIDs(sample)
        let lib = LibrarianState()
        lib.selectedScope = scope
        func r4(_ f: Float) -> Double { (Double(f) * 10_000).rounded() / 10_000 }
        var out: [String] = []
        for c in cases {
            guard let q = c["q"] as? String else { continue }
            let qvec = await CardEmbeddingService.shared.embed(q) ?? []
            let passages = await store.askMatches(query: q, scope: scope, topK: 30, queryVector: qvec)
            let cards = await CloudBoundary.$building.withValue(true) { await store.cloudCardMatches(vector: qvec, scope: scope) }
            var seen = Set<String>()
            let pBest = passages.filter { seen.insert($0.nodeID).inserted }.map { ["id": $0.nodeID, "s": r4($0.score)] as [String: Any] }
            let before = ClaudeLibraryRunner.merged(passages: passages, cards: cards, bar: ClaudeLibraryRunner.passagesOnly).prefix(10).map(\.id)
            let after = ClaudeLibraryRunner.merged(passages: passages, cards: cards, bar: ClaudeLibraryRunner.bar).prefix(10)
            let runner = ClaudeLibraryRunner(store: store, state: lib, chat: ChatSession(), on: true)
            let real = await runner.searchLibrary(input: ["query": q], firstFree: 1, background: false)
            let away = await ClaudeLibraryRunner(store: store, state: lib, chat: ChatSession(), on: true)
                .searchLibrary(input: ["query": q], firstFree: 1, background: true)
            let titles = { (s: String) in s.split(separator: "\n").dropFirst().map { l -> String in
                let body = l.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
                return body.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespaces) ?? "" } }
            let row: [String: Any] = [
                "id": c["id"] ?? "", "q": q,
                "passages": pBest, "cards": cards.prefix(60).map { ["id": $0.nodeID, "s": r4($0.score)] as [String: Any] },
                "before": before, "after": after.map(\.id), "afterCard": after.filter(\.card).map(\.id),
                "realTitles": titles(real.text), "awayTitles": titles(away.text),
            ]
            if let j = try? JSONSerialization.data(withJSONObject: row), let s = String(data: j, encoding: .utf8) { out.append(s) }
        }
        let titles = Dictionary(store.nodes.filter { sample.contains($0.id) }.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        if let j = try? JSONSerialization.data(withJSONObject: ["titles": titles]), let s = String(data: j, encoding: .utf8) { out.append(s) }
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("selftest") {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? out.joined(separator: "\n").write(to: dir.appendingPathComponent("ClaudeSearchBarBench.jsonl"), atomically: true, encoding: .utf8)
        }
        return "[ClaudeSearchBarBench] PASS — \(out.count - 1) searches (bar card \(ClaudeLibraryRunner.bar.card), offset \(ClaudeLibraryRunner.bar.cardOffset), cap \(ClaudeLibraryRunner.bar.cardCap))"
    }
}
#endif

#if DEBUG
/// s68 (builder F) — T's check of 1.2, sitting 1, steps 3–9: what an answer read, what the chat holds, the numbers in a chat,
/// and a take-out. Part `s68` of `-CloudKeysSelfTest`; through the real Claude turn on the stand-in (Sample Library only).
/// Rows grade what the app SHOWS and what the REQUEST carries (the stand-in can't judge prose).
extension ChatRemembersSelfTest {
    static func s68(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("s68 · pointed at the stand-in", false); return }
        let d = UserDefaults.standard
        let saved = (auto: d.object(forKey: "PlanCardAuto"), off: d.object(forKey: "ClaudeFirstPassOff"))
        defer { d.set(saved.auto, forKey: "PlanCardAuto"); d.set(saved.off, forKey: "ClaudeFirstPassOff") }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let room = store.nodes.filter { !$0.isMeta && !$0.isPrivate && $0.title.count >= 8 && !store.isHidden($0) }
        var picked: [Node] = []
        for n in room where picked.count < 4 {
            if await store.readInFullText(nodeID: n.id).count > 400, !picked.contains(where: { $0.title == n.title }) { picked.append(n) }
        }
        guard picked.count == 4 else { t.row("s68 · four Sample Library entries with text", false, "\(picked.count)"); return }
        let titleOf = Dictionary(store.nodes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        /// The entries a request puts in front of Claude: every "[n] Title · …" header in its user messages (by title).
        func carried(_ b: [String: Any]) -> Set<String> {
            var out = Set<String>()
            let re = try! NSRegularExpression(pattern: #"(?m)^\[(\d+)\] ([^\n]*?) · "#)
            for u in userTexts(b) {
                let ns = u as NSString
                for m in re.matches(in: u, range: NSRange(location: 0, length: ns.length)) { out.insert(ns.substring(with: m.range(at: 2))) }
            }
            return out
        }
        /// number → title, as the request's material numbers them.
        func numbering(_ b: [String: Any]) -> [Int: String] {
            var out: [Int: String] = [:]
            let re = try! NSRegularExpression(pattern: #"(?m)^\[(\d+)\] ([^\n]*?) · "#)
            for u in userTexts(b) {
                let ns = u as NSString
                for m in re.matches(in: u, range: NSRange(location: 0, length: ns.length)) {
                    if let n = Int(ns.substring(with: m.range(at: 1))), out[n] == nil { out[n] = ns.substring(with: m.range(at: 2)) }
                }
            }
            return out
        }
        func assistantTexts(_ b: [String: Any]) -> [String] {
            ((b["messages"] as? [[String: Any]]) ?? []).filter { $0["role"] as? String == "assistant" }.map { m in
                (m["content"] as? String) ?? ((m["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
        }
        /// The four numbers under an answer, and the bar after it.
        struct Four: CustomStringConvertible {
            var readInFull: Int, whatNew: Int, whatHeld: Int, sources: Int, bar: Int, newIDs: Set<String>, barIDs: Set<String>
            var description: String { "read \(readInFull) · what it read \(whatNew) new + \(whatHeld) held · \(sources) sources · bar \(bar)" }
        }
        func four(_ chat: ChatSession) -> Four {
            let a = chat.messages.last { $0.role == .assistant }
            let info = a.flatMap { CloudLedger.shared.answer($0.id) }
            let h = ChatHoldingBar.holding(chat, store: store)
            return Four(readInFull: a?.readReceipt?.readInFull ?? 0, whatNew: info?.readEntries.count ?? -1, whatHeld: info?.heldEntries ?? 0,
                        sources: (a?.citations ?? []).filter { $0.nodeID != nil }.count, bar: h.entries.count,
                        newIDs: Set((info?.readEntries ?? []).map(\.nodeID)), barIDs: Set(h.entries))
        }

        // ── 1/2 · Steps 3–4: two general turns where Claude reads by itself, then a named entry; the four numbers after each,
        // and what the NEXT request carried (it must be the bar).
        do {
            d.set(true, forKey: "ClaudeFirstPassOff")
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            var rows: [Four] = [], nexts: [Set<String>] = []
            for (k, q) in ["Check my library for \(picked[0].title), and read two apart", "Check my library for \(picked[1].title), and read two apart",
                           "What does \u{201C}\(picked[2].title)\u{201D} say?", "Thanks, that's all."].enumerated() {
                if k == 2 { d.removeObject(forKey: "ClaudeFirstPassOff") }   // a named entry: AirPad's own first pass
                AnthropicClient.debugBodies = []
                await lib.groundedSend(query: q, store: store, chat: chat)
                if k > 0, let b = bodies().first { nexts.append(carried(b)) }
                if k < 3 { rows.append(four(chat)) }
            }
            let barTitles = rows.map { Set($0.barIDs.compactMap { titleOf[$0] }) }
            let newTitles = rows.map { Set($0.newIDs.compactMap { titleOf[$0] }) }
            var prevBar = Set<String>()
            var ok = rows.count == 3 && nexts.count == 3
            var detail: [String] = []
            for (i, r) in rows.enumerated() {
                let wantHeld = prevBar.subtracting(r.newIDs).count
                // The next request carries the whole bar; anything else in it is that turn's own new reading (AirPad's).
                let carriesBar = i < nexts.count && nexts[i].isSuperset(of: barTitles[i])
                    && nexts[i].subtracting(barTitles[i]).isSubset(of: i + 1 < newTitles.count ? newTitles[i + 1] : [])
                let agree = r.readInFull == r.whatNew && r.whatHeld == wantHeld && r.barIDs == prevBar.union(r.newIDs) && r.whatNew > 0 && carriesBar
                if !agree { ok = false }
                detail.append("turn \(i + 1): \(r) · next request carried \(i < nexts.count ? nexts[i].count : -1) (\(i < nexts.count ? nexts[i].intersection(barTitles[i]).count : -1) of the bar)\(agree ? "" : " ✗")")
                prevBar = r.barIDs
            }
            t.row("s68 · 1/2 · a three-turn chat (Claude reads by itself twice, then a named entry): \"Read N in full\" = What it read's new, its held = the bar before, the bar = before ∪ new, and the next request carries exactly the bar",
                  ok, detail.joined(separator: " | ") + " · labels: " + rows.map { CloudAnswerFooter.whatItReadLabel(new: $0.whatNew, held: $0.whatHeld) }.joined(separator: " / "))
            // 5 · step 5 item 3 — a source row says how this answer used it: read whole for it ("read in full · …", AirPad's or
            // Claude's read_entry) or held from earlier ("read earlier in this chat"); an entry held but not used isn't listed.
            let ans = chat.messages.filter { $0.role == .assistant }
            let turn2 = ans.count > 1 ? (ans[1].citations ?? []) : []
            let a3 = ans.count > 2 ? ans[2] : nil
            let s3 = (a3?.text ?? "") as NSString
            let marked3 = Set(CitationReference.citationTokenRegex.matches(in: a3?.text ?? "", range: NSRange(location: 0, length: s3.length))
                .flatMap { CitationReference.indices(inToken: s3.substring(with: $0.range)) })
            let held3 = rows.count > 2 ? rows[1].barIDs.subtracting(rows[2].newIDs) : []
            let heldSources = (a3?.citations ?? []).filter { $0.nodeID.map(held3.contains) == true }
            // Answer 2 (Claude read two, the message carried the two read for answer 1): its sources are what it read or cited.
            let s2 = ans.count > 1 ? ans[1].text as NSString : ""
            let marked2 = Set(CitationReference.citationTokenRegex.matches(in: s2 as String, range: NSRange(location: 0, length: s2.length))
                .flatMap { CitationReference.indices(inToken: s2.substring(with: $0.range)) })
            let unused2 = turn2.filter { c in !marked2.contains(c.index) && !(rows.count > 1 && c.nodeID.map(rows[1].newIDs.contains) == true) }
            t.row("s68 · 5 · sources: an entry Claude read whole with read_entry says \"read in full\"; one the chat held is a source only where the answer cites it, and says \"\(LibrarianState.heldSourceLine)\"",
                  !turn2.isEmpty && unused2.isEmpty && turn2.allSatisfy { $0.snippet.hasPrefix("read in full") } && !(a3?.citations ?? []).isEmpty
                    && heldSources.allSatisfy { marked3.contains($0.index) && $0.snippet == LibrarianState.heldSourceLine },
                  "turn 2: \(turn2.count) sources, \(unused2.count) neither read nor cited, \(turn2.map { String($0.snippet.prefix(14)) }) · turn 3: \(a3?.citations?.count ?? 0) sources, \(heldSources.count) held (cited \(heldSources.filter { marked3.contains($0.index) }.count)): \(heldSources.map(\.snippet))")
            ChatReading.shared.removeChat(chat.id)
        }

        // ── 3 · Step 5: a chat cites two (two marks), then reads two more and cites them in ONE bracket; the next request shows
        // every earlier answer with marks pointing at the entries they were written for (by the request's own numbering).
        do {
            d.set(true, forKey: "ClaudeFirstPassOff")
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            await lib.groundedSend(query: "Check my library for \(picked[0].title), and read two apart", store: store, chat: chat)
            await lib.groundedSend(query: "Check my library for \(picked[3].title), and read two", store: store, chat: chat)
            d.removeObject(forKey: "ClaudeFirstPassOff")
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Which of those did I write first?", store: store, chat: chat)
            let b = bodies().first ?? [:]
            let nums = numbering(b)
            let answers = chat.messages.filter { $0.role == .assistant }
            let carriedAnswers = assistantTexts(b)
            var ok = answers.count >= 3 && carriedAnswers.count >= 2
            var detail: [String] = []
            for (i, a) in answers.prefix(2).enumerated() where i < carriedAnswers.count {
                // The entries its marks open on screen (each shown number → that answer's own source).
                let sa = a.text as NSString
                let shownNums = CitationReference.citationTokenRegex.matches(in: a.text, range: NSRange(location: 0, length: sa.length))
                    .flatMap { CitationReference.indices(inToken: sa.substring(with: $0.range)) }
                let wrote = Set(shownNums.compactMap { n in a.citations?.first { $0.index == n }?.nodeID.flatMap { titleOf[$0] } })
                let ns = carriedAnswers[i] as NSString
                var pointed = Set<String>(), stray = 0
                for m in CitationReference.citationTokenRegex.matches(in: carriedAnswers[i], range: NSRange(location: 0, length: ns.length)) {
                    for n in CitationReference.indices(inToken: ns.substring(with: m.range)) {
                        if let tt = nums[n] { pointed.insert(tt) } else { stray += 1 }
                    }
                }
                let good = !wrote.isEmpty && pointed == wrote && stray == 0
                if !good { ok = false }
                detail.append("answer \(i + 1): cites \(wrote.count) on screen · its carried marks point at \(pointed.intersection(wrote).count) of them, \(pointed.subtracting(wrote).count) other, \(stray) at nothing")
            }
            // On screen, every mark still opens the entry it was written for (the answer's own citations, unchanged).
            let opens = answers.prefix(2).allSatisfy { a in
                let ns = a.text as NSString
                let shown = CitationReference.citationTokenRegex.matches(in: a.text, range: NSRange(location: 0, length: ns.length))
                    .flatMap { CitationReference.indices(inToken: ns.substring(with: $0.range)) }
                return !shown.isEmpty && shown.allSatisfy { n in a.citations?.contains { $0.index == n && $0.nodeID != nil } == true }
            }
            t.row("s68 · 3 · cite two, then read two more and cite them in one bracket: the next request shows every earlier answer's marks on the entries they were written for, and on screen every mark opens its entry",
                  ok && opens, detail.joined(separator: " | ") + " · on screen \(opens ? "all open" : "a mark opens nothing")")
            ChatReading.shared.removeChat(chat.id)
        }

        // ── 7 · Step 9: an answer citing an entry; the entry taken out; a later question. The request says, by title, which
        // entry was taken out and that the answers written while it was held stand; its text is gone; said once.
        do {
            d.set(true, forKey: "ClaudeFirstPassOff")
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            await lib.groundedSend(query: "Check my library for \(picked[1].title)", store: store, chat: chat)
            d.removeObject(forKey: "ClaudeFirstPassOff")
            let cited = chat.messages.last { $0.role == .assistant }?.citations?.first { $0.nodeID != nil }
            let x = cited?.nodeID ?? ""
            let xText = await store.readInFullText(nodeID: x)
            let probe = String(xText.split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(50))
            await lib.groundedSend(query: "Say more about that.", store: store, chat: chat)   // the tool read is carried
            ChatReading.shared.drop(chat: chat.id, key: "entry:" + x)
            ChatCopies.sweep(chat, store: store)
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "What did the one I just took out say?", store: store, chat: chat)
            let b2 = bodies().first ?? [:]
            let all2 = allText(b2).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let title = titleOf[x] ?? "?"
            let last2 = userTexts(b2).last ?? ""
            let note = last2.components(separatedBy: "\n").first { $0.contains("taken out") || $0.contains("took") } ?? ""
            let says = !x.isEmpty && !all2.contains(probe) && note.contains(title) && note.lowercased().contains("taken out")
                && (note.contains("right when") || note.contains("stand")) && note.contains("retract")
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "OK. Anything else?", store: store, chat: chat)
            let b3 = bodies().first ?? [:]
            let times = userTexts(b3).joined(separator: "\n").components(separatedBy: "\u{201C}\(title)\u{201D}").count - 1
            t.row("s68 · 7 · after a take-out the next request names the entry taken out (by title, its number), says the answers written while it was held stand and aren't to be retracted, without its text; later requests carry that once",
                  says && times >= 1 && !userTexts(b3).dropLast().isEmpty && userTexts(b3).last?.contains("taken out") != true,
                  "text gone \(!all2.contains(probe)) · note \"\(String(note.prefix(160)))\" · named \(times)× in the next request")
            // The same entry marked Private afterwards: the Private rules hold (the exchanges that named it are left out; its
            // title goes nowhere).
            if let k = store.nodes.firstIndex(where: { $0.id == x }) {
                store.nodes[k].isPrivate = true; store.registerCloudBoundary()
                AnthropicClient.debugBodies = []
                await lib.groundedSend(query: "One more thing?", store: store, chat: chat)
                let b4 = bodies().first
                store.nodes[k].isPrivate = false; store.registerCloudBoundary()
                t.row("s68 · 7 · the taken-out entry marked Private later: no request names it again (the note's exchange is left out by the Private rule)",
                      b4.map { !allText($0).contains("\u{201C}\(title)\u{201D}") && !allText($0).contains(probe) } ?? true,
                      b4 == nil ? "nothing sent" : "sent without its title")
            }
            ChatReading.shared.removeChat(chat.id)
        }

        // ── 4 · Step 5 item 2: a mark Claude wrote that no source stands behind stays on screen, as a plain mark (Claude only);
        // a small model's is still dropped; a carried answer gives it back as the number written only when the chat gave it.
        do {
            typealias C = ChatSession.Message.Citation
            let cands = [C(index: 7, nodeID: "n7", title: "Seven", snippet: "")]
            var k = CitationNumberer(candidates: cands, keepUnplaced: true)
            k.feed("You cited your notes as [3] and [4], but they are [7]."); k.settleAll()
            var small = CitationNumberer(candidates: cands)
            small.feed("You cited your notes as [3] and [4], but they are [7]."); small.settleAll()
            let kr = k.result()
            var m = ChatSession.Message(role: .assistant, text: kr.text, citations: kr.citations)
            m.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet 5.5")
            let carriedM = ChatSession.carriedAnswer(m, marks: ["1": 7], chatNumber: ["n7": 7, "gone": 3])
            t.row("s68 · 4 · a Claude mark with no source shows as written (plain, no link) instead of vanishing; a small model's still drops; carried back as the number written only when the chat gave it",
                  kr.text == "You cited your notes as [#3] and [#4], but they are [1]." && kr.citations.count == 1
                    && small.result().text == "You cited your notes as and, but they are [1]."
                    && carriedM == "You cited your notes as [3] and, but they are [7]."
                    && CitationReference.citedIndices(in: kr.text) == [1],
                  "\"\(kr.text)\" · small \"\(small.result().text)\" · carried \"\(carriedM)\"")
        }

        // ── 5/6/8 · sources say how they were used; Claude names entries by title; the take-out sheet's words.
        t.row("s68 · 6 · Claude's opening names an entry by its title with the mark after it, never a bare number as subject or object (Claude's opening only: ClaudeChat.entryRules)",
              ClaudeChat.opening(webTools: false, standingVoice: "").contains("name it by its title and put its number after the title")
                && ClaudeChat.opening(webTools: true, standingVoice: "").contains("Never make a bare number the subject or object"))
        t.row("s68 · 8 · the take-out sheet says its figure is the re-read, not the whole next question",
              ChatHoldingList.rereadWords(usd: 0.0082) == "Re-reading the rest adds about $0.0082 to the next question", ChatHoldingList.rereadWords(usd: 0.0082))

        // ── (a) · a read by tool, then a library-off question, then a library-on one: what Claude read stays carried.
        do {
            d.set(true, forKey: "ClaudeFirstPassOff")
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            await lib.groundedSend(query: "Check my library for \(picked[2].title)", store: store, chat: chat)
            d.removeObject(forKey: "ClaudeFirstPassOff")
            let x = chat.messages.last { $0.role == .assistant }?.citations?.first { $0.nodeID != nil }?.nodeID ?? ""
            let xText = await store.readInFullText(nodeID: x)
            let probe = String(xText.split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(50))
            func has(_ b: [String: Any]) -> Bool { allText(b).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(probe) }
            ChatReading.shared.setLibrary(chat: chat.id, on: false); lib.corpusAware = false
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Give me a one-line summary of what you just read.", store: store, chat: chat)
            let off = bodies().first.map(has) ?? false
            ChatReading.shared.setLibrary(chat: chat.id, on: true); lib.corpusAware = true
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "And one more line on it?", store: store, chat: chat)
            let on = bodies().first.map(has) ?? false
            let bar = ChatHoldingBar.holding(chat, store: store).entries
            t.row("s68 · (a) · a read by tool, then a library-off question, then a library-on one: the entry is carried by both requests and the bar still counts it",
                  !x.isEmpty && off && on && bar.contains(x), "library off carried \(off) · on carried \(on) · bar \(bar.count)")
            ChatReading.shared.removeChat(chat.id)
        }

        // ── (b) · the cost line sums every request of a turn, once each: a three-request tool turn equals the stand-in's
        // replies; and a request the walk-away copy recorded on the answer first is kept, not replaced by the turn's write.
        do {
            d.set(true, forKey: "ClaudeFirstPassOff")
            defer { d.removeObject(forKey: "ClaudeFirstPassOff") }
            func total(_ u: AnthropicClient.Usage) -> Int { u.inputTokens + u.cacheReadTokens + u.cacheWriteTokens + u.outputTokens }
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            AnthropicClient.debugReplyUsages = []; AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Check my library for \(picked[3].title)", store: store, chat: chat)
            let sum = AnthropicClient.debugReplyUsages.reduce(AnthropicClient.Usage()) { $0.adding($1) }
            let line = chat.messages.last { $0.role == .assistant }.flatMap { CloudLedger.shared.answer($0.id) }?.usage ?? .init()
            let requests = bodies().count
            // A walk-away copy's step recorded on the answer before the turn's own write (as when it comes back first).
            let saved = (mode: d.object(forKey: ClaudeHand.modeKey), line: d.object(forKey: ClaudeHand.costLineKey))
            ClaudeHand.mode = .aboveLine; ClaudeHand.costLine = 0.0001
            let away = AnthropicClient.Usage(inputTokens: 1_000, outputTokens: 20, cacheReadTokens: 0, cacheWriteTokens: 0)
            ChatSession.debugWhileCardWaited = { [weak chat] in
                guard let chat else { return }
                ChatSession.recordBackgroundUsage(away, model: "claude-sonnet-5-5", messageID: chat.debugStreamingMessageID)
            }
            AnthropicClient.debugReplyUsages = []
            await lib.groundedSend(query: "Check my library for \(picked[0].title)", store: store, chat: chat)
            ChatSession.debugWhileCardWaited = nil
            d.set(saved.mode, forKey: ClaudeHand.modeKey); d.set(saved.line, forKey: ClaudeHand.costLineKey)
            let sum2 = AnthropicClient.debugReplyUsages.reduce(away) { $0.adding($1) }
            let line2 = chat.messages.last { $0.role == .assistant }.flatMap { CloudLedger.shared.answer($0.id) }?.usage ?? .init()
            t.row("s68 · (b) · the line under an answer sums every request of its turn once (\(requests) requests), and keeps a walk-away copy's request recorded before the turn's own write",
                  requests >= 3 && total(line) == total(sum) && line.outputTokens == sum.outputTokens && total(line2) == total(sum2) && chat.lastPlan != nil,
                  "line \(total(line)) / replies \(total(sum)) · with a copy's step: line \(total(line2)) / replies+copy \(total(sum2)) · card \(chat.lastPlan != nil)")
            ChatReading.shared.removeChat(chat.id)
        }

        // ── review of 7d96697c · the re-check after the card rebuilds from the LIVE record: a carried packet the first check
        // cut stays cut in the rebuild (before: rebuilt uncut from an early copy, and the check had to cut it a second time).
        do {
            let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = true
            let chat = ChatSession(); lib.bindChat(chat)
            await lib.groundedSend(query: "What does \u{201C}\(picked[1].title)\u{201D} say?", store: store, chat: chat)
            let e = picked[1]
            let eText = await store.readInFullText(nodeID: e.id)
            let words = eText.split(whereSeparator: \.isWhitespace).prefix(40).joined(separator: " ")
            let savedPriv = CloudBoundary.privateEntries
            let saved = (mode: d.object(forKey: ClaudeHand.modeKey), line: d.object(forKey: ClaudeHand.costLineKey))
            defer { CloudBoundary.privateEntries = savedPriv; d.set(saved.mode, forKey: ClaudeHand.modeKey); d.set(saved.line, forKey: ClaudeHand.costLineKey) }
            // A synthetic Private entry whose words are the public entry's: the first check cuts it from the carried packet.
            let p1 = CloudBoundary.PrivateMark(id: "5E680000-0000-4000-8000-0000000000A1", title: "Synthetic twin one", fileNames: [], text: words)
            let p2 = CloudBoundary.PrivateMark(id: "5E680000-0000-4000-8000-0000000000A2", title: "Synthetic marked while waiting", fileNames: [], text: "Nothing here matches anything at all in the sample library text.")
            CloudBoundary.privateEntries = { [p1] }
            ClaudeHand.mode = .aboveLine; ClaudeHand.costLine = 0.0001
            ChatSession.debugWhileCardWaited = { CloudBoundary.privateEntries = { [p1, p2] } }   // something else marked Private
            AnthropicClient.debugBodies = []
            await lib.groundedSend(query: "Thanks. Anything else in it?", store: store, chat: chat)
            ChatSession.debugWhileCardWaited = nil
            let q = chat.messages.last { $0.role == .user }
            let rec = q.flatMap { ChatReading.shared.record(chat.id)?.question($0.id) }
            let firstQ = chat.messages.first { $0.role == .user }
            let cut = firstQ.flatMap { ChatReading.shared.record(chat.id)?.question($0.id) }?.cut ?? []
            let sent = bodies().first.map { !allText($0).contains(String(words.prefix(60))) } ?? false
            t.row("review 7d96697c · a carried packet cut by the Private check stays cut when the card's re-check rebuilds (from the live record): the check cuts it once, not again",
                  chat.lastPlan != nil && !cut.isEmpty && sent && (rec?.leftOut?.count ?? 0) == 1,
                  "card \(chat.lastPlan != nil) · cut kept \(cut) · sent without it \(sent) · left-out hits \(rec?.leftOut?.count ?? 0)")
            ChatReading.shared.removeChat(chat.id)
        }
        d.removeObject(forKey: "ClaudeFirstPassOff")
    }
}
#endif

#if DEBUG
/// ★ s68 (builder I) — T's check, sitting 1, step 13: "Something Private left out, quietly". Part `s68i` of
/// `-CloudKeysSelfTest`, on the stand-in, Sample Library only. His question names an entry he marked Private; AirPad's
/// first pass sent a like-named person card instead, and no "Left out … marked Private" line showed (the entry was never
/// gathered, so the check had nothing to leave out). Rows: the bytes (nothing of the Private entry in any request beyond
/// his own typed words), the line on the first pass, on Claude's search_library (passage, card and away paths), and the
/// control (`PrivateUnsentShadowOff`: the code before the fix records nothing, so the line row's test is false).
extension ChatRemembersSelfTest {
    static let s68iTitle = "Joaquin on cooking as commonplace alchemy"
    static let s68iQuestion = "What did I write in Joaquin on cooking as commonplace alchemy?"

    static func s68i(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("s68i · pointed at the stand-in", false); return }
        let sample = store.sampleNodeIDs
        guard !sample.isEmpty, let target = store.nodes.first(where: { sample.contains($0.id) && $0.title == s68iTitle }),
              let k = store.nodes.firstIndex(where: { $0.id == target.id }) else {
            t.row("s68i · the Sample Library holds \"\(s68iTitle)\" (needs -SampleSeedDemo)", false); return
        }
        let d = UserDefaults.standard
        let saved = (auto: d.object(forKey: "PlanCardAuto"), off: d.object(forKey: "ClaudeFirstPassOff"))
        defer {
            d.set(saved.auto, forKey: "PlanCardAuto"); d.set(saved.off, forKey: "ClaudeFirstPassOff")
            d.removeObject(forKey: "PrivateUnsentShadowOff")
            store.nodes[k].isPrivate = false; store.registerCloudBoundary()
        }
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        // What the scan looks for: its id, its title, and every 40-character run of its text (the canary's rule).
        let text = await store.readInFullText(nodeID: target.id)
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var needles: [String] = [target.id.lowercased(), target.title.lowercased()]
        var i = flat.startIndex
        while flat.distance(from: i, to: flat.endIndex) >= 40 {
            needles.append(String(flat[i..<flat.index(i, offsetBy: 40)]).lowercased())
            i = flat.index(i, offsetBy: 20, limitedBy: flat.endIndex) ?? flat.endIndex
        }
        /// Every string a body sends, minus his own typed words (`ownWords`: the question as typed is exempt from the check,
        /// and it names the entry) and minus Claude's own search words (a tool call's "query", written from his, and the
        /// search result's header that repeats them: `Entries matching "<query>"`).
        func scanned(_ b: [String: Any], typed: String) -> String {
            var out: [String] = [], queries: [String] = []
            func walk(_ v: Any, key: String?) {
                if let s = v as? String {
                    if key == "query" { queries.append(s) } else if key != "data" && key != "signature" { out.append(s) }
                }
                else if let x = v as? [String: Any] { for (kk, y) in x { walk(y, key: kk) } }
                else if let a = v as? [Any] { for y in a { walk(y, key: key) } }
            }
            walk(b["system"] ?? "", key: nil); walk(b["messages"] ?? [], key: nil)
            var all = out.joined(separator: "\n").replacingOccurrences(of: typed, with: " ")
            for q in queries where !q.isEmpty { all = all.replacingOccurrences(of: "\"\(q)\"", with: " ") }
            return all.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        func leaks(_ bodies: [[String: Any]], typed: String) -> [String] {
            var hits: [String] = []
            for b in bodies { let s = scanned(b, typed: typed); for n in needles where s.contains(n) { hits.append(n == target.id.lowercased() ? "id" : n == target.title.lowercased() ? "title" : "text run") } }
            return hits
        }
        func titleTimes(_ bodies: [[String: Any]]) -> (title: Int, typed: Int) {
            bodies.reduce((0, 0)) { acc, b in
                let s = allText(b)
                return (acc.0 + s.components(separatedBy: target.title).count - 1, acc.1 + s.components(separatedBy: s68iQuestion).count - 1)
            }
        }
        store.nodes[k].isPrivate = true; store.registerCloudBoundary()
        let lib = LibrarianState(); lib.selectedScope = .nodeIDs(sample); lib.corpusAware = true

        // ── 1 · his question, AirPad's own first pass (T's case) ──
        d.removeObject(forKey: "ClaudeFirstPassOff")
        AnthropicClient.debugBodies = []
        let chat = ChatSession(); lib.bindChat(chat)
        await lib.groundedSend(query: s68iQuestion, store: store, chat: chat)
        let b1 = bodies()
        let a1 = chat.messages.last { $0.role == .assistant }
        let q1 = a1.flatMap { ChatReading.shared.question(answering: $0.id, chat: chat.id) }
        let shown1 = PrivateLeftOutLine.shown(q1)
        // The line before this fix showed iff the check's own `leftOut` was non-empty: here it is empty (nothing was gathered).
        let oldLine = q1?.leftOut?.isEmpty == false
        let leak1 = leaks(b1, typed: s68iQuestion)
        let times1 = titleTimes(b1)
        let read1 = a1?.readReceipt?.readTitles ?? []
        t.row("s68i · 13 · bytes: his question with \"\(s68iTitle)\" Private — no request carries its id, its title or any 40-character run of its text beyond the words he typed (his typed question is exempt as ownWords, and it names the entry)",
              !b1.isEmpty && leak1.isEmpty && times1.title == times1.typed,
              "\(b1.count) request(s) · title appears \(times1.title)× = inside his typed question \(times1.typed)× · leaks \(leak1.isEmpty ? "none" : leak1.joined(separator: ","))"
                + " · first pass read \(read1.isEmpty ? "nothing" : read1.joined(separator: "; ")) · \(needles.count) needles")
        t.row("s68i · 13 · the line: \"\(PrivateLeftOutLine.line(items: 1, entries: 1))\" shows under the answer and names that entry on this phone (the first pass would have sent it)",
              shown1?.text == PrivateLeftOutLine.line(items: 1, entries: 1) && shown1?.entries == [target.id]
                && CloudBoundary.entryTitle(target.id) == s68iTitle,
              (shown1.map { "\($0.text) · entries \($0.entries.count)" } ?? "no line") + " · the old line's test (check's leftOut non-empty): \(oldLine)")

        // ── 2 · the control: the code before the fix (no comparison) records nothing → no line ──
        d.set(true, forKey: "PrivateUnsentShadowOff")
        AnthropicClient.debugBodies = []
        let chatC = ChatSession(); lib.bindChat(chatC)
        await lib.groundedSend(query: s68iQuestion, store: store, chat: chatC)
        d.removeObject(forKey: "PrivateUnsentShadowOff")
        let aC = chatC.messages.last { $0.role == .assistant }
        let shownC = PrivateLeftOutLine.shown(aC.flatMap { ChatReading.shared.question(answering: $0.id, chat: chatC.id) })
        let bC = bodies()
        // Amend 12-28h — the comparison now also gives Claude its one content-free sentence (he named the entry): the rest
        // of the request is byte for byte the same.
        let namedLine = (" " + ClaudeChat.privateNamedSentence(1) + " " + ClaudeChat.privateNamedRule(1)).lowercased()
        t.row("s68i · 13 · control: without the comparison (the code before) the same question shows no line — the line row above fails there; and the comparison changes no byte of the request beyond amend 12-28h's sentence",
              aC != nil && shownC == nil && !oldLine && bC.count == b1.count
                && zip(bC, b1).allSatisfy { scanned($0, typed: s68iQuestion) == scanned($1, typed: s68iQuestion).replacingOccurrences(of: namedLine, with: "") },
              "line \(shownC?.text ?? "none") · requests \(bC.count) vs \(b1.count)")

        // ── 3 · Claude's search_library (the first pass off: Claude looks itself), on the stand-in ──
        d.set(true, forKey: "ClaudeFirstPassOff")
        let ask = "Check my library for \(s68iTitle)"
        AnthropicClient.debugBodies = []
        let chatS = ChatSession(); lib.bindChat(chatS)
        await lib.groundedSend(query: ask, store: store, chat: chatS)
        d.removeObject(forKey: "ClaudeFirstPassOff")
        let bS = bodies()
        let aS = chatS.messages.last { $0.role == .assistant }
        let shownS = PrivateLeftOutLine.shown(aS.flatMap { ChatReading.shared.question(answering: $0.id, chat: chatS.id) })
        let searched = bS.contains { b in ((b["messages"] as? [[String: Any]]) ?? []).contains { m in
            ((m["content"] as? [[String: Any]]) ?? []).contains { $0["type"] as? String == "tool_result" } } }
        let leakS = leaks(bS, typed: ask)
        t.row("s68i · 13 · search_library: Claude's search would have listed it → the line shows, naming it; no request carries anything of it beyond his typed words and Claude's own search words",
              searched && leakS.isEmpty && shownS?.entries == [target.id],
              "\(bS.count) request(s) · tool result sent \(searched) · leaks \(leakS.isEmpty ? "none" : leakS.joined(separator: ",")) · line \(shownS?.text ?? "none")")

        // ── 4 · the runner on each search path: passages, the card alone (Part E), away (words only) ──
        func runner(_ c: ChatSession) -> ClaudeLibraryRunner {
            let r = ClaudeLibraryRunner(store: store, state: lib, chat: c, on: true); r.spentUSD = -1_000; return r
        }
        let rP = runner(ChatSession())
        let onP = await rP.searchLibrary(input: ["query": "commonplace alchemy cooking"], firstFree: 1, background: false)
        let rA = runner(ChatSession())
        let awayP = await rA.searchLibrary(input: ["query": "commonplace alchemy cooking"], firstFree: 1, background: true)
        let qv = await CardEmbeddingService.shared.embed("commonplace alchemy cooking") ?? []
        let sh = await store.privateShadowMatches(vector: qv, ids: [target.id])
        t.row("s68i · 13 · search_library, passages / away: the entry it would have listed is recorded for the line, and Claude's reply still names nothing of it",
              rP.unsent == [target.id] && rA.unsent == [target.id] && !onP.text.contains(target.title) && !awayP.text.contains(target.title),
              "on screen \(rP.unsent.count) · away \(rA.unsent.count) · best passage \(String(format: "%.2f", sh.passages.first?.score ?? 0)) · card \(String(format: "%.2f", sh.cards.first?.score ?? 0))")
        store.nodes[k].isPrivate = false
        if let card = store.nodes.first(where: { $0.id.hasPrefix(cardOnlyID) }), let kc = store.nodes.firstIndex(where: { $0.id == card.id }) {
            store.nodes[kc].isPrivate = true; store.registerCloudBoundary()
            let rC = runner(ChatSession())
            let onC = await rC.searchLibrary(input: ["query": cardOnlyQuery], firstFree: 1, background: false)
            store.nodes[kc].isPrivate = false
            // The control: the same search with the entry not in the room at all lists the same reply.
            lib.selectedScope = .nodeIDs(sample.subtracting([card.id])); store.registerCloudBoundary()
            let absent = await runner(ChatSession()).searchLibrary(input: ["query": cardOnlyQuery], firstFree: 1, background: false)
            lib.selectedScope = .nodeIDs(sample)
            t.row("s68i · 13 · search_library, by its card alone (Part E): the entry it would have listed is recorded for the line; the reply equals the one with the entry absent",
                  rC.unsent == [card.id] && onC.text == absent.text && !rC.debugCardScored.contains(card.id),
                  "recorded \(rC.unsent.count) · reply unchanged \(onC.text == absent.text)")
        } else { t.row("s68i · the Part E card-only entry is in the Sample Library", false) }
        store.registerCloudBoundary()

        // ── the bytes scan's own control: the same question with the entry NOT Private sends it, and the scan finds it ──
        store.nodes[k].isPrivate = false; store.registerCloudBoundary()
        AnthropicClient.debugBodies = []
        let chatP = ChatSession(); lib.bindChat(chatP)
        await lib.groundedSend(query: s68iQuestion, store: store, chat: chatP)
        let leakP = leaks(bodies(), typed: s68iQuestion)
        let aP = chatP.messages.last { $0.role == .assistant }
        t.row("s68i · 13 · control for the bytes row: the same question with the entry not Private sends it, and the same scan finds it (and no line shows)",
              leakP.contains("text run") && PrivateLeftOutLine.shown(aP.flatMap { ChatReading.shared.question(answering: $0.id, chat: chatP.id) }) == nil,
              "scan found \(Set(leakP).sorted().joined(separator: ", "))")

        // ── 5 · the count: an entry the check left out and the comparison found is one item, not two ──
        var q = ChatReadingRecord.Question(id: "x"); q.leftOut = ["a"]; q.unsent = ["a", "b"]
        let both = PrivateLeftOutLine.shown(q)
        t.row("s68i · 13 · the line counts each entry once across the check and the comparison",
              both?.items == 2 && both?.entries == ["a", "b"] && both?.text == PrivateLeftOutLine.line(items: 2, entries: 2), both?.text ?? "none")
    }
}
#endif

#if DEBUG
/// ★ Amend 12-28h (T: "Claude should be told") — part `a28h` of `-CloudKeysSelfTest`, on the stand-in, Sample Library only.
/// When his message NAMES an entry marked Private (the pin: its title typed whole as words, or quoted), Claude's request
/// carries AirPad's count sentence and the rule for it; nothing of the entry. When a Private entry would only have been
/// listed (a question naming no entry, Claude's search_library), Claude is told nothing: the line on screen is all.
/// Rows: (t) "named" either side of the bar; (a) his step 13; the control (`PrivateNamedOff` = the code before);
/// (b) a question naming no entry whose only matches are Private; (b2) Claude's own search_library.
extension ChatRemembersSelfTest {
    static func a1228h(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard AnthropicClient.baseURL.host == "127.0.0.1" else { t.row("a28h · pointed at the stand-in", false); return }
        let sample = store.sampleNodeIDs
        guard !sample.isEmpty, let target = store.nodes.first(where: { sample.contains($0.id) && $0.title == s68iTitle }),
              let k = store.nodes.firstIndex(where: { $0.id == target.id }),
              let card = store.nodes.first(where: { sample.contains($0.id) && $0.title == "Joaquin" }),
              let kc = store.nodes.firstIndex(where: { $0.id == card.id }),
              let brew = store.nodes.first(where: { sample.contains($0.id) && $0.title.hasPrefix("cold brew isn") }) else {
            t.row("a28h · the Sample Library holds \"\(s68iTitle)\", \"Joaquin\" and \"cold brew isn't cold coffee\" (needs -SampleSeedDemo)", false); return
        }
        let d = UserDefaults.standard
        let saved = (auto: d.object(forKey: "PlanCardAuto"), off: d.object(forKey: "ClaudeFirstPassOff"))
        defer {
            d.set(saved.auto, forKey: "PlanCardAuto"); d.set(saved.off, forKey: "ClaudeFirstPassOff")
            d.removeObject(forKey: "PrivateNamedOff")
            store.nodes[k].isPrivate = false; store.nodes[kc].isPrivate = false; store.registerCloudBoundary()
        }
        d.set("send", forKey: "PlanCardAuto")
        d.removeObject(forKey: "ClaudeFirstPassOff")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let told = ClaudeChat.privateNamedSentence(1), rule = ClaudeChat.privateNamedRule(1)
        let titleWords = Set(CloudBoundary.words(target.title).filter { $0.count > 2 })

        // ── (t) "named" decided by the pin, either side of the bar (pure: the Sample Library's titles) ──
        let room = store.nodes.filter { sample.contains($0.id) }
        let rows: [(q: String, id: String, named: Bool)] = [
            (s68iQuestion, target.id, true),
            ("what did i write in joaquin on cooking as commonplace alchemy", target.id, true),
            ("Joaquin on cooking as commonplace alchemy: what was the point?", target.id, true),
            ("Read me \u{201C}\(s68iTitle)\u{201D}", target.id, true),
            ("What did Joaquin say about cooking as commonplace alchemy?", target.id, false),
            ("Joaquin on cooking as alchemy, what did I make of it?", target.id, false),
            ("Tell me about \"Joaquin on cooking\"", target.id, false),
            ("What did I write about commonplace alchemy?", target.id, false),
            ("What did I say in \(brew.title)?", brew.id, true),
            ("Is cold brew less acidic than cold coffee?", brew.id, false),
        ]
        var tableOK = true
        for r in rows {
            let named = LibrarianState.claudeNamedPrivate(question: r.q, room: room, privateIDs: [r.id]) == [r.id]
            let sim = LibrarianState.debugTitleCoverage(question: r.q, nodeID: r.id, nodes: room)
            if named != r.named { tableOK = false }
            t.info("a28h · named table · \"\(r.q)\" → title words covered \(String(format: "%.2f", sim.coverage))"
                   + " · title match (read(title)) \(sim.titleMatch ? "yes" : "no") · named (pin) \(named ? "YES" : "no")")
        }
        t.row("a28h · named = the first pass's pin (title typed whole as words, or quoted); a near-miss title (every word shared, not as its title) falls on the quiet side",
              tableOK, "\(rows.count) rows as expected: \(tableOK)")

        store.nodes[k].isPrivate = true; store.registerCloudBoundary()
        let lib = LibrarianState(); lib.selectedScope = .nodeIDs(sample); lib.corpusAware = true
        func ask(_ q: String) async -> (bodies: [[String: Any]], chat: ChatSession, q: ChatReadingRecord.Question?) {
            AnthropicClient.debugBodies = []
            let chat = ChatSession(); lib.bindChat(chat)
            await lib.groundedSend(query: q, store: store, chat: chat)
            let a = chat.messages.last { $0.role == .assistant }
            return (bodies(), chat, a.flatMap { ChatReading.shared.question(answering: $0.id, chat: chat.id) })
        }
        /// The last user message of the first request: material, the turn line, then "Question: …".
        func message(_ b: [[String: Any]]) -> String { b.first.flatMap { userTexts($0).last } ?? "" }
        func turnLine(_ m: String) -> String {
            guard let q = m.range(of: "\n\nQuestion: ", options: .backwards), let o = m[..<q.lowerBound].range(of: "(Today is ", options: .backwards) else { return "" }
            return String(m[o.lowerBound..<q.lowerBound])
        }

        // ── (a) his step 13: the question names the Private entry ──
        let (b1, chat1, q1) = await ask(s68iQuestion)
        let m1 = message(b1), line1 = turnLine(m1)
        let everyRequest = !b1.isEmpty && b1.allSatisfy { userTexts($0).joined(separator: "\n").contains(told + " " + rule) }
        let draftWords = Set(CloudBoundary.words(told + " " + rule))
        let all1 = b1.map(allText).joined(separator: "\n")
        let titleOutside = all1.components(separatedBy: target.title).count - 1, typed = all1.components(separatedBy: s68iQuestion).count - 1
        let shown1 = PrivateLeftOutLine.shown(q1)
        t.row("a28h · (a) his step 13 — \"\(s68iTitle)\" Private, his question names it: the request carries AirPad's sentence and the rule, in the turn line",
              everyRequest && line1.contains(told + " " + rule),
              "\(b1.count) request(s) · turn line: \(line1)")
        t.row("a28h · (a) the sentence and rule carry nothing of the entry: no title word, no id, no date; the title appears only inside his typed question",
              draftWords.isDisjoint(with: titleWords) && !(told + rule).contains(target.id) && !(told + rule).contains(where: \.isNumber)
                && titleOutside == typed && !all1.lowercased().contains(target.id.lowercased()),
              "title \(titleOutside)× = in his typed words \(typed)× · shared title words \(draftWords.intersection(titleWords).sorted())")
        // The like-named person card may still go (the pin matched it); nothing in the request presents it as the one named.
        let cardSent = m1.contains("ENTRIES READ IN FULL") && m1.contains(card.title)
        let rest = m1.replacingOccurrences(of: told + " " + rule, with: " ").replacingOccurrences(of: s68iQuestion, with: " ")
        let presents = ["named", "asked for", "the entry you", "the one you"].filter { rest.lowercased().contains($0) }
        t.row("a28h · (a) the like-named person card \"Joaquin\" may still be sent; nothing else in the message calls it the entry named (only AirPad's sentence speaks of a named entry, and says it is left out)",
              presents.isEmpty, "card sent \(cardSent) · other 'named' wording: \(presents.isEmpty ? "none" : presents.joined(separator: ", "))")
        let a1 = chat1.messages.last { $0.role == .assistant }
        t.row("a28h · (a) the instruction reached the stand-in and it answered (only his key shows what Claude does with it); the line shows under the answer",
              chat1.lastError == nil && !(a1?.text ?? "").isEmpty && shown1?.entries == [target.id],
              "answer \(a1?.text.count ?? 0) chars · line \(shown1?.text ?? "none")")

        // ── control: the code before (no sentence) — the row (a) test is false there ──
        d.set(true, forKey: "PrivateNamedOff")
        let (bC, _, qC) = await ask(s68iQuestion)
        d.removeObject(forKey: "PrivateNamedOff")
        let mC = message(bC)
        t.row("a28h · control: without amend 12-28h (PrivateNamedOff) the same question carries no sentence (row (a) fails there), the line still shows, and the message is otherwise byte-identical",
              !bC.isEmpty && !mC.contains(told) && PrivateLeftOutLine.shown(qC)?.entries == [target.id]
                && mC == m1.replacingOccurrences(of: " " + told + " " + rule, with: ""),
              "sentence \(mC.contains(told)) · rest identical \(mC == m1.replacingOccurrences(of: " " + told + " " + rule, with: ""))")

        // ── (b) a question naming no entry, whose only matches are Private (the entry and the like-named card) ──
        store.nodes[kc].isPrivate = true; store.registerCloudBoundary()
        let qB = "What did I write about commonplace alchemy?"
        let (bB, _, recB) = await ask(qB)
        let shownB = PrivateLeftOutLine.shown(recB)
        t.row("a28h · (b) \"\(qB)\" (names no entry; its only matches Private): no such sentence in any request; the line still records it on screen",
              !bB.isEmpty && !bB.contains { allText($0).contains(told) || allText($0).contains("marked Private") } && !(shownB?.entries ?? []).isEmpty,
              "\(bB.count) request(s) · line \(shownB?.text ?? "none") · turn line: \(turnLine(message(bB)))")
        store.nodes[kc].isPrivate = false; store.registerCloudBoundary()

        // ── (b2) Claude's own search_library would have listed it: not told ──
        let qS = "Check my library for commonplace alchemy"
        let (bS, _, recS) = await ask(qS)
        let searched = bS.contains { b in ((b["messages"] as? [[String: Any]]) ?? []).contains { m in
            ((m["content"] as? [[String: Any]]) ?? []).contains { $0["type"] as? String == "tool_result" } } }
        t.row("a28h · (b2) \"\(qS)\": search_library ran; no request tells Claude of a Private entry; the line shows",
              searched && !bS.contains { allText($0).contains(told) || allText($0).contains("marked Private") }
                && PrivateLeftOutLine.shown(recS)?.entries.contains(target.id) == true,
              "\(bS.count) request(s) · tool result \(searched) · line \(PrivateLeftOutLine.shown(recS)?.text ?? "none")")

        // ── ★ review s69 (finding 3): "named" = the WHOLE title in his message (as words, or quoted whole) ──
        do {
            func synth(_ id: String, _ title: String) -> Node { Node(id: id, createdAt: Date(), updatedAt: Date(), title: title, summary: "", tags: []) }
            let tripA = synth("s69-trip-a", "Trip to Lisbon in spring"), tripB = synth("s69-trip-b", "Trip notes"), bday = synth("s69-bday", "Birthday")
            let synthRoom = room + [tripA, tripB, bday]
            let pIDs: Set<String> = [tripA.id, tripB.id, bday.id]
            let quotedWord = LibrarianState.claudeNamedPrivate(question: "what does \"trip\" mean?", room: synthRoom, privateIDs: pIDs)
            let oneWord = LibrarianState.claudeNamedPrivate(question: "ideas for a birthday party", room: synthRoom, privateIDs: pIDs)
            let whole = LibrarianState.claudeNamedPrivate(question: "What did I write in trip notes?", room: synthRoom, privateIDs: pIDs)
            let quotedWhole = LibrarianState.claudeNamedPrivate(question: "Read me \"Birthday\"", room: synthRoom, privateIDs: pIDs)
            t.row("a28h · s69 named table: a quoted word that only starts titles (\"trip\") names none; a one-word title met as a plain word (\"birthday\") names none; a title typed whole (\"trip notes\") or quoted whole (\"Birthday\") names it",
                  quotedWord.isEmpty && oneWord.isEmpty && whole == [tripB.id] && quotedWhole == [bday.id],
                  "trip \(quotedWord.count) · birthday \(oneWord.count) · trip notes \(whole.count) · quoted Birthday \(quotedWhole.count)")
        }
        do {
            // The same, end to end on Claude: two Sample entries renamed "Trip…" and one "Birthday", all Private.
            let spare = store.nodes.indices.filter { sample.contains(store.nodes[$0].id) && !store.nodes[$0].isMeta && !store.nodes[$0].isPrivate
                && ![target.id, card.id, brew.id].contains(store.nodes[$0].id) }.prefix(3)
            if spare.count == 3 {
                let idx = Array(spare), originals = idx.map { store.nodes[$0].title }
                let renamed = ["Trip to Lisbon in spring", "Trip notes", "Birthday"]
                for (i, k) in idx.enumerated() { store.nodes[k].title = renamed[i]; store.nodes[k].isPrivate = true }
                store.registerCloudBoundary()
                let told2 = ClaudeChat.privateNamedSentence(2)
                func toldAny(_ b: [[String: Any]]) -> Bool { b.contains { allText($0).contains(told) || allText($0).contains(told2) || allText($0).contains("marked Private") } }
                let (bT, _, qT) = await ask("what does \"trip\" mean?")
                let (bD, _, qD) = await ask("ideas for a birthday party")
                for (i, k) in idx.enumerated() { store.nodes[k].title = originals[i]; store.nodes[k].isPrivate = false }
                store.registerCloudBoundary()
                let trips = Set([store.nodes[idx[0]].id, store.nodes[idx[1]].id])
                t.row("a28h · s69 · `what does \"trip\" mean?` with Private \"Trip…\" entries: no sentence in any request; the pin still picks them (the line lists them)",
                      !bT.isEmpty && !toldAny(bT) && trips.isSubset(of: Set(PrivateLeftOutLine.shown(qT)?.entries ?? [])),
                      "\(bT.count) request(s) · line \(PrivateLeftOutLine.shown(qT)?.text ?? "none")")
                t.row("a28h · s69 · \"ideas for a birthday party\" with a Private \"Birthday\": no sentence in any request; the pin still picks it (the line lists it)",
                      !bD.isEmpty && !toldAny(bD) && (PrivateLeftOutLine.shown(qD)?.entries ?? []).contains(store.nodes[idx[2]].id),
                      "\(bD.count) request(s) · line \(PrivateLeftOutLine.shown(qD)?.text ?? "none")")
            } else { t.row("a28h · s69 · three spare Sample entries", false) }
        }

        // ── the count: two named Private entries → the plural sentence ──
        let two = ClaudeChat.turnLine({ var f = ClaudeChat.TurnFacts(); f.privateNamed = 2; return f }())
        let none = ClaudeChat.turnLine(ClaudeChat.TurnFacts())
        t.row("a28h · two named → the count sentence; none named → the turn line exactly as before",
              two.contains(ClaudeChat.privateNamedSentence(2)) && !none.contains("Private"), two)
    }
}
#endif
