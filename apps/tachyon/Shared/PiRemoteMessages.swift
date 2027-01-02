import Foundation

/// An opaque value of the Mac that is only compared or sent back.
enum PiRemoteToken: Codable, Equatable, Sendable {
    case text(String)
    case number(Int64)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) { self = .text(text) }
        else { self = .number(try c.decode(Int64.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let text): try c.encode(text)
        case .number(let number): try c.encode(number)
        }
    }

    var json: Any {
        switch self {
        case .text(let text): text
        case .number(let number): number
        }
    }
}

struct PiRemoteFolder: Decodable, Hashable, Sendable {
    let path: String
    let name: String
    /// A session can start in a new worktree of its repository. Nil without one, or from an older computer.
    var newWorktree: Bool?

    /// The path as people write it: `~` for the home folder.
    var shortPath: String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0].isEmpty, parts[1] == "Users" || parts[1] == "home" else { return path }
        return (["~"] + parts.dropFirst(3)).joined(separator: "/")
    }

    /// The repository that this folder is a working copy of, which agents make in numbers.
    var copyOf: String? {
        guard let range = path.range(of: "/.claude/worktrees/") else { return nil }
        return path[..<range.lowerBound].split(separator: "/").last.map(String.init)
    }

    func matches(_ search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { path.localizedCaseInsensitiveContains($0) || name.localizedCaseInsensitiveContains($0) }
    }
}

struct PiRemoteHello: Decodable, Sendable {
    let `protocol`: Int
    let instance: PiRemoteToken
    let folders: [PiRemoteFolder]
    let aiReview: Bool?
    /// The model can be chosen before a session starts.
    let modelSelection: Bool?
    /// The mode too.
    let modeSelection: Bool?
    /// Sessions can be archived and deleted.
    let sessionArchive: Bool?
    /// Commands can be allowed for good, listed and removed.
    let allowAlways: Bool?
    /// A folder of the Mac can be added from the app.
    let folderAdd: Bool?
    /// Photos can go with a message.
    let images: Bool?
    /// Account quota usage of installed agents can be queried.
    let usage: Bool?
}

struct PiRemoteUsage: Decodable, Equatable, Sendable {
    let checkedAt: Int64?
    let providers: [PiRemoteProviderUsage]

    var checkedDate: Date? { checkedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
}

struct PiRemoteProviderUsage: Decodable, Equatable, Identifiable, Sendable {
    let agent: String
    let name: String
    let plan: String?
    let groups: [PiRemoteUsageGroup]
    let credits: PiRemoteUsageCredits?
    let note: String?

    var id: String { agent }
    var workAgent: WorkAgent? { WorkAgent(agent) }
}

struct PiRemoteUsageGroup: Decodable, Equatable, Identifiable, Sendable {
    let name: String
    let detail: String?
    let windows: [PiRemoteUsageWindow]

    var id: String { name }
}

struct PiRemoteUsageWindow: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let window: String
    let windowMinutes: Int?
    let remainingPercent: Double
    let usedPercent: Double
    let resetsAt: Int64?

    var resetDate: Date? { resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }

    var label: String {
        switch window {
        case "5h": return "5時間枠"
        case "weekly": return "週間枠"
        case "daily": return "日次枠"
        default:
            if let minutes = windowMinutes {
                if minutes >= 1440, minutes % 1440 == 0 { return "\(minutes / 1440)日枠" }
                if minutes >= 60, minutes % 60 == 0 { return "\(minutes / 60)時間枠" }
                return "\(minutes)分枠"
            }
            return window
        }
    }

    var remainingText: String {
        let rounded = Int(remainingPercent.rounded())
        return "残り \(rounded)%"
    }
}

struct PiRemoteUsageCredits: Decodable, Equatable, Sendable {
    let hasCredits: Bool
    let unlimited: Bool
    let balance: String?

    var summary: String? {
        if unlimited { return "クレジット: 無制限" }
        if hasCredits, let balance, !balance.isEmpty { return "クレジット残高: \(balance)" }
        return nil
    }
}

struct PiRemotePower: Decodable, Equatable, Sendable {
    let percent: Int
    /// On the power adapter, whether it still charges or is full.
    let plugged: Bool

    var low: Bool { percent <= 20 && !plugged }

    var symbol: String {
        if plugged { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var spoken: String { "コンピュータの電池 \(percent)パーセント、\(plugged ? "電源に接続中" : "電池で動作中")" }
}

struct PiRemoteModel: Codable, Hashable, Sendable {
    let provider: String
    let id: String
    var name: String?

    func same(as other: PiRemoteModel?) -> Bool { provider == other?.provider && id == other?.id }

    /// An agent offers its models under its own name. pi-rs has those of every other provider.
    var agent: WorkAgent { WorkAgent(provider) ?? .pi }
}

struct PiRemoteModels: Decodable, Sendable {
    let models: [PiRemoteModel]
    let current: PiRemoteModel?
    /// Some providers could not be asked, so the list is not whole.
    var otherUnavailable: Bool?

    func of(_ agent: WorkAgent) -> [PiRemoteModel] { models.filter { $0.agent == agent } }

    /// What the list of a new session offers. Antigravity's sign-in only works in its own program, so pi-rs
    /// has none of its models. They come in the list of pi-rs too, and choosing one changes the agent.
    func offered(for agent: WorkAgent) -> [PiRemoteModel] {
        agent == .pi ? of(.pi) + of(.antigravity) : of(agent)
    }

    /// What a new session with this agent uses until another is chosen.
    func usual(_ agent: WorkAgent) -> PiRemoteModel? { agent == .pi ? current : of(agent).first }
}

struct PiRemoteDiff: Decodable, Equatable, Sendable {
    let diff: String
    let truncated: Bool
}

struct PiRemoteSession: Decodable, Equatable, Identifiable, Sendable {
    enum State: String, Decodable, Sendable {
        case idle, running, waiting

        init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle
        }
    }

    let id: String
    let title: String
    let folder: String
    let folderName: String
    /// `owner/name`, empty without one. Nil from an older computer, or when the folder is gone.
    var repository: String?
    /// It works in a worktree of the repository. `folderName` is then the repository's name.
    var worktree: Bool?
    let updatedAt: Double
    var state: State
    let inTerminal: Bool
    /// Work that a Tachyon Bot asked the Mac to do. The server takes what continues it.
    var bot: Bot?
    /// Left out for pi-rs.
    var agent: String?

    struct Bot: Decodable, Equatable, Sendable {
        /// The job it started with. Nil from a Mac before 0.6.5.
        let job: String?
        let pullRequest: String?

        var link: URL? {
            pullRequest.flatMap(URL.init).flatMap { $0.scheme == "https" && $0.host() == "github.com" ? $0 : nil }
        }
    }

    var updated: Date { Date(timeIntervalSince1970: updatedAt / 1000) }
}

struct PiRemoteItem: Decodable, Equatable, Identifiable, Sendable {
    struct Tool: Equatable, Sendable {
        enum Status: String, Sendable { case running, done, failed, denied }

        var name: String
        var title: String
        var status: Status
        var output: String
        var diff: String?
        /// The MCP server whose page shows the result.
        var app: String?
    }

    enum Content: Equatable, Sendable {
        case user(String)
        case assistant(String, done: Bool)
        case tool(Tool)
        case notice(String, error: Bool)
        /// From a newer Mac. It keeps its place so that a later update can still find it.
        case unknown
    }

    let id: String
    var content: Content
    /// Photos sent with a message of the person, when the computer tells them.
    var images: [Data] = []
    /// How many photos the message had, when the computer tells only the number.
    var imageCount: Int = 0

    private struct App: Decodable { let server: String }
    private struct Photo: Decodable { let data: String? }

    private enum Key: String, CodingKey {
        case id, kind, text, done, name, title, status, output, diff, level, app, images
    }

    init(id: String, content: Content) {
        self.id = id
        self.content = content
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ key: Key) -> String { (try? c.decodeIfPresent(String.self, forKey: key)) ?? "" }
        id = try c.decode(String.self, forKey: .id)
        switch text(.kind) {
        case "user":
            content = .user(text(.text))
            if let count = try? c.decode(Int.self, forKey: .images) {
                imageCount = max(count, 0)
            } else if let photos = try? c.decode([Photo].self, forKey: .images) {
                // Whatever the computer tells of them. One that cannot be read still shows that it was there.
                images = photos.prefix(PiRemoteImage.limit).map {
                    $0.data.flatMap { Data(base64Encoded: $0) } ?? Data()
                }
                imageCount = images.count
            }
        case "assistant":
            content = .assistant(text(.text), done: (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? true)
        case "tool":
            let diff = text(.diff)
            content = .tool(Tool(name: text(.name), title: text(.title), status: .init(rawValue: text(.status)) ?? .done,
                                 output: text(.output), diff: diff.isEmpty ? nil : diff,
                                 app: (try? c.decodeIfPresent(App.self, forKey: .app))?.server))
        case "notice": content = .notice(text(.text), error: text(.level) == "error")
        default: content = .unknown
        }
    }

    mutating func append(_ more: String) {
        switch content {
        case .user(let text): content = .user(text + more)
        case .assistant(let text, let done): content = .assistant(text + more, done: done)
        case .notice(let text, let error): content = .notice(text + more, error: error)
        case .tool(var tool):
            tool.output += more
            content = .tool(tool)
        case .unknown: break
        }
    }
}

/// Everything missing is read as the answer that allows less.
struct PiRemoteApproval: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let tool: String
    let title: String
    let detail: String
    let diff: String?
    let folder: String
    let complete: Bool
    let canAllowSession: Bool
    /// The very same command in the same folder, also in later sessions.
    let canAllowAlways: Bool
    /// Why the agent wants it, in its own words. Nobody checked them.
    let reason: String?
    let expiresAt: Double

    /// A permission for the session covers changes to files, or only this very command.
    var changesFile: Bool { ["edit", "write"].contains(tool) }
    var sessionTitle: String { changesFile ? "このセッションでは許可" : "同じコマンドはこのセッション中許可" }
    static let alwaysTitle = "このフォルダの同じコマンドは常に許可"
    /// Short enough to read to its end in the card of the conversation.
    var fitsCard: Bool {
        let text = [title, reason ?? "", detail, diff ?? ""].joined(separator: "\n")
        return complete && text.unicodeScalars.count <= 4000 && text.components(separatedBy: "\n").count <= 60
    }
    var expires: Date { Date(timeIntervalSince1970: expiresAt / 1000) }

    private enum Key: String, CodingKey {
        case id, tool, title, detail, diff, folder, complete, canAllowSession, canAllowAlways, reason, expiresAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        let tool = try? c.decode(String.self, forKey: .tool)
        let detail = try? c.decode(String.self, forKey: .detail)
        let folder = try? c.decode(String.self, forKey: .folder)
        self.tool = tool ?? ""
        self.detail = detail ?? ""
        self.folder = folder ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        let hasDiff = c.contains(.diff) && (try? c.decodeNil(forKey: .diff)) != true
        diff = try? c.decodeIfPresent(String.self, forKey: .diff)
        expiresAt = (try? c.decode(Double.self, forKey: .expiresAt)) ?? 0
        let readable = tool != nil && detail != nil && folder != nil && (!hasDiff || diff != nil)
        complete = readable && (try? c.decode(Bool.self, forKey: .complete)) == true
        canAllowSession = (try? c.decode(Bool.self, forKey: .canAllowSession)) == true
        canAllowAlways = (try? c.decode(Bool.self, forKey: .canAllowAlways)) == true
        reason = (try? c.decode(String.self, forKey: .reason)).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
    }
}

enum PiRemoteDecision: String, Decodable, Sendable {
    case allowOnce = "allow_once", allowSession = "allow_session", allowAlways = "allow_always", deny
}

/// A command that the Mac runs without asking, in one folder.
struct PiRemoteAllowed: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let folder: String
    let command: String
}

enum PiRemoteMode: String, CaseIterable, Codable, Sendable {
    case confirm, ai, auto

    /// Older phones see AI review as confirmation.
    enum Wire: String, Decodable, Sendable {
        case confirm, auto

        func resolved(aiReview: Bool?) -> PiRemoteMode {
            switch self {
            case .auto: .auto
            case .confirm: aiReview == true ? .ai : .confirm
            }
        }
    }

    var title: String {
        switch self {
        case .confirm: "承認制"
        case .ai: "AI確認"
        case .auto: "全自動"
        }
    }

    var symbol: String {
        switch self {
        case .confirm: "hand.raised.fill"
        case .ai: "sparkles"
        case .auto: "bolt.fill"
        }
    }

    var detail: String {
        switch self {
        case .confirm: "コマンドやファイル変更の前に自分で確認します"
        case .ai: "コンピュータの AI が操作を審査し、必要なときだけ確認を求めます"
        case .auto: "AI の審査も自分の確認も省略します"
        }
    }
}

struct PiRemoteEvent: Decodable, Sendable {
    enum Change: Decodable, Sendable {
        case sessions
        case item(PiRemoteItem)
        case append(id: String, text: String)
        case state(PiRemoteSession.State)
        case approval(PiRemoteApproval)
        case approvalDone(id: String, PiRemoteOutcome)
        case model(PiRemoteModel)
        case mode(PiRemoteMode)
        case power(PiRemotePower?)
        /// Nil once the request is over.
        case join(PiRemoteJoinRequest?)
        /// From a newer Mac.
        case unknown
        /// A known change that could not be read. Skipping it could hide an approval.
        case broken

        private enum Key: String, CodingKey { case type, item, id, text, state, approval, decision, by, mode, aiReview, power, join }

        init(from decoder: Decoder) throws {
            do { self = try Self.read(decoder) } catch { self = .broken }
        }

        private static func read(_ decoder: Decoder) throws -> Change {
            let c = try decoder.container(keyedBy: Key.self)
            switch try c.decode(String.self, forKey: .type) {
            case "sessions": return .sessions
            case "item": return .item(try c.decode(PiRemoteItem.self, forKey: .item))
            case "append": return .append(id: try c.decode(String.self, forKey: .id),
                                          text: try c.decode(String.self, forKey: .text))
            case "state": return .state(try c.decode(PiRemoteSession.State.self, forKey: .state))
            case "approval": return .approval(try c.decode(PiRemoteApproval.self, forKey: .approval))
            case "approval_done":
                return .approvalDone(id: try c.decode(String.self, forKey: .id), PiRemoteOutcome(
                    decision: .init(rawValue: try c.decode(String.self, forKey: .decision)) ?? .expired,
                    by: .init(rawValue: (try? c.decode(String.self, forKey: .by)) ?? "") ?? .system))
            case "model": return .model(try PiRemoteModel(from: decoder))
            case "power": return .power(try c.decodeIfPresent(PiRemotePower.self, forKey: .power))
            case "join": return .join(try c.decodeIfPresent(PiRemoteJoinRequest.self, forKey: .join))
            case "mode":
                let mode = try c.decode(PiRemoteMode.Wire.self, forKey: .mode)
                return .mode(try mode.resolved(aiReview: c.decodeIfPresent(Bool.self, forKey: .aiReview)))
            default: return .unknown
            }
        }
    }

    let event: Change
    let session: String?
    let epoch: PiRemoteToken?
    let seq: Int64?
}

extension PiRemoteEvent {
    /// A change that came without its envelope.
    init(_ event: Change, session: String, epoch: PiRemoteToken, seq: Int64) {
        (self.event, self.session, self.epoch, self.seq) = (event, session, epoch, seq)
    }
}

/// How an approval ended, on this phone or elsewhere.
struct PiRemoteOutcome: Equatable, Sendable {
    enum Decision: String, Sendable { case allowed, denied, expired }
    enum Source: String, Sendable { case phone, terminal, system }

    let decision: Decision
    let by: Source

    var title: String {
        switch (decision, by) {
        case (.allowed, .terminal): "コンピュータのターミナルで許可されました"
        case (.allowed, _): "許可しました"
        case (.denied, .terminal): "コンピュータのターミナルで拒否されました"
        case (.denied, .system): "この操作は取り消されました"
        case (.denied, .phone): "拒否しました"
        case (.expired, _): "この確認は終わっています"
        }
    }
}

struct PiRemoteOpened: Decodable, Sendable {
    let session: PiRemoteSession
    let epoch: PiRemoteToken
    let seq: Int64
    let reset: Bool
    let items: [PiRemoteItem]
    let events: [PiRemoteEvent]
    let approvals: [PiRemoteApproval]
    let model: PiRemoteModel?
    /// Nil from an older Mac, which always asks.
    private let mode: PiRemoteMode.Wire?
    private let aiReview: Bool?
    var executionMode: PiRemoteMode? { mode?.resolved(aiReview: aiReview) }

    private enum Key: String, CodingKey {
        case session, epoch, seq, reset, items, events, approvals, model, mode, aiReview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let session = try c.decode(PiRemoteSession.self, forKey: .session)
        let epoch = try c.decode(PiRemoteToken.self, forKey: .epoch)
        let seq = try c.decode(Int64.self, forKey: .seq)
        (self.session, self.epoch, self.seq) = (session, epoch, seq)
        reset = try c.decode(Bool.self, forKey: .reset)
        items = try c.decode([PiRemoteItem].self, forKey: .items)
        // The Mac sends these without an envelope. They end at `seq`, without a gap.
        let changes = try c.decode([PiRemoteEvent.Change].self, forKey: .events)
        let first = seq - Int64(changes.count) + 1
        events = changes.enumerated().map {
            PiRemoteEvent($1, session: session.id, epoch: epoch, seq: first + Int64($0))
        }
        approvals = try c.decode([PiRemoteApproval].self, forKey: .approvals)
        model = try c.decodeIfPresent(PiRemoteModel.self, forKey: .model)
        mode = try c.decodeIfPresent(PiRemoteMode.Wire.self, forKey: .mode)
        aiReview = try c.decodeIfPresent(Bool.self, forKey: .aiReview)
    }
}

/// One opened session as the Mac tells it.
struct PiRemoteTranscript: Equatable, Sendable {
    enum Applied { case applied, ignored, gap }

    private(set) var session: PiRemoteSession
    private(set) var epoch: PiRemoteToken
    private(set) var seq: Int64
    private(set) var items: [PiRemoteItem]
    private(set) var approvals: [PiRemoteApproval]
    private(set) var model: PiRemoteModel?
    private(set) var mode: PiRemoteMode?
    private(set) var outcomes: [String: PiRemoteOutcome] = [:]

    init(_ opened: PiRemoteOpened) {
        session = opened.session
        epoch = opened.epoch
        seq = opened.seq
        items = opened.items
        approvals = opened.approvals
        model = opened.model
        mode = opened.executionMode
    }

    /// Continues from what is on screen. Nil when the two do not fit together.
    func continued(_ opened: PiRemoteOpened) -> PiRemoteTranscript? {
        guard !opened.reset else {
            var next = PiRemoteTranscript(opened)
            next.outcomes = outcomes
            return next
        }
        guard opened.epoch == epoch, opened.session.id == session.id else { return nil }
        var next = self
        for event in opened.events where next.apply(event) == .gap { return nil }
        guard next.seq == opened.seq else { return nil }
        next.session = opened.session
        next.approvals = opened.approvals
        next.model = opened.model
        next.mode = opened.executionMode
        return next
    }

    mutating func apply(_ event: PiRemoteEvent) -> Applied {
        guard event.session == session.id, let number = event.seq else { return .ignored }
        guard event.epoch == epoch else { return .gap }
        guard number > seq else { return .ignored }
        guard number == seq + 1 else { return .gap }
        switch event.event {
        case .item(let item):
            if let index = items.lastIndex(where: { $0.id == item.id }) { items[index] = item }
            else { items.append(item) }
        case .append(let id, let text):
            guard let index = items.lastIndex(where: { $0.id == id }) else { return .gap }
            items[index].append(text)
        case .state(let state): session.state = state
        case .approval(let approval):
            approvals.removeAll { $0.id == approval.id }
            approvals.append(approval)
        case .approvalDone(let id, let outcome): resolve(id, outcome)
        case .model(let model): self.model = model
        case .mode(let mode): self.mode = mode
        case .sessions, .power, .join, .unknown: break
        case .broken: return .gap
        }
        seq = number
        return .applied
    }

    mutating func resolve(_ id: String, _ outcome: PiRemoteOutcome) {
        approvals.removeAll { $0.id == id }
        outcomes[id] = outcome
    }
}
