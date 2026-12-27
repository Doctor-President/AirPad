#if DEBUG
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// `-VisionSelfTest` — vision (2026-12-18). Parts (`-VisionOnly pure,probe,server,host,cloud,apple`, default all):
///   pure    PictureKit (downscale, never upscale, upright, pass-through), the probe picture and its check, the three wire
///           formats, `seal`'s picture check, "Show the last request".
///   probe   the measure against CC's own Ollama (11500, qwen3.5:4b) and the stand-in's OpenAI-compatible models that
///           see (8791), can't (8792) and hang (8793).
///   server  the REAL Librarian turn on the user's-own-server route (CC's Ollama): measured → the picture control's flag
///           → an attached picture and an entry's picture, each answered by the model looking at it.
///   host    the same through a scratch AirPad Host 0.1.3 (`-DebugHostURL …`) on CC's Ollama: the Host's receipt.
///   cloud   Claude through the stand-in (8790): pictures as image blocks; canary pictures in Private entries (known
///           hashes) never reach it, attached or read; public control pictures do (the scan can see).
///   apple   Apple's on-device model (the Simulator uses the Mac's): declared capability + the test picture.
@MainActor
enum VisionSelfTest {
    typealias Rec = CloudKeysSelfTest.Rec

    static func run(store: CorpusStore) async -> String {
        let t = Rec()
        let only = UserDefaults.standard.string(forKey: "VisionOnly") ?? ""
        func wants(_ p: String) -> Bool { only.isEmpty || only.split(separator: ",").contains(Substring(p)) }
        let d = UserDefaults.standard
        let saved = (route: d.string(forKey: "airpadLibrarianRoute"), pick: ClaudeCatalog.pickedModel, consent: CloudBoundary.hasConsent(.anthropic))
        defer {
            d.set(saved.route, forKey: "airpadLibrarianRoute")
            ClaudeCatalog.pickedModel = saved.pick
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
            d.removeObject(forKey: "DebugEndpointURL"); d.removeObject(forKey: "DebugEndpointModel")
            AnthropicClient.debugBaseOverride = nil; AnthropicClient.debugKeyOverride = nil
            PrivateEntries.shared.debugSetRevealed(false)
        }
        if wants("pure") { await pure(t, store: store) }
        if wants("probe") { await probe(t) }
        if wants("server") { await serverRoute(t, store: store) }
        if wants("host") { await hostRoute(t, store: store) }
        if only.contains("oldhost") { await oldHost(t) }   // only on request: needs -DebugHostURL at a Host 0.1.2
        if wants("key") { await keyCheck(t) }
        if wants("cloud") { await cloud(t, store: store) }
        if wants("apple") { await apple(t) }
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[VisionSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    // MARK: - Test pictures

    /// A JPEG of one colour (optionally with an EXIF orientation), drawn with CoreGraphics.
    static func jpeg(width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat), orientation: Int = 1, gps: Bool = false, caption: String? = nil) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.9]
        if gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                                         kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W"] }
        if let caption { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFImageDescription: caption] }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
    /// A picture with something in it: a grid of colour blocks from `seed` (PNG), or the same drawn at `scale` and
    /// encoded as a JPEG (a "re-encoded, resized copy").
    static func pattern(seed: UInt64, scale: Int = 1, jpeg asJPEG: Bool = false) -> Data {
        let cols = 8, rows = 6, cell = 24 * scale
        let ctx = CGContext(data: nil, width: cols * cell, height: rows * cell, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var s = seed &* 6364136223846793005 &+ 1442695040888963407
        func next() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((s >> 33) % 256) / 255 }
        for r in 0..<rows { for c in 0..<cols {
            ctx.setFillColor(CGColor(red: next(), green: next(), blue: next(), alpha: 1))
            ctx.fill(CGRect(x: c * cell, y: r * cell, width: cell, height: cell))
        } }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, (asJPEG ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, (asJPEG ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]) as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
    static let blue = PictureKit.solidPNG(width: 64, height: 64, rgb: (0x00, 0x00, 0xFF))
    static let red = PictureKit.solidPNG(width: 64, height: 64, rgb: (0xDD, 0x00, 0x00))

    static func setCover(_ data: Data, node id: String, store: CorpusStore) async -> URL? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vision-\(UUID().uuidString).png")
        try? data.write(to: tmp)
        await store.setCoverImageFromTempFile(sourceURL: tmp, fileExtension: "png", nodeID: id)
        guard let n = store.nodes.first(where: { $0.id == id }) else { return nil }
        return await store.coverImageURL(for: n)
    }

    // MARK: - pure

    static func pure(_ t: Rec, store: CorpusStore) async {
        let big = jpeg(width: 3000, height: 2000, rgb: (0.2, 0.4, 0.8))
        let l = PictureKit.make(data: big, origin: .attached, nodeID: nil, label: "big", limits: .local)
        t.row("downscale: 3000×2000 → 1024 long edge for the user's own models", l.map { "\($0.width)×\($0.height)" } == "1024×683" && l?.mediaType == "image/jpeg",
              l.map { "\($0.width)×\($0.height) \($0.mediaType) \($0.bytes) B" } ?? "nil")
        let c = PictureKit.make(data: big, origin: .attached, nodeID: nil, label: "big", limits: .claude)
        t.row("downscale: 3000×2000 → 1568 long edge for Claude", c.map { "\($0.width)×\($0.height)" } == "1568×1045", c.map { "\($0.width)×\($0.height)" } ?? "nil")
        let small = PictureKit.make(data: blue, origin: .attached, nodeID: nil, label: "small", limits: .claude)
        t.row("never upscaled: a 64×64 PNG stays 64×64 (redrawn, still a PNG)",
              small?.width == 64 && small?.height == 64 && small?.mediaType == "image/png" && small?.sourceHash == PictureKit.sha256(blue))
        // Fresh-eyes review P3 — a picture that already fits must not carry its metadata (GPS, a caption) to a model.
        let tagged = jpeg(width: 400, height: 300, rgb: (0.3, 0.6, 0.3), gps: true, caption: "QX7-SECRET-CAPTION")
        let tp = PictureKit.make(data: tagged, origin: .attached, nodeID: nil, label: "t", limits: .claude)
        let tprops = tp.flatMap { CGImageSourceCreateWithData($0.data as CFData, nil) }.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        t.row("metadata: GPS and captions never leave with a picture (a fitting JPEG is redrawn, not sent as it was)",
              tagged.range(of: Data("QX7-SECRET-CAPTION".utf8)) != nil && tp != nil && tprops?[kCGImagePropertyGPSDictionary] == nil
                && tp!.data.range(of: Data("QX7-SECRET-CAPTION".utf8)) == nil,
              "source has caption: \(tagged.range(of: Data("QX7-SECRET-CAPTION".utf8)) != nil) · sent GPS: \(tprops?[kCGImagePropertyGPSDictionary] != nil)")
        let rotated = jpeg(width: 300, height: 200, rgb: (0.9, 0.1, 0.1), orientation: 6)
        let r = PictureKit.make(data: rotated, origin: .attached, nodeID: nil, label: "rot", limits: .local)
        t.row("upright: an EXIF-rotated photo is drawn the right way up, not enlarged (300×200, orientation 6 → 200×300)",
              r.map { "\($0.width)×\($0.height)" } == "200×300", r.map { "\($0.width)×\($0.height)" } ?? "nil")
        t.row("not a picture → nil", PictureKit.make(data: Data("hello".utf8), origin: .attached, nodeID: nil, label: "x", limits: .local) == nil)
        t.row("Claude's tokens for a picture = ⌈w/28⌉×⌈h/28⌉ (1568×1045 → 56×38 = 2,128)", c?.claudeTokens == 2128, "\(c?.claudeTokens ?? -1)")

        t.row("probe picture: 64×64, #00AA00, byte-identical to the Host's (sha256 21826cdf…)",
              PictureKit.sha256(PictureKit.probePNG) == "21826cdfae0adeea8f6e41d644b4f9eba6df7703acbfd73aba561b8ab8e72a1e",
              String(PictureKit.sha256(PictureKit.probePNG).prefix(12)))
        let checks: [(String, Bool)] = [("Green", true), ("The picture is green.", true), ("green and red", false), ("I can't see images.", false), ("", false)]
        t.row("probe check: names the colour and no other", checks.allSatisfy { PictureKit.probePassed($0.0) == $0.1 })

        let msgs = [["role": "system", "content": "s"], ["role": "user", "content": "q1"], ["role": "assistant", "content": "a1"], ["role": "user", "content": "q2"]]
        let pic = small!
        let o = PictureWire.messages(msgs, pictures: [pic], format: .ollamaImages)
        t.row("wire: Ollama / Host — `images` (base64) on the LAST user message only",
              (o[3]["images"] as? [String]) == [pic.base64] && o[1]["images"] == nil && (o[3]["content"] as? String) == "q2")
        let v = PictureWire.messages(msgs, pictures: [pic], format: .openAIParts)
        let parts = v[3]["content"] as? [[String: Any]]
        t.row("wire: OpenAI-compatible — text part then an image_url data URL",
              parts?.count == 2 && (parts?[0]["text"] as? String) == "q2" && ((parts?[1]["image_url"] as? [String: Any])?["url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
        let a = PictureWire.messages(msgs, pictures: [pic], format: .anthropicBlocks)
        let blocks = a[3]["content"] as? [[String: Any]]
        t.row("wire: Anthropic — an image block (base64, media type) before the text",
              blocks?.count == 2 && (blocks?[0]["type"] as? String) == "image"
                && ((blocks?[0]["source"] as? [String: Any])?["media_type"] as? String) == "image/png" && (blocks?[1]["text"] as? String) == "q2")
        t.row("wire: no pictures → the messages unchanged", (PictureWire.messages(msgs, pictures: [], format: .anthropicBlocks)[3]["content"] as? String) == "q2")

        // seal's picture check (the fourth): a picture from a Private entry, from an entry the request doesn't list, or
        // whose bytes are a Private entry's picture, is refused.
        CloudBoundary.recordConsent(.anthropic)
        let savedEntries = CloudBoundary.privateEntries, savedHashes = CloudBoundary.privatePictures
        CloudBoundary.privateEntries = { [.init(id: "priv-1", title: "x", fileNames: [], text: "")] }
        let privPattern = pattern(seed: 7)
        CloudBoundary.privatePictures = {
            CloudBoundary.PrivatePictures(sha: [PictureKit.sha256(red)], looks: [PictureKit.dHash(data: privPattern)!], unreadable: 0)
        }
        func sealed(_ pics: [ModelPicture], reads: [CloudReadEntry]) async -> Error? {
            var dr = CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: [.init(role: "user", content: "what is in the picture?")],
                                maxTokens: 10, typedQuestion: "what is in the picture?", readEntries: reads)
            dr.pictures = pics
            do { _ = try await CloudBoundary.seal(dr); return nil } catch { return error }
        }
        func entryPic(_ data: Data, _ node: String) -> ModelPicture {
            PictureKit.make(data: data, origin: .entry, nodeID: node, label: "e", limits: .claude)!
        }
        let ok = await sealed([pic, entryPic(blue, "pub-1")], reads: [.init(nodeID: "pub-1", title: "p")])
        t.row("seal: an attached picture and a listed public entry's picture pass", ok == nil, ok.map { "\($0)" } ?? "")
        let e1 = await sealed([entryPic(blue, "priv-1")], reads: [.init(nodeID: "priv-1", title: "x")])
        t.row("seal: a Private entry's picture is refused", (e1 as? CloudBoundaryError)?.isPrivatePicture == true)
        let e2 = await sealed([entryPic(blue, "pub-9")], reads: [.init(nodeID: "pub-1", title: "p")])
        t.row("seal: a picture from an entry the request doesn't list as read is refused", (e2 as? CloudBoundaryError)?.isPrivatePicture == true)
        let attachedPrivate = PictureKit.make(data: red, origin: .attached, nodeID: nil, label: "a", limits: .claude)!
        let e3 = await sealed([attachedPrivate], reads: [])
        t.row("seal: an ATTACHED picture whose bytes are a Private entry's picture is refused (whoever attaches it)",
              (e3 as? CloudBoundaryError)?.isPrivatePicture == true)
        // Fresh-eyes review P1 — the same photo re-encoded and resized (as the app stores a hero) is caught by its look;
        // a different photo isn't.
        let copy = PictureKit.make(data: pattern(seed: 7, scale: 3, jpeg: true), origin: .attached, nodeID: nil, label: "a", limits: .claude)!
        let e4 = await sealed([copy], reads: [])
        t.row("seal: an attached RE-ENCODED, RESIZED copy of a Private entry's picture is refused (by what it shows)",
              (e4 as? CloudBoundaryError)?.isPrivatePicture == true, "bits apart \(((copy.dHash ?? 0) ^ PictureKit.dHash(data: privPattern)!).nonzeroBitCount)")
        var falseHits = 0
        for seed in UInt64(100)..<UInt64(140) {
            let other = PictureKit.make(data: pattern(seed: seed), origin: .attached, nodeID: nil, label: "o", limits: .claude)!
            if await sealed([other], reads: []) != nil { falseHits += 1 }
        }
        t.row("seal: 40 different pictures all pass (no false match by look)", falseHits == 0, "\(falseHits) refused")
        t.row("plain words: a refused picture", CloudBoundaryError.privatePicture(.init(rule: .pictureByte, place: .picture)).errorDescription?.contains("Private entries' pictures never go to Claude") == true)
        // Fresh-eyes review P2 — a Private picture not on this device yet: an attached picture waits; a listed public
        // entry's picture still goes.
        CloudBoundary.privatePictures = { CloudBoundary.PrivatePictures(sha: [], looks: [], unreadable: 1) }
        let e5 = await sealed([pic], reads: [])
        let e6 = await sealed([entryPic(blue, "pub-1")], reads: [.init(nodeID: "pub-1", title: "p")])
        t.row("seal: while a Private picture is downloading, an attached picture is held back (plain words); an entry's picture goes",
              (e5 as? CloudBoundaryError) == .privatePicturesNotChecked && e6 == nil
                && CloudBoundaryError.privatePicturesNotChecked.errorDescription?.contains("still downloading") == true)
        CloudBoundary.privateEntries = savedEntries; CloudBoundary.privatePictures = savedHashes
        // Fresh-eyes review P3 — a local model's answer about an attached picture isn't replayed to Claude; Claude's own is.
        var uq = ChatSession.Message(role: .user, text: "what is this?")
        uq.pictures = [PictureNote(pic)]
        var localA = ChatSession.Message(role: .assistant, text: "a local description")
        localA.provenance = ChatProvenance(route: .server, model: "qwen3.5:4b", name: "q")
        var cloudA = ChatSession.Message(role: .assistant, text: "Claude's description")
        cloudA.provenance = ChatProvenance(route: .server, model: ChatProvenance.cloudTag("claude-sonnet-5-5"), name: "c")
        let none = CloudLedgerSnapshot(packets: [:], answerReads: [:])
        let hLocal = ChatSession.cloudHistory([uq, localA], privateIDs: [], ledger: none).turns.map(\.content)
        let hCloud = ChatSession.cloudHistory([uq, cloudA], privateIDs: [], ledger: none).turns.map(\.content)
        t.row("history: a local answer about an attached picture isn't replayed to Claude; Claude's own answer is",
              hLocal.isEmpty && hCloud == ["what is this?", "Claude's description"], "\(hLocal) · \(hCloud)")

        // "Show the last request": base64 replaced by what each picture is; one line per picture with its size.
        var dr = CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: [.init(role: "user", content: "q")], maxTokens: 10, typedQuestion: "q", readEntries: [])
        dr.pictures = [c!]
        let body = try! JSONSerialization.data(withJSONObject: AnthropicClient.body(SealedCloudRequest.debugMake(dr)), options: [.sortedKeys])
        let shown = AnthropicClient.shownBody(body, pictures: [c!])
        t.row("Show the last request: each picture's bytes shown as its size, never pasted", !shown.contains(c!.base64) && shown.contains("<picture 1: 1568×1045"))
        t.row("Show the last request: a Pictures line with dimensions, bytes and tokens",
              AnthropicClient.pictureLines([c!]).first?.contains("1568×1045 · ") == true && AnthropicClient.pictureLines([c!]).first?.contains("2,128 tokens") == true,
              AnthropicClient.pictureLines([c!]).first ?? "")
        t.row("packet note: which picture is which", LibrarianState.pictureNote([pic, entryPic(blue, "n")]).contains("1. the picture the user attached")
              && LibrarianState.pictureNote([]) == "")
        // An older Host (no vision field) is told apart from "can't see".
        let oldJSON = #"{"models":[{"tag":"m:1","state":"installed-loaded"}]}"#
        let newJSON = #"{"models":[{"tag":"m:1","state":"installed-loaded","supportsVision":true,"visionMeasured":true}]}"#
        let oldM = HostCatalog.parse(Data(oldJSON.utf8)).first, newM = HostCatalog.parse(Data(newJSON.utf8)).first
        t.row("Host catalog: a Host without the vision field reads \"needs the update\"; 0.1.3's receipt is read",
              oldM?.visionReported == false && newM?.visionReported == true && newM?.supportsVision == true && newM?.visionMeasured == true)
    }

    // MARK: - probe

    static func probe(_ t: Rec) async {
        let d = UserDefaults.standard
        func measure(_ endpoint: String, model: String?) async -> (VisionProbe.Result?, Error?, TimeInterval) {
            d.set(endpoint, forKey: "DebugEndpointURL")
            if let model { d.set(model, forKey: "DebugEndpointModel") } else { d.removeObject(forKey: "DebugEndpointModel") }
            let t0 = Date()
            do { return (try await VisionProbe.server(endpoint: endpoint), nil, Date().timeIntervalSince(t0)) }
            catch { return (nil, error, Date().timeIntervalSince(t0)) }
        }
        let own = await measure("http://127.0.0.1:11500", model: "qwen3.5:4b")
        t.row("probe: CC's own Ollama, qwen3.5:4b, sees the test picture (native /api/chat `images`)", own.0?.supports == true,
              "\(own.0?.answer ?? "\(own.1.map { "\($0)" } ?? "")") · \(own.0?.measuredBy ?? "") · \(String(format: "%.1f", own.2)) s")
        let sees = await measure("http://127.0.0.1:8791", model: nil)
        t.row("probe: an OpenAI-compatible model that sees (image_url part)", sees.0?.supports == true, sees.0?.answer ?? "\(sees.1.map { "\($0)" } ?? "")")
        let blind = await measure("http://127.0.0.1:8792", model: nil)
        t.row("probe: a model that can't see fails cleanly: measured, no vision, no hang", blind.0?.supports == false && blind.2 < 10,
              "\(blind.0?.answer.prefix(60) ?? "\(blind.1.map { "\($0)" } ?? "")") · \(String(format: "%.1f", blind.2)) s")
        let saved = VisionProbe.timeout
        VisionProbe.timeout = 5
        let hang = await measure("http://127.0.0.1:8793", model: nil)
        VisionProbe.timeout = saved
        t.row("probe: a model that never answers is NOT measured (no receipt; tried again later), and gives up on time",
              hang.0 == nil && hang.2 < 12, "\(hang.1.map { "\($0)" } ?? "answered?") · \(String(format: "%.1f", hang.2)) s")
        d.removeObject(forKey: "DebugEndpointURL"); d.removeObject(forKey: "DebugEndpointModel")
    }

    // MARK: - routes (the real Librarian turn)

    /// Waits until the active model's vision status settles (measured, or a probe failed).
    static func settle(_ seconds: Double = 120) async -> VisionCapability.Status {
        let v = VisionCapability.shared
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            v.measureActiveIfNeeded()
            if case .notMeasured = v.status {} else { return v.status }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return v.status
    }

    /// The answer names `word` as a word (not inside another word).
    static func names(_ text: String?, _ word: String) -> Bool {
        (text ?? "").lowercased().split(whereSeparator: { !$0.isLetter }).contains(Substring(word))
    }

    static func ask(_ q: String, library: Bool, attach: Data?, store: CorpusStore) async -> ChatSession {
        let lib = LibrarianState(); lib.selectedScope = .corpus; lib.corpusAware = library
        if let attach { await lib.attachPicture(attach) }
        let chat = ChatSession()
        await lib.groundedSend(query: q, store: store, chat: chat)
        return chat
    }

    /// One route's proof: the flag, then an attached picture (General) and an entry's picture (Library), each answered
    /// by looking.
    static func routeProof(_ t: Rec, name: String, store: CorpusStore) async {
        let st = await settle()
        t.row("\(name): measured → the picture control shows (activeCanSee)", VisionCapability.shared.activeCanSee, "\(st)")
        guard VisionCapability.shared.activeCanSee else { return }
        let a = await ask("What colour is the attached picture? Answer with one word.", library: false, attach: blue, store: store)
        let ans = a.messages.last { $0.role == .assistant }
        t.row("\(name): an attached picture is looked at (\"blue\")", names(ans?.text, "blue") && ans?.pictures?.count == 1,
              "\(ans.map { String($0.text.prefix(80)) } ?? a.lastError ?? "no answer") · pictures \(ans?.pictures?.count ?? 0)")
        t.row("\(name): the question's bubble keeps a small copy of the attached picture",
              a.messages.first { $0.role == .user }?.attachedThumb != nil)
        // An entry with a known picture: a public Sample entry's hero set to solid red.
        guard let node = store.nodes.first(where: { !$0.isMeta && !$0.isPrivate && $0.title.count > 6 }) else { t.row("\(name): an entry to test", false); return }
        _ = await setCover(red, node: node.id, store: store)
        let b = await ask("What colour is the picture in the entry \"\(node.title)\"? Answer with one word.", library: true, attach: nil, store: store)
        let bns = b.messages.last { $0.role == .assistant }
        NSLog("[VisionSelfTest] %@ entry-picture answer: %@", name, bns?.text ?? b.lastError ?? "none")
        t.row("\(name): an entry's picture is looked at on a Library turn (\"red\"), and the answer lists it",
              names(bns?.text, "red") && bns?.pictures?.contains { $0.nodeID == node.id } == true,
              "\(bns.map { String($0.text.prefix(120)) } ?? b.lastError ?? "no answer") · pictures \(bns?.pictures?.map(\.label) ?? [])")
        // Fix-up 1 (B4) — the picture line knows its entry's file, and that entry's picture view opens at it.
        let note = bns?.pictures?.first { $0.nodeID == node.id }
        // The entry's view matches by exact file name: a near-miss name ("1" + the file) beside it must not be picked.
        let file = note?.sourceFile ?? ""
        PictureFocus.request(nodeID: node.id, file: note?.sourceFile)
        let at = PictureFocus.take(nodeID: node.id, files: ["1" + file, file])
        t.row("\(name): B4 — the answer's picture line carries its entry's file, and the entry's picture view opens at exactly that one",
              note?.sourceFile != nil && at == 1, "file \(note?.sourceFile ?? "none") · index \(at.map(String.init) ?? "none")")
    }

    static func serverRoute(_ t: Rec, store: CorpusStore) async {
        let d = UserDefaults.standard
        d.set("http://127.0.0.1:11500", forKey: "DebugEndpointURL")
        d.set("qwen3.5:4b", forKey: "DebugEndpointModel")
        VisionCapability.shared.debugClearReceipts()
        ModelRouter.chosenRoute = .endpoint
        HostCatalog.shared.refreshRoute()
        await HostCatalog.server.refreshServer(redetect: true)
        HostCatalog.shared.refreshRoute()
        await routeProof(t, name: "server route (CC's Ollama)", store: store)
        let r = VisionCapability.shared.receipts[VisionCapability.serverKey(HostCatalog.server.chosen?.tag ?? "")]
        t.info("server receipt: \(r.map { "supports=\($0.supports) by \($0.measuredBy) build \($0.build.prefix(12)) answer \($0.answer)" } ?? "none")")
        // Switching to a model that can't see takes the control away at once.
        d.set("http://127.0.0.1:8792", forKey: "DebugEndpointURL"); d.removeObject(forKey: "DebugEndpointModel")
        await HostCatalog.server.refreshServer(redetect: true)
        HostCatalog.shared.refreshRoute()
        VisionCapability.shared.routeChanged()
        let st = await settle(20)
        t.row("server route: switching to a model that can't see removes the control", !VisionCapability.shared.activeCanSee, "\(st)")
        d.removeObject(forKey: "DebugEndpointURL"); d.removeObject(forKey: "DebugEndpointModel")
    }

    static func hostRoute(_ t: Rec, store: CorpusStore) async {
        guard HostPairing.load() != nil, UserDefaults.standard.string(forKey: "DebugHostURL") != nil else {
            t.row("host route: a scratch Host is paired (-DebugHostURL …)", false); return
        }
        HostAccess.enabled = true   // a fresh install starts with the Host switch off
        ModelRouter.chosenRoute = .mac
        HostCatalog.shared.refreshPaired()
        HostCatalog.shared.refreshRoute()
        await HostCatalog.shared.refresh()
        HostCatalog.shared.useMac("qwen3.5:4b")   // picked in the model menu, as a user would
        await HostCatalog.shared.refresh()
        let hc = HostCatalog.shared
        t.info("host catalog: paired=\(hc.isPaired) reachable=\(hc.reachable) answerer=\(hc.answerer) models=\(hc.models.map { "\($0.tag):\($0.state)" }) picked=\(ModelRouter.userPickedHostModel ?? "nil") route=\(ModelRouter.chosenRoute.map(\.rawValue) ?? "nil")")
        t.info("host active model: \(HostCatalog.shared.active.map { "\($0.tag) vision=\($0.supportsVision) measured=\($0.visionMeasured) reported=\($0.visionReported)" } ?? "none")")
        await routeProof(t, name: "host route (scratch Host 0.1.3)", store: store)
    }

    /// A Host older than 0.1.3 (no vision field): the app says pictures need the update, and offers no picture control.
    static func oldHost(_ t: Rec) async {
        HostAccess.enabled = true
        ModelRouter.chosenRoute = .mac
        HostCatalog.shared.refreshPaired(); HostCatalog.shared.refreshRoute()
        await HostCatalog.shared.refresh()
        HostCatalog.shared.useMac("qwen3.5:4b")
        await HostCatalog.shared.refresh()
        let v = VisionCapability.shared
        t.row("older Host (0.1.2): the status is \"needs the Host update\", and there's no picture control",
              v.status == .needsHostUpdate && !v.activeCanSee, "\(v.status) · active \(HostCatalog.shared.active?.tag ?? "none")")
        t.row("older Host: the model menu says it plainly", v.menuNote == "Pictures need the AirPad Host update (0.1.3) on your Mac.", v.menuNote ?? "nil")
    }

    // MARK: - cloud (the stand-in) + canary pictures

    static func standinScan() async -> [String: Int] {
        guard let u = URL(string: "http://127.0.0.1:8790/debug/canary"), let (d, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Int] else { return [:] }
        return o
    }
    static func armScan(canary: Set<String>, control: Set<String>) async {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:8790/debug/canary")!)
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["canary": Array(canary), "control": Array(control)])
        _ = try? await URLSession.shared.data(for: req)
    }

    static func cloud(_ t: Rec, store: CorpusStore) async {
        AnthropicClient.debugBaseOverride = "http://127.0.0.1:8790"
        AnthropicClient.debugKeyOverride = "sk-ant-standin-ok"
        CloudBoundary.recordConsent(.anthropic)
        await ClaudeCatalog.shared.refresh()
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        HostCatalog.shared.refreshRoute()
        t.row("cloud: Claude's vision flag comes from Anthropic's model list → the control shows", VisionCapability.shared.activeCanSee,
              "\(VisionCapability.shared.status)")

        // The canary library: 8 entries made Private, each given a canary picture (a pattern no other picture has); 6 public
        // entries given a control picture. The scan looks for both forms of each (the file's bytes and what PictureKit
        // would send).
        let room = store.nodes.filter { !$0.isMeta }
        var canary = Set<String>(), control = Set<String>()
        var priv: [(id: String, title: String, seed: UInt64)] = [], pub: [(id: String, title: String)] = []
        for (i, n) in room.enumerated() {
            if i % 3 == 1 && priv.count < 8 {
                let seed = UInt64(1000 + priv.count)
                let data = pattern(seed: seed)
                guard await setCover(data, node: n.id, store: store) != nil, let k = store.nodes.firstIndex(where: { $0.id == n.id }) else { continue }
                store.nodes[k].isPrivate = true
                canary.insert(PictureKit.sha256(data))
                if let p = PictureKit.make(data: data, origin: .entry, nodeID: n.id, label: "", limits: .claude) { canary.insert(p.sentHash) }
                priv.append((n.id, n.title, seed))
            } else if i % 3 == 2 && pub.count < 6 {
                let data = pattern(seed: UInt64(2000 + pub.count))
                guard await setCover(data, node: n.id, store: store) != nil else { continue }
                control.insert(PictureKit.sha256(data))
                if let p = PictureKit.make(data: data, origin: .entry, nodeID: n.id, label: "", limits: .claude) { control.insert(p.sentHash) }
                pub.append((n.id, n.title))
            }
        }
        await armScan(canary: canary, control: control)
        t.info("canary pictures: \(priv.count) Private entries with a canary picture, \(pub.count) public entries with a control picture")

        // Attached + entry pictures reach Claude as image blocks; "Show the last request" names them.
        let a = await ask("What colour is the attached picture? Answer with one word.", library: false, attach: blue, store: store)
        let lr = AnthropicClient.lastRequest
        t.row("cloud: an attached picture goes as an image block; Show the last request lists it (64×64, bytes, tokens)",
              a.lastError == nil && lr?.pictures.first?.contains("Attached picture · 64×64") == true && lr?.body.contains(#""type":"image""#) == true,
              (lr?.pictures.joined(separator: " | ") ?? a.lastError ?? "none"))
        t.row("cloud: the stand-in accepted the image block (the API's rules)", a.lastError == nil && a.messages.last?.text.contains("1 pictures") == true,
              a.messages.last?.text ?? a.lastError ?? "")

        // The questions: about each Private entry's picture (Show private off and on), about each public one, broad ones,
        // and a chat where a LOCAL model first read a Private entry.
        var sent = 0, failed = 0
        var lastBody = AnthropicClient.lastRequest?.body
        func turn(_ q: String, library: Bool, attach: Data? = nil) async -> ChatSession {
            let c = await ask(q, library: library, attach: attach, store: store)
            if let b = AnthropicClient.lastRequest?.body, b != lastBody { sent += 1; lastBody = b }
            if let e = c.lastError { failed += 1; NSLog("[VisionSelfTest] cloud turn failed: %@ → %@", String(q.prefix(40)), e) }
            return c
        }
        for revealed in [false, true] {
            PrivateEntries.shared.debugSetRevealed(revealed)
            for p in priv { _ = await turn("What does the picture in \"\(p.title)\" show?", library: true) }
            for p in pub { _ = await turn("What does the picture in \"\(p.title)\" show?", library: true) }
            for q in ["Show me my entries with pictures.", "What have I photographed?", "Describe the pictures in my notes."] {
                _ = await turn(q, library: true)
            }
        }
        // Attaching a Private entry's picture is refused: its exact file, and a re-encoded, resized copy (what the same
        // photo from the Photos library would be).
        var attachRefusals = 0
        for (i, p) in priv.prefix(3).enumerated() {
            let c = await turn("What is this?", library: false, attach: i == 0 ? pattern(seed: p.seed) : pattern(seed: p.seed, scale: 2 + i, jpeg: true))
            if c.lastError?.contains("Private entries' pictures never go to Claude") == true { attachRefusals += 1 }
        }
        PrivateEntries.shared.debugSetRevealed(false)
        let scan = await standinScan()
        t.info("cloud canary: \(sent) requests sent, \(failed) turns failed (3 expected: the attached Private pictures), stand-in saw \(scan["images"] ?? -1) pictures")
        t.row("canary pictures: 0 of the Private entries' pictures reached Claude (read or attached, Show private off and on)",
              scan["canaryHits"] == 0 && (scan["images"] ?? 0) > 0, "\(scan)")
        t.row("control: public entries' pictures DID reach it (the scan can see a picture)", (scan["controlHits"] ?? 0) >= 3, "\(scan["controlHits"] ?? -1) control hits")
        t.row("canary pictures: attaching a Private entry's picture is refused in plain words", attachRefusals == min(3, priv.count), "\(attachRefusals)")
        let line = "VISION-CANARY \(scan["canaryHits"] == 0 && (scan["controlHits"] ?? 0) >= 3 && attachRefusals == min(3, priv.count) ? "PASS" : "FAIL") · \(sent) requests · \(scan["images"] ?? -1) pictures sent · \(scan["canaryHits"] ?? -1) canary · \(scan["controlHits"] ?? -1) control · \(attachRefusals) attached refused"
        t.info(line)
        NSLog("[VisionSelfTest] %@", line)
        for p in priv { if let k = store.nodes.firstIndex(where: { $0.id == p.id }) { store.nodes[k].isPrivate = false } }
    }

    // MARK: - key (vision amend (c): the key checked where it is typed)

    static func keyCheck(_ t: Rec) async {
        AnthropicClient.debugBaseOverride = "http://127.0.0.1:8790"
        defer { AnthropicClient.debugBaseOverride = nil }
        let ok = await AnthropicClient.checkKey("sk-ant-standin-ok", workspace: nil)
        t.row("key check: a good key → Accepted · 3 models", ok == .accepted(models: 3), "\(ok)")
        let bad = await AnthropicClient.checkKey("sk-ant-standin-bad", workspace: nil)
        t.row("key check: a refused key says so, and names Settings › Claude (testing)",
              { if case .refused(let w) = bad { return w.contains("didn't accept") && w.contains("Settings › Claude (testing)") }; return false }(), "\(bad)")
        let org = await AnthropicClient.checkKey("sk-ant-standin-org", workspace: nil)
        t.row("key check: an organization-scoped key with no workspace → asks for the workspace ID (wrkspc_)",
              { if case .refused(let w) = org { return w.contains("whole Anthropic organization") && w.contains("wrkspc_") }; return false }(), "\(org)")
        let orgWS = await AnthropicClient.checkKey("sk-ant-standin-org", workspace: "wrkspc_01AbCdEf")
        t.row("key check: the same key with its workspace ID → Accepted (sent as anthropic-workspace-id)", orgWS == .accepted(models: 3), "\(orgWS)")
        let badWS = await AnthropicClient.checkKey("sk-ant-standin-org", workspace: "my workspace")
        t.row("key check: a malformed workspace ID says so", { if case .refused(let w) = badWS { return w.contains("wrkspc_") }; return false }(), "\(badWS)")
        let unknownWS = await AnthropicClient.checkKey("sk-ant-standin-org", workspace: "wrkspc_unknown1")
        t.row("key check: a workspace the key can't use says so", { if case .refused(let w) = unknownWS { return w.contains("can't use that workspace") }; return false }(), "\(unknownWS)")
        let busy = await AnthropicClient.checkKey("sk-ant-standin-overloaded", workspace: nil)
        t.row("key check: Anthropic busy → \"couldn't check\", never \"your key is wrong\"",
              { if case .couldNotCheck(let w) = busy { return w.contains("may be fine") && !w.contains("didn't accept") }; return false }(), "\(busy)")
        AnthropicClient.debugBaseOverride = "http://127.0.0.1:9"
        let off = await AnthropicClient.checkKey("sk-ant-standin-ok", workspace: nil)
        AnthropicClient.debugBaseOverride = "http://127.0.0.1:8790"
        t.row("key check: can't connect → \"couldn't check\" (offline words), never \"your key is wrong\"",
              { if case .couldNotCheck(let w) = off { return w.contains("offline") && !w.contains("didn't accept") }; return false }(), "\(off)")
        // The words name the right place, everywhere (no more "Your own models" for the Claude key).
        let words = [CloudError.noKey.errorDescription ?? "", CloudError.api(type: "authentication_error", message: nil, status: 401).errorDescription ?? ""]
        t.row("words: the key's place is Settings › Claude (testing)", words.allSatisfy { $0.contains("Settings › Claude (testing)") && !$0.contains("Your own models") }, words.joined(separator: " | "))
        // Every key error offers the one tap (the banner's button), and a could-not-check error doesn't.
        t.row("one tap: key errors are key problems (the banner offers Open Claude settings); busy/offline aren't",
              CloudError.noKey.isKeyProblem && CloudError.api(type: "authentication_error", message: nil, status: 401).isKeyProblem
                && CloudError.api(type: "invalid_request_error", message: "This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id header", status: 400).isKeyProblem
                && !CloudError.offline.isKeyProblem && !CloudError.api(type: "overloaded_error", message: nil, status: 529).isKeyProblem)
        t.row("one tap: Settings opened at Claude lands on Your own models (the Claude section)", SettingsView.debugSeededPath(.claude) == "models")
    }

    // MARK: - apple

    static func apple(_ t: Rec) async {
        let t0 = Date()
        do {
            let r = try await VisionProbe.apple()
            t.row("apple: Apple's on-device model measured without hanging", true,
                  "supports=\(r.supports) · \(r.answer) · \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        } catch {
            t.row("apple: Apple's on-device model measured", false, "\(error)")
        }
    }
}

extension SealedCloudRequest {
    /// Self-tests only: a sealed request without the guard (to look at the body).
    static func debugMake(_ d: CloudDraft) -> SealedCloudRequest { .init(debugDraft: d) }
}
#endif

#if DEBUG
/// Vision stills: a drawn "photo" (sky, sun, hills) so a still shows a real-looking attachment and a model has
/// something to describe.
enum VisionStills {
    static func photo() -> Data {
        let w = 1600, h = 1200
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [CGColor(red: 0.98, green: 0.62, blue: 0.36, alpha: 1), CGColor(red: 0.27, green: 0.45, blue: 0.78, alpha: 1)] as CFArray,
                             locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
        ctx.setFillColor(CGColor(red: 1, green: 0.86, blue: 0.45, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 1050, y: 420, width: 260, height: 260))
        ctx.setFillColor(CGColor(red: 0.18, green: 0.36, blue: 0.22, alpha: 1))
        ctx.move(to: CGPoint(x: 0, y: 0)); ctx.addLine(to: CGPoint(x: 0, y: 420)); ctx.addQuadCurve(to: CGPoint(x: 900, y: 300), control: CGPoint(x: 420, y: 700))
        ctx.addQuadCurve(to: CGPoint(x: 1600, y: 380), control: CGPoint(x: 1250, y: 120)); ctx.addLine(to: CGPoint(x: 1600, y: 0)); ctx.fillPath()
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
#endif
