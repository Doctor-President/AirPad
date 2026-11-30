import Foundation

/// Sweep 2c · 3.1 (ruling 4, B) — THE naming function for every file that leaves AirPad: Save a Copy…, drag-out, ⌘O's
/// opened copy, Quick Look and Share (`DocumentHandoff.fileName` calls it), and later the readable export (3.2's sheet
/// reuses it). Storage never changes: what goes out is a COPY under this name.
///
/// The rules (`design-refs/sweep-2c/export-sheet.md`, "Naming rules (the same everywhere)"):
/// - `:` and `/` become " - " ("Recipe: bread" → "Recipe - bread"); `\ ? * | " < >`, line breaks and control characters
///   become a space; runs of spaces collapse. No leading dot, no trailing dot or space.
/// - At most 200 UTF-8 bytes before the extension, cut at a whole character. NFC (one way of writing "é").
/// - Nothing left: the fallback ("Untitled", or the caller's word).
/// - A name the item doesn't have of its own (a camera photo, a voice note, a PDF with no real name): the kind and the
///   date, `Photo 2026-05-03`, so names sort and read the same in every country.
/// - Two same names in one place: "(2)", "(3)", compared case-folded and NFC (never " 2": iCloud's conflict copies).
enum AttachmentName {
    static let maxBaseBytes = 200

    /// `<display>.<ext>`, cleaned by the rules above. A display name that already ends with `.ext` keeps it once.
    static func fileName(_ display: String, ext: String, fallback: String = "Untitled") -> String {
        var base = clean(display)
        let e = clean(ext).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        // Already ends with its extension ("Report.PDF"): kept as written, once.
        var own = ""
        if !e.isEmpty, base.lowercased().hasSuffix("." + e) { own = String(base.suffix(e.count + 1)); base = String(base.dropLast(e.count + 1)) }
        base = trimEnds(base)
        while base.utf8.count > maxBaseBytes { base.removeLast() }   // whole Characters
        base = trimEnds(base)
        if base.isEmpty { base = clean(fallback).isEmpty ? "Untitled" : clean(fallback); own = "" }
        if !own.isEmpty { return base + own }
        return e.isEmpty ? base : base + "." + e
    }

    /// The cleaned text (no length cut): the separators, the banned characters, whitespace collapsed, NFC.
    static func clean(_ s: String) -> String {
        var t = s.precomposedStringWithCanonicalMapping
        for sep in [":", "/"] { t = t.replacingOccurrences(of: sep, with: " - ") }
        let banned = CharacterSet(charactersIn: "\\?*|\"<>").union(.controlCharacters).union(.newlines)
        t = t.components(separatedBy: banned).joined(separator: " ")
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // "a - - b" (": /" in a row) reads as one separator.
        while t.contains(" - - ") { t = t.replacingOccurrences(of: " - - ", with: " - ") }
        return trimEnds(t)
    }

    /// No leading dot (hidden) or space; no trailing dot or space (Windows iCloud).
    private static func trimEnds(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") || t.hasPrefix("- ") { t.removeFirst(); t = t.trimmingCharacters(in: .whitespaces) }
        while t.hasSuffix(".") || t.hasSuffix(" ") || t.hasSuffix(" -") { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.allSatisfy { $0 == "-" || $0 == " " } ? "" : t   // only separators left: nothing
    }

    /// The key two names collide on: case-folded, NFC (the Mac's disk treats them as one file).
    static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    /// `name`, or `name (2).ext`, `(3)` … — the first one `taken` says is free (`taken` gets the candidate file name).
    static func unique(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        var k = 2
        while true {
            let c = ext.isEmpty ? "\(stem) (\(k))" : "\(stem) (\(k)).\(ext)"
            if !taken(c) { return c }
            k += 1
        }
    }

    /// Several names going out together (one folder, one drag): each one unique among the others, "(2)" rule.
    static func uniqued(_ names: [String]) -> [String] {
        var used = Set<String>(), out: [String] = []
        for n in names {
            let u = unique(n) { used.contains(collisionKey($0)) }
            used.insert(collisionKey(u)); out.append(u)
        }
        return out
    }

    /// `2026-05-03`, in the Gregorian calendar and the device's own day (what the person saw that day).
    static func isoDay(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "Photo 2026-05-03".
    static func dated(_ word: String, _ d: Date) -> String { "\(word) \(isoDay(d))" }

    // MARK: - Each kind's own name (before cleaning and the extension)

    /// A document: its real file name (minus the extension), else the PDF's title, else "PDF 2026-05-03".
    static func base(for doc: DocumentItem) -> String {
        let real = (doc.fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !DocumentNaming.looksGenerated(real) { return real }
        if let t = doc.documentTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return dated(doc.fileType.isEmpty ? "Document" : doc.fileType.uppercased(), doc.capturedAt)
    }

    /// A photo or video: its own file name ("IMG_4012"), else "Photo 2026-05-03" / "Video 2026-05-03" (the day added).
    static func base(for g: GalleryItem) -> String {
        if let n = g.originalName.flatMap({ DocumentNaming.realName(suggested: $0, url: nil) }) {
            let b = (n as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty { return b }
        }
        return dated(g.mediaType == .video ? "Video" : "Photo", g.capturedAt)
    }

    /// A voice note: the name the person gave it, else "Recording 2026-05-03" (the default "Voice" / "Voice 2" is not a name).
    static func base(forVoice item: NodeItem) -> String {
        let n = item.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isDefault = n.isEmpty || n.range(of: #"^Voice( \d+)?$"#, options: .regularExpression) != nil
        return isDefault ? dated("Recording", item.createdAt) : n
    }
}
