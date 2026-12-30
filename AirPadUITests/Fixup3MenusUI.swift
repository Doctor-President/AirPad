import XCTest

/// ★ Fix-up 3 — T's check rows L1–L5 (launcher and chats, as changed by 1.6) proven with real touches on the Simulator,
/// Sample Library (`-SampleSeedDemo`), Apple's model stubbed (deterministic, slow words so a chat can be left mid-answer).
/// Every on-screen label the rows name is READ from the build and printed as `FX3-LABEL <row> <what>: <label>`; a still
/// per row goes to `$FX3_STILLS` (pass `TEST_RUNNER_FX3_STILLS=<dir>` to xcodebuild) and into the result bundle.
final class Fixup3MenusUI: XCTestCase {
    private var app: XCUIApplication!

    private func field(_ placeholder: String = "Ask") -> XCUIElement {
        // By identifier first (a cheap query: the Map behind the panel makes the app's tree large).
        let byID = app.textFields["librarian.askField"].firstMatch
        if byID.waitForExistence(timeout: 20) { return byID }
        let pred = NSPredicate(format: "placeholderValue == %@ OR label == %@", placeholder, placeholder)
        let tf = app.textFields.matching(pred).firstMatch
        if tf.waitForExistence(timeout: 15) { return tf }
        return app.textViews.matching(pred).firstMatch
    }
    private func send(_ q: String) {
        let f = field()
        XCTAssertTrue(f.waitForExistence(timeout: 15), "the Ask field")
        f.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { Thread.sleep(forTimeInterval: 1); f.tap() }
        f.typeText(q)
        let s = app.buttons["Send"].firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 5), "Send"); s.tap()
    }
    private func waitAnswered(_ timeout: TimeInterval = 60) {
        XCTAssertTrue(app.buttons["Regenerate response"].firstMatch.waitForExistence(timeout: timeout), "an answer")
    }
    private func label(_ row: String, _ what: String, _ e: XCUIElement) {
        print("FX3-LABEL \(row) \(what): \(e.exists ? e.label : "(absent)")")
    }
    private func shot(_ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["FX3_STILLS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
    /// The ••• glyph (its accessibility element spans the header band; the glyph sits at its right end).
    private func tapMore() {
        let more = app.buttons["librarian.chatMore"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 8), "•••")
        let x = max(0.5, 1 - 26 / max(more.frame.width, 1))
        more.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.8)
    }
    private var recentRows: XCUIElementQuery { app.buttons.matching(identifier: "librarian.recentChat") }
    private var historyRows: XCUIElementQuery { app.buttons.matching(identifier: "chatHistoryRow") }
    private func back() {
        let b = app.buttons["librarian.back"]
        XCTAssertTrue(b.waitForExistence(timeout: 8), "Back")
        for _ in 0..<3 {   // a loaded machine can drop a tap mid-animation: tap until Back is gone
            if b.exists { b.tap() }
            let gone = NSPredicate(format: "exists == false")
            if XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: b)], timeout: 6) == .completed { break }
        }
        Thread.sleep(forTimeInterval: 1.0)
    }
    /// Long-press `row` and read the menu: its items' labels, in order.
    @discardableResult private func menu(_ rowName: String, on row: XCUIElement) -> [String] {
        XCTAssertTrue(row.waitForExistence(timeout: 8), "\(rowName): the row")
        let open = app.buttons["Open"]
        for _ in 0..<3 {   // a press during the panel's settle can be taken as a drag: press again (at the row's frame)
            let f = row.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).press(forDuration: 1.2)
            if open.waitForExistence(timeout: 4) { break }
            Thread.sleep(forTimeInterval: 1.0)
        }
        XCTAssertTrue(open.exists, "\(rowName): the long-press menu opened")
        let items = ["Open", "Rename", "Pin to entry…", "Change pin…", "Delete"].filter { app.buttons[$0].exists }
        print("FX3-LABEL \(rowName) menu: \(items.joined(separator: " · "))")
        return items
    }
    private func dismissMenu() {
        // A tap outside the menu closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        Thread.sleep(forTimeInterval: 0.6)
    }

    func testLauncherAndChatMenus() throws {
        app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-ResetLibrarianRoute", "YES", "-ClearHostPairing", "YES",
                               "-StubAnswerModels", "apple", "-StubAnswerDelayMS", "1200", "-OpenMap", "-GauntletUI", "YES",
                               "-librarianCorpusAware", "YES"]
        app.launch()
        // Six chats (more than the half position holds), the first two asked as T would.
        send("QZL1 what is a tide pool?"); waitAnswered()
        back()                                                   // the launcher, at half
        // L3 — Ask from the launcher starts a new chat; the old one stays in Recent.
        let before = recentRows.allElementsBoundByIndex.map(\.label)
        send("QZL3 what is a neap tide?"); waitAnswered()
        let l3Back = app.buttons["librarian.back"].waitForExistence(timeout: 5)
        back()
        let firstTwo = recentRows.allElementsBoundByIndex.map(\.label)
        print("FX3-LABEL L3 recent after the launcher Ask: \(firstTwo.joined(separator: " | "))")
        // (Titles are written by the model, so the rows are told apart by count.)
        print("FX3-LABEL L3 recent before the launcher Ask: \(before.joined(separator: " | "))")
        XCTAssertTrue(l3Back && before.count == 1 && firstTwo.count == 2,
                      "L3: a new chat, the old one still in Recent (\(before) → \(firstTwo))")
        shot("L3-launcher-ask-new-chat")
        for i in 4...7 { send("QZL\(i)x what is tide number \(i)?"); waitAnswered(90); back() }
        // "New answer": a chat left while its answer is still written (open another chat from Recent mid-answer).
        XCTAssertTrue(recentRows.firstMatch.waitForExistence(timeout: 10))
        recentRows.element(boundBy: 0).tap()
        send("QZNEW tell me about spring tides in a few lines")
        back()
        // Row 0 is A (its new question put it first); row 1 is another chat — opened while A's answer is written. (At half
        // the composer's "Still answering in …" line takes a row's room: the full position shows more rows.)
        if recentRows.count < 2 { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1.0) }
        let other = recentRows.element(boundBy: 1)
        print("FX3-LABEL L1 left A (\(recentRows.element(boundBy: 0).label)) for B (\(other.label))")
        other.tap()
        Thread.sleep(forTimeInterval: 1.0)
        back()
        let marked = recentRows.matching(NSPredicate(format: "label CONTAINS 'New answer'")).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 60), "L1: a chat with an answer you haven't seen shows the mark")
        let mark = app.descendants(matching: .any)["chat.answerWaiting"].firstMatch

        // L1 — the launcher at half.
        let recentLabel = app.staticTexts["RECENT"]
        let allChats = app.buttons["librarian.allChats"]
        let ask = field()
        label("L1", "section", recentLabel); label("L1", "all chats", allChats); label("L1", "mark", mark); label("L1", "marked row", marked); label("L1", "ask", ask)
        let rows = recentRows.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        let lastBottom = rows.map(\.frame.maxY).max() ?? 0
        let whole = rows.allSatisfy { $0.frame.height >= 40 }
        print("FX3-LABEL L1 rows at half: \(rows.count) · whole \(whole) · last row bottom \(Int(lastBottom)) · Ask top \(Int(ask.frame.minY)) · Back \(app.buttons["librarian.back"].exists)")
        XCTAssertTrue(recentLabel.exists && allChats.exists && rows.count >= 1 && whole && lastBottom <= ask.frame.minY
                      && !app.buttons["librarian.back"].exists, "L1")
        shot("L1-launcher-half")

        // L2 — full: more rows, the same look.
        app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1.2)
        let fullRows = recentRows.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        print("FX3-LABEL L2 rows at full: \(fullRows.count) (half: \(rows.count)) · heights \(Set(fullRows.map { Int($0.frame.height) }))")
        XCTAssertTrue(fullRows.count > rows.count, "L2: more rows at full")
        shot("L2-launcher-full")

        // L4 — the long-press in Recent: Open · Rename · Pin to entry… · Delete; Rename (Rename chat, Save), then Open.
        let target = recentRows.element(boundBy: 1)
        let items = menu("L4 Recent", on: target)
        XCTAssertEqual(items, ["Open", "Rename", "Pin to entry…", "Delete"], "L4: Recent's menu")
        shot("L4-recent-menu")
        app.buttons["Rename"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Rename chat")
        label("L4", "rename title", alert.staticTexts.firstMatch)
        let tf = alert.textFields.firstMatch
        tf.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()   // the caret at the end
        let n0 = ((tf.value as? String) ?? "").count + 4
        tf.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n0))
        tf.typeText("QZRENAMED chat")
        label("L4", "save", alert.buttons["Save"])
        alert.buttons["Save"].tap()
        let renamed = recentRows.matching(NSPredicate(format: "label CONTAINS 'QZRENAMED'")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 5), "L4: the row shows the new title")
        menu("L4 Recent (renamed)", on: renamed)
        app.buttons["Open"].tap()
        XCTAssertTrue(app.buttons["librarian.back"].waitForExistence(timeout: 8), "L4: Open opens the chat")
        shot("L4-open-renamed")

        // L5 — inside a chat: the pin and the pencil (New chat) beside Back, and the new •••.
        let more = app.buttons["librarian.chatMore"]
        let pin = app.buttons["librarian.chatPin"], pencil = app.buttons["librarian.newChat"]
        label("L5", "more", more); label("L5", "pin", pin); label("L5", "pencil", pencil)
        XCTAssertTrue(more.exists && pin.exists && pencil.exists, "L5: ••• , pin and pencil")
        tapMore()
        let moreItems = ["Rename", "Pin to entry…", "Change pin…", "Copy chat", "Delete"].filter { app.buttons[$0].waitForExistence(timeout: 1) }
        print("FX3-LABEL L5 ••• menu: \(moreItems.joined(separator: " · "))")
        XCTAssertEqual(moreItems, ["Rename", "Pin to entry…", "Copy chat", "Delete"], "L5: the ••• menu")
        shot("L5-chat-more-menu")
        // ••• › Rename
        app.buttons["Rename"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5), "••• Rename: the alert")
        let tf2 = app.alerts.firstMatch.textFields.firstMatch
        tf2.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap(); tf2.typeText(" again")
        app.alerts.firstMatch.buttons["Save"].tap()
        Thread.sleep(forTimeInterval: 0.6)
        // ••• › Pin to entry…  (the sheet; pick the first entry)
        tapMore(); app.buttons["Pin to entry…"].tap()
        let sheetSearch = app.searchFields.firstMatch
        XCTAssertTrue(sheetSearch.waitForExistence(timeout: 8), "••• Pin to entry…: the sheet")
        label("L5", "pin sheet search", sheetSearch)
        shot("L5-more-pin-sheet")
        app.cells.firstMatch.tap()
        XCTAssertTrue(app.buttons["Change pinned entry"].waitForExistence(timeout: 8), "the chat is pinned (the pin changes)")
        // the pin beside Back opens the same sheet
        app.buttons["librarian.chatPin"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8), "the pin beside Back: the sheet")
        app.swipeDown(velocity: .fast); Thread.sleep(forTimeInterval: 1.0)
        // ••• › Copy chat — pasted into the Ask field (AirPad's own clipboard), it reads as the chat's Markdown
        tapMore(); app.buttons["Copy chat"].tap()
        let f = field(); f.tap(); f.press(forDuration: 1.2)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        if paste.waitForExistence(timeout: 4) { paste.tap() } else if app.buttons["Paste"].waitForExistence(timeout: 2) { app.buttons["Paste"].tap() }
        Thread.sleep(forTimeInterval: 0.8)
        let pasted = (f.value as? String) ?? ""
        print("FX3-LABEL L5 copy chat pasted: \(pasted.prefix(160).replacingOccurrences(of: "\n", with: "⏎"))")
        XCTAssertTrue(pasted.hasPrefix("# QZRENAMED chat again") && pasted.contains("**You:**"), "Copy chat: the chat's Markdown")
        shot("L5-copy-chat-pasted")
        f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: pasted.count + 4))   // the field empty again
        if app.keyboards.element.exists { app.buttons["Dismiss keyboard"].firstMatch.tap() }
        // the pencil — a new chat
        let titleBefore = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'QZRENAMED'")).count
        pencil.tap()
        Thread.sleep(forTimeInterval: 1.0)
        print("FX3-LABEL L5 pencil: messages after = \(app.buttons["Regenerate response"].exists ? "some" : "none") · title before \(titleBefore)")
        XCTAssertFalse(app.buttons["Regenerate response"].exists, "the pencil starts a new (empty) chat")
        shot("L5-pencil-new-chat")
        back()

        // L4 again — All chats: the same menu.
        app.buttons["librarian.allChats"].tap()
        XCTAssertTrue(historyRows.firstMatch.waitForExistence(timeout: 8), "All chats")
        let aItems = menu("L4 All chats", on: historyRows.element(boundBy: 0))
        XCTAssertTrue(aItems == ["Open", "Rename", "Pin to entry…", "Delete"] || aItems == ["Open", "Rename", "Change pin…", "Delete"], "L4: All chats' menu")
        dismissMenu()
        shot("L4-allchats-menu")
        // Delete from a list: it asks once.
        let victim = historyRows.element(boundBy: historyRows.count - 1)
        let victimLabel = victim.label
        menu("L4 All chats delete", on: victim)
        app.buttons["Delete"].tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete asks once")
        label("L4", "delete confirm", confirm.staticTexts.firstMatch)
        shot("L4-delete-confirm")
        confirm.buttons["Delete"].tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertFalse(historyRows.allElementsBoundByIndex.contains { $0.label == victimLabel }, "the chat is gone from All chats")
        back()

        // ••• › Delete inside a chat: asks once, back to the launcher.
        recentRows.element(boundBy: 0).tap()
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        let deletedTitle = recentRows.count
        tapMore(); app.buttons["Delete"].tap()
        let c2 = app.alerts.firstMatch
        XCTAssertTrue(c2.waitForExistence(timeout: 5), "••• Delete asks once")
        label("L5", "••• delete confirm", c2.staticTexts.firstMatch)
        c2.buttons["Delete"].tap()
        XCTAssertTrue(app.otherElements["librarian.launcher"].waitForExistence(timeout: 8) || recentRows.firstMatch.waitForExistence(timeout: 8),
                      "back on the launcher")
        print("FX3-LABEL L5 ••• delete: recent rows before \(deletedTitle) → after \(recentRows.count) · Back shown \(app.buttons["librarian.back"].exists)")
        shot("L5-more-delete-launcher")

        // L4 / L5 on the Dashboard: testDashboardChatsMenu.
    }

    /// Probe: the ••• in a chat opens its menu (frame, hittable, the menu's items).
    func testMoreMenuProbe() throws {
        app = XCUIApplication()
        app.launchArguments = ["-SampleSeedDemo", "-EmbedCPUOnly", "-ResetLibrarianRoute", "YES", "-ClearHostPairing", "YES",
                               "-StubAnswerModels", "apple", "-OpenMap", "-GauntletUI", "YES", "-librarianCorpusAware", "YES"]
        app.launch()
        send("QZPROBE what is a tide pool?"); waitAnswered()
        if app.keyboards.element.exists { app.buttons["Dismiss keyboard"].firstMatch.tap() }
        let more = app.buttons["librarian.chatMore"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        print("FX3-PROBE more frame \(more.frame) hittable \(more.isHittable) enabled \(more.isEnabled)")
        tapMore()
        Thread.sleep(forTimeInterval: 1.5)
        shot("probe-more-after-tap")
        print("FX3-PROBE after tap: Rename \(app.buttons["Rename"].exists) · Copy chat \(app.buttons["Copy chat"].exists)")
        if !app.buttons["Copy chat"].exists {
            more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
            Thread.sleep(forTimeInterval: 1.5)
            print("FX3-PROBE after coordinate press: Copy chat \(app.buttons["Copy chat"].exists)")
            shot("probe-more-after-press")
        }
        print("FX3-PROBE tree: \(app.debugDescription.components(separatedBy: "\n").filter { $0.contains("chatMore") || $0.contains("Copy chat") || $0.contains("Rename") }.joined(separator: " || "))")
    }

    /// L4 / L5 on the Dashboard (seeded synthetic chats): the
    /// Dashboard's chats button opens All chats in the panel, and a long-press on a row there opens the same menu.
    func testDashboardChatsMenu() throws {
        app = XCUIApplication()
        // A fresh synthetic library with seeded chats (a launch on its own holds no chats of the test above).
        app.launchArguments = ["-UITestLibrary", "-UITestLibraryFresh", "-UITestSeedChats", "-EmbedCPUOnly", "-StubAnswerModels", "apple", "-OpenDashboard"]
        app.launch()
        let dash = app.buttons["dashboard.chats"].firstMatch
        XCTAssertTrue(dash.waitForExistence(timeout: 30), "the Dashboard's chats button")
        label("L5", "dashboard chats button", dash)
        dash.tap()
        let header = app.staticTexts["ALL CHATS"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 15), "L5: All chats in the panel")
        Thread.sleep(forTimeInterval: 1.5)
        shot("L5-dashboard-allchats")
        let row = app.descendants(matching: .any).matching(identifier: "chatHistoryRow").firstMatch
        let target: XCUIElement = row.waitForExistence(timeout: 5) ? row : header
        print("FX3-LABEL L5 dashboard row found by id: \(row.exists) \(row.exists ? row.label : "")")
        let open = app.buttons["Open"]
        _ = target
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 1.0)   // the panel settles (a row re-resolved mid-move was lost)
            let r = app.buttons.matching(identifier: "chatHistoryRow").firstMatch
            if r.waitForExistence(timeout: 5) {
                let f = r.frame
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).press(forDuration: 1.2)
            }
            if open.waitForExistence(timeout: 4) { break }
        }
        let items = ["Open", "Rename", "Pin to entry…", "Change pin…", "Delete"].filter { app.buttons[$0].exists }
        print("FX3-LABEL L4 Dashboard's chats menu: \(items.joined(separator: " · "))")
        XCTAssertTrue(items.first == "Open" && items.contains("Rename") && items.contains("Delete")
                      && (items.contains("Pin to entry…") || items.contains("Change pin…")), "L4: the Dashboard's chats menu")
        shot("L4-dashboard-menu")
    }
}
