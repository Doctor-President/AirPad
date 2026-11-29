import XCTest

/// widget fix-up 2 — the locked widget is a per-widget choice ("Show while AirPad is locked", off by default). Real
/// SpringBoard + app events on an ERASED Simulator, Sample Library only. The Face ID answer is the DEBUG stub
/// authenticator (`-AppLockStubAuth success|fail`, kept across launches so a widget tap's launch uses it too;
/// `-AppLockStubAuthDelay 3` holds the answer so the lock screen is seen up first).
final class PinnedEntryShowWhenLockedUI: XCTestCase {

    static let sidsList = "Sid's list"
    static let sidsListID = "879D7F38-F339-5EE0-91C8-52D11C03653C"
    static let nineShots = "nine shots"

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    static let shotsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("build/fixup3/shots", isDirectory: true)

    override func setUp() { continueAfterFailure = true }

    // MARK: - Evidence

    func save(_ name: String, _ data: Data) {
        try? FileManager.default.createDirectory(at: Self.shotsDir, withIntermediateDirectories: true)
        try? data.write(to: Self.shotsDir.appendingPathComponent(name))
    }

    func shot(_ name: String, _ app: XCUIApplication? = nil) {
        let s = (app ?? springboard).screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        save("\(name).png", s.pngRepresentation)
    }

    func dump(_ name: String, _ app: XCUIApplication? = nil) {
        let text = (app ?? springboard).debugDescription
        let a = XCTAttachment(string: text); a.name = name; a.lifetime = .keepAlways; add(a)
        save("\(name).txt", Data(text.utf8))
    }

    func note(_ name: String, _ text: String) {
        let a = XCTAttachment(string: text); a.name = name; a.lifetime = .keepAlways; add(a)
        save("\(name).txt", Data(text.utf8))
        print("[fixup3] \(name): \(text)")
    }

    // MARK: - The widget's copy, read from the App Group container (Simulator: the runner can read the host path)

    /// `…/Devices/<udid>/data/Containers/Shared/AppGroup/<uuid>/Widget/pinned-entries.json`, found from the runner's
    /// own home (`…/data/Containers/Data/Application/<uuid>`).
    func copyURL() -> URL? {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
        var containers = home
        while containers.lastPathComponent != "Containers", containers.path != "/" { containers.deleteLastPathComponent() }
        let groups = containers.appendingPathComponent("Shared/AppGroup", isDirectory: true)
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil)) ?? [] {
            let f = dir.appendingPathComponent("Widget/pinned-entries.json")
            if fm.fileExists(atPath: f.path) { return f }
        }
        return nil
    }

    struct Copy { var locked: Bool; var ids: [String]; var titles: [String]; var raw: String }

    /// Reads the copy about once a second until `done` holds or `timeout` passes; notes how long it took.
    @discardableResult
    func waitForCopy(_ label: String, timeout: TimeInterval, _ done: (Copy) -> Bool) -> Copy? {
        let start = Date()
        var last: Copy?
        while Date().timeIntervalSince(start) < timeout {
            if let url = copyURL(), let data = try? Data(contentsOf: url),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let entries = obj["entries"] as? [[String: Any]] ?? []
                let c = Copy(locked: obj["locked"] as? Bool ?? false, ids: entries.compactMap { $0["id"] as? String },
                             titles: entries.compactMap { $0["title"] as? String }, raw: String(decoding: data, as: UTF8.self))
                last = c
                if done(c) { break }
            }
            sleep(1)
        }
        note("wait-\(label)", String(format: "%@ after %.0f s", last.map(done) == true ? "reached" : "NOT reached",
                                       Date().timeIntervalSince(start)))
        return readCopy(label)
    }

    func readCopy(_ label: String) -> Copy? {
        guard let url = copyURL(), let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            note("copy-\(label)", "NO COPY FOUND (home \(ProcessInfo.processInfo.environment["HOME"] ?? "?"))")
            return nil
        }
        let entries = obj["entries"] as? [[String: Any]] ?? []
        let c = Copy(locked: obj["locked"] as? Bool ?? false,
                     ids: entries.compactMap { $0["id"] as? String },
                     titles: entries.compactMap { $0["title"] as? String },
                     raw: String(decoding: data, as: UTF8.self))
        note("copy-\(label)", "locked=\(c.locked) entries=\(c.ids.count) titles=\(c.titles) path=\(url.path)")
        save("copy-\(label).json", data)
        return c
    }

    // MARK: - SpringBoard

    func airpadWidgets() -> XCUIElementQuery {
        springboard.icons.matching(NSPredicate(format: "identifier == 'AirPad' AND value == 'Widget'"))
    }

    func addWidget(medium: Bool) {
        let sb = springboard
        var opened = false
        for attempt in 0..<3 where !opened {
            XCUIDevice.shared.press(.home); sleep(2)
            sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 1.5); sleep(1)
            if sb.buttons["Edit Home Screen"].exists { sb.buttons["Edit Home Screen"].tap(); sleep(1) }
            if sb.buttons["Edit"].waitForExistence(timeout: 5) { sb.buttons["Edit"].tap() }
            if sb.buttons["Add Widget"].waitForExistence(timeout: 8) { sb.buttons["Add Widget"].tap(); opened = true }
            else { dump("add-widget-missing-\(attempt)"); XCUIDevice.shared.press(.home); sleep(2) }
        }
        XCTAssertTrue(opened, "Edit → Add Widget")
        var cell = sb.cells["AirPad"]
        if !cell.waitForExistence(timeout: 8) {
            if sb.buttons["close"].exists { sb.buttons["close"].tap(); sleep(5) }
            if sb.buttons["Edit"].waitForExistence(timeout: 3) { sb.buttons["Edit"].tap() }
            if sb.buttons["Add Widget"].waitForExistence(timeout: 5) { sb.buttons["Add Widget"].tap() }
            let search = sb.searchFields["Search Widgets"]
            if search.waitForExistence(timeout: 5) { search.tap(); search.typeText("AirPad") }
            cell = sb.cells["AirPad"]
        }
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "AirPad in the widget gallery"); cell.tap(); sleep(1)
        if medium {
            let preview = sb.buttons.matching(NSPredicate(format: "label == 'AirPad, Pinned Entry'")).firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            preview.swipeLeft(); sleep(1)
        }
        let add = sb.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Add Widget'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap(); sleep(2)
        if sb.buttons["Done"].exists { sb.buttons["Done"].tap(); sleep(1) }
    }

    /// The AirPad widget on THIS Home Screen page whose width says small (≈ 170 pt) or medium (≈ 345 pt), read from one
    /// snapshot (element references bound by index go stale when the page changes).
    func widgetOnThisPage(small: Bool) -> XCUIElementSnapshot? {
        guard let root = try? springboard.snapshot() else { return nil }
        let screen = springboard.frame
        func all(_ s: XCUIElementSnapshot) -> [XCUIElementSnapshot] { [s] + s.children.flatMap(all) }
        return all(root).first { e in
            e.elementType == .icon && e.identifier == "AirPad" && (e.value as? String) == "Widget"
                && (e.frame.width < 250) == small && e.frame.width > 50
                && screen.contains(CGPoint(x: e.frame.midX, y: e.frame.midY))
        }
    }

    /// Looks on this page, then the pages beside it.
    func widget(small: Bool) -> XCUIElementSnapshot? {
        if let w = widgetOnThisPage(small: small) { return w }
        for step in 0..<6 {
            if step < 3 { springboard.swipeLeft() } else { springboard.swipeRight() }
            sleep(1)
            if let w = widgetOnThisPage(small: small) { return w }
        }
        dump("widget-not-found-\(small ? "small" : "medium")")
        return nil
    }

    func point(_ f: CGRect) -> XCUICoordinate {
        springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY))
    }

    /// The widget's own text, as VoiceOver reads it.
    func widgetText(small: Bool) -> String {
        guard let w = widget(small: small) else { return "<no widget>" }
        func labels(_ s: XCUIElementSnapshot) -> [String] { [s.label] + s.children.flatMap(labels) }
        return labels(w).filter { !$0.isEmpty }.joined(separator: " | ")
    }

    /// A Home Screen shot plus the widget's frame (points), for cropping the still.
    func shotWidget(_ name: String, small: Bool) {
        guard let w = widget(small: small) else { return }
        sleep(1)
        shot(name)
        let f = w.frame
        save("\(name)-frame.txt", Data(String(format: "%.0f %.0f %.0f %.0f", f.minX, f.minY, f.width, f.height).utf8))
    }

    func waitForWidget(small: Bool, containing text: String, timeout: TimeInterval = 25) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if widgetText(small: small).contains(text) { return true }
            sleep(1)
        }
        return false
    }

    /// Touch and hold → Edit Widget. Leaves the configuration card open.
    func openEditWidget(small: Bool) -> Bool {
        guard let w = widget(small: small) else { return false }
        point(w.frame).press(forDuration: 1.5)
        let edit = springboard.buttons["com.apple.springboardhome.application-shortcut-item.configure-widget"]
        guard edit.waitForExistence(timeout: 5) else { dump("edit-widget-missing"); return false }
        edit.tap(); sleep(2)
        return true
    }

    func closeEditWidget() {
        let card = springboard.otherElements["Pinned Entry, AirPad"]
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap(); sleep(2)
        if card.exists { XCUIDevice.shared.press(.home); sleep(2) }
        XCUIDevice.shared.press(.home); sleep(1)
    }

    /// Edit Widget's "Entry" row: the button on the same line as the "Entry" label (its label is the current value:
    /// "Choose", or the chosen entry's name).
    func entryRow() -> XCUIElement {
        let label = springboard.staticTexts.matching(NSPredicate(format: "label == 'Entry'")).firstMatch
        guard label.waitForExistence(timeout: 30) else { return springboard.buttons["Choose"] }
        let y = label.frame.midY
        let buttons = springboard.buttons.allElementsBoundByIndex
        return buttons.first { abs($0.frame.midY - y) < 12 && $0.frame.minX > label.frame.maxX } ?? springboard.buttons["Choose"]
    }

    /// What Edit Widget's Entry row shows as its value right now.
    func entryRowValue() -> String { entryRow().label }

    func pick(small: Bool, _ title: String) {
        XCTAssertTrue(openEditWidget(small: small))
        let row = entryRow()
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap(); sleep(2)
        let search = springboard.searchFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText(title); sleep(2)
        let hit = springboard.cells.containing(.staticText, identifier: title).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 5), "the picker's search finds \(title)"); hit.tap(); sleep(2)
        closeEditWidget()
    }

    // MARK: - App

    func launch(_ app: XCUIApplication, auth: String, delay: Int = 0) {
        app.terminate()
        app.launchArguments = ["-AppLockStubAuth", auth, "-AppLockStubAuthDelay", "\(delay)"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }

    /// AirPad's lock screen (its own window): the "AirPad is locked" words or anything carrying its identifiers.
    var lockScreen: (XCUIApplication) -> XCUIElement = {
        $0.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN {'appLock.screen', 'appLock.unlock'} OR label == 'AirPad is locked'")).firstMatch
    }

    /// Dashboard → Menu → Settings → Privacy → Require Face ID (the stub authenticator answers "Face ID").
    func setLock(_ app: XCUIApplication, on: Bool) {
        let back = app.buttons["Back"].firstMatch
        for _ in 0..<3 where !app.buttons["dashboard.menu"].firstMatch.exists && back.exists { back.tap(); sleep(2) }
        let menu = app.buttons["dashboard.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "the dashboard's menu"); menu.tap(); sleep(2)
        let settings = app.buttons["menu.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap(); sleep(2)
        let privacy = app.buttons.matching(NSPredicate(format: "label == 'Privacy'")).firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5)); privacy.tap(); sleep(2)
        let toggle = app.switches["settings.requireFaceID"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let isOn = (toggle.value as? String) == "1"
        if isOn != on {
            // The switch's knob (the row's trailing switch).
            let knob = toggle.switches.firstMatch
            (knob.exists ? knob : toggle).tap()
        }
        sleep(1)
        shot("lock-\(on ? "on" : "off")-settings", app)
        // Close Settings: back to the dashboard.
        if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap(); sleep(1) }
        app.swipeDown(velocity: .fast); sleep(2)
    }

    /// Dashboard → Menu → Settings → Privacy → Lock → `choice` ("After 5 minutes", …).
    func setLockAfter(_ app: XCUIApplication, _ choice: String) {
        let back = app.buttons["Back"].firstMatch
        for _ in 0..<3 where !app.buttons["dashboard.menu"].firstMatch.exists && back.exists { back.tap(); sleep(2) }
        let menu = app.buttons["dashboard.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap(); sleep(2)
        let settings = app.buttons["menu.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap(); sleep(2)
        let privacy = app.buttons.matching(NSPredicate(format: "label == 'Privacy'")).firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5)); privacy.tap(); sleep(2)
        let picker = app.buttons["settings.lockAfter"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap(); sleep(1)
        let option = app.buttons[choice].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5)); option.tap(); sleep(1)
        note("lock-after", (picker.value as? String) ?? picker.label)
        if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap(); sleep(1) }
        app.swipeDown(velocity: .fast); sleep(2)
    }

    func editorShowing(_ app: XCUIApplication, _ title: String, timeout: TimeInterval = 20) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", title, title))
            .firstMatch.waitForExistence(timeout: timeout)
            && app.textViews["noteEditor"].firstMatch.waitForExistence(timeout: timeout)
    }

    func tapWidget(small: Bool) {
        XCUIDevice.shared.press(.home); sleep(1)
        guard let w = widget(small: small) else { return XCTFail("no widget to tap") }
        point(w.frame).tap()
    }

    func setSwitch(small: Bool, on: Bool, still: String? = nil) {
        XCTAssertTrue(openEditWidget(small: small))
        let sw = springboard.switches["Show while AirPad is locked"]
        XCTAssertTrue(sw.waitForExistence(timeout: 30), "Edit Widget shows the switch")
        for _ in 0..<3 where ((sw.value as? String) == "1") != on {
            // The switch itself sits at the row's trailing end (a tap on the row's middle does nothing).
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap(); sleep(2)
        }
        XCTAssertEqual(sw.value as? String, on ? "1" : "0")
        if let still { shot(still) }
        closeEditWidget()
    }

    var look: String {
        (try? String(contentsOf: Self.shotsDir.deletingLastPathComponent().appendingPathComponent("look.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "light"
    }

    /// Simulator only, best effort: XCUIDevice's lock button (a private selector).
    func pressLock() -> Bool {
        let sel = NSSelectorFromString("pressLockButton")
        guard XCUIDevice.shared.responds(to: sel) else { return false }
        XCUIDevice.shared.perform(sel)
        return true
    }

    // MARK: - widget fix-up 3 — navigation and two-widget helpers

    /// What the app shows right now (direct queries; a whole-tree snapshot missed the deep editor): the lock window
    /// (screen / cover), the entry's editor, the landing (the Recents header) and the Dashboard hub (its menu button).
    /// Coarse (a few hundred ms per sample): the screen recording's frame check is the frame-accurate one.
    func appState(_ app: XCUIApplication) -> String {
        var parts: [String] = []
        let any = app.descendants(matching: .any)
        if any.matching(identifier: "appLock.screen").firstMatch.exists { parts.append("LOCK") }
        if any.matching(identifier: "appLock.cover").firstMatch.exists { parts.append("COVER") }
        if app.textViews["noteEditor"].firstMatch.exists { parts.append("ENTRY") }
        // Frames through `snapshot()`, which throws if the element just went away (reading `.frame` then fails the test).
        let recents = app.staticTexts.matching(NSPredicate(format: "label == 'Recents'")).firstMatch
        if recents.exists, let f = try? recents.snapshot().frame, f.minY > 0, f.minY < 160 { parts.append("RECENTS") }
        let menu = app.buttons["dashboard.menu"].firstMatch
        if menu.exists, let f = try? menu.snapshot().frame, !f.isEmpty, app.frame.contains(CGPoint(x: f.midX, y: f.midY)) {
            parts.append("HUB")
        }
        return parts.isEmpty ? "-" : parts.joined(separator: "+")
    }

    /// Polls `appState` for `seconds`; returns the run of distinct states with their times (s since start).
    func stateRun(_ app: XCUIApplication, seconds: TimeInterval, until done: ((String) -> Bool)? = nil) -> [(TimeInterval, String)] {
        let start = Date()
        var run: [(TimeInterval, String)] = []
        var settledAt: Date?
        while Date().timeIntervalSince(start) < seconds {
            let s = appState(app)
            if run.last?.1 != s { run.append((Date().timeIntervalSince(start), s)) }
            if let done, done(s) { settledAt = settledAt ?? Date() } else { settledAt = nil }
            if let t = settledAt, Date().timeIntervalSince(t) > 2 { break }   // stable for 2 s
        }
        return run
    }

    func describe(_ run: [(TimeInterval, String)]) -> String {
        run.map { String(format: "%.2f %@", $0.0, $0.1) }.joined(separator: " → ")
    }

    /// A landing frame was on screen with the lock window gone and before the entry: any state that shows Recents or
    /// the hub with neither the lock window nor the entry. Judged from the first lock screen / cover on: at a cold launch
    /// the app's views are in the accessibility tree before the lock window is (the screen recording shows the launch
    /// screen there, not Recents).
    func landingFlash(_ run: [(TimeInterval, String)]) -> Bool {
        let fromLock = run.firstIndex { $0.1.contains("LOCK") || $0.1.contains("COVER") }
        return run[(fromLock ?? 0)...].contains { s in
            let p = Set(s.1.split(separator: "+").map(String.init))
            return !p.contains("ENTRY") && !p.contains("LOCK") && !p.contains("COVER")
                && (p.contains("RECENTS") || p.contains("HUB"))
        }
    }

    /// The editor's frame minX right after a tap, polled as fast as XCUITest allows for `seconds`: the largest value
    /// seen (a push slides the new screen in from the right, so a slide shows minX > 1).
    func maxEditorMinX(_ app: XCUIApplication, seconds: TimeInterval) -> (maxMinX: CGFloat, samples: Int) {
        let start = Date()
        var m: CGFloat = -1, n = 0
        let ed = app.textViews["noteEditor"].firstMatch
        while Date().timeIntervalSince(start) < seconds {
            if ed.exists { m = max(m, ed.frame.minX); n += 1 }
            usleep(30_000)
        }
        return (m, n)
    }

    /// A widget tap's moment, for the screen recording (`navframes.py` reads `build/fixup3/<run>/shots/events.txt`).
    func markTap(_ label: String) {
        let line = String(format: "%@ %.3f\n", label, Date().timeIntervalSince1970)
        let url = Self.shotsDir.appendingPathComponent("events.txt")
        try? FileManager.default.createDirectory(at: Self.shotsDir, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    /// Taps the widget and marks the moment.
    func tapWidgetMarked(small: Bool, _ label: String) {
        XCUIDevice.shared.press(.home); sleep(1)
        guard let w = widget(small: small) else { return XCTFail("no widget to tap") }
        let p = point(w.frame)
        markTap(label)
        p.tap()
    }

    /// The landing (Recents) as a reference still for the recording's frame check: Back from the entry until the
    /// Recents header shows, then a screenshot.
    func refLanding(_ app: XCUIApplication) {
        _ = backsToLanding(app)
        if appState(app).contains("RECENTS") {
            let s = app.screenshot()
            save("ref-landing.png", s.pngRepresentation)
        }
    }

    /// Taps Back while the entry's editor is on screen; returns how many Backs it took and where it ended.
    func backsToLanding(_ app: XCUIApplication, max: Int = 12) -> (backs: Int, landed: String) {
        var backs = 0
        let ed = app.textViews["noteEditor"].firstMatch
        while backs < max, ed.waitForExistence(timeout: 2) {
            let back = app.buttons["Back"].firstMatch
            if back.exists && back.isHittable { back.tap() }
            else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.09)).tap() }
            backs += 1
            sleep(2)
        }
        return (backs, appState(app))
    }

    // MARK: - widget fix-up 3 · item 1 · each widget decides for itself (design page §6: M1–M4, F1–F11)

    /// One widget's tile, as a word: SHOWN (the entry's text), NOT-YET ("Open AirPad to show this entry"), LOCKED
    /// (the hidden tile), HELD (fix-up 2's "Another widget keeps this entry hidden"), MISSING ("Entry not found").
    func tile(small: Bool) -> String {
        let t = widgetText(small: small)
        if t.contains("Another widget") { return "HELD" }
        if t.contains("Come and See") { return "SHOWN" }
        if t.contains("show this entry") { return "NOT-YET" }
        if t.contains("read your entries") { return "LOCKED" }
        if t.contains("Entry not found") || t.contains("made private") { return "MISSING" }
        return "?(\(t.prefix(60)))"
    }

    /// Both tiles every ~2 s for `seconds`: the trace, and whether "Another widget" ever showed.
    @discardableResult
    func pollTiles(_ label: String, seconds: TimeInterval, expectA: String? = nil, expectB: String? = nil) -> [String] {
        let start = Date()
        var trace: [String] = [], held = false, aBad: [String] = [], bBad: [String] = []
        repeat {
            let a = tile(small: false), b = tile(small: true)
            let t = Date().timeIntervalSince(start)
            trace.append(String(format: "%.0f A=%@ B=%@", t, a, b))
            if a == "HELD" || b == "HELD" { held = true }
            if let e = expectA, a != e { aBad.append(String(format: "%.0f:%@", t, a)) }
            if let e = expectB, b != e { bBad.append(String(format: "%.0f:%@", t, b)) }
            sleep(2)
        } while Date().timeIntervalSince(start) < seconds
        note("tiles-\(label)", trace.joined(separator: " | "))
        XCTAssertFalse(held, "\(label): \"Another widget keeps this entry hidden\" never appears")
        XCTAssertTrue(aBad.isEmpty, "\(label): A should stay \(expectA ?? "") — saw \(aBad)")
        XCTAssertTrue(bBad.isEmpty, "\(label): B should stay \(expectB ?? "") — saw \(bBad)")
        return trace
    }

    func launchWith(_ app: XCUIApplication, auth: String, extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["-AppLockStubAuth", auth, "-AppLockStubAuthDelay", "0", "-PrivateStubAuth", "success"] + extra
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }

    /// Touch and hold → Remove Widget → Remove.
    func removeWidget(small: Bool) {
        guard let w = widget(small: small) else { return XCTFail("no widget to remove") }
        point(w.frame).press(forDuration: 1.5)
        let remove = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Remove Widget' OR identifier CONTAINS[c] 'remove-widget'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "Remove Widget in the menu"); remove.tap(); sleep(1)
        let confirm = springboard.alerts.buttons["Remove"].firstMatch
        if confirm.waitForExistence(timeout: 5) { confirm.tap() } else {
            let any = springboard.buttons.matching(NSPredicate(format: "label == 'Remove'")).firstMatch
            if any.waitForExistence(timeout: 3) { any.tap() }
        }
        sleep(2)
        XCUIDevice.shared.press(.home); sleep(1)
    }

    /// A Home Screen shot of each widget's own page (they can sit on different pages), with its frame, for the stills.
    func shotBoth(_ name: String) {
        shotWidget("\(name)-medium", small: false)
        shotWidget("\(name)-small", small: true)
    }

    func copyIDs(_ label: String) -> [String] { readCopy(label)?.ids ?? ["<no copy>"] }

    func testTwoWidgetsEachDecideForThemselves() {
        let look = self.look
        let app = XCUIApplication()
        launchWith(app, auth: "success")
        sleep(20)   // the Sample Library seeds; the copy is written

        // Setup, lock off: A (medium) and B (small), both on Sid's list, both switched to show.
        addWidget(medium: true)
        addWidget(medium: false)
        pick(small: false, Self.sidsList)
        pick(small: true, Self.sidsList)
        setSwitch(small: false, on: true)
        setSwitch(small: true, on: true)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See"))
        XCTAssertTrue(waitForWidget(small: true, containing: "Come and See"))

        // F10 · the lock turned on from M1 with the lock off: both tiles locked at once (the empty locked copy), then
        // both shown after AirPad reads the widgets (turning the lock on needs Face ID, so AirPad is unlocked).
        app.activate(); sleep(2)
        setLock(app, on: true)
        let f10a = readCopy("F10-lock-on-at-once")
        XCTAssertEqual(f10a?.locked, true)
        let f10 = waitForCopy("F10-after-read", timeout: 15) { $0.ids == [Self.sidsListID] }
        XCTAssertEqual(f10?.ids, [Self.sidsListID], "F10/M1: copy = that entry")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See"), "M1: A shows")
        XCTAssertTrue(waitForWidget(small: true, containing: "Come and See"), "M1: B shows")
        note("M1-tiles", "A=\(tile(small: false)) B=\(tile(small: true))")
        shotBoth("fixup3-\(look)-M1-both-shown")

        // F5 · flip A to hidden: A locked at once; B still shows, at 0 s and +45 s. → M3 (A hidden, B show).
        setSwitch(small: false, on: false)
        pollTiles("F5-flip-A-hidden", seconds: 45, expectA: "LOCKED", expectB: "SHOWN")
        launchWith(app, auth: "success"); sleep(6)
        XCTAssertEqual(copyIDs("M3-after-visit"), [Self.sidsListID], "M3: copy = that entry")
        XCUIDevice.shared.press(.home); sleep(2)
        note("M3-tiles", "A=\(tile(small: false)) B=\(tile(small: true))")
        XCTAssertEqual(tile(small: false), "LOCKED"); XCTAssertEqual(tile(small: true), "SHOWN")
        shotBoth("fixup3-\(look)-M3-medium-hidden-small-shown")

        // F11 · the families swapped: flip A (medium) back to show (it shows on its first redraw: the copy holds the
        // entry), then B (small) to hidden: B locked at once, A still shows at 0 s and +45 s. → M2.
        setSwitch(small: false, on: true)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See", timeout: 10), "F4 (swapped): shows at once")
        setSwitch(small: true, on: false)
        pollTiles("F11-flip-B-hidden", seconds: 45, expectA: "SHOWN", expectB: "LOCKED")
        launchWith(app, auth: "success"); sleep(6)
        XCTAssertEqual(copyIDs("M2-after-visit"), [Self.sidsListID], "M2: copy = that entry")
        XCUIDevice.shared.press(.home); sleep(2)
        note("M2-tiles", "A=\(tile(small: false)) B=\(tile(small: true))")
        shotBoth("fixup3-\(look)-M2-medium-shown-small-hidden")

        // F6 · flip A to hidden too (both hidden), then open AirPad and stay locked (Face ID fails): both tiles locked
        // at once; the copy empties at AirPad's activation, before Face ID. (iOS lists a just-flipped widget's old and
        // new value for ~30 s; an activation inside that may keep the entry until the next one: recorded, then
        // re-checked after the half minute.)
        setSwitch(small: false, on: false)
        let flipped = Date()
        pollTiles("F6-both-hidden", seconds: 4, expectA: "LOCKED", expectB: "LOCKED")
        launchWith(app, auth: "fail")
        XCTAssertTrue(lockScreen(app).waitForExistence(timeout: 10), "AirPad locked")
        sleep(6)
        let f6 = copyIDs("F6-activation-locked")
        note("F6-first-activation", String(format: "%.0f s after the flip: copy %@", Date().timeIntervalSince(flipped), f6.description))
        if !f6.isEmpty {
            XCUIDevice.shared.press(.home); sleep(UInt32(max(0, 40 - Date().timeIntervalSince(flipped))))
            app.activate(); sleep(6)
        }
        XCTAssertEqual(copyIDs("F6-M4-locked-visit"), [], "F6/M4: copy empty, before Face ID")
        XCUIDevice.shared.press(.home); sleep(2)
        note("M4-tiles", "A=\(tile(small: false)) B=\(tile(small: true))")
        XCTAssertEqual(tile(small: false), "LOCKED"); XCTAssertEqual(tile(small: true), "LOCKED")
        shotBoth("fixup3-\(look)-M4-both-hidden")

        // F1 · from M4, flip A to show, AirPad not opened: A "Open AirPad to show this entry" at once and at +45 s; B
        // locked; the copy empty; "Another widget" never.
        setSwitch(small: false, on: true)
        pollTiles("F1-flip-A-show", seconds: 45, expectA: "NOT-YET", expectB: "LOCKED")
        XCTAssertEqual(copyIDs("F1-copy"), [])
        shotBoth("fixup3-\(look)-F1-not-yet-shown")

        // F2 · open AirPad, Face ID fails: nothing added.
        launchWith(app, auth: "fail")
        XCTAssertTrue(lockScreen(app).waitForExistence(timeout: 10))
        sleep(8)
        XCTAssertEqual(copyIDs("F2-face-id-failed"), [], "F2: nothing added without Face ID")

        // F3 · Face ID passes: A shows within one write (timed); B stays locked at 0 s and +45 s.
        let f3Start = Date()
        launchWith(app, auth: "success")
        let f3 = waitForCopy("F3-face-id-passed", timeout: 20) { $0.ids == [Self.sidsListID] }
        note("F3-time-to-copy", String(format: "%.1f s from launch (polled ~1 s)", Date().timeIntervalSince(f3Start)))
        XCTAssertEqual(f3?.ids, [Self.sidsListID])
        XCUIDevice.shared.press(.home); sleep(1)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See", timeout: 10), "F3: A shows")
        pollTiles("F3-B-stays-locked", seconds: 45, expectA: "SHOWN", expectB: "LOCKED")

        // F4 · flip B to show, AirPad not opened: B shows on its first redraw (the copy holds the entry); A unchanged.
        setSwitch(small: true, on: true)
        pollTiles("F4-flip-B-show", seconds: 6, expectA: "SHOWN", expectB: "SHOWN")

        // F7 · hidden while AirPad is away, back inside its grace: the hidden widget never shows (its own switch).
        launchWith(app, auth: "success"); sleep(3)
        setLockAfter(app, "After 5 minutes")
        XCUIDevice.shared.press(.home); sleep(1)
        let leftAt = Date()
        setSwitch(small: true, on: false)
        XCTAssertEqual(tile(small: true), "LOCKED", "F7: B hides at once")
        app.activate()
        XCTAssertLessThan(Date().timeIntervalSince(leftAt), 280)
        XCTAssertFalse(lockScreen(app).waitForExistence(timeout: 2), "AirPad still unlocked (inside its grace)")
        var present = 0
        for _ in 0..<40 {   // 10 s, every 0.25 s
            if let url = copyURL(), let data = try? Data(contentsOf: url),
               String(decoding: data, as: UTF8.self).contains(Self.sidsListID) { present += 1 }
            usleep(250_000)
        }
        note("F7-copy-reads", "entry in the copy in \(present) of 40 reads (A is still set to show, so it stays)")
        XCUIDevice.shared.press(.home); sleep(2)
        pollTiles("F7-after-return", seconds: 6, expectA: "SHOWN", expectB: "LOCKED")

        // F9 · M2 with the entry made private in AirPad: the copy empty; A keeps the locked tile ("Open AirPad to show
        // this entry": with the lock on the copy holds only shown entries, so a private one can't be told apart from
        // one not yet shown, and the tile never says which). Then made not private.
        tapWidget(small: false)
        XCTAssertTrue(editorShowing(app, Self.sidsList))
        let menu = app.buttons["entryMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap(); sleep(1)
        let priv = app.buttons["entryMenu.private"].firstMatch
        XCTAssertTrue(priv.waitForExistence(timeout: 5)); priv.tap(); sleep(3)
        let f9 = waitForCopy("F9-private", timeout: 10) { $0.ids.isEmpty }
        XCTAssertEqual(f9?.ids, [], "F9: a private entry is never in the copy")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "show this entry", timeout: 10), "F9: A draws no entry text")
        XCTAssertFalse(widgetText(small: false).contains("Come and See"))
        note("F9-tiles", "A=\(tile(small: false)) B=\(tile(small: true))")
        shotBoth("fixup3-\(look)-F9-private")
        app.activate(); sleep(2)
        let reveal = app.buttons["Show private"].firstMatch
        if reveal.waitForExistence(timeout: 5) { reveal.tap(); sleep(2) }
        if menu.waitForExistence(timeout: 5) { menu.tap(); sleep(1) }
        if priv.waitForExistence(timeout: 5) { priv.tap(); sleep(3) }
        let f9b = waitForCopy("F9-not-private-again", timeout: 10) { $0.ids == [Self.sidsListID] }
        note("F9-restored", "copy \(f9b?.ids ?? [])")

        // F8 · M1, remove B; then remove A and open AirPad: A unchanged; then the copy empty (a removed widget
        // leaves iOS's list).
        XCUIDevice.shared.press(.home); sleep(1)
        setSwitch(small: true, on: true)
        XCTAssertTrue(waitForWidget(small: true, containing: "Come and See", timeout: 15))
        removeWidget(small: true)
        XCTAssertNil(widget(small: true), "B removed")   // (a count of this page's icons misses A after the page reflows)
        launchWith(app, auth: "success"); sleep(6)
        XCTAssertEqual(copyIDs("F8-B-removed"), [Self.sidsListID])
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertEqual(tile(small: false), "SHOWN", "F8: A unchanged")
        removeWidget(small: false)
        let removedAt = Date()
        launchWith(app, auth: "success"); sleep(6)
        var f8 = copyIDs("F8-all-removed")
        if !f8.isEmpty {   // a removed widget still listed: wait out the half minute once, then look again
            note("F8-first-read", String(format: "%.0f s after removing A: copy %@", Date().timeIntervalSince(removedAt), f8.description))
            XCUIDevice.shared.press(.home); sleep(UInt32(max(0, 40 - Date().timeIntervalSince(removedAt))))
            app.activate(); sleep(6)
            f8 = copyIDs("F8-all-removed-later")
        }
        XCTAssertEqual(f8, [], "F8: no widget left, copy empty")
    }

    // MARK: - widget fix-up 3 · item 2 · a widget tap arrives on its entry (run on 7b609010 as the reproduction)

    func testWidgetTapNavigation() {
        let app = XCUIApplication()
        launch(app, auth: "success", delay: 0)
        sleep(20)   // the Sample Library seeds; the copy is written
        addWidget(medium: true)
        pick(small: false, Self.sidsList)
        XCTAssertTrue(waitForWidget(small: false, containing: Self.sidsList))
        XCUIDevice.shared.press(.home); sleep(2)
        save("ref-home.png", springboard.screenshot().pngRepresentation)   // the recording's Home reference
        app.activate(); sleep(3)
        let start = appState(app)
        note("N0-landing", start)
        if start.contains("RECENTS") { save("ref-landing.png", app.screenshot().pngRepresentation) }

        // N1 · lock off, warm: four taps, then Back.
        for i in 1...4 {
            tapWidgetMarked(small: false, "warm-off-\(i)")
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            XCTAssertTrue(editorShowing(app, Self.sidsList))
            sleep(2)
        }
        let b1 = backsToLanding(app)
        note("N1-warm-off-4-taps", "\(b1.backs) Back(s) to leave the entry; then on \(b1.landed)")
        XCTAssertEqual(b1.backs, 1, "after any number of taps the landing is one Back away")
        XCTAssertTrue(b1.landed.contains("RECENTS"), "Back lands on Recents")

        // N1b · a tap while the entry is on screen changes nothing.
        tapWidgetMarked(small: false, "warm-off-5")
        XCTAssertTrue(editorShowing(app, Self.sidsList)); sleep(2)
        let before = app.debugDescription.components(separatedBy: "\n").count
        tapWidgetMarked(small: false, "warm-off-6-onscreen")
        XCTAssertTrue(editorShowing(app, Self.sidsList)); sleep(2)
        let after = app.debugDescription.components(separatedBy: "\n").count
        let b1b = backsToLanding(app)
        note("N1b-tap-with-entry-on-screen", "tree lines \(before) → \(after); \(b1b.backs) Back(s); then on \(b1b.landed)")
        XCTAssertEqual(b1b.backs, 1, "a tap with the entry on screen adds nothing")

        // N2 · lock off, cold.
        app.terminate(); sleep(2)
        tapWidgetMarked(small: false, "cold-off")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let r2 = stateRun(app, seconds: 15) { $0 == "ENTRY" }
        note("N2-cold-off-run", describe(r2))
        let b2 = backsToLanding(app)
        note("N2-cold-off-backs", "\(b2.backs) Back(s); then on \(b2.landed)")
        XCTAssertEqual(b2.backs, 1); XCTAssertTrue(b2.landed.contains("RECENTS"))

        // N3 · lock on, cold, the Face ID answer held 3 s (the entry must be in place when the lock lifts).
        app.activate(); sleep(2)
        setLock(app, on: true)
        launch(app, auth: "success", delay: 3)
        sleep(6)
        app.terminate(); sleep(2)
        tapWidgetMarked(small: false, "cold-on-slowfaceid")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let r3 = stateRun(app, seconds: 20) { $0 == "ENTRY" }
        note("N3-cold-on-slow-run", describe(r3) + " · landing shown: \(landingFlash(r3))")
        XCTAssertFalse(landingFlash(r3), "no landing between the lock and the entry")
        let b3 = backsToLanding(app)
        note("N3-cold-on-slow-backs", "\(b3.backs) Back(s); then on \(b3.landed)")
        XCTAssertEqual(b3.backs, 1)

        // N3b · lock on, cold, Face ID answering at once (it may pass before the library is in memory).
        launch(app, auth: "success", delay: 0)
        sleep(6)
        app.terminate(); sleep(2)
        tapWidgetMarked(small: false, "cold-on-fastfaceid")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let r3b = stateRun(app, seconds: 20) { $0 == "ENTRY" }
        note("N3b-cold-on-fast-run", describe(r3b) + " · landing shown: \(landingFlash(r3b))")
        XCTAssertFalse(landingFlash(r3b), "no landing between the cover and the entry")
        let b3b = backsToLanding(app)
        note("N3b-cold-on-fast-backs", "\(b3b.backs) Back(s); then on \(b3b.landed)")
        XCTAssertEqual(b3b.backs, 1)

        // N4 · lock on, warm inside the 1-minute grace: three taps, then Back.
        for i in 1...3 {
            tapWidgetMarked(small: false, "warm-on-grace-\(i)")
            let r4 = stateRun(app, seconds: 12) { $0 == "ENTRY" }
            note("N4-warm-on-grace-\(i)-run", describe(r4) + " · landing shown: \(landingFlash(r4))")
            XCTAssertFalse(landingFlash(r4), "no landing between the cover and the entry")
            sleep(1)
        }
        let b4 = backsToLanding(app)
        note("N4-warm-on-grace-backs", "\(b4.backs) Back(s) after 3 taps; then on \(b4.landed)")
        XCTAssertEqual(b4.backs, 1)

        // N5 · lock on, warm past the grace: AirPad's lock screen, then the entry.
        XCUIDevice.shared.press(.home)
        sleep(65)
        tapWidgetMarked(small: false, "warm-on-pastgrace")
        let r5 = stateRun(app, seconds: 15) { $0 == "ENTRY" }
        note("N5-warm-on-past-grace-run", describe(r5) + " · landing shown: \(landingFlash(r5))")
        XCTAssertFalse(landingFlash(r5))
        let b5 = backsToLanding(app)
        note("N5-warm-on-past-grace-backs", "\(b5.backs) Back(s); then on \(b5.landed)")
        XCTAssertEqual(b5.backs, 1)
    }

    // MARK: - widget fix-up 3 · review row: a widget tap on the Map and on List (needs "Nav probe A", staged by the
    // runner through the share inbox: a scratch entry with a link to Sid's list)

    func noteShows(_ app: XCUIApplication, _ marker: String, timeout: TimeInterval = 15) -> Bool {
        let ed = app.textViews["noteEditor"].firstMatch
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ed.exists, ((ed.value as? String) ?? "").contains(marker) { return true }
            usleep(300_000)
        }
        return false
    }

    /// The canvas chrome's view switcher is on screen (the Map or List root, not a detail and not Recents).
    func onCanvasRoot(_ app: XCUIApplication) -> Bool {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'View:'")).firstMatch.waitForExistence(timeout: 5)
            && !app.textViews["noteEditor"].firstMatch.exists
    }

    func testWidgetTapOnMapAndList() {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["-OpenMap"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        sleep(8)
        addWidget(medium: true)
        pick(small: false, "Nav probe A")
        XCTAssertTrue(waitForWidget(small: false, containing: "Nav probe A"))
        XCUIDevice.shared.press(.home); sleep(2)
        save("ref-home.png", springboard.screenshot().pngRepresentation)
        app.activate(); sleep(3)
        if app.buttons["Got it"].exists { app.buttons["Got it"].tap(); sleep(1) }   // a first-run callout, if any
        save("ref-map.png", app.screenshot().pngRepresentation)
        note("R0-start", onCanvasRoot(app) ? "Map root" : "NOT on the canvas root")

        // R1 · Map: two taps, then one Back to the Map.
        for i in 1...2 {
            tapWidgetMarked(small: false, "map-\(i)")
            XCTAssertTrue(noteShows(app, "NAVPROBE-A"), "map tap \(i) → Nav probe A")
            sleep(2)
        }
        let b1 = backsToLanding(app)
        let r1 = onCanvasRoot(app)
        note("R1-map-backs", "\(b1.backs) Back(s); then on the Map root: \(r1)")
        XCTAssertEqual(b1.backs, 1); XCTAssertTrue(r1)

        // R2 (observation) · on the Map, tapping A's Related row did not push it (seen on the recording, 11-29); the
        // Related-on-top step runs in List below.
        // R3 · List: switch the view, two taps, one Back to the List.
        let sw = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'View:'")).firstMatch
        XCTAssertTrue(sw.waitForExistence(timeout: 5)); sw.tap(); sleep(1)
        let listItem = app.buttons.matching(NSPredicate(format: "label == 'List'")).firstMatch
        if !listItem.waitForExistence(timeout: 4) { sw.tap(); sleep(1) }   // a first-run callout can take the first tap
        XCTAssertTrue(listItem.waitForExistence(timeout: 5), "List in the view switcher"); listItem.tap(); sleep(3)
        note("R3-view", sw.label)
        save("ref-list.png", app.screenshot().pngRepresentation)
        for i in 1...2 {
            tapWidgetMarked(small: false, "list-\(i)")
            XCTAssertTrue(noteShows(app, "NAVPROBE-A"), "list tap \(i) → Nav probe A")
            sleep(2)
        }
        // R4 · List, Related on top: A open, its Related "Sid's list" pushed, then A's widget → arrives on A, 1 Back.
        tapWidgetMarked(small: false, "list-3")
        XCTAssertTrue(noteShows(app, "NAVPROBE-A"))
        let rows = app.staticTexts.matching(NSPredicate(format: "label == %@", Self.sidsList)).allElementsBoundByIndex
        let screen = app.frame
        let row = rows.last { $0.exists && !$0.frame.isEmpty && screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        XCTAssertNotNil(row, "the Related row to Sid's list is on screen")
        if let f = row?.frame { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap() }
        let pushed = noteShows(app, "The things she said")
        // 11-29: under XCUITest the Related row's tap didn't push on the Map or in List (not established whether that
        // is the harness or the app); then the step can't show anything, so it is recorded, not asserted.
        note("R4-pushed", pushed ? "Sid's list pushed on top of A" : "NOT pushed: the Related-on-top step is not exercised")
        if pushed {
            sleep(2)
            tapWidgetMarked(small: false, "list-4-related-on-top")
            let arrived = noteShows(app, "NAVPROBE-A")
            note("R4-related-on-top", arrived ? "arrived on A" : "did NOT arrive on A")
            XCTAssertTrue(arrived, "a Related entry on top doesn't swallow A's tap")
            sleep(2)
        }
        let b3 = backsToLanding(app)
        note("R3-list-backs", "\(b3.backs) Back(s); then on the List root: \(onCanvasRoot(app)) (\(sw.label))")
        XCTAssertEqual(b3.backs, 1)
    }

    // MARK: - widget fix-up 3 · two-way check, update leg (the lead, 11-28): typed text saved on leaving, entry pinned

    /// On the branch build: pin Sid's list to a widget, open it from the widget, type at the start of its note, go Home
    /// straight away (no Back: the save-on-leave path), and confirm the widget's copy shows the edit. The library is
    /// then opened by 34e90827 (`twoway-final.sh`), which must show the entry intact with the edit.
    func testTwoWayEditAndPin() {
        let app = XCUIApplication()
        launchWith(app, auth: "off")
        sleep(20)   // the Sample Library seeds
        addWidget(medium: true)
        pick(small: false, Self.sidsList)
        XCTAssertTrue(waitForWidget(small: false, containing: Self.sidsList))
        tapWidget(small: false)
        XCTAssertTrue(editorShowing(app, Self.sidsList))
        let ed = app.textViews["noteEditor"].firstMatch
        ed.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.04)).tap()
        if !app.keyboards.element.waitForExistence(timeout: 6) { ed.tap() }
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 6), "the note is focused")
        sleep(1)
        ed.typeKey(.upArrow, modifierFlags: .command)
        ed.typeText("TWOWAYEDIT ")
        sleep(1)
        XCUIDevice.shared.press(.home)   // no Back: the typed text must be saved as AirPad leaves the foreground
        XCTAssertTrue(waitForWidget(small: false, containing: "TWOWAYEDIT"), "the edit reached the pinned widget")
        let c = readCopy("twoway-edit")
        XCTAssertTrue(c?.raw.contains("TWOWAYEDIT") ?? false)
        shotWidget("twoway-edit-pinned", small: false)
        sleep(3)
    }

    // MARK: - widget fix-up 3 · A · the reproduction on 7b609010 (design page §1, hypothesis 1; nav report e/f)

    func testFixup3Repro() {
        let app = XCUIApplication()
        launch(app, auth: "success", delay: 0)
        sleep(20)   // the Sample Library seeds; the copy is written

        // N1 · lock off, one medium widget on Sid's list; warm taps, then count the Backs.
        addWidget(medium: true)
        pick(small: false, Self.sidsList)
        XCTAssertTrue(waitForWidget(small: false, containing: Self.sidsList))
        app.activate(); sleep(3)
        note("N1-before", appState(app))
        var minXs: [String] = []
        for i in 1...4 {
            tapWidget(small: false)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            let mx = maxEditorMinX(app, seconds: 1.2)
            minXs.append(String(format: "tap %d: max minX %.0f (%d samples)", i, mx.maxMinX, mx.samples))
            XCTAssertTrue(editorShowing(app, Self.sidsList))
            sleep(1)
        }
        note("N1-warm-slide", minXs.joined(separator: "; "))
        let b1 = backsToLanding(app)
        note("N1-warm-4-taps-backs", "\(b1.backs) Backs to leave the entry; ended on \(b1.landed)")

        // N1b · a tap while the entry is already on screen.
        tapWidget(small: false); XCTAssertTrue(editorShowing(app, Self.sidsList)); sleep(1)
        tapWidget(small: false); XCTAssertTrue(editorShowing(app, Self.sidsList)); sleep(1)
        let b1b = backsToLanding(app)
        note("N1b-on-screen-tap-backs", "\(b1b.backs) Backs after a tap with the entry on screen; ended on \(b1b.landed)")

        // N2 · cold, lock off: one tap, the run of screens, then the Backs.
        app.terminate(); sleep(2)
        tapWidget(small: false)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let r2 = stateRun(app, seconds: 15) { $0.contains("ENTRY") }
        note("N2-cold-lock-off-run", describe(r2))
        let b2 = backsToLanding(app)
        note("N2-cold-lock-off-backs", "\(b2.backs) Backs; ended on \(b2.landed)")

        // N3 · lock on, cold, Face ID answer held 3 s: the run of screens.
        app.activate(); sleep(2)
        setLock(app, on: true)
        launch(app, auth: "success", delay: 3)   // keeps the 3 s stub for the widget's own launch
        sleep(6)
        app.terminate(); sleep(2)
        tapWidget(small: false)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let r3 = stateRun(app, seconds: 20) { $0 == "ENTRY" }
        note("N3-cold-lock-on-run", describe(r3) + " · landing flash: \(landingFlash(r3))")
        let b3 = backsToLanding(app)
        note("N3-cold-lock-on-backs", "\(b3.backs) Backs; ended on \(b3.landed)")

        // N4 · lock on, warm, inside the 1-minute grace: the run of screens and the slide.
        app.activate(); sleep(2)
        XCUIDevice.shared.press(.home); sleep(3)
        tapWidget(small: false)
        let r4 = stateRun(app, seconds: 12) { $0 == "ENTRY" }
        note("N4-warm-grace-lock-on-run", describe(r4) + " · landing flash: \(landingFlash(r4))")
        let b4 = backsToLanding(app)
        note("N4-warm-grace-lock-on-backs", "\(b4.backs) Backs; ended on \(b4.landed)")

        // H1 · design §1 hypothesis 1: A (medium) set to show and shown; B (small) added on the same entry, hidden
        // 1 min, then flipped to show. Poll both tiles every 2 s for 45 s.
        launch(app, auth: "success", delay: 0)
        sleep(3)
        XCUIDevice.shared.press(.home); sleep(1)
        setSwitch(small: false, on: true)
        app.activate()
        let c1 = waitForCopy("H1-A-shown", timeout: 60) { $0.ids == [Self.sidsListID] }
        note("H1-A-copy", "\(c1?.ids ?? [])")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See"), "A shows the entry")
        note("H1-A-tile", widgetText(small: false))
        addWidget(medium: false)
        pick(small: true, Self.sidsList)
        note("H1-B-added-tile", widgetText(small: true))
        sleep(60)
        note("H1-B-after-60s-hidden", widgetText(small: true))
        let flippedAt = Date()
        setSwitch(small: true, on: true)
        var heldAt: TimeInterval?
        var trace: [String] = []
        while Date().timeIntervalSince(flippedAt) < 45 {
            let b = widgetText(small: true), a = widgetText(small: false)
            let t = Date().timeIntervalSince(flippedAt)
            trace.append(String(format: "%.0f B=%@ A=%@", t, b.contains("Another widget") ? "HELD" : b.contains("Come and See") ? "SHOWN" : b.contains("Open AirPad to show") ? "NOT-YET" : b.contains("AirPad is locked") ? "LOCKED" : "?",
                                a.contains("Another widget") ? "HELD" : a.contains("Come and See") ? "SHOWN" : a.contains("AirPad is locked") ? "LOCKED" : "?"))
            if heldAt == nil, b.contains("Another widget") { heldAt = t }
            sleep(2)
        }
        note("H1-flip-B-trace", trace.joined(separator: " | "))
        note("H1-B-held-back-after", heldAt.map { String(format: "%.0f s after the flip (counted from Edit Widget closing)", $0) } ?? "never within 45 s")
        shotWidget("repro-H1-after-flip-B", small: true)
        // Open AirPad for under 10 s, then Home.
        app.activate(); sleep(6)
        XCUIDevice.shared.press(.home); sleep(3)
        note("H1-after-short-open", "A: \(widgetText(small: false)) || B: \(widgetText(small: true))")
        _ = readCopy("H1-after-short-open")
        sleep(120)
        note("H1-after-2-min", "A: \(widgetText(small: false)) || B: \(widgetText(small: true))")
        _ = readCopy("H1-after-2-min")
        shot("repro-H1-after-2-min")
    }

    // MARK: - The proof

    func testShowWhileLockedFlow() {
        let look = self.look
        let app = XCUIApplication()
        launch(app, auth: "success", delay: 3)
        sleep(20)   // the Sample Library seeds; the copy is written

        // 0 · lock off: two widgets, two entries; the switch is in Edit Widget and does nothing yet.
        addWidget(medium: false)
        addWidget(medium: true)
        pick(small: true, Self.nineShots)
        pick(small: false, Self.sidsList)
        XCTAssertTrue(waitForWidget(small: false, containing: Self.sidsList))
        XCTAssertTrue(waitForWidget(small: true, containing: Self.nineShots))
        let open0 = readCopy("0-lock-off")
        XCTAssertEqual(open0?.locked, false)
        XCTAssertGreaterThan(open0?.ids.count ?? 0, 100)
        XCTAssertTrue(openEditWidget(small: false))
        XCTAssertTrue(springboard.switches["Show while AirPad is locked"].waitForExistence(timeout: 30))
        shot("fixup2-\(look)-edit-widget-switch-off")
        dump("0-edit-widget")
        closeEditWidget()

        // 1 · Require Face ID on, in AirPad: the copy is emptied at once; no widget is set to show, so it stays empty.
        app.activate(); sleep(2)
        setLock(app, on: true)
        let c1 = readCopy("1-lock-on-at-once")
        XCTAssertEqual(c1?.locked, true); XCTAssertEqual(c1?.ids, [])
        sleep(6)
        let c1b = readCopy("1-lock-on-6s")
        XCTAssertEqual(c1b?.locked, true); XCTAssertEqual(c1b?.ids, [], "both widgets hidden: nothing in the copy")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "AirPad is locked"))
        XCTAssertTrue(waitForWidget(small: true, containing: "AirPad is locked"))
        note("1-medium-label", widgetText(small: false))
        XCTAssertFalse(widgetText(small: false).contains(Self.sidsList), "the hidden tile carries no title")
        shotWidget("fixup2-\(look)-hidden", small: false)

        // 2 · the hidden tile, tapped (cold: AirPad not running) → AirPad's lock screen → "Face ID" → that entry.
        app.terminate(); sleep(2)
        tapWidget(small: false)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let lockUp = lockScreen(app).waitForExistence(timeout: 3)
        note("2-cold-lock-screen-up", "\(lockUp)")
        XCTAssertTrue(lockUp, "the lock screen is up before Face ID passes")
        shot("2-cold-lock-screen", app)
        XCTAssertTrue(editorShowing(app, Self.sidsList, timeout: 25), "cold tap → Face ID → the pinned entry")
        XCTAssertFalse(app.buttons["dashboard.menu"].firstMatch.isHittable, "not the dashboard")
        shot("2-cold-entry", app)

        // 2b · warm: AirPad in the background past its 1-minute lock.
        XCUIDevice.shared.press(.home)
        sleep(65)
        tapWidget(small: false)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let lockUpWarm = lockScreen(app).waitForExistence(timeout: 3)
        note("2b-warm-lock-screen-up", "\(lockUpWarm)")
        XCTAssertTrue(lockUpWarm)
        XCTAssertTrue(editorShowing(app, Self.sidsList, timeout: 25), "warm tap → Face ID → the pinned entry")
        shot("2b-warm-entry", app)

        // 3 · the switch flipped on while AirPad is locked (lock screen up, Face ID never passes): nothing is added.
        launch(app, auth: "fail")
        XCTAssertTrue(lockScreen(app).waitForExistence(timeout: 10), "locked, Face ID failed")
        sleep(5)
        XCUIDevice.shared.press(.home); sleep(1)
        setSwitch(small: false, on: true, still: "fixup2-\(look)-edit-widget-switch-on")
        XCTAssertTrue(waitForWidget(small: false, containing: "Open AirPad to show this entry"))
        note("3-medium-label", widgetText(small: false))
        shotWidget("fixup2-\(look)-not-yet-shown", small: false)
        app.activate()
        XCTAssertTrue(lockScreen(app).waitForExistence(timeout: 10), "still locked")
        sleep(8)   // AirPad re-reads the widgets' choices on becoming active
        let c3 = readCopy("3-flipped-while-locked")
        XCTAssertEqual(c3?.locked, true); XCTAssertEqual(c3?.ids, [], "nothing added without Face ID")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "Open AirPad to show this entry"))

        // 4 · Face ID passes → the entry is added, and only it.
        launch(app, auth: "success")
        // widget fix-up 3: any "show" counts, so the entry is added on the first read after Face ID.
        let c4 = waitForCopy("4-shown", timeout: 50) { $0.ids == [Self.sidsListID] }
        XCTAssertEqual(c4?.locked, true)
        XCTAssertEqual(c4?.ids, [Self.sidsListID], "the copy holds only the entry of the widget set to show")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "Come and See"), "readable at a glance")
        XCTAssertTrue(waitForWidget(small: true, containing: "AirPad is locked"), "the other widget stays hidden")
        note("4-medium-label", widgetText(small: false))
        note("4-small-label", widgetText(small: true))
        shotWidget("fixup2-\(look)-shown-while-locked", small: false)

        // 5 · freshness: an edit in AirPad reaches the shown widget.
        tapWidget(small: false)
        XCTAssertTrue(editorShowing(app, Self.sidsList), "tap on the shown widget opens the entry")
        let ed = app.textViews["noteEditor"].firstMatch
        ed.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.04)).tap()
        if !app.keyboards.element.waitForExistence(timeout: 6) { ed.tap() }
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 6))
        sleep(1)
        ed.typeKey(.upArrow, modifierFlags: .command)
        ed.typeText("Kestrel ")
        sleep(1)
        let left = Date()
        XCUIDevice.shared.press(.home)
        let fresh = waitForWidget(small: false, containing: "Kestrel")
        note("5-freshness", String(format: "%@ after %.1f s (polled ~1 s)", fresh ? "shown" : "NOT shown", Date().timeIntervalSince(left)))
        XCTAssertTrue(fresh, "the edit reaches the widget shown while locked")
        let c5 = readCopy("5-after-edit")
        XCTAssertEqual(c5?.ids, [Self.sidsListID])
        XCTAssertTrue(c5?.raw.contains("Kestrel") ?? false)
        shot("5-widget-after-edit")

        // 6 · the picker while locked lists only entries in the locked copy.
        XCTAssertTrue(openEditWidget(small: true))
        shot("fixup2-\(look)-edit-widget-hidden-entry-card")
        // Finding (recorded, not asserted): the card's Entry row shows the name the system stored when the entry was
        // picked (lock off), whatever the copy holds now.
        note("6-card-entry-value-small", entryRowValue())
        let row = entryRow()
        XCTAssertTrue(row.waitForExistence(timeout: 30)); row.tap(); sleep(3)
        dump("6-picker-locked")
        shot("fixup2-\(look)-picker-locked")
        let cells = springboard.cells
        let offered = (0..<cells.count).map { i -> String in
            let c = cells.element(boundBy: i)
            return ([c.label] + c.staticTexts.allElementsBoundByIndex.map(\.label)).filter { !$0.isEmpty }.joined(separator: " ")
        }.filter { !$0.isEmpty }
        note("6-picker-offered", offered.joined(separator: " | "))
        let notAllowed = Set(open0?.titles ?? []).subtracting([Self.sidsList])
        // Exact names (the Sample Library has entries titled "Sid", a substring of "Sid's list").
        let leaked = offered.filter { notAllowed.contains($0) }
        XCTAssertEqual(leaked, [], "no title that isn't allowed")
        XCTAssertEqual(offered, [Self.sidsList], "only the shown entry is offered")
        closeEditWidget()

        // 7 · the Simulator's own lock, tried once (does privacySensitive redact here?).
        XCUIDevice.shared.press(.home); sleep(1)
        _ = widget(small: false)
        let locked = pressLock()
        note("7-sim-lock-pressed", "\(locked)")
        sleep(3)
        shot("7-sim-locked")
        XCUIDevice.shared.press(.home); sleep(2)    // wake: the Lock Screen
        shot("7-sim-lock-screen")
        dump("7-sim-lock-screen")
        XCUIDevice.shared.press(.home); sleep(1)    // no passcode: Home unlocks
        shot("7-sim-unlocking")
        sleep(2)
        shot("7-sim-unlocked")

        // 8 · the switch back to hidden, flipped while AirPad is in the background, then back to AirPad inside its
        // 1-minute grace (still unlocked): the tile hides at once (its own switch); widget fix-up 3: the copy is emptied
        // by AirPad when it comes back (the extension no longer writes), and the entry never comes back
        // (review fix 1: a stale read must not re-add it).
        app.activate()
        for _ in 0..<15 where lockScreen(app).exists { sleep(1) }   // past the 1-minute lock: the stub's Face ID passes
        sleep(2)
        // XCUITest's idle waits make Home → Edit Widget → back take ~2 minutes here, so the grace period is set to
        // 5 minutes for this row: AirPad must come back still unlocked for the stale read to matter.
        setLockAfter(app, "After 5 minutes")
        XCUIDevice.shared.press(.home)
        let leftAt = Date()
        sleep(1)
        setSwitch(small: false, on: false)
        XCTAssertTrue(waitForWidget(small: false, containing: "AirPad is locked"))
        XCTAssertFalse(widgetText(small: false).contains("Come and See"))
        let c8 = readCopy("8-hidden-again-before-airpad-runs")
        note("8-before-airpad", "copy holds \(c8?.ids ?? []) until AirPad next becomes active (fix-up 3: one writer)")
        app.activate()
        let away = Date().timeIntervalSince(leftAt)
        note("8-back-in-airpad-after", String(format: "%.0f s away (lock after 5 minutes)", away))
        XCTAssertLessThan(away, 280, "back inside the 5-minute grace")
        XCTAssertFalse(lockScreen(app).waitForExistence(timeout: 2), "AirPad is still unlocked")
        var seen: [String] = []
        for _ in 0..<40 {   // 10 s, every 0.25 s
            if let url = copyURL(), let data = try? Data(contentsOf: url),
               String(decoding: data, as: UTF8.self).contains(Self.sidsListID) { seen.append("present") }
            usleep(250_000)
        }
        note("8-entry-reappeared", seen.isEmpty ? "never (40 reads over 10 s)" : "\(seen.count) of 40 reads")
        XCTAssertTrue(seen.isEmpty, "the hidden entry never comes back into the copy")
        let c8b = readCopy("8-hidden-again-after-airpad-active")
        XCTAssertEqual(c8b?.ids, [], "emptied")

        // 9 · lock off: unchanged — every entry in the copy, both widgets show their entries.
        setLock(app, on: false)
        sleep(3)
        let c9 = readCopy("9-lock-off")
        XCTAssertEqual(c9?.locked, false)
        XCTAssertEqual(c9?.ids.count, open0?.ids.count)
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(waitForWidget(small: false, containing: "Kestrel"))
        XCTAssertTrue(waitForWidget(small: true, containing: Self.nineShots))
        shot("9-lock-off-widgets")
    }
}
