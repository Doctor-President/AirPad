#if DEBUG
import Foundation
import PDFKit

/// `-Fx3AppleSelfTest` (with `-SampleSeedDemo -EmbedCPUOnly`; `-Fx3Only offrule,form,formapple,c1`, default
/// `offrule,form,ordinal`) — fix-up 3, builder "apple". Sample Library and synthetic material only.
///   offrule    2.5: the library-off test on messages that reach for his own things and on pushback that does not, with
///              the CONTROL (the test as it was at 42e912f9) on the same messages and the same library; then the real
///              turn on the stub Apple model: pushback gets an answer, a real reach gets the app's notice and its line.
///   form       2.7: a synthetic fillable form (raw AcroForm, Helvetica): what the model is handed for each ticked box.
///   formapple  2.7: the same form attached on Apple Intelligence (the real model, through the Mac), "Which boxes are
///              ticked?" — the request and the answer are logged.
///   c1         2.8: T's check C1 on Apple Intelligence: "What do I have on dandori?", then "And the second note?" —
///              each turn's instructions, history and prompt, and the answer, logged.
@MainActor
enum Fx3AppleSelfTest {
    static func run(store: CorpusStore) async -> String {
        let t = CloudKeysSelfTest.Rec()
        let only = UserDefaults.standard.string(forKey: "Fx3Only") ?? "offrule,form,ordinal"
        func wants(_ p: String) -> Bool { only.split(separator: ",").contains(Substring(p)) }
        for _ in 0..<60 where store.nodes.count < 100 { try? await Task.sleep(for: .milliseconds(500)) }
        t.info("library: \(store.nodes.count) entries")
        if wants("offrule") { await offRule(store: store, t: t) }
        if wants("form") { await form(t) }
        if wants("ordinal") { ordinal(t) }
        if wants("formapple") { await formApple(store: store, t: t) }
        if wants("c1") { await c1(store: store, t: t) }
        if wants("pics") { await pics(store: store, t: t) }
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[Fx3AppleSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    // MARK: 2.5 — the library-off rule

    /// Messages that reach for his own things: the notice must still go (when the library has something on them).
    static let own = ["What do I have on dandori?", "my notes about cold brew", "What's in my library about cold brew?",
                      "Did I save anything about dandori?", "Have I written anything on the Bolex?", "What did I write last week?",
                      "Do I have notes on dandori?", "Do I have anything about cold brew?", "Summarise my coffee notes",
                      "What have I got on Québec?", "Did I ever settle V60 vs Chemex?", "Is there anything in my notes about cold brew?",
                      "Find my entries on horror films", "Did I save a recipe for onion soup?", "What does \"dandori\" say?"]
    /// Pushback and opinion in a web chat (synthetic, of the kind in T's check S2 item 4): no reach for his library.
    static let pushback = ["You keep saying he's a decent person even though you listed a dozen things he did.",
                           "What I was saying is that the pattern matters more than any one incident.",
                           "That is not what I said.", "You said earlier that it happened in 2019, but it was this year.",
                           "I told you it happened earlier this year.", "My point is that you're ignoring your own list.",
                           "In my opinion that verdict doesn't hold up.", "I think you've lost the thread.",
                           "Do I need to repeat myself? The incident was this year.", "Am I wrong that he settled that lawsuit?",
                           "I said the one from this year, not the 2019 one.", "I feel like you're dodging my question.",
                           "Did I say anything about his charity?", "Have I been unclear about which person I mean?",
                           "No, the last one was this year.", "That is not what I said: I think cold brew is less acidic, and you keep saying it isn't.",
                           "My point is that dandori is about planning, not what you said about it.", "you ignored what I wrote above"]

    static func offRule(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        let lib = LibrarianState(); lib.selectedScope = .corpus
        var ownNew = 0, ownOld = 0, pushNew: [String] = [], pushOld: [String] = [], ownMissed: [String] = []
        for q in own {
            let a = await lib.questionReachesLibrary(query: q, store: store, held: [])
            let b = await lib.debugQuestionReachedLibraryBefore(query: q, store: store, held: [])
            if a { ownNew += 1 } else { ownMissed.append(q) }
            if b { ownOld += 1 }
        }
        for (i, q) in pushback.enumerated() {
            if await lib.questionReachesLibrary(query: q, store: store, held: []) { pushNew.append("P\(i + 1)") }
            if await lib.debugQuestionReachedLibraryBefore(query: q, store: store, held: []) { pushOld.append("P\(i + 1)") }
        }
        t.info("2.5 own things: new \(ownNew)/\(own.count) · old \(ownOld)/\(own.count) · new missed: \(ownMissed.isEmpty ? "none" : ownMissed.joined(separator: " | "))")
        t.info("2.5 pushback that reached the library: new \(pushNew.count)/\(pushback.count) [\(pushNew.joined(separator: ","))] · old \(pushOld.count)/\(pushback.count) [\(pushOld.joined(separator: ","))]")
        t.row("2.5 · CONTROL: the old test sends the notice on pushback (the fault T met)", pushOld.count >= 8, "\(pushOld.count) of \(pushback.count)")
        t.row("2.5 · the new test: no pushback message reaches the library", pushNew.isEmpty, pushNew.joined(separator: ","))
        t.row("2.5 · the new test: every own-things message still reaches it", ownNew == own.count, ownMissed.joined(separator: " | "))
        t.row("2.5 · wording rows: own-things wording true for all, pushback false for all",
              own.filter { !$0.contains("\"") }.allSatisfy(LibrarianState.reachesOwnThingsWhileOff)
                && !pushback.contains(where: LibrarianState.reachesOwnThingsWhileOff),
              pushback.filter(LibrarianState.reachesOwnThingsWhileOff).joined(separator: " | "))

        // The real turn, on the stub Apple model (no network, no model): pushback is answered; a reach gets the notice.
        let d = UserDefaults.standard
        let savedRoute = d.string(forKey: "airpadLibrarianRoute")
        d.set("apple", forKey: "StubAnswerModels"); ModelRouter.chosenRoute = nil
        defer { d.removeObject(forKey: "StubAnswerModels"); d.set(savedRoute, forKey: "airpadLibrarianRoute") }
        let chat = ChatSession(); lib.bindChat(chat); lib.corpusAware = false
        for q in ["That is not what I said: I think cold brew is less acidic, and you keep saying it isn't.",
                  "No, the last one was this year.", "Do I need to repeat myself? The incident was this year."] {
            let n0 = ModelRouter.stubAnswerCount
            let old = await lib.debugQuestionReachedLibraryBefore(query: q, store: store, held: lib.heldEntries(chat, store: store))
            await lib.groundedSend(query: q, store: store, chat: chat)
            let last = chat.messages.last
            t.row("2.5 · real turn, library off: pushback goes to the model, no notice — \"\(q.prefix(40))…\"",
                  ModelRouter.stubAnswerCount == n0 + 1 && last?.text != ChatSession.libraryOffNoticeText,
                  "calls \(ModelRouter.stubAnswerCount - n0) · old test \(old ? "sent the notice" : "did not")")
        }
        let n1 = ModelRouter.stubAnswerCount
        await lib.groundedSend(query: "What do I have on dandori?", store: store, chat: chat)
        let notice = chat.messages.last
        t.row("2.5 · real turn, library off: \"What do I have on dandori?\" gets the app's notice, no model call, and the line under it",
              ModelRouter.stubAnswerCount == n1 && notice?.text == ChatSession.libraryOffNoticeText
                && notice?.appNote == ChatSession.libraryOffNoticeNote && notice?.provenance?.isAppNotice == true,
              "calls \(ModelRouter.stubAnswerCount - n1) · note \(notice?.appNote ?? "none")")
        // The line is on screen only: the next request's history carries the notice's words, never the line.
        let wire = ChatSession.historyWire(chat.messages, replayFrom: nil, reserveChars: 0, windowTokens: 8_192)
        t.row("2.5 · the line under the notice never reaches a model (history carries the notice, not the line)",
              !wire.contains { ($0["content"] ?? "").contains(ChatSession.libraryOffNoticeNote) }
                && wire.contains { ($0["content"] ?? "") == ChatSession.libraryOffNoticeText })
        ChatReading.shared.removeChat(chat.id)
    }

    // MARK: 2.7 — a filled-in form

    static func form(_ t: CloudKeysSelfTest.Rec) async {
        let read = ModelDocument.formFields(Fx3Form.data())
        let want = ["Morning walks: ticked (under “Section 1. Right of the box”)", "Evening reading: ticked",
                    "Headaches — Sometimes: ticked", "Late nights — Often: ticked",
                    "Fair: ticked (under “Section 3. Rate the visit”)", "Vegetarian: ticked (under “Section 4. Diet and travel”)",
                    "Owns a bicycle: ticked (under “Section 4. Diet and travel”)",
                    "2 ticked boxes have no printed label (under “Section 5. Office use”)."]
        t.info("2.7 handed to the model: " + read.lines.joined(separator: " | "))
        t.row("2.7 · each ticked box by the words printed beside it (right, above-right, a grid's row and column, below), its parent's /TU, or its export value",
              read.lines == want, read.lines.joined(separator: " | "))
        t.row("2.7 · \"A box with no label\" never reaches the model; the unnamed boxes are said once",
              !read.lines.joined().contains("no label:") && read.lines.filter { $0.contains("no printed label") }.count == 1)
        t.row("2.7 · no tool numbering (\"Check Box\") and the unticked box is left out",
              !read.lines.joined().contains("Check Box") && !read.lines.joined().contains("Never"))
        // Through `make`: the chip's count is every ticked box (8 named + 2 in the one line = 9 fields), and all go.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fx3-form.pdf")
        try? Fx3Form.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        if let doc = await ModelDocument.make(url: url) {
            let turn = doc.turnText(maxChars: 6_000)
            t.info("2.7 the file's text in the turn: " + turn.prefix(700).replacingOccurrences(of: "\n", with: " / "))
            t.row("2.7 · through the real attach: 9 filled-in fields counted, all of them go", doc.filledFields == 9 && doc.fieldsThatFit(maxChars: 6_000) == 9,
                  "filled \(doc.filledFields) · fit \(doc.fieldsThatFit(maxChars: 6_000))")
        } else { t.row("2.7 · the synthetic form attaches", false) }
    }

    static func formApple(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard ModelRouter.onDeviceAvailable else { t.row("2.7 Apple · Apple Intelligence is available here", false); return }
        let d = UserDefaults.standard
        let savedRoute = d.string(forKey: "airpadLibrarianRoute")
        ModelRouter.chosenRoute = .onDevice
        defer { d.set(savedRoute, forKey: "airpadLibrarianRoute") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fx3-form.pdf")
        try? Fx3Form.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let lib = LibrarianState(); lib.selectedScope = .corpus
        let chat = ChatSession(); lib.bindChat(chat)
        await lib.attachDocument(url)
        await lib.groundedSend(query: "Which boxes are ticked?", store: store, chat: chat)
        let answer = chat.messages.last { $0.role == .assistant }?.text ?? ""
        t.info("2.7 Apple answer: " + answer.replacingOccurrences(of: "\n", with: " / "))
        t.row("2.7 Apple · the answer names boxes by their words, not \"A box with no label\"",
              !answer.isEmpty && !answer.lowercased().contains("box with no label") && ["Morning walks", "Headaches", "Vegetarian"].filter { answer.contains($0) }.count >= 2)
        ChatReading.shared.removeChat(chat.id)
    }

    // MARK: S11 probe — an entry with pictures, chosen with the plus, on whatever route the launch picks

    static func pics(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard var n = store.nodes.first(where: { $0.items.contains { $0.type == .imageVideo } }) else { t.row("S11 · an entry with pictures", false); return }
        // `-Fx3PicsWithText YES`: the photo entry gets a line of text first (a pictures-only entry reads as empty: see notes).
        if UserDefaults.standard.bool(forKey: "Fx3PicsWithText"), !n.items.contains(where: { $0.type == .text }) {
            n.items.insert(NodeItem(id: n.id + "-fx3-note", type: .text, createdAt: Date(), content: "Two photos from the slipway, taken at low tide."), at: 0)
            await store.updateNode(n)
            await store.debugIndexNow(nodeID: n.id)
        }
        // The route's own picture measurement (as the model menu starts it), then the turn.
        VisionCapability.shared.measureActiveIfNeeded()
        for _ in 0..<120 where !VisionCapability.shared.activeCanSee { try? await Task.sleep(for: .milliseconds(500)); VisionCapability.shared.measureActiveIfNeeded() }
        t.info("S11 · pictures status: \(VisionCapability.shared.status)")
        let lib = LibrarianState(); lib.selectedScope = .corpus
        let chat = ChatSession(); lib.bindChat(chat)
        lib.chooseEntry(n.id, chat: chat, forNextChat: false)
        let start = Date()
        let turn = Task { await lib.groundedSend(query: "What do these pictures show?", store: store, chat: chat) }
        var done = false
        for _ in 0..<480 { if chat.messages.last?.role == .assistant, !chat.isStreaming, !(chat.messages.last?.text.isEmpty ?? true) { done = true; break }; try? await Task.sleep(for: .milliseconds(500)) }
        let a = chat.messages.last { $0.role == .assistant }
        t.info("S11 · route \(ModelRouter.active) · entry \(n.title) · \(done ? "answered" : "NO ANSWER") after \(Int(Date().timeIntervalSince(start))) s · pictures shown \(a?.pictures?.count ?? 0) · available \(a?.picturesAvailable ?? 0) · streaming \(chat.isStreaming)")
        t.info("S11 · answer: " + (a?.text ?? "-").prefix(300).replacingOccurrences(of: "\n", with: " / "))
        t.row("S11 · the turn on a pictures entry finishes", done)
        turn.cancel()
    }

    // MARK: 2.8 — Apple's follow-up (C1)

    /// The ordinal pointer, pure: which entry of the last answer "the second note" means.
    static func ordinal(_ t: CloudKeysSelfTest.Rec) {
        typealias C = ChatSession.Message.Citation
        var a = ChatSession.Message(role: .assistant, text: "First [3] says one thing; [1] says another, and [3] again. Then [5].")
        a.citations = [C(index: 1, nodeID: "B", title: "b", snippet: ""), C(index: 3, nodeID: "A", title: "a", snippet: ""),
                       C(index: 5, nodeID: "C", title: "c", snippet: ""), C(index: 6, nodeID: "D", title: "d", snippet: "")]
        func at(_ q: String) -> String { LibrarianState.ordinalPointerTarget(q, previous: a) ?? "-" }
        let rows: [(String, String)] = [("And the second note?", "B"), ("the first one", "A"), ("What about the third?", "C"),
                                        ("And the last one?", "C"), ("Tell me about the second entry.", "B"), ("the fourth one?", "-"),
                                        ("What happened in the second half?", "-"), ("Tell me about the Second World War and its causes in Europe", "-"),
                                        ("What is the second law of thermodynamics?", "-"), ("And the second note about cold brew in my library from last year?", "-")]
        let wrong = rows.filter { at($0.0) != $0.1 }
        t.row("2.8 · ordinal follow-ups resolve to the last answer's entries in the order it cited them; other questions don't",
              wrong.isEmpty, wrong.map { "\($0.0) → \(at($0.0)) (want \($0.1))" }.joined(separator: " | "))
        let bare = ChatSession.Message(role: .assistant, text: "No citations here.")
        t.row("2.8 · an answer with no inline citations resolves nothing (the question goes as before)",
              LibrarianState.ordinalPointerTarget("And the second note?", previous: bare) == nil)
    }

    static func c1(store: CorpusStore, t: CloudKeysSelfTest.Rec) async {
        guard ModelRouter.onDeviceAvailable else { t.row("2.8 · Apple Intelligence is available here", false); return }
        let d = UserDefaults.standard
        let savedRoute = d.string(forKey: "airpadLibrarianRoute")
        ModelRouter.chosenRoute = .onDevice
        defer { d.set(savedRoute, forKey: "airpadLibrarianRoute") }
        let lib = LibrarianState(); lib.selectedScope = .corpus
        let chat = ChatSession(); lib.bindChat(chat)
        for q in ["What do I have on dandori?", "And the second note?"] {
            await lib.groundedSend(query: q, store: store, chat: chat)
            let a = chat.messages.last { $0.role == .assistant }
            let receipt = a?.readReceipt.map { "read \($0.readInFull) · skimmed \($0.skimmed)" } ?? "-"
            let chips = (a?.citations ?? []).map { "[\($0.index)] \($0.title)" }.joined(separator: ", ")
            t.info("2.8 Q: \(q) → \(receipt) · chips: \(chips)" + (lib.debugOrdinalTarget.map { id in " · ordinal → " + (store.nodes.first { $0.id == id }?.title ?? id) } ?? ""))
            t.info("2.8 A: " + (a?.text ?? "").replacingOccurrences(of: "\n", with: " / "))
        }
        ChatReading.shared.removeChat(chat.id)
    }
}

/// Fix-up 3 (2.7) — a fillable form written as raw PDF (Helvetica, AcroForm), so the fixture is the same bytes on the Mac
/// probe and the phone. Layouts: words right of a box; words a line above-right of a box; a grid (row words at the left,
/// column words above); words under each box of a scale; a box whose only name is its export value; a box whose /TU sits
/// on its parent field; two boxes with nothing printed. Synthetic.
enum Fx3Form {
    struct Box { let name: String; let rect: (Double, Double, Double, Double); let on: String?; let tu: String?; let parentTU: String? }
    static let texts: [(String, Double, Double, Double)] = [   // words, x, baseline y, size
        ("Intake form (synthetic)", 72, 750, 14),
        ("Section 1. Right of the box", 72, 720, 10), ("Morning walks", 90, 700, 10),
        ("Evening reading", 90, 683, 10),
        ("Section 2. How often", 72, 650, 10),
        ("Never", 300, 635, 10), ("Sometimes", 350, 635, 10), ("Often", 420, 635, 10),
        ("Headaches", 72, 615, 10), ("Late nights", 72, 595, 10),
        ("Section 3. Rate the visit", 72, 560, 10),
        ("Poor", 96, 520, 10), ("Fair", 156, 520, 10), ("Good", 216, 520, 10),
        ("Section 4. Diet and travel", 72, 490, 10),
        ("Section 5. Office use", 72, 440, 10),
    ]
    static let boxes: [Box] = [
        Box(name: "Check Box 1", rect: (74, 699, 84, 709), on: "Yes", tu: "Check Box 1", parentTU: nil),    // words right
        Box(name: "Check Box 2", rect: (74, 671, 84, 681), on: "Yes", tu: nil, parentTU: nil),              // words above-right
        Box(name: "Check Box 3", rect: (360, 613, 370, 623), on: "Yes", tu: nil, parentTU: nil),            // Headaches × Sometimes
        Box(name: "Check Box 4", rect: (425, 593, 435, 603), on: "Yes", tu: nil, parentTU: nil),            // Late nights × Often
        Box(name: "Check Box 4b", rect: (305, 593, 315, 603), on: nil, tu: nil, parentTU: nil),             // Late nights × Never, off
        Box(name: "Check Box 5", rect: (160, 535, 172, 547), on: "Yes", tu: nil, parentTU: nil),            // Fair, words below
        Box(name: "Check Box 6", rect: (90, 470, 100, 480), on: "Vegetarian", tu: nil, parentTU: nil),      // export value only
        Box(name: "Check Box 9", rect: (200, 470, 210, 480), on: "Yes", tu: nil, parentTU: "Owns a bicycle"), // /TU on the parent
        Box(name: "Check Box 7", rect: (90, 420, 100, 430), on: "Yes", tu: nil, parentTU: nil),             // nothing printed
        Box(name: "Check Box 8", rect: (110, 420, 120, 430), on: "Yes", tu: nil, parentTU: nil),            // nothing printed
    ]

    static func data() -> Data {
        var objs: [String] = []          // objs[i] is object i+1
        func add(_ s: String) -> Int { objs.append(s); return objs.count }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)") }
        let catalog = add(""), pages = add(""), page = add(""), font = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        var content = ""
        for (s, x, y, size) in texts { content += "BT /F1 \(size) Tf \(x) \(y) Td (\(esc(s))) Tj ET\n" }
        for b in boxes { content += "0.5 w \(b.rect.0) \(b.rect.1) \(b.rect.2 - b.rect.0) \(b.rect.3 - b.rect.1) re S\n" }
        let contents = add("<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream")
        let tick = "0 0 1 rg 1 1 8 8 re f"
        let onAP = add("<< /Type /XObject /Subtype /Form /BBox [0 0 10 10] /Length \(tick.utf8.count) >>\nstream\n\(tick)\nendstream")
        let offAP = add("<< /Type /XObject /Subtype /Form /BBox [0 0 10 10] /Length 0 >>\nstream\n\nendstream")
        var annots: [Int] = [], fields: [Int] = []
        for b in boxes {
            let state = b.on ?? "Off", onName = b.on ?? "Yes"
            let ap = "/AP << /N << /\(onName) \(onAP) 0 R /Off \(offAP) 0 R >> >> /AS /\(state)"
            let rect = "/Rect [\(b.rect.0) \(b.rect.1) \(b.rect.2) \(b.rect.3)]"
            if let ptu = b.parentTU {
                let parent = add("")
                let kid = add("<< /Type /Annot /Subtype /Widget /Parent \(parent) 0 R \(rect) /P \(page) 0 R /F 4 \(ap) >>")
                objs[parent - 1] = "<< /FT /Btn /T (\(esc(b.name))) /TU (\(esc(ptu))) /V /\(state) /Kids [\(kid) 0 R] >>"
                annots.append(kid); fields.append(parent)
            } else {
                let tu = b.tu.map { "/TU (\(esc($0)))" } ?? ""
                let w = add("<< /Type /Annot /Subtype /Widget /FT /Btn /T (\(esc(b.name))) \(tu) /V /\(state) \(rect) /P \(page) 0 R /F 4 \(ap) >>")
                annots.append(w); fields.append(w)
            }
        }
        let acro = add("<< /Fields [\(fields.map { "\($0) 0 R" }.joined(separator: " "))] /NeedAppearances false >>")
        objs[catalog - 1] = "<< /Type /Catalog /Pages \(pages) 0 R /AcroForm \(acro) 0 R >>"
        objs[pages - 1] = "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>"
        objs[page - 1] = "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(contents) 0 R /Annots [\(annots.map { "\($0) 0 R" }.joined(separator: " "))] >>"
        var out = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (i, o) in objs.enumerated() { offsets.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let xref = out.utf8.count
        out += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        out += "trailer\n<< /Size \(objs.count + 1) /Root \(catalog) 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }
}
#endif
