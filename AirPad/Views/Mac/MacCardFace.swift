import SwiftUI
import UIKit

// Sweep 2c · 1.3 speed fix-up — the card as ONE cached picture (Ops design-refs/sweep-2c/proofs-block1.md §1: each newly
// shown card built its SwiftUI content and drew its text and gradients on the main thread, ~42 ms per row of five at
// 1,800 pt/s; SwiftUI graph updates 55 % and CA backing-store drawing 30 % of the main thread's samples).
//
// A card's FACE is today's SwiftUI card exactly as the cell drew it — `NodeGridTile` at the cell's size, the 14 pt clip,
// the sheen, the rim, the emboss — rendered ONCE by `ImageRenderer` at the card's pixel size into a cached picture keyed
// by what the card draws (its fields, a per-id generation bumped by every edit the view sees), its size, light / dark,
// the font, the display scale and a style stamp (the settings the card reads: proposal / Good Flow / glass / tile tuning
// / card surface / the appearance tuner). The cell shows the picture in a plain layer. What changes without the entry
// changing stays a separate layer over it: the selection outline and badge, the focus glow, the hover wash and the
// keyboard ring; the lift shadow is ONE shared picture per size and appearance under it (no per-card margin to store).
// The hovered card that comes alive (1.5) swaps in today's live SwiftUI card (`MacCardFaceContent` + the play gate).
//
// Pictures are made: (1) for a cell that needs one now and has none of any size (rendered at once, as today);
// (2) after a width change or ⌘± (the card keeps the picture it has, scaled, and its exact one is made a few per turn of
// the run loop, the visible cards first: no burst); (3) ahead of a scroll, one per turn, for the next screen in the
// direction of travel; (4) warm, in idle turns (never while scrolling or scaling), the rest of the scope nearest-first,
// up to the cache's budget. A face drawn before its background picture or photo was ready is shown and drawn again once
// they land (today's card did the same: its picture and photo landed a turn after it showed).

#if targetEnvironment(macCatalyst)

// MARK: - the probe (what a face render found missing)

/// Set in a face render's environment: the card's still picture (`MacCardPicture`) and photo (`GridTileHeroImage`) note
/// here when they had to draw without their image, with how to fetch it. Nil everywhere else (no cost).
@MainActor final class MacCardFaceProbe {
    var loads: [() async -> Void] = []
    var complete: Bool { loads.isEmpty }
    /// Library presence — what the loads fetched, kept for this card's next render (below).
    let held: MacCardFaceHeld
    init(held: MacCardFaceHeld = MacCardFaceHeld()) { self.held = held }
    /// Library presence (2026-12-16) — what the card's photo area held in this render (nil: the card has no photo).
    var photo: MacCardPhotoState?
}

/// Library presence (2026-12-16) — the photo and picture a face's loads fetched, held by the face's job until its next
/// render reads them. Before, a load only warmed the shared caches and the next render looked itself up there: with a
/// screenful of cards loading at once, the display-image cache (150 MB, ~11 phone photos at a large Mac window's card
/// decode) let a card's photo go before that card was drawn again; three misses and the face was kept without it (the
/// empty picture areas T saw inside a collection). Held here, the photo can't be let go in between. Dropped with the job.
@MainActor final class MacCardFaceHeld {
    var photos: [String: UIImage] = [:]
    var pictures: [MacCardPictures.Key: UIImage] = [:]
    nonisolated init() {}
}

/// Library presence — what a photo card's picture area holds: its photo, the quiet cloud (the file is on its way), or
/// nothing (the empty area T saw inside a collection). Counts only; the presence self-test reads it per card.
enum MacCardPhotoState: String { case photo, cloud, nothing }

private struct MacCardFaceProbeKey: EnvironmentKey { static let defaultValue: MacCardFaceProbe? = nil }
extension EnvironmentValues {
    var macCardFaceProbe: MacCardFaceProbe? {
        get { self[MacCardFaceProbeKey.self] }
        set { self[MacCardFaceProbeKey.self] = newValue }
    }
}

// MARK: - the face's SwiftUI (also the live card's, 1.5)

/// The card exactly as `MacEntryCardContent` drew it, without what lives in layers over or under it (the selection
/// outline / badge, the focus glow, the lift shadow) and without its accessibility (the cell carries it).
struct MacCardFaceContent: View {
    let node: Node
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = Perf.body(Self.self)
        let dark = colorScheme == .dark
        NodeGridTile(
            node: node,
            cellWidth: size.width,
            cellHeight: size.height,
            animateGradient: !perfAB("cardstatic"),
            columnCount: 2,
            designWidth: NodeGridView.macCardDesignWidth
        )
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .allowsHitTesting(false)
        .overlay(NodeGridView.tileSheen)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(CardSurfaceResolved.rimGradient(dark: dark), lineWidth: CardSurfaceResolved.rimWidth(dark: dark))
                .allowsHitTesting(false)
        )
        .overlay(CardEmbossOverlay(cornerRadius: 14))
    }
}

/// The lift shadow alone (parity C13: the card surface's warm lift, scaled by min(cellW / 360, 1)): the shadow of the
/// card's rounded rect with the rect itself cut out, so the face over it composites as the clipped card did over its
/// own shadow.
private struct MacCardShadowContent: View {
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let dark = colorScheme == .dark
        let s = min(size.width / 360, 1)
        RoundedRectangle(cornerRadius: 14)
            .fill(Color.black)
            .frame(width: size.width, height: size.height)
            .shadow(color: AppearancePalette.cardShadow, radius: CardSurfaceResolved.shadowRadius(dark: dark) * s,
                    x: 0, y: CardSurfaceResolved.shadowY(dark: dark) * s)
            .overlay(RoundedRectangle(cornerRadius: 14).fill(Color.black).blendMode(.destinationOut))
            .compositingGroup()
    }
}

/// Parity C24 — today's focus glow (`FocusHighlight`'s overlay, fully on); the cell fades it 0.25 s.
private struct MacCardGlowContent: View {
    let size: CGSize
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(LinearGradient(colors: [Color(hexString: "1B59C2"), Color(hexString: "00BFFF")],
                                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
            .shadow(color: Color(hexString: "00BFFF").opacity(0.7), radius: 10)
            .frame(width: size.width, height: size.height)
    }
}

/// Today's selection outline (`SelectionHighlight`, picked in the mode): 3 pt Klein `#1B59C2`, 14 pt continuous corners.
private struct MacCardOutlineContent: View {
    let size: CGSize
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color(hexString: "1B59C2"), lineWidth: 3)
            .frame(width: size.width, height: size.height)
    }
}

// MARK: - the cache

@MainActor
final class MacCardFaces {
    static let shared = MacCardFaces()

    struct Key: Hashable {
        let id: String
        /// What the card draws (`MacCardFaces.fields`) and the id's edit generation.
        let fields: Int
        let gen: Int
        let wPx: Int
        let hPx: Int
        let dark: Bool
        let font: EntryBodyFont
        let scale100: Int
        let style: Int
        /// The same card in the same look at another size (the scaled stand-in while the exact one is made).
        var look: LookKey { LookKey(id: id, fields: fields, gen: gen, dark: dark, font: font, scale100: scale100, style: style) }
        var size: CGSize { CGSize(width: CGFloat(wPx) * 100 / CGFloat(scale100), height: CGFloat(hPx) * 100 / CGFloat(scale100)) }
    }
    struct LookKey: Hashable {
        let id: String, fields: Int, gen: Int, dark: Bool, font: EntryBodyFont, scale100: Int, style: Int
    }

    /// A made picture: the face at `size` pt (`complete` = its background picture and photo were in it).
    final class Face {
        let key: Key
        let image: CGImage
        let complete: Bool
        /// Library presence — what its photo area held when it was drawn (nil: no photo on this card).
        let photo: MacCardPhotoState?
        init(key: Key, image: CGImage, complete: Bool, photo: MacCardPhotoState? = nil) {
            self.key = key; self.image = image; self.complete = complete; self.photo = photo
        }
        var size: CGSize { key.size }
    }

    /// What a render needs from the view that asks (the environment the cell's SwiftUI had).
    struct Context {
        let store: CorpusStore
        let router: AppRouter
        let selection: SelectionService
        let font: EntryBodyFont
    }

    enum Priority: Int, Comparable {
        /// A cell on screen showing a stand-in (scaled, or drawn before its pictures landed).
        case visible = 0
        /// The next screen in the direction of a scroll.
        case ahead = 1
        /// The rest of the scope, in idle turns.
        case warm = 2
        static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    private var faces: [Key: Face] = [:]
    private var lastUse: [Key: Int] = [:]
    private var useTick = 0
    private var bytes = 0
    /// About 270 cards at the Mac's ~205 × 287 pt, 2× (a face is ~0.9 MB; the shadow is one shared picture). A card on
    /// screen keeps its own face (the cell holds it), so trimming never blanks one.
    var budgetBytes = 256 << 20
    private var newest: [LookKey: Key] = [:]
    private var gens: [String: Int] = [:]

    /// `tries`: how many times it was drawn before its pictures were in. After `maxTries` it is taken as it is (a photo
    /// that never loads is not chased for ever).
    private struct Job {
        let key: Key; let node: Node; let ctx: Context; var priority: Priority; let seq: Int; var tries = 0
        /// Library presence — what this face's loads fetched, for its next render.
        var held = MacCardFaceHeld()
    }
    private static let maxTries = 3
    /// At most this many faces wait for their pictures at once: the picture cache (~160 cards) must not evict one
    /// before its face is drawn again (a whole scope parked at once did: faces kept their bare ground).
    private static let maxParked = 8
    private var jobs: [Key: Job] = [:]
    private var parked: Set<Key> = []                 // waiting for their pictures to load
    private var seq = 0
    private var pumping = false

    /// The views that show faces (their coordinators): told when one lands; asked whether they are scrolling.
    private let listeners = NSHashTable<AnyObject>.weakObjects()

    /// Counters for the bench and the recorder (never entry text).
    private(set) var rendered = 0, renderedNow = 0, renderedQueued = 0, incomplete = 0, gaveUp = 0, hits = 0, standIns = 0
    /// Hero theme fix · 5 — faces drawn again because their photo arrived.
    private(set) var arrivals = 0
    private(set) var renderMs = 0.0, renderMsMax = 0.0
    var cachedCount: Int { faces.count }
    var cachedMB: Double { Double(bytes) / 1_048_576 }
    var pending: Int { jobs.count + parked.count }

    private var memoryObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private init() {
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacCardFaces.shared.trim(to: 0) }
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacCardFaces.shared.styleDirty = true }
        }
    }

    // MARK: keys

    /// What a card draws (parity C10 / C11 / the proposal's strip): an edit the view doesn't see still changes the key.
    static func fields(_ n: Node) -> Int {
        var h = Hasher()
        h.combine(n.title); h.combine(n.summary); h.combine(n.descriptionOnCard); h.combine(n.tags)
        h.combine(n.coverImageRelativePath); h.combine(n.heroCrop); h.combine(n.updatedAt); h.combine(n.createdAt)
        h.combine(n.items.count); h.combine(n.relativeTimestamp)
        return h.finalize()
    }

    /// An entry the view saw change: its faces are stale (a new generation in every key).
    func invalidate(_ id: String) { gens[id, default: 0] += 1 }

    /// Hero theme fix · 5 — an entry's photo arrived (its file was on its way when the face was drawn): its faces are
    /// stale, and the cells showing it pick their face again (drawn with the photo now).
    func refresh(_ id: String) {
        invalidate(id)
        arrivals += 1
        for case let c as MacEntryCollectionView.Coordinator in listeners.allObjects { c.entryChanged(id) }
    }

    func key(_ n: Node, size: CGSize, dark: Bool, scale: CGFloat, font: EntryBodyFont) -> Key {
        Key(id: n.id, fields: Self.fields(n), gen: gens[n.id] ?? 0,
            wPx: Int((size.width * scale).rounded()), hPx: Int((size.height * scale).rounded()),
            dark: dark, font: font, scale100: Int((scale * 100).rounded()), style: style)
    }

    // MARK: the style stamp (the settings every card reads)

    private var styleDirty = true
    private var styleValue = 0
    /// Bumped when the stamp changes (the views re-pick every card's face).
    private(set) var styleGeneration = 0

    var style: Int {
        if styleDirty {
            styleDirty = false
            let s = Self.styleSignature()
            if s != styleValue { styleValue = s; styleGeneration += 1; announceStyle() }
        }
        return styleValue
    }

    private static let tuningKeys = [
        TileTuningKey.heroPercent_2col, TileTuningKey.heroPercent_3col, TileTuningKey.heroBottomPadding_2col,
        TileTuningKey.heroBottomPadding_3col, TileTuningKey.titleBaseSize_2col, TileTuningKey.titleBaseSize_3col,
        TileTuningKey.titleHPadding_2col, TileTuningKey.titleHPadding_3col, TileTuningKey.titleTracking_2col,
        TileTuningKey.titleTracking_3col, TileTuningKey.titleLineSpacing_2col, TileTuningKey.titleLineSpacing_3col,
        TileTuningKey.titleLineLimit_2col, TileTuningKey.titleLineLimit_3col, TileTuningKey.titleMinScale_2col,
        TileTuningKey.titleMinScale_3col, TileTuningKey.titleMaxScale_2col, TileTuningKey.titleMaxScale_3col,
        TileTuningKey.titleAnchor_3col, TileTuningKey.deckBaseSize_2col, TileTuningKey.deckTracking_2col,
        TileTuningKey.deckLineSpacing_2col, TileTuningKey.deckLineLimit_2col, TileTuningKey.metaBaseSize_2col,
        TileTuningKey.metaTracking_2col, TileTuningKey.spacingDatelineToTitle_2col, TileTuningKey.spacingTitleToDeck_2col,
        TileTuningKey.spacingDeckToTags_2col, TileTuningKey.bottomPadding_2col, TileTuningKey.bottomPadding_3col,
        TileTuningKey.hairlineOpacity_2col, TileTuningKey.gradientCircleScale_2col, TileTuningKey.gradientCircleScale_3col,
        TileTuningKey.gradientBlurScale_2col, TileTuningKey.gradientBlurScale_3col, TileTuningKey.gradientOffsetScale_2col,
        TileTuningKey.gradientOffsetScale_3col, TileTuningKey.gradientVignette_2col, TileTuningKey.gradientVignette_3col,
    ]

    /// Everything outside the entry that today's card reads (computed only after a defaults change).
    private static func styleSignature() -> Int {
        let d = UserDefaults.standard
        var h = Hasher()
        h.combine(CardContentPresentation.isProposal)
        let gf = GoodFlowSettings.shared
        h.combine(HeroResolver.theme.rawValue)
        if HeroResolver.goodFlow {
            h.combine(gf.framing(.dark)); h.combine(gf.framing(.light)); h.combine(gf.variant.rawValue); h.combine(gf.partsFloor)
        }
        h.combine(String(describing: FlutedGlass.shared.active(.grid)))
        for k in tuningKeys { h.combine(String(describing: d.object(forKey: k))) }
        for dark in [true, false] {
            h.combine(String(describing: CardHeroFade.current(dark: dark)))
            h.combine(Double(CardSurfaceResolved.shadowRadius(dark: dark))); h.combine(Double(CardSurfaceResolved.shadowY(dark: dark)))
            h.combine(Double(CardSurfaceResolved.rimWidth(dark: dark))); h.combine(CardSurfaceResolved.embossEnabled(dark: dark))
        }
        h.combine(Double(CardSurfaceResolved.baseLightness))
        #if DEBUG || TESTFLIGHT
        if AppearanceTuning.isLive { h.combine(d.data(forKey: AppearanceTuning.storageKey)) }
        #endif
        #if DEBUG
        h.combine(d.bool(forKey: "CardHideText"))
        #endif
        return h.finalize()
    }

    // MARK: lookups

    /// `k`'s complete face is made (no use recorded).
    func has(_ k: Key) -> Bool { faces[k]?.complete ?? false }

    func cached(_ k: Key) -> Face? {
        guard let f = faces[k] else { return nil }
        useTick += 1; lastUse[k] = useTick; hits += 1
        return f
    }

    /// The newest face of the same card in the same look at another size (a stand-in to scale).
    func standIn(for k: Key) -> Face? {
        guard let nk = newest[k.look], let f = faces[nk] else { return nil }
        useTick += 1; lastUse[nk] = useTick; standIns += 1
        return f
    }

    // MARK: making faces

    /// Make `k`'s face now (a cell that has nothing to show). A face drawn before its pictures landed is returned (and
    /// shown) and drawn again, queued, once they land.
    func renderNow(_ k: Key, node: Node, ctx: Context) -> Face? {
        if let f = faces[k] { return f }
        let (face, probe) = render(k, node: node, ctx: ctx, held: MacCardFaceHeld())
        renderedNow += 1
        if let face, !face.complete, let probe {
            park(k, node: node, ctx: ctx, priority: .visible, tries: 1, loads: probe.loads, held: probe.held)
        }
        return face
    }

    /// Queue `k` (a lower `priority` value goes first; a queued job is raised, never lowered).
    func request(_ k: Key, node: Node, ctx: Context, priority: Priority) {
        if let f = faces[k], f.complete { return }
        if parked.contains(k) { return }
        if var j = jobs[k] {
            if priority < j.priority { j.priority = priority; jobs[k] = j }
            return
        }
        seq += 1
        jobs[k] = Job(key: k, node: node, ctx: ctx, priority: priority, seq: seq)
        schedule()
    }

    /// Drop queued warm jobs (a new scope or size takes their place).
    func dropWarm() {
        for (k, j) in jobs where j.priority == .warm { jobs[k] = nil }
    }

    /// Room for warm faces (the budget, less one face of slack).
    var warmRoom: Bool { bytes < budgetBytes - (2 << 20) }

    private func park(_ k: Key, node: Node, ctx: Context, priority: Priority, tries: Int, loads: [() async -> Void],
                      held: MacCardFaceHeld) {
        guard !parked.contains(k) else { return }
        parked.insert(k)
        Task { @MainActor in
            for l in loads { await l() }
            let s = MacCardFaces.shared
            s.parked.remove(k)
            // Drawn again with its pictures (once: a photo that never loads is not chased).
            // Drawn again at once (ahead of the queue): its pictures are in the caches now.
            s.seq += 1
            s.jobs[k] = Job(key: k, node: node, ctx: ctx, priority: .visible, seq: s.seq, tries: tries, held: held)
            s.schedule()
        }
    }

    private func schedule() {
        guard !pumping, !jobs.isEmpty else { return }
        pumping = true
        // A later turn of the run loop, so the frame that asked is committed first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { MainActor.assumeIsolated { MacCardFaces.shared.pump() } }
    }

    private var busy: Bool {
        listeners.allObjects.contains { ($0 as? MacEntryCollectionView.Coordinator)?.facesBusy ?? false }
    }

    /// Up to ~5 ms of renders a turn: visible first, then ahead (one a turn while scrolling), then warm (only when
    /// nothing scrolls or scales). Waits 50 ms when only warm work is left and a view is busy.
    private func pump() {
        pumping = false
        guard !jobs.isEmpty else { return }
        let t0 = CACurrentMediaTime()
        var did = 0, blocked = false
        while let j = jobs.values.min(by: { ($0.priority, $0.seq) < ($1.priority, $1.seq) }) {
            let busy = self.busy
            if j.priority > .visible && parked.count >= Self.maxParked { blocked = true; break }   // a landing park resumes it
            if j.priority == .warm && (busy || !warmRoom) {
                if !warmRoom { dropWarm(); break }
                pumping = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { MacCardFaces.shared.pump() } }
                return
            }
            if j.priority == .ahead && busy && did > 0 { break }
            jobs[j.key] = nil
            if let f = faces[j.key], f.complete { continue }
            let (face, probe) = render(j.key, node: j.node, ctx: j.ctx, held: j.held, accept: j.tries >= Self.maxTries)
            renderedQueued += 1
            did += 1
            if let face, !face.complete, let probe {
                park(j.key, node: j.node, ctx: j.ctx, priority: j.priority, tries: j.tries + 1, loads: probe.loads, held: probe.held)
            }
            // Only a complete face is announced: a partial one (its picture or photo not in yet) would replace a cell's
            // scaled stand-in with the card's bare ground for a turn. It is drawn again once they land.
            if let face, face.complete { announce(face) }
            if CACurrentMediaTime() - t0 > 0.005 { break }
        }
        if !blocked { schedule() }
    }

    /// One face: today's card SwiftUI through `ImageRenderer` at the key's pixel size.
    private func render(_ k: Key, node: Node, ctx: Context, held: MacCardFaceHeld,
                        accept: Bool = false) -> (Face?, MacCardFaceProbe?) {
        let t0 = CACurrentMediaTime()
        let probe = MacCardFaceProbe(held: held)
        let size = k.size, scale = CGFloat(k.scale100) / 100
        let content = MacCardFaceContent(node: node, size: size)
            .environment(ctx.store)
            .environment(ctx.router)
            .environment(ctx.selection)
            .environment(\.appBodyFont, k.font)
            .environment(\.colorScheme, k.dark ? .dark : .light)
            .environment(\.displayScale, scale)
            .environment(\.blobFieldPaused, true)
            .environment(\.macCardFaceProbe, probe)
            .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: content.environment(\.blobLookSync, true))   // blob pilot: the still in the snapshot
        r.scale = scale
        r.isOpaque = false
        let img = Perf.interval("cardFace.render") { r.cgImage }
        let ms = (CACurrentMediaTime() - t0) * 1000
        rendered += 1; renderMs += ms; renderMsMax = max(renderMsMax, ms)
        if !probe.complete { incomplete += 1; if accept { gaveUp += 1 } }
        Perf.mark(String(format: "cardface %@ %.1fms", probe.complete ? "made" : "made-partial", ms))
        guard let img else { return (nil, probe) }
        let face = Face(key: k, image: img, complete: probe.complete || accept, photo: probe.photo)
        if face.complete { store(face) }   // a partial face is only ever shown by `renderNow`'s cell, never kept
        return (face, probe)
    }

    private func store(_ f: Face) {
        if let old = faces[f.key] { bytes -= Self.cost(old.image) }
        faces[f.key] = f
        bytes += Self.cost(f.image)
        useTick += 1; lastUse[f.key] = useTick
        newest[f.key.look] = f.key
        trim(to: budgetBytes)
    }

    private func trim(to budget: Int) {
        guard bytes > budget else { return }
        let order = lastUse.sorted { $0.value < $1.value }.map(\.key)
        for k in order where bytes > budget {
            if let f = faces.removeValue(forKey: k) {
                bytes -= Self.cost(f.image)
                if newest[k.look] == k { newest[k.look] = nil }
            }
            lastUse[k] = nil
        }
    }

    private static func cost(_ i: CGImage) -> Int { i.bytesPerRow * i.height }

    /// Sweep 2c · 6 fix (SF3) — Cards left a while ago / the app in the background: every cached face goes (a card still
    /// on a cell keeps the face its cell holds), queued warm work too.
    func releaseAll() { dropWarm(); trim(to: 0) }

    // MARK: listeners

    func listen(_ c: MacEntryCollectionView.Coordinator) { listeners.add(c) }

    private func announce(_ f: Face) {
        for case let c as MacEntryCollectionView.Coordinator in listeners.allObjects { c.faceLanded(f) }
    }
    private func announceStyle() {
        let ls = listeners.allObjects
        DispatchQueue.main.async {
            MainActor.assumeIsolated { for case let c as MacEntryCollectionView.Coordinator in ls { c.styleChanged() } }
        }
    }

    // MARK: the shared layers (shadow, outline, glow, badge): one picture per size / appearance

    private var shared: [String: CGImage] = [:]
    /// Points of room around the card for the shadow and the glow (the picture's frame is the card's, outset by it).
    static func shadowMargin(_ size: CGSize, dark: Bool) -> CGFloat {
        let s = min(size.width / 360, 1)
        return ceil(2 * CardSurfaceResolved.shadowRadius(dark: dark) * s + abs(CardSurfaceResolved.shadowY(dark: dark) * s)) + 2
    }
    static let glowMargin: CGFloat = 24
    static let badgeMargin: CGFloat = 6

    private func sharedImage<V: View>(_ name: String, _ view: V, scale: CGFloat, dark: Bool) -> CGImage? {
        if let i = shared[name] { return i }
        let r = ImageRenderer(content: view.environment(\.colorScheme, dark ? .dark : .light).environment(\.displayScale, scale).environment(\.blobLookSync, true))
        r.scale = scale
        r.isOpaque = false
        guard let i = r.cgImage else { return nil }
        if shared.count > 64 { shared.removeAll() }   // sizes come and go with the window: keep the recent ones only
        shared[name] = i
        return i
    }

    func shadow(_ size: CGSize, dark: Bool, scale: CGFloat) -> CGImage? {
        let m = Self.shadowMargin(size, dark: dark)
        return sharedImage("shadow \(Int(size.width * scale))x\(Int(size.height * scale)) \(dark) \(scale) \(style)",
                           MacCardShadowContent(size: size).padding(m), scale: scale, dark: dark)
    }
    func glow(_ size: CGSize, scale: CGFloat) -> CGImage? {
        sharedImage("glow \(Int(size.width * scale))x\(Int(size.height * scale)) \(scale)",
                    MacCardGlowContent(size: size).padding(Self.glowMargin), scale: scale, dark: false)
    }
    func outline(_ size: CGSize, scale: CGFloat) -> CGImage? {
        sharedImage("outline \(Int(size.width * scale))x\(Int(size.height * scale)) \(scale)",
                    MacCardOutlineContent(size: size), scale: scale, dark: false)
    }
    func badge(picked: Bool, scale: CGFloat) -> CGImage? {
        sharedImage("badge \(picked) \(scale)", SelectionCheckBadge(isPicked: picked).padding(Self.badgeMargin), scale: scale, dark: false)
    }

    #if DEBUG || PERFLOG
    /// The bench's line (counts only).
    var summary: String {
        String(format: "faces made %d (now %d, queued %d, partial %d, kept partial %d) · %.1f ms mean, %.1f max · hits %d · stand-ins %d · cached %d, %.0f MB · pending %d",
               rendered, renderedNow, renderedQueued, incomplete, gaveUp, rendered > 0 ? renderMs / Double(rendered) : 0, renderMsMax,
               hits, standIns, cachedCount, cachedMB, pending)
    }
    #endif
}

/// Sweep 2c · 6 fix (SF3) — the card caches (faces ≤ 256 MB, pictures ≤ 192 MB) are let go when no one looks at Cards:
/// 30 s after the last Cards view stopped showing (another place or view, an entry open over it; back on Cards within
/// that time cancels it), and at once when the app goes to the background or a window closes. What a card cell holds
/// stays (the cards on screen never blank); back on Cards, the faces are made again, the screenful first (as at launch).
@MainActor
enum MacCardCacheRelease {
    /// Seconds after Cards stopped showing. DEBUG / bench `-MacCardCacheReleaseAfter <s>`.
    static let delay: Double = {
        #if DEBUG || PERFLOG
        if let v = UserDefaults.standard.object(forKey: "MacCardCacheReleaseAfter") as? String, let d = Double(v) { return d }
        if let d = UserDefaults.standard.object(forKey: "MacCardCacheReleaseAfter") as? Double { return d }
        #endif
        return 30
    }()
    private static var showing = Set<ObjectIdentifier>()
    private static var pending: Task<Void, Never>?
    private static var observers: [NSObjectProtocol] = []
    /// The last release (why, MB before; counts only) — the self-test and the log read it.
    private(set) static var last: (reason: String, facesMB: Double, picturesMB: Double, at: Date)?
    private(set) static var releases = 0

    /// A Cards collection view is showing (true) or not (false: hidden, covered by an entry, out of the window, gone).
    static func cards(_ view: AnyObject, showing on: Bool) {
        installObservers()
        let id = ObjectIdentifier(view)
        if on {
            showing.insert(id)
            pending?.cancel(); pending = nil
            return
        }
        showing.remove(id)
        guard showing.isEmpty, pending == nil, MacCardFaces.shared.cachedCount > 0 || MacCardPictures.shared.cachedCount > 0 else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            pending = nil
            if showing.isEmpty { release("Cards left \(Int(delay)) s ago") }
        }
    }

    static func release(_ reason: String) {
        pending?.cancel(); pending = nil
        let f = MacCardFaces.shared.cachedMB, p = MacCardPictures.shared.cachedMB
        guard f > 0 || p > 0 else { return }
        MacCardFaces.shared.releaseAll()
        MacCardPictures.shared.releaseAll()
        last = (reason, f, p, Date()); releases += 1
        NSLog("[MacCardCache] released (%@): faces %.0f MB, pictures %.0f MB → %.0f / %.0f MB", reason, f, p,
              MacCardFaces.shared.cachedMB, MacCardPictures.shared.cachedMB)
    }

    private static func installObservers() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacCardCacheRelease.release("background") }
        })
        observers.append(nc.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { n in
            // A window closed: only when no other app window is left in front (system panels and sheets disconnect
            // scenes of their own: measured, three in one self-test run).
            let gone = n.object as? UIScene
            MainActor.assumeIsolated {
                guard (gone as? UIWindowScene)?.session.role == .windowApplication else { return }
                let left = UIApplication.shared.connectedScenes.contains {
                    $0 !== gone && $0.session.role == .windowApplication && $0.activationState != .background && $0.activationState != .unattached
                }
                if !left { MacCardCacheRelease.release("window closed") }
            }
        })
    }
}

#endif
