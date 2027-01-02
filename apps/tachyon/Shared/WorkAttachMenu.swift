import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The "+" of a request to a computer: photos that go along, or the text of a file
/// put into the draft. Cloud and the work of a Bot only take the text.
struct WorkAttachMenu: View {
    @Binding var text: String
    @Binding var images: [PiRemoteImage]
    let photos: WorkPhotos
    @State private var importing = false
    @State private var kind = Kind.text
    @State private var pickingPhotos = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var problem: String?

    private enum Kind { case text, images }

    private var room: Int { max(PiRemoteImage.limit - images.count, 0) }
    private var canAdd: Bool { photos == .available && room > 0 }

    var body: some View {
        if photos == .none {
            WorkTextImport(text: $text)
        } else {
            menu
                .fileImporter(isPresented: $importing,
                              allowedContentTypes: kind == .images ? [.image] : WorkTextImport.types,
                              allowsMultipleSelection: kind == .images) { result in
                    guard case .success(let urls) = result else { return }
                    switch kind {
                    case .text:
                        do { if let url = urls.first { try WorkTextImport.insert(url, into: &text) } }
                        catch { problem = error.localizedDescription }
                    case .images: add(urls.prefix(room).map { url in { try Self.read(url) } })
                    }
                }
                .photosPicker(isPresented: $pickingPhotos, selection: $picked, maxSelectionCount: max(room, 1),
                              matching: .images)
                .onChange(of: picked) {
                    guard !picked.isEmpty else { return }
                    let items = picked
                    picked = []
                    add(items.prefix(room).map { item in {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw PiRemoteImage.Problem.unreadable
                        }
                        return data
                    } })
                }
                .alert("追加できません", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("閉じる", role: .cancel) {}
                } message: { Text(problem ?? "") }
        }
    }

    private var menu: some View {
        Menu {
            Button { pickingPhotos = true } label: {
                Label("写真を選ぶ", systemImage: "photo.on.rectangle")
                if photos == .needsUpdate { Text("コンピュータの pi-remote の更新が必要です") }
                else if room == 0 { Text("\(PiRemoteImage.limit)枚まで送れます") }
            }
            .disabled(!canAdd)
            #if os(macOS)
            Button {
                kind = .images
                importing = true
            } label: { Label("画像ファイルを選ぶ", systemImage: "photo") }
                .disabled(!canAdd)
            #endif
            Button {
                kind = .text
                importing = true
            } label: { Label("テキストファイルを挿入", systemImage: "doc.text") }
        } label: {
            HomeIcon(symbol: "plus", surrounded: false)
        }
        .buttonStyle(.plain)
        .plainMenu()
        .help("写真やテキストファイルを追加")
        .accessibilityLabel("写真やテキストファイルを追加")
    }

    /// Made small off the main actor. A photo from iCloud may take a while.
    private func add(_ loads: [() async throws -> Data]) {
        guard !loads.isEmpty else { return }
        Task {
            for load in loads {
                do {
                    let data = try await load()
                    let image = try await Task.detached(priority: .userInitiated) { try PiRemoteImage.make(data) }.value
                    guard images.count < PiRemoteImage.limit else { return }
                    images.append(image)
                } catch {
                    problem = (error as? PiRemoteImage.Problem ?? .unreadable).errorDescription
                }
            }
        }
    }

    private static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { throw PiRemoteImage.Problem.unreadable }
        return data
    }
}

/// The photos waiting to go with the next message, each removable.
struct WorkImageStrip: View {
    @Binding var images: [PiRemoteImage]
    let photos: WorkPhotos

    var body: some View {
        if !images.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                            PiRemoteThumbnail(data: image.data, size: 56)
                                .overlay(alignment: .topTrailing) {
                                    Button { images.removeAll { $0.id == image.id } } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.6))
                                            .font(.system(size: 18))
                                            .frame(width: ChatLayout.target, height: ChatLayout.target, alignment: .topTrailing)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 6, y: -6)
                                    .accessibilityLabel("写真\(index + 1)を外す")
                                }
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel("写真\(index + 1)")
                        }
                    }
                    .padding(.top, 8).padding(.horizontal, 4)
                }
                if photos == .needsUpdate {
                    Text(WorkPhotos.updateHint).font(.footnote).foregroundStyle(.secondary)
                } else if photos == .none {
                    Text("写真はコンピュータへの依頼でだけ送れます。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.top, 4)
        }
    }
}

/// The photos of a message of the person, on the right like its text.
struct PiRemoteImageRow: View {
    let images: [Data]
    var count: Int = 0

    var body: some View {
        Group {
            if images.isEmpty {
                Label("写真\(max(count, 1))枚", systemImage: "photo.on.rectangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(HomeStyle.fill, in: Capsule())
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(images.enumerated()), id: \.offset) { _, data in PiRemoteThumbnail(data: data, size: 88) }
                }
            }
        }
        .padding(.leading, 36)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("写真\(max(images.count, count))枚")
    }
}

/// A small square of a photo, drawn from a thumbnail instead of the whole image.
struct PiRemoteThumbnail: View {
    let data: Data
    let size: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(HomeStyle.fill)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: data) {
            let pixels = Int(size * scale)
            let data = data
            image = await Task.detached { Self.thumbnail(data, pixels: pixels) }.value
        }
    }

    private nonisolated static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }
}
