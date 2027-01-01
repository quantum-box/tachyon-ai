import Foundation
import PDFKit

/// Project files live in the account's protected local project store. The chat
/// API accepts images and UTF-8 text, so a PDF contributes its extracted text.
struct ProjectDocument: Identifiable, Codable, Equatable {
    var id = UUID()
    let name: String
    let contentType: String
    let contents: Data
    let size: Int

    var isPDF: Bool { (name as NSString).pathExtension.lowercased() == "pdf" }
    var attachment: Attachment {
        Attachment(filename: isPDF ? name + ".txt" : name, contentType: contentType, data: contents,
                   projectFileID: id)
    }

    enum Failure: LocalizedError {
        case noText
        var errorDescription: String? {
            "この PDF からテキストを読み取れませんでした。テキストを選択できる PDF をお使いください。"
        }
    }

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        name = url.lastPathComponent
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(url: url), !document.isLocked,
                  let text = document.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.noText
            }
            contents = Data(text.utf8)
            contentType = "text/plain"
        } else {
            let file = try AttachmentLoader.load(url: url)
            contents = file.data
            contentType = file.contentType
        }
        size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? contents.count
    }
}
