import XCTest

/// Librarian rebuild step 4 — the plan card and the hand's sheet on the real screen, with Claude answering through the
/// local stand-in (`scripts/cloud/standin.py` on 127.0.0.1:8790; no real key exists here) over the Sample Library.
/// "Always show me the card": the card shows before anything is sent; See the list names the entries; Cancel leaves
/// "Not sent" and sends nothing; Send sends and the answer carries its exact cost line. Then Settings › Models ›
/// "Cost and the card": the two values, the cost line, today's spend, Review what's private.
final class PlanCardUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = [], hand: String = "always") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-OpenMap", "-GauntletUI", "YES", "-LibrarianDetent", "full",
                               "-DebugAnthropicBaseURL", "http://127.0.0.1:8790", "-DebugAnthropicKey", "sk-ant-standin-ok",
                               "-airpadLibrarianRoute", "claude", "-claudeModelPick", "claude-sonnet-5-5",
                               "-cloudConsent.v2.anthropic", "YES", "-claudeHandMode", hand] + extra
        app.launch()
        return app
    }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }
    private func note(_ s: String) { let a = XCTAttachment(string: s); a.lifetime = .keepAlways; add(a); print("[PlanCardUI] \(s)") }
    private func ask(_ app: XCUIApplication, _ q: String) {
        let pred = NSPredicate(format: "placeholderValue BEGINSWITH 'Ask' OR label BEGINSWITH 'Ask'")
        var field = app.textFields.matching(pred).firstMatch
        if !field.waitForExistence(timeout: 30) { field = app.textViews.matching(pred).firstMatch }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Ask field missing")
        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); field.tap() }
        field.typeText(q)
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5)); send.tap()
    }
    private func dismissKeyboard(_ app: XCUIApplication) {
        if app.keyboards.element.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap(); Thread.sleep(forTimeInterval: 1) }
    }

    func testCardCancelThenSend() throws {
        let app = launch()
        // 1. The card, before anything is sent.
        ask(app, "What have I written about lately?")
        let card = app.descendants(matching: .any)["plan.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 90), "the plan card shows (Always show me the card)")
        dismissKeyboard(app)
        let headline = app.staticTexts["plan.headline"].label
        note("card: \(headline)")
        XCTAssertTrue(headline.contains("about"), "the headline carries the estimate: \(headline)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Nothing has been sent yet'")).firstMatch.exists)
        if app.buttons["plan.list"].exists {
            app.buttons["plan.list"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["plan.listItems"].waitForExistence(timeout: 5), "See the list opens the list")
        }
        shot(app, "1-card")
        // 2. Cancel: "Not sent", no answer, no cost line.
        app.buttons["plan.cancel"].tap()
        let stopped = app.descendants(matching: .any).matching(identifier: "chat.stopped").firstMatch
        XCTAssertTrue(stopped.waitForExistence(timeout: 10), "the cancelled turn shows its line")
        XCTAssertEqual(stopped.label, "Not sent")
        XCTAssertFalse(app.descendants(matching: .any)["cloud.cost"].exists, "nothing was sent, so no cost line")
        shot(app, "2-not-sent")
        // 3. Again, then Send: the answer arrives with its exact cost line.
        ask(app, "What have I written about lately?")
        XCTAssertTrue(card.waitForExistence(timeout: 90), "the card shows again")
        app.buttons["plan.send"].tap()
        let cost = app.descendants(matching: .any)["cloud.cost"]
        XCTAssertTrue(cost.waitForExistence(timeout: 90), "the answer arrives with its cost line")
        note("cost line: \(cost.label)")
        XCTAssertFalse(card.exists, "the card is gone once sent")
        shot(app, "3-sent")
    }

    /// Control: two asks with no card (the default hand, small turns) — the second must read the library too.
    func testTwoAsksNoCard() throws {
        let app = launch(hand: "aboveLine")
        ask(app, "What have I written about lately?")
        let cost = app.descendants(matching: .any).matching(identifier: "cloud.cost")
        XCTAssertTrue(cost.firstMatch.waitForExistence(timeout: 90))
        ask(app, "What have I written about lately?")
        let deadline = Date().addingTimeInterval(90)
        while cost.count < 2 && Date() < deadline { Thread.sleep(forTimeInterval: 1) }
        XCTAssertEqual(cost.count, 2, "both answers arrived")
        dismissKeyboard(app)
        shot(app, "control-two-asks")
    }

    func testHandSheetFromSettings() throws {
        let app = launch(["-OpenMenu"])
        let settings = app.buttons["menu.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.2)
        settings.tap()
        let models = app.buttons["settingsRow.Models"]
        XCTAssertTrue(models.waitForExistence(timeout: 10)); models.tap()
        let hand = app.buttons["settings.claudeHand"]
        if !hand.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(hand.waitForExistence(timeout: 10), "Settings › Models › Cost and the card"); hand.tap()
        let above = app.buttons["hand.mode.aboveLine"], always = app.buttons["hand.mode.always"]
        XCTAssertTrue(above.waitForExistence(timeout: 10) && always.exists)
        XCTAssertTrue(always.isSelected, "the launch set Always")
        above.tap()
        XCTAssertTrue(above.isSelected && !always.isSelected, "one tap switches to Only above my cost line")
        XCTAssertTrue(app.staticTexts["5¢ a question"].exists, "the line starts at 5¢")
        XCTAssertTrue(app.staticTexts["hand.today"].exists)
        XCTAssertTrue(app.buttons["hand.privateReview"].exists, "Review what's private")
        shot(app, "hand-sheet")
        app.buttons["hand.privateReview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["privacyAudit.list"].waitForExistence(timeout: 20), "the audit list opens from the hand's sheet")
        shot(app, "hand-audit")
    }
}
