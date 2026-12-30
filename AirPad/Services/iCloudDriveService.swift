import Foundation
import UIKit
#if DEBUG
import AVFoundation
#endif

/// Handles all read/write operations for AirPad's iCloud Drive storage.
/// Falls back to the local Documents directory when iCloud is unavailable.
actor iCloudDriveService {

    private let containerIdentifier = "iCloud.com.doctorpresident.airpad"

    private var rootURL: URL?

    /// True when storage is available (iCloud or local fallback).
    private(set) var isAvailable = false

    /// True when operating on the local Documents directory instead of iCloud.
    private(set) var usingLocalFallback = false

    // MARK: - Setup

    func setup() async {
        #if PHONEBENCH
        // 2d · stage 7 · 7.3 — the "Map Bench" phone app (scripts/map/phone/build_bench.sh): ALWAYS its own scratch, with or
        // without launch arguments; the iCloud container is never resolved (the re-signed bench has no iCloud entitlement
        // either). Seeded with the Sample Library on its first launch (the empty-install seed). No fallback to anything else.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let root = caches.appendingPathComponent("AirPadBenchScratch")
            if (try? FileManager.default.createDirectory(at: root.appendingPathComponent("nodes"), withIntermediateDirectories: true)) != nil {
                rootURL = root; isAvailable = true; usingLocalFallback = false
            }
        }
        return
        #endif
        #if PANBENCH && !DEBUG
        // 1.1-C (C8) — the phone bench (Release + PANBENCH) runs on the Sample Library scratch, never the real Library.
        if ProcessInfo.processInfo.arguments.contains("-UITestLibrary"),
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let root = caches.appendingPathComponent("AirPadBenchScratch")
            if (try? FileManager.default.createDirectory(at: root.appendingPathComponent("nodes"), withIntermediateDirectories: true)) != nil {
                rootURL = root; isAvailable = true; usingLocalFallback = false
                return
            }
        }
        #endif
        #if DEBUG
        // Device-safety for the Stage 5.1 -FieldFixtureNode visual check: root
        // at a THROWAWAY local scratch dir so the twelve-kind fixture (and any
        // derived write a background pass makes over it — saveNode, saveCard,
        // saveCorpusIndex, …) can NEVER reach the real iCloud corpus. Every I/O
        // in this actor flows through `requireRoot()`, so redirecting the root
        // is a single, total isolation point; the real container is not even
        // resolved in this mode. See `CorpusStore.load`'s injection.
        if ProcessInfo.processInfo.arguments.contains("-FieldFixtureNode"),
           trySetupFieldFixtureScratch() {
            return
        }
        // Brief N §2 — demo the sample-library seed against a THROWAWAY scratch
        // container that NEVER touches the real iCloud corpus. The scratch starts
        // empty, so the normal seed path in `CorpusStore.load()` fires and the app
        // runs against the seeded sample. It PERSISTS across relaunch (so the
        // marker / Remove / no-re-seed cycle is real); delete the app to reset.
        if ProcessInfo.processInfo.arguments.contains("-SampleSeedDemo"),
           trySetupSampleDemoScratch() {
            return
        }
        // Mac batch B1e — `-TwoDeviceRoot <abs path>` (ahead of -UITestLibrary, which the harness passes only to skip the
        // Sample Library seed): root DIRECTLY at a shared scratch folder (no copy), so two app
        // instances (two Simulators, or a Simulator and the isolated Mac copy) edit ONE library, with the harness's
        // stand-in for iCloud between their replicas. Never the real container.
        if let shared = UserDefaults.standard.string(forKey: "TwoDeviceRoot"), shared.hasPrefix("/"),
           !shared.contains("Mobile Documents"), !shared.contains("CloudDocs") {
            let root = URL(fileURLWithPath: shared)
            if (try? FileManager.default.createDirectory(at: root.appendingPathComponent("nodes"), withIntermediateDirectories: true)) != nil {
                rootURL = root; isAvailable = true; usingLocalFallback = false
                print("[Sync] -TwoDeviceRoot \(shared) (device \(SyncDevice.id) \(SyncDevice.label))")
                return
            }
        }
        // UI-first rule (SCHEMA.md §Briefs, 2026-10-01) — `-UITestLibrary` roots at an ISOLATED, EMPTY
        // scratch so device XCUITests never create entries in T's real Library. No sample seed (see
        // `seedSampleLibraryIfNeeded`), wiped clean each launch. Single total isolation point, like the
        // other scratch roots: the real container is never resolved in this mode.
        if ProcessInfo.processInfo.arguments.contains("-UITestLibrary"),
           trySetupUITestScratch() {
            return
        }
        // Brief Y Part D — `-CorpusFixture <path>`: root at a COPY of the directory
        // at <path> (a read-only clone of T's real corpus). Every write lands in a
        // throwaway scratch, NEVER back to <path> and NEVER to iCloud — so CC can run
        // retrieval / Map / Dashboard checks against real data on the Mac. The value
        // is read from the argument domain (`-CorpusFixture /abs/path`).
        if let fixture = UserDefaults.standard.string(forKey: "CorpusFixture"),
           !fixture.trimmingCharacters(in: .whitespaces).isEmpty,
           trySetupCorpusFixture(source: fixture) {
            return
        }
        #endif
        if await trySetupICloud() { return }
        trySetupLocalFallback()
    }

    #if DEBUG
    /// Brief Y Part D — root at a COPY of `source` (a real-corpus clone). Copied into
    /// a scratch ONCE (reused across launches so a large corpus isn't re-copied each
    /// time); to refresh, delete the scratch. Writes land only in the scratch — the
    /// source clone and iCloud are never touched. `usingLocalFallback=false` so no
    /// banner clouds the fixture (it's a faithful stand-in for the real container).
    private func trySetupCorpusFixture(source: String) -> Bool {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let root = caches.appendingPathComponent("AirPadCorpusFixtureScratch")
        let src = URL(fileURLWithPath: (source as NSString).expandingTildeInPath)
        let srcNodes = src.appendingPathComponent("nodes")
        guard fm.fileExists(atPath: srcNodes.path) else {
            print("[CorpusFixture] source has no nodes/ dir: \(src.path)")
            return false
        }
        // Brief BU — REFRESH ON SOURCE CHANGE (the fixture-clone Medical-node drop). The scratch
        // is copied ONCE and reused so a large corpus isn't re-copied every launch — but a reused
        // scratch goes STALE when the -CorpusFixture SOURCE changes (a new clone path, or entries
        // added/removed at the same path). The old code (`if !exists { copy }`) then silently rooted
        // at the OLD copy: the gauntlet ran against a 406-node scratch cloned from a *different*
        // fixture, MISSING 52 entries incl. BJ's Medical node 038820A3, so case 1 could never route.
        // Fix: stamp the scratch with a source signature (path + node-dir count) and RE-COPY whenever
        // it doesn't match, so the fixture ALWAYS reflects the requested source. The stale-scratch
        // state can no longer persist. (Pass `-CorpusFixtureFresh` to force a rebuild regardless.)
        //
        // ★ CONCURRENCY: CorpusStore and ChatStore each own a SEPARATE iCloudDriveService instance and
        // both call setup() at launch — two actors, so they DON'T serialize and race on this shared
        // path. A naive remove-then-copy hits NSCocoa 516 ("item already exists") and one racer falls
        // through to the local fallback (non-deterministic rooting). So build a FRESH copy in a
        // per-launch STAGING dir and swap it in atomically; whoever finishes last wins with a COMPLETE
        // tree, and a loser discards its staging. The swap is the only cross-instance mutation of `root`.
        let marker = root.appendingPathComponent(".fixture-source")
        let srcCount = (try? fm.contentsOfDirectory(atPath: srcNodes.path))?.count ?? -1
        let signature = "\(src.standardizedFileURL.path)\n\(srcCount)"
        let forceFresh = ProcessInfo.processInfo.arguments.contains("-CorpusFixtureFresh")
        func upToDate() -> Bool {
            guard !forceFresh, fm.fileExists(atPath: root.path) else { return false }
            return ((try? String(contentsOf: marker, encoding: .utf8)) ?? "") == signature
        }
        if !upToDate() {
            let staging = caches.appendingPathComponent("AirPadCorpusFixtureScratch.staging-\(ProcessInfo.processInfo.globallyUniqueString)")
            do {
                try? fm.removeItem(at: staging)
                try fm.copyItem(at: src, to: staging)
                try? Data(signature.utf8).write(to: staging.appendingPathComponent(".fixture-source"), options: .atomic)
                if fm.fileExists(atPath: root.path) {
                    _ = try fm.replaceItemAt(root, withItemAt: staging) // atomic dir swap
                } else {
                    do { try fm.moveItem(at: staging, to: root) }
                    catch let moveError { // lost the race: another instance created root first — use theirs
                        try? fm.removeItem(at: staging)
                        if !fm.fileExists(atPath: root.path) { throw moveError }
                    }
                }
                print("[CorpusFixture] refreshed scratch from \(src.path) (source nodes=\(srcCount))")
            } catch {
                try? fm.removeItem(at: staging)
                // A refresh failure is only fatal if there is no usable scratch at all.
                guard fm.fileExists(atPath: root.appendingPathComponent("nodes").path) else {
                    print("[CorpusFixture] setup error (no usable scratch): \(error)")
                    return false
                }
                print("[CorpusFixture] refresh error, using existing scratch: \(error)")
            }
        }
        guard fm.fileExists(atPath: root.appendingPathComponent("nodes").path) else {
            print("[CorpusFixture] scratch has no nodes/ after setup")
            return false
        }
        rootURL = root
        isAvailable = true
        usingLocalFallback = false
        print("[CorpusFixture] rooted at scratch copy of \(src.path) (source nodes=\(srcCount))")
        return true
    }

    private func trySetupFieldFixtureScratch() -> Bool {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let root = caches.appendingPathComponent("AirPadFieldFixtureScratch")
        do {
            // Start clean each launch so the injected fixture is the ONLY node
            // and never accumulates / duplicates against a prior scratch run.
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("nodes"),
                withIntermediateDirectories: true
            )
            rootURL = root
            isAvailable = true
            usingLocalFallback = true
            return true
        } catch {
            return false
        }
    }

    /// Brief N §2 — throwaway scratch container for `-SampleSeedDemo`. ★ WIPED CLEAN on EVERY
    /// launch (2026-09-18 fix), like the field-fixture scratch: it is a preview of the CURRENT
    /// bundle, so it must always start empty and re-seed. The earlier persist-across-launch design
    /// let a stale marker + old placeholder seed survive a bundle update, so the seeder correctly
    /// refused to re-seed and the demo showed old content. Wiping every launch removes the trap —
    /// each `-SampleSeedDemo` run seeds the bundle as shipped. (Trade-off: the marker → Remove →
    /// no-re-seed cycle is no longer demoable HERE; test that on a real fresh Simulator install.)
    /// Never touches iCloud.
    private func trySetupSampleDemoScratch() -> Bool {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let root = caches.appendingPathComponent("AirPadSampleDemoScratch")
        do {
            // Start clean each launch so the demo always reflects the current bundle — never a
            // stale prior seed whose marker would block re-seeding. Librarian rebuild (s52) — ONCE per process, as
            // the UI-test scratch does: ChatStore runs setup() when the first chat is saved, and that second wipe
            // deleted the seeded library under the running app (a second question read 75, then 4 of 210 entries).
            _ = Self.sampleDemoScratchWipe
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("nodes"),
                withIntermediateDirectories: true
            )
            rootURL = root
            isAvailable = true
            // Report NOT-fallback so `-SampleSeedDemo` is a faithful first-run PREVIEW: the
            // "iCloud unavailable — saving locally" banner is driven by `usingLocalFallback`, and a
            // real first-run user WITH iCloud never sees it (trySetupICloud sets it false). The scratch
            // is local, but flagging it would show a banner a real iCloud user won't. Cosmetic only —
            // `usingLocalFallback`/`iCloudUnavailable` gate nothing but that banner + a debug print.
            usingLocalFallback = false
            return true
        } catch {
            return false
        }
    }

    /// `-SampleSeedDemo`'s per-launch wipe, once per process (a `static let` initialiser runs exactly once).
    private static let sampleDemoScratchWipe: Void = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("AirPadSampleDemoScratch"))
    }()

    /// A `static let` initialiser runs exactly once, and a concurrent second caller waits for it to finish.
    private static let uiTestScratchFreshWipe: Void = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("AirPadUITestScratch"))
    }()

    /// UI-first rule — an ISOLATED scratch container for device XCUITests (`-UITestLibrary`), so a
    /// real-UI test run never writes into T's Library. Writes land only here; the real/iCloud container
    /// is never resolved; no sample seed (gated in `CorpusStore.seedSampleLibraryIfNeeded`). It PERSISTS
    /// across launches ON PURPOSE — the tests cold-relaunch to reopen the just-committed entry, so
    /// wiping per launch would delete it. Pass `-UITestLibraryFresh` to start empty (a session's first
    /// launch); it's a throwaway caches dir, so the OS reclaims it and app-delete resets it.
    private func trySetupUITestScratch() -> Bool {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let root = caches.appendingPathComponent("AirPadUITestScratch")
        do {
            // Arc A — wipe ONCE per process. CorpusStore and ChatStore each own a service and both run
            // setup(); the second wipe deleted the scratch under the capture node's first save (a blank
            // Quick Capture on a cold `-EntryQuikCapture` launch — harness-only, not the device path).
            if ProcessInfo.processInfo.arguments.contains("-UITestLibraryFresh") { _ = Self.uiTestScratchFreshWipe }
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("nodes"),
                withIntermediateDirectories: true
            )
            rootURL = root
            isAvailable = true
            usingLocalFallback = false   // cosmetic only (no "saving locally" banner during tests)
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedChats") { Self.seedUITestChats(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedVoiceEntry") { Self.seedUITestVoiceEntry(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedHeroEntries") { Self.seedUITestHeroEntries(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedDocumentEntries") { Self.seedUITestDocumentEntries(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedPhotoEntries") { Self.seedUITestPhotoEntries(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedLongChat") { Self.seedUITestLongChat(root) }
            if let spec = UserDefaults.standard.string(forKey: "UITestSeedScrollChat") { Self.seedUITestScrollChat(root, spec: spec) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedManyDocuments") { Self.seedUITestManyDocuments(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedDeclineEntry") { Self.seedUITestDeclineEntry(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedCardShowcase") { Self.seedUITestCardShowcase(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedMarkupShowcase") { Self.seedUITestMarkupShowcase(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedFadeShowcase") { Self.seedUITestFadeShowcase(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedPerfLibrary") { Self.seedUITestPerfLibrary(root) }
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedRealisticLibrary") { Self.seedUITestRealisticLibrary(root) }   // sweep 2b 0.2
            if ProcessInfo.processInfo.arguments.contains("-UITestSeedBenchNotes") { LibrarianBench.seedNotes(root) }   // sweep 2a
            return true
        } catch {
            return false
        }
    }

    /// CH-B — `-UITestSeedChats` (with `-UITestLibraryFresh`): the Chats-list XCUITests' precondition, written into
    /// the scratch so they don't depend on chats an earlier run left there (the Quick Capture matrix's fresh wipe
    /// removed them, so the rows passed or failed by test ORDER). One chat titled "What connections…" and one entry
    /// to pin it to. Only when absent, so a test that renames or pins sees its own change on a relaunch.
    private static func seedUITestChats(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let chatsURL = root.appendingPathComponent("chats.json")
        if !FileManager.default.fileExists(atPath: chatsURL.path) {
            let q = "What connections do you find between my ideas?"
            let chat = Chat(id: UUID(), title: q, createdAt: now, updatedAt: now, messages: [
                ChatSession.Message(role: .user, text: q),
                // live-28 (3) — the answer cites the seeded entry, so the Chat view's citation tap has something to open.
                ChatSession.Message(role: .assistant, text: "A seeded answer for the Chats-list tests [1].",
                                    citations: [.init(index: 1, nodeID: "uitest-seed-entry", title: "Seeded entry",
                                                      snippet: "An entry to pin a chat to.")])
            ])
            try? JSONEncoder.airPad.encode([chat]).write(to: chatsURL, options: .atomic)
        }
        let nodeDir = root.appendingPathComponent("nodes/uitest-seed-entry")
        if !FileManager.default.fileExists(atPath: nodeDir.path) {
            let node = Node(id: "uitest-seed-entry", createdAt: now, updatedAt: now,
                            title: "Seeded entry", summary: "An entry to pin a chat to.", tags: [], entrySchemaVersion: 1)
            try? FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
            try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
        }
    }
    #endif

    #if DEBUG
    /// Arc B renders — `-UITestSeedVoiceEntry`: one entry holding a Voice item (a generated, speech-shaped tone so
    /// the waveform has peaks; a synthetic transcript) and a note, so the transcript flow can be rendered and
    /// recorded headlessly. Written only when absent. Synthetic content only.
    private static func seedUITestVoiceEntry(_ root: URL) {
        let nodeID = "uitest-voice-entry", audioID = "uitest-voice-audio", noteID = "uitest-voice-note"
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        guard !FileManager.default.fileExists(atPath: nodeDir.path) else { return }
        try? FileManager.default.createDirectory(at: nodeDir.appendingPathComponent("items"), withIntermediateDirectories: true)
        let seconds = 9.0
        writeSpeechShapedTone(to: nodeDir.appendingPathComponent("items/\(audioID).m4a"), seconds: seconds)
        let now = Date(timeIntervalSince1970: 1_760_300_000)
        let transcript = "Pick up the prints from the lab on Thursday, and ask whether they can rescan the second roll at a higher resolution."
        var voice = NodeItem.audio(itemID: audioID, file: "items/\(audioID).m4a", transcript: transcript, duration: seconds)
        voice.displayName = "Voice"; voice.isExpanded = true; voice.updatedAt = now
        let note = NodeItem(id: noteID, type: .text, createdAt: now, content: "Darkroom list\nFixer, stop bath, two boxes of paper.",
                            displayName: nil, isExpanded: true, updatedAt: now)
        let node = Node(id: nodeID, createdAt: now, updatedAt: now, title: "Film lab errands",
                        summary: "Prints to collect and a rescan to ask about.", tags: [],
                        items: [voice, note], entrySchemaVersion: 1)
        try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
    }

    /// live-14/16 — `-UITestSeedHeroEntries`: entries with photos for the no-flash rows (`HeroHeaderFlash`):
    ///   - `uitest-hero-large`: a LARGE photo-sized hero (6000×4500, busy, so its decode takes real time, as T's big
    ///     photos do);
    ///   - `uitest-hero-small`: a small hero (400×300);
    ///   - `uitest-gallery-31`: a 31-photo gallery (2400×1800 each), its first photo also the hero.
    /// Synthetic pixels only. Each entry is written only when its `node.json` (written LAST) is absent, so a launch killed
    /// mid-seed redoes the entry instead of leaving it without a `node.json`.
    private static func seedUITestHeroEntries(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_300_000)
        func write(_ node: Node, _ nodeDir: URL) {
            try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
        }
        for (id, w, h, title) in [("uitest-hero-large", 6000, 4500, "Harbour wall at low tide"),
                                  ("uitest-hero-small", 400, 300, "Shelf of jars")] {
            let nodeDir = root.appendingPathComponent("nodes/\(id)")
            guard !FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent("node.json").path) else { continue }
            try? FileManager.default.createDirectory(at: nodeDir.appendingPathComponent("items"), withIntermediateDirectories: true)
            let cover = "items/cover-\(id).jpg"
            try? syntheticPhotoJPEG(width: w, height: h, seed: 0x9E3779B97F4A7C15).write(to: nodeDir.appendingPathComponent(cover), options: .atomic)
            let note = NodeItem(id: id + "-note", type: .text, createdAt: now, content: "A synthetic photo entry.",
                                displayName: nil, isExpanded: true, updatedAt: now)
            var node = Node(id: id, createdAt: now, updatedAt: now, title: title, summary: "A synthetic hero entry.", tags: [],
                            items: [note], entrySchemaVersion: 1)
            node.coverImageRelativePath = cover
            write(node, nodeDir)
        }
        let gid = "uitest-gallery-31"
        let gDir = root.appendingPathComponent("nodes/\(gid)")
        if !FileManager.default.fileExists(atPath: gDir.appendingPathComponent("node.json").path) {
            try? FileManager.default.createDirectory(at: gDir.appendingPathComponent("items"), withIntermediateDirectories: true)
            let media: [GalleryItem] = (0..<31).map { i in
                let file = "items/\(gid)-g\(String(format: "%02d", i)).jpg"
                try? syntheticPhotoJPEG(width: 2400, height: 1800, seed: 0xD1B54A32D192ED03 &+ UInt64(i))
                    .write(to: gDir.appendingPathComponent(file), options: .atomic)
                return GalleryItem(id: "\(gid)-g\(String(format: "%02d", i))", mediaType: .image, file: file,
                                   aspectRatio: 4.0 / 3.0, capturedAt: now)
            }
            var gallery = NodeItem(id: gid + "-media", type: .imageVideo, createdAt: now)
            gallery.displayName = "Contact sheet"
            gallery.mediaItems = media
            gallery.isExpanded = true
            var node = Node(id: gid, createdAt: now, updatedAt: now, title: "Thirty-one tide pools",
                            summary: "A synthetic gallery entry.", tags: [], items: [gallery], entrySchemaVersion: 1)
            node.coverImageRelativePath = media[0].file
            write(node, gDir)
        }
    }

    /// live-17 — `-UITestSeedDocumentEntries`: documents stored the way an import stores them, under UUID file names
    /// (`items/<UUID>.<ext>`), for the `DocumentHandoffName` rows. T saw "F1062A75-5970-…" as the viewer's title.
    ///   - `uitest-doc-single`: one PDF whose real name is "Harbour Survey Notes.pdf" (its PDF Title metadata says
    ///     something else, so the real name must win);
    ///   - `uitest-doc-gallery`: two documents — an HTML page with no real name (shown by its `<title>`, "Tide Table
    ///     Primer") and a PDF named "Mooring Checklist.pdf".
    /// Synthetic content only. Written only when its `node.json` (written last) is absent.
    private static func seedUITestDocumentEntries(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_300_000)
        func pdf(_ lines: [String], title: String) -> Data {
            let format = UIGraphicsPDFRendererFormat()
            format.documentInfo = [kCGPDFContextTitle as String: title]
            return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792), format: format).pdfData { ctx in
                ctx.beginPage()
                for (i, line) in lines.enumerated() {
                    (line as NSString).draw(at: CGPoint(x: 72, y: 72 + 28 * i),
                                            withAttributes: [.font: UIFont.systemFont(ofSize: i == 0 ? 22 : 14)])
                }
            }
        }
        func doc(_ id: String, _ ext: String, _ name: String, _ title: String?, _ data: Data, in dir: URL) -> DocumentItem {
            try? data.write(to: dir.appendingPathComponent("items/\(id).\(ext)"), options: .atomic)
            return DocumentItem(id: id, filePath: "items/\(id).\(ext)", fileName: name, fileType: ext, documentTitle: title,
                                extractedText: nil, thumbnailFile: nil, pageCount: nil, wordCount: nil, capturedAt: now)
        }
        let entries: [(String, String, [(String, String, String, String?, Data)])] = [
            ("uitest-doc-single", "Harbour survey", [
                ("F1062A75-5970-4E1B-9C3A-2B7D51C0A001", "pdf", "Harbour Survey Notes.pdf", nil,
                 pdf(["Harbour Survey Notes", "Soundings taken at the north wall, three tides.",
                      "Silt depth rising near the slipway."], title: "HS-draft-2"))]),
            ("uitest-doc-gallery", "Mooring prep", [
                ("C4BDC027-DC8E-4F7A-8E21-6A0B3D9E0002", "html", "", "Tide Table Primer",
                 Data("<html><head><title>Tide Table Primer</title></head><body><h1>Tide Table Primer</h1><p>How to read high and low water times for a small harbour.</p></body></html>".utf8)),
                ("9B2E4D61-0C7A-4B85-A3F9-1E6D2C8B0003", "pdf", "Mooring Checklist.pdf", nil,
                 pdf(["Mooring Checklist", "Check the chain, the shackle pin and the swivel."], title: "MC"))]),
        ]
        for (nodeID, title, docs) in entries {
            let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
            guard !FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent("node.json").path) else { continue }
            try? FileManager.default.createDirectory(at: nodeDir.appendingPathComponent("items"), withIntermediateDirectories: true)
            let items = docs.map { doc($0.0, $0.1, $0.2, $0.3, $0.4, in: nodeDir) }
            var entry = NodeItem(id: nodeID + "-docs", type: .document, createdAt: now, file: items[0].filePath,
                                 displayName: items.count >= 2 ? "Documents" : nil, isExpanded: true, updatedAt: now,
                                 documentItems: items)
            entry.documentViewMode = items.count >= 2 ? .carousel : nil
            let node = Node(id: nodeID, createdAt: now, updatedAt: now, title: title, summary: "A synthetic document entry.",
                            tags: [], items: [entry], entrySchemaVersion: 4)
            try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
        }
    }

    /// live-19 (3d) — `-UITestSeedManyDocuments`: one entry (`uitest-doc-many`) holding 14 small synthetic PDFs in the
    /// document carousel, so paging it crosses the lazy window (`PagedRestGeometry`). Written only when absent.
    private static func seedUITestManyDocuments(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_300_000)
        let nodeID = "uitest-doc-many"
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        guard !FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent("node.json").path) else { return }
        try? FileManager.default.createDirectory(at: nodeDir.appendingPathComponent("items"), withIntermediateDirectories: true)
        let items: [DocumentItem] = (1...14).map { i in
            let id = String(format: "D0C5A11E-0000-4000-8000-%012d", i)
            let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
                ctx.beginPage()
                ("Tide log \(i)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 22)])
            }
            try? data.write(to: nodeDir.appendingPathComponent("items/\(id).pdf"), options: .atomic)
            return DocumentItem(id: id, filePath: "items/\(id).pdf", fileName: "Tide log \(i).pdf", fileType: "pdf",
                                documentTitle: nil, extractedText: nil, thumbnailFile: nil, pageCount: nil, wordCount: nil,
                                capturedAt: now)
        }
        var entry = NodeItem(id: nodeID + "-docs", type: .document, createdAt: now, file: items[0].filePath,
                             displayName: "Documents", isExpanded: true, updatedAt: now, documentItems: items)
        entry.documentViewMode = .carousel
        let node = Node(id: nodeID, createdAt: now, updatedAt: now, title: "Fourteen tide logs", summary: "A synthetic document entry.",
                        tags: [], items: [entry], entrySchemaVersion: 4)
        try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
    }

    /// live-20 (1) — `-UITestSeedDeclineEntry`: one untitled typed entry about a clinic follow-up (adult, non-graphic,
    /// synthetic), for `AppleDeclineSheet`: with `-StubAppleDeclines YES` Apple Intelligence declines to name it.
    private static func seedUITestDeclineEntry(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_400_000)
        let nodeID = "uitest-decline-entry"
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        guard !FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent("node.json").path) else { return }
        try? FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        let text = NodeItem(id: nodeID + "-text", type: .text, createdAt: now,
                            content: "Clinic follow-up today. The STI panel came back negative; the nurse said to retest in three months with a new partner.")
        let node = Node(id: nodeID, createdAt: now, updatedAt: now, title: "", summary: "", tags: [], items: [text], entrySchemaVersion: 4)
        try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
    }

    /// live-19 (3a) — `-UITestSeedLongChat`: one 80-message synthetic chat ("Long synthetic chat"), long enough that its
    /// early turns sit in the transcript's lazy history and its last answer starts far below the first screen. The last
    /// answer ends "…the end of the long chat." (`ScrollToLanding` checks it's on screen when the chat opens).
    private static func seedUITestLongChat(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        var messages: [ChatSession.Message] = []
        for i in 1...40 {
            messages.append(ChatSession.Message(role: .user, text: "Synthetic question \(i): what did the tide tables say about week \(i)?"))
            let para = "Week \(i) had two high waters a day at the north wall, with the spring tide arriving mid-week and the neap at the end. "
            messages.append(ChatSession.Message(role: .assistant,
                text: String(repeating: para, count: 4) + (i == 40 ? "This is the end of the long chat." : "")))
        }
        let chat = Chat(id: UUID(), title: "Long synthetic chat", createdAt: now, updatedAt: now, messages: messages)
        try? JSONEncoder.airPad.encode([chat]).write(to: root.appendingPathComponent("chats.json"), options: .atomic)
    }

    /// live-29 (C1) — `-UITestSeedScrollChat "<messages>[:table,prov,sources,dated,divider]"`: ONE synthetic chat
    /// ("Scroll chat <n>") of exactly <messages> messages (user / assistant alternating), for the scroll-to-the-end
    /// rows. Elements on request: `table` = a 46-row Markdown table in the second-to-last answer; `prov` = a provenance
    /// caption on every answer; `divider` = the model switches mid-chat ("Switched to …"); `sources` = web citations
    /// (a "Show n sources" box) on every answer; `dated` = the dated general-knowledge line on the last answer. The last
    /// answer ends "END OF SCROLL CHAT." Synthetic text only.
    private static func seedUITestScrollChat(_ root: URL, spec: String) {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        let n = max(2, Int(parts.first ?? "10") ?? 10)
        let f = Set((parts.count > 1 ? parts[1] : "").split(separator: ",").map(String.init))
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        var messages: [ChatSession.Message] = []
        let turns = n / 2
        for i in 1...turns {
            messages.append(ChatSession.Message(role: .user, text: "Scroll question \(i): what did the harbour log say about week \(i)?"))
            var text = "Week \(i) had two high waters a day at the north wall, with the spring tide mid-week and the neap at the end. "
                + "The harbour master logged the moorings, the dredger's hours and the ferry's delays. "
                + "The slipway was closed for two mornings while the crane was serviced."
            if f.contains("sources") { text += " The log agrees with the tide table [1] and the notice to mariners [2]." }
            if f.contains("table") && i == turns - 1 {
                text += "\n\n| # | Keeper | Years | Living? |\n|---|---|---|---|\n"
                    + (1...46).map { "| \($0) | Keeper \($0) | \(1780 + $0)–\(1830 + $0) | No |" }.joined(separator: "\n")
            }
            if i == turns { text += "\n\nEND OF SCROLL CHAT." }
            var a = ChatSession.Message(role: .assistant, text: text)
            if f.contains("sources") {
                a.citations = [.init(index: 1, url: "https://tides.gauntlet.example/week-\(i)", title: "Tide table, week \(i)",
                                     snippet: "High water 06:12 and 18:40 at the north wall."),
                               .init(index: 2, url: "https://notices.gauntlet.example/\(i)", title: "Notice to mariners \(i)",
                                     snippet: "The slipway is closed for crane servicing.")]
            }
            if f.contains("prov") || f.contains("divider") {
                let switched = f.contains("divider") && i > turns / 2
                a.provenance = ChatProvenance(route: switched ? .apple : .host, model: switched ? "Apple Intelligence" : "qwen3:4b-instruct-2507-q4_K_M",
                                              name: switched ? "Apple Intelligence" : "Qwen3 4B", web: f.contains("sources") ? true : nil)
            }
            if f.contains("dated") && i == turns { a.generalKnowledge = true; a.datedKnowledge = true }
            messages.append(a)
        }
        let chat = Chat(id: UUID(), title: "Scroll chat \(n)", createdAt: now, updatedAt: now, messages: messages)
        try? JSONEncoder.airPad.encode([chat]).write(to: root.appendingPathComponent("chats.json"), options: .atomic)
    }

    /// live-18 (0b) — `-UITestSeedPhotoEntries`: a two-photo gallery stored the way an import stores it, under UUID file
    /// names (`items/<UUID>.jpg`), for the `PhotoHandoffName` row: one photo picked from Photos (its own name,
    /// "IMG_4012") and one with no name (a camera capture or a pasted image → "Photo · <date>"). Synthetic pixels only.
    /// Written only when its `node.json` (written last) is absent.
    private static func seedUITestPhotoEntries(_ root: URL) {
        let now = Date(timeIntervalSince1970: 1_760_300_000)
        let nodeID = "uitest-photo-gallery"
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        guard !FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent("node.json").path) else { return }
        try? FileManager.default.createDirectory(at: nodeDir.appendingPathComponent("items"), withIntermediateDirectories: true)
        let media: [GalleryItem] = [("5E7A1C93-2B4D-4F18-9A6E-0C3D8B1F0004", "IMG_4012"),
                                    ("A08F2D5B-7C61-4E39-B2D4-6F1E9C3A0005", nil)].enumerated().map { i, p in
            let file = "items/\(p.0).jpg"
            try? syntheticPhotoJPEG(width: 1200, height: 900, seed: 0x5851F42D4C957F2D &+ UInt64(i))
                .write(to: nodeDir.appendingPathComponent(file), options: .atomic)
            return GalleryItem(id: p.0, mediaType: .image, file: file, aspectRatio: 4.0 / 3.0, capturedAt: now, originalName: p.1)
        }
        var gallery = NodeItem(id: nodeID + "-media", type: .imageVideo, createdAt: now)
        gallery.displayName = "Photos"
        gallery.mediaItems = media
        gallery.isExpanded = true
        let node = Node(id: nodeID, createdAt: now, updatedAt: now, title: "Slipway photos",
                        summary: "A synthetic photo entry.", tags: [], items: [gallery], entrySchemaVersion: 4)
        try? JSONEncoder.airPad.encode(node).write(to: nodeDir.appendingPathComponent("node.json"), options: .atomic)
    }

    /// live-23 — `-UITestSeedCardShowcase` (with `-UITestLibraryFresh`): synthetic entries covering what a card has to
    /// present, for the card-content renders (BEFORE vs PROPOSAL) and the dark-body / hero-fade checks: a 1-word and an
    /// 80-character title, a list-heavy note (bullets, numbers, a checklist), a 31-photo gallery, a voice memo, an
    /// 11-page document, a recipe with attributes, a link entry, text-only notes, and an entry holding a bit of
    /// everything. Hero photos are smooth synthetic landscapes (sky, sun, hills), so a fade reads as it would on a real
    /// photo. Synthetic content only. Written only when the library has no `node.json` for the entry.
    /// live-26 (3b) — `-UITestSeedMarkupShowcase`: synthetic entries holding every markup a note can store (Ops report,
    /// live-26 (3b) format inventory): the editor's escaped checklist (`- \[ ] `) and `<u>` underline, the share
    /// extension's / a paste's raw checklist spellings (`* [ ]`, `+ [x]`, `• [ ]`, `1. [ ]`, a bare `[X]`), inline HTML
    /// (`<b>`, `<i>`, `<s>`, `<br>`, `<span …>`) and entities, text typed with `<` / `>` on purpose, an untitled entry
    /// whose first line is underlined, styled list rows, and a summary with markup. Synthetic content only.
    private static func seedUITestMarkupShowcase(_ root: URL) {
        let base = Date(timeIntervalSince1970: 1_760_600_000)
        let entries: [(id: String, title: String, summary: String, body: String)] = [
            ("markup-checklist-editor", "Reef morning", "Still to do before Saturday.",
             #"- \[ ] Print the reef map"# + "\n" + #"- \[x] Book the cottage"# + "\n" + #"- \[ ] Pack the macro lens"# + "\n"
                + #"- \[x] Ask Sam about the boat"#),
            ("markup-checklist-raw", "Shared from Notes", "A list pasted in from another app.",
             "* [ ] Charge the head torch\n+ [x] Fill both flasks\n• [ ] Find the tide table\n1. [ ] Leave by six\n[X] Waders dried"),
            ("markup-html", "Harbour office", "",
             #"<u>Harbour</u> office opens at <b>nine</b>; bring <i>both</i> forms &amp; the <s>old</s> permit.<br>Ask for <span style="color:#1B59C2">Sam</span> at the desk &#8212; not the café."#),
            ("markup-literal", "Depths", "",
             #"At low water a \< b and x > y; <3 the view. Mail <sam@example.com> or see <https://example.com/tides>. Typed \<u> stays."#),
            ("markup-untitled", "", "", #"<u>Mooring</u> fees &amp; dates"# + "\nAsk at the office."),
            ("markup-list-styled", "Kit", "",
             "- <u>Waders</u> and spare socks\n- **Head torch**, charged\n- ~~Two flasks~~ one flask\n- *The good notebook*"),
            ("markup-summary", "Summary with markup", "**Low water** at 06:12 &amp; <u>north</u> reef first.",
             "Started at the slipway and worked north."),
        ]
        for (i, e) in entries.enumerated() {
            let d = root.appendingPathComponent("nodes/\(e.id)")
            guard !FileManager.default.fileExists(atPath: d.appendingPathComponent("node.json").path) else { continue }
            try? FileManager.default.createDirectory(at: d.appendingPathComponent("items"), withIntermediateDirectories: true)
            let t = base.addingTimeInterval(TimeInterval(-3600 * (i + 1)))
            let item = NodeItem(id: "\(e.id)-note", type: .text, createdAt: t, content: e.body, displayName: nil, isExpanded: true, updatedAt: t)
            var n = Node(id: e.id, createdAt: t, updatedAt: t, title: e.title, summary: e.summary, tags: ["markup"], items: [item],
                         entrySchemaVersion: 4)
            if !e.summary.isEmpty { n.descriptionOnCard = true }
            try? JSONEncoder.airPad.encode(n).write(to: d.appendingPathComponent("node.json"), options: .atomic)
        }
    }

    /// live-26 (3c) — `-UITestSeedFadeShowcase`: the hero-fade fixtures, each with a two-line title and a summary — a BUSY
    /// synthetic photo (hard-edged bright and dark blocks + stripes: the worst case for text over the extended fade), a
    /// smooth synthetic landscape, a synthetic gradient-art cover, and a fluted card (no cover: the colour field under the
    /// fluted glass, the reference). Synthetic content only.
    private static func seedUITestFadeShowcase(_ root: URL) {
        let base = Date(timeIntervalSince1970: 1_760_700_000)
        let entries: [(id: String, title: String, cover: Int)] = [
            ("fade-photo-busy", "Harbour wall at low tide, west end", 1), ("fade-photo-landscape", "Ridge path above the north bay", 2),
            ("fade-gradient-art", "Poster for the autumn tide fair", 3), ("fade-fluted", "Notes from the slipway this morning", 0),
        ]
        for (i, e) in entries.enumerated() {
            let d = root.appendingPathComponent("nodes/\(e.id)")
            guard !FileManager.default.fileExists(atPath: d.appendingPathComponent("node.json").path) else { continue }
            try? FileManager.default.createDirectory(at: d.appendingPathComponent("items"), withIntermediateDirectories: true)
            let t = base.addingTimeInterval(TimeInterval(-3600 * (i + 1)))
            let item = NodeItem(id: "\(e.id)-note", type: .text, createdAt: t,
                                content: "Low water at 06:12. Started at the slipway and worked north along the wall.",
                                displayName: nil, isExpanded: true, updatedAt: t)
            var n = Node(id: e.id, createdAt: t, updatedAt: t, title: e.title, summary: "Every pool on the north reef at the lowest tide of the year.",
                         tags: ["coast"], items: [item], entrySchemaVersion: 4)
            n.descriptionOnCard = true
            let jpeg: Data? = e.cover == 1 ? syntheticBusyJPEG(width: 1600, height: 1200, seed: 11)
                : e.cover == 2 ? syntheticLandscapeJPEG(width: 1600, height: 1200, seed: 7)
                : e.cover == 3 ? syntheticGradientArtJPEG(width: 1600, height: 1200) : nil
            if let jpeg {
                try? jpeg.write(to: d.appendingPathComponent("items/cover.jpg"), options: .atomic)
                n.coverImageRelativePath = "items/cover.jpg"
            }
            try? JSONEncoder.airPad.encode(n).write(to: d.appendingPathComponent("node.json"), options: .atomic)
        }
    }

    /// E fix-up 4 (K3) — `-UITestSeedPerfLibrary` (with `-UITestLibraryFresh`): a synthetic library the size and shape of
    /// T's (257 entries, mixed media, long notes, 20+ collections, a journal, chats) for the Mac performance pass: 265
    /// entries over two years — 45 journal days, 55 photo entries (1–8 photos, 1600×1200, a hero), 10 with PDFs, 8 voice
    /// memos, 25 links, 40 long notes (1,500–6,000 words with headings, lists and checklists), 82 short notes — in 24
    /// collections with ~60 tags, and 40 chats. Synthetic words and pixels only (a fixed seed: the same library every
    /// time). Written once (the marker is the last thing written); the harness copies the scratch into the Release copy.
    private static func seedUITestPerfLibrary(_ root: URL) {
        let fm = FileManager.default
        let marker = root.appendingPathComponent("perf-library.done")
        guard !fm.fileExists(atPath: marker.path) else { seedUITestPerfHeavyEntries(root); return }
        defer { seedUITestPerfHeavyEntries(root) }
        var g: UInt64 = 0x2545F4914F6CDD1D
        func rnd() -> Double { g = g &* 6364136223846793005 &+ 1442695040888963407; return Double((g >> 33) % 1_000_000) / 1_000_000 }
        func pick<T>(_ a: [T]) -> T { a[Int(rnd() * Double(a.count)) % a.count] }
        let words = ("harbour tide wall slipway north reef morning lamp paper ink garden kitchen bread starter oven film roll lens " +
            "camera print studio clay glaze kiln chord melody guitar piano scale french verb subject lesson chapter novel essay " +
            "draft margin idea sketch plan budget invoice client meeting project deadline review notes river trail ridge forest " +
            "coffee grinder roast bean filter recipe salt lemon garlic thyme onion stock dream window stair door letter friend " +
            "mother brother city train station ticket map route weather rain wind cloud light shadow colour shape pattern rhythm " +
            "memory question answer reason habit routine week month season winter spring summer autumn evening night quiet loud " +
            "small large careful patient slow quick bright dark warm cold early late again always never perhaps because although")
            .split(separator: " ").map(String.init)
        func sentence(_ n: Int) -> String {
            let w = (0..<n).map { _ in pick(words) }.joined(separator: " ")
            return w.prefix(1).uppercased() + w.dropFirst() + "."
        }
        func paragraph() -> String { (0..<(3 + Int(rnd() * 5))).map { _ in sentence(6 + Int(rnd() * 14)) }.joined(separator: " ") }
        func longNote(words target: Int) -> String {
            var out: [String] = [], count = 0, section = 1
            while count < target {
                switch Int(rnd() * 10) {
                case 0: out.append("## Part \(section)"); section += 1
                case 1: out.append((0..<(3 + Int(rnd() * 4))).map { _ in "- " + sentence(4 + Int(rnd() * 8)) }.joined(separator: "\n"))
                case 2: out.append((0..<(2 + Int(rnd() * 4))).map { _ in (rnd() < 0.5 ? #"- \[ ] "# : #"- \[x] "#) + sentence(3 + Int(rnd() * 6)) }.joined(separator: "\n"))
                default: let p = paragraph(); out.append(p); count += p.split(separator: " ").count
                }
            }
            return out.joined(separator: "\n\n")
        }
        let collectionNames = ["Field Notes", "Reading", "Studio", "Recipes", "Coffee", "Film", "Workshop", "Garden", "French",
                               "Music", "Clients", "Invoices", "Travel", "Trails", "Dreams", "People", "Ideas", "House",
                               "Health", "Pottery", "Photography", "Letters", "Archive", "Someday"]
        let collections = collectionNames.map { (id: "perf-" + $0.lowercased().replacingOccurrences(of: " ", with: "-"), name: $0) }
        let tags = Array(Set(words)).sorted().prefix(60).map { $0 }
        let start = Date(timeIntervalSince1970: 1_700_000_000)   // 2023-11
        let span = 2.0 * 365 * 86_400
        let kinds: [(String, Int)] = [("journal", 45), ("photo", 55), ("doc", 10), ("voice", 8), ("link", 25), ("long", 40), ("short", 82)]
        var n = 0
        for (kind, count) in kinds {
            for i in 0..<count {
                n += 1
                let id = String(format: "9E9F0000-0000-4000-8000-%012d", n)
                let dir = root.appendingPathComponent("nodes/\(id)")
                try? fm.createDirectory(at: dir.appendingPathComponent("items"), withIntermediateDirectories: true)
                let created = start.addingTimeInterval(rnd() * span)
                let updated = min(Date(timeIntervalSince1970: 1_763_200_000), created.addingTimeInterval(rnd() * 120 * 86_400))
                var items: [NodeItem] = []
                var title = sentence(2 + Int(rnd() * 5)).dropLast().description
                var cover: String?
                switch kind {
                case "photo":
                    let photos: [GalleryItem] = (0..<(1 + Int(rnd() * 8))).map { k in
                        let pid = String(format: "%08X-0000-4000-8000-%012d", n, k), file = "items/\(pid).jpg"
                        let jpeg = k % 3 == 0 ? syntheticLandscapeJPEG(width: 1600, height: 1200, seed: n * 10 + k)
                            : syntheticPhotoJPEG(width: 1600, height: 1200, seed: UInt64(n * 10 + k) &* 0x9E3779B97F4A7C15)
                        try? jpeg.write(to: dir.appendingPathComponent(file), options: .atomic)
                        return GalleryItem(id: pid, mediaType: .image, file: file, aspectRatio: 4.0 / 3.0, capturedAt: created, originalName: nil)
                    }
                    var gallery = NodeItem(id: id + "-media", type: .imageVideo, createdAt: created)
                    gallery.displayName = "Photos"; gallery.mediaItems = photos; gallery.isExpanded = true
                    items = [gallery, NodeItem(id: id + "-note", type: .text, createdAt: created, content: paragraph(),
                                               displayName: nil, isExpanded: true, updatedAt: updated)]
                    cover = photos.first?.file
                case "doc":
                    let docs: [DocumentItem] = (0..<(1 + Int(rnd() * 3))).map { k in
                        let did = String(format: "%08X-0000-4000-9000-%012d", n, k)
                        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
                            for page in 0..<(1 + Int(rnd() * 4)) {
                                ctx.beginPage()
                                ("Page \(page + 1). " + paragraph() as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 648),
                                                                                   withAttributes: [.font: UIFont.systemFont(ofSize: 13)])
                            }
                        }
                        try? data.write(to: dir.appendingPathComponent("items/\(did).pdf"), options: .atomic)
                        return DocumentItem(id: did, filePath: "items/\(did).pdf", fileName: "\(title) \(k + 1).pdf", fileType: "pdf",
                                            documentTitle: nil, extractedText: nil, thumbnailFile: nil, pageCount: nil, wordCount: nil,
                                            capturedAt: created)
                    }
                    var entry = NodeItem(id: id + "-docs", type: .document, createdAt: created, file: docs[0].filePath,
                                         displayName: docs.count >= 2 ? "Documents" : nil, isExpanded: true, updatedAt: updated,
                                         documentItems: docs)
                    entry.documentViewMode = docs.count >= 2 ? .carousel : nil
                    items = [entry]
                case "voice":
                    let secs = 20 + rnd() * 40
                    writeSpeechShapedTone(to: dir.appendingPathComponent("items/\(id)-audio.m4a"), seconds: secs)
                    var voice = NodeItem.audio(itemID: id + "-audio", file: "items/\(id)-audio.m4a", transcript: paragraph(), duration: secs)
                    voice.displayName = "Voice"; voice.isExpanded = true; voice.updatedAt = updated
                    items = [voice]
                case "link":
                    var link = NodeItem(id: id + "-link", type: .link, createdAt: created)
                    link.url = "https://example.com/\(pick(words))/\(n)"; link.title = title; link.isExpanded = true
                    items = [link, NodeItem(id: id + "-note", type: .text, createdAt: created, content: sentence(12),
                                            displayName: nil, isExpanded: true, updatedAt: updated)]
                case "long":
                    items = [NodeItem(id: id + "-note", type: .text, createdAt: created, content: longNote(words: 1_500 + Int(rnd() * 4_500)),
                                      displayName: nil, isExpanded: true, updatedAt: updated)]
                default:   // journal, short
                    items = [NodeItem(id: id + "-note", type: .text, createdAt: created,
                                      content: (0..<(1 + Int(rnd() * 3))).map { _ in paragraph() }.joined(separator: "\n\n"),
                                      displayName: nil, isExpanded: true, updatedAt: updated)]
                }
                if kind == "journal" { title = "" }
                var node = Node(id: id, createdAt: created, updatedAt: updated, title: title, summary: sentence(10),
                                tags: (0..<Int(rnd() * 4)).map { _ in pick(tags) }, items: items, entrySchemaVersion: 4)
                if kind == "journal" {
                    node.journalDate = Calendar.current.startOfDay(for: created); node.isJournalEntry = true
                } else {
                    node.collectionIDs = (0..<Int(rnd() * 2.6)).map { _ in pick(collections).id }
                }
                node.coverImageRelativePath = cover
                _ = i
                try? JSONEncoder.airPad.encode(node).write(to: dir.appendingPathComponent("node.json"), options: .atomic)
            }
        }
        let cols = collections.map { ["id": $0.id, "name": $0.name] }
        if let data = try? JSONSerialization.data(withJSONObject: cols, options: [.prettyPrinted]) {
            try? data.write(to: root.appendingPathComponent("collections.json"), options: .atomic)
        }
        let chats: [Chat] = (0..<40).map { c in
            let t = start.addingTimeInterval(rnd() * span)
            var messages: [ChatSession.Message] = []
            for _ in 0..<(2 + Int(rnd() * 8)) {
                messages.append(ChatSession.Message(role: .user, text: sentence(8 + Int(rnd() * 10)).dropLast() + "?"))
                messages.append(ChatSession.Message(role: .assistant, text: (0..<(1 + Int(rnd() * 3))).map { _ in paragraph() }.joined(separator: "\n\n")))
            }
            return Chat(id: UUID(uuidString: String(format: "C4A70000-0000-4000-8000-%012d", c)) ?? UUID(),
                        title: sentence(5).dropLast().description, createdAt: t, updatedAt: t, messages: messages)
        }
        try? JSONEncoder.airPad.encode(chats).write(to: root.appendingPathComponent("chats.json"), options: .atomic)
        try? Data("265".utf8).write(to: marker, options: .atomic)
        print("[PerfLibrary] seeded 265 entries, \(collections.count) collections, 40 chats at \(root.path)")
    }

    /// Mac perf audit (P0e) — on top of the perf library: six HEAVY entries (a hero, a 6,000-word note, a gallery of 36
    /// phone-sized photos (4032 × 3024) with two videos, a second gallery of 12, three multi-page PDFs, five links, two more
    /// notes) and two LIGHT ones (one short note; a note and one photo), newest in the library so they lead the List and
    /// Recents. Ids 9E9F1000-…-0001…0008. The two video files are written by the harness (ffmpeg) under the names here.
    private static func seedUITestPerfHeavyEntries(_ root: URL) {
        let fm = FileManager.default
        let marker = root.appendingPathComponent("perf-heavy.done")
        guard !fm.fileExists(atPath: marker.path) else { return }
        var g: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double { g = g &* 6364136223846793005 &+ 1442695040888963407; return Double((g >> 33) % 1_000_000) / 1_000_000 }
        let words = "harbour tide wall slipway north reef morning lamp paper ink garden kitchen bread starter oven film roll lens camera print studio clay glaze kiln chord melody guitar piano scale lesson chapter novel essay draft margin idea sketch plan budget client meeting project deadline review notes river trail ridge forest coffee grinder roast bean filter recipe salt lemon garlic thyme".split(separator: " ").map(String.init)
        func sentence(_ n: Int) -> String {
            let w = (0..<n).map { _ in words[Int(rnd() * Double(words.count)) % words.count] }.joined(separator: " ")
            return w.prefix(1).uppercased() + w.dropFirst() + "."
        }
        func paragraph() -> String { (0..<(3 + Int(rnd() * 5))).map { _ in sentence(6 + Int(rnd() * 14)) }.joined(separator: " ") }
        func note(words target: Int) -> String {
            var out: [String] = [], count = 0, section = 1
            while count < target {
                switch Int(rnd() * 10) {
                case 0: out.append("## Part \(section)"); section += 1
                case 1: out.append((0..<(3 + Int(rnd() * 4))).map { _ in "- " + sentence(4 + Int(rnd() * 8)) }.joined(separator: "\n"))
                case 2: out.append((0..<(2 + Int(rnd() * 4))).map { _ in (rnd() < 0.5 ? #"- \[ ] "# : #"- \[x] "#) + sentence(3 + Int(rnd() * 6)) }.joined(separator: "\n"))
                default: let p = paragraph(); out.append(p); count += p.split(separator: " ").count
                }
            }
            return out.joined(separator: "\n\n")
        }
        let newest = Date(timeIntervalSince1970: 1_763_300_000)
        for n in 1...8 {
            let heavy = n <= 6
            let id = String(format: "9E9F1000-0000-4000-8000-%012d", n)
            let dir = root.appendingPathComponent("nodes/\(id)")
            try? fm.createDirectory(at: dir.appendingPathComponent("items"), withIntermediateDirectories: true)
            let when = newest.addingTimeInterval(Double(9 - n) * 600)
            func gallery(_ tag: String, _ count: Int, videos: Int, size: (Int, Int)) -> NodeItem {
                let media: [GalleryItem] = (0..<count).map { k in
                    let pid = String(format: "%08X-1000-4000-8000-%@%011d", n, tag, k)
                    if k < videos {
                        return GalleryItem(id: pid, mediaType: .video, file: "items/perf-video-\(k).mp4", aspectRatio: 16.0 / 9.0, capturedAt: when, originalName: nil)
                    }
                    let file = "items/\(pid).jpg"
                    let jpeg = k % 3 == 0 ? syntheticLandscapeJPEG(width: size.0, height: size.1, seed: n * 100 + k)
                        : syntheticPhotoJPEG(width: size.0, height: size.1, seed: UInt64(n * 100 + k) &* 0x9E3779B97F4A7C15)
                    try? jpeg.write(to: dir.appendingPathComponent(file), options: .atomic)
                    return GalleryItem(id: pid, mediaType: .image, file: file, aspectRatio: Double(size.0) / Double(size.1), capturedAt: when, originalName: nil)
                }
                var item = NodeItem(id: id + "-media" + tag, type: .imageVideo, createdAt: when)
                item.displayName = tag == "A" ? "Photos" : "More photos"; item.mediaItems = media; item.isExpanded = true
                return item
            }
            func text(_ tag: String, _ content: String) -> NodeItem {
                NodeItem(id: id + "-note" + tag, type: .text, createdAt: when, content: content, displayName: nil, isExpanded: true, updatedAt: when)
            }
            var items: [NodeItem] = []
            var cover: String?
            if heavy {
                let big = gallery("A", 36, videos: 2, size: (4032, 3024))
                cover = big.mediaItems?.first(where: { $0.mediaType == .image })?.file
                let docs: [DocumentItem] = (0..<3).map { k in
                    let did = String(format: "%08X-1000-4000-9000-%012d", n, k)
                    let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
                        for page in 0..<10 {
                            ctx.beginPage()
                            ("Page \(page + 1). " + paragraph() + " " + paragraph() as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 648),
                                                                                                    withAttributes: [.font: UIFont.systemFont(ofSize: 13)])
                        }
                    }
                    try? data.write(to: dir.appendingPathComponent("items/\(did).pdf"), options: .atomic)
                    return DocumentItem(id: did, filePath: "items/\(did).pdf", fileName: "Heavy \(n) paper \(k + 1).pdf", fileType: "pdf",
                                        documentTitle: nil, extractedText: nil, thumbnailFile: nil, pageCount: nil, wordCount: nil, capturedAt: when)
                }
                var docItem = NodeItem(id: id + "-docs", type: .document, createdAt: when, file: docs[0].filePath, displayName: "Documents",
                                       isExpanded: true, updatedAt: when, documentItems: docs)
                docItem.documentViewMode = .carousel
                let links: [NodeItem] = (0..<5).map { k in
                    var link = NodeItem(id: id + "-link\(k)", type: .link, createdAt: when)
                    link.url = "https://example.com/heavy/\(n)/\(k)"; link.title = sentence(4).dropLast().description; link.isExpanded = true
                    return link
                }
                items = [text("A", note(words: 6_000)), big, text("B", note(words: 800)), gallery("B", 12, videos: 0, size: (4032, 3024)), docItem]
                    + links + [text("C", note(words: 1_500))]
            } else if n == 7 {
                items = [text("A", paragraph())]
            } else {
                let one = gallery("A", 1, videos: 0, size: (4032, 3024))
                cover = one.mediaItems?.first?.file
                items = [text("A", paragraph() + "\n\n" + paragraph()), one]
            }
            var node = Node(id: id, createdAt: when, updatedAt: when, title: heavy ? "Heavy entry \(n)" : "Light entry \(n - 6)", summary: sentence(10),
                            tags: [], items: items, entrySchemaVersion: 4)
            node.coverImageRelativePath = cover
            try? JSONEncoder.airPad.encode(node).write(to: dir.appendingPathComponent("node.json"), options: .atomic)
        }
        try? Data("8".utf8).write(to: marker, options: .atomic)
        print("[PerfLibrary] seeded 6 heavy + 2 light entries")
    }

    /// A busy synthetic photo: hard-edged blocks from near-white to near-black in many hues, with thin stripes over them.
    private static func syntheticBusyJPEG(width w: Int, height h: Int, seed: Int) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        var g = UInt64(seed) &* 6364136223846793005 &+ 1442695040888963407
        func rnd() -> CGFloat { g = g &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((g >> 33) % 10_000) / 10_000 }
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            let W = CGFloat(w), H = CGFloat(h), cell = W / 16
            for row in 0..<Int(H / cell) + 1 {
                for col in 0..<16 {
                    UIColor(hue: rnd(), saturation: 0.3 + rnd() * 0.7, brightness: rnd() < 0.5 ? 0.08 + rnd() * 0.2 : 0.8 + rnd() * 0.2,
                            alpha: 1).setFill()
                    ctx.fill(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
            for i in stride(from: 0, to: Int(W), by: 23) {
                (i / 23 % 2 == 0 ? UIColor.white : UIColor.black).withAlphaComponent(0.55).setFill()
                ctx.fill(CGRect(x: CGFloat(i), y: 0, width: 4, height: H))
            }
        }
    }

    /// A synthetic gradient-art cover: a smooth diagonal sweep through several saturated hues.
    private static func syntheticGradientArtJPEG(width w: Int, height h: Int) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            let colors = ["FF5F6D", "FFC371", "00BFFF", "1B59C2", "8E2DE2"].map { hex -> CGColor in
                var v: UInt64 = 0; Scanner(string: hex).scanHexInt64(&v)
                return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1).cgColor
            }
            let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.25, 0.5, 0.75, 1])!
            ctx.cgContext.drawLinearGradient(grad, start: .zero, end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
        }
    }

    private static func seedUITestCardShowcase(_ root: URL) {
        let base = Date(timeIntervalSince1970: 1_760_500_000)
        var order = 0
        func when() -> Date { order += 1; return base.addingTimeInterval(TimeInterval(-3600 * order)) }
        func dir(_ id: String) -> URL? {
            let d = root.appendingPathComponent("nodes/\(id)")
            guard !FileManager.default.fileExists(atPath: d.appendingPathComponent("node.json").path) else { return nil }
            try? FileManager.default.createDirectory(at: d.appendingPathComponent("items"), withIntermediateDirectories: true)
            return d
        }
        func save(_ node: Node, _ d: URL) {
            try? JSONEncoder.airPad.encode(node).write(to: d.appendingPathComponent("node.json"), options: .atomic)
        }
        func text(_ id: String, _ s: String, _ t: Date) -> NodeItem {
            NodeItem(id: id, type: .text, createdAt: t, content: s, displayName: nil, isExpanded: true, updatedAt: t)
        }
        func landscape(_ d: URL, _ name: String, seed: Int, w: Int = 1600, h: Int = 1200) -> String {
            let file = "items/\(name).jpg"
            try? syntheticLandscapeJPEG(width: w, height: h, seed: seed).write(to: d.appendingPathComponent(file), options: .atomic)
            return file
        }
        // Recipe attributes are corpus-level definitions.
        let defsURL = root.appendingPathComponent("field_definitions.json")
        if !FileManager.default.fileExists(atPath: defsURL.path) {
            let defs = FieldDefinitionStore(definitions: [
                FieldDefinition(id: "fd_showcase_serves", displayName: "Serves", kind: .number),
                FieldDefinition(id: "fd_showcase_cook", displayName: "Cook time", kind: .duration),
                FieldDefinition(id: "fd_showcase_rating", displayName: "Rating", kind: .rating,
                                config: FieldConfig(ratingScale: 5, ratingStyle: .stars)),
            ])
            try? JSONEncoder.airPad.encode(defs).write(to: defsURL, options: .atomic)
        }

        // 1 — a 31-photo gallery with a hero and a short note.
        if let d = dir("showcase-gallery") {
            let t = when()
            let media: [GalleryItem] = (0..<31).map { i in
                let f = landscape(d, "tide-\(String(format: "%02d", i))", seed: 40 + i, w: 1200, h: 900)
                return GalleryItem(id: "showcase-gallery-\(i)", mediaType: .image, file: f, aspectRatio: 4.0 / 3.0, capturedAt: t)
            }
            var g = NodeItem(id: "showcase-gallery-media", type: .imageVideo, createdAt: t)
            g.displayName = "Tide pools"; g.mediaItems = media; g.isExpanded = true
            var n = Node(id: "showcase-gallery", createdAt: t, updatedAt: t, title: "Thirty-one tide pools",
                         summary: "Every pool on the north reef at the lowest tide of the year.", tags: ["coast"],
                         items: [text("showcase-gallery-note", "Low water at 06:12. Started at the slipway and worked north.", t), g],
                         entrySchemaVersion: 4)
            n.coverImageRelativePath = media[0].file
            save(n, d)
        }
        // 2 — a one-word title, hero, text only.
        if let d = dir("showcase-fig") {
            let t = when()
            var n = Node(id: "showcase-fig", createdAt: t, updatedAt: t, title: "Fig",
                         summary: "The tree by the back wall finally fruited.", tags: ["garden"],
                         items: [text("showcase-fig-note", "Eleven figs, three split. Net goes on tomorrow before the birds find them.", t)],
                         entrySchemaVersion: 4)
            n.coverImageRelativePath = landscape(d, "fig-cover", seed: 7)
            save(n, d)
        }
        // 3 — a list-heavy note: bullets, a numbered list, a checklist.
        if let d = dir("showcase-lists") {
            let t = when()
            let body = """
            - [x] Book the cottage
            - [x] Ask Sam about the boat
            - [ ] Print the reef map
            - [ ] Pack the macro lens

            - Waders and the spare socks
            - Head torch, charged
            - Tide table for the week
            - Two flasks
            - The good notebook

            1. Leave by half five
            2. Park at the slipway, not the beach
            3. Walk north on the falling tide
            """
            let n = Node(id: "showcase-lists", createdAt: t, updatedAt: t, title: "Packing for the coast",
                         summary: "What to bring, the plan for the morning, and what's still to do.", tags: ["coast", "lists"],
                         items: [text("showcase-lists-note", body, t)], entrySchemaVersion: 4)
            save(n, d)
        }
        // 4 — a voice memo (0:28) with a transcript.
        if let d = dir("showcase-voice") {
            let t = when()
            let seconds = 28.0
            writeSpeechShapedTone(to: d.appendingPathComponent("items/showcase-voice.m4a"), seconds: seconds)
            var v = NodeItem.audio(itemID: "showcase-voice-audio", file: "items/showcase-voice.m4a",
                                   transcript: "Note to self from the car: the light on the reef was best just after the turn, so next time start an hour later and work south instead.",
                                   duration: seconds)
            v.displayName = "Voice"; v.isExpanded = true; v.updatedAt = t
            let n = Node(id: "showcase-voice", createdAt: t, updatedAt: t, title: "Said out loud on the drive back",
                         summary: "Start later next time and work south.", tags: ["coast"], items: [v], entrySchemaVersion: 4)
            save(n, d)
        }
        // 5 — an 11-page document.
        if let d = dir("showcase-doc") {
            let t = when()
            let id = "5C0A5E11-0000-4000-8000-000000000011"
            let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
                for page in 1...11 {
                    ctx.beginPage()
                    ("Reef survey — page \(page)" as NSString).draw(at: CGPoint(x: 72, y: 72),
                                                                  withAttributes: [.font: UIFont.systemFont(ofSize: 22)])
                }
            }
            try? data.write(to: d.appendingPathComponent("items/\(id).pdf"), options: .atomic)
            let doc = DocumentItem(id: id, filePath: "items/\(id).pdf", fileName: "Reef Survey 2026.pdf", fileType: "pdf",
                                   documentTitle: nil, extractedText: nil, thumbnailFile: nil, pageCount: 11, wordCount: nil,
                                   capturedAt: t)
            let item = NodeItem(id: "showcase-doc-item", type: .document, createdAt: t, file: doc.filePath,
                                displayName: nil, isExpanded: true, updatedAt: t, documentItems: [doc])
            let n = Node(id: "showcase-doc", createdAt: t, updatedAt: t, title: "Reef survey",
                         summary: "The council's survey of the north reef, all eleven pages.", tags: ["coast"],
                         items: [item], entrySchemaVersion: 4)
            save(n, d)
        }
        // 6 — a recipe with attributes (serves, cook time, rating), a hero, ingredients and method.
        if let d = dir("showcase-recipe") {
            let t = when()
            var serves = NodeItem(id: "showcase-recipe-serves", type: .field, createdAt: t,
                                  field: FieldValue(definitionID: "fd_showcase_serves", value: .number(4)))
            serves.updatedAt = t
            let cook = NodeItem(id: "showcase-recipe-cook", type: .field, createdAt: t,
                                field: FieldValue(definitionID: "fd_showcase_cook", value: .duration(seconds: 40 * 60)))
            let rating = NodeItem(id: "showcase-recipe-rating", type: .field, createdAt: t,
                                  field: FieldValue(definitionID: "fd_showcase_rating", value: .rating(4)))
            let ingredients = """
            - 250 g red lentils
            - 1 onion, 2 carrots
            - 1 tsp cumin, 1 tsp smoked paprika
            - 1.2 L stock
            - Lemon to finish
            """
            var n = Node(id: "showcase-recipe", createdAt: t, updatedAt: t, title: "Red lentil soup",
                         summary: "The weeknight one. Better the next day.", tags: ["recipes"],
                         items: [serves, cook, rating, text("showcase-recipe-ingredients", ingredients, t),
                                 text("showcase-recipe-method", "Soften the onion and carrot, add the spices, then the lentils and stock. Simmer twenty-five minutes and blend half.", t)],
                         entrySchemaVersion: 4)
            n.coverImageRelativePath = landscape(d, "soup-cover", seed: 19)
            save(n, d)
        }
        // 7 — a link entry (two links, cached page titles).
        if let d = dir("showcase-links") {
            let t = when()
            var l = NodeItem(id: "showcase-links-item", type: .link, createdAt: t)
            l.displayName = "Reading"
            l.linkItems = [
                LinkItem(id: "showcase-link-1", url: "https://example.com/tides", title: "How spring tides work",
                         siteName: "example.com", capturedAt: t),
                LinkItem(id: "showcase-link-2", url: "https://example.org/reefs", title: "A field guide to rock pools",
                         siteName: "example.org", capturedAt: t),
            ]
            l.isExpanded = true
            let n = Node(id: "showcase-links", createdAt: t, updatedAt: t, title: "Tides, explained",
                         summary: "Two pieces to read before the trip.", tags: ["coast"], items: [l], entrySchemaVersion: 4)
            save(n, d)
        }
        // 8 — an 80-character title, text only, no hero.
        if let d = dir("showcase-long-title") {
            let t = when()
            let title = "Notes from the long walk between the harbour wall and the lighthouse at low tide"
            let n = Node(id: "showcase-long-title", createdAt: t, updatedAt: t, title: title,
                         summary: "What the reef looked like with the water all the way out.", tags: ["coast", "walks"],
                         items: [text("showcase-long-title-1", "The sand bar showed for about forty minutes. Oystercatchers on the far end, a seal in the channel.", t),
                                 text("showcase-long-title-2", "Came back along the wall as the tide turned; the last stretch was ankle deep.", t),
                                 text("showcase-long-title-3", "Worth doing again in September with the bigger tides.", t)],
                         entrySchemaVersion: 4)
            save(n, d)
        }
        // 9 — a bit of everything: three paragraphs, six photos, a voice note, a link; hero.
        if let d = dir("showcase-mixed") {
            let t = when()
            let media: [GalleryItem] = (0..<6).map { i in
                GalleryItem(id: "showcase-mixed-\(i)", mediaType: .image, file: landscape(d, "slip-\(i)", seed: 90 + i, w: 1200, h: 900),
                            aspectRatio: 4.0 / 3.0, capturedAt: t)
            }
            var g = NodeItem(id: "showcase-mixed-media", type: .imageVideo, createdAt: t)
            g.displayName = "Photos"; g.mediaItems = media; g.isExpanded = true
            writeSpeechShapedTone(to: d.appendingPathComponent("items/showcase-mixed.m4a"), seconds: 12)
            var v = NodeItem.audio(itemID: "showcase-mixed-audio", file: "items/showcase-mixed.m4a",
                                   transcript: "The winch on the slipway still works if you lift the pawl first.", duration: 12)
            v.displayName = "Voice"; v.isExpanded = true; v.updatedAt = t
            var l = NodeItem(id: "showcase-mixed-link", type: .link, createdAt: t)
            l.linkItems = [LinkItem(id: "showcase-mixed-link-1", url: "https://example.net/slipways", title: "Old slipways of the coast",
                                    siteName: "example.net", capturedAt: t)]
            var n = Node(id: "showcase-mixed", createdAt: t, updatedAt: t, title: "Saturday at the slipway",
                         summary: "Boats out, the winch, and who was there.", tags: ["coast"],
                         items: [text("showcase-mixed-1", "Three boats out before eight. The club tractor is back from repair.", t),
                                 text("showcase-mixed-2", "Sam showed me the trick with the winch.", t),
                                 text("showcase-mixed-3", "Tea at the hut after; someone had made flapjacks.", t),
                                 g, v, l],
                         entrySchemaVersion: 4)
            n.coverImageRelativePath = media[0].file
            save(n, d)
        }
        // 11 — a numbered list.
        if let d = dir("showcase-steps") {
            let t = base.addingTimeInterval(-3600 * 11)
            let steps = """
            1. Check the forecast and the tide
            2. Bail the dinghy and fit the bung
            3. Oars, lifejackets, the anchor
            4. Launch from the slip on the rising tide
            5. Tie off at the mooring and log the time
            """
            let n = Node(id: "showcase-steps", createdAt: t, updatedAt: t, title: "Launching the dinghy",
                         summary: "The order that works.", tags: ["boats"],
                         items: [text("showcase-steps-note", steps, t)], entrySchemaVersion: 4)
            save(n, d)
        }
        // 10 — a short text-only note, no hero.
        if let d = dir("showcase-short-note") {
            let t = when()
            let n = Node(id: "showcase-short-note", createdAt: t, updatedAt: t, title: "Ask about the mooring",
                         summary: "", tags: [],
                         items: [text("showcase-short-note-1", "Harbour office opens at nine on Mondays.", t)], entrySchemaVersion: 4)
            save(n, d)
        }
    }

    /// A smooth photo-like landscape: a sky gradient, a sun, three hill bands, a darker foreground. `seed` varies the hue
    /// and the hill lines.
    private static func syntheticLandscapeJPEG(width w: Int, height h: Int, seed: Int) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let W = CGFloat(w), H = CGFloat(h)
        let hue = CGFloat((seed * 37) % 100) / 100
        func c(_ dh: CGFloat, _ s: CGFloat, _ b: CGFloat) -> UIColor {
            var x = hue + dh; x -= floor(x)
            return UIColor(hue: x, saturation: s, brightness: b, alpha: 1)
        }
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).jpegData(withCompressionQuality: 0.85) { ctx in
            let cg = ctx.cgContext
            let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [c(0.55, 0.55, 0.85).cgColor, c(0.05, 0.45, 0.98).cgColor] as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: H * 0.62), options: [.drawsAfterEndLocation])
            c(0.08, 0.35, 1).setFill()
            let sx = W * (0.25 + CGFloat(seed % 5) * 0.12)
            cg.fillEllipse(in: CGRect(x: sx - W * 0.07, y: H * 0.30, width: W * 0.14, height: W * 0.14))
            for band in 0..<3 {
                let top = H * (0.48 + CGFloat(band) * 0.12)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: H))
                for i in 0...40 {
                    let x = W * CGFloat(i) / 40
                    let y = top + sin(CGFloat(i) * 0.35 + CGFloat(seed + band * 3)) * H * 0.04
                        + sin(CGFloat(i) * 0.11 + CGFloat(seed)) * H * 0.03
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: W, y: H)); path.close()
                c(0.30 + CGFloat(band) * 0.04, 0.45, 0.62 - CGFloat(band) * 0.17).setFill()
                path.fill()
            }
        }
    }

    /// A busy, photo-like synthetic JPEG (random coloured squares), so it is big and slow to decode like a real photo.
    private static func syntheticPhotoJPEG(width w: Int, height h: Int, seed: UInt64) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            var x = seed
            for _ in 0..<(w * h / 4000) {
                x = x &* 6364136223846793005 &+ 1442695040888963407
                let r = CGFloat(x >> 40 & 0xFF) / 255, g = CGFloat(x >> 32 & 0xFF) / 255, b = CGFloat(x >> 24 & 0xFF) / 255
                UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
                let px = CGFloat(x >> 8 & 0xFFFF) / 65535 * CGFloat(w), py = CGFloat(x >> 16 & 0xFFFF) / 65535 * CGFloat(h)
                ctx.fill(CGRect(x: px, y: py, width: CGFloat(w) / 40, height: CGFloat(h) / 40))
            }
        }
    }

    /// A mono AAC file whose loudness rises and falls like speech (syllable-rate envelope over a tone), so the
    /// waveform renders real bars.
    private static func writeSpeechShapedTone(to url: URL, seconds: Double) {
        let rate = 22_050.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let file = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                                       AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * seconds)) else { return }
        buf.frameLength = buf.frameCapacity
        let out = buf.floatChannelData![0]
        for i in 0..<Int(buf.frameLength) {
            let t = Double(i) / rate
            let syllable = max(0, sin(2 * .pi * 3.1 * t)) * (0.55 + 0.45 * sin(2 * .pi * 0.37 * t + 1.3))
            let phrase = (t.truncatingRemainder(dividingBy: 3.2) < 2.7) ? 1.0 : 0.08
            out[i] = Float(0.6 * syllable * phrase * sin(2 * .pi * 180 * t))
        }
        try? file.write(from: buf)
    }

    /// Sweep 2b (0.2) — `-UITestSeedRealisticLibrary` (with `-UITestLibraryFresh`): a test library SHAPED LIKE T'S, for every
    /// speed measurement in 2b (lesson 12: sweep 1's 265-entry library had 1600 × 1200 photos and flattered Cards and
    /// the Map). The shape numbers come from `scripts/mac/perf/library_shape.py` run on T's library (numbers only;
    /// recorded in Ops `design-refs/sweep-2b/test-library.md`); every word and pixel here is synthetic. 262 entries,
    /// 21 collections, 7 chats; note lengths by T's buckets (59 without a note … 6 of 1,501–5,000 words), headings in 44,
    /// lists in 50, checklists in 4, tables in 4 (5–31 rows); 51 photo galleries holding 213 items (18 videos, written by
    /// the harness from `realistic-videos.txt`), photos sized like T's (long edge 450 … 8064 px, 43 % portrait, a fifth
    /// PNG); 48 entries with 96 links (46 with a link image); 32 voice memos; 11 with 1–3 PDFs; 15 with a chats block;
    /// 80 covers; 145 entries dated May 2026, the rest June → November. Prose comes from `realistic-corpus.txt` (a
    /// sonnet-written synthetic corpus the harness copies into the copy's Caches), else from a word list. Fixed seed.
    private static func seedUITestRealisticLibrary(_ root: URL) {
        let fm = FileManager.default
        let marker = root.appendingPathComponent("realistic-library.done")
        guard !fm.fileExists(atPath: marker.path) else { return }
        var g: UInt64 = 0x5DEECE66D2B7E151
        func rnd() -> Double { g = g &* 6364136223846793005 &+ 1442695040888963407; return Double((g >> 33) % 1_000_000) / 1_000_000 }
        func ri(_ n: Int) -> Int { Int(rnd() * Double(n)) % max(n, 1) }
        func shuffled<T>(_ a: [T]) -> [T] { var a = a; for i in stride(from: a.count - 1, to: 0, by: -1) { a.swapAt(i, ri(i + 1)) }; return a }
        // ---- corpus
        var blocks: [String: [String]] = [:]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        if let text = try? String(contentsOf: caches.appendingPathComponent("realistic-corpus.txt"), encoding: .utf8) {
            for raw in text.components(separatedBy: "\n%%\n") {
                let lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
                guard let kind = lines.first, kind.hasPrefix("@") else { continue }
                blocks[String(kind.dropFirst()), default: []].append(lines.dropFirst().joined(separator: "\n"))
            }
        }
        let words = "harbour tide wall morning lamp paper garden kitchen bread oven film lens camera print studio clay glaze chord melody lesson chapter novel essay draft margin idea sketch plan budget invoice client meeting project deadline review river trail ridge forest coffee recipe salt lemon garlic thyme onion window letter friend station ticket weather light shadow colour pattern rhythm question answer habit routine season evening careful patient bright because although"
            .split(separator: " ").map(String.init)
        func fallbackSentence(_ n: Int) -> String { let w = (0..<n).map { _ in words[ri(words.count)] }.joined(separator: " "); return w.prefix(1).uppercased() + w.dropFirst() + "." }
        func pickBlock(_ kind: String) -> String? { guard let b = blocks[kind], !b.isEmpty else { return nil }; return b[ri(b.count)] }
        func lineFrom(_ kind: String) -> String? { pickBlock(kind).map { b in let l = b.components(separatedBy: "\n").filter { !$0.isEmpty }; return l[ri(l.count)] } }
        func para() -> String { pickBlock("para") ?? (0..<(3 + ri(5))).map { _ in fallbackSentence(6 + ri(14)) }.joined(separator: " ") }
        func title() -> String { lineFrom("title") ?? String(fallbackSentence(2 + ri(5)).dropLast()) }
        func summary() -> String { lineFrom("summary") ?? fallbackSentence(10 + ri(12)) }
        func listBlock(check: Bool, minLines: Int = 0) -> String {
            var lines = (pickBlock(check ? "check" : "list") ?? (0..<(3 + ri(5))).map { _ in fallbackSentence(4 + ri(8)) }.joined(separator: "\n"))
                .components(separatedBy: "\n").filter { !$0.isEmpty }
            while lines.count < minLines { lines += (pickBlock(check ? "check" : "list") ?? fallbackSentence(6)).components(separatedBy: "\n").filter { !$0.isEmpty } }
            if minLines > 0 { lines = Array(lines.prefix(minLines)) }
            return lines.map { check ? (rnd() < 0.5 ? #"- \[ ] "# : #"- \[x] "#) + $0 : "- " + $0 }.joined(separator: "\n")
        }
        func table(rows: Int) -> String {
            if let t = blocks["table"]?.sorted(by: { $0.count > $1.count }).first(where: { $0.components(separatedBy: "\n").count >= rows + 2 }) ?? blocks["table"]?.max(by: { $0.count < $1.count }) {
                return t.components(separatedBy: "\n").prefix(rows + 2).joined(separator: "\n")
            }
            return (["| Date | Item | Amount |", "|---|---|---|"] + (0..<rows).map { "| 2026-0\(1 + $0 % 9)-1\($0 % 9) | \(words[ri(words.count)]) | \(10 + ri(400)) |" }).joined(separator: "\n")
        }
        func note(words target: Int, headings: Bool, list: Bool, checks: Int, tableRows: Int) -> String {
            var out: [String] = [], count = 0, n = 0
            while count < target {
                if headings && (n == 0 || (n % 3 == 0 && target > 300)) { out.append("## " + (lineFrom("heading") ?? String(fallbackSentence(3).dropLast()))) }
                var p = para(); let pw = p.split(separator: " ")
                if count + pw.count > target { p = pw.prefix(max(1, target - count)).joined(separator: " ") + (target - count < pw.count ? "." : "") }
                out.append(p); count += p.split(separator: " ").count; n += 1
                if list && n == 1 { out.append(listBlock(check: false)) }
            }
            if checks > 0 { out.insert(listBlock(check: true, minLines: checks), at: min(1, out.count)) }
            if tableRows > 0 { out.insert(table(rows: tableRows), at: min(2, out.count)) }
            return out.joined(separator: "\n\n")
        }
        // ---- T's shape, as fixed per-entry assignments (shuffled with the fixed seed)
        let total = 262
        let idx = Array(0..<total)
        func takeSet(_ n: Int, from pool: [Int]) -> [Int] { Array(shuffled(pool).prefix(n)) }
        let noText = Set(takeSet(58, from: idx))
        let textEntries = idx.filter { !noText.contains($0) }                                     // 204
        var buckets: [ClosedRange<Int>] = Array(repeating: 1...50, count: 75) + Array(repeating: 51...200, count: 90)
            + Array(repeating: 201...500, count: 23) + Array(repeating: 501...1500, count: 10) + Array(repeating: 1501...4133, count: 6)
        buckets = shuffled(buckets)
        var wordsFor: [Int: Int] = [:]
        for (k, e) in textEntries.enumerated() { let b = buckets[k % buckets.count]; wordsFor[e] = b.lowerBound + ri(b.upperBound - b.lowerBound + 1) }
        let byLength = textEntries.sorted { wordsFor[$0]! > wordsFor[$1]! }
        let headingSet = Set(byLength.prefix(44))
        let listSet = Set(takeSet(50, from: Array(byLength.prefix(120))))
        let checkCounts = [70, 6, 4, 3]; let checkEntries = takeSet(4, from: Array(byLength.prefix(60)))
        let tableRows = [31, 20, 12, 5]; let tableEntries = takeSet(4, from: Array(byLength.prefix(40)))
        let galleryCounts = shuffled(Array(repeating: 1, count: 18) + Array(repeating: 2, count: 9) + Array(repeating: 3, count: 6) + Array(repeating: 4, count: 5)
            + Array(repeating: 5, count: 3) + [6, 6, 8, 8, 10, 10, 10, 13, 20, 33])                                // 51 galleries, 213 items
        let galleryEntries = takeSet(51, from: idx)
        let linkCounts = shuffled(Array(repeating: 1, count: 30) + Array(repeating: 2, count: 8) + Array(repeating: 3, count: 4) + Array(repeating: 4, count: 4) + [8, 15])
        let linkEntries = takeSet(48, from: idx)
        let audioEntries = Set(takeSet(32, from: Array(noText) + takeSet(10, from: textEntries)))
        let docCounts = [1, 1, 1, 1, 1, 1, 1, 2, 2, 3, 3]; let docEntries = takeSet(11, from: idx)
        let chatEntries = Set(takeSet(15, from: idx))
        let tagNames: [String] = (blocks["tag"]?.first?.components(separatedBy: "\n").filter { !$0.isEmpty }).map { Array($0.prefix(68)) }
            ?? Array(Set(words)).sorted().prefix(68).map { $0 }
        let tagCounts = shuffled(Array(repeating: 0, count: 24) + Array(repeating: 1, count: 60) + Array(repeating: 2, count: 90)
            + Array(repeating: 3, count: 50) + Array(repeating: 4, count: 35) + Array(repeating: 5, count: 3))
        let colNames: [String] = (blocks["collection"]?.first?.components(separatedBy: "\n").filter { !$0.isEmpty }).map { Array($0.prefix(21)) }
            ?? (1...21).map { "Collection \($0)" }
        let collections = colNames.enumerated().map { (id: String(format: "C0110000-0000-4000-8000-%012d", $0.offset), name: $0.element) }
        let colSizes = [57, 40, 26, 20, 15, 12, 10, 8, 6, 5, 4, 3, 3, 3, 2, 2, 1, 1, 1, 1, 1]                // 221 memberships
        var membership: [Int: [String]] = [:]
        let inCollection = takeSet(212, from: idx)
        var slot = 0
        for (c, size) in colSizes.enumerated() {
            for _ in 0..<size {
                let e = slot < inCollection.count ? inCollection[slot] : inCollection[ri(inCollection.count)]
                if !(membership[e]?.contains(collections[c].id) ?? false) { membership[e, default: []].append(collections[c].id) }
                slot += 1
            }
        }
        // dates: 145 in May 2026, then Jun 24, Jul 29, Aug 19, Sep 11, Oct 25, Nov 9
        let monthStarts: [(Double, Int)] = [(1_777_593_600, 145), (1_780_272_000, 24), (1_782_864_000, 29), (1_785_542_400, 19),
                                            (1_788_220_800, 11), (1_790_812_800, 25), (1_793_491_200, 9)]
        var created: [Date] = []
        for (start, n) in monthStarts { for _ in 0..<n { created.append(Date(timeIntervalSince1970: start + rnd() * 27 * 86_400)) } }
        created = shuffled(created)
        // photo sizes like T's: long edge 10 % ≤ 600, 40 % ≤ 1320, 30 % ≤ 3000, 15 % = 4032, 5 % 5712 / 8064; 43 % portrait
        func photoSize() -> (Int, Int, Bool) {
            let r = rnd()
            let long = r < 0.10 ? 450 + ri(150) : r < 0.50 ? 600 + ri(720) : r < 0.80 ? 1320 + ri(1680) : r < 0.95 ? 4032 : (rnd() < 0.6 ? 5712 : 8064)
            let short = Int(Double(long) * (rnd() < 0.7 ? 0.75 : 0.5625))
            let portrait = rnd() < 0.43
            return portrait ? (short, long, rnd() < 0.2) : (long, short, rnd() < 0.2)
        }
        var videos: [String] = []
        var videoBudget = 18
        let chatIDs = (0..<7).map { UUID(uuidString: String(format: "C4A71000-0000-4000-8000-%012d", $0))! }
        for e in idx {
            autoreleasepool {
                let id = String(format: "9E9F2000-0000-4000-8000-%012d", e + 1)
                let dir = root.appendingPathComponent("nodes/\(id)")
                try? fm.createDirectory(at: dir.appendingPathComponent("items"), withIntermediateDirectories: true)
                let t0 = created[e]
                let updated = min(t0.addingTimeInterval(rnd() * 20 * 86_400), Date(timeIntervalSince1970: 1_795_000_000))
                var items: [NodeItem] = []
                var cover: String?
                if let w = wordsFor[e] {
                    let extra = rnd() < 0.18 ? 1 + ri(rnd() < 0.1 ? 5 : 1) : 0
                    let ci = checkEntries.firstIndex(of: e), ti = tableEntries.firstIndex(of: e)
                    items.append(NodeItem(id: id + "-note", type: .text, createdAt: t0,
                                          content: note(words: w, headings: headingSet.contains(e), list: listSet.contains(e),
                                                        checks: ci.map { checkCounts[$0] } ?? 0, tableRows: ti.map { tableRows[$0] } ?? 0),
                                          displayName: nil, isExpanded: true, updatedAt: updated))
                    for k in 0..<extra {
                        items.append(NodeItem(id: id + "-note\(k + 2)", type: .text, createdAt: t0, content: para(), displayName: nil, isExpanded: true, updatedAt: updated))
                    }
                }
                if let gi = galleryEntries.firstIndex(of: e) {
                    let count = galleryCounts[gi]
                    let media: [GalleryItem] = (0..<count).map { k in
                        let pid = String(format: "%08X-2000-4000-8000-%012d", e + 1, k)
                        if k > 0 && videoBudget > 0 && (rnd() < 0.12 || count == 33 && k < 4) {
                            videoBudget -= 1
                            let file = "items/\(pid).mp4"
                            videos.append("nodes/\(id)/\(file)")
                            return GalleryItem(id: pid, mediaType: .video, file: file, aspectRatio: rnd() < 0.5 ? 16.0 / 9.0 : 9.0 / 16.0, capturedAt: t0, originalName: nil)
                        }
                        let (w, h, png) = photoSize()
                        let file = "items/\(pid).\(png ? "png" : "jpg")"
                        autoreleasepool {
                            let jpeg = k % 3 == 0 ? syntheticLandscapeJPEG(width: w, height: h, seed: e * 100 + k)
                                : syntheticPhotoJPEG(width: w, height: h, seed: UInt64(e * 100 + k + 1) &* 0x9E3779B97F4A7C15)
                            let data = png ? (UIImage(data: jpeg)?.pngData() ?? jpeg) : jpeg
                            try? data.write(to: dir.appendingPathComponent(file), options: .atomic)
                        }
                        return GalleryItem(id: pid, mediaType: .image, file: file, aspectRatio: Double(w) / Double(h), capturedAt: t0, originalName: nil)
                    }
                    var gallery = NodeItem(id: id + "-media", type: .imageVideo, createdAt: t0)
                    gallery.displayName = "Photos"; gallery.mediaItems = media; gallery.isExpanded = true; gallery.updatedAt = updated
                    items.insert(gallery, at: rnd() < 0.5 ? 0 : items.count)
                    cover = media.first(where: { $0.mediaType == .image })?.file
                }
                if let li = linkEntries.firstIndex(of: e) {
                    let links: [LinkItem] = (0..<linkCounts[li]).map { k in
                        let lid = String(format: "%08X-2000-4000-A000-%012d", e + 1, k)
                        var l = LinkItem(id: lid, url: "https://example.com/\(words[ri(words.count)])/\(e)/\(k)", capturedAt: t0)
                        l.title = title(); l.description = rnd() < 0.6 ? summary() : nil; l.siteName = "example.com"
                        if li < 23 || (li < 40 && k == 0 && rnd() < 0.4) {
                            let file = "\(lid).og.jpg"
                            autoreleasepool { try? syntheticLandscapeJPEG(width: 1200, height: 630, seed: e * 7 + k).write(to: dir.appendingPathComponent("items/\(file)"), options: .atomic) }
                            l.imageFile = file
                        }
                        return l
                    }
                    var item = NodeItem(id: id + "-links", type: .link, createdAt: t0)
                    item.linkItems = links; item.url = links[0].url; item.title = links[0].title; item.isExpanded = true; item.updatedAt = updated
                    items.append(item)
                    if cover == nil, li < 29, let f = links.first(where: { $0.imageFile != nil })?.imageFile { cover = "items/\(f)" }
                }
                if audioEntries.contains(e) {
                    let secs = 2 + rnd() * 73
                    writeSpeechShapedTone(to: dir.appendingPathComponent("items/\(id)-audio.m4a"), seconds: secs)
                    var voice = NodeItem.audio(itemID: id + "-audio", file: "items/\(id)-audio.m4a", transcript: para(), duration: secs)
                    voice.displayName = "Voice"; voice.isExpanded = true; voice.updatedAt = updated
                    items.append(voice)
                }
                if let di = docEntries.firstIndex(of: e) {
                    let docs: [DocumentItem] = (0..<docCounts[di]).map { k in
                        let did = String(format: "%08X-2000-4000-9000-%012d", e + 1, k)
                        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
                            for page in 0..<(1 + ri(12)) {
                                ctx.beginPage()
                                ("Page \(page + 1). " + para() + "\n\n" + para() as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 648),
                                                                                     withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                            }
                        }
                        try? data.write(to: dir.appendingPathComponent("items/\(did).pdf"), options: .atomic)
                        return DocumentItem(id: did, filePath: "items/\(did).pdf", fileName: "Document \(k + 1).pdf", fileType: "pdf",
                                            documentTitle: nil, extractedText: nil, thumbnailFile: nil, pageCount: nil, wordCount: nil, capturedAt: t0)
                    }
                    var docItem = NodeItem(id: id + "-docs", type: .document, createdAt: t0, file: docs[0].filePath,
                                           displayName: docs.count >= 2 ? "Documents" : nil, isExpanded: true, updatedAt: updated, documentItems: docs)
                    docItem.documentViewMode = docs.count >= 2 ? .carousel : nil
                    items.append(docItem)
                }
                if chatEntries.contains(e) {
                    var c = NodeItem(id: id + "-chats", type: .chats, createdAt: t0)
                    c.chatSessionIDs = [chatIDs[ri(chatIDs.count)].uuidString]; c.isExpanded = true
                    items.append(c)
                }
                if items.isEmpty {
                    var l = NodeItem(id: id + "-links", type: .link, createdAt: t0)
                    let one = LinkItem(id: String(format: "%08X-2000-4000-A000-%012d", e + 1, 99), url: "https://example.com/x/\(e)", capturedAt: t0)
                    l.linkItems = [one]; l.url = one.url; l.isExpanded = true
                    items.append(l)
                }
                var node = Node(id: id, createdAt: t0, updatedAt: updated, title: title(), summary: rnd() < 0.95 ? summary() : "",
                                tags: Array(shuffled(tagNames).prefix(tagCounts[e % tagCounts.count])), items: items, entrySchemaVersion: 4)
                node.descriptionOnCard = rnd() < 0.99
                node.collectionIDs = membership[e] ?? []
                node.coverImageRelativePath = cover
                try? JSONEncoder.airPad.encode(node).write(to: dir.appendingPathComponent("node.json"), options: .atomic)
            }
        }
        let cols = collections.map { ["id": $0.id, "name": $0.name] }
        if let data = try? JSONSerialization.data(withJSONObject: cols, options: [.prettyPrinted]) {
            try? data.write(to: root.appendingPathComponent("collections.json"), options: .atomic)
        }
        let chatLengths = [2, 4, 5, 5, 7, 10, 16]
        let chats: [Chat] = chatIDs.enumerated().map { c, cid in
            let t = created[ri(created.count)]
            var messages: [ChatSession.Message] = []
            for _ in 0..<(chatLengths[c] / 2) {
                messages.append(ChatSession.Message(role: .user, text: lineFrom("chatq") ?? (String(fallbackSentence(10).dropLast()) + "?")))
                messages.append(ChatSession.Message(role: .assistant, text: pickBlock("chata") ?? para()))
            }
            return Chat(id: cid, title: title(), createdAt: t, updatedAt: t, messages: messages)
        }
        try? JSONEncoder.airPad.encode(chats).write(to: root.appendingPathComponent("chats.json"), options: .atomic)
        try? videos.joined(separator: "\n").write(to: root.appendingPathComponent("realistic-videos.txt"), atomically: true, encoding: .utf8)
        try? Data("262".utf8).write(to: marker, options: .atomic)
        print("[RealisticLibrary] seeded 262 entries, \(collections.count) collections, \(chats.count) chats, \(videos.count) videos, corpus blocks \(blocks.values.map(\.count).reduce(0, +)) at \(root.path)")
    }
    #endif

    private func trySetupICloud() async -> Bool {
        let identifier = containerIdentifier
        // url(forUbiquityContainerIdentifier:) can block — keep it on this actor's executor
        // which is off the main thread.
        let containerURL = FileManager.default.url(forUbiquityContainerIdentifier: identifier)
        guard let containerURL else { return false }

        let root = containerURL.appendingPathComponent("Documents")
        do {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("nodes"),
                withIntermediateDirectories: true
            )
            rootURL = root
            isAvailable = true
            usingLocalFallback = false
            return true
        } catch {
            return false
        }
    }

    private func trySetupLocalFallback() {
        guard let localDocs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        ).first else { return }

        let root = localDocs.appendingPathComponent("AirPad")
        do {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("nodes"),
                withIntermediateDirectories: true
            )
            rootURL = root
            isAvailable = true
            usingLocalFallback = true
        } catch {
            isAvailable = false
        }
    }

    /// The resolved container root (nil before `setup()`). Exposed for
    /// `SampleLibrarySeeder`, which operates on explicit URLs so it stays testable.
    func containerRootURL() -> URL? { rootURL }

    /// Brief V — classify the resolved storage root for the one-line launch
    /// diagnostic. `scratch`/`field-scratch` are the DEBUG throwaway roots (only
    /// reached via `-SampleSeedDemo` / `-FieldFixtureNode`); `icloud` is the real
    /// ubiquity container; `local` is the no-iCloud fallback. Reading `scratch`
    /// here on a device is the fingerprint of a launch that carried the demo arg.
    func storageDiagnostic() -> (kind: String, path: String, fallback: Bool) {
        guard let root = rootURL else { return ("none", "-", usingLocalFallback) }
        let path = root.path
        let kind: String
        if path.contains("AirPadSampleDemoScratch") { kind = "scratch" }
        else if path.contains("AirPadUITestScratch") { kind = "uitest" }
        else if path.contains("AirPadCorpusFixtureScratch") { kind = "corpus-fixture" }
        else if path.contains("AirPadFieldFixtureScratch") { kind = "field-scratch" }
        else if path.contains("Mobile Documents") || path.contains("com~apple~CloudDocs") { kind = "icloud" }
        else if usingLocalFallback { kind = "local" }
        else if Self.isTwoDeviceRoot(path) { kind = "two-device" }
        else { kind = "unknown" }
        return (kind, path, usingLocalFallback)
    }

    // MARK: - Nodes

    /// Mac batch B1 — writes the entry through the one funnel with the stamp of the version this copy came from
    /// (`node.syncBase`); a different version on disk is merged, not overwritten. The outcome carries the new stamp
    /// and, after a merge, the merged entry for the store to adopt.
    @discardableResult
    func saveNode(_ node: Node, origin: SyncOrigin = .user) throws -> LibraryFormatGuard.WriteOutcome {
        let root = try requireRoot()
        let nodeDir = root.appendingPathComponent("nodes/\(node.id)")
        if origin == .background, node.syncBase.map({ !$0.hash.isEmpty }) == true,
           !FileManager.default.fileExists(atPath: nodeDir.path) {
            var o = LibraryFormatGuard.WriteOutcome()   // deleted on another device: a background pass doesn't bring it back
            o.deletedElsewhere = true; o.skipped = true
            return o
        }
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        let data = try JSONEncoder.airPad.encode(node)
        return try LibraryFormatGuard.write(data, to: nodeDir.appendingPathComponent("node.json"),
                                            entryBase: node.syncBase, origin: origin)
    }

    // MARK: - B1: coordinated reads, download status, conflicts, reload

    nonisolated static func isTwoDeviceRoot(_ path: String) -> Bool {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "TwoDeviceRoot") == path
        #else
        return false
        #endif
    }

    /// A coordinated read of one library file (iCloud never swaps it mid-read); remembered as the base of this
    /// device's next three-way merge of it.
    static func readLibraryFile(_ url: URL) throws -> Data {
        var data: Data?
        var readError: Error?
        var coordError: NSError?
        NSFileCoordinator(filePresenter: LibraryWatcher.presenter).coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            do { data = try Data(contentsOf: u) } catch { readError = error }
        }
        if let readError { throw readError }
        if let coordError { throw coordError }
        guard let data else { throw CocoaError(.fileReadUnknown) }
        SyncBases.noteRead(url, data)
        return data
    }

    enum EntryFileState: Equatable { case current, notDownloaded, notCurrent, missing }

    /// Whether this device holds the newest version of an entry. An iCloud placeholder (`.node.json.icloud`, or a
    /// dataless file) is `notDownloaded`; a downloaded file with a newer version still on its way is `notCurrent`.
    /// Not iCloud (local fallback, scratch roots) → `current`. DEBUG harness markers stand in for iCloud's states.
    nonisolated static func entryFileState(_ nodeDir: URL) -> EntryFileState {
        let fm = FileManager.default
        let file = nodeDir.appendingPathComponent("node.json")
        let stub = nodeDir.appendingPathComponent(".node.json.icloud")
        #if DEBUG
        if fm.fileExists(atPath: nodeDir.appendingPathComponent(".harness-not-current").path) { return .notCurrent }
        // Mac fix-up X5 — `-HarnessNotDownloaded <file>`: ids listed in that file (OUTSIDE the library, so emptying it
        // reaches no file presenter) are entries iCloud hasn't downloaded yet; emptying it = they land with no callback.
        if let list = UserDefaults.standard.string(forKey: "HarnessNotDownloaded"),
           let ids = try? String(contentsOfFile: list, encoding: .utf8),
           ids.split(whereSeparator: \.isNewline).contains(Substring(nodeDir.lastPathComponent)) { return .notDownloaded }
        #endif
        if !fm.fileExists(atPath: file.path) {
            return fm.fileExists(atPath: stub.path) ? .notDownloaded : .missing
        }
        let v = try? file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard v?.isUbiquitousItem == true, let status = v?.ubiquitousItemDownloadingStatus else { return .current }
        switch status {
        case .current: return .current
        case .notDownloaded: return .notDownloaded
        default: return .notCurrent
        }
    }

    /// Asks iCloud for the newest version of an entry (no-op off iCloud).
    nonisolated static func startDownload(_ nodeDir: URL) {
        let file = nodeDir.appendingPathComponent("node.json")
        do { try FileManager.default.startDownloadingUbiquitousItem(at: file) }
        catch { /* not ubiquitous (local / scratch): nothing to download */ }
    }

    /// Library presence — could `otherVersions` find anything here (iCloud's conflict flag, a `node N.json` copy, the DEBUG
    /// `.conflicts` folder)? Read-only and nonisolated: the launch read checks every entry at once across the cores.
    nonisolated static func mayHaveOtherVersions(_ nodeDir: URL) -> Bool {
        let file = nodeDir.appendingPathComponent("node.json")
        if (try? file.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?.ubiquitousItemHasUnresolvedConflicts ?? false {
            return true
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: nodeDir.path)) ?? []
        if names.contains(where: { $0 != "node.json" && $0.hasPrefix("node ") && $0.hasSuffix(".json") }) { return true }
        #if DEBUG
        if FileManager.default.fileExists(atPath: nodeDir.appendingPathComponent(".conflicts").path) { return true }
        #endif
        return false
    }

    /// Every other version of an entry that iCloud (or a stand-in) kept beside the current one: NSFileVersion
    /// conflict versions, a renamed copy (`node 2.json`), and under DEBUG the harness's `.conflicts/*.json`.
    private func otherVersions(_ nodeDir: URL) -> [(data: Data, resolve: () -> Void)] {
        let fm = FileManager.default
        let file = nodeDir.appendingPathComponent("node.json")
        var out: [(Data, () -> Void)] = []
        let hasConflicts = (try? file.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?
            .ubiquitousItemHasUnresolvedConflicts ?? false
        if hasConflicts, let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: file) {
            for v in versions {
                if let d = try? Data(contentsOf: v.url) { out.append((d, { v.isResolved = true })) }
            }
            if !versions.isEmpty {
                out.append((Data(), { try? NSFileVersion.removeOtherVersionsOfItem(at: file) }))
            }
        }
        for f in (try? fm.contentsOfDirectory(atPath: nodeDir.path)) ?? []
        where f != "node.json" && f.hasPrefix("node ") && f.hasSuffix(".json") {
            let u = nodeDir.appendingPathComponent(f)
            if let d = try? Data(contentsOf: u) { out.append((d, { try? fm.removeItem(at: u) })) }
        }
        #if DEBUG
        let cdir = nodeDir.appendingPathComponent(".conflicts")
        for f in (try? fm.contentsOfDirectory(atPath: cdir.path)) ?? [] where f.hasSuffix(".json") {
            let u = cdir.appendingPathComponent(f)
            if let d = try? Data(contentsOf: u) { out.append((d, { try? fm.removeItem(at: u) })) }
        }
        #endif
        return out
    }

    /// Folds every other version of an entry into its `node.json` (per-field / per-item merge, losers into
    /// `versions.json`), then marks them resolved. Returns how many versions were folded in.
    @discardableResult
    func resolveConflicts(_ nodeDir: URL) -> Int {
        let others = otherVersions(nodeDir)
        guard !others.isEmpty else { return 0 }
        let file = nodeDir.appendingPathComponent("node.json")
        var folded = 0
        for other in others {
            guard !other.data.isEmpty, !LibraryFormatGuard.mergeOffForControl else { other.resolve(); continue }
            guard let current = try? Self.readLibraryFile(file), let cur = SyncJSON.object(current),
                  let alt = SyncJSON.object(other.data) else { continue }
            if LibraryFormatGuard.isNewer(other.data, file: "node.json") { continue }   // S0: leave a newer version alone
            let a = EntryMerge.Side(obj: cur, rev: EntryMerge.adopt(cur))
            let b = EntryMerge.Side(obj: alt, rev: EntryMerge.adopt(alt))
            if a.rev.hash == b.rev.hash { other.resolve(); continue }   // same content: nothing to fold
            let m = EntryMerge.merge(a, b)
            var obj = m.obj
            obj.removeValue(forKey: EntryMerge.stampKey)
            var rev = m.rev
            rev.d = SyncDevice.id; rev.n = SyncDevice.nextCounter(); rev.t = Date().timeIntervalSince1970
            rev.vv[SyncDevice.id] = rev.n
            let (final, _) = EntryMerge.stamped(obj, rev)
            guard let bytes = SyncJSON.data(final) else { continue }
            do {
                // Base = the current file: a plain stamped write of the merged entry (no second merge).
                try LibraryFormatGuard.write(bytes, to: file, entryBase: a.rev, origin: .user, asStamped: true)
                let hist = EntryHistory.records(m.losers, names: m.rev.names)
                if !hist.isEmpty, let h = SyncJSON.data(EntryHistory.file(hist)) {
                    _ = try? LibraryFormatGuard.write(h, to: nodeDir.appendingPathComponent(EntryHistory.fileName))
                }
                other.resolve()
                folded += 1
                print("[Sync] folded a conflict version of \(nodeDir.lastPathComponent) into node.json; kept \(hist.count) version(s)")
            } catch {
                print("[Sync] conflict fold failed for \(nodeDir.lastPathComponent): \(error)")
            }
        }
        return folded
    }

    enum ReloadResult { case node(Node), missing, notDownloaded, notCurrent }

    /// One entry as it is on disk now (after folding in any conflict versions), with its stamp.
    func reloadNode(id: String) -> ReloadResult {
        guard let root = rootURL else { return .missing }
        let dir = root.appendingPathComponent("nodes/\(id)")
        mergeDuplicateDirs(root: root, ids: [id])
        switch Self.entryFileState(dir) {
        case .missing: return .missing
        case .notDownloaded: Self.startDownload(dir); return .notDownloaded
        case .notCurrent: Self.startDownload(dir); return .notCurrent
        case .current: break
        }
        resolveConflicts(dir)
        guard let data = try? Self.readLibraryFile(dir.appendingPathComponent("node.json")),
              var node = try? JSONDecoder.airPad.decode(Node.self, from: data) else { return .missing }
        if dropIfDeleted(id: id, dir: dir, data: data) { return .missing }   // F1
        if node.entrySchemaVersion > LibraryFormatGuard.entrySchemaVersion {
            LibraryFormatGuard.markNewer("nodes/\(id)/node.json v\(node.entrySchemaVersion)")
        }
        node.syncBase = SyncJSON.object(data).map(EntryMerge.adopt)
        return .node(node)
    }

    /// ★ Review round 3 — the library folder is known (`setup` has run). Before it, `fileState` says `.current` for any id
    /// and nothing can be saved: the share inbox waits.
    func hasLibraryRoot() -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DebugNoLibraryRoot") { return false }   // the share matrix's no-folder row
        #endif
        return rootURL != nil
    }

    /// Download state of one entry (for the open entry's "Catching up…").
    func fileState(id: String) -> EntryFileState {
        guard let root = rootURL else { return .current }
        let dir = root.appendingPathComponent("nodes/\(id)")
        let st = Self.entryFileState(dir)
        if st == .notDownloaded || st == .notCurrent { Self.startDownload(dir) }
        return st
    }

    /// iCloud directory conflict copies (`nodes/<id> 2/`): fold the copy's entry into `nodes/<id>/node.json`, move
    /// over any file the copy has that the original lacks (media), then remove the copy. Replaces BN0's
    /// "keep the newest, ignore the other" (which dropped the other device's edits).
    private func mergeDuplicateDirs(root: URL, ids: Set<String>?) {
        let fm = FileManager.default
        let nodes = root.appendingPathComponent("nodes")
        for dir in (try? fm.contentsOfDirectory(atPath: nodes.path)) ?? [] {
            let id = LibraryWatcher.entryID(fromDir: dir)
            guard id != dir, ids?.contains(id) ?? true else { continue }
            let copy = nodes.appendingPathComponent(dir), main = nodes.appendingPathComponent(id)
            guard let copyData = try? Data(contentsOf: copy.appendingPathComponent("node.json")),
                  let copyNode = SyncJSON.object(copyData), copyNode["id"] as? String == id else { continue }
            if !fm.fileExists(atPath: main.appendingPathComponent("node.json").path) {
                try? fm.createDirectory(at: main, withIntermediateDirectories: true)
            }
            // Move over files the original lacks (never overwrite one it has).
            if let e = fm.enumerator(at: copy, includingPropertiesForKeys: [.isDirectoryKey]) {
                for case let u as URL in e {
                    let rel = String(u.standardizedFileURL.path.dropFirst(copy.standardizedFileURL.path.count + 1))
                    guard rel != "node.json", (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
                    let dst = main.appendingPathComponent(rel)
                    if !fm.fileExists(atPath: dst.path) {
                        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? fm.copyItem(at: u, to: dst)
                    }
                }
            }
            let mainFile = main.appendingPathComponent("node.json")
            if !fm.fileExists(atPath: mainFile.path) {
                guard (try? LibraryFormatGuard.write(copyData, to: mainFile, origin: .user, asStamped: true)) != nil else { continue }
            } else {
                // Stage the copy as a conflict version of the original and fold it in.
                let staged = main.appendingPathComponent("node \(UUID().uuidString.prefix(6)).json")
                guard (try? copyData.write(to: staged, options: .atomic)) != nil else { continue }
                resolveConflicts(main)
                guard !fm.fileExists(atPath: staged.path) else { continue }   // fold failed: keep the copy
            }
            try? fm.removeItem(at: copy)
            print("[Sync] merged directory copy '\(dir)' into nodes/\(id)")
        }
    }

    /// Library-wide files with other versions kept beside them (an iCloud conflict, or under DEBUG the harness's
    /// `.conflicts/<file>/*.json`): each is united into the current file (no common base → nothing dropped).
    static let aggregateFiles = ["tags.json", "collections.json", "field_definitions.json", "chats.json", "chat_reading.json",
                                 "canvas_layout.json", "territory_layout.json",
                                 Tombstones.fileName, CollectionColors.fileName]

    func resolveAggregateConflicts(_ names: Set<String>?) {
        guard let root = rootURL else { return }
        let fm = FileManager.default
        for name in Self.aggregateFiles where names?.contains(name) ?? true {
            let url = root.appendingPathComponent(name)
            var others: [(Data, () -> Void)] = []
            let hasConflicts = (try? url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?
                .ubiquitousItemHasUnresolvedConflicts ?? false
            if hasConflicts, let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) {
                for v in versions { if let d = try? Data(contentsOf: v.url) { others.append((d, { v.isResolved = true })) } }
                if !versions.isEmpty { others.append((Data(), { try? NSFileVersion.removeOtherVersionsOfItem(at: url) })) }
            }
            #if DEBUG
            let cdir = root.appendingPathComponent(".conflicts/\(name)")
            for f in (try? fm.contentsOfDirectory(atPath: cdir.path)) ?? [] where f.hasSuffix(".json") {
                let u = cdir.appendingPathComponent(f)
                if let d = try? Data(contentsOf: u) { others.append((d, { try? fm.removeItem(at: u) })) }
            }
            #endif
            for (data, resolve) in others {
                guard !data.isEmpty else { resolve(); continue }
                guard let cur = try? Self.readLibraryFile(url), let curV = SyncJSON.any(cur), let altV = SyncJSON.any(data) else { continue }
                let merged = AggregateMerge.merge3(file: name, base: nil, mine: curV, disk: altV)
                guard let bytes = SyncJSON.data(merged) else { continue }
                if (try? LibraryFormatGuard.write(bytes, to: url)) != nil {
                    resolve()
                    print("[Sync] folded a conflict version of \(name)")
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .librarySyncChanged, object: nil,
                                                        userInfo: ["nodes": Set<String>(), "files": Set([name])])
                    }
                }
            }
        }
    }

    // MARK: - B1f: version history

    func loadHistory(nodeID: String) -> [[String: Any]] {
        guard let root = rootURL else { return [] }
        let url = root.appendingPathComponent("nodes/\(nodeID)/\(EntryHistory.fileName)")
        guard FileManager.default.fileExists(atPath: url.path), let d = try? Self.readLibraryFile(url) else { return [] }
        return EntryHistory.records(in: SyncJSON.any(d))
    }

    /// Moves records forward (seen / restored), or adds new ones (a restore keeps what it replaced).
    func updateHistory(nodeID: String, records: [[String: Any]]) throws {
        let root = try requireRoot()
        let url = root.appendingPathComponent("nodes/\(nodeID)/\(EntryHistory.fileName)")
        guard let d = SyncJSON.data(EntryHistory.file(records)) else { return }
        try LibraryFormatGuard.write(d, to: url)
    }

    /// B1 — entries iCloud is still downloading at the last full load (placeholders / not current).
    private(set) var waitingForDownload: Set<String> = []

    /// Set once the entries' versions have been looked at (the scan, or a full load).
    private var entriesScanned = false

    /// 1.0r S0 — reads only each entry's version (no full decode) so the share inbox can be held BEFORE the load
    /// when the library is newer. Stops at the first newer entry.
    func scanForNewerEntries() {
        guard !entriesScanned else { return }
        entriesScanned = true
        guard let root = rootURL, !LibraryFormatGuard.isReadOnly,
              let dirs = try? FileManager.default.contentsOfDirectory(
                at: root.appendingPathComponent("nodes"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else { return }
        for dir in dirs {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("node.json")),
                  LibraryFormatGuard.isNewer(data, file: "node.json") else { continue }
            LibraryFormatGuard.markNewer("nodes/\(dir.lastPathComponent)/node.json")
            return
        }
    }

    /// Batch B fix-up F1 — a delete leaves a tombstone first (`deleted.json`): `seen` is the version vector of what
    /// this device held of the entry, joined with the stamp on disk, so another device's copy of the same version can
    /// never bring it back; only a user edit this device never saw can.
    func deleteNode(id: String, seen: [String: Int] = [:]) throws {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let nodeDir = root.appendingPathComponent("nodes/\(id)")
        var vv = seen
        if let d = try? Data(contentsOf: nodeDir.appendingPathComponent("node.json")), let o = SyncJSON.object(d) {
            for (dev, n) in EntryMerge.adopt(o).vv { vv[dev] = max(vv[dev] ?? 0, n) }
        }
        try Tombstones.record(id: id, seen: vv, root: root)
        if FileManager.default.fileExists(atPath: nodeDir.path) {
            try FileManager.default.removeItem(at: nodeDir)
        }
    }

    /// F1 — a version of a deleted entry the delete saw (another device's stale copy, or one iCloud brought back):
    /// removed again, so the delete reaches every device.
    private func dropIfDeleted(id: String, dir: URL, data: Data) -> Bool {
        guard let root = rootURL, Tombstones.deletes(id: id, root: root, version: data) else { return false }
        var coordError: NSError?
        NSFileCoordinator(filePresenter: LibraryWatcher.presenter).coordinate(writingItemAt: dir, options: .forDeleting, error: &coordError) { u in
            try? FileManager.default.removeItem(at: u)
        }
        print("[Sync] \(id) has a tombstone that covers this copy — removed (deleted on another device)")
        return true
    }

    func loadAllNodes() throws -> [Node] {
        let root = try requireRoot()
        let nodesDir = root.appendingPathComponent("nodes")

        let contents = try FileManager.default.contentsOfDirectory(
            at: nodesDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )

        #if DEBUG
        // A3 — `-LoadLatencyMs <n>`: hold the listed load for n ms, as a slow iCloud read on device does (T's library
        // takes seconds to load there), so a capture made during launch meets the load mid-flight.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-LoadLatencyMs"),
           i + 1 < ProcessInfo.processInfo.arguments.count, let ms = Double(ProcessInfo.processInfo.arguments[i + 1]) {
            Thread.sleep(forTimeInterval: ms / 1000)
        }
        #endif
        // Decode every `<dir>/node.json`, remembering its directory for conflict diagnosis.
        // (A file-level iCloud conflict copy — `node 2.json` — is IGNORED here because we only
        //  read `node.json`; a DIRECTORY-level conflict — `nodes/<id> 2/node.json` — is not, and
        //  is the duplicate-id source below.)
        // Mac batch B1 — fold iCloud directory copies (`nodes/<id> 2/`) into their entry first.
        if contents.contains(where: { LibraryWatcher.entryID(fromDir: $0.lastPathComponent) != $0.lastPathComponent }) {
            mergeDuplicateDirs(root: root, ids: nil)
        }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: nodesDir, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? contents
        var decoded: [(node: Node, dir: String)] = []
        var waiting: Set<String> = []
        #if DEBUG || PERFLOG
        // Library presence — `-LaunchClock`: where the entries' read spends its time (ms per phase).
        var ph = [0.0, 0.0, 0.0], pt = CFAbsoluteTimeGetCurrent()
        func lap(_ i: Int) { let n = CFAbsoluteTimeGetCurrent(); ph[i] += (n - pt) * 1000; pt = n }
        defer { if LaunchClock.on { LaunchClock.mark("read.phases", String(format: "state + conflicts %.0f · read + decode + base (parallel) %.0f · drop + collect %.0f ms", ph[0], ph[1], ph[2])) } }
        #else
        func lap(_ i: Int) {}
        #endif
        // 1 · what iCloud has of each entry and whether it has other versions: read-only checks, across the cores
        // (library presence: one at a time they were 0.5–0.65 s of the iPhone Simulator's launch for 210–262 entries).
        // Then in order: download requests, and the rare fold of another version (a write) where a check found one.
        #if DEBUG || PERFLOG
        let serialChecks = ProcessInfo.processInfo.arguments.contains("-LoadSerial")
        #else
        let serialChecks = false
        #endif
        final class Check: @unchecked Sendable { var state: EntryFileState = .missing; var others = false }
        let checks = dirs.map { _ in Check() }
        let probe: (Int) -> Void = { i in
            checks[i].state = Self.entryFileState(dirs[i])
            if checks[i].state == .current || checks[i].state == .notCurrent { checks[i].others = Self.mayHaveOtherVersions(dirs[i]) }
        }
        if serialChecks { for i in dirs.indices { probe(i) } } else { DispatchQueue.concurrentPerform(iterations: dirs.count, execute: probe) }
        var ready: [URL] = []
        for (nodeDir, check) in zip(dirs, checks) {
            // B1 — an entry iCloud hasn't downloaded yet is no longer skipped silently: ask for it, and the store
            // shows "Catching up…" until it lands (the watcher then loads it).
            switch check.state {
            case .missing: continue
            case .notDownloaded:
                Self.startDownload(nodeDir); waiting.insert(nodeDir.lastPathComponent); continue
            case .notCurrent:
                Self.startDownload(nodeDir); waiting.insert(nodeDir.lastPathComponent)
            case .current: break
            }
            if check.others { resolveConflicts(nodeDir) }   // (no other version: resolveConflicts did nothing)
            ready.append(nodeDir)
        }
        lap(0)
        // 2 · Library presence (2026-12-16) — the read, the decode and the sync base of every entry, across the cores.
        // One at a time they were ~0.85 s for 262 entries on the Mac (the base, a second parse and a hash of the whole
        // entry, ~0.48 s of it), all of it before the first entry could be shown. Each is pure (a coordinated read, a
        // decode, a hash of that entry's own bytes); the results are collected in order below, so the outcome is the
        // same as the loop it replaces: the first read or decode error still fails the load, a tombstoned copy is
        // still removed before its decode error could count.
        final class Slot: @unchecked Sendable {
            var data: Data?, node: Node?, base: EntryRevision?, readError: Error?, decodeError: Error?
        }
        let slots = ready.map { _ in Slot() }
        let work: (Int) -> Void = { i in
            let slot = slots[i]
            do { slot.data = try Self.readLibraryFile(ready[i].appendingPathComponent("node.json")) }
            catch { slot.readError = error; return }
            guard let data = slot.data else { return }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601   // = JSONDecoder.airPad, one per entry
            do { slot.node = try decoder.decode(Node.self, from: data) } catch { slot.decodeError = error; return }
            slot.base = SyncJSON.object(data).map(EntryMerge.adopt)   // B1 — the version this copy came from
        }
        #if DEBUG || PERFLOG
        let serial = ProcessInfo.processInfo.arguments.contains("-LoadSerial")   // the A/B: one entry at a time, as before
        #else
        let serial = false
        #endif
        if serial { for i in ready.indices { work(i) } } else { DispatchQueue.concurrentPerform(iterations: ready.count, execute: work) }
        lap(1)
        // 3 · in order, as before.
        for (nodeDir, slot) in zip(ready, slots) {
            if let e = slot.readError { throw e }
            guard let data = slot.data else { continue }
            if dropIfDeleted(id: nodeDir.lastPathComponent, dir: nodeDir, data: data) { continue }   // F1
            if let e = slot.decodeError { throw e }
            guard var node = slot.node else { continue }
            node.syncBase = slot.base
            if node.entrySchemaVersion > LibraryFormatGuard.entrySchemaVersion {   // 1.0r S0 forward-format guard
                LibraryFormatGuard.markNewer("nodes/\(nodeDir.lastPathComponent)/node.json v\(node.entrySchemaVersion)")
            }
            decoded.append((node, nodeDir.lastPathComponent))
        }
        lap(2)
        entriesScanned = true   // 1.0r S0 — every entry's version was just checked
        waitingForDownload = waiting
        if !waiting.isEmpty { print("[Sync] \(waiting.count) entr\(waiting.count == 1 ? "y" : "ies") still downloading from iCloud") }
        return Self.dedupById(decoded)
    }

    /// Brief BN0 — DEDUP nodes by id at the load boundary, the source fix for the BQ crash. An
    /// iCloud DIRECTORY conflict copy (`nodes/<id> 2/`) or a double import yields two directories
    /// whose `node.json` share an id; loading both put a duplicate id into `nodes`, trapping every
    /// `Dictionary(uniqueKeysWithValues:)` over the corpus (`_assertionFailure`, the crash). Keep the
    /// NEWEST by `updatedAt` (the live edit wins the conflict), ignore the stale copy, and LOG the
    /// losing directory so the conflict is visible for cleanup. No data is deleted — the losing
    /// directory is left on disk untouched. Pure + `static` so a self-test can exercise it.
    static func dedupById(_ decoded: [(node: Node, dir: String)]) -> [Node] {
        var byID: [String: (node: Node, dir: String)] = [:]
        var duplicates = 0
        for entry in decoded {
            guard let existing = byID[entry.node.id] else { byID[entry.node.id] = entry; continue }
            duplicates += 1
            let winner = entry.node.updatedAt > existing.node.updatedAt ? entry : existing
            let loser  = entry.node.updatedAt > existing.node.updatedAt ? existing : entry
            byID[entry.node.id] = winner
            print("[Load] BN0 ⚠️ duplicate node id \(entry.node.id) — kept dir '\(winner.dir)' (updatedAt \(winner.node.updatedAt)), IGNORED dir '\(loser.dir)' (likely an iCloud conflict copy or double import)")
        }
        if duplicates > 0 { print("[Load] BN0 — deduped \(duplicates) duplicate node id(s) on load") }
        return byID.values.map { $0.node }
    }

    // MARK: - Block embedding sidecar

    /// Per-node block-embedding sidecar at `nodes/<nodeID>/blocks.json`.
    /// Derived data — regenerable from node text via `BlockChunker`. Lives
    /// inside the node's own directory so `deleteNode` (which removes the
    /// whole directory) auto-cleans it; no symmetric delete method is
    /// needed.
    func saveBlockIndex(_ index: NodeBlockIndex, forNodeID nodeID: String) throws {
        let root = try requireRoot()
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        let data = try JSONEncoder.airPad.encode(index)
        try LibraryFormatGuard.write(data, to: nodeDir.appendingPathComponent("blocks.json"))
    }

    /// Returns nil when the sidecar is absent — callers treat that as
    /// "never built" and trigger a fresh chunk + embed pass. Mirrors
    /// `loadCollections` rather than `loadTags`: missing-file is a
    /// meaningful signal here, not an empty list.
    func loadBlockIndex(forNodeID nodeID: String) throws -> NodeBlockIndex? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("nodes/\(nodeID)/blocks.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder.airPad.decode(NodeBlockIndex.self, from: data)
    }

    // MARK: - Catalog card sidecar

    /// ws-card-catalog step 2a — per-node catalog-card sidecar at
    /// `nodes/<nodeID>/card.json`. Derived data (regenerable from node content).
    /// Lives inside the node's directory so `deleteNode` (which removes the whole
    /// directory) auto-cleans it; no symmetric delete method is needed. Mirrors
    /// `saveBlockIndex` exactly.
    func saveCard(_ card: CatalogCard, forNodeID nodeID: String) throws {
        let root = try requireRoot()
        let nodeDir = root.appendingPathComponent("nodes/\(nodeID)")
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        let data = try JSONEncoder.airPad.encode(card)
        try LibraryFormatGuard.write(data, to: nodeDir.appendingPathComponent("card.json"))
    }

    /// Returns nil when the sidecar is absent — callers treat that as "no card
    /// yet". Mirrors `loadBlockIndex`.
    func loadCard(forNodeID nodeID: String) throws -> CatalogCard? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("nodes/\(nodeID)/card.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder.airPad.decode(CatalogCard.self, from: data)
    }

    // MARK: - Media files

    /// Copies a media file (audio, image, video) into the node's `items/` subdirectory.
    /// - Parameters:
    ///   - nodeID: The node that owns this item.
    ///   - itemID: The item's UUID (used as the filename base).
    ///   - sourceURL: Temporary file to copy from.
    ///   - fileExtension: e.g. `"m4a"`, `"jpg"`.
    func saveItemFile(nodeID: String, itemID: String, sourceURL: URL, fileExtension: String) throws {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let itemsDir = root.appendingPathComponent("nodes/\(nodeID)/items")
        try FileManager.default.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        let destURL = itemsDir.appendingPathComponent("\(itemID).\(fileExtension)")
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
    }

    /// Amend 12-28j — copies a file of one entry (entry-relative path) into an entry's folder: an item copied between
    /// entries brings its picture / document / link image. Reads coordinated (fetches an iCloud placeholder first).
    /// False when the source isn't there.
    func copyNodeFile(fromNodeID: String, relativePath: String, toNodeID: String, toRelativePath: String) throws -> Bool {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let src = root.appendingPathComponent("nodes/\(fromNodeID)/\(relativePath)")
        let dst = root.appendingPathComponent("nodes/\(toNodeID)/\(toRelativePath)")
        let fm = FileManager.default
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        var copied = false
        var copyError: Error?
        var coordError: NSError?
        NSFileCoordinator(filePresenter: LibraryWatcher.presenter).coordinate(readingItemAt: src, options: [], error: &coordError) { u in
            guard fm.fileExists(atPath: u.path) else { return }
            do {
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: u, to: dst)
                copied = true
            } catch { copyError = error }
        }
        if let copyError { throw copyError }
        if let coordError, coordError.code != NSFileReadNoSuchFileError { throw coordError }
        return copied
    }

    /// Stage 3.1b — deletes the media file for an entry. Symmetric to
    /// `saveItemFile`. Returns `true` if a file was found and removed,
    /// `false` if no file existed at the expected path (already gone, never
    /// created, or corrupted state). Only throws on actual filesystem errors
    /// (permissions, disk full, root unavailable) — missing-file is a
    /// recoverable no-op so `CorpusStore.deleteEntry` can still remove the
    /// orphaned entry from `node.items`.
    @discardableResult
    func deleteItemFile(nodeID: String, itemID: String, fileExtension: String) throws -> Bool {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("nodes/\(nodeID)/items/\(itemID).\(fileExtension)")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        try FileManager.default.removeItem(at: fileURL)
        return true
    }

    /// Test-only sibling check used by `EntryDeletionDiagnostic` to assert
    /// the file is gone from disk after a delete cycle. Lives here (not in
    /// the diagnostic) so the diagnostic doesn't have to know how the actor
    /// composes its root URL — single source of truth for item-path resolution.
    func itemFileExists(nodeID: String, itemID: String, fileExtension: String) -> Bool {
        guard let root = rootURL else { return false }
        let fileURL = root.appendingPathComponent("nodes/\(nodeID)/items/\(itemID).\(fileExtension)")
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    // MARK: - Tags

    func saveTags(_ tags: [Tag]) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(tags)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("tags.json"))
    }

    func loadTags() throws -> [Tag] {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("tags.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        return try JSONDecoder.airPad.decode([Tag].self, from: data)
    }

    // MARK: - File resolution

    /// Returns the absolute URL for a relative item path within a node's folder.
    /// e.g. relativePath = "items/abc123.m4a"
    func resolveItemPath(nodeID: String, relativePath: String) -> URL? {
        guard let root = rootURL else { return nil }
        return root.appendingPathComponent("nodes/\(nodeID)/\(relativePath)")
    }

    // MARK: - Collections (Dashboard Stage 3)

    func saveCollections(_ collections: [NodeCollection]) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(collections)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("collections.json"))
    }

    /// Returns nil when the file is absent (first launch). Returns an empty
    /// array when the user has explicitly deleted all their collections.
    /// CorpusStore relies on this distinction to seed defaults exactly once.
    func loadCollections() throws -> [NodeCollection]? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("collections.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        return try JSONDecoder.airPad.decode([NodeCollection].self, from: data)
    }

    /// Mac batch E6 — the chosen collection colours (`collection-colors.json`); empty when the file is absent.
    func loadCollectionColors() throws -> [String: String] {
        let root = try requireRoot()
        let url = root.appendingPathComponent(CollectionColors.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Self.readLibraryFile(url)   // coordinated; the base of the next merge
        if LibraryFormatGuard.isNewer(data, file: CollectionColors.fileName) {
            LibraryFormatGuard.markNewer(CollectionColors.fileName)
        }
        return (try JSONDecoder().decode(CollectionColors.File.self, from: data)).colors
    }

    func saveCollectionColors(_ colors: [String: String]) throws {
        let root = try requireRoot()
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try enc.encode(CollectionColors.File(colors: colors))
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent(CollectionColors.fileName))
    }

    // MARK: - Field definitions (Stage 5.1 — atomic fields)

    /// Write half of the corpus-level field-definition store, at
    /// `<root>/field_definitions.json`. Mirrors `saveCollections` — a single
    /// top-level file beside `nodes/`, one atomic write per change. (No caller
    /// in Stage 1: field creation is a later stage. The symmetric pair lives
    /// here so the I/O layer is complete, matching every other store object.)
    func saveFieldDefinitions(_ store: FieldDefinitionStore) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(store)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("field_definitions.json"))
    }

    /// Returns nil when the file is absent — the normal first-run state (a
    /// corpus with no field definitions yet). CorpusStore treats nil as an
    /// empty definition set and does NOT seed or write anything (unlike
    /// collections/tags, there are no default fields to seed). Mirrors
    /// `loadCollections`.
    func loadFieldDefinitions() throws -> FieldDefinitionStore? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("field_definitions.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        if LibraryFormatGuard.isNewer(data, file: "field_definitions.json") { LibraryFormatGuard.markNewer("field_definitions.json") }   // 1.0r S0
        return try JSONDecoder.airPad.decode(FieldDefinitionStore.self, from: data)
    }

    // MARK: - Chats (clean Chat lane)

    /// Single-file blob at `<root>/chats.json`. Mirrors `collections.json`
    /// / `tags.json` rather than the per-node directory pattern — chats
    /// are small JSON records with no sidecars, and a single file means
    /// one atomic write per upsert. Lives at the same iCloud Drive root
    /// as the corpus so chats sync alongside the user's nodes.
    func saveChats(_ chats: [Chat]) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(chats)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("chats.json"))
    }

    /// nil when the file is absent (first launch / pre-chat install).
    /// Empty array when the user has deleted every chat — distinct
    /// signal so `ChatStore` doesn't try to seed anything on top of an
    /// intentionally-empty state.
    func loadChats() throws -> [Chat]? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("chats.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        return try JSONDecoder.airPad.decode([Chat].self, from: data)
    }

    // MARK: - Chat reading (chat remembers, Part B) — the sidecar released builds never read or write

    func saveChatReading(_ data: Data) throws {
        let root = try requireRoot()
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent(ChatReading.fileName))
    }
    func loadChatReading() throws -> Data? {
        let root = try requireRoot()
        let url = root.appendingPathComponent(ChatReading.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.readLibraryFile(url)
    }

    // MARK: - Canvas layout

    func saveCanvasLayout(_ layout: CanvasLayout) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(layout)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("canvas_layout.json"))
    }

    func loadCanvasLayout() throws -> CanvasLayout? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("canvas_layout.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        if LibraryFormatGuard.isNewer(data, file: "canvas_layout.json") { LibraryFormatGuard.markNewer("canvas_layout.json") }   // 1.0r S0
        return try JSONDecoder.airPad.decode(CanvasLayout.self, from: data)
    }

    // MARK: - Territory layout (tag-anchored Map geography)

    /// Persist the Map's derived card-basis geography so a relaunch RESTORES it
    /// instead of re-deriving + animating it (the map-relayout fix). Separate file
    /// from `canvas_layout.json`: that one is the CANONICAL (non-territory) layout,
    /// written by capture/import/neighborhood/recompute — the territory geography
    /// must never collide with it.
    /// Brief Z Z2 — `territory_layout.json` is now a PER-SCOPE dict
    /// (`CanvasScope.key` → snapshot), so the user map and sample map persist
    /// independently.
    func saveTerritoryLayouts(_ layouts: [String: TerritoryLayoutSnapshot]) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(layouts)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("territory_layout.json"))
    }

    /// Loads the per-scope dict. **Migration:** a pre-Z2 file holds a SINGLE
    /// snapshot object — decode that and wrap it under the `_corpus` key (the user
    /// room), so an existing map restores on the first Z2 launch instead of re-forming.
    func loadTerritoryLayouts() throws -> [String: TerritoryLayoutSnapshot]? {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("territory_layout.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Self.readLibraryFile(fileURL)   // B1: coordinated; the base of the next merge
        if LibraryFormatGuard.isNewer(data, file: "territory_layout.json") { LibraryFormatGuard.markNewer("territory_layout.json") }   // 1.0r S0
        if let dict = try? JSONDecoder.airPad.decode([String: TerritoryLayoutSnapshot].self, from: data) {
            return dict
        }
        if let single = try? JSONDecoder.airPad.decode(TerritoryLayoutSnapshot.self, from: data) {
            return [NodeCollection.corpusID: single]   // pre-Z2 → the user room
        }
        return nil
    }

    // MARK: - Corpus index

    func saveCorpusIndex(_ index: CorpusIndex) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(index)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("corpus_index.json"))
    }

    func loadCorpusIndex() throws -> CorpusIndex {
        let root = try requireRoot()
        let fileURL = root.appendingPathComponent("corpus_index.json")
        let data = try Data(contentsOf: fileURL)
        if LibraryFormatGuard.isNewer(data, file: "corpus_index.json") { LibraryFormatGuard.markNewer("corpus_index.json") }   // 1.0r S0
        return try JSONDecoder.airPad.decode(CorpusIndex.self, from: data)
    }

    /// SB137 Stage A — write the routing diagnostics sidecar so the cosine
    /// distribution can be AirDropped back for offline threshold tuning.
    /// Overwritten on every neighborhood refresh.
    func saveRoutingDiagnostics(_ diagnostics: RoutingDiagnostics) throws {
        let root = try requireRoot()
        let data = try JSONEncoder.airPad.encode(diagnostics)
        try LibraryFormatGuard.write(data, to: root.appendingPathComponent("corpus_routing_diagnostics.json"))
    }

    /// SB137 Stage A — copy the live `corpus_index.json` to
    /// `corpus_index.pre-stageA.json` so a manual revert is possible if the
    /// post-upgrade rebuild produces something obviously broken. Idempotent in
    /// the sense that the backup is overwritten on every call (so a second
    /// upgrade attempt doesn't lose the original); the caller guards by
    /// detecting the v1 → v2 schema transition exactly once.
    func backupCorpusIndexForStageAUpgrade() throws {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let src = root.appendingPathComponent("corpus_index.json")
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let dst = root.appendingPathComponent("corpus_index.pre-stageA.json")
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.copyItem(at: src, to: dst)
    }

    // MARK: - Destructive operations

    /// Deletes every node directory (and all contained media), then recreates an empty
    /// `nodes/` folder, saves an empty canvas layout, and saves an empty tag list.
    func deleteAllData() throws {
        try LibraryFormatGuard.requireWritable()
        let root = try requireRoot()
        let nodesDir = root.appendingPathComponent("nodes")
        if FileManager.default.fileExists(atPath: nodesDir.path) {
            try FileManager.default.removeItem(at: nodesDir)
        }
        try FileManager.default.createDirectory(at: nodesDir, withIntermediateDirectories: true)
        let emptyLayout = CanvasLayout(version: 1, updatedAt: Date(), positions: [:])
        try saveCanvasLayout(emptyLayout)
        try saveTags([])
    }

    // MARK: - Helpers

    private func requireRoot() throws -> URL {
        guard let root = rootURL else { throw ServiceError.storageUnavailable }
        return root
    }

    enum ServiceError: Error {
        case storageUnavailable
    }
}

// MARK: - JSON helpers

extension JSONEncoder {
    static let airPad: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}

extension JSONDecoder {
    static let airPad: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
