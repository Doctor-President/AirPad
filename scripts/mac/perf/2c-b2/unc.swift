// unc — list (and with "press", AX-press "Ignore" on) UserNotificationCenter alerts (system crash dialogs covering the screen).
import AppKit
import ApplicationServices
func a(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
let press = CommandLine.arguments.contains("press")
var pressOK = false
for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.UserNotificationCenter") {
  let ax = AXUIElementCreateApplication(app.processIdentifier)
  let wins = (a(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
  print("UNC pid \(app.processIdentifier) windows \(wins.count)")
  func walk(_ e: AXUIElement, _ d: Int) {
    let role = a(e, kAXRoleAttribute) as? String ?? "", t = a(e, kAXTitleAttribute) as? String ?? "", v = a(e, kAXValueAttribute) as? String ?? ""
    if role == "AXStaticText" { print("  text: \(v.prefix(80))") }
    if role == "AXButton" { print("  button: \(t)"); if press && pressOK && t == "Ignore" { print("  press → \(AXUIElementPerformAction(e, kAXPressAction as CFString).rawValue)") } }
    guard d < 12 else { return }; ((a(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).forEach { walk($0, d + 1) }
  }
  for w in wins {
    // only a crash report ("… quit unexpectedly.") is dismissed; anything else is listed and left alone
    var crash = false
    func scan(_ e: AXUIElement, _ d: Int) { if ((a(e, kAXValueAttribute) as? String) ?? "").contains("quit unexpectedly") { crash = true }; guard d < 12 else { return }; ((a(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).forEach { scan($0, d + 1) } }
    scan(w, 0); if !crash && press { print("  not a crash report: left alone") }
    pressOK = crash; walk(w, 0)
  }
}
