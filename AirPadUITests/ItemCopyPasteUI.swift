import XCTest

/// Fix-up 3 (E1) — real events on the Simulator: in a Sample Library entry with a picture, the picture item's ••• › Copy;
/// Back; another entry; its paste box ("Paste image here") → the picture arrives as an image item with the same title,
/// the picture showing, the same menu, no file name anywhere. Env (TEST_RUNNER_…): E1_SRC_TITLE (the entry with the
/// picture), E1_DST_TITLE (the entry to paste into). The library: `-SampleSeedDemo` (the Sample Library scratch).
final class ItemCopyPasteUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/fx3s/E1-\(name).png"))
    }
    private func dump(_ app: XCUIApplication, _ name: String) {
        try? app.debugDescription.write(toFile: "/tmp/fx3s/tree-E1-\(name).txt", atomically: true, encoding: .utf8)
    }
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testCopyImageItemIntoAnotherEntry() {
        let src = env["E1_SRC_TITLE"] ?? "", dst = env["E1_DST_TITLE"] ?? ""
        XCTAssertFalse(src.isEmpty || dst.isEmpty, "E1_SRC_TITLE / E1_DST_TITLE")
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-StubAuthorModel", "-StubNonEmptyTitle", "-EmbedCPUOnly", "-OpenEntryTitled", src]
        app.launch()
        sleep(8)
        shot(app, "1-source")
        dump(app, "source")
        // The picture item's ••• (the item row's menu; the entry's own menu is `entryMenu`).
        let more = app.buttons.matching(NSPredicate(format: "label == 'More' AND identifier != 'entryMenu'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "the item's •••")
        more.tap()
        sleep(1)
        shot(app, "2-menu")
        dump(app, "menu")
        let copy = app.buttons["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "Copy")
        copy.tap()
        sleep(1)
        // Back to the list, then the other entry.
        let back = app.buttons["Back"].firstMatch
        if back.waitForExistence(timeout: 5) { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
        sleep(2)
        dump(app, "list")
        shot(app, "3-list")
        let row = app.staticTexts.matching(NSPredicate(format: "label == %@", dst)).firstMatch
        var tries = 0
        while !(row.exists && row.isHittable) && tries < 25 { app.swipeUp(velocity: .slow); tries += 1 }
        XCTAssertTrue(row.exists, "the destination entry in the list")
        row.tap()
        sleep(3)
        dump(app, "dest")
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Paste image here'")).firstMatch
        var ptries = 0
        while !(paste.exists && paste.isHittable) && ptries < 8 { app.swipeUp(velocity: .slow); ptries += 1 }
        shot(app, "4-paste-box")
        XCTAssertTrue(paste.exists, "the paste box reads Paste image here")
        paste.tap()
        sleep(4)
        shot(app, "5-pasted")
        dump(app, "pasted")
    }
}
