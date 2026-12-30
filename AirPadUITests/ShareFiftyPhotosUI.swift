import XCTest

/// Fix-up 3 (1.1) — 50 full-size photos shared from Photos into AirPad as ONE entry, through the real share extension.
/// Setup and runner: `scripts/share/run_share.sh` (50 synthetic 12-MP photos with EXIF times 10:01…10:50 added to the
/// Simulator's Photos with `simctl addmedia`; AirPad installed, Quick save off = AirPad's own sheet). The test selects the
/// first SHARE_COUNT of them in order in Photos, shares to AirPad, waits for staging, saves; the extension (DEBUG) writes
/// its memory to `AirPad/share-mem.log` in the App Group, which the runner prints. SHARE_EXPECT_HIDDEN=1: AirPad missing
/// from the share sheet is the expected result. SHARE_DUMP=1 writes the AX trees to /tmp.
final class ShareFiftyPhotosUI: XCTestCase {
    override func setUp() { continueAfterFailure = true }   // a slow Simulator can time out one AX query; carry on and count

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }

    private func dump(_ app: XCUIApplication, _ name: String) {
        guard ProcessInfo.processInfo.environment["SHARE_DUMP"] == "1" else { return }
        try? app.debugDescription.write(toFile: "/tmp/share-tree-\(name).txt", atomically: true, encoding: .utf8)
    }

    private var count: Int { Int(ProcessInfo.processInfo.environment["SHARE_COUNT"] ?? "") ?? 50 }

    func testShareFiftyPhotos() {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        sleep(3)
        // First-run sheets ("What's New", "Continue").
        for label in ["Continue", "Not Now", "OK"] where photos.buttons[label].exists { photos.buttons[label].tap(); sleep(1) }
        let select = photos.buttons["Select"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 15), "Photos' Select button")
        // Scroll to the top (oldest first), swiping the scroll view itself (a swipe on the app does not scroll it).
        let grid = photos.scrollViews["content_scroll_view"].firstMatch
        for _ in 0..<4 { grid.swipeDown(velocity: .fast) }
        sleep(1)
        dump(photos, "zoomed")
        select.tap()
        sleep(1)
        dump(photos, "select")
        var picked = 0
        // The grid's images are accessibility info elements (not "hittable"): tap the centre of each one's frame.
        let visibleBand: ClosedRange<CGFloat> = 140...770
        for i in 1...count {
            let cell = photos.images.matching(NSPredicate(format: "label BEGINSWITH %@", String(format: "Photo, December 01, 10:%02d", i))).firstMatch   // the label has a narrow no-break space before "AM"
            var tries = 0
            func onScreen() -> Bool { cell.exists && visibleBand.contains(cell.frame.midY) }
            while !onScreen() && tries < 20 {
                if cell.exists && cell.frame.midY < visibleBand.lowerBound { grid.swipeDown(velocity: .slow) }
                else { grid.swipeUp(velocity: .slow) }
                tries += 1
            }
            guard onScreen() else { NSLog("[ShareFifty] photo %d not found (exists=%@ y=%.0f)", i, cell.exists ? "y" : "n", cell.frame.midY); break }
            photos.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: cell.frame.midX, dy: cell.frame.midY)).tap()
            picked += 1
        }
        let shown = photos.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show Selected'")).firstMatch
        NSLog("[ShareFifty] picked=%d photos says: %@", picked, shown.exists ? shown.label : "-")
        shot(photos, "photos-selected")
        let share = photos.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "Share")
        share.tap()
        sleep(3)
        shot(photos, "share-sheet")
        dump(photos, "sharesheet")
        let airpad = photos.descendants(matching: .any).matching(NSPredicate(format: "label == 'AirPad'")).firstMatch
        let offered = airpad.waitForExistence(timeout: 10)
        NSLog("[ShareFifty] airpadOffered=%@ count=%d", offered ? "YES" : "NO", picked)
        guard offered else {
            if ProcessInfo.processInfo.environment["SHARE_EXPECT_HIDDEN"] == "1" { return }   // the control
            XCTFail("AirPad isn't in the share sheet for \(picked) photos"); return
        }
        airpad.tap()
        let save = photos.buttons["share.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 60), "AirPad's own sheet")
        // Wait for the staging (the summary line reads "<n> items, saved together.").
        let summary = photos.staticTexts.matching(NSPredicate(format: "label CONTAINS 'saved together' OR label == 'A photo.'")).firstMatch
        let staged = summary.waitForExistence(timeout: 90)
        NSLog("[ShareFifty] sheet summary=%@", staged ? summary.label : "(not staged)")
        shot(photos, "airpad-sheet")
        save.tap()
        sleep(4)
        shot(photos, "after-save")
    }
}
