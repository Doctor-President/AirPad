import XCTest
import ObjectiveC

/// Chat remembers · the Claude walk-through (s66). A person's walk through T's check page (sittings 1 and 4) on the
/// Simulator, driven one step at a time from outside: this test is a remote control. It reads numbered commands from
/// `build/runs/s66/walk/cmd.txt` (one batch per sequence number), runs them on the real screen, and writes what it saw
/// to `build/runs/s66/walk/out.txt`, so the walker can look, decide, and take the next step without a rebuild.
/// Claude is the repo's stand-in (`scripts/cloud/standin.py` on 127.0.0.1:8790); the library is the Sample Library
/// scratch (`-SampleSeedDemo`), never the Simulator's own. Screenshots go to the walk folder (Sample Library only).
///
/// Run (needs WALK_DRIVER=1 in the runner's environment, so a plain test pass skips it):
///   TEST_RUNNER_WALK_DRIVER=1 xcodebuild test-without-building … -only-testing:AirPadUITests/ChatRemembersWalkUI/testDriver
///
/// cmd.txt: first line `#<seq>`, then one command a line:
///   launch <args…>            terminate · home · activate · wait <s>
///   tap <q> · longpress <q> · exists <q> · waitfor <q> <s> · label <q>   (q = id:<identifier> | btn:<label> | text:<label>
///                                                                         | any:<label> | has:<label part> | pt:<x>,<y>)
///   type <text> · drag <x1>,<y1> <x2>,<y2> (normalized) · swipeup/swipedown <q>
///   shot <name> · tree · texts
final class ChatRemembersWalkUI: XCTestCase {
    private static let dir: URL = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        // s67 — WALK_DIR (TEST_RUNNER_WALK_DIR) picks the run folder; s66's stays the default.
        let d = ProcessInfo.processInfo.environment["WALK_DIR"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("build/runs/s66/walk")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var app = XCUIApplication()
    private var out: [String] = []

    private func say(_ s: String) { out.append(s) }

    /// A missed query is a fact for the walker, not the end of the walk: log it and keep driving.
    override func record(_ issue: XCTIssue) { say("ISSUE \(issue.compactDescription)") }

    private func element(_ q: String) -> XCUIElement {
        let any = app.descendants(matching: .any)
        if q.hasPrefix("id:") { return any.matching(identifier: String(q.dropFirst(3))).firstMatch }
        if q.hasPrefix("btn:") { return app.buttons[String(q.dropFirst(4))].firstMatch }
        if q.hasPrefix("text:") { return app.staticTexts[String(q.dropFirst(5))].firstMatch }
        if q.hasPrefix("any:") { return any.matching(NSPredicate(format: "label == %@", String(q.dropFirst(4)))).firstMatch }
        if q.hasPrefix("has:") {
            // the lowest on screen (the latest) of those whose label holds the words
            let all = any.matching(NSPredicate(format: "label CONTAINS %@", String(q.dropFirst(4)))).allElementsBoundByIndex
            return all.filter { $0.exists && !$0.frame.isEmpty }.max(by: { $0.frame.minY < $1.frame.minY }) ?? all.first ?? any.matching(identifier: "__none__").firstMatch
        }
        return any.matching(NSPredicate(format: "label == %@ OR identifier == %@", q, q)).firstMatch
    }
    private func point(_ s: String) -> XCUICoordinate {
        let p = s.split(separator: ",").compactMap { Double($0) }
        return app.coordinate(withNormalizedOffset: CGVector(dx: p[0], dy: p[1]))
    }
    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        try? s.pngRepresentation.write(to: Self.dir.appendingPathComponent(name + ".png"))
        say("shot \(name).png")
    }
    /// Everything on screen with a label, an identifier or a value, from ONE snapshot (a query per element is minutes
    /// on the Map). `filter` keeps only lines holding those words (case-insensitive).
    private func texts(_ filter: String = "") {
        guard let root = try? app.snapshot() else { say("NO SNAPSHOT"); return }
        let screen = root.frame
        func walk(_ e: XCUIElementSnapshot) {
            let f = e.frame
            let l = e.label, i = e.identifier, v = (e.value as? String) ?? ""
            if !f.isEmpty, f.intersects(screen), !(l.isEmpty && i.isEmpty && v.isEmpty) {
                let t: String
                switch e.elementType {
                case .button: t = "BTN"; case .staticText: t = "TXT"; case .textField, .textView: t = "FLD"
                case .image: t = "IMG"; case .cell: t = "CELL"; case .other: t = "OTH"; case .switch: t = "SW"
                case .menuItem: t = "MENU"; case .alert: t = "ALERT"; case .navigationBar: t = "NAV"
                default: t = "T\(e.elementType.rawValue)"
                }
                let line = "\(t) (\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))) id=\(i) label=\(l.replacingOccurrences(of: "\n", with: "⏎"))\(v.isEmpty ? "" : " value=\(v)")\(e.isSelected ? " [sel]" : "")\(e.isEnabled ? "" : " [disabled]")"
                if filter.isEmpty || line.localizedCaseInsensitiveContains(filter) { say(line) }
            }
            e.children.forEach(walk)
        }
        walk(root)
    }

    private func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts[0], arg = parts.count > 1 ? parts[1] : ""
        switch cmd {
        case "launch":
            app = XCUIApplication()
            app.launchArguments = arg.split(separator: " ").map { String($0).replacingOccurrences(of: "\u{00A0}", with: " ") }
            app.launch(); say("launched")
        case "attach":   // fx3 notice — drive the app as installed and running (a Release build launched by simctl)
            app = XCUIApplication(bundleIdentifier: "com.doctorpresident.airpad"); app.activate(); say("attached")
        case "terminate": app.terminate(); say("terminated")
        case "home": XCUIDevice.shared.press(.home); say("home")
        case "activate": app.activate(); say("activated")
        case "wait": Thread.sleep(forTimeInterval: Double(arg) ?? 1)
        case "tap":
            if arg.hasPrefix("pt:") { point(String(arg.dropFirst(3))).tap(); say("tapped \(arg)"); break }
            let e = element(arg)
            if e.waitForExistence(timeout: 5) {
                let f = e.frame, l = e.label
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
                say("tapped \(arg) (\(l)) at \(Int(f.midX)),\(Int(f.midY))")
            } else { say("MISSING \(arg)") }
        case "longpress":
            let e = element(arg)
            if e.waitForExistence(timeout: 5) { e.press(forDuration: 1.2); say("longpressed \(arg)") } else { say("MISSING \(arg)") }
        case "exists": say("\(arg) exists=\(element(arg).exists)")
        case "label":
            let e = element(arg); say("\(arg) exists=\(e.exists) label=\(e.label) value=\((e.value as? String) ?? "") frame=\(e.frame.integral)")
        case "waitfor":
            let p = arg.split(separator: " ").map(String.init)
            let ok = element(p[0]).waitForExistence(timeout: Double(p.count > 1 ? p[1] : "20") ?? 20)
            say("waitfor \(p[0]) → \(ok)")
        case "type":
            app.typeText(arg.replacingOccurrences(of: "\\n", with: "\n")); say("typed")
        case "drag":
            let p = arg.split(separator: " ").map(String.init)
            point(p[0]).press(forDuration: 0.1, thenDragTo: point(p[1])); say("dragged")
        case "swipeup": element(arg).swipeUp(); say("swiped up")
        case "swipedown": element(arg).swipeDown(); say("swiped down")
        case "shot": shot(arg)
        case "texts": texts(arg)
        case "tree": say(app.debugDescription)
        default: say("UNKNOWN \(cmd)")
        }
    }

    /// fx3 notice — the app never idles, so every query waited for quiescence (minutes): skip that wait.
    static func skipQuiescence() {
        guard let cls = NSClassFromString("XCUIApplicationProcess") else { return }
        let one: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let two: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        if let m = class_getInstanceMethod(cls, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:")) {
            method_setImplementation(m, imp_implementationWithBlock(one))
        }
        if let m = class_getInstanceMethod(cls, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")) {
            method_setImplementation(m, imp_implementationWithBlock(two))
        }
    }

    func testDriver() throws {
        guard ProcessInfo.processInfo.environment["WALK_DRIVER"] == "1" else { throw XCTSkip("the walk driver runs only with WALK_DRIVER=1") }
        continueAfterFailure = true
        if ProcessInfo.processInfo.environment["WALK_FAST"] == "1" { Self.skipQuiescence() }
        let cmdURL = Self.dir.appendingPathComponent("cmd.txt"), outURL = Self.dir.appendingPathComponent("out.txt")
        var lastSeq = (try? String(contentsOf: cmdURL, encoding: .utf8))?.split(separator: "\n").first.map(String.init) ?? ""
        try? "#ready \(lastSeq)\n".write(to: outURL, atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["WALK_MINUTES"] ?? "170")! * 60)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            guard let s = try? String(contentsOf: cmdURL, encoding: .utf8) else { continue }
            let lines = s.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let seq = lines.first, seq.hasPrefix("#"), seq != lastSeq else { continue }
            lastSeq = seq
            if seq == "#quit" { break }
            out = []
            for l in lines.dropFirst() where !l.trimmingCharacters(in: .whitespaces).isEmpty { run(l) }
            try? (["\(seq) done"] + out).joined(separator: "\n").write(to: outURL, atomically: true, encoding: .utf8)
        }
    }
}
