import XCTest

/// Good Flow 1 — the detail image on the real screen (Simulator, the Sample Library scratch: `-SampleSeedDemo`).
/// Opens the first entry with no photo, with the Good Flow look on, and drives it as a person would: look, scroll for
/// the band, open the tuner, turn the tint, switch to dark, Copy values. Then the control: the look off shows today's
/// view (no tuner). Stills go to build/gf1/shots/ui/ (and the test's attachments). Synthetic / Sample content only.
final class GoodFlowDetailUI: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private static let shots: URL = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let d = root.appendingPathComponent("build/gf1/shots/ui")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        try? s.pngRepresentation.write(to: Self.shots.appendingPathComponent(name + ".png"))
    }

    /// The first-run callouts, marked seen (they sit over the entry and catch the swipe).
    static let calloutsSeen: [String] = ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode",
                                         "librarian.model", "entry.intro", "capture.title"].flatMap { ["-com.airpad.callouts.\($0)", "YES"] }

    private func launch(look: Bool, appearance: String? = "light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-OpenFirstGradientEntry", "-EmbedCPUOnly", "-StubAuthorModel",
                               "-goodflow.look", look ? "YES" : "NO"]
            + (extra.contains("-goodflow.tuner") ? [] : ["-goodflow.tuner", "NO"])
            + (appearance.map { ["-appearance.override", $0] } ?? []) + Self.calloutsSeen + extra
        app.launch()
        return app
    }

    func testGoodFlowDetail() {
        let app = launch(look: true)
        let button = app.buttons["goodFlow.tunerButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 40), "the Good Flow tuner button over a no-photo entry")
        sleep(2)
        shot("01-light-open")

        // the scrolled band: scroll the page up past the image
        app.swipeUp(velocity: .slow); app.swipeUp(velocity: .slow)
        sleep(2)
        shot("02-light-scrolled-band")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast)
        sleep(1)

        // the tuner: open, turn the tint, frame-fit and scale, dark, Copy values
        button.tap()
        XCTAssertTrue(app.sliders["goodFlow.tint"].waitForExistence(timeout: 5), "the tuner opened")
        shot("03-light-tuner")
        app.sliders["goodFlow.zoom"].adjust(toNormalizedSliderPosition: 0.3)
        sleep(1)
        shot("04-light-scale")
        app.buttons["goodFlow.copy"].tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 3), "Copy values answered")
        app.buttons["goodFlow.reset"].tap()
        app.terminate()

        // dark through the tuner's own Light / Dark control (a launch argument would shadow the stored appearance)
        let dk = launch(look: true, appearance: nil, extra: ["-goodflow.tuner", "YES"])
        XCTAssertTrue(dk.sliders["goodFlow.tint"].waitForExistence(timeout: 40), "the tuner over a no-photo entry")
        dk.buttons["Dark"].firstMatch.tap()
        sleep(2)
        XCTAssertTrue(dk.staticTexts["Tint (dark)"].waitForExistence(timeout: 5), "the app went dark (the tint row follows)")
        shot("05-dark-tint0")
        dk.sliders["goodFlow.tint"].adjust(toNormalizedSliderPosition: 1.0)
        sleep(1)
        shot("06-dark-tint1")
        dk.sliders["goodFlow.tint"].adjust(toNormalizedSliderPosition: 0.0)
        dk.buttons["goodFlow.copy"].tap()
        dk.buttons["goodFlow.tunerClose"].tap()
        sleep(1)
        dk.swipeUp(velocity: .slow); dk.swipeUp(velocity: .slow)
        sleep(2)
        shot("07-dark-scrolled-band")
        dk.swipeDown(velocity: .fast); dk.swipeDown(velocity: .fast)
        dk.buttons["goodFlow.tunerButton"].tap()
        dk.buttons["System"].firstMatch.tap()                    // leave the Simulator's appearance as it was
        dk.terminate()

        // the control: the look off is today's detail view (no tuner, no Good Flow surface)
        let off = launch(look: false)
        sleep(14)
        XCTAssertFalse(off.buttons["goodFlow.tunerButton"].exists, "look off: no Good Flow tuner")
        shot("08-light-look-off")
        off.terminate()
    }
}
