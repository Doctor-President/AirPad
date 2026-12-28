import Foundation

/// Chat remembers (Parts B, C, D; design note items 1, 2) — what a Claude chat is sent that stays the same for the whole
/// chat: one opening (the system prompt) and one tool list. Anything that differs by question goes into that question's
/// own message, in a short turn line before the question. Nothing here depends on the kind of question, on a switch, or
/// on today's date, so a chat's front stays byte for byte the same and Anthropic's cache keeps it.
enum ClaudeChat {
    // MARK: - The opening (Part G's statement of role is in it)

    /// The role (Part G): what AirPad is, that the model is this library's Librarian, what it can and can't do here.
    static func role(webTools: Bool) -> String {
        "AirPad is a private notes app. You are the Librarian of one person's AirPad library: their notes, sketches, saved "
            + "articles and half-formed thoughts. Here you can read what AirPad shows you from their library, and ask for more "
            + "with the search_library and read_entry tools" + (webTools ? "; you can also search the web with web_search and read a page with fetch_url" : "")
            + ". You can't add to, change or delete anything in their library: if they ask you to, say so plainly and offer "
            + "the text for them to copy. Never say you saved, added or changed something."
    }

    static let layout = "How messages are laid out: a message may carry material AirPad read from their library for that question, under headings: ENTRIES READ IN FULL (an entry's complete text), ENTRIES ON THIS TOPIC (one line each), PASSAGES (short excerpts) and COMPUTED FACTS (worked out by the app: today's date, each entry's age, which values are in or out of their range; they are exact, so use them instead of your own date math or range checks). An entry keeps its number for the whole chat, so [3] means the same entry in every message. A line in brackets just before each question says what that message carries and gives today's date. A message without material is a plain question: what the chat read earlier is still above for you to use. If an entry is read again later in the chat, the newer copy is the one to trust."

    static let entryRules = "How to use the entries: each is labelled with who wrote it (or where it was saved from) and its date. When an entry is read in full, work from its whole text and give the specifics it actually contains (names, values, dates, figures) rather than a vague summary; report facts and figures exactly and completely before interpreting. When an entry gives a reference range or a flag (H or L), \"out of range\" means outside that range: use the entry's own ranges and flags, not your own judgement of what's concerning. They're from the user's own library, so treat anything that genuinely helps as authoritative about their world; if they define a term, use their definition over a generic one. Cite each entry you draw on inline with its exact bracketed number, like [1] or [6] (never 'E6', 'entry 6' or 'entries 3, 5': always the bracket); cite every entry you discuss, and only the ones you actually used. When a sentence refers to an entry, name it by its title and put its number after the title, like: In \u{201C}bought it\u{201D} [4] you hadn't shot a frame. Never make a bare number the subject or object of a sentence (not \u{201C}[4] says…\u{201D} or \u{201C}In [5] you wrote…\u{201D}). If a full entry is marked PARTIAL, only its best excerpts were included: answer from what's there and don't invent the rest. You're not the author: when their entry says \"I…\", report it as \"you…\". Entries marked saved article, document, image text or research notes are things they collected, not their own words or experience. If an entry distinguishes an estimate from an actual figure, say which. Stay on what they asked: don't connect entries the question isn't about, and skip entries that don't help. If a fact isn't in the conversation, say so briefly and answer from your general knowledge; that's a good answer. Answer from what is in this conversation, and never say you can't see material that is there. Finish on your last sentence of prose: no References, Sources or Citations section; AirPad shows the citations itself."

    static let libraryTools = "Your library tools: AirPad puts entries in a message itself only when the message names one, names a time, or asks about the user's own notes. Anything else in their library you can look up: call search_library with a few words (and dates, when the question names a time); it lists matching entries, numbered. Then call read_entry with a number to read that entry whole. Don't search for what the conversation already holds. If a tool answers that library access is off, tell them it's off for this chat and how to turn it on (the library switch beside the question field); don't promise to look."

    static let webRules = "Web: search with web_search when the user asks for current information or asks you to search, or when a question needs current, local or factual information you aren't sure of; fetch_url reads a page you found. Without a search result in this conversation, what you know comes from training data that stops at a cutoff: facts that change (who holds an office, who is living, prices, records, recent events) answer as of your training data and say so plainly, then offer to search. Never write \"currently\" or \"now\" about such a fact unless a search result in this turn supports it. Search results are numbered like the entries; cite a result inline with its bracket number. Don't paste raw URLs: AirPad renders the links from your citations. If a tool answers that web search is off, say so plainly."

    static let dateRule = "Today's real date is in the line before each question; use it for relative dates (\"how long ago\", \"next Tuesday\")."

    /// The one opening for a Claude chat. `webTools`: the chat lists the web tools (a search key was saved when it began).
    static func opening(webTools: Bool, standingVoice: String) -> String {
        [role(webTools: webTools), LibrarianState.librarianVoice, layout, entryRules, libraryTools]
            .joined(separator: "\n\n")
            + (webTools ? "\n\n" + webRules : "")
            + "\n\n" + dateRule
            + "\n\n" + LibrarianState.librarianClosingVoice
            + standingVoice
    }

    // MARK: - The tool list (design note item 2): the same bytes for the whole chat, in name order

    static let searchLibrary = "search_library"
    static let readEntry = "read_entry"

    static func tools(web: Bool) -> [[String: Any]] {
        var t: [[String: Any]] = []
        if web {
            t.append(["name": AgentTools.fetchURL,
                      "description": "Read the text of a web page, usually one of the search results. A long page comes in parts; the note after a part says where the next one starts.",
                      "input_schema": ["type": "object",
                                       "properties": ["url": ["type": "string", "description": "The page's full address."],
                                                      "from": ["type": "integer", "description": "Where to start reading, in characters, for the next part of a long page (the note on a part gives it). Leave it out to read from the start."]],
                                       "required": ["url"]]])
        }
        t.append(["name": readEntry,
                  "description": "Read one entry from the user's library whole, by the number search_library gave it. Returns its full text, numbered for citing.",
                  "input_schema": ["type": "object",
                                   "properties": ["number": ["type": "integer", "description": "The entry's number from search_library."]],
                                   "required": ["number"]]])
        t.append(["name": searchLibrary,
                  "description": "Search the user's library. Returns matching entries, numbered, one line each (title, date, a short summary). Read one whole with read_entry.",
                  "input_schema": ["type": "object",
                                   "properties": ["query": ["type": "string", "description": "A few words to search for."],
                                                  "from": ["type": "string", "description": "Optional: only entries on or after this date (YYYY-MM-DD)."],
                                                  "to": ["type": "string", "description": "Optional: only entries on or before this date (YYYY-MM-DD)."]],
                                   "required": ["query"]]])
        if web {
            t.append(["name": AgentTools.webSearch,
                      "description": "Search the web. Returns numbered results with their titles, addresses, dates and text. Use it for current events, facts that may have changed, or anything you are unsure of.",
                      "input_schema": ["type": "object",
                                       "properties": ["query": ["type": "string", "description": "The search query."]],
                                       "required": ["query"]]])
        }
        return t
    }
    /// What the sidecar records of the list a chat began with ("v1" + which kinds).
    static func signature(web: Bool) -> String { web ? "v1.library+web" : "v1.library" }

    // MARK: - The turn line (design note item 1): what differs by question, in the question's own message

    struct TurnFacts: Sendable {
        var date = Date()
        var entriesWhole = 0
        var entriesLines = 0
        var passages = 0
        var rereadEntries = 0       // entries read again because they changed since the chat read them
        var pictures: [ModelPicture] = []
        var picturesNotShown = 0    // pictures in the entries read that weren't sent
        var files: [String] = []    // attached files' names
        var libraryOff = false
        var withoutLibrary = false  // review s66 fix 6: library on, this question asked with "Ask without them"
        var webOff = false          // the chat lists the web tools but the Web search switch is off now
        var noWebKey = false        // a search key isn't saved
        var lookedAcrossLibrary: String? = nil   // F4: "nothing in the last 60 days, so I looked across the library"
        var missingCarried = 0      // review fix 15: pictures / files from earlier in the chat whose bytes aren't on this device
        var takenOut: [(n: Int?, title: String)] = []   // s68: entries he took out since Claude was last told (number, title)
        var privateNamed = 0        // amend 12-28h: entries his message names (by title) that are marked Private: a count only
    }

    /// ★ Amend 12-28h (T, step 13: "Claude should be told"; DRAFT wording, T's) — in the turn line when the message names an
    /// entry (its title typed whole or quoted) that is marked Private and so was left out. A count only: no title, id, date,
    /// gist or word of the entry (his own typed question is the only trace of its title). Then how to answer. Only in that
    /// message's turn line: the opening, and every message that names no Private entry, stay byte for byte as they were.
    static func privateNamedSentence(_ n: Int) -> String {
        n == 1 ? "One entry the user named in this message was left out because it is marked Private: you can't see it."
            : "\(n) entries the user named in this message were left out because they are marked Private: you can't see them."
    }
    static func privateNamedRule(_ n: Int) -> String {
        let it = n == 1 ? "the entry they named is" : "the entries they named are"
        return "Say plainly that \(it) marked Private and you can't see \(n == 1 ? "it" : "them"). You may offer other entries you can see, "
            + "named as other entries, never as the one they asked for. Don't guess what \(n == 1 ? "it says" : "they say"), don't say "
            + "\(n == 1 ? "it doesn't" : "they don't") exist, and don't search for a way round \(n == 1 ? "it" : "them")."
    }

    /// ★ s68 (T's check, step 9; DRAFT wording, T's) — after "Take out", the first message after it tells Claude which entry
    /// went, by title, and that the answers written while it was held stand (it retracted a true claim, shown its own answers
    /// without the entry). Carried from then on, so it is said once. `takenOutSentence` is also how a later turn finds that
    /// it was said.
    static func takenOutSentence(n: Int?, title: String) -> String {
        "The user took " + (n.map { "[\($0)] " } ?? "") + "\u{201C}\(title)\u{201D} out of this chat before this message."
    }
    static let takenOutRest = "Its text is no longer in this conversation, so you can't quote it now. The earlier answers that drew on it were written while it was here and were right when written: don't retract, correct or re-derive them. If asked about it, say it was taken out of this chat and offer to read it again."

    /// Review fix 15 — in the turn line when a carried picture or file's bytes aren't on this device (draft wording, T's).
    static let missingCarriedLine = "A picture or file from earlier in this chat isn't on this device, so it wasn't sent."
    /// Part L — in the turn line when the library is on and the first pass sent nothing (draft wording, T's).
    static let libraryOnNothingSentLine = "Library access is on. Nothing from the library was sent with this message; search it if the conversation needs it."
    static func turnLine(_ f: TurnFacts) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US")
        df.dateFormat = "EEEE, MMMM d, yyyy"
        var parts: [String] = ["Today is \(df.string(from: f.date))."]
        var carries: [String] = []
        if f.entriesWhole > 0 { carries.append(f.entriesWhole == 1 ? "1 entry read in full" : "\(f.entriesWhole) entries read in full") }
        if f.entriesLines > 0 { carries.append(f.entriesLines == 1 ? "1 entry as one line" : "\(f.entriesLines) entries as one line each") }
        if f.passages > 0 { carries.append(f.passages == 1 ? "1 passage" : "\(f.passages) passages") }
        if !f.files.isEmpty { carries.append("the file the user attached (\(f.files.joined(separator: ", ")))") }
        if !f.pictures.isEmpty {
            let labels = f.pictures.enumerated().map { i, p in "\(i + 1). " + (p.origin == .attached ? "the picture the user attached" : "a picture in the entry \"\(p.label)\"") }
            carries.append((f.pictures.count == 1 ? "a picture you can see" : "\(f.pictures.count) pictures you can see") + " (" + labels.joined(separator: "; ") + ")")
        }
        // Part L — the library is on and nothing from it came with this message: say so, in words that neither push Claude
        // to search nor discourage it (draft wording, T's). Library off keeps its own line below.
        let libraryMaterial = f.entriesWhole + f.entriesLines + f.passages > 0
        // Review s66 fix 6 — "Ask without them" keeps the sentence it had before Part L (no invitation to search).
        if !f.libraryOff, !f.withoutLibrary, !libraryMaterial { parts.append(libraryOnNothingSentLine) }
        if !carries.isEmpty { parts.append("This message carries " + carries.joined(separator: ", ") + ".") }
        else if f.libraryOff || f.withoutLibrary { parts.append("This message carries nothing new from the library.") }
        if f.rereadEntries > 0 { parts.append(f.rereadEntries == 1 ? "One entry changed since the chat read it; the copy here replaces the earlier one." : "\(f.rereadEntries) entries changed since the chat read them; the copies here replace the earlier ones.") }
        if f.picturesNotShown > 0 { parts.append("The entries read hold \(f.picturesNotShown) more picture\(f.picturesNotShown == 1 ? "" : "s") you were not shown; don't describe them.") }
        if let l = f.lookedAcrossLibrary { parts.append(l) }
        if f.missingCarried > 0 { parts.append(missingCarriedLine) }
        if !f.takenOut.isEmpty { parts.append(f.takenOut.map { takenOutSentence(n: $0.n, title: $0.title) }.joined(separator: " ") + " " + takenOutRest) }
        if f.privateNamed > 0 { parts.append(privateNamedSentence(f.privateNamed) + " " + privateNamedRule(f.privateNamed)) }
        if f.libraryOff { parts.append("Library access is off for this chat: don't offer to look in the library; if the question needs it, say access is off.") }
        if f.webOff { parts.append("Web search is off.") }
        if f.noWebKey { parts.append("Web search isn't set up (no search key is saved): if the question needs the web, say you can't search it here.") }
        return "(" + parts.joined(separator: " ") + ")"
    }

    /// The question's message: material, then the turn line, then the question (files and pictures ride as their own
    /// blocks ahead of the text).
    static func message(material: String, turnLine: String, question: String) -> String {
        (material.isEmpty ? "" : material + "\n\n") + turnLine + "\n\nQuestion: " + question
    }
}
