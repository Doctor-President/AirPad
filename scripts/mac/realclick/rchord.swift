// rchord — 2d close-out: a real key chord as a hand types it (each modifier pressed, the key down + up, the modifiers
// released in reverse), posted at the window server. For VoiceOver's keys (VO = ⌃⌥): `rchord 124 ctrl,opt` = VO-→.
//   rchord <keycode> [ctrl,opt,cmd,shift] [hold ms between steps = 40]
import CoreGraphics
import Foundation
let a = CommandLine.arguments
guard a.count > 1, let key = CGKeyCode(a[1]) else { print("usage: rchord <keycode> [mods] [ms]"); exit(2) }
let names = a.count > 2 ? a[2].split(separator: ",").map(String.init) : []
let ms = useconds_t((a.count > 3 ? Int(a[3]) ?? 40 : 40) * 1000)
let table: [String: (CGKeyCode, CGEventFlags)] = ["ctrl": (59, .maskControl), "opt": (58, .maskAlternate),
                                                  "cmd": (55, .maskCommand), "shift": (56, .maskShift)]
let mods = names.compactMap { table[$0] }
var f: CGEventFlags = []
func post(_ k: CGKeyCode, _ down: Bool, flagsChanged: Bool) {
    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down) else { return }
    if flagsChanged { e.type = .flagsChanged }
    e.flags = f
    e.post(tap: .cghidEventTap); usleep(ms)
}
for (k, m) in mods { f.insert(m); post(k, true, flagsChanged: true) }
if key == 96 || key == 124 || key == 123 || key == 125 || key == 126 { f.insert(.maskSecondaryFn) }   // F5 / arrows carry fn
post(key, true, flagsChanged: false); post(key, false, flagsChanged: false)
f.remove(.maskSecondaryFn)
for (k, m) in mods.reversed() { f.remove(m); post(k, false, flagsChanged: true) }
let s = CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
print("rchord \(key) \(names.joined(separator: "+")) · window server holds now: \(String(s.rawValue, radix: 16))")
