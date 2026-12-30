import XCTest

/// Fix-up 3 (builder "server") — real taps on CC's own servers; `scripts/librarian/fixup/fx3_server_ui.sh` starts what each
/// test needs and passes it in (TEST_RUNNER_…). Synthetic or Sample Library only; never T's servers.
///   • 1.5 — the eject button beside every loaded model in the Librarian's model picker: LM Studio's shape through the
///     stand-in (`FX3_STANDIN`, `lmstudio_standin.py` with three models), Ollama through CC's own server (`FX3_OLLAMA`, with
///     `FX3_OLLAMA_EJECT` = the model the script loaded for the test; no other model is touched).
///   • S6 — a choice on a model's "First web search" line survives a relaunch (`FX3_OLLAMA`, listing only).
///   • S5 — "Search the web for …" still searches on a model set to "The model writes its own" (`FX3_OLLAMA` +
///     `FX3_SEARCH`, the fixed-results stand-in search).
final class Fx3ServerUI: XCTestCase {
    private func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k].flatMap { $0.isEmpty ? nil : $0 } }
    override func setUp() { continueAfterFailure = true }

    private func launch(_ args: [String], endpoint: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DebugEndpointURL", endpoint, "-airpadLibrarianRoute", "endpoint",
                               "-UITestLibrary", "-EmbedCPUOnly"] + args
        app.launch()
        return app
    }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
        print("[Fx3UI] shot \(name)")
    }
    private func note(_ s: String) { let a = XCTAttachment(string: s); a.lifetime = .keepAlways; add(a); print("[Fx3UI] \(s)") }
    /// The menu's option, not another model's line showing the same words.
    private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'searchWriter.')", label)).firstMatch
    }
    private func gone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let x = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        return XCTWaiter().wait(for: [x], timeout: t) == .completed
    }
    private func becomes(_ e: XCUIElement, enabled: Bool, _ t: TimeInterval) -> Bool {
        let x = expectation(for: NSPredicate(format: "exists == true AND isEnabled == %@", NSNumber(value: enabled)), evaluatedWith: e)
        return XCTWaiter().wait(for: [x], timeout: t) == .completed
    }

    // MARK: 1.5 — LM Studio's shape (the stand-in: alpha + beta loaded, gamma not)

    func testEjectLMStudio() throws {
        let st = try XCTUnwrap(env("FX3_STANDIN"), "needs FX3_STANDIN (fx3_server_ui.sh)")
        let app = launch(["-Screen", "modelpicker", "-UITestLibraryFresh"], endpoint: st)
        let a = app.buttons["picker.eject.fx3/alpha-4b"], b = app.buttons["picker.eject.fx3/beta-9b"]
        let c = app.buttons["picker.eject.fx3/gamma-27b"]
        XCTAssertTrue(a.waitForExistence(timeout: 20), "alpha (loaded by AirPad's earlier pick or the user) has an eject button")
        XCTAssertTrue(b.exists, "beta (loaded in LM Studio by the user) has an eject button")
        XCTAssertFalse(c.exists, "gamma is not loaded: no eject button")
        XCTAssertTrue(a.isEnabled && b.isEnabled, "nothing is answering: both on")
        shot(app, "1.5-standin-two-loaded")
        b.tap()
        XCTAssertTrue(gone(b, 20), "beta's eject goes once the server says it is out")
        let betaRow = app.buttons["picker.endpoint.fx3/beta-9b"]
        XCTAssertTrue(betaRow.label.contains("Not loaded"), "beta's row reads Not loaded: \(betaRow.label)")
        XCTAssertTrue(a.exists, "alpha stays loaded")
        shot(app, "1.5-standin-after-eject")
        note("stand-in rows: \(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'picker.endpoint.'")).allElementsBoundByIndex.map(\.label))")
        // Picking gamma loads it as today and leaves alpha loaded (no swap).
        app.buttons["picker.endpoint.fx3/gamma-27b"].tap()
        app.terminate()
        let again = launch(["-Screen", "modelpicker"], endpoint: st)
        XCTAssertTrue(again.buttons["picker.eject.fx3/gamma-27b"].waitForExistence(timeout: 20), "the pick loaded gamma")
        XCTAssertTrue(again.buttons["picker.eject.fx3/alpha-4b"].exists, "alpha is still loaded: picking ejects nothing")
        XCTAssertFalse(again.buttons["picker.eject.fx3/beta-9b"].exists, "beta stays out")
        shot(again, "1.5-standin-pick-keeps-others")
    }

    /// The button is off while THAT model writes an answer (the stand-in streams slowly); another loaded model's stays on.
    func testEjectOffDuringAnswer() throws {
        let st = try XCTUnwrap(env("FX3_STANDIN"), "needs FX3_STANDIN (fx3_server_ui.sh)")
        let app = launch(["-UITestLibraryFresh", "-OpenMap", "-LibrarianDetent", "full", "-ResetLibrarianRoute", "YES",
                          "-AskAutoSend", "Tell me about tides.", "-CloudStill", "picker"], endpoint: st)
        let a = app.buttons["picker.eject.fx3/alpha-4b"], b = app.buttons["picker.eject.fx3/beta-9b"]
        XCTAssertTrue(a.waitForExistence(timeout: 40), "the picker opened with alpha loaded")
        XCTAssertTrue(becomes(a, enabled: false, 40), "alpha's eject is off while alpha writes the answer")
        XCTAssertTrue(b.exists && b.isEnabled, "beta is not answering: its eject stays on")
        shot(app, "1.5-off-during-answer")
        XCTAssertTrue(becomes(a, enabled: true, 150), "alpha's eject comes back on when the answer ends")
        shot(app, "1.5-on-after-answer")
    }

    // MARK: 1.5 — Ollama (CC's own server on 11500; only the model the script loaded is ejected)

    func testEjectOllama() throws {
        let oll = try XCTUnwrap(env("FX3_OLLAMA"), "needs FX3_OLLAMA"), tag = try XCTUnwrap(env("FX3_OLLAMA_EJECT"))
        XCTAssertFalse(oll.contains(":11434"), "never T's Ollama")
        let app = launch(["-Screen", "modelpicker", "-UITestLibraryFresh"], endpoint: oll)
        let e = app.buttons["picker.eject.\(tag)"]
        XCTAssertTrue(e.waitForExistence(timeout: 30), "the loaded \(tag) shows its eject button")
        XCTAssertTrue(app.buttons["picker.endpoint.\(tag)"].label.contains("Loaded"), "its row reads Loaded")
        note("ollama rows: \(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'picker.endpoint.'")).allElementsBoundByIndex.map(\.label))")
        shot(app, "1.5-ollama-loaded")
        e.tap()
        XCTAssertTrue(gone(e, 30), "the eject button goes once /api/ps no longer lists it")
        XCTAssertTrue(app.buttons["picker.endpoint.\(tag)"].label.contains("Not loaded"))
        shot(app, "1.5-ollama-after-eject")
    }

    // MARK: S6 — a choice on a model's line survives a relaunch

    func testS6ChoiceSurvivesRelaunch() throws {
        let oll = try XCTUnwrap(env("FX3_OLLAMA"), "needs FX3_OLLAMA")
        let dense = "qwen3.5:27b", moe = "qwen3.5:35b-a3b"
        let app = launch(["-Screen", "settings-servermodels", "-UITestLibraryFresh"], endpoint: oll)
        let line = app.buttons["searchWriter.\(dense)"]
        XCTAssertTrue(line.waitForExistence(timeout: 30), "the 27B's First web search line")
        XCTAssertTrue(line.label.contains("The model writes its own"), "27B dense default: \(line.label)")
        let moeLine = app.buttons["searchWriter.\(moe)"]
        if moeLine.exists { note("1.8 · 35B-A3B line: \(moeLine.label)"); XCTAssertTrue(moeLine.label.contains("AirPad runs it"), "1.8 default") }
        shot(app, "S6-default")
        line.tap()
        let pick = menuItem(app, "AirPad runs it")
        XCTAssertTrue(pick.waitForExistence(timeout: 5)); pick.tap()
        XCTAssertTrue(line.waitForExistence(timeout: 5) && line.label.contains("AirPad runs it"), "chosen: \(line.label)")
        shot(app, "S6-chosen")
        app.terminate()
        let again = launch(["-Screen", "settings-servermodels"], endpoint: oll)
        let after = again.buttons["searchWriter.\(dense)"]
        XCTAssertTrue(after.waitForExistence(timeout: 30))
        note("after relaunch: \(after.label)")
        XCTAssertTrue(after.label.contains("AirPad runs it"), "the choice survived the relaunch")
        shot(again, "S6-after-relaunch")
    }

    // MARK: S5 — an explicit "Search the web for …" still searches on a model set to write its own

    func testS5ExplicitSearchOnModelWrites() throws {
        let oll = try XCTUnwrap(env("FX3_OLLAMA"), "needs FX3_OLLAMA"), search = try XCTUnwrap(env("FX3_SEARCH"))
        let small = env("FX3_SMALL") ?? "qwen3.5:4b"
        // 1. Set the small model's line to "The model writes its own" (its default is AirPad's), by tap.
        let set = launch(["-Screen", "settings-servermodels", "-UITestLibraryFresh"], endpoint: oll)
        let line = set.buttons["searchWriter.\(small)"]
        XCTAssertTrue(line.waitForExistence(timeout: 30))
        if !line.label.contains("The model writes its own") {
            line.tap()
            let pick = menuItem(set, "The model writes its own")
            XCTAssertTrue(pick.waitForExistence(timeout: 5)); pick.tap()
        }
        XCTAssertTrue(line.label.contains("The model writes its own"), line.label)
        shot(set, "S5-line-set")
        set.terminate()
        let picker = launch(["-Screen", "modelpicker"], endpoint: oll)   // pick it as T would (the pill then names it)
        let row = picker.buttons["picker.endpoint.\(small)"]
        XCTAssertTrue(row.waitForExistence(timeout: 30)); row.tap()
        Thread.sleep(forTimeInterval: 3)
        picker.terminate()
        // 2. Ask in the Librarian, library off, typed and sent as T would.
        let app = launch(["-OpenMap", "-LibrarianDetent", "full", "-ResetLibrarianRoute", "YES", "-GauntletUI", "YES",
                          "-WebTrace", "YES", "-webSearchEnabled", "YES", "-webSearchProvider", "brave",
                          "-BraveTestKey", "stub-key", "-WebSearchBaseURL", search], endpoint: oll)
        let lib = app.buttons["Library access on"]
        if lib.waitForExistence(timeout: 30) { lib.tap() }
        note("library toggle after tap: \(app.buttons["Library access off"].waitForExistence(timeout: 5) ? "off" : "not found (the web path is taken either way for this question)")")
        let pred = NSPredicate(format: "placeholderValue == 'Ask' OR label == 'Ask'")
        var field = app.textFields.matching(pred).firstMatch
        if !field.waitForExistence(timeout: 5) { field = app.textViews.matching(pred).firstMatch }
        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); field.tap() }
        field.typeText("Search the web for the tallest lighthouse in Europe.")
        app.buttons["Send"].tap()
        // The first search row of the answer: AirPad wrote its words (the explicit request went the app's way).
        let byAirPad = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Words by AirPad'")).firstMatch
        XCTAssertTrue(byAirPad.waitForExistence(timeout: 240), "the search row says AirPad wrote the words")
        note("row: \(byAirPad.label)")
        Thread.sleep(forTimeInterval: 15)   // let the answer finish under the rows
        shot(app, "S5-searched")
    }
}
