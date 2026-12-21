import Foundation

/// Librarian rebuild step 2 (rules map options (d) window part + (e); T 12-19: "why create this artificial limitation
/// for a model that's powerful enough") — ONE profile per answering model: its context window, how much a Library read
/// may fill, how many pictures a turn carries, and how long an answer may run. Before this, Claude shared the small
/// models' limits: a 20,480-token window (`ModelRouter.swift` `.anthropic`), a 12,000-token read target, 4 pictures from
/// entries + 1 attached, and a 3,072-token answer cap that stopped a 1,500-word answer T asked for (12-20).
///
/// Where each number comes from:
/// - **Claude:** the window is Anthropic's own `max_input_tokens` for the picked model (listed with the key, cached by
///   `ClaudeCatalog`); 200,000 when the list hasn't said. A read may fill the window minus room for history and the
///   answer (capped at 150,000): what Claude reads is bounded by the user's cost line (the plan card, step 4), not by a
///   small model's window. Pictures: every picture of the entries read, up to Anthropic's documented 100 a request on
///   200k-window models (and 20 MB of pictures, under the 32 MB request cap). Answers: 8,192 tokens (~2,400 words; a
///   table 16,384).
/// - **Your server:** the window is the model's real served window (`CustomServer.cachedContext`, read from the server);
///   4,096 until it has been read. Reads keep the 12,000-token target (BT2.1: a small model does worse with more).
/// - **The Host** (behind its developer switch, unchanged): 20,480 as set by BW3.
/// - **Apple's model:** 4,096 (a hard window).
/// - Local models keep 4 pictures from entries + 1 attached (measured per model for whether they can see at all;
///   the answer says "4 of 7"). Their answer cap grows with the window: 3,072 (table 4,096) on a small window, up to
///   8,192 on a 32k+ one — loops are still caught by `RunawayGuard` and the turn clock.
struct ModelProfile: Sendable, Equatable {
    enum Kind: String, Sendable { case claude, server, host, apple, local }
    let kind: Kind
    let windowTokens: Int
    let readTargetTokens: Int
    let maxPicturesPerTurn: Int
    let maxPicturesFromEntries: Int
    /// Largest total picture bytes a turn carries (nil = no limit beyond the count).
    let maxPictureBytes: Int?
    let answerTokens: Int
    let tableAnswerTokens: Int

    /// The profile of whatever answers the next turn. Reads the Keychain (via `ModelRouter.active`): off the render path.
    static var active: ModelProfile { profile(for: ModelRouter.active) }

    static func profile(for provider: ModelRouter.Provider) -> ModelProfile {
        switch provider {
        case .anthropic(let model):
            let window = claudeWindow(model: model)
            return ModelProfile(kind: .claude, windowTokens: window,
                                readTargetTokens: min(150_000, max(12_000, window - 40_000)),
                                maxPicturesPerTurn: 100, maxPicturesFromEntries: 100, maxPictureBytes: 20_000_000,
                                answerTokens: 8_192, tableAnswerTokens: 16_384)
        case .ollama(let endpoint):
            return local(.server, window: CustomServer.cachedContext(endpoint: endpoint) ?? 4_096)
        case .host:
            return local(.host, window: 20_480)
        case .foundationModel:
            return local(.apple, window: 4_096)
        case .local:
            return local(.local, window: 4_096)
        }
    }

    private static func local(_ kind: Kind, window: Int) -> ModelProfile {
        let answer = window >= 32_768 ? 8_192 : window >= 16_384 ? 4_096 : 3_072
        return ModelProfile(kind: kind, windowTokens: window, readTargetTokens: 12_000,
                            maxPicturesPerTurn: PictureKit.maxPerTurn, maxPicturesFromEntries: PictureKit.maxFromEntries,
                            maxPictureBytes: nil, answerTokens: answer, tableAnswerTokens: max(4_096, answer))
    }

    /// Claude's window for `model`: Anthropic's listed `max_input_tokens`, else 200,000.
    static func claudeWindow(model: String) -> Int {
        if let w = listedClaudeWindows()[model], w > 0 { return w }
        return 200_000
    }

    private static let windowsLock = NSLock()
    nonisolated(unsafe) private static var windowsCache: (data: Data, windows: [String: Int])?
    /// The cached model list (`ClaudeCatalog.modelsCacheKey`), decoded once per change.
    private static func listedClaudeWindows() -> [String: Int] {
        guard let d = UserDefaults.standard.data(forKey: ClaudeCatalog.modelsCacheKey) else { return [:] }
        return windowsLock.withLock {
            if let c = windowsCache, c.data == d { return c.windows }
            let models = (try? JSONDecoder().decode([AnthropicClient.Model].self, from: d)) ?? []
            var w: [String: Int] = [:]
            for m in models { if let t = m.maxInputTokens { w[m.id] = t } }
            windowsCache = (d, w)
            return w
        }
    }

    /// The answer budget for this turn (`options.num_predict` / Claude's `max_tokens`). A thought process counts
    /// against it too, so Thinking on adds 4,096 (local models only; Claude's extended thinking isn't sent).
    func answerCap(_ route: AnswerCap.Route, think: Bool) -> Int {
        (route == .table ? tableAnswerTokens : answerTokens) + (think && kind != .claude ? 4_096 : 0)
    }
}
