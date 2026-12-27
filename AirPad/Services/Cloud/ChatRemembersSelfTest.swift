#if DEBUG
import Foundation

/// Chat remembers — the boundary's self-tests (synthetic entries only; run as part `boundary` of `-CloudKeysSelfTest`).
/// Part A: the Private check covers what a chat carries (F15) and every search's words and page address before they
/// go (F21), on every route.
@MainActor
enum ChatRemembersSelfTest {
    /// A stand-in search provider that records what reached it.
    final class Spy: ToolExecutor, @unchecked Sendable {
        var calls: [String] = []
        func run(_ call: CheckedOutbound) async -> ToolResult {
            calls.append((call.arguments["query"] as? String) ?? (call.arguments["url"] as? String) ?? "")
            return ToolResult(textForModel: "[1] A result", links: [ToolLink(title: "A result", url: "https://example.org/a", snippet: "s")])
        }
    }

    static func boundary(_ t: CloudKeysSelfTest.Rec) async {
        typealias T = CloudDraft.Turn
        let saved = (entries: CloudBoundary.privateEntries, pictures: CloudBoundary.privatePictures, files: CloudBoundary.privateFiles,
                     consent: CloudBoundary.hasConsent(.anthropic))
        defer {
            CloudBoundary.privateEntries = saved.entries; CloudBoundary.privatePictures = saved.pictures; CloudBoundary.privateFiles = saved.files
            if !saved.consent { CloudBoundary.withdrawConsent(.anthropic) }
        }
        CloudBoundary.recordConsent(.anthropic)
        let mark = CloudBoundary.PrivateMark(id: "7A1E0C55-AAAA-BBBB-CCCC-0123456789AB", title: "Lantern quay ledger",
                                             fileNames: ["lantern-quay.pdf"],
                                             text: "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk.")
        CloudBoundary.privateEntries = { [mark] }
        let privateText = "The ferry keeper counts eleven lamps along the quay before the fog bell rings at dusk."
        func draft(_ turns: [T], q: String = "What next?") -> CloudDraft {
            CloudDraft(model: "claude-sonnet-5-5", system: "s", messages: CloudDraft.alternating(turns + [T(role: "user", content: "Q: " + q, typed: [q])]),
                       maxTokens: 10, typedQuestion: q, readEntries: [])
        }
        func refused(_ d: CloudDraft) async -> Bool {
            do { _ = try await CloudBoundary.seal(d); return false } catch { return error is CloudBoundaryError }
        }

        // F15 — a packet carried in an earlier user message is material: scanned, even though the question in it was typed.
        let carried = T(role: "user", content: "ENTRIES READ IN FULL\n[1] Notes\n" + privateText + "\n\nQuestion: What does it say?", typed: ["What does it say?"])
        t.row("A · a carried packet holding Private text is refused (F15: before, a typed question's message went unread)",
              await refused(draft([carried, T(role: "assistant", content: "It says…")])))
        let carriedClean = T(role: "user", content: "ENTRIES READ IN FULL\n[1] Garden\nTomatoes want staking before Thursday's rain.\n\nQuestion: What does it say?",
                             typed: ["What does it say?"])
        t.row("A · control: the same carried packet with clean text passes", !(await refused(draft([carriedClean, T(role: "assistant", content: "Staking.")]))))
        t.row("A · the user's own earlier question naming a Private title still passes (their words)",
              !(await refused(draft([T(role: "user", content: "Is the lantern quay ledger up to date?", typed: ["Is the lantern quay ledger up to date?"]),
                                     T(role: "assistant", content: "I can't see that one.")]))))
        t.row("A · a Private title in an answer the user never typed is refused",
              await refused(draft([T(role: "user", content: "What's new?", typed: ["What's new?"]),
                                   T(role: "assistant", content: "Your Lantern quay ledger changed.")])))
        t.row("A · a Private title in a carried packet is refused even when the typed question is short",
              await refused(draft([T(role: "user", content: "[1] Lantern quay ledger · 3 Dec\n\nwhy", typed: ["why"])])))
        t.row("A · an untagged user message is material (the safe default)",
              await refused(draft([T(role: "user", content: privateText), T(role: "assistant", content: "ok")])))

        // Pictures and files a carried message holds are checked like this turn's.
        let px = ModelPicture(origin: .entry, nodeID: mark.id, label: "x", mediaType: "image/jpeg", data: Data([1]), width: 1, height: 1,
                              sourceHash: "aa", sentHash: "bb")
        var withPic = T(role: "user", content: "Q1", typed: ["Q1"]); withPic.pictures = [px]
        t.row("A · a carried picture from a Private entry is refused", await refused(draft([withPic, T(role: "assistant", content: "a picture")])))
        CloudBoundary.privatePictures = { CloudBoundary.PrivatePictures(sha: ["cafe"], looks: [], unreadable: 0) }
        let attached = ModelPicture(origin: .attached, nodeID: nil, label: "Attached picture", mediaType: "image/jpeg", data: Data([2]), width: 1, height: 1,
                                    sourceHash: "cafe", sentHash: "cafe2")
        var withAttached = T(role: "user", content: "Q1", typed: ["Q1"]); withAttached.pictures = [attached]
        t.row("A · a carried attached picture whose bytes are a Private entry's picture is refused",
              await refused(draft([withAttached, T(role: "assistant", content: "a picture")])))
        CloudBoundary.privateFiles = { ["f00d"] }
        let doc = ModelDocument(name: "x.pdf", kind: .pdf, data: Data([3]), text: "plain", pageCount: 1, sha256: "f00d")
        var withDoc = T(role: "user", content: "Q1", typed: ["Q1"]); withDoc.documents = [doc]
        t.row("A · a carried file that is a Private entry's file is refused", await refused(draft([withDoc, T(role: "assistant", content: "a file")])))
        let docText = ModelDocument(name: "y.pdf", kind: .pdf, data: Data([4]), text: privateText, pageCount: 1, sha256: "beef")
        var withDocText = T(role: "user", content: "Q1", typed: ["Q1"]); withDocText.documents = [docText]
        t.row("A · a carried file holding Private text is refused", await refused(draft([withDocText, T(role: "assistant", content: "a file")])))
        CloudBoundary.privatePictures = saved.pictures; CloudBoundary.privateFiles = saved.files

        // F21 — every search's words and page address, before they go.
        func outbound(_ name: String, _ args: [String: Any], own: [String]) async -> Bool {
            if case .success = await CloudBoundary.checkOutbound(name: name, arguments: args, ownWords: own) { return true } else { return false }
        }
        t.row("A · search: words with no mark go", await outbound(AgentTools.webSearch, ["query": "fog bell history"], own: []))
        t.row("A · search: a Private title the user never typed is not sent",
              !(await outbound(AgentTools.webSearch, ["query": "lantern quay ledger 2026"], own: ["What's new this week?"])))
        t.row("A · search: a Private title the user typed in this chat goes (their words)",
              await outbound(AgentTools.webSearch, ["query": "lantern quay ledger 2026"], own: ["Find me news about the Lantern quay ledger"]))
        t.row("A · search: six words from a Private entry are not sent",
              !(await outbound(AgentTools.webSearch, ["query": "keeper counts eleven lamps along the quay"], own: [])))
        t.row("A · page read: an address carrying a Private file name is not read",
              !(await outbound(AgentTools.fetchURL, ["url": "https://files.example.org/lantern-quay.pdf"], own: [])))
        t.row("A · page read: a plain address goes", await outbound(AgentTools.fetchURL, ["url": "https://example.org/fog-bells"], own: []))

        // The seam: an executor runs nothing the check kept back (every route goes through `execute(…, ownWords:)`).
        let spy = Spy()
        let kept = await spy.execute(name: AgentTools.webSearch, arguments: ["query": "lantern quay ledger"], ownWords: [])
        let sent = await spy.execute(name: AgentTools.webSearch, arguments: ["query": "fog bells"], ownWords: [])
        t.row("A · executor: a kept-back search never reaches the provider; a clean one does",
              kept.notSentPrivate && !sent.notSentPrivate && spy.calls == ["fog bells"], "provider saw \(spy.calls)")

        // Claude's own tool call (the loop on screen and the walk-away copy share `runClientTool`).
        let sealed = SealedCloudRequest(debugDraft: draft([], q: "What changed this week?"))
        var loop = ClaudeLoopState(sealed: sealed, runner: .ownKey, question: "What changed this week?")
        let spy2 = Spy()
        let r = await loop.runClientTool(name: AgentTools.webSearch, input: ["query": "lantern quay ledger changes"], executor: spy2, background: true)
        t.row("A · Claude's search worded from a Private title: not sent, listed under the answer with its words, Claude told",
              r.isError && spy2.calls.isEmpty && loop.activities.last?.label == ToolResult.notSentRowLabel
                && loop.activities.last?.detail == "lantern quay ledger changes" && r.text.contains("wasn't sent"),
              loop.activities.last?.label ?? "no row")
        let r2 = await loop.runClientTool(name: AgentTools.webSearch, input: ["query": "fog bell maintenance"], executor: spy2, background: true)
        t.row("A · control: Claude's clean search runs", !r2.isError && spy2.calls == ["fog bell maintenance"])
    }
}
#endif
