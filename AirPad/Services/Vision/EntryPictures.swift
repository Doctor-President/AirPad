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
            for item in node.items { if let u = await effectiveOGImageURL(for: item, nodeID: node.id) { urls.append(u) } }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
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
                if let p = PictureKit.make(fileURL: j.url, origin: .entry, nodeID: j.nodeID, label: j.label, limits: limits) { out.append(p) }
            }
            return out
        }.value
        return made
    }

    /// SHA-256 of every picture file in an entry marked Private (cached per file by size and date, so a turn re-hashes
    /// only what changed). Read by `CloudBoundary.seal` when a request carries pictures.
    func privatePictureHashes() async -> Set<String> {
        var urls: [URL] = []
        for n in nodes where n.isPrivate { urls += await pictureFileURLs(for: n, linkImages: true) }
        let list = urls
        return await Task.detached(priority: .userInitiated) { PrivatePictureHashCache.shared.hashes(list) }.value
    }
}

/// File → SHA-256, keyed by path + size + modification date.
final class PrivatePictureHashCache: @unchecked Sendable {
    static let shared = PrivatePictureHashCache()
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    func hashes(_ urls: [URL]) -> Set<String> {
        var out = Set<String>()
        for u in urls {
            let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = "\(u.path)|\(size)|\(date)"
            if let h = lock.withLock({ cache[key] }) { out.insert(h); continue }
            // A file that isn't on this device yet is fetched by the read (iCloud); one that can't be read can't be sent
            // either (the same read feeds PictureKit).
            guard let d = try? Data(contentsOf: u) else { continue }
            let h = PictureKit.sha256(d)
            lock.withLock { cache[key] = h }
            out.insert(h)
        }
        return out
    }
}

extension LibrarianState {
    /// The line a Library packet ends with when pictures go with it: which picture is which, in the order they're
    /// attached (the model can't tell an entry's photo from the user's own otherwise). Empty when there are none.
    static func pictureNote(_ pictures: [ModelPicture]) -> String {
        guard !pictures.isEmpty else { return "" }
        let lines = pictures.enumerated().map { i, p in
            "\(i + 1). " + (p.origin == .attached ? "the picture the user attached to this question" : "a picture in the entry \"\(p.label)\"")
        }
        return "\n\nThis message carries \(pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"), and you can see "
            + (pictures.count == 1 ? "it" : "them") + ". Use what " + (pictures.count == 1 ? "it shows" : "they show")
            + " to answer, as you use the entries' text. In order:\n" + lines.joined(separator: "\n")
    }
}
