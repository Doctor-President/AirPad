// Good Flow 1 · outcome 6: a real entry's picture means something. Ops design-refs/good-flow-1/entry-to-look.md
// (Fable 5.2), built as written:
//   hue    = the entry's Map region (the same colour family as its orb); no region → the approved amber 77; ±6° by id
//   mass   = how much is written in it (words + media, log scale, 0.04…0.70)
//   parts  = how many pieces it holds (items, and the things inside galleries / link and document groups), from a floor
//   patina = how long it has been with you and on how many days you came back to it
//   tempo  = how recently it was edited (five steps; live speed)
//   seed   = the entry's id (FNV-1a 64: the same on every device, never `hashValue`)
//   amp    = fixed at the approved 0.36 (AirPad holds nothing for "a recent shift in meaning")
//   conn   = from linked entries, but the Free shape draws no rim glow: carried for the Map port
// Pure (now is passed in), derived, never written to a library file (the 11-15 format rule).
import Foundation

extension GoodFlowSignals {
    /// vivid() inputs that land on RegionPalette slot 0…11's OKLab hue (entry-to-look.md §3; vivid moves hue ≤ 11.5°).
    static let slotHue: [Double] = [198.25, 229.5, 268.75, 289.25, 312.25, 351.0, 15.25, 40.0, 75.0, 107.5, 139.25, 167.75]

    /// `regionSlot` = the entry's Map region slot (GoodFlowRegion), nil when it has none. `partsFloor` = the tuner's
    /// "parts floor" (1.5: a one-piece entry keeps a half-weight counter-colour; entry-to-look.md red team 1–2).
    static func make(for node: Node, regionSlot: Int?, now: Date, partsFloor: Double = 1.5) -> GoodFlowSignals {
        let jitter = (unit(node.id + "/hue") * 2 - 1) * 6
        let base = regionSlot.map { slotHue[(($0 % 12) + 12) % 12] } ?? approved.hue
        var pieces = 0, units = 0.0
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        var days: Set<Date> = [cal.startOfDay(for: node.createdAt), cal.startOfDay(for: node.updatedAt)]
        for c in node.connections { days.insert(cal.startOfDay(for: c.createdAt)) }
        for item in node.items {
            days.insert(cal.startOfDay(for: item.createdAt))
            if let u = item.updatedAt { days.insert(cal.startOfDay(for: u)) }
            guard !item.type.isAtomic else { continue }
            let n = max(1, item.mediaItems?.count ?? 0, item.linkItems?.count ?? 0, item.documentItems?.count ?? 0)
            pieces += n
            let w = Double(words(item.content) + words(item.transcript))
            units += w + (item.type == .text ? 0 : 60 * Double(n))
        }
        let sinceEdit = now.timeIntervalSince(node.updatedAt) / 86_400
        let age = max(0, now.timeIntervalSince(node.createdAt) / 86_400)
        let a = min(1, log(1 + age) / log(721.0))
        let d = min(1, Double(days.count - 1) / 8)
        let massRaw = 0.04 + 0.66 * min(1, log(1 + units / 30) / log(1 + 4000.0 / 30))
        let floorP = min(max(partsFloor, 1), 5)
        let partsV = min(5, floorP + (5 - floorP) * (1 - exp(-Double(max(pieces, 1) - 1) / 3)))
        let tempoV: Double = sinceEdit <= 2 ? 0.96 : sinceEdit <= 14 ? 0.75 : sinceEdit <= 60 ? 0.55 : sinceEdit <= 365 ? 0.35 : 0.18
        return GoodFlowSignals(
            hue: (base + jitter + 360).truncatingRemainder(dividingBy: 360),
            mass: step(massRaw, 0.02),
            parts: partsV,
            conn: 1 - exp(-Double(node.connections.count) / 3),
            tempo: tempoV,
            amp: approved.amp,
            patina: step(0.10 + 0.90 * min(1, 0.6 * a + 0.4 * d), 0.05),
            seed: unit(node.id))
    }

    /// FNV-1a 64 over the UTF-8 bytes, top 53 bits → [0, 1). Never `hashValue` (randomised per launch).
    static func unit(_ s: String) -> Double {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100_0000_01b3 }
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }
    private static func step(_ x: Double, _ s: Double) -> Double { (x / s).rounded() * s }
    private static func words(_ s: String?) -> Int { s?.split(whereSeparator: \.isWhitespace).count ?? 0 }
}

/// The entry's Map region slot, read only (the Map owns the slots; Good Flow never claims or writes one).
enum GoodFlowRegion {
    /// 1. the snapshot that placed the entry (the library's, then any other scope's, e.g. the Sample Library's baked
    /// one); 2. not placed yet: its direct collections (weight 1.0) and tags (0.6) that already own a slot, heavier
    /// wins, ties to the lower key (as the Map ranks); 3. nil.
    @MainActor static func slot(for node: Node, store: CorpusStore) -> Int? {
        let claims = store.allTerritorySlotClaims
        var snaps: [TerritoryLayoutSnapshot] = []
        if let c = store.territoryLayout(for: .corpus) { snaps.append(c) }
        snaps += store.territoryLayouts.filter { $0.key != CanvasScope.corpus.key }.sorted { $0.key < $1.key }.map(\.value)
        for s in snaps {
            if let key = s.nodeTerritory[node.id], let slot = s.territorySlot[key] ?? claims[key] { return slot }
        }
        let direct = node.collectionIDs.map { ("col:" + $0, 1.0) } + node.tags.map { ("tag:" + $0, 0.6) }
        return direct.filter { claims[$0.0] != nil }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .first.flatMap { claims[$0.0] }
    }
}
