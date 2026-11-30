import XCTest

/// Sweep 2c · 2.12 — typed note text survives AirPad leaving the foreground, proven with real events on an iPhone
/// Simulator with a FRESH install (the default library seeds the Sample Library on first launch; nothing of a real
/// library). Ported from ws-1.0-widget (widget fix-up 1, `TypedTextLeavesForegroundUI`, read with git show; that branch
/// untouched) with its name and rows; on ws-mac there is no `airpad://entry/` link and no Pinned Entry widget, so the
/// entry opens with `-OpenEntryTitled` and the widget row (3) is not ported.
/// Run each test alone, after `simctl uninstall` (a fresh install). Launch environment `S2C_ARGS` (space-separated)
/// adds launch arguments: the positive control is `-SyncNoDraftsForControl -NoLeaveSaveForControl` (main's behaviour:
/// test 1 must FAIL), and `-SyncNoDraftsForControl` alone shows the leave-save itself (no draft recovery).
///   1. type → Home → end the app → relaunch → the words are there, once;
///   2. type → Home → return → still editing (keyboard up, caret where it was, undo intact), nothing duplicated.
final class TypedTextLeavesForegroundUI: XCTestCase {

    /// A Sample Library note with a plain one-word title ("palimpsest": one text item). The widget branch used "Sid's
    /// list" through its entry link; through `-OpenEntryTitled` under XCUITest that title (its apostrophe) never opened.
    static let entryTitle = "palimpsest"

    override func setUp() { continueAfterFailure = false }

    /// Simulator only: also written next to the work tree (`build/cc-b/shots212/`, gitignored).
    static let shotsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("build/cc-b/shots212", isDirectory: true)
    static var extra: [String] {
        (ProcessInfo.processInfo.environment["S2C_ARGS"] ?? "").split(separator: " ").map(String.init)
    }
    static var tag: String { extra.isEmpty ? "plain" : extra.map { $0.replacingOccurrences(of: "-", with: "") }.joined(separator: "+") }

    func shot(_ name: String, _ app: XCUIApplication) {
        let shot = app.screenshot()
        let s = XCTAttachment(screenshot: shot)
        s.name = name; s.lifetime = .keepAlways; add(s)
        try? FileManager.default.createDirectory(at: Self.shotsDir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: Self.shotsDir.appendingPathComponent("\(Self.tag)-\(name).png"))
    }

    func note(_ name: String, _ text: String) {
        let a = XCTAttachment(string: text)
        a.name = name; a.lifetime = .keepAlways; add(a)
        try? FileManager.default.createDirectory(at: Self.shotsDir, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: Self.shotsDir.appendingPathComponent("\(Self.tag)-\(name).txt"))
    }

    func editor(_ app: XCUIApplication) -> XCUIElement { app.textViews["noteEditor"].firstMatch }

    func editorText(_ app: XCUIApplication) -> String { (editor(app).value as? String) ?? "" }

    func occurrences(_ word: String, in s: String) -> Int { s.components(separatedBy: word).count - 1 }

    /// Launch on the entry (`-OpenEntryTitled`); a first launch seeds the Sample Library, which can outlast the
    /// harness's 10 s wait for the title: then once more.
    func launchOnEntry(_ app: XCUIApplication) {
        // The entry's first-run callout is marked seen: it sits over the note's first line. (Only that one: with every
        // callout marked seen, a fresh install lands on an empty Recents without the Sample Library.)
        let callouts = ["-com.airpad.callouts.entry.intro", "YES"]
        app.launchArguments = ["-OpenEntryTitled", Self.entryTitle] + callouts + Self.extra
        for attempt in 0..<3 {
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
            if editor(app).waitForExistence(timeout: attempt == 0 ? 40 : 25) { break }
            XCTAssertLessThan(attempt, 2, "the entry's note is on screen")
            shot("launch-attempt-\(attempt)", app)
            note("launch-attempt-\(attempt)-tree", app.debugDescription)
            app.terminate(); sleep(2)
        }
        sleep(1)
    }

    /// Tap the note's first line, put the caret at the very start, type `word` + a space. The keyboard stays up.
    func typeAtStart(_ app: XCUIApplication, _ word: String, settle: Bool = true) {
        let ed = editor(app)
        ed.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.04)).tap()
        if !app.keyboards.element.waitForExistence(timeout: 6) { ed.tap() }
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 6), "the note is focused")
        sleep(1)
        ed.typeKey(.upArrow, modifierFlags: .command)
        ed.typeText(word + " ")
        if settle { sleep(1) }
    }

    // MARK: - 1 · type → Home → end the app → relaunch

    func testTypedTextSurvivesEndingTheApp() {
        let app = XCUIApplication()
        launchOnEntry(app)
        XCTAssertEqual(occurrences("Kestrel", in: editorText(app)), 0, "a fresh install")
        typeAtStart(app, "Kestrel")
        XCTAssertEqual(occurrences("Kestrel", in: editorText(app)), 1)
        shot("1-typed", app)
        XCUIDevice.shared.press(.home)       // still editing: nothing ends the edit
        sleep(2)
        app.terminate()                      // iOS ends AirPad in the background
        sleep(2)
        launchOnEntry(app)
        shot("1-relaunched", app)
        let text = editorText(app)
        note("1-after-relaunch", "Kestrel occurrences: \(occurrences("Kestrel", in: text))")
        XCTAssertEqual(occurrences("Kestrel", in: text), 1, "the typed words survive AirPad being ended in the background")
    }

    // MARK: - 1b · the same, quickly: Home and the end straight after the last key, inside the 1.75 s typing pause
    // (ws-mac's pause also saves: with 1 s + Home + 2 s before the end, test 1 can't tell the leave-save from it).

    func testTypedTextSurvivesEndingTheAppQuickly() {
        let app = XCUIApplication()
        launchOnEntry(app)
        XCTAssertEqual(occurrences("Kestrel", in: editorText(app)), 0, "a fresh install")
        typeAtStart(app, "Kestrel", settle: false)
        let typed = Date()
        XCUIDevice.shared.press(.home)
        app.terminate()
        let gap = Date().timeIntervalSince(typed)
        sleep(2)
        launchOnEntry(app)
        shot("1b-relaunched", app)
        let text = editorText(app)
        note("1b-after-relaunch", String(format: "last key → ended: %.2f s · Kestrel occurrences: %d", gap, occurrences("Kestrel", in: text)))
        XCTAssertEqual(occurrences("Kestrel", in: text), 1, "the typed words survive AirPad being ended right after Home")
    }

    // MARK: - 2 · type → Home → return → still editing

    func testReturnKeepsTheEdit() {
        let app = XCUIApplication()
        launchOnEntry(app)
        let before = editorText(app)
        typeAtStart(app, "Kestrel")
        shot("2-typed", app)
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(1)
        shot("2-returned", app)
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 3), "the keyboard is still up: the edit didn't end")
        XCTAssertEqual(occurrences("Kestrel", in: editorText(app)), 1, "nothing duplicated")
        // The caret is where it was: the next keystrokes land right after the word typed before Home.
        editor(app).typeText("Owl ")
        sleep(1)
        XCTAssertTrue(editorText(app).hasPrefix("Kestrel Owl "), "the caret stayed after the typed word")
        // Undo is intact: ⌘Z takes back the typing after the return, then the typing from before Home.
        var undos = 0
        while editorText(app).contains("Kestrel"), undos < 4 {
            editor(app).typeKey("z", modifierFlags: .command); sleep(1); undos += 1
        }
        note("2-undo", "undos to the text before Kestrel: \(undos); back to the original: \(editorText(app) == before)")
        XCTAssertFalse(editorText(app).contains("Kestrel"), "undo reaches the typing from before Home")
        XCTAssertEqual(editorText(app), before, "undo restores the note exactly")
        shot("2-undone", app)
        // Nothing duplicated across two leaves and the store: type both words again, go Home (saved again), end the
        // app, relaunch: one copy of each word.
        typeAtStart(app, "Kestrel Owl")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.terminate()
        sleep(2)
        launchOnEntry(app)
        let after = editorText(app)
        note("2-reopened", "Kestrel \(occurrences("Kestrel", in: after)) · Owl \(occurrences("Owl", in: after))")
        XCTAssertEqual(occurrences("Kestrel", in: after), 1)
        XCTAssertEqual(occurrences("Owl", in: after), 1)
        shot("2-reopened", app)
    }
}
