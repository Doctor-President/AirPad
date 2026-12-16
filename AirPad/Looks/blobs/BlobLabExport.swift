// Blob pilot (2026-12-16) · DEBUG `-BlobLabExport`: the Lab's "App" stills. Six sample archetypes (photo-less entries of the
// Sample Library: dense, light, photo/link heavy, often edited, new, old) × the frames (vertical card, two-across card,
// carousel card, entry hero, Mac grid card) × light / dark, drawn OFFSCREEN by the app's own renderer at 2×, with the
// exact values used (named, and the packed uniform buffer) and a names-free description of each sample.
// Written to <app Documents>/BlobLabExport/ ; scripts/looks/lab_export.sh copies them to Ops design-refs/lab/looks/blobs/.
#if DEBUG
import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum BlobLabExport {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-BlobLabExport") }

    struct FrameSpec { let name: String; let frame: BlobLookFrame; let size: CGSize; let heroZone: Double?; let mac: Bool }
    static let frames: [FrameSpec] = [
        FrameSpec(name: "vertical", frame: .vertical, size: CGSize(width: 396, height: 200), heroZone: nil, mac: false),
        FrameSpec(name: "grid2", frame: .grid2, size: CGSize(width: 205, height: 290), heroZone: 0.43, mac: false),
        FrameSpec(name: "carousel", frame: .carousel, size: CGSize(width: 330, height: 470), heroZone: 0.40, mac: false),
        FrameSpec(name: "entry", frame: .entry, size: CGSize(width: 440, height: 262), heroZone: nil, mac: false),
        FrameSpec(name: "macGrid", frame: .grid2, size: CGSize(width: 210, height: 300), heroZone: 0.43, mac: true),
    ]

    static func run(store: CorpusStore) async {
        for _ in 0..<120 where store.nodes.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let pool = store.nodes.filter { $0.coverImageRelativePath == nil && !$0.isMeta }
        guard !pool.isEmpty else { NSLog("[BlobLabExport] no entries"); return }
        func words(_ n: Node) -> Int { (n.title + " " + n.summary + " " + n.items.compactMap { $0.content }.joined(separator: " ")).split(whereSeparator: \.isWhitespace).count }
        func media(_ n: Node) -> Int { n.items.filter { [.link, .image, .video, .imageVideo].contains($0.type) }.count }
        var picked: [(String, Node)] = []
        // Each archetype takes the best entry not already taken, so the six are six different entries.
        func pick(_ name: String, _ better: (Node, Node) -> Bool) {
            let left = pool.filter { n in !picked.contains { $0.1.id == n.id } }
            if let n = left.max(by: { better($1, $0) }) { picked.append((name, n)) }
        }
        pick("dense") { $0.items.count > $1.items.count }
        pick("light") { words($0) < words($1) }
        pick("photoLinkHeavy") { media($0) > media($1) }
        pick("oftenEdited") { $0.updatedAt.timeIntervalSince($0.createdAt) > $1.updatedAt.timeIntervalSince($1.createdAt) }
        pick("new") { $0.createdAt > $1.createdAt }
        pick("old") { $0.createdAt < $1.createdAt }

        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("BlobLabExport")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scale = 2.0
        var samples: [[String: Any]] = []
        var stills: [[String: Any]] = []
        let now = Date()
        for (arch, n) in picked {
            let slot = NodeGradientLayer.paletteSlot(for: n)
            let seed = Double(NodeGradientLayer.stableHash(n.primaryTag ?? n.id) % 1000) / 1000
            let phase = Double(NodeGradientLayer.stableHash(n.id) % 10_000) / 100
            samples.append(["archetype": arch, "slot": slot, "seed": seed, "phase": phase,
                            "items": n.items.count, "words": words(n), "photosAndLinks": media(n),
                            "editedSpanDays": Int(n.updatedAt.timeIntervalSince(n.createdAt) / 86400),
                            "ageDays": Int(now.timeIntervalSince(n.createdAt) / 86400)])
            for f in frames {
                for dark in [false, true] {
                    let ground = BlobLookSpec.shared.values(frame: f.frame, dark: dark)
                    let ribsJSON = ground["glassRibs"] ?? 22
                    let ribs = f.mac ? 440.0 / 14.0 : ribsJSON
                    let cy = f.heroZone.map { (Double(f.size.height) * $0 - Double(f.size.height)) / 2 } ?? 0
                    let inputs = BlobLookInputs(frame: f.frame, dark: dark, slot: slot, seed: seed, phase: phase, centerYOffset: cy,
                                                ground: SIMD3(ground["groundR"] ?? 0, ground["groundG"] ?? 0, ground["groundB"] ?? 0),
                                                showsLobes: true, glassMode: (ground["glassMode"] ?? 0) > 0 ? 1 : 0,
                                                glassWidth: 440, glassRibs: ribs)
                    let w = Int((f.size.width * scale).rounded()), h = Int((f.size.height * scale).rounded())
                    var named = inputs.values()
                    named["resX"] = Double(w); named["resY"] = Double(h); named["scale"] = scale; named["time"] = 0
                    named["tiltX"] = 0; named["tiltY"] = 0; named["originX"] = 0; named["originY"] = 0; named["p3"] = 1
                    let u = BlobLookSpec.shared.pack(named)
                    guard let still = BlobLookRenderer.shared.renderStill(u, w: w, h: h) else { continue }
                    let file = "\(arch)-\(f.name)-\(dark ? "dark" : "light").png"
                    write(still.image, to: dir.appendingPathComponent(file))
                    stills.append(["file": file, "archetype": arch, "frame": f.name, "preset": f.frame.rawValue,
                                   "appearance": dark ? "dark" : "light", "sizePt": [f.size.width, f.size.height], "scale": scale,
                                   "values": named, "uniforms": u.flatMap { [$0.x, $0.y, $0.z, $0.w] }])
                }
            }
        }
        let meta: [String: Any] = ["look": "blobs", "specVersion": BlobLookSpec.shared.version, "colorSpace": "display-p3",
                                   "renderer": "AirPad BlobLookRenderer (Metal, BlobsLook.generated.metal from blobs.wgsl)",
                                   "samples": samples, "stills": stills]
        if let d = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: dir.appendingPathComponent("values.json"))
        }
        NSLog("[BlobLabExport] wrote %d stills, %d samples → %@", stills.count, samples.count, dir.path)
    }

    private static func write(_ img: CGImage, to url: URL) {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, img, nil)
        CGImageDestinationFinalize(dst)
    }
}
#endif
