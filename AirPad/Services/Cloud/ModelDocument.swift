import Foundation
import CryptoKit
import PDFKit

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
    /// Fix-up 1 (A3, T's F4) — a PDF form's filled-in fields (typed into the form, not printed on the page: the page text
    /// alone read a filled-in sheet as blank), and the fields that couldn't be read (a signature, an XFA form).
    var filledFields: Int = 0
    var unreadableFields: Int = 0
    /// The filled-in fields as lines ("Label: value"), also sent beside a PDF Claude reads whole (review #6: a field with
    /// no drawn appearance shows blank on the page image).
    var formText: String = ""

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
        var text = (x?.extractedText ?? (ext == "txt" || ext == "md" || ext == "markdown" ? String(decoding: data, as: UTF8.self) : ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let form = ext == "pdf" ? formFields(data) : FormRead()
        // Fix-up 2 (A4 / F24) — the filled-in fields go BEFORE the page text, so a cut to a small model's room drops the
        // end of the page text, not what the user typed into the form.
        if !form.lines.isEmpty {
            text = formHeader + form.lines.joined(separator: "\n") + (text.isEmpty ? "" : "\n\nThe page text:\n" + text)
        }
        var d = ModelDocument(name: url.lastPathComponent, kind: ext == "pdf" ? .pdf : .text, data: data, text: text,
                              pageCount: x?.pageCount, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        d.filledFields = form.lines.count
        d.unreadableFields = form.unreadable
        if !form.lines.isEmpty { d.formText = formHeader + form.lines.joined(separator: "\n") }
        return d
    }
    static let formHeader = "Filled in on the form (typed into its fields):\n"

    /// Fix-up 2 (F24) — how many filled-in fields reach a model whose room is `maxChars` (the fields come first, so all of
    /// them unless the fields alone are longer than the room). The chip says this number when it is not all of them.
    func fieldsThatFit(maxChars: Int) -> Int {
        guard filledFields > 0, !formText.isEmpty else { return 0 }
        var used = Self.formHeader.count
        var n = 0
        for line in formText.dropFirst(Self.formHeader.count).split(separator: "\n", omittingEmptySubsequences: false) {
            used += line.count + (n == 0 ? 0 : 1)
            if used > maxChars { break }
            n += 1
        }
        return min(n, filledFields)
    }

    struct FormRead { var lines: [String] = []; var unreadable = 0 }
    /// Each filled-in field as "Label: value" (text, choice, a ticked box, a chosen radio button), in page order. Empty
    /// fields are left out. A signature field, or a form PDFKit can't open (XFA, a form with no fields to read), counts
    /// as unreadable.
    static func formFields(_ data: Data) -> FormRead {
        guard let doc = PDFDocument(data: data) else { return FormRead() }
        var out = FormRead()
        var seen = Set<String>()
        var widgets = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let onPage = page.annotations.filter { $0.type == "Widget" }
            for a in onPage {
                widgets += 1
                var value: String?
                switch a.widgetFieldType {
                case .text, .choice:
                    // Review: one field, one line (a multi-line answer counted as several fields in `fieldsThatFit`).
                    value = a.widgetStringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(whereSeparator: \.isNewline).joined(separator: " / ")
                case .button:
                    switch a.widgetControlType {
                    case .checkBoxControl: value = a.buttonWidgetState == .onState ? "ticked" : nil
                    // Fix-up 2 (A4) — a radio button's own state string is its hidden export value ("1"); the label beside it
                    // says what was chosen.
                    case .radioButtonControl: value = a.buttonWidgetState == .onState ? "chosen" : nil
                    default: value = nil   // a push button carries no value
                    }
                case .signature:
                    out.unreadable += 1
                default:
                    out.unreadable += 1
                }
                guard let v = value, !v.isEmpty else { continue }
                let label = Self.fieldLabel(a, page: page, widgets: onPage)   // only for a filled field (one selection each)
                var line = "\(label): \(v)"
                // Part I (3, T's check 12-27 step 9) — a box says which heading it sits under, so a small model doesn't guess the
                // section ("Dogs: ticked (under “Which animals have you kept before?”)").
                let heading = a.widgetFieldType == .button ? Self.headingAbove(a, page: page, widgets: onPage) : nil
                // Review: a box or radio button whose tooltip is its group's question ("Filing status") says which option
                // was chosen from the words beside it: "Filing status: Single", "Animals kept: Dogs (ticked)".
                if a.widgetFieldType == .button, let tu = Self.tooltip(a), let beside = Self.printedLabel(a, page: page, widgets: onPage),
                   !tu.lowercased().contains(beside.lowercased()), !beside.lowercased().contains(tu.lowercased()) {
                    line = a.widgetControlType == .radioButtonControl ? "\(tu): \(beside)" : "\(tu): \(beside) (ticked)"
                }
                // A radio button with no words beside it: its export value when that is a word ("Monthly"), not a counter.
                if a.widgetControlType == .radioButtonControl, label == shortName(a.fieldName ?? ""),
                   case let st = clean(a.buttonWidgetStateString), !st.isEmpty, Int(st) == nil, st != "Off" { line = "\(label): \(st)" }
                if let heading, heading.lowercased() != label.lowercased(), !line.lowercased().hasPrefix(heading.lowercased()) {
                    line += " (under “\(heading)”)"
                }
                // A field shown on two pages appears once (keyed by its internal name, which two different boxes never share,
                // so two questions each answered "Yes" both stay).
                // Review: keyed by the field (and a box's own export value), so a field on two pages counts once.
                let key = a.fieldName.map { $0 + "\u{1F}" + (a.widgetFieldType == .button ? a.buttonWidgetStateString : "") } ?? line
                if seen.insert(key).inserted { out.lines.append(line) }
            }
        }
        // An XFA form keeps its fields outside the PDF's own form: nothing above can see them.
        if widgets == 0, data.range(of: Data("/XFA".utf8)) != nil { out.unreadable += 1 }
        return out
    }
    /// Fix-up 2 (A4, T's check 12-23: ticked boxes reached the model as "c1_11[0]", so it could only list numbers) — the
    /// words a person reads for a field: its tooltip (`/TU`, where the form's author wrote one), else the printed words
    /// beside it on the page (right of a box or a radio button, left of a text or choice field, up to the next field on
    /// that line), else the last part of its internal name without the counters. Never the full internal name.
    static func fieldLabel(_ a: PDFAnnotation, page: PDFPage?, widgets: [PDFAnnotation] = []) -> String {
        if let t = tooltip(a) { return t }
        if let page, let beside = printedLabel(a, page: page, widgets: widgets) { return beside }
        let short = shortName(a.fieldName ?? "")
        // Part I (3) — a generic name ("Check Box 11") says nothing: a box with no words beside it is just "a box".
        if isGenericName(short) { return a.widgetFieldType == .button ? "A box with no label" : "A field with no label" }
        return short
    }
    /// Part I (3) — a tooltip that is itself the form tool's generic name ("Check Box 11", "Text 4", "Group 2") is no name.
    static func tooltip(_ a: PDFAnnotation) -> String? {
        guard let tu = a.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TU")) as? String else { return nil }
        let t = clean(tu)
        return t.isEmpty || isGenericName(t) ? nil : t
    }
    /// "Check Box 11", "CheckBox11", "Text Field 3", "Text4", "Group 2", "Radio Button 1", "Button 5", "Field 7", "Choice 2",
    /// "Combo Box 1", "List Box 3", "Dropdown 2", "c1_11", "f1_02": a form tool's numbering, not words a person reads.
    static func isGenericName(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        let tool = #"^(check ?box|text( ?field| ?box)?|group|radio( ?button| ?group)?|button|push ?button|field|choice|combo ?box|list ?box|drop ?down|option|untitled|signature|date)\s*[-_#.]?\s*\d+[a-z]?$"#
        return t.range(of: tool, options: [.regularExpression, .caseInsensitive]) != nil
            || t.range(of: #"^[a-z]{1,2}\d+_\d+[a-z]?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Part I (3) — the nearest line of printed words above a box with no field on its line (the section's heading), or nil.
    static func headingAbove(_ a: PDFAnnotation, page: PDFPage, widgets: [PDFAnnotation]) -> String? {
        let b = a.bounds, box = page.bounds(for: .mediaBox)
        // s66: read from the first field on this box's line, so the second box in a row gets the whole heading too
        // ("Rabbits" got "have you kept before?" when the band started 120 pt left of the box itself).
        let rowMinX = widgets.filter { abs($0.bounds.midY - b.midY) < max(b.height, 8) }.map(\.bounds.minX).min() ?? b.minX
        let left = max(box.minX, min(b.minX, rowMinX) - 120)
        var y = b.maxY + 1
        while y < min(box.maxY, b.maxY + 170) {
            let band = CGRect(x: left, y: y, width: min(box.maxX, b.maxX + 320) - left, height: 12)
            y += 12
            if widgets.contains(where: { $0 !== a && $0.bounds.insetBy(dx: 0, dy: 2).intersects(band) }) { continue }
            guard let text = page.selection(for: band)?.string else { continue }
            let first = text.split(whereSeparator: \.isNewline).map { clean(String($0)) }.first { !$0.isEmpty } ?? ""
            let t = first.trimmingCharacters(in: CharacterSet(charactersIn: ":*").union(.whitespaces))
            if t.count >= 3 { return t.count > 80 ? String(t.prefix(80)) + "…" : t }
        }
        return nil
    }
    /// The printed words beside a field, or nil.
    static func printedLabel(_ a: PDFAnnotation, page: PDFPage, widgets: [PDFAnnotation]) -> String? {
        let b = a.bounds
        let box = page.bounds(for: .mediaBox)
        let isBox = a.widgetFieldType == .button
        // Other fields on the same line, to stop at.
        let line = widgets.filter { $0 !== a && abs($0.bounds.midY - b.midY) < max(b.height, 8) }
        let rect: CGRect
        if isBox {
            let stop = line.map(\.bounds.minX).filter { $0 > b.maxX }.min() ?? box.maxX
            rect = CGRect(x: b.maxX + 1, y: b.midY - max(b.height, 12) / 2, width: max(0, min(stop, b.maxX + 260) - b.maxX - 2), height: max(b.height, 12))
        } else {
            let stop = line.map(\.bounds.maxX).filter { $0 < b.minX }.max() ?? box.minX
            let from = max(stop, b.minX - 260)
            rect = CGRect(x: from + 1, y: b.midY - max(b.height, 12) / 2, width: max(0, b.minX - from - 2), height: max(b.height, 12))
        }
        guard rect.width > 4, let text = page.selection(for: rect)?.string, !clean(text).isEmpty else {
            // Part I (3) — a box whose words are on its left (some forms put the label first).
            if isBox {
                let stop = line.map(\.bounds.maxX).filter { $0 < b.minX }.max() ?? box.minX
                let from = max(stop, b.minX - 200)
                let left = CGRect(x: from + 1, y: b.midY - max(b.height, 12) / 2, width: max(0, b.minX - from - 2), height: max(b.height, 12))
                if left.width > 4, let lt = page.selection(for: left)?.string {
                    let f = lt.split(whereSeparator: \.isNewline).map { clean(String($0)) }.last { !$0.isEmpty } ?? ""
                    let t = f.trimmingCharacters(in: CharacterSet(charactersIn: ":*").union(.whitespaces))
                    if !t.isEmpty { return t.count > 80 ? String(t.prefix(80)) + "…" : t }
                }
            }
            return nil
        }
        let first = text.split(whereSeparator: \.isNewline).map { clean(String($0)) }.first { !$0.isEmpty } ?? ""
        var t = first.trimmingCharacters(in: CharacterSet(charactersIn: ":*").union(.whitespaces))
        if t.count > 80 { t = String(t.prefix(80)) + "…" }
        return t.isEmpty ? nil : t
    }
    /// "topmostSubform[0].Page1[0].c1_11[0]" → "c1_11".
    static func shortName(_ name: String) -> String {
        let last = name.split(separator: ".").last.map(String.init) ?? name
        let t = clean(last.replacingOccurrences(of: #"\[\d+\]"#, with: "", options: .regularExpression))
        return t.isEmpty ? "Field" : t
    }
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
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
        let fit = fieldsThatFit(maxChars: maxChars)
        let fieldsNote = cut && fit < filledFields ? " Only the first \(fit) of its \(filledFields) filled-in fields are included." : ""
        let note = cut ? "\n(The file is longer: this is its first \(maxChars.formatted()) of \(text.count.formatted()) characters; say so if the answer may be in the rest.\(fieldsNote))" : ""
        return "The user attached a file, \"\(name)\"\(pages). Its text:\n<<<\n\(body)\n>>>\(note)"
    }

    /// The line the system prompt gets with an attached file.
    static let systemLine = "\n\nThe user attached a file to this question. Answer from the file; say plainly when it doesn't say."
}
