import SwiftUI
import PhotosUI

/// Stage 3.1a commit (b) — body slot for `.text` entries. Renders inside an
/// `EntryCard`, so the card supplies title row, chrome, and timestamps;
/// this view is responsible only for the editable text surface itself.
///
/// The note is a **raised rounded panel**: same warm tone as the detail
/// surface (`NoteTypography.background` — clean white in light, warm near-black
/// in dark), lifted off that matched ground by light rather than colour — a
/// soft drop shadow plus a top-edge rim light. It sits in the normal inset
/// column (no full-bleed hack). `.text` entries only.
///
/// Inline-append: when a fresh empty entry is created via the in-node "+"
/// → Text menu, `CorpusStore.appendEmptyTextItem` flags its ID on
/// `pendingAutoFocusItemID`. We consume that flag on first appearance and
/// pass `autoFocusOnAppear: true` to the editor so it raises the keyboard
/// directly — no sheet, no extra tap.
struct TextEntryBody: View {

    let item: NodeItem
    let nodeID: String

    // ws-entry-containers — the note ALWAYS renders as the in-container heading
    // row (row 1 = the derived/edited title, the editor folds beneath it), driven
    // by `isExpanded`. Rendered exclusively by `EntryCard`.
    var isExpanded: Bool = true
    var onToggleExpansion: () -> Void = {}
    var reorderActive: Bool = false
    var headingFont: Font? = nil
    /// ws-entry-containers — the shared entry-level options (promote / rename /
    /// duplicate / copy / backlink / delete), EntryCard-owned. Combined below Read
    /// Aloud into the note's "..." menu (`noteGripMenu`). Nil → Read Aloud only.
    var optionsMenu: AnyView? = nil
    /// ws-entry-containers (4b) — the reorder grip drag handle (EntryCard's
    /// `dragRecognizer`), forwarded to the collapsed row's grip. Nil → no grip.
    var gripDragHandle: AnyView? = nil

    @Environment(CorpusStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase   // sweep 2c · 2.12 (widget fix-up 1's hook)
    @State private var editingText = ""
    /// Sweep 2c · 2.12 — the text the last leave-save wrote (not the same text twice across .inactive / .background).
    @State private var lastLeaveSave: String? = nil
    @State private var didConsumeAutoFocus = false

    // Brief AZ4 — the app-wide "Default font" (shared with the Settings Appearance
    // submenu). New entries + entries with no per-entry override follow it; a @AppStorage
    // read re-evaluates `body` (and re-faces the editor) live when it changes.
    @AppStorage(EntryBodyFont.defaultStorageKey) private var defaultBodyFontRaw = EntryBodyFont.fallback.rawValue
    /// Photos-picker selection for inserting an inline image into the note.
    @State private var pickerItem: PhotosPickerItem? = nil
    /// Present the picker from a Button so we can capture the caret BEFORE it opens.
    @State private var showPhotoPicker = false
    /// Bridge to ask the editor to insert an image at a remembered caret.
    @State private var imageInsertion = InlineImageInsertion()

    private var shouldAutoFocus: Bool {
        !didConsumeAutoFocus && store.pendingAutoFocusItemID == item.id
    }

    // MARK: - Brief AZ3/AZ4 — body font + first-paragraph-Body override
    //
    // Read fresh from the store (not the passed-in `item`) so the editor re-faces / the
    // title flips the instant `setEntryBodyFont` / `setFirstParaExplicitBody` persists,
    // regardless of how the parent forwards `item`. Both are cheap `.first(where:)` reads.

    /// The entry's node as currently held in the store (source of truth for the overrides).
    private var storeNode: Node? { store.nodes.first(where: { $0.id == nodeID }) }

    /// The global "Default font" (falls back to Source Serif 4 for an unset/garbage key).
    private var defaultBodyFont: EntryBodyFont { EntryBodyFont(rawValue: defaultBodyFontRaw) ?? .fallback }

    /// The EFFECTIVE body face for this entry: its per-entry override, else the default.
    private var effectiveBodyFont: EntryBodyFont { storeNode?.perEntryBodyFont ?? defaultBodyFont }

    var body: some View {
        let _ = Perf.body(Self.self)   // perf recorder (P6): counts this rebuild
        container
        // editingText tracks item.content whether or not the editor is in the tree
        // (collapsed drops the editor, but the derived heading still reads
        // editingText), so these live on the OUTER view.
        .onChange(of: item.content) { old, new in
            // Sync the editor when the entry's content changes from OUTSIDE the
            // editor — e.g. PastePad routing pasted text into this (previously
            // empty) entry. Guarded so it only applies when the user hasn't
            // diverged locally (editingText still matches the old stored value),
            // so it never clobbers active typing.
            // (Mac B1: also when the editor shows the display-trimmed old text, so another device's edit lands.)
            // (Sweep 2c · 6 fix SF1: also when it shows exactly the text a flush just saved — a merge into this note
            // right after the flush can arrive in the same update, with `old` from before the flush.)
            if editingText == (old ?? "") || editingText == Self.trimmingLeadingBlankLines(old ?? "")
                || store.editorTextWasFlushed(itemID: item.id, editingText) {
                editingText = new ?? ""
            }
        }
        // Capture-mode live signal + substrate mirror — hoisted off the editor so
        // it fires in spine mode whether the note is expanded or collapsed.
        .onChange(of: editingText) { oldValue, newValue in
            let added = newValue.utf16.count - oldValue.utf16.count
            #if DEBUG
            PasteProbe.shared.notePaste(added: added)
            #endif
            // F2 — the editor shows the stored text display-trimmed: that isn't an edit (no draft, no commit).
            let stored = item.content ?? ""
            let unchanged = newValue == stored || newValue == Self.trimmingLeadingBlankLines(stored)
            store.mirrorPendingItemEdit(itemID: item.id, text: newValue, nodeID: unchanged ? nil : nodeID)
            // Brief CD fix — gate on the ROBUST composing signal, not `router.isCapturing` (which the
            // detail-exit handler clears during the "+"→push, so on device typing/pasting never committed
            // live). `isComposing` is set at createCaptureNode + cleared at Done → survives navigation.
            guard store.isComposing(nodeID: nodeID) else {
                // Batch B fix-up F2 — a re-opened entry's note also reaches the library on a typing pause (whole
                // edits to the other device, not only at end-of-editing); no eager enrichment pass for it.
                if !unchanged {
                    store.scheduleCaptureLiveCommit(itemID: item.id, nodeID: nodeID, text: newValue, enrich: false)
                }
                return
            }
            router.captureDraftHasText = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Commit the live note text on a typing pause (`CorpusStore.typingPause`; typing OR paste — both fire editingText via
            // textViewDidChange) so a ghost suggestion appears WHILE you compose, not only after Done.
            // live-11 (2) — a paste is a piece landing: commit (and name) now, not after the pause.
            store.scheduleCaptureLiveCommit(itemID: item.id, nodeID: nodeID, text: newValue,
                                            pieceLanded: added > CorpusStore.pieceLandingChars)
        }
        // Sweep 2c · 2.12 (ported from ws-1.0-widget fix-up 1, `NoteLeaveSave`'s name and shape) — typed text is saved
        // when AirPad leaves the foreground (`.inactive`: the app switcher, Home, a call; `.background` again as a
        // backstop), WITHOUT ending the edit: nothing resigns first responder, so the caret, the keyboard and undo are as
        // they were on return. On the Mac also when the window loses focus or closes (Catalyst's scene phase need not
        // change then). iOS can end AirPad in the background without another word; ws-mac's local draft (F2) already
        // brought the words back at the next launch, but only then — now they reach the library on leaving.
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { lastLeaveSave = nil; return }   // back in front: a new leave saves anew
            saveOnLeavingForeground()
        }
        #if targetEnvironment(macCatalyst)
        .onReceive(NotificationCenter.default.publisher(for: MacLeaveFront.leaving)) { _ in saveOnLeavingForeground() }
        .onReceive(NotificationCenter.default.publisher(for: MacLeaveFront.back)) { _ in lastLeaveSave = nil }
        #endif
        .onAppear {
            // DISPLAY-TRIM leading blank lines so the first non-empty line (the
            // styled title) sits at line 1 and the chevron/grip overlays align to it.
            editingText = Self.trimmingLeadingBlankLines(item.content ?? "")
            if shouldAutoFocus {
                didConsumeAutoFocus = true
                store.pendingAutoFocusItemID = nil
            }
        }
    }

    /// Sweep 2c · 2.12 — the save when AirPad leaves the foreground / the Mac window loses focus (see the hooks above).
    /// The same store call `onEndEditing` makes; enrichment only while composing (as the typing pause), so a window
    /// switch on the Mac never starts a model pass on a re-opened entry.
    private func saveOnLeavingForeground() {
        guard !NoteLeaveSave.offForControl else { return }
        let text = editingText
        guard NoteLeaveSave.needsSave(editing: text, stored: item.content, lastSaved: lastLeaveSave,
                                      displayed: Self.trimmingLeadingBlankLines) else {
            MacProofLog.note("2.12", "leave: note \(item.id.prefix(8)) has nothing new")
            return
        }
        lastLeaveSave = text
        store.mirrorPendingItemEdit(itemID: item.id, text: text, nodeID: nodeID)   // the draft holds exactly this text
        let store = store, itemID = item.id, nodeID = nodeID
        let enrich = store.isComposing(nodeID: nodeID)
        MacProofLog.note("2.12", "leave-save note \(itemID.prefix(8)) chars \(text.count)")
        NoteLeaveSave.run {
            await store.updateTextItem(itemID: itemID, newContent: text, nodeID: nodeID, enrich: enrich)
        }
    }

    /// R2 — drop leading whitespace-only lines (keeps the rest verbatim).
    private static func trimmingLeadingBlankLines(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        return lines.joined(separator: "\n")
    }

    /// The in-container heading row. Row 1 = the note's first non-empty line: the
    /// LIVE editor's first paragraph when expanded (title styled in place), the
    /// derived plain-text render when collapsed. The derived text appears exactly
    /// once. Body indents to the shared text margin. Collapsed = the same container
    /// at row height (the editor drops out).
    private var container: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                // Model C — the editor renders the FULL content; paragraph 1 IS the
                // title, styled in-editor (firstParagraphAsTitle). The derived text
                // exists exactly once — it IS line 1 (A4 by construction). Chevron +
                // grip float over line 1 (chevron in the gutter, grip trailing);
                // tapping line 1 edits the title (tap-to-rename free).
                // Mac fix-up X8 (T ruled 2026-11-12) — note text is REGULAR body weight by default, paragraph 1 too: the
                // auto-title (bold, title size, display only) is off in the editor. The COLLAPSED row still shows the first
                // line bold (EntrySpineRow). Nothing is stored either way, so existing notes simply render at body weight;
                // text bolded on purpose (`**…**`) stays bold.
                editorCore(text: $editingText, firstParagraphAsTitle: false)
                    .padding(.leading, EntrySpineRow<EmptyView>.textMargin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) { chevronOverlay }
                    // Expanded: "..." ONLY (no grip — reorder is a collapsed-row
                    // gesture), positioned at the SAME x it holds when collapsed.
                    .overlay(alignment: .topTrailing) { optionsOverlay }
            } else {
                // Collapsed — the static derived first-line row (plain-text A3),
                // same style/geometry as line 1 so the row reads invariant.
                EntrySpineRow(
                    name: split(editingText).heading,
                    isPlaceholder: split(editingText).placeholder,
                    isExpanded: false,
                    reorderActive: reorderActive,
                    nameFont: headingFont ?? .body,
                    onToggle: onToggleExpansion,
                    trailing: { EmptyView() },
                    optionsMenu: noteGripMenu,
                    gripDragHandle: gripDragHandle
                )
            }
        }
        .entrySpineContainer()
    }

    /// The note's grip options menu — Read Aloud (the note-specific action, which
    /// needs the LIVE `editingText`, so it stays here rather than in EntryCard)
    /// followed by the shared entry-level options (`optionsMenu`, EntryCard-owned).
    private var noteGripMenu: AnyView {
        let tts = SpeechSynthesisService.shared
        let text = editingText
        let speaking = tts.activeToken == item.id && tts.isSpeaking && !tts.isPaused
        return AnyView(
            Group {
                Button {
                    tts.toggle(token: item.id, text: text)
                } label: {
                    Label(speaking ? "Pause reading" : "Read aloud",
                          systemImage: speaking ? "pause.fill" : "speaker.wave.2.fill")
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let optionsMenu {
                    Divider()
                    optionsMenu
                }
            }
        )
    }

    /// Expanded-state chevron — floats in the gutter, vertically centred on line 1
    /// (which sits at the editor top). Matches the collapsed row's chevron.
    private var chevronOverlay: some View {
        Button(action: onToggleExpansion) {
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(reorderActive ? 0.25 : 0.40))
                .rotationEffect(.degrees(90))   // expanded → down
                .frame(width: EntrySpineRow<EmptyView>.textMargin,
                       height: EntrySpineRow<EmptyView>.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reorderActive)
        #if targetEnvironment(macCatalyst)
        // Block 2 fixes (3.3) — an open note has no name row (its first line is the editor, where a press-and-drag moves
        // TEXT), so on the Mac its chevron lifts the note for a merge, as the name row does for the other kinds; a click
        // still folds it.
        .modifier(MacItemDragSource(disabled: reorderActive))
        #endif
    }

    /// Expanded-state "..." options button — TAP-ONLY menu (Read Aloud + entry
    /// options), tracking line 1 at the trailing edge. The `.trailing` padding =
    /// the reserved grip-slot width + the row gap (10), so it holds the SAME
    /// x-position as the collapsed row's "..." (which sits just left of the grip
    /// slot). No grip in the expanded state — reorder is a collapsed-row gesture.
    private var optionsOverlay: some View {
        Menu { noteGripMenu } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(reorderActive ? 0.2 : 0.55))
                .frame(width: EntrySpineRow<EmptyView>.optionsWidth,
                       height: EntrySpineRow<EmptyView>.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reorderActive)
        .padding(.trailing, EntrySpineRow<EmptyView>.gripSlotWidth + 10)
        .accessibilityIdentifier("entryOptions")
    }

    /// The editable text surface + its edit-time hooks (picker). The persistence
    /// closures read `editingText` (the full-content source of truth).
    private func editorCore(text: Binding<String>, firstParagraphAsTitle: Bool = false) -> some View {
        RichTextEditor(
            text: text,
            onEndEditing: {
                // ws-card-catalog Change B — capture the text synchronously here
                // so a Done/dismiss that tears the view down before this Task runs
                // still persists the right body (the @State may be gone by then).
                let text = editingText
                guard text != (item.content ?? "") else { return }
                Task {
                    await store.updateTextItem(
                        itemID: item.id,
                        newContent: text,
                        nodeID: nodeID
                    )
                }
            },
            onChecklistMutated: {
                // A checkbox tap updates the on-screen text but never defocuses
                // the field, so onEndEditing (the usual save) never fires. Persist
                // now so the tick survives an immediate app close / relaunch.
                let text = editingText
                guard text != (item.content ?? "") else { return }
                Task {
                    await store.updateTextItem(
                        itemID: item.id,
                        newContent: text,
                        nodeID: nodeID
                    )
                }
            },
            autoFocusOnAppear: shouldAutoFocus,
            holdEdits: store.catchingUp.contains(nodeID),   // Mac B1 — newest version still downloading
            documentStyle: true,
            // Brief AZ4 — the effective body face: this entry's override, else the global
            // "Default font". Changing either re-faces the editor live (updateUIView re-decode).
            documentFont: effectiveBodyFont.noteFontChoice,
            // Inline images: resolve a token's item id → image for rendering.
            resolveImage: { await store.inlineImage(forItemID: $0, nodeID: nodeID) },
            // photo-at-caret: the editor wires this so we can capture the caret + splice.
            inlineImageInsertion: imageInsertion,
            // Launcher bar `image` category → present the picker. The editor already
            // captured the caret at the tap (state.insertImage); this just presents.
            onInsertImageTapped: { showPhotoPicker = true },
            // SPIKE v3 Model C — style paragraph 1 as the entry title (spine only).
            firstParagraphAsTitle: firstParagraphAsTitle,
            reservesOptionsCorner: true,   // X8 — the "..." still floats over line 1
            // AZ3 — "Body" on the auto-titled paragraph 1 → persist the opt-out, which
            // flips `firstParagraphAsTitle` off for this item so it sticks as plain body.
            onExplicitBodyFirstParagraph: {
                Task { await store.setFirstParaExplicitBody(true, itemID: item.id, nodeID: nodeID) }
            },
            // AZ4 — the toolbar font chip: pick this entry's face, follow the default, or
            // set the shown face as the app-wide default.
            bodyFontMenu: EntryFontMenu(
                current: effectiveBodyFont,
                isOverride: storeNode?.perEntryBodyFont != nil,
                defaultFont: defaultBodyFont,
                select: { face in Task { await store.setEntryBodyFont(face, nodeID: nodeID) } },
                useDefault: { Task { await store.setEntryBodyFont(nil, nodeID: nodeID) } },
                setAsDefault: { face in
                    defaultBodyFontRaw = face.rawValue
                    // Setting a face as the global default also clears THIS entry's
                    // override so it follows the new default ("set it once, stop fighting it").
                    Task { await store.setEntryBodyFont(nil, nodeID: nodeID) }
                }
            ),
            // Mac batch C4 — an image dropped onto the note (Mac / iPad) becomes its inline image at the drop point.
            inlineImageFromData: { data in
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                guard (try? data.write(to: tmp)) != nil else { return nil }
                defer { try? FileManager.default.removeItem(at: tmp) }
                return await store.addInlineImageItem(nodeID: nodeID, sourceURL: tmp, fileExtension: "jpg")
            }
        )
        // Inline-image insertion lives on the launcher bar's `image` category
        // (ws-editor-chrome); the picker is presented from here, caret captured
        // at the bar tap.
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItem,
                      matching: .images, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await insertPickedImage(newItem) }
        }
    }

    // MARK: - A3 heading derivation + A4 body split

    /// A3 — plain-text RENDER of one markdown line: links → label, `**/*/_/#` and
    /// inline code stripped (decode applies them as attributes, not markers), HTML
    /// tags removed, the display bullet glyph + image attachments dropped,
    /// whitespace collapsed. A pure-markup / blank line renders empty.
    private func plainTextRender(_ line: String) -> String {
        var s = MarkdownCodec.decode(MarkdownPlain.block(line)).string   // live-29 (B4): "####", "> ", indented "###" too
        s = s.replacingOccurrences(of: "\u{FFFC}", with: "")           // image attachment glyph
        if s.hasPrefix("• ") { s = String(s.dropFirst(2)) }             // display bullet glyph
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)  // HTML tags
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
             .trimmingCharacters(in: .whitespaces)
        return s
    }

    /// A3/A4 — split the note into (heading, body). `heading` = the plain-text
    /// render of the first line that renders non-empty (blank + pure-markup lines
    /// skipped). `body` = everything AFTER that line. `prefix` = everything up to
    /// and INCLUDING it (preserved on reconstruction so no content is lost).
    /// Entirely empty / markup-only note → "Untitled" ghost, empty body.
    private func split(_ text: String) -> (heading: String, placeholder: Bool, prefix: String, body: String) {
        let lines = text.components(separatedBy: "\n")
        for i in lines.indices {
            let rendered = plainTextRender(lines[i])
            if rendered.isEmpty { continue }
            let prefix = lines[0...i].joined(separator: "\n")
            let body = i + 1 < lines.count ? lines[(i + 1)...].joined(separator: "\n") : ""
            return (rendered, false, prefix, body)
        }
        return ("Untitled", true, text, "")
    }


    /// Persist the picked image as an `.imageVideo` item, then insert its token at
    /// the caret remembered when the photo button was tapped — the editor splices a
    /// placeholder attachment there and re-encodes (encode walks runs in order, so
    /// the token lands in place; no cursor↔markdown mapping). Falls back to appending
    /// (today's behaviour) for an empty note or if the text changed while the picker
    /// was up. The decode path renders the attachment; the standalone entry is
    /// de-dup'd out of the payload list.
    private func insertPickedImage(_ pickerItem: PhotosPickerItem) async {
        defer { self.pickerItem = nil }
        guard let data = try? await pickerItem.loadTransferable(type: Data.self) else { return }
        // UIImage decodes by content, so the stored extension is cosmetic; jpg
        // keeps the filename simple. (Format-accurate extension is a later nicety.)
        let ext = "jpg"
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "." + ext)
        do { try data.write(to: tmp) } catch { return }
        guard let id = await store.addInlineImageItem(nodeID: nodeID, sourceURL: tmp, fileExtension: ext) else { return }

        if imageInsertion.insert(itemID: id) {
            // Editor spliced at the caret + pushed the binding; `editingText` is the
            // new markdown with the token in place. Persist it.
            await store.updateTextItem(itemID: item.id, newContent: editingText, nodeID: nodeID)
        } else {
            // Fallback (empty note, or text changed while the picker was up): append.
            let token = MarkdownCodec.imageToken(itemID: id)
            let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
            let newText = trimmed.isEmpty ? token : editingText + "\n\n" + token
            editingText = newText
            await store.updateTextItem(itemID: item.id, newContent: newText, nodeID: nodeID)
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Block 2 fixes (2.12) — what tells a view on the Mac that AirPad is leaving the front. Measured with real events
/// (another app activated, 3 times): Catalyst posts `UIScene.willDeactivate` / `didEnterBackground` and AppKit's
/// `NSWindowDidResignKey` / `NSApplicationWillResignActive`, but NOT `UIWindow.didResignKeyNotification` (what the first
/// build listened for), and SwiftUI's scene phase did not change: the leave-save never ran. The window closing posts
/// `NSWindowWillClose` (and the scene disconnects). Each of these runs the save; saying the same words twice writes once
/// (`NoteLeaveSave.needsSave`, the store's own differs-check for Title / Summary).
@MainActor
enum MacLeaveFront {
    static let leavingNames: [Notification.Name] = [
        UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification,
        UIWindow.didResignKeyNotification,
        Notification.Name("NSWindowDidResignKeyNotification"), Notification.Name("NSWindowWillCloseNotification"),
        Notification.Name("NSApplicationWillResignActiveNotification")]
    static let backNames: [Notification.Name] = [
        UIScene.didActivateNotification, UIWindow.didBecomeKeyNotification, Notification.Name("NSWindowDidBecomeKeyNotification")]
    /// One app notification each, re-posted by the observers `install()` adds once at launch (the views listen to these
    /// with a plain publisher; a merged Combine publisher re-subscribed by SwiftUI mid-delivery stalled the self-test).
    static let leaving = Notification.Name("AirPadMacLeavingFront")
    static let back = Notification.Name("AirPadMacBackInFront")
    private static var installed = false
    /// One of `leavingNames` arrived (the self-test calls it with each name: posting AppKit's or UIKit's own
    /// notifications by hand stalled the app).
    static func fired(_ n: Notification.Name) {
        MacProofLog.note("2.12", "leaving: \(n.rawValue)")
        NotificationCenter.default.post(name: leaving, object: nil)
    }
    static func install() {
        guard !installed else { return }
        installed = true
        for n in leavingNames {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { fired(n) }
            }
        }
        for n in backNames {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: back, object: nil)
            }
        }
    }
}
#endif

// MARK: - Sweep 2c · 2.12 — the save when AirPad leaves the foreground (widget fix-up 1's `NoteLeaveSave`, ported)

/// When AirPad leaves the foreground (or, on the Mac, the window loses focus or closes), typed text is saved through the
/// store's existing saves (`CorpusStore.updateTextItem` for a note, `commitHeaderEdits` for Title / Summary) without
/// ending the edit, inside a background task so the write reaches disk before iOS suspends AirPad. Same name and shape
/// as ws-1.0-widget's (2245df6c + 8e4ce65a) so a later merge of 1.1 into ws-mac meets the same code; on ws-mac there is
/// no Pinned Entry widget, so `then` writes the local drafts file instead (F2), and the drafts are also written
/// synchronously first. Nothing here touches how the store writes or syncs; no library file gains a field.
@MainActor
enum NoteLeaveSave {
    /// DEBUG `-NoLeaveSaveForControl` — the UI test's positive control (with `-SyncNoDraftsForControl`: main's
    /// behaviour, the words lost): the note's leave-save does nothing.
    static let offForControl: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-NoLeaveSaveForControl")
        #else
        return false
        #endif
    }()

    /// Save only words the user typed: not text that only differs from the stored note by the leading blank lines the
    /// editor trims for display (`displayed`), and not the same text twice (`.inactive` then `.background`).
    static func needsSave(editing: String, stored: String?, lastSaved: String?,
                          displayed: (String) -> String) -> Bool {
        let stored = stored ?? ""
        guard editing != stored, editing != displayed(stored) else { return false }
        return editing != lastSaved
    }

    /// The finite time iOS allows after leaving the foreground (`beginBackgroundTask`), injectable for tests.
    struct BackgroundTime {
        var begin: (_ onExpire: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
        var end: (UIBackgroundTaskIdentifier) -> Void

        static let system = BackgroundTime(
            begin: { onExpire in
                UIApplication.shared.beginBackgroundTask(withName: "AirPad.noteLeaveSave") {
                    MainActor.assumeIsolated { onExpire() }
                }
            },
            end: { UIApplication.shared.endBackgroundTask($0) })
    }

    /// Save, then write the drafts file, then give the time back (once, even if iOS calls time first). The drafts file is
    /// written synchronously BEFORE the save too, so a kill during the save still finds the words at the next launch.
    static func run(_ save: @escaping @MainActor () async -> Void,
                    then flush: @escaping @MainActor () -> Void = { LocalDrafts.flushNow() },
                    time: BackgroundTime = .system) {
        LocalDrafts.flushNow()
        final class Token { var id: UIBackgroundTaskIdentifier = .invalid; var ended = false }
        let token = Token()
        let finish: @MainActor () -> Void = {
            guard !token.ended else { return }
            token.ended = true
            if token.id != .invalid { time.end(token.id) }
        }
        token.id = time.begin { finish() }
        Task { @MainActor in
            await save()
            flush()
            finish()
        }
    }

    /// ⌘Q on the Mac / termination: no time for an async save, so the drafts file is written synchronously (recovered as
    /// a user edit at the next launch: `CorpusStore.recoverDrafts`). Installed once at launch.
    static func installTerminateFlush() {
        #if targetEnvironment(macCatalyst)
        MacLeaveFront.install()   // block 2 fixes (2.12): the notifications Catalyst really posts
        #endif
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            LocalDrafts.flushNow()
        }
    }
}
