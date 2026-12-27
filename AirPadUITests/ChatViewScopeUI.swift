import XCTest

/// live-27 (4b) — the Chat view had the Librarian's General / Library toggle (no "Private" pill), and both surfaces
/// routed the same way: General → the general-knowledge line under a factual answer (no web key, Apple Intelligence
/// stubbed); Library → the read receipt.
/// Part H — the Chat view is gone; every chat is the Librarian panel's. This checks the panel's chat routes both ways
/// from its one toggle (and the toggle keeps the setting). Synthetic questions, isolated library.
final class ChatViewScopeUI: XCTestCase {
    private func field(_ app: XCUIApplication, _ placeholder: String) -> XCUIElement {
        let pred = NSPredicate(format: "placeholderValue == %@ OR label == %@", placeholder, placeholder)
        let tf = app.textFields.matching(pred).firstMatch
        if tf.waitForExistence(timeout: 20) { return tf }
        return app.textViews.matching(pred).firstMatch
    }
    private func send(_ app: XCUIApplication, _ f: XCUIElement, _ q: String) {
        f.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); f.tap() }
        f.typeText(q)
        let s = app.buttons["Send"].firstMatch; XCTAssertTrue(s.waitForExistence(timeout: 5)); s.tap()
    }
    /// The toggle rides the composer's second row, which opens while the Ask field has focus (Librarian step 6).
    private func scopeToggle(_ app: XCUIApplication, _ f: XCUIElement) -> XCUIElement {
        let t = app.buttons["librarian.scopeToggle"]
        if !t.waitForExistence(timeout: 2), f.exists { f.tap(); _ = t.waitForExistence(timeout: 5) }
        return t
    }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testChatViewHasTheLibrarianScopeToggleAndRoutesTheSame() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestLibrary", "-UITestLibraryFresh", "-ResetLibrarianRoute", "YES", "-ClearHostPairing", "YES",
                               "-StubAnswerModels", "apple", "-OpenMap", "-GauntletUI", "YES", "-EmbedCPUOnly",
                               "-librarianCorpusAware", "YES"]
        app.launch()
        // `-GauntletUI`: the panel opens at the top position on a fresh chat, the composer ready.
        let chatField = field(app, "Ask")
        XCTAssertTrue(chatField.waitForExistence(timeout: 20), "the panel chat's composer")
        XCTAssertFalse(app.staticTexts["Private"].exists, "no Private pill")
        let toggle = scopeToggle(app, chatField)
        XCTAssertTrue(toggle.exists, "the panel chat shows the scope toggle")
        XCTAssertEqual(toggle.label, "Library access on")
        shot(app, "chat-view-library")
        // Library → the read receipt, like the Librarian.
        send(app, chatField, "What did I note about the tide pools?")
        XCTAssertTrue(app.descendants(matching: .any)["chat.readReceipt"].firstMatch.waitForExistence(timeout: 40),
                      "a Library turn reads the library (receipt)")
        // General → the general-knowledge line under a factual answer.
        scopeToggle(app, chatField).tap()
        XCTAssertTrue(app.buttons["librarian.scopeToggle"].label == "Library access off")
        send(app, chatField, "What is a tide pool?")
        // The line sits under the answer, below the fold once the keyboard is up: bring it into view.
        let gk = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'From the model' AND label CONTAINS 'general knowledge'")).firstMatch
        var seen = gk.waitForExistence(timeout: 8)
        for _ in 0..<6 where !seen {
            app.swipeUp(velocity: .slow); seen = gk.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(seen, "a General turn routes as General")
        app.swipeDown(velocity: .slow)
        shot(app, "chat-view-general")
        // One setting: back on the launcher, the toggle still says General.
        let back = app.buttons["librarian.back"]
        if back.waitForExistence(timeout: 5) { back.tap() }
        let lib = scopeToggle(app, field(app, "Ask"))
        XCTAssertTrue(lib.exists && lib.label == "Library access off", "the Librarian shows the same scope")
        shot(app, "librarian-general")
    }
}
