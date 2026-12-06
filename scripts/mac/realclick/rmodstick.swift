// rmodstick — 2d close-out: reproduce VoiceOver's stuck modifiers. Presses ⌃ and ⌥ for real (posted at the window server),
// then releases them while a session event tap swallows the two key-ups, as VoiceOver's own tap does with its VO keys.
// The window server ends with nothing held (printed, must read 0); the app under the pointer never heard the release.
//   rmodstick [ctrl|opt|both] [hold ms] [pid]    (needs Accessibility: run through axrun.sh)
// With a pid the tap is that app's own (CGEvent.tapCreateForPid): only it misses the key-ups, the window server and every
// other app see them (VoiceOver's case as T met it: only AirPad stayed stuck). Without one, the session tap: nothing sees them.
//   rmodstick release                            → plain ⌃ ⌥ down + up, nothing swallowed (the T-side cure, as a control)
//   rmodstick down|up [ctrl|opt|both]            → only the presses / only the releases (the app-switch case: press here,
//                                                  activate another app, release there, come back)
import CoreGraphics
import Foundation

let a = CommandLine.arguments
if a.count > 1, a[1] == "down" || a[1] == "up" {
    let w = a.count > 2 ? a[2] : "both", down = a[1] == "down"
    var ks: [(CGKeyCode, CGEventFlags)] = []
    if w == "ctrl" || w == "both" { ks.append((59, .maskControl)) }
    if w == "opt" || w == "both" { ks.append((58, .maskAlternate)) }
    var f: CGEventFlags = down ? [] : CGEventFlags(ks.map(\.1))
    for (k, m) in (down ? ks : ks.reversed()) {
        if down { f.insert(m) } else { f.remove(m) }
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down) else { continue }
        e.type = .flagsChanged; e.flags = f; e.post(tap: .cghidEventTap); usleep(40_000)
    }
    usleep(150_000)
    let s = CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate])
    print("rmodstick \(a[1]) \(w) · window server holds ⌃⌥ now: \(String(s.rawValue, radix: 16))")
    exit(0)
}
let which = a.count > 1 ? a[1] : "both"
let holdMs = a.count > 2 ? Int(a[2]) ?? 200 : 200
let pid: pid_t? = a.count > 3 ? pid_t(a[3]) : nil
let ctrl: CGKeyCode = 59, opt: CGKeyCode = 58
var keys: [(CGKeyCode, CGEventFlags)] = []
if which == "ctrl" || which == "both" || which == "release" { keys.append((ctrl, .maskControl)) }
if which == "opt" || which == "both" || which == "release" { keys.append((opt, .maskAlternate)) }

func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
    e.type = .flagsChanged
    e.flags = flags
    e.post(tap: .cghidEventTap)
    usleep(30_000)
}

var swallowed = 0
var armed = false
let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
let cb: CGEventTapCallBack = { _, type, event, _ in
    if armed, type == .flagsChanged {
        let k = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if k == 58 || k == 59 { swallowed += 1; return nil }
    }
    return Unmanaged.passUnretained(event)
}
var tap: CFMachPort?
if which != "release" {
    tap = pid.map { CGEvent.tapCreateForPid(pid: $0, place: .headInsertEventTap, options: .defaultTap,
                                            eventsOfInterest: mask, callback: cb, userInfo: nil) }
        ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                             eventsOfInterest: mask, callback: cb, userInfo: nil)
    guard let tap else { print("rmodstick: no event tap (Accessibility?)"); exit(3) }
    let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
}
func spin(_ ms: Int) { CFRunLoopRunInMode(.defaultMode, Double(ms) / 1000, false) }

var held: CGEventFlags = []
for (k, f) in keys { held.insert(f); post(k, down: true, flags: held); spin(20) }
spin(holdMs)
armed = which != "release"
for (k, f) in keys.reversed() { held.remove(f); post(k, down: false, flags: held); spin(60) }
spin(200)
armed = false
if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
let s = CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate])
print("rmodstick \(which): swallowed \(swallowed) key-ups · window server holds ⌃⌥ now: \(String(s.rawValue, radix: 16))")
