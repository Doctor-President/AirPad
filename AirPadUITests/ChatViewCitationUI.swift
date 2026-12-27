import XCTest

/// live-28 (3) — in the Chat view a citation opens its entry (live-27 (4b) left it a no-op).
/// live-29 (B2) — T: pushing the entry inside the Chat view's own stack "is wrong". A citation tap presents the app's
/// normal Detail View exactly as a Librarian citation does: the surface underneath (here the Map) pushes the entry's
/// Detail View, and Back returns to that surface — not to the chat.
/// Part H — the Chat view and the Chats sheet are gone: a past chat opens in the Librarian panel (All chats → the chat),
/// so this is a Librarian citation now; the intent is the same. The seeded chat (`-UITestSeedChats`: an answer citing
/// the seeded entry, isolated library) → its sources → tap the source.
final class ChatViewCitationUI: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testChatViewCitationOpensItsEntry() {
        let app = XCUIApplication()
        app.launchArguments = ["-OpenMap", "-OpenChatsList", "-UITestLibrary", "-UITestLibraryFresh", "-UITestSeedChats",
                               "-GauntletUI", "YES", "-EmbedCPUOnly"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'What connections'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the seeded chat in All chats")
        row.tap()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show ' AND label ENDSWITH 'sources'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 15), "the answer lists its sources")
        // In the old Chats sheet XCUITest reported the controls ~18 pt above where they're drawn (and not hittable): tap
        // at the reported spot, then a little lower, until the expected result shows (harmless if the spot is right).
        Thread.sleep(forTimeInterval: 2)
        func tapUntil(_ e: XCUIElement, _ done: () -> Bool) {
            for dy in [0.0, 9, 18, 27] where !done() {
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: e.frame.midX, dy: e.frame.midY + dy)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
        }
        tapUntil(show) { app.buttons["Hide sources"].exists }
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Seeded entry'")).firstMatch   // the source row
        XCTAssertTrue(source.waitForExistence(timeout: 5), "a source row")
        shot(app, "chatview-sources")
        let detailTitle0 = app.descendants(matching: .any)["titleField"]
        tapUntil(source) { detailTitle0.exists }
        let detailTitle = app.descendants(matching: .any)["titleField"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 10), "tapping a citation in the chat opens its entry")
        shot(app, "chatview-citation-opened")
        let shown = (detailTitle.value as? String) ?? detailTitle.label
        XCTAssertEqual(shown, "Seeded entry", "the opened entry is the cited one")
        // live-29 (B2) — the standard Detail View, not a push inside the chat: the panel has stepped down out of its way
        // (a Librarian citation drops it to half), so the entry's title is reachable.
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(detailTitle.isHittable, "the entry opened under the chat (the panel is still at the top position)")
        // The detail's own round back button, top left (there is no navigation bar there).
        let back = app.buttons["Back"].firstMatch
        if back.exists && back.isHittable { back.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.09)).tap() }
        Thread.sleep(forTimeInterval: 1.5)
        shot(app, "chatview-citation-back")
        XCTAssertFalse(app.descendants(matching: .any)["titleField"].exists, "Back left the detail up")
        let hide = app.buttons["Hide sources"]
        XCTAssertFalse(hide.exists && hide.isHittable,
                       "Back returned to the chat at the top position; a Librarian citation's Back returns to the surface underneath")
    }
}
