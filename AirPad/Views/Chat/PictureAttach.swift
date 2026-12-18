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
    let notes: [PictureNote]
    @Environment(\.appBodyFont) private var appFont
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "eye").font(.system(size: 10, weight: .semibold))
                    Text("Looked at \(notes.count) \(notes.count == 1 ? "picture" : "pictures")")
                        .font(appFont.font(size: 12, weight: .semibold, relativeTo: .caption1))
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(AppearancePalette.ink.opacity(0.55))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("answer.pictures")
            if open {
                ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                    Text(n.line).font(appFont.font(size: 12, relativeTo: .caption1)).foregroundStyle(AppearancePalette.ink.opacity(0.7))
                }
                .accessibilityIdentifier("answer.pictures.list")
            }
        }
    }
}
