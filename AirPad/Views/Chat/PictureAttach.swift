import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Vision (2026-12-18) — the composer's picture control. It exists only while the active model can see
/// (`VisionCapability.activeCanSee`); there is no greyed version. A menu: a photo from the Photos library, or a picture
/// file.
struct PictureAttachPill: View {
    var onPicked: (Data) -> Void
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var item: PhotosPickerItem?

    var body: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                .accessibilityIdentifier("composer.picture.photos")
            Button { showFiles = true } label: { Label("Choose File…", systemImage: "folder") }
                .accessibilityIdentifier("composer.picture.files")
        } label: {
            PickerPill {
                Image(systemName: "photo").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .frame(height: 14)
            }
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Add a picture")
        .accessibilityIdentifier("composer.picture")
        .photosPicker(isPresented: $showPhotos, selection: $item, matching: .images, preferredItemEncoding: .current)
        .onChange(of: item) { _, new in
            guard let new else { return }
            Task {
                if let d = try? await new.loadTransferable(type: Data.self) { onPicked(d) }
                item = nil
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) { onPicked(d) }
        }
    }
}

/// The attached picture, above the Ask field: a small copy, its size, and × to take it off.
struct AttachedPictureChip: View {
    let picture: ModelPicture
    var onRemove: () -> Void
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        HStack(spacing: 8) {
            if let img = picture.cgImage() {
                Image(decorative: img, scale: 1).resizable().scaledToFill()
                    .frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Picture").font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote)).foregroundStyle(AppearancePalette.ink)
                Text("\(picture.width)×\(picture.height)").font(appFont.font(size: 11, relativeTo: .caption2))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove the picture")
            .accessibilityIdentifier("composer.picture.remove")
        }
        .padding(6)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppearancePalette.ink.opacity(0.06)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("composer.picture.chip")
    }
}

/// Under an answer: the pictures the model was shown for it (entries' pictures and the attached one).
struct PicturesShownLine: View {
    /// "Looked at 4 of 7 pictures" when the entries read hold more than were shown; else "Looked at 3 pictures".
    static func label(shown: Int, entryShown: Int, available: Int?) -> String {
        if let available, available > entryShown {
            let attached = shown - entryShown
            return "Looked at \(entryShown) of \(available) pictures" + (attached > 0 ? " and the one you attached" : "")
        }
        return "Looked at \(shown) \(shown == 1 ? "picture" : "pictures")"
    }

    let notes: [PictureNote]
    /// The pictures the entries read hold in all (option (b): "Looked at 4 of 7 pictures"); nil → the count alone.
    var available: Int? = nil
    /// Fix-up 1 (B4, T 12-22) — opens an entry (the same route as "What it read"); a picture line opens its entry at it.
    var onOpenNode: ((String) -> Void)? = nil
    @Environment(\.appBodyFont) private var appFont
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "eye").font(.system(size: 10, weight: .semibold))
                    Text(Self.label(shown: notes.count, entryShown: notes.filter { $0.origin != .attached }.count, available: available))
                        .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("answer.pictures")
            if open {
                ForEach(Array(notes.enumerated()), id: \.offset) { i, n in
                    if let node = n.nodeID, let onOpenNode {
                        Button {
                            PictureFocus.request(nodeID: node, file: n.sourceFile)
                            onOpenNode(node)
                        } label: {
                            HStack(spacing: 4) {
                                Text(n.line).multilineTextAlignment(.leading)
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                            }
                            .font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(Color(hexString: "1B59C2"))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the picture in its entry")
                        .accessibilityIdentifier("answer.pictures.open.\(i)")
                    } else {
                        Text(n.line).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    }
                }
                .accessibilityIdentifier("answer.pictures.list")
            }
        }
    }
}

/// Librarian rebuild step 1 (option (b)) — a line above an answer saying what changed about what's in play ("No longer
/// reading *X* …", "Read *X* because your words matched it"). App chrome in today's footnote style; T art-directs.
struct ScopeNoteLine: View {
    let text: String
    @Environment(\.appBodyFont) private var appFont
    var body: some View {
        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
            .font(appFont.font(size: 13, relativeTo: .footnote))
            .foregroundStyle(ChatTypography.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 40)
            .accessibilityIdentifier("chat.scopeNote")
    }
}

/// Fix-up 1 (B4) — "open this picture in its entry": the answer's line asks, the entry's gallery (or single picture) opens
/// its viewer at that file when it appears. A request is good for a few seconds and for that entry only.
@MainActor enum PictureFocus {
    private static var pending: (nodeID: String, file: String?, at: Date)?
    static func request(nodeID: String, file: String?) { pending = (nodeID, file, Date()) }
    /// Whether a picture view holding `files` should open, and at which: consumed only on a match (an entry with two
    /// galleries opens the one that holds the picture).
    static func take(nodeID: String, files: [String]) -> Int? {
        guard let p = pending, p.nodeID == nodeID, Date().timeIntervalSince(p.at) < 8, let f = p.file, !f.isEmpty,
              let i = files.firstIndex(where: { ($0 as NSString).lastPathComponent == (f as NSString).lastPathComponent }) else { return nil }
        pending = nil
        return i
    }
}
