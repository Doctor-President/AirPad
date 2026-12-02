import UIKit
import simd

/// 2d · stage 2 · 2.4 — an orb's title, laid out the one way both Maps draw it: the wrap / tier / hyphenation in glyph
/// space (moved out of `CorpusPhysicsScene` unchanged: today's `makeTitleSprite` calls `resolveTitleLines` here), and
/// for the new Map the whole title (font, lines, point size, the ink box) plus its Flat-look ink from `TitleInkRule`.
/// Pure: text, radius and the face in, lines out.
enum MapTitleLayout {
    /// How a segment attaches to the previous one ON THE SAME LINE. A break before a
    /// `.hyphen` segment (a soft-hyphen point, mid-word) leaves a VISIBLE "-"; a break
    /// before `.space` drops cleanly with no mark.
    private enum GlyphJoin { case start, space, hyphen }

    private typealias LabelTuning = CorpusPhysicsScene.LabelTuning
    private typealias TypeTuning = CorpusPhysicsScene.TypeTuning

    /// Glyph-space port of `resolveTitle`'s PASS 1/2/3 — SAME tier set / maxLines /
    /// softHyphenated dictionary / all-caps — but measured with `measure` (atlas
    /// advances) and producing EXPLICIT lines, so one metric system drives both fit and
    /// render. The raster path keeps `resolveTitle`'s UIKit measurer until Phase 3.
    static func resolveTitleLines(_ rawText: String, box: CGFloat,
                                  measure: (String, UIFont) -> CGFloat) -> (font: UIFont, lines: [String]) {
        let maxLines = LabelTuning.maxLines
        let tiers = LabelTuning.tierSizes(box: box)
        let capsText = TypeTuning.allCaps ? rawText.uppercased() : rawText

        // PASS 1 — clean WORD-WRAP across tiers (largest first). Each word must fit the
        // box alone (no char-break) and wrap within maxLines by word boundaries. No hyphens.
        for size in tiers {
            let f = CorpusPhysicsScene.mapLabelFont(size: size)
            let segs = capsText.split(separator: " ", omittingEmptySubsequences: true)
                .enumerated().map { ($0 == 0 ? GlyphJoin.start : .space, String($1)) }
            if let lines = Self.wrapSegments(segs, f, box: box, maxLines: maxLines, measure: measure) {
                return (f, lines)
            }
        }

        // PASS 2 — soft-hyphenate the whole title (original case for the dict), uppercase,
        // wrap allowing hyphen breaks (a VISIBLE "-"). First tier that fits within maxLines.
        // The Simulator lacks the hyphenation dictionary → softHyphenated is a no-op there,
        // so this pass finds nothing in-sim and PASS 3 handles it (device renders the hyphens).
        if TypeTuning.hyphenation {
            let hyBase = CorpusPhysicsScene.softHyphenated(rawText)
            if hyBase != rawText {
                let hyText = TypeTuning.allCaps ? hyBase.uppercased() : hyBase
                let segs = Self.hyphenSegments(hyText)
                for size in tiers {
                    let f = CorpusPhysicsScene.mapLabelFont(size: size)
                    if let lines = Self.wrapSegments(segs, f, box: box, maxLines: maxLines, measure: measure) {
                        return (f, lines)
                    }
                }
            }
        }

        // PASS 3 — floor tier. Single word → char-wrap (show every letter). Multiple words
        // → greedy word-wrap, drop the overflow, mark the last line with "..." (the atlas
        // has no U+2026 ellipsis glyph). Mirrors resolveTitle's last resort.
        let floorFont = CorpusPhysicsScene.mapLabelFont(size: tiers.last ?? LabelTuning.floor)
        let words = capsText.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if words.count <= 1 {
            return (floorFont, Self.charWrap(capsText, floorFont, box: box, maxLines: maxLines, measure: measure))
        }
        return (floorFont, Self.dropWithEllipsis(words, floorFont, box: box, maxLines: maxLines, measure: measure))
    }

    /// Greedy line wrapper over pre-tokenised `(join, segment)`s. `.space` break → new
    /// line, no mark; `.hyphen` break (mid-word) → a VISIBLE "-" ends the broken line.
    /// Returns nil if a segment can't fit the box alone or the wrap needs > maxLines.
    private static func wrapSegments(_ segs: [(GlyphJoin, String)], _ f: UIFont, box: CGFloat,
                                     maxLines: Int, measure: (String, UIFont) -> CGFloat) -> [String]? {
        var lines: [String] = []
        var cur = ""
        for (join, seg) in segs {
            if cur.isEmpty {
                if measure(seg, f) > box + 0.5 { return nil }
                cur = seg
                continue
            }
            let glue = (join == .space) ? " " : ""
            let trial = cur + glue + seg
            if measure(trial, f) <= box + 0.5 {
                cur = trial
            } else {
                lines.append(join == .hyphen ? cur + "-" : cur)
                if lines.count >= maxLines { return nil }
                if measure(seg, f) > box + 0.5 { return nil }
                cur = seg
            }
        }
        if !cur.isEmpty { lines.append(cur) }
        return lines.count <= maxLines ? lines : nil
    }

    /// Segment a soft-hyphenated (U+00AD) title: words split on spaces (`.space` join),
    /// syllables split on the soft hyphens (`.hyphen` join).
    private static func hyphenSegments(_ text: String) -> [(GlyphJoin, String)] {
        var segs: [(GlyphJoin, String)] = []
        for (wi, word) in text.split(separator: " ", omittingEmptySubsequences: true).enumerated() {
            for (si, syl) in word.split(separator: "\u{00AD}", omittingEmptySubsequences: true).enumerated() {
                let join: GlyphJoin = (wi == 0 && si == 0) ? .start : (si == 0 ? .space : .hyphen)
                segs.append((join, String(syl)))
            }
        }
        return segs
    }

    /// Char-wrap a single over-long word (raster's `.byCharWrapping`): pack characters
    /// per line, no hyphen, capped at maxLines.
    private static func charWrap(_ text: String, _ f: UIFont, box: CGFloat, maxLines: Int,
                                 measure: (String, UIFont) -> CGFloat) -> [String] {
        var lines: [String] = []
        var cur = ""
        for ch in text {
            let trial = cur + String(ch)
            if cur.isEmpty || measure(trial, f) <= box + 0.5 { cur = trial }
            else { lines.append(cur); cur = String(ch); if lines.count >= maxLines { return lines } }
        }
        if !cur.isEmpty, lines.count < maxLines { lines.append(cur) }
        return lines
    }

    /// Greedy word-wrap at the floor tier; drop the overflow and mark the last kept line
    /// with "..." (no U+2026 in the atlas). Best-effort — the rare PASS-3 multi-word case.
    private static func dropWithEllipsis(_ words: [String], _ f: UIFont, box: CGFloat, maxLines: Int,
                                         measure: (String, UIFont) -> CGFloat) -> [String] {
        var lines: [String] = []
        var cur = ""
        var i = 0
        while i < words.count {
            let w = words[i]
            let trial = cur.isEmpty ? w : cur + " " + w
            if cur.isEmpty || measure(trial, f) <= box + 0.5 { cur = trial; i += 1 }
            else if lines.count + 1 == maxLines { break }   // last line reached; rest overflow
            else { lines.append(cur); cur = "" }
        }
        if i < words.count {   // words were dropped → ellipsize the last line
            while cur.contains(" "), measure(cur + "...", f) > box + 0.5 {
                cur = String(cur[..<cur.range(of: " ", options: .backwards)!.lowerBound])
            }
            lines.append(cur.isEmpty ? "..." : cur + "...")
        } else if !cur.isEmpty {
            lines.append(cur)
        }
        return Array(lines.prefix(maxLines))
    }

    // MARK: - the whole title (the new Map)

    /// An orb's title as `makeTitleSprite` builds it: the box (radius × labelBoxFactor), the face (the Orb font), the
    /// lines and point size from `resolveTitleLines`, and the ink box (the set type's extent in orb radii).
    struct Title {
        let lines: [String]
        let pointSize: CGFloat
        let font: MSDFFont
        let inkBox: [Float]
    }
    static func title(_ text: String, radius: CGFloat) -> Title {
        let side = radius * CorpusPhysicsScene.LensTuning.labelBoxFactor
        let font = MSDFFont.orb(atlas: MapOrbFont.current.atlasName)
        let (glyphFont, lines) = resolveTitleLines(text, box: side) { s, f in
            MSDFLabel.textWidth(s, pointSize: f.pointSize, font: font)
        }
        let pt = glyphFont.pointSize
        let hw = (lines.map { MSDFLabel.textWidth($0, pointSize: pt, font: font) }.max() ?? side) / 2 / max(radius, 1)
        let hh = (CGFloat(max(lines.count - 1, 0)) * font.lineHeightEm * pt + 0.72 * pt) / 2 / max(radius, 1)
        return Title(lines: lines, pointSize: pt, font: font, inkBox: [Float(min(hw, 1)), Float(min(hh, 1))])
    }

    /// The Flat look's title ink (`TitleInkRule`, the Flat row: `TitleInkTwin.flatDark` on the dark Map, `flatLight` on
    /// the light one) over the plain ground: the same samples and inks as today's `titleInkPick` for Flat with no Pro
    /// ground edit. `fill` = the orb's Map colour (`bubbleColor`).
    @MainActor static func flatInk(fill: UIColor, isMeta: Bool, light: Bool, inkBox: [Float]) -> SIMD3<Float> {
        let m = MapMetalRenderer.darkTuning()
        return flatInk(fill: fill, isMeta: isMeta, light: light, inkBox: inkBox, tuning: m,
                       ground: CorpusPhysicsScene.titleGround(m, light: light))
    }
    /// The same, with the tuning and the title ground read once by the caller (a rebuild inks every orb: 2d · stage 2
    /// fix-ups, review note 7).
    @MainActor static func flatInk(fill: UIColor, isMeta: Bool, light: Bool, inkBox: [Float], tuning m: MapDarkTuning,
                                   ground: SIMD3<Float>) -> SIMD3<Float> {
        let box = TitleInkRule.box(halfWidth: inkBox[0], halfHeight: inkBox[1])
        let alpha: Float = isMeta ? 0.55 : 1
        func c3(_ c: UIColor) -> SIMD3<Float> { let v = MapSyncRules.rgbaVec(c); return SIMD3(v.x, v.y, v.z) }
        let samples: [SIMD3<Float>]
        if light {
            samples = TitleInkTwin.flatLight(orb: c3(MapCompTuning.lightOrbColor(fill)), opacity: MapCompTuning.orbOpacity * alpha,
                                             ground: ground)
        } else {
            let s = TitleInkTwin.flatDark(fill: c3(darkOrbBoost(fill)), glow: m.orbGlow.simd, glowOpacity: Float(m.orbGlowOpacity),
                                          glowSize: MapCompTuning.glowSizeRel, box: box)
            samples = alpha >= 1 ? s : s.map { $0 * alpha + ground * (1 - alpha) }
        }
        return TitleInkRule.pick(samples: samples, inks: TitleInkRule.legibleInks).ink
    }

    /// The dark Map's sat / val boost of an orb's fill (the scene's `applyDarkOrbBoost`).
    static func darkOrbBoost(_ c: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        guard c.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return c }
        s = min(1.0, s * CorpusPhysicsScene.DarkOrbTuning.sat)
        v = min(1.0, v * CorpusPhysicsScene.DarkOrbTuning.val)
        return UIColor(hue: h, saturation: s, brightness: v, alpha: a)
    }
}
