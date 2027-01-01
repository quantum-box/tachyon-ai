import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The files waiting to go out with the next message, each removable, plus any
/// problem adding one. Takes no space when there is nothing to show.
struct AttachmentChips: View {
    @ObservedObject var model: ChatModel

    var body: some View {
        if !model.attachments.isEmpty || model.attachmentError != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !model.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.attachments) { file in
                                chip(file)
                            }
                        }
                    }
                }
                if let error = model.attachmentError {
                    ComposerNotice(text: error) { model.attachmentError = nil }
                }
            }
        }
    }

    private func chip(_ file: Attachment) -> some View {
        HStack(spacing: 5) {
            Image(systemName: file.isImage ? "photo" : "doc.text")
                .foregroundStyle(.secondary)
            Text(file.filename).lineLimit(1).truncationMode(.middle)
            Button {
                model.removeAttachment(file.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: ChatLayout.target, height: ChatLayout.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(file.filename) を外す")
        }
        .font(.callout)
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(maxWidth: 240)
        .background(.quaternary, in: Capsule())
    }
}

/// The paperclip: picks files (and, on iOS, photos) to attach.
struct AttachmentButton: View {
    @ObservedObject var model: ChatModel
    @State private var pickingFiles = false
    @State private var pickingDraftID: UUID?
    #if os(iOS)
    var starter: ((ChatStarter) -> Void)?
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    #endif

    /// What the agent API accepts: images, and anything that is text.
    private static let fileTypes: [UTType] = [.image, .text, .json, .xml, .yaml, .sourceCode, .data]

    var body: some View {
        control
            .fileImporter(
                isPresented: $pickingFiles, allowedContentTypes: Self.fileTypes, allowsMultipleSelection: true
            ) { result in
                if pickingDraftID == model.draftID, case .success(let urls) = result {
                    model.attach(urls: urls)
                }
            }
            .help("ファイルを添付")
    }

    private var icon: some View {
        Image(systemName: "paperclip")
            .font(.system(size: 15, weight: .medium))
            .frame(width: ChatLayout.target, height: ChatLayout.target)
            .background(.quaternary, in: Circle())
            .contentShape(Circle())
    }

    @ViewBuilder private var control: some View {
        #if os(iOS)
        Menu {
            Button {
                pickingDraftID = model.draftID
                pickingPhotos = true
            } label: {
                Label("写真を選ぶ", systemImage: "photo.on.rectangle")
            }
            Button {
                pickingDraftID = model.draftID
                pickingFiles = true
            } label: {
                Label("ファイルを選ぶ", systemImage: "folder")
            }
            if let starter {
                Menu("入力のヒント", systemImage: "lightbulb") {
                    ForEach(ChatStarter.allCases) { item in
                        Button(item.title, systemImage: item.symbol) { starter(item) }
                    }
                }
            }
            if let project = model.currentProject, !project.documents.isEmpty {
                Menu("プロジェクトのファイル", systemImage: "folder") {
                    ForEach(project.documents) { document in
                        Button(document.name) { model.attach([document.attachment]) }
                    }
                }
            }
        } label: {
            HomeIcon(symbol: "plus", surrounded: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("写真やファイルを添付")
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 4, matching: .images)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            let picked = photos
            photos = []
            guard let draftID = pickingDraftID, draftID == model.draftID else { return }
            Task {
                for (index, item) in picked.enumerated() {
                    let result = try? await item.loadTransferable(type: Data.self)
                    // A slow iCloud download must not attach to a different chat.
                    guard draftID == model.draftID else { return }
                    if let data = result {
                        model.attach(imageData: data, name: "photo-\(index + 1).jpg")
                    } else {
                        model.attachmentError = "写真を読み込めませんでした。もう一度選んでください。"
                    }
                }
            }
        }
        #else
        Button {
            pickingDraftID = model.draftID
            pickingFiles = true
        } label: {
            icon
        }
        .buttonStyle(.plain)
        .accessibilityLabel("ファイルを添付")
        #endif
    }
}
