import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo that goes with a request to the computer, made small on this device.
struct PiRemoteImage: Identifiable, Equatable, Sendable {
    let id: UUID
    let data: Data
    let mimeType: String

    init(data: Data, mimeType: String, id: UUID = UUID()) {
        self.id = id
        self.data = data
        self.mimeType = mimeType
    }

    /// What the computer takes with one message.
    static let limit = 4
    /// Models look at no more than this on the longest side.
    static let maximumPixels = 1568
    /// All of them together, as base64. The rest of the frame is for the text.
    static let maximumBase64 = 6_000_000
    /// A small image in an accepted format goes as it is.
    private static let passThroughBytes = 900_000
    private static let accepted: [UTType: String] = [
        .jpeg: "image/jpeg", .png: "image/png", .gif: "image/gif", .webP: "image/webp",
    ]

    enum Problem: LocalizedError, Equatable {
        case unreadable, tooMany, tooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: "写真を読み込めませんでした。別の写真を選んでください。"
            case .tooMany: "写真は1回に\(PiRemoteImage.limit)枚まで送れます。"
            case .tooLarge: "写真の合計が大きすぎて送れません。枚数を減らしてください。"
            }
        }
    }

    var json: [String: Any] { ["data": data.base64EncodedString(), "mimeType": mimeType] }
    var base64Count: Int { (data.count + 2) / 3 * 4 }

    /// Anything large, turned or in another format (HEIC, TIFF) becomes a JPEG.
    static func make(_ data: Data) throws -> PiRemoteImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw Problem.unreadable
        }
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? .max
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? .max
        let upright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        if let type, let mime = accepted[type], data.count <= passThroughBytes, max(width, height) <= maximumPixels, upright {
            return PiRemoteImage(data: data, mimeType: mime)
        }
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
        ] as CFDictionary) else { throw Problem.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Problem.unreadable
        }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Problem.unreadable }
        return PiRemoteImage(data: output as Data, mimeType: "image/jpeg")
    }

    /// Whether these fit into one message.
    static func check(_ images: [PiRemoteImage]) throws {
        guard images.count <= limit else { throw Problem.tooMany }
        guard images.reduce(0, { $0 + $1.base64Count }) <= maximumBase64 else { throw Problem.tooLarge }
    }
}

/// Whether photos can be added for a computer.
enum WorkPhotos: Equatable {
    /// Cloud and the work of a Bot take only text.
    case none
    /// pi-remote on the computer is older.
    case needsUpdate
    case available

    @MainActor init(connection: PiRemoteConnection?) {
        guard let connection else { self = .none; return }
        self = connection.supportsImages ? .available : .needsUpdate
    }

    static let updateHint = "写真を送るには、コンピュータの pi-remote を更新してください。"
}
