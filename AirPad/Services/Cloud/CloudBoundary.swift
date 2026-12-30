import Foundation

/// Cloud keys first cut (2026-12-18) — THE one boundary between AirPad and a cloud model (P1: an entry marked Private is
/// never sent to a cloud model — not its text, title, tags, file names, a snippet, or a link to it).
///
/// Three layers, each structural (none relies on a caller remembering):
///   1. **Reading.** A cloud turn runs its retrieval inside `CloudBoundary.$building.withValue(true)`. Every read path the
///      Librarian uses filters through `CorpusStore.hidingPrivate` / `isHidden` / `hiddenNodeIDs`, which treat private
///      entries as hidden for the whole task while `building` is set — whatever "Show private" says. Then the turn's
///      candidates pass `admit` (a second, explicit filter on `Node.isPrivate`).
///   2. **History.** `ChatSession.cloudHistory` drops every earlier exchange that read a private entry (or that can't
///      say what it read), and everything after it: a local answer written while private entries were showing could
///      quote one.
///   3. **Sending.** `AnthropicClient` sends only a `SealedCloudRequest`, and the only way to make one is `seal`, which
///      refuses (throws `CloudBoundaryError.privateContent`) if any private entry's ID, title, file name, or any run of six
///      words from its text is in the request — or if the user hasn't agreed to the consent sheet for the provider.
///
/// `generate()` (chat titles, Map cluster labels, the session summary, web-query wording) can't reach the cloud at all:
/// it switches on `ModelRouter.localActive`, which has no cloud case.
enum CloudBoundary {
    /// Set for the whole task that builds a cloud request: private entries are hidden from every read path.
    @TaskLocal static var building = false

    /// The provider a sealed request goes to. One today.
    enum Provider: String, Codable, Sendable { case anthropic }

    // MARK: - Consent (outcome 5): agreed once per provider, before the first request ever

    /// v2 (vision, 2026-12-18): the consent now covers pictures, so an agreement to the first cut's text-only sheet is
    /// asked again once.
    private static func consentKey(_ p: Provider) -> String { "cloudConsent.v2.\(p.rawValue)" }
    static func hasConsent(_ p: Provider) -> Bool { UserDefaults.standard.object(forKey: consentKey(p)) != nil }
    static func recordConsent(_ p: Provider) { UserDefaults.standard.set(Date(), forKey: consentKey(p)) }
    static func withdrawConsent(_ p: Provider) { UserDefaults.standard.removeObject(forKey: consentKey(p)) }

    // MARK: - The private-entry index (what the send guard looks for)

    /// One private entry, as the guard sees it. Built from the store on the main actor, just before a send.
    struct PrivateMark: Sendable {
        let id: String
        let title: String
        let fileNames: [String]
        let text: String
    }
    /// Registered by the store when it loads (`CorpusStore.registerCloudBoundary`). Returns every entry marked Private.
    @MainActor static var privateEntries: () async -> [PrivateMark] = { [] }
    /// Vision — the fingerprints of every picture file in a Private entry (hero, gallery, inline, link previews).
    /// Registered by the store; read only when a request carries pictures (cached per file).
    @MainActor static var privatePictures: () async -> PrivatePictures = { PrivatePictures() }
    /// Step 6 — the SHA-256 of every file in a Private entry (documents and pictures): an attached PDF that is one of
    /// them is refused. Registered by the store; read only when a request carries a document.
    /// ★ Review fix R3-4 — with the entry each file belongs to (sha → entry id), so the stop names it.
    @MainActor static var privateFiles: () async -> [String: String] = { [:] }
    /// Part K — an entry's title by id, for the user's own screen (a stop names the entry; the line under an answer lists
    /// what was left out). Registered by the store.
    @MainActor static var entryTitle: (String) -> String? = { _ in nil }
    struct PrivatePictures: Sendable {
        var sha: Set<String> = []          // the files' exact bytes
        var looks: [UInt64] = []           // what they show (difference hashes): catches a re-encoded or resized copy
        var unreadable = 0                 // files not on this device yet (asked for)
        /// Part K — which Private entry each fingerprint belongs to (device only: the stop names it on screen).
        var shaOwner: [String: String] = [:]
        var lookOwner: [UInt64: String] = [:]
    }

    /// The fingerprints of every private entry, precomputed for `seal`.
    struct Fingerprints: Sendable {
        var ids: Set<String> = []
        var titles: [(title: String, id: String)] = []
        var fileNames: [(name: String, id: String)] = []
        var shingles: [Int: String] = [:]   // hash of 6 lower-cased words → the entry id
        var entryCount = 0
        /// Review fix 3 — titles guarded in a search's words and a page's address only: two or more words, or one word of
        /// six letters or more (normalised: case, punctuation and spacing don't matter).
        var searchTitles: [(title: String, id: String)] = []
        /// Part K — each Private entry's title by id (device only: what a stop names on screen).
        var names: [String: String] = [:]
        var original: [String: String] = [:]   // lower-cased id → the id as stored
    }
    static let shingleWords = 6

    static func fingerprints(_ marks: [PrivateMark]) -> Fingerprints {
        var f = Fingerprints()
        f.entryCount = marks.count
        for m in marks {
            f.ids.insert(m.id.lowercased())
            f.names[m.id] = m.title
            f.original[m.id.lowercased()] = m.id
            let t = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // A short title ("Notes", "Meeting notes") is too common to guard on its own: it would block ordinary requests
            // (fresh-eyes review). Titles of 3+ words or 16+ characters are guarded; every title's words still count
            // toward the six-word text runs, and layer 1 keeps private entries out in the first place.
            // ★ Part K (K5) — and in material a title must also hold at least one word that says something (not a filler or
            // frequent English word: `CommonWords.isUncommon`): "Notes for the week" or "My weekly notes" in an answer is
            // ordinary English, not that entry. Search words keep their own, wider title rule (review fix 3, unchanged).
            if (t.count >= 16 || t.split(separator: " ").count >= 3), words(t).contains(where: CommonWords.isUncommon) {
                f.titles.append((normalized(t), m.id))
            }
            let tw = words(t)
            if tw.count >= 2 || (tw.count == 1 && tw[0].filter(\.isLetter).count >= 6) { f.searchTitles.append((tw.joined(separator: " "), m.id)) }
            for n in m.fileNames where n.count >= 6 { f.fileNames.append((n.lowercased(), m.id)) }
            let w = words(m.title + "\n" + m.text)
            if w.count >= shingleWords {
                for i in 0...(w.count - shingleWords) { f.shingles[w[i..<(i + shingleWords)].joined(separator: " ").hashValue] = m.id }
            }
        }
        return f
    }

    /// Lower-cased words (letters and digits); everything else separates.
    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }
    static func normalized(_ s: String) -> String { words(s).joined(separator: " ") }

    /// The user's own typing in a chat, ready to compare marks against.
    struct OwnWords {
        let lower: String
        let flat: String
        let shingles: Set<Int>
        init(_ texts: [String]) {
            lower = texts.joined(separator: "\n").lowercased()
            // ★ Review fix R3-5 — per message: a run of words (or a title) that only exists across the join of two typed
            // messages is not something the user typed. " | " can't occur in a normalised title or run.
            var flats: [String] = []
            var sh = Set<Int>()
            for text in texts {
                let w = CloudBoundary.words(text)
                flats.append(w.joined(separator: " "))
                if w.count >= CloudBoundary.shingleWords {
                    for i in 0...(w.count - CloudBoundary.shingleWords) { sh.insert(w[i..<(i + CloudBoundary.shingleWords)].joined(separator: " ").hashValue) }
                }
            }
            flat = " " + flats.joined(separator: " | ") + " "
            shingles = sh
        }
    }

    /// Where private content was found in a request, if anywhere (nil = clean). `exempt` is the question the user typed
    /// for this turn: their own words are theirs to send, so a private title they typed doesn't block the turn.
    /// Chat remembers (Part A) — `ownWords`: everything the user typed in this chat. A mark (an ID, a file name, a title,
    /// a run of six words) that is in their own typing is theirs to send wherever it appears — a search Claude words from
    /// their question, a carried packet that quotes it. Marks they never typed are scanned everywhere.
    /// Part K (K6) — the words say which kind of mark only: never the entry, never its id.
    static func findPrivate(in parts: [String], exempt: String?, ownWords: [String] = [], fingerprints f: Fingerprints) -> String? {
        guard let m = matchPrivate(in: parts, exempt: exempt, ownWords: ownWords, fingerprints: f) else { return nil }
        noteMatched(m)
        return m.said
    }

    /// Part K — a mark found in text: which rule, whose (device only) and the words it matched (device only).
    struct TextMatch: Sendable, Equatable {
        let rule: Hit.Rule
        let entryID: String
        let matched: String
        var said: String {
            switch rule {
            case .id: return "the ID of a private entry"
            case .fileName: return "a file name from a private entry"
            case .title: return "the title of a private entry"
            default: return "text from a private entry"
            }
        }
    }
    /// The rules, in order: an id, a file name, a guarded title, a run of six words (see `findPrivate`).
    static func matchPrivate(in parts: [String], exempt: String?, ownWords: [String] = [], fingerprints f: Fingerprints) -> TextMatch? {
        guard f.entryCount > 0 else { return nil }
        var text = parts.joined(separator: "\n")
        // Only a real question is exempt (a short one like "why" would cut words all over the packet).
        if let exempt, exempt.count >= CloudDraft.Turn.typedCutFloor { text = text.replacingOccurrences(of: exempt, with: " ") }
        let own = OwnWords(ownWords)
        let lower = text.lowercased()
        for id in f.ids where lower.contains(id) && !own.lower.contains(id) { return TextMatch(rule: .id, entryID: f.original[id] ?? id, matched: id) }
        for (n, id) in f.fileNames where lower.contains(n) && !own.lower.contains(n) { return TextMatch(rule: .fileName, entryID: id, matched: n) }
        let w = words(text)
        let flat = " " + w.joined(separator: " ") + " "
        for (t, id) in f.titles where flat.contains(" " + t + " ") && !own.flat.contains(" " + t + " ") {
            return TextMatch(rule: .title, entryID: id, matched: t)
        }
        if w.count >= shingleWords {
            for i in 0...(w.count - shingleWords) {
                let key = w[i..<(i + shingleWords)].joined(separator: " ").hashValue
                if !own.shingles.contains(key), let id = f.shingles[key] {
                    return TextMatch(rule: .words, entryID: id, matched: w[i..<(i + shingleWords)].joined(separator: " "))
                }
            }
        }
        return nil
    }
    /// Self-tests tell a public duplicate's words from a leak by the words matched (DEBUG, in memory; never logged).
    static func noteMatched(_ m: TextMatch) {
        #if DEBUG
        if m.rule == .words { MainActor.assumeIsolated { debugMatchedWords.append(m.matched) } }
        #endif
    }

    // MARK: - Part K — what the check found, and where

    /// Part K — one thing the Private check found: which rule fired and where in the request. `entryID`, `entryTitle` and
    /// `matched` are for the user's own screen only (the stop names the entry and the words): `description` — what a log
    /// line, an error's description or a test file prints — carries the rule and the place and nothing else (K6).
    struct Hit: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        enum Rule: String, Sendable {
            case id, fileName = "file name", title, words = "six-word run", pictureEntry = "picture of a Private entry",
                 pictureByte = "picture byte", pictureLook = "picture look", listing, fileByte = "file byte",
                 readEntry = "an entry this request reads"
        }
        enum Place: String, Sendable {
            case system = "the system prompt", thisTurn = "this turn's packet", carried = "a carried packet",
                 answer = "an earlier answer", toolResult = "a tool result", picture = "a picture", file = "a file",
                 search = "search words"
        }
        var rule: Rule
        var place: Place
        /// Device only: the Private entry (its id as stored), its title, and the words or name that matched.
        var entryID: String? = nil
        var entryTitle: String? = nil
        var matched: String = ""
        /// Where to leave it out: the request message it sits in (nil: the system prompt, this turn's own pictures and
        /// files), the picture (its sent bytes' hash), the file (its hash).
        var messageIndex: Int? = nil
        var pictureHash: String? = nil
        var fileSHA: String? = nil
        /// The content-free line (K6): which rule, where. Never words, never the entry, never its id.
        var line: String { "rule=\(rule.rawValue) · where=\(place.rawValue)" }
        var description: String { line }
        var debugDescription: String { line }
    }

    /// Part K — the text check over a whole request, with where it matched. The same rules as before over the same text
    /// (the system prompt, every message as `Turn.scanned` reads it, every attached file's text, joined), so nothing that
    /// was caught is missed; then the part it is in, looking first where AirPad can leave something out (this turn's
    /// packet, then carried packets), then files, earlier answers, the system prompt. A run of six words across two parts
    /// is placed in the part where it ends.
    static func textHit(_ draft: CloudDraft, fingerprints f: Fingerprints) -> Hit? {
        guard f.entryCount > 0 else { return nil }
        let own = draft.ownWords
        typealias Part = (text: String, place: Hit.Place, index: Int?, sha: String?)
        // ★ Review fix R3-4 — the system prompt is not scanned: it is AirPad's own fixed text (ClaudeChat.opening, or a
        // small-model prompt on a plain question) plus the standing voice the user typed in Settings — never library material
        // (every request puts that in its messages; a small model's library packet never reaches the seal: routeChanged).
        // A match there could only be the user's own typing, and it left a stop with no way on.
        var parts: [Part] = []
        let last = draft.messages.count - 1
        for (i, m) in draft.messages.enumerated() {
            guard let s = m.scanned else { continue }
            parts.append((s, m.role == "assistant" ? .answer : (i == last ? .thisTurn : .carried), i, nil))
        }
        for d in draft.allDocuments { parts.append((d.text, .file, nil, d.sha256)) }
        guard matchPrivate(in: parts.map(\.text), exempt: nil, ownWords: own, fingerprints: f) != nil else { return nil }
        func hit(_ p: Part, _ m: TextMatch) -> Hit {
            noteMatched(m)
            return Hit(rule: m.rule, place: p.place, entryID: m.entryID, entryTitle: f.names[m.entryID], matched: m.matched,
                       messageIndex: p.index, fileSHA: p.sha)
        }
        for place in [Hit.Place.thisTurn, .carried, .file, .answer, .system] {
            for p in parts where p.place == place {
                if let m = matchPrivate(in: [p.text], exempt: nil, ownWords: own, fingerprints: f) { return hit(p, m) }
            }
        }
        var upTo: [String] = []
        for p in parts {
            upTo.append(p.text)
            if let m = matchPrivate(in: upTo, exempt: nil, ownWords: own, fingerprints: f) { return hit(p, m) }
        }
        return nil
    }

    /// Part K — the picture check over a whole request, with which picture and whose: one from an entry must come from an
    /// entry the request lists as read and that isn't Private; no picture's bytes (as stored or as sent), and no picture
    /// that looks the same, may be a Private entry's picture, whoever attached it.
    static func pictureHit(_ draft: CloudDraft, privateIDs: Set<String>, names: [String: String], index: PrivatePictures) -> Hit? {
        let listed = Set(draft.readEntries.map(\.nodeID))
        var all: [(pic: ModelPicture, message: Int?)] = []
        for (i, m) in draft.messages.enumerated() { for p in m.pictures { all.append((p, i)) } }
        for p in draft.pictures { all.append((p, nil)) }
        func hit(_ rule: Hit.Rule, _ p: (pic: ModelPicture, message: Int?), owner: String?) -> Hit {
            Hit(rule: rule, place: .picture, entryID: owner, entryTitle: owner.flatMap { names[$0] },
                messageIndex: p.message, pictureHash: p.pic.sentHash)
        }
        for p in all {
            if let n = p.pic.nodeID, privateIDs.contains(n) { return hit(.pictureEntry, p, owner: n) }
            // ★ Review fix R3-4 — the entry the picture came from is named (it isn't one the request reads).
            if let n = p.pic.nodeID, !listed.contains(n) { return hit(.listing, p, owner: n) }
        }
        for p in all {
            if let o = index.shaOwner[p.pic.sourceHash] ?? index.shaOwner[p.pic.sentHash] { return hit(.pictureByte, p, owner: o) }
            if index.sha.contains(p.pic.sourceHash) || index.sha.contains(p.pic.sentHash) { return hit(.pictureByte, p, owner: nil) }
            if let d = p.pic.dHash, let l = index.looks.first(where: { PictureKit.looksSame($0, d) }) {
                return hit(.pictureLook, p, owner: index.lookOwner[l])
            }
        }
        return nil
    }

    // MARK: - Admit (layer 1, explicit)

    /// A candidate the cloud may read: never a private entry, whatever "Show private" says.
    static func admit(_ node: Node?) -> Bool { node.map { !$0.isPrivate } ?? false }

    // MARK: - Seal (layer 3)

    /// Seals a request for the cloud: the consent check and the private-content guard. The ONLY way to make a
    /// `SealedCloudRequest` (its initialiser is private to this file).
    @MainActor static func seal(_ draft: CloudDraft) async throws -> SealedCloudRequest {
        guard hasConsent(draft.provider) else { throw CloudBoundaryError.noConsent }
        let marks = await privateEntries()
        let f = fingerprints(marks)
        // Chat remembers (Part A, F15) — what is scanned is decided by a tag set where each message is built, never by
        // matching strings: the parts the user typed (`Turn.typed`) are theirs and are cut out of their message; everything
        // else — carried packets, answers, this turn's material, a tool's results — is material and is scanned on every
        // request, wherever it sits. Step 6 — an attached file's text is scanned like the rest.
        // Part K — the check says which rule fired and where (`Hit`); the caller decides: leave out what AirPad gathered
        // by itself, or stop and ask (nothing here logs: the caller's one line is content-free, K6).
        if let hit = textHit(draft, fingerprints: f) {
            refusals += 1
            throw CloudBoundaryError.privateContent(hit)
        }
        // Vision — the fourth check: every picture (this turn's and any a carried message holds).
        let pictures = draft.allPictures
        if !pictures.isEmpty {
            let index = await privatePictures()
            if var hit = pictureHit(draft, privateIDs: Set(marks.map(\.id)), names: f.names, index: index) {
                refusals += 1
                if hit.entryTitle == nil, let id = hit.entryID { hit.entryTitle = entryTitle(id) }   // R3-4: a .listing owner
                throw CloudBoundaryError.privatePicture(hit)
            }
            // A Private entry's picture that isn't on this device yet can't be compared: an attached picture waits.
            if index.unreadable > 0, pictures.contains(where: { $0.origin == .attached }) {
                refusals += 1
                throw CloudBoundaryError.privatePicturesNotChecked
            }
        }
        // Step 6 — the fifth check: an attached file whose bytes are a Private entry's file.
        if !draft.allDocuments.isEmpty {
            let files = await privateFiles()
            if let d = draft.allDocuments.first(where: { files[$0.sha256] != nil }) {
                refusals += 1
                let at = draft.messages.firstIndex { $0.documents.contains { $0.sha256 == d.sha256 } }
                let owner = files[d.sha256]   // R3-4 — the stop names the entry the file belongs to
                throw CloudBoundaryError.privateFile(Hit(rule: .fileByte, place: .file, entryID: owner,
                                                         entryTitle: owner.flatMap { f.names[$0] ?? entryTitle($0) },
                                                         messageIndex: at, fileSHA: d.sha256))
            }
        }
        return SealedCloudRequest(draft: draft, checkedPrivateEntries: marks.count)
    }

    /// Librarian rebuild step 5 — a later step of a Claude search turn: the sealed request plus what has happened since
    /// (Claude's own blocks echoed back, the search results AirPad ran, Anthropic's search results). Every step passes
    /// the same scan as `seal` (structural: no step of the loop leaves unchecked). Search results are the web's words,
    /// not the library's, but a run of six words from a Private entry is refused wherever it comes from.
    @MainActor static func extend(_ sealed: SealedCloudRequest, tail: [CloudTailTurn], noMoreTools: Bool = false) async throws -> SealedCloudRequest {
        guard hasConsent(sealed.draft.provider) else { throw CloudBoundaryError.noConsent }
        let marks = await privateEntries()
        let f = fingerprints(marks)
        // Part K — a tool's results are checked (and anything matching left out) before they join the tail
        // (`ClaudeLoopState.leaveOutPrivateResults`); what is still caught here stops, saying where: Claude's own words of
        // this answer, or a result.
        for turn in tail {
            let parts = CloudTailTurn.scannedText(turn.content)
            if let m = matchPrivate(in: parts, exempt: sealed.draft.typedQuestion, ownWords: sealed.draft.ownWords, fingerprints: f) {
                noteMatched(m)
                refusals += 1
                throw CloudBoundaryError.privateContent(Hit(rule: m.rule, place: turn.role == "assistant" ? .answer : .toolResult,
                                                            entryID: m.entryID, entryTitle: f.names[m.entryID], matched: m.matched))
            }
        }
        let parts = tail.flatMap { CloudTailTurn.scannedText($0.content) }
        if let m = matchPrivate(in: parts, exempt: sealed.draft.typedQuestion, ownWords: sealed.draft.ownWords, fingerprints: f) {
            noteMatched(m)
            refusals += 1
            throw CloudBoundaryError.privateContent(Hit(rule: m.rule, place: .toolResult, entryID: m.entryID,
                                                        entryTitle: f.names[m.entryID], matched: m.matched))
        }
        return SealedCloudRequest(draft: sealed.draft, checkedPrivateEntries: marks.count, tail: tail,
                                  noMoreTools: noMoreTools || sealed.noMoreTools)
    }

    // MARK: - Outbound (Part A, F21): a search's words and a page's address, before they go

    /// Checks one search or page read before it reaches a search provider or a web page — on every route (Claude's own
    /// tool calls, a small model's, the searches the app words for a small model, the walk-away copy). The ONLY way to
    /// make a `CheckedOutbound`, which every `ToolExecutor` needs to run anything. `ownWords`: everything the user typed in
    /// this chat (theirs to send: a search built from their own question goes). Anything else that carries a mark of a
    /// Private entry — words a model took from an entry, a title it never typed — is not sent.
    #if DEBUG
    /// ★ Fix-up 3 · 1.10 (self-tests) — every search, page and Wikipedia lookup the app asked to send, in order: its words,
    /// and whether the check let it go. Every outbound web request passes here first (`ToolExecutor.execute`,
    /// `WikipediaGrounding.lookup`, the Apple path's lookup).
    @MainActor static var debugOutbound: [(name: String, words: String, sent: Bool)] = []
    #endif
    @MainActor static func checkOutbound(name: String, arguments: [String: Any], ownWords: [String]) async -> Result<CheckedOutbound, OutboundRefusal> {
        let r = await checkOutboundUnrecorded(name: name, arguments: arguments, ownWords: ownWords)
        #if DEBUG
        let sent: Bool = { if case .success = r { return true } else { return false } }()
        if debugOutbound.count > 4_000 { debugOutbound.removeFirst(2_000) }
        debugOutbound.append((name, outboundWords(name: name, arguments: arguments).joined(separator: " "), sent))
        #endif
        return r
    }
    @MainActor private static func checkOutboundUnrecorded(name: String, arguments: [String: Any], ownWords: [String]) async -> Result<CheckedOutbound, OutboundRefusal> {
        let words = outboundWords(name: name, arguments: arguments)
        if !words.isEmpty {
            let f = fingerprints(await privateEntries())
            // Review fix 3 — the existing rules, then a Private entry's whole title (two words or more, or one long word)
            // contained in the words: these words leave AirPad for a search provider, so a shorter title counts here.
            let rule: Hit.Rule?
            if let m = matchPrivate(in: words, exempt: nil, ownWords: ownWords, fingerprints: f) { noteMatched(m); rule = m.rule }
            else if findSearchTitle(in: words, ownWords: ownWords, fingerprints: f) != nil { rule = .title }
            else { rule = nil }
            if let rule {
                outboundRefusals += 1
                // Part K (K6) — one content-free line: the rule and "search words" (the turn goes on without it).
                let hit = Hit(rule: rule, place: .search)
                PrivateCheckLog.note(.leftOut, hit)
                return .failure(OutboundRefusal(name: name, why: hit.line))
            }
        }
        return .success(CheckedOutbound(name: name, arguments: arguments))
    }
    /// Review fix 3 (s65, CC's decision) — for a search's words and a page's address only: a Private entry's whole title,
    /// normalised (case, punctuation, spacing), of two words or more or one word of six letters or more, contained in the
    /// words as whole words. The user's own typing in this chat stays theirs to send, as for every other mark.
    static func findSearchTitle(in parts: [String], ownWords: [String], fingerprints f: Fingerprints) -> String? {
        guard !f.searchTitles.isEmpty else { return nil }
        let flat = " " + words(parts.joined(separator: " ")).joined(separator: " ") + " "
        let own = OwnWords(ownWords)
        for (t, _) in f.searchTitles where flat.contains(" " + t + " ") && !own.flat.contains(" " + t + " ") {
            return "the title of a private entry"
        }
        return nil
    }
    /// The words a call would send: a search's query, a page's address. (A count or a freshness window is the app's.)
    static func outboundWords(name: String, arguments: [String: Any]) -> [String] {
        ["query", "url", "q"].compactMap { arguments[$0] as? String }.filter { !$0.isEmpty }
    }
    struct OutboundRefusal: Error, Sendable { let name: String; let why: String }
    /// Searches and page reads the check kept back this launch.
    @MainActor static var outboundRefusals = 0

    /// How many sends the guard refused this launch (the canary self-test expects 0: layers 1 and 2 must hold first).
    @MainActor static var refusals = 0
    #if DEBUG
    /// The six words each text match was on (self-tests: tell a duplicate of a public entry from a leak).
    @MainActor static var debugMatchedWords: [String] = []
    #endif
}

enum CloudBoundaryError: LocalizedError, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case noConsent
    /// Part K — each Private match carries what was found and where (`CloudBoundary.Hit`): the stop names the entry and the
    /// words on the user's screen; the error's description (a log, a test file) says only the rule and the place.
    case privateContent(CloudBoundary.Hit)
    case privatePicture(CloudBoundary.Hit)
    case privatePicturesNotChecked
    case privateFile(CloudBoundary.Hit)
    case routeChanged

    /// What was found and where, for a Private match.
    var hit: CloudBoundary.Hit? {
        switch self {
        case .privateContent(let h), .privatePicture(let h), .privateFile(let h): return h
        default: return nil
        }
    }
    var isPrivatePicture: Bool { if case .privatePicture = self { return true } else { return false } }
    var isPrivateFile: Bool { if case .privateFile = self { return true } else { return false } }
    var isPrivateContent: Bool { if case .privateContent = self { return true } else { return false } }
    /// K6 — content-free (what `String(describing:)` and the walk-away log print).
    var description: String {
        switch self {
        case .noConsent: return "noConsent"
        case .routeChanged: return "routeChanged"
        case .privatePicturesNotChecked: return "privatePicturesNotChecked"
        case .privateContent(let h): return "privateContent(\(h.line))"
        case .privatePicture(let h): return "privatePicture(\(h.line))"
        case .privateFile(let h): return "privateFile(\(h.line))"
        }
    }
    var debugDescription: String { description }

    var errorDescription: String? {
        switch self {
        case .noConsent: return "Claude hasn't been switched on yet. Pick Claude in the model menu and agree to what it sends."
        case .routeChanged: return "The model changed while this question was being prepared, so nothing was sent. Ask again."
        case .privatePicturesNotChecked:
            return "Nothing was sent: a picture in an entry marked Private is still downloading, so the attached picture can't be checked against it yet. Try again in a minute."
        case .privateFile:
            return "Nothing was sent: the attached file is a file from an entry marked Private. Private entries never go to Claude."
        case .privatePicture:
            return "Nothing was sent: a picture in this request belongs to an entry marked Private. Private entries' pictures never go to Claude."
        case .privateContent:
            return "Nothing was sent: this request would have included something from an entry marked Private. Private entries never go to Claude."
        }
    }
}

/// What a cloud turn wants to send, before the guard has looked at it.
struct CloudDraft: Sendable {
    /// One message. Chat remembers (Part A) — `typed`: the parts of `content` the user typed (their question; their
    /// earlier questions as carried). Set where the message is built, never inferred: the scan cuts these out of this
    /// message and reads everything else as material. `pictures` / `documents`: what a carried message holds (Part B);
    /// the scan reads them with this turn's.
    struct Turn: Sendable, Equatable {
        var role: String           // "user" | "assistant"
        var content: String
        var typed: [String] = []
        var pictures: [ModelPicture] = []
        var documents: [ModelDocument] = []
        /// Part K — the chat messages this turn was built from (a carried question, its answer): where a match sits, so a
        /// stop can leave that exchange out. Not sent; not compared.
        var sourceIDs: [UUID] = []

        static func == (a: Turn, b: Turn) -> Bool {
            a.role == b.role && a.content == b.content && a.typed == b.typed
                && a.pictures.map(\.sourceHash) == b.pictures.map(\.sourceHash) && a.documents.map(\.sha256) == b.documents.map(\.sha256)
        }
        /// The shortest typing cut out of a message before the scan (as `findPrivate`'s exempt).
        static let typedCutFloor = 12
        /// What the scan reads of this message (nil: all of it is the user's own typing). An assistant message is never
        /// the user's typing.
        var scanned: String? {
            guard role == "user", !typed.isEmpty else { return content }
            var text = content
            // Review fix 5 — the same floor as `findPrivate`'s exempt: a short typing ("a", "why") would cut its letters out
            // of the whole packet before the scan. A short one stays in and is scanned (its marks are still the user's own).
            for t in typed where t.count >= Self.typedCutFloor { text = text.replacingOccurrences(of: t, with: " ") }
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
    }
    var provider: CloudBoundary.Provider = .anthropic
    var model: String
    var system: String
    var messages: [Turn]          // history + this turn, alternating, starting with "user"
    var maxTokens: Int
    /// The words the user typed for this turn (exempt from the title check: theirs to send).
    var typedQuestion: String?
    /// The entries whose words are in this request (this turn's packet + replayed packets): "What it read".
    var readEntries: [CloudReadEntry]
    /// Vision — this turn's pictures (they ride on the last user message). Checked by `seal`.
    var pictures: [ModelPicture] = []
    /// Librarian rebuild step 5 — the search tool Claude gets for this turn (none on a Library turn).
    var tools: ClaudeToolSet = .none
    /// Step 6 — PDFs the user attached, sent whole as document blocks on the last user message. Checked by `seal`.
    var documents: [ModelDocument] = []
    /// Chat remembers (Part B) — this request carries the chat: one opening, one tool list, every message as blocks with
    /// its own pictures and files, and the cache marks (`AnthropicClient.carryingBody`).
    var carries = false

    /// Real roles, alternating, starting with a user turn (the Messages API refuses anything else): runs of the same
    /// role are joined (their tags, pictures and files with them), and a leading assistant turn is dropped.
    static func alternating(_ turns: [Turn]) -> [Turn] {
        var out: [Turn] = []
        for t in turns where !t.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if out.isEmpty && t.role != "user" { continue }
            if let last = out.last, last.role == t.role {
                out[out.count - 1].content += "\n\n" + t.content
                out[out.count - 1].typed += t.typed
                out[out.count - 1].pictures += t.pictures
                out[out.count - 1].documents += t.documents
                out[out.count - 1].sourceIDs += t.sourceIDs
            } else { out.append(t) }
        }
        return out
    }
    /// ★ Part K (K5a) — everything the user typed in this chat, sent in this request or not (an exchange left out with
    /// "Continue without it", one left out for a Private read): his words are his wherever they appear, so an earlier
    /// answer that echoes them is exempt as his typing is (the same marks and floors as the rest of `ownWords`).
    var chatTyped: [String] = []
    /// Everything the user typed in this request and in this chat (their own words: a mark in them is theirs to send).
    var ownWords: [String] { messages.flatMap(\.typed) + [typedQuestion].compactMap { $0 } + chatTyped }
    /// Every picture in the request: this turn's and every carried message's.
    var allPictures: [ModelPicture] { messages.flatMap(\.pictures) + pictures }
    /// Every attached file in the request.
    var allDocuments: [ModelDocument] { messages.flatMap(\.documents) + documents }
}

/// An entry a cloud request carried words from (shown under the answer as "What it read").
struct CloudReadEntry: Codable, Hashable, Sendable {
    let nodeID: String
    let title: String
}

/// A request the boundary has checked. Only `CloudBoundary.seal` can make one.
struct SealedCloudRequest: Sendable {
    let draft: CloudDraft
    let checkedPrivateEntries: Int
    /// Step 5 — the search loop's later messages (empty on the first request). Only `CloudBoundary.extend` adds them.
    let tail: [CloudTailTurn]
    /// The step limit was reached: the tools stay declared (the history holds tool blocks); a further call gets an error
    /// result (no `tool_choice`, review fix 16).
    let noMoreTools: Bool
    fileprivate init(draft: CloudDraft, checkedPrivateEntries: Int, tail: [CloudTailTurn] = [], noMoreTools: Bool = false) {
        self.draft = draft
        self.checkedPrivateEntries = checkedPrivateEntries
        self.tail = tail
        self.noMoreTools = noMoreTools
    }
    #if DEBUG
    init(debugDraft: CloudDraft, tail: [CloudTailTurn] = []) { draft = debugDraft; checkedPrivateEntries = -1; self.tail = tail; noMoreTools = false }
    #endif
}

/// A search or page read the boundary has checked (Part A, F21). Only `CloudBoundary.checkOutbound` can make one, and a
/// `ToolExecutor` runs nothing without one.
struct CheckedOutbound: @unchecked Sendable {
    let name: String
    let arguments: [String: Any]
    fileprivate init(name: String, arguments: [String: Any]) { self.name = name; self.arguments = arguments }
}

/// One message of a search loop's tail: a role and its content blocks as JSON (echoed back exactly as Anthropic sent
/// them, or the tool results AirPad wrote).
struct CloudTailTurn: Sendable, Equatable {
    let role: String          // "assistant" | "user"
    let content: Data         // a JSON array of content blocks

    init(role: String, blocks: [[String: Any]]) {
        self.role = role
        self.content = (try? JSONSerialization.data(withJSONObject: blocks, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
    }
    var blocks: [[String: Any]] { ((try? JSONSerialization.jsonObject(with: content)) as? [[String: Any]]) ?? [] }

    /// Every readable string in the blocks (text, queries, tool results, titles, cited text) — not the opaque ones
    /// (encrypted search content, signatures), which are Anthropic's own and carry no words.
    static func scannedText(_ content: Data) -> [String] {
        var out: [String] = []
        func walk(_ v: Any, key: String?) {
            if let s = v as? String {
                if let key, ["encrypted_content", "encrypted_index", "signature", "data", "type", "id", "tool_use_id"].contains(key) { return }
                out.append(s)
            } else if let d = v as? [String: Any] {
                for (k, x) in d { walk(x, key: k) }
            } else if let a = v as? [Any] {
                for x in a { walk(x, key: key) }
            }
        }
        if let o = try? JSONSerialization.jsonObject(with: content) { walk(o, key: nil) }
        return out
    }
}
