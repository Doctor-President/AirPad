import XCTest

/// 2d · stage 6 · 6.4 — the outside walk on the iPhone Simulator (design `sweep-2d/stage6-design.md` §4b): XCUITest reads the
/// New Map's accessibility tree out of process (an assistive client: the iOS tree is built only for one). The Map's container
/// (`mapMetal`) children, read from ONE snapshot in the tree's own order (not `allElementsBoundByIndex`, memory
/// `xcuitest-a11y-order-not-screen-order`), against the DEBUG probes: `mapA11yProbe` (the order the app built, JSON ids) and
/// `mapA11yProbeFrames` (each element's live accessibilityFrame, read when asked). Then `performAccessibilityAudit()`:
/// description / trait issues on the Map's elements must be 0; hit-region and contrast are listed (INFO).
/// Lines prefixed `MAPA11YUI` are the result (the runner greps them). Sample Library scratch only.
final class MapA11yUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    func testOutsideWalk() throws {
        let app = XCUIApplication()
        var args = ["-UITestLibrary", "-UITestSampleLibrary", "-UITestLibraryFresh", "-EmbedCPUOnly", "-OpenMap", "-NoMapDebugHUD",
                    "-MapRenderer", "new", "-MapA11yProbe", "YES", "-MapA11yProbeFrames", "YES"]
        for k in ["view.buttons", "map.intro", "librarian.intro", "librarian.sample", "librarian.mode", "librarian.model", "entry.intro", "capture.title"] {
            args += ["-com.airpad.callouts.\(k)", "YES"]
        }
        app.launchArguments = args
        app.launch()
        func out(_ s: String) { print("MAPA11YUI \(s)") }
        let map = app.descendants(matching: .any).matching(identifier: "mapMetal").firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 90), "the New Map's container")
        sleep(10)   // the Map settles (rest)

        func walk(_ label: String) throws {
            let snap = try map.snapshot()
            let kids = snap.children
            let ids = kids.map(\.identifier).filter { $0.hasPrefix("mapOrb-") || $0.hasPrefix("mapRegion-") }
                .map { $0.hasPrefix("mapOrb-") ? "o:" + $0.dropFirst(7) : "r:" + $0.dropFirst(10) }
            // the probes' values through a query (a snapshot's children carry no value here)
            let probe = app.descendants(matching: .any).matching(identifier: "mapA11yProbe").firstMatch.value as? String ?? ""
            let want = (try? JSONSerialization.jsonObject(with: Data(probe.utf8))) as? [String] ?? []
            let framesJSON = app.descendants(matching: .any).matching(identifier: "mapA11yProbeFrames").firstMatch.value as? String ?? ""
            let frames = (try? JSONSerialization.jsonObject(with: Data(framesJSON.utf8))) as? [String: [Double]] ?? [:]
            var worst = 0.0, checked = 0, missing = 0
            for k in kids where k.identifier.hasPrefix("mapOrb-") || k.identifier.hasPrefix("mapRegion-") {
                guard let f = frames[k.identifier], f.count == 4 else { missing += 1; continue }
                let r = k.frame
                worst = max(worst, abs(r.minX - f[0]), abs(r.minY - f[1]), abs(r.width - f[2]), abs(r.height - f[3]))
                checked += 1
            }
            let orbs = ids.filter { $0.hasPrefix("o:") }.count, heads = ids.count - orbs
            let roles = Dictionary(grouping: kids.filter { $0.identifier.hasPrefix("map") }, by: { "\($0.elementType.rawValue)" }).mapValues(\.count)
            out("\(label) children \(kids.count) · orbs \(orbs) · headings \(heads) · probe \(want.count) · order equal \(ids == want) · frames checked \(checked) missing \(missing) worst \(String(format: "%.3f", worst)) pt · types \(roles)")
            let headers = kids.filter { $0.identifier.hasPrefix("mapRegion-") }
            out("\(label) first ids \(ids.prefix(4)) · headings with a label \(headers.filter { !$0.label.isEmpty }.count)/\(headers.count)")
            XCTAssertFalse(ids.isEmpty, "\(label): elements")
            XCTAssertEqual(ids, want, "\(label): the walk's order = the probe's")
            XCTAssertEqual(missing, 0, "\(label): every element has a probe frame")
            XCTAssertLessThanOrEqual(worst, 1.0, "\(label): frames ±1 pt")
        }
        try walk("rest")
        // a pan, then rest: the tree follows
        let start = map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4)))
        sleep(4)
        try walk("after-pan")

        // the audit (Apple's): our elements' description / trait issues must be 0
        var counts: [String: Int] = [:], ours: [String: Int] = [:], notes: [String] = []
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion, .contrast]) { issue in
            let t: String
            switch issue.auditType {
            case .sufficientElementDescription: t = "description"
            case .trait: t = "trait"
            case .hitRegion: t = "hitRegion"
            case .contrast: t = "contrast"
            default: t = "other"
            }
            counts[t, default: 0] += 1
            let id = issue.element?.identifier ?? ""
            if id.hasPrefix("mapOrb-") || id.hasPrefix("mapRegion-") || id == "mapMetal" {
                ours[t, default: 0] += 1
                if notes.count < 12 { notes.append("\(t) \(id.prefix(18)) \(issue.compactDescription)") }
            }
            return true   // listed here, not failed by XCTest
        }
        out("audit all \(counts) · on the Map's elements \(ours)")
        for n in notes { out("audit · \(n)") }
        XCTAssertEqual(ours["description", default: 0], 0, "description issues on the Map's elements")
        XCTAssertEqual(ours["trait", default: 0], 0, "trait issues on the Map's elements")
    }
}
