import Foundation
import CryptoKit

struct BotMacTarget: Codable, Identifiable, Equatable {
    enum Phase: String, Codable {
        case idle, queued, preparing, review, applying, applied, discarded, cancelled, failed, expired

        var busy: Bool { [.queued, .preparing, .review, .applying].contains(self) }
        var title: String {
            switch self {
            case .idle: "依頼できます"
            case .queued: "Mac の受け取り待ち"
            case .preparing: "pi-rs が変更案を作成中"
            case .review: "Mac で差分を確認できます"
            case .applying: "Mac で反映中"
            case .applied: "Mac で反映しました"
            case .discarded: "変更案を破棄しました"
            case .cancelled: "依頼を取り消しました"
            case .failed: "処理が中断しました。Mac で確認してください。"
            case .expired: "依頼の期限が切れました"
            }
        }
    }

    let id: String
    let label: String
    let lastSeenAt: String?
    let requestId: String?
    let fileName: String?
    let instruction: String?
    let state: Phase
    let submittedAt: String?
    let updatedAt: String
}

struct BotMacInbox: Decodable {
    let destinations: [BotMacTarget]
}

struct BotMacReceipt: Decodable {
    let destination: BotMacTarget?
}

struct BotMacBrief: Equatable {
    var file = ""
    var instruction = ""
    var text: String { instruction.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func printable(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            switch $0.value {
            case 0...31, 127...159, 0x200b...0x200f, 0x202a...0x202e, 0x2066...0x2069: return true
            default: return false
            }
        }
    }

    static func validLabel(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.count <= 48
            && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.contains(where: { "/\\:".contains($0) }) && printable(text)
    }

    static let extensions: Set<String> = [
        "rs", "py", "ts", "tsx", "js", "jsx", "mjs", "swift", "css", "html", "go", "java", "kt", "rb",
        "cpp", "c", "h", "md", "txt", "vue", "svelte", "dart", "cs", "sql",
    ]

    static func validFile(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard relative.utf8.count <= 240, let leaf = parts.last,
              leaf.contains("."), let suffix = leaf.split(separator: ".").last,
              extensions.contains(suffix.lowercased()) else { return false }
        return parts.allSatisfy { part in
            guard let first = part.first, first != ".", first != "-", first != " ",
                  part.last != ".", part.last != " ", part.lowercased() != "node_modules" else { return false }
            return part.allSatisfy { $0.isLetter || $0.isNumber || " ._-".contains($0) }
        }
    }

    var valid: Bool {
        Self.validFile(file) && !text.isEmpty && text.utf8.count <= 4096
            && Self.printable(text.replacingOccurrences(of: "\r\n", with: "").replacingOccurrences(of: "\n", with: ""))
    }
}

enum BotMacAction {
    case submit(BotMacTarget, BotMacBrief)
    case cancel(String, String)
    case unregister(String)
    #if os(macOS) && SWIFT_PACKAGE
    case register(String, key: String)
    case poll(String, key: String)
    case advance(String, key: String, request: String, progress: Step)
    enum Step: String { case begin, ready, apply, done, discard, fail }
    #endif

    var fields: [String: Any] {
        switch self {
        case .submit(let target, let brief):
            return ["action": "submit", "destination_id": target.id, "file_name": brief.file,
                    "instruction": brief.text, "previous_id": target.requestId.map { $0 as Any } ?? NSNull()]
        case .cancel(let id, let request):
            return ["action": "cancel", "destination_id": id, "request_id": request]
        case .unregister(let id):
            return ["action": "unregister", "destination_id": id]
        #if os(macOS) && SWIFT_PACKAGE
        case .register(let label, let key):
            return ["action": "register", "label": label, "device_key": key]
        case .poll(let id, let key):
            return ["action": "poll", "destination_id": id, "device_key": key]
        case .advance(let id, let key, let request, let step):
            return ["action": "advance", "destination_id": id, "device_key": key,
                    "request_id": request, "progress": step.rawValue]
        #endif
        }
    }
}

/// Partition local registrations by issuer, signed-in subject, API origin and
/// tenant. Claims are only a local partition, never a substitute for server auth.
struct BotMacScope: Equatable {
    let storageKey: String
    let endpoint: URL

    init?(endpoint: URL, tenant: String?, accessToken: String?) {
        guard let tenant, !tenant.isEmpty,
              ["https://api.n1.tachy.one", "https://api.txcloud.app"].contains(endpoint.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
              let pieces = accessToken?.split(separator: "."), pieces.count == 3 else { return nil }
        var payload = pieces[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = claims["sub"] as? String, !sub.isEmpty, let issuer = claims["iss"] as? String, !issuer.isEmpty,
              let key = try? JSONEncoder().encode([issuer, sub, endpoint.absoluteString, tenant]) else { return nil }
        storageKey = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        self.endpoint = endpoint
    }
}

final class BotMacRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
