// Sweep 2c · 5.2 amend e — `-GoodFlowMappingStills` (DEBUG, Sample Library scratch): the stills the Map port plan's §9
// asks for, drawn offscreen with the shipped renderer, so T can see today's entry → picture mapping beside the three
// proposed ones and the plan's modelled "region hue leads in ~57 % / ~20 %" can be replaced by a count.
//   Six Sample Library entries chosen by role (manifest.json says which, by id and why), two themes, three surfaces
//   (the entry view's band at the Mac's defaults, a 210 pt Mac card, a 120 pt orb: 2d stage 8 · 8.3, New's own still at
//   T's Sharpness 1.50×, shown as the Map shows it; in 2c a square field cropped round), four mappings:
//     today  the shipped uniforms, untouched;
//     A      one leading colour (Companion's proposal): pools 2–5 get the smallest radius the pool table allows and
//            sit at the field's left / right edge (CPU pool table only: no shader change, so the weights are today's);
//     B      one family: the hue ladder closed from 204° to 40° (`spread`, an existing dial);
//     C      today's picture in a region frame: the ground tinted towards the region colour (12 % light, 16 % dark,
//            stand-in values, not proposals); the orb's ring is drawn by scripts/mac/mapping_sheet.py.
// The alternatives exist ONLY here: nothing in the shipped mapping reads them. Writes Caches/gf-mapping/<theme>/
// <role>__<surface>__<variant>.png (full resolution) + manifest.json; the measuring and the contact sheet are Python.
#if DEBUG && targetEnvironment(macCatalyst)   // MacCardPicture (the card surface) is the Mac's
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum GoodFlowMappingStills {
    enum Mapping: String, CaseIterable { case today, A, B, C }

    struct Pick { let role: String; let why: String; let node: Node; let slot: Int?; let pieces: Int }

    /// Pieces exactly as `GoodFlowSignals.make` counts them.
    static func pieces(_ n: Node) -> Int {
        n.items.filter { !$0.type.isAtomic }
            .reduce(0) { $0 + max(1, $1.mediaItems?.count ?? 0, $1.linkItems?.count ?? 0, $1.documentItems?.count ?? 0) }
    }
    static func isNote(_ n: Node) -> Bool { !n.items.isEmpty && n.items.allSatisfy { $0.type == .text } }
    static func words(_ n: Node) -> Int { n.items.reduce(0) { $0 + ($1.content?.split(whereSeparator: \.isWhitespace).count ?? 0) } }

    static func choose(store: CorpusStore) -> ([Pick], [String: Int]) {
        let all = store.nodes.sorted { $0.id < $1.id }.map { ($0, GoodFlowRegion.slot(for: $0, store: store), pieces($0)) }
        var dist: [String: Int] = [:]
        for (_, s, _) in all { dist[s.map { "slot \($0)" } ?? "none", default: 0] += 1 }
        // One-piece entries of a slot, notes first, shortest first (then id: deterministic).
        func onePiece(_ s: Int?) -> [Node] {
            all.filter { $0.1 == s && $0.2 == 1 }.map(\.0)
                .sorted { (isNote($0) ? 0 : 1, words($0), $0.id) < (isNote($1) ? 0 : 1, words($1), $1.id) }
        }
        var picks: [Pick] = []
        let amber = 8   // RegionPalette slot 8 (#E6A100 / #AA7603): the region nearest the no-region amber (77°)
        if let s = (0..<12).first(where: { $0 != amber && ($0 + 7) % 12 != amber && onePiece($0).count >= 2 && !onePiece(($0 + 7) % 12).isEmpty }) {
            let a = onePiece(s), b = onePiece((s + 7) % 12)
            picks.append(Pick(role: "1-one-piece", why: "a short one-piece entry, region slot \(s)", node: a[0], slot: s, pieces: 1))
            picks.append(Pick(role: "2-sibling", why: "a second one-piece entry in the same region (slot \(s))", node: a[1], slot: s, pieces: 1))
            picks.append(Pick(role: "3-seven-round", why: "a one-piece entry seven slots round (slot \((s + 7) % 12))", node: b[0], slot: (s + 7) % 12, pieces: 1))
            if let m = all.filter({ $0.1 != nil && $0.2 >= 5 }).sorted(by: { ($0.1 == s ? 0 : 1, -$0.2, $0.0.id) < ($1.1 == s ? 0 : 1, -$1.2, $1.0.id) }).first {
                picks.append(Pick(role: "4-many-pieces", why: "an entry with \(m.2) pieces (slot \(m.1!))", node: m.0, slot: m.1, pieces: m.2))
            }
        }
        let noRegion = all.filter { $0.1 == nil }.sorted { ($0.2 == 1 ? 0 : 1, $0.0.id) < ($1.2 == 1 ? 0 : 1, $1.0.id) }
        if let n = noRegion.first { picks.append(Pick(role: "5-no-region", why: "an entry with no region (\(n.2) piece(s))", node: n.0, slot: nil, pieces: n.2)) }
        let amb = all.filter { $0.1 == amber }.sorted { ($0.2 == 1 ? 0 : 1, $0.0.id) < ($1.2 == 1 ? 0 : 1, $1.0.id) }
        if let n = amb.first { picks.append(Pick(role: "6-amber-region", why: "an entry in the amber region (slot 8, \(n.2) piece(s))", node: n.0, slot: amber, pieces: n.2)) }
        return (picks, dist)
    }

    /// Mapping A's pool table: pools 2–5 at the smallest radius (z 0) and at the nearer side edge (x 0 or 1).
    static func poolsA(seed: Double) -> [SIMD3<Float>] {
        var t = GoodFlowPools.table(seed: seed)
        for i in 2..<6 { t[i].x = t[i].x < 0.5 ? 0 : 1; t[i].z = 0 }
        return t
    }

    static func srgb(_ c: UIColor) -> SIMD3<Double> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Double(r), Double(g), Double(b))
    }
    static func hex(_ c: SIMD3<Double>) -> String {
        String(format: "#%02X%02X%02X", Int((c.x * 255).rounded()), Int((c.y * 255).rounded()), Int((c.z * 255).rounded()))
    }

    /// 2d · stage 8 · 8.3 — an orb tile as New shows its still: the slice = the middle `tier` px of the `slot` px render (what
    /// `stillJob`'s `org` keeps), scaled so the slice spans `MapOrbStills.cover` × the disc, then the middle `diameterPx` kept.
    static func mapOrb(_ full: CGImage, slot: Int, tier: Int, diameterPx D: Int) -> CGImage? {
        let o = (slot - tier) / 2
        guard let slice = full.cropping(to: CGRect(x: o, y: o, width: tier, height: tier)) else { return nil }
        let shown = Int((Double(D) * MapOrbStills.cover).rounded())
        guard let ctx = CGContext(data: nil, width: shown, height: shown, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(slice, in: CGRect(x: 0, y: 0, width: shown, height: shown))
        let m = (shown - D) / 2
        return ctx.makeImage()?.cropping(to: CGRect(x: m, y: m, width: D, height: D))
    }

    static func run(store: CorpusStore) async -> String {
        let fm = FileManager.default
        let out = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("gf-mapping")
        try? fm.removeItem(at: out)
        let (picks, dist) = choose(store: store)
        guard picks.count == 6 else { return "[GoodFlowMappingStills] FAIL — \(picks.count) of 6 roles found · slots \(dist)" }
        let settings = GoodFlowSettings.shared
        let R = GoodFlowStillRenderer()
        let scale = 2.0
        var tiles: [[String: Any]] = []
        var orbTier = 0
        for theme in [GoodFlowTheme.light, .dark] {
            let dir = out.appendingPathComponent(theme.rawValue, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var env = EnvironmentValues(); env.colorScheme = theme == .dark ? .dark : .light
            let detailPage = theme == .light ? Color(hexString: CardSurfaceResolved.resolvedCardBackgroundHex) : AppearancePalette.bgBase
            let pagePlain = detailPage.goodFlowSRGB(in: env)
            let cardPlain = MacCardPicture<EmptyView>.ground(dark: theme == .dark).goodFlowSRGB(in: env)
            let mg = MapGroundInputs.current(isLight: theme == .light).meanGround   // 8.3: the page New's stills are drawn on
            let newGround = SIMD3(Double(mg.x), Double(mg.y), Double(mg.z))
            for p in picks {
                let s = GoodFlowSignals.make(for: p.node, regionSlot: p.slot, now: Date(), partsFloor: settings.partsFloor)
                let region = p.slot.map { srgb(RegionPalette.color(isLight: theme == .light, slot: $0)) }
                for m in Mapping.allCases {
                    // C: the ground tinted towards the region colour (no region → no frame: today's ground).
                    let k = theme == .light ? 0.12 : 0.16
                    func ground(_ g: SIMD3<Double>) -> SIMD3<Double> { (m == .C ? region.map { g + (k * ($0 - g)) } : nil) ?? g }
                    var f = settings.framing(theme)
                    if m == .C && region != nil { f.tint = 0 }   // the paper = the (tinted) page exactly
                    let pools = m == .A ? poolsA(seed: s.seed) : nil
                    func finish(_ u: inout GFUniforms) { if m == .B { u.spread = 40 }; if let pools { u.pool = (SIMD4(pools[0], 0), SIMD4(pools[1], 0), SIMD4(pools[2], 0), SIMD4(pools[3], 0), SIMD4(pools[4], 0), SIMD4(pools[5], 0)) } }
                    // 1 · the entry view's band at the Mac's defaults (settings.framing: 1.5×, centred, frame-fit 1).
                    let (bw, bh) = (880.0, 252.0)
                    var ub = GFUniforms.detail(widthPx: Int(bw * scale), heightPx: Int(bh * scale), scale: scale, signals: s, theme: theme,
                                               page: ground(pagePlain), framing: f, fadeFoot: true, pools: pools)
                    finish(&ub)
                    // 2 · a Mac card at the default width (210 pt), 280 pt tall, the 3-column image zone (52 %).
                    var fc = f; fc.zoom = 1; fc.posX = 0; fc.posY = 0; fc.fit = 0; fc.fitMargin = 0; fc.fitPitch = 0
                    var uc = GFUniforms.card(widthPx: 420, heightPx: 560, scale: scale, signals: s, theme: theme, page: ground(cardPlain),
                                             framing: fc, heroFrac: TileTuningDefaults.heroPercent_3col, cornerPt: 14)
                    finish(&uc)
                    // 3 · an orb at a revealed size (120 pt). 2d · stage 8 · 8.3: New's own still (was a square field at the
                    // bench's scale): `GFUniforms.orb` on the Map's mean ground, the tier New picks at 120 pt and T's
                    // Sharpness 1.50× (2 px/pt × 1.5 × cover × 120 = 449 px → the 512 tier), the slice's crop of the slot,
                    // then shown as the Map shows it: the slice spans `cover` D, so it is scaled to 240 × cover px and the
                    // middle 240 px (= D at 2×) kept; the sheet crops it round. Full reveal, no Map grain / blend.
                    let tierT = MapOrbStills.tierPx[MapOrbStills.tier(forPx: scale * GoodFlowMapDefaults.sharp * MapOrbStills.cover * 120)]
                    let slotS = MapOrbStills.slotPx(tierT)
                    var uo = GFUniforms.orb(slotPx: slotS, org: 0, scale: scale, signals: s, theme: theme,
                                            page: ground(newGround), framing: f)
                    finish(&uo)
                    for (surface, u) in [("band", ub), ("card", uc), ("orb", uo)] {
                        guard let r = R.render(u, variant: settings.variant) else { return "[GoodFlowMappingStills] FAIL — render \(p.role) \(surface) \(m)" }
                        let name = "\(p.role)__\(surface)__\(m.rawValue).png"
                        if surface == "orb" {
                            guard let img = mapOrb(r.image, slot: slotS, tier: tierT, diameterPx: 240) else { return "[GoodFlowMappingStills] FAIL — orb crop \(p.role) \(m)" }
                            GoodFlowSelfTest.writePNG(img, dir.appendingPathComponent(name))
                            orbTier = tierT
                        } else {
                            GoodFlowSelfTest.writePNG(r.image, dir.appendingPathComponent(name))
                        }
                        tiles.append(["theme": theme.rawValue, "role": p.role, "surface": surface, "mapping": m.rawValue, "file": "\(theme.rawValue)/\(name)"])
                    }
                }
            }
        }
        // The manifest: which entries (ids, slots, pieces, signals), the region colours per theme, the grounds.
        var entries: [[String: Any]] = []
        for p in picks {
            let s = GoodFlowSignals.make(for: p.node, regionSlot: p.slot, now: Date(), partsFloor: settings.partsFloor)
            entries.append(["role": p.role, "why": p.why, "id": p.node.id, "title": p.node.title, "slot": p.slot as Any, "pieces": p.pieces,
                            "items": p.node.items.count, "hue": s.hue, "parts": s.parts, "mass": s.mass, "seed": s.seed, "patina": s.patina,
                            "regionLight": p.slot.map { hex(srgb(RegionPalette.color(isLight: true, slot: $0))) } as Any,
                            "regionDark": p.slot.map { hex(srgb(RegionPalette.color(isLight: false, slot: $0))) } as Any])
        }
        var grounds: [String: String] = [:]
        for dark in [false, true] {
            var env = EnvironmentValues(); env.colorScheme = dark ? .dark : .light
            grounds[dark ? "mapDark" : "mapLight"] = hex(AppearancePalette.mapBackground(dark: dark).goodFlowSRGB(in: env))
        }
        let manifest: [String: Any] = ["entries": entries, "tiles": tiles, "slotCounts": dist, "variant": settings.variant.rawValue,
                                       "partsFloor": settings.partsFloor, "spreadToday": GoodFlowLook.dial("spread"), "grounds": grounds,
                                       "orbSource": "New's still (GFUniforms.orb, Map mean ground), tier \(orbTier) px at 120 pt × sharpness \(GoodFlowMapDefaults.sharp), slice spans cover \(MapOrbStills.cover) D, full reveal",
                                       "library": "Sample Library (\(store.nodes.count) entries)"]
        if let d = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out.appendingPathComponent("manifest.json"))
        }
        return "[GoodFlowMappingStills] PASS — \(tiles.count) stills · \(picks.map { "\($0.role)=\($0.node.id.prefix(8))" }.joined(separator: " ")) · slots \(dist.sorted { $0.key < $1.key })"
    }
}
#endif
