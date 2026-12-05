import XCTest

/// 2d · stage 7 · 7.4 — the driver = finger check (minimal; 7.5's `MapPhoneTouchUITests` is the full touch suite): real
/// synthesized drags on the Map (iPhone Simulator, the Release + PANBENCH bench build, Sample Library scratch), with the
/// app's `-MapPhoneDriveWatch YES` logging the camera's move each time the Map comes to rest. The run script compares those
/// moves with the driver's own flicks (`-MapPhoneDrive flicks`, the same speed and length): ± 2 pt per flick.
/// Env (from the run script, `TEST_RUNNER_` prefix): MAP = today | new; SPEED (pt/s, default 2600); DRAG (s, default 0.12).
final class MapPhoneFingerCheck: XCTestCase {
    func testFlicks() throws {
        let env = ProcessInfo.processInfo.environment
        let map = env["MAP"] ?? "new"
        let speed = Double(env["SPEED"] ?? "") ?? 2600
        let drag = Double(env["DRAG"] ?? "") ?? 0.12
        let app = XCUIApplication()
        app.launchArguments = ["-UITestLibrary", "-UITestSampleLibrary", "-EmbedCPUOnly", "-OpenMap", "-MapRenderer", map,
                               "-appearance.override", "dark", "-MapPhoneDriveWatch", "YES"]
        // the first-run callouts would sit over the Map and take the drags (the driver's launches pass the same keys)
        for k in ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model", "entry.intro",
                  "capture.title"] { app.launchArguments += ["-com.airpad.callouts.\(k)", "YES"] }
        app.launch()
        sleep(30)   // the Sample Library seeds into the scratch and the Map settles
        let w = app   // the app's own frame (a window query can match a zero-size pass-through window first)
        let size = app.frame.size
        XCTAssertGreaterThan(size.width, 100, "no app frame")
        let half = speed * drag / 2
        let dirs: [(CGFloat, CGFloat)] = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 0), (-1, 0), (0, 1), (0, -1)]
        for (dx, dy) in dirs {
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let a = w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.x - dx * half, dy: c.y - dy * half))
            let b = w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.x + dx * half, dy: c.y + dy * half))
            a.press(forDuration: 0.02, thenDragTo: b, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0)
            sleep(3)   // the coast settles and the watch logs the move
        }
    }
}
