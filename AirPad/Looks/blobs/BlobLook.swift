// Blob pilot (2026-12-16) · the Today blobs look's dials and inputs, read from the SAME `blobs.json` the Lab reads.
// The picture itself is `blobs.wgsl` (→ BlobsLook.generated.metal); this file only resolves values and packs the
// uniform buffer by the slot table in the JSON, so the app, the Lab and a copied values text name every dial alike.
import Foundation
import simd
import SwiftUI

/// Where a blob picture sits: picks the frame preset in `blobs.json › frames`.
enum BlobLookFrame: String, CaseIterable, Sendable {
    case carousel, vertical, grid2, grid3, entry, entryPlain, entryCollapsed, quickCapture, listThumb, tile
    /// Live frames run their own Metal layer (30 a second); the others are stills from the cache.
    var live: Bool { self == .entry || self == .quickCapture }
}

/// The parsed `blobs.json`.
final class BlobLookSpec: @unchecked Sendable {
    static let shared = BlobLookSpec.load()

    let raw: [String: Any]
    let slots: [String: (Int, Int)]
    let uniformCount: Int
    let defaults: [String: Double]
    let appearances: [String: [String: Any]]
    let frames: [String: [String: Any]]
    let blendModes: [String]
    let version: Int

    init(json: [String: Any]) {
        raw = json
        var s: [String: (Int, Int)] = [:]
        for (k, v) in (json["uniforms"] as? [String: [Int]]) ?? [:] where v.count == 2 { s[k] = (v[0], v[1]) }
        slots = s
        uniformCount = json["uniformCount"] as? Int ?? 16
        defaults = Self.numbers(json["defaults"] as? [String: Any] ?? [:])
        appearances = json["appearances"] as? [String: [String: Any]] ?? [:]
        frames = json["frames"] as? [String: [String: Any]] ?? [:]
        blendModes = json["blendModes"] as? [String] ?? []
        version = json["version"] as? Int ?? 0
    }

    static func numbers(_ d: [String: Any]) -> [String: Double] {
        var o: [String: Double] = [:]
        for (k, v) in d { if let n = v as? NSNumber, !(v is Bool) { o[k] = n.doubleValue } else if let b = v as? Bool { o[k] = b ? 1 : 0 } }
        return o
    }

    private static func load() -> BlobLookSpec {
        guard let url = Bundle.main.url(forResource: "blobs", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            assertionFailure("blobs.json missing from the bundle")
            return BlobLookSpec(json: [:])
        }
        return BlobLookSpec(json: j)
    }

    /// Every dial for `frame` in `dark` / light: defaults › the appearance › the frame (no runtime values).
    func values(frame: BlobLookFrame, dark: Bool) -> [String: Double] {
        var v = defaults
        let ap = appearances[dark ? "dark" : "light"] ?? [:]
        for (k, x) in Self.numbers(ap) { v[k] = x }
        if let hex = ap["groundHex"] as? String { let c = Self.rgb(hex); v["groundR"] = c.x; v["groundG"] = c.y; v["groundB"] = c.z }
        for (k, x) in Self.numbers(frames[frame.rawValue] ?? [:]) where k != "still" { v[k] = x }
        return v
    }

    /// Pack named values into the shader's vec4 slots (the JSON's table: missing keys stay 0).
    func pack(_ v: [String: Double]) -> [SIMD4<Float>] {
        var out = [SIMD4<Float>](repeating: .zero, count: uniformCount)
        for (k, x) in v { if let (i, c) = slots[k], i < uniformCount { out[i][c] = Float(x) } }
        return out
    }

    static func rgb(_ hex: String) -> SIMD3<Double> {
        var n: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)).scanHexInt64(&n)
        return SIMD3(Double((n >> 16) & 0xFF) / 255, Double((n >> 8) & 0xFF) / 255, Double(n & 0xFF) / 255)
    }
}

/// Everything ONE picture depends on, except its pixel size, time and (live) tilt / window origin. Hashable: the still
/// cache's key. Ground and the rounded runtime numbers are in it, so a tuner or appearance change asks for a new still.
struct BlobLookInputs: Hashable, Sendable {
    var frame: BlobLookFrame
    var dark: Bool
    /// The entry's colour slot (0…6) and seed (0…1): `NodeGradientLayer.paletteSlot` / its stable hash.
    var slot: Int
    var seed: Double
    /// The per-card phase (iPhone: 42 under the still harness, else per entry; the Mac: `MacCardPictures.stillPhase`).
    var phase: Double
    /// Points, rounded to 1/4 pt (part of the key).
    var centerYOffset: Double = 0
    /// The ground under the field (sRGB 0…1, quantised to 8 bits so the key is stable).
    var ground: SIMD3<Double>
    /// No colour field (a photo card's body): the ground with the dark glow / vignette only.
    var showsLobes = true
    /// Fluted glass: off / ribs / tilt only (`FlutedGlass.active`); and the rib geometry it was resolved with.
    var glassMode: Int
    var glassWidth: Double
    var glassRibs: Double
    /// The DEBUG / TestFlight look tuner's revision (0 = the JSON's values).
    var dialRevision: Int = 0

    /// The named values for the shader (no runtime: res, scale, time, tilt, origin).
    func values() -> [String: Double] {
        var v = BlobLookSpec.shared.values(frame: frame, dark: dark)
        v["dark"] = dark ? 1 : 0
        v["slot"] = Double(slot); v["seed"] = seed; v["phase"] = phase
        v["centerYOffset"] = centerYOffset
        v["groundR"] = ground.x; v["groundG"] = ground.y; v["groundB"] = ground.z
        if !showsLobes { v["lobeCount"] = 0 }
        if glassMode == 0 || (v["glassMode"] ?? 0) == 0 { v["glassMode"] = 0 } else { v["glassMode"] = Double(glassMode) }
        v["glassWidth"] = glassWidth
        if glassMode != 0, (v["glassMode"] ?? 0) != 0 { v["glassRibs"] = glassRibs }
        for (k, x) in BlobLookDials.shared.overrides(frame: frame, dark: dark) { v[k] = x }
        return v
    }
}

/// What a blob picture's owner observes so a dial paste or an engine switch redraws it (bumped by BlobLookDials / the
/// testing panel). One Int: reading it costs a body nothing.
@Observable
final class BlobLookState: @unchecked Sendable {
    static let shared = BlobLookState()
    var revision = 0
}

/// The DEBUG / TestFlight dials on top of the JSON (the Lab's copy-values text pastes here). Empty = the JSON's values.
///
/// A line is `-lab.blobs.<dial>[.light|.dark][@<frame>] <value>`: four forms, applied most specific last —
/// `<dial>` → `<dial>.<appearance>` → `<dial>@<frame>` → `<dial>.<appearance>@<frame>` (amend a, 2026-12-16: T tunes each
/// surface in light and dark separately in the Lab; `spread.dark@grid2` used to become the unknown dial `spread.dark`,
/// dropped by the packer without a word). A line whose dial, appearance or frame isn't one of the look's is ignored and
/// counted (`ignored`), so the testing panel can say a paste was partly wrong.
final class BlobLookDials: @unchecked Sendable {
    static let shared = BlobLookDials()
    private let lock = NSLock()
    /// Launch arguments `-lab.blobs.<key>[.light|.dark][@frame] <value>` (DEBUG / TestFlight) start the dials.
    private init() {
        #if DEBUG || DEVSWITCHES
        var lines: [String] = []
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("lab.blobs.") { lines.append("-\(k) \(v)") }
        if !lines.isEmpty { apply(text: lines.joined(separator: "\n")) }
        #endif
    }
    /// A fresh, empty set of dials (the self-test), checked against `known` dial names when given.
    init(known: Set<String>) { knownDials = known }
    private var knownDials: Set<String>?

    /// One pasted line's target: the dial, and the appearance / frame it is limited to (nil = all).
    struct Target: Hashable, Comparable {
        let dial: String, appearance: String?, frame: String?
        var name: String { dial + (appearance.map { "." + $0 } ?? "") + (frame.map { "@" + $0 } ?? "") }
        static func < (a: Target, b: Target) -> Bool { a.name < b.name }
    }
    private var table: [Target: Double] = [:]
    private(set) var revision = 0
    /// Lines of the last paste that named no dial of the look (unknown dial, appearance or frame).
    private(set) var ignored = 0

    private func isDial(_ d: String) -> Bool {
        if let knownDials { return knownDials.contains(d) }
        let spec = BlobLookSpec.shared
        return spec.slots[d] != nil || spec.defaults[d] != nil
    }

    /// `<dial>[.light|.dark][@frame]` → its target; nil when the frame or the dial isn't the look's.
    func target(_ key: String) -> Target? {
        var base = Substring(key), frame: String?
        if let at = key.lastIndex(of: "@") {
            let f = String(key[key.index(after: at)...])
            guard BlobLookFrame(rawValue: f) != nil else { return nil }
            frame = f; base = key[..<at]
        }
        var appearance: String?
        if let ap = ["dark", "light"].first(where: { base.hasSuffix("." + $0) }) {   // one suffix only
            appearance = ap; base = base.dropLast(ap.count + 1)
        }
        let dial = String(base)
        guard !dial.isEmpty, isDial(dial) else { return nil }
        return Target(dial: dial, appearance: appearance, frame: frame)
    }

    func overrides(frame: BlobLookFrame, dark: Bool) -> [String: Double] {
        lock.lock(); defer { lock.unlock() }
        guard !table.isEmpty else { return [:] }
        var o: [String: Double] = [:]
        let ap = dark ? "dark" : "light", fr = frame.rawValue
        // Most specific last: all → this appearance → this frame → this appearance in this frame. A line for the other
        // appearance (in any frame) never matches.
        for pass in 0..<4 {
            for (t, x) in table {
                let apOK = pass == 1 || pass == 3 ? t.appearance == ap : t.appearance == nil
                let frOK = pass >= 2 ? t.frame == fr : t.frame == nil
                if apOK && frOK { o[t.dial] = x }
            }
        }
        return o
    }

    /// Parse the Lab's Copy values (`-lab.blobs.<dial>[.light|.dark][@frame] <value>` lines). Returns how many lines named
    /// a dial of the look; `ignored` holds how many `-lab.blobs.` lines didn't.
    @discardableResult
    func apply(text: String) -> Int {
        var t: [Target: Double] = [:], skipped = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0].hasPrefix("-lab.blobs.") else { continue }
            let key = String(parts[0].dropFirst("-lab.blobs.".count))
            let val = String(parts[1])
            guard let target = target(key) else { skipped += 1; continue }
            if let x = Double(val) { t[target] = x }
            else if let i = BlobLookSpec.shared.blendModes.firstIndex(of: val) { t[target] = Double(i) }
            else { skipped += 1 }
        }
        lock.lock(); table = t; ignored = skipped; revision &+= 1; let r = revision; lock.unlock()
        DispatchQueue.main.async { BlobLookState.shared.revision = r }
        return t.count
    }
    func reset() { lock.lock(); table = [:]; ignored = 0; revision &+= 1; let r = revision; lock.unlock(); DispatchQueue.main.async { BlobLookState.shared.revision = r } }
    /// The dials as the Lab's copy-values text, in the same four forms (paste back here or into the Lab).
    var text: String {
        lock.lock(); defer { lock.unlock() }
        return table.keys.sorted().map { t in
            let x = table[t]!
            let isBlend = t.dial.hasPrefix("lobe") && t.dial.contains(".blend")
            let modes = BlobLookSpec.shared.blendModes
            let val = isBlend && Int(x) >= 0 && Int(x) < modes.count ? modes[Int(x)] : String(format: "%g", x)
            return "-lab.blobs.\(t.name) \(val)"
        }.joined(separator: "\n")
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return table.count }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return table.isEmpty }

    #if DEBUG
    /// `-BlobDialsSelfTest` (amend a): the four forms, their precedence, no leak across appearances, the ignored count and
    /// the copy text's round trip. Pure: a fresh set of dials, nothing drawn.
    static func selfTest() -> String {
        var rows: [String] = [], fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String = "") {
            rows.append("\(ok ? "PASS" : "FAIL") \(name)" + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        let d = BlobLookDials(known: ["spread", "lobe1.blend", "speed"])
        let n = d.apply(text: """
        -lab.blobs.spread 0.1
        -lab.blobs.spread.dark 0.2
        -lab.blobs.spread@grid2 0.3
        -lab.blobs.spread.dark@grid2 0.4
        -lab.blobs.spread.light@grid3 0.5
        -lab.blobs.lobe1.blend.dark@vertical 2
        -lab.blobs.nosuch.dark@grid2 1
        -lab.blobs.spread.dark@nosuchframe 1
        -lab.blobs.spread.dusk 1
        -lab.blobs.spread.light.dark 1
        """)
        row("lines naming a dial", n == 6 && d.ignored == 4, "applied \(n), ignored \(d.ignored)")
        func v(_ f: BlobLookFrame, _ dark: Bool, _ k: String = "spread") -> Double? { d.overrides(frame: f, dark: dark)[k] }
        row("<key> everywhere else", v(.carousel, false) == 0.1, "\(String(describing: v(.carousel, false)))")
        row("<key>.<ap> over <key>", v(.carousel, true) == 0.2, "\(String(describing: v(.carousel, true)))")
        row("<key>@<frame> over <key>.<ap>", v(.grid2, false) == 0.3, "\(String(describing: v(.grid2, false)))")
        row("<key>.<ap>@<frame> over all", v(.grid2, true) == 0.4, "\(String(describing: v(.grid2, true)))")
        row("<key>.light@<frame> doesn't leak into dark", v(.grid3, true) == 0.2 && v(.grid3, false) == 0.5,
            "dark \(String(describing: v(.grid3, true))), light \(String(describing: v(.grid3, false)))")
        row("a dial with a dot in its name (a blend mode: an index)", v(.vertical, true, "lobe1.blend") == 2 && v(.vertical, false, "lobe1.blend") == nil,
            "dark \(String(describing: v(.vertical, true, "lobe1.blend"))), light \(String(describing: v(.vertical, false, "lobe1.blend")))")
        let copied = d.text
        let e = BlobLookDials(known: ["spread", "lobe1.blend", "speed"])
        let m = e.apply(text: copied)
        let same = BlobLookFrame.allCases.allSatisfy { f in [true, false].allSatisfy { e.overrides(frame: f, dark: $0) == d.overrides(frame: f, dark: $0) } }
        row("Copy values writes the four forms back", m == 6 && same && copied.contains("spread.dark@grid2") && copied.contains("spread.light@grid3"),
            "\(m) lines, same overrides \(same)")
        let real = BlobLookDials(known: Set(BlobLookSpec.shared.slots.keys).union(BlobLookSpec.shared.defaults.keys))
        let r = real.apply(text: "-lab.blobs.\(BlobLookSpec.shared.slots.keys.sorted().first ?? "x").dark@grid2 0.5")
        row("a real dial of blobs.json in the full form", r == 1 && real.ignored == 0, "applied \(r)")
        let total = rows.count
        return "[BlobDialsSelfTest] \(fails == 0 ? "PASS" : "FAIL") — \(total - fails)/\(total)\n" + rows.joined(separator: "\n")
    }
    #endif
}

/// Which engine draws the Today blobs. The shader (blobs.wgsl) everywhere; DEBUG and testing (DEVSWITCHES) builds can put the old
/// SwiftUI field back for an A/B (`-blobs.engine swiftui`, or the testing switch) — App Store builds have no switch.
enum BlobLookEngine {
    static let key = "blobs.engine"
    static var shader: Bool {
        #if DEBUG || DEVSWITCHES
        _ = BlobLookState.shared.revision   // observed: the testing switch redraws every owner
        return UserDefaults.standard.string(forKey: key) != "swiftui"
        #else
        return true
        #endif
    }
}
