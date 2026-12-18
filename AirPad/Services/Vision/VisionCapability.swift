import Foundation
import Observation
import FoundationModels
import ImageIO

/// Vision (2026-12-18) — can the model answering right now SEE pictures? Measured, never inherited (T, 2026-12-17:
/// "if a model does support vision, it's suddenly an option in the chat interface"):
///   • Claude — Anthropic's own model list (`capabilities.image_input.supported`); no test picture, no cost.
///   • The user's Mac (AirPad Host 0.1.3+) — the Host measures it with a test picture and reports the receipt in its
///     catalog. An older Host can't: the app says the Host needs its update.
///   • The user's own server (Ollama, LM Studio, any OpenAI-compatible server) — this app sends the test picture once
///     per model (and build), checks the answer, and keeps the receipt. A model that can't see fails cleanly (an error
///     or a wrong answer); one that doesn't answer in time stays "not measured" and is tried again later.
///   • Apple's on-device model — iOS 27's `capabilities.contains(.vision)`, then the test picture, once per OS build.
/// The composer's picture control and the entry pictures in a Library packet both read `status` / `activeCanSee`.
@MainActor @Observable
final class VisionCapability {
    static let shared = VisionCapability()

    enum Status: Equatable {
        case canSee(String)          // where it was measured
        case cannotSee(String)       // why not, in plain words
        case notMeasured(String)     // not known yet (a probe is due or running)
        case needsHostUpdate         // the Mac's Host is older than 0.1.3
    }

    /// One measured receipt (persisted): the answer, when, and where the measure ran.
    struct Receipt: Codable, Equatable {
        var supports: Bool
        var at: Date
        var measuredBy: String
        var build: String            // the model's build (digest) or the OS build it was measured on
        var answer: String           // what the model said to the test picture (a word or two), or the error
    }

    private static let receiptsKey = "visionReceipts"
    private(set) var receipts: [String: Receipt] = [:]
    private(set) var probing: Set<String> = []
    /// Bumped when the route or the Claude pick changes (neither is observable on its own).
    private var routeTick = 0
    private var lastFailedProbe: [String: Date] = [:]
    private var observer: NSObjectProtocol?

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.receiptsKey),
           let r = try? JSONDecoder().decode([String: Receipt].self, from: d) { receipts = r }
        observer = NotificationCenter.default.addObserver(forName: .librarianRouteChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { VisionCapability.shared.routeChanged() }
        }
    }

    func routeChanged() {
        routeTick &+= 1
        measureActiveIfNeeded()
    }

    // MARK: - What the composer reads

    /// The active model can see: the picture control shows, and entry pictures go with a Library turn.
    var activeCanSee: Bool { if case .canSee = status { return true }; return false }

    var status: Status {
        _ = routeTick
        #if DEBUG
        if let forced = UserDefaults.standard.string(forKey: "VisionForce") {   // stills/self-tests: "yes" | "no"
            return forced == "yes" ? .canSee("forced (DEBUG)") : .cannotSee("forced (DEBUG)")
        }
        #endif
        let cat = HostCatalog.shared
        switch cat.answerer {
        case .claude:
            guard let id = ClaudeCatalog.pickedModel, let m = ClaudeCatalog.shared.models.first(where: { $0.id == id }) else {
                return .notMeasured("Claude's model list hasn't loaded yet.")
            }
            switch m.imageInput {
            case true?: return .canSee("Anthropic's model list")
            case false?: return .cannotSee("\(m.displayName) doesn't take pictures (Anthropic's model list).")
            case nil: return .notMeasured("Anthropic's model list doesn't say whether \(m.displayName) takes pictures.")
            }
        case .mac:
            guard let a = cat.active else { return .notMeasured("No model is loaded on your Mac.") }
            if !a.visionReported { return .needsHostUpdate }
            if a.visionMeasured { return a.supportsVision ? .canSee("AirPad Host on your Mac") : .cannotSee("\(a.friendlyName) can't see pictures (measured on your Mac).") }
            return .notMeasured("Your Mac hasn't measured \(a.friendlyName) yet: it measures the model that's loaded.")
        case .endpoint:
            guard let c = HostCatalog.server.chosen else { return .notMeasured("Your server hasn't listed a model yet.") }
            let key = Self.serverKey(c.tag)
            if let r = receipts[key] {
                return r.supports ? .canSee("this app, on your server") : .cannotSee("\(HostCatalog.server.name(c)) can't see pictures (measured on your server).")
            }
            return .notMeasured(probing.contains(key) ? "Checking whether \(HostCatalog.server.name(c)) can see pictures…"
                                                      : "Not measured yet.")
        case .onDevice:
            if let r = receipts[Self.appleKey] {
                return r.supports ? .canSee("this app, on this \(ModelRouter.deviceNoun)") : .cannotSee("Apple's on-device model can't see pictures here.")
            }
            if #unavailable(iOS 27) { return .cannotSee("Apple's on-device model takes pictures from iOS 27.") }
            return .notMeasured(probing.contains(Self.appleKey) ? "Checking whether Apple's model can see pictures…" : "Not measured yet.")
        case .none:
            return .cannotSee("No model is answering.")
        }
    }

    /// The one line the model menu shows under the active model about pictures (nil: nothing worth saying).
    var menuNote: String? {
        switch status {
        case .canSee: return "Can see pictures"
        case .needsHostUpdate: return "Pictures need the AirPad Host update (0.1.3) on your Mac."
        case .cannotSee, .notMeasured: return nil
        }
    }

    // MARK: - Keys

    static func serverKey(_ model: String) -> String { "server|" + model }
    static let appleKey = "apple"
    static var osBuild: String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var b = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &b, &size, nil, 0)
        return String(cString: b)
    }

    // MARK: - Measuring

    /// Measures the active model when it's a model this app measures (the user's server, Apple's) and there is no
    /// receipt for it (or the build changed). Cheap to call often: at most one probe per model at a time, and a failed
    /// probe waits 10 minutes.
    func measureActiveIfNeeded() {
        switch HostCatalog.shared.answerer {
        case .endpoint:
            guard let c = HostCatalog.server.chosen, let endpoint = HostCatalog.shared.endpoint else { return }
            let key = Self.serverKey(c.tag)
            let build = HostCatalog.server.serverModels.first { $0.id == c.tag }?.digest ?? ""
            if let r = receipts[key], r.build == build { return }
            startProbe(key: key, build: build) { try await VisionProbe.server(endpoint: endpoint) }
        case .onDevice:
            let build = Self.osBuild
            if let r = receipts[Self.appleKey], r.build == build { return }
            startProbe(key: Self.appleKey, build: build) { try await VisionProbe.apple() }
        default:
            return
        }
    }

    private func startProbe(key: String, build: String, _ probe: @escaping @Sendable () async throws -> VisionProbe.Result) {
        guard !probing.contains(key) else { return }
        if let f = lastFailedProbe[key], Date().timeIntervalSince(f) < 600 { return }
        probing.insert(key)
        Task {
            defer { probing.remove(key) }
            do {
                let r = try await probe()
                record(key: key, Receipt(supports: r.supports, at: Date(), measuredBy: r.measuredBy, build: build, answer: r.answer))
            } catch {
                lastFailedProbe[key] = Date()
                NSLog("[Vision] probe %@ not measured: %@", key, error.localizedDescription)
            }
        }
    }

    func record(key: String, _ r: Receipt) {
        receipts[key] = r
        if let d = try? JSONEncoder().encode(receipts) { UserDefaults.standard.set(d, forKey: Self.receiptsKey) }
        NSLog("[Vision] receipt %@ supports=%@ answer=%@", key, r.supports ? "YES" : "no", r.answer)
    }

    #if DEBUG
    func debugClearReceipts() { receipts = [:]; lastFailedProbe = [:]; UserDefaults.standard.removeObject(forKey: Self.receiptsKey) }
    #endif
}

/// The test picture, sent to one model, its answer checked.
enum VisionProbe {
    struct Result: Sendable { let supports: Bool; let answer: String; let measuredBy: String }
    enum ProbeError: LocalizedError { case timedOut, unreachable(String)
        var errorDescription: String? {
            switch self { case .timedOut: return "no answer in time"; case .unreachable(let s): return s }
        }
    }

    nonisolated(unsafe) static var timeout: TimeInterval = 60   // the self-test shortens it for the "hang" row

    /// The user's own server. Ollama: native `/api/chat` with `images`; anything else: `/v1/chat/completions` with an
    /// `image_url` part. An HTTP refusal (a model with no picture input) is a clean "can't see".
    static func server(endpoint: String) async throws -> Result {
        guard let base = URL(string: endpoint) else { throw ProbeError.unreachable("bad endpoint") }
        let target = try await CustomServer.chatTarget(endpoint: endpoint)
        let pic = PictureKit.make(data: PictureKit.probePNG, origin: .attached, nodeID: nil, label: "test picture", limits: .local)!
        var req: URLRequest
        let msg = [["role": "user", "content": PictureKit.probeQuestion]]
        if target.kind.isOllama {
            req = URLRequest(url: base.appendingPathComponent("api/chat"), timeoutInterval: timeout)
            var body = CustomServer.ollamaChatBody(model: target.model, messages: PictureWire.messages(msg, pictures: [pic], format: .ollamaImages),
                                                   numCtx: target.contextTokens, think: target.thinking == true ? false : nil, stream: false, maxTokens: 64)
            body["keep_alive"] = nil
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else {
            req = URLRequest(url: base.appendingPathComponent("v1/chat/completions"), timeoutInterval: timeout)
            var body: [String: Any] = ["model": target.model, "stream": false, "max_tokens": 64,
                                       "messages": PictureWire.messages(msg, pictures: [pic], format: .openAIParts)]
            if let effort = await ModelRouter.serverReasoningOff(base: base, model: target.model) { body["reasoning_effort"] = effort }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ModelRouter.applyEndpointAuth(&req)
        let where_ = "\(target.kind.label) · \(target.model)"
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch let e as URLError where e.code == .timedOut { throw ProbeError.timedOut }
        catch { throw ProbeError.unreachable(error.localizedDescription) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if (400...499).contains(status) {
            // The server refused the picture: this model has no picture input.
            let msg = String(decoding: data.prefix(160), as: UTF8.self)
            return Result(supports: false, answer: "refused (HTTP \(status)): \(msg)", measuredBy: where_)
        }
        guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.unreachable("HTTP \(status)")
        }
        let answer: String
        if target.kind.isOllama {
            let m = obj["message"] as? [String: Any]
            answer = ((m?["content"] as? String) ?? "") + " " + ((m?["thinking"] as? String) ?? "")
        } else {
            let m = ((obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])
            answer = ((m?["content"] as? String) ?? "") + " " + ((m?["reasoning_content"] as? String) ?? (m?["reasoning"] as? String) ?? "")
        }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(supports: PictureKit.probePassed(trimmed), answer: String(trimmed.prefix(80)), measuredBy: where_)
    }

    /// Apple's on-device model (iOS 27+): its declared capability first, then the test picture.
    static func apple() async throws -> Result {
        guard #available(iOS 27, *) else { return Result(supports: false, answer: "iOS 26: no picture input", measuredBy: "Apple on-device") }
        let model = SystemLanguageModel.default
        guard model.isAvailable else { throw ProbeError.unreachable("Apple Intelligence isn't ready") }
        guard model.capabilities.contains(.vision) else {
            return Result(supports: false, answer: "the model has no vision capability", measuredBy: "Apple on-device")
        }
        guard let pic = PictureKit.make(data: PictureKit.probePNG, origin: .attached, nodeID: nil, label: "test picture", limits: .local),
              let cg = pic.cgImage() else { throw ProbeError.unreachable("no test picture") }
        let session = LanguageModelSession(model: model)
        let answer: String = try await withThrowingTaskGroup(of: String.self) { g in
            g.addTask {
                let r = try await session.respond { PictureKit.probeQuestion; Attachment(cg) }
                return r.content
            }
            g.addTask { try await Task.sleep(for: .seconds(timeout)); throw ProbeError.timedOut }
            let first = try await g.next() ?? ""
            g.cancelAll()
            return first
        }
        let t = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(supports: PictureKit.probePassed(t), answer: String(t.prefix(80)), measuredBy: "Apple on-device")
    }
}
