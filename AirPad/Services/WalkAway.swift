import Foundation
import UIKit
import BackgroundTasks
import UserNotifications

/// Walk-away spike (Librarian groundwork, Part A, 2026-12-20) — SCRATCH BRANCH `spike-walk-away`, never merged.
///
/// The question: which iOS tool reliably finishes a Librarian answer after the user leaves the app or locks the phone,
/// on the network routes (Claude, your own server), and what happens with Apple's on-device model. One testing switch,
/// Settings › About › Version ×5 › "Leaving the app (testing)", with three arms:
///   • Off — today's behaviour; the turn holds a plain `beginBackgroundTask` only so the log can say how long iOS gives
///     it (that assertion is the cheapest tool there is; nothing else changes).
///   • Continued task — the turn runs inside a `BGContinuedProcessingTask` submitted at send (the system's progress
///     display); progress is reported from the answer's growth plus a slow clock so a long read never looks stalled.
///     On expiry the partial answer is kept and the turn says so.
///   • Background request — at the moment of LEAVING (not at send: a send-time copy would bill every Claude answer twice
///     even when the user stays), a turn still streaming on Claude or your own server is handed to a background
///     `URLSession` as the same request, non-streamed; the foreground stream stops and keeps its partial; the system
///     finishes the request while the app is suspended; the whole answer then replaces the partial, grow-only. On
///     Claude the copy is a second request (its input is billed again, and the abandoned stream's output so far);
///     both are counted in the cost line. Apple's model has no network request to hand over: under this arm its turn
///     runs in a continued task with the NON-streamed `respond` (observation only, as the directive asks).
/// The Host path is untouched in every arm (it has its own finish-and-hold, BUG 36).
/// A notification whose text is exactly "Your answer is ready" posts when an answer finishes while the app is away.
enum WalkAway {
    enum Arm: String, CaseIterable, Sendable {
        case off, continued, request
        var label: String {
            switch self {
            case .off: return "Off"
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

    /// The arm in force. Testing builds only; everything else is Off.
    static var arm: Arm {
        #if DEBUG || DEVSWITCHES
        return Arm(rawValue: UserDefaults.standard.string(forKey: armKey) ?? "") ?? .off
        #else
        return .off
        #endif
    }

    /// Apple's model under the Background request arm answers with the non-streamed `respond` (read by `ModelRouter`).
    static var appleNonStreamed: Bool { arm == .request }

    // MARK: - The log ("What happened" in the panel; also NSLog for the Simulator console)

    private static let logKey = "walkAwayLog"
    @MainActor static func log(_ line: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let stamped = "\(f.string(from: Date())) \(line)"
        var lines = UserDefaults.standard.stringArray(forKey: logKey) ?? []
        lines.append(stamped)
        if lines.count > 80 { lines.removeFirst(lines.count - 80) }
        UserDefaults.standard.set(lines, forKey: logKey)
        NSLog("[WalkAway] %@", line)
    }
    static var logLines: [String] { UserDefaults.standard.stringArray(forKey: logKey) ?? [] }
    static func clearLog() { UserDefaults.standard.removeObject(forKey: logKey) }

    // MARK: - The recipe: the same request, non-streamed (set by the route that is streaming)

    struct Recipe: @unchecked Sendable {
        let route: RouteKind
        let model: String
        let request: URLRequest     // body has stream:false
        let shownBody: String?      // Claude: the body as "Show the last request" shows it (pictures replaced)
        let pictures: [String]
        let readEntries: [CloudReadEntry]
    }
    private static let recipeLock = NSLock()
    nonisolated(unsafe) private static var _serverRecipe: Recipe?
    /// `ModelRouter.streamOllama` offers its request here as it starts (any thread).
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

    // MARK: - App lifecycle

    @MainActor static func install() {
        let nc = NotificationCenter.default
        // Review #2 — the hand-over starts on RESIGN ACTIVE (lock, Home swipe, app switcher, Control Center): a background
        // URLSession transfer started once the app is already in the background is always discretionary.
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Turn.current?.appLeft() }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Turn.current?.appBackgrounded() }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Turn.current?.appReturned(); Background.shared.appReturned() }
        }
        _ = Background.shared.session   // re-attach to the background session (results that finished while AirPad was gone)
    }

    /// When the switch first leaves Off: ask once for notification permission.
    @MainActor static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            Task { @MainActor in log("notification permission: \(ok ? "allowed" : "not allowed")\(err.map { " (\($0.localizedDescription))" } ?? "")") }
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
        // Review #3 — hold a little background time until the post is through (the session's events handler and a
        // continued task's completion would otherwise let iOS suspend AirPad before `add` reaches the system).
        var tid = UIBackgroundTaskIdentifier.invalid
        tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-notify") { UIApplication.shared.endBackgroundTask(tid) }
        center.add(req) { err in
            center.getNotificationSettings { st in
                let auth = ["not asked yet", "not allowed", "allowed", "provisional", "ephemeral"][min(Int(st.authorizationStatus.rawValue), 4)]
                Task { @MainActor in
                    log("notification \(err == nil ? "posted" : "not posted: \(err!.localizedDescription)") · permission \(auth)")
                    UIApplication.shared.endBackgroundTask(tid)
                }
            }
        }
    }

    // MARK: - One turn

    @MainActor final class Turn {
        static weak var current: Turn?
        static var live: [Turn] = []   // keeps a handed-off turn alive until its answer lands

        let arm: Arm
        let route: RouteKind
        let chatID: UUID
        let messageID: UUID
        weak var session: ChatSession?
        let startedAt = Date()
        var claudeRecipe: Recipe?
        var candidates: [ChatSession.Message.Citation] = []
        private var bgTask: UIBackgroundTaskIdentifier = .invalid
        private var continued: BGContinuedProcessingTask?
        private var continuedID: String?
        private var leftAt: Date?
        private(set) var handedOff = false
        private(set) var expired = false
        private var chars = 0
        private var heartbeat: Task<Void, Never>?
        private var ended = false
        private var streamDone = false
        /// Review #10 — the stream said it's finished (its last text is in): never hand over a complete answer.
        func markStreamDone() { streamDone = true }

        init(arm: Arm, route: RouteKind, session: ChatSession, messageID: UUID) {
            self.arm = arm; self.route = route; self.session = session; self.chatID = session.id; self.messageID = messageID
        }

        private func s(_ d: Date?) -> String { d.map { String(format: "%.1f s", Date().timeIntervalSince($0)) } ?? "?" }

        func start() {
            WalkAway.log("send · arm \(arm.label) · route \(route.rawValue)")
            guard route != .host else { WalkAway.log("Host route: left as it is (finish-and-hold)"); return }
            switch arm {
            case .off:
                bgTask = UIApplication.shared.beginBackgroundTask(withName: "walkaway-off") { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        WalkAway.log("Off: iOS ended the background time \(self.s(self.leftAt)) after leaving (\(self.s(self.startedAt)) after send)")
                        self.endBackgroundTask()
                    }
                }
            case .continued:
                submitContinued()
            case .request:
                if route == .apple { submitContinued() }   // no network request to hand over; observed with `respond`
            }
        }

        // Continued task

        private func submitContinued() {
            let id = "\(WalkAway.continuedPrefix).\(UUID().uuidString.prefix(8))"
            continuedID = id
            // Review #1 — the launch handler runs on the queue given here: `.main`, so it may touch the main actor.
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                MainActor.assumeIsolated {
                    guard let self else { task.setTaskCompleted(success: false); return }
                    self.continuedStarted(task)
                }
            }
            guard ok else { WalkAway.log("continued task: register refused (identifier not permitted)"); return }
            let req = BGContinuedProcessingTaskRequest(identifier: id, title: "AirPad", subtitle: "Writing your answer")
            req.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(req)
                let gpu = BGTaskScheduler.supportedResources.contains(.gpu)
                WalkAway.log("continued task submitted (\(id.suffix(8))) · background GPU on this device: \(gpu ? "yes" : "no")")
            } catch {
                WalkAway.log("continued task: submit failed — \(error.localizedDescription) [\((error as NSError).code)]")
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
            if ended { finishContinued(success: true) }
        }

        /// Work with no known length (review #6): out of 1,000, the answer's growth on a curve that nears 950, and at
        /// least one more unit every tick (2 s) so the count never stands still (up to 990, ~30 min).
        private func pushProgress(tick: Bool = false) {
            guard let t = continued else { return }
            let byText = Int64(950.0 * (1 - exp(-Double(chars) / 2_000)))
            let cur = t.progress.completedUnitCount
            let v = min(990, max(byText, tick ? cur + 1 : cur))
            if v > cur { t.progress.completedUnitCount = v }
        }

        private func continuedExpired() {
            expired = true
            WalkAway.log("continued task EXPIRED \(s(leftAt)) after leaving (\(s(startedAt)) after send, \(chars) chars kept)")
            session?.walkAwayStop(.leftApp)
            finishContinued(success: false)
        }

        private func finishContinued(success: Bool) {
            heartbeat?.cancel(); heartbeat = nil
            guard let t = continued else { return }
            t.progress.completedUnitCount = 1_000
            t.setTaskCompleted(success: success)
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
            guard let recipe else { WalkAway.log("hand-over: no request to hand over"); return }
            // A moment of background time to write the file and start the task.
            let tid = UIApplication.shared.beginBackgroundTask(withName: "walkaway-handoff") {}
            handedOff = true
            Turn.live.append(self)
            Background.shared.start(recipe, turn: self)
            if route == .claude { Self.noteClaudeRequest(recipe) }
            session?.walkAwayStop(.handedOff)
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

        func appBackgrounded() {
            WalkAway.log("in the background \(s(leftAt)) after leaving · backgroundTimeRemaining \(UIApplication.shared.backgroundTimeRemaining > 1e6 ? "unlimited" : String(format: "%.0f s", UIApplication.shared.backgroundTimeRemaining))")
        }

        func appReturned() {
            WalkAway.log("back in the app \(s(leftAt)) after leaving · \(chars) chars · turn \(ended ? (handedOff ? "handed over" : "finished") : "still running")")
        }

        /// The foreground turn ended (finished, stopped, expired or handed over).
        func end(finished: Bool) {
            guard !ended else { return }
            ended = true
            WalkAway.log("turn ended · \(finished ? "complete" : (handedOff ? "handed over" : (expired ? "expired, partial kept" : "not complete"))) · \(s(startedAt)) after send\(leftAt != nil ? ", \(s(leftAt)) after leaving" : "")")
            if !handedOff, route != .host, finished { WalkAway.notifyIfAway("answer finished in arm \(arm.label)") }
            finishContinued(success: finished)
            endBackgroundTask()
            if Turn.current === self { Turn.current = nil }
        }

        func delivered(ok: Bool) {
            WalkAway.log("background request \(ok ? "answered" : "failed") \(s(startedAt)) after send\(leftAt != nil ? ", \(s(leftAt)) after leaving" : "")")
            if ok { WalkAway.notifyIfAway("background request") }
            Turn.live.removeAll { $0 === self }
        }
    }

    /// The turn's start (ChatSession.send): nil when the switch is Off on a release build path that needs nothing.
    @MainActor static func beginTurn(session: ChatSession, messageID: UUID, route: ModelRouter.Provider) -> Turn? {
        #if DEBUG || DEVSWITCHES
        let kind: RouteKind
        switch route {
        case .anthropic: kind = .claude
        case .ollama: kind = .server
        case .foundationModel, .local: kind = .apple
        case .host: kind = .host
        }
        _ = takeServerRecipe()   // never a stale one from an earlier turn
        let t = Turn(arm: arm, route: kind, session: session, messageID: messageID)
        Turn.current = t
        t.start()
        return t
        #else
        return nil
        #endif
    }

    // MARK: - The background URLSession (arm 3)

    final class Background: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        static let shared = Background()
        private let lock = NSLock()
        private var buffers: [Int: Data] = [:]
        private var finishEvents: (() -> Void)?
        lazy var session: URLSession = {
            let c = URLSessionConfiguration.background(withIdentifier: WalkAway.sessionID)
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = true
            c.timeoutIntervalForRequest = 600
            c.timeoutIntervalForResource = 3_600
            return URLSession(configuration: c, delegate: self, delegateQueue: nil)
        }()

        struct Tag: Codable { let chatID: UUID; let messageID: UUID; let route: String; let model: String; var candidates: [ChatSession.Message.Citation]? }

        @MainActor func start(_ r: Recipe, turn: Turn) {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("walkaway", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(turn.messageID.uuidString).json")
            do { try (r.request.httpBody ?? Data()).write(to: file) } catch { WalkAway.log("hand-over: couldn't write the body (\(error.localizedDescription))"); return }
            var req = r.request
            req.httpBody = nil
            let task = session.uploadTask(with: req, fromFile: file)
            let tag = Tag(chatID: turn.chatID, messageID: turn.messageID, route: r.route.rawValue, model: r.model, candidates: turn.candidates)
            task.taskDescription = (try? JSONEncoder().encode(tag)).map { String(decoding: $0, as: UTF8.self) }
            task.resume()
            WalkAway.log("hand-over: background request started (\(r.route.rawValue), \(r.request.httpBody?.count ?? 0) bytes)")
        }

        @MainActor func handleEvents(_ completion: @escaping () -> Void) {
            WalkAway.log("woken for background-session events")
            lock.withLock { finishEvents = completion }
            _ = session
        }

        @MainActor func appReturned() { WalkAway.applyPending() }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.withLock { buffers[dataTask.taskIdentifier, default: Data()].append(data) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let data = lock.withLock { buffers.removeValue(forKey: task.taskIdentifier) } ?? Data()
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let tag = task.taskDescription.flatMap { try? JSONDecoder().decode(Tag.self, from: Data($0.utf8)) }
            Task { @MainActor in
                guard let tag else { WalkAway.log("background request ended without its tag"); return }
                if let error { WalkAway.log("background request error: \(error.localizedDescription)") }
                let parsed = (error == nil && status == 200) ? WalkAway.parse(data, route: tag.route) : nil
                if parsed == nil, error == nil { WalkAway.log("background request HTTP \(status) (\(data.count) bytes)") }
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
                // A repeated request is counted (review #9): its tokens join the day's total (the answer count stays one).
                CloudSpend.record(u, model: parsed.model ?? tag.model, countsAnswer: false)
                WalkAway.log("cost line: background copy counted (\(u.inputTokens) in / \(u.outputTokens) out)")
            }
            if let s = turn?.session, s.id == tag.chatID {
                let r = s.walkAwayDeliver(messageID: tag.messageID, text: parsed.text, usage: parsed.usage, model: parsed.model ?? tag.model, candidates: tag.candidates)
                WalkAway.log(r)
            } else {
                var all = pending; all.append(Pending(tag: tag, parsed: parsed)); pending = all
                WalkAway.log("answer kept until the chat is open again")
            }
        } else if let s = turn?.session, s.id == tag.chatID {
            s.walkAwayFailed(messageID: tag.messageID)   // review #4 — never "Finishing while you're away…" for ever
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
    @State private var arm = WalkAway.arm
    @State private var lines = WalkAway.logLines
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
                Text(lines.suffix(14).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .textSelection(.enabled).accessibilityIdentifier("walkAwayLog")
            }
            HStack(spacing: 16) {
                Button("Copy log") { UIPasteboard.general.string = WalkAway.logLines.joined(separator: "\n") }
                Button("Clear log") { WalkAway.clearLog(); lines = [] }
                Button("Refresh") { lines = WalkAway.logLines }
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(AppearancePalette.ink)
        }
        .padding(.top, 8)
        .onAppear { lines = WalkAway.logLines }
    }
}
#endif

#if DEBUG
/// Walk-away spike — `-WalkAwayProbe "<question>" -WalkAwayProbeOut <dir> [-walkAwayArm off|continued|request]
/// [-WalkAwayProbeWait <s>]`: asks one Library question exactly as the Ask field does (`chat.startTurn { groundedSend }`),
/// waits for the turn and any background answer, and writes `results.json` (what the chat holds, the cost line, the
/// last request's URL and size, the walk-away log). The script around it sends the app away and back with `simctl`.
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
        librarian.selectedScope = .corpus
        librarian.corpusAware = true
        await librarian.refreshActiveModel()
        let chat = ChatSession()
        NSLog("[WalkAwayProbe] START arm=%@ route=%@", WalkAway.arm.rawValue, librarian.activeModelLabel)
        let t0 = Date()
        chat.startTurn { await librarian.groundedSend(query: question, store: self, chat: chat) }
        // Wait for the foreground turn, then for a handed-over one to land (or the wait to run out).
        while Date().timeIntervalSince(t0) < wait {
            try? await Task.sleep(for: .milliseconds(500))
            let last = chat.messages.last
            let settled = !chat.isStreaming && last?.role == .assistant && last?.stopped != .handedOff
            if settled { break }
        }
        try? await Task.sleep(for: .seconds(2))
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        let last = chat.messages.last
        let spend = CloudSpend.today()
        let row: [String: Any] = [
            "arm": WalkAway.arm.rawValue, "seconds": Date().timeIntervalSince(t0),
            "answerChars": last?.role == .assistant ? (last?.text.count ?? 0) : 0,
            "answerTail": String((last?.text ?? "").suffix(80)),
            "stopped": last?.stopped?.rawValue ?? "none", "isPartial": last?.isPartial == true,
            "error": chat.lastError ?? "",
            "cloudAnswersToday": spend.answers - spendBefore.answers,
            "cloudInputTokensToday": spend.inputTokens - spendBefore.inputTokens,
            "lastRequestURL": AnthropicClient.lastRequest?.url ?? "", "lastRequestBytes": AnthropicClient.lastRequest?.sentBytes ?? 0,
            "lastRequestStreams": (AnthropicClient.lastRequest?.body.contains(#""stream":true"#) ?? false),
            "ledgerInputTokens": last.flatMap { CloudLedger.shared.answer($0.id)?.usage.inputTokens } ?? -1,
            "log": WalkAway.logLines,
            "deliveredNotifications": delivered.map { ["title": $0.request.content.title, "subtitle": $0.request.content.subtitle, "body": $0.request.content.body] },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("results.json"))
        }
        NSLog("[WalkAwayProbe] done chars=%d stopped=%@", (row["answerChars"] as? Int) ?? 0, (row["stopped"] as? String) ?? "")
    }
}
#endif
