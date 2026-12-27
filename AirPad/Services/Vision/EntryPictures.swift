import Foundation

/// Vision (2026-12-18) — the pictures inside entries: what a Library turn shows a model that can see, and what the cloud
/// boundary fingerprints for Private entries.
extension CorpusStore {
    /// An entry's still pictures in reading order: the hero, then its gallery and inline pictures (videos left out), then
    /// (only when `linkImages`) its links' preview images.
    func pictureFileURLs(for node: Node, linkImages: Bool = false) async -> [URL] {
        var urls: [URL] = []
        if let u = await coverImageURL(for: node) { urls.append(u) }
        for item in node.items where item.type == .imageVideo {
            for g in item.mediaItems ?? [] where g.mediaType == .image {
                if let u = await resolveGalleryItemURL(g, nodeID: node.id, fallbackParentItem: item) { urls.append(u) }
            }
        }
        if linkImages {
            // Every link preview (fresh-eyes review: not only the first).
            for item in node.items {
                for li in item.linkItems ?? [] {
                    if let u = await resolveLinkItemImageURL(li, nodeID: node.id) { urls.append(u) }
                }
                if let u = await effectiveOGImageURL(for: item, nodeID: node.id) { urls.append(u) }
            }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// How many pictures the given entries hold in all (Private ones left out on a cloud turn); nil when none.
    func pictureCount(entries nodeIDs: [String]) async -> Int? {
        var n = 0
        for id in nodeIDs {
            guard let node = nodes.first(where: { $0.id == id }) else { continue }
            if CloudBoundary.building && node.isPrivate { continue }
            n += await pictureFileURLs(for: node).count
        }
        return n > 0 ? n : nil
    }

    /// The pictures of the entries a turn read, in the order given (entries read in full first), at most `max`, each
    /// downscaled to `limits`. Decoding runs off the main thread.
    func modelPictures(entries nodeIDs: [String], limits: PictureKit.Limits, max: Int) async -> [ModelPicture] {
        guard max > 0 else { return [] }
        var jobs: [(url: URL, nodeID: String, label: String)] = []
        for id in nodeIDs {
            guard jobs.count < max * 2, let node = nodes.first(where: { $0.id == id }) else { continue }
            // Layer 1 again, for pictures: a Private entry's pictures are never even loaded for a cloud turn.
            if CloudBoundary.building && node.isPrivate { continue }
            let urls = await pictureFileURLs(for: node)
            let title = node.title.isEmpty ? "Untitled entry" : node.title
            for (i, u) in urls.enumerated() { jobs.append((u, id, urls.count > 1 ? "\(title) · picture \(i + 1)" : title)) }
        }
        let picked = Array(jobs.prefix(max * 2))
        let made: [ModelPicture] = await Task.detached(priority: .userInitiated) {
            var out: [ModelPicture] = []
            for j in picked where out.count < max {
                if var p = PictureKit.make(fileURL: j.url, origin: .entry, nodeID: j.nodeID, label: j.label, limits: limits) {
                    p.sourceFile = j.url.lastPathComponent   // fix-up 1 (B4)
                    out.append(p)
                }
            }
            return out
        }.value
        return made
    }

    /// The fingerprints of every picture file in an entry marked Private: SHA-256 and the look (difference hash), cached
    /// per file by size and date so a turn re-reads only what changed. Read by `CloudBoundary.seal` when a request
    /// carries pictures. A file that can't be read yet (an iCloud download) is asked for and counted as `unreadable`.
    /// Part K — each fingerprint keeps the Private entry it belongs to (device only), so a stop can name it.
    func privatePictureIndex() async -> CloudBoundary.PrivatePictures {
        var files: [(url: URL, owner: String)] = []
        for n in nodes where n.isPrivate { files += await pictureFileURLs(for: n, linkImages: true).map { (url: $0, owner: n.id) } }
        let list = files
        return await Task.detached(priority: .userInitiated) { PrivatePictureHashCache.shared.index(list) }.value
    }
}

/// File → SHA-256, keyed by path + size + modification date.
final class PrivatePictureHashCache: @unchecked Sendable {
    static let shared = PrivatePictureHashCache()
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    private var looks: [String: UInt64] = [:]

    func index(_ urls: [URL]) -> CloudBoundary.PrivatePictures { index(urls.map { ($0, "") }) }
    func index(_ files: [(url: URL, owner: String)]) -> CloudBoundary.PrivatePictures {
        var out = CloudBoundary.PrivatePictures()
        func own(_ h: String, _ l: UInt64?, _ owner: String) {
            guard !owner.isEmpty else { return }
            if out.shaOwner[h] == nil { out.shaOwner[h] = owner }
            if let l, out.lookOwner[l] == nil { out.lookOwner[l] = owner }
        }
        for (u, owner) in files {
            let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = "\(u.path)|\(size)|\(date)"
            if let h = lock.withLock({ cache[key] }) {
                out.sha.insert(h)
                let l = lock.withLock({ looks[key] })
                if let l { out.looks.append(l) }
                own(h, l, owner)
                continue
            }
            // Not on this device yet (iCloud): ask for it, and count it — `seal` then refuses attached pictures, which
            // can't be checked against it (fresh-eyes review P2).
            guard let d = try? Data(contentsOf: u) else {
                if FileManager.default.isUbiquitousItem(at: u) { try? FileManager.default.startDownloadingUbiquitousItem(at: u) }
                if FileManager.default.fileExists(atPath: u.path) || FileManager.default.isUbiquitousItem(at: u) { out.unreadable += 1 }
                continue
            }
            let h = PictureKit.sha256(d)
            let l = PictureKit.dHash(data: d)
            lock.withLock { cache[key] = h; if let l { looks[key] = l } }
            out.sha.insert(h)
            if let l { out.looks.append(l) }
            own(h, l, owner)
        }
        return out
    }
}

extension LibrarianState {
    /// The line a Library packet ends with when pictures go with it: which picture is which, in the order they're
    /// attached (the model can't tell an entry's photo from the user's own otherwise). Empty when there are none.
    /// On a turn with pictures, the system prompt says so too: small models otherwise fall back on "I'm a text model"
    /// even with the picture in front of them (measured: qwen3.5:4b, 1 of 3 Library turns).
    static func pictureSystemLine(_ pictures: [ModelPicture]) -> String {
        pictures.isEmpty ? "" : "\n\nYou can see pictures. This message includes \(pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"): look at "
            + (pictures.count == 1 ? "it" : "them") + " and describe or use what " + (pictures.count == 1 ? "it shows" : "they show")
            + " when the question is about " + (pictures.count == 1 ? "it" : "them") + ". Never say you can't see images."
    }

    static func pictureNote(_ pictures: [ModelPicture], available: Int? = nil) -> String {
        let fromEntries = pictures.filter { $0.origin == .entry }.count
        // Told what wasn't shown (option (b)): "the entries read hold 7 pictures; you see 4 of them".
        let notShown: String = {
            guard let available, available > fromEntries else { return "" }
            if pictures.isEmpty { return "\n\nThe entries you read hold \(available == 1 ? "a picture" : "\(available) pictures"), which you were not shown. Don't describe them." }
            return "\n\nThe entries you read hold \(available) pictures; you are shown \(fromEntries) of them. Don't describe the others."
        }()
        guard !pictures.isEmpty else { return notShown }
        let lines = pictures.enumerated().map { i, p in
            "\(i + 1). " + (p.origin == .attached ? "the picture the user attached to this question" : "a picture in the entry \"\(p.label)\"")
        }
        return "\n\nThis message carries \(pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"), and you can see "
            + (pictures.count == 1 ? "it" : "them") + ". Use what " + (pictures.count == 1 ? "it shows" : "they show")
            + " to answer, as you use the entries' text. In order:\n" + lines.joined(separator: "\n") + notShown
    }
}
