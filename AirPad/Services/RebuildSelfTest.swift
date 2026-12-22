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
        let pass = t.rows.filter { $0.hasPrefix("PASS") }.count
        let out = "REBUILD-SELFTEST \(t.fails == 0 ? "PASS" : "FAIL") — \(pass)/\(pass + t.fails)\n" + t.rows.joined(separator: "\n")
        if let path = UserDefaults.standard.string(forKey: "RebuildSelfTestOut") {
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return out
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
    }

    // MARK: Step 1 — the pill, what was read, walk-away

    static func step1(_ t: Rec) {
        // Told before the answer.
        let letGo = LibrarianState.letGoNote(titles: ["Tide log"])
        t.row("let-go note names the entry and why", letGo.contains("*Tide log*") && letGo.contains("names something it doesn't mention"), letGo)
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
        chat.mode = ChatSession.generalMode
        let back = (try? JSONEncoder().encode(chat)).flatMap { try? JSONDecoder().decode(Chat.self, from: $0) }
        t.row("the pill's choice is saved with the chat", back?.mode == "general")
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
#endif
