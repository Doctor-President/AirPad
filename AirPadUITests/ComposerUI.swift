import XCTest

/// Librarian rebuild step 6 — the composer on the real screen (Sample Library; Claude through the local stand-in on
/// 127.0.0.1:8790, no real key). At rest one row (the plus, the Ask field with its hint, the mic); tapping Ask opens the
/// second row (the plus, the pill, the model, the hand with a cloud model); one Done above the keyboard, also with an
/// entry open underneath (T 12-20: two were drawn over each other); a question sends and its answer arrives.
final class ComposerUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-GauntletUI", "YES", "-LibrarianDetent", "full",
                               extra.contains("-OpenEntryTitled") ? "-NoMap" : "-OpenMap",
                               "-DebugAnthropicBaseURL", "http://127.0.0.1:8795", "-DebugAnthropicKey", "sk-ant-standin-ok",
                               "-airpadLibrarianRoute", "claude", "-claudeModelPick", "claude-sonnet-5-5",
                               "-cloudConsent.v2.anthropic", "YES", "-claudeHandMode", "aboveLine"] + extra
        app.launch()
        return app
    }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }
    private func note(_ s: String) { let a = XCTAttachment(string: s); a.lifetime = .keepAlways; add(a); print("[ComposerUI] \(s)") }
    private func askField(_ app: XCUIApplication) -> XCUIElement {
        let field = app.descendants(matching: .any).matching(identifier: "librarian.askField").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 60), "Ask field missing")
        return field
    }
    /// The hint is the field's placeholder text (a child label).
    private func hint(_ app: XCUIApplication) -> String {
        askField(app).placeholderValue ?? ""
    }
    /// Every Done-like control above the keyboard (the Librarian's band says "Dismiss keyboard"; a system keyboard toolbar
    /// says "Done"), hittable ones only.
    private func doneButtons(_ app: XCUIApplication) -> [String] {
        let pred = NSPredicate(format: "label == 'Done' OR label == 'Dismiss keyboard'")
        return app.buttons.matching(pred).allElementsBoundByIndex.filter { $0.isHittable }.map { "\($0.label)@\(Int($0.frame.midY))" }
    }

    func testRestFocusSend() throws {
        let app = launch()
        let field = askField(app)
        Thread.sleep(forTimeInterval: 2)
        let plus = app.buttons["composer.plus"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "the plus is in the row at rest")
        let hint = self.hint(app)
        note("rest: hint \"\(hint)\" · pill \(app.buttons["librarian.scopeToggle"].exists) · hand \(app.buttons["composer.hand"].exists)")
        XCTAssertFalse(app.buttons["librarian.scopeToggle"].isHittable, "the pill waits for the second row")
        XCTAssertFalse(app.buttons["composer.hand"].exists, "the hand waits for the second row")
        XCTAssertTrue(["Ask anything", "Ask your library"].contains(hint) || hint.hasPrefix("Ask about"), "the hint names what's read: \(hint)")
        shot(app, "1-rest")

        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); field.tap() }
        XCTAssertTrue(app.buttons["librarian.scopeToggle"].waitForExistence(timeout: 5), "the second row: the pill")
        XCTAssertTrue(app.buttons["composer.hand"].exists, "the second row: the hand (a cloud model)")
        XCTAssertTrue(app.buttons["composer.plus"].exists, "the plus moved up with the second row")
        let dones = doneButtons(app)
        note("focused: done controls \(dones)")
        XCTAssertEqual(dones.count, 1, "one Done above the keyboard: \(dones)")
        shot(app, "2-focused")

        // The plus lists what Claude can take.
        app.buttons["composer.plus"].tap()
        let fileItem = app.buttons["composer.plus.file"]
        XCTAssertTrue(fileItem.waitForExistence(timeout: 5), "A file")
        XCTAssertTrue(app.buttons["composer.plus.entry"].exists, "An entry from your library")
        note("plus: photos \(app.buttons["composer.plus.photos"].exists) · camera \(app.buttons["composer.plus.camera"].exists)")
        shot(app, "3-plus")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()   // closes the menu
        Thread.sleep(forTimeInterval: 1)

        // The hand opens its sheet.
        if !app.buttons["composer.hand"].isHittable { askField(app).tap() }
        app.buttons["composer.hand"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'cost line'")).firstMatch.waitForExistence(timeout: 5)
                      || app.descendants(matching: .any)["settings.claudeHand"].exists, "the hand's sheet")
        shot(app, "4-hand")
        app.buttons["Done"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)

        // Send.
        let f2 = askField(app)
        f2.tap()
        f2.typeText("What is the capital of France?")
        app.buttons["Send"].tap()
        let cost = app.descendants(matching: .any)["cloud.cost"]
        XCTAssertTrue(cost.waitForExistence(timeout: 90), "the answer arrives")
        shot(app, "5-answered")
    }

    /// T 12-20: two Done buttons over each other in the Ask field. With an entry open under the panel (its own keyboard
    /// toolbar), the Ask field must still show one.
    func testOneDoneOverAnEntry() throws {
        let app = launch(["-OpenEntryTitled", "The Kuleshov Effect"])
        Thread.sleep(forTimeInterval: 6)
        let field = askField(app)
        shot(app, "entry-before")
        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); field.tap() }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.buttons["librarian.scopeToggle"].exists, "the Ask field has the keyboard (its second row is open)")
        let dones = doneButtons(app)
        note("entry open, Ask focused: done controls \(dones)")
        shot(app, "entry-ask-focused")
        XCTAssertEqual(dones.count, 1, "one Done above the keyboard: \(dones)")
    }
}

/// Fix-up 2 (A10, T's check 12-23: "the sheet for the file picker shoots into frame and then just as quickly ducks out")
/// — the plus's pickers stay up with the keyboard up and with it down. Five runs each; a run passes only if the picker
/// comes up and never goes away again in 6 s (polled continuously: a once-a-second sample read a looping picker as
/// "stays" in the audit). Unfixed code: file + keyboard up 0 of 5. Env PICKER_RUNS overrides the count.
final class Fixup2PickersUI: XCTestCase {
    override func setUp() { continueAfterFailure = true }
    private var runs: Int { Int(ProcessInfo.processInfo.environment["PICKER_RUNS"] ?? "") ?? 5 }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-GauntletUI", "YES", "-LibrarianDetent", "full", "-OpenMap",
                               "-airpadLibrarianRoute", "onDevice", "-com.airpad.callouts.librarian.model", "YES"] + extra
        app.launch()
        return app
    }
    private func note(_ s: String) { let a = XCTAttachment(string: s); a.lifetime = .keepAlways; add(a); print("[Fixup2PickersUI] \(s)") }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }
    private func askField(_ app: XCUIApplication) -> XCUIElement {
        let f = app.descendants(matching: .any).matching(identifier: "librarian.askField").firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 90), "Ask field missing")
        return f
    }
    /// The document browser, the photo picker or the camera is up.
    private func pickerUp(_ app: XCUIApplication) -> Bool {
        let p = NSPredicate(format: "label == 'Cancel' OR label == 'Close' OR label == 'Browse' OR label == 'Recents' OR label == 'Photos' OR label == 'Collections' OR label == 'Take Picture'")
        return app.buttons.matching(p).firstMatch.exists || app.navigationBars.matching(p).firstMatch.exists
    }
    private func closePicker(_ app: XCUIApplication) {
        for l in ["Cancel", "Close"] where app.buttons[l].exists { app.buttons[l].firstMatch.tap(); break }
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func pickerRuns(item: String, keyboardUp: Bool) {
        let app = launch()
        let field = askField(app)
        Thread.sleep(forTimeInterval: 4)
        var stayed = 0, offered = 0
        for run in 1...runs {
            if keyboardUp {
                if !app.keyboards.element.exists { field.tap() }
                if !app.keyboards.element.waitForExistence(timeout: 4) { Thread.sleep(forTimeInterval: 1); field.tap() }
                _ = app.keyboards.element.waitForExistence(timeout: 3)
            } else if app.keyboards.element.exists {
                app.buttons.matching(NSPredicate(format: "label == 'Dismiss keyboard' OR label == 'Done'")).firstMatch.tap()
                Thread.sleep(forTimeInterval: 1.5)
            }
            let kb = app.keyboards.element.exists
            let plus = app.buttons["composer.plus"].firstMatch
            XCTAssertTrue(plus.waitForExistence(timeout: 5))
            plus.tap()
            let it = app.buttons[item]
            guard it.waitForExistence(timeout: 5) else {
                note("\(item): not in the menu on this device (photos and camera need a model that can see, camera a camera)")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap(); return
            }
            offered += 1
            it.tap()
            let t0 = Date()
            var firstUp: Double?, dropped = 0, wasUp = false
            while Date().timeIntervalSince(t0) < 6 {
                let up = pickerUp(app)
                if up, firstUp == nil { firstUp = Date().timeIntervalSince(t0) }
                if wasUp, !up { dropped += 1 }
                wasUp = up
            }
            let ok = wasUp && dropped == 0
            if ok { stayed += 1 }
            note("\(item) keyboard \(keyboardUp ? "up" : "down") (at the tap: \(kb ? "up" : "down")) run \(run): \(ok ? "stayed" : "went away") · first up \(firstUp.map { String(format: "%.1f s", $0) } ?? "never") · dropped \(dropped)×")
            if run == 1 { shot(app, "\(item)-keyboard-\(keyboardUp ? "up" : "down")-6s") }
            if wasUp { closePicker(app) } else { Thread.sleep(forTimeInterval: 1) }
        }
        note("RESULT \(item) keyboard \(keyboardUp ? "up" : "down"): stayed \(stayed)/\(offered)")
        XCTAssertEqual(stayed, offered, "\(item) keyboard \(keyboardUp ? "up" : "down"): the picker stayed \(stayed) of \(offered)")
    }

    func testFileKeyboardUp() { pickerRuns(item: "composer.plus.file", keyboardUp: true) }
    func testFileKeyboardDown() { pickerRuns(item: "composer.plus.file", keyboardUp: false) }
    func testPhotosKeyboardUp() { pickerRuns(item: "composer.plus.photos", keyboardUp: true) }
    func testPhotosKeyboardDown() { pickerRuns(item: "composer.plus.photos", keyboardUp: false) }
    func testCameraKeyboardUp() { pickerRuns(item: "composer.plus.camera", keyboardUp: true) }
    func testCameraKeyboardDown() { pickerRuns(item: "composer.plus.camera", keyboardUp: false) }
}
