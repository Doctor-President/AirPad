import SwiftUI
import UIKit

// Cloud keys first cut — what the user sees of Claude: the consent sheet, the lines under a Claude answer (cost, "What
// it read"), and "Show the last request" (testing builds). Plain and functional: T rules the words.

/// Outcome 5 — before the first request to a provider ever: what will be sent, to whom, and that Private entries never
/// are. Agreed once per provider (`CloudBoundary.recordConsent`); `CloudBoundary.seal` refuses without it.
struct CloudConsentSheet: View {
    let modelName: String
    let onAgree: () -> Void
    let onCancel: () -> Void
    @Environment(\.appBodyFont) private var appFont

    static let title = "Send questions to Anthropic?"
    static let points: [String] = [
        "When Claude answers, AirPad sends Anthropic your question, the earlier turns of this chat, and the entries the Librarian reads to answer it: their titles, text, dates and pictures, and any picture you attach.",
        "Entries marked Private are never sent, not even while Show private is on.",
        "Chat titles, Map labels and summaries are still written by your own models.",
        "Anthropic runs the model and bills your API key. Each answer shows what it read and what it cost.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(Self.title).font(appFont.font(size: 20, weight: .semibold, relativeTo: .title3)).foregroundStyle(AppearancePalette.ink)
            ForEach(Self.points, id: \.self) { p in
                HStack(alignment: .top, spacing: 8) {
                    Text("•").foregroundStyle(AppearancePalette.ink.opacity(0.5))
                    Text(p).font(appFont.font(size: 15, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(action: onAgree) {
                Text("Use \(modelName)").font(appFont.font(size: 16, weight: .semibold, relativeTo: .body))
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .foregroundStyle(Color.white)
                    .background(Capsule().fill(Color(hexString: "1B59C2")))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud.consent.agree")
            Button(action: onCancel) {
                Text("Not now").font(appFont.font(size: 15, relativeTo: .body)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("cloud.consent.cancel")
        }
        .padding(24)
        .background(AppearancePalette.bgBase.ignoresSafeArea())
        .presentationDetents([.large])
    }
}

/// The lines under a Claude answer: what it cost (exact tokens, an estimate in dollars, the chat's and the day's
/// totals) and "What it read" (the entries whose words went to Anthropic for it). Nothing shows for other answers.
struct CloudAnswerFooter: View {
    let message: ChatSession.Message
    let session: ChatSession
    let context: TranscriptRowContext
    let isLast: Bool
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        if let info = CloudLedger.shared.answer(message.id) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.costLine(info, chat: CloudLedger.shared.chatTotal(session.messages), today: CloudSpend.today(),
                                   chatApprox: CloudLedger.shared.chatApprox(session.messages)))
                    .font(appFont.font(size: 12, relativeTo: .caption1))
                    .foregroundStyle(ChatTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cloud.cost")
                readList(info)
                searchList
                if info.droppedHistoryTurns > 0 {
                    Text("Left out \(info.droppedHistoryTurns) earlier message\(info.droppedHistoryTurns == 1 ? "" : "s") of this chat: they read an entry that is private.")
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(ChatTypography.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cloud.droppedHistory")
                }
                if isLast, FeatureFlags.cloudProviders, CloudLastRequest.available {
                    Button { CloudLastRequest.present() } label: {
                        Text("Show the last request").font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                            .foregroundStyle(Color(hexString: "1B59C2"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud.showLastRequest")
                }
            }
            .padding(.top, 1)
        }
    }

    /// "1,234 in · 210 out tokens · about $0.0091 · this chat $0.03 · today $0.11 (estimates, prices of 17 Dec 2026)".
    static func costLine(_ info: CloudAnswerInfo, chat: (dollars: Double, answers: Int, unpriced: Int), today: CloudSpend.Day,
                         chatApprox: Int = 0) -> String {
        let nf = NumberFormatter(); nf.numberStyle = .decimal
        func n(_ v: Int) -> String { nf.string(from: NSNumber(value: v)) ?? "\(v)" }
        let tokensIn = info.usage.inputTokens + info.usage.cacheReadTokens + info.usage.cacheWriteTokens
        // Chat remembers (Part B) — what came from the cache, from the reply's own figures (draft wording, T's). Walk fix c — not
        // "from this chat": on a chat's first message what is cached is the fixed opening (tools and instructions) that every
        // Claude chat shares. Review s67 3 — what the reply reports is shown as reported (no local minimum here).
        let cached = info.usage.cacheReadTokens > 0
        var s = cached
            ? "\(n(info.usage.cacheReadTokens)) cached · \(n(tokensIn - info.usage.cacheReadTokens)) new in · \(n(info.usage.outputTokens)) out tokens"
            : "\(n(tokensIn)) in · \(n(info.usage.outputTokens)) out tokens"
        // Fix-up 1 (A5) — Anthropic's searches are charged per search (1¢ each); the count shows and the fee is in "about".
        if let w = info.usage.webSearches, w > 0 { s += " · \(w) \(w == 1 ? "search" : "searches")" }
        if let e = info.estimateUSD {
            // Fix-up 2 (B) — priced as an older model: "≈", and which.
            s += info.estimateApprox == true ? " · about ≈\(ClaudePrices.dollars(e))" : " · about \(ClaudePrices.dollars(e))"
        } else {
            s += " · cost unknown (no price on file for \(info.model))"   // A4 — never $0.00 for an answer that cost money
        }
        func uncounted(_ k: Int) -> String { k > 0 ? " + \(k) not counted" : "" }
        func approx(_ k: Int) -> String { k > 0 ? "≈" : "" }
        s += " · this chat \(approx(chatApprox))\(ClaudePrices.dollars(chat.dollars))\(uncounted(chat.unpriced)) · today \(approx(today.approx))\(ClaudePrices.dollars(today.dollars))\(uncounted(today.unpriced))"
        s += " (estimates, prices of \(ClaudePrices.asOfDisplay)"
        if info.estimateApprox == true, let b = ClaudePrices.quote(for: info.model)?.basis {
            s += "; ≈: \(ClaudeCatalog.fallbackName(info.model)) priced as \(b)"
        }
        s += ")"
        return s
    }

    /// Part D (T 12-27, ruling 2) — every search this answer ran (the web and the library), and every one kept back, in
    /// its exact words, under the answer, without a tap. Read from the answer's own rows (`.activity` messages between its
    /// question and it). Draft layout: one line each, "<what happened>: “<words>”".
    static func searches(for answer: ChatSession.Message, in messages: [ChatSession.Message]) -> [ChatSession.ToolActivity] {
        guard let i = messages.firstIndex(where: { $0.id == answer.id }) else { return [] }
        var out: [ChatSession.ToolActivity] = []
        var j = i - 1
        while j >= 0, messages[j].role != .user {
            if messages[j].role == .activity, let a = messages[j].activity, a.detail?.isEmpty == false { out.insert(a, at: 0) }
            j -= 1
        }
        return out
    }

    @ViewBuilder private var searchList: some View {
        let rows = Self.searches(for: message, in: session.messages)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, a in
                    Text("\(a.label): \(ActivityRow.shownDetail(a))")
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(ChatTypography.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("cloud.searches")
        }
    }

    private static var stillsExpand: Bool {
        #if DEBUG
        return CloudStills.expandReads
        #else
        return false
        #endif
    }

    /// Walk fix d — nothing new read: a chat that holds entries answered from them (draft wording, T's).
    static func nothingReadLine(held: Int) -> String {
        held == 0 ? "What it read: no entries, only this chat."
            : held == 1 ? "What it read: nothing new · the entry this chat holds"
            : "What it read: nothing new · the \(held) entries this chat holds"
    }

    /// ★ s68 (T's check, steps 3–5; DRAFT wording, T's) — the label over what was read for this answer, with the entries the
    /// chat already held said apart (the "nothing new · the N entries this chat holds" pattern): "What it read (2 entries)",
    /// or "What it read: 2 new · the 6 entries this chat holds".
    static func whatItReadLabel(new: Int, held: Int) -> String {
        guard held > 0 else { return "What it read (\(new) \(new == 1 ? "entry" : "entries"))" }
        return "What it read: \(new) new · " + (held == 1 ? "the entry this chat holds" : "the \(held) entries this chat holds")
    }

    @ViewBuilder private func readList(_ info: CloudAnswerInfo) -> some View {
        let open = context.expandedCloudReads.contains(message.id) || Self.stillsExpand
        if info.readEntries.isEmpty {
            Text(Self.nothingReadLine(held: info.heldEntries ?? 0))
                .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(ChatTypography.secondaryText)
                .accessibilityIdentifier("cloud.whatItRead")
        } else {
            Button {
                if open { context.expandedCloudReads.remove(message.id) } else { context.expandedCloudReads.insert(message.id) }
            } label: {
                HStack(spacing: 4) {
                    Text(Self.whatItReadLabel(new: info.readEntries.count, held: info.heldEntries ?? 0))
                        .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(ChatTypography.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud.whatItRead")
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(info.readEntries, id: \.nodeID) { e in
                        Button { context.onOpenNode?(e.nodeID) } label: {
                            Text(e.title.isEmpty ? "Untitled entry" : e.title)
                                .font(appFont.font(size: 13, relativeTo: .footnote))
                                .foregroundStyle(Color(hexString: "1B59C2"))
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 8)
                .accessibilityIdentifier("cloud.whatItRead.list")
            }
        }
    }
}

/// Part K (K2) — under an answer: what the Private check left out of its request by itself (a first-pass pick's text, a
/// picture, a carried packet's entry, a tool's result). Quiet; a tap shows, on this device only, which entry and "Open the
/// entry". Draft wording, T's.
struct PrivateLeftOutLine: View {
    let message: ChatSession.Message
    let session: ChatSession
    let context: TranscriptRowContext
    @Environment(\.appBodyFont) private var appFont

    static func line(items: Int, entries: Int) -> String {
        "Left out \(items == 1 ? "1 item" : "\(items) items") from \(entries <= 1 ? "an entry" : "entries") marked Private"
    }
    static let openEntry = "Open the entry"
    static let unknownEntry = "An entry marked Private"

    /// What the line counts for one question: the check's items (`leftOut`), then ★ s68 (T's check, step 13) each Private
    /// entry the selection would have sent or listed but never gathered (`unsent`) that the check didn't already count.
    /// Nil: no line.
    static func shown(_ q: ChatReadingRecord.Question?) -> (items: Int, entries: [String], text: String)? {
        guard let q else { return nil }
        let checked = q.leftOut ?? []
        let quiet = (q.unsent ?? []).filter { !checked.contains($0) }
        let ids = checked + quiet
        guard !ids.isEmpty else { return nil }
        let entries = ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return (ids.count, entries, line(items: ids.count, entries: entries.count))
    }

    var body: some View {
        if message.role == .assistant, let shown = Self.shown(ChatReading.shared.question(answering: message.id, chat: session.id)) {
            let entries = shown.entries
            let open = context.expandedLeftOut.contains(message.id)
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if open { context.expandedLeftOut.remove(message.id) } else { context.expandedLeftOut.insert(message.id) }
                } label: {
                    HStack(spacing: 4) {
                        Text(shown.text)
                            .font(appFont.font(size: 12, relativeTo: .caption1))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(ChatTypography.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud.leftOutPrivate")
                if open {
                    ForEach(entries, id: \.self) { id in
                        HStack(spacing: 10) {
                            Text(id.isEmpty ? Self.unknownEntry : (CloudBoundary.entryTitle(id).map { $0.isEmpty ? "Untitled entry" : $0 } ?? Self.unknownEntry))
                                .font(appFont.font(size: 13, relativeTo: .footnote))
                                .foregroundStyle(ChatTypography.secondaryText)
                            if !id.isEmpty, context.onOpenNode != nil {
                                Button(Self.openEntry) { context.onOpenNode?(id) }
                                    .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                                    .foregroundStyle(Color(hexString: "1B59C2"))
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.leading, 8)
                }
            }
            .padding(.top, 1)
        }
    }
}

/// ★ Part K (K3) — the banner for a question the Private check stopped: what it matched, named on this screen only (the
/// entry's title and the matched words), and the two ways on — "Continue without it" (leave that out, ask again) and
/// "Open the entry" (where its Private mark can be changed). No Retry: the same request would stop again. Today's banner
/// styling (structure only); wordings are drafts, T's.
struct PrivateStopBanner: View {
    let stop: ChatSession.PrivateStop
    var busy = false
    let onContinue: () -> Void
    let onOpen: (() -> Void)?
    let onDismiss: () -> Void
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(hexString: "E8820A"))
            VStack(alignment: .leading, spacing: 6) {
                Text(stop.headline)
                    .font(appFont.font(size: 13, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let d = stop.detail {
                    Text(d)
                        .font(appFont.font(size: 12, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 16) {
                    if stop.canContinue {
                        Button(ChatSession.PrivateStop.continueLabel, action: onContinue)
                            .disabled(busy)
                            .accessibilityIdentifier("chat.privateStop.continue")
                    }
                    if let onOpen {
                        Button(ChatSession.PrivateStop.openLabel, action: onOpen)
                            .accessibilityIdentifier("chat.privateStop.open")
                    }
                }
                .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                .foregroundStyle(Color(hexString: "00BFFF"))
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(hexString: "E8820A").opacity(0.12))
        .accessibilityIdentifier("chat.privateStop")
    }
}

/// "Show the last request" (testing builds): the exact request that last left the device for Anthropic — the address,
/// the headers (the key redacted), the body byte for byte (each picture shown as its size), and the pictures: dimensions, bytes, tokens.
enum CloudLastRequest {
    @MainActor static var available: Bool { AnthropicClient.lastRequest != nil }

    @MainActor static func present() {
        guard let r = AnthropicClient.lastRequest else { return }
        let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        var top = root
        while let p = top?.presentedViewController { top = p }
        let host = UIHostingController(rootView: CloudLastRequestView(request: r, onDone: { [weak top] in top?.presentedViewController?.dismiss(animated: true) }))
        host.modalPresentationStyle = .pageSheet
        top?.present(host, animated: true)
    }

    /// The body, pretty-printed for reading (the exact bytes are what `copy` gives).
    static func pretty(_ body: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(body.utf8)),
              let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return body }
        return String(decoding: d, as: UTF8.self)
    }
}

struct CloudLastRequestView: View {
    let request: AnthropicClient.LastRequest
    let onDone: () -> Void
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("This is exactly what left this \(ModelRouter.deviceNoun) for Anthropic, \(request.at.formatted(date: .omitted, time: .standard)).")
                        .font(appFont.font(size: 14, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                    group("Address", "POST " + request.url)
                    group("Headers", request.headers.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
                    group("Pictures", request.pictures.isEmpty ? "None." : request.pictures.joined(separator: "\n"))
                    group("Entries it carried (\(request.readEntries.count))", request.readEntries.isEmpty ? "None" : request.readEntries.map { $0.title.isEmpty ? $0.nodeID : $0.title }.joined(separator: "\n"))
                    group(request.pictures.isEmpty ? "Body (\(request.sentBytes) bytes)"
                                                   : "Body (\(request.sentBytes) bytes sent; each picture shown as its size)",
                          CloudLastRequest.pretty(request.body))
                }
                .padding(20)
            }
            .background(AppearancePalette.bgBase.ignoresSafeArea())
            .navigationTitle("The last request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Copy") { UIPasteboard.general.string = request.body }.accessibilityIdentifier("cloud.lastRequest.copy")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone).keyboardShortcut(.cancelAction).accessibilityIdentifier("cloud.lastRequest.done")
                }
            }
        }
    }

    private func group(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(appFont.font(size: 11, weight: .semibold, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
            Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(AppearancePalette.ink.opacity(0.9))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(AppearancePalette.ink.opacity(0.05)))
        }
    }
}

#if DEBUG
/// Cloud keys first cut — DEBUG stills and route set-up (never in Release).
enum CloudStills {
    /// `-CloudStandinRoute YES`: Claude chosen, consent given, Sonnet picked (the stand-in answers). `-CloudNoConsent YES`
    /// leaves consent out (the picker's first-pick path).
    @MainActor static func applyLaunchRoute() {
        guard UserDefaults.standard.bool(forKey: "CloudStandinRoute") else { return }
        if UserDefaults.standard.bool(forKey: "CloudNoConsent") { CloudBoundary.withdrawConsent(.anthropic) } else { CloudBoundary.recordConsent(.anthropic) }
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        Task { await ClaudeCatalog.shared.refresh(); HostCatalog.shared.refreshRoute() }
    }
    @MainActor static func presentConsent() {
        let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        var top = root
        while let p = top?.presentedViewController { top = p }
        let host = UIHostingController(rootView: CloudConsentSheet(modelName: "Claude Sonnet 5.5", onAgree: {}, onCancel: {}))
        top?.present(host, animated: false)
    }
    /// `-CloudExpandReads YES`: "What it read" starts open (stills).
    static var expandReads: Bool { UserDefaults.standard.bool(forKey: "CloudExpandReads") }
}
#endif


// MARK: - Vision amend (c): the key, checked where it is typed

extension Notification.Name {
    /// Open Settings at Claude (testing) with the key field focused: the one tap from any key error.
    static let openClaudeSettings = Notification.Name("airpad.openClaudeSettings")
}

/// Under the key field: checking… → "Accepted · N models" → or Anthropic's refusal in plain words → or "couldn't check"
/// (which never says the key is wrong). Checked 0.8 s after the key or workspace stops changing, and on Check.
struct ClaudeKeyStatusLine: View {
    let key: String
    let workspace: String
    @State private var state: CheckState = .idle
    @State private var serial = 0
    @Environment(\.appBodyFont) private var appFont
    enum CheckState: Equatable { case idle, checking, result(AnthropicClient.KeyCheck) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            line
            Spacer(minLength: 8)
            if !trimmedKey.isEmpty {
                Button("Check") { serial += 1 }
                    .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(Color(hexString: "1B59C2"))
                    .buttonStyle(.plain)
                    .disabled(state == .checking)
                    .accessibilityIdentifier("settings.claude.check")
            }
        }
        .task(id: "\(trimmedKey)|\(workspace)|\(serial)") {
            guard !trimmedKey.isEmpty else { state = .idle; return }
            if serial == 0 || state != .checking { try? await Task.sleep(for: .milliseconds(800)) }
            guard !Task.isCancelled else { return }
            state = .checking
            let ws = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = await AnthropicClient.checkKey(trimmedKey, workspace: ws.isEmpty ? nil : ws)
            guard !Task.isCancelled else { return }
            state = .result(r)
            if case .accepted = r { await ClaudeCatalog.shared.refresh() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.claude.status")
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder private var line: some View {
        switch state {
        case .idle:
            EmptyView()
        case .checking:
            Label("Checking the key…", systemImage: "hourglass").foregroundStyle(AppearancePalette.ink.opacity(0.55))
                .font(appFont.font(size: 13, relativeTo: .footnote))
        case .result(.accepted(let n)):
            Label("Accepted · \(n) \(n == 1 ? "model" : "models")", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color(hexString: "2E9E4F")).font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
        case .result(.refused(let words)):
            Label(words, systemImage: "xmark.octagon.fill").foregroundStyle(Color(hexString: "C2381B"))
                .font(appFont.font(size: 13, relativeTo: .footnote)).fixedSize(horizontal: false, vertical: true)
        case .result(.couldNotCheck(let words)):
            Label(words, systemImage: "wifi.exclamationmark").foregroundStyle(AppearancePalette.ink.opacity(0.65))
                .font(appFont.font(size: 13, relativeTo: .footnote)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The one tap from a key error to the field that fixes it.
struct OpenClaudeSettingsButton: View {
    var onTap: () -> Void = {}
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        Button {
            onTap()
            NotificationCenter.default.post(name: .openClaudeSettings, object: nil)
        } label: {
            Label("Open Claude settings", systemImage: "key").font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                .foregroundStyle(Color(hexString: "1B59C2"))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cloud.openClaudeSettings")
    }
}

/// Fix-up 2 (B, T's addition to ruling 15: "with the option to enter the price yourself") — in Manage models › Claude, one
/// row per listed model the pricing page doesn't have yet: what it is priced as now (≈ the nearest older model, or no
/// price), and its real price entered by the user (in and out, dollars per million tokens), used without "≈" from then on
/// and clearable. A setting on this device; nothing goes into a library file. Today's styling; T art-directs the look.
struct ClaudeEnteredPriceRow: View {
    let modelID: String
    let name: String
    @State private var open = false
    @State private var input = ""
    @State private var output = ""
    @State private var version = 0   // bumps when a price is saved or cleared, so the row re-reads it
    @Environment(\.appBodyFont) private var appFont

    /// A listed model the pricing page doesn't have (priced ≈, entered by the user, or with no price at all).
    static func needsRow(_ id: String) -> Bool { ClaudePrices.quote(for: id)?.source != .page }

    private var status: String {
        _ = version
        guard let q = ClaudePrices.quote(for: modelID) else { return "No price on file: its cost shows as unknown" }
        switch q.source {
        case .entered: return String(format: "Your price: $%g in / $%g out per million tokens", q.price.input, q.price.output)
        case .nearestOlder: return String(format: "≈ $%g in / $%g out, priced as %@ until you enter its price", q.price.input, q.price.output, q.basis ?? "an older model")
        case .page: return String(format: "$%g in / $%g out per million tokens", q.price.input, q.price.output)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle(); if open { prefill() } } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(appFont.font(size: 14, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                        Text(status).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                            .accessibilityIdentifier("manage.claude.price.status.\(modelID)")
                    }
                    Spacer()
                    Text(open ? "Done" : "Enter its price").font(appFont.font(size: 12, weight: .medium, relativeTo: .caption1))
                        .foregroundStyle(AppearancePalette.ink.opacity(0.8))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manage.claude.price.\(modelID)")
            if open {
                HStack(spacing: 8) {
                    priceField("In", text: $input, id: "in")
                    priceField("Out", text: $output, id: "out")
                }
                Text("Dollars per million tokens, from Anthropic's pricing page.")
                    .font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
                HStack(spacing: 14) {
                    Button("Save") { save() }
                        .disabled(Self.number(input) == nil || Self.number(output) == nil)
                        .accessibilityIdentifier("manage.claude.price.save")
                    if ClaudePrices.entered(modelID) != nil {
                        Button("Clear my price", role: .destructive) {
                            ClaudePrices.setEntered(nil, for: modelID); input = ""; output = ""; version += 1
                        }
                        .accessibilityIdentifier("manage.claude.price.clear")
                    }
                }
                .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
            }
        }
        .padding(.vertical, 4)
    }

    private func priceField(_ label: String, text: Binding<String>, id: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
            Text("$").font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
            TextField("0", text: text).keyboardType(.decimalPad)
                .font(appFont.font(size: 14, relativeTo: .subheadline))
                .accessibilityIdentifier("manage.claude.price.field.\(id)")
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppearancePalette.ink.opacity(0.06)))
    }

    private func prefill() {
        if let p = ClaudePrices.entered(modelID) { input = String(format: "%g", p.input); output = String(format: "%g", p.output) }
    }
    private func save() {
        guard let i = Self.number(input), let o = Self.number(output) else { return }
        ClaudePrices.setEntered(.init(input: i, output: o), for: modelID)
        version += 1
        open = false
    }
    /// "2", "2.50", "2,50", "$3" → a positive number; anything else nil.
    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ".")
        guard let v = Double(t), v > 0, v < 10_000 else { return nil }
        return v
    }
}

// MARK: - Chat remembers (Part E): what the chat is holding, and ruling 10's notice

/// A quiet bar above the composer: ruling 10's one-time notice for each entry the chat read that has since been marked
/// Private or deleted (two choices), and "This chat is holding 3 entries and 1 file", which opens the list where any one can
/// be taken back. Structure and today's styling; the wording and the look are T's (drafts).
struct ChatHoldingBar: View {
    let session: ChatSession
    @Environment(CorpusStore.self) private var store
    @Environment(\.appBodyFont) private var appFont
    @State private var showList = false

    private var holding: ChatReading.Holding { Self.holding(session, store: store) }

    /// What the chat holds, minus entries now Private; on Claude (review s67 1) of the exchanges left out for an entry now
    /// Private only the entries read whole count (they go again as held material): the count is what the next request carries.
    static func holding(_ session: ChatSession, store: CorpusStore) -> ChatReading.Holding {
        let privateIDs = Set(store.nodes.lazy.filter(\.isPrivate).map(\.id))
        var leftOut = Set<String>()
        if case .anthropic = ModelRouter.active, !privateIDs.isEmpty {
            leftOut = Set(ChatSession.claudePrivateExchanges(session.messages.filter { $0.role != .activity },
                                                             record: ChatReading.shared.record(session.id), privateIDs: privateIDs,
                                                             ledger: CloudLedger.shared).map(\.uuidString))
        }
        var claude = false
        if case .anthropic = ModelRouter.active { claude = true }
        return ChatReading.shared.holding(session.id, keep: { id in
            store.nodes.first(where: { $0.id == id }).map { !$0.isPrivate } ?? false
        }, leftOut: { leftOut.contains($0) }, toolReadsCarriedOnly: claude,
           asidePrefix: claude ? ChatSession.claudeAsidePrefix : "q:")   // fix-up 3 (item 6) — set aside: one line each, not held
    }

    static func line(_ h: ChatReading.Holding) -> String {
        var parts: [String] = []
        if !h.entries.isEmpty { parts.append("\(h.entries.count) \(h.entries.count == 1 ? "entry" : "entries")") }
        if !h.files.isEmpty { parts.append("\(h.files.count) \(h.files.count == 1 ? "file" : "files")") }
        if !h.pictures.isEmpty { parts.append("\(h.pictures.count) \(h.pictures.count == 1 ? "picture" : "pictures")") }
        let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts.first ?? ""
        return "This chat is holding \(list)"
    }

    var body: some View {
        // ★ Fix-up 3 (item 2.1, notice) — the notices of entries a waiting question is held for are drawn by the card over the
        // composer (`PrivateNoticeCard`), not here as well.
        let held = Set(session.heldForNotice?.entries ?? [])
        let pending = ChatCopies.pending(session, store: store).filter { !held.contains($0.id) }
        let h = holding
        VStack(alignment: .leading, spacing: 8) {
            ForEach(pending, id: \.id) { p in
                PrivateNoticeBlock(session: session, p: p)
            }
            if !h.isEmpty {
                Button { showList = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "tray.full").font(.system(size: 11, weight: .semibold))
                        Text(Self.line(h)).font(appFont.font(size: 12, relativeTo: .caption1))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.holding")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, pending.isEmpty && h.isEmpty ? 0 : 6)
        .task(id: session.id) { ChatCopies.sweep(session, store: store) }
        .onReceive(NotificationCenter.default.publisher(for: ChatCopies.changed)) { _ in ChatCopies.sweep(session, store: store) }
        .sheet(isPresented: $showList) {
            ChatHoldingList(session: session).environment(store).presentationDetents([.medium, .large])
        }
    }
}

/// ★ Fix-up 3 (item 2.1) — one Private / deleted notice: what it costs, then the ways on (DRAFT wording and look, T's). Drawn
/// by the holding bar, and — while a question waits for the choice — by the card over the composer.
struct PrivateNoticeBlock: View {
    let session: ChatSession
    let p: (id: String, gone: ChatCopies.Gone)
    var waiting = false
    @Environment(CorpusStore.self) private var store
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // ★ Fix-up 3 (item 2.1; T's ruling 12-29 ~23:29) — a Private entry's notice says what Claude will stop
            // seeing, then the ways on: keep going, start a new chat, un-mark the entry (DRAFT wording and look, T's).
            let cost = p.gone == .private ? ChatCopies.leaveOut(session, entry: p.id) : (left: 0, total: 0)
            Text(cost.left > 0 ? ChatCopies.privateNoticeText(left: cost.left, total: cost.total) : ChatCopies.noticeText(p.gone))
                .font(appFont.font(size: 13, relativeTo: .footnote))
                .foregroundStyle(AppearancePalette.ink.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            if waiting {
                Text(ChatCopies.waitingLine)
                    .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.8))
                    .accessibilityIdentifier("chat.notice.waiting")
            }
            // Three choices may not fit one line at large text: they wrap.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { noticeButtons(p, cost: cost) }
                VStack(alignment: .leading, spacing: 8) { noticeButtons(p, cost: cost) }
            }
            .font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
            .foregroundStyle(Color(hexString: "1B59C2"))
            .buttonStyle(.plain)
        }
        .accessibilityIdentifier("chat.notice")
    }

    /// ★ Fix-up 3 (item 2.1) — the notice's choices. A Private entry the chat's Claude history leaves out: Keep going (the
    /// strict rule, as the notice said), Start a new chat (this chat keeps its notice), Un-mark the entry (behind Face ID or
    /// the passcode, as the entry's own menu is). A deleted entry, or a Private one that leaves nothing out: the two of
    /// ruling 10. "Remove those answers" is no longer offered for a Private entry (notes: a question for T).
    @ViewBuilder private func noticeButtons(_ p: (id: String, gone: ChatCopies.Gone), cost: (left: Int, total: Int)) -> some View {
        if cost.left > 0 {
            Button(ChatCopies.keepGoingLabel) {
                ChatCopies.choose(session, entry: p.id, remove: false)
                session.answerPrivateNotice(.keepGoing)
            }
            .accessibilityIdentifier("chat.notice.keep")
            Button(ChatCopies.newChatLabel) { session.startNew() }   // a waiting question isn't sent: it goes back to the field
                .accessibilityIdentifier("chat.notice.newChat")
                .disabled(session.isStreaming || session.isResuming)
            Button(ChatCopies.unmarkLabel) { Task { await unmark(p.id) } }
                .accessibilityIdentifier("chat.notice.unmark")
        } else {
            Button(ChatCopies.keepLabel) {
                ChatCopies.choose(session, entry: p.id, remove: false)
                session.answerPrivateNotice(.keepGoing)
            }
            .accessibilityIdentifier("chat.notice.keep")
            Button(ChatCopies.removeLabel) { ChatCopies.choose(session, entry: p.id, remove: true) }
                .accessibilityIdentifier("chat.notice.remove")
                .disabled(session.questionWaitsForNotice)
        }
    }
    /// Un-mark from the notice: the same unlock "Show private" asks for, then the entry menu's own call.
    private func unmark(_ id: String) async {
        guard await PrivateEntries.shared.reveal(), var node = store.nodes.first(where: { $0.id == id }), node.isPrivate else { return }
        node.isPrivate = false
        await store.updateNode(node)
        ChatCopies.sweep(session, store: store)   // the notice clears; the chat's messages go to Claude again (the entry's copy stays cut)
        session.answerPrivateNotice(.unmarked)
    }

}

/// ★ Fix-up 3 (item 2.1, notice) — a question held for the Private choice (`ChatSession.heldForNotice`): the notice, "Your
/// question will go once you choose." and the three choices, drawn in the chat's own column directly over the composer
/// (the slot the Private stop uses), whenever a question is held — so the wait can't be invisible. Nothing else holds the
/// question: leaving the chat gives it back to the field.
struct PrivateNoticeCard: View {
    let session: ChatSession
    @Environment(CorpusStore.self) private var store

    var body: some View {
        if let held = session.heldForNotice {
            let shown = ChatCopies.pending(session, store: store).filter { held.entries.contains($0.id) }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(shown, id: \.id) { p in PrivateNoticeBlock(session: session, p: p, waiting: true) }
                if shown.isEmpty {   // the entry is no longer Private / pending (another device): the question can go
                    Button(ChatCopies.keepGoingLabel) { session.answerPrivateNotice(.keepGoing) }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hexString: "1B59C2")).buttonStyle(.plain)
                        .accessibilityIdentifier("chat.notice.keep")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(hexString: "1B59C2").opacity(0.08))
            .accessibilityIdentifier("chat.noticeCard")
        }
    }
}

/// The list behind the holding line: each entry, file and picture the chat holds, with "Take out" (draft). Taken out = out of
/// every later request; the questions and answers stay.
struct ChatHoldingList: View {
    let session: ChatSession
    @Environment(CorpusStore.self) private var store
    @Environment(\.appBodyFont) private var appFont
    @Environment(\.dismiss) private var dismiss

    /// "The next question re-reads the rest · about 2¢" (Claude, while the chat's cache is warm: a take-back rewrites it once).
    private var rereadLine: String? {
        guard case .anthropic(let model) = ModelRouter.active, let p = ClaudePrices.price(for: model),
              let at = ChatSession.claudeCacheAt[session.id], Date().timeIntervalSince(at) < 300,
              let carry = session.lastCarry else { return nil }
        let tokens = Double(carry.turns.reduce(0) { $0 + $1.content.count }) / CostEstimate.charsPerToken
        let usd = tokens * p.input * ClaudePrices.cacheWriteFactor / 1_000_000
        return Self.rereadWords(usd: usd)
    }
    /// s68 (T's check, step 9 item 4; DRAFT wording, T's) — the figure is the re-read of what the chat holds (its carried
    /// tokens at the cache-write price), not the whole next question (it read "$0.0082" and the answer cost "$0.02"): the
    /// words say so.
    static func rereadWords(usd: Double) -> String { "Re-reading the rest adds about \(ClaudePrices.dollars(usd)) to the next question" }

    var body: some View {
        let h = ChatHoldingBar.holding(session, store: store)
        NavigationStack {
            List {
                if !h.entries.isEmpty {
                    Section("Entries") {
                        ForEach(h.entries, id: \.self) { id in
                            row(store.nodes.first { $0.id == id }?.title.nilIfEmpty ?? "Untitled entry", key: "entry:" + id)
                        }
                    }
                }
                if !h.files.isEmpty {
                    Section("Files") { ForEach(h.files, id: \.sha) { f in row(f.name, key: "file:" + f.sha) } }
                }
                if !h.pictures.isEmpty {
                    Section("Pictures") { ForEach(h.pictures, id: \.sent) { p in row(p.label, key: "pic:" + p.sent) } }
                }
                if let rereadLine {
                    Text(rereadLine).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(ChatTypography.secondaryText)
                }
            }
            .navigationTitle("What this chat holds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ title: String, key: String) -> some View {
        HStack {
            Text(title).font(appFont.font(size: 15, relativeTo: .body)).lineLimit(2)
            Spacer()
            Button("Take out") {
                ChatReading.shared.drop(chat: session.id, key: key)
                ChatCopies.sweep(session, store: store)
            }
            .font(appFont.font(size: 14, weight: .semibold, relativeTo: .subheadline))
            .foregroundStyle(Color(hexString: "1B59C2"))
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.holding.takeOut")
        }
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
