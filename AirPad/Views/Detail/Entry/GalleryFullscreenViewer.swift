import SwiftUI
import AVKit
import UIKit

/// Stage 4.2 commit 7 — fullscreen viewer for `.imageVideo` entries.
/// Unified-media-viewer commit 2 (briefs/unified-media-viewer.md)
/// extended this from gallery-only to BOTH presentations: single-media
/// entries (`SingleMediaBody`) now present the same viewer with a
/// one-element `galleryItems` array, retiring the QuickLook-backed
/// `MediaFullscreenViewer`. The viewer assumes `galleryItems.count >= 1`
/// and clamps `startIndex` defensively (see `init`).
///
/// ## Features
///   • Swipeable paging across all items via a horizontal paging
///     `ScrollView` (`.scrollTargetBehavior(.paging)`); paging is gated
///     off whenever the current page is pinch-zoomed past 1× so the
///     inner pan gesture wins over page-turns. See
///     `briefs/unified-media-viewer.md` and the validating spike at
///     `briefs/spike-zoom-paging.md`.
///   • Per-item chrome at the bottom: Share / Copy / Set Hero / Delete.
///   • Top-of-view close button + index indicator (`3 / 7`).
///   • Image renders via `ZoomableImageView` (pinch + double-tap zoom);
///     video renders a static poster + play button (Option A revision of
///     `briefs/media-viewer-chrome.md`). Tapping play presents
///     `FullscreenVideoPlayer` over the viewer as a modal AVPlayer —
///     keeps every pager page uniformly image-shaped so paging snap
///     targets stay uniform across mixed image+video galleries.
///
/// ## Delete timing (Stage 4.2 commit 7 directive)
///
/// The card behind the sheet must NOT mutate while the viewer is up. We
/// achieve that by deferring the actual store-level delete until the
/// sheet has fully dismissed:
///
///   1. User taps Delete → confirmation dialog.
///   2. On confirm → `onRequestDelete(item)` callback fires; parent
///      (`GalleryBody`) stashes the ID in `pendingDeletion` @State.
///   3. Viewer calls `dismiss()` → sheet animates out.
///   4. `sheet(item:onDismiss:)` callback in `GalleryBody` fires AFTER
///      the dismiss animation completes → store delete runs there.
///   5. `@Observable` store notifies → `EntryCard` re-renders → if count
///      dropped 2→1, dispatch flips to `SingleMediaBody`.
///
/// User perceives: viewer fades out, then the entry updates to its new
/// state. No mid-sheet card mutation.
///
/// **Single delete per viewer session.** The viewer always dismisses on a
/// confirmed delete (even at count 3→2 where the gallery would still
/// exist). This keeps the timing rule simple and uniform; if the user
/// wants to delete more, they re-tap a tile to reopen at the new index.
///
/// ## Copy semantics
///
/// `Copy` writes a `UIImage` to `UIPasteboard.general` for image items.
/// Disabled for video items — `UIPasteboard` has no clean video-copy
/// affordance (the file URL would be in the iCloud sandbox and
/// unreachable to other apps), and the Share path handles video export
/// properly via the activity sheet.
struct GalleryFullscreenViewer: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass

    let galleryItems: [GalleryItem]
    let nodeID: String
    let parentItem: NodeItem
    let startIndex: Int
    /// Called when the user confirms deletion of an item. Parent must
    /// stash the ID and run the actual store delete in the sheet's
    /// `onDismiss` callback (see top-of-file delete-timing section).
    let onRequestDelete: (GalleryItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CorpusStore.self) private var store

    @State private var currentIndex: Int
    @State private var pendingDelete: GalleryItem? = nil
    #if DEBUG
    @State private var restProbe = PagedRestProbe()   // live-19 (3d)
    #endif
    /// live-18 (0b) — the item's named copy for the share sheet (never the stored UUID file).
    @State private var shareHandoff: DocumentHandoff? = nil
    /// Photos-style tap-to-toggle chrome (briefs/media-viewer-chrome.md).
    /// Both image and video poster pages flip this via their single-tap
    /// handlers; the play button on a poster page is a separate tap
    /// target that doesn't toggle.
    @State private var chromeVisible = true
    /// Interactive swipe-down-to-dismiss (Photos-style). `dismissTranslation`
    /// tracks the finger (both axes — the content may drift sideways; only
    /// vertical decides dismissal); `isDraggingToDismiss` latches once the
    /// vertical-dominant drag is claimed, so the transform + chrome fade only
    /// engage for a real dismiss drag and never for a page swipe. ★ These do NOT
    /// touch `chromeVisible` — that's user-toggled and must survive a spring-back.
    @State private var dismissTranslation: CGSize = .zero
    @State private var isDraggingToDismiss = false
    /// Set by a poster-page play tap → drives the `.fullScreenCover` that
    /// presents the modal AVPlayer. The pager itself never holds an
    /// AVPlayer (Option A — uniform image-shaped pages so paging snap
    /// targets stay uniform across mixed image+video galleries).
    @State private var playingItem: GalleryItem? = nil
    /// Gate for the one-shot initial scroll-position write. iOS 26 has a
    /// `.scrollTargetBehavior(.paging)` bug where a non-zero initial
    /// `.scrollPosition(id:)` value settles partially off-page; the
    /// workaround is to keep the position binding emitting `nil` during
    /// the first layout pass and flip it to the real index on the next
    /// runloop. `scrollPositionBinding` reads this flag.
    @State private var initialPositionApplied = false
    /// Per-page zoom flag, parallel to `galleryItems` by index. The current
    /// page's flag gates `.scrollDisabled` on the pager so paging only
    /// fires at zoom == 1 — when a page is zoomed in, horizontal drag
    /// pans the image instead of turning the page. Off-screen pages are
    /// reset to `false` defensively when `currentIndex` changes.
    @State private var pageZoomed: [Bool]
    /// #6 (launch list) — caption editing, now INLINE (was a modal alert). Tap
    /// the caption line → it becomes an in-place `TextField` (`isEditingCaption`
    /// swaps display→edit; `captionFocused` drives the keyboard). `captionDraft`
    /// is the edit buffer; `captionOverrides` is a session-local echo of just-
    /// saved captions (keyed by gallery-item id) so the line updates immediately
    /// — `galleryItems` is a snapshot and won't reflect the store write until the
    /// viewer reopens. Commit is on blur / Done; the actions hide while editing
    /// so they don't ride up with the keyboard, and the caption lifts above it.
    @State private var captionDraft = ""
    @State private var isEditingCaption = false
    @FocusState private var captionFocused: Bool
    @State private var captionOverrides: [String: String?] = [:]
    #if targetEnvironment(macCatalyst)
    /// Block 2 fixes (2.1) — the lightbox's keys on the Mac (`MacViewerKeys`): live while it is up.
    @State private var macKeys = MacLightboxKeys()
    #endif

    // Lightbox chrome — BAKED LITERALS (T device-dialed on TF 202608021326,
    // "reads clean"); the DEBUG tuner is deleted per tuner discipline. Plain
    // `let`s → zero UserDefaults reads in any config.
    //   topPad/bottomPad — chrome insets from the top / bottom screen edges.
    //   captionGap       — separation between caption and the action row.
    //   scrimOpacity     — the caption scrim's max darkness.
    //   scrimFade        — height of the soft clear→dark fade at the TOP of the
    //                      scrim; below it the scrim holds solid dark down past
    //                      the screen bottom (no hard edge when the caption lifts
    //                      for editing).
    private let glTopPad: Double = 0
    private let glBottomPad: Double = 14
    private let glCaptionGap: Double = 40
    private let glScrimOpacity: Double = 1.0
    private let glScrimFade: Double = 120

    // Interactive swipe-down-to-dismiss — SETTLED (device-judged) fixed `let`s.
    // These are NOT in the tuner: corner radius, spring, and dismiss thresholds
    // were dialed on device and are closed — exposing them re-opens a settled
    // question.
    //   distanceRef  — drag distance mapped to full progress (1.0).
    //   maxCorner    — content corner radius at full progress (0 at rest).
    //   chromeFade   — chrome opacity leaves this× faster than progress.
    //   claimRatio   — dy must exceed |dx|×this to CLAIM the drag (vertical dominance).
    //   commitDist / commitVel — release past either → dismiss.
    //   spring*      — spring-back animation on a short release.
    private let dismissDistanceRef: CGFloat = 240
    private let dismissMaxCorner: CGFloat = 28
    private let dismissChromeFade: CGFloat = 4
    private let dismissClaimRatio: CGFloat = 1.5
    private let dismissMinDistance: CGFloat = 12
    private let dismissCommitDistance: CGFloat = 140
    private let dismissCommitVelocity: CGFloat = 300
    private let dismissSpringResponse: Double = 0.32
    private let dismissSpringDamping: Double = 0.86

    // See-through dimming — BAKED LITERALS (T device-dialed on TF 202608021605);
    // the DEBUG tuner is deleted per tuner discipline. Plain `let`s → Debug and
    // Release identical, zero UserDefaults reads in any config. `Color.black` is
    // no longer opaque; the presenter (detail view / gallery) renders behind via
    // `.presentationBackground(.clear)`, and the black FADES with the drag. Both
    // blacks — the outer plate AND each page's own black slab — ride ONE shared
    // clock (`dismissFalloff`) so they can't drift apart (round-1's "two blacks on
    // two clocks" bug).
    //   dimAtRest      — outer plate opacity at rest (page black is always 1.0 at rest).
    //   dimFalloffRate — how fast both blacks fade; both hit 0 at progress 1/rate (≈0.385).
    //   scaleFloor     — content scale at full pull (1.0 at rest → this).
    // ★ KNOWN + ACCEPTED (T, do NOT "fix"): a hard FLICK dismiss (predictedEnd > 300
    // can commit at ~21% progress) can still flash a little page black — the drag-
    // distance falloff can't reach that case, and fully closing it would require
    // fading the black in the RELEASE animation instead. T weighed it and chose to
    // stop. Not an open bug.
    private let dimAtRest: Double = 1.00
    private let dimFalloffRate: Double = 2.60
    private let scaleFloor: Double = 0.53

    /// 0…1, from the VERTICAL drag only (`dy / distanceRef`, clamped).
    private var dismissProgress: CGFloat {
        max(0, min(1, dismissTranslation.height / dismissDistanceRef))
    }
    /// ★ THE ONE SHARED CLOCK for BOTH blacks: 1.0 at rest → 0 at progress 1/rate
    /// (default 0.625, before the dismiss threshold). The outer plate scales it by
    /// `dimAtRest`; each page's black slab consumes it directly (page rest = 1.0).
    private var dismissFalloff: Double {
        max(0, min(1, 1 - Double(dismissProgress) * dimFalloffRate))
    }
    /// The outer dimming plate's opacity — `dimAtRest` at rest → 0 (same clock).
    private var dimOpacity: Double { dimAtRest * dismissFalloff }
    private var dismissScale: CGFloat { CGFloat(1 - (1 - scaleFloor) * Double(dismissProgress)) }
    private var dismissCornerRadius: CGFloat { dismissMaxCorner * dismissProgress }
    /// Multiplied into the chrome's existing opacity so the chrome leaves fast as
    /// the drag begins — without touching `chromeVisible`.
    private var dismissChromeOpacity: CGFloat {
        max(0, min(1, 1 - dismissProgress * dismissChromeFade))
    }

    init(
        galleryItems: [GalleryItem],
        nodeID: String,
        parentItem: NodeItem,
        startIndex: Int,
        onRequestDelete: @escaping (GalleryItem) -> Void
    ) {
        self.galleryItems = galleryItems
        self.nodeID = nodeID
        self.parentItem = parentItem
        self.startIndex = startIndex
        self.onRequestDelete = onRequestDelete
        // Clamp the start index defensively in case the gallery shrank
        // between the tap-emit and the sheet present (e.g., a concurrent
        // delete from elsewhere). Without this clamp, an out-of-range
        // currentIndex would render an empty pager with no recovery.
        let clamped = min(max(0, startIndex), max(0, galleryItems.count - 1))
        _currentIndex = State(initialValue: clamped)
        _pageZoomed = State(initialValue: Array(repeating: false, count: galleryItems.count))
    }

    private var currentItem: GalleryItem? {
        guard galleryItems.indices.contains(currentIndex) else { return nil }
        return galleryItems[currentIndex]
    }

    private var isCurrentPageZoomed: Bool {
        guard pageZoomed.indices.contains(currentIndex) else { return false }
        return pageZoomed[currentIndex]
    }

    /// Bridges the `Int` `currentIndex` to the `Binding<Int?>` shape that
    /// `.scrollPosition(id:)` requires. Nil writes (which the modifier
    /// can emit mid-scroll) are dropped — we never want to lose the
    /// active page index.
    ///
    /// Until `initialPositionApplied` flips (one-shot in `.onAppear`),
    /// the getter returns `nil` so the scroll view doesn't try to
    /// position itself during the first (potentially mis-sized) layout
    /// pass. Workaround for iOS 26's paging-position-off bug; see
    /// `initialPositionApplied`.
    private var scrollPositionBinding: Binding<Int?> {
        Binding(
            get: { initialPositionApplied ? currentIndex : nil },
            set: { newValue in
                if let newValue { currentIndex = newValue }
            }
        )
    }

    private func pageZoomBinding(for index: Int) -> Binding<Bool> {
        Binding(
            get: { pageZoomed.indices.contains(index) ? pageZoomed[index] : false },
            set: { newValue in
                guard pageZoomed.indices.contains(index) else { return }
                pageZoomed[index] = newValue
            }
        )
    }

    /// Photos-style interactive swipe-down-to-dismiss. Claims only a clearly
    /// vertical downward drag (so horizontal page swipes are untouched); bails
    /// on a zoomed page (its inner scroll view pans) or while editing a caption.
    private var dismissDragGesture: some Gesture {
        DragGesture(minimumDistance: dismissMinDistance)
            .onChanged { value in
                // Zoomed pages pan via the inner UIScrollView; caption editing
                // owns the keyboard — leave both entirely alone.
                guard !isCurrentPageZoomed, !isEditingCaption else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if !isDraggingToDismiss {
                    // Claim ONLY a clearly-vertical downward drag; until claimed,
                    // do nothing (no transform, no state write) so the horizontal
                    // pager keeps clean sideways swipes.
                    guard dy > 0, dy > abs(dx) * dismissClaimRatio else { return }
                    isDraggingToDismiss = true
                }
                // Track both axes — the content may drift sideways with the thumb;
                // only vertical (`dismissProgress`) decides dismissal.
                dismissTranslation = value.translation
            }
            .onEnded { value in
                guard isDraggingToDismiss else {
                    dismissTranslation = .zero
                    return
                }
                if value.translation.height > dismissCommitDistance
                    || value.predictedEndTranslation.height > dismissCommitVelocity {
                    dismiss()
                } else {
                    // Short release → spring back to rest, chrome restored (its
                    // opacity keys off `chromeVisible`, which we never touched).
                    withAnimation(.spring(response: dismissSpringResponse,
                                          dampingFraction: dismissSpringDamping)) {
                        dismissTranslation = .zero
                        isDraggingToDismiss = false
                    }
                }
            }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(dimOpacity).ignoresSafeArea()   // drag-driven dimming plate (see-through)

            // No GeometryReader: each page sizes itself with
            // `.containerRelativeFrame([.horizontal, .vertical])`, the
            // canonical iOS 17+ paging-page-size pattern. The scroll
            // container's stride and the page width are then guaranteed
            // to match, which is what `.scrollTargetBehavior(.paging)`
            // assumes. The earlier `GeometryReader { proxy.size.width }`
            // setup didn't guarantee that match, and on iOS 26 fed the
            // paging-position-off bug — pages landed partially scrolled.
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(galleryItems.enumerated()), id: \.element.id) { idx, gItem in
                        GalleryFullscreenPage(
                            galleryItem: gItem,
                            nodeID: nodeID,
                            parentItem: parentItem,
                            isZoomed: pageZoomBinding(for: idx),
                            // FIX 1 — the page's own black slab rides the SAME
                            // shared clock as the outer plate (1.0 at rest → 0),
                            // so the two blacks can't fade at different rates.
                            blackOpacity: dismissFalloff,
                            onSingleTap: {
                                // While editing a caption, a tap on the image
                                // commits + dismisses the keyboard rather than
                                // toggling chrome.
                                if captionFocused {
                                    captionFocused = false
                                } else {
                                    withAnimation(.easeInOut) {
                                        chromeVisible.toggle()
                                    }
                                }
                            },
                            onRequestPlay: { playingItem = gItem }
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        #if DEBUG
                        .pagedRestProbe(restProbe, index: idx)
                        #endif
                        .id(idx)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            #if DEBUG
            .pagedRestLogger(restProbe, "viewer", leading: 0, pitch: nil, count: galleryItems.count)
            #endif
            .scrollPosition(id: scrollPositionBinding)
            // Paging-only-at-zoom==1: when the visible page is zoomed,
            // its inner UIScrollView swallows horizontal drag to pan
            // the image rather than the outer ScrollView paging.
            // (Validated in `briefs/spike-zoom-paging.md`.)
            // Also gate paging OFF while editing a caption — the current item
            // must stay put so the commit-on-blur writes to the right page — and
            // once a dismiss drag is claimed (folded into the ONE gate, not a
            // second). ★ SIM-VERIFY: flipping this mid-gesture may cancel the
            // in-flight drag; if it does, report it (fallback: drop the
            // `isDraggingToDismiss` term and rely on vertical-dominance alone).
            .scrollDisabled(isCurrentPageZoomed || isEditingCaption || isDraggingToDismiss)
            .ignoresSafeArea()
            // One-shot: flip the scroll-position gate on the next runloop
            // so the binding transitions from `nil → currentIndex` AFTER
            // initial layout has settled the page sizes. On iOS 26, this
            // avoids the `.scrollTargetBehavior(.paging)` partial-page
            // settlement bug that fires when a non-zero initial
            // scrollPosition value is applied during the first layout.
            .onAppear {
                guard !initialPositionApplied else { return }
                DispatchQueue.main.async {
                    initialPositionApplied = true
                }
            }
            // Off-screen pages: clear any stale zoom flag so they don't
            // un-gate paging if the user lands back on them. The actual
            // UIScrollView zoom state on a recycled LazyHStack page will
            // re-fire `scrollViewDidZoom` and rewrite the flag if it's
            // still zoomed in when it scrolls back on.
            .onChange(of: currentIndex) { _, newIndex in
                for i in pageZoomed.indices where i != newIndex {
                    pageZoomed[i] = false
                }
            }
            // Swipe-down-to-dismiss transform — applied to the PAGES only, not
            // `Color.black`: the black stays full-bleed behind the shrinking,
            // rounding, drifting content, which is what makes the scale read.
            // Identity at rest (progress 0 → scale 1, corner 0, offset .zero).
            .clipShape(RoundedRectangle(cornerRadius: dismissCornerRadius, style: .continuous))
            .scaleEffect(dismissScale, anchor: .center)
            .offset(dismissTranslation)

            VStack {
                // Top bar hides entirely while editing a caption (focus the
                // field, nothing competing above it).
                topBar
                    .opacity((chromeVisible && !isEditingCaption ? 1 : 0) * Double(dismissChromeOpacity))
                    .animation(.easeInOut, value: chromeVisible)
                    .animation(.easeInOut, value: isEditingCaption)
                Spacer()
                // Bottom chrome — ONE vertical group: caption (an in-place
                // editable field) above, glass action glyphs below, over a
                // caption-sized gradient scrim. Fades together with
                // `chromeVisible`. While editing, the caption lifts above the
                // keyboard and the actions hide (inside `bottomChrome`) so they
                // don't ride up with it.
                if let current = currentItem {
                    bottomChrome(for: current)
                        .opacity((chromeVisible ? 1 : 0) * Double(dismissChromeOpacity))
                        .animation(.easeInOut, value: chromeVisible)
                }
            }
        }
        // Interactive swipe-down-to-dismiss (Photos-style). On the ZStack so it
        // sees touches anywhere on the page; `.simultaneousGesture` so it coexists
        // with the pager / zoom / tap-to-toggle. Vertical-dominance gate keeps it
        // off horizontal page swipes; zoom + caption editing bail entirely.
        .simultaneousGesture(dismissDragGesture)
        // ws-dark-light-mode — the media viewer is a LIGHTBOX, not an app
        // surface. Its background is the user's arbitrary photo/video, so its
        // chrome's contrast is against unknown imagery, not the palette — it
        // must NOT follow the app theme. Pin it dark in BOTH modes (permanent
        // dark scrim `Color.black` above + permanent light chrome, Apple-Photos
        // style) so the bottom action bar never renders as a light frosted bar.
        //
        // ★ Use `.environment(\.colorScheme, .dark)`, NOT `.preferredColorScheme`.
        // `.preferredColorScheme` is a WINDOW/scene-level preference: presenting
        // flipped the whole window to dark and dismissing flipped it back, which
        // — once `.presentationBackground(.clear)` (below) let the presenter
        // render during the transition — showed as a 1–2 frame DARK-THEME flash
        // of the detail view in light mode (invisible in dark: presenter already
        // dark). `.environment(\.colorScheme,)` styles only THIS subtree (the
        // lightbox chrome) and expresses no scene preference, so the presenting
        // window's appearance is untouched. Do NOT "correct" this back to
        // `.preferredColorScheme` — it reintroduces the flash.
        .environment(\.colorScheme, .dark)
        // See-through presentation — applied ONCE here inside the viewer (not at
        // both call sites): the presenter (the detail view / gallery) renders
        // behind, so the lightbox lifts off it Photos-style rather than sitting
        // on a black plate. Confirmed on the literal viewer in the Simulator over
        // a seeded real gallery node — the detail view's hero gradient bleeds
        // through the dimming plate.
        .presentationBackground(.clear)
        // Modal native player for video posters. AVPlayerViewController
        // gets the entire screen — its own transport, fullscreen, and PiP
        // surfaces all light up; nothing in the AirPad pager competes for
        // body taps. Dismissing returns to the poster page.
        .appFullScreenCover(item: $playingItem) { item in
            FullscreenVideoPlayer(
                galleryItem: item,
                nodeID: nodeID,
                parentItem: parentItem
            )
            .macSheetClose()   // Mac D0.11 — the player closed only by a drag down
        }
        .confirmationDialog(
            "Delete this item?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { item in
            Button("Delete", role: .destructive) {
                onRequestDelete(item)
                pendingDelete = nil
                dismiss()
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
        .appSheet(item: $shareHandoff) { handoff in
            DocumentShareSheet(handoff: handoff)
                .macSheetClose()   // Mac D0.11
        }
        // Release the playback audio session when the viewer is torn down.
        // Per-page pauses already happen on scroll-off / disappear, but the
        // shared `.playback` category lingers active until something
        // deactivates it; doing it here frees other apps' audio routing
        // back up the moment the viewer is gone. See
        // `PlaybackAudioSession` for the why-it's-shared rationale.
        .onDisappear {
            // E fix-up 6 (M2): not while a video plays on in Picture in Picture.
            if !SharedVideoPlayback.shared.anyPictureInPicture { PlaybackAudioSession.deactivate() }
        }
        #if targetEnvironment(macCatalyst)
        // Block 2 fixes (2.1, real clicks: Esc left the lightbox up, and Space opened Quick Look on the photo under it) —
        // the lightbox is a viewer like Quick Look (`MacViewerKeys`): Esc or Space closes it, ← / → step the photos, ⌘O
        // opens a copy of the shown one; the item under it is held off meanwhile (Space can't reach it). A caption being
        // edited keeps its keys.
        .onAppear {
            let box = macKeys
            box.live = true
            box.token = MacViewerKeys.open(
                count: galleryItems.count,
                close: { dismiss() },
                step: { d in
                    let n = currentIndex + d
                    guard galleryItems.indices.contains(n), !isCurrentPageZoomed, !isEditingCaption else { return nil }
                    currentIndex = n
                    return n
                },
                isLive: { [weak box] in box?.live ?? false },
                openCurrent: {
                    guard let it = currentItem else { return }
                    Task {
                        guard let u = await store.resolveGalleryItemURL(it, nodeID: nodeID, fallbackParentItem: parentItem) else { return }
                        await MacDocumentActions.openCopy(of: u, named: AttachmentName.base(for: it), ext: u.pathExtension)
                    }
                },
                owns: { _ in isEditingCaption })
            MacProofLog.note("2.1", "lightbox open: Esc / Space close it, arrows step (\(galleryItems.count) items)")
        }
        .onDisappear {
            macKeys.live = false
            MacViewerKeys.close(macKeys.token)
            MacLightboxKeys.keepFieldFromComingBack()
        }
        #endif
        // #6 — inline caption editing. The Done button rides the keyboard (the
        // caption is multiline, so Return inserts a newline rather than
        // committing); tapping the image also commits (see `onSingleTap`).
        .toolbar {
            if isEditingCaption {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { captionFocused = false }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack {
            chromeGlyphButton("xmark") { dismiss() }
                .accessibilityLabel("Close viewer")
                .help("Close viewer")
            Spacer()
            counterLabel
            Spacer()
            // ••• — the labelled overflow actions (Copy, Set as Hero), moved off
            // the bottom bar (Photos split: only universally-legible glyphs stay
            // at the bottom). Both are image-only, so for a video item the menu
            // would be empty — hide it and balance the × with a spacer so the
            // counter stays centered.
            if let item = currentItem, item.mediaType == .image {
                Menu {
                    Button {
                        Task { await resolveAndCopy(item) }
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button {
                        Task { await store.setCoverImage(relativePath: item.file, nodeID: nodeID) }
                    } label: { Label("Set as Hero", systemImage: "photo.badge.checkmark") }
                } label: {
                    chromeGlyph("ellipsis")
                }
                .accessibilityLabel("More")
                .help("More")
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal)
        .padding(.top, CGFloat(glTopPad))
    }

    /// Centered page counter — bare white text with a soft shadow, the way
    /// Photos renders its date/time label (no container). The interactive glyphs
    /// carry the liquid-glass plates; the counter isn't a control.
    private var counterLabel: some View {
        Text("\(currentIndex + 1) / \(galleryItems.count)")
            .font(appFont.font(size: 16, weight: .medium, relativeTo: .callout))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            .frame(height: 44)
    }

    /// #6 — caption for `item`, preferring a just-saved session override over
    /// the (snapshot) model value so edits show immediately.
    private func effectiveCaption(for item: GalleryItem) -> String? {
        if let override = captionOverrides[item.id] { return override }
        return item.caption
    }

    /// #6 — INLINE caption line. Displays the caption (or a muted "Add caption…"
    /// affordance) as tappable text; tapping swaps it to an in-place multiline
    /// `TextField` and raises the keyboard, so the type appears directly on the
    /// caption area. Commit is on blur. Works for images and videos.
    @ViewBuilder
    private func captionLine(for item: GalleryItem) -> some View {
        let caption = effectiveCaption(for: item)
        let hasCaption = !(caption ?? "").isEmpty
        Group {
            if isEditingCaption {
                TextField("Add caption…", text: $captionDraft, axis: .vertical)
                    .focused($captionFocused)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .lineLimit(1...6)
                    // Commit on blur (Done, tap-away, or interactive dismiss) and
                    // drop back to display mode. Fires while the field is still
                    // mounted (isEditingCaption flips only here).
                    .onChange(of: captionFocused) { _, focused in
                        if !focused {
                            saveCaption()
                            isEditingCaption = false
                        }
                    }
            } else if hasCaption {
                Text(caption ?? "")
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .onTapGesture { beginEditingCaption(item) }
            } else {
                Label("Add caption…", systemImage: "text.badge.plus")
                    .foregroundStyle(.white.opacity(0.6))
                    .onTapGesture { beginEditingCaption(item) }
            }
        }
        .font(appFont.font(size: 16, relativeTo: .callout))
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }

    /// Seeds the edit buffer from the current caption and focuses the field on
    /// the next runloop (so the just-swapped-in TextField exists to receive focus).
    private func beginEditingCaption(_ item: GalleryItem) {
        captionDraft = effectiveCaption(for: item) ?? ""
        isEditingCaption = true
        DispatchQueue.main.async { captionFocused = true }
    }

    /// #6 — commits the draft to the store and echoes it locally so the caption
    /// line refreshes without waiting on the snapshot `galleryItems` to reload.
    private func saveCaption() {
        guard let item = currentItem else { return }
        let trimmed = captionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        captionOverrides[item.id] = trimmed.isEmpty ? nil : trimmed
        Task {
            await store.setGalleryItemCaption(
                entryID: parentItem.id,
                nodeID: nodeID,
                galleryItemID: item.id,
                caption: captionDraft
            )
        }
    }

    /// The bottom chrome group: caption above, glass action glyphs below, over a
    /// caption-sized gradient scrim. ONE vertical group with real separation
    /// (`glCaptionGap`) so the caption never competes with the actions. The scrim
    /// is a `.background` so it's SIZED TO THE CONTENT and bleeds to the screen
    /// bottom via `ignoresSafeArea`. While editing, the ACTIONS HIDE (so they
    /// don't ride up with the keyboard) and the caption field lifts above it.
    private func bottomChrome(for item: GalleryItem) -> some View {
        let hasCaption = !(effectiveCaption(for: item) ?? "").isEmpty
        return VStack(spacing: CGFloat(glCaptionGap)) {
            captionLine(for: item)
            if !isEditingCaption {
                actionRow(for: item)
            }
        }
        .padding(.top, 18)                        // fade headroom above the caption
        .padding(.bottom, CGFloat(glBottomPad))
        .background(alignment: .top) {
            // Caption scrim — a GRADIENT (not a material). A soft clear→dark fade
            // (`glScrimFade` tall) over the caption, then SOLID dark held all the
            // way down past the screen bottom via `ignoresSafeArea(.all)` — so the
            // dark end is never a hard mid-screen edge when the caption lifts above
            // the keyboard for editing (it's off-screen / under the keyboard).
            // Shown for a real caption OR while editing; an empty, non-editing
            // caption gets no scrim (chrome for nothing).
            if hasCaption || isEditingCaption {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, .black.opacity(glScrimOpacity)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: CGFloat(glScrimFade))
                    Rectangle()
                        .fill(Color.black.opacity(glScrimOpacity))
                        .frame(maxHeight: .infinity)
                }
                .ignoresSafeArea(.all, edges: .bottom)
                .allowsHitTesting(false)
            }
        }
    }

    /// Bare Share + Delete glyphs — no labels (the label stacking is what made
    /// the old bar tall), no glass. Share leads, Delete trails, aligned to the
    /// caption's horizontal inset. Copy + Set-as-Hero now live in the top ••• menu.
    private func actionRow(for item: GalleryItem) -> some View {
        HStack {
            chromeGlyphButton("square.and.arrow.up") {
                Task { await resolveAndShare(item) }
            }
            .help("Share").accessibilityLabel("Share")
            .accessibilityIdentifier("galleryShare-\(item.id)")
            Spacer()
            chromeGlyphButton("trash", tint: .red) {
                pendingDelete = item
            }
            .help("Delete").accessibilityLabel("Delete")
        }
        .padding(.horizontal, 22)
    }

    /// A single chrome glyph in a LIQUID-GLASS circle — Photos-parity container,
    /// and image-aware for free: the glass is a live material that frosts/adapts
    /// to whatever's behind it, so the white glyph stays legible over a bright or
    /// dark image without hand-tinting. `.glassEffect` on iOS 26, `.ultraThinMaterial`
    /// fallback below (via `ViewerGlassCircle`). The glass sits INSIDE the fading
    /// `chromeVisible` group — this is the pattern the gallery's original chrome
    /// used and that fades fine (glass-on-content in a fading ancestor); the band
    /// finding was the different `Color.clear`-background-plate case. 44×44 tap
    /// target. Shared by × · ••• · Share · Delete and used as the ••• Menu label.
    private func chromeGlyph(_ systemImage: String, tint: Color = .white) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .modifier(ViewerGlassCircle())
    }

    private func chromeGlyphButton(
        _ systemImage: String,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { chromeGlyph(systemImage, tint: tint) }
            .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func resolveAndShare(_ item: GalleryItem) async {
        guard let url = await store.resolveGalleryItemURL(
            item,
            nodeID: nodeID,
            fallbackParentItem: parentItem
        ) else { return }
        let handoff = await DocumentHandoff.make(for: item, storedURL: url)
        await MainActor.run { shareHandoff = handoff }
    }

    private func resolveAndCopy(_ item: GalleryItem) async {
        guard item.mediaType == .image,
              let url = await store.resolveGalleryItemURL(
                  item,
                  nodeID: nodeID,
                  fallbackParentItem: parentItem
              ) else { return }
        // Off-main decode — same pattern as `GalleryItemTile`. UIPasteboard
        // writes touch UIKit state so the assignment itself hops back to
        // main via MainActor.run.
        let image: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }.value
        guard let image else { return }
        await MainActor.run { UIPasteboard.general.image = image }
    }
}

/// One page inside the swipeable pager. Resolves its own sidecar URL
/// lazily on appear — keeps the viewer's open-time work bounded to the
/// initial page (others resolve as the user swipes through).
///
/// Image branch hosts a `ZoomableImageView`, which reports its own zoom
/// state up via the `isZoomed` binding so the outer pager can gate its
/// `.scrollDisabled`.
///
/// Video branch (Option A — revised media-viewer-chrome brief) renders a
/// static poster frame plus a centered play button. The play tap escalates
/// to a modal `AVPlayerViewController` (`FullscreenVideoPlayer`) presented
/// over the viewer; the pager itself never holds an `AVPlayer`. This makes
/// every pager page uniformly image-shaped so `.scrollTargetBehavior(.paging)`
/// snap targets stay uniform across mixed image+video galleries (the
/// inline-player version sized differently and produced half-paged swipes).
private struct GalleryFullscreenPage: View {

    let galleryItem: GalleryItem
    let nodeID: String
    let parentItem: NodeItem
    @Binding var isZoomed: Bool
    /// FIX 1 (see-through dismiss) — the page's own black slab opacity, driven by
    /// the host's shared `dismissFalloff` clock: 1.0 at rest (byte-identical to
    /// the old opaque `Color.black`) → 0 as the photo is pulled down, on the SAME
    /// curve as the outer plate. A plain parameter (this struct is file-private) —
    /// no environment, no observable.
    let blackOpacity: Double
    /// Background-tap → toggle viewer chrome. Wired for both image pages
    /// (via `ZoomableImageView`'s tap-with-double-tap-fail recognizer) and
    /// video poster pages (via a transparent overlay below the play button).
    let onSingleTap: () -> Void
    /// Play tap on the video poster → escalate to the modal player. Image
    /// pages never call this.
    let onRequestPlay: () -> Void

    @Environment(CorpusStore.self) private var store
    @State private var url: URL? = nil
    /// Decoded full-size still for image items; first-frame poster for video
    /// items (`MediaThumbnailLoader` reuses the cache the tile grid populates).
    @State private var image: UIImage? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(blackOpacity)   // FIX 1 — fades with the drag (shared clock)
            if url != nil {
                switch galleryItem.mediaType {
                case .image:
                    if let image {
                        ZoomableImageView(
                            image: image,
                            isZoomed: $isZoomed,
                            onSingleTap: onSingleTap
                        )
                    } else {
                        ProgressView().tint(.white)
                    }
                case .video:
                    videoPosterPage
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: galleryItem.id) {
            url = await store.resolveGalleryItemURL(
                galleryItem,
                nodeID: nodeID,
                fallbackParentItem: parentItem
            )
            guard let url else { return }
            switch galleryItem.mediaType {
            case .image:
                // Image decode off-main, same pattern as the in-card tile.
                let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return UIImage(data: data)
                }.value
                image = decoded
            case .video:
                // First-frame poster. The loader is an actor with a
                // process-lifetime cache shared with `GalleryItemTile`, so a
                // video the user has already seen as a tile hits warm cache.
                image = await MediaThumbnailLoader.shared.thumbnail(for: url)
            }
        }
    }

    /// Static poster + centered liquid-glass play button. The poster fills
    /// the page with `.scaledToFit()` to match the image branch's framing,
    /// so swiping between an image and a video page doesn't visibly shift
    /// content geometry. A transparent rectangle behind the play button
    /// captures background taps for chrome toggle; the Button itself is on
    /// top and absorbs taps within its own bounds.
    private var videoPosterPage: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(.white)
            }
            // Tap-to-toggle-chrome on the poster background. Sits below
            // the Button in the ZStack so the play button wins inside its
            // own frame — and outside the button, this catches the tap.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onSingleTap() }
            Button {
                onRequestPlay()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    // Nudge the glyph optically right — `play.fill` is
                    // visually weighted left because of its triangle.
                    .offset(x: 3)
                    .frame(width: 72, height: 72)
                    .modifier(ViewerGlassCircle())
            }
            .macPlainButton()   // E fix-up 6 (M3): no Mac bezel behind its own shape
        }
    }
}

/// Modal AVPlayer presented over the viewer when the user taps a poster's
/// play button. Owns the `AVPlayer` for its lifetime; auto-plays on appear
/// and pauses on dismiss. Audio session is configured here (and released
/// by the outer viewer's `.onDisappear`) so `VoiceCaptureSheet` can't
/// silently mute playback. See `PlaybackAudioSession`.
///
/// **Dismiss model:** native swipe-down (the iOS fullscreen-media
/// convention). No custom close-X — `AVPlayerViewController` puts AirPlay
/// in the top-left of its native chrome and a custom X collides with it
/// visually. The swipe-down `DragGesture` is attached via
/// `.simultaneousGesture` so it coexists with the player's own UIKit
/// gestures (transport scrubber, tap-to-show-controls). A direction guard
/// (`dy > 80 && dy > dx * 2`) keeps horizontal scrubbing from firing the
/// dismiss path.
private struct FullscreenVideoPlayer: View {

    let galleryItem: GalleryItem
    let nodeID: String
    let parentItem: NodeItem

    @Environment(\.dismiss) private var dismiss
    @Environment(CorpusStore.self) private var store
    @State private var player: AVPlayer? = nil

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                SharedVideoPlayerView(key: galleryItem.id, player: player)
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(.white)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    let dy = value.translation.height
                    let dx = abs(value.translation.width)
                    // Vertical-dominant downward drag past threshold →
                    // dismiss. The horizontal-dominance check (`dy > dx * 2`)
                    // keeps the player's horizontal scrubber gesture from
                    // accidentally firing this path.
                    if dy > 80 && dy > dx * 2 {
                        dismiss()
                    }
                }
        )
        .task(id: galleryItem.id) {
            let resolved = await store.resolveGalleryItemURL(
                galleryItem,
                nodeID: nodeID,
                fallbackParentItem: parentItem
            )
            guard let resolved else { return }
            _ = PlaybackAudioSession.configure()
            // E fix-up 6 (M2): the video's one player (shared with the inline player and PiP): it carries on from
            // where the entry left it, at the same volume.
            SharedVideoPlayback.shared.hold(galleryItem.id)
            let p = SharedVideoPlayback.shared.player(for: galleryItem.id, url: resolved)
            player = p
            p.play()
        }
        .onDisappear {
            // Closing the player pauses the video, unless it's in Picture in Picture (T: closing the viewer paused
            // a PiP video), which carries on until PiP's own ×. Leave the audio session active so a subsequent
            // play during the same viewer session doesn't have to renegotiate the category. The outer
            // `GalleryFullscreenViewer.onDisappear` calls `PlaybackAudioSession.deactivate()` when the viewer
            // fully closes.
            guard player != nil else { return }
            if !SharedVideoPlayback.shared.isInPictureInPicture(galleryItem.id) { player?.pause() }
            SharedVideoPlayback.shared.release(galleryItem.id)
        }
    }
}

/// Liquid-glass circle for the video poster's PLAY button — the one piece of
/// viewer chrome that is page content, always visible, and never inside the
/// fading `chromeVisible` group. (The toggleable chrome deliberately does NOT
/// use `.glassEffect`: it wouldn't fade with the opacity ramp — see the glass
/// finding in ws-detail-view-as-workspace. The capsule variant was retired with
/// the Photos-style chrome restructure.)
///
/// iOS 26 gets the real `.glassEffect(.regular.interactive(), in:)` lensing;
/// earlier targets fall back to `.ultraThinMaterial`.
private struct ViewerGlassCircle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        content.glassEffect(.regular.interactive(), in: .circle)
    }
}

/// Identity wrapper for `GalleryBody`'s viewer-start state. Wrapping the
/// start index in an `Identifiable` lets us drive the sheet via
/// `.sheet(item:onDismiss:)`, which is the only sheet variant that
/// provides the `onDismiss` callback we need for deferred deletion.
struct GalleryViewerStart: Identifiable, Equatable {
    let id = UUID()
    let index: Int
}

#if targetEnvironment(macCatalyst)
/// Block 2 fixes (2.1) — the lightbox's `MacViewerKeys` registration: its token and whether it is still up.
@MainActor final class MacLightboxKeys {
    var token = 0
    var live = false

    /// Real events (T's focus state: text in the toolbar search, a click on a photo): UIKit gave the keys back to the
    /// search field as the lightbox closed (it was first responder when the cover was presented; the click-outside rule
    /// moved the keys a moment later), so the next Space typed into the search instead of opening Quick Look. A lightbox
    /// is only ever opened by a click outside such a field, so a one-line field that holds the keys as it closes gives
    /// them back to the content (`MacClickEndsFieldEditing`).
    static func keepFieldFromComingBack() {
        for delay in [0.0, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                FirstResponderProbe.current = nil
                UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
                guard let field = FirstResponderProbe.current as? UITextField, let window = field.window else { return }
                let resigned = field.resignFirstResponder()
                let took = MacClickEndsFieldEditing.giveKeysToContent(in: window)
                MacProofLog.note("2.1", "lightbox closed: the field it was opened from gives the keys back (\(type(of: field)) resigned \(resigned) · content \(took))")
            }
        }
    }
}
#endif
