import UIKit
import ImageIO
import SwiftUI

/// live-16 — ONE display-size image cache for every surface that shows a photo: the Card view's cards and tiles, the
/// Map's card, the detail hero, the gallery tiles, Quick Capture's hero and the Librarian's thumbnails.
///
/// T: opening an entry flashed a placeholder (first the glass, then the band) before its hero, and the gallery showed
/// grey icon tiles — while the Card he tapped was ALREADY showing that photo. Each surface decoded on its own (most the
/// full original via `UIImage(data:)`, a 108 MB bitmap for a 6000×4500 photo), so nothing could be handed over.
///
///   - Decode at DISPLAY size: ImageIO downsampling (`CGImageSourceCreateThumbnailAtIndex`, decoded immediately) off
///     the main thread, at the view's pixel size rounded UP to a bucket so neighbouring surfaces share entries. Never
///     the full original for display (the fullscreen viewer keeps full resolution for zoom).
///   - Keyed by `<entry id>/<file path relative to the entry>` + bucket, so a view can look itself up SYNCHRONOUSLY on its
///     first frame, before any async path resolution.
///   - Hand-off: `best(path:)` returns the largest cached decode of a file at any size, so the detail hero renders on its
///     first frame from what the card already decoded, then upgrades to its own size in place (no placeholder between).
///   - Prewarm: `CorpusStore.prewarmOpening(_:)` starts the hero + first gallery decodes when an entry is chosen.
///   - Memory: an `NSCache` with a cost limit (bytes), emptied on a memory warning.
///   - Disk (sweep 2b · 4.5, the Mac): under the memory tier, `DisplayImageDiskCache` keeps each decode between launches,
///     so a cold launch reads the small decode instead of decoding the original again.
final class DisplayImageCache: NSObject, NSCacheDelegate, @unchecked Sendable {

    static let shared = DisplayImageCache()

    /// Decode sizes (longest side, pixels). A request rounds UP to the next bucket.
    static let buckets = [256, 512, 768, 1024, 1536, 2048, 3072]
    static func bucket(_ pixels: Int) -> Int { buckets.first { $0 >= pixels } ?? buckets[buckets.count - 1] }
    /// Bytes the cache may hold before it evicts (least recently used first).
    static let costLimit = 150 * 1024 * 1024

    /// The cache key for a file inside an entry: what every surface can compute without touching the disk.
    static func key(nodeID: String, relativePath: String) -> String { "\(nodeID)/\(relativePath)" }
    static func coverKey(_ node: Node) -> String? {
        node.coverImageRelativePath.map { key(nodeID: node.id, relativePath: $0) }
    }

    private final class Entry: NSObject {
        let image: UIImage, path: String, bucket: Int, cost: Int
        init(image: UIImage, path: String, bucket: Int, cost: Int) {
            self.image = image; self.path = path; self.bucket = bucket; self.cost = cost
        }
    }

    private let cache = NSCache<NSString, Entry>()
    /// Recursive: NSCache may call `willEvictObject` synchronously from inside `setObject` while the lock is held.
    private let lock = NSRecursiveLock()
    /// path → the buckets cached for it (so a lookup can find "this size or larger" / "the best there is").
    private var index: [String: Set<Int>] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var cost = 0
    /// Report numbers (DEBUG self-test / live-16 report): the most bytes held at once, decodes, hits.
    private(set) var peakCost = 0
    private(set) var decodes = 0
    private(set) var hits = 0
    /// Library presence — decodes the cache let go of (cost limit or system pressure; not a replacement or a purge).
    private(set) var evictions = 0
    private var removingOurselves = false

    private override init() {
        super.init()
        cache.totalCostLimit = Self.costLimit
        cache.delegate = self
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { [weak self] _ in self?.purge(reason: "memory warning") }
        if DisplayImageDiskCache.enabled {
            DisplayImageDiskCache.shared.onReport = { line in MacProofLog.note("4.5", line) }
        }
    }

    // MARK: - Synchronous lookups (safe in `body`: an in-memory dictionary + NSCache read, no I/O)

    /// A cached decode of `path` at `pixels`' bucket or larger, if there is one.
    func image(path: String, atLeast pixels: Int) -> UIImage? {
        let want = Self.bucket(pixels)
        lock.lock(); defer { lock.unlock() }
        guard let sizes = index[path] else { return nil }
        for b in sizes.sorted() where b >= want {
            if let e = cache.object(forKey: Self.cacheKey(path, b)) { hits += 1; return e.image }
        }
        return nil
    }

    /// The largest cached decode of `path` at any size — the hand-off from a surface that already showed it.
    func best(path: String) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        guard let sizes = index[path] else { return nil }
        for b in sizes.sorted(by: >) {
            if let e = cache.object(forKey: Self.cacheKey(path, b)) { return e.image }
        }
        return nil
    }

    /// Is a decode of `path` running right now (any size)?
    func isLoading(path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlight.keys.contains { $0.hasPrefix(path + "#") }
    }

    // MARK: - Load

    /// The decode of the file at `url` for display at `pixels` (longest side): from the cache when there is one at this
    /// size or larger, else decoded off the main thread at the bucket size and cached. Concurrent requests for the same
    /// file + bucket share one decode. Nil when the file can't be read or decoded.
    func load(path: String, url: URL, pixels: Int) async -> UIImage? {
        if let hit = image(path: path, atLeast: pixels) { return hit }
        let b = Self.bucket(pixels)
        let k = Self.cacheKey(path, b) as String
        let task: Task<UIImage?, Never>
        lock.lock()
        if let running = inFlight[k] {
            task = running
            lock.unlock()
        } else {
            task = Task.detached(priority: .userInitiated) { Self.decodeThroughDisk(path: path, url: url, maxPixel: b) }
            inFlight[k] = task
            lock.unlock()
        }
        let image = await task.value
        lock.lock()
        if inFlight[k] == task { inFlight[k] = nil }
        lock.unlock()
        if let image { insert(image, path: path, bucket: b) }
        return image
    }

    /// Sweep 2b · 4.5 — the decode, from the disk tier when it holds this file (same modification date and size) at this
    /// bucket; else from the original, then kept on disk for the next launch (written off this thread). Off the main
    /// thread (the load's detached task). The iPhone: straight to `decode`.
    static func decodeThroughDisk(path: String, url: URL, maxPixel: Int) -> UIImage? {
        guard DisplayImageDiskCache.enabled,
              let key = DisplayImageDiskCache.key(memoryKey: path, bucket: maxPixel, url: url) else {
            return decode(url: url, maxPixel: maxPixel)
        }
        let disk = DisplayImageDiskCache.shared
        if let cg = disk.read(key) { return UIImage(cgImage: cg) }
        guard let image = decode(url: url, maxPixel: maxPixel) else { return nil }
        if let cg = image.cgImage { disk.write(cg, key: key, redo: { decode(url: url, maxPixel: maxPixel)?.cgImage }) }
        return image
    }

    /// Decode at display size: ImageIO's thumbnail path reads the JPEG at a reduced scale where it can, applies the
    /// EXIF orientation, and decodes now (not lazily on the main thread at first draw).
    static func decode(url: URL, maxPixel: Int) -> UIImage? {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), cg.width > 0, cg.height > 0 else { return nil }
        DisplayImageDiskCache.shared.noteOriginalDecode()   // 4.5 proof: decodes of an ORIGINAL file
        #if DEBUG
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        print("[DisplayImage] decode \(url.lastPathComponent) → \(cg.width)×\(cg.height) (bucket \(maxPixel)) in \(ms) ms")
        #endif
        return UIImage(cgImage: cg)
    }

    // MARK: - Store / evict

    private static func cacheKey(_ path: String, _ bucket: Int) -> NSString { "\(path)#\(bucket)" as NSString }

    private func insert(_ image: UIImage, path: String, bucket: Int) {
        let bytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(image.size.width * image.size.height * 4)
        lock.lock(); defer { lock.unlock() }
        let k = Self.cacheKey(path, bucket)
        // Library presence — the delegate's `willEvictObject` takes the old entry's cost off (and its bucket out of the
        // index) when it is removed here; subtracting it here as well counted it twice (the self-test read −33 MB held).
        if cache.object(forKey: k) != nil { removingOurselves = true; cache.removeObject(forKey: k); removingOurselves = false }
        cache.setObject(Entry(image: image, path: path, bucket: bucket, cost: bytes), forKey: k, cost: bytes)
        index[path, default: []].insert(bucket)
        cost += bytes
        decodes += 1
        peakCost = max(peakCost, cost)
    }

    func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
        guard let e = obj as? Entry else { return }
        lock.lock(); defer { lock.unlock() }
        if !removingOurselves { evictions += 1 }
        cost -= e.cost
        index[e.path]?.remove(e.bucket)
        if index[e.path]?.isEmpty == true { index[e.path] = nil }
    }

    /// Empty the cache (a memory warning). Views keep the images they already hold; new lookups decode again.
    func purge(reason: String) {
        lock.lock()
        let had = index.values.reduce(0) { $0 + $1.count }, bytes = cost
        removingOurselves = true; cache.removeAllObjects(); removingOurselves = false
        index.removeAll()
        cost = 0
        lock.unlock()
        print("[DisplayImage] \(reason) — emptied \(had) decode(s), \(bytes / 1_048_576) MB")
    }

    /// Bytes held right now (self-test / report).
    var currentCost: Int { lock.lock(); defer { lock.unlock() }; return cost }
    var count: Int { lock.lock(); defer { lock.unlock() }; return index.values.reduce(0) { $0 + $1.count } }
}

// MARK: - Display sizes per surface

@MainActor
enum DisplaySize {
    /// live-20 (3) — the foreground window scene's screen (was `UIScreen.main`, deprecated in iOS 26; on iPhone it is
    /// the same screen). Every former `UIScreen.main` read in the app goes through here.
    static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }
    static var scale: CGFloat { screen?.scale ?? UITraitCollection.current.displayScale }
    /// Mac batch A — the foreground scene's own bounds: the window on a Mac (and an iPad in Split View), not the whole
    /// display. On iPhone the scene fills the screen, so this is the screen size as before. Layout and image buckets
    /// read these, so a Mac window sizes cards and heroes to the window.
    private static var sceneBounds: CGRect? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.effectiveGeometry.coordinateSpace.bounds
    }
    static var screenWidth: CGFloat { sceneBounds?.width ?? screen?.bounds.width ?? 0 }
    static var screenHeight: CGFloat { sceneBounds?.height ?? screen?.bounds.height ?? 0 }
    /// The detail hero (and Quick Capture's): the banner's width or its height cap, whichever is larger.
    static var hero: Int { Int(max(screenWidth, EntryVisualSettings.shared.heroMaxHeight) * scale) }
    /// A full-width card (Card view's carousel / vertical cards, the Map's card): the same bucket as the hero, so the
    /// hand-off is already at the hero's sharpness.
    static var card: Int { Int(screenWidth * scale) }
    /// A Card-view grid tile (2–3 across).
    static var tile: Int { Int(screenWidth / 2 * scale) }
    /// A gallery tile (the 220 pt carousel band / bento cells).
    static var galleryTile: Int { Int(260 * scale) }
}

// MARK: - Prewarm on choosing an entry

extension CorpusStore {
    /// How many gallery photos to decode ahead when an entry is chosen (its first row and a little more).
    static let prewarmGalleryCount = 6

    /// live-16 — the entry was chosen (a tap on its row / card / tile): start decoding its hero and its gallery's first
    /// photos NOW, before the navigation transition, at the sizes the detail view will ask for. Returns when the hero's
    /// decode is done (cached or decoded), so a caller may hold the push briefly for an uncached hero.
    @discardableResult
    func prewarmOpening(_ node: Node) async -> Bool {
        let heroPx = DisplaySize.hero, tilePx = DisplaySize.galleryTile
        let cache = DisplayImageCache.shared
        let media = node.items.filter { $0.type == .imageVideo }.flatMap { item in
            (item.mediaItems ?? []).filter { $0.mediaType == .image }.map { (item, $0) }
        }.prefix(Self.prewarmGalleryCount)
        for (item, g) in media {
            let path = DisplayImageCache.key(nodeID: node.id, relativePath: g.file)
            guard cache.image(path: path, atLeast: tilePx) == nil else { continue }
            Task {
                if let url = await self.resolveGalleryItemURL(g, nodeID: node.id, fallbackParentItem: item) {
                    _ = await cache.load(path: path, url: url, pixels: tilePx)
                }
            }
        }
        guard let path = DisplayImageCache.coverKey(node) else { return true }
        if cache.image(path: path, atLeast: heroPx) != nil { return true }
        guard let url = await coverImageURL(for: node) else { return false }
        return await cache.load(path: path, url: url, pixels: heroPx) != nil
    }

    /// The gallery photos on screen when the entry opens (its first row).
    static let firstRowCount = 3

    /// Choose an entry: prewarm, and when what its detail shows FIRST — its hero and its gallery's first row — isn't
    /// decoded yet, hold the push up to `maxWait` for it, so the detail opens on the photos instead of placeholders.
    /// When they are already cached (the Card view showed the cover, an earlier open decoded the row) it pushes at once.
    func openAfterPrewarm(_ node: Node, maxWait: Duration = .milliseconds(300), push: @escaping @MainActor () -> Void) {
        let cache = DisplayImageCache.shared, tilePx = DisplaySize.galleryTile
        let hero = DisplayImageCache.coverKey(node)
        let row = node.items.filter { $0.type == .imageVideo }
            .flatMap { ($0.mediaItems ?? []).filter { $0.mediaType == .image } }
            .prefix(Self.firstRowCount)
            .map { DisplayImageCache.key(nodeID: node.id, relativePath: $0.file) }
        let ready: () -> Bool = {
            (hero.map { cache.best(path: $0) != nil } ?? true)
                && row.allSatisfy { cache.image(path: $0, atLeast: tilePx) != nil }
        }
        Task { await prewarmOpening(node) }   // its own task: the cap below never cancels or waits out the decodes
        guard !ready() else { push(); return }
        let t0 = ContinuousClock.now, deadline = t0 + maxWait
        Task {
            while ContinuousClock.now < deadline, !ready() {
                try? await Task.sleep(for: .milliseconds(8))
            }
            let ms = Int((ContinuousClock.now - t0) / .milliseconds(1))
            print("[DisplayImage] open \(node.id): held \(ms) ms for its hero + first row (\(ready() ? "ready" : "not ready — placeholders show"))")
            push()
        }
    }
}

// MARK: - Hero theme fix · 5: a photo whose file arrives later

/// Hero theme fix · 5 (the cohesion check: "a photo that never retries") — a cover whose file isn't readable yet (iCloud
/// hasn't downloaded it, or it isn't in the folder yet) is watched until it is, and whoever asked decodes it again then,
/// without a relaunch. Before this, every surface tried once: a nil decode stayed a blank card until the next launch.
///
///   - Read first, wait second (photo hero speed, 2026-12-16): every surface reads the file before it asks here. On the
///     Mac a read of an evicted (dataless) iCloud file makes macOS fetch it on demand, at once and ahead of background
///     downloads, so a readable-on-demand file never waits on this list. (98044b5b gated the Mac entry hero and the band
///     blur on `readable` BEFORE reading: an evicted file then waited for a background download plus this list's poll.)
///   - On-screen first: only a surface that is showing the entry asks (its `.task`), and the ask goes to iCloud at once
///     (`startDownloadingUbiquitousItem`), ahead of the Mac's bulk "Keep the library on this Mac" sweep.
///   - One watcher for every file: a single loop checks the waiting files (a fresh resource-value read per file, no
///     decode), each on its own back-off (0.25 s doubling to 1 s: a file that lands is drawn within about a second; was
///     0.5 s to 8 s), and checks them all at once when the library folder reports a change (`.librarySyncChanged`). It
///     stops when nothing waits.
///   - A waiter leaving (its view scrolled away: the task is cancelled) stops waiting; the file stays on the list while
///     another waiter or a `watch` callback wants it.
///   - Never writes a library file or attribute (the format rule): reads resource values, calls the download request.
final class MediaArrivals: @unchecked Sendable {
    static let shared = MediaArrivals()

    private struct Watched {
        let url: URL
        var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        var callbacks: [String: @Sendable () -> Void] = [:]
        /// The display-cache keys (`<entry id>/<relative path>`) of this file: what a surface can look up in `body`.
        var keys: Set<String> = []
        var interval: Double = 0.25
        var due: Date = .distantPast
        let since = Date()
    }
    private let lock = NSLock()
    private var watched: [String: Watched] = [:]     // file path → who waits for it
    private var loop: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    /// Report numbers (never entry text): files that arrived while watched, waits started, download requests sent.
    private(set) var arrivals = 0, waits = 0, requests = 0

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .librarySyncChanged, object: nil, queue: nil) { [weak self] _ in
            self?.checkAllSoon()
        }
    }

    /// Can the file at `url` be read now: there, and (an iCloud file) downloaded. A fresh URL: a URL caches its values.
    static func readable(_ url: URL) -> Bool {
        let u = URL(fileURLWithPath: url.path)
        guard FileManager.default.fileExists(atPath: u.path) else { return false }
        if let s = (try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus {
            return s != .notDownloaded
        }
        return true
    }

    /// Is this file (by its display-cache key) on its way? Synchronous, safe in `body`: a surface drawn outside a `.task`
    /// (the Mac's card faces) shows its quiet "downloading" state from it.
    func isWaiting(key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return watched.values.contains { $0.keys.contains(key) }
    }

    /// Wait until the file at `url` is readable: true when it arrived, false when the waiting task was cancelled.
    func wait(for url: URL, key: String? = nil) async -> Bool {
        if Self.readable(url) { return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                lock.lock()
                if Task.isCancelled { lock.unlock(); c.resume(returning: false); return }
                let fresh = watched[url.path] == nil
                watched[url.path, default: Watched(url: url)].waiters[id] = c
                if let key { watched[url.path]?.keys.insert(key) }
                waits += 1
                lock.unlock()
                if fresh { Self.request(url, counter: self) }
                startLoop()
            }
        } onCancel: {
            lock.lock()
            let c = watched[url.path]?.waiters.removeValue(forKey: id)
            if let w = watched[url.path], w.waiters.isEmpty, w.callbacks.isEmpty { watched[url.path] = nil }
            lock.unlock()
            c?.resume(returning: false)
        }
    }

    /// Call `then` once when the file at `url` becomes readable (the Mac's card faces, which are drawn outside SwiftUI).
    /// One callback per `key`: asking again replaces it. Watch only a file that isn't readable now (one that is readable
    /// but undecodable would call back at once, for ever).
    func watch(_ url: URL, key: String, cacheKey: String? = nil, then: @escaping @Sendable () -> Void) {
        lock.lock()
        let fresh = watched[url.path] == nil
        watched[url.path, default: Watched(url: url)].callbacks[key] = then
        if let cacheKey { watched[url.path]?.keys.insert(cacheKey) }
        lock.unlock()
        if fresh { Self.request(url, counter: self) }
        startLoop()
    }

    /// Ask iCloud for the file now (a no-op for a file that isn't an iCloud item).
    private static func request(_ url: URL, counter: MediaArrivals) {
        guard (try? FileManager.default.startDownloadingUbiquitousItem(at: url)) != nil else { return }
        counter.lock.lock(); counter.requests += 1; counter.lock.unlock()
    }

    private func checkAllSoon() {
        lock.lock()
        for k in watched.keys { watched[k]?.due = .distantPast; watched[k]?.interval = 0.25 }
        lock.unlock()
    }

    private func startLoop() {
        lock.lock(); defer { lock.unlock() }
        guard loop == nil else { return }
        loop = Task.detached(priority: .utility) { [weak self] in
            // Sleeps until the next file is due (0.1–1 s; a library change resets every file's due time).
            while let self, let wait = await self.tick() { try? await Task.sleep(for: .seconds(wait)) }
        }
    }

    /// One pass: check the files that are due; resume the waiters of those that arrived. The seconds until the next pass,
    /// nil when nothing waits (the loop ends).
    private func tick() async -> Double? {
        let now = Date()
        lock.lock()
        let due = watched.filter { $0.value.due <= now }.map { ($0.key, $0.value.url) }
        lock.unlock()
        var landed: [(URL, [CheckedContinuation<Bool, Never>], [@Sendable () -> Void], Double)] = []
        for (path, url) in due {
            let ok = Self.readable(url)
            lock.lock()
            if ok, let w = watched.removeValue(forKey: path) {
                arrivals += 1
                landed.append((url, Array(w.waiters.values), Array(w.callbacks.values), Date().timeIntervalSince(w.since)))
            } else if !ok, var w = watched[path] {
                w.due = Date().addingTimeInterval(w.interval)
                w.interval = min(w.interval * 2, 1)   // photo hero speed: capped at 1 s (was 8 s)
                watched[path] = w
            }
            lock.unlock()
        }
        for (url, waiters, callbacks, secs) in landed {
            print(String(format: "[MediaArrivals] arrived %@ after %.1f s · waiters %d · faces %d",
                         url.lastPathComponent, secs, waiters.count, callbacks.count))
            waiters.forEach { $0.resume(returning: true) }
            callbacks.forEach { $0() }
        }
        lock.lock(); defer { lock.unlock() }
        if watched.isEmpty { loop = nil; return nil }
        let next = watched.values.map(\.due).min() ?? Date()
        return min(max(next.timeIntervalSinceNow, 0.1), 1)
    }
}

extension DisplayImageCache {
    /// Hero theme fix · 5 — `load`, and when the file isn't readable yet: ask iCloud for it now, report
    /// `downloading(true)`, wait until it arrives (`MediaArrivals`), decode again, report `downloading(false)`. Nil only
    /// when the waiting view went away (the task was cancelled) or the file is there but isn't a picture.
    func loadWhenReady(path: String, url: URL, pixels: Int,
                       downloading: @escaping @MainActor (Bool) -> Void = { _ in }) async -> UIImage? {
        var retried = false
        while !Task.isCancelled {
            if let image = await load(path: path, url: url, pixels: pixels) { return image }
            if MediaArrivals.readable(url) {
                // There and readable, but no picture: once more (it may have landed between the decode and the check).
                if retried { return nil }
                retried = true
                continue
            }
            await downloading(true)
            let arrived = await MediaArrivals.shared.wait(for: url, key: path)
            await downloading(false)
            guard arrived else { return nil }
        }
        return nil
    }
}

/// Hero theme fix · 5 — the quiet "downloading" state a photo's place shows while its file is on its way (in place of a
/// blank card): a small cloud glyph, faded in after a moment (a photo that is only decoding never shows it). No endless
/// animation (a never-ending one keeps the window drawing every frame). `still`: drawn at once (the Mac's card faces are
/// pictures of the card).
struct CoverDownloadingMark: View {
    var size: CGFloat = 22
    var still = false
    @State private var shown = false

    var body: some View {
        Image(systemName: "icloud.and.arrow.down")
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .opacity(still || shown ? 0.5 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityLabel("Downloading photo")
            .task {
                guard !still else { return }
                try? await Task.sleep(for: .milliseconds(600))
                withAnimation(.easeIn(duration: 0.4)) { shown = true }
            }
    }
}
