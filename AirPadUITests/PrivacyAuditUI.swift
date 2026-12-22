import XCTest

/// Librarian rebuild — the privacy audit list on the real screen (Settings › Privacy › Review what's private): one tap
/// moves an entry into Private, it holds after a relaunch (hidden until Show private), one tap moves it back, and that
/// holds too. Synthetic library only: `TEST_RUNNER_AUDIT_ROOT` = a folder from `scripts/librarian/rebuild/
/// make_pilot_library.py` (never T's). Face ID stubbed (`-PrivateStubAuth success`).
final class PrivacyAuditUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private var root: String {
        ProcessInfo.processInfo.environment["AUDIT_ROOT"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_AUDIT_ROOT"] ?? ""
    }

    /// The real path T takes: the Map's menu › Settings › Privacy › Review what's private.
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-StubAuthorModel", "-EmbedCPUOnly", "-TwoDeviceRoot", root, "-UITestLibrary",
                               "-PrivateStubAuth", "success", "-OpenMap", "-OpenMenu"]
        app.launch()
        let settings = app.buttons["menu.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "the menu is open")
        Thread.sleep(forTimeInterval: 1.2)
        settings.tap()
        let privacy = app.buttons["settingsRow.Privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 10), "Settings › Privacy")
        privacy.tap()
        let review = app.buttons["settings.privateReview"]
        XCTAssertTrue(review.waitForExistence(timeout: 10), "Privacy › Review what's private")
        review.tap()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }

    private func rows(_ app: XCUIApplication, private p: Bool) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier == 'privacyAudit.row' AND label ENDSWITH %@", p ? ", private" : ", not private"))
    }

    func testMoveEachWayHoldsAfterRelaunch() throws {
        XCTAssertFalse(root.isEmpty, "set TEST_RUNNER_AUDIT_ROOT")
        // 1. Nothing private yet: every entry is in the lower section.
        var app = launch()
        XCTAssertTrue(app.descendants(matching: .any)["privacyAudit.list"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Nothing is marked Private yet."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'cloud model such as Claude may read these'")).firstMatch.exists)
        // The whole synthetic library (217 entries) is listed once it has loaded.
        let other = app.staticTexts.matching(NSPredicate(format: "identifier == 'privacyAudit.section.other' AND label == '217'")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 30), "all 217 entries listed")
        let first = rows(app, private: false).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let title = String(first.label.dropLast(", not private".count))
        shot(app, "1-before")

        // 2. One tap: into Private at once — hidden there, as every Private entry is until Show private.
        first.tap()
        XCTAssertTrue(app.staticTexts["1 entry. Hidden until you show private entries."].waitForExistence(timeout: 5), "moved to Private")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == 'privacyAudit.row' AND label == %@", "\(title), not private")).firstMatch.exists)
        shot(app, "2-moved-to-private")
        sleep(2)   // the save is async (store.updateNode)
        app.terminate()

        // 3. Relaunch: Private holds it; Show private lists it.
        app = launch()
        XCTAssertTrue(app.staticTexts["1 entry. Hidden until you show private entries."].waitForExistence(timeout: 30), "held after relaunch")
        shot(app, "3-relaunch-hidden")
        app.buttons["privacyAudit.reveal"].tap()
        let held = app.buttons.matching(NSPredicate(format: "identifier == 'privacyAudit.row' AND label == %@", "\(title), private")).firstMatch
        XCTAssertTrue(held.waitForExistence(timeout: 5), "shown after Show private")
        shot(app, "4-revealed")

        // 4. One tap back: into everything else; holds after a relaunch.
        held.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'privacyAudit.row' AND label == %@", "\(title), not private")).firstMatch.waitForExistence(timeout: 5))
        sleep(2)
        app.terminate()
        app = launch()
        XCTAssertTrue(app.staticTexts["Nothing is marked Private yet."].waitForExistence(timeout: 30), "moved back, held after relaunch")
        shot(app, "5-relaunch-back")
    }
}
