#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

/// 2d · stage 6 · 6.0 — the bridge spike (`-MapA11ySpike`, with `-OpenMap -UITestLibraryFresh -MapRenderer new`; Mac).
/// A stub container on New's view (a heading, two buttons with custom actions, a "Regions" rotor), read back from the
/// AppKit side in-process (the NSWindow's accessibility children, down to the Map), to learn what Mac Catalyst passes to
/// macOS accessibility: the elements, their frames (and which getter it reads), the heading trait, the custom actions,
/// the custom rotor. Design `sweep-2d/stage6-design.md` §2f, §8.
/// Since 6.0 the view's `accessibilityElements` / (6.1) `accessibilityCustomRotors` getters are the tree's, so the stub's
/// setters no longer take: the spike is a record (answer in `stage6-log.md`); `MapA11yAppKit` stays for row 12.
/// 2d · stage 6 — what macOS accessibility is handed for a UIKit view, read in-process from the AppKit side (the app's
/// NSWindow's accessibility children, walked down to the element whose identifier is given). No trust needed (the app
/// reads its own objects); the outside walk through the AX API is window H's (`axmap.swift`).
@MainActor
enum MapA11yAppKit {
    struct Node { var obj: NSObject; var cls: String; var role: String; var roleDescription: String; var label: String
                  var value: String; var ident: String; var frame: CGRect? }
    static let selChildren = NSSelectorFromString("accessibilityChildren")
    static let selAttr = NSSelectorFromString("accessibilityAttributeValue:")
    static func str(_ o: NSObject, _ key: String) -> String? {
        guard o.responds(to: NSSelectorFromString(key)) else { return nil }
        let x = o.value(forKey: key)
        if let s = x as? String { return s }
        if let s = x as? NSAttributedString { return s.string }
        return x.map { "\($0)" }
    }
    static func legacy(_ o: NSObject, _ attr: String) -> Any? {
        guard o.responds(to: selAttr) else { return nil }
        return o.perform(selAttr, with: attr)?.takeUnretainedValue()
    }
    static func children(_ o: NSObject) -> [NSObject] {
        if o.responds(to: selChildren), let c = o.value(forKey: "accessibilityChildren") as? [NSObject], !c.isEmpty { return c }
        return (legacy(o, "AXChildren") as? [NSObject]) ?? []
    }
    static func node(_ o: NSObject) -> Node {
        var f: CGRect?
        if o.responds(to: NSSelectorFromString("accessibilityFrame")), let v = o.value(forKey: "accessibilityFrame") as? NSValue { f = v.cgRectValue }
        return Node(obj: o, cls: String(describing: type(of: o)),
                    role: str(o, "accessibilityRole") ?? (legacy(o, "AXRole") as? String) ?? "-",
                    roleDescription: str(o, "accessibilityRoleDescription") ?? (legacy(o, "AXRoleDescription") as? String) ?? "-",
                    label: str(o, "accessibilityLabel") ?? (legacy(o, "AXDescription") as? String) ?? "-",
                    value: str(o, "accessibilityValue") ?? "-",
                    ident: str(o, "accessibilityIdentifier") ?? (legacy(o, "AXIdentifier") as? String) ?? "-", frame: f)
    }
    static func describe(_ n: Node) -> String {
        "\(n.cls) role=\(n.role) rd=\(n.roleDescription) label=\(n.label) value=\(n.value) id=\(n.ident) frame=\(n.frame.map { "\($0)" } ?? "?")"
    }
    /// Walk from the window; the first element with `identifier` (or labelled "Map" below the top), its children, its rotors.
    static func read(identifier: String) -> (map: Node?, children: [Node], rotors: String, visited: Int, path: [String]) {
        guard let win = MacWindowChrome.nsWindow else { return (nil, [], "-", 0, []) }
        var visited = 0, found: NSObject?, path: [String] = []
        func walk(_ o: NSObject, _ depth: Int, _ trail: [String]) {
            guard found == nil, depth < 40, visited < 8000 else { return }
            visited += 1
            let ident = str(o, "accessibilityIdentifier") ?? (legacy(o, "AXIdentifier") as? String) ?? ""
            let t = trail + [String(describing: type(of: o)) + (ident.isEmpty ? "" : "#\(ident)")]
            if ident == identifier { found = o; path = t; return }
            for c in children(o) { walk(c, depth + 1, t) }
        }
        walk(win, 0, [])
        guard let m = found else { return (nil, [], "-", visited, []) }
        var rotors = "-"
        if m.responds(to: NSSelectorFromString("accessibilityCustomRotors")) {
            let r = m.value(forKey: "accessibilityCustomRotors") as? [NSObject] ?? []
            rotors = "modern \(r.count): \(r.map { str($0, "label") ?? "\($0)" })"
        }
        if let lr = legacy(m, "AXCustomRotors") as? [NSObject] { rotors += " · legacy \(lr.count)" }
        return (node(m), children(m).map(node), rotors, visited, path)
    }
}

@MainActor
enum MapA11ySpike {
    final class StubElement: UIAccessibilityElement {
        static var reads: [String: Int] = [:]
        var box: CGRect = .zero
        weak var host: UIView?
        override var accessibilityFrameInContainerSpace: CGRect {
            get { Self.reads["accessibilityFrameInContainerSpace", default: 0] += 1; return box }
            set {}
        }
        override var accessibilityFrame: CGRect {
            get {
                Self.reads["accessibilityFrame", default: 0] += 1
                guard let host else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(box, in: host)
            }
            set {}
        }
        override func accessibilityActivate() -> Bool { Self.reads["activate:" + (accessibilityLabel ?? ""), default: 0] += 1; return true }
    }

    static func run() async -> String {
        guard let v = MapHost.debugCurrent as? MapMetalView else { return "[MapA11ySpike] FAIL — not on the new Map" }
        var lines: [String] = []
        func info(_ s: String) { lines.append("INFO " + s) }
        v.isAccessibilityElement = false
        v.accessibilityLabel = "Map"
        v.accessibilityContainerType = .semanticGroup
        func el(_ label: String, _ id: String, _ box: CGRect, header: Bool) -> StubElement {
            let e = StubElement(accessibilityContainer: v)
            e.accessibilityLabel = label; e.accessibilityIdentifier = id; e.box = box; e.host = v
            e.accessibilityTraits = header ? .header : .button
            if !header {
                e.accessibilityValue = "Spike Region"
                e.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Open") { _ in StubElement.reads["action:Open"] = 1; return true },
                                                UIAccessibilityCustomAction(name: "Select") { _ in StubElement.reads["action:Select"] = 1; return true }]
            }
            return e
        }
        let h = el("Spike Region", "spikeRegion", CGRect(x: 20, y: 20, width: 120, height: 30), header: true)
        let a = el("Spike Orb A", "spikeOrbA", CGRect(x: 60, y: 80, width: 40, height: 40), header: false)
        let b = el("Spike Orb B", "spikeOrbB", CGRect(x: 140, y: 80, width: 40, height: 40), header: false)
        v.accessibilityElements = [h, a, b]
        v.accessibilityCustomRotors = [UIAccessibilityCustomRotor(name: "Regions") { _ in
            StubElement.reads["rotor"] = (StubElement.reads["rotor"] ?? 0) + 1
            return UIAccessibilityCustomRotorItemResult(targetElement: h, targetRange: nil)
        }]
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
        try? await Task.sleep(nanoseconds: 500_000_000)
        info("UIKit side: count \(v.accessibilityElementCount()) · container frame \(v.accessibilityFrame) · window \(v.window.map { "\($0.frame)" } ?? "none")")
        info("UIKit side: A's accessibilityFrame \(a.accessibilityFrame) (box \(a.box) in the view)")
        StubElement.reads = [:]

        // The AppKit side.
        guard let win = MacWindowChrome.nsWindow else { info("no NSWindow"); return head(lines) }
        let selChildren = NSSelectorFromString("accessibilityChildren")
        let selAttr = NSSelectorFromString("accessibilityAttributeValue:")
        func str(_ o: NSObject, _ key: String) -> String? {
            guard o.responds(to: NSSelectorFromString(key)) else { return nil }
            let x = o.value(forKey: key)
            if let s = x as? String { return s }
            if let s = x as? NSAttributedString { return s.string }
            return x.map { "\($0)" }
        }
        func legacy(_ o: NSObject, _ attr: String) -> Any? {
            guard o.responds(to: selAttr) else { return nil }
            return o.perform(selAttr, with: attr)?.takeUnretainedValue()
        }
        func children(_ o: NSObject) -> [NSObject] {
            if o.responds(to: selChildren), let c = o.value(forKey: "accessibilityChildren") as? [NSObject], !c.isEmpty { return c }
            return (legacy(o, "AXChildren") as? [NSObject]) ?? []
        }
        func frame(_ o: NSObject) -> String {
            if o.responds(to: NSSelectorFromString("accessibilityFrame")), let v = o.value(forKey: "accessibilityFrame") as? NSValue { return "\(v.cgRectValue)" }
            return "?"
        }
        func describe(_ o: NSObject) -> String {
            let cls = String(describing: type(of: o))
            let role = str(o, "accessibilityRole") ?? (legacy(o, "AXRole") as? String) ?? "-"
            let rd = str(o, "accessibilityRoleDescription") ?? (legacy(o, "AXRoleDescription") as? String) ?? "-"
            let label = str(o, "accessibilityLabel") ?? (legacy(o, "AXDescription") as? String) ?? "-"
            let value = str(o, "accessibilityValue") ?? "-"
            let ident = str(o, "accessibilityIdentifier") ?? (legacy(o, "AXIdentifier") as? String) ?? "-"
            return "\(cls) role=\(role) rd=\(rd) label=\(label) value=\(value) id=\(ident) frame=\(frame(o))"
        }
        // Walk; find the Map (id mapMetal / label Map) and the stub's labels.
        var visited = 0, mapNode: NSObject?, path: [String] = []
        var stubHits: [String] = []
        func walk(_ o: NSObject, _ depth: Int, _ trail: [String]) {
            guard depth < 40, visited < 6000 else { return }
            visited += 1
            let ident = str(o, "accessibilityIdentifier") ?? (legacy(o, "AXIdentifier") as? String) ?? ""
            let label = str(o, "accessibilityLabel") ?? ""
            let t = trail + [String(describing: type(of: o)) + (ident.isEmpty ? "" : "#\(ident)")]
            if mapNode == nil, ident == "mapMetal" || (label == "Map" && depth > 2) { mapNode = o; path = t }
            if label.hasPrefix("Spike") { stubHits.append("\(label) at depth \(depth): \(describe(o))") }
            for c in children(o) { walk(c, depth + 1, t) }
        }
        let t0 = CACurrentMediaTime()
        walk(win, 0, [])
        info(String(format: "AppKit walk: %d nodes in %.0f ms from %@", visited, (CACurrentMediaTime() - t0) * 1000, String(describing: type(of: win))))
        info("AppKit side: window children \(children(win).map { String(describing: type(of: $0)) })")
        info("getter reads during the walk: \(StubElement.reads)")
        // Other ways in: the window's legacy AXChildren, its content view's NSView tree (each view's accessibility
        // children), NSApp's children.
        info("window legacy AXChildren: \((legacy(win, "AXChildren") as? [NSObject])?.map { String(describing: type(of: $0)) } ?? [])")
        if mapNode == nil, let cv = win.value(forKey: "contentView") as? NSObject {
            var views: [String] = []
            func vwalk(_ o: NSObject, _ d: Int) {
                guard d < 12, views.count < 200 else { return }
                let cls = String(describing: type(of: o))
                let kids = children(o)
                views.append("\(String(repeating: " ", count: d))\(cls) axKids=\(kids.count) role=\(str(o, "accessibilityRole") ?? "-")")
                if mapNode == nil { visited = 0; walk(o, 0, ["\(cls)"]) }
                for sv in (o.value(forKey: "subviews") as? [NSObject]) ?? [] { vwalk(sv, d + 1) }
            }
            vwalk(cv, 0)
            for l in views.prefix(40) { info("view: " + l) }
        }
        if mapNode == nil, let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject {
            info("NSApp children: \(children(app).map { String(describing: type(of: $0)) })")
            visited = 0; walk(app, 0, ["NSApp"])
            let focused = app.responds(to: NSSelectorFromString("accessibilityFocusedUIElement")) ? app.value(forKey: "accessibilityFocusedUIElement") as? NSObject : nil
            info("NSApp focused element: \(focused.map { describe($0) } ?? "none")")
        }
        info("getter reads after the other ways: \(StubElement.reads) · stub labels seen \(stubHits.count)")
        for s in stubHits.prefix(6) { info(s) }
        guard let m = mapNode else {
            lines.append("RESULT the Map was not found on the AppKit side (walked \(visited) nodes); stub labels seen: \(stubHits.count)")
            for s in stubHits { info(s) }
            return head(lines)
        }
        lines.append("RESULT Map found: \(describe(m))")
        info("path: " + path.suffix(8).joined(separator: " › "))
        let kids = children(m)
        lines.append("RESULT Map's AppKit children: \(kids.count) (UIKit: 3)")
        for k in kids {
            info("child: " + describe(k))
            let names = (k.responds(to: NSSelectorFromString("accessibilityAttributeNames")) ? k.value(forKey: "accessibilityAttributeNames") as? [String] : nil) ?? []
            info("  attribute names: \(names.joined(separator: ","))")
            let actions = (k.responds(to: NSSelectorFromString("accessibilityActionNames")) ? k.value(forKey: "accessibilityActionNames") as? [String] : nil) ?? []
            info("  action names: \(actions.joined(separator: ","))")
            if k.responds(to: NSSelectorFromString("accessibilityCustomActions")), let ca = k.value(forKey: "accessibilityCustomActions") as? [NSObject] {
                info("  custom actions: \(ca.map { str($0, "name") ?? "\($0)" })")
            }
            for attr in ["AXCustomActions", "AXHeading", "AXSubrole", "AXTitle", "AXHelp"] {
                if let x = legacy(k, attr) { info("  \(attr) = \(x)") }
            }
        }
        // the rotor: on the Map, and on its window / parents
        for (name, o) in [("map", m), ("window", win)] {
            var r: Any? = nil
            if o.responds(to: NSSelectorFromString("accessibilityCustomRotors")) { r = o.value(forKey: "accessibilityCustomRotors") }
            let lr = legacy(o, "AXCustomRotors")
            info("rotors on \(name): modern \(String(describing: r)) · legacy \(String(describing: lr))")
            let names = (o.responds(to: NSSelectorFromString("accessibilityAttributeNames")) ? o.value(forKey: "accessibilityAttributeNames") as? [String] : nil) ?? []
            info("  \(name) attribute names: \(names.joined(separator: ","))")
        }
        info("getter reads after the reads: \(StubElement.reads)")
        // frames: does a box change reach the AppKit side with no rebuild?
        if let ka = kids.first(where: { (str($0, "accessibilityLabel") ?? "") == "Spike Orb A" }) {
            let before = frame(ka)
            a.box = a.box.offsetBy(dx: 25, dy: 10)
            info("live frame: A before \(before) · after moving its box by (25, 10) with no rebuild \(frame(ka))")
            // activation
            let press = NSSelectorFromString("accessibilityPerformPress")
            if ka.responds(to: press) { _ = ka.perform(press); info("accessibilityPerformPress on A → reads \(StubElement.reads)") }
        }
        return head(lines)
    }
    static func head(_ lines: [String]) -> String { (["[MapA11ySpike] PASS — spike done (no verdict: read the RESULT lines)"] + lines).joined(separator: "\n") }
}
#endif
