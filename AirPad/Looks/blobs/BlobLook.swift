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
    private var table: [String: Double] = [:]   // "<key>" (all frames, both appearances) or "<key>.dark" / "<key>.light"
    private(set) var revision = 0

    func overrides(frame: BlobLookFrame, dark: Bool) -> [String: Double] {
        lock.lock(); defer { lock.unlock() }
        guard !table.isEmpty else { return [:] }
        var o: [String: Double] = [:]
        let ap = dark ? ".dark" : ".light", fr = "@" + frame.rawValue
        for (k, x) in table where !k.contains(".dark") && !k.contains(".light") && !k.contains("@") { o[k] = x }
        for (k, x) in table where k.hasSuffix(ap) && !k.contains("@") { o[String(k.dropLast(ap.count))] = x }
        for (k, x) in table where k.hasSuffix(fr) { o[String(k.dropLast(fr.count))] = x }
        return o
    }

    /// Parse `-lab.blobs.<key>[.light|.dark][@frame] <value>` lines (the Lab's Copy values). Returns the keys applied.
    @discardableResult
    func apply(text: String) -> Int {
        var t: [String: Double] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0].hasPrefix("-lab.blobs.") else { continue }
            let key = String(parts[0].dropFirst("-lab.blobs.".count))
            let val = String(parts[1])
            if let x = Double(val) { t[key] = x }
            else if let i = BlobLookSpec.shared.blendModes.firstIndex(of: val) { t[key] = Double(i) }
        }
        lock.lock(); table = t; revision &+= 1; let r = revision; lock.unlock()
        DispatchQueue.main.async { BlobLookState.shared.revision = r }
        return t.count
    }
    func reset() { lock.lock(); table = [:]; revision &+= 1; let r = revision; lock.unlock(); DispatchQueue.main.async { BlobLookState.shared.revision = r } }
    /// The dials as the Lab's copy-values text (paste back here or into the Lab).
    var text: String {
        lock.lock(); defer { lock.unlock() }
        return table.keys.sorted().map { k in
            let x = table[k]!
            let isBlend = k.hasPrefix("lobe") && k.contains(".blend")
            let modes = BlobLookSpec.shared.blendModes
            let val = isBlend && Int(x) >= 0 && Int(x) < modes.count ? modes[Int(x)] : String(format: "%g", x)
            return "-lab.blobs.\(k) \(val)"
        }.joined(separator: "\n")
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return table.count }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return table.isEmpty }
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
