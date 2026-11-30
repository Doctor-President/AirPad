import Foundation
import UIKit
import SwiftUI

/// live-17 — what a document's viewer and Share sheet are HANDED: the title the viewer shows and the file name a
/// recipient receives. The `DocumentHandoffName` UI test (run with `-DocumentHandoffProbe -StdoutToFile`) asserts both are
/// the document's display name, never the stored UUID file name. DEBUG + launch arg only; Release: no-op.
enum DocumentHandoffProbe {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-DocumentHandoffProbe")
    #endif

    static func preview(doc: String, title: String?, url: URL) {
        #if DEBUG
        if enabled { print("[DocHandoff] preview doc=\(doc) title=\(title ?? "<file name>") file=\(url.lastPathComponent)") }
        #endif
    }

    static func share(doc: String, urls: [URL]) {
        #if DEBUG
        if enabled { print("[DocHandoff] share doc=\(doc) files=\(urls.map(\.lastPathComponent).joined(separator: "|"))") }
        #endif
    }

    /// The named copy was removed; `left` = hand-off folders still on disk.
    static func released(doc: String) {
        #if DEBUG
        if enabled {
            let left = (try? FileManager.default.contentsOfDirectory(atPath: DocumentHandoff.root.path))?.count ?? 0
            print("[DocHandoff] released doc=\(doc) left=\(left)")
        }
        #endif
    }
}

/// live-17 — a document leaving its card (the viewer, the viewer's own Share, the item's "…" → Share) goes out under its
/// DISPLAY name (`DocumentItem.displayName`: real file name → PDF title → "PDF · date"), never the stored file's UUID
/// name. T (TF 202610142134): the viewer's title bar read "F1062A75-5970-…" while the card read the real name, and the
/// share sheet handed the same UUID-named file to the recipient.
///
/// Storage stays UUID-named. What goes out is a COPY named `<display name>.<ext>` (sanitised) in its own temp folder
/// (an APFS clone, so no bytes are duplicated), handed to QuickLook (with `previewItemTitle` set too) and to the share
/// sheet. The folder is removed when the viewer or share sheet closes (`release()`); `purgeAll()` at launch clears any
/// a crash left behind. If the copy fails (the file not downloaded yet), the stored file goes out with the right title,
/// logged.
struct DocumentHandoff: Identifiable, Equatable {
    let id = UUID()
    let documentID: String
    /// What the viewer / share sheet is handed: the named copy (the stored file only if the copy failed).
    let url: URL
    /// The display name: the viewer's title.
    let title: String
    /// The temp folder holding the named copy; nil when the stored file went out.
    let folder: URL?

    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("DocumentHandoff", isDirectory: true)

    /// `<display name>.<ext>` safe for a file name. Sweep 2c · 3.1 — the ONE naming function now (`AttachmentName`: `:` and
    /// `/` → " - ", no `\ ? * | " < >` or control characters, no leading dot, no trailing dot or space, 200 UTF-8 bytes,
    /// NFC); "Document" when nothing is left. A name that already ends with the extension keeps it once.
    static func fileName(_ display: String, ext: String) -> String {
        AttachmentName.fileName(display, ext: ext, fallback: "Document")
    }

    static func make(for doc: DocumentItem, storedURL: URL) async -> DocumentHandoff {
        await make(id: doc.id, title: doc.displayName, ext: doc.fileType.isEmpty ? storedURL.pathExtension : doc.fileType,
                   storedURL: storedURL, fileBase: AttachmentName.base(for: doc))
    }

    /// live-18 (0b) — a photo's or video's name when it leaves the gallery viewer: its own file name (the Photos picker's
    /// "IMG_4012", minus the extension), else "Photo · <date>" / "Video · <date>" (the date it was added).
    static func displayName(for item: GalleryItem) -> String {
        if let n = item.originalName.flatMap({ DocumentNaming.realName(suggested: $0, url: nil) }) {
            let base = (n as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty { return base }
        }
        return (item.mediaType == .video ? "Video" : "Photo") + " · " + item.capturedAt.formatted(date: .abbreviated, time: .omitted)
    }

    /// live-18 (0b) — T (live-17 report): a photo shared from the gallery viewer went out as `<UUID>.jpg`. Now as
    /// `<displayName(for:)>.<stored ext>`, the same named-copy hand-off as a document.
    static func make(for item: GalleryItem, storedURL: URL) async -> DocumentHandoff {
        await make(id: item.id, title: displayName(for: item), ext: storedURL.pathExtension, storedURL: storedURL,
                   fileBase: AttachmentName.base(for: item))
    }

    /// `fileBase` (sweep 2c · 3.1): the file's own name when it differs from the viewer's title (an item with no name of
    /// its own: the title reads "Photo · 30 Nov 2026", the file "Photo 2026-11-30.jpg").
    static func make(id: String, title: String, ext: String, storedURL: URL, fileBase: String? = nil) async -> DocumentHandoff {
        let name = fileName(fileBase ?? title, ext: ext)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(name)
        let ok: Bool = await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Sweep 2c · 2.2 — each named copy's own time (the recorder's interval; any thread). Measurement only.
                try Perf.interval("handoff copy") { try FileManager.default.copyItem(at: storedURL, to: copy) }
                return true
            } catch {
                print("[DocHandoff] copy failed doc=\(id) — the stored file goes out: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: folder)
                return false
            }
        }.value
        return DocumentHandoff(documentID: id, url: ok ? copy : storedURL, title: title, folder: ok ? folder : nil)
    }

    /// Removes the named copy. Idempotent. While something still reads it (`hold`), the removal waits for the last
    /// reader to finish.
    func release() {
        guard let folder else { return }
        guard Holds.release(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
        DocumentHandoffProbe.released(doc: documentID)
    }

    /// Sweep 2b · step 5 fix-up (verifier finding 6) — ⌘O in the viewer copies from the named copy in a task; Space
    /// straight after closed the viewer, whose dismantle removed the named copy first, so the copy failed and nothing
    /// opened. A reader holds the named copy for as long as it reads: take the hold BEFORE starting the task, `end()` it
    /// when done; a `release()` in between removes the folder at the end instead.
    struct Hold {
        fileprivate let handoff: DocumentHandoff
        func end() {
            guard let folder = handoff.folder, Holds.end(folder) else { return }
            try? FileManager.default.removeItem(at: folder)
            DocumentHandoffProbe.released(doc: handoff.documentID)
        }
    }
    func hold() -> Hold {
        if let folder { Holds.begin(folder) }
        return Hold(handoff: self)
    }

    /// The readers of each named copy, and the copies released while read. Thread-safe (the viewer's dismantle runs on
    /// the main thread, a reader's end wherever its task ends).
    private enum Holds {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var readers: [URL: Int] = [:]
        nonisolated(unsafe) private static var released: Set<URL> = []
        static func begin(_ f: URL) { lock.lock(); readers[f, default: 0] += 1; lock.unlock() }
        /// true = remove it now (nobody reads it)
        static func release(_ f: URL) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if readers[f, default: 0] > 0 { released.insert(f); return false }
            return true
        }
        /// true = the last reader of a released copy: remove it now
        static func end(_ f: URL) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let n = readers[f, default: 1] - 1
            if n > 0 { readers[f] = n; return false }
            readers[f] = nil
            return released.remove(f) != nil
        }
    }

    /// Clears every named copy (at launch: none can be in use).
    static func purgeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}

extension CorpusStore {
    /// The document's hand-off for the viewer or the share sheet, or nil when its file can't be located.
    func documentHandoff(for doc: DocumentItem, nodeID: String) async -> DocumentHandoff? {
        guard let stored = await documentFileURL(for: doc, nodeID: nodeID) else { return nil }
        return await DocumentHandoff.make(for: doc, storedURL: stored)
    }
}

#if targetEnvironment(macCatalyst)
/// Sweep 1 · N4 [T] — a document item's three Mac actions: Quick Look (the in-app viewer), Open a COPY in its default
/// app, Reveal in Finder (the stored file, selected). Open hands over a copy by design (`design-refs/mac-sweep-1/
/// sheet-N4-open-in-app.md`): an edit made in the other app stays in that copy and never writes into the library outside
/// its own write path; the menu says "Open a Copy with <App>". Edit-in-place is held for T. AppKit through the runtime
/// (Catalyst has no NSWorkspace), on the main thread.
@MainActor
enum MacDocumentActions {
    private static var workspace: NSObject? {
        (NSClassFromString("NSWorkspace") as? NSObject.Type)?.perform(NSSelectorFromString("sharedWorkspace"))?
            .takeUnretainedValue() as? NSObject
    }

    /// The app that opens this file by default ("Preview"), nil when none.
    static func defaultAppName(for url: URL) -> String? {
        guard let ws = workspace,
              let app = ws.perform(NSSelectorFromString("URLForApplicationToOpenURL:"), with: url)?.takeUnretainedValue() as? URL
        else { return nil }
        return app.deletingPathExtension().lastPathComponent
    }

    static func reveal(_ url: URL) {
        _ = workspace?.perform(NSSelectorFromString("activateFileViewerSelectingURLs:"), with: [url] as NSArray)
    }

    /// Copies are kept in Application Support/Opened Copies/<id>/<name> — NOT the system's Caches, which macOS may purge
    /// while the other app still has the copy open or after an edit was saved into it (sweep 1 review; the v1.1 "replace
    /// the attachment with your edited version?" needs it kept). Copies older than a week that nobody changed go at
    /// launch (`purgeOldCopies`).
    nonisolated static let copiesRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Opened Copies", isDirectory: true)

    /// Sweep 2b · 4.4 (T, 11-22: "Open" opens a copy; no edits flow back) — the attachment's app is handed a COPY, never
    /// the stored file: an APFS clone (copy-on-write: an edit saved in the other app changes the clone only) under
    /// `copiesRoot`. The read is coordinated, so a file macOS evicted to iCloud downloads first instead of failing
    /// (T's "⌘O does nothing" could be that silent failure). If the copy can't be made, nothing is opened — the stored
    /// file is never handed out instead.
    static func openCopy(of stored: URL, named title: String, ext: String) async {
        guard let copy = await makeCopy(of: stored, named: title, ext: ext) else { return }
        _ = workspace?.perform(NSSelectorFromString("openURL:"), with: copy)
    }

    /// Sweep 2b · 4.4 — ⌘O in the Quick Look viewer: a copy of the shown item, made from the viewer's named copy
    /// (`makeCopy` copies again, so the stored file is never handed out). `launch: false` = make it only (self-test).
    /// The named copy is held until the copy is made (the viewer may close straight after ⌘O; verifier finding 6).
    @discardableResult
    static func openViewerItem(_ h: DocumentHandoff, launch: Bool = true) -> Task<URL?, Never> {
        let hold = h.hold()
        return Task {
            defer { hold.end() }
            guard let copy = await makeCopy(of: h.url, named: h.title, ext: h.url.pathExtension) else { return nil }
            if launch { _ = workspace?.perform(NSSelectorFromString("openURL:"), with: copy) }
            return copy
        }
    }

    /// The copy ⌘O hands out (nil when it can't be made: nothing is opened then).
    static func makeCopy(of stored: URL, named title: String, ext: String) async -> URL? {
        let name = DocumentHandoff.fileName(title, ext: ext)
        let folder = copiesRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(name)
        let result: String? = await Task.detached(priority: .userInitiated) {
            var failure: String?
            var coordError: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: stored, options: [.withoutChanges], error: &coordError) { u in
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: u, to: copy)
                } catch { failure = (error as NSError).domain + " \((error as NSError).code)" }
            }
            if let coordError { failure = coordError.domain + " \(coordError.code)" }
            if failure != nil { try? FileManager.default.removeItem(at: folder) }
            return failure
        }.value
        if let result {
            MacProofLog.note("4.4", "open a copy FAILED (\(result)) — nothing opened, the stored file is never handed out")
            return nil
        }
        MacProofLog.note("4.4", "open a copy: .\(copy.pathExtension) in Opened Copies · stored file handed out: "
                         + "\(copy.standardizedFileURL.path == stored.standardizedFileURL.path ? "YES" : "no")")
        Task.detached(priority: .utility) {   // 2c · 2.8 — the limit, after each new copy (this one is the newest: kept)
            let r = purgeOldCopies()
            MacProofLog.note("2.8", "opened copies: removed \(r.removed) · kept \(r.keptUnedited) unedited + \(r.keptEdited) edited")
        }
        return copy
    }

    /// Sweep 2c · 2.8 — THE LIMIT on opened copies (Application Support/Opened Copies), enforced by the app itself:
    ///   1. a copy nobody edited is removed once it is older than 7 days (`maxUneditedAge`; sweep 1 · N4's rule);
    ///   2. at most the newest 50 unedited copies are kept (`maxUneditedCopies`): the oldest beyond 50 go;
    ///   3. an edited copy (changed after it was made) is never removed by the app.
    /// Enforced at launch (AirPadApp) and after each new copy (`makeCopy`), off the main thread. Copies are APFS clones
    /// (near zero disk until edited), so the limit is about clutter. Quick Look's named copies (tmp/DocumentHandoff) are
    /// separate: removed when the viewer closes, and all of them at launch (`DocumentHandoff.purgeAll`).
    nonisolated static let maxUneditedCopies = 50
    nonisolated static let maxUneditedAge: TimeInterval = 7 * 24 * 3600

    /// Off the main thread (sweep 2b · 4.4: was a main-actor folder walk at launch). `root` / `now` / `keep` for the
    /// self-test; returns what it left (numbers only).
    @discardableResult
    nonisolated static func purgeOldCopies(root: URL = copiesRoot, now: Date = Date(), keep: Int = maxUneditedCopies)
        -> (removed: Int, keptUnedited: Int, keptEdited: Int) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return (0, 0, 0) }
        let cutoff = now.addingTimeInterval(-maxUneditedAge)
        var unedited: [(url: URL, made: Date)] = [], edited = 0, removed = 0
        // Only copies nobody changed (sweep 1 review: an edit saved into a copy must never vanish); not the system's Caches.
        for d in dirs {
            let made = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            // Edited = changed after the copy was made: against the FOLDER's creation (an editor that saves by writing a
            // new file and renaming it gives the file a fresh creation date — sweep 1 review).
            let isEdited = files.contains { f in
                ((try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > made.addingTimeInterval(5)
            }
            if isEdited { edited += 1 } else { unedited.append((d, made)) }
        }
        unedited.sort { $0.made > $1.made }   // newest first
        var kept = 0
        for (i, c) in unedited.enumerated() {
            if c.made < cutoff || i >= keep {
                if (try? fm.removeItem(at: c.url)) != nil { removed += 1 } else { kept += 1 }
            } else { kept += 1 }
        }
        return (removed, kept, edited)
    }
}

/// Sweep 1 · N4 — the keys for the document item under the pointer: Space = Quick Look, ⌘O = Open a Copy, ⌘⇧R = Reveal in
/// Finder. Taken where AppKit first sees the key (a local monitor), only while a document item is hovered and no text is
/// being edited (Space types a space in a note).
/// Sweep 2c · 2.7 — KEYBOARD focus on attachments: every lit photo / document registers its frame and actions here;
/// Tab / ⇧Tab walk them in reading order (rows top to bottom, left to right in a row), ← → step, ↑ ↓ go to the nearest
/// one above / below, and Space / ⌘O / ⌘⇧R act on the focused one (else the hovered one). Owned here, in the same monitor,
/// not SwiftUI's `.focusable()`: Catalyst moves SwiftUI focus with Tab only under the system's "Keyboard navigation"
/// setting (INFERRED from AppKit's rule), and this monitor already decides Space against text editing. Tab is taken only
/// while attachments are on screen, nothing is being typed, no sheet / viewer / Settings is up; past the last one it
/// lets go (the focus clears, the key passes on).
@MainActor
enum MacDocumentKeys {
    /// `saveCopy` (sweep 2c · 3.1): ⌘⇧R, which was Reveal in Finder.
    struct Actions { let quickLook: () -> Void; let open: () -> Void; let saveCopy: () -> Void }
    private static var hovered: (id: String, actions: Actions)?
    private static var monitor: AnyObject?
    /// Sweep 2b · 4.3 — while a Quick Look viewer is open (`MacViewerKeys`) the item under it doesn't take Space / ⌘O
    /// (Space closes the viewer); its hover is held here and handed back when the viewer closes.
    private static var viewerOpen = false
    private static var held: (id: String, actions: Actions)?

    /// 2.7 — the attachments on screen: frame (window points) and actions, by id.
    private struct Item { var frame: CGRect; var actions: Actions; var probe: String }
    private static var items: [String: Item] = [:]

    static func hover(_ id: String, _ actions: Actions, _ on: Bool) {
        if on {
            if viewerOpen { held = (id, actions) } else { hovered = (id, actions); install() }
            // 2.7 — the pointer moved onto another attachment: it takes over from the keyboard.
            if let f = MacAttachmentFocus.shared.id, f != id { setFocus(nil, why: "the pointer took over") }
        } else {
            if hovered?.id == id { hovered = nil }
            if held?.id == id { held = nil }
        }
    }
    static func clear(_ id: String?) {
        if let id, hovered?.id == id { hovered = nil }
        if let id, held?.id == id { held = nil }
    }
    static func suspendForViewer() {
        viewerOpen = true
        if let h = hovered { held = h }
        hovered = nil
    }
    static func resumeAfterViewer() {
        viewerOpen = false
        if hovered == nil, let h = held { hovered = h; install() }
        held = nil
    }

    // MARK: 2.7 — keyboard focus

    static func register(_ id: String, frame: CGRect, actions: Actions, probe: String) {
        items[id] = Item(frame: frame, actions: actions, probe: probe)
        install()
    }
    static func unregister(_ id: String) {
        items[id] = nil
        if MacAttachmentFocus.shared.id == id { setFocus(nil, why: "it left the screen") }
    }
    /// The registered attachments in reading order: rows by vertical overlap, top to bottom; left to right in a row.
    static var readingOrder: [String] {
        let sorted = items.filter { $0.value.frame.width > 0 && $0.value.frame.height > 0 }
            .sorted { ($0.value.frame.minY, $0.value.frame.minX, $0.key) < ($1.value.frame.minY, $1.value.frame.minX, $1.key) }
        var rows: [[(String, CGRect)]] = []
        for (id, it) in sorted {
            if let first = rows.last?.first, it.frame.minY < first.1.midY { rows[rows.count - 1].append((id, it.frame)) }
            else { rows.append([(id, it.frame)]) }
        }
        return rows.flatMap { $0.sorted { ($0.1.minX, $0.0) < ($1.1.minX, $1.0) }.map(\.0) }
    }
    private static func setFocus(_ id: String?, why: String) {
        guard MacAttachmentFocus.shared.id != id else { return }
        MacAttachmentFocus.shared.id = id
        MacProofLog.note("2.7", id.map { "keyboard on \(items[$0]?.probe ?? $0) (\(why))" } ?? "keyboard focus cleared (\(why))")
        if let id, let f = items[id]?.frame { scrollIntoView(f) }
    }
    /// A focused attachment outside the visible part of its scroll view is scrolled to (a horizontal carousel, a long entry).
    private static func scrollIntoView(_ frame: CGRect) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
            .first(where: \.isKeyWindow), !window.bounds.insetBy(dx: 8, dy: 8).contains(frame) else { return }
        var best: UIScrollView?
        func walk(_ v: UIView) {
            if let sv = v as? UIScrollView, sv.isScrollEnabled, sv.window != nil {
                let r = sv.convert(frame, from: window)
                if CGRect(origin: .zero, size: sv.contentSize).insetBy(dx: -2, dy: -2).contains(CGPoint(x: r.midX, y: r.midY)) { best = sv }
            }
            v.subviews.forEach(walk)
        }
        walk(window)   // the deepest scroll view holding it wins (walked last)
        if let sv = best { sv.scrollRectToVisible(sv.convert(frame, from: window).insetBy(dx: -16, dy: -16), animated: true) }
    }
    /// The item the keys act on: the keyboard's, else the pointer's.
    static var target: (id: String, actions: Actions)? {
        if let f = MacAttachmentFocus.shared.id, let it = items[f] { return (f, it.actions) }
        return hovered
    }
    /// Tab can be the attachments' now: something to walk to, nothing being typed, nothing over the entry.
    private static func keyboardMayWalk() -> Bool {
        !viewerOpen && !readingOrder.isEmpty && editingTextClass() == nil && !MacPresentation.somethingPresented()
            && !MacLayout.shared.settingsOpen
    }

    /// The monitor's body (the self-test calls it with the key's code and the device-independent modifier bits):
    /// true = the key was taken.
    static func handle(code: Int, flags: UInt) -> Bool {
        let cmd: UInt = 1 << 20, shift: UInt = 1 << 17
        // Sweep 2b · 4.1 — only Space is a typing key: it belongs to a text field that is being edited (a click
        // outside a one-line field ends its editing first, `MacClickEndsFieldEditing`). ⌘O and ⌘⇧R type nothing,
        // so they act on the hovered item whatever holds focus (T's Mac: the toolbar search held them).
        switch (code, flags) {
        case (49, 0):                                                   // Space
            guard !viewerOpen, let h = target else { return false }
            if let editing = editingTextClass() {
                MacProofLog.note("4.1", "space passes: typing in \(editing)")
                return false
            }
            h.actions.quickLook(); return true
        case (31, cmd):                                                 // ⌘O
            guard !viewerOpen, let h = target else { return false }     // (an open viewer: `MacViewerKeys`)
            MacProofLog.note("4.1", "cmd-O opens a copy of \(h.id)")
            h.actions.open(); return true
        case (15, cmd | shift):                                         // ⌘⇧R — Save a Copy… (2c · 3.1)
            guard !viewerOpen, let h = target else { return false }
            MacProofLog.note("3.1", "cmd-shift-R saves a copy of \(h.id)")
            h.actions.saveCopy(); return true
        case (48, 0), (48, shift):                                      // 2.7 — Tab / ⇧Tab
            guard keyboardMayWalk() else { return false }
            let order = readingOrder
            let i = MacAttachmentFocus.shared.id.flatMap { order.firstIndex(of: $0) }
            let next: Int? = flags == shift ? (i.map { $0 - 1 } ?? order.count - 1) : (i.map { $0 + 1 } ?? 0)
            guard let n = next, order.indices.contains(n) else {
                setFocus(nil, why: "tab past the \(flags == shift ? "first" : "last")"); return false
            }
            setFocus(order[n], why: flags == shift ? "shift-tab" : "tab"); return true
        case (123, 0), (124, 0), (125, 0), (126, 0):                    // 2.7 — ← → ↓ ↑ on a focused attachment
            guard !viewerOpen, let f = MacAttachmentFocus.shared.id, let cur = items[f]?.frame, editingTextClass() == nil else { return false }
            let order = readingOrder
            guard let i = order.firstIndex(of: f) else { return false }
            var to: String?
            switch code {
            case 123: to = i > 0 ? order[i - 1] : nil
            case 124: to = i + 1 < order.count ? order[i + 1] : nil
            default:
                let up = code == 126
                to = items.filter { k, it in k != f && (up ? it.frame.midY < cur.minY : it.frame.midY > cur.maxY) }
                    .min { a, b in
                        func d(_ r: CGRect) -> CGFloat { abs(r.midY - cur.midY) + 0.5 * abs(r.midX - cur.midX) }
                        return (d(a.value.frame), a.key) < (d(b.value.frame), b.key)
                    }?.key
            }
            guard let t = to else { return false }                      // nothing that way: the key scrolls as before
            setFocus(t, why: ["123": "left", "124": "right", "125": "down", "126": "up"]["\(code)"] ?? "arrow"); return true
        default: return false
        }
    }

    /// The class of the text input being edited (first responder), nil when none.
    private static func editingTextClass() -> String? {
        FirstResponderProbe.current = nil
        UIApplication.shared.sendAction(#selector(UIResponder.airpadCaptureFirstResponder), to: nil, from: nil, for: nil)
        return FirstResponderProbe.current.flatMap { $0 is UITextInput ? String(describing: type(of: $0)) : nil }
    }

    private static func install() {
        guard monitor == nil, let cls: AnyClass = NSClassFromString("NSEvent") else { return }
        let sel = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let m = class_getClassMethod(cls, sel) else { return }
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
        let handler: @convention(block) (AnyObject) -> AnyObject? = { event in
            let code = (event.value(forKey: "keyCode") as? NSNumber)?.intValue ?? -1
            let flags = ((event.value(forKey: "modifierFlags") as? NSNumber)?.uintValue ?? 0) & (0xF << 17)
            return MainActor.assumeIsolated { handle(code: code, flags: flags) ? nil : event }
        }
        monitor = unsafeBitCast(method_getImplementation(m), to: Add.self)(cls, sel, 1 << 10, handler)
    }
}

/// The stored file and its default app for one attachment (the menus read it; resolved off the menu, on appear).
/// Sweep 2c · 3.1 — `outBase` is the name the file leaves under (`AttachmentName`): ⌘O's copy, Save a Copy… and the drag.
@MainActor @Observable
final class MacDocumentState {
    var url: URL?
    var appName: String?
    var title = ""
    var ext = ""
    var id = ""
    var kind: MacOutFile.Kind = .document
    var outBase = ""
    /// What leaves AirPad (nil until the stored file is resolved).
    var outFile: MacOutFile? {
        guard let url, !id.isEmpty else { return nil }
        return MacOutFile(id: id, kind: kind, stored: url, base: outBase.isEmpty ? title : outBase)
    }
    func open() {
        guard let url else { return }
        let name = outBase.isEmpty ? title : outBase
        Task { await MacDocumentActions.openCopy(of: url, named: name, ext: ext) }
    }
    /// 3.1 — Save a Copy… (it replaced Reveal in Finder, which showed the stored `<id>.<ext>`).
    func saveCopy() { if let f = outFile { MacAttachmentOut.saveCopy(f) } }
}

/// "Open a Copy with <App>" and "Save a Copy…", for an attachment's ··· menu and right-click menu.
struct MacDocumentMenuItems: View {
    let state: MacDocumentState
    var body: some View {
        Button { state.open() } label: {
            Label(state.appName.map { "Open a Copy with \($0)" } ?? "Open a Copy", systemImage: "arrow.up.forward.app")
        }
        .disabled(state.url == nil)
        Button { state.saveCopy() } label: { Label("Save a Copy…", systemImage: "square.and.arrow.down") }
            .disabled(state.url == nil)
            .accessibilityIdentifier("attachmentSaveCopy")
    }
}

extension View {
    /// Resolves the item's stored file + default app, takes the hover keys, and adds the right-click menu.
    /// Sweep 2b · 4.2 — with the "Space opens this" highlight, drawn on `cornerRadius` (the item's own shape).
    func macDocumentActions(_ state: MacDocumentState, doc: DocumentItem?, nodeID: String, cornerRadius: CGFloat = 12,
                            quickLook: @escaping () -> Void) -> some View {
        modifier(MacDocumentActionsModifier(state: state, doc: doc, nodeID: nodeID, cornerRadius: cornerRadius, quickLook: quickLook))
    }
}

private struct MacDocumentActionsModifier: ViewModifier {
    let state: MacDocumentState
    let doc: DocumentItem?
    let nodeID: String
    let cornerRadius: CGFloat
    let quickLook: () -> Void
    @Environment(CorpusStore.self) private var store

    func body(content: Content) -> some View {
        content
            .task(id: doc?.id) {
                guard let doc, let url = await store.documentFileURL(for: doc, nodeID: nodeID) else { return }
                state.url = url
                state.title = doc.displayName
                state.ext = doc.fileType.isEmpty ? url.pathExtension : doc.fileType
                state.id = doc.id; state.kind = .document; state.outBase = AttachmentName.base(for: doc)   // 2c · 3.1
                state.appName = MacDocumentActions.defaultAppName(for: url)
            }
            // Actions.quickLook runs only for Space (a click has its own gesture): it counts toward the ␣ hint.
            .macSpaceHighlight(cornerRadius: cornerRadius, probe: "document \(doc?.id ?? "-")", id: doc?.id, actions: .init(quickLook: {
                MacSpaceHint.noteUsed()
                MacProofLog.note("4.2", "space opens document \(doc?.id ?? "-")")
                quickLook()
            }, open: { state.open() }, saveCopy: { state.saveCopy() }))
            .macAttachmentOut(state.outFile, id: doc?.id)   // 2c · 3.1 — drag-out under the real name; "Downloading…"
            .contextMenu {
                Button { quickLook() } label: { Label("Quick Look", systemImage: "eye") }
                MacDocumentMenuItems(state: state)
            }
            .help("Space: Quick Look · ⌘O: Open a Copy · ⌘⇧R: Save a Copy…")
    }
}
#endif
