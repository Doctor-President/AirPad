#if DEBUG
import Foundation

/// Fix-up 3 (item 2.1) — `-PrivateNoticeProbe` (with `-SampleSeedDemo -EmbedCPUOnly -OpenLibrarian -OpenSeededChat YES`, the
/// Claude stand-in and `-PrivateStubAuth success`): T's A6 on the Simulator, on the chat ON SCREEN (`AppRouter.shared.chat`,
/// the Librarian's), so the real bar renders. A Claude question whose answer reads entries by tool, then one of them is
/// marked Private through `CorpusStore.updateNode` (the entry menu's own call, which posts `ChatCopies.changed`), then a
/// second question. At each step it logs what the bar reads (the notice states, `ChatCopies.pending`, the holding count)
/// and a `[PrivateNoticeProbe] STEP <name>` line the script screenshots on. Sample Library only.
extension CorpusStore {
    func runPrivateNoticeProbe() async {
        func log(_ s: String) { NSLog("[PrivateNoticeProbe] %@", s) }
        for _ in 0..<120 where AppRouter.shared == nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard let router = AppRouter.shared else { log("FAIL no router"); return }
        await rebuildBlockIndexNow()
        await backfillCatalog()
        let d = UserDefaults.standard
        d.set("send", forKey: "PlanCardAuto")
        CloudBoundary.recordConsent(.anthropic)
        ClaudeCatalog.pickedModel = "claude-sonnet-5-5"
        ModelRouter.chosenRoute = .claude
        let lib = router.librarian, chat = router.chat
        lib.corpusAware = true
        try? await Task.sleep(for: .seconds(3))
        func state(_ tag: String) {
            let r = ChatReading.shared.record(chat.id)
            let pend = ChatCopies.pending(chat.id, store: self)
            let h = ChatHoldingBar.holding(chat, store: self)
            log("STATE \(tag) · notices \(r?.notices ?? [:]) · pending \(pend.map { "\($0.id.prefix(8)):\($0.gone)" }) · holding \(h.entries.count) · messages \(chat.messages.count)")
        }
        func ask(_ q: String) async {
            let before = chat.messages.count
            chat.startTurn { await lib.groundedSend(query: q, store: self, chat: chat) }
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 90 {
                try? await Task.sleep(for: .milliseconds(250))
                if chat.messages.count > before + 1, chat.messages.last?.role == .assistant, !chat.isStreaming { break }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        await ask(d.string(forKey: "PrivateNoticeProbeQ1") ?? "Check my library for horror films. What do my entries say about them?")
        state("after Q1")
        log("STEP answered")
        try? await Task.sleep(for: .seconds(6))
        let r = ChatReading.shared.record(chat.id)
        let readIDs = (r?.questions ?? []).flatMap { ($0.toolReads ?? []) + $0.reads }.filter(\.whole).map(\.id)
        guard let target = readIDs.first, var node = nodes.first(where: { $0.id == target }) else { log("FAIL the answer read nothing whole"); return }
        log("marking Private: \(target.prefix(8)) (one of \(Set(readIDs).count) read whole)")
        // `-PrivateNoticeProbeReopen YES`: T's path — away from the chat (another chat in the Librarian) while marking, then the
        // chat reopened from the list (`ChatSession.load`, as RECENT does).
        let reopen = d.bool(forKey: "PrivateNoticeProbeReopen")
        let chatID = chat.id
        if reopen { chat.flush(); try? await Task.sleep(for: .seconds(1)); chat.startNew(); try? await Task.sleep(for: .seconds(2)) }
        node.isPrivate = true
        await updateNode(node)
        try? await Task.sleep(for: .seconds(3))
        if reopen, let saved = router.chatStore.chats.first(where: { $0.id == chatID }) {
            log("reopening the chat (sweep while away: \(ChatReading.shared.record(chatID)?.notices ?? [:]))")
            chat.load(saved)
            try? await Task.sleep(for: .seconds(3))
        }
        state("marked Private")
        log("STEP marked")
        try? await Task.sleep(for: .seconds(6))
        await ask(d.string(forKey: "PrivateNoticeProbeQ2") ?? "Which of the others would you watch first?")
        state("after Q2")
        log("STEP asked")
        try? await Task.sleep(for: .seconds(6))
        if let n = nodes.first(where: { $0.id == target }) { var u = n; u.isPrivate = false; await updateNode(u) }
        try? await Task.sleep(for: .seconds(3))
        state("un-marked")
        log("STEP unmarked")
        try? await Task.sleep(for: .seconds(6))
        if let n = nodes.first(where: { $0.id == target }) { var u = n; u.isPrivate = true; await updateNode(u) }
        try? await Task.sleep(for: .seconds(3))
        state("re-marked")
        log("STEP remarked")
        try? await Task.sleep(for: .seconds(6))
        log("DONE")
    }
}
#endif

#if DEBUG
/// Fix-up 3 (S7, S8) — `-ServerChatProof` (with `-DebugEndpointURL http://127.0.0.1:11500 -DebugEndpointModel qwen3.5:9b`,
/// `-SampleSeedDemo -EmbedCPUOnly -OpenMap -OpenLibrarian -OpenSeededChat YES`; `-DebugServerWindow <n>` for S8): on the chat
/// on screen, CC's own Ollama answering. S7: a question that reads an entry, then two follow-ups that lean on it (they read
/// nothing new; their answers use the entry). S8 (`-ServerChatProofS8 YES`): more entries until the room fills and the
/// set-aside line shows, then a question about a set-aside entry (read again). `STEP` lines for the script's stills.
extension CorpusStore {
    func runServerChatProof() async {
        func log(_ s: String) { NSLog("[ServerChatProof] %@", s) }
        func step(_ s: String) async { log("STEP " + s); try? await Task.sleep(for: .seconds(6)) }   // the script's still, then on
        for _ in 0..<120 where AppRouter.shared == nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard let router = AppRouter.shared else { log("FAIL no router"); return }
        await rebuildBlockIndexNow()
        ModelRouter.chosenRoute = .endpoint
        await HostCatalog.shared.refresh()
        let lib = router.librarian, chat = router.chat
        lib.corpusAware = true
        await lib.refreshActiveModel()
        log("route \(lib.activeModelLabel) · window \(ModelRouter.contextWindowTokens)")
        try? await Task.sleep(for: .seconds(2))
        let sample = sampleNodeIDs
        func ask(_ q: String) async {
            let before = chat.messages.count
            chat.startTurn { await lib.groundedSend(query: q, store: self, chat: chat) }
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 300 {
                try? await Task.sleep(for: .milliseconds(500))
                if chat.messages.count > before + 1, chat.messages.last?.role == .assistant, !chat.isStreaming, !chat.isTurnBusy { break }
            }
            let r = ChatReading.shared.record(chat.id)
            let lastQ = chat.messages.last { $0.role == .user }
            let reads = lastQ.flatMap { r?.question($0.id)?.reads.map { "\(String($0.id.prefix(8)))\($0.whole ? "·whole" : "")" } } ?? []
            let a = chat.messages.last { $0.role == .assistant }?.text ?? ""
            log("ASKED \"\(q)\" · read now \(reads) · holding \(ChatHoldingBar.holding(chat, store: self).entries.count) · answer \(a.count) chars: \(String(a.prefix(300)).replacingOccurrences(of: "\n", with: " "))")
        }
        let titles = nodes.filter { sample.contains($0.id) && !$0.isMeta && $0.title.split(separator: " ").count >= 3 }.map(\.title)
        let d = UserDefaults.standard
        if !d.bool(forKey: "ServerChatProofS8") {
            let t1 = d.string(forKey: "ServerChatProofTitle") ?? titles.first ?? ""
            await ask("Summarise my entry \u{201C}\(t1)\u{201D} in three sentences.")
            await step("s7q1")
            await ask("What is the main point it makes?")
            await step("s7q2")
            await ask("And what would you ask its author about that?")
            await step("s7q3")
        } else {
            var n = 0
            for t in titles.prefix(6) {
                n += 1
                await ask("Summarise my entry \u{201C}\(t)\u{201D} in two sentences.")
                if chat.messages.contains(where: { $0.role == .activity && $0.text.hasPrefix("To fit ") }) { await step("s8line after \(n)"); break }
            }
            let line = chat.messages.first { $0.role == .activity && $0.text.hasPrefix("To fit ") }?.text ?? "none"
            log("SETASIDE line: \(line) · set aside \(ChatReading.shared.record(chat.id)?.setAside ?? [])")
            if let first = titles.first {
                await ask("Go back to \u{201C}\(first)\u{201D}: what exactly does it say at the end?")
                await step("s8reread")
            }
        }
        log("DONE")
    }
}
#endif
