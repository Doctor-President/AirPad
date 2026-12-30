#if DEBUG
import Foundation
import UIKit

/// ★ Fix-up 3 (1.7) — `-ChatCopySelfTest` (with `-SampleSeedDemo`): "Copy chat" puts the whole chat on the clipboard as
/// plain Markdown — every turn, in order, exactly once, with the lines under each answer — and nothing the screen
/// doesn't show. A synthetic chat in a scratch store (no chat of T's): a library answer, a web answer (its search row in
/// the model's words, its sources), a Claude answer with its cost line and "What it read", an answer the Private check
/// left something out of, a stopped answer, a held (partial) answer, an app line, and a message stamped with another
/// chat. Controls: the hidden reading packet, the system prompt, the Private entry's title and the foreign message are
/// each present in the chat's own data (so their absence is not an accident of the fixture).
@MainActor
enum ChatCopySelfTest {
    static func run(store: CorpusStore) async -> String {
        typealias M = ChatSession.Message
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        let chats = ChatStore(); await chats.loadIfNeeded()
        let session = ChatSession(); session.store = chats
        let chatID = UUID(), other = UUID(), now = Date()
        // Entries with titles of three words or more (a common one-word title would also be taken out of the fixture's words).
        let privateEntry = store.nodes.first { !$0.isMeta && $0.title.split(separator: " ").count >= 3 } ?? store.nodes.first { !$0.isMeta }
        let privateTitle = "QZPRIVATETITLE"
        // 1 · a library answer (its packet hidden in modelText, its system prompt)
        var q1 = M(role: .user, text: "QZC-Q1 what do the entries say about tides?", modelText: "QZPACKET the hidden reading packet", systemPrompt: "QZSYSTEM the prompt")
        q1.attachedFile = "QZFILE notes.pdf · 3 pages"
        var a1 = M(role: .assistant, text: "QZC-A1 Tides follow the moon.¹", citations: [.init(index: 1, nodeID: "node-1", title: "QZSRC Tide notes", snippet: "QZSNIPPET hidden")],
                   readReceipt: .init(readInFull: 1, skimmed: 3, partial: false, readTitles: ["QZREAD Tide notes"]))
        a1.provenance = ChatProvenance(route: .apple, model: "Apple Intelligence", name: "Apple Intelligence", library: true)
        // 2 · a web answer: the search row in the model's words, a web source
        let q2 = M(role: .user, text: "QZC-Q2 what happened with tides this week?")
        var row2 = M(role: .activity, text: "Searched the web")
        row2.activity = ChatSession.ToolActivity(icon: "globe", label: "Searched the web", detail: "QZWORDS spring tide news this week",
                                                 links: [ToolLink(title: "QZLINK", url: "https://example.com/tides", snippet: nil, published: nil)], wordsBy: .model)
        var a2 = M(role: .assistant, text: "QZC-A2 A spring tide came this week.¹",
                   citations: [.init(index: 1, url: "https://example.com/tides", title: "QZWEBSRC Tide news", snippet: "")])
        a2.provenance = ChatProvenance(route: .server, model: "qz-server-model", name: "qz-server-model", web: true)
        // 3 · a Claude answer (cost line, What it read) that the Private check left something out of
        let q3 = M(role: .user, text: "QZC-Q3 and what do my notes add?")
        var a3 = M(role: .assistant, text: "QZC-A3 Your notes add a table of heights.")
        a3.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "Claude Sonnet", library: true)
        // 4 · a stopped answer, 5 · a held (partial) answer
        let q4 = M(role: .user, text: "QZC-Q4 write a long list")
        var a4 = M(role: .assistant, text: "QZC-A4 One, two"); a4.stopped = .user
        let q5 = M(role: .user, text: "QZC-Q5 and the neap tides?")
        var a5 = M(role: .assistant, text: "QZC-A5 Neap tides are", isPartial: true, requestID: "qz-held")
        // an app line after the last answer, and a message stamped with another chat
        var app = M.appNotice("QZC-APP the library is off for this chat.")
        app.appNote = nil
        var foreign = M(role: .assistant, text: "QZFOREIGN an answer from another chat"); foreign.chatID = other
        // ★ Review fix (fx3 #1) · 6 · a Claude answer that read a Private entry: one marked Private NOW (read before it was
        // marked: the store's mark) and one Private THEN (the entry this chat's check left out, above). Its receipt names the
        // first, its "What it read" and sources name both. 7 · an answer whose receipt carries an older title of the entry
        // marked now (the chat's reading record has its id).
        let nonMeta = store.nodes.filter { !$0.isMeta && $0.title.split(separator: " ").count >= 3 }
        let thenEntry = privateEntry
        var nowEntry = nonMeta.first { $0.id != thenEntry?.id && !$0.isPrivate && $0.title != thenEntry?.title }
        let nowTitle = nowEntry?.title ?? "QZNOWTITLE", thenTitle = thenEntry.map { $0.title.isEmpty ? privateTitle : $0.title } ?? privateTitle
        let q6 = M(role: .user, text: "QZC-Q6 what did I write about heights?")
        var a6 = M(role: .assistant, text: "QZC-A6 Two entries mention heights.¹²",
                   citations: [.init(index: 1, nodeID: nowEntry?.id ?? "qz-now", title: nowTitle, snippet: ""), .init(index: 2, nodeID: thenEntry?.id ?? "qz-then", title: thenTitle, snippet: ""),
                               .init(index: 3, nodeID: "node-3", title: "QZPUBSRC Open notes", snippet: "")],
                   readReceipt: .init(readInFull: 1, skimmed: 0, partial: false, readTitles: [nowTitle]))
        a6.provenance = a3.provenance
        let q7 = M(role: .user, text: "QZC-Q7 and the older one?")
        var a7 = M(role: .assistant, text: "QZC-A7 It lists the heights.", readReceipt: .init(readInFull: 1, skimmed: 0, partial: false, readTitles: ["QZOLDNAME of the entry"]))
        a7.provenance = a1.provenance
        // ★ Review round 2 · 8 · his own typed question names the entry marked now; the answer quotes the entry Private then
        // (in capitals: the match ignores case).
        var q8 = M(role: .user, text: "QZC-Q8 What does my entry \u{201C}\(nowTitle)\u{201D} say?")
        q8.attachedFile = "\(nowTitle).pdf · 2 pages"   // round 4 — his file, named after the entry
        // Round 4 · AirPad's own notice naming the entry (as LibrarianSubjectLookup posts it).
        var note2 = M.appNotice("QZC-NOTE2 I couldn't find anything about \(nowTitle) in your notes.")
        note2.appNote = nil
        var a8 = M(role: .assistant, text: "QZC-A8 It is the one called \(thenTitle.uppercased()), and it is short.")
        a8.provenance = a3.provenance
        a8.scopeNote = "QZC-SCOPE Read *\(nowTitle)* because your words matched it."   // s71 — a word-matched read's note
        // Round 3 · 9 · an entry Private in this chat's record and deleted since: its title is kept only by a source here.
        let q9 = M(role: .user, text: "QZC-Q9 and what about QZGONE Old diary?")
        var a9 = M(role: .assistant, text: "QZC-A9 QZGONE Old diary is not in the library now.", citations: [.init(index: 1, nodeID: "qz-gone", title: "QZGONE Old diary", snippet: "")])
        a9.provenance = a3.provenance
        let msgs = [q1, a1, q2, row2, a2, q3, a3, q4, a4, q5, a5, app, foreign, q6, a6, q7, a7, q8, a8, note2, q9, a9]
        chats.upsert(Chat(id: chatID, title: "QZC chat", createdAt: now, updatedAt: now, messages: msgs))
        ChatReading.shared.noteAnswer(chat: chatID, question: q3.id, answer: a3.id, marks: [:])
        ChatReading.shared.noteLeftOut(chat: chatID, question: q3.id, entries: [privateEntry?.id ?? "qz-private"])
        CloudLedger.shared.recordAnswer(a3.id, CloudAnswerInfo(model: "claude-sonnet-5-5", usage: .init(inputTokens: 1200, outputTokens: 80),
                                                               estimateUSD: ClaudePrices.estimate(.init(inputTokens: 1200, outputTokens: 80), model: "claude-sonnet-5-5"),
                                                               priceTableDate: ClaudePrices.asOf, readEntries: [CloudReadEntry(nodeID: "node-2", title: "QZCLAUDEREAD Heights")],
                                                               historyTurns: 2, droppedHistoryTurns: 0, readInFull: []))
        ChatReading.shared.noteAnswer(chat: chatID, question: q6.id, answer: a6.id, marks: [:])
        ChatReading.shared.noteAnswer(chat: chatID, question: q9.id, answer: a9.id, marks: [:])
        ChatReading.shared.noteLeftOut(chat: chatID, question: q9.id, entries: ["qz-gone"])
        ChatReading.shared.noteAnswer(chat: chatID, question: q7.id, answer: a7.id, marks: [:])
        ChatReading.shared.noteReads(chat: chatID, question: q7.id, reads: [.init(id: nowEntry?.id ?? "qz-now", whole: true, at: now.timeIntervalSince1970)])
        CloudLedger.shared.recordAnswer(a6.id, CloudAnswerInfo(model: "claude-sonnet-5-5", usage: .init(inputTokens: 900, outputTokens: 40),
                                                               estimateUSD: ClaudePrices.estimate(.init(inputTokens: 900, outputTokens: 40), model: "claude-sonnet-5-5"),
                                                               priceTableDate: ClaudePrices.asOf,
                                                               readEntries: [CloudReadEntry(nodeID: "node-3", title: "QZPUBREAD Open notes"),
                                                                             CloudReadEntry(nodeID: nowEntry?.id ?? "qz-now", title: nowTitle),
                                                                             CloudReadEntry(nodeID: thenEntry?.id ?? "qz-then", title: thenTitle)],
                                                               historyTurns: 2, droppedHistoryTurns: 0, readInFull: []))
        // Read before it was marked: the mark lands now (a scratch Sample Library node; set back at the end).
        if var n = nowEntry { n.isPrivate = true; await store.updateNode(n); nowEntry = n }
        guard let c = chats.chats.first(where: { $0.id == chatID }) else { return "[ChatCopySelfTest] FAIL — set up" }
        session.load(c)
        let walkLogBefore = WalkAway.logLines.joined(separator: "\n")
        ChatCopy.copy(session, store: store)
        let text = UIPasteboard.general.string ?? ""
        let md = ChatCopy.markdown(session, store: store)
        row("it goes to the clipboard as the Markdown of the chat", text == md && text.hasPrefix("# QZC chat"), "\(text.count) chars")
        // every turn, in order, exactly once
        let markers = ["QZC-Q1", "QZC-A1", "QZC-Q2", "QZWORDS", "QZC-A2", "QZC-Q3", "QZC-A3", "QZC-Q4", "QZC-A4", "QZC-Q5", "QZC-A5", "QZC-APP",
                       "QZC-Q6", "QZC-A6", "QZC-Q7", "QZC-A7", "QZC-Q8", "QZC-A8", "QZC-NOTE2", "QZC-Q9", "QZC-A9"]
        let counts = markers.map { text.components(separatedBy: $0).count - 1 }
        let positions = markers.compactMap { text.range(of: $0)?.lowerBound }
        row("every question, search row and answer is there exactly once, in the chat's order",
            counts.allSatisfy { $0 == 1 } && positions.count == markers.count && positions == positions.sorted(),
            zip(markers, counts).map { "\($0)×\($1)" }.joined(separator: " "))
        // the lines under each answer
        let lines: [(String, String)] = [
            ("the attached file", "QZFILE notes.pdf"),
            ("the read receipt", "Read QZREAD Tide notes in full · skimmed 3"),
            ("a library source", "[1] QZSRC Tide notes"),
            ("the model (Written by)", "Written by Apple Intelligence"),
            ("the search's exact words and who wrote them", "Searched the web · 1: “QZWORDS spring tide news this week” · Words by the model"),
            ("a web source with its address", "[1] QZWEBSRC Tide news (https://example.com/tides)"),
            ("the web model", "Written by qz-server-model · Server + web"),
            ("Claude's cost line", "1,200 in · 80 out tokens"),
            ("Claude's What it read", "What it read (1 entry): QZCLAUDEREAD Heights"),
            ("the Private check's line (a count)", PrivateLeftOutLine.line(items: 1, entries: 1)),
            ("the stop's line", "QZC-A4 One, two\n- " + AnswerCap.userLine),
            ("the held answer's state", "QZC-A5 Neap tides are\n- Stopped early"),
            ("the app line's header", "**\(ChatCopy.appHeader):**"),
        ]
        for (name, needle) in lines { row("under the answers: \(name)", text.contains(needle), needle) }
        // nothing the screen doesn't show
        let hidden: [(String, String, Bool)] = [
            ("the hidden reading packet", "QZPACKET", c.messages.contains { $0.modelText?.contains("QZPACKET") == true }),
            ("the system prompt", "QZSYSTEM", c.messages.contains { $0.systemPrompt?.contains("QZSYSTEM") == true }),
            ("a source's snippet (not shown under the answer)", "QZSNIPPET", c.messages.contains { $0.citations?.contains { $0.snippet.contains("QZSNIPPET") } == true }),
            ("a message stamped with another chat", "QZFOREIGN", c.messages.contains { $0.text.contains("QZFOREIGN") }),
        ]
        for (name, needle, inData) in hidden { row("not in it: \(name) (control: it is in the chat's data)", inData && !text.contains(needle)) }
        let pTitle = privateEntry.map { $0.title.isEmpty ? privateTitle : $0.title } ?? privateTitle
        row("not in it: the Private entry the check left out (by title or id)", !text.contains(pTitle) && !text.contains(privateEntry?.id ?? privateTitle))
        // ★ Review fix (fx3 #1) — a Private entry's name is never in it, marked now or Private then: a count only.
        // Control (the old copy = no Private check): with nothing counted as Private, both names are in the copied text.
        let unchecked = ChatCopy.markdown(session, privacy: ChatCopy.Privacy())
        let a6Block = text.components(separatedBy: "QZC-A6").dropFirst().first?.components(separatedBy: "QZC-Q7").first ?? ""
        let a7Block = text.components(separatedBy: "QZC-A7").dropFirst().first ?? ""
        row("control: without the Private check the copy names both entries (as the old copy did)",
            nowEntry?.isPrivate == true && unchecked.contains(nowTitle) && unchecked.contains(thenTitle) && unchecked.contains("QZOLDNAME"))
        row("Private now (read, then marked): its name is in no read line, What it read or source", !text.contains(nowTitle), nowTitle.isEmpty ? "no entry" : "")
        row("Private then (the check left it out): its name is in no What it read or source", !text.contains(thenTitle))
        row("the read line says the count wording", a6Block.contains("- Read 1 entry in full"))
        row("an older name of a Private entry (its id in the chat's reading) isn't on the read line either",
            !text.contains("QZOLDNAME") && a7Block.contains("- Read 1 entry in full"))
        row("What it read keeps the other entry by name and counts the Private ones",
            a6Block.contains("What it read (3 entries): QZPUBREAD Open notes; " + ChatCopy.privateCount(2)))
        row("its sources keep the other by name and say the Private ones without a name",
            a6Block.contains("Sources: [1] \(PrivateLeftOutLine.unknownEntry); [2] \(PrivateLeftOutLine.unknownEntry); [3] QZPUBSRC Open notes"))
        // ★ Review round 2 — the name in his own words, an answer, the chat's title: whole titles, any case; not inside a word.
        row("his typed question naming a Private entry says \"\(ChatCopy.privateName)\" instead (control: the old copy kept it as typed)",
            text.contains("QZC-Q8 What does my entry \u{201C}\(ChatCopy.privateName)\u{201D} say?")
              && unchecked.contains("QZC-Q8 What does my entry \u{201C}\(nowTitle)\u{201D} say?"))
        row("an answer quoting a Private entry's title (in another case) says \"\(ChatCopy.privateName)\" instead",
            text.contains("QZC-A8 It is the one called \(ChatCopy.privateName), and it is short.") && unchecked.contains(thenTitle.uppercased()))
        let oneWord = ChatCopy.markdown(session, privacy: ChatCopy.Privacy(ids: [], titles: ["Tide"]))
        row("a one-word title is matched as a whole word only, in what he and the models wrote (\"Tides\" stays; the answer's and the search's \"tide\" go)",
            oneWord.contains("QZC-A1 Tides follow the moon") && oneWord.contains("QZC-A2 A spring \(ChatCopy.privateName) came this week")
              && oneWord.contains("\u{201C}QZWORDS spring \(ChatCopy.privateName) news this week\u{201D}"))
        // Round 3 (D) — AirPad's own lines are never matched: titles that are AirPad's words leave the headers, the source and
        // count lines and the inserted wording alone. Control: the round-2 masking (one pass per title over the whole copy).
        let appWords: Set<String> = ["You", "AirPad", "Answer", "Untitled", "Private", "entry"]
        var withAppWords = ChatCopy.Privacy.of(session, store: store); withAppWords.titles.formUnion(appWords)
        let appMD = ChatCopy.markdown(session, privacy: withAppWords)
        var round2 = ChatCopy.markdown(session, privacy: ChatCopy.Privacy())
        for w in appWords.sorted(by: { $0.count > $1.count }) { round2 = ChatCopy.redact(round2, titles: [w]) }
        row("titles that are AirPad's own words leave its lines alone (headers, \"Left out … marked Private\", the sources)",
            appMD.contains("**\(ChatCopy.questionHeader):** QZC-Q1") && appMD.contains("**\(ChatCopy.appHeader):**")
              && appMD.contains(PrivateLeftOutLine.line(items: 1, entries: 1)) && appMD.contains("[1] \(PrivateLeftOutLine.unknownEntry)"),
            "")
        row("control (round 2's masking over the whole copy): the headers and the Private lines were rewritten",
            !round2.contains("**\(ChatCopy.questionHeader):** QZC-Q1") && !round2.contains(PrivateLeftOutLine.line(items: 1, entries: 1)))
        let quoted = ChatCopy.redact("He said \"Mum's  list\" twice; and \u{201C}MUM\u{2019}S LIST\u{201D}.", titles: ["Mum\u{2019}s list"])
        row("straight and curly apostrophes and quotes, and runs of spaces, match as the same (control by bytes: round 2 matched the title's own characters)",
            quoted == "He said \"\(ChatCopy.privateName)\" twice; and \u{201C}\(ChatCopy.privateName)\u{201D}.", quoted)
        // Round 4 — AirPad's notice and his file's name are masked too; fail-closed when the one regex can't be built.
        // Controls: `Fx3Review4Old` (the code of 81874a9a).
        func withFlags(_ keys: [String], _ body: () -> String) -> String {
            for k in keys { UserDefaults.standard.set(true, forKey: k) }
            defer { for k in keys { UserDefaults.standard.removeObject(forKey: k) } }
            return body()
        }
        let old4 = withFlags(["Fx3Review4Old"]) { ChatCopy.markdown(session, store: store) }
        row("AirPad's own notice naming a Private entry is masked (control: the code before left it)",
            text.contains("QZC-NOTE2 I couldn't find anything about \(ChatCopy.privateName) in your notes.") && old4.contains("QZC-NOTE2 I couldn't find anything about \(nowTitle)"))
        row("his attached file's name is masked (control: the code before left it)",
            text.contains("- Attached: \(ChatCopy.privateName).pdf · 2 pages") && old4.contains("- Attached: \(nowTitle).pdf"))
        row("a word-matched read's note names the entry only as \"\(ChatCopy.privateName)\" (control by bytes: the note as stored names it)",
            text.split(separator: "\n").contains { $0.contains("QZC-SCOPE") && $0.contains(ChatCopy.privateName) && !$0.localizedCaseInsensitiveContains(nowTitle) }
              && (a8.scopeNote ?? "").contains(nowTitle),
            text.split(separator: "\n").first { $0.contains("QZC-SCOPE") }.map(String.init) ?? "no scope line")
        let failClosed = withFlags(["DebugMaskRegexFails"]) { ChatCopy.markdown(session, store: store) }
        let failOld = withFlags(["DebugMaskRegexFails", "Fx3Review4Old"]) { ChatCopy.markdown(session, store: store) }
        row("no regex: each title is replaced literally, never left in (control: the code before returned the text untouched)",
            !failClosed.contains(nowTitle) && failClosed.contains("QZC-Q8 What does my entry \u{201C}\(ChatCopy.privateName)\u{201D} say?") && failOld.contains(nowTitle))
        row("a Private entry deleted since (its id in this chat's record): the title a source kept is masked in what was written (control: the copy with no Private set)",
            !text.contains("QZGONE Old diary") && text.contains("QZC-Q9 and what about \(ChatCopy.privateName)?")
              && unchecked.contains("QZC-Q9 and what about QZGONE Old diary?"))
        let titled = ChatSession(); titled.store = chats
        let titledID = UUID()
        chats.upsert(Chat(id: titledID, title: "QZT about \(nowTitle)", createdAt: now, updatedAt: now, messages: [M(role: .user, text: "QZT question")]))
        if let tc = chats.chats.first(where: { $0.id == titledID }) { titled.load(tc) }
        let titledMD = ChatCopy.markdown(titled, store: store)
        row("the chat's title line naming a Private entry says \"\(ChatCopy.privateName)\" instead",
            titledMD.hasPrefix("# QZT about \(ChatCopy.privateName)\n") && !titledMD.contains(nowTitle), String(titledMD.prefix(80)))
        titled.startNew(); chats.delete(id: titledID)
        if var n = nowEntry { n.isPrivate = false; await store.updateNode(n) }
        // nothing logged
        let walkLogAfter = WalkAway.logLines.joined(separator: "\n")
        let logged = String(walkLogAfter.dropFirst(walkLogBefore.count))
        row("nothing of it is logged (the walk-away / boundary log has no new line at all)", logged.isEmpty, "\(logged.count) new log chars")
        // a chat with an answer still being written: said once, at the end
        session.startNew()
        for id in [chatID] { chats.delete(id: id) }
        ChatReading.shared.removeChat(chatID)
        let n = rows.count
        rows.append("INFO the copied text, whole (synthetic):\n" + md)
        return (["[ChatCopySelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(n - fails)/\(n)"] + rows).joined(separator: "\n")
    }
}
#endif
