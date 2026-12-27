import XCTest

/// Librarian fix-up 1 — the two testing panels T's check starts from, on the real screens: Settings › About › tap
/// "Version …" five times › "Leaving the app (testing)" (A2: Copy log, the line count) and "Model menu (testing)" (B5:
/// the server and Mac symbol pickers, Copy values). Sample Library scratch only.
final class Fixup1PanelsUI: XCTestCase {
    func testLogAndSymbolPanels() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestLibrary", "-UITestSampleLibrary", "-UITestLibraryFresh", "-EmbedCPUOnly",
                               "-OpenSettings", "root"]
            + ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model",
               "entry.intro", "capture.title"].flatMap { ["-com.airpad.callouts.\($0)", "YES"] }
        app.launch()
        func shot(_ name: String) { let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s) }
        let about = app.buttons["settingsRow.About"].exists ? app.buttons["settingsRow.About"]
            : app.descendants(matching: .any)["settingsRow.About"]
        XCTAssertTrue(about.waitForExistence(timeout: 40), "Settings › About")
        about.tap()
        let version = app.descendants(matching: .any)["aboutVersion"]
        XCTAssertTrue(version.waitForExistence(timeout: 10), "the version line")
        for _ in 0..<5 { version.tap() }
        // A2 — first among the testing panels.
        let logHeader = app.staticTexts["Leaving the app (testing)"]
        XCTAssertTrue(logHeader.waitForExistence(timeout: 10), "the \"Leaving the app (testing)\" panel")
        let copy = app.buttons["walkAwayCopyLog"]
        XCTAssertTrue(copy.exists && copy.label == "Copy log", "its Copy log button: \(copy.label)")
        let count = app.staticTexts["walkAwayLogCount"]
        XCTAssertTrue(count.exists && count.label.hasSuffix("lines in the log"), "the line count: \(count.label)")
        copy.tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 3), "Copy log confirms")
        shot("1-leaving-the-app")
        // Fix-up 2 (C) — the symbols are ruled and baked in: the testing picker is gone.
        XCTAssertFalse(app.staticTexts["Model menu (testing)"].exists, "the \"Model menu (testing)\" panel is removed")
        app.swipeUp()
        XCTAssertFalse(app.staticTexts["Model menu (testing)"].exists, "the \"Model menu (testing)\" panel is removed (scrolled)")
        print("[Fixup1PanelsUI] PASS log=\(count.label) symbols-panel=gone")
    }
}
