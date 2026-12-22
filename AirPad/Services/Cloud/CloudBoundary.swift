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
    @MainActor static var privateFiles: () async -> Set<String> = { [] }
    struct PrivatePictures: Sendable {
        var sha: Set<String> = []          // the files' exact bytes
        var looks: [UInt64] = []           // what they show (difference hashes): catches a re-encoded or resized copy
        var unreadable = 0                 // files not on this device yet (asked for)
    }

    /// The fingerprints of every private entry, precomputed for `seal`.
    struct Fingerprints: Sendable {
        var ids: Set<String> = []
        var titles: [(title: String, id: String)] = []
        var fileNames: [(name: String, id: String)] = []
        var shingles: [Int: String] = [:]   // hash of 6 lower-cased words → the entry id
        var entryCount = 0
    }
    static let shingleWords = 6

    static func fingerprints(_ marks: [PrivateMark]) -> Fingerprints {
        var f = Fingerprints()
        f.entryCount = marks.count
        for m in marks {
            f.ids.insert(m.id.lowercased())
            let t = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // A short title ("Notes", "Meeting notes") is too common to guard on its own: it would block ordinary requests
            // (fresh-eyes review). Titles of 3+ words or 16+ characters are guarded; every title's words still count
            // toward the six-word text runs, and layer 1 keeps private entries out in the first place.
            if t.count >= 16 || t.split(separator: " ").count >= 3 { f.titles.append((normalized(t), m.id)) }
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

    /// Where private content was found in a request, if anywhere (nil = clean). `exempt` is the question the user typed
    /// for this turn: their own words are theirs to send, so a private title they typed doesn't block the turn.
    static func findPrivate(in parts: [String], exempt: String?, fingerprints f: Fingerprints) -> String? {
        guard f.entryCount > 0 else { return nil }
        var text = parts.joined(separator: "\n")
        // Only a real question is exempt (a short one like "why" would cut words all over the packet).
        if let exempt, exempt.count >= 12 { text = text.replacingOccurrences(of: exempt, with: " ") }
        let lower = text.lowercased()
        for id in f.ids where lower.contains(id) { return "the ID of a private entry (\(id.prefix(8))…)" }
        for (n, id) in f.fileNames where lower.contains(n) { return "a file name from a private entry (\(id.prefix(8))…)" }
        let w = words(text)
        let flat = " " + w.joined(separator: " ") + " "
        for (t, id) in f.titles where flat.contains(" " + t + " ") { return "the title of a private entry (\(id.prefix(8))…)" }
        if w.count >= shingleWords {
            for i in 0...(w.count - shingleWords) {
                if let id = f.shingles[w[i..<(i + shingleWords)].joined(separator: " ").hashValue] {
                    #if DEBUG
                    NSLog("[CloudBoundary] matched words: %@", w[i..<(i + shingleWords)].joined(separator: " "))
                    MainActor.assumeIsolated { debugMatchedWords.append(w[i..<(i + shingleWords)].joined(separator: " ")) }
                    #endif
                    return "text from a private entry (\(id.prefix(8))…)"
                }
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
        // The user's own earlier questions are theirs: left out of the scan (the history carries them verbatim).
        let typed = Set(draft.userTypedHistory)
        // Step 6 — an attached file's text is scanned like the rest (the user chose it, but a copy of a Private entry's
        // text still never goes).
        let parts = [draft.system] + draft.messages.filter { !($0.role == "user" && typed.contains($0.content)) }.map(\.content)
            + draft.documents.map(\.text)
        if let hit = findPrivate(in: parts, exempt: draft.typedQuestion, fingerprints: f) {
            refusals += 1
            NSLog("[CloudBoundary] REFUSED a request: it held %@", hit)
            #if DEBUG
            for (i, p) in parts.enumerated() where findPrivate(in: [p], exempt: draft.typedQuestion, fingerprints: f) != nil {
                NSLog("[CloudBoundary] … in part %d of %d (%@, %d chars): %@", i, parts.count, i == 0 ? "system" : (i == parts.count - 1 ? "this turn" : "history"),
                      p.count, String(p.prefix(300)))
            }
            #endif
            throw CloudBoundaryError.privateContent(hit)
        }
        // Vision — the fourth check: every picture. One from an entry must come from an entry this request lists as read
        // and that isn't Private; and no picture's bytes (as stored, or as sent) may be a Private entry's picture, whoever
        // attached it.
        if !draft.pictures.isEmpty {
            let privateIDs = Set(marks.map(\.id))
            let listed = Set(draft.readEntries.map(\.nodeID))
            for p in draft.pictures {
                if let n = p.nodeID, privateIDs.contains(n) || !listed.contains(n) {
                    refusals += 1
                    NSLog("[CloudBoundary] REFUSED a request: a picture from entry %@ (%@)", String(n.prefix(8)),
                          privateIDs.contains(n) ? "Private" : "not listed as read")
                    throw CloudBoundaryError.privatePicture
                }
            }
            let index = await privatePictures()
            // The same bytes, or the same picture re-encoded or resized (fresh-eyes review P1: the app stores a photo
            // re-encoded, so the copy a user attaches from Photos is never byte-identical to the Private entry's file).
            if let p = draft.pictures.first(where: { pic in
                index.sha.contains(pic.sourceHash) || index.sha.contains(pic.sentHash)
                    || (pic.dHash.map { d in index.looks.contains { PictureKit.looksSame($0, d) } } ?? false)
            }) {
                refusals += 1
                NSLog("[CloudBoundary] REFUSED a request: a picture (%@) is a Private entry's picture", String(p.sourceHash.prefix(12)))
                throw CloudBoundaryError.privatePicture
            }
            // A Private entry's picture that isn't on this device yet can't be compared: an attached picture waits.
            if index.unreadable > 0, draft.pictures.contains(where: { $0.origin == .attached }) {
                refusals += 1
                NSLog("[CloudBoundary] REFUSED an attached picture: %d Private picture(s) not on this device yet", index.unreadable)
                throw CloudBoundaryError.privatePicturesNotChecked
            }
        }
        // Step 6 — the fifth check: an attached file whose bytes are a Private entry's file.
        if !draft.documents.isEmpty {
            let files = await privateFiles()
            if let d = draft.documents.first(where: { files.contains($0.sha256) }) {
                refusals += 1
                NSLog("[CloudBoundary] REFUSED a request: the attached file (%@) is a Private entry's file", String(d.sha256.prefix(12)))
                throw CloudBoundaryError.privateFile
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
        let parts = tail.flatMap { CloudTailTurn.scannedText($0.content) }
        if let hit = findPrivate(in: parts, exempt: sealed.draft.typedQuestion, fingerprints: f) {
            refusals += 1
            NSLog("[CloudBoundary] REFUSED a search step: it held %@", hit)
            throw CloudBoundaryError.privateContent(hit)
        }
        return SealedCloudRequest(draft: sealed.draft, checkedPrivateEntries: marks.count, tail: tail,
                                  noMoreTools: noMoreTools || sealed.noMoreTools)
    }

    /// How many sends the guard refused this launch (the canary self-test expects 0: layers 1 and 2 must hold first).
    @MainActor static var refusals = 0
    #if DEBUG
    /// The six words each text match was on (self-tests: tell a duplicate of a public entry from a leak).
    @MainActor static var debugMatchedWords: [String] = []
    #endif
}

enum CloudBoundaryError: LocalizedError, Equatable {
    case noConsent
    case privateContent(String)
    case privatePicture
    case privatePicturesNotChecked
    case privateFile
    case routeChanged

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
    struct Turn: Sendable, Equatable { var role: String; var content: String }   // "user" | "assistant"
    var provider: CloudBoundary.Provider = .anthropic
    var model: String
    var system: String
    var messages: [Turn]          // history + this turn, alternating, starting with "user"
    var maxTokens: Int
    /// The words the user typed for this turn (exempt from the title check: theirs to send).
    var typedQuestion: String?
    /// Earlier questions as the user typed them (their own words: not scanned for titles, so a private title the user
    /// once typed doesn't block the rest of the chat).
    var userTypedHistory: [String] = []
    /// The entries whose words are in this request (this turn's packet + replayed packets): "What it read".
    var readEntries: [CloudReadEntry]
    /// Vision — this turn's pictures (they ride on the last user message). Checked by `seal`.
    var pictures: [ModelPicture] = []
    /// Librarian rebuild step 5 — the search tool Claude gets for this turn (none on a Library turn).
    var tools: ClaudeToolSet = .none
    /// Step 6 — PDFs the user attached, sent whole as document blocks on the last user message. Checked by `seal`.
    var documents: [ModelDocument] = []

    /// Real roles, alternating, starting with a user turn (the Messages API refuses anything else): runs of the same
    /// role are joined, and a leading assistant turn is dropped.
    static func alternating(_ turns: [Turn]) -> [Turn] {
        var out: [Turn] = []
        for t in turns where !t.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if out.isEmpty && t.role != "user" { continue }
            if let last = out.last, last.role == t.role { out[out.count - 1].content += "\n\n" + t.content } else { out.append(t) }
        }
        return out
    }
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
    /// The step limit was reached: the tools stay declared (the history holds tool blocks) but `tool_choice` is none.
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
