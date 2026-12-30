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
        let privateEntry = store.nodes.first { !$0.isMeta }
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
        let msgs = [q1, a1, q2, row2, a2, q3, a3, q4, a4, q5, a5, app, foreign]
        chats.upsert(Chat(id: chatID, title: "QZC chat", createdAt: now, updatedAt: now, messages: msgs))
        ChatReading.shared.noteAnswer(chat: chatID, question: q3.id, answer: a3.id, marks: [:])
        ChatReading.shared.noteLeftOut(chat: chatID, question: q3.id, entries: [privateEntry?.id ?? "qz-private"])
        CloudLedger.shared.recordAnswer(a3.id, CloudAnswerInfo(model: "claude-sonnet-5-5", usage: .init(inputTokens: 1200, outputTokens: 80),
                                                               estimateUSD: ClaudePrices.estimate(.init(inputTokens: 1200, outputTokens: 80), model: "claude-sonnet-5-5"),
                                                               priceTableDate: ClaudePrices.asOf, readEntries: [CloudReadEntry(nodeID: "node-2", title: "QZCLAUDEREAD Heights")],
                                                               historyTurns: 2, droppedHistoryTurns: 0, readInFull: []))
        guard let c = chats.chats.first(where: { $0.id == chatID }) else { return "[ChatCopySelfTest] FAIL — set up" }
        session.load(c)
        let walkLogBefore = WalkAway.logLines.joined(separator: "\n")
        ChatCopy.copy(session)
        let text = UIPasteboard.general.string ?? ""
        let md = ChatCopy.markdown(session)
        row("it goes to the clipboard as the Markdown of the chat", text == md && text.hasPrefix("# QZC chat"), "\(text.count) chars")
        // every turn, in order, exactly once
        let markers = ["QZC-Q1", "QZC-A1", "QZC-Q2", "QZWORDS", "QZC-A2", "QZC-Q3", "QZC-A3", "QZC-Q4", "QZC-A4", "QZC-Q5", "QZC-A5", "QZC-APP"]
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
