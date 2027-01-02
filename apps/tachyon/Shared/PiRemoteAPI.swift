import CryptoKit
import Foundation

/// A Mac that serves the signed-in person, as the server lists it.
struct PiRemoteHost: Decodable, Equatable, Identifiable {
    struct Client: Decodable, Equatable {
        let id: String
        let publicKey: String
        /// Whether this phone takes notices. Nil from an older server.
        let notices: Bool?
    }

    let id: String
    let label: String
    /// Only a start for joining: the digits on both devices decide whether it is right.
    let publicKey: String?
    let lastConnectedAt: String?
    let clients: [Client]

    @MainActor var lastConnected: Date? { lastConnectedAt.flatMap(TachyonAPI.parseDate) }
}

struct PiRemoteHosts: Decodable, Equatable {
    let enabled: Bool
    /// Whether the server can send notices. Nil from an older one.
    let notices: Bool?
    let hosts: [PiRemoteHost]
}

/// Which devices belong to whom. Of the conversations, only what the person
/// adds to the work of a Bot goes through here.
@MainActor
struct PiRemoteAPI {
    static let path = "v1/ai/remote-hosts"

    /// Separates what is stored on this device by account and tenant.
    let scope: String
    /// GET without a body, POST with one.
    let call: ([String: Any]?) async throws -> Data
    /// Hands a message to the work of a Bot, by the job it started with.
    var work: ((_ job: String, _ body: [String: Any]) async throws -> Void)? = nil

    func hosts() async throws -> PiRemoteHosts {
        try BotAPI.decode(await call(nil))
    }

    /// Works once, for 60 seconds. A phone that is not paired yet has no key to name.
    func ticket(host: String, publicKey: String?) async throws -> String {
        struct Receipt: Decodable {
            struct Ticket: Decodable { let ticket: String }
            let ticket: Ticket?
        }
        var body = ["action": "ticket", "host_id": host, "role": publicKey == nil ? "pairing" : "client"]
        if let publicKey { body["public_key"] = publicKey }
        let receipt: Receipt = try BotAPI.decode(await call(body))
        guard let ticket = receipt.ticket?.ticket, !ticket.isEmpty else { throw TachyonAPI.APIError.badResponse }
        return ticket
    }

    /// Without a token, this phone gets no more notices of that Mac.
    func subscribe(host: String, publicKey: String, token: String?) async throws {
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        _ = try await call(["action": "subscribe", "host_id": host, "public_key": publicKey,
                            "push_token": token ?? NSNull(), "sandbox": sandbox])
    }

    /// The server starts nothing twice for the same `id`.
    func continueWork(job: String, text: String, id: String) async throws {
        guard let work, job.wholeMatch(of: #/[0-9A-Za-z_-]+/#) != nil else { throw TachyonAPI.APIError.badResponse }
        try await work(job, ["message": text, "request_id": id])
    }

    func unpair(host: String, client: String) async throws {
        _ = try await call(["action": "unpair", "host_id": host, "client_id": client])
    }
}

/// What the QR code of `pi-remote pair` says.
struct PiRemoteLink: Equatable {
    enum Failure: Error, Equatable { case invalid, version }

    let host: String
    let key: Data
    let secret: Data
    /// No code was read: a device that is already paired lets this one in.
    let joins: Bool

    /// Nil if the server does not say which key the computer has.
    init?(joining host: PiRemoteHost) {
        guard host.id.wholeMatch(of: #/rh_[a-z0-9]{26}/#) != nil,
              let key = host.publicKey.flatMap(Self.publicKey) else { return nil }
        self.host = host.id
        self.key = key
        secret = Data(count: 32)
        joins = true
    }

    init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 512, text.utf8.allSatisfy({ (0x21...0x7e).contains($0) }), !text.contains("%"),
              let parts = URLComponents(string: text),
              parts.scheme == "tachyon-ai", parts.host == "pi-remote", parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems else { throw Failure.invalid }
        let values = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        // Another reader of the same code could pick the other value of a repeated name.
        guard values.count == items.count, let version = values["v"], !version.isEmpty,
              version.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { throw Failure.invalid }
        guard version == "1" else { throw Failure.version }
        guard Set(values.keys) == ["v", "host", "key", "secret"],
              let host = values["host"], host.wholeMatch(of: #/rh_[a-z0-9]{26}/#) != nil,
              let key = values["key"].flatMap(Self.publicKey),
              let secret = values["secret"].flatMap(Self.secret) else { throw Failure.invalid }
        self.host = host
        self.key = key
        self.secret = secret
        joins = false
    }

    private static func publicKey(_ hex: String) -> Data? {
        let digits = hex.utf8.compactMap { digit -> UInt8? in
            switch digit {
            case 0x30...0x39: digit - 0x30
            case 0x61...0x66: digit - 0x61 + 10
            default: nil
            }
        }
        guard hex.utf8.count == 64, digits.count == 64, digits.contains(where: { $0 != 0 }) else { return nil }
        return Data(stride(from: 0, to: 64, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
    }

    private static func secret(_ text: String) -> Data? {
        let text = text.count == 44 && text.hasSuffix("=") ? String(text.dropLast()) : text
        guard text.count == 43, !text.contains(where: { "+/=".contains($0) }) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
        guard let data = Data(base64Encoded: standard), data.count == 32,
              data.base64EncodedString() == standard else { return nil }
        return data
    }
}

/// The digits of a device that comes without a code. See `PROTOCOL.md` of pi-remote.
///
/// This device commits to a number, and shows it only after it has the computer's.
/// Whoever stands between the two then can't make both show the same digits.
enum PiRemoteJoin {
    private static let tag = Data("pi-remote-join-v1".utf8)
    static let greeting = Data(#"{"join":1}"#.utf8)

    static func greets(_ said: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: said) as? [String: Any])?["join"] as? Int == 1
    }

    static func number() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func commitment(_ number: Data) -> Data { Data(SHA256.hash(data: tag + number)) }

    static func digits(_ hash: Data, device: Data, computer: Data) -> String {
        PiRemotePairing.digits(Data(SHA256.hash(data: tag + hash + device + computer)))
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// A number of the other side: 32 bytes as lowercase hexadecimal digits.
    static func bytes(_ hex: String) -> Data? {
        guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        let digits = Array(hex)
        return Data(stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(digits[$0...($0 + 1)]), radix: 16) })
    }
}

/// A device that asks a paired one to let it in.
struct PiRemoteJoinRequest: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let code: String

    var spaced: String { code.prefix(3) + " " + code.suffix(3) }
}

/// What a computer leaves for the app that runs on it. The proof stands in for the
/// owner's answer to the digits, and works once.
struct PiRemoteOffer: Equatable {
    let link: PiRemoteLink
    let proof: String

    init(link: PiRemoteLink, proof: String) {
        self.link = link
        self.proof = proof
    }

    init?(_ data: Data) {
        struct File: Decodable {
            let v: Int
            let link: String
            let proof: String
        }
        guard data.count <= 4096, let file = try? JSONDecoder().decode(File.self, from: data), file.v == 1,
              let link = try? PiRemoteLink(file.link), !file.proof.isEmpty else { return nil }
        self.init(link: link, proof: file.proof)
    }
}

extension Curve25519.KeyAgreement.PublicKey {
    /// The form in which the server and the QR code carry a key.
    var hex: String { rawRepresentation.map { String(format: "%02x", $0) }.joined() }
}
