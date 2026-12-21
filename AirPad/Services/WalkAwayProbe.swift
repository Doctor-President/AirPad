#if DEBUG
import Foundation
import UserNotifications

/// `-WalkAwayProbe "<question>"` (DEBUG only; from the spike's probe) — one Librarian question through the Ask field's
/// own call (`chat.startTurn { groundedSend }`), then waits for the turn and any background answer or pick-up, and writes
/// `results.json` to `-WalkAwayProbeOut`. `scripts/librarian/rebuild/walkaway_probe.sh` sends the app away and back.
/// `-WalkAwayProbeGeneral YES` asks in General; `-WalkAwayProbeProvisional YES` takes quiet notification permission so
/// posting can be proven with no prompt.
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
        if d.bool(forKey: "WalkAwayProbeProvisional") {
            UserDefaults.standard.set(true, forKey: "walkAwayAskedNotifications")
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.provisional, .alert, .sound])) ?? false
            WalkAway.log("probe: provisional notification permission \(ok ? "granted" : "refused")")
        }
        let librarian = LibrarianState()
        let general = d.bool(forKey: "WalkAwayProbeGeneral")
        librarian.selectedScope = .corpus
        librarian.corpusAware = !general
        await librarian.refreshActiveModel()
        let chat = ChatSession()
        NSLog("[WalkAwayProbe] START route=%@ general=%d", librarian.activeModelLabel, general ? 1 : 0)
        let t0 = Date()
        chat.startTurn { await librarian.groundedSend(query: question, store: self, chat: chat) }
        var settledAt: Date?
        while Date().timeIntervalSince(t0) < wait {
            try? await Task.sleep(for: .milliseconds(500))
            let last = chat.messages.last
            let settled = !chat.isStreaming && last?.role == .assistant && last?.stopped != .handedOff
                && last?.stopped != .leftApp && last?.isPartial != true
            // An Apple answer cut by leaving is settled once its plain line is on it.
            let appleCut = last?.stopped == .leftApp && last?.walkAwayNote == WalkAway.appleNeedsOpenNote && !chat.isStreaming
            if settled || appleCut { settledAt = settledAt ?? Date() } else { settledAt = nil }
            if let s = settledAt, Date().timeIntervalSince(s) > 3 { break }
        }
        try? await Task.sleep(for: .seconds(2))
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        let last = chat.messages.last
        let spend = CloudSpend.today()
        let row: [String: Any] = [
            "seconds": Date().timeIntervalSince(t0), "general": general,
            "answerChars": last?.role == .assistant ? (last?.text.count ?? 0) : 0,
            "stopped": last?.stopped?.rawValue ?? "none", "isPartial": last?.isPartial == true,
            "walkAwayNote": last?.walkAwayNote ?? "",
            "error": chat.lastError ?? "",
            "cloudAnswersToday": spend.answers - spendBefore.answers,
            "cloudInputTokensToday": spend.inputTokens - spendBefore.inputTokens,
            "log": WalkAway.logLines,
            "deliveredNotifications": delivered.map { $0.request.content.body },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("results.json"))
        }
        NSLog("[WalkAwayProbe] done chars=%d stopped=%@", (row["answerChars"] as? Int) ?? 0, (row["stopped"] as? String) ?? "")
    }
}
#endif
