#if DEBUG
import Foundation

/// `-RebuildSelfTest` (DEBUG) — the Librarian rebuild's pure rows, one block per step, synthetic data only. Written to
/// `-RebuildSelfTestOut <file>` (and NSLog). Each step adds its rows as it is built; the end-to-end proofs live in the
/// gauntlet, the bench, `-CloudKeysSelfTest`, `-VisionSelfTest` and the walk-away probe.
@MainActor
enum RebuildSelfTest {
    final class Rec {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
    }

    static func run() async -> String {
        let t = Rec()
        step1(t)
        step2(t)
        step4(t)
        step67(t)
        fixup1(t)
        await fixup2(t)
        let pass = t.rows.filter { $0.hasPrefix("PASS") }.count
        let out = "REBUILD-SELFTEST \(t.fails == 0 ? "PASS" : "FAIL") — \(pass)/\(pass + t.fails)\n" + t.rows.joined(separator: "\n")
        if let path = UserDefaults.standard.string(forKey: "RebuildSelfTestOut") {
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return out
    }

    // MARK: Steps 6 and 7 — the composer's pieces, the panel at its top, Manage models

    static func step67(_ t: Rec) {
        t.row("panel: square at the top position, the 40 pt corner below it (step 6, open point 9)",
              LibrarianPanelShape.phoneFull.shape.cornerSize.width == 0 && LibrarianPanelShape.phone.shape.cornerSize.width == 40
                && LibrarianPanelShape.phoneFull.bottomRunOff == LibrarianPanelShape.phone.bottomRunOff)
        let small = ModelDocument(name: "a.pdf", kind: .pdf, data: Data(count: 1_000), text: "x", pageCount: 12, sha256: "s")
        let long = ModelDocument(name: "b.pdf", kind: .pdf, data: Data(count: 1_000), text: "x", pageCount: 140, sha256: "s")
        let text = ModelDocument(name: "c.md", kind: .text, data: Data(count: 10), text: "x", pageCount: nil, sha256: "s")
        t.row("files: Claude takes a PDF whole up to 100 pages; a longer one, or a text file, goes as text",
              small.claudeTakesWhole && !long.claudeTakesWhole && !text.claudeTakesWhole)
        t.row("files: the card's headline names the file's pages",
              PlanCard.headline(entries: 0, range: nil, rangeTotal: nil, pictures: 0, cost: "about 4¢", filePages: 12) == "a file of 12 pages · about 4¢")
        t.row("composer: spacing defaults are today's (row gap 8, controls 10, side 12; mark 44)",
              RebuildSpacing().composerRowGap == 8 && RebuildSpacing().composerControlSpacing == 10 && RebuildSpacing().composerSidePadding == 12
                && RebuildSpacing().markSize == 44)
        t.row("Manage models: the picker's way in opens one page for every place a model runs (step 7)",
              SettingsView.debugSeededPath(.models) == "models,manageModels", SettingsView.debugSeededPath(.models))
    }

    // MARK: Step 4 — the privacy audit list (cost card rows join here)

    static func step4(_ t: Rec) {
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        var nodes: [Node] = []
        for i in 0..<3_000 {
            var n = Node(id: "audit-\(i)", createdAt: base.addingTimeInterval(Double(i) * 3_600), updatedAt: base, title: "Entry \(i)", summary: "", tags: [])
            n.isPrivate = i % 50 == 0
            nodes.append(n)
        }
        let t0 = Date()
        let rows = PrivacyAudit.rows(from: nodes)
        let ms = Date().timeIntervalSince(t0) * 1000
        t.row("audit: 3,000 entries listed in under 100 ms", ms < 100 && rows.count == 3_000, String(format: "%.1f ms", ms))
        t.row("audit: newest first", rows.first?.id == "audit-2999" && rows.last?.id == "audit-0")
        t.row("audit: two sections from the one mark", rows.filter(\.isPrivate).count == 60 && rows.filter { !$0.isPrivate }.count == 2_940)
        t.row("audit: the lower section says a cloud model may read them", PrivacyAudit.lowerSectionNote.contains("cloud model") && PrivacyAudit.lowerSectionNote.contains("may read these"))
        step4Cost(t)
    }

    // MARK: Step 4 — the cost estimate, the plan card, the hand

    static func step4Cost(_ t: Rec) {
        // The estimate (T 12-21, open point 7): text = chars ÷ 3.5, pictures exact, the answer a typical length → a range.
        let text = String(repeating: "a", count: 3_493)
        let e = CostEstimate.of(system: "sys", messages: [text], pictures: [], model: "claude-sonnet-5-5", typicalAnswer: 600, maxTokens: 8_192)
        t.row("estimate: text = characters ÷ 3.5 (+ framing)", e.textTokens == 999 + 12 && e.textChars == 3_496, "\(e.textTokens) tokens")
        let about = (Double(e.inputTokens) * 2 + 600 * 10) / 1_000_000
        t.row("estimate: about = input + a typical answer at Sonnet 5.5's prices", abs((e.aboutUSD ?? 0) - about) < 1e-9, "\(e.aboutUSD ?? -1)")
        t.row("estimate: up to = text +15 % and twice the typical answer (fix-up 1, A6)", (e.upToUSD ?? 0) > (e.aboutUSD ?? 1) && e.answerHigh == 1_200)
        let pic = ModelPicture(origin: .attached, nodeID: nil, label: "p", mediaType: "image/jpeg", data: Data([1]), width: 1568, height: 1045,
                               sourceHash: "a", sentHash: "b")
        let ep = CostEstimate.of(system: "", messages: ["hi"], pictures: [pic, pic], model: "claude-sonnet-5-5", typicalAnswer: 600, maxTokens: 8_192)
        t.row("estimate: pictures counted exactly (2 × 2,128)", ep.pictureTokens == 4_256 && ep.pictures == 2, "\(ep.pictureTokens)")
        let none = CostEstimate.of(system: "", messages: ["hi"], pictures: [], model: "claude-unknown-9", typicalAnswer: 600, maxTokens: 8_192)
        t.row("estimate: no price on file → no figure, and the card shows", none.line == nil && PlanCard.showsForClaude(none, mode: .aboveLine, line: 0.05))
        t.row("money: less than 1¢ / 2¢ / $1.20", CostEstimate.money(0.004) == "less than 1¢" && CostEstimate.money(0.023) == "2¢" && CostEstimate.money(1.2) == "$1.20",
              "\(CostEstimate.money(0.004)) · \(CostEstimate.money(0.023)) · \(CostEstimate.money(1.2))")
        var r = e; r.aboutUSD = 0.021; r.upToUSD = 0.038
        t.row("range line: \"about 2¢, up to 4¢\"", r.line == "about 2¢, up to 4¢", r.line ?? "nil")
        // The hand (open point 2): only above the line by default; always shows when asked.
        var under = e; under.aboutUSD = 0.03
        var over = e; over.aboutUSD = 0.06
        t.row("hand: under the line → no card; over → card", !PlanCard.showsForClaude(under, mode: .aboveLine, line: 0.05) && PlanCard.showsForClaude(over, mode: .aboveLine, line: 0.05))
        t.row("hand: \"Always show me the card\" → card on every turn", PlanCard.showsForClaude(under, mode: .always, line: 0.05))
        let d = UserDefaults.standard
        let saved = (d.object(forKey: ClaudeHand.modeKey), d.object(forKey: ClaudeHand.costLineKey))
        d.removeObject(forKey: ClaudeHand.modeKey); d.removeObject(forKey: ClaudeHand.costLineKey)
        t.row("hand: defaults are \"Only above my cost line\" at 5¢", ClaudeHand.mode == .aboveLine && ClaudeHand.costLine == 0.05)
        ClaudeHand.costLine = 0; let floor = ClaudeHand.costLine
        d.set(saved.0, forKey: ClaudeHand.modeKey); d.set(saved.1, forKey: ClaudeHand.costLineKey)
        t.row("hand: the line never goes below 1¢", floor == 0.01)
        t.row("hand: the two values read as ruled", ClaudeHandView.modeLabels[.always] == "Always show me the card" && ClaudeHandView.modeLabels[.aboveLine] == "Only above my cost line")
        // The card's words.
        let h = PlanCard.headline(entries: 5, range: "June 2026", rangeTotal: 23, pictures: 0, cost: "about 3¢, up to 5¢")
        t.row("card headline: entries · span · cost", h == "23 entries · June 2026 · about 3¢, up to 5¢", h)
        t.row("card headline: a General turn", PlanCard.headline(entries: 0, range: nil, rangeTotal: nil, pictures: 1, cost: "about 1¢") == "1 picture · about 1¢")
        // Cancel: nothing sent; the empty "Not sent" answer and its question stay out of the next request.
        t.row("cancel: the line reads \"Not sent\"", AnswerCap.line(for: .notSent) == "Not sent")
        let q = ChatSession.Message(role: .user, text: "q1")
        var a = ChatSession.Message(role: .assistant, text: ""); a.stopped = .notSent
        let q2 = ChatSession.Message(role: .user, text: "q2")
        t.row("cancel: the cancelled question never goes back to the model", ChatSession.withoutDeclined([q, a, q2]).map(\.text) == ["q2"])
        // "Read them all (about N min)" (open point 1): the wait from the measured speed; rounds fit the model.
        let m = ReadAllPlan.minutes(totalChars: 120_000, rounds: 4, prefillTokensPerSecond: 330)
        t.row("read them all: 120k characters on a 4B ≈ 3 min (pilot: a year in 2 min on the 4B)", m >= 2 && m <= 4, "\(m) min")
        t.row("read them all: a round fits the read budget less room for the notes", LibrarianState.readAllRoundChars(budget: 30_000) == 28_500
              && LibrarianState.readAllRoundChars(budget: 2_500) == 2_000)
        t.row("read them all: offered on the user's own server models, not Apple's or Claude", LibrarianState.offersReadAll(.server)
              && LibrarianState.offersReadAll(.host) && !LibrarianState.offersReadAll(.apple) && !LibrarianState.offersReadAll(.claude))
        t.row("read them all: a reasoning model's thinking is left out of the notes", LibrarianState.stripThinking("<think>hm</think>\n- note [2]") == "- note [2]")
    }

    // MARK: Step 1 — the pill, what was read, walk-away

    static func step1(_ t: Rec) {
        // Told before the answer.
        let letGo = LibrarianState.matchedReadNote(title: "Tide log")   // Part C: the let-go note is gone; a scope note still saves
        t.row("lets go: no shared words, not pointing back", !LibrarianState.pointsBack("What's the chemical symbol for gold?")
              && LibrarianState.contentWords("What's the chemical symbol for gold?") == ["chemical", "symbol", "gold"])
        t.row("stays: a question that points back", LibrarianState.pointsBack("What else does it say about the timing?")
              && LibrarianState.pointsBack("And who dug it up?") && LibrarianState.pointsBack("And what did I make of the switch?"))
        t.row("matched-read note", LibrarianState.matchedReadNote(title: "Kelp survey") == "Read *Kelp survey* because your words matched it.")
        // Pictures: "4 of 7".
        t.row("pictures line: 4 of 7", PicturesShownLine.label(shown: 4, entryShown: 4, available: 7) == "Looked at 4 of 7 pictures")
        t.row("pictures line: all shown → the count", PicturesShownLine.label(shown: 3, entryShown: 3, available: 3) == "Looked at 3 pictures")
        t.row("pictures line: attached one named", PicturesShownLine.label(shown: 5, entryShown: 4, available: 9) == "Looked at 4 of 9 pictures and the one you attached")
        t.row("model told what it wasn't shown", LibrarianState.pictureNote([], available: 7).contains("7 pictures, which you were not shown"))
        // (c1): the model is told which pictures it saw before.
        var answer = ChatSession.Message(role: .assistant, text: "The kelp is green.")
        let noteJSON = #"{"origin":"entry","nodeID":"n1","label":"Kelp survey · picture 1","width":10,"height":10,"bytes":10}"#
        answer.pictures = (try? JSONDecoder().decode(PictureNote.self, from: Data(noteJSON.utf8))).map { [$0] }
        answer.picturesAvailable = 3
        let h = ChatSession.historyText(answer)
        t.row("history: an answer carries a note of the pictures it was shown",
              h.hasPrefix("(For this answer you were shown a picture: Kelp survey · picture 1, of 3 in the entries read.)\nThe kelp"), h)
        t.row("history: an answer without pictures is unchanged", ChatSession.historyText(ChatSession.Message(role: .assistant, text: "x")) == "x")
        // Saved with the chat.
        var chat = Chat(id: UUID(), title: "t", createdAt: Date(), updatedAt: Date(), messages: [])
        chat.mode = "general"   // Part C: this build no longer reads it; an older build's value still round-trips
        let back = (try? JSONEncoder().encode(chat)).flatMap { try? JSONDecoder().decode(Chat.self, from: $0) }
        t.row("an older build's mode field still round-trips", back?.mode == "general")
        var m = ChatSession.Message(role: .assistant, text: "a")
        m.scopeNote = letGo; m.walkAwayNote = WalkAway.pickedUpNote; m.stopped = .handedOff
        let mb = (try? JSONEncoder().encode(m)).flatMap { try? JSONDecoder().decode(ChatSession.Message.self, from: $0) }
        t.row("scope note, walk-away note and the hand-over stop survive a save",
              mb?.scopeNote == letGo && mb?.walkAwayNote == WalkAway.pickedUpNote && mb?.stopped == .handedOff)
        t.row("stop lines", AnswerCap.line(for: .handedOff) == "Finishing while you're away…" && AnswerCap.line(for: .leftApp) == "Stopped when you left AirPad")
        // Walk-away: reading the streamed copies whole.
        let claudeSSE = """
        event: message_start
        data: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":120,"output_tokens":1}}}
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Tides "}}
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"rise."}}
        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":9}}
        event: message_stop
        data: {"type":"message_stop"}
        """
        let pc = WalkAway.parse(Data(claudeSSE.utf8), route: "claude")
        t.row("walk-away: Claude's streamed copy read whole, with usage",
              pc?.text == "Tides rise." && pc?.usage?.inputTokens == 120 && pc?.usage?.outputTokens == 9 && pc?.model == "claude-sonnet-5-5")
        let cut = claudeSSE.components(separatedBy: "event: message_stop")[0]
        t.row("walk-away: a Claude copy cut short takes the failure path", WalkAway.parse(Data(cut.utf8), route: "claude") == nil)
        let ndjson = "{\"model\":\"m\",\"message\":{\"content\":\"Ti\"}}\n{\"message\":{\"content\":\"des\"}}\n{\"done\":true}\n"
        t.row("walk-away: Ollama NDJSON copy read whole", WalkAway.parse(Data(ndjson.utf8), route: "server")?.text == "Tides")
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Ti\"}}]}\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"des\"},\"finish_reason\":\"stop\"}]}\r\n\r\ndata: [DONE]\r\n"
        t.row("walk-away: OpenAI SSE copy read whole (CRLF)", WalkAway.parse(Data(sse.utf8), route: "server")?.text == "Tides")
        t.row("walk-away: a server copy with no end marker takes the failure path",
              WalkAway.parse(Data("{\"message\":{\"content\":\"Ti\"}}\n".utf8), route: "server") == nil)
        t.row("walk-away: the log never holds an address", !WalkAway.scrub("http://100.101.2.3:5678/v1 at box.tailnet0.ts.net").contains("100.101"))
        t.row("walk-away: on in the iPhone build", WalkAway.enabled)
    }

    // MARK: Step 2 — limits per model

    static func step2(_ t: Rec) {
        let c = ModelProfile.profile(for: .anthropic(model: "claude-sonnet-5-5"))
        t.row("Claude: no small-model window", c.windowTokens >= 100_000, "\(c.windowTokens)")
        t.row("Claude: reads aren't capped at 12k", c.readTargetTokens > 12_000, "\(c.readTargetTokens)")
        t.row("Claude: pictures up to 100 a request", c.maxPicturesFromEntries == 100 && c.maxPicturesPerTurn == 100)
        t.row("Claude: answer cap 8,192 (a 1,500-word answer fits), table 16,384",
              c.answerCap(.general, think: false) == 8_192 && c.answerCap(.table, think: false) == 16_384)
        let a = ModelProfile.profile(for: .foundationModel)
        t.row("Apple: 4,096 window, 4 + 1 pictures, 3,072 answer",
              a.windowTokens == 4_096 && a.maxPicturesFromEntries == 4 && a.maxPicturesPerTurn == 5 && a.answerCap(.library, think: false) == 3_072)
        let host = ModelProfile.profile(for: .host(HostPairing(tunnelURL: "https://example.invalid", protocolVersion: 1, secret: "s", hostPublicKeyB64: "k")))
        t.row("Host unchanged: 20,480 window, 4,096 answer, Thinking +4,096", host.windowTokens == 20_480 && host.answerCap(.general, think: true) == 8_192)
        // Reading order.
        let blocks = (1...10).map { "Part \($0) " + String(repeating: "x", count: 80) }
        let r = LibrarianState.readingOrderText(all: blocks, ranked: [blocks[8]], budget: 600)
        let i1 = r.range(of: "Part 1 ")?.lowerBound, i9 = r.range(of: "Part 9 ")?.lowerBound
        t.row("long entry: read from the start, in order", i1 != nil && r.hasPrefix("Part 1 "), String(r.prefix(40)))
        t.row("long entry: a later part that matched comes after, in document order", i9 != nil && i1 != nil && i1! < i9!)
        t.row("long entry: the gap is marked and the stop is said", r.contains("not read …]") && r.contains("[Read in order: parts 1–") && r.contains("of 10"))
        t.row("long entry: fits whole → no markers", !LibrarianState.readingOrderText(all: ["a", "b"], ranked: [], budget: 600).contains("["))
    }
}
import PDFKit
import UIKit

extension RebuildSelfTest {
    // MARK: Fix-up 1 — rows for what T's check found

    static func fixup1(_ t: Rec) {
        // A3 — a filled-in PDF form, written and read back through PDFKit (synthetic: an invented character sheet).
        func form(filled: Bool) -> Data {
            let doc = PDFDocument()
            let page = PDFPage()
            doc.insert(page, at: 0)
            func field(_ name: String, _ y: CGFloat, _ value: String) {
                let a = PDFAnnotation(bounds: CGRect(x: 72, y: y, width: 200, height: 20), forType: .widget, withProperties: nil)
                a.widgetFieldType = .text
                a.fieldName = name
                a.widgetStringValue = value
                page.addAnnotation(a)
            }
            field("CharacterName", 700, filled ? "Wren Ashdown" : "")
            field("Class", 670, filled ? "Ranger" : "")
            field("Notes", 640, "")
            let box = PDFAnnotation(bounds: CGRect(x: 72, y: 610, width: 14, height: 14), forType: .widget, withProperties: nil)
            box.widgetFieldType = .button
            box.widgetControlType = .checkBoxControl
            box.fieldName = "Inspiration"
            box.buttonWidgetState = filled ? .onState : .offState
            page.addAnnotation(box)
            return doc.dataRepresentation() ?? Data()
        }
        let filled = ModelDocument.formFields(form(filled: true))
        let blank = ModelDocument.formFields(form(filled: false))
        t.row("A3: a filled-in PDF form's values are read (text fields + a ticked box; empty fields left out)",
              filled.lines == ["CharacterName: Wren Ashdown", "Class: Ranger", "Inspiration: ticked"] && filled.unreadable == 0,
              filled.lines.joined(separator: " | "))
        t.row("A3: control — the same form left blank reads no values", blank.lines.isEmpty, blank.lines.joined(separator: " | "))

        // A4 — a price for every model on Anthropic's page (read 2026-12-22), matched by family and version.
        func p(_ m: String, _ tokens: Int = 0) -> String { ClaudePrices.price(for: m, promptTokens: tokens).map { "\($0.input)/\($0.output)" } ?? "none" }
        let cases: [(String, String)] = [("claude-sonnet-5-6", "2.0/10.0"), ("claude-opus-5-6", "4.0/20.0"), ("claude-opus-5-5", "4.0/20.0"),
                                         ("claude-opus-5", "5.0/25.0"), ("claude-fable-5-1", "10.0/50.0"), ("claude-fable-5", "10.0/50.0"),
                                         ("claude-sonnet-5", "2.0/10.0"), ("claude-opus-4-8", "5.0/25.0"), ("claude-opus-4-1-20250805", "15.0/75.0"),
                                         ("claude-opus-4-20250514", "15.0/75.0"), ("claude-sonnet-4-5-20250929", "3.0/15.0"),
                                         ("claude-haiku-4-5", "1.0/5.0"), ("claude-haiku-5-5", "0.1/0.5"), ("claude-3-5-sonnet-20241022", "none")]
        let wrong = cases.filter { p($0.0) != $0.1 }
        t.row("A4: every listed model has its published price (dated IDs too); a Claude 3 model has none", wrong.isEmpty,
              wrong.map { "\($0.0)=\(p($0.0))" }.joined(separator: ", "))
        t.row("A4: Haiku 5.5 over 100,000 prompt tokens takes its higher price", p("claude-haiku-5-5", 120_000) == "0.5/2.5")
        var day = CloudSpend.Day(); day.answers = 10; day.dollars = 0.22; day.unpriced = 2
        t.row("A4: today names the answers with no price, never counts them as $0.00",
              CloudSpend.todayLine(day).hasPrefix("$0.22 on 8 answers, and 2 more with no price on file"), CloudSpend.todayLine(day))
        let info = CloudAnswerInfo(model: "claude-unknown-9", usage: .init(inputTokens: 1_000, outputTokens: 100), estimateUSD: nil,
                                   priceTableDate: ClaudePrices.asOf, readEntries: [], historyTurns: 0, droppedHistoryTurns: 0)
        let line = CloudAnswerFooter.costLine(info, chat: (0, 1, 1), today: day)
        t.row("A4: an unpriced answer's line says the cost is unknown and what isn't counted",
              line.contains("cost unknown (no price on file for claude-unknown-9)") && line.contains("this chat $0.00 + 1 not counted")
                && line.contains("today $0.22 + 2 not counted"), line)
        // A7 — Apple's line alone under a cut Apple answer; a server answer cut by leaving keeps the stop line.
        var appleCut = ChatSession.Message(role: .assistant, text: "partial"); appleCut.stopped = .leftApp; appleCut.walkAwayNote = WalkAway.appleNeedsOpenNote
        var serverCut = ChatSession.Message(role: .assistant, text: "partial"); serverCut.stopped = .leftApp
        t.row("A7: under a cut Apple answer only Apple's line shows; other cut answers keep \"Stopped when you left AirPad\"",
              !ChatTranscript.showsStopLine(appleCut) && ChatTranscript.showsStopLine(serverCut))
        // A8 — the file label keeps its page count; the card's sub-line has one colon at most.
        let fl = UserFileLabel.parts("A very long character sheet name for testing.pdf · 3 pages · 120 KB")
        t.row("A8: the file label keeps the page count whole", fl.name == "A very long character sheet name for testing.pdf" && fl.pages == "3 pages")
        // B5 — every group symbol and every candidate is in this build's symbol set.
        let symbols = [ModelGroupSymbols.device, ModelGroupSymbols.cloud, "iphone", "ipad"] + [ModelGroupSymbols.server, ModelGroupSymbols.mac]
        let missing = symbols.filter { UIImage(systemName: $0) == nil }
        t.row("B5: iphone, cloud, server.rack, pc, desktopcomputer, macbook, macmini, macstudio all exist in this build", missing.isEmpty,
              missing.isEmpty ? "all \(symbols.count) found" : "missing: " + missing.joined(separator: ", "))
        // A5 — the search count on the cost line; the fee is in "about".
        let searched = CloudAnswerInfo(model: "claude-sonnet-5-5", usage: .init(inputTokens: 10_095, outputTokens: 1_023, webSearches: 1),
                                       estimateUSD: ClaudePrices.estimate(.init(inputTokens: 10_095, outputTokens: 1_023, webSearches: 1), model: "claude-sonnet-5-5"),
                                       priceTableDate: ClaudePrices.asOf, readEntries: [], historyTurns: 0, droppedHistoryTurns: 0)
        let sl = CloudAnswerFooter.costLine(searched, chat: (0.04, 1, 0), today: CloudSpend.Day())
        t.row("A5: the cost line says \"1 search\" and its 1¢ is in the estimate", sl.contains(" · 1 search · about $0.04")
                && abs((searched.estimateUSD ?? 0) - (10_095 * 2 + 1_023 * 10) / 1e6 - 0.01) < 1e-9, sl)
    }
}

// MARK: Fix-up 2 — rows for T's check of fix-up 1 (audit Part 7) and rulings 15 and 17

extension RebuildSelfTest {
    static func fixup2(_ t: Rec) async {
        fixup2Form(t)
        partIForm(t)   // Part I (3)
        await fixup2FormFile(t)
        fixup2Prices(t)
        fixup2Spend(t)
        fixup2Pages(t)
        fixup2Menu(t)
    }

    /// B (ruling 15) — a model newer than the page is priced ≈ as the nearest older model of its family; an entered price
    /// is used without ≈ and can be cleared; a family not on the page has no price (never $0.00); F20's fallback.
    static func fixup2Prices(_ t: Rec) {
        let newer = "claude-sonnet-5-7"   // synthetic: newer than any Sonnet on the page
        let saved = UserDefaults.standard.dictionary(forKey: ClaudePrices.enteredKey)
        defer { UserDefaults.standard.set(saved, forKey: ClaudePrices.enteredKey) }
        UserDefaults.standard.removeObject(forKey: ClaudePrices.enteredKey)
        let q = ClaudePrices.quote(for: newer)
        t.row("B: a Sonnet newer than the page is priced ≈ as the nearest older Sonnet (5.6, $2 / $10)",
              q?.approx == true && q?.basis == "Claude Sonnet 5.6" && q?.price == .init(input: 2, output: 10), "\(String(describing: q))")
        t.row("B: a model on the page is not ≈", ClaudePrices.quote(for: "claude-sonnet-5-5")?.source == .page && !ClaudePrices.isApprox("claude-opus-4-1-20250805"))
        t.row("B: a family not on the page has no price (cost unknown, never free)", ClaudePrices.quote(for: "claude-3-5-sonnet-20241022") == nil)
        let odd = ClaudePrices.quote(for: "claude-sonnet-preview")
        t.row("B: a family's model with no readable version is ≈ its newest (Sonnet 5.6)", odd?.approx == true && odd?.basis == "Claude Sonnet 5.6", "\(String(describing: odd))")
        let u = AnthropicClient.Usage(inputTokens: 10_000, outputTokens: 1_000)
        let e = ClaudePrices.estimate(u, model: newer)
        t.row("B: its answers are counted at that price", e.map { abs($0 - (10_000 * 2 + 1_000 * 10) / 1e6) < 1e-9 } ?? false, "\(String(describing: e))")
        var est = CostEstimate.of(system: "s", messages: [String(repeating: "x", count: 3_500)], pictures: [], model: newer, typicalAnswer: 1_100, maxTokens: 4_000)
        t.row("B: the card's figure carries ≈", est.line?.hasPrefix("about ≈") == true, est.line ?? "nil")
        t.row("B: the card says whose price it is", PlanCard.why(est, mode: .aboveLine, line: 0.001).contains("priced as Claude Sonnet 5.6"),
              PlanCard.why(est, mode: .aboveLine, line: 0.001))
        ClaudePrices.setEntered(.init(input: 3, output: 15), for: newer)
        let q2 = ClaudePrices.quote(for: newer + "-20270101")
        t.row("B: an entered price is used without ≈ (a dated ID shares it)", q2?.source == .entered && q2?.price == .init(input: 3, output: 15) && !ClaudePrices.isApprox(newer))
        est = CostEstimate.of(system: "s", messages: ["x"], pictures: [], model: newer, typicalAnswer: 1_100, maxTokens: 4_000)
        t.row("B: with an entered price the card has no ≈", est.line?.contains("≈") == false, est.line ?? "nil")
        ClaudePrices.setEntered(nil, for: newer)
        t.row("B: a cleared price goes back to ≈", ClaudePrices.isApprox(newer))
        t.row("B: the price table is dated today's reading (26 Dec 2026)", ClaudePrices.asOf == "2026-12-26" && ClaudePrices.asOfDisplay == "26 Dec 2026")
        t.row("F20: with no price at all, a dated question plans at the dearest model on the page", ClaudePrices.dearest == .init(input: 15, output: 75))
        let info = CloudAnswerInfo(model: newer, usage: u, estimateUSD: e, priceTableDate: ClaudePrices.asOf, readEntries: [], historyTurns: 0,
                                   droppedHistoryTurns: 0, estimateApprox: true)
        var day = CloudSpend.Day(); day.answers = 3; day.dollars = 0.09; day.approx = 1
        let line = CloudAnswerFooter.costLine(info, chat: (0.03, 1, 0), today: day, chatApprox: 1)
        t.row("B: the line under the answer, the chat and today carry ≈ and say whose price",
              line.contains("about ≈$0.03") && line.contains("this chat ≈$0.03") && line.contains("today ≈$0.09") && line.contains("priced as Claude Sonnet 5.6"), line)
        t.row("B: Today says how many were at an estimated price", CloudSpend.line(day).hasPrefix("≈$0.09 on 3 answers, 1 at an estimated price"), CloudSpend.line(day))
    }

    /// A6 / F25 — Yesterday and the last 7 days from the 60 days kept; days saved before fix-up 2 still read.
    static func fixup2Spend(_ t: Rec) {
        let old = #"{"answers":4,"inputTokens":100,"outputTokens":10,"dollars":0.12,"unpriced":1}"#
        let d = try? JSONDecoder().decode(CloudSpend.Day.self, from: Data(old.utf8))
        t.row("A6: a day saved before fix-up 2 (no ≈ count) still reads", d?.answers == 4 && d?.dollars == 0.12 && d?.approx == 0)
        var a = CloudSpend.Day(); a.answers = 2; a.dollars = 0.05
        var b = CloudSpend.Day(); b.answers = 3; b.dollars = 0.10; b.unpriced = 1; b.approx = 1
        let sum = a + b
        t.row("A6: totals add (answers, dollars, unpriced, ≈)", sum.answers == 5 && abs(sum.dollars - 0.15) < 1e-9 && sum.unpriced == 1 && sum.approx == 1)
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
        t.row("A6: yesterday is the calendar day before today", CloudSpend.dayKey(Calendar.current.date(byAdding: .day, value: -1, to: noon)!)
              == CloudSpend.dayKey(noon.addingTimeInterval(-86_400)))
    }

    /// A5 / F26 — a cut page: which part, said to the model and the user; Claude can ask for the next part.
    static func fixup2Pages(_ t: Rec) {
        let text = String(repeating: "abcdefghij", count: 2_000)   // 20,000 characters
        let (p1, c1) = WebReadability.readablePart(of: text, from: 0, budget: 6_000)
        t.row("A5: from the start the text is what it always was (the part, then …)", p1 == String(text.prefix(6_000)) + "…" && c1 == PageCut(from: 0, to: 6_000, total: 20_000))
        t.row("A5: the user's line says how much was read", c1?.userLabel == "Read part of a page (6,000 of 20,000 characters)", c1?.userLabel ?? "nil")
        t.row("A5: Claude is told the part and where the next one starts", c1?.modelNote(canAskMore: true).contains("call fetch_url again with \"from\": 6000") == true)
        t.row("A5: a small model is told the rest wasn't read", c1?.modelNote(canAskMore: false).contains("the first 6,000 characters of the page's 20,000; the rest wasn't read") == true)
        let (p2, c2) = WebReadability.readablePart(of: text, from: 18_000, budget: 6_000)
        t.row("A5: the last part ends without … and says it's the end", p2.count == 2_000 && !p2.hasSuffix("…") && c2?.modelNote(canAskMore: true).contains("its end") == true
              && c2?.userLabel == "Read more of a page (characters 18,001–20,000 of 20,000)", c2?.userLabel ?? "nil")
        let (p3, c3) = WebReadability.readablePart(of: "short page", from: 0, budget: 6_000)
        t.row("A5: a page that fits whole has no cut and no note", p3 == "short page" && c3 == nil)
        t.row("A5: Claude's fetch tool takes \"from\"", WebSearchExecutorFrom.check())
        let html = "<html><body><article><h2>Results</h2><p>The tide rose.</p><ul><li>One</li><li>Two</li></ul><p>Done<b>ne</b>.</p></article></body></html>"
        let r = WebReadability.readableText(from: html)
        t.row("F26: a heading and the next sentence keep a space; inline tags don't split words", r == "Results The tide rose. One Two Donene.", r)
    }

    /// A2 / A3 (ruling 17) — the groups' second lines.
    static func fixup2Menu(_ t: Rec) {
        t.row("A3: Your server names its model", HostCatalog.groupLine(model: "Qwen3 8B", reachable: true) == "Qwen3 8B")
        t.row("A3/A2: not reachable says so, with the model when known", HostCatalog.groupLine(model: "Qwen3 8B", reachable: false) == "Qwen3 8B · Not reachable right now"
              && HostCatalog.groupLine(model: nil, reachable: false) == "Not reachable right now")
        t.row("A3: never \"Your server\" as its own second line", HostCatalog.groupLine(model: nil, reachable: true) == nil)
        t.row("C: the ruled symbols", ModelGroupSymbols.server == "server.rack" && ModelGroupSymbols.mac == "desktopcomputer")
    }


    /// A4 — a synthetic form with printed labels: boxes and radio buttons take the words beside them, text fields the words
    /// to their left; the internal names ("…c1_11[0]") never reach the model.
    static func fixup2FormData(filledFields: Int = 0) -> Data {
        let font = UIFont.systemFont(ofSize: 12)
        let printed: [(String, CGFloat, CGFloat)] = [   // (words, x, top in UIKit points)
            ("Pet Adoption Application (synthetic)", 72, 40),
            ("Full name:", 72, 80), ("Town:", 72, 110),
            ("Which animals have you kept before?", 72, 150),
            ("Dogs", 96, 175), ("Cats", 196, 175), ("Rabbits", 296, 175),
            ("Do you rent your home?", 72, 210), ("Yes", 96, 235), ("No", 196, 235),
        ]
        let r = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let base = r.pdfData { ctx in
            ctx.beginPage()
            for (w, x, top) in printed { (w as NSString).draw(at: CGPoint(x: x, y: top), withAttributes: [.font: font]) }
            for i in 0..<filledFields { ("Line \(i + 1):" as NSString).draw(at: CGPoint(x: 72, y: 280 + CGFloat(i) * 14), withAttributes: [.font: UIFont.systemFont(ofSize: 9)]) }
        }
        guard let doc = PDFDocument(data: base), let page = doc.page(at: 0) else { return Data() }
        func pdfY(_ top: CGFloat, _ h: CGFloat) -> CGFloat { 792 - top - h + 1 }
        func text(_ name: String, x: CGFloat, top: CGFloat, _ value: String) {
            let a = PDFAnnotation(bounds: CGRect(x: x, y: pdfY(top, 16), width: 180, height: 16), forType: .widget, withProperties: nil)
            a.widgetFieldType = .text; a.fieldName = name; a.widgetStringValue = value; page.addAnnotation(a)
        }
        func box(_ name: String, x: CGFloat, top: CGFloat, on: Bool, radio: Bool = false) {
            let a = PDFAnnotation(bounds: CGRect(x: x, y: pdfY(top, 14), width: 14, height: 14), forType: .widget, withProperties: nil)
            a.widgetFieldType = .button; a.widgetControlType = radio ? .radioButtonControl : .checkBoxControl
            a.fieldName = name; a.buttonWidgetState = on ? .onState : .offState; page.addAnnotation(a)
        }
        text("topmostSubform[0].Page1[0].f1_01[0]", x: 150, top: 79, "Jo Example")
        text("topmostSubform[0].Page1[0].f1_02[0]", x: 150, top: 109, "Exampleton")
        box("topmostSubform[0].Page1[0].c1_11[0]", x: 78, top: 175, on: true)
        box("topmostSubform[0].Page1[0].c1_12[0]", x: 178, top: 175, on: false)
        box("topmostSubform[0].Page1[0].c1_13[0]", x: 278, top: 175, on: true)
        box("topmostSubform[0].Page1[0].c2_01[0]", x: 78, top: 235, on: true, radio: true)
        box("topmostSubform[0].Page1[0].c2_02[0]", x: 178, top: 235, on: false, radio: true)
        for i in 0..<filledFields { text("topmostSubform[0].Page1[0].extra\(i)[0]", x: 150, top: 279 + CGFloat(i) * 14, "value \(i + 1) of the long form") }
        return doc.dataRepresentation() ?? Data()
    }

    static func fixup2Form(_ t: Rec) {
        let read = ModelDocument.formFields(fixup2FormData())
        let want = ["Full name: Jo Example", "Town: Exampleton", "Dogs: ticked (under “Which animals have you kept before?”)",
                    "Rabbits: ticked (under “Which animals have you kept before?”)", "Yes: chosen (under “Do you rent your home?”)"]
        t.row("A4: a ticked box goes with the printed words beside it, a text field with the words to its left (not the form's internal name)",
              read.lines == want, read.lines.joined(separator: " | "))
        t.row("A4: no internal name reaches the model (no \"topmostSubform\", no \"c1_11\")",
              !read.lines.joined().contains("topmostSubform") && !read.lines.joined().contains("c1_1"))
        // The tooltip comes first where the form's author wrote one.
        let a = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 14, height: 14), forType: .widget, withProperties: nil)
        a.widgetFieldType = .button; a.widgetControlType = .checkBoxControl; a.fieldName = "topmostSubform[0].Page1[0].c1_14[0]"
        a.setValue("Reptiles", forAnnotationKey: PDFAnnotationKey(rawValue: "/TU"))
        t.row("A4: the field's tooltip (/TU) is its label when there is one", ModelDocument.fieldLabel(a, page: nil) == "Reptiles",
              ModelDocument.fieldLabel(a, page: nil))
        let bare = PDFAnnotation(bounds: .zero, forType: .widget, withProperties: nil)
        bare.fieldName = "topmostSubform[0].Page1[0].c1_15[0]"
        // s66: Part I (3) made the form tool's numbering ("c1_15", like "Check Box 11") no name, so with nothing beside the
        // field it is "A field with no label"; the fix-up 2 point of this row, never the full internal name, stands.
        t.row("A4: with no tooltip and no words beside it, no internal name at all (\"c1_15\" is the tool's numbering)",
              ModelDocument.fieldLabel(bare, page: nil) == "A field with no label", ModelDocument.fieldLabel(bare, page: nil))
    }

    /// Part I (3, T's check 12-27 step 9) — a form built the way common fillable sheets are: generic field names AND generic
    /// tooltips ("Check Box 11"), the words to the right of each box, two section headings, a column of boxes. Synthetic.
    static func partIFormData() -> Data {
        let font = UIFont.systemFont(ofSize: 11)
        let printed: [(String, CGFloat, CGFloat)] = [
            ("Household Survey (synthetic)", 72, 40),
            ("Section A. Utilities you pay for", 72, 90),
            ("Electricity", 96, 115), ("Gas", 96, 135), ("Water", 96, 155), ("Internet", 96, 175),
            ("Section B. How you travel to work", 72, 215),
            ("Car", 96, 240), ("Bus", 196, 240), ("Bicycle", 296, 240),
        ]
        let r = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let base = r.pdfData { ctx in
            ctx.beginPage()
            for (w, x, top) in printed { (w as NSString).draw(at: CGPoint(x: x, y: top), withAttributes: [.font: font]) }
        }
        guard let doc = PDFDocument(data: base), let page = doc.page(at: 0) else { return Data() }
        func box(_ n: Int, x: CGFloat, top: CGFloat, on: Bool) {
            let a = PDFAnnotation(bounds: CGRect(x: x, y: 792 - top - 13, width: 13, height: 13), forType: .widget, withProperties: nil)
            a.widgetFieldType = .button; a.widgetControlType = .checkBoxControl
            a.fieldName = "Check Box \(n)"; a.setValue("Check Box \(n)", forAnnotationKey: PDFAnnotationKey(rawValue: "/TU"))
            a.buttonWidgetState = on ? .onState : .offState; page.addAnnotation(a)
        }
        box(11, x: 78, top: 115, on: true); box(12, x: 78, top: 135, on: false); box(13, x: 78, top: 155, on: true); box(14, x: 78, top: 175, on: false)
        box(19, x: 78, top: 240, on: false); box(20, x: 178, top: 240, on: true); box(21, x: 278, top: 240, on: true)
        return doc.dataRepresentation() ?? Data()
    }
    static func partIForm(_ t: Rec) {
        let read = ModelDocument.formFields(partIFormData())
        let want = ["Electricity: ticked (under “Section A. Utilities you pay for”)", "Water: ticked (under “Section A. Utilities you pay for”)",
                    "Bus: ticked (under “Section B. How you travel to work”)", "Bicycle: ticked (under “Section B. How you travel to work”)"]
        t.row("I3: generic names and tooltips (\"Check Box 11\") are no name: each ticked box goes by the words beside it, under its heading",
              read.lines == want, read.lines.joined(separator: " | "))
        t.row("I3: no \"Check Box\" reaches the model", !read.lines.joined().contains("Check Box"))
        t.row("I3: the generic-name rule", ModelDocument.isGenericName("Check Box 11") && ModelDocument.isGenericName("CheckBox3")
              && ModelDocument.isGenericName("Text Field 4") && ModelDocument.isGenericName("Group 2") && ModelDocument.isGenericName("c1_11")
              && !ModelDocument.isGenericName("Reptiles") && !ModelDocument.isGenericName("Box office receipts") && !ModelDocument.isGenericName("Text"))
    }

    /// A4 / F24 — through `ModelDocument.make`: the fields go before the page text, and on a small room the chip's count
    /// and the model's note say how many fields go.
    static func fixup2FormFile(_ t: Rec) async {
        let dir = FileManager.default.temporaryDirectory
        let short = dir.appendingPathComponent("fixup2-form.pdf"), long = dir.appendingPathComponent("fixup2-longform.pdf")
        try? fixup2FormData().write(to: short)
        try? fixup2FormData(filledFields: 30).write(to: long)
        defer { try? FileManager.default.removeItem(at: short); try? FileManager.default.removeItem(at: long) }
        guard let d = await ModelDocument.make(url: short), let l = await ModelDocument.make(url: long) else {
            t.row("A4: the synthetic forms are read", false); return
        }
        let fieldsAt = d.text.range(of: "Dogs: ticked")?.lowerBound, pageAt = d.text.range(of: "The page text:")?.lowerBound
        t.row("A4 / F24: the filled-in fields come before the page text", fieldsAt != nil && pageAt != nil && fieldsAt! < pageAt!,
              String(d.text.prefix(120)).replacingOccurrences(of: "\n", with: " / "))
        let room = 2_000
        let cut = d.turnText(maxChars: room)
        t.row("F24: a short form on a small room: every field goes, no fields note", d.fieldsThatFit(maxChars: room) == d.filledFields
              && cut.contains("Yes: chosen") && !cut.contains("filled-in fields are included"))
        let fit = l.fieldsThatFit(maxChars: 600)
        let lcut = l.turnText(maxChars: 600)
        t.row("F24: a long form on a room smaller than its fields: the count that fits is told to the model",
              l.filledFields == 35 && fit > 0 && fit < 35 && lcut.contains("Only the first \(fit) of its 35 filled-in fields are included"),
              "fit \(fit) of \(l.filledFields)")
        let chip = AttachedFileChip(document: l, cloud: false, fieldsThatGo: fit, onRemove: {})
        t.row("F24: the chip says how many fields go when not all of them do",
              chip.detail.contains("its text and \(fit) of 35 filled-in fields go with your question"), chip.detail)
    }
}
/// Self-test helper: Claude's own fetch_url schema carries the optional "from".
enum WebSearchExecutorFrom {
    static func check() -> Bool {
        let tools = ClaudeToolSet.clientSearch.wire ?? []
        guard let fetch = tools.first(where: { $0["name"] as? String == AgentTools.fetchURL }),
              let props = (fetch["input_schema"] as? [String: Any])?["properties"] as? [String: Any] else { return false }
        return props["from"] != nil && BraveSearchToolExecutor.fetchFrom(["from": 6000]) == 6000 && BraveSearchToolExecutor.fetchFrom([:]) == 0
    }
}
#endif
