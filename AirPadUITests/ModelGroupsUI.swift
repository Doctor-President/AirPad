import XCTest

/// Librarian rebuild step 7 — the model menu grouped by where a model runs, and "Manage models" landing on the one page
/// for every place (Sample Library; Claude through the local stand-in on 127.0.0.1:8795, no real key).
final class ModelGroupsUI: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testGroupsAndManagePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-OpenMap", "-GauntletUI", "YES", "-LibrarianDetent", "full",
                               "-DebugAnthropicBaseURL", "http://127.0.0.1:8795", "-DebugAnthropicKey", "sk-ant-standin-ok",
                               "-airpadLibrarianRoute", "claude", "-claudeModelPick", "claude-sonnet-5-5",
                               "-cloudConsent.v2.anthropic", "YES", "-com.airpad.callouts.librarian.model", "YES"]
        app.launch()
        func shot(_ name: String) { let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s) }
        func note(_ s: String) { let a = XCTAttachment(string: s); a.lifetime = .keepAlways; add(a); print("[ModelGroupsUI] \(s)") }

        let field = app.descendants(matching: .any).matching(identifier: "librarian.askField").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 60))
        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); field.tap() }
        let pill = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Claude'")).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "the model pill names Claude")
        pill.tap()
        let claude = app.buttons["picker.group.claude"]
        XCTAssertTrue(claude.waitForExistence(timeout: 10), "the Claude group")
        let groups = ["iphone", "claude", "server", "mac"].filter { app.buttons["picker.group.\($0)"].exists }
        note("groups shown: \(groups)")
        XCTAssertFalse(groups.contains("mac"), "no Mac is paired here, so no Mac group")
        XCTAssertTrue(app.buttons["picker.claude.claude-sonnet-5-5"].exists, "the answering group (Claude) is open")
        // Fix-up 1 (B5) — the open list is part of its group's card: a hairline under the header, no caption between.
        XCTAssertTrue(app.descendants(matching: .any)["picker.group.claude.hairline"].exists, "a hairline under the open group's header")
        XCTAssertFalse(app.staticTexts["CLAUDE · ANTHROPIC"].exists, "no caption between the header and its models")
        if app.buttons["picker.group.iphone"].exists {
            XCTAssertFalse(app.buttons["picker.appleIntelligence"].exists, "a group not answering stays one row")
            app.buttons["picker.group.iphone"].tap()
            XCTAssertTrue(app.buttons["picker.appleIntelligence"].waitForExistence(timeout: 5), "opening a group lists its models")
        }
        shot("1-groups")
        let manage = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Manage models'")).firstMatch
        if !manage.isHittable { app.swipeUp() }
        manage.tap()
        let page = app.descendants(matching: .any)["manage.group.claude"]
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Manage models opens the one page (its Claude group)")
        note("manage page groups: \(["iphone", "claude", "server", "mac"].filter { app.descendants(matching: .any)["manage.group.\($0)"].exists })")
        shot("2-manage")
    }
}
