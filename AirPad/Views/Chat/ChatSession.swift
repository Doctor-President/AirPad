import Foundation
import Observation

/// Passage-free FM instrument. A separate chat lane that threads
/// conversation history WITHOUT corpus retrieval, so Apple FM's small
/// real context window isn't crowded out by injected chunks. The
/// Librarian path (`LibrarianState` → passage selection → `ModelRouter`)
/// stays untouched; this state lives in parallel and only renders prior
/// turns as plain "User: …\nAssistant: …" lines into the user prompt.
@MainActor
@Observable
final class ChatSession {

    struct Message: Identifiable, Hashable, Codable {
        /// `.activity` is a tool-loop phase row (web search / fetch), NOT a chat turn —
        /// rendered as a collapsible activity strip and skipped when building the
        /// model's message array. A String raw enum stays decode-safe: legacy
        /// transcripts never carry `.activity`.
        enum Role: String, Codable { case user, assistant, activity }

        /// A cited source, `index` = its `[n]` in the numbered context. ONE type, TWO
        /// source kinds: corpus (a `nodeID` → tap navigates to the node) OR web (a
        /// `url` → tap opens the page). Exactly one is set per citation. Both optional
        /// so the synthesized Codable is back-compatible: a legacy corpus transcript
        /// decodes `nodeID` (present) + `url` (decodeIfPresent → nil).
        struct Citation: Codable, Hashable, Identifiable {
            let index: Int
            let nodeID: String?
            let url: String?
            let title: String
            let snippet: String
            var id: Int { index }

            /// Corpus source — navigates to a node.
            init(index: Int, nodeID: String, title: String, snippet: String) {
                self.index = index; self.nodeID = nodeID; self.url = nil
                self.title = title; self.snippet = snippet
            }
            /// Web source — opens a real (scraped) URL.
            init(index: Int, url: String, title: String, snippet: String) {
                self.index = index; self.nodeID = nil; self.url = url
                self.title = title; self.snippet = snippet
            }
        }

        /// Brief BN5 — what the Librarian actually READ to answer this turn, counted from the
        /// packet: entries read IN FULL vs entries merely SKIMMED (contributed passages/summaries).
        /// Rendered UNDER the answer as "Read 1 entry in full · skimmed 6" (READ turns) or
        /// "Skimmed 9 entries" (SURVEY turns), independent of `citations` (a turn can read an entry
        /// yet cite nothing inline). `partial` = the focus entry didn't fully fit the budget → its
        /// best passages were sent and the model was told so. Optional + synthesized Codable →
        /// legacy transcripts decode with `readReceipt == nil` (mirrors `citations`).
        struct ReadReceipt: Codable, Hashable {
            let readInFull: Int
            let skimmed: Int
            let partial: Bool
            /// Brief BS3 — the TITLES of the entries read in full, so the footer names them
            /// ("Read *Lab Report* in full · skimmed 9") instead of a bare count. Optional +
            /// synthesized Codable → legacy receipts decode with `readTitles == nil` (footer falls
            /// back to the count wording).
            var readTitles: [String]? = nil
            /// Brief BS3 — the model's friendly name for the PARTIAL line ("*Title* is too long for
            /// {model} to read at once — I used the most relevant parts"). Nil unless `partial`.
            var partialModel: String? = nil
        }

        let id: UUID
        let role: Role
        var text: String
        /// Grounded-Ask citations for an assistant turn. Nil for user turns,
        /// OPEN/partial answers, and plain chat. Optional → synthesized Codable
        /// uses decodeIfPresent, so legacy transcripts decode with `nil`
        /// (mirrors `Node.titleSource` / `isJournalEntry`).
        var citations: [Citation]?
        /// Brief BN5 — the read/skim receipt for this turn (see `ReadReceipt`). Nil for user turns,
        /// plain/General chat, and empty-library answers.
        var readReceipt: ReadReceipt?
        /// Tool-loop activity payload for a `.activity` row (icon, label, the query/url,
        /// and the tappable links returned). Nil for chat turns. Optional →
        /// decodeIfPresent keeps legacy transcripts decoding with `nil`.
        var activity: ToolActivity?
        /// ★ BUG 36 — an assistant turn that stopped EARLY: the stream dropped
        /// mid-answer (the app backgrounded and iOS/CF severed the connection)
        /// so this text is what arrived before the drop, kept rather than
        /// discarded. The bubble renders a calm "Continue" affordance instead of
        /// a red failure banner. `nil`/`false` = a complete turn. Optional +
        /// synthesized Codable → legacy transcripts decode with `isPartial ==
        /// nil` (mirrors `citations` / `activity`).
        var isPartial: Bool?
        /// ★ BUG 36 Pillar 2 — the client-generated id under which the HOST is holding the
        /// full answer for this dropped turn. Set only on a Host partial; lets foreground
        /// (or a cold-launch restore) re-attach via `/v1/chat/resume` and replace the
        /// partial with the authoritative full answer. Optional + Codable → survives an app
        /// kill (D3) and decodes nil on legacy transcripts.
        var requestID: String?
        /// CH Session 2 (T 2026-10-08) — a General answer with no web result behind it (no key, no search, or the
        /// search found nothing). The transcript shows `WebGrounding.generalKnowledgeNote` under it. App chrome,
        /// never model text (so it is not sent back as history). Optional → legacy transcripts decode nil.
        var generalKnowledge: Bool?
        /// live-23 (5b) — Apple Intelligence declined this turn (its refusal string, or a guardrail / refusal error).
        /// The bubble shows `AppleChat.declineLine` instead of the "general knowledge" label; the turn (and the
        /// question that drew it) is never sent back as history, and never titles the chat. Optional → legacy nil.
        var declined: Bool?
        /// T ruling (2026-10-09) — cache-friendly follow-ups. A Library USER turn keeps the exact packet (`modelText`)
        /// and system prompt it was SENT with, so the next request can replay them byte-for-byte and extend the
        /// previous prompt — Ollama then reuses the prefix from its cache (measured: a follow-up on the same 7k-token
        /// entry 21 s → 1.9 s). Nil on General / plain turns (their display text IS what was sent).
        var modelText: String?
        var systemPrompt: String?
        /// The user turn whose packet began this turn's THREAD (the fresh read it follows up). The next follow-up replays
        /// packets from here on, so its request extends this one byte-for-byte. Nil on turns that sent no packet.
        var threadStart: UUID?
        /// live-27 (4) — who wrote this answer (route, model, web / library). Nil on user turns and answers saved before
        /// live-27 (decode-tolerant: those show no caption); `ChatProvenance.appNotice` on an answer the app wrote.
        var provenance: ChatProvenance?
        /// live-27 (3) — the general-knowledge line is the DATED one ("From the model's training data — may be out of
        /// date."): a current-state request no web result backs. Nil on everything else (legacy decodes nil).
        var datedKnowledge: Bool?
        /// live-28 (1) — the answer stopped early: a cap (`AnswerCap`: its budget, the loop guard, the turn limit) or the
        /// user's Stop. It keeps what arrived; the transcript shows `AnswerCap.line(for:)` under it. Not a partial (no
        /// Continue, no resume). Nil on complete answers (legacy decodes nil).
        var stopped: AnswerCap.Stop?
        /// live-29 (B3) — the answer's search ran but no result supports it: the line is `searchUnconfirmedNote`, never
        /// the training-data one. Nil elsewhere (legacy decodes nil).
        var searchUnconfirmed: Bool?
        /// Vision (2026-12-18) — on an answer: the pictures the model was shown for it (entries' pictures and the one the
        /// user attached). On a user turn: the picture they attached. Nil everywhere else (legacy decodes nil).
        var pictures: [PictureNote]?
        /// Vision — a small JPEG of the attached picture (≤ 240 px), for the user's bubble. Nil when none.
        var attachedThumb: Data?
        /// Walk-away — what happened to this answer around leaving the app (asked again on return; Apple's model
        /// stopped when AirPad was left). Nil everywhere else (legacy decodes nil).
        var walkAwayNote: String?
        /// Walk fix g5 — an app-written line under this answer (the library-off notice when Claude answered). Nil elsewhere.
        var appNote: String?
        /// Librarian rebuild step 1 (option (b)) — told before the answer: what this turn changed about what's in play
        /// ("No longer reading *X* …", "Read *X* because your words matched it"). Nil on other answers.
        var scopeNote: String?
        /// How many pictures the entries this answer read in full hold ("Looked at 4 of 7 pictures"). Nil when none.
        var picturesAvailable: Int?
        /// Step 6 — on a user turn: the file attached to it ("Report.pdf · 12 pages · 340 KB"). Nil elsewhere.
        var attachedFile: String?
        /// Fix-up 1 (B1, review #1) — this question was sent with "Ask without them": a re-ask (↻, a walk-away pick-up)
        /// goes without the library too.
        var askedWithoutLibrary: Bool?
        /// Librarian rebuild step 5 (web map (c)) — the web results behind this answer (the cited first, at most
        /// `carriedSourceLimit`), so the next question can see them ("what about the second one?"). Nil when none.
        var webSources: [ToolLink]?
        /// ★ Amend 12-28e — the chat this message was asked or answered in, stamped when a turn adds it
        /// (`ChatBoundary.stamp`). Every request a chat assembles takes only its own (`ChatBoundary.own`); one stamped with
        /// another chat's id is refused and logged. Nil on messages saved before this build and on rows the app adds
        /// outside a turn: those belong to the chat whose file holds them (nothing else can be known of them).
        var chatID: UUID?

        init(id: UUID = UUID(), role: Role, text: String, citations: [Citation]? = nil, readReceipt: ReadReceipt? = nil, activity: ToolActivity? = nil, isPartial: Bool? = nil, requestID: String? = nil, generalKnowledge: Bool? = nil, declined: Bool? = nil, modelText: String? = nil, systemPrompt: String? = nil, threadStart: UUID? = nil) {
            self.declined = declined
            self.id = id
            self.role = role
            self.text = text
            self.citations = citations
            self.readReceipt = readReceipt
            self.activity = activity
            self.isPartial = isPartial
            self.requestID = requestID
            self.generalKnowledge = generalKnowledge
            self.modelText = modelText
            self.systemPrompt = systemPrompt
            self.threadStart = threadStart
        }

        /// Sweep 2b · step 5 fix-up (verifier finding 1) — an answer the APP writes on a Library turn (no model call): a
        /// 0/0 receipt ("No matching entries") and `ChatProvenance.appNotice`, whatever the router did last. The one way
        /// to build one, so the no-match line can never mistake it for a model's answer.
        static func appNotice(_ text: String) -> Message {
            var m = Message(role: .assistant, text: text, readReceipt: .init(readInFull: 0, skimmed: 0, partial: false))
            m.provenance = .appNotice
            return m
        }
    }

    /// One tool phase in the private-mode web-search loop, rendered as a collapsible
    /// activity row. Reads by icon + label (colourblind-safe); `links` render tappable.
    struct ToolActivity: Codable, Hashable {
        var icon: String          // SF Symbol
        var label: String         // "Searched the web" / "Fetched a page"
        var detail: String?       // the query or the url
        var links: [ToolLink]     // tappable {title, url, snippet}
        /// The search switch — who wrote a web search's words (the app's own search / the model's tool call); shown beside
        /// the words. Optional: a chat saved before it decodes with none (and shows nothing).
        var wordsBy: SearchWordsBy? = nil
        /// ★ Fix-up 3 · 1.10 — the search went with only the words the user typed in that message (the chat holds a Private
        /// entry: no rewrite, no carried subject, no model's words). The row says "Your words". Optional: older chats and
        /// older builds read none (an older build shows its `wordsBy` label).
        var asTyped: Bool? = nil
        /// Shown beside such a search's words (DRAFT wording, T's).
        static let asTypedLabel = "Your words"
    }

    /// Identity of the current chat. Survives encode/decode so a
    /// resumed conversation upserts onto its own record rather than
    /// creating duplicates. Reset to a fresh UUID on `reset()`.
    /// ★ Amend 12-28e — `liveID` is the chat on screen; `id` is that, except inside a running turn, where it is the chat the
    /// turn was asked in (`ChatTurnScope`, ChatBoundary.swift): a turn whose chat was left keeps writing to its own chat.
    var liveID: UUID = UUID()
    var id: UUID {
        get { turnChatID ?? liveID }
        set { liveID = newValue }
    }
    /// First-message wall-clock. Stable across resumes so the chats
    /// list (step 2) can group by day. Reset on `reset()`.
    var createdAt: Date = Date()

    /// Brief AH2 — the room this chat belongs to (display label: "Your library" /
    /// "Sample Library" / a collection name). Stamped by the Librarian when a chat
    /// starts/switches rooms; persisted into the `Chat` record and restored. A chat
    /// never changes room, so the carried candidate list (keyed to the chat id) can
    /// never cross rooms. `nil` = the generic chat lane (ChatView / Chats-list "New").
    var room: String? = nil

    /// Part C — no longer read or written by the Librarian (the pill's entry state is gone; what a chat holds is in the
    /// sidecar). Kept so a chat's saved value round-trips for older builds.
    /// Brief BN4 — the WORKING SET: node ids the Librarian has READ IN FULL in this conversation.
    /// They stay "open" for follow-ups: "analyze that document" / "tell me more" re-reads these same
    /// entries in full with NO fresh similarity search (LibrarianState.corpusCandidates), unless the
    /// question clearly moves on. Persisted with the chat (round-trips through `Chat.workingSet`) so a
    /// reloaded conversation keeps what was open. Written by LibrarianState each Librarian turn (the
    /// entries read that turn, empty on a survey). Reset on `reset()`.
    var workingSet: [String] = []

    /// Permanent transcript. Each completed turn appends one user message
    /// then one assistant message; `streamingText` is the in-flight tail
    /// that hasn't been committed yet.
    private var liveMessages: [Message] = []
    /// ★ Amend 12-28e — inside a turn whose chat is no longer on screen, its own chat's messages (the parked side); a new
    /// message a turn adds is stamped with the turn's chat id (`Message.chatID`).
    private(set) var messages: [Message] {
        get {
            guard let t = turnChatID, t != liveID else { return liveMessages }
            return parked?.chat == t ? parked!.messages : []   // fail closed: never another chat's messages
        }
        set {
            let v = ChatBoundary.stamp(newValue, old: messages, chat: turnChatID)
            guard let t = turnChatID, t != liveID else { liveMessages = v; return }
            if parked?.chat == t { parked!.messages = v } else { ChatBoundary.log("a turn's write for a chat neither open nor parked was dropped") }
        }
    }
    /// True while a response is streaming in. The view uses this to swap
    /// the send glyph for a streaming indicator and disable input.
    private var liveStreaming: Bool = false
    private(set) var isStreaming: Bool {
        get { inParkedTurn ? (parked?.isStreaming ?? false) : liveStreaming }
        set { if inParkedTurn { parked?.isStreaming = newValue } else { liveStreaming = newValue } }
    }
    /// live-28 (1) — why the in-flight answer is being stopped (a cap, or the user's Stop); nil while it runs freely.
    private(set) var stopRequest: AnswerCap.Stop?
    /// The task running the current turn when it was started with `startTurn` (the Ask bars), so Stop and the turn
    /// limit can cancel it even while the Mac is still reading the packet (no token has arrived to check against).
    private var liveTurnTask: Task<Void, Never>?
    private var turnTask: Task<Void, Never>? {
        get { inParkedTurn ? parked?.task : liveTurnTask }
        set { if inParkedTurn { parked?.task = newValue } else { liveTurnTask = newValue } }
    }
    /// The turn limit's timer (`AnswerCap.wallClockSeconds`).
    private var turnWatchdog: Task<Void, Never>?
    /// The loop guard for a search turn's answer (its deltas arrive on a `@Sendable` callback, so it lives here).
    private var toolRunaway = RunawayGuard()

    /// Run a turn the user can Stop. The Ask bars send through this. False when it wasn't started (`canStartTurn`).
    @discardableResult func startTurn(_ work: @escaping @MainActor () async -> Void) -> Bool {
        // ★ Amend 12-28e — the turn is bound to the chat it was asked in (`bound`): if that chat is left while it runs, it
        // goes on writing to its own chat, never to the one opened.
        // The chat is taken NOW (the question was asked here), so a chat opened before the task starts can't take it.
        let chat = liveID
        let nested = turnChatID != nil
        // ★ Review s69d — no waiting: while a turn of one chat runs (parked or on screen) no other chat starts one, and a
        // chat starts one turn at a time (a held-answer resume of this same chat may run beside it). The buttons are off
        // then (`isTurnBusy`); this is the backstop: the turn isn't started, nothing is taken or sent.
        guard nested || canStartTurn(chat) else { refusedStart(chat); return false }
        // Walk-away rule 1 — background time from the turn's FIRST moment: a turn still reading the library or searching
        // when the user leaves keeps running, so its request forms and is handed over (round 2, run 2: the app froze in
        // the first step and nothing was handed over). Given back when the turn's work returns (or iOS ends it).
        let prep = WalkAway.holdForTurn()
        if !nested { runningTurnChat = chat; runningTurnDepth += 1; runningMainTurn = true }
        turnTask = Task { await self.bound(chat: chat, claimed: !nested) { await work() }; WalkAway.release(prep) }
        return true
    }

    /// Librarian rebuild step 4 — the plan card waiting for the user (nil when none). The transcript shows it in the
    /// answer's place; nothing has been sent while it shows, and the turn clock doesn't run.
    private(set) var pendingPlan: PlanCard?
    @ObservationIgnored private var planContinuation: CheckedContinuation<PlanCard.Choice, Never>?
    /// What the last card offered and what was chosen (the self-tests and the recorder read it).
    @ObservationIgnored private(set) var lastPlan: (card: PlanCard, choice: PlanCard.Choice)?

    /// Show `card` and wait for Send / Read them all / Cancel. A Stop (or the turn ending) while it waits = Cancel.
    private func awaitPlan(_ card: PlanCard) async -> PlanCard.Choice {
        if let auto = PlanCard.autoChoice { lastPlan = (card, auto); return auto }
        // ★ Amend 12-28e — a turn whose chat was left never shows its card in the chat on screen: nothing is sent.
        if inParkedTurn { ChatBoundary.log("a card for a chat that was left: cancelled, nothing sent"); lastPlan = (card, .cancel); return .cancel }
        let choice: PlanCard.Choice = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                planContinuation = c
                pendingPlan = card
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answerPlan(.cancel) }
        }
        lastPlan = (card, choice)
        return choice
    }

    /// The card's buttons.
    func answerPlan(_ choice: PlanCard.Choice) {
        guard let c = planContinuation else { return }
        planContinuation = nil
        pendingPlan = nil
        c.resume(returning: choice)
    }

    /// ★ Fix-up 3 (item 2.1; T's ruling 12-29 ~23:29; notice fix) — a Claude question that would leave messages out because of
    /// a Private entry whose notice he hasn't ANSWERED is not sent: the turn ends at once without reading or sending anything
    /// (so it doesn't hold the one-answer-at-a-time slot: another chat can still start), and the question is held here.
    /// The choice card above the composer (`PrivateNoticeCard`, drawn whenever a question is held) offers Keep going and
    /// Un-mark the entry, which send it as a new Ask; Start a new chat, or leaving the chat, gives it back to the field.
    /// (Before: the turn waited inside itself until the bar's notice had been on screen — `onAppear`, which a faded,
    /// mounted transcript fires too — and held the slot while it waited.)
    enum NoticeChoice: Equatable { case keepGoing, unmarked, cancel }
    private(set) var heldForNotice: (question: String, entries: [String])?
    var questionWaitsForNotice: Bool { heldForNotice != nil }
    /// `resend` returns whether the question was taken (false: refused, e.g. a turn runs meanwhile).
    @ObservationIgnored private var noticeResend: ((String) -> Bool)?
    @ObservationIgnored private var noticeGiveBack: ((String) -> Void)?
    /// ★ Review fix (fx3 #3) — ↻ and "Read it in full" take the question and its answer out before re-sending it. When the
    /// re-send is then held for the notice, what they took out is kept with the hold, and a give-back (Start a new chat,
    /// leaving the chat) puts the exchange back as it was instead (nothing was sent; the old answer stays).
    struct ReaskRemoved { var question: String; var removed: [Message]; var before: Set<UUID> }
    @ObservationIgnored private(set) var reaskRemoved: ReaskRemoved?
    @ObservationIgnored private var heldRestore: ReaskRemoved?
    /// The re-asked question went past the notice (or was not held): what the re-ask took out stays out.
    func clearReaskRemoved() { reaskRemoved = nil }
    /// ★ Review fix R2-4 — the chat was left before the re-ask got to the notice (nothing sent): what it took out goes back
    /// into its own chat (called in the turn's scope, so `messages` are that chat's), as a give-back does.
    func restoreReaskRemoved() {
        defer { reaskRemoved = nil }
        #if DEBUG
        if Self.debugFx3Review2Old { return }
        #endif
        guard let r = reaskRemoved, !messages.contains(where: { !r.before.contains($0.id) }) else { return }
        messages.append(contentsOf: r.removed)
        // Round 3 (E) — the answer put back is not a new one: the chat's row doesn't say "New answer" for it.
        #if DEBUG
        let marks = !Self.debugFx3Review3Old
        #else
        let marks = true
        #endif
        if marks, let p = parked, p.chat == id, let back = r.removed.last(where: { $0.role == .assistant })?.id { parked?.lastAnswerAtPark = back }
        WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · the re-ask's chat was left before the notice: its answer stays")
    }
    /// ★ Review fix R2-3 — the chat's own sweep, run on a restored exchange before it is saved (it was out of the chat while
    /// the question waited, so a Private mark made then didn't cut it). Set with the hold.
    @ObservationIgnored private var noticeSweep: (() -> Void)?
    /// ★ Review fix R2-5 — ↻'s "without the library" choice (`pendingWithoutLibrary`) goes with the held question: it is the
    /// re-send's, and a give-back drops it (before: it stayed set, and the next question went without the library).
    @ObservationIgnored private var heldWithoutLibrary = false
    private func noteReaskRemoving(_ range: PartialRangeFrom<Int>) {
        let start = range.lowerBound
        reaskRemoved = ReaskRemoved(question: messages[start].text, removed: Array(messages[range]), before: Set(messages[..<start].map(\.id)))
    }
    func holdForNotice(_ question: String, entries: [String], resend: @escaping (String) -> Bool, giveBack: @escaping (String) -> Void,
                       sweep: (() -> Void)? = nil) {
        if let old = heldForNotice?.question, old != question { noticeGiveBack?(old) }
        heldForNotice = (question, entries)
        noticeResend = resend
        noticeGiveBack = giveBack
        noticeSweep = sweep
        #if DEBUG
        let takesChoice = !Self.debugFx3Review2Old
        #else
        let takesChoice = true
        #endif
        if takesChoice { heldWithoutLibrary = takePendingWithoutLibrary() }
        let trim = { (t: String) in t.trimmingCharacters(in: .whitespacesAndNewlines) }
        heldRestore = reaskRemoved.flatMap { trim($0.question) == trim(question) ? $0 : nil }
        reaskRemoved = nil
        WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · a question waits for the choice (\(entries.map { String($0.prefix(8)) }.joined(separator: ",")))")
    }
    func answerPrivateNotice(_ choice: NoticeChoice) {
        guard let held = heldForNotice else { return }
        let resend = noticeResend, giveBack = noticeGiveBack, restore = heldRestore, sweep = noticeSweep
        let withoutLibrary = heldWithoutLibrary
        noticeSweep = nil; heldWithoutLibrary = false
        #if DEBUG
        if Self.debugFx3ReviewOld {   // the control: the code before review fix fx3 #3/#4
            heldForNotice = nil; noticeResend = nil; noticeGiveBack = nil; heldRestore = nil
            if choice == .cancel { giveBack?(held.question) } else { _ = resend?(held.question) }
            return
        }
        #endif
        if choice != .cancel {
            // ★ Review fix (fx3 #4) — the hold is let go only once the re-send is taken. Refused (a turn runs meanwhile): the
            // question stays held, its card stays, and Keep going can be tapped again once that turn ends.
            reaskRemoved = restore   // a re-send held again keeps what the re-ask took out
            heldForNotice = nil; noticeResend = nil; noticeGiveBack = nil; heldRestore = nil
            pendingWithoutLibrary = withoutLibrary   // R2-5 — the re-send keeps ↻'s choice
            guard resend?(held.question) == true else {
                heldForNotice = held; noticeResend = resend; noticeGiveBack = giveBack; heldRestore = restore; reaskRemoved = nil
                noticeSweep = sweep; heldWithoutLibrary = withoutLibrary; pendingWithoutLibrary = false
                WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · the waiting question could not go yet (a turn runs): still held")
                return
            }
            WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · the waiting question goes (\(choice == .keepGoing ? "keep going" : "un-marked"))")
            return
        }
        heldForNotice = nil; noticeResend = nil; noticeGiveBack = nil; heldRestore = nil
        // A re-ask's exchange comes back as it was when nothing has been added to the chat since (a sweep may have cut).
        if let r = restore, !messages.contains(where: { !r.before.contains($0.id) }) {
            messages.append(contentsOf: r.removed)
            WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · the waiting re-ask was not sent: its answer stays")
            #if DEBUG
            if Self.debugFx3Review2Old { return }
            #endif
            sweep?()   // R2-3 — cut like the rest of the chat before it is saved (callers flush next)
            return
        }
        WalkAway.log("private notice: chat \(id.uuidString.prefix(8)) · the waiting question went back to the field")
        giveBack?(held.question)
    }

    /// The Ask bar's Stop while an answer streams: keep what arrived, mark it stopped, end the turn.
    func stopAnswer() {
        // ★ Fix-up 3 (9) — also while the question still reads the library (↻ / Retry / Ask): the turn's task is cancelled.
        guard isStreaming || pendingUser != nil else { return }
        walkAwayEndWhy = walkAwayEndWhy ?? "you pressed Stop"
        stop(.user)
    }
    /// Walk-away — why the current turn ended (the first cause wins; the turn's log line reads it).
    @ObservationIgnored var walkAwayEndWhy: String?

    private func stop(_ reason: AnswerCap.Stop) {
        if stopRequest == nil { stopRequest = reason }
        turnTask?.cancel()
    }

    /// Arm the turn limit for a new turn (and clear any stop left from the last one).
    private func armTurnLimit() {
        // ★ Fix-up 3 (9) — a stop asked before the stream (Stop or the turn limit during the library read) is kept: the send
        // then sends nothing and keeps the question with the stop's line (`bound` clears the last turn's stop at its start).
        if !Task.isCancelled || Self.debugFx3OldValue { stopRequest = nil }
        streamClockArmed = true   // ★ fix-up 3 (9) — the stream's own limit takes over from the turn's (`turnClock`)
        turnWatchdog?.cancel()
        let limit = AnswerCap.wallClockSeconds
        walkAwayEndWhy = nil
        // Walk-away rule 3 — the limit counts the time the app actually RAN. `Task.sleep` sleeps on the continuous clock,
        // which kept counting while the app was suspended, so an answer frozen by a locked phone read "ran too long" the
        // instant the user came back (T, 12-20). Ticks of 1 s; a gap (a suspension) counts as at most 2 s.
        turnWatchdog = Task { [weak self] in
            var ran: Double = 0
            var last = ContinuousClock.now
            while ran < limit {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                let now = ContinuousClock.now
                let d = now - last
                last = now
                ran += min(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18, 2)
            }
            guard let self, self.isStreaming else { return }
            self.walkAwayEndWhy = self.walkAwayEndWhy ?? "the turn limit (\(Int(limit)) s of running time)"
            self.stop(.tooLong)
        }
    }

    /// The turn clock again after the plan card (it doesn't count the time the card waited). Keeps any stop already asked.
    private func rearmTurnLimit() {
        guard stopRequest == nil, !Task.isCancelled else { return }
        armTurnLimit()
    }

    /// Librarian rebuild step 4 — the last Claude turn's estimate (the self-tests compare it with the exact usage).
    @ObservationIgnored private(set) var lastEstimate: CostEstimate?

    private func endTurnLimit() {
        turnWatchdog?.cancel(); turnWatchdog = nil
        turnTask = nil
        streamClockArmed = false
    }

    /// ★ BUG 36 Pillar 2 — true while auto-re-attaching to a HELD Host result on
    /// foreground (fetching the full answer to replace a dropped partial). Distinct
    /// from `isStreaming` (a new turn): the view shows a quiet "Resuming…" state on the
    /// partial bubble and disables input, without mounting a fresh streaming tail.
    private var liveResuming: Bool = false
    private(set) var isResuming: Bool {
        get { inParkedTurn ? (parked?.isResuming ?? false) : liveResuming }
        set { if inParkedTurn { parked?.isResuming = newValue } else { liveResuming = newValue } }
    }
    /// In-flight assistant delta. Drained into a new `.assistant` message
    /// at stream end and reset to "".
    /// ★ Review s69b (finding 4) — inside a turn whose chat was left, its own text (`ChatTurnSide.streamingText`): the
    /// chat opened meanwhile has its own (zeroed by load / reset), and the parked turn's save reads the parked one.
    private var liveStreamingText: String = ""
    private(set) var streamingText: String {
        get { inParkedTurn ? (parked?.streamingText ?? "") : liveStreamingText }
        set { if inParkedTurn { parked?.streamingText = newValue } else { liveStreamingText = newValue } }
    }
    /// The reasoning-model thought process of the LATEST turn — streamed live (rendered by the
    /// Thought-process block) and NEVER persisted; ephemeral by design. Reset at each stream start.
    /// ★ Review s69c (finding 3) — turn-scoped like `streamingText`: inside a turn whose chat was left, its own
    /// (`ChatTurnSide.streamingThinking`); the chat opened has its own (zeroed by load / reset), so a parked turn's
    /// reasoning never shows as the Thought-process panel under another chat's answer.
    private var liveStreamingThinking: String = ""
    private(set) var streamingThinking: String {
        get { inParkedTurn ? (parked?.streamingThinking ?? "") : liveStreamingThinking }
        set { if inParkedTurn { parked?.streamingThinking = newValue } else { liveStreamingThinking = newValue } }
    }
    /// Set once per turn after `appendAnswerDelta` has split a leaked chain-of-thought off the answer
    /// channel, so the answer can safely mention the word again. Reset at each stream/step start.
    private var didSplitLeakedThinking = false

    /// Append an ANSWER-channel delta, live-routing a leaked chain-of-thought into the Thought-process
    /// block instead of the answer body. Models that ignore `think:false` (deepseek-r1, qwen3:4b) dump
    /// their reasoning onto the answer channel terminated by a stray `</think>`; everything up to + that
    /// first close is reasoning → `streamingThinking` (collapsed UI), the rest is the real answer. Clean
    /// models never emit `</think>`, so this is a no-op for them. Idempotent per turn.
    ///
    /// Brief CH ruling 8 — the answer is shown THROUGH this turn's `CitationNumberer`: `streamingText` is its
    /// display text (citation numbers final at first appearance, invalid markers never shown), while
    /// `rawAnswer` keeps the model's own stream.
    @MainActor
    private func appendAnswerDelta(_ t: String) {
        rawAnswer += t
        if !didSplitLeakedThinking, let r = rawAnswer.range(of: "</think>") {
            let reasoning = String(rawAnswer[..<r.upperBound])
                .replacingOccurrences(of: "<think>", with: "")
                .replacingOccurrences(of: "</think>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !reasoning.isEmpty { streamingThinking += reasoning }
            rawAnswer = String(rawAnswer[r.upperBound...])
            didSplitLeakedThinking = true
            numberer = CitationNumberer(candidates: numbererCandidates, keepUnplaced: numbererKeepsUnplaced)
            if answerFilter != nil { answerFilter = WebAnswerFilter(allowed: filterAllowed) }
            numberer.feed(filtered(rawAnswer))
        } else {
            numberer.feed(filtered(t))
        }
        streamingText = numberer.displayText
        if prefillNotice != nil, !streamingText.isEmpty { prefillNotice = nil }   // BW5 — the first shown token replaces the status line
    }

    /// CH (T device 2026-10-09) — the live status line WHILE a tool runs ("Searching the web…", "Reading en.wikipedia.org…"),
    /// shown in the answer slot instead of the bare "Thinking…" until the result's card appears.
    nonisolated static func toolStatus(_ name: String, _ arguments: [String: Any]) -> String? {
        switch name {
        case AgentTools.webSearch: return "Searching the web…"
        case AgentTools.fetchURL:
            guard let u = arguments["url"] as? String, var host = URL(string: u)?.host?.lowercased(), !host.isEmpty else { return "Reading the page…" }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return "Reading \(host)…"
        default: return nil
        }
    }

    /// CH Session 2 — General answers stream through `WebAnswerFilter` BEFORE the numberer (URLs no tool returned
    /// and the model's own source list never show); nil on Library turns (their packet decides what may be cited).
    @ObservationIgnored private var answerFilter: WebAnswerFilter?
    @ObservationIgnored private var filterAllowed: [String] = []
    private func filtered(_ t: String) -> String {
        guard answerFilter != nil else { return t }
        return answerFilter!.feed(t)
    }
    /// Release what the filter still holds and settle the numberer (stream end).
    private func settleAnswer() {
        if answerFilter != nil { numberer.feed(answerFilter!.finish()) }
        numberer.settleAll()
    }

    /// Brief CH ruling 8 — start a fresh answer stream numbered against `candidates` (the turn's packet
    /// citations, or the web results found so far). Every stream start goes through here.
    @MainActor
    private func beginAnswerStream(candidates: [Message.Citation]?, keepUnplaced: Bool = false) {
        streamingText = ""
        rawAnswer = ""
        numbererCandidates = candidates
        numbererKeepsUnplaced = keepUnplaced
        numberer = CitationNumberer(candidates: candidates, keepUnplaced: keepUnplaced)
        if answerFilter != nil { answerFilter = WebAnswerFilter(allowed: filterAllowed) }
    }
    @ObservationIgnored private var rawAnswer = ""
    @ObservationIgnored private var numbererCandidates: [Message.Citation]?
    /// s68 — a Claude turn keeps a mark it can't place as a plain mark (`CitationNumberer.keepUnplaced`).
    @ObservationIgnored private var numbererKeepsUnplaced = false
    @ObservationIgnored private var numberer = CitationNumberer(candidates: nil)
    /// Per-chat Thinking toggle, OFF by default. The picker sheet's toggle sets it; send() passes
    /// it to the Host — the only path that honors `think`.
    var thinkEnabled: Bool = false
    /// Brief BW5 — a human line shown in the answer slot WHILE the model prefills, before the first
    /// token: "Reading *Lab Report*…" (READ) / "Skimming your library…" (survey). Set per
    /// turn by `LibrarianState.groundedSend`; cleared the moment the first answer token streams and on
    /// turn end. Nil → the plain thinking shimmer (private/general chat). No spinner-only silence on a
    /// slow first read.
    var prefillNotice: String? = nil
    /// T ruling (2026-10-09) — set by the Librarian on a FIRST read (chars sent): the time to the first token becomes a
    /// prefill-speed sample for the "~N s" estimate. Consumed by the next `send`.
    @ObservationIgnored var prefillSampleChars: Int? = nil
    /// Sweep 2b · 1c — the turn streaming now is a Library no-match turn (a 0/0 receipt, no packet): the streaming tail
    /// shows `ChatTranscript.noMatchLine` above the answer so it doesn't pop in at commit. Ephemeral; set by `send`.
    private(set) var streamingNoMatch = false
    /// Librarian rebuild step 1 — the turn's scope note, shown above the answer while it streams (saved on it after).
    private(set) var streamingScopeNote: String? = nil
    /// The question just asked, shown as its bubble (`TranscriptItem.pending`) until the turn adds the real message.
    /// Sweep 1 · 1.2 (T: "the question disappeared for a while"): a Library turn reads the library BEFORE `send` adds
    /// the question, so after Return the field was empty and the question nowhere for 1.5–2.5 s (Mac, 284 entries,
    /// measured with real keys). Set by the Ask bars (`showPendingQuestion`); every place that adds the user message
    /// clears it in the same step, so the bubble never shows twice; `endPendingQuestion` covers a turn that adds nothing.
    private var livePendingUser: String? = nil
    private(set) var pendingUser: String? {
        get { inParkedTurn ? parked?.pendingUser : livePendingUser }
        set { if inParkedTurn { parked?.pendingUser = newValue } else { livePendingUser = newValue } }
    }

    /// The Ask bars: show `text` as the question's bubble now (nothing while an answer streams or another question reads).
    func showPendingQuestion(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isStreaming, pendingUser == nil else { return }
        pendingUser = q
    }

    /// The turn that asked `text` is over: its question, if it never added it (an empty or refused send), doesn't stay on
    /// screen. Only its own — never a question asked after it (sweep 1 review).
    func endPendingQuestion(_ text: String) {
        if let p = pendingUser, p == text.trimmingCharacters(in: .whitespacesAndNewlines) { pendingUser = nil }
    }

    /// A turn is under way: an answer streams, or a question is still reading the library (`pendingUser`). The Ask bars
    /// don't take another question then (sweep 1 review: a second Return during the read replaced the first's bubble and
    /// was then dropped by `send`'s streaming guard).
    /// ★ Review s69d — and while another chat's turn runs (`answeringElsewhere`): no turn starts here until it ends.
    /// ★ Review s69e (finding 1) — exactly what the backstop refuses (`canStartTurnNow`), so a control is never on while
    /// its turn would be refused (a "Load and ask" still loading, a bound turn with nothing streaming yet).
    var isTurnBusy: Bool {
        #if DEBUG
        if Self.debugS69eOld { return isOwnTurnBusy || answeringElsewhere != nil }   // the control: c56b07ab's guard
        #endif
        return !canStartTurnNow()
    }
    /// ★ Review s69e (finding 1) — THE "a turn can start here now" every control reads (the Ask send, the Sample's tap, the
    /// offers, ↻ / Retry / Continue, "Ask again now", the pick-up): the same state `startTurn` / `bound` check
    /// (`canStartTurn`), for the chat the next turn would start in, and no turn of this chat under way. `newChat`: the next
    /// Ask opens a fresh chat (the launcher's `startNew()`), so any turn still running — this chat's too, a held-answer
    /// resume included — means it can't start.
    func canStartTurnNow(newChat: Bool = false) -> Bool {
        if newChat { return !runningMainTurn && runningTurnChat == nil && parked == nil }
        return !isOwnTurnBusy && canStartTurn(id)
    }
    /// A turn of this chat is under way (an answer streams, or its question still reads the library).
    var isOwnTurnBusy: Bool { isStreaming || pendingUser != nil }
    /// ★ Review s69d — the chat whose turn runs while this one is open (it was left while its answer was written; or, from
    /// the launcher, see `stillAnsweringLine`): nil when none, or when the running turn is this chat's.
    var answeringElsewhere: UUID? { runningTurnChat.flatMap { $0 == id ? nil : $0 } }
    /// ★ Review s69d — the composer's line while another chat's turn runs (nil otherwise). `nextChat`: the next Ask starts
    /// a new chat (the launcher), so this chat's own running turn counts as another chat's.
    func stillAnsweringLine(nextChat: Bool = false) -> String? {
        guard let other = answeringElsewhere ?? (nextChat && !messages.isEmpty ? runningTurnChat : nil) else { return nil }
        return Self.stillAnsweringText(title: store?.chats.first { $0.id == other }?.title)
    }
    /// DRAFT wording (T's).
    nonisolated static func stillAnsweringText(title: String?) -> String {
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "Still answering in \(t.isEmpty ? "another chat" : "\u{201C}\(t)\u{201D}"). You can ask here when it's done."
    }
    /// Non-message failure state for the most recent send. Endpoint /
    /// network / model-discovery errors set this INSTEAD of being appended
    /// to `messages`, so the transcript never carries raw error strings.
    /// Rendered as a transient inline banner (with retry), not an assistant
    /// turn. Cleared when a new send starts, on `reset()`, and on
    /// `clearError()` / `retryLastUserTurn()`.
    private var liveLastError: String? = nil
    private(set) var lastError: String? {
        get { inParkedTurn ? parked?.lastError : liveLastError }
        set { if inParkedTurn { parked?.lastError = newValue } else { liveLastError = newValue } }
    }

    /// Persistence seam. Wired once by AppRouter after both this session
    /// and the store exist. Weak so AppRouter remains the sole owner —
    /// no retain cycle between the singleton router and its child state.
    @ObservationIgnored
    weak var store: ChatStore?

    /// Cross-launch restore guard. Flipped to `true` on the first
    /// restore attempt OR on `reset()` so a fresh chat is never
    /// clobbered by a stale most-recent record.
    @ObservationIgnored
    private var didRestore: Bool = false

    /// Persisted id (uuidString) of the ACTIVE, unended chat. Set whenever a
    /// non-empty session is flushed (each turn + scene-background); CLEARED by
    /// `reset()` — which Save / Delete / New all route through. A cold launch
    /// resumes ONLY this chat, so a chat the user explicitly ended stays in the
    /// Chats list without coming back as a live active-chat pill. nil ⇒ no
    /// active chat ⇒ launch starts fresh. (Was: resume `mostRecent()`
    /// unconditionally, which resurrected a just-saved chat on relaunch.)
    private static let activeChatIDKey = "librarian.activeChatID"
    private static var persistedActiveChatID: String? {
        get { UserDefaults.standard.string(forKey: activeChatIDKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: activeChatIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: activeChatIDKey)
            }
        }
    }

    /// One-shot FM title generation guard. Flipped to `true` the moment
    /// a title gen is dispatched (so a fast second turn doesn't double-
    /// fire) OR when an already-titled chat is loaded (don't overwrite
    /// titles the user has already seen). Reset to `false` in
    /// `reset()` / `startNew()`.
    @ObservationIgnored
    private var liveDidGenerateTitle: Bool = false
    private var didGenerateTitle: Bool {
        get { inParkedTurn ? (parked?.didGenerateTitle ?? true) : liveDidGenerateTitle }
        set { if inParkedTurn { parked?.didGenerateTitle = newValue } else { liveDidGenerateTitle = newValue } }
    }

    /// Brief BY — suppress the background title-generation chat. Default OFF (normal chats title
    /// themselves). The residency GAUNTLET sets it on its throwaway sessions: title-gen fires a small
    /// async chat AFTER the answer, which would RELOAD the model right after a test eject and defeat
    /// the cold-state setup.
    @ObservationIgnored
    var suppressTitleGeneration: Bool = false

    /// ★ BUG 36 — stable identity for the assistant turn currently streaming.
    /// The incrementally-persisted partial (`flush()` during the stream), the
    /// partial committed if the stream drops, and any later continuation all
    /// carry THIS id, so they upsert onto one turn rather than duplicating.
    /// Re-minted at the start of every streamed turn.
    @ObservationIgnored
    private var streamingMessageID = UUID()

    /// ★ BUG 36 Pillar 2 — the requestID of the turn currently streaming over the Host
    /// path (nil for FM/Ollama or when no turn is in flight). `flush()` tags the persisted
    /// in-flight partial with it, so an app KILL mid-stream restores a partial that still
    /// knows how to resume (D3). Cleared at turn end.
    @ObservationIgnored
    private var currentRequestID: String?

    /// Coalesce incremental partial persistence to ~this many newly-streamed
    /// characters (BUG 36) — durable-as-it-arrives without a per-token disk
    /// write. The `.background` flush (ChatView) captures whatever remains the
    /// instant the app leaves the foreground, which is the measured drop
    /// trigger; this threshold only adds crash/kill safety between backgroundings.
    private static let partialPersistThreshold = 240

    /// live-27 (4) — the provenance of the answer being committed, from whichever path wrote it (nil if none said).
    static func answerProvenance(web: Bool, library: Bool) -> ChatProvenance? {
        guard let s = ModelRouter.lastAnswerSource else { return nil }
        return ChatProvenance(route: s.route, model: s.model, name: ChatProvenance.displayName(route: s.route, model: s.model),
                              web: web ? true : nil, library: library ? true : nil)
    }

    static let systemPrompt = """
    You are a thoughtful conversational assistant. The user is thinking out loud \
    and will ask follow-up questions that depend on earlier turns — always take \
    the full conversation into account. Be specific and concise; avoid generic \
    filler.

    The user's questions may contain false or leading premises. Before agreeing \
    with a claim embedded in a question, evaluate whether it's actually true. If \
    the premise is shaky, oversimplified, or wrong, say so directly before \
    answering — do not affirm a framing just because the user stated it \
    confidently. It is more helpful to correct a wrong assumption than to be \
    agreeable.
    """

    /// Send a user message. Renders prior turns + the new prompt through
    /// `ModelRouter.generateStreaming` and streams the response into
    /// `streamingText`, then commits.
    func send(_ raw: String, pictures: [ModelPicture] = []) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await send(displayText: trimmed, modelText: trimmed, systemPrompt: Self.systemPrompt, pictures: pictures)
    }

    /// Streams a caller-composed turn. `displayText` is the transcript bubble;
    /// `modelText` is the current-turn text handed to the model (woven with prior
    /// turns by `buildPrompt`); `systemPrompt` steers it. ChatSession stays a dumb
    /// lane — it appends the bubble, streams, and persists; it does NOT retrieve
    /// or build the grounded prompt (LibrarianState owns that — step 3/Ask hybrid).
    /// `generalKnowledge` (CH Session 2) — a General turn with no web search behind it: its answer streams through
    /// `WebAnswerFilter` (no tool ran, so only a URL the user typed may appear) and, when the question is FACTUAL
    /// (T ruling 2026-10-09), carries the app's general-knowledge line.
    func send(displayText: String, modelText: String, systemPrompt: String, citations: [Message.Citation]? = nil, alwaysCiteIndices: Set<Int> = [], readReceipt: Message.ReadReceipt? = nil, generalKnowledge: Bool = false, replayFrom: UUID? = nil, absenceGuard: AbsenceGuard? = nil, webResults: Int? = nil, searchActivity: ToolActivity? = nil, webPassages: String? = nil, packetReads: [CloudReadEntry]? = nil, pictures: [ModelPicture] = [], picturesAvailable: Int? = nil, scopeNote: String? = nil, planContext: PlanContext? = nil, documents: [ModelDocument] = [], attachedFile: String? = nil,
              cardOnlyOverLine: Bool = false, withoutLibraryPrompt: String? = nil, carry: Bool = false) async {
        guard !displayText.isEmpty, !isStreaming else { return }
        // Fix-up 1 (B1) — "Ask without them" chosen on the card: this turn went with the chat so far and nothing from the
        // library (no receipt, no entry chips, no library pictures on the answer).
        var withoutLibrary = false
        var sentPictures = pictures
        streamingScopeNote = scopeNote

        // New attempt clears any prior transient failure banner.
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        #if DEBUG
        // live-32 — a General turn with no app search (an app-routed one began its trace row already).
        if generalKnowledge && webResults == nil { WebTrace.shared.beginTurn(displayText); WebTrace.shared.note("plan", ["prefetch": "none", "path": "plain"]) }
        #endif
        // live-29 (B5) — `webResults` (non-nil) = an app-routed web search ran for this General turn (Apple Intelligence +
        // web), with that many results in `modelText`. Its packet isn't a Library packet (never replayed as history).
        let packetTurn = modelText != displayText && webResults == nil
        let userID = UUID()
        var userTurn = Message(id: userID, role: .user, text: displayText, modelText: packetTurn ? modelText : nil,
                               systemPrompt: packetTurn ? systemPrompt : nil, threadStart: packetTurn ? (replayFrom ?? userID) : nil)
        // Vision — the attached picture shows in the user's bubble (a small copy; the full picture isn't kept).
        if let attached = pictures.first(where: { $0.origin == .attached }) {
            userTurn.pictures = [PictureNote(attached)]
            userTurn.attachedThumb = PictureKit.thumbnail(attached, maxEdge: 240)
        }
        userTurn.attachedFile = attachedFile   // step 6 — the file attached to this question, by name
        messages.append(userTurn)
        // Cloud keys first cut — every Library question (any route) notes which entries its packet carried, on this device,
        // so a later Claude turn can leave out an exchange that read an entry that is private by then.
        // ★ Review s67 5 — every other route: this request has in front of the model what it read and everything the earlier
        // exchanges had (their words and packets ride in its history), conservatively all of them.
        do {
            let earlier = messages.filter { $0.role == .user && $0.id != userID }.map(\.id)
            var ids = ChatReading.shared.inFront(chat: id, carrying: earlier, order: earlier)
            for q in earlier { ids.formUnion(CloudLedger.shared.packet(q) ?? []) }
            ids.formUnion((packetReads ?? []).map(\.nodeID))
            ids.formUnion((citations ?? []).compactMap(\.nodeID))
            ChatReading.shared.noteInFront(chat: id, question: userID, ids: ids)
        }
        if packetTurn, let packetReads {
            CloudLedger.shared.notePacket(userID, nodeIDs: packetReads.map(\.nodeID))
            // Part C — what a small model's library question read goes in the sidecar too, so "what the chat holds" is one
            // derivation on every route (and continues on another device).
            let whole = Set(planContext?.fullReadIDs ?? []), now = Date().timeIntervalSince1970
            ChatReading.shared.noteReads(chat: id, question: userID, reads: packetReads.map { r in
                .init(id: r.nodeID, whole: whole.contains(r.nodeID), n: citations?.first { $0.nodeID == r.nodeID }?.index, at: now)
            })
        }
        // live-30 (A1) — an app-routed search shows the same "Searched the web" row the Host path's tool call does.
        if let searchActivity { messages.append(Message(role: .activity, text: searchActivity.label, activity: searchActivity)) }
        pendingUser = nil
        streamingNoMatch = !packetTurn && webResults == nil && readReceipt.map { $0.readInFull == 0 && $0.skimmed == 0 } == true
        isStreaming = true
        filterAllowed = WebGrounding.urls(in: displayText) + (webResults != nil ? (citations ?? []).compactMap(\.url) : [])
        answerFilter = generalKnowledge ? WebAnswerFilter(allowed: filterAllowed) : nil
        beginAnswerStream(candidates: citations ?? [])

        streamingMessageID = UUID()
        ModelRouter.lastAnswerSource = nil   // live-27 (4) — set by the path that writes this answer
        // ★ BUG 36 Pillar 2 — a HOST turn gets a client-generated requestID (D1) so a
        // mid-stream drop can be RESUMED (the Host holds the full answer). Only the host
        // path uses it; FM/Ollama ignore it. `currentRequestID` lets flush() tag a partial
        // that survives an app KILL (D3), so a cold-launch restore can still re-attach.
        let route = ModelRouter.active
        // Cloud keys first cut — Claude answers this turn (chosen, key saved, consent given). Its request is sealed by
        // `CloudBoundary` and sent by `AnthropicClient`; nothing below sends untyped text to the cloud.
        let cloudModel: String? = { if case .anthropic(let m) = route { return m } else { return nil } }()
        let hostRequestID: String? = { if case .host = route { return UUID().uuidString } else { return nil } }()
        currentRequestID = hostRequestID
        // Walk-away — this turn can be handed to the system when the user leaves (rule 1); the clock counts running time.
        let walkAway = WalkAway.beginTurn(session: self, messageID: streamingMessageID, route: route, path: webResults != nil ? "plain (app-routed search)" : "plain")
        walkAway.candidates = citations ?? []
        // Brief BR — send a proper CHAT: prior turns as REAL user/assistant roles + this turn's
        // `modelText` (the read/survey packet) as the current user message, with the backend's
        // context window as `numCtx`. The `messages.dropLast()` excludes the user bubble just
        // appended above (its raw `displayText`); the current turn carries the packet instead.
        // Never a flattened "User:/Assistant:" string, which made Qwen3 continue a transcript and
        // let Ollama truncate the entry.
        let numCtx = ModelRouter.contextWindowTokens
        // T ruling (2026-10-09) — Library user turns are replayed as the packets they sent (newest first, while they
        // fit the window), so this request EXTENDS the previous one and Ollama's prompt cache covers the prefix.
        let priorTurns = Array(messages.dropLast(searchActivity == nil ? 1 : 2))
        var cloudDropped = 0
        var history: [ModelRouter.WireMessage]
        var sendSystem = systemPrompt   // Part F — Apple's model may get the earlier chat as a summary in its instructions
        var cloudTurns: [CloudDraft.Turn] = []   // Part A — the same history with its tags (what the user typed)
        if cloudModel != nil {
            let privateIDs = Set(await CloudBoundary.privateEntries().map(\.id))
            // Part K (K4) — exchanges left out with "Continue without it" aren't sent on this lane either.
            let notSent = Set(ChatReading.shared.record(id)?.dropped ?? [])
            let h = Self.cloudHistory(priorTurns.filter { !notSent.contains(Self.notSentKey($0.id)) }, privateIDs: privateIDs, ledger: CloudLedger.shared, chat: id)
            history = h.turns.map { ["role": $0.role, "content": $0.content] }
            cloudTurns = h.turns
            cloudDropped = h.dropped
        } else if carry {
            // Part F (4.3) — the user's own server or Mac: every library packet goes back as it was sent, with the oldest set
            // aside (one line each) only when the chat would pass ~85 % of the model's room; said once, where it happened.
            let p = carriedPlan(priorTurns, reserveChars: systemPrompt.count + modelText.count, windowTokens: numCtx)
            history = p.turns.map { ["role": $0.role, "content": $0.content] }
            if !p.newlySetAside.isEmpty { noteSetAside(p, before: userID) }
        } else {
            history = Self.historyWire(priorTurns, replayFrom: replayFrom, reserveChars: systemPrompt.count + modelText.count, windowTokens: numCtx, chat: id)
        }
        // Part F (4.4) — Apple's model: the request fitted to its window by its own token counter (the last exchange whole,
        // the earlier part as a short summary), with ruling 6's line the first time this chat is shortened.
        if case .foundationModel = route, !history.isEmpty {
            let fit = await AppleFit.fit(system: systemPrompt, history: history, user: modelText, answerTokens: 800)
            if fit.shortened {
                history = fit.history; sendSystem = fit.system
                if !messages.contains(where: { $0.role == .activity && $0.text == AppleFit.line }),
                   let u = messages.lastIndex(where: { $0.id == userID }) {
                    messages.insert(Message(role: .activity, text: AppleFit.line,
                                            activity: ToolActivity(icon: SmallModelCarry.lineIcon, label: AppleFit.line, detail: nil, links: [])), at: u)
                }
            }
            LibRec.set("appleFit", .bool(fit.shortened))
        }
        // live-28 (1) — the answer budget for this route, the loop guard, and the turn limit.
        // Rebuild step 2 — the answer cap is the answering model's (Claude 8,192; a local model's grows with its window).
        let maxTokens: Int? = ModelProfile.profile(for: route).answerCap(AnswerCap.route(question: displayText, library: packetTurn), think: thinkEnabled)
        var runaway = RunawayGuard()
        armTurnLimit()

        // ★ BUG 36 — incremental delta persistence. The partial is made durable
        // AS IT ARRIVES (coalesced by `partialPersistThreshold`), so a mid-stream
        // background / drop / kill never loses what's already on screen. `flush()`
        // folds the in-flight `streamingText` into the persisted snapshot.
        var lastPersistedLength = 0
        streamingThinking = ""
        didSplitLeakedThinking = false
        let sampleChars = prefillSampleChars; prefillSampleChars = nil
        let sentAt = Date()
        var sampled = false
        #if DEBUG
        // Brief CH-0 — Gauntlet v2 render tap (inert without -GauntletTapDir).
        GauntletTap.shared.beginTurn(requestID: hostRequestID, think: thinkEnabled, systemPrompt: sendSystem,
                                     history: history,
                                     userContent: modelText, numCtx: numCtx)
        #endif
        // Sweep 2a — the Librarian recorder (testing builds; sizes and timings only).
        var recFirst = false, recFirstAnswer = false
        if LibRec.isOn {
            LibRec.mark("sentMs")
            var historyChars = 0
            for m in history { historyChars += (m["content"] ?? "").count }
            let candidateCount: Int = citations?.count ?? 0
            let webCount: Int = webResults ?? -1
            let request: [(StaticString, LibRecValue)] = [
                ("systemChars", LibRecValue.int(systemPrompt.count)), ("turnChars", LibRecValue.int(modelText.count)),
                ("historyMessages", LibRecValue.int(history.count)), ("historyChars", LibRecValue.int(historyChars)),
                ("numCtx", LibRecValue.int(numCtx)), ("maxTokens", LibRecValue.int(maxTokens ?? -1)),
                ("candidates", LibRecValue.int(candidateCount)), ("webResults", LibRecValue.int(webCount)),
            ]
            LibRec.set("request", .row(request))
        }
        var cloudRecord: AnthropicClient.TurnRecord? = nil
        var cloudReads: [CloudReadEntry] = []
        do {
            try Self.checkStoppedBeforeSending()   // ★ fix-up 3 (9) — stopped during the library read: nothing is sent
            let stream: AsyncThrowingStream<ModelRouter.ModelDelta, Error>
            if let cloudModel {
                // Fresh-eyes review P1 #2 — the route is read again here; a Library packet built for a LOCAL model (with
                // private entries possibly showing) must never go to Claude because the pick changed mid-turn. A packet
                // reaches the cloud only if it was built inside `CloudBoundary.building`.
                if packetTurn && !CloudBoundary.building { throw CloudBoundaryError.routeChanged }
                cloudReads = packetTurn ? (packetReads ?? []) : []
                // Part A — this turn's message is material (the packet) with the typed question tagged inside it.
                var draft = CloudDraft(model: cloudModel, system: systemPrompt,
                                       messages: CloudDraft.alternating(cloudTurns + [.init(role: "user", content: modelText, typed: [displayText])]),
                                       maxTokens: maxTokens ?? 4_096, typedQuestion: displayText, readEntries: cloudReads)
                draft.chatTyped = priorTurns.filter { $0.role == .user }.map(\.text)   // Part K (K5a) — his typing in this chat
                draft.pictures = pictures   // vision — checked by `seal` (the fourth check), sent as image blocks
                draft.documents = documents // step 6 — attached PDFs, checked by `seal` (text + the fifth check), sent whole
                var sealed: SealedCloudRequest
                do { sealed = try await CloudBoundary.seal(draft) }
                catch let e as CloudBoundaryError where e.hit != nil { throw await Self.stopped(e, draft: draft) }   // Part K (K3)
                // Librarian rebuild step 4 — the cost before sending, from the sealed request (what will really go). The
                // card shows per the hand's setting; while it waits nothing is sent and the turn clock is off.
                var estimate = CostEstimate.of(sealed, typicalAnswer: CostEstimate.typicalAnswer(library: packetTurn))
                LibRec.set("plan", .row([("estInputTokens", .int(estimate.inputTokens)), ("estPictureTokens", .int(estimate.pictureTokens)),
                                         ("aboutMicroUSD", .int(Int((estimate.aboutUSD ?? -1) * 1_000_000))),
                                         ("upToMicroUSD", .int(Int((estimate.upToUSD ?? -1) * 1_000_000))),
                                         ("shown", .bool(PlanCard.showsForClaude(estimate)))]))
                lastEstimate = estimate
                // Fix-up 1 (B1) — a follow-up with nothing new from the library has no card ("the follow-up just goes"),
                // unless it would cost more than the user's line.
                if cardOnlyOverLine ? PlanCard.showsForClaude(estimate, mode: .aboveLine) : PlanCard.showsForClaude(estimate) {
                    var card = PlanCard(cloud: true, modelName: ClaudeCatalog.shared.name(for: cloudModel),
                                        headline: PlanCard.headline(entries: cloudReads.count, range: planContext?.rangeLabel,
                                                                    rangeTotal: planContext?.rangeTotal, pictures: pictures.count,
                                                                    cost: estimate.line ?? "cost unknown",
                                                                    filePages: estimate.documentPages),
                                        why: PlanCard.why(estimate), scope: scopeNote, estimate: estimate,
                                        entries: cloudReads, pictures: pictures.count, readAllMinutes: nil)
                    card.offersWithout = packetTurn && withoutLibraryPrompt != nil
                        && (!cloudReads.isEmpty || pictures.contains { $0.origin != .attached })
                    turnWatchdog?.cancel()
                    walkAway.waitingAtCard = true   // fix-up 2 (D, oddity ii): no request yet, nothing to hand over
                    let choice = await awaitPlan(card)
                    walkAway.waitingAtCard = false
                    if choice == .cancel || Task.isCancelled {
                        if stopRequest == nil { stopRequest = .notSent; walkAwayEndWhy = "cancelled on the plan card" }
                        throw CancellationError()
                    }
                    if choice == .withoutLibrary, let prompt = withoutLibraryPrompt {
                        // Fix-up 1 (B1) — the question with the chat so far: the same history, the typed question, the plain
                        // prompt; only an attached picture goes. Sealed again (the boundary checks every request).
                        withoutLibrary = true
                        cloudReads = []
                        sentPictures = pictures.filter { $0.origin == .attached }
                        var bare = CloudDraft(model: cloudModel, system: prompt,
                                              messages: CloudDraft.alternating(cloudTurns + [.init(role: "user", content: displayText, typed: [displayText])]),
                                              maxTokens: maxTokens ?? 4_096, typedQuestion: displayText, readEntries: [])
                        bare.pictures = sentPictures
                        bare.chatTyped = draft.chatTyped
                        do { sealed = try await CloudBoundary.seal(bare) }
                        catch let e as CloudBoundaryError where e.hit != nil { throw await Self.stopped(e, draft: bare) }   // Part K (K3)
                        estimate = CostEstimate.of(sealed, typicalAnswer: CostEstimate.typicalAnswer(library: false))
                        lastEstimate = estimate
                        beginAnswerStream(candidates: [])
                        if let u = messages.lastIndex(where: { $0.id == userID }) {
                            messages[u].modelText = nil; messages[u].systemPrompt = nil; messages[u].threadStart = nil
                            ChatReading.shared.markWithoutLibrary(chat: id, question: userID)   // Part C: the sidecar, not chats.json
                        }
                        // Review #4 — nothing from the library on this turn: no library chips for a handed-over copy,
                        // no scope or "Reading…" line while it writes.
                        walkAway.candidates = []
                        streamingScopeNote = nil
                        prefillNotice = nil
                        CloudLedger.shared.notePacket(userID, nodeIDs: [])
                        LibRec.set("planChoice", .token("withoutLibrary"))
                    }
                    rearmTurnLimit()
                }
                walkAway.claudeRecipe = WalkAway.claudeRecipe(sealed)   // the same sealed request, for the system to carry
                let record = AnthropicClient.TurnRecord()
                cloudRecord = record
                ModelRouter.lastAnswerSource = .init(route: .server, model: ChatProvenance.cloudTag(cloudModel))
                stream = AnthropicClient.stream(sealed, record: record)
            } else {
                // Librarian rebuild step 4 (open point 1) — a dated question whose entries didn't all fit a local model:
                // the card offers "Read them all (about N min)"; Send keeps the one-line summaries (the default).
                var userContent = modelText
                if let readAll = planContext?.readAll {
                    let card = PlanCard(cloud: false, modelName: route.displayName,
                                        headline: PlanCard.headline(entries: packetReads?.count ?? 0, range: planContext?.rangeLabel,
                                                                    rangeTotal: planContext?.rangeTotal, pictures: pictures.count, cost: nil),
                                        why: nil, scope: scopeNote, estimate: nil, entries: packetReads ?? [], pictures: pictures.count,
                                        readAllMinutes: readAll.minutes)
                    turnWatchdog?.cancel()
                    walkAway.waitingAtCard = true   // fix-up 2 (D, oddity ii): no request yet, nothing to hand over
                    let choice = await awaitPlan(card)
                    walkAway.waitingAtCard = false
                    if choice == .cancel || Task.isCancelled {
                        if stopRequest == nil { stopRequest = .notSent; walkAwayEndWhy = "cancelled on the plan card" }
                        throw CancellationError()
                    }
                    if choice == .readAll {
                        prefillNotice = "Reading them all: round 1 of \(readAll.rounds)…"
                        userContent = try await readAll.run { [weak self] i, n in self?.prefillNotice = "Reading them all: round \(i) of \(n)…" }
                        prefillNotice = "Writing the answer from the notes…"
                        LibRec.set("readAll", .row([("rounds", .int(readAll.rounds)), ("packetChars", .int(userContent.count))]))
                    }
                    rearmTurnLimit()
                }
                stream = ModelRouter.generateStreaming(
                    systemPrompt: sendSystem,
                    history: history,
                    userContent: userContent,
                    numCtx: numCtx,
                    maxTokens: maxTokens,
                    requestID: hostRequestID,
                    think: thinkEnabled,
                    pictures: pictures
                )
            }
            for try await delta in stream {
                #if DEBUG
                switch delta {
                case .thinking(let t): GauntletTap.shared.rawDelta(thinking: true, t)
                case .answer(let t): GauntletTap.shared.rawDelta(thinking: false, t)
                case .finished: break
                }
                #endif
                if !sampled, let c = sampleChars { sampled = true; PrefillSpeed.record(chars: c, seconds: Date().timeIntervalSince(sentAt)) }
                if !recFirst { recFirst = true; LibRec.mark("firstTokenMs") }
                if !recFirstAnswer, case .answer = delta { recFirstAnswer = true; LibRec.mark("firstAnswerMs") }
                switch delta {
                case .thinking(let t):
                    streamingThinking += t   // ephemeral — the Thought-process block renders it (increment 7)
                case .answer(let t):
                    if prefillNotice != nil { prefillNotice = nil }   // BW5 — the first token replaces the "Reading…" line
                    appendAnswerDelta(t)   // routes a leaked chain-of-thought to the Thought-process block, keeps the answer clean
                    walkAway.progress(chars: streamingText.count)
                    #if DEBUG
                    await debugMidTurnPoint()   // ★ amend 12-28e — the chat-boundary rows
                    #endif
                    if streamingText.count - lastPersistedLength >= Self.partialPersistThreshold {
                        lastPersistedLength = streamingText.count
                        flush()
                    }
                    if runaway.feed(t) { walkAwayEndWhy = walkAwayEndWhy ?? "the loop guard"; stopRequest = stopRequest ?? .tooLong }
                case .finished(let reason):
                    walkAway.markStreamDone()   // a finished answer is never handed over
                    if reason == "length" { walkAwayEndWhy = walkAwayEndWhy ?? "the answer cap (\(maxTokens.map(String.init) ?? "?") tokens)"; stopRequest = stopRequest ?? .tooLong }   // the model hit its answer cap
                }
                if stopRequest != nil { break }
            }
            // Brief CH ruling 8 — the committed text IS what was on screen: the numberer's display text (numbers
            // assigned at first appearance, invalid markers dropped at first sight — Brief AB3's strip, applied
            // incrementally; the empty-library branch passes no candidates, so every marker is dropped). Brief AD — a
            // model that dumps `<think>…</think>` INTO the answer must not have that chain-of-thought rendered.
            settleAnswer()
            LibRec.mark("streamEndMs")
            var r = numberer.result(alwaysInclude: alwaysCiteIndices)
            let recInline = LibRec.isOn ? numberer.result().citations : []   // what the prose itself cited, before always-cite
            var recTitleFallback = false
            var finalText = Self.stripThinkTags(r.text).trimmingCharacters(in: .whitespacesAndNewlines)
            // live-29 (1b) — the absence guard: entries in the room name what was asked about, so an answer that says
            // there are none never reaches the transcript; what was found is listed instead (each entry cited).
            var guardedCitations: [Message.Citation]? = nil
            if let absenceGuard, !withoutLibrary, stopRequest == nil, let found = absenceGuard.apply(to: finalText) {
                finalText = found.text
                guardedCitations = found.citations
                #if DEBUG
                GauntletTap.shared.noteValue("absenceGuard", "fired")
                #endif
                NSLog("[AbsenceGuard] fired subject=\"%@\" found=%d", absenceGuard.subject, found.citations.count)
            }
            if !finalText.isEmpty {
                // Sources are ONLY the ones the answer cited inline (BUG 7 / Part 2) — a passage becomes a
                // citation only when the prose references it — plus the entries READ IN FULL (BS2/BU1), appended
                // after the mentioned ones. One number per source (BH), so superscripts and chips always match.
                if r.citations.isEmpty, !withoutLibrary, let candidates = citations,
                   case let titleMatched = candidates.filter({ Self.titleMentioned($0.title, in: finalText) }),
                   !titleMatched.isEmpty {
                    // Deterministic citation fallback (T 2026-10-04): the answer wrote NO [n] (small models
                    // under-cite a free-form synthesis — qwen3:4b's connections turn). Attach a FOOTER chip
                    // for every PACKET entry the answer NAMES by title (case/punctuation-tolerant). Only
                    // `candidates` are considered, so a chip can never point at an entry not in the packet.
                    r = numberer.result(alwaysInclude: Set(titleMatched.map { $0.index }))
                    recTitleFallback = true
                }
                // Brief BN5 — the read/skim receipt renders even when the answer cited nothing inline.
                // T ruling (2026-10-09): the general-knowledge line only under a FACTUAL question (not a pep talk).
                // live-23 (5b) — Apple Intelligence's refusal string is a decline, not an answer: no general-knowledge
                // label, never sent back as history, never a title.
                let declined = ModelRouter.isAppleIntelligenceActive && AppleChat.isRefusalText(finalText)
                // live-30 (A1) — after an app-routed search, an answer that opens by saying the results don't answer the
                // question is unconfirmed: its [n] aren't support (no chips, no markers), and the "didn't confirm" line shows.
                var saysNoAnswer = false
                if webResults != nil, guardedCitations == nil, !AppleWebGrounding.live29, AppleWebQuery.saysResultsDontAnswer(finalText) {
                    finalText = AppleWebQuery.strippingCitationMarkers(finalText)
                    r.citations = []
                    saysNoAnswer = true
                }
                // live-29 (B3/B5) — the ONE decision for the line (`WebGrounding.answerNote`): after an app-routed search,
                // never the training-data line.
                let line = WebGrounding.answerNote(question: displayText, searchRan: webResults != nil, resultCount: webResults ?? 0,
                                                   citedCount: r.citations.count, rateLimited: false,
                                                   supported: saysNoAnswer ? false : webPassages.flatMap { EvidenceSupport.supported(answer: finalText, question: displayText, passages: $0) })
                let labelled = !declined && generalKnowledge && line != nil
                if let guardedCitations { r.citations = guardedCitations }
                var answer = Message(id: streamingMessageID, role: .assistant, text: finalText,
                                     citations: r.citations.isEmpty ? nil : r.citations, readReceipt: readReceipt,
                                     generalKnowledge: labelled ? true : nil, declined: declined ? true : nil)
                answer.provenance = Self.answerProvenance(web: webResults != nil, library: packetTurn)
                if webResults != nil, let c = citations, !c.isEmpty {   // step 5 (c): the next question sees the results
                    answer.webSources = Self.carriedSources(c.compactMap { x in x.url.map { ToolLink(title: x.title, url: $0, snippet: x.snippet) } },
                                                            cited: r.citations)
                }
                if labelled && line?.dated == true { answer.datedKnowledge = true }
                if labelled && line?.unconfirmed == true { answer.searchUnconfirmed = true }
                answer.stopped = stopRequest
                messages.append(answer)
                if LibRec.isOn {
                    // Each chip shown, and whether the prose itself cited it (`inline`) or it was attached by a rule.
                    let inlineKeys = Set(recInline.map { $0.nodeID ?? $0.url ?? "" })
                    for c in r.citations {
                        LibRec.add("cited", [("n", .int(c.index)), ("node", .id(c.nodeID ?? "")), ("web", .bool(c.url != nil)),
                                             ("inline", .bool(inlineKeys.contains(c.nodeID ?? c.url ?? "")))])
                    }
                    LibRec.set("answer", .row([
                        ("chars", .int(finalText.count)), ("thinkingChars", .int(streamingThinking.count)),
                        ("chips", .int(r.citations.count)), ("inlineCited", .int(recInline.count)),
                        ("candidates", .int(citations?.count ?? 0)),
                        ("titleFallback", .bool(recTitleFallback)), ("absenceGuardFired", .bool(guardedCitations != nil)),
                        ("declined", .bool(declined)), ("generalKnowledgeLine", .bool(labelled)),
                        ("datedLine", .bool(labelled && line?.dated == true)),
                        ("unconfirmedLine", .bool(labelled && line?.unconfirmed == true)),
                        ("saysResultsDontAnswer", .bool(saysNoAnswer)),
                        ("stopped", .bool(stopRequest != nil)),
                        ("provenanceWeb", .bool(webResults != nil)), ("provenanceLibrary", .bool(packetTurn)),
                    ]))
                }
                #if DEBUG
                if generalKnowledge {
                    WebTrace.shared.note("answer", ["text": finalText, "cited": r.citations.compactMap(\.url), "line": line.map { "\($0)" } ?? "",
                                                    "caption": answer.provenance?.caption ?? "", "stopped": stopRequest.map { "\($0)" } ?? ""])
                }
                if labelled { GauntletTap.shared.noteValue("generalKnowledge", true) }
                GauntletTap.shared.noteValue("provenance", answer.provenance?.caption ?? "none")   // live-27 (4)
                #endif
            } else if let stop = stopRequest {
                // live-28 (1) — stopped before any text arrived: the line alone, never a blank turn. Fix-up 1 (A8): a turn
                // cancelled on the card read and sent nothing, so it carries no receipt (it read as the answer above's).
                var kept = Message(id: streamingMessageID, role: .assistant, text: "", readReceipt: stop == .notSent ? nil : readReceipt)
                kept.provenance = Self.answerProvenance(web: false, library: packetTurn)
                kept.stopped = stop
                messages.append(kept)
                if stop == .notSent { ChatReading.shared.forgetUnsent(chat: id, question: userID) }   // walk fix g3
            }
        } catch {
            // ★ BUG 36 — do NOT discard the partial. A mid-stream drop (the app
            // backgrounded and iOS/CF severed the stream) previously threw away
            // everything already streamed and showed a red banner — the measured
            // "already-streamed text entirely LOST." Instead KEEP what arrived as
            // a PARTIAL assistant turn (no banner); the bubble offers "Continue".
            // Only when NOTHING streamed do we surface a failure banner, so a
            // genuine unreachable-Host error is still visible (and the trailing
            // `.user` message remains so retry can re-send it).
            settleAnswer()
            LibRec.set("failed", .bool(true))
            if stopRequest == nil || !(error is CancellationError) { walkAwayEndWhy = walkAwayEndWhy ?? "error: \(WalkAway.describe(error))" }
            let partial = numberer.result().text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let stop = stopRequest {
                // live-28 (1) — stopped (a cap or the user): keep what arrived as a STOPPED answer, never a partial — no
                // Continue, no resume of the held runaway. Nothing arrived yet → the line alone, never a blank.
                let r = numberer.result()
                var kept = Message(id: streamingMessageID, role: .assistant, text: partial,
                                   citations: partial.isEmpty || r.citations.isEmpty ? nil : r.citations, readReceipt: stop == .notSent ? nil : readReceipt)
                kept.provenance = Self.answerProvenance(web: false, library: packetTurn)
                kept.stopped = stop
                messages.append(kept)
                if stop == .notSent { ChatReading.shared.forgetUnsent(chat: id, question: userID) }   // walk fix g3
            } else if !partial.isEmpty {
                // Carry the requestID so foreground / relaunch can fetch the FULL answer. Keep the
                // read receipt so a resumed partial still shows what it read (BN5).
                var kept = Message(id: streamingMessageID, role: .assistant, text: partial, readReceipt: readReceipt, isPartial: true, requestID: hostRequestID)
                kept.provenance = Self.answerProvenance(web: false, library: packetTurn)
                messages.append(kept)
            } else if ModelRouter.isAppleIntelligenceActive && AppleNaming.isRefusal(error) {
                // live-23 (5b) — a guardrail / refusal error from Apple Intelligence is a decline, shown as one (not a
                // red failure banner), and kept out of history like a refusal string.
                var decline = Message(id: streamingMessageID, role: .assistant, text: AppleChat.declineLine, declined: true)
                decline.provenance = Self.answerProvenance(web: false, library: packetTurn)
                messages.append(decline)
            } else {
                // Nothing streamed — a genuine failure. Classify it into a human
                // banner (field findings #2/#3): unreachable/530 reads as "offline
                // or asleep", and raw upstream HTML is never shown.
                // live-30 (A1) — the trailing user turn stays last (Retry re-sends it; the search runs again).
                if searchActivity != nil, messages.last?.role == .activity { messages.removeLast() }
                surface(error)
            }
        }

        // Vision — the answer notes the pictures it was shown ("What it read" lists them).
        if let i = messages.lastIndex(where: { $0.id == streamingMessageID && $0.role == .assistant }), messages[i].stopped != .notSent {
            if !sentPictures.isEmpty { messages[i].pictures = sentPictures.map(PictureNote.init) }
            messages[i].picturesAvailable = withoutLibrary ? nil : picturesAvailable
            messages[i].scopeNote = withoutLibrary ? nil : scopeNote
            if withoutLibrary {
                messages[i].readReceipt = nil
                messages[i].provenance = Self.answerProvenance(web: false, library: false)
            }
        }
        streamingScopeNote = nil

        // Cloud keys first cut — what the cloud answer cost (the API's exact token counts; an estimate from the dated price
        // table) and what it read, kept on this device beside the chat; the day's running total.
        if let cloudRecord, let cloudModel {
            let u = cloudRecord.usage
            if u.inputTokens + u.outputTokens > 0 {
                let answered = cloudRecord.model.isEmpty ? cloudModel : cloudRecord.model
                CloudSpend.record(u, model: answered)
                if let committed = messages.last, committed.role == .assistant, committed.id == streamingMessageID {
                    CloudLedger.shared.recordAnswer(committed.id, CloudAnswerInfo(
                        model: answered, usage: u, estimateUSD: ClaudePrices.estimate(u, model: answered),
                        priceTableDate: ClaudePrices.asOf, readEntries: cloudReads,
                        historyTurns: history.count, droppedHistoryTurns: cloudDropped,
                        readInFull: withoutLibrary ? [] : (planContext?.fullReadIDs ?? [])))
                }
            }
        }

        // live-29 (2) — a stopped answer (the user's Stop, the loop guard, the turn limit, num_predict) frees the Mac: the
        // Host's held generation outlives this connection by design, so it's told to stop. Silent on a Host without it.
        if stopRequest != nil, let rid = hostRequestID, case .host(let pairing) = route {
            ModelRouter.cancelHostGeneration(pairing: pairing, requestID: rid)
            #if DEBUG
            GauntletTap.shared.noteValue("cancelSent", true)
            #endif
        }
        #if DEBUG
        do {
            let committed = messages.last.flatMap { $0.role == .assistant && $0.id == streamingMessageID ? $0 : nil }
            GauntletTap.shared.noteValue("stopped", committed?.stopped?.rawValue ?? "none")   // live-28 (1), before the turn closes
            GauntletTap.shared.endTurn(finalText: committed?.text, citations: committed?.citations,
                                       receipt: committed?.readReceipt.map { ChatTranscript.readReceiptText($0) },
                                       thinking: streamingThinking, lastError: lastError,
                                       isPartial: committed?.isPartial == true)
        }
        #endif
        // Walk-away — the foreground turn is over (a handed-over turn lives on until its background answer lands).
        do {
            let committed = messages.last.flatMap { $0.role == .assistant && $0.id == streamingMessageID ? $0 : nil }
            let done = committed != nil && committed?.stopped == nil && committed?.isPartial != true && !(committed?.text.isEmpty ?? true)
            walkAway.end(finished: done, why: walkAwayEndWhy ?? (done ? "finished" : committed == nil ? "no answer kept" : "ended early with no stop"))
            walkAwayEndWhy = nil
        }
        inflightCut = nil
        streamingText = ""
        isStreaming = false
        streamingNoMatch = false
        endTurnLimit()
        currentRequestID = nil
        prefillNotice = nil   // BW5 — never let a "Reading…" line outlive the turn

        // Turn boundary — persist now that the assistant message is
        // committed. Not per-token: the store coalesces nothing today
        // but per-turn keeps the disk write count proportional to user
        // intent rather than to streaming chunk count.
        flush()

        // After the first complete turn (user + assistant), fire a
        // background title generation. Guarded so it runs at most once
        // per chat; the next send() in this chat is a no-op for this
        // path. Runs detached so it never blocks the next user turn.
        scheduleTitleGenerationIfNeeded()

        // ★ BUG 36 Pillar 2 — if this turn dropped into a resumable Host partial, try to
        // re-attach right now. This covers the ordering where the drop's `catch` runs AFTER
        // the app has already returned to the foreground; the scenePhase `.active` hook
        // (ChatView) covers the reverse order. `resumeHeldIfNeeded` is idempotent + guarded.
        if let last = messages.last, last.role == .assistant, last.isPartial == true, last.requestID != nil {
            await resumeHeldIfNeeded()
        }
    }

    /// ★ Agentic web-search turn (PRIVATE MODE + REMOTE ENDPOINT only). Runs the
    /// OpenAI tool-calling loop: send the user turn WITH the tool schema; if the
    /// model answers normally it streams as today; if it emits tool_calls, run each
    /// via the injected `ToolExecutor` (the seam), append a collapsible activity row,
    /// feed results back as tool-role messages, and repeat — capped at `maxToolSteps`
    /// against an infinite loop. The OpenAI messages working-set is kept SEPARATE from
    /// the display transcript (which owns rendering + persistence): the transcript gets
    /// the user bubble, one activity row per phase, and the final answer.
    /// Brief AI4 — `forceWebSearch` REQUIRES the web tool for the FIRST turn. Since
    /// `tool_choice` is verified inert on the Ollama/Host stack (curl'd: Ollama 0.13.2
    /// ignores it on `/api/chat` AND `/v1/chat/completions`; the Host decode-struct
    /// drops the field), "require" is a NUDGE — "(Use the web_search tool for this.)"
    /// appended to the model's copy of the user turn (the display bubble stays clean).
    /// Returns whether the refusal guard fired a web retry, so the caller can log
    /// `retry=web`.
    /// The history to send before a new turn (one derivation, also asked by the Librarian before it builds a follow-up
    /// packet): every user/assistant turn in order, user turns as their display text — EXCEPT on a cache-friendly
    /// follow-up (`replayFrom` = the turn that began this thread): from that turn on, Library user turns are replayed as
    /// the exact packets they sent, so the request extends the previous one byte-for-byte (Ollama's prompt cache). If
    /// the replay wouldn't fit the window (≈ 3 chars/token, minus `reserveChars` and ~2k tokens for the answer), nothing
    /// is replayed. Activity rows are not chat turns.
    nonisolated static func historyWire(_ msgs: [Message], replayFrom: UUID?, reserveChars: Int, windowTokens: Int, chat: UUID? = nil) -> [ModelRouter.WireMessage] {
        historyPlan(msgs, replayFrom: replayFrom, reserveChars: reserveChars, windowTokens: windowTokens, chat: chat).turns.map { ["role": $0.role, "content": $0.content] }
    }
    /// ★ Amend 12-28e — `chat`: the chat this request is for; only its messages go (`ChatBoundary.own`).
    nonisolated static func historyPlan(_ msgs: [Message], replayFrom: UUID?, reserveChars: Int, windowTokens: Int, chat chatID: UUID? = nil)
        -> (turns: [(role: String, content: String)], packets: [String]) {
        let msgs = ChatBoundary.own(msgs, chat: chatID, path: "history")
        // live-23 (5b) — a declined turn and the question that drew it never go back to the model (a refusal in the
        // history made Apple Intelligence repeat it, verbatim, on unrelated follow-ups).
        let chat = withoutDeclined(msgs.filter { $0.role != .activity })
        let start = replayFrom.flatMap { id in chat.firstIndex { $0.id == id } }
        let sourced = sourcedLastAnswer(chat)
        var turns: [(role: String, content: String)] = []
        var packets: [String] = []
        for (i, m) in chat.enumerated() {
            let replay = start != nil && i >= start! && m.role == .user && m.modelText != nil
            if replay { packets.append(m.modelText!) }
            turns.append((m.role == .user ? "user" : "assistant", replay ? m.modelText! : Self.smallModelText(m, carrySources: m.id == sourced)))
        }
        let total = turns.reduce(0) { $0 + $1.content.count }
        if start != nil, total > windowTokens * 3 - reserveChars - 6_000 {
            return (chat.map { ($0.role == .user ? "user" : "assistant", Self.smallModelText($0, carrySources: $0.id == sourced)) }, [])
        }
        return (turns, packets)
    }
    /// Librarian rebuild step 1 (rules map option (c1)) — an answer goes back to the model with a one-line note of the
    /// pictures it was shown, so a follow-up knows what it saw before (pictures themselves are never re-sent).
    /// Step 5 (web map (c)) — `carrySources`: this is the answer just before the new question and it came from a search,
    /// so the web results behind it go with it (titles, addresses, a line of each), numbered as the answer cited them: a
    /// follow-up ("what about the second one?") sees what the answer saw.
    nonisolated static func historyText(_ m: Message, carrySources: Bool) -> String {
        let base = historyText(m)
        guard carrySources, m.role == .assistant, let src = m.webSources, !src.isEmpty else { return base }
        let lines = src.prefix(carriedHistoryLimit).enumerated().map { i, l in
            "[\(i + 1)] \(l.title) — \(l.url)" + (l.snippet.map { " — " + String($0.prefix(160)) } ?? "")
        }
        return base + "\n\n(The web results behind this answer:\n" + lines.joined(separator: "\n") + ")"
    }
    static let carriedHistoryLimit = 5
    /// ★ Review s69 (finding 6) — what the small models (his server, his Mac, Apple's model) are given of an answer: as
    /// before s68, a Claude answer goes without its plain marks (`[#n]`, a number no source stands behind), each taken out
    /// with the one space before it, as the numberer dropped such a mark then. Claude's own carry keeps them
    /// (`cloudHistory` / `claudeHistory` read `historyText`).
    nonisolated static func smallModelText(_ m: Message, carrySources: Bool) -> String {
        withoutPlainMarks(historyText(m, carrySources: carrySources), of: m)
    }
    nonisolated static func withoutPlainMarks(_ text: String, of m: Message) -> String {
        guard m.role == .assistant, m.provenance?.isCloud == true, text.contains("[#") else { return text }
        return plainMarkWithSpace.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    nonisolated private static let plainMarkWithSpace = try! NSRegularExpression(pattern: #" ?\[#\d{1,3}(?:, \d{1,3})*\]"#)
    /// Part A — everything the user typed in this chat (the Private check's exemption: their own words are theirs to send).
    /// ★ Amend 12-28e — only this chat's questions are his words here (a question stamped with another chat isn't).
    var typedInChat: [String] { messages.filter { $0.role == .user && ($0.chatID == nil || $0.chatID == id) }.map(\.text) + [pendingUser].compactMap { $0 } }
    /// The answer whose sources go with the next question: the last answer, if it came from a search.
    nonisolated static func sourcedLastAnswer(_ chat: [Message]) -> UUID? {
        guard let last = chat.last(where: { $0.role == .assistant }), last.webSources?.isEmpty == false else { return nil }
        return last.id
    }
    nonisolated static func historyText(_ m: Message) -> String {
        guard m.role == .assistant, let p = m.pictures, !p.isEmpty else { return m.text }
        let labels = p.map { $0.origin == .attached ? "the picture the user attached" : $0.label }
        var line = "(For this answer you were shown \(p.count == 1 ? "a picture" : "\(p.count) pictures"): \(labels.joined(separator: "; "))"
        if let a = m.picturesAvailable, a > p.filter({ $0.origin != .attached }).count { line += ", of \(a) in the entries read" }
        return line + ".)\n" + m.text
    }

    /// The chat minus every declined assistant turn and the user turn right before it. live-28 (1): an answer stopped
    /// before any text arrived goes the same way (an empty assistant turn says nothing to the model).
    nonisolated static func withoutDeclined(_ msgs: [Message]) -> [Message] {
        var out: [Message] = []
        for m in msgs {
            if m.role == .assistant && (m.declined == true || (m.stopped != nil && m.text.isEmpty)) {
                if let last = out.last, last.role == .user { out.removeLast() }
                continue
            }
            out.append(m)
        }
        return out
    }

    /// Cloud keys first cut — the history a Claude turn may carry (layer 2 of `CloudBoundary`). Turns go as the words on
    /// screen (questions as typed, answers as shown), never as replayed packets: each Claude turn sends its own reads.
    /// An exchange is left out — with EVERYTHING after it — when its question's packet read an entry that is private now,
    /// when it can't say what its packet read (a packet noted on another device or before this build), when an answer
    /// cites a private entry, or when a cloud answer read one. Everything after is left out too because a later answer
    /// (a local model's, written while private entries were showing) can quote what an earlier turn read.
    nonisolated static func cloudHistory(_ msgs: [Message], privateIDs: Set<String>, ledger: CloudLedgerReading, chat chatID: UUID? = nil)
        -> (turns: [CloudDraft.Turn], dropped: Int) {
        let msgs = ChatBoundary.own(msgs, chat: chatID, path: "Claude, plain")   // ★ amend 12-28e — the guard
        let chat = withoutDeclined(msgs.filter { $0.role != .activity })
        let sourced = sourcedLastAnswer(chat)
        var turns: [CloudDraft.Turn] = []
        var tainted = false, dropped = 0
        var lastUser: Message? = nil
        for m in chat {
            if m.role == .user { lastUser = m }
            if !tainted {
                if m.role == .user, m.modelText != nil {
                    guard let ids = ledger.packetIDs(m.id) else { tainted = true; dropped += 1; continue }
                    if ids.contains(where: privateIDs.contains) { tainted = true }
                }
                if m.role == .assistant {
                    // Vision (fresh-eyes review P3) — an answer about an attached picture that Claude didn't see itself (a
                    // local model's description) can't be checked: it goes, with everything after it.
                    if lastUser?.pictures?.contains(where: { $0.origin == .attached }) == true, m.provenance?.isCloud != true { tainted = true }
                    if (m.citations ?? []).contains(where: { $0.nodeID.map(privateIDs.contains) == true }) { tainted = true }
                    if ledger.answerReadIDs(m.id).contains(where: privateIDs.contains) { tainted = true }
                    // The question that drew this answer goes with it.
                    if tainted, let last = turns.last, last.role == "user" { turns.removeLast(); dropped += 1 }
                }
            }
            if tainted { dropped += 1; continue }
            // Part A — a question goes as the user typed it, tagged as theirs; an answer is material (scanned).
            let text = Self.historyText(m, carrySources: m.id == sourced)
            turns.append(m.role == .user ? CloudDraft.Turn(role: "user", content: text, typed: [m.text], sourceIDs: [m.id])
                                         : CloudDraft.Turn(role: "assistant", content: text, sourceIDs: [m.id]))
        }
        return (turns, dropped)
    }

    // MARK: - Chat remembers (Part B) — what a Claude chat carries

    /// What a Claude chat carries into its next request, read from the saved chat and its sidecar record.
    struct ClaudeCarry {
        var turns: [CloudDraft.Turn] = []
        /// Entries whose whole text is in the conversation (by id → the entry's modified date when it was read).
        var heldWhole: [String: Double] = [:]
        /// Entries the conversation holds in any form (whole, a passage, a line).
        var heldAny: Set<String> = []
        /// Pictures in the conversation (`pictureKey`), and attached files (sha).
        var heldPictures: Set<String> = []
        var heldFiles: [String: String] = [:]   // sha → name
        /// Every entry the conversation's material came from ("What it read"; the picture check's list).
        var readEntries: [CloudReadEntry] = []
        /// Messages left out (review s67 1: from the first exchange that read or carried an entry since marked Private).
        var dropped = 0
        /// Review s67 1 — entries carried again as held material because the exchanges that held them were left out.
        var heldAgain: [String] = []
        /// Part K (K4) — messages the user left out with "Continue without it" (not sent to Claude from then on).
        var notSent = 0
        /// Questions carried as typed because no record says what they read (asked on an older version of AirPad).
        var olderVersion = 0
        var olderVersionIDs: [UUID] = []
        /// The highest material number in the conversation (new material is numbered after it).
        var maxNumber = 0
        /// Review fix 7 — the entries the conversation holds as material, by their chat-wide number (entry id → [n]): a
        /// follow-up may cite them, and Claude's read_entry finds them under that number (fix 10).
        var numbers: [String: Int] = [:]
        /// Pictures or files a carried message held whose bytes aren't on this device (that message went without them).
        var missingBytes = 0
        /// Part D — entries Claude read with read_entry for the last answer, not yet in the conversation (the next
        /// question's message carries them).
        var pendingToolReads: [ChatReadingRecord.Read] = []
        /// Review fix 14 — the carried Claude questions with material, oldest first; those set aside (one line per entry),
        /// and those this request set aside for the first time.
        var packetQuestions: [UUID] = []
        var setAsideKept: [UUID] = []
        var setAside: [UUID] = []
        var newlySetAside: [UUID] = []
        /// Review fix R2-4 — snapshots taken this time for set-aside questions the sidecar had none for (kept by the turn).
        var newAsideLines: [UUID: [ChatReadingRecord.AsideLine]] = [:]
    }

    /// Chat remembers (Part B, audit 4.2) — the conversation a Claude request carries: every question as it was sent
    /// (its packet, its turn line, its pictures and files, in place), every answer as shown with its marks pointing at the
    /// material's numbers. The same chat gives the same bytes every time, so the front of the request stays cached.
    /// Review s67 1 — from the first exchange that read or carried an entry now Private, every exchange is left out (any
    /// later answer may paraphrase it: the scan can't catch that), until he chose "Keep the chat as it is"; the other
    /// entries those exchanges held go again as held material (`heldTexts`), numbers kept. A deleted entry is cut from the
    /// packets by number. Part E adds the notice. The scan in `CloudBoundary.seal` still reads all of it (the backstop for
    /// words, not for a paraphrase).
    nonisolated static func claudeHistory(_ msgs: [Message], record: ChatReadingRecord?, privateIDs: Set<String>,
                                          deletedIDs: Set<String>, ledger: CloudLedgerReading,
                                          onDevice: Set<String>? = nil,
                                          bytes: (String) -> Data? = { ChatCarryCache.get($0) },
                                          snapshot: (UUID) -> [ChatReadingRecord.AsideLine]? = { _ in nil },
                                          ceilingTokens: Int = claudeCeilingTokens,
                                          heldTexts: [String: HeldText] = [:], chat chatID: UUID? = nil) -> ClaudeCarry {
        let msgs = ChatBoundary.own(msgs, chat: chatID, path: "Claude")   // ★ amend 12-28e — the guard: this chat's messages only
        // ★ Review fix 14 — the ~150k-token ceiling on what a Claude chat carries. Over it, the oldest reading is set aside:
        // its question's message keeps one line per entry (number, title, summary) and the question, without its pictures
        // and files. What is set aside is sticky (the sidecar's "c:<question id>"), so the cached front stays the same from
        // turn to turn; more is set aside only when the chat passes the ceiling again, down to ~110k, so it happens rarely.
        let sticky = Set((record?.setAside ?? []).compactMap { $0.hasPrefix(claudeAsidePrefix) ? UUID(uuidString: String($0.dropFirst(claudeAsidePrefix.count))) : nil })
        var aside = sticky
        // ★ Review fix R2-4 — a set-aside question's lines come from the sidecar's snapshot (taken when it was set aside);
        // only a question with none yet is snapshotted from the library now (and that snapshot is kept).
        let stored = record?.asideLines ?? [:]
        func lines(_ id: UUID) -> [ChatReadingRecord.AsideLine]? { stored[id.uuidString] ?? snapshot(id) }
        var out = claudeHistoryPass(msgs, record: record, privateIDs: privateIDs, deletedIDs: deletedIDs, ledger: ledger, onDevice: onDevice, bytes: bytes,
                                    aside: aside, asideLines: lines, heldTexts: heldTexts)
        func tokens(_ c: ClaudeCarry) -> Int { CostEstimate.tokens(chars: c.turns.reduce(0) { $0 + $1.content.count }) }   // fix-up 3 (item 6)
        if tokens(out) > ceilingTokens {
            let floor = ceilingTokens * 11 / 15
            for id in out.packetQuestions where !aside.contains(id) && lines(id) != nil {
                aside.insert(id)
                out = claudeHistoryPass(msgs, record: record, privateIDs: privateIDs, deletedIDs: deletedIDs, ledger: ledger, onDevice: onDevice, bytes: bytes,
                                        aside: aside, asideLines: lines, heldTexts: heldTexts)
                if tokens(out) <= floor { break }
            }
        }
        out.setAside = out.packetQuestions.filter { aside.contains($0) } + out.setAsideKept.filter { !out.packetQuestions.contains($0) }
        out.newlySetAside = out.setAside.filter { aside.contains($0) && !sticky.contains($0) }   // s66 — oldest first (a Set's order varied per launch)
        for id in out.setAside where stored[id.uuidString] == nil { if let l = snapshot(id) { out.newAsideLines[id] = l } }
        return out
    }
    /// Review fix 14 — about 150k tokens: what a Claude chat carries before its oldest reading is set aside.
    nonisolated static let claudeCeilingTokens = 150_000
    nonisolated static let claudeAsidePrefix = "c:"

    nonisolated static func claudeHistoryPass(_ msgs: [Message], record: ChatReadingRecord?, privateIDs: Set<String>,
                                              deletedIDs: Set<String>, ledger: CloudLedgerReading, onDevice: Set<String>?, bytes: (String) -> Data?,
                                              aside: Set<UUID>, asideLines: (UUID) -> [ChatReadingRecord.AsideLine]?,
                                              heldTexts: [String: HeldText] = [:]) -> ClaudeCarry {
        var out = ClaudeCarry()
        let chat = withoutDeclined(msgs.filter { $0.role != .activity })
        var tainted = false
        var lastUser: Message? = nil
        var lastQuestion: ChatReadingRecord.Question? = nil
        var seenRead = Set<String>()
        var titles: [String: String] = [:]
        for m in chat where m.role == .assistant { for c in m.citations ?? [] { if let n = c.nodeID { titles[n] = c.title } } }
        // Part E — what the user took back, and entries since deleted: cut out of the packets that carried them (by their
        // number there), here as well as in the saved chat (the sweep), so the very next request is without them.
        let droppedKeys = Set(record?.dropped ?? [])
        // ★ Review fix 13 — deleted means ChatCopies' deleted (the library's tombstones and this device's deletes), never
        // "not in the library right now": an entry missing from a half-synced library is carried as it was.
        // ★ Fix-up 3 (item 1.3) — and an entry the sweep cut (Private since, or deleted) that nothing has read whole since: not
        // held, so not counted in what the chat holds or read, until a question reads it again (its packets were cut already).
        let cutIDs = record?.cutEntries ?? []
        func removed(_ id: String) -> Bool {
            droppedKeys.contains("entry:" + id) || cutIDs.contains(id) || deletedIDs.contains(id)
        }
        var previousQ: ChatReadingRecord.Question? = nil
        var lastNumbered: [String] = []   // the numbers the last carried question added (taken back if its answer taints it)
        // ★ Review fix 2 (s65, CC's decision) — only a question Claude answered carries its packet: that packet is the one
        // Claude was sent, built inside the Private boundary. A question answered on any other route (his server, the Mac,
        // Apple's model, a released build) goes to Claude as typed with its answer (as before Part B), never its packet: a
        // small model's packet is built for a local model and may name what Claude must not see. Answers stay material.
        // ★ s68 — every entry's chat-wide number (the first it was given), for re-pointing a carried answer's marks.
        var chatNumber: [String: Int] = [:]
        for m in chat where m.role == .user {
            guard let q = record?.question(m.id) else { continue }
            for r in q.reads + (q.toolReads ?? []) { if let n = r.n, chatNumber[r.id] == nil { chatNumber[r.id] = n } }
        }
        var byClaude = Set<UUID>()
        var askedQ: UUID? = nil
        for m in chat {
            if m.role == .user { askedQ = m.id; continue }
            guard m.role == .assistant, let q = askedQ else { continue }
            if m.provenance?.isCloud == true || record?.question(q)?.answer == m.id.uuidString { byClaude.insert(q) }
            askedQ = nil
        }
        /// A question going as typed. ★ Review fix R3-7 — a sticky set-aside question that goes as typed stays set aside (in
        /// the sticky list), so it isn't brought back whole when the entry is on this device again.
        func asTyped(_ m: Message) {
            out.turns.append(.init(role: "user", content: m.text, typed: [m.text], sourceIDs: [m.id]))
            if aside.contains(m.id) { out.setAsideKept.append(m.id) }
        }
        // ★ Review s67 1 — from the first exchange that read or carried an entry now Private, the exchanges are left out
        // (until the keep marker); the other entries they held go again, once, as held material where they began.
        let privateLeftOut = claudePrivateExchanges(chat, record: record, privateIDs: privateIDs, ledger: ledger)
        var heldAgainDone = privateLeftOut.isEmpty
        func carryHeldAgain() {
            heldAgainDone = true
            var carriedLater = Set<String>()
            var blocks: [String] = []
            var seen = Set<String>()
            var sources: [UUID] = []
            for m in chat where m.role == .user && privateLeftOut.contains(m.id) {
                // Review s67 5 — "Continue without it" on a match in this block leaves out what that question held; a block
                // the Private check cut before stays cut (its numbers).
                guard let q = record?.question(m.id), !droppedKeys.contains(notSentKey(m.id)) else { continue }
                let cutNumbers = Set(q.cut ?? [])
                for r in q.reads + (q.toolReads ?? []) where r.whole && !privateIDs.contains(r.id) && !removed(r.id) {
                    guard let n = r.n, !cutNumbers.contains(n), let h = heldTexts[r.id], out.heldWhole[r.id] == nil,
                          seen.insert(r.id).inserted else { continue }
                    if !sources.contains(m.id) { sources.append(m.id) }
                    // A builder-shaped header ("[n] title · … · …"), so the Private check cuts one entry by its number.
                    blocks.append("[\(n)] \(h.title.isEmpty ? "Untitled entry" : h.title) · held by this chat · read earlier in full\n\(h.text)")
                    out.heldAny.insert(r.id)
                    out.heldWhole[r.id] = max(out.heldWhole[r.id] ?? 0, r.mod ?? 0)
                    out.maxNumber = max(out.maxNumber, n)
                    if out.numbers[r.id] == nil { out.numbers[r.id] = n }
                    if seenRead.insert(r.id).inserted { out.readEntries.append(CloudReadEntry(nodeID: r.id, title: h.title)) }
                    carriedLater.insert(r.id)
                }
            }
            guard !blocks.isEmpty else { return }
            // Material, nothing typed: the Private check reads all of it.
            // Review s67 5 — its source ids are the left-out questions it came from: a Private match in it is cut quietly (the
            // carried path, AirPad gathered it), and a stop's "Continue without it" can name them.
            out.turns.append(.init(role: "user", content: heldAgainHeading + "\n" + blocks.joined(separator: "\n\n———\n\n"), typed: [], sourceIDs: sources))
            out.heldAgain = Array(carriedLater)
        }
        for m in chat {
            // ★ Part K (K4) — an exchange the user left out with "Continue without it" (it matched a Private entry) is not
            // sent from then on; it stays on screen, marked. Keyed by message id, so a chat made before the sidecar works.
            if droppedKeys.contains(notSentKey(m.id)) { out.notSent += 1; continue }
            if tainted { out.dropped += 1; continue }
            if privateLeftOut.contains(m.id) {
                if !heldAgainDone { carryHeldAgain() }
                out.dropped += 1
                // The next question's message carries what Claude read by tool for this one: it is cut there by number.
                if m.role == .user { previousQ = record?.question(m.id); lastUser = m; lastQuestion = previousQ }
                continue
            }
            if m.role == .user {
                lastUser = m
                let q = record?.question(m.id)
                lastQuestion = q
                let prevQ = previousQ
                previousQ = q
                let ids = q.map { $0.reads.map(\.id) } ?? ledger.packetIDs(m.id)
                guard var packet = m.modelText else {
                    asTyped(m)
                    continue
                }
                guard let ids else {
                    // No record of what it read: the question goes as typed (its packet can't be checked against Private).
                    out.olderVersion += 1
                    out.olderVersionIDs.append(m.id)
                    asTyped(m)
                    continue
                }
                // ★ Fix-up 3 (Part 3 item 6) — a packet an earlier build sent (no record of its own: only the device ledger's
                // ids, here or adopted into the sidecar with no numbers) is numbered by that build, holds its entries whole
                // again and again, and is counted held nowhere (its reads are not whole), so today's rules can't hold or cut
                // it: it goes as typed, like a question with no record (why T's held chat hit the ceiling). Claude reads what
                // it needs again.
                if q == nil || (q?.updated == ChatReading.adoptedStamp && q?.reads.allSatisfy({ $0.n == nil }) == true) {
                    out.olderVersion += 1
                    out.olderVersionIDs.append(m.id)
                    asTyped(m)
                    continue
                }
                // ★ Review fix R2-1 — a packet holding an entry this device doesn't have (not in its library, not deleted: a
                // half-synced library, e.g. the Mac has the chat but not the node yet) can't be checked against Private here
                // (another device may have marked it): the question goes as typed (its answer follows, scanned) until the
                // node arrives. Nothing is cut from the saved chat; no notice.
                if let onDevice, (ids + (prevQ?.toolReads ?? []).map(\.id)).contains(where: { !onDevice.contains($0) && !removed($0) }) {
                    asTyped(m)
                    continue
                }
                guard byClaude.contains(m.id) else {
                    // Review fix 2 — another route's packet stays out: the question as typed (its answer follows as material).
                    asTyped(m)
                    continue
                }
                if let q {
                    // ★ Review fix R3-6 — the Private check cut this packet to "as typed" on an earlier request: kept so.
                    if q.asTyped == true {
                        asTyped(m); continue
                    }
                    // A file whose text was this message's material, taken back: the question goes as typed.
                    if (q.files ?? []).contains(where: { !$0.whole && droppedKeys.contains("file:" + $0.sha) }) {
                        asTyped(m); continue
                    }
                    // ★ Review fix R2-8 — a removed entry with no number (ids adopted from the device ledger) can't be cut by
                    // number: the question goes as typed (its answer follows, scanned) — it never drops the exchange and
                    // everything after by itself (Private still does, above).
                    if q.reads.contains(where: { removed($0.id) && $0.n == nil })
                        || (prevQ?.toolReads ?? []).contains(where: { privateIDs.contains($0.id) && $0.n == nil }) {
                        asTyped(m); continue
                    }
                    var numbers = Set(q.reads.filter { removed($0.id) }.compactMap(\.n))
                    // Walk fix b — what Claude read by tool for a question now left out (a Private entry) is cut here too.
                    numbers.formUnion((prevQ?.toolReads ?? []).filter { removed($0.id) || privateIDs.contains($0.id) }.compactMap(\.n))
                    numbers.formUnion(q.cut ?? [])   // ★ Review fix R3-6 — what the Private check cut before, kept cut
                    if !numbers.isEmpty { packet = PacketCut.remove(numbers, from: packet) }
                } else if ids.contains(where: deletedIDs.contains) {
                    // An older version's question (the ledger's ids, no numbers): nothing says where to cut, so it goes as
                    // typed (R2-8: never the exchange and everything after by itself).
                    asTyped(m); continue
                }
                // Review fix 14 — set aside: one line per entry and the question (its numbers still stand); nothing of it is
                // held whole any more, so a later question that needs it reads it again.
                // ★ Review fix R2-4 — rendered from the snapshot (byte-stable whatever happens to the entry since), never
                // the full packet back; an entry taken back, dropped or deleted leaves its line (a one-time change); the
                // entries still listed count as sent ("What it read").
                if aside.contains(m.id) {
                    let kept = (asideLines(m.id) ?? []).filter { !removed($0.id) }
                    out.setAsideKept.append(m.id)
                    out.packetQuestions.append(m.id)
                    lastNumbered = []
                    for r in q?.reads ?? [] where !removed(r.id) {
                        if let n = r.n {
                            out.maxNumber = max(out.maxNumber, n)
                            if out.numbers[r.id] == nil { out.numbers[r.id] = n; lastNumbered.append(r.id) }
                        }
                    }
                    for r in q?.toolReads ?? [] { if let n = r.n { out.maxNumber = max(out.maxNumber, n) } }
                    for l in kept where seenRead.insert(l.id).inserted { out.readEntries.append(CloudReadEntry(nodeID: l.id, title: l.title)) }
                    let line = kept.isEmpty ? m.text
                        : SmallModelCarry.compactPacket(question: m.text, reads: kept.map { (n: $0.n, title: $0.title, summary: $0.summary) })
                    out.turns.append(.init(role: "user", content: line, typed: [m.text], sourceIDs: [m.id]))
                    continue
                }
                out.packetQuestions.append(m.id)
                var t = CloudDraft.Turn(role: "user", content: packet, typed: [m.text], sourceIDs: [m.id])
                for p in q?.pictures ?? [] {
                    if p.node.map(removed) == true || droppedKeys.contains("pic:" + p.sent) { continue }
                    guard let d = bytes(p.sent) else { out.missingBytes += 1; continue }
                    t.pictures.append(ModelPicture(origin: p.node == nil ? .attached : .entry, nodeID: p.node, label: p.label, mediaType: p.type,
                                                   data: d, width: p.w, height: p.h, sourceHash: p.source, sentHash: p.sent, dHash: p.dHash))
                    out.heldPictures.insert(pictureKey(nodeID: p.node, label: p.label))
                }
                for f in q?.files ?? [] where !droppedKeys.contains("file:" + f.sha) {
                    out.heldFiles[f.sha] = f.name
                    guard f.whole else { continue }   // a file's text was in the message itself
                    guard let d = bytes(f.sha) else { out.missingBytes += 1; continue }
                    t.documents.append(ModelDocument(name: f.name, kind: ModelDocument.Kind(rawValue: f.kind) ?? .pdf, data: d, text: "",
                                                     pageCount: f.pages, sha256: f.sha))
                }
                lastNumbered = []
                for r in q?.reads ?? [] where !removed(r.id) {
                    out.heldAny.insert(r.id)
                    if r.whole { out.heldWhole[r.id] = max(out.heldWhole[r.id] ?? 0, r.mod ?? 0) }
                    if let n = r.n {
                        out.maxNumber = max(out.maxNumber, n)
                        if out.numbers[r.id] == nil { out.numbers[r.id] = n; lastNumbered.append(r.id) }
                    }
                }
                for id in ids where !removed(id) && seenRead.insert(id).inserted { out.readEntries.append(CloudReadEntry(nodeID: id, title: titles[id] ?? "")) }
                for r in q?.toolReads ?? [] { if let n = r.n { out.maxNumber = max(out.maxNumber, n) } }
                out.turns.append(t)
            } else {
                // Vision (fresh-eyes review P3) — an answer about an attached picture that Claude didn't see itself can't be
                // checked: it goes, with everything after it.
                if lastUser?.pictures?.contains(where: { $0.origin == .attached }) == true, m.provenance?.isCloud != true,
                   lastUser?.modelText == nil || lastQuestion?.pictures == nil { tainted = true }
                // (An answer citing or having read a Private entry: its exchange is in `privateLeftOut`, walk fix b.)
                if tainted {
                    if let last = out.turns.last, last.role == "user" {
                        out.turns.removeLast(); out.dropped += 1
                        for id in lastNumbered { out.numbers.removeValue(forKey: id) }   // its material left with it
                    }
                    out.dropped += 1; continue
                }
                lastNumbered = []
                let marks = lastQuestion?.answer == m.id.uuidString ? lastQuestion?.marks : nil
                out.turns.append(.init(role: "assistant", content: carriedAnswer(m, marks: marks, chatNumber: chatNumber), sourceIDs: [m.id]))
            }
        }
        // The last question's tool reads wait for the next message (any earlier question's were carried by the one after).
        if !tainted, let lastQ = chat.last(where: { $0.role == .user }), let q = record?.question(lastQ.id), let tr = q.toolReads,
           !tr.contains(where: { r in privateIDs.contains(r.id) }) {
            out.pendingToolReads = tr.filter { out.heldWhole[$0.id] == nil && !removed($0.id) }
        }
        return out
    }

    /// ★ s68 — what Claude read by tool for this answer that AirPad didn't send new with the question.
    nonisolated static func newToolReads(_ tool: [CloudReadEntry], turn t: ClaudeTurn) -> [CloudReadEntry] {
        let sentNew = Set(t.packetReads.map(\.nodeID)).subtracting(t.carriedToolIDs)
        var seen = Set<String>()
        return tool.filter { !sentNew.contains($0.nodeID) && seen.insert($0.nodeID).inserted }
    }
    /// ★ s68 — "What it read": what was read for this answer, AirPad's new reading then Claude's own (once each).
    nonisolated static func answerReads(_ t: ClaudeTurn, tool: [CloudReadEntry]) -> [CloudReadEntry] {
        t.packetReads.filter { !t.carriedToolIDs.contains($0.nodeID) } + newToolReads(tool, turn: t)
    }
    /// ★ s68 — the entries the chat already held that this request carried (and this answer didn't read again).
    nonisolated static func answerHeld(_ t: ClaudeTurn, carried: [CloudReadEntry], tool: [CloudReadEntry]) -> Int {
        let new = Set(answerReads(t, tool: tool).map(\.nodeID))
        return Set(carried.map(\.nodeID)).subtracting(new).count
    }
    /// ★ s68 (T's check, step 3) — "Read N entries in full" counts what Claude read by tool for the answer too, so it agrees
    /// with "What it read" (before: six "Read an entry" rows and no count, or a count of AirPad's reading alone).
    nonisolated static func receiptWithToolReads(_ rr: Message.ReadReceipt?, tool: [CloudReadEntry]) -> Message.ReadReceipt? {
        guard !tool.isEmpty else { return rr }
        let titles = tool.map(\.title)
        guard let rr else { return Message.ReadReceipt(readInFull: tool.count, skimmed: 0, partial: false, readTitles: titles) }
        let base = rr.readTitles ?? (rr.readInFull == 0 ? [] : nil)
        return Message.ReadReceipt(readInFull: rr.readInFull + tool.count, skimmed: rr.skimmed, partial: rr.partial,
                                   readTitles: base.map { $0 + titles }, partialModel: rr.partialModel)
    }

    /// ★ Walk fix g1 — the line under the answer ("Read 2 entries in full") counts what went: an entry the Private check left
    /// out of this question's reading leaves the receipt too, so it agrees with "What it read".
    nonisolated static func receiptAfterLeftOut(_ rr: Message.ReadReceipt?, before: [ChatReadingRecord.Read], after: [ChatReadingRecord.Read],
                                                kept: [CloudReadEntry]) -> Message.ReadReceipt? {
        guard let rr else { return nil }
        let keptIDs = Set(after.map(\.id))
        let goneWhole = Set(before.filter { $0.whole && !keptIDs.contains($0.id) }.map(\.id)).count
        let goneSkim = Set(before.filter { !$0.whole && !keptIDs.contains($0.id) }.map(\.id)).count
        guard goneWhole + goneSkim > 0 else { return rr }
        let titles = Set(kept.map(\.title))
        return Message.ReadReceipt(readInFull: max(0, rr.readInFull - goneWhole), skimmed: max(0, rr.skimmed - goneSkim), partial: rr.partial,
                                   readTitles: rr.readTitles?.filter { titles.contains($0) }, partialModel: rr.partialModel)
    }

    /// ★ Review s67 1, 5 (ruling 10, "Keep the chat as it is"; privacy wins over carrying more) — the ids of every message
    /// the Claude history leaves out because of an entry now Private, P: an exchange whose record says P was in front of the
    /// model (read, carried or held, read by tool, cited — `Question.inFront`, on every route and model, synced) is left
    /// out, question and answers: any answer of it may restate P in its own words, with no number and no title, which the
    /// Private check (ids, file names, guarded titles, six words in a row) can't see. An exchange with no such record (an
    /// older build, a gap) is left out when it sits at or after the first exchange that read P (conservative). So new
    /// exchanges after "Keep the chat as it is" go (P was in front of none of them); an exchange his own model answered
    /// with P showing, one asked while P was public, or one another device asked with P, doesn't. The other entries the
    /// left-out exchanges held go again as held material (`claudeHistoryPass`, `heldTexts`), numbers kept.
    nonisolated static func claudePrivateExchanges(_ chat: [Message], record: ChatReadingRecord?, privateIDs: Set<String>,
                                                   ledger: CloudLedgerReading) -> Set<UUID> {
        claudePrivateTouch(chat, record: record, privateIDs: privateIDs, ledger: ledger).exchanges
    }
    /// ★ Fix-up 3 (item 2.1, notice) — ONE test, two uses: the exchanges Claude's history leaves out for entries now Private
    /// (`exchanges`, the leave-out) and the Private entries that cause it, each with the lists it was found in (`entries`,
    /// the Private notice: `ChatCopies.gone`). Before, the notice read only the record's reads and tool reads while the
    /// leave-out read those plus the ledger, `inFront`, the answers' citations and their ledger reads, so an entry found only
    /// in the latter was left out with no notice (T's A6 / A6b). Sources: "reads", "tool", "ledger", "inFront", "cite",
    /// "answerRead", "firstread".
    nonisolated static func claudePrivateTouch(_ chat: [Message], record: ChatReadingRecord?, privateIDs: Set<String>,
                                               ledger: CloudLedgerReading) -> (exchanges: Set<UUID>, entries: [String: Set<String>]) {
        guard !privateIDs.isEmpty else { return ([], [:]) }
        var found: [String: Set<String>] = [:]
        func note(_ ids: [String], _ source: String) -> Set<String> {
            let hit = ids.filter(privateIDs.contains)
            for id in hit { found[id, default: []].insert(source) }
            return Set(hit)
        }
        // The chat's exchanges in order: every message id, what touched a Private entry, and whether it has a record.
        var exchanges: [(ids: [UUID], touched: Set<String>, recorded: Bool)] = []
        for m in chat {
            if m.role == .user || exchanges.isEmpty { exchanges.append(([], [], false)) }
            let k = exchanges.count - 1
            exchanges[k].ids.append(m.id)
            if m.role == .user {
                let q = record?.question(m.id)
                exchanges[k].touched.formUnion(note((q?.reads ?? []).map(\.id), "reads"))
                exchanges[k].touched.formUnion(note((q?.toolReads ?? []).map(\.id), "tool"))
                exchanges[k].touched.formUnion(note(ledger.packetIDs(m.id) ?? [], "ledger"))
                if let f = q?.inFront { exchanges[k].touched.formUnion(note(f, "inFront")); exchanges[k].recorded = true }
            } else if m.role == .assistant {
                exchanges[k].touched.formUnion(note((m.citations ?? []).compactMap(\.nodeID), "cite"))
                exchanges[k].touched.formUnion(note(ledger.answerReadIDs(m.id), "answerRead"))
            }
        }
        // Review s67 7 — "Remove those answers" deleted where an entry was first read and stripped it from the record: its
        // tombstone (the last message kept before that point, or the start) still marks it for exchanges with no record.
        var firstIndices = exchanges.indices.filter { !exchanges[$0].touched.isEmpty }.prefix(1).map { $0 }
        for key in record?.dropped ?? [] where key.hasPrefix(firstReadPrefix) {
            let rest = key.dropFirst(firstReadPrefix.count)
            guard let colon = rest.lastIndex(of: ":"), privateIDs.contains(String(rest[..<colon])) else { continue }
            let entry = String(rest[..<colon])
            let anchor = String(rest[rest.index(after: colon)...])
            let at: Int
            if anchor == firstReadStart { at = 0 }
            else if let a = UUID(uuidString: anchor), let k = exchanges.firstIndex(where: { $0.ids.contains(a) }) { at = k + 1 }
            else { at = 0 }   // the anchor is gone too: judge every exchange with no record (the safe side)
            // The tombstone's entry causes a leave-out only when an unrecorded exchange stands at or after it.
            if exchanges.indices.contains(where: { $0 >= at && !exchanges[$0].recorded }) { found[entry, default: []].insert("firstread") }
            firstIndices.append(at)
        }
        guard let first = firstIndices.min() else { return ([], [:]) }
        var out = Set<UUID>()
        for (i, e) in exchanges.enumerated() where !e.touched.isEmpty || (!e.recorded && i >= first) { out.formUnion(e.ids) }
        if out.isEmpty { return ([], [:]) }
        return (out, found)
    }
    /// Review s67 7 — "firstread:<entry id>:<the last message kept before its first read, or start>" (synced, united).
    nonisolated static let firstReadPrefix = "firstread:"
    nonisolated static let firstReadStart = "start"
    /// Review s67 1 — an entry the chat holds, as the library has it now (carried again when its exchange is left out).
    struct HeldText: Sendable { let title: String; let text: String }
    /// Review s67 1 — the heading of the held material carried again for exchanges left out (the model reads it).
    /// ★ Fix-up 3 (item 2.2) — with the earlier exchanges left out, the answers that named entries by title are gone too, and
    /// Claude went back to bare numbers as subjects (T's A6): the heading says the naming rule where the entries are.
    nonisolated static let heldAgainHeading = "ENTRIES THIS CHAT HOLDS (read earlier in this chat; their numbers stand; when you mention one, name it by its title with its number after, never the number alone):"

    /// ★ Review fix R2-6 — the held citations an answer may use: only held material THIS request carries (its chat-wide
    /// number still in the carry, after any rebuild), none when the conversation goes bare ("Continue without them", ruling
    /// 4's carry as typed), and never one whose number this question's new material uses. An echoed [n] for anything else
    /// gets no chip, no mark and no library provenance; the title fallback reads the same narrowed list.
    nonisolated static func heldInRequest(_ held: [Message.Citation], carry: ClaudeCarry, bare: Bool,
                                          newMaterial: [Message.Citation]) -> [Message.Citation] {
        guard !bare else { return [] }
        return held.filter { h in
            guard let id = h.nodeID, carry.numbers[id] == h.index else { return false }
            return !newMaterial.contains { $0.index == h.index }
        }
    }

    /// An answer as a Claude chat carries it: its library marks rewritten from the numbers shown to the material's numbers
    /// (the sidecar keeps the map), its web marks taken out, and the web results behind it listed with it, unnumbered —
    /// so no number in the conversation points at the wrong thing. Deterministic: the same answer gives the same bytes.
    /// ★ s68 (T's check, step 5 item 1) — every index of every mark is re-pointed: a mark shown as one bracket for two
    /// sources (`[1, 2]`) or a range went to Claude with the numbers SHOWN (each answer numbers its own sources 1…k), so a
    /// later request showed Claude its own earlier answer citing other entries, and it "corrected" numbers that were right.
    /// A mark with no recorded map (an answer the walk-away copy delivered, or an older build's) is re-pointed through the
    /// answer's own citation (entry → the chat-wide number, `chatNumber`); one that can't be is left out, never sent wrong.
    /// A plain mark (`[#n]`, a number Claude wrote with no source) goes back as `[n]` only when n is a number this chat gave
    /// an entry.
    nonisolated static func carriedAnswer(_ m: Message, marks: [String: Int]?, chatNumber: [String: Int] = [:]) -> String {
        var text = m.text
        let web = Set((m.citations ?? []).filter { $0.url != nil }.map(\.index))
        let byShown = Dictionary((m.citations ?? []).map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Set(chatNumber.values)
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        let library = CitationReference.citationTokenRegex.matches(in: text, range: full).map { ($0, false) }
        let plain = CitationReference.plainMarkRegex.matches(in: text, range: full).map { ($0, true) }
        let tokens = (library + plain).sorted { $0.0.range.location < $1.0.range.location }
        var changed = false
        if !tokens.isEmpty {
            var result = ""
            var last = 0
            for (match, isPlain) in tokens {
                let token = ns.substring(with: match.range)
                var raws: [Int] = []
                if isPlain {
                    for n in CitationReference.indices(inToken: ns.substring(with: match.range(at: 1))) where known.contains(n) && !raws.contains(n) { raws.append(n) }
                } else {
                    for k in CitationReference.indices(inToken: token) {
                        if web.contains(k) { continue }   // a web mark: the result is listed below, unnumbered
                        let raw = marks?[String(k)] ?? byShown[k]?.nodeID.flatMap { chatNumber[$0] }
                        if let raw, !raws.contains(raw) { raws.append(raw) }
                    }
                }
                let rep = raws.isEmpty ? "" : raws.map { "[\($0)]" }.joined()
                if rep != token { changed = true }
                result += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + rep
                last = match.range.location + match.range.length
            }
            result += ns.substring(from: last)
            if marks != nil || !web.isEmpty || changed {
                text = result.replacingOccurrences(of: #" +([.,;:!?])"#, with: "$1", options: .regularExpression)
            }
        }
        if let src = m.webSources, !src.isEmpty {
            let lines = src.prefix(carriedHistoryLimit).map { l in
                "- \(l.title) — \(l.url)" + (l.snippet.map { " — " + String($0.prefix(160)) } ?? "")
            }
            text += "\n\n(The web results behind this answer:\n" + lines.joined(separator: "\n") + ")"
        }
        return text
    }

    /// The previous Library turn (answered in full): its thread start and system prompt — what a follow-up builds on.
    func lastLibraryTurn() -> (threadStart: UUID, systemPrompt: String)? {
        guard let i = messages.lastIndex(where: { $0.role == .user }), messages[i].modelText != nil,
              let sp = messages[i].systemPrompt, let ts = messages[i].threadStart,
              messages[(i + 1)...].contains(where: { $0.role == .assistant && $0.isPartial != true }) else { return nil }
        return (ts, sp)
    }
    /// Part F (4.3) — the compact (one line each) form of a question's packet, set by the Librarian (it knows the entries).
    var carryCompact: ((UUID) -> String?)?
    /// Review fix R2-4 — a question's set-aside lines from the library as it is now (number, title, summary), set by the
    /// Librarian; used only when the sidecar has no snapshot for it yet.
    var asideSnapshot: ((UUID) -> [ChatReadingRecord.AsideLine]?)?
    /// Part F — the carried history for a server/Mac turn; what the chat already set aside stays set aside (the sidecar).
    func carriedPlan(_ msgs: [Message], reserveChars: Int, windowTokens: Int) -> SmallModelCarry.Plan {
        let aside = Set((ChatReading.shared.record(id)?.setAside ?? []).compactMap { $0.hasPrefix("q:") ? UUID(uuidString: String($0.dropFirst(2))) : nil })
        let compact = carryCompact ?? { _ in nil }
        let msgs = ChatBoundary.own(msgs, chat: id, path: "server/Mac carry")   // ★ amend 12-28e — the guard
        return SmallModelCarry.plan(msgs, reserveChars: reserveChars, windowTokens: windowTokens, setAside: aside, compact: compact)
    }
    /// The packets a server/Mac follow-up would carry whole (what a new packet may point back to).
    func carriedPackets(reserveChars: Int, windowTokens: Int) -> [String] {
        carriedPlan(messages, reserveChars: reserveChars, windowTokens: windowTokens).packets
    }
    /// Part F — remembers what was set aside and says so once, in the chat, just above the question that needed the room.
    private func noteSetAside(_ p: SmallModelCarry.Plan, before userID: UUID) {
        let others = (ChatReading.shared.record(id)?.setAside ?? []).filter { !$0.hasPrefix("q:") }
        ChatReading.shared.setAside(chat: id, ids: others + p.setAside.map { "q:" + $0.uuidString })
        let rec = ChatReading.shared.record(id)
        let entries = p.newlySetAside.reduce(0) { $0 + (rec?.question($1)?.reads.count ?? 1) }
        let model = messages.last(where: { $0.role == .assistant && $0.provenance != nil && $0.provenance?.isAppNotice != true })?.provenance?.name
        let line = SmallModelCarry.setAsideLine(model: (model?.isEmpty == false ? model! : "this model"), entries: max(1, entries))
        if let u = messages.lastIndex(where: { $0.id == userID }) {
            messages.insert(Message(role: .activity, text: line,
                                    activity: ToolActivity(icon: SmallModelCarry.lineIcon, label: line, detail: nil, links: [])), at: u)
        }
        LibRec.set("setAside", .int(entries))
    }
    /// Review fix 14 — remembers what the ceiling set aside (sticky, "c:<question id>") and says so once in the chat, with
    /// ruling 6's line, just above the question that needed the room.
    /// Part C fix (s67) — called only once the request goes WITH what the chat read (the card's "Bring back…", a plain send,
    /// or no card), with the carry that is sent: never on Cancel or "Continue without them" (nothing went as one line).
    /// `newly`: the questions this request set aside for the first time.
    private func noteClaudeSetAside(_ c: ClaudeCarry, newly: [UUID], model: String, before userID: UUID) {
        ChatReading.shared.setAside(chat: id, ids: Self.claudeAsideIDs(ChatReading.shared.record(id), setAside: c.setAside))
        let entries = Self.setAsideEntryCount(newly, record: ChatReading.shared.record(id))
        LibRec.set("setAside", .int(entries))
        let line = SmallModelCarry.setAsideLine(model: ClaudeCatalog.shared.name(for: model), entries: max(1, entries))
        guard !messages.contains(where: { $0.role == .activity && $0.activity?.icon == SmallModelCarry.lineIcon && $0.text.hasPrefix("To fit Claude") || $0.text == line }),
              let u = messages.lastIndex(where: { $0.id == userID }) else { return }
        messages.insert(Message(role: .activity, text: line,
                                activity: ToolActivity(icon: SmallModelCarry.lineIcon, label: line, detail: nil, links: [])), at: u)
    }
    /// The sidecar's set-aside list once `setAside` (the carry's Claude set-aside, sticky) is written: the other routes' ids
    /// kept, the Claude ones replaced.
    nonisolated static func claudeAsideIDs(_ rec: ChatReadingRecord?, setAside: [UUID]) -> [String] {
        (rec?.setAside ?? []).filter { !$0.hasPrefix(claudeAsidePrefix) } + setAside.map { claudeAsidePrefix + $0.uuidString }
    }
    /// Part C fix (s67) — the entries the line names: UNIQUE entry ids across the newly set-aside questions (a question with no
    /// record of what it read counts as one, as before); at least 1.
    nonisolated static func setAsideEntryCount(_ questions: [UUID], record: ChatReadingRecord?) -> Int {
        var ids = Set<String>()
        var unknown = 0
        for q in questions {
            let reads = record?.question(q)?.reads ?? []
            if reads.isEmpty { unknown += 1 } else { ids.formUnion(reads.map(\.id)) }
        }
        return max(1, ids.count + unknown)
    }

    /// The packets a follow-up replaying from `threadStart` would carry (empty when they wouldn't fit).
    func replayedPackets(from threadStart: UUID, reserveChars: Int, windowTokens: Int) -> [String] {
        Self.historyPlan(messages, replayFrom: threadStart, reserveChars: reserveChars, windowTokens: windowTokens, chat: id).packets
    }

    /// Step 5 (web map (c)) — what an answer keeps of its search for the next question: the sources it cited first (by
    /// their number), then the others, at most `carriedSourceLimit`, each snippet cut short.
    static let carriedSourceLimit = 8
    nonisolated static func carriedSources(_ links: [ToolLink], cited: [Message.Citation]) -> [ToolLink]? {
        guard !links.isEmpty else { return nil }
        let citedURLs = cited.compactMap(\.url)
        let first = citedURLs.compactMap { u in links.first { $0.url == u } }
        let rest = links.filter { l in !citedURLs.contains(l.url) }
        return (first + rest).prefix(carriedSourceLimit).map { l in
            ToolLink(title: l.title, url: l.url, snippet: l.snippet.map { String($0.prefix(300)) }, published: l.published)
        }
    }

    /// The web results found so far this turn, as numberer candidates (global `[n]` = position + 1).
    static func webCandidates(_ links: [ToolLink], base: Int = 0) -> [Message.Citation] {
        links.enumerated().map { i, l in Message.Citation(index: base + i + 1, url: l.url, title: l.title, snippet: l.snippet ?? "") }
    }

    /// CH Session 2 (T 2026-10-08) — the APP runs the search before the model answers, instead of nudging the
    /// model (`tool_choice` is inert on this stack, and instruct-2507 refused "latest news" even after the nudge
    /// and its retry): `.search` for a current-information question, `.searchAndFetch` for a factual question —
    /// search, then read the top result's page text.
    enum WebPrefetch: String { case none, search, searchAndFetch }

    #if DEBUG
    /// The s67 Part C rows — a lower Claude ceiling (tokens), so a short Sample Library chat passes it. nil outside them.
    nonisolated(unsafe) static var debugClaudeCeilingTokens: Int?
    /// `-SearchWriterSelfTest` — a scripted tool-calling server model: `sendWithTools` runs on the server route with it in
    /// place of the network step (each step's messages in, the step's turn out). nil (always, outside the self-test).
    nonisolated(unsafe) static var debugScriptedAgent: (([[String: Any]], Int) -> AgentTurn)?
    /// -SearchWriterSelfTest (s68 review) — the server model the last tool turn was handed (nil = resolved in the turn).
    nonisolated(unsafe) static var debugLastToolModel: String?
    #endif

    // MARK: - ★ Fix-up 3 · 1.10 (amend 12-29a §2, T 12-29 ~23:33) — no model-written web search while a chat holds a Private entry

    /// The line under an answer the rule applied to (DRAFT wording, T's). A take-out does not lift it: the answers written
    /// with the entry in front of the model are still carried on every local route (`ChatReading.privateInFront`).
    static let webWithheldLine = "The model can't search the web in this chat: it holds an entry marked Private. Only your own words go to a search. To lift this, un-mark the entry, or ask in a new chat."
    /// ★ 1.10 — what the model is told if it writes a tool call anyway (none is run).
    static let webWithheldToolReply = "No web search in this chat: it holds an entry the user marked Private, so AirPad doesn't send searches the model writes. Answer from what you know and what this conversation holds, and say that you couldn't search."
    #if DEBUG
    /// Self-test part `websafe` (`-CloudKeysSelfTest`) control: the rule off (the code before 1.10).
    static var debugWebSafeOff = false
    /// Each model step's tool list in the local web loop (the one place it is assembled): the names listed, newest last.
    static var debugTurnTools: [[String]] = []
    /// The bodies of the server web loop's step requests, as sent (`streamAgentTurn`'s `offer`), newest last.
    static var debugAgentBodies: [Data] = []
    #endif

    /// ★ 1.10 — THE question for a web turn on a local route (his server, his Mac, Apple's model): the Private entries a
    /// request in this chat puts in front of the model. A local route carries every earlier exchange (whole, set aside as
    /// a line, or summarised: all derived from what they had in front of them), so every earlier question is `carrying`
    /// (`ChatReading.privateInFront`: each one's `inFront` record or what it read, the tombstones), plus an older build's
    /// ledger packets and the entries an answer cited or (Claude) read. Non-empty: the model is given no web tools, and a
    /// search goes with only the words typed in its own message (`WebEvidence.searchQuery`). Empty for a new chat; an
    /// entry un-marked leaves it; a take-out doesn't (its answers are still carried).
    func localPrivateInFront(materialIDs: Set<String> = []) async -> Set<String> {
        #if DEBUG
        if Self.debugWebSafeOff { return [] }
        #endif
        let privateIDs = Set(await CloudBoundary.privateEntries().map(\.id))
        guard !privateIDs.isEmpty else { return [] }
        let earlier = messages.filter { $0.role == .user }.map(\.id)
        var ids = ChatReading.shared.privateInFront(chat: id, carrying: earlier, order: earlier, materialIDs: materialIDs, privateIDs: privateIDs)
        for q in earlier { ids.formUnion((CloudLedger.shared.packet(q) ?? []).filter(privateIDs.contains)) }
        for m in messages where m.role == .assistant {
            for c in m.citations ?? [] { if let n = c.nodeID, privateIDs.contains(n) { ids.insert(n) } }
            ids.formUnion(CloudLedger.shared.answerReadIDs(m.id).filter(privateIDs.contains))
        }
        return ids
    }

    /// ★ 1.10 — the line under the turn's answer (the last answer after the turn's question), once.
    func noteWebWithheld() {
        guard let u = messages.lastIndex(where: { $0.role == .user }),
              let i = messages.indices.last(where: { $0 > u && messages[$0].role == .assistant }) else { return }
        let old = messages[i].appNote ?? ""
        if !old.contains(Self.webWithheldLine) { messages[i].appNote = old.isEmpty ? Self.webWithheldLine : old + "\n" + Self.webWithheldLine }
        flush()
    }

    /// `model` (s68 review): the server model the search switch already resolved for this turn
    /// (`SearchWriterStore.answering`), named on the wire as is; nil → resolved here, the same way.
    @discardableResult
    func sendWithTools(displayText: String, systemPrompt: String, executor: ToolExecutor, forceWebSearch: Bool = false,
                       prefetch: WebPrefetch = .none, appQuery: String? = nil, wikiQuery: String? = nil, model: String? = nil) async -> Bool {
        guard !displayText.isEmpty, !isStreaming else { return false }
        // ★ Fix-up 3 · 1.10 — asked before this question joins the chat: does this request carry a Private entry in front of
        // the model? Then no web tools on any step, no model tool call is run, no nudge to search, and the app's own search
        // (his ask, or AirPad's rule) goes with only the words typed in this message.
        let webWithheld = !(await localPrivateInFront()).isEmpty
        let systemPrompt = webWithheld ? LibrarianState.withoutWebTools(systemPrompt) : systemPrompt
        let typedOnly = WebEvidence.typedOnlyQuery(displayText)
        let appQuery = webWithheld ? typedOnly : appQuery
        let wikiQuery = webWithheld ? typedOnly : wikiQuery
        // The agentic tool loop runs over a direct .ollama endpoint OR the sealed .host pairing.
        // (It was .ollama-ONLY — the reason web search never worked over a paired Host: it was
        // NEVER WIRED for .host, not a regression from the /api/chat switch.) Any other provider
        // (FM) has no tool API → plain chat.
        var toolProvider = ModelRouter.active
        #if DEBUG
        if Self.debugScriptedAgent != nil { toolProvider = .ollama(endpoint: "http://127.0.0.1:9") }   // -SearchWriterSelfTest
        #endif
        switch toolProvider {
        case .ollama, .host: break
        default:
            await send(displayText: displayText, modelText: displayText, systemPrompt: systemPrompt, generalKnowledge: true)
            return false
        }

        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        messages.append(Message(role: .user, text: displayText))
        pendingUser = nil
        isStreaming = true
        // CH Session 2 — only a URL this turn's tools return (or the user typed) may appear in the answer.
        filterAllowed = WebGrounding.urls(in: displayText)
        answerFilter = WebAnswerFilter(allowed: filterAllowed)
        // live-33 — the app's search brings the Wikipedia articles for the same query (alongside, not after it); every
        // search's results are reranked by meaning before the model sees them (`WebEvidence`).
        // N12 — not for a time-sensitive question (today's news): its evidence is the web's alone.
        // Review fix 1 — the lookup passes the Private check before it starts (`WikipediaGrounding.lookup`); a kept-back one
        // sends nothing and gets the "not sent" row.
        let wikiWords = wikiQuery ?? appQuery ?? displayText
        let wikiOwn = typedInChat
        let wikiTask: Task<WikipediaGrounding.Lookup, Never>? = prefetch != .none && WikipediaGrounding.isOn
            && !WebGrounding.isTimeSensitive(question: displayText, query: appQuery)
            ? Task { await WikipediaGrounding.lookup(query: wikiWords, ownWords: wikiOwn) } : nil
        let now = Date()
        beginAnswerStream(candidates: [])
        streamingThinking = ""   // Brief AL3 — clear any prior turn's thought process
        ModelRouter.lastAnswerSource = nil   // live-27 (4)
        // Walk-away (step 5, rule 1) — every step of the loop can be handed over: each offers its request with what follows.
        streamingMessageID = UUID()
        let walkAway = WalkAway.beginTurn(session: self, messageID: streamingMessageID, route: toolProvider, path: "search loop")
        // live-28 (1) — the same caps as a plain turn: the route's budget per model step, the loop guard, the turn limit.
        let maxTokens: Int? = ModelProfile.profile(for: toolProvider).answerCap(AnswerCap.route(question: displayText, library: false), think: false)   // rebuild step 2
        toolRunaway = RunawayGuard()
        armTurnLimit()

        #if DEBUG
        // Gauntlet v2 pillar rows — the agent loop is a turn too (inert without -GauntletTapDir). Per-step Host
        // requests aren't joined; the grader reads `path`, `tools` and the committed citations.
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: systemPrompt, history: [],
                                     userContent: displayText, numCtx: ModelRouter.contextWindowTokens)
        GauntletTap.shared.notePath("tools")
        #endif
        let maxToolSteps = 5
        // Declared outside `do` so the `catch` can read it (Swift scoping).
        var producedActivity = false
        var didRetryWeb = false

        do {
            try Self.checkStoppedBeforeSending()   // ★ fix-up 3 (9) — stopped during the library read: nothing is sent
            // Resolve the backend once: .ollama needs its model id up front; .host resolves the
            // resident model inside the sealed turn.
            let backend: ModelRouter.AgentBackend
            switch toolProvider {
            case .ollama(let endpoint):
                #if DEBUG
                Self.debugLastToolModel = model
                if Self.debugScriptedAgent != nil { backend = .ollama(endpoint: endpoint, model: "scripted"); break }
                #endif
                if let model { backend = .ollama(endpoint: endpoint, model: model); break }
                backend = .ollama(endpoint: endpoint, model: try await ModelRouter.firstModelID(endpoint: endpoint))
            case .host(let pairing):
                backend = .host(pairing: pairing)
            default:
                return false // unreachable — guarded above
            }
            // Stream the assistant's partial answer into the live transcript (shared by both paths).
            let onDelta: @Sendable (String) -> Void = { [weak self] delta in
                Task { @MainActor in
                    guard let self else { return }
                    self.appendAnswerDelta(delta)   // route a leaked CoT to the Thought-process block
                    walkAway.progress(chars: self.streamingText.count)   // fix-up 2 (D, oddity iii): the log's count was 0
                    if self.toolRunaway.feed(delta) { self.stop(.tooLong) }
                }
            }
            // Brief AL3 — the reasoning channel (Thinking on, Host path): stream the thought
            // process into `streamingThinking` (ephemeral; the Thought-process block renders it).
            let onReasoning: @Sendable (String) -> Void = { [weak self] r in
                Task { @MainActor in self?.streamingThinking += r }
            }

            // ONE pass of the tool loop. `nudge` appends the AI4 forcing line to THIS
            // turn's user content (the display transcript keeps the clean question). It
            // returns the settled answer, its GLOBALLY-numbered citation links, whether
            // ANY tool ran, and whether a provider throttle was seen (for honest wording).
            var appSearchEmpty = false   // 2b · 1d — the app's own search (prefetch) returned nothing usable
            var appWroteEmpty = false    // … and the app answered it itself
            func runToolLoop(nudge: Bool) async throws -> (answer: String, links: [ToolLink], anyTool: Bool, rateLimited: Bool, searched: Bool) {
                // OpenAI working-set (system + prior chat turns + this turn). Activity
                // rows are display-only — skipped here.
                var working: [[String: Any]] = [["role": "system", "content": systemPrompt]]
                let prior = ChatBoundary.own(Array(messages.dropLast()), chat: id, path: "search loop")   // ★ amend 12-28e — the guard
                let sourced = Self.sourcedLastAnswer(prior)
                for m in prior where m.role == .user || m.role == .assistant {
                    working.append(["role": m.role == .user ? "user" : "assistant",
                                    "content": m.id == sourced ? Self.smallModelText(m, carrySources: true) : Self.withoutPlainMarks(m.text, of: m)])
                }
                let userContent = nudge && prefetch == .none && !webWithheld ? displayText + "\n\n(Use the web_search tool for this.)" : displayText
                working.append(["role": "user", "content": userContent])

                var finalAnswer = ""
                var citationLinks: [ToolLink] = []
                // Whether any tool reported a provider throttle this turn — used only to
                // word the give-up message honestly (the cap/backoff live in the executor).
                var sawRateLimit = false
                // Whether any tool reported it has NO backend (web search with no Brave key).
                // Once true, the tool schema is WITHHELD from the next model turn so the model
                // can't retry a tool that cannot succeed — one attempt, one honest chip.
                var sawUnavailable = false
                var anyTool = false
                var searched = false   // live-29 (B3) — a web search really ran (a provider was asked), whatever came back

                /// Runs one assistant tool-call turn through the seam: records it in the working set, shows an activity
                /// row per call, and feeds each result back. A web_search's results are ranked (fresh first on a
                /// today/latest question), numbered GLOBALLY across the turn and dated in the packet; every URL a tool
                /// returns joins the answer's allow-list.
                /// live-31 (3) — `intoTurn`: the APP's search, whose results go into this turn's user message (labelled as
                /// the app's search today, `WebGrounding.appSearchTurn`) instead of a tool exchange the model didn't make.
                func runCalls(_ calls: [ToolCall], content: String, intoTurn: Bool = false) async {
                    anyTool = true
                    let before = working.count
                    working.append([
                        "role": "assistant",
                        "content": content,
                        "tool_calls": calls.map { call in
                            ["id": call.id, "type": "function",
                             "function": ["name": call.name, "arguments": call.argumentsJSON]]
                        }
                    ])
                    for call in calls {
                        prefillNotice = Self.toolStatus(call.name, call.arguments)
                        #if DEBUG
                        if let line = prefillNotice { GauntletTap.shared.noteStatus(line) }
                        #endif
                        // live-31 (3) — ask for more so the top five remain without social / video hosts (as on the Apple path).
                        var args = call.arguments
                        if call.name == AgentTools.webSearch, !WebGrounding.live30 { args["count"] = AppleWebQuery.requestCount }
                        #if DEBUG
                        let callStart = WebTrace.shared.ms
                        #else
                        let callStart = 0
                        #endif
                        // Part A (F21) — the words are checked first: the model's own and the app's (the app words a small
                        // model's search from the chat's earlier questions and answers).
                        var result = await executor.execute(name: call.name, arguments: args, ownWords: typedInChat)
                        #if DEBUG
                        WebTrace.shared.note("tool", ["name": call.name, "id": call.id, "startMs": callStart,
                                                      "args": args.mapValues { "\($0)" }, "links": WebTrace.links(result.links),
                                                      "failed": result.failed, "rateLimited": result.rateLimited,
                                                      "text": String(result.textForModel.prefix(12_000))])
                        #endif
                        if call.name == AgentTools.webSearch, !result.notSentPrivate {
                            // Social / video hosts out; then the pipeline: the app's search adds the Wikipedia articles and,
                            // for a factual question, the top page's text (the read); every passage is reranked by meaning
                            // against the query and only those above the floor reach the model, numbered by source.
                            // the meaning to match: the app's query without its freshness year (that is for the provider)
                            let q = call.id == "app_search" ? (wikiQuery ?? appQuery ?? displayText) : (call.arguments["query"] as? String) ?? displayText
                            // live-37 (2) — the evidence sized to the answering model's window
                            let budget = WebEvidence.hostWebBudget(model: await ModelRouter.webEvidenceModel(turnModel: model))   // fix-up 3 · P3 item 4
                            let lookup = call.id == "app_search" ? await wikiTask?.value : nil
                            let wiki = lookup?.sources
                            if lookup?.notSent == true {
                                // Review fix 1 — the search went but its Wikipedia lookup was kept back: listed as not sent.
                                messages.append(Message(role: .activity, text: ToolResult.notSentRowLabel,
                                                        activity: ToolActivity(icon: "magnifyingglass", label: ToolResult.notSentRowLabel,
                                                                               detail: wikiWords, links: [], wordsBy: .app,
                                                                               asTyped: webWithheld ? true : nil)))
                            }
                            let rr = await WebEvidence.hostEvidence(result, appSearch: call.id == "app_search", fetchTop: prefetch == .searchAndFetch,
                                                                    executor: executor, wiki: wiki, query: q, budget: budget, callStart: callStart,
                                                                    topStories: call.id == "app_search" && WebGrounding.isTopStories(displayText),
                                                                    topUp: !webWithheld, ownWords: typedInChat)
                            result = ToolResult(textForModel: result.textForModel, links: rr.links, rateLimited: result.rateLimited,
                                                unavailable: result.unavailable, failed: result.failed)
                        }
                        prefillNotice = nil
                        #if DEBUG
                        GauntletTap.shared.noteTool(call.name, (call.arguments["query"] as? String) ?? (call.arguments["url"] as? String) ?? "")
                        #endif
                        if result.rateLimited { sawRateLimit = true }
                        if result.unavailable { sawUnavailable = true }
                        // live-31 (3) — a provider that didn't answer (or throttled) searched nothing: the answer is the model's own.
                        if call.name == AgentTools.webSearch, !result.unavailable,
                           WebGrounding.live30 || (!result.failed && !result.rateLimited) { searched = true }
                        let toolContent: String
                        if call.name == AgentTools.webSearch, !result.links.isEmpty {
                            let ranked = result.links
                            toolContent = WebGrounding.packet(ranked, start: citationLinks.count, now: now)
                            result = ToolResult(textForModel: result.textForModel, links: ranked,
                                                rateLimited: result.rateLimited, unavailable: result.unavailable)
                            citationLinks.append(contentsOf: ranked)
                            filterAllowed += ranked.map(\.url)
                            #if DEBUG
                            GauntletTap.shared.noteToolLinks(ranked)
                            #endif
                        } else if call.name == AgentTools.fetchURL, let url = call.arguments["url"] as? String,
                                  !result.textForModel.hasPrefix("Couldn't fetch"), !result.textForModel.hasPrefix("Invalid URL") {
                            let n = citationLinks.firstIndex { WebGrounding.normalize($0.url) == WebGrounding.normalize(url) }
                            toolContent = WebGrounding.fetchedPage(index: n.map { $0 + 1 }, title: n.map { citationLinks[$0].title },
                                                                   url: url, text: result.textForModel)
                                + (result.pageCut?.modelNote(canAskMore: true) ?? "")   // fix-up 2 (A5); fix-up 3 · P3 item 5: `from` is in the schema
                            filterAllowed.append(url)
                            #if DEBUG
                            GauntletTap.shared.noteValue("fetched", url)
                            #endif
                        } else if call.id == "app_search", call.name == AgentTools.webSearch, result.links.isEmpty, !result.unavailable, !result.rateLimited,
                                  !result.failed {
                            // The APP ran this search, not the model — an empty result read as the model's own failed
                            // call ("I apologize for the error…"). Say plainly what happened.
                            toolContent = "The web search found nothing for this question. Answer it from your own knowledge."
                            appSearchEmpty = true
                        } else {
                            toolContent = result.textForModel
                        }
                        appendActivity(for: call, result: result, asTyped: webWithheld && call.id == "app_search")
                        producedActivity = true
                        if intoTurn, call.name == AgentTools.webSearch, !result.links.isEmpty {
                            // The results join the question in the user's turn; the system prompt says whose search it was.
                            working.removeSubrange(before...)
                            let q = (call.arguments["query"] as? String) ?? displayText
                            working[working.count - 1]["content"] = WebGrounding.appSearchTurn(query: q, question: displayText,
                                                                                               links: result.links, now: now)
                            working[0]["content"] = systemPrompt + "\n\n" + WebGrounding.appSearchClause
                                + (WebGrounding.isTopStories(displayText) && !WebGrounding.topStoriesClause(count: result.links.count).isEmpty
                                   ? " " + WebGrounding.topStoriesClause(count: result.links.count) : "")   // 2b · 1d (g)
                            continue
                        }
                        working.append(["role": "tool", "tool_call_id": call.id, "content": toolContent])
                    }
                }

                // CH Session 2 — the app searches (and reads the top result) BEFORE the model's first step.
                if prefetch != .none {
                    let t0 = Date()
                    func call(_ id: String, _ name: String, _ args: [String: String]) -> ToolCall {
                        let json = (try? JSONSerialization.data(withJSONObject: args)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                        return ToolCall(id: id, name: name, argumentsJSON: json)
                    }
                    await runCalls([call("app_search", AgentTools.webSearch, ["query": appQuery ?? displayText,
                                                                              "freshness": SearchFreshness.forTurn(question: displayText, query: appQuery).rawValue])], content: "",
                                   intoTurn: !WebGrounding.live30)
                    // live-33 — the top page's read is part of the app's search (its text joins the rerank), not a second step.
                    #if DEBUG
                    GauntletTap.shared.noteValue("prefetch", prefetch.rawValue)
                    GauntletTap.shared.noteValue("prefetchMs", Int(Date().timeIntervalSince(t0) * 1000))
                    #endif
                    // Sweep 2b · 1d (news route e) — the app's news search came back with nothing usable: the app says so,
                    // nothing is handed to the model to invent news. Other questions keep "answer from your own knowledge".
                    if appSearchEmpty, WebGrounding.isTimeSensitive(question: displayText, query: appQuery) {
                        appWroteEmpty = true
                        return (WebGrounding.searchEmptyLine, [], true, false, true)
                    }
                }

                for step in 0..<maxToolSteps {
                    // CH ruling 8/7 — each step streams through a numberer over the web results found so far,
                    // so a marker with no result behind it (8B's "Jane Austen [1]" with no search) is never shown.
                    beginAnswerStream(candidates: Self.webCandidates(citationLinks))
                    streamingThinking = ""   // AL3 — per step, so the panel shows THIS step's reasoning; the final (synthesis) step's is retained at commit
                    didSplitLeakedThinking = false
                    // Withhold the tool schema once a tool reported it has no backend — the model
                    // can't retry a tool that can't succeed, so it answers honestly.
                    // ★ Fix-up 3 · 1.10 — and never while this request carries a Private entry in front of the model.
                    let turnTools = sawUnavailable || webWithheld ? nil : AgentTools.schema
                    #if DEBUG
                    Self.debugTurnTools.append((turnTools ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
                    #endif
                    let turn: AgentTurn
                    #if DEBUG
                    let traceStep = WebTraceStep(), stepStart = WebTrace.shared.ms
                    let stepDelta: @Sendable (String) -> Void = { d in traceStep.content(); onDelta(d) }
                    let stepReasoning: @Sendable (String) -> Void = { r in traceStep.reasoning(r); onReasoning(r) }
                    #else
                    let stepDelta = onDelta, stepReasoning = onReasoning
                    #endif
                    switch backend {
                    case .ollama(let endpoint, let model):
                        #if DEBUG
                        if let script = Self.debugScriptedAgent { turn = script(working, step); break }
                        #endif
                        let next = Self.serverContinuation(ServerLoopState(working: working, endpoint: endpoint, model: model, links: citationLinks,
                                                                           steps: step, tools: turnTools, question: displayText,
                                                                           ownWords: typedInChat, webWithheld: webWithheld),
                                                           executor: executor)
                        let offer: @Sendable (URLRequest) -> Void = { req in
                            Task { @MainActor in
                                #if DEBUG
                                if let b = req.httpBody { Self.debugAgentBodies.append(b) }
                                #endif
                                walkAway.offerStep(.init(route: .server, model: model, request: req, shownBody: nil, pictures: [], readEntries: []), next: next)
                            }
                        }
                        turn = try await ModelRouter.streamAgentTurn(
                            endpoint: endpoint, model: model, messages: working,
                            // live-32 (2) — a web turn on a server model runs with its thinking off where the server
                            // offers it (T's qwen/qwen3.5-9b thought ~25 s before its first word, every step).
                            tools: turnTools, onContentDelta: stepDelta, reasoningOff: true, onReasoningDelta: stepReasoning,
                            offer: offer)
                    case .host(let pairing):
                        // Brief AM1 — REVERTED AL3's `think: thinkEnabled` forwarding on the
                        // agent/search path back to `false`. Ollama itself finishes a
                        // think:true + tools turn (verified on the Mac: 7s turn-1, 16s
                        // synthesis, both done), but the END-TO-END sealed Host path wedged the
                        // Host on build M (T, 2026-09-23) — the runner stayed busy and every
                        // later request queued behind it. Search turns run thinking-OFF (the
                        // stable build-L behavior; ruled acceptable, post-V1). The
                        // `onReasoningDelta` plumbing stays but is inert while think is false
                        // (the Host emits no reasoning channel), ready for a post-V1 re-enable
                        // once that path is verified live. DO NOT re-forward think here without
                        // an AM1-style live-Host replay first.
                        turn = try await ModelRouter.streamHostAgentTurn(
                            pairing: pairing, messages: working,
                            tools: turnTools, think: false, maxTokens: maxTokens,
                            onContentDelta: stepDelta, onReasoningDelta: stepReasoning)
                    }
                    walkAway.stepDone()
                    if turn.hitLength { stopRequest = stopRequest ?? .tooLong }   // Ollama stopped it at num_predict
                    #if DEBUG
                    WebTrace.shared.note("step", ["step": step, "startMs": stepStart, "model": ModelRouter.lastAnswerSource?.model ?? "",
                                                  "firstContentMs": traceStep.firstContentMs ?? -1,
                                                  "firstReasoningMs": traceStep.firstReasoningMs ?? -1,
                                                  "reasoningChars": traceStep.reasoningChars, "reasoning": traceStep.reasoning,
                                                  "content": turn.content, "toolCalls": turn.toolCalls.map { "\($0.name) \($0.argumentsJSON)" },
                                                  "messages": working.map { m in m.mapValues { "\($0)" } }])
                    #endif

                    if turn.toolCalls.isEmpty {
                        // Strip any leaked chain-of-thought from the settled agent answer (search turns run
                        // think:false; a model that ignores it dumps reasoning into content → stray </think>).
                        finalAnswer = Self.stripThinkTags(turn.content).trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    }
                    if webWithheld {
                        // ★ 1.10 — no tools were listed; a tool call the model writes anyway is never run. It is told so, and
                        // answers on the next step (no row: nothing was searched).
                        working.append(["role": "assistant", "content": turn.content,
                                        "tool_calls": turn.toolCalls.map { ["id": $0.id, "type": "function",
                                                                            "function": ["name": $0.name, "arguments": $0.argumentsJSON]] }])
                        for call in turn.toolCalls {
                            working.append(["role": "tool", "tool_call_id": call.id, "content": Self.webWithheldToolReply])
                        }
                        beginAnswerStream(candidates: Self.webCandidates(citationLinks))
                        continue
                    }
                    await runCalls(turn.toolCalls, content: turn.content)
                    beginAnswerStream(candidates: Self.webCandidates(citationLinks))

                    if step == maxToolSteps - 1 {
                        // Loop backstop (the model never settled on an answer). Word it by
                        // CAUSE: a throttle reads as honest degradation, not surrender.
                        finalAnswer = sawRateLimit
                            ? "Web search is temporarily rate-limited right now, so I couldn't pull fresh sources for this. Please try again in a little while — or ask me to answer from what I already know."
                            : "I reached the tool-step limit (\(maxToolSteps)) for this question. Here's what I have so far — ask me to continue if you'd like."
                    }
                }
                return (finalAnswer, citationLinks, anyTool, sawRateLimit, searched)
            }

            var outcome = try await runToolLoop(nudge: forceWebSearch)
            // Brief AI4 refusal guard — an INTENT turn (forceWebSearch) that made NO tool
            // call yet answered with the trained "I can't reach the live web" reflex →
            // re-run ONCE with the nudge. (Non-intent turns keep the model's judgment; a
            // turn that DID search is trusted.) Exactly one retry; caller logs retry=web.
            if forceWebSearch, !webWithheld, !outcome.anyTool, Self.looksLikeWebRefusal(outcome.answer) {
                didRetryWeb = true
                outcome = try await runToolLoop(nudge: true)
            }

            streamingText = ""
            if appWroteEmpty {
                // 2b · 1d — the app's own line: no provenance (no "+ web" caption), no general-knowledge line.
                messages.append(Message(role: .assistant, text: outcome.answer))
                LibRec.set("appAnswer", .token("search-empty"))
                #if DEBUG
                GauntletTap.shared.notePath("search-empty")
                WebTrace.shared.note("answer", ["text": outcome.answer, "cited": [String](), "line": "", "caption": "", "app": "search-empty"])
                #endif
            } else if !outcome.answer.isEmpty {
                // ★ Gate chips to CITED, not searched: a web citation ONLY for the [n] the answer actually
                // referenced, each mapped to its real scraped URL; no [n] → no footer, exactly like corpus.
                // CH ruling 7/8 — the SAME numberer as the corpus path, over the settled answer: an orphan
                // marker (no result behind it) is stripped, numbers are one per source by first appearance —
                // identical to what streamed (the step's deltas went through the same function).
                var n = CitationNumberer(candidates: Self.webCandidates(outcome.links))
                n.feed(WebAnswerFilter.apply(outcome.answer, allowed: filterAllowed))
                n.settleAll()
                let r = n.result()
                if !r.text.isEmpty {
                    // No web result behind the answer (the model didn't search, or nothing came back) → the app's
                    // general-knowledge line — only under a FACTUAL question (T ruling 2026-10-09: a pep talk gets
                    // none). A throttled turn's canned message is the app's own, so it gets none.
                    // T ruling (2026-10-09, item 9): a search whose results the answer doesn't CITE backs nothing either.
                    // live-29 (B3) — ONE decision (`WebGrounding.answerNote`): after a search ran, never the training-data
                    // line; an answer no result supports says "The search results didn't confirm this."
                    let line = WebGrounding.answerNote(question: displayText, searchRan: outcome.searched || !outcome.links.isEmpty,
                                                       resultCount: outcome.links.count, citedCount: r.citations.count,
                                                       // live-31 (3): only the app's own throttle message goes without a line;
                                                       // an answer written after a throttled search is the model's own (dated).
                                                       rateLimited: outcome.rateLimited && (WebGrounding.live30
                                                           || r.text.hasPrefix("Web search is temporarily rate-limited")),
                                                       // live-34 (2) — judged by the passages the model got
                                                       supported: EvidenceSupport.supported(answer: r.text, question: displayText,
                                                                                            passages: EvidenceSupport.text(outcome.links)))
                    let ungrounded = line != nil
                    var answer = Message(id: streamingMessageID, role: .assistant, text: r.text,
                                         citations: r.citations.isEmpty ? nil : r.citations,
                                         generalKnowledge: ungrounded ? true : nil)
                    answer.provenance = Self.answerProvenance(web: !outcome.links.isEmpty, library: false)   // live-27 (4)
                    answer.webSources = Self.carriedSources(outcome.links, cited: r.citations)   // step 5 (c): the next question sees them
                    if line?.dated == true { answer.datedKnowledge = true }
                    if line?.unconfirmed == true { answer.searchUnconfirmed = true }
                    answer.stopped = stopRequest
                    messages.append(answer)
                    #if DEBUG
                    GauntletTap.shared.noteValue("provenance", answer.provenance?.caption ?? "none")
                    WebTrace.shared.note("answer", ["text": r.text, "cited": r.citations.map(\.url), "line": line.map { "\($0)" } ?? "",
                                                    "caption": answer.provenance?.caption ?? "", "stopped": stopRequest.map { "\($0)" } ?? ""])
                    #endif
                    #if DEBUG
                    if ungrounded { GauntletTap.shared.noteValue("generalKnowledge", true) }
                    #endif
                }
            }
        } catch where stopRequest != nil {
            // live-28 (1) — stopped mid-turn (Stop, the loop guard, the turn limit): keep what streamed, with the line.
            settleAnswer()
            let r = numberer.result()
            let text = WebAnswerFilter.apply(r.text, allowed: filterAllowed).trimmingCharacters(in: .whitespacesAndNewlines)
            var kept = Message(id: streamingMessageID, role: .assistant, text: text, citations: text.isEmpty || r.citations.isEmpty ? nil : r.citations)
            kept.provenance = Self.answerProvenance(web: !(r.citations.isEmpty), library: false)
            kept.stopped = stopRequest
            messages.append(kept)
        } catch {
            // Degrade SILENTLY if the FIRST turn failed (e.g. the endpoint/model
            // doesn't advertise tool support and 400s on the `tools` param): drop the
            // user bubble and re-run as a normal chat turn — no tools, no error. If a
            // tool already ran (mid-loop failure), keep the activity rows and surface
            // the error banner instead of silently discarding the work.
            if !producedActivity, messages.last?.role == .user {
                messages.removeLast()
                streamingText = ""
                isStreaming = false
                walkAway.end(finished: false, why: "the first step failed: asked again as a plain turn")
                await send(displayText: displayText, modelText: displayText, systemPrompt: systemPrompt)
                if webWithheld { noteWebWithheld() }   // ★ 1.10
                return didRetryWeb
            }
            // Brief AF2 — route the agentic error through the SAME honest banner as the
            // plain path (AD2). Previously this used the raw errorDescription, which
            // leaked a Cloudflare 502 HTML page verbatim into the banner.
            surface(error)
        }

        #if DEBUG
        do {
            let committed = messages.last.flatMap { $0.role == .assistant ? $0 : nil }
            GauntletTap.shared.endTurn(finalText: committed?.text, citations: committed?.citations, receipt: nil,
                                       thinking: "", lastError: lastError, isPartial: false)
        }
        #endif
        do {
            let committed = messages.last.flatMap { $0.role == .assistant && $0.id == streamingMessageID ? $0 : nil }
            let done = committed != nil && committed?.stopped == nil && !(committed?.text.isEmpty ?? true)
            if done { walkAway.markStreamDone() }
            walkAway.end(finished: done, why: walkAwayEndWhy ?? (done ? "finished" : committed == nil ? "no answer kept" : "ended early"))
            walkAwayEndWhy = nil
        }
        inflightCut = nil
        streamingText = ""
        isStreaming = false
        endTurnLimit()
        prefillNotice = nil   // a tool status line never outlives the turn
        if webWithheld { noteWebWithheld() }   // ★ 1.10 — the line under the answer (it flushes)
        flush()
        scheduleTitleGenerationIfNeeded()
        return didRetryWeb
    }

    // MARK: - Chat remembers (Parts B–D) — one Claude turn for every question

    /// What the Librarian hands a Claude turn: the question, the chat's opening and tool list, and — when the question
    /// needed something from the library — the material AirPad read for it (numbered after what the chat holds).
    struct ClaudeTurn {
        /// Review s67 1 — the chat's held entries as the library has them now, when an exchange holding them is left out.
        var heldTexts: [String: HeldText] = [:]
        var displayText: String
        var opening: String
        var web: Bool                                   // the chat lists the web tools
        var material = ""                               // this question's library material (sections + facts)
        var citations: [Message.Citation] = []          // the material's numbered entries
        /// Review fix 7 — what the chat already holds, by its chat-wide number: an answer may cite it.
        var heldCitations: [Message.Citation] = []
        var alwaysCiteIndices: Set<Int> = []
        var readReceipt: Message.ReadReceipt? = nil
        var reads: [ChatReadingRecord.Read] = []        // for the sidecar
        var packetReads: [CloudReadEntry] = []
        var pictures: [ModelPicture] = []
        var picturesAvailable: Int? = nil
        var documents: [ModelDocument] = []             // PDFs sent whole
        var files: [(ModelDocument, Bool)] = []         // every attached file, and whether it went whole
        var attachedFile: String? = nil
        var scopeNote: String? = nil
        var planContext: PlanContext? = nil
        var absenceGuard: AbsenceGuard? = nil
        var facts = ClaudeChat.TurnFacts()
        var deletedIDs: Set<String> = []                // review fix 13: ChatCopies.deleted (tombstones + this device's deletes)
        var onDevice: Set<String> = []                  // review fix R2-1: every entry id in this device's library
        var library: ClaudeLibraryTools? = nil          // Part D — runs search_library / read_entry
        var carryMaterial = true                        // ruling 4: "Continue without them" carries questions as typed
        /// ★ s68 — the entries Claude read by tool for the LAST answer that this message carries (held, not read anew).
        var carriedToolIDs: Set<String> = []
        /// ★ s68 — entries he took out that this message tells Claude about (recorded as in front of it: the Private rule).
        var takenOutIDs: [String] = []
        /// Part K — the entry the user chose with the plus for this question (pointed at by him: a match in it stops and
        /// asks; anything else AirPad gathered is left out).
        var chosenEntry: String? = nil
        /// The card's extra choices for coming back after a pause (ruling 4) are offered by the turn itself.
    }
    #if DEBUG
    /// Self-test seam (review fix 6): runs while the cost card "waits" (after the choice, before the re-check).
    static var debugWhileCardWaited: (@MainActor () async -> Void)? = nil
    /// Self-test seam (Part K): when set, a Claude chat turn sends nothing — the sealed request is kept here and this text is
    /// the answer (the rows read exactly what would have gone, with no network).
    static var debugCannedClaudeReply: String? = nil
    /// s68 — the answer streaming now (a self-test records a walk-away copy's step on it).
    var debugStreamingMessageID: UUID { streamingMessageID }
    static var debugSentDrafts: [CloudDraft] = []
    #endif
    /// When each chat's last Claude request went (the cache lasts 5 minutes from it, refreshed by each use).
    static var claudeCacheAt: [UUID: Date] = [:]
    /// Chat remembers — what the chat carried into its last Claude request (for "This chat is holding…" and the card).
    private(set) var lastCarry: ClaudeCarry? = nil

    func claudeCarry(deletedIDs: Set<String>, onDevice: Set<String>, heldTexts: [String: HeldText] = [:]) async -> ClaudeCarry {
        let privateIDs = Set(await CloudBoundary.privateEntries().map(\.id))
        let c = Self.claudeHistory(messages, record: ChatReading.shared.record(id), privateIDs: privateIDs, deletedIDs: deletedIDs,
                                   ledger: CloudLedger.shared, onDevice: onDevice, snapshot: asideSnapshot ?? { _ in nil }, heldTexts: heldTexts, chat: id)
        noteOlderVersion(c)
        return c
    }
    /// Review fix 15 — questions Claude got as typed because nothing records what they read (asked on an older version of
    /// AirPad): the transcript says so under each (worked out with each Claude carry; not saved).
    private(set) var olderVersionQuestions: Set<UUID> = []
    static let olderVersionNote = "Asked on an older version of AirPad"
    /// Part K (K4) — under an exchange left out of what goes to Claude (draft wording, T's).
    static let notSentNote = "Not sent to Claude: matched an entry marked Private"
    /// Is this message left out of what goes to Claude ("Continue without it")? Read from the sidecar.
    func isNotSentToClaude(_ m: UUID) -> Bool { ChatReading.shared.record(id)?.dropped?.contains(Self.notSentKey(m)) == true }
    private func noteOlderVersion(_ c: ClaudeCarry) {
        let ids = Set(c.olderVersionIDs)
        if ids != olderVersionQuestions { olderVersionQuestions = ids }
    }

    func sendClaudeChat(_ turn: ClaudeTurn) async {
        var t = turn   // Part K (K2) — what the Private check leaves out of this turn is taken out of it here
        guard !t.displayText.isEmpty, !isStreaming else { return }
        let route = ModelRouter.active
        guard case .anthropic(let cloudModel) = route else { return }
        lastError = nil
        privateStop = nil
        let priorTurns = messages
        let userID = UUID()
        let turnStart = Date().timeIntervalSince1970   // review fix fx3 #5 — what this turn reads is read from now on (not at its end)
        var full = ClaudeChat.message(material: t.material, turnLine: ClaudeChat.turnLine(t.facts), question: t.displayText)
        // Every Claude question keeps the exact text it sent (`modelText`): a later request carries it byte for byte.
        var userTurn = Message(id: userID, role: .user, text: t.displayText, modelText: full)
        if let attached = t.pictures.first(where: { $0.origin == .attached }) {
            userTurn.pictures = [PictureNote(attached)]
            userTurn.attachedThumb = PictureKit.thumbnail(attached, maxEdge: 240)
        }
        userTurn.attachedFile = t.attachedFile
        messages.append(userTurn)
        ChatReading.shared.noteQuestion(chat: id, question: userID, reads: t.reads, pictures: t.pictures, files: t.files)
        CloudLedger.shared.notePacket(userID, nodeIDs: t.packetReads.map(\.nodeID))
        (t.library as? ClaudeLibraryRunner)?.begin(question: userID)   // s68 step 13 — the "Left out … marked Private" line's record
        pendingUser = nil
        isStreaming = true
        streamingScopeNote = t.scopeNote
        filterAllowed = WebGrounding.urls(in: t.displayText)
        answerFilter = WebAnswerFilter(allowed: filterAllowed)
        beginAnswerStream(candidates: t.citations, keepUnplaced: true)
        streamingThinking = ""
        streamingMessageID = UUID()
        ModelRouter.lastAnswerSource = nil
        // s68 — a message carrying only what Claude read for the last answer reads nothing new: not a library turn by itself
        // (review s67 4's rule for held entries; an answer citing them is still the library's, `citesLibrary`).
        func readsNew(_ t: ClaudeTurn) -> Bool {
            !t.material.isEmpty && (t.carriedToolIDs.isEmpty || !t.files.isEmpty || t.packetReads.contains { !t.carriedToolIDs.contains($0.nodeID) })
        }
        var libraryTurn = readsNew(t) || t.pictures.contains { $0.origin == .entry }
        let walkAway = WalkAway.beginTurn(session: self, messageID: streamingMessageID, route: route, path: "Claude chat")
        let privateIDs = Set(await CloudBoundary.privateEntries().map(\.id))
        #if DEBUG
        let ceiling = Self.debugClaudeCeilingTokens ?? Self.claudeCeilingTokens   // the s67 Part C rows
        #else
        let ceiling = Self.claudeCeilingTokens
        #endif
        let stickyBefore = Set((ChatReading.shared.record(id)?.setAside ?? []).compactMap {
            $0.hasPrefix(Self.claudeAsidePrefix) ? UUID(uuidString: String($0.dropFirst(Self.claudeAsidePrefix.count))) : nil })
        var carry = Self.claudeHistory(priorTurns, record: ChatReading.shared.record(id), privateIDs: privateIDs,
                                       deletedIDs: t.deletedIDs, ledger: CloudLedger.shared, onDevice: t.onDevice, snapshot: asideSnapshot ?? { _ in nil },
                                       ceilingTokens: ceiling, heldTexts: t.heldTexts, chat: id)
        if !carry.newAsideLines.isEmpty { ChatReading.shared.noteAsideLines(chat: id, carry.newAsideLines) }   // R2-4
        // ★ Part C fix (s67) — what the ceiling set aside is remembered (sticky) and said in the chat only when the request
        // goes with what the chat read (below, after the card and the re-check), never on Cancel or "Continue without them".
        // Until then the re-check builds from the record AS IF it were written (`asidePlanned`), as it did when it was written
        // here, so every request is byte for byte what it was.
        // ★ s68 (review of 7d96697c) — built from the LIVE record when the re-check runs, never a copy taken here: between
        // here and the re-check the first seal's `adopt` writes the carried cuts (R3-6) and another device's changes may merge
        // in; the copy missed both, so the rebuild carried a cut packet uncut (rescanned, so nothing leaked, but the request
        // then depended on the scan cutting it again). Only the planned set-aside is laid over it.
        let plannedAside = carry.newlySetAside.isEmpty ? nil : carry.setAside
        func asidePlanned() -> ChatReadingRecord? {
            guard var r = ChatReading.shared.record(id), let planned = plannedAside else { return ChatReading.shared.record(id) }
            let ids = Self.claudeAsideIDs(r, setAside: planned)
            r.setAside = ids.isEmpty ? nil : ids
            return r
        }
        var cardChoice: PlanCard.Choice? = nil
        noteOlderVersion(carry)
        if !t.carryMaterial {
            // Ruling 4, "Continue without them": the questions as typed and the answers; nothing the chat read goes.
            carry.turns = carry.turns.map { $0.role == "user" ? CloudDraft.Turn(role: "user", content: $0.typed.first ?? $0.content, typed: $0.typed, sourceIDs: $0.sourceIDs) : $0 }
            carry.readEntries = []
        }
        // ★ Review fix 7 / R2-6 — valid citations: this question's new material and the held material actually in THIS request
        // (narrowed again below after "Continue without them" or the re-check's rebuild).
        var library = t.citations + Self.heldInRequest(t.heldCitations, carry: carry, bare: !t.carryMaterial, newMaterial: t.citations)
        walkAway.candidates = library
        lastCarry = carry
        let history = carry.turns.map { ["role": $0.role, "content": $0.content] }
        let maxTokens = ModelProfile.profile(for: route).answerCap(AnswerCap.route(question: t.displayText, library: libraryTurn), think: false) ?? 4_096
        toolRunaway = RunawayGuard()
        armTurnLimit()
        #if DEBUG
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: t.opening, history: history,
                                     userContent: full, numCtx: ModelRouter.contextWindowTokens)
        GauntletTap.shared.notePath("claude-chat")
        WebTrace.shared.beginTurn(t.displayText)
        WebTrace.shared.note("plan", ["path": "claude-chat", "material": !t.material.isEmpty])
        #endif
        let webOn = t.web && WebSearchBackend.isEnabled && WebSearchBackend.hasKey
        let executor: ToolExecutor? = webOn ? WebSearchBackend.make() : nil
        var usage = AnthropicClient.Usage()
        var answeredBy = cloudModel
        var shownActivities = 0
        var state: ClaudeLoopState? = nil
        var finalAnswer: String? = nil
        var record = AnthropicClient.TurnRecord()
        /// s68 — the step's reply is already in the loop's usage (`advance` took it): the catch must not add it again.
        var recordCounted = false
        var readEntries = carry.readEntries
        for r in t.packetReads where !readEntries.contains(where: { $0.nodeID == r.nodeID }) { readEntries.append(r) }

        func showActivities(_ st: ClaudeLoopState) {
            while shownActivities < st.activities.count {
                let a = st.activities[shownActivities]
                messages.append(Message(role: .activity, text: a.label, activity: a))
                shownActivities += 1
            }
        }
        /// Library candidates first (their chat-wide numbers), then the web results, numbered after them.
        func candidates(_ st: ClaudeLoopState?) -> [Message.Citation] {
            // s68 (step 5 item 3) — an entry Claude read again by tool for this answer is a source "read in full", not "read
            // earlier": its read_entry chip wins over the held one of the same number.
            let fresh = Set((st?.found ?? []).compactMap { $0.nodeID == nil ? nil : $0.index })
            return library.filter { !fresh.contains($0.index) } + (st?.found ?? [])
        }

        do {
            try Self.checkStoppedBeforeSending()   // ★ fix-up 3 (9) — stopped during the library read: nothing is sent
            // ★ Part K (K2) — what AirPad gathered by itself and the check catches (a first-pass pick's block, a picture of
            // one, a carried packet's entry, a carried entry picture) is left out, the rebuilt request is checked again, and
            // the rest goes; the answer says so under it. Anything the user attached or pointed at stops and asks (K3).
            let carriedReads = carry.readEntries
            let chatTyped = priorTurns.filter { $0.role == .user && ($0.chatID == nil || $0.chatID == id) }.map(\.text)   // ★ amend 12-28e
            func makeDraft(_ w: PrivateWork, listed: [CloudReadEntry]? = nil) -> CloudDraft {
                var rd = listed ?? carriedReads
                for r in w.packetReads where !rd.contains(where: { $0.nodeID == r.nodeID }) { rd.append(r) }
                var d = CloudDraft(model: cloudModel, system: t.opening, messages: CloudDraft.alternating(w.carry + [w.lastTurn]),
                                   maxTokens: maxTokens, typedQuestion: t.displayText, readEntries: rd)
                d.pictures = w.pictures
                d.documents = t.documents
                d.tools = .chat(web: t.web)
                d.carries = true
                d.chatTyped = chatTyped   // K5a — his typing in this chat, carried or not
                return d
            }
            var work = PrivateWork(carry: carry.turns, material: t.material, facts: t.facts, question: t.displayText, pictures: t.pictures,
                                   citations: t.citations, packetReads: t.packetReads, reads: t.reads, chosenEntry: t.chosenEntry,
                                   materialIsFile: !t.files.isEmpty)
            work.fileQuestions = Set((ChatReading.shared.record(id)?.questions ?? [])
                .filter { ($0.files ?? []).contains { !$0.whole } }.compactMap { UUID(uuidString: $0.id) })
            var leftOut: [CloudBoundary.Hit] = []
            /// Takes what the check left out into the turn: the question's saved text, its sidecar record and what it lists.
            func adopt(_ w: PrivateWork, _ hits: [CloudBoundary.Hit]) {
                work = w   // what the next re-check starts from (the bare carry after "Continue without them", too)
                guard !hits.isEmpty else { return }
                leftOut = hits
                // ★ Review fix R3-6 — a carried packet's cut is kept: later requests carry it cut, silently.
                for c in w.carriedCuts { ChatReading.shared.noteCarriedCut(chat: id, question: c.question, number: c.number) }
                t.material = w.material; t.facts = w.facts; t.pictures = w.pictures; t.citations = w.citations
                t.readReceipt = Self.receiptAfterLeftOut(t.readReceipt, before: t.reads, after: w.reads, kept: w.packetReads)   // walk fix g1
                t.packetReads = w.packetReads; t.reads = w.reads
                carry.turns = w.carry
                lastCarry = carry
                full = w.full
                if let u = messages.firstIndex(where: { $0.id == userID }) { messages[u].modelText = full }
                ChatReading.shared.noteQuestion(chat: id, question: userID, reads: t.reads, pictures: t.pictures, files: t.files)
                CloudLedger.shared.notePacket(userID, nodeIDs: t.packetReads.map(\.nodeID))
                libraryTurn = readsNew(t) || t.pictures.contains { $0.origin == .entry }
                library = t.citations + Self.heldInRequest(t.heldCitations, carry: carry, bare: !t.carryMaterial, newMaterial: t.citations)
                walkAway.candidates = library
                readEntries = carriedReads
                for r in t.packetReads where !readEntries.contains(where: { $0.nodeID == r.nodeID }) { readEntries.append(r) }
                beginAnswerStream(candidates: t.citations, keepUnplaced: true)
            }
            let first = try await Self.sealDropping(work, make: { makeDraft($0) })
            adopt(first.work, first.leftOut)
            var draft = first.sealed.draft
            let sealed = first.sealed
            // The cost before sending, knowing the cache: the carried front at the read price while it's warm.
            let warm = Self.claudeCacheAt[id].map { Date().timeIntervalSince($0) < ClaudePrices.cacheLifetime } ?? false
            let likely = webOn && (WebGrounding.isFactualQuestion(t.displayText) || WebGrounding.asksCurrentState(t.displayText)
                || WebGrounding.isTimeSensitive(t.displayText) || LibrarianState.looksLikeSearchIntent(t.displayText))
            func estimateOf(_ s: SealedCloudRequest, noCache: Bool) -> CostEstimate {
                var e = CostEstimate.of(s, typicalAnswer: CostEstimate.typicalAnswer(library: libraryTurn))
                    .withCache(carriedTokens: noCache ? 0 : CostEstimate.carriedTokens(s), warm: noCache ? false : warm)
                if webOn { e = e.withSearch(.ownKey, likely: likely) }
                return e
            }
            let estimate = estimateOf(sealed, noCache: false)
            lastEstimate = estimate
            LibRec.set("plan", .row([("estInputTokens", .int(estimate.inputTokens)), ("estPictureTokens", .int(estimate.pictureTokens)),
                                     ("carriedTokens", .int(estimate.carriedTokens)), ("cachedTokens", .int(estimate.cachedTokens)),
                                     ("aboutMicroUSD", .int(Int((estimate.aboutUSD ?? -1) * 1_000_000))),
                                     ("upToMicroUSD", .int(Int((estimate.upToUSD ?? -1) * 1_000_000))),
                                     ("shown", .bool(PlanCard.showsForClaude(estimate)))]))
            // Ruling 1 / fix-up 1 (B1) — a question that brings in nothing new shows no card unless it would cost more than
            // the user's line (also under "Always show me the card": nothing new is read).
            let nothingNew = t.material.isEmpty && t.pictures.isEmpty && t.documents.isEmpty
            let shows = nothingNew ? PlanCard.showsForClaude(estimate, mode: .aboveLine) : PlanCard.showsForClaude(estimate)
            var sealedToSend = sealed
            if shows {
                var card = PlanCard(cloud: true, modelName: ClaudeCatalog.shared.name(for: cloudModel),
                                    headline: PlanCard.headline(entries: t.packetReads.count, range: t.planContext?.rangeLabel,
                                                                rangeTotal: t.planContext?.rangeTotal, pictures: t.pictures.count,
                                                                cost: estimate.line ?? "cost unknown", filePages: estimate.documentPages),
                                    why: PlanCard.why(estimate), scope: t.scopeNote, estimate: estimate,
                                    entries: t.packetReads, pictures: t.pictures.count, readAllMinutes: nil)
                // Ruling 4 — back to a chat after a pause, over the line: bring back what it read, or go on without it.
                let comingBack = !warm && t.carryMaterial && !carry.readEntries.isEmpty
                if comingBack {
                    card.sendLabel = PlanCard.bringBackPrefix + " · " + (estimate.line ?? "cost unknown")
                    card.offersWithout = true
                    card.withoutLabelText = PlanCard.continueWithout
                } else {
                    card.offersWithout = false
                }
                turnWatchdog?.cancel()
                walkAway.waitingAtCard = true
                let choice = await awaitPlan(card)
                cardChoice = choice
                walkAway.waitingAtCard = false
                if choice == .cancel || Task.isCancelled {
                    if stopRequest == nil { stopRequest = .notSent; walkAwayEndWhy = "cancelled on the plan card" }
                    throw CancellationError()
                }
                if choice == .withoutLibrary {
                    // "Continue without them": the conversation as typed and answered, this question's material kept.
                    let bare = carry.turns.map { $0.role == "user" ? CloudDraft.Turn(role: "user", content: $0.typed.first ?? $0.content, typed: $0.typed, sourceIDs: $0.sourceIDs) : $0 }
                    var w2 = work
                    w2.carry = bare
                    let second = try await Self.sealDropping(w2, make: { makeDraft($0, listed: []) })
                    adopt(second.work, leftOut + second.leftOut)
                    sealedToSend = second.sealed
                    draft = sealedToSend.draft
                    lastEstimate = CostEstimate.of(sealedToSend, typicalAnswer: CostEstimate.typicalAnswer(library: libraryTurn))
                        .withCache(carriedTokens: 0, warm: false)
                    library = t.citations   // R2-6 — nothing the chat held is in this request
                    walkAway.candidates = library
                    LibRec.set("planChoice", .token("continueWithout"))
                }
                rearmTurnLimit()
                // ★ Review fix 6 — the card may have waited minutes: the request is checked again against the Private set as
                // it is NOW. Something marked Private meanwhile → the carry is rebuilt as the boundary builds it (that
                // exchange and everything after out) and sealed again; this question's own reading → nothing is sent.
                // ★ Review fix R2-7 — the rebuild uses the UNION of the Private set at card time and now, so the request can
                // only shrink: an entry un-marked while the card waited doesn't bring its left-out exchanges back (more sent
                // than the card showed). If it shrank, the estimate behind the cost line is the rebuilt request's.
                #if DEBUG
                if let hook = Self.debugWhileCardWaited { await hook() }
                #endif
                let nowPrivate = Set(await CloudBoundary.privateEntries().map(\.id))
                let unionPrivate = privateIDs.union(nowPrivate)
                if unionPrivate != privateIDs {
                    // Part K — an entry this question read, marked Private while the card waited: left out like any other
                    // pick of AirPad's (its block and its pictures), unless the user chose it with the plus (then: stop).
                    var waited: [CloudBoundary.Hit] = []
                    for id in Set(work.packetReads.map(\.nodeID) + work.pictures.compactMap(\.nodeID)) where nowPrivate.contains(id) {
                        let hit = CloudBoundary.Hit(rule: .readEntry, place: .thisTurn, entryID: id,
                                                    entryTitle: await CloudBoundary.privateEntries().first { $0.id == id }?.title)
                        guard id != work.chosenEntry else { throw CloudBoundaryError.privateContent(hit) }
                        work.removeEntry(id)
                        PrivateCheckLog.note(.leftOut, hit)
                        waited.append(hit)
                    }
                    var fresh = Self.claudeHistory(priorTurns, record: asidePlanned(), privateIDs: unionPrivate,
                                                   deletedIDs: t.deletedIDs, ledger: CloudLedger.shared, onDevice: t.onDevice, snapshot: asideSnapshot ?? { _ in nil },
                                                   ceilingTokens: ceiling, heldTexts: t.heldTexts, chat: id)
                    let bareNow = !t.carryMaterial || choice == .withoutLibrary
                    if bareNow {
                        fresh.turns = fresh.turns.map { $0.role == "user" ? CloudDraft.Turn(role: "user", content: $0.typed.first ?? $0.content, typed: $0.typed, sourceIDs: $0.sourceIDs) : $0 }
                        fresh.readEntries = []
                    }
                    if !fresh.newAsideLines.isEmpty { ChatReading.shared.noteAsideLines(chat: id, fresh.newAsideLines) }   // R2-4
                    carry = fresh
                    lastCarry = fresh
                    var w3 = work
                    w3.carry = fresh.turns
                    let freshReads = fresh.readEntries
                    let third = try await Self.sealDropping(w3, make: { makeDraft($0, listed: freshReads) })
                    adopt(third.work, leftOut + waited + third.leftOut)
                    sealedToSend = third.sealed
                    readEntries = sealedToSend.draft.readEntries
                    lastEstimate = estimateOf(sealedToSend, noCache: choice == .withoutLibrary)   // R2-7 — priced as it goes
                    library = t.citations + Self.heldInRequest(t.heldCitations, carry: fresh, bare: bareNow, newMaterial: t.citations)   // R2-6
                    walkAway.candidates = library
                    LibRec.set("recheckedAfterCard", .bool(true))
                } else {
                    let again = try await Self.sealDropping(work, make: { makeDraft($0, listed: sealedToSend.draft.readEntries) })   // the scan again, with the marks as they are now
                    adopt(again.work, leftOut + again.leftOut)
                    sealedToSend = again.sealed
                }
            }
            // ★ Part C fix (s67) — the request goes now. With what the chat read ("Bring back…", a plain send, no card): the
            // set-aside of the carry that is sent becomes sticky and the line says so, once; bare (as typed): neither.
            do {
                let newly = carry.setAside.filter { !stickyBefore.contains($0) }
                if t.carryMaterial, cardChoice != .withoutLibrary, !newly.isEmpty {
                    noteClaudeSetAside(carry, newly: newly, model: cloudModel, before: userID)
                }
            }
            ModelRouter.lastAnswerSource = .init(route: .server, model: ChatProvenance.cloudTag(cloudModel))
            // Part D — the card part-way through an answer (Part 0 item 4): a read that would take the turn over the line
            // waits for the user's choice; nothing sends by itself, and nothing is handed over while it waits.
            if let lib = t.library as? ClaudeLibraryRunner {
                lib.spentUSD = lastEstimate?.aboutUSD ?? 0
                if PlanCard.autoChoice == nil {
                    lib.askCard = { [weak self] title, cost in
                        guard let self else { return .cancel }
                        let card = PlanCard(cloud: true, modelName: ClaudeCatalog.shared.name(for: cloudModel),
                                            headline: "Read \u{201C}\(title)\u{201D} · about \(CostEstimate.money(cost))",
                                            why: "Claude asked to read this part-way through the answer, and it would take the question over your cost line of \(CostEstimate.money(ClaudeHand.costLine)).",
                                            scope: nil, estimate: nil, entries: [], pictures: 0, readAllMinutes: nil,
                                            offersWithout: true, sendLabel: "Read it", withoutLabelText: "Answer with what it has", cancelLabel: "Stop")
                        self.turnWatchdog?.cancel()
                        walkAway.waitingAtCard = true
                        let c = await self.awaitPlan(card)
                        walkAway.waitingAtCard = false
                        self.rearmTurnLimit()
                        return c
                    }
                }
            }
            // ★ Review s67 5 — before it goes: what this request puts in front of Claude (its reading, the held material it
            // carries, and what the exchanges it carries had in front of them), in the chat's reading record.
            do {
                let userIDs = Set(priorTurns.filter { $0.role == .user }.map(\.id))
                let carriedQs = carry.turns.flatMap(\.sourceIDs).filter(userIDs.contains)
                var ids = Set(readEntries.map(\.nodeID)).union(t.reads.map(\.id)).union(t.packetReads.map(\.nodeID))
                ids.formUnion(t.pictures.compactMap(\.nodeID))
                ids.formUnion(t.takenOutIDs)   // s68 — the take-out note names it: marked Private later, this exchange is left out
                ids.formUnion(ChatReading.shared.inFront(chat: id, carrying: carriedQs,
                                                         order: priorTurns.filter { $0.role == .user }.map(\.id)))
                ChatReading.shared.noteInFront(chat: id, question: userID, ids: ids)
            }
            var st = ClaudeLoopState(sealed: sealedToSend, runner: .ownKey, question: t.displayText)
            st.allowed = filterAllowed
            // Fix 10 — never a number the chat used before (also one in an exchange left out).
            st.numberBase = max(carry.maxNumber, (t.citations.map(\.index).max() ?? 0), ChatReading.shared.maxNumber(id))
            st.library = t.library
            st.webListed = t.web
            st.webOn = webOn
            state = st
            var step = 0
            while finalAnswer == nil {
                step += 1
                beginAnswerStream(candidates: candidates(st), keepUnplaced: true)
                #if DEBUG
                if let canned = Self.debugCannedClaudeReply { Self.debugSentDrafts.append(st.sealed.draft); finalAnswer = canned; break }
                #endif
                if let recipe = WalkAway.claudeRecipe(st.sealed) {
                    walkAway.offerStep(recipe, next: Self.claudeContinuation(st.handedOver(shown: st.activities.count), executor: executor,
                                                                             messageID: streamingMessageID, library: library,
                                                                             leftOut: leftOut.filter { $0.rule != .listing }.map { $0.entryID ?? "" }))
                }
                record = AnthropicClient.TurnRecord()
                recordCounted = false
                var reply: ClaudeReply? = nil
                Self.claudeCacheAt[id] = Date()
                for try await ev in AnthropicClient.streamBlocks(st.sealed, record: record) {
                    switch ev {
                    case .text(let x):
                        if prefillNotice != nil { prefillNotice = nil }
                        appendAnswerDelta(x)
                        walkAway.progress(chars: streamingText.count)
                        #if DEBUG
                        await debugMidTurnPoint()
                        #endif
                        if toolRunaway.feed(x) { walkAwayEndWhy = walkAwayEndWhy ?? "the loop guard"; stopRequest = stopRequest ?? .tooLong }
                    case .toolStarted(let name, _):
                        prefillNotice = Self.toolStatus(name, [:]) ?? "Looking it up…"
                        beginAnswerStream(candidates: candidates(st), keepUnplaced: true)
                    case .searchResults:
                        break
                    case .reply(let r):
                        reply = r
                    }
                    if stopRequest != nil { break }
                }
                if stopRequest != nil { throw CancellationError() }
                guard let reply, reply.complete else { throw CloudError.badResponse }
                walkAway.stepDone()
                if reply.stopReason == "max_tokens" {
                    walkAwayEndWhy = walkAwayEndWhy ?? "the answer cap (\(maxTokens) tokens)"
                    stopRequest = stopRequest ?? .tooLong
                }
                #if DEBUG
                WebTrace.shared.note("step", ["step": step, "stop": reply.stopReason ?? "", "blocks": reply.blocks.map { ($0["type"] as? String) ?? "?" },
                                              "toolUses": reply.toolUses.map(\.name)])
                #endif
                let (next, outcome) = try await st.advance(reply, executor: executor, background: false,
                                                           onStatus: { [weak self] line in self?.prefillNotice = line })
                st = next
                state = st
                recordCounted = true
                showActivities(st)
                filterAllowed = st.allowed
                if answerFilter != nil { answerFilter = WebAnswerFilter(allowed: filterAllowed) }
                switch outcome {
                case .answer(let a): finalAnswer = a
                case .request(let n): st = n; state = n
                }
                if stopRequest != nil { break }
            }
            walkAway.markStreamDone()
            usage = st.usage
            if !st.model.isEmpty { answeredBy = st.model }
            if (t.library as? ClaudeLibraryRunner)?.stoppedAtCard == true { stopRequest = stopRequest ?? .user }
            if stopRequest == nil, (finalAnswer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw CloudError.badResponse }
            // Part D — what Claude read with its tools is kept with the question, for the next message to carry.
            let now = Date().timeIntervalSince1970
            // Part K (K2) — what the check left out of this answer's requests (its first-pass reading, pictures, a carried
            // packet's entry, a tool's result): recorded with the question, for the quiet line under the answer.
            let leftOutIDs = (leftOut + st.leftOut).filter { $0.rule != .listing }.map { $0.entryID ?? "" }
            if !leftOutIDs.isEmpty { ChatReading.shared.noteLeftOut(chat: id, question: userID, entries: leftOutIDs) }
            ChatReading.shared.noteToolReads(chat: id, question: userID, reads: st.libraryCitations.compactMap { c in
                c.nodeID.map { ChatReadingRecord.Read(id: $0, whole: true, n: c.index, at: Self.fx3ReadTime(turnStart, now), mod: nil) }
            })
            let cands = candidates(st)
            var n = CitationNumberer(candidates: cands, keepUnplaced: true)
            n.feed(WebAnswerFilter.apply(Self.stripThinkTags(finalAnswer ?? ""), allowed: st.allowed))
            n.settleAll()
            var r = n.result(alwaysInclude: t.alwaysCiteIndices)
            var text = r.text
            var guarded: [Message.Citation]? = nil
            if let g = t.absenceGuard, stopRequest == nil, let found = g.apply(to: text) { text = found.text; guarded = found.citations }
            if !text.isEmpty {
                // A title named in the answer with no mark still gets its chip (as on the other routes).
                if r.citations.isEmpty, guarded == nil, case let titled = (library + st.libraryCitations).filter({ Self.titleMentioned($0.title, in: text) }), !titled.isEmpty {
                    r = n.result(alwaysInclude: Set(titled.map(\.index)))
                }
                if let guarded { r.citations = guarded }
                let webUsed = !st.links.isEmpty
                let line = webUsed || !libraryTurn
                    ? WebGrounding.answerNote(question: t.displayText, searchRan: st.searched || st.fetched || webUsed,
                                              resultCount: st.links.count, citedCount: r.citations.filter { $0.url != nil }.count,
                                              rateLimited: false, supported: nil) : nil
                // Review fix 7 — an answer citing what the chat holds is from the library, not general knowledge.
                let citesLibrary = r.citations.contains { $0.nodeID != nil }
                // Review s67 4 — carrying held entries alone doesn't make an answer the library's ("What's the capital of
                // France?" in a chat holding two entries keeps its label); citing one does (`citesLibrary`).
                let general = line != nil && !libraryTurn && st.libraryCitations.isEmpty && !citesLibrary
                var answer = Message(id: streamingMessageID, role: .assistant, text: text,
                                     citations: r.citations.isEmpty ? nil : r.citations,
                                     readReceipt: Self.receiptWithToolReads(libraryTurn ? t.readReceipt : nil,
                                                                            tool: Self.newToolReads(st.libraryReads, turn: t)),
                                     generalKnowledge: general ? true : nil)
                answer.provenance = Self.answerProvenance(web: webUsed, library: libraryTurn || !st.libraryCitations.isEmpty || citesLibrary)
                if general, line?.dated == true { answer.datedKnowledge = true }
                if general, line?.unconfirmed == true { answer.searchUnconfirmed = true }
                answer.webSources = Self.carriedSources(st.links, cited: r.citations)
                if !t.pictures.isEmpty { answer.pictures = t.pictures.map(PictureNote.init); answer.picturesAvailable = t.picturesAvailable }
                answer.stopped = stopRequest
                messages.append(answer)
                // The numbers the answer shows → the numbers in the material it was written from (carried answers keep
                // pointing at the right entry).
                var marks: [Int: Int] = [:]
                for c in r.citations where c.nodeID != nil {
                    if let raw = cands.first(where: { $0.nodeID == c.nodeID })?.index { marks[c.index] = raw }
                }
                ChatReading.shared.noteAnswer(chat: id, question: userID, answer: answer.id, marks: marks)
                #if DEBUG
                GauntletTap.shared.noteValue("provenance", answer.provenance?.caption ?? "none")
                #endif
            } else if let stop = stopRequest {
                var kept = Message(id: streamingMessageID, role: .assistant, text: "", readReceipt: stop == .notSent ? nil : t.readReceipt)
                kept.provenance = Self.answerProvenance(web: false, library: libraryTurn || !st.libraryCitations.isEmpty)   // s66 fix 4
                kept.stopped = stop
                messages.append(kept)
                if stop == .notSent { ChatReading.shared.forgetUnsent(chat: id, question: userID) }   // walk fix g3
            }
        } catch {
            settleAnswer()
            if let st = state { usage = st.usage; showActivities(st) }
            // ★ s68 — an answer stopped part-way (left the app, stopped, cut short) keeps what Claude read by tool so far with
            // its question (the walk-away copy replaces it with the whole list if it finishes the answer).
            if let st = state, !st.libraryCitations.isEmpty {
                let now = Date().timeIntervalSince1970
                ChatReading.shared.noteToolReads(chat: id, question: userID, reads: st.libraryCitations.compactMap { c in
                    c.nodeID.map { ChatReadingRecord.Read(id: $0, whole: true, n: c.index, at: Self.fx3ReadTime(turnStart, now), mod: nil) }
                })
            }
            // The request cut short (or refused) is counted from its record; one whose reply the loop already took is not
            // counted twice (s68: an empty final answer threw after `advance`, and its request was added again here).
            if !recordCounted { usage = usage.adding(record.usage) }
            if stopRequest == nil || !(error is CancellationError) { walkAwayEndWhy = walkAwayEndWhy ?? "error: \(WalkAway.describe(error))" }
            let r = numberer.result()
            let partial = WebAnswerFilter.apply(r.text, allowed: filterAllowed).trimmingCharacters(in: .whitespacesAndNewlines)
            if let stop = stopRequest {
                var kept = Message(id: streamingMessageID, role: .assistant, text: partial,
                                   citations: partial.isEmpty || r.citations.isEmpty ? nil : r.citations,
                                   readReceipt: stop == .notSent ? nil : t.readReceipt)
                kept.provenance = Self.answerProvenance(web: !(state?.links.isEmpty ?? true),
                                                        library: libraryTurn || !(state?.libraryCitations.isEmpty ?? true))   // s66 fix 4
                kept.stopped = stop
                messages.append(kept)
                if stop == .notSent { ChatReading.shared.forgetUnsent(chat: id, question: userID) }   // walk fix g3
            } else if !partial.isEmpty {
                var kept = Message(id: streamingMessageID, role: .assistant, text: partial, isPartial: true)
                kept.provenance = Self.answerProvenance(web: false, library: libraryTurn || !(state?.libraryCitations.isEmpty ?? true))   // s66 fix 4
                messages.append(kept)
            } else {
                surface(error)
            }
        }
        if (t.library as? ClaudeLibraryRunner)?.reachedWhileOff == true { appendLibraryOffNotice() }
        // ★ s68 — an entry he took out, read again because he asked for it back (Claude's read_entry after its offer, or the
        // plus): the chat holds it again from here (before, the take-out stood forever, so the re-read lasted one answer and
        // was cut after). AirPad's own first pass matching it does not bring it back (that is T's to rule: listed).
        do {
            var readAgain = Set((state?.libraryReads ?? []).map(\.nodeID))
            if let c = t.chosenEntry, t.reads.contains(where: { $0.id == c && $0.whole }) { readAgain.insert(c) }
            for e in readAgain where ChatReading.shared.record(id)?.dropped?.contains("entry:" + e) == true {
                ChatReading.shared.undrop(chat: id, key: "entry:" + e)
            }
        }
        // ★ Review s67 5 — and what it read by tool and its answer cites.
        do {
            var ids = Set((state?.libraryReads ?? []).map(\.nodeID))
            if let a = messages.last(where: { $0.role == .assistant && $0.id == streamingMessageID }) { ids.formUnion((a.citations ?? []).compactMap(\.nodeID)) }
            if !ids.isEmpty { ChatReading.shared.noteInFront(chat: id, question: userID, ids: ids) }
        }
        if usage.inputTokens + usage.outputTokens > 0 {
            CloudSpend.record(usage, model: answeredBy)
            if let committed = messages.last(where: { $0.role == .assistant && $0.id == streamingMessageID }) {
                // ★ s68 (review of the cost line) — a step the walk-away copy ran (or delivered) before this write recorded its
                // own requests on this answer already (`recordBackgroundUsage`, `walkAwayDeliver`); this write ADDS the turn's
                // own requests to them instead of replacing them, so the line sums every request sent, once each (the
                // copy's requests are other requests: it sends each step again). The day's spend keeps its own records.
                let prior = CloudLedger.shared.answer(committed.id)
                let lineUsage = prior.map { $0.usage.adding(usage) } ?? usage
                var priorReads = prior?.readEntries ?? []
                priorReads.removeAll { r in Self.answerReads(t, tool: state?.libraryReads ?? []).contains { $0.nodeID == r.nodeID } }
                CloudLedger.shared.recordAnswer(committed.id, CloudAnswerInfo(
                    model: answeredBy, usage: lineUsage, estimateUSD: ClaudePrices.estimate(lineUsage, model: answeredBy),
                    priceTableDate: ClaudePrices.asOf,
                    // Part L (L3) — what AirPad sent, then what Claude asked for that AirPad hadn't sent (once each): the
                    // footer's list; Claude's asks also show as "Read an entry: “title”" rows under it.
                    // ★ s68 (T's check, steps 3–5) — "What it read" is what was read for THIS answer (AirPad's new reading and
                    // Claude's own reads); the entries the chat already held that the request carried are counted apart
                    // (`heldEntries`: "· the N entries this chat holds"). Before: the carried tool reads of the last answer
                    // counted as read for this one (step 4: "What it read (6)" for 2 read and 4 held).
                    readEntries: Self.answerReads(t, tool: state?.libraryReads ?? []) + priorReads,
                    historyTurns: history.count, droppedHistoryTurns: carry.dropped,
                    heldEntries: Self.answerHeld(t, carried: readEntries, tool: state?.libraryReads ?? [])))
            }
        }
        #if DEBUG
        do {
            let committed = messages.last.flatMap { $0.role == .assistant && $0.id == streamingMessageID ? $0 : nil }
            GauntletTap.shared.noteValue("stopped", committed?.stopped?.rawValue ?? "none")
            GauntletTap.shared.endTurn(finalText: committed?.text, citations: committed?.citations,
                                       receipt: committed?.readReceipt.map(ChatTranscript.readReceiptText),
                                       thinking: "", lastError: lastError, isPartial: committed?.isPartial == true)
        }
        #endif
        do {
            let committed = messages.last.flatMap { $0.role == .assistant && $0.id == streamingMessageID ? $0 : nil }
            let done = committed != nil && committed?.stopped == nil && committed?.isPartial != true && !(committed?.text.isEmpty ?? true)
            walkAway.end(finished: done, why: walkAwayEndWhy ?? (done ? "finished" : committed == nil ? "no answer kept" : "ended early with no stop"))
            walkAwayEndWhy = nil
        }
        inflightCut = nil
        streamingText = ""
        isStreaming = false
        endTurnLimit()
        prefillNotice = nil
        flush()
        scheduleTitleGenerationIfNeeded()
    }

    /// Walk-away — what follows a handed-over Claude search step: read the reply, run what it asks (no rerank while away),
    /// and either send the next step or deliver the answer.
    /// ★ Review fix R3-2 — `leftOut`: what the check left out of the first request (its entry ids); the steps' own are in the
    /// state. Both go with the answer, for the line under it; a stop while away is the Part K banner on return.
    static func claudeContinuation(_ state: ClaudeLoopState, executor: ToolExecutor?, messageID: UUID,
                                   library: [Message.Citation] = [], leftOut: [String] = []) -> WalkAway.StepContinuation {
        { data in
            guard let reply = ClaudeBlockAssembler.parse(data), reply.complete else { return .failed("the reply was cut short") }
            // Review #4 — each background step's cost is recorded as it comes back (a later step that fails can't lose it).
            Self.recordBackgroundUsage(reply.usage, model: reply.model.isEmpty ? state.sealed.draft.model : reply.model, messageID: messageID)
            do {
                let (next, outcome) = try await state.advance(reply, executor: executor, background: true)
                switch outcome {
                case .answer(let a):
                    let text = WebAnswerFilter.apply(a, allowed: next.allowed).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return .failed("Claude wrote no answer") }   // review #2
                    let ids = leftOut + next.leftOut.filter { $0.rule != .listing }.map { $0.entryID ?? "" }
                    return .answer(text: text, candidates: library + next.found,
                                   activities: next.activities, usage: nil, model: next.model, leftOut: ids, reads: next.libraryReads)
                case .request(let n):
                    guard let r = WalkAway.claudeRecipe(n.sealed) else { return .failed("no key") }
                    return .next(r, claudeContinuation(n, executor: executor, messageID: messageID, library: library, leftOut: leftOut))
                }
            } catch {
                if let e = error as? CloudBoundaryError, let hit = e.hit { return .stoppedPrivate(hit) }
                return .failed(WalkAway.describe(error))
            }
        }
    }

    /// A background search step's cost: the day's spend and the answer's own line (no new answer is counted).
    static func recordBackgroundUsage(_ u: AnthropicClient.Usage, model: String, messageID: UUID) {
        guard u.inputTokens + u.outputTokens > 0 else { return }
        CloudSpend.record(u, model: model, countsAnswer: false)
        if var info = CloudLedger.shared.answer(messageID) {
            info.usage = info.usage.adding(u)
            info.estimateUSD = ClaudePrices.estimate(info.usage, model: model)
            CloudLedger.shared.recordAnswer(messageID, info)
        } else {
            CloudLedger.shared.recordAnswer(messageID, CloudAnswerInfo(model: model, usage: u, estimateUSD: ClaudePrices.estimate(u, model: model),
                                                                       priceTableDate: ClaudePrices.asOf, readEntries: [], historyTurns: 0,
                                                                       droppedHistoryTurns: 0))
        }
    }

    /// Walk-away (step 5) — a server model's search loop between steps: the messages so far, the sources found.
    struct ServerLoopState: @unchecked Sendable {
        var working: [[String: Any]]
        let endpoint: String
        let model: String
        var links: [ToolLink]
        var steps: Int
        let tools: [[String: Any]]?
        let question: String
        var activities: [ToolActivity] = []
        /// Part A — everything the user typed in the chat (the Private check's exemption for the copy's searches).
        var ownWords: [String] = []
        /// ★ Fix-up 3 · 1.10 — this chat holds a Private entry in front of the model: no tools listed, no tool call run.
        var webWithheld = false
    }

    /// What follows a handed-over server search step: read the reply; tool calls → run them (the provider's results,
    /// social hosts out, no rerank while away), add them, and send the next step; else the answer.
    static func serverContinuation(_ state: ServerLoopState, executor: ToolExecutor) -> WalkAway.StepContinuation {
        { data in
            guard let turn = ModelRouter.parseAgentStep(data) else { return .failed("the reply was cut short") }
            var s = state
            if turn.toolCalls.isEmpty || s.steps >= 4 || s.webWithheld {
                // Review #3 — still asking for tools at the last step: the same line as on screen, never its preamble.
                let text = !turn.toolCalls.isEmpty && !s.webWithheld
                    ? "I reached the tool-step limit (5) for this question. Here's what I have so far — ask me to continue if you'd like."
                    : WebAnswerFilter.apply(stripThinkTags(turn.content), allowed: s.links.map(\.url) + WebGrounding.urls(in: s.question))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return .failed("the answer was empty") }
                return .answer(text: text, candidates: webCandidates(s.links), activities: s.activities, usage: nil, model: s.model)
            }
            s.working.append(["role": "assistant", "content": turn.content,
                              "tool_calls": turn.toolCalls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.argumentsJSON]] }])
            for call in turn.toolCalls {
                var content: String
                switch call.name {
                case AgentTools.webSearch:
                    var args = call.arguments
                    args["count"] = AppleWebQuery.requestCount
                    let result = await executor.execute(name: call.name, arguments: args, ownWords: s.ownWords)
                    let links = Array(WebGrounding.hostLinks(result.links).prefix(WebEvidence.hostWebBudget(model: s.model).topK))
                    s.activities.append(.init(icon: "magnifyingglass",
                                              label: result.notSentPrivate ? ToolResult.notSentRowLabel
                                                : links.isEmpty ? "Searched the web — nothing relevant" : "Searched the web",
                                              detail: call.arguments["query"] as? String, links: links, wordsBy: .model))
                    content = links.isEmpty ? result.textForModel : WebGrounding.packet(links, start: s.links.count, now: Date())
                    s.links += links
                case AgentTools.fetchURL:
                    let url = (call.arguments["url"] as? String) ?? ""
                    let result = await executor.execute(name: call.name, arguments: call.arguments, ownWords: s.ownWords)
                    s.activities.append(.init(icon: "doc.text", label: result.notSentPrivate ? ToolResult.notReadRowLabel
                                                : result.pageCut?.userLabel ?? "Fetched a page", detail: url, links: []))
                    let n = s.links.firstIndex { WebGrounding.normalize($0.url) == WebGrounding.normalize(url) }
                    content = result.failed || result.notSentPrivate ? result.textForModel
                        : WebGrounding.fetchedPage(index: n.map { $0 + 1 }, title: n.map { s.links[$0].title }, url: url, text: result.textForModel)
                            + (result.pageCut?.modelNote(canAskMore: true) ?? "")   // fix-up 3 · P3 item 5
                default:
                    content = "There is no tool called \(call.name)."
                }
                s.working.append(["role": "tool", "tool_call_id": call.id, "content": content])
            }
            s.steps += 1
            do {
                let req = try await ModelRouter.agentStepRequest(endpoint: s.endpoint, model: s.model, messages: s.working,
                                                                 tools: s.tools, reasoningOff: true)
                return .next(.init(route: .server, model: s.model, request: req, shownBody: nil, pictures: [], readEntries: []),
                             serverContinuation(s, executor: executor))
            } catch {
                return .failed(WalkAway.describe(error))
            }
        }
    }

    /// Brief AI4 refusal guard — does this answer read as the trained "I can't reach the
    /// live web" reflex rather than a real answer? Used ONLY to decide a single forced
    /// retry on an intent turn that made no tool call. Deliberately narrow: these phrases
    /// almost never appear in a genuine current-information answer (a turn that actually
    /// searched cites its live sources instead).
    static func looksLikeWebRefusal(_ text: String) -> Bool {
        let t = text.lowercased()
        let cues = ["access the internet", "access to the internet", "access the web",
                    "access real-time", "access to real-time", "browse the web",
                    "real-time data", "real-time information", "real time information",
                    "as of my training", "as of my last", "knowledge cutoff",
                    "my training data", "up-to-date information", "up to date information",
                    "don't have access to current", "do not have access to current"]
        return cues.contains { t.contains($0) }
    }

    /// Brief AF3 — the app-owned no-key state. When the user asks to search the web but
    /// no Brave key is configured, the APP answers in one line and NO model is invoked:
    /// the turn shows the user's message + a single assistant line whose tap opens
    /// Settings → Web search (`airpad-settings://websearch`, intercepted by
    /// `ChatTranscript`'s `openURL`). Persisted like any turn so it survives a resume.
    /// live-29 (1b) — a Library answer the APP writes (no model call): "nothing in your notes mentions X". Recorded like
    /// a Library turn (a 0/0 receipt → "No matching entries"), never sent back as a packet.
    /// Part C — a question that reached for the library while it was off for this chat: the app's notice under the
    /// answer (draft wording, T's), with the way to turn it on.
    static let libraryOffNoticeText = "That looks like it's in your library, and library access is off for this chat. Turn it on and I'll look."
    /// ★ Fix-up 3 (2.5, T's check S2 item 4: he took the notice for the model's words) — the line under it says the app wrote
    /// it, and why (draft wording, T's).
    static let libraryOffNoticeNote = "Written by AirPad, not the model: your message looked like it was about your library."
    /// An app-written line under the last answer (never the model's words).
    func appendAppNoticeLine(_ text: String) {
        messages.append(Message.appNotice(text))
        flush()
    }
    func appendLibraryOffNotice() {
        // Walk fix g5 — when Claude has just answered, the notice is a line under its answer, not a second answer.
        if noteUnderClaudeAnswer(Self.libraryOffLineUnderClaude) { return }
        var notice = Message.appNotice(Self.libraryOffNoticeText)
        notice.appNote = Self.libraryOffNoticeNote   // fix-up 3 (2.5)
        messages.append(notice)
        flush()
    }
    /// Walk fix h — an app line after a Claude answer: under that answer (`appNote`, a second line on a new line), never a
    /// second answer bubble (whose empty receipt read "No matching entries"); else the app's own notice bubble.
    func appendLineUnderClaude(_ text: String) {
        if noteUnderClaudeAnswer(text) { return }
        appendAppNoticeLine(text)
    }
    private func noteUnderClaudeAnswer(_ text: String) -> Bool {
        guard let i = messages.indices.last, messages[i].role == .assistant, messages[i].provenance?.isCloud == true,
              !messages[i].text.isEmpty else { return false }
        let old = messages[i].appNote ?? ""
        if !old.contains(text) { messages[i].appNote = old.isEmpty ? text : old + "\n" + text }
        flush()
        return true
    }
    /// Walk fix g5 — the library-off notice as a line under Claude's answer (draft wording, T's).
    static let libraryOffLineUnderClaude = "Library access is off for this chat, so Claude didn't look in your library. Turn it on to let it look."

    func appendLibraryNotice(userText: String, text: String, note: String? = nil) {
        let q = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isStreaming else { return }
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        messages.append(Message(role: .user, text: q))
        var answer = Message.appNotice(text)
        answer.appNote = note   // fix-up 3 (2.5): the line under it, on screen only (never in what a model is sent)
        messages.append(answer)
        pendingUser = nil
        flush()
        #if DEBUG
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: "", history: [], userContent: q, numCtx: 0)
        GauntletTap.shared.notePath("library-notice")
        GauntletTap.shared.endTurn(finalText: text, citations: nil, receipt: ChatTranscript.readReceiptText(answer.readReceipt!),
                                   thinking: "", lastError: nil, isPartial: false)
        #endif
    }

    /// Sweep 2b · 1e — an answer the APP writes from its own state (no model call, no provenance, no search): "What can
    /// you do?" (`kind` "self"). Persisted like any turn; replayed as plain history text.
    func appendAppAnswer(userText: String, text: String, kind: String) {
        let q = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isStreaming else { return }
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        messages.append(Message(role: .user, text: q))
        messages.append(Message(role: .assistant, text: text))
        pendingUser = nil
        flush()
        LibRec.set("appAnswer", .label(kind))
        #if DEBUG
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: "", history: [], userContent: q, numCtx: 0)
        GauntletTap.shared.notePath("app-\(kind)")
        GauntletTap.shared.endTurn(finalText: text, citations: nil, receipt: nil, thinking: "", lastError: nil, isPartial: false)
        WebTrace.shared.beginTurn(q)
        WebTrace.shared.note("plan", ["path": "app-\(kind)"])
        WebTrace.shared.note("answer", ["text": text, "cited": [String](), "line": "", "caption": "", "app": kind])
        #endif
    }

    /// Sweep 2b · 1d (news route e) — an app-routed search for a news / time-sensitive question came back with nothing
    /// usable: the app writes `WebGrounding.searchEmptyLine` itself (no model call, no provenance → no "+ web" caption,
    /// no general-knowledge line), under the search row. The trace turn was begun by the search (`WebEvidence`).
    func appendSearchEmptyAnswer(userText: String, activity: ToolActivity?) {
        let q = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isStreaming else { return }
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        messages.append(Message(role: .user, text: q))
        if let activity { messages.append(Message(role: .activity, text: activity.label, activity: activity)) }
        messages.append(Message(role: .assistant, text: WebGrounding.searchEmptyLine))
        pendingUser = nil
        flush()
        LibRec.set("appAnswer", .token("search-empty"))
        #if DEBUG
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: "", history: [], userContent: q, numCtx: 0)
        GauntletTap.shared.notePath("search-empty")
        GauntletTap.shared.endTurn(finalText: WebGrounding.searchEmptyLine, citations: nil, receipt: nil, thinking: "",
                                   lastError: nil, isPartial: false)
        WebTrace.shared.note("answer", ["text": WebGrounding.searchEmptyLine, "cited": [String](), "line": "", "caption": "", "app": "search-empty"])
        #endif
    }

    /// `news` (N12) — a time-sensitive question: the line first says plainly that today's news needs web search.
    func appendWebSearchKeyNotice(userText: String, news: Bool = false) {
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        messages.append(Message(role: .user, text: text))
        messages.append(Message(role: .assistant,
            // live-28 (A2) — the switch off reads as off (the key is kept); on with no key names the chosen provider.
            text: (news ? Self.noWebNewsLine + " " : "") + (WebSearchBackend.isEnabled
                ? "Web search needs a \(WebSearchBackend.provider.keyName) key. [Add one in Settings → Web search.](airpad-settings://websearch)"
                : "Web search is off. [Turn it on in Settings → Web search.](airpad-settings://websearch)")))
        pendingUser = nil
        flush()
        #if DEBUG
        GauntletTap.shared.beginTurn(requestID: nil, think: false, systemPrompt: "", history: [], userContent: text, numCtx: 0)
        GauntletTap.shared.notePath("nokey")
        GauntletTap.shared.endTurn(finalText: messages.last?.text, citations: nil, receipt: nil, thinking: "",
                                   lastError: nil, isPartial: false)
        if news {
            WebTrace.shared.beginTurn(text)
            WebTrace.shared.note("plan", ["path": "no-web-news"])
            WebTrace.shared.note("answer", ["text": messages.last?.text ?? "", "cited": [String](), "line": "", "caption": ""])
        }
        #endif
    }
    /// N12 — the plain line for a time-sensitive question with no web search (Wikipedia has no today's news).
    static let noWebNewsLine = "I can't look up today's news without web search."

    /// Append a collapsible activity row for one completed tool call.
    private func appendActivity(for call: ToolCall, result: ToolResult, asTyped: Bool = false) {
        let icon: String
        let label: String
        let detail: String?
        var wordsBy: SearchWordsBy? = nil
        switch call.name {
        case AgentTools.webSearch:
            icon = "magnifyingglass"
            wordsBy = call.id == "app_search" ? .app : .model   // the search switch: the app's search, or the model's call
            if result.notSentPrivate {
                label = ToolResult.notSentRowLabel   // Part A: nothing was sent, and the row says so
            } else if result.unavailable {
                // NOTHING searched — the backend isn't configured. Reuse the executor's own
                // factual line so the chip AGREES with the model's prose (never "no results",
                // which would assert a search that never happened).
                label = result.textForModel
            } else {
                let wiki = result.links.contains(where: WikipediaGrounding.isPassage)
                label = result.links.isEmpty ? "Searched the web — nothing relevant"   // live-33: none cleared the rerank
                    : wiki ? (result.links.count == 1 ? "Read Wikipedia" : "Searched the web and Wikipedia") : "Searched the web"
            }
            detail = call.arguments["query"] as? String
        case AgentTools.fetchURL:
            icon = "doc.text"
            label = result.notSentPrivate ? ToolResult.notReadRowLabel
                : result.pageCut?.userLabel ?? "Fetched a page"   // fix-up 2 (A5): said when a page was cut
            detail = call.arguments["url"] as? String
        default:
            icon = "wrench.and.screwdriver"
            label = "Ran \(call.name)"
            detail = nil
        }
        messages.append(Message(
            role: .activity,
            text: label,
            activity: ToolActivity(icon: icon, label: label, detail: detail, links: result.links, wordsBy: wordsBy,
                                   asTyped: asTyped && call.name == AgentTools.webSearch ? true : nil)
        ))
    }

    #if DEBUG
    /// Headless verification hook — inject a settled assistant turn (used to prove
    /// model-authored inline URLs render de-linked / plain).
    func debugAppendAssistant(_ text: String) {
        messages.append(Message(role: .assistant, text: text))
    }

    /// Review fix R2-2's row — a settled Library turn (its question sent with a packet, a library answer).
    func debugAppendLibraryTurn(question: String, answer: String) {
        messages.append(Message(role: .user, text: question, modelText: "Some of your notes were retrieved for you:\n[1] a note\n\nQuestion: " + question))
        var m = Message(role: .assistant, text: answer)
        m.provenance = ChatProvenance(route: .host, model: "", name: "", library: true)
        messages.append(m)
    }

    /// live-37 (4) — `-WebRetrievalRun`: a settled answer that did (or didn't) come from a search, as a follow-up sees it.
    func debugAppendAnswer(_ text: String, web: Bool) {
        var m = Message(role: .assistant, text: text)
        m.provenance = ChatProvenance(route: .host, model: "", name: "", web: web)
        messages.append(m)
    }

    /// Brief AE — inject a long reply + a thought process + adjacent citations so
    /// `-Screen` can shoot the scroll/thought-process/citation layout. `streaming`
    /// leaves the turn in-flight (thought process at the HEAD, tail streaming below);
    /// otherwise a committed turn (thought process stays at the head, above sources).
    func debugScrollDemo(streaming: Bool) {
        let thinking = "The user wants a broad synthesis across their film notes. Let me gather them — Kuleshov, the jump cut, the New Wave, horror as montage — and group by theme before writing.\nThere are many; I'll lead with the montage thread."
        var body = (1...40).map { "Line \($0): a full sentence of the answer about montage, constraint, and the New Wave — long enough to wrap across the width and fill the reply." }
            .joined(separator: "\n")
        body += "\n\nThe montage argument recurs across your notes [1][2], and the New Wave ties into horror [3, 4]."
        messages.append(Message(role: .user, text: "Summarise everything I've written about film, in detail."))
        if streaming {
            streamingThinking = thinking
            streamingText = body
            isStreaming = true
        } else {
            streamingThinking = thinking   // retained → renders at the committed bubble's head (AE2)
            let cites = [
                Message.Citation(index: 1, nodeID: "demo-1", title: "The Kuleshov Effect", snippet: "meaning lives in the gap between shots"),
                Message.Citation(index: 2, nodeID: "demo-2", title: "Breathless and the jump cut", snippet: "cut for length, not effect"),
                Message.Citation(index: 3, nodeID: "demo-3", title: "Why the New Wave mattered", snippet: "critics first, then filmmakers"),
                Message.Citation(index: 4, nodeID: "demo-4", title: "Hereditary is a grief film", snippet: "the cult is the mechanism"),
            ]
            messages.append(Message(role: .assistant, text: body, citations: cites))
        }
    }

    /// Headless verification hook (Brief S) — inject a user turn, simulating a
    /// committed turn so `LibrarianState.debugCorpusRetrieve` can exercise the S2
    /// carry across successive calls without invoking the model.
    func debugAppendUser(_ text: String) {
        messages.append(Message(role: .user, text: text))
    }

    /// Headless verification hook (BUG 36) — inject a user turn + a PARTIAL
    /// assistant turn (the stream dropped mid-answer) so `-Screen` can shoot the
    /// calm "Stopped early / Continue" affordance — NOT a red failure banner —
    /// without driving a live mid-stream background.
    func debugAppendPartialTurn(user: String, partial: String) {
        messages.append(Message(role: .user, text: user))
        messages.append(Message(role: .assistant, text: partial, isPartial: true))
    }

    /// Headless verification hook (BUG 36 Pillar 2) — inject a partial turn AND flip the
    /// auto-re-attach state, so `-Screen` can shoot the quiet "Resuming…" bubble that
    /// replaces "Stopped early / Continue" while the held answer is being fetched.
    func debugSetResuming(user: String, partial: String) {
        messages.append(Message(role: .user, text: user))
        messages.append(Message(role: .assistant, text: partial, isPartial: true, requestID: "debug"))
        isResuming = true
    }

    /// Headless verification hook — inject a web answer + its CITED chips, using the
    /// SAME `citedIndices` gating as the live loop, so `-Screen` can prove chips gate
    /// to cited (not searched).
    func debugAppendWebAnswer(_ text: String, links: [ToolLink]) {
        let cited = CitationReference.citedIndices(in: text)
        let cites: [Message.Citation] = cited.sorted().compactMap { n in
            guard n >= 1, n <= links.count else { return nil }
            let l = links[n - 1]
            return Message.Citation(index: n, url: l.url, title: l.title, snippet: l.snippet ?? "")
        }
        // Brief BH — renumber to one per source (matches the live path).
        let r = CitationReference.renumberBySource(text: text, citations: cites)
        messages.append(Message(role: .assistant, text: r.text, citations: r.citations.isEmpty ? nil : r.citations))
    }

    /// live-17 (2a) — `-RangeCitationDemo YES`: a synthetic Library answer that cites by RANGE ("[1–3]" with an en
    /// dash, "[1-12]" with a hyphen), streamed CHARACTER BY CHARACTER through the real answer path
    /// (`beginAnswerStream` → `appendAnswerDelta` → `settleAnswer` → `numberer.result`) against a synthetic 12-entry
    /// packet, then committed the way a live turn is. Logs every displayed state that showed a raw range.
    @MainActor
    func debugRangeCitationTurn() {
        let packet = (1...12).map {
            Message.Citation(index: $0, nodeID: "demo-range-\($0)", title: "Harbour note \($0)", snippet: "A synthetic packet entry.")
        }
        let answer = "Low water at the north wall shows up in three of your surveys [1–3]. Every mooring note mentions the swivel [1-12]."
        messages.append(Message(role: .user, text: "What do my harbour notes say about low water?"))
        beginAnswerStream(candidates: packet)
        var rawShown = 0
        for ch in answer {
            appendAnswerDelta(String(ch))
            if streamingText.range(of: #"\[\s*\d{1,2}\s*[-‐‑–—−]"#, options: .regularExpression) != nil { rawShown += 1 }
        }
        settleAnswer()
        let r = numberer.result()
        streamingText = ""
        print("[RangeCitationDemo] committed=\(r.text) chips=\(r.citations.count) rawRangeFramesWhileStreaming=\(rawShown)")
        messages.append(Message(role: .assistant, text: r.text, citations: r.citations.isEmpty ? nil : r.citations))
    }

    /// Headless verification hook — inject a completed activity row (from a REAL
    /// executor run) so `-Screen` can screenshot the scrape + the collapsible row
    /// without a live LM Studio loop.
    func debugAppendActivity(icon: String, label: String, detail: String?, links: [ToolLink]) {
        messages.append(Message(role: .activity, text: label,
                                activity: ToolActivity(icon: icon, label: label, detail: detail, links: links)))
    }
    #endif

    // MARK: - Failure presentation (BUG 36 field findings #2 / #3)

    /// Turn a raw send failure into a calm, human banner. Field findings from the
    /// device test: (#2) a 530 / unreachable / network-lost error means the Host
    /// Mac is offline or asleep — say THAT, not a status code; (#3) NEVER render
    /// raw upstream HTML (a Cloudflare 530 body is a full HTML page) in the
    /// banner. Reached only when NOTHING streamed — a mid-stream drop that
    /// already has partial text is kept as a partial turn (no banner), see send().
    /// Brief AD — remove a literal `<think>…</think>` block (and a dangling unclosed
    /// `<think>` tail) a model emitted inline in the ANSWER channel, so the
    /// chain-of-thought is never rendered and its `[n]` never parsed as a citation.
    /// No-op on the Host path (reasoning rides its own channel) and on plain answers.
    static func stripThinkTags(_ s: String) -> String {
        var out = s.replacingOccurrences(of: #"(?is)<think>.*?</think>"#, with: "", options: .regularExpression)   // paired block
        out = out.replacingOccurrences(of: #"(?is)<think>.*$"#, with: "", options: .regularExpression)             // unclosed <think> → EOS
        // Reasoning dumped onto the ANSWER channel with NO opening <think> but terminated by a stray
        // </think> (deepseek-r1 / qwen3:4b via Ollama with think:false ignore it and emit the full
        // chain-of-thought as content ending in "…</think>\n<answer>"). Drop everything up to + including
        // that first stray close — the preamble is the leaked reasoning; the real answer follows it.
        out = out.replacingOccurrences(of: #"(?is)^.*?</think>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "</think>", with: "")   // any residual bare close
        return out.replacingOccurrences(of: "<think>", with: "")   // any residual bare open
    }

    /// Deterministic citation fallback — does `answer` NAME a packet entry titled `title`? Case- and
    /// punctuation-tolerant: compares the title's MAIN part (before a ':', '—', or '·' subtitle) as a
    /// normalized (lowercased, non-alphanumeric → space, collapsed) substring of the answer. Used ONLY when
    /// the answer wrote no `[n]`, so a small model's uncited synthesis still gets footer chips for the
    /// entries it mentions. Guarded at ≥4 chars so tiny/generic titles don't false-match.
    static func titleMentioned(_ title: String, in answer: String) -> Bool {
        func norm(_ s: String) -> String {
            let scalars = s.lowercased().unicodeScalars.map {
                CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
            }
            return String(scalars).split(separator: " ").joined(separator: " ")
        }
        let main = title.split(whereSeparator: { ":—·".contains($0) }).first.map(String.init) ?? title
        let needle = norm(main)
        // Session 3 audit fix — the title must stand as WHOLE WORDS in the answer and be specific enough to name an
        // entry (≥ 2 words or ≥ 8 characters): "Rain" matched "training", a "Paris" card matched "Paris is…".
        guard needle.split(separator: " ").count >= 2 || needle.count >= 8 else { return false }
        return (" " + norm(answer) + " ").contains(" " + needle + " ")
    }

    static func humanError(for error: Error) -> String {
        // Cloud keys first cut — Claude's failures, in plain words (bad key, no credit, rate limit, offline, a withdrawn
        // model, a request the boundary refused).
        if let e = error as? CloudError { return e.errorDescription ?? "Anthropic couldn't answer. Try again." }
        if let e = error as? CloudBoundaryError { return e.errorDescription ?? "Nothing was sent." }
        if let s = error as? SealStopped { return s.error.errorDescription ?? "Nothing was sent." }
        // Brief AD2 — "offline or asleep" is ONLY for a genuine COULDN'T-CONNECT: no
        // route, connection refused, DNS/tunnel failure to establish. Anything AFTER a
        // successful connect — an HTTP status, a protocol error, a timeout, a
        // mid-flight drop — says what it actually is (the Thinking-On bug was every
        // such failure being mislabelled "offline" while the Mac was awake and the
        // Host running).
        let offline = "Your computer appears to be offline or asleep. Make sure the AirPad Host is running on it, then try again."

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .secureConnectionFailed:
                // Couldn't reach/establish a connection at all → genuinely offline.
                return offline
            case .timedOut:
                // Connected, but no (first) token in time — a slow/stuck model, NOT offline.
                return "The Host didn’t respond in time. The model may be loading or thinking — try again."
            case .networkConnectionLost:
                // Established then dropped before the answer — a mid-flight drop, not asleep.
                return "The connection to the Host dropped before it answered. Try again."
            default:
                // A URLError we don't specifically classify — its own description
                // is already human (and never HTML).
                return urlError.localizedDescription
            }
        }

        if let routerError = error as? ModelRouter.RouterError {
            switch routerError {
            case .ollamaTransport:
                // Couldn't reach the endpoint at all — same human meaning.
                return offline
            case .ollamaHTTPError(_, let status, let body):
                // AD2 — a Host refusal envelope wins (its own verbatim, action-named copy).
                if let refusal = Self.hostRefusal(body) {
                    return refusal.message
                }
                // Brief AF2 — a gateway status whose body is an HTML page is the TUNNEL
                // (Cloudflare), not the Host app: the Mac took too long on the upstream.
                // Name that plainly rather than dumping the error page.
                let bodyIsHTML = body.range(of: "<[a-zA-Z!/]", options: .regularExpression) != nil
                if bodyIsHTML && [502, 503, 504, 530].contains(status) {
                    return "The Host's tunnel returned \(status) — the Mac took too long to answer. Try again."
                }
                // Any other HTTP status shows WHAT IT IS (AD2), never "offline". Strip the
                // body first so a raw HTML page (#3) can't reach the banner; first line only.
                let clean = Self.sanitizedErrorBody(body)
                let firstLine = clean.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                return firstLine.isEmpty
                    ? "The Host returned an error (\(status))."
                    : "The Host returned an error (\(status)): \(firstLine)"
            default:
                return routerError.errorDescription ?? offline
            }
        }

        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Parse a Host refusal envelope `{"error":{"message","action"}}` — the Host-COMPOSED,
    /// action-named copy (e.g. 409 model_not_loaded: "No model is loaded. Load one on your Mac.").
    /// nil when the body isn't that shape (a raw/Ollama error → the caller sanitizes instead).
    private static func hostRefusal(_ body: String) -> (message: String, action: String)? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = json["error"] as? [String: Any],
              let message = err["message"] as? String, !message.isEmpty
        else { return nil }
        return (message, err["action"] as? String ?? "")
    }

    /// Strip HTML (#3) so an error page never renders as raw markup in the
    /// banner. Reuses the app's readability helpers (`WebReadability`), collapses
    /// whitespace, and caps length. Empty → the caller shows a status-only line.
    private static func sanitizedErrorBody(_ body: String) -> String {
        let looksHTML = body.range(of: "<[a-zA-Z!/]", options: .regularExpression) != nil
        var s = looksHTML ? WebReadability.decodeEntities(WebReadability.stripTags(body)) : body
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count > 160 ? String(s.prefix(160)) + "…" : s
    }

    /// Dismiss the transient failure banner without retrying.
    func clearError() {
        lastError = nil
        loadOfferTag = nil
        claudeKeyError = false
        privateStop = nil
    }

    /// ★ C4a — the model the banner offers to load ("Load and ask"), set only when the ask failed because
    /// that model isn't loaded and the app did NOT load it (Hands-on, or the load itself failed). nil for
    /// every other error. Read only while `lastError` is showing.
    private var liveLoadOfferTag: String? = nil
    private(set) var loadOfferTag: String? {
        get { inParkedTurn ? parked?.loadOfferTag : liveLoadOfferTag }
        set { if inParkedTurn { parked?.loadOfferTag = newValue } else { liveLoadOfferTag = newValue } }
    }
    /// Vision amend (c) — the last error is a Claude key problem (the banner offers "Open Claude settings").
    private var liveClaudeKeyError = false
    private(set) var claudeKeyError: Bool {
        get { inParkedTurn ? (parked?.claudeKeyError ?? false) : liveClaudeKeyError }
        set { if inParkedTurn { parked?.claudeKeyError = newValue } else { liveClaudeKeyError = newValue } }
    }
    /// ★ Part K (K3) — the Private check stopped this question: what it matched (named on this screen only) and the way on.
    /// The banner offers "Continue without it" and "Open the entry", never Retry (the same request would stop again).
    private var livePrivateStop: PrivateStop? = nil
    private(set) var privateStop: PrivateStop? {
        get { inParkedTurn ? parked?.privateStop : livePrivateStop }
        set { if inParkedTurn { parked?.privateStop = newValue } else { livePrivateStop = newValue } }
    }
    /// ★ Review fix R3-3 — the stop, while it is still the current one: made for the chat's last question, on Claude. A stop
    /// over a newer question (any route), or after the route left Claude, is stale and never shown or acted on.
    var currentPrivateStop: PrivateStop? {
        guard let s = privateStop else { return nil }
        guard ModelRouter.chosenRoute == .claude else { return nil }
        if let q = s.question, q != messages.last(where: { $0.role == .user })?.id { return nil }
        return s
    }

    /// Show a failed ask in the banner, with the one-tap load offer when the failure was "not loaded".
    private func surface(_ error: Error) {
        // Part K (K3) — a Private stop: the banner names the entry and offers the ways on (no Retry); one content-free line.
        if let s = error as? SealStopped {
            lastError = Self.humanError(for: s.error)
            claudeKeyError = false; loadOfferTag = nil
            if let hit = s.error.hit {
                privateStop = PrivateStop(hit: hit, wayOn: s.wayOn, question: messages.last(where: { $0.role == .user })?.id)
                PrivateCheckLog.note(.stopped, hit)
            }
            return
        }
        if let e = error as? CloudBoundaryError, let hit = e.hit {
            lastError = Self.humanError(for: e)
            claudeKeyError = false; loadOfferTag = nil
            privateStop = PrivateStop(hit: hit, wayOn: .resend, question: messages.last(where: { $0.role == .user })?.id)
            PrivateCheckLog.note(.stopped, hit)
            return
        }
        privateStop = nil
        lastError = Self.humanError(for: error)
        // Vision amend (c) — a Claude key problem: the banner's button opens the key field instead of retrying.
        claudeKeyError = (CloudError.wrap(error) as? CloudError)?.isKeyProblem == true
        if case ModelRouter.RouterError.modelNotLoaded(let tag, _) = error { loadOfferTag = tag } else { loadOfferTag = nil }
    }

    /// C4a — the banner's "Load and ask": load the offered model through the picker's own funnel (so it
    /// becomes the pick, exactly as if chosen in the sheet), then re-ask the same question. A failed load
    /// shows the Host's reason instead.
    func loadAndAsk() async { await bound { await self.loadAndAskBound() } }   // ★ amend 12-28e — bound to its chat
    private func loadAndAskBound() async {
        guard let tag = loadOfferTag, !isStreaming else { return }
        let catalog = HostCatalog.shared
        #if DEBUG
        if let load = Self.debugCatalogLoad { await load(tag) } else { await catalog.load(tag) }   // review s69e — a slow load
        #else
        await catalog.load(tag)
        #endif
        if let reason = catalog.lastActionError {
            lastError = reason
            return
        }
        clearError()
        await retryLastUserTurn()
    }

    /// Re-attempt the most recent user turn after a failed send. On error we
    /// never appended an assistant turn, so the trailing entry is still that
    /// user message — pop it and re-send its text through the normal path so
    /// there's no duplicate user bubble. No-op mid-stream.
    /// ★ Brief BU1 — HOW TO RE-SEND one user turn through the pipeline that OWNS it. `LibrarianState`
    /// installs this on every grounded turn; nil means a plain chat lane (unchanged behaviour for
    /// non-Librarian chats). ChatSession stays a dumb lane — it does not know about retrieval, it just
    /// knows who to hand a re-send back to.
    ///
    /// The bug this closes (measured in the gauntlet, and it is T's reported symptom): Retry and ↻
    /// called `send(_ raw:)`, the PLAIN overload — so a retry after a failed **Library** turn silently
    /// became a general chat. No packet, no receipt, no chips, and the answer was *"I can't review
    /// your lab test results directly. Please share the specific results…"* with **no footer** — a
    /// refusal that reads exactly like the Librarian losing access to the corpus. Nothing was broken
    /// about retrieval; the retry entry point simply never entered it.
    var resendHandler: ((String) async -> Void)?
    /// Part I (1) — a handed-over answer whose copy is still being written on the user's server, seen on return: its size so
    /// far (the line that moves) until it lands, stalls, or the user asks again.
    struct WalkAwayArriving: Equatable { var messageID: UUID; var bytes: Int64 }
    var walkAwayArriving: WalkAwayArriving?
    func walkAwayArrivingIs(_ id: UUID, bytes: Int64) -> Bool { walkAwayArriving == .init(messageID: id, bytes: bytes) }

    #if DEBUG
    /// Perf gate — `-GauntletSeedChat <n>`: replace the transcript with n synthetic turns (realistic answer
    /// lengths + markdown) so opening/scrolling a long chat can be measured. Never persisted on its own.
    func debugSeed(turns n: Int) {
        let para = "Your entries return to the same few themes from different angles, and each one adds a detail the others leave out. "
        var out: [Message] = []
        for k in 0..<n {
            out.append(Message(role: .user, text: "Question \(k + 1): what do my notes say about theme \(k % 7 + 1)?"))
            let reps = 2 + (k * 5) % 11          // ~240 … 1,500 chars
            var body = "**Theme \(k % 7 + 1).** " + String(repeating: para, count: reps / 2)
            if k % 3 == 0 { body += "\n\n- First, " + para + "\n- Second, " + para + "\n- Third, " + para }
            if k % 4 == 1 { body += "\n\n### What stands out\n\n" + String(repeating: para, count: 2) }
            // live-31 (2) — `-GauntletSeedTable <rows>`: every 5th answer carries a table that tall (the full-height perf A/B).
            let tableRows = UserDefaults.standard.integer(forKey: "GauntletSeedTable")
            if tableRows > 0, k % 5 == 2 {
                body += "\n\n| # | Name | Party | Term | Note |\n|---|---|---|---|---|\n"
                    + (1...tableRows).map { "| \($0) | Person \($0) of answer \(k + 1) | Party \($0 % 4) | \(1800 + $0)–\(1804 + $0) | Row \($0) |" }.joined(separator: "\n")
            }
            if k == n - 1 { body += "\n\nEnd of seeded chat." }   // live-30 — the transcript-end rows find the last line
            out.append(Message(role: .assistant, text: body))
        }
        messages = out
    }

    /// CH item 4 — `-GauntletSeedPartial YES`: the last seeded answer "stopped early" (a third of its text,
    /// `isPartial`), so the UI test can tap the real **Continue** control.
    func debugMarkLastPartial() {
        guard let i = messages.indices.last, messages[i].role == .assistant else { return }
        let t = messages[i].text
        messages[i].text = String(t.prefix(max(60, t.count / 3)))
        messages[i].isPartial = true
    }
    #endif

    /// live-32 (A1) — the latest exchange: the last user turn and the rows after it, which belong to it (the "Searched the
    /// web" row, the answer). T: "regenerate sometimes does nothing" — ↻ and the banner's Retry required the question
    /// DIRECTLY above the answer (or to be the last row), so on any turn that searched (question → search row → answer) the
    /// tap silently did nothing; older than live-31 (the search row came with web search). nil = no such exchange.
    func lastExchange() -> (start: Int, answered: Bool)? {
        guard let i = messages.lastIndex(where: { $0.role == .user }),
              messages[(i + 1)...].allSatisfy({ $0.role == .assistant || $0.role == .activity }) else { return nil }
        return (i, messages[(i + 1)...].contains { $0.role == .assistant })
    }

    func retryLastUserTurn() async { await bound { await self.retryLastUserTurnBound() } }   // ★ amend 12-28e — bound to its chat
    private func retryLastUserTurnBound() async {
        guard !isStreaming, let ex = lastExchange(), !ex.answered else {
            RetryTrace.note("Retry rejected: \(isStreaming ? "a turn is streaming" : "no unanswered question")", rows: messages)
            lastError = nil
            return
        }
        RetryTrace.note("Retry accepted", rows: messages)
        let text = messages[ex.start].text
        messages.removeSubrange(ex.start...)   // the question and its own rows (a search row before the failure)
        if let resend = resendHandler { await resend(text) } else { await send(text) }
    }

    /// Brief BU1 — prepare a RE-ASK of the SAME question with a different plan (the "Read it in full"
    /// offer, and any future path that re-sends one question a new way). Such a turn must REPLACE the
    /// answer to that user turn — never leave the question standing twice. Measured on the real path
    /// before this existed: accepting the offer took the transcript from 1 user turn to 2, so T saw
    /// his question duplicated with a different answer under each copy.
    ///
    /// Pops the trailing assistant answer and the user turn beneath it (the same mechanism
    /// `regenerateLast` uses) so the re-send lands as ONE exchange — `send` re-appends the user
    /// message itself. Returns false when the transcript doesn't end in an answered turn, in which
    /// case the caller just sends normally.
    @discardableResult
    func prepareForReask() -> Bool {
        guard !isStreaming, messages.last?.role == .assistant, let ex = lastExchange(), ex.answered else { return false }
        noteReaskRemoving(ex.start...)   // review fix fx3 #3 — put back if the re-ask is held, then not sent
        messages.removeSubrange(ex.start...)   // the user turn (re-appended by send), its rows and the answer being replaced
        return true
    }

    /// Re-run the most recent exchange. Pops the trailing assistant turn and
    /// the user turn beneath it, then re-sends that user text through the
    /// normal path (send() re-appends the user message). No-op mid-stream or
    /// if the transcript doesn't end in an assistant turn. Does NOT reset
    /// `didGenerateTitle` — the chat is already titled and send()'s title
    /// hook is a no-op once that guard is set, so regenerate never re-titles.
    func regenerateLast() async { await bound { await self.regenerateLastBound() } }   // ★ amend 12-28e — bound to its chat
    private func regenerateLastBound() async {
        guard !isStreaming else { RetryTrace.note("↻ rejected: a turn is streaming", rows: messages); return }
        guard messages.last?.role == .assistant, let ex = lastExchange(), ex.answered else {
            RetryTrace.note("↻ rejected: the chat doesn't end in an answered question", rows: messages); return
        }
        RetryTrace.note("↻ accepted", rows: messages)
        let userText = messages[ex.start].text
        pendingWithoutLibrary = ChatReading.shared.question(messages[ex.start].id)?.withoutLibrary == true   // review #1 — the re-ask keeps the choice (Part C: read from the sidecar)
        noteReaskRemoving(ex.start...)   // review fix fx3 #3 — put back if the re-ask is held, then not sent
        messages.removeSubrange(ex.start...)   // the question, its search row(s) and the answer (send re-appends the question)
        // BU1 — ↻ is a re-send too: route it through the owning pipeline, not the plain lane.
        if let resend = resendHandler { await resend(userText) } else { await send(userText) }
        reaskRemoved = nil
    }

    /// Part E — the sweep's cut and ruling 10's "Remove those answers" (nothing streams meanwhile).
    func replaceMessagesForCopies(_ m: [Message]) { guard !isStreaming else { return }; messages = m }
    func removeMessagesForCopies(_ ids: Set<UUID>) { guard !isStreaming else { return }; messages.removeAll { ids.contains($0.id) } }
    nonisolated static func pictureKey(nodeID: String?, label: String) -> String { "\(nodeID ?? "-")|\(label)" }
    /// Review #1 — set by a re-ask of a question sent with "Ask without them"; read once by the Librarian.
    @ObservationIgnored var pendingWithoutLibrary = false
    func takePendingWithoutLibrary() -> Bool { defer { pendingWithoutLibrary = false }; return pendingWithoutLibrary }

    // MARK: - Walk-away (Librarian rebuild): hand-over, pick-up, delivery

    /// Stop the running turn because it was handed to the system or iOS ended its time; what arrived is kept and the
    /// turn's line says why.
    func walkAwayStop(_ reason: AnswerCap.Stop, why: String, note: String? = nil, chat: UUID? = nil) {
        // ★ Amend 12-28e — the turn of a chat that was left (parked): stopped there; it saves its own chat as it ends.
        if let chat, chat != liveID, turnChatID == nil, let p = parked, p.chat == chat {
            guard p.isStreaming else { return }
            walkAwayEndWhy = walkAwayEndWhy ?? why
            inflightCut = (reason, note)
            // ★ Review s69 (finding 7) — saved now, stopped and with its line, in ITS chat (as the open-chat branch below).
            ChatTurnScope.$current.withValue(ChatTurnScope(session: ObjectIdentifier(self), chat: chat)) { flush() }
            if stopRequest == nil { stopRequest = reason }
            p.task?.cancel()
            return
        }
        guard isStreaming else { return }
        walkAwayEndWhy = walkAwayEndWhy ?? why
        // Saved now, stopped and with its line: after iOS ends the background time it may end AirPad before the turn
        // commits (round 2: AirPad was launched afresh after each cut Apple run).
        inflightCut = (reason, note)
        flush()
        stop(reason)
    }
    /// Walk-away — the stop (and line) the in-flight partial is saved with while a cut turn winds down.
    @ObservationIgnored private var inflightCut: (stop: AnswerCap.Stop, note: String?)?

    /// A line under the answer saying what happened around leaving.
    func walkAwayNote(messageID: UUID, _ note: String) {
        // ★ Amend 12-28e — outside its turn, the answer of a chat that was left is found in that chat (parked), never here.
        if turnChatID == nil, let k = parked?.messages.lastIndex(where: { $0.id == messageID && $0.role == .assistant }) {
            parked?.messages[k].walkAwayNote = note
            return
        }
        guard let i = messages.lastIndex(where: { $0.id == messageID && $0.role == .assistant }) else {
            // ★ Fix-up 3 (9) — a note that arrives once its chat is neither open nor parked (its turn ended and the chat was
            // left; an old turn ended by the next turn's start, in another chat's scope): it goes on the answer in its own
            // saved chat, never dropped and never on the chat open.
            noteInSavedChat(messageID: messageID, note)
            return
        }
        messages[i].walkAwayNote = note
        flush()
    }
    /// The saved chat that holds `messageID` (not the one open or parked) gets the note.
    private func noteInSavedChat(messageID: UUID, _ note: String) {
        #if DEBUG
        if Self.debugFx3Old { ChatBoundary.log("a note for an answer not in the open chat was dropped"); return }
        #endif
        guard let store, var c = store.chats.first(where: { c in c.id != liveID && c.id != parked?.chat
                                                             && c.messages.contains { $0.id == messageID && $0.role == .assistant } }),
              let k = c.messages.lastIndex(where: { $0.id == messageID && $0.role == .assistant }) else {
            ChatBoundary.log("a note for an answer found in no saved chat was dropped"); return
        }
        c.messages[k].walkAwayNote = note
        store.replaceMessages(c)
        Task { await store.save() }
        ChatBoundary.log("a note arrived after its chat was left: put on the answer in its own saved chat")
    }

    /// Pick-up (rule 2): the last answer stopped when the user left, or its background request failed → ask it again
    /// now, through the owning pipeline, replacing the partial; the new answer says it was asked again.
    func walkAwayPickUp(messageID: UUID) async -> String {
        guard !isStreaming else { return "skipped: a turn is running" }
        guard let last = messages.last, last.role == .assistant, last.id == messageID else { return "skipped: that answer is no longer the last one" }
        guard last.stopped == .leftApp || last.stopped == .handedOff || last.isPartial == true else {
            return "skipped: the answer isn't unfinished"
        }
        WalkAway.PickUp.pendingChat = id
        let kept = last.text.count
        await regenerateLast()
        let consumed = WalkAway.PickUp.pendingChat == nil
        WalkAway.PickUp.pendingChat = nil   // never leaks to the next question
        return consumed ? "asked again (a partial of \(kept) chars replaced)" : "skipped: the re-ask didn't start a turn"
    }

    /// A background request's whole answer replaces the kept partial, numbered against the turn's own sources. It is a
    /// fresh answer (the same request sent again), so it replaces the partial whole. Its tokens join the answer's cost.
    func walkAwayDeliver(messageID: UUID, text: String, usage: AnthropicClient.Usage?, model: String, candidates: [Message.Citation]?,
                         activities: [ToolActivity] = [], leftOut: [String] = [], reads: [CloudReadEntry] = []) -> String {
        guard var i = messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }) else { return "the answer's turn isn't in this chat" }
        // ★ Review fix R3-2 — what the check left out while away is recorded with the question, as on screen (the line under
        // the answer); the answer is tied to its question so the line finds it.
        if !leftOut.isEmpty, let q = messages[..<i].last(where: { $0.role == .user }) {
            ChatReading.shared.noteLeftOut(chat: id, question: q.id, entries: leftOut)
            if ChatReading.shared.question(answering: messageID, chat: id) == nil {
                ChatReading.shared.noteAnswer(chat: id, question: q.id, answer: messageID, marks: [:])
            }
        }
        // Step 5 — the searches run while away show above the answer, as on screen.
        for a in activities {
            messages.insert(Message(role: .activity, text: a.label, activity: a), at: i)
            i += 1
        }
        var n = CitationNumberer(candidates: candidates ?? [], keepUnplaced: messages[i].provenance?.isCloud == true)   // s68
        n.feed(Self.stripThinkTags(text))
        n.settleAll()
        let r = n.result()
        let full = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { walkAwayFailed(messageID: messageID); return "the background answer was empty: partial kept" }
        let before = messages[i].text.count
        messages[i].text = full
        messages[i].citations = r.citations.isEmpty ? nil : r.citations
        messages[i].stopped = nil
        messages[i].isPartial = nil
        // ★ s68 (T's check, step 3 fault 1/2) — what Claude read by tool for this answer, and the map from the numbers shown to
        // the chat-wide numbers, recorded as the turn on screen records them: before, an answer finished while away kept
        // neither, so the next question carried none of what it read (the bar and "What it read" lost it) and its marks
        // went to Claude as the numbers shown.
        if messages[i].provenance?.isCloud == true, let q = messages[..<i].last(where: { $0.role == .user }) {   // Claude only
            let cands = candidates ?? []
            let now = Date().timeIntervalSince1970
            // ★ Review fix (fx3 #5) — delivered after a cut, read before it: the reads carry the time of the turn (its
            // question's earliest recorded read), never the delivery's.
            let rec = ChatReading.shared.record(id)?.question(q.id)
            let asked = ((rec?.reads ?? []) + (rec?.toolReads ?? [])).map(\.at).filter { $0 > 0 }.min()
            ChatReading.shared.noteToolReads(chat: id, question: q.id, reads: reads.compactMap { e in
                cands.first { $0.nodeID == e.nodeID }.map { ChatReadingRecord.Read(id: e.nodeID, whole: true, n: $0.index, at: Self.fx3ReadTime(asked ?? now, now), mod: nil) }
            })
            var marks: [Int: Int] = [:]
            for c in r.citations where c.nodeID != nil {
                if let raw = cands.first(where: { $0.nodeID == c.nodeID })?.index { marks[c.index] = raw }
            }
            ChatReading.shared.noteAnswer(chat: id, question: q.id, answer: messageID, marks: marks)
            let ids = Set(reads.map(\.nodeID)).union(r.citations.compactMap(\.nodeID))
            if !ids.isEmpty { ChatReading.shared.noteInFront(chat: id, question: q.id, ids: ids) }
        }
        if !reads.isEmpty, var info = CloudLedger.shared.answer(messageID) {
            for e in reads where !info.readEntries.contains(where: { $0.nodeID == e.nodeID }) { info.readEntries.append(e) }
            CloudLedger.shared.recordAnswer(messageID, info)
        }
        if let usage {
            if var info = CloudLedger.shared.answer(messageID) {
                info.usage = info.usage.adding(usage)   // review #4: the searches too
                info.estimateUSD = ClaudePrices.estimate(info.usage, model: model)
                CloudLedger.shared.recordAnswer(messageID, info)
            } else {
                CloudLedger.shared.recordAnswer(messageID, CloudAnswerInfo(
                    model: model, usage: usage, estimateUSD: ClaudePrices.estimate(usage, model: model),
                    priceTableDate: ClaudePrices.asOf, readEntries: [], historyTurns: 0, droppedHistoryTurns: 0))
            }
        }
        flush()
        return "the background answer replaced the partial (\(full.count) chars; partial \(before))"
    }

    /// The background request failed or came back empty: the partial stays (pick-up asks again on return).
    /// ★ Review fix R3-2 — the Private check stopped a step while away: the answer so far stays (stopped when you left), and
    /// the Part K banner names the entry and offers the ways on, as a stop in the app does. Never asked again by itself.
    func walkAwayStoppedPrivate(messageID: UUID, hit: CloudBoundary.Hit) {
        if let i = messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }) { messages[i].stopped = .leftApp }
        surface(CloudBoundaryError.privateContent(hit))
        flush()
    }

    func walkAwayFailed(messageID: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }) else { return }
        messages[i].stopped = .leftApp
        flush()
    }

    // MARK: - Host re-attach (BUG 36 Pillar 2 — the true walk-away)

    /// ★ Automatic re-attach on foreground / relaunch. If the transcript ends in a HOST
    /// partial turn (dropped mid-stream) carrying a `requestID`, and that Host is still
    /// paired, fetch the HELD full answer over `/v1/chat/resume` and REPLACE the partial
    /// with it — the true walk-away (background through the ENTIRE generation → return →
    /// complete answer waiting). The Host replays from start, so the resumed text passes
    /// through the partial's exact prefix; we GROW-ONLY the bubble (the shown text never
    /// shrinks → no flicker), then clear `isPartial`. A 404 (held expired/consumed) or any
    /// error leaves the partial + its "Continue" re-prompt fallback intact — never a
    /// banner. Idempotent + guarded (safe to call from both scenePhase and send()).
    func resumeHeldIfNeeded() async { await bound(overlaps: true) { await self.resumeHeldIfNeededBound() } }   // ★ amend 12-28e — bound to its chat
    private func resumeHeldIfNeededBound() async {
        WalkAway.applyPending(to: self)   // an answer that finished in the background while this chat was away
        WalkAway.Reconcile.check(self)     // fix-up 1 — a handed-over answer that isn't arriving is asked again here
        guard !isStreaming, !isResuming else { return }
        guard let last = messages.last, last.role == .assistant,
              last.isPartial == true, let requestID = last.requestID else { return }
        guard case .host(let pairing) = ModelRouter.active else { return }
        let partialID = last.id
        let shownHead = last.text

        lastError = nil              // each attempt starts clean; only a failed one surfaces
        isResuming = true            // set BEFORE the first await so a concurrent call no-ops
        defer { isResuming = false }

        var resumed = ""
        streamingThinking = ""
        do {
            for try await delta in ModelRouter.resumeHostStream(pairing: pairing, requestID: requestID) {
                if case .thinking(let t) = delta { streamingThinking += t; continue } // ephemeral, off the persisted answer
                guard case .answer(let a) = delta else { continue }
                resumed += a
                // Grow-only: the held answer's prefix == what we already showed, so extend
                // only once resume surpasses the partial. Re-find by id each time (a reset /
                // load may have removed it → stop safely).
                guard let i = messages.firstIndex(where: { $0.id == partialID }) else { return }
                if resumed.count > messages[i].text.count {
                    messages[i].text = resumed
                }
            }
            // Completed — install the authoritative full answer + mark it complete.
            let finalText = resumed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let i = messages.firstIndex(where: { $0.id == partialID }) else { return }
            if !finalText.isEmpty {
                messages[i].text = finalText
                messages[i].isPartial = nil
                messages[i].requestID = nil
                flush()
            }
        } catch {
            // Restore the shown head if a truncated resume grew it then failed.
            if let i = messages.firstIndex(where: { $0.id == partialID }),
               messages[i].isPartial == true, messages[i].text.count < shownHead.count {
                messages[i].text = shownHead
            }
            // ★ Only a genuine 404 (the held result expired past the TTL or was already
            // consumed) may degrade SILENTLY to the "Continue" re-prompt fallback — that's
            // expected. ANY OTHER failure (a transport error, a non-404 HTTP status, a
            // decrypt failure) must SURFACE: a silent Continue there hides a broken re-attach
            // — the exact trap that made this bug invisible in the field. Partial + Continue
            // still remain beneath the transient banner.
            // ★ Fix-up 3 (9) — a resume ended by the turn limit or its chat's delete is not a failure (the partial and its
            // Continue stay).
            if !Self.isHeldGone(error), !(error is CancellationError), !Task.isCancelled {
                lastError = Self.humanError(for: error)
            }
        }
    }

    /// A resume failure meaning the held result is simply GONE — expired past the TTL or
    /// already consumed (HTTP 404). The ONLY resume error that may degrade silently to the
    /// "Continue" fallback; everything else surfaces (BUG 36 field bisect — a swallowed
    /// non-404 hid a broken re-attach).
    private static func isHeldGone(_ error: Error) -> Bool {
        if case ModelRouter.RouterError.ollamaHTTPError(_, 404, _) = error { return true }
        return false
    }

    /// ★ BUG 36 — resume a turn that STOPPED EARLY. When the stream dropped
    /// mid-answer (app backgrounded), `send()` kept the arrived text as a
    /// trailing `isPartial` assistant turn. "Continue" re-prompts the model with
    /// the conversation + that partial and MERGES the continuation onto the same
    /// bubble, clearing the partial flag on success. This is the iOS-side
    /// interim resume: a re-prompt, NOT a byte-exact splice of the original
    /// generation — that is the Host finish-and-hold + resume arc (next). No-op
    /// unless the transcript ends in a partial assistant turn preceded by its
    /// user turn. Regenerate remains the robust fallback if a continuation drifts.
    func continuePartial() async { await bound { await self.continuePartialBound() } }   // ★ amend 12-28e — bound to its chat
    private func continuePartialBound() async {
        guard !isStreaming,
              let last = messages.last,
              last.role == .assistant,
              last.isPartial == true,
              messages.count >= 2,
              messages[messages.count - 2].role == .user else { return }

        // Cloud keys first cut — Continue isn't wired for Claude (its untyped continuation would be refused): say so.
        if case .anthropic = ModelRouter.active {
            lastError = "Continue isn't available for Claude answers yet. Ask again to get a full answer."
            return
        }
        let head = last.text
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        isStreaming = true
        streamingText = ""
        streamingMessageID = last.id   // continuation upserts onto the same turn

        let prompt = buildContinuationPrompt(partial: last)
        streamingThinking = ""
        // ★ Review s69 (finding 4) — the continuation's text is its own (a chat opened meanwhile resets the session's
        // `streamingText`); `streamingText` only shows it.
        var tail = ""
        do {
            for try await delta in ModelRouter.generateStreaming(
                systemPrompt: Self.systemPrompt,
                userPrompt: prompt,
                think: thinkEnabled
            ) {
                switch delta {
                case .thinking(let t): streamingThinking += t
                case .answer(let t):
                    tail += t; streamingText = tail
                    #if DEBUG
                    await debugMidTurnPoint()
                    #endif
                case .finished: break
                }
            }
            mergeContinuation(tail: tail, complete: true)
        } catch {
            // Dropped AGAIN — keep whatever extra arrived and stay partial so the
            // user can resume once more. Nothing new streamed → the turn is left
            // exactly as it was (still resumable), no banner.
            mergeContinuation(tail: tail, complete: false)
        }

        streamingText = ""
        isStreaming = false
        flush()
    }

    /// Merge a continuation `tail` onto the trailing partial assistant turn.
    /// `complete` clears the partial flag; otherwise the turn stays resumable.
    private func mergeContinuation(tail: String, complete: Bool) {
        guard let idx = messages.indices.last, messages[idx].role == .assistant else { return }
        var merged = messages[idx]
        merged.text = Self.spliceContinuation(head: merged.text, tail: tail)
        // Clear the flag only on a clean finish; a re-dropped continuation stays
        // partial (nil vs true, never false — a "complete" turn just has no flag).
        merged.isPartial = complete ? nil : true
        messages[idx] = merged
    }

    /// Join a continuation onto a partial head. The drop lands at a token
    /// boundary, so a bare concat is usually right; insert a single space only
    /// when both sides are letters (avoids gluing two words) — the common case
    /// where the model resumes at the next word without a leading space.
    private static func spliceContinuation(head: String, tail: String) -> String {
        guard !tail.isEmpty else { return head }
        let needsSpace = (head.last?.isLetter ?? false) && (tail.first?.isLetter ?? false)
        return needsSpace ? head + " " + tail : head + tail
    }

    /// Continuation prompt — the folded conversation ending on the partial
    /// assistant text (no fresh "Assistant:" mid-cue), then an explicit
    /// continue-from-here instruction. Mirrors `buildPrompt`'s User:/Assistant:
    /// format so every provider (FM one-shot, Ollama/Host SSE) reads it the same.
    /// ★ Review s69b (finding 3) — its history goes through the guard like every other request (only this chat's
    /// messages), and the partial itself, a Claude answer continued on a small model, goes without its plain marks.
    func buildContinuationPrompt(partial: Message) -> String {
        var lines: [String] = []
        for m in ChatBoundary.own(Array(messages.dropLast()), chat: id, path: "continuation") where m.role == .user || m.role == .assistant {
            lines.append(m.role == .user ? "User: \(m.text)" : "Assistant: \(Self.withoutPlainMarks(m.text, of: m))")
        }
        lines.append("Assistant: \(Self.withoutPlainMarks(partial.text, of: partial))")
        lines.append("")
        lines.append("[The assistant's answer above was cut off. Continue it from exactly where it stopped — do not repeat any of it, do not restate the question, just continue the text.]")
        lines.append("Assistant:")
        return lines.joined(separator: "\n")
    }

    /// Render the prior transcript + the new user turn as a single text
    /// blob. Provider-agnostic — works on FM (one chunk) and Ollama (SSE)
    /// identically. No passages, no retrieval, no citations.
    private func buildPrompt(current: String) -> String {
        var lines: [String] = []
        for m in messages.dropLast() {
            lines.append(m.role == .user ? "User: \(m.text)" : "Assistant: \(m.text)")
        }
        lines.append("User: \(current)")
        lines.append("Assistant:")
        return lines.joined(separator: "\n")
    }

    /// Wipe the transcript. Used by the "New chat" affordance. Flushes
    /// the in-flight chat to the store BEFORE wiping so the prior
    /// conversation survives the new-chat boundary; then resets identity
    /// so the next turn starts a brand-new record.
    func reset() {
        answerPrivateNotice(.cancel)   // fix-up 3 (2.1) — a question waiting for the Private choice goes back to the field
        flush()
        parkRunningTurn()   // ★ amend 12-28e — a turn still running goes on in its own chat
        messages = []
        streamingText = ""
        streamingThinking = ""   // ★ review s69c — the chat left's Thought-process panel stays with it
        pendingUser = nil
        isStreaming = false
        lastError = nil; privateStop = nil   // review fix R3-3: a new turn ends a stale stop
        id = UUID()
        createdAt = Date()
        room = nil   // AH2 — a fresh chat has no room until a host stamps it
        workingSet = []   // BN4 — a fresh chat has nothing open
        // A fresh chat must not be replaced by the most-recent record
        // on the next ChatView appearance — mark restore consumed.
        didRestore = true
        // Fresh chat → its first complete turn should trigger a new
        // title generation.
        didGenerateTitle = false
        // Ended (Save / Delete / New): no active chat to resume next launch.
        // The flush() above already persisted the outgoing chat to the Chats
        // list; clearing the pointer keeps it there without resurrecting it.
        Self.persistedActiveChatID = nil
    }

    // MARK: - Chats-list handoff

    /// Switch the live session to an existing chat record. Flushes the
    /// current chat first so switching never loses an in-progress
    /// conversation; then hydrates id / createdAt / messages from the
    /// stored record. `didRestore` is marked consumed so the
    /// most-recent-on-launch path can't reach in and clobber a chat the
    /// user has just explicitly opened.
    func load(_ chat: Chat) {
        if chat.id != id { answerPrivateNotice(.cancel) }   // fix-up 3 (2.1) — leaving: a waiting question goes back to the field
        flush()
        // ★ Amend 12-28e — back to the chat whose turn is still running: it comes back as it is (streaming, its question).
        if parked?.chat == chat.id { unparkTurn(); return }
        parkRunningTurn()   // leaving a chat whose turn runs: the turn goes on in its own chat
        id = chat.id
        createdAt = chat.createdAt
        messages = chat.messages
        room = chat.room   // AH2 — the opened chat carries its room tag
        workingSet = chat.workingSet   // BN4 — the opened chat keeps what was read in full
        streamingText = ""
        streamingThinking = ""   // ★ review s69c — the chat left's Thought-process panel stays with it
        pendingUser = nil
        isStreaming = false
        didRestore = true
        // Opening an existing chat must not regenerate its title — the
        // user has already seen the FM (or fallback) title in the list
        // and overwriting it on every reopen would be churn.
        didGenerateTitle = true
        // The opened chat is now the active session → resume it next launch.
        Self.persistedActiveChatID = id.uuidString
        chatOpened()   // ★ amend 12-28e — an answer that waited for this chat
    }

    // MARK: - ★ Amend 12-28e: a turn belongs to the chat it was asked in

    /// The turn running on this session, by the chat it was asked in (set by `bound`), and how many bound calls for that
    /// chat are under way (a held-answer resume and an Ask in the same chat overlap: the chat is free when both are done).
    /// ★ Review s69d — observed: another chat's composer shows "Still answering in …" while it is set, and its controls
    /// come back the moment it clears.
    var runningTurnChat: UUID?
    @ObservationIgnored var runningTurnDepth = 0
    /// ★ Review s69b (finding 1) — a turn (not the held-answer resume, which may run beside one in its own chat) holds the
    /// session: no other starts while it runs (review s69d: refused, never queued).
    /// ★ Review s69e — observed: the controls read it (`canStartTurnNow`) and come back the moment it clears.
    var runningMainTurn = false
    /// A turn whose chat was left while it ran: its chat's state, written by the turn until it ends.
    @ObservationIgnored var parked: ChatTurnSide?

    /// Leaving the open chat while its turn runs: that chat's state moves aside (the turn keeps writing to it) and the
    /// session is clean for the chat being opened. A card waiting for Send is cancelled (nothing is sent).
    private func parkRunningTurn() {
        guard let running = runningTurnChat, running == liveID, turnChatID == nil || turnChatID == liveID else { return }
        if pendingPlan != nil { answerPlan(.cancel) }
        answerPrivateNotice(.cancel)   // fix-up 3 (item 2.1) — a question waiting on the notice is not sent
        parked = ChatTurnSide(chat: liveID, messages: liveMessages, isStreaming: liveStreaming, isResuming: liveResuming,
                              lastError: liveLastError, privateStop: livePrivateStop, claudeKeyError: liveClaudeKeyError,
                              loadOfferTag: liveLoadOfferTag, pendingUser: livePendingUser, createdAt: createdAt, room: room,
                              workingSet: workingSet, didGenerateTitle: liveDidGenerateTitle, task: liveTurnTask,
                              lastAnswerAtPark: liveMessages.last(where: { $0.role == .assistant })?.id,
                              streamingText: liveStreamingText, streamingThinking: liveStreamingThinking)
        liveStreamingText = ""; liveStreamingThinking = ""
        liveStreaming = false; liveResuming = false; liveLastError = nil; livePrivateStop = nil; liveClaudeKeyError = false
        liveLoadOfferTag = nil; livePendingUser = nil; liveTurnTask = nil
        ChatBoundary.log("a chat was left while its answer was still being written: the answer goes on in its own chat")
    }

    /// Back to the chat whose turn still runs: it is the open chat again, as the turn left it.
    private func unparkTurn() {
        guard let p = parked else { return }
        parked = nil
        liveID = p.chat; liveMessages = p.messages; createdAt = p.createdAt; room = p.room; workingSet = p.workingSet
        liveStreaming = p.isStreaming; liveResuming = p.isResuming; liveLastError = p.lastError; livePrivateStop = p.privateStop
        liveClaudeKeyError = p.claudeKeyError; liveLoadOfferTag = p.loadOfferTag; livePendingUser = p.pendingUser
        liveTurnTask = p.task; liveDidGenerateTitle = p.didGenerateTitle; liveStreamingText = p.streamingText
        liveStreamingThinking = p.streamingThinking
        didRestore = true
        Self.persistedActiveChatID = p.chat.uuidString
        ChatBoundary.log("back in the chat whose answer is being written")
        chatOpened()
    }

    /// The turn bound by `bound` is over. A parked one has saved into its own chat; the chat's row shows an answer is
    /// waiting (unless the chat was deleted meanwhile: then the answer is dropped, its cost stays in Today).
    func turnEnded(_ chat: UUID) {
        if runningTurnChat == chat { runningTurnChat = nil; runningTurnDepth = 0 }
        guard let p = parked, p.chat == chat else { return }
        parked = nil
        let deleted = store?.isDeleted(chat) == true
        if !deleted, let store, !p.messages.isEmpty {
            // Saved once more here: a turn that ended early (a guard, an error) may not have saved itself.
            let c = Chat(id: p.chat, title: Self.truncationTitle(from: p.messages), createdAt: p.createdAt, updatedAt: Date(),
                         messages: p.messages, room: p.room, workingSet: p.workingSet)
            store.upsert(c)
            Task { await store.save() }
        }
        // ★ Fix-up 3 (9) — only a whole answer marks the row "New answer" (a stopped or unfinished one doesn't).
        let answered = p.messages.last(where: { $0.role == .assistant }).map { a in
            a.id != p.lastAnswerAtPark && (Self.debugFx3OldValue || (a.stopped == nil && a.isPartial != true
                && !a.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && a.declined != true))
        } ?? false
        if deleted {
            ChatReading.shared.removeChat(chat)   // what the turn noted for it after the delete goes too
            ChatBoundary.log("the answer of a chat deleted while it was written was dropped (its cost stays in Today)")
        }
        else if answered { ChatAnswerWaiting.shared.mark(chat); ChatBoundary.log("the answer was saved in its own chat, which shows it has an answer") }
        else { ChatBoundary.log("the left chat's turn ended with no new answer") }
        WalkAway.PickUp.chatOpened(self)   // ★ review s69e (finding 2) — a pick-up of the open chat refused while this ran goes now
    }

    /// ★ Review s69e (finding 3) — a chat is deleted: a turn of it still running (parked, or on screen) is cancelled the way
    /// Stop cancels one; its answer is dropped when it ends (`turnEnded`: its cost stays in Today) and the other chats are
    /// free again. Called by the delete sites after the session has moved off the chat.
    func chatDeleted(_ chat: UUID) {
        #if DEBUG
        if Self.debugS69eOld { return }   // the control: c56b07ab (parked, never cancelled)
        #endif
        // ★ Fix-up 3 (9) — every bound call of that chat is cancelled, a held-answer resume too (it holds no `turnTask`).
        if !Self.debugFx3OldValue { for (_, b) in boundTasks where b.chat == chat { b.task.cancel() } }
        guard runningTurnChat == chat else { return }
        walkAwayEndWhy = walkAwayEndWhy ?? "its chat was deleted"
        if stopRequest == nil { stopRequest = .user }
        (parked?.chat == chat ? parked?.task : (liveID == chat ? liveTurnTask : nil))?.cancel()
        ChatBoundary.log("a chat was deleted while its answer was written: its turn was cancelled")
    }

    /// A chat is open: what waited for it lands here (a background answer kept for it, a pick-up), and its row stops
    /// saying it has an answer.
    private func chatOpened() {
        ChatAnswerWaiting.shared.clear(liveID)
        WalkAway.applyPending(to: self)
        WalkAway.PickUp.chatOpened(self)
    }

    /// Run a turn bound to the chat it is asked in (`ChatTurnScope`): its reads and writes of `id`, `messages` and the
    /// chat's state are its own chat's even if another chat is opened meanwhile. ★ Review s69d — one turn at a time on the
    /// session, and nothing waits for another chat's turn: a turn that can't start NOW (another chat's turn runs, parked or
    /// on screen; or this chat's own — the second tap of a pair on ↻ / Retry / Continue / Load and ask) is not started
    /// (`refusedStart`; the buttons are off then, this is the backstop). The check runs at the call's first moment (no
    /// await before it). `claimed`: `startTurn` already took the session for `chat` when the question was asked (so leaving
    /// the chat before the task starts parks it like a running one).
    /// `overlaps`: the held-answer resume, which (as amend 12-28e) waits only for a turn in another chat and may run beside
    /// a turn of its own chat (a resume and an Ask in one chat: the chat is free when both are done).
    func bound(chat asked: UUID? = nil, claimed: Bool = false, overlaps: Bool = false, _ body: @escaping @MainActor () async -> Void) async {
        if turnChatID != nil { await body(); return }   // already bound (the Ask bar's `startTurn`)
        let chat = asked ?? liveID
        let main = !overlaps
        if !claimed {
            if overlaps {
                while let r = runningTurnChat, r != chat {
                    do { try await Task.sleep(for: .milliseconds(150)) } catch {}
                    if Task.isCancelled { return }
                }
                guard liveID == chat else { return }   // the resume is for the chat on screen only
            } else {
                guard canStartTurn(chat) else { refusedStart(chat); return }
            }
            runningTurnChat = chat
            runningTurnDepth += 1
            if main { runningMainTurn = true }
        }
        let scope = ChatTurnScope(session: ObjectIdentifier(self), chat: chat)
        #if DEBUG
        if Self.debugFx3Old {   // the control: f7096bf0 (the body run in place: no task of its own, no turn clock)
            await ChatTurnScope.$current.withValue(scope) { await body() }
            if main { runningMainTurn = false }
            runningTurnDepth -= 1
            if runningTurnDepth <= 0 { turnEnded(chat) }
            return
        }
        #endif
        // ★ Fix-up 3 (9) — every bound call runs as a task of its own, kept by its chat (`boundTasks`): Stop, the turn limit,
        // a walk-away cut and the chat's delete reach ↻ / Retry / Continue / Load and ask and a held-answer resume as they
        // reach an Ask (before, only `startTurn`'s task could be cancelled: those ran in the caller's bare `Task`). And the
        // turn limit runs from the turn's first moment (`turnClock`): the library read, a model load and a resume count.
        if main { streamClockArmed = false; stopRequest = nil }
        let work = Task { @MainActor in await ChatTurnScope.$current.withValue(scope) { await body() } }
        let key = UUID()
        boundTasks[key] = (chat, work)
        if main, !claimed { ChatTurnScope.$current.withValue(scope) { turnTask = work } }   // Stop reaches it (an Ask's is its own)
        let clock = turnClock(scope: scope, work: work, resume: overlaps)
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        clock.cancel()
        boundTasks[key] = nil
        if main, !claimed { ChatTurnScope.$current.withValue(scope) { if turnTask == work { turnTask = nil } } }
        if main { runningMainTurn = false }
        runningTurnDepth -= 1
        if runningTurnDepth <= 0 { turnEnded(chat) }
    }

    /// ★ Fix-up 3 (9) — the bound calls running now, by chat (a turn, and a held-answer resume beside it).
    @ObservationIgnored var boundTasks: [UUID: (chat: UUID, task: Task<Void, Never>)] = [:]
    /// The turn's stream has armed its own limit (`armTurnLimit`): from there the turn clock no longer counts.
    @ObservationIgnored private var streamClockArmed = false

    /// ★ Fix-up 3 (9) — the turn limit (`AnswerCap.wallClockSeconds` of running time, ticks as `armTurnLimit`'s) from a bound
    /// call's first moment until its stream arms the stream's own limit: the library read, a model load ("Load and ask"),
    /// Continue's request, and the whole of a held-answer resume. A plan card waiting doesn't count (nor does "Read them
    /// all", chosen on it: the stream's limit is re-armed after it). When it's reached the call is cancelled the way Stop
    /// cancels one, and its answer says it ran too long.
    private func turnClock(scope: ChatTurnScope, work: Task<Void, Never>, resume: Bool) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            let limit = AnswerCap.wallClockSeconds
            var ran: Double = 0
            var last = ContinuousClock.now
            while ran < limit {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                let now = ContinuousClock.now
                let d = now - last
                last = now
                guard let self else { return }
                if !resume, self.streamClockArmed || self.pendingPlan != nil { continue }
                ran += min(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18, 2)
            }
            guard let self, !Task.isCancelled else { return }
            if !resume {
                self.walkAwayEndWhy = self.walkAwayEndWhy ?? "the turn limit (\(Int(limit)) s of running time) before the answer began"
                if self.stopRequest == nil { self.stopRequest = .tooLong }
            }
            ChatBoundary.log("the turn limit stopped \(resume ? "a held-answer resume" : "a turn before its answer began (the library read, a model load or Continue's request)")")
            #if DEBUG
            Self.debugTurnClockStops += 1
            #endif
            work.cancel()
        }
    }

    /// ★ Fix-up 3 (9) — a turn stopped before its request formed (Stop or the turn limit during the library read, its chat
    /// deleted) sends nothing: the send paths throw here, and their catch keeps the question with the stop's line.
    /// The control flag (`ChatFx3Old`), false in a Release build.
    nonisolated static var debugFx3OldValue: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "ChatFx3Old")
        #else
        return false
        #endif
    }
    /// Review fix fx3 #5 — the time a read is recorded with: when its turn read it (`read`), or (the control) the write's.
    nonisolated static func fx3ReadTime(_ read: Double, _ now: Double) -> Double {
        #if DEBUG
        if debugFx3ReviewOld { return now }
        #endif
        return read
    }
    #if DEBUG
    /// Review round 4 — the control flag (`Fx3Review4Old`): the code of 81874a9a, for its rows.
    nonisolated static var debugFx3Review4Old: Bool { UserDefaults.standard.bool(forKey: "Fx3Review4Old") }
    /// Review round 3 — the control flag (`Fx3Review3Old`): the code before round 3's fixes, for their rows.
    nonisolated static var debugFx3Review3Old: Bool { UserDefaults.standard.bool(forKey: "Fx3Review3Old") }
    /// Review round 2 (R2-1…R2-5) — the control flag (`Fx3Review2Old`): the code of ecf90719, for their rows.
    nonisolated static var debugFx3Review2Old: Bool { UserDefaults.standard.bool(forKey: "Fx3Review2Old") }
    /// Review fixes fx3 #3–#6 — the control flag (`Fx3ReviewOld`): the code before those fixes, for their self-test rows.
    nonisolated static var debugFx3ReviewOld: Bool { UserDefaults.standard.bool(forKey: "Fx3ReviewOld") }
    #endif
    nonisolated static func checkStoppedBeforeSending() throws {
        #if DEBUG
        if debugFx3OldValue { return }
        #endif
        try Task.checkCancellation()
    }

    /// The session can start a turn for `chat`: no other turn holds it (a resume of this same chat may run beside one),
    /// and no other chat's turn is parked.
    private func canStartTurn(_ chat: UUID) -> Bool {
        !runningMainTurn && (runningTurnChat == nil || runningTurnChat == chat) && (parked == nil || parked?.chat == chat)
    }
    /// ★ Review s69d — a turn that couldn't start now: not started, nothing taken or sent (logged; counted in DEBUG).
    private func refusedStart(_ chat: UUID) {
        ChatBoundary.log(runningTurnChat == chat ? "a second start while this chat's turn is under way was not taken"
                                                 : "a turn asked while another chat's answer is written was not started (nothing waits)")
        #if DEBUG
        Self.debugRefusedStarts += 1
        #endif
    }

    /// ★ Review s69 (finding 1) — every turn runs bound to its chat. The app's turns start with `startTurn` (the Ask bar, the
    /// Sample's questions, the two offers: `LibrarianState.startAsk` / `startWebSearchOffer` / `startReadInFullOffer`); a
    /// caller that forgot is bound here, at its start, and logged (content-free) so it shows in the walk-away log. The turn
    /// funnels (`LibrarianState.groundedSend`, the offers' accepts) run through this, so a new button can't start an unbound
    /// turn.
    func ensureBound(_ what: String, _ body: @escaping @MainActor () async -> Void) async {
        #if DEBUG
        if Self.debugOldEntryPaths { await body(); return }   // the control: the code before review s69
        #endif
        if turnChatID != nil { await body(); return }
        ChatBoundary.log("a turn (\(what)) started without startTurn: bound to its chat at its start")
        #if DEBUG
        Self.debugUnboundStarts += 1
        #endif
        await bound(body)
    }

    #if DEBUG
    /// Review s69 — the self-tests' control: the entry points as they were at ec82e054 (a bare `Task`, no binding).
    static var debugOldEntryPaths: Bool { UserDefaults.standard.bool(forKey: "ChatEntryOldPaths") }
    /// Review s69e — the self-tests' control: c56b07ab's guards (the busy check, the composer cleared before the start, the
    /// pick-up taken out before its re-ask, Reconcile's cancel first, a deleted chat's turn left running).
    static var debugS69eOld: Bool { UserDefaults.standard.bool(forKey: "ChatS69eOld") }
    /// ★ Fix-up 3 (9) — the self-tests' control: f7096bf0's chat-boundary edges (no task per bound call, no turn clock, a
    /// stopped partial marks "New answer", a late note dropped, a deleted chat's resume left running).
    static var debugFx3Old: Bool { UserDefaults.standard.bool(forKey: "ChatFx3Old") }
    /// How many turns the turn clock stopped.
    nonisolated(unsafe) static var debugTurnClockStops = 0
    /// How many turns reached `ensureBound` unbound (the app's own entry points never do).
    nonisolated(unsafe) static var debugUnboundStarts = 0
    /// Review s69e — the self-tests' stand-in for "Load and ask"'s model load (held as long as the row needs), and its offer.
    nonisolated(unsafe) static var debugCatalogLoad: (@MainActor (String) async -> Void)?
    func debugSetLoadOffer(_ tag: String?) { loadOfferTag = tag }
    /// Review s69d — how many turn starts were refused (`refusedStart`).
    nonisolated(unsafe) static var debugRefusedStarts = 0
    /// The chat-boundary self-tests — run once, awaited, at a turn's first answer words (inside the turn): the test leaves
    /// and returns, opens another chat, deletes one, outside the turn, at a deterministic point.
    nonisolated(unsafe) static var debugMidTurn: (@MainActor () async -> Void)?
    func debugMidTurnPoint() async {
        guard let h = Self.debugMidTurn else { return }
        Self.debugMidTurn = nil
        await h()
    }
    #endif

    /// "New chat" affordance. Identical to `reset()` — kept as a named
    /// entry point so call sites (Chats list "+" button, future entry
    /// points) read intent rather than mechanism.
    func startNew() {
        reset()
    }

    // MARK: - Persistence seam (ChatStore)

    /// Upsert the current chat into the store and write to disk.
    /// No-op when the session is empty or the store hasn't been wired.
    ///
    /// Snapshot the live state, then BUILD THE CHAT RECORD INSIDE the
    /// Task — not before it. Building eagerly with `updatedAt = Date()`
    /// and writing inside a lagging Task lets a late flush land AFTER
    /// a freshly-arrived FM title update, which previously clobbered
    /// the title (the "appears then reverts" bug). Building at write
    /// time keeps the timestamp honest; `ChatStore.upsert` additionally
    /// refuses to touch `title` on existing-id updates so this race is
    /// also closed at the store layer (belt + suspenders).
    func flush() {
        // ★ BUG 36 — fold the in-flight partial into the persisted snapshot. The
        // live tail lives in `streamingText` (not `messages`) for render
        // isolation; persistence needs it too, so a background / drop / kill
        // mid-stream keeps what's on screen. Keyed by the stable
        // `streamingMessageID` so a later completion or continuation upserts onto
        // the SAME turn (no duplicate) rather than appending a second bubble.
        var snapshotMessages = messages
        if isStreaming {
            let partial = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !partial.isEmpty {
                // Tag with the live requestID (D3) so an app KILL mid-stream restores a
                // partial that still knows how to resume the held answer on next launch.
                var m = Message(id: streamingMessageID, role: .assistant, text: partial, isPartial: true, requestID: currentRequestID)
                // Walk-away — a turn iOS is ending is saved already stopped, with its line, in case iOS ends AirPad too.
                if let cut = inflightCut { m.isPartial = nil; m.stopped = cut.stop; m.walkAwayNote = cut.note }
                snapshotMessages.append(m)
            }
        }
        guard let store, !snapshotMessages.isEmpty else { return }
        // ★ Amend 12-28e — a turn whose chat was left saves its OWN chat (its record, its room), and never makes it the
        // active chat; a turn with neither its chat open nor parked saves nothing.
        let side = inParkedTurn ? parked : nil
        if inParkedTurn, side?.chat != id { ChatBoundary.log("a save for a chat neither open nor parked was dropped"); return }
        // This non-empty session IS the active chat — mark it so a cold launch
        // resumes it. Cleared by reset() when the user ends the chat.
        if side == nil { Self.persistedActiveChatID = id.uuidString }
        let snapshotID = id
        let snapshotCreatedAt = side?.createdAt ?? createdAt
        let snapshotRoom = side != nil ? side!.room : room
        let snapshotWorkingSet = side?.workingSet ?? workingSet   // BN4 — persist what's open with the chat
        Task {
            let chat = Chat(
                id: snapshotID,
                title: Self.truncationTitle(from: snapshotMessages),
                createdAt: snapshotCreatedAt,
                updatedAt: Date(),
                messages: snapshotMessages,
                room: snapshotRoom,
                workingSet: snapshotWorkingSet
            )
            store.upsert(chat)
            await store.save()
        }
    }

    /// One-shot resume on first ChatView appearance. If the live session
    /// is empty (cold launch, no prior in-app activity) and the store
    /// holds a most-recent chat, hydrate this session from it so the
    /// user lands back in their last conversation. Guarded by
    /// `didRestore` so it never clobbers an in-progress session.
    func restoreIfNeededFromStore() async {
        guard !didRestore, !isStreaming, messages.isEmpty, let store else { return }
        didRestore = true
        await store.loadIfNeeded()
        await ChatReading.shared.loadIfNeeded()
        // Resume ONLY the explicitly-active (unended) chat. Save / Delete / New
        // route through reset(), which clears the pointer — so an ended chat
        // stays in the Chats list without returning as a live session. No
        // pointer (fresh launch, or last chat was ended) ⇒ start empty.
        guard let activeID = Self.persistedActiveChatID,
              let chat = store.chats.first(where: { $0.id.uuidString == activeID }) else { return }
        id = chat.id
        createdAt = chat.createdAt
        messages = chat.messages
        room = chat.room   // AH2 — the resumed chat keeps its room tag
        workingSet = chat.workingSet   // BN4 — the resumed chat keeps what was read in full
        chatOpened()   // ★ amend 12-28e
    }

    /// Header / list display title. Reads the stored title from
    /// `ChatStore` for this chat's id — the FM title once it lands,
    /// otherwise the insert-time truncation. Falls back to the live
    /// truncation for a brand-new chat not yet flushed, and finally
    /// to "Chat" for an empty session. Observable: when
    /// `chatStore.updateTitle` lands, this getter re-reads through the
    /// observable `chats` array and SwiftUI updates the header.
    var displayTitle: String {
        if let store,
           let stored = store.chats.first(where: { $0.id == id }) {
            let t = stored.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        let derived = Self.truncationTitle(from: messages)
        return derived.isEmpty ? "Chat" : derived
    }

    /// Truncation-fallback title — first user message clipped to ~40
    /// chars. Used at INSERT time as the seed for a new chat in the
    /// store; after that, title is owned solely by
    /// `ChatStore.updateTitle(id:title:)`. Static so `flush()` can
    /// compute it from a captured message snapshot inside a Task.
    private static func truncationTitle(from messages: [Message]) -> String {
        guard let first = messages.first(where: { $0.role == .user }) else { return "" }
        let t = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 40 ? String(t.prefix(40)) + "…" : t
    }

    // MARK: - FM title generation (background, refusal-safe)

    /// Fire-once trigger run after the first turn commits. Captures the
    /// first user + assistant texts and the current chat id, marks the
    /// guard immediately, then dispatches a detached Task so the title
    /// call doesn't sit on the MainActor's queue or hold up the next
    /// user turn. The store hop on success is async (@MainActor); a
    /// failure / refusal / no-op leaves the fallback title intact.
    private func scheduleTitleGenerationIfNeeded() {
        guard !didGenerateTitle, !suppressTitleGeneration else { return }
        // Walk-away — never start a model call while AirPad is away (an on-device call holds an assertion iOS ends the app
        // over; measured s50). The title is made after the next turn in the app.
        guard !WalkAway.isAway || !WalkAway.enabled else { return }
        // live-23 (5b) — titles come from the first ANSWERED exchange; a declined turn never titles a chat (T saw
        // "Unable to work with that request"). Until something is answered the chat keeps its fallback title.
        let answered = Self.withoutDeclined(messages.filter { $0.role != .activity })
        guard let firstUser = answered.first(where: { $0.role == .user })?.text else { return }
        guard let firstAssistant = answered.first(where: { $0.role == .assistant && $0.isPartial != true })?.text else { return }
        didGenerateTitle = true
        let chatID = self.id
        let storeRef = store
        // T ruling (2026-10-09, cache-friendly follow-ups) — on a Library chat the title request EXTENDS the chat's own
        // prompt (system + the sent packet + the answer, then "title this"): Ollama keeps one cached prompt, and a
        // separate short title request evicted the 7k-token packet the follow-up was about to reuse (measured: the
        // follow-up re-prefilled, 26.9 s). Sharing the prefix keeps it cached; other chats keep the short request.
        // Cloud keys first cut — with Claude answering, the title is the user's own model's job (`generate`, local).
        let cloudAnswering: Bool = { if case .anthropic = ModelRouter.active { return true } else { return false } }()
        if !cloudAnswering, let first = answered.first(where: { $0.role == .user }), let packet = first.modelText, let sp = first.systemPrompt {
            let window = ModelRouter.contextWindowTokens
            Task.detached(priority: .utility) {
                await Self.generateTitleSharingPrefix(chatID: chatID, systemPrompt: sp, packet: packet,
                                                      answer: firstAssistant, numCtx: window, store: storeRef)
            }
            return
        }
        Task.detached(priority: .utility) {
            await Self.generateTitle(
                chatID: chatID,
                firstUser: firstUser,
                firstAssistant: firstAssistant,
                store: storeRef
            )
        }
    }

    private static let titleSystemPrompt = """
    You write short, specific titles. Output ONLY the title — 3 to 6 words, no \
    quotes, no punctuation at the end, no preamble. If you cannot, output nothing.
    """

    /// Static so the detached Task captures only primitives + a weak
    /// store reference — no `self`. All FM errors / sanitizer rejections
    /// are silent: the existing truncation fallback in the store stays.
    private static func generateTitle(
        chatID: UUID,
        firstUser: String,
        firstAssistant: String,
        store: ChatStore?
    ) async {
        let userExcerpt = String(firstUser.prefix(500))
        let assistantExcerpt = String(firstAssistant.prefix(500))
        let userPrompt = """
        Title this conversation:

        User: \(userExcerpt)
        Assistant: \(assistantExcerpt)
        """
        do {
            let raw = try await ModelRouter.generate(
                systemPrompt: titleSystemPrompt,
                userPrompt: userPrompt,
                maxTokens: 64   // live-29 (2) — a title is a few words (the shared-prefix title is capped the same)
            )
            guard let cleaned = sanitizeTitleCandidate(raw) else { return }
            await store?.updateTitle(id: chatID, title: cleaned)
        } catch {
            // Silent no-op — refusal/error is expected (~18%); the
            // truncation fallback already in the store stays put.
        }
    }

    private static func generateTitleSharingPrefix(chatID: UUID, systemPrompt: String, packet: String, answer: String,
                                                   numCtx: Int, store: ChatStore?) async {
        var raw = ""
        do {
            for try await d in ModelRouter.generateStreaming(
                systemPrompt: systemPrompt,
                history: [["role": "user", "content": packet], ["role": "assistant", "content": answer]],
                userContent: "Now write a title for this conversation. Output ONLY the title — 3 to 6 words, no quotes, no punctuation at the end, no preamble.",
                numCtx: numCtx, maxTokens: 64) {   // live-28 (1) — a title is a few words; never an open-ended generation
                if case .answer(let t) = d { raw += t }
                if raw.count > 200 { break }
            }
        } catch { return }   // silent: the truncation title stays
        guard let cleaned = sanitizeTitleCandidate(raw) else { return }
        await store?.updateTitle(id: chatID, title: cleaned)
    }

    /// Conservative sanitizer / validator. Strips quotes + trailing
    /// punctuation, takes first line only, caps length. Rejects (returns
    /// nil) on empty, refusal-prefix prose, >10 words, or a long
    /// sentence-shaped result. When unsure, reject → keep the fallback.
    private static func sanitizeTitleCandidate(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstLine = s.split(whereSeparator: { $0.isNewline }).first { s = MarkdownPlain.label(String(firstLine)) }   // live-29 (B4): "## Title" / "**Title**"
        // First line only — guards against multi-paragraph refusals
        // that happen to start with a plausible-looking phrase.
        if let firstLine = s.split(whereSeparator: { $0.isNewline }).first {
            s = String(firstLine)
        }
        // Strip surrounding ASCII + curly quotes / backticks.
        let quoteSet = CharacterSet(charactersIn: "\"'`\u{201C}\u{201D}\u{2018}\u{2019}")
        s = s.trimmingCharacters(in: quoteSet)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Collapse internal whitespace runs to single spaces.
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if s.isEmpty { return nil }
        // Refusal-prose sentinels.
        let lower = s.lowercased()
        let refusalPrefixes = [
            "i'm sorry", "im sorry", "i am sorry",
            "i cannot", "i can't", "i can not",
            "as an", "as a language model",
            "sure,", "here is", "here's", "title:",
            // live-23 (5b) — a refusal paraphrased as a title ("Unable to work with that request").
            "unable to", "cannot ", "can't ", "declined", "request denied", "not able to"
        ]
        for p in refusalPrefixes {
            if lower.hasPrefix(p) { return nil }
        }
        // Word-count cap — 3–6 was asked for; allow a little slack but
        // anything >10 is prose, not a title.
        let words = s.split(whereSeparator: { $0.isWhitespace })
        if words.count > 10 { return nil }
        // Long sentence-shaped result — probably explanatory text.
        if s.hasSuffix(".") && s.count > 40 { return nil }
        // Drop trailing punctuation per the system prompt instruction.
        while let last = s.last, ".!?;:,".contains(last) {
            s.removeLast()
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 48 { s = String(s.prefix(48)) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tiny / pure-punctuation results — reject.
        if s.count < 2 { return nil }
        return TitleCase.apply(s)   // live-28 (A3) — a model-written chat title is Title Case (the fallback isn't)
    }

    #if DEBUG
    /// live-23 (5b) — the title sanitizer, for `-AppleChatSelfTest`.
    static func debugSanitizeTitle(_ raw: String) -> String? { sanitizeTitleCandidate(raw) }
    #endif
}

/// live-32 (A1) — every ↻ / Retry tap, accepted or rejected with the reason and the last rows' kinds (never their text),
/// for "Copy Librarian log" on TestFlight (T: "regenerate sometimes does nothing" — the next dead tap explains itself).
enum RetryTrace {
    nonisolated(unsafe) private static var lines: [String] = []
    private static let lock = NSLock()
    @MainActor static func note(_ what: String, rows: [ChatSession.Message]) {
        #if DEBUG || TESTFLIGHT
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let tail = rows.suffix(4).map { m -> String in
            m.role == .assistant ? (m.stopped != nil ? "answer(stopped)" : m.isPartial == true ? "answer(partial)" : "answer") : m.role.rawValue
        }.joined(separator: " → ")
        lock.withLock {
            lines.append("\(f.string(from: Date())) \(what) · last rows: \(tail)")
            if lines.count > 20 { lines.removeFirst(lines.count - 20) }
        }
        #endif
    }
    static func text() -> String {
        lock.withLock { lines.isEmpty ? "(no regenerate / retry taps yet)" : "Regenerate / retry taps:\n" + lines.joined(separator: "\n") }
    }
}

// MARK: - Part K (K2) — what AirPad gathered by itself is left out, not stopped

extension ChatSession {
    /// What a Claude turn's request is made of, as far as the Private check may change it: the carried conversation, this
    /// question's material, turn line facts, pictures, and what it lists as read.
    struct PrivateWork {
        var carry: [CloudDraft.Turn]
        var material: String
        var facts: ClaudeChat.TurnFacts
        var question: String
        var pictures: [ModelPicture]
        var citations: [Message.Citation]
        var packetReads: [CloudReadEntry]
        var reads: [ChatReadingRecord.Read]
        /// The plus's entry: the user pointed at it (a match in it stops and asks).
        var chosenEntry: String? = nil
        /// This question's material is an attached file's text: the user attached it (a match in it stops and asks).
        var materialIsFile = false
        /// ★ Review fix R3-6 — earlier questions whose message carries an attached file's text (a match there stops and asks).
        var fileQuestions: Set<UUID> = []
        /// ★ Review fix R3-6 — the cuts made in carried packets (kept in the sidecar by the turn).
        struct CarriedCut: Equatable, Sendable { let question: UUID; let number: Int? }
        var carriedCuts: [CarriedCut] = []

        /// The question's message, built as `sendClaudeChat` builds it (byte for byte when nothing was left out).
        var full: String { ClaudeChat.message(material: material, turnLine: ClaudeChat.turnLine(facts), question: question) }
        var lastTurn: CloudDraft.Turn { .init(role: "user", content: full, typed: [question]) }

        /// One entry leaves this question: its block (by its number, as Part E cuts it), its record, its pictures.
        mutating func removeEntry(_ id: String) {
            let numbers = Set(citations.filter { $0.nodeID == id }.map(\.index) + reads.filter { $0.id == id }.compactMap(\.n))
            if !numbers.isEmpty { material = PacketCut.remove(numbers, from: material) }
            let wasWhole = reads.contains { $0.id == id && $0.whole }
            let wasRead = reads.contains { $0.id == id }
            citations.removeAll { $0.nodeID == id }
            reads.removeAll { $0.id == id }
            packetReads.removeAll { $0.nodeID == id }
            pictures.removeAll { $0.origin == .entry && $0.nodeID == id }
            if wasWhole { facts.entriesWhole = max(0, facts.entriesWhole - 1) }
            else if wasRead { if facts.passages > 0 { facts.passages -= 1 } else { facts.entriesLines = max(0, facts.entriesLines - 1) } }
            facts.pictures = pictures
        }
        /// All of this question's reading leaves it (the match isn't in one entry's block: the computed facts, or across
        /// blocks). An attached picture stays.
        mutating func removeAllMaterial() {
            material = ""
            citations = []; reads = []; packetReads = []
            pictures.removeAll { $0.origin == .entry }
            facts.entriesWhole = 0; facts.entriesLines = 0; facts.passages = 0; facts.rereadEntries = 0; facts.picturesNotShown = 0
            facts.pictures = pictures
        }
    }

    /// At most this many things are left out of one request before the check stops instead (a request that keeps
    /// matching after this many is not one to keep cutting).
    static let maxLeftOut = 24

    /// Seals a Claude turn's request, leaving out what AirPad gathered by itself whenever the check catches it, checking
    /// the rebuilt request again each time. Throws the check's error when the match is in something the user attached or
    /// pointed at, an earlier answer, or the system prompt — those stop and ask (K3).
    static func sealDropping(_ start: PrivateWork, make: (PrivateWork) -> CloudDraft) async throws
        -> (sealed: SealedCloudRequest, work: PrivateWork, leftOut: [CloudBoundary.Hit]) {
        var work = start
        var hits: [CloudBoundary.Hit] = []
        var f: CloudBoundary.Fingerprints? = nil
        while true {
            let draft = make(work)
            do {
                return (try await CloudBoundary.seal(draft), work, hits)
            } catch let e as CloudBoundaryError {
                guard let hit = e.hit else { throw e }
                if f == nil { f = CloudBoundary.fingerprints(await CloudBoundary.privateEntries()) }
                let fp = f!, own = draft.ownWords
                let holds: (CloudDraft.Turn) -> Bool = { turn in
                    turn.scanned.map { CloudBoundary.matchPrivate(in: [$0], exempt: nil, ownWords: own, fingerprints: fp) != nil } ?? false
                }
                guard hits.count < maxLeftOut, leaveOut(hit, messages: draft.messages, from: &work, holds: holds) else {
                    throw SealStopped(error: e, wayOn: wayOn(for: hit, in: draft, holds: holds))
                }
                PrivateCheckLog.note(.leftOut, hit)
                hits.append(hit)
            }
        }
    }

    /// Leaves out what the hit points at when AirPad gathered it by itself; false when it is the user's (an attached
    /// picture or file, the plus's entry), an earlier answer, the system prompt, or can't be found. `holds` says whether a
    /// message still holds a Private match on its own.
    nonisolated static func leaveOut(_ hit: CloudBoundary.Hit, messages: [CloudDraft.Turn], from w: inout PrivateWork,
                                     holds: (CloudDraft.Turn) -> Bool) -> Bool {
        // ★ Review s67 5 — the last message can begin with carried material merged into it (the held block before the new
        // question): a match there, not in this question's own message, is the carried path's.
        if hit.place == .thisTurn, !holds(w.lastTurn), let i = hit.messageIndex, i < messages.count, !messages[i].sourceIDs.isEmpty {
            return leaveOutCarried(ids: Set(messages[i].sourceIDs), from: &w, holds: holds)
        }
        switch hit.place {
        case .thisTurn:
            guard !w.materialIsFile, !w.material.isEmpty else { return false }
            if holds(w.lastTurn) {
                // The entry whose block holds it: cut by its number, the rest of the reading stays.
                for c in w.citations.sorted(by: { $0.index < $1.index }) {
                    var trial = w
                    trial.material = PacketCut.remove([c.index], from: w.material)
                    guard trial.material != w.material, !holds(trial.lastTurn) else { continue }
                    if let id = c.nodeID {
                        guard id != w.chosenEntry else { return false }
                        w.removeEntry(id)
                    } else {
                        w.material = trial.material
                        w.citations.removeAll { $0.index == c.index }
                    }
                    return true
                }
            }
            if let chosen = w.chosenEntry, w.packetReads.contains(where: { $0.nodeID == chosen }) { return false }
            w.removeAllMaterial()
            return true
        case .carried:
            guard let i = hit.messageIndex, i < messages.count, !messages[i].sourceIDs.isEmpty else { return false }
            return leaveOutCarried(ids: Set(messages[i].sourceIDs), from: &w, holds: holds)
        case .picture:
            guard let h = hit.pictureHash else { return false }
            if let k = w.pictures.firstIndex(where: { $0.sentHash == h }) {
                let p = w.pictures[k]
                // A picture the user attached, or one of the entry he chose: his own act — stop and ask.
                guard p.origin == .entry, p.nodeID == nil || p.nodeID != w.chosenEntry else { return false }
                w.pictures.remove(at: k)
                w.facts.pictures = w.pictures
                return true
            }
            for k in w.carry.indices {
                guard let j = w.carry[k].pictures.firstIndex(where: { $0.sentHash == h }) else { continue }
                guard w.carry[k].pictures[j].origin == .entry else { return false }
                w.carry[k].pictures.remove(at: j)
                return true
            }
            return false
        default:
            return false
        }
    }

    /// A carried message (by the questions it came from) holding a Private match: one entry's block cut by its number, or
    /// that question as typed. False when it can't be cut or it holds an attached file's text (the user's).
    nonisolated static func leaveOutCarried(ids: Set<UUID>, from w: inout PrivateWork, holds: (CloudDraft.Turn) -> Bool) -> Bool {
        do {
            // ★ Review fix R3-6 — an attached file's text is the user's: never cut to "as typed" without asking.
            guard ids.isDisjoint(with: w.fileQuestions) else { return false }
            var changed = false
            for k in w.carry.indices where w.carry[k].role == "user" && !ids.isDisjoint(with: w.carry[k].sourceIDs) {
                let turn = w.carry[k]
                guard holds(turn) else { continue }
                var cut: CloudDraft.Turn? = nil
                var cutNumber: Int? = nil
                for n in packetNumbers(turn.content) {
                    var c = turn
                    c.content = PacketCut.remove([n], from: turn.content)
                    if c.content != turn.content, !holds(c) { cut = c; cutNumber = n; break }
                }
                if cut == nil, turn.content.hasPrefix(heldAgainHeading) {
                    // ★ Review s67 9 — the held block, where no one entry's block clears it: the whole block leaves this request
                    // (an empty turn is dropped when the request is built), and its source questions are NOT marked "as typed"
                    // (the block is built again next time, and checked again).
                    var c = turn
                    c.content = ""
                    w.carry[k] = c
                    changed = true
                    continue
                }
                if cut == nil {
                    // Not one entry's block: that question goes as typed (its pictures and files are checked on their own).
                    var c = turn
                    c.content = turn.typed.first ?? ""
                    guard !holds(c) else { return false }
                    cut = c
                }
                w.carry[k] = cut!
                for q in turn.sourceIDs { w.carriedCuts.append(.init(question: q, number: cutNumber)) }
                changed = true
            }
            return changed
        }
    }

    /// The entry numbers a packet's blocks carry ("[n] " at the start of a line), in order.
    nonisolated static func packetNumbers(_ packet: String) -> [Int] {
        guard let re = try? NSRegularExpression(pattern: #"(?m)^\[(\d+)\] "#) else { return [] }
        let ns = packet as NSString
        var out: [Int] = []
        for m in re.matches(in: packet, range: NSRange(location: 0, length: ns.length)) {
            if let n = Int(ns.substring(with: m.range(at: 1))), !out.contains(n) { out.append(n) }
        }
        return out
    }
}

/// Part K (K6) — one content-free line on every stop and every thing left out: which rule fired and where it matched.
/// Never the words, never the entry, never its id.
enum PrivateCheckLog {
    enum Outcome: String { case stopped, leftOut = "left out" }
    nonisolated(unsafe) private static var lines: [String] = []
    private static let lock = NSLock()
    static func line(_ outcome: Outcome, _ hit: CloudBoundary.Hit) -> String { "Private check \(outcome.rawValue) · \(hit.line)" }
    static func note(_ outcome: Outcome, _ hit: CloudBoundary.Hit) {
        let l = line(outcome, hit)
        NSLog("[CloudBoundary] %@", l)
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        lock.withLock {
            lines.append("\(f.string(from: Date())) \(l)")
            if lines.count > 40 { lines.removeFirst(lines.count - 40) }
        }
    }
    static var recent: [String] { lock.withLock { lines } }
    static func text() -> String {
        lock.withLock { lines.isEmpty ? "(the Private check stopped or left out nothing yet)" : "Private check:\n" + lines.joined(separator: "\n") }
    }
}


// MARK: - Part K (K3) — a stop names the entry and always has a way on

/// A request the Private check stopped, with the way on the banner offers. Its description is content-free (K6).
struct SealStopped: Error, CustomStringConvertible, CustomDebugStringConvertible {
    let error: CloudBoundaryError
    let wayOn: ChatSession.PrivateStop.WayOn
    var description: String { error.description }
    var debugDescription: String { error.description }
}

extension ChatSession {
    /// What the banner shows for a stop (on this device only: the entry's name and the matched words) and its way on.
    struct PrivateStop: Equatable {
        enum WayOn: Equatable {
            /// Ask the question again: what the user attached or chose for it was taken once and isn't sent again.
            case resend
            /// Leave these exchanges (message ids) out of what is sent from now on; they stay on screen, marked.
            case exclude([UUID])
            /// Take a carried picture or file out of the chat (Part E's key), then ask again.
            case dropKey(String)
            /// Nothing can be left out (AirPad's own instructions): only "Open the entry".
            case none
        }
        var hit: CloudBoundary.Hit
        var wayOn: WayOn
        /// ★ Review fix R3-3 — the question it stopped (the chat's last user message when it stopped).
        var question: UUID? = nil
        var canContinue: Bool { wayOn != .none }
        var entryID: String? { hit.entryID.flatMap { $0.isEmpty ? nil : $0 } }

        // Drafts, T's to art-direct.
        static let continueLabel = "Continue without it"
        static let openLabel = "Open the entry"
        /// "Nothing was sent: an earlier answer in this chat matched “Lantern quay ledger”, an entry marked Private."
        var headline: String {
            // ★ Review fix R3-4 — a picture from an entry the question doesn't read (not a Private match): named too (draft).
            if hit.rule == .listing, let t = hit.entryTitle, !t.isEmpty {
                return "Nothing was sent: \(whereText) is from \u{201C}\(t)\u{201D}, an entry this question doesn't read."
            }
            let whose = (hit.entryTitle?.isEmpty == false) ? "\u{201C}\(hit.entryTitle!)\u{201D}, an entry marked Private" : "an entry marked Private"
            return "Nothing was sent: \(whereText) matched \(whose)."
        }
        var whereText: String {
            switch hit.place {
            case .answer: return wayOn == .resend ? "this answer" : "an earlier answer in this chat"
            case .carried: return "something an earlier question read"
            case .thisTurn: return hit.rule == .readEntry ? "an entry this question read" : "what this question reads"
            case .picture: if case .dropKey = wayOn { return "a picture attached earlier in this chat" } else { return "the attached picture" }
            case .file: if case .dropKey = wayOn { return "a file attached earlier in this chat" } else { return "the attached file" }
            case .toolResult: return "a look-up's result"
            case .system: return "AirPad's instructions to Claude"
            case .search: return "a search's words"
            }
        }
        /// "Matched: “counts eleven lamps along the quay”" (on this device only).
        var detail: String? {
            switch hit.rule {
            case .words, .title, .fileName: return hit.matched.isEmpty ? nil : "Matched: \u{201C}\(hit.matched)\u{201D}"
            case .id: return "Matched: the entry's id"
            case .pictureByte: return "Matched: the same picture"
            case .pictureLook: return "Matched: a picture that looks the same"
            case .pictureEntry: return "Matched: a picture from that entry"
            case .fileByte: return "Matched: the same file"
            case .readEntry: return "It was marked Private while the card waited"
            case .listing: return nil
            }
        }
    }

    /// A Private stop from a plain `seal` (the plain lane): the error with its way on.
    @MainActor static func stopped(_ e: CloudBoundaryError, draft: CloudDraft) async -> Error {
        guard let hit = e.hit else { return e }
        let fp = CloudBoundary.fingerprints(await CloudBoundary.privateEntries())
        let own = draft.ownWords
        return SealStopped(error: e, wayOn: wayOn(for: hit, in: draft, holds: { turn in
            turn.scanned.map { CloudBoundary.matchPrivate(in: [$0], exempt: nil, ownWords: own, fingerprints: fp) != nil } ?? false
        }))
    }

    /// The way on for a stop: what "Continue without it" leaves out.
    @MainActor static func wayOn(for hit: CloudBoundary.Hit, in draft: CloudDraft, holds: (CloudDraft.Turn) -> Bool) -> PrivateStop.WayOn {
        let last = draft.messages.count - 1
        switch hit.place {
        case .answer, .carried:
            guard let i = hit.messageIndex, i < last else { return .resend }
            return .exclude(excludedExchanges(draft, from: i, holds: holds))
        case .picture:
            if let i = hit.messageIndex, i < last, let h = hit.pictureHash { return .dropKey("pic:" + h) }
            return .resend
        case .file:
            if let i = hit.messageIndex, i < last, let sha = hit.fileSHA { return .dropKey("file:" + sha) }
            return .resend
        case .system:
            return .none
        default:
            return .resend
        }
    }

    /// K4 — the exchanges "Continue without it" leaves out: the one the match is in, and every other earlier exchange
    /// whose answer (or question's material) holds a Private match on its own, so the chat stops once, not once per answer.
    /// An exchange is a question and its answer.
    nonisolated static func excludedExchanges(_ draft: CloudDraft, from index: Int, holds: (CloudDraft.Turn) -> Bool) -> [UUID] {
        let msgs = draft.messages
        let last = msgs.count - 1
        var hitIdx = Set([index])
        for i in 0..<max(0, last) where holds(msgs[i]) { hitIdx.insert(i) }
        var out: [UUID] = []
        for i in hitIdx.sorted() {
            var take = [i]
            if msgs[i].role == "assistant", i > 0, msgs[i - 1].role == "user" { take.append(i - 1) }
            if msgs[i].role == "user", i + 1 < last, msgs[i + 1].role == "assistant" { take.append(i + 1) }
            for k in take { for id in msgs[k].sourceIDs where !out.contains(id) { out.append(id) } }
        }
        return out
    }

    /// ★ K3/K4 — "Continue without it": leave out what the stop matched (as its way on says), then ask the question again.
    func continueWithoutPrivate() async { await bound { await self.continueWithoutPrivateBound() } }   // ★ amend 12-28e — bound to its chat
    private func continueWithoutPrivateBound() async {
        // ★ Review fix R3-3 — only the stop for the question still waiting, on Claude: anything else is stale (cleared, nothing
        // written, nothing asked).
        guard let stop = currentPrivateStop else { clearError(); return }
        guard stop.canContinue, !isStreaming else { return }
        switch stop.wayOn {
        case .exclude(let ids): for m in ids { ChatReading.shared.drop(chat: id, key: Self.notSentKey(m)) }
        case .dropKey(let k): ChatReading.shared.drop(chat: id, key: k)
        case .resend, .none: break
        }
        clearError()
        // ★ Review s66 fix 5 — a stop while away keeps the answer so far (R3-2), so the last exchange is answered and a
        // retry would be rejected: ask it again in place of the kept partial (↻'s path) instead.
        if lastExchange()?.answered == true { await regenerateLast() } else { await retryLastUserTurn() }
    }
    /// K4 — the sidecar key of a message left out of what goes to Claude ("Continue without it"): by message id, so it works
    /// for a chat made on a build that kept no record of it.
    nonisolated static func notSentKey(_ m: UUID) -> String { "msg:" + m.uuidString }
}
