import Foundation

/// live-27 (4) — who wrote an answer: the route, the model tag that was on the wire, and what fed it (a web search, the
/// library). Recorded on every answer when it commits (`ChatSession`, from `ModelRouter.lastAnswerSource`) and saved
/// with the chat (`ChatSession.Message.provenance` → `Chat.messages`). Answers saved before live-27 have none and show
/// no caption. App chrome: never part of the answer's text, its copy or its share.
struct ChatProvenance: Codable, Hashable, Sendable {
    enum Route: String, Codable, Sendable { case apple, host, server }
    var route: Route
    /// The model tag on the wire ("qwen3:4b-instruct-2507-q4_K_M"), or "Apple Intelligence".
    var model: String
    /// The model as the pill named it when the answer was written ("Qwen3 4B Instruct").
    var name: String
    var web: Bool? = nil
    var library: Bool? = nil

    /// Sweep 2b · step 5 fix-up (verifier finding 1) — the mark on an answer the APP wrote (no model ran: "nothing in
    /// your notes names X"). It was `answerProvenance(library: true)`, which is nil when `ModelRouter.lastAnswerSource`
    /// is (every launch, and after a turn that failed before the model answered): the notice then looked like a model's
    /// no-match answer and showed the no-match line above it. Built only by `ChatSession.Message.appNotice`; no caption
    /// and no "Switched to" divider. In the existing fields (no new field in chats.json, format rule 11-15): a build from
    /// before this shows it as an "AirPad" caption.
    static let appNotice = ChatProvenance(route: .apple, model: "airpad.app-notice", name: "AirPad", library: true)
    var isAppNotice: Bool { model == Self.appNotice.model }

    /// Cloud keys first cut — a Claude answer is recorded in the EXISTING fields (format rule 11-15: an unknown route
    /// would make an older build fail to read the chat): route `.server`, model `anthropic/<model id>`. An older build
    /// shows "Claude Sonnet 5.5 · Server"; this one, "Claude Sonnet 5.5 · Anthropic".
    static let cloudPrefix = "anthropic/"
    static func cloudTag(_ model: String) -> String { cloudPrefix + model }
    var isCloud: Bool { route == .server && model.hasPrefix(Self.cloudPrefix) }
    var cloudModel: String? { isCloud ? String(model.dropFirst(Self.cloudPrefix.count)) : nil }

    /// The caption under the answer, in the meta style: "Apple Intelligence" · "Qwen3 4B Instruct · Host" ·
    /// "Claude Sonnet 5.5 · Anthropic" · "… + web" when a search fed it.
    var caption: String {
        var s: String
        switch route {
        case .apple: s = name
        case .host: s = "\(name) · Host"
        case .server: s = isCloud ? "\(name) · Anthropic" : "\(name) · Server"
        }
        if web == true { s += " + web" }
        return s
    }

    /// The "Switched to <model>" divider goes above an answer whose model differs from the previous answer's (both
    /// recorded). Keyed by the answer's message id.
    static func switches(in messages: [ChatSession.Message]) -> [UUID: String] {
        var out: [UUID: String] = [:]
        var last: ChatProvenance?
        for m in messages where m.role == .assistant {
            guard let p = m.provenance, !p.isAppNotice else { continue }   // no model wrote an app notice
            if let l = last, l.route != p.route || l.model != p.model { out[m.id] = "Switched to \(p.name)" }
            last = p
        }
        return out
    }

    /// The name the pill shows for a Host / server tag.
    @MainActor static func displayName(route: Route, model: String) -> String {
        if route == .apple { return ModelRouter.foundationModelName }
        if model.hasPrefix(cloudPrefix) { return ClaudeCatalog.shared.name(for: String(model.dropFirst(cloudPrefix.count))) }
        if let m = HostCatalog.shared.models.first(where: { $0.tag == model }) { return HostCatalog.shared.name(m) }
        return CatalogModel.friendlyName(forTag: model)
    }
}

#if DEBUG
/// `-ChatProvenanceSelfTest` — old answers decode with no provenance; a stored chat keeps it; the captions; the switch
/// divider; and the REAL send path (`-StubAnswerModels`, set here) records who wrote each answer.
enum ChatProvenanceSelfTest {
    @MainActor static func run() async -> String {
        var rows: [(String, Bool, String)] = []
        func row(_ n: String, _ ok: Bool, _ d: String = "") { rows.append((n, ok, d)) }

        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"assistant","text":"An old answer."}"#
        let decoded = try? JSONDecoder().decode(ChatSession.Message.self, from: Data(old.utf8))
        row("an-old-answer-decodes-with-no-provenance", decoded != nil && decoded?.provenance == nil)

        let apple = ChatProvenance(route: .apple, model: "Apple Intelligence", name: "Apple Intelligence")
        let qwen = ChatProvenance(route: .host, model: "qwen3:4b-instruct-2507-q4_K_M", name: "Qwen3 4B Instruct")
        var web = qwen; web.web = true
        let server = ChatProvenance(route: .server, model: "gemma3:12b", name: "Gemma 3 12B")
        row("captions", apple.caption == "Apple Intelligence" && qwen.caption == "Qwen3 4B Instruct · Host"
            && web.caption == "Qwen3 4B Instruct · Host + web" && server.caption == "Gemma 3 12B · Server",
            [apple, qwen, web, server].map(\.caption).joined(separator: " | "))

        var a1 = ChatSession.Message(role: .assistant, text: "One."); a1.provenance = apple
        var a2 = ChatSession.Message(role: .assistant, text: "Two."); a2.provenance = apple
        var a3 = ChatSession.Message(role: .assistant, text: "Three."); a3.provenance = qwen
        let legacy = ChatSession.Message(role: .assistant, text: "Old.")
        let u = { ChatSession.Message(role: .user, text: "Q") }
        let sw = ChatProvenance.switches(in: [legacy, u(), a1, u(), a2, u(), a3])
        row("a-divider-only-where-the-model-changes", sw.count == 1 && sw[a3.id] == "Switched to Qwen3 4B Instruct", "\(sw.values)")

        let chat = Chat(id: UUID(), title: "t", createdAt: Date(), updatedAt: Date(), messages: [u(), a3])
        let back = (try? JSONEncoder().encode(chat)).flatMap { try? JSONDecoder().decode(Chat.self, from: $0) }
        row("a-stored-chat-keeps-it", back?.messages.last?.provenance == qwen)

        // The real send path: two answers, Apple Intelligence then the Host's qwen (a switch in the middle).
        let d = UserDefaults.standard, prior = d.string(forKey: "StubAnswerModels")
        d.set("apple,qwen3:4b-instruct-2507-q4_K_M", forKey: "StubAnswerModels"); ModelRouter.stubAnswerCount = 0
        let s = ChatSession()
        await s.send("First question")
        await s.send("Second question")
        if let prior { d.set(prior, forKey: "StubAnswerModels") } else { d.removeObject(forKey: "StubAnswerModels") }
        let answers = s.messages.filter { $0.role == .assistant }
        let p = answers.map(\.provenance)
        row("send-records-who-wrote-each-answer", answers.count == 2 && p[0]?.route == .apple && p[0]?.model == "Apple Intelligence"
            && p[1]?.route == .host && p[1]?.model == "qwen3:4b-instruct-2507-q4_K_M" && p[1]?.web != true,
            "\(p.map { $0?.caption ?? "nil" })")
        row("the-switch-shows-a-divider", answers.count == 2 && ChatProvenance.switches(in: s.messages)[answers[1].id]?.hasPrefix("Switched to ") == true)
        row("the-answer-text-is-unchanged (copy / share)", answers.allSatisfy { !$0.text.contains("·") && !$0.text.contains("Host") })

        // Sweep 2b · 1c — the no-match line above the answer: derived from a Library turn's 0/0 receipt; never on an app
        // notice (library provenance), a decline, a survey, a General answer, or an empty stopped answer.
        let zero = ChatSession.Message.ReadReceipt(readInFull: 0, skimmed: 0, partial: false)
        var nm = ChatSession.Message(role: .assistant, text: "Paris.", readReceipt: zero); nm.provenance = apple
        var notice = ChatSession.Message(role: .assistant, text: "Nothing in your notes names it.", readReceipt: zero)
        notice.provenance = { var p = apple; p.library = true; return p }()
        let declinedNM = ChatSession.Message(role: .assistant, text: AppleChat.declineLine, readReceipt: zero, declined: true)
        let surveyed = ChatSession.Message(role: .assistant, text: "From your notes.", readReceipt: .init(readInFull: 0, skimmed: 3, partial: false))
        let readOne = ChatSession.Message(role: .assistant, text: "From the entry.", readReceipt: .init(readInFull: 1, skimmed: 0, partial: false))
        let generalAns = ChatSession.Message(role: .assistant, text: "Paris.")
        let stoppedEmpty = ChatSession.Message(role: .assistant, text: "", readReceipt: zero)
        let legacyNM = ChatSession.Message(role: .assistant, text: "Paris.", readReceipt: zero)   // saved before live-27
        row("no-match-line-on-a-no-match-answer", ChatTranscript.showsNoMatchLine(nm) && ChatTranscript.showsNoMatchLine(legacyNM))
        row("no-match-line-absent-elsewhere", ![notice, declinedNM, surveyed, readOne, generalAns, stoppedEmpty].contains(where: ChatTranscript.showsNoMatchLine))
        row("no-match-line-wording", ChatTranscript.noMatchLine == "This answer is from the model's general knowledge, not your notes.")
        // The real send path: a Library no-match turn (bare question, 0/0 receipt) shows it; the line is chrome — not in
        // the answer's text, so never in the history sent back; a survey turn (packet, receipt) doesn't.
        d.set("apple,apple", forKey: "StubAnswerModels"); ModelRouter.stubAnswerCount = 0
        let s2 = ChatSession()
        await s2.send(displayText: "What is the capital of France?", modelText: "What is the capital of France?",
                      systemPrompt: "plain", readReceipt: zero)
        await s2.send(displayText: "What did I note?", modelText: "PACKET\nQuestion: What did I note?",
                      systemPrompt: "library", readReceipt: .init(readInFull: 0, skimmed: 2, partial: false))
        if let prior { d.set(prior, forKey: "StubAnswerModels") } else { d.removeObject(forKey: "StubAnswerModels") }
        let a2s = s2.messages.filter { $0.role == .assistant }
        row("send-no-match-turn-shows-the-line", a2s.count == 2 && ChatTranscript.showsNoMatchLine(a2s[0]) && !ChatTranscript.showsNoMatchLine(a2s[1]),
            "\(a2s.map { ChatTranscript.showsNoMatchLine($0) })")
        row("the-line-is-never-in-the-answer-or-history", a2s.allSatisfy { !$0.text.contains(ChatTranscript.noMatchLine) }
            && !s2.streamingNoMatch)

        // Sweep 2b fix-up (verifier finding 1) — the app's own notice ("nothing in your notes names X"), built the way the
        // app builds it (`appendLibraryNotice`, no hand-set provenance): never under the no-match line, with the router's
        // last answer source nil (a fresh launch, or a turn that failed before the model answered) or set (an earlier
        // answer). No model wrote it, so no "who wrote this" caption and no "Switched to" divider either.
        let priorSource = ModelRouter.lastAnswerSource
        let s3 = ChatSession()
        ModelRouter.lastAnswerSource = nil
        s3.appendLibraryNotice(userText: "What did I write about Zorblax?", text: "Nothing in your notes names Zorblax.")
        let atLaunch = s3.messages.last
        ModelRouter.lastAnswerSource = .init(route: .host, model: "qwen3:4b-instruct-2507-q4_K_M")
        s3.appendLibraryNotice(userText: "What did I write about Quillow?", text: "Nothing in your notes names Quillow.")
        let afterAnswer = s3.messages.last
        ModelRouter.lastAnswerSource = priorSource
        row("app-notice-at-launch-has-no-no-match-line", atLaunch?.role == .assistant && atLaunch.map(ChatTranscript.showsNoMatchLine) == false,
            "line \(atLaunch.map(ChatTranscript.showsNoMatchLine) ?? true) · provenance \(atLaunch?.provenance?.caption ?? "nil")")
        row("app-notice-after-an-answer-has-no-no-match-line", afterAnswer?.role == .assistant && afterAnswer.map(ChatTranscript.showsNoMatchLine) == false)
        row("app-notice-has-no-caption-or-divider", [atLaunch, afterAnswer].allSatisfy { $0.map(ChatTranscript.showsCaption) == false }
            && ChatProvenance.switches(in: s3.messages).isEmpty,
            "captions \([atLaunch, afterAnswer].map { $0?.provenance?.caption ?? "none" }) · dividers \(ChatProvenance.switches(in: s3.messages).count)")
        // Sweep 2c · 2.11 — a notice saved by a build before dee809a3: the same 0/0 receipt but no appNotice provenance
        // (nil at launch, or the previous answer's model). Its fixed wording keeps the line off.
        let wording = LibrarianState.nothingFoundAnswer(subject: "Zorblax", roomName: "your notes", sampleCount: 0)
        let oldNotice = ChatSession.Message(role: .assistant, text: wording, readReceipt: zero)
        var oldNoticeAfter = oldNotice; oldNoticeAfter.provenance = qwen
        let withSample = ChatSession.Message(role: .assistant, text: LibrarianState.nothingFoundAnswer(subject: "Bolex", roomName: "your notes", sampleCount: 2), readReceipt: zero)
        row("old-format-notice-has-no-no-match-line", !ChatTranscript.showsNoMatchLine(oldNotice) && !ChatTranscript.showsNoMatchLine(oldNoticeAfter)
            && !ChatTranscript.showsNoMatchLine(withSample) && ChatTranscript.showsNoMatchLine(legacyNM),
            "control legacy no-match \(ChatTranscript.showsNoMatchLine(legacyNM))")
        row("app-notice-keeps-its-receipt", [atLaunch, afterAnswer].allSatisfy { $0?.readReceipt?.readInFull == 0 && $0?.readReceipt?.skimmed == 0 })

        let fails = rows.filter { !$0.1 }
        return (fails.isEmpty ? "PASS — \(rows.count)/\(rows.count)" : "FAIL — \(rows.count - fails.count)/\(rows.count)")
            + rows.map { "\n\($0.1 ? "PASS" : "FAIL") \($0.0)\($0.2.isEmpty ? "" : " — \($0.2)")" }.joined()
    }
}
#endif
