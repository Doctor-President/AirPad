import XCTest

/// Walk-away round 2 — drives the TESTFLIGHT build of AirPad on T's iPhone by bundle id (this runner installs no AirPad).
/// Everything happens in Settings › About › Version ×5 › "Leaving the app (testing)": the arm switch, the scripted-run
/// model (Apple Intelligence / Your server, process-local, the model pill untouched) and "Ask 700 / 1,500 words", which
/// asks the scripted General question in a chat that is never saved. Then the runner locks the phone, waits, wakes it,
/// waits for T to unlock, and reads the app's log from the panel. Logs only: no screenshot (attachments off in the
/// xctestrun; nothing here calls `screenshot()`), and never the app's element tree on the phone.
/// Env: ARM (Off|Grace|Continued task|Background request), ROUTE (apple|server), Q (700|1500), LOCK (s, default 120),
/// LEAVE (s after Ask, default 6), RESTORE_ARM for testRestore.
@MainActor final class WalkAwayRun: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.doctorpresident.airpad")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws { continueAfterFailure = true }

    func stamp() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date()) }
    func say(_ s: String) { print("RUNNER \(stamp()) \(s)") }
    func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func scrollTo(_ e: XCUIElement) {
        for _ in 0..<10 where !(e.exists && e.isHittable) { app.swipeUp(velocity: .slow) }
    }

    /// From wherever AirPad is: the testing panel (Menu › Settings › About › Version ×5), unless it's already on screen.
    func openPanel() -> Bool {
        if any("walkAwayTesting").exists { return true }
        if any("aboutVersion").exists {
            for _ in 0..<5 { any("aboutVersion").tap() }
            scrollTo(any("walkAwayTesting")); return any("walkAwayTesting").exists
        }
        var menu: XCUIElement?
        for _ in 0..<5 {
            let dm = app.buttons["dashboard.menu"].firstMatch
            if dm.exists && dm.isHittable { menu = dm }
            if menu != nil { break }
            // The Today screen keeps its scroll: bring its header (and the Menu button) back into view.
            // Never swipe while the Map is up (a swipe there would pan T's Map).
            let onMap = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mapOrb-'")).firstMatch.exists
            if dm.exists && !dm.isHittable && !onMap {
                for _ in 0..<8 where !dm.isHittable { app.swipeDown(velocity: .fast) }
                continue
            }
            // Chrome back buttons only (the Map's and Recents'): they lead OUT to Today; nothing of T's is opened.
            for id in ["chevron.backward", "chevron.left"] {
                let back = app.buttons[id].firstMatch
                if back.exists && back.isHittable { back.tap(); say("back (\(id))"); break }
            }
            sleep(2)
        }
        guard let menu else { say("no Menu button"); return false }
        menu.tap()
        let settings = app.buttons["menu.settings"].firstMatch
        if !settings.waitForExistence(timeout: 4) {
            // The Librarian sheet can sit over the chrome: lower it with its own collapse control, then the menu again.
            // (Chrome only: never a map orb, an entry or a chat row.)
            for id in ["chevron.down", "Dismiss keyboard"] {
                let b = app.buttons[id].firstMatch
                if b.exists && b.isHittable { b.tap(); sleep(2); say("lowered the sheet (\(id))"); break }
            }
            let m2 = app.buttons["chrome.menu"].firstMatch
            if m2.exists && m2.isHittable { m2.tap() }
        }
        if !settings.waitForExistence(timeout: 6) {
            // Identifiers only (developer names, never labels: a label could carry an entry's title).
            let ids = app.buttons.allElementsBoundByIndex.prefix(60).map(\.identifier).filter { !$0.isEmpty && !$0.hasPrefix("entry") }
            say("no Settings in the menu · button ids on screen: \(ids.joined(separator: ","))")
            return false
        }
        settings.tap()
        let about = app.buttons["settingsRow.About"].exists ? app.buttons["settingsRow.About"] : any("settingsRow.About")
        guard about.waitForExistence(timeout: 6) else { say("no About row"); return false }
        about.tap()
        let version = any("aboutVersion")
        guard version.waitForExistence(timeout: 5) else { say("no Version row"); return false }
        for _ in 0..<5 { version.tap() }   // exactly 5 (a 7th would change the Host switch)
        scrollTo(any("walkAwayTesting"))
        return any("walkAwayTesting").exists
    }

    func closeSettings() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists && back.isHittable { back.tap(); sleep(1) }
        let done = app.buttons["settingsDone"].exists ? app.buttons["settingsDone"] : app.buttons["Done"].firstMatch
        if done.exists && done.isHittable { done.tap(); sleep(1) }
    }

    func currentArm() -> String {
        let picker = any("walkAwayTesting")
        for label in ["Off", "Grace", "Continued task", "Background request"] where picker.buttons[label].isSelected { return label }
        return "?"
    }

    func setArm(_ arm: String) {
        let picker = any("walkAwayTesting")
        scrollTo(picker)
        let was = currentArm()
        if was != arm { picker.buttons[arm].tap(); sleep(1) }
        say("arm: was \(was), now \(currentArm())")
    }

    func logLines() -> [String] {
        let refresh = app.buttons["walkAwayRefresh"].firstMatch
        scrollTo(refresh)
        if refresh.exists { refresh.tap(); sleep(1) }
        let log = any("walkAwayLog")
        return log.exists ? log.label.components(separatedBy: "\n") : []
    }

    func lock() { XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")) }

    func testSnapshot() {
        app.activate(); sleep(2)
        guard openPanel() else { XCTFail("no panel"); return }
        say("SNAPSHOT arm=\(currentArm())")
        say("SNAPSHOT log readable: \(logLines().count) lines")
        closeSettings()
    }

    func testWalkAway() {
        let arm = env["ARM"] ?? "Grace", route = env["ROUTE"] ?? "apple", q = env["Q"] ?? "700"
        let lockSecs = Int(env["LOCK"] ?? "120") ?? 120, leave = Int(env["LEAVE"] ?? "6") ?? 6
        say("RUN arm=\(arm) route=\(route) q=\(q) lock=\(lockSecs)s leave=\(leave)s")
        app.activate(); sleep(2)
        guard openPanel() else { XCTFail("couldn't reach the testing panel"); return }
        setArm(arm)
        let routePicker = any("walkAwayScriptedRoute")
        scrollTo(routePicker)
        routePicker.buttons[route == "apple" ? "Apple Intelligence" : "Your server"].tap()
        let ask = app.buttons[q == "1500" ? "walkAwayAsk1500" : "walkAwayAsk700"].firstMatch
        scrollTo(ask)
        guard ask.exists else { XCTFail("no Ask button"); return }
        let sentAt = stamp()
        ask.tap()
        say("ASKED")
        sleep(UInt32(leave))
        if env["NOLOCK"] == "1" {
            say("HOME (no lock)"); XCUIDevice.shared.press(.home)
            var waited = 0
            while waited < lockSecs { sleep(10); waited += 10 }
            app.activate(); sleep(2)
        } else {
            say("LOCK"); lock()
            var waited = 0
            while waited < lockSecs { sleep(10); waited += 10 }
            XCUIDevice.shared.press(.home)   // wakes the lock screen
            sleep(3)
            let note = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Your answer is ready'"))
            say("WAKE · lock screen shows \"Your answer is ready\": \(note.count > 0 ? "yes" : "no")")
            say("WAITING FOR UNLOCK")
            var u = 0
            while app.state != .runningForeground && u < 900 { sleep(3); u += 3 }
            say("UNLOCKED after \(u) s · AirPad \(app.state == .runningForeground ? "in front" : "not in front")")
            if app.state != .runningForeground { app.activate(); sleep(2) }
        }
        _ = openPanel()
        // Wait for the run's RESULT line (a pick-up may run first), at most 8 min.
        var lines: [String] = []
        var t = 0
        while t < 480 {
            lines = logLines()
            if lines.contains(where: { $0.contains("scripted run RESULT") && String($0.prefix(8)) >= sentAt }) { break }
            sleep(10); t += 10
        }
        for line in lines where String(line.prefix(8)) >= sentAt { print("APPLOG \(line)") }
        say("DONE after \(t) s of waiting for the result")
    }

    func testRestore() {
        app.activate(); sleep(2)
        guard openPanel() else { XCTFail("no panel"); return }
        if let a = env["RESTORE_ARM"] { setArm(a) }
        closeSettings()
        say("RESTORED")
    }
}

extension WalkAwayRun {
    /// SIMULATOR ONLY (never on T's phone: the tree would hold his entries' titles).
    func testDumpSimOnly() {
        #if targetEnvironment(simulator)
        app.activate(); sleep(3)
        print(app.debugDescription)
        #endif
    }
}

extension WalkAwayRun {
    /// Part 1 of a run: set the arm and the model, ask, wait LEAVE s, lock. (After a lock iOS withdraws the automation
    /// permission, so reading is a separate session after T unlocks.)
    func testAsk() {
        let arm = env["ARM"] ?? "Grace", route = env["ROUTE"] ?? "apple", q = env["Q"] ?? "700"
        let leave = Int(env["LEAVE"] ?? "5") ?? 5
        say("ASK arm=\(arm) route=\(route) q=\(q) leave=\(leave)s")
        app.activate(); sleep(2)
        guard openPanel() else { XCTFail("couldn't reach the testing panel"); return }
        setArm(arm)
        let routePicker = any("walkAwayScriptedRoute")
        scrollTo(routePicker)
        routePicker.buttons[route == "apple" ? "Apple Intelligence" : "Your server"].tap()
        let ask = app.buttons[q == "1500" ? "walkAwayAsk1500" : "walkAwayAsk700"].firstMatch
        scrollTo(ask)
        guard ask.exists else { XCTFail("no Ask button"); return }
        ask.tap()
        say("ASKED")
        sleep(UInt32(leave))
        say("LOCK")
        lock()
        sleep(2)
    }

    /// Part 2: after T unlocks — the panel, wait for the RESULT line after SINCE (HH:mm:ss), print the log since then.
    func testRead() {
        let since = env["SINCE"] ?? "00:00:00"
        app.activate(); sleep(2)
        guard openPanel() else { XCTFail("no panel"); return }
        var lines: [String] = []
        var t = 0
        let maxWait = Int(env["MAXWAIT"] ?? "420") ?? 420
        while t <= maxWait {
            lines = logLines()
            if lines.contains(where: { $0.contains("scripted run RESULT") && String($0.prefix(8)) >= since }) { break }
            sleep(10); t += 10
        }
        for line in lines where String(line.prefix(8)) >= since { print("APPLOG \(line)") }
        say("READ done after \(t) s")
    }
}

extension WalkAwayRun {
    /// Read-only: is AirPad in front on its Today screen? No tap, no activate.
    func testProbe() {
        let front = app.state == .runningForeground
        let today = front && app.buttons["dashboard.menu"].firstMatch.exists && app.buttons["dashboard.menu"].firstMatch.isHittable
        say("PROBE front=\(front) today=\(today)")
    }
}
