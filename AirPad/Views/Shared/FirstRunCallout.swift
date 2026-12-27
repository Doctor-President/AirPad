import SwiftUI

// MARK: - Brief AG3 — first-run callouts (custom, not TipKit)
//
// One reusable card: glass (`.dashboardPaneSurface()`), display-face headline, text-face
// body, no new hex. Overlay, not modal — the surface stays visible, dimmed ≤ 12 %. ANY tap
// (card or outside) dismisses with a 200 ms fade; there is no ×. Optional soft rings around
// 1–2 named controls (shape, not colour) and up to 3 tap-to-send actions. Each key shows once,
// persisted at `com.airpad.callouts.<key>`; Settings → "Reset first-time tips" clears them.
//
// Hosts (they own WHEN — settle, beat, sequencing):
//   - `CanvasChrome` — `view.buttons` (every view) then `map.intro` (Map only).
//   - `LibrarianSurface` — `librarian.intro` / `librarian.sample` on first raise per room.

enum FirstRunCalloutKey: String, CaseIterable, Identifiable {
    case viewButtons     = "view.buttons"
    case mapIntro        = "map.intro"
    case librarianIntro  = "librarian.intro"
    case librarianSample = "librarian.sample"
    case librarianMode   = "librarian.mode"   // Brief AH3 — first tap of the mode chip
    case librarianModel  = "librarian.model"  // Brief AH3 — first tap of the model chip
    case entryIntro      = "entry.intro"      // Brief AJ6 — first open of any entry
    case captureTitle    = "capture.title"    // Brief CD4 — first capture, empty title → the ghost tip

    var id: String { rawValue }

    var defaultsKey: String { "com.airpad.callouts.\(rawValue)" }

    var hasShown: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    func markShown() { UserDefaults.standard.set(true, forKey: defaultsKey) }

    /// Settings → "Reset first-time tips".
    static func resetAll() {
        for key in allCases { UserDefaults.standard.removeObject(forKey: key.defaultsKey) }
    }

    /// Final copy (Brief AG4 — ruled; edit only in the brief).
    var content: FirstRunCalloutContent {
        switch self {
        case .viewButtons:
            return FirstRunCalloutContent(
                headline: "Two buttons, everything.",
                body: ["**View** switches between Map, List and Cards.",
                       "**Capture** starts a new entry — saved the moment it opens."],
                targets: [FirstRunCalloutTargetID.viewButton, FirstRunCalloutTargetID.captureButton]
            )
        case .mapIntro:
            return FirstRunCalloutContent(
                headline: "Welcome to Map View",
                body: ["A layout of everything you've saved, arranged by collection, tag, meaning and backlink — a fingerprint of how you think.",
                       "Regions form as you add to them. Pinch and pan like any map. Tap an entry for a quick look, then tap the quick look to open it."]
            )
        case .librarianIntro:
            // Part C (T 11-20: no modes; one Librarian, two permissions). Draft wording, T's.
            return FirstRunCalloutContent(
                headline: "Librarian",
                body: ["**Search** finds an entry instantly. **Ask** answers any question.",
                       "It reads from your library when a question needs it, with citations, and looks things up on the web once you've added a search key.",
                       "The **Library** switch beside the field turns library access off for a chat."]
            )
        case .librarianSample:
            return FirstRunCalloutContent(
                headline: "Ask this library anything.",
                body: [],
                actions: ["What do I have on learning French?",
                          "What can you tell me about my entry called \"Silent Hill 2's fog\"?",
                          "How did coffee spread out of Ethiopia?"]
            )
        case .librarianMode:
            // A terse coach-mark — no headline, one line (Brief AH3).
            return FirstRunCalloutContent(
                headline: nil,
                body: ["Library access for this chat. Off: nothing new is read from your library."],   // Part C draft
                targets: [FirstRunCalloutTargetID.librarianModeChip]
            )
        case .librarianModel:
            return FirstRunCalloutContent(
                headline: nil,
                body: ["Choose who answers: Apple Intelligence on your \(RunningOnMac.isMac ? "Mac" : "phone"), or your own models with Ollama or LM Studio."],   // 1.1-A (8) — no Host
                targets: [FirstRunCalloutTargetID.librarianModelChip]
            )
        case .entryIntro:
            // Brief AJ6 — first open of any entry. Layout confirmed against
            // NodeDetailView: the + Menu (bottom-right) adds text/photos/links/voice;
            // tags + collections sit in the header above; Related Entries sits below.
            return FirstRunCalloutContent(
                headline: "An entry holds items.",
                body: ["Add text, photos, links or voice with **+**. Tags and collections sit above; linked entries appear below."],
                targets: [FirstRunCalloutTargetID.entryAddButton]
            )
        case .captureTitle:
            // Brief CD4 (BP4) — first capture with an empty title. Terse coach-mark (no headline),
            // ringing the title field, explaining the ghost: leave it blank and Done names it.
            return FirstRunCalloutContent(
                headline: nil,
                body: ["Leave it blank — AirPad names it when you hit Done."],
                targets: [FirstRunCalloutTargetID.captureTitleField]
            )
        }
    }
}

struct FirstRunCalloutContent {
    /// nil for terse coach-marks (`librarian.mode` / `.model`) — body-only, one line.
    var headline: String?
    /// Paragraphs. Markdown `**bold**` is honoured (the control names in `view.buttons`).
    var body: [String]
    var targets: [String] = []
    var actions: [String] = []
}

/// Named controls a callout can ring. The control tags itself with
/// `.firstRunCalloutTarget(_:)`; the host's overlay reads the anchors.
enum FirstRunCalloutTargetID {
    static let viewButton    = "view"
    static let captureButton = "capture"
    static let librarianModeChip  = "librarian.mode.chip"   // Brief AH3
    static let librarianModelChip = "librarian.model.chip"  // Brief AH3
    static let entryAddButton     = "entry.add.button"      // Brief AJ6 — the + Menu
    static let captureTitleField  = "capture.title.field"   // Brief CD4 — the empty-title ghost tip
}

struct FirstRunCalloutTargetsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        #if DEBUG
        FreezeProbe.hit("callout.reduce")
        #endif
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Tags a control so a callout can draw its ring around it.
    func firstRunCalloutTarget(_ id: String) -> some View {
        anchorPreference(key: FirstRunCalloutTargetsKey.self, value: .bounds) { [id: $0] }
    }
}

// MARK: - Timing tokens

enum FirstRunCalloutTiming {
    /// The beat after the surface settles (and between two callouts) before a card appears.
    static let beat: Duration = .milliseconds(400)
    /// Dismiss fade.
    static let dismissSeconds: Double = 0.2
}

// MARK: - Overlay

/// Full-bleed overlay: dim + rings + card. Place it at the TOP of the host's ZStack and
/// feed it the host's target anchors (`overlayPreferenceValue(FirstRunCalloutTargetsKey.self)`).
/// `onDismiss` fires AFTER the 200 ms fade; the host clears its state and marks the key shown.
struct FirstRunCalloutOverlay: View {
    let key: FirstRunCalloutKey
    var targetAnchors: [String: Anchor<CGRect>] = [:]
    /// Tap-to-send. Called on tap, before the dismiss fade.
    var onAction: (String) -> Void = { _ in }
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var dismissing = false
    /// Brief AH4 — `librarian.mode`'s ring pulses ONCE (1.0→1.06→1.0, ~600 ms) then
    /// stops. No looping anywhere. Other callouts keep a static ring.
    @State private var ringPulse: CGFloat = 1.0
    private var pulsesRing: Bool { key == .librarianMode }

    /// Dim ≤ 12 % (Brief AG3). Black at 0.10 — not a new colour token, an opacity scrim.
    private static let dimOpacity: Double = 0.10

    private var content: FirstRunCalloutContent { key.content }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(Self.dimOpacity)
                    .ignoresSafeArea()

                ForEach(content.targets, id: \.self) { id in
                    if let anchor = targetAnchors[id] {
                        ring(around: geo[anchor])
                    }
                }

                card
                    .frame(maxWidth: 360)
                    .padding(.horizontal, 24)
                    .offset(y: (shown || reduceMotion) ? 0 : 8)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .opacity(shown && !dismissing ? 1 : 0)
        .contentShape(Rectangle())
        // ANY tap — card or outside — dismisses. Action buttons inside the card win their own tap.
        .onTapGesture { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
        .onAppear {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.25)) { shown = true }
            } else {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { shown = true }
                // AH4 — one-shot ring pulse (up then back), never a loop.
                if pulsesRing {
                    withAnimation(.easeInOut(duration: 0.3)) { ringPulse = 1.06 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        withAnimation(.easeInOut(duration: 0.3)) { ringPulse = 1.0 }
                    }
                }
            }
        }
    }

    // Brief BF — callouts follow the app-wide Font; the headline is retired off Fraunces.
    @Environment(\.appBodyFont) private var appFont

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            // One readable block for VoiceOver; double-tap dismisses (the sighted "tap anywhere").
            VStack(alignment: .leading, spacing: 10) {
                if let headline = content.headline {
                    Text(headline)
                        .font(appFont.font(size: 22, weight: .bold, relativeTo: .title3))
                        .foregroundStyle(AppearancePalette.ink)
                }
                ForEach(Array(content.body.enumerated()), id: \.offset) { _, paragraph in
                    Text((try? AttributedString(markdown: paragraph)) ?? AttributedString(paragraph))
                        .font(appFont.font(size: 17, relativeTo: .body))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityAction { dismiss() }
            .accessibilityHint("Double-tap to dismiss.")

            if !content.actions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(content.actions.prefix(3), id: \.self) { question in
                        Button {
                            onAction(question)
                            dismiss()
                        } label: {
                            Text(question)
                                .font(appFont.font(size: 16, relativeTo: .callout))
                                .foregroundStyle(AppearancePalette.ink)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(AppearancePalette.ink.opacity(0.07))
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Asks the Librarian.")
                    }
                }
            }
        }
        .padding(20)
        .dashboardPaneSurface(overLibraryGround: true)   // over the Map / List / Cards: follows a custom background
    }

    /// Soft ring — a SHAPE cue (≥ 2 pt stroke, appearance-aware ink), never a colour cue.
    private func ring(around rect: CGRect) -> some View {
        let inset: CGFloat = 6
        let r = rect.insetBy(dx: -inset, dy: -inset)
        return RoundedRectangle(cornerRadius: min(r.width, r.height) / 2, style: .continuous)
            .strokeBorder(AppearancePalette.ink.opacity(0.8), lineWidth: 2.5)
            .frame(width: r.width, height: r.height)
            .scaleEffect(ringPulse)
            .position(x: r.midX, y: r.midY)
            .accessibilityHidden(true)
    }

    private func dismiss() {
        guard !dismissing else { return }
        withAnimation(.easeOut(duration: FirstRunCalloutTiming.dismissSeconds)) { dismissing = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + FirstRunCalloutTiming.dismissSeconds) {
            onDismiss()
        }
    }
}

#if DEBUG
/// Brief AG verify — a headless screenshot harness. `-CalloutGallery <key>` mounts ONE callout
/// over a neutral ground, with faithful View + Capture button stubs bottom-right so the
/// `view.buttons` rings land where they do on the real canvas. Data-independent (no store), so
/// each of the four callouts can be captured in BOTH appearances (flip via `simctl ui appearance`)
/// without driving the live host gating (surface-settle / sheet-raise) that a bare launch can't.
/// NOT reachable in production — launch-arg only.
struct CalloutGalleryView: View {
    /// The `FirstRunCalloutKey` rawValue, e.g. "view.buttons".
    let key: String
    @State private var dismissed = false

    private var calloutKey: FirstRunCalloutKey? { FirstRunCalloutKey(rawValue: key) }
    /// AG canvas callouts show the View/Capture stubs; everything else shows the
    /// faithful Librarian composer chip row (Brief AI). `chip.row[.long][.nothink]`
    /// vary the model name length + Thinking presence for the AI3 layout screenshots.
    private var isCanvasCallout: Bool { key == "view.buttons" || key == "map.intro" }
    private var galleryModelName: String { key.contains("long") ? "gpt-oss:120b-cloud" : "qwen3:8b" }
    private var galleryShowThinking: Bool { !key.contains("nothink") }

    var body: some View {
        ZStack {
            AppearancePalette.bgBase.ignoresSafeArea()

            // Brief AH — `-CalloutGallery chip.modes` shows the mode chip in BOTH states
            // (General globe / Library books) with no overlay, for the rename screenshot.
            if key == "chip.modes" {
                VStack(spacing: 18) {
                    galleryModeChip(on: false)   // General
                    galleryModeChip(on: true)    // Library
                }
            }

            VStack {
                Spacer()
                if isCanvasCallout {
                    // AG — View + Capture stack, bottom-right (for view.buttons / map.intro).
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            calloutButtonStub(systemName: "map")
                                .firstRunCalloutTarget(FirstRunCalloutTargetID.viewButton)
                            calloutButtonStub(systemName: "plus")
                                .firstRunCalloutTarget(FirstRunCalloutTargetID.captureButton)
                        }
                    }
                    .padding(.horizontal, 20)
                } else {
                    // AH/AI — the faithful composer chip row: mode leading · model pill
                    // centred + hugging its content · Thinking trailing. The ring target is
                    // on the MODEL PILL ONLY (AI2), so it hugs the model chip.
                    HStack(spacing: 8) {
                        galleryModeChip(on: false)
                            .firstRunCalloutTarget(FirstRunCalloutTargetID.librarianModeChip)
                        Spacer(minLength: 12)
                        galleryModelPill(name: galleryModelName)
                            .firstRunCalloutTarget(FirstRunCalloutTargetID.librarianModelChip)
                        Spacer(minLength: 12)
                        if galleryShowThinking { galleryThinkChip }
                    }
                    .padding(.horizontal, 20)
                }
                Color.clear.frame(height: 44)
            }
            .opacity(key == "chip.modes" ? 0 : 1)
        }
        .overlayPreferenceValue(FirstRunCalloutTargetsKey.self) { anchors in
            if let k = calloutKey, !dismissed {
                FirstRunCalloutOverlay(key: k, targetAnchors: anchors) { dismissed = true }
                    .id(k)
            }
        }
    }

    private func calloutButtonStub(systemName: String) -> some View {
        Circle()
            .fill(AppearancePalette.ink.opacity(0.10))
            .frame(width: 56, height: 56)
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink)
            )
    }

    /// Matches `LibrarianSurface.corpusModeToggle` (Brief AH1 icon + labels) so the
    /// screenshot previews the real chip. General = globe; Library = books + stroke.
    private func galleryModeChip(on: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: on ? "books.vertical.fill" : "books.vertical")
                .font(.system(size: 11, weight: .semibold))
            Text(on ? CorpusModeToggle.onLabel : CorpusModeToggle.offLabel)
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(AppearancePalette.ink.opacity(on ? 0.9 : 0.55))
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Capsule().fill(AppearancePalette.ink.opacity(on ? 0.12 : 0.05)))
        .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(on ? 0.28 : 0), lineWidth: 1))
    }

    /// Matches `ModelPillRow.modelPill` (Brief AI3): checkmark + name that HUGS its
    /// content between a min and a max, centred inside the pill.
    private func galleryModelPill(name: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(hexString: "2E9E4F"))
            Text(name).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Capsule().fill(AppearancePalette.ink.opacity(0.05)))
    }

    /// Matches `ModelPillRow.thinkingPill` (on state).
    private var galleryThinkChip: some View {
        Text("Thinking on")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(AppearancePalette.ink.opacity(0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(AppearancePalette.ink.opacity(0.12)))
    }
}
#endif
