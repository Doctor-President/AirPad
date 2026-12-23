import XCTest

/// Librarian fix-up 1 · A9 (T 12-22: "Done" and "Delete" left hanging in a reopened entry, dead). A new entry through
/// the real "+" handoff (`-RealCapturePlus`), a synthetic note, then out by Back (AirPad saves on leaving) — or by Done,
/// the control — and the entry reopened from Recents. A reopened entry must not show the capture bar (Delete capture /
/// Done). Isolated scratch library only.
final class A9CaptureBarUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func run(leaveByDone: Bool) -> (barAfterReopen: Bool, shots: [XCUIScreenshot]) {
        let app = XCUIApplication()
        app.launchArguments = ["-StubAuthorModel", "-StubNonEmptyTitle", "-EmbedCPUOnly", "-UITestLibrary", "-UITestLibraryFresh",
                               "-RealCapturePlus"]
            + ["view.buttons", "map.intro", "librarian.intro", "entry.intro", "capture.title"].flatMap { ["-com.airpad.callouts.\($0)", "YES"] }
        app.launch()
        var shots: [XCUIScreenshot] = []
        let editor = app.textViews["noteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 30), "the new entry's note")
        if !app.keyboards.element.waitForExistence(timeout: 10) { editor.tap(); _ = app.keyboards.element.waitForExistence(timeout: 8) }
        editor.typeText("A synthetic note for the A9 check.")
        let tip = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'sliding your finger'")).firstMatch
        if tip.waitForExistence(timeout: 1), app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        XCTAssertTrue(app.buttons["Delete capture"].waitForExistence(timeout: 5), "capture mode shows its bar while composing")
        shots.append(app.screenshot())
        if app.keyboards.element.exists { app.buttons["keyboard.chevron.compact.down"].firstMatch.tap() }
        if leaveByDone {
            let done = app.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5)); done.tap()
        } else {
            let back = app.buttons["Back"].exists ? app.buttons["Back"] : app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'back' OR identifier CONTAINS[c] 'chevron.left'")).firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5), "the entry's Back button")
            back.tap()
        }
        Thread.sleep(forTimeInterval: 3)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryRow-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the entry in Recents")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["titleField"].waitForExistence(timeout: 15), "the entry reopened")
        Thread.sleep(forTimeInterval: 2)
        shots.append(app.screenshot())
        let bar = app.buttons["Delete capture"].exists
        app.terminate()
        return (bar, shots)
    }

    func testReopenAfterBackShowsNoCaptureBar() {
        let r = run(leaveByDone: false)
        for (i, s) in r.shots.enumerated() { let a = XCTAttachment(screenshot: s); a.name = "back-\(i)"; a.lifetime = .keepAlways; add(a) }
        print("[A9CaptureBarUI] back → reopen: capture bar shown = \(r.barAfterReopen)")
        XCTAssertFalse(r.barAfterReopen, "a reopened entry (left by Back) shows no Delete capture / Done bar")
    }
    // The Done → reopen control is CDGhostAcceptanceMatrix.testQC_type_ghost_DoneCommitsBoth_reopenNoGhost (Done returns to
    // wherever capture began, so Recents isn't on screen to reopen from here).
}
