import Foundation
import Observation

@MainActor
@Observable
final class AppRouter {
    enum EntryMode: Sendable, Equatable {
        case dashboard
        /// Recents-first landing surface (Notes model). Cold-launch default;
        /// Dashboard sits one level up as the hub. Promotes the recency list
        /// from a dashboard sheet into a top-level surface — see
        /// `RecentsView`.
        case recents
        case canvas
        /// QuikCapture — a standalone capture screen reached DIRECTLY from the
        /// URL scheme (`airpad://quikcapture` / Action Button). Rendered at the
        /// ContentView root as its own view (`QuikCaptureView`), never routed
        /// through the Dashboard, so entry is instant (no flash) and the
        /// Librarian is simply not part of the surface.
        case quikCapture
        /// Scoped collection canvas (Canvas Chrome arc D1c). Routes
        /// through `AppRouter` rather than a `NavigationStack` push so
        /// `CanvasView` / `VerticalScrollView` stay top-level surfaces — their
        /// internal `NavigationStack` collides with the dashboard's outer
        /// stack and renders SwiftUI's missing-destination placeholder.
        /// Back chevron returns to dashboard via `.dashboard` route.
        case collectionCanvas(id: String)
        /// Brief U — the seeded sample library as a whole, scoped to its node set
        /// (`CanvasScope.nodeIDs(store.sampleNodeIDs)`). Reuses the collection-canvas
        /// pipeline but carries no collection identity, so entering it never marks a
        /// collection "used" (a capture can't then default into the sample).
        case sampleCanvas
    }

    static var shared: AppRouter?

    /// Brief CE — a cold launch from the Quick Capture CONTROL fires the `airpad://quikcapture` deep
    /// link via `SceneDelegate.willConnectTo` BEFORE this router exists, so `AppRouter.shared?` is nil
    /// and the write no-ops (→ lands on Recents). SceneDelegate latches this flag instead; the real
    /// router consumes it in `init()`, so the route survives regardless of init-vs-scene-connect order.
    /// (The Action Button runs warm → `shared` already set → the direct write works; this fixes cold.)
    static var pendingQuikCapture = false

    var entryMode: EntryMode = .recents {
        // Launch hand-off (2026-12-16) — every route into Quick Capture (the link, the Control / Action button's intent,
        // the App Group hand-off) passes here: the launch mark never stands between capture and the keyboard.
        didSet { if entryMode == .quikCapture { LaunchHandoff.shared.captureOpened() } }
    }

    /// Mirror of the in-layout Librarian panel's detent — `true` when
    /// the panel is at peek (`.tip`), `false` at half / full / hidden.
    /// Owned by `LibrarianPanelStateModel`; mirrored here from
    /// `ContentView` via `.onChange(of: panelState.state)` so views
    /// without direct access to the panel model can gate themselves
    /// on the detent. Capture "+" buttons in `CanvasView` and
    /// `VerticalScrollView` use it to hide themselves while the Librarian is
    /// raised (peek-pill clearance only covers the peek detent, so at
    /// half / full the chevron region overlaps the "+" hit target —
    /// fix-pass v3 Item 2a).
    var librarianAtPeek: Bool = false

    /// 1.1-B fix-up (F) — the ≡ slide-out menu is open: the floating Librarian pills (search pill / peek) fade out in step
    /// with the menu's slide and come back when it closes, so nothing renders over the menu.
    var slideOutMenuOpen: Bool = false

    /// Brief AG3 — true once the Map on screen has SETTLED (first frame rendered and, in
    /// territory mode, the card-basis territories formed). Set by `CanvasView`; false while no
    /// Map is mounted. `CanvasChrome` waits on it before showing a first-run callout over the Map.
    var mapSettled: Bool = false


    /// Capture mode (ws-note-primitive / capture-flow). When true the user is in
    /// the focused blank-node capture surface: the Librarian ducks, the note is
    /// live (keyboard up), and the type-buttons + PastePad are in reach. Set by
    /// the Dashboard "+"; cleared on exit (Done → Recents, or backing out).
    var isCapturing: Bool = false
    /// The node being captured into while `isCapturing`.
    var captureNodeID: String? = nil
    /// Live "the capture note has typed text" signal, fed by `TextEntryBody`
    /// while editing. Drives the Cancel↔Done pill so it flips the instant the
    /// user types — the note's `content` only persists on end-editing, so the
    /// pill can't wait for that (else a "Cancel" tap could discard typed text).
    var captureDraftHasText: Bool = false

    /// Cross-context ENTRY handoff — set when the user enters a node's detail
    /// from OUTSIDE any detail view: a capture "+" (drop into the new note), the
    /// Librarian search "open into node" (trailing icon), a chat citation's
    /// open-note. Each NavigationStack-owning surface observes this and lands the
    /// node at a FRESH depth-1 (map/list/grid swap the path to `[node]`; Dashboard
    /// appends onto its own stack). Landing at depth-1 is correct here because
    /// there is no originating detail to return to — back goes to the surface.
    ///
    /// ★ This is NOT link-following. Following a backlink or a suggestion FROM
    /// WITHIN a detail must STACK so back returns to the detail you were in — that
    /// path uses `NodeDetailRoute` + `NavigationLink` instead (see below). Keeping
    /// the two mechanisms distinct is deliberate: cross-context entry lands fresh;
    /// in-detail links stack. Don't route link-following through this field.
    var pendingNodeNavigationID: String? = nil

    /// live-29 (B2) — a citation tapped OUTSIDE the Librarian panel (the Chat view) opens its entry exactly as a Librarian
    /// citation does (`LibrarianSurface.openNode`): ContentView drops a full panel to half, then hands the id to
    /// `pendingNodeNavigationID`, so the surface underneath pushes the normal Detail View and Back returns to that surface.
    var citedEntryToOpen: String? = nil

    /// Monotonic "pop the current surface's detail stack back to root" request.
    /// Sole producer: a Librarian search-result ROW tap (`focusNode`) — it flies
    /// the camera / scrolls to the node on the underlying surface, but that focus
    /// lands UNDER a pushed detail view (invisible navigation) unless the detail
    /// is dismissed first. Each NavigationStack-owning surface observes this and
    /// clears its `navigationPath`. Monotonic so a repeat still fires.
    /// Sweep 2c · 1.3 speed — sent through `commands` (`.onDismissDetailRequest`), not an observed counter.
    func requestDismissDetail() { commands.send(.dismissDetail) }

    /// #3 (search-navigates-by-view) — the ONE shared "focus a node in the
    /// user's CURRENT view" request. Whichever canvas view is mounted moves its
    /// viewport to the node — Map flies the camera to the orb, List/Card/Grid/
    /// CoverFlow scroll to the row/card/tile. Consumers are per-view (a list
    /// scrolls, a camera flies) but the REQUEST is single, so a new view mode
    /// wires itself in by handling this one value. Two producers today: a
    /// search-result row tap (focus-in-place) and capture-return (Done → focus
    /// the new node). Was `pendingGridScrollNodeID` (Grid-only), then a bare
    /// `pendingFocusNodeID: String?` set-and-consumed via `.onChange`.
    ///
    /// It is now a MONOTONIC request `{nodeID, token}` — NOT a self-clearing
    /// flag — because the flag had two silent-miss failure modes (and the
    /// FAILING view moved on unchanged code, which is what made it look like a
    /// mount race):
    ///   1. A view that MOUNTS with the flag already set never sees an
    ///      `.onChange` (no value change while mounted) → miss. This is exactly
    ///      capture-return (the producer sets the flag, THEN the origin view
    ///      re-appears) and the CoverFlow regression: CoverFlow never had a
    ///      consumer, so it left the shared flag dirty for the NEXT view.
    ///   2. Re-focusing the SAME node isn't a value change → `.onChange`
    ///      doesn't fire → miss.
    /// The `token` advances on every request even when the nodeID repeats, so
    /// consumers key on the token (fixes #2) AND re-check on `.onAppear` (fixes
    /// #1). Consumers dedupe by the token themselves (`onFocusRequest`), so an
    /// un-wired or not-yet-mounted surface can't leave anything dirty for the
    /// next one. Companion's "multiple mounted observers racing" hypothesis was
    /// disproven — the observers live in an EXCLUSIVE `switch` (CanvasChrome),
    /// only one is ever mounted; the real root was dirty-flag + `.onChange`
    /// semantics.
    struct FocusRequest: Equatable {
        let nodeID: String
        /// Monotonic — advances on every `requestFocus`, so a repeat request
        /// for the same node is still observably a change.
        let token: Int
    }

    /// The current focus request, or nil if none has been made this session.
    /// Read-only to the outside; produce requests via `requestFocus(_:)`.
    private(set) var focusRequest: FocusRequest? = nil

    @ObservationIgnored private var focusRequestCounter = 0

    /// The node currently wearing the focus HIGHLIGHT (the persistent glow /
    /// ring). Set by `requestFocus`, it PERSISTS — unlike the one-shot scroll
    /// request — until the user's next touch clears it (a window-level touch
    /// observer in `CanvasChrome` calls `clearFocusHighlight`) or the next focus
    /// replaces it. Observed (read from each surface's highlight), so
    /// setting/clearing it fades the glow in/out declaratively. Persisting also
    /// means a node scrolled off and back re-shows its glow correctly — it IS
    /// still the focused node — with no per-cell token bookkeeping.
    var focusedHighlightNodeID: String? = nil

    /// Ask the CURRENT canvas view to move its viewport to `nodeID` in place
    /// (no view-mode switch, no Detail push) AND light the persistent focus
    /// highlight on it. Monotonic scroll request: a repeat for the same node
    /// still fires because the token advances.
    func requestFocus(_ nodeID: String) {
        focusRequestCounter += 1
        focusRequest = FocusRequest(nodeID: nodeID, token: focusRequestCounter)
        focusedHighlightNodeID = nodeID
    }

    /// Clear the persistent focus highlight (the user touched something). A
    /// no-op when nothing is highlighted, so the window-level touch observer
    /// that calls this on every touch stays cheap.
    func clearFocusHighlight() {
        if focusedHighlightNodeID != nil { focusedHighlightNodeID = nil }
    }

    /// Librarian session state — the morphing query / synthesis surface.
    /// Travels across canvas, list, and (future) detail-view mounts so an
    /// in-flight session survives navigation between surfaces. Single
    /// source of truth for sheet presentation today and for surface mode,
    /// scope chip selection, and conversation history as those land in
    /// subsequent commits.
    @ObservationIgnored let librarian = LibrarianState()

    /// Passage-free FM chat instrument. Lives in parallel to `librarian`
    /// so multi-turn history threads across navigation without losing
    /// state — the Dashboard chat surface is its only consumer today.
    @ObservationIgnored let chat = ChatSession()

    /// On-disk chat persistence. Lazily loads from iCloud Drive
    /// (`<root>/chats.json`) on first ChatView appearance; receives
    /// flushes from `ChatSession` at turn boundaries / reset / scene
    /// background so conversations survive a relaunch.
    @ObservationIgnored let chatStore = ChatStore()

    /// Presentation flag for the shared `ChatsListView` sheet. ONE flag
    /// drives both entry points (Dashboard header bubble + Librarian
    /// "Chats" tile) so the surface they open is bit-identical — the
    /// Librarian-has-no-NavigationStack problem is sidestepped because
    /// the sheet owns its own stack.
    var showChatsList: Bool = false

    /// ws-chat-lane — deep-link target for the chats sheet. Set alongside
    /// `showChatsList = true` and `ChatsListView` loads that chat and pushes
    /// straight into it (a node's pinned-chat row taps here), then clears this.
    /// nil = open the list itself.
    var pendingChatToOpen: UUID? = nil

    /// E fix-up G5 — on the Mac the chats live in the Librarian panel: `showChatsList` (every entry point keeps
    /// setting it) becomes a request for the panel to show its history, or a chat (`pendingChatToOpen`). Monotonic, so
    /// a repeat still fires.
    enum MacPanelRoute: Equatable { case history, chat(UUID) }
    struct MacPanelRequest: Equatable { let route: MacPanelRoute; let serial: Int }
    var macPanelRequest: MacPanelRequest?
    /// The last request the panel acted on (a panel that mounts later acts on a newer one only).
    var macPanelHandledSerial = 0
    func requestMacPanel(_ route: MacPanelRoute) {
        macPanelRequest = MacPanelRequest(route: route, serial: (macPanelRequest?.serial ?? 0) + 1)
    }

    // MARK: - Mac batch C1 — menu bar / keyboard commands

    /// One send per menu choice or key command; the views that own the action answer it (`.onAppCommand`, see
    /// `AppCommands`). Sweep 2c · 1.3 speed: through `AppCommandBus`, called directly — no observed request value, so a
    /// command invalidates no view body by itself.
    @ObservationIgnored let commands = AppCommandBus()
    func perform(_ command: AppCommand) { commands.send(.command(command)) }
    /// Published by the mounted NavigationStack (`NavigationHistory`) for Go › Back / Forward.
    var canGoBack = false
    var canGoForward = false
    /// Mac batch C5 — a right-click menu's choice on an entry (`EntryContextMenu`, the Map's orb menu), answered at the
    /// root (`.onEntryActionRequest`), through `commands` like a menu command.
    func requestEntryAction(_ action: EntryAction, _ nodeID: String) { commands.send(.entryAction(action, nodeID: nodeID)) }
    /// The entry the root's Export sheet / Delete confirmation is for.
    var exportEntryID: String? = nil
    var deleteEntryID: String? = nil

    /// The Map is mounted (Mac batch C2: View › Zoom In / Out / to Fit).
    var mapShowing = false
    /// E fix-up 3 (H5) — the Map's preview card is open (View › Close Preview, Esc).
    var mapCardOpen = false
    /// The entry whose detail is on screen (the top of the stack), for File › Export Entry….
    var openEntryID: String? = nil
    /// File › New Collection and the Settings item present these sheets at the root.
    var showNewCollection = false
    var showSettings = false

    init() {
        AppRouter.shared = self
        // Brief CE — consume a deep link that arrived before this router existed (cold launch from the
        // Control). Set BEFORE the view tree first reads `entryMode`, so the app opens straight into
        // Quick Capture instead of flashing Recents.
        if AppRouter.pendingQuikCapture {
            entryMode = .quikCapture
            AppRouter.pendingQuikCapture = false
            LaunchHandoff.shared.captureOpened()   // (`didSet` doesn't run inside `init`)
        }
        // Wire the persistence seam once. ChatSession holds the store
        // weakly so the router stays the sole owner.
        chat.store = chatStore
    }
}

/// Stacking navigation value for FOLLOWING a link from WITHIN a detail view —
/// a backlink row or a suggestion-preview tap. A `NavigationLink(value:)`
/// carrying this appends to the enclosing surface's `NavigationStack`, so BACK
/// returns to the originating detail (the difference between following a link
/// and being teleported). Every surface registers
/// `.navigationDestination(for: NodeDetailRoute.self)`. `entryID`, when non-nil,
/// drives `NodeDetailView`'s scroll-to-entry on arrival.
///
/// Distinct from `pendingNodeNavigationID` (cross-context ENTRY, lands at a fresh
/// depth-1) — see that field's note. One mechanism per intent, by design.
struct NodeDetailRoute: Hashable {
    let nodeID: String
    let entryID: String?
}

