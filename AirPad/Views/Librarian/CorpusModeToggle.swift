import SwiftUI

/// ★ The three-state pill: what the NEXT message reads (Librarian rebuild step 1; T 12-19 "I think generally I approve",
/// 12-20 the composer, wireframe D). **General** = the model's own knowledge (+ the web where it searches), no
/// retrieval; **Library** = the Librarian finds what to read in the library; **an entry** (its title) = the entry the
/// Librarian read in full and will read again on every follow-up until another is named, the question names something it
/// doesn't mention, or this pill is tapped. One tap: General ↔ Library; from an entry, back to Library (no menu).
/// The state is saved with the chat (`ChatSession.mode` + `workingSet`); `LibrarianState.corpusAware` is the default a
/// new chat starts with and mirrors the bound chat's General / Library choice.
/// Legibility (T is colourblind): the state reads by SHAPE + LABEL + ICON, never colour. The look is today's styling;
/// T art-directs it. Fixed width, one row, never a sideways-scrolling strip (T 09-21: the gesture conflict).
/// The accessibility labels "General mode" / "Library mode" are what the UI gauntlet drives; the entry state reads
/// "Reading <title>" (a tap returns to Library).
struct CorpusModeToggle: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    @Environment(CorpusStore.self) private var store
    let librarian: LibrarianState
    let chat: ChatSession
    var identifier: String
    /// After a flip (the Librarian's first-use coach-mark).
    var onFlip: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Shown: Equatable { case general, library, entry(String) }

    private var shown: Shown {
        let general = !(chat.mode.map { $0 == ChatSession.libraryMode } ?? librarian.corpusAware)
        if general { return .general }
        let open = chat.workingSet.compactMap { id in store.nodes.first { $0.id == id && !store.isHidden($0) } }
        guard let first = open.first else { return .library }
        let title = first.title.isEmpty ? "Untitled entry" : first.title
        return .entry(open.count > 1 ? "\(title) + \(open.count - 1)" : title)
    }

    var body: some View {
        let s = shown
        Button {
            librarian.pendingWebSearchOffer = nil   // AI5 — a manual flip retires any stale offer
            librarian.bindChat(chat)
            switch s {
            case .entry: librarian.letGoOfEntries(chat)       // back to Library; the chat's focus is cleared
            case .general, .library: librarian.corpusAware.toggle()   // stored + mirrored onto the chat (didSet)
            }
            onFlip()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon(s))
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(label(s))
                    .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 150, alignment: .leading)
                    .fixedSize(horizontal: s == .general || s == .library, vertical: false)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(AppearancePalette.ink.opacity(s == .general ? 0.55 : 0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(AppearancePalette.ink.opacity(s == .general ? 0.05 : 0.12)))
            .overlay(
                // Stroke when the library is read — a grayscale-legible shape cue for "on"; heavier on an entry.
                Capsule().strokeBorder(AppearancePalette.ink.opacity(s == .general ? 0 : 0.28), lineWidth: isEntry(s) ? 1.5 : 1)
            )
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75), value: s)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility(s))
        .accessibilityHint(isEntry(s) ? "Tap to read the whole library again."
                           : "General mode — answers from the model; Library mode — reads and cites your entries.")
        .accessibilityIdentifier(identifier)
    }

    private func isEntry(_ s: Shown) -> Bool { if case .entry = s { return true } else { return false } }
    private func icon(_ s: Shown) -> String {
        switch s { case .general: return "globe"; case .library: return "books.vertical.fill"; case .entry: return "doc.text.fill" }
    }
    private func label(_ s: Shown) -> String {
        switch s { case .general: return "General"; case .library: return "Library"; case .entry(let t): return t }
    }
    private func accessibility(_ s: Shown) -> String {
        switch s { case .general: return "General mode"; case .library: return "Library mode"; case .entry(let t): return "Reading \(t)" }
    }
}
