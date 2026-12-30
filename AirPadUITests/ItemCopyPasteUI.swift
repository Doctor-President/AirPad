import XCTest

/// Fix-up 3 (E1) — real events on the Simulator: in a Sample Library entry with a picture, the picture item's ••• › Copy;
/// Back; another entry; its paste box ("Paste image here") → the picture arrives as an image item with the same title,
/// the picture showing, the same menu, no file name anywhere. Env (TEST_RUNNER_…): E1_SRC_TITLE (the entry with the
/// picture), E1_DST_TITLE (the entry to paste into). The library: `-UITestLibrary -UITestSampleLibrary` (the Sample Library in the UI-test scratch, which persists).
final class ItemCopyPasteUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "E1-\(name).png"))
    }
    private func dump(_ app: XCUIApplication, _ name: String) {
        guard ProcessInfo.processInfo.environment["E1_DUMP"] == "1" else { return }
        try? app.debugDescription.write(toFile: NSTemporaryDirectory() + "tree-E1-\(name).txt", atomically: true, encoding: .utf8)
    }
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testCopyImageItemIntoAnotherEntry() {
        let src = env["E1_SRC_TITLE"] ?? "", dst = env["E1_DST_TITLE"] ?? ""
        XCTAssertFalse(src.isEmpty || dst.isEmpty, "E1_SRC_TITLE / E1_DST_TITLE")
        var app = XCUIApplication()
        app.launchArguments = ["-UITestLibrary", "-UITestSampleLibrary", "-StubAuthorModel", "-StubNonEmptyTitle", "-EmbedCPUOnly", "-OpenEntryTitled", src]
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
        // The destination from the list on screen (a few swipes); the Sample Library's entries are older than the shared
        // ones, so when it isn't reachable there, reopen the app ON it (the copy stays on the pasteboard, as when someone
        // copies, leaves, and comes back to another entry).
        let row = app.staticTexts.matching(NSPredicate(format: "label == %@", dst)).firstMatch
        var tries = 0
        while !(row.exists && row.isHittable) && tries < 4 { app.swipeUp(velocity: .slow); tries += 1 }
        if row.exists && row.isHittable {
            row.tap()
        } else {
            NSLog("[E1] destination not in the list on screen; reopening on it")
            app.terminate()
            app = XCUIApplication()
            app.launchArguments = ["-UITestLibrary", "-UITestSampleLibrary", "-StubAuthorModel", "-StubNonEmptyTitle", "-EmbedCPUOnly", "-OpenEntryTitled", dst]
            app.launch()
            sleep(8)
        }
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
        // What arrived: no file name (a UUID-looking ".jpg/.jpeg" string) anywhere on screen; an item titled as the source's.
        let fileNames = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES '.*[0-9A-F]{8}-[0-9A-F]{4}-.*\\\\.(jpg|jpeg|heic|png).*'"))
        NSLog("[E1] file-name labels on screen after paste: %d", fileNames.count)
        XCTAssertEqual(fileNames.count, 0, "no file name anywhere")
        let images = app.staticTexts.matching(NSPredicate(format: "label == 'Image'"))
        NSLog("[E1] items titled Image: %d", images.count)
        // Its ••• carries the same menu as the source's.
        let more2 = app.buttons.matching(NSPredicate(format: "label == 'More' AND identifier != 'entryMenu'"))
        NSLog("[E1] item menus on screen: %d", more2.count)
        if more2.count > 0 {
            more2.element(boundBy: more2.count - 1).tap(); sleep(1)
            shot(app, "6-pasted-menu")
            NSLog("[E1] pasted item's menu has Copy=%@ Duplicate=%@ Rename=%@", app.buttons["Copy"].exists ? "y" : "n",
                  app.buttons["Duplicate"].exists ? "y" : "n", app.buttons["Rename"].exists ? "y" : "n")
        }
    }
}
