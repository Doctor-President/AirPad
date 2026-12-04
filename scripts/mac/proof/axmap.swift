// axmap <pid> <outprefix> — stage 6 outside AX check (driver, session 23). Runs inside axrun.sh jobs only.
// Writes <outprefix>-tree.txt (every element of the pid's windows: role/subrole/title/desc/value/id/frame),
// <outprefix>-map.jsonl (the "Map" group (id mapMetal, or desc "Map") and each child: role, subrole, roledesc, title,
// desc, value, id, frame, actions + their descriptions, attribute names; the container's attribute + parameterized
// attribute names and AXCustomRotors), and <outprefix>-hit.txt (AXUIElementCopyElementAtPosition at each child's centre).
import ApplicationServices
import Foundation
let pid = pid_t(CommandLine.arguments[1])!, out = CommandLine.arguments[2]
func a(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
func s(_ e: AXUIElement, _ k: String) -> String { a(e, k).map { "\($0)" } ?? "" }
func frame(_ e: AXUIElement) -> CGRect {
  var p = CGPoint.zero, z = CGSize.zero
  if let pv = a(e, kAXPositionAttribute) { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
  if let sv = a(e, kAXSizeAttribute) { AXValueGetValue(sv as! AXValue, .cgSize, &z) }
  return CGRect(origin: p, size: z)
}
func fs(_ r: CGRect) -> String { String(format: "(%.1f,%.1f %.1f×%.1f)", r.minX, r.minY, r.width, r.height) }
func actions(_ e: AXUIElement) -> [[String: String]] {
  var n: CFArray?; guard AXUIElementCopyActionNames(e, &n) == .success, let names = n as? [String] else { return [] }
  return names.map { nm in var d: CFString?; _ = AXUIElementCopyActionDescription(e, nm as CFString, &d); return ["name": nm, "desc": (d as String?) ?? ""] }
}
func attrNames(_ e: AXUIElement) -> [String] { var n: CFArray?; return AXUIElementCopyAttributeNames(e, &n) == .success ? (n as? [String] ?? []) : [] }
func pattrNames(_ e: AXUIElement) -> [String] { var n: CFArray?; return AXUIElementCopyParameterizedAttributeNames(e, &n) == .success ? (n as? [String] ?? []) : [] }
func esc(_ x: String) -> String { let d = try! JSONSerialization.data(withJSONObject: [x]); let t = String(data: d, encoding: .utf8)!; return String(t.dropFirst().dropLast()) }
var tree = "", mapEl: AXUIElement?
var sidebar = 0
func walk(_ e: AXUIElement, _ d: Int) {
  let role = s(e, kAXRoleAttribute), sub = s(e, kAXSubroleAttribute), id = s(e, "AXIdentifier")
  let ds = s(e, kAXDescriptionAttribute)
  if id.hasPrefix("sidebar.") { sidebar += 1 }
  tree += "\(String(repeating: " ", count: min(d, 40)))\(role)/\(sub) t=\"\(s(e, kAXTitleAttribute))\" d=\"\(ds)\" v=\"\(s(e, kAXValueAttribute).prefix(40))\" id=\(id) \(fs(frame(e)))\n"
  if mapEl == nil, id == "mapMetal" || (role == "AXGroup" && ds == "Map") { mapEl = e }
  guard d < 60, let kids = a(e, kAXChildrenAttribute) as? [AXUIElement] else { return }
  kids.forEach { walk($0, d + 1) }
}
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 5)
let wins = (a(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
for w in wins { walk(w, 0) }
try! tree.write(toFile: out + "-tree.txt", atomically: true, encoding: .utf8)
var j = "", hit = ""
func line(_ e: AXUIElement, _ kind: String, _ idx: Int) -> String {
  let acts = actions(e).map { "{\"name\":\(esc($0["name"]!)),\"desc\":\(esc($0["desc"]!))}" }.joined(separator: ",")
  let at = attrNames(e).map(esc).joined(separator: ",")
  return "{\"kind\":\"\(kind)\",\"i\":\(idx),\"role\":\(esc(s(e, kAXRoleAttribute))),\"sub\":\(esc(s(e, kAXSubroleAttribute))),\"rdesc\":\(esc(s(e, kAXRoleDescriptionAttribute))),\"title\":\(esc(s(e, kAXTitleAttribute))),\"desc\":\(esc(s(e, kAXDescriptionAttribute))),\"value\":\(esc(s(e, kAXValueAttribute))),\"id\":\(esc(s(e, "AXIdentifier"))),\"sel\":\(esc(s(e, kAXSelectedAttribute))),\"frame\":[\(frame(e).minX),\(frame(e).minY),\(frame(e).width),\(frame(e).height)],\"actions\":[\(acts)],\"attrs\":[\(at)]}"
}
if let m = mapEl {
  var c = line(m, "container", -1)
  c.removeLast()
  c += ",\"pattrs\":[\(pattrNames(m).map(esc).joined(separator: ","))]"
  if let r = a(m, "AXCustomRotors") { c += ",\"AXCustomRotors\":\(esc("\(r)"))" }
  var n: CFIndex = 0; AXUIElementGetAttributeValueCount(m, kAXChildrenAttribute as CFString, &n)
  c += ",\"childCount\":\(n)}"
  j += c + "\n"
  let kids = (a(m, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  for (i, k) in kids.enumerated() {
    j += line(k, "child", i) + "\n"
    let f = frame(k); guard f.width > 0 else { continue }
    var h: AXUIElement?
    if AXUIElementCopyElementAtPosition(app, Float(f.midX), Float(f.midY), &h) == .success, let h {
      hit += "\(s(k, "AXIdentifier")) @(\(Int(f.midX)),\(Int(f.midY))) → \(s(h, kAXRoleAttribute)) id=\(s(h, "AXIdentifier")) d=\"\(s(h, kAXDescriptionAttribute))\"\n"
    } else { hit += "\(s(k, "AXIdentifier")) @(\(Int(f.midX)),\(Int(f.midY))) → (none)\n" }
  }
} else { j += "{\"kind\":\"nomap\"}\n" }
try! j.write(toFile: out + "-map.jsonl", atomically: true, encoding: .utf8)
try! hit.write(toFile: out + "-hit.txt", atomically: true, encoding: .utf8)
print("axmap pid \(pid) windows \(wins.count) sidebar.* \(sidebar) map \(mapEl != nil) children \(j.split(separator: "\n").count - 1) → \(out)")
