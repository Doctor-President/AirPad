import SwiftUI

// Librarian rebuild (T 12-21, the privacy audit list) — "a version where a user can quickly scroll through all their
// entries and with a tap, quickly toggle whether or not an entry is private … broken into clearly separate sections".
// One list of every entry: **Private** first, everything else below; one tap moves an entry between them. The tap sets
// the same Private mark the entry menu sets (`Node.isPrivate`): nothing new is stored, no model is involved. Opens from
// the hand's sheet ("Review what's private") and from Settings. Structure with today's styling; T art-directs the look
// (spacing on `RebuildSpacing`, testing builds).

/// One row's worth of an entry: what the list shows, computed once per change (a library of a few thousand entries
/// scrolls on these, never on `Node`).
struct PrivacyAuditRow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let date: Date
    var isPrivate: Bool
}

enum PrivacyAudit {
    /// The entries the list covers: the user's own (with Private ones, whatever Show private says), or the Sample
    /// Library's when it is all there is. Newest first.
    @MainActor static func rows(_ store: CorpusStore) -> [PrivacyAuditRow] {
        let own = store.userNodesIncludingPrivate
        return rows(from: (store.sampleLibraryPresent && !own.isEmpty) ? own : store.nodes)
    }
    static func rows(from nodes: [Node]) -> [PrivacyAuditRow] {
        nodes.map { PrivacyAuditRow(id: $0.id, title: $0.title.isEmpty ? ($0.untitledDisplayText ?? "") : $0.title, date: $0.createdAt, isPrivate: $0.isPrivate) }
            .sorted { $0.date > $1.date }
    }

    static let lowerSectionNote = "Not private. A cloud model such as Claude may read these when you ask it about your library."
    static let hiddenLine = "Hidden until you show private entries."
    static let emptyPrivateLine = "Nothing is marked Private yet."
}

struct PrivacyAuditView: View {
    @Environment(CorpusStore.self) private var store
    @Environment(\.appBodyFont) private var appFont
    @State private var rows: [PrivacyAuditRow] = []
    @State private var filter = ""
    @State private var showSpacing = false
    private var priv: PrivateEntries { PrivateEntries.shared }

    private var shown: [PrivacyAuditRow] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? rows : rows.filter { $0.title.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        let sp = RebuildSpacing.current
        let list = shown
        let privateRows = list.filter(\.isPrivate)
        let otherRows = list.filter { !$0.isPrivate }
        let privateTotal = rows.filter(\.isPrivate).count
        List {
            if !priv.available {
                Section {
                    Text(PrivateEntries.unavailableReason)
                        .font(appFont.font(size: 14, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                        .accessibilityIdentifier("privacyAudit.unavailable")
                }
                .listRowBackground(Color.clear)
            }
            Section {
                if !priv.revealed && privateTotal > 0 {
                    Button {
                        Task { await priv.reveal() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(privateTotal) \(privateTotal == 1 ? "entry" : "entries"). \(PrivacyAudit.hiddenLine)")
                                .font(appFont.font(size: 15, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink.opacity(0.8))
                            Text("Show private entries")
                                .font(appFont.font(size: 15, weight: .semibold, relativeTo: .subheadline)).foregroundStyle(Color(hexString: "1B59C2"))
                        }
                        .padding(.vertical, sp.auditRowVertical)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("privacyAudit.reveal")
                } else if privateRows.isEmpty {
                    Text(filter.isEmpty ? PrivacyAudit.emptyPrivateLine : "No private entry matches.")
                        .font(appFont.font(size: 14, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                        .padding(.vertical, sp.auditRowVertical)
                } else {
                    ForEach(privateRows) { r in row(r, sp: sp) }
                }
            } header: {
                sectionHeader("Private", count: privateTotal, sp: sp)
                    .accessibilityIdentifier("privacyAudit.section.private")
            } footer: {
                Text("Never sent to a cloud model, not even while Show private is on.")
                    .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
            }
            Section {
                ForEach(otherRows) { r in row(r, sp: sp) }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    sectionHeader("Everything else", count: rows.count - privateTotal, sp: sp)
                    Text(PrivacyAudit.lowerSectionNote)
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("privacyAudit.section.other")
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, sp.auditMinRowHeight)
        .listSectionSpacing(sp.auditSectionSpacing)
        .scrollContentBackground(.hidden)
        .background(AppearancePalette.bgBase.ignoresSafeArea())
        .searchable(text: $filter, prompt: "Find an entry")
        .navigationTitle("Review what's private")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if RebuildSpacing.tunable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSpacing = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Spacing (testing)")
                }
            }
        }
        .sheet(isPresented: $showSpacing) { RebuildSpacingSheet(group: .audit) }
        .onAppear { rows = PrivacyAudit.rows(store) }
        .onChange(of: priv.revealed) { _, _ in rows = PrivacyAudit.rows(store) }
        // The library loads after the screen can open (and sync adds or removes entries): follow it.
        .onChange(of: store.nodes.count) { _, _ in rows = PrivacyAudit.rows(store) }
        .onChange(of: store.sampleLibraryPresent) { _, _ in rows = PrivacyAudit.rows(store) }
        .accessibilityIdentifier("privacyAudit.list")
    }

    private func sectionHeader(_ title: String, count: Int, sp: RebuildSpacing) -> some View {
        HStack(spacing: 6) {
            Text(title).font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
            Text("\(count)").font(appFont.font(size: 13, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
        }
        .textCase(nil)
        .foregroundStyle(AppearancePalette.ink.opacity(0.8))
        .padding(.top, sp.auditHeaderTop)
    }

    private func row(_ r: PrivacyAuditRow, sp: RebuildSpacing) -> some View {
        Button { toggle(r) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title.isEmpty ? "Untitled" : r.title)
                        .font(appFont.font(size: 15, relativeTo: .subheadline)).foregroundStyle(AppearancePalette.ink)
                        .lineLimit(2)
                    Text(r.date, format: .dateTime.day().month(.abbreviated).year())
                        .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                }
                Spacer(minLength: 8)
                Image(systemName: r.isPrivate ? "lock.fill" : "lock.open")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppearancePalette.ink.opacity(r.isPrivate ? 0.85 : 0.35))
                    .frame(width: 28)
            }
            .padding(.vertical, sp.auditRowVertical)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!priv.available)
        .listRowBackground(AppearancePalette.ink.opacity(0.04))
        .accessibilityLabel("\(r.title.isEmpty ? "Untitled" : r.title), \(r.isPrivate ? "private" : "not private")")
        .accessibilityHint(r.isPrivate ? "Moves it to everything else" : "Marks it private")
        .accessibilityIdentifier("privacyAudit.row")
    }

    /// One tap: the same mark the entry menu sets. The row moves at once; the entry is saved (and synced) as any edit.
    private func toggle(_ r: PrivacyAuditRow) {
        guard priv.available, var node = store.nodes.first(where: { $0.id == r.id }) else { return }
        node.isPrivate.toggle()
        if let k = rows.firstIndex(where: { $0.id == r.id }) { rows[k].isPrivate = node.isPrivate }
        let updated = node
        Task { await store.updateNode(updated) }
    }
}

// MARK: - Spacing for the rebuild's new layouts (testing builds; T art-directs)

/// The spacing values of the layouts this rebuild adds (the audit list, the composer's two rows, the model list, the
/// empty-screen mark). Defaults are today's styling; in DEBUG / TestFlight builds a sheet varies them live and they
/// persist on this device only. App Store builds read the defaults (the gate is `AppearanceTuning.isOffered`).
struct RebuildSpacing: Codable, Equatable {
    var auditRowVertical: Double = 4
    var auditMinRowHeight: Double = 44
    var auditSectionSpacing: Double = 20
    var auditHeaderTop: Double = 6
    var composerRowGap: Double = 8
    var composerControlSpacing: Double = 10
    var composerSidePadding: Double = 12
    var markSize: Double = 44
    var markTopOffset: Double = 0

    static let key = "rebuildSpacing.v1"
    static var tunable: Bool { AppearanceTuning.isOffered }
    static var current: RebuildSpacing {
        guard tunable, let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode(RebuildSpacing.self, from: d) else { return RebuildSpacing() }
        return v
    }
    static func save(_ v: RebuildSpacing) {
        guard tunable, let d = try? JSONEncoder().encode(v) else { return }
        UserDefaults.standard.set(d, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static let changed = Notification.Name("RebuildSpacingChanged")
}

struct RebuildSpacingSheet: View {
    enum Group { case audit, composer, mark }
    let group: Group
    @State private var v = RebuildSpacing.current
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                switch group {
                case .audit:
                    slider("Row padding", \.auditRowVertical, 0...16)
                    slider("Row min height", \.auditMinRowHeight, 32...72)
                    slider("Section gap", \.auditSectionSpacing, 0...48)
                    slider("Header top", \.auditHeaderTop, 0...24)
                case .composer:
                    slider("Gap between rows", \.composerRowGap, 0...24)
                    slider("Control spacing", \.composerControlSpacing, 0...24)
                    slider("Side padding", \.composerSidePadding, 0...32)
                case .mark:
                    slider("Mark size", \.markSize, 20...120)
                    slider("Mark offset", \.markTopOffset, -120...120)
                }
                Section {
                    Button("Reset to defaults") { v = RebuildSpacing(); RebuildSpacing.save(v) }
                    Button("Copy values") {
                        if let d = try? JSONEncoder().encode(v) { UIPasteboard.general.string = String(decoding: d, as: UTF8.self) }
                    }
                }
            }
            .navigationTitle("Spacing (testing)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }

    private func slider(_ label: String, _ kp: WritableKeyPath<RebuildSpacing, Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(label); Spacer(); Text(String(format: "%.0f", v[keyPath: kp])).monospacedDigit() }
            Slider(value: Binding(get: { v[keyPath: kp] }, set: { v[keyPath: kp] = $0; RebuildSpacing.save(v) }), in: range, step: 1)
        }
    }
}
