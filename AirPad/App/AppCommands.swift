import SwiftUI

/// Mac batch C1 — the menu bar on the Mac, and the same key commands on an iPad with a hardware keyboard (the ⌘-hold
/// overlay and the iPad menu bar list them). Each item asks the router (`AppRouter.perform`); the view that owns the
/// action answers (`commandRequest`): ContentView (entries, collections, views, Today, Settings, the Librarian),
/// LibrarianSurface (Find), the open entry (Export), the mounted NavigationStack (Back / Forward).
/// ⌃⌘S (Toggle Sidebar) is reserved for batch D. Text formatting keys belong to the editor (C3).
enum AppCommand: String, CaseIterable, Sendable {
    case newEntry, newCollection, closeWindow, export
    case find
    case viewMap, viewList, viewCards, librarian
    case zoomIn, zoomOut, zoomFit, editMap
    case closePreview   // E fix-up 3 (H5) — Esc closes the Map's preview card
    case toggleSidebar
    case back, forward, today
    case settings
    // D fix-up F4 — the phone's ✓ ≡ pill and ≡ drawer, in the Mac's View menu.
    case selectEntries, sortEdited, sortOldest, sortTitle, filter, analyze, togglePrivate, quarantine
}

struct AppCommands: Commands {
    let router: AppRouter
    @AppStorage(MacLibrarianHome.hideTryKey) private var hideLibrarianTry = false
    @AppStorage(MacLibrarianHome.hideRecentKey) private var hideLibrarianRecent = false
    let store: CorpusStore
    #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
    @AppStorage(PerfRecorder.onKey) private var perfRecorderOn = false
    @AppStorage(LibrarianRecorder.onKey) private var librarianRecorderOn = false
    #endif

    var body: some Commands {
        // App menu: Settings… opens the existing Settings.
        CommandGroup(replacing: .appSettings) {
            item("Settings…", .settings, "settings").keyboardShortcut(",")
        }
        // File
        CommandGroup(replacing: .newItem) {
            item("New Entry", .newEntry, "file.newEntry").keyboardShortcut("n")
                .disabled(!canCreate)
            item("New Collection", .newCollection, "file.newCollection").keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(router.entryMode == .quikCapture)
        }
        #if targetEnvironment(macCatalyst)
        CommandGroup(replacing: .saveItem) {
            item("Close Window", .closeWindow, "file.closeWindow").keyboardShortcut("w")
        }
        #endif
        CommandGroup(replacing: .importExport) {
            item("Export Entry…", .export, "file.export").keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(router.openEntryID == nil || !store.isInDetailView)
        }
        CommandGroup(replacing: .printItem) {}   // nothing in AirPad prints
        // Edit: Find opens the library search.
        CommandGroup(after: .pasteboard) {
            Divider()
            item("Find", .find, "edit.find").keyboardShortcut("f")
                .disabled(router.isCapturing || router.entryMode == .quikCapture)
        }
        // View: the three library views and the Librarian (⌃⌘S is kept free for batch D's sidebar).
        CommandGroup(after: .sidebar) {
            item("Map", .viewMap, "view.map").keyboardShortcut("1")
            item("List", .viewList, "view.list").keyboardShortcut("2")
            item("Cards", .viewCards, "view.cards").keyboardShortcut("3")
            Divider()
            item("Librarian", .librarian, "view.librarian").keyboardShortcut("l")
                .disabled(router.isCapturing || router.entryMode == .quikCapture)
            #if targetEnvironment(macCatalyst)
            // E fix-up G6 — the Librarian home's sections, hideable there (its "Hide"), shown again here.
            Toggle("Librarian Suggestions", isOn: Binding(get: { !hideLibrarianTry }, set: { hideLibrarianTry = !$0 }))
            Toggle("Librarian Recent Chats", isOn: Binding(get: { !hideLibrarianRecent }, set: { hideLibrarianRecent = !$0 }))
            #endif
        }
        // View: the Map's zoom (C2); on the Mac also the cards' size (D fix-up F3). Zoom to Fit ⌘0 (T ruled R1, fix-up X10: swapped with Go › Today, now ⌘9).
        CommandGroup(after: .sidebar) {
            Divider()
            item("Zoom In", .zoomIn, "view.zoomIn").keyboardShortcut("+")
                .disabled(!mapShowing && !cardsShowing)
            item("Zoom Out", .zoomOut, "view.zoomOut").keyboardShortcut("-")
                .disabled(!mapShowing && !cardsShowing)
            item("Zoom to Fit", .zoomFit, "view.zoomFit").keyboardShortcut("0")
                .disabled(!mapShowing && !cardsShowing)
            #if targetEnvironment(macCatalyst)
            // E fix-up 3 (H5) — Esc closes the Map's preview card (the menu is the Mac's way to a key for an inline view).
            item("Close Preview", .closePreview, "view.closePreview").keyboardShortcut(.escape, modifiers: [])
                .disabled(!router.mapCardOpen)
            #endif
            #if targetEnvironment(macCatalyst)
            // Mac D0.7 (T N4) — Edit Map… lives in the View menu once the toolbar replaces the floating view button.
            item("Edit Map…", .editMap, "view.editMap")
                .disabled(!mapShowing)
            // D fix-up F4 — what the phone's floating ✓ ≡ pill and ≡ drawer held (Appearance: Settings › Appearance).
            Divider()
            // Sweep 2c · 1.4 — also on Recents (it has a selection now); handled by `MacSelectionLifecycle`.
            item("Select Entries", .selectEntries, "view.select")
                .disabled(!MacSelection.placeSelectable(router) || store.isInDetailView)
            Menu("Sort List By") {
                item("Last Edited", .sortEdited, "view.sortEdited")
                item("Oldest First", .sortOldest, "view.sortOldest")
                item("Title", .sortTitle, "view.sortTitle")
            }
            .disabled(!listShowing)
            item("Filter…", .filter, "view.filter")
                .disabled(macViewScope(router, store) == nil || store.isInDetailView)
            Divider()
            item("Analyze Library", .analyze, "view.analyze")
            item(PrivateEntries.shared.revealed ? "Hide Private Entries" : "Show Private Entries", .togglePrivate, "view.private")
                .disabled(!PrivateEntries.shared.available)
            if (store.quarantineStore?.entries.count ?? 0) > 0 {
                item("Review Quarantine…", .quarantine, "view.quarantine")
            }
            #endif
            #if targetEnvironment(macCatalyst) && (DEBUG || DEVSWITCHES)
            // Mac perf audit (P6) — the recorder's shortcut, only while it's switched on (Settings › About › Mac feel).
            if perfRecorderOn {
                Divider()
                Button("Save Performance Recording") { PerfRecorder.shared.save(reason: "shortcut") }
                    .keyboardShortcut("p", modifiers: [.control, .option, .command])
            }
            // Sweep 2a — the Librarian recorder's shortcut, only while it's switched on (Settings › About).
            if librarianRecorderOn {
                if !perfRecorderOn { Divider() }
                Button("Save Librarian Recording") { LibrarianRecorder.shared.save(reason: "shortcut") }
                    .keyboardShortcut("l", modifiers: [.control, .option, .command])
            }
            #endif
        }
        // Go
        CommandMenu("Go") {
            item("Back", .back, "go.back").keyboardShortcut("[")
                .disabled(!router.canGoBack)
            item("Forward", .forward, "go.forward").keyboardShortcut("]")
                .disabled(!router.canGoForward)
            Divider()
            item("Today", .today, "go.today").keyboardShortcut("9")
        }
        // Format: the note editor's commands (C3), acting on the editor being typed in.
        CommandMenu("Format") {
            let e = ActiveRichTextEditor.shared.state
            Group {
                editorItem("Bold", "format.bold") { $0.toggleBold() }.keyboardShortcut("b")
                editorItem("Italic", "format.italic") { $0.toggleItalic() }.keyboardShortcut("i")
                editorItem("Underline", "format.underline") { $0.toggleUnderline() }.keyboardShortcut("u")
                editorItem("Strikethrough", "format.strikethrough") { $0.toggleStrikethrough() }.keyboardShortcut("x", modifiers: [.command, .shift])
                Divider()
                editorItem("Title", "format.title") { $0.applyHeading(.title) }.keyboardShortcut("1", modifiers: [.command, .option])
                editorItem("Heading", "format.heading") { $0.applyHeading(.heading) }.keyboardShortcut("2", modifiers: [.command, .option])
                editorItem("Subheading", "format.subheading") { $0.applyHeading(.subheading) }.keyboardShortcut("3", modifiers: [.command, .option])
                editorItem("Body", "format.body") { $0.applyHeading(nil) }.keyboardShortcut("0", modifiers: [.command, .option])
            }
            .disabled(e == nil)
            Group {
                Divider()
                editorItem("Bulleted List", "format.bullets") { $0.toggleBulletList() }.keyboardShortcut("8", modifiers: [.command, .shift])
                editorItem("Numbered List", "format.numbers") { $0.toggleNumberedList() }.keyboardShortcut("7", modifiers: [.command, .shift])
                editorItem("Checklist", "format.checklist") { $0.toggleChecklist() }.keyboardShortcut("l", modifiers: [.command, .shift])
                editorItem("Toggle Checkbox", "format.checkbox") { $0.toggleCheckboxAtCaret() }.keyboardShortcut(.return, modifiers: .command)
                editorItem("Indent (Tab)", "format.indent") { $0.indent() }
                editorItem("Outdent (⇧Tab)", "format.outdent") { $0.outdent() }
                Divider()
                editorItem("Add Link…", "format.link") { $0.insertLink() }.keyboardShortcut("k")
                editorItem("Insert Table", "format.table") { $0.insertTable() }.keyboardShortcut("t", modifiers: [.command, .option])
            }
            .disabled(e == nil)
        }
        // Help: AirPad has no help book; the system's "AirPad Help" item did nothing.
        CommandGroup(replacing: .help) {}
    }

    private var mapShowing: Bool { router.mapShowing && !store.isInDetailView }
    /// D fix-up F4 — the List is the view on screen (Sort List By).
    private var listShowing: Bool {
        #if targetEnvironment(macCatalyst)
        guard !store.isInDetailView, let scope = macViewScope(router, store) else { return false }
        return store.filterState(for: scope).viewMode == .list
        #else
        return false
        #endif
    }
    /// Mac D fix-up F3 — ⌘+ / ⌘− / ⌘0 size the cards while Cards is showing.
    private var cardsShowing: Bool {
        #if targetEnvironment(macCatalyst)
        guard !store.isInDetailView, let scope = macViewScope(router, store) else { return false }
        return store.filterState(for: scope).viewMode == .grid
        #else
        return false
        #endif
    }
    private var canCreate: Bool { router.entryMode != .quikCapture && !router.isCapturing }

    private func editorItem(_ title: String, _ id: String, _ run: @escaping (RichTextEditorState) -> Void) -> some View {
        Button(title) { if let s = ActiveRichTextEditor.shared.state { run(s) } }
            .accessibilityIdentifier("menu.\(id)")
    }

    private func item(_ title: String, _ command: AppCommand, _ id: String) -> some View {
        Button(title) { router.perform(command) }
            .accessibilityIdentifier("menu.\(id)")
    }
}

/// Mac batch C1 — Go › Back / Forward for a surface's NavigationStack. Forward works like a browser's: it re-opens what
/// Back (or the on-screen back button) just closed, until something new is opened. Applied to every NavigationStack
/// owner; only one is mounted at a time, and the mounted one publishes `canGoBack` / `canGoForward` for the menu.
struct NavigationHistory: ViewModifier {
    @Binding var path: NavigationPath
    @Environment(AppRouter.self) private var router
    @State private var forward: [NavigationPath] = []
    @State private var restoring = false

    func body(content: Content) -> some View {
        content
            .onChange(of: path) { old, new in
                if new.count < old.count { forward.append(old) }
                else if !restoring { forward.removeAll() }
                restoring = false
                publish()
            }
            .onChange(of: router.commandRequest) { _, request in
                switch request?.command {
                case .back?:
                    if !path.isEmpty { macNavigate { path.removeLast() } }
                case .forward?:
                    if let next = forward.popLast() { restoring = true; path = next }
                default: break
                }
            }
            .onAppear { publish() }
    }

    private func publish() {
        router.canGoBack = !path.isEmpty
        router.canGoForward = !forward.isEmpty
    }
}

extension View {
    /// Mac batch C1 — Go › Back / Forward for this NavigationStack's path.
    func navigationHistory(_ path: Binding<NavigationPath>) -> some View { modifier(NavigationHistory(path: path)) }
}

/// E fix-up 5 (L1) — a NavigationStack change on the Mac; the bench's `noanim` A/B, or the Mac's instant entry
/// open / close (E fix-up 6 M7), makes it without the slide.
let macInstantNavigationKey = "mac.nav.instant"

/// E fix-up 6 (M7) — Companion's Mac defaults, pending T's feel: entries open and close INSTANTLY (no slide) and the
/// orb → card morph uses the Mac timing. Today's behaviour (the slide, the iPhone timing) stays one switch away in
/// Settings › About › Mac feel (testing), shown after 5 taps on the version, in builds with DEVSWITCHES (Xcode runs,
/// TestFlight). An App Store archive has neither the switches nor the reads: the defaults, fixed.
enum MacFeelSwitches {
    /// M8 — the Librarian panel's Search fade (T tunes by eye).
    static let searchFadeStrengthKey = "mac.searchFade.strength"
    static let searchFadeHeightKey = "mac.searchFade.height"
    static let searchFadeStrengthDefault = 0.49   // T's value (fix-up 6 check, 2026-11-18)
    static let searchFadeHeightDefault = 250.0   // T's value
    static let shownKey = "mac.feelSwitches.shown"
    /// Sweep 1 · N8 [T] — the entry's hero on the Mac anchors LEFT and fades into the ground on the right (`MacLeftHero`).
    /// Fractions of the banner's width: opaque to `fadeStart`, clear by `fadeStart + fadeLength`, the visual box at most
    /// `maxWidth` wide (an image keeps its own aspect ratio inside it). T tunes with his own entries; his values become
    /// the defaults. `heroFull` = today's full-width hero.
    static let heroFullKey = "mac.hero.full"
    static let heroFadeStartKey = "mac.hero.fadeStart"
    static let heroFadeLengthKey = "mac.hero.fadeLength"
    static let heroMaxWidthKey = "mac.hero.maxWidth"
    static let heroFadeStartDefault = 0.60
    static let heroFadeLengthDefault = 0.25
    static let heroMaxWidthDefault = 0.85
    /// Proof pass 2 (0/4): the gradient's own composition leaves its left ~20–25 % plain, so a gradient-only hero is drawn
    /// this much wider and moved left by it (its colour then starts at the edge). A fraction of the banner's width.
    static let heroGradientShiftKey = "mac.hero.gradientShift"
    static let heroGradientShiftDefault = 0.25
    static var entryInstant: Bool {
        #if DEBUG || DEVSWITCHES
        return UserDefaults.standard.object(forKey: macInstantNavigationKey) as? Bool ?? true
        #else
        return true
        #endif
    }
}

extension View {
    /// E fix-up 6 (M7) — every open / close in this stack (a row, a card, an orb, Recents, ‹, ⌘[) without the slide
    /// on the Mac, unless T switched the slide back on.
    func macInstantNavigation(_ depth: Int) -> some View {
        transaction(value: depth) { t in
            if RunningOnMac.isMac && MacFeelSwitches.entryInstant { t.disablesAnimations = true }
        }
    }
}

@MainActor func macNavigate(_ change: () -> Void) {
    if perfAB("noanim") || (RunningOnMac.isMac && MacFeelSwitches.entryInstant) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t, change)
    } else {
        change()
    }
}

/// E fix-up 5 (L1) — the root of a NavigationStack, re-evaluated when `key` or what its own body reads changes (the
/// store, its environment), not each time the stack's path does: a push or pop re-ran the whole List / Cards body
/// (re-filtering and re-sorting every entry, comparing every row's entry) before the first frame of the change.
struct PathIsolated<Content: View>: View, Equatable {
    let key: [AnyHashable]
    @ViewBuilder let content: () -> Content
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    var body: some View { content() }
}
