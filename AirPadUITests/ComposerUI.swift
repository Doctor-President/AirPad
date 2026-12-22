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
