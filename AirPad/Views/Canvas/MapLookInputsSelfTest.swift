#if DEBUG
import Foundation

/// 2d · stage 5 · 5.1 — `-MapLookInputsSelfTest` (with `-MapLookStills`; design `sweep-2d/stage5-design.md` §2g): at every
/// still both Maps dump the look's inputs as drawn (`lookinputs.jsonl` in the stills folder: one line per key, the value
/// as Float32 bit patterns, so "equal" is byte-identical). Today's are READ BACK from its SKShader uniforms and sprite
/// attributes; the new Map's from its frame and instances. `scripts/map/look_gate.py --inputs` compares the two Maps' files
/// key by key. In the app, Today's read-back is checked against `MapLookInputs` for the same state (the pushes are the
/// shared builders' numbers), with a positive control per strength cell: the same builders at ANOTHER strength must not
/// match the read-back (the dump sees a strength change).
@MainActor
enum MapLookInputsDump {
    static func dump(_ scene: any MapDebugHooks) -> (drawn: String, values: [(String, [Float])]) {
        if let s = scene as? CorpusPhysicsScene { return s.debugLookInputs() }
        if let v = scene as? MapMetalView { return v.debugLookInputs() }
        return ("?", [])
    }
    static func bits(_ v: [Float]) -> String { v.map { String(format: "%08x", $0.bitPattern) }.joined(separator: " ") }

    /// Today: every expected key equals its read-back (Float32 bits); strength cells: another strength differs.
    static func check(_ scene: any MapDebugHooks, still: String, dump: (drawn: String, values: [(String, [Float])])) -> [String] {
        guard let s = scene as? CorpusPhysicsScene else { return ["INFO \(still): new Map — \(dump.values.count) values (compared by look_gate.py)"] }
        let got = Dictionary(dump.values, uniquingKeysWith: { a, _ in a })
        func read(_ k: String) -> [Float]? {
            if k == "orb.u_gl_look.c01" { return got["orb.u_gl_look"].map { Array($0.prefix(8)) } }
            return got[k]
        }
        var rows: [String] = []
        let exp = s.debugLookInputsExpected()
        var bad: [String] = []
        for (k, v) in exp {
            guard let r = read(k) else { bad.append("\(k) not drawn"); continue }
            if bits(r) != bits(v) { bad.append("\(k) read \(r.prefix(4)) vs \(v.prefix(4))") }
        }
        rows.append(bad.isEmpty ? "PASS \(still): \(exp.count) pushed inputs = MapLookInputs (drawn \(dump.drawn))"
                                : "FAIL \(still): " + bad.joined(separator: "; "))
        // positive control: the strength-bearing key at another strength
        let parts = still.split(separator: "-")
        if let sName = parts.dropLast().last, let cur = LookStrength.allCases.first(where: { $0.label.lowercased() == sName }) {
            // applyStrength(.medium) keeps the values (Medium = the defaults), so the control swaps in a preset: Subtle ↔ Strong
            let other: LookStrength = cur == .strong ? .subtle : .strong
            let alt = s.debugLookInputsExpected(strength: other)
            let keys = alt.filter { $0.0.hasPrefix("aura.") || $0.0.hasPrefix("wash.") || $0.0.hasPrefix("s2.") || $0.0 == "orb.u_gl_look.c0" }
            let seen = keys.contains { k, v in read(k).map { bits($0) != bits(v) } ?? false }
            rows.append(seen ? "PASS control \(still): \(other.label) differs from the read-back (\(keys.map(\.0).joined(separator: ",")))"
                             : "FAIL control \(still): \(other.label) reads the same — the dump cannot see a strength change")
        }
        return rows
    }
}
#endif
