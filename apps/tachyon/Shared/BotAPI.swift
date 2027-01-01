import Foundation

// A Bot has a definition. Memory, messages, read state and triggers belong to the reader.
struct BotInfo: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let instructions: String?
    let model: String?
    let visibility: String
    let canEdit: Bool
    var updatedAt: String?
}

struct BotDraft {
    var name = ""
    var description = ""
    var instructions = ""
    var model = ""
    var shared = false

    init(_ bot: BotInfo? = nil) {
        if let bot {
            name = bot.name
            description = bot.description
            instructions = bot.instructions ?? ""
            model = bot.model ?? ""
            shared = bot.visibility == "tenant"
        } else {
            name = "Tachyon Bot"
            description = "毎日の仕事を相談できる相手"
            instructions = """
                仕事の相談相手として、短く具体的に答えてください。
                メールやメモが貼られたら、要点、返事が必要かどうか、期限を先に伝えてください。
                返事が必要なときは、そのまま送れる下書きを付けてください。
                分からないことは推測で埋めず、1つだけ質問してください。
                """
        }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var validationError: String? {
        if trimmedName.isEmpty { return "名前を入力してください。" }
        if trimmedName.unicodeScalars.count > 120 { return "名前は120文字以内で入力してください。" }
        if description.unicodeScalars.count > 1024 { return "説明は1,024文字以内で入力してください。" }
        if instructions.utf8.count > 32 * 1024 { return "指示が長すぎます。32 KiB 以内にしてください。" }
        return nil
    }

    var fields: [String: Any] {
        ["name": trimmedName, "description": description, "instructions": instructions,
         "model": model, "visibility": shared ? "tenant" : "private"]
    }
}

struct BotList: Decodable {
    let bots: [BotInfo]
    let unread: [String]?
}

struct BotNotice: Decodable, Equatable {
    let id: String
    var read: Bool
    let rateable: Bool
    var rating: String?
}

struct BotPage: Decodable {
    let messages: [BotChunk]
    let start: String?
    let hasEarlier: Bool
    let answering: Bool
}

/// Decode only what can appear in a Bot's chat. In particular, tool arguments,
/// the text of tool results, reasoning, and events from other agents never reach a message row.
enum BotChunk: Decodable, Equatable {
    case user(String, id: String? = nil)
    /// `fieldRead`: the Bot wrote it after it read the person's Field data.
    case text(String, completion: Bool, notice: BotNotice?, fieldRead: Bool = false)
    case question(String, [String], fieldRead: Bool = false)
    case error(String)
    /// The page a connected service offers. Nothing else of a tool result is read.
    case app(McpAppView)
    case boundary, done, ignored

    private enum Key: String, CodingKey {
        case type, agent, text, result, message, options, notice, fieldRead, messageId, mcpApp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if c.contains(.agent), try !c.decodeNil(forKey: .agent) {
            self = .ignored
            return
        }
        let fieldRead = try c.decodeIfPresent(Bool.self, forKey: .fieldRead) ?? false
        switch try c.decode(String.self, forKey: .type) {
        case "user":
            self = .user(try c.decode(String.self, forKey: .text),
                         id: try c.decodeIfPresent(String.self, forKey: .messageId))
        case "say", "attempt_completion":
            let completion = try c.decode(String.self, forKey: .type) == "attempt_completion"
            self = .text(try c.decode(String.self, forKey: completion ? .result : .text),
                         completion: completion, notice: try c.decodeIfPresent(BotNotice.self, forKey: .notice), fieldRead: fieldRead)
        case "ask":
            self = .question(try c.decode(String.self, forKey: .text),
                             try c.decodeIfPresent([String].self, forKey: .options) ?? [], fieldRead: fieldRead)
        case "error":
            self = .error(try c.decodeIfPresent(String.self, forKey: .message) ?? "返答を完了できませんでした。")
        case "tool_call", "usage": self = .boundary
        case "tool_result":
            self = try c.decodeIfPresent(McpAppView.self, forKey: .mcpApp).map { .app($0) } ?? .ignored
        case "done": self = .done
        default: self = .ignored
        }
    }
}

/// A server that predates this control omits the key. A null value keeps
/// the holder's prior per-route settings and has not authorized the model.
enum BotMailAccess: Decodable, Equatable {
    case unsupported, inherited, blocked, allowed

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .inherited }
        else { self = try c.decode(Bool.self) ? .allowed : .blocked }
    }
}

private extension KeyedDecodingContainer {
    func decode(_ type: BotMailAccess.Type, forKey key: Key) throws -> BotMailAccess {
        guard contains(key) else { return .unsupported }
        return try decodeIfPresent(type, forKey: key) ?? .inherited
    }
}

struct BotTriggers: Decodable, Equatable {
    let mailAllowed: BotMailAccess
    let mailEnabled: Bool
    let mailAvailable: Bool
    let pausedAt: String?
    let pausedUntil: String?
    let scheduleAvailable: Bool
    let schedule: BotSchedule?
    let followUps: [BotFollowUp]
    let lastCheckedAt: String?
    let lastCheckItems: Int
    let lastNotifiedAt: String?

    var paused: Bool { pausedAt != nil }
    var canCheckMail: Bool { mailAvailable && mailAllowed != .blocked }
    var hasActivity: Bool { schedule != nil || mailEnabled || !followUps.isEmpty }
}

struct BotSchedule: Decodable, Equatable {
    let cron: String
    let timezone: String
    let task: String
    let readsMail: Bool
    var nextAt: String?

    var fields: [String: Any] {
        ["cron": cron, "timezone": timezone, "task": task, "reads_mail": readsMail]
    }
}

struct BotFollowUp: Identifiable, Decodable, Equatable {
    let id: String
    let dueAt: String
    let reason: String
}

struct BotMemory: Identifiable, Decodable, Equatable {
    let id: String
    let text: String
    var createdAt: String?
}

enum BotChange {
    case mail(Bool)
    case mailAccess(Bool)
    case pause(Bool)
    case schedule(BotSchedule)
    case clearSchedule
    case cancelFollowUp(String)
}

/// One authenticated transport per account and tenant. No client-side tools, project
/// context, credentials of other providers or regular agent session IDs are sent.
@MainActor
struct BotAPI {
    let session: URLSession
    var console: BotConsole? = nil
    var macScope: BotMacScope? = nil
    var canPreviewHistory: () -> Bool = { false }
    let request: (String, String, [String: String], [String: Any]?) async throws -> URLRequest

    private static let root = "v1/ai/bots"

    private static func path(_ parts: [String], root: String = BotAPI.root) throws -> String {
        guard parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        }) else { throw TachyonAPI.APIError.badResponse }
        return ([root] + parts).joined(separator: "/")
    }

    static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: data) }
        catch { throw TachyonAPI.APIError.badResponse }
    }

    /// How long one attempt of a read may stay silent. A read normally takes under a
    /// second; the session's own limit is sized for a quiet agent turn and is far longer.
    static let readTimeouts: [TimeInterval] = [8, 15]

    /// A read whose connection stalls or drops is tried once more. A write never is.
    @discardableResult
    private func call(_ method: String, _ parts: [String] = [], query: [String: String] = [:],
                      body: [String: Any]? = nil, root: String = BotAPI.root) async throws -> Data {
        guard method == "GET" else {
            return try await attempt(method, parts, query: query, body: body, root: root, timeout: nil)
        }
        for timeout in Self.readTimeouts.dropLast() {
            do {
                return try await attempt(method, parts, query: query, body: body, root: root, timeout: timeout)
            } catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
                try Task.checkCancellation()
            }
        }
        return try await attempt(method, parts, query: query, body: body, root: root, timeout: Self.readTimeouts.last)
    }

    private func attempt(_ method: String, _ parts: [String], query: [String: String],
                         body: [String: Any]?, root: String, timeout: TimeInterval?) async throws -> Data {
        var req = try await request(method, Self.path(parts, root: root), query, body)
        if let timeout { req.timeoutInterval = timeout }
        // Only a fresh history response can enable actions on a preview.
        if parts.last == "messages" { req.cachePolicy = .reloadIgnoringLocalCacheData }
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        try TachyonAPI.check(response, data)
        return data
    }

    func list() async throws -> BotList {
        try Self.decode(await call("GET"))
    }

    func save(_ draft: BotDraft, editing id: String?) async throws -> BotInfo {
        if let id {
            return try Self.decode(await call("PATCH", [id], body: draft.fields))
        }
        return try Self.decode(await call("POST", body: draft.fields))
    }

    func delete(_ id: String) async throws {
        try await call("DELETE", [id])
    }

    func history(_ id: String, from: String? = nil, before: String? = nil) async throws -> BotPage {
        guard from == nil || before == nil else { throw TachyonAPI.APIError.badResponse }
        var query = ["limit": "30"]
        if let from { query = ["from": from] }
        if let before { query["before"] = before }
        return try Self.decode(await call("GET", [id, "messages"], query: query))
    }

    /// A dropped connection does not cancel a server-side turn. Never replay this POST.
    func send(_ text: String, to id: String, accepted: () -> Void, receive: (BotChunk) -> Void) async throws {
        var req = try await request("POST", Self.path([id, "messages"]), [:], ["message": text])
        try Task.checkCancellation()
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes.prefix(8192) { data.append(byte) }
            try TachyonAPI.check(response, data)
            throw TachyonAPI.APIError.badResponse
        }
        try Task.checkCancellation()
        accepted()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            // The Bot endpoint emits one JSON object per data line; comments are heartbeats.
            guard line.hasPrefix("data:") else { continue }
            let chunk: BotChunk = try Self.decode(Data(line.dropFirst(5).utf8))
            if chunk == .done { return }
            receive(chunk)
        }
        throw URLError(.networkConnectionLost)
    }

    func markRead(_ id: String, through notice: String) async throws {
        try await call("POST", [id, "read"], body: ["notice_id": notice])
    }

    func rate(_ id: String, notice: String, rating: String?) async throws {
        try await call("PUT", [id, "notices", notice, "rating"], body: ["rating": (rating as Any?) ?? NSNull()])
    }

    func triggers(_ id: String) async throws -> BotTriggers {
        try Self.decode(await call("GET", [id, "triggers"]))
    }

    func change(_ id: String, _ change: BotChange) async throws -> BotTriggers {
        switch change {
        case .mailAccess(let allowed):
            let result: BotTriggers = try Self.decode(await call(
                "PATCH", [id, "triggers"], body: ["mail_allowed": allowed]
            ))
            guard result.mailAllowed == (allowed ? .allowed : .blocked) else {
                throw TachyonAPI.APIError.badResponse
            }
            return result
        case .mail(let enabled):
            return try Self.decode(await call("PATCH", [id, "triggers"], body: ["mail_enabled": enabled]))
        case .pause(let paused):
            return try Self.decode(await call("PATCH", [id, "triggers"], body: ["paused": paused]))
        case .schedule(let schedule):
            return try Self.decode(await call("PUT", [id, "schedule"], body: schedule.fields))
        case .clearSchedule:
            return try Self.decode(await call("DELETE", [id, "schedule"]))
        case .cancelFollowUp(let followUp):
            return try Self.decode(await call("DELETE", [id, "follow-ups", followUp]))
        }
    }

    func developments(_ id: String) async throws -> BotDevelopmentList {
        try Self.decode(await call("GET", [id, "work"]))
    }

    func developmentJob(_ id: String) async throws -> BotDevelopmentJob {
        try Self.decode(await call("GET", [id], root: "v1/agent/coding-jobs"))
    }

    func macRequests(_ id: String) async throws -> [BotMacTarget] {
        let inbox: BotMacInbox = try Self.decode(await macData(id, body: nil))
        return inbox.destinations
    }

    func manageMac(_ id: String, _ action: BotMacAction) async throws -> BotMacTarget? {
        let receipt: BotMacReceipt = try Self.decode(await macData(id, body: action.fields))
        return receipt.destination
    }

    private func macData(_ id: String, body: [String: Any]?) async throws -> Data {
        var req = try await request(body == nil ? "GET" : "POST", Self.path([id, "mac-requests"]), [:], body)
        if body?["device_key"] != nil {
            guard let scope = macScope, req.url?.scheme == "https", req.url?.host == scope.endpoint.host,
                  req.url?.port == nil, req.url?.user == nil, req.url?.password == nil else {
                throw TachyonAPI.APIError.badResponse
            }
        }
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await session.data(for: req, delegate: BotMacRedirectGuard())
        try Task.checkCancellation()
        try TachyonAPI.check(response, data)
        return data
    }

    func friends(_ id: String, selected: String?) async throws -> BotFriendInbox {
        let query = selected.map { ["friendship_id": $0] } ?? [:]
        return try Self.decode(await call("GET", [id, "friends"], query: query))
    }

    func friendCandidates(_ id: String) async throws -> BotFriendCandidates {
        try Self.decode(await call("GET", [id, "friends", "candidates"]))
    }

    func manageFriends(_ id: String, _ action: BotFriendAction) async throws -> BotFriendReceipt {
        try Self.decode(await call("POST", [id, "friends"], body: action.fields))
    }

    /// What the page of a tool result asks of its own server.
    func operateApp(_ id: String, app: String, _ body: [String: Any]) async throws -> Data {
        try await call("POST", [id, "mcp-apps", app], body: body)
    }

    func memories(_ id: String) async throws -> [BotMemory] {
        struct Result: Decodable { let memories: [BotMemory] }
        let result: Result = try Self.decode(await call("GET", [id, "memories"]))
        return result.memories
    }

    func forget(_ id: String, memory: String) async throws {
        try await call("DELETE", [id, "memories", memory])
    }
}
