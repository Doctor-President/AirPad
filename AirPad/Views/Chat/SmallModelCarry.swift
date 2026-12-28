import Foundation
import FoundationModels

/// Chat remembers · Part F (audit 4.3) — a chat on the user's own server or Mac carries what it read. Every library
/// question's packet goes back as it was sent (newest and oldest alike), behind one fixed opening, so the server's own
/// prompt cache reuses the front on every follow-up. When the chat would pass about 85 % of the model's room, the oldest
/// packets are set aside — each entry kept as one line (its number, title and summary) — until it is back near 60 %, so
/// it happens once in a while and not on every turn. What was set aside is remembered in the sidecar (`setAside`, keys
/// "q:<question id>"), so the front stays the same from turn to turn. If that is still not enough, the oldest exchanges
/// are replaced by a short summary of what was asked. The user is told once, in the chat, where it happened.
enum SmallModelCarry {
    /// Ruling 6's line, exactly as T approved it (the plural); the singular is a draft for his check page.
    static func setAsideLine(model: String, entries: Int) -> String {
        entries == 1
            ? "To fit \(model), 1 entry read earlier is now kept as one line. Ask about it and I'll read it again."
            : "To fit \(model), \(entries) entries read earlier are now kept as one line each. Ask about any of them and I'll read it again."
    }
    static let lineIcon = "rectangle.compress.vertical"

    /// The room the conversation may use, in characters (≈ 3 a token), leaving ~2k tokens for the answer.
    static func capacity(windowTokens: Int) -> Int { max(0, windowTokens * 3 - 6_000) }

    struct Plan {
        var turns: [(role: String, content: String)]
        var packets: [String]          // packets replayed whole (what a follow-up may point back to)
        var setAside: [UUID]           // every question whose packet is kept as one line each (sticky)
        var newlySetAside: [UUID]      // set aside by this request
        var summarised: Int            // oldest exchanges replaced by the summary line
    }

    /// One derivation (also asked by the Librarian before it builds a follow-up packet).
    /// `compact(id)` = the one-line-each form of question `id`'s packet (nil: carried as typed).
    nonisolated static func plan(_ msgs: [ChatSession.Message], reserveChars: Int, windowTokens: Int,
                                 setAside: Set<UUID>, compact: (UUID) -> String?) -> Plan {
        let chat = ChatSession.withoutDeclined(msgs.filter { $0.role != .activity })
        let sourced = ChatSession.sourcedLastAnswer(chat)
        let packetIDs = chat.filter { $0.role == .user && $0.modelText != nil }.map(\.id)
        var aside = setAside.intersection(packetIDs)
        func build(_ aside: Set<UUID>) -> [(role: String, content: String)] {
            chat.map { m in
                let role = m.role == .user ? "user" : "assistant"
                if m.role == .user, let packet = m.modelText {
                    if aside.contains(m.id) { return (role, compact(m.id) ?? m.text) }
                    return (role, packet)
                }
                return (role, ChatSession.smallModelText(m, carrySources: m.id == sourced))   // review s69 (finding 6)
            }
        }
        func size(_ t: [(role: String, content: String)]) -> Int { t.reduce(reserveChars) { $0 + $1.content.count } }
        let cap = capacity(windowTokens: windowTokens), hi = cap * 85 / 100, lo = cap * 60 / 100
        var turns = build(aside)
        var newly: [UUID] = []
        if size(turns) > hi {
            for id in packetIDs where !aside.contains(id) {
                aside.insert(id); newly.append(id)
                turns = build(aside)
                if size(turns) <= lo { break }
            }
        }
        var summarised = 0
        if size(turns) > cap {
            // Still too much: the oldest exchanges become one short line of what was asked (the last exchange stays).
            var asked: [String] = []
            while turns.count > 2, size(turns) > lo {
                let t = turns.removeFirst()
                if t.role == "user" { asked.append(String(questionText(t.content).prefix(120))); summarised += 1 }
            }
            if let first = turns.firstIndex(where: { $0.role == "user" }), !asked.isEmpty {
                let line = "(Earlier in this chat, summarised: they asked " + asked.map { "“\($0)”" }.joined(separator: "; ") + ".)"
                turns[first].content = String(line.prefix(900)) + "\n\n" + turns[first].content
            }
            if turns.first?.role == "assistant" { turns.removeFirst() }
        }
        let packets = chat.compactMap { m -> String? in
            guard m.role == .user, let p = m.modelText, !aside.contains(m.id) else { return nil }
            return turns.contains { $0.content == p } ? p : nil
        }
        return Plan(turns: turns, packets: packets, setAside: packetIDs.filter { aside.contains($0) },
                    newlySetAside: newly, summarised: summarised)
    }

    /// The question at the end of a packet ("…Question: <q>"), else the text itself.
    nonisolated static func questionText(_ s: String) -> String {
        guard let r = s.range(of: "Question: ", options: .backwards) else { return s }
        return String(s[r.upperBound...])
    }

    /// The one-line-each form of a packet: what it read (its numbers, titles and summaries) and the question.
    static func compactPacket(question: String, reads: [(n: Int?, title: String, summary: String)]) -> String {
        let lines = reads.map { r -> String in
            let s = r.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let one = s.isEmpty ? "" : " — " + String(s.prefix(160))
            return (r.n.map { "[\($0)] " } ?? "") + r.title + one
        }
        return "(For this question AirPad read these entries; to save room they're now kept as one line each:\n"
            + lines.joined(separator: "\n") + ")\n\nQuestion: " + question
    }

    #if DEBUG
    static func selfTestRows() -> [(name: String, ok: Bool)] {
        typealias M = ChatSession.Message
        func packet(_ q: String, _ body: Int) -> String { "Some of your notes…\n" + String(repeating: "x", count: body) + "\nQuestion: " + q }
        let q1 = M(role: .user, text: "Q1", modelText: packet("Q1", 9_000), systemPrompt: "S")
        let q2 = M(role: .user, text: "Q2", modelText: packet("Q2", 9_000), systemPrompt: "S")
        let q3 = M(role: .user, text: "Q3")
        let msgs = [q1, M(role: .assistant, text: "A1"), q2, M(role: .assistant, text: "A2"), q3, M(role: .assistant, text: "A3")]
        let compact: (UUID) -> String? = { "(one line each) Question: " + ($0 == q1.id ? "Q1" : "Q2") }
        // A roomy window: both packets go whole, nothing set aside.
        let roomy = plan(msgs, reserveChars: 1_000, windowTokens: 32_768, setAside: [], compact: compact)
        // 8k window (cap 18,576 chars; 85 % = 15,789; 60 % = 11,145): 2 × 9k is over → the oldest goes, and only it.
        let fits = plan(msgs, reserveChars: 1_000, windowTokens: 8_192, setAside: [], compact: compact)
        let sticky = plan(msgs, reserveChars: 1_000, windowTokens: 32_768, setAside: [q1.id], compact: compact)
        // 2.4k window (cap 1,200 chars): even with both packets set aside, the reserve alone is over it → the summary line.
        let tiny = plan(msgs, reserveChars: 1_400, windowTokens: 2_400, setAside: [], compact: compact)
        return [
            ("carry: every library packet goes whole when it fits", roomy.packets.count == 2 && roomy.newlySetAside.isEmpty
                && roomy.turns.count == 6 && roomy.turns[0].content == q1.modelText),
            ("carry: over 85 % the OLDEST packet is set aside first", fits.newlySetAside.first == q1.id
                && fits.turns[0].content.hasPrefix("(one line each)")),
            ("carry: set aside only until back near 60 %", fits.newlySetAside == [q1.id] && fits.packets.count == 1),
            ("carry: what was set aside stays set aside (the front doesn't move)", sticky.setAside == [q1.id]
                && sticky.newlySetAside.isEmpty && sticky.turns[0].content.hasPrefix("(one line each)") && sticky.packets.count == 1),
            ("carry: still too much → the oldest exchanges become one summary line", tiny.summarised > 0
                && tiny.turns.first?.role == "user" && tiny.turns.contains { $0.content.contains("Earlier in this chat, summarised") }),
            ("carry: a question carried as typed is not a packet", !roomy.packets.contains("Q3")),
            ("line: ruling 6, exactly", setAsideLine(model: "qwen3.5:9b", entries: 6)
                == "To fit qwen3.5:9b, 6 entries read earlier are now kept as one line each. Ask about any of them and I'll read it again."),
            ("apple line: exactly", AppleFit.line
                == "Apple Intelligence holds about three pages at a time. AirPad re-reads what each question needs, and keeps the earlier part of this chat as a short summary."),
            ("apple summary: earlier exchanges, newest kept whole", AppleFit.summary(of: [("user", "What is a fern?"), ("assistant", "A plant. It has fronds.")])
                .contains("“What is a fern?”")),
        ]
    }
    #endif
}

/// Chat remembers · Part F (audit 4.4) — Apple's on-device model holds ~4,096 tokens for everything. AirPad re-reads what
/// each question needs (the library turn does, every question); of the chat so far the model gets the last exchange whole
/// and a short summary of what came before, made on the device. Sizes are counted with Apple's own token counter.
enum AppleFit {
    /// Ruling 6's line for Apple's model, exactly as T approved it. Shown once per chat, the first time something is shortened.
    static let line = "Apple Intelligence holds about three pages at a time. AirPad re-reads what each question needs, and keeps the earlier part of this chat as a short summary."

    /// The earlier exchanges as one short paragraph (no model call: the questions as asked and each answer's first sentence).
    static func summary(of turns: [(role: String, content: String)]) -> String {
        var parts: [String] = []
        var i = 0
        while i < turns.count {
            if turns[i].role == "user" {
                let q = String(SmallModelCarry.questionText(turns[i].content).prefix(140))
                var p = "they asked “\(q)”"
                if i + 1 < turns.count, turns[i + 1].role == "assistant" {
                    let a = turns[i + 1].content
                    let first = a.split(whereSeparator: { ".!?\n".contains($0) }).first.map(String.init) ?? a
                    p += " and you answered: \(first.trimmingCharacters(in: .whitespaces).prefix(140))"
                    i += 1
                }
                parts.append(p)
            }
            i += 1
        }
        // Newest last; keep the most recent when long.
        var out: [String] = []
        var n = 0
        for p in parts.reversed() { if n + p.count > 900 { break }; out.insert(p, at: 0); n += p.count }
        return out.joined(separator: "; ")
    }

    static func tokens(_ s: String) async -> Int {
        if #available(iOS 26.4, *), let t = try? await SystemLanguageModel.default.tokenCount(for: s) { return t }
        return s.count / 3 + 1
    }
    static var window: Int {
        if #available(iOS 26.4, *) { return SystemLanguageModel.default.contextSize }
        return 4_096
    }

    /// Fits the request to Apple's window. Unchanged when it fits.
    static func fit(system: String, history: [ModelRouter.WireMessage], user: String, answerTokens: Int)
        async -> (system: String, history: [ModelRouter.WireMessage], shortened: Bool) {
        guard !history.isEmpty else { return (system, history, false) }
        let fixed = await tokens(system) + tokens(user) + min(answerTokens, 1_000) + 60
        func histTokens(_ h: [ModelRouter.WireMessage]) async -> Int {
            await tokens(h.map { $0["content"] ?? "" }.joined(separator: "\n\n")) + 8 * h.count
        }
        if fixed + (await histTokens(history)) <= window { return (system, history, false) }
        let turns = history.map { (role: $0["role"] ?? "user", content: $0["content"] ?? "") }
        // The last exchange whole (a question and its answer), the rest as a summary in the instructions.
        var keep = 2
        while keep >= 0 {
            let kept = Array(history.suffix(keep))
            let earlier = Array(turns.dropLast(keep))
            let s = summary(of: earlier)
            let sys = s.isEmpty ? system : system + "\n\nEarlier in this chat (a short summary): " + s + "."
            let f = await tokens(sys) + tokens(user) + min(answerTokens, 1_000) + 60
            if f + (await histTokens(kept)) <= window { return (sys, kept, true) }
            keep -= 2
        }
        return (system, [], true)
    }
}
