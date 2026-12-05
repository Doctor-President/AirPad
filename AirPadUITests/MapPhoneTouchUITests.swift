import XCTest
import CoreFoundation

/// 2d · stage 7 · 7.5 — real synthesized touches on the Map, Today and New (design `sweep-2d/stage7-design.md` §3 batch C), on the
/// "CC 2d" Simulator, the Debug build, the Sample Library scratch (fresh). One Map per run (`TEST_RUNNER_MAP` = today | new;
/// `TEST_RUNNER_LOOK` = dark | light); the run script runs both and compares them (`build/runs/2d-s7-tools-ab/touch75.py`).
/// The same sequence on either Map: a slow drag (no coast), a tap on the orb nearest the middle (its card), the card swiped
/// down, the chrome's Select button → 2 orbs → Done, a pinch in and out, a flick (2600 pt/s × 0.12 s); New also runs Apple's
/// accessibility audit (as 6.4). After each step the app's hook reader dumps the camera, the card, the selection and the
/// haptics so far (`-MapHookReader YES -MapHapticsRecord YES`, Darwin notifications), and the driver's watch logs each lift's
/// drag phase and seeded release velocity (`-MapPhoneDriveWatch YES`). Lines prefixed `MAPTOUCHUI` are the steps (the
/// comparer reads them). Screenshots (the phone's chrome, at the overview and at titles) go to `TEST_RUNNER_SHOTS`.
final class MapPhoneTouchUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private var app = XCUIApplication()
    private var map = "new"
    private func out(_ s: String) { print("MAPTOUCHUI \(map) \(s)") }
    /// One reader dump, tagged in the test's log (the reader writes its lines in order: the comparer pairs them).
    private func dump(_ step: String) {
        out("step \(step)")
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("com.airpad.mapreader.dump" as CFString), nil, nil, true)
        usleep(400_000)
    }
    private func shot(_ name: String) {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SHOTS"], !dir.isEmpty else { return }
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let look = env["LOOK"] ?? "dark"
        try? png.write(to: URL(fileURLWithPath: "\(dir)/\(map)-\(look)-\(name).png"))
    }
    /// The Map's orbs on screen from one snapshot: New `mapOrb-<id>` (identifier), Today `node:<id>` (label).
    private func orbs() -> [(id: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var res: [(String, CGRect)] = []
        var stack: [XCUIElementSnapshot] = [root]
        while let n = stack.popLast() {
            stack.append(contentsOf: n.children)
            if n.identifier.hasPrefix("mapOrb-") { res.append((String(n.identifier.dropFirst(7)), n.frame)) }
            else if n.label.hasPrefix("node:") { res.append((String(n.label.dropFirst(5)), n.frame)) }
        }
        return res
    }
    /// Orbs whose centre sits in the open middle of the screen (clear of the chrome, the view buttons and the pill), nearest
    /// the middle first.
    private func middleOrbs() -> [(id: String, frame: CGRect)] {
        let size = app.frame.size, mid = CGPoint(x: size.width / 2, y: size.height / 2)
        return orbs().filter { o in
            let f = o.frame
            return f.width > 14 && f.width < 300 && f.midY > 200 && f.midY < size.height - 220 && f.midX > 50 && f.midX < size.width - 50
        }.sorted { hypot($0.frame.midX - mid.x, $0.frame.midY - mid.y) < hypot($1.frame.midX - mid.x, $1.frame.midY - mid.y) }
    }
    private func at(_ p: CGPoint) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)) }

    func testTouches() throws {
        let env = ProcessInfo.processInfo.environment
        map = env["MAP"] ?? "new"
        let look = env["LOOK"] ?? "dark"
        var args = ["-UITestLibrary", "-UITestSampleLibrary", "-UITestLibraryFresh", "-EmbedCPUOnly", "-OpenMap", "-NoMapDebugHUD",
                    "-MapRenderer", map, "-appearance.override", look, "-MapHookReader", "YES", "-MapHapticsRecord", "YES",
                    "-MapPhoneDriveWatch", "YES"]
        for k in ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model", "entry.intro",
                  "capture.title"] { args += ["-com.airpad.callouts.\(k)", "YES"] }
        app.launchArguments = args
        app.launch()
        let size = app.frame.size
        XCTAssertGreaterThan(size.width, 100, "the app's frame")
        var waited = 0
        while middleOrbs().isEmpty && waited < 90 { sleep(3); waited += 3 }
        sleep(8)   // the seed's settle; the Map comes to rest
        out("size \(Int(size.width))x\(Int(size.height)) orbs \(orbs().count) waited \(waited)")
        shot("overview")
        dump("start")
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)

        // 1. a slow drag: 100 pt/s (1.67 pt per 60 Hz frame, under the coast's launch threshold 2), held still at the end
        at(CGPoint(x: mid.x + 60, y: mid.y + 80)).press(forDuration: 0.05, thenDragTo: at(CGPoint(x: mid.x - 40, y: mid.y - 40)),
                                                          withVelocity: XCUIGestureVelocity(100), thenHoldForDuration: 0.3)
        sleep(2); dump("drag")

        // 2. tap the orb nearest the middle → its card
        let cands = middleOrbs()
        XCTAssertFalse(cands.isEmpty, "an orb in the middle")
        if let o = cands.first {
            out("tap \(o.id)")
            at(CGPoint(x: o.frame.midX, y: o.frame.midY)).tap()
            sleep(3); dump("tap")
            // 3. the card swiped down → closed
            let card = app.descendants(matching: .any).matching(identifier: "mapCard").firstMatch
            out("card exists \(card.waitForExistence(timeout: 4))")
            if card.exists {
                let f = card.frame
                at(CGPoint(x: f.midX, y: f.minY + min(60, f.height / 3))).press(forDuration: 0.05,
                    thenDragTo: at(CGPoint(x: f.midX, y: min(size.height - 10, f.minY + 420))), withVelocity: .fast, thenHoldForDuration: 0)
            }
            sleep(3); dump("swipe")
        }

        // 4. the chrome's Select button (the checkmark, left of "Menu") → 2 orbs → Done
        let menu = app.buttons["chrome.menu"].firstMatch
        if menu.waitForExistence(timeout: 5) {
            let m = menu.frame
            let sel = app.buttons.allElementsBoundByIndex.filter { $0.exists && abs($0.frame.midY - m.midY) < 6 && $0.frame.maxX <= m.minX + 2 }
                .max { $0.frame.minX < $1.frame.minX }
            out("selbutton \(sel != nil) '\(sel?.label ?? "")'")
            sel?.tap()
            sleep(2); dump("selectOn")
            let two = Array(middleOrbs().prefix(2))
            out("selecting \(two.map(\.id))")
            for o in two { at(CGPoint(x: o.frame.midX, y: o.frame.midY)).tap(); sleep(1) }
            sleep(1); dump("select2")
            let done = app.buttons["Done"].firstMatch
            if done.waitForExistence(timeout: 3) { done.tap() } else { out("no Done") }
            sleep(2); dump("selectDone")
        } else { out("no chrome.menu") }

        // 5. pinch in (fingers apart: the camera's scale falls, the titles show), then out again — on the window, the same on both
        // Maps (today's SpriteKit orb elements give XCUITest no hit point to pinch on); ×1.5 / ×0.67 keep clear of the 0.25 clamp
        // and keep a closing pinch's fingers off the chrome (a ×0.4 close put one on it: a one-finger pan on both Maps)
        let win = app.windows.firstMatch
        let pinchTarget = win.exists && win.frame.width > 100 ? win : app
        pinchTarget.pinch(withScale: 1.5, velocity: 1.5)
        sleep(3); dump("pinchIn")
        shot("titles")
        pinchTarget.pinch(withScale: 0.67, velocity: -1.5)
        sleep(3); dump("pinchOut")

        // 6. a flick (last: its coast carries the camera to the library's edge): 2600 pt/s over 312 pt (the driver's numbers), right to left, then the coast settles
        at(CGPoint(x: mid.x + 156, y: mid.y)).press(forDuration: 0.02, thenDragTo: at(CGPoint(x: mid.x - 156, y: mid.y)),
                                                     withVelocity: XCUIGestureVelocity(2600), thenHoldForDuration: 0)
        sleep(4); dump("flick")

        // 7. New only: Apple's audit, as 6.4 (description / trait issues on the Map's elements = 0)
        if map == "new" {
            var ours: [String: Int] = [:]
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait]) { issue in
                let id = issue.element?.identifier ?? ""
                if id.hasPrefix("mapOrb-") || id.hasPrefix("mapRegion-") || id == "mapMetal" {
                    ours[issue.auditType == .trait ? "trait" : "description", default: 0] += 1
                }
                return true
            }
            out("audit on the Map's elements \(ours)")
            XCTAssertEqual(ours["description", default: 0], 0)
            XCTAssertEqual(ours["trait", default: 0], 0)
        }
        out("end")
    }
}
