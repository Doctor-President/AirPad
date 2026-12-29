import Foundation
import UIKit
import UserNotifications

/// Walk-away (Librarian rebuild, T 12-21: "yes please" to folding it into the rebuild as four rules of the send path).
/// Built from the spike (`spike-walk-away` 7502ad04, the reference, not merged), with no testing switch:
///
/// 1. **Any request the Librarian makes can be handed to iOS when the user leaves or locks the phone.** Every route
///    offers its request as it starts (`offerServerRecipe` / `Turn.claudeRecipe`). At the moment of leaving (resign
///    active: lock, Home, app switcher), a Claude or own-server turn still streaming is handed to a background
///    `URLSession` as the same request; the foreground stream stops and the turn reads "Finishing while you're away…".
///    A request formed while the app is already away (the turn was still reading the library or searching when the user
///    left) is handed over the moment it is offered. Both copies STREAM: the system's session re-sent a silent
///    (non-streamed) request after ~65 s in the Simulator (round 2), so bytes must flow with every token.
/// 2. **Pick-up on return:** a turn whose hand-over didn't finish (the background request failed, or iOS ended the time
///    before a request existed) is asked again when the user comes back; the new answer replaces the partial and says so.
/// 3. **The turn clock counts running time only** (`ChatSession.armTurnLimit`), never time the app was suspended.
/// 4. **Apple's on-device model needs AirPad open.** It has no request to hand over; the turn holds the background time
///    iOS gives (~26.5 s on T's phone, "Grace") and, if that ends first, keeps what was written and says so plainly
///    (`appleNeedsOpenNote`, for T to approve). Grace is held on every route as a first try; it is not the mechanism.
///
/// "Your answer is ready" posts only when a whole answer arrived while the user was away. The Host route keeps its own
/// finish-and-hold (BUG 36) and is left as it is. The log is content-free (sizes, timings, address kinds) and is read in
/// the testing builds' About panel; it exists so the four unexplained items of round 2 can be read on T's phone.
enum WalkAway {
    enum RouteKind: String, Sendable { case claude, server, apple, host }

    /// The Mac never suspends AirPad, and leaving its window (another app frontmost) resigns active: nothing is handed
    /// over there. iPhone / iPad only.
    static let enabled = !ProcessInfo.processInfo.isMacCatalystApp && !ProcessInfo.processInfo.isiOSAppOnMac
    static let notificationText = "Your answer is ready"
    static let sessionID = "com.doctorpresident.airpad.walkaway"
    static let pickedUpNote = "Asked again when you came back: the first answer stopped when you left AirPad."
    /// Part I (6) — the line under an answer AirPad asked again itself (drafts for T): its copy had stopped arriving, or he
    /// asked. Never "stopped when you left" when AirPad took it back.
    static let pickedUpStalledNote = "Asked again when you came back: the copy written while you were away had stopped arriving."
    static let pickedUpTappedNote = "Asked again, as you asked."
    /// Part I (1) — while his server's copy is still writing on return: a line that moves (iOS gives the copy's size, not its
    /// words) and a way to ask again now. Drafts for T.
    static func arrivingLine(bytes: Int64) -> String {
        "Still being written on your server · \(ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)) so far"
    }
    static let askAgainNowLabel = "Ask again now"
    /// Part I (2) — draft for T.
    static func calledBackNote(cost: String) -> String {
        "A copy of this question went to Claude when you left AirPad and was called back when you returned (\(cost), counted in Today)."
    }
    /// Rule 4: the plain line under an Apple Intelligence answer cut short by leaving (wording for T to approve).
    static let appleNeedsOpenNote = "Apple Intelligence writes on this iPhone, so it stops when you leave AirPad. What it wrote is kept."

    // MARK: - The log (content-free; one line appended as it happens)

    private static let logLock = NSLock()
    nonisolated(unsafe) private static var stampFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MM-dd HH:mm:ss.S"; return f
    }()
    static let logLimit = 1_500
    static var logURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("walkaway", isDirectory: true).appendingPathComponent("log.txt")
    }
    /// Append one line now (any thread). Readable and writable while the phone is locked.
    static func log(_ line: String) {
        logLock.withLock {
            let stamped = "\(stampFormatter.string(from: Date())) \(line)\n"
            let url = logURL
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: url.path, contents: Data(),
                              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: Data(stamped.utf8))
            }
            if let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int), size > 300_000,
               let all = try? String(contentsOf: url, encoding: .utf8) {
                let lines = all.split(separator: "\n", omittingEmptySubsequences: false)
                try? lines.suffix(logLimit).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            }
        }
        #if DEBUG
        NSLog("[WalkAway] %@", line)
        #endif
    }
    static var logLines: [String] {
        logLock.withLock { ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    }
    static func clearLog() { logLock.withLock { try? FileManager.default.removeItem(at: logURL) } }

    /// An error in one line, with no address in it.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var s = "\(String(reflecting: type(of: error))): \(String(describing: error))"
        if s.count > 220 { s = String(s.prefix(220)) + "…" }
        s += " [\(ns.domain) \(ns.code)]"
        if let r = ns.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int {
            s += " background-cancel reason \(r) (\(["user force-quit", "background updates disabled", "insufficient system resources"][min(max(r, 0), 2)]))"
        }
        return scrub(s)
    }
    static func scrub(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s,;)\]}"']+"#, with: "<url>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, with: "<ip>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[\w.-]+\.(ts\.net|local)\b"#, with: "<host>", options: .regularExpression)
        return t
    }
    static func addressClass(_ url: URL?) -> String {
        guard let url, let host = url.host else { return "no host" }
        return "\(url.scheme ?? "?") · \(hostClass(host))"
    }
    static func hostClass(_ host: String) -> String {
        let p = host.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 {
            if p[0] == 100, (64...127).contains(p[1]) { return "Tailscale address" }
            if p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) { return "private LAN address" }
            if p[0] == 127 { return "loopback" }
            return "public IP"
        }
        if host.hasSuffix(".ts.net") { return "Tailscale name" }
        if host.hasSuffix(".local") { return ".local name" }
        if host.hasSuffix("anthropic.com") { return "Anthropic" }
        return host.contains(".") ? "domain name" : "bare host name"
    }
    static func since(_ d: Date?) -> String { d.map { String(format: "%.1f s", Date().timeIntervalSince($0)) } ?? "?" }

    // MARK: - The recipe: the same request, as a streamed copy for the system to carry

    struct Recipe: @unchecked Sendable {
        let route: RouteKind
        let model: String
        let request: URLRequest     // body streams; a tool-loop step's copy carries no tools
        let shownBody: String?      // Claude: the body as "Show the last request" shows it (pictures replaced)
        let pictures: [String]
        let readEntries: [CloudReadEntry]
    }

    /// Librarian rebuild step 5 (rule 1: "every step of the search loop handed over"). A search-loop step is offered with
    /// what to do when its reply comes back while AirPad is away: run the searches the reply asks for (in the few seconds
    /// iOS gives when the system's session wakes AirPad) and start the next step as a new background request, or deliver
    /// the answer. In-process only: if iOS ended AirPad meanwhile, the reply can't be continued and pick-up asks again.
    enum StepOutcome {
        case answer(text: String, candidates: [ChatSession.Message.Citation], activities: [ChatSession.ToolActivity],
                    usage: AnthropicClient.Usage?, model: String, leftOut: [String] = [], reads: [CloudReadEntry] = [])
        case next(Recipe, StepContinuation)
        case failed(String)
        /// ★ Review fix R3-2 — the Private check stopped a step while away: shown on return as the Part K banner (the entry
        /// named on this device, "Continue without it" / "Open the entry"), never a plain failure, never asked again.
        case stoppedPrivate(CloudBoundary.Hit)
    }
    typealias StepContinuation = @MainActor @Sendable (Data) async -> StepOutcome

    /// `ModelRouter` offers its server request here as it starts (any thread): the plain stream or a tool-loop step.
    static func offerServerRecipe(_ r: Recipe) {
        Task { @MainActor in Turn.current?.offer(r) }
    }

    /// Claude: the sealed request as the same streamed Messages call.
    static func claudeRecipe(_ sealed: SealedCloudRequest) -> Recipe? {
        guard let key = AnthropicClient.apiKey else { return nil }
        let b = AnthropicClient.body(sealed)   // stream: true
        guard let data = try? JSONSerialization.data(withJSONObject: b, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        var req = URLRequest(url: AnthropicClient.baseURL.appendingPathComponent("v1/messages"), timeoutInterval: 600)
        req.httpMethod = "POST"
        AnthropicClient.headers(key: key).forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.httpBody = data
        return Recipe(route: .claude, model: sealed.draft.model, request: req,
                      shownBody: AnthropicClient.shownBody(data, pictures: sealed.draft.pictures, documents: sealed.draft.documents),
                      pictures: AnthropicClient.pictureLines(sealed.draft.pictures, documents: sealed.draft.documents), readEntries: sealed.draft.readEntries)
    }

    // MARK: - App lifecycle

    nonisolated(unsafe) static var leftAt: Date?
    /// Really away: in the background. An alert or Control Center only makes AirPad INACTIVE (s50: the notification
    /// prompt made every bench turn "away" and cut it after a few words), so inactive is not away.
    @MainActor static var isAway: Bool { UIApplication.shared.applicationState == .background }

    @MainActor static func install() {
        guard enabled else { return }
        let nc = NotificationCenter.default
        let state = UIApplication.shared.applicationState
        log("app launched · \(state == .background ? "in the background (the system launched it)" : state == .active ? "active" : "inactive")")
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                leftAt = Date()
                log("leaving · \(Turn.current.map { "a turn is running (\($0.route.rawValue))" } ?? "no turn running") · \(Turn.live.count) handed over")
                Turn.current?.appLeft()
                #if DEBUG
                fakeLockBounce()
                #endif
            }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let r = UIApplication.shared.backgroundTimeRemaining
                log("in the background \(since(leftAt)) after leaving · time left \(r > 1e6 ? "unlimited" : String(format: "%.0f s", r))")
                Turn.current?.appBackgrounded()
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Turn.current?.appBecameActive()
                // Fix-up 2 (D, fault c) — the return check runs from here too, not only when a chat screen is showing (its
                // own guards skip a chat that is streaming or whose last answer isn't handed over).
                for t in Turn.live { if let s = t.session { Reconcile.check(s) } }
                askFullNotificationPermissionIfDue()
            }
        }
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            log("phone locked \(since(leftAt)) after leaving")
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            log("phone unlocked \(since(leftAt)) after leaving")
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                log("back \(since(leftAt)) after leaving · \(Turn.current.map { $0.waitingAtCard ? "a turn waits for Send on the card (\($0.route.rawValue))" : "turn still running (\($0.route.rawValue), \($0.chars) chars)" } ?? "no turn running") · \(Turn.live.count) handed over")
                Background.shared.appReturned()
                PickUp.appReturned()
            }
        }
        nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            log("memory warning\(leftAt != nil && UIApplication.shared.applicationState != .active ? " (away)" : "")")
        }
        nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            log("app terminating")
        }
        _ = Background.shared.session   // re-attach to the session (answers that finished while AirPad was gone)
    }

    #if DEBUG
    /// Fix-up 2 (D) — `-WalkAwayFakeBounce <ms>`: the lock's bounce that every lock in T's log shows (leaving → back →
    /// leaving within about 0.2 s), which the Simulator's "go to Settings" doesn't make. After the real resign-active, the
    /// turn is told the app came back and, `ms` later, that it left again, in the order a real lock delivers them. Once
    /// per launch-to-leave (the bounce is never repeated by its own second leave).
    private static var bouncing = false
    @MainActor private static func fakeLockBounce() {
        guard !bouncing, let v = UserDefaults.standard.string(forKey: "WalkAwayFakeBounce"), let ms = Int(v), ms >= 0 else { return }
        bouncing = true
        DispatchQueue.main.async {
            log("(fake lock bounce) back · \(Turn.current.map { "a turn is running (\($0.route.rawValue))" } ?? "no turn running")")
            Turn.current?.appBecameActive()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                leftAt = Date()
                log("leaving · (fake lock bounce) · \(Turn.current.map { "a turn is running (\($0.route.rawValue))" } ?? "no turn running") · \(Turn.live.count) handed over")
                Turn.current?.appLeft()
                bouncing = false
            }
        }
    }
    #endif

    /// Background time for a whole Ask turn, from its first moment (preparation included). iPhone only.
    @MainActor static func holdForTurn() -> UIBackgroundTaskIdentifier {
        guard enabled else { return .invalid }
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "walkaway-turn") {
            log("iOS ended the turn's background time")
            UIApplication.shared.endBackgroundTask(id)
        }
        return id
    }
    @MainActor static func release(_ id: UIBackgroundTaskIdentifier) {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
    }

    /// Notification permission without interrupting a turn (an alert makes the app inactive): at the first hand-over
    /// AirPad takes QUIET (provisional) permission, so the first "Your answer is ready" lands in Notification Center with
    /// no prompt; the next time the user is back in AirPad it asks once for the full permission.
    @MainActor static func askQuietNotificationPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { st in
            guard st.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.provisional, .alert, .sound]) { ok, _ in
                log("quiet notification permission: \(ok ? "granted" : "refused")")
            }
            Task { @MainActor in UserDefaults.standard.set(true, forKey: askFullKey) }
        }
    }
    static let askFullKey = "walkAwayAskFullNotifications"
    @MainActor static func askFullNotificationPermissionIfDue() {
        guard UserDefaults.standard.bool(forKey: askFullKey), Turn.current == nil else { return }
        UserDefaults.standard.set(false, forKey: askFullKey)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            log("notification permission asked on return: \(ok ? "allowed" : "not allowed")")
        }
    }

    /// "Your answer is ready" — no answer, question or title (it shows on the lock screen).
    @MainActor static func notifyIfAway(_ why: String) {
        guard isAway else { log("finished in the app (\(why)): no notification"); return }
        let c = UNMutableNotificationContent()
        c.body = notificationText
        c.sound = .default
        let req = UNNotificationRequest(identifier: "walkaway-\(UUID().uuidString)", content: c, trigger: nil)
        var tid = UIBackgroundTaskIdentifier.invalid
        tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-notify") { UIApplication.shared.endBackgroundTask(tid) }
        UNUserNotificationCenter.current().add(req) { err in
            log("notification \(err == nil ? "posted" : "not posted: \(describe(err!))") (\(why))")
            Task { @MainActor in UIApplication.shared.endBackgroundTask(tid) }
        }
    }

    // MARK: - One turn

    @MainActor final class Turn {
        static weak var current: Turn?
        static var live: [Turn] = []   // a handed-over turn lives until its answer lands

        let route: RouteKind
        let path: String
        let chatID: UUID
        let messageID: UUID
        weak var session: ChatSession?
        let startedAt = Date()
        let pickedUp: Bool
        /// Part I (6) — what the line under the answer says when this turn is a pick-up.
        var pickUpNote: String? = nil
        /// Part I (2) — a Claude copy started on leaving and called back on return (said under the answer, counted in Today).
        var calledBackNote: String? = nil
        var candidates: [ChatSession.Message.Citation] = []
        /// Claude's sealed request (set by `ChatSession.send` after `CloudBoundary.seal`).
        var claudeRecipe: Recipe? { didSet { if let r = claudeRecipe { offer(r) } } }
        private var recipe: Recipe?
        private var grace: UIBackgroundTaskIdentifier = .invalid
        private(set) var leftAt: Date?
        private(set) var handedOff = false
        private var resigned = false
        /// Fix-up 2 (D, oddity ii) — the turn is waiting for Send on the cost card: no request exists yet, so leaving
        /// hands nothing over, arms no pick-up, and the turn isn't "running".
        var waitingAtCard = false
        /// Fix-up 2 (D, one request on lock) — the cancel of a started copy, held for `bounceWait` after "back".
        private var pendingCancel: DispatchWorkItem?
        static let bounceWait: TimeInterval = 0.5
        private var foregroundStopped = false
        private var bgTask: URLSessionTask?
        private(set) var chars = 0
        private var ended = false
        private var streamDone = false
        private var appleCut = false
        func markStreamDone() { streamDone = true }

        init(route: RouteKind, path: String, session: ChatSession, messageID: UUID, pickedUp: Bool) {
            self.route = route; self.path = path; self.session = session; self.chatID = session.id
            self.messageID = messageID; self.pickedUp = pickedUp
        }

        fileprivate func start(endpoint: String?) {
            let where_ = route == .server ? " · server \(WalkAway.addressClass(endpoint.flatMap(URL.init(string:))))" : ""
            WalkAway.log("send · route \(route.rawValue) · \(path)\(pickedUp ? " · asked again on return" : "")\(where_)")
            guard WalkAway.enabled else { return }
            guard route != .host else { WalkAway.log("Host route: its own finish-and-hold"); return }
            // The user left while the turn was still being prepared (reading the library, searching): it starts away.
            if WalkAway.isAway { leftAt = WalkAway.leftAt ?? Date(); WalkAway.log("the turn starts with AirPad already left") }
            var id = UIBackgroundTaskIdentifier.invalid
            id = UIApplication.shared.beginBackgroundTask(withName: "walkaway-grace") { [weak self] in
                MainActor.assumeIsolated {
                    if let self { self.graceExpired() }
                    UIApplication.shared.endBackgroundTask(id)   // always ended, even if the turn is gone (else iOS ends AirPad)
                }
            }
            grace = id
        }

        /// Step 5 — what continues the loop after the handed-over step (nil on a plain turn).
        private(set) var continuation: StepContinuation?
        /// How many background steps this turn has run (the log and the self-test read it).
        private(set) var backgroundSteps = 0

        /// A search-loop step's request, with what follows it. Replaces the previous step's (a finished step is never
        /// handed over: the next one is).
        func offerStep(_ r: Recipe, next: @escaping StepContinuation) {
            guard WalkAway.enabled, !ended, !handedOff else { return }
            continuation = next
            offer(r)
        }

        /// A loop step's reply has arrived on screen: that request is finished, so leaving now waits for the next step's
        /// request (handed over the moment it forms) instead of sending this one again.
        func stepDone() {
            // Review #1 — a copy started at resign-active (not yet in the background) while this step finished on screen:
            // the copy would repeat this step and the next, so it is cancelled and the next step is handed over instead.
            if handedOff, !foregroundStopped {
                WalkAway.log("search loop: the step finished on screen: its started copy is cancelled")
                cancelCopy()
            }
            guard !handedOff else { return }
            recipe = nil
            continuation = nil
        }
        /// The background request this turn is waiting on (a completion from any other — a cancelled copy — is ignored).
        var currentTaskID: Int? { bgTask?.taskIdentifier }

        /// A background step came back with more to do: the next request goes out from here.
        func continueInBackground(_ r: Recipe, next: @escaping StepContinuation) {
            backgroundSteps += 1
            continuation = next
            WalkAway.log("search loop: step \(backgroundSteps + 1) handed over from the background")
            bgTask = Background.shared.start(r, turn: self, late: true)
            if bgTask == nil { delivered(ok: false) }
        }

        /// A request for this turn exists (the plain stream, a search step, Claude's sealed call). Kept as the one to
        /// hand over; if the user has already left, handed over now (rule 1: the first step included).
        func offer(_ r: Recipe) {
            guard WalkAway.enabled, !ended, !handedOff else { return }
            recipe = r
            guard route == .claude || route == .server else { return }
            if WalkAway.isAway {
                if leftAt == nil { leftAt = WalkAway.leftAt ?? Date() }
                handOver(late: true, stopNow: true)
            } else if resigned {
                handOver(late: false, stopNow: false)   // leaving now: start the copy while still foreground-eligible
            }
        }

        func progress(chars: Int) { self.chars = chars }

        func appLeft() {
            guard WalkAway.enabled else { return }
            // Fix-up 2 (D) — the lock's bounce (leaving → back → leaving within about 0.2 s on every lock in T's log): the
            // first copy carries on; no second request is started.
            if let p = pendingCancel {
                p.cancel(); pendingCancel = nil
                if handedOff, !ended {
                    resigned = true
                    WalkAway.log("lock bounce: back and leaving again \(WalkAway.since(bounceBackAt)) later: the copy carries on (one request)")
                    return
                }
            }
            leftAt = Date()
            resigned = true
            if waitingAtCard {   // oddity (ii)
                WalkAway.log("left \(WalkAway.since(startedAt)) after send · waiting for Send on the card: nothing to hand over, the card waits")
                return
            }
            let remaining = UIApplication.shared.backgroundTimeRemaining
            WalkAway.log("left \(WalkAway.since(startedAt)) after send · \(chars) chars · time left \(remaining > 1e6 ? "unlimited" : String(format: "%.0f s", remaining))")
            if route == .apple, !ended { watchAppleTime() }
            guard route == .claude || route == .server, !ended, !streamDone else { return }
            if recipe == nil { WalkAway.log("hand-over: the request isn't formed yet (still reading or searching): it goes when it is"); return }
            handOver(late: false, stopNow: false)
        }

        /// Resign active starts the copy (a transfer started once in the background is left to the system's discretion);
        /// the answer on screen stops only when AirPad really goes to the background (`appBackgrounded`). Back to active
        /// without that (an alert, Control Center, a notification banner pulled down) cancels the copy and the answer goes
        /// on streaming.
        private func handOver(late: Bool, stopNow: Bool) {
            guard let r = recipe, !handedOff, !streamDone else { return }
            let tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-handoff") {}
            handedOff = true
            Turn.live.append(self)
            WalkAway.askQuietNotificationPermission()
            bgTask = Background.shared.start(r, turn: self, late: late)
            if route == .claude { Self.noteClaudeRequest(r) }
            if stopNow { stopForeground(late: late) }
            UIApplication.shared.endBackgroundTask(tid)
        }
        private func stopForeground(late: Bool) {
            guard !foregroundStopped else { return }
            foregroundStopped = true
            session?.walkAwayStop(.handedOff, why: "handed over to the system\(late ? " (formed after leaving)" : "")", chat: chatID)
        }
        func appBackgrounded() {
            if handedOff, !ended { stopForeground(late: false) }
        }
        func appBecameActive() {
            resigned = false
            guard handedOff, !foregroundStopped, !ended else { return }
            // Fix-up 2 (D, faults a and b; "one request on lock") — before, the copy was cancelled here at once and the
            // bounce's second "leaving" started another: two requests, and the first one's cancellation was read as the
            // hand-over failing (pick-up armed while copy 2 ran; copy 2's answer then found no turn). Now the cancel waits
            // `bounceWait`: a leave in that time calls it off (`appLeft`); really back (still active), the copy goes.
            bounceBackAt = Date()
            pendingCancel?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingCancel = nil
                guard UIApplication.shared.applicationState == .active, !self.resigned, self.handedOff, !self.foregroundStopped, !self.ended else { return }
                WalkAway.log("back before going to the background: the copy is cancelled, the answer goes on here")
                self.cancelCopy()
            }
            pendingCancel = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.bounceWait, execute: w)
        }
        private var bounceBackAt: Date?
        /// Review — the answer is still being written in the app (back for real within `bounceWait`, or never gone):
        /// a copy that finishes now is not used; a later leave hands over a fresh one.
        var writingHere: Bool { Turn.current === self && !foregroundStopped && !ended }
        func dropFinishedCopy() {
            pendingCancel?.cancel(); pendingCancel = nil
            bgTask = nil; handedOff = false
            Turn.live.removeAll { $0 === self }
        }
        /// Cancel the started copy because the answer goes on here (back before leaving, finished on screen). Its
        /// completion is then not a failure (`Background.cancelledHere`).
        func cancelCopy() {
            // ★ Part I (2, T's log 12-23 23:16) — a Claude copy started on leaving and called back on return was very likely
            // billed (Anthropic reads the request as it arrives): its input is counted in Today (an estimate from the
            // request's size, at the input price) and said under the answer. Kept: the copy still starts on leaving, since
            // a transfer started once AirPad is in the background is left to the system's discretion (fix-up 1).
            if route == .claude, let r = recipe, bgTask != nil, let model = Optional(r.model) {
                let chars = r.shownBody?.count ?? (r.request.httpBody?.count ?? 0)
                let est = AnthropicClient.Usage(inputTokens: chars * 10 / 35 + r.pictures.count * 1_600)
                CloudSpend.record(est, model: model, countsAnswer: false)
                let cost = ClaudePrices.estimate(est, model: model).map { "about \(ClaudePrices.dollars($0))" } ?? "cost unknown"
                calledBackNote = WalkAway.calledBackNote(cost: cost)
                WalkAway.log("the copy sent to Claude on leaving was called back: counted in Today (\(est.inputTokens) input tokens, estimated)")
            }
            // Review: only a task still running gets a completion to ignore (a finished one would stay in the set).
            if let t = bgTask, t.state == .running || t.state == .suspended { Background.shared.cancelledHere.insert(t.taskIdentifier) }
            bgTask?.cancel(); bgTask = nil
            handedOff = false
            Turn.live.removeAll { $0 === self }
        }

        /// "Show the last request" stays true: the background copy is the last request that left.
        static func noteClaudeRequest(_ r: Recipe) {
            AnthropicClient.lastRequest = .init(at: Date(), url: r.request.url?.absoluteString ?? "",
                                                headers: AnthropicClient.headers(key: "…redacted").sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                                                body: r.shownBody ?? "", pictures: r.pictures, readEntries: r.readEntries,
                                                sentBytes: r.request.httpBody?.count ?? 0)
        }

        /// Apple's model holds its own background assertion while it writes ("Finish Task Uninterruptable"). Measured in the
        /// Simulator (s50): cancelling the answer IN the expiration handler and ending Grace there left that assertion
        /// outstanding as the app suspended, and iOS ended AirPad 4.5 s later — round 2's "launched afresh after each cut
        /// Apple run". So the Apple turn stops itself while ~10 s of background time remain, and Grace is given back only
        /// when the turn has wound down (`end`).
        private func watchAppleTime() {
            appleWatch?.cancel()
            appleWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, !self.ended else { return }
                    guard WalkAway.isAway else {
                        if UIApplication.shared.applicationState == .active { return }   // back: nothing to watch
                        continue                                                          // still leaving
                    }
                    let left = UIApplication.shared.backgroundTimeRemaining
                    if left < 10 {
                        WalkAway.log("Apple: stopping with \(String(format: "%.0f", left)) s of background time left (\(self.chars) chars)")
                        self.appleCut = true
                        self.session?.walkAwayStop(.leftApp, why: "Apple Intelligence: stopped before the background time ran out", note: WalkAway.appleNeedsOpenNote, chat: self.chatID)
                        return
                    }
                }
            }
        }
        private var appleWatch: Task<Void, Never>?

        private func graceExpired() {
            WalkAway.log("iOS ended the background time \(WalkAway.since(leftAt)) after leaving (\(chars) chars)\(waitingAtCard ? " · waiting for Send on the card: left as it is" : "")")
            if !ended, !handedOff, !waitingAtCard {
                if route == .apple {
                    appleCut = true   // the plain line goes on the answer when the turn commits (`end`)
                    session?.walkAwayStop(.leftApp, why: "Apple Intelligence: the background time ran out", note: WalkAway.appleNeedsOpenNote, chat: chatID)
                } else {
                    session?.walkAwayStop(.leftApp, why: "the background time ran out before a request could be handed over", chat: chatID)
                    PickUp.note(self)
                }
            }
            endGrace()
        }

        private func endGrace() {
            guard grace != .invalid else { return }
            let id = grace
            grace = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }

        /// The foreground turn ended (finished, stopped, failed or handed over).
        func end(finished: Bool, why: String) {
            guard !ended else { return }
            ended = true
            // Finished on screen while a copy was only started (an alert, never backgrounded): the copy is not needed.
            pendingCancel?.cancel(); pendingCancel = nil
            if handedOff, !foregroundStopped {
                cancelCopy()
                WalkAway.log("finished on screen: the started copy is cancelled")
            }
            WalkAway.log("turn ended · \(finished ? "complete" : handedOff ? "handed over" : "not complete") · \(why) · \(chars) chars · \(WalkAway.since(startedAt)) after send")
            if !handedOff, route != .host {
                if finished, leftAt != nil { WalkAway.notifyIfAway("finished while away") }
                if !finished, route != .apple, leftAt != nil, WalkAway.isAway { PickUp.note(self) }   // never re-ask in front of the user
            }
            if finished, pickedUp { session?.walkAwayNote(messageID: messageID, pickUpNote ?? WalkAway.pickedUpNote) }
            else if let n = calledBackNote { session?.walkAwayNote(messageID: messageID, n) }
            if appleCut { session?.walkAwayNote(messageID: messageID, WalkAway.appleNeedsOpenNote) }
            appleWatch?.cancel(); appleWatch = nil
            if appleCut, grace != .invalid {
                // Let Apple's framework release its own assertion before AirPad's background time goes (see watchAppleTime).
                Task { @MainActor in try? await Task.sleep(for: .seconds(2)); self.endGrace() }   // strong: the turn is released below
            } else {
                endGrace()
            }
            if Turn.current === self { Turn.current = nil }
        }

        /// ★ Review fix R3-2 — a Private stop while away ends the turn without a pick-up (asking again would stop again).
        func stoppedPrivate() {
            WalkAway.log("background answer stopped by the Private check \(WalkAway.since(startedAt)) after send")
            Turn.live.removeAll { $0 === self }
        }

        func delivered(ok: Bool) {
            if !ok, PickUp.takenBack[messageID] != nil {
                PickUp.note(self); Turn.live.removeAll { $0 === self }; return   // Part I (6): a take-back, not a failure
            }
            WalkAway.log("background answer \(ok ? "arrived" : "failed") \(WalkAway.since(startedAt)) after send")
            if ok { WalkAway.notifyIfAway("background request") } else { PickUp.note(self) }
            Turn.live.removeAll { $0 === self }
        }
    }

    /// The turn's start (`ChatSession.send`, the search loop). One per turn.
    @MainActor @discardableResult
    static func beginTurn(session: ChatSession, messageID: UUID, route: ModelRouter.Provider, path: String) -> Turn {
        let kind: RouteKind
        var endpoint: String?
        switch route {
        case .anthropic: kind = .claude
        case .ollama(let e): kind = .server; endpoint = e
        case .foundationModel, .local: kind = .apple
        case .host: kind = .host
        }
        Turn.current?.end(finished: false, why: "a new turn began")
        let t = Turn(route: kind, path: path, session: session, messageID: messageID, pickedUp: PickUp.consumePending(chatID: session.id))
        t.pickUpNote = t.pickedUp ? PickUp.pendingNote : nil
        PickUp.pendingNote = nil
        Turn.current = t
        t.start(endpoint: endpoint)
        return t
    }

    // MARK: - Pick-up: an unfinished Claude / server answer is asked again when the user comes back

    @MainActor enum PickUp {
        struct Item { let chatID: UUID; let messageID: UUID; weak var session: ChatSession? }
        static var items: [Item] = []
        static var pendingChat: UUID?
        /// Part I (6) — the note the next pick-up's answer carries (nil: the first answer stopped when the user left).
        static var pendingNote: String?
        /// Part I (6) — copies AirPad took back on return (task id → the note): their end is no failure.
        static var takenBack: [UUID: String] = [:]
        static func note(_ t: Turn) {
            guard !items.contains(where: { $0.messageID == t.messageID }) else { return }
            items.append(Item(chatID: t.chatID, messageID: t.messageID, session: t.session))
            if takenBack[t.messageID] != nil { WalkAway.log("taken back on return: asking again here (not a failure)") }
            else { WalkAway.log("pick-up armed: asked again when you come back") }
            if !WalkAway.isAway { appReturned() }
        }
        static func appReturned() {
            guard !items.isEmpty else { return }
            let todo = items; items = []
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))   // the chat settles on screen first
                for it in todo {
                    guard let s = it.session else { WalkAway.log("pick-up skipped: the chat is gone"); continue }
                    // ★ Amend 12-28e — asked again only in its own chat: kept until that chat is open.
                    guard s.id == it.chatID else { items.append(it); WalkAway.log("pick-up waits: its chat isn't open"); continue }
                    // Fix-up 2 (D, fault b) — an answer that arrived while away goes in first; the re-ask then finds the
                    // answer finished and skips itself (before, the re-ask removed the turn and the kept answer found none).
                    WalkAway.applyPending(to: s)
                    // ★ Review s69e (finding 2) — kept while its re-ask can't start (another chat's answer is being written):
                    // it goes when that turn ends with this chat open (`ChatSession.turnEnded`), or when the chat is opened.
                    guard s.canStartTurnNow() else { items.append(it); WalkAway.log("pick-up waits: another chat's answer is being written"); continue }
                    pendingNote = takenBack.removeValue(forKey: it.messageID)
                    WalkAway.log("pick-up: " + (await s.walkAwayPickUp(messageID: it.messageID)))
                }
            }
        }
        /// ★ Amend 12-28e — a chat is open: the pick-ups that waited for it go now.
        /// ★ Review s69e (finding 2) — each is taken out only as its re-ask starts: while it can't (another chat's answer is
        /// being written) it stays, and goes when that turn ends with this chat open (`ChatSession.turnEnded` calls this),
        /// or the next time the chat is opened.
        static func chatOpened(_ s: ChatSession) {
            let mine = items.filter { $0.chatID == s.id }
            guard !mine.isEmpty else { return }
            #if DEBUG
            let old = ChatSession.debugS69eOld   // the control: c56b07ab took them out first
            if old { items.removeAll { $0.chatID == s.id } }
            #else
            let old = false
            #endif
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                for it in mine {
                    guard s.id == it.chatID else { if old { items.append(it) }; continue }   // its chat was left: it stays
                    guard old || items.contains(where: { $0.messageID == it.messageID }) else { continue }   // already taken
                    WalkAway.applyPending(to: s)
                    guard old || s.canStartTurnNow() else { WalkAway.log("pick-up waits: another chat's answer is being written"); continue }
                    items.removeAll { $0.messageID == it.messageID }
                    pendingNote = takenBack.removeValue(forKey: it.messageID)
                    WalkAway.log("pick-up (its chat opened): " + (await s.walkAwayPickUp(messageID: it.messageID)))
                }
            }
        }
        static func consumePending(chatID: UUID) -> Bool {
            guard pendingChat == chatID else { return false }
            pendingChat = nil
            return true
        }
    }

    // MARK: - Fix-up 1 (A1, F5/F6): on return, an answer the system isn't delivering is taken back

    /// Measured (Simulator system log, fix-up 1): the system's transfer daemon cancels a background request that brings
    /// in less than 1 KB/s for about ten seconds ("canceling because of low throughput monitoring … threshold: 1024
    /// bytes/sec") and re-queues it as DISCRETIONARY: it runs again whenever the system chooses, minutes later or not
    /// at all while the user is looking. A server that writes slowly, or reads a long prompt before its first word, trips
    /// it. So "Finishing while you're away…" could stand over nothing (T's F6), and the answer arrive minutes later
    /// (T's notification "after a couple minutes", F5).
    ///
    /// The rule: when a chat whose last answer is still handed over is in front of the user again, the copy gets a few
    /// seconds to show it is arriving (new bytes). If it isn't (no request left, or no bytes for `stallSeconds`), it is
    /// cancelled and the question is asked again here, live, with the "Asked again when you came back" line. An answer
    /// that is arriving is left to land (the line stays true).
    @MainActor enum Reconcile {
        private static var watching: Set<UUID> = []
        /// Claude's copy costs money to ask again and pauses while it searches: it gets longer to show progress.
        static func stallSeconds(route: String?) -> Double { route == RouteKind.claude.rawValue ? 15 : 10 }
        /// Part I (1) — "Ask again now" tapped under a copy still being written.
        static var restartRequested: Set<UUID> = []

        /// ★ Review s69e — a re-ask could start in this chat now (the control, c56b07ab: always).
        static func canAskAgain(_ session: ChatSession) -> Bool {
            #if DEBUG
            if ChatSession.debugS69eOld { return true }
            #endif
            return session.canStartTurnNow()
        }
        static func check(_ session: ChatSession) {
            guard WalkAway.enabled, !session.isStreaming, let last = session.messages.last, last.role == .assistant,
                  last.stopped == .handedOff else { return }
            let id = last.id
            guard watching.insert(id).inserted else { return }
            Task { @MainActor in
                defer { watching.remove(id); if session.walkAwayArriving?.messageID == id { session.walkAwayArriving = nil } }
                var lastBytes: Int64 = -1
                var quietSince = Date()
                var waitedForLateDelivery = false
                var heldForOther = false
                while true {
                    guard UIApplication.shared.applicationState != .background else {
                        WalkAway.log("on return: left again while the copy was being checked: it carries on"); return
                    }
                    WalkAway.applyPending(to: session)
                    guard session.messages.last?.id == id, session.messages.last?.stopped == .handedOff, !session.isStreaming else {
                        return   // delivered (or the chat moved on)
                    }
                    let found = await Background.shared.task(forMessage: id)
                    guard let (task, tag) = found, task.state == .running || task.state == .suspended else {
                        if let live = Turn.live.first(where: { $0.messageID == id }), live.session === session {
                            // In this process: its completion (or failure) is on its way through the delegate.
                            try? await Task.sleep(for: .seconds(1)); continue
                        }
                        // Review #3 — after a relaunch a task that finished while AirPad was gone is no longer listed, but
                        // its answer may still be on its way through the delegate: give it a moment before asking again.
                        if !waitedForLateDelivery { waitedForLateDelivery = true; try? await Task.sleep(for: .seconds(3)); continue }
                        // ★ Review s69e (finding 2) — asked again only when that can start here (another chat's answer may
                        // be being written): until then it is left as it is, and checked again.
                        if !canAskAgain(session) { try? await Task.sleep(for: .seconds(1)); continue }
                        Turn.live.removeAll { $0.messageID == id }
                        WalkAway.log("on return: no background request left for the handed-over answer: asked again here")
                        WalkAway.log("pick-up: " + (await session.walkAwayPickUp(messageID: id)))
                        return
                    }
                    let got = task.countOfBytesReceived
                    if got != lastBytes { lastBytes = got; quietSince = Date() }
                    let quiet = Date().timeIntervalSince(quietSince)
                    // ★ Part I (1, T ruled 12-27: "keep the copy and show it's alive, and restart only when it has stalled or
                    // you ask") — his own server's copy is left to land while it arrives, with a line that moves; it is asked
                    // again only when nothing has arrived for `stallSeconds` or he taps "Ask again now". (Fix-up 2 took it
                    // back at once: his server wrote one answer four times.) Claude's copy is left to land, as before.
                    let server = tag.route == RouteKind.server.rawValue
                    if server, !session.walkAwayArrivingIs(id, bytes: got) { session.walkAwayArriving = .init(messageID: id, bytes: got) }
                    var tapped = restartRequested.remove(id) != nil
                    // ★ Review s69e (finding 2) — the copy is never cancelled unless its re-ask can start now: while another
                    // chat's answer is being written it is left to land (a tap stays asked: it goes when the re-ask can).
                    if (tapped || quiet >= stallSeconds(route: tag.route)), !canAskAgain(session) {
                        if tapped { restartRequested.insert(id); tapped = false }
                        if !heldForOther { heldForOther = true; WalkAway.log("on return: not asked again yet: another chat's answer is being written (the copy is left to land)") }
                        try? await Task.sleep(for: .seconds(1)); continue
                    }
                    if tapped || quiet >= stallSeconds(route: tag.route) {
                        WalkAway.log(tapped
                            ? "on return: asked again now, as you asked (task \(task.taskIdentifier), \(got) bytes had arrived)"
                            : "on return: the background request isn't arriving (task \(task.taskIdentifier), \(got) bytes, none new for \(Int(quiet)) s): cancelled and asked again here")
                        session.walkAwayArriving = nil
                        PickUp.takenBack[id] = tapped ? WalkAway.pickedUpTappedNote : WalkAway.pickedUpStalledNote
                        let live = Turn.live.first { $0.messageID == id }
                        Background.shared.cancelledOnReturn.insert(task.taskIdentifier)
                        if live == nil || live?.session !== session {
                            // No turn in this process (relaunched), or its chat object isn't the one on screen (review #2):
                            // the delegate can't reach this chat, so the take-back asks again here itself.
                            Turn.live.removeAll { $0.messageID == id }
                            task.cancel()
                            PickUp.pendingNote = PickUp.takenBack.removeValue(forKey: id)
                            WalkAway.log("pick-up: " + (await session.walkAwayPickUp(messageID: id)))
                        } else {
                            task.cancel()   // the delegate's failure path arms the pick-up (`delivered(ok: false)`)
                        }
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    // MARK: - The system's background session

    final class Background: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
        static let shared = Background()
        private let lock = NSLock()
        private var buffers: [Int: Data] = [:]
        private var firstByte: Set<Int> = []
        private var finishEvents: (() -> Void)?
        lazy var session: URLSession = {
            let c = URLSessionConfiguration.background(withIdentifier: WalkAway.sessionID)
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = true
            c.timeoutIntervalForRequest = 600
            c.timeoutIntervalForResource = 3_600
            return URLSession(configuration: c, delegate: self, delegateQueue: nil)
        }()

        struct Tag: Codable {
            let chatID: UUID; let messageID: UUID; let route: String; let model: String
            var candidates: [ChatSession.Message.Citation]?
            /// Step 5 — a search-loop step (its reply may ask for more searches, so it is never read as the answer itself).
            var loop: Bool? = nil
            /// The search rows of the steps run while away (shown above the answer when it is delivered).
            var activities: [ChatSession.ToolActivity]? = nil
            /// ★ Review fix R3-2 — entries the Private check left out of this answer's requests (the line under the answer).
            var leftOut: [String]? = nil
            /// ★ s68 — the entries Claude read with read_entry for this answer (on screen before leaving and while away): the
            /// delivered answer records them with its question, as the turn on screen does (the next question carries them).
            var reads: [CloudReadEntry]? = nil
        }

        /// Fix-up 1 (A1, F5/F6) — the copy is a DOWNLOAD task: the system writes the whole reply to a file itself and wakes
        /// AirPad once, at the end. As an upload task the reply was fed to AirPad's own process as it streamed, so a
        /// server slower than the few seconds iOS leaves AirPad running stalled the moment AirPad was suspended (measured
        /// in the Simulator: an LM Studio-style server at 12 words/s, the connection dropped 20 s in, the task left
        /// "running" for good, in General and Library alike). The body goes in the request (a background download task
        /// carries `httpBody`).
        @MainActor @discardableResult func start(_ r: Recipe, turn: Turn, late: Bool) -> URLSessionTask? {
            let task = session.downloadTask(with: r.request)
            let tag = Tag(chatID: turn.chatID, messageID: turn.messageID, route: r.route.rawValue, model: r.model, candidates: turn.candidates,
                          loop: turn.continuation != nil ? true : nil)
            task.taskDescription = (try? JSONEncoder().encode(tag)).map { String(decoding: $0, as: UTF8.self) }
            task.resume()
            WalkAway.log("hand-over: background request started\(late ? " from the background" : "") (\(r.route.rawValue), \(r.request.httpBody?.count ?? 0) bytes, \(WalkAway.addressClass(r.request.url)), task \(task.taskIdentifier))")
            return task
        }

        /// Fix-up 1 — tasks cancelled by `Reconcile` (their failure is the take-back, logged as such).
        @MainActor var cancelledOnReturn: Set<Int> = []
        /// Fix-up 2 (D) — tasks cancelled because the answer went on in the app (`Turn.cancelCopy`): their end is no failure.
        @MainActor var cancelledHere: Set<Int> = []
        /// The system's task carrying this answer, with its tag.
        @MainActor func task(forMessage id: UUID) async -> (URLSessionTask, Tag)? {
            let tasks = await session.allTasks
            for t in tasks {
                guard let tag = t.taskDescription.flatMap({ try? JSONDecoder().decode(Tag.self, from: Data($0.utf8)) }),
                      tag.messageID == id else { continue }
                return (t, tag)
            }
            return nil
        }

        @MainActor func handleEvents(_ completion: @escaping () -> Void) {
            WalkAway.log("woken for background-session events (\(UIApplication.shared.applicationState == .background ? "in the background" : "in the app"))")
            lock.withLock { finishEvents = completion }
            _ = session
        }

        @MainActor func appReturned() {
            WalkAway.applyPending()
            for t in Turn.live { if let s = t.session { Reconcile.check(s) } }
            session.getAllTasks { tasks in
                for t in tasks {
                    let st = ["running", "suspended", "canceling", "completed"][min(t.state.rawValue, 3)]
                    WalkAway.log("background task \(t.taskIdentifier) on return: \(st) · sent \(t.countOfBytesSent) · received \(t.countOfBytesReceived)")
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willBeginDelayedRequest request: URLRequest,
                        completionHandler: @escaping (URLSession.DelayedRequestDisposition, URLRequest?) -> Void) {
            WalkAway.log("background task \(task.taskIdentifier): the system started it after a delay")
            completionHandler(.continueLoading, nil)
        }
        func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
            WalkAway.log("background task \(task.taskIdentifier): waiting for connectivity")
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            WalkAway.log("background task \(dataTask.taskIdentifier): HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) \(WalkAway.since(WalkAway.leftAt)) after leaving")
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let first = lock.withLock { () -> Bool in
                buffers[dataTask.taskIdentifier, default: Data()].append(data)
                return firstByte.insert(dataTask.taskIdentifier).inserted
            }
            if first { WalkAway.log("background task \(dataTask.taskIdentifier): first bytes \(WalkAway.since(WalkAway.leftAt)) after leaving") }
        }
        /// The whole reply, written by the system (it deletes the file when this returns, so it is read now).
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let data = (try? Data(contentsOf: location)) ?? Data()
            lock.withLock { buffers[downloadTask.taskIdentifier] = data }
            WalkAway.log("background task \(downloadTask.taskIdentifier): reply written whole (\(data.count) bytes) \(WalkAway.since(WalkAway.leftAt)) after leaving")
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let first = lock.withLock { firstByte.insert(downloadTask.taskIdentifier).inserted }
            if first { WalkAway.log("background task \(downloadTask.taskIdentifier): first bytes \(WalkAway.since(WalkAway.leftAt)) after leaving") }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            for t in metrics.transactionMetrics {
                func ms(_ a: Date?, _ b: Date?) -> String { (a != nil && b != nil) ? String(format: "%.0f ms", b!.timeIntervalSince(a!) * 1000) : "–" }
                WalkAway.log("background task \(task.taskIdentifier): \(t.isCellular ? "cellular" : "not cellular") · reused \(t.isReusedConnection ? "yes" : "no") · connect \(ms(t.connectStartDate, t.connectEndDate)) · wait \(ms(t.requestEndDate, t.responseStartDate)) · total \(ms(t.fetchStartDate, t.responseEndDate))")
            }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let data = lock.withLock { buffers.removeValue(forKey: task.taskIdentifier) } ?? Data()
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let tag = task.taskDescription.flatMap { try? JSONDecoder().decode(Tag.self, from: Data($0.utf8)) }
            WalkAway.log("background task \(task.taskIdentifier) done · HTTP \(status) · \(data.count) bytes\(error.map { " · error \(WalkAway.describe($0))" } ?? "")")
            Task { @MainActor in
                guard let tag else { WalkAway.log("background request ended without its tag"); return }
                // Fix-up 2 (D, fault a) — a copy cancelled because the answer went on here, or one this turn no longer
                // waits on, ends quietly: it is not the hand-over failing (before, on the plain path, it armed pick-up and
                // took the turn off the live list while the copy that mattered was still running).
                if Background.shared.cancelledHere.remove(task.taskIdentifier) != nil {
                    WalkAway.log("background task \(task.taskIdentifier): cancelled because the answer went on in the app: not a failure"); return
                }
                let takenBack = Background.shared.cancelledOnReturn.remove(task.taskIdentifier) != nil
                if let turn = Turn.live.first(where: { $0.messageID == tag.messageID }), let current = turn.currentTaskID,
                   current != task.taskIdentifier {
                    WalkAway.log("background task \(task.taskIdentifier) isn't the copy this turn waits on (task \(current)): ignored"); return
                }
                if let turn = Turn.live.first(where: { $0.messageID == tag.messageID }), turn.writingHere, !takenBack {
                    if tag.route == RouteKind.claude.rawValue, error == nil, status == 200, let u = WalkAway.parse(data, route: tag.route)?.usage {
                        CloudSpend.record(u, model: tag.model, countsAnswer: false)   // it was paid for
                    }
                    WalkAway.log("background task \(task.taskIdentifier) finished while the answer was still writing in the app: not used")
                    turn.dropFinishedCopy(); return
                }
                if takenBack {
                    WalkAway.log("background task \(task.taskIdentifier): taken back on return (asked again here)")
                }
                // Step 5 — a search-loop step: its continuation reads the reply (more searches, or the answer).
                if let turn = Turn.live.first(where: { $0.messageID == tag.messageID }), let next = turn.continuation {
                    guard turn.currentTaskID == nil || turn.currentTaskID == task.taskIdentifier else {
                        WalkAway.log("search loop: task \(task.taskIdentifier) isn't the step this turn waits on: ignored"); return
                    }
                    let tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-loop-step") {}
                    defer { UIApplication.shared.endBackgroundTask(tid) }
                    guard error == nil, status == 200 else { WalkAway.deliver(tag: tag, parsed: nil); return }
                    switch await next(data) {
                    case .next(let r, let c):
                        turn.continueInBackground(r, next: c)
                    case .answer(let text, let candidates, let activities, let usage, let model, let leftOut, let reads):
                        var t = tag
                        t.candidates = candidates
                        t.activities = activities
                        t.leftOut = leftOut.isEmpty ? nil : leftOut
                        t.reads = reads.isEmpty ? nil : reads
                        WalkAway.deliver(tag: t, parsed: Parsed(text: text, usage: usage, model: model))
                    case .stoppedPrivate(let hit):
                        WalkAway.log("search loop: the Private check stopped a background step (\(hit.rule.rawValue)): shown on return")
                        // Review s66 fix 5 (known gap, not fixed here): with the session gone or on another chat, nothing marks
                        // this stop: no banner and no note on return (a failed step has the same gap). Closing it needs a
                        // persisted pending stop applied when the chat restores (like `pending` answers), since a PrivateStop
                        // lives only on the live session.
                        if let s = turn.session, s.id == tag.chatID { s.walkAwayStoppedPrivate(messageID: tag.messageID, hit: hit) }
                        turn.stoppedPrivate()
                    case .failed(let why):
                        WalkAway.log("search loop: the background step couldn't go on (\(why))")
                        WalkAway.deliver(tag: tag, parsed: nil)
                    }
                    return
                }
                if tag.loop == true { WalkAway.log("search loop: a step came back after AirPad was relaunched; it can't go on (asked again on return)") }
                let parsed = (error == nil && status == 200 && tag.loop != true) ? WalkAway.parse(data, route: tag.route) : nil
                WalkAway.deliver(tag: tag, parsed: parsed)
            }
        }
        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            let f = lock.withLock { defer { finishEvents = nil }; return finishEvents }
            DispatchQueue.main.async { f?() }
        }
    }

    // MARK: - Reading the streamed copy whole

    struct Parsed: Codable { let text: String; let usage: AnthropicClient.Usage?; let model: String? }

    /// The background reply, read whole: Claude's SSE (Messages API events), Ollama NDJSON (`message.content`) or OpenAI
    /// SSE (`choices[0].delta.content`). A reply with no end marker was cut short and takes the failure path.
    static func parse(_ data: Data, route: String) -> Parsed? {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        if route == RouteKind.claude.rawValue {
            var parser = SSEParser()
            let record = AnthropicClient.TurnRecord()
            var text = "", done = false
            // Fix-up 2 (D, oddity i: a 6.9 MB request came back 3,146 bytes, "0 chars", in T's log) — what such a reply
            // was made of, content-free: its stop reason, its blocks by kind, an error event's type.
            var stop: String?, errorType: String?, blocks: [String: Int] = [:]
            for l in lines {
                guard let ev = parser.feed(l) else { continue }
                if let o = (try? JSONSerialization.jsonObject(with: Data(ev.data.utf8))) as? [String: Any],
                   o["type"] as? String == "content_block_start", let k = (o["content_block"] as? [String: Any])?["type"] as? String {
                    blocks[k, default: 0] += 1
                }
                do {
                    switch try AnthropicClient.handle(event: ev, record: record) {
                    case .text(let t): text += t
                    case .done: done = true
                    case .stop(let r): stop = r
                    case .none: break
                    }
                } catch {
                    if case CloudError.api(let type, _, _) = error { errorType = type } else { errorType = "unreadable" }
                }
            }
            let kinds = blocks.keys.sorted().map { "\($0)×\(blocks[$0]!)" }.joined(separator: ",")
            log("background reply (Claude): \(text.count) chars\(done ? "" : ", NO end marker") · stop \(stop ?? "none") · blocks \(kinds.isEmpty ? "none" : kinds)\(errorType.map { " · error event \($0)" } ?? "")")
            return (text.isEmpty || !done) ? nil : Parsed(text: text, usage: record.usage, model: record.model.isEmpty ? nil : record.model)
        }
        var text = "", model: String?, done = false
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("data:") { line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            if line == "[DONE]" { done = true; continue }
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            model = model ?? o["model"] as? String
            if let m = o["message"] as? [String: Any], let t = m["content"] as? String { text += t }
            if let c = (o["choices"] as? [[String: Any]])?.first {
                if let m = c["message"] as? [String: Any], let t = m["content"] as? String { text += t }   // a whole (non-streamed) reply
                if let d = c["delta"] as? [String: Any], let t = d["content"] as? String { text += t }
                if c["finish_reason"] is String { done = true }
            }
            if o["done"] as? Bool == true { done = true }
        }
        log("background reply (server): \(text.count) chars\(done ? "" : ", NO end marker")")
        return (text.isEmpty || !done) ? nil : Parsed(text: text, usage: nil, model: model)
    }

    // MARK: - Delivery: into the live chat, or kept until that chat is open again

    private static let pendingKey = "walkAwayPending"
    struct Pending: Codable { let tag: Background.Tag; let parsed: Parsed }

    @MainActor static func deliver(tag: Background.Tag, parsed: Parsed?) {
        let turn = Turn.live.first { $0.messageID == tag.messageID }
        if let parsed {
            if tag.route == RouteKind.claude.rawValue, let u = parsed.usage {
                CloudSpend.record(u, model: parsed.model ?? tag.model, countsAnswer: false)   // a repeated request adds cost, not an answer
            }
            if let s = turn?.session, s.id == tag.chatID {
                let line = s.walkAwayDeliver(messageID: tag.messageID, text: parsed.text, usage: parsed.usage, model: parsed.model ?? tag.model, candidates: tag.candidates, activities: tag.activities ?? [], leftOut: tag.leftOut ?? [], reads: tag.reads ?? [])
                log(line)
                if line.contains("partial kept") { turn?.delivered(ok: false); return }   // review #2: an empty answer isn't "ready"
            } else if turn?.session?.store?.isDeleted(tag.chatID) == true {
                // ★ Amend 12-28e — its chat was deleted meanwhile: the answer is dropped (its cost is in Today, above).
                log("chat boundary: the background answer of a deleted chat was dropped (its cost stays in Today)")
            } else {
                var all = pending; all.append(Pending(tag: tag, parsed: parsed)); pending = all
                ChatAnswerWaiting.shared.mark(tag.chatID)   // ★ amend 12-28e — its row shows an answer is waiting
                log("answer kept until its chat is open again")
            }
        } else if let s = turn?.session, s.id == tag.chatID {
            s.walkAwayFailed(messageID: tag.messageID)
        }
        turn?.delivered(ok: parsed != nil)
        if turn == nil, parsed != nil { notifyIfAway("background request, after a relaunch") }
    }

    static var pending: [Pending] {
        get { UserDefaults.standard.data(forKey: pendingKey).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: pendingKey) }
    }

    /// ★ Amend 12-28e — a deleted chat's kept answers go with it.
    @MainActor static func dropPending(chat: UUID) {
        let all = pending
        guard all.contains(where: { $0.tag.chatID == chat }) else { return }
        pending = all.filter { $0.tag.chatID != chat }
        log("chat boundary: a kept answer of a deleted chat was dropped")
    }

    /// Apply kept answers to whichever live chat holds them (on return, and when a chat restores).
    @MainActor static func applyPending(to session: ChatSession? = nil) {
        let all = pending
        guard !all.isEmpty else { return }
        var left: [Pending] = []
        for p in all {
            let s = session ?? Turn.live.first { $0.chatID == p.tag.chatID }?.session
            if let s, s.id == p.tag.chatID {
                log("kept answer applied: " + s.walkAwayDeliver(messageID: p.tag.messageID, text: p.parsed.text, usage: p.parsed.usage,
                                                                 model: p.parsed.model ?? p.tag.model, candidates: p.tag.candidates,
                                                                 activities: p.tag.activities ?? [], leftOut: p.tag.leftOut ?? [], reads: p.tag.reads ?? []))
            } else { left.append(p) }
        }
        pending = left
    }
}

#if DEBUG || DEVSWITCHES
import SwiftUI

/// Fix-up 1 (A2, T's F7) — Settings › About › tap the version 5 times › "Leaving the app (testing)": the walk-away log,
/// content-free (sizes, timings, address kinds), with Copy log. The file is the one the rebuild wrote, untouched, so
/// lines written before this build was installed are still there.
struct WalkAwayLogPanel: View {
    @State private var lines = WalkAway.logLines
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Leaving the app (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            Text("What happened to answers while you were away from AirPad: times and sizes only, never what you asked or what came back.")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
            HStack(spacing: 16) {
                Button(copied ? "Copied" : "Copy log") {
                    lines = WalkAway.logLines
                    UIPasteboard.general.string = lines.joined(separator: "\n")
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                }
                .buttonStyle(.borderless).accessibilityIdentifier("walkAwayCopyLog")
                Button("Refresh") { lines = WalkAway.logLines }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayRefresh")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink)
            Text("\(lines.count) lines in the log").font(.system(size: 10)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                .accessibilityIdentifier("walkAwayLogCount")
            if !lines.isEmpty {
                Text(lines.suffix(12).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .textSelection(.enabled)
            }
        }
        .padding(.top, 8)
        .onAppear { lines = WalkAway.logLines }
    }
}
#endif
