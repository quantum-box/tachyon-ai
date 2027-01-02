#if DEBUG
import CryptoKit
import Foundation

/// The phone's end of a connection that stays in memory.
final class PiRemotePipe: PiRemoteSocket, @unchecked Sendable {
    private let inbox = AsyncThrowingStream<PiRemoteFrame, Error>.makeStream()
    private lazy var frames = inbox.stream.makeAsyncIterator()
    private let deliver: @MainActor @Sendable (PiRemoteFrame) -> Void

    init(deliver: @escaping @MainActor @Sendable (PiRemoteFrame) -> Void) { self.deliver = deliver }

    func send(_ frame: PiRemoteFrame) async throws { await deliver(frame) }

    func receive() async throws -> PiRemoteFrame {
        guard let frame = try await frames.next() else { throw PiRemoteClosed() }
        return frame
    }

    func close() { end(PiRemoteClosed(code: 1000)) }
    func push(_ frame: PiRemoteFrame) { inbox.continuation.yield(frame) }
    func end(_ reason: PiRemoteClosed) { inbox.continuation.finish(throwing: reason) }
}

/// The server, the relay and a Mac running pi, for tests and for looking at the
/// screens. It does its own side of both handshakes. Never part of a release.
@MainActor
final class PiRemoteFakeMac {
    struct Request {
        let id: String
        let method: String
        let params: [String: Any]
    }

    struct Refusal: Error {
        let code: String
        var message = ""
    }

    let hostID = "rh_" + String(repeating: "a", count: 26)
    let label = "MacBook Pro"
    var key = Curve25519.KeyAgreement.PrivateKey()
    let secret = Data((0..<32).map { UInt8($0 &* 7 &+ 1) })
    var instance = "one"
    var enabled = true
    /// Whether the server knows this Mac already.
    var known = true
    /// Why no new session starts, or nil to start them.
    var createFailure: String?
    /// What another program on the Mac has open: a prompt goes on in a copy.
    var openElsewhere: Set<String> = []
    /// Why the relay refuses the next connections, or nil to accept them.
    var refusal: PiRemoteClosed?
    var silent = false
    /// Requests to these methods run, but their answers get lost.
    var losing: Set<String> = []
    /// So many times an opened session is answered with something else.
    var unreadable = 0
    /// Agrees to a pairing without waiting for `decide`.
    var agrees = false
    /// What the next device without a code meets: a Mac that lets it ask.
    var letsJoin = false
    /// Lets the app on the same computer in, once.
    var proof: String?

    private(set) var phones: [(id: String, key: String, label: String)] = []
    private(set) var requests: [Request] = []
    /// What really ran, without repeated ids.
    private(set) var ran: [String] = []
    private(set) var tickets = 0
    private(set) var digits: String?
    private(set) var pipe: PiRemotePipe?

    private var answered: [String: [String: Any]] = [:]
    private var phase = Phase.closed
    private var roles: [String: String?] = [:]
    private var assembler = PiRemoteFraming()

    /// A device without a code that has not shown its number yet.
    private var joining: (hash: Data, committed: String, number: Data)?

    private enum Phase {
        case closed
        case handshake(NoiseHandshake, pairing: Bool)
        case open(NoiseChannel, key: String, label: String)
    }

    // What the Mac is working on.
    var folders: [[String: Any]] = [["path": "/Users/me/git/pi-rs", "name": "pi-rs"]]
    var sessions: [[String: Any]] = []
    var items: [String: [[String: Any]]] = [:]
    var approvals: [String: [[String: Any]]] = [:]
    var epoch = "e1"
    private(set) var seq: Int64 = 0
    /// Events of the opened session that can still be repeated.
    private var log: [[String: Any]] = []
    private(set) var opened: String?
    /// The pages (MCP Apps) of tool results, by item.
    var pages: [String: [String: Any]] = [:]
    var diff = ""
    var notices = true
    var power: [String: Any]? = ["percent": 57, "plugged": false]
    /// By session. Nil for a Mac that does not know modes.
    var modes: [String: String]? = [:]
    var supportsAIReview = true
    var supportsModelChoice = true
    var supportsModeChoice = true
    var supportsArchive = true
    var supportsAllowAlways = true
    var supportsFolderAdd = true
    var supportsImages = true
    /// Agents of these sessions take no photos. "new" is for sessions that start.
    var textOnly: Set<String> = []
    var supportsUsage = true
    var rules: [[String: Any]] = []
    var usage: [String: Any] = [
        "checked_at": 1_799_000_000,
        "providers": [
            [
                "agent": "antigravity",
                "name": "Antigravity (Google AI)",
                "groups": [
                    [
                        "name": "Gemini Models",
                        "detail": "Gemini Neon, Gemini Carbon, Gemini Helium",
                        "windows": [
                            ["id": "gemini-5h", "window": "5h", "window_minutes": 300,
                             "remaining_percent": 92.0, "used_percent": 8.0, "resets_at": 1_799_014_400],
                            ["id": "gemini-weekly", "window": "weekly", "window_minutes": 10080,
                             "remaining_percent": 71.0, "used_percent": 29.0, "resets_at": 1_799_400_000],
                        ],
                    ],
                ],
            ],
            [
                "agent": "codex",
                "name": "Codex",
                "plan": "Pro",
                "groups": [
                    [
                        "name": "Codex",
                        "windows": [
                            ["id": "codex-primary", "window": "weekly", "window_minutes": 10080,
                             "remaining_percent": 40.0, "used_percent": 60.0, "resets_at": 1_799_371_675],
                        ],
                    ],
                ],
            ],
        ],
    ]
    var archived: Set<String> = []
    /// Where the phones take notices, by key.
    private(set) var tokens: [String: String] = [:]
    var models: [[String: Any]] = [["provider": "anthropic", "id": "claude-opus-5-6", "name": "Claude Opus 5.6"]]
    private static let usual = ["provider": "anthropic", "id": "claude-opus-5-6", "name": "Claude Opus 5.6"]
    /// Models chosen for new sessions, by session.
    private var chosen: [String: [String: Any]] = [:]
    /// What the server was given for the work of a Bot.
    private(set) var worked: [(job: String, text: String, id: String)] = []
    var workFailure: Error?
    /// Runs before the server answers.
    var whileWorking: (() -> Void)?
    /// Runs after a request was answered.
    var after: ((Request) -> Void)?

    var link: String {
        let text = secret.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "tachyon-ai://pi-remote?v=1&host=\(hostID)&key=\(key.publicKey.hex)&secret=\(text)"
    }

    // MARK: - Server

    func api(_ scope: String = "account") -> PiRemoteAPI {
        PiRemoteAPI(scope: scope, call: { [self] body in
            try JSONSerialization.data(withJSONObject: serve(body))
        }, work: { [self] job, body in
            worked.append((job, body["message"] as? String ?? "", body["request_id"] as? String ?? ""))
            whileWorking?()
            if let workFailure { throw workFailure }
        })
    }

    private var listed: [String: Any] {
        ["id": hostID, "label": label, "public_key": key.publicKey.hex, "last_connected_at": "2026-12-25T04:00:00.123456Z",
         "clients": phones.map { ["id": $0.id, "label": $0.label, "public_key": $0.key, "created_at": "2026-12-25T04:00:00Z",
                                    "notices": tokens[$0.key] != nil] }]
    }

    private func serve(_ body: [String: Any]?) throws -> [String: Any] {
        guard let body else { return ["enabled": enabled, "notices": notices, "hosts": known ? [listed] : []] }
        let missing = TachyonAPI.APIError.http(status: 404, code: nil, message: "")
        guard body["host_id"] as? String == hostID else { throw missing }
        switch body["action"] as? String {
        case "ticket":
            let key = body["public_key"] as? String
            guard key == nil || phones.contains(where: { $0.key == key }) else { throw missing }
            tickets += 1
            roles["ticket-\(tickets)"] = key
            return ["host": NSNull(), "ticket": ["ticket": "ticket-\(tickets)", "expires_at": "2026-12-25T04:01:00Z"]]
        case "subscribe":
            guard let key = body["public_key"] as? String, phones.contains(where: { $0.key == key }) else { throw missing }
            tokens[key] = body["push_token"] as? String
            return ["host": listed, "ticket": NSNull()]
        case "unpair":
            phones.removeAll { $0.id == body["client_id"] as? String }
            return ["host": listed, "ticket": NSNull()]
        default: throw TachyonAPI.APIError.http(status: 400, code: nil, message: "")
        }
    }

    // MARK: - Relay

    nonisolated var connect: PiRemoteConnect {
        { ticket in
            let box = PipeBox()
            let pipe = PiRemotePipe { frame in self.receive(frame, box.pipe) }
            box.pipe = pipe
            Task { @MainActor in self.accept(pipe, ticket) }
            return pipe
        }
    }

    private final class PipeBox: @unchecked Sendable { weak var pipe: PiRemotePipe? }

    private func accept(_ pipe: PiRemotePipe, _ ticket: String) {
        guard let role = roles.removeValue(forKey: ticket) else { return pipe.end(PiRemoteClosed(status: 401)) }
        if let refusal { return pipe.end(refusal) }
        self.pipe = pipe
        opened = nil
        assembler = PiRemoteFraming()
        let pattern: NoiseHandshake.Pattern
        if let role {
            guard let bytes = phones.first(where: { $0.key == role }).flatMap({ Self.bytes($0.key) }),
                  let phone = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes) else { return drop(4004) }
            pattern = .paired(peer: phone)
        } else {
            pattern = .pairing(secret: letsJoin ? Data(count: 32) : secret)
        }
        guard let noise = try? NoiseHandshake(pattern, initiator: false, own: key, prologue: PiRemoteWire.prologue) else { return }
        phase = .handshake(noise, pairing: role == nil)
        pipe.push(.text(#"{"type":"ready","expires":1}"#))
    }

    private static func bytes(_ hex: String) -> Data {
        let digits = Array(hex)
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...($0 + 1)]), radix: 16)! })
    }

    func drop(_ code: Int) {
        pipe?.end(PiRemoteClosed(code: code))
        pipe = nil
        phase = .closed
    }

    private func receive(_ frame: PiRemoteFrame, _ from: PiRemotePipe?) {
        guard let from, from === pipe else { return }
        switch frame {
        case .text("ping"): if !silent { from.push(.text("pong")) }
        case .text: drop(1008)
        case .data(let data):
            guard data.count <= PiRemoteFraming.maxFrame else { return drop(1008) }
            do { try read(data) } catch { drop(4004) }
        }
    }

    private func read(_ data: Data) throws {
        switch phase {
        case .closed: break
        case .handshake(var noise, let pairing):
            let introduction = try noise.read(data)
            if !noise.finished { pipe?.push(.data(try noise.write(pairing && letsJoin ? PiRemoteJoin.greeting : Data()))) }
            guard noise.finished else { return phase = .handshake(noise, pairing: pairing) }
            let (channel, hash) = try noise.finish()
            let said = try? JSONSerialization.jsonObject(with: introduction) as? [String: Any]
            let label = said?["label"] as? String
            phase = .open(channel, key: noise.peer!.hex, label: label ?? "")
            if pairing, let shown = said?["proof"] as? String {
                guard shown == proof else { return drop(4004) }
                proof = shown + "+"
                decide(true)
            } else if pairing, letsJoin {
                let number = PiRemoteJoin.number()
                joining = (hash, said?["commit"] as? String ?? "", number)
                send(["type": "join", "number": PiRemoteJoin.hex(number)])
            } else if pairing {
                digits = PiRemotePairing.digits(hash)
                if agrees { decide(true) }
            }
        case .open(var channel, let key, let label):
            let message = try assembler.join(channel.receiving.open(data))
            phase = .open(channel, key: key, label: label)
            if let asked = joining, let message {
                joining = nil
                let said = try JSONSerialization.jsonObject(with: message) as? [String: Any]
                guard let shown = (said?["number"] as? String).flatMap(PiRemoteJoin.bytes),
                      PiRemoteJoin.hex(PiRemoteJoin.commitment(shown)) == asked.committed else { return drop(4004) }
                digits = PiRemoteJoin.digits(asked.hash, device: shown, computer: asked.number)
                if agrees { decide(true) }
                return
            }
            if let message, let json = try JSONSerialization.jsonObject(with: message) as? [String: Any],
               let id = json["id"] as? String, let method = json["method"] as? String {
                handle(Request(id: id, method: method, params: json["params"] as? [String: Any] ?? [:]))
            }
        }
    }

    func send(_ json: [String: Any]) {
        guard case .open(var channel, let key, let label) = phase,
              let message = try? JSONSerialization.data(withJSONObject: json),
              let chunks = try? PiRemoteFraming.split(message) else { return }
        for chunk in chunks {
            if let sealed = try? channel.sending.seal(chunk) { pipe?.push(.data(sealed)) }
        }
        phase = .open(channel, key: key, label: label)
    }

    /// The owner's answer to the digits.
    func decide(_ agreed: Bool) {
        guard case .open(_, let key, let name) = phase else { return }
        if agreed { phones.append((id: "client-\(phones.count + 1)", key: key, label: name)) }
        send(agreed ? ["type": "paired", "label": label] : ["type": "refused"])
    }

    // MARK: - Agent

    private func handle(_ request: Request) {
        requests.append(request)
        if let answer = answered[request.id] { return send(answer) }
        ran.append(request.method)
        var answer: [String: Any]
        do {
            answer = ["id": request.id, "result": try result(request)]
        } catch {
            let refusal = error as? Refusal ?? Refusal(code: "failed")
            answer = ["id": request.id, "error": ["code": refusal.code, "message": refusal.message]]
        }
        answered[request.id] = answer
        if !losing.contains(request.method) { send(answer) }
        if request.method == "hello", let power { changePower(power) }
        after?(request)
    }

    /// A new process knows nothing of the requests before.
    func restart() {
        instance += "+"
        answered = [:]
        epoch += "+"
        log = []
        seq = 0
    }

    private func result(_ request: Request) throws -> [String: Any] {
        let id = request.params["session"] as? String ?? ""
        switch request.method {
        case "hello":
            var hello: [String: Any] = ["protocol": 1, "instance": instance, "label": label, "version": "1", "folders": folders]
            if supportsAIReview, modes != nil { hello["aiReview"] = true }
            if supportsModelChoice { hello["model_selection"] = true }
            if supportsModeChoice { hello["mode_selection"] = true }
            if supportsArchive { hello["session_archive"] = true }
            if supportsAllowAlways { hello["allow_always"] = true }
            if supportsFolderAdd { hello["folder_add"] = true }
            if supportsImages { hello["images"] = true }
            if supportsUsage { hello["usage"] = true }
            return hello
        case "sessions.list":
            let wanted = request.params["archived"] as? Bool == true
            return ["sessions": sessions.filter { archived.contains($0["id"] as? String ?? "") == wanted }]
        case "session.archive", "session.delete":
            guard supportsArchive, let index = sessions.firstIndex(where: { $0["id"] as? String == id }) else {
                throw Refusal(code: "not_found")
            }
            let deleting = request.method == "session.delete"
            let hiding = request.params["archived"] as? Bool ?? deleting
            guard !hiding || sessions[index]["state"] as? String == "idle",
                  !deleting || sessions[index]["in_terminal"] as? Bool != true else { throw Refusal(code: "busy") }
            if hiding && !deleting { archived.insert(id) } else { archived.remove(id) }
            if deleting { sessions.remove(at: index) }
            return [:]
        case "session.open":
            guard let session = sessions.first(where: { $0["id"] as? String == id }) else { throw Refusal(code: "not_found") }
            if unreadable > 0 {
                unreadable -= 1
                return [:]
            }
            if opened != id { opened = id }
            let known = (request.params["after"] as? NSNumber)?.int64Value
            let resumes = request.params["epoch"] as? String == epoch && known.map { $0 <= seq && seq - $0 <= Int64(log.count) } == true
            let mode = modes.map { $0[id] ?? (supportsAIReview ? "ai" : "auto") }
            return ["session": session, "epoch": epoch, "seq": seq, "reset": !resumes,
                    "items": resumes ? [] : items[id] ?? [],
                    "events": resumes ? log.filter { ($0["seq"] as! Int64) > known! }.map { $0["event"]! } : [],
                    "approvals": approvals[id] ?? [], "model": chosen[id] ?? Self.usual,
                    "mode": mode.map { $0 == "ai" ? "confirm" : $0 } ?? NSNull(), "aiReview": mode == "ai"]
        case "session.create", "session.createWithModel":
            if supportsModeChoice, request.params["mode"] as? String == "auto",
               request.params["verified"] as? Bool != true { throw Refusal(code: "invalid") }
            if let createFailure { throw Refusal(code: "failed", message: createFailure) }
            let photos = try images(request, in: "new")
            let new = "s\(sessions.count + 1)"
            var folder = request.params["folder"] as? String ?? ""
            let apart = request.params["worktree"] as? Bool == true
            if apart { folder += "/.claude/worktrees/task-1a2b3c4d" }
            var session = Self.session(new, request.params["text"] as? String ?? "", folder: folder)
            if apart {
                session["worktree"] = true
                session["folder_name"] = ((request.params["folder"] as? String ?? "") as NSString).lastPathComponent
            }
            sessions.insert(session, at: 0)
            if request.method == "session.createWithModel" {
                guard supportsModelChoice, let model = models.first(where: {
                    $0["provider"] as? String == request.params["provider"] as? String && $0["id"] as? String == request.params["id"] as? String
                }) else { throw Refusal(code: "model_unavailable") }
                chosen[new] = model
            }
            if supportsModeChoice { modes?[new] = request.params["mode"] as? String }
            items[new] = [["id": "u1", "kind": "user", "text": request.params["text"] as? String ?? "", "images": photos]]
            return ["session": new]
        case "session.prompt":
            let photos = try images(request, in: id)
            guard let id = request.params["session"] as? String, openElsewhere.contains(id) else { return ["queued": false] }
            guard request.params["fork"] as? Bool == true else { throw Refusal(code: "failed") }
            let copy = id + "-copy"
            sessions.insert(Self.session(copy, "続き", folder: "/Users/me/git/pi-rs"), at: 0)
            items[copy] = (items[id] ?? []) + [["id": "copied", "kind": "user", "text": request.params["text"] as? String ?? "", "images": photos]]
            return ["session": copy, "queued": false]
        case "session.abort", "session.close", "session.model": return [:]
        case "session.mode":
            let mode = request.params["mode"] as? String ?? ""
            guard modes != nil, mode == "confirm" ||
                    ((mode == "auto" || (mode == "ai" && supportsAIReview)) && request.params["verified"] as? Bool == true)
            else { throw Refusal(code: "invalid") }
            modes?[id] = mode
            emit(["type": "mode", "mode": mode == "ai" ? "confirm" : mode, "aiReview": mode == "ai"], in: id)
            return [:]
        case "folders.add":
            guard supportsFolderAdd, let path = request.params["folder"] as? String,
                  path.hasPrefix("/"), path != "/" else { throw Refusal(code: "invalid") }
            let name = (path as NSString).lastPathComponent
            if !folders.contains(where: { $0["path"] as? String == path }) {
                folders.insert(["path": path, "name": name], at: 0)
            }
            return ["folders": folders]
        case "models.list": return ["models": models, "current": Self.usual]
        case "models.forFolder":
            guard supportsModelChoice else { throw Refusal(code: "invalid") }
            return supportsModeChoice ? ["models": models, "current": Self.usual] : ["models": models, "signed_in": NSNull()]
        case "approval.answer":
            let approval = request.params["approval"] as? String
            guard approvals[id]?.contains(where: { $0["id"] as? String == approval }) == true else {
                throw Refusal(code: "not_found")
            }
            guard request.params["decision"] as? String == "deny" || request.params["verified"] as? Bool == true else {
                throw Refusal(code: "invalid")
            }
            if request.params["decision"] as? String == "allow_always",
               let asked = approvals[id]?.first(where: { $0["id"] as? String == approval }) {
                guard asked["can_allow_always"] as? Bool == true else { throw Refusal(code: "invalid") }
                rules.insert(["id": approval ?? "", "folder": asked["folder"] ?? "", "command": asked["detail"] ?? "",
                              "created_at": 0], at: 0)
            }
            approvals[id]?.removeAll { $0["id"] as? String == approval }
            return [:]
        case "rules.list": return ["rules": rules]
        case "usage.read":
            guard supportsUsage else { throw Refusal(code: "invalid") }
            return usage
        case "rules.remove":
            let count = rules.count
            rules.removeAll { $0["id"] as? String == request.params["rule"] as? String }
            guard rules.count < count else { throw Refusal(code: "not_found") }
            return [:]
        case "join.answer":
            guard let asking, request.params["join"] as? String == asking["id"] else { throw Refusal(code: "not_found") }
            if request.params["decision"] as? String == "allow" {
                guard request.params["verified"] as? Bool == true, request.params["code"] as? String == asking["code"] else {
                    throw Refusal(code: "invalid")
                }
            }
            joinAnswers.append(request.params["decision"] as? String ?? "")
            ask(nil)
            return [:]
        case "session.app":
            guard let page = pages[request.params["item"] as? String ?? ""] else { throw Refusal(code: "not_found") }
            switch request.params["action"] as? String {
            case "open": return page
            case "call" where request.params["confirmed"] as? Bool != true:
                return ["status": "confirmation_required", "tool_name": request.params["tool_name"] ?? ""]
            case "call", "read": return ["status": "result", "result": ["content": [[String: Any]]()]]
            default: throw Refusal(code: "invalid")
            }
        case "session.diff": return ["diff": diff, "truncated": false]
        default: throw Refusal(code: "invalid")
        }
    }

    /// What pi-remote checks of the photos of a message.
    private func images(_ request: Request, in session: String) throws -> [[String: Any]] {
        guard let photos = request.params["images"] else {
            guard !(request.params["text"] as? String ?? "").isEmpty else { throw Refusal(code: "invalid") }
            return []
        }
        guard supportsImages, let photos = photos as? [[String: Any]], !photos.isEmpty, photos.count <= 4,
              photos.allSatisfy({ ["image/jpeg", "image/png", "image/gif", "image/webp"].contains($0["mimeType"] as? String ?? "")
                  && Data(base64Encoded: $0["data"] as? String ?? "") != nil }) else { throw Refusal(code: "invalid") }
        if textOnly.contains(session) { throw Refusal(code: "unsupported", message: "this agent takes no images") }
        return photos
    }

    static func session(_ id: String, _ title: String, folder: String = "/Users/me/git/pi-rs", state: String = "idle",
                        terminal: Bool = false, ago: Double = 0) -> [String: Any] {
        ["id": id, "title": title, "folder": folder, "folder_name": (folder as NSString).lastPathComponent,
         "updated_at": (Date().timeIntervalSince1970 - ago) * 1000, "state": state, "in_terminal": terminal]
    }

    static func approval(_ id: String, detail: String = "rm -rf target", diff: String? = nil, complete: Bool = true,
                         session: Bool = false, always: Bool = false, reason: String? = nil, lasts: Double = 600) -> [String: Any] {
        ["id": id, "tool": diff == nil ? "bash" : "edit", "title": detail, "detail": detail,
         "diff": (diff as Any?) ?? NSNull(), "folder": "/Users/me/git/pi-rs", "complete": complete,
         "can_allow_session": session, "can_allow_always": always, "reason": (reason as Any?) ?? NSNull(), "expires_at": (Date().timeIntervalSince1970 + lasts) * 1000]
    }

    /// The request of a new device that the paired ones are told of.
    private(set) var asking: [String: String]?
    private(set) var joinAnswers: [String] = []

    func ask(_ join: [String: String]?) {
        asking = join
        send(["event": ["type": "join", "join": (join as Any?) ?? NSNull()]])
    }

    func changePower(_ power: [String: Any]?) {
        self.power = power
        send(["event": ["type": "power", "power": (power as Any?) ?? NSNull()]])
    }

    /// An event of a session. It also changes what opening the session again answers.
    func emit(_ event: [String: Any], in session: String, skipping: Int64 = 0) {
        seq += 1 + skipping
        let envelope: [String: Any] = ["event": event, "session": session, "epoch": epoch, "seq": seq]
        if skipping > 0 { log = [] }
        log.append(envelope)
        switch event["type"] as? String {
        case "item":
            guard let item = event["item"] as? [String: Any], let id = item["id"] as? String else { break }
            if let index = items[session]?.firstIndex(where: { $0["id"] as? String == id }) { items[session]![index] = item }
            else { items[session, default: []].append(item) }
        case "append":
            guard let index = items[session]?.firstIndex(where: { $0["id"] as? String == event["id"] as? String }) else { break }
            items[session]![index]["text"] = (items[session]![index]["text"] as? String ?? "") + (event["text"] as? String ?? "")
        case "state":
            if let index = sessions.firstIndex(where: { $0["id"] as? String == session }) { sessions[index]["state"] = event["state"] }
        case "approval":
            if let approval = event["approval"] as? [String: Any] { approvals[session, default: []].append(approval) }
        case "approval_done": approvals[session]?.removeAll { $0["id"] as? String == event["id"] as? String }
        default: break
        }
        if opened == session { send(envelope) }
    }
}
#endif
