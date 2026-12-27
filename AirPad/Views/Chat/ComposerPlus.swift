import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// Librarian rebuild step 6 (design 1.4; T 12-20 "generally right", 12-21 open point 4) — the composer's one plus for every
/// kind of attachment. It lists only what the chosen model can take: pictures (Photo library, Take a photo) only while
/// the model can see; a file for every model (Claude reads a PDF whole; the others get its text); an entry from the
/// library, which goes into the pill. Today's styling; T art-directs the look.
///
/// Fix-up 2 · A10: the plus only asks for a picker. The pickers hang on the composer (`ComposerPickers`), because the plus
/// moves between the field row and the second row as the keyboard comes and goes, and a picker whose presenting view is
/// taken away is dismissed ("shoots into frame and then just as quickly ducks out", T 12-23).
struct ComposerPlusMenu: View {
    var canSee: Bool
    var onPhotos: () -> Void
    var onCamera: () -> Void
    var onFiles: () -> Void
    var onEntry: () -> Void
    /// Testing builds: the composer's spacing tuner (Copy values), for T's look pass.
    var onSpacing: (() -> Void)? = nil

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        Menu {
            if canSee {
                Button(action: onPhotos) { Label("Photo library", systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier("composer.plus.photos")
                if cameraAvailable {
                    Button(action: onCamera) { Label("Take a photo", systemImage: "camera") }
                        .accessibilityIdentifier("composer.plus.camera")
                }
            }
            Button(action: onFiles) { Label("A file", systemImage: "doc") }
                .accessibilityIdentifier("composer.plus.file")
            Button(action: onEntry) { Label("An entry from your library", systemImage: "books.vertical") }
                .accessibilityIdentifier("composer.plus.entry")
            if let onSpacing {
                Divider()
                Button(action: onSpacing) { Label("Composer spacing (testing)", systemImage: "slider.horizontal.3") }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AppearancePalette.ink.opacity(0.75))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Add")
        .accessibilityIdentifier("composer.plus")
    }
}

/// Fix-up 2 · A10: the plus's three system pickers, held on the composer, which does not move.
struct ComposerPickers: ViewModifier {
    var canSee: Bool
    @Binding var showPhotos: Bool
    @Binding var showCamera: Bool
    @Binding var showFiles: Bool
    var onPicture: (Data) -> Void
    var onFile: (URL) -> Void
    @State private var item: PhotosPickerItem?

    static var fileTypes: [UTType] {
        var t: [UTType] = [.pdf, .plainText, .rtf, .html]
        if let md = UTType(filenameExtension: "md") { t.append(md) }
        return t
    }

    func body(content: Content) -> some View {
        content
        .photosPicker(isPresented: $showPhotos, selection: $item, matching: .images, preferredItemEncoding: .current)
        .onChange(of: item) { _, new in
            guard let new else { return }
            Task {
                if let d = try? await new.loadTransferable(type: Data.self) { onPicture(d) }
                item = nil
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: Self.fileTypes + (canSee ? [.image] : [])) { result in
            guard case .success(let url) = result else { return }
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) { onPicture(d) }
            } else {
                onFile(url)
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            ComposerCameraPicker { image in
                if let d = image.jpegData(compressionQuality: 0.9) { onPicture(d) }
            }
            .ignoresSafeArea()
        }
    }
}

/// The system camera, for one photo.
struct ComposerCameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) }
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onCapture: (UIImage) -> Void
        init(onCapture: @escaping (UIImage) -> Void) { self.onCapture = onCapture }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            picker.dismiss(animated: true)
            if let image = info[.originalImage] as? UIImage { onCapture(image) }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
    }
}

/// The attached file, above the Ask field: its name, pages and size, and × to take it off. Says what the chosen model
/// will get (the whole PDF, or its text).
struct AttachedFileChip: View {
    let document: ModelDocument
    let cloud: Bool
    /// Fix-up 2 (F24) — how many filled-in fields fit the chosen model's room (nil = not computed: all of them).
    var fieldsThatGo: Int? = nil
    var onRemove: () -> Void
    @Environment(\.appBodyFont) private var appFont

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: document.isPDF ? "doc.richtext" : "doc.text")
                .font(.system(size: 18)).foregroundStyle(AppearancePalette.ink.opacity(0.6))
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(document.name).font(appFont.font(size: 13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(AppearancePalette.ink).lineLimit(1).truncationMode(.middle)
                Text(detail).font(appFont.font(size: 11, relativeTo: .caption2)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
                    .lineLimit(1)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(AppearancePalette.ink.opacity(0.45))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove the file")
            .accessibilityIdentifier("composer.file.remove")
        }
        .padding(6)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppearancePalette.ink.opacity(0.06)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("composer.file.chip")
    }

    var detail: String {
        let pages = document.pageCount.map { "\($0) \($0 == 1 ? "page" : "pages") · " } ?? ""
        let unread = document.unreadableFields > 0 ? " · some form fields couldn't be read" : ""
        if cloud && document.claudeTakesWhole { return pages + "Claude reads it whole" }
        if document.text.isEmpty { return pages + "no text could be read" + unread }
        if document.filledFields > 0 {
            if let go = fieldsThatGo, go < document.filledFields {
                return pages + "its text and \(go) of \(document.filledFields) filled-in fields go with your question" + unread
            }
            return pages + "its text and \(document.filledFields) filled-in \(document.filledFields == 1 ? "field go" : "fields go") with your question" + unread
        }
        return pages + "its text goes with your question" + unread
    }
}

/// "An entry from your library": every entry the Librarian may read (Private ones only while they're showing), newest
/// first, with a filter. The choice goes into the pill.
struct ComposerEntryPicker: View {
    @Environment(CorpusStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var onPick: (String) -> Void
    @State private var filter = ""

    private var entries: [Node] {
        let room = store.corpusRoomNodes.filter { !$0.isMeta }
        let f = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = f.isEmpty ? room : room.filter { $0.title.lowercased().contains(f) }
        return list.sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        NavigationStack {
            List(entries, id: \.id) { n in
                Button {
                    onPick(n.id)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.title.isEmpty ? "Untitled entry" : n.title).lineLimit(1)
                            .foregroundStyle(AppearancePalette.ink)
                        Text(n.updatedAt.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption).foregroundStyle(AppearancePalette.ink.opacity(0.5))
                    }
                }
                .accessibilityIdentifier("composer.entry.\(n.id)")
            }
            .searchable(text: $filter, prompt: "Find an entry")
            .navigationTitle("An entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Librarian rebuild step 6 (T 12-20: two Done buttons over each other in the Ask field) — who has the keyboard's one
/// Done: while the Librarian's Ask or Search field has the keyboard, its own band is the Done and the entry view's
/// keyboard toolbar steps aside.
@Observable @MainActor
final class LibrarianKeyboard {
    static let shared = LibrarianKeyboard()
    var ownsKeyboard = false
}
