import Foundation
import UIKit
import BackgroundTasks
import UserNotifications

/// Walk-away spike (Librarian groundwork Part A 2026-12-20; round 2 the same evening) — SCRATCH BRANCH `spike-walk-away`,
/// never merged.
///
/// The question: what finishes a Librarian answer after the user leaves the app or locks the phone, per route. One
/// testing switch, Settings › About › Version ×5 › "Leaving the app (testing)", with four arms:
///   • Off — today's AirPad exactly: nothing is held (round 1's Off held background time; that made it not today's).
///   • Grace — the turn holds `beginBackgroundTask` while it streams: the stream keeps going for the time iOS gives
///     after leaving. When iOS ends that time, the partial is kept and the turn says it stopped when you left; on the
///     way back a server or Claude answer is asked again without being asked (pick-up).
///   • Continued task — the turn runs inside a `BGContinuedProcessingTask` submitted at send (the system's progress
///     display), streamed.
///   • Background request — at the moment of LEAVING, a turn still streaming on Claude or your own server is handed to a
///     background `URLSession` as the same request, non-streamed; the whole answer replaces the partial. Apple's model
///     has no request to hand over: under this arm it runs in a continued task with the NON-streamed `respond`.
/// Round 2: the web-search tool loop is wrapped too (round 1 wrapped only the plain send, so T's server turns — which
/// go through the tool loop because a search key is saved — ran unwrapped and logged nothing); every turn's end carries
/// its reason; the log is a file written as it happens; lifecycle (leave, lock, unlock, return) is logged on every arm;
/// the background request logs its task's states, metrics and errors; the turn limit counts running time only.
/// The Host path is untouched in every arm (it has its own finish-and-hold, BUG 36).
/// A notification whose text is exactly "Your answer is ready" posts when an answer finishes while the app is away.
enum WalkAway {
    enum Arm: String, CaseIterable, Sendable {
        case off, grace, continued, request
        var label: String {
            switch self {
            case .off: return "Off"
            case .grace: return "Grace"
            case .continued: return "Continued task"
            case .request: return "Background request"
            }
        }
    }
    enum RouteKind: String, Sendable { case claude, server, apple, host }

    static let armKey = "walkAwayArm"
    static let notificationText = "Your answer is ready"
    static let continuedPrefix = "com.doctorpresident.airpad.answer"
    static let sessionID = "com.doctorpresident.airpad.walkaway"
    static let pickedUpNote = "Asked again when you came back: the first answer stopped when you left AirPad."

    /// The arm in force. Testing builds only; everything else is Off.
    static var arm: Arm {
        #if DEBUG || DEVSWITCHES
        return Arm(rawValue: UserDefaults.standard.string(forKey: armKey) ?? "") ?? .off
        #else
        return .off
        #endif
    }

    /// Round 2 (measured in the Simulator, 12-20 18:52): the system's background session dropped a SILENT request (a
    /// non-streamed answer, no bytes for ~60 s) at ~65 s and sent it again, so the server wrote the whole answer twice;
    /// the request timeout of 600 s did not hold it. The server's background copy therefore STREAMS (bytes flow with every
    /// token, so nothing sits silent); the reply is read whole when the task completes.
    static let serverBackgroundStreams = true

    /// Apple's model under the Background request arm answers with the non-streamed `respond` (read by `ModelRouter`).
    static var appleNonStreamed: Bool { arm == .request }

    // MARK: - The log: a file, one line appended as it happens (round 2; round 1 kept 80 lines in UserDefaults)

    private static let logLock = NSLock()
    nonisolated(unsafe) private static var stampFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss.S"; return f
    }()
    static let logLimit = 3_000
    static var logURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("walkaway", isDirectory: true)
        return dir.appendingPathComponent("log.txt")
    }
    /// Append one line now (any thread). The file is readable and writable while the phone is locked
    /// (`completeUntilFirstUserAuthentication`), and every write goes straight to the file.
    static func log(_ line: String) {
        logLock.withLock {
            let stamped = "\(stampFormatter.string(from: Date())) \(line)\n"
            let url = logURL
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                var seed = Data()
                // Round 1's lines (UserDefaults) come first, once.
                if let old = UserDefaults.standard.stringArray(forKey: "walkAwayLog"), !old.isEmpty {
                    seed = Data((old.joined(separator: "\n") + "\n— round 2 log starts —\n").utf8)
                }
                fm.createFile(atPath: url.path, contents: seed,
                              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: Data(stamped.utf8))
                try? h.synchronize()
            } else {
                NSLog("[WalkAway] LOG WRITE FAILED (file not writable)")
            }
            // Trim now and then (keeps the last `logLimit` lines).
            if let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int), size > 600_000,
               let all = try? String(contentsOf: url, encoding: .utf8) {
                let lines = all.split(separator: "\n", omittingEmptySubsequences: false)
                try? (lines.suffix(logLimit).joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            }
        }
        NSLog("[WalkAway] %@", line)
    }
    static var logLines: [String] {
        logLock.withLock {
            ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
    }
    static func clearLog() {
        logLock.withLock {
            try? FileManager.default.removeItem(at: logURL)
            UserDefaults.standard.removeObject(forKey: "walkAwayLog")
        }
    }

    /// An error in one line, with no address in it (a server URL or IP never reaches the log).
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var s = "\(String(reflecting: type(of: error))): \(String(describing: error))"
        if s.count > 260 { s = String(s.prefix(260)) + "…" }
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
    /// What kind of address a server URL is (never the address itself).
    static func addressClass(_ url: URL?) -> String {
        guard let url, let host = url.host else { return "no host" }
        let scheme = url.scheme ?? "?"
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme) · \(hostClass(host))\(port.isEmpty ? "" : " · port \(port.dropFirst())")"
    }
    static func hostClass(_ host: String) -> String {
        let p = host.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 {
            if p[0] == 100, (64...127).contains(p[1]) { return "Tailscale address (100.64/10)" }
            if p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) { return "private LAN address" }
            if p[0] == 127 { return "loopback" }
            return "public IP"
        }
        if host.hasSuffix(".ts.net") { return "Tailscale name (.ts.net)" }
        if host.hasSuffix(".local") { return ".local name" }
        if !host.contains(".") { return "bare host name" }
        return "domain name"
    }

    // MARK: - The recipe: the same request, non-streamed (set by the route that is streaming)

    struct Recipe: @unchecked Sendable {
        let route: RouteKind
        let model: String
        let request: URLRequest     // body has stream:false (no tools)
        let shownBody: String?      // Claude: the body as "Show the last request" shows it (pictures replaced)
        let pictures: [String]
        let readEntries: [CloudReadEntry]
    }
    private static let recipeLock = NSLock()
    nonisolated(unsafe) private static var _serverRecipe: Recipe?
    /// `ModelRouter` offers its server request here as it starts (any thread): the plain stream or a tool-loop step.
    static func offerServerRecipe(_ r: Recipe) { recipeLock.withLock { _serverRecipe = r } }
    static func takeServerRecipe() -> Recipe? { recipeLock.withLock { defer { _serverRecipe = nil }; return _serverRecipe } }

    /// Claude: the sealed request as one non-streamed Messages call (same body as the stream, `stream: false`).
    static func claudeRecipe(_ sealed: SealedCloudRequest) -> Recipe? {
        guard let key = AnthropicClient.apiKey else { return nil }
        var b = AnthropicClient.body(sealed)
        b["stream"] = false
        guard let data = try? JSONSerialization.data(withJSONObject: b, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        var req = URLRequest(url: AnthropicClient.baseURL.appendingPathComponent("v1/messages"), timeoutInterval: 600)
        req.httpMethod = "POST"
        AnthropicClient.headers(key: key).forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.setValue("application/json", forHTTPHeaderField: "accept")
        req.httpBody = data
        return Recipe(route: .claude, model: sealed.draft.model, request: req,
                      shownBody: AnthropicClient.shownBody(data, pictures: sealed.draft.pictures),
                      pictures: AnthropicClient.pictureLines(sealed.draft.pictures), readEntries: sealed.draft.readEntries)
    }

    // MARK: - App lifecycle (logged on every arm)

    nonisolated(unsafe) static var leftAt: Date?
    @MainActor static func install() {
        let nc = NotificationCenter.default
        let state = UIApplication.shared.applicationState
        log("app launched · state \(state == .background ? "background (the system launched it)" : state == .active ? "active" : "inactive") · arm \(arm.label)")
        // The hand-over starts on RESIGN ACTIVE (lock, Home swipe, app switcher, Control Center): a background URLSession
        // transfer started once the app is already in the background is always discretionary.
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                leftAt = Date()
                log("leaving: resign active · \(Turn.current.map { "a turn is streaming (\($0.route.rawValue))" } ?? "no turn streaming") · \(Turn.live.count) handed over")
                Turn.current?.appLeft()
            }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let r = UIApplication.shared.backgroundTimeRemaining
                log("in the background \(since(leftAt)) after leaving · backgroundTimeRemaining \(r > 1e6 ? "unlimited" : String(format: "%.0f s", r))")
                Turn.current?.appBackgrounded()
            }
        }
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            log("phone locked (protected data going away) \(since(leftAt)) after leaving")
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            log("phone unlocked (protected data back) \(since(leftAt)) after leaving")
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                log("back in the app \(since(leftAt)) after leaving · \(Turn.current.map { "turn still streaming (\($0.route.rawValue), \($0.chars) chars)" } ?? "no turn streaming") · \(Turn.live.count) handed over waiting")
                Turn.current?.appReturned()
                Background.shared.appReturned()
                PickUp.appReturned()
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            log("active")
        }
        nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            log("memory warning")
        }
        nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            log("app terminating")
        }
        _ = Background.shared.session   // re-attach to the background session (results that finished while AirPad was gone)
    }
    static func since(_ d: Date?) -> String { d.map { String(format: "%.1f s", Date().timeIntervalSince($0)) } ?? "?" }

    /// When the switch first leaves Off: ask once for notification permission.
    @MainActor static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            log("notification permission: \(ok ? "allowed" : "not allowed")\(err.map { " (\(describe($0)))" } ?? "")")
        }
    }

    /// The notification: exactly "Your answer is ready" (no answer, question or title: it shows on the lock screen).
    @MainActor static func notifyIfAway(_ why: String) {
        guard UIApplication.shared.applicationState != .active else { log("finished in the app (\(why)): no notification"); return }
        let c = UNMutableNotificationContent()
        c.body = notificationText
        c.sound = .default
        let req = UNNotificationRequest(identifier: "walkaway-\(UUID().uuidString)", content: c, trigger: nil)
        log("notification asked for: \"\(c.body)\" (\(why))")
        let center = UNUserNotificationCenter.current()
        // Hold a little background time until the post is through (the session's events handler and a continued task's
        // completion would otherwise let iOS suspend AirPad before `add` reaches the system).
        var tid = UIBackgroundTaskIdentifier.invalid
        tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-notify") { UIApplication.shared.endBackgroundTask(tid) }
        center.add(req) { err in
            center.getNotificationSettings { st in
                let auth = ["not asked yet", "not allowed", "allowed", "provisional", "ephemeral"][min(Int(st.authorizationStatus.rawValue), 4)]
                log("notification \(err == nil ? "posted" : "not posted: \(describe(err!))") · permission \(auth)")
                Task { @MainActor in UIApplication.shared.endBackgroundTask(tid) }
            }
        }
    }

    // MARK: - One turn

    @MainActor final class Turn {
        static weak var current: Turn?
        static var live: [Turn] = []   // keeps a handed-off turn alive until its answer lands

        let arm: Arm
        let route: RouteKind
        let path: String
        let chatID: UUID
        let messageID: UUID
        weak var session: ChatSession?
        let startedAt = Date()
        let pickedUp: Bool
        var claudeRecipe: Recipe?
        var candidates: [ChatSession.Message.Citation] = []
        private var bgTask: UIBackgroundTaskIdentifier = .invalid
        private var continued: BGContinuedProcessingTask?
        private var continuedID: String?
        private var leftAt: Date?
        private(set) var handedOff = false
        private(set) var expired = false
        private(set) var chars = 0
        private var heartbeat: Task<Void, Never>?
        private var ended = false
        private var endedFinished = false
        private var streamDone = false
        /// The stream said it's finished (its last text is in): never hand over a complete answer.
        func markStreamDone() { streamDone = true }

        init(arm: Arm, route: RouteKind, path: String, session: ChatSession, messageID: UUID, pickedUp: Bool) {
            self.arm = arm; self.route = route; self.path = path; self.session = session; self.chatID = session.id
            self.messageID = messageID; self.pickedUp = pickedUp
        }

        private func s(_ d: Date?) -> String { WalkAway.since(d) }

        func start(endpoint: String?) {
            let where_ = route == .server ? " · server \(WalkAway.addressClass(endpoint.flatMap(URL.init(string:))))" : ""
            WalkAway.log("send · arm \(arm.label) · route \(route.rawValue) · path \(path)\(pickedUp ? " · PICK-UP (asked again on return)" : "")\(where_)")
            guard route != .host else { WalkAway.log("Host route: left as it is (finish-and-hold)"); return }
            switch arm {
            case .off:
                break   // today's AirPad: nothing held
            case .grace:
                bgTask = UIApplication.shared.beginBackgroundTask(withName: "walkaway-grace") { [weak self] in
                    MainActor.assumeIsolated { self?.graceExpired() }
                }
                WalkAway.log("grace: background time held for the turn")
            case .continued:
                submitContinued()
            case .request:
                if route == .apple { submitContinued() }   // no network request to hand over; Apple answers with `respond`
            }
        }

        // Grace

        private func graceExpired() {
            WalkAway.log("grace: iOS ended the background time \(s(leftAt)) after leaving (\(s(startedAt)) after send, \(chars) chars so far)")
            if !ended {
                expired = true
                session?.walkAwayStop(.leftApp, why: "iOS ended the background time (grace) \(s(leftAt)) after leaving")
                if route == .claude || route == .server { PickUp.note(self) }
            }
            endBackgroundTask()
        }

        // Continued task

        private func submitContinued() {
            let id = "\(WalkAway.continuedPrefix).\(UUID().uuidString.prefix(8))"
            continuedID = id
            // The launch handler runs on the queue given here: `.main`, so it may touch the main actor.
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                MainActor.assumeIsolated {
                    guard let self else { WalkAway.log("continued task launched after its turn was gone: completed"); task.setTaskCompleted(success: false); return }
                    self.continuedStarted(task)
                }
            }
            guard ok else { WalkAway.log("continued task: register refused (identifier not permitted)"); return }
            let req = BGContinuedProcessingTaskRequest(identifier: id, title: "AirPad", subtitle: "Writing your answer")
            req.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(req)
                let gpu = BGTaskScheduler.supportedResources.contains(.gpu)
                WalkAway.log("continued task submitted (\(id.suffix(8))) · \(route == .apple ? (WalkAway.appleNonStreamed ? "Apple: whole answer (respond)" : "Apple: streamed") : "streamed") · background GPU on this device: \(gpu ? "yes" : "no")")
            } catch {
                WalkAway.log("continued task: submit failed — \(WalkAway.describe(error))")
            }
        }

        private func continuedStarted(_ task: BGTask) {
            guard let t = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            continued = t
            WalkAway.log("continued task running")
            t.progress.totalUnitCount = 1_000
            t.progress.completedUnitCount = 1
            t.expirationHandler = { [weak self] in
                Task { @MainActor in self?.continuedExpired() }
            }
            // Work with no known length: the count follows the answer's growth (a curve that nears 95 and never
            // reaches it), with a floor that rises slowly with the clock so a long prefill never reads as stalled.
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    self?.pushProgress(tick: true)
                }
            }
            if ended { finishContinued(success: endedFinished) }
        }

        /// Out of 1,000, the answer's growth on a curve that nears 950, and at least one more unit every tick (2 s).
        private func pushProgress(tick: Bool = false) {
            guard let t = continued else { return }
            let byText = Int64(950.0 * (1 - exp(-Double(chars) / 2_000)))
            let cur = t.progress.completedUnitCount
            let v = min(990, max(byText, tick ? cur + 1 : cur))
            if v > cur { t.progress.completedUnitCount = v }
        }

        private func continuedExpired() {
            expired = true
            WalkAway.log("continued task EXPIRED (iOS called its expiration handler) \(s(leftAt)) after leaving (\(s(startedAt)) after send, \(chars) chars kept)")
            session?.walkAwayStop(.leftApp, why: "the continued task expired (iOS)")
            if route == .claude || route == .server { PickUp.note(self) }
            finishContinued(success: false)
        }

        private func finishContinued(success: Bool) {
            heartbeat?.cancel(); heartbeat = nil
            guard let t = continued else { return }
            t.progress.completedUnitCount = 1_000
            t.setTaskCompleted(success: success)
            WalkAway.log("continued task completed (\(success ? "success" : "not success"))")
            continued = nil
        }

        private func endBackgroundTask() {
            guard bgTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }

        // During the turn

        func progress(chars: Int) {
            self.chars = chars
            pushProgress()
        }

        func appLeft() {
            leftAt = Date()
            let remaining = UIApplication.shared.backgroundTimeRemaining
            WalkAway.log("left the app \(s(startedAt)) after send · \(chars) chars so far · backgroundTimeRemaining \(remaining > 1e6 ? "unlimited" : String(format: "%.0f s", remaining))")
            guard arm == .request, route == .claude || route == .server, !ended, !handedOff, !streamDone else { return }
            let recipe = route == .claude ? claudeRecipe : WalkAway.takeServerRecipe()
            guard let recipe else { WalkAway.log("hand-over: no request to hand over (the turn keeps streaming as Off would)"); return }
            // A moment of background time to write the file and start the task.
            let tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-handoff") {}
            handedOff = true
            Turn.live.append(self)
            Background.shared.start(recipe, turn: self)
            if route == .claude { Self.noteClaudeRequest(recipe) }
            session?.walkAwayStop(.handedOff, why: "handed over to the background request")
            UIApplication.shared.endBackgroundTask(tid)
        }

        /// "Show the last request" stays true: the background copy is the last request that left.
        static func noteClaudeRequest(_ r: Recipe) {
            AnthropicClient.lastRequest = .init(at: Date(), url: r.request.url?.absoluteString ?? "",
                                                headers: AnthropicClient.headers(key: "…redacted").merging(["accept": "application/json"]) { $1 }
                                                    .sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                                                body: r.shownBody ?? "", pictures: r.pictures, readEntries: r.readEntries,
                                                sentBytes: r.request.httpBody?.count ?? 0)
        }

        func appBackgrounded() {}

        func appReturned() {
            WalkAway.log("turn on return: \(chars) chars · \(ended ? (handedOff ? "handed over" : "ended") : "still running")\(continued != nil ? " · continued task still held" : "")\(bgTask != .invalid ? " · grace still held" : "")")
        }

        /// The foreground turn ended (finished, stopped, expired, failed or handed over) — `why` says which.
        func end(finished: Bool, why: String) {
            guard !ended else { return }
            ended = true
            endedFinished = finished
            let what = finished ? "complete" : (handedOff ? "handed over" : "not complete")
            WalkAway.log("turn ended · \(what) · why: \(why) · \(chars) chars · \(s(startedAt)) after send\(leftAt != nil ? ", \(s(leftAt)) after leaving" : "")")
            if !handedOff, route != .host, arm != .off {   // Off is today's AirPad: no notification, no background time
                if finished { WalkAway.notifyIfAway("answer finished in arm \(arm.label)") }
                else if UIApplication.shared.applicationState != .active { WalkAway.log("no notification: the turn ended not complete while away") }
            }
            if finished, pickedUp { session?.walkAwayNote(messageID: messageID, WalkAway.pickedUpNote) }
            if !finished, !handedOff, (route == .claude || route == .server), leftAt != nil, arm != .off,
               UIApplication.shared.applicationState != .active { PickUp.note(self) }   // never re-ask in front of the user
            finishContinued(success: finished)
            endBackgroundTask()
            if Turn.current === self { Turn.current = nil }
        }

        func delivered(ok: Bool) {
            WalkAway.log("background request \(ok ? "answered" : "failed") \(s(startedAt)) after send\(leftAt != nil ? ", \(s(leftAt)) after leaving" : "")")
            if ok { WalkAway.notifyIfAway("background request") } else { PickUp.note(self) }
            Turn.live.removeAll { $0 === self }
        }
    }

    /// The turn's start (ChatSession.send / sendWithTools): nil on a release build.
    @MainActor static func beginTurn(session: ChatSession, messageID: UUID, route: ModelRouter.Provider, path: String) -> Turn? {
        #if DEBUG || DEVSWITCHES
        let kind: RouteKind
        var endpoint: String?
        switch route {
        case .anthropic: kind = .claude
        case .ollama(let e): kind = .server; endpoint = e
        case .foundationModel, .local: kind = .apple
        case .host: kind = .host
        }
        _ = takeServerRecipe()   // never a stale one from an earlier turn
        let picked = PickUp.consumePending(chatID: session.id)
        let t = Turn(arm: arm, route: kind, path: path, session: session, messageID: messageID, pickedUp: picked)
        Turn.current = t
        t.start(endpoint: endpoint)
        return t
        #else
        return nil
        #endif
    }

    // MARK: - Scripted run (round 2): the testing panel asks a scripted General question in a chat that is never saved

    /// While a scripted run is going, the model it uses (Apple's, or the server as the user set it up). Process-local:
    /// never written anywhere, so the composer's model pill and the saved choice are untouched.
    nonisolated(unsafe) static var scriptedRoute: ModelRouter.Provider?

    @MainActor enum Scripted {
        static let q700 = "Write an explanation, about 700 words, of how ocean tides work."
        static let q1500 = "Write a detailed explanation, about 1,500 words, of how ocean tides work, section by section."
        static var chat: ChatSession?
        static var librarian: LibrarianState?
        static var watcher: Task<Void, Never>?

        static func start(question: String, apple: Bool, store: CorpusStore) {
            if chat?.isStreaming == true || watcher != nil { WalkAway.log("scripted run: one is still going; not started"); return }
            if apple {
                guard ModelRouter.onDeviceAvailable else { WalkAway.log("scripted run: Apple Intelligence isn't available; not started"); return }
                WalkAway.scriptedRoute = .foundationModel
            } else {
                guard let e = ModelRouter.configuredEndpoint else { WalkAway.log("scripted run: no server is set up; not started"); return }
                WalkAway.scriptedRoute = .ollama(endpoint: e)
            }
            let d = UserDefaults.standard
            let savedMode = d.object(forKey: "librarianCorpusAware")   // a fresh LibrarianState persists its mode: put it back
            let lib = LibrarianState()
            lib.corpusAware = false
            if let savedMode { d.set(savedMode, forKey: "librarianCorpusAware") } else { d.removeObject(forKey: "librarianCorpusAware") }
            lib.selectedScope = .corpus
            let c = ChatSession()
            chat = c; librarian = lib
            c.resendHandler = { [weak lib, weak c] q in
                guard let lib, let c else { return }
                await lib.groundedSend(query: q, store: store, chat: c)
            }
            WalkAway.log("scripted run: \(apple ? "Apple Intelligence" : "your server, as set up") · General · \(question == q1500 ? "1,500" : "700")-word question · a chat that is never saved")
            c.startTurn {
                await lib.refreshActiveModel()
                await lib.groundedSend(query: question, store: store, chat: c)
                if let savedMode { d.set(savedMode, forKey: "librarianCorpusAware") } else { d.removeObject(forKey: "librarianCorpusAware") }
            }
            let t0 = Date()
            watcher = Task { @MainActor in
                var quietSince: Date?
                while Date().timeIntervalSince(t0) < 1_500 {
                    try? await Task.sleep(for: .seconds(1))
                    let last = c.messages.last
                    let unfinished = last?.stopped == .handedOff || last?.stopped == .leftApp || last?.isPartial == true
                    let busy = c.isStreaming || (unfinished && (UIApplication.shared.applicationState != .active || !Turn.live.isEmpty))
                    if busy || UIApplication.shared.applicationState != .active { quietSince = nil; continue }
                    quietSince = quietSince ?? Date()
                    if Date().timeIntervalSince(quietSince!) >= 8 { break }
                }
                let last = c.messages.last.flatMap { $0.role == .assistant ? $0 : nil }
                WalkAway.log("scripted run RESULT: \(last?.text.count ?? 0) chars · stopped line: \(last?.stopped.map { AnswerCap.line(for: $0) } ?? "none") · partial: \(last?.isPartial == true ? "yes" : "no") · note: \(last?.walkAwayNote ?? "none") · error: \(c.lastError.map { WalkAway.scrub($0) } ?? "none") · \(Int(Date().timeIntervalSince(t0))) s after start")
                WalkAway.scriptedRoute = nil
                watcher = nil
            }
        }
    }

    // MARK: - Pick-up: an unfinished server / Claude answer is asked again when the user comes back

    @MainActor enum PickUp {
        struct Item { let chatID: UUID; let messageID: UUID; weak var session: ChatSession? }
        static var items: [Item] = []
        static var pendingChat: UUID?
        static func note(_ t: Turn) {
            guard !items.contains(where: { $0.messageID == t.messageID }) else { return }
            items.append(Item(chatID: t.chatID, messageID: t.messageID, session: t.session))
            WalkAway.log("pick-up armed: the answer will be asked again when you come back")
            if UIApplication.shared.applicationState == .active { appReturned() }
        }
        static func appReturned() {
            guard !items.isEmpty else { return }
            let todo = items; items = []
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))   // let the chat settle on screen first
                for it in todo {
                    guard let s = it.session else { WalkAway.log("pick-up skipped: the chat is gone"); continue }
                    let r = await s.walkAwayPickUp(messageID: it.messageID)
                    WalkAway.log("pick-up: \(r)")
                }
            }
        }
        static func consumePending(chatID: UUID) -> Bool {
            guard pendingChat == chatID else { return false }
            pendingChat = nil
            return true
        }
    }

    // MARK: - The background URLSession (arm 4)

    final class Background: NSObject, URLSessionDataDelegate, @unchecked Sendable {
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
            WalkAway.log("background session: discretionary no · launch events yes · request timeout 600 s · resource 3600 s · cellular \(c.allowsCellularAccess ? "yes" : "no") · expensive \(c.allowsExpensiveNetworkAccess ? "yes" : "no") · constrained \(c.allowsConstrainedNetworkAccess ? "yes" : "no")")
            return URLSession(configuration: c, delegate: self, delegateQueue: nil)
        }()

        struct Tag: Codable { let chatID: UUID; let messageID: UUID; let route: String; let model: String; var candidates: [ChatSession.Message.Citation]? }

        @MainActor func start(_ r: Recipe, turn: Turn) {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("walkaway", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(turn.messageID.uuidString).json")
            do {
                try (r.request.httpBody ?? Data()).write(to: file, options: [.completeFileProtectionUntilFirstUserAuthentication])
            } catch { WalkAway.log("hand-over: couldn't write the body (\(WalkAway.describe(error)))"); return }
            var req = r.request
            req.httpBody = nil
            let task = session.uploadTask(with: req, fromFile: file)
            let tag = Tag(chatID: turn.chatID, messageID: turn.messageID, route: r.route.rawValue, model: r.model, candidates: turn.candidates)
            task.taskDescription = (try? JSONEncoder().encode(tag)).map { String(decoding: $0, as: UTF8.self) }
            task.resume()
            WalkAway.log("hand-over: background request started (\(r.route.rawValue), \(r.request.httpBody?.count ?? 0) bytes, \(WalkAway.addressClass(r.request.url)), task \(task.taskIdentifier))")
        }

        @MainActor func handleEvents(_ completion: @escaping () -> Void) {
            WalkAway.log("woken for background-session events (\(UIApplication.shared.applicationState == .background ? "in the background" : "in the app"))")
            lock.withLock { finishEvents = completion }
            _ = session
        }

        @MainActor func appReturned() {
            WalkAway.applyPending()
            session.getAllTasks { tasks in
                guard !tasks.isEmpty else { return }
                for t in tasks {
                    let st = ["running", "suspended", "canceling", "completed"][min(t.state.rawValue, 3)]
                    WalkAway.log("background task \(t.taskIdentifier) on return: \(st) · sent \(t.countOfBytesSent) · received \(t.countOfBytesReceived)\(t.error.map { " · error \(WalkAway.describe($0))" } ?? "")")
                }
            }
        }

        // Task states (each logged as it happens)
        func urlSession(_ session: URLSession, task: URLSessionTask, willBeginDelayedRequest request: URLRequest,
                        completionHandler: @escaping (URLSession.DelayedRequestDisposition, URLRequest?) -> Void) {
            WalkAway.log("background task \(task.taskIdentifier): the system is starting it after a delay")
            completionHandler(.continueLoading, nil)
        }
        func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
            WalkAway.log("background task \(task.taskIdentifier): waiting for connectivity")
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if totalBytesSent >= totalBytesExpectedToSend {
                WalkAway.log("background task \(task.taskIdentifier): request sent (\(totalBytesSent) bytes) \(WalkAway.since(WalkAway.leftAt)) after leaving")
            }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            WalkAway.log("background task \(dataTask.taskIdentifier): response HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) \(WalkAway.since(WalkAway.leftAt)) after leaving")
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let first = lock.withLock { () -> Bool in
                buffers[dataTask.taskIdentifier, default: Data()].append(data)
                return firstByte.insert(dataTask.taskIdentifier).inserted
            }
            if first { WalkAway.log("background task \(dataTask.taskIdentifier): first bytes back \(WalkAway.since(WalkAway.leftAt)) after leaving") }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            for (i, t) in metrics.transactionMetrics.enumerated() {
                func ms(_ a: Date?, _ b: Date?) -> String { (a != nil && b != nil) ? String(format: "%.0f ms", b!.timeIntervalSince(a!) * 1000) : "–" }
                let iface = [t.isCellular ? "cellular" : "not cellular", t.isExpensive ? "expensive" : nil, t.isConstrained ? "constrained" : nil]
                    .compactMap { $0 }.joined(separator: ", ")
                WalkAway.log("background task \(task.taskIdentifier) metrics[\(i)]: \(t.resourceFetchType == .networkLoad ? "network" : "other") · \(t.networkProtocolName ?? "?") · local \(t.localAddress.map(WalkAway.hostClass) ?? "?") → remote \(t.remoteAddress.map(WalkAway.hostClass) ?? "?") · \(iface) · reused \(t.isReusedConnection ? "yes" : "no") · connect \(ms(t.connectStartDate, t.connectEndDate)) · wait for answer \(ms(t.requestEndDate, t.responseStartDate)) · total \(ms(t.fetchStartDate, t.responseEndDate))")
            }
            WalkAway.log("background task \(task.taskIdentifier) metrics: redirects \(metrics.redirectCount) · whole task \(String(format: "%.1f s", metrics.taskInterval.duration))")
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let data = lock.withLock { buffers.removeValue(forKey: task.taskIdentifier) } ?? Data()
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let tag = task.taskDescription.flatMap { try? JSONDecoder().decode(Tag.self, from: Data($0.utf8)) }
            WalkAway.log("background task \(task.taskIdentifier) completed · HTTP \(status) · \(data.count) bytes\(error.map { " · error \(WalkAway.describe($0))" } ?? "")")
            Task { @MainActor in
                guard let tag else { WalkAway.log("background request ended without its tag"); return }
                let parsed = (error == nil && status == 200) ? WalkAway.parse(data, route: tag.route) : nil
                if parsed == nil, error == nil { WalkAway.log("background request: no answer text in the reply (HTTP \(status), \(data.count) bytes)") }
                WalkAway.deliver(tag: tag, parsed: parsed)
            }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            let f = lock.withLock { defer { finishEvents = nil }; return finishEvents }
            DispatchQueue.main.async { f?() }
        }
    }

    struct Parsed: Codable { let text: String; let usage: AnthropicClient.Usage?; let model: String? }

    static func parse(_ data: Data, route: String) -> Parsed? {
        // A streamed server reply: Ollama NDJSON (`message.content` per line) or OpenAI SSE (`data: {choices[0].delta}`).
        if route == RouteKind.server.rawValue, (try? JSONSerialization.jsonObject(with: data)) == nil {
            var text = "", model: String?, done = false
            for raw in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("data:") { line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                if line == "[DONE]" { done = true; continue }
                guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                model = model ?? o["model"] as? String
                if let m = o["message"] as? [String: Any], let t = m["content"] as? String { text += t }
                if let c = (o["choices"] as? [[String: Any]])?.first, let d = c["delta"] as? [String: Any], let t = d["content"] as? String { text += t }
                if o["done"] as? Bool == true { done = true }
                if let c = (o["choices"] as? [[String: Any]])?.first, c["finish_reason"] is String { done = true }
            }
            WalkAway.log("background reply read as a stream: \(text.count) chars\(done ? ", ended normally" : ", NO end marker (cut short?)")")
            return (text.isEmpty || !done) ? nil : Parsed(text: text, usage: nil, model: model)   // cut short → the failure path
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if route == RouteKind.claude.rawValue {
            let blocks = obj["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            let u = (obj["usage"] as? [String: Any]).map { AnthropicClient.merge(.init(), $0) }
            return text.isEmpty ? nil : Parsed(text: text, usage: u, model: obj["model"] as? String)
        }
        // Your own server: Ollama /api/chat (`message.content`) or OpenAI-compatible (`choices[0].message.content`).
        if let m = obj["message"] as? [String: Any], let t = m["content"] as? String, !t.isEmpty {
            return Parsed(text: t, usage: nil, model: obj["model"] as? String)
        }
        if let c = (obj["choices"] as? [[String: Any]])?.first, let m = c["message"] as? [String: Any], let t = m["content"] as? String, !t.isEmpty {
            return Parsed(text: t, usage: nil, model: obj["model"] as? String)
        }
        return nil
    }

    // Delivery: into the live chat when it is there; otherwise kept until the chat is open again.
    private static let pendingKey = "walkAwayPending"
    struct Pending: Codable { let tag: Background.Tag; let parsed: Parsed }

    @MainActor static func deliver(tag: Background.Tag, parsed: Parsed?) {
        let turn = Turn.live.first { $0.messageID == tag.messageID }
        if let parsed {
            if tag.route == RouteKind.claude.rawValue, let u = parsed.usage {
                // A repeated request is counted: its tokens join the day's total (the answer count stays one).
                CloudSpend.record(u, model: parsed.model ?? tag.model, countsAnswer: false)
                WalkAway.log("cost line: background copy counted (\(u.inputTokens) in / \(u.outputTokens) out)")
            }
            if let s = turn?.session, s.id == tag.chatID {
                let r = s.walkAwayDeliver(messageID: tag.messageID, text: parsed.text, usage: parsed.usage, model: parsed.model ?? tag.model, candidates: tag.candidates)
                WalkAway.log(r)
            } else {
                var all = pending; all.append(Pending(tag: tag, parsed: parsed)); pending = all
                WalkAway.log("answer kept until the chat is open again (AirPad was relaunched)")
            }
        } else if let s = turn?.session, s.id == tag.chatID {
            s.walkAwayFailed(messageID: tag.messageID)   // never "Finishing while you're away…" for ever
            WalkAway.log("background request failed: the turn says so, partial kept")
        }
        turn?.delivered(ok: parsed != nil)
        if turn == nil, parsed != nil { notifyIfAway("background request (after a relaunch)") }
    }

    static var pending: [Pending] {
        get { (UserDefaults.standard.data(forKey: pendingKey)).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: pendingKey) }
    }

    /// Apply kept answers to whichever live chat holds them (on return, and when a chat restores).
    @MainActor static func applyPending(to session: ChatSession? = nil) {
        var left: [Pending] = []
        for p in pending {
            let s = session ?? Turn.live.first { $0.chatID == p.tag.chatID }?.session
            if let s, s.id == p.tag.chatID {
                WalkAway.log("kept answer on return: " + s.walkAwayDeliver(messageID: p.tag.messageID, text: p.parsed.text, usage: p.parsed.usage, model: p.parsed.model ?? p.tag.model, candidates: p.tag.candidates))
            } else { left.append(p) }
        }
        pending = left
    }
}

#if DEBUG || DEVSWITCHES
import SwiftUI

/// Settings › About › Version ×5 › "Leaving the app (testing)": the walk-away spike's switch and what happened.
struct WalkAwayTestingPanel: View {
    @Environment(CorpusStore.self) private var store
    @State private var arm = WalkAway.arm
    @State private var lines = WalkAway.logLines
    @State private var scriptedApple = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Leaving the app (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            Picker("Leaving the app", selection: Binding(get: { arm }, set: { new in
                let firstOn = arm == .off && new != .off && !UserDefaults.standard.bool(forKey: "walkAwayAskedNotify")
                arm = new
                UserDefaults.standard.set(new.rawValue, forKey: WalkAway.armKey)
                WalkAway.log("switch set to \(new.label)")
                if firstOn { UserDefaults.standard.set(true, forKey: "walkAwayAskedNotify"); WalkAway.requestNotificationPermission() }
                lines = WalkAway.logLines
            })) {
                ForEach(WalkAway.Arm.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("walkAwayTesting")
            Text("What keeps an answer going after you leave AirPad or lock the phone. Off is today's AirPad. Applies to the next question.")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
            if !lines.isEmpty {
                Text(lines.suffix(20).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .textSelection(.enabled)
                    // The UI-test runner reads the last 400 lines here (logs only: no screenshot is ever taken).
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(lines.suffix(400).joined(separator: "\n"))
                    .accessibilityIdentifier("walkAwayLog")
            }
            // Round 2 — a scripted General question in a chat that is never saved (the model pill is untouched).
            Picker("Scripted question on", selection: $scriptedApple) {
                Text("Apple Intelligence").tag(true)
                Text("Your server").tag(false)
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("walkAwayScriptedRoute")
            HStack(spacing: 16) {
                Button("Ask 700 words") { WalkAway.Scripted.start(question: WalkAway.Scripted.q700, apple: scriptedApple, store: store); lines = WalkAway.logLines }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayAsk700")
                Button("Ask 1,500 words") { WalkAway.Scripted.start(question: WalkAway.Scripted.q1500, apple: scriptedApple, store: store); lines = WalkAway.logLines }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayAsk1500")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink)
            Text("\(lines.count) lines in the log").font(.system(size: 10)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                .accessibilityIdentifier("walkAwayLogCount")
            HStack(spacing: 16) {
                Button("Copy log") { UIPasteboard.general.string = WalkAway.logLines.joined(separator: "\n"); WalkAway.log("log copied (\(WalkAway.logLines.count) lines)") }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayCopyLog")
                Button("Clear log") { WalkAway.clearLog(); lines = [] }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayClearLog")
                Button("Refresh") { lines = WalkAway.logLines }
                    .buttonStyle(.borderless).accessibilityIdentifier("walkAwayRefresh")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink)
        }
        .padding(.top, 8)
        .onAppear { lines = WalkAway.logLines }
    }
}
#endif

#if DEBUG
/// Walk-away spike — `-WalkAwayProbe "<question>" -WalkAwayProbeOut <dir> [-walkAwayArm off|grace|continued|request]
/// [-WalkAwayProbeWait <s>] [-WalkAwayProbeGeneral YES]`: asks one question exactly as the Ask field does
/// (`chat.startTurn { groundedSend }`), waits for the turn and any background answer, and writes `results.json`.
/// The script around it sends the app away and back with `simctl`.
extension CorpusStore {
    func runWalkAwayProbe() async {
        let d = UserDefaults.standard
        let question = d.string(forKey: "WalkAwayProbe") ?? "What have I written about?"
        let out = URL(fileURLWithPath: d.string(forKey: "WalkAwayProbeOut") ?? NSTemporaryDirectory(), isDirectory: true)
        let wait = d.double(forKey: "WalkAwayProbeWait") > 0 ? d.double(forKey: "WalkAwayProbeWait") : 240
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await rebuildBlockIndexNow()
        await backfillCatalog()
        let spendBefore = CloudSpend.today()
        WalkAway.clearLog()
        if d.bool(forKey: "WalkAwayProbeProvisional") {   // quiet permission: granted with no prompt, so posting can be proven
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.provisional, .alert, .sound])) ?? false
            WalkAway.log("probe: provisional notification permission \(ok ? "granted" : "refused")")
        }
        let librarian = LibrarianState()
        let general = d.bool(forKey: "WalkAwayProbeGeneral")
        librarian.selectedScope = .corpus
        librarian.corpusAware = !general
        await librarian.refreshActiveModel()
        let chat = ChatSession()
        NSLog("[WalkAwayProbe] START arm=%@ route=%@ general=%d", WalkAway.arm.rawValue, librarian.activeModelLabel, general ? 1 : 0)
        let t0 = Date()
        chat.startTurn { await librarian.groundedSend(query: question, store: self, chat: chat) }
        // Wait for the foreground turn, then for a handed-over one to land, or a pick-up to finish (or the wait to run out).
        var settledAt: Date?
        while Date().timeIntervalSince(t0) < wait {
            try? await Task.sleep(for: .milliseconds(500))
            let last = chat.messages.last
            let settled = !chat.isStreaming && last?.role == .assistant && last?.stopped != .handedOff
                && last?.stopped != .leftApp && last?.isPartial != true
            if settled { settledAt = settledAt ?? Date() } else { settledAt = nil }
            if let s = settledAt, Date().timeIntervalSince(s) > 3 { break }
        }
        try? await Task.sleep(for: .seconds(2))
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        let last = chat.messages.last
        let spend = CloudSpend.today()
        let row: [String: Any] = [
            "arm": WalkAway.arm.rawValue, "seconds": Date().timeIntervalSince(t0), "general": general,
            "answerChars": last?.role == .assistant ? (last?.text.count ?? 0) : 0,
            "answerTail": String((last?.text ?? "").suffix(80)),
            "stopped": last?.stopped?.rawValue ?? "none", "isPartial": last?.isPartial == true,
            "walkAwayNote": last?.walkAwayNote ?? "",
            "error": chat.lastError ?? "",
            "cloudAnswersToday": spend.answers - spendBefore.answers,
            "cloudInputTokensToday": spend.inputTokens - spendBefore.inputTokens,
            "log": WalkAway.logLines,
            "deliveredNotifications": delivered.map { ["body": $0.request.content.body] },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("results.json"))
        }
        NSLog("[WalkAwayProbe] done chars=%d stopped=%@", (row["answerChars"] as? Int) ?? 0, (row["stopped"] as? String) ?? "")
    }
}
#endif
