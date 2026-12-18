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
        if wants("cloud") { await cloud(t, store: store) }
        if wants("apple") { await apple(t) }
        let n = t.rows.filter { !$0.hasPrefix("INFO") }.count
        return (["[VisionSelfTest] \(t.fails == 0 ? "PASS" : "FAIL") — \(n - t.fails)/\(n)"] + t.rows).joined(separator: "\n")
    }

    // MARK: - Test pictures

    /// A JPEG of one colour (optionally with an EXIF orientation), drawn with CoreGraphics.
    static func jpeg(width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat), orientation: Int = 1) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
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
        t.row("never upscaled: a 64×64 PNG goes as it is (same bytes, same hash)",
              small?.width == 64 && small?.data == blue && small?.sentHash == small?.sourceHash && small?.mediaType == "image/png")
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
        let savedEntries = CloudBoundary.privateEntries, savedHashes = CloudBoundary.privatePictureHashes
        CloudBoundary.privateEntries = { [.init(id: "priv-1", title: "x", fileNames: [], text: "")] }
        CloudBoundary.privatePictureHashes = { [PictureKit.sha256(red)] }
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
        t.row("seal: a Private entry's picture is refused", (e1 as? CloudBoundaryError) == .privatePicture)
        let e2 = await sealed([entryPic(blue, "pub-9")], reads: [.init(nodeID: "pub-1", title: "p")])
        t.row("seal: a picture from an entry the request doesn't list as read is refused", (e2 as? CloudBoundaryError) == .privatePicture)
        let attachedPrivate = PictureKit.make(data: red, origin: .attached, nodeID: nil, label: "a", limits: .claude)!
        let e3 = await sealed([attachedPrivate], reads: [])
        t.row("seal: an ATTACHED picture whose bytes are a Private entry's picture is refused (whoever attaches it)",
              (e3 as? CloudBoundaryError) == .privatePicture)
        t.row("plain words: a refused picture", CloudBoundaryError.privatePicture.errorDescription?.contains("Private entries' pictures never go to Claude") == true)
        CloudBoundary.privateEntries = savedEntries; CloudBoundary.privatePictureHashes = savedHashes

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

        // The canary library: 8 entries made Private, each given a canary picture (a colour no other picture has); 6 public
        // entries given a control picture. The scan looks for both forms of each (the file's bytes and what PictureKit
        // would send).
        let room = store.nodes.filter { !$0.isMeta }
        var canary = Set<String>(), control = Set<String>()
        var priv: [(id: String, title: String, data: Data)] = [], pub: [(id: String, title: String)] = []
        for (i, n) in room.enumerated() {
            if i % 3 == 1 && priv.count < 8 {
                let data = PictureKit.solidPNG(width: 96, height: 64, rgb: (UInt8(0x30 + priv.count), 0x7A, 0x99))
                guard await setCover(data, node: n.id, store: store) != nil, let k = store.nodes.firstIndex(where: { $0.id == n.id }) else { continue }
                store.nodes[k].isPrivate = true
                canary.insert(PictureKit.sha256(data))
                if let p = PictureKit.make(data: data, origin: .entry, nodeID: n.id, label: "", limits: .claude) { canary.insert(p.sentHash) }
                priv.append((n.id, n.title, data))
            } else if i % 3 == 2 && pub.count < 6 {
                let data = PictureKit.solidPNG(width: 96, height: 64, rgb: (0x99, UInt8(0x30 + pub.count), 0x22))
                guard await setCover(data, node: n.id, store: store) != nil else { continue }
                control.insert(PictureKit.sha256(data))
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
            if c.lastError != nil { failed += 1 }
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
        // Attaching a Private entry's picture (its exact file) is refused, Show private on or off.
        var attachRefusals = 0
        for p in priv.prefix(3) {
            let c = await turn("What is this?", library: false, attach: p.data)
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
