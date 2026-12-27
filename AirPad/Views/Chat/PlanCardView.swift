import SwiftUI
import UIKit

// Librarian rebuild step 4 — the plan card (design 1.5 (4)) and the hand's sheet (T 12-21, open points 2 and 3).
// Structure with today's styling; T rules the words and art-directs the look.

/// The card in the answer's place before a turn is sent: what it reads, what it will cost, Send / See the list / Cancel
/// (Claude), or Send / Read them all (about N min) / Cancel (a local model whose dated question didn't fit).
struct PlanCardView: View {
    let card: PlanCard
    let session: ChatSession
    @State private var listOpen = false
    @Environment(\.appBodyFont) private var appFont
    private let klein = Color(hexString: "1B59C2")

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.headline)
                .font(appFont.font(size: 16, weight: .semibold, relativeTo: .body))
                .foregroundStyle(AppearancePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan.headline")
            if let scope = card.scope {
                Text(scope).font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(ChatTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let why = card.why {
                Text(why).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(ChatTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.why")
            }
            if card.cloud {
                Text("Nothing has been sent yet. The exact cost shows under the answer.")
                    .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(ChatTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let m = card.readAllMinutes {
                Text("Send uses the one-line summaries. Reading them all takes about \(m) min; keep AirPad open while it reads.")
                    .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(ChatTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if listOpen { list }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppearancePalette.ink.opacity(0.05)))
        .padding(.trailing, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.card")
    }

    @ViewBuilder private var buttons: some View {
        Button { session.answerPlan(.send) } label: {
            Text(card.sendLabel ?? "Send").font(appFont.font(size: 15, weight: .semibold, relativeTo: .body))
                .padding(.horizontal, 18).padding(.vertical, 8)
                .foregroundStyle(Color.white).background(Capsule().fill(klein))
        }
        .buttonStyle(.plain).accessibilityIdentifier("plan.send")
        if let m = card.readAllMinutes {
            Button { session.answerPlan(.readAll) } label: {
                Text("Read them all (about \(m) min)").font(appFont.font(size: 15, relativeTo: .body)).foregroundStyle(klein)
            }
            .buttonStyle(.plain).accessibilityIdentifier("plan.readAll")
        }
        if card.offersWithout {
            Button { session.answerPlan(.withoutLibrary) } label: {
                Text(card.withoutLabelText ?? PlanCard.withoutLabel).font(appFont.font(size: 15, relativeTo: .body)).foregroundStyle(klein)
            }
            .buttonStyle(.plain).accessibilityIdentifier("plan.without")
        }
        if !card.entries.isEmpty || card.pictures > 0 {
            Button { listOpen.toggle() } label: {
                Text(listOpen ? "Hide the list" : "See the list").font(appFont.font(size: 15, relativeTo: .body)).foregroundStyle(klein)
            }
            .buttonStyle(.plain).accessibilityIdentifier("plan.list")
        }
        Button { session.answerPlan(.cancel) } label: {
            Text(card.cancelLabel ?? "Cancel").font(appFont.font(size: 15, relativeTo: .body)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
        }
        .buttonStyle(.plain).accessibilityIdentifier("plan.cancel")
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(card.entries, id: \.nodeID) { e in
                Text(e.title.isEmpty ? "Untitled entry" : e.title)
                    .font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.85))
            }
            if card.pictures > 0 {
                Text("\(card.pictures) \(card.pictures == 1 ? "picture" : "pictures")")
                    .font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(ChatTypography.secondaryText)
            }
        }
        .padding(.leading, 8)
        .accessibilityIdentifier("plan.listItems")
    }
}

/// The hand's sheet, first version (T 12-21, open point 3): the one setting, the cost line, today's spend, "Show the last
/// request", and the way into the audit list. No per-entry allow-list, no review step. Reached from Settings › Models ›
/// Claude (testing) now; the composer's hand (step 6) opens it too.
struct ClaudeHandView: View {
    /// Review fix 16 — the runner Settings shows: while Anthropic's search isn't offered, always the user's own key.
    static func shownRunner(saved: String, offered: Bool = ClaudeSearch.anthropicOffered) -> String {
        guard offered else { return ClaudeSearch.Runner.ownKey.rawValue }
        return saved.isEmpty ? ClaudeSearch.chosen.rawValue : saved
    }
    @State private var mode = ClaudeHand.mode
    @State private var cents = Int((ClaudeHand.costLine * 100).rounded())
    /// F25 — bumped at midnight (the system's significant-time-change), so the spend rows are read again.
    @State private var midnightTick = 0
    @State private var minuteTick = 0
    /// Fix-up 1 (B3, T 12-22: "I agree with that placement") — who runs Claude's searches, the same setting as
    /// Settings › Web search › "Claude's searches".
    @AppStorage(ClaudeSearch.runnerKey) private var searchRunner: String = ""
    @Environment(\.appBodyFont) private var appFont

    static let modeLabels: [ClaudeHand.Mode: String] = [.always: "Always show me the card", .aboveLine: "Only above my cost line"]

    var body: some View {
        Form {
            Section {
                ForEach([ClaudeHand.Mode.aboveLine, .always], id: \.self) { m in
                    Button {
                        mode = m; ClaudeHand.mode = m
                    } label: {
                        HStack {
                            Text(Self.modeLabels[m] ?? "").foregroundStyle(AppearancePalette.ink)
                            Spacer()
                            if mode == m { Image(systemName: "checkmark").foregroundStyle(Color(hexString: "1B59C2")) }
                        }
                    }
                    .accessibilityIdentifier("hand.mode.\(m.rawValue)")
                    .accessibilityAddTraits(mode == m ? .isSelected : [])
                }
            } header: {
                Text("Before a question goes to Claude")
            } footer: {
                Text("The card shows what the question will read and about what it will cost, with Send and Cancel. Nothing is sent before you press Send.")
            }
            Section {
                Stepper(value: Binding(get: { cents }, set: { cents = $0; ClaudeHand.costLine = Double($0) / 100 }), in: 1...200,
                        step: cents < 10 ? 1 : 5) {
                    Text("\(CostEstimate.money(Double(cents) / 100)) a question")
                }
                .accessibilityIdentifier("hand.costLine")
            } header: {
                Text("Cost line")
            } footer: {
                Text("With \"Only above my cost line\", the card shows when a question would cost more than this.")
            }
            if WebSearchBackend.isEnabled {
                // Review fix 16 — while Anthropic's search isn't offered, a runner saved by an earlier build ("anthropic") is
                // read as the user's own key (as `ClaudeSearch.chosen` does): no caption for a search that can't run.
                let shown = Self.shownRunner(saved: searchRunner)
                Section {
                    if ClaudeSearch.anthropicOffered {
                        Picker("Claude's searches", selection: Binding(get: { shown }, set: { searchRunner = $0 })) {
                            ForEach(ClaudeSearch.Runner.allCases, id: \.rawValue) { Text($0.settingsLabel).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("hand.searchRunner")
                    }
                } header: {
                    Text("Claude's searches")
                } footer: {
                    Text(shown == ClaudeSearch.Runner.ownKey.rawValue
                         ? (WebSearchBackend.hasKey ? "AirPad runs Claude's searches with your search key: no search fee from Anthropic."
                                                    : (ClaudeSearch.anthropicOffered ? "No search key saved, so Claude can't search. Add one in Settings › Web search, or choose Anthropic's search."
                                                                                       : "No search key saved, so Claude can't search the web. Add one in Settings › Web search."))
                         : "Anthropic runs Claude's searches: about 1¢ a search, added to the cost.")
                }
            }
            // Fix-up 2 (A6, T 12-24: no way back to yesterday's spend) — Today, Yesterday and the last 7 days, from the 60
            // days of totals the app already keeps. F25: re-read each minute and at midnight, so a sheet left open across
            // midnight starts a new Today.
            // Part I (4, T's check 12-27 step 4) — a plain Section like every other block (a TimelineView around it laid its rows
            // out at three different insets); the minute and midnight ticks re-read the totals.
            Section {
                let _ = (minuteTick, midnightTick)
                spendRow("Today", CloudSpend.today(), empty: "Nothing yet today.", id: "hand.today")
                spendRow("Yesterday", CloudSpend.day(offset: 1), empty: "Nothing.", id: "hand.yesterday")
                spendRow("Last 7 days", CloudSpend.lastDays(7), empty: "Nothing.", id: "hand.last7")
            } header: { Text("Spend") } footer: {
                Text("This device's spend. Estimates, at the prices of \(ClaudePrices.asOfDisplay).")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in midnightTick += 1 }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in minuteTick += 1 }
            Section {
                if CloudLastRequest.available {
                    Button("Show the last request") { CloudLastRequest.present() }
                        .accessibilityIdentifier("hand.lastRequest")
                }
                NavigationLink {
                    PrivacyAuditView()
                } label: {
                    Text("Review what's private")
                }
                .accessibilityIdentifier("hand.privateReview")
            } footer: {
                Text("Entries marked Private are never sent to Claude.")
            }
        }
        .font(appFont.font(size: 15, relativeTo: .body))
        .scrollContentBackground(.hidden)
        .background(AppearancePalette.bgBase.ignoresSafeArea())
        .navigationTitle("Claude: cost and the card")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { mode = ClaudeHand.mode; cents = Int((ClaudeHand.costLine * 100).rounded()) }
    }

    private func spendRow(_ title: String, _ d: CloudSpend.Day, empty: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
            Text(d.answers == 0 ? empty : CloudSpend.line(d)).foregroundStyle(AppearancePalette.ink)
                .accessibilityIdentifier(id)
        }
    }
}
