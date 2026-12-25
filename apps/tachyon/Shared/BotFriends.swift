import Foundation
import Observation

extension BotInfo {
    var isPrivateOwner: Bool { canEdit && visibility == "private" }
    var canHaveFriends: Bool { isPrivateOwner }
}

struct BotFriend: Identifiable, Decodable, Equatable {
    enum Status: String, Decodable { case incoming, outgoing, accepted }

    let id: String
    let status: Status
    let peerBotId: String
    let peerName: String?
    let peerOwnerId: String?
    let pendingQuestions: Int
    let latestAt: String

    var displayName: String { peerName ?? peerBotId }
}

struct BotExchange: Identifiable, Decodable, Equatable {
    enum Outcome: String, Decodable { case pending, answered, declined, automatic }

    let id: String
    let sentByMe: Bool
    let question: String
    let outcome: Outcome
    private let answer: String?
    private let allowRepeat: Bool?
    let createdAt: String
    let resolvedAt: String?

    var canAnswer: Bool { !sentByMe && outcome == .pending }
    var repeats: Bool { !sentByMe && outcome == .answered && allowRepeat == true }
    var delivered: String? { outcome == .answered || outcome == .automatic ? answer : nil }
}

struct BotFriendInbox: Decodable {
    let friends: [BotFriend]
    let exchanges: [BotExchange]
}

/// A colleague's private Bot that could receive a friend request.
struct BotFriendCandidate: Identifiable, Decodable, Equatable {
    let botId: String
    let botName: String
    let ownerName: String

    var id: String { botId }
}

/// `enabled` is false while the organization offers no candidates.
struct BotFriendCandidates: Decodable {
    let enabled: Bool
    let candidates: [BotFriendCandidate]
}

struct BotFriendReceipt: Decodable {
    let friendshipId: String
    let exchangeId: String?
}

enum BotFriendAction {
    case invite(String)
    case accept(String)
    case remove(String)
    case ask(String, request: UUID, question: String)
    case answer(String, exchange: String, answer: String, repeatAnswer: Bool)
    case decline(String, exchange: String)
    case revoke(String, exchange: String)

    var fields: [String: Any] {
        switch self {
        case .invite(let peer):
            return ["action": "invite", "peer_bot_id": peer]
        case .accept(let id):
            return ["action": "accept", "friendship_id": id]
        case .remove(let id):
            return ["action": "remove", "friendship_id": id]
        case .ask(let id, let request, let question):
            return ["action": "ask", "friendship_id": id, "question": question,
                    "request_id": request.uuidString.replacingOccurrences(of: "-", with: "").lowercased()]
        case .answer(let id, let exchange, let answer, let repeatAnswer):
            return ["action": "answer", "friendship_id": id, "exchange_id": exchange,
                    "answer": answer, "allow_repeat": repeatAnswer]
        case .decline(let id, let exchange):
            return ["action": "decline", "friendship_id": id, "exchange_id": exchange]
        case .revoke(let id, let exchange):
            return ["action": "revoke", "friendship_id": id, "exchange_id": exchange]
        }
    }
}

struct BotFriendDraft {
    private(set) var request = UUID()
    var text = "" {
        didSet {
            if !text.utf8.elementsEqual(oldValue.utf8) { request = UUID() }
        }
    }
    var repeatAnswer = false
    var body: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool { (1...2048).contains(body.utf8.count) }
}

/// This inbox has no reference to the personal message stream, memory, email
/// or agent tools. A peer's question is plain text, never a prompt.
@MainActor
@Observable
final class BotFriends {
    let botID: String
    private let api: BotAPI
    private(set) var friends: [BotFriend] = []
    private(set) var exchanges: [BotExchange] = []
    /// Nil while candidates are off or could not be read: entry by ID stays.
    private(set) var candidates: [BotFriendCandidate]?
    private(set) var selected: String?
    private(set) var loaded = false
    private(set) var unavailable = false
    private(set) var busy = false
    private(set) var error: String?
    private var revision = 0
    private var active = true

    init(bot: BotInfo, api: BotAPI) {
        botID = bot.id
        self.api = api
        active = bot.canHaveFriends
    }

    var friend: BotFriend? { friends.first { $0.id == selected && $0.status == .accepted } }
    /// Candidates with no request or friendship yet.
    var invitable: [BotFriendCandidate]? {
        candidates?.filter { candidate in !friends.contains { $0.peerBotId == candidate.botId } }
    }
    func candidate(_ friend: BotFriend) -> BotFriendCandidate? {
        candidates?.first { $0.botId == friend.peerBotId }
    }
    func name(_ friend: BotFriend) -> String {
        candidate(friend)?.ownerName ?? friend.displayName
    }
    var waiting: Int {
        friends.reduce(0) { $0 + ($1.status == .incoming ? 1 : $1.pendingQuestions) }
    }

    func invalidate() {
        active = false
        reset()
    }

    private func reset() {
        revision += 1
        selected = nil
        friends = []
        exchanges = []
        candidates = nil
        loaded = false
    }

    func select(_ id: String?) async {
        guard active, !busy else { return }
        if let id, !friends.contains(where: { $0.id == id && $0.status == .accepted }) { return }
        selected = id
        exchanges = []
        await refresh()
    }

    /// Read when the list is opened or reloaded, never by the list's poll:
    /// the server asks about each colleague.
    func loadCandidates() async {
        guard active else { return }
        let found = try? await api.friendCandidates(botID)
        guard active, !Task.isCancelled else { return }
        candidates = found?.enabled == true ? found?.candidates : nil
    }

    func refresh() async {
        guard active, !busy else { return }
        revision += 1
        let current = revision
        let id = selected
        do {
            let inbox = try await api.friends(botID, selected: id)
            guard current == revision, active else { return }
            friends = inbox.friends
            if id != nil && friend == nil { selected = nil }
            exchanges = friend == nil ? [] : inbox.exchanges
            unavailable = false
            loaded = true
            error = nil
        } catch {
            guard active, current == revision, !Task.isCancelled else { return }
            if case TachyonAPI.APIError.http(let code, _, _) = error, [401, 403, 404].contains(code) {
                reset()
                if code == 404 && id != nil {
                    await refresh()
                    if loaded { self.error = "この友達とのやり取りは終了しました。" }
                    return
                }
                unavailable = code == 404
            }
            self.error = unavailable ? "この環境では Bot の友達機能はまだ利用できません。" : Self.message(error)
        }
    }

    /// Mutation success and refresh success are distinct. A failed refresh
    /// must not prompt the owner to resend a question that already went out.
    @discardableResult
    func send(_ action: BotFriendAction) async -> Bool {
        guard active, loaded, !busy, !unavailable else { return false }
        busy = true
        revision += 1
        error = nil
        do {
            _ = try await api.manageFriends(botID, action)
            busy = false
            guard active else { return false }
            if case .remove(let id) = action, selected == id {
                selected = nil
                exchanges = []
            }
            await refresh()
            return true
        } catch {
            busy = false
            guard active else { return false }
            if case TachyonAPI.APIError.http(let code, _, _) = error, [401, 403, 404, 409].contains(code) {
                await refresh()
            }
            self.error = Self.message(error)
            return false
        }
    }

    private static func message(_ error: Error) -> String {
        if case TachyonAPI.APIError.http(let code, _, _) = error {
            switch code {
            case 400, 422: return "Bot ID や入力した文章を確認してください。"
            case 404: return "相手の Bot ID と所属先、友達の状態を確認してください。"
            case 409: return "登録済みか、件数の上限に達しています。依頼と自動回答の一覧を確認してください。"
            default: break
            }
        }
        return BotLibrary.message(error)
    }
}
