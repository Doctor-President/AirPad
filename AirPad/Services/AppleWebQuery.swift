import Foundation

/// live-30 (A1) — Apple Intelligence + web, follow-ups. The pure parts (no app types, Foundation only), so the macOS
/// harness (`scripts/fm_chat_harness`) compiles exactly what the app runs.
///
/// T (TF 202610191843, iOS 27, General, Apple Intelligence): single questions searched well, but a vague follow-up ("…so
/// where does it stand now?") searched its own literal words and came back with sports "where does X stand" headlines.
/// The Host path doesn't have this: there the model writes the query with the chat in view. The standard fix (the
/// "condense the follow-up into a standalone query" step RAG chat apps use): a short separate on-device call rewrites the
/// latest question into a standalone search query from the last few turns; then the APP applies its year rule (the model
/// writes stale years — live-28 A6). Also here: the results framed as a search the app ran today (the model said "the
/// sources you provided" when they sat in the user's turn), answers in the model's own words, no social / video hosts,
/// and an answer that says the results don't answer the question counts as unconfirmed.
enum AppleWebQuery {

    // MARK: The standalone query

    /// The rewrite call's instructions (kept short: Apple's refusal rate is the constraint — live-23).
    /// live-33 — every search uses it (a first turn too), so it also leaves out how the answer should be laid out (T's
    /// "print for me a table of…" was rewritten "Table of the last 10 U.S. presidents…", and the provider returned news).
    static let rewriteInstructions = "You write web search queries. Given a conversation and the user's latest question, write one standalone search query that would find the answer, naming what the question refers to. Leave out how the answer should be laid out, such as a table or a chart. Reply with the query only."

    /// The rewrite call's prompt: the last few turns (each question and the start of its answer), then the latest question.
    static func rewritePrompt(turns: [(question: String, answer: String)], latest: String) -> String {
        let recent = turns.suffix(3).map { t in
            let a = t.answer.replacingOccurrences(of: "\n", with: " ")
            return "Question: \(t.question)\nAnswer: \(a.count > 240 ? String(a.prefix(240)) + "…" : a)"
        }
        return (recent + ["Latest question: \(latest)", "Search query:"]).joined(separator: "\n\n")
    }

    /// The model's reply → a query, or nil when it isn't one (empty, a refusal, a sentence of chat, far too long).
    static func cleanRewrite(_ raw: String) -> String? {
        var line = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        for prefix in ["search query:", "query:", "search:", "standalone query:"] where line.lowercased().hasPrefix(prefix) {
            line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        // live-31 — an answer instead of a query (seen on the Simulator: an HTML table of presidents): no query.
        if line.range(of: #"</?[a-zA-Z][^>]*>"#, options: .regularExpression) != nil || line.filter({ $0 == "|" }).count >= 2 { return nil }
        // live-33 — a URL in the query ("Japan Prime Minister(https://www.japantimes.co.jp/…)", seen on the Simulator)
        line = line.replacingOccurrences(of: #"\(?\s*https?://\S+?\s*\)?(?=\s|$)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        line = line.replacingOccurrences(of: #"[\[\]{}<>]"#, with: "", options: .regularExpression)   // "[Panama Canal] …" (seen)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*_. "))
        // live-31 — a JSON-shaped reply ({"query": "…"}, seen on the Simulator): the key goes, the value stays.
        line = line.replacingOccurrences(of: #"^(search[ _]?)?query"?\s*:\s*"?"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*_. "))
        let lower = line.lowercased()
        let refusal = ["i cannot", "i can't", "i'm sorry", "i am sorry", "sorry", "i'm unable", "i am unable", "as an ai"]
        guard line.count >= 3, line.count <= 160, !refusal.contains(where: { lower.hasPrefix($0) }) else { return nil }
        return line
    }

    private static let yearPattern = #"\b(19|20)\d{2}\b"#

    /// live-37 (1) — what the rewrite ADDED: a name (a capitalised word past the first) or a number that the conversation
    /// doesn't have. Years are the year rule's (a model year goes, a typed one stays). A word counts as said when the
    /// conversation has it or a word sharing its stem ("Germany" / "German", "iPhones" / "iPhone"); dots go ("U.S." = "US");
    /// number words count as their figures ("ten" = "10"). live-36's rewrites: "Price of iPhone 15" → ["15"]; "How many
    /// days has Angela Merkel been in office" → ["Angela", "Merkel"]; "List of US presidents from George H. W. Bush to Joe
    /// Biden" → ["George", …]; "Japan prime minister" → [].
    static func addedTerms(_ rewrite: String, conversation: String) -> [String] {
        func words(_ s: String) -> [String] {
            s.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: #"(?<=\w)\.(?=\w)|(?<=\b\w)\.(?=\s|$)"#, with: "", options: .regularExpression)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" })
                .map { String($0).replacingOccurrences(of: #"'s$"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "'-")) }
                .filter { !$0.isEmpty }
        }
        let numberWords = ["one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
                           "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "fifteen": "15", "twenty": "20"]
        // Part J (Tier 1, T 12-27: "no rule may throw the chat's subject away") — a name the chat has in another spelling or
        // spacing is said: "MrBeast" for "Mr. beast", "Mr Beast" for "MrBeast" (camel-case pieces, and the conversation
        // with its spaces and dots taken out for a name of five letters or more).
        func camelPieces(_ w: String) -> [String] {
            w.replacingOccurrences(of: #"(?<=[a-z])(?=[A-Z])"#, with: " ", options: .regularExpression).split(separator: " ").map { $0.lowercased() }
        }
        let said = Set(words(conversation).flatMap { w -> [String] in
            let l = w.lowercased(); return [l] + camelPieces(w) + (numberWords[l].map { [$0] } ?? [])
        })
        let squashed = conversation.lowercased().filter { $0.isLetter || $0.isNumber }
        func isSaid(_ w: String) -> Bool {
            let l = w.lowercased()
            if said.contains(l) { return true }
            if !l.contains(where: \.isNumber) {
                if l.count >= 5, squashed.contains(l) { return true }
                let pieces = camelPieces(w)
                if pieces.count > 1, pieces.allSatisfy({ said.contains($0) }) { return true }
            }
            guard l.count >= 4, !l.contains(where: \.isNumber) else { return false }
            return said.contains { $0.count >= 4 && (l.hasPrefix($0) || $0.hasPrefix(l)) && min(l.count, $0.count) >= max(l.count, $0.count) - 3 }
        }
        var added: [String] = []
        for (i, w) in words(rewrite).enumerated() {
            let isNumber = w.contains(where: \.isNumber)
            if isNumber, w.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil { continue }   // the year rule's
            let isName = !isNumber && i > 0 && w.first?.isUppercase == true
                || !isNumber && w.dropFirst().contains(where: \.isUppercase)   // "iPhone", "PlayStation" anywhere
            guard isNumber || isName, !isSaid(w), !added.contains(w) else { continue }
            added.append(w)
        }
        return added
    }


    /// The app's year rule on any query: a year the user typed stays; any other year the model wrote goes; a current-state
    /// request gets today's year ("…so where does it stand now?" → "… 2026"), so the provider favours this year.
    static func applyYearRule(_ query: String, userText: String, currentState: Bool, now: Date = Date()) -> String {
        let typed = Set(matches(yearPattern, in: userText))
        var q = query
        for y in Set(matches(yearPattern, in: query)) where !typed.contains(y) {
            // live-33 — the year's preposition goes with it ("…presidents from 1977 to 2026" read "…from to 2026")
            q = q.replacingOccurrences(of: #"(?i)\b(?:(?:from|between|since|in|of|until|till|to|and|through|during)\s+)?\#(y)\b"#, with: "", options: .regularExpression)
        }
        q = q.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([?.!,])"#, with: "$1", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if currentState, matches(yearPattern, in: q).isEmpty {
            q += " " + String(Calendar(identifier: .gregorian).component(.year, from: now))
        }
        return q
    }

    /// When no rewrite is available (live-33: the last resort, `WebEvidence.searchQuery`, with the question's request words
    /// removed): the previous search's query plus the new question
    /// (the topic carries; the question says what is wanted now). No previous search → the question as written.
    /// live-31: only the previous query's FIRST question carries (a fallback of a fallback snowballed — the gauntlet's
    /// chat searched "oarfish? squid? Antarctica? news?" for its fourth question).
    static func fallbackQuery(previousQuery: String?, question: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let p = previousQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return q }
        var topic = p.replacingOccurrences(of: yearPattern, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let mark = topic.firstIndex(of: "?") { topic = String(topic[...mark]) }
        return topic + " " + q
    }

    /// Part J (Tier 1, T 12-27 standing rule 2: "when AirPad does write one, it is written with the chat in view. A question
    /// that leans on the chat is never searched by its own words alone, and no rule may throw the chat's subject away") —
    /// the names the user typed in the chat's earlier questions: "Mr. beast", "Lakeview Observatory", "iPhone".
    /// ★ Review fix R2-2 (replaces fix 11's "the first name the chat ever named") — the subject is the CURRENT THREAD:
    /// walk back from the newest prior question while each question leans on the chat (`needsContext`); the first one going
    /// back that doesn't lean is the thread's root. The root's names, then the names of the newest question in the thread
    /// that names something. "Mr. beast" → "What about the Bald Eagle story?" → a third follow-up carries Mr. beast and Bald
    /// Eagle; "Mr. beast" → "Who is the current CEO of Tesla?" (a new thread) → "And what is his net worth?" carries Tesla.
    /// `priorQuestions` are the questions of the chat's web turns only (`AppleWebGrounding.webQuestions`), oldest first.
    static func chatSubject(priorQuestions: [String]) -> [String] {
        var thread: [String] = []
        for q in priorQuestions.reversed() {
            thread.insert(q, at: 0)
            if !needsContext(q) { break }
        }
        guard let root = thread.first else { return [] }
        let rootNames = names(in: root)
        let newest = thread.reversed().lazy.map(names(in:)).first { !$0.isEmpty } ?? []
        let squash: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        var out: [String] = []
        for n in Array(rootNames.prefix(1)) + newest + Array(rootNames.dropFirst()) where !out.contains(where: { squash($0) == squash(n) }) {
            out.append(n)
        }
        return out
    }
    static func names(in text: String) -> [String] {
        var out: [String] = []
        let ns = text as NSString
        // An honorific and the word after it, whatever its case ("Mr. beast").
        let hon = try! NSRegularExpression(pattern: #"\b(?:Mr|Mrs|Ms|Dr|St|Mx)\.?\s+[A-Za-z][\w'-]*"#)
        for m in hon.matches(in: text, range: NSRange(location: 0, length: ns.length)) { out.append(ns.substring(with: m.range)) }
        // Runs of capitalised words that aren't the sentence's first word, words with a capital inside ("MrBeast", "iPhone"),
        // and acronyms ("NASA").
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        var run: [String] = []
        func flush() { if !run.isEmpty { out.append(run.joined(separator: " ")); run = [] } }
        for (i, raw) in tokens.enumerated() {
            let w = raw.trimmingCharacters(in: .punctuationCharacters)
            guard let f = w.first else { flush(); continue }
            let inner = w.dropFirst().contains(where: \.isUppercase) && w.contains(where: \.isLowercase)
            let acronym = w.count >= 2 && w.allSatisfy { $0.isUppercase || $0.isNumber } && w.contains(where: \.isLetter)
            let cap = f.isUppercase && i > 0 && !["I", "I'm", "I've", "I'd"].contains(w)
            if (cap || inner || acronym), !["Mr", "Mrs", "Ms", "Dr", "St", "Mx"].contains(w) { run.append(w) } else { flush() }
            if raw.last.map({ ".?!,;:".contains($0) }) == true { flush() }
        }
        flush()
        // Keep the longest of overlapping names ("Mr. beast" over "beast").
        let squash: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        var kept: [String] = []
        for n in out.sorted(by: { $0.count > $1.count }) where !kept.contains(where: { squash($0).contains(squash(n)) }) { kept.append(n) }
        return kept
    }
    /// The query with the chat's subject in it: each subject name the query doesn't already carry goes first (the root's
    /// first, at most two). A name counts as carried in any spelling or spacing ("MrBeast" for "Mr. beast"), or when the
    /// query shares one of the name's own words of four letters or more ("observatory hours" carries "Lakeview Observatory").
    /// Review fix 11 — only a SUBJECT name counts: a query sharing some other four-letter word with an earlier question
    /// ("capital") doesn't count as carrying the chat. A follow-up whose chat names nothing keeps the previous search's
    /// topic (`fallbackQuery`).
    /// Review fix R2-2 — 11b's sibling exit is gone (it threw the subject away; T's rule 2: no rule may): "capital of
    /// Germany" for a leaning follow-up after "What is the capital of France?" is searched "France capital of Germany".
    static func carrySubject(_ query: String, priorQuestions: [String]) -> String {
        let subject = Array(chatSubject(priorQuestions: priorQuestions).prefix(2))
        guard !subject.isEmpty else { return query }
        let squash: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        let q = squash(query)
        let queryWords = Set(query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        func carried(_ n: String) -> Bool {
            let core = squash(n.replacingOccurrences(of: #"^(?:Mr|Mrs|Ms|Dr|St|Mx)\.?\s+"#, with: "", options: .regularExpression))
            if q.contains(squash(n)) || (core.count >= 4 && q.contains(core)) { return true }
            let own = n.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                .filter { $0.count >= 4 && !["mrs"].contains($0) }
            return own.contains(where: queryWords.contains)
        }
        let missing = subject.filter { !carried($0) }
        if missing.isEmpty { return query }
        return missing.joined(separator: " ") + " " + query
    }

    /// live-31 — does the question lean on the conversation (a pronoun for something said before, an elliptical opener,
    /// or a few words)? "Who built it?", "And which of them…", "So where does it stand now?", "who won" do; "What is the
    /// scientific name of the colossal squid?" asked after an oarfish answer doesn't, and is searched as written (the
    /// gauntlet: such questions were rewritten / prefixed with the previous topic and answered from its results).
    static func needsContext(_ q: String) -> Bool {
        if !WikipediaGrounding.live31, isCorrection(q) { return true }   // live-32 — a correction is about the last answer
        let t = q.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        if words.count <= 4 { return true }
        if t.range(of: #"^(and|so|but|also|then|what about|how about|why|more on|any more|what else)\b"#, options: .regularExpression) != nil { return true }
        let refs: Set<String> = ["it", "it's", "its", "they", "they're", "them", "their", "theirs", "those", "these", "he", "she", "him", "her", "his", "hers"]
        if words.contains(where: { refs.contains($0) }) { return true }
        return t.range(of: #"\b(which of|the other|the same|the latter|the former|that one|this one)\b"#, options: .regularExpression) != nil
    }

    /// live-32 — the user corrects the last answer ("you're not showing the current president. Joe Biden is no longer
    /// president" — T): it leans on the chat, so it's searched again as a follow-up (live-31 searched its literal words
    /// and got Quora threads and "is Biden in hospice?" pages).
    static func isCorrection(_ q: String) -> Bool {
        let t = q.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"^(no|nope|wrong|incorrect|not quite|not true|actually)\b"#,
            #"^you('re| are|'ve| have)? ?(not|wrong|mistaken|missing|forgot|missed|left|skipped|omitted|didn't|did not|haven't|have not|got|aren't|are not)\b"#,
            #"^(that's|that is|this is|it's|it is|that was|this was) (wrong|not right|incorrect|outdated|out of date|old|not (true|correct|current|accurate|up to date))\b"#,
            #"\b(is|are|was|were) no longer\b"#,
            #"\b(out of date|outdated|not up to date)\b"#,
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    /// "Thanks", "ok", "great, got it" — not a question to search again.
    static func isChitChat(_ q: String) -> Bool {
        let t = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if t.isEmpty { return true }
        let phrases = ["thanks", "thank you", "thx", "ok", "okay", "cool", "great", "nice", "got it", "perfect", "awesome",
                       "makes sense", "interesting", "wow", "good to know", "cheers", "ty", "sounds good", "lol", "haha"]
        let words = t.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        return words.count <= 5 && phrases.contains { t == $0 || t.hasPrefix($0 + " ") || t.hasSuffix(" " + $0) }
    }

    /// A real follow-up question (searched again after a turn that searched): asks something, isn't chit-chat, and
    /// leans on the conversation (live-31, `needsContext`) — a new standalone question is judged on its own.
    static func isFollowUpQuestion(_ q: String) -> Bool {
        let t = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isChitChat(t), needsContext(t) else { return false }
        if t.hasSuffix("?") || (!WikipediaGrounding.live31 && isCorrection(t)) { return true }
        let openers = ["what", "who", "when", "where", "why", "how", "which", "is ", "are ", "was ", "were ", "did ", "does ",
                       "do ", "can ", "could ", "will ", "would ", "has ", "have ", "so ", "and ", "tell me", "any ", "more on"]
        return openers.contains { t.hasPrefix($0) }
    }

    // MARK: Sources

    /// Social and video hosts stay out of the packet (a post or a clip isn't a source to cite).
    static let socialHosts = ["instagram.com", "facebook.com", "fb.com", "tiktok.com", "x.com", "twitter.com", "threads.net",
                              "threads.com", "pinterest.com", "youtube.com", "youtu.be"]
    static func isSocial(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return socialHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    /// The provider is asked for this many so three remain after the filter.
    static let requestCount = 8

    // MARK: The answer turn

    /// The answer turn. The results stay IN the turn, labelled as the app's own search today that the user hasn't seen
    /// (live-29 put them under "Web results (searched …)", and the model said "the sources you provided"); the
    /// instructions say where they come from and how to use them. Measured on this Mac (synthetic, ×5): results in the
    /// session instructions instead → citing 77/85 and the measles text tripping the guardrail 4 of 5; in the turn
    /// without "not from the user" → "you provided" 5 times; this → 0 refusals, 83/85 cite, 0 "you provided", news 25/25.
    static let turnInstructions = "Each question comes with web results the app found for it today; they come from the app's search, not from the user, who hasn't seen them. Answer the question from them in your own words, not by copying their sentences, and put the result's number in brackets, like [1], after each fact you take from one. If you answer with a table, end with a short line naming the results it came from, like \"Sources: [1], [2]\". Where they disagree with what you remember, they are right: they are newer than your training. If they don't answer it, say so plainly."
    static func turnPacket(day: String, query: String, question: String, results: [(title: String, date: String?, snippet: String)]) -> String {
        let list = results.enumerated().map { i, r in "[\(i + 1)] \(r.title)\(r.date.map { " — " + $0 } ?? "")\n\(r.snippet)" }
        return (["Web results the app found today (\(day)) for \"\(query)\":"] + list + ["Question: \(question)"]).joined(separator: "\n\n")
    }

    /// The answer says the results don't answer the question (in its opening): it is unconfirmed, whatever [n] it cites.
    /// "The results don't mention X, but [1] says Y" (a partial answer that goes on) still counts as an answer.
    static func saysResultsDontAnswer(_ answer: String) -> Bool {
        let t = answer.lowercased().replacingOccurrences(of: "’", with: "'")
        let opening = String(t.split(whereSeparator: { ".!?\n".contains($0) }).first ?? Substring(t))
        guard opening.count <= 260 else { return false }
        let subject = #"(the |these |those )?(search |web )?(results?|sources?|articles?|snippets?|pages?)( provided| given| above| here)?"#
        let denial = #"(do(es)?n't|do(es)? not|did not|didn't|don't|fail to|aren't|are not|isn't|is not) (seem to )?(answer|mention|say|cover|address|contain|include|provide|give|specify|state|discuss|talk about|have|offer)"#
        let patterns = [subject + #"\s+(\[\d+\](,? ?(and )?\[\d+\])*\s*)?"# + denial,
                        #"none of (the |these )?(search |web )?(results?|sources?|articles?)"#,
                        #"(no|not any) (information|details?|mention|answer)[^.]{0,40}\b(in|from) (the |these )?(search |web )?(results?|sources?|articles?)"#,
                        #"(the |these )?(search |web )?(results?|sources?) (only|just) (mention|cover|discuss|talk about)"#]
        guard patterns.contains(where: { opening.range(of: $0, options: .regularExpression) != nil }) else { return false }
        // "…, but [1] says …" — a partial answer that goes on to answer from a result.
        return opening.range(of: #",? but (\[\d+\]|according to|it|they|the)"#, options: .regularExpression) == nil
    }

    /// The [n] markers out of an answer that turned out unconfirmed (they would read as support).
    static func strippingCitationMarkers(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s?\[\d+\](\s?[-–,]\s?\[\d+\])*"#, with: "", options: .regularExpression)
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    // MARK: Pure rows (`-AppleWebSelfTest` and the Mac harness)

    static func selfTestRows(now: Date) -> [(name: String, ok: Bool, detail: String)] {
        var rows: [(String, Bool, String)] = []
        func row(_ n: String, _ ok: Bool, _ d: String = "") { rows.append((n, ok, d)) }
        let y = String(Calendar(identifier: .gregorian).component(.year, from: now))
        let r1 = applyYearRule("Lakeview Observatory telescope status 2024", userText: "So where does it stand now?", currentState: true, now: now)
        row("year-rule-drops-a-model-year-and-adds-today's", r1 == "Lakeview Observatory telescope status \(y)", r1)
        let r2 = applyYearRule("Treaty of Westphalia 1648 aftermath", userText: "What happened after the 1648 treaty?", currentState: false, now: now)
        let r3 = applyYearRule("List of US presidents from 1977 to 2026", userText: "Can you print for me a table of the last 10 US presidents up until today", currentState: true, now: now)
        row("year-rule-takes-the-year's-preposition-too", r3 == "List of US presidents \(y)", r3)
        row("year-rule-keeps-a-year-the-user-typed", r2 == "Treaty of Westphalia 1648 aftermath", r2)
        row("rewrite-cleaned", cleanRewrite("Search query: \"Artemis II launch date\".\nThis finds…") == "Artemis II launch date",
            cleanRewrite("Search query: \"Artemis II launch date\".") ?? "nil")
        row("rewrite-json-shape", cleanRewrite("{\"query\": \"list of US presidents, their parties and causes of death\"}") == "list of US presidents, their parties and causes of death",
            cleanRewrite("{\"query\": \"list of US presidents, their parties and causes of death\"}") ?? "nil")
        row("rewrite-that-is-a-table-is-no-query", cleanRewrite("<table><tr><th>US President</th><th>Party</th></tr></table>") == nil
            && cleanRewrite("| President | Party |") == nil)
        row("rewrite-url-dropped", cleanRewrite("Japan Prime Minister(https://www.japantimes.co.jp/news/leaders/prime-minister/)") == "Japan Prime Minister",
            cleanRewrite("Japan Prime Minister(https://www.japantimes.co.jp/news/leaders/prime-minister/)") ?? "nil")
        row("rewrite-brackets-dropped", cleanRewrite("[Panama Canal] water restrictions current status") == "Panama Canal water restrictions current status")
        // live-37 (1) — live-36's rewrites that added what the user never said; and the ones that only resolved.
        row("rewrite-added-a-model-number", addedTerms("Price of iPhone 15", conversation: "What's the price of an iPhone?") == ["15"],
            addedTerms("Price of iPhone 15", conversation: "What's the price of an iPhone?").joined(separator: ","))
        row("rewrite-added-a-name", addedTerms("How many days has Angela Merkel been in office", conversation: "how many days has the German chancellor been in office?") == ["Angela", "Merkel"]
            && !addedTerms("List of US presidents from George H. W. Bush to Joe Biden", conversation: "Can you print for me a table of the last 10 US presidents up until today").isEmpty)
        row("rewrite-that-only-resolves-is-kept", addedTerms("Japan prime minister", conversation: "Who is Japan's prime minister?").isEmpty
            && addedTerms("Germany chancellor days in office", conversation: "how many days has the German chancellor been in office?").isEmpty
            && addedTerms("Friedrich Merz time in office", conversation: "Who is the chancellor of Germany?\nFriedrich Merz is the chancellor of Germany.\nhow long has he been in office?").isEmpty
            && addedTerms("Last 10 U.S. presidents list 2024", conversation: "a table of the last ten US presidents").isEmpty,
            addedTerms("Last 10 U.S. presidents list 2024", conversation: "a table of the last ten US presidents").joined(separator: ","))
        row("rewrite-refusal-is-no-query", cleanRewrite("I'm sorry, but I can't help with that.") == nil && cleanRewrite("  ") == nil)
        // Part J (Tier 1) — T's follow-up (12-27): the rewrite "MrBeast …" is not an added name; the chat's subject is carried.
        row("J: a name the chat has in another spelling isn't added", addedTerms("MrBeast bald eagle nest story", conversation: "Has Mr. beast engaged in any fishy or sinister behavior?\nWhat about the Bald Eagle story?").isEmpty
            && addedTerms("Mr Beast eagle", conversation: "What has MrBeast done?").isEmpty
            && addedTerms("How many days has Angela Merkel been in office", conversation: "how many days has the German chancellor been in office?") == ["Angela", "Merkel"],
            addedTerms("MrBeast bald eagle nest story", conversation: "Has Mr. beast engaged in any fishy or sinister behavior?\nWhat about the Bald Eagle story?").joined(separator: ","))
        row("J: a leaning follow-up's query carries the chat's subject", carrySubject("Bald Eagle story", priorQuestions: ["Has Mr. beast engaged in any fishy or sinister behavior?"]) == "Mr. beast Bald Eagle story"
            && carrySubject("MrBeast bald eagle nest", priorQuestions: ["Has Mr. beast engaged in any fishy or sinister behavior?"]) == "MrBeast bald eagle nest"
            && carrySubject("Who won?", priorQuestions: ["When does the Lakeview Observatory open its new telescope?"]) == "Lakeview Observatory Who won?"
            && carrySubject("observatory hours", priorQuestions: ["When does the Lakeview Observatory open its new telescope?"]) == "observatory hours",
            carrySubject("Bald Eagle story", priorQuestions: ["Has Mr. beast engaged in any fishy or sinister behavior?"]))
        // Review fix 11 — the earliest subject persists; the shortcut needs a SUBJECT name (a shared "capital" isn't one).
        let mrBeast = ["Has Mr. beast engaged in any fishy or sinister behavior?", "What about the Bald Eagle story?"]
        let third = carrySubject("his team statement about it", priorQuestions: mrBeast)
        row("J fix 11: a third leaning follow-up still carries the chat's first subject (MrBeast)",
            chatSubject(priorQuestions: mrBeast) == ["Mr. beast", "Bald Eagle"] && third.hasPrefix("Mr. beast")
                && carrySubject("Bald Eagle team response", priorQuestions: mrBeast) == "Mr. beast Bald Eagle team response", third)
        // Review fix R2-2 — 11b reverted (a CHANGED case: "capital of Germany" after France carries France again); the subject
        // is the current thread (a new standalone question starts one).
        row("R2-2: \"capital of Germany\" after the France question carries France (changed case: 11b's sibling exit reverted); a subject name counts as carried",
            carrySubject("capital of Germany", priorQuestions: ["What is the capital of France?"]) == "France capital of Germany"
                && carrySubject("MrBeast bald eagle nest", priorQuestions: mrBeast) == "MrBeast bald eagle nest",
            carrySubject("capital of Germany", priorQuestions: ["What is the capital of France?"]))
        let tesla = ["Has Mr. beast engaged in any fishy or sinister behavior?", "Who is the current CEO of Tesla?"]
        row("R2-2: after a topic change the thread's subject is carried (Tesla), not the chat's first (MrBeast)",
            chatSubject(priorQuestions: tesla) == ["Tesla", "CEO"] && carrySubject("net worth", priorQuestions: tesla) == "Tesla CEO net worth"
                && carrySubject("net worth", priorQuestions: tesla + ["And how old is he?"]) == "Tesla CEO net worth",
            carrySubject("net worth", priorQuestions: tesla))
        row("fallback-carries-the-previous-query", fallbackQuery(previousQuery: "Lakeview Observatory telescope 2026", question: "Who won?")
            == "Lakeview Observatory telescope Who won?", fallbackQuery(previousQuery: "Lakeview Observatory telescope 2026", question: "Who won?"))
        row("a-standalone-question-isn't-a-follow-up", !isFollowUpQuestion("What is the scientific name of the colossal squid?")
            && !isFollowUpQuestion("When was Antarctica first sighted, and did anyone land there at the time?")
            && isFollowUpQuestion("And which of them was the most recent to go?") && isFollowUpQuestion("Who built it?"))
        row("fallback-never-snowballs", fallbackQuery(previousQuery: "What family does the oarfish belong to? What is the squid? 2026", question: "Who named it?")
            == "What family does the oarfish belong to? Who named it?",
            fallbackQuery(previousQuery: "What family does the oarfish belong to? What is the squid? 2026", question: "Who named it?"))
        row("follow-up-vs-chit-chat", isFollowUpQuestion("so where does it stand now?") && isFollowUpQuestion("What happened next?")
            && isFollowUpQuestion("who won") && !isFollowUpQuestion("Thanks!") && !isFollowUpQuestion("ok cool") && !isFollowUpQuestion("Great, got it."))
        row("social-hosts-out", isSocial("https://www.instagram.com/p/abc") && isSocial("https://m.youtube.com/watch?v=1") && isSocial("https://x.com/a/status/1")
            && !isSocial("https://www.reuters.com/world/") && !isSocial("https://example.com/x.com-review"))
        row("says-results-don't-answer", saysResultsDontAnswer("The search results [1], [2] and [3] don't mention who won the final. As of my knowledge, …")
            && saysResultsDontAnswer("None of the results say when the bridge reopens.")
            && saysResultsDontAnswer("The provided results do not specify the current status of the project."))
        row("a-partial-answer-is-still-an-answer", !saysResultsDontAnswer("The results don't give the exact date, but [1] says the launch slipped to spring.")
            && !saysResultsDontAnswer("The telescope saw first light in November [1]."))
        row("markers-stripped", strippingCitationMarkers("They don't say [1], [2]. Nor [3]–[4].") == "They don't say. Nor.",
            strippingCitationMarkers("They don't say [1], [2]. Nor [3]–[4]."))
        let pk = turnPacket(day: "20 October 2026", query: "q", question: "Q?", results: [("T", "published 19 October 2026", "S")])
        row("framed-as-the-app's-search", pk.hasPrefix("Web results the app found today (20 October 2026) for \"q\":")
            && pk.contains("[1] T — published 19 October 2026\nS") && pk.hasSuffix("Question: Q?")
            && turnInstructions.contains("not from the user") && turnInstructions.contains("own words"))
        return rows
    }
}
