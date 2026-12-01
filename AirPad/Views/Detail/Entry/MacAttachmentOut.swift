#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sweep 2c · 3.1 (ruling 4, B; `design-refs/sweep-2b/sheet-attachment-names.md` §5–6) — attachments leave AirPad under
/// their REAL names. Storage never changes (`nodes/<entry>/items/<id>.<ext>` stays as it is): every route out hands over
/// a COPY named by `AttachmentName`:
/// - **Save a Copy…** (⌘⇧R, the right-click and ··· menus; it replaced Reveal in Finder, T 11-26): asks where (the system
///   Save panel, Downloads first), saves the copy there, then shows it in the Finder.
/// - **Drag-out** to the Finder or another app: a file representation whose copy is made when the drop asks for it.
/// - Documents, photos, videos and voice notes all get both.
/// - A file iCloud hasn't downloaded yet: the copy is a coordinated read (it downloads first) and the item shows
///   "Downloading…" meanwhile.
/// The library is only ever READ here (the self-test hashes `items/` and `node.json` before and after every action).
struct MacOutFile: Equatable {
    enum Kind: String { case document, photo, video, voice }
    /// The attachment's own id (document / gallery item / voice item): the "Downloading…" badge's key.
    let id: String
    let kind: Kind
    let stored: URL
    /// The full file name that goes out (`AttachmentName.fileName`).
    let name: String
    var base: String { (name as NSString).deletingPathExtension }
    var type: UTType { UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }

    init(id: String, kind: Kind, stored: URL, base: String) {
        self.id = id; self.kind = kind; self.stored = stored
        self.name = AttachmentName.fileName(base, ext: stored.pathExtension,
                                            fallback: kind == .voice ? "Recording" : kind == .document ? "Document" : "Photo")
    }
}

/// Which attachments are being copied out of iCloud right now (the "Downloading…" badge reads it).
@MainActor @Observable
final class MacOutProgress {
    static let shared = MacOutProgress()
    var downloading: Set<String> = []
}

@MainActor
enum MacAttachmentOut {
    /// Staged named copies (APFS clones). Save a Copy removes its own once the panel closes; a drag's stays until the next
    /// launch (the receiver may read it after the drop returns) or until it is ten minutes old.
    nonisolated static let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AttachmentOut", isDirectory: true)

    /// Downloaded here = no download needed: not an iCloud file, or iCloud's copy is current.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return true }
        return v.ubiquitousItemDownloadingStatus == .current
    }

    /// The named copy, made from a coordinated read (a file iCloud evicted downloads first). nil when it can't be made —
    /// nothing goes out then; the stored file is never handed out instead.
    static func stage(_ f: MacOutFile) async -> URL? {
        #if DEBUG
        let slow = debugSlowDownload
        #else
        let slow = 0.0
        #endif
        let remote = slow > 0 || !isLocal(f.stored)
        if remote { MacOutProgress.shared.downloading.insert(f.id) }
        MacProofLog.note("3.1", "stage \(f.kind.rawValue) \(f.id): \(remote ? "downloading first" : "local")")
        let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(f.name)
        let stored = f.stored
        let failure: String? = await Task.detached(priority: .userInitiated) {
            purgeStale()
            if slow > 0 { try? await Task.sleep(nanoseconds: UInt64(slow * 1_000_000_000)) }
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
        MacOutProgress.shared.downloading.remove(f.id)
        if let failure {
            MacProofLog.note("3.1", "stage \(f.kind.rawValue) \(f.id) FAILED (\(failure)) — nothing goes out")
            return nil
        }
        return copy
    }

    /// Staged copies older than ten minutes (a drag's, a crashed Save) go; at launch all of them (`purgeAll`).
    nonisolated static func purgeStale(olderThan age: TimeInterval = 600) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for d in dirs where ((try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < cutoff {
            try? fm.removeItem(at: d)
        }
    }
    nonisolated static func purgeAll() { try? FileManager.default.removeItem(at: stagingRoot) }

    // MARK: Save a Copy…

    /// The user's real Downloads folder (the sandbox's own `Downloads` is a link inside the container; the Save panel runs
    /// outside the sandbox and starts in the real one).
    nonisolated static var downloadsFolder: URL {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    /// ⌘⇧R / "Save a Copy…": the named copy → the Save panel (Downloads first) → the saved copy shown in the Finder.
    @discardableResult
    static func saveCopy(_ f: MacOutFile) -> Task<URL?, Never> {
        Task { @MainActor in
            guard let staged = await stage(f) else { return nil }
            #if DEBUG
            // Self-test: the panel's job (copy into the chosen folder) done directly into a scratch folder; no Finder.
            if let dest = debugDestination {
                let fm = FileManager.default
                let name = AttachmentName.unique(f.name) { fm.fileExists(atPath: dest.appendingPathComponent($0).path) }
                let out = dest.appendingPathComponent(name)
                let ok = (try? fm.copyItem(at: staged, to: out)) != nil
                try? fm.removeItem(at: staged.deletingLastPathComponent())
                debugLastSaved = ok ? out : nil
                return ok ? out : nil
            }
            #endif
            present(staged: staged, file: f)
            return nil
        }
    }

    private static var pickerDelegate: SavePanelDelegate?

    private static func present(staged: URL, file f: MacOutFile) {
        guard let host = presenter() else {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            MacProofLog.note("3.1", "save a copy: no window to present the panel from")
            return
        }
        let picker = UIDocumentPickerViewController(forExporting: [staged], asCopy: true)
        picker.directoryURL = downloadsFolder
        picker.shouldShowFileExtensions = true
        let d = SavePanelDelegate(staged: staged, kind: f.kind, id: f.id)
        pickerDelegate = d
        picker.delegate = d
        #if DEBUG
        debugLastPicker = picker
        #endif
        host.present(picker, animated: true)
        MacProofLog.note("3.1", "save a copy: panel open (\(f.kind.rawValue) \(f.id), Downloads first)")
    }

    /// The window's frontmost view controller (a sheet's, if one is up).
    static func presenter() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var vc = (windows.first(where: \.isKeyWindow) ?? windows.first(where: { $0.windowLevel == .normal }))?.rootViewController
        while let p = vc?.presentedViewController, !p.isBeingDismissed { vc = p }
        return vc
    }

    private final class SavePanelDelegate: NSObject, UIDocumentPickerDelegate {
        let staged: URL, kind: MacOutFile.Kind, id: String
        init(staged: URL, kind: MacOutFile.Kind, id: String) { self.staged = staged; self.kind = kind; self.id = id }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            MainActor.assumeIsolated {
                if let u = urls.first {
                    let scoped = u.startAccessingSecurityScopedResource()
                    MacDocumentActions.reveal(u)
                    if scoped { u.stopAccessingSecurityScopedResource() }
                    MacProofLog.note("3.1", "save a copy: saved \(kind.rawValue) \(id), shown in the Finder")
                }
                done()
            }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            MainActor.assumeIsolated {
                MacProofLog.note("3.1", "save a copy: cancelled")
                done()
            }
        }
        @MainActor private func done() {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            if MacAttachmentOut.pickerDelegate === self { MacAttachmentOut.pickerDelegate = nil }
        }
    }

    // MARK: Drag-out

    /// What a drag of the attachment carries: one file under its real name, copied (and downloaded first if need be) only
    /// when the drop asks for it. `suggestedName` is the WHOLE name, extension included: given only "IMG_4012" the
    /// receiver names the file by the type's preferred extension ("IMG_4012.jpeg" for a stored .jpg — the self-test's
    /// first run caught it); given "IMG_4012.jpg" it keeps it.
    nonisolated static func itemProvider(_ f: MacOutFile) -> NSItemProvider {
        let p = NSItemProvider()
        p.suggestedName = f.name
        p.registerFileRepresentation(for: f.type, visibility: .all, openInPlace: false) { done in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                MacProofLog.note("3.1", "drag-out: the drop asks for \(f.kind.rawValue) \(f.id)")
                if let u = await stage(f) { done(u, false, nil) } else { done(nil, false, CocoaError(.fileReadUnknown)) }
                progress.completedUnitCount = 1
            }
            return progress
        }
        return p
    }

    /// An attachment drag started in this app (the in-app drop targets don't import it a second time: dropping a photo
    /// back on its own entry would otherwise copy it). Cleared when no mouse button is held.
    static var outgoingDrag: String?
    static func noteDragBegan(_ f: MacOutFile) {
        outgoingDrag = f.id
        MacProofLog.note("3.1", "drag-out began \(f.kind.rawValue) \(f.id)")
        DropHighlightWatchdog.watch("attachmentOut") { MacAttachmentOut.outgoingDrag = nil }
    }

    #if DEBUG
    /// Self-test hooks (DEBUG only; an App Store archive has none).
    static var debugDestination: URL?
    static var debugLastSaved: URL?
    static var debugSlowDownload: Double = 0
    static weak var debugLastPicker: UIDocumentPickerViewController?
    #endif
}

// MARK: - The views' half: the "Downloading…" badge and the drag

/// "Downloading…" over an attachment while its copy waits for iCloud.
struct MacDownloadingBadge: ViewModifier {
    let id: String?
    @State private var progress = MacOutProgress.shared
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) {
            if let id, progress.downloading.contains(id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Downloading…").font(.system(size: 11, weight: .medium)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(AppearancePalette.bgElevated.opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(AppearancePalette.ink.opacity(0.15), lineWidth: 0.5))
                .padding(8)
                .allowsHitTesting(false)
                .accessibilityIdentifier("attachmentDownloading-\(id)")
                .transition(.opacity)
            }
        }
    }
}

/// Sweep 2c · 6 fix (SF2) — dragging an attachment out to the Finder proved unreliable on Catalyst (block 2, 2c-31 D1:
/// the Finder asked twice, nothing landed), so Save a Copy (⌘⇧R) stands alone: the drag-out is behind a Mac feel switch,
/// off by default. An App Store build has no switch and reads none: no drag-out. (The 3.3 item drag for merging is the
/// name row's / an open note's chevron's, `MacItemDragSource`: not this.)
enum MacDragOut {
    #if DEBUG
    /// `-VerifierFixSelfTest`: attachment views built with the drag-out armed / not, since the last reset.
    @MainActor static var armed = 0, unarmed = 0
    @MainActor static func debugBuilt(_ on: Bool) { if on { armed += 1 } else { unarmed += 1 } }
    #endif
    static let key = "macFeelDragOut"
    static var on: Bool {
        #if DEBUG || DEVSWITCHES
        return UserDefaults.standard.bool(forKey: key)
        #else
        return false
        #endif
    }
}

/// 3.1 — the item drags out as a named file (`file` nil = not resolved yet: nothing lifts), only with the switch on.
private struct MacAttachmentDragOut: ViewModifier {
    let file: MacOutFile?
    #if DEBUG || DEVSWITCHES
    @AppStorage(MacDragOut.key) private var on = false
    #else
    private let on = false
    #endif
    func body(content: Content) -> some View {
        #if DEBUG
        let _ = MacDragOut.debugBuilt(on)
        #endif
        if on {
            content.onDrag {
                guard let file else { return NSItemProvider() }
                MacAttachmentOut.noteDragBegan(file)
                return MacAttachmentOut.itemProvider(file)
            }
        } else {
            content
        }
    }
}

extension View {
    /// 3.1 — "Downloading…" while a copy waits for iCloud; the drag-out as a named file only with `MacDragOut` on.
    func macAttachmentOut(_ file: MacOutFile?, id: String?) -> some View {
        modifier(MacDownloadingBadge(id: id))
            .modifier(MacAttachmentDragOut(file: file))
    }
}
#endif
