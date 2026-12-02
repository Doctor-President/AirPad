import XCTest

/// 2d · stage 2 · 2.3 — the Map switch is where the design puts it: Settings › About › tap "Version …" five times ›
/// "Map (testing)" › the segmented control "Map" with "Today" and "New". Sample Library scratch only; reads the
/// accessibility tree, flips nothing.
final class MapRendererSwitchUI: XCTestCase {
    func testMapSwitchExists() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestLibrary", "-UITestSampleLibrary", "-UITestLibraryFresh", "-EmbedCPUOnly",
                               "-OpenSettings", "root"]
            + ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model",
               "entry.intro", "capture.title"].flatMap { ["-com.airpad.callouts.\($0)", "YES"] }
        app.launch()
        let about = app.buttons["settingsRow.About"].exists ? app.buttons["settingsRow.About"]
            : app.descendants(matching: .any)["settingsRow.About"]
        XCTAssertTrue(about.waitForExistence(timeout: 40), "Settings › About")
        about.tap()
        let version = app.descendants(matching: .any)["aboutVersion"]
        XCTAssertTrue(version.waitForExistence(timeout: 10), "the version line")
        for _ in 0..<5 { version.tap() }
        let header = app.staticTexts["Map (testing)"]
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the \"Map (testing)\" panel")
        let picker = app.segmentedControls["Map"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "a segmented control labelled \"Map\"")
        XCTAssertTrue(picker.buttons["Today"].exists, "its \"Today\" segment")
        XCTAssertTrue(picker.buttons["New"].exists, "its \"New\" segment")
        XCTAssertTrue(picker.buttons["Today"].isSelected, "Today is the default")
        print("[MapRendererSwitchUI] PASS header=\(header.exists) picker=\(picker.label) segments=\(picker.buttons.allElementsBoundByIndex.map(\.label))")
    }
}
