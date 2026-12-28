import SwiftUI

/// ★ Part C (T 12-27 point 1: "Yes that's right") — the pill is the chat's library switch, two states, in the same place,
/// per chat. On: the Librarian may read from the library when a question needs it; off: nothing new is read (the chat
/// keeps what it already read). It never moves by itself: only a tap changes it. There is no entry state any more (an entry
/// handed in through the plus is read first and then simply held by the chat; the Ask hint names it until then).
/// The switch lives in the sidecar (`ChatReadingRecord.libraryOn`) through `LibrarianState.corpusAware`.
/// Legibility (T is colourblind): the state reads by SHAPE + LABEL + ICON, never colour. The look is today's styling and
/// the two labels are drafts; T art-directs both. Fixed width, one row.
/// The accessibility labels "Library access on" / "Library access off" are what the UI gauntlet drives.
struct CorpusModeToggle: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass
    let librarian: LibrarianState
    let chat: ChatSession
    var identifier: String
    /// Part H fix (s66) — on the launcher the next question starts a new chat: show and flip that chat's switch-to-be
    /// (`LibrarianState.nextChatLibraryOn`), not the last chat's.
    var forNextChat = false
    /// After a flip (the Librarian's first-use coach-mark).
    var onFlip: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Draft labels (T's to choose): the two states.
    static let onLabel = "Library"
    static let offLabel = "Library off"

    var body: some View {
        let on = forNextChat ? librarian.nextChatLibraryOn : librarian.libraryOn(chat)
        Button {
            librarian.pendingWebSearchOffer = nil   // AI5 — a manual flip retires any stale offer
            if forNextChat {
                librarian.nextChatLibraryOn = !on   // the new chat's switch, taken when it starts
            } else {
                librarian.bindChat(chat)
                librarian.corpusAware = !on         // the chat's switch (sidecar)
            }
            onFlip()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "books.vertical.fill" : "books.vertical")
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(on ? Self.onLabel : Self.offLabel)
                    .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(AppearancePalette.ink.opacity(on ? 0.9 : 0.55))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(AppearancePalette.ink.opacity(on ? 0.12 : 0.05)))
            .overlay(
                // Stroke while the library is on — a grayscale-legible shape cue for "on".
                Capsule().strokeBorder(AppearancePalette.ink.opacity(on ? 0.28 : 0), lineWidth: 1)
            )
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Library access on" : "Library access off")
        .accessibilityHint(on ? "Tap to stop this chat reading from your library." : "Tap to let this chat read from your library.")
        .accessibilityIdentifier(identifier)
    }
}
