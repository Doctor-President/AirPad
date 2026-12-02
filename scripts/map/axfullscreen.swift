// axfullscreen <pid> [on|off|get] — 2d stage 0: put the isolated copy's main window into (or out of) macOS full screen
// through Accessibility (AXFullScreen), the state T uses the Map in. Prints "fullscreen <0|1> window x,y w×h" after.
// Needs Accessibility: run it inside an axrun.sh job (T's Terminal helper), never from a background session.
import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count >= 2, let pid = pid_t(args[1]) else { print("usage: axfullscreen <pid> [on|off|get]"); exit(2) }
let want = args.count > 2 ? args[2] : "get"
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 3)
func a(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let pv = a(e, kAXPositionAttribute) { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
    if let sv = a(e, kAXSizeAttribute) { AXValueGetValue(sv as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
guard let wins = a(app, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty else { print("no window"); exit(1) }
// the main window = the largest one (sheets / panels are smaller)
let win = wins.max { frame($0).width * frame($0).height < frame($1).width * frame($1).height }!
func state() -> Bool { (a(win, "AXFullScreen") as? Bool) ?? false }
if want == "on" || want == "off" {
    let target = want == "on"
    if state() != target {
        let r = AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, (target ? kCFBooleanTrue : kCFBooleanFalse)!)
        if r != .success { print("set AXFullScreen failed: \(r.rawValue)"); exit(1) }
        for _ in 0..<40 { usleep(100_000); if state() == target { break } }   // the space animation
        usleep(1_500_000)   // let the window settle at its new size
    }
}
let f = frame(win)
print("fullscreen \(state() ? 1 : 0) window \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))")
