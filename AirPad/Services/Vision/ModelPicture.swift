import Foundation
import ImageIO
import CoreGraphics
import CryptoKit
import UniformTypeIdentifiers

/// Vision (2026-12-18) — one picture on its way to a model: the bytes as they will be sent, their size, and where they
/// came from. Every provider gets the same `ModelPicture`; only the wire format differs (`PictureWire`).
struct ModelPicture: Sendable, Hashable, Identifiable {
    enum Origin: String, Codable, Sendable { case attached, entry }
    let origin: Origin
    /// The entry the picture belongs to (nil: the user attached it to the message).
    let nodeID: String?
    /// What "What it read" calls it: "Attached picture", or the entry's title.
    let label: String
    /// image/jpeg | image/png (what every provider takes).
    let mediaType: String
    let data: Data
    let width: Int
    let height: Int
    /// SHA-256 of the ORIGINAL file's bytes (before any downscale). The cloud boundary refuses a picture whose source
    /// hash is a Private entry's picture; the canary self-test plants pictures with known hashes.
    let sourceHash: String
    /// SHA-256 of the bytes sent.
    let sentHash: String
    /// A 64-bit difference hash of what the picture shows (survives re-encoding and resizing; nil for a near-blank
    /// picture, which has too little in it to compare). The cloud boundary matches it against Private entries' pictures.
    var dHash: UInt64? = nil
    /// Fix-up 1 (B4) — the entry's file the picture was made from (its name only, kept on this device; never sent), so a
    /// line under the answer can open the entry at that picture.
    var sourceFile: String? = nil

    var id: String { sentHash }
    var bytes: Int { data.count }
    var base64: String { data.base64EncodedString() }
    var dataURL: String { "data:\(mediaType);base64,\(base64)" }
    /// "1568×1176 · 312 KB"
    var summary: String { "\(width)×\(height) · \(PictureKit.kilobytes(bytes))" }
    /// What Claude bills for it (Anthropic's documented estimate: ⌈w/28⌉ × ⌈h/28⌉ tokens).
    var claudeTokens: Int { Int((Double(width) / 28).rounded(.up) * (Double(height) / 28).rounded(.up)) }

    func cgImage() -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// What an answer keeps about a picture it was shown (persisted with the chat; never the picture itself).
struct PictureNote: Codable, Hashable, Sendable {
    var origin: ModelPicture.Origin
    var nodeID: String?
    var label: String
    var width: Int
    var height: Int
    var bytes: Int
    /// Fix-up 1 (B4) — the entry's file this picture came from (name only), for "open it in its entry".
    var sourceFile: String? = nil
    init(_ p: ModelPicture) {
        origin = p.origin; nodeID = p.nodeID; label = p.label; width = p.width; height = p.height; bytes = p.bytes
        sourceFile = p.sourceFile
    }
    /// "Attached picture (1024×768 · 120 KB)"
    var line: String { "\(label) (\(width)×\(height) · \(PictureKit.kilobytes(bytes)))" }
}

/// What a picture becomes before it goes: downscaled to what the model takes (never upscaled), re-encoded only when it
/// has to be.
enum PictureKit {
    struct Limits: Sendable, Equatable {
        /// Longest edge in pixels.
        let maxEdge: Int
        /// Largest encoded size.
        let maxBytes: Int
        /// Claude: Anthropic documents 1,568 px as the size that needs no server-side resize on every model (2,576 on
        /// newer ones); 1,568 keeps a picture near 2,400 tokens (~1 cent on Opus 5.5). 5 MB is the documented API cap.
        static let claude = Limits(maxEdge: 1568, maxBytes: 5_000_000)
        /// The user's own models (Host, server, on-device): 1,024 px. Small vision models tile a picture into 28-px
        /// patches; 1,024² is ~1,300 tokens of a 20k window, and a picture this size answers in seconds.
        static let local = Limits(maxEdge: 1024, maxBytes: 3_000_000)
    }

    /// At most this many pictures a turn (the attached one counts).
    static let maxPerTurn = 5
    /// …of which at most this many come from the entries read.
    static let maxFromEntries = 4

    static func kilobytes(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1f MB", Double(n) / 1_000_000) : "\(max(1, (n + 500) / 1000)) KB"
    }

    /// A small JPEG of a picture (for the user's bubble).
    static func thumbnail(_ p: ModelPicture, maxEdge: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(p.data as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: maxEdge] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Difference hash: the picture at 9×8 in grey, each pixel compared with its right-hand neighbour (64 bits). Nil for
    /// a near-blank picture (grey range under 8 of 255): too little in it to tell one from another.
    static func dHash(_ src: CGImageSource) -> UInt64? {
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) else { return nil }
        var px = [UInt8](repeating: 0, count: 72)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard ok, let lo = px.min(), let hi = px.max(), hi - lo >= 8 else { return nil }
        var h: UInt64 = 0
        for row in 0..<8 { for col in 0..<8 { h = (h << 1) | (px[row * 9 + col] < px[row * 9 + col + 1] ? 1 : 0) } }
        return h
    }
    static func dHash(data: Data) -> UInt64? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return dHash(src)
    }
    /// Two pictures look the same: their difference hashes are at most this many bits apart.
    static let sameLookBits = 8
    static func looksSame(_ a: UInt64, _ b: UInt64) -> Bool { (a ^ b).nonzeroBitCount <= sameLookBits }

    static func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// A picture from a file (an entry's hero, a gallery photo). Reading a not-yet-downloaded iCloud file fetches it.
    static func make(fileURL: URL, origin: ModelPicture.Origin, nodeID: String?, label: String, limits: Limits) -> ModelPicture? {
        guard let d = try? Data(contentsOf: fileURL) else { return nil }
        return make(data: d, origin: origin, nodeID: nodeID, label: label, limits: limits)
    }

    /// A picture from bytes (the composer's picker, a test). Returns nil for anything that isn't a still picture.
    static func make(data: Data, origin: ModelPicture.Origin, nodeID: String?, label: String, limits: Limits) -> ModelPicture? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int,
              pw > 0, ph > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let type = (CGImageSourceGetType(src) as String?).flatMap { UTType($0) }
        let sourceHash = sha256(data)
        let dh = dHash(src)
        _ = orientation
        // Always redrawn (fresh-eyes review): upright, at no more than the model's edge (never larger than it is), and
        // with NO metadata — a file sent as it was would carry its GPS, captions and keywords. A PNG stays a PNG (it may
        // have transparency); everything else becomes a JPEG.
        let png = type == .png
        var edge = min(limits.maxEdge, max(pw, ph))
        for quality in [0.82, 0.7, 0.6, 0.5] {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ]
            guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            let out = NSMutableData()
            let utType = png ? UTType.png : UTType.jpeg
            guard let dest = CGImageDestinationCreateWithData(out, utType.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, img, (png ? [:] : [kCGImageDestinationLossyCompressionQuality: quality]) as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            let d = out as Data
            if d.count <= limits.maxBytes {
                return ModelPicture(origin: origin, nodeID: nodeID, label: label, mediaType: png ? "image/png" : "image/jpeg", data: d,
                                    width: img.width, height: img.height, sourceHash: sourceHash, sentHash: sha256(d), dHash: dh)
            }
            edge = max(256, edge * 3 / 4)
        }
        return nil
    }

    /// A small picture with a known answer, for measuring whether a model can see: 64×64, one solid colour
    /// (#00AA00, "green"). PNG, built in code so every probe sends the same 133 bytes.
    static let probePNG: Data = solidPNG(width: 64, height: 64, rgb: (0x00, 0xAA, 0x00))
    static let probeQuestion = "What colour is this picture? Answer with one word."
    /// The probe passes when the answer names the colour and no other.
    static func probePassed(_ answer: String) -> Bool {
        let w = Set(answer.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let others: Set<String> = ["red", "blue", "yellow", "black", "white", "purple", "orange", "pink", "brown", "grey", "gray"]
        return w.contains("green") && w.isDisjoint(with: others)
    }

    /// An uncompressed-filter PNG of one colour (no image framework needed; deterministic bytes).
    static func solidPNG(width: Int, height: Int, rgb: (UInt8, UInt8, UInt8)) -> Data {
        var raw = Data()
        for _ in 0..<height { raw.append(0); for _ in 0..<width { raw.append(contentsOf: [rgb.0, rgb.1, rgb.2]) } }
        func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
        func chunk(_ type: String, _ body: Data) -> Data {
            let t = Data(type.utf8)
            return be32(UInt32(body.count)) + t + body + be32(crc32(t + body))
        }
        var ihdr = be32(UInt32(width)) + be32(UInt32(height))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0])
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + chunk("IHDR", ihdr) + chunk("IDAT", zlibStored(raw)) + chunk("IEND", Data())
    }

    /// zlib stream with "stored" (uncompressed) deflate blocks.
    private static func zlibStored(_ d: Data) -> Data {
        var out = Data([0x78, 0x01])
        var i = 0
        let bytes = [UInt8](d)
        repeat {
            let n = min(65_535, bytes.count - i)
            let last: UInt8 = (i + n >= bytes.count) ? 1 : 0
            out.append(last)
            out.append(contentsOf: [UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8((~n >> 8) & 0xFF)])
            out.append(contentsOf: bytes[i..<(i + n)])
            i += n
        } while i < bytes.count
        var a: UInt32 = 1, b: UInt32 = 0
        for x in bytes { a = (a + UInt32(x)) % 65_521; b = (b + a) % 65_521 }
        out.append(contentsOf: withUnsafeBytes(of: ((b << 16) | a).bigEndian) { Array($0) })
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for x in d { c = crcTable[Int((c ^ UInt32(x)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// The one place a picture becomes a provider's wire format. The turn's pictures ride on its LAST user message.
enum PictureWire {
    enum Format { case ollamaImages, openAIParts, anthropicBlocks }

    /// `messages` with this turn's pictures attached to the last user message, in `format`.
    static func messages(_ msgs: [[String: String]], pictures: [ModelPicture], format: Format) -> [[String: Any]] {
        var out: [[String: Any]] = msgs.map { $0 }
        guard !pictures.isEmpty, let i = out.lastIndex(where: { ($0["role"] as? String) == "user" }) else { return out }
        let text = (out[i]["content"] as? String) ?? ""
        switch format {
        case .ollamaImages:
            out[i]["images"] = pictures.map(\.base64)
        case .openAIParts:
            out[i]["content"] = [["type": "text", "text": text]]
                + pictures.map { ["type": "image_url", "image_url": ["url": $0.dataURL]] as [String: Any] }
        case .anthropicBlocks:
            // Anthropic's guidance: pictures before the text that asks about them.
            out[i]["content"] = pictures.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.base64]] as [String: Any]
            } + [["type": "text", "text": text]]
        }
        return out
    }
}
