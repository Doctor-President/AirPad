import Foundation
import Observation

/// Cloud keys first cut — what this device knows about cloud turns, kept in its OWN file on this device
/// (`Application Support/cloud-ledger.json`), never in the library: the 11-15 format rule forbids new fields in
/// `chats.json` (older builds drop them when they rewrite it), and this is per-device knowledge anyway.
///   • per cloud answer: the model, the exact usage, the estimate, the entries it read ("What it read");
///   • per Library question (any route): the entries its packet carried — the cloud history uses this to drop an
///     earlier exchange that read an entry that is private now (an exchange that can't say is dropped too).
@MainActor @Observable
final class CloudLedger {
    static let shared = CloudLedger()

    private struct File: Codable {
        var answers: [String: CloudAnswerInfo] = [:]
        var packets: [String: [String]] = [:]
    }
    private var file = File()
    @ObservationIgnored private let url: URL?

    init(url: URL? = CloudLedger.defaultURL) {
        self.url = url
        if let url, let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) { file = f }
    }

    nonisolated static var defaultURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cloud-ledger.json")
    }

    /// Part I (5, T's check 12-27 step 4) — an answer recorded before its model had a price is priced when it is read, once
    /// the table knows the model (its usage is kept whole), so it never reads "cost unknown" again. Nothing is written here
    /// (it may be read from a view's body).
    func answer(_ id: UUID) -> CloudAnswerInfo? {
        guard var info = file.answers[id.uuidString] else { return nil }
        if info.estimateUSD == nil, let e = ClaudePrices.estimate(info.usage, model: info.model) {
            info.estimateUSD = e
            info.estimateApprox = ClaudePrices.isApprox(info.model) ? true : nil
        }
        return info
    }
    func packet(_ userMessageID: UUID) -> [String]? { file.packets[userMessageID.uuidString] }

    func recordAnswer(_ id: UUID, _ info: CloudAnswerInfo) {
        var info = info
        // Fix-up 2 (B) — the one place an answer's estimate is saved: mark it ≈ when its model was priced as an older one.
        info.estimateApprox = info.estimateUSD != nil && ClaudePrices.isApprox(info.model) ? true : nil
        file.answers[id.uuidString] = info
        save()
    }
    func notePacket(_ userMessageID: UUID, nodeIDs: [String]) {
        file.packets[userMessageID.uuidString] = nodeIDs
        if file.packets.count > 4_000 { file.packets = [:] }   // bounded; an unknown packet only drops cloud history
        save()
    }

    /// The chat's cloud total (every answer in it this device recorded).
    func chatTotal(_ messages: [ChatSession.Message]) -> (dollars: Double, answers: Int, unpriced: Int) {
        var d = 0.0, n = 0, u = 0
        for m in messages where m.role == .assistant {
            guard let a = answer(m.id) else { continue }
            n += 1
            if let e = a.estimateUSD { d += e } else { u += 1 }
        }
        return (d, n, u)
    }

    /// Fix-up 2 (B) — how many of the chat's answers were priced ≈ (as an older model).
    func chatApprox(_ messages: [ChatSession.Message]) -> Int {
        messages.filter { $0.role == .assistant }.reduce(0) { $0 + (answer($1.id)?.estimateApprox == true ? 1 : 0) }
    }

    private func save() {
        guard let url, let d = try? JSONEncoder().encode(file) else { return }
        try? d.write(to: url, options: .atomic)
    }

    #if DEBUG
    func debugReset() { file = File(); save() }
    #endif
}

/// What the cloud history reads from the ledger (a protocol so the self-test can hand it a fixture).
protocol CloudLedgerReading {
    func packetIDs(_ userMessageID: UUID) -> [String]?
    func answerReadIDs(_ answerID: UUID) -> [String]
}

/// A snapshot of the ledger, safe to read off the main actor.
struct CloudLedgerSnapshot: CloudLedgerReading, Sendable {
    var packets: [String: [String]]
    var answerReads: [String: [String]]
    func packetIDs(_ id: UUID) -> [String]? { packets[id.uuidString] }
    func answerReadIDs(_ id: UUID) -> [String] { answerReads[id.uuidString] ?? [] }
}

extension CloudLedger: CloudLedgerReading {
    nonisolated func packetIDs(_ userMessageID: UUID) -> [String]? {
        MainActor.assumeIsolated { packet(userMessageID) }
    }
    nonisolated func answerReadIDs(_ answerID: UUID) -> [String] {
        MainActor.assumeIsolated { answer(answerID)?.readEntries.map(\.nodeID) ?? [] }
    }
}
