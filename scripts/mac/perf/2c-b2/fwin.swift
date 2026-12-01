// fwin close <title> — AX-press the close button of the Finder window with that title (our scratch windows only).
import AppKit
import ApplicationServices
func a(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
let title = CommandLine.arguments[2]
guard let f = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { print("no Finder"); exit(1) }
let ax = AXUIElementCreateApplication(f.processIdentifier); var n = 0
for w in (a(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] where (a(w, kAXTitleAttribute) as? String) == title {
  if let b = a(w, kAXCloseButtonAttribute) { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString); n += 1 }
}
print("closed \(n) Finder window(s) titled \(title)")
