import Foundation
import UIKit
import UniformTypeIdentifiers

/// Stage 4.7 — Paste Pad's content router. Reads `UIPasteboard` contents
/// and classifies them into a typed `ClipboardContent` enum so the
/// downstream paste handlers in `NodeDetailView` can route to the correct
/// entry kind (URL → link, image → gallery, file URL → document, etc.).
///
/// Synchronous-classification posture: every case the router emits is
/// built from data the pasteboard makes available synchronously
/// (`url`, `string`, `image`, plus per-item type queries). Async
/// itemProvider data loads (e.g., fetching the bytes of a video file URL
/// reported by a Share-Sheet caller) are deferred to the per-type paste
/// handlers — the router answers "what's on the clipboard?", not
/// "give me the bytes." This matches the Phase 1 audit decision that
/// `UIPasteboard.general` is sufficient for detail-view scope; richer
/// itemProvider classification arrives later for the canvas-level Paste
/// Pad in `ws-quikcapture-v2`.
///
/// Disambiguation rules (locked 2026-05-21 gym-walk session):
///   - URL precedence over plain text. If the pasteboard exposes a URL
///     OR the string parses as one with an http/https scheme, classify
///     as `.url`. The "Paste link here" label wins over "Paste text
///     here" without surfacing a disambiguator.
///   - Image precedence over text. `pasteboard.image` (or any item
///     conforming to `public.image`) classifies as `.image`.
///   - Multi-item only when more than one item produces a non-empty
///     classification; a single survivor collapses back to its own
///     case. (Empty items get filtered.)
///   - Unsupported content coerces to `.text` if any string
///     representation exists, else `.empty`. The brief's Option-3 soft
///     fallback to Option-1.
///
/// Privacy: reads of `UIPasteboard.general` trigger iOS 14+'s "pasted
/// from <app>" banner. The router is invoked from `PastePadView` only
/// on `.onAppear` and `UIPasteboard.changedNotification`, never on
/// every redraw — matches the Phase 1 audit's clipboard-observation
/// lifecycle.
enum ClipboardContent {
    case url(URL)
    case image(UIImage)
    /// File URL for a video. The router materializes pasteboard bytes
    /// to a temp file under the concrete UTI's preferred extension
    /// (e.g., `.mp4`) and returns the temp URL — Files.app's Copy
    /// publishes video data under the concrete content type, not
    /// `public.file-url`, so the URL the handler receives is owned by
    /// the router's temp dir, not by the source app. The temp file is
    /// reaped by iOS automatically; `persistMediaFiles` copies out
    /// (not moves) so the URL remains valid through the handler's
    /// defensive temp-copy step.
    case video(URL)
    /// File URL plus a lowercase extension hint (`"pdf"`, `"docx"`,
    /// `"txt"`, …) for paste handlers to drive the Stage 4.6 documents
    /// flow and the append-vs-new-entry modal. As with `.video`, the
    /// URL points into the router's temp dir when the pasteboard
    /// shape is the Files.app typed-data form (the common case); rare
    /// third-party apps that register `public.file-url` directly are
    /// surfaced via the legacy fallback in classify path 5.
    case file(URL, fileType: String)
    case text(String)
    /// Amend 12-28j — an item of this library, copied with its ••• → Copy (`ItemCopyPasteboard`): pasted as the same
    /// item (`CorpusStore.pasteCopiedItem`), else — the reference can't be followed — as the rest of what was copied.
    case item(ItemCopyRef)
    /// Multi-item batch. Per-item classifications in clipboard order;
    /// guaranteed non-nested (the router collapses single-survivor
    /// batches before emitting `.multi`).
    case multi([ClipboardContent])
    case empty
}

/// Payload-free shape of `ClipboardContent`. The router emits this from
/// `detectKind(_:)` using only iOS's documented no-prompt pasteboard
/// APIs (`numberOfItems`, `types(forItemSet:)`, UTType conformance
/// checks on the returned identifiers) — no `values`/`data`/`string`/
/// `url`/`image` reads, which are what trip iOS 16+'s "Allow Paste"
/// alert. PastePadView uses this on appear / `changedNotification` /
/// `didBecomeActive` to drive the label and the primed state without
/// burning a prompt per detail-view entry; the full `classify(_:)` (and
/// its content reads) runs only on user-initiated tap, so the prompt
/// fires at most once per session.
///
/// Edge cases vs. `classify(_:)`:
///   - Non-web URI schemes (`mailto:`, `tel:`, `airpad://`) detect as
///     `.url` (we can only test type conformance, not the scheme).
///     `classify` then downgrades to `.text` on tap via `isWebURL`. The
///     label shows "Paste link here" briefly then the handler routes as
///     text. Acceptable per the C4 design — the prompt elimination is
///     worth the rare label-vs-payload mismatch.
///   - URL-in-text content (a plain-string URL with no `public.url`
///     declaration) detects as `.text`. `classify` upgrades to `.url`
///     on tap via `parseHTTPURL`. The label says "Paste text here" but
///     the URL routing fires correctly.
enum ClipboardKind: Equatable {
    case url
    case image
    case video
    case file
    case text
    /// Amend 12-28j — an item copied in this app; the noun names it for the label ("Paste image here").
    case item(String)
    case multi([ClipboardKind])
    case empty
}

enum ClipboardContentRouter {

    /// Synchronous classification entry point. Default argument
    /// `.general` matches the production call site in `PastePadView`;
    /// tests pass in `UIPasteboard.withUniqueName()` for isolation.
    /// `ignoringItemCopies`: classify what an item copy carries for other apps (the fallback when its reference can't
    /// be followed).
    static func classify(_ pasteboard: UIPasteboard = .general, ignoringItemCopies: Bool = false) -> ClipboardContent {
        let count = pasteboard.numberOfItems
        if count == 0 { return .empty }

        var items: [ClipboardContent] = []
        items.reserveCapacity(count)
        for i in 0..<count {
            let classified = classifyItem(pasteboard, at: i, ignoringItemCopies: ignoringItemCopies)
            if case .empty = classified { continue }
            items.append(classified)
        }

        if items.isEmpty { return .empty }
        if items.count == 1 { return items[0] }
        return .multi(items)
    }

    // MARK: - Per-item classification

    private static func classifyItem(_ pasteboard: UIPasteboard, at index: Int, ignoringItemCopies: Bool = false) -> ClipboardContent {
        let indexSet = IndexSet(integer: index)
        let allTypes = (pasteboard.types(forItemSet: indexSet)?.first) ?? []

        // 0. Amend 12-28j — an item copied in this app: the item itself. Its own type is then set aside, so the rest is
        //    read as any paste (it isn't text, and would otherwise read as a document).
        if !ignoringItemCopies, let ref = ItemCopyPasteboard.ref(pasteboard, types: allTypes, at: index) {
            return .item(ref)
        }
        let types = allTypes.filter { !ItemCopyPasteboard.isItemCopyType($0) }

        // 1. URL precedence — direct `public.url` first, then string-parsed URL.
        //    Apply `isWebURL` so a non-http(s) URI surfaced by iOS's
        //    pasteboard machinery (e.g., `mailto:`, `tel:`, custom app
        //    schemes — iOS auto-promotes plain-text URI strings onto
        //    `public.url` when assigned via `pasteboard.string`) falls
        //    through to path 6, where it classifies as `.text` content.
        //    The user copied content that looks like a URI, not a web
        //    link to fetch OG metadata for.
        if conforms(types, to: .url),
           let url = firstValue(pasteboard, type: UTType.url.identifier, in: indexSet) as? URL,
           isWebURL(url) {
            return .url(url)
        }

        // 1b. live-13 (3) — a copied SELECTION is text. Safari's selection carries a web archive (and Notes' a private
        //     rich type) beside its plain/rich text: data that isn't `public.text`, so path 4 took it for a document
        //     and T's Wikipedia paste arrived as a `<UUID>.webarchive` document. Text present and no real file ⇒ text.
        if isSelection(types), let text = selectionText(pasteboard, types: types, in: indexSet) {
            if let parsed = parseHTTPURL(from: text) { return .url(parsed) }
            return .text(text)
        }

        // 2. Image.
        if conforms(types, to: .image),
           let imageTypeID = types.first(where: { UTType($0)?.conforms(to: .image) == true }),
           let data = firstData(pasteboard, type: imageTypeID, in: indexSet),
           let image = UIImage(data: data) {
            return .image(image)
        }

        // 3. Video — Files.app's Copy publishes the bytes under the
        //    concrete UTI (e.g., `public.mpeg-4`), not the abstract
        //    `public.movie`. A direct query against `public.movie`
        //    returns nil on that path, so the C2 shape (a single
        //    `public.movie` URL query) missed every real-world video
        //    paste from Files.app. Walk the declared types, pick the
        //    first concrete identifier that conforms to `public.movie`,
        //    then try Data first (Files.app / Share-Sheet shape — bytes
        //    materialized to a temp file the handler can copy out of)
        //    and URL second (legacy shape, retained so any source that
        //    DOES register a URL still classifies).
        if let videoTypeID = types.first(where: { UTType($0)?.conforms(to: .movie) == true }) {
            if let data = firstData(pasteboard, type: videoTypeID, in: indexSet) {
                let ext = UTType(videoTypeID)?.preferredFilenameExtension ?? "mov"
                if let tempURL = writeTempFile(data: data, ext: ext, name: suggestedName(pasteboard, at: index)) {
                    return .video(tempURL)
                }
            }
            if let url = firstValue(pasteboard, type: videoTypeID, in: indexSet) as? URL {
                return .video(url)
            }
        }

        // 4. Document file — Files.app and most share flows place the
        //    file's bytes on the pasteboard under the file's content
        //    UTI (e.g., `com.adobe.pdf` for a PDF, `public.zip` for a
        //    zip), NOT under `public.file-url`. The C2 shape only
        //    queried `public.file-url`, so the PDF-from-Files.app paste
        //    fell through every path and classified as `.empty`. Walk
        //    the declared types; pick the first identifier that (a)
        //    conforms to `public.data`, (b) isn't already handled by
        //    paths 1–3, and (c) doesn't conform to `public.text` (so
        //    plain-text / RTF / HTML stay on the text path below — see
        //    "TXT-from-Files.app" follow-up note). Materialize to a
        //    temp file so downstream handlers see a stable URL.
        if let fileTypeID = types.first(where: { typeID in
            guard let ut = UTType(typeID) else { return false }
            if ut.conforms(to: .image) { return false }
            if ut.conforms(to: .movie) { return false }
            if ut.conforms(to: .url) { return false }
            if ut.conforms(to: .text) { return false }
            return ut.conforms(to: .data)
        }),
        let data = firstData(pasteboard, type: fileTypeID, in: indexSet) {
            let ext = UTType(fileTypeID)?.preferredFilenameExtension ?? "bin"
            if let tempURL = writeTempFile(data: data, ext: ext, name: suggestedName(pasteboard, at: index)) {
                return .file(tempURL, fileType: ext)
            }
        }

        // 5. Legacy `public.file-url` fallback. Retained for the rare
        //    third-party app that DOES put a file URL directly on the
        //    pasteboard (instead of the typed-data shape Files.app
        //    uses). Files.app paste does not reach this branch in
        //    practice — path 4 catches it.
        if let fileURL = fileURLValue(pasteboard, in: indexSet) {
            let ext = fileURL.pathExtension.lowercased()
            return .file(fileURL, fileType: ext)
        }

        // 6. Plain text — including URL-in-text coercion (URL precedence
        //    rule, but applied here because the pasteboard didn't
        //    surface a `public.url` directly).
        if conforms(types, to: .text),
           let text = firstValue(pasteboard, type: UTType.text.identifier, in: indexSet) as? String,
           !text.isEmpty {
            if let parsed = parseHTTPURL(from: text) {
                return .url(parsed)
            }
            return .text(text)
        }

        return .empty
    }

    // MARK: - Prompt-free detection (Stage 4.7 C4)

    /// Prompt-free classification. Returns a `ClipboardKind` describing
    /// what's on the pasteboard, using only no-prompt APIs
    /// (`numberOfItems`, `types(forItemSet:)`, UTType conformance on
    /// type identifiers). Per-item precedence mirrors `classifyItem`'s
    /// numbered paths so the label the user sees matches the kind the
    /// tap-time `classify` will resolve to (modulo the documented edge
    /// cases on `ClipboardKind`).
    static func detectKind(_ pasteboard: UIPasteboard = .general) -> ClipboardKind {
        let count = pasteboard.numberOfItems
        if count == 0 { return .empty }

        var kinds: [ClipboardKind] = []
        kinds.reserveCapacity(count)
        for i in 0..<count {
            let kind = detectKindForItem(pasteboard, at: i)
            if case .empty = kind { continue }
            kinds.append(kind)
        }

        if kinds.isEmpty { return .empty }
        if kinds.count == 1 { return kinds[0] }
        return .multi(kinds)
    }

    private static func detectKindForItem(_ pasteboard: UIPasteboard, at index: Int) -> ClipboardKind {
        let indexSet = IndexSet(integer: index)
        let allTypes = (pasteboard.types(forItemSet: indexSet)?.first) ?? []
        // 0. Amend 12-28j — an item copied in this app (types only: its noun is in the type).
        if let noun = ItemCopyPasteboard.noun(inTypes: allTypes) { return .item(noun) }
        let types = allTypes

        // 1. URL — `public.url` but NOT `public.file-url` (file-url
        //    conforms to url in UTI hierarchy; we want it on the legacy
        //    file path, matching `classifyItem`'s ordering where path 1
        //    fails `isWebURL` on a file-url and path 5 catches it).
        if types.contains(where: { id in
            guard let ut = UTType(id) else { return false }
            if ut.conforms(to: .fileURL) { return false }
            return ut.conforms(to: .url)
        }) {
            return .url
        }

        // 1b. A copied selection (text present, no real file) — mirrors `classifyItem` path 1b.
        if isSelection(types) {
            return .text
        }

        // 2. Image.
        if conforms(types, to: .image) {
            return .image
        }

        // 3. Video — concrete UTI conforming to `public.movie`.
        if types.contains(where: { UTType($0)?.conforms(to: .movie) == true }) {
            return .video
        }

        // 4. Document file — concrete UTI conforming to `public.data`
        //    that isn't already handled by paths 1–3 and isn't text.
        //    Mirrors `classifyItem` path 4.
        if types.contains(where: { id in
            guard let ut = UTType(id) else { return false }
            if ut.conforms(to: .image) { return false }
            if ut.conforms(to: .movie) { return false }
            if ut.conforms(to: .url) { return false }
            if ut.conforms(to: .text) { return false }
            return ut.conforms(to: .data)
        }) {
            return .file
        }

        // 5. Legacy `public.file-url` — third-party apps that put a
        //    file URL directly on the pasteboard.
        if conforms(types, to: .fileURL) {
            return .file
        }

        // 6. Plain text. URL-in-text upgrades on tap via `classify`'s
        //    `parseHTTPURL`; detection-only stays as `.text`.
        if conforms(types, to: .text) {
            return .text
        }

        return .empty
    }

    // MARK: - Selections vs files (live-13 (3))

    /// Rich-text forms a copied selection carries besides `public.text` (they conform to `public.data`, not text):
    /// Safari's web archive, RTFD, UIKit's attributed string.
    private static let richTextCarriers: [UTType] = [.webArchive, .flatRTFD, .rtfd]
        + [UTType("com.apple.uikit.attributedstring")].compactMap { $0 }

    /// Types that only a real file has — a document a person copied from Files (or a file URL), never a selection.
    private static let realFileTypes: [UTType] = [.fileURL, .pdf, .spreadsheet, .presentation, .epub, .archive]
        + ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "com.apple.iwork.pages.pages",
           "com.apple.iwork.numbers.numbers", "com.apple.iwork.keynote.key"].compactMap { UTType($0) }

    /// A copied selection: plain or rich text is present and nothing on the item is a real file. Types only — no
    /// content read, so `detectKind` can use it without the paste prompt.
    static func isSelection(_ types: [String]) -> Bool {
        let uts = types.compactMap { UTType($0) }
        let hasText = uts.contains { ut in ut.conforms(to: .text) || richTextCarriers.contains { ut.conforms(to: $0) } }
        guard hasText else { return false }
        return !uts.contains { ut in
            !richTextCarriers.contains { ut.conforms(to: $0) } && realFileTypes.contains { ut.conforms(to: $0) }
        }
    }

    /// The selection's words: its plain text, else its RTF/RTFD as plain text. Nil when neither yields any.
    private static func selectionText(_ pasteboard: UIPasteboard, types: [String], in set: IndexSet) -> String? {
        if conforms(types, to: .plainText) || conforms(types, to: .text),
           let s = firstValue(pasteboard, type: UTType.text.identifier, in: set) as? String,
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return s
        }
        for (ut, doc) in [(UTType.rtf, NSAttributedString.DocumentType.rtf), (.flatRTFD, .rtfd)] {
            if let id = types.first(where: { UTType($0)?.conforms(to: ut) == true }),
               let data = firstData(pasteboard, type: id, in: set),
               let a = try? NSAttributedString(data: data, options: [.documentType: doc], documentAttributes: nil),
               !a.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return a.string
            }
        }
        return nil
    }

    /// `public.file-url` as a URL, whichever form the pasteboard hands it back in.
    private static func fileURLValue(_ pasteboard: UIPasteboard, in set: IndexSet) -> URL? {
        switch firstValue(pasteboard, type: UTType.fileURL.identifier, in: set) {
        case let url as URL: return url.isFileURL ? url : nil
        case let data as Data:
            // UIPasteboard hands a file URL back as a binary plist (["file:///…", base]) or as the URL's bytes.
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
            let string = (plist as? [Any])?.first as? String ?? plist as? String ?? String(data: data, encoding: .utf8)
            return string.flatMap { URL(string: $0) }.flatMap { $0.isFileURL ? $0 : nil }
        case let string as String: return URL(string: string).flatMap { $0.isFileURL ? $0 : nil }
        default: return nil
        }
    }

    /// The source's name for item `index` (e.g. Files' "Report"), when it offers one.
    private static func suggestedName(_ pasteboard: UIPasteboard, at index: Int) -> String? {
        let providers = pasteboard.itemProviders
        return index < providers.count ? providers[index].suggestedName : nil
    }

    // MARK: - Helpers

    /// Returns true when any UTType identifier in `types` conforms to
    /// the target type. `UTType(_:)` returns nil for unknown
    /// identifiers, which we treat as non-conforming.
    private static func conforms(_ types: [String], to target: UTType) -> Bool {
        types.contains { UTType($0)?.conforms(to: target) == true }
    }

    private static func firstValue(_ pasteboard: UIPasteboard, type: String, in set: IndexSet) -> Any? {
        pasteboard.values(forPasteboardType: type, inItemSet: set)?.first
    }

    private static func firstData(_ pasteboard: UIPasteboard, type: String, in set: IndexSet) -> Data? {
        firstValue(pasteboard, type: type, in: set) as? Data
    }

    /// Writes pasteboard-materialized bytes into the temp directory so
    /// downstream paste handlers (`handlePastedVideo`, `handlePastedFile`)
    /// receive a stable file URL. The temp file is not tracked: iOS's
    /// tmp-dir reaper handles cleanup, and `persistMediaFiles` /
    /// `saveItemFile` both copy out (not move), so the handler's own
    /// temp-copy step still works against this URL without competing
    /// with the source. Returns nil on a write failure — caller falls
    /// through to the next classification branch (`.empty` in the worst
    /// case).
    /// live-13 (4): named after the item's real name when the source offers one (`suggestedName`), inside a fresh
    /// folder so names never collide — the document keeps that name; a bare `<UUID>.<ext>` read as random to T.
    private static func writeTempFile(data: Data, ext: String, name: String? = nil) -> URL? {
        var url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        if let real = DocumentNaming.realName(suggested: name, url: url) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            url = dir.appendingPathComponent(real.replacingOccurrences(of: "/", with: "-"))
        }
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Parses a string as an http/https URL only. Trims surrounding
    /// whitespace; rejects strings containing internal whitespace
    /// (multi-line paste of prose that happens to start with a URL
    /// stays as text). The scheme + host check delegates to
    /// `isWebURL` so the same web-link filter applies whether the URL
    /// arrived via `public.url` (path 1) or via string coercion
    /// (path 6).
    private static func parseHTTPURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        guard let url = URL(string: trimmed), isWebURL(url) else { return nil }
        return url
    }

    /// Web-link filter shared by path 1 (direct `public.url`) and
    /// path 6 (string-parsed URL). A URL classifies as `.url` only if
    /// it has an http or https scheme AND a non-empty host. Non-web
    /// URI schemes (`mailto:`, `tel:`, `sms:`, `airpad://`, etc.) and
    /// schemeless or host-less URLs fall through to `.text` — they're
    /// content, not "Paste link here" targets.
    private static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }
}
