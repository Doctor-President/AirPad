import Foundation
import CryptoKit

/// Librarian rebuild step 6 (T 12-21, open point 4: "Files through the plus, per model … yes"). A file the user attached
/// in the composer, for the next question.
/// - **Claude:** a PDF goes whole as a document block (Anthropic reads each page's text and its page image: ~3,000–4,500
///   tokens a page, up to `claudeMaxPages`), through the plan card; Markdown, text, RTF and HTML go as their text.
/// - **Apple's model and the user's own models:** the text only, extracted on the phone (`DocumentExtractionService`), cut
///   to the model's room with a line saying so.
/// An attached file is the user's choice, but it still passes `CloudBoundary.seal`: its text is scanned like the rest of
/// the request, and a PDF whose bytes are a Private entry's file is refused.
struct ModelDocument: Sendable, Equatable {
    enum Kind: String, Sendable { case pdf, text }
    let name: String
    let kind: Kind
    /// The file's bytes (sent only as a PDF document block to Claude).
    let data: Data
    /// The text extracted on the phone (empty when the file has none, e.g. a scanned PDF).
    let text: String
    let pageCount: Int?
    let sha256: String

    static let claudeMaxPages = 100          // Anthropic's limit on 200k-window models (the smallest Claude offered)
    static let claudeMaxBytes = 25_000_000   // under the 32 MB request limit, base64 included
    /// Per page, as Anthropic's PDF guide gives it: the page's text (~1,500–3,000 tokens) and its image (≤ 1,568).
    static let tokensPerPageTypical = 3_000
    static let tokensPerPageHigh = 4_500
    static let supportedExtensions: [String] = ["pdf", "txt", "md", "markdown", "rtf", "html", "htm"]

    var bytes: Int { data.count }
    var base64: String { data.base64EncodedString() }
    var isPDF: Bool { kind == .pdf }
    /// "Report.pdf · 12 pages · 340 KB"
    var summary: String {
        var parts = [name]
        if let p = pageCount { parts.append("\(p) \(p == 1 ? "page" : "pages")") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        return parts.joined(separator: " · ")
    }

    /// Reads a picked file: its bytes, its text, its page count. Nil for a kind AirPad can't read.
    static func make(url: URL) async -> ModelDocument? {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Extract from a private copy (the picked URL's access ends with this function).
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("attach-\(UUID().uuidString).\(ext)")
        try? data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let x = await DocumentExtractionService().extract(fileURL: tmp, fileType: ext)
        if let thumb = x?.thumbnailTempURL { try? FileManager.default.removeItem(at: thumb) }
        let text = (x?.extractedText ?? (ext == "txt" || ext == "md" || ext == "markdown" ? String(decoding: data, as: UTF8.self) : ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelDocument(name: url.lastPathComponent, kind: ext == "pdf" ? .pdf : .text, data: data, text: text,
                             pageCount: x?.pageCount, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    /// Whether Claude can take this PDF whole (else its text goes, like any other file).
    var claudeTakesWhole: Bool { isPDF && (pageCount ?? 1) <= Self.claudeMaxPages && bytes <= Self.claudeMaxBytes }

    /// The file's text for the turn, cut to `maxChars` with a line saying where it stopped.
    func turnText(maxChars: Int) -> String {
        let pages = pageCount.map { " (\($0) \($0 == 1 ? "page" : "pages"))" } ?? ""
        guard !text.isEmpty else {
            return "The user attached a file, \"\(name)\"\(pages), but no text could be read from it on this device."
        }
        let cut = text.count > maxChars
        let body = cut ? String(text.prefix(maxChars)) : text
        let note = cut ? "\n(The file is longer: this is its first \(maxChars.formatted()) of \(text.count.formatted()) characters; say so if the answer may be in the rest.)" : ""
        return "The user attached a file, \"\(name)\"\(pages). Its text:\n<<<\n\(body)\n>>>\(note)"
    }

    /// The line the system prompt gets with an attached file.
    static let systemLine = "\n\nThe user attached a file to this question. Answer from the file; say plainly when it doesn't say."
}
