import SwiftUI
import UIKit

// The shared model-picker: a footer pill row (Private · Model · Thinking) used by BOTH the Chat
// View and the Librarian (built ONCE so the two can't diverge), and the bottom sheet it opens.
// Real components mirroring the T-approved v2 prototype, wired to HostCatalog + the per-chat
// thinking toggle. GREEN check hex #2E9E4F is a placeholder for T to dial.

// MARK: - shared composer chrome (one source of truth, so Chat View + Librarian can't drift)

/// The composer's dimensional contract — the SINGLE definition of the spacing between the pill row
/// and the field, and the field's own metrics. The pill row was already extracted (ModelPillRow);
/// these are the "box around it" that had drifted (Chat View's field was skinnier + its pill row
/// crammed against it). The Librarian's Ask field is the reference: T approved its dimensions.
/// Its DECORATION (feather, morphing corner, glow, bounce, mic/send overlay) is legitimately
/// per-surface and stays in the Librarian — only the dimensions + layout are shared here.
enum ComposerMetrics {
    /// Single-line field height — the "parity height" (== the Librarian's askSingleLineHeight).
    static let fieldSingleLineHeight: CGFloat = 52
    /// Field text size (== the Librarian's Ask font).
    static let fieldFontSize: CGFloat = 16
    /// Capsule at one line: half the single-line height (matches the Librarian's pinned radius).
    static let fieldCornerRadius: CGFloat = fieldSingleLineHeight / 2
    /// Vertical text padding so ONE line naturally equals the parity height — the same derivation
    /// the Librarian uses (askTextVPad), so a change to the font/height keeps both correct.
    static var fieldTextVerticalPadding: CGFloat {
        max(0, (fieldSingleLineHeight - UIFont.systemFont(ofSize: fieldFontSize, weight: .regular).lineHeight) / 2)
    }
    /// The text line-box height — drives the inline send/mic overlay's frame + bottom inset so the
    /// control centres on the last text line (same derivation as the Librarian's askLineHeight).
    static var fieldLineHeight: CGFloat { UIFont.systemFont(ofSize: fieldFontSize, weight: .regular).lineHeight }
    /// Trailing text inset that reserves room for the inline send/mic control (== the Librarian's 56).
    static let sendControlReserve: CGFloat = 56
    /// Separation between the pill row and the field (the Librarian's generous gap; Chat View had ~0).
    static let rowSpacing: CGFloat = 8
    /// Outer composer margins.
    static let outerHorizontal: CGFloat = 14
    static let outerTop: CGFloat = 14
    static let outerBottom: CGFloat = 10
}

/// The composer LAYOUT both surfaces mount: the pill row above the field, at the shared spacing +
/// outer margins. `content` is a slot — each surface supplies its own pill row and its own field
/// (the Librarian's decorated Ask field; Chat View's plain field + send button). This is the
/// "extract the composer" sibling of ModelPillRow: the surrounding box now has one definition too.
struct ComposerScaffold<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: ComposerMetrics.rowSpacing) {
            content()
        }
        .padding(.horizontal, ComposerMetrics.outerHorizontal)
        .padding(.top, ComposerMetrics.outerTop)
        .padding(.bottom, ComposerMetrics.outerBottom)
    }
}

/// The inline trailing control — clear + send when there's text, mic/stop (dictation) when empty —
/// mounted at the field's bottom-trailing edge on BOTH surfaces. This is the SHARED send idiom (T's
/// correction: the send control is shared, not Librarian identity). The Librarian-only identity
/// pieces (feather, Klein glow, morphing corner, bounce) stay parameterised in LibrarianSurface.
/// Per-surface parameters: the text binding, whether send is enabled, the send action, and the
/// dictation token (so each field dictates into its own text). The icons/sizes/gradient/dictation
/// logic are shared — the Librarian's `askTrailingControls` is the reference this replicates.
struct ComposerSendControls: View {
    @Binding var text: String
    let sendEnabled: Bool
    let onSend: () -> Void
    let dictationToken: String
    /// live-28 (1) — while an answer streams, the control is Stop (keeps what arrived, ends the turn).
    var isAnswering = false
    var onStop: () -> Void = {}
    @State private var dictation = LiveDictationService.shared
    @Environment(\.colorScheme) private var colorScheme

    /// The send/mic tint — identical on both surfaces, so it's shared, not identity. live-26 (2): solid Klein in light
    /// (the gradient's cyan top failed 3:1 on a light pill), cyan→Klein in dark.
    private var accent: AnyShapeStyle { LibrarianPillChrome.accent(colorScheme) }

    var body: some View {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isHot = dictation.isListening && dictation.activeToken == dictationToken
        HStack(spacing: 8) {
            if isAnswering {
                Button { onStop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 28)).foregroundStyle(accent)
                }.buttonStyle(.plain).accessibilityLabel("Stop answer").help("Stop answer")
            } else if hasText {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                        .foregroundStyle(AppearancePalette.ink.opacity(LibrarianPillChrome.clearGlyphOpacity(colorScheme)))
                }.buttonStyle(.plain).accessibilityLabel("Clear input").help("Clear input")
                Button {
                    if isHot { dictation.stop() }
                    onSend()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                        .foregroundStyle(sendEnabled ? accent
                                                     : AnyShapeStyle(AppearancePalette.ink.opacity(0.2)))
                }.buttonStyle(.plain).disabled(!sendEnabled).accessibilityLabel("Send").help("Send")
            } else if isHot {
                Button { dictation.toggle(token: dictationToken, baseline: text, onUpdate: { text = $0 }) } label: {
                    Image(systemName: "stop.fill").font(.system(size: 22)).foregroundStyle(accent)
                }.buttonStyle(.plain).accessibilityLabel("Stop dictation").help("Stop dictation")
            } else {
                Button { dictation.toggle(token: dictationToken, baseline: text, onUpdate: { text = $0 }) } label: {
                    Image(systemName: "mic.fill").font(.system(size: 22)).foregroundStyle(accent).opacity(0.8)
                }.buttonStyle(.plain).accessibilityLabel("Dictate").help("Dictate")
            }
        }
    }
}

// MARK: - shared pills (the corpusModeToggle capsule idiom)

#if DEBUG
/// Brief CA — the `-PillGallery` screenshot harness: renders ModelPillRow in fixed states (both
/// models · Thinking off/on/hidden · a long name · a narrow width that forces the icon toggle) on a
/// composer-like ground, so the before/after can be screenshotted headlessly in light + dark. A fake
/// "Library" chip stands in for the Librarian's Corpus toggle (same leading footprint). Throwaway.
struct PillGalleryView: View {
    static let longName = "Qwen3 30B-A3B Instruct 2507 · Extended Context Long Name Edition"
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("ModelPillRow — Brief CA · pill centred on screen · full name · Thinking→icon when tight")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                    group("Qwen3 4B — Thinking off", tag: "qwen3:4b", display: "Qwen3 4B", toggleable: true, think: false)
                    group("Qwen3 4B — Thinking on", tag: "qwen3:4b", display: "Qwen3 4B", toggleable: true, think: true)
                    group("Qwen3 8B — Thinking on", tag: "qwen3:8b", display: "Qwen3 8B", toggleable: true, think: true)
                    group("Qwen3 30B-A3B — long name, centred + full", tag: "q30", display: "Qwen3 30B-A3B", toggleable: true, think: true)
                    group("Qwen3 4B — Thinking NOT toggleable (pill still centred)", tag: "x4", display: "Qwen3 4B", toggleable: false, think: false)
                    // C4 (T, 2026-10-08) — a long name FADES inside the pill; Library and Thinking keep their size.
                    group("C4 — long name fades; Library + Thinking keep their size", tag: "qwen3:long",
                          display: Self.longName, toggleable: true, think: true)
                    galleryRow(tag: "qwen3:long", display: Self.longName, toggleable: true, think: false)
                        .frame(width: 300)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppearancePalette.ink.opacity(0.15)))
                    Text("Tight width → the compact icon toggle (same on/off state), still full name:")
                        .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                    galleryRow(tag: "qwen3:4b", display: "Qwen3 4B", toggleable: true, think: true)
                        .frame(width: 300)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppearancePalette.ink.opacity(0.15)))
                }
                .padding(20)
            }
        }
    }
    @ViewBuilder private func group(_ title: String, tag: String, display: String, toggleable: Bool, think: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
            galleryRow(tag: tag, display: display, toggleable: toggleable, think: think)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppearancePalette.ink.opacity(0.15)))
        }
    }
    @ViewBuilder private func galleryRow(tag: String, display: String, toggleable: Bool, think: Bool) -> some View {
        ModelPillRow(
            catalog: .galleryFake(resident: .galleryFake(tag: tag, display: display, toggleable: toggleable)),
            thinkEnabled: .constant(think),
            onTapModel: {},
            includePrivate: false,
            leading: AnyView(fakeCorpusToggle)
        )
        .frame(height: 44)
    }
    private var fakeCorpusToggle: some View {
        HStack(spacing: 5) {
            Image(systemName: "books.vertical.fill").font(.system(size: 11, weight: .semibold))
            Text("Library").font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(AppearancePalette.ink.opacity(0.55))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(AppearancePalette.ink.opacity(0.08)))
    }
}
#endif

struct PickerPill<Content: View>: View {
    var filled: Bool = false
    var stroked: Bool = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(AppearancePalette.ink.opacity(filled ? 0.12 : 0.05)))
            .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(stroked ? 0.28 : 0), lineWidth: 1))
            .contentShape(Capsule())
    }
}

/// A pulsing opacity SHIMMER — the treatment T approved for the Thought-process block, reused for
/// LOAD (which emits no progress events, so an honest "in progress" beats an invented percentage).
/// INSTALL is different — it has real percentages from the sanitized stream — so it does NOT shimmer.
private struct ComposerShimmer: ViewModifier {
    let active: Bool
    @State private var pulse = false
    func body(content: Content) -> some View {
        content
            .opacity(active ? (pulse ? 1.0 : 0.4) : 1.0)
            .onChange(of: active) { _, on in setPulse(on) }
            .onAppear { setPulse(active) }
    }
    private func setPulse(_ on: Bool) {
        if on {
            pulse = false
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { pulse = false }
        }
    }
}
extension View {
    /// Shimmer while `active` (a LOAD in flight). Resolves the moment it clears (model resident).
    func composerShimmer(_ active: Bool) -> some View { modifier(ComposerShimmer(active: active)) }
}

/// Private · Model · Thinking. Thinking sits at the FAR TRAILING EDGE (mis-tap separation). The
/// Model pill narrates the residency lifecycle and opens the sheet; the Thinking pill is ABSENT
/// (not greyed) when the resident model can't be told NOT to think (think:false ignored — the
/// toggle would do nothing). Gated on the MEASURED `thinkingToggleable`, not "can think".
struct ModelPillRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    var catalog: HostCatalog
    @Binding var thinkEnabled: Bool
    var onTapModel: () -> Void
    /// Chat View shows its own Private pill; the Librarian passes false and hands its Corpus toggle in
    /// as `leading` (below) so the whole row lives in ONE layout that can centre the pill on-screen.
    var includePrivate: Bool = true
    /// Brief CA — the leading control OWNED by this row (the Librarian's Corpus toggle). Owning it here
    /// is what lets the model pill centre across the FULL width (the screen) instead of the leftover
    /// space to the right of an external toggle. Chat View leaves it nil and uses `includePrivate`.
    var leading: AnyView? = nil
    /// Vision — a control in the trailing flank, before Thinking (the Librarian's picture button; nil elsewhere).
    var trailing: AnyView? = nil

    /// C4a — the toggle follows the model the next ask NAMES (`active`), not whichever happens to be resident.
    /// Cloud keys first cut: none for Claude (this cut sends no thinking setting).
    private var canToggleThinking: Bool { catalog.answerer != .claude && catalog.active?.thinkingToggleable == true }

    /// C4 — the longest a model name may run before it fades out inside the pill (tighter rows use less).
    private static let nameCapWide: CGFloat = 150
    private static let nameCapTight: CGFloat = 96

    var body: some View {
        // Brief CA — FIX the BZ regression (pill truncated "Q…4B", sat right-of-centre, "Thinking on"
        // wrapped to two lines). Three rules: the model pill is CENTRED ON THE SCREEN with its FULL
        // name always visible; NOTHING in the row wraps or truncates; and when the WORD Thinking pill
        // would not fit, Thinking becomes an ICON toggle. Mechanism: two equal-width flanks (the
        // leading control · Thinking) split the leftover space so the pill sits dead-centre across the
        // whole row; the pill is `fixedSize` + high `layoutPriority`, so it is NEVER compressed. The
        // BZ version competed for width with `.infinity` flanks that could squeeze the pill — hence the
        // truncation + wrap. `ViewThatFits` picks the widest Thinking variant that still fits.
        //
        // ★ C4 (T, 2026-10-08) — a long model name ("qwen3:4b-instruct-2507-q4_K_M" as fixedSize) pushed
        // the flanks below their own width and "Library" wrapped one syllable per line. Now the NAME is
        // what gives way: capped (`nameCap…`) and faded at the trailing edge inside the pill; the leading
        // control and Thinking are `fixedSize` and never wrap, and Thinking never disappears (the last
        // resort is its icon with a tighter name cap, not no toggle).
        ViewThatFits(in: .horizontal) {
            row(thinking: AnyView(thinkingWordPill), nameCap: Self.nameCapWide)    // preferred: the word pill
            row(thinking: AnyView(thinkingWordPill), nameCap: Self.nameCapTight)   // the NAME gives way first
            row(thinking: AnyView(thinkingIconToggle), nameCap: Self.nameCapTight) // tightest: the compact icon toggle
        }
        .padding(.leading, 6)
        .onChange(of: canToggleThinking) { _, ok in if !ok { thinkEnabled = false } } // toggle can't work → force off
    }

    /// One row layout: leading flank · centred pill · trailing Thinking flank. The flanks each take
    /// `maxWidth: .infinity` so they balance and the pill lands on the true centre; the pill is
    /// `fixedSize` + prioritised so the flanks yield to it and the full name is never truncated.
    @ViewBuilder private func row(thinking: AnyView, nameCap: CGFloat) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                if let leading { leading.fixedSize() }
                if includePrivate { privatePill.fixedSize() }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            modelPill(nameCap: nameCap)
                .layoutPriority(1)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let trailing { trailing.fixedSize() }
                if canToggleThinking { thinking.fixedSize() }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var privatePill: some View {
        PickerPill {
            HStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 11, weight: .semibold))
                Text("Private").font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
            }.foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
    }

    /// ★ C4a — the pill names the ACTIVE model (what the next ask will use, by routing's own derivation)
    /// and shows ✓ only when that model is resident. Not resident → the name with a hollow circle, read
    /// "not loaded yet" (the ask loads it), so the pill never claims a model the banner then contradicts.
    @ViewBuilder private func modelPill(nameCap: CGFloat) -> some View {
        Button(action: onTapModel) {
            PickerPill {
                HStack(spacing: 5) {
                    if let busy = catalog.busyTag, let m = catalog.models.first(where: { $0.tag == busy }) {
                        // Load emits no progress → SHIMMER "loading" (honest "in progress", not a fake %).
                        Text("loading").font(appFont.font(size: 12, weight: .medium, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                            .lineLimit(1).fixedSize()
                            .composerShimmer(catalog.busyPercent == nil)
                        dividerBar
                        name(catalog.name(m), cap: nameCap)
                    } else if catalog.answerer == .claude, let m = ClaudeCatalog.pickedModel {
                        // Cloud keys first cut — Claude answers (Anthropic, the user's key).
                        Image(systemName: "cloud").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                        name(ClaudeCatalog.shared.name(for: m), cap: nameCap)
                    } else if catalog.onDevice {
                        // C4b2 — Apple Intelligence answers (picked, or no Mac/server to answer instead).
                        Image(systemName: "apple.logo").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                        name(ModelRouter.foundationModelName, cap: nameCap)
                    } else if catalog.answerer == .endpoint, !catalog.endpointReachable {
                        // C4b2 (T 2026-10-10) — the chosen server is away: say so, like the Mac (never a silent switch).
                        Image(systemName: "wifi.slash").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        name("Server not reachable", cap: nameCap)
                    } else if catalog.answerer == .endpoint, let busy = HostCatalog.server.busyTag {
                        // 1.1-D — a server model is loading (a pick, or an ask on LM Studio): narrate it like a Mac load.
                        Text("loading").font(appFont.font(size: 12, weight: .medium, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                            .lineLimit(1).fixedSize()
                            .composerShimmer(HostCatalog.server.busyPercent == nil)
                        dividerBar
                        name(CatalogModel.friendlyName(forTag: busy), cap: nameCap)
                    } else if catalog.answerer == .endpoint {
                        // C4b2 — the user's own server (the custom endpoint).
                        Image(systemName: "server.rack").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                        name(catalog.endpointName, cap: nameCap)
                    } else if let a = catalog.active {
                        if !catalog.reachable {
                            // C4b2 — the Mac is away: its model, marked unreachable (never a ✓ it can't back up).
                            Image(systemName: "wifi.slash").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        } else if a.isResident {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hexString: "2E9E4F"))
                        } else {
                            Image(systemName: "circle").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                        }
                        name(catalog.name(a), cap: nameCap)
                    } else {
                        Text(catalog.answerer == .mac && !catalog.reachable ? "Mac not reachable" : "No model")
                            .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                            .lineLimit(1).fixedSize()
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pillAccessibilityLabel)
        // Brief AI2 — the callout ring hugs the MODEL chip ONLY (was the whole row, so it
        // spanned Thinking too). The anchor is harmless in Chat View (no overlay reads it).
        .firstRunCalloutTarget(FirstRunCalloutTargetID.librarianModelChip)
    }

    private var pillAccessibilityLabel: String {
        if catalog.answerer == .claude, let m = ClaudeCatalog.pickedModel { return "Model \(ClaudeCatalog.shared.name(for: m)), Anthropic" }
        if catalog.onDevice { return "Model \(ModelRouter.foundationModelName), on this \(ModelRouter.deviceNoun)" }
        if catalog.answerer == .endpoint {
            return "Model \(catalog.endpointName), on your server" + (catalog.endpointReachable ? "" : ", not reachable")
        }
        if let a = catalog.active {
            return "Model \(catalog.name(a)), " + (!catalog.reachable ? "Mac not reachable" : a.isResident ? "loaded" : "not loaded yet")
        }
        return "No model loaded"
    }

    private var dividerBar: some View {
        Text("|").font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.25))
    }

    // NO pill is ever taller than one text row (T). C4 — one line, never wrapped; up to `cap` wide, and
    // a longer name FADES at the trailing edge inside the pill instead of pushing its neighbours.
    private func name(_ s: String, cap: CGFloat) -> some View {
        FadingName(text: s, cap: cap)
    }

    /// The full "Thinking on/off" word pill — one line, `fixedSize` so it never wraps (the BZ bug).
    private var thinkingWordPill: some View {
        Button { thinkEnabled.toggle() } label: {
            PickerPill(filled: thinkEnabled, stroked: !thinkEnabled) {
                Text(thinkEnabled ? "Thinking on" : "Thinking off")
                    .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(AppearancePalette.ink.opacity(thinkEnabled ? 0.9 : 0.55))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(thinkEnabled ? "Thinking on" : "Thinking off")
    }

    /// The COMPACT Thinking toggle (Brief CA) — an icon that carries the same on/off state (filled
    /// when on), used when the word pill wouldn't fit without wrapping or pushing the pill off-centre.
    private var thinkingIconToggle: some View {
        Button { thinkEnabled.toggle() } label: {
            PickerPill(filled: thinkEnabled, stroked: !thinkEnabled) {
                Image(systemName: "brain")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(thinkEnabled ? 0.9 : 0.55))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(thinkEnabled ? "Thinking on" : "Thinking off")
    }
}

/// C4 — a one-line name that shows in full when it fits and otherwise runs to `cap` (or the space it is
/// offered, if less) with a trailing fade, never an ellipsis and never a wrap.
private struct FadingName: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let text: String
    let cap: CGFloat
    private var label: some View {
        Text(text).font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
            .foregroundStyle(AppearancePalette.ink.opacity(0.9))
            .lineLimit(1).fixedSize()
    }
    var body: some View {
        HugUpTo(cap: cap) {
            ViewThatFits(in: .horizontal) {
                label
                label
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .mask(HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                    })
            }
        }
        .accessibilityLabel(text)
    }
}

/// Sizes its child to the child's IDEAL width, but never wider than `cap` or the space offered — so a short name
/// hugs (the pill stays snug and centred) and a long one stops at the cap (a plain `maxWidth` frame would instead
/// take every point it is offered, stretching a short-name pill).
private struct HugUpTo: Layout {
    let cap: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let ideal = s.sizeThatFits(.unspecified)
        return CGSize(width: min(ideal.width, cap, proposal.width ?? .infinity), height: ideal.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

// MARK: - the sheet

struct ModelPickerSheet: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    var catalog: HostCatalog
    @Binding var thinkEnabled: Bool
    /// Brief AJ3 — the SAME surface, two contexts. `false` (default) = the Librarian /
    /// Chat model-chip QUICK SWITCHER: selection + Thinking + in-memory badge, but NO
    /// Memory policy / Eject-all; instead a "Manage models" row (`onManageModels`) opens
    /// Settings → Models. `true` = Settings → Models → your Mac: the FULL surface (adds
    /// Memory policy, Eject-all) plus a Mac header (`macName`) and "Forget this Mac" (`onForget`, confirmed first).
    var fullControls: Bool = false
    var macName: String? = nil
    var onManageModels: (() -> Void)? = nil
    var onForget: (() -> Void)? = nil
    @State private var confirmForget = false
    @Environment(\.dismiss) private var dismiss
    /// Cloud keys first cut — the Claude model list, and a pick waiting for the one-time consent.
    private var claude: ClaudeCatalog { ClaudeCatalog.shared }
    @State private var pendingClaude: PendingClaude?
    private struct PendingClaude: Identifiable { let id: String; let name: String }
    /// EDIT MODE (T-ruled): the platform idiom for "destructive controls appear". In Edit, Load/Eject
    /// are suppressed and Delete shows on every installed row — so there's no third control in the
    /// normal row and the one-row-per-pill rule holds by construction.
    @State private var editing = false
    @State private var pendingDelete: PendingDelete?
    /// PRE-LOAD memory heads-up (the Mac's pattern): a big model previews the Host's §18 notice and
    /// confirms BEFORE the ~20s load — guaranteed-visible, not a post-load banner that scrolls away.
    @State private var pendingLoad: PendingLoad?

    private struct PendingLoad: Identifiable {
        let tag: String, display: String, notice: String
        var id: String { tag }
    }

    /// Row Load tapped. Preview the memory notice; if big → confirm first, else load directly.
    private func requestLoad(_ model: CatalogModel) {
        Task {
            if let notice = await catalog.previewLoad(model.tag) {
                pendingLoad = PendingLoad(tag: model.tag, display: catalog.name(model), notice: notice)
            } else {
                await catalog.load(model.tag)
            }
        }
    }
    /// "More models" (no walled garden): install any Ollama model by name. It arrives UNVERIFIED and
    /// is probed on first load, exactly like a curated pick. A full library browser is a later arc;
    /// there's no clean Ollama library-index API, so this is install-by-name.
    @State private var showInstallByName = false
    @State private var installName = ""

    /// One pending delete confirmation. `hostRefusal` nil = an EJECTED model (phone confirm copy);
    /// non-nil = a RESIDENT model, carrying the Host's own 409 `eject_first` message shown verbatim
    /// → confirming does eject-then-delete in ONE gate.
    private struct PendingDelete: Identifiable {
        let tag: String, display: String
        let sizeGB: Int
        let hostRefusal: String?
        var id: String { tag }
    }
    private func gbInt(_ b: Int64) -> Int { b > 0 ? Int((Double(b) / 1e9).rounded()) : 0 }

    /// Row Delete tapped. Resident → elicit the Host's 409 message (nothing deleted) and show it
    /// verbatim; ejected → a plain phone confirmation. Either way, ONE confirmation follows.
    private func requestDelete(_ model: CatalogModel) {
        if model.isResident {
            Task {
                if let msg = await catalog.attemptDelete(model.tag) {
                    pendingDelete = PendingDelete(tag: model.tag, display: catalog.name(model), sizeGB: gbInt(model.sizeBytes), hostRefusal: msg)
                }
            }
        } else {
            pendingDelete = PendingDelete(tag: model.tag, display: catalog.name(model), sizeGB: gbInt(model.sizeBytes), hostRefusal: nil)
        }
    }

    // Same gate as the pill: the THINKING toggle appears only when the resident model actually
    // honors think:false (measured). A model that reasons regardless never shows a toggle.
    private var canToggleThinking: Bool { catalog.active?.thinkingToggleable == true }

    // MARK: Librarian rebuild step 7 (T 12-21, open point 8: "yes") — grouped by where a model runs

    /// The quick switcher's groups: This iPhone, Claude, Your server, Your Mac — each one row (its model) until opened;
    /// the group that answers now opens by itself. Settings' full surfaces (`fullControls`) aren't grouped. Structure
    /// with today's styling; T art-directs the look.
    @State private var openGroups: Set<String>?
    private var answeringGroup: String {
        switch catalog.answerer {
        case .onDevice: return "iphone"
        case .claude: return "claude"
        case .endpoint: return "server"
        case .mac: return "mac"
        case .none: return ""
        }
    }
    private func isOpen(_ key: String) -> Bool { (openGroups ?? [answeringGroup]).contains(key) }
    private func toggle(_ key: String) {
        var g = openGroups ?? [answeringGroup]
        if g.contains(key) { g.remove(key) } else { g.insert(key) }
        withAnimation(.easeInOut(duration: 0.2)) { openGroups = g }
    }
    /// One group: its header row (where it runs, the model it would answer with, a check when it answers now), then its
    /// choices while open. In Settings' full surfaces the content shows as before.
    @ViewBuilder
    private func modelGroup<C: View>(_ key: String, _ title: String, symbol: String, model: String?, @ViewBuilder _ content: () -> C) -> some View {
        if fullControls {
            content()
        } else {
            // Fix-up 1 (B5, T 12-22: "Open in place") — the header and its models are one card: a hairline under the
            // header, the rows inside the same shape, no caption between them. Structure with today's styling.
            VStack(alignment: .leading, spacing: 0) {
                Button { toggle(key) } label: {
                    ModelGroupHeader(title: title, symbol: symbol, model: model, answering: answeringGroup == key, open: isOpen(key))
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("picker.group.\(key)")
                if isOpen(key) {
                    Rectangle().fill(AppearancePalette.ink.opacity(0.12)).frame(height: 0.5).padding(.horizontal, 14)
                        .accessibilityIdentifier("picker.group.\(key).hairline")
                    VStack(alignment: .leading, spacing: 10) { content() }
                        .environment(\.modelGroupCard, true)
                        .padding(.bottom, 4)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(AppearancePalette.ink.opacity(0.05)))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("picker.groupCard.\(key)")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Brief AJ3 — Settings context: a Mac header (name + connected state).
                if fullControls, let macName {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(macName).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                            Text(catalog.reachable ? "Connected" : "Not reachable right now")
                                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        }
                        Spacer()
                    }
                }
                // 1.1-D — Settings → Your own models → Models: what answered at the endpoint, and the model chats use.
                if fullControls, catalog.source == .server {
                    serverHeader
                }
                if let err = catalog.lastActionError {
                    actionErrorBanner(err)
                }
                if catalog.source == .host, catalog.reachable, !catalog.installed.isEmpty {   // 1.1-D — no deleting on a server
                    HStack {
                        Spacer()
                        Button(editing ? "Done" : "Edit") { withAnimation(.easeInOut(duration: 0.2)) { editing.toggle() } }
                            .font(appFont.font(size: 15, weight: editing ? .semibold : .regular, relativeTo: .subheadline))
                            .foregroundStyle(Color(hexString: "1B59C2"))
                    }
                }
                if canToggleThinking {
                    section("THINKING") {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Thinking").font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                                Text("Slower, more careful answers. Off by default.")
                                    .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                            }
                            Spacer()
                            Button { thinkEnabled.toggle() } label: {
                                PickerPill(filled: thinkEnabled, stroked: !thinkEnabled) {
                                    Text(thinkEnabled ? "Thinking on" : "Thinking off").font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                                        .foregroundStyle(AppearancePalette.ink.opacity(thinkEnabled ? 0.9 : 0.55))
                                }
                            }.buttonStyle(.plain)
                        }.padding(.vertical, 12)
                    }
                }

                // C4b2 (T ruling 2026-10-09: model choice is independent of pairing) — every source is listed whatever
                // the pairing or the Mac's reachability: Apple Intelligence (with the reason when it isn't ready yet),
                // the user's own server, then the Mac's models (greyed while it's away).
                if !fullControls, catalog.onDeviceAvailable || catalog.onDeviceNote != nil {
                    modelGroup("iphone", "This \(ModelRouter.deviceNoun)", symbol: ModelGroupSymbols.device, model: ModelRouter.foundationModelName) {
                    section(nil) {
                        sourceRow(icon: "apple.logo", title: ModelRouter.foundationModelName,
                                  subtitle: catalog.onDeviceNote ?? "Private, on this \(ModelRouter.deviceNoun) · short notes and quick questions",
                                  chosen: catalog.onDevice, enabled: catalog.onDeviceAvailable, id: "picker.appleIntelligence") {
                            catalog.useOnDevice()
                        }
                    }
                    }
                }
                // A group shows only when it's set up (Settings' Mac page always). Fix-up 1 (A8): set up = paired, the Host
                // switched on, and a model to answer with; an old pairing alone (T's phone, from the Host arc) showed
                // "Your Mac · No model chosen". Fix-up 1 (A8): the ruled order (12-21): This iPhone, Your Mac, Your server, Claude.
                if fullControls || catalog.macGroupSetUp {
                modelGroup("mac", "Your Mac", symbol: ModelGroupSymbols.mac, model: catalog.macGroupLine) {
                if catalog.isPaired, !catalog.reachable {
                    Text(catalog.models.isEmpty ? "Can't reach your Mac right now."
                                                : "Can't reach your Mac right now. Its models are here for when it's back.")
                        .font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                        .accessibilityIdentifier("picker.macUnreachable")
                }
                if !catalog.installed.isEmpty {
                    section("INSTALLED") { rows(catalog.installed) }
                        .opacity(catalog.reachable ? 1 : 0.5)
                    // Brief AJ3 — Eject-all is a FULL-controls (Settings) affordance only.
                    if fullControls, catalog.installed.contains(where: { $0.isResident }) {
                        Button { Task { await catalog.ejectAll() } } label: {
                            Text("Eject all from memory").font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                                .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(AppearancePalette.ink.opacity(0.10)))
                        }.buttonStyle(.plain).disabled(catalog.busyTag != nil).padding(.leading, 4).padding(.top, 2)
                    }
                }
                // Brief AJ3 — Memory policy is FULL-controls (Settings) only; the quick
                // switcher hides it.
                if fullControls, !catalog.residencyCards.isEmpty {
                    section("MEMORY") {
                        ForEach(Array(catalog.residencyCards.enumerated()), id: \.element.id) { i, card in
                            if i > 0 { divider }
                            residencyRow(card)
                        }
                    }
                    if !catalog.residencyFine.isEmpty {
                        Text(catalog.residencyFine).font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4)).padding(.horizontal, 4)
                    }
                }
                if catalog.reachable, !catalog.available.isEmpty {
                    section("AVAILABLE TO DOWNLOAD") {
                        rows(catalog.available)
                        if catalog.source == .host {   // 1.1-D — a server offers the curated list only
                            divider
                            moreModelsStub
                        }
                    }
                }
                if catalog.source == .server, catalog.reachable, catalog.models.isEmpty {
                    Text("No models on this server yet.")
                        .font(appFont.font(size: 14, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
                if catalog.isPaired, catalog.reachable, catalog.models.isEmpty {
                    Text("No models available for this Mac.")
                        .font(appFont.font(size: 14, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
                }   // the Mac group
                }
                if !fullControls, let endpoint = catalog.endpoint {
                    let server = HostCatalog.server
                    modelGroup("server", "Your server", symbol: ModelGroupSymbols.server, model: catalog.endpointGroupLine) {
                    section(nil) {
                        if catalog.endpointReachable, !server.installed.isEmpty {
                            // 1.1-D — every model on the server; the pick answers (a model that isn't loaded loads first).
                            ForEach(Array(server.installed.enumerated()), id: \.element.id) { i, m in
                                if i > 0 { divider }
                                HStack(spacing: 6) {
                                    sourceRow(icon: "server.rack", title: server.name(m),
                                              subtitle: serverRowSubtitle(m, host: URL(string: endpoint)?.host ?? endpoint),
                                              chosen: catalog.answerer == .endpoint && server.isChosen(m), enabled: true,
                                              id: "picker.endpoint.\(m.tag)") {
                                        Task { await server.use(m.tag) }
                                    }
                                    // Fix-up 3 · 1.5 (T 12-29 ~21:55) — every loaded model carries an eject button, whoever
                                    // loaded it; off while that model is writing an answer. Picking leaves the others loaded.
                                    if m.isResident, server.canManage { serverEjectButton(m, server: server) }
                                }
                            }
                        } else {
                            sourceRow(icon: "server.rack", title: catalog.endpointName,
                                      subtitle: (catalog.endpointReachable ? "" : "Not reachable right now · ") + (URL(string: endpoint)?.host ?? endpoint),
                                      chosen: catalog.answerer == .endpoint, enabled: catalog.endpointReachable, id: "picker.endpoint") {
                                catalog.useEndpoint()
                            }
                        }
                    }
                    }
                }
                if catalog.source == .server, !catalog.reachable, let err = catalog.serverError {
                    Text(err)
                        .font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                        .accessibilityIdentifier("picker.serverUnreachable")
                }
                // Cloud keys first cut — Claude, with the user's key (testing builds): the models the API lists for it.
                if !fullControls, FeatureFlags.cloudProviders, claude.state != .noKey {
                    modelGroup("claude", "Claude", symbol: ModelGroupSymbols.cloud, model: ClaudeCatalog.pickedModel.map { claude.name(for: $0) }) {
                    section(nil) {
                        claudeRows
                    }
                    }
                }
                // Brief AJ3 — quick switcher: a row into the full Settings → Models surface.
                if !fullControls, let onManageModels {
                    Button { onManageModels() } label: {
                        HStack {
                            Image(systemName: "slider.horizontal.3")
                            Text("Manage models").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.3))
                        }
                        .foregroundStyle(AppearancePalette.ink.opacity(0.85))
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AppearancePalette.ink.opacity(0.05)))
                    }.buttonStyle(.plain)
                }
                // Brief AJ3 — full controls (Settings): "Forget this Mac" lives at the bottom. C2c (T ruling 2026-10-09:
                // pairing is durable) — this is the ONLY way a pairing ends, and it asks first.
                if fullControls, onForget != nil {
                    Button(role: .destructive) { confirmForget = true } label: {
                        HStack {
                            Image(systemName: "xmark.circle")
                            Text("Forget this Mac").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline))
                            Spacer()
                        }
                        .foregroundStyle(.red.opacity(0.8))
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.08)))
                    }.buttonStyle(.plain).padding(.top, 4)
                }
            }
            .padding(20)
        }
        .background(AppearancePalette.bgElevated.ignoresSafeArea())
        .forgetMacAlert(isPresented: $confirmForget) { onForget?() }
        // Exactly ONE grabber — the system's. A hand-drawn Capsule on top of the sheet's own
        // .automatic indicator was stacking two (T's screenshot); keep the standard system one.
        .presentationDragIndicator(.visible)
        // ONE confirmation (T-ruled): Edit is gate 1, this is gate 2; for a resident model the copy
        // IS the Host's 409 eject_first message and confirming ejects-then-deletes (not a 3rd gate).
        .confirmationDialog(
            pendingDelete?.hostRefusal ?? "Delete \(pendingDelete?.display ?? "this model")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { pd in
            Button(pd.hostRefusal != nil ? "Eject & Delete" : "Delete", role: .destructive) {
                Task {
                    if pd.hostRefusal != nil { await catalog.ejectThenDelete(pd.tag) }
                    else { await catalog.delete(pd.tag) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pd in
            Text(pd.hostRefusal ?? "This frees \(pd.sizeGB) GB. You'd re-download it to use it again.")
        }
        // §18 PRE-load memory notice — the Host composes the string, we render it before committing
        // the load. Guaranteed-visible (a modal), unlike a post-load banner at the top of a scrolled sheet.
        .confirmationDialog(
            "Load \(pendingLoad?.display ?? "this model")?",
            isPresented: Binding(get: { pendingLoad != nil }, set: { if !$0 { pendingLoad = nil } }),
            titleVisibility: .visible,
            presenting: pendingLoad
        ) { pl in
            Button("Load") { Task { await catalog.load(pl.tag) } }
            Button("Cancel", role: .cancel) {}
        } message: { pl in
            Text(pl.notice)
        }
        .alert("Install a model", isPresented: $showInstallByName) {
            TextField("e.g. mistral or llama3.1:8b", text: $installName)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Install") {
                let tag = installName.trimmingCharacters(in: .whitespacesAndNewlines)
                installName = ""
                if !tag.isEmpty { Task { await catalog.install(tag) } }
            }
            Button("Cancel", role: .cancel) { installName = "" }
        } message: {
            Text("Enter any Ollama model name to install it.")   // sweep 2b · 1f — no probe talk
        }
        .task { await catalog.refresh(); await catalog.fetchResidency() } // fetch on sheet-open, off the render path
        .task { if !fullControls { await ClaudeCatalog.shared.refresh() } }   // cloud keys first cut — the key's model list
        .sheet(item: $pendingClaude) { p in
            // Cloud keys first cut (outcome 5) — the one-time consent, before the first request to Anthropic ever.
            CloudConsentSheet(modelName: p.name, onAgree: {
                CloudBoundary.recordConsent(.anthropic)
                claude.use(p.id)
                pendingClaude = nil
                dismiss()
            }, onCancel: { pendingClaude = nil })
        }
    }

    private var divider: some View { Divider().overlay(AppearancePalette.ink.opacity(0.08)) }

    /// Fix-up 3 · 1.5 — the small eject button beside a loaded server model (DRAFT look: the system "eject" symbol, T to
    /// art-direct). Off while that model writes an answer (`ServerAnswering`) or while another server action runs; the
    /// picker stays open, and the row's "Loaded" goes once the server says it is out (`HostCatalog.eject` waits for that).
    private func serverEjectButton(_ m: CatalogModel, server: HostCatalog) -> some View {
        _ = ServerAnswering.Tick.shared.n   // observed: the marks changed
        let sm = server.serverModels.first { $0.id == m.tag }
        let answering = ServerAnswering.isAnswering([m.tag] + (sm?.instances ?? []))
        let busy = server.busyTag == m.tag
        let off = answering || server.busyTag != nil
        return Button { Task { await server.eject(m.tag) } } label: {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "eject").font(.system(size: 14, weight: .semibold)) }
            }
            .foregroundStyle(AppearancePalette.ink.opacity(off ? 0.25 : 0.75))
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(off)
        .accessibilityLabel("Eject \(server.name(m))")
        .accessibilityHint(answering ? "Off while this model is writing an answer" : "Frees the model from your server's memory")
        .accessibilityIdentifier("picker.eject.\(m.tag)")
    }

    /// 1.1-D — the quick switcher's line under a server model: loaded (with its window) or not, and where.
    private func serverRowSubtitle(_ m: CatalogModel, host: String) -> String {
        let state = m.isResident ? "Loaded" : "Not loaded"   // sweep 2b · 1f — no "Context N tokens"
        return "\(state) · \(host)"
    }

    /// 1.1-D — Settings' server header: what was detected (Ollama 0.x / LM Studio / OpenAI-compatible), and the model
    /// chats use with its window.
    private var serverHeader: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: catalog.reachable ? "checkmark.seal.fill" : "wifi.slash")
                .foregroundStyle(catalog.reachable ? Color.green : AppearancePalette.ink.opacity(0.4))
            VStack(alignment: .leading, spacing: 2) {
                Text(catalog.serverKind?.label ?? "Your server")
                    .font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    .accessibilityIdentifier("server.kind")
                Text(catalog.reachable ? (catalog.serverHost.map { "Connected · \($0)" } ?? "Connected")
                                       : "Not reachable right now")
                    .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                if catalog.reachable, let c = catalog.chosen {
                    Text("Chats use \(catalog.name(c))" + (c.isResident ? "" : " · not loaded yet"))   // sweep 2b · 1f
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                        .accessibilityIdentifier("server.chosen")
                }
                if catalog.serverKind?.canManage == false {
                    Text("This server can be listed and picked from here. Load and download models on the server itself.")
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
    }

    // The Host's refusal for a failed load/eject/download (e.g. 507 "Not enough disk space…"),
    // shown verbatim so the action doesn't just silently revert. Dismissable; also cleared when
    // the next action starts.
    private func actionErrorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13)).foregroundStyle(Color(hexString: "C2571B"))
            Text(text).font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { catalog.lastActionError = nil } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }.buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hexString: "C2571B").opacity(0.10)))
    }

    /// C4b2 — one answer source the picker can switch to (Apple Intelligence, the user's server): ✓ when it's the one
    /// answering; disabled — with its reason as the subtitle — when it can't answer yet.
    /// Cloud keys first cut — one row per Claude model the key can use. The first pick ever shows the consent sheet.
    @ViewBuilder private var claudeRows: some View {
        switch claude.state {
        case .loading where claude.models.isEmpty:
            HStack { ProgressView(); Text("Asking Anthropic for your models…").font(appFont.font(size: 13, relativeTo: .footnote)) }
                .foregroundStyle(AppearancePalette.ink.opacity(0.6)).padding(.vertical, 12)
        case .failed(let why) where claude.models.isEmpty:
            VStack(alignment: .leading, spacing: 8) {
                Text(why).font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                    .accessibilityIdentifier("picker.claude.error")
                // Vision amend (c) — the fix, one tap away (the menu closes; Settings opens on the key field).
                OpenClaudeSettingsButton { dismiss() }
            }
            .padding(.vertical, 12)
        default:
            ForEach(Array(claude.models.enumerated()), id: \.element.id) { i, m in
                if i > 0 { divider }
                Button {
                    if CloudBoundary.hasConsent(.anthropic) { claude.use(m.id); dismiss() }
                    else { pendingClaude = PendingClaude(id: m.id, name: m.displayName) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "cloud").font(.system(size: 15)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.displayName).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                            Text(claudeSubtitle(m)).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if catalog.answerer == .claude && ClaudeCatalog.pickedModel == m.id {
                            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(hexString: "2E9E4F"))
                        }
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("picker.claude.\(m.id)")
            }
        }
    }

    private func claudeSubtitle(_ m: AnthropicClient.Model) -> String {
        var s = "Anthropic · your API key"
        if let q = ClaudePrices.quote(for: m.id) {
            // Fix-up 2 (B) — "≈" and whose price when the page doesn't list this model yet; "your price" when entered.
            s += String(format: " · %@$%g in / $%g out per million tokens", q.approx ? "≈" : "", q.price.input, q.price.output)
            if q.approx, let b = q.basis { s += " (as \(b))" }
            if q.source == .entered { s += " (your price)" }
        }
        if m.imageInput == true { s += " · can see pictures" }   // vision: Anthropic's model list says so
        return s
    }

    private func sourceRow(icon: String, title: String, subtitle: String, chosen: Bool, enabled: Bool, id: String,
                           _ pick: @escaping () -> Void) -> some View {
        Button {
            pick()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    Text(subtitle).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(hexString: "2E9E4F"))
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func rows(_ models: [CatalogModel]) -> some View {
        ForEach(Array(models.enumerated()), id: \.element.id) { i, m in
            if i > 0 { divider }
            ModelSheetRow(model: m, catalog: catalog, editing: editing, onDelete: requestDelete, onLoad: requestLoad,
                          showSearchWriter: fullControls && m.isInstalled)
        }
    }

    /// One residency-mode card — name (+ recommended) · ruled description · active check. Copy is the
    /// Host's (from /v1/residency), never phone-authored.
    @ViewBuilder private func residencyRow(_ card: ResidencyModeCard) -> some View {
        Button { Task { await catalog.setResidencyMode(card.id) } } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(card.name).font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                        if card.recommended {
                            Text("recommended").font(appFont.font(size: 10, weight: .semibold, relativeTo: .caption2)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color(hexString: "1B59C2")))
                        }
                    }
                    Text(card.description).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if catalog.residencyMode == card.id {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Color(hexString: "1B59C2"))
                }
            }.padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func section<C: View>(_ label: String?, @ViewBuilder _ content: () -> C) -> some View {
        PickerSection(label: label, content: content())
    }

    // No walled garden: install any Ollama model by name (it arrives unverified, probed on load).
    private var moreModelsStub: some View {
        Button { showInstallByName = true } label: {
            HStack {
                Text("More models").font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                Spacer()
                Text("install any model by name").font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
            }.padding(.vertical, 14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

extension CatalogModel {
    /// Sweep 2b · 1f (decisions 2026-11-21: "no developer details in the model picker") — the row's meta line is the
    /// size only. The capability list, the thinking / tools ladder ("Thinking (unverified)", "Tools (unverified)", "No
    /// tools") and the context window stay on the model (logic, the testing-only recorder) but never reach the UI; the
    /// curated prose (memory note, capability, posture) shows under it as before.
    var pickerMeta: String { sizeBytes > 0 ? "\(Int((Double(sizeBytes) / 1e9).rounded())) GB" : "" }
}

/// One model row: name + (blue "in memory" badge on the resident) + Eject/Load/Download, and the
/// FULL curated copy always-visible (T's ruling). The metadata line names thinking support via
/// `thinkingCopy` — the honest ladder over BOTH measured traits (can-think + can-be-told-not-to).
private struct ModelSheetRow: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let model: CatalogModel
    var catalog: HostCatalog
    var editing: Bool = false
    var onDelete: (CatalogModel) -> Void = { _ in }
    var onLoad: (CatalogModel) -> Void = { _ in }
    /// The search switch — Settings' Manage models pages only (the server's models, the Mac's models), installed rows.
    var showSearchWriter: Bool = false

    private var meta: String { model.pickerMeta }

    /// Vision — the row's picture line (nil: nothing to say).
    private var visionLine: String? {
        if catalog.source == .server {
            return VisionCapability.shared.receipts[VisionCapability.serverKey(model.tag)]?.supports == true ? "Can see pictures" : nil
        }
        if model.visionMeasured { return model.supportsVision ? "Can see pictures" : nil }
        if !model.visionReported && model.isResident { return "Pictures need the AirPad Host update (0.1.3) on your Mac." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(catalog.name(model)).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                    .lineLimit(1).truncationMode(.tail)
                // Brief BZ — the V1 default / recommended-to-download model (Qwen3 4B). Green so it
                // reads distinctly from the blue "in memory" state badge; the Host's `recommended` flag.
                if model.recommended {
                    Text("recommended").font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color(hexString: "2E9E4F")))
                }
                if model.isResident {
                    Text("in memory").font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color(hexString: "1B59C2")))
                }
                if catalog.source == .server, catalog.isChosen(model) {
                    // 1.1-D — the model chats on this server use.
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color(hexString: "2E9E4F"))
                        .accessibilityLabel("Chats use this model")
                }
                Spacer(minLength: 8)
                action
            }
            if !meta.isEmpty {
                Text(meta).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
            }
            if showSearchWriter {
                SearchWriterRow(model: model, route: catalog.source == .server ? .server : .mac)
            }
            // Vision — measured, never claimed: "Can see pictures" once measured; a Host too old to measure says so.
            if let v = visionLine {
                Label(v, systemImage: "eye")
                    .font(appFont.font(size: 13, weight: .medium, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("picker.vision.\(model.tag)")
            }
            // live-17 (2b) — the 30B: which Mac it needs, said plainly, above the curated prose.
            if let note = model.memoryNote {
                Label(note, systemImage: "memorychip")
                    .font(appFont.font(size: 13, weight: .medium, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.capability.isEmpty {
                Text(model.capability).font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.posture.isEmpty {
                Text(model.posture).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Live download progress — the Host streams {phase, percent}; no more frozen "Working…".
            if catalog.busyTag == model.tag, let pct = catalog.busyPercent {
                ProgressView(value: Double(pct), total: 100)
                    .tint(Color(hexString: "1B59C2"))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var action: some View {
        let busy = catalog.busyTag == model.tag
        if !catalog.reachable {
            EmptyView()   // C4b2 — the Mac is away: its models are listed for reference, nothing to act on
        } else if catalog.source == .server {
            // 1.1-D — the user's own server. Download (curated) · Load (picks it, at AirPad's window) · Use (already
            // loaded, or a server AirPad can't load on) · Eject (the model chats use, loaded). No delete (T: out).
            if !model.isInstalled {
                if catalog.canManage { actionPill("Download", ghost: false, busy: busy) { await catalog.install(model.tag) } }
            } else if model.isResident && catalog.isChosen(model) {
                if catalog.canManage { actionPill("Eject", ghost: true, busy: busy) { await catalog.eject(model.tag) } }
            } else if model.isResident || !catalog.canManage {
                if !catalog.isChosen(model) { actionPill("Use", ghost: false, busy: busy) { await catalog.use(model.tag) } }
            } else {
                actionPill("Load", ghost: false, busy: busy) { await catalog.use(model.tag) }
            }
        } else if editing {
            // Edit mode (T-ruled): Load/Eject SUPPRESSED; Delete on every installed row. This is the
            // only place a third control lives, and it replaces the others — the row never crowds.
            if model.isInstalled {
                Button { onDelete(model) } label: {
                    Text("Delete").font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                        .foregroundStyle(busy ? AppearancePalette.ink.opacity(0.4) : Color(hexString: "C7362F"))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Capsule().strokeBorder(Color(hexString: "C7362F").opacity(0.55), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(busy || catalog.busyTag != nil)
            }
        } else if model.isResident && catalog.answerer != .mac {
            // C4b2 — Apple Intelligence or the server is answering; the loaded Mac model offers "Use" to route back (no reload).
            actionPill("Use", ghost: false, busy: busy) { catalog.useMac(model.tag) }
        } else if model.isResident {
            actionPill("Eject", ghost: true, busy: busy) { await catalog.eject(model.tag) }
        } else if model.isInstalled {
            // Route through onLoad → previews the §18 memory notice and confirms before a big load.
            actionPill("Load", ghost: false, busy: busy) { onLoad(model) }
        } else {
            actionPill("Download", ghost: false, busy: busy) { await catalog.install(model.tag) }
        }
    }

    private func actionPill(_ title: String, ghost: Bool, busy: Bool, _ run: @escaping () async -> Void) -> some View {
        Button { Task { await run() } } label: {
            // While downloading, the label counts up (busyPercent); a LOAD shimmers "Working…"
            // (no progress events → honest "in progress", not an invented percentage).
            Text(busy ? (catalog.busyPercent.map { "\($0)%" } ?? "Working…") : title).font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                .composerShimmer(busy && catalog.busyPercent == nil)
                .foregroundStyle(ghost ? AppearancePalette.ink.opacity(0.9) : .white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Capsule().fill(ghost ? AppearancePalette.ink.opacity(0.10) : Color(hexString: "1B59C2")))
                .opacity(busy ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .disabled(busy || catalog.busyTag != nil)
        .accessibilityIdentifier("modelAction.\(model.tag)")   // 1.1-D — UI tests tap a row's action by model
    }
}

/// The search switch (T 12-28) — one model's "First web search": the model writes its own, or AirPad runs it. Shows the
/// setting in force (his choice, else the default by size); a pick is stored as his choice. Structure and today's styling;
/// the words are drafts.
private struct SearchWriterRow: View {
    @Environment(\.appBodyFont) private var appFont
    let model: CatalogModel
    let route: SearchWriter.Route

    var body: some View {
        let store = SearchWriterStore.shared
        let current = store.effective(model, route: route)
        HStack(spacing: 6) {
            Text(SearchWriter.rowLabel)
                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
            Menu {
                Picker(SearchWriter.rowLabel, selection: Binding(get: { current },
                                                                  set: { store.choose($0, route: route, model: model.tag) })) {
                    ForEach(SearchWriter.allCases, id: \.self) { Text($0.optionLabel).tag($0) }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(current.optionLabel).font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Color(hexString: "1B59C2"))
            }
            .accessibilityIdentifier("searchWriter.\(model.tag)")
        }
    }
}

// MARK: - thought-process block (increment 7)

/// The reasoning-model thought process of the LATEST turn — NAMED "Thought process" (the ARTIFACT),
/// deliberately NOT "Thinking" (the SETTING/pill; T: two different things must not share a word).
/// Collapsed by default, expandable; SHIMMERS while it streams and resolves to a static row once the
/// answer begins. Ephemeral: it reads session.streamingThinking, which is never persisted and resets
/// each turn — send another message and the previous thought process is gone.
struct ThoughtProcessBlock: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    var session: ChatSession
    @State private var expanded = false
    @State private var pulse = false

    /// Still thinking = streaming AND the answer hasn't started.
    private var thinking: Bool { session.isStreaming && session.streamingText.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Thought process")
                        .font(appFont.font(size: 13, weight: .medium, relativeTo: .footnote))
                        .foregroundStyle(AppearancePalette.ink.opacity(thinking ? (pulse ? 0.75 : 0.32) : 0.45))
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.3))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Text(session.streamingThinking)
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    #if DEBUG
                    .gauntletID("chat.thought")   // Brief CH-0 — the expanded Thought-process text
                    #endif
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(AppearancePalette.ink.opacity(0.04)))
        .onChange(of: thinking) { _, t in setPulse(t) }
        .onAppear { setPulse(thinking) }
    }

    private func setPulse(_ on: Bool) {
        if on {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        } else {
            pulse = false
        }
    }
}

extension View {
    /// C2c (T ruling 2026-10-09) — the one confirmation before a pairing ends, shared by Settings → Your Mac and the
    /// pairing sheet. Copy T-approved 2026-10-10.
    func forgetMacAlert(isPresented: Binding<Bool>, forget: @escaping () -> Void) -> some View {
        alert("Forget this Mac?", isPresented: isPresented) {
            Button("Forget", role: .destructive) { forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("AirPad will stop using its models. To reconnect, scan the QR code on your Mac.")   // T-approved 2026-10-10
        }
    }
}

// MARK: - Return sends (Mac)

extension View {
    /// Mac sweep 1 · N15 [T]: in a send field on the Mac, Return sends and ⇧Return (or ⌥Return) adds a line; an input
    /// method's Return (confirming marked text, e.g. Japanese or an accent) still goes to the text system. iPhone and iPad
    /// are unchanged (the keyboard's return key adds a line). `send` runs only when `enabled`.
    func macReturnSends(focused: Bool, enabled: Bool, send: @escaping () -> Void) -> some View {
        #if targetEnvironment(macCatalyst)
        return modifier(MacReturnSendModifier(focused: focused, enabled: enabled, send: send))
        #else
        return self
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private struct MacReturnSendModifier: ViewModifier {
    let focused: Bool
    let enabled: Bool
    let send: () -> Void
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: focused, initial: true) { _, f in register(f) }
            .onChange(of: enabled) { _, _ in register(focused) }
            .onDisappear { MacReturnSend.clear(token) }
    }

    private func register(_ f: Bool) {
        if f { MacReturnSend.set(token, enabled: enabled, send: send) } else { MacReturnSend.clear(token) }
    }
}

/// The SwiftUI vertical TextField on Catalyst inserts a newline for Return before SwiftUI's key handlers see it, so the
/// key is taken where AppKit first gets it: a local key-down monitor (through the runtime, as `MacSearchEscape`).
@MainActor enum MacReturnSend {
    private static var owner: UUID?
    private static var enabled = false
    private static var send: (() -> Void)?
    private static var monitor: AnyObject?

    static func set(_ id: UUID, enabled e: Bool, send s: @escaping () -> Void) {
        owner = id; enabled = e; send = s; installMonitor()
    }
    static func clear(_ id: UUID) { if owner == id { owner = nil; send = nil; enabled = false } }

    /// Return is ours only when a text input has focus, isn't composing (marked text belongs to the input method), and
    /// nothing (an alert, a sheet) is presented over the window (sweep 1 review).
    private static func returnIsOurs() -> Bool {
        if MacPresentation.somethingPresented() { return false }
        FirstResponderProbe.current = nil
        UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
        guard let input = FirstResponderProbe.current as? UITextInput else { return false }
        return input.markedTextRange == nil
    }

    private static func installMonitor() {
        guard monitor == nil, let cls: AnyClass = NSClassFromString("NSEvent") else { return }
        let sel = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let m = class_getClassMethod(cls, sel) else { return }
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
        let handler: @convention(block) (AnyObject) -> AnyObject? = { event in
            let code = (event.value(forKey: "keyCode") as? NSNumber)?.intValue
            guard code == 36 || code == 76 else { return event }   // Return, keypad Enter
            let flags = (event.value(forKey: "modifierFlags") as? NSNumber)?.uintValue ?? 0
            // ⇧ (1<<17) ⌃ (1<<18) ⌥ (1<<19) ⌘ (1<<20): the text system's (a new line) or a menu's.
            guard flags & (0xF << 17) == 0 else { return event }
            return MainActor.assumeIsolated {
                guard owner != nil, let send, returnIsOurs() else { return event }
                if enabled { send() }
                return nil   // a disabled send still swallows Return: an empty field doesn't fill with blank lines
            }
        }
        monitor = unsafeBitCast(method_getImplementation(m), to: Add.self)(cls, sel, 1 << 10, handler)   // key down
    }
}

@MainActor enum FirstResponderProbe { static weak var current: UIResponder? }

/// Sweep 1 review — a sheet, alert or popover is up over the app's window (key monitors then leave keys to it).
@MainActor enum MacPresentation {
    static func somethingPresented() -> Bool {
        // Catalyst puts a sheet in a window of its own; a presentation can also sit on the main window's root.
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            guard let main = scene.windows.first(where: { $0.windowLevel == .normal }) else { continue }
            if main.rootViewController?.presentedViewController != nil { return true }
            if let key = scene.windows.first(where: \.isKeyWindow), key !== main { return true }
        }
        return false
    }
}
extension UIResponder {
    @objc func airpadCaptureFirstResponder() { FirstResponderProbe.current = self }
}
#endif

// MARK: - Fix-up 1 (B5): the model menu's group header, its symbols, and sections inside a group's card

extension EnvironmentValues {
    /// Inside an open group's card: a section draws no card of its own.
    @Entry var modelGroupCard: Bool = false
}

/// A section of model rows. Inside a group's card it is bare (the card is the group's); elsewhere its own card, as before.
struct PickerSection<C: View>: View {
    let label: String?
    let content: C
    @Environment(\.modelGroupCard) private var inCard
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let label {
                Text(label).font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.4))
                    .padding(.leading, inCard ? 14 : 4).padding(.top, inCard ? 8 : 0)
            }
            if inCard {
                VStack(spacing: 0) { content }.padding(.horizontal, 14)
            } else {
                VStack(spacing: 0) { content }
                    .padding(.horizontal, 14)
                    .background(RoundedRectangle(cornerRadius: 18).fill(AppearancePalette.ink.opacity(0.05)))
            }
        }
    }
}

/// A group's header row: its symbol, where it runs, the model it would answer with, the check when it answers now.
struct ModelGroupHeader: View {
    let title: String
    let symbol: String
    let model: String?
    var answering = false
    var open: Bool? = nil
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(appFont.font(size: 16, weight: .semibold, relativeTo: .subheadline))
                    .foregroundStyle(AppearancePalette.ink)
                if let model {
                    Text(model).font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer()
            if answering {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hexString: "1B59C2"))
                    .accessibilityLabel("Answering now")
            }
            if let open {
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppearancePalette.ink.opacity(0.35))
            }
        }
    }
}

/// The symbol on each group: `iphone` for this device (not the Apple Intelligence mark), `cloud` for Claude (T 12-22);
/// `server.rack` for Your server, `desktopcomputer` for Your Mac (T 12-24, from the testing picker, now removed).
enum ModelGroupSymbols {
    static var device: String { ModelRouter.deviceNoun == "iPad" ? "ipad" : "iphone" }
    static let cloud = "cloud"
    static let server = "server.rack"
    static let mac = "desktopcomputer"
}
