import Foundation
import Observation

typealias PiRemoteConnect = @Sendable (_ ticket: String) -> PiRemoteSocket

enum PiRemoteFailure: Error, Equatable {
    /// Nothing was sent.
    case disconnected
    /// It may or may not have run on the Mac. Never repeated by itself.
    case uncertain
    case silent, unreadable, tooLarge, version, ended
    case refused(code: String, message: String)

    static func text(_ error: Error) -> String {
        if let problem = error as? PiRemoteImage.Problem { return problem.errorDescription ?? "" }
        switch error as? PiRemoteFailure {
        case .disconnected, .ended: return "コンピュータとつながっていません。つながってからもう一度お試しください。"
        case .uncertain:
            return "コンピュータに届いたか確認できませんでした。会話の内容を確かめてから、必要ならもう一度送ってください。"
        case .silent: return "コンピュータから返事がありません。もう一度お試しください。"
        case .tooLarge: return "文章や写真が大きすぎて送れません。"
        case .refused("unsupported", _):
            return "このエージェントは写真を受け取れません。写真を外すか、写真に対応したモデルを選んでください。"
        case .version: return "この \(ThisDevice.word) とコンピュータの pi の版が合いません。両方を最新にしてください。"
        case .refused("chatgpt_login", _):
            return "コンピュータで ChatGPT のログインを確かめられませんでした。コンピュータでログインし直すか、別のモデルを選んでください。"
        case .refused("model_unavailable", _): return "このモデルは使えませんでした。別のモデルを選んでください。"
        case .refused("busy", _): return "いまは受け付けられません。作業が終わってからもう一度お試しください。"
        case .refused("not_found", _): return "コンピュータで見つかりませんでした。一覧を更新してください。"
        case .refused(_, let message):
            let detail = PiRemoteText.line(message)
            return "コンピュータで処理できませんでした。" + (detail.isEmpty ? "" : "\n" + detail)
        case .unreadable, nil: return "コンピュータからの返事を読めませんでした。アプリと pi を最新にしてください。"
        }
    }
}

/// What to do after a connection ended or could not be made.
enum PiRemoteRetry: Equatable {
    case now
    case offline
    case later(String)
    case stop(String)

    static func after(_ error: Error, wasOnline: Bool) -> PiRemoteRetry {
        switch error {
        case let closed as PiRemoteClosed:
            switch (closed.code, closed.status) {
            case (4001, _), (_, 409): return .offline
            case (4003, _) where wasOnline: return .now
            case (4004, _):
                return .stop("この \(ThisDevice.word) からの操作は許可されていません。コンピュータで登録が解除された可能性があります。")
            case (_, 429): return .later("このコンピュータにつないでいる端末が多すぎます。空くのを待っています。")
            default: return .later("接続が切れました。つなぎ直しています。")
            }
        case PiRemoteWire.Failure.handshake, PiRemoteWire.Failure.wrongMac:
            return .later("登録したコンピュータだと確認できませんでした。続くときは、このコンピュータを削除して登録し直してください。")
        case PiRemoteFailure.version, PiRemoteFailure.refused("invalid", _):
            return .stop(PiRemoteFailure.text(PiRemoteFailure.version))
        case AuthService.AuthError.notLoggedIn, TachyonAPI.APIError.http(401, _, _):
            return .stop("ログインし直してください。")
        case TachyonAPI.APIError.http(403, _, _), TachyonAPI.APIError.http(404, _, _):
            return .stop("このコンピュータには接続できません。登録が解除されたか、このテナントでは使えない設定です。")
        case let error as URLError where error.code == .notConnectedToInternet:
            return .later("インターネットに接続できません。つながるのを待っています。")
        default: return .later("接続が切れました。つなぎ直しています。")
        }
    }
}

private enum PiRemoteIncoming: Decodable, Sendable {
    struct Refusal: Decodable { let code: String; let message: String? }

    case answer(id: String, PiRemoteFailure?)
    case event(PiRemoteEvent)
    case other

    private enum Key: String, CodingKey { case id, error, event }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .id) {
            let refusal = try c.decodeIfPresent(Refusal.self, forKey: .error)
            self = .answer(id: id, refusal.map { .refused(code: $0.code, message: $0.message ?? "") })
        } else if c.contains(.event) {
            self = .event(try PiRemoteEvent(from: decoder))
        } else {
            self = .other
        }
    }
}

/// What was last tried for the work of a Bot and not answered yet, by job. The
/// same text is the same message, also after the connection was made anew.
@MainActor
final class PiRemoteWorkAttempts {
    typealias Attempt = (text: String, id: String, end: String?)
    var last: [String: Attempt] = [:]
}

/// One paired Mac while its screens are open. Nothing it receives is stored.
@MainActor
@Observable
final class PiRemoteConnection {
    enum Status: Equatable {
        case paused, connecting, online, offline
        case waiting(String)
        case stopped(String)
    }

    private enum Method: String {
        case hello, list = "sessions.list", open = "session.open", close = "session.close"
        case archive = "session.archive", delete = "session.delete"
        case create = "session.create", createWithModel = "session.createWithModel", prompt = "session.prompt", abort = "session.abort"
        case models = "models.list", folderModels = "models.forFolder", model = "session.model", mode = "session.mode", answer = "approval.answer", diff = "session.diff", app = "session.app"
        case join = "join.answer"
        case allowed = "rules.list", forget = "rules.remove"
        case addFolder = "folders.add"
        case usage = "usage.read"

        enum Repeat { case fresh, read, act }

        /// After a reconnect: `fresh` requests are made anew, `read` ones are sent
        /// again, and `act` ones only while the same process serves the Mac.
        var policy: Repeat {
            switch self {
            case .hello, .list, .open, .close: .fresh
            case .models, .folderModels, .diff, .allowed, .usage: .read
            case .create, .createWithModel, .prompt, .abort, .model, .mode, .answer, .archive, .delete, .app, .join, .forget, .addFolder: .act
            }
        }
    }

    private struct Waiting {
        let id: String
        let method: Method
        let body: Data
        let instance: PiRemoteToken?
        /// An answer that says "verified" must not reach the Mac after this.
        let verifiedUntil: ContinuousClock.Instant?
        var sentAt: ContinuousClock.Instant?
        /// How long the Mac may take to answer.
        let patience: Duration
        let done: CheckedContinuation<Data, Error>

        func late(_ now: ContinuousClock.Instant) -> Bool { sentAt.map { $0.advanced(by: patience) < now } == true }
    }

    let mac: PiRemoteMac
    private(set) var status = Status.paused
    private(set) var folders: [PiRemoteFolder] = []
    private(set) var supportsAIReview = false
    /// What can be chosen before a session starts.
    private(set) var supportsModelChoice = false
    private(set) var supportsModeChoice = false
    private(set) var supportsArchive = false
    private(set) var supportsAllowAlways = false
    private(set) var supportsFolderAdd = false
    /// Photos can go with a message.
    private(set) var supportsImages = false
    private(set) var supportsUsage = false
    /// What runs without asking. Nil until it was asked for.
    private(set) var allowed: [PiRemoteAllowed]?
    /// Account quota usage reported by installed agents. Nil until asked for.
    private(set) var usage: PiRemoteUsage?
    var modes: [PiRemoteMode] { supportsAIReview ? PiRemoteMode.allCases : [.confirm, .auto] }
    /// As of now, so only while connected. Nil for an older Mac, or one without a battery.
    var power: PiRemotePower? { online ? lastPower : nil }
    private var lastPower: PiRemotePower?
    /// A new device that waits for a yes on this one.
    private(set) var joinRequest: PiRemoteJoinRequest?
    /// The one that the computer still waits for.
    @ObservationIgnored private var lastJoin: String?
    private(set) var sessions: [PiRemoteSession]?
    private(set) var sessionsError: String?
    /// What the person put away. Nil until it was asked for.
    private(set) var archived: [PiRemoteSession]?

    /// The session on screen.
    private(set) var openID: String?
    /// The computer goes on in a copy of the first session, as another program has that one open.
    @ObservationIgnored var moved: ((String, String) -> Void)?
    private(set) var transcript: PiRemoteTranscript?
    private(set) var openError: String?
    /// Something the person has to know or check.
    var notice: String?
    var drafts: [String: String] = [:]
    /// Photos that go with the draft, by session.
    var images: [String: [PiRemoteImage]] = [:]
    /// What a refusal says to the agent, until it arrived.
    private var refusing: [String: (approval: String, text: String)] = [:]
    /// The key of the draft for a session that has not started. No session has it.
    static let newDraft = "new"
    /// Text that the Mac has not confirmed yet, by session.
    private(set) var sending: [String: String] = [:]
    /// The photos that go with it.
    private(set) var sendingImages: [String: [PiRemoteImage]] = [:]
    /// Text that the server took for the work of a Bot, until the Mac starts on it.
    private(set) var accepted: [String: String] = [:]
    private(set) var answering: String?
    private(set) var aborting = false

    @ObservationIgnored private let attempts: PiRemoteWorkAttempts
    /// Drafts on their way to the work of a Bot, by session.
    @ObservationIgnored private var working: [String: String] = [:]
    /// What to keep when the screens close. Sending one of `working` again is safe.
    var unsent: [String: String] {
        var all = drafts.merging(working) { draft, _ in draft }
        for (id, refusal) in refusing { all[id] = Self.join(all[id], refusal.text) }
        return all
    }
    /// The end of the conversation when an accepted text was first tried.
    @ObservationIgnored private var acceptedAfter: [String: String?] = [:]
    @ObservationIgnored private let api: PiRemoteAPI
    @ObservationIgnored private let connect: PiRemoteConnect
    @ObservationIgnored private let timing: PiRemoteTiming
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var wire: PiRemoteWire?
    @ObservationIgnored private var instance: PiRemoteToken?
    @ObservationIgnored private var waiting: [Waiting] = []
    /// Events that arrive while the session is being opened belong after the answer.
    @ObservationIgnored private var arrivals: [PiRemoteEvent]?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var gaps = 0
    /// How often in a row the open session could not be read.
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var listing = false
    @ObservationIgnored private var listAgain = false

    init(mac: PiRemoteMac, api: PiRemoteAPI, timing: PiRemoteTiming = .init(),
         attempts: PiRemoteWorkAttempts? = nil, connect: @escaping PiRemoteConnect) {
        self.mac = mac
        self.attempts = attempts ?? PiRemoteWorkAttempts()
        self.api = api
        self.timing = timing
        self.connect = connect
    }

    var online: Bool { status == .online }
    /// Who works in the open session. A computer leaves it out for pi-rs.
    var agentName: String {
        let word = transcript?.session.agent ?? WorkAgent.pi.word
        return WorkAgent(word)?.name ?? word
    }

    // MARK: - Connecting

    /// A connection that was stopped for a reason starts again only through `retry`.
    func start() {
        if case .stopped = status { return }
        guard loop == nil else { return }
        // Taken now: the task may first run after it was halted.
        let mine = generation
        loop = Task { await run(mine) }
    }

    func retry() {
        halt()
        status = .paused
        start()
    }

    /// Requests without an answer wait for the next connection.
    func pause() {
        if case .stopped = status { return }
        halt()
        status = .paused
    }

    /// The Mac's screens were closed, or the account changed.
    func end() {
        halt()
        status = .stopped("")
        for item in waiting { item.done.resume(throwing: PiRemoteFailure.ended) }
        waiting = []
        openID = nil
        transcript = nil
        sessions = nil
        archived = nil
        allowed = nil
        folders = []
        drafts = [:]
        images = [:]
        sending = [:]
        sendingImages = [:]
        working = [:]
        refusing = [:]
        accepted = [:]
        notice = nil
    }

    private func halt() {
        generation += 1
        loop?.cancel()
        loop = nil
        disconnect()
    }

    private func disconnect() {
        wire?.close()
        wire = nil
        lastPower = nil
        joinRequest = nil
        lastJoin = nil
        arrivals = nil
        for index in waiting.indices { waiting[index].sentAt = nil }
        fail(.disconnected) { $0.method.policy == .fresh }
    }

    private func run(_ mine: Int) async {
        var failures = 0
        while mine == generation {
            if status == .paused || status == .online { status = .connecting }
            do {
                try await serve(mine)
            } catch {
                guard mine == generation else { return }
                let wasOnline = status == .online
                disconnect()
                if wasOnline { failures = 0 }
                let delay: Duration
                switch PiRemoteRetry.after(error, wasOnline: wasOnline) {
                case .now: continue
                case .offline:
                    status = .offline
                    delay = timing.offline
                case .later(let reason):
                    status = .waiting(reason)
                    delay = min(timing.retry * (1 << min(failures, 10)), timing.slowest) * Double.random(in: 0.8...1.2)
                    failures += 1
                case .stop(let reason):
                    status = .stopped(reason)
                    loop = nil
                    fail(.uncertain) { $0.method.policy == .act }
                    fail(.disconnected) { _ in true }
                    return
                }
                try? await Task.sleep(for: delay)
            }
        }
    }

    private func serve(_ mine: Int) async throws {
        let (own, peer) = (try mac.own(), try mac.peer())
        let ticket = try await api.ticket(host: mac.id, publicKey: own.publicKey.hex)
        guard mine == generation else { throw CancellationError() }
        let wire = try await PiRemoteWire.open(connect(ticket), .paired(peer: peer), own: own,
                                               expecting: mac.macKey, timing: timing)
        guard mine == generation else {
            wire.close()
            throw CancellationError()
        }
        self.wire = wire
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [timing] in
                try await wire.run(timing) { data in
                    let message: PiRemoteIncoming = try Self.decode(data)
                    await self.receive(message, data, from: wire)
                }
            }
            group.addTask { try await self.greet(mine) }
            group.addTask { try await self.watch() }
            do {
                while try await group.next() != nil {}
            } catch {
                // Ends the requests that `greet` may be waiting for.
                if mine == generation { disconnect() }
                throw error
            }
        }
    }

    private func greet(_ mine: Int) async throws {
        let hello: PiRemoteHello = try await call(.hello, ["protocol": 1])
        guard hello.protocol == 1 else { throw PiRemoteFailure.version }
        guard mine == generation else { throw CancellationError() }
        let restarted = instance != nil && instance != hello.instance
        instance = hello.instance
        folders = Self.uniqueFolders(hello.folders)
        supportsAIReview = hello.aiReview == true
        supportsModelChoice = hello.modelSelection == true
        supportsModeChoice = hello.modeSelection == true
        supportsArchive = hello.sessionArchive == true
        supportsAllowAlways = hello.allowAlways == true
        supportsFolderAdd = hello.folderAdd == true
        supportsImages = hello.images == true
        supportsUsage = hello.usage == true
        gaps = 0
        misses = 0
        status = .online
        let now = ContinuousClock.now
        fail(.uncertain) {
            $0.method.policy == .act && ($0.instance != hello.instance || $0.verifiedUntil.map { $0 <= now } == true
                || ([.create, .createWithModel].contains($0.method) && !supportsAIReview))
        }
        await sync(full: restarted)
        guard mine == generation, let wire else { return }
        for index in waiting.indices where waiting[index].sentAt == nil {
            waiting[index].sentAt = .now
            wire.send(waiting[index].body)
        }
        await refreshSessions()
    }

    private func watch() async throws {
        while true {
            try await Task.sleep(for: timing.answer / 4)
            let now = ContinuousClock.now
            fail(.uncertain) { $0.method.policy == .act && $0.late(now) }
            fail(.silent) { $0.late(now) }
        }
    }

    // MARK: - Requests

    private struct Nothing: Decodable, Sendable {}

    private func call<T: Decodable & Sendable>(
        _ method: Method, _ params: [String: Any] = [:], verifiedUntil: ContinuousClock.Instant? = nil,
        patience: Duration? = nil
    ) async throws -> T {
        guard let wire, online || method == .hello else { throw PiRemoteFailure.disconnected }
        let id = UUID().uuidString.lowercased()
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "method": method.rawValue, "params": params])
        guard body.count <= PiRemoteFraming.maxMessage else { throw PiRemoteFailure.tooLarge }
        let data: Data = try await withCheckedThrowingContinuation { done in
            waiting.append(Waiting(id: id, method: method, body: body, instance: instance,
                                   verifiedUntil: verifiedUntil, sentAt: .now,
                                   patience: patience ?? timing.answer, done: done))
            wire.send(body)
        }
        return try await Self.result(data)
    }

    /// Off the main actor: an opened session can be several megabytes.
    private nonisolated static func result<T: Decodable & Sendable>(_ data: Data) async throws -> T {
        do { return try (decode(data) as Answer<T>).result } catch { throw PiRemoteFailure.unreadable }
    }

    private struct Answer<T: Decodable>: Decodable { let result: T }

    private nonisolated static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func fail(_ failure: PiRemoteFailure, where matches: (Waiting) -> Bool) {
        let failed = waiting.filter(matches)
        waiting.removeAll(where: matches)
        for item in failed { item.done.resume(throwing: failure) }
    }

    private func receive(_ message: PiRemoteIncoming, _ data: Data, from source: PiRemoteWire) {
        guard source === wire else { return }
        switch message {
        case .answer(let id, let failure):
            guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
            let item = waiting.remove(at: index)
            if case .refused("restarted", _) = failure, item.method.policy == .act {
                item.done.resume(throwing: PiRemoteFailure.uncertain)
                Task { await sync(full: true) }
            } else if let failure {
                item.done.resume(throwing: failure)
            } else {
                item.done.resume(returning: data)
            }
        case .event(let event): receive(event)
        case .other: break
        }
    }

    // MARK: - Sessions

    private struct SessionList: Decodable, Sendable { let sessions: [PiRemoteSession] }

    func refreshArchive() async throws {
        guard supportsArchive else { throw PiRemoteFailure.version }
        let list: SessionList = try await call(.list, ["archived": true])
        archived = list.sessions
    }

    /// Only the list changes. The Mac says so to every phone, which brings a restored session back.
    func setArchived(_ on: Bool, _ id: String) async throws {
        guard supportsArchive else { throw PiRemoteFailure.version }
        let _: Nothing = try await call(.archive, ["session": id, "archived": on])
        if on { sessions?.removeAll { $0.id == id } } else { archived?.removeAll { $0.id == id } }
    }

    /// Removes the conversation from the Mac for good. Its folder stays.
    func delete(_ id: String) async throws {
        guard supportsArchive else { throw PiRemoteFailure.version }
        let _: Nothing = try await call(.delete, ["session": id])
        sessions?.removeAll { $0.id == id }
        archived?.removeAll { $0.id == id }
        drafts[id] = nil
        images[id] = nil
    }

    func refreshAllowed() async throws {
        guard supportsAllowAlways else { throw PiRemoteFailure.version }
        struct Rules: Decodable, Sendable { let rules: [PiRemoteAllowed] }
        let list: Rules = try await call(.allowed)
        allowed = list.rules
    }

    func refreshUsage() async throws {
        guard supportsUsage else { throw PiRemoteFailure.version }
        usage = try await call(.usage, patience: .seconds(30))
    }

    /// The Mac asks again before this command.
    func forget(_ rule: PiRemoteAllowed) async throws {
        guard supportsAllowAlways else { throw PiRemoteFailure.version }
        do {
            let _: Nothing = try await call(.forget, ["rule": rule.id])
        } catch PiRemoteFailure.refused("not_found", _) {}
        allowed?.removeAll { $0.id == rule.id }
    }

    func refreshSessions() async {
        guard !listing else {
            listAgain = true
            return
        }
        listing = true
        defer { listing = false }
        repeat {
            listAgain = false
            do {
                let list: SessionList = try await call(.list)
                sessions = list.sessions
                sessionsError = nil
            } catch PiRemoteFailure.disconnected {
                return
            } catch {
                sessionsError = PiRemoteFailure.text(error)
            }
        } while listAgain
    }

    func open(_ id: String) {
        guard openID != id else { return }
        turn += 1
        openID = id
        transcript = nil
        openError = nil
        notice = nil
        arrivals = nil
        gaps = 0
        misses = 0
        Task { await sync() }
    }

    func reopen() {
        openError = nil
        gaps = 0
        misses = 0
        Task { await sync(full: true) }
    }

    func leave() {
        guard let id = openID else { return }
        turn += 1
        accepted[id] = nil
        openID = nil
        transcript = nil
        openError = nil
        notice = nil
        arrivals = nil
        Task { let _: Nothing? = try? await call(.close, ["session": id]) }
    }

    private func sync(full: Bool = false) async {
        guard let id = openID, online else { return }
        turn += 1
        let mine = turn
        arrivals = []
        var params: [String: Any] = ["session": id]
        if !full, let transcript {
            params["epoch"] = transcript.epoch.json
            params["after"] = transcript.seq
        }
        do {
            let opened: PiRemoteOpened = try await call(.open, params)
            guard mine == turn else { return }
            let buffered = arrivals ?? []
            arrivals = nil
            guard opened.session.id == id else { throw PiRemoteFailure.unreadable }
            guard let next = transcript?.continued(opened) ?? (opened.reset ? PiRemoteTranscript(opened) : nil) else {
                return gap()
            }
            transcript = next
            openError = nil
            if gaps == 0 { misses = 0 }
            settle()
            for event in buffered { receive(event) }
        } catch {
            guard mine == turn else { return }
            arrivals = nil
            // The next connection opens the session again.
            if error as? PiRemoteFailure != .disconnected { missed(error) }
        }
    }

    /// Reads the whole session again by itself, ever more slowly. The person hears of it
    /// only when that did not help at once, and has to ask only after the last time.
    private func missed(_ error: Error?) {
        misses += 1
        var final = misses >= 8
        if case .refused("not_found", _) = error as? PiRemoteFailure { final = true }
        if final || misses > 3 {
            openError = error.map(PiRemoteFailure.text) ?? "会話を最新にできませんでした。"
        }
        guard !final else { return }
        let mine = turn
        let delay = min(timing.retry * (1 << (misses - 1)), timing.slowest)
        Task {
            try? await Task.sleep(for: delay)
            // Something else read it since, or it was left.
            guard mine == turn else { return }
            await sync(full: true)
        }
    }

    private func receive(_ event: PiRemoteEvent) {
        if case .sessions = event.event {
            Task { await refreshSessions() }
            if event.session == nil { return }
        }
        if case .power(let power) = event.event {
            lastPower = power
            return
        }
        if case .join(let request) = event.event {
            joinRequest = request
            lastJoin = request?.id
            return
        }
        guard let openID, event.session == openID else { return }
        if arrivals != nil {
            if arrivals!.count < 4096 { arrivals!.append(event) }
            return
        }
        switch transcript?.apply(event) {
        case .applied:
            gaps = 0
            misses = 0
            settle()
            if case .state(let state) = event.event, let index = sessions?.firstIndex(where: { $0.id == openID }) {
                sessions?[index].state = state
            }
        case .gap: gap()
        case .ignored, nil: break
        }
    }

    /// A second gap in a row asks for everything. A Mac that never fits must not
    /// be asked for ever.
    private func gap() {
        gaps += 1
        guard gaps <= 4 else { return missed(nil) }
        arrivals = []
        let full = gaps > 1
        Task { await sync(full: full) }
    }

    // MARK: - Actions

    /// The job that takes what the person writes to the work of a Bot.
    var workJob: String? { api.work == nil ? nil : transcript?.session.bot?.job }

    /// Nothing else writes to such a conversation, so a new item means that
    /// the accepted text arrived.
    private func settle() {
        guard let id = openID, accepted[id] != nil, let transcript,
              transcript.session.state != .idle || transcript.items.last?.id != acceptedAfter[id] ?? nil else { return }
        accepted[id] = nil
    }

    func canSend(_ id: String) -> Bool {
        if transcript?.session.bot != nil,
           workJob == nil || transcript?.session.state != .idle || accepted[id] != nil { return false }
        let photos = images[id] ?? []
        // The work of a Bot takes only text.
        if !photos.isEmpty, !supportsImages || workJob != nil { return false }
        return online && transcript != nil && sending[id] == nil && refusing[id] == nil
            && (!(drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    /// While the agent works, the text steers it. Photos may go without text.
    func send() async {
        guard let id = openID, canSend(id) else { return }
        let draft = drafts[id] ?? ""
        let photos = images[id] ?? []
        drafts[id] = nil
        images[id] = nil
        sending[id] = draft
        if !photos.isEmpty { sendingImages[id] = photos }
        notice = nil
        defer {
            sending[id] = nil
            sendingImages[id] = nil
        }
        if let job = workJob { return await continueWork(job, draft, in: id) }
        struct Sent: Decodable, Sendable { let session: String? }
        do {
            try PiRemoteImage.check(photos)
            var params: [String: Any] = [
                "session": id, "text": draft.trimmingCharacters(in: .whitespacesAndNewlines), "aiReview": true,
                "fork": true,
            ]
            if !photos.isEmpty { params["images"] = photos.map(\.json) }
            let sent: Sent = try await call(.prompt, params)
            if let copy = sent.session, copy != id, openID == id { moved?(id, copy) }
        } catch PiRemoteFailure.ended {
            return
        } catch {
            if (drafts[id] ?? "").isEmpty, !draft.isEmpty { drafts[id] = draft }
            if (images[id] ?? []).isEmpty, !photos.isEmpty { images[id] = photos }
            if openID == id { notice = PiRemoteFailure.text(error) }
        }
    }

    /// The worker on the Mac runs it as the Bot's next instruction would be:
    /// in the same place, within the same limits, toward the same pull request.
    private func continueWork(_ job: String, _ draft: String, in id: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unanswered try may have run since, so a retry keeps the end from before it.
        let attempt: PiRemoteWorkAttempts.Attempt = attempts.last[job].flatMap { $0.text == text ? $0 : nil }
            ?? (text, UUID().uuidString, transcript?.items.last?.id)
        attempts.last[job] = attempt
        working[id] = draft
        defer { working[id] = nil }
        do {
            guard text.utf8.count <= 4096 else { throw PiRemoteFailure.tooLarge }
            try await api.continueWork(job: job, text: text, id: attempt.id)
            // The draft was kept when the screens closed, so its id is too.
            guard status != .stopped("") else { return }
            attempts.last[job] = nil
            guard openID == id else { return }
            acceptedAfter[id] = attempt.end
            accepted[id] = text
            settle()
        } catch {
            // The screens were closed.
            guard status != .stopped("") else { return }
            if (drafts[id] ?? "").isEmpty { drafts[id] = draft }
            if openID == id { notice = Self.workFailure(error) }
        }
    }

    static func workFailure(_ error: Error) -> String {
        switch error {
        case PiRemoteFailure.tooLarge: return PiRemoteFailure.text(error)
        case TachyonAPI.APIError.http(403, _, _): return "続きを頼む権限がないか、Bot の開発機能がオフになっています。"
        case TachyonAPI.APIError.http(404, _, _):
            return "この作業には送れませんでした。Bot の会話から頼んだ、いま選んでいる会社の作業だけに送れます。"
        case TachyonAPI.APIError.http(409, _, _): return "前の作業がまだ終わっていません。少し待ってからもう一度お試しください。"
        case is URLError: return "届いたか確認できませんでした。同じ内容をもう一度送っても、二重には始まりません。"
        default: return error.localizedDescription
        }
    }

    func abort() async {
        guard let id = openID, !aborting else { return }
        aborting = true
        defer { aborting = false }
        await act { let _: Nothing = try await call(.abort, ["session": id]) }
    }

    /// The Mac may name the new session by its id or describe it.
    func create(folder: String, text: String, images: [PiRemoteImage] = [], model: PiRemoteModel? = nil,
                mode: PiRemoteMode = .ai, worktree: Bool = false,
                verifiedUntil: ContinuousClock.Instant? = nil) async throws -> String {
        struct Created: Decodable, Sendable {
            let session: String
            private enum Key: String, CodingKey { case session, id }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Key.self)
                if let id = try? c.decode(String.self, forKey: .session) { session = id }
                else { session = try c.nestedContainer(keyedBy: Key.self, forKey: .session).decode(String.self, forKey: .id) }
            }
        }
        // The first prompt starts running before the phone can choose a mode.
        guard supportsAIReview else { throw PiRemoteFailure.version }
        var params: [String: Any] = ["folder": folder, "text": text, "aiReview": true]
        // An older Mac would ignore the choice.
        guard model == nil || supportsModelChoice, mode == .ai || supportsModeChoice else { throw PiRemoteFailure.version }
        if supportsModeChoice {
            params["mode"] = mode.rawValue
            params["verified"] = verifiedUntil != nil
        }
        if let model {
            params["provider"] = model.provider
            params["id"] = model.id
        }
        if worktree {
            guard folders.first(where: { $0.path == folder })?.newWorktree == true else { throw PiRemoteFailure.version }
            params["worktree"] = true
        }
        if !images.isEmpty {
            guard supportsImages else { throw PiRemoteFailure.version }
            try PiRemoteImage.check(images)
            params["images"] = images.map(\.json)
        }
        let created: Created = try await call(model == nil ? .create : .createWithModel, params, verifiedUntil: verifiedUntil,
                                              patience: worktree ? timing.worktree : nil)
        return created.session
    }

    func models() async throws -> PiRemoteModels {
        guard let id = openID else { throw PiRemoteFailure.ended }
        return try await call(.models, ["session": id])
    }

    /// Adds a folder of this Mac to the ones a new session can start in.
    func addFolder(_ path: String) async throws -> [PiRemoteFolder] {
        guard supportsFolderAdd else { throw PiRemoteFailure.version }
        struct Listed: Decodable, Sendable { let folders: [PiRemoteFolder] }
        let listed: Listed = try await call(.addFolder, ["folder": path])
        folders = Self.uniqueFolders(listed.folders)
        return folders
    }

    /// The Mac may report the same folder under two spellings; show it once.
    private static func uniqueFolders(_ folders: [PiRemoteFolder]) -> [PiRemoteFolder] {
        var seen = Set<String>()
        return folders.filter { seen.insert(Self.folderKey($0.path)).inserted }
    }

    private static func folderKey(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// What a new session in this folder could use. `current` is its default, if the Mac tells it.
    func models(folder: String) async throws -> PiRemoteModels {
        guard supportsModelChoice else { throw PiRemoteFailure.version }
        let models: PiRemoteModels = try await call(.folderModels, ["folder": folder])
        if models.models.isEmpty, models.otherUnavailable == true {
            throw PiRemoteFailure.refused(code: "failed", message: "モデルの一覧を取得できませんでした。")
        }
        return models
    }

    func select(_ model: PiRemoteModel) async throws {
        guard let id = openID else { throw PiRemoteFailure.ended }
        let _: Nothing = try await call(.model, ["session": id, "provider": model.provider, "id": model.id])
    }

    func select(_ mode: PiRemoteMode, verifier: PiRemoteVerifier) async {
        guard online, let id = openID, let current = transcript?.mode,
              current != mode, modes.contains(mode) else { return }
        notice = nil
        var verifiedUntil: ContinuousClock.Instant?
        if mode != .confirm {
            let original = instance
            do {
                verifiedUntil = try await verifier.verify(fresh: true)
            } catch PiRemoteVerifier.Failure.noPasscode {
                notice = PiRemoteVerifier.needsPasscode
                return
            } catch { return }
            guard openID == id, instance == original, transcript?.mode == current, modes.contains(mode) else { return }
        }
        await act {
            let _: Nothing = try await call(.mode, [
                "session": id, "mode": mode.rawValue, "verified": verifiedUntil != nil,
            ], verifiedUntil: verifiedUntil)
        }
    }

    func diff() async throws -> PiRemoteDiff {
        guard let id = openID else { throw PiRemoteFailure.ended }
        return try await call(.diff, ["session": id])
    }

    /// What the page of a tool result asks the Mac.
    func app(_ item: String, in session: String, _ request: [String: Any]) async throws -> Data {
        guard openID == session else { throw PiRemoteFailure.ended }
        let answer: McpJSON = try await call(
            .app, request.merging(["session": session, "item": item]) { _, own in own })
        return try JSONEncoder().encode(answer)
    }

    /// Text that a page wants to send. The person sends it.
    func suggest(_ text: String, in session: String) {
        drafts[session] = [drafts[session] ?? "", text].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func allowsSessionGrant(_ approval: PiRemoteApproval) -> Bool {
        transcript?.mode == .confirm && approval.canAllowSession
    }

    func rules(for approval: PiRemoteApproval, seenAll: Bool, at date: Date = Date()) -> PiRemoteApprovalRules {
        // Its words are still on their way.
        let refusesAnother = openID.flatMap { refusing[$0] }.map { $0.approval != approval.id } ?? false
        return PiRemoteApprovalRules(complete: approval.complete,
                                     canAllowSession: allowsSessionGrant(approval), canAllowAlways: approval.canAllowAlways,
                                     seenAll: seenAll, expired: approval.expires <= date,
                                     connected: online, answering: answering != nil || refusesAnother)
    }

    /// `approval` is what was on screen. If the Mac changed it since, nothing is sent.
    func answer(_ approval: PiRemoteApproval, _ decision: PiRemoteDecision, seenAll: Bool,
                verifier: PiRemoteVerifier) async {
        guard let id = openID, transcript?.approvals.contains(approval) == true,
              rules(for: approval, seenAll: seenAll).allows(decision) else { return }
        answering = approval.id
        notice = nil
        defer { answering = nil }
        var verifiedUntil: ContinuousClock.Instant?
        if decision != .deny {
            do {
                verifiedUntil = try await verifier.verify()
            } catch PiRemoteVerifier.Failure.noPasscode {
                notice = PiRemoteVerifier.needsPasscode
                return
            } catch { return }
            // The person may have taken a while, and the terminal can answer too.
            guard openID == id, transcript?.approvals.contains(approval) == true,
                  decision != .allowSession || allowsSessionGrant(approval) else { return }
            guard approval.expires > Date() else {
                notice = "確認の期限が切れました。"
                return
            }
        }
        do {
            let _: Nothing = try await call(.answer, [
                "session": id, "approval": approval.id, "decision": decision.rawValue, "verified": verifiedUntil != nil,
            ], verifiedUntil: verifiedUntil)
            resolve(approval, in: id, .init(decision: decision == .deny ? .denied : .allowed, by: .phone))
        } catch PiRemoteFailure.refused("not_found", _) {
            resolve(approval, in: id, .init(decision: .expired, by: .system))
        } catch PiRemoteFailure.ended {
            return
        } catch {
            if openID == id { notice = PiRemoteFailure.text(error) }
        }
    }

    /// Lets a new device use this computer, or refuses it. Returns what went wrong.
    func answer(_ request: PiRemoteJoinRequest, allow: Bool, verifier: PiRemoteVerifier) async -> String? {
        guard joinRequest == request else { return nil }
        // Hides the question while it is answered.
        joinRequest = nil
        let mine = generation
        var verifiedUntil: ContinuousClock.Instant?
        if allow {
            do {
                verifiedUntil = try await verifier.verify(fresh: true)
            } catch {
                // Asked again, unless the computer said meanwhile that it is over.
                if mine == generation, online, lastJoin == request.id { joinRequest = request }
                if case PiRemoteVerifier.Failure.noPasscode = error { return PiRemoteVerifier.needsPasscode }
                return nil
            }
        }
        do {
            let _: Nothing = try await call(.join, [
                "join": request.id, "decision": allow ? "allow" : "deny", "code": request.code, "verified": verifiedUntil != nil,
            ], verifiedUntil: verifiedUntil)
            return nil
        } catch PiRemoteFailure.refused("not_found", _) {
            return allow ? "新しい端末からの依頼は終わっていました。新しい端末でもう一度お試しください。" : nil
        } catch PiRemoteFailure.ended {
            return nil
        } catch {
            return PiRemoteFailure.text(error)
        }
    }

    /// Refuses, and tells the agent what to do instead. What does not arrive goes to the composer.
    func refuse(_ approval: PiRemoteApproval, saying text: String, verifier: PiRemoteVerifier) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = openID, !text.isEmpty else {
            return await answer(approval, .deny, seenAll: false, verifier: verifier)
        }
        guard refusing[id] == nil else { return }
        refusing[id] = (approval.id, text)
        defer { refusing[id] = nil }
        await answer(approval, .deny, seenAll: false, verifier: verifier)
        if transcript?.outcomes[approval.id] == .init(decision: .denied, by: .phone) {
            do {
                let _: Nothing = try await call(.prompt, ["session": id, "text": text, "aiReview": true])
                return
            } catch {
                if openID == id { notice = PiRemoteFailure.text(error) }
            }
        }
        // The screens closed, and kept it.
        guard refusing[id] != nil else { return }
        drafts[id] = Self.join(drafts[id], text)
    }

    private static func join(_ draft: String?, _ text: String) -> String {
        guard let draft, !draft.isEmpty else { return text }
        return draft + "\n\n" + text
    }

    /// Keeps what the Mac said, which knows better who answered.
    private func resolve(_ approval: PiRemoteApproval, in id: String, _ outcome: PiRemoteOutcome) {
        guard openID == id, transcript?.outcomes[approval.id] == nil else { return }
        transcript?.resolve(approval.id, outcome)
    }

    private func act(_ body: () async throws -> Void) async {
        notice = nil
        do { try await body() } catch PiRemoteFailure.ended { return } catch { notice = PiRemoteFailure.text(error) }
    }
}
