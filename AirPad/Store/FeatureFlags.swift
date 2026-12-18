import Foundation

/// SB126 Stage 2 — central registry for runtime feature flags.
///
/// Flags are UserDefaults-backed Bools without UI. Flip via debugger
/// (`UserDefaults.standard.set(true, forKey: "ff.useCorpusAwareTagging")`)
/// or by editing the default below during validation. Adding a new flag
/// here keeps the magic-string surface in one file.
enum FeatureFlags {
    private static let useCorpusAwareTaggingKey = "ff.useCorpusAwareTagging"
    private static let substrateOnCaptureKey = "ff.substrateOnCapture"
    private static let substrateLayoutKey = "ff.substrateLayout"
    private static let substrateRelaxationKey = "ff.substrateRelaxation"
    private static let strandSnapKey = "ff.strandSnap"

    /// SB126 Stage 2 — when true, `processNodeWithAI` runs the corpus-aware
    /// path (deterministic neighborhood prefilter + corpus-context FM call).
    /// When false, the legacy `AIService.processNode` path runs unchanged.
    /// Default off; flipped on for instrumented validation only.
    static var useCorpusAwareTagging: Bool {
        get { UserDefaults.standard.bool(forKey: useCorpusAwareTaggingKey) }
        set { UserDefaults.standard.set(newValue, forKey: useCorpusAwareTaggingKey) }
    }

    /// SB139 Stage 1 — when true, new-node capture runs the substrate FM call
    /// + `NLContextualEmbedding` after the existing tag pipeline. When false,
    /// substrate only fills in via the manual backfill control.
    /// Defaults TRUE so the substrate accumulates on every fresh capture once
    /// Stage 1 ships; flip false to isolate the tag pipeline for debugging.
    static var substrateOnCapture: Bool {
        get {
            if UserDefaults.standard.object(forKey: substrateOnCaptureKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: substrateOnCaptureKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: substrateOnCaptureKey) }
    }

    /// SB139 Stage 4 — when true, substrate-derived UMAP layout is computed
    /// in parallel with the existing tag-driven layout and made available
    /// through the dev inspect view. Canvas continues to read tag-driven
    /// positions until the Stage 4c1 flag flip. Default off until 4a lands
    /// the projection pipeline and 4b lands clustering.
    static var substrateLayout: Bool {
        get { UserDefaults.standard.bool(forKey: substrateLayoutKey) }
        set { UserDefaults.standard.set(newValue, forKey: substrateLayoutKey) }
    }

    /// SB139 Stage 4c1.3 — when true, the substrate canvas reads the relaxed
    /// display positions (truth coords resolved against pairwise overlap via
    /// tether-spring + repulsion). When false, the canvas reads truth coords
    /// directly — the overlapping baseline 4c1.0–4c1.2 shipped against.
    /// Defaults TRUE so substrate-layout users see the de-overlapped canvas
    /// without flipping anything; toggle off from the inspect view to backout.
    static var substrateRelaxation: Bool {
        get {
            if UserDefaults.standard.object(forKey: substrateRelaxationKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: substrateRelaxationKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: substrateRelaxationKey) }
    }

    /// Strands — when true, engaged-state entry snaps the focal's top
    /// substrate neighbors onto a concentric ring around it (and snaps them
    /// back on disengage). Defaults TRUE post-4c2 validation so strands ride
    /// along with the substrate canvas without a manual toggle (a reinstall
    /// during 4c2 debugging dropped the previously-flipped UserDefault and
    /// silently disabled strands — the default change closes that hole).
    /// Toggle from the inspect view to backout.
    static var strandSnap: Bool {
        get {
            if UserDefaults.standard.object(forKey: strandSnapKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: strandSnapKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: strandSnapKey) }
    }

    /// Brief AJ5 — cloud (frontier) AI providers: Anthropic / OpenAI / DeepSeek.
    /// FALSE in App Store builds (their key fields are hidden and no path can select or
    /// resolve them — saved Keychain entries are left untouched, not deleted).
    /// Cloud keys first cut (P3, 2026-12-18) — TRUE in DEBUG and in TESTFLIGHT builds (the `AIRPAD_TF_FLAG` condition
    /// `scripts/testflight_upload.sh` sets; App Store archives don't): Claude with the user's own key. OpenAI / DeepSeek
    /// stay DEBUG-only fields with no route. A COMPILE-TIME constant, not a UserDefault, so an App Store build can never
    /// be flipped on at runtime.
    static var cloudProviders: Bool {
        #if DEBUG
        return true
        #elseif TESTFLIGHT
        // Fresh-eyes review — a TESTFLIGHT-flagged build submitted to the App Store as is must not offer Claude: an App
        // Store install has a production receipt ("receipt"); TestFlight's is "sandboxReceipt"; a local build has none.
        return isNotAppStoreInstall
        #else
        return false
        #endif
    }

    #if TESTFLIGHT
    private static let isNotAppStoreInstall: Bool = {
        guard let url = Bundle.main.appStoreReceiptURL else { return true }
        return url.lastPathComponent == "sandboxReceipt" || !FileManager.default.fileExists(atPath: url.path)
    }()
    #endif
}
