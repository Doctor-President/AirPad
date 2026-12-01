import XCTest

/// Sweep 2c · 6 fix-up (SF7) — 3.3 "··· › Merge into…" driven for real on the iPhone: a scratch entry with two notes
/// (`-VFMergeSetup`, Sample Library scratch), the second note's ··· menu › Merge into… › the first note; the merged note
/// holds both; the note's Undo puts both back. Prints `[MergeIntoUI] PASS|FAIL <row>` lines.
final class MergeIntoUI: XCTestCase {

    override func setUp() { continueAfterFailure = true }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private func row(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("[MergeIntoUI] \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        XCTAssertTrue(ok, name)
    }
    private func texts(_ app: XCUIApplication) -> [String] {
        app.textViews.allElementsBoundByIndex.compactMap { $0.value as? String }
    }

    func testMergeIntoAndUndo() throws {
        let app = XCUIApplication()
        var args = ["-UITestLibrary", "-UITestSampleLibrary", "-UITestLibraryFresh", "-EmbedCPUOnly", "-VFMergeSetup"]
        for k in ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model",
                  "entry.intro", "capture.title"] { args += ["-com.airpad.callouts.\(k)", "YES"] }
        app.launchArguments = args
        app.launch()

        let beta = app.textViews.containing(NSPredicate(format: "value CONTAINS 'Beta note line'")).firstMatch
        let betaView = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Beta note line'")).firstMatch
        row("the scratch entry opens with its two notes", betaView.waitForExistence(timeout: 40), "\(texts(app).count) text views")
        _ = beta
        shot(app, "merge-0-open")
        guard betaView.exists else { print(app.debugDescription); return }

        // The ··· of the note holding "Beta": the options button nearest above / beside its text.
        let betaY = betaView.frame.minY
        let options = app.buttons.matching(identifier: "entryOptions").allElementsBoundByIndex.filter { $0.isHittable }
        let mine = options.filter { $0.frame.minY <= betaY + 4 }.max { $0.frame.minY < $1.frame.minY }
        row("the second note has its ··· menu", mine != nil, "\(options.count) option buttons, note at y \(Int(betaY))")
        guard let mine else { print(app.debugDescription); return }
        mine.tap()
        let mergeInto = app.buttons["Merge into…"]
        row("··· › Merge into… is offered", mergeInto.waitForExistence(timeout: 5))
        shot(app, "merge-1-menu")
        guard mergeInto.exists else { print(app.debugDescription); return }
        mergeInto.tap()
        let target = app.buttons["Alpha note line."]
        row("… it lists the other note by its first line", target.waitForExistence(timeout: 5))
        shot(app, "merge-2-targets")
        guard target.exists else { print(app.debugDescription); return }
        target.tap()

        let merged = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Alpha note line' AND value CONTAINS 'Beta note line'")).firstMatch
        row("merged: one note holds both, the first note's text then the second's", merged.waitForExistence(timeout: 6), texts(app).joined(separator: " | "))
        let note = app.descendants(matching: .any)["itemMergeNote"]
        row("the note at the foot says so, with Undo", note.waitForExistence(timeout: 3) && app.buttons["itemMergeUndo"].exists)
        shot(app, "merge-3-merged")

        app.buttons["itemMergeUndo"].tap()
        let back = betaView.waitForExistence(timeout: 6)
        let alphaAlone = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Alpha note line' AND NOT (value CONTAINS 'Beta note line')")).firstMatch
        row("Undo: both notes back, each with its own text", back && alphaAlone.waitForExistence(timeout: 3), texts(app).joined(separator: " | "))
        shot(app, "merge-4-undone")
    }
}
